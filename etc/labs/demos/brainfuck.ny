#!/usr/bin/env ny
;; Keywords: compiler brainfuck nyr
;; Compile Brainfuck to native code with the public Nyr C API.
use core
use core.str as str
use core.os (file_read, file_remove, temp_dir, pid, exit)
use core.os.cli as cli

#include <nyr/nyr.h>
#link "../../../build/release/libnytrixrt.so"

def TAPE_SIZE = 30000
def BASE = 0
def INDEX = 1
def BOUNDS = 9000000000000000
def ALLOCATED = 9000000000000001
def ERROR_SIZE = 512

;; Shared scratch storage for this single-function compiler.
mut ptr ir = 0
mut ptr out = 0
mut ptr err = 0
mut ptr argv = 0

fn fail(str message, int status=1) {
  eprint("brainfuck: " + message)
  exit(status)
}

fn check(u8 ok, str operation="emit NYIR") {
  if ok == 0 { fail(operation + ": " + str.cstr_to_str(err)) }
}

fn value(u8 ok) int { check(ok) load32(out) }
fn constant(int v) int { value(nyr_emit_const_i64(ir, v, out, err, ERROR_SIZE)) }
fn binary(int op, int a, int b, int cls=NYIR_SCALAR_I64_RAW) int {
  value(nyr_emit_binary(ir, op, a, b, cls, out, err, ERROR_SIZE))
}
fn compare(int op, int a, int b) int {
  value(nyr_emit_compare_i64(ir, a, b, op, out, err, ERROR_SIZE))
}
fn get_local(int slot) int { value(nyr_emit_load_local(ir, slot, out, err, ERROR_SIZE)) }
fn set_local(int slot, int v) { check(nyr_emit_store_local(ir, slot, v, err, ERROR_SIZE)) }
fn label(int id) { check(nyr_emit_label(ir, id, err, ERROR_SIZE)) }
fn branch(int id) { check(nyr_emit_branch(ir, id, err, ERROR_SIZE)) }
fn branch_if(int cond, int id) { check(nyr_emit_branch_if(ir, cond, id, err, ERROR_SIZE)) }

fn emit_call(str symbol, list<int> args, int cls=NYIR_SCALAR_I64_RAW) int {
  ;; All calls in this demo have at most two arguments (32-bit NYIR IDs).
  mut int i = 0
  while i < args.len { store32(argv, args[i], 4*i) i += 1 }
  value(nyr_emit_extern_call(ir, symbol, argv, args.len, cls, out, err, ERROR_SIZE))
}

fn address() int {
  binary(NYIR_ADD_I64, get_local(BASE),
    binary(NYIR_MUL_I64, get_local(INDEX), constant(8)), NYIR_SCALAR_POINTER)
}
fn cell() int { value(nyr_emit_load_i64(ir, address(), 0, out, err, ERROR_SIZE)) }
fn set_cell(int v) { check(nyr_emit_store_i64(ir, address(), v, 0, err, ERROR_SIZE)) }

fn finish(int status) {
  emit_call("free", [get_local(BASE)], NYIR_SCALAR_POINTER)
  check(nyr_emit_return(ir, constant(status), err, ERROR_SIZE))
}

fn move_pointer(int delta) {
  if delta == 0 { return }
  def next = binary(NYIR_ADD_I64, get_local(INDEX), constant(delta))
  def below = compare(NYIR_CMP_LT, next, constant(0))
  def above = compare(NYIR_CMP_GE, next, constant(TAPE_SIZE))
  branch_if(binary(NYIR_OR_I64, below, above), BOUNDS)
  set_local(INDEX, next)
}

fn adjust_cell(int delta) {
  if delta % 256 == 0 { return }
  def sum = binary(NYIR_ADD_I64, cell(), constant((delta % 256 + 256) % 256))
  set_cell(binary(NYIR_AND_I64, sum, constant(255)))
}

;; Read bytes, not Unicode character indices: comments may contain UTF-8.
fn instruction(str source, int i) str { chr(load8(source, i)) }

fn compile_code(str source) {
  ;; The tape uses word-sized storage; cell values are still eight-bit.
  def tape = emit_call("calloc", [constant(TAPE_SIZE), constant(8)], NYIR_SCALAR_POINTER)
  set_local(BASE, tape)
  set_local(INDEX, constant(0))
  branch_if(compare(NYIR_CMP_NE, tape, constant(0)), ALLOCATED)
  check(nyr_emit_return(ir, constant(1), err, ERROR_SIZE))
  label(ALLOCATED)

  mut list<int> loops = []
  mut int i = 0
  while i < source.len {
    def op = instruction(source, i)
    if op == "+" || op == "-" || op == ">" || op == "<" {
      ;; Fold adjacent arithmetic or pointer movements into one operation.
      def bool arithmetic = op == "+" || op == "-"
      mut int delta = 0
      while i < source.len {
        def next = instruction(source, i)
        if arithmetic {
          if next != "+" && next != "-" { break }
        } else if next != ">" && next != "<" { break }
        delta += (next == "+" || next == ">") ? 1 : -1
        i += 1
      }
      if arithmetic { adjust_cell(delta) } else { move_pointer(delta) }
      continue
    }

    ;; Each source byte owns three positive label IDs.
    def start = 3*i + 1
    if op == "[" {
      if i+2 < source.len && (instruction(source, i+1) == "-" ||
          instruction(source, i+1) == "+") && instruction(source, i+2) == "]" {
        set_cell(constant(0))
        i += 3
        continue
      }
      loops = loops.append(start)
      label(start)
      branch_if(compare(NYIR_CMP_NE, cell(), constant(0)), start+1)
      branch(start+2)
      label(start+1)
    } else if op == "]" {
      if loops.len == 0 { fail("unexpected ']'", 2) }
      def int open = loops.pop()
      branch(open)
      label(open+2)
    } else if op == "." {
      emit_call("putchar", [cell()])
    } else if op == "," {
      def input = emit_call("getchar", [])
      ;; Only store actual bytes, regardless of how C int EOF is extended.
      def byte = binary(NYIR_AND_I64, input, constant(255))
      branch_if(compare(NYIR_CMP_EQ, input, byte), start)
      branch(start+1)
      label(start)
      set_cell(input)
      label(start+1)
    }
    i += 1
  }
  if loops.len != 0 { fail("missing ']'", 2) }
  finish(0)
  label(BOUNDS)
  finish(1)
}

fn emit_assembly(str requested) {
  if requested == "" { return }
  def bool stderr = requested == "stderr" || requested == "-"
  def path = stderr ? temp_dir() + "/ny-brainfuck-" + to_str(pid()) + ".s" : requested
  check(nyr_emit_assembly(ir, path, "rt_main", err, ERROR_SIZE), "emit Nyr assembly to '" + path + "'")
  if stderr {
    def assembly = file_read(path)
    file_remove(path)
    if !is_ok(assembly) { fail("cannot read generated assembly") }
    eprint(to_str(unwrap(assembly)))
  }
}

#main {
  mut spec = cli.app("brainfuck", "Run Brainfuck source with the Nyr JIT")
  spec = cli.add(spec, cli.optional_option("asm", "a", "Emit assembly to stderr or PATH", "path", "", "stderr"))
  spec = cli.add(spec, cli.option("code", "c", "Use inline Brainfuck CODE", "str", nil))
  spec = cli.add(spec, cli.positional("source", "Brainfuck source file", "path", false))
  spec = cli.add(spec, cli.rest("args"))
  def parsed = cli.parse(spec)
  if !bool(parsed.get("ok", false)) { eprint(cli.format_error(parsed)) exit(2) }
  if bool(parsed.get("help", false)) { print(to_str(parsed.get("text", ""))) exit(0) }

  def values = parsed.get("values", {})
  def provided = parsed.get("provided", {})
  def bool inline_code = provided.contains("code")
  def path = to_str(values.get("source", ""))
  if !inline_code && path == "" { fail("expected -c CODE or SOURCE.bf", 2) }
  if inline_code && path != "" { fail("-c CODE and SOURCE.bf are mutually exclusive", 2) }
  mut str source = to_str(values.get("code", ""))
  if !inline_code {
    def result = file_read(path)
    if !is_ok(result) { fail("cannot read source '" + path + "'") }
    source = to_str(unwrap(result))
  }

  ir = nyr_func_create()
  out = malloc(8)
  argv = malloc(8)
  err = zalloc(ERROR_SIZE)
  assert(ir != 0 && out != 0 && argv != 0 && err != 0, "allocate Nyr frontend state")
  defer { nyr_func_free(ir) free(out, argv, err) }

  compile_code(source)
  check(nyr_verify(ir, err, ERROR_SIZE), "verify Brainfuck NYIR")
  check(nyr_optimize(ir, NYR_OPT_O2, err, ERROR_SIZE), "optimize Brainfuck NYIR")
  check(nyr_verify(ir, err, ERROR_SIZE), "verify optimized Brainfuck NYIR")
  if provided.contains("asm") { emit_assembly(to_str(values.get("asm", ""))) }
  check(nyr_jit_run(ir, out, err, ERROR_SIZE), "run Brainfuck with Nyr JIT")
  if load64_i(out, 0) != 0 { eprint("Brainfuck runtime error") exit(1) }
}
