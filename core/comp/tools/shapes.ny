;; Read-only extraction of shape and defaults metadata from .nshape text.
module core.comp.tools.shapes(meta_string, source_block)
use core
use core.str as str

fn _space(int c) bool {
   c == 32 || (c >= 9 && c <= 13)
}

fn _eq_at(str s,int at,str pat) bool {
   if at < 0 || at + pat.len > s.len { return false }
   mut i = 0
   while i < pat.len {
      if load8(s,at+i) != load8(pat,i) { return false }
      i += 1
   }
   true
}

fn _find(str s,int start,int stop,str pat) int {
   if pat.len == 0 { return start }
   if start < 0 { return -1 }
   mut i = start
   while i + pat.len <= stop {
      if _eq_at(s,i,pat) { return i }
      i += 1
   }
   -1
}

fn _decode(str s,int start,int stop) str {
   mut out = str.Builder(stop-start+1)
   mut int i = start
   while i < stop {
      mut int c = load8(s,i)
      i += 1
      if c == 92 && i < stop {
         c = load8(s,i)
         i += 1
         if c == 110 { c = 10 }
         elif c == 114 { c = 13 }
         elif c == 116 { c = 9 }
      }
      out = str.builder_append_byte(out,c)
   }
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn _block_span(str data,str name) list {
   if data.len == 0 || name == "" { return [] }
   def needle = "shape " + name
   mut int p = 0
   while p < data.len {
      def int hit = _find(data,p,data.len,needle)
      if hit < 0 { return [] }
      def boundary = hit == 0 ||
      !(str.ascii_is_alnum(load8(data,hit-1)) || load8(data,hit-1) == 95)
      if boundary {
         mut int q = hit + needle.len
         while q < data.len && (load8(data,q) == 32 || load8(data,q) == 9) { q += 1 }
         if q < data.len && load8(data,q) == 123 {
            mut int depth = 1
            mut int c = q + 1
            while c < data.len {
               if c == 0 || load8(data,c-1) == 10 {
                  mut int line_end = c
                  while line_end < data.len && load8(data,line_end) != 10 { line_end += 1 }
                  mut int line = c
                  while line < line_end && (load8(data,line) == 32 || load8(data,line) == 9) {
                     line += 1
                  }
                  if line_end-line >= 7 && _eq_at(data,line,"source ") {
                     def int open = _find(data,line,line_end,"<<'")
                     if open >= 0 {
                        def int marker = open + 3
                        mut int quote = marker
                        while quote < line_end && load8(data,quote) != 39 { quote += 1 }
                        if quote < line_end && quote > marker {
                           def marker_len = quote - marker
                           def int body = line_end < data.len ? line_end + 1 : data.len
                           mut int body_line = body
                           mut bool found = false
                           while body_line < data.len {
                              mut int body_end = body_line
                              while body_end < data.len && load8(data,body_end) != 10 { body_end += 1 }
                              mut int body_len = body_end - body_line
                              if body_len > 0 && load8(data,body_line+body_len-1) == 13 {
                                 body_len -= 1
                              }
                              if body_len == marker_len &&
                              _eq_at_body(data,body_line,marker,marker_len) {
                                 c = body_end < data.len ? body_end : data.len - 1
                                 found = true
                                 break
                              }
                              body_line = body_end < data.len ? body_end + 1 : data.len
                           }
                           if c >= data.len { break }
                           if c != line_end && load8(data,c-1) != 10 {
                              c += 1
                              continue
                           }
                        }
                     }
                  }
               }
               def ch = load8(data,c)
               if ch == 34 || ch == 39 {
                  def qc = ch
                  c += 1
                  while c < data.len {
                     def sc = load8(data,c)
                     if sc == 92 && c + 1 < data.len {
                        c += 2
                     } elif sc == qc || sc == 10 {
                        break
                     } else {
                        c += 1
                     }
                  }
                  c += 1
                  continue
               }
               if ch == 59 && c + 1 < data.len && load8(data,c+1) == 59 {
                  while c < data.len && load8(data,c) != 10 { c += 1 }
                  c += 1
                  continue
               }
               if ch == 123 { depth += 1 }
               elif ch == 125 {
                  depth -= 1
                  if depth == 0 { return [q,c] }
               }
               c += 1
            }
            return []
         }
      }
      p = hit + needle.len
   }
   []
}

fn _eq_at_body(str data,int at,int marker,int n) bool {
   mut i = 0
   while i < n {
      if load8(data,at+i) != load8(data,marker+i) { return false }
      i += 1
   }
   true
}

fn _defaults_span(str data) list {
   def needle = "defaults {"
   mut int hit = _find(data,0,data.len,needle)
   if hit < 0 { return [] }
   mut int line = hit
   while line > 0 && load8(data,line-1) != 10 { line -= 1 }
   mut int lp = line
   while lp < hit && (load8(data,lp) == 32 || load8(data,lp) == 9) { lp += 1 }
   if lp != hit { return [] }
   mut int depth = 1
   mut int c = hit + needle.len
   while c < data.len {
      def ch = load8(data,c)
      if ch == 123 { depth += 1 }
      elif ch == 125 {
         depth -= 1
         if depth == 0 { return [hit,c] }
      }
      c += 1
   }
   []
}

fn _in_region(str data,int start,int end,str key) any {
   if key == "" { return nil }
   def key_len = key.len
   mut int i = start
   while i < end {
      mut int line_end = i
      while line_end < end && load8(data,line_end) != 10 { line_end += 1 }
      mut int line_len = line_end - i
      if line_len > 0 && load8(data,i+line_len-1) == 13 { line_len -= 1 }
      mut int ls = 0
      while ls < line_len && (load8(data,i+ls) == 32 || load8(data,i+ls) == 9) {
         ls += 1
      }
      def tp = i + ls
      def tlen = line_len - ls
      if tlen >= 7 && _eq_at(data,tp,"source ") { break }
      if tlen >= 2 && load8(data,tp+tlen-1) == 123 {
         mut int depth = 1
         mut int j = line_end + 1
         mut int close_at = end
         while j < end && depth > 0 {
            mut int je = j
            while je < end && load8(data,je) != 10 { je += 1 }
            mut int k = j
            while k < je {
               def ch = load8(data,k)
               if ch == 123 { depth += 1 }
               elif ch == 125 {
                  depth -= 1
                  if depth == 0 { close_at = k break }
               }
               k += 1
            }
            if depth == 0 { break }
            j = je + 1
         }
         if depth == 0 && close_at > line_end + 1 {
            def inner = _in_region(data,line_end+1,close_at,key)
            if is_str(inner) { return inner }
         }
         i = line_end + 1
         continue
      }
      if tlen > key_len && _eq_at(data,tp,key) && _space(load8(data,tp+key_len)) {
         mut int vp = tp + key_len
         while vp < i+line_len && (load8(data,vp) == 32 || load8(data,vp) == 9) {
            vp += 1
         }
         if vp < i+line_len && load8(data,vp) == 34 {
            mut int vs = vp + 1
            mut int ve = vs
            while ve < i+line_len &&
            (load8(data,ve) != 34 || (ve > vs && load8(data,ve-1) == 92)) {
               ve += 1
            }
            return _decode(data,vs,ve)
         }
         mut int ve = i + line_len
         while vp < ve && _space(load8(data,vp)) { vp += 1 }
         while ve > vp && _space(load8(data,ve-1)) { ve -= 1 }
         return str._substr(data,vp,ve)
      }
      i = line_end + 1
   }
   nil
}

fn meta_string(str data,str shape,str key) any {
   "Return the decoded metadata value, or nil when a key is absent."
   if key == "" { return nil }
   if shape != "" {
      def span = _block_span(data,shape)
      if span.len == 2 {
         def found = _in_region(data,span[0],span[1],key)
         if is_str(found) { return found }
      }
      def dspan = _defaults_span(data)
      if dspan.len == 2 { return _in_region(data,dspan[0],dspan[1],key) }
      return nil
   }
   _in_region(data,0,data.len,key)
}

fn source_block(str text,str language,str tag) str {
   "Extract a benchmark source block including its final newline."
   def marker = "source "+language+" <<'"+tag+"'"
   def pos = str.find(text,marker)
   if pos < 0 { return "" }
   mut start = pos+marker.len
   if start < text.len && load8(text,start) == 13 { start += 1 }
   if start < text.len && load8(text,start) == 10 { start += 1 }
   def end = str.find_from(text,"\n"+tag+"\n",start)
   if end < 0 { return "" }
   str._substr(text,start,end+1)
}
