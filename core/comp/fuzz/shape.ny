;; Pure extraction of generated-case shape fields from .nshape text.
;; File discovery, hashing, path resolution and generation stay native.
module core.comp.fuzz.shape(parse_gen, parse_synth, program_errors, fixture_entries, file_info)
use core
use core.str (_substr)

fn _find_from(str s, int start, str pat) int {
   if pat.len == 0 { return start }
   mut int i = start < 0 ? 0 : start
   while i + pat.len <= s.len {
      mut int j = 0
      while j < pat.len && load8(s,i+j) == load8(pat,j) { j += 1 }
      if j == pat.len { return i }
      i += 1
   }
   -1
}

fn _slice_cap(str s, int start, int stop, int cap) str {
   mut int a = start < 0 ? 0 : start
   def int b = stop > s.len ? s.len : stop
   if b <= a { return "" }
   def int len = b - a
   def int take = len > cap ? cap : len
   _substr(s,a,a+take)
}

fn _shape_name(str data) str {
   def int hit = _find_from(data,0,"shape ")
   if hit < 0 { return "" }
   mut int p = hit + 6
   while p < data.len && (load8(data,p) == 32 || load8(data,p) == 9) { p += 1 }
   mut int q = p
   while q < data.len {
      def int c = load8(data,q)
      if c == 32 || c == 9 || c == 123 || c == 10 { break }
      q += 1
   }
   if q == p { return "" }
   _slice_cap(data,p,q,95)
}

fn _quoted(str data, str key, int cap) str {
   def int hit = _find_from(data,0,key)
   if hit < 0 { return "" }
   def int open = _find_from(data,hit,"\"")
   if open < 0 { return "" }
   def int close = _find_from(data,open + 1,"\"")
   if close < 0 { return "" }
   _slice_cap(data,open + 1,close,cap)
}

fn _features(str data) str {
   def int hit = _find_from(data,0,"features ")
   if hit < 0 { return "[]" }
   def int open = _find_from(data,hit,"[")
   if open < 0 { return "[]" }
   def int close = _find_from(data,open,"]")
   if close < 0 { return "[]" }
   _slice_cap(data,open,close + 1,511)
}

fn _isspace(int c) bool {
   c == 32 || (c >= 9 && c <= 13)
}

fn _atoi_at(str data, int pos) int {
   mut int p = pos
   while p < data.len && _isspace(load8(data,p) & 255) { p += 1 }
   mut int sign = 1
   if p < data.len && load8(data,p) == 45 {
      sign = -1
      p += 1
   } elif p < data.len && load8(data,p) == 43 {
      p += 1
   }
   mut int val = 0
   while p < data.len {
      def int c = load8(data,p) & 255
      if c < 48 || c > 57 { break }
      val = val * 10 + (c - 48)
      p += 1
   }
   sign * val
}

fn _int_after(str data, str key, int fallback) int {
   def int hit = _find_from(data,0,key)
   if hit < 0 { return fallback }
   mut int p = hit + key.len
   while p < data.len {
      def int c = load8(data,p)
      if c == 32 || c == 9 || c == 58 { p += 1 } else { break }
   }
   _atoi_at(data,p)
}

fn _weight(str data, str profile) int {
   def int hit = _find_from(data,0,profile)
   if hit < 0 { return 1 }
   mut int p = hit + profile.len
   while p < data.len {
      def int c = load8(data,p)
      if c == 32 || c == 9 || c == 58 { p += 1 } else { break }
   }
   def int v = _atoi_at(data,p)
   v > 0 ? v : 0
}

fn _source(str path) str {
   def int hit = _find_from(path,0,"shapes/")
   def int start = hit >= 0 ? hit : 0
   _slice_cap(path,start,path.len,511)
}

fn _quoted_default(str data, str key, int cap, str fallback) str {
   def int hit = _find_from(data,0,key)
   if hit < 0 { return fallback }
   def int open = _find_from(data,hit,"\"")
   if open < 0 { return fallback }
   def int close = _find_from(data,open + 1,"\"")
   if close < 0 { return fallback }
   _slice_cap(data,open + 1,close,cap)
}

fn _parse_long_at(str s, int pos) list {
   mut int p = pos
   while p < s.len && _isspace(load8(s,p) & 255) { p += 1 }
   mut int sign = 1
   if p < s.len && load8(s,p) == 45 {
      sign = -1
      p += 1
   } elif p < s.len && load8(s,p) == 43 {
      p += 1
   }
   def int start = p
   mut int val = 0
   while p < s.len {
      def int c = load8(s,p) & 255
      if c < 48 || c > 57 { break }
      val = val * 10 + (c - 48)
      p += 1
   }
   if p == start { return [0,0,pos] }
   [1,sign * val,p]
}

fn _range_value(str block, str key, int dlo, int dhi) list {
   def int hit = _find_from(block,0,key)
   if hit < 0 { return [dlo,dhi] }
   mut int p = hit + key.len
   while p < block.len {
      def int c = load8(block,p)
      if c == 32 || c == 9 || c == 58 { p += 1 } else { break }
   }
   def first = _parse_long_at(block,p)
   if first[0] == 0 { return [dlo,dhi] }
   mut int lo = first[1]
   p = first[2]
   while p < block.len && (load8(block,p) == 32 || load8(block,p) == 9) { p += 1 }
   mut int hi = lo
   if p + 1 < block.len && load8(block,p) == 46 && load8(block,p + 1) == 46 {
      p += 2
      while p < block.len && (load8(block,p) == 32 || load8(block,p) == 9) { p += 1 }
      def second = _parse_long_at(block,p)
      if second[0] == 0 { return [dlo,dhi] }
      hi = second[1]
   }
   if lo < 0 { lo = 0 }
   if hi < lo { hi = lo }
   if hi > 10000 { hi = 10000 }
   [lo,hi]
}

fn _token_after(str block, str key, int cap) str {
   def int hit = _find_from(block,0,key)
   if hit < 0 { return "" }
   mut int p = hit + key.len
   while p < block.len {
      def int c = load8(block,p)
      if c == 32 || c == 9 || c == 58 { p += 1 } else { break }
   }
   if p < block.len && load8(block,p) == 34 {
      def int close = _find_from(block,p + 1,"\"")
      if close < 0 { return "" }
      return _slice_cap(block,p + 1,close,cap)
   }
   mut int q = p
   while q < block.len {
      def int c = load8(block,q) & 255
      if _isspace(c) || c == 125 { break }
      q += 1
   }
   if q == p { return "" }
   _slice_cap(block,p,q,cap)
}

fn _range_pair(list fields, str block, str key, int dlo, int dhi) list {
   def range = _range_value(block,key,dlo,dhi)
   fields = fields.append(to_str(range[0]))
   fields.append(to_str(range[1]))
}

fn parse_gen(str data, str path) list {
   "Extract the common generated-case shape fields from raw shape text."
   [
      _shape_name(data),
      _quoted(data,"family ",95),
      _quoted(data,"generator ",31),
      _features(data),
      to_str(_int_after(data,"fast_rank",100)),
      to_str(_weight(data,"balanced")),
      to_str(_weight(data,"optimizer")),
      to_str(_weight(data,"memory")),
      to_str(_weight(data,"strings")),
      to_str(_weight(data,"state")),
      _source(path)
   ]
}

fn parse_synth(str data, str path) list {
   "Extract program-shape fields and synth ranges from raw shape text."
   def int block_hit = _find_from(data,0,"synth {")
   if block_hit < 0 { return [] }
   def str name = _shape_name(data)
   if name == "" { return [] }
   def str family = _quoted_default(data,"family ",95,"program-synth")
   def str generator = _quoted_default(data,"generator ",31,"program")
   if generator != "program" { return [] }
   def str features = _features(data)
   def str block = _substr(data,block_hit,data.len)
   mut list fields = [
      name,
      family,
      generator,
      features,
      to_str(_int_after(data,"fast_rank",100)),
      to_str(_weight(data,"balanced")),
      to_str(_weight(data,"optimizer")),
      to_str(_weight(data,"memory")),
      to_str(_weight(data,"strings")),
      to_str(_weight(data,"state"))
   ]
   fields = _range_pair(fields,block,"globals",3,6)
   fields = _range_pair(fields,block,"arrays",1,3)
   fields = _range_pair(fields,block,"structs",0,2)
   fields = _range_pair(fields,block,"functions",3,6)
   fields = _range_pair(fields,block,"statements",26,60)
   fields = _range_pair(fields,block,"expression_depth",2,4)
   fields = _range_pair(fields,block,"loop_depth",1,3)
   fields = _range_pair(fields,block,"locals",4,8)
   fields = _range_pair(fields,block,"params",2,3)
   fields = _range_pair(fields,block,"array_dims",1,1)
   fields = fields.append(_token_after(block,"scalar_widths",63))
   fields = fields.append(_token_after(block,"statement_mix",31))
   fields = fields.append(_token_after(block,"helper_mix",31))
   fields = fields.append(to_str(_int_after(block,"call_chance",25)))
   fields = fields.append(to_str(_int_after(block,"switch_chance",15)))
   fields = fields.append(to_str(_int_after(block,"pointer_chance",10)))
   fields.append(_source(path))
}

fn _ident_char(int c) bool {
   (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
   (c >= 48 && c <= 57) || c == 95 || c == 46 || c == 36
}

fn _key_after(str block, str key) int {
   mut int p = 0
   while p <= block.len {
      def int hit = _find_from(block,p,key)
      if hit < 0 { return -1 }
      def bool before = hit == 0 || !_ident_char(load8(block,hit - 1) & 255)
      def int after_pos = hit + key.len
      def bool after = after_pos >= block.len ||
      !_ident_char(load8(block,after_pos) & 255)
      if before && after { return after_pos }
      p = hit + key.len
   }
   -1
}

fn _parse_nonnegative(str s, int pos) list {
   if pos < s.len && load8(s,pos) == 45 { return [0,0,pos] }
   _parse_long_at(s,pos)
}

fn _range_strict(str block, str key) list {
   def int p0 = _key_after(block,key)
   if p0 < 0 { return [0,1,0,0] }
   mut int p = p0
   while p < block.len {
      def int c = load8(block,p)
      if c == 32 || c == 9 || c == 58 { p += 1 } else { break }
   }
   def lo_r = _parse_nonnegative(block,p)
   if lo_r[0] == 0 { return [1,0,0,0] }
   def int lo = int(lo_r[1])
   p = int(lo_r[2])
   while p < block.len && (load8(block,p) == 32 || load8(block,p) == 9) { p += 1 }
   mut int hi = lo
   if p + 1 < block.len && load8(block,p) == 46 && load8(block,p + 1) == 46 {
      p += 2
      while p < block.len && (load8(block,p) == 32 || load8(block,p) == 9) { p += 1 }
      def hi_r = _parse_nonnegative(block,p)
      if hi_r[0] == 0 { return [1,0,0,0] }
      hi = int(hi_r[1])
      p = int(hi_r[2])
   }
   if hi < lo || hi > 10000 { return [1,0,0,0] }
   if p < block.len {
      def int c = load8(block,p) & 255
      if !_isspace(c) && c != 125 { return [1,0,0,0] }
   }
   [1,1,lo,hi]
}

fn _chance_strict(str block, str key) list {
   def int p0 = _key_after(block,key)
   if p0 < 0 { return [0,1,0] }
   mut int p = p0
   while p < block.len {
      def int c = load8(block,p)
      if c == 32 || c == 9 || c == 58 { p += 1 } else { break }
   }
   def v = _parse_nonnegative(block,p)
   if v[0] == 0 { return [1,0,0] }
   def int val = int(v[1])
   if val > 100 { return [1,0,0] }
   p = int(v[2])
   if p < block.len {
      def int c = load8(block,p) & 255
      if !_isspace(c) && c != 125 { return [1,0,0] }
   }
   [1,1,val]
}

fn _value_after(str block, str key, int cap) list {
   def int p0 = _key_after(block,key)
   if p0 < 0 { return [0,1,""] }
   mut int p = p0
   while p < block.len {
      def int c = load8(block,p)
      if c == 32 || c == 9 || c == 58 { p += 1 } else { break }
   }
   if p < block.len && load8(block,p) == 34 {
      def int close = _find_from(block,p + 1,"\"")
      if close < 0 || close == p + 1 { return [1,0,""] }
      return [1,1,_slice_cap(block,p + 1,close,cap)]
   }
   mut int q = p
   while q < block.len {
      def int c = load8(block,q) & 255
      if _isspace(c) || c == 125 { break }
      q += 1
   }
   if q == p { return [1,0,""] }
   [1,1,_slice_cap(block,p,q,cap)]
}

fn _contains(str text, str pat) bool {
   _find_from(text,0,pat) >= 0
}

fn _scalar_widths_ok(str value) bool {
   _contains(value,"u8") || _contains(value,"uint8") ||
   _contains(value,"u16") || _contains(value,"uint16") ||
   _contains(value,"u32") || _contains(value,"uint32") ||
   _contains(value,"u64") || _contains(value,"uint64")
}

fn _statement_mix_ok(str value) bool {
   value == "balanced" || value == "branchy" || value == "memory" ||
   value == "callheavy" || value == "call-heavy"
}

fn _helper_mix_ok(str value) bool {
   value == "basic" || value == "rich" || value == "scramble" ||
   value == "extended"
}

fn program_errors(str data) list {
   "Collect ordered validation errors for a program shape's synth block."
   def int block_hit = _find_from(data,0,"synth {")
   if block_hit < 0 { return ["missing-program-synth-block"] }
   def str block = _substr(data,block_hit,data.len)
   mut list errors = []
   def list range_keys = ["globals","arrays","structs","functions",
      "statements","expression_depth","loop_depth","locals","params",
      "array_dims"]
   def list range_min = [1,0,0,1,1,1,1,2,1,1]
   def list range_max = [16,8,6,10,400,6,5,16,4,2]
   mut int i = 0
   while i < range_keys.len {
      def str key = to_str(range_keys[i])
      def result = _range_strict(block,key)
      if result[0] != 0 {
         if result[1] == 0 {
            errors = errors.append("invalid-program-range-"+key)
         } elif result[2] < range_min[i] || result[3] > range_max[i] {
            errors = errors.append("program-range-out-of-bounds-"+key)
         }
      }
      i += 1
   }
   def list chance_keys = ["call_chance","switch_chance","pointer_chance"]
   for key_item in chance_keys {
      def str key = to_str(key_item)
      def result = _chance_strict(block,key)
      if result[0] != 0 && result[1] == 0 {
         errors = errors.append("invalid-program-chance-"+key)
      }
   }
   def scalar = _value_after(block,"scalar_widths",127)
   if scalar[0] != 0 {
      if scalar[1] == 0 {
         errors = errors.append("invalid-program-scalar-widths")
      } elif !_scalar_widths_ok(to_str(scalar[2])) {
         errors = errors.append("unsupported-program-scalar-widths")
      }
   }
   def statement = _value_after(block,"statement_mix",127)
   if statement[0] != 0 {
      if statement[1] == 0 {
         errors = errors.append("invalid-program-statement-mix")
      } elif !_statement_mix_ok(to_str(statement[2])) {
         errors = errors.append("unsupported-program-statement-mix")
      }
   }
   def helper = _value_after(block,"helper_mix",127)
   if helper[0] != 0 {
      if helper[1] == 0 {
         errors = errors.append("invalid-program-helper-mix")
      } elif !_helper_mix_ok(to_str(helper[2])) {
         errors = errors.append("unsupported-program-helper-mix")
      }
   }
   errors
}

fn _rel_path_safe(str rel) bool {
   if rel.len == 0 { return false }
   if load8(rel,0) == 47 { return true }
   if rel.len >= 3 && load8(rel,0) == 46 && load8(rel,1) == 46 && load8(rel,2) == 47 {
      return false
   }
   if rel == ".." { return false }
   _find_from(rel,0,"/../") < 0
}

fn _fixture_scan(str data, str key) list {
   mut list entries = []
   mut int p = 0
   while p < data.len {
      mut int line = p
      while line < data.len {
         def int c = load8(data,line)
         if c == 32 || c == 9 { line += 1 } else { break }
      }
      mut int line_end = line
      while line_end < data.len && load8(data,line_end) != 10 { line_end += 1 }
      def int next_p = line_end < data.len ? line_end + 1 : data.len
      mut bool matches = line_end - line >= key.len
      mut int k = 0
      while matches && k < key.len {
         if load8(data,line + k) != load8(key,k) { matches = false }
         k += 1
      }
      if matches && line + key.len < line_end && _ident_char(load8(data,line + key.len) & 255) {
         matches = false
      }
      if !matches {
         p = next_p
         continue
      }
      mut int q = line + key.len
      if q >= data.len || (load8(data,q) != 32 && load8(data,q) != 9 && load8(data,q) != 58) {
         p = next_p
         continue
      }
      while q < data.len {
         def int c = load8(data,q)
         if c == 32 || c == 9 || c == 58 { q += 1 } else { break }
      }
      if q >= data.len || load8(data,q) != 34 {
         entries = entries.append([key,"invalid",""])
         p = next_p
         continue
      }
      q += 1
      mut int end = q
      while end < data.len && load8(data,end) != 34 && end != line_end { end += 1 }
      if end >= data.len || load8(data,end) != 34 || end == q {
         entries = entries.append([key,"invalid",""])
         p = next_p
         continue
      }
      def int len = end - q > 511 ? 511 : end - q
      def str rel = _substr(data,q,q + len)
      def str status = _rel_path_safe(rel) ? "ok" : "unsafe"
      entries = entries.append([key,status,rel])
      p = next_p
   }
   entries
}

fn fixture_entries(str data) list {
   "Parse fixture declarations and classify invalid or unsafe relative paths."
   mut list entries = []
   for item in _fixture_scan(data,"fixture") {
      entries = entries.append(item)
   }
   for item in _fixture_scan(data,"fixtures") {
      entries = entries.append(item)
   }
   entries
}

fn _contains_at(str data, str pat) bool {
   _find_from(data,0,pat) >= 0
}

fn _source_blocks(str data) int {
   mut int count = 0
   mut int p = 0
   while p < data.len {
      mut int line = p
      while line < data.len {
         def int c = load8(data,line)
         if c == 32 || c == 9 { line += 1 } else { break }
      }
      if line + 7 <= data.len && load8(data,line) == 115 &&
      load8(data,line + 1) == 111 && load8(data,line + 2) == 117 &&
      load8(data,line + 3) == 114 && load8(data,line + 4) == 99 &&
      load8(data,line + 5) == 101 && load8(data,line + 6) == 32 {
         count += 1
      }
      mut int nl = p
      while nl < data.len && load8(data,nl) != 10 { nl += 1 }
      if nl >= data.len { break }
      p = nl + 1
   }
   count
}

fn file_info(str data) list {
   "Classify a shape file's markers, generator kinds and embedded sources."
   [
      _contains_at(data,"shape ") ? "0" : "1",
      _contains_at(data,"generator ") ? "0" : "1",
      to_str(_source_blocks(data)),
      _contains_at(data,"generator \"typed\"") ? "1" : "0",
      _contains_at(data,"generator \"optimizer\"") ? "1" : "0",
      _contains_at(data,"generator \"torture\"") ? "1" : "0",
      _contains_at(data,"generator \"stress\"") ? "1" : "0",
      _contains_at(data,"generator \"error\"") ? "1" : "0",
      _contains_at(data,"generator \"program\"") ? "1" : "0"
   ]
}
