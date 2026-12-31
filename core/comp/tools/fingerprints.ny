;; Keywords: test dependency fingerprint cache hash inputs
;; Pure scanning of Ny source imports and folding of dependency graph hashes.
;; File reads, path resolution and cache persistence stay in the native host.
module core.comp.tools.fingerprints(scan, fingerprint, configuration, signature_bin, signature_prefix)
use core
use core.str as str

def _HEX = "0123456789abcdef"

fn _hex_digit(int v) str {
   str._substr(_HEX,v,v+1)
}

fn _hex32(int v) str {
   mut s = ""
   mut shift = 28
   while shift >= 0 {
      s = s + _hex_digit((v >> shift) & 15)
      shift -= 4
   }
   s
}

fn _hex64(int hi, int lo) str {
   _hex32(hi) + _hex32(lo)
}

fn _parse64(str hex) list {
   if hex.len != 16 { return [] }
   mut hi = 0
   mut lo = 0
   mut i = 0
   while i < 16 {
      def int d = str.hex_val(load8(hex,i))
      if d < 0 || d > 15 { return [] }
      if i < 8 { hi = (hi << 4) | d }
      else { lo = (lo << 4) | d }
      i += 1
   }
   [hi,lo]
}

fn _mul32(int a, int b) list {
   def int a0 = a & 0xffff
   def int a1 = (a >> 16) & 0xffff
   def int b0 = b & 0xffff
   def int b1 = (b >> 16) & 0xffff
   def int p0 = a0 * b0
   def int p1 = a0 * b1
   def int p2 = a1 * b0
   def int p3 = a1 * b1
   def int mid = p1 + p2 + (p0 >> 16)
   def int lo = (p0 & 0xffff) | ((mid & 0xffff) << 16)
   def int hi = (p3 + (mid >> 16)) & 0xffffffff
   [lo,hi]
}

fn _mul64(int alo, int ahi, int blo, int bhi) list {
   def low = _mul32(alo,blo)
   def cross1 = _mul32(alo,bhi)
   def cross2 = _mul32(ahi,blo)
   def int hi = (low[1] + cross1[0] + cross2[0]) & 0xffffffff
   [low[0],hi]
}

fn _mix64(int hi, int lo) list {
   def int slo = (lo >> 23) | ((hi & 0x7fffff) << 9)
   def int shi = (hi >> 23) & 0x1ff
   def int xlo = lo ^ slo
   def int xhi = hi ^ shi
   def p = _mul64(xlo,xhi,0xf4325c37,0x2127599b)
   def int ylo = p[0]
   def int yhi = p[1]
   def int zlo = ylo ^ (yhi >> 15)
   [yhi,zlo]
}

fn _fast_hash_part(str bytes, int start, int length) list {
   def int mlo = 0x1e6d1965
   def int mhi = 0x880355f2
   def int len = length
   def int len_hi = (len >> 32) & 0xffffffff
   def int len_lo = len & 0xffffffff
   def int lm = _mul64(len_lo,len_hi,mlo,mhi)
   mut int hlo = 0x84222325 ^ lm[0]
   mut int hhi = 0xcbf29ce4 ^ lm[1]
   mut int i = 0
   while i + 8 <= len {
      def int at = start + i
      def int b0 = load8(bytes,at)
      def int b1 = load8(bytes,at+1)
      def int b2 = load8(bytes,at+2)
      def int b3 = load8(bytes,at+3)
      def int b4 = load8(bytes,at+4)
      def int b5 = load8(bytes,at+5)
      def int b6 = load8(bytes,at+6)
      def int b7 = load8(bytes,at+7)
      def int vlo = b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
      def int vhi = b4 | (b5 << 8) | (b6 << 16) | (b7 << 24)
      def mixed = _mix64(vhi,vlo)
      hlo = hlo ^ mixed[1]
      hhi = hhi ^ mixed[0]
      def p = _mul64(hlo,hhi,mlo,mhi)
      hlo = p[0]
      hhi = p[1]
      i += 8
   }
   def int rem = len - i
   if rem > 0 {
      mut int vlo = 0
      mut int vhi = 0
      mut int k = 0
      while k < rem {
         def int byte = load8(bytes,start+i+k)
         if k < 4 { vlo = vlo | (byte << (k * 8)) }
         else { vhi = vhi | (byte << ((k - 4) * 8)) }
         k += 1
      }
      def mixed = _mix64(vhi,vlo)
      hlo = hlo ^ mixed[1]
      hhi = hhi ^ mixed[0]
      def p = _mul64(hlo,hhi,mlo,mhi)
      hlo = p[0]
      hhi = p[1]
   }
   _mix64(hhi,hlo)
}

fn _fast_hash(str bytes) list {
   _fast_hash_part(bytes,0,bytes.len)
}

fn _fnv_byte(int hi, int lo, int byte) list {
   def int x = lo ^ byte
   def int product = x * 435
   def int nlo = product & 0xffffffff
   def int nhi = (hi * 435 + (x << 8) + (product >> 32)) & 0xffffffff
   [nhi,nlo]
}

fn _fnv_fold64(int hi, int lo, int vhi, int vlo) list {
   mut h = [hi,lo]
   mut int i = 0
   while i < 4 {
      h = _fnv_byte(h[0],h[1],(vlo >> (i * 8)) & 255)
      i += 1
   }
   i = 0
   while i < 4 {
      h = _fnv_byte(h[0],h[1],(vhi >> (i * 8)) & 255)
      i += 1
   }
   h
}

fn _fast_str_hex(str bytes) str {
   def h = _fast_hash(bytes)
   _hex64(h[0],h[1])
}

fn _fold_checked(int hi, int lo, int vhi, int vlo) list {
   if hi == 0 && lo == 0 {
      return _fnv_fold64(0xcbf29ce4,0x84222325,vhi,vlo)
   }
   _fnv_fold64(hi,lo,vhi,vlo)
}

fn _is_alpha(int c) bool {
   (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
}

fn _is_alnum(int c) bool {
   _is_alpha(c) || (c >= 48 && c <= 57)
}

fn _is_space(int c) bool {
   c == 32 || c == 9 || c == 10 || c == 13
}

fn _word_at(str s, int at, str word) bool {
   if at < 0 || at + word.len > s.len { return false }
   mut i = 0
   while i < word.len {
      if load8(s,at+i) != load8(word,i) { return false }
      i += 1
   }
   true
}

fn _encode_name(str s, int start, int stop) str {
   mut out = str.Builder((stop - start) * 2 + 1)
   mut i = start
   while i < stop {
      def int c = load8(s,i)
      out = str.builder_append_byte(out,load8(_HEX,(c >> 4) & 15))
      out = str.builder_append_byte(out,load8(_HEX,c & 15))
      i += 1
   }
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn scan(str source, int max_name) str {
   "Encode parsed use/embed imports so the native resolver can follow them."
   if max_name <= 0 { return "" }
   mut list lines = []
   mut bool incomplete = false
   mut int p = 0
   while p < source.len && !incomplete {
      def int ch = load8(source,p)
      if ch == 59 && p + 1 < source.len && load8(source,p+1) == 123 {
         def int end = str.find_from(source,"};",p+2)
         if end < 0 {
            incomplete = true
            break
         }
         p = end + 2
         continue
      }
      if ch == 59 {
         while p < source.len && load8(source,p) != 10 { p += 1 }
         continue
      }
      if ch == 34 || ch == 39 {
         def int quote = ch
         p += 1
         while p < source.len && load8(source,p) != quote && load8(source,p) != 10 {
            if load8(source,p) == 92 && p + 1 < source.len { p += 1 }
            p += 1
         }
         if p < source.len && load8(source,p) == quote { p += 1 }
         continue
      }
      if !(_is_alpha(ch) || ch == 95) {
         p += 1
         continue
      }
      def int word_start = p
      p += 1
      while p < source.len && (_is_alnum(load8(source,p)) || load8(source,p) == 95) {
         p += 1
      }
      def int word_len = p - word_start
      def bool is_embed = word_len == 5 && _word_at(source,word_start,"embed")
      def bool is_use = word_len == 3 && _word_at(source,word_start,"use")
      if !is_embed && !is_use { continue }
      while p < source.len && _is_space(load8(source,p)) { p += 1 }
      if is_embed && p < source.len && load8(source,p) == 40 {
         p += 1
         while p < source.len && _is_space(load8(source,p)) { p += 1 }
      }
      mut bool quoted = false
      mut int quote = 0
      if p < source.len && (load8(source,p) == 34 || load8(source,p) == 39) {
         quoted = true
         quote = load8(source,p)
         p += 1
      }
      def int name_start = p
      if quoted {
         while p < source.len && load8(source,p) != quote &&
         load8(source,p) != 10 && load8(source,p) != 92 {
            p += 1
         }
         if p >= source.len || load8(source,p) != quote {
            incomplete = true
            break
         }
      } else {
         while p < source.len && (_is_alnum(load8(source,p)) ||
            load8(source,p) == 95 || load8(source,p) == 46) {
            p += 1
         }
      }
      def int name_len = p - name_start
      if quoted { p += 1 }
      if name_len == 0 || name_len >= max_name || (!quoted && is_embed) {
         incomplete = true
         break
      }
      mut bool comma = false
      if !is_embed {
         mut int next = p
         while next < source.len && (load8(source,next) == 32 || load8(source,next) == 9) {
            next += 1
         }
         if next < source.len && load8(source,next) == 44 { comma = true }
      }
      lines = lines.append((is_embed ? "1" : "0") + (quoted ? "1" : "0") +
         (comma ? "1" : "0") + " " + _encode_name(source,name_start,name_start+name_len))
   }
   (incomplete ? "bad" : "ok") + (lines.len > 0 ? "\n" + str.join(lines,"\n") : "")
}

fn _parse_count(str hex) int {
   def v = _parse64(hex)
   if v.len != 2 || v[0] != 0 { return -1 }
   v[1]
}

fn configuration(list fields) str {
   "Fold executable, options, environment and core-library inputs into the test configuration key."
   if fields.len < 8 { return "" }
   def timeout = _parse64(fields[0])
   def exe = _parse64(fields[1])
   def emu_hash = _parse64(fields[6])
   if timeout.len != 2 || exe.len != 2 || emu_hash.len != 2 { return "" }
   if (fields[2] != "0" && fields[2] != "1") ||
   (fields[4] != "0" && fields[4] != "1") { return "" }
   def started = _fold_checked(timeout[0],timeout[1],exe[0],exe[1])
   mut int hi = started[0]
   mut int lo = started[1]
   if fields[2] == "1" {
      def triple = _fast_hash(fields[3])
      def next = _fold_checked(hi,lo,triple[0],triple[1])
      hi = next[0]
      lo = next[1]
   }
   if fields[4] == "1" {
      def emulator = _fast_hash(fields[5])
      def first = _fold_checked(hi,lo,emulator[0],emulator[1])
      def second = _fold_checked(first[0],first[1],emu_hash[0],emu_hash[1])
      hi = second[0]
      lo = second[1]
   }
   def int env_img_count = _parse_count(fields[7])
   if env_img_count < 0 { return "" }
   mut int j = 8
   if env_img_count > (fields.len - j) / 3 { return "" }
   mut int k = 0
   while k < env_img_count {
      def env = fields[j]
      def int key_len = _parse_count(fields[j+1])
      def image = _parse64(fields[j+2])
      if key_len < 0 || key_len > env.len || image.len != 2 { return "" }
      def key_hash = _fast_hash_part(env,0,key_len)
      def value = _fold_checked(key_hash[0],key_hash[1],image[0],image[1])
      hi = hi ^ value[0]
      lo = lo ^ value[1]
      j += 3
      k += 1
   }
   if j >= fields.len { return "" }
   def int env_count = _parse_count(fields[j])
   j += 1
   if env_count < 0 || env_count > fields.len - j { return "" }
   k = 0
   while k < env_count {
      def env_hash = _fast_hash(fields[j])
      def next = _fold_checked(hi,lo,env_hash[0],env_hash[1])
      hi = next[0]
      lo = next[1]
      j += 1
      k += 1
   }
   if j >= fields.len { return "" }
   def int core_count = _parse_count(fields[j])
   j += 1
   if core_count < 0 || core_count > (fields.len - j) / 2 { return "" }
   k = 0
   while k < core_count {
      def path = fields[j]
      def content = _parse64(fields[j+1])
      if content.len != 2 { return "" }
      if content[0] == 0 && content[1] == 0 { return _hex64(0,0) }
      def path_hash = _fast_hash(path)
      def with_path = _fold_checked(hi,lo,path_hash[0],path_hash[1])
      def with_content = _fold_checked(with_path[0],with_path[1],content[0],content[1])
      hi = with_content[0]
      lo = with_content[1]
      j += 2
      k += 1
   }
   if j != fields.len { return "" }
   _hex64(hi,lo)
}

fn signature_bin(list fields) str {
   "Fold compiler image content hashes into the cached binary fingerprint."
   if fields.len != 4 { return "" }
   def first = _parse64(fields[0])
   if first.len != 2 { return "" }
   mut int hi = first[0]
   mut int lo = first[1]
   mut int j = 1
   while j < 4 {
      def value = _parse64(fields[j])
      if value.len != 2 { return "" }
      def next = _fnv_fold64(hi,lo,value[0],value[1])
      hi = next[0]
      lo = next[1]
      j += 1
   }
   _hex64(hi,lo)
}

fn signature_prefix(list fields) str {
   "Fold fixture path, cached binary, standard library hashes and execution mode."
   if fields.len != 5 { return "" }
   def bin = _parse64(fields[1])
   def std_path = _parse64(fields[2])
   def std_bc = _parse64(fields[3])
   if bin.len != 2 || std_path.len != 2 || std_bc.len != 2 { return "" }
   def path_hash = _fast_hash(fields[0])
   mut int hi = 0x14650fb0
   mut int lo = 0x739d0383
   def h0 = _fnv_fold64(hi,lo,path_hash[0],path_hash[1])
   def h1 = _fnv_fold64(h0[0],h0[1],bin[0],bin[1])
   def h2 = _fnv_fold64(h1[0],h1[1],std_path[0],std_path[1])
   def h3 = _fnv_fold64(h2[0],h2[1],std_bc[0],std_bc[1])
   hi = h3[0]
   lo = h3[1]
   mut int i = 0
   while i < fields[4].len {
      def next = _fnv_byte(hi,lo,load8(fields[4],i))
      hi = next[0]
      lo = next[1]
      i += 1
   }
   _hex64(hi,lo)
}

fn fingerprint(list fields) str {
   "Fold per-fixture dependency graph hashes into the final test input signature."
   if fields.len < 3 || (fields.len - 3) % 2 != 0 { return "" }
   def prefix = _parse64(fields[0])
   def config = _parse64(fields[1])
   if prefix.len != 2 || config.len != 2 { return "" }
   if fields[2] == "1" || (config[0] == 0 && config[1] == 0) { return "0" }
   mut int hi = prefix[0]
   mut int lo = prefix[1]
   def started = _fold_checked(hi,lo,config[0],config[1])
   hi = started[0]
   lo = started[1]
   mut int j = 3
   while j + 1 < fields.len {
      def fast = _fast_hash(fields[j])
      def after_path = _fold_checked(hi,lo,fast[0],fast[1])
      hi = after_path[0]
      lo = after_path[1]
      def content = _parse64(fields[j+1])
      if content.len != 2 { return "" }
      def after_content = _fold_checked(hi,lo,content[0],content[1])
      hi = after_content[0]
      lo = after_content[1]
      j += 2
   }
   "1\n" + _hex64(hi,lo)
}
