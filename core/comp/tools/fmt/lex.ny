;; Keywords: compiler formatter lexer C Nytrix spans lossless
;; Lossless byte-span lexer shared by formatter and source analysis passes.
module core.comp.tools.fmt.lex(lex_source)
use core
use core.str (byte_at, utf8_valid, ascii_is_digit)

fn _space(int c) bool { c == 32 || c == 9 || c == 10 || c == 13 || c == 11 || c == 12 }

fn _word(int c) bool {
   (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c >= 128
}

fn _at(str source, int i) int { i < source.len ? byte_at(source, i) : -1 }

fn _ny_block_comment_end(str source, int i) int {
   "Scan a `;{ ... };` comment opened at i. Returns the end offset, or -1 when unterminated."
   i += 2
   while i < source.len {
      if _at(source, i) == 125 {
         mut tail = i + 1
         while _at(source, tail) == 32 || _at(source, tail) == 9 || _at(source, tail) == 13 { tail += 1 }
         if _at(source, tail) == 59 { return tail + 1 }
      }
      i += 1
   }
   -1
}

fn _line_comment_end(str source, str language, int i) int {
   "Scan a line comment to (not including) its newline; C joins escaped newlines."
   i += 1
   while i < source.len && _at(source, i) != 10 {
      ;; C translation phase two joins escaped newlines inside comments.
      if language == "c" && _at(source, i) == 92 && _at(source, i + 1) == 10 { i += 2 }
      elif language == "c" && _at(source, i) == 92 && _at(source, i + 1) == 13 && _at(source, i + 2) == 10 { i += 3 }
      else { i += 1 }
   }
   i
}

fn _literal_end(str source, str language, int i) int {
   "Scan a (possibly f-prefixed or triple-quoted) literal at i. Returns the end offset, or -1 when unterminated."
   if _at(source, i) == 102 { i += 1 }
   def quote = _at(source, i)
   def triple = language == "ny" && _at(source, i + 1) == quote && _at(source, i + 2) == quote
   i += triple ? 3 : 1
   while i < source.len {
      def ch = _at(source, i)
      if !triple && ch == 92 {
         i += 1
         if i < source.len { i += 1 }
      } elif ch == quote && (!triple || (_at(source, i + 1) == quote && _at(source, i + 2) == quote)) {
         return i + (triple ? 3 : 1)
      } else { i += 1 }
   }
   -1
}

fn _word_end(str source, int i) int {
   i += 1
   while i < source.len && (_word(_at(source, i)) || ascii_is_digit(_at(source, i))) { i += 1 }
   i
}

fn _scan_token(str source, str language, int i) list {
   "Scan one token at i. Returns [kind, end, error]; error is empty when the token is well formed."
   def c = _at(source, i)
   def next = _at(source, i + 1)
   if _space(c) {
      mut j = i + 1
      while j < source.len && _space(_at(source, j)) { j += 1 }
      return ["whitespace", j, ""]
   }
   if language == "ny" && c == 59 && next == 123 {
      def j = _ny_block_comment_end(source, i)
      return j < 0 ? ["comment", source.len, "unterminated block comment; close with };"] : ["comment", j, ""]
   }
   if language == "ny" && i == 0 && c == 35 && next == 33 {
      mut j = i
      while j < source.len && _at(source, j) != 10 { j += 1 }
      return ["comment", j, ""]
   }
   if (language == "ny" && c == 59) || (language == "c" && c == 47 && next == 47) {
      return ["comment", _line_comment_end(source, language, i), ""]
   }
   if language == "c" && c == 47 && next == 42 {
      mut j = i + 2
      while j < source.len && !(_at(source, j) == 42 && _at(source, j + 1) == 47) { j += 1 }
      return j == source.len ? ["comment", j, "unterminated block comment"] : ["comment", j + 2, ""]
   }
   if c == 34 || c == 39 || (language == "ny" && c == 102 && (next == 34 || next == 39)) {
      def j = _literal_end(source, language, i)
      return j < 0 ? ["literal", source.len, "unterminated literal"] : ["literal", j, ""]
   }
   if _word(c) { return ["identifier", _word_end(source, i), ""] }
   if ascii_is_digit(c) { return ["number", _word_end(source, i), ""] }
   ["punctuation", i + 1, ""]
}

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
      def scanned = _scan_token(source, language, i)
      str error = scanned[2]
      i = scanned[1]
      tokens = tokens.append({"kind":scanned[0],"start":start,"end":i,"line":first_line,"column":first_column})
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
