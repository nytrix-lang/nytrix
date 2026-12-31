;; Keywords: render vulkan gpu draw os ui
;; Vulkan draw submission for renderer primitives, batches, meshes, grids, and SDF shapes.
;; References:
;; - core.os.render.backend.vk
;; - core.os.render
;; - core.os.render.viewer.graphics.geometry.matrix
module core.os.render.backend.vk.draw(draw_mesh_run,draw_block_grass,draw_painted_trees,draw_meadow,draw_meadow_records,draw_meadow_trees,draw_meadow_culled,draw_meadow_voxels,meadow_voxel_trees,draw_static_instanced,draw_prepared, set_blend_mode, draw_rect_fast, draw_rect_outline_fast, draw_rects_fast_ptr, draw_rects_sdf_ptr, draw_line_fast, draw_lines_2d_fast_ptr, draw_rect, draw_rect_tex, draw_rect_tex_uv, draw_rect_tex_uv_rot, _vk_draw_shader_rect, draw_line, draw_glyph, draw_lcd_glyph, begin_lcd_batch, end_lcd_batch, _draw_triangle_2d, draw_triangle_3d, draw_quad_3d, draw_rect_lines_2d, draw_chamfer_rect_2d, draw_rounded_rect_2d, draw_rounded_rect_sdf, draw_glass_panel, draw_rounded_rect_sdf_clipped, draw_rounded_rect_outline_sdf, draw_rounded_rect_outline_sdf_clipped, draw_rounded_rect_shadow_sdf, draw_fan_2d, draw_ellipse_lines_2d, draw_arc_2d, draw_sector_2d, draw_star_2d, draw_vertices, draw_vertices_raw, draw_lines_raw, draw_vertices_indexed_raw, draw_line_3d, draw_grid_3d, draw_axes_3d, draw_cube_3d, draw_line_strip_2d, draw_points_raw, draw_static_buffer, draw_static_buffer_raw, draw_static_buffer_indexed, draw_static_buffer_indexed_raw, draw_circle_sdf, draw_ring_sdf, _ensure_default_triangle_pipeline, _draw_raw_stream_current_material, mesh_build_axes_3d)
use core
use core.os.render.backend.vk.geometry.indirect as stream
use core.mem
use core.math
use core.math.simd as simmd
use core.os.render.window.consts (WINDOW_TRANSPARENT)
use core.os.render.backend.vk.state as vk_state
use core.os.render.backend.vk.buffers (create_static_index_buffer, _destroy_bound_buffer)
use core.os.render.backend.vk.compute.blades as blades
use core.os.render.backend.vk.vulkan (
   cmd_bind_descriptor_sets, cmd_push_constants, cmd_bind_vertex_buffers, cmd_bind_index_buffer,
   cmd_set_line_width, cmd_bind_pipeline, cmd_draw, cmd_draw_indexed,
)

use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render.backend.vk.utils
use core.os.render.backend.vk.pipeline (_ensure_meadow_pipeline, meadow_pass_pipeline, blend_op_pipeline, _ensure_lcd_pipelines, _ensure_circle_pipeline,
   _ensure_ring_pipeline,
   _ensure_rounded_rect_pipeline,
   _ensure_line_pipeline,
   _ensure_sdf_line_pipeline,
   _ensure_point_pipeline,
   _get_nocull_pipeline,
   _get_unlit_nocull_pipeline,
   push_constants)
use core.os.render.backend.vk.renderer (run_ready, run_done, invalidate_pc, gibs_draw_owner, _check_flush, _flush, _sync_pc, set_ui_material, set_unlit, set_target_pipeline, capture_scene_color_resume_pass, scene_color_capture_texture_id)
use core.os.render.backend.vk.texture (bind_texture, bind_default_texture, bindless_sync_texture_slot, texture_format)
use core.os.render.viewer.graphics.texture (texture_format_is_srgb)

mut _ui_rect_trace_hits = 0
def _UI_STAGE_QUADS = 256
mut ptr _ui_stage_buf = 0
mut ptr _ui_stage_tpl_src = 0
mut ptr _ui_stage_sdf_buf = 0

fn _ensure_ui_stage_buf(ptr tpl) ptr {
   if !tpl { return 0 }
   def quad_bytes = _VKR_VERT_STRIDE * 6
   def bytes = _UI_STAGE_QUADS * quad_bytes
   if !_ui_stage_buf {
      _ui_stage_buf = malloc(bytes)
      _ui_stage_tpl_src = 0
      if !_ui_stage_buf { return 0 }
   }
   if _ui_stage_tpl_src != tpl {
      mut int k = 0
      mut ptr p = _ui_stage_buf
      while k < _UI_STAGE_QUADS {
         __copy_mem_raw(p, tpl, quad_bytes)
         p += quad_bytes
         k += 1
      }
      _ui_stage_tpl_src = tpl
   }
   _ui_stage_buf
}

fn _ensure_ui_stage_sdf_buf() ptr {
   def bytes = _UI_STAGE_QUADS * _VKR_VERT_STRIDE * 6
   if !_ui_stage_sdf_buf {
      _ui_stage_sdf_buf = zalloc(bytes)
   }
   _ui_stage_sdf_buf
}

fn color_pack(any r, any g, any b, any a=1.0) int { _pack_color(r, g, b, a) }
mut int _draw_env_gen = -1
mut bool _draw_light_trace_bind_on = false
mut bool _draw_gui_trace_on = false
mut int _ui_sector_trace_hits = 0

fn _refresh_draw_env_flags() bool {
   def int gen = ui_profile.env_generation()
   if gen != _draw_env_gen {
      _draw_env_gen = gen
      _draw_light_trace_bind_on = ui_profile.env_lower_cached("NY_UI_LIGHT_TRACE") == "bind"
      _draw_gui_trace_on = ui_profile.env_enabled_cached("NY_UI_GUI_TRACE")
   }
   true
}

@inline
fn _draw_light_trace_bind_enabled() bool {
   if _draw_env_gen != ui_profile.env_generation() { _ = _refresh_draw_env_flags() }
   _draw_light_trace_bind_on
}

@inline
fn _draw_gui_trace_enabled() bool {
   if _draw_env_gen != ui_profile.env_generation() { _ = _refresh_draw_env_flags() }
   _draw_gui_trace_on
}

@inline
fn _bind_descriptors(any cb) any {
   if !cb { return 0 }
   def ubo_ds = _current_frame_ubo_ds
   def ds_count = 2
   if _draw_light_trace_bind_enabled() { ui_profile.print_text("[vk:bind] bindless_ds=" + to_str(_bindless_ds) + " ubo_ds=" + to_str(ubo_ds) + " frame=" + to_str(_current_frame)) }
   if _bindless_ds && (_bindless_ds != _last_bound_ds || ubo_ds != _last_bound_ubo_ds) {
      store64_h(_ptr_ds, _bindless_ds, 0)
      store64_h(_ptr_ds, ubo_ds, 8)
      cmd_bind_descriptor_sets(cb, 0, _pipeline_layout, 0, ds_count, _ptr_ds, 0, 0)
      _last_bound_ds = _bindless_ds
      _last_bound_ubo_ds = ubo_ds
      _descriptor_bind_count += 1
   }
   0
}

fn _ensure_static_bind_scratch() bool {
   if _static_vbo_ptr && _static_off_ptr { return _static_vbo_ptr != 0 && _static_off_ptr != 0 }
   def slab = malloc(16)
   if !slab { return false }
   memset(slab, 0, 16)
   _static_vbo_ptr = slab
   _static_off_ptr = slab + 8
   true
}

mut _static_bind_diag_count = 0
mut _static_bind_diag_scratch = 0

fn _static_bind_bits(any v) str {
   if !_static_bind_diag_scratch { _static_bind_diag_scratch = malloc(8) }
   if !_static_bind_diag_scratch { return "0" }
   store64(_static_bind_diag_scratch, v, 0)
   to_hex(load64_h(_static_bind_diag_scratch, 0))
}

fn _static_bind_diag(any cb, any buf, any vbo_ptr, any off_ptr, any off) any {
   if !ui_profile.env_truthy_cached("NY_VK_STATIC_BIND_TRACE") { return 0 }
   if _static_bind_diag_count < 64 {
      ui_profile.print_text("[vk:static-bind] cb=0x" + _static_bind_bits(cb) +
         " buf=0x" + _static_bind_bits(buf) +
         " off=" + to_str(off) +
         " pbuf=0x" + _static_bind_bits(vbo_ptr) +
         " pbuf0=0x" + _static_bind_bits(load64(vbo_ptr, 0)) +
         " poff0=" + to_str(load64_h(off_ptr, 0)))
   }
   _static_bind_diag_count += 1
   0
}

@inline
fn _bind_static_vertex_buffer(any cb, int buf, any voff) int {
   if !cb { return -1 }
   if !_ensure_static_bind_scratch() { return -1 }
   def can_base_vertex = (voff % _VKR_VERT_STRIDE) == 0
   def vbo_bind_off = can_base_vertex ? 0 : voff
   def first_vertex = can_base_vertex ? int(voff / _VKR_VERT_STRIDE) : 0
   if _dynamic_vbo_bound || buf != _last_static_vbo || vbo_bind_off != _last_static_vbo_off {
      store64_h(_static_vbo_ptr, buf, 0)
      store64_h(_static_off_ptr, vbo_bind_off, 0)
      _static_bind_diag(cb, buf, _static_vbo_ptr, _static_off_ptr, vbo_bind_off)
      cmd_bind_vertex_buffers(cb, 0, 1, _static_vbo_ptr, _static_off_ptr)
      _last_static_vbo = buf
      _last_static_vbo_off = vbo_bind_off
      _dynamic_vbo_bound = false
   }
   first_vertex
}

@inline
fn _bind_static_index_buffer(any cb, int idx_buf, any ioff, int index_type) int {
   if !cb || !idx_buf { return -1 }
   def idx_size = (index_type == 1) ? 4 : 2
   def can_base_index = (ioff % idx_size) == 0
   def ibo_bind_off = can_base_index ? 0 : ioff
   def first_index = can_base_index ? int(ioff / idx_size) : 0
   if idx_buf != _last_static_ibuf || ibo_bind_off != _last_static_ibuf_off || index_type != _last_static_ibuf_type {
      cmd_bind_index_buffer(cb, idx_buf, ibo_bind_off, index_type)
      _last_static_ibuf = idx_buf
      _last_static_ibuf_off = ibo_bind_off
      _last_static_ibuf_type = index_type
   }
   first_index
}

@inline
fn _set_unlit_true_fast() any {
   if _current_is_unlit != 1 {
      set_unlit(true)
      _current_is_unlit = 1
      _pc_dirty = true
   }
   0
}

@inline
fn _set_mask_zero_fast() any {
   if _last_is_mask != 0 {
      if _vertex_offset != _last_flush_offset {
         _flush_reason = 2
         _flush()
      }
      _last_is_mask = 0
      _pc_dirty = true
   }
   0
}

@inline
fn _ensure_ui_vertex_material_mode_fast(int vc_mode) any {
   ;; The alpha mode is part of the material: text batches leave alpha mode 2
   ;; (glyph coverage), and an image drawn under it shows only its tint, so a
   ;; white-tinted screenshot came out solid white.
   if _current_base_color_u32 == 0xffffffff && _current_base_tex_id == -1 && _current_vc_mode == vc_mode && _current_alpha_u32 == 0 { return 0 }
   set_ui_material(-1, 0, vc_mode)
   0
}

@inline
fn _ensure_ui_vertex_material_fast() any {
   _ensure_ui_vertex_material_mode_fast(12)
}

@inline
fn _ensure_ui_vertex_color_material_fast() any {
   _ensure_ui_vertex_material_mode_fast(1)
   0
}

@inline
fn _bind_texture_slot_fast(any tid) any {
   if _bindless_ds && tid >= 0 {
      if _current_tex_index != tid {
         bindless_sync_texture_slot(tid)
         _current_texture_id = tid
         _current_tex_index = tid
         if _vertex_offset == _last_flush_offset {
            _batch_texture_id = tid
            _batch_tex_index = tid
         }
      }
      return tid
   }
   bind_texture(tid)
   tid
}

@inline
fn _bind_vertex_texture_fast(any tex_id) any {
   _set_unlit_true_fast()
   mut tid = tex_id
   if !is_int(tid) || tid < 0 || tid >= _textures.len { tid = _default_texture }
   ;; UI textured batches carry per-vertex texture indices (base_tex_id = -1),
   ;; so _pack_base_tex_word cannot infer texture format from base_tex_id.
   ;; Set bit 32 (baseTextureLinear) for UNORM textures so the unlit shader
   ;; passes sRGB bytes through 1:1 instead of double-gamma-encoding them.
   def int fmt = texture_format(tid)
   def bool is_srgb = texture_format_is_srgb(fmt)
   _ensure_ui_vertex_material_mode_fast(is_srgb ? 12 : 44)
   _bind_texture_slot_fast(tid)
}

@inline
fn _bind_default_texture_fast() any {
   _set_unlit_true_fast()
   _ensure_ui_vertex_color_material_fast()
   def tid = _default_texture
   if tid < 0 { return _bind_vertex_texture_fast(tid) }
   _bind_texture_slot_fast(tid)
}

@inline
fn _begin_ui_triangle_stream(any tex_id) bool {
   if !vk_state.frame_open() { return false }
   if is_int(tex_id) && tex_id >= 0 && _bindless_ds && tex_id == _current_tex_index &&
   _current_is_unlit == 1 && _last_is_mask == 0 && _current_base_color_u32 == 0xffffffff &&
   _current_base_tex_id == -1 && (_current_vc_mode == 12 || _current_vc_mode == 44) &&
   _current_alpha_u32 == 0 && _unlit_nocull_pipeline != 0 &&
   _target_pipeline == _unlit_nocull_pipeline && _use_custom_pc == 0 {
      return true
   }
   _bind_vertex_texture_fast(tex_id)
   _set_mask_zero_fast()
   _use_default_triangle_pipeline()
   true
}

@inline
fn _begin_ui_default_triangle_stream() bool {
   if !vk_state.frame_open() { return false }
   if _bindless_ds && _default_texture >= 0 && _current_tex_index == _default_texture &&
   _current_is_unlit == 1 && _last_is_mask == 0 && _current_base_color_u32 == 0xffffffff &&
   _current_base_tex_id == -1 && _current_vc_mode == 1 && _current_alpha_u32 == 0 &&
   _unlit_nocull_pipeline != 0 && _target_pipeline == _unlit_nocull_pipeline &&
   _use_custom_pc == 0 {
      return true
   }
   _bind_default_texture_fast()
   _set_mask_zero_fast()
   _use_default_triangle_pipeline()
   true
}

@inline
fn _begin_default_stream_bytes(int bytes) bool {
   if !_begin_ui_default_triangle_stream() { return false }
   _check_flush(bytes)
}

@inline
fn _begin_default_stream_vertices(int verts) bool { _begin_default_stream_bytes(_VKR_VERT_STRIDE * verts) }

@inline
fn _bind_default_stream_vertices(int verts) bool {
   if !vk_state.frame_open() { return false }
   _bind_default_texture_fast()
   _check_flush(_VKR_VERT_STRIDE * verts)
}

@inline
fn _write_ui_rect_vertex(ptr v, f64 x, f64 y, f64 u, f64 uv, int color_u32, int tex_id) any {
   store32_f32(v, x, _VKR_OFF_X)
   store32_f32(v, y, _VKR_OFF_Y)
   store32_f32(v, 0.0, _VKR_OFF_Z)
   store32_f32(v, u, _VKR_OFF_U)
   store32_f32(v, uv, _VKR_OFF_V)
   store32(v, color_u32, _VKR_OFF_C)
   store32_f32(v, 0.0, _VKR_OFF_NX)
   store32_f32(v, 0.0, _VKR_OFF_NY)
   store32_f32(v, 1.0, _VKR_OFF_NZ)
   store32_f32(v, 1.0, _VKR_OFF_TX)
   store32_f32(v, 0.0, _VKR_OFF_TY)
   store32_f32(v, 0.0, _VKR_OFF_TZ)
   store32_f32(v, 1.0, _VKR_OFF_TW)
   store32_f32(v, 0.0, _VKR_OFF_U2)
   store32_f32(v, 0.0, _VKR_OFF_V2)
   store32(v, tex_id, _VKR_OFF_TEX)
}

@inline
fn _patch_ui_rect_vertex(ptr v, f64 x, f64 y, f64 u, f64 uv, int color_u32, int tex_id) any {
   store32_f32(v, x, _VKR_OFF_X)
   store32_f32(v, y, _VKR_OFF_Y)
   store32_f32(v, u, _VKR_OFF_U)
   store32_f32(v, uv, _VKR_OFF_V)
   store32(v, color_u32, _VKR_OFF_C)
   store32(v, tex_id, _VKR_OFF_TEX)
}

@inline
@jit
fn _push_rect_tex_direct(ptr p, f64 x, f64 y, f64 w, f64 h, f64 u1, f64 v1, f64 u2, f64 v2, int color_u32, int tex_id) any {
   if !p { return 0 }
   def x2 = x + w
   def y2 = y + h
   mut ptr bv = p
   if _quad_template {
      __copy_mem_raw(p, _quad_template, _VKR_VERT_STRIDE * 6)
      _patch_ui_rect_vertex(bv, x, y, u1, v1, color_u32, tex_id)
      bv += _VKR_VERT_STRIDE
      _patch_ui_rect_vertex(bv, x, y2, u1, v2, color_u32, tex_id)
      bv += _VKR_VERT_STRIDE
      _patch_ui_rect_vertex(bv, x2, y2, u2, v2, color_u32, tex_id)
      bv += _VKR_VERT_STRIDE
      _patch_ui_rect_vertex(bv, x2, y2, u2, v2, color_u32, tex_id)
      bv += _VKR_VERT_STRIDE
      _patch_ui_rect_vertex(bv, x2, y, u2, v1, color_u32, tex_id)
      bv += _VKR_VERT_STRIDE
      _patch_ui_rect_vertex(bv, x, y, u1, v1, color_u32, tex_id)
      return p
   }
   _write_ui_rect_vertex(bv, x, y, u1, v1, color_u32, tex_id)
   bv += _VKR_VERT_STRIDE
   _write_ui_rect_vertex(bv, x, y2, u1, v2, color_u32, tex_id)
   bv += _VKR_VERT_STRIDE
   _write_ui_rect_vertex(bv, x2, y2, u2, v2, color_u32, tex_id)
   bv += _VKR_VERT_STRIDE
   _write_ui_rect_vertex(bv, x2, y2, u2, v2, color_u32, tex_id)
   bv += _VKR_VERT_STRIDE
   _write_ui_rect_vertex(bv, x2, y, u2, v1, color_u32, tex_id)
   bv += _VKR_VERT_STRIDE
   _write_ui_rect_vertex(bv, x, y, u1, v1, color_u32, tex_id)
   p
}

@inline
fn _rot2(f64 cx, f64 cy, f64 x, f64 y, f64 c, f64 s) list {
   [cx + x * c - y * s, cy + x * s + y * c]
}

fn _push_rect_tex_rot_direct(ptr p, f64 cx, f64 cy, f64 w, f64 h, f64 rot_deg, f64 u1, f64 v1, f64 u2, f64 v2, int color_u32, int tex_id) any {
   if !p { return 0 }
   def hw, hh = w * 0.5, h * 0.5
   def rad = rot_deg * 0.017453292519943295
   def cr, sr = cos(rad), sin(rad)
   def p0 = _rot2(cx, cy, -hw, -hh, cr, sr)
   def p1 = _rot2(cx, cy, -hw, hh, cr, sr)
   def p2 = _rot2(cx, cy, hw, hh, cr, sr)
   def p3 = _rot2(cx, cy, hw, -hh, cr, sr)
   _write_ui_rect_vertex(p + 0 * _VKR_VERT_STRIDE, float(p0.get(0, cx)), float(p0.get(1, cy)), u1, v1, color_u32, tex_id)
   _write_ui_rect_vertex(p + 1 * _VKR_VERT_STRIDE, float(p1.get(0, cx)), float(p1.get(1, cy)), u1, v2, color_u32, tex_id)
   _write_ui_rect_vertex(p + 2 * _VKR_VERT_STRIDE, float(p2.get(0, cx)), float(p2.get(1, cy)), u2, v2, color_u32, tex_id)
   _write_ui_rect_vertex(p + 3 * _VKR_VERT_STRIDE, float(p2.get(0, cx)), float(p2.get(1, cy)), u2, v2, color_u32, tex_id)
   _write_ui_rect_vertex(p + 4 * _VKR_VERT_STRIDE, float(p3.get(0, cx)), float(p3.get(1, cy)), u2, v1, color_u32, tex_id)
   _write_ui_rect_vertex(p + 5 * _VKR_VERT_STRIDE, float(p0.get(0, cx)), float(p0.get(1, cy)), u1, v1, color_u32, tex_id)
   p
}

fn _select_static_draw_pipeline(?handle cb, bool is_lines, f64 width, ?handle pipe_override, bool is_points=false) ?handle {
   if !cb { return 0 }
   mut ?handle target = _pipeline
   if is_points && !_point_pipeline { _ = _ensure_point_pipeline() }
   if is_lines && !_line_pipeline { _ = _ensure_line_pipeline() }
   if is_points && _point_pipeline != 0 {
      target = _point_pipeline
      if _last_is_mask != 0 { _last_is_mask = 0 _pc_dirty = true }
   } elif is_lines && _line_pipeline != 0 {
      target = _line_pipeline
      if _last_is_mask != 0 { _last_is_mask = 0 _pc_dirty = true }
      if width != _last_line_width {
         cmd_set_line_width(cb, width)
         _last_line_width = width
      }
   } else {
      if _is_wireframe && _wire_pipeline { target = _wire_pipeline }
      elif pipe_override { target = pipe_override } else {
         mut base_pipe = _pipeline
         if _current_is_unlit != 0 {
            def up = _get_unlit_nocull_pipeline()
            if up != 0 { base_pipe = up }
         }
         target = _target_pipeline
         if !target
         || target == _pipeline
         || target == _circle_pipeline
         || target == _ring_pipeline
         || target == _rounded_rect_pipeline
         || target == _skybox_pipeline
         || target == _meadow_pipeline
         || target == _meadow_water_pipeline
         || target == vk_state._meadow_p2
         || target == vk_state._meadow_p4
         || target == vk_state._meadow_p5
         || target == vk_state._meadow_p6
         || target == vk_state._meadow_p7
         || target == vk_state._meadow_p8
         || target == vk_state._meadow_p9
         || target == vk_state._meadow_p10
         || target == _flip_pipeline
         || target == _flip_unlit_pipeline
         || target == _sdf_line_pipeline
         || target == _line_pipeline
         || target == _point_pipeline{
            target = base_pipe
         }
      }
   }
   if !_vkr_bind_pipeline_if_needed(cb, target) { return 0 }
   target
}

@inline
@jit
fn _activate_pipeline_target(?handle target) any {
   if _target_pipeline != target {
      _ = set_target_pipeline(target)
      return 0
   }
   if _use_custom_pc != 0 {
      _use_custom_pc = 0
      _pc_dirty = true
   }
   0
}

@inline
fn _prepare_sdf_draw_bytes(?handle pipe, int bytes) bool {
   if !vk_state.frame_open() || !pipe { return false }
   _activate_pipeline_target(pipe)
   _check_flush(bytes)
}

@inline
fn _prepare_sdf_draw(?handle pipe) bool {
   _prepare_sdf_draw_bytes(pipe, _VKR_VERT_STRIDE * 6)
}

@inline
fn _prepare_sdf_line_vertices(int verts) bool {
   if !_sdf_line_pipeline && !_ensure_sdf_line_pipeline() { return false }
   _prepare_sdf_draw_bytes(_sdf_line_pipeline, _VKR_VERT_STRIDE * verts)
}

@inline
@jit
fn _use_default_triangle_pipeline() any {
   mut target = _pipeline
   if _current_is_unlit != 0 {
      if _unlit_nocull_pipeline != 0 { target = _unlit_nocull_pipeline }
      elif _unlit_pipeline != 0 { target = _unlit_pipeline }
      else {
         def up = _get_unlit_nocull_pipeline()
         if up != 0 { target = up }
      }
   }
   _activate_pipeline_target(target)
}

@jit
fn _ensure_default_triangle_pipeline() any {
   if !vk_state.frame_open() { return 0 }
   _use_default_triangle_pipeline()
}

fn _begin_static_draw(bool is_lines, f64 width, ?handle pipe_override, bool is_points) any {
   if !vk_state.frame_open() || !_current_frame_cb { return 0 }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 3
      _flush()
   }
   def cb = _current_frame_cb
   if !_select_static_draw_pipeline(cb, is_lines, width, pipe_override, is_points) { return 0 }
   _bind_descriptors(cb)
   _sync_pc()
   cb
}

fn _draw_raw_stream_current_material(any p, int vertex_count, ?handle pipe) bool {
   if !vk_state.frame_open() || !_current_frame_cb { return false }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 4
      _flush()
   }
   def bytes = vertex_count * _VKR_VERT_STRIDE
   if !_check_flush(bytes) { return false }
   def cb = _current_frame_cb
   if !_vkr_bind_pipeline_if_needed(cb, pipe) { return false }
   _pc_dirty = true
   _bind_descriptors(cb)
   gibs_draw_owner(int(p),vertex_count)
   _sync_pc()
   def first_vert = _vertex_offset / _VKR_VERT_STRIDE
   def dst = _local_vertex_map + _vertex_offset
   simmd.prefetch_read(p, 3)
   simmd.prefetch_write(dst, 3)
   __copy_mem(dst, p, bytes)
   _vkr_bind_dynamic_vertex_buffer(cb)
   cmd_draw(cb, vertex_count, 1, first_vert, 0)
   if pipe != _point_pipeline && pipe != _line_pipeline { vk_state.record_triangles(vertex_count) }
   _vertex_offset += bytes
   _last_flush_offset = _vertex_offset
   true
}

fn _draw_static_cpu_copy(any p,
   int count,
   bool is_lines=false,
   f64 width=1.0,
   ?handle pipe_override=0,
   bool is_points=false) bool {
   if !vk_state.frame_open() || !_current_frame_cb || !p || count <= 0 { return false }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 3
      _flush()
   }
   def bytes = count * _VKR_VERT_STRIDE
   if !_check_flush(bytes) { return false }
   def cb = _current_frame_cb
   if !_select_static_draw_pipeline(cb, is_lines, width, pipe_override, is_points) { return false }
   _bind_descriptors(cb)
   gibs_draw_owner(int(p),count)
   _sync_pc()
   def first_vert = _vertex_offset / _VKR_VERT_STRIDE
   def dst = _local_vertex_map + _vertex_offset
   simmd.prefetch_read(p, 3)
   simmd.prefetch_write(dst, 3)
   __copy_mem(dst, p, bytes)
   _vkr_bind_dynamic_vertex_buffer(cb)
   cmd_draw(cb, count, 1, first_vert, 0)
   if !is_lines && !is_points { vk_state.record_triangles(count) }
   _vertex_offset += bytes
   _last_flush_offset = _vertex_offset
   vk_state.record_draw_call(false, false)
   true
}

@jit
fn draw_rect_fast(f64 x, f64 y, f64 w, f64 h, int color_u32) any {
   "Submits a rectangle using pre-packed color and fixed vertex layout."
   if !vk_state.frame_open() {
      def gui_trace = _draw_gui_trace_enabled()
      if gui_trace && _ui_rect_trace_hits < 6 {
         ui_profile.print_text("[vk:gui-rect] drop reason=frame_closed")
         _ui_rect_trace_hits += 1
      }
      return 0
   }
   if !_begin_ui_default_triangle_stream() { return 0 }
   if !_check_flush(_VKR_VERT_STRIDE * 6) {
      def gui_trace = _draw_gui_trace_enabled()
      if gui_trace && _ui_rect_trace_hits < 6 {
         ui_profile.print_text("[vk:gui-rect] drop reason=flush_full")
         _ui_rect_trace_hits += 1
      }
      return 0
   }
   def gui_trace = _draw_gui_trace_enabled()
   if gui_trace && _ui_rect_trace_hits < 6 {
      ui_profile.print_text("[vk:gui-rect] queued x=" + to_str(x) + " y=" + to_str(y) + " w=" + to_str(w) + " h=" + to_str(h))
      _ui_rect_trace_hits += 1
   }
   def write_base = _local_vertex_map + _vertex_offset
   _push_rect_tex_direct(write_base, x, y, w, h, 0.0, 0.0, 0.0, 0.0, color_u32, _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 6
   _prim_rect_quads += 1
   0
}

@jit
fn draw_rect_outline_fast(f64 x, f64 y, f64 w, f64 h, int color_u32) any {
   "Batches a 1px rectangle outline with one state setup instead of four rect calls."
   if w <= 0.0 || h <= 0.0 { return 0 }
   def need = _VKR_VERT_STRIDE * 24
   if !_begin_default_stream_bytes(need) { return 0 }
   def base = _local_vertex_map + _vertex_offset
   _push_rect_tex_direct(base + 0 * _VKR_VERT_STRIDE * 6, x, y, w, 1.0, 0.0, 0.0, 0.0, 0.0, color_u32, _current_tex_index)
   _push_rect_tex_direct(base + 1 * _VKR_VERT_STRIDE * 6, x, y + h - 1.0, w, 1.0, 0.0, 0.0, 0.0, 0.0, color_u32, _current_tex_index)
   _push_rect_tex_direct(base + 2 * _VKR_VERT_STRIDE * 6, x, y, 1.0, h, 0.0, 0.0, 0.0, 0.0, color_u32, _current_tex_index)
   _push_rect_tex_direct(base + 3 * _VKR_VERT_STRIDE * 6, x + w - 1.0, y, 1.0, h, 0.0, 0.0, 0.0, 0.0, color_u32, _current_tex_index)
   _vertex_offset += need
   _prim_outline_quads += 4
   0
}

@jit
fn draw_rects_fast_ptr(ptr rects, int count, int stride=20) int {
   "Batches packed 2D rect records: f32 x,y,w,h + u32 color."
   if count <= 0 || !rects { return 0 }
   if stride < 20 { stride = 20 }
   if !_begin_ui_default_triangle_stream() { return 0 }
   def quad_bytes = _VKR_VERT_STRIDE * 6
   mut int max_batch = int(_vertex_capacity / quad_bytes)
   if max_batch < 1 { max_batch = 1 }
   if max_batch > _UI_STAGE_QUADS { max_batch = _UI_STAGE_QUADS }
   def ptr tpl = _quad_template
   def ptr stage = _ensure_ui_stage_buf(tpl)
   mut done = 0
   while done < count {
      mut int batch = count - done
      if batch > max_batch { batch = max_batch }
      def bytes = batch * quad_bytes
      if !_check_flush(bytes) { return done }
      def base = _local_vertex_map + _vertex_offset
      simmd.prefetch_read(rects + done * stride, 3)
      def tex_idx = _current_tex_index
      mut ptr rec = rects + done * stride
      mut ptr dst = stage ? stage : base
      mut j = 0
      if stage {
         while j < batch {
            def f64 x = load32_f32(rec, 0)
            def f64 y = load32_f32(rec, 4)
            def f64 x2 = x + load32_f32(rec, 8)
            def f64 y2 = y + load32_f32(rec, 12)
            def color_u32 = load32(rec, 16)
            mut ptr bv = dst
            store32_f32(bv, x, _VKR_OFF_X)
            store32_f32(bv, y, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x, _VKR_OFF_X)
            store32_f32(bv, y2, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x2, _VKR_OFF_X)
            store32_f32(bv, y2, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x2, _VKR_OFF_X)
            store32_f32(bv, y2, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x2, _VKR_OFF_X)
            store32_f32(bv, y, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x, _VKR_OFF_X)
            store32_f32(bv, y, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            rec += stride
            dst += quad_bytes
            j += 1
         }
         __copy_mem_raw(base, stage, bytes)
      } elif tpl {
         while j < batch {
            def f64 x = load32_f32(rec, 0)
            def f64 y = load32_f32(rec, 4)
            def f64 x2 = x + load32_f32(rec, 8)
            def f64 y2 = y + load32_f32(rec, 12)
            def color_u32 = load32(rec, 16)
            __copy_mem_raw(dst, tpl, quad_bytes)
            mut ptr bv = dst
            store32_f32(bv, x, _VKR_OFF_X)
            store32_f32(bv, y, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x, _VKR_OFF_X)
            store32_f32(bv, y2, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x2, _VKR_OFF_X)
            store32_f32(bv, y2, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x2, _VKR_OFF_X)
            store32_f32(bv, y2, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x2, _VKR_OFF_X)
            store32_f32(bv, y, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            bv += _VKR_VERT_STRIDE
            store32_f32(bv, x, _VKR_OFF_X)
            store32_f32(bv, y, _VKR_OFF_Y)
            store32(bv, color_u32, _VKR_OFF_C)
            store32(bv, tex_idx, _VKR_OFF_TEX)
            rec += stride
            dst += quad_bytes
            j += 1
         }
      } else {
         while j < batch {
            _push_rect_tex_direct(
               dst,
               load32_f32(rec, 0), load32_f32(rec, 4),
               load32_f32(rec, 8), load32_f32(rec, 12),
               0.0, 0.0, 0.0, 0.0,
               load32(rec, 16), tex_idx
            )
            rec += stride
            dst += quad_bytes
            j += 1
         }
      }
      _vertex_offset += bytes
      _prim_rect_quads += batch
      done += batch
   }
   done
}

@jit
fn draw_rects_sdf_ptr(ptr rects, int count, int stride=20) int {
   "Batches packed rect records through the rounded SDF pipeline: radius 0 uses the exact solid branch."
   if count <= 0 || !rects || !vk_state.frame_open() { return 0 }
   if stride < 32 { stride = 32 }
   if !_rounded_rect_pipeline && !_ensure_rounded_rect_pipeline() { return 0 }
   def quad_bytes = _VKR_VERT_STRIDE * 6
   mut int max_batch = int(_vertex_capacity / quad_bytes)
   if max_batch < 1 { max_batch = 1 }
   if max_batch > _UI_STAGE_QUADS { max_batch = _UI_STAGE_QUADS }
   def ptr stage = _ensure_ui_stage_sdf_buf()
   mut done = 0
   while done < count {
      mut int batch = count - done
      if batch > max_batch { batch = max_batch }
      def bytes = batch * quad_bytes
      if !_prepare_sdf_draw_bytes(_rounded_rect_pipeline, bytes) { return done }
      def base = _local_vertex_map + _vertex_offset
      simmd.prefetch_read(rects + done * stride, 3)
      mut ptr rec = rects + done * stride
      mut ptr dst = stage ? stage : base
      mut j = 0
      while j < batch {
         def f64 rw = load32_f32(rec, 8)
         def f64 rh = load32_f32(rec, 12)
         def f64 rr = load32_f32(rec, 20)
         if rr < 0.0 { rr = 0.0 }
         def max_r = min(rw, rh) * 0.5
         if rr > max_r { rr = max_r }
         mut int tag = 0
         if load32(rec, 24) == 1 {
            ;; Bit 1 is the outline flag; higher bits encode width16.
            ;; Keep the shader lane a raw typed integer.
            tag = 2 + 4 * int(min(65535, int(ceil(load32_f32(rec, 28) * 16.0))))
         }
         __vkr_push_rect_sdf_noclip(
            dst,
            load32_f32(rec, 0), load32_f32(rec, 4), rw, rh,
            load32(rec, 16), rw, rh, rr, tag
         )
         rec += stride
         dst += quad_bytes
         j += 1
      }
      if stage { __copy_mem_raw(base, stage, bytes) }
      _vertex_offset += bytes
      _prim_rect_quads += batch
      done += batch
   }
   done
}

@jit
fn draw_lines_2d_fast_ptr(ptr lines, int count, int stride=24) int {
   "Batches packed 2D line records: f32 x1,y1,x2,y2,thickness + u32 color."
   if count <= 0 || !lines { return 0 }
   if stride < 24 { stride = 24 }
   def quad_bytes = _VKR_VERT_STRIDE * 6
   mut int max_batch = int(_vertex_capacity / quad_bytes)
   if max_batch < 1 { max_batch = 1 }
   if max_batch > _UI_STAGE_QUADS { max_batch = _UI_STAGE_QUADS }
   def ptr stage = _ensure_ui_stage_sdf_buf()
   mut done = 0
   while done < count {
      mut int batch = count - done
      if batch > max_batch { batch = max_batch }
      def bytes = batch * quad_bytes
      if !_prepare_sdf_line_vertices(batch * 6) { return done }
      def base = _local_vertex_map + _vertex_offset
      simmd.prefetch_read(lines + done * stride, 3)
      mut ptr dst = stage ? stage : base
      mut j = 0
      while j < batch {
         def rec = lines + (done + j) * stride
         __vkr_push_line_sdf(
            dst,
            load32_f32(rec, 0), load32_f32(rec, 4),
            load32_f32(rec, 8), load32_f32(rec, 12),
            load32_f32(rec, 16), load32(rec, 20)
         )
         dst += quad_bytes
         j += 1
      }
      if stage { __copy_mem_raw(base, stage, bytes) }
      _vertex_offset += bytes
      _prim_line_quads += batch
      done += batch
   }
   done
}

@jit
fn draw_rect(f64 x, f64 y, f64 w, f64 h, f64 r, f64 g, f64 b, f64 a) any {
   "Batches a colored rectangle(6-vertex CW triangle list) — optimized path."
   draw_rect_fast(x, y, w, h, _pack_color(r, g, b, a))
}

fn _draw_textured_rect_packed(f64 x, f64 y, f64 w, f64 h, int tex_id, f64 u1, f64 v1, f64 u2, f64 v2, int c) any {
   if !_begin_ui_triangle_stream(tex_id) { return 0 }
   if !_check_flush(_VKR_VERT_STRIDE * 6) { return 0 }
   _push_rect_tex_direct(_local_vertex_map + _vertex_offset, x, y, w, h, u1, v1, u2, v2, c, _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 6
   _prim_rect_quads += 1
   0
}

fn draw_rect_tex(f64 x, f64 y, f64 w, f64 h, int tex_id, f64 r, f64 g, f64 b, f64 a) any {
   "Batches a textured rectangle as a 6-vertex triangle list."
   _draw_textured_rect_packed(x, y, w, h, tex_id, 0.0, 0.0, 1.0, 1.0, _pack_color(r, g, b, a))
}

fn draw_glyph(f64 x,
   f64 y,
   f64 w,
   f64 h,
   f64 u1,
   f64 v1,
   f64 u2,
   f64 v2,
   int tex_id,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Submits a glyph quad for text rendering."
   if !_begin_ui_triangle_stream(tex_id) { return 0 }
   if !_check_flush(_VKR_VERT_STRIDE * 6) { return 0 }
   _push_rect_tex_direct(_local_vertex_map + _vertex_offset, x, y, w, h, u1, v1, u2, v2, _pack_color(r, g, b, a), _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 6
   _prim_rect_quads += 1
   0
}

def int _LCD_BATCH_CAP = 512
def int _LCD_REC_STRIDE = 40
mut int _lcd_batch_depth = 0
mut int _lcd_batch_count = 0
mut int _lcd_batch_tex = -1
mut bool _lcd_batch_subpixel = false
mut ptr _lcd_batch_buf = 0
mut f64 _lcd_prev_right = -1e9
mut f64 _lcd_prev_top = 1e9
mut f64 _lcd_prev_bottom = -1e9

fn _lcd_batch_flush() bool {
   if _lcd_batch_count <= 0 { return true }
   def int n = _lcd_batch_count
   def int tex_id = _lcd_batch_tex
   def bool subpixel = _lcd_batch_subpixel
   def ptr buf = _lcd_batch_buf
   _lcd_batch_count = 0
   _lcd_batch_tex = -1
   _lcd_prev_right = -1e9
   _lcd_prev_top = 1e9
   _lcd_prev_bottom = -1e9
   if !buf || !vk_state.frame_open() || tex_id < 0 { return false }
   def int pass_bytes = _VKR_VERT_STRIDE * 6 * n
   def int total_bytes = subpixel ? pass_bytes * 2 : pass_bytes
   if !_check_flush(total_bytes) { return false }
   _begin_ui_triangle_stream(tex_id)
   _ensure_ui_vertex_material_mode_fast(76)
   if subpixel {
      _activate_pipeline_target(_lcd_attenuate_pipeline)
      def int att_idx = _current_tex_index | 0x40000000
      mut int i = 0
      while i < n {
         def ptr r = buf + i * _LCD_REC_STRIDE
         _push_rect_tex_direct(_local_vertex_map + _vertex_offset,
            load32_f32(r, 0), load32_f32(r, 4), load32_f32(r, 8), load32_f32(r, 12),
            load32_f32(r, 16), load32_f32(r, 20), load32_f32(r, 24), load32_f32(r, 28),
            int(load32(r, 32)), att_idx)
         _vertex_offset += _VKR_VERT_STRIDE * 6
         i += 1
      }
      _activate_pipeline_target(_lcd_ink_pipeline)
   }
   def int ink_idx = subpixel ? _current_tex_index | 0x20000000 : _current_tex_index
   mut int j = 0
   while j < n {
      def ptr r = buf + j * _LCD_REC_STRIDE
      _push_rect_tex_direct(_local_vertex_map + _vertex_offset,
         load32_f32(r, 0), load32_f32(r, 4), load32_f32(r, 8), load32_f32(r, 12),
         load32_f32(r, 16), load32_f32(r, 20), load32_f32(r, 24), load32_f32(r, 28),
         int(load32(r, 32)), ink_idx)
      _vertex_offset += _VKR_VERT_STRIDE * 6
      j += 1
   }
   _use_default_triangle_pipeline()
   _ensure_ui_vertex_material_mode_fast(44)
   _prim_rect_quads += subpixel ? n * 2 : n
   true
}

fn begin_lcd_batch() {
   _lcd_batch_depth += 1
}

fn end_lcd_batch() {
   if _lcd_batch_depth <= 0 { return }
   _lcd_batch_depth -= 1
   if _lcd_batch_depth == 0 {
      _ = _lcd_batch_flush()
   }
}

fn draw_lcd_glyph(f64 x, f64 y, f64 w, f64 h, list uv, int tex_id, int color) bool {
   "Composites one horizontal RGB glyph mask onto the current UI target."
   if !vk_state.frame_open() || tex_id < 0 || uv.len != 4 { return false }
   if is_str(_cfg_frag_spv) && _cfg_frag_spv.len > 0 { return false }
   def subpixel = (_current_window_flags & WINDOW_TRANSPARENT) == 0 && _ensure_lcd_pipelines()
   def u0, v0 = float(uv[0]), float(uv[1])
   def u1, v1 = float(uv[2]), float(uv[3])
   if _lcd_batch_depth > 0 {
      if !_lcd_batch_buf { _lcd_batch_buf = zalloc(_LCD_BATCH_CAP * _LCD_REC_STRIDE) }
      if _lcd_batch_buf {
         def bool overlaps = _lcd_batch_count > 0 && x < _lcd_prev_right && y < _lcd_prev_bottom && (y + h) > _lcd_prev_top
         if _lcd_batch_count > 0 && (tex_id != _lcd_batch_tex || subpixel != _lcd_batch_subpixel || _lcd_batch_count >= _LCD_BATCH_CAP || overlaps) {
            _ = _lcd_batch_flush()
         }
         def ptr r = _lcd_batch_buf + _lcd_batch_count * _LCD_REC_STRIDE
         store32_f32(r, x, 0) store32_f32(r, y, 4) store32_f32(r, w, 8) store32_f32(r, h, 12)
         store32_f32(r, u0, 16) store32_f32(r, v0, 20) store32_f32(r, u1, 24) store32_f32(r, v1, 28)
         store32(r, color, 32)
         _lcd_batch_tex = tex_id
         _lcd_batch_subpixel = subpixel
         _lcd_batch_count += 1
         if (x + w) > _lcd_prev_right { _lcd_prev_right = x + w }
         if y < _lcd_prev_top { _lcd_prev_top = y }
         if (y + h) > _lcd_prev_bottom { _lcd_prev_bottom = y + h }
         return true
      }
   }
   if !_check_flush(_VKR_VERT_STRIDE * (subpixel ? 12 : 6)) { return false }
   _begin_ui_triangle_stream(tex_id)
   _ensure_ui_vertex_material_mode_fast(76)
   ;; Keep each glyph's two draws adjacent so overlapping glyphs compose in
   ;; submission order. Neither pass requires copying the framebuffer.
   if subpixel {
      _activate_pipeline_target(_lcd_attenuate_pipeline)
      _push_rect_tex_direct(_local_vertex_map + _vertex_offset, x, y, w, h, u0, v0, u1, v1, color, _current_tex_index | 0x40000000)
      _vertex_offset += _VKR_VERT_STRIDE * 6
      _activate_pipeline_target(_lcd_ink_pipeline)
   }
   def index = subpixel ? _current_tex_index | 0x20000000 : _current_tex_index
   _push_rect_tex_direct(_local_vertex_map + _vertex_offset, x, y, w, h, u0, v0, u1, v1, color, index)
   _vertex_offset += _VKR_VERT_STRIDE * 6
   _use_default_triangle_pipeline()
   _ensure_ui_vertex_material_mode_fast(44)
   _prim_rect_quads += subpixel ? 2 : 1
   true
}

fn draw_rect_tex_uv(f64 x,
   f64 y,
   f64 w,
   f64 h,
   int tex_id,
   f64 u1,
   f64 v1,
   f64 u2,
   f64 v2,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Batches a textured rectangle with explicit UV coordinates."
   _draw_textured_rect_packed(x, y, w, h, tex_id, u1, v1, u2, v2, _pack_color(r, g, b, a))
}

fn draw_rect_tex_uv_rot(f64 cx,
   f64 cy,
   f64 w,
   f64 h,
   f64 rot_deg,
   int tex_id,
   f64 u1,
   f64 v1,
   f64 u2,
   f64 v2,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Batches a rotated textured rectangle around center using explicit UV coordinates."
   if !_begin_ui_triangle_stream(tex_id) { return 0 }
   if !_check_flush(_VKR_VERT_STRIDE * 6) { return 0 }
   _push_rect_tex_rot_direct(_local_vertex_map + _vertex_offset, cx, cy, w, h, rot_deg, u1, v1, u2, v2, _pack_color(r, g, b, a), _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 6
   _prim_rect_quads += 1
   0
}

mut int _ui_blend_op = 0
mut int _ui_blend_src = 1
mut int _ui_blend_dst = 3

fn set_blend_mode(int op, int fsrc=1, int fdst=3) bool {
   "Selects the Porter-Duff operator of later draw_vertices calls; factor codes as in core.os.render.blend_factors. Operator 0 restores the straight-alpha UI blend."
   def int prev = _ui_blend_op
   _ui_blend_op = op
   _ui_blend_src = fsrc
   _ui_blend_dst = fdst
   ;; Other draw paths keep the current pipeline; leave none of them on an
   ;; operator pipeline.
   if prev != 0 && op == 0 && vk_state.frame_open() { _use_default_triangle_pipeline() }
   true
}

fn draw_vertices(any p, int count, int tex_id) bool {
   "Bulk-uploads raw vertex data(packed vertex stride) to the local mapping."
   if !vk_state.frame_open() || count <= 0 || !p { return false }
   if is_int(tex_id) && tex_id >= 0 {
      if !_begin_ui_triangle_stream(tex_id) { return false }
   } else {
      if !_begin_ui_default_triangle_stream() { return false }
   }
   if _ui_blend_op != 0 {
      def ?handle bp = blend_op_pipeline(_ui_blend_op, _ui_blend_src, _ui_blend_dst)
      if bp { _activate_pipeline_target(bp) }
   }
   def bytes = count * _VKR_VERT_STRIDE
   if !_check_flush(bytes) { return false }
   def dst = _local_vertex_map + _vertex_offset
   __copy_mem(dst, p, bytes)
   _vertex_offset += bytes
   true
}

fn draw_vertices_raw(any p, int count, int tex_id=-1, ?handle pipe_override=0) bool {
   "Streams dynamic 3D triangle vertices preserving current PBR material, unlit flag, and pipeline override."
   if !vk_state.frame_open() || !_current_frame_cb || count <= 0 || !p { return false }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 3
      _flush()
   }
   def bytes = count * _VKR_VERT_STRIDE
   if !_check_flush(bytes) { return false }
   if is_int(tex_id) && tex_id >= 0 { bind_texture(tex_id) }
   def cb = _current_frame_cb
   if !_select_static_draw_pipeline(cb, false, 1.0, pipe_override, false) { return false }
   _bind_descriptors(cb)
   gibs_draw_owner(int(p),count)
   _sync_pc()
   def first_vert = _vertex_offset / _VKR_VERT_STRIDE
   def dst = _local_vertex_map + _vertex_offset
   simmd.prefetch_read(p, 3)
   simmd.prefetch_write(dst, 3)
   __copy_mem(dst, p, bytes)
   _vkr_bind_dynamic_vertex_buffer(cb)
   cmd_draw(cb, count, 1, first_vert, 0)
   vk_state.record_triangles(count)
   _vertex_offset += bytes
   _last_flush_offset = _vertex_offset
   vk_state.record_draw_call(true, true)
   true
}

;; Frame-stable dynamic uploads: [pointer, count, frame, first vertex] x 16.
def int _STABLE_SLOTS = 16
mut ?ptr _stable_tab = 0
mut int _stable_next = 0

fn _stable_find(int p, int count) int {
   if !_stable_tab { return -1 }
   def int frame = int(_total_frames)
   mut int i = 0
   while i < _STABLE_SLOTS {
      def ptr e = _stable_tab + i * 32
      if load64(e, 0) == p && load64(e, 8) == count && load64(e, 16) == frame { return int(load64(e, 24)) }
      i += 1
   }
   -1
}

fn _stable_keep(int p, int count, int first_vert) {
   if !_stable_tab {
      _stable_tab = malloc(_STABLE_SLOTS * 32)
      if !_stable_tab { return }
      memset(_stable_tab, 0, _STABLE_SLOTS * 32)
   }
   def ptr e = _stable_tab + _stable_next * 32
   store64(e, p, 0) store64(e, count, 8) store64(e, int(_total_frames), 16) store64(e, first_vert, 24)
   _stable_next = (_stable_next + 1) % _STABLE_SLOTS
}

fn draw_vertices_indexed_raw(any p,
   int count,
   int idx_buf,
   int ioff,
   int index_count,
   int index_type=0,
   int tex_id=-1,
   bool is_lines=false,
   f64 width=1.0,
   ?handle pipe_override=0,
   bool is_points=false,
   bool frame_stable=false) bool {
   "Streams dynamic vertices but draws them with an existing GPU index buffer."
   if !vk_state.frame_open() || !_current_frame_cb || count <= 0 || !p || !idx_buf || index_count <= 0 { return false }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 3
      _flush()
   }
   def bytes = count * _VKR_VERT_STRIDE
   if !_check_flush(bytes) { return false }
   if tex_id >= 0 { bind_texture(tex_id) }
   def cb = _current_frame_cb
   if !_select_static_draw_pipeline(cb, is_lines, width, pipe_override, is_points) { return false }
   _bind_descriptors(cb)
   gibs_draw_owner(int(p),count)
   _sync_pc()
   ;; A CPU-skinned mesh draws once per pass (depth, shadow, colour) from
   ;; the same vertices: the first draw this frame streams them, the rest
   ;; point back at that copy (the frame's stream never rewinds).
   mut int first_vert = _vertex_offset / _VKR_VERT_STRIDE
   mut bool reused = false
   if frame_stable {
      def int hit = _stable_find(int(p), count)
      if hit >= 0 { first_vert = hit reused = true }
   }
   if !reused {
      def dst = _local_vertex_map + _vertex_offset
      simmd.prefetch_read(p, 3)
      simmd.prefetch_write(dst, 3)
      __copy_mem(dst, p, bytes)
      if frame_stable { _stable_keep(int(p), count, first_vert) }
   }
   _vkr_bind_dynamic_vertex_buffer(cb)
   ;; Match the static indexed path: bind aligned index buffers at offset 0
   ;; and pass firstIndex to the draw, so dynamic and static draws sharing a
   ;; buffer keep the same index-buffer binding instead of thrashing it.
   def idx_size = (index_type == 1) ? 4 : 2
   def can_base_index = (ioff % idx_size) == 0
   def ibo_bind_off = can_base_index ? 0 : ioff
   def first_index = can_base_index ? int(ioff / idx_size) : 0
   if idx_buf != _last_static_ibuf || ibo_bind_off != _last_static_ibuf_off || index_type != _last_static_ibuf_type {
      cmd_bind_index_buffer(cb, idx_buf, ibo_bind_off, index_type)
      _last_static_ibuf = idx_buf
      _last_static_ibuf_off = ibo_bind_off
      _last_static_ibuf_type = index_type
   }
   stream.indexed(cb, index_count, first_index, first_vert)
   if !is_lines && !is_points { vk_state.record_triangles(index_count) }
   if !reused { _vertex_offset += bytes }
   _last_flush_offset = _vertex_offset
   vk_state.record_draw_call(true, true)
   true
}

fn draw_lines_raw(any p, int line_count, f64 line_width) bool {
   "Draws lines using pre-baked raw vertex buffer. Immediate line draw path."
   if !_line_pipeline { _ = _ensure_line_pipeline() }
   if !vk_state.frame_open() || line_count <= 0 || !p || !_line_pipeline { return false }
   if !_draw_static_cpu_copy(p, line_count * 2, true, line_width) { return false }
   _prim_raw_lines += line_count
   true
}

fn draw_points_raw(any p, int point_count, int tex_id=-1) bool {
   "Draws points using pre-baked raw vertex data. Immediate point-list path."
   if !_point_pipeline { _ = _ensure_point_pipeline() }
   if !vk_state.frame_open() || point_count <= 0 || !p || !_point_pipeline { return false }
   if tex_id >= 0 { bind_texture(tex_id) } else { bind_default_texture() }
   if !_draw_raw_stream_current_material(p, point_count, _point_pipeline) { return false }
   _prim_raw_points += point_count
   true
}

fn _draw_triangle_2d(f64 x1, f64 y1, f64 x2, f64 y2, f64 x3, f64 y3, f64 r, f64 g, f64 b, f64 a) any {
   if !_begin_default_stream_vertices(3) { return 0 }
   def c = _pack_color(r, g, b, a)
   def base = _local_vertex_map + _vertex_offset
   _vkr_store_vertex(base, 0, x1, y1, 0.0, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(base, 1, x2, y2, 0.0, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(base, 2, x3, y3, 0.0, 0.0, 0.0, c, _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 3
   0
}

@jit
fn draw_line_fast(f64 x1, f64 y1, f64 x2, f64 y2, f64 thickness, int color_u32) any {
   "Batches a smooth packed-color line using the SDF line pipeline."
   if !_prepare_sdf_line_vertices(6) { return 0 }
   __vkr_push_line_sdf(_local_vertex_map + _vertex_offset, x1, y1, x2, y2, thickness, color_u32)
   _vertex_offset += _VKR_VERT_STRIDE * 6
   _prim_line_quads += 1
   0
}

fn draw_line(f64 x1, f64 y1, f64 x2, f64 y2, f64 thickness, f64 r, f64 g, f64 b, f64 a) any {
   "Batches a smooth line using the SDF line pipeline."
   draw_line_fast(x1, y1, x2, y2, thickness, _pack_color(r, g, b, a))
}

fn draw_triangle_3d(f64 x1,
   f64 y1,
   f64 z1,
   f64 x2,
   f64 y2,
   f64 z2,
   f64 x3,
   f64 y3,
   f64 z3,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Batches a single colored 3D triangle(zero-alloc)."
   if !_bind_default_stream_vertices(3) { return 0 }
   def c = _pack_color(r, g, b, a)
   def base = _local_vertex_map + _vertex_offset
   _vkr_store_vertex(base, 0, x1, y1, z1, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(base, 1, x2, y2, z2, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(base, 2, x3, y3, z3, 0.0, 0.0, c, _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 3
   0
}

fn draw_quad_3d(f64 x1,
   f64 y1,
   f64 z1,
   f64 x2,
   f64 y2,
   f64 z2,
   f64 x3,
   f64 y3,
   f64 z3,
   f64 x4,
   f64 y4,
   f64 z4,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Batches a single colored 3D quad(zero-alloc)."
   if !_bind_default_stream_vertices(6) { return 0 }
   def c = _pack_color(r, g, b, a)
   def base_idx = _vertex_offset / _VKR_VERT_STRIDE
   _vkr_store_vertex(_local_vertex_map, base_idx + 0, x1, y1, z1, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(_local_vertex_map, base_idx + 1, x2, y2, z2, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(_local_vertex_map, base_idx + 2, x3, y3, z3, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(_local_vertex_map, base_idx + 3, x1, y1, z1, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(_local_vertex_map, base_idx + 4, x3, y3, z3, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(_local_vertex_map, base_idx + 5, x4, y4, z4, 0.0, 0.0, c, _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 6
   0
}

fn draw_rect_lines_2d(f64 x, f64 y, f64 w, f64 h, f64 thickness, f64 r, f64 g, f64 b, f64 a) any {
   "Batches a 2D rectangle outline as four smooth SDF lines."
   if w <= 0.0 || h <= 0.0 { return 0 }
   if !_prepare_sdf_line_vertices(24) { return 0 }
   def c = _pack_color(r, g, b, a)
   ;; Keep the stroke inside the rectangle like the OpenGL and software
   ;; outlines: a one-pixel border then covers one row instead of two halves.
   def f64 inset = min(thickness, min(w, h)) * 0.5
   def x0 = float(x) + inset
   def y0 = float(y) + inset
   def x1 = float(x) + float(w) - inset
   def y1 = float(y) + float(h) - inset
   def base = _local_vertex_map + _vertex_offset
   __vkr_push_line_sdf(base, x0, y0, x1, y0, thickness, c)
   __vkr_push_line_sdf(base + _VKR_VERT_STRIDE * 6, x1, y0, x1, y1, thickness, c)
   __vkr_push_line_sdf(base + _VKR_VERT_STRIDE * 12, x1, y1, x0, y1, thickness, c)
   __vkr_push_line_sdf(base + _VKR_VERT_STRIDE * 18, x0, y1, x0, y0, thickness, c)
   _vertex_offset += _VKR_VERT_STRIDE * 24
   _prim_line_quads += 4
   0
}

fn draw_chamfer_rect_2d(f64 x, f64 y, f64 w, f64 h, f64 rad, f64 r, f64 g, f64 b, f64 a) any {
   "Batches a 45-degree chamfered rectangle as one convex fan."
   if w <= 0.0 || h <= 0.0 { return 0 }
   if rad <= 0.0 { draw_rect(x, y, w, h, r, g, b, a) return 0 }
   if !_begin_default_stream_vertices(24) { return 0 }
   def c = _pack_color(r, g, b, a)
   def x0 = float(x)
   def y0 = float(y)
   def x1 = x0 + float(w)
   def y1 = y0 + float(h)
   def rr = float(rad)
   def cx = x0 + float(w) * 0.5
   def cy = y0 + float(h) * 0.5
   def p0x = x0 + rr def p0y = y0
   def p1x = x1 - rr def p1y = y0
   def p2x = x1 def p2y = y0 + rr
   def p3x = x1 def p3y = y1 - rr
   def p4x = x1 - rr def p4y = y1
   def p5x = x0 + rr def p5y = y1
   def p6x = x0 def p6y = y1 - rr
   def p7x = x0 def p7y = y0 + rr
   def base = _local_vertex_map + _vertex_offset
   _vkr_store_fan_step(base,  0, cx, cy, p0x, p0y, p1x, p1y, c)
   _vkr_store_fan_step(base,  3, cx, cy, p1x, p1y, p2x, p2y, c)
   _vkr_store_fan_step(base,  6, cx, cy, p2x, p2y, p3x, p3y, c)
   _vkr_store_fan_step(base,  9, cx, cy, p3x, p3y, p4x, p4y, c)
   _vkr_store_fan_step(base, 12, cx, cy, p4x, p4y, p5x, p5y, c)
   _vkr_store_fan_step(base, 15, cx, cy, p5x, p5y, p6x, p6y, c)
   _vkr_store_fan_step(base, 18, cx, cy, p6x, p6y, p7x, p7y, c)
   _vkr_store_fan_step(base, 21, cx, cy, p7x, p7y, p0x, p0y, c)
   _vertex_offset += _VKR_VERT_STRIDE * 24
   0
}

@inline
@jit
fn _vkr_store_fan_step(any base, int vi, f64 cx, f64 cy, f64 x0, f64 y0, f64 x1, f64 y1, int c) any {
   _vkr_store_vertex(base, vi + 0, cx, cy, 0.0, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(base, vi + 1, x0, y0, 0.0, 0.0, 0.0, c, _current_tex_index)
   _vkr_store_vertex(base, vi + 2, x1, y1, 0.0, 0.0, 0.0, c, _current_tex_index)
   0
}

fn draw_rounded_rect_2d(f64 x, f64 y, f64 w, f64 h, f64 radius, int segments, f64 r, f64 g, f64 b, f64 a) any {
   "Batches a filled rounded rectangle with four fan corners."
   if !vk_state.frame_open() { return 0 }
   if w <= 0.0 || h <= 0.0 { return 0 }
   if radius <= 0.0 { draw_rect(x, y, w, h, r, g, b, a) return 0 }
   segments = max(2, int(segments))
   def cs_count = max(2, int(segments / 4))
   def vert_count = 18 + cs_count * 12
   if !_begin_ui_default_triangle_stream() { return 0 }
   if !_check_flush(_VKR_VERT_STRIDE * vert_count) { return 0 }
   def c = _pack_color(r, g, b, a)
   def fx = float(x)
   def fy = float(y)
   def fw = float(w)
   def fh = float(h)
   def rr = float(radius)
   def base = _local_vertex_map + _vertex_offset
   _push_rect_tex_direct(base + 0 * _VKR_VERT_STRIDE,
      fx + rr,
      fy,
      fw - rr * 2.0,
      fh,
      0.0,
      0.0,
      0.0,
      0.0,
      c,
      _current_tex_index)
   _push_rect_tex_direct(base + 6 * _VKR_VERT_STRIDE,
      fx,
      fy + rr,
      rr,
      fh - rr * 2.0,
      0.0,
      0.0,
      0.0,
      0.0,
      c,
      _current_tex_index)
   _push_rect_tex_direct(base + 12 * _VKR_VERT_STRIDE,
      fx + fw - rr,
      fy + rr,
      rr,
      fh - rr * 2.0,
      0.0,
      0.0,
      0.0,
      0.0,
      c,
      _current_tex_index)
   def step = (PI * 0.5) / float(cs_count)
   def cs = cos(step)
   def sn = sin(step)
   mut vi = 18
   mut cx, cy = fx + rr, fy + rr
   mut ca0, sa0 = -1.0, 0.0
   mut i = 0
   while i < cs_count {
      def ca1, sa1 = ca0 * cs - sa0 * sn, sa0 * cs + ca0 * sn
      _vkr_store_fan_step(base, vi, cx, cy, cx + ca0 * rr, cy + sa0 * rr, cx + ca1 * rr, cy + sa1 * rr, c)
      ca0, sa0 = ca1, sa1 vi += 3 i += 1
   }
   cx, cy, ca0, sa0, i = fx + fw - rr, fy + rr, 0.0, -1.0, 0
   while i < cs_count {
      def ca1, sa1 = ca0 * cs - sa0 * sn, sa0 * cs + ca0 * sn
      _vkr_store_fan_step(base, vi, cx, cy, cx + ca0 * rr, cy + sa0 * rr, cx + ca1 * rr, cy + sa1 * rr, c)
      ca0, sa0 = ca1, sa1 vi += 3 i += 1
   }
   cx, cy, ca0, sa0, i = fx + fw - rr, fy + fh - rr, 1.0, 0.0, 0
   while i < cs_count {
      def ca1, sa1 = ca0 * cs - sa0 * sn, sa0 * cs + ca0 * sn
      _vkr_store_fan_step(base, vi, cx, cy, cx + ca0 * rr, cy + sa0 * rr, cx + ca1 * rr, cy + sa1 * rr, c)
      ca0, sa0 = ca1, sa1 vi += 3 i += 1
   }
   cx, cy, ca0, sa0, i = fx + rr, fy + fh - rr, 0.0, 1.0, 0
   while i < cs_count {
      def ca1, sa1 = ca0 * cs - sa0 * sn, sa0 * cs + ca0 * sn
      _vkr_store_fan_step(base, vi, cx, cy, cx + ca0 * rr, cy + sa0 * rr, cx + ca1 * rr, cy + sa1 * rr, c)
      ca0, sa0 = ca1, sa1 vi += 3 i += 1
   }
   _vertex_offset += _VKR_VERT_STRIDE * vert_count
   0
}

@jit
fn draw_fan_2d(f64 cx,
   f64 cy,
   f64 rx,
   f64 ry,
   int segments,
   f64 start_rad,
   f64 span_rad,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Batches a filled 2D triangle fan as raw vertices."
   if !vk_state.frame_open() { return 0 }
   segments = int(segments)
   if segments < 1 || rx <= 0.0 || ry <= 0.0 || span_rad == 0.0 { return 0 }
   if !_begin_ui_default_triangle_stream() { return 0 }
   def c = _pack_color(r, g, b, a)
   def max_batch = max(1, int(_vertex_capacity / (_VKR_VERT_STRIDE * 3)))
   def step = float(span_rad) / float(segments)
   def cs = cos(step)
   def sn = sin(step)
   mut ca0, sa0 = cos(start_rad), sin(start_rad)
   mut done = 0
   while done < segments {
      def batch = min(max_batch, segments - done)
      def bytes = _VKR_VERT_STRIDE * 3 * batch
      if !_check_flush(bytes) { return 0 }
      def base = _local_vertex_map + _vertex_offset
      simmd.prefetch_write(base, 3)
      mut vi = 0
      mut j = 0
      while j < batch {
         def ca1, sa1 = ca0 * cs - sa0 * sn, sa0 * cs + ca0 * sn
         _vkr_store_vertex(base, vi + 0, cx, cy, 0.0, 0.0, 0.0, c, _current_tex_index)
         _vkr_store_vertex(base, vi + 1, cx + ca0 * rx, cy + sa0 * ry, 0.0, 0.0, 0.0, c, _current_tex_index)
         _vkr_store_vertex(base, vi + 2, cx + ca1 * rx, cy + sa1 * ry, 0.0, 0.0, 0.0, c, _current_tex_index)
         ca0, sa0 = ca1, sa1
         vi += 3
         j += 1
      }
      _vertex_offset += bytes
      done += batch
   }
   0
}

@jit
fn _draw_curve_lines_rot(f64 cx,
   f64 cy,
   f64 rx,
   f64 ry,
   f64 start_rad,
   f64 span_rad,
   int steps,
   f64 thickness,
   int c) any {
   def max_batch = max(1, int(_vertex_capacity / (_VKR_VERT_STRIDE * 6)))
   def step = float(span_rad) / float(steps)
   def cs = cos(step)
   def sn = sin(step)
   mut ca0, sa0 = cos(start_rad), sin(start_rad)
   mut px, py = cx + ca0 * rx, cy + sa0 * ry
   mut done = 0
   while done < steps {
      def batch = min(max_batch, steps - done)
      def bytes = batch * _VKR_VERT_STRIDE * 6
      if !_prepare_sdf_line_vertices(batch * 6) { return 0 }
      def base = _local_vertex_map + _vertex_offset
      simmd.prefetch_write(base, 3)
      mut vi = 0
      mut j = 0
      while j < batch {
         def ca1, sa1 = ca0 * cs - sa0 * sn, sa0 * cs + ca0 * sn
         def nx, ny = cx + ca1 * rx, cy + sa1 * ry
         __vkr_push_line_sdf(base + vi * _VKR_VERT_STRIDE, px, py, nx, ny, thickness, c)
         ca0, sa0 = ca1, sa1
         px, py = nx, ny
         vi += 6
         j += 1
      }
      _vertex_offset += bytes
      done += batch
   }
   0
}

@jit
fn draw_ellipse_lines_2d(f64 cx,
   f64 cy,
   f64 rx,
   f64 ry,
   f64 thickness,
   int segments,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Batches an outlined ellipse as thick 2D line quads."
   if !vk_state.frame_open() { return 0 }
   segments = int(segments)
   if segments < 2 || rx <= 0.0 || ry <= 0.0 { return 0 }
   _bind_default_texture_fast()
   _draw_curve_lines_rot(cx, cy, rx, ry, 0.0, TAU, segments, thickness, _pack_color(r, g, b, a))
}

@jit
fn draw_arc_2d(f64 cx,
   f64 cy,
   f64 radius,
   f64 start_rad,
   f64 span_rad,
   f64 thickness,
   int steps,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Batches an arc as thick 2D line quads."
   if !vk_state.frame_open() { return 0 }
   steps = int(steps)
   if steps < 1 || radius <= 0.0 || span_rad == 0.0 { return 0 }
   _bind_default_texture_fast()
   _draw_curve_lines_rot(cx, cy, radius, radius, start_rad, span_rad, steps, thickness, _pack_color(r, g, b, a))
}

@jit
fn draw_sector_2d(f64 cx,
   f64 cy,
   f64 inner_radius,
   f64 outer_radius,
   f64 start_rad,
   f64 span_rad,
   int steps,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Batches a filled ring sector as raw vertices."
   if _draw_gui_trace_enabled() && _ui_sector_trace_hits < 12 {
      ui_profile.print_text("[vk:gui-sector] open=" + to_str(vk_state.frame_open()) + " steps=" + to_str(steps) + " r=" + to_str(inner_radius) + ".." + to_str(outer_radius) + " offset=" + to_str(_vertex_offset) + " unlit=" + to_str(_current_is_unlit) + " mask=" + to_str(_last_is_mask))
      _ui_sector_trace_hits += 1
   }
   if !vk_state.frame_open() { return 0 }
   steps = int(steps)
   if steps < 1 || outer_radius <= inner_radius || span_rad == 0.0 { return 0 }
   ;; High-resolution wedges share the ring pipeline. Encode their
   ;; bisector and negative half angle in the two unused normal lanes.
   if steps>=12 && span_rad>0.0 && span_rad<=3.141592654 && (_ring_pipeline || _ensure_ring_pipeline()) && _prepare_sdf_draw(_ring_pipeline) {
      __vkr_push_rect_sdf(_local_vertex_map+_vertex_offset,
         cx-outer_radius,cy-outer_radius,outer_radius*2.0,outer_radius*2.0,
         _pack_color(r,g,b,a),inner_radius/outer_radius,start_rad+span_rad*0.5,-span_rad*0.5)
      _vertex_offset+=_VKR_VERT_STRIDE*6
      return 1
   }
   if !_begin_ui_default_triangle_stream() { return 0 }
   def c = _pack_color(r, g, b, a)
   def max_batch = max(1, int(_vertex_capacity / (_VKR_VERT_STRIDE * 6)))
   def step = float(span_rad) / float(steps)
   def cs = cos(step)
   def sn = sin(step)
   mut ca0, sa0 = cos(start_rad), sin(start_rad)
   mut ix0, iy0 = cx + ca0 * inner_radius, cy + sa0 * inner_radius
   mut ox0, oy0 = cx + ca0 * outer_radius, cy + sa0 * outer_radius
   mut done = 0
   while done < steps {
      def batch = min(max_batch, steps - done)
      def bytes = _VKR_VERT_STRIDE * 6 * batch
      if !_check_flush(bytes) { return 0 }
      def base = _local_vertex_map + _vertex_offset
      simmd.prefetch_write(base, 3)
      mut vi = 0
      mut j = 0
      while j < batch {
         def ca1, sa1 = ca0 * cs - sa0 * sn, sa0 * cs + ca0 * sn
         def ix1 = cx + ca1 * inner_radius def iy1 = cy + sa1 * inner_radius
         def ox1 = cx + ca1 * outer_radius def oy1 = cy + sa1 * outer_radius
         _vkr_store_vertex(base, vi + 0, ox0, oy0, 0.0, 0.0, 0.0, c, _current_tex_index)
         _vkr_store_vertex(base, vi + 1, ix0, iy0, 0.0, 0.0, 0.0, c, _current_tex_index)
         _vkr_store_vertex(base, vi + 2, ox1, oy1, 0.0, 0.0, 0.0, c, _current_tex_index)
         _vkr_store_vertex(base, vi + 3, ix0, iy0, 0.0, 0.0, 0.0, c, _current_tex_index)
         _vkr_store_vertex(base, vi + 4, ix1, iy1, 0.0, 0.0, 0.0, c, _current_tex_index)
         _vkr_store_vertex(base, vi + 5, ox1, oy1, 0.0, 0.0, 0.0, c, _current_tex_index)
         ca0, sa0 = ca1, sa1
         ix0, iy0 = ix1, iy1
         ox0, oy0 = ox1, oy1
         vi += 6
         j += 1
      }
      _vertex_offset += bytes
      done += batch
   }
   0
}

@jit
fn draw_star_2d(f64 cx,
   f64 cy,
   f64 inner_radius,
   f64 outer_radius,
   int pts,
   f64 rotation_rad,
   f64 r,
   f64 g,
   f64 b,
   f64 a) any {
   "Batches a filled star as raw vertices."
   if !vk_state.frame_open() { return 0 }
   pts = int(pts)
   if pts < 2 || outer_radius <= 0.0 { return 0 }
   if inner_radius <= 0.0 { inner_radius = outer_radius * 0.5 }
   def total = pts * 2
   if !_begin_ui_default_triangle_stream() { return 0 }
   def c = _pack_color(r, g, b, a)
   def max_batch = max(1, int(_vertex_capacity / (_VKR_VERT_STRIDE * 3)))
   def step = TAU / float(total)
   def cs = cos(step)
   def sn = sin(step)
   mut ca0, sa0 = cos(rotation_rad), sin(rotation_rad)
   mut done = 0
   while done < total {
      def batch = min(max_batch, total - done)
      def bytes = _VKR_VERT_STRIDE * 3 * batch
      if !_check_flush(bytes) { return 0 }
      def base = _local_vertex_map + _vertex_offset
      simmd.prefetch_write(base, 3)
      mut vi = 0
      mut j = 0
      while j < batch {
         def i = done + j
         def ca1 = ca0 * cs - sa0 * sn
         def sa1 = sa0 * cs + ca0 * sn
         def r0 = (i % 2 == 0) ? outer_radius : inner_radius
         def r1 = (i % 2 == 0) ? inner_radius : outer_radius
         _vkr_store_vertex(base, vi + 0, cx, cy, 0.0, 0.0, 0.0, c, _current_tex_index)
         _vkr_store_vertex(base, vi + 1, cx + ca0 * r0, cy + sa0 * r0, 0.0, 0.0, 0.0, c, _current_tex_index)
         _vkr_store_vertex(base, vi + 2, cx + ca1 * r1, cy + sa1 * r1, 0.0, 0.0, 0.0, c, _current_tex_index)
         ca0, sa0 = ca1, sa1
         vi += 3
         j += 1
      }
      _vertex_offset += bytes
      done += batch
   }
   0
}

fn draw_line_3d(f64 x1, f64 y1, f64 z1, f64 x2, f64 y2, f64 z2, f64 thickness, f64 r, f64 g, f64 b, f64 a) any {
   "Batches a solid 3D extruded box(rectangular prism) along the line segment."
   if !vk_state.frame_open() { return 0 }
   _bind_default_texture_fast()
   def dx, dy = float(x2) - float(x1), float(y2) - float(y1)
   def dz = float(z2) - float(z1)
   def len = sqrt(dx*dx + dy*dy + dz*dz)
   if len < 0.0001 { return 0 }
   if !_check_flush(_VKR_VERT_STRIDE * 36) { return 0 }
   def nx = dx / len def ny = dy / len def nz = dz / len
   mut ux, uy, uz = 0.0, 0.0, 0.0
   def abs_ny = abs(ny)
   if abs_ny > 0.9 { ux = 1.0 uy = 0.0 uz = 0.0 } elif abs(nx) > abs(nz) {
      ux, uy = -nz, 0.0
      uz = nx
   } else {
      ux, uy = nz, 0.0
      uz = -nx
   }
   def ul = sqrt(ux*ux + uy*uy + uz*uz)
   if ul > 0.0001 {
      ux, uy = ux / ul, uy / ul
      uz = uz / ul
   }
   def vx, vy = ny * uz - nz * uy, nz * ux - nx * uz
   def vz = nx * uy - ny * ux
   def hs = float(thickness) * 0.5
   def fx1 = float(x1) def fy1 = float(y1) def fz1 = float(z1)
   def fx2 = float(x2) def fy2 = float(y2) def fz2 = float(z2)
   def c = _pack_color(r, g, b, a)
   def u1x = -ux*hs def u1y = -uy*hs def u1z = -uz*hs
   def u2x =  ux*hs def u2y =  uy*hs def u2z =  uz*hs
   def v1x = -vx*hs def v1y = -vy*hs def v1z = -vz*hs
   def v2x =  vx*hs def v2y =  vy*hs def v2z =  vz*hs
   def a1x = fx1+u1x+v1x def a1y = fy1+u1y+v1y def a1z = fz1+u1z+v1z
   def a2x = fx1+u2x+v1x def a2y = fy1+u2y+v1y def a2z = fz1+u2z+v1z
   def a3x = fx1+u2x+v2x def a3y = fy1+u2y+v2y def a3z = fz1+u2z+v2z
   def a4x = fx1+u1x+v2x def a4y = fy1+u1y+v2y def a4z = fz1+u1z+v2z
   def b1x = fx2+u1x+v1x def b1y = fy2+u1y+v1y def b1z = fz2+u1z+v1z
   def b2x = fx2+u2x+v1x def b2y = fy2+u2y+v1y def b2z = fz2+u2z+v1z
   def b3x = fx2+u2x+v2x def b3y = fy2+u2y+v2y def b3z = fz2+u2z+v2z
   def b4x = fx2+u1x+v2x def b4y = fy2+u1y+v2y def b4z = fz2+u1z+v2z
   def base = _local_vertex_map + _vertex_offset
   _vkr_store_vertex(base,  0, a1x,a1y,a1z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  1, a2x,a2y,a2z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  2, a3x,a3y,a3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  3, a1x,a1y,a1z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  4, a3x,a3y,a3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  5, a4x,a4y,a4z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  6, b1x,b1y,b1z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  7, b3x,b3y,b3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  8, b2x,b2y,b2z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  9, b1x,b1y,b1z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 10, b4x,b4y,b4z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 11, b3x,b3y,b3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 12, a1x,a1y,a1z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 13, b1x,b1y,b1z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 14, b2x,b2y,b2z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 15, a1x,a1y,a1z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 16, b2x,b2y,b2z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 17, a2x,a2y,a2z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 18, a2x,a2y,a2z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 19, b2x,b2y,b2z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 20, b3x,b3y,b3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 21, a2x,a2y,a2z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 22, b3x,b3y,b3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 23, a3x,a3y,a3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 24, a3x,a3y,a3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 25, b3x,b3y,b3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 26, b4x,b4y,b4z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 27, a3x,a3y,a3z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 28, b4x,b4y,b4z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 29, a4x,a4y,a4z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 30, a4x,a4y,a4z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 31, b4x,b4y,b4z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 32, b1x,b1y,b1z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 33, a4x,a4y,a4z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 34, b1x,b1y,b1z, 0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 35, a1x,a1y,a1z, 0,0, c, _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 36
   0
}

@inline
fn _draw_xz_line_3d_fast(f64 x1, f64 z1, f64 x2, f64 z2, f64 thick, int c) any {
   def dx, dz = float(x2) - float(x1), float(z2) - float(z1)
   def len = sqrt(dx*dx + dz*dz)
   if len < 0.0001 { return 0 }
   def nx = dx / len def nz = dz / len
   def hs = float(thick) * 0.5
   def uy = hs
   def vx = -nz * hs def vz = nx * hs
   def fx1 = float(x1) def fz1 = float(z1)
   def fx2 = float(x2) def fz2 = float(z2)
   if !_check_flush(_VKR_VERT_STRIDE * 36) { return 0 }
   def base = _local_vertex_map + _vertex_offset
   _vkr_store_vertex(base,  0,  fx1+vx-uy, -hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  1,  fx1-vx-uy, -hs,   fz1-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  2,  fx1-vx+uy,  hs,   fz1-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  3,  fx1+vx-uy, -hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  4,  fx1-vx+uy,  hs,   fz1-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  5,  fx1+vx+uy,  hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  6,  fx2+vx-uy, -hs,   fz2+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  7,  fx2-vx+uy,  hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  8,  fx2-vx-uy, -hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base,  9,  fx2+vx-uy, -hs,   fz2+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 10,  fx2+vx+uy,  hs,   fz2+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 11,  fx2-vx+uy,  hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 12,  fx1+vx-uy, -hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 13,  fx2+vx-uy, -hs,   fz2+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 14,  fx2-vx-uy, -hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 15,  fx1+vx-uy, -hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 16,  fx2-vx-uy, -hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 17,  fx1-vx-uy, -hs,   fz1-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 18,  fx1+vx+uy,  hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 19,  fx2+vx+uy,  hs,   fz2+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 20,  fx2-vx+uy,  hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 21,  fx1+vx+uy,  hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 22,  fx2-vx+uy,  hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 23,  fx1-vx+uy,  hs,   fz1-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 24,  fx1-vx-uy, -hs,   fz1-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 25,  fx2-vx-uy, -hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 26,  fx2-vx+uy,  hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 27,  fx1-vx-uy, -hs,   fz1-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 28,  fx2-vx+uy,  hs,   fz2-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 29,  fx1-vx+uy,  hs,   fz1-vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 30,  fx1+vx-uy, -hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 31,  fx2+vx+uy,  hs,   fz2+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 32,  fx2+vx-uy, -hs,   fz2+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 33,  fx1+vx-uy, -hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 34,  fx1+vx+uy,  hs,   fz1+vz,    0,0, c, _current_tex_index)
   _vkr_store_vertex(base, 35,  fx2+vx+uy,  hs,   fz2+vz,    0,0, c, _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 36
   0
}

fn draw_grid_3d(f64 size, f64 step) any {
   "Draws an infinite-style 3D grid on the XZ plane."
   if !vk_state.frame_open() { return 0 }
   _bind_default_texture_fast()
   def s, c = float(size), _pack_color(0.2, 0.2, 0.4, 0.5)
   mut gx = -s
   while gx <= s {
      _draw_xz_line_3d_fast(gx, -s, gx, s,  0.03, c)
      _draw_xz_line_3d_fast(-s,  gx, s, gx, 0.03, c)
      gx += float(step)
   }
   0
}

@inline
fn _cube_face_emit_store(any base, int vi,
   f64 x0, f64 y0, f64 z0, f64 x1, f64 y1, f64 z1,
   f64 x2, f64 y2, f64 z2, f64 x3, f64 y3, f64 z3,
   int c, int tex_id, f64 nx, f64 ny, f64 nz) any {
   _vkr_store_vertex(base, vi + 0, x0, y0, z0, 0, 0, c, tex_id, nx, ny, nz)
   _vkr_store_vertex(base, vi + 1, x1, y1, z1, 1, 1, c, tex_id, nx, ny, nz)
   _vkr_store_vertex(base, vi + 2, x2, y2, z2, 1, 0, c, tex_id, nx, ny, nz)
   _vkr_store_vertex(base, vi + 3, x0, y0, z0, 0, 0, c, tex_id, nx, ny, nz)
   _vkr_store_vertex(base, vi + 4, x3, y3, z3, 0, 1, c, tex_id, nx, ny, nz)
   _vkr_store_vertex(base, vi + 5, x1, y1, z1, 1, 1, c, tex_id, nx, ny, nz)
   0
}

@inline
fn _mesh_axes_emit_box(any base, f64 sx, f64 sy, f64 sz, int c) any {
   _cube_face_emit_store(base, 0, -0.5 * sx, -0.5 * sy, 0.5 * sz, 0.5 * sx, 0.5 * sy, 0.5 * sz, 0.5 * sx, -0.5 * sy, 0.5 * sz, -0.5 * sx, 0.5 * sy, 0.5 * sz, c, 0, 0, 0, 1)
   _cube_face_emit_store(base, 6, 0.5 * sx, -0.5 * sy, -0.5 * sz, -0.5 * sx, 0.5 * sy, -0.5 * sz, -0.5 * sx, -0.5 * sy, -0.5 * sz, 0.5 * sx, 0.5 * sy, -0.5 * sz, c, 0, 0, 0, -1)
   _cube_face_emit_store(base, 12, 0.5 * sx, -0.5 * sy, 0.5 * sz, 0.5 * sx, 0.5 * sy, -0.5 * sz, 0.5 * sx, -0.5 * sy, -0.5 * sz, 0.5 * sx, 0.5 * sy, 0.5 * sz, c, 0, 1, 0, 0)
   _cube_face_emit_store(base, 18, -0.5 * sx, -0.5 * sy, -0.5 * sz, -0.5 * sx, 0.5 * sy, 0.5 * sz, -0.5 * sx, -0.5 * sy, 0.5 * sz, -0.5 * sx, 0.5 * sy, -0.5 * sz, c, 0, -1, 0, 0)
   _cube_face_emit_store(base, 24, -0.5 * sx, 0.5 * sy, -0.5 * sz, 0.5 * sx, 0.5 * sy, 0.5 * sz, -0.5 * sx, 0.5 * sy, 0.5 * sz, 0.5 * sx, 0.5 * sy, -0.5 * sz, c, 0, 0, 1, 0)
   _cube_face_emit_store(base, 30, -0.5 * sx, -0.5 * sy, 0.5 * sz, 0.5 * sx, -0.5 * sy, -0.5 * sz, -0.5 * sx, -0.5 * sy, -0.5 * sz, 0.5 * sx, -0.5 * sy, 0.5 * sz, c, 0, 0, -1, 0)
   0
}

fn mesh_build_axes_3d(f64 gizmo_len, f64 cube_sz) any {
   "Builds one combined 3-bar axis mesh centered on origin. Returns {ptr, cnt}."
   def L, T = float(gizmo_len), float(cube_sz)
   def total = 36 * 3
   def buf = malloc(total * VERTEX_STRIDE)
   if !buf { return 0 }
   def base0, base1 = buf, buf + 36 * VERTEX_STRIDE
   def base2 = buf + 72 * VERTEX_STRIDE
   _mesh_axes_emit_box(base0, L * 2.0, T, T, color_pack(1.0, 0.15, 0.05, 1.0))
   _mesh_axes_emit_box(base1, T, L * 2.0, T, color_pack(0.15, 1.0, 0.05, 1.0))
   _mesh_axes_emit_box(base2, T, T, L * 2.0, color_pack(0.05, 0.15, 1.0, 1.0))
   return {"ptr": buf, "cnt": total}
}

fn _cube_emit_rotated_vertex(any base, int i,
   f64 fx, f64 fy, f64 fz,
   f64 cx, f64 sx, f64 cy, f64 sy, f64 cz, f64 sz,
   f64 px, f64 py, f64 pz, f64 u, f64 tv,
   f64 nx, f64 ny, f64 nz, int color, int tex_index) any {
   def py1 = py * cx - pz * sx
   def pz1 = py * sx + pz * cx
   def px2 = px * cy + pz1 * sy
   def pz2 = -px * sy + pz1 * cy
   def px3 = px2 * cz - py1 * sz
   def py3 = px2 * sz + py1 * cz
   def ny1 = ny * cx - nz * sx
   def nz1 = ny * sx + nz * cx
   def nx2 = nx * cy + nz1 * sy
   def nz2 = -nx * sy + nz1 * cy
   def nx3 = nx2 * cz - ny1 * sz
   def ny3 = nx2 * sz + ny1 * cz
   _vkr_store_vertex(base, i, fx + px3, fy + py3, fz + pz2,
      u, tv, color, tex_index, nx3, ny3, nz2)
   0
}

fn draw_cube_3d(f64 x,
   f64 y,
   f64 z,
   f64 size,
   f64 rx=0.0,
   f64 ry=0.0,
   f64 rz=0.0,
   any r=1.0,
   f64 g=1.0,
   f64 b=1.0,
   f64 a=1.0,
   int tex_id=-1) any {
   "Batches a colored 3D cube with explicit XYZ rotation."
   if !vk_state.frame_open() { return 0 }
   def nc_pipe = _get_nocull_pipeline()
   mut want_pipe = _target_pipeline
   if nc_pipe != 0 { want_pipe = nc_pipe }
   if _current_is_unlit == 0 || _target_pipeline != want_pipe {
      _flush_reason = 4
      _flush()
      _current_is_unlit = 1
      _last_is_unlit = 1
      _pc_dirty = true
      _target_pipeline = want_pipe
      set_unlit(true)
      set_target_pipeline(want_pipe)
      _use_custom_pc = 0
   } elif _use_custom_pc != 0 {
      _use_custom_pc = 0
      _pc_dirty = true
   }
   def tid = (tex_id < 0) ? _default_texture : tex_id
   bind_texture(tid)
   if !_check_flush(_VKR_VERT_STRIDE * 36) { return 0 }
   def c = is_int(r) ? r : _pack_color(r, g, b, a)
   def base = _local_vertex_map + _vertex_offset
   def s = float(size) * 0.5
   def fx = float(x) def fy = float(y) def fz = float(z)
   if rx == 0.0 && ry == 0.0 && rz == 0.0 {
      def x0 = fx - s def x1 = fx + s
      def y0 = fy - s def y1 = fy + s
      def z0 = fz - s def z1 = fz + s
      _cube_face_emit_store(base, 0, x0, y0, z1, x1, y1, z1, x1, y0, z1, x0, y1, z1, c, _current_tex_index,  0,  0,  1)
      _cube_face_emit_store(base, 6, x1, y0, z0, x0, y1, z0, x0, y0, z0, x1, y1, z0, c, _current_tex_index,  0,  0, -1)
      _cube_face_emit_store(base, 12, x1, y0, z1, x1, y1, z0, x1, y0, z0, x1, y1, z1, c, _current_tex_index,  1,  0,  0)
      _cube_face_emit_store(base, 18, x0, y0, z0, x0, y1, z1, x0, y0, z1, x0, y1, z0, c, _current_tex_index, -1,  0,  0)
      _cube_face_emit_store(base, 24, x0, y1, z0, x1, y1, z1, x0, y1, z1, x1, y1, z0, c, _current_tex_index,  0,  1,  0)
      _cube_face_emit_store(base, 30, x0, y0, z1, x1, y0, z0, x0, y0, z0, x1, y0, z1, c, _current_tex_index,  0, -1,  0)
      _vertex_offset += _VKR_VERT_STRIDE * 36
      return 0
   }
   def cx = cos(rx) def sx = sin(rx)
   def cy = cos(ry) def sy = sin(ry)
   def cz = cos(rz) def sz = sin(rz)
   _cube_emit_rotated_vertex(base,  0, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s, -s,  s, 0, 0, 0, 0,  1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base,  1, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s,  s,  s, 1, 1, 0, 0,  1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base,  2, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s, -s,  s, 1, 0, 0, 0,  1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base,  3, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s, -s,  s, 0, 0, 0, 0,  1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base,  4, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s,  s,  s, 0, 1, 0, 0,  1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base,  5, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s,  s,  s, 1, 1, 0, 0,  1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base,  6, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s, -s, -s, 0, 0, 0, 0, -1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base,  7, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s,  s, -s, 1, 1, 0, 0, -1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base,  8, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s, -s, -s, 1, 0, 0, 0, -1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base,  9, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s, -s, -s, 0, 0, 0, 0, -1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 10, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s,  s, -s, 0, 1, 0, 0, -1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 11, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s,  s, -s, 1, 1, 0, 0, -1, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 12, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s, -s,  s, 0, 0, 1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 13, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s,  s, -s, 1, 1, 1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 14, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s, -s, -s, 1, 0, 1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 15, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s, -s,  s, 0, 0, 1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 16, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s,  s,  s, 0, 1, 1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 17, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s,  s, -s, 1, 1, 1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 18, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s, -s, -s, 0, 0, -1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 19, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s,  s,  s, 1, 1, -1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 20, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s, -s,  s, 1, 0, -1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 21, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s, -s, -s, 0, 0, -1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 22, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s,  s, -s, 0, 1, -1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 23, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s,  s,  s, 1, 1, -1, 0, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 24, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s,  s, -s, 0, 0, 0, 1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 25, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s,  s,  s, 1, 1, 0, 1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 26, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s,  s,  s, 0, 1, 0, 1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 27, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s,  s, -s, 0, 0, 0, 1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 28, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s,  s, -s, 1, 0, 0, 1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 29, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s,  s,  s, 1, 1, 0, 1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 30, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s, -s,  s, 0, 0, 0, -1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 31, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s, -s, -s, 1, 1, 0, -1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 32, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s, -s, -s, 0, 1, 0, -1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 33, fx, fy, fz, cx, sx, cy, sy, cz, sz, -s, -s,  s, 0, 0, 0, -1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 34, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s, -s,  s, 1, 0, 0, -1, 0, c, _current_tex_index)
   _cube_emit_rotated_vertex(base, 35, fx, fy, fz, cx, sx, cy, sy, cz, sz,  s, -s, -s, 1, 1, 0, -1, 0, c, _current_tex_index)
   _vertex_offset += _VKR_VERT_STRIDE * 36
   0
}

fn draw_line_strip_2d(f64 x, f64 y, f64 w, f64 h, list history, f64 scale, f64 r, f64 g, f64 b, f64 a) any {
   "Batches a UI line strip from a history list."
   if !vk_state.frame_open() { return 0 }
   if !_begin_ui_default_triangle_stream() { return 0 }
   def count = history.len
   if count < 2 { return 0 }
   if !_check_flush((count-1) * (_VKR_VERT_STRIDE * 6)) { return 0 }
   def c = _pack_color(r, g, b, a)
   def dcount = float(count - 1)
   def step = float(w) / dcount
   def fh = float(h) def fx = float(x) def fy = float(y)
   def fs = float(scale)
   def th = 1.0
   mut int base_idx = _vertex_offset / _VKR_VERT_STRIDE
   mut int i = 0
   mut f64 v1 = float(history.get(0, 0)) * fs
   if v1 > 1.0 { v1 = 1.0 }
   while i < count - 1 {
      def int next_i = i + 1
      mut f64 v2 = float(history.get(next_i, 0)) * fs
      if v2 > 1.0 { v2 = 1.0 }
      def px1, py1 = fx + float(i) * step, fy + fh * (1.0 - v1)
      def px2, py2 = fx + float(next_i) * step, fy + fh * (1.0 - v2)
      _vkr_store_vertex(_local_vertex_map, base_idx + 0, px1, py1 - th, 0.0, 0.0, 0.0, c, _current_tex_index)
      _vkr_store_vertex(_local_vertex_map, base_idx + 1, px1, py1 + th, 0.0, 0.0, 0.0, c, _current_tex_index)
      _vkr_store_vertex(_local_vertex_map, base_idx + 2, px2, py2 + th, 0.0, 0.0, 0.0, c, _current_tex_index)
      _vkr_store_vertex(_local_vertex_map, base_idx + 3, px1, py1 - th, 0.0, 0.0, 0.0, c, _current_tex_index)
      _vkr_store_vertex(_local_vertex_map, base_idx + 4, px2, py2 + th, 0.0, 0.0, 0.0, c, _current_tex_index)
      _vkr_store_vertex(_local_vertex_map, base_idx + 5, px2, py2 - th, 0.0, 0.0, 0.0, c, _current_tex_index)
      base_idx += 6
      v1 = v2
      i += 1
   }
   _vertex_offset = base_idx * _VKR_VERT_STRIDE
   0
}

fn draw_static_buffer(dict sbuf, bool is_lines=false, f64 width=1.0, ?handle pipe_override=0, bool is_points=false) bool {
   "Records a draw command for a static GPU buffer. Must be called inside a frame."
   if !vk_state.frame_open() || !is_dict(sbuf) { return false }
   def cpu = sbuf.get("cpu_ptr", 0)
   def cpu_count = int(sbuf.get("cpu_count", 0))
   if cpu && cpu_count > 0 { return _draw_static_cpu_copy(cpu, cpu_count, is_lines, width, pipe_override, is_points) }
   def buf = sbuf.get("handle", 0)
   def voff = sbuf.get("offset", 0)
   def count = sbuf.get("count", 0)
   if !buf || count <= 0 { return false }
   draw_static_buffer_raw(buf, voff, count, is_lines, width, pipe_override, is_points)
}

fn draw_static_buffer_raw(int buf,
   any voff,
   int count,
   bool is_lines=false,
   f64 width=1.0,
   ?handle pipe_override=0,
   bool is_points=false) bool {
   "Records a draw command for a static GPU vertex buffer using raw Vulkan handles."
   if !vk_state.frame_open() || !_current_frame_cb || !buf || count <= 0 { return false }
   gibs_draw_owner(int(buf),int(voff))
   def cb = _begin_static_draw(is_lines, width, pipe_override, is_points)
   if !cb { return false }
   def first_vertex = _bind_static_vertex_buffer(cb, buf, voff)
   if first_vertex < 0 { return false }
   cmd_draw(cb, count, 1, first_vertex, 0)
   if !is_lines && !is_points { vk_state.record_triangles(count) }
   vk_state.record_static_vertices(count)
   vk_state.record_draw_call(false, false)
   true
}

fn draw_prepared(dict sbuf, ptr commands, int count) bool {
   "Submit count tightly packed VkDrawIndexedIndirectCommand records from
   geometry.indirect against one bound triangle mesh. Indices and base
   vertices are relative to the mesh. Validate all spans before drawing."
   if count==0 { return true }
   if !commands || count<0 || !vk_state.frame_open() { return false }
   def vbo=sbuf.get("handle",0)
   def ibo=sbuf.get("ibuf",0)
   def limit=int(sbuf.get("index_count",0))
   if !vbo || !ibo || limit<=0 { return false }
   mut i=0
   while i<count {
      def off=i*20
      def n=load32_h(commands,off)
      def first=load32_h(commands,off+8)
      if n<0 || first<0 || first>limit || n>limit-first { return false }
      i+=1
   }
   gibs_draw_owner(int(vbo),int(sbuf.get("offset",0)))
   def cb=_begin_static_draw(false,1.0,0,false)
   if !cb { return false }
   def vertex=_bind_static_vertex_buffer(cb,vbo,sbuf.get("offset",0))
   if vertex<0 { return false }
   def first=_bind_static_index_buffer(cb,ibo,sbuf.get("ioffset",0),sbuf.get("index_type_u32",false) ? 1 : 0)
   i=0
   while i<count {
      def off=i*20
      def n=load32_h(commands,off)
      def instances=load32_h(commands,off+4)
      if n>0 && instances>0 {
         def start=first+load32_h(commands,off+8)
         def offset=vertex+load32_h(commands,off+12)
         def instance=load32_h(commands,off+16)
         if instances==1 && instance==0 { stream.indexed(cb,n,start,offset) }
         else { cmd_draw_indexed(cb,n,instances,start,offset,instance) }
         vk_state.record_triangles(n*instances)
         vk_state.record_static_vertices(n*instances)
         vk_state.record_draw_call(false,true)
      }
      i+=1
   }
   true
}

fn draw_block_grass(?handle pipe,int near,int mid) bool {
   "Two bands of grass from vertex numbers alone, inside block_view; the instance number tells the band."
   if !vk_state.frame_open() || !pipe { return false }
   def cb=_begin_static_draw(false,1.0,pipe,false)
   if !cb { return false }
   cmd_draw(cb,near,1,0,0)
   cmd_draw(cb,mid,1,0,1)
   vk_state.record_draw_call(false,true)
   vk_state.record_draw_call(false,true)
   true
}

fn draw_painted_trees(?handle pipe,ptr items,int count) bool {
   "The painted trees of `count` chunks, inside block_view. An item is 32 bytes: x and z of the chunk (f32), alpha word, vertices of a tree, trees, first instance."
   if !vk_state.frame_open() || !_current_frame_cb || !pipe || !items || count<=0 || _is_wireframe { return false }
   def ptr model=_current_model,pc=_pc_buffer
   if !model || !pc { return false }
   def f64 ax=load32_f32(model,0),ay=load32_f32(model,4),az=load32_f32(model,8)
   def f64 cx=load32_f32(model,32),cy=load32_f32(model,36),cz=load32_f32(model,40)
   def f64 tx=load32_f32(model,48),ty=load32_f32(model,52),tz=load32_f32(model,56)
   mut bool ready=false
   for i in range(count) {
      def ptr at=items+32*i
      def int alpha=load32(at,8),verts=load32(at,12),trees=load32(at,16)
      def f64 x=load32_f32(at,0),z=load32_f32(at,4)
      store32_f32(model,ax*x+cx*z+tx,48) store32_f32(model,ay*x+cy*z+ty,52) store32_f32(model,az*x+cz*z+tz,56)
      if i==0 {
         _current_alpha_u32=alpha _model_dirty=true _pc_dirty=true
         if !_begin_static_draw(false,1.0,pipe,false) { break }
         ready=true
      } else {
         memcpy(pc+112,model+48,12) store32(pc,alpha,184)
         cmd_push_constants(_current_frame_cb,_pipeline_layout,0x00000001|0x00000010,112,76,pc+112)
      }
      cmd_draw(_current_frame_cb,verts,trees,0,load32(at,20))
      vk_state.record_triangles(verts*trees)
      _=vk_state.record_draw_call(false,true)
   }
   store32_f32(model,tx,48) store32_f32(model,ty,52) store32_f32(model,tz,56)
   run_done()
   ready
}

mut ?handle _terrain_idx_buf=0
mut ?handle _terrain_idx_mem=0
mut ?handle _terrain_idx_dev=0
mut ?ptr _terrain_quads=0
def int _TERRAIN_IDX_COUNT=1050624

;; Static exact-hole index buffer layouts (shared across levels via vertexOffset),
;; ordered into 4 quadrants (SW, SE, NW, NE) per slice for zero-VRAM frustum culling:
;;   slice 0      : L0    (G=96,  no hole): 1 slice  * 55296  =   55296 indices
;;   slices 1..9  : L1..2 (G=96,  rs=24)  : 9 slices * 41472  =  373248 indices
;;   slices 10..18: L3    (G=192, rs=24)  : 9 slices * 207360 = 1866240 indices
;;   slices 19..27: L4..6 (G=192, rs=48)  : 9 slices * 165888 = 1492992 indices
def int _TERRAIN_ALL_INDICES=3787776

fn _write_terrain_slice_quads(ptr raw,int w0,int g,int hx0,int hx1,int hz0,int hz1,int slice_idx) int {
   def int v=g+1
   def int half=g/2
   mut int w=w0
   mut int qy=0
   while qy<2 {
      def int z0=qy*half
      def int z1=z0+half
      mut int qx_b=0
      while qx_b<2 {
         def int x0=qx_b*half
         def int x1=x0+half
         def int first_idx=w/4
         mut int qz=z0
         while qz<z1 {
            def bool z_in=qz>=hz0 && qz<hz1
            def int row=qz*v
            mut int qx=x0
            while qx<x1 {
               if z_in && qx>=hx0 && qx<hx1 { qx=hx1 if qx>x1 { qx=x1 } continue }
               def int i00=row+qx
               def int i10=i00+1
               def int i01=i00+v
               def int i11=i01+1
               store32(raw,i00,w)
               store32(raw,i10,w+4)
               store32(raw,i01,w+8)
               store32(raw,i10,w+12)
               store32(raw,i11,w+16)
               store32(raw,i01,w+20)
               w+=24
               qx+=1
            }
            qz+=1
         }
         def int cnt=(w/4)-first_idx
         def int meta_off=(slice_idx*4+qy*2+qx_b)*8
         store32(_terrain_quads,first_idx,meta_off)
         store32(_terrain_quads,cnt,meta_off+4)
         qx_b+=1
      }
      qy+=1
   }
   w
}

fn _ensure_terrain_index_buf() ?handle {
   if _terrain_idx_dev!=_device {
      if _terrain_idx_buf && _terrain_idx_dev { _destroy_bound_buffer(_terrain_idx_buf,_terrain_idx_mem) }
      _terrain_idx_buf=0 _terrain_idx_mem=0 _terrain_idx_dev=_device
   }
   if _terrain_idx_buf && _terrain_quads { return _terrain_idx_buf }
   if !_terrain_quads { _terrain_quads=malloc(28*4*8) }
   if !_terrain_quads { return 0 }
   def ptr raw=malloc(_TERRAIN_ALL_INDICES*4)
   if !raw { return 0 }
   mut int sidx=0
   mut int w=_write_terrain_slice_quads(raw,0,96,96,0,96,0,sidx)
   sidx+=1
   mut int dz=-1
   while dz<=1 {
      mut int dx=-1
      while dx<=1 {
         w=_write_terrain_slice_quads(raw,w,96,48+dx-24,48+dx+24,48+dz-24,48+dz+24,sidx)
         sidx+=1
         dx+=1
      }
      dz+=1
   }
   dz=-1
   while dz<=1 {
      mut int dx=-1
      while dx<=1 {
         w=_write_terrain_slice_quads(raw,w,192,96+dx-24,96+dx+24,96+dz-24,96+dz+24,sidx)
         sidx+=1
         dx+=1
      }
      dz+=1
   }
   dz=-1
   while dz<=1 {
      mut int dx=-1
      while dx<=1 {
         w=_write_terrain_slice_quads(raw,w,192,96+dx-48,96+dx+48,96+dz-48,96+dz+48,sidx)
         sidx+=1
         dx+=1
      }
      dz+=1
   }
   def desc=create_static_index_buffer(raw,_TERRAIN_ALL_INDICES,true)
   free(raw)
   if !is_dict(desc) { return 0 }
   def ptr cpu=desc.get("cpu_idx_ptr",0)
   if cpu { free(cpu) }
   _terrain_idx_buf=desc.get("ibuf",0)
   _terrain_idx_mem=desc.get("imemory",0)
   _terrain_idx_buf
}

fn _terrain_hole_idx(f64 ex,f64 ez,f64 s) int {
   def f64 cx=floor(ex/(2.0*s)+0.5)*2.0*s
   def f64 cz=floor(ez/(2.0*s)+0.5)*2.0*s
   def f64 cix=floor(ex/s+0.5)*s
   def f64 ciz=floor(ez/s+0.5)*s
   mut int dx=int(floor((cix-cx)/s+0.5))
   mut int dz=int(floor((ciz-cz)/s+0.5))
   if dx<-1 { dx=-1 } elif dx>1 { dx=1 }
   if dz<-1 { dz=-1 } elif dz>1 { dz=1 }
   (dz+1)*3+(dx+1)
}

fn _abs_f64(f64 v) f64 { v<0.0 ? -v : v }

fn _terrain_quad_visible(ptr vp,f64 mx,f64 mz,f64 half_xz,f64 ceil_y) bool {
   ;; Exact conservative homogeneous frustum test matching meadow.glsl terrain()
   def f64 ey=0.5*ceil_y+17.0
   def f64 my=0.5*ceil_y-1.0
   def f64 ex=half_xz+2.0
   def f64 m00=float(load32_f32(vp,0)),m01=float(load32_f32(vp,4)),m03=float(load32_f32(vp,12))
   def f64 m10=float(load32_f32(vp,16)),m11=float(load32_f32(vp,20)),m13=float(load32_f32(vp,28))
   def f64 m20=float(load32_f32(vp,32)),m21=float(load32_f32(vp,36)),m23=float(load32_f32(vp,44))
   def f64 m30=float(load32_f32(vp,48)),m31=float(load32_f32(vp,52)),m33=float(load32_f32(vp,60))
   def f64 cx=m00*mx+m10*my+m20*mz+m30
   def f64 cy=m01*mx+m11*my+m21*mz+m31
   def f64 cw=m03*mx+m13*my+m23*mz+m33
   def f64 rx=_abs_f64(m00)*ex+_abs_f64(m10)*ey+_abs_f64(m20)*ex
   def f64 ry=_abs_f64(m01)*ex+_abs_f64(m11)*ey+_abs_f64(m21)*ex
   def f64 rw=_abs_f64(m03)*ex+_abs_f64(m13)*ey+_abs_f64(m23)*ex
   if cw+rw<=0.0 { return false }
   if _abs_f64(cx)-rx>cw+rw { return false }
   if _abs_f64(cy)-ry>cw+rw { return false }
   true
}

fn _draw_terrain_level(?handle cb,ptr vp,f64 ex,f64 ez,int level,int g,int voff,int slice_idx) {
   def f64 s=float(1<<level)
   def f64 cx=floor(ex/(2.0*s)+0.5)*2.0*s
   def f64 cz=floor(ez/(2.0*s)+0.5)*2.0*s
   def f64 qspan=float(g/2)*s
   def f64 hspan=qspan*0.5
   mut int qy=0
   while qy<2 {
      def f64 mz=cz+(qy==0 ? -hspan : hspan)
      mut int qx=0
      while qx<2 {
         def f64 mx=cx+(qx==0 ? -hspan : hspan)
         def int meta_off=(slice_idx*4+qy*2+qx)*8
         def int cnt=load32(_terrain_quads,meta_off+4)
         if cnt>0 {
            def bool far_ring=sqrt(mx*mx+mz*mz)+hspan*2.0>=950.0
            if !vp || _terrain_quad_visible(vp,mx,mz,hspan+s,far_ring ? 322.0 : 96.0) {
               cmd_draw_indexed(cb,cnt,1,load32(_terrain_quads,meta_off),voff,0)
            }
         }
         qx+=1
      }
      qy+=1
   }
}

fn draw_meadow(int vertices) bool {
   "Draw grassland from vertex numbers alone. The model matrix holds its frame constants."
   if !vk_state.frame_open() || vertices<3 || !_ensure_meadow_pipeline() { return false }
   ;; field[1].y is the mode, packed as the sixth float of the model matrix.
   def int mode=_current_model ? int(load32_f32(_current_model,20)) : 3
   def ?handle pipe=meadow_pass_pipeline(mode)
   def cb=_begin_static_draw(false,1.0,pipe,false)
   if !cb { return false }
   ;; Sun key and probe GI address for the meadow shader (bytes 224..255).
   if !blades.push_meadow(cb,_pipeline_layout,vk_state._scene_light_ubo_slab) { return false }
   invalidate_pc()
   if mode==13 && vertices==_TERRAIN_IDX_COUNT && _current_model {
      def ?handle ibuf=_ensure_terrain_index_buf()
      if ibuf {
         def f64 ex=float(load32_f32(_current_model,0))
         def f64 ez=float(load32_f32(_current_model,8))
         def ptr vp=vk_state._current_mvp
         cmd_bind_index_buffer(cb,ibuf,0,1)
         _draw_terrain_level(cb,vp,ex,ez,0,96,0,0)
         _draw_terrain_level(cb,vp,ex,ez,1,96,9409,1+_terrain_hole_idx(ex,ez,2.0))
         _draw_terrain_level(cb,vp,ex,ez,2,96,18818,1+_terrain_hole_idx(ex,ez,4.0))
         _draw_terrain_level(cb,vp,ex,ez,3,192,28227,10+_terrain_hole_idx(ex,ez,8.0))
         _draw_terrain_level(cb,vp,ex,ez,4,192,65476,19+_terrain_hole_idx(ex,ez,16.0))
         _draw_terrain_level(cb,vp,ex,ez,5,192,102725,19+_terrain_hole_idx(ex,ez,32.0))
         _draw_terrain_level(cb,vp,ex,ez,6,192,139974,19+_terrain_hole_idx(ex,ez,64.0))
         vk_state.record_draw_call(false,true)
         return true
      }
   }
   cmd_draw(cb,vertices,1,0,0)
   vk_state.record_draw_call(false,true)
   true
}

fn draw_meadow_trees() bool {
   "Draw the far trees from their simplified templates (meadow.glsl mode 18): one indirect draw per template level. False when the templates are not ready."
   if !vk_state.frame_open() || !blades.tree_templates() || !_ensure_meadow_pipeline() { return false }
   def ?handle buf=blades.gi_buffer()
   if !buf { return false }
   def cb=_begin_static_draw(false,1.0,meadow_pass_pipeline(18),false)
   if !cb { return false }
   if !blades.push_meadow(cb,_pipeline_layout,vk_state._scene_light_ubo_slab) { return false }
   invalidate_pc()
   ;; meadow.glsl TPL_CMDS, 16 bytes per command.
   def int base=(8000*4+884*2+112*112*2+1)*16
   if vk_state._multi_draw_indirect {
      cmd_draw_indirect(cb,buf,base,30,16)
   } else {
      mut int i=0
      while i<30 {
         cmd_draw_indirect(cb,buf,base+i*16,1,16)
         i+=1
      }
   }
   vk_state.record_draw_call(false,true)
   true
}

fn draw_meadow_records(int band,int address) bool {
   "Draw one culled grass band (0 near, 1 mid) from its GPU-written records."
   if band<0 || band>1 || address==0 || address!=blades.address() { return false }
   if !vk_state.frame_open() || !_ensure_meadow_pipeline() { return false }
   def cb=_begin_static_draw(false,1.0,_meadow_pipeline,false)
   if !cb { return false }
   if !blades.push_meadow(cb,_pipeline_layout,vk_state._scene_light_ubo_slab) { return false }
   ;; Bytes 224..255 are shared material state for other draws.
   invalidate_pc()
   cmd_draw_indirect(cb,blades.buffer(),band*16,1,16)
   vk_state.record_draw_call(false,true)
   true
}

fn draw_meadow_culled(int kind,int address) bool {
   "Draw GPU-culled trees (0, mode 19), boulders (1, mode 20), voxel trees (2, mode 21), or voxel boulders (3, mode 24) via indirect draw."
   if kind<0 || kind>3 || address==0 || address!=blades.address() { return false }
   if !vk_state.frame_open() || !_ensure_meadow_pipeline() { return false }
   def int mode=kind==0 ? 19 : kind==1 ? 20 : kind==2 ? 21 : 24
   def ?handle pipe=meadow_pass_pipeline(mode)
   def cb=_begin_static_draw(false,1.0,pipe,false)
   if !cb { return false }
   if !blades.push_meadow(cb,_pipeline_layout,vk_state._scene_light_ubo_slab) { return false }
   invalidate_pc()
   cmd_draw_indirect(cb,blades.buffer(),blades.inst_offset()+kind*16,1,16)
   vk_state.record_draw_call(false,true)
   true
}

fn meadow_voxel_trees() bool {
   "True when Chlorophyll-style 3-tier voxel trees are enabled and baked."
   blades.voxel_trees_active()
}

fn draw_meadow_voxels(int tier) bool {
   "Draw far individual voxel trees (tier=0, mode 22) or merged hillside voxel clusters (tier=1, mode 23)."
   if !vk_state.frame_open() || !blades.voxel_trees_active() || !_ensure_meadow_pipeline() { return false }
   def ?handle buf=blades.gi_buffer()
   if !buf { return false }
   def int mode=tier==0 ? 22 : 23
   def ?handle pipe=meadow_pass_pipeline(mode)
   def cb=_begin_static_draw(false,1.0,pipe,false)
   if !cb { return false }
   if !blades.push_meadow(cb,_pipeline_layout,vk_state._scene_light_ubo_slab) { return false }
   invalidate_pc()
   def int off=tier==0 ? blades.vox_far_cmd_offset() : blades.vox_merged_cmd_offset()
   cmd_draw_indirect(cb,buf,off,1,16)
   vk_state.record_draw_call(false,true)
   true
}

fn draw_static_instanced(any vbo,int voff,any ibo,int ioff,int index_count,int index_type,any matrices,int count,?handle pipe) bool {
   "One actual indexed draw with per-instance mat4 attributes."
   if !vk_state.frame_open() || !vbo || !ibo || !matrices || !pipe || count<2 || index_count<=0 { return false }
   def cb=_begin_static_draw(false,1.0,pipe,false)
   if !cb { return false }
   def vertex=_bind_static_vertex_buffer(cb,vbo,voff)
   def first=_bind_static_index_buffer(cb,ibo,ioff,index_type)
   if vertex<0 || first<0 { return false }
   store64_h(_static_vbo_ptr,matrices,0)
   store64_h(_static_off_ptr,0,0)
   cmd_bind_vertex_buffers(cb,1,1,_static_vbo_ptr,_static_off_ptr)
   cmd_draw_indexed(cb,index_count,count,first,vertex,0)
   vk_state.record_triangles(index_count*count)
   vk_state.record_static_vertices(index_count*count)
   vk_state.record_draw_call(false,true)
   true
}

fn draw_static_buffer_indexed(dict sbuf,
   any idx_buf,
   int index_count,
   bool is_lines=false,
   f64 width=1.0,
   ?handle pipe_override=0,
   bool is_points=false) bool {
   "Records a draw command for a static GPU buffer with indices."
   if !vk_state.frame_open() || !is_dict(sbuf) { return false }
   def buf = sbuf.get("handle", 0)
   def voff = sbuf.get("offset", 0)
   def ioff = sbuf.get("ioffset", 0)
   if !buf || !idx_buf || index_count <= 0 { return false }
   draw_static_buffer_indexed_raw(buf, voff, idx_buf, ioff, index_count, is_lines, width, pipe_override, 0, is_points)
}

fn draw_static_buffer_indexed_raw(int buf,
   any voff,
   int idx_buf,
   any ioff,
   int index_count,
   bool is_lines=false,
   f64 width=1.0,
   ?handle pipe_override=0,
   int index_type=0,
   bool is_points=false) bool {
   "Records a draw command for a static indexed GPU buffer using raw Vulkan handles."
   if !vk_state.frame_open() || !_current_frame_cb || !buf || !idx_buf || index_count <= 0 { return false }
   gibs_draw_owner(int(buf),int(voff))
   def cb = _begin_static_draw(is_lines, width, pipe_override, is_points)
   if !cb { return false }
   def first_vertex = _bind_static_vertex_buffer(cb, buf, voff)
   if first_vertex < 0 { return false }
   def first_index = _bind_static_index_buffer(cb, idx_buf, ioff, index_type)
   stream.indexed(cb, index_count, first_index, first_vertex)
   if !is_lines && !is_points { vk_state.record_triangles(index_count) }
   vk_state.record_static_vertices(index_count)
   vk_state.record_draw_call(false, true)
   true
}

fn draw_mesh_run(ptr items,int count,?handle solid,?handle fading) bool {
   "Draws `count` static indexed meshes that share the current material. An item is 32 bytes: draw slab, alpha word, then x, y and z
   (f32) under the current model matrix. Only position, alpha and buffers change between two of them."
   if !vk_state.frame_open() || !_current_frame_cb || !items || count<=0 || _is_wireframe || !run_ready() { return false }
   def ptr model=_current_model,pc=_pc_buffer
   if !model || !pc { return false }
   def f64 ax=load32_f32(model,0),ay=load32_f32(model,4),az=load32_f32(model,8)
   def f64 bx=load32_f32(model,16),by=load32_f32(model,20),bz=load32_f32(model,24)
   def f64 cx=load32_f32(model,32),cy=load32_f32(model,36),cz=load32_f32(model,40)
   def f64 tx=load32_f32(model,48),ty=load32_f32(model,52),tz=load32_f32(model,56)
   mut int last= -1
   for i in range(count) {
      def ptr at=items+32*i,slab=load64(at,0)
      def int alpha=load32(at,8),indices=load32(slab,36),kind=((alpha>>24)&127)<127 ? 1 : 0
      def f64 x=load32_f32(at,12),y=load32_f32(at,16),z=load32_f32(at,20)
      store32_f32(model,ax*x+bx*y+cx*z+tx,48)
      store32_f32(model,ay*x+by*y+cy*z+ty,52)
      store32_f32(model,az*x+bz*y+cz*z+tz,56)
      if last<0 {
         _current_alpha_u32=alpha _model_dirty=true _pc_dirty=true
         if !_begin_static_draw(false,1.0,kind==1 ? fading : solid,false) { break }
      } else {
         if kind!=last { _=_vkr_bind_pipeline_if_needed(_current_frame_cb,kind==1 ? fading : solid) }
         memcpy(pc+112,model+48,12)
         store32(pc,alpha,184)
         cmd_push_constants(_current_frame_cb,_pipeline_layout,0x00000001|0x00000010,112,76,pc+112)
      }
      last=kind
      def int vbuf=load64_h(slab,0),ibuf=load64_h(slab,16)
      def int first_vertex=_bind_static_vertex_buffer(_current_frame_cb,vbuf,load64_h(slab,8))
      def int first_index=_bind_static_index_buffer(_current_frame_cb,ibuf,load64_h(slab,24),load32(slab,44)!=0 ? 1 : 0)
      stream.indexed(_current_frame_cb,indices,first_index,first_vertex)
      vk_state.record_triangles(indices)
      vk_state.record_static_vertices(indices)
      _=vk_state.record_draw_call(false,true)
   }
   store32_f32(model,tx,48) store32_f32(model,ty,52) store32_f32(model,tz,56)
   run_done()
   last>=0
}

fn draw_circle_sdf(f64 x, f64 y, f64 radius, f64 r, f64 g, f64 b, f64 a) bool {
   "Draws a smooth circle using the SDF pipeline, but keeps batching active."
   if !_circle_pipeline && !_ensure_circle_pipeline() { return false }
   if !_prepare_sdf_draw(_circle_pipeline) { return false }
   def c = _pack_color(r, g, b, a)
   __vkr_push_rect_sdf(
      _local_vertex_map + _vertex_offset,
      x - radius, y - radius,
      radius * 2.0, radius * 2.0,
      c, 0, 0, 1.0
   )
   _vertex_offset += _VKR_VERT_STRIDE * 6
   true
}

fn draw_ring_sdf(f64 x, f64 y, f64 inner_radius, f64 outer_radius, f64 r, f64 g, f64 b, f64 a) bool {
   "Draws a smooth ring using the SDF pipeline, but keeps batching active."
   if !_ring_pipeline && !_ensure_ring_pipeline() { return false }
   if outer_radius <= inner_radius { return false }
   if !_prepare_sdf_draw(_ring_pipeline) { return false }
   def c = _pack_color(r, g, b, a)
   def ratio = inner_radius / outer_radius
   __vkr_push_rect_sdf(
      _local_vertex_map + _vertex_offset,
      x - outer_radius, y - outer_radius,
      outer_radius * 2.0, outer_radius * 2.0,
      c, ratio, 0, 1.0
   )
   _vertex_offset += _VKR_VERT_STRIDE * 6
   true
}

fn draw_rounded_rect_sdf(f64 x, f64 y, f64 w, f64 h, f64 radius, f64 r, f64 g, f64 b, f64 a) bool {
   "Draws a smooth rounded rectangle using the SDF pipeline."
   if w <= 0.0 || h <= 0.0 { return false }
   if radius <= 0.0 {
      draw_rect(x, y, w, h, r, g, b, a)
      return true
   }
   if !_rounded_rect_pipeline && !_ensure_rounded_rect_pipeline() { return false }
   if !_prepare_sdf_draw(_rounded_rect_pipeline) { return false }
   def c = _pack_color(r, g, b, a)
   def rr = min(radius, min(w, h) * 0.5)
   __vkr_push_rect_sdf(
      _local_vertex_map + _vertex_offset,
      x, y, w, h,
      c, w, h, rr
   )
   _vertex_offset += _VKR_VERT_STRIDE * 6
   true
}

fn draw_glass_panel(f64 x, f64 y, f64 w, f64 h, f64 radius,
   f64 r=1.0, f64 g=1.0, f64 b=1.0, f64 a=0.78,
   f64 blur=8.0, f64 refraction=1.5, f64 rim_width=1.5, f64 rim_strength=0.28) bool {
   "Captures the current framebuffer and draws a frosted rounded glass panel with tint, refraction, and a bright rim."
   if w <= 0.0 || h <= 0.0 || a <= 0.0 { return false }
   if !capture_scene_color_resume_pass() { return false }
   def scene_tex = scene_color_capture_texture_id()
   if scene_tex < 0 || scene_tex >= 1024 { return false }
   def previous_tex = vk_state._current_texture_id
   bind_texture(scene_tex)
   if !_rounded_rect_pipeline && !_ensure_rounded_rect_pipeline() {
      bind_texture(previous_tex)
      return false
   }
   if !_prepare_sdf_draw(_rounded_rect_pipeline) {
      bind_texture(previous_tex)
      return false
   }
   def rr = min(max(0.0, radius), min(w, h) * 0.5)
   def packed = _pack_color(r, g, b, a)
   def tag = bor(0x40000000, band(scene_tex, 0x3ff))
   __vkr_push_rect_sdf(_local_vertex_map + _vertex_offset,
      x, y, w, h, packed, w, h, rr, tag,
      max(0.0, blur), max(0.0, refraction), max(0.25, rim_width), max(0.0, rim_strength))
   _vertex_offset += _VKR_VERT_STRIDE * 6
   ;; Switching back flushes this glass draw while its capture descriptor is bound.
   bind_texture(previous_tex)
   true
}

fn draw_rounded_rect_sdf_clipped(f64 x, f64 y, f64 w, f64 h, f64 radius, f64 r, f64 g, f64 b, f64 a, any clip) bool {
   "Draws a rounded SDF rect with a per-instance clip rectangle evaluated in the fragment shader."
   if w <= 0.0 || h <= 0.0 || !is_list(clip) || clip.len < 4 { return false }
   def cx = max(x, float(clip.get(0, 0.0)))
   def cy = max(y, float(clip.get(1, 0.0)))
   def cx1 = min(x + w, float(clip.get(0, 0.0)) + max(0.0, float(clip.get(2, 0.0))))
   def cy1 = min(y + h, float(clip.get(1, 0.0)) + max(0.0, float(clip.get(3, 0.0))))
   if cx1 <= cx || cy1 <= cy { return false }
   if !_rounded_rect_pipeline && !_ensure_rounded_rect_pipeline() { return false }
   if !_prepare_sdf_draw(_rounded_rect_pipeline) { return false }
   def rr = min(radius, min(w, h) * 0.5)
   def c = _pack_color(r, g, b, a)
   ;; Clip bounds are shape-local so the SDF fragment can reject outside
   ;; pixels without flushing the current batch to change scissor state.
   __vkr_push_rect_sdf(
      _local_vertex_map + _vertex_offset,
      x, y, w, h,
      c, w, h, rr, 0, cx - x, cy - y, cx1 - cx, cy1 - cy
   )
   _vertex_offset += _VKR_VERT_STRIDE * 6
   true
}

fn draw_rounded_rect_outline_sdf(f64 x, f64 y, f64 w, f64 h, f64 radius, f64 thickness, f64 r, f64 g, f64 b, f64 a) bool {
   "Draws a smooth rounded-rectangle SDF stroke inside the shape edge."
   if w <= 0.0 || h <= 0.0 || thickness <= 0.0 || a <= 0.0 { return false }
   def rr = min(radius, min(w, h) * 0.5)
   if rr <= 0.0 { return false }
   if !_rounded_rect_pipeline && !_ensure_rounded_rect_pipeline() { return false }
   if !_prepare_sdf_draw(_rounded_rect_pipeline) { return false }
   def c = _pack_color(r, g, b, a)
   ;; Bit 1 selects the stroke branch; bits 2+ hold sixteenths of a pixel.
   def int width16 = int(min(65535, int(ceil(thickness * 16.0))))
   def int tag = 2 + 4 * width16
   __vkr_push_rect_sdf(
      _local_vertex_map + _vertex_offset,
      x, y, w, h,
      c, w, h, rr, tag
   )
   _vertex_offset += _VKR_VERT_STRIDE * 6
   true
}

fn draw_rounded_rect_outline_sdf_clipped(f64 x, f64 y, f64 w, f64 h, f64 radius, f64 thickness, f64 r, f64 g, f64 b, f64 a, any clip) bool {
   "Draws a rounded SDF stroke with a per-instance clip rectangle evaluated in the fragment shader."
   if w <= 0.0 || h <= 0.0 || thickness <= 0.0 || a <= 0.0 || !is_list(clip) || clip.len < 4 { return false }
   def cx = max(x, float(clip.get(0, 0.0)))
   def cy = max(y, float(clip.get(1, 0.0)))
   def cx1 = min(x + w, float(clip.get(0, 0.0)) + max(0.0, float(clip.get(2, 0.0))))
   def cy1 = min(y + h, float(clip.get(1, 0.0)) + max(0.0, float(clip.get(3, 0.0))))
   if cx1 <= cx || cy1 <= cy { return false }
   def rr = min(radius, min(w, h) * 0.5)
   if rr <= 0.0 || !_rounded_rect_pipeline && !_ensure_rounded_rect_pipeline() { return false }
   if !_prepare_sdf_draw(_rounded_rect_pipeline) { return false }
   def c = _pack_color(r, g, b, a)
   def int width16 = int(min(65535, int(ceil(thickness * 16.0))))
   def int tag = 2 + 4 * width16
   __vkr_push_rect_sdf(
      _local_vertex_map + _vertex_offset,
      x, y, w, h,
      c, w, h, rr, tag, cx - x, cy - y, cx1 - cx, cy1 - cy
   )
   _vertex_offset += _VKR_VERT_STRIDE * 6
   true
}

fn draw_rounded_rect_shadow_sdf(f64 x, f64 y, f64 w, f64 h, f64 radius, f64 blur, f64 offset_x, f64 offset_y, f64 r, f64 g, f64 b, f64 a, any clip=nil) bool {
   "Draws one soft rounded-rectangle drop shadow with an SDF coverage falloff. `blur` is the outside feather radius; offsets move the shadow without changing its source shape."
   if w <= 0.0 || h <= 0.0 || blur <= 0.0 || a <= 0.0 { return false }
   blur = min(blur, 2048.0)
   if !_rounded_rect_pipeline && !_ensure_rounded_rect_pipeline() { return false }
   if !_prepare_sdf_draw(_rounded_rect_pipeline) { return false }
   def rr = min(radius, min(w, h) * 0.5)
   def pad_x = blur * 2.0 + abs(offset_x)
   def pad_y = blur * 2.0 + abs(offset_y)
   def x0 = x - pad_x + offset_x
   def y0 = y - pad_y + offset_y
   def x1 = x + w + pad_x + offset_x
   def y1 = y + h + pad_y + offset_y
   mut clip_x, clip_y, clip_w, clip_h = 0.0, 0.0, 0.0, 0.0
   if !is_nil(clip) {
      if !is_list(clip) || clip.len < 4 { return false }
      def cx = max(x0, float(clip.get(0, 0.0)))
      def cy = max(y0, float(clip.get(1, 0.0)))
      def cx1 = min(x1, float(clip.get(0, 0.0)) + max(0.0, float(clip.get(2, 0.0))))
      def cy1 = min(y1, float(clip.get(1, 0.0)) + max(0.0, float(clip.get(3, 0.0))))
      if cx1 <= cx || cy1 <= cy { return false }
      ;; Shadow vUV coordinates are relative to the offset source shape.
      clip_x, clip_y, clip_w, clip_h = cx - (x + offset_x), cy - (y + offset_y), cx1 - cx, cy1 - cy
   }
   ;; The SDF origin follows the requested shadow offset. Local coordinates
   ;; stay anchored to the source bounds so adding an offset doesn't cancel
   ;; itself through the quad's interpolated UVs.
   def u0, v0 = -pad_x, -pad_y
   def u1, v1 = w + pad_x, h + pad_y
   def c = _pack_color(r, g, b, a)
   ;; Odd texture indices select the shadow branch in rounded.glsl;
   ;; upper bits store blur in sixteenths of a pixel. This SDF pipeline does
   ;; not sample a texture.
   def tag = int(ceil(blur * 16.0)) * 2 + 1
   def base = _local_vertex_map + _vertex_offset
   _vkr_store_vertex(base, 0, x0, y0, 0.0, u0, v0, c, tag, w, h, rr)
   _vkr_store_vertex(base, 1, x0, y1, 0.0, u0, v1, c, tag, w, h, rr)
   _vkr_store_vertex(base, 2, x1, y1, 0.0, u1, v1, c, tag, w, h, rr)
   _vkr_store_vertex(base, 3, x1, y1, 0.0, u1, v1, c, tag, w, h, rr)
   _vkr_store_vertex(base, 4, x1, y0, 0.0, u1, v0, c, tag, w, h, rr)
   _vkr_store_vertex(base, 5, x0, y0, 0.0, u0, v0, c, tag, w, h, rr)
   ;; The same per-instance local clip used by fills and strokes applies to
   ;; the shadow quad, including its blur feather and offset.
   mut si = 0
   while si < 6 {
      def sv = base + si * _VKR_VERT_STRIDE
      store32_f32(sv, clip_x, vk_state._VKR_OFF_TX)
      store32_f32(sv, clip_y, vk_state._VKR_OFF_TY)
      store32_f32(sv, clip_w, vk_state._VKR_OFF_TZ)
      store32_f32(sv, clip_h, vk_state._VKR_OFF_TW)
      si += 1
   }
   _vertex_offset += _VKR_VERT_STRIDE * 6
   true
}

fn draw_axes_3d(f64 gizmo_len, f64 cube_sz=0.4) any {
   "Draws 3D coordinate axes(X=red, Y=green, Z=blue)."
   def len = float(gizmo_len)
   def sz = float(cube_sz)
   draw_line_3d(0, 0, 0, len, 0, 0, 1.0, 1.0, 0.0, 0.0, 1.0)
   draw_line_3d(0, 0, 0, 0, len, 0, 1.0, 0.0, 1.0, 0.0, 1.0)
   draw_line_3d(0, 0, 0, 0, 0, len, 1.0, 0.0, 0.0, 1.0, 1.0)
   def cube_x, cube_y = len - sz * 0.5, len - sz * 0.5
   def cube_z = len - sz * 0.5
   draw_cube_3d(cube_x, 0, 0, sz, 1.0, 0.0, 0.0, 1.0)
   draw_cube_3d(0, cube_y, 0, sz, 0.0, 1.0, 0.0, 1.0)
   draw_cube_3d(0, 0, cube_z, sz, 0.0, 0.0, 1.0, 1.0)
   0
}

fn _vk_draw_shader_rect(f64 x, f64 y, f64 w, f64 h, ?handle pipe_override, ?ptr pc_ptr=0, int pc_size=0, int pc_offset=64) bool {
   "Draws a rectangle using a custom shader pipeline directly, bypassing standard UI batching."
   if !vk_state.frame_open() || !_current_frame_cb || !pipe_override { return false }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 4
      _flush()
   }
   if !_check_flush(_VKR_VERT_STRIDE * 6) { return false }
   def cb = _current_frame_cb
   if !_vkr_bind_pipeline_if_needed(cb, pipe_override) { return false }
   _pc_dirty = true
   _bind_descriptors(cb)
   _sync_pc()
   if pc_ptr && pc_size > 0 { push_constants(pc_ptr, pc_size, pc_offset) }
   def first_vert = _vertex_offset / _VKR_VERT_STRIDE
   def dst = _local_vertex_map + _vertex_offset
   _push_rect_tex_direct(dst, x, y, w, h, 0.0, 0.0, 1.0, 1.0, 0xffffffff, 0)
   _vkr_bind_dynamic_vertex_buffer(cb)
   cmd_draw(cb, 6, 1, first_vert, 0)
   vk_state.record_triangles(6)
   _vertex_offset += _VKR_VERT_STRIDE * 6
   _last_flush_offset = _vertex_offset
   _prim_rect_quads += 1
   if _current_is_unlit != 0 {
      def up = _get_unlit_nocull_pipeline()
      _target_pipeline = up ? up : _pipeline
   } else {
      _target_pipeline = _pipeline
   }
   set_target_pipeline(_target_pipeline)
   _use_custom_pc = 0
   ;; Custom shader data may occupy the standard model-matrix range (offset 64).
   ;; Force the next regular batch to rebuild both matrices before its full PC upload.
   _mvp_dirty = true
   _model_dirty = true
   _pc_dirty = true
   true
}
