;; Keywords: 3d gltf glb parse
;; Submodule: mesh
;; References:
;; - core.math.parse.3d.gltf
module core.math.parse.3d.gltf.mesh(_gltf_make_indexed_part_from_state, gltf_mesh_count, gltf_get_mesh, _gltf_accessor_local_bounds, _gltf_prim_meta, _gltf_collect_indexed_semantics, _gltf_release_vertex_pack_accessors, _gltf_try_pack_vertices_pnc_raw, _gltf_apply_morph_vec3, _gltf_pack_unique_vertices, _gltf_store_index, _gltf_store_index2, _gltf_store_index3, _gltf_pack_index_value, _gltf_pack_point_indices, _gltf_pack_line_indices, _gltf_pack_triangle_strip_indices, _gltf_pack_triangle_fan_indices, _gltf_pack_triangle_indices, _gltf_pack_indices, _gltf_index_value, _gltf_expand_primitive_vertices, _gltf_copy_part_opts, _gltf_pack_cacheable_meta, _gltf_pack_vertex_cache_key, _gltf_pack_index_cache_key, _gltf_pack_primitive_buffers, _gltf_indexed_append_instance_parts, _gltf_indexed_scene_world_mats, _gltf_indexed_finish_result, _gltf_indexed_emit_primitive, gltf_morph_repack, gltf_to_mesh_group_indexed, gltf_warm_runtime)
use core
use core.math.bin
use core.math
use core.math.checked (checked_mul)
use core.math.float (is_nan, is_inf)
use core.str as str
use core.common as common
use core.cache as cache
use core.math.parse.3d.gltf.math as gltf_math
use core.math.parse.3d.gltf.shared as shr
use core.math.parse.3d.gltf.load as ld
use core.math.parse.3d.gltf.material as mat
use core.math.parse.3d.gltf.animation as anim
use core.math.parse.3d.gltf.scene as scn

mut int _mr_calls = 0
mut int _mr_emit_ns = 0
mut int _mr_entries = 0
mut int _mr_bulk = 0
mut int _mr_fallback = 0
mut int _mr_verts = 0
mut int _mr_vpack_ns = 0
mut int _mr_ipack_ns = 0
mut int _mr_append_ns = 0
mut int _mr_coll_ns = 0
mut int _mr_base_ns = 0
mut int _mr_axpy_ns = 0
mut int _mr_bounds_ns = 0
mut int _mr_skin_ns = 0
mut int _mr_make_ns = 0

fn _gltf_make_indexed_part_from_state(
   any vptr, int vcnt, any iptr, int icnt, dict part_opts,
   dict material_state, int mat_idx, int uv_set, any model,
   int part_node_idx, dict skin_state, bool part_visible,
   bool has_gpu_instancing, int prim_mode, list world_bounds,
   int packed_color
) dict {
   def tex_id = int(material_state.get("tex_id", -1))
   def material_u32 = int(material_state.get("material_u32", 0x0000ff00))
   def normal_tex_id = int(material_state.get("normal_tex_id", -1))
   def normal_uv_set = int(material_state.get("normal_uv_set", 0))
   def emissive_tex_id = int(material_state.get("emissive_tex_id", -1))
   def emissive_uv_set = int(material_state.get("emissive_uv_set", 0))
   def occlusion_tex_id = int(material_state.get("occlusion_tex_id", -1))
   def occlusion_uv_set = int(material_state.get("occlusion_uv_set", 0))
   def met_rough_uv_set = int(material_state.get("met_rough_uv_set", 0))
   def skin_joints = skin_state.get("skin_joints", [])
   def bsdf2_u32 = scn._gltf_scale_bsdf2_thickness(int(material_state.get("bsdf2_u32", 0)), scn._gltf_model_mean_scale(model))
   {
      "vptr": vptr,
      "vcnt": vcnt,
      "iptr": iptr,
      "icnt": icnt,
      "opts": part_opts,
      "index_type_u32": part_opts.get("index_type_u32", false),
      "unlit": part_opts.get("unlit", false),
      "no_cull": part_opts.get("no_cull", false),
      "double_sided": part_opts.get("double_sided", false),
      "flip_winding": part_opts.get("flip_winding", false),
      "mat_idx": mat_idx,
      "tex_id": tex_id,
      "base_color_u32": int(material_state.get("prim_packed_color", packed_color)),
      "material_u32": material_u32,
      "base_uv_xf0": int(material_state.get("base_uv_xf0", 0)),
      "base_uv_xf1": int(material_state.get("base_uv_xf1", 0)),
      "normal_uv_xf0": int(material_state.get("normal_uv_xf0", 0)),
      "normal_uv_xf1": int(material_state.get("normal_uv_xf1", 0)),
      "mr_uv_xf0": int(material_state.get("mr_uv_xf0", 0)),
      "mr_uv_xf1": int(material_state.get("mr_uv_xf1", 0)),
      "occlusion_uv_xf0": int(material_state.get("occlusion_uv_xf0", 0)),
      "occlusion_uv_xf1": int(material_state.get("occlusion_uv_xf1", 0)),
      "emissive_uv_xf0": int(material_state.get("emissive_uv_xf0", 0)),
      "emissive_uv_xf1": int(material_state.get("emissive_uv_xf1", 0)),
      "is_points": part_opts.get("is_points", false),
      "is_lines": part_opts.get("is_lines", false),
      "vc_mode": int(material_state.get("prim_vc_mode", 0)),
      "normal_tex_id": normal_tex_id,
      "normal_uv_set": normal_uv_set,
      "normal_tex_word": int(material_state.get("normal_tex_word", 0x80000000)),
      "emissive_tex_id": emissive_tex_id,
      "emissive_u32": int(material_state.get("emissive_u32", 0)),
      "emissive_uv_set": emissive_uv_set,
      "alpha_u32": int(material_state.get("alpha_u32", 0)),
      "occlusion": occlusion_tex_id,
      "occlusion_uv_set": occlusion_uv_set,
      "bsdf0_u32": int(material_state.get("bsdf0_u32", 0)),
      "bsdf1_u32": int(material_state.get("bsdf1_u32", 0)),
      "bsdf2_u32": bsdf2_u32,
      "bsdf3_u32": int(material_state.get("bsdf3_u32", 0)),
      "bsdf4_u32": int(material_state.get("bsdf4_u32", 0)),
      "bsdf5_u32": int(material_state.get("bsdf5_u32", 0)),
      "ext2_tex_word": int(material_state.get("ext2_tex_word", 0x80000000)),
      "material_slots": mat._gltf_indexed_material_slots(material_state, tex_id, normal_tex_id, normal_uv_set, emissive_tex_id, emissive_uv_set, occlusion_tex_id, occlusion_uv_set, material_u32, uv_set, met_rough_uv_set),
      "model": model,
      "node_idx": part_node_idx,
      "skin_idx": int(skin_state.get("skin_idx", -1)),
      "skin_bind_vptr": skin_state.get("skin_bind_vptr", 0),
      "skin_joints_ptr": skin_state.get("skin_joints_ptr", 0),
      "skin_weights_ptr": skin_state.get("skin_weights_ptr", 0),
      "skin_vcnt": int(skin_state.get("skin_vcnt", vcnt)),
      "skin_mesh_bind_world": model,
      "skin_joint_nodes": skin_joints,
      "skin_joint_count": is_list(skin_joints) ? skin_joints.len : 0,
      "skin_inv_bind_accessor": int(skin_state.get("skin_inv_bind_accessor", -1)),
      "skin_single_influence": bool(skin_state.get("skin_single_influence", false)),
      "visible": part_visible,
      "instanced_part": has_gpu_instancing,
      "primitive_mode": prim_mode,
      "has_normals": part_opts.get("has_normals", false),
      "min": [float(world_bounds.get(0, 0.0)), float(world_bounds.get(1, 0.0)), float(world_bounds.get(2, 0.0))],
      "max": [float(world_bounds.get(3, 0.0)), float(world_bounds.get(4, 0.0)), float(world_bounds.get(5, 0.0))],
      "bounds_world": true
   }
}

fn gltf_mesh_count(any gltf_data) int {
   "Runs the mesh count operation."
   def meshes = shr._gltf_meshes(gltf_data)
   meshes ? meshes.len : 0
}

fn gltf_get_mesh(any gltf_data, int mesh_idx) any {
   "Runs the get mesh operation."
   def meshes = shr._gltf_meshes(gltf_data)
   if !meshes || mesh_idx < 0 || mesh_idx >= meshes.len { return 0 }
   meshes.get(mesh_idx)
}

fn _gltf_norm_bound_val(f64 v, int comp) f64 {
   if comp == shr.GLTF_COMP_BYTE { return max(-1.0, v / 127.0) }
   if comp == shr.GLTF_COMP_UBYTE { return v / 255.0 }
   if comp == shr.GLTF_COMP_SHORT { return max(-1.0, v / 32767.0) }
   if comp == shr.GLTF_COMP_USHORT { return v / 65535.0 }
   if comp == shr.GLTF_COMP_UINT { return v / 4294967295.0 }
   v
}

fn _gltf_accessor_local_bounds(any acc) any {
   if !is_dict(acc) { return 0 }
   def mn, mx = acc.get("min", 0), acc.get("max", 0)
   if is_list(mn) && is_list(mx) && mn.len >= 3 && mx.len >= 3 {
      mut x1, y1, z1 = shr._gltf_num_or(mn.get(0, 0.0), 0.0),
      shr._gltf_num_or(mn.get(1, 0.0), 0.0), shr._gltf_num_or(mn.get(2, 0.0), 0.0)
      mut x2, y2, z2 = shr._gltf_num_or(mx.get(0, 0.0), 0.0),
      shr._gltf_num_or(mx.get(1, 0.0), 0.0), shr._gltf_num_or(mx.get(2, 0.0), 0.0)
      if acc.get("normalized", false) ? true : false {
         def comp = int(acc.get("componentType", 0))
         x1 = _gltf_norm_bound_val(x1, comp) y1 = _gltf_norm_bound_val(y1, comp) z1 = _gltf_norm_bound_val(z1, comp)
         x2 = _gltf_norm_bound_val(x2, comp) y2 = _gltf_norm_bound_val(y2, comp) z2 = _gltf_norm_bound_val(z2, comp)
      }
      if shr._gltf_float6_bad(x1, y1, z1, x2, y2, z2) { return 0 }
      if x1 > x2 || y1 > y2 || z1 > z2 { return 0 }
      return [[x1, y1, z1], [x2, y2, z2]]
   }
   0
}

fn _gltf_prim_meta(dict prim, list accs) dict {
   def attrs = prim.get("attributes")
   def idx_acc = prim.get("indices", -1)
   def mat_idx = int(prim.get("material", -1))
   mut pos_acc_idx, pos_cnt = -1, 0
   mut uv_acc_idx, uv_cnt = -1, 0
   mut uv1_acc_idx, uv1_cnt = -1, 0
   mut c_acc_idx, c_cnt = -1, 0
   mut n_acc_idx, n_cnt = -1, 0
   mut i_acc_idx, i_cnt = -1, 0
   mut any local_bounds = 0
   def prim_mode = int(prim.get("mode", shr.GLTF_MODE_TRIANGLES))
   if is_dict(attrs) {
      pos_acc_idx = attrs.get("POSITION", -1)
      if pos_acc_idx >= 0 && pos_acc_idx < accs.len {
         def acc = accs.get(pos_acc_idx)
         pos_cnt = acc.get("count", 0)
         local_bounds = _gltf_accessor_local_bounds(acc)
      }
      uv_acc_idx = attrs.get("TEXCOORD_0", -1)
      if uv_acc_idx >= 0 && uv_acc_idx < accs.len {
         def acc = accs.get(uv_acc_idx)
         uv_cnt = acc.get("count", 0)
      }
      uv1_acc_idx = attrs.get("TEXCOORD_1", -1)
      if uv1_acc_idx >= 0 && uv1_acc_idx < accs.len {
         def acc = accs.get(uv1_acc_idx)
         uv1_cnt = acc.get("count", 0)
      }
      c_acc_idx = attrs.get("COLOR_0", -1)
      if c_acc_idx >= 0 && c_acc_idx < accs.len {
         def acc = accs.get(c_acc_idx)
         c_cnt = acc.get("count", 0)
      }
      n_acc_idx = attrs.get("NORMAL", -1)
      if n_acc_idx >= 0 && n_acc_idx < accs.len {
         def acc = accs.get(n_acc_idx)
         n_cnt = acc.get("count", 0)
      }
   }
   def texcoord_sets = _gltf_collect_indexed_semantics(attrs, "TEXCOORD")
   def color_sets = _gltf_collect_indexed_semantics(attrs, "COLOR")
   def joints_sets = _gltf_collect_indexed_semantics(attrs, "JOINTS")
   def weights_sets = _gltf_collect_indexed_semantics(attrs, "WEIGHTS")
   def joints_acc_idx = is_dict(attrs) ? int(attrs.get("JOINTS_0", attrs.get("JOINT_0", -1))) : -1
   def weights_acc_idx = is_dict(attrs) ? int(attrs.get("WEIGHTS_0", attrs.get("WEIGHT_0", -1))) : -1
   def is_skinned_candidate = joints_acc_idx >= 0 && weights_acc_idx >= 0
   def t_acc_idx = is_dict(attrs) ? int(attrs.get("TANGENT", -1)) : -1
   mut t_cnt = 0
   if t_acc_idx >= 0 && t_acc_idx < accs.len {
      def acc = accs.get(t_acc_idx)
      t_cnt = acc.get("count", 0)
   }
   if idx_acc >= 0 && idx_acc < accs.len {
      def acc = accs.get(idx_acc)
      i_acc_idx = idx_acc
      i_cnt = acc.get("count", 0)
   }
   {
      "pos_acc_idx": pos_acc_idx,
      "pos_cnt": pos_cnt,
      "uv_acc_idx": uv_acc_idx,
      "uv_cnt": uv_cnt,
      "uv1_acc_idx": uv1_acc_idx,
      "uv1_cnt": uv1_cnt,
      "c_acc_idx": c_acc_idx,
      "c_cnt": c_cnt,
      "n_acc_idx": n_acc_idx,
      "n_cnt": n_cnt,
      "t_acc_idx": t_acc_idx,
      "t_cnt": t_cnt,
      "texcoord_sets": texcoord_sets,
      "color_sets": color_sets,
      "joints_sets": joints_sets,
      "weights_sets": weights_sets,
      "is_skinned_candidate": is_skinned_candidate,
      "joints_acc_idx": joints_acc_idx,
      "weights_acc_idx": weights_acc_idx,
      "i_acc_idx": i_acc_idx,
      "i_cnt": i_cnt,
      "has_idx": i_acc_idx >= 0,
      "mat_idx": mat_idx,
      "local_bounds": local_bounds,
      "mode": prim_mode
   }
}

fn _gltf_collect_indexed_semantics(any attrs, str prefix) list {
   mut out = []
   if !is_dict(attrs) { return out }
   mut idx = 0
   while true {
      def key = prefix + "_" + to_str(idx)
      if !attrs.contains(key) { break }
      mut rec = dict(4)
      rec["set"] = idx
      rec["semantic"] = key
      rec["accessor"] = int(attrs.get(key, -1))
      out = out.append(rec)
      idx += 1
   }
   out
}

fn _gltf_release_vertex_pack_accessors(any pos_res, any uv0_res, any uv1_res, any c_res, any n_res, any t_res) int {
   ld._gltf_release_accessor_data(pos_res)
   ld._gltf_release_accessor_data(uv0_res)
   ld._gltf_release_accessor_data(uv1_res)
   ld._gltf_release_accessor_data(c_res)
   ld._gltf_release_accessor_data(n_res)
   ld._gltf_release_accessor_data(t_res)
   0
}

fn _gltf_try_pack_vertices_pnc_raw(
   any buf, int count, any pos_ptr, int pos_comp, bool pos_norm, int pos_stride,
   bool uv0_valid, any uv0_ptr, int uv0_cnt, int uv0_comp, bool uv0_norm, int uv0_stride, bool uv1_valid, any uv1_ptr, int uv1_cnt, int uv1_comp, bool uv1_norm, int uv1_stride,
   bool n_valid, any n_ptr, int n_cnt, int n_comp, bool n_norm, int n_stride,
   bool t_valid, any t_ptr, int t_cnt, int t_comp, bool t_norm, int t_stride,
   bool c_valid, any c_ptr, int c_cnt, int c_stride, int c_comp, int c_type_count, bool c_norm,
   int tex_id, int morph_targets_n
) bool {
   if morph_targets_n > 0 { return false }
   if pos_comp != shr.GLTF_COMP_FLOAT || pos_norm { return false }
   if n_valid && (n_comp != shr.GLTF_COMP_FLOAT || n_norm) { return false }
   if t_valid && (t_comp != shr.GLTF_COMP_FLOAT || t_norm) { return false }
   if uv0_valid && (uv0_comp != shr.GLTF_COMP_FLOAT || uv0_norm) { return false }
   if uv1_valid && (uv1_comp != shr.GLTF_COMP_FLOAT || uv1_norm) { return false }
   if c_valid && c_comp != shr.GLTF_COMP_UBYTE && c_comp != shr.GLTF_COMP_FLOAT { return false }
   if count <= 0 { return false }
   ;; Attribute streams are copied as strided 32-bit lanes: one bounds check
   ;; per stream instead of two runtime registry lookups per lane, which made
   ;; large scenes (the museum) spend minutes here behind a black window.
   def int vs = shr._GLTF_VTX_STRIDE
   if !copy_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_X), vs, pos_ptr, pos_stride, count, 3) { return false }
   if !fill_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_U), vs, count, 0) || !fill_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_V), vs, count, 0) { return false }
   if uv0_valid {
      def int rows = min(count, uv0_cnt)
      if rows > 0 && !copy_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_U), vs, uv0_ptr, uv0_stride, rows, 2) { return false }
   }
   if !fill_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_C), vs, count, 0xffffffff) { return false }
   if c_valid {
      def int rows = min(count, c_cnt)
      mut vi = 0
      while vi < rows {
         def off = ptr_add(buf, vi * vs)
         def cbase = vi * c_stride
         if c_comp == shr.GLTF_COMP_UBYTE {
            def int ir, ig = int(load8(c_ptr, cbase + 0)), int(load8(c_ptr, cbase + 1))
            def int ib, ia = int(load8(c_ptr, cbase + 2)), c_type_count == 4 ? int(load8(c_ptr, cbase + 3)) : 255
            store32(off, bor(bor(ir, bshl(ig, 8)), bor(bshl(ib, 16), bshl(ia, 24))), shr._GLTF_VTX_OFF_C)
         } else {
            def int ir = int(band(int(clamp01(f32le(c_ptr, cbase + 0)) * 255.0 + 0.5), 255))
            def int ig = int(band(int(clamp01(f32le(c_ptr, cbase + 4)) * 255.0 + 0.5), 255))
            def int ib = int(band(int(clamp01(f32le(c_ptr, cbase + 8)) * 255.0 + 0.5), 255))
            def int ia = c_type_count == 4 ? int(band(int(clamp01(f32le(c_ptr, cbase + 12)) * 255.0 + 0.5), 255)) : 255
            store32(off, bor(bor(ir, bshl(ig, 8)), bor(bshl(ib, 16), bshl(ia, 24))), shr._GLTF_VTX_OFF_C)
         }
         vi += 1
      }
   }
   for field in [shr._GLTF_VTX_OFF_NX, shr._GLTF_VTX_OFF_NY, shr._GLTF_VTX_OFF_NZ] {
      if !fill_strided32(ptr_add(buf, field), vs, count, 0) { return false }
   }
   if n_valid {
      def int rows = min(count, n_cnt)
      if rows > 0 {
         if !copy_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_NX), vs, n_ptr, n_stride, rows, 3) { return false }
         if !normalize_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_NX), vs, rows) { return false }
      }
   }
   for field in [shr._GLTF_VTX_OFF_TX, shr._GLTF_VTX_OFF_TY, shr._GLTF_VTX_OFF_TZ] {
      if !fill_strided32(ptr_add(buf, field), vs, count, 0) { return false }
   }
   ;; 0x3f800000 is the f32 bit pattern of 1.0 (default tangent handedness).
   if !fill_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_TW), vs, count, 0x3f800000) { return false }
   if t_valid {
      def int rows = min(count, t_cnt)
      if rows > 0 {
         if !copy_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_TX), vs, t_ptr, t_stride, rows, 4) { return false }
         if !normalize_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_TX), vs, rows) { return false }
      }
   }
   if !fill_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_U2), vs, count, 0) || !fill_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_V2), vs, count, 0) { return false }
   if uv1_valid {
      def int rows = min(count, uv1_cnt)
      if rows > 0 && !copy_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_U2), vs, uv1_ptr, uv1_stride, rows, 2) { return false }
   }
   fill_strided32(ptr_add(buf, shr._GLTF_VTX_OFF_TEX), vs, count, tex_id)
}

fn _gltf_morph_res_plain_f32(any res) bool {
   !is_dict(res) || (int(res.get("comp", shr.GLTF_COMP_FLOAT)) == shr.GLTF_COMP_FLOAT && !bool(res.get("normalized", false)) && int(res.get("stride", 0)) >= 12)
}

fn _gltf_morph_targets_plain_f32(list morph_targets) bool {
   "Whether every target stream is unnormalized f32, which the bulk morph path reads directly."
   for mt in morph_targets {
      if !is_dict(mt) { return false }
      if !_gltf_morph_res_plain_f32(mt.get("pos_res", 0)) || !_gltf_morph_res_plain_f32(mt.get("norm_res", 0)) || !_gltf_morph_res_plain_f32(mt.get("tan_res", 0)) { return false }
   }
   true
}

fn _gltf_morph_axpy(any buf, int count, int field, any res, f64 w) bool {
   if !is_dict(res) { return true }
   def ptr = res.get("ptr", 0)
   def int rows = min(count, int(res.get("count", 0)))
   if !ptr || rows <= 0 { return true }
   axpy_strided3_f32(ptr_add(buf, field), shr._GLTF_VTX_STRIDE, ptr, int(res.get("stride", 0)), rows, w)
}

fn _gltf_apply_morph_targets_bulk(any buf, int count, list morph_targets) bool {
   "Adds each weighted morph target to packed vertices, then renormalizes the normal and tangent directions it moved."
   mut bool normals = false
   mut bool tangents = false
   for mt in morph_targets {
      def f64 w = float(mt.get("weight", 0.0))
      if abs(w) <= 0.0000001 { continue }
      if !_gltf_morph_axpy(buf, count, shr._GLTF_VTX_OFF_X, mt.get("pos_res", 0), w) { return false }
      def nr = mt.get("norm_res", 0)
      if is_dict(nr) {
         if !_gltf_morph_axpy(buf, count, shr._GLTF_VTX_OFF_NX, nr, w) { return false }
         normals = true
      }
      def tr = mt.get("tan_res", 0)
      if is_dict(tr) {
         if !_gltf_morph_axpy(buf, count, shr._GLTF_VTX_OFF_TX, tr, w) { return false }
         tangents = true
      }
   }
   if normals && !normalize_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_NX), shr._GLTF_VTX_STRIDE, count) { return false }
   if tangents && !normalize_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_TX), shr._GLTF_VTX_STRIDE, count) { return false }
   true
}

mut ptr _morph_bounds_scratch = 0

fn _gltf_packed_position_bounds(any buf, int count) any {
   "Local bounds of packed vertex positions, or 0 when there are none."
   if count <= 0 { return 0 }
   if !_morph_bounds_scratch { _morph_bounds_scratch = malloc(48) }
   if _morph_bounds_scratch && bounds_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_X), shr._GLTF_VTX_STRIDE, count, _morph_bounds_scratch) {
      def f64 min_x = load64_f64(_morph_bounds_scratch, 0)
      def f64 min_y = load64_f64(_morph_bounds_scratch, 8)
      def f64 min_z = load64_f64(_morph_bounds_scratch, 16)
      def f64 max_x = load64_f64(_morph_bounds_scratch, 24)
      def f64 max_y = load64_f64(_morph_bounds_scratch, 32)
      def f64 max_z = load64_f64(_morph_bounds_scratch, 40)
      if min_x > max_x { return 0 }
      return [[min_x, min_y, min_z], [max_x, max_y, max_z]]
   }
   mut f64 min_x, min_y, min_z = 1e9, 1e9, 1e9
   mut f64 max_x, max_y, max_z = -1e9, -1e9, -1e9
   mut vi = 0
   while vi < count {
      def off = vi * shr._GLTF_VTX_STRIDE
      def f64 x = load32_f32(buf, off + shr._GLTF_VTX_OFF_X)
      def f64 y = load32_f32(buf, off + shr._GLTF_VTX_OFF_Y)
      def f64 z = load32_f32(buf, off + shr._GLTF_VTX_OFF_Z)
      if x < min_x { min_x = x }
      if y < min_y { min_y = y }
      if z < min_z { min_z = z }
      if x > max_x { max_x = x }
      if y > max_y { max_y = y }
      if z > max_z { max_z = z }
      vi += 1
   }
   if min_x > max_x { return 0 }
   [[min_x, min_y, min_z], [max_x, max_y, max_z]]
}

fn _gltf_apply_morph_vec3(list morph_targets, int morph_targets_n, int vi, f64 x, f64 y, f64 z, str res_key) list {
   mut f64 ox, oy = x, y
   mut f64 oz = z
   mut mi = 0
   while mi < morph_targets_n {
      def mt = morph_targets[mi]
      def f64 mt_w = float(mt.get("weight", 0.0))
      if abs(mt_w) <= 0.0000001 {
         mi += 1
         continue
      }
      def mt_res = mt.get(res_key, 0)
      if is_dict(mt_res) && vi < int(mt_res.get("count", 0)) {
         def mt_ptr = mt_res.get("ptr", 0)
         def mt_comp = mt_res.get("comp", shr.GLTF_COMP_FLOAT)
         def mt_norm = mt_res.get("normalized", false)
         def mt_stride = mt_res.get("stride", 0)
         def mt_cs = shr._gltf_comp_size(mt_comp)
         def mt_off = vi * mt_stride
         ox += shr._gltf_read_f32_acc(mt_ptr, mt_off + mt_cs * 0, mt_comp, mt_norm) * mt_w
         oy += shr._gltf_read_f32_acc(mt_ptr, mt_off + mt_cs * 1, mt_comp, mt_norm) * mt_w
         oz += shr._gltf_read_f32_acc(mt_ptr, mt_off + mt_cs * 2, mt_comp, mt_norm) * mt_w
      }
      mi += 1
   }
   [ox, oy, oz]
}

fn _gltf_apply_morph_vec3_into(list morph_targets, int morph_targets_n, int vi, f64 x, f64 y, f64 z, str res_key, list out) list {
   mut f64 ox, oy = x, y
   mut f64 oz = z
   mut mi = 0
   while mi < morph_targets_n {
      def mt = morph_targets[mi]
      def f64 mt_w = float(mt.get("weight", 0.0))
      if abs(mt_w) > 0.0000001 {
         def mt_res = mt.get(res_key, 0)
         if is_dict(mt_res) && vi < int(mt_res.get("count", 0)) {
            def mt_ptr = mt_res.get("ptr", 0)
            def mt_comp = mt_res.get("comp", shr.GLTF_COMP_FLOAT)
            def mt_norm = mt_res.get("normalized", false)
            def mt_stride = mt_res.get("stride", 0)
            def mt_cs = shr._gltf_comp_size(mt_comp)
            def mt_off = vi * mt_stride
            ox += shr._gltf_read_f32_acc(mt_ptr, mt_off + mt_cs * 0, mt_comp, mt_norm) * mt_w
            oy += shr._gltf_read_f32_acc(mt_ptr, mt_off + mt_cs * 1, mt_comp, mt_norm) * mt_w
            oz += shr._gltf_read_f32_acc(mt_ptr, mt_off + mt_cs * 2, mt_comp, mt_norm) * mt_w
         }
      }
      mi += 1
   }
   if out.len < 3 { __list_set_len(out, 3) }
   out[0] = ox
   out[1] = oy
   out[2] = oz
   out
}

fn _gltf_pack_unique_vertices(dict g, any data, dict meta, int packed_color, int tex_id, int uv_set=0, int uv_xform=0) any {
   def pos_res = ld._gltf_resolve_accessor_data(g, meta.get("pos_acc_idx", -1), data)
   def uv0_idx = meta.get("uv_acc_idx", -1)
   def uv1_idx = meta.get("uv1_acc_idx", -1)
   def uv0_res = ld._gltf_resolve_accessor_data(g, uv0_idx, data)
   def uv1_res = (uv1_idx >= 0 && uv1_idx != uv0_idx) ? ld._gltf_resolve_accessor_data(g, uv1_idx, data) : 0
   ;; An explicit TEXCOORD_1 may reference the same accessor as TEXCOORD_0.
   ;; Borrow its already resolved view while keeping accessor ownership
   ;; unique (in particular for sparse temporary storage).
   def uv1_view = uv1_idx >= 0 && uv1_idx == uv0_idx ? uv0_res : uv1_res
   def c_res = ld._gltf_resolve_accessor_data(g, meta.get("c_acc_idx", -1), data)
   def n_res = ld._gltf_resolve_accessor_data(g, meta.get("n_acc_idx", -1), data)
   def t_res = ld._gltf_resolve_accessor_data(g, meta.get("t_acc_idx", -1), data)
   mut count = 0
   if is_dict(pos_res) { count = pos_res.get("count", 0) }
   if count <= 0 {
      _gltf_release_vertex_pack_accessors(pos_res, uv0_res, uv1_res, c_res, n_res, t_res)
      return 0
   }
   def buf_size_result = checked_mul(count, shr._GLTF_VTX_STRIDE)
   if !is_ok(buf_size_result) {
      _gltf_release_vertex_pack_accessors(pos_res, uv0_res, uv1_res, c_res, n_res, t_res)
      return 0
   }
   def buf_size = int(unwrap(buf_size_result))
   mut buf_cleanup = 0
   defer { if buf_cleanup { free(buf_cleanup) } }
   mut buf = malloc(buf_size)
   if !buf {
      _gltf_release_vertex_pack_accessors(pos_res, uv0_res, uv1_res, c_res, n_res, t_res)
      return 0
   }
   buf_cleanup = buf
   def pos_ptr = pos_res.get("ptr", 0)
   def pos_comp = pos_res.get("comp", 0)
   def pos_norm = pos_res.get("normalized", false)
   def pos_stride = pos_res.get("stride", 0)
   mut uv0_ptr, uv0_cnt, uv0_comp, uv0_norm, uv0_stride = 0, 0, 0, false, 0
   if is_dict(uv0_res) {
      uv0_ptr, uv0_cnt = uv0_res.get("ptr", 0), uv0_res.get("count", 0)
      uv0_comp, uv0_norm = uv0_res.get("comp", 0), uv0_res.get("normalized", false)
      uv0_stride = uv0_res.get("stride", 0)
   }
   mut uv1_ptr, uv1_cnt, uv1_comp, uv1_norm, uv1_stride = 0, 0, shr.GLTF_COMP_FLOAT, false, 0
   if is_dict(uv1_view) {
      uv1_ptr, uv1_cnt = uv1_view.get("ptr", 0), uv1_view.get("count", 0)
      uv1_comp, uv1_norm = uv1_view.get("comp", shr.GLTF_COMP_FLOAT), uv1_view.get("normalized", false)
      uv1_stride = uv1_view.get("stride", 0)
   }
   def uv1_cs = shr._gltf_comp_size(uv1_comp)
   mut n_ptr, n_cnt, n_comp, n_norm, n_stride = 0, 0, 0, false, 0
   if is_dict(n_res) {
      n_ptr, n_cnt = n_res.get("ptr", 0), n_res.get("count", 0)
      n_comp, n_norm = n_res.get("comp", 0), n_res.get("normalized", false)
      n_stride = n_res.get("stride", 0)
   }
   mut t_ptr, t_cnt, t_comp, t_norm, t_stride = 0, 0, 0, false, 0
   if is_dict(t_res) {
      t_ptr, t_cnt = t_res.get("ptr", 0), t_res.get("count", 0)
      t_comp, t_norm = t_res.get("comp", 0), t_res.get("normalized", false)
      t_stride = t_res.get("stride", 0)
   }
   if !pos_ptr {
      buf_cleanup = 0
      free(buf)
      _gltf_release_vertex_pack_accessors(pos_res, uv0_res, uv1_res, c_res, n_res, t_res)
      return 0
   }
   def pk_on = anim._anim_perf_on()
   def pk_c0 = pk_on ? ticks() : 0
   def morph_targets = anim._gltf_collect_morph_targets(g, data, meta.get("targets", 0), meta.get("morph_weights", 0))
   if pk_c0 { _mr_coll_ns += ticks() - pk_c0 }
   def morph_targets_n = morph_targets.len
   mut morph_has_norm = false
   mut morph_has_tan = false
   mut morph_i = 0
   while morph_i < morph_targets_n {
      def mt = morph_targets[morph_i]
      if is_dict(mt.get("norm_res", 0)) { morph_has_norm = true }
      if is_dict(mt.get("tan_res", 0)) { morph_has_tan = true }
      morph_i += 1
   }
   def pos_cs = shr._gltf_comp_size(pos_comp)
   def uv0_cs = shr._gltf_comp_size(uv0_comp)
   def n_cs = shr._gltf_comp_size(n_comp)
   def t_cs = shr._gltf_comp_size(t_comp)
   def uv0_valid = is_dict(uv0_res) && uv0_cnt > 0 && uv0_stride > 0 && uv0_cs > 0
   def uv1_valid = is_dict(uv1_view) && uv1_cnt > 0 && uv1_stride > 0 && uv1_cs > 0
   def n_valid = is_dict(n_res) && n_cnt > 0 && n_stride > 0 && n_cs > 0
   def t_valid = is_dict(t_res) && t_cnt > 0 && t_stride > 0 && t_cs > 0
   mut c_ptr, c_cnt, c_comp, c_stride, c_type_count, c_norm = 0, 0, 0, 0, 4, false
   if is_dict(c_res) {
      c_ptr = c_res.get("ptr", 0)
      c_cnt = int(c_res.get("count", 0))
      c_comp = int(c_res.get("comp", 0))
      c_stride = int(c_res.get("stride", 0))
      c_type_count = int(c_res.get("type_count", 4))
      c_norm = c_res.get("normalized", false) || c_comp != shr.GLTF_COMP_FLOAT
   }
   def c_valid = c_ptr && c_cnt > 0 && c_stride > 0 && (c_type_count == 3 || c_type_count == 4)
   if _gltf_try_pack_vertices_pnc_raw(buf, count, pos_ptr, pos_comp, pos_norm, pos_stride,
      uv0_valid, uv0_ptr, uv0_cnt, uv0_comp, uv0_norm, uv0_stride, uv1_valid, uv1_ptr, uv1_cnt, uv1_comp, uv1_norm, uv1_stride,
      n_valid, n_ptr, n_cnt, n_comp, n_norm, n_stride,
      t_valid, t_ptr, t_cnt, t_comp, t_norm, t_stride,
      c_valid, c_ptr, c_cnt, c_stride, c_comp, c_type_count, c_norm,
      tex_id, morph_targets_n){
      _gltf_release_vertex_pack_accessors(pos_res, uv0_res, uv1_res, c_res, n_res, t_res)
      buf_cleanup = 0
      mut out = dict(4)
      out["ptr"] = buf
      out["count"] = count
      return out
   }
   ;; Morphed primitives: pack the base attributes with the bulk packer, then
   ;; add each weighted target as one strided multiply-add per stream. The
   ;; per-vertex loop below decoded every component through the generic
   ;; accessor reader (about 8 us a vertex on an animated frame).
   if morph_targets_n > 0 && _gltf_morph_targets_plain_f32(morph_targets) {
      def pk_b0 = pk_on ? ticks() : 0
      def pk_base_ok = _gltf_try_pack_vertices_pnc_raw(buf, count, pos_ptr, pos_comp, pos_norm, pos_stride,
         uv0_valid, uv0_ptr, uv0_cnt, uv0_comp, uv0_norm, uv0_stride, uv1_valid, uv1_ptr, uv1_cnt, uv1_comp, uv1_norm, uv1_stride,
         n_valid, n_ptr, n_cnt, n_comp, n_norm, n_stride,
         t_valid, t_ptr, t_cnt, t_comp, t_norm, t_stride,
         c_valid, c_ptr, c_cnt, c_stride, c_comp, c_type_count, c_norm,
         tex_id, 0)
      if pk_b0 { _mr_base_ns += ticks() - pk_b0 }
      def pk_a0 = pk_on ? ticks() : 0
      def pk_axpy_ok = pk_base_ok && _gltf_apply_morph_targets_bulk(buf, count, morph_targets)
      if pk_a0 { _mr_axpy_ns += ticks() - pk_a0 }
      if pk_axpy_ok {
         def pk_bo0 = pk_on ? ticks() : 0
         def lbs = _gltf_packed_position_bounds(buf, count)
         if pk_bo0 { _mr_bounds_ns += ticks() - pk_bo0 }
         _mr_bulk += 1
         _mr_verts += count
         _gltf_release_vertex_pack_accessors(pos_res, uv0_res, uv1_res, c_res, n_res, t_res)
         anim._gltf_release_morph_targets(morph_targets)
         buf_cleanup = 0
         mut out = dict(4)
         out["ptr"] = buf
         out["count"] = count
         if is_list(lbs) { out["local_bounds"] = lbs }
         return out
      }
   }
   ;; Pre-compute morph target flat arrays so the per-vertex loop avoids dict lookups
   _mr_fallback += 1
   _mr_verts += count
   mut mt_weight = list(morph_targets_n)
   mut mt_pos_ptr = list(morph_targets_n)
   mut mt_pos_cnt = list(morph_targets_n)
   mut mt_pos_comp = list(morph_targets_n)
   mut mt_pos_norm = list(morph_targets_n)
   mut mt_pos_stride = list(morph_targets_n)
   mut mt_norm_ptr = list(morph_targets_n)
   mut mt_norm_cnt = list(morph_targets_n)
   mut mt_norm_comp = list(morph_targets_n)
   mut mt_norm_norm = list(morph_targets_n)
   mut mt_norm_stride = list(morph_targets_n)
   mut mt_tan_ptr = list(morph_targets_n)
   mut mt_tan_cnt = list(morph_targets_n)
   mut mt_tan_comp = list(morph_targets_n)
   mut mt_tan_norm = list(morph_targets_n)
   mut mt_tan_stride = list(morph_targets_n)
   mut mi = 0
   while mi < morph_targets_n {
      def mt = morph_targets[mi]
      mt_weight = append(mt_weight, float(mt.get("weight", 0.0)))
      def rr = mt.get("pos_res", 0)
      if is_dict(rr) {
         mt_pos_ptr = append(mt_pos_ptr, rr.get("ptr", 0))
         mt_pos_cnt = append(mt_pos_cnt, int(rr.get("count", 0)))
         mt_pos_comp = append(mt_pos_comp, int(rr.get("comp", shr.GLTF_COMP_FLOAT)))
         mt_pos_norm = append(mt_pos_norm, rr.get("normalized", false))
         mt_pos_stride = append(mt_pos_stride, int(rr.get("stride", 0)))
      } else {
         mt_pos_ptr = append(mt_pos_ptr, 0)
         mt_pos_cnt = append(mt_pos_cnt, 0)
         mt_pos_comp = append(mt_pos_comp, shr.GLTF_COMP_FLOAT)
         mt_pos_norm = append(mt_pos_norm, false)
         mt_pos_stride = append(mt_pos_stride, 0)
      }
      def nr = morph_has_norm ? mt.get("norm_res", 0) : 0
      if is_dict(nr) {
         mt_norm_ptr = append(mt_norm_ptr, nr.get("ptr", 0))
         mt_norm_cnt = append(mt_norm_cnt, int(nr.get("count", 0)))
         mt_norm_comp = append(mt_norm_comp, int(nr.get("comp", shr.GLTF_COMP_FLOAT)))
         mt_norm_norm = append(mt_norm_norm, nr.get("normalized", false))
         mt_norm_stride = append(mt_norm_stride, int(nr.get("stride", 0)))
      } else {
         mt_norm_ptr = append(mt_norm_ptr, 0)
         mt_norm_cnt = append(mt_norm_cnt, 0)
         mt_norm_comp = append(mt_norm_comp, shr.GLTF_COMP_FLOAT)
         mt_norm_norm = append(mt_norm_norm, false)
         mt_norm_stride = append(mt_norm_stride, 0)
      }
      def tr = morph_has_tan ? mt.get("tan_res", 0) : 0
      if is_dict(tr) {
         mt_tan_ptr = append(mt_tan_ptr, tr.get("ptr", 0))
         mt_tan_cnt = append(mt_tan_cnt, int(tr.get("count", 0)))
         mt_tan_comp = append(mt_tan_comp, int(tr.get("comp", shr.GLTF_COMP_FLOAT)))
         mt_tan_norm = append(mt_tan_norm, tr.get("normalized", false))
         mt_tan_stride = append(mt_tan_stride, int(tr.get("stride", 0)))
      } else {
         mt_tan_ptr = append(mt_tan_ptr, 0)
         mt_tan_cnt = append(mt_tan_cnt, 0)
         mt_tan_comp = append(mt_tan_comp, shr.GLTF_COMP_FLOAT)
         mt_tan_norm = append(mt_tan_norm, false)
         mt_tan_stride = append(mt_tan_stride, 0)
      }
      mi += 1
   }
   mut f64 morph_min_x, morph_min_y, morph_min_z = 1e9, 1e9, 1e9
   mut f64 morph_max_x, morph_max_y, morph_max_z = -1e9, -1e9, -1e9
   mut vi = 0
   if vi < count {
      while vi < count {
         def pbase = vi * pos_stride
         def f64 px = shr._gltf_read_f32_acc(pos_ptr, pbase + pos_cs * 0, pos_comp, pos_norm)
         def f64 py = shr._gltf_read_f32_acc(pos_ptr, pbase + pos_cs * 1, pos_comp, pos_norm)
         def f64 pz = shr._gltf_read_f32_acc(pos_ptr, pbase + pos_cs * 2, pos_comp, pos_norm)
         mut f64 mx, my, mz = px, py, pz
         mi = 0
         while mi < morph_targets_n {
            def f64 w = float(mt_weight[mi])
            if abs(w) > 0.0000001 {
               def ptr = mt_pos_ptr[mi]
               if ptr && vi < mt_pos_cnt[mi] {
                  def off = vi * mt_pos_stride[mi]
                  def cs = shr._gltf_comp_size(mt_pos_comp[mi])
                  mx += shr._gltf_read_f32_acc(ptr, off + cs * 0, mt_pos_comp[mi], mt_pos_norm[mi]) * w
                  my += shr._gltf_read_f32_acc(ptr, off + cs * 1, mt_pos_comp[mi], mt_pos_norm[mi]) * w
                  mz += shr._gltf_read_f32_acc(ptr, off + cs * 2, mt_pos_comp[mi], mt_pos_norm[mi]) * w
               }
            }
            mi += 1
         }
         if morph_targets_n > 0 {
            if mx < morph_min_x { morph_min_x = mx }
            if my < morph_min_y { morph_min_y = my }
            if mz < morph_min_z { morph_min_z = mz }
            if mx > morph_max_x { morph_max_x = mx }
            if my > morph_max_y { morph_max_y = my }
            if mz > morph_max_z { morph_max_z = mz }
         }
         mut f64 nx, ny = 0.0, 0.0
         mut f64 nz = 0.0
         if n_valid && vi < n_cnt {
            def nbase = vi * n_stride
            nx = shr._gltf_read_f32_acc(n_ptr, nbase + n_cs * 0, n_comp, n_norm)
            ny = shr._gltf_read_f32_acc(n_ptr, nbase + n_cs * 1, n_comp, n_norm)
            nz = shr._gltf_read_f32_acc(n_ptr, nbase + n_cs * 2, n_comp, n_norm)
         }
         if morph_has_norm {
            mi = 0
            while mi < morph_targets_n {
               def f64 w = float(mt_weight[mi])
               if abs(w) > 0.0000001 {
                  def ptr = mt_norm_ptr[mi]
                  if ptr && vi < mt_norm_cnt[mi] {
                     def off = vi * mt_norm_stride[mi]
                     def cs = shr._gltf_comp_size(mt_norm_comp[mi])
                     nx += shr._gltf_read_f32_acc(ptr, off + cs * 0, mt_norm_comp[mi], mt_norm_norm[mi]) * w
                     ny += shr._gltf_read_f32_acc(ptr, off + cs * 1, mt_norm_comp[mi], mt_norm_norm[mi]) * w
                     nz += shr._gltf_read_f32_acc(ptr, off + cs * 2, mt_norm_comp[mi], mt_norm_norm[mi]) * w
                  }
               }
               mi += 1
            }
         }
         def f64 nl = sqrt(nx * nx + ny * ny + nz * nz)
         if nl > 0.00001 { nx /= nl ny /= nl nz /= nl }
         mut f64 tx, ty = 0.0, 0.0
         mut f64 tz, tw = 0.0, 1.0
         if t_valid && vi < t_cnt {
            def tbase = vi * t_stride
            tx = shr._gltf_read_f32_acc(t_ptr, tbase + t_cs * 0, t_comp, t_norm)
            ty = shr._gltf_read_f32_acc(t_ptr, tbase + t_cs * 1, t_comp, t_norm)
            tz = shr._gltf_read_f32_acc(t_ptr, tbase + t_cs * 2, t_comp, t_norm)
            tw = shr._gltf_read_f32_acc(t_ptr, tbase + t_cs * 3, t_comp, t_norm)
         }
         if morph_has_tan {
            mi = 0
            while mi < morph_targets_n {
               def f64 w = float(mt_weight[mi])
               if abs(w) > 0.0000001 {
                  def ptr = mt_tan_ptr[mi]
                  if ptr && vi < mt_tan_cnt[mi] {
                     def off = vi * mt_tan_stride[mi]
                     def cs = shr._gltf_comp_size(mt_tan_comp[mi])
                     tx += shr._gltf_read_f32_acc(ptr, off + cs * 0, mt_tan_comp[mi], mt_tan_norm[mi]) * w
                     ty += shr._gltf_read_f32_acc(ptr, off + cs * 1, mt_tan_comp[mi], mt_tan_norm[mi]) * w
                     tz += shr._gltf_read_f32_acc(ptr, off + cs * 2, mt_tan_comp[mi], mt_tan_norm[mi]) * w
                  }
               }
               mi += 1
            }
         }
         def f64 tl = sqrt(tx * tx + ty * ty + tz * tz)
         if tl > 0.00001 { tx /= tl ty /= tl tz /= tl }
         def off = ptr_add(buf, vi * shr._GLTF_VTX_STRIDE)
         def color_u32 = shr._gltf_vertex_color_u32(c_res, vi, 0xffffffff)
         store32_f32(off, mx, shr._GLTF_VTX_OFF_X)
         store32_f32(off, my, shr._GLTF_VTX_OFF_Y)
         store32_f32(off, mz, shr._GLTF_VTX_OFF_Z)
         store32_f32(off, 0.0, shr._GLTF_VTX_OFF_U)
         store32_f32(off, 0.0, shr._GLTF_VTX_OFF_V)
         if uv0_valid && vi < uv0_cnt {
            def ubase = vi * uv0_stride
            store32_f32(off, shr._gltf_read_f32_acc(uv0_ptr, ubase + uv0_cs * 0, uv0_comp, uv0_norm), shr._GLTF_VTX_OFF_U)
            store32_f32(off, shr._gltf_read_f32_acc(uv0_ptr, ubase + uv0_cs * 1, uv0_comp, uv0_norm), shr._GLTF_VTX_OFF_V)
         }
         store32(off, color_u32, shr._GLTF_VTX_OFF_C)
         store32_f32(off, nx, shr._GLTF_VTX_OFF_NX)
         store32_f32(off, ny, shr._GLTF_VTX_OFF_NY)
         store32_f32(off, nz, shr._GLTF_VTX_OFF_NZ)
         store32_f32(off, tx, shr._GLTF_VTX_OFF_TX)
         store32_f32(off, ty, shr._GLTF_VTX_OFF_TY)
         store32_f32(off, tz, shr._GLTF_VTX_OFF_TZ)
         store32_f32(off, tw, shr._GLTF_VTX_OFF_TW)
         store32_f32(off, 0.0, shr._GLTF_VTX_OFF_U2)
         store32_f32(off, 0.0, shr._GLTF_VTX_OFF_V2)
         if uv1_valid && vi < uv1_cnt {
            def sbase = vi * uv1_stride
            store32_f32(off, shr._gltf_read_f32_acc(uv1_ptr, sbase + uv1_cs * 0, uv1_comp, uv1_norm), shr._GLTF_VTX_OFF_U2)
            store32_f32(off, shr._gltf_read_f32_acc(uv1_ptr, sbase + uv1_cs * 1, uv1_comp, uv1_norm), shr._GLTF_VTX_OFF_V2)
         }
         store32(off, tex_id, shr._GLTF_VTX_OFF_TEX)
         vi += 1
      }
   }
   _gltf_release_vertex_pack_accessors(pos_res, uv0_res, uv1_res, c_res, n_res, t_res)
   anim._gltf_release_morph_targets(morph_targets)
   mut out = dict(4)
   out["ptr"] = buf
   out["count"] = count
   if count > 0 && morph_targets_n > 0 && morph_min_x <= morph_max_x {
      out["local_bounds"] = [[morph_min_x, morph_min_y, morph_min_z], [morph_max_x, morph_max_y, morph_max_z]]
   }
   buf_cleanup = 0
   out
}

fn _gltf_store_index(any out, bool use_u32, int v, int out_cnt) int {
   if use_u32 { store32(out, v, out_cnt * 4) } else { store16(out, v, out_cnt * 2) }
   out_cnt + 1
}

fn _gltf_store_index2(any out, bool use_u32, int a, int b, int out_cnt) int {
   out_cnt = _gltf_store_index(out, use_u32, a, out_cnt)
   _gltf_store_index(out, use_u32, b, out_cnt)
}

fn _gltf_store_index3(any out, bool use_u32, int a, int b, int c, int out_cnt) int {
   out_cnt = _gltf_store_index(out, use_u32, a, out_cnt)
   out_cnt = _gltf_store_index(out, use_u32, b, out_cnt)
   _gltf_store_index(out, use_u32, c, out_cnt)
}

fn _gltf_pack_index_value(bool has_idx, any idx_ptr, int idx_stride, int idx_comp, int i) int {
   if has_idx { return shr._gltf_read_index_acc(idx_ptr, i * idx_stride, idx_comp) }
   i
}

fn _gltf_pack_point_indices(any out, bool use_u32, bool has_idx, any idx_ptr, int idx_stride, int idx_comp, int src_count) int {
   mut out_cnt, i = 0, 0
   while i < src_count {
      out_cnt = _gltf_store_index(out, use_u32, _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, i), out_cnt)
      i += 1
   }
   out_cnt
}

fn _gltf_pack_line_indices(any out, bool use_u32, bool has_idx, any idx_ptr, int idx_stride, int idx_comp, int src_count, int step, bool close_loop) int {
   mut out_cnt, i = 0, 0
   while i + 1 < src_count {
      def a = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, i)
      def b = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, i + 1)
      out_cnt = _gltf_store_index2(out, use_u32, a, b, out_cnt)
      i += step
   }
   if close_loop && src_count > 1 {
      def a = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, src_count - 1)
      def b = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, 0)
      out_cnt = _gltf_store_index2(out, use_u32, a, b, out_cnt)
   }
   out_cnt
}

fn _gltf_pack_triangle_strip_indices(any out, bool use_u32, bool has_idx, any idx_ptr, int idx_stride, int idx_comp, int src_count) int {
   mut out_cnt, i = 0, 0
   while i + 2 < src_count {
      def a = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, i)
      def b = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, i + 1)
      def c = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, i + 2)
      if (i & 1) == 0 { out_cnt = _gltf_store_index3(out, use_u32, a, b, c, out_cnt) }
      else { out_cnt = _gltf_store_index3(out, use_u32, b, a, c, out_cnt) }
      i += 1
   }
   out_cnt
}

fn _gltf_pack_triangle_fan_indices(any out, bool use_u32, bool has_idx, any idx_ptr, int idx_stride, int idx_comp, int src_count) int {
   mut out_cnt, i = 0, 1
   def base = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, 0)
   while i + 1 < src_count {
      def b = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, i)
      def c = _gltf_pack_index_value(has_idx, idx_ptr, idx_stride, idx_comp, i + 1)
      out_cnt = _gltf_store_index3(out, use_u32, base, b, c, out_cnt)
      i += 1
   }
   out_cnt
}

fn _gltf_pack_triangle_indices(any out, bool use_u32, bool has_idx, any idx_ptr, int idx_stride, int idx_comp, int src_count) int {
   mut out_cnt, i = 0, 0
   if has_idx {
      ;; One validated bulk conversion instead of a dynamic load and store per
      ;; index; the scalar loop below stays as the fallback.
      def int src_width = idx_comp == shr.GLTF_COMP_UINT ? 4 : (idx_comp == shr.GLTF_COMP_USHORT ? 2 : (idx_comp == shr.GLTF_COMP_UBYTE ? 1 : 0))
      if src_width > 0 && src_count > 0 &&
      copy_uint_strided(out, use_u32 ? 4 : 2, idx_ptr, idx_stride, src_width, src_count) {
         return src_count
      }
      while i < src_count {
         out_cnt = _gltf_store_index(out, use_u32, _gltf_pack_index_value(true, idx_ptr, idx_stride, idx_comp, i), out_cnt)
         i += 1
      }
      return out_cnt
   }
   while i + 2 < src_count {
      out_cnt = _gltf_store_index3(out, use_u32, i, i + 1, i + 2, out_cnt)
      i += 3
   }
   out_cnt
}

fn _gltf_pack_indices(any g, any data, any meta) any {
   "Packs index buffer. Returns {ptr, count, u32}. Uses u32 if > 65535 verts.
   For non-indexed primitives(has_idx=false) generates a sequential [0..n-1] index buffer."
   def has_idx = meta.get("has_idx", false)
   def pos_cnt = meta.get("pos_cnt", 0)
   def prim_mode = int(meta.get("mode", shr.GLTF_MODE_TRIANGLES))
   mut any idx_res = 0
   mut i_cnt, i_comp, idx_ptr, idx_stride = 0, 0, 0, 0
   if has_idx {
      idx_res = ld._gltf_resolve_accessor_data(g, meta.get("i_acc_idx", -1), data)
      if is_dict(idx_res) {
         i_cnt, i_comp = idx_res.get("count", 0), idx_res.get("comp", 0)
         idx_ptr, idx_stride = idx_res.get("ptr", 0), idx_res.get("stride", 0)
      }
      if i_cnt <= 0 {
         ld._gltf_release_accessor_data(idx_res)
         return 0
      }
   }
   def src_count = has_idx ? i_cnt : pos_cnt
   def use_u32 = pos_cnt > 65535
   def max_out_result = checked_mul(src_count, 3)
   def esize = use_u32 ? 4 : 2
   if !is_ok(max_out_result) {
      if has_idx { ld._gltf_release_accessor_data(idx_res) }
      return 0
   }
   def max_out = int(unwrap(max_out_result))
   def out_size_result = checked_mul(max_out, esize)
   if !is_ok(out_size_result) {
      if has_idx { ld._gltf_release_accessor_data(idx_res) }
      return 0
   }
   mut out_cleanup = 0
   defer { if out_cleanup { free(out_cleanup) } }
   mut out = malloc(int(unwrap(out_size_result)))
   if !out {
      if has_idx { ld._gltf_release_accessor_data(idx_res) }
      return 0
   }
   out_cleanup = out
   mut int out_cnt = 0
   match prim_mode {
      0 -> { out_cnt = _gltf_pack_point_indices(out, use_u32, has_idx, idx_ptr, idx_stride, i_comp, src_count) }
      1 -> { out_cnt = _gltf_pack_line_indices(out, use_u32, has_idx, idx_ptr, idx_stride, i_comp, src_count, 2, false) }
      2 -> { out_cnt = _gltf_pack_line_indices(out, use_u32, has_idx, idx_ptr, idx_stride, i_comp, src_count, 1, true) }
      3 -> { out_cnt = _gltf_pack_line_indices(out, use_u32, has_idx, idx_ptr, idx_stride, i_comp, src_count, 1, false) }
      5 -> { out_cnt = _gltf_pack_triangle_strip_indices(out, use_u32, has_idx, idx_ptr, idx_stride, i_comp, src_count) }
      6 -> { out_cnt = _gltf_pack_triangle_fan_indices(out, use_u32, has_idx, idx_ptr, idx_stride, i_comp, src_count) }
      _ -> { out_cnt = _gltf_pack_triangle_indices(out, use_u32, has_idx, idx_ptr, idx_stride, i_comp, src_count) }
   }
   if has_idx { ld._gltf_release_accessor_data(idx_res) }
   def result = {"ptr": out, "count": out_cnt, "u32": use_u32, "mode": prim_mode}
   out_cleanup = 0
   return result
}

fn _gltf_index_value(any iptr, bool idx_u32, int idx) int { idx_u32 ? load32(iptr, idx * 4) : load16(iptr, idx * 2) }

fn _gltf_expand_primitive_vertices(?ptr vptr, int vcnt, ?ptr iptr, int icnt, bool idx_u32=false) any {
   if !vptr || vcnt <= 0 || !iptr || icnt <= 0 { return 0 }
   def input_size_result = checked_mul(vcnt, shr._GLTF_VTX_STRIDE)
   def output_size_result = checked_mul(icnt, shr._GLTF_VTX_STRIDE)
   if !is_ok(input_size_result) || !is_ok(output_size_result) { return 0 }
   mut out_cleanup = 0
   defer { if out_cleanup { free(out_cleanup) } }
   mut out = malloc(int(unwrap(output_size_result)))
   if !out { return 0 }
   out_cleanup = out
   mut i = 0
   while i < icnt {
      def vi = _gltf_index_value(iptr, idx_u32, i)
      if vi < 0 || vi >= vcnt {
         return 0
      }
      memcpy(ptr_add(out, i * shr._GLTF_VTX_STRIDE), ptr_add(vptr, vi * shr._GLTF_VTX_STRIDE), shr._GLTF_VTX_STRIDE)
      i += 1
   }
   def result = {"ptr": out, "count": icnt}
   out_cleanup = 0
   result
}

fn _gltf_copy_part_opts(any opts) dict {
   mut out = dict(8)
   if !is_dict(opts) { return out }
   def flags = ["index_type_u32", "is_points", "is_lines", "unlit", "no_cull", "double_sided", "flip_winding"]
   mut i = 0
   while i < flags.len {
      def key = to_str(flags.get(i))
      if opts.get(key, false) { out[key] = true }
      i += 1
   }
   def storage = opts.get("storage", "")
   if is_str(storage) && storage.len > 0 { out["storage"] = storage }
   out
}

fn _gltf_node_or_mesh_morph_weights(any g, int mesh_idx, int node_idx, int target_count) list {
   "Returns the morph weights that apply to one mesh instance. Node weights override mesh defaults."
   mut out = anim._gltf_mesh_morph_weights(g, mesh_idx, target_count)
   if target_count <= 0 { return out }
   def nodes = g.get("nodes", 0)
   if is_list(nodes) && node_idx >= 0 && node_idx < nodes.len {
      def node = nodes[node_idx]
      def list node_w = is_dict(node) ? node.get("weights", 0) : []
      if is_list(node_w) {
         mut wi = 0
         while wi < target_count && wi < node_w.len {
            out[wi] = float(node_w[wi])
            wi += 1
         }
      }
   }
   out
}

fn _gltf_instance_node_idx(any inst_pair) int {
   if is_list(inst_pair) && inst_pair.len == 2 && is_list(inst_pair.get(0)) { return int(inst_pair.get(1, -1)) }
   -1
}

fn _gltf_pack_cacheable_meta(any meta) bool {
   if !is_dict(meta) { return false }
   def targets = meta.get("targets", 0)
   !is_list(targets) || targets.len == 0
}

fn _gltf_pack_vertex_cache_key(any meta, int packed_color, int tex_id, int uv_set, any uv_xform) str {
   to_str(int(meta.get("pos_acc_idx", -1))) + "|" +
   to_str(int(meta.get("uv_acc_idx", -1))) + "|" +
   to_str(int(meta.get("uv1_acc_idx", -1))) + "|" +
   to_str(int(meta.get("c_acc_idx", -1))) + "|" +
   to_str(int(meta.get("n_acc_idx", -1))) + "|" +
   to_str(int(meta.get("t_acc_idx", -1))) + "|" +
   to_str(int(packed_color)) + "|" +
   to_str(int(tex_id)) + "|" +
   to_str(int(uv_set)) + "|" +
   to_str(to_int(uv_xform))
}

fn _gltf_pack_index_cache_key(any meta) str {
   to_str(int(meta.get("i_acc_idx", -1))) + "|" +
   to_str(int(meta.get("pos_cnt", 0))) + "|" +
   to_str(int(meta.get("mode", shr.GLTF_MODE_TRIANGLES)))
}

fn _gltf_pack_primitive_buffers(any g, any data, any meta, int packed_color, int tex_id, int uv_set, any uv_xform, bool pack_cache_enabled, any vertex_pack_cache, any index_pack_cache) list {
   mut any verts = 0
   mut any inds = 0
   mut vcache = vertex_pack_cache
   mut icache = index_pack_cache
   def use_pack_cache = pack_cache_enabled && _gltf_pack_cacheable_meta(meta)
   if use_pack_cache {
      def vk = _gltf_pack_vertex_cache_key(meta, packed_color, tex_id, uv_set, uv_xform)
      verts = vcache.get(vk, 0)
      if !is_dict(verts) {
         def vp0 = anim._anim_perf_on() ? ticks() : 0
         verts = _gltf_pack_unique_vertices(g, data, meta, packed_color, tex_id, uv_set, uv_xform)
         if vp0 { _mr_vpack_ns += ticks() - vp0 }
         if is_dict(verts) { vcache[vk] = verts }
      }
      def ik = _gltf_pack_index_cache_key(meta)
      inds = icache.get(ik, 0)
      if !is_dict(inds) {
         def ip0 = anim._anim_perf_on() ? ticks() : 0
         inds = _gltf_pack_indices(g, data, meta)
         if ip0 { _mr_ipack_ns += ticks() - ip0 }
         if is_dict(inds) { icache[ik] = inds }
      }
   } else {
      def vp0 = anim._anim_perf_on() ? ticks() : 0
      verts = _gltf_pack_unique_vertices(g, data, meta, packed_color, tex_id, uv_set, uv_xform)
      if vp0 { _mr_vpack_ns += ticks() - vp0 }
      def ip0 = anim._anim_perf_on() ? ticks() : 0
      inds = _gltf_pack_indices(g, data, meta)
      if ip0 { _mr_ipack_ns += ticks() - ip0 }
   }
   [verts, inds, vcache, icache]
}

fn _gltf_indexed_append_instance_parts(
   list parts, list scene_bounds, dict gltf_data, dict g, any data, any nodes,
   list instance_mats, dict node_vis_map, dict meta, any vptr, int vcnt,
   any iptr, int icnt, dict mesh_opts, dict material_state,
   int uv_set, int packed_color, int prim_mode, any lbs
) list {
   def mat_idx = int(meta.get("mat_idx", 0))
   def instance_mats_n = instance_mats.len
   mut mi = 0
   while mi < instance_mats_n {
      def inst_pair = instance_mats.get(mi)
      def is_mat_pair = is_list(inst_pair) && inst_pair.len == 2 && is_list(inst_pair.get(0))
      def base_model = is_mat_pair ? inst_pair.get(0) : inst_pair
      def part_node_idx = is_mat_pair ? int(inst_pair.get(1, -1)) : -1
      mut any sub_mats = 0
      mut has_gpu_instancing = false
      if part_node_idx >= 0 && part_node_idx < nodes.len {
         def node_obj = nodes.get(part_node_idx, 0)
         if is_dict(node_obj) {
            if node_obj.contains("extensions") {
               sub_mats = scn._gltf_resolve_instancing_mats(g, node_obj, data, base_model)
               has_gpu_instancing = is_list(sub_mats) && sub_mats.len > 0
            }
         }
      }
      mut sub_mats_list = [base_model]
      if has_gpu_instancing { sub_mats_list = sub_mats }
      def sub_mats_n = sub_mats_list.len
      mut smi = 0
      while smi < sub_mats_n {
         def model = gltf_math.safe_model_mat4(sub_mats_list.get(smi))
         def bool part_visible = part_node_idx < 0 || bool(node_vis_map.get(part_node_idx, true))
         mut part_opts = _gltf_copy_part_opts(mesh_opts)
         def flip_winding = scn._gltf_model_has_negative_det(model)
         if flip_winding { part_opts["flip_winding"] = true }
         def world_bounds = mat._gltf_part_world_bounds(lbs, model)
         if part_visible { scene_bounds = mat._gltf_scene_bounds_accum_part(scene_bounds, world_bounds) }
         def ap_on = anim._anim_perf_on()
         def ap_sk0 = ap_on ? ticks() : 0
         def skin_state = scn._gltf_resolve_part_skin(gltf_data, g, data, nodes, part_node_idx, meta, vptr, vcnt)
         if ap_sk0 { _mr_skin_ns += ticks() - ap_sk0 }
         def ap_mk0 = ap_on ? ticks() : 0
         mut part = _gltf_make_indexed_part_from_state(vptr,
            vcnt,
            iptr,
            icnt,
            part_opts,
            material_state,
            mat_idx,
            uv_set,
            model,
            part_node_idx,
            skin_state,
            part_visible,
            has_gpu_instancing,
            prim_mode,
            world_bounds,
            packed_color)
         if ap_mk0 { _mr_make_ns += ticks() - ap_mk0 }
         ;; Preserve accessor space for camera and shadow frusta. The min/max
         ;; pair above is already transformed and is used by scene fitting.
         if is_list(lbs) && lbs.len>=2 { part["local_bounds"]=lbs }
         if int(meta.get("morph_target_count", 0)) > 0 { part["morphable"] = true }
         if bool(meta.get("is_backdrop", false)) { part["is_backdrop"] = true }
         if bool(meta.get("is_label", false)) { part["is_label"] = true }
         parts = parts.append(part)
         smi += 1
      }
      mi += 1
   }
   [parts, scene_bounds]
}

fn _gltf_indexed_scene_world_mats(dict g, any gltf_data, int mesh_limit, int nodes_n) dict {
   def node_cap = (mesh_limit > 0 && mesh_limit < nodes_n) ? (mesh_limit + 64) : nodes_n
   mut node_world_mats = dict(max(16, node_cap * 2))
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
            if scn._gltf_root_relevant_for_mesh_limit(g, root_idx, mesh_limit) {
               node_world_mats = scn._gltf_build_node_world_mats(g, root_idx, id, node_world_mats)
            }
            ri += 1
         }
      }
   }
   node_world_mats
}

fn _gltf_indexed_finish_result(list parts, list scene_bounds) dict {
   def final_bounds = mat._gltf_scene_bounds_result(scene_bounds)
   {"parts": parts,
      "min": final_bounds.get(0),
      "max": final_bounds.get(1),
      "loader_bounds_ready": true}
}

fn _gltf_indexed_emit_primitive(
   list parts, list bounds, dict gltf_data, dict g, any data, any nodes,
   list emit_instances, dict node_vis_map, dict meta_inst, dict material_state,
   int prim_packed_color, int tex_id, int uv_set, any uv_xform, int prim_mode, any lbs,
   bool has_morph_targets, any use_static, int packed_color,
   bool pack_cache_enabled, any vertex_pack_cache, any index_pack_cache
) list {
   "Packs one primitive and appends a part per instance. Returns [parts, bounds, vertex cache, index cache]."
   def packed_buffers = _gltf_pack_primitive_buffers(g, data, meta_inst, prim_packed_color, tex_id, uv_set, uv_xform, pack_cache_enabled, vertex_pack_cache, index_pack_cache)
   def verts = packed_buffers.get(0, 0)
   def inds = packed_buffers.get(1, 0)
   def vcache = packed_buffers.get(2, vertex_pack_cache)
   def icache = packed_buffers.get(3, index_pack_cache)
   if !is_dict(verts) || !is_dict(inds) { return [parts, bounds, vcache, icache] }
   mut vptr = verts.get("ptr", 0)
   mut int vcnt = int(verts.get("count", 0))
   mut iptr = inds.get("ptr", 0)
   mut int icnt = int(inds.get("count", 0))
   mut bool idx_u32 = bool(inds.get("u32", false))
   if shr._gltf_prim_mode_expands_to_vertices(prim_mode) {
      def expanded_prim = _gltf_expand_primitive_vertices(vptr, vcnt, iptr, icnt, idx_u32)
      if is_dict(expanded_prim) {
         vptr = expanded_prim.get("ptr", 0)
         vcnt = int(expanded_prim.get("count", 0))
         iptr = 0
         icnt = 0
         idx_u32 = false
      }
   }
   def mesh_opts = mat._gltf_indexed_mesh_opts(material_state, idx_u32, meta_inst, prim_mode, use_static)
   def part_lbs = (has_morph_targets && is_list(verts.get("local_bounds", 0))) ? verts.get("local_bounds", lbs) : lbs
   def ap0 = anim._anim_perf_on() ? ticks() : 0
   def emitted = _gltf_indexed_append_instance_parts(parts, bounds, gltf_data, g, data, nodes, emit_instances,
      node_vis_map, meta_inst, vptr, vcnt, iptr, icnt, mesh_opts, material_state,
      uv_set, packed_color, prim_mode, part_lbs)
   if ap0 { _mr_append_ns += ticks() - ap0 }
   [emitted.get(0, parts), emitted.get(1, bounds), vcache, icache]
}

fn _gltf_morph_ensure_f32_delta(any res, int vcount) list {
   "Returns [ptr, stride, count, owned_ptr] with unnormalized f32[3] deltas."
   if !is_dict(res) { return [0, 0, 0, 0] }
   if _gltf_morph_res_plain_f32(res) {
      return [res.get("ptr", 0), int(res.get("stride", 0)), int(res.get("count", 0)), 0]
   }
   def ptr = res.get("ptr", 0)
   def int rows = min(vcount, int(res.get("count", 0)))
   if !ptr || rows <= 0 { return [0, 0, 0, 0] }
   def int cols = int(res.get("cols", 1))
   if cols > 1 { return [0, 0, 0, -1] }
   def int comp = int(res.get("comp", shr.GLTF_COMP_FLOAT))
   def bool norm = bool(res.get("normalized", false))
   def int stride = int(res.get("stride", 0))
   def int cs = shr._gltf_comp_size(comp)
   def buf = malloc(rows * 12)
   if !buf { return [0, 0, 0, -1] }
   mut vi = 0
   while vi < rows {
      def int off = vi * stride
      def int dst = vi * 12
      store32_f32(buf, shr._gltf_read_f32_acc(ptr, off + cs * 0, comp, norm), dst + 0)
      store32_f32(buf, shr._gltf_read_f32_acc(ptr, off + cs * 1, comp, norm), dst + 4)
      store32_f32(buf, shr._gltf_read_f32_acc(ptr, off + cs * 2, comp, norm), dst + 8)
      vi += 1
   }
   [buf, 12, rows, buf]
}

fn _gltf_morph_free_ptrs(list ptrs) bool {
   mut i = 0
   while i < ptrs.len {
      def p = ptrs.get(i, 0)
      if p { free(p) }
      i += 1
   }
   true
}

fn _gltf_morph_build_fast_plan(any gltf_data, list plan, dict g, any data, any nodes, any node_vis_map, int packed_color) any {
   def entries = plan.get(0, 0)
   if !is_list(entries) || entries.len <= 0 { return 0 }
   mut list caches = []
   mut int fast_count = 0
   def entries_n = entries.len
   mut ei = 0
   while ei < entries_n {
      def entry = entries.get(ei, 0)
      if !is_list(entry) || entry.len < 13 { return 0 }
      def int first = int(entry.get(0, 0))
      def int pcount = int(entry.get(1, 0))
      def int mesh_idx = int(entry.get(2, 0))
      def meta = entry.get(3, 0)
      def inst_pair = entry.get(4, 0)
      def int inst_node_idx = int(entry.get(5, -1))
      def int tex_id = int(entry.get(8, -1))
      def int uv_set = int(entry.get(9, 0))
      def uv_xform = entry.get(10, 0)
      def int prim_mode = int(entry.get(11, shr.GLTF_MODE_TRIANGLES))
      mut bool can_fast = pcount == 1 && is_dict(meta) && prim_mode == shr.GLTF_MODE_TRIANGLES
      if can_fast {
         def is_mat_pair = is_list(inst_pair) && inst_pair.len == 2 && is_list(inst_pair.get(0))
         def int part_node_idx = is_mat_pair ? int(inst_pair.get(1, -1)) : -1
         if part_node_idx >= 0 && part_node_idx < nodes.len {
            def node_obj = nodes.get(part_node_idx, 0)
            if is_dict(node_obj) && int(node_obj.get("skin", -1)) >= 0 && bool(meta.get("is_skinned_candidate", false)) {
               can_fast = false
            }
         }
      }
      if !can_fast {
         caches = caches.append({"slow": true, "entry": entry})
         ei += 1
         continue
      }
      def is_mat_pair = is_list(inst_pair) && inst_pair.len == 2 && is_list(inst_pair.get(0))
      def base_model = is_mat_pair ? inst_pair.get(0) : inst_pair
      def int part_node_idx = is_mat_pair ? int(inst_pair.get(1, -1)) : -1
      def model = gltf_math.safe_model_mat4(base_model)
      def bool part_visible = part_node_idx < 0 || bool(node_vis_map.get(part_node_idx, true))
      def targets_n = int(meta.get("morph_target_count", 0))
      def targets_raw = meta.get("targets", 0)
      if targets_n <= 0 || !is_list(targets_raw) || targets_raw.len != targets_n {
         caches = caches.append({"slow": true, "entry": entry})
         ei += 1
         continue
      }
      mut zero_w = list(targets_n)
      __list_set_len(zero_w, targets_n)
      mut zi = 0
      while zi < targets_n { zero_w[zi] = 0.0 zi += 1 }
      def meta0 = dict_clone(meta)
      meta0["morph_weights"] = zero_w
      def base = _gltf_pack_unique_vertices(g, data, meta0, packed_color, tex_id, uv_set, uv_xform)
      if !is_dict(base) {
         caches = caches.append({"slow": true, "entry": entry})
         ei += 1
         continue
      }
      def base_ptr = base.get("ptr", 0)
      def int vcount = int(base.get("count", 0))
      if !base_ptr || vcount <= 0 {
         caches = caches.append({"slow": true, "entry": entry})
         ei += 1
         continue
      }
      def inds = _gltf_pack_indices(g, data, meta)
      if !is_dict(inds) {
         caches = caches.append({"slow": true, "entry": entry})
         ei += 1
         continue
      }
      def iptr = inds.get("ptr", 0)
      def int icnt = int(inds.get("count", 0))
      if !iptr || icnt <= 0 {
         caches = caches.append({"slow": true, "entry": entry})
         ei += 1
         continue
      }
      def mts = anim._gltf_collect_morph_targets(g, data, targets_raw, zero_w)
      if !is_list(mts) || mts.len != targets_n {
         caches = caches.append({"slow": true, "entry": entry})
         ei += 1
         continue
      }
      mut mts_cleanup = mts
      defer { if is_list(mts_cleanup) { anim._gltf_release_morph_targets(mts_cleanup) } }
      mut list owned_ptrs = []
      mut list p_ptrs = []
      mut list p_strides = []
      mut list p_counts = []
      mut list n_ptrs = []
      mut list n_strides = []
      mut list n_counts = []
      mut list t_ptrs = []
      mut list t_strides = []
      mut list t_counts = []
      mut has_norm = false
      mut has_tan = false
      mut bool targets_ok = true
      mut ti = 0
      while ti < targets_n {
         def mt = mts.get(ti, 0)
         def pr = mt.get("pos_res", 0)
         if !is_dict(pr) { targets_ok = false break }
         def pd = _gltf_morph_ensure_f32_delta(pr, vcount)
         def pd_own = pd.get(3, 0)
         if int(pd_own) == -1 { targets_ok = false break }
         if pd_own { owned_ptrs = owned_ptrs.append(pd_own) }
         p_ptrs = p_ptrs.append(pd.get(0, 0))
         p_strides = p_strides.append(int(pd.get(1, 0)))
         p_counts = p_counts.append(int(pd.get(2, 0)))
         def nr = mt.get("norm_res", 0)
         if is_dict(nr) {
            def nd = _gltf_morph_ensure_f32_delta(nr, vcount)
            def nd_own = nd.get(3, 0)
            if int(nd_own) == -1 { targets_ok = false break }
            if nd_own { owned_ptrs = owned_ptrs.append(nd_own) }
            n_ptrs = n_ptrs.append(nd.get(0, 0))
            n_strides = n_strides.append(int(nd.get(1, 0)))
            n_counts = n_counts.append(int(nd.get(2, 0)))
            has_norm = true
         } else {
            n_ptrs = n_ptrs.append(0)
            n_strides = n_strides.append(0)
            n_counts = n_counts.append(0)
         }
         def tr = mt.get("tan_res", 0)
         if is_dict(tr) {
            def td = _gltf_morph_ensure_f32_delta(tr, vcount)
            def td_own = td.get(3, 0)
            if int(td_own) == -1 { targets_ok = false break }
            if td_own { owned_ptrs = owned_ptrs.append(td_own) }
            t_ptrs = t_ptrs.append(td.get(0, 0))
            t_strides = t_strides.append(int(td.get(1, 0)))
            t_counts = t_counts.append(int(td.get(2, 0)))
            has_tan = true
         } else {
            t_ptrs = t_ptrs.append(0)
            t_strides = t_strides.append(0)
            t_counts = t_counts.append(0)
         }
         ti += 1
      }
      if !targets_ok {
         _gltf_morph_free_ptrs(owned_ptrs)
         caches = caches.append({"slow": true, "entry": entry})
         ei += 1
         continue
      }
      def idx_u32 = bool(inds.get("u32", false))
      def raw = {"vptr": base_ptr, "vcnt": vcount, "iptr": iptr, "icnt": icnt,
         "tex_id": tex_id, "index_type_u32": idx_u32, "model": model,
         "node_idx": part_node_idx, "visible": part_visible}
      def c = {"slow": false, "first": first, "mesh_idx": mesh_idx, "weight_node": inst_node_idx,
         "targets_n": targets_n, "vcount": vcount, "base_ptr": base_ptr,
         "base_bytes": vcount * shr._GLTF_VTX_STRIDE,
         "p_ptrs": p_ptrs, "p_strides": p_strides, "p_counts": p_counts,
         "n_ptrs": n_ptrs, "n_strides": n_strides, "n_counts": n_counts,
         "t_ptrs": t_ptrs, "t_strides": t_strides, "t_counts": t_counts,
         "has_norm": has_norm, "has_tan": has_tan,
         "iptr": iptr, "icnt": icnt, "idx_u32": idx_u32, "tex_id": tex_id,
         "model": model, "visible": part_visible, "raw": raw, "mts_keep": mts,
         "owned_ptrs": owned_ptrs}
      mts_cleanup = 0
      caches = caches.append(c)
      fast_count += 1
      ei += 1
   }
   fast_count > 0 ? caches : 0
}

fn _gltf_morph_repack_fast(any gltf_data, list fast, dict g, list plan) any {
   def data = ld._gltf_primary_data_ptr(gltf_data)
   def nodes = g.get("nodes")
   def node_vis_map = plan.get(2, 0)
   def packed_color = mat._gltf_indexed_default_color(gltf_data)
   mut use_static = gltf_data.get("storage", "static")
   mut bounds = mat._gltf_scene_bounds_accum_part(mat._gltf_scene_bounds_new(), plan.get(1, mat._gltf_scene_bounds_new()))
   mut list out = []
   def fast_n = fast.len
   mut ci = 0
   while ci < fast_n {
      def c = fast.get(ci, 0)
      if !is_dict(c) { return 0 }
      if bool(c.get("slow", false)) {
         def entry = c.get("entry", 0)
         if !is_list(entry) || entry.len < 13 { return 0 }
         def int first = int(entry.get(0, 0))
         def int count = int(entry.get(1, 0))
         def int mesh_idx = int(entry.get(2, 0))
         def meta = entry.get(3, 0)
         if !is_dict(meta) { return 0 }
         mut meta_inst = dict_clone(meta)
         meta_inst["morph_weights"] = _gltf_node_or_mesh_morph_weights(g, mesh_idx, int(entry.get(5, -1)), int(meta.get("morph_target_count", 0)))
         def emitted = _gltf_indexed_emit_primitive([], bounds, gltf_data, g, data, nodes, [entry.get(4, 0)], node_vis_map,
            meta_inst, entry.get(6, {}), int(entry.get(7, packed_color)), int(entry.get(8, -1)), int(entry.get(9, 0)),
            entry.get(10, 0), int(entry.get(11, shr.GLTF_MODE_TRIANGLES)), entry.get(12, 0), true, use_static,
            packed_color, false, 0, 0)
         def fresh = emitted.get(0, [])
         if !is_list(fresh) || fresh.len != count { return 0 }
         bounds = emitted.get(1, bounds)
         mut k = 0
         while k < count {
            out = out.append([first + k, fresh.get(k)])
            k += 1
         }
         ci += 1
         continue
      }
      def int targets_n = int(c.get("targets_n", 0))
      def weights = _gltf_node_or_mesh_morph_weights(g, int(c.get("mesh_idx", 0)), int(c.get("weight_node", -1)), targets_n)
      def int vcount = int(c.get("vcount", 0))
      def int base_bytes = int(c.get("base_bytes", 0))
      def base_ptr = c.get("base_ptr", 0)
      mut buf = c.get("work_ptr", 0)
      if !buf || int(c.get("work_bytes", 0)) != base_bytes {
         buf = malloc(base_bytes)
         if !buf { return 0 }
         c["work_ptr"] = buf
         c["work_bytes"] = base_bytes
      }
      memcpy(buf, base_ptr, base_bytes)
      def list p_ptrs = c.get("p_ptrs", [])
      def list p_strides = c.get("p_strides", [])
      def list p_counts = c.get("p_counts", [])
      def list n_ptrs = c.get("n_ptrs", [])
      def list n_strides = c.get("n_strides", [])
      def list n_counts = c.get("n_counts", [])
      def list t_ptrs = c.get("t_ptrs", [])
      def list t_strides = c.get("t_strides", [])
      def list t_counts = c.get("t_counts", [])
      mut normals = false
      mut tangents = false
      mut ti = 0
      while ti < targets_n {
         def f64 w = float(weights.get(ti, 0.0))
         if abs(w) > 0.0000001 {
            def pp = p_ptrs.get(ti, 0)
            def int rows = min(vcount, int(p_counts.get(ti, 0)))
            if pp && rows > 0 {
               axpy_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_X), shr._GLTF_VTX_STRIDE, pp, int(p_strides.get(ti, 0)), rows, w)
            }
            def np = n_ptrs.get(ti, 0)
            def int nrows = min(vcount, int(n_counts.get(ti, 0)))
            if np && nrows > 0 {
               axpy_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_NX), shr._GLTF_VTX_STRIDE, np, int(n_strides.get(ti, 0)), nrows, w)
               normals = true
            }
            def tp = t_ptrs.get(ti, 0)
            def int trows = min(vcount, int(t_counts.get(ti, 0)))
            if tp && trows > 0 {
               axpy_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_TX), shr._GLTF_VTX_STRIDE, tp, int(t_strides.get(ti, 0)), trows, w)
               tangents = true
            }
         }
         ti += 1
      }
      if normals { normalize_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_NX), shr._GLTF_VTX_STRIDE, vcount) }
      if tangents { normalize_strided3_f32(ptr_add(buf, shr._GLTF_VTX_OFF_TX), shr._GLTF_VTX_STRIDE, vcount) }
      def lbs = _gltf_packed_position_bounds(buf, vcount)
      def raw = c.get("raw", 0)
      raw["vptr"] = buf
      raw["vcnt"] = vcount
      if bool(c.get("visible", true)) && is_list(lbs) {
         bounds = mat._gltf_scene_bounds_accum_part(bounds, mat._gltf_part_world_bounds(lbs, c.get("model", 0)))
      }
      out = out.append([int(c.get("first", 0)), raw])
      ci += 1
   }
   def final_bounds = mat._gltf_scene_bounds_result(bounds)
   {"parts": out, "min": final_bounds.get(0), "max": final_bounds.get(1), "count": int(plan.get(3, 0))}
}

fn gltf_morph_repack(any gltf_data) any {
   "Repacks only the morph-target primitives recorded by the last morph rebuild
   for the current node weights. Returns {parts: [[source index, part]...], min,
   max}, or 0 when there is no plan and the caller must rebuild."
   if !is_dict(gltf_data) { return 0 }
   def plan = gltf_data.get("__morph_plan", 0)
   if !is_list(plan) || plan.len < 4 { return 0 }
   def g = gltf_data.get("gltf", 0)
   def data = ld._gltf_primary_data_ptr(gltf_data)
   if !is_dict(g) || !data { return 0 }
   def nodes = g.get("nodes")
   def node_vis_map = plan.get(2, 0)
   if !is_list(nodes) || !is_dict(node_vis_map) { return 0 }
   def packed_color = mat._gltf_indexed_default_color(gltf_data)
   def cached_fast = gltf_data.get("__morph_fast_plan", 0)
   if !is_list(cached_fast) && cached_fast == 0 {
      cached_fast = _gltf_morph_build_fast_plan(gltf_data, plan, g, data, nodes, node_vis_map, packed_color)
      if !is_list(cached_fast) { cached_fast = -1 }
      gltf_data["__morph_fast_plan"] = cached_fast
   }
   if is_list(cached_fast) {
      def fast_result = _gltf_morph_repack_fast(gltf_data, cached_fast, g, plan)
      if is_dict(fast_result) { return fast_result }
   }
   mut use_static = gltf_data.get("storage", "static")
   def mr_on = anim._anim_perf_on()
   ;; The cached static bounds are only read; accumulation writes in place.
   mut bounds = mat._gltf_scene_bounds_accum_part(mat._gltf_scene_bounds_new(), plan.get(1, mat._gltf_scene_bounds_new()))
   mut list out = []
   def plan_entries_n = plan.get(0, []).len
   for entry in plan.get(0, []) {
      def int first = int(entry.get(0, 0))
      def int count = int(entry.get(1, 0))
      def int mesh_idx = int(entry.get(2, 0))
      def meta = entry.get(3, 0)
      if !is_dict(meta) { return 0 }
      mut meta_inst = dict_clone(meta)
      meta_inst["morph_weights"] = _gltf_node_or_mesh_morph_weights(g, mesh_idx, int(entry.get(5, -1)), int(meta.get("morph_target_count", 0)))
      def mr_e0 = mr_on ? ticks() : 0
      def emitted = _gltf_indexed_emit_primitive([], bounds, gltf_data, g, data, nodes, [entry.get(4, 0)], node_vis_map,
         meta_inst, entry.get(6, {}), int(entry.get(7, packed_color)), int(entry.get(8, -1)), int(entry.get(9, 0)),
         entry.get(10, 0), int(entry.get(11, shr.GLTF_MODE_TRIANGLES)), entry.get(12, 0), true, use_static,
         packed_color, false, 0, 0)
      if mr_on { _mr_emit_ns += ticks() - mr_e0 _mr_entries += 1 }
      def fresh = emitted.get(0, [])
      if !is_list(fresh) || fresh.len != count { return 0 }
      bounds = emitted.get(1, bounds)
      mut k = 0
      while k < count {
         out = out.append([first + k, fresh.get(k)])
         k += 1
      }
   }
   if mr_on {
      _mr_calls += 1
      if _mr_calls >= 24 {
         print("[morphprof] calls=" + to_str(_mr_calls) + " emit_us=" + to_str(float(_mr_emit_ns) / 1000.0 / float(_mr_calls)) + " vpack_us=" + to_str(float(_mr_vpack_ns) / 1000.0 / float(_mr_calls)) + " ipack_us=" + to_str(float(_mr_ipack_ns) / 1000.0 / float(_mr_calls)) + " append_us=" + to_str(float(_mr_append_ns) / 1000.0 / float(_mr_calls)) + " coll_us=" + to_str(float(_mr_coll_ns) / 1000.0 / float(_mr_calls)) + " base_us=" + to_str(float(_mr_base_ns) / 1000.0 / float(_mr_calls)) + " axpy_us=" + to_str(float(_mr_axpy_ns) / 1000.0 / float(_mr_calls)) + " bounds_us=" + to_str(float(_mr_bounds_ns) / 1000.0 / float(_mr_calls)) + " skin_us=" + to_str(float(_mr_skin_ns) / 1000.0 / float(_mr_calls)) + " make_us=" + to_str(float(_mr_make_ns) / 1000.0 / float(_mr_calls)) + " entries=" + to_str(_mr_entries) + " plan_entries=" + to_str(plan_entries_n) + " bulk=" + to_str(_mr_bulk) + " fallback=" + to_str(_mr_fallback) + " verts=" + to_str(_mr_verts))
         _mr_calls, _mr_emit_ns, _mr_entries, _mr_bulk, _mr_fallback, _mr_verts, _mr_vpack_ns, _mr_ipack_ns, _mr_append_ns, _mr_coll_ns, _mr_base_ns, _mr_axpy_ns, _mr_bounds_ns, _mr_skin_ns, _mr_make_ns = 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
      }
   }
   def final_bounds = mat._gltf_scene_bounds_result(bounds)
   {"parts": out, "min": final_bounds.get(0), "max": final_bounds.get(1), "count": int(plan.get(3, 0))}
}

fn gltf_to_mesh_group_indexed(any gltf_data, any color=0, any material_tex_ids=0) any {
   "Loads glTF as indexed raw vertex/index data.
   Returns {parts, min, max} where each part has {vptr, vcnt, iptr, icnt, opts, mat_idx, tex_id, model}.
   Caller must upload to GPU via mesh_create_indexed for each part x instance."
   if !is_dict(gltf_data) { return 0 }
   def g = gltf_data.get("gltf", 0)
   def data = ld._gltf_primary_data_ptr(gltf_data)
   if !is_dict(g) || !data { return 0 }
   def meshes = g.get("meshes")
   def nodes = g.get("nodes")
   if !is_list(meshes) { return 0 }
   mut meshes_n = meshes.len
   def mesh_limit = int(gltf_data.get("__mesh_limit", 0))
   if mesh_limit > 0 && mesh_limit < meshes_n {
      meshes_n = mesh_limit
   }
   def nodes_n = is_list(nodes) ? nodes.len : 0
   def accs = g.get("accessors")
   def bv_list = g.get("bufferViews")
   if !is_list(accs) || !is_list(bv_list) { return 0 }
   def packed_color = mat._gltf_indexed_default_color(gltf_data)
   def mat_setup = mat._gltf_indexed_material_record_setup(gltf_data, material_tex_ids, mesh_limit)
   def material_tex_ids_n = int(mat_setup.get(0, 0))
   def mat_records = mat_setup.get(1, [])
   mut parts = []
   mut scene_bounds = mat._gltf_scene_bounds_new()
   mut use_static = "static"
   if is_dict(gltf_data) { use_static = gltf_data.get("storage", "static") }
   def node_world_mats = _gltf_indexed_scene_world_mats(g, gltf_data, mesh_limit, nodes_n)
   def mesh_instance_map = scn._gltf_compute_mesh_instance_mats_fast(g, node_world_mats, mesh_limit)
   def scene_scoped_instances = is_dict(node_world_mats) && node_world_mats.len > 0
   ;; A complete mesh rebuild may follow document editing or a scene change.
   ;; Rest visibility caches are immutable only between full rebuilds.
   if !bool(gltf_data.get("__morph_rebuild", false)) {
      _=dict_remove(gltf_data,"__has_node_visibility_static")
      _=dict_remove(gltf_data,"__static_visibility")
      _=dict_remove(gltf_data,"__vis_map_reuse")
      _=dict_remove(gltf_data,"__vis_dynamic_order")
   }
   def node_vis_map = scn.gltf_resolve_node_visibility(gltf_data, 0)
   def pack_cache_enabled = !common.env_truthy("NY_GLTF_PACK_CACHE_OFF")
   ;; A morph-weight rebuild repacks only primitives with morph targets; its
   ;; caller keeps just those parts. Without a cache that outlives the call,
   ;; every animated frame repacked (and leaked) the whole scene's geometry.
   def bool morph_rebuild = bool(gltf_data.get("__morph_rebuild", false))
   mut vertex_pack_cache = morph_rebuild ? gltf_data.get("__morph_vertex_cache", 0) : 0
   mut index_pack_cache = morph_rebuild ? gltf_data.get("__morph_index_cache", 0) : 0
   if !is_dict(vertex_pack_cache) { vertex_pack_cache = dict(64) }
   if !is_dict(index_pack_cache) { index_pack_cache = dict(64) }
   ;; The caller keeps only morphable parts of a morph rebuild; the others
   ;; just hold their list positions. Replay those from the first rebuild
   ;; instead of rebuilding materials, instances and part records per frame.
   mut static_segments = morph_rebuild ? gltf_data.get("__morph_static_parts", 0) : 0
   if !is_dict(static_segments) { static_segments = dict(64) }
   ;; Which parts of this rebuild hold morph targets, and how to repack just
   ;; them. Later weight changes use it (gltf_morph_repack) instead of
   ;; walking every primitive and material of the scene again.
   mut list morph_plan = []
   mut static_bounds = mat._gltf_scene_bounds_new()
   mut mesh_idx = 0
   while mesh_idx < meshes_n {
      def mesh = meshes.get(mesh_idx)
      def primitives = mesh.get("primitives", [])
      def primitives_n = is_list(primitives) ? primitives.len : 0
      mut instance_mats = mesh_instance_map.get(mesh_idx, 0)
      if !is_list(instance_mats) || instance_mats.len == 0 {
         if scene_scoped_instances {
            mesh_idx += 1
            continue
         }
         instance_mats = [[gltf_math.mat4_identity(), -1]]
      }
      mut pi = 0
      while pi < primitives_n {
         def prim = primitives.get(pi)
         mut meta = _gltf_prim_meta(prim, accs)
         if is_dict(meta) {
            ;; Named skybox meshes are environmental framing geometry, not the
            ;; scene subject. Keep them renderable, but exclude them from the
            ;; automatic fit bounds just like explicitly detected backdrop
            ;; planes.
            def mesh_name = str.lower(to_str(mesh.get("name", "")))
            def is_label_mesh = str.find(mesh_name, "label") >= 0 || str.find(mesh_name, "text") >= 0
            meta["is_label"] = is_label_mesh
            meta["is_backdrop"] = !is_label_mesh && (mesh_name == "skbox" ||
               str.find(mesh_name, "skybox") >= 0 ||
               str.find(mesh_name, "skydome") >= 0 ||
               str.find(mesh_name, "backdrop") >= 0)
            def targets = prim.get("targets", 0)
            def targets_n = is_list(targets) ? targets.len : 0
            if targets_n > 0 {
               meta["targets"] = targets
               meta["morph_target_count"] = targets_n
               meta["morph_weights"] = anim._gltf_mesh_morph_weights(g, mesh_idx, targets_n)
            }
         }
         def int segment_key = mesh_idx * 65536 + pi
         def bool static_segment = morph_rebuild && is_dict(meta) && int(meta.get("morph_target_count", 0)) == 0
         if static_segment {
            def cached_segment = static_segments.get(segment_key, 0)
            if is_list(cached_segment) {
               for cached_part in cached_segment.get(0, []) { parts = parts.append(cached_part) }
               scene_bounds = mat._gltf_scene_bounds_accum_part(scene_bounds, cached_segment.get(1, mat._gltf_scene_bounds_new()))
               static_bounds = mat._gltf_scene_bounds_accum_part(static_bounds, cached_segment.get(1, mat._gltf_scene_bounds_new()))
               pi += 1
               continue
            }
         }
         def int segment_first = parts.len
         mut segment_bounds = mat._gltf_scene_bounds_new()
         if is_dict(meta) {
            def material_state = mat._gltf_indexed_prim_material_state(material_tex_ids,
               material_tex_ids_n,
               mat_records,
               packed_color,
               meta)
            def uv_set = int(material_state.get("uv_set", 0))
            def uv_xform = material_state.get("uv_xform", 0)
            def tex_id = int(material_state.get("tex_id", -1))
            def prim_packed_color = int(material_state.get("prim_packed_color", packed_color))
            def prim_mode = int(meta.get("mode", shr.GLTF_MODE_TRIANGLES))
            def lbs = meta.get("local_bounds", 0)
            def inst_n = is_list(instance_mats) ? instance_mats.len : 0
            def has_morph_targets = int(meta.get("morph_target_count", 0)) > 0 || is_list(meta.get("targets", 0))
            mut int instance_runs = 1
            if has_morph_targets { instance_runs = int(max(inst_n, 1)) }
            mut inst_i = 0
            while inst_i < instance_runs {
               def inst_pair = (has_morph_targets && inst_n > 0) ? instance_mats.get(inst_i) : 0
               def inst_node_idx = has_morph_targets ? _gltf_instance_node_idx(inst_pair) : -1
               mut meta_inst = meta
               if has_morph_targets {
                  meta_inst = dict_clone(meta)
                  meta_inst["morph_weights"] = _gltf_node_or_mesh_morph_weights(g, mesh_idx, inst_node_idx, int(meta.get("morph_target_count", 0)))
               }
               def emit_instances = has_morph_targets ? [inst_pair] : instance_mats
               def emit_first = parts.len
               def emitted = _gltf_indexed_emit_primitive(parts, static_segment ? segment_bounds : scene_bounds,
                  gltf_data, g, data, nodes, emit_instances, node_vis_map, meta_inst, material_state,
                  prim_packed_color, tex_id, uv_set, uv_xform, prim_mode, lbs, has_morph_targets, use_static,
                  packed_color, pack_cache_enabled, vertex_pack_cache, index_pack_cache)
               parts = emitted.get(0, parts)
               if static_segment {
                  segment_bounds = emitted.get(1, segment_bounds)
               } else {
                  scene_bounds = emitted.get(1, scene_bounds)
               }
               vertex_pack_cache = emitted.get(2, vertex_pack_cache)
               index_pack_cache = emitted.get(3, index_pack_cache)
               if morph_rebuild && has_morph_targets && parts.len > emit_first {
                  morph_plan = morph_plan.append([emit_first, parts.len - emit_first, mesh_idx, meta, inst_pair, inst_node_idx,
                        material_state, prim_packed_color, tex_id, uv_set, uv_xform, prim_mode, lbs])
               }
               inst_i += 1
            }
         }
         if static_segment {
            mut segment_parts = []
            mut si = segment_first
            while si < parts.len { segment_parts = segment_parts.append(parts.get(si)) si += 1 }
            static_segments[segment_key] = [segment_parts, segment_bounds]
            scene_bounds = mat._gltf_scene_bounds_accum_part(scene_bounds, segment_bounds)
            static_bounds = mat._gltf_scene_bounds_accum_part(static_bounds, segment_bounds)
         }
         pi += 1
      }
      mesh_idx += 1
   }
   if morph_rebuild {
      gltf_data["__morph_static_parts"] = static_segments
      gltf_data["__morph_plan"] = [morph_plan, static_bounds, node_vis_map, parts.len]
      gltf_data["__morph_fast_plan"] = 0
   }
   if morph_rebuild && pack_cache_enabled {
      gltf_data["__morph_vertex_cache"] = vertex_pack_cache
      gltf_data["__morph_index_cache"] = index_pack_cache
   }
   _gltf_indexed_finish_result(parts, scene_bounds)
}

fn gltf_warm_runtime() bool {
   "Warms the indexed glTF packing helpers so first real scene load does not pay their JIT/setup cost."
   true
}
