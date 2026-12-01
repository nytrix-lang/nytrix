;; Native GOST R 34.11-2012 256-bit + yescrypt password hash ($gy$).
;; Keywords: pure Ny GOST yescrypt streebog HMAC password
module core.math.password.gostyescrypt(crypt_gost_yescrypt, crypt_gost_yescrypt_salt)
use core
use core.str as str
use core.math.hash.gost256 as gost
use core.math.password.yescrypt as yc

fn crypt_gost_yescrypt(str password, str setting) str {
   "Hash a $gy$ setting using native yescrypt and HMAC-Streebog-256."
   if !str.startswith(setting, "$gy$") { return "" }
   def standard = "$y$" + str.str_slice(setting, 4, setting.len)
   def result = yc.crypt_yescrypt(password, standard)
   if result.len == 0 { return "" }
   def fields = str.split(result, "$")
   if fields.len != 5 { return "" }
   def raw = yc.yescrypt_decode64(fields[4])
   if raw.len != 32 { return "" }
   def prefix = "$gy$" + fields[2] + "$" + fields[3] + "$"
   def authenticated = str.str_slice(setting, 0, prefix.len - 1)
   def passhash = gost.gost256_bytes(password)
   def inner = gost.gost256_hmac(passhash, authenticated)
   def final = gost.gost256_hmac(inner, raw)
   if final.len != 32 { return "" }
   prefix + yc.yescrypt_encode64(final)
}

fn crypt_gost_yescrypt_salt(list entropy, int count=0) str {
   "Generate the standard GOST-yescrypt setting from caller-provided entropy."
   def plain = yc.crypt_yescrypt_salt(entropy, count)
   if plain.len == 0 { return "" }
   "$gy$" + str.str_slice(plain, 3, plain.len)
}
