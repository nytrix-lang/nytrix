;; Output fields follow the public ny-fmt schemas in their original order.
module core.comp.tools.records(occurrence, issue, benchmark_keys, comparison, timing_profile, config_report, cloc_json, quote)
use core
use core.str as str

fn _quote(str s) str {
   mut out = str.Builder(s.len+2)
   out = str.builder_append_byte(out,34)
   mut i = 0
   while i < s.len {
      def c = load8(s,i)
      if c == 34 || c == 92 {
         out = str.builder_append_byte(out,92)
         out = str.builder_append_byte(out,c)
      } elif c == 10 { out = str.builder_append(out,"\\n") }
      elif c == 13 { out = str.builder_append(out,"\\r") }
      elif c == 9 { out = str.builder_append(out,"\\t") }
      elif c < 32 { out = str.builder_append(out,"\\u00"+str.to_hex(c,2)) }
      else { out = str.builder_append_byte(out,c) }
      i += 1
   }
   out = str.builder_append_byte(out,34)
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn quote(str s) str {
   "Escape one string with the shared JSON byte rules."
   _quote(s)
}

fn occurrence(list r) str {
   "{\"file\": "+_quote(r[0])+", \"start_line\": "+r[1]+", \"end_line\": "+r[2]+
   ", \"byte_start\": "+r[3]+", \"byte_end\": "+r[4]+", \"function\": "+_quote(r[5])+"}"
}

fn issue(list r) str {
   def path = _quote(r[3])
   def message = _quote(r[6])
   "{\"id\": "+_quote(r[0])+", \"code\": "+_quote(r[1])+", \"severity\": "+_quote(r[2])+
   ", \"path\": "+path+", \"line\": "+r[4]+", \"col\": "+r[5]+", \"reason\": "+message+
   ", \"rewrite_shape\": "+_quote(r[7])+", \"syntax_hint\": "+_quote(r[8])+
   ", \"file\": "+path+", \"message\": "+message+", \"note\": "+_quote(r[9])+"}"
}

fn _key_slot(str field) int {
   if field == "name" { return 0 }
   if field == "backend" { return 1 }
   if field == "engine" { return 2 }
   if field == "cache" { return 3 }
   if field == "path" { return 4 }
   -1
}

fn _row_key(list row) list {
   mut name = row[0]
   def path = row[4]
   def slash = str.find_last(path,"/")
   if slash > 0 && path.len < 1024 {
      def group = str._substr(path,str.find_last(str._substr(path,0,slash),"/")+1,slash)
      if group.len > 0 && group.len+1+name.len < 256 { name = group+"/"+name }
   }
   [name,row[1],row[2],row[3]]
}

fn _report_string(str src,int start,int stop,bool escaped,int cap) any {
   ;; Mirror compare.c's bounded decode_string, including its legacy
   ;; replacement of each four-digit Unicode escape with a question mark.
   if !escaped {
      if stop-start>=cap { return nil }
      return str._substr(src,start,stop)
   }
   if stop-start>6*(cap-1) { return nil }
   mut out=str.Builder(cap)
   mut int i=start,n=0
   mut bool valid=true
   while i<stop {
      mut int byte=load8(src,i)
      i+=1
      if byte==92 {
         if i>=stop { valid=false break }
         byte=load8(src,i)
         i+=1
         if byte==98 { byte=8 }
         elif byte==102 { byte=12 }
         elif byte==110 { byte=10 }
         elif byte==114 { byte=13 }
         elif byte==116 { byte=9 }
         elif byte==117 {
            if i+4>stop { valid=false break }
            byte=63 i+=4
         } elif byte!=34 && byte!=92 && byte!=47 { valid=false break }
      }
      n+=1
      if n>=cap { valid=false break }
      out=str.builder_append_byte(out,byte)
   }
   def result=str.builder_to_str(out)
   str.builder_free(out)
   if !valid { return nil }
   result
}

fn benchmark_keys(str source) list {
   "Project the five key fields from an already validated benchmarks array."
   ;; Skip nested metrics without constructing a dictionary for every sample.
   ;; Non-string values use the native ordering fallback.
   if source.len < 2 || load8(source,0) != 91 { return [] }
   mut depth = 1
   mut keys = []
   mut row = []
   mut slot = -1
   mut int seen = 0
   mut i = 1
   while i < source.len {
      def c = load8(source,i)
      i += 1
      if c == 34 {
         def start = i
         mut escaped = false
         while i < source.len && load8(source,i) != 34 {
            if load8(source,i) == 92 {
               escaped = true
               i += 1
            }
            i += 1
         }
         if i >= source.len { return [] }
         def end = i
         i += 1
         if depth == 2 {
            while i < source.len && load8(source,i) <= 32 { i += 1 }
            if i < source.len && load8(source,i) == 58 {
               def field=_report_string(source,start,end,escaped,256)
               slot = -1
               if is_str(field) {
                  slot=_key_slot(field)
                  ;; Native object_field reads the first occurrence.
                  if slot>=0 && (seen & (1<<slot))!=0 { slot= -1 }
               }
            } elif slot >= 0 {
               def value=_report_string(source,start,end,escaped,slot==4 ? 1024 : (slot==0 ? 256 : 128))
               if !is_str(value) {
                  if slot!=4 { return [] }
               } else { row[slot]=value }
               seen=seen | (1<<slot)
               slot = -1
            }
         }
      } elif c == 91 || c == 123 {
         ;; A nested metric is fine. A container in a key field needs
         ;; native field_text's original JSON span, never an empty key.
         if depth == 2 && slot >= 0 { return [] }
         if depth == 1 {
            if c != 123 || keys.len >= 100000 { return [] }
            row = ["","","","",""]
            seen = 0
            slot = -1
         }
         depth += 1
         if depth > 64 { return [] }
      } elif c == 93 || c == 125 {
         if depth == 2 {
            if c != 125 { return [] }
            if keys.len>=100000 { return [] }
            keys = keys.append(_row_key(row))
         }
         depth -= 1
         if depth == 0 {
            if c == 93 && i == source.len { return keys }
            return []
         }
      } elif depth == 2 && slot >= 0 && c > 32 && c != 58 { return [] }
   }
   []
}

fn _floor(str status) bool { status == "floor" || status == "timer-floor" }

fn _reason(list r) str {
   if r[1] == "missing" { return "missing row" }
   if _floor(r[2]) && _floor(r[3]) { return "timer floor" }
   if r[2] != "ok" || r[3] != "ok" { return "status "+r[2]+" → "+r[3] }
   if r[4] != "1" || r[5] != "1" || r[8] == "" || r[8] != r[9] { return "checksum/status failure" }
   for i in [6,10,12] {
      if r[i] != "" && r[i+1] != "" && r[i] != r[i+1] { return "checksum/status failure" }
   }
   if r[14] == "" || r[15] == "" { return "metric unavailable" }
   if r[17] == "1" { return "REGRESSION" }
   "pass"
}

fn comparison(list r) str {
   "Render one pair. Native code owns floating-point rounding and the regression gate."
   def result = _reason(r)
   def measured = result == "pass" || result == "REGRESSION"
   def name = r[0]+str.repeat(" ",max(0,28-r[0].len))
   name+" "+str.pad_start(measured ? r[14] : "—",12)+" "+str.pad_start(measured ? r[15] : "—",12)+
   " "+str.pad_start(measured ? r[16] : "—",10)+"  "+result
}

fn timing_profile(list suites, list timings) str {
   "Render the runner's version 1 profile in discovery order."
   def names = ["Benchmark","Runtime","Native","Interop","Repl","Probe","Error","Std"]
   if suites.len != names.len { return "" }
   mut totals = [0,0,0,0]
   mut stats = []
   mut fixtures = []
   for i in range(names.len) {
      def s = suites[i]
      stats = stats.append("    "+_quote(names[i])+": {\"tests\": "+s[0]+", \"passed\": "+s[1]+
         ", \"sum_ms\": "+s[2]+", \"max_ms\": "+s[3]+"}")
   }
   for t in timings {
      def slot = t[3] == "skip" ? 3 : (t[3] == "timeout" ? 2 : (t[3] == "fail" ? 1 : 0))
      totals[slot] = totals[slot]+1
      fixtures = fixtures.append("    {\"path\": "+_quote(t[0])+", \"ms\": "+t[1]+
         ", \"suite\": "+_quote(t[2])+", \"status\": "+_quote(t[3])+"}")
   }
   "{\n  \"version\": 1,\n  \"counts\": {\"pass\": "+to_str(totals[0])+", \"fail\": "+to_str(totals[1])+
   ", \"timeout\": "+to_str(totals[2])+", \"skip\": "+to_str(totals[3])+"},\n  \"suites\": {\n"+
   str.join(stats,",\n")+"\n  },\n  \"timings\": [\n"+str.join(fixtures,",\n")+
   (fixtures.len > 0 ? "\n" : "")+"  ]\n}"
}

fn _json_ws(str s,int p,int end) int {
   while p < end {
      def c = load8(s,p)
      if c == 32 || (c >= 9 && c <= 13) { p += 1 } else { break }
   }
   p
}

fn _json_string_end(str s,int p,int end) int {
   if p >= end || load8(s,p) != 34 { return -1 }
   p += 1
   while p < end {
      def c = load8(s,p)
      if c == 92 {
         p += 1
         if p >= end { return -1 }
         p += 1
      } elif c == 34 { return p + 1 }
      else { p += 1 }
   }
   -1
}

fn _json_value_end(str s,int p,int end,int depth) int {
   p = _json_ws(s,p,end)
   if p >= end || depth > 128 { return -1 }
   def first = load8(s,p)
   if first == 34 { return _json_string_end(s,p,end) }
   if first == 123 || first == 91 {
      def int close = first == 123 ? 125 : 93
      p += 1
      p = _json_ws(s,p,end)
      if p < end && load8(s,p) == close { return p + 1 }
      while p < end {
         if load8(s,p) == 123 && close == 125 {
            p = _json_value_end(s,p,end,depth+1)
         } elif load8(s,p) == 91 && close == 93 {
            p = _json_value_end(s,p,end,depth+1)
         } elif close == 125 && load8(s,p) == 34 {
            p = _json_string_end(s,p,end)
            if p < 0 { return -1 }
            p = _json_ws(s,p,end)
            if p >= end || load8(s,p) != 58 { return -1 }
            p += 1
            p = _json_value_end(s,p,end,depth+1)
         } else {
            p = _json_value_end(s,p,end,depth+1)
         }
         if p < 0 { return -1 }
         p = _json_ws(s,p,end)
         if p < end && load8(s,p) == close { return p + 1 }
         if p >= end || load8(s,p) != 44 { return -1 }
         p += 1
         p = _json_ws(s,p,end)
      }
      return -1
   }
   while p < end {
      def c = load8(s,p)
      if c == 32 || (c >= 9 && c <= 13) || c == 44 || c == 93 || c == 125 { break }
      p += 1
   }
   p
}

fn _json_decode(str s,int start,int stop,int cap) any {
   if start >= stop || load8(s,start) != 34 || cap == 0 { return nil }
   mut out = str.Builder(cap)
   mut int i = start + 1
   mut int n = 0
   mut bool closed = false
   while i < stop {
      mut int c = load8(s,i)
      if c == 34 { closed = true break }
      i += 1
      if c == 92 {
         if i >= stop { str.builder_free(out) return nil }
         c = load8(s,i)
         i += 1
         if c == 34 || c == 92 || c == 47 {}
         elif c == 98 { c = 8 }
         elif c == 102 { c = 12 }
         elif c == 110 { c = 10 }
         elif c == 114 { c = 13 }
         elif c == 116 { c = 9 }
         elif c == 117 {
            if i + 4 > stop { str.builder_free(out) return nil }
            i += 4
            c = 63
         } else { str.builder_free(out) return nil }
      }
      if n + 1 >= cap { str.builder_free(out) return nil }
      out = str.builder_append_byte(out,c)
      n += 1
   }
   if !closed { str.builder_free(out) return nil }
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn _json_field(str s,int start,int end,str wanted) list {
   if start >= end || load8(s,start) != 123 { return [] }
   mut int p = _json_ws(s,start+1,end)
   while p < end && load8(s,p) != 125 {
      def key_start = p
      def int key_end = _json_string_end(s,p,end)
      if key_end < 0 { return [] }
      p = _json_ws(s,key_end,end)
      if p >= end || load8(s,p) != 58 { return [] }
      p += 1
      p = _json_ws(s,p,end)
      def value_start = p
      def int value_end = _json_value_end(s,p,end,0)
      if value_end < 0 { return [] }
      def key = _json_decode(s,key_start,key_end,256)
      if is_str(key) && key == wanted { return [value_start,value_end] }
      p = _json_ws(s,value_end,end)
      if p < end && load8(s,p) == 44 { p = _json_ws(s,p+1,end) } else { break }
   }
   []
}

fn _config_span_equal(str sa,list a,str sb,list b) bool {
   if a.len != 2 || b.len != 2 { return a.len != 2 && b.len != 2 }
   def quote_a = load8(sa,a[0]) == 34
   def quote_b = load8(sb,b[0]) == 34
   if quote_a && quote_b {
      def av = _json_decode(sa,a[0],a[1],1024)
      def bv = _json_decode(sb,b[0],b[1],1024)
      if !is_str(av) || !is_str(bv) { return false }
      return av == bv
   }
   def an = a[1]-a[0]
   if an != b[1]-b[0] { return false }
   mut i = 0
   while i < an {
      if load8(sa,a[0]+i) != load8(sb,b[0]+i) { return false }
      i += 1
   }
   true
}

fn config_report(str env_a,str env_b,list keys) str {
   "Compare saved benchmark environments exactly like the native gate."
   if env_a.len == 0 || env_b.len == 0 { return "" }
   if load8(env_a,0) != 123 || load8(env_b,0) != 123 { return "" }
   mut lines = []
   mut bool diff = false
   for key in keys {
      if !is_str(key) || key == "" || key.len >= 256 { return "" }
      def list a = _json_field(env_a,0,env_a.len,key)
      def list b = _json_field(env_b,0,env_b.len,key)
      if !_config_span_equal(env_a,a,env_b,b) {
         if !diff {
            lines = lines.append("CONFIGURATION MISMATCH")
            diff = true
         }
         def left = a.len == 2 ? str._substr(env_a,a[0],a[1]) : "null"
         def right = b.len == 2 ? str._substr(env_b,b[0],b[1]) : "null"
         lines = lines.append("  "+key+": baseline="+left+" candidate="+right)
      }
   }
   if !diff { return "MATCH" }
   lines = lines.append("Use reports with matching target, engine, workers, samples and toolchains.")
   str.join(lines,"\n")
}

fn cloc_json(list r) str {
   "Render the cloc JSON report from flattened numeric fields and sorted rows."
   if r.len < 21 { return "" }
   def int row_count = atoi(r[18])
   def int top_n = atoi(r[19])
   def bool full = r[20] == "1"
   if row_count < 0 || row_count > 100000 || r.len != 21 + row_count*4 { return "" }
   mut int lim = top_n
   if lim < 1 { lim = 1 }
   if lim > row_count { lim = row_count }
   mut out = str.Builder(512 + row_count*96)
   out = str.builder_append(out,"{\n")
   out = str.builder_append(out,"  \"files\": "+r[0]+",\n")
   out = str.builder_append(out,"  \"loc_total\": "+r[1]+",\n")
   out = str.builder_append(out,"  \"loc\": {\"src\": "+r[2]+", \"core\": "+r[3]+
      ", \"projects\": "+r[4]+", \"tests\": "+r[5]+", \"other\": "+r[6]+"},\n")
   out = str.builder_append(out,"  \"diff\": {\"files\": "+r[15]+", \"add\": "+r[16]+
      ", \"del\": "+r[17]+", \"net\": "+to_str(atoi(r[16])-atoi(r[17]))+"},\n")
   out = str.builder_append(out,"  \"ext\": {\n")
   out = str.builder_append(out,"    \"ny\": {\"files\": "+r[7]+", \"loc\": "+r[11]+"},\n")
   out = str.builder_append(out,"    \"nyt\": {\"files\": "+r[8]+", \"loc\": "+r[12]+"},\n")
   out = str.builder_append(out,"    \"c\": {\"files\": "+r[9]+", \"loc\": "+r[13]+"},\n")
   out = str.builder_append(out,"    \"h\": {\"files\": "+r[10]+", \"loc\": "+r[14]+"}\n")
   out = str.builder_append(out,"  },\n  \"top\": [\n")
   for i in range(lim) {
      def base = 21 + i*4
      def net = to_str(atoi(r[base+2])-atoi(r[base+3]))
      def comma = i+1 == lim ? "" : ","
      out = str.builder_append(out,"    {\"path\": "+_quote(r[base])+", \"loc\": "+
         r[base+1]+", \"add\": "+r[base+2]+", \"del\": "+r[base+3]+", \"net\": "+net+
         "}"+comma+"\n")
   }
   out = str.builder_append(out,"  ]")
   if full {
      out = str.builder_append(out,",\n  \"rows\": [\n")
      for i in range(row_count) {
         def base = 21 + i*4
         def net = to_str(atoi(r[base+2])-atoi(r[base+3]))
         def comma = i+1 == row_count ? "" : ","
         out = str.builder_append(out,"    {\"path\": "+_quote(r[base])+", \"loc\": "+
            r[base+1]+", \"add\": "+r[base+2]+", \"del\": "+r[base+3]+", \"net\": "+net+
            "}"+comma+"\n")
      }
      out = str.builder_append(out,"  ]\n")
   } else {
      out = str.builder_append(out,"\n")
   }
   out = str.builder_append(out,"}")
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}
