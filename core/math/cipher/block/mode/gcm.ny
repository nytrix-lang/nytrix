;; Keywords: block-cipher mode gcm math crypto
;; Block-mode routines for GCM encryption, authentication, nonce-reuse recovery, and tag forgery.
;; Reference:
;; - https://nvlpubs.nist.gov/nistpubs/Legacy/SP/nistspecialpublication800-38d.pdf
;; - https://eprint.iacr.org/2012/453.pdf (Joux nonce reuse)
;; References:
;; - core.math.cipher.block.mode
module core.math.cipher.block.mode.gcm(gcm_nonce_reuse_decrypt, gcm_recover_keystream,
   ghash, gcm_forge_tag, recover_e0, forge_tag_from_known,
   gcm_recover_ectr0_from_sample, gcm_forge_tag_from_known_message,
   gcm_recover_auth_key_one_block, gf128_mult, gf128_inv, gf128_sqrt,
   gcm_ghash, gcm_auth_ghash, gcm_encrypt, gcm_decrypt, gcm_verify_tag,
   v_gf128_mul_ct, v_aes_gcm_encrypt, v_aes_gcm_decrypt
)

use core
use core.math.nt
use core.math.bin
use core.math.cipher.symmetric.aes
use core.math.cipher.symmetric.aes (v_ct_eq_bytes, v_zeroize, v_aes_key_schedule, v_aes_encrypt_block_rk)

;; On Linux, offload whole-record AES-GCM to the system libcrypto. The TLS
;; record path otherwise performs AES rounds and GHASH in Nytrix for every
;; 16-byte block, which is too slow for megabyte-sized HTTP responses.
;; Typed extern declarations matter here: an untyped FFI NULL output pointer
;; for the AAD update can be misrepresented and crash the native process.
#linux {
   #link "crypto"
   extern "crypto" {
      fn _gcm_ossl_new() ptr as "EVP_CIPHER_CTX_new"
      fn _gcm_ossl_free(ptr ctx) as "EVP_CIPHER_CTX_free"
      fn _gcm_ossl_aes128() ptr as "EVP_aes_128_gcm"
      fn _gcm_ossl_aes192() ptr as "EVP_aes_192_gcm"
      fn _gcm_ossl_aes256() ptr as "EVP_aes_256_gcm"
      fn _gcm_ossl_enc_init(ptr ctx, ptr cipher, ptr impl, ptr key, ptr iv) i32 as "EVP_EncryptInit_ex"
      fn _gcm_ossl_enc_update(ptr ctx, ptr out, ptr n, ptr src, i32 len) i32 as "EVP_EncryptUpdate"
      fn _gcm_ossl_enc_final(ptr ctx, ptr out, ptr n) i32 as "EVP_EncryptFinal_ex"
      fn _gcm_ossl_dec_init(ptr ctx, ptr cipher, ptr impl, ptr key, ptr iv) i32 as "EVP_DecryptInit_ex"
      fn _gcm_ossl_dec_update(ptr ctx, ptr out, ptr n, ptr src, i32 len) i32 as "EVP_DecryptUpdate"
      fn _gcm_ossl_dec_final(ptr ctx, ptr out, ptr n) i32 as "EVP_DecryptFinal_ex"
      fn _gcm_ossl_ctrl(ptr ctx, i32 command, i32 arg, ptr value) i32 as "EVP_CIPHER_CTX_ctrl"
   }
} #endif

fn _gcm_copy_to_raw(ptr dest, list src) any {
   mut int i=0
   while i<src.len {
      store8(dest,int(src[i])&255,i)
      i+=1
   }
}

fn _gcm_copy_from_raw(ptr src, int n) list<int> {
   mut list<int> result=list(n)
   mut int i=0
   while i<n {
      result=result.append(load8(src,i)&255)
      i+=1
   }
   result
}

fn _gcm_native_record(bool encrypt, list key, list nonce, list ad, list data, list tag=[]) any {
   if nonce.len!=12 || (key.len!=16 && key.len!=24 && key.len!=32) ||
   (!encrypt && tag.len!=16) || data.len>2147483647 || ad.len>2147483647 { return nil }
   #linux {
      def ptr cipher=key.len==16 ? _gcm_ossl_aes128() : (key.len==24 ? _gcm_ossl_aes192() : _gcm_ossl_aes256())
      if !cipher { return nil }
      def ptr ctx=_gcm_ossl_new()
      if !ctx { return nil }
      ;; Keep all C input and output buffers separate. No unverified data is
      ;; exposed until EVP_DecryptFinal_ex has authenticated the complete tag.
      def int aadoff=key.len+12
      def int dataoff=aadoff+ad.len
      def int outoff=dataoff+data.len
      def int tagoff=outoff+data.len+16
      def int lenoff=tagoff+16
      def int size=lenoff+16
      def ptr raw=malloc(size)
      if !raw {
         _gcm_ossl_free(ctx)
         return nil
      }
      memset(raw,0,size)
      _gcm_copy_to_raw(raw,key)
      _gcm_copy_to_raw(raw+key.len,nonce)
      _gcm_copy_to_raw(raw+aadoff,ad)
      _gcm_copy_to_raw(raw+dataoff,data)
      if !encrypt { _gcm_copy_to_raw(raw+tagoff,tag) }
      mut bool ok=true
      if encrypt {
         ok=_gcm_ossl_enc_init(ctx,cipher,0,raw,raw+key.len)==1
         if ok && ad.len>0 { ok=_gcm_ossl_enc_update(ctx,0,raw+lenoff,raw+aadoff,ad.len)==1 }
         if ok && data.len>0 {
            ok=_gcm_ossl_enc_update(ctx,raw+outoff,raw+lenoff,raw+dataoff,data.len)==1 &&
            load32(raw+lenoff,0)==data.len
         }
         if ok { ok=_gcm_ossl_enc_final(ctx,raw+outoff+data.len,raw+lenoff)==1 }
         if ok { ok=_gcm_ossl_ctrl(ctx,0x10,16,raw+tagoff)==1 }
      } else {
         ok=_gcm_ossl_dec_init(ctx,cipher,0,raw,raw+key.len)==1
         if ok && ad.len>0 { ok=_gcm_ossl_dec_update(ctx,0,raw+lenoff,raw+aadoff,ad.len)==1 }
         if ok && data.len>0 {
            ok=_gcm_ossl_dec_update(ctx,raw+outoff,raw+lenoff,raw+dataoff,data.len)==1 &&
            load32(raw+lenoff,0)==data.len
         }
         if ok { ok=_gcm_ossl_ctrl(ctx,0x11,16,raw+tagoff)==1 }
         if ok { ok=_gcm_ossl_dec_final(ctx,raw+outoff+data.len,raw+lenoff)==1 }
      }
      mut any result=nil
      if ok {
         def output=_gcm_copy_from_raw(raw+outoff,data.len)
         result=encrypt ? [output,_gcm_copy_from_raw(raw+tagoff,16)] : output
      }
      memset(raw,0,size)
      free(raw)
      _gcm_ossl_free(ctx)
      return result
   } #else {
      return nil
   } #endif
}

fn _gf128_one() list { [128,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

fn _gf128_zero() list { [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0] }

fn _gcm_be32_at(list data, int off) int {
   ((int(data[off]) & 255) << 24) |
   ((int(data[off + 1]) & 255) << 16) |
   ((int(data[off + 2]) & 255) << 8) |
   (int(data[off + 3]) & 255)
}

@inline
fn _gcm_be32_at_padded(list data, int off) int {
   def n = len(data)
   ((off < n ? int(data[off]) & 255 : 0) << 24) |
   ((off + 1 < n ? int(data[off + 1]) & 255 : 0) << 16) |
   ((off + 2 < n ? int(data[off + 2]) & 255 : 0) << 8) |
   (off + 3 < n ? int(data[off + 3]) & 255 : 0)
}

fn _gf128_words(list x) list {
   [_gcm_be32_at(x, 0), _gcm_be32_at(x, 4), _gcm_be32_at(x, 8), _gcm_be32_at(x, 12)]
}

@inline
fn _gf128_word_at(list words, int i) int { int(words[i]) & 0xffffffff }

fn _gf128_words_to_bytes(int w0, int w1, int w2, int w3) list {
   [
      (w0 >> 24) & 255, (w0 >> 16) & 255, (w0 >> 8) & 255, w0 & 255,
      (w1 >> 24) & 255, (w1 >> 16) & 255, (w1 >> 8) & 255, w1 & 255,
      (w2 >> 24) & 255, (w2 >> 16) & 255, (w2 >> 8) & 255, w2 & 255,
      (w3 >> 24) & 255, (w3 >> 16) & 255, (w3 >> 8) & 255, w3 & 255
   ]
}

fn _gf128_word_bit(int x0, int x1, int x2, int x3, int i) int {
   if i < 32 { return (x0 >> (31 - i)) & 1 }
   if i < 64 { return (x1 >> (63 - i)) & 1 }
   if i < 96 { return (x2 >> (95 - i)) & 1 }
   (x3 >> (127 - i)) & 1
}

fn _gf128_mult_words(int x0, int x1, int x2, int x3, int y0, int y1, int y2, int y3) list {
   mut z0, z1, z2, z3 = 0, 0, 0, 0
   mut v0, v1, v2, v3 = y0, y1, y2, y3
   mut i = 0
   while i < 128 {
      def bit = _gf128_word_bit(x0, x1, x2, x3, i)
      ;; Mask-select instead of branching on the GHASH input bit.
      def int bit_mask = -bit
      def _tv174_0 = (z0 ^ (v0 & bit_mask)) & 0xffffffff
      def _tv174_1 = (z1 ^ (v1 & bit_mask)) & 0xffffffff
      z0 = _tv174_0
      z1 = _tv174_1
      def _tv175_0 = (z2 ^ (v2 & bit_mask)) & 0xffffffff
      def _tv175_1 = (z3 ^ (v3 & bit_mask)) & 0xffffffff
      z2 = _tv175_0
      z3 = _tv175_1
      def reduce = v3 & 1
      def _tv177_0 = ((v3 >> 1) | ((v2 & 1) << 31)) & 0xffffffff
      def _tv177_1 = ((v2 >> 1) | ((v1 & 1) << 31)) & 0xffffffff
      v3 = _tv177_0
      v2 = _tv177_1
      def _tv178_0 = ((v1 >> 1) | ((v0 & 1) << 31)) & 0xffffffff
      def _tv178_1 = (v0 >> 1) & 0x7fffffff
      v1 = _tv178_0
      v0 = _tv178_1
      ;; The reduction bit is derived from the authentication subkey; keep
      ;; this selection branchless as well.
      v0 = (v0 ^ (0xe1000000 & -reduce)) & 0xffffffff
      i += 1
   }
   [z0, z1, z2, z3]
}

fn gf128_mult(list x, list y) list {
   "Multiply two 128-bit values in GF(2^128) with GCM reduction polynomial.
   x, y: 16-byte lists(big-endian). Returns the 16-byte product."
   def xw, yw = _gf128_words(x), _gf128_words(y)
   def zw = _gf128_mult_words(
      _gf128_word_at(xw, 0), _gf128_word_at(xw, 1), _gf128_word_at(xw, 2), _gf128_word_at(xw, 3),
      _gf128_word_at(yw, 0), _gf128_word_at(yw, 1), _gf128_word_at(yw, 2), _gf128_word_at(yw, 3)
   )
   _gf128_words_to_bytes(_gf128_word_at(zw, 0), _gf128_word_at(zw, 1), _gf128_word_at(zw, 2), _gf128_word_at(zw, 3))
}

fn _gf128_xor(list a, list b) list {
   mut out = []
   mut i = 0
   while i < 16 {
      out = out.append(a.get(i) ^ b.get(i))
      i += 1
   }
   out
}

fn _gf128_is_zero(list a) bool {
   mut i = 0
   while i < 16 {
      if a.get(i) != 0 { return false }
      i += 1
   }
   true
}

fn gf128_inv(list x) any {
   "Multiplicative inverse in GF(2^128), or nil for zero."
   if _gf128_is_zero(x) { return nil }
   mut result = _gf128_one()
   mut i = 127
   while i >= 0 {
      result = gf128_mult(result, result)
      if i > 0 { result = gf128_mult(result, x) }
      i -= 1
   }
   result
}

fn gf128_sqrt(list x) list {
   "Square root in GF(2^128): x^(2^127)."
   mut y, i = clone(x), 0
   while i < 127 {
      y = gf128_mult(y, y)
      i += 1
   }
   y
}

fn ghash(list h, list blocks) list {
   "Compute GHASH(H, blocks) for GCM authentication.
   h: 16-byte authentication key H = E_K(0^128).
   blocks: list of 16-byte data blocks(padded to 16 bytes each).
   Returns 16-byte GHASH output."
   def hw = _gf128_words(h)
   def h0, h1 = _gf128_word_at(hw, 0), _gf128_word_at(hw, 1)
   def h2, h3 = _gf128_word_at(hw, 2), _gf128_word_at(hw, 3)
   mut y0, y1, y2, y3 = 0, 0, 0, 0
   mut j = 0
   while j < blocks.len {
      def block = blocks[j]
      def _tv252_0 = (y0 ^ _gcm_be32_at_padded(block, 0)) & 0xffffffff
      def _tv252_1 = (y1 ^ _gcm_be32_at_padded(block, 4)) & 0xffffffff
      y0 = _tv252_0
      y1 = _tv252_1
      def _tv253_0 = (y2 ^ _gcm_be32_at_padded(block, 8)) & 0xffffffff
      def _tv253_1 = (y3 ^ _gcm_be32_at_padded(block, 12)) & 0xffffffff
      y2 = _tv253_0
      y3 = _tv253_1
      def zw = _gf128_mult_words(y0, y1, y2, y3, h0, h1, h2, h3)
      def _tv255_0 = _gf128_word_at(zw, 0)
      def _tv255_1 = _gf128_word_at(zw, 1)
      y0 = _tv255_0
      y1 = _tv255_1
      def _tv256_0 = _gf128_word_at(zw, 2)
      def _tv256_1 = _gf128_word_at(zw, 3)
      y2 = _tv256_0
      y3 = _tv256_1
      j += 1
   }
   _gf128_words_to_bytes(y0, y1, y2, y3)
}

fn gcm_ghash(list h, list data) list {
   "Compute GHASH over already-padded 16-byte blocks with subkey h."
   def hw = _gf128_words(h)
   def h0, h1 = _gf128_word_at(hw, 0), _gf128_word_at(hw, 1)
   def h2, h3 = _gf128_word_at(hw, 2), _gf128_word_at(hw, 3)
   mut y0, y1, y2, y3 = 0, 0, 0, 0
   mut p = 0
   while p < data.len {
      def _tv270_0 = (y0 ^ _gcm_be32_at_padded(data, p)) & 0xffffffff
      def _tv270_1 = (y1 ^ _gcm_be32_at_padded(data, p + 4)) & 0xffffffff
      y0 = _tv270_0
      y1 = _tv270_1
      def _tv271_0 = (y2 ^ _gcm_be32_at_padded(data, p + 8)) & 0xffffffff
      def _tv271_1 = (y3 ^ _gcm_be32_at_padded(data, p + 12)) & 0xffffffff
      y2 = _tv271_0
      y3 = _tv271_1
      def zw = _gf128_mult_words(y0, y1, y2, y3, h0, h1, h2, h3)
      def _tv273_0 = _gf128_word_at(zw, 0)
      def _tv273_1 = _gf128_word_at(zw, 1)
      y0 = _tv273_0
      y1 = _tv273_1
      def _tv274_0 = _gf128_word_at(zw, 2)
      def _tv274_1 = _gf128_word_at(zw, 3)
      y2 = _tv274_0
      y3 = _tv274_1
      p += 16
   }
   _gf128_words_to_bytes(y0, y1, y2, y3)
}

fn _gcm_ghash_update_data(int y0, int y1, int y2, int y3, int h0, int h1, int h2, int h3, list data) list {
   mut a0, a1, a2, a3 = y0, y1, y2, y3
   mut p = 0
   while p < data.len {
      def _tv284_0 = (a0 ^ _gcm_be32_at_padded(data, p)) & 0xffffffff
      def _tv284_1 = (a1 ^ _gcm_be32_at_padded(data, p + 4)) & 0xffffffff
      a0 = _tv284_0
      a1 = _tv284_1
      def _tv285_0 = (a2 ^ _gcm_be32_at_padded(data, p + 8)) & 0xffffffff
      def _tv285_1 = (a3 ^ _gcm_be32_at_padded(data, p + 12)) & 0xffffffff
      a2 = _tv285_0
      a3 = _tv285_1
      def zw = _gf128_mult_words(a0, a1, a2, a3, h0, h1, h2, h3)
      def _tv287_0 = _gf128_word_at(zw, 0)
      def _tv287_1 = _gf128_word_at(zw, 1)
      a0 = _tv287_0
      a1 = _tv287_1
      def _tv288_0 = _gf128_word_at(zw, 2)
      def _tv288_1 = _gf128_word_at(zw, 3)
      a2 = _tv288_0
      a3 = _tv288_1
      p += 16
   }
   [a0, a1, a2, a3]
}

fn _gcm_u64_be_bits(any n) list {
   def bits = n * 8
   [
      (bits >> 56) & 255, (bits >> 48) & 255, (bits >> 40) & 255, (bits >> 32) & 255,
      (bits >> 24) & 255, (bits >> 16) & 255, (bits >> 8) & 255, bits & 255
   ]
}

fn _gcm_pad16(list data) list {
   mut out = clone(data)
   while out.len % 16 != 0 { out = out.append(0) }
   out
}

fn _gcm_xor(list a, list b, any n=nil) list {
   def lim = n == nil ? (a.len < b.len ? a.len : b.len) : n
   mut out = []
   mut i = 0
   while i < lim {
      out = out.append(a[i] ^ b[i])
      i += 1
   }
   out
}

fn _gcm_join(list a, list b) list {
   mut out = clone(a)
   mut i = 0
   while i < b.len {
      out = out.append(b[i])
      i += 1
   }
   out
}

fn _gcm_inc32(list block) list {
   def int ctr = (((int(block[12]) << 24) | (int(block[13]) << 16) |
         (int(block[14]) << 8) | int(block[15])) + 1) & 0xffffffff
   [
      int(block[0]), int(block[1]), int(block[2]), int(block[3]),
      int(block[4]), int(block[5]), int(block[6]), int(block[7]),
      int(block[8]), int(block[9]), int(block[10]), int(block[11]),
      (ctr >> 24) & 255, (ctr >> 16) & 255, (ctr >> 8) & 255, ctr & 255
   ]
}

fn _gcm_j0(list h, list nonce) list {
   if nonce.len == 12 { return _gcm_join(nonce, [0, 0, 0, 1]) }
   def len_block = _gcm_join([0,0,0,0,0,0,0,0], _gcm_u64_be_bits(nonce.len))
   gcm_ghash(h, _gcm_join(_gcm_pad16(nonce), len_block))
}

fn _gcm_ctr_crypt(any ctx, list j0, list data) list {
   mut ctr = _gcm_inc32(j0)
   ;; Pre-size the output once. Repeated `_gcm_join(out, block)` copied the
   ;; entire accumulated ciphertext for every 16-byte block (quadratic work).
   mut list<int> out = list(data.len)
   __list_set_len(out, data.len)
   mut p = 0
   while p < data.len {
      def stream = aes_encrypt_block(ctx, ctr)
      mut i = 0
      while i < 16 && p + i < data.len {
         __store_item_fast(out, p + i, int(data[p + i]) ^ int(stream[i]))
         i += 1
      }
      p += 16
      if p < data.len { ctr = _gcm_inc32(ctr) }
   }
   out
}

fn gcm_auth_ghash(list h, list ad, list ciphertext) list {
   "Compute the GCM authentication GHASH over associated data and ciphertext."
   def hw = _gf128_words(h)
   def h0, h1 = _gf128_word_at(hw, 0), _gf128_word_at(hw, 1)
   def h2, h3 = _gf128_word_at(hw, 2), _gf128_word_at(hw, 3)
   def aw = _gcm_ghash_update_data(0, 0, 0, 0, h0, h1, h2, h3, ad)
   def cw = _gcm_ghash_update_data(_gf128_word_at(aw, 0), _gf128_word_at(aw, 1), _gf128_word_at(aw, 2), _gf128_word_at(aw, 3), h0, h1, h2, h3, ciphertext)
   def ad_bits = ad.len * 8
   def ct_bits = ciphertext.len * 8
   def y0 = (_gf128_word_at(cw, 0) ^ ((ad_bits >> 32) & 0xffffffff)) & 0xffffffff
   def y1 = (_gf128_word_at(cw, 1) ^ (ad_bits & 0xffffffff)) & 0xffffffff
   def y2 = (_gf128_word_at(cw, 2) ^ ((ct_bits >> 32) & 0xffffffff)) & 0xffffffff
   def y3 = (_gf128_word_at(cw, 3) ^ (ct_bits & 0xffffffff)) & 0xffffffff
   def zw = _gf128_mult_words(y0, y1, y2, y3, h0, h1, h2, h3)
   _gf128_words_to_bytes(_gf128_word_at(zw, 0), _gf128_word_at(zw, 1), _gf128_word_at(zw, 2), _gf128_word_at(zw, 3))
}

fn gcm_encrypt(list key, list nonce, list ad, list plaintext) list {
   "Authenticated Encryption using AES-GCM. Returns [ciphertext, tag]."
   #linux {
      if nonce.len==12 && (key.len==16 || key.len==24 || key.len==32) &&
      to_str(__env_get("NY_GCM_DISABLE_ACCEL"))!="1" {
         def native=_gcm_native_record(true,key,nonce,ad,plaintext)
         if is_list(native) && native.len==2 { return native }
         ;; The accelerator is unavailable for this input; fall through to the
         ;; in-language implementation instead of returning an invalid result.
      }
   } #endif
   ;; Never route secret-key record work through aes_init: its compact AES
   ;; implementation indexes the S-box with secret state. EVP handles Linux
   ;; records when available; the constant-time bitsliced implementation
   ;; covers disabled acceleration and other targets.
   def secure=v_aes_gcm_encrypt(key,nonce,ad,plaintext)
   if !secure.get("ok",false) { return [] }
   [secure.get("ct",[]),secure.get("tag",[])]
}

fn gcm_verify_tag(list a, list b) bool {
   "Constant-shape comparison of two complete 128-bit GCM tags."
   if a.len != 16 || b.len != 16 { return false }
   mut diff = 0
   mut i = 0
   while i < a.len {
      diff = diff | (int(a[i]) ^ int(b[i]))
      i += 1
   }
   diff == 0
}

fn gcm_decrypt(list key, list nonce, list ad, list ciphertext, list tag) any {
   "Authenticated AES-GCM decryption. Returns plaintext, or nil when tag verification fails."
   if tag.len != 16 { return nil }
   #linux {
      if nonce.len==12 && (key.len==16 || key.len==24 || key.len==32) &&
      to_str(__env_get("NY_GCM_DISABLE_ACCEL"))!="1" {
         return _gcm_native_record(false,key,nonce,ad,ciphertext,tag)
      }
   } #endif
   ;; Match the encryption fallback: authenticate and decrypt through the
   ;; constant-time bitsliced implementation when the EVP path is not active.
   def secure=v_aes_gcm_decrypt(key,nonce,ad,ciphertext,tag)
   if !secure.get("ok",false) { return nil }
   secure.get("pt",[])
}

fn gcm_recover_keystream(list ct, list known_pt) list {
   "Recover GCM keystream bytes from ciphertext and known plaintext.
   ct: ciphertext bytes. known_pt: known plaintext bytes(any prefix).
   Returns keystream bytes."
   def n = known_pt.len
   mut ks = []
   mut i = 0
   while i < n {
      ks = ks.append(ct.get(i) ^ known_pt.get(i))
      i += 1
   }
   ks
}

fn gcm_nonce_reuse_decrypt(list ct1, list tag1, list ct2, list tag2) list {
   "Exploit GCM nonce reuse: two messages encrypted with same(K, IV).
   XOR of ciphertexts = XOR of plaintexts. Keystream can be recovered
   if any plaintext is known.
   Returns [xor_pt, ks_xor] where xor_pt = pt1 XOR pt2 at overlapping bytes,
   and ks_xor = ct1 XOR ct2."
   def n1, n2 = ct1.len, ct2.len
   def n = n1 < n2 ? n1 : n2
   mut ks_xor = []
   mut i = 0
   while i < n {
      ks_xor = ks_xor.append(ct1.get(i) ^ ct2.get(i))
      i += 1
   }
   [ks_xor, ks_xor]
}

fn gcm_forge_tag(list h, list assoc_data, list ct, list ectr0) list {
   "Forge a GCM authentication tag given knowledge of the authentication key H
   and the keystream block E(K, ctr0).
   h: 16-byte H value. assoc_data: associated data bytes(padded to 16).
   ct: ciphertext bytes. ectr0: E(K, ctr0) as 16 bytes.
   Returns the forged 16-byte tag."
   def g = gcm_auth_ghash(h, assoc_data, ct)
   mut tag = []
   mut i = 0
   while i < 16 {
      tag = tag.append(g.get(i) ^ ectr0.get(i))
      i += 1
   }
   tag
}

fn gcm_recover_ectr0_from_sample(any h, list assoc_data, list ct, any tag) any {
   "Recover E(K,J0) from one valid GCM tuple under a known H.
   ectr0 = tag XOR GHASH(H, A, C)."
   if !is_list(h) || h.len != 16 { return nil }
   if !is_list(tag) || tag.len != 16 { return nil }
   def forged = gcm_forge_tag(h, assoc_data, ct, _gf128_zero())
   if !is_list(forged) || forged.len != 16 { return nil }
   mut out = []
   mut i = 0
   while i < 16 {
      out = out.append(tag.get(i) ^ forged.get(i))
      i += 1
   }
   out
}

fn gcm_forge_tag_from_known_message(list h, list known_assoc_data, list known_ct, list known_tag, list target_assoc_data, list target_ct) any {
   "Forge a tag for target(A,C) using nonce reuse and known H from one valid tuple.
   Derives E(K,J0) from the known tuple and reuses it on the target."
   def ectr0 = gcm_recover_ectr0_from_sample(h, known_assoc_data, known_ct, known_tag)
   if ectr0 == nil { return nil }
   gcm_forge_tag(h, target_assoc_data, target_ct, ectr0)
}

fn recover_e0(list h, list assoc_data, list ct, list tag) any {
   "Short export wrapper for recovering E(K,J0)."
   gcm_recover_ectr0_from_sample(h, assoc_data, ct, tag)
}

fn forge_tag_from_known(list h, list known_assoc_data, list known_ct, list known_tag, list target_assoc_data, list target_ct) any {
   "Short export wrapper for forging a tag from one known tuple."
   gcm_forge_tag_from_known_message(h, known_assoc_data, known_ct, known_tag, target_assoc_data, target_ct)
}

fn gcm_recover_auth_key_one_block(list a1, list c1, list t1, list a2, list c2, list t2) any {
   "Recover the GCM authentication subkey H for the common Joux nonce-reuse case:
   no AAD, one equal-length ciphertext block, same nonce/key. Returns H or nil.
   For one-block messages with equal lengths, tag1^tag2 = (c1^c2) * H^2."
   if a1.len != 0 || a2.len != 0 { return nil }
   if c1.len != 16 || c2.len != 16 || t1.len != 16 || t2.len != 16 { return nil }
   def dc = _gf128_xor(c1, c2)
   if _gf128_is_zero(dc) { return nil }
   def dt = _gf128_xor(t1, t2)
   def inv_dc = gf128_inv(dc)
   if inv_dc == nil { return nil }
   gf128_sqrt(gf128_mult(dt, inv_dc))
}

fn _be32_at(list<int> data, int off) int {
   mut v = 0
   mut j = 0
   while j < 4 {
      def idx = off + j
      def byte = idx < data.len ? (int(data[idx]) & 255) : 0
      v = ((v << 8) | byte) & 0xffffffff
      j += 1
   }
   v
}

@verified
@constant_time
fn _gf128_mul_limbs_ct(int x0_in, int x1_in, int x2_in, int x3_in, int y0_in, int y1_in, int y2_in, int y3_in) list<int> {
   mut x0 = x0_in & 0xffffffff
   mut x1 = x1_in & 0xffffffff
   mut x2 = x2_in & 0xffffffff
   mut x3 = x3_in & 0xffffffff
   mut v0 = y0_in & 0xffffffff
   mut v1 = y1_in & 0xffffffff
   mut v2 = y2_in & 0xffffffff
   mut v3 = y3_in & 0xffffffff
   mut z0 = 0
   mut z1 = 0
   mut z2 = 0
   mut z3 = 0
   mut w = 0
   while w < 4 {
      def m0 = w == 0 ? (-1) : 0
      def m1 = w == 1 ? (-1) : 0
      def m2 = w == 2 ? (-1) : 0
      def m3 = w == 3 ? (-1) : 0
      def xw = (x0 & m0) | (x1 & m1) | (x2 & m2) | (x3 & m3)
      mut b = 31
      while b >= 0 {
         def bit = (xw >> b) & 1
         def bmask = (0 - bit) & 0xffffffff
         z0 = z0 ^ (v0 & bmask)
         z1 = z1 ^ (v1 & bmask)
         z2 = z2 ^ (v2 & bmask)
         z3 = z3 ^ (v3 & bmask)
         def lsb = v3 & 1
         def rmask = (0 - lsb) & 0xffffffff
         v3 = ((v3 >> 1) | ((v2 & 1) << 31)) & 0xffffffff
         v2 = ((v2 >> 1) | ((v1 & 1) << 31)) & 0xffffffff
         v1 = ((v1 >> 1) | ((v0 & 1) << 31)) & 0xffffffff
         v0 = ((v0 >> 1) ^ (0xe1000000 & rmask)) & 0xffffffff
         b -= 1
      }
      w += 1
   }
   [z0, z1, z2, z3]
}

fn v_gf128_mul_ct(list<int> x, list<int> y) list<int> {
   if x.len != 16 || y.len != 16 { return [] }
   def z = _gf128_mul_limbs_ct(
      _be32_at(x, 0), _be32_at(x, 4), _be32_at(x, 8), _be32_at(x, 12),
      _be32_at(y, 0), _be32_at(y, 4), _be32_at(y, 8), _be32_at(y, 12)
   )
   mut out = zero_list(16)
   mut w = 0
   while w < 4 {
      def val = int(z[w]) & 0xffffffff
      out[w * 4] = (val >> 24) & 255
      out[w * 4 + 1] = (val >> 16) & 255
      out[w * 4 + 2] = (val >> 8) & 255
      out[w * 4 + 3] = val & 255
      w += 1
   }
   out
}

fn _gcm_xor_block_16(list<int> y, list<int> data, int off) list<int> {
   mut out = zero_list(16)
   mut j = 0
   while j < 16 {
      def idx = off + j
      def b = idx < data.len ? (int(data[idx]) & 255) : 0
      out[j] = (int(y[j]) & 255) ^ b
      j += 1
   }
   out
}

fn _gcm_ghash(list<int> h, list<int> aad, list<int> ct) list<int> {
   mut y = zero_list(16)
   mut off = 0
   while off < aad.len {
      y = v_gf128_mul_ct(_gcm_xor_block_16(y, aad, off), h)
      off += 16
   }
   off = 0
   while off < ct.len {
      y = v_gf128_mul_ct(_gcm_xor_block_16(y, ct, off), h)
      off += 16
   }
   mut abits = aad.len * 8
   mut cbits = ct.len * 8
   mut len_blk = zero_list(16)
   mut k = 7
   while k >= 0 {
      len_blk[k] = abits & 255
      abits = abits >> 8
      len_blk[8 + k] = cbits & 255
      cbits = cbits >> 8
      k -= 1
   }
   v_gf128_mul_ct(_gcm_xor_block_16(y, len_blk, 0), h)
}

fn _inc32(list<int> cb) list<int> {
   mut out = zero_list(16)
   mut i = 0
   while i < 12 {
      out[i] = int(cb[i]) & 255
      i += 1
   }
   def c = (((int(cb[12]) << 24) | (int(cb[13]) << 16) | (int(cb[14]) << 8) | int(cb[15])) + 1) & 0xffffffff
   out[12] = (c >> 24) & 255
   out[13] = (c >> 16) & 255
   out[14] = (c >> 8) & 255
   out[15] = c & 255
   out
}

fn _j0_compute(list<int> h, list<int> iv) list<int> {
   if iv.len == 12 {
      mut j0 = zero_list(16)
      mut i = 0
      while i < 12 { j0[i] = int(iv[i]) & 255  i += 1 }
      j0[12] = 0  j0[13] = 0  j0[14] = 0  j0[15] = 1
      return j0
   }
   _gcm_ghash(h, [], iv)
}

fn _gctr(list<int> rk, int nr, list<int> icb, list<int> data) list<int> {
   mut out = zero_list(data.len)
   mut cb = icb
   mut pos = 0
   while pos < data.len {
      def ks = v_aes_encrypt_block_rk(rk, nr, cb)
      mut j = 0
      while j < 16 && (pos + j) < data.len {
         out[pos + j] = (int(data[pos + j]) & 255) ^ int(ks[j])
         j += 1
      }
      cb = _inc32(cb)
      pos += 16
   }
   out
}

fn _to_u8_list(any x) list<int> {
   if is_str(x) { return str_to_bytes(x) }
   mut out = zero_list(x.len)
   mut i = 0
   while i < x.len {
      out[i] = int(x[i]) & 255
      i += 1
   }
   out
}

fn v_aes_gcm_encrypt(any key, any iv, any aad, any pt) dict {
   def kb = _to_u8_list(key)
   def ivb = _to_u8_list(iv)
   def aadb = _to_u8_list(aad)
   def ptb = _to_u8_list(pt)
   if (kb.len != 16 && kb.len != 24 && kb.len != 32) || ivb.len == 0 {
      _ = v_zeroize(kb, kb.len)
      _ = v_zeroize(ptb, ptb.len)
      return {"ok": false, "ct": [], "tag": []}
   }
   def nr = (kb.len / 4) + 6
   def rk = v_aes_key_schedule(kb)
   def h = v_aes_encrypt_block_rk(rk, nr, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
   def j0 = _j0_compute(h, ivb)
   def ct = _gctr(rk, nr, _inc32(j0), ptb)
   def s = _gcm_ghash(h, aadb, ct)
   def s_enc = _gctr(rk, nr, j0, s)
   _ = v_zeroize(rk, rk.len)
   _ = v_zeroize(h, h.len)
   _ = v_zeroize(kb, kb.len)
   _ = v_zeroize(ptb, ptb.len)
   _ = v_zeroize(j0, j0.len)
   _ = v_zeroize(s, s.len)
   {"ok": true, "ct": ct, "tag": s_enc}
}

fn v_aes_gcm_decrypt(any key, any iv, any aad, any ct, any tag) dict {
   def kb = _to_u8_list(key)
   def ivb = _to_u8_list(iv)
   def aadb = _to_u8_list(aad)
   def ctb = _to_u8_list(ct)
   def tagb = _to_u8_list(tag)
   if (kb.len != 16 && kb.len != 24 && kb.len != 32) || ivb.len == 0 || tagb.len != 16 {
      _ = v_zeroize(kb, kb.len)
      _ = v_zeroize(ctb, ctb.len)
      return {"ok": false, "pt": []}
   }
   def nr = (kb.len / 4) + 6
   def rk = v_aes_key_schedule(kb)
   def h = v_aes_encrypt_block_rk(rk, nr, [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
   def j0 = _j0_compute(h, ivb)
   def s = _gcm_ghash(h, aadb, ctb)
   def expected = _gctr(rk, nr, j0, s)
   def eq_ok = v_ct_eq_bytes(expected, tagb, 16)
   if eq_ok != 1 {
      _ = v_zeroize(rk, rk.len)
      _ = v_zeroize(h, h.len)
      _ = v_zeroize(kb, kb.len)
      _ = v_zeroize(ctb, ctb.len)
      _ = v_zeroize(j0, j0.len)
      _ = v_zeroize(s, s.len)
      _ = v_zeroize(expected, expected.len)
      return {"ok": false, "pt": []}
   }
   def pt = _gctr(rk, nr, _inc32(j0), ctb)
   _ = v_zeroize(rk, rk.len)
   _ = v_zeroize(h, h.len)
   _ = v_zeroize(kb, kb.len)
   _ = v_zeroize(ctb, ctb.len)
   _ = v_zeroize(j0, j0.len)
   _ = v_zeroize(s, s.len)
   _ = v_zeroize(expected, expected.len)
   {"ok": true, "pt": pt}
}

#main {
   def h = [102,233,75,212,239,138,44,59,136,76,250,89,202,52,43,46]
   def c1 = [3,136,218,206,96,182,163,146,243,40,194,185,113,178,254,120]
   def c2 = [2,136,218,206,96,182,163,146,243,40,194,185,113,178,254,120]
   def e0 = [88,226,252,206,250,126,48,97,54,127,29,87,164,231,69,90]
   def t1 = gcm_forge_tag(h, [], c1, e0)
   def t2 = gcm_forge_tag(h, [], c2, e0)
   assert(gcm_recover_auth_key_one_block([], c1, t1, [], c2, t2) == h, "GCM one-block H recovery")
   def forged = gcm_forge_tag(h, [], c2, e0)
   assert(forged == t2, "GCM tag forgery with recovered H substrate")
   def h0 = [1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def blocks = [[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]]
   def gh = ghash(h0, blocks)
   assert(gh.len == 16, "ghash output is 16 bytes")
   def x, y = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1], [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,2]
   def prod = gf128_mult(x, y)
   assert(prod.len == 16, "gf128_mult output is 16 bytes")
   def ct1, ct2 = [10, 20, 30, 40], [15, 25, 35, 45]
   def reuse = gcm_nonce_reuse_decrypt(ct1, [], ct2, [])
   assert(reuse.get(0).get(0) == (10 ^ 15), "nonce reuse xor")
   def ks = gcm_recover_keystream(ct1, [100, 110, 120, 130])
   assert(ks.get(0) == (10 ^ 100), "keystream recovery")
   def hh = [102,233,75,212,239,138,44,59,136,76,250,89,202,52,43,46]
   def cta = [3,136,218,206,96,182,163,146,243,40,194,185,113,178,254,120]
   def ctb = [2,136,218,206,96,182,163,146,243,40,194,185,113,178,254,120]
   def ta = gcm_forge_tag(hh, [], cta, e0)
   def tb = gcm_forge_tag(hh, [], ctb, e0)
   assert(gcm_recover_auth_key_one_block([], cta, ta, [], ctb, tb) == hh, "recover one-block H")
   assert(gcm_recover_ectr0_from_sample(hh, [], cta, ta) == e0, "recover E(K,J0)")
   assert(gcm_forge_tag_from_known_message(hh, [], cta, ta, [], ctb) == tb, "forge tag from known tuple")
   def key = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def nonce = [0,0,0,0,0,0,0,0,0,0,0,0]
   def empty = gcm_encrypt(key, nonce, [], [])
   assert(empty[0] == [], "empty ciphertext")
   assert(bytes_to_hex(empty[1])=="58e2fccefa7e3061367f1d57a4e7455a", "regular GCM API NIST empty-message vector")
   assert(gcm_decrypt(key, nonce, [], empty[0], empty[1]) == [], "empty decrypt")
   def regular_nist_pt=hex_to_bytes("00000000000000000000000000000000")
   def regular_nist=gcm_encrypt(key,nonce,[],regular_nist_pt)
   assert(bytes_to_hex(regular_nist[0])=="0388dace60b6a392f328c2b971b2fe78" &&
      bytes_to_hex(regular_nist[1])=="ab6e47d42cec13bdf53a67b21257bddf", "regular GCM API NIST 16-byte vector")
   assert(gcm_decrypt(key,nonce,[],regular_nist[0],regular_nist[1])==regular_nist_pt, "regular GCM API NIST decrypt")
   mut regular_nist_bad_tag=clone(regular_nist[1])
   regular_nist_bad_tag[0]=int(regular_nist_bad_tag[0])^1
   assert(gcm_decrypt(key,nonce,[],regular_nist[0],regular_nist_bad_tag)==nil, "regular GCM API rejects forged tag")
   mut bad_tag = empty[1]
   bad_tag[0] = bad_tag[0] ^ 1
   assert(gcm_decrypt(key, nonce, [], empty[0], bad_tag) == nil, "bad tag rejected")
   def integration_key = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]
   def integration_nonce = [0,0,0,0,0,0,0,0,0,0,0,0]
   def integration_aad = [3,16,29,42]
   def integration_plaintext = [11,48,85,122,159,196,233,14,51,88,125,162,199,236,17,54,
      91,128,165,202,239,20,57,94,131,168,205,242,23,60,97,134,171]
   def integration_sealed = gcm_encrypt(integration_key, integration_nonce, integration_aad, integration_plaintext)
   assert(integration_sealed[0].len == integration_plaintext.len, "GCM preserves plaintext length")
   assert(gcm_decrypt(integration_key, integration_nonce, integration_aad,
         integration_sealed[0], integration_sealed[1]) == integration_plaintext, "GCM encryption round trip")
   mut integration_bad_tag = clone(integration_sealed[1])
   integration_bad_tag[0] = int(integration_bad_tag[0]) ^ 1
   assert(gcm_decrypt(integration_key, integration_nonce, integration_aad,
         integration_sealed[0], integration_bad_tag) == nil, "GCM rejects modified tag")
   mut total = 0
   mut passed = 0
   ;; NIST SP 800-38D AES-128-GCM Test Case 1 (empty pt & aad)
   def tc1 = v_aes_gcm_encrypt(hex_to_bytes("00000000000000000000000000000000"), hex_to_bytes("000000000000000000000000"), [], [])
   total += 1
   if tc1.get("ok", false) && bytes_to_hex(tc1.get("tag", [])) == "58e2fccefa7e3061367f1d57a4e7455a" { passed += 1 }
   ;; NIST SP 800-38D AES-128-GCM Test Case 2 (16B zero pt)
   def tc2 = v_aes_gcm_encrypt(hex_to_bytes("00000000000000000000000000000000"), hex_to_bytes("000000000000000000000000"), [], hex_to_bytes("00000000000000000000000000000000"))
   total += 1
   if tc2.get("ok", false) && bytes_to_hex(tc2.get("ct", [])) == "0388dace60b6a392f328c2b971b2fe78" && bytes_to_hex(tc2.get("tag", [])) == "ab6e47d42cec13bdf53a67b21257bddf" { passed += 1 }
   ;; NIST SP 800-38D AES-128-GCM Test Case 3 (64B pt, no aad)
   def k3 = hex_to_bytes("feffe9928665731c6d6a8f9467308308")
   def iv3 = hex_to_bytes("cafebabefacedbaddecaf888")
   def p3 = hex_to_bytes("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b391aafd255")
   def tc3 = v_aes_gcm_encrypt(k3, iv3, [], p3)
   total += 1
   if tc3.get("ok", false) && bytes_to_hex(tc3.get("ct", [])) == "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091473f5985" && bytes_to_hex(tc3.get("tag", [])) == "4d5c2af327cd64a62cf35abd2ba6fab4" { passed += 1 }
   ;; NIST SP 800-38D AES-128-GCM Test Case 4 (60B pt + 20B AAD)
   def p4 = hex_to_bytes("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
   def aad4 = hex_to_bytes("feedfacedeadbeeffeedfacedeadbeefabaddad2")
   def tc4 = v_aes_gcm_encrypt(k3, iv3, aad4, p4)
   total += 1
   if tc4.get("ok", false) && bytes_to_hex(tc4.get("ct", [])) == "42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091" && bytes_to_hex(tc4.get("tag", [])) == "5bc94fbc3221a5db94fae95ae7121a47" { passed += 1 }
   def tc4_dec = v_aes_gcm_decrypt(k3, iv3, aad4, tc4.get("ct", []), tc4.get("tag", []))
   total += 1
   if tc4_dec.get("ok", false) && bytes_to_hex(tc4_dec.get("pt", [])) == bytes_to_hex(p4) { passed += 1 }
   ;; NIST SP 800-38D AES-256-GCM Test Case 14 (zero key, zero 16B pt)
   def k256 = hex_to_bytes("0000000000000000000000000000000000000000000000000000000000000000")
   def tc14 = v_aes_gcm_encrypt(k256, hex_to_bytes("000000000000000000000000"), [], hex_to_bytes("00000000000000000000000000000000"))
   total += 1
   if tc14.get("ok", false) && bytes_to_hex(tc14.get("ct", [])) == "cea7403d4d606b6e074ec5d3baf39d18" && bytes_to_hex(tc14.get("tag", [])) == "d0d1c8a799996bf0265b98b5d48ab919" { passed += 1 }
   ;; Wycheproof edge cases: forged tag bit, tampered AAD, zero IV, invalid key length
   mut test_bad_tag = tc4.get("tag", [])
   test_bad_tag[0] = int(test_bad_tag[0]) ^ 1
   total += 1
   if !v_aes_gcm_decrypt(k3, iv3, aad4, tc4.get("ct", []), test_bad_tag).get("ok", false) { passed += 1 }
   total += 1
   if !v_aes_gcm_decrypt(k3, iv3, [1, 2, 3], tc4.get("ct", []), tc4.get("tag", [])).get("ok", false) { passed += 1 }
   total += 1
   if !v_aes_gcm_encrypt(k3, [], [], p4).get("ok", false) { passed += 1 }
   total += 1
   if !v_aes_gcm_encrypt([1, 2, 3], iv3, [], p4).get("ok", false) { passed += 1 }
   assert(total == passed, "aes_gcm verified vectors")
   print("✓ core.math.cipher.block.mode.gcm passed " + to_str(passed) + "/" + to_str(total))
}
