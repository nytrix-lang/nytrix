#!/usr/bin/env ny
;; Keywords: overview comptime pattern matching collections
;; A compile-time opcode decoded through ordinary collection code.
struct Instr { i32 op, i32 arg }
def int base = 0x1000
def list<int> code = [0x12, 0x24, 0x42, 0x9f, 0x00]
def int end = comptime { base + code.len * sizeof(Instr) }
def list<str> trace = code.map(fn(i32 op) str match op {
  0x00 -> "halt"
  0x10..0x1f -> "load"
  0x20..0x2f -> "math"
  0x80..0xff -> "sys"
  _ -> "data"
})
for i in 0..(trace.len - 1) {
  print(f"{base + i * sizeof(Instr)}/{end}: {trace[i]=} {code[i]=}")
}
