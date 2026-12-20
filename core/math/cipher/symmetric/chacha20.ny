;; Keywords: symmetric chacha20 math crypto
;; Symmetric-crypto routines for ChaCha20 stream cipher operations.
;; Reference: RFC 8439 (https://tools.ietf.org/html/rfc8439)
;; References:
;; - core.math.cipher.symmetric
module core.math.cipher.symmetric.chacha20(chacha20_encrypt, chacha20_decrypt, chacha20_encrypt_64nonce, chacha20_decrypt_64nonce, chacha20_block)
use core
use core.math.bin (zero_list, unpack_le32, hex_to_bytes, bytes_to_hex)
use core.math.cipher.symmetric.aes (v_zeroize)

fn _rotl32(int x, int n) int { ((x << n) | (x >> (32 - n))) & 0xffffffff }

fn _quarter_round(list st, int a, int b, int c, int d) any {
   mut int va, vb, vc, vd = int(st[a]), int(st[b]), int(st[c]), int(st[d])
   va = (va + vb) & 0xffffffff
   vd = _rotl32(vd ^ va, 16)
   vc = (vc + vd) & 0xffffffff
   vb = _rotl32(vb ^ vc, 12)
   va = (va + vb) & 0xffffffff
   vd = _rotl32(vd ^ va, 8)
   vc = (vc + vd) & 0xffffffff
   vb = _rotl32(vb ^ vc, 7)
   st[a] = va
   st[b] = vb
   st[c] = vc
   st[d] = vd
}

fn chacha20_block(list st) list {
   "Inner block function: 20 rounds(10 column rounds, 10 diagonal rounds)."
   mut st_orig = clone(st)
   _chacha20_block_with_orig(st, st_orig)
}

fn _chacha20_block_with_orig(list st, list st_orig) list {
   mut i = 0
   while i < 10 {
      _quarter_round(st, 0, 4, 8, 12)
      _quarter_round(st, 1, 5, 9, 13)
      _quarter_round(st, 2, 6, 10, 14)
      _quarter_round(st, 3, 7, 11, 15)
      _quarter_round(st, 0, 5, 10, 15)
      _quarter_round(st, 1, 6, 11, 12)
      _quarter_round(st, 2, 7, 8, 13)
      _quarter_round(st, 3, 4, 9, 14)
      i += 1
   }
   mut j = 0 while j < 16 {
      st[j] = (int(st[j]) + int(st_orig[j])) & 0xffffffff
      j += 1
   }
   st
}

fn _chacha20_base_ctx(list key) list {
   mut ctx = zero_list(16)
   ctx[0] = 0x61707865 ctx[1] = 0x3320646e
   ctx[2] = 0x79622d32 ctx[3] = 0x6b206574
   mut i = 0 while i < 8 {
      ctx[4 + i] = unpack_le32(key, i * 4)
      i += 1
   }
   ctx
}

fn _chacha20_xor_words(list out, list data, int offset, list st) list {
   mut wi = 0
   mut j = 0
   def remaining = data.len - offset
   while wi < 16 && j < remaining {
      def int w = int(st[wi])
      out[offset + j] = int(data[offset + j]) ^ (w & 0xff)
      if j + 1 < remaining { out[offset + j + 1] = int(data[offset + j + 1]) ^ ((w >> 8) & 0xff) }
      if j + 2 < remaining { out[offset + j + 2] = int(data[offset + j + 2]) ^ ((w >> 16) & 0xff) }
      if j + 3 < remaining { out[offset + j + 3] = int(data[offset + j + 3]) ^ ((w >> 24) & 0xff) }
      wi += 1
      j += 4
   }
   out
}

fn _chacha20_crypt_ctx(list ctx, int counter, list data, bool wide_counter) list {
   mut res = list(data.len)
   store64(res, data.len, 0)
   mut st = zero_list(16)
   mut st_orig = zero_list(16)
   mut p, block_counter = 0, counter
   while p < data.len {
      mut i = 0
      while i < 16 {
         def int v = int(ctx[i])
         st[i] = v
         st_orig[i] = v
         i += 1
      }
      st[12] = wide_counter ? (block_counter & 0xffffffff) : block_counter
      st_orig[12] = st[12]
      if wide_counter { st[13] = (block_counter >> 32) & 0xffffffff }
      if wide_counter { st_orig[13] = st[13] }
      _chacha20_block_with_orig(st, st_orig)
      _chacha20_xor_words(res, data, p, st)
      p += 64
      block_counter += 1
   }
   ;; `ctx` and the working states contain key words and keystream. The
   ;; caller transfers ownership of the context to this routine.
   _ = v_zeroize(ctx, ctx.len)
   _ = v_zeroize(st, st.len)
   _ = v_zeroize(st_orig, st_orig.len)
   res
}

fn chacha20_encrypt(list key, list nonce, int counter, list plaintext) list {
   "Encrypt plaintext with ChaCha20."
   mut ctx = _chacha20_base_ctx(key)
   ctx[12] = counter
   ctx[13] = unpack_le32(nonce, 0)
   ctx[14] = unpack_le32(nonce, 4)
   ctx[15] = unpack_le32(nonce, 8)
   _chacha20_crypt_ctx(ctx, counter, plaintext, false)
}

fn chacha20_decrypt(list key, list nonce, int counter, list ciphertext) list {
   "Decrypt with IETF ChaCha20; encryption and decryption are identical."
   chacha20_encrypt(key, nonce, counter, ciphertext)
}

fn chacha20_encrypt_64nonce(list key, list nonce, int counter, list plaintext) list {
   "Encrypt with original ChaCha20 layout: 64-bit block counter and 64-bit nonce.
   This matches PyCryptodome's ChaCha20 mode when an 8-byte nonce is supplied."
   mut ctx = _chacha20_base_ctx(key)
   ctx[12] = counter & 0xffffffff
   ctx[13] = (counter >> 32) & 0xffffffff
   ctx[14] = unpack_le32(nonce, 0)
   ctx[15] = unpack_le32(nonce, 4)
   _chacha20_crypt_ctx(ctx, counter, plaintext, true)
}

fn chacha20_decrypt_64nonce(list key, list nonce, int counter, list ciphertext) list {
   "Decrypt original 64-bit-nonce ChaCha20; encryption and decryption are identical."
   chacha20_encrypt_64nonce(key, nonce, counter, ciphertext)
}

#main {
   def state = [
      0x61707865, 0x3320646e, 0x79622d32, 0x6b206574,
      0x03020100, 0x07060504, 0x0b0a0908, 0x0f0e0d0c,
      0x13121110, 0x17161514, 0x1b1a1918, 0x1f1e1d1c,
      0x00000001, 0x09000000, 0x4a000000, 0x00000000,
   ]
   def expected = [
      0xe4e7f110, 0x15593bd1, 0x1fdd0f50, 0xc47120a3,
      0xc7f4d1c7, 0x0368c033, 0x9aaa2204, 0x4e6cd4c3,
      0x466482d2, 0x09aa9f07, 0x05d7c214, 0xa2028bd9,
      0xd19c12b5, 0xb94e16de, 0xe883d0cb, 0x4e3c50a2,
   ]
   assert(chacha20_block(state) == expected, "rfc block vector")
   assert(state == expected, "block mutates state")
   def key = [
      0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0,
   ]
   def nonce = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
   def nonce64 = [0, 0, 0, 0, 0, 0, 0, 0]
   def msg = "trim chacha20 loop".to_bytes
   def enc = chacha20_encrypt(key, nonce, 1, msg)
   assert(enc != msg, "ietf ciphertext differs")
   assert(chacha20_decrypt(key, nonce, 1, enc) == msg, "ietf roundtrip")
   def enc64 = chacha20_encrypt_64nonce(key, nonce64, 0, msg)
   assert(enc64 != msg, "64 nonce ciphertext differs")
   assert(chacha20_decrypt_64nonce(key, nonce64, 0, enc64) == msg, "64 nonce roundtrip")
   def rfc_key = hex_to_bytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
   def rfc_nonce = hex_to_bytes("000000000000004a00000000")
   def rfc_msg = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".to_bytes
   def rfc_ciphertext = chacha20_encrypt(rfc_key, rfc_nonce, 1, rfc_msg)
   assert(bytes_to_hex(rfc_ciphertext) == "6e2e359a2568f98041ba0728dd0d6981e97e7aec1d4360c20a27afccfd9fae0bf91b65c5524733ab8f593dabcd62b3571639d624e65152ab8f530c359f0861d807ca0dbf500d6a6156a38e088a22b65e52bc514d16ccf806818ce91ab77937365af90bbf74a35be6b40b8eedf2785e42874d", "rfc8439 encryption vector")
   assert(chacha20_decrypt(rfc_key, rfc_nonce, 1, rfc_ciphertext) == rfc_msg, "rfc8439 decryption vector")
   def integration_msg = "module integration check".to_bytes
   def integration_ciphertext = chacha20_encrypt(rfc_key, rfc_nonce, 1, integration_msg)
   assert(integration_ciphertext.len == integration_msg.len, "module round trip preserves length")
   assert(chacha20_decrypt(rfc_key, rfc_nonce, 1, integration_ciphertext) == integration_msg,
      "module round trip")
   print("✓ core.math.cipher.symmetric.chacha20 self-test passed")
}
