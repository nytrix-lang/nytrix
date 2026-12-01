;; Native SM3-yescrypt password hash.  The crypt64 yescrypt ROMix result is
;; protected with HMAC-SM3 as specified by libxcrypt's sm3-yescrypt format.
;; Keywords: SM3 yescrypt native password hash
module core.math.password.sm3yescrypt(crypt_sm3_yescrypt, crypt_sm3_yescrypt_salt)
use core
use core.str as str
use core.math.hash.sm3 as sm3
use core.math.password.yescrypt as yc

fn crypt_sm3_yescrypt(str password, str setting) str {
   "Hash a $sm3y$ setting with pure Ny yescrypt and HMAC-SM3."
   if !str.startswith(setting, "$sm3y$") { return "" }
   def standard = "$y$" + str.str_slice(setting, 6, setting.len)
   def result = yc.crypt_yescrypt(password, standard)
   if result.len == 0 { return "" }
   def fields = str.split(result, "$")
   if fields.len != 5 { return "" }
   def raw = yc.yescrypt_decode64(fields[4])
   if raw.len != 32 { return "" }
   def prefix = "$sm3y$" + fields[2] + "$" + fields[3] + "$"
   def passhash = sm3.sm3_bytes(password)
   ;; The SM3 variant's upstream header starts three bytes before the yescrypt
   ;; output pointer.  Its authenticated setting length is correspondingly
   ;; shorter than the full resulting prefix by two bytes.
   def authenticated = str.str_slice(setting, 0, prefix.len - 3)
   ;; libxcrypt's sm3_hmac() takes its message before its key, so its SM3y
   ;; format authenticates the password digest as data with a setting key,
   ;; and the inner digest as data with the yescrypt output as key.
   def inner = sm3.sm3_hmac(authenticated, passhash)
   def final = sm3.sm3_hmac(raw, inner)
   if final.len != 32 { return "" }
   prefix + yc.yescrypt_encode64(final)
}

fn crypt_sm3_yescrypt_salt(list entropy, int count=0) str {
   "Generate the standard SM3-yescrypt setting from caller-provided entropy."
   def plain = yc.crypt_yescrypt_salt(entropy, count)
   if plain.len == 0 { return "" }
   "$sm3y$" + str.str_slice(plain, 3, plain.len)
}
