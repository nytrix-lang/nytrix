;; Keywords: growable vector raw buffer f64 i64 navigation build
;; Growable raw vectors of f64 or i64 used while building navigation data. A vector is a
;; 24-byte header [len, capacity, data ptr]; data is untagged, so builders allocate no
;; Ny objects per element. Free with vec_free; vec_take hands the data block to the caller.
;; References:
;; - core.math.nav.mesh
;; - core.math.nav.build
module core.math.nav.vec(vec_new, vec_free, vec_take, vec_len, vec_data, vec_clear, vec_pushf, vec_pushi, vec_getf, vec_geti, vec_setf, vec_seti, vec_reserve)
use core

fn vec_new(int capacity=64) ptr {
   "An empty vector with room for `capacity` 8-byte elements."
   if capacity < 8 { capacity = 8 }
   def ptr v = malloc(24)
   store64_i(v, 0, 0)
   store64_i(v, capacity, 8)
   store64(v, malloc(8*capacity), 16)
   v
}

fn vec_free(ptr v) {
   "Release the vector and its data."
   if !v { return }
   free(load64(v, 16))
   free(v)
}

fn vec_take(ptr v) ptr {
   "Release the header and return the data block (now owned by the caller; free it with free)."
   def ptr d = load64(v, 16)
   free(v)
   d
}

@inline
fn vec_len(ptr v) int { load64_i(v, 0) }

@inline
fn vec_data(ptr v) ptr { load64(v, 16) }

@inline
fn vec_clear(ptr v) { store64_i(v, 0, 0) }

fn vec_reserve(ptr v, int n) {
   "Make room for at least n elements."
   def int cap = load64_i(v, 8)
   if n <= cap { return }
   mut int nc = cap*2
   if nc < n { nc = n }
   def ptr d = malloc(8*nc)
   memcpy(d, load64(v, 16), 8*load64_i(v, 0))
   free(load64(v, 16))
   store64(v, d, 16)
   store64_i(v, nc, 8)
}

fn vec_pushf(ptr v, f64 x) {
   def int n = load64_i(v, 0)
   if n >= load64_i(v, 8) { vec_reserve(v, n+1) }
   store64_f64(load64(v, 16), x, 8*n)
   store64_i(v, n+1, 0)
}

fn vec_pushi(ptr v, int x) {
   def int n = load64_i(v, 0)
   if n >= load64_i(v, 8) { vec_reserve(v, n+1) }
   store64_i(load64(v, 16), x, 8*n)
   store64_i(v, n+1, 0)
}

@inline
fn vec_getf(ptr v, int i) f64 { load64_f64(load64(v, 16), 8*i) }

@inline
fn vec_geti(ptr v, int i) int { load64_i(load64(v, 16), 8*i) }

@inline
fn vec_setf(ptr v, int i, f64 x) { store64_f64(load64(v, 16), x, 8*i) }

@inline
fn vec_seti(ptr v, int i, int x) { store64_i(load64(v, 16), x, 8*i) }

#main {
   def ptr v = vec_new(8)
   mut int i = 0
   while i < 100 { vec_pushi(v, i*3) i += 1 }
   assert(vec_len(v) == 100 && vec_geti(v, 99) == 297, "vec grow")
   def ptr f = vec_new()
   vec_pushf(f, 1.5)
   assert(vec_getf(f, 0) == 1.5, "vec f64")
   vec_free(v)
   vec_free(f)
   print("✓ core.math.nav.vec self-test passed")
}
