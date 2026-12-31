;; Keywords: graph search dijkstra a* astar bidirectional greedy best-first shortest path csr
;; Shortest paths on weighted directed graphs with non-negative edge costs.
;; Graphs are stored in compressed sparse rows (built lazily after the last graph_edge), so a
;; search touches only flat untagged arrays. Optional node positions give A* a Euclidean
;; heuristic (scale it with `hw`; costs must then be at least the straight-line distance for
;; optimal results). graph_search runs A* over an implicit graph given by callbacks.
;;
;;   def g = graph_new(4)
;;   graph_link(g, 0, 1, 2.0)  graph_link(g, 1, 3, 2.0)  graph_link(g, 0, 2, 1.0)  graph_link(g, 2, 3, 5.0)
;;   graph_astar(g, 0, 3)          ; [0, 1, 3]; graph_last_cost(g) == 4
;;   graph_dijkstra(g, 0)  graph_dist(g, 3)
;; References:
;; - core.math.nav.heap
;; - core.math.nav.grid
;; - etc/docs/learn/rendering.md
module core.math.nav.graph(graph_new, graph_free, graph_nodes, graph_edges, graph_edge, graph_link, graph_pos, graph_astar, graph_greedy, graph_dijkstra, graph_dist, graph_route, graph_bidirectional, graph_last_cost, graph_last_expanded, graph_search)
use core
use core.math (sqrt)
use core.math.nav.heap (heap_new, heap_free, heap_clear, heap_size, heap_push, heap_pop, heap_top_key)
use core.math.nav.vec (vec_new, vec_free, vec_len, vec_pushf, vec_getf)

;; Header slots.
def int _N = 0
def int _E = 8
def int _BUILT = 16
def int _FS = 24
def int _FT = 32
def int _FC = 40
def int _RS = 48
def int _RT = 56
def int _RC = 64
def int _POS = 72
def int _HASPOS = 80
def int _D = 88
def int _P = 96
def int _O = 104
def int _C = 112
def int _SID = 120
def int _HEAP = 128
def int _D2 = 136
def int _P2 = 144
def int _O2 = 152
def int _C2 = 160
def int _HEAP2 = 168
def int _COST = 176
def int _EXP = 184
def int _HDR = 192

@inline
fn _f(ptr p, int i) f64 { load64_f64(p, 8*i) }

@inline
fn _sf(ptr p, int i, f64 x) { store64_f64(p, x, 8*i) }

@inline
fn _i(ptr p, int i) int { load64_i(p, 8*i) }

@inline
fn _si(ptr p, int i, int x) { store64_i(p, x, 8*i) }

fn _zeros(int n) ptr {
   def ptr p = malloc(8*(n+1))
   memset(p, 0, 8*(n+1))
   p
}

fn graph_new(int n) ptr {
   "A graph with nodes 0..n-1 and no edges. Free with graph_free."
   if n < 1 { n = 1 }
   def ptr g = malloc(_HDR)
   memset(g, 0, _HDR)
   store64_i(g, n, _N)
   store64(g, vec_new(64), _E)
   store64(g, _zeros(3*n), _POS)
   store64(g, _zeros(n), _D) store64(g, _zeros(n), _P) store64(g, _zeros(n), _O) store64(g, _zeros(n), _C)
   store64(g, _zeros(n), _D2) store64(g, _zeros(n), _P2) store64(g, _zeros(n), _O2) store64(g, _zeros(n), _C2)
   store64(g, heap_new(256), _HEAP)
   store64(g, heap_new(256), _HEAP2)
   store64_f64(g, -1.0, _COST)
   g
}

fn _drop_csr(ptr g) {
   if load64_i(g, _BUILT) == 0 { return }
   free(load64(g, _FS)) free(load64(g, _FT)) free(load64(g, _FC))
   free(load64(g, _RS)) free(load64(g, _RT)) free(load64(g, _RC))
   store64_i(g, 0, _BUILT)
}

fn graph_free(ptr g) {
   if !g { return }
   _drop_csr(g)
   vec_free(load64(g, _E))
   free(load64(g, _POS))
   free(load64(g, _D)) free(load64(g, _P)) free(load64(g, _O)) free(load64(g, _C))
   free(load64(g, _D2)) free(load64(g, _P2)) free(load64(g, _O2)) free(load64(g, _C2))
   heap_free(load64(g, _HEAP))
   heap_free(load64(g, _HEAP2))
   free(g)
}

fn graph_nodes(ptr g) int { load64_i(g, _N) }

fn graph_edges(ptr g) int { vec_len(load64(g, _E))/3 }

fn graph_edge(ptr g, int a, int b, f64 cost) {
   "Add a directed edge a -> b with a non-negative cost."
   def int n = load64_i(g, _N)
   if a < 0 || b < 0 || a >= n || b >= n || cost < 0.0 { return }
   def ptr e = load64(g, _E)
   vec_pushf(e, float(a)) vec_pushf(e, float(b)) vec_pushf(e, cost)
   _drop_csr(g)
}

fn graph_link(ptr g, int a, int b, f64 cost) {
   "Add edges both ways between a and b."
   graph_edge(g, a, b, cost)
   graph_edge(g, b, a, cost)
}

fn graph_pos(ptr g, int i, f64 x, f64 y, f64 z=0.0) {
   "Give node i a position; once any node has one, A* uses the straight-line heuristic."
   def ptr p = load64(g, _POS)
   _sf(p, 3*i, x) _sf(p, 3*i+1, y) _sf(p, 3*i+2, z)
   store64_i(g, 1, _HASPOS)
}

fn _csr(ptr g, bool rev, int so, int to, int co) {
   def int n = load64_i(g, _N)
   def ptr e = load64(g, _E)
   def int m = vec_len(e)/3
   def ptr st = _zeros(n+1), tt = _zeros(m), cc = _zeros(m)
   mut int k = 0
   while k < m {
      def int a = int(vec_getf(e, 3*k+(rev ? 1 : 0)))
      _si(st, a+1, _i(st, a+1)+1)
      k += 1
   }
   mut int i = 0
   while i < n { _si(st, i+1, _i(st, i+1)+_i(st, i)) i += 1 }
   def ptr fill = _zeros(n)
   k = 0
   while k < m {
      def int a = int(vec_getf(e, 3*k+(rev ? 1 : 0))), b = int(vec_getf(e, 3*k+(rev ? 0 : 1)))
      def int at = _i(st, a)+_i(fill, a)
      _si(fill, a, _i(fill, a)+1)
      _si(tt, at, b)
      _sf(cc, at, vec_getf(e, 3*k+2))
      k += 1
   }
   free(fill)
   store64(g, st, so) store64(g, tt, to) store64(g, cc, co)
}

fn _build(ptr g) {
   if load64_i(g, _BUILT) != 0 { return }
   _csr(g, false, _FS, _FT, _FC)
   _csr(g, true, _RS, _RT, _RC)
   store64_i(g, 1, _BUILT)
}

@inline
fn _h(ptr g, int a, int b) f64 {
   if load64_i(g, _HASPOS) == 0 { return 0.0 }
   def ptr p = load64(g, _POS)
   def f64 dx = _f(p, 3*a)-_f(p, 3*b), dy = _f(p, 3*a+1)-_f(p, 3*b+1), dz = _f(p, 3*a+2)-_f(p, 3*b+2)
   sqrt(dx*dx+dy*dy+dz*dz)
}

fn _run(ptr g, int s, int t, f64 hw) bool {
   ;; t < 0: full Dijkstra from s.
   _build(g)
   def int n = load64_i(g, _N)
   def ptr fs = load64(g, _FS), ft = load64(g, _FT), fc = load64(g, _FC)
   def ptr d = load64(g, _D), par = load64(g, _P), op = load64(g, _O), sh = load64(g, _C)
   def ptr heap = load64(g, _HEAP)
   def int sid = load64_i(g, _SID)+1
   store64_i(g, sid, _SID)
   store64_f64(g, -1.0, _COST)
   heap_clear(heap)
   if s < 0 || s >= n || t >= n { return false }
   _sf(d, s, 0.0) _si(par, s, -1) _si(op, s, sid)
   heap_push(heap, t >= 0 ? hw*_h(g, s, t) : 0.0, s)
   mut int expanded = 0
   while heap_size(heap) > 0 {
      def int cur = heap_pop(heap)
      if _i(sh, cur) == sid { continue }
      _si(sh, cur, sid)
      expanded += 1
      if cur == t {
         store64_i(g, expanded, _EXP)
         store64_f64(g, _f(d, t), _COST)
         return true
      }
      def f64 gc = _f(d, cur)
      mut int k = _i(fs, cur)
      def int k1 = _i(fs, cur+1)
      while k < k1 {
         def int nb = _i(ft, k)
         def f64 ng = gc+_f(fc, k)
         k += 1
         if _i(sh, nb) == sid { continue }
         if _i(op, nb) == sid && _f(d, nb) <= ng { continue }
         _si(op, nb, sid)
         _sf(d, nb, ng)
         _si(par, nb, cur)
         heap_push(heap, t >= 0 ? ng+hw*_h(g, nb, t) : ng, nb)
      }
   }
   store64_i(g, expanded, _EXP)
   t < 0
}

fn _chain(ptr par, int t) list {
   mut list rev = []
   mut int at = t
   while at >= 0 { rev = rev.append(at) at = _i(par, at) }
   mut list out = list(rev.len)
   mut int i = rev.len-1
   while i >= 0 { def int v = rev[i]  out = out.append(v) i -= 1 }
   out
}

fn graph_astar(ptr g, int s, int t, f64 hw=1.0) list {
   "Nodes from s to t on a cheapest path ([] when unreachable). Without positions this is
   Dijkstra stopped at t ; with positions, A* with hw times the straight-line distance."
   if !_run(g, s, t, hw) { return [] }
   _chain(load64(g, _P), t)
}

fn graph_greedy(ptr g, int s, int t) list {
   "Greedy best-first search: follows the heuristic almost exclusively. Fast, not optimal."
   graph_astar(g, s, t, 1e6)
}

fn graph_dijkstra(ptr g, int s) {
   "Costs from s to every node; read them with graph_dist and graph_route."
   _run(g, s, -1, 0.0)
}

fn graph_dist(ptr g, int i) f64 {
   "Cost from the last graph_dijkstra source to i, or -1 when unreachable."
   if _i(load64(g, _C), i) != load64_i(g, _SID) { return -1.0 }
   _f(load64(g, _D), i)
}

fn graph_route(ptr g, int i) list {
   "Nodes from the last graph_dijkstra source to i, or []."
   if graph_dist(g, i) < 0.0 { return [] }
   _chain(load64(g, _P), i)
}

fn graph_last_cost(ptr g) f64 { load64_f64(g, _COST) }

fn graph_last_expanded(ptr g) int { load64_i(g, _EXP) }

fn graph_bidirectional(ptr g, int s, int t) list {
   "Bidirectional Dijkstra: grows a search from each end and stops when their frontiers'
   minimum keys sum past the best meeting cost. Usually settles far fewer nodes than one-way
   Dijkstra when no heuristic is available."
   _build(g)
   def int n = load64_i(g, _N)
   store64_f64(g, -1.0, _COST)
   if s < 0 || t < 0 || s >= n || t >= n { return [] }
   if s == t { store64_f64(g, 0.0, _COST) return [s] }
   def int sid = load64_i(g, _SID)+1
   store64_i(g, sid, _SID)
   def ptr d1 = load64(g, _D), p1 = load64(g, _P), o1 = load64(g, _O), c1 = load64(g, _C), h1 = load64(g, _HEAP)
   def ptr d2 = load64(g, _D2), p2 = load64(g, _P2), o2 = load64(g, _O2), c2 = load64(g, _C2), h2 = load64(g, _HEAP2)
   heap_clear(h1)
   heap_clear(h2)
   _sf(d1, s, 0.0) _si(p1, s, -1) _si(o1, s, sid)
   _sf(d2, t, 0.0) _si(p2, t, -1) _si(o2, t, sid)
   heap_push(h1, 0.0, s)
   heap_push(h2, 0.0, t)
   mut f64 best = 1e300
   mut int meet = -1
   mut int expanded = 0
   while heap_size(h1) > 0 && heap_size(h2) > 0 {
      def f64 k1 = heap_top_key(h1), k2 = heap_top_key(h2)
      if k1+k2 >= best { break }
      def bool fwd = k1 <= k2
      def ptr d = fwd ? d1 : d2
      def ptr pp = fwd ? p1 : p2
      def ptr op = fwd ? o1 : o2
      def ptr sh = fwd ? c1 : c2
      def ptr hp = fwd ? h1 : h2
      def ptr od = fwd ? d2 : d1
      def ptr oo = fwd ? o2 : o1
      def ptr st = load64(g, fwd ? _FS : _RS), tt = load64(g, fwd ? _FT : _RT), cc = load64(g, fwd ? _FC : _RC)
      def int cur = heap_pop(hp)
      if _i(sh, cur) == sid { continue }
      _si(sh, cur, sid)
      expanded += 1
      def f64 gc = _f(d, cur)
      mut int k = _i(st, cur)
      def int ke = _i(st, cur+1)
      while k < ke {
         def int nb = _i(tt, k)
         def f64 ng = gc+_f(cc, k)
         k += 1
         if !(_i(op, nb) == sid && _f(d, nb) <= ng) {
            _si(op, nb, sid)
            _sf(d, nb, ng)
            _si(pp, nb, cur)
            heap_push(hp, ng, nb)
         }
         if _i(oo, nb) == sid {
            def f64 tot = _f(d, nb)+_f(od, nb)
            if tot < best { best = tot meet = nb }
         }
      }
   }
   store64_i(g, expanded, _EXP)
   if meet < 0 { return [] }
   store64_f64(g, best, _COST)
   mut list out = _chain(p1, meet)
   mut int at = _i(p2, meet)
   while at >= 0 { out = out.append(at) at = _i(p2, at) }
   out
}

@effects(all)
fn graph_search(int n, int s, int t, any neighbors, any heuristic=0, f64 hw=1.0) list {
   "A* over an implicit graph of nodes 0..n-1. neighbors(node) returns a flat list
   [next, cost, next, cost, ...] ; heuristic(node) returns an admissible estimate to t (omit
   for Dijkstra). Returns [path nodes..., cost] or [] when t is unreachable."
   if s < 0 || t < 0 || s >= n || t >= n { return [] }
   def ptr d = _zeros(n), par = _zeros(n), st = _zeros(n)
   ;; st: 0 unseen, 1 open, 2 closed.
   def ptr heap = heap_new(64)
   _sf(d, s, 0.0) _si(par, s, -1) _si(st, s, 1)
   mut f64 h0 = 0.0
   if heuristic { def f64 hv = heuristic(s)  h0 = hv }
   heap_push(heap, hw*h0, s)
   mut bool found = false
   while heap_size(heap) > 0 {
      def int cur = heap_pop(heap)
      if _i(st, cur) == 2 { continue }
      _si(st, cur, 2)
      if cur == t { found = true break }
      def f64 gc = _f(d, cur)
      def list nb = neighbors(cur)
      mut int k = 0
      while k+1 < nb.len {
         def int v = nb[k]
         def f64 c = nb[k+1]
         k += 2
         if v < 0 || v >= n || _i(st, v) == 2 { continue }
         def f64 ng = gc+c
         if _i(st, v) == 1 && _f(d, v) <= ng { continue }
         _si(st, v, 1)
         _sf(d, v, ng)
         _si(par, v, cur)
         mut f64 hv = 0.0
         if heuristic { def f64 hh = heuristic(v)  hv = hh }
         heap_push(heap, ng+hw*hv, v)
      }
   }
   mut list out = []
   if found {
      out = _chain(par, t)
      def f64 cost = _f(d, t)
      out = out.append(cost)
   }
   free(d) free(par) free(st)
   heap_free(heap)
   out
}

#main {
   def ptr g = graph_new(5)
   graph_link(g, 0, 1, 2.0)
   graph_link(g, 1, 3, 2.0)
   graph_link(g, 0, 2, 1.0)
   graph_link(g, 2, 3, 5.0)
   graph_edge(g, 3, 4, 1.0)
   def list p = graph_astar(g, 0, 4)
   assert(p.len == 4 && graph_last_cost(g) == 5.0, "astar")
   def list q = graph_bidirectional(g, 0, 4)
   assert(q.len == 4 && graph_last_cost(g) == 5.0, "bidirectional")
   graph_dijkstra(g, 4)
   assert(graph_dist(g, 0) == -1.0, "directed edge only one way")
   graph_dijkstra(g, 0)
   assert(graph_dist(g, 3) == 4.0 && graph_route(g, 3).len == 3, "dijkstra")
   graph_free(g)
   ;; A ring of 10 nodes, costs 1 forward and 3 backward.
   def ring = fn(any v) any {
      def int i = v
      [(i+1)%10, 1.0, (i+9)%10, 3.0]
   }
   def list r = graph_search(10, 0, 8, ring)
   def f64 rc = r[r.len-1]
   assert(rc == 6.0, "implicit search takes the cheap way round")
   print("✓ core.math.nav.graph self-test passed")
}
