;; Pure ny-fmt pattern audit helpers. File walking and issue emission stay
;; in the native formatter; the worker evaluates these line predicates.
module core.comp.tools.fmt.audit(truthy_env, eager_default, legacy_calls,
   receiver_rewrite_calls, zero_arg_method_properties, pattern_counts,
   suggest_param_type, suggest_return_type, discarded_list_update,
   empty_dict_binding, receiver_set_call, issue_text, more_text, summary_text, pressure_text)
use core
use core.str (_substr)

fn _byte(str s, int i) int {
   if i < 0 || i >= s.len { return 0 }
   load8(s,i) & 255
}

fn _space(int c) bool {
   c == 32 || (c >= 9 && c <= 13)
}

fn _alpha(int c) bool {
   (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
}

fn _digit(int c) bool { c >= 48 && c <= 57 }

fn _alnum(int c) bool { _alpha(c) || _digit(c) }

fn _ident(int c) bool { _alnum(c) || c == 95 }

fn _has(str haystack, str needle) bool {
   if needle.len == 0 { return true }
   if needle.len > haystack.len { return false }
   mut int p = 0
   while p + needle.len <= haystack.len {
      mut int i = 0
      while i < needle.len && _byte(haystack,p+i) == _byte(needle,i) { i += 1 }
      if i == needle.len { return true }
      p += 1
   }
   false
}

fn _matches(str s, int at, str text) bool {
   if at < 0 || at + text.len > s.len { return false }
   mut int i = 0
   while i < text.len && _byte(s,at+i) == _byte(text,i) { i += 1 }
   i == text.len
}

fn _in_names(str name, list names) bool {
   for item in names {
      if name == to_str(item) { return true }
   }
   false
}

;; Find needle outside quotes/comments starting at a byte offset.
fn _find_outside_at(str s, str needle, int from) int {
   if needle.len == 0 || from < 0 || from >= s.len { return -1 }
   mut int p = from
   mut int quote = 0
   mut int esc = 0
   while p < s.len {
      def int ch = _byte(s,p)
      if quote == 0 && ch == 47 && _byte(s,p+1) == 47 { return -1 }
      if quote != 0 {
         if esc != 0 { esc = 0 }
         elif ch == 92 { esc = 1 }
         elif ch == quote { quote = 0 }
         p += 1
         continue
      }
      if ch == 34 || ch == 39 {
         quote = ch
         p += 1
         continue
      }
      if _matches(s,p,needle) { return p }
      p += 1
   }
   -1
}

fn _find_outside(str s, str needle) int {
   _find_outside_at(s,needle,0)
}

fn _count_outside(str s, str needle) int {
   if needle.len == 0 { return 0 }
   mut int count = 0
   mut int p = 0
   while p < s.len {
      def int hit = _find_outside_at(s,needle,p)
      if hit < 0 { break }
      count += 1
      p = hit + needle.len
   }
   count
}

fn _scan_ctx(int quote, int esc, int ch) list {
   if quote == 0 { return [quote,esc,1] }
   mut int q = quote
   mut int e = esc
   if e != 0 { e = 0 }
   elif ch == 92 { e = 1 }
   elif ch == q { q = 0 }
   [q,e,1]
}

fn _count_named_call(str line, str name, bool allow_free,
   bool allow_receiver) int {
   if line.len == 0 || name.len == 0 { return 0 }
   mut int count = 0
   mut int quote = 0
   mut int esc = 0
   mut int i = 0
   while i < line.len {
      def int ch = _byte(line,i)
      if quote == 0 && ch == 59 { break }
      if quote != 0 {
         def list state = _scan_ctx(quote,esc,ch)
         quote = int(state[0])
         esc = int(state[1])
         i += 1
         continue
      }
      if ch == 34 || ch == 39 {
         quote = ch
         i += 1
         continue
      }
      if !(_alpha(ch) || ch == 95) {
         i += 1
         continue
      }
      def int start = i
      i += 1
      while _ident(_byte(line,i)) { i += 1 }
      def int end = i
      mut int look = end
      while _byte(line,look) == 32 || _byte(line,look) == 9 { look += 1 }
      if _byte(line,look) != 40 {
         i = end
         continue
      }
      if end - start == name.len && _matches(line,start,name) {
         def int prev = start == 0 ? 0 : _byte(line,start - 1)
         def bool receiver = prev == 46
         def bool free_call = !receiver && !_alnum(prev) && prev != 95
         mut int before = start
         while before > 0 && _space(_byte(line,before - 1)) { before -= 1 }
         if before >= 2 && _byte(line,before - 2) == 102 &&
         _byte(line,before - 1) == 110 {
            def int fn_prev = before >= 3 ? _byte(line,before - 3) : 0
            if !(_alnum(fn_prev) || fn_prev == 95) {
               i = end
               continue
            }
         }
         if (receiver && allow_receiver) || (free_call && allow_free) {
            count += 1
         }
      }
      i = end
   }
   count
}

fn _count_outside_sw(str s, str needle) int { _count_outside(s,needle) }

fn truthy_env(str line) bool {
   if line.len == 0 || _find_outside(line,"env(") < 0 { return false }
   if _find_outside(line,"==") < 0 && _find_outside(line,"!=") < 0 {
      return false
   }
   _has(line,"\"1\"") || _has(line,"\"0\"") || _has(line,"\"true\"") ||
   _has(line,"\"false\"") || _has(line,"\"yes\"") || _has(line,"\"no\"") ||
   _has(line,"\"on\"") || _has(line,"\"off\"")
}

fn eager_default(str line) bool {
   if line.len == 0 { return false }
   def int p = _find_outside(line,".get(")
   if p < 0 { return false }
   def str tail = _substr(line,p,line.len)
   _has(tail,"list(") || _has(tail,"dict(") || _has(tail,"malloc(") ||
   _has(tail,"[") || _has(tail,"{")
}

fn legacy_calls(str line) int {
   def list names = ["dict_get","dict_set","dict_has","dict_del","dict_len",
      "str_len","bytes_len","type_len","set_idx","store_item","__store_item",
      "append","contains","get"]
   mut int count = 0
   mut int quote = 0
   mut int esc = 0
   mut int i = 0
   while i < line.len {
      def int ch = _byte(line,i)
      if quote == 0 && ch == 59 { break }
      if quote != 0 {
         def list state = _scan_ctx(quote,esc,ch)
         quote = int(state[0])
         esc = int(state[1])
         i += 1
         continue
      }
      if ch == 34 || ch == 39 {
         quote = ch
         i += 1
         continue
      }
      if !(_alpha(ch) || ch == 95) {
         i += 1
         continue
      }
      def int start = i
      i += 1
      while _ident(_byte(line,i)) { i += 1 }
      def int end = i
      mut int look = end
      while _byte(line,look) == 32 || _byte(line,look) == 9 { look += 1 }
      if _byte(line,look) != 40 {
         i = end
         continue
      }
      def int prev = start == 0 ? 0 : _byte(line,start - 1)
      if prev == 46 || _alnum(prev) || prev == 95 {
         i = end
         continue
      }
      mut int before = start
      while before > 0 && _space(_byte(line,before - 1)) { before -= 1 }
      if before >= 2 && _byte(line,before - 2) == 102 &&
      _byte(line,before - 1) == 110 {
         def int fn_prev = before >= 3 ? _byte(line,before - 3) : 0
         if !(_alnum(fn_prev) || fn_prev == 95) {
            i = end
            continue
         }
      }
      if end - start < 32 {
         def str name = _substr(line,start,end)
         if _in_names(name,names) { count += 1 }
      }
      i = end
   }
   count
}

fn receiver_rewrite_calls(str line) int {
   def list free_names = ["bytes_to_hex","hex_to_bytes","bytes_to_base64",
      "base64_to_bytes","bytes_to_long","long_to_bytes","bytes_to_str",
      "str_to_bytes","bytes_concat","bytes_xor","bytes_repeat","bytes_reverse",
      "bytes_trim_leading_zeros"]
   def list qualified = ["bin.bytes_to_hex(","bin.hex_to_bytes(",
      "bin.bytes_to_base64(","bin.base64_to_bytes(","bin.bytes_to_long(",
      "bin.long_to_bytes(","bin.bytes_to_str(","bin.str_to_bytes(",
      "bin.bytes_concat(","bin.bytes_xor(","bin.bytes_repeat(",
      "bin.bytes_reverse(","bin.bytes_trim_leading_zeros("]
   mut int count = 0
   for name in free_names {
      count += _count_named_call(line,to_str(name),true,false)
   }
   for name in qualified {
      count += _count_outside_sw(line,to_str(name))
   }
   count
}

fn _method_property_name(str name) bool {
   def list names = ["len","sqrt","bytes","hex","as_bytes","as_hex",
      "is_square","is_prime","next_prime","prev_prime","bitlen","long","text",
      "base64","to_list","to_bytes","unhex","base64_decode","trim0","rev"]
   _in_names(name,names)
}

fn zero_arg_method_properties(str line) int {
   mut int count = 0
   mut int quote = 0
   mut int esc = 0
   mut int i = 0
   while i < line.len {
      def int ch = _byte(line,i)
      if quote == 0 && ch == 59 { break }
      if quote != 0 {
         def list state = _scan_ctx(quote,esc,ch)
         quote = int(state[0])
         esc = int(state[1])
         i += 1
         continue
      }
      if ch == 34 || ch == 39 {
         quote = ch
         i += 1
         continue
      }
      if ch != 46 {
         i += 1
         continue
      }
      def int start = i + 1
      if !(_alpha(_byte(line,start)) || _byte(line,start) == 95) {
         i += 1
         continue
      }
      mut int end = start + 1
      while _ident(_byte(line,end)) { end += 1 }
      def str name = end - start < 48 ? _substr(line,start,end) : ""
      if !_method_property_name(name) {
         i = end
         continue
      }
      mut int p = end
      while _byte(line,p) == 32 || _byte(line,p) == 9 { p += 1 }
      if _byte(line,p) != 40 {
         i += 1
         continue
      }
      p += 1
      while _byte(line,p) == 32 || _byte(line,p) == 9 { p += 1 }
      if _byte(line,p) == 41 { count += 1 }
      i += 1
   }
   count
}

fn pattern_counts(str line) list {
   "Per-line ny-fmt audit pattern counts in native report order."
   [truthy_env(line) ? 1 : 0, eager_default(line) ? 1 : 0,
      legacy_calls(line), receiver_rewrite_calls(line),
      zero_arg_method_properties(line)]
}

fn _name_is_any(str name, list names) bool { _in_names(name,names) }

fn _suffix(str name, str suffix) bool {
   if suffix.len > name.len { return false }
   _matches(name,name.len - suffix.len,suffix)
}

fn _real_fn(str name) bool {
   _name_is_any(name,["sqrt","clamp01","sin","cos","tan","asin","acos",
         "atan","atan2","exp","log","log2","log10","fmod","floor","ceil",
         "round","pow","lerp"])
}

fn _integer_contract_fn(str name) bool {
   _name_is_any(name,["gcd","lcm","factorial"])
}

fn _ordered_fn(str name) bool {
   _name_is_any(name,["abs","min","max","clamp","sign","mod"])
}

fn suggest_param_type(str fn_name, str name, str fn_src) list {
   "Return [suggested type or empty, reason] for an untyped parameter."
   if name == "" { return ["",""] }
   if _real_fn(fn_name) {
      return ["f64","core.math real-number contract; bigint should not flow here"]
   }
   if _integer_contract_fn(fn_name) {
      return ["", "core.math integer contract is int|bigint; keep compiler contract until public union syntax exists"]
   }
   if _ordered_fn(fn_name) { return ["number","core.math ordered numeric contract"] }
   if _has(fn_src,"is_str("+name) {
      return ["str","body calls is_str on this parameter"]
   }
   if _has(fn_src,"is_int("+name) {
      return ["int","body calls is_int on this parameter"]
   }
   if _has(fn_src,"is_bigint("+name) {
      return ["bigint","body calls is_bigint on this parameter"]
   }
   if _has(fn_src,"is_number("+name) {
      return ["number","body calls is_number on this parameter"]
   }
   if _name_is_any(name,["ok","valid","enabled","done","flag","found"]) ||
   _matches(name,0,"is_") || _matches(name,0,"has_") {
      return ["bool","boolean-style parameter name"]
   }
   if _name_is_any(name,["s","str","text","source","path","name","msg",
         "message","line","sep","key","prefix","suffix"]) ||
   _suffix(name,"_str") || _suffix(name,"_path") ||
   _suffix(name,"_name") {
      return ["str","string-style parameter name"]
   }
   if _name_is_any(name,["d","dict","map","cache","table","headers"]) ||
   _suffix(name,"_dict") || _suffix(name,"_map") {
      return ["dict","dictionary-style parameter name"]
   }
   if _name_is_any(name,["xs","ys","items","list","arr","array","rows",
         "lines","tokens","parts"]) || _suffix(name,"_list") ||
   _suffix(name,"_items") {
      return ["list","list-style parameter name"]
   }
   if _name_is_any(name,["i","j","k","n","len","count","idx","index",
         "size","start","end","pos","off","offset"]) ||
   _suffix(name,"_len") || _suffix(name,"_count") ||
   _suffix(name,"_idx") {
      return ["int","integer index/count-style parameter name"]
   }
   if _name_is_any(name,["x","y","z","a","b","lo","hi","min","max",
         "value","val","num","den","mod","p","q"]) {
      return ["number","numeric math-style parameter name"]
   }
   ["",""]
}

fn suggest_return_type(str fn_name) list {
   "Return [suggested return type or empty, reason] for an untyped function."
   if fn_name == "" { return ["",""] }
   if _matches(fn_name,0,"is_") || _matches(fn_name,0,"has_") ||
   _matches(fn_name,0,"can_") {
      return ["bool","predicate-style function name"]
   }
   if _suffix(fn_name,"_len") || _suffix(fn_name,"_count") ||
   _suffix(fn_name,"_idx") || _suffix(fn_name,"_index") ||
   fn_name == "len" {
      return ["int","count/index-style function name"]
   }
   if _suffix(fn_name,"_str") || _suffix(fn_name,"_text") ||
   fn_name == "to_str" {
      return ["str","string-producing function name"]
   }
   ["",""]
}

fn _lstrip(str s) str {
   mut int i = 0
   while i < s.len && _space(_byte(s,i)) { i += 1 }
   _substr(s,i,s.len)
}

fn _keyword_boundary(int c) bool {
   c == 0 || _space(c) || c == 40 || c == 123 || c == 59
}

fn _starts_keyword(str s, str kw) bool {
   def str rest = _lstrip(s)
   _matches(rest,0,kw) && _keyword_boundary(_byte(rest,kw.len))
}

fn _matching_paren(str s, int open) int {
   if open < 0 || _byte(s,open) != 40 { return -1 }
   mut int quote = 0
   mut int esc = 0
   mut int depth = 0
   mut int p = open
   while p < s.len {
      def int ch = _byte(s,p)
      if quote != 0 {
         if esc != 0 { esc = 0 }
         elif ch == 92 { esc = 1 }
         elif ch == quote { quote = 0 }
         p += 1
         continue
      }
      if ch == 34 || ch == 39 {
         quote = ch
         p += 1
         continue
      }
      if ch == 40 { depth += 1 }
      elif ch == 41 {
         depth -= 1
         if depth == 0 { return p }
      }
      p += 1
   }
   -1
}

fn _find_raw(str s, str needle, int from) int {
   if needle.len == 0 { return from <= s.len ? from : -1 }
   mut int p = from
   while p + needle.len <= s.len {
      if _matches(s,p,needle) { return p }
      p += 1
   }
   -1
}

fn _trim_right_span(str s, int start, int end) str {
   mut int a = start
   mut int b = end
   while a < b && _space(_byte(s,a)) { a += 1 }
   while b > a && _space(_byte(s,b - 1)) { b -= 1 }
   _substr(s,a,b)
}

fn discarded_list_update(str line) list {
   "Return [matched, receiver, method] for a standalone discarded list update."
   if line.len == 0 { return [false,"",""] }
   def str s = _lstrip(line)
   def list blocked = ["return","def","mut","if","elif","while","for",
      "case","match","defer"]
   for kw in blocked {
      if _starts_keyword(s,to_str(kw)) { return [false,"",""] }
   }
   mut int dot = _find_raw(s,".append(",0)
   mut str name = "append"
   if dot < 0 {
      dot = _find_raw(s,".extend(",0)
      name = "extend"
   }
   def int equals = _find_raw(s,"=",0)
   if dot < 0 || (equals >= 0 && equals < dot) { return [false,"",""] }
   def int open = dot + 1 + name.len
   def int close = _matching_paren(s,open)
   if close < 0 { return [false,"",""] }
   if _lstrip(_substr(s,close + 1,s.len)) != "" { return [false,"",""] }
   mut int start = 0
   while start < dot && _space(_byte(s,start)) { start += 1 }
   if start == dot || !(_alpha(_byte(s,start)) || _byte(s,start) == 95) {
      return [false,"",""]
   }
   mut int p = start
   while p < dot {
      def int ch = _byte(s,p)
      if !(_ident(ch) || ch == 46) { return [false,"",""] }
      p += 1
   }
   def str receiver = _trim_right_span(s,start,dot)
   if receiver == "" { return [false,"",""] }
   [true,receiver,name]
}

fn empty_dict_binding(str line) list {
   "Return [matched, name] for a mutable binding initialized as frozen {}."
   if line.len == 0 { return [false,""] }
   def str s0 = _lstrip(line)
   if !_starts_keyword(s0,"mut") && !_starts_keyword(s0,"def") {
      return [false,""]
   }
   if s0.len < 3 { return [false,""] }
   def str s = _lstrip(_substr(s0,3,s0.len))
   if !(_alpha(_byte(s,0)) || _byte(s,0) == 95) { return [false,""] }
   mut int end = 1
   while _ident(_byte(s,end)) { end += 1 }
   def str name = _substr(s,0,end)
   mut int p = end
   while p < s.len && _space(_byte(s,p)) { p += 1 }
   if _byte(s,p) != 61 { return [false,""] }
   p += 1
   while p < s.len && _space(_byte(s,p)) { p += 1 }
   if _byte(s,p) != 123 || _byte(s,p + 1) != 125 { return [false,""] }
   p += 2
   while p < s.len && _space(_byte(s,p)) { p += 1 }
   [name != "" && p == s.len, name]
}

fn receiver_set_call(str line, str name) bool {
   if line.len == 0 || name.len == 0 { return false }
   def str s = _lstrip(line)
   _matches(s,0,name) && _byte(s,name.len) == 46 &&
   _matches(s,name.len,".set(")
}

fn issue_text(list fields) str {
   "Render one ny-fmt issue in the native text report layout."
   if fields.len != 15 { return "" }
   def str path_color = to_str(fields[10])
   def str code_color = to_str(fields[11])
   def str sev_color = to_str(fields[12])
   def str gray = to_str(fields[13])
   def str reset = to_str(fields[14])
   mut str out = path_color + to_str(fields[3]) + reset + ":" +
   to_str(fields[4]) + ":" + to_str(fields[5]) + ": " + code_color +
   "[" + to_str(fields[1]) + "]" + reset + " " + sev_color +
   to_str(fields[2]) + ":" + reset + " " + to_str(fields[6])
   if _matches(to_str(fields[1]),0,"NYAUD") {
      out += "\n    " + gray + "audit-id:" + reset + " " + to_str(fields[0])
      out += "\n    " + gray + "rewrite:" + reset + " " + to_str(fields[7])
      if to_str(fields[8]) != "" {
         out += "\n    " + gray + "syntax:" + reset + " " + to_str(fields[8])
      }
   }
   if to_str(fields[9]) != "" {
      out += "\n    " + gray + "note:" + reset + " " + to_str(fields[9])
   }
   out
}

fn more_text(int visible, int shown, str gray, str reset) str {
   "Render the footer shown when --limit hides remaining audit issues."
   if visible <= shown { return "" }
   gray + "... " + to_str(visible - shown) +
   " more issue(s); rerun with --limit 0 to show all" + reset
}

;; The terminal adapter chooses colors and wraps each value to its current
;; width. Keep the optional bugs and accepted rows in native report order.
fn summary_text(list v) str {
   if v.len!=20 { return "" }
   for value in v {
      if value.len==0 || value.len>10 || atoi(value)<0 || atoi(value)>2147483647 || to_str(atoi(value))!=value { return "" }
   }
   if v[19]!="0" && v[19]!="1" { return "" }
   mut str out=v[0]+"\n"+v[1]+" hot file(s), "+v[2]+" hot function(s), "+v[3]+" repeated source line(s)"
   out+="\n"+v[4]+" repeated call sequence(s)"
   out+="\n"+v[5]+" audit finding(s), "+v[6]+" trim target(s)"
   if v[19]=="1" { out+="\n"+v[7]+" likely bug/check finding(s)" }
   out+="\n"+v[8]+" legacy/free helper call(s), "+v[9]+" receiver rewrite(s), "+v[10]+" property opportunity(s)"
   out+="\n"+v[11]+" untyped param(s), "+v[12]+" missing return annotation(s), "+v[13]+" suggestion(s)"
   out+="\n"+v[14]+" append builder(s), "+v[15]+" dense table(s), "+v[16]+" repeated dict shape(s), "+v[17]+" trivial main wrapper(s)"
   if v[18]!="0" { out+="\n"+v[18]+" justified audit finding(s) hidden by ny-fmt accept comments" }
   out
}

fn pressure_text(list fields) str {
   if fields.len!=13 || (fields[0]!="file" && fields[0]!="function") { return "" }
   mut str line=""
   for i in range(1,12) {
      def str value=fields[i]
      if value.len==0 || value.len>11 || to_str(atoi(value))!=value { return "" }
      def int width=i<=2 || (fields[0]=="file" && (i==3 || i==11)) ? 6 : 5
      line+=value
      for j in range(value.len,width) { line+=" " }
      line+=" "
   }
   line+fields[12]
}
