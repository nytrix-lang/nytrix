;; Keywords: hpa* hierarchical pathfinding clusters abstract graph large grid
;; Hierarchical pathfinding (HPA*, Botea, Mueller & Schaeffer 2004) over a core.math.nav.grid.
;; The grid is cut into square clusters. Every maximal open run along a cluster border becomes
;; one entrance (two for runs of 6+ cells), and the entrances of one cluster are joined by
;; their exact in-cluster costs. A query links start and goal into that small abstract graph,
;; searches it, then refines each abstract hop with an A* confined to one cluster.
;; Paths are near-optimal (typically within a few percent) and the search cost grows with the
;; number of clusters crossed, not the number of cells. Call hpa_rebuild after editing the grid.
;;
;;   def h = hpa_new(grid, 16)
;;   def path = hpa_path(h, 0, 0, 511, 511)   ; cell indices, [] when unreachable
;; References:
;; - core.math.nav.grid
;; - etc/docs/learn/navigation.md
module core.math.nav.hpa(hpa_new, hpa_rebuild, hpa_nodes, hpa_edges, hpa_path, hpa_last_cost)
use core
use core.math.nav.grid (grid_width, grid_height, grid_get, grid_diagonal, astar_in, dijkstra_in, cost_to, last_cost, SQRT2, DIAG_NONE)
use core.math.nav.grid as G
use core.math.nav.heap (heap_new, heap_free, heap_clear, heap_size, heap_push, heap_pop)

;; A handle is a list: [grid, cluster size, node cells, adjacency, nodes per cluster, last cost, heap].
;; adjacency[i] is a flat list [neighbour, cost, neighbour, cost, ...].

@inline
fn _cx(int i, int w) int { i-(i/w)*w }

fn hpa_new(ptr g, int cluster=16) list {
   "Build the abstract graph for grid g with square clusters of `cluster` cells."
   if cluster < 4 { cluster = 4 }
   def list h = [g, cluster, [], [], [], -1.0, heap_new(256)]
   hpa_rebuild(h)
}

fn hpa_nodes(list h) int { def list n = h[2]  n.len }

fn hpa_edges(list h) int {
   "Number of directed abstract edges."
   mut int s = 0
   for row in h[3] { def list r = row  s += r.len/2 }
   s
}

fn hpa_last_cost(list h) f64 {
   "Cost of the last hpa_path result (-1 when none)."
   def f64 c = h[5]
   c
}

fn _cluster_of(int x, int y, int c, int cw) int { (y/c)*cw+x/c }

fn _node(ptr ids, list h, int cell, int cl) int {
   def int known = load64_i(ids, 8*cell)
   if known > 0 { return known-1 }
   def list nodes = h[2]
   def int k = nodes.len
   h[2] = nodes.append(cell)
   def list adj = h[3]
   h[3] = adj.append(list(4))
   store64_i(ids, k+1, 8*cell)
   def list per = h[4]
   def list row = per[cl]
   per[cl] = row.append(k)
   k
}

fn _link(list h, int a, int b, f64 cost) {
   def list adj = h[3]
   def list ra = adj[a]
   ;; Keep the cheapest of duplicate links.
   mut int i = 0
   while i < ra.len {
      def int nb = ra[i]
      if nb == b {
         def f64 old = ra[i+1]
         if cost < old { ra[i+1] = cost }
         return
      }
      i += 2
   }
   adj[a] = ra.append(b).append(cost)
}

fn _entrances(list h, ptr ids, int ax, int ay, int bx, int by, int len, int sx, int sy, int c, int cw) {
   ;; Walk a border of `len` cells: side a starts at (ax,ay), side b at (bx,by), step (sx,sy).
   def ptr g = h[0]
   def int w = grid_width(g)
   mut int i = 0
   while i <= len {
      mut bool open = false
      if i < len {
         open = grid_get(g, ax+sx*i, ay+sy*i) != 0 && grid_get(g, bx+sx*i, by+sy*i) != 0
      }
      if open {
         mut int j = i
         while j < len && grid_get(g, ax+sx*j, ay+sy*j) != 0 && grid_get(g, bx+sx*j, by+sy*j) != 0 { j += 1 }
         def int run = j-i
         mut list picks = [i+run/2]
         if run >= 6 { picks = [i, j-1] }
         for pk in picks {
            def int k = pk
            def int pax = ax+sx*k, pay = ay+sy*k, pbx = bx+sx*k, pby = by+sy*k
            def int na = _node(ids, h, pay*w+pax, _cluster_of(pax, pay, c, cw))
            def int nb = _node(ids, h, pby*w+pbx, _cluster_of(pbx, pby, c, cw))
            def f64 cost = float(grid_get(g, pax, pay)+grid_get(g, pbx, pby))*0.5
            _link(h, na, nb, cost)
            _link(h, nb, na, cost)
         }
         i = j
      } else {
         i += 1
      }
   }
}

fn hpa_rebuild(list h) list {
   "Recompute entrances and in-cluster costs from the grid's current cells. Returns h."
   def ptr g = h[0]
   def int c = h[1]
   def int w = grid_width(g), gh = grid_height(g)
   def int cw = (w+c-1)/c, ch = (gh+c-1)/c
   h[2] = []
   h[3] = []
   mut list per = list(cw*ch)
   mut int i = 0
   while i < cw*ch { per = per.append(list(4)) i += 1 }
   h[4] = per
   ;; Cell -> node id + 1 while building (0: no node yet).
   def ptr ids = malloc(8*w*gh)
   memset(ids, 0, 8*w*gh)
   mut int cy = 0
   while cy < ch {
      mut int cx = 0
      while cx < cw {
         def int x0 = cx*c, y0 = cy*c
         def int x1 = x0+c < w ? x0+c : w
         def int y1 = y0+c < gh ? y0+c : gh
         ;; East border.
         if x1 < w { _entrances(h, ids, x1-1, y0, x1, y0, y1-y0, 0, 1, c, cw) }
         ;; South border.
         if y1 < gh { _entrances(h, ids, x0, y1-1, x0, y1, x1-x0, 1, 0, c, cw) }
         cx += 1
      }
      cy += 1
   }
   free(ids)
   ;; Exact costs between the entrances of each cluster.
   def list nodes = h[2]
   mut int k = 0
   while k < cw*ch {
      def list row = per[k]
      if row.len > 1 {
         def int x0 = (k-(k/cw)*cw)*c, y0 = (k/cw)*c
         def int x1 = x0+c < w ? x0+c : w
         def int y1 = y0+c < gh ? y0+c : gh
         for a in row {
            def int na = a
            def int cell = nodes[na]
            dijkstra_in(g, _cx(cell, w), cell/w, x0, y0, x1, y1)
            for b in row {
               def int nb = b
               if nb != na {
                  def int cb = nodes[nb]
                  def f64 d = cost_to(g, cb)
                  if d >= 0.0 { _link(h, na, nb, d) }
               }
            }
         }
      }
      k += 1
   }
   h
}

@inline
fn _oct(int ax, int ay, int bx, int by, bool four) f64 {
   mut int dx = ax-bx, dy = ay-by
   if dx < 0 { dx = -dx }
   if dy < 0 { dy = -dy }
   if four { return float(dx+dy) }
   dx < dy ? float(dy-dx)+SQRT2*float(dx) : float(dx-dy)+SQRT2*float(dy)
}

fn hpa_path(list h, int sx, int sy, int gx, int gy) list {
   "A near-optimal cell path from (sx,sy) to (gx,gy), or [] when the goal is unreachable."
   def ptr g = h[0]
   def int c = h[1]
   def int w = grid_width(g), gh = grid_height(g)
   def int cw = (w+c-1)/c
   h[5] = -1.0
   if grid_get(g, sx, sy) == 0 || grid_get(g, gx, gy) == 0 { return [] }
   def int sc = _cluster_of(sx, sy, c, cw), gc = _cluster_of(gx, gy, c, cw)
   def int sx0 = (sx/c)*c, sy0 = (sy/c)*c, gx0 = (gx/c)*c, gy0 = (gy/c)*c
   def int sx1 = sx0+c < w ? sx0+c : w, sy1 = sy0+c < gh ? sy0+c : gh
   def int gx1 = gx0+c < w ? gx0+c : w, gy1 = gy0+c < gh ? gy0+c : gh
   if sc == gc {
      def list p = astar_in(g, sx, sy, gx, gy, sx0, sy0, sx1, sy1)
      if p.len > 0 { h[5] = last_cost(g) return p }
   }
   def list nodes = h[2]
   def list adj = h[3]
   def list per = h[4]
   def int n = nodes.len
   def int sid = n, tid = n+1
   ;; Start links: in-cluster costs from the start to its cluster's entrances.
   def list srow = per[sc], grow = per[gc]
   mut list s_links = []
   dijkstra_in(g, sx, sy, sx0, sy0, sx1, sy1)
   for a in srow {
      def int na = a
      def f64 d = cost_to(g, nodes[na])
      if d >= 0.0 { s_links = s_links.append(na).append(d) }
   }
   mut list t_cost = list(n)
   mut int i = 0
   while i < n { t_cost = t_cost.append(-1.0) i += 1 }
   dijkstra_in(g, gx, gy, gx0, gy0, gx1, gy1)
   for a in grow {
      def int na = a
      def f64 d = cost_to(g, nodes[na])
      if d >= 0.0 { t_cost[na] = d }
   }
   ;; Abstract A* over entrance nodes plus the start (sid) and goal (tid).
   def bool four = grid_diagonal(g) == DIAG_NONE
   mut list gs = list(n+2), par = list(n+2), done = list(n+2)
   i = 0
   while i < n+2 { gs = gs.append(1e300) par = par.append(-1) done = done.append(false) i += 1 }
   def ptr heap = h[6]
   heap_clear(heap)
   gs[sid] = 0.0
   heap_push(heap, _oct(sx, sy, gx, gy, four), sid)
   mut bool found = false
   while heap_size(heap) > 0 {
      def int cur = heap_pop(heap)
      def bool dn = done[cur]
      if dn { continue }
      done[cur] = true
      if cur == tid { found = true break }
      def f64 gcur = gs[cur]
      mut list links = s_links
      if cur != sid {
         links = adj[cur]
         def f64 tc = t_cost[cur]
         if tc >= 0.0 && gcur+tc < gs[tid] {
            gs[tid] = gcur+tc
            par[tid] = cur
            heap_push(heap, gcur+tc, tid)
         }
      }
      mut int j = 0
      while j < links.len {
         def int nb = links[j]
         def f64 ec = links[j+1]
         j += 2
         def f64 ng = gcur+ec
         def f64 old = gs[nb]
         if ng < old {
            gs[nb] = ng
            par[nb] = cur
            def int cell = nodes[nb]
            heap_push(heap, ng+_oct(_cx(cell, w), cell/w, gx, gy, four), nb)
         }
      }
   }
   if !found { return [] }
   ;; Abstract route, start to goal, as cells.
   mut list route = []
   mut int at = tid
   while at >= 0 {
      if at == tid { route = route.append(gy*w+gx) }
      elif at == sid { route = route.append(sy*w+sx) }
      else { route = route.append(nodes[at]) }
      at = par[at]
   }
   ;; Refine each hop: neighbours across a border are one step, the rest stay in one cluster.
   mut list out = [sy*w+sx]
   mut f64 total = 0.0
   mut int r = route.len-1
   while r > 0 {
      def int a = route[r], b = route[r-1]
      r -= 1
      if a == b { continue }
      def int ax = _cx(a, w), ay = a/w, bx = _cx(b, w), by = b/w
      def int ca = _cluster_of(ax, ay, c, cw), cb = _cluster_of(bx, by, c, cw)
      if ca != cb {
         out = out.append(b)
         total += float(grid_get(g, ax, ay)+grid_get(g, bx, by))*0.5
         continue
      }
      def int x0 = (ax/c)*c, y0 = (ay/c)*c
      def int x1 = x0+c < w ? x0+c : w, y1 = y0+c < gh ? y0+c : gh
      def list seg = astar_in(g, ax, ay, bx, by, x0, y0, x1, y1)
      if seg.len == 0 { return [] }
      total += last_cost(g)
      mut int q = 1
      while q < seg.len {
         def int cell = seg[q]
         out = out.append(cell)
         q += 1
      }
   }
   h[5] = total
   out
}

#main {
   def ptr g = G.grid_new(64, 64)
   G.grid_fill(g, 20, 0, 21, 60, 0)
   G.grid_fill(g, 40, 4, 41, 64, 0)
   def list h = hpa_new(g, 16)
   def list p = hpa_path(h, 0, 0, 63, 63)
   assert(G.path_valid(g, p) && p[0] == 0 && p[p.len-1] == 63*64+63, "hpa path")
   def f64 opt = G.astar(g, 0, 0, 63, 63).len > 0 ? G.last_cost(g) : -1.0
   assert(hpa_last_cost(h) >= opt-1e-9 && hpa_last_cost(h) <= opt*1.2, "hpa near-optimal")
   G.grid_fill(g, 20, 60, 21, 64, 0)
   hpa_rebuild(h)
   assert(hpa_path(h, 0, 0, 63, 63).len == 0, "hpa unreachable after rebuild")
   G.grid_free(g)
   print("✓ core.math.nav.hpa self-test passed")
}
