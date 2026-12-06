;; Keywords: compiler formatter lexer C Nytrix spans lossless
;; Lossless byte-span lexer shared by formatter and source analysis passes.
module core.compiler.tools.fmt.lex(lex_source)
use core
use core.str (byte_at, utf8_valid)

fn _space(int c) bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12 }

fn _word(int c) bool {
   (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 128
}

fn _digit(int c) bool { c >= 48 && c <= 57 }

fn _at(str source, int i) int { i < source.len ? byte_at(source, i) : -1 }

fn lex_source(str source, str language="ny", int max_tokens=1000000, int max_diagnostics=128) dict {
   "Return lossless tokens with byte offsets and one-based source locations.
   Tokens partition the original buffer, including comments and whitespace.
   Incomplete literals/comments retain their entire span and emit a diagnostic.
   This lexical layer does not infer types or rewrite source."
   if max_diagnostics < 1 {
      return {"ok":false,"tokens":[],"diagnostics":[{"code":"NYLEX0006","start":0,"end":0,
               "line":1,"column":1,"message":"diagnostic budget must be positive"}],"consumed":0}
   }
   if language != "c" && language != "ny" {
      return {"ok":false,"tokens":[],"diagnostics":[{"code":"NYLEX0001","start":0,"end":0,
               "line":1,"column":1,"message":"language must be c or ny"}],"consumed":0}
   }
   mut tokens = []
   mut diagnostics = []
   mut i = 0
   mut line = 1
   mut column = 1
   if !utf8_valid(source) {
      diagnostics = diagnostics.append({"code":"NYLEX0002","start":0,"end":source.len,
            "line":1,"column":1,"message":"source is not valid UTF-8"})
   }
   while i < source.len {
      if diagnostics.len >= max_diagnostics { break }
      if tokens.len >= max_tokens {
         diagnostics = diagnostics.append({"code":"NYLEX0003","start":i,"end":source.len,
               "line":line,"column":column,"message":"token budget exhausted"})
         break
      }
      def start = i
      def first_line = line
      def first_column = column
      def c = _at(source, i)
      def next = _at(source, i + 1)
      mut kind = "punctuation"
      mut error = ""
      if _space(c) {
         kind = "whitespace"
         i += 1
         while i < source.len && _space(_at(source, i)) { i += 1 }
      } elif language == "ny" && c == 59 && next == 123 {
         kind = "comment"
         i += 2
         mut closed = false
         while i < source.len {
            if diagnostics.len >= max_diagnostics { break }
            if _at(source, i) == 125 {
               mut tail = i + 1
               while _at(source, tail) == 32 || _at(source, tail) == 9 || _at(source, tail) == 13 { tail += 1 }
               if _at(source, tail) == 59 {
                  i = tail + 1
                  closed = true
                  break
               }
            }
            i += 1
         }
         if !closed { error = "unterminated block comment; close with };" }
      } elif language == "ny" && i == 0 && c == 35 && next == 33 {
         kind = "comment"
         while i < source.len && _at(source, i) != 10 { i += 1 }
      } elif (language == "ny" && c == 59) || (language == "c" && c == 47 && next == 47) {
         kind = "comment"
         i += 1
         while i < source.len && _at(source, i) != 10 {
            ;; C translation phase two joins escaped newlines inside comments.
            if language == "c" && _at(source, i) == 92 && _at(source, i + 1) == 10 { i += 2 }
            elif language == "c" && _at(source, i) == 92 && _at(source, i + 1) == 13 && _at(source, i + 2) == 10 { i += 3 }
            else { i += 1 }
         }
      } elif language == "c" && c == 47 && next == 42 {
         kind = "comment"
         i += 2
         while i < source.len && !(_at(source, i) == 42 && _at(source, i + 1) == 47) { i += 1 }
         if i == source.len { error = "unterminated block comment" }
         else { i += 2 }
      } elif c == 34 || c == 39 || (language == "ny" && c == 102 && (next == 34 || next == 39)) {
         kind = "literal"
         def prefixed = c == 102
         if prefixed { i += 1 }
         def quote = _at(source, i)
         def triple = language == "ny" && _at(source, i + 1) == quote && _at(source, i + 2) == quote
         i += triple ? 3 : 1
         mut closed = false
         while i < source.len {
            if diagnostics.len >= max_diagnostics { break }
            def ch = _at(source, i)
            if !triple && ch == 92 {
               i += 1
               if i < source.len { i += 1 }
            } elif ch == quote && (!triple || (_at(source, i + 1) == quote && _at(source, i + 2) == quote)) {
               i += triple ? 3 : 1
               closed = true
               break
            } else { i += 1 }
         }
         if !closed { error = "unterminated literal" }
      } elif _word(c) {
         kind = "identifier"
         i += 1
         while i < source.len && (_word(_at(source, i)) || _digit(_at(source, i))) { i += 1 }
      } elif _digit(c) {
         kind = "number"
         i += 1
         while i < source.len && (_word(_at(source, i)) || _digit(_at(source, i))) { i += 1 }
      } else {
         i += 1
      }
      tokens = tokens.append({"kind":kind,"start":start,"end":i,"line":first_line,"column":first_column})
      if error.len > 0 {
         diagnostics = diagnostics.append({"code":"NYLEX0004","start":start,"end":i,
               "line":first_line,"column":first_column,"message":error})
      }
      mut position = start
      while position < i {
         if _at(source, position) == 0 && diagnostics.len < max_diagnostics {
            diagnostics = diagnostics.append({"code":"NYLEX0005","start":position,"end":position + 1,
                  "line":line,"column":column,"message":"NUL byte in source"})
         }
         if _at(source, position) == 10 { line += 1 column = 1 }
         else { column += 1 }
         position += 1
      }
   }
   {"ok":diagnostics.len == 0,"tokens":tokens,"diagnostics":diagnostics,"consumed":i}
}
