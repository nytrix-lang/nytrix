;; Keywords: 3d gltf glb parse
;; glTF-specific matrix and vector math for column-major transforms.
;; lists with an optional trailing tag, not the generic std matrix shape.
;; References:
;; - core.math.parse.3d
;; - core.math.parse
module core.math.parse.3d.gltf.math(mat4_identity, mat4_mul, node_local_matrix, mat4_apply_pos, mat4_apply_dir, mat4_from_trs, mat4_inverse_affine, mat4_transform_point, mat4_transform_dir, safe_model_mat4)
use core
use core.math

fn mat4_identity() list {
   "Runs the mat4 identity operation."
   [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 1.0, "mat4", 400]
}

@jit
fn mat4_mul(any a, any b) list {
   "Runs the mat4 mul operation."
   def f64 a0 = float(a.get(0, 0.0))
   def f64 a1 = float(a.get(1, 0.0))
   def f64 a2 = float(a.get(2, 0.0))
   def f64 a3 = float(a.get(3, 0.0))
   def f64 a4 = float(a.get(4, 0.0))
   def f64 a5 = float(a.get(5, 0.0))
   def f64 a6 = float(a.get(6, 0.0))
   def f64 a7 = float(a.get(7, 0.0))
   def f64 a8 = float(a.get(8, 0.0))
   def f64 a9 = float(a.get(9, 0.0))
   def f64 a10 = float(a.get(10, 0.0))
   def f64 a11 = float(a.get(11, 0.0))
   def f64 a12 = float(a.get(12, 0.0))
   def f64 a13 = float(a.get(13, 0.0))
   def f64 a14 = float(a.get(14, 0.0))
   def f64 a15 = float(a.get(15, 0.0))
   def f64 b0 = float(b.get(0, 0.0))
   def f64 b1 = float(b.get(1, 0.0))
   def f64 b2 = float(b.get(2, 0.0))
   def f64 b3 = float(b.get(3, 0.0))
   def f64 b4 = float(b.get(4, 0.0))
   def f64 b5 = float(b.get(5, 0.0))
   def f64 b6 = float(b.get(6, 0.0))
   def f64 b7 = float(b.get(7, 0.0))
   def f64 b8 = float(b.get(8, 0.0))
   def f64 b9 = float(b.get(9, 0.0))
   def f64 b10 = float(b.get(10, 0.0))
   def f64 b11 = float(b.get(11, 0.0))
   def f64 b12 = float(b.get(12, 0.0))
   def f64 b13 = float(b.get(13, 0.0))
   def f64 b14 = float(b.get(14, 0.0))
   def f64 b15 = float(b.get(15, 0.0))
   [
      a0*b0 + a4*b1 + a8*b2 + a12*b3,
      a1*b0 + a5*b1 + a9*b2 + a13*b3,
      a2*b0 + a6*b1 + a10*b2 + a14*b3,
      a3*b0 + a7*b1 + a11*b2 + a15*b3,
      a0*b4 + a4*b5 + a8*b6 + a12*b7,
      a1*b4 + a5*b5 + a9*b6 + a13*b7,
      a2*b4 + a6*b5 + a10*b6 + a14*b7,
      a3*b4 + a7*b5 + a11*b6 + a15*b7,
      a0*b8 + a4*b9 + a8*b10 + a12*b11,
      a1*b8 + a5*b9 + a9*b10 + a13*b11,
      a2*b8 + a6*b9 + a10*b10 + a14*b11,
      a3*b8 + a7*b9 + a11*b10 + a15*b11,
      a0*b12 + a4*b13 + a8*b14 + a12*b15,
      a1*b12 + a5*b13 + a9*b14 + a13*b15,
      a2*b12 + a6*b13 + a10*b14 + a14*b15,
      a3*b12 + a7*b13 + a11*b14 + a15*b15,
      "mat4", 400
   ]
}

def list _NODE_DEFAULT_T = [0.0, 0.0, 0.0]
def list _NODE_DEFAULT_S = [1.0, 1.0, 1.0]
def list _NODE_DEFAULT_R = [0.0, 0.0, 0.0, 1.0]

fn node_local_matrix(any node) list {
   "Runs the node local matrix operation."
   if is_dict(node) {
      def raw_m = node.get("matrix")
      if is_list(raw_m) && raw_m.len >= 16 {
         return [
            0.0 + raw_m.get(0, 1.0), 0.0 + raw_m.get(1, 0.0), 0.0 + raw_m.get(2, 0.0), 0.0 + raw_m.get(3, 0.0),
            0.0 + raw_m.get(4, 0.0), 0.0 + raw_m.get(5, 1.0), 0.0 + raw_m.get(6, 0.0), 0.0 + raw_m.get(7, 0.0),
            0.0 + raw_m.get(8, 0.0), 0.0 + raw_m.get(9, 0.0), 0.0 + raw_m.get(10, 1.0), 0.0 + raw_m.get(11, 0.0),
            0.0 + raw_m.get(12, 0.0), 0.0 + raw_m.get(13, 0.0), 0.0 + raw_m.get(14, 0.0), 0.0 + raw_m.get(15, 1.0), "mat4", 400
         ]
      }
      return mat4_from_trs(
         node.get("translation", _NODE_DEFAULT_T),
         node.get("rotation", _NODE_DEFAULT_R),
         node.get("scale", _NODE_DEFAULT_S)
      )
   }
   mat4_from_trs(_NODE_DEFAULT_T, _NODE_DEFAULT_R, _NODE_DEFAULT_S)
}

@jit
fn mat4_apply_pos(any m, any x, any y, any z) list {
   "Runs the mat4 apply pos operation."
   [
      (0.0 + m.get(0 * 4 + 0, 1.0)) * x + (0.0 + m.get(1 * 4 + 0, 0.0)) * y + (0.0 + m.get(2 * 4 + 0, 0.0)) * z + (0.0 + m.get(3 * 4 + 0, 0.0)),
      (0.0 + m.get(0 * 4 + 1, 0.0)) * x + (0.0 + m.get(1 * 4 + 1, 1.0)) * y + (0.0 + m.get(2 * 4 + 1, 0.0)) * z + (0.0 + m.get(3 * 4 + 1, 0.0)),
      (0.0 + m.get(0 * 4 + 2, 0.0)) * x + (0.0 + m.get(1 * 4 + 2, 0.0)) * y + (0.0 + m.get(2 * 4 + 2, 1.0)) * z + (0.0 + m.get(3 * 4 + 2, 0.0))
   ]
}

@jit
fn mat4_apply_dir(any m, any x, any y, any z) list {
   "Runs the mat4 apply dir operation."
   [
      (0.0 + m.get(0 * 4 + 0, 1.0)) * x + (0.0 + m.get(1 * 4 + 0, 0.0)) * y + (0.0 + m.get(2 * 4 + 0, 0.0)) * z,
      (0.0 + m.get(0 * 4 + 1, 0.0)) * x + (0.0 + m.get(1 * 4 + 1, 1.0)) * y + (0.0 + m.get(2 * 4 + 1, 0.0)) * z,
      (0.0 + m.get(0 * 4 + 2, 0.0)) * x + (0.0 + m.get(1 * 4 + 2, 0.0)) * y + (0.0 + m.get(2 * 4 + 2, 1.0)) * z
   ]
}

@jit
fn mat4_from_trs(any t, any r, any s) list {
   "Builds a tagged column-major mat4 from translation, rotation(quat xyzw) and scale lists."
   def f64 tx = float(t.get(0, 0.0))
   def f64 ty = float(t.get(1, 0.0))
   def f64 tz = float(t.get(2, 0.0))
   def f64 sx = float(s.get(0, 1.0))
   def f64 sy = float(s.get(1, 1.0))
   def f64 sz = float(s.get(2, 1.0))
   def f64 qx = float(r.get(0, 0.0))
   def f64 qy = float(r.get(1, 0.0))
   def f64 qz = float(r.get(2, 0.0))
   def f64 qw = float(r.get(3, 1.0))
   def f64 xx = qx*qx
   def f64 yy = qy*qy
   def f64 zz = qz*qz
   def f64 xy = qx*qy
   def f64 xz = qx*qz
   def f64 yz = qy*qz
   def f64 wx = qw*qx
   def f64 wy = qw*qy
   def f64 wz = qw*qz
   [
      (1.0 - 2.0*(yy+zz))*sx, (2.0*(xy+wz))*sx,       (2.0*(xz-wy))*sx,       0.0,
      (2.0*(xy-wz))*sy,       (1.0 - 2.0*(xx+zz))*sy, (2.0*(yz+wx))*sy,       0.0,
      (2.0*(xz+wy))*sz,       (2.0*(yz-wx))*sz,       (1.0 - 2.0*(xx+yy))*sz, 0.0,
      tx,                      ty,                      tz,                      1.0, "mat4", 400 ]
}

fn mat4_inverse_affine(any m) list {
   "Inverts an affine tagged mat4. Returns identity when the matrix is singular."
   if !is_list(m) || m.len < 16 { return mat4_identity() }
   def a00, a01 = 0.0 + m.get(0, 1.0), 0.0 + m.get(4, 0.0)
   def a02 = 0.0 + m.get(8, 0.0)
   def a10 = 0.0 + m.get(1, 0.0)
   def a11 = 0.0 + m.get(5, 1.0)
   def a12 = 0.0 + m.get(9, 0.0)
   def a20 = 0.0 + m.get(2, 0.0)
   def a21 = 0.0 + m.get(6, 0.0)
   def a22 = 0.0 + m.get(10, 1.0)
   def det = a00 * (a11 * a22 - a12 * a21) - a01 * (a10 * a22 - a12 * a20) + a02 * (a10 * a21 - a11 * a20)
   if abs(det) < 0.0000001 { return mat4_identity() }
   def inv_det = 1.0 / det
   def b00 =  (a11 * a22 - a12 * a21) * inv_det
   def b01 = -(a01 * a22 - a02 * a21) * inv_det
   def b02 =  (a01 * a12 - a02 * a11) * inv_det
   def b10 = -(a10 * a22 - a12 * a20) * inv_det
   def b11 =  (a00 * a22 - a02 * a20) * inv_det
   def b12 = -(a00 * a12 - a02 * a10) * inv_det
   def b20 =  (a10 * a21 - a11 * a20) * inv_det
   def b21 = -(a00 * a21 - a01 * a20) * inv_det
   def b22 =  (a00 * a11 - a01 * a10) * inv_det
   def tx = 0.0 + m.get(12, 0.0)
   def ty = 0.0 + m.get(13, 0.0)
   def tz = 0.0 + m.get(14, 0.0)
   def itx = -(b00 * tx + b01 * ty + b02 * tz)
   def ity = -(b10 * tx + b11 * ty + b12 * tz)
   def itz = -(b20 * tx + b21 * ty + b22 * tz)
   [b00, b10, b20, 0.0,
      b01, b11, b21, 0.0,
      b02, b12, b22, 0.0,
      itx, ity, itz, 1.0, "mat4", 400]
}

fn mat4_transform_point(any m, any p) list {
   "Runs the mat4 transform point operation."
   if !is_list(m) || m.len < 16 { return [0.0 + p.get(0,0.0), 0.0 + p.get(1,0.0), 0.0 + p.get(2,0.0)] }
   def x = 0.0 + p.get(0,0.0)
   def y = 0.0 + p.get(1,0.0)
   def z = 0.0 + p.get(2,0.0)
   mat4_apply_pos(m, x, y, z)
}

fn mat4_transform_dir(any m, any d) list {
   "Runs the mat4 transform dir operation."
   if !is_list(m) || m.len < 16 { return [0.0 + d.get(0,0.0), 0.0 + d.get(1,0.0), 0.0 + d.get(2,-1.0)] }
   def x = 0.0 + d.get(0,0.0)
   def y = 0.0 + d.get(1,0.0)
   def z = 0.0 + d.get(2,-1.0)
   mut out = mat4_apply_dir(m, x, y, z)
   def ox, oy = 0.0 + out.get(0,0.0), 0.0 + out.get(1,0.0)
   def oz = 0.0 + out.get(2,0.0)
   def len2 = ox*ox + oy*oy + oz*oz
   if len2 > 0.000001 {
      def inv = 1.0 / sqrt(len2)
      out = [ox*inv, oy*inv, oz*inv]
   }
   out
}

fn safe_model_mat4(any m) list {
   "Normalizes possibly malformed model matrices to a strict 16-float array."
   if !is_list(m) || m.len < 16 { return mat4_identity() }
   [
      float(m.get(0, 1.0)),  float(m.get(1, 0.0)),  float(m.get(2, 0.0)),  float(m.get(3, 0.0)),
      float(m.get(4, 0.0)),  float(m.get(5, 1.0)),  float(m.get(6, 0.0)),  float(m.get(7, 0.0)),
      float(m.get(8, 0.0)),  float(m.get(9, 0.0)),  float(m.get(10, 1.0)),  float(m.get(11, 0.0)),
      float(m.get(12, 0.0)),  float(m.get(13, 0.0)),  float(m.get(14, 0.0)),  float(m.get(15, 1.0))
   ]
}
