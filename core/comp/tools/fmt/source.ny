;; The legacy --check scanner and the source formatter intentionally differ.
module core.comp.tools.fmt.source(braces, diagnostic, format_source, migrate_operators)
use core
use core.str as str
use core.comp.tools.fmt.lex (lex_source)

fn _scan(str text, bool details) list {
   mut line = 1
   mut start = 0
   mut hidden = 0
   mut rows = []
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
      if c == 10 { line += 1 start = i continue }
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
            def first = i
            mut net = 0
            while i < text.len && load8(text,i) != 10 {
               def ch = load8(text,i)
               if ch == 125 { net += 1 }
               elif ch == 123 { net -= 1 }
               i += 1
            }
            if details && net > 0 && hidden < 64 {
               hidden += 1
               if hidden <= 6 {
                  rows = rows.append([line,first-start,net,str._substr(text,first,min(i,first+159))])
               }
            }
         }
      } elif c == 40 { parens += 1 }
      elif c == 41 && parens > 0 { parens -= 1 }
      elif c == 123 { depth += 1 }
      elif c == 125 {
         if depth > 0 { depth -= 1 }
         else { extra += 1 }
      }
   }
   [depth,extra,hidden,rows]
}

fn braces(str text) int {
   def result = _scan(text,false)
   result[0]+result[1]
}

fn diagnostic(str text,str path,str red,str yellow,str cyan,str reset) str {
   "Render a brace issue with byte columns and up to six comment excerpts."
   def result = _scan(text,true)
   if result[0]+result[1] == 0 { return "" }
   mut out = "\n"+red+"ISSUE"+reset+" "+path
   if result[2] > 0 {
      out += "\n  "+yellow+to_str(result[2])+reset+" semicolon-swallow bug(s):"
      for row in result[3] {
         out += "\n    "+cyan+"line "+to_str(row[0])+":"+to_str(row[1])+reset+
         " hides "+to_str(row[2])+" '}'  "+row[3]
      }
   }
   if result[0] > 0 { out += "\n  "+yellow+to_str(result[0])+reset+" unclosed '{'" }
   if result[1] > 0 { out += "\n  "+yellow+to_str(result[1])+reset+" extra '}'" }
   out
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
   if word == "struct" || word == "enum" || word == "impl" ||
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

fn _layout(str code,int outer_close) str {
   if str.startswith(code,"return(") { return "return "+str._substr(code,6,code.len) }
   if code.len < 3 || load8(code,code.len-1) != 123 { return code }
   def head = str.strip(str._substr(code,0,code.len-1))
   if str.startswith(head,"fn ") || head == "else" { return head+" {" }
   for key in ["if","elif","while","for","match"] {
      if head.len <= key.len || !str.startswith(head,key) { continue }
      def sep = load8(head,key.len)
      if sep != 40 && sep != 32 && sep != 9 { continue }
      mut expr = str.strip(str._substr(head,key.len,head.len))
      ; Strip only parentheses enclosing the entire condition.
      if expr.len > 2 && load8(expr,0) == 40 && outer_close == head.len-1 {
         expr = str.strip(str._substr(expr,1,expr.len-1))
      }
      return key+" "+expr+" {"
   }
   code
}

fn format_source(str source) str {
   "Render indentation, comment spacing and top-level formatter. Empty requests native recovery."
   if source.len > 262144 { return "" }
   def text = source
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
      mut comment_at = -1
      mut delta = 0
      mut outer_close = -1
      mut first = start
      while first < end && (load8(text,first) == 32 || load8(text,first) == 9) { first += 1 }
      while token < tokens.len && tokens[token]["start"] < end {
         def t = tokens[token]
         token += 1
         def int pos = t["start"]
         def c = load8(text,pos)
         if t["kind"] == "punctuation" {
            if _close(c) {
               delta -= 1
               if c == 41 && delta == 0 && outer_close < 0 { outer_close = pos-first }
            }
            elif c == 40 || c == 91 || c == 123 { delta += 1 }
         } elif t["kind"] == "comment" || t["kind"] == "literal" {
            ; Treat embedded newlines as part of this token, including blank lines.
            if t["end"] > end {
               end = t["end"]
               while end < text.len && load8(text,end) != 10 { end += 1 }
            }
            if c == 59 && comment_at < 0 { comment_at = pos }
         }
      }
      def raw = str._substr(text,start,end)
      mut line = str.strip(raw)
      if comment_at >= 0 {
         def code = _layout(str.strip(str._substr(text,start,comment_at)),outer_close)
         def comment = str.strip(str._substr(text,comment_at,end))
         line = code == "" ? comment : code+" "+comment
      } else { line = _layout(line,outer_close) }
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

fn migrate_operators(str source) str {
   "Rewrite legacy carets in Ny code, preserving literal and comment tokens."
   if source.len > 262144 { return "" }
   if str.find(source,"**") >= 0 || str.find(source,"^") < 0 { return source }
   def scan = lex_source(source,"ny",50000,1)
   if !scan.get("ok",false) { return "" }
   mut pieces = []
   mut start = 0
   for token in scan["tokens"] {
      def pos = token["start"]
      if pos < start || load8(source,pos) != 94 { continue }
      if token["kind"] == "comment" || token["kind"] == "literal" { continue }
      def pair = pos+1 < source.len && load8(source,pos+1) == 94
      pieces = pieces.append(str._substr(source,start,pos))
      pieces = pieces.append(pair ? "^" : "**")
      start = pos+(pair ? 2 : 1)
   }
   pieces = pieces.append(str._substr(source,start,source.len))
   str.join(pieces,"")
}
