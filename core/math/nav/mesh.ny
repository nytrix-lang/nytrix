;; Keywords: navmesh navigation mesh funnel string pulling portal raycast nearest point a* agents
;; Navigation meshes: convex walkable polygons joined by portals.
;; A mesh comes from walkable triangles (mesh_from_triangles), from any convex polygons
;; (mesh_from_polys) or from collision geometry voxelised by core.math.nav.build, which also
;; applies agent radius, height, step and slope limits. Polygons sharing an edge, or only part
;; of one (T-junctions, steps up to `step` high), are linked by the overlapping segment, so
;; meshes need no welded vertices. Queries:
;;   mesh_locate / mesh_nearest     point -> polygon (and the closest point on the mesh)
;;   mesh_find_path                 A* over polygons + funnel string pulling -> [x,y,z, ...]
;;   mesh_raycast                   walk a straight segment across the mesh, report wall hits
;;   mesh_block_circle / set_cost   dynamic obstacles and area costs without a rebuild
;; World axes: y is up; paths are planned in the xz plane and carry the floor height.
;; All tables are raw untagged buffers owned by the mesh: free with mesh_free.
;; References:
;; - core.math.nav.build
;; - core.math.nav.steer
;; - Mononen, "Simple Stupid Funnel Algorithm" (2010)
;; - etc/docs/learn/navigation.md
module core.math.nav.mesh(mesh_from_polys, mesh_from_triangles, mesh_free, mesh_polys, mesh_links, mesh_poly_vertex_count, mesh_poly_vertex, mesh_poly_center, mesh_poly_links, mesh_link_target, mesh_locate, mesh_nearest, mesh_height, mesh_inside, mesh_find_path, mesh_path_polys, mesh_last_cost, mesh_last_expanded, mesh_raycast, mesh_block_circle, mesh_set_cost, mesh_blocked, mesh_attach, mesh_attachment, mesh_bounds, mesh_cell, mesh_path_length)
use core
use core.math (sqrt, abs, cos)
use core.math.nav.heap (heap_new, heap_free, heap_clear, heap_size, heap_push, heap_pop)
use core.math.nav.vec (vec_new, vec_free, vec_take, vec_len, vec_data, vec_pushf, vec_pushi, vec_getf, vec_geti)

;; Header slots (byte offsets).
def int _NP = 0
def int _PF = 8
def int _PI = 16
def int _VX = 24
def int _NV = 32
def int _LI = 40
def int _LF = 48
def int _NL = 56
def int _GX = 64
def int _GZ = 72
def int _GC = 80
def int _GNX = 88
def int _GNZ = 96
def int _GS = 104
def int _GI = 112
def int _SG = 120
def int _SPAR = 128
def int _SOPEN = 136
def int _SSHUT = 144
def int _SID = 152
def int _HEAP = 160
def int _SPOS = 168
def int _SLINK = 176
def int _ATT = 184
def int _COST = 192
def int _EXP = 200
def int _STEP = 208
def int _WELD = 216
def int _HDR = 224

;; Per-polygon f64 fields.
def int PFS = 16
def int _CX = 0
def int _CY = 1
def int _CZ = 2
def int _MINX = 3
def int _MINY = 4
def int _MINZ = 5
def int _MAXX = 6
def int _MAXY = 7
def int _MAXZ = 8
def int _PA = 9
def int _PB = 10
def int _PC = 11
def int _PCOST = 12
def int _PBLOCK = 13
def int _PAREA = 14
;; Per-polygon i64 fields: vertex start, vertex count, link start, link count.
def int PIS = 4
;; Per-link: i64 [target, edge], f64 [left xyz, right xyz] as seen leaving the source.
def int LIS = 2
def int LFS = 6

@inline
fn _f(ptr p, int i) f64 { load64_f64(p, 8*i) }

@inline
fn _sf(ptr p, int i, f64 x) { store64_f64(p, x, 8*i) }

@inline
fn _i(ptr p, int i) int { load64_i(p, 8*i) }

@inline
fn _si(ptr p, int i, int x) { store64_i(p, x, 8*i) }

@inline
fn _cross(f64 ax, f64 az, f64 bx, f64 bz, f64 cx, f64 cz) f64 { (bx-ax)*(cz-az)-(bz-az)*(cx-ax) }

@inline
fn _fmin(f64 a, f64 b) f64 { a < b ? a : b }

@inline
fn _fmax(f64 a, f64 b) f64 { a > b ? a : b }

@inline
fn _clampi(int v, int lo, int hi) int { v < lo ? lo : (v > hi ? hi : v) }

fn mesh_polys(ptr m) int {
   "Number of polygons."
   load64_i(m, _NP)
}

fn mesh_links(ptr m) int {
   "Number of directed portal links."
   load64_i(m, _NL)
}

fn mesh_poly_vertex_count(ptr m, int p) int { _i(load64(m, _PI), PIS*p+1) }

fn mesh_poly_vertex(ptr m, int p, int k, int axis) f64 {
   "Coordinate `axis` (0 x, 1 y, 2 z) of vertex k of polygon p (counter-clockwise in xz)."
   def int v = _i(load64(m, _PI), PIS*p)+k
   _f(load64(m, _VX), 3*v+axis)
}

fn mesh_poly_center(ptr m, int p, int axis) f64 { _f(load64(m, _PF), PFS*p+axis) }

fn mesh_poly_links(ptr m, int p) list {
   "[first link, link count] of polygon p."
   def ptr pi = load64(m, _PI)
   [_i(pi, PIS*p+2), _i(pi, PIS*p+3)]
}

fn mesh_link_target(ptr m, int l) int { _i(load64(m, _LI), LIS*l) }

fn mesh_bounds(ptr m) list {
   "[minx, minz, maxx, maxz] of the polygon lookup grid."
   def f64 c = load64_f64(m, _GC)
   def f64 x0 = load64_f64(m, _GX), z0 = load64_f64(m, _GZ)
   [x0, z0, x0+c*float(load64_i(m, _GNX)), z0+c*float(load64_i(m, _GNZ))]
}

fn mesh_cell(ptr m) f64 { load64_f64(m, _GC) }

fn mesh_last_cost(ptr m) f64 {
   "Length of the last mesh_find_path result (cost-weighted), -1 when none."
   load64_f64(m, _COST)
}

fn mesh_last_expanded(ptr m) int { load64_i(m, _EXP) }

fn mesh_attach(ptr m, ptr block) {
   "Give the mesh ownership of a raw block freed by mesh_free (core.math.nav.build keeps its heightfield here)."
   store64(m, block, _ATT)
}

fn mesh_attachment(ptr m) ptr { load64(m, _ATT) }

;; ---------------------------------------------------------------------------------------
;; Building.

fn _orient(ptr vx, int v0, int n) {
   ;; Make the polygon counter-clockwise in (x, z).
   mut f64 a = 0.0
   mut int k = 0
   while k < n {
      def int i = v0+k, j = v0+(k+1)%n
      a += _f(vx, 3*i)*_f(vx, 3*j+2)-_f(vx, 3*j)*_f(vx, 3*i+2)
      k += 1
   }
   if a >= 0.0 { return }
   mut int lo = 0, hi = n-1
   while lo < hi {
      mut int c = 0
      while c < 3 {
         def f64 t = _f(vx, 3*(v0+lo)+c)
         _sf(vx, 3*(v0+lo)+c, _f(vx, 3*(v0+hi)+c))
         _sf(vx, 3*(v0+hi)+c, t)
         c += 1
      }
      lo += 1
      hi -= 1
   }
}

fn _poly_setup(ptr vx, ptr pf, int p, int v0, int n) {
   _orient(vx, v0, n)
   mut f64 cx = 0.0, cy = 0.0, cz = 0.0
   mut f64 x0 = 1e300, y0 = 1e300, z0 = 1e300, x1 = -1e300, y1 = -1e300, z1 = -1e300
   mut f64 nx = 0.0, ny = 0.0, nz = 0.0, area = 0.0
   mut int k = 0
   while k < n {
      def int i = v0+k, j = v0+(k+1)%n
      def f64 xi = _f(vx, 3*i), yi = _f(vx, 3*i+1), zi = _f(vx, 3*i+2)
      def f64 xj = _f(vx, 3*j), yj = _f(vx, 3*j+1), zj = _f(vx, 3*j+2)
      cx += xi
      cy += yi
      cz += zi
      x0 = _fmin(x0, xi) y0 = _fmin(y0, yi) z0 = _fmin(z0, zi)
      x1 = _fmax(x1, xi) y1 = _fmax(y1, yi) z1 = _fmax(z1, zi)
      ;; Newell's normal.
      nx += (yi-yj)*(zi+zj)
      ny += (zi-zj)*(xi+xj)
      nz += (xi-xj)*(yi+yj)
      area += xi*zj-xj*zi
      k += 1
   }
   cx /= float(n)
   cy /= float(n)
   cz /= float(n)
   def int b = PFS*p
   _sf(pf, b+_CX, cx) _sf(pf, b+_CY, cy) _sf(pf, b+_CZ, cz)
   _sf(pf, b+_MINX, x0) _sf(pf, b+_MINY, y0) _sf(pf, b+_MINZ, z0)
   _sf(pf, b+_MAXX, x1) _sf(pf, b+_MAXY, y1) _sf(pf, b+_MAXZ, z1)
   if abs(ny) > 1e-12 {
      _sf(pf, b+_PA, -nx/ny)
      _sf(pf, b+_PB, -nz/ny)
      _sf(pf, b+_PC, cy+(nx*cx+nz*cz)/ny)
   } else {
      _sf(pf, b+_PA, 0.0) _sf(pf, b+_PB, 0.0) _sf(pf, b+_PC, cy)
   }
   _sf(pf, b+_PCOST, 1.0)
   _sf(pf, b+_PBLOCK, 0.0)
   _sf(pf, b+_PAREA, abs(area)*0.5)
}

@inline
fn _plane_y(ptr pf, int p, f64 x, f64 z) f64 {
   def int b = PFS*p
   _f(pf, b+_PA)*x+_f(pf, b+_PB)*z+_f(pf, b+_PC)
}

;; Edge e of polygon p: vertices (vs+k, vs+(k+1)%n).
fn _try_link(ptr vx, ptr pi, int pa, int ka, int pb, int kb, f64 step, f64 weld, ptr out) {
   def int sa = _i(pi, PIS*pa), na = _i(pi, PIS*pa+1)
   def int sb = _i(pi, PIS*pb), nb = _i(pi, PIS*pb+1)
   def int a0 = sa+ka, a1 = sa+(ka+1)%na, b0 = sb+kb, b1 = sb+(kb+1)%nb
   def f64 ax = _f(vx, 3*a0), ay = _f(vx, 3*a0+1), az = _f(vx, 3*a0+2)
   def f64 dx = _f(vx, 3*a1)-ax, dy = _f(vx, 3*a1+1)-ay, dz = _f(vx, 3*a1+2)-az
   def f64 bx = _f(vx, 3*b0), by = _f(vx, 3*b0+1), bz = _f(vx, 3*b0+2)
   def f64 ex = _f(vx, 3*b1)-bx, ey = _f(vx, 3*b1+1)-by, ez = _f(vx, 3*b1+2)-bz
   def f64 la2 = dx*dx+dz*dz, lb2 = ex*ex+ez*ez
   if la2 < 1e-18 || lb2 < 1e-18 { return }
   ;; Opposite directions, both ends of b on a's line.
   if dx*ex+dz*ez >= 0.0 { return }
   def f64 la = sqrt(la2)
   if abs(dx*(bz-az)-dz*(bx-ax))/la > weld { return }
   if abs(dx*(bz+ez-az)-dz*(bx+ex-ax))/la > weld { return }
   def f64 t0 = (dx*(bx-ax)+dz*(bz-az))/la2, t1 = (dx*(bx+ex-ax)+dz*(bz+ez-az))/la2
   def f64 lo = _fmax(0.0, _fmin(t0, t1)), hi = _fmin(1.0, _fmax(t0, t1))
   if (hi-lo)*la <= weld { return }
   ;; Heights of both edges at the overlap ends.
   def f64 rxa = ax+dx*lo, rza = az+dz*lo, rya = ay+dy*lo
   def f64 lxa = ax+dx*hi, lza = az+dz*hi, lya = ay+dy*hi
   def f64 sr = (ex*(rxa-bx)+ez*(rza-bz))/lb2, sl = (ex*(lxa-bx)+ez*(lza-bz))/lb2
   def f64 ryb = by+ey*sr, lyb = by+ey*sl
   if abs(rya-ryb) > step || abs(lya-lyb) > step { return }
   ;; a -> b: leaving a through edge (a0 -> a1), a1 is on the left.
   vec_pushf(out, float(pa)) vec_pushf(out, float(pb)) vec_pushf(out, float(ka))
   vec_pushf(out, lxa) vec_pushf(out, lya) vec_pushf(out, lza)
   vec_pushf(out, rxa) vec_pushf(out, rya) vec_pushf(out, rza)
   ;; b -> a: the same segment seen from the other side.
   vec_pushf(out, float(pb)) vec_pushf(out, float(pa)) vec_pushf(out, float(kb))
   vec_pushf(out, rxa) vec_pushf(out, ryb) vec_pushf(out, rza)
   vec_pushf(out, lxa) vec_pushf(out, lyb) vec_pushf(out, lza)
}

fn _finish(ptr vbuf, ptr pbuf, f64 step, f64 weld) ptr {
   ;; vbuf: f64 xyz per vertex; pbuf: i64 [vstart, vcount] per polygon. Both are consumed.
   def int np = vec_len(pbuf)/2
   def int nv = vec_len(vbuf)/3
   def ptr m = malloc(_HDR)
   memset(m, 0, _HDR)
   def ptr vx = vec_take(vbuf)
   def ptr src = vec_take(pbuf)
   def ptr pf = malloc(8*PFS*(np+1)), pi = malloc(8*PIS*(np+1))
   store64_i(m, np, _NP) store64(m, pf, _PF) store64(m, pi, _PI)
   store64(m, vx, _VX) store64_i(m, nv, _NV)
   store64_f64(m, step, _STEP) store64_f64(m, weld, _WELD)
   mut f64 bx0 = 1e300, bz0 = 1e300, bx1 = -1e300, bz1 = -1e300, tarea = 0.0
   mut int ne = 0
   mut int p = 0
   while p < np {
      def int v0 = _i(src, 2*p), n = _i(src, 2*p+1)
      _si(pi, PIS*p, v0)
      _si(pi, PIS*p+1, n)
      _poly_setup(vx, pf, p, v0, n)
      bx0 = _fmin(bx0, _f(pf, PFS*p+_MINX)) bz0 = _fmin(bz0, _f(pf, PFS*p+_MINZ))
      bx1 = _fmax(bx1, _f(pf, PFS*p+_MAXX)) bz1 = _fmax(bz1, _f(pf, PFS*p+_MAXZ))
      tarea += _f(pf, PFS*p+_PAREA)
      ne += n
      p += 1
   }
   free(src)
   if np == 0 { bx0 = 0.0 bz0 = 0.0 bx1 = 1.0 bz1 = 1.0 }
   ;; Lookup grid: about two polygons per cell, at most ~1M cells.
   bx0 -= 1e-3+weld
   bz0 -= 1e-3+weld
   bx1 += 1e-3+weld
   bz1 += 1e-3+weld
   mut f64 cell = np > 0 ? sqrt(tarea/float(np))*1.5 : 1.0
   if cell < 1e-3 { cell = 1e-3 }
   while (bx1-bx0)/cell*(bz1-bz0)/cell > 1000000.0 { cell *= 1.5 }
   def int gnx = int((bx1-bx0)/cell)+1, gnz = int((bz1-bz0)/cell)+1
   store64_f64(m, bx0, _GX) store64_f64(m, bz0, _GZ) store64_f64(m, cell, _GC)
   store64_i(m, gnx, _GNX) store64_i(m, gnz, _GNZ)
   def int ncell = gnx*gnz
   ;; Polygons into the grid (CSR).
   def ptr gs = malloc(8*(ncell+1))
   memset(gs, 0, 8*(ncell+1))
   p = 0
   while p < np {
      def int b = PFS*p
      def int cx0 = _clampi(int((_f(pf, b+_MINX)-bx0)/cell), 0, gnx-1), cx1 = _clampi(int((_f(pf, b+_MAXX)-bx0)/cell), 0, gnx-1)
      def int cz0 = _clampi(int((_f(pf, b+_MINZ)-bz0)/cell), 0, gnz-1), cz1 = _clampi(int((_f(pf, b+_MAXZ)-bz0)/cell), 0, gnz-1)
      mut int z = cz0
      while z <= cz1 {
         mut int x = cx0
         while x <= cx1 { _si(gs, z*gnx+x+1, _i(gs, z*gnx+x+1)+1) x += 1 }
         z += 1
      }
      p += 1
   }
   mut int c = 0
   while c < ncell { _si(gs, c+1, _i(gs, c+1)+_i(gs, c)) c += 1 }
   def int nitems = _i(gs, ncell)
   def ptr gi = malloc(8*(nitems+1))
   def ptr fill = malloc(8*(ncell+1))
   memcpy(fill, gs, 8*(ncell+1))
   p = 0
   while p < np {
      def int b = PFS*p
      def int cx0 = _clampi(int((_f(pf, b+_MINX)-bx0)/cell), 0, gnx-1), cx1 = _clampi(int((_f(pf, b+_MAXX)-bx0)/cell), 0, gnx-1)
      def int cz0 = _clampi(int((_f(pf, b+_MINZ)-bz0)/cell), 0, gnz-1), cz1 = _clampi(int((_f(pf, b+_MAXZ)-bz0)/cell), 0, gnz-1)
      mut int z = cz0
      while z <= cz1 {
         mut int x = cx0
         while x <= cx1 {
            def int at = _i(fill, z*gnx+x)
            _si(gi, at, p)
            _si(fill, z*gnx+x, at+1)
            x += 1
         }
         z += 1
      }
      p += 1
   }
   store64(m, gs, _GS) store64(m, gi, _GI)
   ;; Edges into the same grid, then test each pair once (in the first cell both touch).
   def ptr ep = malloc(8*(ne+1)), ek = malloc(8*(ne+1)), ec = malloc(8*4*(ne+1))
   def ptr es = malloc(8*(ncell+1))
   memset(es, 0, 8*(ncell+1))
   mut int e = 0
   p = 0
   while p < np {
      def int v0 = _i(pi, PIS*p), n = _i(pi, PIS*p+1)
      mut int k = 0
      while k < n {
         def int i = v0+k, j = v0+(k+1)%n
         def f64 x0 = _fmin(_f(vx, 3*i), _f(vx, 3*j))-weld, x1 = _fmax(_f(vx, 3*i), _f(vx, 3*j))+weld
         def f64 z0 = _fmin(_f(vx, 3*i+2), _f(vx, 3*j+2))-weld, z1 = _fmax(_f(vx, 3*i+2), _f(vx, 3*j+2))+weld
         def int cx0 = _clampi(int((x0-bx0)/cell), 0, gnx-1), cx1 = _clampi(int((x1-bx0)/cell), 0, gnx-1)
         def int cz0 = _clampi(int((z0-bz0)/cell), 0, gnz-1), cz1 = _clampi(int((z1-bz0)/cell), 0, gnz-1)
         _si(ep, e, p) _si(ek, e, k)
         _si(ec, 4*e, cx0) _si(ec, 4*e+1, cx1) _si(ec, 4*e+2, cz0) _si(ec, 4*e+3, cz1)
         mut int z = cz0
         while z <= cz1 {
            mut int x = cx0
            while x <= cx1 { _si(es, z*gnx+x+1, _i(es, z*gnx+x+1)+1) x += 1 }
            z += 1
         }
         e += 1
         k += 1
      }
      p += 1
   }
   c = 0
   while c < ncell { _si(es, c+1, _i(es, c+1)+_i(es, c)) c += 1 }
   def int nei = _i(es, ncell)
   def ptr eitems = malloc(8*(nei+1))
   memcpy(fill, es, 8*(ncell+1))
   e = 0
   while e < ne {
      mut int z = _i(ec, 4*e+2)
      while z <= _i(ec, 4*e+3) {
         mut int x = _i(ec, 4*e)
         while x <= _i(ec, 4*e+1) {
            def int at = _i(fill, z*gnx+x)
            _si(eitems, at, e)
            _si(fill, z*gnx+x, at+1)
            x += 1
         }
         z += 1
      }
      e += 1
   }
   free(fill)
   def ptr recs = vec_new(1024)
   c = 0
   while c < ncell {
      def int cz = c/gnx
      def int cx = c-cz*gnx
      def int s0 = _i(es, c), s1 = _i(es, c+1)
      mut int a = s0
      while a < s1 {
         def int ea = _i(eitems, a)
         def int pa = _i(ep, ea)
         mut int b = a+1
         while b < s1 {
            def int eb = _i(eitems, b)
            def int pb = _i(ep, eb)
            if pa != pb {
               def int fx = _i(ec, 4*ea) > _i(ec, 4*eb) ? _i(ec, 4*ea) : _i(ec, 4*eb)
               def int fz = _i(ec, 4*ea+2) > _i(ec, 4*eb+2) ? _i(ec, 4*ea+2) : _i(ec, 4*eb+2)
               if fx == cx && fz == cz { _try_link(vx, pi, pa, _i(ek, ea), pb, _i(ek, eb), step, weld, recs) }
            }
            b += 1
         }
         a += 1
      }
      c += 1
   }
   free(ep) free(ek) free(ec) free(es) free(eitems)
   ;; Links grouped by source polygon.
   def int nl = vec_len(recs)/9
   def ptr li = malloc(8*LIS*(nl+1)), lf = malloc(8*LFS*(nl+1))
   p = 0
   while p < np { _si(pi, PIS*p+2, 0) _si(pi, PIS*p+3, 0) p += 1 }
   mut int r = 0
   while r < nl {
      def int sp = int(vec_getf(recs, 9*r))
      _si(pi, PIS*sp+3, _i(pi, PIS*sp+3)+1)
      r += 1
   }
   mut int run = 0
   p = 0
   while p < np {
      _si(pi, PIS*p+2, run)
      run += _i(pi, PIS*p+3)
      _si(pi, PIS*p+3, 0)
      p += 1
   }
   r = 0
   while r < nl {
      def int sp = int(vec_getf(recs, 9*r))
      def int at = _i(pi, PIS*sp+2)+_i(pi, PIS*sp+3)
      _si(pi, PIS*sp+3, _i(pi, PIS*sp+3)+1)
      _si(li, LIS*at, int(vec_getf(recs, 9*r+1)))
      _si(li, LIS*at+1, int(vec_getf(recs, 9*r+2)))
      mut int q = 0
      while q < 6 { _sf(lf, LFS*at+q, vec_getf(recs, 9*r+3+q)) q += 1 }
      r += 1
   }
   vec_free(recs)
   store64(m, li, _LI) store64(m, lf, _LF) store64_i(m, nl, _NL)
   ;; Search scratch.
   def int ns = np+2
   store64(m, malloc(8*ns), _SG)
   store64(m, malloc(8*ns), _SPAR)
   def ptr so = malloc(8*ns), sh = malloc(8*ns)
   memset(so, 0, 8*ns)
   memset(sh, 0, 8*ns)
   store64(m, so, _SOPEN)
   store64(m, sh, _SSHUT)
   store64(m, malloc(8*3*ns), _SPOS)
   store64(m, malloc(8*ns), _SLINK)
   store64(m, heap_new(256), _HEAP)
   store64_f64(m, -1.0, _COST)
   m
}

fn mesh_free(ptr m) {
   "Release a mesh and everything it owns."
   if !m { return }
   free(load64(m, _PF)) free(load64(m, _PI)) free(load64(m, _VX))
   free(load64(m, _LI)) free(load64(m, _LF)) free(load64(m, _GS)) free(load64(m, _GI))
   free(load64(m, _SG)) free(load64(m, _SPAR)) free(load64(m, _SOPEN)) free(load64(m, _SSHUT))
   free(load64(m, _SPOS)) free(load64(m, _SLINK))
   heap_free(load64(m, _HEAP))
   def ptr att = load64(m, _ATT)
   if att {
      ;; Attached blocks are [count, ptr...]; each pointer and the block itself are freed.
      def int n = load64_i(att, 0)
      mut int i = 0
      while i < n {
         def ptr q = load64(att, 8*(i+1))
         if q { free(q) }
         i += 1
      }
      free(att)
   }
   free(m)
}

fn mesh_from_polys(ptr verts, ptr polys, f64 step=0.4, f64 weld=0.01) ptr {
   "Build a mesh from core.math.nav.vec vectors: verts holds x,y,z per vertex and polys holds
   [first vertex, vertex count] per convex polygon. Both vectors are consumed. Edges that
   overlap in xz within `weld` and differ in height by at most `step` become portals."
   _finish(verts, polys, step, weld)
}

fn mesh_from_triangles(list tris, f64 slope=45.0, f64 step=0.4, f64 weld=0.01) ptr {
   "A mesh with one polygon per walkable triangle. tris is a flat list [ax,ay,az, bx,by,bz,
   cx,cy,cz, ...]. Triangles steeper than `slope` degrees, or facing down, are dropped (either
   winding is accepted for upward faces)."
   def f64 lim = cos(slope*3.141592653589793/180.0)
   def ptr vb = vec_new(tris.len+8), pb = vec_new(tris.len/4+8)
   mut int t = 0
   mut int nv = 0
   while t+8 < tris.len {
      def f64 ax = tris[t], ay = tris[t+1], az = tris[t+2]
      def f64 bx = tris[t+3], by = tris[t+4], bz = tris[t+5]
      def f64 cx = tris[t+6], cy = tris[t+7], cz = tris[t+8]
      t += 9
      def f64 ux = bx-ax, uy = by-ay, uz = bz-az, vx = cx-ax, vy = cy-ay, vz = cz-az
      def f64 nx = uy*vz-uz*vy, ny = uz*vx-ux*vz, nz = ux*vy-uy*vx
      def f64 len = sqrt(nx*nx+ny*ny+nz*nz)
      if len < 1e-12 { continue }
      ;; Upward faces in either winding: the xz projection decides the orientation later.
      if abs(ny)/len < lim { continue }
      vec_pushf(vb, ax) vec_pushf(vb, ay) vec_pushf(vb, az)
      vec_pushf(vb, bx) vec_pushf(vb, by) vec_pushf(vb, bz)
      vec_pushf(vb, cx) vec_pushf(vb, cy) vec_pushf(vb, cz)
      vec_pushi(pb, nv)
      vec_pushi(pb, 3)
      nv += 3
   }
   _finish(vb, pb, step, weld)
}

;; ---------------------------------------------------------------------------------------
;; Point queries.

fn _inside(ptr m, int p, f64 x, f64 z, f64 eps) bool {
   def ptr vx = load64(m, _VX), pi = load64(m, _PI)
   def int v0 = _i(pi, PIS*p), n = _i(pi, PIS*p+1)
   mut int k = 0
   while k < n {
      def int i = v0+k, j = v0+(k+1)%n
      def f64 ax = _f(vx, 3*i), az = _f(vx, 3*i+2), bx = _f(vx, 3*j), bz = _f(vx, 3*j+2)
      def f64 ex = bx-ax, ez = bz-az
      def f64 len = sqrt(ex*ex+ez*ez)
      if len > 1e-12 && (ex*(z-az)-ez*(x-ax))/len < -eps { return false }
      k += 1
   }
   true
}

fn mesh_inside(ptr m, int p, f64 x, f64 z, f64 eps=1e-6) bool {
   "Whether (x, z) lies in polygon p's xz footprint (within eps)."
   _inside(m, p, x, z, eps)
}

fn mesh_height(ptr m, int p, f64 x, f64 z) f64 {
   "Floor height of polygon p's plane at (x, z)."
   _plane_y(load64(m, _PF), p, x, z)
}

fn mesh_locate(ptr m, f64 x, f64 y, f64 z, f64 ytol=1.0) int {
   "The polygon under (x, z) whose floor is closest to y (within ytol), or -1."
   def f64 c = load64_f64(m, _GC)
   def int gnx = load64_i(m, _GNX), gnz = load64_i(m, _GNZ)
   def int cx = int((x-load64_f64(m, _GX))/c), cz = int((z-load64_f64(m, _GZ))/c)
   if x < load64_f64(m, _GX) || z < load64_f64(m, _GZ) || cx >= gnx || cz >= gnz { return -1 }
   def ptr gs = load64(m, _GS), gi = load64(m, _GI), pf = load64(m, _PF)
   mut int best = -1
   mut f64 bd = ytol
   mut int a = _i(gs, cz*gnx+cx)
   def int e = _i(gs, cz*gnx+cx+1)
   while a < e {
      def int p = _i(gi, a)
      a += 1
      def int b = PFS*p
      if x < _f(pf, b+_MINX)-1e-6 || x > _f(pf, b+_MAXX)+1e-6 || z < _f(pf, b+_MINZ)-1e-6 || z > _f(pf, b+_MAXZ)+1e-6 { continue }
      if !_inside(m, p, x, z, 1e-6) { continue }
      def f64 d = abs(_plane_y(pf, p, x, z)-y)
      if d <= bd { bd = d best = p }
   }
   best
}

fn _closest_on_poly(ptr m, int p, f64 x, f64 z) list {
   ;; Closest xz point of polygon p to (x, z): [px, pz, squared distance].
   if _inside(m, p, x, z, 0.0) { return [x, z, 0.0] }
   def ptr vx = load64(m, _VX), pi = load64(m, _PI)
   def int v0 = _i(pi, PIS*p), n = _i(pi, PIS*p+1)
   mut f64 bx = x, bz = z, bd = 1e300
   mut int k = 0
   while k < n {
      def int i = v0+k, j = v0+(k+1)%n
      def f64 ax = _f(vx, 3*i), az = _f(vx, 3*i+2)
      def f64 ex = _f(vx, 3*j)-ax, ez = _f(vx, 3*j+2)-az
      def f64 l2 = ex*ex+ez*ez
      mut f64 t = l2 > 1e-18 ? ((x-ax)*ex+(z-az)*ez)/l2 : 0.0
      if t < 0.0 { t = 0.0 }
      if t > 1.0 { t = 1.0 }
      def f64 qx = ax+ex*t, qz = az+ez*t
      def f64 d = (qx-x)*(qx-x)+(qz-z)*(qz-z)
      if d < bd { bd = d bx = qx bz = qz }
      k += 1
   }
   [bx, bz, bd]
}

fn mesh_nearest(ptr m, f64 x, f64 y, f64 z, f64 radius=2.0) list {
   "The closest point on the mesh within `radius` (3D, with heights from the polygon planes):
   [poly, x, y, z], or [] when nothing is that close."
   def int p0 = mesh_locate(m, x, y, z, radius)
   def ptr pf = load64(m, _PF)
   if p0 >= 0 { return [p0, x, _plane_y(pf, p0, x, z), z] }
   def f64 c = load64_f64(m, _GC), gx = load64_f64(m, _GX), gz = load64_f64(m, _GZ)
   def int gnx = load64_i(m, _GNX), gnz = load64_i(m, _GNZ)
   def int cx0 = _clampi(int((x-radius-gx)/c), 0, gnx-1), cx1 = _clampi(int((x+radius-gx)/c), 0, gnx-1)
   def int cz0 = _clampi(int((z-radius-gz)/c), 0, gnz-1), cz1 = _clampi(int((z+radius-gz)/c), 0, gnz-1)
   if x+radius < gx || z+radius < gz || x-radius > gx+c*float(gnx) || z-radius > gz+c*float(gnz) { return [] }
   def ptr gs = load64(m, _GS), gi = load64(m, _GI)
   mut int best = -1
   mut f64 bd = radius*radius, bx = 0.0, by = 0.0, bz = 0.0
   mut int cz = cz0
   while cz <= cz1 {
      mut int cx = cx0
      while cx <= cx1 {
         mut int a = _i(gs, cz*gnx+cx)
         def int e = _i(gs, cz*gnx+cx+1)
         while a < e {
            def int p = _i(gi, a)
            a += 1
            def int b = PFS*p
            if x < _f(pf, b+_MINX)-radius || x > _f(pf, b+_MAXX)+radius || z < _f(pf, b+_MINZ)-radius || z > _f(pf, b+_MAXZ)+radius { continue }
            def list q = _closest_on_poly(m, p, x, z)
            def f64 qx = q[0], qz = q[1], d2 = q[2]
            def f64 qy = _plane_y(pf, p, qx, qz)
            def f64 d = d2+(qy-y)*(qy-y)
            if d < bd { bd = d best = p bx = qx by = qy bz = qz }
         }
         cx += 1
      }
      cz += 1
   }
   if best < 0 { return [] }
   [best, bx, by, bz]
}

;; ---------------------------------------------------------------------------------------
;; Dynamic obstacles and costs.

fn mesh_block_circle(ptr m, f64 x, f64 z, f64 r, int delta=1, f64 y=0.0, f64 ytol=1e300) int {
   "Add `delta` (+1 to block, -1 to unblock) to every polygon whose footprint meets the circle
   (x, z, r) and whose floor lies within ytol of y. Paths avoid polygons with a positive count
   (the start polygon excepted). Returns how many polygons changed."
   def ptr pf = load64(m, _PF), vx = load64(m, _VX), pi = load64(m, _PI)
   def f64 c = load64_f64(m, _GC), gx = load64_f64(m, _GX), gz = load64_f64(m, _GZ)
   def int gnx = load64_i(m, _GNX), gnz = load64_i(m, _GNZ)
   def int cx0 = _clampi(int((x-r-gx)/c), 0, gnx-1), cx1 = _clampi(int((x+r-gx)/c), 0, gnx-1)
   def int cz0 = _clampi(int((z-r-gz)/c), 0, gnz-1), cz1 = _clampi(int((z+r-gz)/c), 0, gnz-1)
   def ptr gs = load64(m, _GS), gi = load64(m, _GI)
   ;; Stamp polygons met in several cells only once.
   def ptr seen = load64(m, _SSHUT)
   def int sid = load64_i(m, _SID)+1
   store64_i(m, sid, _SID)
   mut int changed = 0
   mut int cz = cz0
   while cz <= cz1 {
      mut int cx = cx0
      while cx <= cx1 {
         mut int a = _i(gs, cz*gnx+cx)
         def int e = _i(gs, cz*gnx+cx+1)
         while a < e {
            def int p = _i(gi, a)
            a += 1
            if _i(seen, p) == sid { continue }
            _si(seen, p, sid)
            def int b = PFS*p
            if x+r < _f(pf, b+_MINX) || x-r > _f(pf, b+_MAXX) || z+r < _f(pf, b+_MINZ) || z-r > _f(pf, b+_MAXZ) { continue }
            if ytol < 1e299 && abs(_plane_y(pf, p, _fmin(_fmax(x, _f(pf, b+_MINX)), _f(pf, b+_MAXX)), _fmin(_fmax(z, _f(pf, b+_MINZ)), _f(pf, b+_MAXZ)))-y) > ytol { continue }
            def list q = _closest_on_poly(m, p, x, z)
            def f64 d2 = q[2]
            if d2 > r*r { continue }
            mut f64 nb = _f(pf, b+_PBLOCK)+float(delta)
            if nb < 0.0 { nb = 0.0 }
            _sf(pf, b+_PBLOCK, nb)
            changed += 1
         }
         cx += 1
      }
      cz += 1
   }
   changed
}

fn mesh_set_cost(ptr m, int p, f64 cost) {
   "Multiply travel cost inside polygon p (1 = normal; >1 discourages, e.g. water or mud)."
   if p < 0 || p >= load64_i(m, _NP) { return }
   _sf(load64(m, _PF), PFS*p+_PCOST, cost < 1e-6 ? 1e-6 : cost)
}

fn mesh_blocked(ptr m, int p) bool { _f(load64(m, _PF), PFS*p+_PBLOCK) > 0.0 }

;; ---------------------------------------------------------------------------------------
;; Path search: A* over polygons, then the funnel.

@inline
fn _dist3(f64 ax, f64 ay, f64 az, f64 bx, f64 by, f64 bz) f64 {
   def f64 dx = bx-ax, dy = by-ay, dz = bz-az
   sqrt(dx*dx+dy*dy+dz*dz)
}

fn _portal(ptr m, int l, f64 radius, ptr out) bool {
   ;; Portal of link l shrunk by the agent radius: out = [lx,ly,lz, rx,ry,rz]. False if too narrow.
   def ptr lf = load64(m, _LF)
   def f64 lx = _f(lf, LFS*l), ly = _f(lf, LFS*l+1), lz = _f(lf, LFS*l+2)
   def f64 rx = _f(lf, LFS*l+3), ry = _f(lf, LFS*l+4), rz = _f(lf, LFS*l+5)
   if radius <= 0.0 {
      _sf(out, 0, lx) _sf(out, 1, ly) _sf(out, 2, lz) _sf(out, 3, rx) _sf(out, 4, ry) _sf(out, 5, rz)
      return true
   }
   def f64 dx = lx-rx, dz = lz-rz
   def f64 w = sqrt(dx*dx+dz*dz)
   if w <= 2.0*radius { return false }
   def f64 t = radius/w
   _sf(out, 0, lx-dx*t) _sf(out, 1, ly-(ly-ry)*t) _sf(out, 2, lz-dz*t)
   _sf(out, 3, rx+dx*t) _sf(out, 4, ry+(ly-ry)*t) _sf(out, 5, rz+dz*t)
   true
}

fn _search(ptr m, int sp, f64 sx, f64 sy, f64 sz, int gp, f64 gx, f64 gy, f64 gz, f64 radius) bool {
   def int np = load64_i(m, _NP)
   def ptr pf = load64(m, _PF), pi = load64(m, _PI), li = load64(m, _LI)
   def ptr sg = load64(m, _SG), par = load64(m, _SPAR), so = load64(m, _SOPEN), sh = load64(m, _SSHUT)
   def ptr pos = load64(m, _SPOS), slink = load64(m, _SLINK), heap = load64(m, _HEAP)
   def int sid = load64_i(m, _SID)+1
   store64_i(m, sid, _SID)
   heap_clear(heap)
   def ptr port = malloc(48)
   _sf(sg, sp, 0.0) _si(par, sp, -1) _si(slink, sp, -1) _si(so, sp, sid)
   _sf(pos, 3*sp, sx) _sf(pos, 3*sp+1, sy) _sf(pos, 3*sp+2, sz)
   heap_push(heap, _dist3(sx, sy, sz, gx, gy, gz), sp)
   mut int expanded = 0
   mut bool found = false
   while heap_size(heap) > 0 {
      def int cur = heap_pop(heap)
      if _i(sh, cur) == sid { continue }
      _si(sh, cur, sid)
      expanded += 1
      if cur == gp { found = true break }
      def f64 gc = _f(sg, cur)
      def f64 px = _f(pos, 3*cur), py = _f(pos, 3*cur+1), pz = _f(pos, 3*cur+2)
      def f64 cm = _f(pf, PFS*cur+_PCOST)
      def int l0 = _i(pi, PIS*cur+2), ln = _i(pi, PIS*cur+3)
      mut int l = l0
      while l < l0+ln {
         def int nb = _i(li, LIS*l)
         def int lk = l
         l += 1
         if _i(sh, nb) == sid { continue }
         if _f(pf, PFS*nb+_PBLOCK) > 0.0 && nb != gp { continue }
         if !_portal(m, lk, radius, port) { continue }
         ;; Cross the portal where the straight line from here to the goal meets it (clamped).
         def f64 lx = _f(port, 0), ly = _f(port, 1), lz = _f(port, 2)
         def f64 rx = _f(port, 3), ry = _f(port, 4), rz = _f(port, 5)
         def f64 ex = lx-rx, ez = lz-rz, dx = gx-px, dz = gz-pz
         def f64 den = dx*ez-dz*ex
         mut f64 t = 0.5
         if abs(den) > 1e-12 {
            t = ((rx-px)*dz-(rz-pz)*dx)/den
            ;; t is the parameter along r -> l; clamp to the portal.
            if t < 0.0 { t = 0.0 }
            if t > 1.0 { t = 1.0 }
         }
         def f64 qx = rx+ex*t, qy = ry+(ly-ry)*t, qz = rz+ez*t
         mut f64 ng = gc+_dist3(px, py, pz, qx, qy, qz)*cm
         mut f64 hcost = _dist3(qx, qy, qz, gx, gy, gz)
         if nb == gp {
            ng += _dist3(qx, qy, qz, gx, gy, gz)*_f(pf, PFS*nb+_PCOST)
            hcost = 0.0
         }
         if _i(so, nb) == sid && _f(sg, nb) <= ng { continue }
         _si(so, nb, sid)
         _sf(sg, nb, ng)
         _si(par, nb, cur)
         _si(slink, nb, lk)
         _sf(pos, 3*nb, qx) _sf(pos, 3*nb+1, qy) _sf(pos, 3*nb+2, qz)
         heap_push(heap, ng+hcost, nb)
      }
   }
   free(port)
   store64_i(m, expanded, _EXP)
   if sp == gp { _sf(sg, gp, _dist3(sx, sy, sz, gx, gy, gz)*_f(pf, PFS*gp+_PCOST)) }
   found
}

fn _snap(ptr m, f64 x, f64 y, f64 z, f64 snap) list {
   mut list q = mesh_nearest(m, x, y, z, snap)
   q
}

fn mesh_path_polys(ptr m, f64 sx, f64 sy, f64 sz, f64 gx, f64 gy, f64 gz, f64 radius=0.0, f64 snap=2.0) list {
   "The polygon corridor from start to goal (start and goal snapped onto the mesh within
   `snap`), or [] when there is none."
   def list a = _snap(m, sx, sy, sz, snap), b = _snap(m, gx, gy, gz, snap)
   if a.len == 0 || b.len == 0 { return [] }
   def int sp = a[0], gp = b[0]
   if !_search(m, sp, a[1], a[2], a[3], gp, b[1], b[2], b[3], radius) { return [] }
   def ptr par = load64(m, _SPAR)
   mut list rev = []
   mut int at = gp
   while at >= 0 { rev = rev.append(at) at = _i(par, at) }
   mut list out = []
   mut int i = rev.len-1
   while i >= 0 { def int p = rev[i]  out = out.append(p) i -= 1 }
   out
}

fn mesh_find_path(ptr m, f64 sx, f64 sy, f64 sz, f64 gx, f64 gy, f64 gz, f64 radius=0.0, f64 snap=2.0) list {
   "A string-pulled path [x,y,z, x,y,z, ...] from start to goal, or [] when unreachable.
   Start and goal are snapped onto the mesh (within `snap`). radius keeps the path that far
   from portal ends and skips portals narrower than 2*radius; meshes from
   core.math.nav.build are already eroded by their agent radius, so pass 0 for them."
   store64_f64(m, -1.0, _COST)
   def list a = _snap(m, sx, sy, sz, snap), b = _snap(m, gx, gy, gz, snap)
   if a.len == 0 || b.len == 0 { return [] }
   def int sp = a[0], gp = b[0]
   def f64 ax = a[1], ay = a[2], az = a[3], bx = b[1], by = b[2], bz = b[3]
   if !_search(m, sp, ax, ay, az, gp, bx, by, bz, radius) { return [] }
   ;; Portal list from start to goal: [lx,ly,lz, rx,ry,rz] each; start and goal are degenerate portals.
   def ptr par = load64(m, _SPAR), slink = load64(m, _SLINK)
   mut int n = 1
   mut int at = gp
   while at != sp { n += 1 at = _i(par, at) }
   n += 1
   def ptr pts = malloc(8*6*n)
   def ptr port = malloc(48)
   mut int k = n-1
   _sf(pts, 6*k, bx) _sf(pts, 6*k+1, by) _sf(pts, 6*k+2, bz) _sf(pts, 6*k+3, bx) _sf(pts, 6*k+4, by) _sf(pts, 6*k+5, bz)
   at = gp
   while at != sp {
      k -= 1
      _portal(m, _i(slink, at), radius, port)
      mut int q = 0
      while q < 6 { _sf(pts, 6*k+q, _f(port, q)) q += 1 }
      at = _i(par, at)
   }
   _sf(pts, 0, ax) _sf(pts, 1, ay) _sf(pts, 2, az) _sf(pts, 3, ax) _sf(pts, 4, ay) _sf(pts, 5, az)
   free(port)
   def list out = _funnel(pts, n)
   free(pts)
   store64_f64(m, _f(load64(m, _SG), gp), _COST)
   out
}

@inline
fn _tri(ptr p, int a, int b, int c) f64 {
   ;; Cross product in xz of (b - a) x (c - a) for points stored as portal sides.
   def f64 ax = _f(p, a), az = _f(p, a+2)
   _cross(ax, az, _f(p, b), _f(p, b+2), _f(p, c), _f(p, c+2))
}

fn _funnel(ptr pts, int n) list {
   ;; Simple Stupid Funnel Algorithm. Point refs are f64 offsets into pts: portal i left = 6i, right = 6i+3.
   mut list out = [_f(pts, 0), _f(pts, 1), _f(pts, 2)]
   mut int apex = 0, left = 0, right = 3
   mut int ai = 0, li = 0, ri = 0
   mut int i = 1
   while i < n {
      def int nl = 6*i, nr = 6*i+3
      ;; An apex lying on the next portal (a start or corner on a shared edge) gives zero
      ;; areas that would bend the funnel the wrong way: step over that portal.
      if i == ai+1 && i < n-1 && _on_segment(pts, apex, nl, nr) {
         i += 1
         continue
      }
      ;; Right side: tighten when the new right is left of (or on) the current right.
      if _tri(pts, apex, right, nr) >= 0.0 {
         if _same(pts, apex, right) || _tri(pts, apex, left, nr) < 0.0 {
            right = nr
            ri = i
         } else {
            out = _emit(out, pts, left)
            apex = left
            ai = li
            right = apex
            ri = ai
            i = ai+1
            continue
         }
      }
      if _tri(pts, apex, left, nl) <= 0.0 {
         if _same(pts, apex, left) || _tri(pts, apex, right, nl) > 0.0 {
            left = nl
            li = i
         } else {
            out = _emit(out, pts, right)
            apex = right
            ai = ri
            left = apex
            li = ai
            i = ai+1
            continue
         }
      }
      i += 1
   }
   def int last = 6*(n-1)
   _emit(out, pts, last)
}

fn _on_segment(ptr p, int a, int l, int r) bool {
   def f64 px = _f(p, a), pz = _f(p, a+2)
   def f64 ax = _f(p, r), az = _f(p, r+2)
   def f64 ex = _f(p, l)-ax, ez = _f(p, l+2)-az
   def f64 l2 = ex*ex+ez*ez
   mut f64 t = l2 > 1e-18 ? ((px-ax)*ex+(pz-az)*ez)/l2 : 0.0
   if t < 0.0 { t = 0.0 }
   if t > 1.0 { t = 1.0 }
   def f64 dx = ax+ex*t-px, dz = az+ez*t-pz
   dx*dx+dz*dz < 1e-12
}

@inline
fn _same(ptr p, int a, int b) bool {
   def f64 dx = _f(p, a)-_f(p, b), dz = _f(p, a+2)-_f(p, b+2)
   dx*dx+dz*dz < 1e-14
}

fn _emit(list out, ptr p, int a) list {
   def int n = out.len
   def f64 x = _f(p, a), y = _f(p, a+1), z = _f(p, a+2)
   if n >= 3 {
      def f64 px = out[n-3], pz = out[n-1]
      if (px-x)*(px-x)+(pz-z)*(pz-z) < 1e-14 { return out }
   }
   out.append(x).append(y).append(z)
}

fn mesh_path_length(list path) f64 {
   "3D length of a [x,y,z, ...] path."
   mut f64 s = 0.0
   mut int i = 3
   while i+2 < path.len {
      def f64 ax = path[i-3], ay = path[i-2], az = path[i-1], bx = path[i], by = path[i+1], bz = path[i+2]
      s += _dist3(ax, ay, az, bx, by, bz)
      i += 3
   }
   s
}

;; ---------------------------------------------------------------------------------------
;; Raycast along the mesh surface (in xz).

fn _edge_t(ptr vx, int v0, int n, int k, f64 sx, f64 sz, f64 dx, f64 dz) f64 {
   ;; Parameter where the ray leaves through edge k of a CCW polygon (1e300 if it does not).
   def int i = v0+k, j = v0+(k+1)%n
   def f64 ax = _f(vx, 3*i), az = _f(vx, 3*i+2)
   def f64 nx = _f(vx, 3*j+2)-az, nz = -(_f(vx, 3*j)-ax)
   def f64 den = nx*dx+nz*dz
   if den <= 1e-15 { return 1e300 }
   (nx*(ax-sx)+nz*(az-sz))/den
}

fn mesh_raycast(ptr m, f64 sx, f64 sy, f64 sz, f64 ex, f64 ez, bool pass_blocked=false) list {
   "Walk the segment from (sx, sz) toward (ex, ez) across portals. Returns [hit, t, x, y, z,
   nx, nz, poly]: hit is 1 when a wall (an edge without a portal there, or a blocked polygon)
   stops it at fraction t with outward wall normal (nx, nz); otherwise hit is 0, t is 1 and the
   point is the end. Returns [] when the start is off the mesh."
   mut int cur = mesh_locate(m, sx, sy, sz, 2.0)
   if cur < 0 {
      def list q = mesh_nearest(m, sx, sy, sz, 0.05)
      if q.len == 0 { return [] }
      cur = q[0]
   }
   def ptr vx = load64(m, _VX), pi = load64(m, _PI), li = load64(m, _LI), lf = load64(m, _LF), pf = load64(m, _PF)
   def f64 dx = ex-sx, dz = ez-sz
   mut f64 tin = 0.0
   mut int guard = 0
   while guard < 100000 {
      guard += 1
      ;; Cyrus-Beck exit of the convex polygon.
      def int v0 = _i(pi, PIS*cur), n = _i(pi, PIS*cur+1)
      mut f64 tout = 1e300
      mut int edge = -1
      mut int k = 0
      while k < n {
         def int i = v0+k, j = v0+(k+1)%n
         def f64 ax = _f(vx, 3*i), az = _f(vx, 3*i+2)
         def f64 bx = _f(vx, 3*j), bz = _f(vx, 3*j+2)
         ;; Outward normal of a CCW edge: (ez, -ex).
         def f64 nx = bz-az, nz = -(bx-ax)
         def f64 den = nx*dx+nz*dz
         if den > 1e-15 {
            def f64 t = (nx*(ax-sx)+nz*(az-sz))/den
            if t < tout { tout = t edge = k }
         }
         k += 1
      }
      if tout >= 1.0 || edge < 0 {
         return [0, 1.0, ex, _plane_y(pf, cur, ex, ez), ez, 0.0, 0.0, cur]
      }
      if tout < tin { tout = tin }
      def f64 hx = sx+dx*tout, hz = sz+dz*tout
      ;; Find a portal on that edge covering the exit point.
      def int l0 = _i(pi, PIS*cur+2), ln = _i(pi, PIS*cur+3)
      mut int next = -1
      mut int l = l0
      while l < l0+ln {
         ;; Exits through a vertex tie between edges: accept a portal on any edge leaving at tout.
         def int le = _i(li, LIS*l+1)
         if le == edge || abs(_edge_t(vx, v0, n, le, sx, sz, dx, dz)-tout) <= 1e-9*(1.0+abs(tout)) {
            def f64 lx = _f(lf, LFS*l), lz = _f(lf, LFS*l+2), rx = _f(lf, LFS*l+3), rz = _f(lf, LFS*l+5)
            def f64 wx = lx-rx, wz = lz-rz
            def f64 w2 = wx*wx+wz*wz
            def f64 s = w2 > 1e-18 ? ((hx-rx)*wx+(hz-rz)*wz)/w2 : -1.0
            if s >= -1e-9 && s <= 1.0+1e-9 {
               def int nb = _i(li, LIS*l)
               if pass_blocked || _f(pf, PFS*nb+_PBLOCK) <= 0.0 { next = nb break }
            }
         }
         l += 1
      }
      if next < 0 {
         def int i = v0+edge, j = v0+(edge+1)%n
         def f64 nx = _f(vx, 3*j+2)-_f(vx, 3*i+2), nz = -(_f(vx, 3*j)-_f(vx, 3*i))
         def f64 nl = sqrt(nx*nx+nz*nz)
         return [1, tout, hx, _plane_y(pf, cur, hx, hz), hz, nx/nl, nz/nl, cur]
      }
      tin = tout
      cur = next
   }
   []
}

#main {
   ;; A 4x4 board of unit squares (two triangles each) with the middle column blocked at rows 0-2.
   mut list tris = []
   mut int z = 0
   while z < 4 {
      mut int x = 0
      while x < 4 {
         if !(x == 2 && z < 3) {
            def f64 x0 = float(x), z0 = float(z), x1 = float(x+1), z1 = float(z+1)
            tris = tris.append(x0).append(0.0).append(z0).append(x1).append(0.0).append(z0).append(x1).append(0.0).append(z1)
            tris = tris.append(x0).append(0.0).append(z0).append(x1).append(0.0).append(z1).append(x0).append(0.0).append(z1)
         }
         x += 1
      }
      z += 1
   }
   def ptr m = mesh_from_triangles(tris)
   assert(mesh_polys(m) == 26, "triangles kept")
   def list p = mesh_find_path(m, 0.5, 0.0, 0.5, 3.5, 0.0, 0.5)
   assert(p.len >= 9, "path around the wall")
   def f64 len = mesh_path_length(p)
   ;; Down to z = 3, across, back up: the funnel hugs the wall's corners at (2,3) and (3,3).
   def f64 want = sqrt(1.5*1.5+2.5*2.5)+1.0+sqrt(0.5*0.5+2.5*2.5)
   assert(abs(len-want) < 1e-6, "funnel is taut")
   def list hit = mesh_raycast(m, 0.5, 0.0, 0.5, 3.5, 0.5)
   def int h = hit[0]
   def f64 ht = hit[1]
   assert(h == 1 && abs(ht-1.5/3.0) < 1e-9, "raycast stops at the wall")
   def list miss = mesh_raycast(m, 0.5, 0.0, 3.5, 3.5, 3.5)
   def int hm = miss[0]
   assert(hm == 0, "raycast along the open row")
   assert(mesh_block_circle(m, 2.5, 3.5, 0.1, 1) > 0, "block the gap")
   assert(mesh_find_path(m, 0.5, 0.0, 0.5, 3.5, 0.0, 0.5).len == 0, "blocked gap: unreachable")
   mesh_block_circle(m, 2.5, 3.5, 0.1, -1)
   assert(mesh_find_path(m, 0.5, 0.0, 0.5, 3.5, 0.0, 0.5).len > 0, "unblocked again")
   mesh_free(m)
   print("✓ core.math.nav.mesh self-test passed")
}
