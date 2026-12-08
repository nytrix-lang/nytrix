;; Sun MD5 crypt, compatible with the legacy Solaris password scheme.
;; Includes a public-domain passage from Shakespeare's Hamlet, as required
;; by the algorithm; based on the BSD-licensed libxcrypt implementation.
;; Copyright (c) 2018 Zack Weinberg. All rights reserved.
;; Keywords: pure Ny sunmd5 Solaris password crypt
module core.math.password.sunmd5(crypt_sunmd5, crypt_sunmd5_bounded, sunmd5_rounds, crypt_sunmd5_salt, sunmd5_checksalt)
use core
use core.str as str
use core.math.hash as hash
use core.mem (zalloc, free, memcpy)

def _HAMLET = "To be, or not to be,--that is the question:--\nWhether 'tis nobler in the mind to suffer\nThe slings and arrows of outrageous fortune\nOr to take arms against a sea of troubles,\nAnd by opposing end them?--To die,--to sleep,--\nNo more; and by a sleep to say we end\nThe heartache, and the thousand natural shocks\nThat flesh is heir to,--'tis a consummation\nDevoutly to be wish'd. To die,--to sleep;--\nTo sleep! perchance to dream:--ay, there's the rub;\nFor in that sleep of death what dreams may come,\nWhen we have shuffled off this mortal coil,\nMust give us pause: there's the respect\nThat makes calamity of so long life;\nFor who would bear the whips and scorns of time,\nThe oppressor's wrong, the proud man's contumely,\nThe pangs of despis'd love, the law's delay,\nThe insolence of office, and the spurns\nThat patient merit of the unworthy takes,\nWhen he himself might his quietus make\nWith a bare bodkin? who would these fardels bear,\nTo grunt and sweat under a weary life,\nBut that the dread of something after death,--\nThe undiscover'd country, from whose bourn\nNo traveller returns,--puzzles the will,\nAnd makes us rather bear those ills we have\nThan fly to others that we know not of?\nThus conscience does make cowards of us all;\nAnd thus the native hue of resolution\nIs sicklied o'er with the pale cast of thought;\nAnd enterprises of great pith and moment,\nWith this regard, their currents turn awry,\nAnd lose the name of action.--Soft you now!\nThe fair Ophelia!--Nymph, in thy orisons\nBe all my sins remember'd.\n"
def _SUNMD5_CRYPT_ALPHABET = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"

fn _sunmd5_decode6(int ch) int {
   mut i = 0
   while i < 64 {
      if load8(_SUNMD5_CRYPT_ALPHABET, i) == ch { return i }
      i += 1
   }
   -1
}

fn _b64_3(int b0, int b1, int b2, int count) str {
   mut value = b0 | (b1 << 8) | (b2 << 16)
   mut out = str.Builder(count)
   mut i = 0
   while i < count {
      out = str.builder_append_byte(out, load8(_SUNMD5_CRYPT_ALPHABET, value & 63))
      value = value >> 6
      i += 1
   }
   def result = str.builder_to_str(out)
   str.builder_free(out)
   result
}

fn _get_bit(ptr digest, int bit) bool {
   def n = bit % 128
   (load8(digest, n / 8) & (1 << (n % 8))) != 0
}

fn _coin(ptr previous, int round) bool {
   mut x = 0
   mut y = 0
   mut i = 0
   while i < 8 {
      mut a = load8(previous, i)
      mut b = load8(previous, (i + 3) % 16)
      mut r = a >> (b % 5)
      mut v = load8(previous, r % 16)
      if (b & (1 << (a % 8))) != 0 { v = v / 2 }
      if _get_bit(previous, v) { x = x | (1 << i) }
      a = load8(previous, i + 8)
      b = load8(previous, (i + 11) % 16)
      r = a >> (b % 5)
      v = load8(previous, r % 16)
      if (b & (1 << (a % 8))) != 0 { v = v / 2 }
      if _get_bit(previous, v) { y = y | (1 << i) }
      i += 1
   }
   if _get_bit(previous, round) { x = x / 2 }
   if _get_bit(previous, round + 64) { y = y / 2 }
   _get_bit(previous, x) != _get_bit(previous, y)
}

;; Parses a $md5$ / $md5,rounds=N$ setting: returns [salt_end, rounds] or
;; [-1, 0] when the setting is invalid.
fn _sunmd5_parse(str setting) list {
   if !str.startswith(setting, "$md5$") && !str.startswith(setting, "$md5,") { return [-1, 0] }
   mut pos = 5
   mut nrounds = 4096
   if str.startswith(str.str_slice(setting, pos, setting.len), "rounds=") {
      pos += 7
      if pos >= setting.len || load8(setting, pos) < 49 || load8(setting, pos) > 57 { return [-1, 0] }
      mut additional = 0
      while pos < setting.len {
         def c = load8(setting, pos)
         if c < 48 || c > 57 { break }
         if additional > (0xFFFFFFFF - (c - 48)) / 10 { return [-1, 0] }
         additional = additional * 10 + c - 48
         pos += 1
      }
      if pos >= setting.len || load8(setting, pos) != 36 { return [-1, 0] }
      if additional > 0xFFFFFFFF - nrounds { return [-1, 0] }
      nrounds += additional
      pos += 1
   }
   while pos < setting.len && _sunmd5_decode6(load8(setting, pos)) >= 0 { pos += 1 }
   if pos < setting.len && load8(setting, pos) != 36 { return [-1, 0] }
   ;; Historic SunMD5 includes a final '$' in the salt only if a second '$'
   ;; immediately follows or if the input stops after this delimiter.
   if pos < setting.len && load8(setting, pos) == 36 {
      if pos + 1 == setting.len || load8(setting, pos + 1) == 36 { pos += 1 }
   }
   if pos > 256 { return [-1, 0] }
   [pos, nrounds]
}

fn sunmd5_rounds(str setting) int {
   "Number of MD5 rounds a SunMD5 setting requests(4096 + rounds=N), or -1 if invalid."
   def parsed = _sunmd5_parse(setting)
   int(parsed[0]) < 0 ? -1 : int(parsed[1])
}

fn _sunmd5_hash(str password, str setting, int max_rounds) str {
   def parsed = _sunmd5_parse(setting)
   def int pos = parsed[0]
   def int nrounds = parsed[1]
   if pos < 0 { return "" }
   if max_rounds >= 0 && nrounds > max_rounds { return "" }
   def salt_setting = str.str_slice(setting, 0, pos)
   ;; Two fixed buffers hold the per-round input: digest || round and
   ;; digest || Hamlet || NUL || round. Only the digest and the decimal round
   ;; number change between rounds.
   def int qlen = _HAMLET.len + 1
   def with_q = zalloc(16 + qlen + 24)
   def without_q = zalloc(16 + 24)
   def digest = zalloc(16)
   if !with_q || !without_q || !digest {
      if with_q { free(with_q) }
      if without_q { free(without_q) }
      if digest { free(digest) }
      return ""
   }
   mut i = 0
   while i < _HAMLET.len {
      store8(with_q, load8(_HAMLET, i), 16 + i)
      i += 1
   }
   def first = password + salt_setting
   def first_buf = zalloc(first.len + 1)
   if !first_buf {
      free(with_q, without_q, digest)
      return ""
   }
   i = 0
   while i < first.len {
      store8(first_buf, load8(first, i), i)
      i += 1
   }
   mut ok = hash.md5_into(first_buf, first.len, digest)
   free(first_buf)
   mut round = 0
   while ok && round < nrounds {
      def coin = _coin(digest, round)
      def buf = coin ? with_q : without_q
      def int base = coin ? 16 + qlen : 16
      memcpy(buf, digest, 16)
      ;; Decimal round number, most significant digit first.
      mut int digits = 1
      mut int t = round
      while t >= 10 {
         t = t / 10
         digits += 1
      }
      t = round
      mut int d = digits - 1
      while d >= 0 {
         store8(buf, 48 + t % 10, base + d)
         t = t / 10
         d -= 1
      }
      ok = hash.md5_into(buf, base + digits, digest)
      round += 1
   }
   mut out = ""
   if ok {
      out = salt_setting + "$" +
      _b64_3(load8(digest, 12), load8(digest, 6), load8(digest, 0), 4) +
      _b64_3(load8(digest, 13), load8(digest, 7), load8(digest, 1), 4) +
      _b64_3(load8(digest, 14), load8(digest, 8), load8(digest, 2), 4) +
      _b64_3(load8(digest, 15), load8(digest, 9), load8(digest, 3), 4) +
      _b64_3(load8(digest, 5), load8(digest, 10), load8(digest, 4), 4) +
      _b64_3(load8(digest, 11), 0, 0, 2)
   }
   free(with_q, without_q, digest)
   out
}

fn crypt_sunmd5(str password, str setting) str {
   "Hash a legacy Solaris $md5$ or $md5,rounds=N$ setting with pure Ny. " +
   "crypt(3)-compatible: rounds=N is honoured up to 2^32-1, so the cost is " +
   "chosen by whoever supplies the setting. Use crypt_sunmd5_bounded for " +
   "settings from untrusted input."
   _sunmd5_hash(password, setting, -1)
}

fn crypt_sunmd5_bounded(str password, str setting, int max_rounds) str {
   "Like crypt_sunmd5, but returns \"\" when the setting requests more than " +
   "`max_rounds` MD5 rounds(see sunmd5_rounds). The hash is unchanged."
   if max_rounds < 0 { return "" }
   _sunmd5_hash(password, setting, max_rounds)
}

fn crypt_sunmd5_salt(list entropy, int count=0) str {
   "Generate the Solaris MD5 setting using at least eight secure entropy bytes."
   if entropy.len < 8 { return "" }
   if count < 32768 { count = 32768 }
   if count > 0xFFFFFFFF - 65536 { count = 0xFFFFFFFF - 65536 }
   count += (int(entropy[0]) << 8) | int(entropy[1])
   "$md5,rounds=" + to_str(count) + "$" +
   _b64_3(int(entropy[2]), int(entropy[3]), int(entropy[4]), 4) +
   _b64_3(int(entropy[5]), int(entropy[6]), int(entropy[7]), 4) + "$"
}

fn sunmd5_checksalt(str setting) bool {
   "Return true for a syntactically valid legacy SunMD5 salt setting."
   if !str.startswith(setting, "$md5$") && !str.startswith(setting, "$md5,") { return false }
   mut pos = 5
   if str.startswith(str.str_slice(setting, pos, setting.len), "rounds=") {
      pos += 7
      if pos >= setting.len || load8(setting, pos) < 49 || load8(setting, pos) > 57 { return false }
      mut value = 0
      while pos < setting.len {
         def c = load8(setting, pos)
         if c < 48 || c > 57 { break }
         if value > (0xFFFFFFFF - 4096 - (c - 48)) / 10 { return false }
         value = value * 10 + c - 48
         pos += 1
      }
      if pos >= setting.len || load8(setting, pos) != 36 { return false }
      pos += 1
   }
   while pos < setting.len && _sunmd5_decode6(load8(setting, pos)) >= 0 { pos += 1 }
   pos >= setting.len || load8(setting, pos) == 36
}

#main {
   ;; Passlib 1.7.4 sun_md5_crypt reference vectors.
   def list<str> passwords = ["passwd", "hunter2", "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", "", "pässwörd", "passwd"]
   def list<str> settings = ["$md5$GUBv0xjJ$", "$md5,rounds=1$abcdefgh$", "$md5,rounds=777$Zz0.$", "$md5$q$",
      "$md5,rounds=4095$./09AZaz$", "$md5,rounds=5000$GUBv0xjJ$"]
   def list<str> hashes = ["$md5$GUBv0xjJ$$83LgGrGxpe0xOF4BWbN3F/", "$md5,rounds=1$abcdefgh$$.0231LX.JCMT9SQWtq9hk/",
      "$md5,rounds=777$Zz0.$$CMQYI12LaDrFSkyEY8IMZ.", "$md5$q$$LGQ9E59IBIyL7Rq5t6W.m1",
      "$md5,rounds=4095$./09AZaz$$Il9hzSsH9UuhYXbNMGrLd/", "$md5,rounds=5000$GUBv0xjJ$$.CELi7blTxp3uq3U/gb171"]
   mut i = 0
   while i < passwords.len {
      assert(crypt_sunmd5(passwords[i], settings[i]) == hashes[i], "Passlib vector " + settings[i])
      i += 1
   }
   assert(crypt_sunmd5("a", "$md5$abc$x") == "$md5$abc$CurtyKoEJ1fvv8kenVx90.", "bare salt")
   assert(crypt_sunmd5("a", "$md5,rounds=10$") == "$md5,rounds=10$$ggbJnFHBNbjmrQIuzlUWj/", "empty salt")
   assert(crypt_sunmd5("a", "$md5,rounds=0$x$") == "", "rounds=0 is invalid")

   assert(sunmd5_rounds("$md5$x$") == 4096, "default rounds")
   assert(sunmd5_rounds("$md5,rounds=5000$GUBv0xjJ$") == 9096, "rounds=N adds to 4096")
   assert(sunmd5_rounds("$md5,rounds=4294963199$x$") == 4294967295, "maximum rounds")
   assert(sunmd5_rounds("$nope") == -1, "invalid setting")
   def t0 = ticks()
   assert(crypt_sunmd5_bounded("passwd", "$md5,rounds=4000000000$x$", 100000) == "",
      "over the cap is refused")
   assert((ticks() - t0) / 1000000 < 1000, "refusal does not run the rounds")
   assert(crypt_sunmd5_bounded("passwd", "$md5,rounds=5000$GUBv0xjJ$", 9096) ==
      "$md5,rounds=5000$GUBv0xjJ$$.CELi7blTxp3uq3U/gb171", "within the cap hash is unchanged")
   assert(crypt_sunmd5_bounded("passwd", "$md5$x$", -1) == "", "negative cap refuses")
   assert(sunmd5_checksalt("$md5,rounds=5000$GUBv0xjJ$"), "valid setting accepted")
   assert(!sunmd5_checksalt("$md5,rounds=0$x$"), "zero rounds rejected")
   assert(crypt_sunmd5_salt([0,1,2,3,4,5,6,7]).len > 0, "salt generated from entropy")
   assert(crypt_sunmd5_salt([0,1,2,3,4,5,6]).len == 0, "short entropy rejected")
   print("✓ core.math.password.sunmd5 self-test passed")
}
