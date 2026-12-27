;; Keywords: pathfinding grid astar a* dijkstra jump point search jps flow field line of sight smoothing
;; Grid pathfinding on a weighted occupancy grid stored in raw memory.
;; Each cell holds a weight byte: 0 is blocked, 1..255 multiplies the cost of moving through it.
;; Moving from cell a to a neighbour b costs len*(w(a)+w(b))/2, where len is 1 for orthogonal
;; and sqrt(2) for diagonal steps. Diagonal moves follow the grid's corner rule:
;;   DIAG_NONE     4-connected only
;;   DIAG_SAFE     8-connected; a diagonal needs both orthogonal cells free (no corner cutting, default)
;;   DIAG_ONE      8-connected; a diagonal needs at least one orthogonal cell free
;;   DIAG_ALWAYS   8-connected; diagonals ignore the orthogonal cells
;; Searches reuse per-grid scratch tables stamped with a search id, so a query allocates only
;; its result list. Cells are addressed as index = y*width + x.
;;
;;   def g = grid_new(64, 64)
;;   grid_fill(g, 10, 0, 11, 50, 0)          ; a wall
;;   def path = astar(g, 0, 0, 63, 63)       ; [] when unreachable
;;   def ways = smooth(g, path)              ; string-pulled waypoints
;;   def fast = jps(g, 0, 0, 63, 63)         ; same cost on uniform grids, far fewer expansions
;;   def ff = flow_new(g)  flow_build(ff, [grid_index(g, 63, 63)])  flow_next(ff, 5, 5)
;; References:
;; - core.math.nav.heap
;; - core.math.nav.hpa
;; - etc/docs/learn/navigation.md
module core.math.nav.grid(DIAG_NONE, DIAG_SAFE, DIAG_ONE, DIAG_ALWAYS, SQRT2, grid_new, grid_free, grid_width, grid_height, grid_index, grid_set, grid_get, grid_fill, grid_walkable, grid_set_diagonal, grid_diagonal, can_step, astar, astar_in, dijkstra_in, cost_to, last_cost, last_expanded, jps, line_of_sight, smooth, path_cost, path_length, path_valid, flow_new, flow_free, flow_build, flow_cost, flow_next, flow_dir)
use core
use core.math (sqrt, abs)
use core.math.nav.heap (heap_new, heap_free, heap_clear, heap_size, heap_push, heap_pop, heap_top_key)

def int DIAG_NONE = 0
def int DIAG_SAFE = 1
def int DIAG_ONE = 2
def int DIAG_ALWAYS = 3
def f64 SQRT2 = 1.4142135623730951
def f64 _INF = 1e300

;; Header slots (8 bytes each).
def int _W = 0
def int _H = 8
def int _CELLS = 16
def int _DIAG = 24
def int _G = 32
def int _PAR = 40
def int _OPEN = 48
def int _SHUT = 56
def int _SID = 64
def int _HEAP = 72
def int _COST = 80
def int _EXP = 88

fn grid_new(int width, int height, int fill=1) ptr {
   "A width x height grid with every cell set to weight `fill` (1 = free, 0 = blocked). Free with grid_free."
   if width < 1 || height < 1 { return 0 }
   def int n = width*height
   def ptr g = malloc(96)
   store64_i(g, width, _W)
   store64_i(g, height, _H)
   def ptr cells = malloc(n)
   memset(cells, fill & 255, n)
   store64(g, cells, _CELLS)
   store64_i(g, DIAG_SAFE, _DIAG)
   store64(g, malloc(8*n), _G)
   store64(g, malloc(8*n), _PAR)
   def ptr o = malloc(8*n), s = malloc(8*n)
   memset(o, 0, 8*n)
   memset(s, 0, 8*n)
   store64(g, o, _OPEN)
   store64(g, s, _SHUT)
   store64_i(g, 0, _SID)
   store64(g, heap_new(1024), _HEAP)
   store64_f64(g, 0.0, _COST)
   store64_i(g, 0, _EXP)
   g
}

fn grid_free(ptr g) {
   "Release a grid made by grid_new."
   if !g { return }
   free(load64(g, _CELLS)) free(load64(g, _G)) free(load64(g, _PAR))
   free(load64(g, _OPEN)) free(load64(g, _SHUT))
   heap_free(load64(g, _HEAP))
   free(g)
}

@inline
fn grid_width(ptr g) int { load64_i(g, _W) }

@inline
fn grid_height(ptr g) int { load64_i(g, _H) }

@inline
fn grid_index(ptr g, int x, int y) int { y*load64_i(g, _W)+x }

fn grid_set(ptr g, int x, int y, int weight) {
   "Set one cell's weight (0 blocks it). Out-of-range cells are ignored."
   if x < 0 || y < 0 || x >= load64_i(g, _W) || y >= load64_i(g, _H) { return }
   store8(load64(g, _CELLS), weight & 255, y*load64_i(g, _W)+x)
}

fn grid_get(ptr g, int x, int y) int {
   "A cell's weight; 0 for blocked and out-of-range cells."
   if x < 0 || y < 0 || x >= load64_i(g, _W) || y >= load64_i(g, _H) { return 0 }
   load8(load64(g, _CELLS), y*load64_i(g, _W)+x)
}

fn grid_fill(ptr g, int x0, int y0, int x1, int y1, int weight) {
   "Set every cell in the half-open rectangle [x0,x1) x [y0,y1) (clipped to the grid)."
   def int w = load64_i(g, _W), h = load64_i(g, _H)
   if x0 < 0 { x0 = 0 }
   if y0 < 0 { y0 = 0 }
   if x1 > w { x1 = w }
   if y1 > h { y1 = h }
   if x1 <= x0 { return }
   def ptr cells = load64(g, _CELLS)
   mut int y = y0
   while y < y1 {
      memset(cells+y*w+x0, weight & 255, x1-x0)
      y += 1
   }
}

@inline
fn grid_walkable(ptr g, int x, int y) bool { grid_get(g, x, y) != 0 }

fn grid_set_diagonal(ptr g, int mode) {
   "Choose the corner rule: DIAG_NONE, DIAG_SAFE (default), DIAG_ONE or DIAG_ALWAYS."
   if mode < 0 || mode > 3 { mode = DIAG_SAFE }
   store64_i(g, mode, _DIAG)
}

@inline
fn grid_diagonal(ptr g) int { load64_i(g, _DIAG) }

@inline
fn last_cost(ptr g) f64 {
   "Cost of the most recent astar/jps result (-1 when it found no path)."
   load64_f64(g, _COST)
}

@inline
fn last_expanded(ptr g) int {
   "Nodes closed by the most recent search (a work measure for benchmarks)."
   load64_i(g, _EXP)
}

;; Column of a cell index. Spelled without % on purpose: a std-module lowering bug turns
;; `b % w` into `b / w` when both are taken of list-sourced ints (see the nav CHANGELOG note).
@inline
fn _cx(int i, int w) int { i-(i/w)*w }

@inline
fn _walk(ptr cells, int w, int h, int x, int y) bool {
   x >= 0 && y >= 0 && x < w && y < h && load8(cells, y*w+x) != 0
}

fn can_step(ptr g, int x, int y, int dx, int dy) bool {
   "Whether one move from (x,y) by (dx,dy) (each -1..1) is allowed by walls and the corner rule."
   def int w = load64_i(g, _W), h = load64_i(g, _H)
   def ptr cells = load64(g, _CELLS)
   if !_walk(cells, w, h, x, y) || !_walk(cells, w, h, x+dx, y+dy) { return false }
   if dx == 0 || dy == 0 { return dx != 0 || dy != 0 }
   def int mode = load64_i(g, _DIAG)
   if mode == DIAG_NONE { return false }
   if mode == DIAG_ALWAYS { return true }
   def bool a = _walk(cells, w, h, x+dx, y), b = _walk(cells, w, h, x, y+dy)
   mode == DIAG_SAFE ? a && b : a || b
}

@inline
fn _ddx(int d) int { d == 0 || d == 4 || d == 6 ? 1 : (d == 1 || d == 5 || d == 7 ? -1 : 0) }

@inline
fn _ddy(int d) int { d == 2 || d == 4 || d == 5 ? 1 : (d == 3 || d == 6 || d == 7 ? -1 : 0) }

@inline
fn _octile(int dx, int dy, int mode) f64 {
   def int ax = dx < 0 ? -dx : dx
   def int ay = dy < 0 ? -dy : dy
   if mode == DIAG_NONE { return float(ax+ay) }
   ax < ay ? float(ay-ax)+SQRT2*float(ax) : float(ax-ay)+SQRT2*float(ay)
}

;; The shared search core. Searches the rectangle [x0,x1) x [y0,y1). goal < 0 runs a full
;; Dijkstra over the rectangle; otherwise weighted A* (hw scales the heuristic; 1 = optimal).
;; Results stay readable through cost_to and the parent table until the next search.
fn _search(ptr g, int start, int goal, f64 hw, int x0, int y0, int x1, int y1) bool {
   def int w = load64_i(g, _W), h = load64_i(g, _H)
   def ptr cells = load64(g, _CELLS), gb = load64(g, _G), par = load64(g, _PAR)
   def ptr seen = load64(g, _OPEN), shut = load64(g, _SHUT), heap = load64(g, _HEAP)
   def int mode = load64_i(g, _DIAG)
   def int sid = load64_i(g, _SID)+1
   store64_i(g, sid, _SID)
   store64_i(g, 0, _EXP)
   heap_clear(heap)
   def int sx = _cx(start, w), sy = start / w
   if sx < x0 || sy < y0 || sx >= x1 || sy >= y1 || load8(cells, start) == 0 { return false }
   def int gx = goal >= 0 ? _cx(goal, w) : 0, gy = goal >= 0 ? goal / w : 0
   if goal >= 0 && (gx < x0 || gy < y0 || gx >= x1 || gy >= y1 || load8(cells, goal) == 0) { return false }
   def int nd = mode == DIAG_NONE ? 4 : 8
   store64_f64(gb, 0.0, 8*start)
   store64_i(par, -1, 8*start)
   store64_i(seen, sid, 8*start)
   heap_push(heap, goal >= 0 ? hw*_octile(gx-sx, gy-sy, mode) : 0.0, start)
   mut int expanded = 0
   while heap_size(heap) > 0 {
      def int cur = heap_pop(heap)
      if load64_i(shut, 8*cur) == sid { continue }
      store64_i(shut, sid, 8*cur)
      expanded += 1
      if cur == goal {
         store64_i(g, expanded, _EXP)
         return true
      }
      def int cx = _cx(cur, w), cy = cur / w
      def f64 gc = load64_f64(gb, 8*cur)
      def int wc = load8(cells, cur)
      mut int d = 0
      while d < nd {
         def int dx = _ddx(d), dy = _ddy(d)
         d += 1
         def int nx = cx+dx, ny = cy+dy
         if nx < x0 || ny < y0 || nx >= x1 || ny >= y1 { continue }
         def int nb = ny*w+nx
         def int wn = load8(cells, nb)
         if wn == 0 { continue }
         mut f64 len = 1.0
         if dx != 0 && dy != 0 {
            if mode != DIAG_ALWAYS {
               ;; Corner cells may lie outside the search rectangle; judge them on the grid.
               def bool a = _walk(cells, w, h, cx+dx, cy), b = _walk(cells, w, h, cx, cy+dy)
               if mode == DIAG_SAFE ? !(a && b) : !(a || b) { continue }
            }
            len = SQRT2
         }
         if load64_i(shut, 8*nb) == sid { continue }
         def f64 ng = gc+len*float(wc+wn)*0.5
         if load64_i(seen, 8*nb) == sid && load64_f64(gb, 8*nb) <= ng { continue }
         store64_i(seen, sid, 8*nb)
         store64_f64(gb, ng, 8*nb)
         store64_i(par, cur, 8*nb)
         heap_push(heap, goal >= 0 ? ng+hw*_octile(gx-nx, gy-ny, mode) : ng, nb)
      }
   }
   store64_i(g, expanded, _EXP)
   false
}

fn _trace(ptr g, int goal) list {
   def ptr par = load64(g, _PAR)
   mut list rev = []
   mut int at = goal
   while at >= 0 {
      rev = rev.append(at)
      at = load64_i(par, 8*at)
   }
   mut list out = list(rev.len)
   mut int i = rev.len-1
   while i >= 0 {
      def int c = rev[i]
      out = out.append(c)
      i -= 1
   }
   out
}

fn astar_in(ptr g, int sx, int sy, int gx, int gy, int x0, int y0, int x1, int y1, f64 hw=1.0) list {
   "A* restricted to the rectangle [x0,x1) x [y0,y1). Returns cell indices start..goal, or []."
   def int w = load64_i(g, _W)
   if _search(g, sy*w+sx, gy*w+gx, hw, x0, y0, x1, y1) {
      store64_f64(g, load64_f64(load64(g, _G), 8*(gy*w+gx)), _COST)
      return _trace(g, gy*w+gx)
   }
   store64_f64(g, -1.0, _COST)
   []
}

fn astar(ptr g, int sx, int sy, int gx, int gy, f64 hw=1.0) list {
   "Optimal A* from (sx,sy) to (gx,gy) with the octile heuristic. hw > 1 trades optimality for
   speed (weighted A*; the cost is at most hw times the optimum); a huge hw is greedy best-first.
   Returns the cell indices from start to goal, or [] when the goal is unreachable or blocked."
   astar_in(g, sx, sy, gx, gy, 0, 0, load64_i(g, _W), load64_i(g, _H), hw)
}

fn dijkstra_in(ptr g, int sx, int sy, int x0, int y0, int x1, int y1) bool {
   "Single-source costs from (sx,sy) over the rectangle; read them with cost_to until the next search."
   _search(g, sy*load64_i(g, _W)+sx, -1, 0.0, x0, y0, x1, y1)
}

fn cost_to(ptr g, int idx) f64 {
   "Cost to cell idx found by the last search, or -1 if it was not reached."
   if load64_i(load64(g, _SHUT), 8*idx) != load64_i(g, _SID) { return -1.0 }
   load64_f64(load64(g, _G), 8*idx)
}

;; ---------------------------------------------------------------------------------------
;; Jump Point Search (Harabor & Grastien 2011), variant without corner cutting.
;; Valid on uniform-cost grids under DIAG_SAFE: every walkable cell costs 1 here.

@inline
fn _jump_x(ptr cells, int w, int h, int x, int y, int dx, int goal) int {
   mut int cx = x
   while true {
      if !_walk(cells, w, h, cx, y) { return -1 }
      def int idx = y*w+cx
      if idx == goal { return idx }
      if (_walk(cells, w, h, cx, y-1) && !_walk(cells, w, h, cx-dx, y-1)) ||
         (_walk(cells, w, h, cx, y+1) && !_walk(cells, w, h, cx-dx, y+1)) { return idx }
      cx += dx
   }
   -1
}

@inline
fn _jump_y(ptr cells, int w, int h, int x, int y, int dy, int goal) int {
   mut int cy = y
   while true {
      if !_walk(cells, w, h, x, cy) { return -1 }
      def int idx = cy*w+x
      if idx == goal { return idx }
      if (_walk(cells, w, h, x-1, cy) && !_walk(cells, w, h, x-1, cy-dy)) ||
         (_walk(cells, w, h, x+1, cy) && !_walk(cells, w, h, x+1, cy-dy)) { return idx }
      cy += dy
   }
   -1
}

fn _jump(ptr cells, int w, int h, int x, int y, int dx, int dy, int goal) int {
   if dy == 0 { return _jump_x(cells, w, h, x, y, dx, goal) }
   if dx == 0 { return _jump_y(cells, w, h, x, y, dy, goal) }
   mut int cx = x, cy = y
   while true {
      if !_walk(cells, w, h, cx, cy) { return -1 }
      def int idx = cy*w+cx
      if idx == goal { return idx }
      if _jump_x(cells, w, h, cx+dx, cy, dx, goal) >= 0 || _jump_y(cells, w, h, cx, cy+dy, dy, goal) >= 0 { return idx }
      if !(_walk(cells, w, h, cx+dx, cy) && _walk(cells, w, h, cx, cy+dy)) { return -1 }
      cx += dx
      cy += dy
   }
   -1
}

fn _jps_push(ptr g, ptr heap, int sid, int cur, f64 gc, int jp, int gx, int gy) {
   if jp < 0 { return }
   def int w = load64_i(g, _W)
   def ptr gb = load64(g, _G), seen = load64(g, _OPEN), shut = load64(g, _SHUT)
   if load64_i(shut, 8*jp) == sid { return }
   def int jx = _cx(jp, w), jy = jp / w
   def f64 ng = gc+_octile(jx-_cx(cur, w), jy-cur / w, DIAG_SAFE)
   if load64_i(seen, 8*jp) == sid && load64_f64(gb, 8*jp) <= ng { return }
   store64_i(seen, sid, 8*jp)
   store64_f64(gb, ng, 8*jp)
   store64_i(load64(g, _PAR), cur, 8*jp)
   heap_push(heap, ng+_octile(gx-jx, gy-jy, DIAG_SAFE), jp)
}

fn jps(ptr g, int sx, int sy, int gx, int gy) list {
   "Jump Point Search: the same optimal paths as astar on uniform-cost grids (weights are
   treated as 1) with far fewer expansions. Needs DIAG_SAFE; other corner rules fall back to
   astar. Returns every cell from start to goal, or []."
   if load64_i(g, _DIAG) != DIAG_SAFE { return astar(g, sx, sy, gx, gy) }
   def int w = load64_i(g, _W), h = load64_i(g, _H)
   def ptr cells = load64(g, _CELLS), gb = load64(g, _G), par = load64(g, _PAR)
   def ptr seen = load64(g, _OPEN), shut = load64(g, _SHUT), heap = load64(g, _HEAP)
   def int sid = load64_i(g, _SID)+1
   store64_i(g, sid, _SID)
   store64_f64(g, -1.0, _COST)
   heap_clear(heap)
   if !_walk(cells, w, h, sx, sy) || !_walk(cells, w, h, gx, gy) { return [] }
   def int start = sy*w+sx, goal = gy*w+gx
   store64_f64(gb, 0.0, 8*start)
   store64_i(par, -1, 8*start)
   store64_i(seen, sid, 8*start)
   heap_push(heap, _octile(gx-sx, gy-sy, DIAG_SAFE), start)
   mut int expanded = 0
   mut bool found = false
   while heap_size(heap) > 0 {
      def int cur = heap_pop(heap)
      if load64_i(shut, 8*cur) == sid { continue }
      store64_i(shut, sid, 8*cur)
      expanded += 1
      if cur == goal { found = true break }
      def int x = _cx(cur, w), y = cur / w
      def f64 gc = load64_f64(gb, 8*cur)
      def int p = load64_i(par, 8*cur)
      if p < 0 {
         mut int d = 0
         while d < 8 {
            def int dx = _ddx(d), dy = _ddy(d)
            d += 1
            if dx != 0 && dy != 0 && !(_walk(cells, w, h, x+dx, y) && _walk(cells, w, h, x, y+dy)) { continue }
            _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x+dx, y+dy, dx, dy, goal), gx, gy)
         }
         continue
      }
      def int px = _cx(p, w), py = p / w
      def int dx = x > px ? 1 : (x < px ? -1 : 0)
      def int dy = y > py ? 1 : (y < py ? -1 : 0)
      if dx != 0 && dy != 0 {
         def bool wy = _walk(cells, w, h, x, y+dy), wx = _walk(cells, w, h, x+dx, y)
         if wy { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x, y+dy, 0, dy, goal), gx, gy) }
         if wx { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x+dx, y, dx, 0, goal), gx, gy) }
         if wx && wy { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x+dx, y+dy, dx, dy, goal), gx, gy) }
      } elif dx != 0 {
         def bool nxt = _walk(cells, w, h, x+dx, y)
         def bool up = _walk(cells, w, h, x, y+1), dn = _walk(cells, w, h, x, y-1)
         if nxt {
            _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x+dx, y, dx, 0, goal), gx, gy)
            if up { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x+dx, y+1, dx, 1, goal), gx, gy) }
            if dn { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x+dx, y-1, dx, -1, goal), gx, gy) }
         }
         if up { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x, y+1, 0, 1, goal), gx, gy) }
         if dn { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x, y-1, 0, -1, goal), gx, gy) }
      } else {
         def bool nxt = _walk(cells, w, h, x, y+dy)
         def bool rt = _walk(cells, w, h, x+1, y), lf = _walk(cells, w, h, x-1, y)
         if nxt {
            _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x, y+dy, 0, dy, goal), gx, gy)
            if rt { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x+1, y+dy, 1, dy, goal), gx, gy) }
            if lf { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x-1, y+dy, -1, dy, goal), gx, gy) }
         }
         if rt { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x+1, y, 1, 0, goal), gx, gy) }
         if lf { _jps_push(g, heap, sid, cur, gc, _jump(cells, w, h, x-1, y, -1, 0, goal), gx, gy) }
      }
   }
   store64_i(g, expanded, _EXP)
   if !found { return [] }
   store64_f64(g, load64_f64(gb, 8*goal), _COST)
   ;; Expand the jump points into every cell they skip.
   def list jumps = _trace(g, goal)
   mut list out = [start]
   mut int i = 1
   while i < jumps.len {
      def int a = jumps[i-1], b = jumps[i]
      def int ax = _cx(a, w), ay = a / w, bx = _cx(b, w), by = b / w
      def int dx = bx > ax ? 1 : (bx < ax ? -1 : 0), dy = by > ay ? 1 : (by < ay ? -1 : 0)
      mut int cx = ax, cy = ay
      while cx != bx || cy != by {
         cx += dx
         cy += dy
         out = out.append(cy*w+cx)
      }
      i += 1
   }
   out
}

;; ---------------------------------------------------------------------------------------
;; Line of sight and string pulling.

fn line_of_sight(ptr g, int x0, int y0, int x1, int y1) bool {
   "Whether the segment between the centres of two cells crosses only walkable cells. A segment
   through a cell corner needs both cells beside the corner free, so agents never squeeze
   between diagonal blockers (DIAG_ONE needs one of them, DIAG_ALWAYS neither)."
   def int w = load64_i(g, _W), h = load64_i(g, _H)
   def int mode = load64_i(g, _DIAG)
   def ptr cells = load64(g, _CELLS)
   if !_walk(cells, w, h, x0, y0) || !_walk(cells, w, h, x1, y1) { return false }
   def int dx = x1-x0, dy = y1-y0
   def int sx = dx > 0 ? 1 : -1, sy = dy > 0 ? 1 : -1
   def int nx = dx < 0 ? -dx : dx, ny = dy < 0 ? -dy : dy
   mut int x = x0, y = y0
   ;; Integer Amanatides-Woo: compare (ix+0.5)/nx with (iy+0.5)/ny without division.
   mut int ix = 0, iy = 0
   while ix < nx || iy < ny {
      def int dec = (1+2*ix)*ny-(1+2*iy)*nx
      if dec == 0 {
         ;; Exactly through a corner.
         def bool a = _walk(cells, w, h, x+sx, y), b = _walk(cells, w, h, x, y+sy)
         if mode == DIAG_ONE ? !(a || b) : (mode != DIAG_ALWAYS && !(a && b)) { return false }
         x += sx
         y += sy
         ix += 1
         iy += 1
      } elif dec < 0 {
         x += sx
         ix += 1
      } else {
         y += sy
         iy += 1
      }
      if !_walk(cells, w, h, x, y) { return false }
   }
   true
}

fn smooth(ptr g, list path) list {
   "String-pull a cell path: keep only the cells where the line of sight breaks. The result is
   a list of waypoint cell indices with the same start and goal."
   if path.len <= 2 { return path }
   def int w = load64_i(g, _W)
   def int first = path[0], last = path[path.len-1]
   mut list out = [first]
   mut int anchor = first
   mut int i = 2
   while i < path.len {
      def int c = path[i]
      if !line_of_sight(g, _cx(anchor, w), anchor / w, _cx(c, w), c / w) {
         def int prev = path[i-1]
         out = out.append(prev)
         anchor = prev
      }
      i += 1
   }
   out.append(last)
}

fn path_length(ptr g, list path) f64 {
   "Euclidean length of a cell path or waypoint list, in cells."
   def int w = load64_i(g, _W)
   mut f64 s = 0.0
   mut int i = 1
   while i < path.len {
      def int a = path[i-1], b = path[i]
      ;; Bind the row difference as int first: float(int / int) divides in floating point.
      def int iy = b / w-a / w
      def f64 dx = float(_cx(b, w)-_cx(a, w)), dy = float(iy)
      s += sqrt(dx*dx+dy*dy)
      i += 1
   }
   s
}

fn path_cost(ptr g, list path) f64 {
   "Weighted cost of a step-by-step cell path under the grid's cost model."
   def int w = load64_i(g, _W)
   def ptr cells = load64(g, _CELLS)
   mut f64 s = 0.0
   mut int i = 1
   while i < path.len {
      def int a = path[i-1], b = path[i]
      def bool diag = _cx(a, w) != _cx(b, w) && a / w != b / w
      s += (diag ? SQRT2 : 1.0)*float(load8(cells, a)+load8(cells, b))*0.5
      i += 1
   }
   s
}

fn path_valid(ptr g, list path) bool {
   "Every consecutive pair of a cell path is one legal step (walls and corner rule)."
   def int w = load64_i(g, _W)
   if path.len == 0 { return false }
   def int c0 = path[0]
   if !grid_walkable(g, _cx(c0, w), c0 / w) { return false }
   mut int i = 1
   while i < path.len {
      def int a = path[i-1], b = path[i]
      def int dx = _cx(b, w)-_cx(a, w), dy = b / w-a / w
      if dx < -1 || dx > 1 || dy < -1 || dy > 1 { return false }
      if !can_step(g, _cx(a, w), a / w, dx, dy) { return false }
      i += 1
   }
   true
}

;; ---------------------------------------------------------------------------------------
;; Flow fields (Dijkstra maps): one search from the goals serves any number of agents.
;; Layout: [grid, cost f64*n, next i64*n].

fn flow_new(ptr g) ptr {
   "A flow field over grid g. Fill it with flow_build; free with flow_free."
   def int n = load64_i(g, _W)*load64_i(g, _H)
   def ptr f = malloc(24)
   store64(f, g, 0)
   store64(f, malloc(8*n), 8)
   store64(f, malloc(8*n), 16)
   f
}

fn flow_free(ptr f) {
   "Release a flow field."
   if !f { return }
   free(load64(f, 8))
   free(load64(f, 16))
   free(f)
}

fn flow_build(ptr f, list goals) int {
   "Cost-to-goal and next-step tables for every cell, from one or more goal cell indices.
   Returns the number of reachable cells. Rebuild after editing the grid."
   def ptr g = load64(f, 0)
   def int w = load64_i(g, _W), h = load64_i(g, _H)
   def int n = w*h
   def ptr cells = load64(g, _CELLS), cost = load64(f, 8), next = load64(f, 16)
   def ptr heap = load64(g, _HEAP)
   def int mode = load64_i(g, _DIAG)
   mut int i = 0
   while i < n {
      store64_f64(cost, _INF, 8*i)
      store64_i(next, -1, 8*i)
      i += 1
   }
   heap_clear(heap)
   for goal in goals {
      def int gi = goal
      if gi >= 0 && gi < n && load8(cells, gi) != 0 {
         store64_f64(cost, 0.0, 8*gi)
         store64_i(next, gi, 8*gi)
         heap_push(heap, 0.0, gi)
      }
   }
   def int nd = mode == DIAG_NONE ? 4 : 8
   mut int reached = 0
   while heap_size(heap) > 0 {
      def f64 key = heap_top_key(heap)
      def int cur = heap_pop(heap)
      def f64 gc = load64_f64(cost, 8*cur)
      if key > gc { continue }
      reached += 1
      def int cx = _cx(cur, w), cy = cur / w
      def int wc = load8(cells, cur)
      mut int d = 0
      while d < nd {
         def int dx = _ddx(d), dy = _ddy(d)
         d += 1
         def int nx = cx+dx, ny = cy+dy
         if nx < 0 || ny < 0 || nx >= w || ny >= h { continue }
         def int nb = ny*w+nx
         def int wn = load8(cells, nb)
         if wn == 0 { continue }
         mut f64 len = 1.0
         if dx != 0 && dy != 0 {
            if mode != DIAG_ALWAYS {
               def bool a = load8(cells, cy*w+nx) != 0, b = load8(cells, ny*w+cx) != 0
               if mode == DIAG_SAFE ? !(a && b) : !(a || b) { continue }
            }
            len = SQRT2
         }
         def f64 ng = gc+len*float(wc+wn)*0.5
         if ng < load64_f64(cost, 8*nb) {
            store64_f64(cost, ng, 8*nb)
            store64_i(next, cur, 8*nb)
            heap_push(heap, ng, nb)
         }
      }
   }
   reached
}

fn flow_cost(ptr f, int x, int y) f64 {
   "Cost from (x,y) to the nearest goal, or -1 when unreachable."
   def ptr g = load64(f, 0)
   def int w = load64_i(g, _W)
   if x < 0 || y < 0 || x >= w || y >= load64_i(g, _H) { return -1.0 }
   def f64 c = load64_f64(load64(f, 8), 8*(y*w+x))
   c >= _INF ? -1.0 : c
}

fn flow_next(ptr f, int x, int y) int {
   "The cell index to step to from (x,y) (the goal maps to itself), or -1 when unreachable."
   def ptr g = load64(f, 0)
   def int w = load64_i(g, _W)
   if x < 0 || y < 0 || x >= w || y >= load64_i(g, _H) { return -1 }
   load64_i(load64(f, 16), 8*(y*w+x))
}

fn flow_dir(ptr f, int x, int y) int {
   "Direction to step from (x,y): 0..7 as (+x, -x, +y, -y, +x+y, -x+y, +x-y, -x-y), 8 at a goal, -1 when unreachable."
   def int nb = flow_next(f, x, y)
   if nb < 0 { return -1 }
   def int w = load64_i(load64(f, 0), _W)
   def int dx = _cx(nb, w)-x, dy = nb / w-y
   if dx == 0 && dy == 0 { return 8 }
   mut int d = 0
   while d < 8 {
      if _ddx(d) == dx && _ddy(d) == dy { return d }
      d += 1
   }
   -1
}

#main {
   def ptr g = grid_new(32, 32)
   grid_fill(g, 10, 0, 11, 28, 0)
   def list p = astar(g, 0, 0, 31, 0)
   assert(path_valid(g, p) && p[0] == 0 && p[p.len-1] == 31, "astar around the wall")
   def f64 c = last_cost(g)
   def list q = jps(g, 0, 0, 31, 0)
   assert(path_valid(g, q) && abs(last_cost(g)-c) < 1e-9, "jps matches astar")
   def list s = smooth(g, p)
   assert(s.len < p.len && path_length(g, s) <= path_length(g, p)+1e-9, "smoothing shortens")
   def ptr f = flow_new(g)
   flow_build(f, [grid_index(g, 31, 0)])
   assert(abs(flow_cost(f, 0, 0)-c) < 1e-9, "flow field agrees")
   grid_fill(g, 10, 28, 11, 32, 0)
   assert(astar(g, 0, 0, 31, 0).len == 0 && jps(g, 0, 0, 31, 0).len == 0, "sealed wall")
   flow_free(f)
   grid_free(g)
   print("✓ core.math.nav.grid self-test passed")
}
