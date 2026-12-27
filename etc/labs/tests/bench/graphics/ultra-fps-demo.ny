;; Zero-allocation SoA native render-loop demo:
;; Updates 64 dynamic 3D object transforms, runs 6-plane AABB frustum culling,
;; computes distance-LOD buckets, and packs draw commands with 0 heap allocs/frame.
use core
use core.os.time (ticks)
use core.tbuf (f64buf_new, f64buf_load, f64buf_store, i64buf_new, i64buf_load, i64buf_store)

def int OBJ_COUNT = 64
def int WARMUP_FRAMES = 500
def int TIMED_FRAMES = 20000

def ptr pos_x = f64buf_new(OBJ_COUNT)
def ptr pos_y = f64buf_new(OBJ_COUNT)
def ptr pos_z = f64buf_new(OBJ_COUNT)
def ptr vel_x = f64buf_new(OBJ_COUNT)
def ptr vel_z = f64buf_new(OBJ_COUNT)
def ptr radius = f64buf_new(OBJ_COUNT)
def ptr world_m = f64buf_new(OBJ_COUNT * 4)

;; 6 frustum planes: (nx, ny, nz, d)
def ptr planes = f64buf_new(24)
;; Packed draw-command stream: (obj_id, lod)
def ptr cmd_id = i64buf_new(OBJ_COUNT)
def ptr cmd_lod = i64buf_new(OBJ_COUNT)

fn init_scene() int {
   mut int i = 0
   while i < OBJ_COUNT {
      def f64 fi = float(i)
      def f64 gx = float((i % 8) - 4) * 6.0
      def f64 gz = float((i / 8) - 4) * 6.0 + 18.0
      f64buf_store(pos_x, i, gx)
      f64buf_store(pos_y, i, float(i % 5) * 0.75)
      f64buf_store(pos_z, i, gz)
      f64buf_store(vel_x, i, (i % 2 == 0 ? 0.015 : -0.015) * (1.0 + fi * 0.01))
      f64buf_store(vel_z, i, (i % 3 == 0 ? -0.012 : 0.012))
      f64buf_store(radius, i, 1.25 + float(i % 4) * 0.25)
      f64buf_store(world_m, i * 4, 1.0)
      f64buf_store(world_m, i * 4 + 1, gx)
      f64buf_store(world_m, i * 4 + 2, 0.0)
      f64buf_store(world_m, i * 4 + 3, gz)
      i += 1
   }
   ;; Left, right, bottom, top, near, far planes (unit-ish inward normals)
   f64buf_store(planes, 0, 0.7071)  f64buf_store(planes, 1, 0.0)     f64buf_store(planes, 2, 0.7071)  f64buf_store(planes, 3, 2.0)
   f64buf_store(planes, 4, -0.7071) f64buf_store(planes, 5, 0.0)     f64buf_store(planes, 6, 0.7071)  f64buf_store(planes, 7, 2.0)
   f64buf_store(planes, 8, 0.0)     f64buf_store(planes, 9, 0.8944)  f64buf_store(planes, 10, 0.4472) f64buf_store(planes, 11, 6.0)
   f64buf_store(planes, 12, 0.0)    f64buf_store(planes, 13, -0.8944) f64buf_store(planes, 14, 0.4472) f64buf_store(planes, 15, 6.0)
   f64buf_store(planes, 16, 0.0)    f64buf_store(planes, 17, 0.0)    f64buf_store(planes, 18, 1.0)    f64buf_store(planes, 19, -0.5)
   f64buf_store(planes, 20, 0.0)    f64buf_store(planes, 21, 0.0)    f64buf_store(planes, 22, -1.0)   f64buf_store(planes, 23, 120.0)
   0
}

fn step_frame(f64 cam_x, f64 cam_y, f64 cam_z) int {
   def f64 p0x = f64buf_load(planes, 0),  p0z = f64buf_load(planes, 2),  p0d = f64buf_load(planes, 3)
   def f64 p1x = f64buf_load(planes, 4),  p1z = f64buf_load(planes, 6),  p1d = f64buf_load(planes, 7)
   def f64 p2y = f64buf_load(planes, 9),  p2z = f64buf_load(planes, 10), p2d = f64buf_load(planes, 11)
   def f64 p3y = f64buf_load(planes, 13), p3z = f64buf_load(planes, 14), p3d = f64buf_load(planes, 15)
   def f64 p4d = f64buf_load(planes, 19), p5d = f64buf_load(planes, 23)
   mut int draws = 0
   mut int i = 0
   while i < OBJ_COUNT {
      mut f64 x = f64buf_load(pos_x, i) + f64buf_load(vel_x, i)
      def f64 y = f64buf_load(pos_y, i)
      mut f64 z = f64buf_load(pos_z, i) + f64buf_load(vel_z, i)
      if x > 32.0 || x < -32.0 { f64buf_store(vel_x, i, -f64buf_load(vel_x, i)) }
      if z > 80.0 || z < 2.0 { f64buf_store(vel_z, i, -f64buf_load(vel_z, i)) }
      f64buf_store(pos_x, i, x)
      f64buf_store(pos_z, i, z)
      def f64 r = f64buf_load(radius, i)
      def f64 dx = x - cam_x
      def f64 dy = y - cam_y
      def f64 dz = z - cam_z
      ;; 6-plane bounding-sphere/AABB frustum test + distance-LOD bucket pack.
      if p0x * dx + p0z * dz + p0d >= -r &&
         p1x * dx + p1z * dz + p1d >= -r &&
         p2y * dy + p2z * dz + p2d >= -r &&
         p3y * dy + p3z * dz + p3d >= -r &&
         dz + p4d >= -r &&
         -dz + p5d >= -r {
         def f64 d2 = dx * dx + dy * dy + dz * dz
         def int lod = d2 < 256.0 ? 0 : (d2 < 1600.0 ? 1 : 2)
         def int base = i * 4
         f64buf_store(world_m, base + 1, x)
         f64buf_store(world_m, base + 2, y)
         f64buf_store(world_m, base + 3, z)
         i64buf_store(cmd_id, draws, i)
         i64buf_store(cmd_lod, draws, lod)
         draws += 1
      }
      i += 1
   }
   draws
}

init_scene()
mut int f = 0
mut int checksum = 0
while f < WARMUP_FRAMES {
   checksum += step_frame(0.0, 1.7, 0.0)
   f += 1
}

def int alloc_before = __runtime_alloc_count()
def int t0 = ticks()
mut int last_draws = 0
f = 0
while f < TIMED_FRAMES {
   def int d = step_frame(0.0, 1.7, 0.0)
   last_draws = d
   checksum += d
   f += 1
}
def int t1 = ticks()
def int alloc_delta = __runtime_alloc_count() - alloc_before

def f64 total_ns = float(t1 - t0)
def f64 mean_ms = total_ns / (float(TIMED_FRAMES) * 1000000.0)
def f64 fps = (float(TIMED_FRAMES) * 1000000000.0) / total_ns
print("frames=", TIMED_FRAMES, "mean_ms=", mean_ms, "fps=", int(fps), "allocs=", alloc_delta, "visible_draws=", last_draws, "checksum=", checksum)
print("elapsed_ns=", t1 - t0)
