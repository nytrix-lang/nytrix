;; Ny-owned structural analysis command; the C launcher supplies source paths.
module core.comp.tools.fmt.worker()
use core
use core.comp.tools.fmt.structure (analyze_structure)
use core.comp.tools.fmt.analysis (analyze_source)
use core.os.args (positionals)
use core.os (file_read, exit)
use core.str (endswith)
use core.math.parse.data.json (json_encode)

fn _report(str path, dict result, str schema) dict {
   mut output = dict(4)
   output["schema"] = schema
   output["path"] = path
   output["result"] = result
   output
}

fn _read_error(str path, str schema) dict {
   mut result = dict(4)
   result["ok"] = false
   result["complete"] = false
   result["error"] = "could not read source"
   _report(path, result, schema)
}

fn _render_diagnostic(str path, dict issue) {
   print(path + ":" + to_str(int(issue.get("line",1))) + ":" + to_str(int(issue.get("column",1))) + ": " + to_str(issue.get("severity","error")) + " [" + to_str(issue.get("code","")) + "]: " + to_str(issue.get("message","")))
   def hint = to_str(issue.get("hint", ""))
   if hint.len > 0 { print("  hint: " + hint) }
}

fn _main() int {
   def arguments = positionals()
   mut json = false
   mut analysis = false
   mut paths = []
   for argument in arguments {
      def path = to_str(argument)
      if path == "--json" { json = true }
      else if path == "--analysis" { analysis = true }
      else { paths = paths.append(path) }
   }
   if paths.len == 0 { print("ny fmt --structure: no source files selected") return 2 }
   def schema = analysis ? "ny-fmt.analysis.v1" : "ny-fmt.structure.v1"
   mut failures = 0
   for item in paths {
      def path = to_str(item)
      match file_read(path) {
         err(_) -> {
            failures += 1
            if json { print(json_encode(_read_error(path,schema))) }
            else { print(path + ": error: could not read source") }
         }
         ok(source) -> {
            def language = endswith(path,".c") || endswith(path,".h") ? "c" : "ny"
            def result = analysis ? analyze_source(source, language) : analyze_structure(source, language)
            if !bool(result["ok"]) { failures += 1 }
            if json { print(json_encode(_report(path,result,schema))) }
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

#main { exit(_main()) }
