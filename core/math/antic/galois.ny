;; Keywords: antic galois group polynomial frobenius cycle type transitive
;; Galois group of an irreducible integer polynomial of degree 2..5 by Chebotarev-style
;; Frobenius cycle statistics (factorization patterns mod p over many primes) together with the
;; discriminant square test. The answer is exact for the group *class* once every cycle type of
;; the true group has been observed; `galois_cycle_types` exposes the evidence.
;; References:
;; - core.math.antic.nf
module core.math.antic.galois(galois_group, galois_cycle_types, galois_disc_is_square)
use core
use core.math.nt
use core.math.antic.nf

fn galois_disc_is_square(list f) bool {
   "Reports whether the polynomial discriminant is a square."
   def bigint d = nf_poly_disc(f)
   if d < Z(0) { return false }
   def bigint r = isqrt(d)
   r * r == d
}

fn _type_key(list degs) str {
   ;; sorted descending digits
   mut ds = degs
   mut out = ""
   mut d = 9
   while d >= 1 {
      mut i = 0
      while i < ds.len {
         if ds.get(i) == d { out = out + to_str(d) }
         i = i + 1
      }
      d = d - 1
   }
   out
}

;; observed Frobenius cycle types (as strings like "211") over the first `nprimes` good primes
fn galois_cycle_types(list f, int nprimes) list {
   def bigint disc = nf_poly_disc(f)
   def bigint lead = Z(f.get(f.len - 1))
   mut seen = []
   mut p = 3
   mut used = 0
   while used < nprimes {
      p = bigint_to_int(next_prime(Z(p)))
      if disc % Z(p) != Z(0) && lead % Z(p) != Z(0) {
         def key = _type_key(nf_ddf_degrees(f, p))
         if !seen.contains(key) { seen = seen.append(key) }
         used = used + 1
      }
   }
   seen
}

fn _has(list s, str k) bool { s.contains(k) }

;; returns a name such as "S4", "D4", "A5", "F20" (assumes f irreducible over Q)
fn galois_group(list f) str {
   def n = f.len - 1
   def sq = galois_disc_is_square(f)
   if n == 2 { return "C2" }
   if n == 3 {
      if sq { return "C3" }
      return "S3"
   }
   def t = galois_cycle_types(f, 250)
   if n == 4 {
      if _has(t, "31") {
         if _has(t, "211") || _has(t, "4") { return "S4" }
         return "A4"
      }
      if _has(t, "4") {
         if _has(t, "211") { return "D4" }
         return "C4"
      }
      return "V4"
   }
   if n == 5 {
      if _has(t, "311") || _has(t, "32") {
         if _has(t, "2111") || _has(t, "32") || _has(t, "41") { return "S5" }
         return "A5"
      }
      if _has(t, "41") { return "F20" }
      if _has(t, "221") { return "D5" }
      return "C5"
   }
   "unknown"
}
