;; Keywords: heap priority queue binary min-heap pathfinding open list
;; A binary min-heap of (f64 key, int id) pairs in raw memory, used as the open list of
;; every search in core.math.nav. Decrease-key is lazy: push the id again with the lower key
;; and skip stale pops (the search compares the popped key with its own g/f table). This
;; is faster than an indexed heap for grid and mesh searches and needs no position table.
;; Layout: one header block [count, capacity, keys ptr, ids ptr]; keys are f64, ids i64.
;; References:
;; - core.math.nav.grid
;; - core.math.nav.graph
;; - core.math.nav.mesh
module core.math.nav.heap(heap_new, heap_free, heap_clear, heap_size, heap_push, heap_pop, heap_top_key, heap_top_id)
use core

fn heap_new(int capacity=256) ptr {
   "A new empty heap with room for `capacity` entries (it grows on demand). Free with heap_free."
   if capacity < 16 { capacity = 16 }
   def ptr h = malloc(32)
   store64_i(h, 0, 0)
   store64_i(h, capacity, 8)
   store64(h, malloc(8*capacity), 16)
   store64(h, malloc(8*capacity), 24)
   h
}

fn heap_free(ptr h) {
   "Release a heap made by heap_new."
   if !h { return }
   free(load64(h, 16))
   free(load64(h, 24))
   free(h)
}

@inline
fn heap_clear(ptr h) { store64_i(h, 0, 0) }

@inline
fn heap_size(ptr h) int { load64_i(h, 0) }

fn _grow(ptr h) {
   def int cap = load64_i(h, 8)
   def int ncap = cap*2
   def ptr k = malloc(8*ncap), d = malloc(8*ncap)
   memcpy(k, load64(h, 16), 8*cap)
   memcpy(d, load64(h, 24), 8*cap)
   free(load64(h, 16))
   free(load64(h, 24))
   store64(h, k, 16)
   store64(h, d, 24)
   store64_i(h, ncap, 8)
}

fn heap_push(ptr h, f64 key, int id) {
   "Insert `id` with priority `key` (smaller pops first)."
   mut int n = load64_i(h, 0)
   if n >= load64_i(h, 8) { _grow(h) }
   def ptr keys = load64(h, 16), ids = load64(h, 24)
   ;; Sift up with a hole instead of swaps.
   mut int i = n
   while i > 0 {
      def int p = (i-1) >> 1
      def f64 pk = load64_f64(keys, 8*p)
      if pk <= key { break }
      store64_f64(keys, pk, 8*i)
      store64_i(ids, load64_i(ids, 8*p), 8*i)
      i = p
   }
   store64_f64(keys, key, 8*i)
   store64_i(ids, id, 8*i)
   store64_i(h, n+1, 0)
}

@inline
fn heap_top_key(ptr h) f64 { load64_f64(load64(h, 16), 0) }

@inline
fn heap_top_id(ptr h) int { load64_i(load64(h, 24), 0) }

fn heap_pop(ptr h) int {
   "Remove the smallest entry and return its id (-1 when empty). Read heap_top_key first for its key."
   def int n = load64_i(h, 0)
   if n <= 0 { return -1 }
   def ptr keys = load64(h, 16), ids = load64(h, 24)
   def int top = load64_i(ids, 0)
   def int m = n-1
   store64_i(h, m, 0)
   if m == 0 { return top }
   def f64 key = load64_f64(keys, 8*m)
   def int id = load64_i(ids, 8*m)
   mut int i = 0
   while true {
      mut int c = 2*i+1
      if c >= m { break }
      mut f64 ck = load64_f64(keys, 8*c)
      if c+1 < m {
         def f64 rk = load64_f64(keys, 8*(c+1))
         if rk < ck { c += 1 ck = rk }
      }
      if key <= ck { break }
      store64_f64(keys, ck, 8*i)
      store64_i(ids, load64_i(ids, 8*c), 8*i)
      i = c
   }
   store64_f64(keys, key, 8*i)
   store64_i(ids, id, 8*i)
   top
}

#main {
   def ptr h = heap_new(16)
   mut int i = 0
   ;; A scrambled sequence must pop back sorted, across several growths.
   while i < 1000 {
      heap_push(h, float((i*7919) % 1000), (i*7919) % 1000)
      i += 1
   }
   assert(heap_size(h) == 1000, "heap size")
   mut f64 last = -1.0
   mut int n = 0
   while heap_size(h) > 0 {
      def f64 k = heap_top_key(h)
      def int id = heap_pop(h)
      assert(k >= last, "heap order")
      assert(int(k) == id, "heap payload")
      last = k
      n += 1
   }
   assert(n == 1000 && heap_pop(h) == -1, "heap drain")
   heap_free(h)
   print("✓ core.math.nav.heap self-test passed")
}
