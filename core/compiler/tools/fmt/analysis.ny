;; Keywords: compiler formatter analysis C Nytrix security hygiene coverage
;; Shared source analysis with explicit coverage and exact diagnostic spans.
module core.compiler.tools.fmt.analysis(analyze_source)
use core
use core.compiler.tools.fmt.structure (analyze_structure)
use core.str (byte_at)

fn _finding(str code, str severity, int start, int end, int line, int column, str message, str hint) dict {
   {"code":code,"severity":severity,"start":start,"end":end,"line":line,"column":column,"message":message,"hint":hint}
}

fn _bidi(str source, int i, int end) bool {
   if i + 2 >= end || byte_at(source,i) != 226 { return false }
   def second = byte_at(source,i + 1)
   def third = byte_at(source,i + 2)
   (second == 128 && third >= 170 && third <= 174) ||
   (second == 129 && third >= 166 && third <= 169)
}

fn analyze_source(str source, str language="ny", int max_diagnostics=128) dict {
   "Analyze C or Ny lexical boundaries, delimiters and source safety.
   Coverage describes the checks performed ; this API does not claim type or
   dataflow verification. C directives/line splices require preprocessing.
   Comments and literals are protected from whitespace style findings. Actual
   bidi override/isolate characters remain visible as source-security findings."
   def structural = analyze_structure(source, language, 4096, max_diagnostics, true)
   def lexed = structural["lexical"]
   mut findings = structural["diagnostics"]
   mut complete = bool(structural["complete"])
   mut lines = 1
   mut column = 1
   mut line = 1
   if bool(lexed["ok"]) {
      for token in lexed["tokens"] {
         def kind = to_str(token["kind"])
         def protected = kind == "comment" || kind == "literal"
         def end = int(token["end"])
         mut position = int(token["start"])
         mut spaces = -1
         mut space_column = 0
         while position < end {
            if findings.len >= max_diagnostics { complete = false break }
            def c = byte_at(source,position)
            if _bidi(source, position, end) {
               findings = findings.append(_finding("NYLINT2001",protected ? "warning" : "error",position,position + 3,line,column,
                     "bidirectional source control can disguise displayed code",
                     "use a visible escape for this character and review the surrounding source"))
            }
            if kind == "whitespace" {
               if c == 32 || c == 9 {
                  if spaces < 0 { spaces = position space_column = column }
               } else {
                  if spaces >= 0 && (c == 10 || c == 13) {
                     findings = findings.append(_finding("NYLINT1001","warning",spaces,position,line,space_column,
                           "trailing whitespace outside a literal or comment","remove the trailing spaces or tabs"))
                  }
                  spaces = -1
               }
            }
            if c == 10 { line += 1 lines += 1 column = 1 }
            else { column += 1 }
            position += 1
         }
         if !complete && findings.len >= max_diagnostics { break }
         if kind == "whitespace" && spaces >= 0 && end == source.len && findings.len < max_diagnostics {
            findings = findings.append(_finding("NYLINT1001","warning",spaces,end,line,space_column,
                  "trailing whitespace outside a literal or comment","remove the trailing spaces or tabs"))
         }
      }
   }
   {"ok":bool(structural["ok"]) && findings.len == 0 && complete,"complete":complete,
      "diagnostics":findings,"metrics":{"bytes":source.len,"lines":lines,"tokens":lexed["tokens"].len},
      "coverage":{"lexical":bool(lexed["ok"]),"delimiters":bool(structural["complete"]),"types":false,"dataflow":false}}
}
