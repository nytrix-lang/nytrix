;; Keywords: compiler formatter syntax structure diagnostics recovery
;; Bounded delimiter analysis with lexical isolation and source-span diagnostics.
module core.compiler.tools.fmt.structure(analyze_structure)
use core
use core.compiler.tools.fmt.lex (lex_source)
use core.str (byte_at, chr, find)

fn _open_kind(int c) int {
   if c == 40 { return 0 }
   if c == 91 { return 1 }
   if c == 123 { return 2 }
   -1
}

fn _close_kind(int c) int {
   if c == 41 { return 0 }
   if c == 93 { return 1 }
   if c == 125 { return 2 }
   -1
}

fn _closer(int kind) str { chr(kind == 0 ? 41 : kind == 1 ? 93 : 125) }

fn _diagnostic(dict token, str code, str message, str expected, str actual, str hint) dict {
   {"code":code,"severity":"error","start":int(token["start"]),"end":int(token["end"]),
      "line":int(token["line"]),"column":int(token["column"]),"message":message,
      "expected":expected,"actual":actual,"hint":hint}
}

fn _analyze_lexed(str source, str language, dict lexed, int max_depth, int max_diagnostics) dict {
   "Check (), [] and {} without interpreting comment or literal contents.
   Diagnostics use half-open byte spans and one-based byte columns. Each opener
   enters/leaves the stack once. Recovery discards conflicting openers and
   consumes their later closers without emitting a cascade of derived errors.
   C preprocessor inputs must be preprocessed before structural analysis."
   if !bool(lexed["ok"]) {
      return {"ok":false,"complete":false,"diagnostics":lexed["diagnostics"],"pairs":[],"recovered":false}
   }
   mut diagnostics = []
   mut pairs = []
   mut stack = []
   mut counts = [0,0,0]
   mut recovery = [0,0,0]
   mut complete = true
   mut recovered = false
   def origin = {"start":0,"end":0,"line":1,"column":1}
   if max_depth < 1 || max_diagnostics < 1 {
      return {"ok":false,"complete":false,"pairs":[],"recovered":false,
         "diagnostics":[_diagnostic(origin,"NYSTR0001","invalid structural analysis budget", "positive limits", "nonpositive limit", "use limits of at least one")]}
   }
   ;; Conditional branches and line-splicing change C token boundaries. An
   ;; unprocessed source must never produce a misleading structural pass.
   if language == "c" {
      mut directive = false
      for token in lexed["tokens"] {
         if to_str(token["kind"]) == "punctuation" && byte_at(source, int(token["start"])) == 35 { directive = true }
      }
      if directive || find(source, "\\\n") >= 0 || find(source, "\\\r\n") >= 0 {
         return {"ok":false,"complete":false,"pairs":[],"recovered":false,
            "diagnostics":[_diagnostic(origin,"NYSTR0002","C source requires preprocessing", "preprocessed C", "preprocessor input", "preprocess with the compilation database flags before analyzing structure")]}
      }
   }
   for token in lexed["tokens"] {
      if to_str(token["kind"]) != "punctuation" { continue }
      if diagnostics.len >= max_diagnostics { complete = false break }
      def at = int(token["start"])
      def c = byte_at(source, at)
      def opened = _open_kind(c)
      if opened >= 0 {
         if stack.len >= max_depth {
            diagnostics = diagnostics.append(_diagnostic(token,"NYSTR0003","nesting budget exhausted", "shallower source", chr(c), "reduce nesting or increase the analysis depth limit"))
            complete = false
            break
         }
         stack = stack.append({"kind":opened,"token":token})
         counts[opened] = int(counts[opened]) + 1
         continue
      }
      def closed = _close_kind(c)
      if closed < 0 { continue }
      if int(counts[closed]) == 0 {
         if int(recovery[closed]) > 0 { recovery[closed] = int(recovery[closed]) - 1 continue }
         diagnostics = diagnostics.append(_diagnostic(token,"NYSTR0004","unexpected closing delimiter", "expression or opening delimiter", chr(c), "remove this delimiter or add its opening delimiter"))
         recovered = true
         continue
      }
      def top = stack.get(stack.len - 1)
      if int(top["kind"]) != closed {
         mut issue = _diagnostic(token,"NYSTR0005","mismatched closing delimiter", _closer(int(top["kind"])), chr(c), "close the inner construct before closing the outer construct")
         issue["related"] = top["token"]
         diagnostics = diagnostics.append(issue)
         recovered = true
         while stack.len > 0 && int(stack.get(stack.len - 1)["kind"]) != closed {
            def discarded = pop(stack)
            def kind = int(discarded["kind"])
            counts[kind] = int(counts[kind]) - 1
            recovery[kind] = int(recovery[kind]) + 1
         }
      }
      def matching = pop(stack)
      counts[closed] = int(counts[closed]) - 1
      pairs = pairs.append({"open":matching["token"],"close":token})
   }
   if complete {
      while stack.len > 0 && diagnostics.len < max_diagnostics {
         def missing = pop(stack)
         diagnostics = diagnostics.append(_diagnostic(missing["token"],"NYSTR0006","unclosed delimiter", _closer(int(missing["kind"])), "end of source", "add the closing delimiter for this construct"))
      }
      if stack.len > 0 { complete = false }
   }
   {"ok":complete && diagnostics.len == 0,"complete":complete,"diagnostics":diagnostics,"pairs":pairs,"recovered":recovered}
}

fn analyze_structure(str source, str language="ny", int max_depth=4096, int max_diagnostics=128, bool include_lexical=false) dict {
   "Analyze delimiters once; optionally expose lexical facts to other analysis passes."
   def lexed = lex_source(source, language, 1000000, max_diagnostics)
   mut result = _analyze_lexed(source, language, lexed, max_depth, max_diagnostics)
   if include_lexical { result["lexical"] = lexed }
   result
}
