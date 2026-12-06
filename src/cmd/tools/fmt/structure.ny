;; Ny-owned structural analysis command; the C launcher supplies source paths.
use core
use core.compiler.tools.fmt.structure (analyze_structure)
use core.os.args (positionals)
use core.os (file_read, exit)
use core.str (endswith)
use core.math.parse.data.json (json_encode)

fn _report(str path, dict result) dict {
   mut output = dict(4)
   output["schema"] = "ny-fmt.structure.v1"
   output["path"] = path
   output["result"] = result
   output
}

fn _read_error(str path) dict {
   mut result = dict(4)
   result["ok"] = false
   result["complete"] = false
   result["error"] = "could not read source"
   _report(path, result)
}

fn _render_diagnostic(str path, dict issue) {
   print(path + ":" + to_str(int(issue.get("line",1))) + ":" + to_str(int(issue.get("column",1))) + ": error [" + to_str(issue.get("code","")) + "]: " + to_str(issue.get("message","")))
   def hint = to_str(issue.get("hint", ""))
   if hint.len > 0 { print("  hint: " + hint) }
}

fn main() int {
   def arguments = positionals()
   mut json = false
   mut paths = []
   for argument in arguments {
      def path = to_str(argument)
      if path == "--json" { json = true }
      else { paths = paths.append(path) }
   }
   if paths.len == 0 { print("ny fmt --structure: no source files selected") return 2 }
   mut failures = 0
   for item in paths {
      def path = to_str(item)
      match file_read(path) {
         err(_) -> {
            failures += 1
            if json { print(json_encode(_read_error(path))) }
            else { print(path + ": error: could not read source") }
         }
         ok(source) -> {
            def language = endswith(path,".c") || endswith(path,".h") ? "c" : "ny"
            def result = analyze_structure(source, language)
            if !bool(result["ok"]) { failures += 1 }
            if json { print(json_encode(_report(path,result))) }
            else {
               for issue in result["diagnostics"] {
                  _render_diagnostic(path, issue)
               }
            }
         }
      }
   }
   if !json { print("structure: " + to_str(paths.len) + " file(s), " + to_str(failures) + " with errors or incomplete analysis") }
   failures > 0 ? 1 : 0
}

exit(main())
