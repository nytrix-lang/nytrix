;; Keywords: render matrix linear-algebra os ui
;; Matrix construction and transform operations for renderer cameras and models.
;; References:
;; - core.os.render
module core.os.render.viewer.graphics.geometry.matrix(mat4_zero, mat4_identity, mat4_identity_into, mat4_get, mat4_set, mat4_mul, mat4_mul_into, mat4_to_buffer, mat4_from_buffer, mat4_mul_vec4, mat4_add, mat4_translate, mat4_translate_into, mat4_scale, mat4_scale_into, mat4_rotate, mat4_rotate_into, mat4_rotate_x, mat4_rotate_x_into, mat4_rotate_y, mat4_rotate_y_into, mat4_rotate_z, mat4_rotate_z_into, mat4_perspective, mat4_perspective_into, mat4_ortho, mat4_ortho_into, mat4_look_at, mat4_look_at_xyz, mat4_look_at_into, mat4_look_at_into_xyz, mat4_transpose, mat4_inverse, mat4_inverse_into)
use core
use core.mem
use core.math
use core.math.simd as simmd

fn _mat4_zero_raw() list {
   "Returns a zero-initialized 4x4 matrix."
   [4, 4, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0]
}

fn mat4_zero() list { _mat4_zero_raw() }

fn mat4_identity() list {
   "Returns a 4x4 identity matrix."
   mut m = _mat4_zero_raw()
   m[2] = 1.0 m[7] = 1.0 m[12] = 1.0 m[17] = 1.0
   m
}

fn mat4_identity_into(list m) list {
   "Writes the 4x4 identity matrix into `m`."
   mut i = 0 while i < 16 { m[2 + i] = 0.0 i += 1 }
   m[2] = 1.0 m[7] = 1.0 m[12] = 1.0 m[17] = 1.0
   m
}

fn mat4_get(list m, int r, int c, f64 default=0.0) f64 {
   "Returns the 4x4 matrix element at row `r`, column `c`, or `default` when out of bounds."
   if r < 0 || r >= 4 || c < 0 || c >= 4 { return default }
   m[2 + c * 4 + r]
}

fn mat4_set(list m, int r, int c, f64 v) list {
   "Stores `v` at row `r`, column `c` in 4x4 matrix `m` and returns `m`."
   m[2 + c * 4 + r] = v
   m
}

fn mat4_mul(list a, list b) list {
   "Returns the 4x4 matrix product `a * b`."
   mut o = _mat4_zero_raw()
   mat4_mul_into(a, b, o)
   o
}

fn mat4_mul_into(list a, list b, list o) list {
   "Writes the 4x4 matrix product `a * b` into `o` (column-major lists)."
   simmd.mat4_mul(a, b, o)
}

@inline
fn mat4_to_buffer(list m, ptr buf) list {
   "Writes 16 float components from matrix `m` into raw buffer `buf`."
   __mat4_to_buffer(m, buf)
   m
}

@inline
fn mat4_from_buffer(list m, ptr buf) list {
   "Loads 16 float components from raw buffer `buf` into matrix `m`."
   __mat4_from_buffer(m, buf)
   m
}

@inline
fn mat4_mul_vec4(list m, list v) list {
   "Multiplies 4x4 matrix `m` by homogeneous vector `v`."
   ;; The matrix starts with two integer dimensions. Keep all homogeneous
   ;; arithmetic in floating point, including fractional offsets and depth.
   def f64 vx = float(v[0])
   def f64 vy = float(v[1])
   def f64 vz = float(v[2])
   def f64 vw = float(v[3])
   [float(m[2])*vx + float(m[6])*vy + float(m[10])*vz + float(m[14])*vw,
      float(m[3])*vx + float(m[7])*vy + float(m[11])*vz + float(m[15])*vw,
      float(m[4])*vx + float(m[8])*vy + float(m[12])*vz + float(m[16])*vw,
      float(m[5])*vx + float(m[9])*vy + float(m[13])*vz + float(m[17])*vw]
}

fn mat4_add(list a, list b) list {
   "Returns the element-wise sum of 4x4 matrices `a` and `b`."
   mut o = _mat4_zero_raw()
   mut i = 0 while i < 16 { o[2 + i] = a[2+i] + b[2+i] i += 1 }
   o
}

fn mat4_translate(f64 tx, f64 ty, f64 tz) list {
   "Returns a translation matrix for offsets `tx`, `ty`, and `tz`."
   mut m = mat4_identity()
   m[14] = float(tx) m[15] = float(ty) m[16] = float(tz)
   m
}

fn mat4_translate_into(f64 tx, f64 ty, f64 tz, list m) list {
   "Writes a translation matrix into `m`."
   mat4_identity_into(m)
   m[14] = float(tx) m[15] = float(ty) m[16] = float(tz)
   m
}

fn mat4_scale(f64 sx, f64 sy, f64 sz) list {
   "Returns a scaling matrix for factors `sx`, `sy`, and `sz`."
   mut m = _mat4_zero_raw()
   mat4_scale_into(sx, sy, sz, m)
   m
}

fn mat4_scale_into(f64 sx, f64 sy, f64 sz, list m) list {
   "Writes a scaling matrix into `m`."
   mat4_identity_into(m)
   m[2] = float(sx) m[7] = float(sy) m[12] = float(sz)
   m
}

fn mat4_rotate(f64 angle, any axis) list {
   "Returns an axis-angle rotation matrix."
   mut m = _mat4_zero_raw()
   mat4_rotate_into(angle, axis, m)
   m
}

fn mat4_rotate_into(f64 angle, any axis, list m) list {
   "Writes an axis-angle rotation matrix into `m`."
   mut ax, ay, az = 0.0, 0.0, 0.0
   if is_list(axis) || is_tuple(axis) {
      def n = axis.len
      if n == 5 && is_int(axis[0]) && is_int(axis[1]) && axis[0]==1 && axis[1]==3 {
         ax = axis[2] ay = axis[3] az = axis[4]
      } elif n >= 3 {
         ax, ay, az = axis[0], axis[1], axis[2]
      }
   } elif is_dict(axis) {
      ax = axis.get("x", 0.0) ay = axis.get("y", 0.0) az = axis.get("z", 0.0)
   }
   def l = sqrt(ax*ax + ay*ay + az*az)
   mut x, y, z = ax, ay, az
   if l > 0.0001 { def il=1.0/l x *= il y *= il z *= il }
   def s=sin(angle) def c=cos(angle) def oc=1.0-c
   m[2] = x*x*oc + c   m[6] = x*y*oc + z*s m[10] = x*z*oc - y*s m[14] = 0.0
   m[3] = y*x*oc - z*s m[7] = y*y*oc + c   m[11] = y*z*oc + x*s m[15] = 0.0
   m[4] = z*x*oc + y*s m[8] = z*y*oc - x*s m[12] = z*z*oc + c   m[16] = 0.0
   m[5] = 0.0          m[9] = 0.0           m[13] = 0.0          m[17] = 1.0
   m
}

comptime template _mat4_emit_rotate_wrapper(name, name_into){
   fn ${name}(f64 angle) list {
      mut m = _mat4_zero_raw()
      ${name_into}(angle, m)
      m
   }
}

comptime emit _mat4_emit_rotate_wrapper(mat4_rotate_x, mat4_rotate_x_into)
comptime emit _mat4_emit_rotate_wrapper(mat4_rotate_y, mat4_rotate_y_into)
comptime emit _mat4_emit_rotate_wrapper(mat4_rotate_z, mat4_rotate_z_into)

fn mat4_rotate_x_into(f64 angle, list m) list {
   "Writes an X-axis rotation matrix into `m`."
   def s = sin(angle) def c = cos(angle)
   m[2] = 1.0  m[3] = 0.0  m[4] = 0.0 m[5] = 0.0
   m[6] = 0.0  m[7] = c    m[8] = s   m[9] = 0.0
   m[10] = 0.0 m[11] = -s  m[12] = c  m[13] = 0.0
   m[14] = 0.0 m[15] = 0.0 m[16] = 0.0 m[17] = 1.0
   m
}

fn mat4_rotate_y_into(f64 angle, list m) list {
   "Writes a Y-axis rotation matrix into `m`."
   def s = sin(angle) def c = cos(angle)
   m[2] = c    m[3] = 0.0  m[4] = -s  m[5] = 0.0
   m[6] = 0.0  m[7] = 1.0  m[8] = 0.0 m[9] = 0.0
   m[10] = s   m[11] = 0.0 m[12] = c  m[13] = 0.0
   m[14] = 0.0 m[15] = 0.0 m[16] = 0.0 m[17] = 1.0
   m
}

fn mat4_rotate_z_into(f64 angle, list m) list {
   "Writes a Z-axis rotation matrix into `m`."
   def s = sin(angle) def c = cos(angle)
   m[2] = c    m[3] = s    m[4] = 0.0  m[5] = 0.0
   m[6] = -s   m[7] = c    m[8] = 0.0  m[9] = 0.0
   m[10] = 0.0 m[11] = 0.0 m[12] = 1.0 m[13] = 0.0
   m[14] = 0.0 m[15] = 0.0 m[16] = 0.0 m[17] = 1.0
   m
}

fn mat4_perspective(f64 fovy, f64 aspect, f64 near, f64 far) list {
   "Returns a perspective projection matrix in Vulkan clip-space conventions."
   mut m = _mat4_zero_raw()
   mat4_perspective_into(fovy, aspect, near, far, m)
   m
}

fn mat4_perspective_into(f64 fovy, f64 aspect, f64 near, f64 far, list m) list {
   "Writes a perspective projection matrix into `m`."
   def half_fovy = float(fovy) / 2.0
   def f = cos(half_fovy) / sin(half_fovy)
   def nf = float(near) - float(far)
   mut i = 0 while i < 16 { m[2 + i] = 0.0 i += 1 }
   m[2] = f / float(aspect)
   m[7] = f
   m[12] = float(far) / nf
   m[13] = -1.0
   m[16] = (float(far) * float(near)) / nf
   m[17] = 0.0
   m
}

fn mat4_ortho(f64 l, f64 r, f64 b, f64 t, f64 n, f64 f) list {
   "Returns an orthographic projection matrix in Vulkan clip-space conventions."
   mut m = _mat4_zero_raw()
   mat4_ortho_into(l, r, b, t, n, f, m)
   m
}

fn mat4_ortho_into(f64 l, f64 r, f64 b, f64 t, f64 n, f64 f, list m) list {
   "Writes an orthographic projection matrix into `m`."
   def rl = float(r) - float(l)
   def tb = float(t) - float(b)
   def fn_ = float(f) - float(n)
   mut i = 0 while i < 16 { m[2 + i] = 0.0 i += 1 }
   m[2] = 2.0 / rl
   m[7] = 2.0 / tb
   m[12] = -1.0 / fn_
   m[14] = -(float(r) + float(l)) / rl
   m[15] = -(float(t) + float(b)) / tb
   m[16] = -float(n) / fn_
   m[17] = 1.0
   m
}

fn mat4_look_at(any eye, any center, any up) list {
   "Returns a view matrix looking from `eye` toward `center` with `up` direction."
   mut m = _mat4_zero_raw()
   mat4_look_at_into(eye, center, up, m)
   m
}

fn mat4_look_at_xyz(f64 ex, f64 ey, f64 ez, f64 cx, f64 cy, f64 cz, f64 ux, f64 uy, f64 uz) list {
   "Returns a view matrix from explicit eye, center, and up coordinates."
   mut m = _mat4_zero_raw()
   mat4_look_at_into_xyz(ex, ey, ez, cx, cy, cz, ux, uy, uz, m)
   m
}

fn mat4_look_at_into_xyz(f64 ex, f64 ey, f64 ez, f64 cx, f64 cy, f64 cz, f64 ux, f64 uy, f64 uz, list m) list {
   "Writes a view matrix into `m` from explicit eye, center, and up coordinates."
   def fx=cx-ex def fy=cy-ey def fz=cz-ez
   def fl = sqrt(fx*fx + fy*fy + fz*fz)
   if fl < 0.0001 { return mat4_identity_into(m) }
   def ifl=1.0/fl def fnx=fx*ifl def fny=fy*ifl def fnz=fz*ifl
   mut sx, sy, sz = fny*uz-fnz*uy, fnz*ux-fnx*uz, fnx*uy-fny*ux
   mut sl = sqrt(sx*sx + sy*sy + sz*sz)
   if sl <= 0.0001 {
      ;; The view direction is parallel to `up` (a top-down or bottom-up view),
      ;; which leaves the side vector zero and collapses the whole matrix.
      ;; Substitute a perpendicular up: world -Z when looking along +Y-up's
      ;; negative direction, +Z when looking the other way, or +Y when `up` was
      ;; not the Y axis.
      mut nux, nuy, nuz = 0.0, 1.0, 0.0
      if abs(uy) > 0.9 {
         nuy = 0.0
         nuz = (fnx*ux + fny*uy + fnz*uz) < 0.0 ? -1.0 : 1.0
      }
      sx = fny*nuz-fnz*nuy
      sy = fnz*nux-fnx*nuz
      sz = fnx*nuy-fny*nux
      sl = sqrt(sx*sx + sy*sy + sz*sz)
   }
   if sl > 0.0001 { def isl=1.0/sl sx *= isl sy *= isl sz *= isl }
   def ux2=sy*fnz-sz*fny def uy2=sz*fnx-sx*fnz def uz2=sx*fny-sy*fnx
   m[2] = sx    m[6] = sy    m[10] = sz    m[14] = -(sx*ex + sy*ey + sz*ez)
   m[3] = ux2   m[7] = uy2   m[11] = uz2   m[15] = -(ux2*ex + uy2*ey + uz2*ez)
   m[4] = -fnx  m[8] = -fny  m[12] = -fnz  m[16] = fnx*ex + fny*ey + fnz*ez
   m[5] = 0.0   m[9] = 0.0   m[13] = 0.0   m[17] = 1.0
   m
}

fn mat4_look_at_into(any eye, any center, any up, list m) list {
   "Writes a view matrix into `m` from vector inputs."
   mut ex, ey, ez = 0.0, 0.0, 0.0
   if is_list(eye) || is_tuple(eye) {
      def n = eye.len
      if n == 5 && is_int(eye[0]) && is_int(eye[1]) && eye[0]==1 && eye[1]==3 {
         ex = eye[2] ey = eye[3] ez = eye[4]
      } elif n >= 3 {
         ex, ey, ez = eye[0], eye[1], eye[2]
      }
   } elif is_dict(eye) {
      ex = eye.get("x", 0.0) ey = eye.get("y", 0.0) ez = eye.get("z", 0.0)
   }
   mut cx, cy, cz = 0.0, 0.0, 0.0
   if is_list(center) || is_tuple(center) {
      def n = center.len
      if n == 5 && is_int(center[0]) && is_int(center[1]) && center[0]==1 && center[1]==3 {
         cx = center[2] cy = center[3] cz = center[4]
      } elif n >= 3 {
         cx, cy, cz = center[0], center[1], center[2]
      }
   } elif is_dict(center) {
      cx = center.get("x", 0.0) cy = center.get("y", 0.0) cz = center.get("z", 0.0)
   }
   mut ux, uy, uz = 0.0, 0.0, 0.0
   if is_list(up) || is_tuple(up) {
      def n = up.len
      if n == 5 && is_int(up[0]) && is_int(up[1]) && up[0]==1 && up[1]==3 {
         ux = up[2] uy = up[3] uz = up[4]
      } elif n >= 3 {
         ux, uy, uz = up[0], up[1], up[2]
      }
   } elif is_dict(up) {
      ux = up.get("x", 0.0) uy = up.get("y", 0.0) uz = up.get("z", 0.0)
   }
   mat4_look_at_into_xyz(ex, ey, ez, cx, cy, cz, ux, uy, uz, m)
}

fn mat4_transpose(list m) list {
   "Returns the transpose of 4x4 matrix `m`."
   mut o, i = _mat4_zero_raw(), 0 while i < 4 {
      mut j = 0 while j < 4 {
         o[2 + j*4 + i] = m[2 + i*4 + j]
         j += 1
      }
      i += 1
   }
   o
}

fn mat4_inverse(list m) list {
   "Returns the inverse of 4x4 matrix `m`."
   mut o = _mat4_zero_raw()
   mat4_inverse_into(m, o)
   o
}

fn mat4_inverse_into(list src, list dst) list {
   "Writes the inverse of `src` into `dst` and returns `dst`. A singular matrix leaves `dst` unchanged."
   ;; Cofactor expansion over the sixteen elements in storage order. The
   ;; previous version mixed up several cofactors: it returned a wrong last row
   ;; for a plain translation and all zeros for a perspective matrix.
   def f64 m0 = float(src[2])
   def f64 m1 = float(src[3])
   def f64 m2 = float(src[4])
   def f64 m3 = float(src[5])
   def f64 m4 = float(src[6])
   def f64 m5 = float(src[7])
   def f64 m6 = float(src[8])
   def f64 m7 = float(src[9])
   def f64 m8 = float(src[10])
   def f64 m9 = float(src[11])
   def f64 m10 = float(src[12])
   def f64 m11 = float(src[13])
   def f64 m12 = float(src[14])
   def f64 m13 = float(src[15])
   def f64 m14 = float(src[16])
   def f64 m15 = float(src[17])
   def f64 c0 = m5*m10*m15 - m5*m11*m14 - m9*m6*m15 + m9*m7*m14 + m13*m6*m11 - m13*m7*m10
   def f64 c1 = 0.0 - m1*m10*m15 + m1*m11*m14 + m9*m2*m15 - m9*m3*m14 - m13*m2*m11 + m13*m3*m10
   def f64 c2 = m1*m6*m15 - m1*m7*m14 - m5*m2*m15 + m5*m3*m14 + m13*m2*m7 - m13*m3*m6
   def f64 c3 = 0.0 - m1*m6*m11 + m1*m7*m10 + m5*m2*m11 - m5*m3*m10 - m9*m2*m7 + m9*m3*m6
   def f64 c4 = 0.0 - m4*m10*m15 + m4*m11*m14 + m8*m6*m15 - m8*m7*m14 - m12*m6*m11 + m12*m7*m10
   def f64 c5 = m0*m10*m15 - m0*m11*m14 - m8*m2*m15 + m8*m3*m14 + m12*m2*m11 - m12*m3*m10
   def f64 c6 = 0.0 - m0*m6*m15 + m0*m7*m14 + m4*m2*m15 - m4*m3*m14 - m12*m2*m7 + m12*m3*m6
   def f64 c7 = m0*m6*m11 - m0*m7*m10 - m4*m2*m11 + m4*m3*m10 + m8*m2*m7 - m8*m3*m6
   def f64 c8 = m4*m9*m15 - m4*m11*m13 - m8*m5*m15 + m8*m7*m13 + m12*m5*m11 - m12*m7*m9
   def f64 c9 = 0.0 - m0*m9*m15 + m0*m11*m13 + m8*m1*m15 - m8*m3*m13 - m12*m1*m11 + m12*m3*m9
   def f64 c10 = m0*m5*m15 - m0*m7*m13 - m4*m1*m15 + m4*m3*m13 + m12*m1*m7 - m12*m3*m5
   def f64 c11 = 0.0 - m0*m5*m11 + m0*m7*m9 + m4*m1*m11 - m4*m3*m9 - m8*m1*m7 + m8*m3*m5
   def f64 c12 = 0.0 - m4*m9*m14 + m4*m10*m13 + m8*m5*m14 - m8*m6*m13 - m12*m5*m10 + m12*m6*m9
   def f64 c13 = m0*m9*m14 - m0*m10*m13 - m8*m1*m14 + m8*m2*m13 + m12*m1*m10 - m12*m2*m9
   def f64 c14 = 0.0 - m0*m5*m14 + m0*m6*m13 + m4*m1*m14 - m4*m2*m13 - m12*m1*m6 + m12*m2*m5
   def f64 c15 = m0*m5*m10 - m0*m6*m9 - m4*m1*m10 + m4*m2*m9 + m8*m1*m6 - m8*m2*m5
   def f64 det = m0*c0 + m1*c4 + m2*c8 + m3*c12
   if det == 0.0 { return dst }
   def f64 id = 1.0 / det
   dst[2] = c0 * id
   dst[3] = c1 * id
   dst[4] = c2 * id
   dst[5] = c3 * id
   dst[6] = c4 * id
   dst[7] = c5 * id
   dst[8] = c6 * id
   dst[9] = c7 * id
   dst[10] = c8 * id
   dst[11] = c9 * id
   dst[12] = c10 * id
   dst[13] = c11 * id
   dst[14] = c12 * id
   dst[15] = c13 * id
   dst[16] = c14 * id
   dst[17] = c15 * id
   dst
}

#main {
   def zero = mat4_zero()
   assert(zero.len == 18, "mat4 zero shape")
   zero[17] = 1.0
   assert(zero[17] == 1.0, "mat4 raw write capacity")
   def id = mat4_identity()
   assert(id.len == 18 && mat4_get(id, 0, 0) == 1.0 && mat4_get(id, 3, 3) == 1.0, "mat4 identity")
   mat4_set(id, 1, 2, 5.0)
   assert(mat4_get(id, 1, 2) == 5.0 && mat4_get(id, 4, 0, 7.0) == 7.0, "mat4 get set")
   def translated = mat4_translate(2.0, 3.0, 4.0)
   assert(mat4_get(translated, 0, 3) == 2.0 && mat4_get(translated, 2, 3) == 4.0, "mat4 translate")
   def scaled = mat4_scale(2.0, 3.0, 4.0)
   assert(mat4_get(scaled, 0, 0) == 2.0 && mat4_get(scaled, 2, 2) == 4.0, "mat4 scale")
   def prod = mat4_mul(mat4_identity(), translated)
   assert(mat4_get(prod, 0, 3) == 2.0 && mat4_get(prod, 1, 3) == 3.0, "mat4 multiply")
   def vec = mat4_mul_vec4(translated, [1.0, 1.0, 1.0, 1.0])
   assert(vec[0] == 3.0 && vec[1] == 4.0 && vec[2] == 5.0, "mat4 vec4 multiply")
   def buf = malloc(128)
   if !buf { panic("matrix self-test allocation failed") }
   assert(mat4_to_buffer(translated, buf) == translated, "mat4 buffer store returns matrix")
   def roundtrip = mat4_zero()
   assert(mat4_from_buffer(roundtrip, buf) == roundtrip, "mat4 buffer load returns matrix")
   assert(mat4_get(roundtrip, 0, 3) == 2.0 && mat4_get(roundtrip, 2, 3) == 4.0, "mat4 buffer roundtrip")
   free(buf)
   def inv = mat4_inverse(translated)
   assert(abs(mat4_get(inv, 0, 3) + 2.0) < 0.0001, "mat4 inverse")
   print("✓ core.os.render.viewer.graphics.geometry.matrix self-test passed")
}
