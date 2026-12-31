;; Keywords: steering crowd agents arrive seek path following separation avoidance rvo velocity obstacle
;; Steering for ground agents in the xz plane.
;;   arrive / path_next            single-agent helpers (no state)
;;   crowd_*                       many agents with local avoidance: each step every agent picks,
;;                                 from a fan of candidate velocities, the one closest to its
;;                                 preferred velocity that is not about to collide (reciprocal
;;                                 velocity obstacles, sampled: "RVO-lite"), plus a separation push
;;                                 for overlaps. Neighbours come from a hash grid rebuilt per step.
;; With a navmesh (core.math.nav.mesh) the crowd slides along walls instead of crossing them.
;;
;;   def c = crowd_new(64)
;;   def id = crowd_add(c, x, z, 0.35, 1.6)
;;   crowd_target(c, id, tx, tz)              ; e.g. the next corner of mesh_find_path
;;   crowd_step(c, dt, mesh)                  ; mesh may be 0
;; References:
;; - core.math.nav.mesh
;; - van den Berg et al., "Reciprocal Velocity Obstacles" (2008)
;; - etc/docs/learn/rendering.md
module core.math.nav.steer(pursuit, arrive, path_next, crowd_new, crowd_free, crowd_add, crowd_size, crowd_target, crowd_stop, crowd_place, crowd_x, crowd_z, crowd_vx, crowd_vz, crowd_radius, crowd_arrived, crowd_step, crowd_min_gap)
use core
use core.math (sqrt, abs, cos, sin, floor)
use core.math.nav.mesh (mesh_raycast, mesh_locate)

def f64 _PI2 = 6.283185307179586

fn pursuit(f64 lateral,f64 ahead,f64 wheelbase,f64 lock) f64 {
   "Pure pursuit steering, right positive, in fractions of the steering lock."
   def f64 d=lateral*lateral+ahead*ahead
   if d<0.000001 || lock<=0.0 { return 0.0 }
   def f64 turn=2.0*wheelbase*lateral/(d*lock)
   turn< -1.0 ? -1.0 : (turn>1.0 ? 1.0 : turn)
}

fn arrive(f64 x, f64 z, f64 tx, f64 tz, f64 speed, f64 slow=1.0) list {
   "Velocity [vx, vz] toward (tx, tz) at `speed`, easing off linearly within `slow` of it."
   def f64 dx = tx-x, dz = tz-z
   def f64 d = sqrt(dx*dx+dz*dz)
   if d < 1e-9 { return [0.0, 0.0] }
   mut f64 s = speed
   if d < slow { s = speed*d/slow }
   [dx/d*s, dz/d*s]
}

fn path_next(list path, int index, f64 x, f64 z, f64 reach=0.3) int {
   "Waypoint index to steer to on a [x,y,z, ...] path: advance past waypoints within `reach`
   of(x, z). Returns the point number(not the list offset) ; the last point once arrived."
   def int n = path.len/3
   mut int i = index < 0 ? 0 : index
   while i < n-1 {
      def f64 px = path[3*i], pz = path[3*i+2]
      if (px-x)*(px-x)+(pz-z)*(pz-z) > reach*reach { break }
      i += 1
   }
   i
}

;; Agent record (f64): x, z, vx, vz, radius, speed, tx, tz, has target, prefx, prefz, newvx, newvz.
def int A = 13

;; Header: [count, capacity, agents ptr, grid ptr, grid size, next ptr].
fn crowd_new(int capacity=64) ptr {
   "A crowd with room for `capacity` agents. Free with crowd_free."
   if capacity < 1 { capacity = 1 }
   if capacity>1000000 { return 0 }
   def ptr c = malloc(48)
   if !c { return 0 }
   store64_i(c, 0, 0)
   store64_i(c, capacity, 8)
   store64(c, malloc(8*A*capacity), 16)
   def int gs = 4096
   store64(c, malloc(8*gs), 24)
   store64_i(c, gs, 32)
   ;; Intrusive cell links and one reusable, capacity-bounded neighbour list.
   store64(c, malloc(16*capacity), 40)
   if !load64(c,16) || !load64(c,24) || !load64(c,40) { crowd_free(c) return 0 }
   c
}

fn crowd_free(ptr c) {
   if !c { return }
   free(load64(c, 16)) free(load64(c, 24)) free(load64(c, 40))
   free(c)
}

@inline
fn _a(ptr c, int i, int f) f64 { load64_f64(load64(c, 16), 8*(A*i+f)) }

@inline
fn _sa(ptr c, int i, int f, f64 v) { store64_f64(load64(c, 16), v, 8*(A*i+f)) }

fn crowd_add(ptr c, f64 x, f64 z, f64 radius=0.35, f64 speed=1.5) int {
   "Add an agent; returns its id, or -1 when the crowd is full."
   def int n = load64_i(c, 0)
   if n >= load64_i(c, 8) { return -1 }
   store64_i(c, n+1, 0)
   mut int f = 0
   while f < A { _sa(c, n, f, 0.0) f += 1 }
   _sa(c, n, 0, x) _sa(c, n, 1, z) _sa(c, n, 4, radius) _sa(c, n, 5, speed)
   n
}

fn crowd_size(ptr c) int { load64_i(c, 0) }

fn crowd_target(ptr c, int id, f64 tx, f64 tz) {
   "Steer agent id toward (tx, tz) (it slows down and stops there)."
   _sa(c, id, 6, tx) _sa(c, id, 7, tz) _sa(c, id, 8, 1.0)
}

fn crowd_stop(ptr c, int id) { _sa(c, id, 8, 0.0) }

fn crowd_place(ptr c, int id, f64 x, f64 z) { _sa(c, id, 0, x) _sa(c, id, 1, z) }

fn crowd_x(ptr c, int id) f64 { _a(c, id, 0) }

fn crowd_z(ptr c, int id) f64 { _a(c, id, 1) }

fn crowd_vx(ptr c, int id) f64 { _a(c, id, 2) }

fn crowd_vz(ptr c, int id) f64 { _a(c, id, 3) }

fn crowd_radius(ptr c, int id) f64 { _a(c, id, 4) }

fn crowd_arrived(ptr c, int id, f64 tol=0.2) bool {
   "Whether agent id is within tol of its target (or has none)."
   if _a(c, id, 8) < 0.5 { return true }
   def f64 dx = _a(c, id, 6)-_a(c, id, 0), dz = _a(c, id, 7)-_a(c, id, 1)
   dx*dx+dz*dz <= tol*tol
}

fn crowd_min_gap(ptr c) f64 {
   "Smallest distance between two agents' discs (negative when some overlap). O(n^2): for tests."
   def int n = load64_i(c, 0)
   mut f64 best = 1e300
   mut int i = 0
   while i < n {
      mut int j = i+1
      while j < n {
         def f64 dx = _a(c, j, 0)-_a(c, i, 0), dz = _a(c, j, 1)-_a(c, i, 1)
         def f64 g = sqrt(dx*dx+dz*dz)-_a(c, i, 4)-_a(c, j, 4)
         if g < best { best = g }
         j += 1
      }
      i += 1
   }
   best
}

@inline
fn _hash(int gx, int gz, int size) int {
   def int h = (gx*73856093) ^ (gz*19349663)
   (h & 0x7fffffff) % size
}

fn _ttc(f64 px, f64 pz, f64 vx, f64 vz, f64 r) f64 {
   ;; Time until the disc at relative position p, moving with relative velocity -v, touches (r).
   def f64 cc = px*px+pz*pz-r*r
   if cc < 0.0 { return 0.0 }
   def f64 a = vx*vx+vz*vz
   def f64 b = px*vx+pz*vz
   if b <= 0.0 || a < 1e-12 { return 1e300 }
   def f64 disc = b*b-a*cc
   if disc <= 0.0 { return 1e300 }
   (b-sqrt(disc))/a
}

fn crowd_step(ptr c, f64 dt, ptr mesh=0, f64 horizon=2.0) {
   "Advance every agent by dt seconds: preferred velocity toward its target, sampled reciprocal
   avoidance against neighbours within `horizon` seconds of travel, a separation push for
   overlaps, then movement(sliding along mesh walls when a mesh is given)."
   def int n = load64_i(c, 0)
   if n == 0 || dt <= 0.0 { return }
   def ptr grid = load64(c, 24), next = load64(c, 40)
   def int gsize = load64_i(c, 32)
   ;; Neighbour grid; cell = the largest interaction reach.
   mut f64 reach = 0.5
   mut int i = 0
   while i < n {
      def f64 r = _a(c, i, 4)*2.0+_a(c, i, 5)*horizon
      if r > reach { reach = r }
      i += 1
   }
   def f64 cell = reach*0.5
   i = 0
   while i < gsize { store64_i(grid, -1, 8*i) i += 1 }
   i = 0
   while i < n {
      def int h = _hash(int(floor(_a(c, i, 0)/cell)), int(floor(_a(c, i, 1)/cell)), gsize)
      store64_i(next, load64_i(grid, 8*h), 8*i)
      store64_i(grid, i, 8*h)
      i += 1
   }
   ;; Choose velocities.
   i = 0
   while i < n {
      def f64 x = _a(c, i, 0), z = _a(c, i, 1), r = _a(c, i, 4), speed = _a(c, i, 5)
      def f64 vx = _a(c, i, 2), vz = _a(c, i, 3)
      mut f64 px = 0.0, pz = 0.0
      if _a(c, i, 8) > 0.5 {
         def f64 tx=_a(c,i,6)-x,tz=_a(c,i,7)-z
         def f64 distance=sqrt(tx*tx+tz*tz)
         if distance>=1e-9 {
            def f64 pace=distance<1.0 ? speed*distance : speed
            px=tx/distance*pace pz=tz/distance*pace
         }
      }
      ;; Gather neighbours from the 5x5 cells around.
      def int gx = int(floor(x/cell)), gz = int(floor(z/cell))
      def ptr nb=next+8*load64_i(c,8)
      mut int count=0
      mut f64 sepx = 0.0, sepz = 0.0
      mut int oz = -2
      while oz <= 2 {
         mut int ox = -2
         while ox <= 2 {
            mut int j = load64_i(grid, 8*_hash(gx+ox, gz+oz, gsize))
            while j >= 0 {
               if j != i {
                  def f64 dx = _a(c, j, 0)-x, dz = _a(c, j, 1)-z
                  def f64 d2 = dx*dx+dz*dz
                  if d2 < reach*reach {
                     ;; Hash collisions can list an agent twice; skip repeats.
                     mut bool dup = false
                     mut int k=0
                     while k<count {
                        if load64_i(nb,8*k)==j { dup=true break }
                        k+=1
                     }
                     if !dup {
                        store64_i(nb,j,8*count) count+=1
                        def f64 rr = r+_a(c, j, 4)
                        if d2 < rr*rr {
                           def f64 d = sqrt(d2)
                           if d > 1e-9 {
                              sepx -= dx/d*(rr-d)
                              sepz -= dz/d*(rr-d)
                           } else {
                              sepx += i < j ? -rr : rr
                           }
                        }
                     }
                  }
               }
               j = load64_i(next, 8*j)
            }
            ox += 1
         }
         oz += 1
      }
      mut f64 bx = px, by = pz
      if count > 0 {
         mut f64 best = 1e300
         mut int k = -1
         ;; Candidates: preferred velocity, standing still, and a fan of 16 headings x 3 speeds.
         while k < 49 {
            mut f64 cx = px, cz = pz
            if k == 0 { cx = 0.0 cz = 0.0 }
            elif k > 0 {
               def int dir = (k-1)%16, ring = (k-1)/16
               def f64 a = _PI2*float(dir)/16.0
               def f64 s = speed*(ring == 0 ? 1.0 : (ring == 1 ? 0.6 : 0.3))
               cx = cos(a)*s
               cz = sin(a)*s
            }
            mut f64 tmin = 1e300
            mut int index=0
            while index<count {
               def int j=load64_i(nb,index*8)
               index+=1
               ;; Reciprocal: each side takes half the avoidance.
               def f64 rvx = 2.0*cx-vx-_a(c, j, 2), rvz = 2.0*cz-vz-_a(c, j, 3)
               def f64 t = _ttc(_a(c, j, 0)-x, _a(c, j, 1)-z, rvx, rvz, r+_a(c, j, 4))
               if t < tmin { tmin = t }
            }
            def f64 dv = sqrt((cx-px)*(cx-px)+(cz-pz)*(cz-pz))
            def f64 cost = (tmin < horizon ? 1.5*speed*(horizon-tmin)/horizon+(tmin < 1e-9 ? 1e6 : 0.5/tmin) : 0.0)+dv
            if cost < best { best = cost bx = cx by = cz }
            k += 1
         }
      }
      ;; Separation resolves overlaps within about a quarter second.
      _sa(c, i, 11, bx+sepx*4.0)
      _sa(c, i, 12, by+sepz*4.0)
      i += 1
   }
   ;; Move.
   i = 0
   while i < n {
      mut f64 vx = _a(c, i, 11), vz = _a(c, i, 12)
      ;; Keep speed bounded (separation can add some).
      def f64 lim = _a(c, i, 5)*1.5
      def f64 sp = sqrt(vx*vx+vz*vz)
      if sp > lim { vx = vx/sp*lim vz = vz/sp*lim }
      def f64 x = _a(c, i, 0), z = _a(c, i, 1)
      mut f64 nx = x+vx*dt, nz = z+vz*dt
      if mesh {
         def list hit = mesh_raycast(mesh, x, 0.0, z, nx, nz)
         if hit.len > 0 {
            def int h = hit[0]
            if h == 1 {
               ;; Stop just short of the wall, then slide along it.
               def f64 t = hit[1], wx = hit[5], wz = hit[6]
               def f64 hx = x+(nx-x)*t-wx*1e-4, hz = z+(nz-z)*t-wz*1e-4
               def f64 rx = nx-hx, rz = nz-hz
               def f64 dn = rx*wx+rz*wz
               def f64 sx = hx+rx-wx*dn, sz = hz+rz-wz*dn
               def list h2 = mesh_raycast(mesh, hx, 0.0, hz, sx, sz)
               if h2.len > 0 {
                  def int hh = h2[0]
                  def f64 t2 = h2[1]
                  nx = hx+(sx-hx)*(hh == 1 ? t2*0.999 : 1.0)
                  nz = hz+(sz-hz)*(hh == 1 ? t2*0.999 : 1.0)
               } else {
                  nx = hx
                  nz = hz
               }
            }
         }
      }
      _sa(c, i, 2, (nx-x)/dt)
      _sa(c, i, 3, (nz-z)/dt)
      _sa(c, i, 0, nx)
      _sa(c, i, 1, nz)
      i += 1
   }
}

#main {
   ;; Two rows of agents swap sides through each other.
   def ptr c = crowd_new(16)
   mut int i = 0
   while i < 6 {
      def f64 z = float(i)*1.2
      crowd_add(c, 0.0, z, 0.35, 1.5)
      crowd_add(c, 10.0, z+0.6, 0.35, 1.5)
      i += 1
   }
   i = 0
   while i < 12 {
      def f64 z = crowd_z(c, i)
      crowd_target(c, i, i % 2 == 0 ? 10.0 : 0.0, z)
      i += 1
   }
   mut f64 worst = 1e300
   mut int step = 0
   while step < 600 {
      crowd_step(c, 1.0/30.0)
      def f64 g = crowd_min_gap(c)
      if g < worst { worst = g }
      step += 1
   }
   mut int done = 0
   i = 0
   while i < 12 { if crowd_arrived(c, i, 0.5) { done += 1 } i += 1 }
   assert(done == 12, "everyone arrives")
   assert(worst > -0.2, "little overlap")
   crowd_free(c)
   print("✓ core.math.nav.steer self-test passed")
}
