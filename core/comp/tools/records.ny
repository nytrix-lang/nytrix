;; Output fields follow the public ny-fmt schemas in their original order.
module core.comp.tools.records(occurrence, issue, benchmark_keys, comparison, timing_profile)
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
