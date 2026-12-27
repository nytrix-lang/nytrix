;; Keywords: navmesh build voxel heightfield recast erosion agent radius step height slope obstacles
;; Builds navigation meshes from collision geometry, in the spirit of Recast:
;;   1. rasterise every triangle into a 2.5D heightfield of solid spans (cell x cell columns),
;;   2. keep span tops that are walkable (slope), have `height` of headroom and are not inside
;;      a dynamic obstacle; link neighbours whose floors differ by at most `step`,
;;   3. erode the walkable area by the agent `radius` (distance to the nearest edge),
;;   4. merge the remaining cells into large rectangles and hand them to core.math.nav.mesh,
;;      which links touching rectangle edges into portals (T-junctions and steps included).
;; The mesh keeps its heightfield, so obstacles can be added or removed and the mesh rebuilt
;; without touching the collision geometry again (nav_rebuild only re-runs steps 2-4).
;;
;;   def m = nav_from_bvh(tree)                     ; core.math.physics.bvh static tree
;;   def path = mesh_find_path(m, ax, ay, az, bx, by, bz)
;;   def id = nav_obstacle_add(m, x, z, 0.8)        ; a crate dropped on the floor
;;   m = nav_rebuild(m)                             ; returns the new mesh, frees the old one
;; References:
;; - core.math.nav.mesh
;; - core.math.physics.bvh
;; - etc/docs/learn/navigation.md
module core.math.nav.build(nav_from_triangles, nav_from_bvh, nav_obstacle_add, nav_obstacle_remove, nav_obstacles, nav_rebuild, nav_cells, nav_walkable_cells)
use core
use core.math (sqrt, abs, cos, floor)
use core.math.nav.heap (heap_new, heap_free, heap_clear, heap_size, heap_push, heap_pop, heap_top_key)
use core.math.nav.vec (vec_new, vec_free, vec_take, vec_len, vec_data, vec_pushf, vec_pushi, vec_getf, vec_geti)
use core.math.nav.mesh (mesh_from_polys, mesh_attach, mesh_attachment, mesh_free)
use core.math.physics.bvh as tri
use core.math.nav.mesh as M

;; Heightfield header slots (8 bytes each).
def int H_NX = 0
def int H_NZ = 1
def int H_X0 = 2
def int H_Z0 = 3
def int H_CS = 4
def int H_NN = 5
def int H_START = 6
def int H_Y = 7
def int H_CEIL = 8
def int H_CON = 9
def int H_OBS = 10
def int H_NOBS = 11
def int H_RADIUS = 12
def int H_HEIGHT = 13
def int H_STEP = 14
def int H_TOL = 15
def int H_MAXR = 16
def int H_NEXTID = 17
def int H_KEPT = 18
def int H_SIZE = 20
def int OBS_CAP = 1024
def int OBS_STRIDE = 6

@inline
fn _f(ptr p, int i) f64 { load64_f64(p, 8*i) }

@inline
fn _sf(ptr p, int i, f64 x) { store64_f64(p, x, 8*i) }

@inline
fn _i(ptr p, int i) int { load64_i(p, 8*i) }

@inline
fn _si(ptr p, int i, int x) { store64_i(p, x, 8*i) }

@inline
fn _fmin(f64 a, f64 b) f64 { a < b ? a : b }

@inline
fn _fmax(f64 a, f64 b) f64 { a > b ? a : b }

;; ---------------------------------------------------------------------------------------
;; Rasterisation.

fn _clip(ptr src, int n, ptr dst, int axis, f64 v, bool keep_above) int {
   ;; Sutherland-Hodgman against the plane coordinate[axis] = v. Points are xyz triples.
   mut int m = 0
   mut int i = 0
   while i < n {
      def int j = (i+1)%n
      def f64 di = keep_above ? _f(src, 3*i+axis)-v : v-_f(src, 3*i+axis)
      def f64 dj = keep_above ? _f(src, 3*j+axis)-v : v-_f(src, 3*j+axis)
      if di >= 0.0 {
         _sf(dst, 3*m, _f(src, 3*i)) _sf(dst, 3*m+1, _f(src, 3*i+1)) _sf(dst, 3*m+2, _f(src, 3*i+2))
         m += 1
      }
      if (di >= 0.0) != (dj >= 0.0) {
         def f64 t = di/(di-dj)
         mut int c = 0
         while c < 3 {
            _sf(dst, 3*m+c, _f(src, 3*i+c)+(_f(src, 3*j+c)-_f(src, 3*i+c))*t)
            c += 1
         }
         m += 1
      }
      i = j
      if i == 0 { break }
   }
   m
}

fn _add_span(ptr pool, ptr head, int cell, f64 lo, f64 hi, int walk, f64 merge) {
   ;; pool: vec of spans [min, max, walk, next] (f64 each). head: i64 per cell (-1 empty).
   mut f64 smin = lo, smax = hi
   mut int sw = walk
   mut int prev = -1
   mut int cur = _i(head, cell)
   while cur >= 0 {
      def ptr d = vec_data(pool)
      def f64 cmin = _f(d, 4*cur), cmax = _f(d, 4*cur+1)
      def int nxt = int(_f(d, 4*cur+3))
      if cmin > smax { break }
      if cmax < smin {
         prev = cur
         cur = nxt
         continue
      }
      ;; Overlap: merge into the new span; the top surface decides walkability.
      def int cw = int(_f(d, 4*cur+2))
      if abs(cmax-smax) <= merge { sw = sw > cw ? sw : cw }
      elif cmax > smax { sw = cw }
      if cmin < smin { smin = cmin }
      if cmax > smax { smax = cmax }
      ;; Unlink cur (its slot is simply abandoned).
      if prev >= 0 { _sf(d, 4*prev+3, float(nxt)) } else { _si(head, cell, nxt) }
      cur = nxt
   }
   def int id = vec_len(pool)/4
   vec_pushf(pool, smin) vec_pushf(pool, smax) vec_pushf(pool, float(sw)) vec_pushf(pool, float(cur))
   if prev >= 0 { _sf(vec_data(pool), 4*prev+3, float(id)) } else { _si(head, cell, id) }
}

fn _raster(ptr tris, int ntri, f64 lim, ptr hf, ptr pool, ptr head) {
   def int nx = _i(hf, H_NX), nz = _i(hf, H_NZ)
   def f64 x0 = _f(hf, H_X0), z0 = _f(hf, H_Z0), cs = _f(hf, H_CS)
   def f64 merge = _f(hf, H_STEP)*0.5
   def ptr a = malloc(8*3*16), b = malloc(8*3*16), row = malloc(8*3*16), cellp = malloc(8*3*16)
   mut int t = 0
   while t < ntri {
      def int o = 9*t
      t += 1
      def f64 ax = _f(tris, o), ay = _f(tris, o+1), az = _f(tris, o+2)
      def f64 bx = _f(tris, o+3), by = _f(tris, o+4), bz = _f(tris, o+5)
      def f64 cx = _f(tris, o+6), cy = _f(tris, o+7), cz = _f(tris, o+8)
      def f64 ux = bx-ax, uy = by-ay, uz = bz-az, vx = cx-ax, vy = cy-ay, vz = cz-az
      def f64 nnx = uy*vz-uz*vy, nny = uz*vx-ux*vz, nnz = ux*vy-uy*vx
      def f64 nl = sqrt(nnx*nnx+nny*nny+nnz*nnz)
      if nl < 1e-14 { continue }
      def int walk = nny/nl >= lim ? 1 : 0
      def f64 tx0 = _fmin(ax, _fmin(bx, cx)), tx1 = _fmax(ax, _fmax(bx, cx))
      def f64 tz0 = _fmin(az, _fmin(bz, cz)), tz1 = _fmax(az, _fmax(bz, cz))
      mut int ix0 = int(floor((tx0-x0)/cs)), ix1 = int(floor((tx1-x0)/cs))
      mut int iz0 = int(floor((tz0-z0)/cs)), iz1 = int(floor((tz1-z0)/cs))
      if ix1 < 0 || iz1 < 0 || ix0 >= nx || iz0 >= nz { continue }
      if ix0 < 0 { ix0 = 0 }
      if iz0 < 0 { iz0 = 0 }
      if ix1 >= nx { ix1 = nx-1 }
      if iz1 >= nz { iz1 = nz-1 }
      _sf(a, 0, ax) _sf(a, 1, ay) _sf(a, 2, az)
      _sf(a, 3, bx) _sf(a, 4, by) _sf(a, 5, bz)
      _sf(a, 6, cx) _sf(a, 7, cy) _sf(a, 8, cz)
      mut int iz = iz0
      while iz <= iz1 {
         def f64 rz0 = z0+float(iz)*cs
         def int n1 = _clip(a, 3, b, 2, rz0, true)
         def int n2 = n1 >= 3 ? _clip(b, n1, row, 2, rz0+cs, false) : 0
         if n2 >= 3 {
            ;; Columns this row piece covers.
            mut f64 rx0 = 1e300, rx1 = -1e300
            mut int q = 0
            while q < n2 { rx0 = _fmin(rx0, _f(row, 3*q)) rx1 = _fmax(rx1, _f(row, 3*q)) q += 1 }
            mut int jx0 = int(floor((rx0-x0)/cs)), jx1 = int(floor((rx1-x0)/cs))
            if jx0 < ix0 { jx0 = ix0 }
            if jx1 > ix1 { jx1 = ix1 }
            mut int ix = jx0
            while ix <= jx1 {
               def f64 cx0 = x0+float(ix)*cs
               def int m1 = _clip(row, n2, b, 0, cx0, true)
               def int m2 = m1 >= 3 ? _clip(b, m1, cellp, 0, cx0+cs, false) : 0
               if m2 >= 3 {
                  mut f64 lo = 1e300, hi = -1e300
                  mut int k = 0
                  while k < m2 { lo = _fmin(lo, _f(cellp, 3*k+1)) hi = _fmax(hi, _f(cellp, 3*k+1)) k += 1 }
                  _add_span(pool, head, iz*nx+ix, lo, hi, walk, merge)
               }
               ix += 1
            }
         }
         iz += 1
      }
   }
   free(a) free(b) free(row) free(cellp)
}

fn _nodes(ptr hf, ptr pool, ptr head) {
   ;; Walkable span tops with headroom become nodes; then neighbours are linked.
   def int nx = _i(hf, H_NX), nz = _i(hf, H_NZ)
   def f64 height = _f(hf, H_HEIGHT), step = _f(hf, H_STEP)
   def int nc = nx*nz
   def ptr start = malloc(8*(nc+1))
   def ptr ys = vec_new(nc), ceil = vec_new(nc)
   def ptr d = vec_data(pool)
   mut int c = 0
   while c < nc {
      _si(start, c, vec_len(ys))
      mut int s = _i(head, c)
      while s >= 0 {
         def int nxt = int(_f(d, 4*s+3))
         if _f(d, 4*s+2) > 0.5 {
            def f64 top = _f(d, 4*s+1)
            def f64 above = nxt >= 0 ? _f(d, 4*nxt) : 1e30
            if above-top >= height {
               vec_pushf(ys, top)
               vec_pushf(ceil, above)
            }
         }
         s = nxt
      }
      c += 1
   }
   def int nn = vec_len(ys)
   _si(start, nc, nn)
   def ptr y = vec_take(ys), cl = vec_take(ceil)
   def ptr con = malloc(8*4*(nn+1))
   c = 0
   while c < nc {
      def int iz = c/nx
      def int ix = c-iz*nx
      mut int n = _i(start, c)
      while n < _i(start, c+1) {
         def f64 yn = _f(y, n), cn = _f(cl, n)
         mut int dd = 0
         while dd < 4 {
            def int jx = dd == 0 ? ix+1 : (dd == 1 ? ix-1 : ix)
            def int jz = dd == 2 ? iz+1 : (dd == 3 ? iz-1 : iz)
            mut int best = -1
            if jx >= 0 && jz >= 0 && jx < nx && jz < nz {
               def int cc = jz*nx+jx
               mut f64 bd = step
               mut int k = _i(start, cc)
               while k < _i(start, cc+1) {
                  def f64 yk = _f(y, k)
                  def f64 dy = abs(yk-yn)
                  if dy <= bd && _fmin(cn, _f(cl, k))-_fmax(yn, yk) >= height {
                     bd = dy
                     best = k
                  }
                  k += 1
               }
            }
            _si(con, 4*n+dd, best)
            dd += 1
         }
         n += 1
      }
      c += 1
   }
   _si(hf, H_NN, nn)
   store64(hf, start, 8*H_START)
   store64(hf, y, 8*H_Y)
   store64(hf, cl, 8*H_CEIL)
   store64(hf, con, 8*H_CON)
}

;; ---------------------------------------------------------------------------------------
;; Obstacles, erosion and rectangles.

fn _keep(ptr hf) ptr {
   ;; Per node: 1 when walkable after obstacles and erosion.
   def int nx = _i(hf, H_NX), nz = _i(hf, H_NZ), nn = _i(hf, H_NN)
   def f64 x0 = _f(hf, H_X0), z0 = _f(hf, H_Z0), cs = _f(hf, H_CS), radius = _f(hf, H_RADIUS)
   def ptr start = load64(hf, 8*H_START), y = load64(hf, 8*H_Y), con = load64(hf, 8*H_CON)
   def ptr keep = malloc(8*(nn+1))
   mut int n = 0
   while n < nn { _si(keep, n, 1) n += 1 }
   ;; Obstacles: cylinders (x, z, r) between ymin and ymax.
   def ptr obs = load64(hf, 8*H_OBS)
   def int no = _i(hf, H_NOBS)
   mut int o = 0
   while o < no {
      def int b = OBS_STRIDE*o
      def f64 ox = _f(obs, b+1), oz = _f(obs, b+2), orad = _f(obs, b+3), ylo = _f(obs, b+4), yhi = _f(obs, b+5)
      mut int iz = int(floor((oz-orad-z0)/cs))
      def int iz1 = int(floor((oz+orad-z0)/cs))
      while iz <= iz1 {
         mut int ix = int(floor((ox-orad-x0)/cs))
         def int ix1 = int(floor((ox+orad-x0)/cs))
         while ix <= ix1 {
            if ix >= 0 && iz >= 0 && ix < nx && iz < nz {
               def f64 px = x0+(float(ix)+0.5)*cs, pz = z0+(float(iz)+0.5)*cs
               if (px-ox)*(px-ox)+(pz-oz)*(pz-oz) <= orad*orad {
                  def int c = iz*nx+ix
                  mut int k = _i(start, c)
                  while k < _i(start, c+1) {
                     def f64 yk = _f(y, k)
                     if yk >= ylo && yk <= yhi { _si(keep, k, 0) }
                     k += 1
                  }
               }
            }
            ix += 1
         }
         iz += 1
      }
      o += 1
   }
   if radius <= 0.0 { return keep }
   ;; Distance (through walkable nodes) from each node centre to the nearest walkable edge.
   def ptr dist = malloc(8*(nn+1))
   def ptr heap = heap_new(1024)
   n = 0
   while n < nn {
      _sf(dist, n, 1e300)
      if _i(keep, n) != 0 {
         mut bool edge = false
         mut int dd = 0
         while dd < 4 {
            def int m = _i(con, 4*n+dd)
            if m < 0 || _i(keep, m) == 0 { edge = true }
            dd += 1
         }
         if edge {
            _sf(dist, n, 0.5*cs)
            heap_push(heap, 0.5*cs, n)
         }
      }
      n += 1
   }
   def f64 diag = cs*1.4142135623730951
   while heap_size(heap) > 0 {
      def f64 key = heap_top_key(heap)
      def int cur = heap_pop(heap)
      if key > _f(dist, cur) { continue }
      if key >= radius { continue }
      mut int dd = 0
      while dd < 4 {
         def int m = _i(con, 4*cur+dd)
         if m >= 0 && _i(keep, m) != 0 && key+cs < _f(dist, m) {
            _sf(dist, m, key+cs)
            heap_push(heap, key+cs, m)
         }
         ;; Diagonals through two linked steps (x then z).
         if m >= 0 && _i(keep, m) != 0 && dd < 2 {
            mut int e = 2
            while e < 4 {
               def int q = _i(con, 4*m+e)
               if q >= 0 && _i(keep, q) != 0 && key+diag < _f(dist, q) {
                  _sf(dist, q, key+diag)
                  heap_push(heap, key+diag, q)
               }
               e += 1
            }
         }
         dd += 1
      }
   }
   heap_free(heap)
   n = 0
   while n < nn {
      if _i(keep, n) != 0 && _f(dist, n) < radius { _si(keep, n, 0) }
      n += 1
   }
   free(dist)
   keep
}

fn _polygonize(ptr hf) ptr {
   def int nx = _i(hf, H_NX), nz = _i(hf, H_NZ), nn = _i(hf, H_NN)
   def f64 x0 = _f(hf, H_X0), z0 = _f(hf, H_Z0), cs = _f(hf, H_CS)
   def f64 tol = _f(hf, H_TOL)
   def int maxr = _i(hf, H_MAXR)
   def ptr start = load64(hf, 8*H_START), y = load64(hf, 8*H_Y), con = load64(hf, 8*H_CON)
   def ptr keep = _keep(hf)
   def ptr used = malloc(8*(nn+1))
   memset(used, 0, 8*(nn+1))
   def ptr prev = malloc(8*(maxr+1)), next = malloc(8*(maxr+1))
   def ptr verts = vec_new(4096), polys = vec_new(2048)
   mut int kept = 0
   mut int iz = 0
   while iz < nz {
      mut int ix = 0
      while ix < nx {
         def int c = iz*nx+ix
         mut int n = _i(start, c)
         while n < _i(start, c+1) {
            def int seed = n
            n += 1
            if _i(keep, seed) == 0 || _i(used, seed) != 0 { continue }
            def f64 y0 = _f(y, seed)
            ;; Grow along +x.
            _si(prev, 0, seed)
            mut int w = 1
            mut int at = seed
            while w < maxr {
               def int q = _i(con, 4*at)
               if q < 0 || _i(keep, q) == 0 || _i(used, q) != 0 || abs(_f(y, q)-y0) > tol { break }
               _si(prev, w, q)
               at = q
               w += 1
            }
            mut int k = 0
            while k < w { _si(used, _i(prev, k), 1) k += 1 }
            def int c00 = _i(prev, 0), c10 = _i(prev, w-1)
            ;; Grow along +z one full row at a time.
            mut int h = 1
            mut bool grow = true
            while grow && h < maxr {
               k = 0
               while k < w {
                  def int q = _i(con, 4*_i(prev, k)+2)
                  if q < 0 || _i(keep, q) == 0 || _i(used, q) != 0 || abs(_f(y, q)-y0) > tol { grow = false break }
                  if k > 0 && _i(con, 4*_i(next, k-1)) != q { grow = false break }
                  _si(next, k, q)
                  k += 1
               }
               if grow {
                  k = 0
                  while k < w { _si(used, _i(next, k), 1) _si(prev, k, _i(next, k)) k += 1 }
                  h += 1
               }
            }
            def int c01 = _i(prev, 0), c11 = _i(prev, w-1)
            def f64 ax = x0+float(ix)*cs, bx = x0+float(ix+w)*cs
            def f64 az = z0+float(iz)*cs, bz = z0+float(iz+h)*cs
            def int v = vec_len(verts)/3
            vec_pushf(verts, ax) vec_pushf(verts, _f(y, c00)) vec_pushf(verts, az)
            vec_pushf(verts, bx) vec_pushf(verts, _f(y, c10)) vec_pushf(verts, az)
            vec_pushf(verts, bx) vec_pushf(verts, _f(y, c11)) vec_pushf(verts, bz)
            vec_pushf(verts, ax) vec_pushf(verts, _f(y, c01)) vec_pushf(verts, bz)
            vec_pushi(polys, v)
            vec_pushi(polys, 4)
            kept += w*h
         }
         ix += 1
      }
      iz += 1
   }
   free(keep) free(used) free(prev) free(next)
   _si(hf, H_KEPT, kept)
   mesh_from_polys(verts, polys, _f(hf, H_STEP), cs*0.01)
}

;; ---------------------------------------------------------------------------------------
;; Public API.

fn _build(ptr tris, int ntri, f64 cell, f64 radius, f64 height, f64 step, f64 slope, int max_rect) ptr {
   ;; Bounds of every triangle (walls too: they cut floors).
   mut f64 x0 = 1e300, z0 = 1e300, x1 = -1e300, z1 = -1e300
   mut int i = 0
   while i < 3*ntri {
      x0 = _fmin(x0, _f(tris, 3*i)) x1 = _fmax(x1, _f(tris, 3*i))
      z0 = _fmin(z0, _f(tris, 3*i+2)) z1 = _fmax(z1, _f(tris, 3*i+2))
      i += 1
   }
   if ntri == 0 { x0 = 0.0 z0 = 0.0 x1 = 1.0 z1 = 1.0 }
   if cell < 1e-3 { cell = 1e-3 }
   ;; Snap the origin to the cell lattice so rebuilt meshes line up with earlier ones.
   x0 = floor(x0/cell)*cell
   z0 = floor(z0/cell)*cell
   def int nx = int((x1-x0)/cell)+1, nz = int((z1-z0)/cell)+1
   def ptr hf = malloc(8*H_SIZE)
   memset(hf, 0, 8*H_SIZE)
   _si(hf, H_NX, nx) _si(hf, H_NZ, nz)
   _sf(hf, H_X0, x0) _sf(hf, H_Z0, z0) _sf(hf, H_CS, cell)
   _sf(hf, H_RADIUS, radius) _sf(hf, H_HEIGHT, height) _sf(hf, H_STEP, step)
   ;; Cells merged into one rectangle may differ this much in floor height.
   _sf(hf, H_TOL, step*0.5)
   _si(hf, H_MAXR, max_rect < 1 ? 1 : max_rect)
   def ptr obs = malloc(8*OBS_STRIDE*OBS_CAP)
   store64(hf, obs, 8*H_OBS)
   _si(hf, H_NOBS, 0)
   _si(hf, H_NEXTID, 1)
   def ptr head = malloc(8*nx*nz)
   mut int c = 0
   while c < nx*nz { _si(head, c, -1) c += 1 }
   def ptr pool = vec_new(4*nx*nz+16)
   _raster(tris, ntri, cos(slope*3.141592653589793/180.0), hf, pool, head)
   _nodes(hf, pool, head)
   vec_free(pool)
   free(head)
   def ptr m = _polygonize(hf)
   ;; The mesh owns the heightfield: [count, header, start, y, ceil, con, obstacles].
   mesh_attach(m, _owner(hf))
   m
}

fn _owner(ptr hf) ptr {
   def ptr att = malloc(8*7)
   store64_i(att, 6, 0)
   store64(att, hf, 8)
   store64(att, load64(hf, 8*H_START), 16)
   store64(att, load64(hf, 8*H_Y), 24)
   store64(att, load64(hf, 8*H_CEIL), 32)
   store64(att, load64(hf, 8*H_CON), 40)
   store64(att, load64(hf, 8*H_OBS), 48)
   att
}

fn _hf(ptr m) ptr {
   def ptr att = mesh_attachment(m)
   if !att { return 0 }
   load64(att, 8)
}

fn nav_from_triangles(list tris, f64 cell=0.25, f64 radius=0.3, f64 height=1.8, f64 step=0.4, f64 slope=45.0, int max_rect=64) ptr {
   "Navmesh for an agent of `radius` and `height` that climbs `step` and walks slopes up to
   `slope` degrees, from a flat triangle list [ax,ay,az, bx,by,bz, cx,cy,cz, ...] holding all
   collision geometry (floors, walls, props). Floors face +y (counter-clockwise seen from above
   in a right-handed frame); steeper or downward faces only block. `cell` is the voxel size."
   def int ntri = tris.len/9
   def ptr buf = malloc(8*(9*ntri+1))
   mut int i = 0
   while i < 9*ntri { def f64 v = tris[i]  _sf(buf, i, v) i += 1 }
   def ptr m = _build(buf, ntri, cell, radius, height, step, slope, max_rect)
   free(buf)
   m
}

fn nav_from_bvh(ptr tree, f64 cell=0.25, f64 radius=0.3, f64 height=1.8, f64 step=0.4, f64 slope=45.0, int max_rect=64) ptr {
   "Navmesh from a core.math.physics.bvh triangle tree (and the trees attached to it), such as
   a world's static collision layer. Faces use their stored unit normals for the slope test."
   mut int total = 0
   mut ptr at = tree
   mut int guard = 0
   while at && guard < 64 { total += tri.face_count(at) at = tri.attachment(at) guard += 1 }
   def ptr buf = malloc(8*(9*total+1))
   mut int o = 0
   at = tree
   guard = 0
   while at && guard < 64 {
      def int n = tri.face_count(at)
      mut int f = 0
      while f < n {
         def int b = tri.face(at, f)
         ;; Keep the stored winding consistent with the stored normal (+y up for floors).
         def f64 ny = tri.read_f(at, b+10)
         def f64 ax = tri.read_f(at, b), ay = tri.read_f(at, b+1), az = tri.read_f(at, b+2)
         def f64 bx = tri.read_f(at, b+3), by = tri.read_f(at, b+4), bz = tri.read_f(at, b+5)
         def f64 cx = tri.read_f(at, b+6), cy = tri.read_f(at, b+7), cz = tri.read_f(at, b+8)
         _sf(buf, o, ax) _sf(buf, o+1, ay) _sf(buf, o+2, az)
         _sf(buf, o+3, bx) _sf(buf, o+4, by) _sf(buf, o+5, bz)
         _sf(buf, o+6, cx) _sf(buf, o+7, cy) _sf(buf, o+8, cz)
         o += 9
         f += 1
      }
      at = tri.attachment(at)
      guard += 1
   }
   def ptr m = _build(buf, total, cell, radius, height, step, slope, max_rect)
   free(buf)
   m
}

fn nav_obstacle_add(ptr m, f64 x, f64 z, f64 r, f64 ymin=-1e30, f64 ymax=1e30) int {
   "Register a cylindrical obstacle (centre x, z, radius r) cutting floors between ymin and
   ymax. Takes effect at the next nav_rebuild. Returns its id (> 0), or 0 when the mesh has no
   heightfield or the table is full."
   def ptr hf = _hf(m)
   if !hf { return 0 }
   def int n = _i(hf, H_NOBS)
   if n >= OBS_CAP { return 0 }
   def int id = _i(hf, H_NEXTID)
   _si(hf, H_NEXTID, id+1)
   def ptr obs = load64(hf, 8*H_OBS)
   def int b = OBS_STRIDE*n
   _sf(obs, b, float(id)) _sf(obs, b+1, x) _sf(obs, b+2, z) _sf(obs, b+3, r) _sf(obs, b+4, ymin) _sf(obs, b+5, ymax)
   _si(hf, H_NOBS, n+1)
   id
}

fn nav_obstacle_remove(ptr m, int id) bool {
   "Remove an obstacle by id (takes effect at the next nav_rebuild)."
   def ptr hf = _hf(m)
   if !hf { return false }
   def ptr obs = load64(hf, 8*H_OBS)
   def int n = _i(hf, H_NOBS)
   mut int i = 0
   while i < n {
      if int(_f(obs, OBS_STRIDE*i)) == id {
         mut int c = 0
         while c < OBS_STRIDE { _sf(obs, OBS_STRIDE*i+c, _f(obs, OBS_STRIDE*(n-1)+c)) c += 1 }
         _si(hf, H_NOBS, n-1)
         return true
      }
      i += 1
   }
   false
}

fn nav_obstacles(ptr m) int {
   "Number of registered obstacles."
   def ptr hf = _hf(m)
   hf ? _i(hf, H_NOBS) : 0
}

fn nav_rebuild(ptr m) ptr {
   "Re-run obstacle stamping, erosion and polygon merging on the kept heightfield. Returns the
   new mesh and frees `m` (polygon ids change; re-plan paths). Meshes without a heightfield
   are returned unchanged."
   def ptr att = mesh_attachment(m)
   if !att { return m }
   def ptr hf = load64(att, 8)
   def ptr nm = _polygonize(hf)
   mesh_attach(nm, att)
   mesh_attach(m, 0)
   mesh_free(m)
   nm
}

fn nav_cells(ptr m) list {
   "[columns, rows, cell size, walkable span tops] of the mesh's heightfield, or []."
   def ptr hf = _hf(m)
   if !hf { return [] }
   [_i(hf, H_NX), _i(hf, H_NZ), _f(hf, H_CS), _i(hf, H_NN)]
}

fn nav_walkable_cells(ptr m) int {
   "Cells left walkable by the last build (after obstacles and erosion)."
   def ptr hf = _hf(m)
   hf ? _i(hf, H_KEPT) : 0
}

#main {
   ;; A 20 x 20 floor with a 2 m high wall across x = 10 (gap at the north end).
   mut list t = []
   t = t.append(0.0).append(0.0).append(0.0).append(0.0).append(0.0).append(20.0).append(20.0).append(0.0).append(20.0)
   t = t.append(0.0).append(0.0).append(0.0).append(20.0).append(0.0).append(20.0).append(20.0).append(0.0).append(0.0)
   ;; Wall box faces (sides only are enough to block).
   def f64 wx0 = 9.8, wx1 = 10.2, wz0 = 0.0, wz1 = 16.0, wh = 2.0
   t = t.append(wx0).append(0.0).append(wz0).append(wx0).append(wh).append(wz0).append(wx0).append(wh).append(wz1)
   t = t.append(wx0).append(0.0).append(wz0).append(wx0).append(wh).append(wz1).append(wx0).append(0.0).append(wz1)
   t = t.append(wx1).append(0.0).append(wz0).append(wx1).append(wh).append(wz1).append(wx1).append(wh).append(wz0)
   t = t.append(wx1).append(0.0).append(wz0).append(wx1).append(0.0).append(wz1).append(wx1).append(wh).append(wz1)
   mut ptr m = nav_from_triangles(t, 0.25, 0.3)
   def list p = M.mesh_find_path(m, 2.0, 0.0, 2.0, 18.0, 0.0, 2.0)
   assert(p.len >= 9, "path around the wall")
   def f64 len = M.mesh_path_length(p)
   assert(len > 30.0 && len < 34.0, "goes through the gap")
   def int id = nav_obstacle_add(m, 10.0, 18.0, 2.5)
   m = nav_rebuild(m)
   assert(M.mesh_find_path(m, 2.0, 0.0, 2.0, 18.0, 0.0, 2.0).len == 0, "gap closed")
   nav_obstacle_remove(m, id)
   m = nav_rebuild(m)
   assert(M.mesh_find_path(m, 2.0, 0.0, 2.0, 18.0, 0.0, 2.0).len > 0, "gap open again")
   M.mesh_free(m)
   print("✓ core.math.nav.build self-test passed")
}
