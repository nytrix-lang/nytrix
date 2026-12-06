use core
use core.os.args as cli
use core.os.fs as fs
use core.os.process as process
use core.os.subprocess (run_capture)
use core.os.time as time

def _EDITOR_SOURCE = "etc/labs/editor.ny"

fn _editor_jit(str compiler) int {
   process.run(compiler, [compiler, "--native-only", "-O0", _EDITOR_SOURCE])
}

fn _report_write_failure(str path) {
   eprint("editor probe: could not write " + path)
}

#main {
   def argv = cli.positionals()
   if argv.len != 1 || to_str(argv.get(0, "")).len == 0 {
      eprint("usage: editor-probe-run.ny COMPILER")
      exit(2)
   }
   def str compiler = to_str(argv.get(0))
   def raw_trace_dir = env("NYTRIX_TEST_TRACE_DIR")
   if !is_str(raw_trace_dir) || raw_trace_dir.len == 0 {
      exit(_editor_jit(compiler))
   }
   def str trace_dir = raw_trace_dir

   if !fs.is_dir(trace_dir) {
      match fs.make_dir(trace_dir) {
         ok(_) -> { }
         err(_) -> {
            if !fs.is_dir(trace_dir) { exit(_editor_jit(compiler)) }
         }
      }
   }

   def binary = trace_dir + "/editor-probe.bin"
   def temporary = binary + ".tmp"
   def lock = trace_dir + "/editor-probe.lock"
   def failed = trace_dir + "/editor-probe.failed"
   def build_log = trace_dir + "/editor-probe.log"
   mut waited = 0

   while !fs.is_file(binary) {
      if fs.is_file(failed) { exit(_editor_jit(compiler)) }
      match fs.make_dir(lock) {
         ok(_) -> { break }
         err(_) -> { }
      }
      waited += 1
      if waited > 3000 { exit(_editor_jit(compiler)) }
      time.msleep(200)
   }

   if fs.is_file(binary) {
      exit(process.run(binary, [binary, _EDITOR_SOURCE]))
   }

   def build = run_capture([compiler, "--native-only", "-O0", "--run=none",
      "--output=" + temporary, _EDITOR_SOURCE], [], nil, false)
   if is_err(file_write(build_log, to_str(build.get("stdout", "")))) {
      _report_write_failure(build_log)
   }

   mut built = int(build.get("code", 127)) == 0 && fs.is_file(temporary)
   if built {
      match fs.rename(temporary, binary) {
         ok(_) -> { built = fs.is_file(binary) }
         err(_) -> { built = false }
      }
   }

   if !built {
      if is_err(file_write(failed, "editor probe AOT build failed\n")) {
         _report_write_failure(failed)
      }
   }

   match fs.remove_dir(lock) {
      ok(_) -> { }
      err(_) -> { eprint("editor probe: could not release build lock " + lock) }
   }

   if built { exit(process.run(binary, [binary, _EDITOR_SOURCE])) }
   exit(_editor_jit(compiler))
}
