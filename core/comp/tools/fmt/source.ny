;; The legacy --check scanner and the source formatter intentionally differ.
module core.comp.tools.fmt.source(braces, format_source)
use core
use core.str as str
use core.comp.tools.fmt.lex (lex_source)

fn braces(str text) int {
   "Count unclosed and extra braces using the command's semicolon and quote rules."
   mut depth = 0
   mut extra = 0
   mut parens = 0
   mut quoted = 0
   mut escaped = false
   mut block = false
   mut i = 0
   while i < text.len {
      def c = load8(text,i)
      i += 1
      if c == 10 { continue }
      if block {
         if c == 125 && i < text.len && load8(text,i) == 59 {
            block = false
            i += 1
         }
      } elif quoted != 0 {
         if escaped { escaped = false }
         elif c == 92 { escaped = true }
         elif c == quoted { quoted = 0 }
      } elif c == 34 || c == 39 { quoted = c }
      elif c == 59 && parens == 0 {
         if i < text.len && load8(text,i) == 123 {
            block = true
            i += 1
         } else {
            while i < text.len && load8(text,i) != 10 { i += 1 }
         }
      } elif c == 40 { parens += 1 }
      elif c == 41 && parens > 0 { parens -= 1 }
      elif c == 123 { depth += 1 }
      elif c == 125 {
         if depth > 0 { depth -= 1 }
         else { extra += 1 }
      }
   }
   depth+extra
}

fn _top(str line) str {
   def c = load8(line,0)
   if c == 59 { return "comment" }
   if c == 64 { return "fn" }
   if line == "}" || line == "]" || line == ")" { return "close" }
   mut i = 0
   while i < line.len && str.ascii_is_alpha(load8(line,i)) { i += 1 }
   def word = str._substr(line,0,i)
   if word == "fn" || word == "use" || word == "module" { return word }
   if word == "struct" || word == "layout" || word == "enum" || word == "impl" ||
      word == "operator" || word == "if" { return "decl" }
   if word == "def" || word == "mut" { return "def" }
   "statement"
}

fn _blank(str prev, str cur) bool {
   if prev == "" || cur == "close" { return false }
   if cur == "comment" { return prev != "comment" }
   if cur == "module" || cur == "use" { return prev == "close" || prev == "statement" }
   if cur == "fn" || cur == "decl" {
      return prev == "use" || prev == "close" || prev == "def" || prev == "fn" ||
         prev == "statement" || (prev == "decl" && cur == "decl")
   }
   prev == "use" || prev == "close" || prev == "decl"
}

fn _close(int c) bool { c == 41 || c == 93 || c == 125 }

fn format_source(str source) str {
   "Render indentation, comment spacing and top-level formatter. Empty requests native recovery."
   if source.len > 262144 { return "" }
   def text = str.str_replace(str.str_replace(source,"\r",""),"\t","   ")
   def lexed = lex_source(text,"ny",50000,1)
   if !lexed.get("ok",false) { return "" }
   def list tokens = lexed["tokens"]
   mut out = []
   mut depth = 0
   mut prev = ""
   mut pending = false
   mut token = 0
   mut total = 0
   mut start = 0
   while start < text.len {
      mut end = start
      while end < text.len && load8(text,end) != 10 { end += 1 }
      def raw = str._substr(text,start,end)
      mut line = str.strip(raw)
      mut delta = 0
      while token < tokens.len && tokens[token]["start"] < end {
         def t = tokens[token]
         token += 1
         def int pos = t["start"]
         def c = load8(text,pos)
         if t["kind"] == "punctuation" {
            if _close(c) { delta -= 1 }
            elif c == 40 || c == 91 || c == 123 { delta += 1 }
         } elif t["kind"] == "comment" || t["kind"] == "literal" {
            if t["end"] > end { return "" }
            if c == 59 {
               def code = str.strip(str._substr(text,start,pos))
               def comment = str.strip(str._substr(text,pos,end))
               line = code == "" ? comment : code+" "+comment
            }
         }
      }
      start = end+1
      if line == "" {
         if raw != "" { pending = true }
         continue
      }
      def indent = max(0,depth-(_close(load8(line,0)) ? 1 : 0))
      if indent > 512 { return "" }
      if indent == 0 {
         def cur = _top(line)
         pending = _blank(prev,cur)
         prev = cur
      }
      if pending && out.len > 0 { out = out.append("") }
      pending = false
      total += indent*3+line.len+2
      if total > 1048576 { return "" }
      out = out.append(str.repeat("   ",indent)+line)
      depth = max(0,depth+delta)
   }
   str.join(out,"\n")+"\n"
}
