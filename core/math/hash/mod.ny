;; Keywords: hash digest hmac md4 md5 sha1 sha256 sha512 sha3 blake2s ripemd160 crc32 adler32 fnv xxhash ntlm password length-extension math crypto
;; Cryptography hash helpers for algorithms, analysis, validation, or supporting math.
;; References:
;; - https://www.rfc-editor.org/rfc/rfc1321
;; - https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.180-4.pdf
module core.math.hash(crc32, adler32, fnv1a, xxh32, sha1, md5, md5_bytes, md5_into, sha256, sha256_start, sha256_finish, sha256_into, sha512, sha512_into, sha512_bytes, sha384, sha384_bytes, sha384_hex, sha384_into, sha384_hmac, _sha384_hmac_fixed, sha512_hmac, _sha512_hmac_fixed, digest_mem, ripemd160_bytes, ripemd160_hex, sha3_256, sha3_512, blake2s, sha256_hex, sha256_bytes, sha256_hmac, sha256_hmac_bytes, pbkdf2_sha256, md5_hmac, md4_bytes, md4_hex, ntlm_hash, dcc_hash, dcc2_hash, native_available, native_backend_name, native_last_error, md5_padding, sha1_padding, sha256_padding, birthday, rainbow, length_extension, hash_dict_crack, hash_brute_crack)
use core
use core.mem (zalloc, zalloc_size, malloc, free, memcpy, __copy_mem)
use core.math.bin (
   _u32, _and32, _or32, _xor32, _not32, _add32, _lshr32, _rotl32,
   _load_le32, rotr, zero_list,
)

use core.math.simd as simmd
use core.str as str
use core.checksum as csum
use core.math.hash.ntlm

fn native_available() bool {
   "The Ny hash implementations are available on every supported platform."
   true
}

fn native_backend_name() str {
   "Returns the hash implementation backend name."
   "ny"
}

fn native_last_error() str {
   "Returns an empty string; native Ny hashing needs no optional crypto provider."
   ""
}

fn _hash_norm_start(any s, int start) int {
   if !is_int(start) { start = 0 }
   if start < 0 { start = 0 }
   def n = (is_str(s) || is_bytes(s) || is_list(s)) ? s.len : 0
   if start > n { start = n }
   start
}

fn _hash_norm_span_len(any s, int start, int span_len) int {
   def n = (is_str(s) || is_bytes(s) || is_list(s)) ? s.len : 0
   if !is_int(span_len) || span_len <= 0 { span_len = n - start }
   if start + span_len > n { span_len = n - start }
   span_len
}

fn _hash_norm_span(any s, int start, int span_len) list {
   start = _hash_norm_start(s, start)
   span_len = _hash_norm_span_len(s, start, span_len)
   [start, span_len]
}

fn _hash_input_bytes(any data, int start=0, int span_len=0) list {
   start = _hash_norm_start(data, start)
   span_len = _hash_norm_span_len(data, start, span_len)
   mut out = []
   if is_str(data) || is_bytes(data) {
      out = list(span_len)
      __list_set_len(out, span_len)
      mut int src_i = start
      mut int i = 0
      while i < span_len {
         out[i] = load8(data, src_i)
         src_i += 1
         i += 1
      }
      return out
   }
   if is_list(data) {
      mut out = list(span_len)
      __list_set_len(out, span_len)
      mut int src_i = start
      mut int i = 0
      while i < span_len {
         out[i] = int(data.get(src_i)) & 255
         src_i += 1
         i += 1
      }
      return out
   }
   out
}

fn _hash_data_bytes(any data) list {
   if is_str(data) || is_bytes(data) {
      def n = data.len
      mut out = list(n)
      __list_set_len(out, n)
      mut i = 0
      while i < n {
         out[i] = load8(data, i)
         i += 1
      }
      return out
   }
   if is_list(data) {
      mut out = list(data.len)
      __list_set_len(out, data.len)
      mut i = 0
      while i < data.len {
         out[i] = int(data[i]) & 255
         i += 1
      }
      return out
   }
   []
}

fn _hash_byte(any v) int { int(v) & 255 }

fn _hash_le32(list data, int i) int {
   _hash_byte(data.get(i, 0)) |
   (_hash_byte(data.get(i + 1, 0)) << 8) |
   (_hash_byte(data.get(i + 2, 0)) << 16) |
   (_hash_byte(data.get(i + 3, 0)) << 24)
}

fn _hash_mul32(int a, int b) int {
   def aa = _u32(a)
   def bb = _u32(b)
   def alo = aa & 65535
   def ahi = aa >> 16
   def blo = bb & 65535
   def bhi = bb >> 16
   _u32((alo * blo) + (((ahi * blo) + (alo * bhi)) << 16))
}

fn _mem_to_list(ptr buf, int n) list {
   mut out = list(n)
   __list_set_len(out, n)
   mut i = 0
   while i < n {
      out[i] = load8(buf, i)
      i += 1
   }
   out
}

fn digest_mem(int kind, ptr buf, int n) list {
   "Hash `n` bytes at `buf` with Ny. `kind` is 1(MD5), 5(SHA-256), 6(SHA-512)."
   if n < 0 || (!buf && n > 0) { return [] }
   if kind == 1 {
      def digest = zalloc(16)
      if !digest || !md5_into(buf, n, digest) {
         if digest { free(digest) }
         return []
      }
      def out = _mem_to_list(digest, 16)
      free(digest)
      return out
   }
   if kind == 5 { return sha256(_mem_to_list(buf, n)) }
   if kind == 6 { return _sha512_digest_ptr(buf, n) }
   []
}

fn _hash_simmd_digest_bytes(any data) any {
   mut msg_len = 0
   if is_str(data) || is_bytes(data) || is_list(data) { msg_len = data.len }
   mut padded_len = msg_len + 1
   while (padded_len % 64) != 56 { padded_len += 1 }
   def total_len = padded_len + 8
   def msg = zalloc(total_len)
   if !msg { return nil }
   if is_str(data) || is_bytes(data) {
      ;; Both inputs expose contiguous byte storage. Copy the span in one
      ;; runtime call instead of crossing the Ny/runtime boundary per byte.
      memcpy(msg, data, msg_len)
   } else if is_list(data) {
      mut copy_i = 0
      while copy_i < msg_len {
         store8(msg, int(data[copy_i]) & 255, copy_i)
         copy_i += 1
      }
   }
   def state = sha256_start()
   if !state { free(msg) return nil }
   def result = sha256_finish(state, msg, msg_len, msg_len)
   free(msg, state)
   result
}

fn sha256_start() ptr {
   "Create a SHA-256 compression state. The caller frees it after finishing or canceling."
   def state = malloc(32)
   if !state { return 0 }
   store32(state, 0x6a09e667, 0)
   store32(state, 0xbb67ae85, 4)
   store32(state, 0x3c6ef372, 8)
   store32(state, 0xa54ff53a, 12)
   store32(state, 0x510e527f, 16)
   store32(state, 0x9b05688c, 20)
   store32(state, 0x1f83d9ab, 24)
   store32(state, 0x5be0cd19, 28)
   state
}

fn sha256_finish(ptr state, ptr tail, int used, int total) list {
   "Finalize after complete 64-byte blocks. Reserve used + 72 writable bytes at tail."
   if !state || !tail || used < 0 || total < used || (total - used) % 64 != 0 { return [] }
   def padded = ((used + 72) / 64) * 64
   memset(ptr_add(tail, used), 0, padded - used)
   store8(tail, 128, used)
   mut i = 0
   while i < 8 {
      store8(tail, ((total * 8) >> (i * 8)) & 255, padded - 1 - i)
      i += 1
   }
   _ = simmd.sha256_blocks(state, tail, padded / 64)
   mut result = list(32)
   __list_set_len(result, 32)
   mut k = 0
   while k < 8 {
      def hi = load32(state, k * 4)
      def base = k * 4
      __store_item_fast(result, base, (hi >> 24) & 255)
      __store_item_fast(result, base + 1, (hi >> 16) & 255)
      __store_item_fast(result, base + 2, (hi >> 8) & 255)
      __store_item_fast(result, base + 3, hi & 255)
      k += 1
   }
   result
}

fn _sha512_rothi(int hi, int lo, int n) int {
   if n < 32 { return ((hi >> n) | (lo << (32 - n))) & 0xffffffff }
   n -= 32
   ((lo >> n) | (hi << (32 - n))) & 0xffffffff
}

fn _sha512_rotlo(int hi, int lo, int n) int {
   if n < 32 { return ((lo >> n) | (hi << (32 - n))) & 0xffffffff }
   n -= 32
   ((hi >> n) | (lo << (32 - n))) & 0xffffffff
}

;; The SHA-512 compression state and message schedule use fixed 32-bit
;; halves.  Raw Ny byte operations avoid per-round dynamic list allocations.
def _SHA512_KHI = [1116352408, 1899447441, 3049323471, 3921009573, 961987163, 1508970993, 2453635748, 2870763221, 3624381080, 310598401, 607225278, 1426881987, 1925078388, 2162078206, 2614888103, 3248222580, 3835390401, 4022224774, 264347078, 604807628, 770255983, 1249150122, 1555081692, 1996064986, 2554220882, 2821834349, 2952996808, 3210313671, 3336571891, 3584528711, 113926993, 338241895, 666307205, 773529912, 1294757372, 1396182291, 1695183700, 1986661051, 2177026350, 2456956037, 2730485921, 2820302411, 3259730800, 3345764771, 3516065817, 3600352804, 4094571909, 275423344, 430227734, 506948616, 659060556, 883997877, 958139571, 1322822218, 1537002063, 1747873779, 1955562222, 2024104815, 2227730452, 2361852424, 2428436474, 2756734187, 3204031479, 3329325298, 3391569614, 3515267271, 3940187606, 4118630271, 116418474, 174292421, 289380356, 460393269, 685471733, 852142971, 1017036298, 1126000580, 1288033470, 1501505948, 1607167915, 1816402316]
def _SHA512_KLO = [3609767458, 602891725, 3964484399, 2173295548, 4081628472, 3053834265, 2937671579, 3664609560, 2734883394, 1164996542, 1323610764, 3590304994, 4068182383, 991336113, 633803317, 3479774868, 2666613458, 944711139, 2341262773, 2007800933, 1495990901, 1856431235, 3175218132, 2198950837, 3999719339, 766784016, 2566594879, 3203337956, 1034457026, 2466948901, 3758326383, 168717936, 1188179964, 1546045734, 1522805485, 2643833823, 2343527390, 1014477480, 1206759142, 344077627, 1290863460, 3158454273, 3505952657, 106217008, 3606008344, 1432725776, 1467031594, 851169720, 3100823752, 1363258195, 3750685593, 3785050280, 3318307427, 3812723403, 2003034995, 3602036899, 1575990012, 1125592928, 2716904306, 442776044, 593698344, 3733110249, 2999351573, 3815920427, 3928383900, 566280711, 3454069534, 4000239992, 1914138554, 2731055270, 3203993006, 320620315, 587496836, 1086792851, 365543100, 2618297676, 3409855158, 4234509866, 987167468, 1246189591]
def _SHA512_IHI = [1779033703, 3144134277, 1013904242, 2773480762, 1359893119, 2600822924, 528734635, 1541459225]
def _SHA512_ILO = [4089235720, 2227873595, 4271175723, 1595750129, 2917565137, 725511199, 4215389547, 327033209]
def _SHA384_IHI = [0xcbbb9d5d, 0x629a292a, 0x9159015a, 0x152fecd8, 0x67332667, 0x8eb44a87, 0xdb0c2e0d, 0x47b5481d]
def _SHA384_ILO = [0xc1059ed8, 0x367cd507, 0x3070dd17, 0xf70e5939, 0xffc00b31, 0x68581511, 0x64f98fa7, 0xbefa4fa4]
mut _sha512_k_mem = 0

fn _sha512_ktab() any {
   if _sha512_k_mem { return _sha512_k_mem }
   def t = malloc(640)
   mut i = 0
   while i < 80 {
      store32(t, int(_SHA512_KHI[i]), i * 8)
      store32(t, int(_SHA512_KLO[i]), i * 8 + 4)
      i += 1
   }
   _sha512_k_mem = t
   t
}

fn _sha512_core(ptr data, int n, ptr out_mem) bool {
   _sha512_core_iv(data, n, out_mem, _SHA512_IHI, _SHA512_ILO)
}

fn _sha512_core_iv(ptr data, int n, ptr out_mem, list iv_hi, list iv_lo) bool {
   if n < 0 || (!data && n > 0) || n > 9223372036854775680 { return false }
   def size = ((n + 16) / 128 + 1) * 128
   def buf = zalloc(size)
   def w = malloc(640)
   def h = malloc(64)
   if !buf || !w || !h {
      if buf { rt_secure_zero_raw(buf,size) }
      if w { rt_secure_zero_raw(w,640) }
      if h { rt_secure_zero_raw(h,64) }
      free(buf, w, h)
      return false
   }
   if n > 0 { memcpy(buf, data, n) }
   store8(buf, 128, n)
   mut bits = n * 8
   mut i = 0
   while i < 8 {
      store8(buf, bits & 255, size - 1 - i)
      bits = bits >> 8
      i += 1
   }
   i = 0
   while i < 8 {
      store32(h, int(iv_hi[i]), i * 8)
      store32(h, int(iv_lo[i]), i * 8 + 4)
      i += 1
   }
   def ktab = _sha512_ktab()
   def fin = malloc(128)
   if !fin {
      rt_secure_zero_raw(buf,size)
      rt_secure_zero_raw(w,640)
      rt_secure_zero_raw(h,64)
      free(buf, w, h)
      return false
   }
   mut off = 0
   while off < size {
      i = 0
      while i < 16 {
         def j = off + i * 8
         store32(w, (load8(buf, j) << 24) | (load8(buf, j + 1) << 16) |
            (load8(buf, j + 2) << 8) | load8(buf, j + 3), i * 8)
         store32(w, (load8(buf, j + 4) << 24) | (load8(buf, j + 5) << 16) |
            (load8(buf, j + 6) << 8) | load8(buf, j + 7), i * 8 + 4)
         i += 1
      }
      while i < 80 {
         def xh = load32(w, (i - 15) * 8)
         def xl = load32(w, (i - 15) * 8 + 4)
         def yh = load32(w, (i - 2) * 8)
         def yl = load32(w, (i - 2) * 8 + 4)
         def s0h = _sha512_rothi(xh, xl, 1) ^ _sha512_rothi(xh, xl, 8) ^ (xh >> 7)
         def s0l = (_sha512_rotlo(xh, xl, 1) ^ _sha512_rotlo(xh, xl, 8) ^ ((xl >> 7) | (xh << 25))) & 0xFFFFFFFF
         def s1h = _sha512_rothi(yh, yl, 19) ^ _sha512_rothi(yh, yl, 61) ^ (yh >> 6)
         def s1l = (_sha512_rotlo(yh, yl, 19) ^ _sha512_rotlo(yh, yl, 61) ^ ((yl >> 6) | (yh << 26))) & 0xFFFFFFFF
         def low = load32(w, (i - 16) * 8 + 4) + s0l + load32(w, (i - 7) * 8 + 4) + s1l
         store32(w, low & 0xFFFFFFFF, i * 8 + 4)
         store32(w, (load32(w, (i - 16) * 8) + s0h + load32(w, (i - 7) * 8) + s1h + (low >> 32)) & 0xFFFFFFFF, i * 8)
         i += 1
      }
      mut int ah = load32(h, 0)
      mut int al = load32(h, 4)
      mut int bh = load32(h, 8)
      mut int bl = load32(h, 12)
      mut int ch = load32(h, 16)
      mut int cl = load32(h, 20)
      mut int dh = load32(h, 24)
      mut int dl = load32(h, 28)
      mut int eh = load32(h, 32)
      mut int el = load32(h, 36)
      mut int fh = load32(h, 40)
      mut int fl = load32(h, 44)
      mut int gh = load32(h, 48)
      mut int gl = load32(h, 52)
      mut int zh = load32(h, 56)
      mut int zl = load32(h, 60)
      i = 0
      while i < 80 {
         def s1h = _sha512_rothi(eh, el, 14) ^ _sha512_rothi(eh, el, 18) ^ _sha512_rothi(eh, el, 41)
         def s1l = _sha512_rotlo(eh, el, 14) ^ _sha512_rotlo(eh, el, 18) ^ _sha512_rotlo(eh, el, 41)
         def chh = (eh & fh) ^ ((~eh) & gh)
         def chl = (el & fl) ^ ((~el) & gl)
         def low1 = zl + s1l + chl + load32(ktab, i * 8 + 4) + load32(w, i * 8 + 4)
         def t1l = low1 & 0xFFFFFFFF
         def t1h = (zh + s1h + chh + load32(ktab, i * 8) + load32(w, i * 8) + (low1 >> 32)) & 0xFFFFFFFF
         def s0h = _sha512_rothi(ah, al, 28) ^ _sha512_rothi(ah, al, 34) ^ _sha512_rothi(ah, al, 39)
         def s0l = _sha512_rotlo(ah, al, 28) ^ _sha512_rotlo(ah, al, 34) ^ _sha512_rotlo(ah, al, 39)
         def mah = (ah & bh) ^ (ah & ch) ^ (bh & ch)
         def mal = (al & bl) ^ (al & cl) ^ (bl & cl)
         def low2 = s0l + mal
         def t2l = low2 & 0xFFFFFFFF
         def t2h = (s0h + mah + (low2 >> 32)) & 0xFFFFFFFF
         zh = gh zl = gl
         gh = fh gl = fl
         fh = eh fl = el
         def newel = dl + t1l
         eh = (dh + t1h + (newel >> 32)) & 0xFFFFFFFF
         el = newel & 0xFFFFFFFF
         dh = ch dl = cl
         ch = bh cl = bl
         bh = ah bl = al
         def newal = t1l + t2l
         ah = (t1h + t2h + (newal >> 32)) & 0xFFFFFFFF
         al = newal & 0xFFFFFFFF
         i += 1
      }
      store32(fin, ah, 0) store32(fin, al, 4)
      store32(fin, bh, 8) store32(fin, bl, 12)
      store32(fin, ch, 16) store32(fin, cl, 20)
      store32(fin, dh, 24) store32(fin, dl, 28)
      store32(fin, eh, 32) store32(fin, el, 36)
      store32(fin, fh, 40) store32(fin, fl, 44)
      store32(fin, gh, 48) store32(fin, gl, 52)
      store32(fin, zh, 56) store32(fin, zl, 60)
      i = 0
      while i < 8 {
         def low = load32(h, i * 8 + 4) + load32(fin, i * 8 + 4)
         store32(h, low & 0xFFFFFFFF, i * 8 + 4)
         store32(h, (load32(h, i * 8) + load32(fin, i * 8) + (low >> 32)) & 0xFFFFFFFF, i * 8)
         i += 1
      }
      off += 128
   }
   i = 0
   while i < 8 {
      def top = load32(h, i * 8)
      def bottom = load32(h, i * 8 + 4)
      def o = i * 8
      store8(out_mem, (top >> 24) & 255, o)
      store8(out_mem, (top >> 16) & 255, o + 1)
      store8(out_mem, (top >> 8) & 255, o + 2)
      store8(out_mem, top & 255, o + 3)
      store8(out_mem, (bottom >> 24) & 255, o + 4)
      store8(out_mem, (bottom >> 16) & 255, o + 5)
      store8(out_mem, (bottom >> 8) & 255, o + 6)
      store8(out_mem, bottom & 255, o + 7)
      i += 1
   }
   ;; SHA-512 is also used inside secret-key HMAC and HKDF operations. Clear
   ;; its padded input, expanded message schedule, chaining state, and final
   ;; working state before returning those allocations to the allocator.
   rt_secure_zero_raw(buf,size)
   rt_secure_zero_raw(w,640)
   rt_secure_zero_raw(h,64)
   rt_secure_zero_raw(fin,128)
   free(buf, w, h, fin)
   true
}

;; SHA-384 over a typed byte buffer. The buffer length is public metadata;
;; bytes remain tainted, and all compression rounds use fixed-index arithmetic.
@verified
@constant_time
fn _sha384_digest_tbuf(list<int> msg) list<int> {
   def n=msg.len
   if n>16384 { return [] }
   def size=((n+16)/128+1)*128
   mut buf=list(size)
   __list_set_len(buf,size)
   mut i=0
   while i<n { buf[i]=int(msg[i])&255 i+=1 }
   buf[n]=128
   mut bit_length=n*8
   i=0
   while i<8 { buf[size-1-i]=bit_length&255 bit_length=bit_length>>8 i+=1 }
   mut schedule=list(160)
   __list_set_len(schedule,160)
   mut state=list(16)
   __list_set_len(state,16)
   i=0
   while i<8 { state[i*2]=int(_SHA384_IHI[i]) state[i*2+1]=int(_SHA384_ILO[i]) i+=1 }
   mut off=0
   while off<size {
      i=0
      while i<16 {
         def j=off+i*8
         schedule[i*2]=((int(buf[j])<<24)|(int(buf[j+1])<<16)|(int(buf[j+2])<<8)|int(buf[j+3]))&0xffffffff
         schedule[i*2+1]=((int(buf[j+4])<<24)|(int(buf[j+5])<<16)|(int(buf[j+6])<<8)|int(buf[j+7]))&0xffffffff
         i+=1
      }
      while i<80 {
         def xh=int(schedule[(i-15)*2])
         def xl=int(schedule[(i-15)*2+1])
         def yh=int(schedule[(i-2)*2])
         def yl=int(schedule[(i-2)*2+1])
         def s0h=(((xh>>1)|(xl<<31))^((xh>>8)|(xl<<24))^(xh>>7))&0xffffffff
         def s0l=(((xl>>1)|(xh<<31))^((xl>>8)|(xh<<24))^((xl>>7)|(xh<<25)))&0xffffffff
         def s1h=(((yh>>19)|(yl<<13))^((yl>>29)|(yh<<3))^(yh>>6))&0xffffffff
         def s1l=(((yl>>19)|(yh<<13))^((yh>>29)|(yl<<3))^((yl>>6)|(yh<<26)))&0xffffffff
         def low=int(schedule[(i-16)*2+1])+s0l+int(schedule[(i-7)*2+1])+s1l
         schedule[i*2+1]=low&0xffffffff
         schedule[i*2]=(int(schedule[(i-16)*2])+s0h+int(schedule[(i-7)*2])+s1h+(low>>32))&0xffffffff
         i+=1
      }
      mut ah=int(state[0]) mut al=int(state[1]) mut bh=int(state[2]) mut bl=int(state[3])
      mut ch=int(state[4]) mut cl=int(state[5]) mut dh=int(state[6]) mut dl=int(state[7])
      mut eh=int(state[8]) mut el=int(state[9]) mut fh=int(state[10]) mut fl=int(state[11])
      mut gh=int(state[12]) mut gl=int(state[13]) mut zh=int(state[14]) mut zl=int(state[15])
      i=0
      while i<80 {
         def s1h=(((eh>>14)|(el<<18))^((eh>>18)|(el<<14))^((el>>9)|(eh<<23)))&0xffffffff
         def s1l=(((el>>14)|(eh<<18))^((el>>18)|(eh<<14))^((eh>>9)|(el<<23)))&0xffffffff
         def chh=(eh&fh)^((~eh)&gh)
         def chl=(el&fl)^((~el)&gl)
         def low1=zl+s1l+chl+int(_SHA512_KLO[i])+int(schedule[i*2+1])
         def t1l=low1&0xffffffff
         def t1h=(zh+s1h+chh+int(_SHA512_KHI[i])+int(schedule[i*2])+(low1>>32))&0xffffffff
         def s0h=(((ah>>28)|(al<<4))^((al>>2)|(ah<<30))^((al>>7)|(ah<<25)))&0xffffffff
         def s0l=(((al>>28)|(ah<<4))^((ah>>2)|(al<<30))^((ah>>7)|(al<<25)))&0xffffffff
         def mah=(ah&bh)^(ah&ch)^(bh&ch)
         def mal=(al&bl)^(al&cl)^(bl&cl)
         def low2=s0l+mal
         def t2l=low2&0xffffffff
         def t2h=(s0h+mah+(low2>>32))&0xffffffff
         zh=gh zl=gl gh=fh gl=fl fh=eh fl=el
         def newel=dl+t1l
         eh=(dh+t1h+(newel>>32))&0xffffffff el=newel&0xffffffff
         dh=ch dl=cl ch=bh cl=bl bh=ah bl=al
         def newal=t1l+t2l
         ah=(t1h+t2h+(newal>>32))&0xffffffff al=newal&0xffffffff
         i+=1
      }
      def add0=state[1]+al
      state[1]=add0&0xffffffff state[0]=(state[0]+ah+(add0>>32))&0xffffffff
      def add1=state[3]+bl
      state[3]=add1&0xffffffff state[2]=(state[2]+bh+(add1>>32))&0xffffffff
      def add2=state[5]+cl
      state[5]=add2&0xffffffff state[4]=(state[4]+ch+(add2>>32))&0xffffffff
      def add3=state[7]+dl
      state[7]=add3&0xffffffff state[6]=(state[6]+dh+(add3>>32))&0xffffffff
      def add4=state[9]+el
      state[9]=add4&0xffffffff state[8]=(state[8]+eh+(add4>>32))&0xffffffff
      def add5=state[11]+fl
      state[11]=add5&0xffffffff state[10]=(state[10]+fh+(add5>>32))&0xffffffff
      def add6=state[13]+gl
      state[13]=add6&0xffffffff state[12]=(state[12]+gh+(add6>>32))&0xffffffff
      def add7=state[15]+zl
      state[15]=add7&0xffffffff state[14]=(state[14]+zh+(add7>>32))&0xffffffff
      off+=128
   }
   mut out=list(48)
   __list_set_len(out,48)
   i=0
   while i<6 {
      def hi=int(state[i*2])
      def lo=int(state[i*2+1])
      out[i*8]=(hi>>24)&255 out[i*8+1]=(hi>>16)&255 out[i*8+2]=(hi>>8)&255 out[i*8+3]=hi&255
      out[i*8+4]=(lo>>24)&255 out[i*8+5]=(lo>>16)&255 out[i*8+6]=(lo>>8)&255 out[i*8+7]=lo&255
      i+=1
   }
   rt_secure_zero_raw(buf,buf.len*8)
   rt_secure_zero_raw(schedule,schedule.len*8)
   rt_secure_zero_raw(state,state.len*8)
   out
}

@verified
@constant_time
fn _sha512_digest_tbuf(list<int> msg) list<int> {
   def n=msg.len
   if n>16384 { return [] }
   def size=((n+16)/128+1)*128
   mut buf=list(size)
   __list_set_len(buf,size)
   mut i=0
   while i<n { buf[i]=int(msg[i])&255 i+=1 }
   buf[n]=128
   mut bit_length=n*8
   i=0
   while i<8 { buf[size-1-i]=bit_length&255 bit_length=bit_length>>8 i+=1 }
   mut schedule=list(160)
   __list_set_len(schedule,160)
   mut state=list(16)
   __list_set_len(state,16)
   i=0
   while i<8 { state[i*2]=int(_SHA512_IHI[i]) state[i*2+1]=int(_SHA512_ILO[i]) i+=1 }
   mut off=0
   while off<size {
      i=0
      while i<16 {
         def j=off+i*8
         schedule[i*2]=((int(buf[j])<<24)|(int(buf[j+1])<<16)|(int(buf[j+2])<<8)|int(buf[j+3]))&0xffffffff
         schedule[i*2+1]=((int(buf[j+4])<<24)|(int(buf[j+5])<<16)|(int(buf[j+6])<<8)|int(buf[j+7]))&0xffffffff
         i+=1
      }
      while i<80 {
         def xh=int(schedule[(i-15)*2])
         def xl=int(schedule[(i-15)*2+1])
         def yh=int(schedule[(i-2)*2])
         def yl=int(schedule[(i-2)*2+1])
         def s0h=(((xh>>1)|(xl<<31))^((xh>>8)|(xl<<24))^(xh>>7))&0xffffffff
         def s0l=(((xl>>1)|(xh<<31))^((xl>>8)|(xh<<24))^((xl>>7)|(xh<<25)))&0xffffffff
         def s1h=(((yh>>19)|(yl<<13))^((yl>>29)|(yh<<3))^(yh>>6))&0xffffffff
         def s1l=(((yl>>19)|(yh<<13))^((yh>>29)|(yl<<3))^((yl>>6)|(yh<<26)))&0xffffffff
         def low=int(schedule[(i-16)*2+1])+s0l+int(schedule[(i-7)*2+1])+s1l
         schedule[i*2+1]=low&0xffffffff
         schedule[i*2]=(int(schedule[(i-16)*2])+s0h+int(schedule[(i-7)*2])+s1h+(low>>32))&0xffffffff
         i+=1
      }
      mut ah=int(state[0]) mut al=int(state[1]) mut bh=int(state[2]) mut bl=int(state[3])
      mut ch=int(state[4]) mut cl=int(state[5]) mut dh=int(state[6]) mut dl=int(state[7])
      mut eh=int(state[8]) mut el=int(state[9]) mut fh=int(state[10]) mut fl=int(state[11])
      mut gh=int(state[12]) mut gl=int(state[13]) mut zh=int(state[14]) mut zl=int(state[15])
      i=0
      while i<80 {
         def s1h=(((eh>>14)|(el<<18))^((eh>>18)|(el<<14))^((el>>9)|(eh<<23)))&0xffffffff
         def s1l=(((el>>14)|(eh<<18))^((el>>18)|(eh<<14))^((eh>>9)|(el<<23)))&0xffffffff
         def chh=(eh&fh)^((~eh)&gh)
         def chl=(el&fl)^((~el)&gl)
         def low1=zl+s1l+chl+int(_SHA512_KLO[i])+int(schedule[i*2+1])
         def t1l=low1&0xffffffff
         def t1h=(zh+s1h+chh+int(_SHA512_KHI[i])+int(schedule[i*2])+(low1>>32))&0xffffffff
         def s0h=(((ah>>28)|(al<<4))^((al>>2)|(ah<<30))^((al>>7)|(ah<<25)))&0xffffffff
         def s0l=(((al>>28)|(ah<<4))^((ah>>2)|(al<<30))^((ah>>7)|(al<<25)))&0xffffffff
         def mah=(ah&bh)^(ah&ch)^(bh&ch)
         def mal=(al&bl)^(al&cl)^(bl&cl)
         def low2=s0l+mal
         def t2l=low2&0xffffffff
         def t2h=(s0h+mah+(low2>>32))&0xffffffff
         zh=gh zl=gl gh=fh gl=fl fh=eh fl=el
         def newel=dl+t1l
         eh=(dh+t1h+(newel>>32))&0xffffffff el=newel&0xffffffff
         dh=ch dl=cl ch=bh cl=bl bh=ah bl=al
         def newal=t1l+t2l
         ah=(t1h+t2h+(newal>>32))&0xffffffff al=newal&0xffffffff
         i+=1
      }
      def add0=state[1]+al
      state[1]=add0&0xffffffff state[0]=(state[0]+ah+(add0>>32))&0xffffffff
      def add1=state[3]+bl
      state[3]=add1&0xffffffff state[2]=(state[2]+bh+(add1>>32))&0xffffffff
      def add2=state[5]+cl
      state[5]=add2&0xffffffff state[4]=(state[4]+ch+(add2>>32))&0xffffffff
      def add3=state[7]+dl
      state[7]=add3&0xffffffff state[6]=(state[6]+dh+(add3>>32))&0xffffffff
      def add4=state[9]+el
      state[9]=add4&0xffffffff state[8]=(state[8]+eh+(add4>>32))&0xffffffff
      def add5=state[11]+fl
      state[11]=add5&0xffffffff state[10]=(state[10]+fh+(add5>>32))&0xffffffff
      def add6=state[13]+gl
      state[13]=add6&0xffffffff state[12]=(state[12]+gh+(add6>>32))&0xffffffff
      def add7=state[15]+zl
      state[15]=add7&0xffffffff state[14]=(state[14]+zh+(add7>>32))&0xffffffff
      off+=128
   }
   mut out=list(64)
   __list_set_len(out,64)
   i=0
   while i<8 {
      def hi=int(state[i*2])
      def lo=int(state[i*2+1])
      out[i*8]=(hi>>24)&255 out[i*8+1]=(hi>>16)&255 out[i*8+2]=(hi>>8)&255 out[i*8+3]=hi&255
      out[i*8+4]=(lo>>24)&255 out[i*8+5]=(lo>>16)&255 out[i*8+6]=(lo>>8)&255 out[i*8+7]=lo&255
      i+=1
   }
   rt_secure_zero_raw(buf,buf.len*8)
   rt_secure_zero_raw(schedule,schedule.len*8)
   rt_secure_zero_raw(state,state.len*8)
   out
}

fn sha512_into(ptr data, int n, ptr out_mem) bool { _sha512_core(data, n, out_mem) }

fn _sha512_bytes_hex(any msg) list {
   def data = _hash_data_bytes(msg)
   def buf = malloc(data.len + 1)
   if !buf { return [] }
   mut i = 0
   while i < data.len {
      store8(buf, int(data[i]), i)
      i += 1
   }
   def out = _sha512_digest_ptr(buf, data.len)
   free(buf)
   out
}

fn sha512_bytes(any msg) list {
   "Compute SHA-512 and return a 64-byte list."
   _sha512_bytes_hex(msg)
}

fn _sha384_digest_ptr(ptr data, int n) list {
   def mem = malloc(64)
   if !mem { return [] }
   if !_sha512_core_iv(data, n, mem, _SHA384_IHI, _SHA384_ILO) {
      free(mem)
      return []
   }
   def out = _mem_to_list(mem, 48)
   free(mem)
   out
}

fn sha384_bytes(any msg) list {
   "Compute SHA-384(FIPS 180-4) and return a 48-byte list."
   def data = _hash_data_bytes(msg)
   if data.len<=16384 { return _sha384_digest_tbuf(data) }
   def buf = malloc(data.len + 1)
   if !buf { return [] }
   mut i = 0
   while i < data.len {
      store8(buf, int(data[i]), i)
      i += 1
   }
   def out = _sha384_digest_ptr(buf, data.len)
   free(buf)
   out
}

fn sha384_into(ptr data, int n, ptr out_mem) bool {
   "Write the 48-byte SHA-384 digest of `n` bytes at `data` into `out_mem`."
   if !out_mem { return false }
   def tmp = malloc(64)
   if !tmp { return false }
   def done = _sha512_core_iv(data, n, tmp, _SHA384_IHI, _SHA384_ILO)
   if done {
      mut i = 0
      while i < 48 {
         store8(out_mem, load8(tmp, i), i)
         i += 1
      }
   }
   free(tmp)
   done
}

fn sha384(any msg, int start=0, int count=0) str {
   "Compute the SHA-384 digest in Ny; returns 96 hexadecimal characters."
   def data = _hash_input_bytes(msg, start, count)
   def buf = malloc(data.len + 1)
   if !buf { return "" }
   mut i = 0
   while i < data.len {
      store8(buf, int(data[i]), i)
      i += 1
   }
   def out = _sha384_digest_ptr(buf, data.len)
   free(buf)
   bin.bytes_to_hex(out)
}

fn sha384_hex(any msg) str {
   "Compute the SHA-384 digest and return hexadecimal text."
   sha384(msg)
}

fn sha384_hmac(any key, any data) list {
   "HMAC-SHA384(RFC 2104) with a 128-byte block; returns a 48-byte list."
   def block_size = 128
   mut key_bytes = _hash_data_bytes(key)
   if key_bytes.len > block_size { key_bytes = sha384_bytes(key_bytes) }
   mut padded_key = list(block_size)
   __list_set_len(padded_key,block_size)
   mut i = 0
   while i < block_size {
      if i < key_bytes.len { padded_key[i] = int(key_bytes.get(i)) & 255 }
      i += 1
   }
   mut o_key_pad = list(block_size)
   mut i_key_pad = list(block_size)
   __list_set_len(o_key_pad,block_size)
   __list_set_len(i_key_pad,block_size)
   i=0
   while i<block_size {
      o_key_pad[i] = int(padded_key[i]) ^ 0x5c
      i_key_pad[i] = int(padded_key[i]) ^ 0x36
      i+=1
   }
   def data_bytes = _hash_data_bytes(data)
   mut inner = list(block_size + data_bytes.len)
   __list_set_len(inner,block_size + data_bytes.len)
   i=0
   while i<block_size {
      inner[i]=i_key_pad[i]
      i+=1
   }
   i = 0
   while i < data_bytes.len {
      inner[block_size+i] = int(data_bytes.get(i)) & 255
      i += 1
   }
   def inner_hash = sha384_bytes(inner)
   mut outer = list(block_size + inner_hash.len)
   __list_set_len(outer,block_size + inner_hash.len)
   i=0
   while i<block_size {
      outer[i]=o_key_pad[i]
      i+=1
   }
   i = 0
   while i < inner_hash.len {
      outer[block_size+i] = int(inner_hash.get(i)) & 255
      i += 1
   }
   sha384_bytes(outer)
}

;; Internal typed-buffer HMAC path used by RFC 6979. Buffer sizes are public
;; metadata; content loads remain secret-tainted through SHA-384 compression.
@verified
@constant_time
fn _sha384_clear_tbuf(list<int> value) list<int> {
   rt_secure_zero_raw(value,value.len*8)
   value
}

@verified
@constant_time
fn _sha384_hmac_fixed(list<int> key,list<int> data) list<int> {
   if key.len>128 || data.len>16384 { return [] }
   mut padded=list(128)
   __list_set_len(padded,128)
   mut i=0
   while i<key.len { padded[i]=int(key[i])&255 i+=1 }
   mut inner=list(128+data.len)
   __list_set_len(inner,128+data.len)
   mut outer=list(176)
   __list_set_len(outer,176)
   i=0
   while i<128 {
      inner[i]=int(padded[i])^0x36
      outer[i]=int(padded[i])^0x5c
      i+=1
   }
   i=0
   while i<data.len { inner[128+i]=int(data[i])&255 i+=1 }
   def inner_hash=_sha384_digest_tbuf(inner)
   i=0
   while i<48 { outer[128+i]=int(inner_hash[i])&255 i+=1 }
   def result=_sha384_digest_tbuf(outer)
   rt_secure_zero_raw(padded,padded.len*8)
   rt_secure_zero_raw(inner,inner.len*8)
   rt_secure_zero_raw(outer,outer.len*8)
   _=_sha384_clear_tbuf(inner_hash)
   result
}

;; Fixed-buffer HMAC-SHA-512 for deterministic private-key algorithms.
;; Lengths are bounded public metadata; key-derived pads, message buffers,
;; and intermediate digests are cleared before return.
@verified
@constant_time
fn _sha512_hmac_fixed(list<int> key,list<int> data) list<int> {
   if key.len>128 || data.len>16384 { return [] }
   mut padded=list(128)
   __list_set_len(padded,128)
   mut inner=list(128+data.len)
   __list_set_len(inner,128+data.len)
   mut outer=list(192)
   __list_set_len(outer,192)
   mut i=0
   while i<key.len { padded[i]=int(key[i])&255 i+=1 }
   i=0
   while i<128 {
      inner[i]=int(padded[i])^0x36
      outer[i]=int(padded[i])^0x5c
      i+=1
   }
   i=0
   while i<data.len { inner[128+i]=int(data[i])&255 i+=1 }
   def inner_hash=_sha512_digest_tbuf(inner)
   if inner_hash.len!=64 {
      rt_secure_zero_raw(padded,padded.len*8)
      rt_secure_zero_raw(inner,inner.len*8)
      rt_secure_zero_raw(outer,outer.len*8)
      return []
   }
   i=0
   while i<64 { outer[128+i]=int(inner_hash[i])&255 i+=1 }
   def result=_sha512_digest_tbuf(outer)
   rt_secure_zero_raw(padded,padded.len*8)
   rt_secure_zero_raw(inner,inner.len*8)
   rt_secure_zero_raw(outer,outer.len*8)
   rt_secure_zero_raw(inner_hash,inner_hash.len*8)
   result
}

fn sha512_hmac(any key, any data) list {
   "HMAC-SHA512(RFC 2104) with a 128-byte block; returns a 64-byte list."
   def block_size = 128
   mut key_bytes = _hash_data_bytes(key)
   if key_bytes.len > block_size { key_bytes = sha512_bytes(key_bytes) }
   mut padded_key = list(block_size)
   __list_set_len(padded_key,block_size)
   mut i = 0
   while i < block_size {
      if i < key_bytes.len { padded_key[i] = int(key_bytes.get(i)) & 255 }
      i += 1
   }
   mut o_key_pad = list(block_size)
   mut i_key_pad = list(block_size)
   __list_set_len(o_key_pad,block_size)
   __list_set_len(i_key_pad,block_size)
   i=0
   while i<block_size {
      o_key_pad[i] = int(padded_key[i]) ^ 0x5c
      i_key_pad[i] = int(padded_key[i]) ^ 0x36
      i+=1
   }
   def data_bytes = _hash_data_bytes(data)
   mut inner = list(block_size + data_bytes.len)
   __list_set_len(inner,block_size + data_bytes.len)
   i=0
   while i<block_size {
      inner[i]=i_key_pad[i]
      i+=1
   }
   i=0
   while i<data_bytes.len {
      inner[block_size+i]=int(data_bytes.get(i))&255
      i+=1
   }
   def inner_hash=sha512_bytes(inner)
   mut outer=list(block_size+inner_hash.len)
   __list_set_len(outer,block_size+inner_hash.len)
   i=0
   while i<block_size {
      outer[i]=o_key_pad[i]
      i+=1
   }
   i=0
   while i<inner_hash.len {
      outer[block_size+i]=int(inner_hash.get(i))&255
      i+=1
   }
   sha512_bytes(outer)
}

fn _sha512_digest_ptr(ptr data, int n) list {
   def mem = malloc(64)
   if !mem { return [] }
   if !_sha512_core(data, n, mem) {
      free(mem)
      return []
   }
   def out = _mem_to_list(mem, 64)
   free(mem)
   out
}

fn sha512(any msg, int start=0, int count=0) str {
   "Compute SHA-512 digest in Ny; returns 128 hexadecimal characters."
   def data = _hash_input_bytes(msg, start, count)
   def buf = malloc(data.len + 1)
   if !buf { return "" }
   mut i = 0
   while i < data.len {
      store8(buf, int(data[i]), i)
      i += 1
   }
   def result = _sha512_digest_ptr(buf, data.len)
   free(buf)
   bin.bytes_to_hex(result)
}

fn _bit(any v) int { int(v) }

fn _checksum_bytes(any s, int start, int count) bytes {
   def data = _hash_input_bytes(s, start, count)
   def out = bytes(data.len)
   mut i = 0
   while i < data.len {
      store8(out, int(data.get(i)), i)
      i += 1
   }
   out
}

fn crc32(any s, int start=0, int count=0) int {
   "Calculates the CRC32(Cyclic Redundancy Check) checksum of a string or buffer."
   def b = _checksum_bytes(s, start, count)
   csum.crc32(b, 0, b.len)
}

fn adler32(any s, int start=0, int count=0) int {
   "Calculates the Adler-32 checksum of a string or buffer."
   def b = _checksum_bytes(s, start, count)
   csum.adler32(b, 0, b.len)
}

fn fnv1a(any s, int start=0, int count=0) int {
   "Calculates the 32-bit FNV-1a(Fowler-Noll-Vo) hash of a string or buffer."
   def data = _hash_input_bytes(s, start, count)
   def slen = data.len
   mut h, i = 2166136261, 0
   while i < slen {
      h = _u32(((h ^ _bit(data.get(i))) * 16777619))
      i += 1
   }
   h
}

fn _xx_byte(any s, list data, bool direct, int base, int i) int {
   if direct { return load8(s, base + i) & 255 }
   _hash_byte(data.get(i, 0))
}

fn _xx_le32(any s, list data, bool direct, int base, int i) int {
   if direct {
      def int at = base + i
      return (load8(s, at) & 255) | ((load8(s, at + 1) & 255) << 8) | ((load8(s, at + 2) & 255) << 16) | ((load8(s, at + 3) & 255) << 24)
   }
   _hash_le32(data, i)
}

fn xxh32(any s, int seed=0, int start=0, int count=0) int {
   "Calculates the XXH32 hash, a fast non-cryptographic hash algorithm."
   ;; Text and byte strings are read in place. Copying them into a byte list
   ;; first made the hash panic inside large programs ("index_read out of
   ;; range" from the Vulkan texture cache key): the runtime took the list
   ;; for a string. Other inputs still go through the byte list.
   def bool direct = is_str(s) || is_bytes(s)
   def int base = direct ? _hash_norm_start(s, start) : 0
   def data = direct ? [] : _hash_input_bytes(s, start, count)
   def int slen = direct ? _hash_norm_span_len(s, base, count) : data.len
   def P1 = 2654435761
   def P2 = 2246822519
   def P3 = 3266489917
   def P4 = 668265263
   def P5 = 374761393
   mut h32 = 0
   mut p = 0
   if slen >= 16 {
      mut v1, v2 = _u32(seed + P1 + P2), _u32(seed + P2)
      mut v3, v4 = _u32(seed), _u32(seed - P1)
      while p + 16 <= slen {
         v1 = _hash_mul32(_rotl32(_u32(v1 + _hash_mul32(_bit(_xx_le32(s, data, direct, base, p)), P2)), 13), P1)
         v2 = _hash_mul32(_rotl32(_u32(v2 + _hash_mul32(_bit(_xx_le32(s, data, direct, base, p + 4)), P2)), 13), P1)
         v3 = _hash_mul32(_rotl32(_u32(v3 + _hash_mul32(_bit(_xx_le32(s, data, direct, base, p + 8)), P2)), 13), P1)
         v4 = _hash_mul32(_rotl32(_u32(v4 + _hash_mul32(_bit(_xx_le32(s, data, direct, base, p + 12)), P2)), 13), P1)
         p += 16
      }
      h32 = _u32(_rotl32(v1, 1) + _rotl32(v2, 7) + _rotl32(v3, 12) + _rotl32(v4, 18))
   } else {
      h32 = _u32(seed + P5)
   }
   h32 = _u32(h32 + slen)
   while p + 4 <= slen {
      h32 = _hash_mul32(_rotl32(_u32(h32 + _hash_mul32(_bit(_xx_le32(s, data, direct, base, p)), P3)), 17), P4)
      p = p + 4
   }
   while p < slen {
      h32 = _hash_mul32(_rotl32(_u32(h32 + _hash_mul32(_xx_byte(s, data, direct, base, p), P5)), 11), P1)
      p += 1
   }
   h32 = (h32 ^ _lshr32(h32, 15))
   h32 = _hash_mul32(h32, P2)
   h32 = (h32 ^ _lshr32(h32, 13))
   h32 = _hash_mul32(h32, P3)
   h32 = (h32 ^ _lshr32(h32, 16))
   h32
}

fn _sha1_digest_ptr(ptr data, int n) list {
   "SHA-1 digest bytes using native Ny 32-bit words."
   if n < 0 || (!data && n > 0) || n > 9223372036854775680 { return [] }
   def padded = ((n + 8) / 64 + 1) * 64
   def m = zalloc(padded)
   def w = malloc(320)
   if !m || !w {
      free(m, w)
      return []
   }
   if n > 0 { __copy_mem(m, data, n) }
   store8(m, 128, n)
   def bitlen = n * 8
   mut i = 0
   while i < 8 {
      store8(m, (bitlen >> (i * 8)) & 255, padded - i - 1)
      i += 1
   }
   mut int h0 = 0x67452301
   mut int h1 = 0xEFCDAB89
   mut int h2 = 0x98BADCFE
   mut int h3 = 0x10325476
   mut int h4 = 0xC3D2E1F0
   mut off = 0
   while off < padded {
      i = 0
      while i < 16 {
         def pos = off + i * 4
         store32(w, (load8(m, pos) << 24) | (load8(m, pos + 1) << 16) |
            (load8(m, pos + 2) << 8) | load8(m, pos + 3), i * 4)
         i += 1
      }
      while i < 80 {
         def v = load32(w, (i - 3) * 4) ^ load32(w, (i - 8) * 4) ^
         load32(w, (i - 14) * 4) ^ load32(w, (i - 16) * 4)
         store32(w, ((v << 1) | (v >> 31)) & 0xFFFFFFFF, i * 4)
         i += 1
      }
      mut int a = h0
      mut int b = h1
      mut int c = h2
      mut int d = h3
      mut int e = h4
      i = 0
      while i < 80 {
         mut int f = 0
         mut int k = 0
         if i < 20 {
            f = (b & c) | ((b ^ 0xFFFFFFFF) & d)
            k = 0x5A827999
         } elif i < 40 {
            f = b ^ c ^ d
            k = 0x6ED9EBA1
         } elif i < 60 {
            f = (b & c) | (b & d) | (c & d)
            k = 0x8F1BBCDC
         } else {
            f = b ^ c ^ d
            k = 0xCA62C1D6
         }
         def temp = (((a << 5) | (a >> 27)) + f + e + k + load32(w, i * 4)) & 0xFFFFFFFF
         e = d
         d = c
         c = ((b << 30) | (b >> 2)) & 0xFFFFFFFF
         b = a
         a = temp
         i += 1
      }
      h0 = (h0 + a) & 0xFFFFFFFF
      h1 = (h1 + b) & 0xFFFFFFFF
      h2 = (h2 + c) & 0xFFFFFFFF
      h3 = (h3 + d) & 0xFFFFFFFF
      h4 = (h4 + e) & 0xFFFFFFFF
      off += 64
   }
   mut out = list(0)
   def words = [h0,h1,h2,h3,h4]
   i = 0
   while i < 5 {
      def x = int(words[i])
      out = out.append((x >> 24) & 255)
      out = out.append((x >> 16) & 255)
      out = out.append((x >> 8) & 255)
      out = out.append(x & 255)
      i += 1
   }
   free(m, w)
   out
}

fn sha1(any s, int start=0, int count=0) str {
   "Compute SHA-1 digest in native Ny; returns forty hexadecimal characters."
   def data = _hash_input_bytes(s, start, count)
   def buf = malloc(data.len + 1)
   if !buf { return "" }
   mut i = 0
   while i < data.len {
      store8(buf, int(data[i]), i)
      i += 1
   }
   def out = _sha1_digest_ptr(buf, data.len)
   free(buf)
   bin.bytes_to_hex(out)
}

fn md5_into(ptr data, int n, ptr out) bool {
   "Writes the 16-byte MD5 digest of `n` bytes at `data` to `out`; false on allocation failure."
   if n < 0 || !out || (!data && n > 0) { return false }
   def int p_len = ((n + 8) / 64 + 1) * 64
   def m = zalloc(p_len)
   if !m { return false }
   if n > 0 { memcpy(m, data, n) }
   store8(m, 128, n)
   def int bitlen = n * 8
   mut int bi = 0
   while bi < 8 {
      store8(m, (bitlen >> (bi * 8)) & 255, p_len - 8 + bi)
      bi += 1
   }
   def K = [
      3614090360, 3905402710, 606105819, 3250441966, 4118548399, 1200080426, 2821735955, 4249261313,
      1770035416, 2336552879, 4294925233, 2304563134, 1804603682, 4254626195, 2792965006, 1236535329,
      4129170786, 3225465664, 643717713, 3921069994, 3593408605, 38016083, 3634488961, 3889429448,
      568446438, 3275163606, 4107603335, 1163531501, 2850285829, 4243563512, 1735328473, 2368359562,
      4294588738, 2272392833, 1839030562, 4259657740, 2763975236, 1272893353, 4139469664, 3200236656,
      681279174, 3936430074, 3572445317, 76029189, 3654602809, 3873151461, 530742520, 3299628645,
      4096336452, 1126891415, 2878612391, 4237533241, 1700485571, 2399980690, 4293915773, 2240044497,
      1873313359, 4264355552, 2734768916, 1309151649, 4149444226, 3174756917, 718787259, 3951481745
   ]
   def S = [
      7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
      5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
      4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
      6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
   ]
   mut int h0 = 1732584193
   mut int h1 = 4023233417
   mut int h2 = 2562383102
   mut int h3 = 271733878
   mut int off = 0
   while off < p_len {
      mut int a = h0
      mut int b = h1
      mut int c = h2
      mut int d = h3
      mut int i = 0
      while i < 64 {
         mut int f = 0
         mut int g = 0
         if i < 16 {
            def _tv800_0 = _or32(_and32(b, c), _and32(_not32(b), d))
            def _tv800_1 = i
            f = _tv800_0
            g = _tv800_1
         } else if i < 32 {
            def _tv802_0 = _or32(_and32(d, b), _and32(_not32(d), c))
            def _tv802_1 = (5 * i + 1) % 16
            f = _tv802_0
            g = _tv802_1
         } else if i < 48 {
            def _tv804_0 = _xor32(_xor32(b, c), d)
            def _tv804_1 = (3 * i + 5) % 16
            f = _tv804_0
            g = _tv804_1
         } else {
            def _tv806_0 = _xor32(c, _or32(b, _not32(d)))
            def _tv806_1 = (7 * i) % 16
            f = _tv806_0
            g = _tv806_1
         }
         def int M_g = _load_le32(m, off + g * 4)
         def int round_sum = _add32(_add32(_add32(a, f), K[i]), M_g)
         def int shift = S[i]
         def int rotated = ((round_sum << shift) | (round_sum >> (32 - shift))) & 0xffffffff
         def int temp = _add32(b, rotated)
         def _tv813_0 = d
         def _tv813_1 = c
         a = _tv813_0
         d = _tv813_1
         def _tv814_0 = b
         def _tv814_1 = temp
         c = _tv814_0
         b = _tv814_1
         i += 1
      }
      def _tv817_0 = _u32(h0 + a)
      def _tv817_1 = _u32(h1 + b)
      h0 = _tv817_0
      h1 = _tv817_1
      def _tv818_0 = _u32(h2 + c)
      def _tv818_1 = _u32(h3 + d)
      h2 = _tv818_0
      h3 = _tv818_1
      off = off + 64
   }
   free(m)
   mut int wi = 0
   while wi < 4 {
      store8(out, (h0 >> (wi * 8)) & 255, wi)
      store8(out, (h1 >> (wi * 8)) & 255, 4 + wi)
      store8(out, (h2 >> (wi * 8)) & 255, 8 + wi)
      store8(out, (h3 >> (wi * 8)) & 255, 12 + wi)
      wi += 1
   }
   true
}

fn md5(any s, int start=0, int count=0) str {
   "Calculates the MD5(Message-Digest Algorithm 5) hash of a string or buffer. " +
   "Returns a 32-character hexadecimal string."
   def data = _hash_input_bytes(s, start, count)
   def slen = data.len
   def buf = zalloc_or_panic(slen + 16, "hash input buffer")
   mut cpi = 0
   while cpi < slen {
      store8(buf, data.get(cpi), cpi)
      cpi += 1
   }
   def digest = zalloc_or_panic(16, "hash digest buffer")
   if !md5_into(buf, slen, digest) {
      free(buf, digest)
      panic("md5: allocation failed")
   }
   mut hex = ""
   mut di = 0
   while di < 16 {
      hex = hex + str.to_hex(load8(digest, di), 2)
      di += 1
   }
   free(buf, digest)
   hex
}

fn md5_bytes(any data) list {
   "Compute MD5 and return a 16-byte list."
   md5(data).unhex
}

def SHA256_K = [0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85, 0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2]

fn _sha256_rotr(int x, int n) int {
   ((x >> n) | (x << (32 - n))) & 0xffffffff
}

fn _sha256_ch(int x, int y, int z) int { (x & y) ^ ((0xffffffff ^ x) & z) }

fn _sha256_maj(int x, int y, int z) int { (x & y) ^ (x & z) ^ (y & z) }

fn sha256(any data) list {
   "Compute SHA-256 hash of message(string or bytes). Returns bytes list."
   if is_str(data) || is_bytes(data) {
      def digest = __simmd_sha256_digest_mem(data, data.len)
      if digest != nil { return digest }
   }
   ;; The runtime SIMD path is an optional optimization of the native digest.
   def simmd_digest = _hash_simmd_digest_bytes(data)
   if simmd_digest != nil { return simmd_digest }
   mut msg_len = 0
   if is_str(data) || is_bytes(data) || is_list(data) { msg_len = data.len }
   mut padded_len = msg_len + 1
   while (padded_len % 64) != 56 { padded_len += 1 }
   def total_len = padded_len + 8
   def msg = zalloc(total_len)
   def w = malloc(512)
   if !msg || !w {
      free(msg, w)
      return []
   }
   mut copy_i = 0
   if is_str(data) || is_bytes(data) {
      while copy_i < msg_len {
         store8(msg, load8(data, copy_i), copy_i)
         copy_i += 1
      }
   } else if is_list(data) {
      while copy_i < msg_len {
         store8(msg, int(data[copy_i]) & 255, copy_i)
         copy_i += 1
      }
   }
   store8(msg, 128, msg_len)
   def bit_len = msg_len * 8
   mut i = 7
   while i >= 0 {
      store8(msg, (bit_len >> (i * 8)) & 255, total_len - 8 + (7 - i))
      i -= 1
   }
   mut h0 = 0x6a09e667
   mut h1 = 0xbb67ae85
   mut h2 = 0x3c6ef372
   mut h3 = 0xa54ff53a
   mut h4 = 0x510e527f
   mut h5 = 0x9b05688c
   mut h6 = 0x1f83d9ab
   mut h7 = 0x5be0cd19
   mut chunk_start = 0
   while chunk_start < total_len {
      i = 0
      while i < 16 {
         def idx = chunk_start + i * 4
         def word = (load8(msg, idx) << 24) | (load8(msg, idx + 1) << 16) |
         (load8(msg, idx + 2) << 8) | load8(msg, idx + 3)
         store64(w, word & 0xffffffff, i * 8)
         i += 1
      }
      while i < 64 {
         def wm15 = load64(w, (i - 15) * 8)
         def wm2 = load64(w, (i - 2) * 8)
         def s0 = _sha256_rotr(wm15, 7) ^ _sha256_rotr(wm15, 18) ^ (wm15 >> 3)
         def s1 = _sha256_rotr(wm2, 17) ^ _sha256_rotr(wm2, 19) ^ (wm2 >> 10)
         def word = load64(w, (i - 16) * 8) + s0 + load64(w, (i - 7) * 8) + s1
         store64(w, word & 0xffffffff, i * 8)
         i += 1
      }
      mut a, b = h0, h1
      mut c, d = h2, h3
      mut e, f = h4, h5
      mut g = h6
      mut hh = h7
      i = 0
      while i < 64 {
         def t1 = (hh + (_sha256_rotr(e, 6) ^ _sha256_rotr(e, 11) ^ _sha256_rotr(e, 25)) +
            _sha256_ch(e, f, g) + SHA256_K[i] + load64(w, i * 8)) & 0xffffffff
         def t2 = ((_sha256_rotr(a, 2) ^ _sha256_rotr(a, 13) ^ _sha256_rotr(a, 22)) + _sha256_maj(a, b, c)) & 0xffffffff
         hh = g
         g = f
         f = e
         e = (d + t1) & 0xffffffff
         d = c
         c = b
         b = a
         a = (t1 + t2) & 0xffffffff
         i += 1
      }
      h0 = (h0 + a) & 0xffffffff
      h1 = (h1 + b) & 0xffffffff
      h2 = (h2 + c) & 0xffffffff
      h3 = (h3 + d) & 0xffffffff
      h4 = (h4 + e) & 0xffffffff
      h5 = (h5 + f) & 0xffffffff
      h6 = (h6 + g) & 0xffffffff
      h7 = (h7 + hh) & 0xffffffff
      chunk_start += 64
   }
   free(msg, w)
   mut result = list(32)
   __list_set_len(result, 32)
   mut k = 0
   while k < 8 {
      def hi = match k {
         0 -> h0
         1 -> h1
         2 -> h2
         3 -> h3
         4 -> h4
         5 -> h5
         6 -> h6
         _ -> h7
      }
      def base = k * 4
      __store_item_fast(result, base, (hi >> 24) & 255)
      __store_item_fast(result, base + 1, (hi >> 16) & 255)
      __store_item_fast(result, base + 2, (hi >> 8) & 255)
      __store_item_fast(result, base + 3, hi & 255)
      k += 1
   }
   result
}

fn sha256_into(bytes data, bytes out) bool {
   "Write SHA-256 of a byte buffer into a reusable 32-byte buffer."
   if out.len < 32 { return false }
   __simmd_sha256_digest_mem_into(data, data.len, out)
}

fn sha256_hex(any data) str {
   "Compute SHA-256 hash and return as hex string."
   bin.bytes_to_hex(sha256(data))
}

fn sha256_bytes(any data) list {
   "Compute SHA-256 hash. Returns bytes list.
   Accepts string, bytes, or byte-list."
   sha256(data)
}

def _RIPEMD160_R = [
   0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
   7, 4, 13, 1, 10, 6, 15, 3, 12, 0, 9, 5, 2, 14, 11, 8,
   3, 10, 14, 4, 9, 15, 8, 1, 2, 7, 0, 6, 13, 11, 5, 12,
   1, 9, 11, 10, 0, 8, 12, 4, 13, 3, 7, 15, 14, 5, 6, 2,
   4, 0, 5, 9, 7, 12, 2, 10, 14, 1, 3, 8, 11, 6, 15, 13
]

def _RIPEMD160_RP = [
   5, 14, 7, 0, 9, 2, 11, 4, 13, 6, 15, 8, 1, 10, 3, 12,
   6, 11, 3, 7, 0, 13, 5, 10, 14, 15, 8, 12, 4, 9, 1, 2,
   15, 5, 1, 3, 7, 14, 6, 9, 11, 8, 12, 2, 10, 0, 4, 13,
   8, 6, 4, 1, 3, 11, 15, 0, 5, 12, 2, 13, 9, 7, 10, 14,
   12, 15, 10, 4, 1, 5, 8, 7, 6, 2, 13, 14, 0, 3, 9, 11
]

def _RIPEMD160_S = [
   11, 14, 15, 12, 5, 8, 7, 9, 11, 13, 14, 15, 6, 7, 9, 8,
   7, 6, 8, 13, 11, 9, 7, 15, 7, 12, 15, 9, 11, 7, 13, 12,
   11, 13, 6, 7, 14, 9, 13, 15, 14, 8, 13, 6, 5, 12, 7, 5,
   11, 12, 14, 15, 14, 15, 9, 8, 9, 14, 5, 6, 8, 6, 5, 12,
   9, 15, 5, 11, 6, 8, 13, 12, 5, 12, 13, 14, 11, 8, 5, 6
]

def _RIPEMD160_SP = [
   8, 9, 9, 11, 13, 15, 15, 5, 7, 7, 8, 11, 14, 14, 12, 6,
   9, 13, 15, 7, 12, 8, 9, 11, 7, 7, 12, 7, 6, 15, 13, 11,
   9, 7, 15, 11, 8, 6, 6, 14, 12, 13, 5, 14, 13, 13, 7, 5,
   15, 5, 8, 11, 14, 14, 6, 14, 6, 9, 12, 9, 12, 5, 15, 8,
   8, 5, 12, 9, 12, 5, 14, 6, 8, 13, 6, 5, 15, 13, 11, 11
]

fn _ripemd160_f(int j, int x, int y, int z) int {
   if j < 16 { return _xor32(_xor32(x, y), z) }
   if j < 32 { return _or32(_and32(x, y), _and32(_not32(x), z)) }
   if j < 48 { return _xor32(_or32(x, _not32(y)), z) }
   if j < 64 { return _or32(_and32(x, z), _and32(y, _not32(z))) }
   _xor32(x, _or32(y, _not32(z)))
}

fn _ripemd160_k(int j) int {
   if j < 16 { return 0x00000000 }
   if j < 32 { return 0x5a827999 }
   if j < 48 { return 0x6ed9eba1 }
   if j < 64 { return 0x8f1bbcdc }
   0xa953fd4e
}

fn _ripemd160_kp(int j) int {
   if j < 16 { return 0x50a28be6 }
   if j < 32 { return 0x5c4dd124 }
   if j < 48 { return 0x6d703ef3 }
   if j < 64 { return 0x7a6d76e9 }
   0x00000000
}

fn _ripemd160_word(list msg, int off, int i) int {
   def p = off + i * 4
   (int(msg[p]) | (int(msg[p + 1]) << 8) | (int(msg[p + 2]) << 16) | (int(msg[p + 3]) << 24)) & 0xFFFFFFFF
}

fn _ripemd160_append_le32(list out, int x) list {
   out = out.append(x & 255)
   out = out.append((x >> 8) & 255)
   out = out.append((x >> 16) & 255)
   return out.append((x >> 24) & 255)
}

fn _ripemd160_pure(any data) list {
   mut msg = _hash_data_bytes(data)
   def bit_len = msg.len * 8
   msg = msg.append(128)
   while (msg.len % 64) != 56 { msg = msg.append(0) }
   mut i = 0
   while i < 8 {
      msg = msg.append((bit_len >> (8 * i)) & 255)
      i += 1
   }
   mut h0, h1 = 0x67452301, 0xefcdab89
   mut h2, h3 = 0x98badcfe, 0x10325476
   mut h4 = 0xc3d2e1f0
   mut off = 0
   while off < msg.len {
      mut al, bl = h0, h1
      mut cl, dl = h2, h3
      mut el = h4
      mut ar = h0
      mut br = h1
      mut cr = h2
      mut dr = h3
      mut er = h4
      i = 0
      while i < 80 {
         def tl0 = _add32(_add32(_add32(al, _ripemd160_f(i, bl, cl, dl)), _ripemd160_word(msg, off, _RIPEMD160_R[i])), _ripemd160_k(i))
         def tl = _add32(_rotl32(tl0, _RIPEMD160_S[i]), el)
         def _tv1107_0 = el
         def _tv1107_1 = dl
         al = _tv1107_0
         el = _tv1107_1
         def _tv1108_0 = _rotl32(cl, 10)
         def _tv1108_1 = bl
         dl = _tv1108_0
         cl = _tv1108_1
         bl = tl
         def jr = 79 - i
         def tr0 = _add32(_add32(_add32(ar, _ripemd160_f(jr, br, cr, dr)), _ripemd160_word(msg, off, _RIPEMD160_RP[i])), _ripemd160_kp(i))
         def tr = _add32(_rotl32(tr0, _RIPEMD160_SP[i]), er)
         def _tv1113_0 = er
         def _tv1113_1 = dr
         ar = _tv1113_0
         er = _tv1113_1
         def _tv1114_0 = _rotl32(cr, 10)
         def _tv1114_1 = br
         dr = _tv1114_0
         cr = _tv1114_1
         br = tr
         i += 1
      }
      def t = _add32(_add32(h1, cl), dr)
      def _tv1119_0 = _add32(_add32(h2, dl), er)
      def _tv1119_1 = _add32(_add32(h3, el), ar)
      h1 = _tv1119_0
      h2 = _tv1119_1
      def _tv1120_0 = _add32(_add32(h4, al), br)
      def _tv1120_1 = _add32(_add32(h0, bl), cr)
      h3 = _tv1120_0
      h4 = _tv1120_1
      h0 = t
      off += 64
   }
   mut out = []
   out = _ripemd160_append_le32(out, h0)
   out = _ripemd160_append_le32(out, h1)
   out = _ripemd160_append_le32(out, h2)
   out = _ripemd160_append_le32(out, h3)
   _ripemd160_append_le32(out, h4)
}

fn ripemd160_bytes(any data) list {
   "Compute RIPEMD-160 hash of message(string or bytes). Returns bytes list.
   Uses the native Ny RIPEMD-160 implementation."
   _ripemd160_pure(data)
}

fn ripemd160_hex(any data) str {
   "Compute RIPEMD-160 hash and return as hex string."
   bin.bytes_to_hex(ripemd160_bytes(data))
}

;; Keccak-f[1600] lanes are two 32-bit words.  This avoids signed
;; 64-bit overflow and tagged bigint coercions on each backend.
def _KECCAK_RC_LO = [0x00000001, 0x00008082, 0x0000808a, 0x80008000, 0x0000808b, 0x80000001, 0x80008081, 0x00008009, 0x0000008a, 0x00000088, 0x80008009, 0x8000000a, 0x8000808b, 0x0000008b, 0x00008089, 0x00008003, 0x00008002, 0x00000080, 0x0000800a, 0x8000000a, 0x80008081, 0x00008080, 0x80000001, 0x80008008]
def _KECCAK_RC_HI = [0x00000000, 0x00000000, 0x80000000, 0x80000000, 0x00000000, 0x00000000, 0x80000000, 0x80000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x00000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x80000000, 0x00000000, 0x80000000, 0x80000000, 0x80000000, 0x00000000, 0x80000000]
def _KECCAK_RHO = [0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43, 25, 39, 41, 45, 15, 21, 8, 18, 2, 61, 56, 14]

fn _keccak_rot(int lo, int hi, int n) list {
   if n == 0 { return [lo, hi] }
   if n == 32 { return [hi, lo] }
   if n > 32 { return _keccak_rot(hi, lo, n - 32) }
   [((lo << n) | (hi >> (32 - n))) & 0xFFFFFFFF,
      ((hi << n) | (lo >> (32 - n))) & 0xFFFFFFFF]
}

fn _keccak_f1600(ptr st) bool {
   def c = malloc(40)
   def d = malloc(40)
   def b = malloc(200)
   if !c || !d || !b {
      free(c, d, b)
      return false
   }
   mut round = 0
   while round < 24 {
      ;; Theta: xor the five lanes in each column.
      mut x = 0
      while x < 5 {
         mut lo = 0
         mut hi = 0
         mut y = 0
         while y < 5 {
            def off = (x + 5 * y) * 8
            lo = lo ^ load32(st, off)
            hi = hi ^ load32(st, off + 4)
            y += 1
         }
         store32(c, lo, x * 8)
         store32(c, hi, x * 8 + 4)
         x += 1
      }
      x = 0
      while x < 5 {
         def prior = (x + 4) % 5
         def after = (x + 1) % 5
         def rot = _keccak_rot(load32(c, after * 8), load32(c, after * 8 + 4), 1)
         store32(d, load32(c, prior * 8) ^ int(rot[0]), x * 8)
         store32(d, load32(c, prior * 8 + 4) ^ int(rot[1]), x * 8 + 4)
         x += 1
      }
      ;; Rho and Pi: rotate each lane and permute the two dimensions.
      mut y = 0
      while y < 5 {
         x = 0
         while x < 5 {
            def lane = x + 5 * y
            def src = lane * 8
            def r = _keccak_rot(load32(st, src) ^ load32(d, x * 8),
               load32(st, src + 4) ^ load32(d, x * 8 + 4),
               int(_KECCAK_RHO[lane]))
            def dest = (y + 5 * ((2 * x + 3 * y) % 5)) * 8
            store32(b, int(r[0]), dest)
            store32(b, int(r[1]), dest + 4)
            x += 1
         }
         y += 1
      }
      ;; Chi: one 5-lane row at a time.
      y = 0
      while y < 5 {
         x = 0
         while x < 5 {
            def base = (x + 5 * y) * 8
            def next = ((x + 1) % 5 + 5 * y) * 8
            def next2 = ((x + 2) % 5 + 5 * y) * 8
            store32(st, load32(b, base) ^ ((load32(b, next) ^ 0xFFFFFFFF) & load32(b, next2)), base)
            store32(st, load32(b, base + 4) ^ ((load32(b, next + 4) ^ 0xFFFFFFFF) & load32(b, next2 + 4)), base + 4)
            x += 1
         }
         y += 1
      }
      ;; Iota.
      store32(st, load32(st, 0) ^ int(_KECCAK_RC_LO[round]), 0)
      store32(st, load32(st, 4) ^ int(_KECCAK_RC_HI[round]), 4)
      round += 1
   }
   free(c, d, b)
   true
}

fn _sha3_common(any data, int capacity, int out_len) str {
   mut msg = _hash_data_bytes(data)
   def rate_bytes = (1600 - capacity) / 8
   msg = msg.append(0x06)
   while msg.len % rate_bytes != 0 { msg = msg.append(0) }
   msg[msg.len - 1] = int(msg[msg.len - 1]) ^ 0x80
   def st = zalloc(200)
   if !st { return "" }
   mut off = 0
   while off < msg.len {
      mut j = 0
      while j < rate_bytes {
         store8(st, load8(st, j) ^ int(msg[off + j]), j)
         j += 1
      }
      if !_keccak_f1600(st) { free(st) return "" }
      off += rate_bytes
   }
   mut out = str.Builder(out_len / 4)
   mut k = 0
   while k < out_len / 8 {
      out = str.builder_append(out, str.to_hex(load8(st, k), 2))
      k += 1
   }
   def digest = str.builder_to_str(out)
   str.builder_free(out)
   free(st)
   digest
}

fn sha3_256(any data) str {
   "Return SHA3-256 digest as a hexadecimal string."
   _sha3_common(data, 512, 256)
}

fn sha3_512(any data) str {
   "Return SHA3-512 digest as a hexadecimal string."
   _sha3_common(data, 1024, 512)
}

def _BLAKE2S_IV = [
   0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
   0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
]

def _BLAKE2S_SIGMA = [[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15], [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3], [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4], [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8], [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13], [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9], [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11], [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10], [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5], [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0]]

fn _blake2s_g(list v, int a, int b, int c, int d, int x, int y) any {
   mut int va = int(v.get(a))
   mut int vb = int(v.get(b))
   mut int vc = int(v.get(c))
   mut int vd = int(v.get(d))
   va = _u32(va + vb + x)
   vd = rotr(vd ^ va, 16, 32)
   vc = _u32(vc + vd)
   vb = rotr(vb ^ vc, 12, 32)
   va = _u32(va + vb + y)
   vd = rotr(vd ^ va, 8, 32)
   vc = _u32(vc + vd)
   vb = rotr(vb ^ vc, 7, 32)
   v[a] = va
   v[b] = vb
   v[c] = vc
   v[d] = vd
}

fn _blake2s_le32(list msg, int off) int {
   mut word = 0
   mut i = 0
   while i < 4 {
      if off + i < msg.len { word = word | ((int(msg[off + i]) & 255) << (8 * i)) }
      i += 1
   }
   word
}

fn blake2s(any data, any key=nil, int out_len=32) str {
   "Return BLAKE2s digest as a hexadecimal string."
   mut msg = _hash_data_bytes(data)
   def int key_len = key == nil ? 0 : key.len
   if out_len < 1 || out_len > 32 || key_len > 32 { return "" }
   mut h = list(0)
   mut iv_i = 0
   while iv_i < 8 {
      h = h.append(int(_BLAKE2S_IV[iv_i]))
      iv_i += 1
   }
   h[0] = _u32(int(h[0]) ^ (0x01010000 | (key_len << 8) | out_len))
   if key != nil && key_len > 0 {
      mut k_pad = _hash_data_bytes(key)
      while k_pad.len < 64 { k_pad = k_pad.append(0) }
      msg = k_pad.extend(msg)
   }
   def n = msg.len
   mut p, t = 0, 0
   while p < n || n == 0 {
      def block_len = (n - p < 64) ? (n - p) : 64
      t += block_len
      def is_last = (p + block_len == n)
      mut m, i = list(16), 0 while i < 16 {
         m[i] = _blake2s_le32(msg, p + i*4)
         i += 1
      }
      mut v = list(0)
      mut vi = 0
      while vi < 8 { v = v.append(int(h[vi])) vi += 1 }
      vi = 0
      while vi < 8 { v = v.append(int(_BLAKE2S_IV[vi])) vi += 1 }
      v[12] = int(v.get(12)) ^ t
      if is_last { v[14] = _u32(int(v.get(14)) ^ 0xffffffff) }
      mut r = 0 while r < 10 {
         def sig = _BLAKE2S_SIGMA.get(r)
         _blake2s_g(v, 0, 4, 8, 12, int(m.get(sig.get(0))), int(m.get(sig.get(1))))
         _blake2s_g(v, 1, 5, 9, 13, int(m.get(sig.get(2))), int(m.get(sig.get(3))))
         _blake2s_g(v, 2, 6, 10, 14, int(m.get(sig.get(4))), int(m.get(sig.get(5))))
         _blake2s_g(v, 3, 7, 11, 15, int(m.get(sig.get(6))), int(m.get(sig.get(7))))
         _blake2s_g(v, 0, 5, 10, 15, int(m.get(sig.get(8))), int(m.get(sig.get(9))))
         _blake2s_g(v, 1, 6, 11, 12, int(m.get(sig.get(10))), int(m.get(sig.get(11))))
         _blake2s_g(v, 2, 7, 8, 13, int(m.get(sig.get(12))), int(m.get(sig.get(13))))
         _blake2s_g(v, 3, 4, 9, 14, int(m.get(sig.get(14))), int(m.get(sig.get(15))))
         r += 1
      }
      i = 0 while i < 8 {
         h[i] = int(h.get(i)) ^ int(v.get(i)) ^ int(v.get(i+8))
         i += 1
      }
      p += 64
      if n == 0 { break }
   }
   mut out = str.Builder(out_len * 2 + 8)
   mut i = 0 while i < out_len {
      def int word = int(h.get(i / 4))
      out = str.builder_append(out, str.to_hex((word >> (8 * (i % 4))) & 255, 2))
      i += 1
   }
   def hex_text = str.builder_to_str(out)
   str.builder_free(out)
   hex_text
}

fn md5_hmac(any key, any message) str {
   "HMAC-MD5 implementation."
   bin.bytes_to_hex(_hash_hmac_bytes(key, message, "md5"))
}

fn _hash_hmac_digest_bytes(str digest_name, any data) list {
   if digest_name == "md5" { return md5(data).unhex }
   if digest_name == "sha256" { return sha256(data) }
   []
}

fn _hash_hmac_bytes(any key, any data, str digest_name) list {
   def block_size = 64
   mut key_bytes = _hash_data_bytes(key)
   if key_bytes.len > block_size { key_bytes = _hash_hmac_digest_bytes(digest_name, key_bytes) }
   while key_bytes.len < block_size { key_bytes = key_bytes.append(0) }
   mut o_key_pad, i_key_pad = [], []
   mut i = 0
   while i < block_size {
      def _tv1391_0 = o_key_pad.append(key_bytes.get(i) ^ 0x5c)
      def _tv1391_1 = i_key_pad.append(key_bytes.get(i) ^ 0x36)
      o_key_pad = _tv1391_0
      i_key_pad = _tv1391_1
      i += 1
   }
   mut inner = clone(i_key_pad)
   def data_bytes = _hash_data_bytes(data)
   i = 0
   while i < data_bytes.len {
      inner = inner.append(data_bytes.get(i))
      i += 1
   }
   mut outer = clone(o_key_pad)
   def inner_hash = _hash_hmac_digest_bytes(digest_name, inner)
   i = 0
   while i < inner_hash.len {
      outer = outer.append(inner_hash.get(i))
      i += 1
   }
   _hash_hmac_digest_bytes(digest_name, outer)
}

fn sha256_hmac(any key, any data) list {
   "HMAC-SHA256."
   def simmd = __simmd_sha256_hmac_values(key, data)
   if simmd != 0 { return simmd }
   _hash_hmac_bytes(key, data, "sha256")
}

fn sha256_hmac_bytes(any key, any data) bytes {
   "HMAC-SHA256, returning a mutable byte buffer."
   def simmd = __simmd_sha256_hmac_bytes(key, data)
   if simmd != 0 { return simmd }
   def value = sha256_hmac(key, data)
   mut out = bytes(value.len)
   mut i = 0
   while i < value.len {
      store8(out, int(value.get(i)) & 255, i)
      i += 1
   }
   out
}

fn _pbkdf2_sha256_ny(any key, any salt, int iterations) bytes {
   ;; RFC 8018: PBKDF2-HMAC-SHA256 with one 32-byte output block.
   mut message = _hash_data_bytes(salt)
   message = message.append(0)
   message = message.append(0)
   message = message.append(0)
   message = message.append(1)
   mut u = _hash_hmac_bytes(key, message, "sha256")
   mut result = list(0)
   mut i = 0
   while i < 32 {
      result = result.append(int(u[i]) & 255)
      i += 1
   }
   mut round = 1
   while round < iterations {
      u = _hash_hmac_bytes(key, u, "sha256")
      i = 0
      while i < 32 {
         result[i] = (int(result[i]) ^ int(u[i])) & 255
         i += 1
      }
      round += 1
   }
   mut out = bytes(32)
   i = 0
   while i < 32 {
      store8(out, int(result[i]), i)
      i += 1
   }
   out
}

fn pbkdf2_sha256(any key, any salt, int iterations) bytes {
   "PBKDF2-HMAC-SHA256 with one 32-byte output block; native Ny fallback."
   if iterations < 1 { __panic("pbkdf2_sha256 requires at least one iteration") }
   def out = __simmd_pbkdf2_sha256_values(key, salt, iterations)
   if out != 0 { return out }
   _pbkdf2_sha256_ny(key, salt, iterations)
}

fn md5_padding(int msg_len) list {
   "Compute MD5 padding byte list."
   def bit_len = msg_len * 8
   def pad_len = ((55 - msg_len) % 64 + 64) % 64 + 1
   mut pad = [0x80]
   mut i = 1
   while i < pad_len {
      pad = pad.append(0)
      i += 1
   }
   mut j = 0
   while j < 8 {
      pad = pad.append((bit_len >> (j * 8)) & 255)
      j += 1
   }
   pad
}

fn sha1_padding(int msg_len) list {
   "Compute SHA1 padding byte list."
   def bit_len = msg_len * 8
   def pad_len = ((55 - msg_len) % 64 + 64) % 64 + 1
   mut pad = [0x80]
   mut i = 1
   while i < pad_len {
      pad = pad.append(0)
      i += 1
   }
   mut j = 7
   while j >= 0 {
      pad = pad.append((bit_len >> (j * 8)) & 255)
      j = j - 1
   }
   pad
}

fn sha256_padding(int msg_len) list {
   "Compute SHA256 padding byte list."
   sha1_padding(msg_len)
}

impl str {
   @inline
   fn md5(str s) str {
      "Return MD5 hex digest for this string."
      md5(s)
   }
   @inline
   fn sha1(str s) str {
      "Return SHA1 hex digest for this string."
      sha1(s)
   }
   @inline
   fn sha256(str s) list {
      "Return SHA256 digest bytes for this string."
      sha256(s)
   }
   @inline
   fn sha256_hex(str s) str {
      "Return SHA256 hex digest for this string."
      sha256_hex(s)
   }
   @inline
   fn sha512(str s) str {
      "Return SHA512 hex digest for this string."
      sha512(s)
   }
   @inline
   fn sha3_256(str s) str {
      "Return SHA3-256 hex digest for this string."
      sha3_256(s)
   }
   @inline
   fn sha3_512(str s) str {
      "Return SHA3-512 hex digest for this string."
      sha3_512(s)
   }
   @inline
   fn blake2s(str s) str {
      "Return BLAKE2s hex digest for this string."
      blake2s(s)
   }
   @inline
   fn ripemd160(str s) list {
      "Return RIPEMD-160 digest bytes for this string."
      ripemd160_bytes(s)
   }
   @inline
   fn ripemd160_hex(str s) str {
      "Return RIPEMD-160 hex digest for this string."
      ripemd160_hex(s)
   }
}

impl list {
   @inline
   fn md5(list b) str {
      "Return MD5 hex digest for this byte list."
      md5(b)
   }
   @inline
   fn sha1(list b) str {
      "Return SHA1 hex digest for this byte list."
      sha1(b)
   }
   @inline
   fn sha256(list b) list {
      "Return SHA256 digest bytes for this byte list."
      sha256(b)
   }
   @inline
   fn sha256_hex(list b) str {
      "Return SHA256 hex digest for this byte list."
      sha256_hex(b)
   }
   @inline
   fn sha512(list b) str {
      "Return SHA512 hex digest for this byte list."
      sha512(b)
   }
   @inline
   fn sha3_256(list b) str {
      "Return SHA3-256 hex digest for this byte list."
      sha3_256(b)
   }
   @inline
   fn sha3_512(list b) str {
      "Return SHA3-512 hex digest for this byte list."
      sha3_512(b)
   }
   @inline
   fn blake2s(list b) str {
      "Return BLAKE2s hex digest for this byte list."
      blake2s(b)
   }
   @inline
   fn ripemd160(list b) list {
      "Return RIPEMD-160 digest bytes for this byte list."
      ripemd160_bytes(b)
   }
   @inline
   fn ripemd160_hex(list b) str {
      "Return RIPEMD-160 hex digest for this byte list."
      ripemd160_hex(b)
   }
}

impl bytes {
   @inline
   fn md5(bytes b) str {
      "Return MD5 hex digest for this byte buffer."
      md5(b)
   }
   @inline
   fn sha1(bytes b) str {
      "Return SHA1 hex digest for this byte buffer."
      sha1(b)
   }
   @inline
   fn sha256(bytes b) list {
      "Return SHA256 digest bytes for this byte buffer."
      sha256(b)
   }
   @inline
   fn sha256_hex(bytes b) str {
      "Return SHA256 hex digest for this byte buffer."
      sha256_hex(b)
   }
   @inline
   fn sha512(bytes b) str {
      "Return SHA512 hex digest for this byte buffer."
      sha512(b)
   }
   @inline
   fn sha3_256(bytes b) str {
      "Return SHA3-256 hex digest for this byte buffer."
      sha3_256(b)
   }
   @inline
   fn sha3_512(bytes b) str {
      "Return SHA3-512 hex digest for this byte buffer."
      sha3_512(b)
   }
   @inline
   fn blake2s(bytes b) str {
      "Return BLAKE2s hex digest for this byte buffer."
      blake2s(b)
   }
   @inline
   fn ripemd160(bytes b) list {
      "Return RIPEMD-160 digest bytes for this byte buffer."
      ripemd160_bytes(b)
   }
   @inline
   fn ripemd160_hex(bytes b) str {
      "Return RIPEMD-160 hex digest for this byte buffer."
      ripemd160_hex(b)
   }
}

fn hash_dict_crack(any target_hash, list wordlist, fnptr hash_fn) any {
   "Dictionary attack on hashes."
   mut i = 0
   while i < wordlist.len {
      def word = wordlist.get(i)
      if hash_fn(word) == target_hash { return word }
      i += 1
   }
   nil
}

fn hash_brute_crack(any target_hash, str charset, int max_len, fnptr hash_fn) any {
   "Brute-force attack on hashes."
   def cs_len = charset.len
   mut length = 1
   while length <= max_len {
      mut indices = []
      mut i = 0
      while i < length {
         indices = indices.append(0)
         i += 1
      }
      mut done = false
      while !done {
         mut candidate = ""
         mut j = 0
         while j < length {
            def idx = indices.get(j)
            candidate = str.str_add(candidate, str.utf8_slice(charset, idx, idx + 1, 1))
            j += 1
         }
         if hash_fn(candidate) == target_hash { return candidate }
         mut carry = 1
         mut k = length - 1
         while k >= 0 && carry > 0 {
            def new_idx = indices.get(k) + carry
            if new_idx >= cs_len {
               indices[k] = 0
               carry = 1
            } else {
               indices[k] = new_idx
               carry = 0
            }
            k = k - 1
         }
         if carry > 0 { done = true }
      }
      length += 1
   }
   nil
}

fn _selftest_repeat_a(int n) bytes {
   def out = bytes(n)
   mut i = 0
   while i < n {
      store8(out, 97, i)
      i += 1
   }
   out
}

#main {
   def msg = "abc"
   def sha_expected = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
   def md5_expected = "900150983cd24fb0d6963f7d28e17f72"
   def ripe_expected = "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc"
   def sha_direct = sha256(msg).hex
   def sha_bytes = sha256_bytes(msg).hex
   def md5_hex = md5_bytes(msg).hex
   def ripe_bytes = ripemd160_bytes(msg).hex
   def sha_method = sha256_hex(msg)
   def sha_list_method = sha256_hex([97, 98, 99])
   assert(sha_direct == sha_expected, "sha256(...).hex")
   assert(sha_bytes == sha_expected, "sha256_bytes(...).hex")
   assert(md5_hex == md5_expected, "md5_bytes(...).hex")
   assert(ripe_bytes == ripe_expected, "ripemd160_bytes(...).hex")
   assert(sha_method == sha256_hex(msg), "sha256_hex str")
   assert(sha_list_method == sha256_hex(msg), "sha256_hex list")
   def tag = sha256_hmac("key", msg).hex
   assert(tag == "9c196e32dc0175f86f4b1cb89289d6619de6bee699e4c378e68309ed97a1a6ab", "hash hmac direct")
   def fox_msg = "The quick brown fox jumps over the lazy dog"
   assert(md5_hmac("key", fox_msg) == "80070713463e7749b90c2dc24911e275", "hmac-md5 vector")
   def s = "123456789"
   assert(crc32(s, 0, 0) == 3421780262, "crc32")
   assert(adler32(s, 0, 0) == 152961502, "adler32")
   assert(xxh32(s, 0, 0, 0) == 2474356071, "xxh32")
   assert(md5(s, 0, 0) == "25f9e794323b453885f5181f1b624d0b", "md5")
   assert(sha1(s, 0, 0) == "f7c3bc1d808e04732adf679965ccc34ca7ae3441", "sha1")
   def empty = sha256_hex([])
   assert(empty == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "sha256 empty")
   assert(sha3_256("abc") == "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532", "sha3_256 abc")
   assert(blake2s("abc") == "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982", "blake2s abc")
   def s2 = sha512(s, 0, 0)
   def s2_expected = "d9e6762dd1c8eaf6d61b3c6192fc408d4d6d5f1176d0c29169bc24e71c3f274" +
   "ad27fcd5811b313d681f7e55ec02d73d499c95455b6b5bb503acf574fba8ffe85"
   assert(s2 == s2_expected, "sha512")
   def abc_list = [97, 98, 99]
   assert(abc_list.md5 == "900150983cd24fb0d6963f7d28e17f72", "list md5")
   assert(abc_list.sha1 == "a9993e364706816aba3e25717850c26c9cd0d89d", "list sha1")
   assert(abc_list.sha256_hex == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "list sha256")
   assert(abc_list.sha3_256 == "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532", "list sha3")
   assert(abc_list.blake2s == "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982", "list blake2s")
   assert(crc32(abc_list) == crc32("abc"), "list crc32")
   assert(adler32(abc_list) == adler32("abc"), "list adler32")
   assert(fnv1a(abc_list) == fnv1a("abc"), "list fnv1a")
   assert(xxh32(abc_list) == xxh32("abc"), "list xxh32")
   assert(native_available(), "native Ny hashes available without OpenSSL")
   assert(native_backend_name() == "ny", "native Ny hash backend")
   assert(native_last_error() == "", "no OpenSSL initialization needed")
   assert(md5("") == "d41d8cd98f00b204e9800998ecf8427e", "MD5 empty")
   assert(sha1("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709", "SHA1 empty")
   assert(sha256_hex("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "SHA256 empty")
   assert(sha512("") == "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e", "SHA512 empty")
   assert(sha3_256("") == "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a", "SHA3-256 empty")
   assert(sha3_512("") == "a69f73cca23a9ac5c8b567dc185a756e97c982164fe25859e0d1dcc1475c80a615b2123af1f5f94c11e3e9402c3ac558f500199d95b6d3e301758586281dcd26", "SHA3-512 empty")
   assert(blake2s("") == "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9", "BLAKE2s empty")
   assert(ripemd160_hex("") == "9c1185a5c5e9fc54612808977ee8f548b2258d31", "RIPEMD160 empty")
   def self_md5_abc = "900150983cd24fb0d6963f7d28e17f72"
   def self_sha256_abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
   def self_sha512_abc = "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"
   assert(md5("!abc!", 1, 3) == self_md5_abc, "MD5 slice")
   assert(md5_bytes([97,98,99]).hex == self_md5_abc, "MD5 list to bytes")
   assert(sha1("!abc!", 1, 3) == "a9993e364706816aba3e25717850c26c9cd0d89d", "SHA1 slice")
   assert(sha512("!abc!", 1, 3) == self_sha512_abc, "SHA512 slice")
   assert(sha256_bytes([97,98,99]).hex == self_sha256_abc, "SHA256 byte list")
   assert(sha3_256("abc") == "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532", "SHA3-256 abc")
   assert(sha3_512("abc") == "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4cf408d5a56592f8274eec53f0", "SHA3-512 abc")
   assert(blake2s("abc") == "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982", "BLAKE2s abc")
   assert(blake2s("abc", [107,101,121], 16) == "94fdf6f35b9999920dcdcaee361ad435", "BLAKE2s keyed 16 bytes")
   assert(ripemd160_bytes([97,98,99]).hex == "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc", "RIPEMD160 abc")
   def binary_msg = bytes(160)
   def binary_key = bytes(80)
   mut binary_i = 0
   while binary_i < 160 {
      store8(binary_msg, binary_i, binary_i)
      if binary_i < 80 { store8(binary_key, binary_i, binary_i) }
      binary_i += 1
   }
   assert(md5(binary_msg) == "d548e64706a1ef6f712c4691224ae0c2", "MD5 binary multiblock")
   assert(sha1(binary_msg) == "aca27247604a6960e513b1eea56146bb4e443c47", "SHA1 binary multiblock")
   def sha256_binary = "448ebbc9e1a31220a2f3830c18eef61b9bd070e5084b7fa2a359fe729184c719"
   assert(sha256_hex(binary_msg) == sha256_binary, "SHA256 binary multiblock")
   assert(sha512(binary_msg) == "e09cbbfd3ddbb24755cbe8e51c8bff1bff36e571ee72e6c99dda6d507afe3c562d437e8612b50859ad5cd608424dbe625e0162e6cb7b838f20e7b2f93f40ed91", "SHA512 binary multiblock")
   assert(sha3_256(binary_msg) == "3bdee46e603bc40a719e84a9913468d790ee33157195217c1a723596a9708a9b", "SHA3-256 binary multiblock")
   assert(sha3_512(binary_msg) == "f03a59a37e516f64a6f7fe28b9670d039e6376085735777876ea55e97bf2102f61438d66242ce0c84c1f39aed71de9aa9416cb373f4c102bac11db994c708696", "SHA3-512 binary multiblock")
   assert(blake2s(binary_msg) == "a244f927f3b40b8f6c391570c765418f2f6e708eac9006c51a7feff4af3b2b9e", "BLAKE2s binary multiblock")
   assert(ripemd160_hex(binary_msg) == "c6c4d18d68aee3f16b3950a26e77195a1f590aef", "RIPEMD160 binary multiblock")
   def output = bytes(32)
   assert(sha256_into(binary_msg, output), "SHA256 reusable output")
   assert(output.hex == sha256_binary, "SHA256 reusable output bytes")
   assert(!sha256_into(binary_msg, bytes(31)), "SHA256 rejects short output")
   def raw_digest = malloc(3)
   store8(raw_digest, 97, 0)
   store8(raw_digest, 98, 1)
   store8(raw_digest, 99, 2)
   assert(digest_mem(1, raw_digest, 3).hex == self_md5_abc, "MD5 raw memory")
   assert(digest_mem(5, raw_digest, 3).hex == self_sha256_abc, "SHA256 raw memory")
   assert(digest_mem(6, raw_digest, 3).hex == self_sha512_abc, "SHA512 raw memory")
   free(raw_digest)
   assert(md5_hmac(binary_key, "abc") == "fdc577a1ab671a4ad0f7e793140cd50e", "HMAC-MD5 long binary key")
   def hmac_sha256 = "cbd94e852d73d88f1d08335aaa2881626a1904154c74bb53a8289c7a7b2fed06"
   assert(sha256_hmac(binary_key, "abc").hex == hmac_sha256, "HMAC-SHA256 long binary key")
   assert(sha256_hmac_bytes(binary_key, "abc").hex == hmac_sha256, "HMAC-SHA256 bytes")
   assert(pbkdf2_sha256("password", "salt", 1).hex == "120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b", "PBKDF2 one iteration")
   assert(pbkdf2_sha256("password", "salt", 100).hex == "07e6997180cf7f12904f04100d405d34888fdf62af6d506a0ecc23b196fe99d8", "PBKDF2 100 iterations")
   assert(sha3_256(bytes(135)) == "7d080d7ba978a75c8a7d1f9be566c859084509c9c2b4928435c225d5777d98e3", "sha3_256 zero buffer 135 bytes")
   assert(sha3_256(bytes(136)) == "e772c9cf9eb9c991cdfcf125001b454fdbc0a95f188d1b4c844aa032ad6e075e", "sha3_256 zero buffer 136 bytes")
   assert(sha3_256(bytes(137)) == "9ed57188470a83b758cd71c00c6cc3beb984b36a6c35864b4e53017b24cf5699", "sha3_256 zero buffer 137 bytes")
   assert(sha3_512(bytes(71)) == "cd87417194c917561a59c7f2eb4b95145971e32e8e4ef3b23b0f190bfd29e3692cc7975275750a27df95d5c6a99b7a341e1b8a38a750a51aca5b77bae41fbbfc", "sha3_512 zero buffer 71 bytes")
   assert(sha3_512(bytes(72)) == "f8d76fdd8a082a67eaab47b5518ac486cb9a90dcb9f3c9efcfd86d5c8b3f1831601d3c8435f84b9e56da91283d5b98040e6e7b2c8dd9aa5bd4ebdf1823a7cf29", "sha3_512 zero buffer 72 bytes")
   assert(sha3_512(bytes(73)) == "4ed8ba5741d94caef309c190bc13d18eb0f16942ebea76dcf0c6db1a35311fc04611313ea7d0ff2228a131cd68a84b3872c93d75700601107b6addeaffaa7a90", "sha3_512 zero buffer 73 bytes")
   assert(blake2s(bytes(63)) == "d962856f3fcfaac80a84722012c38da68cce6b924a397d5a3db009babefdee61", "blake2s zero buffer 63 bytes")
   assert(blake2s(bytes(64)) == "ae09db7cd54f42b490ef09b6bc541af688e4959bb8c53f359a6f56e38ab454a3", "blake2s zero buffer 64 bytes")
   assert(blake2s(bytes(65)) == "857328bf990b00922782d3e81c6054c25d3375d386c7424abe3e01d79041046c", "blake2s zero buffer 65 bytes")
   assert(ripemd160_hex(bytes(63)) == "898ce0102e6090a253edde87bd6e025b7a6dad70", "ripemd160_hex zero buffer 63 bytes")
   assert(ripemd160_hex(bytes(64)) == "9b8ccc2f374ae313a914763cc9cdfb47bfe1c229", "ripemd160_hex zero buffer 64 bytes")
   assert(ripemd160_hex(bytes(65)) == "ab3c66cd0a3f12b4f4faeb548a55160794fad706", "ripemd160_hex zero buffer 65 bytes")
   assert(sha256_hex(str.repeat("a", 55)) == "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318", "SHA256 55-byte boundary")
   assert(sha256_hex(str.repeat("a", 56)) == "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a", "SHA256 56-byte boundary")
   assert(sha256_hex(str.repeat("a", 64)) == "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb", "SHA256 block boundary")
   assert(sha256_hex(str.repeat("a", 65)) == "635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0ae0", "SHA256 multiblock")
   assert(sha256_into(_selftest_repeat_a(55), output) && output.hex == "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318", "SHA256 output 55-byte boundary")
   assert(sha256_into(_selftest_repeat_a(56), output) && output.hex == "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a", "SHA256 output 56-byte boundary")
   assert(sha256_into(_selftest_repeat_a(64), output) && output.hex == "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb", "SHA256 output block boundary")
   assert(sha256_into(_selftest_repeat_a(65), output) && output.hex == "635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0ae0", "SHA256 output multiblock")
   assert(sha256_hmac("key", "The quick brown fox jumps over the lazy dog").hex == "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8", "HMAC-SHA256 short input")
   assert(sha256_hmac_bytes("key", "The quick brown fox jumps over the lazy dog").hex == "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8", "HMAC-SHA256 byte result")
   assert(sha256_hmac("", "").hex == "b613679a0814d9ec772f95d778c35fc5ff1697c493715653c6c712144292c5ad", "HMAC-SHA256 empty")
   assert(sha256_hmac([107,101,121], [84,104,101]).hex == "c42933273b78944b2aab3e7bafa21d5da976d162d69904ded282c6c540f26b2e", "HMAC-SHA256 integer lists")
   mut hmac_long_key = bytes(131)
   mut hmac_i = 0
   while hmac_i < 131 {
      store8(hmac_long_key, 170, hmac_i)
      hmac_i += 1
   }
   assert(sha256_hmac(hmac_long_key, "Test Using Larger Than Block-Size Key - Hash Key First").hex == "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54", "HMAC-SHA256 long key")
   assert(pbkdf2_sha256("password".to_bytes, "salt".to_bytes, 2).hex == "ae4d0c95af6b46d32d0adff928f06dd02a303f8ef3c251dfd6e2d85a95474c43", "PBKDF2-SHA256 two iterations")
   assert(blake2s("", [107,101,121], 32) == "a65f92611fdc3722a305edf1ed575947aa86209290344f817e45c3a4edfddad9", "BLAKE2s keyed empty")
   assert(blake2s("", nil, 0) == "", "BLAKE2s rejects invalid digest length")
   print("✓ core.math.hash.mod self-test passed")
}
