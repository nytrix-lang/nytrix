;; Keywords: 3d gltf glb parse
;; Submodule: animation
;; References:
;; - core.math.parse.3d.gltf
module core.math.parse.3d.gltf.animation(_gltf_read_mat4_accessor_value, _gltf_mat4_transpose, _gltf_pack_skin_sidecars, gltf_skin_joint_mats, _gltf_skin_inv_bind_mats, _gltf_mesh_inv_key, _gltf_mesh_inv_cached, _gltf_pack_skin_mat_slab, _gltf_write_skin_mat_slab, _gltf_skin_mats_cache_record, gltf_free_skin_mats_cache, _gltf_apply_skinning_slab, _gltf_skin_weighted_mat4_vec3, _gltf_apply_skinning_fallback, gltf_apply_skinning, gltf_skin_count, gltf_skin_info, gltf_morph_target_count, _gltf_mesh_morph_weights, _gltf_collect_morph_targets, _gltf_release_morph_targets, _gltf_read_acc_f32, _gltf_read_acc_components, _gltf_read_acc_scalar_tuple, _gltf_read_anim_tuple, _gltf_lerp_vec, _gltf_nlerp_quat, _gltf_normalize_quat, _gltf_read_norm_i16_quat, _gltf_find_time_bracket, _gltf_sample_channel, gltf_animation_count, _gltf_animation_duration_from_anim, _gltf_animation_duration_from_samples, gltf_animation_info, _gltf_anim_fast_records, _gltf_anim_record_bracket, _gltf_anim_clean_tiny, _gltf_anim_fast_value, _gltf_sample_animation_fast, _gltf_anim_sample_component_count, _gltf_anim_store_override, gltf_sample_animation, gltf_sample_animation_into, gltf_sample_animation_merged, gltf_sample_animation_merged_raw, gltf_rebuild_animated_mats_raw, gltf_apply_morph_weights, _gltf_build_node_world_mats_animated_fast, gltf_rebuild_animated_mats, _gltf_anim_fast_tuple_into, _gltf_anim_fast_value_into, _gltf_anim_trs_world_into, _gltf_anim_matrix_owned, _gltf_anim_mul_into, _gltf_anim_zero3, _gltf_anim_one3, _gltf_anim_one_quat, _gltf_acc_read_comp, _gltf_norm_i16_quat_comp, _gltf_sample_channel_into, _gltf_skin_joint_slab_fill_fast, gltf_skin_palette)
use core
use core.math.bin
use core.math
use core.math.float (is_nan, is_inf)
use core.str as str
use core.common as common
use core.cache as cache
use core.math.parse.3d.gltf.math as gltf_math
use core.math.parse.3d.gltf.shared as shr
use core.math.parse.3d.gltf.load as ld
use core.math.parse.3d.gltf.material as mat

fn _gltf_read_mat4_accessor_value(any res, int idx) list<any> {
   if !is_dict(res) { return gltf_math.mat4_identity() }
   def ptr = res.get("ptr", 0)
   if !ptr { return gltf_math.mat4_identity() }
   def stride = int(res.get("stride", 64))
   def off = idx * stride
   [
      load32_f32(ptr, off + 0), load32_f32(ptr, off + 4), load32_f32(ptr, off + 8), load32_f32(ptr, off + 12),
      load32_f32(ptr, off + 16), load32_f32(ptr, off + 20), load32_f32(ptr, off + 24), load32_f32(ptr, off + 28),
      load32_f32(ptr, off + 32), load32_f32(ptr, off + 36), load32_f32(ptr, off + 40), load32_f32(ptr, off + 44),
      load32_f32(ptr, off + 48), load32_f32(ptr, off + 52), load32_f32(ptr, off + 56), load32_f32(ptr, off + 60),
      "mat4", 400
   ]
}

fn _gltf_mat4_transpose(any m) list<any> {
   if !is_list(m) || m.len < 16 { return gltf_math.mat4_identity() }
   [
      m.get(0, 1.0), m.get(4, 0.0), m.get(8, 0.0), m.get(12, 0.0),
      m.get(1, 0.0), m.get(5, 1.0), m.get(9, 0.0), m.get(13, 0.0),
      m.get(2, 0.0), m.get(6, 0.0), m.get(10, 1.0), m.get(14, 0.0),
      m.get(3, 0.0), m.get(7, 0.0), m.get(11, 0.0), m.get(15, 1.0),
      "mat4", 400
   ]
}

fn _gltf_pack_skin_sidecars(dict g, any data, int joints_acc_idx, int weights_acc_idx, int count) any {
   if count <= 0 { return 0 }
   def joints_res = ld._gltf_resolve_accessor_data(g, joints_acc_idx, data)
   def weights_res = ld._gltf_resolve_accessor_data(g, weights_acc_idx, data)
   if !is_dict(joints_res) || !is_dict(weights_res) {
      ld._gltf_release_accessor_data(joints_res)
      ld._gltf_release_accessor_data(weights_res)
      return 0
   }
   def joints_cnt = int(joints_res.get("count", 0))
   def weights_cnt = int(weights_res.get("count", 0))
   def source_limit = min(joints_cnt, weights_cnt)
   def joints_ptr = joints_res.get("ptr", 0)
   def weights_ptr = weights_res.get("ptr", 0)
   def joints_comp = int(joints_res.get("comp", 0))
   def weights_comp = int(weights_res.get("comp", 0))
   def joints_stride = int(joints_res.get("stride", 0))
   def weights_stride = int(weights_res.get("stride", 0))
   def weights_norm = weights_res.get("normalized", false)
   def int use_count = int(min(count, source_limit))
   if !joints_ptr || !weights_ptr || use_count <= 0 || source_limit <= 0 {
      ld._gltf_release_accessor_data(joints_res)
      ld._gltf_release_accessor_data(weights_res)
      return 0
   }
   def joints_sidecar = malloc(use_count * 16)
   def weights_sidecar = malloc(use_count * 16 + 64)
   if !joints_sidecar || !weights_sidecar {
      if joints_sidecar { free(joints_sidecar) }
      if weights_sidecar { free(weights_sidecar) }
      ld._gltf_release_accessor_data(joints_res)
      ld._gltf_release_accessor_data(weights_res)
      return 0
   }
   def int joints_width = shr._gltf_comp_size(joints_comp)
   def bool joints_unsigned = joints_comp == GLTF_COMP_UBYTE || joints_comp == GLTF_COMP_USHORT || joints_comp == GLTF_COMP_UINT
   def bool joints_tight = joints_unsigned && joints_width > 0 && joints_stride == joints_width * 4
   def bool weights_f32_tight = weights_comp == GLTF_COMP_FLOAT && !weights_norm && weights_stride > 0
   if joints_tight && weights_f32_tight {
      if copy_uint_strided(joints_sidecar, 4, joints_ptr, joints_width, joints_width, use_count * 4) &&
      copy_strided32(weights_sidecar, 16, weights_ptr, weights_stride, use_count, 4) {
         def pad_ptr = ptr_add(weights_sidecar, use_count * 16)
         def scratch_ptr = ptr_add(pad_ptr, 16)
         memset(pad_ptr, 0, 64)
         mut single_fast = false
         if bounds_strided3_f32(weights_sidecar, 16, use_count, scratch_ptr) {
            def f64 min_w0 = load64_f64(scratch_ptr, 0)
            def f64 min_w1 = load64_f64(scratch_ptr, 8)
            def f64 min_w2 = load64_f64(scratch_ptr, 16)
            def f64 max_w0 = load64_f64(scratch_ptr, 24)
            def f64 max_w1 = load64_f64(scratch_ptr, 32)
            def f64 max_w2 = load64_f64(scratch_ptr, 40)
            if min_w0 >= 0.999 && max_w0 >= 0.999 && max_w0 <= 1.0001 && max_w1 >= -0.0001 && min_w1 >= -0.0001 && max_w1 <= 0.0001 && max_w2 >= -0.0001 && min_w2 >= -0.0001 && max_w2 <= 0.0001 {
               if bounds_strided3_f32(ptr_add(weights_sidecar, 12), 16, use_count, scratch_ptr) {
                  def f64 min_w3 = load64_f64(scratch_ptr, 0)
                  def f64 max_w3 = load64_f64(scratch_ptr, 24)
                  single_fast = min_w3 >= -0.0001 && max_w3 >= -0.0001 && max_w3 <= 0.0001
               }
            }
         }
         ld._gltf_release_accessor_data(joints_res)
         ld._gltf_release_accessor_data(weights_res)
         return {"joints_ptr": joints_sidecar, "weights_ptr": weights_sidecar, "count": use_count, "single_influence": single_fast}
      }
   }
   memset(joints_sidecar, 0, use_count * 16)
   memset(weights_sidecar, 0, use_count * 16)
   mut single_influence = true
   mut vi = 0
   while vi < use_count {
      def joff, woff = vi * joints_stride, vi * weights_stride
      mut sj0 = 0
      mut f64 sw0 = 0.0
      mut f64 sw1 = 0.0
      mut f64 sw2 = 0.0
      mut f64 sw3 = 0.0
      mut k = 0
      while k < 4 {
         mut jv = 0
         if joints_comp == GLTF_COMP_UBYTE { jv = load8(joints_ptr, joff + k) }
         elif joints_comp == GLTF_COMP_USHORT { jv = u16le(joints_ptr, joff + k * 2) }
         elif joints_comp == GLTF_COMP_UINT { jv = u32le(joints_ptr, joff + k * 4) }
         elif joints_comp == GLTF_COMP_BYTE {
            def raw = int(load8(joints_ptr, joff + k))
            jv = raw >= 128 ? raw - 256 : raw
         } else {
            jv = 0
         }
         store32(joints_sidecar, int(jv), vi * 16 + k * 4)
         if k == 0 { sj0 = int(jv) }
         def f64 wv = shr._gltf_read_f32_acc(
            weights_ptr,
            woff + k * max(1, shr._gltf_comp_size(weights_comp)),
            weights_comp,
            weights_norm
         )
         if k == 0 { sw0 = wv }
         elif k == 1 { sw1 = wv }
         elif k == 2 { sw2 = wv }
         else { sw3 = wv }
         store32_f32(weights_sidecar, wv, vi * 16 + k * 4)
         k += 1
      }
      if single_influence && !(sj0 >= 0 && sw0 >= 0.999 && abs(sw1) <= 0.0001 && abs(sw2) <= 0.0001 && abs(sw3) <= 0.0001) { single_influence = false }
      vi += 1
   }
   ld._gltf_release_accessor_data(joints_res)
   ld._gltf_release_accessor_data(weights_res)
   return {"joints_ptr": joints_sidecar, "weights_ptr": weights_sidecar, "count": use_count, "single_influence": single_influence}
}

def list _GLTF_DEFAULT_T = [0.0, 0.0, 0.0]
def list _GLTF_DEFAULT_R = [0.0, 0.0, 0.0, 1.0]
def list _GLTF_DEFAULT_S = [1.0, 1.0, 1.0]

fn gltf_skin_joint_mats(any gltf_data, int skin_idx, dict node_world_mats, any mesh_node_world=0) list {
   "Builds mesh-local skin joint matrices for the given skin."
   def skin = gltf_skin_info(gltf_data, skin_idx)
   if !is_dict(skin) { return [] }
   def joints = skin.get("joints", [])
   if !is_list(joints) || joints.len == 0 { return [] }
   def joints_n = joints.len
   def inv_bind_mats = _gltf_skin_inv_bind_mats(gltf_data, skin_idx)
   def skin_no_mesh_inv = shr._gltf_skin_no_mesh_inv_enabled()
   def skin_transpose_inv_bind = shr._gltf_skin_transpose_inv_bind_enabled()
   def skin_invbind_first = shr._gltf_skin_invbind_first_enabled()
   def id_m = gltf_math.mat4_identity()
   def mesh_inv = skin_no_mesh_inv ? id_m : _gltf_mesh_inv_cached(mesh_node_world)
   def world_list = is_dict(node_world_mats) ? node_world_mats.get("__world_list", 0) : 0
   mut out = list(joints_n)
   __list_set_len(out, joints_n)
   mut ji = 0
   while ji < joints_n {
      def joint_idx = int(joints.get(ji, -1))
      def joint_world = (is_list(world_list) && joint_idx >= 0 && joint_idx < world_list.len && is_list(world_list.get(joint_idx, 0))) ? world_list.get(joint_idx, id_m) : node_world_mats.get(joint_idx, id_m)
      mut inv_bind = inv_bind_mats.get(ji, id_m)
      if skin_transpose_inv_bind { inv_bind = _gltf_mat4_transpose(inv_bind) }
      mut jm = skin_invbind_first ? gltf_math.mat4_mul(inv_bind, joint_world) : gltf_math.mat4_mul(joint_world, inv_bind)
      jm = gltf_math.mat4_mul(mesh_inv, jm)
      out[ji] = jm
      ji += 1
   }
   out
}

fn _gltf_skin_inv_bind_mats(any gltf_data, int skin_idx) list {
   shr._gltf_ensure_caches()
   def skin = gltf_skin_info(gltf_data, skin_idx)
   if !is_dict(skin) { return [] }
   def joints = skin.get("joints", [])
   def joints_n = is_list(joints) ? joints.len : 0
   if joints_n <= 0 { return [] }
   def g = gltf_data.get("gltf", 0)
   def data = ld._gltf_primary_data_ptr(gltf_data)
   def inv_bind_acc = int(skin.get("inverse_bind_accessor", -1))
   def source_key = to_str(gltf_data.get("source_path", "")) + "|" + to_str(gltf_data.get("base_path", ""))
   def key = source_key + ":" + to_str(to_int(data)) + ":" + to_str(int(skin_idx)) + ":" + to_str(inv_bind_acc) + ":" + to_str(joints_n)
   def cached = _gltf_skin_inv_bind_cache.get(key, 0)
   if is_list(cached) && cached.len == joints_n { return cached }
   def inv_bind_res = ld._gltf_resolve_accessor_data(g, inv_bind_acc, data)
   mut mats = list(joints_n)
   __list_set_len(mats, joints_n)
   mut ji = 0
   while ji < joints_n {
      if is_dict(inv_bind_res) && ji < int(inv_bind_res.get("count", 0)) { mats[ji] = _gltf_read_mat4_accessor_value(inv_bind_res, ji) } else { mats[ji] = gltf_math.mat4_identity() }
      ji += 1
   }
   ld._gltf_release_accessor_data(inv_bind_res)
   _gltf_skin_inv_bind_cache = cache.cache_put_reset(shr._gltf_skin_inv_bind_cache, key, mats, shr._GLTF_CACHE_LIMIT_SMALL, 32)
   mats
}

fn _gltf_mesh_inv_key(any mesh_node_world) str {
   mut key = "mesh_inv"
   mut i = 0
   while i < 16 {
      key = key + ":" + to_str(float(mesh_node_world.get(i, (i == 0 || i == 5 || i == 10 || i == 15) ? 1.0 : 0.0)))
      i += 1
   }
   key
}

fn _gltf_mesh_inv_cached(any mesh_node_world) list {
   shr._gltf_ensure_caches()
   if !is_list(mesh_node_world) || mesh_node_world.len < 16 { return gltf_math.mat4_identity() }
   def key = _gltf_mesh_inv_key(mesh_node_world)
   def cached = _gltf_mesh_inv_cache.get(key, 0)
   if is_list(cached) { return cached }
   def inv = gltf_math.mat4_inverse_affine(mesh_node_world)
   _gltf_mesh_inv_cache = cache.cache_put_reset(shr._gltf_mesh_inv_cache, key, inv, shr._GLTF_CACHE_LIMIT_SMALL, 32)
   inv
}

fn _gltf_pack_skin_mat_slab(any skin_mats) any {
   if !is_list(skin_mats) { return 0 }
   def count = skin_mats.len
   if count <= 0 { return 0 }
   def slab = malloc(count * 64)
   if !slab { return 0 }
   if !_gltf_write_skin_mat_slab(skin_mats, slab) {
      free(slab)
      return 0
   }
   slab
}

fn _gltf_write_skin_mat_slab(any skin_mats, any slab) bool {
   if !is_list(skin_mats) || !slab { return false }
   def count = skin_mats.len
   mut i = 0
   while i < count {
      def m = skin_mats[i]
      def any base = ptr_add(slab, i * 64)
      if is_list(m) {
         mut j = 0
         while j < 16 {
            store32_f32(base, float(m.get(j, (j == 0 || j == 5 || j == 10 || j == 15) ? 1.0 : 0.0)), j * 4)
            j += 1
         }
      } else {
         memset(base, 0, 64)
         store32_f32(base, 1.0, 0)
         store32_f32(base, 1.0, 20)
         store32_f32(base, 1.0, 40)
         store32_f32(base, 1.0, 60)
      }
      i += 1
   }
   true
}

fn _gltf_skin_joint_slab_fast(any gltf_data, int skin_idx, dict node_world_mats, any mesh_bind_world) list {
   "Computes the skin joint matrix slab directly from the world and inverse-bind matrices. Returns [slab, count] or 0 when the generic path is needed."
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def skins = g.get("skins", 0)
   if !is_list(skins) || skin_idx < 0 || skin_idx >= skins.len { return 0 }
   def skin = skins.get(skin_idx, 0)
   if !is_dict(skin) { return 0 }
   def joints = skin.get("joints", 0)
   if !is_list(joints) || joints.len == 0 { return 0 }
   def joints_n = joints.len
   def slab = malloc(joints_n * 64)
   if !slab { return 0 }
   if !_gltf_skin_joint_slab_fill_fast(gltf_data, skin_idx, node_world_mats, mesh_bind_world, slab, joints_n) {
      free(slab)
      return 0
   }
   [slab, joints_n]
}

fn _gltf_skin_raw_data(any gltf_data, int skin_idx, any g) ptr {
   mut tbl = gltf_data.get("__skin_raw_data", 0)
   if !is_dict(tbl) {
      tbl = dict(8)
      gltf_data["__skin_raw_data"] = tbl
   }
   def existing = tbl.get(skin_idx, 0)
   def ptr ex = __ffi_untag_ptr(existing)
   if ex { return ex }
   def skins = g.get("skins", 0)
   if !is_list(skins) || skin_idx < 0 || skin_idx >= skins.len { return 0 }
   def skin = skins.get(skin_idx, 0)
   if !is_dict(skin) { return 0 }
   def joints = skin.get("joints", 0)
   if !is_list(joints) || joints.len <= 0 { return 0 }
   def int joints_n = joints.len
   def inv_bind_mats = _gltf_skin_inv_bind_mats(gltf_data, skin_idx)
   if !is_list(inv_bind_mats) || inv_bind_mats.len < joints_n { return 0 }
   def ptr rp = malloc(32)
   def ptr jp = malloc(joints_n * 8)
   def ptr ip = malloc(joints_n * 128)
   if !rp || !jp || !ip {
      if rp { free(rp) }
      if jp { free(jp) }
      if ip { free(ip) }
      return 0
   }
   mut ji = 0
   while ji < joints_n {
      store64(jp, int(joints.get(ji, -1)), ji * 8)
      def ib = inv_bind_mats.get(ji, 0)
      mut k = 0
      while k < 16 {
         def v = is_list(ib) ? float(ib.get(k, 0.0)) : 0.0
         store64_f64(ip, v, ji * 128 + k * 8)
         k += 1
      }
      ji += 1
   }
   store64(rp, int(jp), 0)
   store64(rp, joints_n, 8)
   store64(rp, int(ip), 16)
   tbl[skin_idx] = rp
   rp
}

@jit
fn _gltf_skin_joint_slab_fill_raw(ptr world_mats, int mesh_node, ptr raw_skin, ptr slab, int node_count) bool {
   if !world_mats || !raw_skin || !slab || mesh_node < 0 { return false }
   def ptr jp = load64(raw_skin, 0)
   def int joints_n = int(load64(raw_skin, 8))
   def ptr ip = load64(raw_skin, 16)
   def ptr mw = world_mats + mesh_node * 128
   def f64 a00 = load64_f64(mw, 0)
   def f64 a01 = load64_f64(mw, 32)
   def f64 a02 = load64_f64(mw, 64)
   def f64 a10 = load64_f64(mw, 8)
   def f64 a11 = load64_f64(mw, 40)
   def f64 a12 = load64_f64(mw, 72)
   def f64 a20 = load64_f64(mw, 16)
   def f64 a21 = load64_f64(mw, 48)
   def f64 a22 = load64_f64(mw, 80)
   def f64 det = a00 * (a11 * a22 - a12 * a21) - a01 * (a10 * a22 - a12 * a20) + a02 * (a10 * a21 - a11 * a20)
   def f64 idet = abs(det) < 0.0000001 ? 0.0 : 1.0 / det
   def f64 b00 = idet == 0.0 ? 1.0 : (a11 * a22 - a12 * a21) * idet
   def f64 b01 = idet == 0.0 ? 0.0 : -(a01 * a22 - a02 * a21) * idet
   def f64 b02 = idet == 0.0 ? 0.0 : (a01 * a12 - a02 * a11) * idet
   def f64 b10 = idet == 0.0 ? 0.0 : -(a10 * a22 - a12 * a20) * idet
   def f64 b11 = idet == 0.0 ? 1.0 : (a00 * a22 - a02 * a20) * idet
   def f64 b12 = idet == 0.0 ? 0.0 : -(a00 * a12 - a02 * a10) * idet
   def f64 b20 = idet == 0.0 ? 0.0 : (a10 * a21 - a11 * a20) * idet
   def f64 b21 = idet == 0.0 ? 0.0 : -(a00 * a21 - a01 * a20) * idet
   def f64 b22 = idet == 0.0 ? 1.0 : (a00 * a11 - a01 * a10) * idet
   def f64 txm = load64_f64(mw, 96)
   def f64 tym = load64_f64(mw, 104)
   def f64 tzm = load64_f64(mw, 112)
   def f64 itx = idet == 0.0 ? 0.0 : -(b00 * txm + b01 * tym + b02 * tzm)
   def f64 ity = idet == 0.0 ? 0.0 : -(b10 * txm + b11 * tym + b12 * tzm)
   def f64 itz = idet == 0.0 ? 0.0 : -(b20 * txm + b21 * tym + b22 * tzm)
   def f64 m0 = b00
   def f64 m1 = b10
   def f64 m2 = b20
   def f64 m3 = 0.0
   def f64 m4 = b01
   def f64 m5 = b11
   def f64 m6 = b21
   def f64 m7 = 0.0
   def f64 m8 = b02
   def f64 m9 = b12
   def f64 m10 = b22
   def f64 m11 = 0.0
   def f64 m12 = itx
   def f64 m13 = ity
   def f64 m14 = itz
   def f64 m15 = 1.0
   mut ji = 0
   while ji < joints_n {
      def int jidx = int(load64(jp, ji * 8))
      if jidx < 0 || jidx >= node_count { return false }
      def ptr jw = world_mats + jidx * 128
      def ptr ib = ip + ji * 128
      def f64 a0 = load64_f64(jw, 0)
      def f64 a1 = load64_f64(jw, 8)
      def f64 a2 = load64_f64(jw, 16)
      def f64 a3 = load64_f64(jw, 24)
      def f64 a4 = load64_f64(jw, 32)
      def f64 a5 = load64_f64(jw, 40)
      def f64 a6 = load64_f64(jw, 48)
      def f64 a7 = load64_f64(jw, 56)
      def f64 a8 = load64_f64(jw, 64)
      def f64 a9 = load64_f64(jw, 72)
      def f64 a10 = load64_f64(jw, 80)
      def f64 a11 = load64_f64(jw, 88)
      def f64 a12 = load64_f64(jw, 96)
      def f64 a13 = load64_f64(jw, 104)
      def f64 a14 = load64_f64(jw, 112)
      def f64 a15 = load64_f64(jw, 120)
      def f64 b0 = load64_f64(ib, 0)
      def f64 b1 = load64_f64(ib, 8)
      def f64 b2 = load64_f64(ib, 16)
      def f64 b3 = load64_f64(ib, 24)
      def f64 b4 = load64_f64(ib, 32)
      def f64 b5 = load64_f64(ib, 40)
      def f64 b6 = load64_f64(ib, 48)
      def f64 b7 = load64_f64(ib, 56)
      def f64 b8 = load64_f64(ib, 64)
      def f64 b9 = load64_f64(ib, 72)
      def f64 b10 = load64_f64(ib, 80)
      def f64 b11 = load64_f64(ib, 88)
      def f64 b12 = load64_f64(ib, 96)
      def f64 b13 = load64_f64(ib, 104)
      def f64 b14 = load64_f64(ib, 112)
      def f64 b15 = load64_f64(ib, 120)
      def f64 t0 = a0 * b0 + a4 * b1 + a8 * b2 + a12 * b3
      def f64 t1 = a1 * b0 + a5 * b1 + a9 * b2 + a13 * b3
      def f64 t2 = a2 * b0 + a6 * b1 + a10 * b2 + a14 * b3
      def f64 t3 = a3 * b0 + a7 * b1 + a11 * b2 + a15 * b3
      def f64 t4 = a0 * b4 + a4 * b5 + a8 * b6 + a12 * b7
      def f64 t5 = a1 * b4 + a5 * b5 + a9 * b6 + a13 * b7
      def f64 t6 = a2 * b4 + a6 * b5 + a10 * b6 + a14 * b7
      def f64 t7 = a3 * b4 + a7 * b5 + a11 * b6 + a15 * b7
      def f64 t8 = a0 * b8 + a4 * b9 + a8 * b10 + a12 * b11
      def f64 t9 = a1 * b8 + a5 * b9 + a9 * b10 + a13 * b11
      def f64 t10 = a2 * b8 + a6 * b9 + a10 * b10 + a14 * b11
      def f64 t11 = a3 * b8 + a7 * b9 + a11 * b10 + a15 * b11
      def f64 t12 = a0 * b12 + a4 * b13 + a8 * b14 + a12 * b15
      def f64 t13 = a1 * b12 + a5 * b13 + a9 * b14 + a13 * b15
      def f64 t14 = a2 * b12 + a6 * b13 + a10 * b14 + a14 * b15
      def f64 t15 = a3 * b12 + a7 * b13 + a11 * b14 + a15 * b15
      def ptr base = slab + ji * 64
      store32_f32(base, m0 * t0 + m4 * t1 + m8 * t2 + m12 * t3, 0)
      store32_f32(base, m1 * t0 + m5 * t1 + m9 * t2 + m13 * t3, 4)
      store32_f32(base, m2 * t0 + m6 * t1 + m10 * t2 + m14 * t3, 8)
      store32_f32(base, m3 * t0 + m7 * t1 + m11 * t2 + m15 * t3, 12)
      store32_f32(base, m0 * t4 + m4 * t5 + m8 * t6 + m12 * t7, 16)
      store32_f32(base, m1 * t4 + m5 * t5 + m9 * t6 + m13 * t7, 20)
      store32_f32(base, m2 * t4 + m6 * t5 + m10 * t6 + m14 * t7, 24)
      store32_f32(base, m3 * t4 + m7 * t5 + m11 * t6 + m15 * t7, 28)
      store32_f32(base, m0 * t8 + m4 * t9 + m8 * t10 + m12 * t11, 32)
      store32_f32(base, m1 * t8 + m5 * t9 + m9 * t10 + m13 * t11, 36)
      store32_f32(base, m2 * t8 + m6 * t9 + m10 * t10 + m14 * t11, 40)
      store32_f32(base, m3 * t8 + m7 * t9 + m11 * t10 + m15 * t11, 44)
      store32_f32(base, m0 * t12 + m4 * t13 + m8 * t14 + m12 * t15, 48)
      store32_f32(base, m1 * t12 + m5 * t13 + m9 * t14 + m13 * t15, 52)
      store32_f32(base, m2 * t12 + m6 * t13 + m10 * t14 + m14 * t15, 56)
      store32_f32(base, m3 * t12 + m7 * t13 + m11 * t14 + m15 * t15, 60)
      ji += 1
   }
   true
}

fn _gltf_skin_mats_cache_record_raw(any gltf_data, int skin_idx, any g, ptr world_mats, int mesh_node, any skin_mats_cache, int node_count) any {
   def raw_skin = _gltf_skin_raw_data(gltf_data, skin_idx, g)
   def ptr rp = __ffi_untag_ptr(raw_skin)
   if !rp { return 0 }
   def int joints_n = int(load64(rp, 8))
   if is_dict(skin_mats_cache) {
      def cached = skin_mats_cache.get(skin_idx, 0)
      if is_list(cached) && cached.len >= 4 && is_int(cached.get(0, -1)) && int(cached.get(0, -1)) == 0 {
         def slab0 = cached.get(1, 0)
         def count0 = int(cached.get(2, 0))
         if slab0 && count0 > 0 && count0 == joints_n {
            if _gltf_skin_joint_slab_fill_raw(world_mats, mesh_node, rp, slab0, node_count) {
               return cached
            }
            free(slab0)
            cached[1] = 0
            cached[2] = 0
         }
      }
   }
   def slab = malloc(joints_n * 64)
   if !slab { return 0 }
   if !_gltf_skin_joint_slab_fill_raw(world_mats, mesh_node, rp, slab, node_count) {
      free(slab)
      return 0
   }
   def dest = is_dict(skin_mats_cache) ? skin_mats_cache.get(skin_idx, 0) : 0
   if is_list(dest) && dest.len >= 4 && is_int(dest.get(0, -1)) && int(dest.get(0, -1)) == 0 {
      dest[0] = 0
      dest[1] = slab
      dest[2] = joints_n
      dest[3] = 0
      return dest
   }
   def rec = [0, slab, joints_n, 0]
   if is_dict(skin_mats_cache) { skin_mats_cache[skin_idx] = rec }
   rec
}

@jit
fn _gltf_skin_joint_slab_fill_fast(any gltf_data, int skin_idx, dict node_world_mats, any mesh_bind_world, any slab, int expect_joints) bool {
   "Rewrites an existing skin joint matrix slab in place. False falls back to the generic path."
   if shr._gltf_skin_no_mesh_inv_enabled() || shr._gltf_skin_transpose_inv_bind_enabled() || shr._gltf_skin_invbind_first_enabled() { return false }
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) || !slab { return false }
   def skins = g.get("skins", 0)
   if !is_list(skins) || skin_idx < 0 || skin_idx >= skins.len { return false }
   def skin = skins.get(skin_idx, 0)
   if !is_dict(skin) { return false }
   def joints = skin.get("joints", 0)
   if !is_list(joints) || joints.len == 0 || joints.len != expect_joints { return false }
   def joints_n = joints.len
   def inv_bind_mats = _gltf_skin_inv_bind_mats(gltf_data, skin_idx)
   if !is_list(inv_bind_mats) || inv_bind_mats.len < joints_n { return false }
   if !is_list(mesh_bind_world) || mesh_bind_world.len < 16 { return false }
   def world_list = is_dict(node_world_mats) ? node_world_mats.get("__world_list", 0) : 0
   def f64 a00 = 1.0 + float(mesh_bind_world.get(0, 1.0)) - 1.0
   def f64 a01 = float(mesh_bind_world.get(4, 0.0))
   def f64 a02 = float(mesh_bind_world.get(8, 0.0))
   def f64 a10 = float(mesh_bind_world.get(1, 0.0))
   def f64 a11 = float(mesh_bind_world.get(5, 1.0))
   def f64 a12 = float(mesh_bind_world.get(9, 0.0))
   def f64 a20 = float(mesh_bind_world.get(2, 0.0))
   def f64 a21 = float(mesh_bind_world.get(6, 0.0))
   def f64 a22 = float(mesh_bind_world.get(10, 1.0))
   def f64 idet = abs(a00 * (a11 * a22 - a12 * a21) - a01 * (a10 * a22 - a12 * a20) + a02 * (a10 * a21 - a11 * a20)) < 0.0000001 ? 0.0 : 1.0 / (a00 * (a11 * a22 - a12 * a21) - a01 * (a10 * a22 - a12 * a20) + a02 * (a10 * a21 - a11 * a20))
   def f64 b00 = idet == 0.0 ? 1.0 : (a11 * a22 - a12 * a21) * idet
   def f64 b01 = idet == 0.0 ? 0.0 : -(a01 * a22 - a02 * a21) * idet
   def f64 b02 = idet == 0.0 ? 0.0 : (a01 * a12 - a02 * a11) * idet
   def f64 b10 = idet == 0.0 ? 0.0 : -(a10 * a22 - a12 * a20) * idet
   def f64 b11 = idet == 0.0 ? 1.0 : (a00 * a22 - a02 * a20) * idet
   def f64 b12 = idet == 0.0 ? 0.0 : -(a00 * a12 - a02 * a10) * idet
   def f64 b20 = idet == 0.0 ? 0.0 : (a10 * a21 - a11 * a20) * idet
   def f64 b21 = idet == 0.0 ? 0.0 : -(a00 * a21 - a01 * a20) * idet
   def f64 b22 = idet == 0.0 ? 1.0 : (a00 * a11 - a01 * a10) * idet
   def f64 itx = idet == 0.0 ? 0.0 : -(b00 * float(mesh_bind_world.get(12, 0.0)) + b01 * float(mesh_bind_world.get(13, 0.0)) + b02 * float(mesh_bind_world.get(14, 0.0)))
   def f64 ity = idet == 0.0 ? 0.0 : -(b10 * float(mesh_bind_world.get(12, 0.0)) + b11 * float(mesh_bind_world.get(13, 0.0)) + b12 * float(mesh_bind_world.get(14, 0.0)))
   def f64 itz = idet == 0.0 ? 0.0 : -(b20 * float(mesh_bind_world.get(12, 0.0)) + b21 * float(mesh_bind_world.get(13, 0.0)) + b22 * float(mesh_bind_world.get(14, 0.0)))
   def f64 m0 = b00
   def f64 m1 = b10
   def f64 m2 = b20
   def f64 m3 = 0.0
   def f64 m4 = b01
   def f64 m5 = b11
   def f64 m6 = b21
   def f64 m7 = 0.0
   def f64 m8 = b02
   def f64 m9 = b12
   def f64 m10 = b22
   def f64 m11 = 0.0
   def f64 m12 = itx
   def f64 m13 = ity
   def f64 m14 = itz
   def f64 m15 = 1.0
   mut ji = 0
   while ji < joints_n {
      def joint_idx = int(joints.get(ji, -1))
      def jw = (is_list(world_list) && joint_idx >= 0 && joint_idx < world_list.len && is_list(world_list.get(joint_idx, 0))) ? world_list.get(joint_idx, 0) : (is_dict(node_world_mats) ? node_world_mats.get(joint_idx, 0) : 0)
      if !is_list(jw) || jw.len < 16 { return false }
      def ib = inv_bind_mats.get(ji, 0)
      if !is_list(ib) || ib.len < 16 { return false }
      def f64 a0 = float(jw.get(0, 1.0))
      def f64 a1 = float(jw.get(1, 0.0))
      def f64 a2 = float(jw.get(2, 0.0))
      def f64 a3 = float(jw.get(3, 0.0))
      def f64 a4 = float(jw.get(4, 0.0))
      def f64 a5 = float(jw.get(5, 1.0))
      def f64 a6 = float(jw.get(6, 0.0))
      def f64 a7 = float(jw.get(7, 0.0))
      def f64 a8 = float(jw.get(8, 0.0))
      def f64 a9 = float(jw.get(9, 0.0))
      def f64 a10 = float(jw.get(10, 1.0))
      def f64 a11 = float(jw.get(11, 0.0))
      def f64 a12 = float(jw.get(12, 0.0))
      def f64 a13 = float(jw.get(13, 0.0))
      def f64 a14 = float(jw.get(14, 0.0))
      def f64 a15 = float(jw.get(15, 1.0))
      def f64 b0 = float(ib.get(0, 1.0))
      def f64 b1 = float(ib.get(1, 0.0))
      def f64 b2 = float(ib.get(2, 0.0))
      def f64 b3 = float(ib.get(3, 0.0))
      def f64 b4 = float(ib.get(4, 0.0))
      def f64 b5 = float(ib.get(5, 1.0))
      def f64 b6 = float(ib.get(6, 0.0))
      def f64 b7 = float(ib.get(7, 0.0))
      def f64 b8 = float(ib.get(8, 0.0))
      def f64 b9 = float(ib.get(9, 0.0))
      def f64 b10 = float(ib.get(10, 1.0))
      def f64 b11 = float(ib.get(11, 0.0))
      def f64 b12 = float(ib.get(12, 0.0))
      def f64 b13 = float(ib.get(13, 0.0))
      def f64 b14 = float(ib.get(14, 0.0))
      def f64 b15 = float(ib.get(15, 1.0))
      def f64 t0 = a0 * b0 + a4 * b1 + a8 * b2 + a12 * b3
      def f64 t1 = a1 * b0 + a5 * b1 + a9 * b2 + a13 * b3
      def f64 t2 = a2 * b0 + a6 * b1 + a10 * b2 + a14 * b3
      def f64 t3 = a3 * b0 + a7 * b1 + a11 * b2 + a15 * b3
      def f64 t4 = a0 * b4 + a4 * b5 + a8 * b6 + a12 * b7
      def f64 t5 = a1 * b4 + a5 * b5 + a9 * b6 + a13 * b7
      def f64 t6 = a2 * b4 + a6 * b5 + a10 * b6 + a14 * b7
      def f64 t7 = a3 * b4 + a7 * b5 + a11 * b6 + a15 * b7
      def f64 t8 = a0 * b8 + a4 * b9 + a8 * b10 + a12 * b11
      def f64 t9 = a1 * b8 + a5 * b9 + a9 * b10 + a13 * b11
      def f64 t10 = a2 * b8 + a6 * b9 + a10 * b10 + a14 * b11
      def f64 t11 = a3 * b8 + a7 * b9 + a11 * b10 + a15 * b11
      def f64 t12 = a0 * b12 + a4 * b13 + a8 * b14 + a12 * b15
      def f64 t13 = a1 * b12 + a5 * b13 + a9 * b14 + a13 * b15
      def f64 t14 = a2 * b12 + a6 * b13 + a10 * b14 + a14 * b15
      def f64 t15 = a3 * b12 + a7 * b13 + a11 * b14 + a15 * b15
      def f64 x0 = m0 * t0 + m4 * t1 + m8 * t2 + m12 * t3
      def f64 x1 = m1 * t0 + m5 * t1 + m9 * t2 + m13 * t3
      def f64 x2 = m2 * t0 + m6 * t1 + m10 * t2 + m14 * t3
      def f64 x3 = m3 * t0 + m7 * t1 + m11 * t2 + m15 * t3
      def f64 x4 = m0 * t4 + m4 * t5 + m8 * t6 + m12 * t7
      def f64 x5 = m1 * t4 + m5 * t5 + m9 * t6 + m13 * t7
      def f64 x6 = m2 * t4 + m6 * t5 + m10 * t6 + m14 * t7
      def f64 x7 = m3 * t4 + m7 * t5 + m11 * t6 + m15 * t7
      def f64 x8 = m0 * t8 + m4 * t9 + m8 * t10 + m12 * t11
      def f64 x9 = m1 * t8 + m5 * t9 + m9 * t10 + m13 * t11
      def f64 x10 = m2 * t8 + m6 * t9 + m10 * t10 + m14 * t11
      def f64 x11 = m3 * t8 + m7 * t9 + m11 * t10 + m15 * t11
      def f64 x12 = m0 * t12 + m4 * t13 + m8 * t14 + m12 * t15
      def f64 x13 = m1 * t12 + m5 * t13 + m9 * t14 + m13 * t15
      def f64 x14 = m2 * t12 + m6 * t13 + m10 * t14 + m14 * t15
      def f64 x15 = m3 * t12 + m7 * t13 + m11 * t14 + m15 * t15
      def base = slab + ji * 64
      store32_f32(base, x0, 0)
      store32_f32(base, x1, 4)
      store32_f32(base, x2, 8)
      store32_f32(base, x3, 12)
      store32_f32(base, x4, 16)
      store32_f32(base, x5, 20)
      store32_f32(base, x6, 24)
      store32_f32(base, x7, 28)
      store32_f32(base, x8, 32)
      store32_f32(base, x9, 36)
      store32_f32(base, x10, 40)
      store32_f32(base, x11, 44)
      store32_f32(base, x12, 48)
      store32_f32(base, x13, 52)
      store32_f32(base, x14, 56)
      store32_f32(base, x15, 60)
      ji += 1
   }
   true
}

@jit
fn _gltf_skin_mats_cache_record(any gltf_data, int skin_idx, dict node_world_mats, any mesh_bind_world, any skin_mats_cache) any {
   def bind_ptr = to_int(mesh_bind_world)
   def mats_key = to_int(node_world_mats)
   def int mats_rev = int(node_world_mats.get("__revision", -1))
   if is_dict(skin_mats_cache) {
      def cached = skin_mats_cache.get(skin_idx, 0)
      if is_list(cached) && cached.len >= 4 && is_int(cached.get(0, -1)) && int(cached.get(0, -1)) == 0 && to_int(cached.get(3, 0)) == bind_ptr {
         def slab0 = cached.get(1, 0)
         def count0 = int(cached.get(2, 0))
         if slab0 && count0 > 0 {
            ;; Several parts often share one skin and the rebuilt pose in a
            ;; frame. The revision stamp lets them reuse the already-filled
            ;; slab instead of recomputing every joint matrix per part.
            if mats_rev >= 0 && cached.len >= 6 && int(cached.get(4, 0)) == mats_key && int(cached.get(5, -1)) == mats_rev { return cached }
            if _gltf_skin_joint_slab_fill_fast(gltf_data, skin_idx, node_world_mats, mesh_bind_world, slab0, count0) {
               if cached.len >= 6 {
                  cached[4] = mats_key
                  cached[5] = mats_rev
               }
               return cached
            }
            free(slab0)
            cached[1] = 0
            cached[2] = 0
         }
      }
   }
   def fast_slab = _gltf_skin_joint_slab_fast(gltf_data, skin_idx, node_world_mats, mesh_bind_world)
   if is_list(fast_slab) {
      def dest = is_dict(skin_mats_cache) ? skin_mats_cache.get(skin_idx, 0) : 0
      if is_list(dest) && dest.len >= 6 && is_int(dest.get(0, -1)) && int(dest.get(0, -1)) == 0 {
         dest[0] = 0
         dest[1] = fast_slab.get(0, 0)
         dest[2] = int(fast_slab.get(1, 0))
         dest[3] = bind_ptr
         dest[4] = mats_key
         dest[5] = mats_rev
         return dest
      }
      def rec_fast = [0, fast_slab.get(0, 0), int(fast_slab.get(1, 0)), bind_ptr, mats_key, mats_rev]
      if is_dict(skin_mats_cache) {
         skin_mats_cache[skin_idx] = rec_fast
         mut keys_fast = skin_mats_cache.get("__keys", 0)
         if !is_list(keys_fast) {
            keys_fast = list(8)
            skin_mats_cache["__keys"] = keys_fast
         }
         keys_fast = keys_fast.append(skin_idx)
         skin_mats_cache["__keys"] = keys_fast
      }
      return rec_fast
   }
   def cache_key = to_str(skin_idx) + ":" + to_str(bind_ptr)
   if is_dict(skin_mats_cache) {
      def cached2 = skin_mats_cache.get(cache_key, 0)
      if is_list(cached2) { return cached2 }
   }
   def skin_mats = gltf_skin_joint_mats(gltf_data, skin_idx, node_world_mats, mesh_bind_world)
   if !is_list(skin_mats) || skin_mats.len == 0 { return 0 }
   def slab = _gltf_pack_skin_mat_slab(skin_mats)
   def rec = [skin_mats, slab, skin_mats.len]
   if is_dict(skin_mats_cache) {
      skin_mats_cache[cache_key] = rec
      mut keys = skin_mats_cache.get("__keys", 0)
      if !is_list(keys) {
         keys = list(8)
         skin_mats_cache["__keys"] = keys
      }
      keys = keys.append(cache_key)
      skin_mats_cache["__keys"] = keys
   }
   rec
}

fn gltf_free_skin_mats_cache(any skin_mats_cache) bool {
   "Runs the free skin mats cache operation."
   if !is_dict(skin_mats_cache) { return false }
   def keys = skin_mats_cache.get("__keys", [])
   if !is_list(keys) { return false }
   def keys_n = keys.len
   mut i = 0
   while i < keys_n {
      def key = keys[i]
      def rec = skin_mats_cache.get(key, 0)
      if is_list(rec) {
         def slab = rec.get(1, 0)
         if slab { free(slab) }
      }
      i += 1
   }
   skin_mats_cache["__keys"] = []
   true
}

fn _gltf_skin_f64_bad(f64 v) bool {
   "NaN, infinite, or beyond 1e6 in magnitude, as _gltf_float_bad, without boxing."
   v != v || v > 1000000.0 || v < -1000000.0
}

@jit
fn _gltf_skin_palette_finite(ptr skin_slab, int mat_count) bool {
   mut int mi = 0
   while mi < mat_count {
      def int mb = mi * 64
      if _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 0)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 4)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 8)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 16)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 20)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 24)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 32)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 36)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 40)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 48)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 52)) ||
      _gltf_skin_f64_bad(load32_f32(skin_slab, mb + 56)) { return false }
      mi += 1
   }
   true
}

@jit
fn _gltf_apply_skinning_slab(ptr vptr, ptr bind_vptr, ptr joints_ptr, ptr weights_ptr, int vcnt, ptr skin_slab, int mat_count, bool copy_static_attrs=true) bool {
   if !vptr || !bind_vptr || !joints_ptr || !weights_ptr || !skin_slab || vcnt <= 0 || mat_count <= 0 { return false }
   def int v_stride = shr._GLTF_VTX_STRIDE
   def int off_x = shr._GLTF_VTX_OFF_X
   def int off_y = shr._GLTF_VTX_OFF_Y
   def int off_z = shr._GLTF_VTX_OFF_Z
   def int off_nx = shr._GLTF_VTX_OFF_NX
   def int off_ny = shr._GLTF_VTX_OFF_NY
   def int off_nz = shr._GLTF_VTX_OFF_NZ
   if copy_static_attrs { memcpy(vptr, bind_vptr, vcnt * v_stride) }
   def bool palette_ok = _gltf_skin_palette_finite(skin_slab, mat_count)
   mut int last_j = -1
   mut f64 cm00, f64 cm01, f64 cm02, f64 cm10, f64 cm11, f64 cm12 = 1.0, 0.0, 0.0, 0.0, 1.0, 0.0
   mut f64 cm20, f64 cm21, f64 cm22, f64 cm30, f64 cm31, f64 cm32 = 0.0, 0.0, 1.0, 0.0, 0.0, 0.0
   mut int vi = 0
   mut int boff = 0
   mut int side_off = 0
   while vi < vcnt {
      def f64 px = load32_f32(bind_vptr, boff + off_x)
      def f64 py = load32_f32(bind_vptr, boff + off_y)
      def f64 pz = load32_f32(bind_vptr, boff + off_z)
      def f64 nx0 = load32_f32(bind_vptr, boff + off_nx)
      def f64 ny0 = load32_f32(bind_vptr, boff + off_ny)
      def f64 nz0 = load32_f32(bind_vptr, boff + off_nz)
      def bool has_norm = (nx0 * nx0 + ny0 * ny0 + nz0 * nz0) > 0.000001
      def f64 w0 = load32_f32(weights_ptr, side_off + 0)
      def f64 w1 = load32_f32(weights_ptr, side_off + 4)
      def f64 w2 = load32_f32(weights_ptr, side_off + 8)
      def f64 w3 = load32_f32(weights_ptr, side_off + 12)
      def int j0 = int(load32(joints_ptr, side_off + 0))
      if w1 <= 0.000001 && w2 <= 0.000001 && w3 <= 0.000001 && w0 > 0.000001 && j0 >= 0 && j0 < mat_count {
         if j0 != last_j {
            last_j = j0
            def int mb = j0 * 64
            cm00 = load32_f32(skin_slab, mb + 0)
            cm01 = load32_f32(skin_slab, mb + 4)
            cm02 = load32_f32(skin_slab, mb + 8)
            cm10 = load32_f32(skin_slab, mb + 16)
            cm11 = load32_f32(skin_slab, mb + 20)
            cm12 = load32_f32(skin_slab, mb + 24)
            cm20 = load32_f32(skin_slab, mb + 32)
            cm21 = load32_f32(skin_slab, mb + 36)
            cm22 = load32_f32(skin_slab, mb + 40)
            cm30 = load32_f32(skin_slab, mb + 48)
            cm31 = load32_f32(skin_slab, mb + 52)
            cm32 = load32_f32(skin_slab, mb + 56)
         }
         def f64 sx = cm00 * px + cm10 * py + cm20 * pz + cm30
         def f64 sy = cm01 * px + cm11 * py + cm21 * pz + cm31
         def f64 sz = cm02 * px + cm12 * py + cm22 * pz + cm32
         if palette_ok || (!_gltf_skin_f64_bad(sx) && !_gltf_skin_f64_bad(sy) && !_gltf_skin_f64_bad(sz)) {
            store32_f32(vptr, sx, boff + off_x)
            store32_f32(vptr, sy, boff + off_y)
            store32_f32(vptr, sz, boff + off_z)
         } else {
            store32_f32(vptr, px, boff + off_x)
            store32_f32(vptr, py, boff + off_y)
            store32_f32(vptr, pz, boff + off_z)
         }
         if has_norm {
            def f64 snx = cm00 * nx0 + cm10 * ny0 + cm20 * nz0
            def f64 sny = cm01 * nx0 + cm11 * ny0 + cm21 * nz0
            def f64 snz = cm02 * nx0 + cm12 * ny0 + cm22 * nz0
            def f64 nl = sqrt(snx * snx + sny * sny + snz * snz)
            if nl > 0.000001 && (palette_ok || !_gltf_skin_f64_bad(nl)) {
               def f64 inv_n = 1.0 / nl
               store32_f32(vptr, snx * inv_n, boff + off_nx)
               store32_f32(vptr, sny * inv_n, boff + off_ny)
               store32_f32(vptr, snz * inv_n, boff + off_nz)
            } else {
               store32_f32(vptr, nx0, boff + off_nx)
               store32_f32(vptr, ny0, boff + off_ny)
               store32_f32(vptr, nz0, boff + off_nz)
            }
         }
         vi += 1
         boff += v_stride
         side_off += 16
         continue
      }
      def int j1 = int(load32(joints_ptr, side_off + 4))
      def int j2 = int(load32(joints_ptr, side_off + 8))
      def int j3 = int(load32(joints_ptr, side_off + 12))
      def bool use0 = w0 > 0.000001 && j0 >= 0 && j0 < mat_count
      def bool use1 = w1 > 0.000001 && j1 >= 0 && j1 < mat_count
      def bool use2 = w2 > 0.000001 && j2 >= 0 && j2 < mat_count
      def bool use3 = w3 > 0.000001 && j3 >= 0 && j3 < mat_count
      def f64 ew0 = use0 ? w0 : 0.0
      def f64 ew1 = use1 ? w1 : 0.0
      def f64 ew2 = use2 ? w2 : 0.0
      def f64 ew3 = use3 ? w3 : 0.0
      def f64 wsum = ew0 + ew1 + ew2 + ew3
      if wsum > 0.000001 {
         def f64 inv_w = (wsum > 0.99999 && wsum < 1.00001) ? 1.0 : (1.0 / wsum)
         mut f64 sx = 0.0
         mut f64 sy = 0.0
         mut f64 sz = 0.0
         mut f64 snx = 0.0
         mut f64 sny = 0.0
         mut f64 snz = 0.0
         if use0 {
            if j0 != last_j {
               last_j = j0
               def int mb = j0 * 64
               cm00 = load32_f32(skin_slab, mb + 0)
               cm01 = load32_f32(skin_slab, mb + 4)
               cm02 = load32_f32(skin_slab, mb + 8)
               cm10 = load32_f32(skin_slab, mb + 16)
               cm11 = load32_f32(skin_slab, mb + 20)
               cm12 = load32_f32(skin_slab, mb + 24)
               cm20 = load32_f32(skin_slab, mb + 32)
               cm21 = load32_f32(skin_slab, mb + 36)
               cm22 = load32_f32(skin_slab, mb + 40)
               cm30 = load32_f32(skin_slab, mb + 48)
               cm31 = load32_f32(skin_slab, mb + 52)
               cm32 = load32_f32(skin_slab, mb + 56)
            }
            sx += ew0 * (cm00 * px + cm10 * py + cm20 * pz + cm30)
            sy += ew0 * (cm01 * px + cm11 * py + cm21 * pz + cm31)
            sz += ew0 * (cm02 * px + cm12 * py + cm22 * pz + cm32)
            if has_norm {
               snx += ew0 * (cm00 * nx0 + cm10 * ny0 + cm20 * nz0)
               sny += ew0 * (cm01 * nx0 + cm11 * ny0 + cm21 * nz0)
               snz += ew0 * (cm02 * nx0 + cm12 * ny0 + cm22 * nz0)
            }
         }
         if use1 {
            def int mb = j1 * 64
            def f64 m00 = load32_f32(skin_slab, mb + 0)
            def f64 m01 = load32_f32(skin_slab, mb + 4)
            def f64 m02 = load32_f32(skin_slab, mb + 8)
            def f64 m10 = load32_f32(skin_slab, mb + 16)
            def f64 m11 = load32_f32(skin_slab, mb + 20)
            def f64 m12 = load32_f32(skin_slab, mb + 24)
            def f64 m20 = load32_f32(skin_slab, mb + 32)
            def f64 m21 = load32_f32(skin_slab, mb + 36)
            def f64 m22 = load32_f32(skin_slab, mb + 40)
            def f64 m30 = load32_f32(skin_slab, mb + 48)
            def f64 m31 = load32_f32(skin_slab, mb + 52)
            def f64 m32 = load32_f32(skin_slab, mb + 56)
            sx += ew1 * (m00 * px + m10 * py + m20 * pz + m30)
            sy += ew1 * (m01 * px + m11 * py + m21 * pz + m31)
            sz += ew1 * (m02 * px + m12 * py + m22 * pz + m32)
            if has_norm {
               snx += ew1 * (m00 * nx0 + m10 * ny0 + m20 * nz0)
               sny += ew1 * (m01 * nx0 + m11 * ny0 + m21 * nz0)
               snz += ew1 * (m02 * nx0 + m12 * ny0 + m22 * nz0)
            }
         }
         if use2 {
            def int mb = j2 * 64
            def f64 m00 = load32_f32(skin_slab, mb + 0)
            def f64 m01 = load32_f32(skin_slab, mb + 4)
            def f64 m02 = load32_f32(skin_slab, mb + 8)
            def f64 m10 = load32_f32(skin_slab, mb + 16)
            def f64 m11 = load32_f32(skin_slab, mb + 20)
            def f64 m12 = load32_f32(skin_slab, mb + 24)
            def f64 m20 = load32_f32(skin_slab, mb + 32)
            def f64 m21 = load32_f32(skin_slab, mb + 36)
            def f64 m22 = load32_f32(skin_slab, mb + 40)
            def f64 m30 = load32_f32(skin_slab, mb + 48)
            def f64 m31 = load32_f32(skin_slab, mb + 52)
            def f64 m32 = load32_f32(skin_slab, mb + 56)
            sx += ew2 * (m00 * px + m10 * py + m20 * pz + m30)
            sy += ew2 * (m01 * px + m11 * py + m21 * pz + m31)
            sz += ew2 * (m02 * px + m12 * py + m22 * pz + m32)
            if has_norm {
               snx += ew2 * (m00 * nx0 + m10 * ny0 + m20 * nz0)
               sny += ew2 * (m01 * nx0 + m11 * ny0 + m21 * nz0)
               snz += ew2 * (m02 * nx0 + m12 * ny0 + m22 * nz0)
            }
         }
         if use3 {
            def int mb = j3 * 64
            def f64 m00 = load32_f32(skin_slab, mb + 0)
            def f64 m01 = load32_f32(skin_slab, mb + 4)
            def f64 m02 = load32_f32(skin_slab, mb + 8)
            def f64 m10 = load32_f32(skin_slab, mb + 16)
            def f64 m11 = load32_f32(skin_slab, mb + 20)
            def f64 m12 = load32_f32(skin_slab, mb + 24)
            def f64 m20 = load32_f32(skin_slab, mb + 32)
            def f64 m21 = load32_f32(skin_slab, mb + 36)
            def f64 m22 = load32_f32(skin_slab, mb + 40)
            def f64 m30 = load32_f32(skin_slab, mb + 48)
            def f64 m31 = load32_f32(skin_slab, mb + 52)
            def f64 m32 = load32_f32(skin_slab, mb + 56)
            sx += ew3 * (m00 * px + m10 * py + m20 * pz + m30)
            sy += ew3 * (m01 * px + m11 * py + m21 * pz + m31)
            sz += ew3 * (m02 * px + m12 * py + m22 * pz + m32)
            if has_norm {
               snx += ew3 * (m00 * nx0 + m10 * ny0 + m20 * nz0)
               sny += ew3 * (m01 * nx0 + m11 * ny0 + m21 * nz0)
               snz += ew3 * (m02 * nx0 + m12 * ny0 + m22 * nz0)
            }
         }
         sx *= inv_w
         sy *= inv_w
         sz *= inv_w
         if palette_ok || (!_gltf_skin_f64_bad(sx) && !_gltf_skin_f64_bad(sy) && !_gltf_skin_f64_bad(sz)) {
            store32_f32(vptr, sx, boff + off_x)
            store32_f32(vptr, sy, boff + off_y)
            store32_f32(vptr, sz, boff + off_z)
         } else {
            store32_f32(vptr, px, boff + off_x)
            store32_f32(vptr, py, boff + off_y)
            store32_f32(vptr, pz, boff + off_z)
         }
         if has_norm {
            snx *= inv_w
            sny *= inv_w
            snz *= inv_w
            def f64 nl = sqrt(snx * snx + sny * sny + snz * snz)
            if nl > 0.000001 && (palette_ok || !_gltf_skin_f64_bad(nl)) {
               def f64 inv_n = 1.0 / nl
               store32_f32(vptr, snx * inv_n, boff + off_nx)
               store32_f32(vptr, sny * inv_n, boff + off_ny)
               store32_f32(vptr, snz * inv_n, boff + off_nz)
            } else {
               store32_f32(vptr, nx0, boff + off_nx)
               store32_f32(vptr, ny0, boff + off_ny)
               store32_f32(vptr, nz0, boff + off_nz)
            }
         }
      } else {
         store32_f32(vptr, px, boff + off_x)
         store32_f32(vptr, py, boff + off_y)
         store32_f32(vptr, pz, boff + off_z)
         if has_norm {
            store32_f32(vptr, nx0, boff + off_nx)
            store32_f32(vptr, ny0, boff + off_ny)
            store32_f32(vptr, nz0, boff + off_nz)
         }
      }
      vi += 1
      boff += v_stride
      side_off += 16
   }
   true
}

@jit
fn _gltf_apply_skinning_slab_single(ptr vptr, ptr bind_vptr, ptr joints_ptr, ptr weights_ptr, int vcnt, ptr skin_slab, int mat_count, bool copy_static_attrs=true) bool {
   if !vptr || !bind_vptr || !joints_ptr || !weights_ptr || !skin_slab || vcnt <= 0 || mat_count <= 0 { return false }
   def int v_stride = shr._GLTF_VTX_STRIDE
   def int off_x = shr._GLTF_VTX_OFF_X
   def int off_y = shr._GLTF_VTX_OFF_Y
   def int off_z = shr._GLTF_VTX_OFF_Z
   def int off_nx = shr._GLTF_VTX_OFF_NX
   def int off_ny = shr._GLTF_VTX_OFF_NY
   def int off_nz = shr._GLTF_VTX_OFF_NZ
   if copy_static_attrs { memcpy(vptr, bind_vptr, vcnt * v_stride) }
   def bool palette_ok = _gltf_skin_palette_finite(skin_slab, mat_count)
   mut int last_j = -1
   mut f64 m00, f64 m01, f64 m02, f64 m10, f64 m11, f64 m12 = 1.0, 0.0, 0.0, 0.0, 1.0, 0.0
   mut f64 m20, f64 m21, f64 m22, f64 m30, f64 m31, f64 m32 = 0.0, 0.0, 1.0, 0.0, 0.0, 0.0
   mut int vi = 0
   mut int boff = 0
   mut int side_off = 0
   while vi < vcnt {
      def int j0 = int(load32(joints_ptr, side_off))
      def f64 w0 = load32_f32(weights_ptr, side_off)
      def f64 px = load32_f32(bind_vptr, boff + off_x)
      def f64 py = load32_f32(bind_vptr, boff + off_y)
      def f64 pz = load32_f32(bind_vptr, boff + off_z)
      if j0 >= 0 && j0 < mat_count && w0 > 0.000001 {
         if j0 != last_j {
            last_j = j0
            def int mb = j0 * 64
            m00 = load32_f32(skin_slab, mb + 0)
            m01 = load32_f32(skin_slab, mb + 4)
            m02 = load32_f32(skin_slab, mb + 8)
            m10 = load32_f32(skin_slab, mb + 16)
            m11 = load32_f32(skin_slab, mb + 20)
            m12 = load32_f32(skin_slab, mb + 24)
            m20 = load32_f32(skin_slab, mb + 32)
            m21 = load32_f32(skin_slab, mb + 36)
            m22 = load32_f32(skin_slab, mb + 40)
            m30 = load32_f32(skin_slab, mb + 48)
            m31 = load32_f32(skin_slab, mb + 52)
            m32 = load32_f32(skin_slab, mb + 56)
         }
         def f64 sx = m00 * px + m10 * py + m20 * pz + m30
         def f64 sy = m01 * px + m11 * py + m21 * pz + m31
         def f64 sz = m02 * px + m12 * py + m22 * pz + m32
         if palette_ok || (!_gltf_skin_f64_bad(sx) && !_gltf_skin_f64_bad(sy) && !_gltf_skin_f64_bad(sz)) {
            store32_f32(vptr, sx, boff + off_x)
            store32_f32(vptr, sy, boff + off_y)
            store32_f32(vptr, sz, boff + off_z)
         } else {
            store32_f32(vptr, px, boff + off_x)
            store32_f32(vptr, py, boff + off_y)
            store32_f32(vptr, pz, boff + off_z)
         }
         def f64 nx0 = load32_f32(bind_vptr, boff + off_nx)
         def f64 ny0 = load32_f32(bind_vptr, boff + off_ny)
         def f64 nz0 = load32_f32(bind_vptr, boff + off_nz)
         if (nx0 * nx0 + ny0 * ny0 + nz0 * nz0) > 0.000001 {
            def f64 snx = m00 * nx0 + m10 * ny0 + m20 * nz0
            def f64 sny = m01 * nx0 + m11 * ny0 + m21 * nz0
            def f64 snz = m02 * nx0 + m12 * ny0 + m22 * nz0
            def f64 nl = sqrt(snx * snx + sny * sny + snz * snz)
            if nl > 0.000001 && (palette_ok || !_gltf_skin_f64_bad(nl)) {
               def f64 inv_n = 1.0 / nl
               store32_f32(vptr, snx * inv_n, boff + off_nx)
               store32_f32(vptr, sny * inv_n, boff + off_ny)
               store32_f32(vptr, snz * inv_n, boff + off_nz)
            } else {
               store32_f32(vptr, nx0, boff + off_nx)
               store32_f32(vptr, ny0, boff + off_ny)
               store32_f32(vptr, nz0, boff + off_nz)
            }
         }
      } else {
         store32_f32(vptr, px, boff + off_x)
         store32_f32(vptr, py, boff + off_y)
         store32_f32(vptr, pz, boff + off_z)
      }
      vi += 1
      boff += v_stride
      side_off += 16
   }
   true
}

fn _gltf_skin_weighted_mat4_vec3(
   any jm0, any jm1, any jm2, any jm3,
   f64 ew0, f64 ew1, f64 ew2, f64 ew3, f64 inv_w,
   f64 x, f64 y, f64 z, bool translate
) list {
   def x0 = (0.0 + jm0.get(0, 1.0)) * x + (0.0 + jm0.get(4, 0.0)) * y + (0.0 + jm0.get(8, 0.0)) * z + (translate ? (0.0 + jm0.get(12, 0.0)) : 0.0)
   def y0 = (0.0 + jm0.get(1, 0.0)) * x + (0.0 + jm0.get(5, 1.0)) * y + (0.0 + jm0.get(9, 0.0)) * z + (translate ? (0.0 + jm0.get(13, 0.0)) : 0.0)
   def z0 = (0.0 + jm0.get(2, 0.0)) * x + (0.0 + jm0.get(6, 0.0)) * y + (0.0 + jm0.get(10, 1.0)) * z + (translate ? (0.0 + jm0.get(14, 0.0)) : 0.0)
   def x1 = (0.0 + jm1.get(0, 1.0)) * x + (0.0 + jm1.get(4, 0.0)) * y + (0.0 + jm1.get(8, 0.0)) * z + (translate ? (0.0 + jm1.get(12, 0.0)) : 0.0)
   def y1 = (0.0 + jm1.get(1, 0.0)) * x + (0.0 + jm1.get(5, 1.0)) * y + (0.0 + jm1.get(9, 0.0)) * z + (translate ? (0.0 + jm1.get(13, 0.0)) : 0.0)
   def z1 = (0.0 + jm1.get(2, 0.0)) * x + (0.0 + jm1.get(6, 0.0)) * y + (0.0 + jm1.get(10, 1.0)) * z + (translate ? (0.0 + jm1.get(14, 0.0)) : 0.0)
   def x2 = (0.0 + jm2.get(0, 1.0)) * x + (0.0 + jm2.get(4, 0.0)) * y + (0.0 + jm2.get(8, 0.0)) * z + (translate ? (0.0 + jm2.get(12, 0.0)) : 0.0)
   def y2 = (0.0 + jm2.get(1, 0.0)) * x + (0.0 + jm2.get(5, 1.0)) * y + (0.0 + jm2.get(9, 0.0)) * z + (translate ? (0.0 + jm2.get(13, 0.0)) : 0.0)
   def z2 = (0.0 + jm2.get(2, 0.0)) * x + (0.0 + jm2.get(6, 0.0)) * y + (0.0 + jm2.get(10, 1.0)) * z + (translate ? (0.0 + jm2.get(14, 0.0)) : 0.0)
   def x3 = (0.0 + jm3.get(0, 1.0)) * x + (0.0 + jm3.get(4, 0.0)) * y + (0.0 + jm3.get(8, 0.0)) * z + (translate ? (0.0 + jm3.get(12, 0.0)) : 0.0)
   def y3 = (0.0 + jm3.get(1, 0.0)) * x + (0.0 + jm3.get(5, 1.0)) * y + (0.0 + jm3.get(9, 0.0)) * z + (translate ? (0.0 + jm3.get(13, 0.0)) : 0.0)
   def z3 = (0.0 + jm3.get(2, 0.0)) * x + (0.0 + jm3.get(6, 0.0)) * y + (0.0 + jm3.get(10, 1.0)) * z + (translate ? (0.0 + jm3.get(14, 0.0)) : 0.0)
   [
      (x0 * ew0 + x1 * ew1 + x2 * ew2 + x3 * ew3) * inv_w,
      (y0 * ew0 + y1 * ew1 + y2 * ew2 + y3 * ew3) * inv_w,
      (z0 * ew0 + z1 * ew1 + z2 * ew2 + z3 * ew3) * inv_w
   ]
}

fn _gltf_apply_skinning_fallback(
   dict part, list skin_mats,
   any bind_vptr, any joints_ptr, any weights_ptr, any vptr, int vcnt
) any {
   memcpy(vptr, bind_vptr, vcnt * shr._GLTF_VTX_STRIDE)
   def id_m = gltf_math.mat4_identity()
   mut vi = 0
   while vi < vcnt {
      def boff = vi * _GLTF_VTX_STRIDE
      def px = load32_f32(bind_vptr, boff + shr._GLTF_VTX_OFF_X)
      def py = load32_f32(bind_vptr, boff + shr._GLTF_VTX_OFF_Y)
      def pz = load32_f32(bind_vptr, boff + shr._GLTF_VTX_OFF_Z)
      def nx0 = load32_f32(bind_vptr, boff + shr._GLTF_VTX_OFF_NX)
      def ny0 = load32_f32(bind_vptr, boff + shr._GLTF_VTX_OFF_NY)
      def nz0 = load32_f32(bind_vptr, boff + shr._GLTF_VTX_OFF_NZ)
      def has_norm = (nx0 * nx0 + ny0 * ny0 + nz0 * nz0) > 0.000001
      def side_off = vi * 16
      def j0 = int(load32(joints_ptr, side_off + 0))
      def j1 = int(load32(joints_ptr, side_off + 4))
      def j2 = int(load32(joints_ptr, side_off + 8))
      def j3 = int(load32(joints_ptr, side_off + 12))
      def w0 = load32_f32(weights_ptr, side_off + 0)
      def w1 = load32_f32(weights_ptr, side_off + 4)
      def w2 = load32_f32(weights_ptr, side_off + 8)
      def w3 = load32_f32(weights_ptr, side_off + 12)
      def use0 = w0 > 0.000001 && j0 >= 0 && j0 < skin_mats.len
      def use1 = w1 > 0.000001 && j1 >= 0 && j1 < skin_mats.len
      def use2 = w2 > 0.000001 && j2 >= 0 && j2 < skin_mats.len
      def use3 = w3 > 0.000001 && j3 >= 0 && j3 < skin_mats.len
      def ew0 = use0 ? w0 : 0.0
      def ew1 = use1 ? w1 : 0.0
      def ew2 = use2 ? w2 : 0.0
      def ew3 = use3 ? w3 : 0.0
      def jm0 = use0 ? skin_mats.get(j0, id_m) : id_m
      def jm1 = use1 ? skin_mats.get(j1, id_m) : id_m
      def jm2 = use2 ? skin_mats.get(j2, id_m) : id_m
      def jm3 = use3 ? skin_mats.get(j3, id_m) : id_m
      def wsum = ew0 + ew1 + ew2 + ew3
      if wsum > 0.000001 {
         def inv_w = 1.0 / wsum
         def skin_pos = _gltf_skin_weighted_mat4_vec3(jm0, jm1, jm2, jm3, ew0, ew1, ew2, ew3, inv_w, px, py, pz, true)
         def sx, sy = float(skin_pos.get(0, px)), float(skin_pos.get(1, py))
         def sz = float(skin_pos.get(2, pz))
         if shr._gltf_float_bad(sx) || shr._gltf_float_bad(sy) || shr._gltf_float_bad(sz) {
            store32_f32(vptr, px, boff + shr._GLTF_VTX_OFF_X)
            store32_f32(vptr, py, boff + shr._GLTF_VTX_OFF_Y)
            store32_f32(vptr, pz, boff + shr._GLTF_VTX_OFF_Z)
         } else {
            store32_f32(vptr, sx, boff + shr._GLTF_VTX_OFF_X)
            store32_f32(vptr, sy, boff + shr._GLTF_VTX_OFF_Y)
            store32_f32(vptr, sz, boff + shr._GLTF_VTX_OFF_Z)
         }
         if has_norm {
            def skin_norm = _gltf_skin_weighted_mat4_vec3(jm0, jm1, jm2, jm3, ew0, ew1, ew2, ew3, inv_w, nx0, ny0, nz0, false)
            def nnx, nny = float(skin_norm.get(0, nx0)), float(skin_norm.get(1, ny0))
            def nnz = float(skin_norm.get(2, nz0))
            def nl = sqrt(nnx * nnx + nny * nny + nnz * nnz)
            if nl > 0.000001 && !shr._gltf_float_bad(nl) {
               def inv_n = 1.0 / nl
               store32_f32(vptr, nnx * inv_n, boff + shr._GLTF_VTX_OFF_NX)
               store32_f32(vptr, nny * inv_n, boff + shr._GLTF_VTX_OFF_NY)
               store32_f32(vptr, nnz * inv_n, boff + shr._GLTF_VTX_OFF_NZ)
            } else {
               store32_f32(vptr, nx0, boff + shr._GLTF_VTX_OFF_NX)
               store32_f32(vptr, ny0, boff + shr._GLTF_VTX_OFF_NY)
               store32_f32(vptr, nz0, boff + shr._GLTF_VTX_OFF_NZ)
            }
         }
      } else {
         store32_f32(vptr, px, boff + shr._GLTF_VTX_OFF_X)
         store32_f32(vptr, py, boff + shr._GLTF_VTX_OFF_Y)
         store32_f32(vptr, pz, boff + shr._GLTF_VTX_OFF_Z)
         if has_norm {
            store32_f32(vptr, nx0, boff + shr._GLTF_VTX_OFF_NX)
            store32_f32(vptr, ny0, boff + shr._GLTF_VTX_OFF_NY)
            store32_f32(vptr, nz0, boff + shr._GLTF_VTX_OFF_NZ)
         }
      }
      vi += 1
   }
   part
}

mut int _anim_perf_flag = -1
mut int _dbg_mat_stats = 0

fn _anim_perf_on() bool {
   _anim_perf_flag = common.cached_env_truthy(_anim_perf_flag, "NY_UI_PERF_TEST")
   _anim_perf_flag == 1
}

mut int _sk_rec_ns = 0
mut int _sk_loop_ns = 0
mut int _sk_calls = 0
mut int _sk_verts = 0
mut int _sk_single = 0

fn gltf_skin_palette(any part,any gltf_data,any node_world_mats,any skin_mats_cache) any {
   "Return the current shared skin-matrix cache record. Its f32 slab remains valid until gltf_free_skin_mats_cache; consumers must copy it."
   if !is_dict(part) || !is_dict(gltf_data) || !is_dict(node_world_mats) || !is_dict(skin_mats_cache) { return 0 }
   def int skin_idx=int(part.get("skin_idx",-1))
   if skin_idx<0 || shr._gltf_disable_skinning_enabled() { return 0 }
   def int node_idx=int(part.get("node_idx",-1))
   ;; Merged animation stores world matrices in a contiguous buffer. Read
   ;; this frame's mesh inverse and joints from it, even for GPU consumers.
   def ptr raw=__ffi_untag_ptr(node_world_mats.get("__raw_anim",0))
   if raw {
      def g=gltf_data.get("gltf",0)
      def int node_count=int(load64(raw,72))
      if !is_dict(g) || node_idx<0 || node_idx>=node_count { return 0 }
      return _gltf_skin_mats_cache_record_raw(gltf_data,skin_idx,g,load64(raw,64),node_idx,skin_mats_cache,node_count)
   }
   mut mesh_bind_world=node_idx>=0 ? node_world_mats.get(node_idx,part.get("model",0)) : part.get("model",0)
   if !is_list(mesh_bind_world) || mesh_bind_world.len<16 { mesh_bind_world=part.get("skin_mesh_bind_world",part.get("model",0)) }
   _gltf_skin_mats_cache_record(gltf_data,skin_idx,node_world_mats,mesh_bind_world,skin_mats_cache)
}

fn gltf_apply_skinning(any part, any gltf_data, any node_world_mats, any skin_mats_cache=0) any {
   "Applies CPU skinning in-place to a loaded part if it carries skin sidecars."
   if !is_dict(part) || !is_dict(gltf_data) || !is_dict(node_world_mats) { return part }
   def skin_idx = int(part.get("skin_idx", -1))
   if skin_idx < 0 { return part }
   if shr._gltf_disable_skinning_enabled() { return part }
   def bind_vptr = part.get("skin_bind_vptr", 0)
   def joints_ptr = part.get("skin_joints_ptr", 0)
   def weights_ptr = part.get("skin_weights_ptr", 0)
   def vptr = part.get("vptr", 0)
   if !bind_vptr || !joints_ptr || !weights_ptr || !vptr { return part }
   def vcnt = int(part.get("skin_vcnt", part.get("vcnt", 0)))
   if vcnt <= 0 { return part }
   if !is_dict(skin_mats_cache) { skin_mats_cache = dict(4) }
   def sk_on = _anim_perf_on()
   def sk_t0 = sk_on ? ticks() : 0
   def skin_rec=gltf_skin_palette(part,gltf_data,node_world_mats,skin_mats_cache)
   if sk_on { _sk_rec_ns += ticks() - sk_t0 }
   mut list skin_mats = is_list(skin_rec) ? skin_rec.get(0, 0) : []
   def skin_slab = is_list(skin_rec) ? skin_rec.get(1, 0) : 0
   def skin_mat_count = is_list(skin_rec) ? int(skin_rec.get(2, 0)) : 0
   if skin_slab && skin_mat_count > 0 && !shr._gltf_skin_raw_off_enabled() {
      def copy_static_attrs = !bool(part.get("skin_static_attrs_ready", false)) || bool(part.get("skin_force_static_copy", false)) || int(part.get("morph_target_count", 0)) > 0
      def sk_t1 = sk_on ? ticks() : 0
      if bool(part.get("skin_single_influence", false)) {
         _gltf_apply_skinning_slab_single(vptr, bind_vptr, joints_ptr, weights_ptr, vcnt, skin_slab, skin_mat_count, copy_static_attrs)
         if sk_on { _sk_single += 1 }
      } else {
         _gltf_apply_skinning_slab(vptr, bind_vptr, joints_ptr, weights_ptr, vcnt, skin_slab, skin_mat_count, copy_static_attrs)
      }
      if copy_static_attrs && int(part.get("morph_target_count", 0)) <= 0 { part["skin_static_attrs_ready"] = true }
      if sk_on {
         _sk_loop_ns += ticks() - sk_t1
         _sk_calls += 1
         _sk_verts += vcnt
         if _sk_calls >= 48 {
            print("[skprof] calls=" + to_str(_sk_calls) + " single=" + to_str(_sk_single) +
               " verts=" + to_str(_sk_verts) +
               " rec_us=" + to_str(float(_sk_rec_ns) / 1000.0 / float(_sk_calls)) +
               " loop_us=" + to_str(float(_sk_loop_ns) / 1000.0 / float(_sk_calls)) +
               " vert_us=" + to_str(float(_sk_loop_ns) / 1000.0 / float(_sk_verts)))
            _sk_rec_ns, _sk_loop_ns, _sk_calls, _sk_verts, _sk_single = 0, 0, 0, 0, 0
         }
      }
      return part
   }
   if !is_list(skin_mats) || skin_mats.len == 0 { return part }
   _gltf_apply_skinning_fallback(part, skin_mats, bind_vptr, joints_ptr, weights_ptr, vptr, vcnt)
}

fn gltf_skin_count(any gltf_data) int {
   "Returns number of skin objects in the glTF asset."
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def skins = g.get("skins", 0)
   is_list(skins) ? skins.len : 0
}

fn gltf_skin_info(any gltf_data, int skin_idx) any {
   "Runs the skin info operation."
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def skins = g.get("skins", [])
   if !is_list(skins) || skin_idx < 0 || skin_idx >= skins.len { return 0 }
   def skin = skins.get(skin_idx, 0)
   if !is_dict(skin) { return 0 }
   {
      "index": skin_idx,
      "name": to_str(skin.get("name", "")),
      "skeleton": int(skin.get("skeleton", -1)),
      "joints": skin.get("joints", []),
      "inverse_bind_accessor": int(skin.get("inverseBindMatrices", -1))
   }
}

fn gltf_morph_target_count(any gltf_data) int {
   "Returns the maximum morph target count found on any primitive."
   def meshes = shr._gltf_meshes(gltf_data)
   if !meshes { return 0 }
   def meshes_n = meshes.len
   mut best = 0
   mut mi = 0
   while mi < meshes_n {
      def mesh = meshes[mi]
      def list prims = is_dict(mesh) ? mesh.get("primitives", 0) : []
      if is_list(prims) {
         def prims_n = prims.len
         mut pi = 0
         while pi < prims_n {
            def prim = prims[pi]
            def list targets = is_dict(prim) ? prim.get("targets", 0) : []
            if is_list(targets) {
               def targets_n = targets.len
               if targets_n > best { best = targets_n }
            }
            pi += 1
         }
      }
      mi += 1
   }
   best
}

fn _gltf_mesh_morph_weights(any g, int mesh_idx, int target_count) list {
   mut out = list(max(0, target_count))
   if target_count > 0 { __list_set_len(out, target_count) }
   mut i = 0
   while i < target_count { out[i] = 0.0 i += 1 }
   if target_count <= 0 { return out }
   def meshes = g.get("meshes")
   if !is_list(meshes) || mesh_idx < 0 || mesh_idx >= meshes.len { return out }
   def mesh = meshes[mesh_idx]
   def list weights = is_dict(mesh) ? mesh.get("weights", 0) : []
   if !is_list(weights) { return out }
   def weights_n = weights.len
   i = 0
   while i < target_count && i < weights_n {
      out[i] = float(weights[i])
      i += 1
   }
   out
}

fn _gltf_collect_morph_targets(dict g, any data, any targets, any morph_weights) list {
   mut morph_targets = list(0)
   if !is_list(targets) { return morph_targets }
   def targets_n = targets.len
   mut ti = 0
   while ti < targets_n {
      def target = targets[ti]
      def weight = is_list(morph_weights) ? float(morph_weights.get(ti, 0.0)) : 0.0
      if is_dict(target) {
         ;; Keep target accessors even when the current weight is zero.  Animated
         ;; morphs often start at 0 then rise/fall later; dropping zero-weight
         ;; targets made MorphStressTest stick at the pulled pose or rebuild
         ;; through the non-morph texture path.
         def t_pos_res = ld._gltf_resolve_accessor_data(g, int(target.get("POSITION", -1)), data)
         def t_norm_res = ld._gltf_resolve_accessor_data(g, int(target.get("NORMAL", -1)), data)
         def t_tan_res = ld._gltf_resolve_accessor_data(g, int(target.get("TANGENT", -1)), data)
         if is_dict(t_pos_res) || is_dict(t_norm_res) || is_dict(t_tan_res) {
            morph_targets = morph_targets.append({"weight": weight, "pos_res": t_pos_res, "norm_res": t_norm_res, "tan_res": t_tan_res})
         } else {
            ld._gltf_release_accessor_data(t_pos_res)
            ld._gltf_release_accessor_data(t_norm_res)
            ld._gltf_release_accessor_data(t_tan_res)
         }
      }
      ti += 1
   }
   morph_targets
}

fn _gltf_release_morph_targets(list morph_targets) bool {
   def morph_targets_n = morph_targets.len
   mut mti = 0
   while mti < morph_targets_n {
      def mt = morph_targets.get(mti, 0)
      ld._gltf_release_accessor_data(mt.get("pos_res", 0))
      ld._gltf_release_accessor_data(mt.get("norm_res", 0))
      ld._gltf_release_accessor_data(mt.get("tan_res", 0))
      mti += 1
   }
   true
}

fn _gltf_read_acc_f32(any data, dict acc_res, int elem_idx, int comp_idx) f64 {
   def ptr = acc_res.get("ptr", 0)
   if !ptr { return 0.0 }
   def stride = int(acc_res.get("stride", 4))
   def comp = int(acc_res.get("comp", shr.GLTF_COMP_FLOAT))
   def norm = acc_res.get("normalized", false)
   def cs = shr._gltf_comp_size(comp)
   def cols = int(acc_res.get("cols", 1))
   def rows = int(acc_res.get("rows", int(acc_res.get("type_count", 1))))
   mut byte_off = 0
   if cols <= 1 { byte_off = elem_idx * stride + comp_idx * cs } else {
      def col = comp_idx / rows
      def row = comp_idx % rows
      def col_size = shr._gltf_align_up(rows * cs, 4)
      byte_off = elem_idx * stride + col * col_size + row * cs
   }
   shr._gltf_read_f32_acc(ptr, byte_off, comp, norm)
}

fn _gltf_read_acc_components(any data, any acc_res, int elem_idx, int n_comp) list {
   def ptr = acc_res.get("ptr", 0)
   if !ptr { mut out = list(max(0, n_comp)) if n_comp > 0 { __list_set_len(out, n_comp) } return out }
   def stride = int(acc_res.get("stride", 4))
   def comp = int(acc_res.get("comp", shr.GLTF_COMP_FLOAT))
   def norm = acc_res.get("normalized", false)
   def cs = shr._gltf_comp_size(comp)
   def cols = int(acc_res.get("cols", 1))
   def rows = int(acc_res.get("rows", int(acc_res.get("type_count", 1))))
   def col_size = cols <= 1 ? 0 : shr._gltf_align_up(rows * cs, 4)
   def base_off = elem_idx * stride
   mut out = list(max(0, n_comp))
   if n_comp > 0 { __list_set_len(out, n_comp) }
   mut i = 0
   while i < n_comp {
      if cols <= 1 {
         out[i] = shr._gltf_read_f32_acc(ptr, base_off + i * cs, comp, norm)
      } else {
         def col = i / rows
         def row = i % rows
         out[i] = shr._gltf_read_f32_acc(ptr, base_off + col * col_size + row * cs, comp, norm)
      }
      i += 1
   }
   out
}

fn _gltf_read_acc_scalar_tuple(any data, any acc_res, int tuple_idx, int n_comp) list {
   mut out = list(max(0, n_comp))
   if n_comp > 0 { __list_set_len(out, n_comp) }
   def ptr = acc_res.get("ptr", 0)
   if !ptr { return out }
   def stride = int(acc_res.get("stride", 4))
   def comp = int(acc_res.get("comp", shr.GLTF_COMP_FLOAT))
   def norm = acc_res.get("normalized", false)
   def cs = shr._gltf_comp_size(comp)
   def base_idx = tuple_idx * n_comp
   mut i = 0
   while i < n_comp {
      def elem_idx = base_idx + i
      def byte_off = elem_idx * stride
      out[i] = shr._gltf_read_f32_acc(ptr, byte_off, comp, norm)
      i += 1
   }
   out
}

fn _gltf_read_anim_tuple(any data, any output_res, int idx, int n_comp, bool packed_scalar_tuple) list {
   if packed_scalar_tuple { return _gltf_read_acc_scalar_tuple(data, output_res, idx, n_comp) }
   _gltf_read_acc_components(data, output_res, idx, n_comp)
}

@jit
fn _gltf_clamp01(f64 t) f64 {
   if is_nan(t) || is_inf(t) { return 0.0 }
   if t < 0.0 { return 0.0 }
   if t > 1.0 { return 1.0 }
   t
}

fn _gltf_anim_interp_mode(any raw) str {
   def mode = str.upper(str.strip(to_str(raw)))
   mode.len > 0 ? mode : "LINEAR"
}

@jit
fn _gltf_anim_alpha(f64 time_sec, f64 t_lo, f64 t_hi) f64 {
   ;; Keep this math explicitly floating-point.  A regression made the
   ;; bracket alpha collapse to 0/1 on some runtime paths, which made
   ;; LINEAR AnimatedCube look exactly like STEP/keyframe snapping.
   def f64 lo_f = t_lo
   def f64 hi_f = t_hi
   def f64 dt = hi_f - lo_f
   if is_nan(dt) || is_inf(dt) || dt <= 0.00000001 { return 0.0 }
   _gltf_clamp01((time_sec - lo_f) / dt)
}

fn _gltf_lerp_vec(list a, list b, f64 t, int n) list {
   def f64 tc = _gltf_clamp01(t)
   mut out = list(max(0, n))
   if n > 0 { __list_set_len(out, n) }
   mut i = 0
   while i < n {
      def f64 av = float(a.get(i, 0.0))
      def f64 bv = float(b.get(i, 0.0))
      out[i] = av + (bv - av) * tc
      i += 1
   }
   out
}

fn _gltf_nlerp_quat(list a, list b, f64 t) list {
   def f64 tc = _gltf_clamp01(t)
   ;; glTF LINEAR rotation interpolation for quaternions should take the
   ;; shortest arc and keep the result normalized.  This is used by both the
   ;; generic and fast animation samplers.
   def f64 ax = float(a.get(0, 0.0))
   def f64 ay = float(a.get(1, 0.0))
   def f64 az = float(a.get(2, 0.0))
   def f64 aw = float(a.get(3, 1.0))
   mut f64 bx = float(b.get(0, 0.0))
   mut f64 by = float(b.get(1, 0.0))
   mut f64 bz = float(b.get(2, 0.0))
   mut f64 bw = float(b.get(3, 1.0))
   mut f64 dot = ax * bx + ay * by + az * bz + aw * bw
   if dot < 0.0 {
      bx = -bx
      by = -by
      bz = -bz
      bw = -bw
      dot = 0.0 - dot
   }
   if dot > 0.9995 {
      def f64 rx = ax + (bx - ax) * tc
      def f64 ry = ay + (by - ay) * tc
      def f64 rz = az + (bz - az) * tc
      def f64 rw = aw + (bw - aw) * tc
      def f64 len2 = rx * rx + ry * ry + rz * rz + rw * rw
      def f64 inv_len = len2 > 0.000001 ? 1.0 / sqrt(len2) : 1.0
      return [rx * inv_len, ry * inv_len, rz * inv_len, rw * inv_len]
   }
   if dot > 1.0 { dot = 1.0 }
   def f64 theta_0 = acos(dot)
   def f64 sin_theta_0 = sin(theta_0)
   if abs(sin_theta_0) <= 0.000001 { return [ax, ay, az, aw] }
   def f64 theta = theta_0 * tc
   def f64 sin_theta = sin(theta)
   def f64 s0 = cos(theta) - dot * sin_theta / sin_theta_0
   def f64 s1 = sin_theta / sin_theta_0
   def f64 rx = ax * s0 + bx * s1
   def f64 ry = ay * s0 + by * s1
   def f64 rz = az * s0 + bz * s1
   def f64 rw = aw * s0 + bw * s1
   def f64 len2 = rx * rx + ry * ry + rz * rz + rw * rw
   if len2 <= 0.000001 { return [0.0, 0.0, 0.0, 1.0] }
   def f64 inv_len = 1.0 / sqrt(len2)
   [rx * inv_len, ry * inv_len, rz * inv_len, rw * inv_len]
}

@jit
fn _gltf_normalize_quat(any q) list {
   def f64 x = float(q.get(0, 0.0))
   def f64 y = float(q.get(1, 0.0))
   def f64 z = float(q.get(2, 0.0))
   def f64 w = float(q.get(3, 1.0))
   def f64 len2 = x * x + y * y + z * z + w * w
   if len2 <= 0.000001 { return [0.0, 0.0, 0.0, 1.0] }
   def f64 inv_len = 1.0 / sqrt(len2)
   [x * inv_len, y * inv_len, z * inv_len, w * inv_len]
}

fn _gltf_read_norm_i16_quat(any data_ptr, int off) list {
   mut x = u16le(data_ptr, off + 0)
   mut y = u16le(data_ptr, off + 2)
   mut z = u16le(data_ptr, off + 4)
   mut w = u16le(data_ptr, off + 6)
   if x >= 32768 { x = x - 65536 }
   if y >= 32768 { y = y - 65536 }
   if z >= 32768 { z = z - 65536 }
   if w >= 32768 { w = w - 65536 }
   mut qx, qy = x * shr._GLTF_INV_32767, y * shr._GLTF_INV_32767
   mut qz, qw = z * shr._GLTF_INV_32767, w * shr._GLTF_INV_32767
   if qx < -1.0 { qx = -1.0 }
   if qy < -1.0 { qy = -1.0 }
   if qz < -1.0 { qz = -1.0 }
   if qw < -1.0 { qw = -1.0 }
   [qx, qy, qz, qw]
}

fn _gltf_find_time_bracket(any data, any input_res, f64 time_sec) list {
   def ptr = input_res.get("ptr", 0)
   def count = int(input_res.get("count", 0))
   if !ptr || count <= 0 { return [0, 0, 0.0] }
   def stride = int(input_res.get("stride", 4))
   if count == 1 { return [0, 0, 0.0] }
   def f64 t_first = f32le(ptr, 0)
   def f64 t_last = f32le(ptr, (count - 1) * stride)
   if time_sec <= t_first { return [0, 0, 0.0] }
   if time_sec >= t_last { return [count-1, count-1, 0.0] }
   mut lo = 0
   mut hi = count - 1
   while hi - lo > 1 {
      def mid = (lo + hi) / 2
      def f64 t_mid = f32le(ptr, mid * stride)
      if t_mid <= time_sec { lo = mid }
      else { hi = mid }
   }
   def f64 t_lo = f32le(ptr, lo * stride)
   def f64 t_hi = f32le(ptr, hi * stride)
   def f64 alpha = _gltf_anim_alpha(time_sec, t_lo, t_hi)
   [lo, hi, alpha]
}

fn _gltf_acc_read_comp(any acc_res, int elem_idx, int n_comp, int comp_i, bool packed) f64 {
   if packed {
      def ptr = acc_res.get("ptr", 0)
      if !ptr { return 0.0 }
      def stride = int(acc_res.get("stride", 4))
      def comp = int(acc_res.get("comp", shr.GLTF_COMP_FLOAT))
      def norm = acc_res.get("normalized", false)
      def base_idx = elem_idx * n_comp + comp_i
      return shr._gltf_read_f32_acc(ptr, base_idx * stride, comp, norm)
   }
   _gltf_read_acc_f32(0, acc_res, elem_idx, comp_i)
}

fn _gltf_norm_i16_quat_comp(ptr, int off, int comp_i) f64 {
   mut v = u16le(ptr, off + comp_i * 2)
   if v >= 32768 { v = v - 65536 }
   mut q = float(v) * shr._GLTF_INV_32767
   if q < -1.0 { q = -1.0 }
   q
}

@jit
fn _gltf_sample_channel_into(any data, any input_res, any output_res, f64 time_sec, int n_comp, bool is_rotation, bool packed_scalar_tuple, str interp, list out) bool {
   "Samples one generic channel into a caller-owned list without tuple churn."
   def in_ptr = input_res.get("ptr", 0)
   def in_count = int(input_res.get("count", 0))
   mut lo = 0
   mut hi = 0
   mut f64 t = 0.0
   if !in_ptr || in_count <= 0 {
      lo = 0
      hi = 0
   } elif in_count == 1 {
      lo = 0
      hi = 0
   } else {
      def in_stride = int(input_res.get("stride", 4))
      def f64 t_first = f32le(in_ptr, 0)
      def f64 t_last = f32le(in_ptr, (in_count - 1) * in_stride)
      if time_sec <= t_first {
         lo = 0
         hi = 0
      } elif time_sec >= t_last {
         lo = in_count - 1
         hi = lo
      } else {
         lo = 0
         hi = in_count - 1
         while hi - lo > 1 {
            def mid = (lo + hi) / 2
            def f64 t_mid = f32le(in_ptr, mid * in_stride)
            if t_mid <= time_sec { lo = mid } else { hi = mid }
         }
         def f64 t_lo = f32le(in_ptr, lo * in_stride)
         def f64 t_hi = f32le(in_ptr, hi * in_stride)
         t = _gltf_anim_alpha(time_sec, t_lo, t_hi)
      }
   }
   t = _gltf_clamp01(t)
   def rot_short_norm =
   is_rotation &&
   n_comp == 4 &&
   output_res.get("comp", 0) == GLTF_COMP_SHORT &&
   bool(output_res.get("normalized", false)) &&
   int(output_res.get("cols", 1)) <= 1
   if rot_short_norm {
      def optr = output_res.get("ptr", 0)
      def ostride = int(output_res.get("stride", 0))
      if optr && ostride >= 8 {
         def alo = lo * ostride
         def ahi = hi * ostride
         def f64 ax = _gltf_norm_i16_quat_comp(optr, alo, 0)
         def f64 ay = _gltf_norm_i16_quat_comp(optr, alo, 1)
         def f64 az = _gltf_norm_i16_quat_comp(optr, alo, 2)
         def f64 aw = _gltf_norm_i16_quat_comp(optr, alo, 3)
         if lo == hi || eq(interp, "STEP") {
            out[0] = ax out[1] = ay out[2] = az out[3] = aw
            return true
         }
         mut f64 bx = _gltf_norm_i16_quat_comp(optr, ahi, 0)
         mut f64 by = _gltf_norm_i16_quat_comp(optr, ahi, 1)
         mut f64 bz = _gltf_norm_i16_quat_comp(optr, ahi, 2)
         mut f64 bw = _gltf_norm_i16_quat_comp(optr, ahi, 3)
         mut f64 dot = ax * bx + ay * by + az * bz + aw * bw
         if dot < 0.0 { bx = -bx by = -by bz = -bz bw = -bw dot = 0.0 - dot }
         if dot > 0.9995 {
            def f64 rx = ax + (bx - ax) * t
            def f64 ry = ay + (by - ay) * t
            def f64 rz = az + (bz - az) * t
            def f64 rw = aw + (bw - aw) * t
            def f64 len2 = rx * rx + ry * ry + rz * rz + rw * rw
            def f64 inv_len = len2 > 0.000001 ? 1.0 / sqrt(len2) : 1.0
            out[0] = rx * inv_len out[1] = ry * inv_len out[2] = rz * inv_len out[3] = rw * inv_len
            return true
         }
         if dot > 1.0 { dot = 1.0 }
         def f64 theta_0 = acos(dot)
         def f64 sin_theta_0 = sin(theta_0)
         if abs(sin_theta_0) <= 0.000001 {
            out[0] = ax out[1] = ay out[2] = az out[3] = aw
            return true
         }
         def f64 theta = theta_0 * t
         def f64 sin_theta = sin(theta)
         def f64 s0 = cos(theta) - dot * sin_theta / sin_theta_0
         def f64 s1 = sin_theta / sin_theta_0
         def f64 rx = ax * s0 + bx * s1
         def f64 ry = ay * s0 + by * s1
         def f64 rz = az * s0 + bz * s1
         def f64 rw = aw * s0 + bw * s1
         def f64 len2 = rx * rx + ry * ry + rz * rz + rw * rw
         if len2 <= 0.000001 {
            out[0] = 0.0 out[1] = 0.0 out[2] = 0.0 out[3] = 1.0
            return true
         }
         def f64 inv_len = 1.0 / sqrt(len2)
         out[0] = rx * inv_len out[1] = ry * inv_len out[2] = rz * inv_len out[3] = rw * inv_len
         return true
      }
   }
   if lo == hi || eq(interp, "STEP") {
      def idx = eq(interp, "CUBICSPLINE") && lo == hi ? lo * 3 + 1 : lo
      mut i = 0
      while i < n_comp {
         out[i] = _gltf_acc_read_comp(output_res, idx, n_comp, i, packed_scalar_tuple)
         i += 1
      }
      return true
   }
   if eq(interp, "CUBICSPLINE") {
      def f64 tk = _gltf_read_acc_f32(data, input_res, lo, 0)
      def f64 tk1 = _gltf_read_acc_f32(data, input_res, hi, 0)
      def f64 td = tk1 - tk
      def f64 t2 = t * t
      def f64 t3 = t2 * t
      def f64 h00 = 2.0 * t3 - 3.0 * t2 + 1.0
      def f64 h10 = t3 - 2.0 * t2 + t
      def f64 h01 = -2.0 * t3 + 3.0 * t2
      def f64 h11 = t3 - t2
      mut i = 0
      while i < n_comp {
         def f64 av = _gltf_acc_read_comp(output_res, lo * 3 + 1, n_comp, i, packed_scalar_tuple)
         def f64 bv = _gltf_acc_read_comp(output_res, lo * 3 + 2, n_comp, i, packed_scalar_tuple)
         def f64 cv = _gltf_acc_read_comp(output_res, hi * 3 + 1, n_comp, i, packed_scalar_tuple)
         def f64 dv = _gltf_acc_read_comp(output_res, hi * 3 + 0, n_comp, i, packed_scalar_tuple)
         out[i] = h00 * av + h10 * td * bv + h01 * cv + h11 * td * dv
         i += 1
      }
      if is_rotation {
         mut f64 x = float(out[0])
         mut f64 y = float(out[1])
         mut f64 z = float(out[2])
         mut f64 w = float(out[3])
         def f64 len2 = x * x + y * y + z * z + w * w
         if len2 <= 0.000001 {
            out[0] = 0.0 out[1] = 0.0 out[2] = 0.0 out[3] = 1.0
         } else {
            def f64 inv_len = 1.0 / sqrt(len2)
            out[0] = x * inv_len out[1] = y * inv_len out[2] = z * inv_len out[3] = w * inv_len
         }
      }
      return true
   }
   if is_rotation && n_comp == 4 {
      def f64 ax = _gltf_acc_read_comp(output_res, lo, n_comp, 0, packed_scalar_tuple)
      def f64 ay = _gltf_acc_read_comp(output_res, lo, n_comp, 1, packed_scalar_tuple)
      def f64 az = _gltf_acc_read_comp(output_res, lo, n_comp, 2, packed_scalar_tuple)
      def f64 aw = _gltf_acc_read_comp(output_res, lo, n_comp, 3, packed_scalar_tuple)
      mut f64 bx = _gltf_acc_read_comp(output_res, hi, n_comp, 0, packed_scalar_tuple)
      mut f64 by = _gltf_acc_read_comp(output_res, hi, n_comp, 1, packed_scalar_tuple)
      mut f64 bz = _gltf_acc_read_comp(output_res, hi, n_comp, 2, packed_scalar_tuple)
      mut f64 bw = _gltf_acc_read_comp(output_res, hi, n_comp, 3, packed_scalar_tuple)
      mut f64 dot = ax * bx + ay * by + az * bz + aw * bw
      if dot < 0.0 { bx = -bx by = -by bz = -bz bw = -bw dot = 0.0 - dot }
      if dot > 0.9995 {
         def f64 rx = ax + (bx - ax) * t
         def f64 ry = ay + (by - ay) * t
         def f64 rz = az + (bz - az) * t
         def f64 rw = aw + (bw - aw) * t
         def f64 len2 = rx * rx + ry * ry + rz * rz + rw * rw
         def f64 inv_len = len2 > 0.000001 ? 1.0 / sqrt(len2) : 1.0
         out[0] = rx * inv_len out[1] = ry * inv_len out[2] = rz * inv_len out[3] = rw * inv_len
         return true
      }
      if dot > 1.0 { dot = 1.0 }
      def f64 theta_0 = acos(dot)
      def f64 sin_theta_0 = sin(theta_0)
      if abs(sin_theta_0) <= 0.000001 {
         out[0] = ax out[1] = ay out[2] = az out[3] = aw
         return true
      }
      def f64 theta = theta_0 * t
      def f64 sin_theta = sin(theta)
      def f64 s0 = cos(theta) - dot * sin_theta / sin_theta_0
      def f64 s1 = sin_theta / sin_theta_0
      def f64 rx = ax * s0 + bx * s1
      def f64 ry = ay * s0 + by * s1
      def f64 rz = az * s0 + bz * s1
      def f64 rw = aw * s0 + bw * s1
      def f64 len2 = rx * rx + ry * ry + rz * rz + rw * rw
      if len2 <= 0.000001 {
         out[0] = 0.0 out[1] = 0.0 out[2] = 0.0 out[3] = 1.0
         return true
      }
      def f64 inv_len = 1.0 / sqrt(len2)
      out[0] = rx * inv_len out[1] = ry * inv_len out[2] = rz * inv_len out[3] = rw * inv_len
      return true
   }
   mut i = 0
   while i < n_comp {
      def f64 av = _gltf_acc_read_comp(output_res, lo, n_comp, i, packed_scalar_tuple)
      def f64 bv = _gltf_acc_read_comp(output_res, hi, n_comp, i, packed_scalar_tuple)
      out[i] = av + (bv - av) * t
      i += 1
   }
   true
}

fn _gltf_sample_channel(any data, dict sampler, dict input_res, dict output_res, f64 time_sec, int n_comp, bool is_rotation, bool packed_scalar_tuple=false, str interp_override="") list {
   def interp = interp_override.len > 0 ? interp_override : _gltf_anim_interp_mode(sampler.get("interpolation", "LINEAR"))
   def bracket = _gltf_find_time_bracket(data, input_res, time_sec)
   def lo = int(bracket.get(0, 0))
   def hi = int(bracket.get(1, 0))
   mut f64 t = _gltf_clamp01(float(bracket.get(2, 0.0)))
   def rot_short_norm =
   is_rotation &&
   n_comp == 4 &&
   output_res.get("comp", 0) == GLTF_COMP_SHORT &&
   output_res.get("normalized", false) &&
   int(output_res.get("cols", 1)) <= 1
   if rot_short_norm {
      def ptr = output_res.get("ptr", 0)
      def stride = int(output_res.get("stride", 0))
      if ptr && stride >= 8 {
         def alo = lo * stride
         def ahi = hi * stride
         def qa = _gltf_read_norm_i16_quat(ptr, alo)
         if lo == hi || eq(interp, "STEP") { return qa }
         def qb = _gltf_read_norm_i16_quat(ptr, ahi)
         return _gltf_nlerp_quat(qa, qb, t)
      }
   }
   if lo == hi {
      def base_idx = eq(interp, "CUBICSPLINE") ? lo * 3 + 1 : lo
      return _gltf_read_anim_tuple(data, output_res, base_idx, n_comp, packed_scalar_tuple)
   }
   if eq(interp, "STEP") {
      return _gltf_read_anim_tuple(data, output_res, lo, n_comp, packed_scalar_tuple)
   }
   if eq(interp, "CUBICSPLINE") {
      def f64 tk = _gltf_read_acc_f32(data, input_res, lo, 0)
      def f64 tk1 = _gltf_read_acc_f32(data, input_res, hi, 0)
      def f64 td = tk1 - tk
      def vk = _gltf_read_anim_tuple(data, output_res, lo * 3 + 1, n_comp, packed_scalar_tuple)
      def bk = _gltf_read_anim_tuple(data, output_res, lo * 3 + 2, n_comp, packed_scalar_tuple)
      def ak1 = _gltf_read_anim_tuple(data, output_res, hi * 3 + 0, n_comp, packed_scalar_tuple)
      def vk1 = _gltf_read_anim_tuple(data, output_res, hi * 3 + 1, n_comp, packed_scalar_tuple)
      def f64 t2 = t * t
      def f64 t3 = t2 * t
      def f64 h00 = 2.0 * t3 - 3.0 * t2 + 1.0
      def f64 h10 = t3 - 2.0 * t2 + t
      def f64 h01 = -2.0 * t3 + 3.0 * t2
      def f64 h11 = t3 - t2
      mut out = list(max(0, n_comp))
      if n_comp > 0 { __list_set_len(out, n_comp) }
      mut i = 0
      while i < n_comp {
         def f64 av = float(vk.get(i, 0.0))
         def f64 bv = float(bk.get(i, 0.0))
         def f64 cv = float(vk1.get(i, 0.0))
         def f64 dv = float(ak1.get(i, 0.0))
         out[i] = h00 * av +
         h10 * td * bv +
         h01 * cv +
         h11 * td * dv
         i += 1
      }
      if is_rotation { return _gltf_normalize_quat(out) }
      return out
   }
   def a_val = _gltf_read_anim_tuple(data, output_res, lo, n_comp, packed_scalar_tuple)
   def b_val = _gltf_read_anim_tuple(data, output_res, hi, n_comp, packed_scalar_tuple)
   if is_rotation { return _gltf_nlerp_quat(a_val, b_val, t) }
   _gltf_lerp_vec(a_val, b_val, t, n_comp)
}

fn gltf_animation_count(any gltf_data) int {
   "Returns the number of animations in the glTF asset."
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def anims = g.get("animations", 0)
   is_list(anims) ? anims.len : 0
}

fn _gltf_animation_duration_from_anim(any doc, int anim_idx) f64 {
   if !is_dict(doc) { return 0.0 }
   def anims = doc.get("animations", 0)
   def accs = doc.get("accessors", 0)
   if !is_list(anims) || !is_list(accs) || anim_idx < 0 || anim_idx >= anims.len { return 0.0 }
   def anim = anims[anim_idx]
   if !is_dict(anim) { return 0.0 }
   def samplers = anim.get("samplers", [])
   if !is_list(samplers) { return 0.0 }
   def samplers_n = samplers.len
   def accs_n = accs.len
   mut duration = 0.0
   mut si = 0
   while si < samplers_n {
      def samp = samplers[si]
      if !is_dict(samp) { si += 1 continue }
      def input_raw = samp.get("input", -1)
      if !is_int(input_raw) && !is_float(input_raw) { si += 1 continue }
      def input_idx = int(input_raw)
      if input_idx >= 0 && input_idx < accs_n {
         def input_acc = accs[input_idx]
         if is_dict(input_acc) {
            def acc_max = input_acc.get("max", 0)
            if is_list(acc_max) && acc_max.len > 0 {
               def last_t = shr._gltf_num_or(acc_max.get(0, 0.0), 0.0)
               if last_t > duration { duration = last_t }
            }
         }
      }
      si += 1
   }
   duration
}

fn _gltf_animation_duration_from_samples(any gltf_data, int anim_idx) f64 {
   if !is_dict(gltf_data) { return 0.0 }
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0.0 }
   def data = ld._gltf_primary_data_ptr(gltf_data)
   if !data { return 0.0 }
   def anims = g.get("animations", 0)
   if !is_list(anims) || anim_idx < 0 || anim_idx >= anims.len { return 0.0 }
   def anim = anims[anim_idx]
   if !is_dict(anim) { return 0.0 }
   def samplers = anim.get("samplers", [])
   if !is_list(samplers) { return 0.0 }
   def samplers_n = samplers.len
   mut duration = 0.0
   mut si = 0
   while si < samplers_n {
      def samp = samplers[si]
      if !is_dict(samp) { si += 1 continue }
      def input_idx = int(samp.get("input", -1))
      def input_res = ld._gltf_resolve_accessor_data(g, input_idx, data)
      if is_dict(input_res) {
         def count = int(input_res.get("count", 0))
         if count > 0 {
            def last_t = _gltf_read_acc_f32(data, input_res, count - 1, 0)
            if shr._gltf_anim_duration_valid(last_t) && last_t > duration { duration = last_t }
         }
         ld._gltf_release_accessor_data(input_res)
      }
      si += 1
   }
   duration
}

fn gltf_animation_info(any gltf_data, int anim_idx) any {
   "Returns {name, duration} for animation at anim_idx. Duration in seconds."
   shr._gltf_ensure_caches()
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def anims = g.get("animations", 0)
   if !is_list(anims) || anim_idx < 0 || anim_idx >= anims.len { return 0 }
   def anims_n = anims.len
   def anim_cache_key = to_str(gltf_data.get("source_path", "")) + "|" + to_str(anim_idx) + "|" + to_str(anims_n)
   if _gltf_anim_info_cache.contains(anim_cache_key) { return _gltf_anim_info_cache.get(anim_cache_key, 0) }
   def anim = anims.get(anim_idx)
   mut duration = _gltf_animation_duration_from_anim(g, anim_idx)
   if !shr._gltf_anim_duration_valid(duration) { duration = _gltf_animation_duration_from_samples(gltf_data, anim_idx) }
   if !shr._gltf_anim_duration_valid(duration) { duration = float(gltf_data.get("anim_duration_hint", 0.0)) }
   if !shr._gltf_anim_duration_valid(duration) { duration = 0.0 }
   def out = {"name": to_str(anim.get("name", "")), "duration": duration}
   _gltf_anim_info_cache = cache.cache_put_reset(shr._gltf_anim_info_cache, anim_cache_key, out, shr._GLTF_CACHE_LIMIT_MED, 64)
   out
}

fn _gltf_anim_fast_records_fail(str key) any {
   _gltf_anim_sample_cache = cache.cache_put_reset(shr._gltf_anim_sample_cache, key, false, shr._GLTF_CACHE_LIMIT_MED, 64)
   false
}

fn _gltf_anim_fast_records(any gltf_data, int anim_idx) any {
   shr._gltf_ensure_caches()
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def data = ld._gltf_primary_data_ptr(gltf_data)
   if !data { return 0 }
   def key = shr._gltf_cache_key_from_data(gltf_data) + ":data:" + to_str(to_int(data)) + ":anim:" + to_str(int(anim_idx))
   if _gltf_anim_sample_cache.contains(key) { return _gltf_anim_sample_cache.get(key, 0) }
   def anims = g.get("animations", 0)
   if !is_list(anims) || anim_idx < 0 || anim_idx >= anims.len { return _gltf_anim_fast_records_fail(key) }
   def anim = anims.get(anim_idx)
   if !is_dict(anim) { return _gltf_anim_fast_records_fail(key) }
   def channels = anim.get("channels", [])
   def samplers = anim.get("samplers", [])
   if !is_list(channels) || !is_list(samplers) { return _gltf_anim_fast_records_fail(key) }
   def channels_n = channels.len
   def samplers_n = samplers.len
   mut records = list(0)
   mut ci = 0
   while ci < channels_n {
      def ch = channels[ci]
      def tgt = is_dict(ch) ? ch.get("target", 0) : 0
      def samp_idx = is_dict(ch) ? int(ch.get("sampler", -1)) : -1
      if !is_dict(tgt) || samp_idx < 0 || samp_idx >= samplers_n { return _gltf_anim_fast_records_fail(key) }
      if is_dict(tgt.get("extensions", 0)) { return _gltf_anim_fast_records_fail(key) }
      def node_idx = int(tgt.get("node", -1))
      def path = to_str(tgt.get("path", ""))
      mut path_code = 0
      mut n_comp = 0
      if path == "translation" { path_code = 1 n_comp = 3 }
      elif path == "rotation" { path_code = 2 n_comp = 4 }
      elif path == "scale" { path_code = 3 n_comp = 3 }
      else { return _gltf_anim_fast_records_fail(key) }
      if node_idx < 0 { return _gltf_anim_fast_records_fail(key) }
      def samp = samplers[samp_idx]
      if !is_dict(samp) { return _gltf_anim_fast_records_fail(key) }
      def interp = _gltf_anim_interp_mode(samp.get("interpolation", "LINEAR"))
      mut interp_code = 0
      if interp == "STEP" { interp_code = 1 }
      elif interp != "LINEAR" { return _gltf_anim_fast_records_fail(key) }
      def input_res = ld._gltf_resolve_accessor_data(g, int(samp.get("input", -1)), data)
      def output_res = ld._gltf_resolve_accessor_data(g, int(samp.get("output", -1)), data)
      if !is_dict(input_res) || !is_dict(output_res) {
         ld._gltf_release_accessor_data(input_res)
         ld._gltf_release_accessor_data(output_res)
         return _gltf_anim_fast_records_fail(key)
      }
      if input_res.get("owned", false) || output_res.get("owned", false) {
         ld._gltf_release_accessor_data(input_res)
         ld._gltf_release_accessor_data(output_res)
         return _gltf_anim_fast_records_fail(key)
      }
      if int(input_res.get("comp", 0)) != GLTF_COMP_FLOAT || int(output_res.get("comp", 0)) != GLTF_COMP_FLOAT {
         ld._gltf_release_accessor_data(input_res)
         ld._gltf_release_accessor_data(output_res)
         return _gltf_anim_fast_records_fail(key)
      }
      if int(input_res.get("type_count", 1)) != 1 || int(output_res.get("type_count", 0)) != n_comp {
         ld._gltf_release_accessor_data(input_res)
         ld._gltf_release_accessor_data(output_res)
         return _gltf_anim_fast_records_fail(key)
      }
      def in_ptr = input_res.get("ptr", 0)
      def out_ptr = output_res.get("ptr", 0)
      def count = int(input_res.get("count", 0))
      if !in_ptr || !out_ptr || count <= 0 || int(output_res.get("count", 0)) < count {
         ld._gltf_release_accessor_data(input_res)
         ld._gltf_release_accessor_data(output_res)
         return _gltf_anim_fast_records_fail(key)
      }
      records = records.append([node_idx, path_code, in_ptr, out_ptr, count, int(input_res.get("stride", 4)), int(output_res.get("stride", n_comp * 4)), n_comp, 0, interp_code])
      ld._gltf_release_accessor_data(input_res)
      ld._gltf_release_accessor_data(output_res)
      ci += 1
   }
   if records.len != channels_n { return _gltf_anim_fast_records_fail(key) }
   _gltf_anim_sample_cache = cache.cache_put_reset(shr._gltf_anim_sample_cache, key, records, shr._GLTF_CACHE_LIMIT_MED, 64)
   records
}

@jit
fn _gltf_anim_record_bracket(any rec, f64 time_sec) list {
   def in_ptr = rec.get(2, 0)
   def count = int(rec.get(4, 0))
   def stride = int(rec.get(5, 4))
   if !in_ptr || count <= 1 { return [0, 0, 0.0] }
   def f64 first_t = f32le(in_ptr, 0)
   if time_sec <= first_t {
      rec[8] = 0
      return [0, 0, 0.0]
   }
   def f64 last_t = f32le(in_ptr, (count - 1) * stride)
   if time_sec >= last_t {
      rec[8] = count - 1
      return [count - 1, count - 1, 0.0]
   }
   mut lo = int(rec.get(8, 0))
   if lo < 0 || lo >= count - 1 { lo = 0 }
   mut f64 t_lo = f32le(in_ptr, lo * stride)
   mut f64 t_hi = f32le(in_ptr, (lo + 1) * stride)
   while lo > 0 && time_sec < t_lo {
      lo -= 1
      t_lo = f32le(in_ptr, lo * stride)
      t_hi = f32le(in_ptr, (lo + 1) * stride)
   }
   while lo + 1 < count - 1 && time_sec >= t_hi {
      lo += 1
      t_lo = t_hi
      t_hi = f32le(in_ptr, (lo + 1) * stride)
   }
   rec[8] = lo
   def f64 alpha = _gltf_anim_alpha(time_sec, t_lo, t_hi)
   [lo, lo + 1, alpha]
}

@jit
fn _gltf_anim_clean_tiny(f64 v) f64 {
   abs(v) < 0.000000000001 ? 0.0 : v
}

@jit
fn _gltf_anim_fast_tuple(any rec, int idx) list {
   def out_ptr = rec.get(3, 0)
   def stride = int(rec.get(6, 0))
   def n_comp = int(rec.get(7, 0))
   def off = idx * stride
   if n_comp == 4 {
      return [
         _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 0))),
         _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 4))),
         _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 8))),
         _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 12)))
      ]
   }
   [
      _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 0))),
      _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 4))),
      _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 8)))
   ]
}

@jit
fn _gltf_anim_fast_tuple_into(any rec, int idx, list out) bool {
   def out_ptr = rec.get(3, 0)
   def stride = int(rec.get(6, 0))
   def n_comp = int(rec.get(7, 0))
   def off = idx * stride
   if n_comp == 4 {
      out[0] = _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 0)))
      out[1] = _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 4)))
      out[2] = _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 8)))
      out[3] = _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 12)))
      return true
   }
   out[0] = _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 0)))
   out[1] = _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 4)))
   out[2] = _gltf_anim_clean_tiny(float(f32le(out_ptr, off + 8)))
   true
}

@jit
fn _gltf_anim_fast_value_into(any rec, f64 time_sec, list out) bool {
   "Samples one fast channel into a caller-owned list, avoiding per-frame values."
   def in_ptr = rec.get(2, 0)
   def count = int(rec.get(4, 0))
   def in_stride = int(rec.get(5, 4))
   mut lo = 0
   mut hi = 0
   mut f64 t = 0.0
   if in_ptr && count > 1 {
      def f64 first_t = f32le(in_ptr, 0)
      if time_sec <= first_t {
         rec[8] = 0
      } else {
         def f64 last_t = f32le(in_ptr, (count - 1) * in_stride)
         if time_sec >= last_t {
            lo = count - 1
            hi = lo
            rec[8] = lo
         } else {
            lo = int(rec.get(8, 0))
            if lo < 0 || lo >= count - 1 { lo = 0 }
            mut f64 t_lo = f32le(in_ptr, lo * in_stride)
            mut f64 t_hi = f32le(in_ptr, (lo + 1) * in_stride)
            while lo > 0 && time_sec < t_lo {
               lo -= 1
               t_lo = f32le(in_ptr, lo * in_stride)
               t_hi = f32le(in_ptr, (lo + 1) * in_stride)
            }
            while lo + 1 < count - 1 && time_sec >= t_hi {
               lo += 1
               t_lo = t_hi
               t_hi = f32le(in_ptr, (lo + 1) * in_stride)
            }
            rec[8] = lo
            hi = lo + 1
            t = _gltf_anim_alpha(time_sec, t_lo, t_hi)
         }
      }
   }
   if lo == hi || int(rec.get(9, 0)) == 1 { return _gltf_anim_fast_tuple_into(rec, lo, out) }
   def out_ptr = rec.get(3, 0)
   def stride = int(rec.get(6, 0))
   def n_comp = int(rec.get(7, 0))
   def lo_off = lo * stride
   def hi_off = hi * stride
   if n_comp == 4 && int(rec.get(1, 0)) == 2 {
      def f64 ax = f32le(out_ptr, lo_off + 0)
      def f64 ay = f32le(out_ptr, lo_off + 4)
      def f64 az = f32le(out_ptr, lo_off + 8)
      def f64 aw = f32le(out_ptr, lo_off + 12)
      mut f64 bx = f32le(out_ptr, hi_off + 0)
      mut f64 by = f32le(out_ptr, hi_off + 4)
      mut f64 bz = f32le(out_ptr, hi_off + 8)
      mut f64 bw = f32le(out_ptr, hi_off + 12)
      mut f64 dot = ax * bx + ay * by + az * bz + aw * bw
      if dot < 0.0 { bx = -bx by = -by bz = -bz bw = -bw dot = 0.0 - dot }
      if dot > 0.9995 {
         def f64 rx = ax + (bx - ax) * t
         def f64 ry = ay + (by - ay) * t
         def f64 rz = az + (bz - az) * t
         def f64 rw = aw + (bw - aw) * t
         def f64 len2 = rx * rx + ry * ry + rz * rz + rw * rw
         if len2 <= 0.000001 {
            out[0] = 0.0 out[1] = 0.0 out[2] = 0.0 out[3] = 1.0
            return true
         }
         def f64 inv_len = 1.0 / sqrt(len2)
         out[0] = _gltf_anim_clean_tiny(rx * inv_len)
         out[1] = _gltf_anim_clean_tiny(ry * inv_len)
         out[2] = _gltf_anim_clean_tiny(rz * inv_len)
         out[3] = _gltf_anim_clean_tiny(rw * inv_len)
         return true
      }
      if dot > 1.0 { dot = 1.0 }
      def f64 theta_0 = acos(dot)
      def f64 sin_theta_0 = sin(theta_0)
      if abs(sin_theta_0) <= 0.000001 {
         out[0] = ax out[1] = ay out[2] = az out[3] = aw
         return true
      }
      def f64 theta = theta_0 * t
      def f64 sin_theta = sin(theta)
      def f64 s0 = cos(theta) - dot * sin_theta / sin_theta_0
      def f64 s1 = sin_theta / sin_theta_0
      def f64 rx = ax * s0 + bx * s1
      def f64 ry = ay * s0 + by * s1
      def f64 rz = az * s0 + bz * s1
      def f64 rw = aw * s0 + bw * s1
      def f64 len2 = rx * rx + ry * ry + rz * rz + rw * rw
      if len2 <= 0.000001 {
         out[0] = 0.0 out[1] = 0.0 out[2] = 0.0 out[3] = 1.0
         return true
      }
      def f64 inv_len = 1.0 / sqrt(len2)
      out[0] = _gltf_anim_clean_tiny(rx * inv_len)
      out[1] = _gltf_anim_clean_tiny(ry * inv_len)
      out[2] = _gltf_anim_clean_tiny(rz * inv_len)
      out[3] = _gltf_anim_clean_tiny(rw * inv_len)
      return true
   }
   if n_comp == 4 {
      def f64 ax = f32le(out_ptr, lo_off + 0)
      def f64 ay = f32le(out_ptr, lo_off + 4)
      def f64 az = f32le(out_ptr, lo_off + 8)
      def f64 aw = f32le(out_ptr, lo_off + 12)
      def f64 bx = f32le(out_ptr, hi_off + 0)
      def f64 by = f32le(out_ptr, hi_off + 4)
      def f64 bz = f32le(out_ptr, hi_off + 8)
      def f64 bw = f32le(out_ptr, hi_off + 12)
      out[0] = _gltf_anim_clean_tiny(ax + (bx - ax) * t)
      out[1] = _gltf_anim_clean_tiny(ay + (by - ay) * t)
      out[2] = _gltf_anim_clean_tiny(az + (bz - az) * t)
      out[3] = _gltf_anim_clean_tiny(aw + (bw - aw) * t)
      return true
   }
   def f64 ax = f32le(out_ptr, lo_off + 0)
   def f64 ay = f32le(out_ptr, lo_off + 4)
   def f64 az = f32le(out_ptr, lo_off + 8)
   def f64 bx = f32le(out_ptr, hi_off + 0)
   def f64 by = f32le(out_ptr, hi_off + 4)
   def f64 bz = f32le(out_ptr, hi_off + 8)
   out[0] = _gltf_anim_clean_tiny(ax + (bx - ax) * t)
   out[1] = _gltf_anim_clean_tiny(ay + (by - ay) * t)
   out[2] = _gltf_anim_clean_tiny(az + (bz - az) * t)
   true
}

@jit
fn _gltf_anim_fast_value(any rec, f64 time_sec) list {
   def n_comp = int(rec.get(7, 3))
   def n = n_comp == 4 ? 4 : 3
   mut out = list(n)
   __list_set_len(out, n)
   _gltf_anim_fast_value_into(rec, time_sec, out)
   out
}

fn _gltf_sample_animation_fast(any gltf_data, int anim_idx, f64 time_sec, bool node_list=true) any {
   if !shr._gltf_anim_fast_enabled() { return 0 }
   def g = gltf_data.get("gltf", 0)
   def skins = is_dict(g) ? g.get("skins", 0) : 0
   if is_list(skins) && skins.len > 0 && !shr._gltf_anim_fast_skin_enabled() { return 0 }
   def records = _gltf_anim_fast_records(gltf_data, anim_idx)
   if !is_list(records) { return 0 }
   def nodes = is_dict(g) ? g.get("nodes", 0) : 0
   def nodes_n = is_list(nodes) ? nodes.len : 0
   ;; Sized by the clip's channels, not the scene's nodes: a merged sample
   ;; makes one of these per clip every frame.
   def rec_n = records.len
   mut overrides = dict(max(16, rec_n * 4 + 8))
   mut node_slots = dict(max(8, rec_n * 2))
   mut node_ids = list(0)
   mut node_keys = list(0)
   mut t_values = list(0)
   mut r_values = list(0)
   mut s_values = list(0)
   mut node_overrides = list(0)
   mut i = 0
   while i < rec_n {
      def rec = records[i]
      def node_idx = int(rec.get(0, -1))
      def path_code = int(rec.get(1, 0))
      def val = _gltf_anim_fast_value(rec, time_sec)
      def node_key = to_str(node_idx)
      mut slot = int(node_slots.get(node_idx, -1))
      if slot < 0 || slot >= node_ids.len {
         slot = node_ids.len
         node_ids = node_ids.append(node_idx)
         node_keys = node_keys.append(node_key)
         t_values = t_values.append(0)
         r_values = r_values.append(0)
         s_values = s_values.append(0)
         node_slots[node_idx] = slot
      }
      if path_code == 1 { t_values[slot] = val }
      elif path_code == 2 { r_values[slot] = val }
      elif path_code == 3 { s_values[slot] = val }
      i += 1
   }
   ;; The per-node lookup list costs a store per scene node; merged samples
   ;; never read it.
   def fast_n = node_list ? nodes_n : 0
   mut fast_node_overrides = list(fast_n)
   if fast_n > 0 { __list_set_len(fast_node_overrides, fast_n) }
   mut ni = 0
   while ni < fast_n {
      fast_node_overrides[ni] = 0
      ni += 1
   }
   def node_n = node_ids.len
   mut oi = 0
   while oi < node_n {
      def node_idx = int(node_ids[oi])
      def node_key = to_str(node_keys[oi])
      mut node_ov = {"node": node_idx, "node_key": node_key}
      def tv = t_values[oi]
      def rv = r_values[oi]
      def sv = s_values[oi]
      if is_list(tv) { node_ov["T"] = tv }
      if is_list(rv) { node_ov["R"] = rv }
      if is_list(sv) { node_ov["S"] = sv }
      node_overrides = node_overrides.append(node_ov)
      if node_idx >= 0 && node_idx < fast_n { fast_node_overrides[node_idx] = node_ov }
      overrides[node_idx] = node_ov
      overrides[node_key] = node_ov
      oi += 1
   }
   overrides["__nodes"] = node_overrides
   if node_list { overrides["__fast_node_overrides"] = fast_node_overrides }
   overrides["__fast_numeric"] = true
   overrides
}

fn _gltf_anim_sample_component_count(str path, bool is_visibility_pointer, any ptr_mat_target, any input_res, any output_res, int key_mult) int {
   if is_visibility_pointer { return 1 }
   if is_dict(ptr_mat_target) {
      def kind = to_str(ptr_mat_target.get("kind", ""))
      if kind == "baseColorFactor" { return 4 }
      if kind == "emissiveFactor" { return 3 }
      if kind=="emissiveStrength" || kind=="lightIntensity" { return 1 }
      if kind == "metallicFactor" || kind == "roughnessFactor" || kind == "alphaCutoff" { return 1 }
      if kind == "uvOffset" || kind == "uvScale" { return 2 }
      if kind == "uvRotation" || kind == "uvTexCoord" { return 1 }
   }
   if eq(path, "rotation") { return 4 }
   if eq(path, "weights") { return max(1, int(output_res.get("count", 0)) / max(1, int(input_res.get("count", 1)) * key_mult)) }
   3
}

fn _gltf_anim_store_override(
   dict overrides, bool is_material_pointer, any ptr_mat_target,
   bool is_visibility_pointer, int ptr_vis_node_idx, int node_idx, str path, any val
) dict {
   if is_material_pointer {
      mut ptrs = overrides.get("__pointers", [])
      def pmat = ptr_mat_target.get("material", -1)
      def pmat_i = is_int(pmat) ? int(pmat) : (is_str(pmat) ? core.str.parse_int(to_str(pmat), 10) : -1)
      ptrs = ptrs.append({"material": pmat_i, "kind": to_str(ptr_mat_target.get("kind", "")), "slot": to_str(ptr_mat_target.get("slot", "")), "value": val})
      overrides["__pointers"] = ptrs
      return overrides
   }
   def dst_node_idx = is_visibility_pointer ? ptr_vis_node_idx : node_idx
   mut node_ov = shr._gltf_anim_override_for_node(overrides, dst_node_idx)
   if !is_dict(node_ov) { node_ov = dict(4) }
   node_ov["node"] = dst_node_idx
   node_ov["node_key"] = to_str(dst_node_idx)
   def key = is_visibility_pointer ? "VIS" : (eq(path, "translation") ? "T" : (eq(path, "rotation") ? "R" : (eq(path, "scale") ? "S" : "W")))
   if is_visibility_pointer {
      def visf = 0.0 + val.get(0, 1.0)
      node_ov[key] = visf >= 0.5
   } else {
      node_ov[key] = val
   }
   overrides[dst_node_idx] = node_ov
   overrides[to_str(dst_node_idx)] = node_ov
   mut nodes_ov = overrides.get("__nodes", [])
   mut found = false
   mut ni = 0
   while is_list(nodes_ov) && ni < nodes_ov.len {
      def rec = nodes_ov[ni]
      if is_dict(rec) && to_str(rec.get("node_key", "")) == to_str(dst_node_idx) {
         nodes_ov[ni] = node_ov
         found = true
         break
      }
      ni += 1
   }
   if !found { nodes_ov = nodes_ov.append(node_ov) }
   overrides["__nodes"] = nodes_ov
   overrides
}

fn _gltf_anim_wrap_time_value(f64 t_raw, f64 dur) f64 {
   mut t = float(t_raw)
   if is_nan(t) || is_inf(t) { t = 0.0 }
   if abs(t) > 1000000.0 { t = 0.0 }
   if dur > 0.0001 {
      while t >= dur { t -= dur }
      while t < 0.0 { t += dur }
   }
   t
}

fn _gltf_anim_wrap_time(any gltf_data, int anim_idx, f64 time_sec) f64 {
   if anim_idx < 0 { return _gltf_anim_wrap_time_value(time_sec, float(gltf_data.get("anim_duration_hint", 0.0))) }
   def info = gltf_animation_info(gltf_data, anim_idx)
   def dur = is_dict(info) ? float(info.get("duration", 0.0)) : 0.0
   _gltf_anim_wrap_time_value(time_sec, dur)
}

;; Refresh the pose `gltf_sample_animation_into` returned for the same clip: its
;; dicts and value lists are overwritten, so a clip that plays every frame
;; allocates once. Any other `prior` gives a new pose.
fn gltf_sample_animation_into(any gltf_data, int anim_idx, f64 time_sec, any prior=0) any {
   "Like gltf_sample_animation without the per-node list, reusing `prior` in place. The caller must own `prior` and keep no older pose."
   def f64 at = _gltf_anim_wrap_time(gltf_data, anim_idx, time_sec)
   def records = _gltf_anim_fast_records(gltf_data, anim_idx)
   if is_list(records) && is_dict(prior) && __ffi_untag_ptr(prior.get("__records", 0)) == __ffi_untag_ptr(records) {
      def slots = prior.get("__slots", 0)
      if is_list(slots) && slots.len == records.len {
         for i in range(records.len) { _ = _gltf_anim_fast_value_into(records[i], at, slots[i]) }
         return prior
      }
   }
   mut pose = gltf_sample_animation(gltf_data, anim_idx, time_sec, false)
   if !is_list(records) || !is_dict(pose) || !pose.contains("__fast_numeric") { return pose }
   ;; A channel writes the list its node shows. When two channels drive one
   ;; property the later one wins, as in the sampler.
   mut list slots = []
   for rec in records {
      def node = pose.get(int(rec.get(0, -1)), 0)
      def int code = int(rec.get(1, 0))
      def value = is_dict(node) ? node.get(code == 1 ? "T" : (code == 2 ? "R" : "S"), 0) : 0
      if !is_list(value) { return pose }
      slots = slots.append(value)
   }
   pose["__slots"] = slots
   pose["__records"] = records
   pose
}

fn gltf_sample_animation(any gltf_data, int anim_idx, f64 time_sec, bool node_list=true) any {
   "Sample animation at time_sec. Returns {node_idx: {T:[x,y,z], R:[x,y,z,w], S:[x,y,z]}} overrides.
   node_list=false skips the per-node lookup list a single clip's pose uses."
   def sample_t = _gltf_anim_wrap_time(gltf_data, anim_idx, time_sec)
   def fast = _gltf_sample_animation_fast(gltf_data, anim_idx, sample_t, node_list)
   if is_dict(fast) { return fast }
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def anims = g.get("animations", 0)
   if !is_list(anims) || anim_idx < 0 || anim_idx >= anims.len { return 0 }
   def anim = anims.get(anim_idx)
   def data = ld._gltf_primary_data_ptr(gltf_data)
   if !data { return 0 }
   def channels = anim.get("channels", [])
   def samplers  = anim.get("samplers", [])
   def nodes = g.get("nodes", 0)
   def channels_n = is_list(channels) ? channels.len : 0
   def samplers_n = is_list(samplers) ? samplers.len : 0
   def nodes_n = is_list(nodes) ? nodes.len : 0
   mut overrides = dict(max(16, channels_n * 4 + 8))
   mut ci = 0
   while ci < channels_n {
      def ch = channels.get(ci)
      def tgt = ch.get("target", 0)
      def samp_idx = int(ch.get("sampler", -1))
      if is_dict(tgt) && samp_idx >= 0 && samp_idx < samplers_n {
         def tgt_ext = tgt.get("extensions", 0)
         def ptr_ext = is_dict(tgt_ext) ? tgt_ext.get("KHR_animation_pointer", 0) : 0
         def ptr = is_dict(ptr_ext) ? to_str(ptr_ext.get("pointer", "")) : ""
         def node_idx = int(tgt.get("node", -1))
         def path = to_str(tgt.get("path", ""))
         def ptr_vis_node_idx = shr._gltf_pointer_node_visibility_idx(ptr)
         def is_visibility_pointer = ptr_vis_node_idx >= 0
         def ptr_mat_target = _gltf_sample_pointer_target(ptr)
         def is_material_pointer = is_dict(ptr_mat_target)
         if (node_idx >= 0
            && (eq(path, "translation")
               || eq(path, "rotation")
               || eq(path, "scale")
               || eq(path, "weights")))
         || is_visibility_pointer
         || is_material_pointer{
            def samp = samplers.get(samp_idx)
            def input_idx  = int(samp.get("input",  -1))
            def output_idx = int(samp.get("output", -1))
            def input_res  = ld._gltf_resolve_accessor_data(g, input_idx,  data)
            def output_res = ld._gltf_resolve_accessor_data(g, output_idx, data)
            if is_dict(input_res) && is_dict(output_res) {
               def key_mult = eq(_gltf_anim_interp_mode(samp.get("interpolation", "LINEAR")), "CUBICSPLINE") ? 3 : 1
               def n_comp = _gltf_anim_sample_component_count(path, is_visibility_pointer, ptr_mat_target, input_res, output_res, key_mult)
               def is_rot = eq(path, "rotation")
               def packed_scalar_tuple =
               eq(path, "weights") &&
               int(output_res.get("type_count", 1)) == 1 &&
               n_comp > 1
               def val = _gltf_sample_channel(data, samp, input_res, output_res, sample_t, n_comp, is_rot, packed_scalar_tuple)
               overrides = _gltf_anim_store_override(overrides, is_material_pointer, ptr_mat_target, is_visibility_pointer, ptr_vis_node_idx, node_idx, path, val)
            }
            ld._gltf_release_accessor_data(input_res)
            ld._gltf_release_accessor_data(output_res)
         }
      }
      ci += 1
   }
   overrides
}

fn _gltf_anim_slow_records(any gltf_data, int anim_idx) any {
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def anims = g.get("animations", 0)
   if !is_list(anims) || anim_idx < 0 || anim_idx >= anims.len { return 0 }
   def anim = anims.get(anim_idx)
   if !is_dict(anim) { return 0 }
   def data = ld._gltf_primary_data_ptr(gltf_data)
   if !data { return 0 }
   def channels = anim.get("channels", [])
   def samplers = anim.get("samplers", [])
   if !is_list(channels) || !is_list(samplers) { return 0 }
   def channels_n = channels.len
   def samplers_n = samplers.len
   mut recs = []
   mut ci = 0
   while ci < channels_n {
      def ch = channels.get(ci)
      if is_dict(ch) {
         def tgt = ch.get("target", 0)
         def samp_idx = int(ch.get("sampler", -1))
         if is_dict(tgt) && samp_idx >= 0 && samp_idx < samplers_n {
            def tgt_ext = tgt.get("extensions", 0)
            def ptr_ext = is_dict(tgt_ext) ? tgt_ext.get("KHR_animation_pointer", 0) : 0
            def ptr = is_dict(ptr_ext) ? to_str(ptr_ext.get("pointer", "")) : ""
            def node_idx = int(tgt.get("node", -1))
            def path = to_str(tgt.get("path", ""))
            def ptr_vis_node_idx = shr._gltf_pointer_node_visibility_idx(ptr)
            def is_visibility_pointer = ptr_vis_node_idx >= 0
            def ptr_mat_target = _gltf_sample_pointer_target(ptr)
            def is_material_pointer = is_dict(ptr_mat_target)
            if (node_idx >= 0 && (eq(path, "translation") || eq(path, "rotation") || eq(path, "scale") || eq(path, "weights"))) || is_visibility_pointer || is_material_pointer {
               def samp = samplers.get(samp_idx)
               if is_dict(samp) {
                  def input_idx = int(samp.get("input", -1))
                  def output_idx = int(samp.get("output", -1))
                  def input_res = ld._gltf_resolve_accessor_data(g, input_idx, data)
                  def output_res = ld._gltf_resolve_accessor_data(g, output_idx, data)
                  if is_dict(input_res) && is_dict(output_res) {
                     def interp = _gltf_anim_interp_mode(samp.get("interpolation", "LINEAR"))
                     def key_mult = eq(interp, "CUBICSPLINE") ? 3 : 1
                     def n_comp = _gltf_anim_sample_component_count(path, is_visibility_pointer, ptr_mat_target, input_res, output_res, key_mult)
                     def is_rot = eq(path, "rotation")
                     def packed = eq(path, "weights") && int(output_res.get("type_count", 1)) == 1 && n_comp > 1
                     if is_material_pointer {
                        def pmat = ptr_mat_target.get("material", -1)
                        def pmat_i = is_int(pmat) ? int(pmat) : (is_str(pmat) ? core.str.parse_int(to_str(pmat), 10) : -1)
                        recs = recs.append({"mat": true, "mat_i": pmat_i, "kind": to_str(ptr_mat_target.get("kind", "")), "slot": to_str(ptr_mat_target.get("slot", "")), "n_comp": n_comp, "interp": interp, "packed": packed, "rot": is_rot, "in": input_res, "out": output_res})
                     } else {
                        def dst_node = is_visibility_pointer ? ptr_vis_node_idx : node_idx
                        mut field = 0
                        if is_visibility_pointer { field = 5 }
                        elif eq(path, "translation") { field = 1 }
                        elif eq(path, "rotation") { field = 2 }
                        elif eq(path, "scale") { field = 3 }
                        else { field = 4 }
                        recs = recs.append({"mat": false, "node": dst_node, "field": field, "n_comp": n_comp, "interp": interp, "packed": packed, "rot": is_rot, "in": input_res, "out": output_res})
                     }
                  } else {
                     ld._gltf_release_accessor_data(input_res)
                     ld._gltf_release_accessor_data(output_res)
                  }
               }
            }
         }
      }
      ci += 1
   }
   recs
}

mut _gltf_merged_plan_cache = dict(8)
mut int _mp_calls = 0
mut int _mp_plan_ns = 0
mut int _mp_fast_ns = 0
mut int _mp_slow_ns = 0
mut int _mp_fast_clips = 0
mut int _mp_slow_clips = 0
mut int _mp_fast_recs = 0
mut int _mp_plan_misses = 0
mut _mp_slow_by_clip = dict(16)
mut bool _mp_dbg_once = false

fn _gltf_sample_pointer_target(str pointer) any {
   ;; Both single-clip sampling and merged playback carry scalar light
   ;; channels in the pointer list. Material buckets skip negative indices.
   if str.find(pointer,"/extensions/KHR_lights_punctual/lights/")==0 {
      def parts=str.split(pointer,"/")
      if parts.len==6 && parts[5]=="intensity" && str.parse_int(parts[4],10)>=0 {
         return {"material":-1,"kind":"lightIntensity","slot":parts[4]}
      }
      return 0
   }
   shr._gltf_pointer_material_target(pointer)
}

fn _gltf_pointer_light_id(str pointer) int {
   if pointer.len == 0 { return -1 }
   def parts = str.split(pointer, "/")
   if !is_list(parts) || parts.len < 5 { return -1 }
   if to_str(parts[1]) != "extensions" || to_str(parts[2]) != "KHR_lights_punctual" || to_str(parts[3]) != "lights" { return -1 }
   str.parse_int(to_str(parts[4]), 10)
}

fn _gltf_scene_filter(any g, any gltf_data) any {
   "Reachable nodes and used material/light indices for the active scene,
   or 0 when the scene cannot be resolved(include every clip)."
   if !is_dict(g) { return 0 }
   def nodes = g.get("nodes", 0)
   def scenes = g.get("scenes", 0)
   if !is_list(nodes) || !is_list(scenes) || scenes.len == 0 { return 0 }
   def si = shr._gltf_active_scene_idx(g, gltf_data)
   if si < 0 || si >= scenes.len { return 0 }
   def scene = scenes.get(si, 0)
   def roots = is_dict(scene) ? scene.get("nodes", 0) : 0
   if !is_list(roots) { return 0 }
   def nodes_n = nodes.len
   mut reach = list(nodes_n)
   if nodes_n > 0 { __list_set_len(reach, nodes_n) }
   mut ri = 0
   while ri < nodes_n { reach[ri] = false ri += 1 }
   mut stack = []
   for root in roots {
      def r = int(root)
      if r >= 0 && r < nodes_n { stack = stack.append(r) }
   }
   mut used_mats = dict(32)
   mut used_lights = dict(16)
   def meshes = g.get("meshes", 0)
   while stack.len > 0 {
      def ni = int(stack.get(stack.len - 1))
      stack.pop()
      if ni < 0 || ni >= nodes_n || reach[ni] { continue }
      reach[ni] = true
      def node = nodes.get(ni, 0)
      if !is_dict(node) { continue }
      def children = node.get("children", 0)
      if is_list(children) {
         for c in children {
            def ci = int(c)
            if ci >= 0 && ci < nodes_n && !reach[ci] { stack = stack.append(ci) }
         }
      }
      def exts = node.get("extensions", 0)
      if is_dict(exts) {
         def khr_l = exts.get("KHR_lights_punctual", 0)
         if is_dict(khr_l) {
            def li = int(khr_l.get("light", -1))
            if li >= 0 { used_lights[li] = true }
         }
      }
      def mi = int(node.get("mesh", -1))
      if is_list(meshes) && mi >= 0 && mi < meshes.len {
         def mesh = meshes.get(mi, 0)
         def prims = is_dict(mesh) ? mesh.get("primitives", 0) : 0
         if is_list(prims) {
            for prim in prims {
               if !is_dict(prim) { continue }
               def mat_i = int(prim.get("material", -1))
               if mat_i >= 0 { used_mats[mat_i] = true }
               def pext = prim.get("extensions", 0)
               def variants = is_dict(pext) ? pext.get("KHR_materials_variants", 0) : 0
               def mappings = is_dict(variants) ? variants.get("mappings", 0) : 0
               if is_list(mappings) {
                  for m in mappings {
                     if is_dict(m) {
                        def vm = int(m.get("material", -1))
                        if vm >= 0 { used_mats[vm] = true }
                     }
                  }
               }
            }
         }
      }
   }
   {"reach": reach, "mats": used_mats, "lights": used_lights}
}

fn _gltf_anim_clip_affects_scene(any anim, any filter) any {
   "True when any channel of the clip can affect the filtered active scene.
   Unknown pointer shapes stay included so unusual extensions keep working."
   if !is_dict(filter) { return true }
   if !is_dict(anim) { return true }
   def channels = anim.get("channels", 0)
   if !is_list(channels) || channels.len == 0 { return false }
   def reach = filter.get("reach", 0)
   def used_mats = filter.get("mats", 0)
   def used_lights = filter.get("lights", 0)
   def nodes = 0
   for ch in channels {
      if !is_dict(ch) { return true }
      def tgt = ch.get("target", 0)
      if !is_dict(tgt) { return true }
      def tgt_ext = tgt.get("extensions", 0)
      def ptr_ext = is_dict(tgt_ext) ? tgt_ext.get("KHR_animation_pointer", 0) : 0
      def ptr = is_dict(ptr_ext) ? to_str(ptr_ext.get("pointer", "")) : ""
      if ptr.len > 0 {
         def node_vis = shr._gltf_pointer_node_visibility_idx(ptr)
         if node_vis >= 0 {
            if node_vis < reach.len && bool(reach[node_vis]) { return true }
            continue
         }
         def mat_t = shr._gltf_pointer_material_target(ptr)
         if is_dict(mat_t) {
            def mi = int(mat_t.get("material", -1))
            if mi < 0 || bool(used_mats.get(mi, false)) { return true }
            continue
         }
         if str.find(ptr, "/materials/") == 0 { return true }
         if str.find(ptr, "/extensions/KHR_lights_punctual/lights/") == 0 {
            def li = _gltf_pointer_light_id(ptr)
            if li < 0 || bool(used_lights.get(li, false)) { return true }
            continue
         }
         return true
      }
      if ptr.len == 0 && is_dict(tgt.get("extensions", 0)) { return true }
      def ni = int(tgt.get("node", -1))
      if ni < 0 { return true }
      if ni < reach.len && bool(reach[ni]) { return true }
   }
   false
}

fn _gltf_merged_plan(any gltf_data, int anims_n) list {
   def g = gltf_data.get("gltf", 0)
   def fast_on = shr._gltf_anim_fast_enabled()
   def skin_ok = shr._gltf_anim_fast_skin_enabled()
   def scene_idx = is_dict(g) ? shr._gltf_active_scene_idx(g, gltf_data) : -1
   def stored = gltf_data.get("__merged_plan", 0)
   if is_list(stored) && stored.len == 5 &&
   int(stored.get(0, -1)) == anims_n && bool(stored.get(1)) == fast_on &&
   bool(stored.get(2)) == skin_ok && int(stored.get(3, -2)) == scene_idx {
      def cached = stored.get(4, 0)
      if is_list(cached) { return cached }
   }
   _mp_plan_misses += 1
   def skins = g.get("skins", 0)
   def skin_blocks_fast = is_list(skins) && skins.len > 0 && !skin_ok
   def anims = g.get("animations", 0)
   def scene_filter = _gltf_scene_filter(g, gltf_data)
   mut plan = []
   mut ai = 0
   while ai < anims_n {
      def anim = is_list(anims) && ai < anims.len ? anims.get(ai, 0) : 0
      def act = _gltf_anim_clip_affects_scene(anim, scene_filter)
      if !act {
         plan = plan.append([[], 0.0, []])
         ai += 1
         continue
      }
      def info = gltf_animation_info(gltf_data, ai)
      def f64 dur = is_dict(info) ? float(info.get("duration", 0.0)) : 0.0
      mut recs = 0
      if fast_on && !skin_blocks_fast {
         def fr = _gltf_anim_fast_records(gltf_data, ai)
         if is_list(fr) { recs = fr }
      }
      mut slow_records = 0
      if !is_list(recs) {
         def sr = _gltf_anim_slow_records(gltf_data, ai)
         if is_list(sr) { slow_records = sr }
      }
      plan = plan.append([recs, dur, slow_records])
      ai += 1
   }
   ;; Drop fast channels overwritten by a later clip on the same node/path;
   ;; the merged sampler only keeps the last writer, so sampling them is waste.
   if plan.len > 1 {
      mut last = dict(256)
      mut fi = 0
      while fi < plan.len {
         def entry = plan[fi]
         def recs = entry.get(0, 0)
         if is_list(recs) {
            mut ri = 0
            while ri < recs.len {
               def r = recs.get(ri, 0)
               if is_list(r) {
                  def n = int(r.get(0, -1))
                  def pc = int(r.get(1, 0))
                  if n >= 0 && pc >= 1 && pc <= 3 { last[to_str(n) + ":" + to_str(pc)] = to_str(fi) + ":" + to_str(ri) }
               }
               ri += 1
            }
         }
         def srecs = entry.get(2, 0)
         if is_list(srecs) {
            for sr in srecs {
               if is_dict(sr) && !bool(sr.get("mat", false)) {
                  def n = int(sr.get("node", -1))
                  def field = int(sr.get("field", 4))
                  if n >= 0 && field >= 1 && field <= 3 { last[to_str(n) + ":" + to_str(field)] = "s" }
               }
            }
         }
         fi += 1
      }
      fi = 0
      while fi < plan.len {
         def entry = plan[fi]
         def recs = entry.get(0, 0)
         if is_list(recs) {
            mut filt = []
            mut ri = 0
            while ri < recs.len {
               def r = recs.get(ri, 0)
               if is_list(r) {
                  def n = int(r.get(0, -1))
                  def pc = int(r.get(1, 0))
                  if n >= 0 && pc >= 1 && pc <= 3 && to_str(last.get(to_str(n) + ":" + to_str(pc), "")) != to_str(fi) + ":" + to_str(ri) {
                     ri += 1
                     continue
                  }
               }
               filt = filt.append(r)
               ri += 1
            }
            entry[0] = filt
            plan[fi] = entry
         }
         fi += 1
      }
   }
   gltf_data["__merged_plan"] = [anims_n, fast_on, skin_ok, scene_idx, plan]
   plan
}

@jit
fn _gltf_raw_anim_clean(f64 v) f64 {
   abs(v) < 0.000000000001 ? 0.0 : v
}

@jit
fn _gltf_raw_anim_store_n(ptr dst, int off, ptr src, int s_off, int n) bool {
   if n == 4 {
      store64_f64(dst, _gltf_raw_anim_clean(load32_f32(src, s_off + 0)), off + 0)
      store64_f64(dst, _gltf_raw_anim_clean(load32_f32(src, s_off + 4)), off + 8)
      store64_f64(dst, _gltf_raw_anim_clean(load32_f32(src, s_off + 8)), off + 16)
      store64_f64(dst, _gltf_raw_anim_clean(load32_f32(src, s_off + 12)), off + 24)
      return true
   }
   store64_f64(dst, _gltf_raw_anim_clean(load32_f32(src, s_off + 0)), off + 0)
   store64_f64(dst, _gltf_raw_anim_clean(load32_f32(src, s_off + 4)), off + 8)
   store64_f64(dst, _gltf_raw_anim_clean(load32_f32(src, s_off + 8)), off + 16)
   true
}

@jit
fn _gltf_raw_anim_value(ptr rec, f64 time_sec) bool {
   ;; Lane record: in_ptr +24, out_ptr +32, count +40, in_stride +48,
   ;; out_stride +56, n_comp +64, interp +72, cursor +80, node_over +88.
   def ptr in_ptr = load64(rec, 24)
   def ptr out_ptr = load64(rec, 32)
   def int count = int(load64(rec, 40))
   def int in_stride = int(load64(rec, 48))
   def int out_stride = int(load64(rec, 56))
   def int n_comp = int(load64(rec, 64))
   def int interp = int(load64(rec, 72))
   def ptr over = load64(rec, 88)
   def int path_code = int(load64(rec, 16))
   mut int lo = 0
   mut int hi = 0
   mut f64 alpha = 0.0
   mut bool stepped = false
   if in_ptr && count > 1 {
      def f64 first_t = load32_f32(in_ptr, 0)
      if time_sec <= first_t {
         lo = 0
         hi = 0
         stepped = true
         store64(rec, 0, 80)
      } else {
         def f64 last_t = load32_f32(in_ptr, (count - 1) * in_stride)
         if time_sec >= last_t {
            lo = count - 1
            hi = lo
            stepped = true
            store64(rec, lo, 80)
         } else {
            lo = int(load64(rec, 80))
            if lo < 0 || lo >= count - 1 { lo = 0 }
            mut f64 t_lo = load32_f32(in_ptr, lo * in_stride)
            mut f64 t_hi = load32_f32(in_ptr, (lo + 1) * in_stride)
            while lo > 0 && time_sec < t_lo {
               lo -= 1
               t_lo = load32_f32(in_ptr, lo * in_stride)
               t_hi = load32_f32(in_ptr, (lo + 1) * in_stride)
            }
            while lo + 1 < count - 1 && time_sec >= t_hi {
               lo += 1
               t_lo = t_hi
               t_hi = load32_f32(in_ptr, (lo + 1) * in_stride)
            }
            store64(rec, lo, 80)
            hi = lo + 1
            def f64 span = t_hi - t_lo
            alpha = span > 0.000000001 ? (time_sec - t_lo) / span : 0.0
         }
      }
   } else {
      stepped = true
   }
   def int foff = path_code == 1 ? 8 : (path_code == 2 ? 32 : 64)
   def int flag = path_code == 1 ? 1 : (path_code == 2 ? 2 : 4)
   store64(over, load64(over, 0) | flag, 0)
   if stepped || interp == 1 || hi == lo {
      _gltf_raw_anim_store_n(over, foff, out_ptr, lo * out_stride, n_comp)
      return true
   }
   def int lo_off = lo * out_stride
   def int hi_off = hi * out_stride
   if path_code == 2 && n_comp == 4 {
      mut f64 ax = load32_f32(out_ptr, lo_off + 0)
      mut f64 ay = load32_f32(out_ptr, lo_off + 4)
      mut f64 az = load32_f32(out_ptr, lo_off + 8)
      mut f64 aw = load32_f32(out_ptr, lo_off + 12)
      mut f64 bx = load32_f32(out_ptr, hi_off + 0)
      mut f64 by = load32_f32(out_ptr, hi_off + 4)
      mut f64 bz = load32_f32(out_ptr, hi_off + 8)
      mut f64 bw = load32_f32(out_ptr, hi_off + 12)
      mut f64 dot = ax * bx + ay * by + az * bz + aw * bw
      if dot < 0.0 { bx = -bx by = -by bz = -bz bw = -bw dot = 0.0 - dot }
      if dot > 0.9995 {
         store64_f64(over, _gltf_raw_anim_clean(ax + (bx - ax) * alpha), foff + 0)
         store64_f64(over, _gltf_raw_anim_clean(ay + (by - ay) * alpha), foff + 8)
         store64_f64(over, _gltf_raw_anim_clean(az + (bz - az) * alpha), foff + 16)
         store64_f64(over, _gltf_raw_anim_clean(aw + (bw - aw) * alpha), foff + 24)
      } else if dot < -0.9995 {
         store64_f64(over, _gltf_raw_anim_clean(ax + (-bx - ax) * alpha), foff + 0)
         store64_f64(over, _gltf_raw_anim_clean(ay + (-by - ay) * alpha), foff + 8)
         store64_f64(over, _gltf_raw_anim_clean(az + (-bz - az) * alpha), foff + 16)
         store64_f64(over, _gltf_raw_anim_clean(aw + (-bw - aw) * alpha), foff + 24)
      } else {
         def f64 theta = acos(dot)
         def f64 sin_t = sin(theta)
         def f64 s0 = sin((1.0 - alpha) * theta) / sin_t
         def f64 s1 = sin(alpha * theta) / sin_t
         store64_f64(over, _gltf_raw_anim_clean(ax * s0 + bx * s1), foff + 0)
         store64_f64(over, _gltf_raw_anim_clean(ay * s0 + by * s1), foff + 8)
         store64_f64(over, _gltf_raw_anim_clean(az * s0 + bz * s1), foff + 16)
         store64_f64(over, _gltf_raw_anim_clean(aw * s0 + bw * s1), foff + 24)
      }
      return true
   }
   if n_comp == 4 {
      def f64 a0 = load32_f32(out_ptr, lo_off + 0)
      def f64 a1 = load32_f32(out_ptr, lo_off + 4)
      def f64 a2 = load32_f32(out_ptr, lo_off + 8)
      def f64 a3 = load32_f32(out_ptr, lo_off + 12)
      store64_f64(over, _gltf_raw_anim_clean(a0 + (load32_f32(out_ptr, hi_off + 0) - a0) * alpha), foff + 0)
      store64_f64(over, _gltf_raw_anim_clean(a1 + (load32_f32(out_ptr, hi_off + 4) - a1) * alpha), foff + 8)
      store64_f64(over, _gltf_raw_anim_clean(a2 + (load32_f32(out_ptr, hi_off + 8) - a2) * alpha), foff + 16)
      store64_f64(over, _gltf_raw_anim_clean(a3 + (load32_f32(out_ptr, hi_off + 12) - a3) * alpha), foff + 24)
      return true
   }
   def f64 a0 = load32_f32(out_ptr, lo_off + 0)
   def f64 a1 = load32_f32(out_ptr, lo_off + 4)
   def f64 a2 = load32_f32(out_ptr, lo_off + 8)
   store64_f64(over, _gltf_raw_anim_clean(a0 + (load32_f32(out_ptr, hi_off + 0) - a0) * alpha), foff + 0)
   store64_f64(over, _gltf_raw_anim_clean(a1 + (load32_f32(out_ptr, hi_off + 4) - a1) * alpha), foff + 8)
   store64_f64(over, _gltf_raw_anim_clean(a2 + (load32_f32(out_ptr, hi_off + 8) - a2) * alpha), foff + 16)
   true
}

@jit
fn _gltf_raw_anim_mul_into(ptr a, ptr b, ptr out) bool {
   def f64 m0 = load64_f64(a, 0)
   def f64 m1 = load64_f64(a, 8)
   def f64 m2 = load64_f64(a, 16)
   def f64 m3 = load64_f64(a, 24)
   def f64 m4 = load64_f64(a, 32)
   def f64 m5 = load64_f64(a, 40)
   def f64 m6 = load64_f64(a, 48)
   def f64 m7 = load64_f64(a, 56)
   def f64 m8 = load64_f64(a, 64)
   def f64 m9 = load64_f64(a, 72)
   def f64 m10 = load64_f64(a, 80)
   def f64 m11 = load64_f64(a, 88)
   def f64 m12 = load64_f64(a, 96)
   def f64 m13 = load64_f64(a, 104)
   def f64 m14 = load64_f64(a, 112)
   def f64 m15 = load64_f64(a, 120)
   def f64 t0 = load64_f64(b, 0)
   def f64 t1 = load64_f64(b, 8)
   def f64 t2 = load64_f64(b, 16)
   def f64 t3 = load64_f64(b, 24)
   def f64 t4 = load64_f64(b, 32)
   def f64 t5 = load64_f64(b, 40)
   def f64 t6 = load64_f64(b, 48)
   def f64 t7 = load64_f64(b, 56)
   def f64 t8 = load64_f64(b, 64)
   def f64 t9 = load64_f64(b, 72)
   def f64 t10 = load64_f64(b, 80)
   def f64 t11 = load64_f64(b, 88)
   def f64 t12 = load64_f64(b, 96)
   def f64 t13 = load64_f64(b, 104)
   def f64 t14 = load64_f64(b, 112)
   def f64 t15 = load64_f64(b, 120)
   store64_f64(out, m0 * t0 + m4 * t1 + m8 * t2 + m12 * t3, 0)
   store64_f64(out, m1 * t0 + m5 * t1 + m9 * t2 + m13 * t3, 8)
   store64_f64(out, m2 * t0 + m6 * t1 + m10 * t2 + m14 * t3, 16)
   store64_f64(out, m3 * t0 + m7 * t1 + m11 * t2 + m15 * t3, 24)
   store64_f64(out, m0 * t4 + m4 * t5 + m8 * t6 + m12 * t7, 32)
   store64_f64(out, m1 * t4 + m5 * t5 + m9 * t6 + m13 * t7, 40)
   store64_f64(out, m2 * t4 + m6 * t5 + m10 * t6 + m14 * t7, 48)
   store64_f64(out, m3 * t4 + m7 * t5 + m11 * t6 + m15 * t7, 56)
   store64_f64(out, m0 * t8 + m4 * t9 + m8 * t10 + m12 * t11, 64)
   store64_f64(out, m1 * t8 + m5 * t9 + m9 * t10 + m13 * t11, 72)
   store64_f64(out, m2 * t8 + m6 * t9 + m10 * t10 + m14 * t11, 80)
   store64_f64(out, m3 * t8 + m7 * t9 + m11 * t10 + m15 * t11, 88)
   store64_f64(out, m0 * t12 + m4 * t13 + m8 * t14 + m12 * t15, 96)
   store64_f64(out, m1 * t12 + m5 * t13 + m9 * t14 + m13 * t15, 104)
   store64_f64(out, m2 * t12 + m6 * t13 + m10 * t14 + m14 * t15, 112)
   store64_f64(out, m3 * t12 + m7 * t13 + m11 * t14 + m15 * t15, 120)
   true
}

@jit
fn _gltf_raw_anim_trs_into(ptr parent_m, ptr t, ptr r_raw, ptr s, ptr out) bool {
   def f64 tx = load64_f64(t, 0)
   def f64 ty = load64_f64(t, 8)
   def f64 tz = load64_f64(t, 16)
   def f64 sx = load64_f64(s, 0)
   def f64 sy = load64_f64(s, 8)
   def f64 sz = load64_f64(s, 16)
   mut f64 qx = load64_f64(r_raw, 0)
   mut f64 qy = load64_f64(r_raw, 8)
   mut f64 qz = load64_f64(r_raw, 16)
   mut f64 qw = load64_f64(r_raw, 24)
   def f64 qlen2 = qx * qx + qy * qy + qz * qz + qw * qw
   if qlen2 <= 0.000001 {
      qx = 0.0 qy = 0.0 qz = 0.0 qw = 1.0
   } else {
      def f64 qinv = 1.0 / sqrt(qlen2)
      qx *= qinv qy *= qinv qz *= qinv qw *= qinv
   }
   def f64 xx = qx * qx
   def f64 yy = qy * qy
   def f64 zz = qz * qz
   def f64 xy = qx * qy
   def f64 xz = qx * qz
   def f64 yz = qy * qz
   def f64 wx = qw * qx
   def f64 wy = qw * qy
   def f64 wz = qw * qz
   def f64 l0 = (1.0 - 2.0 * (yy + zz)) * sx
   def f64 l1 = (2.0 * (xy + wz)) * sx
   def f64 l2 = (2.0 * (xz - wy)) * sx
   def f64 l4 = (2.0 * (xy - wz)) * sy
   def f64 l5 = (1.0 - 2.0 * (xx + zz)) * sy
   def f64 l6 = (2.0 * (yz + wx)) * sy
   def f64 l8 = (2.0 * (xz + wy)) * sz
   def f64 l9 = (2.0 * (yz - wx)) * sz
   def f64 l10 = (1.0 - 2.0 * (xx + yy)) * sz
   def f64 p0 = load64_f64(parent_m, 0)
   def f64 p1 = load64_f64(parent_m, 8)
   def f64 p2 = load64_f64(parent_m, 16)
   def f64 p3 = load64_f64(parent_m, 24)
   def f64 p4 = load64_f64(parent_m, 32)
   def f64 p5 = load64_f64(parent_m, 40)
   def f64 p6 = load64_f64(parent_m, 48)
   def f64 p7 = load64_f64(parent_m, 56)
   def f64 p8 = load64_f64(parent_m, 64)
   def f64 p9 = load64_f64(parent_m, 72)
   def f64 p10 = load64_f64(parent_m, 80)
   def f64 p11 = load64_f64(parent_m, 88)
   def f64 p12 = load64_f64(parent_m, 96)
   def f64 p13 = load64_f64(parent_m, 104)
   def f64 p14 = load64_f64(parent_m, 112)
   def f64 p15 = load64_f64(parent_m, 120)
   store64_f64(out, p0 * l0 + p4 * l1 + p8 * l2, 0)
   store64_f64(out, p1 * l0 + p5 * l1 + p9 * l2, 8)
   store64_f64(out, p2 * l0 + p6 * l1 + p10 * l2, 16)
   store64_f64(out, p3 * l0 + p7 * l1 + p11 * l2, 24)
   store64_f64(out, p0 * l4 + p4 * l5 + p8 * l6, 32)
   store64_f64(out, p1 * l4 + p5 * l5 + p9 * l6, 40)
   store64_f64(out, p2 * l4 + p6 * l5 + p10 * l6, 48)
   store64_f64(out, p3 * l4 + p7 * l5 + p11 * l6, 56)
   store64_f64(out, p0 * l8 + p4 * l9 + p8 * l10, 64)
   store64_f64(out, p1 * l8 + p5 * l9 + p9 * l10, 72)
   store64_f64(out, p2 * l8 + p6 * l9 + p10 * l10, 80)
   store64_f64(out, p3 * l8 + p7 * l9 + p11 * l10, 88)
   store64_f64(out, p0 * tx + p4 * ty + p8 * tz + p12, 96)
   store64_f64(out, p1 * tx + p5 * ty + p9 * tz + p13, 104)
   store64_f64(out, p2 * tx + p6 * ty + p10 * tz + p14, 112)
   store64_f64(out, p3 * tx + p7 * ty + p11 * tz + p15, 120)
   true
}

@jit
fn _gltf_raw_over_from_list(ptr node_over, any dest, int field, any val) bool {
   if !node_over || !is_list(val) || field < 1 || field > 3 { return false }
   def int node_idx = int(dest.get("node", -1))
   if node_idx < 0 { return false }
   def ptr over = node_over + node_idx * 128
   def int off = field == 1 ? 8 : (field == 2 ? 32 : 64)
   def int flag = field == 1 ? 1 : (field == 2 ? 2 : 4)
   store64_f64(over, float(val.get(0, 0.0)), off + 0)
   store64_f64(over, float(val.get(1, 0.0)), off + 8)
   store64_f64(over, float(val.get(2, 0.0)), off + 16)
   if field == 2 { store64_f64(over, float(val.get(3, 1.0)), off + 24) }
   store64(over, load64(over, 0) | flag, 0)
   true
}

fn _gltf_raw_anim_state_build(any gltf_data, any plan, list fast_lanes, list slow_lanes, list merged_nodes) ptr {
   if fast_lanes.len <= 0 { return 0 }
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def nodes = g.get("nodes", 0)
   if !is_list(nodes) { return 0 }
   def nodes_n = nodes.len
   def base_local_mats = shr._gltf_node_local_mats(g)
   if !is_list(base_local_mats) || base_local_mats.len != nodes_n { return 0 }
   def scenes = g.get("scenes")
   def scene_idx = shr._gltf_active_scene_idx(g, gltf_data)
   if !is_list(scenes) || scene_idx < 0 || scene_idx >= scenes.len { return 0 }
   def roots = scenes.get(scene_idx).get("nodes")
   if !is_list(roots) { return 0 }
   def static_world = _gltf_anim_static_world(gltf_data, nodes, base_local_mats, roots)
   if !is_list(static_world) || static_world.len != nodes_n { return 0 }
   def int bytes = nodes_n * 128
   def ptr ctx = malloc(256)
   if !ctx { return 0 }
   memset(ctx, 0, 256)
   def ptr lane_recs = malloc(fast_lanes.len * 128)
   def ptr node_over = malloc(bytes)
   def ptr rest_trs = malloc(bytes)
   def ptr rest_local = malloc(bytes)
   def ptr rest_world = malloc(bytes)
   def ptr world_mats = malloc(bytes)
   def ptr identity = malloc(128)
   def ptr ov_nodes = malloc(max(1, merged_nodes.len) * 8)
   def ptr clip_times = malloc(max(1, plan.len) * 8)
   if !lane_recs || !node_over || !rest_trs || !rest_local || !rest_world || !world_mats || !identity || !ov_nodes || !clip_times {
      if lane_recs { free(lane_recs) }
      if node_over { free(node_over) }
      if rest_trs { free(rest_trs) }
      if rest_local { free(rest_local) }
      if rest_world { free(rest_world) }
      if world_mats { free(world_mats) }
      if identity { free(identity) }
      if ov_nodes { free(ov_nodes) }
      if clip_times { free(clip_times) }
      free(ctx)
      return 0
   }
   memset(node_over, 0, bytes)
   memset(rest_local, 0, bytes)
   memset(rest_world, 0, bytes)
   memset(identity, 0, 128)
   store64_f64(identity, 1.0, 0)
   store64_f64(identity, 1.0, 40)
   store64_f64(identity, 1.0, 80)
   store64_f64(identity, 1.0, 120)
   def ptr one3 = malloc(24)
   def ptr oneq = malloc(32)
   if one3 && oneq {
      store64_f64(one3, 1.0, 0) store64_f64(one3, 1.0, 8) store64_f64(one3, 1.0, 16)
      store64_f64(oneq, 0.0, 0) store64_f64(oneq, 0.0, 8) store64_f64(oneq, 0.0, 16) store64_f64(oneq, 1.0, 24)
   }
   mut i = 0
   while i < nodes_n {
      def node = nodes.get(i, 0)
      def tr_dst = rest_trs + i * 128
      def loc_dst = rest_local + i * 128
      def wrl_dst = rest_world + i * 128
      ;; rest translation/rotation/scale defaults
      store64_f64(tr_dst, 0.0, 8)
      store64_f64(tr_dst, 0.0, 16)
      store64_f64(tr_dst, 0.0, 24)
      store64_f64(tr_dst, 0.0, 32)
      store64_f64(tr_dst, 0.0, 40)
      store64_f64(tr_dst, 0.0, 48)
      store64_f64(tr_dst, 1.0, 56)
      store64_f64(tr_dst, 1.0, 64)
      store64_f64(tr_dst, 1.0, 72)
      store64_f64(tr_dst, 1.0, 80)
      if is_dict(node) {
         def t = node.get("translation", 0)
         if is_list(t) && t.len >= 3 {
            store64_f64(tr_dst, float(t.get(0, 0.0)), 8)
            store64_f64(tr_dst, float(t.get(1, 0.0)), 16)
            store64_f64(tr_dst, float(t.get(2, 0.0)), 24)
         }
         def r = node.get("rotation", 0)
         if is_list(r) && r.len >= 4 {
            store64_f64(tr_dst, float(r.get(0, 0.0)), 32)
            store64_f64(tr_dst, float(r.get(1, 0.0)), 40)
            store64_f64(tr_dst, float(r.get(2, 0.0)), 48)
            store64_f64(tr_dst, float(r.get(3, 1.0)), 56)
         }
         def sc = node.get("scale", 0)
         if is_list(sc) && sc.len >= 3 {
            store64_f64(tr_dst, float(sc.get(0, 1.0)), 64)
            store64_f64(tr_dst, float(sc.get(1, 1.0)), 72)
            store64_f64(tr_dst, float(sc.get(2, 1.0)), 80)
         }
      }
      def lm = base_local_mats.get(i, 0)
      if is_list(lm) && lm.len >= 16 {
         mut k = 0
         while k < 16 {
            store64_f64(loc_dst, float(lm.get(k, 0.0)), k * 8)
            k += 1
         }
      } else {
         memcpy(loc_dst, identity, 128)
      }
      def wm = static_world.get(i, 0)
      if is_list(wm) && wm.len >= 16 {
         mut k = 0
         while k < 16 {
            store64_f64(wrl_dst, float(wm.get(k, 0.0)), k * 8)
            k += 1
         }
      } else {
         memcpy(wrl_dst, identity, 128)
      }
      i += 1
   }
   if one3 { free(one3) }
   if oneq { free(oneq) }
   memcpy(world_mats, rest_world, bytes)
   ;; Node override list for clearing transform flags and light dirty checks.
   ;; Filter to nodes carrying T/R/S overrides so morph-only and visibility-only
   ;; nodes do not trigger unnecessary clears or mark static lights dirty.
   def ov_total = merged_nodes.len
   mut ov_n = 0
   mut oi = 0
   while oi < ov_total {
      def node_rec = merged_nodes.get(oi, 0)
      if is_dict(node_rec) && (node_rec.contains("T") || node_rec.contains("R") || node_rec.contains("S")) {
         def ni = int(node_rec.get("node", -1))
         if ni >= 0 {
            store64(ov_nodes, ni, ov_n * 8)
            ov_n += 1
         }
      }
      oi += 1
   }
   ;; Clip durations into raw f64 array.
   mut ci = 0
   while ci < plan.len {
      store64_f64(clip_times, float(plan.get(ci, 0).get(1, 0.0)), ci * 8)
      ci += 1
   }
   ;; Lane records.
   mut fi = 0
   while fi < fast_lanes.len {
      def lane = fast_lanes.get(fi, 0)
      def rec = lane.get(1, 0)
      def node_rec = lane.get(2, 0)
      def int node_idx = int(node_rec.get("node", -1))
      if node_idx < 0 || node_idx >= nodes_n { fi += 1 continue }
      def int off = fi * 128
      def ptr lr = lane_recs + off
      store64(lr, int(lane.get(0, 0)), 0)
      store64(lr, node_idx, 8)
      store64(lr, int(lane.get(3, 0)), 16)
      store64(lr, int(rec.get(2, 0)), 24)
      store64(lr, int(rec.get(3, 0)), 32)
      store64(lr, int(rec.get(4, 0)), 40)
      store64(lr, int(rec.get(5, 4)), 48)
      store64(lr, int(rec.get(6, 0)), 56)
      store64(lr, int(rec.get(7, 0)), 64)
      store64(lr, int(rec.get(9, 0)), 72)
      store64(lr, 0, 80)
      store64(lr, int(node_over + node_idx * 128), 88)
      fi += 1
   }
   store64(ctx, int(lane_recs), 0)
   store64(ctx, fast_lanes.len, 8)
   store64(ctx, int(node_over), 16)
   store64(ctx, int(ov_nodes), 24)
   store64(ctx, ov_n, 32)
   store64(ctx, int(rest_trs), 40)
   store64(ctx, int(rest_local), 48)
   store64(ctx, int(rest_world), 56)
   store64(ctx, int(world_mats), 64)
   store64(ctx, nodes_n, 72)
   store64(ctx, plan.len, 80)
   store64(ctx, int(clip_times), 88)
   store64(ctx, 0, 96)
   store64(ctx, 0, 104)
   store64(ctx, 0, 112)
   store64(ctx, int(identity), 120)
   ;; Collect node indices carrying punctual lights for the static-light fast path.
   mut light_ids = []
   mut li_scan = 0
   while li_scan < nodes_n {
      def scan_node = nodes.get(li_scan, 0)
      if is_dict(scan_node) {
         def sext = scan_node.get("extensions", 0)
         def skhr = is_dict(sext) ? sext.get("KHR_lights_punctual", 0) : 0
         if is_dict(skhr) && int(skhr.get("light", -1)) >= 0 { light_ids = light_ids.append(li_scan) }
      }
      li_scan += 1
   }
   mut ptr light_ptr = 0
   if light_ids.len > 0 {
      light_ptr = malloc(light_ids.len * 8)
      if light_ptr {
         mut ll = 0
         while ll < light_ids.len {
            store64(light_ptr, int(light_ids.get(ll, -1)), ll * 8)
            ll += 1
         }
      } else { light_ids = [] }
   }
   store64(ctx, int(light_ptr), 128)
   store64(ctx, light_ids.len, 136)
   store64(ctx, 0, 144)
   store64(ctx, 0, 152)
   ctx
}

@jit
fn _gltf_raw_anim_rebuild_ctx(ptr ctx, any order) bool {
   if !ctx || !order { return false }
   def ptr world_mats = load64(ctx, 64)
   def ptr rest_trs = load64(ctx, 40)
   def ptr rest_local = load64(ctx, 48)
   def ptr node_over = load64(ctx, 16)
   def ptr identity = load64(ctx, 120)
   def int nodes_n = int(load64(ctx, 72))
   def int order_ptr_id = int(__ffi_untag_ptr(order))
   mut ptr pairs = load64(ctx, 104)
   mut int pair_count = int(load64(ctx, 112))
   if int(load64(ctx, 96)) != order_ptr_id || !pairs {
      if pairs { free(pairs) }
      pair_count = is_list(order) ? order.len : 0
      pairs = malloc(max(1, pair_count) * 16)
      if !pairs { return false }
      mut i = 0
      while i < pair_count {
         def pair = order.get(i, 0)
         store64(pairs, int(pair.get(0, -1)), i * 16)
         store64(pairs, int(pair.get(1, -1)), i * 16 + 8)
         i += 1
      }
      store64(ctx, order_ptr_id, 96)
      store64(ctx, int(pairs), 104)
      store64(ctx, pair_count, 112)
      def ptr light_ptr = load64(ctx, 128)
      def int light_n = int(load64(ctx, 136))
      mut int dirty = 0
      if light_n > 0 && nodes_n > 0 {
         def ptr ov_nodes = load64(ctx, 24)
         def int ov_n = int(load64(ctx, 32))
         def ptr anim_mark = malloc(nodes_n)
         if anim_mark {
            memset(anim_mark, 0, nodes_n)
            mut oi = 0
            while oi < ov_n {
               def int oni = int(load64(ov_nodes, oi * 8))
               if oni >= 0 && oni < nodes_n { store8(anim_mark, 1, oni) }
               oi += 1
            }
            mut pi2 = 0
            while pi2 < pair_count {
               def int ni2 = int(load64(pairs, pi2 * 16))
               def int par2 = int(load64(pairs, pi2 * 16 + 8))
               if ni2 >= 0 && ni2 < nodes_n && par2 >= 0 && par2 < nodes_n && load8(anim_mark, par2) != 0 {
                  store8(anim_mark, 1, ni2)
               }
               pi2 += 1
            }
            mut li = 0
            while li < light_n {
               def int ln = int(load64(light_ptr, li * 8))
               if ln >= 0 && ln < nodes_n && load8(anim_mark, ln) != 0 { dirty = 1 break }
               li += 1
            }
            free(anim_mark)
         } else {
            mut li = 0
            while li < light_n {
               def int ln = int(load64(light_ptr, li * 8))
               mut pi2 = 0
               while pi2 < pair_count {
                  if int(load64(pairs, pi2 * 16)) == ln { dirty = 1 }
                  pi2 += 1
               }
               li += 1
            }
         }
      }
      store64(ctx, dirty, 144)
   }
   def ptr one3 = malloc(24)
   def ptr oneq = malloc(32)
   if !one3 || !oneq {
      if one3 { free(one3) }
      if oneq { free(oneq) }
      return false
   }
   store64_f64(one3, 1.0, 0) store64_f64(one3, 1.0, 8) store64_f64(one3, 1.0, 16)
   store64_f64(oneq, 0.0, 0) store64_f64(oneq, 0.0, 8) store64_f64(oneq, 0.0, 16) store64_f64(oneq, 1.0, 24)
   mut pi = 0
   while pi < pair_count {
      def int node_idx = int(load64(pairs, pi * 16))
      def int parent_idx = int(load64(pairs, pi * 16 + 8))
      if node_idx < 0 || node_idx >= nodes_n { pi += 1 continue }
      def ptr parent_m = parent_idx >= 0 && parent_idx < nodes_n ? world_mats + parent_idx * 128 : identity
      def ptr out_m = world_mats + node_idx * 128
      def ptr over = node_over + node_idx * 128
      def int flags = int(load64(over, 0))
      if flags != 0 {
         def ptr tr = rest_trs + node_idx * 128
         def ptr tp = (flags & 1) != 0 ? over + 8 : tr + 8
         def ptr rp = (flags & 2) != 0 ? over + 32 : tr + 32
         def ptr sp = (flags & 4) != 0 ? over + 64 : tr + 64
         _gltf_raw_anim_trs_into(parent_m, tp, rp, sp, out_m)
      } else {
         def ptr lm = rest_local + node_idx * 128
         _gltf_raw_anim_mul_into(parent_m, lm, out_m)
      }
      pi += 1
   }
   free(one3)
   free(oneq)
   true
}

fn _gltf_merged_state_build(any gltf_data, list plan, list anims) any {
   "Prebuilds the reusable override records and channel lanes for the active plan."
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) || !is_list(anims) { return 0 }
   def nodes = g.get("nodes", 0)
   def nodes_n = is_list(nodes) ? nodes.len : 0
   mut overrides = dict(max(64, plan.len * 4 + 32))
   mut merged_nodes = []
   mut merged_pos = dict(max(64, nodes_n))
   mut fast_node_overrides = list(nodes_n)
   if nodes_n > 0 { __list_set_len(fast_node_overrides, nodes_n) }
   mut fni = 0
   while fni < nodes_n { fast_node_overrides[fni] = 0 fni += 1 }
   mut list fast_lanes = []
   mut list slow_lanes = []
   mut list ptr_recs = []
   mut bool merged_has_vis = false
   mut list clip_durs = list(plan.len)
   if plan.len > 0 { __list_set_len(clip_durs, plan.len) }
   mut fi = 0
   while fi < plan.len {
      def entry = plan.get(fi, 0)
      clip_durs[fi] = float(entry.get(1, 0.0))
      def recs = entry.get(0, 0)
      if is_list(recs) {
         for rec in recs {
            def node_idx = int(rec.get(0, -1))
            if node_idx < 0 { continue }
            def path_code = int(rec.get(1, 0))
            def int pos = int(merged_pos.get(node_idx, -1))
            mut node_rec = pos >= 0 ? merged_nodes.get(pos, 0) : 0
            if !is_dict(node_rec) {
               def node_key = to_str(node_idx)
               node_rec = {"node": node_idx, "node_key": node_key}
               merged_pos[node_idx] = merged_nodes.len
               merged_nodes = merged_nodes.append(node_rec)
               overrides[node_idx] = node_rec
               overrides[node_key] = node_rec
               if node_idx >= 0 && node_idx < nodes_n { fast_node_overrides[node_idx] = node_rec }
            }
            mut out_key = "T"
            if path_code == 2 { out_key = "R" } elif path_code == 3 { out_key = "S" }
            mut val_out = node_rec.get(out_key, 0)
            if !is_list(val_out) {
               def int ncomp = int(rec.get(7, 3))
               def int nlen = (out_key == "R" || ncomp == 4) ? 4 : 3
               val_out = list(nlen)
               __list_set_len(val_out, nlen)
               mut zi = 0
               while zi < nlen { val_out[zi] = 0.0 zi += 1 }
               node_rec[out_key] = val_out
            }
            fast_lanes = fast_lanes.append([fi, rec, node_rec, path_code, val_out])
         }
         fi += 1
         continue
      }
      def slow_records = entry.get(2, 0)
      if is_list(slow_records) {
         for sr in slow_records {
            if !is_dict(sr) { continue }
            def int field = int(sr.get("field", 4))
            def n_comp = int(sr.get("n_comp", 1))
            def rot = bool(sr.get("rot", false))
            def packed = bool(sr.get("packed", false))
            def interp = to_str(sr.get("interp", "LINEAR"))
            if bool(sr.get("mat", false)) {
               def mut_slot = list(max(1, n_comp))
               if n_comp > 0 { __list_set_len(mut_slot, n_comp) }
               def pr = {"material": int(sr.get("mat_i", -1)), "__mat_i": int(sr.get("mat_i", -1)), "kind": to_str(sr.get("kind", "")), "__kc": -1, "slot": to_str(sr.get("slot", "")), "value": mut_slot}
               ptr_recs = ptr_recs.append(pr)
               slow_lanes = slow_lanes.append([fi, sr, pr, 0, mut_slot, sr.get("in", 0), sr.get("out", 0), n_comp, rot, packed, interp])
               continue
            }
            def node_idx = int(sr.get("node", -1))
            if node_idx < 0 { continue }
            def int pos = int(merged_pos.get(node_idx, -1))
            mut node_rec = pos >= 0 ? merged_nodes.get(pos, 0) : 0
            if !is_dict(node_rec) {
               def node_key = to_str(node_idx)
               node_rec = {"node": node_idx, "node_key": node_key}
               merged_pos[node_idx] = merged_nodes.len
               merged_nodes = merged_nodes.append(node_rec)
               overrides[node_idx] = node_rec
               overrides[node_key] = node_rec
               if node_idx >= 0 && node_idx < nodes_n { fast_node_overrides[node_idx] = node_rec }
            }
            if field == 5 { merged_has_vis = true }
            def n_slot = field == 5 ? 1 : max(1, n_comp)
            def val_slot = list(n_slot)
            __list_set_len(val_slot, n_slot)
            mut vi = 0
            while vi < n_slot { val_slot[vi] = 0.0 vi += 1 }
            if field == 1 { node_rec["T"] = val_slot }
            elif field == 2 { node_rec["R"] = val_slot }
            elif field == 3 { node_rec["S"] = val_slot }
            elif field == 4 { node_rec["W"] = val_slot }
            elif field == 5 { node_rec["VIS"] = false }
            slow_lanes = slow_lanes.append([fi, sr, node_rec, field, val_slot, sr.get("in", 0), sr.get("out", 0), n_comp, rot, packed, interp])
         }
         fi += 1
         continue
      }
      return 0
   }
   if merged_nodes.len > 0 { overrides["__nodes"] = merged_nodes }
   if ptr_recs.len > 0 { overrides["__pointers"] = ptr_recs }
   mut list override_sig = list(merged_nodes.len)
   if merged_nodes.len > 0 { __list_set_len(override_sig, merged_nodes.len) }
   mut osi = 0
   while osi < merged_nodes.len {
      override_sig[osi] = int(merged_nodes[osi].get("node", -1))
      osi += 1
   }
   overrides["__override_sig"] = override_sig
   mut list vis_sig = []
   if merged_has_vis {
      osi = 0
      while osi < slow_lanes.len {
         def ln = slow_lanes[osi]
         if int(ln.get(3, 0)) == 5 {
            def n = int(ln.get(2, 0).get("node", -1))
            if n >= 0 { vis_sig = vis_sig.append(n) }
         }
         osi += 1
      }
   }
   overrides["__vis_sig"] = vis_sig
   if ptr_recs.len > 0 {
      mut ptr_mats = list(ptr_recs.len)
      __list_set_len(ptr_mats, ptr_recs.len)
      mut pmi = 0
      while pmi < ptr_recs.len {
         def pm = ptr_recs[pmi].get("material", -2)
         ptr_mats[pmi] = is_int(pm) ? int(pm) : (is_str(pm) ? str.parse_int(to_str(pm), 10) : -2)
         pmi += 1
      }
      overrides["__ptr_materials"] = ptr_mats
   }
   overrides["__fast_node_overrides"] = fast_node_overrides
   overrides["__fast_numeric"] = true
   overrides["__has_vis"] = merged_has_vis
   mut clip_times = list(plan.len)
   if plan.len > 0 { __list_set_len(clip_times, plan.len) }
   mut cti = 0
   while cti < plan.len { clip_times[cti] = 0.0 cti += 1 }
   mut ptr raw_ctx = _gltf_raw_anim_state_build(gltf_data, plan, fast_lanes, slow_lanes, merged_nodes)
   mut raw_mats = 0
   if raw_ctx {
      overrides["__raw_anim"] = raw_ctx
      def ptr wptr = load64(raw_ctx, 64)
      raw_mats = {"__raw_anim": raw_ctx, "__raw_world": wptr}
      overrides["__raw_mats"] = raw_mats
   }
   {"overrides": overrides, "fast_lanes": fast_lanes, "slow_lanes": slow_lanes,
      "clip_durs": clip_durs, "clip_times": clip_times, "empty_sampler": dict(0),
      "raw_anim": raw_ctx, "raw_mats": raw_mats}
}

fn gltf_sample_animation_merged(any gltf_data, f64 time_sec, bool raw_mode=false) any {
   "Samples the active animation clips at time_sec into reusable merged overrides."
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def anims = g.get("animations", 0)
   if !is_list(anims) || anims.len == 0 { return 0 }
   def anims_n = anims.len
   def mp_on = _anim_perf_on()
   def mp_t0 = mp_on ? ticks() : 0
   def plan = _gltf_merged_plan(gltf_data, anims_n)
   mut state = gltf_data.get("__merged_state", 0)
   if !is_dict(state) || __ffi_untag_ptr(state.get("plan", 0)) != __ffi_untag_ptr(plan) {
      def built = _gltf_merged_state_build(gltf_data, plan, anims)
      if !is_dict(built) { state = 0 } else {
         state = {"plan": plan, "data": built}
         gltf_data["__merged_state"] = state
      }
   }
   if !is_dict(state) {
      return _gltf_sample_animation_merged_legacy(gltf_data, anims_n, time_sec, plan, mp_on, mp_t0)
   }
   def data = ld._gltf_primary_data_ptr(gltf_data)
   if mp_on { _mp_plan_ns += ticks() - mp_t0 _mp_calls += 1 }
   def st = state.get("data", 0)
   def overrides = st.get("overrides", 0)
   def clip_durs = st.get("clip_durs", [])
   def clip_times = st.get("clip_times", [])
   mut ptr raw_ctx = 0
   if raw_mode { raw_ctx = __ffi_untag_ptr(st.get("raw_anim", 0)) }
   mut ptr raw_clip_times = 0
   if raw_ctx { raw_clip_times = load64(raw_ctx, 88) }
   mut ci = 0
   while ci < anims_n {
      def f64 ct = _gltf_anim_wrap_time_value(time_sec, float(clip_durs.get(ci, 0.0)))
      clip_times[ci] = ct
      if raw_clip_times { store64_f64(raw_clip_times, ct, ci * 8) }
      ci += 1
   }
   def ft0 = mp_on ? ticks() : 0
   def fast_lanes = st.get("fast_lanes", [])
   if raw_ctx {
      def ptr lane_recs = load64(raw_ctx, 0)
      def int lane_n = int(load64(raw_ctx, 8))
      def ptr node_over = load64(raw_ctx, 16)
      def ptr ov_nodes = load64(raw_ctx, 24)
      def int ov_n = int(load64(raw_ctx, 32))
      def ptr clip_times_raw = load64(raw_ctx, 88)
      mut oi = 0
      while oi < ov_n {
         def int ni = int(load64(ov_nodes, oi * 8))
         if ni >= 0 { store64(node_over, 0, ni * 128) }
         oi += 1
      }
      mut ri = 0
      while ri < lane_n {
         def ptr lr = lane_recs + ri * 128
         def int clip_i = int(load64(lr, 0))
         def f64 t = load64_f64(clip_times_raw, clip_i * 8)
         _gltf_raw_anim_value(lr, t)
         ri += 1
      }
      if mp_on { _mp_fast_ns += ticks() - ft0 _mp_fast_clips += anims_n _mp_fast_recs += lane_n }
   } else {
      mut fi = 0
      while fi < fast_lanes.len {
         def lane = fast_lanes.get(fi, 0)
         def rec = lane.get(1, 0)
         def node_rec = lane.get(2, 0)
         def path_code = int(lane.get(3, 0))
         def out_val = lane.get(4, 0)
         if is_list(out_val) {
            _gltf_anim_fast_value_into(rec, float(clip_times[int(lane.get(0, 0))]), out_val)
         } else {
            def val = _gltf_anim_fast_value(rec, float(clip_times[int(lane.get(0, 0))]))
            if path_code == 1 { node_rec["T"] = val }
            elif path_code == 2 { node_rec["R"] = val }
            elif path_code == 3 { node_rec["S"] = val }
         }
         fi += 1
      }
      if mp_on { _mp_fast_ns += ticks() - ft0 _mp_fast_clips += anims_n _mp_fast_recs += fast_lanes.len }
   }
   def st0 = mp_on ? ticks() : 0
   def slow_lanes = st.get("slow_lanes", [])
   def empty_sampler = st.get("empty_sampler", dict(0))
   mut si = 0
   while si < slow_lanes.len {
      def lane = slow_lanes.get(si, 0)
      def dest = lane.get(2, 0)
      def int field = int(lane.get(3, 0))
      def val = lane.get(4, 0)
      def in_res = lane.get(5, 0)
      def out_res = lane.get(6, 0)
      def int n_comp = int(lane.get(7, 1))
      def bool rot = bool(lane.get(8, false))
      def bool packed = bool(lane.get(9, false))
      def str interp = lane.get(10, "LINEAR")
      if is_list(val) {
         _gltf_sample_channel_into(data, in_res, out_res, float(clip_times[int(lane.get(0, 0))]), n_comp, rot, packed, interp, val)
         ;; _gltf_merged_state_build already bound dest["T"/"R"/"S"/"W"/"value"]
         ;; to val, so only visibility (field 5) needs a per-frame dict update.
         if field == 5 { dest["VIS"] = float(val.get(0, 1.0)) >= 0.5 }
         elif raw_ctx && field >= 1 && field <= 3 { _gltf_raw_over_from_list(load64(raw_ctx, 16), dest, field, val) }
      } else {
         def old_val = _gltf_sample_channel(data, empty_sampler, in_res, out_res, float(clip_times[int(lane.get(0, 0))]), n_comp, rot, packed, interp)
         if field == 0 { dest["value"] = old_val }
         elif field == 5 { dest["VIS"] = float(old_val.get(0, 1.0)) >= 0.5 }
         elif field == 1 { dest["T"] = old_val }
         elif field == 2 { dest["R"] = old_val }
         elif field == 3 { dest["S"] = old_val }
         else { dest["W"] = old_val }
         if raw_ctx && field >= 1 && field <= 3 { _gltf_raw_over_from_list(load64(raw_ctx, 16), dest, field, old_val) }
      }
      si += 1
   }
   if mp_on {
      _mp_slow_ns += ticks() - st0
      _mp_slow_clips += slow_lanes.len
      if _mp_calls >= 24 && false {
         print("[mprof] state calls=" + to_str(_mp_calls))
      }
      if _mp_calls >= 24 {
         print("[mprof] calls=" + to_str(_mp_calls) +
            " plan_us=" + to_str(float(_mp_plan_ns) / 1000.0 / float(_mp_calls)) +
            " fast_us=" + to_str(float(_mp_fast_ns) / 1000.0 / float(_mp_calls)) +
            " slow_us=" + to_str(float(_mp_slow_ns) / 1000.0 / float(_mp_calls)) +
            " fclips=" + to_str(_mp_fast_clips) + " sclips=" + to_str(_mp_slow_clips) +
            " frecs=" + to_str(_mp_fast_recs) + " misses=" + to_str(_mp_plan_misses))
         _mp_calls, _mp_plan_ns, _mp_fast_ns, _mp_slow_ns, _mp_fast_clips, _mp_slow_clips, _mp_fast_recs, _mp_plan_misses = 0, 0, 0, 0, 0, 0, 0, 0
         _mp_slow_by_clip = dict(16)
      }
   }
   overrides
}

fn _gltf_sample_animation_merged_legacy(any gltf_data, int anims_n, f64 time_sec, list plan, bool mp_on, int mp_t0) any {
   "Legacy merge path used only when a clip has no prebuilt fast/slow records."
   def data = ld._gltf_primary_data_ptr(gltf_data)
   if mp_on { _mp_plan_ns += ticks() - mp_t0 _mp_calls += 1 }
   mut merged = dict(64)
   mut list merged_nodes = []
   ;; node index -> position in merged_nodes; replaces a scan of the list
   ;; for every channel record.
   mut merged_pos = dict(64)
   mut list merged_ptrs = []
   mut bool have_ptrs = false
   mut ai = 0
   while ai < anims_n {
      def entry = plan[ai]
      def recs = entry[0]
      def slow_records = entry.get(2, 0)
      def f64 clip_t = _gltf_anim_wrap_time_value(time_sec, float(entry[1]))
      if is_list(recs) {
         def mp_ft0 = mp_on ? ticks() : 0
         for rec in recs {
            def node_idx = int(rec.get(0, -1))
            if node_idx < 0 { continue }
            def path_code = int(rec.get(1, 0))
            def val = _gltf_anim_fast_value(rec, clip_t)
            def int pos = int(merged_pos.get(node_idx, -1))
            mut merged_rec = pos >= 0 ? merged_nodes[pos] : 0
            if !is_dict(merged_rec) {
               def node_key = to_str(node_idx)
               merged_rec = {"node": node_idx, "node_key": node_key}
               merged_pos[node_idx] = merged_nodes.len
               merged_nodes = merged_nodes.append(merged_rec)
               merged[node_idx] = merged_rec
               merged[node_key] = merged_rec
            }
            if path_code == 1 { merged_rec["T"] = val }
            elif path_code == 2 { merged_rec["R"] = val }
            elif path_code == 3 { merged_rec["S"] = val }
         }
         if mp_on { _mp_fast_ns += ticks() - mp_ft0 _mp_fast_clips += 1 _mp_fast_recs += recs.len }
         ai += 1
         continue
      }
      if is_list(slow_records) {
         def mp_st0 = mp_on ? ticks() : 0
         for sr in slow_records {
            if !is_dict(sr) { continue }
            def val = _gltf_sample_channel(data, dict(0), sr.get("in", 0), sr.get("out", 0), clip_t, int(sr.get("n_comp", 1)), bool(sr.get("rot", false)), bool(sr.get("packed", false)), to_str(sr.get("interp", "LINEAR")))
            if bool(sr.get("mat", false)) {
               merged_ptrs = merged_ptrs.append({"material": int(sr.get("mat_i", -1)), "kind": to_str(sr.get("kind", "")), "slot": to_str(sr.get("slot", "")), "value": val})
               have_ptrs = true
               continue
            }
            def node_idx = int(sr.get("node", -1))
            if node_idx < 0 { continue }
            def int pos = int(merged_pos.get(node_idx, -1))
            mut merged_rec = pos >= 0 ? merged_nodes[pos] : 0
            if !is_dict(merged_rec) {
               def node_key = to_str(node_idx)
               merged_rec = {"node": node_idx, "node_key": node_key}
               merged_pos[node_idx] = merged_nodes.len
               merged_nodes = merged_nodes.append(merged_rec)
               merged[node_idx] = merged_rec
               merged[node_key] = merged_rec
            }
            def int field = int(sr.get("field", 4))
            if field == 5 { merged_rec["VIS"] = float(val.get(0, 1.0)) >= 0.5 }
            elif field == 1 { merged_rec["T"] = val }
            elif field == 2 { merged_rec["R"] = val }
            elif field == 3 { merged_rec["S"] = val }
            else { merged_rec["W"] = val }
         }
         if mp_on { def ns = ticks() - mp_st0 _mp_slow_ns += ns _mp_slow_clips += 1 _mp_slow_by_clip[ai] = int(_mp_slow_by_clip.get(ai, 0)) + ns }
         ai += 1
         continue
      }
      def mp_st0 = mp_on ? ticks() : 0
      def clip = gltf_sample_animation(gltf_data, ai, clip_t, false)
      if mp_on { def ns = ticks() - mp_st0 _mp_slow_ns += ns _mp_slow_clips += 1 _mp_slow_by_clip[ai] = int(_mp_slow_by_clip.get(ai, 0)) + ns }
      if is_dict(clip) {
         def clip_nodes = clip.get("__nodes", [])
         if is_list(clip_nodes) {
            for rec in clip_nodes {
               if !is_dict(rec) { continue }
               def node_idx = int(rec.get("node", -1))
               if node_idx < 0 { continue }
               ;; Merge channels per node instead of replacing the whole
               ;; node override record. Multi-channel/multi-clip assets can
               ;; target translation, rotation, scale, visibility, and
               ;; weights independently for the same node.
               def int pos = int(merged_pos.get(node_idx, -1))
               mut merged_rec = pos >= 0 ? merged_nodes[pos] : 0
               if !is_dict(merged_rec) {
                  def node_key = to_str(node_idx)
                  merged_rec = {"node": node_idx, "node_key": node_key}
                  merged_pos[node_idx] = merged_nodes.len
                  merged_nodes = merged_nodes.append(merged_rec)
                  merged[node_idx] = merged_rec
                  merged[node_key] = merged_rec
               }
               if rec.contains("T") { merged_rec["T"] = rec.get("T") }
               if rec.contains("R") { merged_rec["R"] = rec.get("R") }
               if rec.contains("S") { merged_rec["S"] = rec.get("S") }
               if rec.contains("W") { merged_rec["W"] = rec.get("W") }
               if rec.contains("VIS") { merged_rec["VIS"] = rec.get("VIS") }
            }
         }
         def ptrs = clip.get("__pointers", [])
         if is_list(ptrs) && ptrs.len > 0 {
            for pr in ptrs { merged_ptrs = merged_ptrs.append(pr) }
            have_ptrs = true
         }
      }
      ai += 1
   }
   if merged_nodes.len > 0 { merged["__nodes"] = merged_nodes }
   if have_ptrs { merged["__pointers"] = merged_ptrs }
   if mp_on && _mp_calls >= 24 {
      print("[mprof] calls=" + to_str(_mp_calls) +
         " plan_us=" + to_str(float(_mp_plan_ns) / 1000.0 / float(_mp_calls)) +
         " fast_us=" + to_str(float(_mp_fast_ns) / 1000.0 / float(_mp_calls)) +
         " slow_us=" + to_str(float(_mp_slow_ns) / 1000.0 / float(_mp_calls)) +
         " fclips=" + to_str(_mp_fast_clips) + " sclips=" + to_str(_mp_slow_clips) +
         " frecs=" + to_str(_mp_fast_recs) + " misses=" + to_str(_mp_plan_misses) +
         " slowby=" + to_str(_mp_slow_by_clip))
      _mp_calls, _mp_plan_ns, _mp_fast_ns, _mp_slow_ns, _mp_fast_clips, _mp_slow_clips, _mp_fast_recs, _mp_plan_misses = 0, 0, 0, 0, 0, 0, 0, 0
      _mp_slow_by_clip = dict(16)
   }
   merged
}

fn gltf_apply_morph_weights(any gltf_data, any overrides) list {
   "Applies sampled node weights overrides onto node.weights.
   glTF morph animation targets a node, not the shared mesh. Keeping weights on
   the node lets several instances of the same mesh hold different poses."
   if !is_dict(gltf_data) || !is_dict(overrides) { return [gltf_data, false] }
   mut g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return [gltf_data, false] }
   mut nodes = g.get("nodes", 0)
   def meshes = g.get("meshes", 0)
   if !is_list(nodes) || !is_list(meshes) { return [gltf_data, false] }
   def nodes_n = nodes.len
   def meshes_n = meshes.len
   mut changed = false
   def ov_nodes = overrides.get("__nodes", 0)
   if is_list(ov_nodes) {
      def ov_n = ov_nodes.len
      if ov_n <= 0 { return [gltf_data, false] }
      mut oi = 0
      while oi < ov_n {
         def node_ov = ov_nodes[oi]
         if is_dict(node_ov) {
            def w = node_ov.get("W", 0)
            if is_list(w) {
               def ni = int(node_ov.get("node", -1))
               if ni >= 0 && ni < nodes_n {
                  mut node = nodes[ni]
                  if is_dict(node) {
                     def mesh_idx = int(node.get("mesh", -1))
                     if mesh_idx >= 0 && mesh_idx < meshes_n {
                        def w_n = w.len
                        mut same = false
                        def old_w = node.get("weights", 0)
                        if is_list(old_w) && old_w.len == w_n {
                           same = true
                           mut wi = 0
                           while wi < w_n {
                              if abs(float(old_w.get(wi, 0.0)) - float(w[wi])) > 0.00001 { same = false break }
                              wi += 1
                           }
                        }
                        if !same {
                           mut out_w = list(w_n)
                           mut wi = 0
                           while wi < w_n {
                              __store_item_fast(out_w, wi, float(w[wi]))
                              wi += 1
                           }
                           __list_set_len(out_w, w_n)
                           node["weights"] = out_w
                           nodes[ni] = node
                           changed = true
                        }
                     }
                  }
               }
            }
         }
         oi += 1
      }
      if !changed { return [gltf_data, false] }
      g["nodes"] = nodes
      gltf_data["gltf"] = g
      return [gltf_data, true]
   }
   mut ni = 0
   while ni < nodes_n {
      mut node = nodes[ni]
      if is_dict(node) {
         def node_ov = overrides.get(ni, 0)
         if is_dict(node_ov) {
            def w = node_ov.get("W", 0)
            if is_list(w) {
               def mesh_idx = int(node.get("mesh", -1))
               if mesh_idx >= 0 && mesh_idx < meshes_n {
                  def w_n = w.len
                  mut same = false
                  def old_w = node.get("weights", 0)
                  if is_list(old_w) && old_w.len == w_n {
                     same = true
                     mut wi = 0
                     while wi < w_n {
                        if abs(float(old_w.get(wi, 0.0)) - float(w[wi])) > 0.00001 { same = false break }
                        wi += 1
                     }
                  }
                  if !same {
                     mut out_w = list(w_n)
                     mut wi = 0
                     while wi < w_n {
                        __store_item_fast(out_w, wi, float(w[wi]))
                        wi += 1
                     }
                     __list_set_len(out_w, w_n)
                     node["weights"] = out_w
                     nodes[ni] = node
                     changed = true
                  }
               }
            }
         }
      }
      ni += 1
   }
   if !changed { return [gltf_data, false] }
   g["nodes"] = nodes
   gltf_data["gltf"] = g
   [gltf_data, true]
}

fn _gltf_build_node_world_mats_animated_fast(list nodes, any base_local_mats, list world_list, any fast_node_overrides, int node_idx, list parent_m, dict node_world_mats, dict overrides) dict {
   if !is_list(nodes) || node_idx < 0 || node_idx >= nodes.len { return node_world_mats }
   def node = nodes[node_idx]
   if !is_dict(node) { return node_world_mats }
   mut anim_ov = is_list(fast_node_overrides) ? fast_node_overrides.get(node_idx, 0) : 0
   if !is_dict(anim_ov) {
      anim_ov = overrides.get(int(node_idx), 0)
      if !is_dict(anim_ov) { anim_ov = overrides.get(to_str(node_idx), 0) }
   }
   mut any local_m = 0
   if is_dict(anim_ov) {
      def t = anim_ov.get("T", node.get("translation", _GLTF_DEFAULT_T))
      def r_raw = anim_ov.get("R", node.get("rotation", _GLTF_DEFAULT_R))
      def r = _gltf_normalize_quat(r_raw)
      def s = anim_ov.get("S", node.get("scale", _GLTF_DEFAULT_S))
      local_m = gltf_math.mat4_from_trs(t, r, s)
   } else {
      local_m = base_local_mats.get(node_idx, gltf_math.mat4_identity())
   }
   def world_m = gltf_math.mat4_mul(parent_m, local_m)
   node_world_mats[node_idx] = world_m
   if is_list(world_list) && node_idx >= 0 && node_idx < world_list.len { world_list[node_idx] = world_m }
   def children = node.get("children")
   if is_list(children) {
      def children_n = children.len
      mut i = 0
      while i < children_n {
         def child_idx = int(children[i])
         if child_idx >= 0 && child_idx != node_idx {
            node_world_mats = _gltf_build_node_world_mats_animated_fast(nodes,
               base_local_mats,
               world_list,
               fast_node_overrides,
               child_idx,
               world_m,
               node_world_mats,
               overrides)
         }
         i += 1
      }
   }
   node_world_mats
}

fn _gltf_anim_world_list_new(int nodes_n) list {
   mut world_list = list(nodes_n)
   if nodes_n > 0 { __list_set_len(world_list, nodes_n) }
   mut wi = 0
   while wi < nodes_n {
      world_list[wi] = 0
      wi += 1
   }
   world_list
}

fn _gltf_anim_static_world(dict gltf_data, list nodes, any base_local_mats, list roots) list {
   "Rest-pose world matrices of the nodes under the active scene roots (0 for
   the rest), kept on the document. They come from the cached node local
   matrices, so they go stale exactly when those do."
   def nodes_n = nodes.len
   def cached = gltf_data.get("__anim_static_world", 0)
   if is_list(cached) && cached.len == nodes_n { return cached }
   mut world_list = _gltf_anim_world_list_new(nodes_n)
   mut scratch = dict(max(16, nodes_n * 2))
   def id = gltf_math.mat4_identity()
   for root in roots {
      scratch = _gltf_build_node_world_mats_animated_fast(nodes, base_local_mats, world_list, 0, int(root), id, scratch, dict(0))
   }
   gltf_data["__anim_static_world"] = world_list
   world_list
}

@jit
fn _gltf_anim_trs_world_into(any parent_m, any t, any r_raw, any s, list out) bool {
   "Builds parent_m * TRS(t, normalize(r), s) directly as one 18-entry matrix list."
   def f64 tx = float(t.get(0, 0.0))
   def f64 ty = float(t.get(1, 0.0))
   def f64 tz = float(t.get(2, 0.0))
   def f64 sx = float(s.get(0, 1.0))
   def f64 sy = float(s.get(1, 1.0))
   def f64 sz = float(s.get(2, 1.0))
   mut f64 qx = float(r_raw.get(0, 0.0))
   mut f64 qy = float(r_raw.get(1, 0.0))
   mut f64 qz = float(r_raw.get(2, 0.0))
   mut f64 qw = float(r_raw.get(3, 1.0))
   def f64 qlen2 = qx * qx + qy * qy + qz * qz + qw * qw
   if qlen2 <= 0.000001 {
      qx = 0.0 qy = 0.0 qz = 0.0 qw = 1.0
   } else {
      def f64 qinv = 1.0 / sqrt(qlen2)
      qx *= qinv qy *= qinv qz *= qinv qw *= qinv
   }
   def f64 xx = qx * qx
   def f64 yy = qy * qy
   def f64 zz = qz * qz
   def f64 xy = qx * qy
   def f64 xz = qx * qz
   def f64 yz = qy * qz
   def f64 wx = qw * qx
   def f64 wy = qw * qy
   def f64 wz = qw * qz
   def f64 l0 = (1.0 - 2.0 * (yy + zz)) * sx
   def f64 l1 = (2.0 * (xy + wz)) * sx
   def f64 l2 = (2.0 * (xz - wy)) * sx
   def f64 l4 = (2.0 * (xy - wz)) * sy
   def f64 l5 = (1.0 - 2.0 * (xx + zz)) * sy
   def f64 l6 = (2.0 * (yz + wx)) * sy
   def f64 l8 = (2.0 * (xz + wy)) * sz
   def f64 l9 = (2.0 * (yz - wx)) * sz
   def f64 l10 = (1.0 - 2.0 * (xx + yy)) * sz
   def f64 p0 = float(parent_m[0])
   def f64 p1 = float(parent_m[1])
   def f64 p2 = float(parent_m[2])
   def f64 p3 = float(parent_m[3])
   def f64 p4 = float(parent_m[4])
   def f64 p5 = float(parent_m[5])
   def f64 p6 = float(parent_m[6])
   def f64 p7 = float(parent_m[7])
   def f64 p8 = float(parent_m[8])
   def f64 p9 = float(parent_m[9])
   def f64 p10 = float(parent_m[10])
   def f64 p11 = float(parent_m[11])
   def f64 p12 = float(parent_m[12])
   def f64 p13 = float(parent_m[13])
   def f64 p14 = float(parent_m[14])
   def f64 p15 = float(parent_m[15])
   out[0] = p0 * l0 + p4 * l1 + p8 * l2
   out[1] = p1 * l0 + p5 * l1 + p9 * l2
   out[2] = p2 * l0 + p6 * l1 + p10 * l2
   out[3] = p3 * l0 + p7 * l1 + p11 * l2
   out[4] = p0 * l4 + p4 * l5 + p8 * l6
   out[5] = p1 * l4 + p5 * l5 + p9 * l6
   out[6] = p2 * l4 + p6 * l5 + p10 * l6
   out[7] = p3 * l4 + p7 * l5 + p11 * l6
   out[8] = p0 * l8 + p4 * l9 + p8 * l10
   out[9] = p1 * l8 + p5 * l9 + p9 * l10
   out[10] = p2 * l8 + p6 * l9 + p10 * l10
   out[11] = p3 * l8 + p7 * l9 + p11 * l10
   out[12] = p0 * tx + p4 * ty + p8 * tz + p12
   out[13] = p1 * tx + p5 * ty + p9 * tz + p13
   out[14] = p2 * tx + p6 * ty + p10 * tz + p14
   out[15] = p3 * tx + p7 * ty + p11 * tz + p15
   true
}

@jit
fn _gltf_anim_matrix_owned(any src) list {
   "A mutable 18-entry mat4 list, copying the 16 matrix values when given one."
   mut out = list(18)
   __list_set_len(out, 18)
   mut i = 0
   while i < 18 { out[i] = 0 i += 1 }
   if is_list(src) && src.len >= 16 {
      i = 0
      while i < 16 { out[i] = src[i] i += 1 }
   } else {
      out[0] = 1.0 out[5] = 1.0 out[10] = 1.0 out[15] = 1.0
   }
   out[16] = "mat4"
   out[17] = 400
   out
}

@jit
fn _gltf_anim_mul_into(any parent_m, any local_m, list out) bool {
   "Writes parent_m * local_m into a caller-owned matrix list."
   def f64 m0 = float(parent_m[0])
   def f64 m1 = float(parent_m[1])
   def f64 m2 = float(parent_m[2])
   def f64 m3 = float(parent_m[3])
   def f64 m4 = float(parent_m[4])
   def f64 m5 = float(parent_m[5])
   def f64 m6 = float(parent_m[6])
   def f64 m7 = float(parent_m[7])
   def f64 m8 = float(parent_m[8])
   def f64 m9 = float(parent_m[9])
   def f64 m10 = float(parent_m[10])
   def f64 m11 = float(parent_m[11])
   def f64 m12 = float(parent_m[12])
   def f64 m13 = float(parent_m[13])
   def f64 m14 = float(parent_m[14])
   def f64 m15 = float(parent_m[15])
   def f64 t0 = float(local_m[0])
   def f64 t1 = float(local_m[1])
   def f64 t2 = float(local_m[2])
   def f64 t3 = float(local_m[3])
   def f64 t4 = float(local_m[4])
   def f64 t5 = float(local_m[5])
   def f64 t6 = float(local_m[6])
   def f64 t7 = float(local_m[7])
   def f64 t8 = float(local_m[8])
   def f64 t9 = float(local_m[9])
   def f64 t10 = float(local_m[10])
   def f64 t11 = float(local_m[11])
   def f64 t12 = float(local_m[12])
   def f64 t13 = float(local_m[13])
   def f64 t14 = float(local_m[14])
   def f64 t15 = float(local_m[15])
   out[0] = m0 * t0 + m4 * t1 + m8 * t2 + m12 * t3
   out[1] = m1 * t0 + m5 * t1 + m9 * t2 + m13 * t3
   out[2] = m2 * t0 + m6 * t1 + m10 * t2 + m14 * t3
   out[3] = m3 * t0 + m7 * t1 + m11 * t2 + m15 * t3
   out[4] = m0 * t4 + m4 * t5 + m8 * t6 + m12 * t7
   out[5] = m1 * t4 + m5 * t5 + m9 * t6 + m13 * t7
   out[6] = m2 * t4 + m6 * t5 + m10 * t6 + m14 * t7
   out[7] = m3 * t4 + m7 * t5 + m11 * t6 + m15 * t7
   out[8] = m0 * t8 + m4 * t9 + m8 * t10 + m12 * t11
   out[9] = m1 * t8 + m5 * t9 + m9 * t10 + m13 * t11
   out[10] = m2 * t8 + m6 * t9 + m10 * t10 + m14 * t11
   out[11] = m3 * t8 + m7 * t9 + m11 * t10 + m15 * t11
   out[12] = m0 * t12 + m4 * t13 + m8 * t14 + m12 * t15
   out[13] = m1 * t12 + m5 * t13 + m9 * t14 + m13 * t15
   out[14] = m2 * t12 + m6 * t13 + m10 * t14 + m14 * t15
   out[15] = m3 * t12 + m7 * t13 + m11 * t14 + m15 * t15
   true
}

fn _gltf_anim_zero3() list {
   mut out = list(3)
   __list_set_len(out, 3)
   out[0] = 0.0 out[1] = 0.0 out[2] = 0.0
   out
}

fn _gltf_anim_one3() list {
   mut out = list(3)
   __list_set_len(out, 3)
   out[0] = 1.0 out[1] = 1.0 out[2] = 1.0
   out
}

fn _gltf_anim_one_quat() list {
   mut out = list(4)
   __list_set_len(out, 4)
   out[0] = 0.0 out[1] = 0.0 out[2] = 0.0 out[3] = 1.0
   out
}

@jit
fn _gltf_anim_trs_world_new(any parent_m, any t, any r_raw, any s) list {
   "Builds parent_m * TRS(t, normalize(r), s) directly as one 18-entry matrix list."
   mut out = list(18)
   __list_set_len(out, 18)
   mut zi = 0
   while zi < 18 { out[zi] = 0 zi += 1 }
   out[16] = "mat4"
   out[17] = 400
   _gltf_anim_trs_world_into(parent_m, t, r_raw, s, out)
   out
}

@jit
fn _gltf_rebuild_animated_mats_incremental(dict gltf_data, list nodes, any base_local_mats, list roots, list ov_nodes, any overrides, bool reuse=false) dict {
   "Starts from the cached rest pose and recomputes only the nodes an override
   reaches ; same result as walking the whole hierarchy."
   def nodes_n = nodes.len
   def static_world = _gltf_anim_static_world(gltf_data, nodes, base_local_mats, roots)
   mut list sig = overrides.get("__override_sig", 0)
   if !is_list(sig) {
      sig = list(ov_nodes.len)
      __list_set_len(sig, ov_nodes.len)
      mut si = 0
      mut sn = 0
      while si < ov_nodes.len {
         def rec = ov_nodes[si]
         if is_dict(rec) {
            sig[sn] = int(rec.get("node", -1))
            sn += 1
         }
         si += 1
      }
      if sn != sig.len { __list_set_len(sig, sn) }
      overrides["__override_sig"] = sig
   }
   def order = shr._gltf_override_subtree_order(gltf_data, "__anim_dynamic_order", nodes, sig, roots)
   def fast_node_overrides = overrides.get("__fast_node_overrides", 0)
   def bool have_fast = is_list(fast_node_overrides) && fast_node_overrides.len == nodes_n
   ;; With `reuse` the previous result is updated in place: only the nodes in
   ;; `order` change, so the 1k-entry dict and list are not rebuilt (and
   ;; collected) every frame. Callers that edit the returned matrices must
   ;; not ask for it.
   mut any node_world_mats = 0
   mut any world_list = 0
   def prev = reuse ? gltf_data.get("__anim_mats_reuse", 0) : 0
   if reuse && is_list(prev) && prev.len == 3 {
      def ptr prev_order = __ffi_untag_ptr(prev.get(0, 0))
      def ptr cur_order = __ffi_untag_ptr(order)
      def prev_list = prev.get(2, 0)
      if prev_order != 0 && prev_order == cur_order && is_list(prev_list) && prev_list.len == nodes_n {
         node_world_mats = prev.get(1, 0)
         world_list = prev_list
      }
   }
   def bool fresh = !is_list(world_list)
   if fresh {
      world_list = list(nodes_n)
      if nodes_n > 0 { __list_set_len(world_list, nodes_n) }
      mut wi = 0
      while wi < nodes_n {
         world_list[wi] = static_world[wi]
         wi += 1
      }
      node_world_mats = dict(max(16, nodes_n * 2))
   }
   def id = gltf_data.get("__anim_identity_mat4", 0)
   if !is_list(id) {
      id = gltf_math.mat4_identity()
      gltf_data["__anim_identity_mat4"] = id
   }
   mut zero3 = gltf_data.get("__anim_zero3", 0)
   if !is_list(zero3) { zero3 = _gltf_anim_zero3() gltf_data["__anim_zero3"] = zero3 }
   mut one3 = gltf_data.get("__anim_one3", 0)
   if !is_list(one3) { one3 = _gltf_anim_one3() gltf_data["__anim_one3"] = one3 }
   mut one_quat = gltf_data.get("__anim_one_quat", 0)
   if !is_list(one_quat) { one_quat = _gltf_anim_one_quat() gltf_data["__anim_one_quat"] = one_quat }
   for pair in order {
      def int node_idx = int(pair[0])
      def int parent_idx = int(pair[1])
      def node = nodes[node_idx]
      mut anim_ov = have_fast ? fast_node_overrides[node_idx] : 0
      if !is_dict(anim_ov) {
         anim_ov = overrides.get(node_idx, 0)
         if !is_dict(anim_ov) && !have_fast { anim_ov = overrides.get(to_str(node_idx), 0) }
      }
      def parent_m = parent_idx >= 0 ? world_list[parent_idx] : id
      mut out_m = world_list[node_idx]
      if fresh || !is_list(out_m) || out_m.len < 16 {
         out_m = _gltf_anim_matrix_owned(out_m)
         world_list[node_idx] = out_m
      }
      if is_dict(anim_ov) {
         mut t = anim_ov.get("T", node.get("translation", 0))
         mut r = anim_ov.get("R", node.get("rotation", 0))
         mut sc = anim_ov.get("S", node.get("scale", 0))
         if !is_list(t) { t = node.get("translation", 0) }
         if !is_list(r) { r = node.get("rotation", 0) }
         if !is_list(sc) { sc = node.get("scale", 0) }
         if !is_list(t) { t = zero3 }
         if !is_list(r) { r = one_quat }
         if !is_list(sc) { sc = one3 }
         _gltf_anim_trs_world_into(parent_m, t, r, sc, out_m)
      } else {
         def local_m = base_local_mats.get(node_idx, 0)
         if is_list(local_m) { _gltf_anim_mul_into(parent_m, local_m, out_m) }
         else { _gltf_anim_mul_into(parent_m, id, out_m) }
      }
   }
   if fresh {
      mut ni = 0
      while ni < nodes_n {
         def any m = world_list.get(ni, 0)
         if is_list(m) { node_world_mats[ni] = m }
         ni += 1
      }
      node_world_mats["__world_list"] = world_list
   }
   if reuse && fresh {
      if is_list(prev) && prev.len == 3 {
         prev[0] = order
         prev[1] = node_world_mats
         prev[2] = world_list
      } else {
         gltf_data["__anim_mats_reuse"] = [order, node_world_mats, world_list]
      }
   }
   node_world_mats["__revision"] = int(node_world_mats.get("__revision", 0)) + 1
   node_world_mats
}

fn gltf_rebuild_animated_mats(any gltf_data, any overrides, bool reuse=false) dict {
   "Rebuild world matrices for all nodes applying TRS overrides from gltf_sample_animation.
   Returns {node_idx: mat4} dict. Pass result node_idx lookups to update gpu_parts model matrices."
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return dict(0) }
   if !is_dict(overrides) { return dict(0) }
   def nodes = g.get("nodes", 0)
   def nodes_n = is_list(nodes) ? nodes.len : 0
   def base_local_mats = shr._gltf_node_local_mats(g)
   def ov_nodes_all = overrides.get("__nodes", 0)
   def scenes_all = g.get("scenes")
   def active_scene_idx = shr._gltf_active_scene_idx(g, gltf_data)
   if is_list(nodes) && is_list(ov_nodes_all) && is_list(base_local_mats) && base_local_mats.len == nodes_n &&
   is_list(scenes_all) && active_scene_idx >= 0 && active_scene_idx < scenes_all.len {
      def active_roots = scenes_all.get(active_scene_idx).get("nodes")
      if is_list(active_roots) {
         return _gltf_rebuild_animated_mats_incremental(gltf_data, nodes, base_local_mats, active_roots, ov_nodes_all, overrides, reuse)
      }
   }
   mut node_world_mats = dict(max(16, nodes_n * 2))
   mut world_list = list(nodes_n)
   if nodes_n > 0 { __list_set_len(world_list, nodes_n) }
   mut wi = 0
   while wi < nodes_n {
      world_list[wi] = 0
      wi += 1
   }
   mut fast_node_overrides = overrides.get("__fast_node_overrides", 0)
   if !is_list(fast_node_overrides) {
      fast_node_overrides = list(nodes_n)
      if nodes_n > 0 { __list_set_len(fast_node_overrides, nodes_n) }
      wi = 0
      while wi < nodes_n {
         fast_node_overrides[wi] = 0
         wi += 1
      }
      def ov_nodes = overrides.get("__nodes", 0)
      if is_list(ov_nodes) {
         def ov_n = ov_nodes.len
         mut oi = 0
         while oi < ov_n {
            def rec = ov_nodes[oi]
            if is_dict(rec) {
               def node_idx = int(rec.get("node", -1))
               if node_idx >= 0 && node_idx < nodes_n { fast_node_overrides[node_idx] = rec }
            }
            oi += 1
         }
      }
   }
   def scenes = g.get("scenes")
   def scene_idx = shr._gltf_active_scene_idx(g, gltf_data)
   if is_list(scenes) && scene_idx >= 0 && scene_idx < scenes.len {
      def scene = scenes.get(scene_idx)
      def roots = scene.get("nodes")
      if is_list(roots) {
         def roots_n = roots.len
         def id = gltf_math.mat4_identity()
         mut ri = 0
         while ri < roots_n {
            def root_idx = int(roots[ri])
            node_world_mats = _gltf_build_node_world_mats_animated_fast(nodes,
               base_local_mats,
               world_list,
               fast_node_overrides,
               root_idx,
               id,
               node_world_mats,
               overrides)
            ri += 1
         }
      }
   }
   if is_list(world_list) {
      node_world_mats["__world_list"] = world_list
   } else {
      mut world_list2 = list(nodes_n)
      if nodes_n > 0 { __list_set_len(world_list2, nodes_n) }
      mut wi2 = 0
      while wi2 < nodes_n {
         world_list2[wi2] = node_world_mats.get(wi2, 0)
         wi2 += 1
      }
      node_world_mats["__world_list"] = world_list2
   }
   node_world_mats
}

fn gltf_sample_animation_merged_raw(any gltf_data, f64 time_sec) any {
   "Samples merged animation into raw lanes for the native path."
   gltf_sample_animation_merged(gltf_data, time_sec, true)
}

fn gltf_rebuild_animated_mats_raw(any gltf_data, any overrides) any {
   "Rebuilds animated node world matrices into the raw matrix buffer."
   if !is_dict(gltf_data) || !is_dict(overrides) { return 0 }
   def raw_mats = overrides.get("__raw_mats", 0)
   def ptr ctx = __ffi_untag_ptr(overrides.get("__raw_anim", 0))
   if !is_dict(raw_mats) || !ctx { return 0 }
   def g = gltf_data.get("gltf", 0)
   if !is_dict(g) { return 0 }
   def nodes = g.get("nodes", 0)
   if !is_list(nodes) { return 0 }
   def scenes = g.get("scenes")
   def scene_idx = shr._gltf_active_scene_idx(g, gltf_data)
   if !is_list(scenes) || scene_idx < 0 || scene_idx >= scenes.len { return 0 }
   def roots = scenes.get(scene_idx).get("nodes")
   if !is_list(roots) { return 0 }
   def ov_nodes = overrides.get("__nodes", 0)
   def sig = overrides.get("__override_sig", 0)
   if !is_list(ov_nodes) || !is_list(sig) { return 0 }
   def order = shr._gltf_override_subtree_order(gltf_data, "__anim_dynamic_order", nodes, sig, roots)
   if !is_list(order) { return 0 }
   if !_gltf_raw_anim_rebuild_ctx(ctx, order) { return 0 }
   raw_mats
}

#main {
   def in_ptr = malloc(8)
   if !in_ptr { panic("GLTF animation self-test allocation failed") }
   store32(in_ptr, 0x00000000, 0)
   store32(in_ptr, 0x3f800000, 4)
   def out_ptr = malloc(24)
   if !out_ptr {
      free(in_ptr)
      panic("GLTF animation self-test allocation failed")
   }
   store32(out_ptr, 0x00000000, 0)
   store32(out_ptr, 0x00000000, 4)
   store32(out_ptr, 0x00000000, 8)
   store32(out_ptr, 0x40000000, 12)
   store32(out_ptr, 0x40800000, 16)
   store32(out_ptr, 0x40c00000, 20)
   mut rec = [0, 1, in_ptr, out_ptr, 2, 4, 12, 3, 0, 0]
   def interp = _gltf_anim_fast_value(rec, 0.5)
   assert(interp == [1.0, 2.0, 3.0], "gltf animation fast sampler interpolates vec3")
   def interp_quarter = _gltf_anim_fast_value(rec, 0.25)
   assert(interp_quarter == [0.5, 1.0, 1.5], "gltf animation fast sampler keeps in-between vec3")
   assert(rec[8] == 0, "gltf animation fast sampler updates bracket cache")
   def q_ptr = malloc(32)
   if !q_ptr {
      free(in_ptr)
      free(out_ptr)
      panic("GLTF animation self-test allocation failed")
   }
   ;; identity -> 180deg around Z should slerp to a smooth 90deg turn at t=0.5
   store32_f32(q_ptr, 0.0, 0)
   store32_f32(q_ptr, 0.0, 4)
   store32_f32(q_ptr, 0.0, 8)
   store32_f32(q_ptr, 1.0, 12)
   store32_f32(q_ptr, 0.0, 16)
   store32_f32(q_ptr, 0.0, 20)
   store32_f32(q_ptr, 1.0, 24)
   store32_f32(q_ptr, 0.0, 28)
   mut qrec = [0, 2, in_ptr, q_ptr, 2, 4, 16, 4, 0, 0]
   def qquarter = _gltf_anim_fast_value(qrec, 0.25)
   assert(abs(float(qquarter.get(2, 0.0)) - 0.3826834) < 0.0003, "gltf animation fast sampler keeps in-between quat z")
   assert(abs(float(qquarter.get(3, 0.0)) - 0.9238795) < 0.0003, "gltf animation fast sampler keeps in-between quat w")
   def qhalf = _gltf_anim_fast_value(qrec, 0.5)
   assert(abs(float(qhalf.get(2, 0.0)) - 0.70710678) < 0.0002, "gltf animation fast sampler slerps quat z")
   assert(abs(float(qhalf.get(3, 0.0)) - 0.70710678) < 0.0002, "gltf animation fast sampler slerps quat w")
   def br_q = _gltf_anim_record_bracket(qrec, 0.25)
   assert(int(br_q.get(0, -1)) == 0 && int(br_q.get(1, -1)) == 1 && abs(float(br_q.get(2, -1.0)) - 0.25) < 0.000001, "gltf animation bracket keeps fractional alpha")
   def qm = gltf_math.mat4_from_trs([0.0,0.0,0.0], qhalf, [1.0,1.0,1.0])
   def qp = gltf_math.mat4_apply_pos(qm, 1.0, 0.0, 0.0)
   assert(abs(float(qp.get(0, 0.0))) < 0.0002 && abs(float(qp.get(1, 0.0)) - 1.0) < 0.0002, "gltf animation fast sampler rotates box point")
   free(q_ptr)
   free(in_ptr)
   free(out_ptr)
   def bind = malloc(shr._GLTF_VTX_STRIDE)
   def skinned = malloc(shr._GLTF_VTX_STRIDE)
   def joints = malloc(16)
   def weights = malloc(16)
   def skin_slab = malloc(64)
   if !bind || !skinned || !joints || !weights || !skin_slab {
      if bind { free(bind) }
      if skinned { free(skinned) }
      if joints { free(joints) }
      if weights { free(weights) }
      if skin_slab { free(skin_slab) }
      panic("GLTF skinning self-test allocation failed")
   }
   memset(bind, 0, shr._GLTF_VTX_STRIDE)
   memset(skinned, 0, shr._GLTF_VTX_STRIDE)
   memset(joints, 0, 16)
   memset(weights, 0, 16)
   memset(skin_slab, 0, 64)
   store32_f32(bind, 1.0, shr._GLTF_VTX_OFF_X)
   store32_f32(bind, 2.0, shr._GLTF_VTX_OFF_Y)
   store32_f32(bind, 3.0, shr._GLTF_VTX_OFF_Z)
   store32_f32(bind, 0.0, shr._GLTF_VTX_OFF_NX)
   store32_f32(bind, 1.0, shr._GLTF_VTX_OFF_NY)
   store32_f32(bind, 0.0, shr._GLTF_VTX_OFF_NZ)
   store32(joints, 0, 0)
   store32_f32(weights, 1.0, 0)
   store32_f32(skin_slab, 1.0, 0)
   store32_f32(skin_slab, 1.0, 20)
   store32_f32(skin_slab, 1.0, 40)
   store32_f32(skin_slab, 10.0, 48)
   store32_f32(skin_slab, 1.0, 60)
   assert(_gltf_apply_skinning_slab(skinned, bind, joints, weights, 1, skin_slab, 1), "gltf skinning slab applies")
   assert(load32_f32(skinned, shr._GLTF_VTX_OFF_X) == 11.0, "gltf skinning slab x")
   assert(load32_f32(skinned, shr._GLTF_VTX_OFF_Y) == 2.0, "gltf skinning slab y")
   assert(load32_f32(skinned, shr._GLTF_VTX_OFF_Z) == 3.0, "gltf skinning slab z")
   assert(load32_f32(skinned, shr._GLTF_VTX_OFF_NY) == 1.0, "gltf skinning slab normal")
   free(bind)
   free(skinned)
   free(joints)
   free(weights)
   free(skin_slab)
   print("✓ core.math.parse.3d.gltf.animation self-test passed")
}
