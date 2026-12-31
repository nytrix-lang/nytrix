;; Keywords: render graphics atlas camera view term terminal ansi tty shader matrix linear-algebra snapshot vterm os ui
;; Rendering facade: frame loop, colors, 2D primitives, text, textures, cameras, meshes, capture, and renderer state.
;; References:
;; - core.os.render.viewer.ui
;; - core.os.render.viewer.graphics.geometry.matrix
module core.os.render(smoke_warm,smoke_begin,smoke_cloud,smoke_end,line_view,
   upload_begin,upload_end,block_run,mesh_slab,local_planes,
   BACKEND_NONE, BACKEND_GL, BACKEND_VK, BACKEND_MOCK, BACKEND_TTY, BACKEND_AUTO,
   window_error, set_blend_mode, set_blend_factors, blend_mode, blend_factors,
   WHITE, BLACK, RED, GREEN, BLUE, YELLOW, CYAN, MAGENTA, ORANGE, PURPLE, GRAY, CLEAR,
   color_rgba, color_rgb, color_gray, color_hex, color_255, color_lerp, color_alpha,
   rect, rect_x, rect_y, rect_w, rect_h,
   backend_capabilities, portable_contract, get_active_backend_name, renderer_frame_stats,
   renderer_vertex_offset, renderer_capture_requested, renderer_frame_index,
   renderer_gpu_ready, renderer_wait_idle, renderer_packed_scene_supported, renderer_mesh_pipeline, renderer_scene_visibility_changed, renderer_subview_culling, renderer_subview_cull, renderer_subview_uncull,
   renderer_set_mask, renderer_set_scene_lights_slab, renderer_set_voxel_irradiance, renderer_set_scene_unit_scale, set_scene_lights,
   renderer_draw_part0_flat_no_restore, renderer_draw_part0_flat_state_no_restore, renderer_draw_part0_flat_direct,
   renderer_draw_parts_flat_range_no_restore, renderer_draw_parts_flat_range_state_no_restore,
   renderer_capture_scene_color_resume_pass, renderer_clear_scene_color_capture,
   reset_overlay_state,
   set_next_frame_load_color, set_skip_default_mvp, set_frame_time_sec, set_manual_clock, clear_manual_clock, manual_clock, set_skybox_view, draw_skybox, draw_meadow, meadow_blades, meadow_sky, draw_meadow_records, draw_meadow_trees, draw_meadow_culled, draw_meadow_voxels, meadow_voxel_trees, meadow_supported, read_framebuffer,
   mock_framebuffer_hash_line,
   scene_prefers_studio_env, scene_prefers_neutral_env,
   scene_prefers_compare_reflect_env, scene_prefers_compare_visible_env,
   scene_prefers_optical_spec_env, scene_prefers_black_visible_env,
   scene_prefers_gray_proof_bg, generate_env_image, generate_neutral_env_image,
   generate_compare_visible_env_image, generate_compare_reflect_env_image,
   generate_studio_env_image, camera,
   init_window, init_mock_surface, close_window, set_active_window, render_init,
   window_should_close, get_active_window, begin_frame, begin_frame_clear, end_frame,
   begin_drawing, end_drawing, begin_mode_3d, end_mode_3d, clear_background,
   draw_triangles, draw_triangles_clipped, draw_scissored, draw_path, draw_path_outline, draw_path_quadratic, draw_path_cubic, draw_path_commands, draw_polyline, draw_triangle, draw_quad, draw_rect,
   draw_pixel, draw_pixel_v, draw_line_v, draw_line_ex, draw_line_strip,
   draw_rect_v, draw_rect_rec, draw_rect_pro, draw_rect_lines, draw_rect_lines_ex,
   draw_rect_gradient_v, draw_rect_gradient_h, draw_rect_gradient_ex,
   draw_rect_rounded_lines, draw_rect_rounded_lines_ex,
   draw_rect_rounded, draw_rect_sharp, draw_line, draw_line_2d,
   draw_line_fast, draw_circle, draw_circle_lines, draw_ring, draw_polygon,
   draw_circle_v, draw_circle_lines_v, draw_circle_sector, draw_circle_sector_lines,
   draw_ellipse, draw_ellipse_v, draw_ellipse_lines, draw_ellipse_lines_v,
   draw_ring_lines, draw_arc, draw_sector, draw_rect_rounded_sdf, draw_rect_rounded_sdf_outline, draw_rect_rounded_sdf_outline_clipped, draw_rect_rounded_sdf_clipped, draw_rect_rounded_shadow_sdf, draw_rect_rounded_shadow_sdf_clipped,
   draw_triangle_lines, draw_triangle_fan, draw_triangle_strip,
   draw_poly, draw_poly_lines, draw_poly_lines_ex,
   check_collision_recs, check_collision_circles, check_collision_circle_rec,
   check_collision_point_rec, check_collision_point_circle, check_collision_point_triangle,
   check_collision_point_line, check_collision_lines, get_collision_rec,
   draw_star, draw_grid, draw_grid_pair, draw_grid_pair_axes, draw_axes, draw_cube, draw_line_px, line_px_quad, pixel_world_size, project_px, line_view_proj, world_box_visible,
   draw_rect_tex, draw_rect_tex_uv, draw_rect_tex_uv_rot, draw_shader_rect, get_frame_time, get_time, load_shader, load_shader_file,
   load_shader_pipeline, load_shader_agnostic, shader_transpile, get_active_backend, compile_shader,
   create_pipeline, bind_pipeline, push_constants, store_mat4_cm, reset_pipeline,
   blit_buffer, set_clear_color, draw_vertices, draw_effect_vertices, draw_effect_buffer, draw_lines_raw, color_pack, set_unlit,
   set_material, set_collect_growth, track_transient_load, set_cam_pos, set_env_tex, set_env_spec_tex, push_vertex, set_view_proj,
   set_ortho, set_ortho_2d, set_perspective, VERTEX_STRIDE, mat4_identity, mat4_mul,
   mat4_ortho, mat4_perspective, mat4_look_at, mat4_look_at_xyz, mat4_rotate_x,
   mat4_rotate_y, mat4_rotate_z, mat4_translate, mat4_scale, init, shutdown,
   get_delta_time, camera_init, camera_update, camera_set_look_at, set_model_matrix,
   set_view, set_projection, set_camera, set_projection_mode, set_ortho_zoom,
   set_win_size, __cam_compute_vectors, log, snapshot,
   clear_depth, subview_clip, portal_clip, block_view, block_grass, block_trees, block_trees_ready, block_tree_vertices, veil_depth, set_lens, draw_part_at, request_frame_capture, set_backend_type, get_backend_type,
   apply_backend_name, apply_backend_env, apply_backend_argv, apply_verbose_argv, scissor_push,
   scissor_push_is_noop, scissor_pop, texture_load, texture_load_ex, texture_load_gltf, texture_load_hdr, texture_upload_hdr, texture_try_load_hdr_cached, texture_hdr_cache_ready,
   texture_try_load_cached_ex, texture_disk_cache_ready, texture_upload_image_ex, texture_create_rgba, texture_update_rgba, texture_update_part,
   texture_destroy, texture_destroy_generation, texture_bind, texture_bind_default,
   texture_last_created_id, texture_count,
   texture_size, draw_texture, draw_sprite, draw_underline, draw_squiggly_underline, create_cubemap, FONT_FILTER_DEFAULT, FONT_FILTER_NEAREST,
   FONT_FILTER_LINEAR, FONT_FILTER_BILINEAR, font_load, font_load_lcd, font_load_first, font_at_size, font_destroy,
   font_allow_color_fallback, _font_get, font_prepare, draw_text, draw_text_transformed, draw_text_3d, measure_text,
   font_line_height, font_cell_advance, font_ascent, mesh_load, mesh_create, mesh_create_cpu,
   draw_text_centered, draw_text_centered_x, draw_text_pair,
   mesh_create_static, mesh_create_ex, mesh_create_indexed, mesh_create_skinned, mesh_set_skin_pose, mesh_attach_gltf_skin, mesh_update_gltf_skin, mesh_dag_scene_eligible, mesh_create_cpu_part_from_raw,
   mesh_set_bounds, mesh_fit_world, mesh_fit_perspective, mesh_fit_camera, mesh_destroy,
   mesh_group_destroy, mesh_retire, mesh_collect_retired, mesh_build_grid,
   mesh_build_axes, draw_mesh, draw_mesh_group, hiz_group_signature, set_wireframe, get_pixel,
   get_framebuffer_size, framebuffer_size_f64, layout_fit, begin_frame_layout,
   layout_x, layout_y, layout_size, layout_rect, get_swapchain_image_count,
   renderer_config, set_window_pos, draw_rect_fast,
   draw_rect_outline_fast, draw_rects_fast_ptr, draw_rects_sdf_ptr, draw_lines_2d_fast_ptr, draw_text_batch,
   draw_text_runs, draw_text_runs_flat, draw_text_runs_flat_colors, draw_text_segments_flat, measure_text_fast, measure_text_plain, measure_text_fast_fit_bound,
   terminal_fast_text_supported, draw_terminal_line_fast_ptr, draw_text_glyph_fast,
   font_fast_glyph_present, font_fast_glyph_texture
)

use core
use core.os.render.viewer.base.shared.frameheap as frameheap
use core.os.render.viewer.graphics.geometry.clusters as clusters
use core.os.render.viewer.graphics.geometry.meshlets as meshlets
use core.os.render.viewer.graphics.geometry.skin as mesh_skin
use core.os.render.backend.vk.lighting.gibs as gibs_pool
use core.math.parse.3d.meshopt as mesh_dag
use core.os.render.viewer.graphics.visibility.hiz as hiz
use core.os.render.viewer.graphics.visibility.rooms as rooms
use core.os.render.backend.vk.state as vk_state
use core.os.render.backend.vk.geometry.tasks as mesh_tasks
use core.os.render.backend.vk.renderer (draw_mesh_tasks,meshlet_depth,draw_small_triangles)
use core.os.render.viewer.base.shared.pool as assets
use core.os.args as process_args
use core.mem
use core.error
use core.os.render.window.consts as ui_consts
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render.window as lib_uiw
use core.os.render.window.platform as ui_backend
use core.os.render.backend.vk as lib_vkr
use core.os.render.backend.vk.pipeline as vk_pipeline
use core.os.render.backend.vk.effects.veil as vk_veil
use core.os.render.backend.vk.effects.smoke as vk_smoke
use core.os.render.backend.vk.draw as lib_vk_draw
use core.os.render.backend.vk.font as lib_vk_font
use core.os.render.backend.gl as lib_glr
use core.os.render.backend.gl.state as lib_gl_state
use core.os.render.backend.gl.shadow as gl_shadow
use core.os.render.backend.gl.lit as gl_lit
use core.os.render.backend.gl.screen as gl_screen
use core.os.render.backend.gl.inspect as gl_inspection
use core.os.render.backend.gl.meadow as gl_meadow
use core.os.render.window.consts (WINDOW_TRANSPARENT)
use core.os.render.viewer.graphics.texture as render_texture
use core.os.render.viewer.graphics.texture.bcn as render_bcn
use core.math.parse.img.hdr as hdr
use core.math.parse.img.exr as hdr_exr
use core.os.render.viewer.base.shared.utils as render_utils
use core.os.render.viewer.base.shared as render_shared
use core.os.render.viewer.graphics.lighting as web_lighting
use core.os.render.viewer.base.shared (color_component as _color_at)
use core.math.parse.3d.gltf as gltf
use core.os.render.backend.vk.state (
   _scratch_model_saved_a,
   _VKR_OFF_X, _VKR_OFF_Y, _VKR_OFF_Z,
   _snapshot_model_matrix, _model_matrix, _scratch_ident, _last_frame_draw_calls,
   _debug_gfx_enabled,
   _capture_request, _total_frames,
   _last_frame_dynamic_draw_calls, _last_frame_static_draw_calls, _last_frame_indexed_draw_calls,
   _last_flush_total, _last_pipeline_bind_count, _last_descriptor_bind_count, _last_submitted_vertices,
   _last_frame_begin_cpu_us, _last_frame_end_cpu_us, _last_frame_flush_cpu_us, _last_frame_sync_pc_cpu_us,
   _last_prim_rect_quads, _last_prim_outline_quads, _last_prim_line_quads, _last_prim_raw_lines,
   _last_prim_raw_points, _last_prim_text_calls, _last_prim_text_glyphs,
   MAX_TEXTURES
)

use core.os.render.backend.vk.vulkan
use core.os.render.viewer.graphics.gpu.shader as lib_shader
use core.os.render.viewer.graphics.scene.camera as camera

;; (camera contract merged into this module)
use core.os.render.viewer.base.shared.contract as render_contract
use core.os.render.viewer.graphics.texture.atlas as lib_atlas
use core.os.render.backend.tty as render_tty
use core.os.render.viewer.graphics.scene.env as render_env
use core.os.ui.font.truetype as lib_ttf
use core.os.ui.font.shape as lib_shape
use core.str as lib_str
use core.math.encoding.base as str_base
use core.math.encoding.bytes
use core.os (file_exists, file_read, file_write)
use core.os.sys as os_sys
use core.os.fs as lib_fs
use core.os.path as lib_path
use core.os.thread
use core.os.time as ostime
use core.math
use core.os.render.viewer.graphics.geometry.matrix
use core.math.vector
use core.math.hash as lib_hash
use core.math.parse.img as lib_img
use core.math.parse.data.zlib as lib_zlib
use core.math.parse.3d.obj as lib_obj
use core.cache as cache

#if comptime { os() == "web" } {
   @inline
   fn _is_web() bool { true }
   extern "" {
      fn _web_gl_begin_mode_3d(f64 x, f64 y, f64 z) bool as "core.os.render.begin_mode_3d"
      fn _web_matrix(list values,i64 model) bool as "ny_web_3d_matrix"
      fn _web_matrix_f32(ptr raw,i64 model) bool as "ny_web_3d_matrix_f32"
      fn _web_draw_mesh_f32(ptr mat,ptr data,i64 count,ptr indices,i64 n,i64 flags,i64 color) bool as "ny_web_3d_draw_mesh_f32"
      fn _web_mesh(ptr data,i64 count,ptr indices,i64 n,i64 flags,i64 color) bool as "ny_web_3d_mesh"
      fn _web_sun(f64 az,f64 el,f64 angle,f64 energy) bool as "ny_web_3d_sun"
      fn _web_vertices(ptr data,i64 count,i64 mode) bool as "ny_web_3d_vertices"
      fn _web_gl_end_mode_3d() bool as "core.os.render.end_mode_3d"
      fn _web_set_clear_color(f64 r, f64 g, f64 b, f64 a) bool as "ny_web_set_clear_color"
      fn _web_gl_draw_cube(f64 x, f64 y, f64 z, f64 size, f64 r, f64 g, f64 b, f64 a) bool as "core.os.render.draw_cube"
      fn _web_rects(ptr pixels, i64 w, i64 h, ptr records, i64 count, i64 stride, i64 left, i64 top, i64 right, i64 bottom) i64 as "ny_web_surface_rects"
      fn _web_fill(ptr pixels, i64 w, i64 h, i64 x0, i64 y0, i64 x1, i64 y1, i64 color) i64 as "ny_web_surface_fill"
      fn _web_font(str path, i64 size) i64 as "ny_web_surface_font"
      fn _web_font_free(i64 font) i64 as "ny_web_surface_font_free"
      fn _web_width(i64 font, str text, f64 spacing) f64 as "ny_web_surface_width"
      fn _web_height(i64 font) f64 as "ny_web_surface_height"
      fn _web_text(ptr pixels, i64 w, i64 h, i64 font, str text, f64 x, f64 y, i64 color, f64 spacing) i64 as "ny_web_surface_text"
      fn _web_canvas_width() int as "ny_web_canvas_width"
      fn _web_canvas_height() int as "ny_web_canvas_height"
   }
} #else {
   @inline
   fn _is_web() bool { false }
   fn _web_gl_begin_mode_3d(f64 x, f64 y, f64 z) bool { false }
   fn _web_matrix(list values,i64 model) bool { false }
   fn _web_matrix_f32(ptr raw,i64 model) bool { false }
   fn _web_draw_mesh_f32(ptr mat,ptr data,i64 count,ptr indices,i64 n,i64 flags,i64 color) bool { false }
   fn _web_mesh(ptr data,i64 count,ptr indices,i64 n,i64 flags,i64 color) bool { false }
   fn _web_sun(f64 az,f64 el,f64 angle,f64 energy) bool { false }
   fn _web_vertices(ptr data,i64 count,i64 mode) bool { false }
   fn _web_gl_end_mode_3d() bool { false }
   fn _web_set_clear_color(f64 r, f64 g, f64 b, f64 a) bool { false }
   fn _web_gl_draw_cube(f64 x, f64 y, f64 z, f64 size, f64 r, f64 g, f64 b, f64 a) bool { false }
   fn _web_rects(ptr pixels, i64 w, i64 h, ptr records, i64 count, i64 stride, i64 left, i64 top, i64 right, i64 bottom) i64 { 0 }
   fn _web_fill(ptr pixels, i64 w, i64 h, i64 x0, i64 y0, i64 x1, i64 y1, i64 color) i64 { 0 }
   fn _web_font(str path, i64 size) i64 { 0 }
   fn _web_font_free(i64 font) i64 { 0 }
   fn _web_width(i64 font, str text, f64 spacing) f64 { 0.0 }
   fn _web_height(i64 font) f64 { 0.0 }
   fn _web_text(ptr pixels, i64 w, i64 h, i64 font, str text, f64 x, f64 y, i64 color, f64 spacing) i64 { 0 }
   fn _web_canvas_width() int { 0 }
   fn _web_canvas_height() int { 0 }
} #endif
def BACKEND_NONE = 0
def BACKEND_GL   = 1
def BACKEND_VK   = 2
def BACKEND_MOCK = 3
def BACKEND_TTY  = 4
def BACKEND_AUTO = 5
def WHITE = [1.0, 1.0, 1.0, 1.0]
def BLACK = [0.0, 0.0, 0.0, 1.0]
def RED   = [1.0, 0.0, 0.0, 1.0]
def GREEN = [0.0, 1.0, 0.0, 1.0]
def BLUE  = [0.0, 0.0, 1.0, 1.0]
def YELLOW= [1.0, 1.0, 0.0, 1.0]
def CYAN  = [0.0, 1.0, 1.0, 1.0]
def MAGENTA=[1.0, 0.0, 1.0, 1.0]
def ORANGE =[1.0, 0.5, 0.0, 1.0]
def PURPLE =[0.5, 0.0, 0.5, 1.0]
def GRAY  = [0.5, 0.5, 0.5, 1.0]
def CLEAR = [0.0, 0.0, 0.0, 0.0]
def FONT_FILTER_DEFAULT = -1
def FONT_FILTER_NEAREST = 0
def FONT_FILTER_LINEAR = 1
def FONT_FILTER_BILINEAR = 1

;; Vulkan non-dispatchable handles are opaque 64-bit integers, not pointers:
;; a `ptr` field decodes them as tagged pointers and mangles id-style handles
;; (validation layers, some drivers), binding an invalid index buffer.
@repr(c)
@pack(8)
struct MeshGpuDrawSlab {
   i64 sbuf_handle,
   i64 sbuf_offset,
   i64 ibuf,
   i64 ibuf_offset,
   i32 draw_count,
   i32 idx_count,
   i32 flags,
   i32 idx_u32
}

fn _font_path_wants_nearest(str path) bool {
   def p = lib_str.lower(path)
   if lib_str.find(p, "monocraft") >= 0 { return true }
   if lib_str.find(p, "pixel") >= 0 { return true }
   if lib_str.find(p, "bitmap") >= 0 { return true }
   if lib_str.find(p, "terminus") >= 0 { return true }
   false
}

fn _font_resolve_filter(int filter, any info=0, str path="") int {
   def forced = ui_profile.env_lower_cached("NY_GL_FONT_FILTER")
   if forced == "nearest" { return FONT_FILTER_NEAREST }
   if forced == "linear" || forced == "bilinear" { return FONT_FILTER_LINEAR }
   if is_int(filter) && filter >= 0 { return filter ? FONT_FILTER_LINEAR : FONT_FILTER_NEAREST }
   if path.len > 0 && _font_path_wants_nearest(path) { return FONT_FILTER_NEAREST }
   if info && !info.get("is_scalable", true) && !info.get("is_color", false) { return FONT_FILTER_NEAREST }
   FONT_FILTER_LINEAR
}

fn _slab_i32(int slab, int off) int {
   if !slab { return -1 }
   def n = int(load32(slab, off))
   if n > 2147483647 { return n - 4294967296 }
   n
}

fn color_alpha(any c, f64 a) vec4 {
   "Returns color `c` with the same RGB and replaced alpha."
   vec4(_color_at(c, 0, 1.0), _color_at(c, 1, 1.0), _color_at(c, 2, 1.0), a)
}

mut _text_batch_open = false
mut _active_win = nil
mut any _active_scene_group = nil
mut ptr _active_scene_gpu_slab = 0
mut any _active_scene_render_parts = nil
mut any _active_scene_gpu_parts = nil
mut _active_scene_count = 0
mut _active_scene_optical_start = 0
mut _active_scene_blend_start = 0
mut _active_scene_has_optical = false
mut _active_scene_has_blend = true
mut _active_scene_model_baked = false
mut _active_scene_parts_baked = false
mut ptr _active_scene_light_slab = 0
mut int _draw_lights_revision = 0
mut f64 _active_scene_unit_scale = 1.0
mut _active_scene_light_count = 0
mut _active_scene_have_lights = false
mut _active_scene_gpu_ready = false
mut _active_scene_force_cpu_anim = false
mut _active_scene_skip_part_cull = false
mut _active_scene_cpu_optical_start = -1

;; True when an opaque/mask part follows the first optical part, so the
;; parts must be split by bucket rather than drawn as two index ranges.
mut _active_scene_cpu_optical_mixed = false
mut _vk_cam_pos_valid = false
mut _vk_cam_pos_x = 0.0
mut _vk_cam_pos_y = 0.0
mut _vk_cam_pos_z = 0.0
mut _start_time = 0
mut _start_time_sec = 0.0
mut _last_frame_time = 0
mut bool _introspect_vsync_requested = false
mut int _introspect_last_end_ns = 0
mut int _introspect_begin_ns = 0
mut int _introspect_win_frames = 0
mut int _introspect_win_ns = 0
mut int _introspect_win_draw_ns = 0
mut int _introspect_total_frames = 0
mut f64 _current_frame_time = 0.0
mut int _replay_rendered_frames = 0
mut _frame_time_accum = 0.0

;; Offline capture/simulation clock. While enabled, frame time, delta and
;; elapsed time come from the caller instead of wall time, so a recording can
;; hold a frame or fast-forward animation without sleeping for playback.
mut bool _manual_clock = false
mut f64 _manual_time_sec = 0.0
mut f64 _manual_dt_sec = 0.0
mut _skybox_yaw_deg = 0.0
mut _skybox_pitch_deg = 0.0
mut _skybox_fov_deg = 60.0
mut _backend = 2
mut _cpu_buf = 0

;; Porter-Duff operator of later 2D draws (0 = source-over, straight alpha).
mut int _blend_op = 0
mut _cpu_w = 0
mut _cpu_h = 0
mut _cpu_clear_color = 0xFF000000
mut any _gl_capture_pixels = nil
mut _gl_capture_w = 0
mut _gl_capture_h = 0
mut _gl_capture_ready = false
mut _gl_capture_pending = false
mut _fonts = dict(32)
mut int _next_font_id = 1
mut _default_font_id = 0
mut _default_font_fail_sizes = dict(8)
mut _retired_meshes = []
mut _shape_scratch = 0
mut _shape_scratch_cap = 0
mut _shape_scratch_used = 0
mut any _proj_matrix = nil
mut any _view_matrix = nil
mut any _mvp_matrix = nil
mut ptr _scene_planes=0
mut bool _planes_ready=false
mut _raw_mvp = 0
mut _3d_proj = 0
mut _3d_view = 0
mut _3d_mvp = 0
mut _3d_last_aspect = 0.0
mut _3d_last_fovy = 0.0
mut _scene_proj_mode = 0
mut f64 _proj_fov = 120.0
mut _proj_zoom = 40.0
mut _font_cache_by_key = dict(32)
mut _font_info_cache = dict(32)
mut _font_priming = false
mut dict _font_dirty = dict(8)
mut dict _font_gpu_ready = dict(8)
mut dict _font_gpu_backend = dict(8)
mut int _font_sync_fast_id = -1
mut str _font_sync_fast_backend = ""
mut int _font_fast_vk_env_gen = -1
mut bool _font_fast_vk_env_val = true
mut _font_defer_flush_enabled = -1
mut _builtin_font_cache = dict(8)
mut _auto_show_pending = false
mut _text_batch_info = 0
mut _grid_cache = dict(16)
mut _axes_cache = dict(8)
mut _grid_axes_cache_keys = []
mut _grid_axes_cache_vals = []
mut _grid_axes_last_key = ""
mut _grid_axes_last_cache = 0
mut _grid_axes_last_qrdx = -2147483648
mut _grid_axes_last_qrdz = -2147483648
mut _grid_axes_last_qadx = -2147483648
mut _grid_axes_last_qadz = -2147483648
mut _fallback_paths_cached = false
mut _fallback_paths = []
mut _fallback_info_cache = dict(32)
mut _fallback_meta_cache = dict(32)
mut _fallback_scan_out = []
mut _fallback_scan_seen = dict(8)
mut _fallback_scan_active = false
mut _fallback_scan_started = false
mut _fallback_cache_path = ""

fn _ensure_grid_axes_cache_lists() any {
   if !is_list(_grid_axes_cache_keys) { _grid_axes_cache_keys = [] }
   if !is_list(_grid_axes_cache_vals) { _grid_axes_cache_vals = [] }
}

def _MESH_GPU_LINES = 1
def _MESH_GPU_UNLIT = 2
def _MESH_GPU_NOCULL = 4
def _MESH_GPU_INDEXED = 8
def _MESH_GPU_POINTS = 16
mut _gltf_safe_visible = -1
mut _tex_mips_cache = -1
mut _font_fallback_mode_cache = -1
mut _font_prime_mode_cache = -1
mut _deep_log_mesh_counter = 0
mut _mesh_diag_counter = 0

fn _ensure_font_info_cache(bool fallback) dict {
   if fallback {
      if !is_dict(_fallback_info_cache) { _fallback_info_cache = dict(32) }
      return _fallback_info_cache
   }
   if !is_dict(_font_info_cache) { _font_info_cache = dict(32) }
   _font_info_cache
}

fn _ensure_fallback_meta_cache() dict {
   if !is_dict(_fallback_meta_cache) { _fallback_meta_cache = dict(32) }
   _fallback_meta_cache
}

mut int _mod_env_gen = -1
mut bool _mod_force_cpu_blend = false
mut bool _mod_frustum_cull = true
mut bool _mod_slab_plane_cull = true
mut bool _mod_perf_test = false
mut bool _mod_hy_trace = false
mut bool _mod_hy_physics = true
mut bool _mod_gltf_autoplay = true
mut bool _mod_rigid_gpu_present = false
mut bool _mod_rigid_gpu_value = false

fn _refresh_mod_env() {
   def int gen = ui_profile.env_generation()
   if _mod_env_gen == gen { return }
   _mod_env_gen = gen
   _mod_force_cpu_blend = ui_profile.env_truthy_cached("NY_GLTF_FORCE_CPU_BLEND")
   _mod_frustum_cull = ui_profile.env_toggle_cached("NY_GLTF_FRUSTUM_CULL", true)
   _mod_slab_plane_cull = ui_profile.env_toggle_cached("NY_SLAB_PLANE_CULL", true)
   _mod_perf_test = ui_profile.env_truthy_cached("NY_UI_PERF_TEST")
   _mod_hy_trace = ui_profile.env_truthy_cached("NY_HYBRID_TRACE")
   _mod_hy_physics = ui_profile.env_toggle_cached("NY_HYBRID_PHYSICS", true)
   _mod_gltf_autoplay = ui_profile.env_toggle_cached("NY_GLTF_AUTOPLAY", true)
   _mod_rigid_gpu_present = ui_profile.env_present_cached("NY_GLTF_RIGID_GPU_ANIM")
   _mod_rigid_gpu_value = _mod_rigid_gpu_present && ui_profile.env_toggle_cached("NY_GLTF_RIGID_GPU_ANIM", false)
}

fn _mod_rigid_gpu_anim_enabled(bool fallback) bool {
   _refresh_mod_env()
   _mod_rigid_gpu_present ? _mod_rigid_gpu_value : fallback
}

fn _gltf_force_cpu_blend_enabled() bool {
   _refresh_mod_env()
   _mod_force_cpu_blend
}

fn _slab_plane_cull_enabled() bool {
   ;; NY_SLAB_PLANE_CULL=0 restores drawing every GPU part in planes-only views.
   _refresh_mod_env()
   _mod_slab_plane_cull
}

fn _gltf_frustum_cull_enabled() bool {
   _refresh_mod_env()
   _mod_frustum_cull
}

fn _mesh_perf_test_enabled() bool {
   _refresh_mod_env()
   _mod_perf_test
}

fn _mesh_hybrid_trace_enabled() bool {
   _refresh_mod_env()
   _mod_hy_trace
}

fn _env_full_none_mode(str name) int {
   match ui_profile.env_lower_cached(name) {
      "full", "1", "true", "yes", "on" -> 1
      "none", "0", "false", "no", "off" -> 2
      _ -> 0
   }
}

fn _font_fallback_mode() int {
   if _font_fallback_mode_cache != -1 { return _font_fallback_mode_cache }
   _font_fallback_mode_cache = _env_full_none_mode("NY_FONT_FALLBACK")
   _font_fallback_mode_cache
}

fn _font_prime_mode() int {
   if _font_prime_mode_cache != -1 { return _font_prime_mode_cache }
   _font_prime_mode_cache = _env_full_none_mode("NY_FONT_PRIME")
   _font_prime_mode_cache
}

fn _font_prime_extended_default() bool {
   if _backend == BACKEND_GL {
      return ui_profile.env_truthy_cached("NY_GL_FONT_EAGER_EXTENDED")
   }
   ui_profile.env_truthy_cached("NY_VK_FONT_EAGER_EXTENDED")
}

fn _font_atlas_size(int requested, int fallback) int {
   ;; Texture atlases are uploaded as power-of-two pages; an arbitrary env value
   ;; selects the smallest page that still holds the request.
   mut size = int(requested) > 0 ? int(requested) : int(fallback)
   if size < 512 { size = 512 }
   if size > 4096 { size = 4096 }
   mut page = 512
   while page < size { page *= 2 }
   page
}

fn _font_primary_atlas_size() int {
   _font_atlas_size(ui_profile.env_int_cached("NY_FONT_ATLAS_SIZE", 1024, 512, 4096), 1024)
}

fn _font_fallback_atlas_size() int {
   _font_atlas_size(ui_profile.env_int_cached("NY_FONT_FALLBACK_ATLAS_SIZE", 2048, 512, 4096), 2048)
}

fn _font_keep_bitmap_data() bool {
   if ui_profile.env_truthy_cached("NY_FONT_KEEP_BITMAPS") { return true }
   if ui_profile.env_truthy_cached("NY_FONT_DROP_BITMAPS") { return false }
   _backend == BACKEND_GL
}

fn _texture_cache_write_max_bytes() int {
   def mb = ui_profile.env_int_cached("NY_TEX_CACHE_WRITE_MAX_MB", 64, 0, 4096)
   mb <= 0 ? 0 : mb * 1024 * 1024
}

fn _deep_should_log_mesh() bool {
   if !ui_profile.debug_deep_enabled() { return false }
   _deep_log_mesh_counter += 1
   (_deep_log_mesh_counter % 600) == 1
}

mut int _mesh_diag_gen= -1
mut bool _mesh_diag_enabled=false
mut bool _mesh_pipe_trace=false
mut bool _mesh_env_primitive_line_markers=false
mut bool _mesh_env_small_triangles=false
mut bool _mesh_env_task_materials=false
mut bool _mesh_env_subpixel_cull=false
mut bool _mesh_deep_log_on=false

fn _refresh_mesh_diag() {
   def gen=ui_profile.env_generation()
   if gen==_mesh_diag_gen { return }
   _mesh_diag_gen=gen
   _mesh_pipe_trace=ui_profile.env_truthy_cached("NY_MESH_PIPE_TRACE")
   _mesh_diag_enabled=_mesh_pipe_trace || ui_profile.env_truthy_cached("NY_GLTF_FORCE_GROUP_DIAG")
   _mesh_env_primitive_line_markers=ui_profile.env_truthy_cached("NY_UI_PRIMITIVE_LINE_MARKERS")
   _mesh_env_small_triangles=ui_profile.env_truthy_cached("NY_UI_SMALL_TRIANGLES")
   _mesh_env_task_materials=ui_profile.env_truthy_cached("NY_UI_MESH_TASK_MATERIALS")
   _mesh_env_subpixel_cull=ui_profile.env_truthy_cached("NYTRIX_VK_SUBPIXEL_CULL")
   _mesh_deep_log_on=ui_profile.debug_deep_enabled()
}

@inline
fn _mesh_diag(str msg) any {
   if !_mesh_diag_enabled { return 0 }
   if _mesh_diag_counter < 24 { ui_profile.print_text("[mesh:diag] " + msg) }
   _mesh_diag_counter += 1
   0
}

fn _set_material_packed_defaults(
   int material_u32 = 0,
   int base_tex_id = -1,
   int alpha_u32 = 0,
   int normal_tex_id = -1,
   int ext2_tex_word = 0x80000000,
   int vc_mode = 0
) any {
   if _backend == BACKEND_GL {
      lib_glr.set_material_packed(
         0xffffffff,
         material_u32,
         0, -1, 0, base_tex_id, alpha_u32, -1,
         0, 0, 0, 0,
         0, 0, 0, 0,
         0, 0, 0, 0,
         0, 0, 0, 0,
         0, normal_tex_id, ext2_tex_word, vc_mode
      )
      return 0
   }
   lib_vkr.set_material_packed(
      0xffffffff,
      material_u32,
      0, -1, 0, base_tex_id, alpha_u32, -1,
      0, 0, 0, 0,
      0, 0, 0, 0,
      0, 0, 0, 0,
      0, 0, 0, 0,
      0, normal_tex_id, ext2_tex_word, vc_mode
   )
}

fn _reset_material_state() any {
   if _backend == BACKEND_VK {
      _set_material_packed_defaults()
   } elif _backend == BACKEND_GL {
      lib_glr.set_ui_material(-1, 0, 12)
   }
}

fn mesh_create_cpu_part_from_raw(any part, any opts=0) list {
   "Creates a CPU mesh from a raw glTF part and returns [part, mesh]."
   if !is_dict(part) { return [part, 0] }
   def vptr = part.get("vptr", 0)
   def vcnt = int(part.get("vcnt", 0))
   if !vptr || vcnt <= 0 { return [part, 0] }
   def iptr = part.get("iptr", 0)
   def icnt = int(part.get("icnt", 0))
   mut part_opts = is_dict(opts) ? opts : (is_dict(part.get("opts", 0)) ? part.get("opts", 0) : dict(4))
   def is_lines = part_opts.get("is_lines", false)
   part_opts["storage"] = "cpu"
   mut any mesh = nil
   if iptr && icnt > 0 { mesh = mesh_create_indexed(vptr, vcnt, iptr, icnt, part_opts, is_lines) } else { mesh = mesh_create_cpu(vptr, vcnt, is_lines, part_opts) }
   if is_dict(mesh) { part["mesh"] = mesh }
   [part, mesh]
}

fn _rebuild_drawable_parts_from_raw(any parts) list {
   mut out = []
   if !is_list(parts) { return out }
   def parts_n = parts.len
   mut i = 0
   while i < parts_n {
      mut part = parts[i]
      if is_dict(part) {
         mut opts = is_dict(part.get("opts", 0)) ? part.get("opts", 0) : dict(4)
         def built = mesh_create_cpu_part_from_raw(part, opts)
         part = built.get(0, part)
         mut any mesh = built.get(1, nil)
         if is_dict(mesh) {
            mesh["tex_id"] = int(part.get("tex_id", -1))
            mesh["vc_mode"] = int(part.get("vc_mode", 0))
            def part_mat_slab = render_utils.pack_material_slab(part)
            if part_mat_slab {
               mesh["material_slab"] = part_mat_slab
               part["material_slab"] = part_mat_slab
            }
            part["mesh"] = mesh
         }
      }
      out = out.append(part)
      i += 1
   }
   out
}

fn _anim_apply_part_overrides(
   dict part,
   int node_idx,
   int skin_idx,
   dict anim_mats,
   bool use_vis_map,
   any vis_map,
   bool fast_numeric_anim,
   bool have_ptr_overrides,
   list ptr_overrides
) list {
   "Applies non-skin animation overrides to a single drawable part.
   Returns [part, changed]."
   mut part_changed = false
   if node_idx >= 0 {
      if skin_idx < 0 {
         def world_list = anim_mats.get("__world_list", 0)
         def next_model = (is_list(world_list) && node_idx >= 0 && node_idx < world_list.len) ? world_list.get(node_idx, 0) : anim_mats.get(node_idx, anim_mats.get(to_str(node_idx), 0))
         if is_list(next_model) && to_int(next_model) != to_int(part.get("model", 0)) {
            part["model"] = next_model
            part_changed = true
         }
      }
      if use_vis_map {
         def next_visible = vis_map.get(node_idx, true) ? true : false
         if (part.get("visible", true) ? true : false) != next_visible {
            part["visible"] = next_visible
            part_changed = true
         }
      }
   }
   if skin_idx >= 0 && part.contains("skin_mesh_bind_world") {
      def bind_model = part.get("skin_mesh_bind_world", part.get("model", 0))
      if to_int(bind_model) != to_int(part.get("model", 0)) {
         part["model"] = bind_model
         part_changed = true
      }
   }
   if !fast_numeric_anim && have_ptr_overrides {
      def mat_part = render_utils.gltf_anim_apply_material_pointer_overrides(part, ptr_overrides)
      if to_int(mat_part) != to_int(part) {
         part = mat_part
         part_changed = true
      }
   }
   [part, part_changed]
}

fn _anim_wrapped_time(dict group, f64 frame_time) f64 {
   def anim_duration = float(group.get("anim_duration", 0.0))
   def use_anim_time = group.get("anim_time_override", false)
   mut t = use_anim_time ? float(group.get("anim_time", frame_time)) : float(frame_time)
   if anim_duration > 0.0 {
      while t >= anim_duration { t -= anim_duration }
      while t < 0.0 { t += anim_duration }
   }
   t
}

fn _anim_sample_overrides(dict gltf_data, int anim_count, int anim_idx, f64 t) dict {
   mut overrides = dict(0)
   if anim_count > 0 {
      if anim_idx < 0 { overrides = gltf.gltf_sample_animation_merged(gltf_data, t) } else { overrides = gltf.gltf_sample_animation(gltf_data, anim_idx, t) }
   }
   overrides
}

fn _anim_apply_morph_rebuild(dict group, dict gltf_data, dict overrides, any mat_records, any parts) list {
   def morph_apply = gltf.gltf_apply_morph_weights(gltf_data, overrides)
   mut next_gltf = morph_apply.get(0, gltf_data)
   def morph_changed = morph_apply.get(1, false) ? true : false
   if is_dict(next_gltf) && to_int(next_gltf) != to_int(gltf_data) { group["gltf_data"] = next_gltf } else { next_gltf = gltf_data }
   if !morph_changed { return [group, next_gltf, parts, false] }
   def rebuilt = gltf.gltf_to_mesh_group_indexed(next_gltf, 0, mat_records)
   if !(is_dict(rebuilt) && is_list(rebuilt.get("parts", 0))) { return [group, next_gltf, parts, false] }
   def raw_parts = rebuilt.get("parts", parts)
   mut next_parts = parts
   ;; Loaded scenes reorder their parts, so pair by source index, not place.
   def int paired = render_utils.gltf_sync_morph_parts_from_raw(parts, raw_parts)
   if paired == 0 {
      if is_list(parts) && parts.len == raw_parts.len && parts.len > 0 { next_parts = render_utils.gltf_sync_drawable_parts_from_raw(parts, raw_parts, true, true) } else { next_parts = _rebuild_drawable_parts_from_raw(raw_parts) }
   }
   group["min"] = rebuilt.get("min", group.get("min", 0))
   group["max"] = rebuilt.get("max", group.get("max", 0))
   def gpu_state = group.get("gpu_draw_state", 0)
   if is_list(gpu_state) && gpu_state.len >= 7 {
      gpu_state[4] = 0
      group["gpu_draw_state"] = gpu_state
   }
   [group, next_gltf, next_parts, true]
}

fn _anim_apply_parts(
   any parts,
   any gltf_data,
   any anim_mats,
   bool use_vis_map,
   any vis_map,
   bool fast_numeric_anim,
   bool have_ptr_overrides,
   list ptr_overrides,
   any skin_mats_cache
) list {
   def parts_n = parts.len
   mut i = 0
   mut parts_changed = false
   def world_list = is_dict(anim_mats) ? anim_mats.get("__world_list", 0) : 0
   def have_world_list = is_list(world_list)
   while i < parts_n {
      mut part = parts[i]
      if is_dict(part) {
         def node_idx = int(part.get("node_idx", -1))
         def skin_idx = int(part.get("skin_idx", -1))
         if node_idx < 0 && skin_idx < 0 && (fast_numeric_anim || !have_ptr_overrides) {
            i += 1
            continue
         }
         mut part_changed = false
         if node_idx >= 0 {
            if skin_idx < 0 {
               mut next_model = 0
               if have_world_list && node_idx < world_list.len {
                  next_model = world_list.get(node_idx, 0)
               } elif is_dict(anim_mats) && anim_mats.contains(node_idx) {
                  next_model = anim_mats.get(node_idx, 0)
               } else {
                  next_model = anim_mats.get(to_str(node_idx), 0)
               }
               if is_list(next_model) {
                  if to_int(next_model) != to_int(part.get("model", 0)) {
                     part["model"] = next_model
                     part_changed = true
                  }
               }
            }
            if use_vis_map {
               def next_visible = vis_map.get(node_idx, true) ? true : false
               if (part.get("visible", true) ? true : false) != next_visible {
                  part["visible"] = next_visible
                  part_changed = true
               }
            }
         }
         if skin_idx >= 0 && part.contains("skin_mesh_bind_world") {
            def bind_model = part.get("skin_mesh_bind_world", part.get("model", 0))
            if to_int(bind_model) != to_int(part.get("model", 0)) {
               part["model"] = bind_model
               part_changed = true
            }
         }
         if !fast_numeric_anim && have_ptr_overrides {
            def mat_part = render_utils.gltf_anim_apply_material_pointer_overrides(part, ptr_overrides)
            if to_int(mat_part) != to_int(part) {
               part = mat_part
               part_changed = true
            }
         }
         if skin_idx >= 0 {
            def skin_part = gltf.gltf_apply_skinning(part, gltf_data, anim_mats, skin_mats_cache)
            if to_int(skin_part) != to_int(part) {
               part = skin_part
               part_changed = true
            }
            _=mesh_update_gltf_skin(part,gltf_data,anim_mats,skin_mats_cache)
         }
         if part_changed {
            parts[i] = part
            parts_changed = true
         }
      }
      i += 1
   }
   [parts, parts_changed]
}

fn _anim_parts_keep_gltf_node_identity(any parts, any raw_parts) bool {
   "Checks whether draw-ready rigid glTF parts still map to the original animated node ids."
   if !is_list(parts) || !is_list(raw_parts) { return false }
   if parts.len <= 0 || parts.len != raw_parts.len { return false }
   mut seen = dict(max(4, parts.len * 2))
   mut ri = 0
   while ri < raw_parts.len {
      def rp = raw_parts.get(ri, 0)
      if is_dict(rp) {
         def rn = int(rp.get("node_idx", -1))
         if rn >= 0 { seen[rn] = int(seen.get(rn, 0)) + 1 }
      }
      ri += 1
   }
   if seen.len <= 0 { return false }
   mut matched = 0
   mut pi = 0
   while pi < parts.len {
      def p = parts.get(pi, 0)
      if !is_dict(p) { return false }
      def pn = int(p.get("node_idx", -1))
      if pn < 0 { return false }
      def count = int(seen.get(pn, 0))
      if count <= 0 { return false }
      seen[pn] = count - 1
      matched += 1
      pi += 1
   }
   matched == parts.len
}

fn _anim_time_same(any a, any b) bool {
   abs(float(a) - float(b)) <= 0.0000005
}

fn _anim_gpu_rec_mat_idx(any rec) int {
   if !is_list(rec) { return -1 }
   if rec.len > 47 { return int(rec.get(47, -1)) }
   def rec_mesh = rec.get(40, 0)
   is_dict(rec_mesh) ? int(rec_mesh.get("mat_idx", rec_mesh.get("material_idx", -1))) : -1
}

fn _anim_part_matches_gpu_rec(any part, any rec) bool {
   if !is_dict(part) || !is_list(rec) { return false }
   if int(part.get("node_idx", -1)) != int(rec.get(11, -1)) { return false }
   if int(part.get("mat_idx", part.get("material_idx", -1))) != _anim_gpu_rec_mat_idx(rec) { return false }
   if int(part.get("tex_id", -1)) != int(rec.get(0, -1)) { return false }
   def pv = int(part.get("vcnt", -1))
   def pi = int(part.get("icnt", -1))
   if pv >= 0 && int(rec.get(6, -1)) >= 0 && pv != int(rec.get(6, -1)) { return false }
   if pi >= 0 && int(rec.get(7, -1)) >= 0 && pi != int(rec.get(7, -1)) { return false }
   true
}

fn _anim_part_node_matches_gpu_rec(any part, any rec) bool {
   is_dict(part) && is_list(rec) && int(part.get("node_idx", -1)) == int(rec.get(11, -2))
}

fn _anim_part_gpu_key(any part) str {
   if !is_dict(part) { return "" }
   to_str(int(part.get("node_idx", -1))) + ":" +
   to_str(int(part.get("mat_idx", part.get("material_idx", -1)))) + ":" +
   to_str(int(part.get("tex_id", -1))) + ":" +
   to_str(int(part.get("vcnt", -1))) + ":" +
   to_str(int(part.get("icnt", -1)))
}

fn _anim_rec_gpu_key(any rec) str {
   if !is_list(rec) || rec.len <= 47 { return "" }
   def node_idx = int(rec.get(11, -1))
   def vcnt = int(rec.get(6, -1))
   def icnt = int(rec.get(7, -1))
   if node_idx < 0 || vcnt < 0 || icnt < 0 { return "" }
   to_str(node_idx) + ":" +
   to_str(_anim_gpu_rec_mat_idx(rec)) + ":" +
   to_str(int(rec.get(0, -1))) + ":" +
   to_str(vcnt) + ":" +
   to_str(icnt)
}

fn _anim_build_part_gpu_maps(any parts) list {
   mut exact = dict(16)
   mut valid = is_list(parts) && parts.len > 0
   if !is_list(parts) { return [exact, false] }
   mut i = 0
   def n = parts.len
   while i < n {
      def p = parts.get(i, 0)
      if is_dict(p) {
         def k = _anim_part_gpu_key(p)
         if k.len <= 0 || int(p.get("node_idx", -1)) < 0 ||
         int(p.get("vcnt", -1)) < 0 || int(p.get("icnt", -1)) < 0 {
            valid = false
         } elif exact.contains(k) {
            ;; Duplicate composite identities are ambiguous. Never pick the
            ;; first primitive or fall back to node/order matching.
            exact[k] = -1
            valid = false
         } else {
            exact[k] = i
         }
      } else {
         valid = false
      }
      i += 1
   }
   [exact, valid]
}

fn _anim_find_part_index_for_gpu_rec_fast(any parts, dict used, dict exact, any rec) int {
   def k = _anim_rec_gpu_key(rec)
   if k.len <= 0 { return -1 }
   def idx = int(exact.get(k, -1))
   if idx >= 0 && idx < parts.len && !used.get(idx, false) &&
   _anim_part_matches_gpu_rec(parts.get(idx, 0), rec) { return idx }
   -1
}

fn _anim_sync_gpu_rec_from_part(any rec, any part) any {
   if !is_list(rec) || !is_dict(part) { return rec }
   rec[10] = part.get("model", rec.get(10, 0))
   rec[37] = part.get("visible", true) ? 1 : 0
   rec
}

fn _anim_model_matrix_offset(any model_m) int {
   if !is_list(model_m) { return -1 }
   def n = model_m.len
   mut off = -1
   if n == 18 && (is_int(model_m.get(0, 0)) || is_float(model_m.get(0, 0))) &&
   (is_int(model_m.get(1, 0)) || is_float(model_m.get(1, 0))) &&
   int(model_m.get(0, 0)) == 4 && int(model_m.get(1, 0)) == 4 {
      off = 2
   } elif n >= 18 && is_str(model_m.get(16, 0)) {
      off = 0
   } elif n >= 16 {
      off = 0
   }
   if off < 0 { return -1 }
   mut i = 0
   while i < 16 {
      def value = model_m.get(off + i, 0)
      if !is_int(value) && !is_float(value) { return -1 }
      def f = float(value)
      if is_nan(f) || is_inf(f) { return -1 }
      i += 1
   }
   off
}

fn _anim_store_gpu_part_model(ptr base, any model_m) bool {
   if !base { return false }
   ;; Runtime/static glTF matrices come in two layouts:
   ;;   renderer mat4: [4,4,m00..m15]
   ;;   glTF mat4:     [m00..m15,"mat4",400]
   ;; Older animation packing only accepted the renderer layout and silently
   ;; left the slab model stale/identity for glTF node animation.  That made
   ;; simple assets like BoxAnimated freeze or split at high/sky positions.
   def off = _anim_model_matrix_offset(model_m)
   if off < 0 { return false }
   store32(base, 0, 252)
   mut j = 0
   while j < 16 {
      store32_f32(base + 64, float(model_m.get(off + j, (j == 0 || j == 5 || j == 10 || j == 15) ? 1.0 : 0.0)), j * 4)
      j += 1
   }
   true
}

fn _anim_sync_rigid_gpu_state(dict group, any parts) dict {
   mut gpu_parts = group.get("gpu_parts", 0)
   def gpu_count = int(group.get("gpu_parts_count", 0))
   if !is_list(parts) || !is_list(gpu_parts) || parts.len <= 0 || gpu_parts.len != parts.len || gpu_count != gpu_parts.len {
      group["anim_gpu_rigid_ready"] = false
      return group
   }
   ;; Dict/list storage can tag native pointers. Untag once before doing
   ;; per-record pointer arithmetic or writing the live slab.
   mut ptr gpu_slab = _scene_gpu_slab_ptr(group.get("gpu_parts_slab", 0))
   if !gpu_slab {
      group["anim_gpu_rigid_ready"] = false
      return group
   }
   def scene_lights_count = int(group.get("scene_lights_count", 0))
   def part_maps = _anim_build_part_gpu_maps(parts)
   def part_exact = part_maps.get(0, dict(0))
   if !bool(part_maps.get(1, false)) {
      group["anim_gpu_rigid_ready"] = false
      return group
   }
   mut used_parts = dict(max(4, parts.len * 2))
   mut part_indices = list(parts.len)
   __list_set_len(part_indices, parts.len)
   mut all_matched = true
   mut i = 0
   def parts_n = parts.len
   while i < parts_n {
      def rec0 = gpu_parts.get(i, 0)
      def part_i = _anim_find_part_index_for_gpu_rec_fast(parts, used_parts, part_exact, rec0)
      def part = part_i >= 0 ? parts.get(part_i, 0) : 0
      def model_m = is_dict(part) ? part.get("model", 0) : 0
      ;; Validate every matrix before the commit pass starts. A malformed
      ;; later record must not leave earlier slab transforms partially synced.
      if is_dict(part) && is_list(rec0) && _anim_model_matrix_offset(model_m) >= 0 {
         used_parts[part_i] = true
         part_indices[i] = part_i
      } else {
         all_matched = false
      }
      i += 1
   }
   if !all_matched || used_parts.len != parts_n {
      group["anim_gpu_rigid_ready"] = false
      return group
   }
   i = 0
   while i < parts_n {
      def rec0 = gpu_parts.get(i, 0)
      def part = parts.get(int(part_indices.get(i, -1)), 0)
      def rec = _anim_sync_gpu_rec_from_part(rec0, part)
      gpu_parts[i] = rec
      def base = gpu_slab + i * 256
      if !_anim_store_gpu_part_model(base, rec.get(10, 0)) {
         group["anim_gpu_rigid_ready"] = false
         return group
      }
      i += 1
   }
   group["gpu_parts"] = gpu_parts
   group["gpu_parts_slab"] = gpu_slab
   group["gpu_parts_count"] = gpu_parts.len
   group["gpu_draw_state"] = [
      gpu_slab,
      gpu_parts.len,
      int(group.get("gpu_optical_start", 0)),
      int(group.get("gpu_blend_start", gpu_parts.len)),
      group.get("has_blend", false) ? 1 : 0,
      0,
      group.get("scene_lights_slab", 0),
      scene_lights_count,
      group.get("has_optical", false) ? 1 : 0
   ]
   group["anim_gpu_rigid_ready"] = bool(gpu_slab) && gpu_parts.len > 0
   group
}

fn _group_rigid_gpu_anim_draw_ready(any group) bool {
   if !is_dict(group) { return false }
   ;; Only the sync pass can mark a fully matched slab ready for this pose.
   bool(group.get("anim_gpu_rigid_ready", false)) && bool(group.get("gpu_parts_slab", 0)) && int(group.get("gpu_parts_count", 0)) > 0
}

fn _apply_group_gltf_animation(dict group) dict {
   if !is_dict(group) { return group }
   mut gltf_data = group.get("gltf_data", 0)
   if !is_dict(gltf_data) { return group }
   def anim_count = int(group.get("anim_count", 0))
   def skin_count = int(group.get("skin_count", 0))
   def morph_count_total = int(group.get("morph_target_count", 0))
   if anim_count <= 0 && skin_count <= 0 && morph_count_total <= 0 { return group }
   def t = _anim_wrapped_time(group, float(_frame_time_accum))
   def anim_idx = int(group.get("anim_idx", 0))
   if int(group.get("anim_last_idx", -2147483647)) == anim_idx && _anim_time_same(group.get("anim_last_time", -1.0), t) {
      return group
   }
   def overrides = _anim_sample_overrides(gltf_data, anim_count, anim_idx, t)
   if !is_dict(overrides) {
      group["anim_gpu_rigid_ready"] = false
      return group
   }
   mut anim_mats = gltf.gltf_rebuild_animated_mats(gltf_data, overrides)
   def fast_numeric_anim = overrides.get("__fast_numeric", false) ? true : false
   def use_vis_map = fast_numeric_anim ? false : gltf.gltf_has_node_visibility(gltf_data, overrides)
   def vis_map = use_vis_map ? gltf.gltf_resolve_node_visibility(gltf_data, overrides) : 0
   def ptr_overrides = overrides.get("__pointers", 0)
   def have_ptr_overrides = is_list(ptr_overrides) && ptr_overrides.len > 0
   def mat_records = group.get("mat_records", 0)
   mut parts = group.get("parts", 0)
   mut parts_changed = false
   def raw_anim_parts = group.get("anim_raw_parts", 0)
   def rigid_node_anim = anim_count > 0 && skin_count <= 0 && morph_count_total <= 0 && is_list(raw_anim_parts) && raw_anim_parts.len > 0
   mut rigid_gpu_fast = false
   if rigid_node_anim {
      ;; Re-enter the original unmerged glTF primitive list before applying
      ;; sampled node matrices.  This preserves per-part node_idx for nested
      ;; parent/child animation and avoids rebuilding/converting the full glTF
      ;; asset every draw.
      def identity_known = bool(group.get("anim_parts_node_identity_ready", false)) && is_list(parts) && parts.len == raw_anim_parts.len
      if !identity_known && !_anim_parts_keep_gltf_node_identity(parts, raw_anim_parts) {
         parts = _rebuild_drawable_parts_from_raw(raw_anim_parts)
         group["anim_parts_node_identity_ready"] = false
      } else {
         group["anim_parts_node_identity_ready"] = true
      }
      ;; Rigid TRS animation does not mutate geometry or material payloads.
      def gpu_anim_parts = group.get("gpu_parts", 0)
      rigid_gpu_fast = _mod_rigid_gpu_anim_enabled(bool(group.get("rigid_resident", false))) && !use_vis_map && !have_ptr_overrides && is_list(parts) && is_list(gpu_anim_parts) && gpu_anim_parts.len == parts.len && int(group.get("gpu_parts_count", 0)) == parts.len && bool(group.get("gpu_parts_slab", 0))
      if !rigid_gpu_fast {
         group["gpu_parts"] = []
         group["gpu_parts_slab"] = 0
         group["gpu_parts_count"] = 0
      }
      mut gpu_state_anim_raw = group.get("gpu_draw_state", 0)
      if is_list(gpu_state_anim_raw) && gpu_state_anim_raw.len >= 2 {
         if !rigid_gpu_fast {
            gpu_state_anim_raw[0] = 0
            gpu_state_anim_raw[1] = 0
         }
         if gpu_state_anim_raw.len >= 6 { gpu_state_anim_raw[5] = 0 }
         elif gpu_state_anim_raw.len >= 5 { gpu_state_anim_raw[4] = 0 }
         group["gpu_draw_state"] = gpu_state_anim_raw
      }
      parts_changed = true
   }
   def skin_mats_cache = skin_count > 0 ? dict(max(4, skin_count * 2)) : 0
   if morph_count_total > 0 {
      def morph_state = _anim_apply_morph_rebuild(group, gltf_data, overrides, mat_records, parts)
      group, gltf_data, parts = morph_state.get(0, group), morph_state.get(1, gltf_data), morph_state.get(2, parts)
      parts_changed = morph_state.get(3, false) ? true : false
   }
   if !is_list(parts) {
      group["anim_gpu_rigid_ready"] = false
      return group
   }
   def part_state = _anim_apply_parts(parts, gltf_data, anim_mats, use_vis_map, vis_map, fast_numeric_anim, have_ptr_overrides, ptr_overrides, skin_mats_cache)
   parts = part_state.get(0, parts)
   parts_changed = parts_changed || (part_state.get(1, false) ? true : false)
   gltf.gltf_free_skin_mats_cache(skin_mats_cache)
   if parts_changed || anim_count > 0 || skin_count > 0 || morph_count_total > 0 {
      group["parts"] = parts
      group["parts_count"] = parts.len
      group["static_pose_gpu_ready"] = false
      group["parts_model_baked"] = false
      group["gpu_model_baked"] = false
      def gpu_state = group.get("gpu_draw_state", 0)
      if is_list(gpu_state) && gpu_state.len >= 9 {
         gpu_state[5] = 0
         group["gpu_draw_state"] = gpu_state
      } elif is_list(gpu_state) && gpu_state.len >= 7 {
         gpu_state[4] = 0
         group["gpu_draw_state"] = gpu_state
      }
   }
   if rigid_gpu_fast {
      group = _anim_sync_rigid_gpu_state(group, parts)
   } else {
      group["anim_gpu_rigid_ready"] = false
   }
   group["anim_last_idx"] = anim_idx
   group["anim_last_time"] = t
   group
}

fn fallback_scan_cb(any p) int {
   "Internal: Callback for font directory scanning. Adds discovered fonts to the fallback list."
   if !_fallback_scan_active { return 0 }
   if !p || !is_str(p) { return 0 }
   def lp = lib_str.lower(p)
   if !(lib_str.endswith(lp, ".ttf") || lib_str.endswith(lp, ".otf") || lib_str.endswith(lp, ".ttc") || lib_str.endswith(lp, ".otc")) { return 0 }
   if _fallback_scan_seen.get(p, 0) { return 0 }
   _fallback_scan_seen[p] = 1
   _fallback_scan_out = _fallback_scan_out.append(p)
   0
}

fn _fallback_cache_file() str {
   if _fallback_cache_path == "" { _fallback_cache_path = lib_path.join(cache_dir(), "nytrix_fallback_fonts.txt") }
   _fallback_cache_path
}

fn _fallback_cache_load() list {
   def path = _fallback_cache_file()
   if !file_exists(path) { return [] }
   match file_read(path) {
      ok(s) -> {
         if !is_str(s) || s.len == 0 { return [] }
         def parts = lib_str.split(s, "\n")
         mut out = []
         mut i = 0
         def parts_n = parts.len
         while i < parts_n {
            def p = lib_str.strip(parts[i])
            if p.len > 0 && lib_fs.is_file(p) { out = out.append(p) }
            i += 1
         }
         out
      }
      err(_) -> { return [] }
   }
}

fn _fallback_cache_write(list paths) int {
   if !is_list(paths) || paths.len == 0 { return 0 }
   mut s, i = lib_str.Builder(paths.len * 32 + 8), 0
   def paths_n = paths.len
   while i < paths_n {
      def p = paths[i]
      if is_str(p) && p.len > 0 {
         s = lib_str.builder_append(s, p)
         s = lib_str.builder_append(s, "\n")
      }
      i += 1
   }
   def text = lib_str.builder_to_str(s)
   lib_str.builder_free(s)
   if text.len > 0 { _ = file_write(_fallback_cache_file(), text) }
   0
}

mut _scratch_view = mat4_identity()
mut _scratch_proj = mat4_identity()
mut _scratch_mvp  = mat4_identity()
mut _cull_mvp     = mat4_identity()
mut _scratch_model_set = mat4_identity()
mut _scratch_model_mul = mat4_identity()
mut _scratch_model_conv = mat4_identity()
mut _scratch_model_saved_b = mat4_identity()
mut _scratch_marker_model = mat4_identity()

fn _ensure_matrix_scratch() any {
   if !is_dict(_grid_cache) { _grid_cache = dict(16) }
   if !is_dict(_axes_cache) { _axes_cache = dict(8) }
   if !_mat4_valid(_scratch_ident) { _scratch_ident = mat4_identity() }
   if !_mat4_valid(_scratch_view) { _scratch_view = mat4_identity() }
   if !_mat4_valid(_scratch_proj) { _scratch_proj = mat4_identity() }
   if !_mat4_valid(_scratch_mvp) { _scratch_mvp = mat4_identity() }
   if !_mat4_valid(_cull_mvp) { _cull_mvp = mat4_identity() }
   if !_mat4_valid(_scratch_model_set) { _scratch_model_set = mat4_identity() }
   if !_mat4_valid(_scratch_model_mul) { _scratch_model_mul = mat4_identity() }
   if !_mat4_valid(_scratch_model_conv) { _scratch_model_conv = mat4_identity() }
   if !_mat4_valid(_scratch_model_saved_b) { _scratch_model_saved_b = mat4_identity() }
   if !_mat4_valid(_scratch_marker_model) { _scratch_marker_model = mat4_identity() }
   0
}

mut _model_debug = -1
mut _model_debug_seen = dict(256)
mut _last_win_w = 1280.0
mut _last_win_h = 720.0
mut _scissor_stack = []
mut int _cpu_clip_x0 = 0
mut int _cpu_clip_y0 = 0
mut int _cpu_clip_x1 = 2147483647
mut int _cpu_clip_y1 = 2147483647
mut _last_ortho2d_l = 0.0
mut _last_ortho2d_r = 0.0
mut _last_ortho2d_b = 0.0
mut _last_ortho2d_t = 0.0
mut _last_ortho2d_valid = false
mut _ortho2d_active = false
mut _backend_pref = 2
mut _backend_requested = 2
mut _backend_auto_requested = false

;; The CPU surface is presented to the controlling terminal (see render.tty).
mut bool _tty_mode = false

;; Keys the terminal pressed last frame; a terminal sends no key-up.
mut list _tty_held_keys = []

fn _is_debug() int {
   ui_profile.debug_enabled() ? 1 : 0
}

fn _is_frame_debug() int {
   ui_profile.gfx_frame_trace_enabled() ? 1 : 0
}

fn _ensure_scissor_stack() any {
   if !is_list(_scissor_stack) { _scissor_stack = [] }
}

fn _cpu_pack_color(f64 r, f64 g, f64 b, f64 a) int {
   def rr = int(clamp01(r) * 255.0 + 0.5)
   def gg = int(clamp01(g) * 255.0 + 0.5)
   def bb = int(clamp01(b) * 255.0 + 0.5)
   def a8 = int(clamp01(a) * 255.0 + 0.5)
   return (a8 << 24) | (bb << 16) | (gg << 8) | rr
}

;; Capacity of the CPU surface allocation, which is kept across resizes.
mut int _cpu_cap = 0

fn _cpu_ensure_surface() bool {
   if !_active_win { return false }
   if _is_web() {
      ;; The browser owns the size: follow the canvas (rotation, resize,
      ;; device pixel ratio) so the surface is never stretched.
      def int cw = int(_web_canvas_width())
      def int ch = int(_web_canvas_height())
      if cw > 0 && ch > 0 && (cw != int(_active_win.get("w", 0)) || ch != int(_active_win.get("h", 0))) {
         _active_win["w"] = cw
         _active_win["h"] = ch
      }
   }
   def w, h = int(_active_win.get("w", 0)), int(_active_win.get("h", 0))
   if w <= 0 || h <= 0 { return false }
   if _cpu_buf != 0 && _cpu_w == w && _cpu_h == h { return true }
   def bytes = w * h * 4
   ;; Dragging a window edge changes the size every frame. Freeing and
   ;; reallocating the whole surface on each step churned the allocator and
   ;; handed back pages the next frame immediately touched again; grow the one
   ;; allocation instead and reuse it when the surface shrinks.
   if _cpu_buf == 0 || _cpu_cap < bytes {
      if _cpu_buf != 0 { free(_cpu_buf) }
      _cpu_buf = malloc(bytes)
      if !_cpu_buf {
         _cpu_w, _cpu_h, _cpu_cap = 0, 0, 0
         return false
      }
      _cpu_cap = bytes
   }
   _cpu_w, _cpu_h = w, h
   memset(_cpu_buf, 0, bytes)
   true
}

fn _cpu_release_surface() bool {
   if _cpu_buf != 0 { free(_cpu_buf) }
   _cpu_buf = 0
   _cpu_w, _cpu_h, _cpu_cap = 0, 0, 0
   true
}

fn _cpu_sync_scissor() any {
   if _backend != BACKEND_MOCK { return }
   _cpu_clip_x0, _cpu_clip_y0 = 0, 0
   _cpu_clip_x1, _cpu_clip_y1 = 2147483647, 2147483647
   if _scissor_stack.len > 0 {
      def clip = _scissor_stack.get(_scissor_stack.len - 1)
      _cpu_clip_x0 = int(clip.get(0, 0.0))
      _cpu_clip_y0 = int(clip.get(1, 0.0))
      _cpu_clip_x1 = _cpu_clip_x0 + max(0, int(clip.get(2, 0.0)))
      _cpu_clip_y1 = _cpu_clip_y0 + max(0, int(clip.get(3, 0.0)))
   }
}

fn _cpu_put(int x, int y, int c) bool {
   if x < 0 || y < 0 || x >= _cpu_w || y >= _cpu_h { return false }
   if x < _cpu_clip_x0 || y < _cpu_clip_y0 || x >= _cpu_clip_x1 || y >= _cpu_clip_y1 { return false }
   def off = ((y * _cpu_w) + x) * 4
   store32(_cpu_buf, c, off)
   true
}

def int BLEND_CUSTOM = 11
mut int _blend_custom_src = 1
mut int _blend_custom_dst = 3

fn blend_factors(int op) list {
   "Returns [source factor, destination factor] of a Porter-Duff operator for premultiplied colors, as codes 0 zero, 1 one, 2 source alpha, 3 one minus source alpha, 4 destination alpha, 5 one minus destination alpha, 6 destination color, 7 one minus destination color, 8 source color, 9 one minus source color. Operator 0 is source-over; operator 11 is the pair given to set_blend_factors."
   if op == BLEND_CUSTOM { return [_blend_custom_src, _blend_custom_dst] }
   if op == 1 { return [4, 0] }
   if op == 2 { return [5, 0] }
   if op == 3 { return [4, 3] }
   if op == 4 { return [5, 1] }
   if op == 5 { return [0, 2] }
   if op == 6 { return [0, 3] }
   if op == 7 { return [5, 2] }
   if op == 8 { return [1, 1] }
   if op == 9 { return [1, 0] }
   if op == 10 { return [5, 3] }
   [1, 3]
}

fn _blend_factor_value(int code, f64 sa, f64 da, f64 sc=0.0, f64 dc=0.0) f64 {
   ;; sc and dc are the source and destination values of the channel being
   ;; blended, for the color factors 6..9.
   if code == 6 { return dc }
   if code == 7 { return 1.0 - dc }
   if code == 8 { return sc }
   if code == 9 { return 1.0 - sc }
   if code == 1 { return 1.0 }
   if code == 2 { return sa }
   if code == 3 { return 1.0 - sa }
   if code == 4 { return da }
   if code == 5 { return 1.0 - da }
   0.0
}

fn blend_mode() int { "Returns the Porter-Duff operator in effect(0 = source-over)." _blend_op }

fn set_blend_mode(int op) bool {
   "Selects the Porter-Duff operator for later 2D vertex draws(core.os.render.viewer.graphics.geometry.vg's operator numbering; 0 restores straight-alpha source-over). Operators 1..10 expect premultiplied vertex colors. Returns false for an unknown operator."
   if op < 0 || op > 10 { return false }
   if op == _blend_op { return true }
   return _apply_blend_op(op)
}

fn set_blend_factors(int fsrc, int fdst) bool {
   "Blends later 2D vertex draws as source * fsrc + destination * fdst, with premultiplied vertex colors and the factor codes of blend_factors(0..9). The destination alpha is kept. Multiply is(6, 0), screen(1, 9), invert-against-white(7, 0). set_blend_mode(0) restores the UI blend. Returns false for an unknown code."
   if fsrc < 0 || fsrc > 9 || fdst < 0 || fdst > 9 { return false }
   if _blend_op == BLEND_CUSTOM && fsrc == _blend_custom_src && fdst == _blend_custom_dst { return true }
   _blend_custom_src = fsrc
   _blend_custom_dst = fdst
   _apply_blend_op(BLEND_CUSTOM)
}

fn _apply_blend_op(int op) bool {
   _blend_op = op
   def list f = blend_factors(op)
   def int fsrc = int(f.get(0, 1))
   def int fdst = int(f.get(1, 3))
   if _backend == BACKEND_VK { lib_vkr.set_blend_mode(op, fsrc, fdst) }
   elif _backend == BACKEND_GL { lib_glr.set_blend_mode(op, fsrc, fdst) }
   true
}

fn _cpu_blend_op_px(int off, f64 r, f64 g, f64 b, f64 a) bool {
   ;; Premultiplied source against the stored straight-alpha destination.
   def dst = load32(_cpu_buf, off)
   def f64 da = float((dst >> 24) & 255) / 255.0
   def f64 db = float((dst >> 16) & 255) / 255.0 * da
   def f64 dg = float((dst >> 8) & 255) / 255.0 * da
   def f64 dr = float(dst & 255) / 255.0 * da
   def list f = blend_factors(_blend_op)
   def int cs = int(f.get(0, 1))
   def int cd = int(f.get(1, 3))
   ;; set_blend_factors blends the color channels and keeps the destination alpha.
   mut f64 oa = da
   if _blend_op != BLEND_CUSTOM { oa = min(1.0, a * _blend_factor_value(cs, a, da, a, da) + da * _blend_factor_value(cd, a, da, a, da)) }
   mut f64 or = min(1.0, r * _blend_factor_value(cs, a, da, r, dr) + dr * _blend_factor_value(cd, a, da, r, dr))
   mut f64 og = min(1.0, g * _blend_factor_value(cs, a, da, g, dg) + dg * _blend_factor_value(cd, a, da, g, dg))
   mut f64 ob = min(1.0, b * _blend_factor_value(cs, a, da, b, db) + db * _blend_factor_value(cd, a, da, b, db))
   if oa > 0.000001 {
      or = min(1.0, or / oa)
      og = min(1.0, og / oa)
      ob = min(1.0, ob / oa)
   }
   store32(_cpu_buf, _cpu_pack_color(or, og, ob, oa), off)
   true
}

fn _cpu_blend(int x, int y, f64 r, f64 g, f64 b, f64 a) bool {
   if x < 0 || y < 0 || x >= _cpu_w || y >= _cpu_h { return false }
   if a <= 0.0 && _blend_op == 0 { return false }
   if x < _cpu_clip_x0 || y < _cpu_clip_y0 || x >= _cpu_clip_x1 || y >= _cpu_clip_y1 { return false }
   if _blend_op != 0 { return _cpu_blend_op_px(((y * _cpu_w) + x) * 4, r, g, b, a) }
   def off = ((y * _cpu_w) + x) * 4
   def dst = load32(_cpu_buf, off)
   def da = float((dst >> 24) & 255) / 255.0
   def db = float((dst >> 16) & 255) / 255.0
   def dg = float((dst >> 8) & 255) / 255.0
   def dr = float(dst & 255) / 255.0
   def oa = a + da * (1.0 - a)
   def f64 weight=da*(1.0-a)
   mut or, og = r*a+dr*weight, g*a+dg*weight
   mut ob = b*a+db*weight
   if oa > 0.000001 {
      or, og = or / oa, og / oa
      ob = ob / oa
   }
   store32(_cpu_buf, _cpu_pack_color(or, og, ob, oa), off)
   true
}

fn _mock_fast_editor_bench_enabled() bool {
   ui_profile.env_truthy_cached("NY_EDITOR_BENCH_SELFTEST") ||
   ui_profile.env_truthy_cached("NY_EDITOR_PROBE_BENCH") ||
   ui_profile.env_truthy_cached("NY_EDITOR_BENCH_PROBE")
}

fn _mock_fast_fill_enabled() bool {
   _backend == BACKEND_MOCK &&
   !ui_profile.env_truthy_cached("NYTRIX_AUTO_DUMP") &&
   !ui_profile.env_truthy_cached("NY_EDITOR_FRAME_HASH") &&
   !ui_profile.env_truthy_cached("NY_UI_FRAME_HASH_LOCK") &&
   !ui_profile.frame_hash_lock_enabled() &&
   !ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") &&
   (ui_profile.env_truthy_cached("NY_UI_MOCK_FILL_FAST") || _mock_fast_editor_bench_enabled())
}

fn _cpu_clear(int c) bool {
   if !_cpu_ensure_surface() { return false }
   if _mock_fast_fill_enabled() {
      _cpu_clear_color = c
      return true
   }
   _cpu_fill_rect_raw(0, 0, _cpu_w, _cpu_h, c)
}

@jit
fn _cpu_fill_rect_raw(int x0, int y0, int x1, int y1, int c) bool {
   if _is_web() { return _web_fill(_cpu_buf,_cpu_w,_cpu_h,x0,y0,x1,y1,c)!=0 }
   if !_cpu_buf || x1 <= x0 || y1 <= y0 { return true }
   def row_pixels = x1 - x0
   def row_bytes = row_pixels * 4
   def first_off = ((y0 * _cpu_w) + x0) * 4
   mut i = 0
   mut off = first_off
   while i < row_pixels {
      store32(_cpu_buf, c, off)
      off += 4
      i += 1
   }
   mut yy = y0 + 1
   while yy < y1 {
      memcpy(_cpu_buf + ((yy * _cpu_w + x0) * 4), _cpu_buf + first_off, row_bytes)
      yy += 1
   }
   true
}

@jit
fn _cpu_draw_rect_packed(f64 x, f64 y, f64 w, f64 h, int vk_packed) bool {
   if !_cpu_ensure_surface() || w <= 0.0 || h <= 0.0 { return false }
   if _mock_fast_fill_enabled() { return true }
   mut x0 = int(x)
   mut y0 = int(y)
   mut x1 = int(x + w)
   mut y1 = int(y + h)
   if float(x0) > x { x0 -= 1 }
   if float(y0) > y { y0 -= 1 }
   if float(x1) < x + w { x1 += 1 }
   if float(y1) < y + h { y1 += 1 }
   if x0 < 0 { x0 = 0 }
   if y0 < 0 { y0 = 0 }
   if x1 > _cpu_w { x1 = _cpu_w }
   if y1 > _cpu_h { y1 = _cpu_h }
   if x0 < _cpu_clip_x0 { x0 = _cpu_clip_x0 }
   if y0 < _cpu_clip_y0 { y0 = _cpu_clip_y0 }
   if x1 > _cpu_clip_x1 { x1 = _cpu_clip_x1 }
   if y1 > _cpu_clip_y1 { y1 = _cpu_clip_y1 }
   if x1 <= x0 || y1 <= y0 { return true }
   def c = _cpu_color_from_vk_packed(vk_packed)
   _cpu_fill_rect_raw(x0, y0, x1, y1, c)
}

fn _cpu_draw_triangle(f64 x0, f64 y0, f64 x1, f64 y1, f64 x2, f64 y2, int c) bool {
   if !_cpu_ensure_surface() { return false }
   mut min_x = int(min(x0, min(x1, x2)))
   mut max_x = int(max(x0, max(x1, x2)) + 1.0)
   mut min_y = int(min(y0, min(y1, y2)))
   mut max_y = int(max(y0, max(y1, y2)) + 1.0)
   if min_x < 0 { min_x = 0 }
   if min_y < 0 { min_y = 0 }
   if max_x > _cpu_w { max_x = _cpu_w }
   if max_y > _cpu_h { max_y = _cpu_h }
   def area = ((x1 - x0) * (y2 - y0)) - ((y1 - y0) * (x2 - x0))
   if abs(area) < 0.000001 { return false }
   def eps = 1e-6
   mut y = min_y
   while y < max_y {
      mut x = min_x
      while x < max_x {
         def px, py = float(x) + 0.5, float(y) + 0.5
         def w0 = ((x1 - x0) * (py - y0)) - ((y1 - y0) * (px - x0))
         def w1 = ((x2 - x1) * (py - y1)) - ((y2 - y1) * (px - x1))
         def w2 = ((x0 - x2) * (py - y2)) - ((y0 - y2) * (px - x2))
         if (w0 >= -eps && w1 >= -eps && w2 >= -eps) || (w0 <= eps && w1 <= eps && w2 <= eps) { _cpu_put(x, y, c) }
         x += 1
      }
      y += 1
   }
   true
}

fn _cpu_color_from_vk_packed(int c) int {
   def a, b = float((c >> 24) & 255) / 255.0, float((c >> 16) & 255) / 255.0
   def g, r = float((c >> 8) & 255) / 255.0, float(c & 255) / 255.0
   _cpu_pack_color(r, g, b, a)
}

fn _cpu_pack_color_from(any color, f64 r=1.0, f64 g=1.0, f64 b=1.0, f64 a=1.0) int {
   if is_int(color) { return _cpu_color_from_vk_packed(color) }
   _cpu_pack_color(_color_at(color, 0, r), _color_at(color, 1, g), _color_at(color, 2, b), _color_at(color, 3, a))
}

fn _cpu_project_vertex(f64 x, f64 y, f64 z, any mvp) any {
   if !mvp || !_cpu_ensure_surface() { return 0 }
   def cx, cy = horizontal_mul_mvp(x, y, z, 0, mvp), horizontal_mul_mvp(x, y, z, 1, mvp)
   def cz, cw = horizontal_mul_mvp(x, y, z, 2, mvp), horizontal_mul_mvp(x, y, z, 3, mvp)
   if abs(cw) < 0.000001 || cw <= 0.0 { return 0 }
   def inv_w = 1.0 / cw
   def nx = cx * inv_w
   def ny = cy * inv_w
   def nz = cz * inv_w
   def sx = (nx * 0.5 + 0.5) * float(_cpu_w)
   def sy = (1.0 - (ny * 0.5 + 0.5)) * float(_cpu_h)
   [sx, sy, nz]
}

fn _cpu_mul_active_mvp_into(any out) bool {
   def mvp = _mvp_matrix
   if !is_list(mvp) { return false }
   ;; Before the first set_model_matrix the model matrix is empty; the product
   ;; was then never written and callers projected through a stale matrix.
   if !_mat4_valid(_model_matrix) { _model_matrix = mat4_identity() }
   mat4_mul_into(mvp, _model_matrix, out)
   true
}

;; Allocation-free projection of one point through a 16-entry column-major
;; MVP held in scalars (see _cpu_line_world_xyz); returns false when clipped.
fn _cpu_line_world_xyz(f64 ax0, f64 ay0, f64 az0, f64 bx0, f64 by0, f64 bz0, int color, f64 thickness) bool {
   "Projects and rasterizes one world-space line with no per-call list allocation."
   if !_cpu_mul_active_mvp_into(_cull_mvp) || !_cpu_ensure_surface() { return false }
   def off = _mat4_data_off(_cull_mvp)
   if off < 0 { return false }
   def m = _cull_mvp
   def f64 m0, m1, m3 = float(m.get(off + 0, 0.0)), float(m.get(off + 1, 0.0)), float(m.get(off + 3, 0.0))
   def f64 m4, m5, m7 = float(m.get(off + 4, 0.0)), float(m.get(off + 5, 0.0)), float(m.get(off + 7, 0.0))
   def f64 m8, m9, m11 = float(m.get(off + 8, 0.0)), float(m.get(off + 9, 0.0)), float(m.get(off + 11, 0.0))
   def f64 m12, m13, m15 = float(m.get(off + 12, 0.0)), float(m.get(off + 13, 0.0)), float(m.get(off + 15, 1.0))
   def f64 aw = ax0 * m3 + ay0 * m7 + az0 * m11 + m15
   def f64 bw = bx0 * m3 + by0 * m7 + bz0 * m11 + m15
   if aw <= 0.000001 || bw <= 0.000001 { return false }
   def f64 fw, fh = float(_cpu_w), float(_cpu_h)
   def f64 ax = ((ax0 * m0 + ay0 * m4 + az0 * m8 + m12) / aw * 0.5 + 0.5) * fw
   def f64 ay = (1.0 - ((ax0 * m1 + ay0 * m5 + az0 * m9 + m13) / aw * 0.5 + 0.5)) * fh
   def f64 bx = ((bx0 * m0 + by0 * m4 + bz0 * m8 + m12) / bw * 0.5 + 0.5) * fw
   def f64 by = (1.0 - ((bx0 * m1 + by0 * m5 + bz0 * m9 + m13) / bw * 0.5 + 0.5)) * fh
   def f64 dx, dy = bx - ax, by - ay
   def f64 len = float(sqrt(dx * dx + dy * dy))
   if len <= 0.000001 { return false }
   def f64 px, py = -dy / len * (thickness * 0.5), dx / len * (thickness * 0.5)
   _cpu_draw_triangle(ax + px, ay + py, ax - px, ay - py, bx - px, by - py, color)
   _cpu_draw_triangle(ax + px, ay + py, bx - px, by - py, bx + px, by + py, color)
   true
}

fn _cpu_line_world(list start, list finish, int color, f64 thickness) bool {
   if !_cpu_mul_active_mvp_into(_cull_mvp) { return false }
   def a = _cpu_project_vertex(start.get(0,0.0), start.get(1,0.0), start.get(2,0.0), _cull_mvp)
   def b = _cpu_project_vertex(finish.get(0,0.0), finish.get(1,0.0), finish.get(2,0.0), _cull_mvp)
   if !a || !b { return false }
   def ax, ay = a.get(0, 0.0), a.get(1, 0.0)
   def bx, by = b.get(0, 0.0), b.get(1, 0.0)
   def dx, dy = bx - ax, by - ay
   def len = sqrt(dx*dx + dy*dy)
   if len <= 0.000001 { return false }
   def px, py = -dy / len * (thickness * 0.5), dx / len * (thickness * 0.5)
   _cpu_draw_triangle(ax + px, ay + py, ax - px, ay - py, bx - px, by - py, color)
   _cpu_draw_triangle(ax + px, ay + py, bx - px, by - py, bx + px, by + py, color)
   true
}

fn get_pixel(int x, int y) any {
   "Returns the pixel color at(x,y) as [r,g,b,a] floats, or 0 if out of bounds."
   if !_cpu_buf || x < 0 || y < 0 || x >= _cpu_w || y >= _cpu_h { return 0 }
   def off = ((y * _cpu_w) + x) * 4
   def c = load32(_cpu_buf, off)
   def a8 = (c >> 24) & 255
   def b8 = (c >> 16) & 255
   def g8 = (c >> 8) & 255
   def r8 = c & 255
   [float(r8) / 255.0, float(g8) / 255.0, float(b8) / 255.0, float(a8) / 255.0]
}

fn get_framebuffer_size() list {
   "Returns [width, height] of the active framebuffer."
   if _is_web() {
      def fw = int(_web_canvas_width())
      def fh = int(_web_canvas_height())
      if fw > 0 && fh > 0 { return [fw, fh] }
   }
   if _backend == BACKEND_VK {
      if _active_win {
         def fresh = lib_uiw.get_win(_active_win)
         if is_dict(fresh) && fresh.contains("handle") { _active_win = fresh }
         mut fb = lib_uiw.get_framebuffer_size(_active_win)
         mut w, h = int(fb.get(0, 0)), int(fb.get(1, 0))
         if w <= 0 || h <= 0 {
            fb = lib_uiw.size(_active_win)
            w, h = int(fb.get(0, 0)), int(fb.get(1, 0))
         }
         if w > 0 && h > 0 {
            if w != int(lib_vkr.get_swapchain_width()) || h != int(lib_vkr.get_swapchain_height()) {
               lib_vkr.notify_window_resize(w, h)
            }
            return [w, h]
         }
      }
      return lib_vkr.get_swapchain_size()
   }
   if _backend == BACKEND_GL { return [lib_glr.get_swapchain_width(), lib_glr.get_swapchain_height()] }
   [_cpu_w, _cpu_h]
}

fn framebuffer_size_f64(f64 fallback_w=960.0, f64 fallback_h=540.0) list<f64> {
   "Returns sanitized [width, height] of the active framebuffer as floats."
   def fb = get_framebuffer_size()
   mut w, h = float(fb.get(0, fallback_w)), float(fb.get(1, fallback_h))
   if w <= 0.0 { w = fallback_w }
   if h <= 0.0 { h = fallback_h }
   if w <= 0.0 { w = 1.0 }
   if h <= 0.0 { h = 1.0 }
   [w, h]
}

fn layout_fit(f64 base_w=960.0, f64 base_h=540.0, f64 min_scale=0.0, f64 max_scale=0.0) dict {
   "Syncs a Y-down 2D projection to the framebuffer and returns an aspect-fit layout."
   mut bw, bh = base_w, base_h
   if bw <= 0.0 { bw = 1.0 }
   if bh <= 0.0 { bh = 1.0 }
   def fb = framebuffer_size_f64(bw, bh)
   def w, h = float(fb[0]), float(fb[1])
   def sx, sy = w / bw, h / bh
   mut scale = sx
   if sy < scale { scale = sy }
   if min_scale > 0.0 && scale < min_scale { scale = min_scale }
   if max_scale > 0.0 && scale > max_scale { scale = max_scale }
   def content_w, content_h = bw * scale, bh * scale
   def view_w, view_h = w / scale, h / scale
   def view_x, view_y = (bw - view_w) * 0.5, (bh - view_h) * 0.5
   set_ortho_2d(view_x, view_x + view_w, view_y, view_y + view_h)
   return {
      "w": w,
      "h": h,
      "base_w": bw,
      "base_h": bh,
      "scale": scale,
      "sx": sx,
      "sy": sy,
      "x": (w - content_w) * 0.5,
      "y": (h - content_h) * 0.5,
      "content_w": content_w,
      "content_h": content_h,
      "view_x": view_x,
      "view_y": view_y,
      "view_w": view_w,
      "view_h": view_h
   }
}

fn begin_frame_layout(any color=BLACK, f64 base_w=960.0, f64 base_h=540.0, f64 min_scale=0.0, f64 max_scale=0.0) any {
   "Begins a cleared 2D frame and returns layout_fit(); returns 0 if the frame cannot begin."
   if !begin_frame_clear(color) { return 0 }
   layout_fit(base_w, base_h, min_scale, max_scale)
}

fn layout_x(any fit, f64 x) f64 {
   "Maps a design-space x coordinate to framebuffer pixels using a layout_fit result."
   if !is_dict(fit) { return x }
   float(fit.get("x", 0.0)) + x * float(fit.get("scale", 1.0))
}

fn layout_y(any fit, f64 y) f64 {
   "Maps a design-space y coordinate to framebuffer pixels using a layout_fit result."
   if !is_dict(fit) { return y }
   float(fit.get("y", 0.0)) + y * float(fit.get("scale", 1.0))
}

fn layout_size(any fit, f64 value) f64 {
   "Scales a design-space size to framebuffer pixels using a layout_fit result."
   if !is_dict(fit) { return value }
   value * float(fit.get("scale", 1.0))
}

fn layout_rect(any fit, f64 x, f64 y, f64 w, f64 h) list {
   "Maps a design-space rectangle to framebuffer pixels using a layout_fit result."
   [layout_x(fit, x), layout_y(fit, y), layout_size(fit, w), layout_size(fit, h)]
}

fn get_swapchain_image_count() int {
   "Returns the active Vulkan swapchain image count, 0 before Vulkan init, or 1 for non-Vulkan renderers."
   if _backend == BACKEND_VK { return lib_vkr.get_swapchain_image_count() }
   if _backend == BACKEND_GL { return lib_glr.get_swapchain_image_count() }
   1
}

fn _ensure_fonts() dict {
   if !is_dict(_fonts) { _fonts = dict(32) }
   if !is_dict(_font_dirty) { _font_dirty = dict(8) }
   if !is_dict(_font_gpu_ready) { _font_gpu_ready = dict(8) }
   if !is_dict(_font_gpu_backend) { _font_gpu_backend = dict(8) }
   _fonts
}

fn _font_register(dict font_obj) int {
   mut id = _next_font_id
   if id <= 0 { id = 1 }
   _next_font_id = id + 1
   _shape_runs_cache = 0
   _fonts = _ensure_fonts()
   _fonts[id] = font_obj
   id
}

fn _font_get(int font_id) any {
   if !is_int(font_id) || font_id <= 0 { return 0 }
   _ensure_fonts().get(font_id, 0)
}

fn _font_set(int font_id, dict font_obj) int {
   if !is_int(font_id) || font_id <= 0 { return 0 }
   _fonts = _ensure_fonts()
   _fonts[font_id] = font_obj
   0
}

fn _font_free_fast_glyphs(any font_obj) bool {
   if !is_dict(font_obj) { return false }
   def root = font_obj.get("fast_glyphs", 0)
   if !root { return false }
   mut page = 0
   while page < 4352 {
      def page_ptr = load64(root, page * 8)
      if page_ptr { free(page_ptr) }
      page += 1
   }
   free(root)
   true
}

fn _font_destroy_glyph_bitmaps(int font_id, any font_obj) bool {
   if !is_dict(font_obj) { return false }
   def glyphs = font_obj.get("glyphs", 0)
   if !is_dict(glyphs) { return false }
   def items = dict_items(glyphs)
   mut i = 0
   def items_n = items.len
   while i < items_n {
      def kv = items[i]
      def glyph = is_list(kv) && kv.len > 1 ? kv.get(1, 0) : 0
      if is_dict(glyph) && int(glyph.get("_font_id", font_id)) == font_id {
         def bm = glyph.get("bitmap", 0)
         if is_dict(bm) {
            def ptr bdata = __ffi_untag_ptr(bm.get("data", 0))
            if bdata {
               free(bdata)
               bm["data"] = 0
            }
         }
      }
      i += 1
   }
   true
}

fn _font_unload_info_cache(any cache_in) bool {
   if !is_dict(cache_in) { return false }
   def items = dict_items(cache_in)
   mut i = 0
   def items_n = items.len
   while i < items_n {
      def kv = items[i]
      def info = is_list(kv) && kv.len > 1 ? kv.get(1, 0) : 0
      if is_dict(info) { lib_ttf.unload(info) }
      i += 1
   }
   true
}

fn _font_release_all() bool {
   if is_dict(_fonts) {
      def items = dict_items(_fonts)
      mut i = 0
      def items_n = items.len
      while i < items_n {
         def kv = items[i]
         if is_list(kv) && kv.len > 0 { font_destroy(int(kv.get(0, 0))) }
         i += 1
      }
   }
   _font_unload_info_cache(_font_info_cache)
   _font_unload_info_cache(_fallback_info_cache)
   lib_ttf.shutdown()
   _fonts = dict(32)
   _font_cache_by_key = dict(32)
   _font_info_cache = dict(32)
   _fallback_info_cache = dict(32)
   _fallback_meta_cache = dict(32)
   _font_dirty = dict(8)
   _font_gpu_ready = dict(8)
   _font_gpu_backend = dict(8)
   _font_sync_fast_id = -1
   _font_sync_fast_backend = ""
   _builtin_font_cache = dict(8)
   _mt_cache = dict(256)
   _default_font_id = 0
   _default_font_fail_sizes = dict(8)
   true
}

fn _render_release_scratch_buffers() bool {
   if _shape_scratch {
      free(_shape_scratch)
      _shape_scratch = 0
      _shape_scratch_cap = 0
      _shape_scratch_used = 0
   }
   true
}

fn _font_line_height(any info, f64 scale, f64 size) f64 {
   def vm = lib_ttf.get_vmetrics(info)
   def raw_ascent = float(vm.get(0, 0))
   def raw_descent = float(vm.get(1, 0))
   def raw_height = float(vm.get(2, 0))
   def ascent = raw_ascent * scale
   def descent = raw_descent * scale
   def raw_gap = raw_height - (raw_ascent - raw_descent)
   def gap = max(0.0, raw_gap * scale)
   def size_f = float(size)
   ;; get_vmetrics returns ascent/descent/height.  Do not add height directly as
   ;; a line gap; that double-counts the line box and inflates editor/terminal
   ;; rows.  Derive the real gap from height - (ascent - descent).
   mut lh = (ascent - descent) + gap
   if lh < size_f * 0.95 { lh = size_f }
   def sane_max = size_f * 1.60
   if lh > sane_max { lh = sane_max }
   ;; Keep row math and glyph placement on an integer pixel line box.  Fractional
   ;; line heights make the editor drift a little every row and eventually break
   ;; line-number, highlight, and scrollbar alignment.
   floor(lh + 0.999)
}

fn _fallback_path_priority(any path) int {
   if !path || !is_str(path) { return 9 }
   def lp = lib_str.lower(path)
   if lib_str.find(lp, "coloremoji") >= 0
   || lib_str.find(lp, "emoji") >= 0
   || lib_str.find(lp, "seguiemj") >= 0
   || lib_str.find(lp, "apple color emoji") >= 0
   || lib_str.find(lp, "twemoji") >= 0{
      return 0
   }
   ;; Terminal UI symbols should not fall back through proportional/CJK faces
   ;; before patched mono symbol fonts.  Prefer Nerd/Powerline/Symbola first so
   ;; U+2500 boxes, U+2580 blocks and U+2800 braille keep mono metrics.
   if lib_str.find(lp, "nerd") >= 0 || lib_str.find(lp, "powerline") >= 0 || lib_str.find(lp, "symbol") >= 0 || lib_str.find(lp, "seguisym") >= 0 { return 1 }
   if lib_str.find(lp, "dejavu") >= 0 || lib_str.find(lp, "liberation") >= 0 || lib_str.find(lp, "arial unicode") >= 0 { return 2 }
   if lib_str.find(lp, "cjk") >= 0
   || lib_str.find(lp, "hiragino") >= 0
   || lib_str.find(lp, "meiryo") >= 0
   || lib_str.find(lp, "msgothic") >= 0
   || lib_str.find(lp, "yugoth") >= 0
   || lib_str.find(lp, "notosansjp") >= 0
   || lib_str.find(lp, "notosanskr") >= 0
   || lib_str.find(lp, "notosanssc") >= 0
   || lib_str.find(lp, "notosanstc") >= 0
   || lib_str.find(lp, "wenquanyi") >= 0{
      return 3
   }
   4
}

fn _fallback_merge_ranked(list base, list extra) list {
   mut out = []
   mut seen = dict(16)
   mut i = 0
   def base_n = base.len
   while i < base_n {
      def p = base[i]
      if is_str(p) && p.len > 0 && !seen.get(p, 0) {
         out = out.append(p)
         seen[p] = 1
      }
      i += 1
   }
   mut b0, b1 = [], []
   mut b2, b3 = [], []
   mut b4 = []
   i = 0
   def extra_n = extra.len
   while i < extra_n {
      def raw = extra[i]
      def p = is_str(raw) ? lib_path.resolve_repo_asset(raw) : raw
      if is_str(p) && p.len > 0 && !seen.get(p, 0) && file_exists(p) {
         seen[p] = 1
         def pri = _fallback_path_priority(p)
         match pri {
            0 -> { b0 = b0.append(p) }
            1 -> { b1 = b1.append(p) }
            2 -> { b2 = b2.append(p) }
            3 -> { b3 = b3.append(p) }
            _ -> { b4 = b4.append(p) }
         }
      }
      i += 1
   }
   def buckets = [b0, b1, b2, b3, b4]
   i = 0
   def buckets_n = buckets.len
   while i < buckets_n {
      def bucket = buckets[i]
      mut j = 0
      def bucket_n = bucket.len
      while j < bucket_n {
         out = out.append(bucket[j])
         j += 1
      }
      i += 1
   }
   out
}

fn _fallback_scan_thread() {
   def dirs = [
      "/usr/share/fonts",
      "/usr/local/share/fonts",
      "/usr/share/fonts/TTF",
      "/usr/share/fonts/OTF",
      "/usr/share/fonts/noto",
      "/usr/share/fonts/noto-cjk",
      "/usr/share/fonts/truetype",
      "/usr/share/fonts/opentype",
      "C:/Windows/Fonts",
      "/System/Library/Fonts",
      "/Library/Fonts",
      lib_path.join(home_dir(), ".fonts"),
      lib_path.join(home_dir(), ".local/share/fonts")
   ]
   _fallback_scan_out = []
   _fallback_scan_seen = dict(8)
   _fallback_scan_active = true
   mut di = 0
   def dirs_n = dirs.len
   while di < dirs_n {
      def d = dirs.get(di)
      if file_exists(d) { lib_fs.walk(d, fallback_scan_cb) }
      di += 1
   }
   _fallback_scan_active = false
   def merged = _fallback_merge_ranked(_fallback_paths, _fallback_scan_out)
   if merged.len > 0 {
      _fallback_paths = merged
      _fallback_cache_write(merged)
   }
}

fn _get_fallback_paths() list {
   if _fallback_paths_cached { return _fallback_paths }
   def full_scan = ui_profile.env_truthy_cached("NY_TERM_FULL_FONTS")
   mut out = [
      "/usr/share/fonts/noto/NotoColorEmoji.ttf",
      "/usr/share/fonts/noto/NotoEmoji-Regular.ttf",
      "/usr/share/fonts/noto/NotoSansCJK-Regular.ttc",
      "/usr/share/fonts/noto/NotoSansMonoCJK-Regular.ttc",
      "/usr/share/fonts/noto/NotoSansJP-Regular.otf",
      "/usr/share/fonts/noto/NotoSansKR-Regular.otf",
      "/usr/share/fonts/noto/NotoSansSC-Regular.otf",
      "/usr/share/fonts/noto/NotoSansTC-Regular.otf",
      "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
      "/usr/share/fonts/noto-cjk/NotoSerifCJK-Regular.ttc",
      "/usr/share/fonts/truetype/noto/NotoColorEmoji.ttf",
      "/usr/share/fonts/truetype/noto/NotoEmoji-Regular.ttf",
      "/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc",
      "/usr/share/fonts/truetype/noto/NotoSansMonoCJK-Regular.ttc",
      "/usr/share/fonts/opentype/noto/NotoColorEmoji.ttf",
      "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
      "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
      "/usr/share/fonts/TTF/DejaVuSans.ttf",
      "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
      "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
      "/usr/share/fonts/liberation/LiberationMono-Regular.ttf",
      "/usr/share/fonts/liberation2/LiberationMono-Regular.ttf",
      "/usr/share/fonts/TTF/JetBrainsMonoNerdFontMono-Regular.ttf",
      "/usr/share/fonts/TTF/JetBrainsMonoNLNerdFontMono-Regular.ttf",
      "/usr/share/fonts/TTF/SymbolsNerdFontMono-Regular.ttf",
      "/usr/share/fonts/TTF/SymbolsNerdFont-Regular.ttf",
      "/usr/share/fonts/OTF/SymbolsNerdFontMono-Regular.otf",
      "/usr/share/fonts/OTF/SymbolsNerdFont-Regular.otf",
      "/usr/share/fonts/TTF/MesloLGSNerdFontMono-Regular.ttf",
      "/usr/share/fonts/OTF/FiraMonoNerdFontMono-Regular.otf",
      "C:/Windows/Fonts/seguiemj.ttf",
      "C:/Windows/Fonts/seguisym.ttf",
      "C:/Windows/Fonts/meiryo.ttc",
      "C:/Windows/Fonts/msgothic.ttc",
      "C:/Windows/Fonts/YuGothM.ttc",
      "/System/Library/Fonts/Apple Color Emoji.ttc",
      "/System/Library/Fonts/Hiragino Sans GB.ttc",
      "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc",
      "/System/Library/Fonts/Supplemental/Arial Unicode.ttf"
   ]
   mut filtered = []
   mut i = 0
   def out_n = out.len
   while i < out_n {
      def p = out[i]
      if file_exists(p) { filtered = filtered.append(p) }
      i += 1
   }
   out = filtered
   out = _fallback_merge_ranked(out, _fallback_cache_load())
   _fallback_paths = out
   _fallback_paths_cached = true
   if full_scan && !_fallback_scan_started {
      _fallback_scan_started = true
      thread_spawn(_fallback_scan_thread)
   }
   _fallback_paths
}

fn _cached_ttf_info(str path, bool fallback) any {
   mut cache = _ensure_font_info_cache(fallback)
   def cached = cache.get(path, 0)
   if cached { return cached }
   if ui_profile.env_truthy_cached("NY_FONT_LOAD_TRACE") {
      ui_profile.eprint_text("[font:info] load fallback=" + to_str(fallback) + " path=" + path)
   }
   def info = lib_ttf.load_path(path, 0)
   if info {
      if fallback { _fallback_info_cache[path] = info }
      else { _font_info_cache[path] = info }
   }
   info
}

fn _fallback_info(str path) any { _cached_ttf_info(path, true) }

fn _font_info(str path) any { _cached_ttf_info(path, false) }

fn _fallback_meta(str path) dict {
   def cached = _ensure_fallback_meta_cache().get(path, 0)
   if cached { return cached }
   def lp = lib_str.lower(path)
   def has_emoji = (lib_str.find(lp, "coloremoji") >= 0)
   || (lib_str.find(lp, "emoji") >= 0)
   || (lib_str.find(lp, "seguiemj") >= 0)
   || (lib_str.find(lp, "apple color emoji") >= 0)
   || (lib_str.find(lp, "twemoji") >= 0)
   def has_cjk = (lib_str.find(lp, "cjk") >= 0)
   || (lib_str.find(lp, "hiragino") >= 0)
   || (lib_str.find(lp, "meiryo") >= 0)
   || (lib_str.find(lp, "msgothic") >= 0)
   || (lib_str.find(lp, "yugoth") >= 0)
   || (lib_str.find(lp, "notosansjp") >= 0)
   || (lib_str.find(lp, "notosanskr") >= 0)
   || (lib_str.find(lp, "notosanssc") >= 0)
   || (lib_str.find(lp, "notosanstc") >= 0)
   || (lib_str.find(lp, "wenquanyi") >= 0)
   def has_nerd = (lib_str.find(lp, "nerd") >= 0) || (lib_str.find(lp, "powerline") >= 0)
   def has_dv = (lib_str.find(lp, "dejavu") >= 0)
   || (lib_str.find(lp, "liberation") >= 0)
   || (lib_str.find(lp, "arial unicode") >= 0)
   || (lib_str.find(lp, "seguisym") >= 0)
   || (lib_str.find(lp, "symbola") >= 0)
   mut atlsz = _font_primary_atlas_size()
   if has_emoji || has_cjk { atlsz = _font_fallback_atlas_size() }
   elif has_nerd || has_dv { atlsz = max(1024, _font_primary_atlas_size()) }
   mut m = {"emoji": has_emoji, "emoji2": has_emoji, "cjk": has_cjk, "nerd": has_nerd, "dv": has_dv, "atlas": atlsz}
   _fallback_meta_cache = cache.cache_put_reset(_ensure_fallback_meta_cache(), path, m, 2048, 32)
   m
}

fn _font_build_fallback_chain(int font_id) bool {
   mut mf = _font_get(font_id)
   if !is_dict(mf) { return false }
   if mf.get("fallback_built", false) { return true }
   def fallback_paths = mf.get("fallback_paths", [])
   if !fallback_paths || !is_list(fallback_paths) || fallback_paths.len == 0 {
      mf["fallback_built"] = true
      _font_set(font_id, mf)
      return true
   }
   mut ei = 0
   def fallback_paths_n = fallback_paths.len
   while ei < fallback_paths_n {
      def ep = fallback_paths.get(ei)
      def meta = _fallback_meta(ep)
      if !mf.get("allow_color_fallback", true) &&
      meta.get("emoji", false){
         ei += 1
         continue
      }
      def einfo_raw = _fallback_info(ep)
      def efilter = _font_resolve_filter(mf.get("filter", FONT_FILTER_DEFAULT), einfo_raw, ep)
      def einfo = einfo_raw
      if einfo {
         def esize = float(mf.get("size", 16))
         mut escale = lib_ttf.scale_for_pixel_height(einfo, esize)
         def evm = lib_ttf.get_vmetrics(einfo)
         mut eascent = evm.get(0, 0) * escale
         mut edescent = evm.get(1, 0) * escale
         mut eline_h = _font_line_height(einfo, escale, mf.get("size", 16))
         if einfo.get("is_color", false) || !einfo.get("is_scalable", true) {
            escale = esize
            eascent = esize * 0.8
            edescent = 0.0 - esize * 0.2
            eline_h = esize
         }
         def ep_has_emoji = meta.get("emoji", false)
         def ep_has_emoji2 = meta.get("emoji2", false)
         def ea = lib_atlas.atlas_create(meta.get("atlas", 1024), meta.get("atlas", 1024), efilter, true)
         mut efont = {
            "_kind": "ttf", "path": ep, "size": mf.get("size", 16),
            "info": einfo, "scale": escale, "ascent": eascent, "descent": edescent,
            "line_height": eline_h, "glyphs": dict(256), "filter": efilter,
            "atlas": ea, "atlas_chain": [ea], "atlas_size": meta.get("atlas", 1024)
         }
         def eid = _font_register(efont)
         mf = _font_get(font_id)
         if !is_dict(mf) { return false }
         mut chain = mf.get("fallback_chain", [])
         chain = chain.append(eid)
         mf["fallback_chain"] = chain
         if !mf.get("emoji_font_id", 0) && (ep_has_emoji || ep_has_emoji2) { mf["emoji_font_id"] = eid }
         _font_set(font_id, mf)
      }
      ei += 1
   }
   mf = _font_get(font_id)
   if !is_dict(mf) { return false }
   mf["fallback_built"] = true
   _font_set(font_id, mf)
   true
}

fn _font_load_impl(str path, int size, int filter=FONT_FILTER_DEFAULT, any glyphs=nil, bool lcd=false) int {
   if !is_str(path) || path.len == 0 { return 0 }
   if size < 4 { size = 4 }
   if !is_dict(_font_cache_by_key) { _font_cache_by_key = dict(32) }
   def cache_key = path + ":" + to_str(size) + ":" + to_str(filter) + (lcd ? ":lcd" : "")
   def cached_id = _font_cache_by_key.get(cache_key, 0)
   if cached_id && _font_get(cached_id) { return cached_id }
   mut f_info = _font_info(path)
   mut any f_data = 0
   if !f_info {
      def rd = file_read(path)
      if is_err(rd) { return 0 }
      f_data = unwrap(rd)
      f_info = lib_ttf.load(f_data, 0)
   }
   if !f_info { return 0 }
   def resolved_filter = _font_resolve_filter(filter, f_info, path)
   mut scale = lib_ttf.scale_for_pixel_height(f_info, float(size))
   def vm = lib_ttf.get_vmetrics(f_info)
   mut ascent = vm.get(0, 0) * scale
   mut descent = vm.get(1, 0) * scale
   mut line_h = _font_line_height(f_info, scale, size)
   if f_info.get("is_color", false) || !f_info.get("is_scalable", true) {
      scale = float(size)
      ascent = float(size) * 0.8
      descent = 0.0 - float(size) * 0.2
      line_h = float(size)
   }
   def atlas_sz = _font_primary_atlas_size()
   def a = lib_atlas.atlas_create(atlas_sz, atlas_sz, resolved_filter, true)
   mut font_obj = {
      "_kind": "ttf", "path": path, "size": size, "data": f_data, "info": f_info,
      "scale": scale, "ascent": ascent, "descent": descent, "line_height": line_h,
      "glyphs": dict(256), "filter": resolved_filter, "lcd": lcd,
      "atlas": a, "atlas_chain": [a], "atlas_size": atlas_sz
   }
   def id = _font_register(font_obj)
   if ui_profile.env_truthy_cached("NY_FONT_LOAD_TRACE") { ui_profile.print_text("[font:load] id=" + to_str(id) + " next=" + to_str(_next_font_id) + " path=" + path + " size=" + to_str(size) + " scale=" + to_str(scale) + " filter=" + to_str(resolved_filter)) }
   def fb_mode = _font_fallback_mode()
   def fb_full = fb_mode == 1
   def fb_none = fb_mode == 2
   if !fb_none {
      def fallback_paths = _get_fallback_paths()
      font_obj["fallback_paths"] = fallback_paths
      font_obj["fallback_built"] = false
      _font_set(id, font_obj)
      if fb_full { _font_build_fallback_chain(id) }
   } else {
      font_obj["fallback_paths"] = []
      font_obj["fallback_built"] = true
      font_obj["fallback_chain"] = []
      _font_set(id, font_obj)
   }
   _font_prime_fast_data(id, glyphs)
   if !is_dict(_font_cache_by_key) { _font_cache_by_key = dict(32) }
   _font_cache_by_key[cache_key] = id
   id
}

@inline
fn _font_prime_range(int font_id, int cp_start, int cp_end) bool {
   mut cp = cp_start
   while cp <= cp_end {
      _font_resolve_glyph(font_id, cp)
      _font_sync_fast_glyph(font_id, cp)
      cp += 1
   }
   true
}

fn _font_prime_fast_data(int font_id, any glyphs=nil) any {
   lib_vk_font.invalidate_text_run_cache()
   "Allocates fast_glyphs table and eagerly primes ASCII + common terminal codepoints.
   All glyph pixels accumulate in atlas CPU buffers during resolve, then ONE
   atlas_flush() per atlas uploads everything in a single GPU call."
   mut f = _font_get(font_id)
   if !is_dict(f) { return 0 }
   def bytes = 4352 * 8
   def ptr = malloc(bytes)
   if !ptr { return 0 }
   memset(ptr, 0, bytes)
   f["fast_glyphs"] = ptr
   _font_set(font_id, f)
   _font_priming = true
   def mode = _font_prime_mode()
   def prime_full = mode == 1
   def prime_none = mode == 2
   if prime_none {
      _font_priming = false
      return ptr
   }
   if is_str(glyphs) {
      _font_prime_string(font_id, glyphs)
      _font_priming = false
      _font_flush_atlases(font_id)
      return ptr
   }
   _font_prime_range(font_id, 32, 126)
   mut primed = _font_get(font_id)
   primed["ascii_preprimed"] = true
   _font_set(font_id, primed)
   if prime_full || _font_prime_extended_default() {
      _font_prime_range(font_id, 128, 255)
   }
   def prime_terminal = (mode != 0) && is_str(mode) && (mode == "terminal" || mode == "std" || mode == "2")
   if prime_terminal || prime_full {
      _font_prime_range(font_id, 0x2500, 0x259F)
      _font_prime_range(font_id, 0x2000, 0x206F)
      _font_prime_range(font_id, 0x2700, 0x27BF)
   }
   if prime_full {
      _font_prime_range(font_id, 0x2600, 0x27BF)
      _font_prime_range(font_id, 0x2800, 0x28FF)
      _font_prime_range(font_id, 0x2190, 0x22FF)
      _font_prime_range(font_id, 0xE000, 0xF8FF)
      _font_prime_range(font_id, 0xEE00, 0xEEFF)
   }
   _font_priming = false
   _font_flush_atlases(font_id)
   ptr
}

fn _font_flush_atlases(int font_id) bool {
   "Flushes all dirty atlas CPU buffers for a font and its fallback chain to the GPU.
   Called once after priming — replaces thousands of per-glyph GPU uploads with one per lib_atlas."
   mut f = _font_get(font_id)
   if !f { return false }
   _font_flush_atlas_chain(f)
   _font_apply_fallback_chain(f, false)
   true
}

fn _font_apply_atlas_op(any a, bool ensure_gpu=false, bool destroy=false) bool {
   if !is_dict(a) { return false }
   if destroy { lib_atlas.atlas_destroy(a) return false }
   if !ensure_gpu { lib_atlas.atlas_flush(a) return false }
   def old_id = int(lib_atlas.atlas_texture_id(a))
   def old_backend = to_str(a.get("backend", ""))
   def new_id = int(lib_atlas.atlas_ensure_texture(a))
   if new_id >= 0 { lib_atlas.atlas_flush(a) }
   (old_id < 0 && new_id >= 0) || (old_backend != lib_atlas.atlas_get_backend())
}

fn _font_apply_atlas_chain(any font_obj, bool ensure_gpu=false, bool destroy=false) bool {
   if !is_dict(font_obj) { return false }
   mut changed = false
   def chain = font_obj.get("atlas_chain", 0)
   if is_list(chain) && chain.len > 0 {
      mut i = 0
      def chain_n = chain.len
      while i < chain_n {
         if _font_apply_atlas_op(chain[i], ensure_gpu, destroy) { changed = true }
         i += 1
      }
   } else {
      if _font_apply_atlas_op(font_obj.get("atlas", 0), ensure_gpu, destroy) { changed = true }
   }
   changed
}

fn _font_flush_atlas_chain(any font_obj) bool { _font_apply_atlas_chain(font_obj, false, false) }

fn _font_apply_fallback_chain(any font_obj, bool ensure_gpu=false) bool {
   def fchain_ids = font_obj.get("fallback_chain", [])
   mut changed = false
   mut i = 0
   def fchain_n = fchain_ids.len
   while i < fchain_n {
      def fid = fchain_ids[i]
      if fid {
         def fb = _font_get(fid)
         if fb {
            if ensure_gpu { if _font_ensure_atlas_chain_gpu(fb) { changed = true } } else { _font_flush_atlas_chain(fb) }
         }
      }
      i += 1
   }
   changed
}

fn _font_ensure_atlas_chain_gpu(any font_obj) bool { _font_apply_atlas_chain(font_obj, true, false) }

fn _font_atlas_chain_ready(any font_obj) bool {
   if !is_dict(font_obj) { return false }
   def chain = font_obj.get("atlas_chain", 0)
   if is_list(chain) && chain.len > 0 {
      mut i = 0
      def chain_n = chain.len
      while i < chain_n {
         def a = chain[i]
         if !is_dict(a) || int(lib_atlas.atlas_texture_id(a)) < 0 { return false }
         i += 1
      }
      return true
   }
   def a0 = font_obj.get("atlas", 0)
   is_dict(a0) && int(lib_atlas.atlas_texture_id(a0)) >= 0
}

fn _font_atlas_chain_backend_changed(any font_obj) bool {
   if !is_dict(font_obj) { return false }
   def want = lib_atlas.atlas_get_backend()
   def chain = font_obj.get("atlas_chain", 0)
   if is_list(chain) && chain.len > 0 {
      mut i = 0
      while i < chain.len {
         def a = chain[i]
         if is_dict(a) && to_str(a.get("backend", "")) != want { return true }
         i += 1
      }
      return false
   }
   def a0 = font_obj.get("atlas", 0)
   is_dict(a0) && to_str(a0.get("backend", "")) != want
}

fn _font_any_backend_changed(any font_obj) bool {
   if _font_atlas_chain_backend_changed(font_obj) { return true }
   def fchain_ids = font_obj.get("fallback_chain", [])
   mut i = 0
   while i < fchain_ids.len {
      def fid = fchain_ids[i]
      if fid {
         def fb = _font_get(fid)
         if fb && _font_atlas_chain_backend_changed(fb) { return true }
      }
      i += 1
   }
   false
}

fn _font_resync_cached_glyphs(int font_id) bool {
   mut f = _font_get(font_id)
   if !f { return false }
   def kind = to_str(f.get("_kind", ""))
   if kind == "builtin" {
      def a = f.get("atlas", 0)
      if is_dict(a) {
         def tex_id = int(lib_atlas.atlas_texture_id(a))
         def root = f.get("fast_glyphs", 0)
         if root && tex_id >= 0 {
            def page0 = load64(root, 0)
            if page0 {
               mut cp = 32
               while cp <= 126 {
                  def off = ptr_add(page0, (cp & 255) * 48)
                  store32(off, tex_id, 36)
                  cp += 1
               }
            }
         }
      }
      return true
   }
   def glyphs = f.get("glyphs", 0)
   if !glyphs || !is_dict(glyphs) { return false }
   def items = dict_items(glyphs)
   mut i = 0
   def items_n = items.len
   while i < items_n {
      def kv = items[i]
      if is_list(kv) && kv.len >= 1 { _font_sync_fast_glyph(font_id, int(kv.get(0, 0))) }
      i += 1
   }
   true
}

fn _font_ensure_gpu_atlases(int font_id) bool {
   def cached_ready = _font_gpu_ready.get(font_id, false)
   def want_backend = lib_atlas.atlas_get_backend()
   if cached_ready && (_font_dirty.len == 0 || !_font_dirty.get(font_id, false)) && _font_gpu_backend.get(font_id, "") == want_backend { return false }
   def f = _font_get(font_id)
   if !f { return false }
   mut backend_changed = _font_any_backend_changed(f)
   mut changed = _font_ensure_atlas_chain_gpu(f)
   if _font_apply_fallback_chain(f, true) { changed = true }
   def ready_now = _font_atlas_chain_ready(f)
   if changed || backend_changed || (!cached_ready && ready_now) {
      _font_resync_cached_glyphs(font_id)
      lib_vk_font.invalidate_text_run_cache()
   }
   if ready_now {
      _font_gpu_ready[font_id] = true
      _font_gpu_backend[font_id] = want_backend
   } else {
      _font_gpu_ready = _font_gpu_ready.delete(font_id)
      _font_gpu_backend = _font_gpu_backend.delete(font_id)
      _font_sync_fast_id = -1
   }
   changed || backend_changed
}

fn _fit_color_glyph_metrics(dict font_obj, f64 advance, f64 xoff, f64 yoff, f64 bw, f64 bh) list {
   def target_h0 = min(float(font_obj.get("size", 16.0)) * 0.78, float(font_obj.get("line_height", 16.0)) * 0.74)
   if bh <= 0.0 || target_h0 <= 0.0 { return [advance, xoff, yoff, bw, bh] }
   def line_h = float(font_obj.get("line_height", target_h0))
   def ascent = float(font_obj.get("ascent", target_h0 * 0.8))
   mut sf = target_h0 / bh
   mut out_w = bw * sf
   mut out_h = bh * sf
   mut out_adv = advance * sf
   mut out_xoff = xoff * sf
   mut out_yoff = yoff * sf
   def max_w = target_h0 * 1.05
   if out_w > max_w && out_w > 0.0 {
      def clamp_sf = max_w / out_w
      out_w, out_h = out_w * clamp_sf, out_h * clamp_sf
      out_adv = out_adv * clamp_sf
      out_xoff = out_xoff * clamp_sf
   }
   def top_pad = max(0.0, (line_h - out_h) * 0.5)
   out_yoff = ascent - top_pad
   [out_adv, out_xoff, out_yoff, out_w, out_h]
}

@inline
fn _glyph_center_yoff(dict font_obj, f64 bh) f64 {
   def line_h = max(1.0, float(font_obj.get("line_height", font_obj.get("size", 16.0))))
   def ascent = max(1.0, float(font_obj.get("ascent", line_h * 0.8)))
   def top_pad = max(0.0, (line_h - max(0.0, bh)) * 0.5)
   ascent - top_pad
}

fn _glyph_center_align_needed(int cp, int is_color) bool {
   if is_color { return true }
   cp == 0x2022 || cp == 0x2026
}

fn _font_bitmap_is_color_like(any font_obj, any bm) bool {
   if !bm { return false }
   mut color_like = bm.get("is_color", 0) ? true : false
   if !font_obj { return color_like }
   def info = font_obj.get("info", 0)
   color_like = color_like || (info && info.get("is_color", false))
   if color_like { return color_like }
   def path = font_obj.get("path", "")
   if !is_str(path) { return false }
   ;; Glyph sync asks this for every glyph; the answer depends only on the
   ;; font's path, so remember it on the font object.
   if font_obj.get("_color_path", 0) == path { return bool(font_obj.get("_color_path_like", false)) }
   def lp = lib_str.lower(path)
   def bool like = (lib_str.find(lp, "coloremoji") >= 0) || (lib_str.find(lp, "emoji") >= 0) || (lib_str.find(lp, "seguiemj") >= 0) || (lib_str.find(lp, "apple color emoji") >= 0) || (lib_str.find(lp, "twemoji") >= 0)
   if is_dict(font_obj) {
      font_obj["_color_path"] = path
      font_obj["_color_path_like"] = like
   }
   like
}

fn _font_raster_oversample(dict font_obj) f64 {
   ;; Editor text must be enlarged by loading/rasterizing the face at the
   ;; desired pixel size, not by drawing a downscaled oversized bitmap.  The old
   ;; 2x atlas path made glyph edges soft and could make stems look stretched on
   ;; non-integer DPI/framebuffer paths.  Keep one source pixel equal to one
   ;; screen pixel; DPI/font size changes create a new cached font+atlas.
   1.0
}

fn _font_bitmap_atlas_ref(any owner_font, any bm) any {
   mut atlas_ref = bm.get("atlas", 0)
   if is_dict(atlas_ref) { return atlas_ref }
   def page_idx = int(bm.get("atlas_page", 0))
   def owner_chain = owner_font.get("atlas_chain", 0)
   if is_list(owner_chain) && page_idx >= 0 && page_idx < owner_chain.len {
      def page_ref = owner_chain.get(page_idx, 0)
      if is_dict(page_ref) { return page_ref }
   }
   def primary_atlas = owner_font.get("atlas", 0)
   is_dict(primary_atlas) ? primary_atlas : atlas_ref
}

fn _font_sync_bitmap_tex_id(any atlas_ref, any bm, any glyph, int font_id, int cp, any font_obj) int {
   mut tex_id = int(bm.get("tex_id", -1))
   def cur_backend = to_str(is_dict(atlas_ref) ? atlas_ref.get("backend", "") : "")
   def backend_ok = cur_backend == lib_atlas.atlas_get_backend()
   if !is_dict(atlas_ref) || (tex_id >= 0 && backend_ok) { return tex_id }
   def live_tex = lib_atlas.atlas_ensure_texture(atlas_ref)
   if live_tex < 0 { return tex_id }
   lib_atlas.atlas_flush(atlas_ref)
   tex_id = live_tex
   bm["tex_id"] = live_tex
   glyph["bitmap"] = bm
   mut dict glyphs = font_obj.get("glyphs", dict(256))
   glyphs[cp] = glyph
   font_obj["glyphs"] = glyphs
   _font_set(font_id, font_obj)
   tex_id
}

fn _font_bitmap_uv(any atlas_ref, any bm, int cp) any {
   mut uv = bm.get("uv", [0.0, 0.0, 0.0, 0.0])
   if !is_dict(atlas_ref) { return uv }
   def u0, v0 = is_list(uv) ? _list_num_safe(uv, 0, 0.0) : 0.0, is_list(uv) ? _list_num_safe(uv, 1, 0.0) : 0.0
   def u1, v1 = is_list(uv) ? _list_num_safe(uv, 2, 0.0) : 0.0, is_list(uv) ? _list_num_safe(uv, 3, 0.0) : 0.0
   if is_list(uv) && uv.len >= 4 && u1 > u0 && v1 > v0 {
      return uv
   }
   def atlas_uv = lib_atlas.atlas_get(atlas_ref, cp)
   if is_list(atlas_uv) && atlas_uv.len >= 4 {
      return atlas_uv
   }
   uv
}

fn _font_store_fast_bitmap_metrics(any off, any font_obj, any owner_font, any glyph, any bm, any uv, int tex_id, int is_color, int cp) bool {
   mut xoff, yoff = float(bm.get("draw_xoff", bm.get("xoff", 0))), float(bm.get("draw_yoff", bm.get("yoff", 0)))
   mut bw, bh = float(bm.get("draw_width", bm.get("width", 0))), float(bm.get("draw_height", bm.get("height", 0)))
   def raster_os = (is_color == 0) ? _font_raster_oversample(owner_font) : 1.0
   if raster_os > 1.0 && !bm.contains("draw_width") {
      xoff, yoff = xoff / raster_os, yoff / raster_os
      bw, bh = bw / raster_os, bh / raster_os
   }
   mut eff_adv = float(glyph.get("advance", 0.0))
   mut eff_xoff, eff_yoff = xoff, yoff
   mut eff_bw, eff_bh = bw, bh
   if is_color && bh > 0.0 {
      def fit = _fit_color_glyph_metrics(font_obj, eff_adv, eff_xoff, eff_yoff, eff_bw, eff_bh)
      eff_adv = _list_num_safe(fit, 0, eff_adv)
      eff_xoff = _list_num_safe(fit, 1, eff_xoff)
      eff_yoff = _list_num_safe(fit, 2, eff_yoff)
      eff_bw = _list_num_safe(fit, 3, eff_bw)
      eff_bh = _list_num_safe(fit, 4, eff_bh)
   } elif _glyph_center_align_needed(cp, is_color) && eff_bh > 0.0 {
      eff_yoff = _glyph_center_yoff(font_obj, eff_bh)
   }
   store32_f32(off, eff_adv, 0)
   store32_f32(off, eff_xoff, 4)
   store32_f32(off, eff_yoff, 8)
   store32_f32(off, eff_bw,  12)
   store32_f32(off, eff_bh,  16)
   store32_f32(off, _list_num_safe(uv, 0, 0.0), 20)
   store32_f32(off, _list_num_safe(uv, 1, 0.0), 24)
   store32_f32(off, _list_num_safe(uv, 2, 0.0), 28)
   store32_f32(off, _list_num_safe(uv, 3, 0.0), 32)
   store32(off, tex_id, 36)
   store32(off, 1, 40)
   store32(off, is_color ? 1 : 0, 44)
   true
}

@inline
@jit
fn _font_unicode_scalar_valid(int cp) bool {
   cp >= 0 && cp <= 0x10ffff && !(cp >= 0xd800 && cp <= 0xdfff)
}

fn _font_sync_fast_glyph(int font_id, int cp) bool {
   if !_font_unicode_scalar_valid(cp) { return false }
   mut f = _font_get(font_id)
   if !f { return false }
   def root_ptr = f.get("fast_glyphs", 0)
   if !root_ptr { return false }
   def page_idx = cp >> 8
   if page_idx >= 4352 { return false }
   mut page_ptr = load64(root_ptr, page_idx * 8)
   if !page_ptr {
      page_ptr = malloc(256 * 48)
      if !page_ptr { return false }
      memset(page_ptr, 0, 256 * 48)
      store64_h(root_ptr, page_ptr, page_idx * 8)
   }
   mut glyph = _font_resolve_glyph(font_id, cp)
   if !glyph || _dict_bool(glyph, "_provisional", false) { return false }
   def off = ptr_add(page_ptr, (cp & 255) * 48)
   def owner_id = int(glyph.get("_font_id", font_id))
   mut owner_font = _font_get(owner_id)
   if !owner_font { owner_font = f }
   def advance = glyph.get("advance", 0.0)
   mut bm = glyph.get("bitmap", 0)
   if bm {
      def atlas_ref = _font_bitmap_atlas_ref(owner_font, bm)
      def resolved_tex_id = _font_sync_bitmap_tex_id(atlas_ref, bm, glyph, font_id, cp, f)
      def is_color = _font_bitmap_is_color_like(owner_font, bm) ? 1 : 0
      def uv = _font_bitmap_uv(atlas_ref, bm, cp)
      _font_store_fast_bitmap_metrics(off, f, owner_font, glyph, bm, uv, resolved_tex_id, is_color, cp)
   } else {
      store32_f32(off, float(advance), 0)
      store32(off, 1, 40)
      store32(off, 0, 44)
   }
   lib_vk_font.invalidate_text_run_cache()
   true
}

fn _default_font_candidates() list {
   #windows {
      return [
         "C:/Windows/Fonts/segoeui.ttf", "C:/Windows/Fonts/seguiemj.ttf", "C:/Windows/Fonts/seguisym.ttf",
         "C:/Windows/Fonts/meiryo.ttc", "C:/Windows/Fonts/msgothic.ttc", "C:/Windows/Fonts/YuGothM.ttc",
         "C:/Windows/Fonts/arial.ttf", "C:/Windows/Fonts/calibri.ttf"
      ]
   }
   #elif macos {
      return [
         "/System/Library/Fonts/Supplemental/Arial.ttf", "/System/Library/Fonts/Apple Color Emoji.ttc",
         "/System/Library/Fonts/Hiragino Sans GB.ttc", "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc",
         "/System/Library/Fonts/Supplemental/Arial Unicode.ttf", "/System/Library/Fonts/Supplemental/Helvetica.ttf"
      ]
   }
   #endif
   return [
      "etc/assets/fonts/jetbrains.ttf", "etc/assets/fonts/monocraft.ttf",
      "/usr/share/fonts/noto/NotoSansMonoCJK-Regular.ttc", "/usr/share/fonts/noto/NotoSansCJK-Regular.ttc",
      "/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc", "/usr/share/fonts/truetype/noto/NotoSansMonoCJK-Regular.ttc",
      "/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc", "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
      "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf",
      "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf", "/usr/share/fonts/liberation/LiberationMono-Regular.ttf",
      "/usr/share/fonts/liberation2/LiberationMono-Regular.ttf", "/usr/share/fonts/TTF/JetBrainsMonoNerdFontMono-Regular.ttf",
      "/usr/share/fonts/TTF/JetBrainsMonoNLNerdFontMono-Regular.ttf", "/usr/share/fonts/TTF/MesloLGSNerdFontMono-Regular.ttf"
   ]
}

fn _ensure_default_font(int size=16) int {
   if size < 4 { size = 4 }
   if _default_font_id {
      def f = _font_get(_default_font_id)
      if f && f.get("size", 0) == size { return _default_font_id }
   }
   if _default_font_fail_sizes.get(size, false) { return 0 }
   def paths = _default_font_candidates()
   mut i = 0
   def paths_n = paths.len
   while i < paths_n {
      def id = _font_load_impl(paths[i], size)
      if id {
         _default_font_fail_sizes = _default_font_fail_sizes.delete(size)
         _default_font_id = id
         return id
      }
      i += 1
   }
   def builtin_id = _font_builtin_create(size)
   if builtin_id {
      _default_font_fail_sizes = _default_font_fail_sizes.delete(size)
      _default_font_id = builtin_id
      return builtin_id
   }
   _default_font_fail_sizes[size] = true
   0
}

fn _font_try_resolve_fallback_chain(
   int font_id,
   int cp,
   dict font_obj,
   dict glyphs,
   list fallbacks,
   int emoji_fid
) any {
   "Resolves glyph from fallback chain/emoji fallback and caches primary hit.
   Returns [glyph_or_zero, font_obj, glyphs]."
   mut fi = 0
   def flen = fallbacks.len
   while fi < flen {
      def fid = fallbacks[fi]
      if fid {
         def glyph = _font_resolve_glyph(fid, cp, false)
         if glyph && _dict_int(glyph, "gi", 0) != 0 {
            mut result = glyph
            result["_font_id"] = fid
            glyphs[cp] = result
            font_obj["glyphs"] = glyphs
            _font_set(font_id, font_obj)
            _font_dirty[font_id] = true
            _font_sync_fast_id = -1
            return [result, font_obj, glyphs]
         }
      }
      fi += 1
   }
   if emoji_fid && cp > 127 {
      def glyph = _font_resolve_glyph(emoji_fid, cp, false)
      if glyph && _dict_int(glyph, "gi", 0) != 0 {
         mut result = glyph
         result["_font_id"] = emoji_fid
         return [result, font_obj, glyphs]
      }
   }
   [0, font_obj, glyphs]
}

fn _font_prepare_bitmap_for_atlas(
   int font_id,
   dict font_obj,
   dict bm,
   int cp,
   f64 raster_os,
   int atlas_size,
   int atlas_filter
) list {
   "Normalizes glyph bitmap metrics and packs bitmap into atlas pages.
   Returns [bitmap, font_obj]."
   if !bm { return [bm, font_obj] }
   mut out_bm = bm
   def ptr bdata = __ffi_untag_ptr(out_bm.get("data", 0))
   def bw = _dict_int(out_bm, "width", 0)
   def bh = _dict_int(out_bm, "height", 0)
   def is_lcd = _dict_bool(bm, "is_lcd", false)
   def is_color = _font_bitmap_is_color_like(font_obj, bm)
   out_bm["is_color"] = is_color ? 1 : 0
   if raster_os > 1.0 && !is_color {
      out_bm = out_bm.set("draw_width", float(bw) / raster_os)
      out_bm = out_bm.set("draw_height", float(bh) / raster_os)
      out_bm = out_bm.set("draw_xoff", _dict_num(out_bm, "xoff", 0.0) / raster_os)
      out_bm = out_bm.set("draw_yoff", _dict_num(out_bm, "yoff", 0.0) / raster_os)
      out_bm = out_bm.set("oversample", raster_os)
   }
   if !(bdata && bw > 0 && bh > 0) { return [out_bm, font_obj] }
   mut chain = font_obj.get("atlas_chain", 0)
   if !is_list(chain) || chain.len == 0 {
      def a0 = font_obj.get("atlas", 0)
      if is_dict(a0) {
         chain = [a0]
         font_obj["atlas_chain"] = chain
         _font_set(font_id, font_obj)
      }
   }
   if !is_list(chain) || chain.len <= 0 { return [bm, font_obj] }
   mut page_idx = chain.len - 1
   mut a = chain.get(page_idx)
   if !is_dict(a) { return [out_bm, font_obj] }
   mut ptr atlas_pixels = bdata
   mut ptr atlas_pixels_tmp = 0
   if !is_color && !is_lcd {
      def total_px = bw * bh
      atlas_pixels_tmp = malloc(total_px * 4)
      if atlas_pixels_tmp {
         mut pi = 0
         while pi < total_px {
            def off = pi * 4
            def a8 = load8(bdata, off + 3) & 255
            ;; Store monochrome glyphs as straight-alpha white masks.  The text
            ;; shaders multiply the sampled mask by the vertex color; putting
            ;; coverage into RGB makes normal UI text disappear/darken and breaks
            ;; color limits.  Bitmap width/height still come from the real glyph.
            store8(atlas_pixels_tmp, 255, off)
            store8(atlas_pixels_tmp, 255, off + 1)
            store8(atlas_pixels_tmp, 255, off + 2)
            store8(atlas_pixels_tmp, a8, off + 3)
            pi += 1
         }
         atlas_pixels = atlas_pixels_tmp
      }
   }
   mut uv = lib_atlas.atlas_add(a, cp, bw, bh, atlas_pixels)
   if !is_list(uv) || uv.len < 4 {
      def na = lib_atlas.atlas_create(atlas_size, atlas_size, atlas_filter, true)
      chain = chain.append(na)
      page_idx = chain.len - 1
      font_obj["atlas_chain"] = chain
      _font_set(font_id, font_obj)
      a = na
      uv = lib_atlas.atlas_add(a, cp, bw, bh, atlas_pixels)
   }
   if atlas_pixels_tmp { free(atlas_pixels_tmp) }
   if !is_list(uv) || uv.len < 4 { return [out_bm, font_obj] }
   if bdata && !_font_keep_bitmap_data() {
      free(bdata)
      out_bm["data"] = 0
   }
   out_bm["atlas"] = a
   out_bm["atlas_page"] = page_idx
   out_bm["tex_id"] = lib_atlas.atlas_texture_id(a)
   out_bm["uv"] = uv
   if !_font_priming {
      if _font_defer_flush_mode() { _font_dirty[font_id] = true _font_sync_fast_id = -1 } else { lib_atlas.atlas_flush(a) }
   }
   [out_bm, font_obj]
}

;; The font's glyph cache. Not `font_obj.get("glyphs", dict(256))`: a call
;; argument default is evaluated every time, which allocated a 256-slot table
;; (about 6.5 KB) per glyph lookup, cache hits included.
fn _font_glyph_table(dict font_obj) dict {
   def any table = font_obj.get("glyphs", 0)
   if is_dict(table) { return table }
   dict(256)
}

fn _font_resolve_glyph(int font_id, int cp, bool allow_default=true, bool glyph_index=false) any {
   mut font_obj = _font_get(font_id)
   if !is_dict(font_obj) { return 0 }
   def font_size = _dict_int(font_obj, "size", 16)
   mut dict glyphs = _font_glyph_table(font_obj)
   def cache_key = glyph_index ? cp + 1114112 : cp
   def cached = glyphs.get(cache_key, 0)
   if cached && !_dict_bool(cached, "_provisional", false) { return cached }
   def info = font_obj.get("info", 0)
   if !info { return 0 }
   def scale = _dict_num(font_obj, "scale", 1.0)
   def emoji_fid = _dict_int(font_obj, "emoji_font_id", 0)
   mut fallbacks = font_obj.get("fallback_chain", [])
   def atlas_size = _dict_int(font_obj, "atlas_size", 2048)
   def atlas_filter = _dict_int(font_obj, "filter", FONT_FILTER_DEFAULT)
   mut gi = glyph_index ? cp : lib_ttf.get_glyph_index(info, cp)
   mut _used_q_fallback = false
   mut _skipped_fallback_build = false
   if gi == 0 && cp != 32 && !glyph_index {
      if !fallbacks || !is_list(fallbacks) { fallbacks = [] }
      if fallbacks.len == 0 && !_dict_bool(font_obj, "fallback_built", false) {
         _font_build_fallback_chain(font_id)
         font_obj = _font_get(font_id)
         if !is_dict(font_obj) { return 0 }
         fallbacks, glyphs = font_obj.get("fallback_chain", []), font_obj.get("glyphs", glyphs)
      }
      def fallback = _font_try_resolve_fallback_chain(font_id, cp, font_obj, glyphs, fallbacks, emoji_fid)
      def fallback_hit = fallback.get(0, 0)
      font_obj, glyphs = fallback.get(1, font_obj), fallback.get(2, glyphs)
      if fallback_hit { return fallback_hit }
      if allow_default { gi = lib_ttf.get_glyph_index(info, 63) _used_q_fallback = (cp != 63) }
   }
   if gi == 0 {
      def empty = {"gi": 0, "bitmap": 0, "advance": float(font_size) * 0.5}
      glyphs[cache_key] = empty
      font_obj["glyphs"] = glyphs
      _font_set(font_id, font_obj)
      return empty
   }
   def raster_os = _font_raster_oversample(font_obj)
   ;; Rasterizers return bitmap dictionaries consumed by the glyph atlas cache.
   mut any bm = nil
   if _dict_bool(font_obj, "lcd", false) { bm = lib_ttf.get_glyph_bitmap_lcd(info, scale * raster_os, scale * raster_os, gi) }
   if !bm { bm = lib_ttf.get_glyph_bitmap(info, scale * raster_os, scale * raster_os, gi) }
   ;; Measure advances at the logical font size.  Do not inherit the face size
   ;; left by bitmap rasterization or divide a raster-sized advance afterward;
   ;; that mixes bitmap pixels with monospace cell metrics and causes stretched
   ;; columns after font-size changes.
   mut hm = lib_ttf.get_hmetrics(info, gi, font_size)
   mut glyph = {"gi": gi}
   if bm {
      def bm_state = _font_prepare_bitmap_for_atlas(font_id, font_obj, bm, cache_key, raster_os, atlas_size, atlas_filter)
      bm, font_obj = bm_state.get(0, bm), bm_state.get(1, font_obj)
   }
   glyph["bitmap"] = bm
   glyph["is_lcd"] = _dict_bool(bm, "is_lcd", false)
   glyph["advance"] = _list_num_safe(hm, 0, 0.0)
   glyph["_font_id"] = font_id
   if _used_q_fallback { glyph["_provisional"] = true }
   glyphs[cache_key] = glyph
   font_obj["glyphs"] = glyphs
   _font_set(font_id, font_obj)
   glyph
}

fn _shape_eligible(str text) bool {
   text.len > 0 && lib_str.find(text, "\n") < 0 && lib_str.find(text, "\r") < 0 && lib_str.find(text, "\t") < 0
}

mut any _shape_runs_cache = 0
mut int _shape_runs_count = 0

fn _ttf_shape_runs(int font_id, str text) list {
   ;; Labels repeat every frame; a new font may change the fallbacks, so
   ;; registering one drops the cache.
   if !is_dict(_shape_runs_cache) || _shape_runs_count >= 2048 { _shape_runs_cache = dict(16) _shape_runs_count = 0 }
   mut by_text = _shape_runs_cache.get(font_id, 0)
   if !is_dict(by_text) { by_text = dict(256) _shape_runs_cache[font_id] = by_text }
   def cached = by_text.get(text, 0)
   if is_list(cached) { return cached }
   def found = _ttf_split_runs(font_id, text)
   ;; An empty result can be a glyph still loading: ask again next time.
   if found.len > 0 { by_text[text] = found _shape_runs_count += 1 }
   found
}

fn _ttf_split_runs(int font_id, str text) list {
   mut runs = []
   mut run_font = 0
   mut run_start = 0
   mut i = 0
   def n = text.len
   while i < n {
      def decoded = _utf8_next_cp(text, i, n)
      def cp = int(decoded.get(0, 63))
      def next_i = int(decoded.get(1, i + 1))
      def glyph = _font_resolve_glyph(font_id, cp)
      if !glyph || int(glyph.get("gi", 0)) == 0 { return [] }
      mut fid = int(glyph.get("_font_id", font_id))
      ;; Keep combining marks and join controls with the preceding base so a
      ;; fallback boundary cannot split a shaping cluster.
      def extender = (cp >= 0x0300 && cp <= 0x036F) || (cp >= 0x1AB0 && cp <= 0x1AFF) ||
      (cp >= 0x1DC0 && cp <= 0x1DFF) || (cp >= 0x20D0 && cp <= 0x20FF) ||
      (cp >= 0xFE00 && cp <= 0xFE2F) || cp == 0x200D
      if extender && run_font { fid = run_font }
      if run_font && fid != run_font {
         runs = runs.append({"font_id": run_font, "start": run_start, "end": i})
         run_start = i
      }
      run_font = fid
      i = next_i
   }
   if run_font { runs = runs.append({"font_id": run_font, "start": run_start, "end": n}) }
   runs
}

fn _ttf_measure_native_shape(int font_id, dict font_obj, str text, f64 letter_spacing=0.0) any {
   if !_shape_eligible(text) { return [false, 0.0] }
   def runs = _ttf_shape_runs(font_id, text)
   if runs.len == 0 { return [true, 0.0] }
   mut width = 0.0
   mut glyph_count = 0
   for run in runs {
      def run_font = _font_get(int(run.get("font_id", font_id)))
      if !run_font { return [true, 0.0] }
      def piece = str._substr(text, int(run.get("start", 0)), int(run.get("end", text.len)))
      def shaped = lib_shape.shape(to_str(run_font.get("path", "")), int(run_font.get("size", 16)), piece)
      if !is_list(shaped) || shaped.len == 0 { return [true, 0.0] }
      for glyph in shaped {
         if int(glyph.get(0, 0)) == 0 { return [true, 0.0] }
         if glyph_count > 0 { width += letter_spacing }
         width += float(glyph.get(2, 0.0))
         glyph_count += 1
      }
   }
   [true, width]
}

fn _ttf_draw_native_shape(int font_id, str text, f64 x, f64 baseline, f64 cr, f64 cg, f64 cb, f64 ca, f64 letter_spacing=0.0) list {
   if !_shape_eligible(text) { return [false, false] }
   def runs = _ttf_shape_runs(font_id, text)
   if runs.len == 0 { return [true, false] }
   mut pen_x = x
   mut pen_y = baseline
   mut drew = false
   mut glyph_count = 0
   for run in runs {
      def run_id = int(run.get("font_id", font_id))
      def run_font = _font_get(run_id)
      if !run_font { return [true, false] }
      def piece = str._substr(text, int(run.get("start", 0)), int(run.get("end", text.len)))
      def shaped = lib_shape.shape(to_str(run_font.get("path", "")), int(run_font.get("size", 16)), piece)
      if !is_list(shaped) || shaped.len == 0 { return [true, false] }
      for item in shaped {
         def gi = int(item.get(0, 0))
         if gi == 0 { return [true, false] }
      }
      if _backend == BACKEND_VK { lib_vk_draw.begin_lcd_batch() }
      for item in shaped {
         def gi = int(item.get(0, 0))
         ;; Letter spacing separates glyphs, so it moves every glyph after
         ;; the first (matching the measurement path).
         if glyph_count > 0 { pen_x += letter_spacing }
         def glyph = _font_resolve_glyph(run_id, gi, false, true)
         if glyph {
            def bm = glyph.get("bitmap", 0)
            def adv = float(item.get(2, 0.0))
            if bm {
               def draw_res = _ttf_draw_bitmap_glyph(run_font, bm,
                  pen_x + float(item.get(4, 0.0)), pen_y - float(item.get(5, 0.0)), adv, cr, cg, cb, ca)
               drew = _list_any_safe(draw_res, 1, false) || drew
            }
         }
         pen_x += float(item.get(2, 0.0))
         pen_y -= float(item.get(3, 0.0))
         glyph_count += 1
      }
      if _backend == BACKEND_VK { lib_vk_draw.end_lcd_batch() }
   }
   [true, drew]
}

fn _utf8_next_cp(str s, int i, int n) list {
   if i >= n { return [0, i + 1] }
   def w = lib_str._utf8_seq_len(s, i, n)
   if w <= 0 {
      return [63, i + 1]
   }
   [lib_str._utf8_decode_at(s, i, w), i + w]
}

fn _draw_glyph_bitmap_runs(
   ptr data,
   int bw,
   int bh,
   f64 ox,
   f64 oy,
   f64 r,
   f64 g,
   f64 b,
   f64 a,
   int bpp=4,
   bool is_color=false,
   int pitch=0
)  bool {
   "Internal helper to draw a glyph bitmap on the active backend."
   if !data || bw <= 0 || bh <= 0 || a <= 0.0 { return false }
   def stride = pitch > 0 ? pitch : bw * bpp
   if _backend == BACKEND_GL || _backend == BACKEND_VK {
      ;; Vulkan safe text also comes through this path when the atlas renderer is
      ;; disabled.  It must still submit real glyph coverage to the GPU instead
      ;; of falling through to the software framebuffer helper, which is not the
      ;; active editor target and made text disappear.
      mut drew_gl = false
      mut yy_gl = 0
      while yy_gl < bh {
         def row_off_gl = yy_gl * stride
         mut xx_gl = 0
         while xx_gl < bw {
            def px_off_gl = row_off_gl + xx_gl * bpp
            mut sr_gl, sg_gl, sb_gl = r, g, b
            mut alpha8_gl = load8(data, px_off_gl + (bpp >= 4 ? 3 : 0)) & 255
            if alpha8_gl > 0 {
               if is_color && bpp >= 4 {
                  sr_gl, sg_gl = float(load8(data, px_off_gl + 0) & 255) / 255.0, float(load8(data, px_off_gl + 1) & 255) / 255.0
                  sb_gl = float(load8(data, px_off_gl + 2) & 255) / 255.0
               } elif alpha8_gl >= 250 {
                  def run_x0_gl = xx_gl
                  xx_gl += 1
                  while xx_gl < bw {
                     def run_alpha_gl = load8(data, row_off_gl + xx_gl * bpp + (bpp >= 4 ? 3 : 0)) & 255
                     if run_alpha_gl < 250 { break }
                     xx_gl += 1
                  }
                  draw_rect_fast(float(int(ox + run_x0_gl)), float(int(oy + yy_gl)), float(xx_gl - run_x0_gl), 1.0,
                     render_shared.pack_rgba_u32(sr_gl, sg_gl, sb_gl, a))
                  drew_gl = true
                  continue
               }
               draw_rect_fast(float(int(ox + xx_gl)), float(int(oy + yy_gl)), 1.0, 1.0,
                  render_shared.pack_rgba_u32(sr_gl, sg_gl, sb_gl, a * (float(alpha8_gl) / 255.0)))
               drew_gl = true
            }
            xx_gl += 1
         }
         yy_gl += 1
      }
      return drew_gl
   }
   if !_cpu_ensure_surface() { return false }
   mut drew = false
   mut yy = 0
   while yy < bh {
      def row_off = yy * stride
      mut xx = 0
      while xx < bw {
         def px_off = row_off + xx * bpp
         mut sr, sg, sb = r, g, b
         mut alpha8 = load8(data, px_off + (bpp >= 4 ? 3 : 0)) & 255
         if alpha8 > 0 {
            if is_color && bpp >= 4 {
               sr, sg = float(load8(data, px_off + 0) & 255) / 255.0, float(load8(data, px_off + 1) & 255) / 255.0
               sb = float(load8(data, px_off + 2) & 255) / 255.0
            }
            _cpu_blend(int(ox + xx), int(oy + yy), sr, sg, sb, a * (float(alpha8) / 255.0))
            drew = true
         }
         xx += 1
      }
      yy += 1
   }
   drew
}

fn _draw_glyph_bitmap_scaled_runs(
   ptr data,
   int src_w,
   int src_h,
   int dst_w,
   int dst_h,
   f64 ox,
   f64 oy,
   f64 r,
   f64 g,
   f64 b,
   f64 a,
   int bpp=4,
   bool is_color=false,
   int pitch=0
) bool {
   if !data || src_w <= 0 || src_h <= 0 || dst_w <= 0 || dst_h <= 0 || a <= 0.0 { return false }
   if dst_w == src_w && dst_h == src_h {
      return _draw_glyph_bitmap_runs(data, src_w, src_h, ox, oy, r, g, b, a, bpp, is_color, pitch)
   }
   if _backend == BACKEND_GL && lib_glr.capabilities().get("software_upload", false) {
      return lib_glr.draw_glyph_bitmap_scaled(data, src_w, src_h, dst_w, dst_h, ox, oy, r, g, b, a, bpp, is_color)
   }
   def stride = pitch > 0 ? pitch : src_w * bpp
   mut drew = false
   mut yy = 0
   while yy < dst_h {
      mut sy0 = int(floor(float(yy) * float(src_h) / float(dst_h)))
      mut sy1 = int(ceil(float(yy + 1) * float(src_h) / float(dst_h)))
      if sy0 < 0 { sy0 = 0 }
      if sy1 <= sy0 { sy1 = sy0 + 1 }
      if sy1 > src_h { sy1 = src_h }
      mut xx = 0
      while xx < dst_w {
         mut sx0 = int(floor(float(xx) * float(src_w) / float(dst_w)))
         mut sx1 = int(ceil(float(xx + 1) * float(src_w) / float(dst_w)))
         if sx0 < 0 { sx0 = 0 }
         if sx1 <= sx0 { sx1 = sx0 + 1 }
         if sx1 > src_w { sx1 = src_w }
         mut sum_a = 0
         mut sum_r = 0
         mut sum_g = 0
         mut sum_b = 0
         mut samples = 0
         mut sy = sy0
         while sy < sy1 {
            def row_off = sy * stride
            mut sx = sx0
            while sx < sx1 {
               def px_off = row_off + sx * bpp
               def alpha_sample = load8(data, px_off + (bpp >= 4 ? 3 : 0)) & 255
               sum_a += alpha_sample
               if is_color && bpp >= 4 {
                  sum_r += load8(data, px_off + 0) & 255
                  sum_g += load8(data, px_off + 1) & 255
                  sum_b += load8(data, px_off + 2) & 255
               }
               samples += 1
               sx += 1
            }
            sy += 1
         }
         if samples <= 0 { samples = 1 }
         mut sr, sg, sb = r, g, b
         mut alpha8 = sum_a / samples
         if alpha8 > 0 {
            if is_color && bpp >= 4 {
               sr, sg = float(sum_r / samples) / 255.0, float(sum_g / samples) / 255.0
               sb = float(sum_b / samples) / 255.0
            }
            draw_rect_fast(float(int(ox + xx)), float(int(oy + yy)), 1.0, 1.0,
               render_shared.pack_rgba_u32(sr, sg, sb, a * (float(alpha8) / 255.0)))
            drew = true
         }
         xx += 1
      }
      yy += 1
   }
   drew
}

fn _ttf_color_rgba(any color) list {
   if is_int(color) {
      return [
         float((color >> 0) & 255) / 255.0,
         float((color >> 8) & 255) / 255.0,
         float((color >> 16) & 255) / 255.0,
         float((color >> 24) & 255) / 255.0,
      ]
   }
   [
      _color_at(color, 0, 1.0),
      _color_at(color, 1, 1.0),
      _color_at(color, 2, 1.0),
      _color_at(color, 3, 1.0),
   ]
}

fn _ttf_apply_control_cp(
   int font_id,
   int cp,
   f64 line_h,
   f64 base_x,
   f64 pen_x,
   f64 pen_y,
   int prev_gi,
   f64 space_adv
) list {
   if cp == 13 { return [true, pen_x, pen_y, prev_gi, space_adv] }
   if cp == 10 { return [true, base_x, pen_y + line_h, -1, space_adv] }
   if cp == 9 {
      if space_adv < 0.0 {
         def space_g = _font_resolve_glyph(font_id, 32)
         space_adv = space_g.get("advance", 8.0)
      }
      def tab_w = max(1.0, space_adv * 4.0)
      def rel_x = max(0.0, pen_x - base_x)
      return [true, base_x + float(int(rel_x / tab_w) + 1) * tab_w, pen_y, -1, space_adv]
   }
   [false, pen_x, pen_y, prev_gi, space_adv]
}

fn _backend_texture_id_valid(int tex_id) bool {
   if _backend == BACKEND_GL { return tex_id > 0 }
   if _backend == BACKEND_VK { return tex_id >= 0 }
   false
}

fn _draw_glyph_texture_quad(
   f64 x,
   f64 y,
   f64 w,
   f64 h,
   any uv,
   int tex_id,
   f64 r,
   f64 g,
   f64 b,
   f64 a
) bool {
   if !is_list(uv) || uv.len < 4 || !_backend_texture_id_valid(tex_id) { return false }
   def u1 = _list_num_safe(uv, 0, 0.0)
   def v1 = _list_num_safe(uv, 1, 0.0)
   def u2 = _list_num_safe(uv, 2, 0.0)
   def v2 = _list_num_safe(uv, 3, 0.0)
   if _backend == BACKEND_VK {
      lib_vkr.draw_glyph(x, y, w, h, u1, v1, u2, v2, tex_id, r, g, b, a)
      return true
   }
   if _backend == BACKEND_GL {
      lib_glr.draw_rect_tex_uv(x, y, w, h, tex_id, u1, v1, u2, v2, r, g, b, a)
      return true
   }
   false
}

fn _draw_gl_lcd_glyph(f64 x, f64 y, f64 w, f64 h, list uv, int tex_id, list rgba) bool {
   if !_backend_texture_id_valid(tex_id) || uv.len != 4 { return false }
   if lib_gl_state._soft_enabled() || !lib_gl_state._has("glBlendFuncSeparate") { return false }
   if (int(_active_win.get("flags", 0)) & WINDOW_TRANSPARENT) != 0 { return false }
   def alpha = _list_num_safe(rgba, 3, 1.0)
   ;; Fixed-function texture modulation supplies the RGB blend factors.
   lib_glr.set_blend_mode(BLEND_CUSTOM, 0, 9)
   def attenuated = _draw_glyph_texture_quad(x, y, w, h, uv, tex_id, alpha, alpha, alpha, 1.0)
   mut drew = false
   if attenuated {
      lib_glr.set_blend_mode(BLEND_CUSTOM, 1, 1)
      drew = _draw_glyph_texture_quad(x, y, w, h, uv, tex_id,
         _list_num_safe(rgba, 0, 1.0) * alpha, _list_num_safe(rgba, 1, 1.0) * alpha,
         _list_num_safe(rgba, 2, 1.0) * alpha, 1.0)
   }
   _apply_blend_op(_blend_op)
   drew
}

fn _ttf_draw_bitmap_glyph(
   dict font_obj,
   dict bm,
   f64 pen_x,
   f64 pen_y,
   f64 g_adv,
   f64 cr,
   f64 cg,
   f64 cb,
   f64 ca
) list {
   mut tex_id = int(bm.get("tex_id", -1))
   mut bw, bh = float(bm.get("draw_width", bm.get("width", 0))), float(bm.get("draw_height", bm.get("height", 0)))
   def uv = bm.get("uv", 0)
   def is_color = bm.get("is_color", 0)
   def is_lcd = bm.get("is_lcd", false)
   def xoff = float(bm.get("draw_xoff", bm.get("xoff", 0)))
   def yoff = float(bm.get("draw_yoff", bm.get("yoff", 0)))
   mut bpp = int(bm.get("bpp", 4))
   mut ptr bdata = __ffi_untag_ptr(bm.get("data", 0))
   mut pitch = 0
   def gl_soft_text = _backend == BACKEND_GL && bdata && (
      lib_glr.capabilities().get("software_upload", false) ||
      !ui_profile.env_truthy_cached("NY_GL_TEXTURE_TEXT")
   )
   mut drew = false
   if bw <= 0.0 || bh <= 0.0 { return [g_adv, drew] }
   def vk_cpu_text = _font_vk_safe_cpu_text()
   def atlas_ref = _font_bitmap_atlas_ref(font_obj, bm)
   if (_backend == BACKEND_MOCK || (_backend == BACKEND_GL && is_lcd)) && !bdata {
      ;; Packed glyphs may drop their standalone bitmap; sample the atlas
      ;; region directly rather than copying a glyph out for software draws.
      if !is_dict(atlas_ref) || !is_list(uv) || uv.len < 4 { return [g_adv, false] }
      def ptr pixels = __ffi_untag_ptr(atlas_ref.get("cpu_buf", 0))
      if !pixels { return [g_adv, false] }
      def aw = int(atlas_ref.get("width", 0))
      def ah = int(atlas_ref.get("height", 0))
      def ax = int(float(uv.get(0)) * float(aw) + 0.5)
      def ay = int(float(uv.get(1)) * float(ah) + 0.5)
      if ax < 0 || ay < 0 || ax + int(bm.get("width", 0)) > aw || ay + int(bm.get("height", 0)) > ah { return [g_adv, false] }
      bpp = 4
      pitch = aw * bpp
      bdata = ptr_add(pixels, ay * pitch + ax * bpp)
   }
   if is_dict(atlas_ref) {
      if _backend == BACKEND_GL || _backend == BACKEND_VK {
         tex_id = int(lib_atlas.atlas_ensure_texture(atlas_ref))
         if tex_id >= 0 { lib_atlas.atlas_flush(atlas_ref) }
      }
   } else if tex_id < 0 && (_backend == BACKEND_GL || _backend == BACKEND_VK) {
      ; Fallback for non-atlas bitmaps
   }
   mut gs = 1.0
   mut gcr, gcg, gcb = cr, cg, cb
   if is_color {
      gcr, gcg, gcb = 1.0, 1.0, 1.0
      def fit = _fit_color_glyph_metrics(font_obj, g_adv, xoff, yoff, bw, bh)
      g_adv = _list_num_safe(fit, 0, g_adv)
      mut f64 gx = pen_x + _list_num_safe(fit, 1, 0.0)
      mut f64 gy = pen_y - _list_num_safe(fit, 2, 0.0)
      if _backend == BACKEND_GL || _backend == BACKEND_VK {
         gx = float(floor(gx + 0.5))
         gy = float(floor(gy + 0.5))
      }
      bw, bh = _list_num_safe(fit, 3, bw), _list_num_safe(fit, 4, bh)
      if (gl_soft_text || vk_cpu_text) && bdata {
         drew = _draw_glyph_bitmap_scaled_runs(
            bdata,
            int(bm.get("width", int(bw))),
            int(bm.get("height", int(bh))),
            int(max(1.0, bw)),
            int(max(1.0, bh)),
            gx, gy, gcr, gcg, gcb, ca, bpp, !!is_color
         ) || drew
         return [g_adv, drew]
      }
      if _draw_glyph_texture_quad(gx, gy, bw, bh, uv, tex_id, gcr, gcg, gcb, ca) {
         drew = true
      } elif _backend == BACKEND_MOCK || _backend == BACKEND_GL {
         if bdata {
            drew = _draw_glyph_bitmap_scaled_runs(
               bdata,
               int(bm.get("width", int(bw))),
               int(bm.get("height", int(bh))),
               int(max(1.0, bw)),
               int(max(1.0, bh)),
               gx, gy, gcr, gcg, gcb, ca, bpp, !!is_color, pitch
            ) || drew
         }
      }
      return [g_adv, drew]
   }
   mut f64 gx = pen_x + xoff * gs
   mut f64 gy = pen_y - yoff * gs
   if _backend == BACKEND_GL || _backend == BACKEND_VK {
      gx = float(floor(gx + 0.5))
      gy = float(floor(gy + 0.5))
   }
   if _backend == BACKEND_VK && is_lcd && is_list(uv) {
      if lib_vk_draw.draw_lcd_glyph(gx, gy, bw, bh, uv, tex_id, _cpu_pack_color(cr, cg, cb, ca)) {
         return [g_adv, true]
      }
   }
   if _backend == BACKEND_GL && is_lcd {
      if is_list(uv) && _draw_gl_lcd_glyph(gx, gy, bw, bh, uv, tex_id, [cr, cg, cb, ca]) {
         return [g_adv, true]
      }
      return [g_adv, _draw_glyph_bitmap_scaled_runs(bdata, int(bm.get("width", 0)),
            int(bm.get("height", 0)), int(bw), int(bh), gx, gy, cr, cg, cb, ca, bpp, false, pitch)]
   }
   if (gl_soft_text || vk_cpu_text) && bdata {
      drew = _draw_glyph_bitmap_scaled_runs(
         bdata,
         int(bm.get("width", int(bw))),
         int(bm.get("height", int(bh))),
         int(max(1.0, bw * gs)),
         int(max(1.0, bh * gs)),
         gx, gy, gcr, gcg, gcb, ca, bpp, !!is_color
      ) || drew
      g_adv = g_adv * gs
      return [g_adv, drew]
   }
   if _draw_glyph_texture_quad(gx, gy, bw * gs, bh * gs, uv, tex_id, gcr, gcg, gcb, ca) {
      drew = true
   } elif _backend == BACKEND_MOCK || _backend == BACKEND_GL {
      if bdata {
         drew = _draw_glyph_bitmap_scaled_runs(
            bdata,
            int(bm.get("width", int(bw))),
            int(bm.get("height", int(bh))),
            int(max(1.0, bw * gs)),
            int(max(1.0, bh * gs)),
            gx, gy, gcr, gcg, gcb, ca, bpp, !!is_color, pitch
         ) || drew
      }
   }
   g_adv = g_adv * gs
   [g_adv, drew]
}

fn _draw_text_ttf(int font_id, str text, f64 x, f64 y, any color, f64 letter_spacing=0.0) bool {
   def font_obj = _font_get(font_id)
   if !font_obj || !is_str(text) { return false }
   def info = font_obj.get("info", 0)
   if !info { return false }
   ;; Complex scripts that the native engine does not implement must not fall
   ;; through to the per-codepoint renderer, which would draw misleading text.
   if !lib_shape.supports(text) { return true }
   def font_size = int(font_obj.get("size", 16))
   def ascent = float(font_obj.get("ascent", 0.0))
   def line_h = float(font_obj.get("line_height", float(font_size)))
   def rgba = _ttf_color_rgba(color)
   def cr = _list_num_safe(rgba, 0, 1.0)
   def cg = _list_num_safe(rgba, 1, 1.0)
   def cb = _list_num_safe(rgba, 2, 1.0)
   def ca = _list_num_safe(rgba, 3, 1.0)
   def shaped = _ttf_draw_native_shape(font_id, text, x, y + ascent, cr, cg, cb, ca, letter_spacing)
   if shaped.get(0, false) {
      if _backend == BACKEND_GL || _backend == BACKEND_VK { _font_sync_and_ensure_gpu(font_id) }
      return shaped.get(1, false)
   }
   if _backend == BACKEND_GL || _backend == BACKEND_VK {
      _font_maybe_prime_string(font_id, text)
      _font_sync_and_ensure_gpu(font_id)
   }
   mut f64 pen_x = x
   mut f64 pen_y = y + ascent
   mut prev_gi = -1
   mut drew = false
   mut i = 0
   def n = text.len
   mut space_adv = -1.0
   if _backend == BACKEND_VK { lib_vk_draw.begin_lcd_batch() }
   while i < n {
      def nxt = _utf8_next_cp(text, i, n)
      mut int cp = int(nxt.get(0, 63))
      i = int(nxt.get(1, i + 1))
      if cp < 0 { cp = 63 }
      def ctrl = _ttf_apply_control_cp(font_id, cp, line_h, x, pen_x, pen_y, prev_gi, space_adv)
      if _list_any_safe(ctrl, 0, false) {
         pen_x = _list_num_safe(ctrl, 1, pen_x)
         pen_y = _list_num_safe(ctrl, 2, pen_y)
         prev_gi = int(_list_any_safe(ctrl, 3, prev_gi))
         if cp == 13 && letter_spacing != 0.0 { prev_gi = -1 }
         space_adv = _list_num_safe(ctrl, 4, space_adv)
         continue
      }
      def glyph = _font_resolve_glyph(font_id, cp)
      if !glyph { continue }
      def gi = glyph.get("gi", 0)
      if prev_gi >= 0 {
         if letter_spacing != 0.0 { pen_x += letter_spacing }
         if gi > 0 { pen_x += float(lib_ttf.get_kern(info, prev_gi, gi, font_size)) }
      }
      mut f64 g_adv = float(glyph.get("advance", 0.0))
      def bm = glyph.get("bitmap", 0)
      if bm {
         def draw_res = _ttf_draw_bitmap_glyph(font_obj, bm, pen_x, pen_y, g_adv, cr, cg, cb, ca)
         g_adv = _list_num_safe(draw_res, 0, g_adv)
         drew = _list_any_safe(draw_res, 1, false) || drew
      }
      pen_x += g_adv
      prev_gi = gi
   }
   if _backend == BACKEND_VK { lib_vk_draw.end_lcd_batch() }
   drew
}

;; Table aliases must not collide with the normalizing wrappers below.
comptime table BuiltinGlyphLookup {
   48 -> 15623448110 49 -> 4701950094 50 -> 15603929375 51 -> 32247317566
   52 -> 2359917634 53 -> 33854359086 54 -> 6728664622 55 -> 33321787656
   56 -> 15621113390 57 -> 15621129292 65 -> 15621670449 66 -> 32801506878
   67 -> 15620129326 68 -> 32801080894 69 -> 33840644639 70 -> 33840644624
   71 -> 15620359727 72 -> 18842895921 73 -> 15170932878 74 -> 7585483340
   75 -> 18879369809 76 -> 17734058527 77 -> 19182306865 78 -> 19115132465
   79 -> 15621211694 80 -> 32801505808 81 -> 15621215821 82 -> 32801509969
   83 -> 16660235326 84 -> 33424543876 85 -> 18842437166 86 -> 18842429764
   87 -> 18842572458 88 -> 18834663985 89 -> 18834657412 90 -> 33321787935
   45 -> 1015808 46 -> 396 47 -> 1109533200 58 -> 415248768
   95 -> 31 43 -> 139432064 35 -> 11788451136 63 -> 15603929092
   91 -> 15309480206 93 -> 15101659214 40 -> 2290360450 41 -> 8726317192
   62 -> 17452568848 60 -> 1145311297 124 -> 4433514628 42 -> 720353952
}

fn _builtin_glyph_bits(int c) int {
   if c >= 97 && c <= 122 { c = c - 32 }
   comptime match BuiltinGlyphLookup(c, 33874822719)
}

@jit
fn _builtin_text_rect_capacity(str text) int {
   if !is_str(text) { return 0 }
   text.len * 21
}

@jit
fn _builtin_text_rects_append(ptr rects, int count, int cap, str text, f64 x, f64 y, int packed) int {
   mut cx, cy = x, y
   def px = 1.45
   def cw = px * 6.0
   def ch = px * 8.0
   mut i = 0
   while i < text.len {
      def c = load8(text, i)
      i += 1
      if c == 13 { continue }
      if c == 10 {
         cx = x
         cy += ch + 2.0
         continue
      }
      if c == 32 {
         cx += cw
         continue
      }
      def glyph_bits = _builtin_glyph_bits(c)
      mut gy = 0
      while gy < render_shared.BUILTIN_GLYPH_HEIGHT {
         def bits = int((glyph_bits >> ((render_shared.BUILTIN_GLYPH_HEIGHT - 1 - gy) * render_shared.BUILTIN_GLYPH_WIDTH)) & render_shared.BUILTIN_GLYPH_ROW_MASK)
         mut gx = 0
         while gx < render_shared.BUILTIN_GLYPH_WIDTH {
            while gx < render_shared.BUILTIN_GLYPH_WIDTH && (bits & (1 << (render_shared.BUILTIN_GLYPH_WIDTH - 1 - gx))) == 0 { gx += 1 }
            if gx >= render_shared.BUILTIN_GLYPH_WIDTH { break }
            def start = gx
            while gx < render_shared.BUILTIN_GLYPH_WIDTH && (bits & (1 << (render_shared.BUILTIN_GLYPH_WIDTH - 1 - gx))) != 0 { gx += 1 }
            if count < cap {
               def rec = rects + count * 20
               store32_f32(rec, float(cx + float(start) * px), 0)
               store32_f32(rec, float(cy + float(gy) * px), 4)
               store32_f32(rec, float(float(gx - start) * px), 8)
               store32_f32(rec, float(px), 12)
               store32(rec, packed, 16)
               count += 1
            }
         }
         gy += 1
      }
      cx += cw
   }
   count
}

@jit
fn _draw_text_builtin_runs_flat_color_batched(list runs) bool {
   def n = is_list(runs) ? runs.len : 0
   if n < 4 { return false }
   if _mock_fast_text_enabled() { return _draw_text_mock_flat_color_bars(runs) }
   mut cap = 0
   mut i = 0
   while i + 3 < n {
      def text = runs[i]
      if is_str(text) { cap += _builtin_text_rect_capacity(text) }
      i += 4
   }
   if cap <= 0 { return true }
   def rects = malloc(cap * 20)
   if !rects {
      _draw_text_runs_flat_color_list(0, runs)
      return true
   }
   defer { free(rects) }
   mut count = 0
   i = 0
   while i + 3 < n {
      def text = runs[i]
      if is_str(text) {
         count = _builtin_text_rects_append(
            rects, count, cap, text, float(runs[i + 1]), float(runs[i + 2]), int(runs[i + 3])
         )
      }
      i += 4
   }
   draw_rects_fast_ptr(rects, count, 20)
   true
}

fn _mock_fast_text_enabled() bool {
   _backend == BACKEND_MOCK &&
   !ui_profile.env_truthy_cached("NYTRIX_AUTO_DUMP") &&
   (ui_profile.env_truthy_cached("NY_UI_MOCK_TEXT_FAST") || _mock_fast_editor_bench_enabled())
}

@jit
fn _draw_text_mock_flat_color_bars(list runs) bool {
   def mode = ui_profile.env_lower_cached("NY_UI_MOCK_TEXT_FAST")
   if mode != "bar" && mode != "bars" { return true }
   def n = is_list(runs) ? runs.len : 0
   mut i = 0
   while i + 3 < n {
      def text = runs[i]
      if is_str(text) && text.len > 0 {
         def x = float(runs[i + 1])
         def y = float(runs[i + 2])
         def color = int(runs[i + 3])
         def w = min(max(3.0, float(text.len) * 6.5), 4096.0)
         draw_rect_fast(x, y + 8.0, w, 2.0, color)
      }
      i += 4
   }
   true
}

@jit
fn _draw_text_mock_flat_bars(list runs, any color) bool {
   def mode = ui_profile.env_lower_cached("NY_UI_MOCK_TEXT_FAST")
   if mode != "bar" && mode != "bars" { return true }
   def n = is_list(runs) ? runs.len : 0
   def packed = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
   mut i = 0
   while i + 2 < n {
      def text = runs[i]
      if is_str(text) && text.len > 0 {
         def x = float(runs[i + 1])
         def y = float(runs[i + 2])
         def w = min(max(3.0, float(text.len) * 6.5), 4096.0)
         draw_rect_fast(x, y + 8.0, w, 2.0, packed)
      }
      i += 3
   }
   true
}

fn _font_builtin_make_pixels(int bits, int scale, int w, int h) any {
   def pixels = zalloc(w * h * 4)
   if !pixels { return 0 }
   mut gy = 0
   while gy < render_shared.BUILTIN_GLYPH_HEIGHT {
      def row_bits = int((bits >> ((render_shared.BUILTIN_GLYPH_HEIGHT - 1 - gy) * render_shared.BUILTIN_GLYPH_WIDTH)) & render_shared.BUILTIN_GLYPH_ROW_MASK)
      mut gx = 0
      while gx < render_shared.BUILTIN_GLYPH_WIDTH {
         if (row_bits & (1 << (render_shared.BUILTIN_GLYPH_WIDTH - 1 - gx))) != 0 {
            mut sy = 0
            while sy < scale {
               mut sx = 0
               while sx < scale {
                  def px = gx * scale + sx
                  def py = gy * scale + sy
                  def off = (py * w + px) * 4
                  store8(pixels, 255, off)
                  store8(pixels, 255, off + 1)
                  store8(pixels, 255, off + 2)
                  store8(pixels, 255, off + 3)
                  sx += 1
               }
               sy += 1
            }
         }
         gx += 1
      }
      gy += 1
   }
   pixels
}

fn _font_builtin_store_glyph(any page0, int cp, f64 adv, f64 bw, f64 bh, list uv, int tex_id) bool {
   def off = ptr_add(page0, (cp & 255) * 48)
   store32_f32(off, adv, 0)
   store32_f32(off, 0.0, 4)
   store32_f32(off, 0.0, 8)
   store32_f32(off, bw, 12)
   store32_f32(off, bh, 16)
   store32_f32(off, _list_num_safe(uv, 0, 0.0), 20)
   store32_f32(off, _list_num_safe(uv, 1, 0.0), 24)
   store32_f32(off, _list_num_safe(uv, 2, 0.0), 28)
   store32_f32(off, _list_num_safe(uv, 3, 0.0), 32)
   store32(off, tex_id, 36)
   store32(off, 1, 40)
   store32(off, 0, 44)
   true
}

fn _font_builtin_create(int size) int {
   if size < 4 { size = 4 }
   def key = to_str(size)
   def cached = _builtin_font_cache.get(key, 0)
   if cached && _font_get(cached) { return cached }
   def scale = max(1, int((size + 7) / 8))
   def gw = 5 * scale
   def gh = 7 * scale
   def adv = float(6 * scale)
   def line_h = float(max(size, 8 * scale + 2))
   def atlas_w = 512
   def atlas_h = 128
   def a = lib_atlas.atlas_create(atlas_w, atlas_h, FONT_FILTER_NEAREST, true)
   if !a { return 0 }
   def root = malloc(4352 * 8)
   if !root {
      lib_atlas.atlas_destroy(a)
      return 0
   }
   memset(root, 0, 4352 * 8)
   def page0 = malloc(256 * 48)
   if !page0 {
      free(root)
      lib_atlas.atlas_destroy(a)
      return 0
   }
   memset(page0, 0, 256 * 48)
   store64_h(root, page0, 0)
   mut cp = 32
   while cp <= 126 {
      if cp == 32 {
         _font_builtin_store_glyph(page0, cp, adv, 0.0, 0.0, [0.0, 0.0, 0.0, 0.0], -1)
      } else {
         def pixels = _font_builtin_make_pixels(_builtin_glyph_bits(cp), scale, gw, gh)
         if pixels {
            def uv = lib_atlas.atlas_add(a, cp, gw, gh, pixels)
            free(pixels)
            def tex_id = lib_atlas.atlas_texture_id(a)
            if is_list(uv) { _font_builtin_store_glyph(page0, cp, adv, float(gw), float(gh), uv, tex_id) }
         }
      }
      cp += 1
   }
   ;; Do NOT flush or bake tex_ids here — atlas is deferred (defer_gpu=true).
   ;; atlas_ensure_texture will be called on the first draw in the active backend.
   def font_obj = {
      "_kind": "builtin", "path": "<builtin>", "size": size, "data": 0, "info": 0,
      "scale": float(scale), "ascent": 0.0, "descent": 0.0, "line_height": line_h,
      "glyphs": dict(0), "filter": FONT_FILTER_NEAREST,
      "atlas": a, "atlas_chain": [a], "atlas_size": atlas_w,
      "fast_glyphs": root, "fallback_paths": [], "fallback_built": true, "fallback_chain": []
   }
   def id = _font_register(font_obj)
   _builtin_font_cache[key] = id
   _font_gpu_ready[id] = false
   _font_sync_fast_id = -1
   id
}

fn _draw_text_builtin(str text, f64 x, f64 y, any color, f64 letter_spacing=0.0, f64 px=1.45, f64 line_height=13.6) bool {
   mut cx, cy = x, y
   def cw = px * 6.0
   def packed = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
   mut verts = 0
   mut quad_count = 0
   if _backend == BACKEND_GL || _backend == BACKEND_VK {
      def max_runs = text.len * render_shared.BUILTIN_GLYPH_HEIGHT * ((render_shared.BUILTIN_GLYPH_WIDTH + 1) / 2)
      verts = _shape_scratch_alloc(max_runs * VERTEX_STRIDE * 6)
   }
   mut i = 0
   mut previous = false
   while i < text.len {
      mut c = load8(text, i)
      if letter_spacing != 0.0 && (c & 255) >= 128 {
         def next = _utf8_next_cp(text, i, text.len)
         c = 63
         i = int(next.get(1, i + 1))
      } else { i += 1 }
      if c == 13 { previous = false continue }
      if c == 10 {
         cx = x
         cy += line_height
         previous = false
         continue
      }
      if c == 9 && letter_spacing != 0.0 {
         def tab_width = cw * 4.0
         cx = x + float(int(max(0.0, cx - x) / tab_width) + 1) * tab_width
         previous = false
         continue
      }
      if letter_spacing != 0.0 {
         if previous { cx += letter_spacing }
         previous = true
      }
      if c == 32 {
         cx += cw
         continue
      }
      def glyph_bits = _builtin_glyph_bits(c)
      mut gy = 0
      while gy < render_shared.BUILTIN_GLYPH_HEIGHT {
         def bits = int((glyph_bits >> ((render_shared.BUILTIN_GLYPH_HEIGHT - 1 - gy) * render_shared.BUILTIN_GLYPH_WIDTH)) & render_shared.BUILTIN_GLYPH_ROW_MASK)
         mut gx = 0
         while gx < render_shared.BUILTIN_GLYPH_WIDTH {
            if (bits & (1 << (render_shared.BUILTIN_GLYPH_WIDTH - 1 - gx))) != 0 {
               def run_start = gx
               while gx < render_shared.BUILTIN_GLYPH_WIDTH && (bits & (1 << (render_shared.BUILTIN_GLYPH_WIDTH - 1 - gx))) != 0 {
                  gx += 1
               }
               if verts {
                  _gl_store_text_quad(
                     verts + quad_count * VERTEX_STRIDE * 6,
                     cx + float(run_start) * px, cy + float(gy) * px,
                     float(gx - run_start) * px, px, 0.0, 0.0, 0.0, 0.0, packed
                  )
                  quad_count += 1
               } else {
                  draw_rect_fast(cx + float(run_start) * px, cy + float(gy) * px, float(gx - run_start) * px, px, packed)
               }
            } else {
               gx += 1
            }
         }
         gy += 1
      }
      cx += cw
   }
   if verts && quad_count > 0 {
      _reset_material_state()
      draw_vertices(verts, quad_count * 6, -1)
   }
   true
}

fn color_rgba(f64 r, f64 g, f64 b, f64 a=1.0) vec4 {
   "Creates a vec4 color from floating point RGBA components(0.0 to 1.0)."
   return vec4(r, g, b, a)
}

fn color_rgb(f64 r, f64 g, f64 b) vec4 {
   "Creates an opaque vec4 color from RGB components."
   color_rgba(r, g, b, 1.0)
}

fn color_gray(f64 v, f64 a=1.0) vec4 {
   "Creates a grayscale vec4 color."
   color_rgba(v, v, v, a)
}

fn color_255(any r, any g, any b, any a=255) vec4 {
   "Creates a vec4 color from byte RGBA components(0 to 255)."
   color_rgba(float(r) / 255.0, float(g) / 255.0, float(b) / 255.0, float(a) / 255.0)
}

fn rect(any x=0.0, any y=0.0, any w=0.0, any h=0.0) dict {
   "Creates a rectangle dictionary with x/y/w/h fields."
   if is_dict(x) { return x }
   if is_list(x) || is_tuple(x) {
      return {"x": float(x.get(0, 0.0)), "y": float(x.get(1, 0.0)), "w": float(x.get(2, 0.0)), "h": float(x.get(3, 0.0))}
   }
   {"x": float(x), "y": float(y), "w": float(w), "h": float(h)}
}

fn _rect_seq_at(any r, int index, f64 fallback=0.0) f64 {
   (is_list(r) || is_tuple(r)) ? float(r.get(index, fallback)) : fallback
}

;; Returns the result of the `rect_x` operation.
fn rect_x(any r) f64 { is_dict(r) ? float(r.get("x", 0.0)) : _rect_seq_at(r, 0, 0.0) }

;; Returns the result of the `rect_y` operation.
fn rect_y(any r) f64 { is_dict(r) ? float(r.get("y", 0.0)) : _rect_seq_at(r, 1, 0.0) }

;; Returns the result of the `rect_w` operation.
fn rect_w(any r) f64 { is_dict(r) ? float(r.get("w", r.get("width", 0.0))) : _rect_seq_at(r, 2, 0.0) }

;; Returns the result of the `rect_h` operation.
fn rect_h(any r) f64 { is_dict(r) ? float(r.get("h", r.get("height", 0.0))) : _rect_seq_at(r, 3, 0.0) }

comptime table ColorHexLookup {
   48..57 -> raw - 48
   65..70 -> raw - 55
   97..102 -> raw - 87
}

fn _hex_nibble(int ch) int { comptime match ColorHexLookup(ch, 0) }

fn _hex_byte(str hex, int idx) int {
   if hex.len <= idx + 1 { return 0 }
   (_hex_nibble(load8(hex, idx)) << 4) | _hex_nibble(load8(hex, idx + 1))
}

fn color_hex(any hex) vec4 {
   "Creates a color from a hex string(e.g. \"#ff0000\" or \"ff0000\")."
   if !is_str(hex) || hex.len < 6 { return BLACK }
   mut start = 0
   if hex.len > 0 && load8(hex, 0) == 35 { start = 1 }
   if hex.len < start + 6 { return BLACK }
   def r, g = float(_hex_byte(hex, start + 0)) / 255.0, float(_hex_byte(hex, start + 2)) / 255.0
   def b = float(_hex_byte(hex, start + 4)) / 255.0
   def int alpha = hex.len >= start + 8 ? _hex_byte(hex, start + 6) : 255
   color_rgba(r, g, b, float(alpha) / 255.0)
}

fn color_lerp(vec4 a, vec4 b, f64 t) vec4 {
   "Linearly interpolates between two colors."
   def ar, ag, ab, aa = _color_at(a, 0), _color_at(a, 1), _color_at(a, 2), _color_at(a, 3)
   def br, bg, bb, ba = _color_at(b, 0), _color_at(b, 1), _color_at(b, 2), _color_at(b, 3)
   def r, g = ar + (br - ar) * t, ag + (bg - ag) * t
   def bl, al = ab + (bb - ab) * t, aa + (ba - aa) * t
   vec4(r, g, bl, al)
}

fn get_active_backend() int {
   "Returns the active graphics backend constant."
   _backend
}

fn get_active_window() any {
   "Returns the currently active window object."
   _active_win
}

fn get_active_backend_name() str {
   "Returns a human-readable name for the active backend."
   if _is_web() && _backend == BACKEND_MOCK { return "webgl2" }
   render_contract.backend_name(_backend)
}

fn vk_available() bool {
   "Returns true when the active renderer is Vulkan."
   _backend == BACKEND_VK
}

fn _requested_backend_name() str {
   if _backend_requested == BACKEND_AUTO { return "auto" }
   if _backend_requested == BACKEND_GL { return "opengl" }
   if _backend_requested == BACKEND_VK { return "vulkan" }
   if _backend_requested == BACKEND_MOCK { return "mock" }
   if _backend_requested == BACKEND_TTY { return "tty" }
   return "none"
}

fn backend_capabilities() dict {
   "Returns a dictionary of supported features for the active backend and requested startup policy."
   mut caps = {
      "vulkan": _backend == BACKEND_VK,
      "opengl": _backend == BACKEND_GL,
      "webgl": _is_web() && _backend==BACKEND_MOCK,
      "software": _backend == BACKEND_MOCK,
      ;; The browser composites each presented canvas frame whole.
      "double_buffered": _backend == BACKEND_GL || _backend == BACKEND_VK || (_is_web() && _backend==BACKEND_MOCK),
      "load_color_resume": _backend == BACKEND_VK || _backend == BACKEND_GL,
      "packed_scene": _backend == BACKEND_VK,
      "active": get_active_backend_name(),
      "requested": _requested_backend_name(),
      "auto_fallback": _backend_auto_requested
   }
   if _backend == BACKEND_GL { caps = caps.merge(lib_glr.capabilities()) }
   caps
}

fn portable_contract() dict {
   "Returns the stable rendering subset shared by native OpenGL/Vulkan and browser WebGL2 paths."
   render_contract.portable_contract()
}

fn renderer_vertex_offset() int {
   "Returns the backend vertex-stream offset for diagnostics, or 0 when unavailable."
   if _backend == BACKEND_VK { return int(lib_vkr._get_vertex_offset()) }
   if _backend == BACKEND_GL { return int(lib_glr.renderer_vertex_offset()) }
   0
}

fn renderer_capture_requested() bool {
   "Returns whether a backend framebuffer capture is pending."
   _backend == BACKEND_VK && bool(_capture_request)
}

fn renderer_frame_index() int {
   "Returns the active renderer frame counter."
   int(_total_frames)
}

fn renderer_gpu_ready() bool {
   "Returns true when the active GPU backend has a usable device/context."
   if _backend == BACKEND_GL { return true }
   if _backend == BACKEND_VK { return lib_vkr._get_device() != 0 }
   false
}

fn renderer_wait_idle() bool {
   "Waits for queued backend GPU work when the backend exposes an idle wait."
   if _backend == BACKEND_VK { return lib_vkr.wait_idle() }
   true
}

fn renderer_packed_scene_supported() bool {
   "Returns true when the active backend supports packed scene GPU draw records."
   _backend == BACKEND_VK
}

fn renderer_mesh_pipeline(bool is_lines, bool is_points, bool unlit, bool nocull, bool flip_winding, bool wants_alpha_pipe, bool fast_lit, bool no_punctual_lights) any {
   "Returns a backend-specific mesh pipeline handle for packed scene GPU draw records."
   if _backend != BACKEND_VK || is_lines || is_points { return 0 }
   if wants_alpha_pipe {
      if unlit {
         if flip_winding {
            return nocull ? lib_vkr._get_mesh_alpha_unlit_nocull_flip_pipeline() : lib_vkr._get_mesh_alpha_unlit_flip_pipeline()
         }
         return nocull ? lib_vkr._get_mesh_alpha_unlit_nocull_pipeline() : lib_vkr._get_mesh_alpha_unlit_pipeline()
      }
      if flip_winding {
         return nocull ? lib_vkr._get_mesh_alpha_nocull_flip_pipeline() : lib_vkr._get_mesh_alpha_flip_pipeline()
      }
      return nocull ? lib_vkr._get_mesh_alpha_nocull_pipeline() : lib_vkr._get_mesh_alpha_pipeline()
   }
   if unlit {
      if flip_winding {
         return nocull ? lib_vkr._get_mesh_opaque_unlit_nocull_flip_pipeline() : lib_vkr._get_flip_unlit_pipeline()
      }
      return nocull ? lib_vkr._get_mesh_opaque_unlit_nocull_pipeline() : lib_vkr._get_mesh_opaque_unlit_pipeline()
   }
   if fast_lit {
      if no_punctual_lights {
         if flip_winding {
            return nocull ? lib_vkr._get_mesh_fast_env_opaque_nocull_flip_pipeline() : lib_vkr._get_mesh_fast_env_opaque_flip_pipeline()
         }
         return nocull ? lib_vkr._get_mesh_fast_env_opaque_nocull_pipeline() : lib_vkr._get_mesh_fast_env_opaque_pipeline()
      }
      if flip_winding {
         return nocull ? lib_vkr._get_mesh_fast_opaque_nocull_flip_pipeline() : lib_vkr._get_mesh_fast_opaque_flip_pipeline()
      }
      return nocull ? lib_vkr._get_mesh_fast_opaque_nocull_pipeline() : lib_vkr._get_mesh_fast_opaque_pipeline()
   }
   if flip_winding {
      return nocull ? lib_vkr._get_mesh_opaque_nocull_flip_pipeline() : lib_vkr._get_flip_pipeline()
   }
   nocull ? lib_vkr._get_mesh_opaque_nocull_pipeline() : lib_vkr._get_mesh_opaque_pipeline()
}

fn renderer_set_mask(int mask) bool {
   "Sets the active backend render mask when supported."
   if _backend == BACKEND_VK { lib_vkr.set_mask(mask) }
   true
}

fn renderer_set_voxel_irradiance(int texture,int res,int tiles,list world_to_cell,int reflection=-1) {
   if _backend==BACKEND_VK { lib_vkr.set_voxel_irradiance(texture,res,tiles,world_to_cell,reflection) }
}

fn renderer_set_scene_unit_scale(f64 scale) bool {
   "Binds the viewer fit/edit scale(world units per authored unit) for lit shading."
   if _backend == BACKEND_VK { lib_vkr.set_scene_unit_scale(scale) return true }
   if _backend == BACKEND_GL { gl_screen.set_unit_scale(scale) return true }
   false
}

fn renderer_set_scene_lights_slab(any slab, int count, int revision=0) bool {
   "Binds a packed scene-light slab for the active backend when supported."
   if _backend == BACKEND_VK { lib_vkr.set_scene_lights_slab(slab, count, revision) return true }
   false
}

fn set_scene_lights(any lights) bool {
   "Sets scene lights for immediate 3D draws. Each light is a dictionary with
   type(directional, point, or spot), color, intensity, and optional direction,
   position, range, and outer_cone_cos fields."
   if _backend == BACKEND_VK { lib_vkr.set_scene_lights(lights) return true }
   ;; The GL backend owns an equivalent fixed-function fallback light rig.
   true
}

fn renderer_draw_part0_flat_no_restore(any slab) int {
   "Draws a single packed scene part without restoring material state."
   if _backend == BACKEND_VK { return lib_vkr.draw_part0_flat_no_restore(slab) }
   0
}

fn renderer_draw_part0_flat_state_no_restore(any slab) int {
   "Draws a single packed scene part using current material state when supported."
   if _backend == BACKEND_VK { return lib_vkr.draw_part0_flat_state_no_restore(slab) }
   0
}

fn renderer_draw_part0_flat_direct(any slab) int {
   "Ultra-fast draw for a pre-bound static 1-part scene."
   if _backend == BACKEND_VK { return lib_vkr.draw_part0_flat_direct(slab) }
   0
}

fn renderer_draw_parts_flat_range_no_restore(any slab, int start_idx, int end_idx, any pass_num) int {
   "Draws a packed scene part range without restoring material state."
   if _backend == BACKEND_VK { return lib_vkr.draw_parts_flat_range_no_restore(slab, start_idx, end_idx, pass_num) }
   0
}

fn renderer_draw_parts_flat_range_state_no_restore(any slab, int start_idx, int end_idx, any pass_num) int {
   "Draws a packed scene part range using current material state when supported."
   if _backend == BACKEND_VK { return lib_vkr.draw_parts_flat_range_state_no_restore(slab, start_idx, end_idx, pass_num) }
   0
}

fn renderer_capture_scene_color_resume_pass(bool base_only=false) bool {
   "Captures the picture so far for refraction; base_only skips its blurred levels."
   if _backend == BACKEND_VK { return lib_vkr.capture_scene_color_resume_pass(base_only) }
   false
}

fn renderer_clear_scene_color_capture() bool {
   "Clears scene-color capture state when supported by the active backend."
   if _backend == BACKEND_VK { lib_vkr.clear_scene_color_capture() return true }
   false
}

fn set_next_frame_load_color(any enabled) bool {
   "Requests load-color behavior for the next frame when the active backend supports it."
   if _backend == BACKEND_VK { lib_vkr.set_next_frame_load_color(enabled) return true }
   if _backend == BACKEND_GL { lib_glr.set_next_frame_load_color(enabled) return true }
   false
}

fn set_skip_default_mvp(any enabled) bool {
   "Skips resetting the default 2D ortho MVP inside begin_frame while a 3D loop owns projection."
   if _backend == BACKEND_VK { lib_vkr.set_skip_default_mvp(bool(enabled)) return true }
   false
}

fn set_frame_time_sec(any seconds) bool {
   "Sets the backend frame-time clock used by animated renderer effects."
   _manual_time_sec = float(seconds)
   _frame_time_accum = _manual_time_sec
   if _backend == BACKEND_VK { lib_vkr.set_frame_time_sec(_manual_time_sec) }
   true
}

fn set_manual_clock(any seconds, any dt= -1.0) bool {
   "Locks get_time/get_frame_time/get_delta_time to caller-supplied seconds and per-frame delta. Use for deterministic image dumps, fixed-step simulations and instant fast-forward; the wall clock no longer advances the frame clock until clear_manual_clock()."
   _manual_clock = true
   _manual_time_sec = max(0.0, float(seconds))
   if float(dt) >= 0.0 { _manual_dt_sec = float(dt) }
   _frame_time_accum = _manual_time_sec
   _current_frame_time = _manual_dt_sec
   if _backend == BACKEND_VK { lib_vkr.set_frame_time_sec(_manual_time_sec) }
   true
}

fn clear_manual_clock() bool {
   "Returns get_time/get_frame_time to the live wall clock or UI replay clock."
   _manual_clock = false
   true
}

fn manual_clock() bool { "Returns whether the offline manual clock is locked." _manual_clock }

fn set_skybox_view(any yaw_deg, any pitch_deg=0.0, any fov_deg=60.0) bool {
   "Sets camera view parameters used by backend skybox fallbacks."
   _skybox_yaw_deg = float(yaw_deg)
   _skybox_pitch_deg = float(pitch_deg)
   _skybox_fov_deg = max(15.0, min(140.0, float(fov_deg)))
   true
}

fn _skybox_wrap01(f64 v) f64 {
   v - floor(v)
}

fn _gl_skybox_uv_window() list {
   def aspect = (_last_win_h > 0.0) ? (_last_win_w / _last_win_h) : 1.7777777778
   def fov = max(15.0, min(140.0, _skybox_fov_deg))
   def vf = fov / 180.0
   def uh = min(0.82, max(0.18, vf * aspect * 0.55))
   def vh = min(0.74, max(0.24, vf * 0.92))
   def u_bias = float(ui_profile.env_int_cached("NY_GL_SKYBOX_U_BIAS_MILLI", 0, -2000, 2000)) / 1000.0
   def v_bias = float(ui_profile.env_int_cached("NY_GL_SKYBOX_V_BIAS_MILLI", 0, -1000, 1000)) / 1000.0
   def center_u = _skybox_wrap01(0.5 + (_skybox_yaw_deg / 360.0) + u_bias)
   def center_v = min(0.88, max(0.12, 0.5 - (_skybox_pitch_deg / 180.0) + v_bias))
   [
      center_u - uh * 0.5,
      min(0.98, max(0.01, center_v - vh * 0.5)),
      center_u + uh * 0.5,
      min(0.99, max(0.02, center_v + vh * 0.5))
   ]
}

fn reset_overlay_state() bool {
   "Restores backend render state before 2D overlay drawing."
   if _backend == BACKEND_VK {
      lib_vkr.use_custom_push_constants(false)
      lib_vkr.bind_pipeline(0)
      _set_material_packed_defaults()
      lib_vkr.set_mask(0)
      lib_vkr.reset_scissor_rect()
      return true
   }
   if _backend == BACKEND_GL {
      lib_glr.reset_scissor_rect()
      lib_glr.set_wireframe(false)
      lib_glr.set_model_matrix(_scratch_ident)
      _reset_material_state()
      return true
   }
   true
}

fn meadow_supported() bool {
   "Use procedural terrain on Vulkan and OpenGL 4.3+. NY_MEADOW=0 keeps the static collision mesh visible."
   (_backend==BACKEND_VK || (_backend==BACKEND_GL && gl_meadow.supported())) && ui_profile.env_toggle_cached("NY_MEADOW",true)
}

fn draw_meadow(int vertices) bool {
   "Draws one pass of procedural grassland. The model matrix holds its frame constants."
   if _backend==BACKEND_GL { return gl_meadow.draw(vertices,_line_view_proj,_model_matrix) }
   _backend==BACKEND_VK && lib_vkr.draw_meadow(vertices)
}

fn meadow_sky(list frame_mat) bool {
   "Compute the 6 frame-constant sky/sun/light vec4s (FRAME_SKY) once per frame."
   _backend==BACKEND_VK && lib_vkr.meadow_sky(frame_mat)
}

fn meadow_blades(list near,list mid) int {
   "Cull the near and mid grass bands on the GPU. Returns their record address, or 0."
   if _backend==BACKEND_GL { return gl_meadow.blades(near,mid,_line_view_proj) }
   _backend==BACKEND_VK ? lib_vkr.meadow_blades(near,mid) : 0
}

fn draw_meadow_trees() bool {
   "Draws the far trees from their mesh-optimizer templates; false when they are not ready (the stand-ins draw instead)."
   _backend==BACKEND_VK && lib_vkr.draw_meadow_trees()
}

fn draw_meadow_records(int band,int address) bool {
   "Draws one GPU-culled grass band (0 near, 1 mid)."
   if _backend==BACKEND_GL { return address!=0 && gl_meadow.draw_records(band,_line_view_proj,_model_matrix) }
   _backend==BACKEND_VK && lib_vkr.draw_meadow_records(band,address)
}

fn draw_meadow_culled(int kind,int address) bool {
   "Draws GPU-culled trees (0), boulders (1), or mid-range voxel trees (2) via indirect draw."
   if _backend==BACKEND_GL { return address!=0 && gl_meadow.draw_culled(kind,_line_view_proj,_model_matrix) }
   _backend==BACKEND_VK && lib_vkr.draw_meadow_culled(kind,address)
}

fn draw_meadow_voxels(int tier) bool {
   "Draws far individual voxel trees (0) or merged hillside voxel clusters (1)."
   if _backend==BACKEND_GL { return gl_meadow.draw_voxels(tier,_line_view_proj,_model_matrix) }
   _backend==BACKEND_VK && lib_vkr.draw_meadow_voxels(tier)
}

fn meadow_voxel_trees() bool {
   "True when Chlorophyll-style 3-tier voxel trees are enabled and baked."
   if _backend==BACKEND_GL { return gl_meadow.voxel_trees() }
   _backend==BACKEND_VK && lib_vkr.meadow_voxel_trees()
}

fn draw_skybox(int tex_id) bool {
   "Draws a skybox/environment background when supported by the active backend."
   if _backend == BACKEND_VK && (tex_id >= 0 || tex_id == -2) { return lib_vkr.draw_skybox(tex_id) }
   if _backend==BACKEND_GL && tex_id== -2 && _last_win_h>0.0 {
      return gl_inspection.draw_sky(_line_view_proj)
   }
   if _backend == BACKEND_GL && tex_id >= 0 {
      lib_glr.set_ortho(0.0, _last_win_w, _last_win_h, 0.0, -1.0, 1.0)
      lib_glr.set_unlit(true)
      lib_glr.set_material_packed(0xffffffff, 0, 0, -1, 0, tex_id, 0)
      ;; GL does not have the Vulkan cubemap sky path yet, so draw a camera-
      ;; aligned window from the equirectangular source instead of a fixed crop.
      def uv = _gl_skybox_uv_window()
      def ok = lib_glr.draw_rect_tex_uv(0.0, 0.0, _last_win_w, _last_win_h, tex_id,
         float(uv.get(0, 0.0)), float(uv.get(1, 0.02)), float(uv.get(2, 1.0)), float(uv.get(3, 0.58)),
         1.0, 1.0, 1.0, 1.0)
      lib_glr.set_unlit(false)
      return ok
   }
   false
}

fn scene_prefers_studio_env(any name) bool { render_env.scene_prefers_studio_env(name) }

fn scene_prefers_neutral_env(any name) bool { render_env.scene_prefers_neutral_env(name) }

fn scene_prefers_compare_reflect_env(any name) bool { render_env.scene_prefers_compare_reflect_env(name) }

fn scene_prefers_compare_visible_env(any name) bool { render_env.scene_prefers_compare_visible_env(name) }

fn scene_prefers_optical_spec_env(any name) bool { render_env.scene_prefers_optical_spec_env(name) }

fn scene_prefers_black_visible_env(any name) bool { render_env.scene_prefers_black_visible_env(name) }

fn scene_prefers_gray_proof_bg(any name) bool { render_env.scene_prefers_gray_proof_bg(name) }

fn generate_env_image(int kind=0, int w=1024, int h=512) any { render_texture.generate_env_image(kind, w, h) }

fn generate_neutral_env_image(int w=1024, int h=512) any { render_texture.generate_neutral_env_image(w, h) }

fn generate_compare_visible_env_image(int w=1024, int h=512) any { render_texture.generate_compare_visible_env_image(w, h) }

fn generate_compare_reflect_env_image(int w=1024, int h=512) any { render_texture.generate_compare_reflect_env_image(w, h) }

fn generate_studio_env_image(int w=1024, int h=512) any { render_texture.generate_studio_env_image(w, h) }

fn load_shader_agnostic(any _defs) int {
   "Loads a shader with architecture-agnostic source definitions."
   if !is_dict(_defs) { return -1 }
   def selected = lib_shader.select_shader_defs(_defs, get_active_backend_name())
   def vs = to_str(selected.get("vs", ""))
   def fs = to_str(selected.get("fs", ""))
   if vs.len == 0 || fs.len == 0 { return -1 }
   if _backend == BACKEND_VK {
      def vert_mod = lib_vkr.create_shader_module_from_source(vs, "vert")
      if !vert_mod { return -1 }
      def frag_mod = lib_vkr.create_shader_module_from_source(fs, "frag")
      if !frag_mod { return -1 }
      def depth_test = int(_defs.get("pipeline_depth_test", 1))
      def depth_write = int(_defs.get("pipeline_depth_write", 1))
      return lib_vkr.create_pipeline(vert_mod, frag_mod, 3, depth_test, depth_write)
   }
   -1
}

fn load_shader(str combined_src) int {
   "Loads a shader from a combined source string(automated transpilation)."
   load_shader_agnostic(lib_shader.transpile_shader_source(combined_src))
}

fn load_shader_file(str path) int {
   "Loads a combined shader source file safely. Returns -1 when missing, invalid, or unsupported."
   if path.len <= 0 || !file_exists(path) { return -1 }
   match file_read(path) {
      ok(src) -> { return load_shader(to_str(src)) }
      err(_) -> { return -1 }
   }
}

fn shader_transpile(str combined_src) any {
   "Transpiles an agnostic shader source into backend-specific code."
   lib_shader.transpile_shader_source(combined_src)
}

fn load_shader_pipeline(str _frag_path) int {
   "Deprecated fragment-only shader loader. Returns -1 instead of trying to synthesize an unsafe Vulkan pipeline."
   return -1
}

fn _init_with_window(any win, bool prefer_vulkan=true) bool {
   if !win { return false }
   def live_sz = lib_uiw.size(win)
   def live_w = int(live_sz.get(0, 0))
   def live_h = int(live_sz.get(1, 0))
   if live_w > 0 && live_h > 0 { set_win_size(live_w, live_h) }
   def bool ready = prefer_vulkan ? lib_vkr.init(win) : lib_glr.init(win)
   if !ready {
      if prefer_vulkan { lib_vkr.shutdown() }
      _cpu_release_surface()
      if _is_debug() {
         ui_profile.print_text(prefer_vulkan ? "[gfx] Vulkan init failed, no software fallback is active" : "[gfx] OpenGL context bind failed")
      }
      _backend = BACKEND_NONE
      return false
   }
   _cpu_release_surface()
   _active_win = win
   _backend = prefer_vulkan ? BACKEND_VK : BACKEND_GL
   lib_atlas.atlas_set_backend(prefer_vulkan ? "vk" : "gl")
   _vk_cam_pos_valid = false
   if _is_debug() { ui_profile.print_text(prefer_vulkan ? "[gfx] Using Native Vulkan Backend" : "[gfx] Using Native OpenGL Backend") }
   if _start_time == 0 {
      _start_time = ticks()
      _last_frame_time = _start_time
      _start_time_sec = ostime.time()
   }
   true
}

fn init_mock_surface(int width=1280, int height=720) any {
   "Initializes the CPU/mock backend with an offscreen framebuffer and no real window."
   if ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") {
      width = ui_profile.env_int_cached("NYTRIX_FIXTURE_WIDTH", width, 1, 8192)
      height = ui_profile.env_int_cached("NYTRIX_FIXTURE_HEIGHT", height, 1, 8192)
   }
   if _backend == BACKEND_VK { lib_vkr.shutdown() }
   if _backend == BACKEND_GL { _gl_clear_capture() lib_glr.shutdown() }
   _vk_cam_pos_valid = false
   _cpu_release_surface()
   _auto_show_pending = false
   _backend = 3
   lib_atlas.atlas_set_backend("mock")
   def win = {
      "_mock": os() != "web", "handle": 0,
      "x": 0, "y": 0, "w": int(max(1, width)), "h": int(max(1, height)),
      "should_close": false, "events": [], "events_head": 0,
      "mouse_x": 0, "mouse_y": 0, "mouse_last_x": 0, "mouse_last_y": 0,
      "scroll_x": 0.0, "scroll_y": 0.0, "scroll_last_x": 0.0, "scroll_last_y": 0.0,
      "scroll_dx": 0.0, "scroll_dy": 0.0,
      "mouse_buttons": dict(8), "key_states": dict(32), "last_key_states": dict(32),
      "pressed_keys": dict(32), "modifiers": 0,
   }
   _active_win = win
   lib_uiw.register_surface_window(win)
   set_win_size(int(max(1, width)), int(max(1, height)))
   if !_cpu_ensure_surface() {
      _backend = 0
      _active_win = nil
      return false
   }
   if _start_time == 0 {
      _start_time = ticks()
      _last_frame_time = _start_time
      _start_time_sec = ostime.time()
   }
   win
}

fn renderer_config(any vsync, bool filter, str vert="", str frag="", int msaa=4) bool {
   "Configures renderer settings that are known before window initialization."
   if _backend_auto_requested || _backend_pref == BACKEND_VK || _backend == BACKEND_VK { lib_vkr.renderer_config(vsync, filter, vert, frag, msaa) }
   true
}

fn _vsync_requested(any vsync) bool {
   if is_bool(vsync) { return bool(vsync) }
   def s = lib_str.lower(lib_str.strip(to_str(vsync)))
   if s == "" || s == "0" || s == "false" || s == "off" || s == "no" || s == "immediate" { return false }
   if s == "1" || s == "true" || s == "on" || s == "yes" || s == "fifo" || s == "vsync" { return true }
   bool(vsync)
}

fn _backend_fallback_enabled() bool {
   ui_profile.env_toggle_cached("NY_UI_RENDER_FALLBACK", true)
}

fn _visible_vulkan_boot_required() bool {
   #windows { return false }
   #else { return false }
   #endif
}

fn _prepare_visible_vulkan_boot(any win, bool explicit_hide, bool headless) any {
   #windows {
      if _visible_vulkan_boot_required() && win && !explicit_hide && !headless {
         lib_uiw.show(win)
         lib_uiw.poll_events()
         msleep(16)
         lib_uiw.poll_events()
      }
   }
   #endif
   0
}

fn _show_pending_after_first_frame() any {
   if _backend != BACKEND_MOCK && _auto_show_pending && _active_win {
      if _is_frame_debug() { ui_profile.print_text("[gfx] end_frame auto_show start") }
      lib_uiw.show(_active_win)
      lib_uiw.poll_events()
      def shown = lib_uiw.get_win(_active_win)
      if shown { _active_win = shown }
      _auto_show_pending = false
      if _is_frame_debug() { ui_profile.print_text("[gfx] end_frame auto_show done") }
   }
   0
}

mut str _window_error = ""

fn window_error() str {
   "Returns why the last init_window did not give the requested window, or \"\" when it did. It is set both when init_window returns false and when it fell back to the off-screen mock surface, so a program that asked for a visible window can tell that none appeared."
   _window_error
}

fn _window_fail(str what) bool {
   _window_error = what + " (requested " + _requested_backend_name() + " backend, WAYLAND_DISPLAY=" +
   (ui_profile.env_present_cached("WAYLAND_DISPLAY") ? "set" : "unset") + ", DISPLAY=" +
   (ui_profile.env_present_cached("DISPLAY") ? "set" : "unset") + ")"
   false
}

fn init_window(int width, int height, str title, int flags=0, any vsync=false, bool filter=false, int msaa=4) any {
   "Initializes a window with renderer config and graphics context. Returns window dict or false; window_error() says why when no window of the requested backend appeared."
   _ensure_matrix_scratch()
   _window_error = ""
   _introspect_vsync_requested = ui_profile.env_present_cached("NY_UI_VSYNC") ?
   ui_profile.env_truthy_cached("NY_UI_VSYNC") : _vsync_requested(vsync)
   if _is_web() && _backend_pref != BACKEND_MOCK { set_backend_type(BACKEND_MOCK) }
   ;; An explicit automatic request can choose a CPU terminal surface.
   def auto_choice = _backend_requested == BACKEND_AUTO
   if !_tty_mode && auto_choice && render_tty.auto_selected() {
      set_backend_type(BACKEND_TTY)
   }
   if _tty_mode {
      def tty_win = init_mock_surface(width, height)
      if tty_win { render_tty.begin() }
      return tty_win
   }
   if _backend_pref == BACKEND_MOCK { return init_mock_surface(width, height) }
   if _backend_auto_requested || _backend_pref == BACKEND_VK { renderer_config(vsync, filter, "", "", msaa) }
   mut f = flags
   mut x = 100
   mut y = 100
   if f == 0 { f = 0 }
   def explicit_hide = (f & 0x0200) != 0
   def use_gl = _backend_pref == BACKEND_GL
   mut window_hints = dict(4)
   if use_gl {
      window_hints[ui_backend.CLIENT_API] = ui_backend.OPENGL_API
      window_hints[ui_backend.DOUBLEBUFFER] = ui_backend.TRUE
      window_hints[ui_backend.SAMPLES] = int(max(0, msaa))
   } else {
      f = f | 0x80000
      window_hints[ui_backend.CLIENT_API] = ui_backend.NO_API
   }
   def headless = ui_profile.env_truthy_cached("NY_UI_HEADLESS")
   if headless {
      f = f | 0x0002
      f = f | 0x0200
      if _is_debug() { ui_profile.print_text("[gfx] Applying headless mode(HIDDEN | NO_RESIZE)") }
      if use_gl && !ui_profile.headless_gui_enabled() { return init_mock_surface(width, height) }
   }
   def auto_hide_boot = !headless && !explicit_hide && !use_gl && !_visible_vulkan_boot_required()
   if auto_hide_boot { f = f | 0x0200 }
   mut any win = lib_uiw.open_window(title, x, y, width, height, f, window_hints)
   if !win { return _window_fail("the platform layer could not open a window") }
   _prepare_visible_vulkan_boot(win, explicit_hide, headless)
   if !_init_with_window(win, !use_gl) {
      lib_uiw.close(win)
      lib_uiw._remove_win(win)
      if !_backend_fallback_enabled() { return _window_fail("the renderer could not initialise on the window") }
      if _backend_auto_requested {
         if headless { return init_mock_surface(width, height) }
         if _is_debug() { ui_profile.print_text("[gfx] Vulkan init failed; retrying auto backend with OpenGL") }
         mut gl_hints = dict(4)
         gl_hints[ui_backend.CLIENT_API] = ui_backend.OPENGL_API
         gl_hints[ui_backend.DOUBLEBUFFER] = ui_backend.TRUE
         gl_hints[ui_backend.SAMPLES] = int(max(0, msaa))
         mut gl_flags = f & ~0x80000
         def gl_win = lib_uiw.open_window(title, x, y, width, height, gl_flags, gl_hints)
         if gl_win && _init_with_window(gl_win, false) {
            win = gl_win
         } else {
            if gl_win {
               lib_uiw.close(gl_win)
               lib_uiw._remove_win(gl_win)
            }
            if _is_debug() { ui_profile.print_text("[gfx] Auto backend GPU fallback failed; using mock renderer") }
            _window_fail("neither Vulkan nor OpenGL could initialise; drawing to the off-screen mock surface")
            return init_mock_surface(width, height)
         }
      } else {
         def try_gl = _backend_pref != BACKEND_GL
         if _is_debug() {
            ui_profile.print_text("[gfx] requested " + _requested_backend_name() + " backend failed; retrying " + (try_gl ? "OpenGL" : "Vulkan"))
         }
         mut alt_hints = dict(4)
         if try_gl {
            alt_hints[ui_backend.CLIENT_API] = ui_backend.OPENGL_API
            alt_hints[ui_backend.DOUBLEBUFFER] = ui_backend.TRUE
            alt_hints[ui_backend.SAMPLES] = int(max(0, msaa))
         } else {
            alt_hints[ui_backend.CLIENT_API] = ui_backend.NO_API
         }
         mut alt_flags = try_gl ? (f & ~0x80000) : (f | 0x80000)
         def alt_win = lib_uiw.open_window(title, x, y, width, height, alt_flags, alt_hints)
         if alt_win && _init_with_window(alt_win, !try_gl) {
            win = alt_win
         } else {
            if alt_win {
               lib_uiw.close(alt_win)
               lib_uiw._remove_win(alt_win)
            }
            if _is_debug() { ui_profile.print_text("[gfx] GPU fallback failed; using mock renderer") }
            _window_fail("no GPU backend could initialise; drawing to the off-screen mock surface")
            return init_mock_surface(width, height)
         }
      }
   }
   if _backend == BACKEND_GL {
      def trace_mode = ui_profile.env_lower_cached("NY_TRACE")
      mut want_vsync = _vsync_requested(vsync)
      if (trace_mode == "perf" || trace_mode == "bench" || trace_mode == "fast" || ui_profile.env_truthy_cached("NY_TRACE_PERF")) && !ui_profile.env_present_cached("NY_UI_VSYNC") {
         want_vsync = false
      }
      lib_uiw.set_window_vsync(want_vsync)
      if ui_profile.env_present_cached("NY_GL_SWAP_INTERVAL") {
         ui_backend.swap_interval(ui_profile.env_int_cached("NY_GL_SWAP_INTERVAL", want_vsync ? 1 : 0, 0, 4))
      } elif !want_vsync {
         ui_backend.swap_interval(0)
      }
   }
   ;; Keep an automatic window hidden until its backend has submitted a frame.
   _auto_show_pending = auto_hide_boot && (_backend == BACKEND_VK || _backend == BACKEND_GL)
   win
}

fn _init_requested_window(any win) bool {
   if _backend_auto_requested {
      if _init_with_window(win, true) { return true }
      if !_backend_fallback_enabled() { return false }
      if _is_debug() { ui_profile.print_text("[gfx] Auto backend: retrying existing window with OpenGL") }
      return _init_with_window(win, false)
   }
   _init_with_window(win, _backend_pref != BACKEND_GL)
}

fn set_active_window(any win) bool {
   "Changes the target window for subsequent drawing operations."
   _init_requested_window(win)
}

fn render_init(any win=0) bool {
   "Ensures the graphics renderer is initialized for the specified window."
   if _backend_pref == BACKEND_MOCK {
      if _active_win && is_dict(_active_win) && (_is_web() || _active_win.get("_mock", false)) { return true }
      return !!init_mock_surface(int(_last_win_w > 0.0 ? _last_win_w : 1280.0), int(_last_win_h > 0.0 ? _last_win_h : 720.0))
   }
   if win { return _init_requested_window(win) }
   if _active_win { return _init_requested_window(_active_win) }
   def last = lib_uiw.last()
   if last { return _init_requested_window(last) }
   false
}

fn set_window_pos(any win, int x, int y) bool {
   "Moves a window to the specified screen position."
   lib_uiw.move(win, x, y)
   true
}

fn close_window() bool {
   "Shuts down graphics services and closes the active window."
   if _backend == BACKEND_VK { renderer_wait_idle() }
   _font_release_all()
   ;; Grid and axis cache entries own static buffers. Release the owners
   ;; before the graphics device/context, not simply the lookup tables.
   for sbuf in dict_values(_grid_cache) { _destroy_static_buffer_backend(sbuf) }
   for mesh in dict_values(_axes_cache) { mesh_destroy(mesh) }
   for sbuf in _grid_axes_cache_vals { _destroy_static_buffer_backend(sbuf) }
   _grid_cache = dict(16)
   _axes_cache = dict(8)
   _grid_axes_cache_keys = []
   _grid_axes_cache_vals = []
   _grid_axes_last_cache = 0
   if _backend == BACKEND_VK { lib_vkr.shutdown() }
   if _backend == BACKEND_GL { _gl_clear_capture() lib_glr.shutdown() }
   _last_ortho2d_valid = false
   _vk_cam_pos_valid = false
   if _active_win && os() != "web" && !_active_win.get("_mock", false) { lib_uiw.close(_active_win) }
   if _tty_mode { render_tty.end() }
   _tty_held_keys = []
   _active_win = nil
   _cpu_release_surface()
   _render_release_scratch_buffers()
   true
}

fn window_should_close(any win=0) bool {
   "Returns true if the window has requested closure. Polls events automatically."
   if _backend == BACKEND_MOCK {
      def target = win ? win : _active_win
      if !target || !is_dict(target) { return true }
      if _tty_mode && render_tty.active() { _tty_pump_input(target) }
      return bool(target.get("should_close", false))
   }
   lib_uiw.poll_events()
   def target = win ? win : _active_win
   if !target { return true }
   lib_uiw.should_close(target)
}

fn _sync_win32_native_cursor() bool {
   #windows {
      if !_active_win || lib_uiw.backend() != "win32" { return false }
      def win = lib_uiw.get_win(_active_win)
      if !win { return false }
      def mode = win.get("cursor_mode", lib_uiw.CURSOR_NORMAL)
      if mode == lib_uiw.CURSOR_HIDDEN || mode == lib_uiw.CURSOR_DISABLED { return false }
      lib_uiw.sync_cursor(win, mode)
   }
   #else {
      return false
   }
   #endif
}

fn _sync_vk_framebuffer_to_window(bool headless) bool {
   if _backend != BACKEND_VK || headless || !_active_win { return false }
   def fresh = lib_uiw.get_win(_active_win)
   if is_dict(fresh) && fresh.contains("handle") { _active_win = fresh }
   mut fb = lib_uiw.get_framebuffer_size(_active_win)
   mut w, h = int(fb.get(0, 0)), int(fb.get(1, 0))
   if w <= 0 || h <= 0 {
      fb = lib_uiw.size(_active_win)
      w, h = int(fb.get(0, 0)), int(fb.get(1, 0))
   }
   if w <= 0 || h <= 0 { return false }
   if w != int(lib_vkr.get_swapchain_width()) || h != int(lib_vkr.get_swapchain_height()) {
      lib_vkr.notify_window_resize(w, h)
   }
   if w != int(_active_win.get("w", 0)) || h != int(_active_win.get("h", 0)) {
      _active_win["w"] = w
      _active_win["h"] = h
      lib_uiw._save_win(_active_win)
   }
   _last_win_w, _last_win_h = float(w), float(h)
   true
}

;; Frame flags already have process-scoped truthy caching. Resolve their
;; dictionary keys only when the profile generation changes, preserving
;; runtime overrides and explicit reset_env_cache().
mut int _frame_env_gen = -1
mut bool _frame_env_replay = false
mut bool _frame_env_headless = false
mut bool _frame_env_allow_headless = false
mut bool _frame_env_trace = false
mut bool _frame_env_log = false
mut bool _frame_env_index = false
mut bool _frame_env_esc_close = false
mut bool _frame_env_log_input = false
mut bool _frame_env_log_stats = false
mut bool _frame_env_soft_cursor = false
mut bool _frame_env_auto_dump = false
mut bool _frame_env_replay_silent = false

@inline
fn _sync_frame_env() {
   def int gen=ui_profile.env_generation()
   if gen==_frame_env_gen { return }
   _frame_env_replay=ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY")
   _frame_env_headless=ui_profile.env_truthy_cached("NY_UI_HEADLESS")
   _frame_env_allow_headless=ui_profile.env_truthy_cached("NYTRIX_VK_ALLOW_HEADLESS")
   _frame_env_trace=ui_profile.gfx_frame_trace_enabled()
   _frame_env_log=ui_profile.env_truthy_cached("NY_UI_FRAME_LOG")
   _frame_env_index=ui_profile.env_truthy_cached("NY_FRAME_INDEX_LOG")
   _frame_env_esc_close=ui_profile.env_present_cached("NY_GFX_ESC_CLOSE")
   _frame_env_log_input=ui_profile.env_truthy_cached("NY_UI_FRAME_LOG_INPUT")
   _frame_env_log_stats=ui_profile.env_truthy_cached("NY_UI_FRAME_LOG_STATS")
   _frame_env_soft_cursor=ui_profile.env_truthy_cached("NY_WIN_SOFTWARE_CURSOR")
   _frame_env_auto_dump=ui_profile.env_truthy_cached("NYTRIX_AUTO_DUMP")
   _frame_env_replay_silent=ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY_SILENT")
   _frame_env_gen=gen
}

fn begin_drawing() bool {
   "Begins a new drawing frame, clearing states."
   if !_active_win { return false }
   if ui_profile.render_introspect_enabled() && !ui_profile.render_introspect_runtime_loop() {
      _introspect_begin_ns = ticks()
   }
   _sync_frame_env()
   def bool replay=_frame_env_replay
   if replay {
      lib_uiw.replay_window_frame(_active_win)
   }
   #windows { _sync_win32_native_cursor() }
   _shape_scratch_used = 0
   _ensure_scissor_stack()
   if _scissor_stack.len > 0 { _scissor_stack = [] }
   if _backend == BACKEND_MOCK { _cpu_sync_scissor() }
   if _backend == BACKEND_GL { lib_glr.reset_scissor_rect() }
   elif _backend == BACKEND_VK { lib_vkr.reset_scissor_rect() }
   if _backend != BACKEND_MOCK && _frame_env_esc_close { if lib_uiw.key_down(_active_win, ui_consts.KEY_ESCAPE) || lib_uiw.key_down(_active_win, 0xFF1B) { lib_uiw.set_should_close(_active_win, true) } }
   def now = ticks()
   if _manual_clock {
      _current_frame_time = _manual_dt_sec
      _frame_time_accum = _manual_time_sec
   } elif replay {
      _current_frame_time = float(ui_profile.env_int_cached("NYTRIX_FIXTURE_FRAME_MS", 16, 1, 1000)) / 1000.0
   } else {
      _current_frame_time = (now - _last_frame_time) / 1000000000.0
   }
   _last_frame_time = now
   if !_manual_clock { _frame_time_accum += _current_frame_time }
   if _backend == BACKEND_VK {
      if _frame_env_trace { ui_profile.print_text("[gfx] begin_drawing vk begin_frame enter") }
      def bool headless = _frame_env_headless
      if !headless { _sync_vk_framebuffer_to_window(false) }
      lib_vkr.set_frame_time_sec(_frame_time_accum)
      mut vk_begin_ok = false
      mut vk_begin_try = 0
      while vk_begin_try < 4 && !vk_begin_ok {
         try {
            vk_begin_ok = lib_vkr.begin_frame()
         } catch err {
            ui_profile.eprint_text("[gfx:vulkan:panic] stage=" + lib_vkr.debug_stage() + " err=" + repr(err))
            panic(err)
         }
         if !vk_begin_ok {
            lib_uiw.poll_events()
            _sync_vk_framebuffer_to_window(headless)
            if vk_begin_try < 3 { msleep(1) }
         }
         vk_begin_try += 1
      }
      if !vk_begin_ok { return false }
      if _frame_env_trace { ui_profile.print_text("[gfx] begin_drawing vk begin_frame ok") }
      lib_vkr.set_unlit(true)
      if headless && _frame_env_allow_headless { return true }
      def scw, sch = int(lib_vkr.get_swapchain_width()), int(lib_vkr.get_swapchain_height())
      if scw > 0 && sch > 0 {
         if scw != int(_active_win.get("w", 0)) || sch != int(_active_win.get("h", 0)) {
            _active_win["w"] = scw
            _active_win["h"] = sch
            lib_uiw._save_win(_active_win)
            set_win_size(scw, sch)
         } else {
            _last_win_w, _last_win_h = float(scw), float(sch)
         }
      }
      return true
   }
   if _backend == BACKEND_GL {
      def fresh = lib_uiw.get_win(_active_win)
      if is_dict(fresh) && fresh.contains("handle") { _active_win = fresh }
      mut w = int(_active_win.get("w", 0))
      mut h = int(_active_win.get("h", 0))
      ;; The stored window size can still be the requested size after the
      ;; window manager constrains or resizes the client. Use the live pixel
      ;; framebuffer dimensions for GL viewport and 2D projection each frame.
      def fbsz = ui_backend.get_framebuffer_size(_active_win)
      def fbw, fbh = int(fbsz.get(0, 0)), int(fbsz.get(1, 0))
      if fbw <= 0 || fbh <= 0 {
         def live_size = ui_backend.get_size(_active_win)
         def live_w, live_h = int(live_size.get(0, 0)), int(live_size.get(1, 0))
         if live_w > 0 && live_h > 0 { w, h = live_w, live_h }
      }
      if fbw > 0 && fbh > 0 {
         w, h = fbw, fbh
      } elif w <= 0 || h <= 0 {
         def sz = ui_backend.get_size(_active_win)
         w, h = int(sz.get(0, 0)), int(sz.get(1, 0))
      }
      if w > 0 && h > 0 {
         _last_win_w, _last_win_h = float(w), float(h)
      }
      return lib_glr.begin_frame(_active_win, w, h)
   }
   if _backend == BACKEND_MOCK {
      def fresh = lib_uiw.get_win(_active_win)
      if is_dict(fresh) && fresh.contains("handle") { _active_win = fresh }
      def size = lib_uiw.size(_active_win)
      def w, h = int(size.get(0, 0)), int(size.get(1, 0))
      if w > 0 && h > 0 { set_win_size(w, h) }
      if !_cpu_ensure_surface() { return false }
   }
   true
}

fn begin_frame() bool {
   "Begins a new drawing frame."
   return begin_drawing()
}

fn begin_frame_clear(any color=BLACK) bool {
   "Begins a new frame and clears the background with the specified color."
   set_clear_color(color)
   if begin_drawing() {
      clear_background(color)
      return true
   }
   false
}

fn _tty_pump_input(dict win) bool {
   "Releases last frame's terminal keys and presses the newly typed ones."
   mut i = 0
   while i < _tty_held_keys.len {
      lib_uiw.push_event(win, lib_uiw.EVENT_KEY_RELEASED, {"key": int(_tty_held_keys.get(i, 0)), "mod": 0})
      i += 1
   }
   win["pressed_keys"] = dict(32)
   win["last_key_states"] = is_dict(win.get("key_states", 0)) ? clone(win.get("key_states", 0)) : dict(32)
   _tty_held_keys = []
   def keys = render_tty.read_keys()
   i = 0
   while i < keys.len {
      def k = int(keys.get(i, 0))
      if k == render_tty.KEY_QUIT {
         lib_uiw.push_event(win, lib_uiw.EVENT_QUIT, 0)
      } else {
         lib_uiw.push_event(win, lib_uiw.EVENT_KEY_PRESSED, {"key": k, "mod": 0})
         _tty_held_keys = _tty_held_keys.append(k)
      }
      i += 1
   }
   true
}

fn _tty_present_frame() bool {
   def frame = read_framebuffer()
   if !is_dict(frame) { return false }
   def ok = render_tty.present_rgba(frame)
   def ptr data = __ffi_untag_ptr(frame.get("data", 0))
   if data { free(data) }
   ok
}

mut int _frame_log_last_ns = 0
mut int _frame_log_count = 0

;; NY_UI_FRAME_LOG=1 prints one line per presented frame with the time since
;; the previous one and the window size, for resize and stall measurements.
fn _frame_log() bool {
   if _frame_env_index { print("FIDX " + to_str(_frame_log_count)) }
   if !_frame_env_log { return false }
   def now = ticks()
   def ms = _frame_log_last_ns > 0 ? float(now - _frame_log_last_ns) / 1000000.0 : 0.0
   _frame_log_last_ns = now
   mut w, h = 0, 0
   if _active_win && is_dict(_active_win) {
      if _active_win.get("_mock", false) {
         w = int(_active_win.get("w", 0))
         h = int(_active_win.get("h", 0))
      } else {
         def sz = lib_uiw.size(lib_uiw.get_win(_active_win))
         w = int(sz.get(0, 0))
         h = int(sz.get(1, 0))
      }
   }
   print("NYTRIX_UI_FRAMETIME frame=" + to_str(_frame_log_count) + " ms=" + to_str(ms) +
      " size=" + to_str(w) + "x" + to_str(h) + " backend=" + to_str(_backend))
   if _frame_env_log_input {
      def int observed = lib_uiw.take_frame_input_ns(_active_win)
      if observed > 0 && now >= observed {
         print("NYTRIX_UI_INPUTFRAME frame="+to_str(_frame_log_count)+" ms="+to_str(float(now-observed)/1000000.0))
      }
   }
   if _frame_env_log_stats {
      def counters=renderer_frame_stats()
      print("NYTRIX_UI_FRAMESTATS frame="+to_str(_frame_log_count)+" draws="+to_str(counters.get("draws",0))+
         " vertices="+to_str(counters.get("submitted_vertices",0))+" flushes="+to_str(counters.get("flushes",0))+
         " renderer_cpu_ms="+to_str(counters.get("cpu_ms",0.0)))
   }
   true
}

fn _introspect_after_frame(bool ok) {
   if !ok || !ui_profile.render_introspect_enabled() || ui_profile.render_introspect_runtime_loop() { return }
   def now = ticks()
   def draw_ns = _introspect_begin_ns > 0 && now >= _introspect_begin_ns ? now - _introspect_begin_ns : 0
   _introspect_begin_ns = 0
   if _introspect_last_end_ns > 0 && now >= _introspect_last_end_ns {
      _introspect_win_frames += 1
      _introspect_win_ns += now - _introspect_last_end_ns
      _introspect_win_draw_ns += draw_ns
   }
   _introspect_last_end_ns = now
   _introspect_total_frames += 1
   def every = ui_profile.env_int_cached("NY_RENDER_INTROSPECT_EVERY", 60, 1, 1000000)
   if _introspect_win_frames < every { return }
   def n = _introspect_win_frames
   def avg_fr = float(_introspect_win_ns) / float(n) / 1000000.0
   def avg_dr = float(_introspect_win_draw_ns) / float(n) / 1000000.0
   def fps_est = avg_fr > 0.0001 ? 1000.0 / avg_fr : 0.0
   def avg_up = max(0.0, avg_fr - avg_dr)
   mut dict rs = renderer_frame_stats()
   if !rs.contains("vsync") { rs["vsync"] = _introspect_vsync_requested }
   if !rs.contains("msaa") { rs["msaa"] = int(rs.get("samples", 0)) }
   ui_profile.render_introspect_report(_introspect_total_frames, n, fps_est, avg_fr, avg_up, avg_dr, 0.0, 0.0, 0.0, 0.0, 0.0, rs)
   _introspect_win_frames = 0
   _introspect_win_ns = 0
   _introspect_win_draw_ns = 0
}

fn end_frame() bool {
   "Finalizes and presents the current frame."
   _sync_frame_env()
   def str diagnostic_capture=_frame_env_log ? ui_profile.env_trim_cached("NY_UI_FRAME_LOG_CAPTURE") : ""
   def bool take_diagnostic=diagnostic_capture.len>0 && _frame_log_count+1==ui_profile.env_int_cached("NY_UI_FRAME_LOG_CAPTURE_FRAME",30,1,1000000)
   if take_diagnostic { _=request_frame_capture() }
   def ok = end_drawing()
   if ok {
      _frame_log_count += 1
      _sync_frame_env()
      if _frame_env_log || _frame_env_index { _frame_log() }
      _introspect_after_frame(true)
   }
   if ok && take_diagnostic { print("NYTRIX_UI_CAPTURE",snapshot(diagnostic_capture),diagnostic_capture) }
   if ok && _tty_mode && render_tty.active() { _tty_present_frame() }
   if ok && _frame_env_replay {
      _replay_rendered_frames += 1
      def replay_win = lib_uiw.get_win(_active_win)
      def replay_size = lib_uiw.size(replay_win)
      def replay_mouse = lib_uiw.mouse_pos(replay_win)
      if !_frame_env_replay_silent {
         print("NYTRIX_UI_STATE frame=" + to_str(_replay_rendered_frames) +
            " size=" + to_str(replay_size.get(0, 0)) + "x" + to_str(replay_size.get(1, 0)) +
            " mouse=" + to_str(replay_mouse.get(0, 0)) + "," + to_str(replay_mouse.get(1, 0)))
         ;; NYTRIX_UI_REPLAY_HASH=0 keeps replayed GPU frames free of the
         ;; framebuffer readback when only frame timing is being measured.
         def hash_line = ui_profile.env_lower_cached("NYTRIX_UI_REPLAY_HASH") == "0" ? ""
         : ui_profile.framebuffer_hash_line()
         if hash_line.len > 0 {
            print("NYTRIX_UI_FRAMEHASH frame=" + to_str(_replay_rendered_frames) + " " + hash_line)
         }
      }
      lib_uiw.replay_advance_frame()
   }
   ;; Stop-the-world GC is off by default in 3D rendering (opt-in via
   ;; NY_RENDER_GC=1, NYTRIX_HEAP_COLLECT=1, or NYTRIX_HEAP_COLLECT_TRACE).
   ;; Keeping it off eliminates userfaultfd write-protect faults, GC worker
   ;; threads, and SIGRTMIN+6 pauses freezing frame pacing and audio.
   ;; A session that keeps growing arms it instead of running out of memory.
   if _render_gc_enabled() || _memory_pressure() { frameheap.finish() }
   return ok
}

mut int _pressure_frame=0
mut int _pressure_last= -1
mut int _pressure_grown=0
mut bool _pressure_armed=false
mut int _pressure_limit=512
mut int _pressure_spikes=0

fn set_collect_growth(int mb) {
   "How far private memory may creep up, in MB, before unused values are collected. 0 never collects."
   _pressure_limit=mb
}

fn track_transient_load() bool {
   "Begin tracking before a temporary world allocates its importer graph."
   if _render_gc_enabled() || _pressure_armed { return true }
   if _pressure_frame<0 || ui_profile.env_int_cached("NY_RENDER_GC_GROWTH_MB",_pressure_limit,0,1048576)==0 { return false }
   _pressure_armed=__heap_collect(4)==1
   if !_pressure_armed { _pressure_frame= -1 }
   _pressure_armed
}

fn _memory_pressure() bool {
   "Whether collection was armed by growth: NY_RENDER_GC_GROWTH_MB (or set_collect_growth, 0 never) of steady private memory growth. Loading does not count."
   if _pressure_armed { return true }
   if _pressure_frame<0 { return false }
   _pressure_frame+=1
   if _pressure_frame%60!=0 { return false }
   def int allowed=ui_profile.env_int_cached("NY_RENDER_GC_GROWTH_MB",_pressure_limit,0,1048576)
   if allowed==0 { return false }
   def int used=(int(__heap_collect(20))-int(__heap_collect(25)))/1024
   def int step=_pressure_last<0 ? 0 : used-_pressure_last
   _pressure_last=used
   ;; Isolated jumps are asset loads. Repeated jumps can be a leaking
   ;; scene, so charge growth after the first sample in a run.
   if step>=32 { _pressure_spikes+=1 } else { _pressure_spikes=0 }
   if _pressure_spikes!=1 { _pressure_grown=max(0,_pressure_grown+step) }
   if _pressure_grown<allowed { return false }
   _pressure_armed=__heap_collect(4)==1
   if _pressure_armed { print("[render] memory grew "+to_str(_pressure_grown)+" MB: collection is on") }
   ;; Turned off by the environment: stop asking.
   if !_pressure_armed { _pressure_frame= -1 }
   _pressure_armed
}

mut int _render_gc_opt = -1

fn _render_gc_enabled() bool {
   if _render_gc_opt >= 0 { return _render_gc_opt == 1 }
   def str rg = ui_profile.env_lower_cached("NY_RENDER_GC")
   def str hc = ui_profile.env_lower_cached("NYTRIX_HEAP_COLLECT")
   def str gc = ui_profile.env_lower_cached("NYTRIX_GC")
   if rg == "0" || rg == "false" || rg == "off" || rg == "no" || hc == "0" || hc == "false" || hc == "off" || hc == "no" {
      _render_gc_opt = 0
      _pressure_frame= -1
      return false
   }
   def str tr = ui_profile.env_lower_cached("NYTRIX_HEAP_COLLECT_TRACE")
   if rg == "1" || rg == "true" || rg == "on" || rg == "yes" || hc == "1" || hc == "true" || hc == "on" || hc == "yes" || hc == "experimental" || gc == "1" || gc == "true" || gc == "on" || gc == "yes" || (tr.len > 0 && tr != "0") {
      ;; NY_RENDER_GC alone reaches only this module: start recording here.
      _render_gc_opt = __heap_collect(4) == 1 ? 1 : 0
      return _render_gc_opt == 1
   }
   _render_gc_opt = 0
   false
}

fn _draw_win32_software_cursor() bool {
   #windows {
      if !_active_win || !_frame_env_soft_cursor { return false }
      if lib_uiw.backend() != "win32" { return false }
      def win = lib_uiw.get_win(_active_win)
      if !win { return false }
      def mode = win.get("cursor_mode", lib_uiw.CURSOR_NORMAL)
      if mode == lib_uiw.CURSOR_HIDDEN || mode == lib_uiw.CURSOR_DISABLED { return false }
      lib_uiw.sync_cursor(win, mode)
      def pos = ui_backend.get_cursor_pos(win)
      def x = float(pos.get(0, 0.0))
      def y = float(pos.get(1, 0.0))
      def sz = lib_uiw.size(win)
      if x < 0.0 || y < 0.0 || x > float(sz.get(0, 0)) || y > float(sz.get(1, 0)) { return false }
      draw_triangle([x, y, 0.0], [x, y + 22.0, 0.0], [x + 14.0, y + 14.0, 0.0], BLACK)
      draw_triangle([x + 2.0, y + 3.0, 0.0], [x + 2.0, y + 17.0, 0.0], [x + 10.0, y + 13.0, 0.0], WHITE)
      draw_line_2d(x + 8.0, y + 13.0, x + 14.0, y + 23.0, BLACK, 4.0)
      draw_line_2d(x + 8.0, y + 13.0, x + 14.0, y + 23.0, WHITE, 2.0)
      return true
   }
   #else {
      return false
   }
   #endif
}

fn end_drawing() bool {
   "Finalizes a drawing frame and swaps buffers."
   if !_active_win { return false }
   if _backend == BACKEND_VK {
      #windows { _draw_win32_software_cursor() }
      _sync_frame_env()
      if _frame_env_trace { ui_profile.print_text("[gfx] end_drawing vk enter") }
      def ok = lib_vkr.end_frame()
      if _frame_env_trace { ui_profile.print_text("[gfx] end_drawing vk exit ok=" + to_str(ok)) }
      if ok { _show_pending_after_first_frame() }
      return ok
   }
   if _backend == BACKEND_GL {
      #windows { _draw_win32_software_cursor() }
      if _gl_capture_pending || _frame_env_auto_dump {
         if ui_profile.env_truthy_cached("NY_GL_CAPTURE_TRACE") {
            def s = lib_glr.frame_stats()
            _gl_capture_trace("end before-read current_draws=" + to_str(s.get("current_draws", 0)) + " current_dynamic=" + to_str(s.get("current_dynamic_draws", 0)) + " current_static=" + to_str(s.get("current_static_draws", 0)))
         }
         def fb = lib_glr.read_framebuffer()
         _gl_store_capture(fb)
      }
      def ok = lib_glr.end_frame()
      if ok { _show_pending_after_first_frame() }
      return ok
   }
   if _backend == BACKEND_MOCK && _is_web() && _cpu_buf != 0 && _cpu_w > 0 && _cpu_h > 0 {
      __web_present_rgba(_cpu_buf, _cpu_w, _cpu_h)
   }
   _show_pending_after_first_frame()
   true
}

mut bool _web_unlit=false

fn begin_mode_3d(any camera) bool {
   "Enters 3D rendering mode using the specified camera."
   if !_active_win { return false }
   _ortho2d_active = false
   if _is_web() {
      def cpos = is_dict(camera) ? camera.get("pos", [0.0, 0.0, 0.0]) : camera.get(0, [0.0, 0.0, 0.0])
      _web_unlit=false
      _web_gl_begin_mode_3d(_camera_vec3_component(cpos, 0), _camera_vec3_component(cpos, 1), _camera_vec3_component(cpos, 2))
      _web_sun(web_lighting.azimuth,web_lighting.elevation,web_lighting.shadows ? web_lighting.sun_diameter : -1.0,
         web_lighting.sun_blocked ? 0.0 : web_lighting.intensity)
   }
   if _backend == BACKEND_VK {
      lib_vkr.set_unlit(false)
      lib_vkr.set_mask(0)
   } elif _backend == BACKEND_GL {
      lib_glr.set_unlit(false)
   }
   if is_dict(camera) && camera.contains("view_projection") {
      def pos=camera.get("pos",[0.0,0.0,0.0])
      _send_vk_cam_pos(_camera_vec3_component(pos,0),_camera_vec3_component(pos,1),_camera_vec3_component(pos,2))
      return set_view_proj(camera["view_projection"])
   }
   set_camera(camera)
   true
}

fn set_projection(any mat) bool {
   "Sets the active projection matrix."
   _ortho2d_active = false
   _proj_matrix = mat
   _sync_combined_vp()
   true
}

fn set_view(any mat) bool {
   "Sets the active view matrix."
   _view_matrix = mat
   _sync_combined_vp()
   true
}

fn _send_vk_cam_pos(f64 x, f64 y, f64 z) bool {
   if _backend != BACKEND_VK { return false }
   def nx, ny = float(x), float(y)
   def nz = float(z)
   if _vk_cam_pos_valid && nx == _vk_cam_pos_x && ny == _vk_cam_pos_y && nz == _vk_cam_pos_z { return false }
   _vk_cam_pos_x, _vk_cam_pos_y = nx, ny
   _vk_cam_pos_z = nz
   _vk_cam_pos_valid = true
   lib_vkr.set_cam_pos(nx, ny, nz)
   true
}

fn _camera_vec3_component(any v, int component) f64 {
   "Reads a plain list, tagged vec3, or x/y/z dictionary component."
   if (is_list(v) || is_tuple(v)) && v.len == 5 && is_int(v[0]) && is_int(v[1]) && v[0] == 1 && v[1] == 3 {
      return float(v[2 + component])
   }
   if is_dict(v) {
      if component == 0 { return float(v.get("x", 0.0)) }
      if component == 1 { return float(v.get("y", 0.0)) }
      if component == 2 { return float(v.get("z", 0.0)) }
      return 0.0
   }
   float(v.get(component, 0.0))
}

fn _camera_fov(any cam) f64 {
   if is_dict(cam) { return float(cam.get("fovy", _proj_fov)) }
   float(cam.get(3, _proj_fov))
}

fn set_camera(any cam) bool {
   "Sets both view and projection from a camera object."
   if !cam { return false }
   _ensure_matrix_scratch()
   _ortho2d_active = false
   if _active_win {
      mut live_w, live_h = 0, 0
      if _backend == BACKEND_VK {
         live_w, live_h = int(lib_vkr.get_swapchain_width()), int(lib_vkr.get_swapchain_height())
      } else {
         def live_sz = get_framebuffer_size()
         live_w, live_h = int(live_sz.get(0, 0)), int(live_sz.get(1, 0))
      }
      if live_w > 0 && live_h > 0 { set_win_size(live_w, live_h) }
   }
   ;; Accept both camera representations exported by this module: the compact
   ;; facade list and the named dictionary from core.os.render.viewer.graphics.scene.camera.
   def pos = is_dict(cam) ? cam.get("pos", [0.0, 0.0, 0.0]) : cam.get(0, [0.0, 0.0, 0.0])
   _send_vk_cam_pos(_camera_vec3_component(pos, 0), _camera_vec3_component(pos, 1), _camera_vec3_component(pos, 2))
   def target = is_dict(cam) ? cam.get("target", [0.0, 0.0, -1.0]) : cam.get(1, [0.0, 0.0, -1.0])
   def up = is_dict(cam) ? cam.get("up", [0.0, 1.0, 0.0]) : cam.get(2, [0.0, 1.0, 0.0])
   ;; Decode vector wrappers once at the API boundary.  Passing mixed tagged
   ;; and plain vectors into the generic adapter made explicit targets diverge
   ;; from yaw/pitch cameras despite representing the same pose.
   mat4_look_at_into_xyz(
      _camera_vec3_component(pos, 0), _camera_vec3_component(pos, 1), _camera_vec3_component(pos, 2),
      _camera_vec3_component(target, 0), _camera_vec3_component(target, 1), _camera_vec3_component(target, 2),
      _camera_vec3_component(up, 0), _camera_vec3_component(up, 1), _camera_vec3_component(up, 2),
      _scratch_view)
   _view_matrix = _scratch_view
   def f64 fovy = _camera_fov(cam)
   mut f64 aspect = 1.0
   if _last_win_h > 0.0 { aspect = _last_win_w / _last_win_h }
   if _scene_proj_mode == 1 {
      def z = _proj_zoom
      mat4_ortho_into(-z * aspect, z * aspect, -z, z, -1000.0, 1000.0, _scratch_proj)
   } else {
      mat4_perspective_into(fovy * PI / 180.0, aspect, 0.1, 1000.0, _scratch_proj)
   }
   _proj_matrix = _scratch_proj
   _sync_combined_vp()
   true
}

fn set_win_size(int w, int h) bool {
   "Updates cached window size used for projection calculations."
   if w > 0 { _last_win_w = float(w) }
   if h > 0 { _last_win_h = float(h) }
   if _backend == BACKEND_VK && w > 0 && h > 0 { if int(lib_vkr.get_swapchain_width()) != int(w) || int(lib_vkr.get_swapchain_height()) != int(h) { lib_vkr.notify_window_resize(int(w), int(h)) } }
   elif _backend == BACKEND_GL && w > 0 && h > 0 {
      if int(lib_glr.get_swapchain_width()) != int(w) || int(lib_glr.get_swapchain_height()) != int(h) {
         lib_glr.notify_window_resize(int(w), int(h))
      }
   }
   true
}

fn set_projection_mode(int mode) bool {
   "Sets the active 3D scene projection mode: 0 for Perspective, 1 for Orthographic."
   _scene_proj_mode = mode
   true
}

fn set_ortho_zoom(f64 zoom) bool {
   "Sets the zoom level for orthographic projection."
   _proj_zoom = float(zoom)
   true
}

fn _sync_combined_vp() bool {
   _planes_ready=false
   if !_proj_matrix { _proj_matrix = _scratch_proj }
   if !_view_matrix { _view_matrix = _scratch_view }
   mat4_mul_into(_proj_matrix, _view_matrix, _scratch_mvp)
   _mvp_matrix = _scratch_mvp
   if _is_web() { return _web_matrix(_scratch_mvp,0) }
   if _backend == BACKEND_VK { lib_vkr.set_mvp(_scratch_mvp) }
   elif _backend == BACKEND_GL { lib_glr.set_mvp(_scratch_mvp) }
   true
}

fn end_mode_3d() bool {
   "Exits 3D rendering mode, restoring the 2D default projection."
   if _is_web() { _web_gl_end_mode_3d() }
   _proj_matrix = nil
   _view_matrix = nil
   _planes_ready=false
   _mvp_matrix = nil
   _line_view_proj = nil
   if _backend == BACKEND_VK {
      lib_vkr._update_default_mvp(_active_win)
      _reset_material_state()
      lib_vkr.set_unlit(true)
   } elif _backend == BACKEND_GL {
      _reset_material_state()
      lib_glr.set_ortho(0.0, _last_win_w, _last_win_h, 0.0, -1.0, 1.0)
      lib_glr.set_model_matrix(_scratch_ident)
      lib_glr.set_unlit(true)
   }
   true
}

fn clear_background(any color=BLACK) bool {
   "Fills the background with the specified color."
   if _backend == BACKEND_VK {
      lib_vkr.clear(_color_at(color, 0, 0.0), _color_at(color, 1, 0.0),
         _color_at(color, 2, 0.0), _color_at(color, 3, 1.0))
   } elif _backend == BACKEND_GL {
      lib_glr.clear(_color_at(color, 0, 0.0), _color_at(color, 1, 0.0),
         _color_at(color, 2, 0.0), _color_at(color, 3, 1.0))
   } elif _backend == BACKEND_MOCK {
      _cpu_clear(_cpu_pack_color(
            _color_at(color, 0, 0.0),
            _color_at(color, 1, 0.0),
            _color_at(color, 2, 0.0),
            _color_at(color, 3, 1.0)
         ))
   }
   true
}

fn get_frame_time() f64 {
   "Returns the duration of the last frame in seconds."
   if _manual_clock { return _manual_dt_sec }
   if ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") {
      return float(ui_profile.env_int_cached("NYTRIX_FIXTURE_FRAME_MS", 16, 1, 1000)) / 1000.0
   }
   _current_frame_time
}

fn get_delta_time() f64 {
   "Returns the duration of the last frame in seconds."
   if _manual_clock { return _manual_dt_sec }
   if ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") {
      return float(ui_profile.env_int_cached("NYTRIX_FIXTURE_FRAME_MS", 16, 1, 1000)) / 1000.0
   }
   _current_frame_time
}

fn get_time() f64 {
   "Returns the total elapsed time in seconds since library initialization."
   if _manual_clock { return _manual_time_sec }
   if ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") {
      return float(_replay_rendered_frames) * float(ui_profile.env_int_cached("NYTRIX_FIXTURE_FRAME_MS", 16, 1, 1000)) / 1000.0
   }
   if _start_time_sec == 0.0 { _start_time_sec = ostime.time() }
   ostime.time() - _start_time_sec
}

fn _renderer_frame_stats_pack(
   dict stats,
   int draws=0,
   int dynamic_draws=0,
   int static_draws=0,
   int indexed_draws=0,
   int flushes=0,
   int pipeline_binds=0,
   int descriptor_binds=0,
   int submitted_vertices=0,
   int begin_us=0,
   int syncpc_us=0,
   int flush_us=0,
   int end_us=0
)  dict {
   dict_merge(stats, {
         "draws": draws,
         "dynamic_draws": dynamic_draws,
         "static_draws": static_draws,
         "indexed_draws": indexed_draws,
         "flushes": flushes,
         "pipeline_binds": pipeline_binds,
         "descriptor_binds": descriptor_binds,
         "submitted_vertices": submitted_vertices,
         "begin_ms": float(begin_us) / 1000.0,
         "syncpc_ms": float(syncpc_us) / 1000.0,
         "flush_ms": float(flush_us) / 1000.0,
         "end_ms": float(end_us) / 1000.0,
         "cpu_ms": float(begin_us + end_us) / 1000.0,
      })
}

fn renderer_frame_stats() dict {
   "Returns the most recent renderer counters for the active backend."
   mut stats = {"backend": get_active_backend_name()}
   if _backend == BACKEND_VK {
      return dict_merge(stats, lib_vkr.frame_stats())
   }
   if _backend == BACKEND_GL {
      return dict_merge(stats, lib_glr.frame_stats())
   }
   _renderer_frame_stats_pack(stats)
}

comptime template _vk_only_void0(name, doc, call_fn){
   fn ${name}() {
      doc
      if _backend == BACKEND_VK { call_fn() }
   }
}

comptime template _vk_only_void1(name, doc, call_fn){
   fn ${name}(arg0) {
      doc
      if _backend == BACKEND_VK { call_fn(arg0) }
   }
}

comptime template _vk_only_void3(name, doc, call_fn){
   fn ${name}(arg0, arg1, arg2) {
      doc
      if _backend == BACKEND_VK { call_fn(arg0, arg1, arg2) }
   }
}

fn _cpu_edge_owns(f64 ex, f64 ey) bool {
   ;; Top-left rule: a pixel centre exactly on an edge belongs to the triangle
   ;; only for top and left edges, so triangles sharing an edge never both
   ;; shade it (which would double the alpha along every seam).
   ey > 0.0 || (ey == 0.0 && ex < 0.0)
}

fn _cpu_draw_vertices(ptr p, int count) bool {
   "Software path for raw vertex streams on the mock renderer: screen-space triangles with interpolated vertex colors, alpha blended. Textures are not sampled."
   if !_cpu_ensure_surface() { return false }
   mut int t = 0
   def int tris = count / 3
   while t < tris {
      def int o0 = t * 3 * VERTEX_STRIDE
      def int o1 = o0 + VERTEX_STRIDE
      def int o2 = o1 + VERTEX_STRIDE
      mut f64 x0, y0 = float(load32_f32(p, o0 + OFF_X)), float(load32_f32(p, o0 + OFF_Y))
      mut f64 x1, y1 = float(load32_f32(p, o1 + OFF_X)), float(load32_f32(p, o1 + OFF_Y))
      mut f64 x2, y2 = float(load32_f32(p, o2 + OFF_X)), float(load32_f32(p, o2 + OFF_Y))
      mut int c0, c1 = load32(p, o0 + OFF_C), load32(p, o1 + OFF_C)
      mut int c2 = load32(p, o2 + OFF_C)
      mut f64 area = (x1 - x0) * (y2 - y0) - (x2 - x0) * (y1 - y0)
      if area < 0.0 {
         ;; Same triangle, opposite winding: swap two corners.
         def f64 tx, ty = x1, y1
         x1, y1 = x2, y2
         x2, y2 = tx, ty
         def int tc = c1
         c1 = c2
         c2 = tc
         area = 0.0 - area
      }
      if area > 0.000001 {
         mut f64 fx0, fx1 = x0 < x1 ? x0 : x1, x0 > x1 ? x0 : x1
         if x2 < fx0 { fx0 = x2 }
         if x2 > fx1 { fx1 = x2 }
         mut f64 fy0, fy1 = y0 < y1 ? y0 : y1, y0 > y1 ? y0 : y1
         if y2 < fy0 { fy0 = y2 }
         if y2 > fy1 { fy1 = y2 }
         mut int min_x, max_x = int(fx0), int(fx1) + 1
         mut int min_y, max_y = int(fy0), int(fy1) + 1
         if min_x < 0 { min_x = 0 }
         if min_y < 0 { min_y = 0 }
         if max_x > _cpu_w { max_x = _cpu_w }
         if max_y > _cpu_h { max_y = _cpu_h }
         def bool own0 = _cpu_edge_owns(x2 - x1, y2 - y1)
         def bool own1 = _cpu_edge_owns(x0 - x2, y0 - y2)
         def bool own2 = _cpu_edge_owns(x1 - x0, y1 - y0)
         def f64 inv = 1.0 / area
         def f64 r0, g0 = float(c0 & 255) / 255.0, float((c0 >> 8) & 255) / 255.0
         def f64 b0, a0 = float((c0 >> 16) & 255) / 255.0, float((c0 >> 24) & 255) / 255.0
         def f64 r1, g1 = float(c1 & 255) / 255.0, float((c1 >> 8) & 255) / 255.0
         def f64 b1, a1 = float((c1 >> 16) & 255) / 255.0, float((c1 >> 24) & 255) / 255.0
         def f64 r2, g2 = float(c2 & 255) / 255.0, float((c2 >> 8) & 255) / 255.0
         def f64 b2, a2 = float((c2 >> 16) & 255) / 255.0, float((c2 >> 24) & 255) / 255.0
         mut int py = min_y
         while py < max_y {
            def f64 sy = float(py) + 0.5
            mut int px = min_x
            while px < max_x {
               def f64 sx = float(px) + 0.5
               def f64 w0 = (x2 - x1) * (sy - y1) - (y2 - y1) * (sx - x1)
               def f64 w1 = (x0 - x2) * (sy - y2) - (y0 - y2) * (sx - x2)
               def f64 w2 = (x1 - x0) * (sy - y0) - (y1 - y0) * (sx - x0)
               if (w0 > 0.0 || (w0 == 0.0 && own0)) && (w1 > 0.0 || (w1 == 0.0 && own1)) && (w2 > 0.0 || (w2 == 0.0 && own2)) {
                  def f64 k0, k1 = w0 * inv, w1 * inv
                  def f64 k2 = w2 * inv
                  _cpu_blend(px, py, r0 * k0 + r1 * k1 + r2 * k2, g0 * k0 + g1 * k1 + g2 * k2, b0 * k0 + b1 * k1 + b2 * k2, a0 * k0 + a1 * k1 + a2 * k2)
               }
               px += 1
            }
            py += 1
         }
      }
      t += 1
   }
   true
}

fn draw_vertices(ptr p, int count, int tex_id=-1) bool {
   "Fast-path: submits a raw vertex buffer for drawing."
   if _is_web() && tex_id<0 && _web_vertices(p,count,0) { return true }
   if _backend == BACKEND_VK { lib_vkr.draw_vertices(p, count, tex_id) return true }
   if _backend == BACKEND_GL { lib_glr.draw_vertices(p, count, tex_id) return true }
   if _backend == BACKEND_MOCK { return _cpu_draw_vertices(p, count) }
   false
}

fn block_view(bool enabled,int noise=0xffff,int info=0) {
   "Brackets the chunks of the block world. `noise` is the cloud sheet's texture, `info` the weather bits and view reach that blockLight reads."
   if _backend==BACKEND_VK { lib_vkr.block_view(enabled,noise,info) }
}

fn veil_depth() int {
   "Copies the depth of the picture so far; its texture, or -1 where that cannot be read."
   _backend==BACKEND_VK ? vk_veil.depth() : -1
}

fn smoke_warm() { "Builds the smoke pass while loading." if _backend==BACKEND_VK { _=vk_smoke.warm() } }

fn smoke_begin() int {
   "Readies the depth of the picture so far for volumetric smoke; its texture, or -1 where smoke cannot be marched."
   _backend==BACKEND_VK ? vk_smoke.begin() : -1
}

fn smoke_cloud(ptr words) bool { "Lays one smoke cloud over the picture (64 floats, see viewer/engine/world/range/smoke.ny)." _backend==BACKEND_VK && vk_smoke.cloud(words) }

fn smoke_end() { if _backend==BACKEND_VK { vk_smoke.finish() } }

fn line_view() any { "The view projection set last." _line_view_proj }

fn set_lens(f64 near,f64 far) {
   "Tells the renderer the clip planes of the projection in use, for depth that stays exact far away."
   if _backend==BACKEND_VK { lib_vkr.set_lens(near,far) }
}

fn portal_clip(bool enabled,f64 heading=0.0,f64 distance=0.0) {
   "While enabled, lit draws keep only the positive side of an upright plane (normal heading in radians from +x to +z, distance, both in world units)."
   if _backend==BACKEND_VK { lib_vkr.portal_clip(enabled,heading,distance) }
   elif _backend==BACKEND_GL { gl_lit.portal_clip(enabled,heading,distance) }
}

fn draw_part_at(dict part,list world,bool baked,any moved=0) bool {
   "Draws one scene part on its own, under the scene matrix and then `moved`."
   def mesh=part.get("mesh",0)
   if !is_dict(mesh) { return false }
   _=_scene_draw_epoch_note(world,true,baked)
   def own=_scene_part_draw_model(part,world,true,baked)
   def model=is_list(own) ? own : (baked ? mat4_identity() : world)
   set_model_matrix(is_list(moved) ? mat4_mul(moved,model) : model)
   set_unlit(part.get("unlit",false))
   draw_mesh(mesh,part.get("is_lines",false),float(part.get("width",1.0)))
}

fn draw_effect_vertices(ptr p, int count, bool opaque=false) bool {
   "Draw scene-depth-tested triangles. Only opaque geometry writes depth."
   if _is_web() && _web_vertices(p,count,opaque ? 2 : 1) { return true }
   if _backend == BACKEND_VK {
      ;; Vertex colour alone decides the look, not the last mesh drawn.
      _set_material_packed_defaults(0,-1,0xef02,-1,0x80000000,1)
      lib_vkr.set_vertex_color_mode(1)
      lib_vkr.set_unlit(true)
      lib_vkr.set_mask(0)
      if opaque { return lib_vkr.draw_vertices_raw(p,count,-1,lib_vkr._get_mesh_opaque_unlit_nocull_pipeline()) }
      return lib_vkr.draw_vertices_raw(p, count, -1, lib_vkr._get_mesh_alpha_unlit_nocull_pipeline())
   }
   if _backend == BACKEND_GL {
      if gl_shadow.collecting() { return gl_shadow.collect_effect(p,count,_model_matrix) }
      ;; Match Vulkan's unlit no-cull pipelines: depth-tested always; the
      ;; alpha mode (0xef02 = blend) turns depth writes off for smoke/sparks/decals.
      lib_glr.set_ui_material(-1,opaque ? 0xef00 : 0xef02,1)
      lib_glr.set_mesh_raster_state(true,false)
      return lib_glr.draw_vertices(p,count,-1,true)
   }
   draw_vertices(p, count, -1)
}

fn draw_effect_buffer(int buf, int count) bool {
   "draw_effect_vertices' opaque look for a GPU-resident vertex buffer (compute-written)."
   if _backend != BACKEND_VK || !buf || count <= 0 { return false }
   _set_material_packed_defaults(0,-1,0xef02,-1,0x80000000,1)
   lib_vkr.set_vertex_color_mode(1)
   lib_vkr.set_unlit(true)
   lib_vkr.set_mask(0)
   lib_vkr.draw_static_buffer_raw(buf,0,count,false,1.0,lib_vkr._get_mesh_opaque_unlit_nocull_pipeline(),false)
}

fn draw_lines_raw(ptr p, int count, f64 width=1.0) bool {
   "Fast-path: submits a raw vertex buffer for line drawing."
   if _backend == BACKEND_VK { lib_vkr.draw_lines_raw(p, count, width) return true }
   if _backend == BACKEND_GL { lib_glr.draw_lines_raw(p, count, width) return true }
   false
}

fn color_pack(f64 r, f64 g, f64 b, f64 a=1.0) int {
   "Packs RGBA floats into a native integer format for fast drawing."
   render_shared.pack_rgba_u32(r, g, b, a)
}

fn _pack_color_from(any color, f64 r=1.0, f64 g=1.0, f64 b=1.0, f64 a=1.0, bool preserve_int=false) int {
   if preserve_int && is_int(color) { return color }
   render_shared.pack_rgba_u32(_color_at(color, 0, r), _color_at(color, 1, g), _color_at(color, 2, b), _color_at(color, 3, a))
}

fn set_unlit(any enabled) bool {
   "Toggles shading for subsequent draw calls."
   if _is_web() { _web_unlit=!!enabled return true }
   if _backend == BACKEND_VK { lib_vkr.set_unlit(enabled) return true }
   if _backend == BACKEND_GL { lib_glr.set_unlit(enabled) return true }
   false
}

fn set_material(any base_color, f64 metallic, f64 roughness) bool {
   "Sets PBR material parameters for subsequent draw calls."
   if _backend == BACKEND_VK { lib_vkr.set_material(base_color, metallic, roughness) return true }
   if _backend == BACKEND_GL { lib_glr.set_material(base_color, metallic, roughness) return true }
   false
}

fn set_cam_pos(f64 x, f64 y, f64 z) bool {
   "Sets camera world-space position for PBR specular calculation."
   _send_vk_cam_pos(x, y, z)
}

fn _gl_env_levels(int tex_id) int {
   def sz=lib_glr.texture_size(tex_id)
   mut int d=max(int(sz.get(0,0)),int(sz.get(1,0)))
   mut int n=0
   while d>0 { n+=1 d=d/2 }
   n
}

fn _gl_env_linear(int tex_id) bool {
   def int fmt=lib_glr.texture_format(tex_id)
   fmt==97 || fmt==143 || fmt==144
}

fn set_env_tex(arg0) {
   "Sets the active environment/sky texture for lit shading."
   if _backend == BACKEND_VK { lib_vkr.set_env_tex(arg0) }
   elif _backend == BACKEND_GL {
      def int t=int(arg0)
      gl_inspection.set_env(t,false,t>0 ? _gl_env_levels(t) : 0,t>0 && _gl_env_linear(t))
   }
}

fn set_env_spec_tex(arg0) {
   "Sets the active specular IBL texture for lit shading."
   if _backend == BACKEND_VK { lib_vkr.set_env_spec_tex(arg0) }
   elif _backend == BACKEND_GL {
      def int t=int(arg0)
      gl_inspection.set_env(t,true,t>0 ? _gl_env_levels(t) : 0,t>0 && _gl_env_linear(t))
   }
}

fn push_vertex(
   ptr p,
   f64 x,
   f64 y,
   f64 z,
   f64 u,
   f64 v,
   any color,
   int tex_id=0,
   f64 nx=0.0,
   f64 ny=0.0,
   f64 nz=1.0
) bool {
   "Internal helper to store a vertex into a raw buffer."
   render_shared.push_vertex64(p, x, y, z, u, v, color, tex_id, nx, ny, nz)
   true
}

fn set_view_proj(any mat,bool cull_rigid=false,bool shadow=false) bool {
   "Sets the View-Projection matrix for 3D rendering. shadow marks a shadow-map view: its planes are exactly the map's raster, so static GPU parts are culled against them too."
   ;; The matrix is also kept for the screen-space line helpers (draw_line_px,
   ;; pixel_world_size); without it they had no camera and fell back to
   ;; world-width lines. It is kept apart from _mvp_matrix on purpose: that
   ;; one also switches CPU frustum culling and the mock 3D path on.
   _planes_ready=false
   rooms.off()
   _planes_shadow=shadow
   if _mat4_valid(mat) {
      _line_view_proj=mat
      if _is_web() { return _web_matrix(mat,0) }
      if cull_rigid && _backend!=BACKEND_MOCK && _gltf_frustum_cull_enabled() {
         if !_scene_planes { _scene_planes=clusters.create(1) }
         _planes_ready=_backend==BACKEND_VK ? clusters.frustum_vk(_scene_planes,mat) : clusters.frustum(_scene_planes,mat)
         if _planes_ready && !shadow { _=rooms.aim(_scene_planes) }
      }
   }
   if _backend == BACKEND_VK { lib_vkr.set_mvp(mat) return true }
   if _backend == BACKEND_GL { lib_glr.set_mvp(mat) return true }
   false
}

fn set_ortho(f64 l, f64 r, f64 b, f64 t, f64 n, f64 f) bool {
   "Sets the active projection to a standard 3D orthographic projection."
   _ortho2d_active = false
   _proj_matrix = mat4_ortho(l, r, b, t, n, f)
   _sync_combined_vp()
   true
}

fn set_ortho_2d(f64 l, f64 r, f64 b, f64 t) bool {
   "Sets the active projection to a Y-down orthographic projection for 2D(resets view/model)."
   mut bb, tt = b, t
   if bb < tt { def tmp = bb bb = tt tt = tmp }
   if !_last_ortho2d_valid
   || l != _last_ortho2d_l
   || r != _last_ortho2d_r
   || bb != _last_ortho2d_b
   || tt != _last_ortho2d_t{
      _scratch_proj = mat4_ortho(l, r, bb, tt, -1.0, 1.0)
      _last_ortho2d_l = l
      _last_ortho2d_r = r
      _last_ortho2d_b = bb
      _last_ortho2d_t = tt
      _last_ortho2d_valid = true
   }
   _proj_matrix = _scratch_proj
   _view_matrix = _scratch_ident
   set_model_matrix(_scratch_ident)
   set_unlit(true)
   _ortho2d_active = true
   if _backend == BACKEND_VK {
      lib_vkr.set_ortho(l, r, bb, tt, -1.0, 1.0)
   } elif _backend == BACKEND_GL {
      lib_glr.set_ortho(l, r, bb, tt, -1.0, 1.0)
   } else {
      _sync_combined_vp()
   }
   true
}

fn set_perspective(f64 fovy_deg, f64 aspect, f64 near, f64 far) bool {
   "Sets the active projection to 3D perspective(fovy in degrees)."
   _ortho2d_active = false
   _scratch_proj = mat4_perspective(fovy_deg * PI / 180.0, aspect, near, far)
   _proj_matrix = _scratch_proj
   _sync_combined_vp()
   true
}

def VERTEX_STRIDE = 64

fn compile_shader(str source, str stage_ext) any {
   "Compiles GLSL source string and creates a backend shader module."
   if _debug_gfx_enabled { ui_profile.print_text(f"[gfx:shader] compile stage='{stage_ext}'") }
   if _backend == BACKEND_VK { return lib_vkr.create_shader_module_from_source(source, stage_ext) }
   0
}

fn create_pipeline(
   any vert_mod,
   any frag_mod,
   int topology=3,
   int depth_test=1,
   int depth_write=1,
   int cull_mode=0,
   int front_face=0,
   int depth_bias=0,
   int depth_clamp=0
) ?handle {
   "Creates a custom graphics pipeline from shader modules."
   if _backend == BACKEND_VK { return lib_vkr.create_pipeline(vert_mod, frag_mod, topology, depth_test, depth_write, cull_mode, front_face, depth_bias, depth_clamp) }
   0
}

fn bind_pipeline(?handle pipe) bool {
   "Binds a custom graphics pipeline for subsequent draw calls."
   if _backend == BACKEND_VK { lib_vkr.bind_pipeline(pipe) return true }
   false
}

fn reset_pipeline() bool {
   "Restores the engine's default graphics pipeline."
   if _backend == BACKEND_VK { lib_vkr.bind_pipeline(lib_vkr._get_default_pipeline()) }
   _backend == BACKEND_VK || _backend == BACKEND_GL
}

fn push_constants(ptr p, int size, int offset=0) bool {
   "Pushes custom data to the current pipeline's push constants."
   if _backend == BACKEND_VK { lib_vkr.push_constants(p, size, offset) return true }
   false
}

fn store_mat4_cm(ptr p, any mat) bool {
   "Stores a 16-float or tagged 18-float column-major mat4 into raw memory."
   render_shared.store_mat4_cm_raw(p, mat, false)
   true
}

fn blit_buffer(any pixels, int w, int h) bool {
   "Blits a raw RGBA pixel buffer to the active backend."
   if _backend == BACKEND_VK { lib_vkr.blit_buffer(pixels, w, h) return true }
   if _backend == BACKEND_GL {
      if !pixels || w <= 0 || h <= 0 { return false }
      def tex = lib_glr.create_texture_ex(w, h, pixels, 37, 1, 10497, 10497, false, 0)
      if tex < 0 { return false }
      lib_glr.draw_rect_tex(0.0, 0.0, float(w), float(h), tex, 1.0, 1.0, 1.0, 1.0)
      lib_glr.destroy_texture(tex)
      return true
   }
   if _backend == BACKEND_MOCK {
      if !pixels || w <= 0 || h <= 0 { return false }
      _cpu_ensure_surface()
      def bw = min(w, _cpu_w)
      def bh = min(h, _cpu_h)
      mut y = 0
      while y < bh {
         memcpy(_cpu_buf + y * _cpu_w * 4, pixels + y * w * 4, bw * 4)
         y += 1
      }
      return true
   }
   false
}

fn subview_clip(int x,int y,int w,int h) bool {
   "Clips every later draw to a framebuffer rectangle until called with w<0 (Vulkan and OpenGL)."
   if _backend == BACKEND_VK { lib_vkr.set_scissor_clip(x,y,w,h) return true }
   if _backend == BACKEND_GL { return lib_glr.set_scissor_clip(x,y,w,h) }
   false
}

fn clear_depth(int x=0,int y=0,int w= -1,int h= -1) bool {
   "Explicitly clears the depth buffer. Useful for drawing on top of existing scene data. A rectangle (w>=0, framebuffer pixels) limits the Vulkan clear to it."
   if _backend == BACKEND_VK { lib_vkr.clear_depth(x,y,w,h) return true }
   if _backend == BACKEND_GL { lib_glr.clear_depth() return true }
   false
}

fn set_clear_color(any color) bool {
   "Sets the clear color for the next frame."
   if _backend == BACKEND_VK {
      lib_vkr.set_clear_color(_color_at(color, 0, 0.0), _color_at(color, 1, 0.0),
         _color_at(color, 2, 0.0), _color_at(color, 3, 1.0))
   } elif _backend == BACKEND_GL {
      lib_glr.set_clear_color(_color_at(color, 0, 0.0), _color_at(color, 1, 0.0),
         _color_at(color, 2, 0.0), _color_at(color, 3, 1.0))
   } elif _backend == BACKEND_MOCK {
      def r, g = int(_color_at(color, 0, 0.0) * 255.0), int(_color_at(color, 1, 0.0) * 255.0)
      def b, a = int(_color_at(color, 2, 0.0) * 255.0), int(_color_at(color, 3, 1.0) * 255.0)
      _cpu_clear_color = bor(bor(bor(bshl(a, 24), bshl(r, 16)), bshl(g, 8)), b)
   }
   if _is_web() {
      _web_set_clear_color(_color_at(color, 0, 0.0), _color_at(color, 1, 0.0),
         _color_at(color, 2, 0.0), _color_at(color, 3, 1.0))
   }
   true
}

fn _store_v3_c4(ptr buf, int vi, f64 x, f64 y, f64 z, f64 r, f64 g, f64 b, f64 a) bool {
   render_shared.store_vertex64(buf, vi, x, y, z, 0.0, 0.0, render_shared.pack_rgba_u32(r, g, b, a), 0)
   true
}

fn _store_fan_tri_c4(
   ptr buf,
   int vi,
   f64 cx,
   f64 cy,
   f64 x0,
   f64 y0,
   f64 x1,
   f64 y1,
   f64 r,
   f64 g,
   f64 b,
   f64 a
)  int {
   _store_v3_c4(buf, vi, cx, cy, 0.0, r, g, b, a) _store_v3_c4(buf, vi + 1, x0, y0, 0.0, r, g, b, a)
   _store_v3_c4(buf, vi + 2, x1, y1, 0.0, r, g, b, a)
   vi + 3
}

fn _grid_cache_key(int slices, f64 spacing, f64 thickness, any minor_col, any major_col) str {
   def minor = _pack_color_from(minor_col, 0.3, 0.3, 0.3, 0.55)
   def major = _pack_color_from(major_col, 0.58, 0.62, 0.7, 0.95)
   f"{slices}:{spacing}:{thickness}:{minor}:{major}"
}

fn _grid_write_thick_line(
   ptr p,
   int idx,
   f64 x1,
   f64 y1,
   f64 z1,
   f64 x2,
   f64 y2,
   f64 z2,
   f64 thickness,
   int color_u32
)  int {
   "Internal: Writes a thick 3D line quad into a vertex buffer."
   def dx, dy, dz = float(x2) - float(x1), float(y2) - float(y1), float(z2) - float(z1)
   def l = sqrt(dx*dx + dy*dy + dz*dz)
   if l == 0.0 { return idx }
   mut nx, ny = -dz / l * (float(thickness) * 0.5), 0.0
   mut nz =  dx / l * (float(thickness) * 0.5)
   if abs(dx) < 0.001 && abs(dz) < 0.001 { nx, nz = float(thickness)*0.5, 0.0 }
   def f1x, f1y, f1z = float(x1), float(y1), float(z1)
   def f2x, f2y, f2z = float(x2), float(y2), float(z2)
   render_shared.push_vertex64(p + (idx + 0) * VERTEX_STRIDE, f1x+nx, f1y+ny, f1z+nz, 0.0, 0.0, color_u32, 0)
   render_shared.push_vertex64(p + (idx + 1) * VERTEX_STRIDE, f1x-nx, f1y-ny, f1z-nz, 0.0, 0.0, color_u32, 0)
   render_shared.push_vertex64(p + (idx + 2) * VERTEX_STRIDE, f2x-nx, f2y-ny, f2z-nz, 0.0, 0.0, color_u32, 0)
   render_shared.push_vertex64(p + (idx + 3) * VERTEX_STRIDE, f1x+nx, f1y+ny, f1z+nz, 0.0, 0.0, color_u32, 0)
   render_shared.push_vertex64(p + (idx + 4) * VERTEX_STRIDE, f2x-nx, f2y-ny, f2z-nz, 0.0, 0.0, color_u32, 0)
   render_shared.push_vertex64(p + (idx + 5) * VERTEX_STRIDE, f2x+nx, f2y+ny, f2z+nz, 0.0, 0.0, color_u32, 0)
   idx + 6
}

fn _prepare_draw() bool {
   if _backend == BACKEND_VK || _backend == BACKEND_MOCK || _backend == BACKEND_GL { return true }
   false
}

fn _shape_scratch_alloc(int bytes) ptr {
   if bytes <= 0 { return 0 }
   if _shape_scratch == 0 || (_shape_scratch_used + bytes) > _shape_scratch_cap {
      mut new_cap = max(65536, _shape_scratch_cap)
      while new_cap < (_shape_scratch_used + bytes) { new_cap *= 2 }
      mut next = _shape_scratch ? realloc(_shape_scratch, new_cap) : malloc(new_cap)
      if !next && _shape_scratch {
         ;; Keep rendering available if the managed allocator cannot resize this
         ;; long-lived per-frame block in place. Copy the live prefix to a fresh
         ;; block before releasing the old one.
         next = malloc(new_cap)
         if next {
            if _shape_scratch_used > 0 { memcpy(next, _shape_scratch, _shape_scratch_used) }
            free(_shape_scratch)
         }
      }
      if !next { return 0 }
      _shape_scratch = next
      _shape_scratch_cap = new_cap
   }
   def ptr = _shape_scratch + _shape_scratch_used
   _shape_scratch_used += bytes
   ptr
}

fn _draw_triangles_impl(ptr verts, int tri_count, bool owns=true) bool {
   if verts == 0 || tri_count <= 0 { return false }
   if !_prepare_draw() { if owns { free(verts) } return false }
   def vertex_count = tri_count * 3
   if _backend == BACKEND_VK {
      lib_vkr.draw_vertices(verts, vertex_count, -1)
   } elif _backend == BACKEND_GL {
      lib_glr.draw_vertices(verts, vertex_count, -1)
   } elif _backend == BACKEND_MOCK {
      _cpu_mul_active_mvp_into(_cull_mvp)
      mut i = 0
      while i < tri_count {
         def off0 = i * 3 * VERTEX_STRIDE
         def off1 = off0 + VERTEX_STRIDE
         def off2 = off1 + VERTEX_STRIDE
         def x0, y0 = load32_f32(verts, off0 + OFF_X), load32_f32(verts, off0 + OFF_Y)
         def x1, y1 = load32_f32(verts, off1 + OFF_X), load32_f32(verts, off1 + OFF_Y)
         def x2, y2 = load32_f32(verts, off2 + OFF_X), load32_f32(verts, off2 + OFF_Y)
         def c0 = load32(verts, off0 + OFF_C)
         mut f64 sx0, sy0 = x0, y0
         mut f64 sx1, sy1 = x1, y1
         mut f64 sx2, sy2 = x2, y2
         if _mvp_matrix {
            def z0 = load32_f32(verts, off0 + OFF_Z)
            def z1 = load32_f32(verts, off1 + OFF_Z)
            def z2 = load32_f32(verts, off2 + OFF_Z)
            def p0, p1 = _cpu_project_vertex(x0, y0, z0, _cull_mvp), _cpu_project_vertex(x1, y1, z1, _cull_mvp)
            def p2 = _cpu_project_vertex(x2, y2, z2, _cull_mvp)
            if p0 && p1 && p2 {
               sx0, sy0 = p0.get(0, 0.0), p0.get(1, 0.0)
               sx1, sy1 = p1.get(0, 0.0), p1.get(1, 0.0)
               sx2, sy2 = p2.get(0, 0.0), p2.get(1, 0.0)
               _cpu_draw_triangle(sx0, sy0, sx1, sy1, sx2, sy2, c0)
            }
         } else {
            _cpu_draw_triangle(sx0, sy0, sx1, sy1, sx2, sy2, c0)
         }
         i += 1
      }
   }
   if owns { free(verts) }
   true
}

fn _to_v3(any v) list {
   if is_list(v) { return [v.get(0, 0.0), v.get(1, 0.0), v.get(2, 0.0)] }
   return [0.0, 0.0, 0.0]
}

fn draw_triangles(list vertices, any color) bool {
   "Draws a list of triangles with a single color."
   if !is_list(vertices) { return false }
   mut flat = vertices
   if vertices.len > 0 && is_list(vertices[0]) && vertices[0].len >= 3 && is_list(vertices[0][0]) {
      flat = []
      mut ti = 0
      while ti < vertices.len {
         def tri = vertices[ti]
         if is_list(tri) && tri.len >= 3 {
            flat = flat.append(tri[0])
            flat = flat.append(tri[1])
            flat = flat.append(tri[2])
         }
         ti += 1
      }
   }
   def tri_count = int(flat.len / 3)
   if tri_count < 1 { return false }
   def vertex_count = tri_count * 3
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   def verts = malloc(vertex_count * VERTEX_STRIDE)
   if !verts { return false }
   mut i = 0
   while i < vertex_count {
      def v = _to_v3(flat[i])
      _store_v3_c4(verts, i, v.get(0, 0.0), v.get(1, 0.0), v.get(2, 0.0), r, g, b, a)
      i += 1
   }
   _draw_triangles_impl(verts, tri_count)
}

fn _clip_polygon_edge(list polygon, int edge, f64 bound) list {
   if polygon.len == 0 { return [] }
   mut out = []
   def int n = polygon.len
   mut prev = polygon[n - 1]
   mut prev_coord = edge < 2 ? float(prev.get(0, 0.0)) : float(prev.get(1, 0.0))
   mut prev_inside = edge == 0 ? prev_coord >= bound : edge == 1 ? prev_coord <= bound : edge == 2 ? prev_coord >= bound : prev_coord <= bound
   mut i = 0
   while i < n {
      def curr = polygon[i]
      def curr_coord = edge < 2 ? float(curr.get(0, 0.0)) : float(curr.get(1, 0.0))
      def curr_inside = edge == 0 ? curr_coord >= bound : edge == 1 ? curr_coord <= bound : edge == 2 ? curr_coord >= bound : curr_coord <= bound
      if curr_inside != prev_inside {
         def den = curr_coord - prev_coord
         if abs(den) > 0.0000001 {
            def t = (bound - prev_coord) / den
            out = out.append([
                  float(prev.get(0, 0.0)) + (float(curr.get(0, 0.0)) - float(prev.get(0, 0.0))) * t,
                  float(prev.get(1, 0.0)) + (float(curr.get(1, 0.0)) - float(prev.get(1, 0.0))) * t,
                  float(prev.get(2, 0.0)) + (float(curr.get(2, 0.0)) - float(prev.get(2, 0.0))) * t
               ])
         }
      }
      if curr_inside { out = out.append(curr) }
      prev, prev_coord, prev_inside = curr, curr_coord, curr_inside
      i += 1
   }
   out
}

fn draw_triangles_clipped(list vertices, any color, any clip) bool {
   "Draws triangles clipped to the per-call rectangle `clip` [x, y, w, h] by clipping their geometry before GPU submission."
   if !is_list(vertices) || !is_list(clip) || clip.len < 4 { return false }
   def x0, y0 = float(clip.get(0, 0.0)), float(clip.get(1, 0.0))
   def x1, y1 = x0 + max(0.0, float(clip.get(2, 0.0))), y0 + max(0.0, float(clip.get(3, 0.0)))
   if x1 <= x0 || y1 <= y0 { return false }
   mut flat = vertices
   if vertices.len > 0 && is_list(vertices[0]) && vertices[0].len >= 3 && is_list(vertices[0][0]) {
      flat = []
      mut ti = 0
      while ti < vertices.len {
         def tri = vertices[ti]
         if is_list(tri) && tri.len >= 3 {
            flat = flat.append(tri[0]).append(tri[1]).append(tri[2])
         }
         ti += 1
      }
   }
   if flat.len < 3 { return false }
   mut clipped = []
   mut base = 0
   while base + 2 < flat.len {
      mut poly = [_to_v3(flat[base]), _to_v3(flat[base + 1]), _to_v3(flat[base + 2])]
      poly = _clip_polygon_edge(poly, 0, x0)
      poly = _clip_polygon_edge(poly, 1, x1)
      poly = _clip_polygon_edge(poly, 2, y0)
      poly = _clip_polygon_edge(poly, 3, y1)
      mut pi = 1
      while pi + 1 < poly.len {
         clipped = clipped.append([poly[0], poly[pi], poly[pi + 1]])
         pi += 1
      }
      base += 3
   }
   if clipped.len == 0 { return false }
   draw_triangles(clipped, color)
}

fn _path_cross(any a, any b, any c) f64 {
   (float(b.get(0, 0.0)) - float(a.get(0, 0.0))) * (float(c.get(1, 0.0)) - float(a.get(1, 0.0))) -
   (float(b.get(1, 0.0)) - float(a.get(1, 0.0))) * (float(c.get(0, 0.0)) - float(a.get(0, 0.0)))
}

fn _path_point_in_triangle(any p, any a, any b, any c, f64 winding) bool {
   def e = 0.000001
   _path_cross(a, b, p) * winding >= -e &&
   _path_cross(b, c, p) * winding >= -e &&
   _path_cross(c, a, p) * winding >= -e
}

fn draw_path(list points, any color) bool {
   "Fills a simple concave or convex polygon path with ear clipping. The contour must be non-self-intersecting."
   if !is_list(points) || points.len < 3 || points.len > 2048 { return false }
   mut contour = []
   mut i = 0
   while i < points.len {
      def p = points[i]
      if !is_list(p) || p.len < 2 { return false }
      if contour.len == 0 || float(p.get(0, 0.0)) != float(contour[contour.len - 1].get(0, 0.0)) || float(p.get(1, 0.0)) != float(contour[contour.len - 1].get(1, 0.0)) {
         contour = contour.append(p)
      }
      i += 1
   }
   if contour.len > 3 && float(contour[0].get(0, 0.0)) == float(contour[contour.len - 1].get(0, 0.0)) && float(contour[0].get(1, 0.0)) == float(contour[contour.len - 1].get(1, 0.0)) {
      contour = slice(contour, 0, contour.len - 1)
   }
   def n = contour.len
   if n < 3 { return false }
   mut area = 0.0
   i = 0
   while i < n {
      def p, q = contour[i], contour[(i + 1) % n]
      area += float(p.get(0, 0.0)) * float(q.get(1, 0.0)) - float(q.get(0, 0.0)) * float(p.get(1, 0.0))
      i += 1
   }
   if abs(area) <= 0.000001 { return false }
   def winding = area > 0.0 ? 1.0 : -1.0
   mut remaining = []
   i = 0
   while i < n { remaining = remaining.append(i) i += 1 }
   mut triangles = []
   mut attempts = 0
   while remaining.len > 3 && attempts < n * n {
      mut ear = false
      i = 0
      while i < remaining.len && !ear {
         def prev_i = remaining[(i + remaining.len - 1) % remaining.len]
         def curr_i = remaining[i]
         def next_i = remaining[(i + 1) % remaining.len]
         def a, b, c = contour[prev_i], contour[curr_i], contour[next_i]
         if _path_cross(a, b, c) * winding > 0.000001 {
            mut contains = false
            mut j = 0
            while j < remaining.len && !contains {
               def test_i = remaining[j]
               if test_i != prev_i && test_i != curr_i && test_i != next_i && _path_point_in_triangle(contour[test_i], a, b, c, winding) { contains = true }
               j += 1
            }
            if !contains {
               triangles = triangles.append([a, b, c])
               mut next_remaining = []
               mut ri = 0
               while ri < remaining.len {
                  if ri != i { next_remaining = next_remaining.append(remaining[ri]) }
                  ri += 1
               }
               remaining = next_remaining
               ear = true
            }
         }
         i += 1
      }
      if !ear { return false }
      attempts += 1
   }
   if remaining.len != 3 { return false }
   triangles = triangles.append([contour[remaining[0]], contour[remaining[1]], contour[remaining[2]]])
   draw_triangles(triangles, color)
}

fn draw_path_outline(list points, any color, f64 thickness=1.0) bool {
   "Strokes a closed path contour with connected line segments."
   draw_polyline(points, color, thickness, true)
}

fn draw_path_quadratic(any start, any control, any finish, any color, f64 thickness=1.0, int segments=24) bool {
   "Strokes a quadratic Bezier path segment from `start` through `control` to `finish`."
   if !is_list(start) || start.len < 2 || !is_list(control) || control.len < 2 || !is_list(finish) || finish.len < 2 { return false }
   segments = int(clamp(segments, 2, 256))
   mut points = []
   mut i = 0
   while i <= segments {
      def t = float(i) / float(segments)
      def u = 1.0 - t
      def x = u * u * float(start.get(0, 0.0)) + 2.0 * u * t * float(control.get(0, 0.0)) + t * t * float(finish.get(0, 0.0))
      def y = u * u * float(start.get(1, 0.0)) + 2.0 * u * t * float(control.get(1, 0.0)) + t * t * float(finish.get(1, 0.0))
      points = points.append([x, y, float(start.get(2, 0.0)) + (float(finish.get(2, 0.0)) - float(start.get(2, 0.0))) * t])
      i += 1
   }
   draw_polyline(points, color, thickness)
}

fn draw_path_cubic(any start, any control1, any control2, any finish, any color, f64 thickness=1.0, int segments=32) bool {
   "Strokes a cubic Bezier path segment from `start` through `control1` and `control2` to `finish`."
   if !is_list(start) || start.len < 2 || !is_list(control1) || control1.len < 2 || !is_list(control2) || control2.len < 2 || !is_list(finish) || finish.len < 2 { return false }
   segments = int(clamp(segments, 3, 256))
   mut points = []
   mut i = 0
   while i <= segments {
      def t = float(i) / float(segments)
      def u = 1.0 - t
      def x = u * u * u * float(start.get(0, 0.0)) + 3.0 * u * u * t * float(control1.get(0, 0.0)) + 3.0 * u * t * t * float(control2.get(0, 0.0)) + t * t * t * float(finish.get(0, 0.0))
      def y = u * u * u * float(start.get(1, 0.0)) + 3.0 * u * u * t * float(control1.get(1, 0.0)) + 3.0 * u * t * t * float(control2.get(1, 0.0)) + t * t * t * float(finish.get(1, 0.0))
      points = points.append([x, y, float(start.get(2, 0.0)) + (float(finish.get(2, 0.0)) - float(start.get(2, 0.0))) * t])
      i += 1
   }
   draw_polyline(points, color, thickness)
}

fn draw_path_commands(list commands, any color, f64 thickness=1.0, bool filled=false, int curve_segments=24) bool {
   "Draws a single-contour path command list: [M,x,y], [L,x,y], [Q,cx,cy,x,y], [C,c1x,c1y,c2x,c2y,x,y], and [Z]."
   if !is_list(commands) || commands.len == 0 { return false }
   curve_segments = int(clamp(curve_segments, 2, 128))
   mut points = []
   mut closed = false
   mut i = 0
   while i < commands.len {
      def command = commands[i]
      if !is_list(command) || command.len == 0 || !is_str(command[0]) || closed { return false }
      def op = command[0]
      if op == "M" {
         if command.len < 3 || points.len != 0 { return false }
         points = points.append([float(command[1]), float(command[2]), 0.0])
      } elif op == "L" {
         if command.len < 3 || points.len == 0 { return false }
         points = points.append([float(command[1]), float(command[2]), 0.0])
      } elif op == "Q" {
         if command.len < 5 || points.len == 0 { return false }
         def start = points[points.len - 1]
         def control = [float(command[1]), float(command[2])]
         def finish = [float(command[3]), float(command[4])]
         mut step = 1
         while step <= curve_segments {
            def t = float(step) / float(curve_segments)
            def u = 1.0 - t
            points = points.append([
                  u * u * float(start[0]) + 2.0 * u * t * float(control[0]) + t * t * float(finish[0]),
                  u * u * float(start[1]) + 2.0 * u * t * float(control[1]) + t * t * float(finish[1]),
                  0.0
               ])
            step += 1
         }
      } elif op == "C" {
         if command.len < 7 || points.len == 0 { return false }
         def start = points[points.len - 1]
         def c1, c2 = [float(command[1]), float(command[2])], [float(command[3]), float(command[4])]
         def finish = [float(command[5]), float(command[6])]
         mut step = 1
         while step <= curve_segments {
            def t = float(step) / float(curve_segments)
            def u = 1.0 - t
            points = points.append([
                  u * u * u * float(start[0]) + 3.0 * u * u * t * float(c1[0]) + 3.0 * u * t * t * float(c2[0]) + t * t * t * float(finish[0]),
                  u * u * u * float(start[1]) + 3.0 * u * u * t * float(c1[1]) + 3.0 * u * t * t * float(c2[1]) + t * t * t * float(finish[1]),
                  0.0
               ])
            step += 1
         }
      } elif op == "Z" {
         if command.len != 1 || points.len < 3 { return false }
         closed = true
      } else { return false }
      i += 1
   }
   if points.len < 2 { return false }
   if filled {
      if !closed { return false }
      return draw_path(points, color)
   }
   draw_polyline(points, color, thickness, closed)
}

fn draw_polyline(list points, any color, f64 thickness=0.02, bool closed=false) bool {
   "Draws a sequence of connected lines."
   if !is_list(points) || points.len < 2 { return false }
   if _ortho2d_active {
      mut all_2d = true
      mut zi = 0
      while zi < points.len && all_2d {
         def zp = points[zi]
         if !is_list(zp) || abs(float(zp.get(2, 0.0))) > 0.000001 { all_2d = false }
         zi += 1
      }
      if all_2d {
         mut pi = 0
         while pi + 1 < points.len {
            def p0, p1 = points[pi], points[pi + 1]
            draw_line_2d(p0.get(0, 0.0), p0.get(1, 0.0), p1.get(0, 0.0), p1.get(1, 0.0), color, thickness)
            pi += 1
         }
         if closed {
            def p0, p1 = points[points.len - 1], points[0]
            draw_line_2d(p0.get(0, 0.0), p0.get(1, 0.0), p1.get(0, 0.0), p1.get(1, 0.0), color, thickness)
         }
         return true
      }
   }
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if _backend == BACKEND_VK {
      mut i = 0
      while i + 1 < points.len {
         def p0, p1 = points[i], points[i + 1]
         lib_vkr.draw_line_3d(p0.get(0,0.0), p0.get(1,0.0), p0.get(2,0.0),
            p1.get(0,0.0), p1.get(1,0.0), p1.get(2,0.0), thickness, r, g, b, a)
         i += 1
      }
      if closed {
         def p0, p1 = points[points.len - 1], points[0]
         lib_vkr.draw_line_3d(p0.get(0,0.0), p0.get(1,0.0), p0.get(2,0.0),
            p1.get(0,0.0), p1.get(1,0.0), p1.get(2,0.0), thickness, r, g, b, a)
      }
      return true
   }
   mut i = 0
   while i + 1 < points.len {
      _draw_line_impl(points[i], points[i + 1], color, thickness)
      i += 1
   }
   if closed { _draw_line_impl(points[points.len - 1], points[0], color, thickness) }
   true
}

fn _draw_tri_quad_vk(list v1, list v2, list v3, any v4, any color) bool {
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if v4 {
      lib_vkr.draw_quad_3d(
         v1.get(0,0.0), v1.get(1,0.0), v1.get(2,0.0),
         v2.get(0,0.0), v2.get(1,0.0), v2.get(2,0.0),
         v3.get(0,0.0), v3.get(1,0.0), v3.get(2,0.0),
         v4.get(0,0.0), v4.get(1,0.0), v4.get(2,0.0), r, g, b, a)
   } else {
      lib_vkr.draw_triangle_3d(
         v1.get(0,0.0), v1.get(1,0.0), v1.get(2,0.0),
         v2.get(0,0.0), v2.get(1,0.0), v2.get(2,0.0),
         v3.get(0,0.0), v3.get(1,0.0), v3.get(2,0.0), r, g, b, a)
   }
   true
}

fn draw_triangle(list v1, list v2, list v3, any color) bool {
   "Draws a single filled triangle."
   if _backend == BACKEND_VK { return _draw_tri_quad_vk(v1, v2, v3, 0, color) }
   draw_triangles([v1, v2, v3], color)
}

fn draw_quad(list v1, list v2, list v3, list v4, any color) bool {
   "Draws a single filled quadrilateral."
   if _backend == BACKEND_VK { return _draw_tri_quad_vk(v1, v2, v3, v4, color) }
   draw_triangles([v1, v2, v3, v1, v3, v4], color)
}

fn _draw_line_impl(list start, list finish, any color, f64 thickness) bool {
   if thickness <= 0 { thickness = 0.02 }
   if _backend == BACKEND_VK {
      def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
      def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
      lib_vkr.draw_line_3d(
         start.get(0,0.0), start.get(1,0.0), start.get(2,0.0),
         finish.get(0,0.0), finish.get(1,0.0), finish.get(2,0.0),
         thickness, r, g, b, a)
      return true
   } elif _backend == BACKEND_GL {
      def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
      def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
      lib_glr.draw_line_3d(
         start.get(0,0.0), start.get(1,0.0), start.get(2,0.0),
         finish.get(0,0.0), finish.get(1,0.0), finish.get(2,0.0),
         thickness, r, g, b, a)
      return true
   } elif _backend == BACKEND_MOCK && _mvp_matrix {
      _cpu_line_world_xyz(float(start.get(0, 0.0)), float(start.get(1, 0.0)), float(start.get(2, 0.0)),
         float(finish.get(0, 0.0)), float(finish.get(1, 0.0)), float(finish.get(2, 0.0)),
         _cpu_pack_color_from(color), max(thickness * float(min(_cpu_w, _cpu_h)) * 0.5, 1.0))
      return true
   }
   def ax, bx = _to_v3(start), _to_v3(finish)
   def ax0, ay0, az0 = float(ax.get(0, 0.0)), float(ax.get(1, 0.0)), float(ax.get(2, 0.0))
   def bx0, by0, bz0 = float(bx.get(0, 0.0)), float(bx.get(1, 0.0)), float(bx.get(2, 0.0))
   def dx, dy, dz = bx0 - ax0, by0 - ay0, bz0 - az0
   if sqrt(dx * dx + dy * dy + dz * dz) <= 0.0000001 { return false }
   mut nx, ny, nz = dy, 0.0 - dx, 0.0
   mut nl = sqrt(nx * nx + ny * ny + nz * nz)
   if nl <= 0.0000001 {
      nx, ny, nz = 0.0 - dz, 0.0, dx
      nl = sqrt(nx * nx + ny * ny + nz * nz)
   }
   if nl <= 0.0000001 { return false }
   def hs = thickness / (2.0 * nl)
   nx, ny, nz = nx * hs, ny * hs, nz * hs
   def v1 = [ax0 + nx, ay0 + ny, az0 + nz]
   def v2 = [ax0 - nx, ay0 - ny, az0 - nz]
   def v3 = [bx0 + nx, by0 + ny, bz0 + nz]
   def v4 = [bx0 - nx, by0 - ny, bz0 - nz]
   draw_quad(v1, v2, v4, v3, color)
}

fn draw_line(list start, list finish, any color, f64 thickness=0.02) bool {
   "Draws a thick line between two 3D positions."
   _draw_line_impl(start, finish, color, thickness)
}

;; Assigned on first use: a call initialiser on a module global is not a
;; stable object to write into.
mut any _px_inv = nil
mut any _px_mvp = nil
mut any _line_view_proj = nil

fn _line_camera_into(any out) bool {
   "Writes view-projection times model for the line helpers: the camera set through set_camera / begin_mode_3d, or the one last given to set_view_proj."
   mut any vp = _mvp_matrix
   if !_mat4_valid(vp) { vp = _line_view_proj }
   if !_mat4_valid(vp) { return false }
   if !_mat4_valid(_model_matrix) { _model_matrix = mat4_identity() }
   mat4_mul_into(vp, _model_matrix, out)
   true
}

fn line_px_quad(f64 ax, f64 ay, f64 az, f64 bx, f64 by, f64 bz, f64 px) list {
   "Returns the world-space corners [A+, A-, B-, B+] (twelve floats) of a quad covering the segment A-B with a constant on-screen width of `px` pixels under the active 3D camera. Returns [] when no 3D camera is active or the segment is behind it or has no screen length."
   if !_mat4_valid(_px_mvp) { _px_mvp = mat4_identity() }
   if !_line_camera_into(_px_mvp) { return [] }
   def m = _px_mvp
   if _mat4_data_off(m) != 2 { return [] }
   if !_mat4_valid(_px_inv) { _px_inv = mat4_identity() }
   def f64 m0, m1 = float(m.get(2, 0.0)), float(m.get(3, 0.0))
   def f64 m2, m3 = float(m.get(4, 0.0)), float(m.get(5, 0.0))
   def f64 m4, m5 = float(m.get(6, 0.0)), float(m.get(7, 0.0))
   def f64 m6, m7 = float(m.get(8, 0.0)), float(m.get(9, 0.0))
   def f64 m8, m9 = float(m.get(10, 0.0)), float(m.get(11, 0.0))
   def f64 m10, m11 = float(m.get(12, 0.0)), float(m.get(13, 0.0))
   def f64 m12, m13 = float(m.get(14, 0.0)), float(m.get(15, 0.0))
   def f64 m14, m15 = float(m.get(16, 0.0)), float(m.get(17, 1.0))
   mut f64 acx, acy = ax * m0 + ay * m4 + az * m8 + m12, ax * m1 + ay * m5 + az * m9 + m13
   mut f64 acz, acw = ax * m2 + ay * m6 + az * m10 + m14, ax * m3 + ay * m7 + az * m11 + m15
   mut f64 bcx, bcy = bx * m0 + by * m4 + bz * m8 + m12, bx * m1 + by * m5 + bz * m9 + m13
   mut f64 bcz, bcw = bx * m2 + by * m6 + bz * m10 + m14, bx * m3 + by * m7 + bz * m11 + m15
   ;; Clip the segment to the view volume (with a margin for the line's own
   ;; width) in clip space, where it is still linear. Without this an end far
   ;; outside the view, or just in front of the eye, maps back to world
   ;; positions whose two corners round to the same 32-bit float, and the
   ;; line thins to nothing along its whole length.
   mut f64 t0, t1 = 0.0, 1.0
   mut int plane = 0
   while plane < 5 {
      mut f64 fa, fb = 0.0, 0.0
      if plane == 0 { fa, fb = acw - 0.02, bcw - 0.02 }
      elif plane == 1 { fa, fb = acw * 1.25 - acx, bcw * 1.25 - bcx }
      elif plane == 2 { fa, fb = acw * 1.25 + acx, bcw * 1.25 + bcx }
      elif plane == 3 { fa, fb = acw * 1.25 - acy, bcw * 1.25 - bcy }
      else { fa, fb = acw * 1.25 + acy, bcw * 1.25 + bcy }
      if fa < 0.0 && fb < 0.0 { return [] }
      if fa < 0.0 {
         def f64 t = fa / (fa - fb)
         if t > t0 { t0 = t }
      } elif fb < 0.0 {
         def f64 t = fa / (fa - fb)
         if t < t1 { t1 = t }
      }
      plane += 1
   }
   if t0 >= t1 { return [] }
   def f64 sx0, sy0 = acx, acy
   def f64 sz0, sw0 = acz, acw
   acx, acy = sx0 + (bcx - sx0) * t0, sy0 + (bcy - sy0) * t0
   acz, acw = sz0 + (bcz - sz0) * t0, sw0 + (bcw - sw0) * t0
   bcx, bcy = sx0 + (bcx - sx0) * t1, sy0 + (bcy - sy0) * t1
   bcz, bcw = sz0 + (bcz - sz0) * t1, sw0 + (bcw - sw0) * t1
   mut f64 vw, vh = float(_cpu_w), float(_cpu_h)
   if _backend != BACKEND_MOCK {
      def fb = framebuffer_size_f64(960.0, 540.0)
      vw, vh = float(fb.get(0, 960.0)), float(fb.get(1, 540.0))
   }
   if vw < 1.0 || vh < 1.0 { return [] }
   def f64 dx = (bcx / bcw - acx / acw) * vw * 0.5
   def f64 dy = (bcy / bcw - acy / acw) * vh * 0.5
   def f64 len = float(sqrt(dx * dx + dy * dy))
   if len <= 0.000001 { return [] }
   ;; Half-width normal in pixels, then in NDC; scaling by each end's w moves
   ;; that end by the same number of pixels whatever its depth.
   def f64 ox = (0.0 - dy) / len * px * 0.5 * 2.0 / vw
   def f64 oy = dx / len * px * 0.5 * 2.0 / vh
   _px_inv = mat4_inverse_into(m, _px_inv)
   def inv = _px_inv
   def f64 i0, i1 = float(inv.get(2, 0.0)), float(inv.get(3, 0.0))
   def f64 i2, i3 = float(inv.get(4, 0.0)), float(inv.get(5, 0.0))
   def f64 i4, i5 = float(inv.get(6, 0.0)), float(inv.get(7, 0.0))
   def f64 i6, i7 = float(inv.get(8, 0.0)), float(inv.get(9, 0.0))
   def f64 i8, i9 = float(inv.get(10, 0.0)), float(inv.get(11, 0.0))
   def f64 i10, i11 = float(inv.get(12, 0.0)), float(inv.get(13, 0.0))
   def f64 i12, i13 = float(inv.get(14, 0.0)), float(inv.get(15, 0.0))
   def f64 i14, i15 = float(inv.get(16, 0.0)), float(inv.get(17, 1.0))
   mut out = []
   mut k = 0
   while k < 4 {
      def f64 sgn = (k == 0 || k == 3) ? 1.0 : -1.0
      def f64 cw = k < 2 ? acw : bcw
      def f64 cx = (k < 2 ? acx : bcx) + sgn * ox * cw
      def f64 cy = (k < 2 ? acy : bcy) + sgn * oy * cw
      def f64 cz = k < 2 ? acz : bcz
      def f64 ww = cx * i3 + cy * i7 + cz * i11 + cw * i15
      if abs(ww) <= 0.000000000001 { return [] }
      out = out.append((cx * i0 + cy * i4 + cz * i8 + cw * i12) / ww)
      out = out.append((cx * i1 + cy * i5 + cz * i9 + cw * i13) / ww)
      out = out.append((cx * i2 + cy * i6 + cz * i10 + cw * i14) / ww)
      k += 1
   }
   out
}

fn project_px(f64 x, f64 y, f64 z) list {
   "Projects a point under the active 3D camera (view-projection times model, as the line helpers use) to framebuffer pixels from the top-left: [x, y, clip w]. Returns [] without a 3D camera or for a point behind the eye."
   if !_mat4_valid(_px_mvp) { _px_mvp = mat4_identity() }
   if !_line_camera_into(_px_mvp) { return [] }
   def m = _px_mvp
   if _mat4_data_off(m) != 2 { return [] }
   def f64 cx = x * float(m.get(2, 0.0)) + y * float(m.get(6, 0.0)) + z * float(m.get(10, 0.0)) + float(m.get(14, 0.0))
   def f64 cy = x * float(m.get(3, 0.0)) + y * float(m.get(7, 0.0)) + z * float(m.get(11, 0.0)) + float(m.get(15, 0.0))
   def f64 cw = x * float(m.get(5, 0.0)) + y * float(m.get(9, 0.0)) + z * float(m.get(13, 0.0)) + float(m.get(17, 1.0))
   if cw <= 0.0001 { return [] }
   mut f64 vw, vh = float(_cpu_w), float(_cpu_h)
   if _backend != BACKEND_MOCK {
      def fb = framebuffer_size_f64(960.0, 540.0)
      vw, vh = float(fb.get(0, 960.0)), float(fb.get(1, 540.0))
   }
   if vw < 1.0 || vh < 1.0 { return [] }
   [(cx / cw * 0.5 + 0.5) * vw, (cy / cw * 0.5 + 0.5) * vh, cw]
}

fn world_box_visible(f64 x,f64 y,f64 z,f64 ex,f64 ey,f64 ez,bool cull_shadow=false) bool {
   "Conservative visibility for procedural geometry in world space. Pass half extents."
   ;; The box is in the space of the current model matrix (the lab's props
   ;; draw in game space under _source_to_world), the planes in world space:
   ;; carry the box over first, or every prop is tested in the wrong place
   ;; (the kinetic gallery figures vanished). Only callers with bounds for
   ;; the complete caster opt into culling against the current light map.
   if !_planes_ready || (_planes_shadow && !cull_shadow) { return true }
   if is_list(_model_matrix) {
      def list m=_model_matrix
      def int a=_mat4_data_off(m)
      if a>=0 {
         def f64 xx=float(m[a]),xy=float(m[a+1]),xz=float(m[a+2])
         def f64 yx=float(m[a+4]),yy=float(m[a+5]),yz=float(m[a+6])
         def f64 zx=float(m[a+8]),zy=float(m[a+9]),zz=float(m[a+10])
         def f64 cx=xx*x+yx*y+zx*z+float(m[a+12])
         def f64 cy=xy*x+yy*y+zy*z+float(m[a+13])
         def f64 cz=xz*x+yz*y+zz*z+float(m[a+14])
         def f64 wx=abs(xx)*ex+abs(yx)*ey+abs(zx)*ez
         def f64 wy=abs(xy)*ex+abs(yy)*ey+abs(zy)*ez
         def f64 wz=abs(xz)*ex+abs(yz)*ey+abs(zz)*ez
         return clusters.intersects_extents(_scene_planes,cx,cy,cz,wx,wy,wz) &&
         (_planes_shadow ? rooms.casts(cx,cy,cz,wx,wy,wz) : rooms.sees(cx,cy,cz,wx,wy,wz))
      }
   }
   clusters.intersects_extents(_scene_planes,x,y,z,ex,ey,ez) && (_planes_shadow ? rooms.casts(x,y,z,ex,ey,ez) : rooms.sees(x,y,z,ex,ey,ez))
}

fn local_planes(ptr out) bool {
   "Writes the view's six planes (normal and offset, f64 each) in the space of the current model matrix. False when nothing may be culled."
   if !out || !_planes_ready || _planes_shadow || !_scene_planes { return false }
   def int a=is_list(_model_matrix) ? _mat4_data_off(_model_matrix) : -1
   for i in range(6) {
      def f64 x=f64buf_load(_scene_planes,8+4*i),y=f64buf_load(_scene_planes,9+4*i),z=f64buf_load(_scene_planes,10+4*i),d=f64buf_load(_scene_planes,11+4*i)
      if a<0 {
         store64_f64(out,x,32*i) store64_f64(out,y,32*i+8) store64_f64(out,z,32*i+16) store64_f64(out,d,32*i+24)
         continue
      }
      def list m=_model_matrix
      store64_f64(out,x*float(m[a])+y*float(m[a+1])+z*float(m[a+2]),32*i)
      store64_f64(out,x*float(m[a+4])+y*float(m[a+5])+z*float(m[a+6]),32*i+8)
      store64_f64(out,x*float(m[a+8])+y*float(m[a+9])+z*float(m[a+10]),32*i+16)
      store64_f64(out,x*float(m[a+12])+y*float(m[a+13])+z*float(m[a+14])+d,32*i+24)
   }
   true
}

fn line_view_proj() any {
   "The view-projection last given to set_view_proj (nil before any), to restore the 3D camera after a 2D overlay."
   _line_view_proj
}

fn pixel_world_size(f64 x, f64 y, f64 z) f64 {
   "Returns the world-space length that spans one pixel at a world position under the active 3D camera, or 0 when the point cannot be projected."
   ;; A two-pixel-wide quad around a tiny segment through the point: half the
   ;; distance between its two near corners is one pixel.
   def q = line_px_quad(x, y, z, x + 0.001, y + 0.0007, z + 0.0003, 2.0)
   if q.len < 12 { return 0.0 }
   def f64 ex, ey = float(q.get(0, 0.0)) - float(q.get(3, 0.0)), float(q.get(1, 0.0)) - float(q.get(4, 0.0))
   def f64 ez = float(q.get(2, 0.0)) - float(q.get(5, 0.0))
   float(sqrt(ex * ex + ey * ey + ez * ez)) * 0.5
}

fn draw_line_px(list start, list finish, any color, f64 px=1.5) bool {
   "Draws a 3D segment whose on-screen width stays `px` pixels at every distance from the camera(gizmos, axes, selection outlines). Without an active 3D camera it falls back to draw_line."
   if !_mat4_valid(_mvp_matrix) && !_mat4_valid(_line_view_proj) { return _draw_line_impl(start, finish, color, 0.02) }
   def f64 ax, ay = float(start.get(0, 0.0)), float(start.get(1, 0.0))
   def f64 az = float(start.get(2, 0.0))
   def f64 bx, by = float(finish.get(0, 0.0)), float(finish.get(1, 0.0))
   def f64 bz = float(finish.get(2, 0.0))
   def f64 width = px < 1.0 ? 1.0 : px
   def q = line_px_quad(ax, ay, az, bx, by, bz, width)
   if q.len < 12 { return false }
   def c0 = [float(q.get(0, 0.0)), float(q.get(1, 0.0)), float(q.get(2, 0.0))]
   def c1 = [float(q.get(3, 0.0)), float(q.get(4, 0.0)), float(q.get(5, 0.0))]
   def c2 = [float(q.get(6, 0.0)), float(q.get(7, 0.0)), float(q.get(8, 0.0))]
   def c3 = [float(q.get(9, 0.0)), float(q.get(10, 0.0)), float(q.get(11, 0.0))]
   ;; Both windings: the quad faces the camera, but which way it winds depends
   ;; on the segment's screen direction, and a culling pipeline dropped half
   ;; of them (the engine's vertical axis vanished).
   draw_quad(c0, c1, c2, c3, color)
   draw_quad(c3, c2, c1, c0, color)
}

fn draw_line_fast(f64 x1, f64 y1, f64 x2, f64 y2, f64 thickness, int c_u32) bool {
   "Draws a packed-color 2D line without color conversion."
   if _backend == BACKEND_VK {
      lib_vkr.draw_line_fast(x1, y1, x2, y2, thickness, c_u32)
      return true
   }
   if _backend == BACKEND_GL {
      lib_glr.draw_line_fast(x1, y1, x2, y2, thickness, c_u32)
      return true
   }
   draw_line_2d(x1, y1, x2, y2, c_u32, thickness)
}

fn draw_line_2d(f64 x1, f64 y1, f64 x2, f64 y2, any color, f64 thickness=0.02) bool {
   "Draws a thick line between two 2D screen positions."
   if _backend == BACKEND_VK {
      if abs(x2 - x1) < 0.001 && abs(y2 - y1) < 0.001 {
         draw_circle(x1, y1, max(0.5, thickness * 0.5), color)
         return true
      }
      if is_int(color) { lib_vkr.draw_line_fast(x1, y1, x2, y2, thickness, color) } else {
         lib_vkr.draw_line(x1, y1, x2, y2, thickness, _color_at(color, 0, 1.0), _color_at(color, 1, 1.0),
            _color_at(color, 2, 1.0), _color_at(color, 3, 1.0))
      }
      return true
   }
   if _backend == BACKEND_GL {
      if abs(x2 - x1) < 0.001 && abs(y2 - y1) < 0.001 {
         draw_circle(x1, y1, max(0.5, thickness * 0.5), color)
         return true
      }
      if is_int(color) { lib_glr.draw_line_fast(x1, y1, x2, y2, thickness, color) }
      else {
         lib_glr.draw_line(x1, y1, x2, y2, thickness, _color_at(color, 0, 1.0), _color_at(color, 1, 1.0),
            _color_at(color, 2, 1.0), _color_at(color, 3, 1.0))
      }
      return true
   }
   if _backend == BACKEND_MOCK && _mvp_matrix {
      return _cpu_line_world_xyz(x1, y1, 0.0, x2, y2, 0.0, _cpu_pack_color_from(color), max(thickness, 1.0))
   }
   _draw_line_impl([x1, y1, 0.0], [x2, y2, 0.0], color, thickness)
}

fn draw_pixel(int x, int y, any color) bool {
   "Draws one screen pixel. Prefer batched rectangles for many pixels."
   draw_rect(float(x), float(y), 1.0, 1.0, color)
}

fn draw_pixel_v(any pos, any color) bool {
   "Draws one screen pixel at a vector-like position."
   draw_pixel(int(vector.at(pos, 0, 0.0)), int(vector.at(pos, 1, 0.0)), color)
}

fn draw_line_v(any start, any finish, any color) bool {
   "Draws a one-pixel 2D line from vector-like positions."
   draw_line_2d(float(vector.at(start, 0, 0.0)), float(vector.at(start, 1, 0.0)),
      float(vector.at(finish, 0, 0.0)), float(vector.at(finish, 1, 0.0)), color, 1.0)
}

fn draw_line_ex(any start, any finish, f64 thick, any color) bool {
   "Draws a thick 2D line from vector-like positions."
   draw_line_2d(float(vector.at(start, 0, 0.0)), float(vector.at(start, 1, 0.0)),
      float(vector.at(finish, 0, 0.0)), float(vector.at(finish, 1, 0.0)), color, thick)
}

fn draw_line_strip(list points, any color, f64 thickness=1.0) bool {
   "Draws a sequence of connected 2D line segments."
   if !is_list(points) || points.len < 2 { return false }
   mut i = 0
   while i + 1 < points.len {
      draw_line_ex(points[i], points[i + 1], thickness, color)
      i += 1
   }
   true
}

fn draw_rect(f64 x, f64 y, f64 w, f64 h, any color) bool {
   "Draws a filled rectangle on screen. Automatically uses the fastest path available."
   if _backend == BACKEND_VK {
      lib_vkr.draw_rect_fast(x, y, w, h, _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true))
      return true
   }
   if _backend == BACKEND_GL {
      lib_glr.draw_rect_fast(x, y, w, h, _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true))
      return true
   }
   if _backend == BACKEND_MOCK {
      return _cpu_draw_rect_packed(x, y, w, h, _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true))
   }
   draw_quad([x, y, 0.0], [x+w, y, 0.0], [x+w, y+h, 0.0], [x, y+h, 0.0], color)
}

fn draw_rect_v(any pos, any size, any color) bool {
   "Draws a filled rectangle from position and size vectors."
   draw_rect(float(vector.at(pos, 0, 0.0)), float(vector.at(pos, 1, 0.0)),
      float(vector.at(size, 0, 0.0)), float(vector.at(size, 1, 0.0)), color)
}

fn draw_rect_rec(any rec, any color) bool {
   "Draws a filled rectangle from a rectangle value."
   draw_rect(rect_x(rec), rect_y(rec), rect_w(rec), rect_h(rec), color)
}

fn draw_rect_pro(any rec, any origin, f64 rotation_deg, any color) bool {
   "Draws a rotated rectangle from rectangle/origin parameters."
   def x, y, w, h = rect_x(rec), rect_y(rec), rect_w(rec), rect_h(rec)
   def ox, oy = float(vector.at(origin, 0, 0.0)), float(vector.at(origin, 1, 0.0))
   if abs(rotation_deg) <= 0.000001 { return draw_rect(x - ox, y - oy, w, h, color) }
   def a = rotation_deg * PI / 180.0
   def c, s = cos(a), sin(a)
   def tx, ty = x, y
   def p = fn(f64 px, f64 py) list {
      def rx, ry = px - ox, py - oy
      [tx + rx * c - ry * s, ty + rx * s + ry * c, 0.0]
   }
   draw_quad(p(0.0, 0.0), p(w, 0.0), p(w, h), p(0.0, h), color)
}

fn _draw_gradient_rect(f64 x, f64 y, f64 w, f64 h, any c0, any c1, any c2, any c3) bool {
   if w <= 0.0 || h <= 0.0 { return false }
   def verts = _shape_scratch_alloc(6 * VERTEX_STRIDE)
   if !verts { return false }
   _store_v3_c4(verts, 0, x, y, 0.0, _color_at(c0, 0, 1.0), _color_at(c0, 1, 1.0), _color_at(c0, 2, 1.0), _color_at(c0, 3, 1.0))
   _store_v3_c4(verts, 1, x, y + h, 0.0, _color_at(c3, 0, 1.0), _color_at(c3, 1, 1.0), _color_at(c3, 2, 1.0), _color_at(c3, 3, 1.0))
   _store_v3_c4(verts, 2, x + w, y + h, 0.0, _color_at(c2, 0, 1.0), _color_at(c2, 1, 1.0), _color_at(c2, 2, 1.0), _color_at(c2, 3, 1.0))
   _store_v3_c4(verts, 3, x, y, 0.0, _color_at(c0, 0, 1.0), _color_at(c0, 1, 1.0), _color_at(c0, 2, 1.0), _color_at(c0, 3, 1.0))
   _store_v3_c4(verts, 4, x + w, y + h, 0.0, _color_at(c2, 0, 1.0), _color_at(c2, 1, 1.0), _color_at(c2, 2, 1.0), _color_at(c2, 3, 1.0))
   _store_v3_c4(verts, 5, x + w, y, 0.0, _color_at(c1, 0, 1.0), _color_at(c1, 1, 1.0), _color_at(c1, 2, 1.0), _color_at(c1, 3, 1.0))
   _draw_triangles_impl(verts, 2, false)
}

fn draw_rect_gradient_v(int x, int y, int w, int h, any top, any bottom) bool {
   "Draws a vertical gradient rectangle."
   _draw_gradient_rect(float(x), float(y), float(w), float(h), top, top, bottom, bottom)
}

fn draw_rect_gradient_h(int x, int y, int w, int h, any left, any right) bool {
   "Draws a horizontal gradient rectangle."
   _draw_gradient_rect(float(x), float(y), float(w), float(h), left, right, right, left)
}

fn draw_rect_gradient_ex(any rec, any top_left, any bottom_left, any bottom_right, any top_right) bool {
   "Draws a rectangle with independent corner colors."
   _draw_gradient_rect(rect_x(rec), rect_y(rec), rect_w(rec), rect_h(rec), top_left, top_right, bottom_right, bottom_left)
}

fn draw_rect_sharp(f64 x, f64 y, f64 w, f64 h, any color, f64 r=4.0) bool {
   "Draws a rectangle with 45-degree chamfered corners."
   if r <= 0.0 { return draw_rect(x, y, w, h, color) }
   def rad = (r > min(w, h) / 2.0) ? min(w, h) / 2.0 : r
   if _backend == BACKEND_VK {
      def cr, cg = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
      def cb, ca = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
      lib_vkr.draw_chamfer_rect_2d(x, y, w, h, rad, cr, cg, cb, ca)
      return true
   }
   draw_rect(x + rad, y, w - rad * 2.0, h, color)
   draw_rect(x, y + rad, rad, h - rad * 2.0, color)
   draw_rect(x + w - rad, y + rad, rad, h - rad * 2.0, color)
   draw_triangle([x, y + rad, 0.0], [x + rad, y + rad, 0.0], [x + rad, y, 0.0], color)
   draw_triangle([x + w - rad, y, 0.0], [x + w - rad, y + rad, 0.0], [x + w, y + rad, 0.0], color)
   draw_triangle([x + w, y + h - rad, 0.0], [x + w - rad, y + h - rad, 0.0], [x + w - rad, y + h, 0.0], color)
   draw_triangle([x + rad, y + h, 0.0], [x + rad, y + h - rad, 0.0], [x, y + h - rad, 0.0], color)
   true
}

fn draw_rect_rounded(f64 x, f64 y, f64 w, f64 h, f64 r, any color, int segments=24) bool {
   "Draws a filled rectangle with rounded corners."
   if w <= 0 || h <= 0 { return false }
   if r <= 0 { return draw_rect(x, y, w, h, color) }
   def max_r = min(w, h) / 2.0
   if r > max_r { r = max_r }
   def cr, cg = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def cb, ca = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if _backend == BACKEND_VK {
      lib_vkr.draw_rounded_rect_2d(x, y, w, h, r, segments, cr, cg, cb, ca)
      return true
   }
   if _backend == BACKEND_GL {
      return lib_glr.draw_rounded_rect_2d(x, y, w, h, r, segments, cr, cg, cb, ca)
   }
   draw_rect(x + r, y, w - (r * 2.0), h, color)
   draw_rect(x, y + r, r, h - (r * 2.0), color)
   draw_rect(x + w - r, y + r, r, h - (r * 2.0), color)
   mut cs = max(2, int(segments / 4))
   draw_sector(x + r, y + r, 0.0, r, 180.0, 270.0, color, cs)
   draw_sector(x + w - r, y + r, 0.0, r, 270.0, 360.0, color, cs)
   draw_sector(x + w - r, y + h - r, 0.0, r, 0.0, 90.0, color, cs)
   draw_sector(x + r, y + h - r, 0.0, r, 90.0, 180.0, color, cs)
   true
}

fn draw_rect_tex(f64 x, f64 y, f64 w, f64 h, int tex_id, f64 r, f64 g, f64 b, f64 a) bool {
   "Draws a textured rectangle on screen."
   if tex_id <= 0 || w <= 0.0 || h <= 0.0 { return false }
   if _backend == BACKEND_VK { lib_vkr.draw_rect_tex(x, y, w, h, tex_id, r, g, b, a) return true }
   if _backend == BACKEND_GL { lib_glr.draw_rect_tex(x, y, w, h, tex_id, r, g, b, a) return true }
   false
}

fn draw_rect_tex_uv(
   f64 x,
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
   f64 a
) bool {
   "Draws a textured rectangle with custom UV coordinates."
   if tex_id <= 0 || w <= 0.0 || h <= 0.0 { return false }
   if _backend == BACKEND_VK { lib_vkr.draw_rect_tex_uv(x, y, w, h, tex_id, u1, v1, u2, v2, r, g, b, a) return true }
   if _backend == BACKEND_GL { lib_glr.draw_rect_tex_uv(x, y, w, h, tex_id, u1, v1, u2, v2, r, g, b, a) return true }
   false
}

fn draw_sprite(int tex_id, f64 x, f64 y, f64 w, f64 h, f64 u1=0.0, f64 v1=0.0, f64 u2=1.0, f64 v2=1.0, any tint=WHITE) bool {
   "Draws a texture region into a destination rectangle, with normalized UV bounds and optional tint."
   if tex_id <= 0 || w <= 0.0 || h <= 0.0 || u2 <= u1 || v2 <= v1 { return false }
   return draw_rect_tex_uv(x, y, w, h, tex_id, u1, v1, u2, v2,
      _color_at(tint, 0, 1.0), _color_at(tint, 1, 1.0), _color_at(tint, 2, 1.0), _color_at(tint, 3, 1.0))
}

fn draw_underline(f64 x, f64 y, f64 width, f64 thickness, any color=WHITE) bool {
   "Draws a solid horizontal underline centered on y."
   if width <= 0.0 || thickness <= 0.0 { return false }
   return draw_rect(x, y - thickness * 0.5, width, thickness, color)
}

fn draw_squiggly_underline(f64 x, f64 y, f64 width, f64 amplitude=2.0, f64 period=6.0, f64 thickness=1.0, any color=WHITE) bool {
   "Draws a tessellated wavy underline, useful for spelling and diagnostic marks."
   if width <= 0.0 || period <= 0.0 || thickness <= 0.0 { return false }
   mut points = []
   def step = max(1.0, period / 8.0)
   mut px = 0.0
   while px < width {
      def py = y + amplitude * sin((px / period) * 6.283185307179586)
      points = points + [[x + px, py]]
      px = min(width, px + step)
   }
   points = points + [[x + width, y + amplitude * sin((width / period) * 6.283185307179586)]]
   return draw_polyline(points, color, thickness)
}

fn draw_shader_rect(f64 x, f64 y, f64 w, f64 h, any pipe_override, any pc_ptr=0, int pc_size=0, int pc_offset=64) bool {
   "Draws a rectangle using a custom shader pipeline directly, bypassing standard UI batching."
   if !pipe_override || w <= 0.0 || h <= 0.0 { return false }
   if _backend == BACKEND_VK {
      return lib_vkr._vk_draw_shader_rect(x, y, w, h, pipe_override, pc_ptr, pc_size, pc_offset)
   }
   if _backend == BACKEND_GL {
      ; GL uses fixed-function fallback for custom shader rects (legacy backend)
      bind_pipeline(pipe_override)
      def res = lib_glr.draw_rect_tex_uv(x, y, w, h, -1, 0.0, 0.0, 1.0, 1.0, 1.0, 1.0, 1.0, 1.0)
      reset_pipeline()
      return res
   }
   false
}

fn draw_rect_tex_uv_rot(
   f64 cx,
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
   f64 a
) bool {
   "Draws a rotated textured rectangle around center with custom UV coordinates."
   if tex_id <= 0 || w <= 0.0 || h <= 0.0 { return false }
   if _backend == BACKEND_VK { lib_vkr.draw_rect_tex_uv_rot(cx, cy, w, h, rot_deg, tex_id, u1, v1, u2, v2, r, g, b, a) return true }
   if _backend == BACKEND_GL { lib_glr.draw_rect_tex_uv_rot(cx, cy, w, h, rot_deg, tex_id, u1, v1, u2, v2, r, g, b, a) return true }
   false
}

fn draw_rect_lines(f64 x, f64 y, f64 w, f64 h, any color, f64 thickness=0.02) bool {
   "Draws the outline of a rectangle."
   if _backend == BACKEND_VK {
      def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
      def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
      lib_vkr.draw_rect_lines_2d(x, y, w, h, thickness, r, g, b, a)
      return true
   }
   if _backend == BACKEND_GL {
      lib_glr.draw_rect_outline_fast(x, y, w, h, _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true), thickness)
      return true
   }
   draw_line_2d(x, y, x + w, y, color, thickness)
   draw_line_2d(x + w, y, x + w, y + h, color, thickness)
   draw_line_2d(x + w, y + h, x, y + h, color, thickness)
   draw_line_2d(x, y + h, x, y, color, thickness)
   true
}

fn _draw_filled_fan_fallback(
   f64 cx,
   f64 cy,
   f64 rx,
   f64 ry,
   int segments,
   f64 rot,
   f64 r,
   f64 g,
   f64 b,
   f64 alpha
)  bool {
   if segments < 3 { segments = 3 }
   def verts = _shape_scratch_alloc(segments * 3 * VERTEX_STRIDE)
   if !verts { return false }
   mut vi, i = 0, 0
   while i < segments {
      def a0, a1 = rot + (float(i) / float(segments)) * TAU, rot + (float(i + 1) / float(segments)) * TAU
      vi = _store_fan_tri_c4(verts, vi, cx, cy,
         cx + cos(a0) * rx, cy + sin(a0) * ry,
         cx + cos(a1) * rx, cy + sin(a1) * ry,
         r, g, b, alpha)
      i += 1
   }
   _draw_triangles_impl(verts, segments, false)
   ; Ensure center pixel is filled (triangle fan can miss it due to FP precision)
   if _backend == BACKEND_MOCK {
      def c = _cpu_pack_color(r, g, b, alpha)
      def ix = int(cx)
      def iy = int(cy)
      if ix >= 0 && ix < _cpu_w && iy >= 0 && iy < _cpu_h {
         _cpu_put(ix, iy, c)
      }
   }
   true
}

fn draw_circle(f64 cx, f64 cy, f64 radius, any color, int segments=256) bool {
   "Draws a filled circle. Reuses edge points to minimize trig calls."
   if radius <= 0 { return false }
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if _backend == BACKEND_VK {
      lib_vkr.draw_circle_sdf(cx, cy, radius, r, g, b, a)
      return true
   }
   if _backend == BACKEND_GL {
      return lib_glr.draw_fan_2d(cx, cy, radius, radius, segments, 0.0, TAU, r, g, b, a)
   }
   _draw_filled_fan_fallback(cx, cy, radius, radius, segments, 0.0, r, g, b, a)
}

fn _draw_ring_sector_fallback(
   f64 cx,
   f64 cy,
   f64 inner_radius,
   f64 outer_radius,
   f64 start_rad,
   f64 span_rad,
   int steps,
   f64 r,
   f64 g,
   f64 b,
   f64 a
) bool {
   if steps < 1 { steps = 1 }
   def tri_count = steps * 2
   def verts = _shape_scratch_alloc(tri_count * 3 * VERTEX_STRIDE)
   if !verts { return false }
   mut vi, i = 0, 0
   while i < steps {
      def a0 = start_rad + (span_rad * float(i) / float(steps))
      def a1 = start_rad + (span_rad * float(i + 1) / float(steps))
      def ix0, iy0 = cx + cos(a0) * inner_radius, cy + sin(a0) * inner_radius
      def ix1, iy1 = cx + cos(a1) * inner_radius, cy + sin(a1) * inner_radius
      def ox0, oy0 = cx + cos(a0) * outer_radius, cy + sin(a0) * outer_radius
      def ox1, oy1 = cx + cos(a1) * outer_radius, cy + sin(a1) * outer_radius
      _store_v3_c4(verts, vi, ox0, oy0, 0.0, r, g, b, a) _store_v3_c4(verts, vi + 1, ix0, iy0, 0.0, r, g, b, a)
      _store_v3_c4(verts, vi + 2, ox1, oy1, 0.0, r, g, b, a) _store_v3_c4(verts, vi + 3, ix0, iy0, 0.0, r, g, b, a)
      _store_v3_c4(verts, vi + 4, ix1, iy1, 0.0, r, g, b, a) _store_v3_c4(verts, vi + 5, ox1, oy1, 0.0, r, g, b, a)
      vi += 6
      i += 1
   }
   _draw_triangles_impl(verts, tri_count, false)
   true
}

fn draw_ring(f64 cx, f64 cy, f64 inner_radius, f64 outer_radius, any color, int segments=256) bool {
   "Draws a filled ring(donut)."
   def normalized_inner = max(0.0, inner_radius)
   def ring_width = outer_radius - normalized_inner
   if ring_width <= 0.0 { return false }
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if _backend == BACKEND_VK {
      lib_vkr.draw_ring_sdf(cx, cy, normalized_inner, outer_radius, r, g, b, a)
      return true
   }
   if _backend == BACKEND_GL {
      return lib_glr.draw_ring_2d(cx, cy, normalized_inner, outer_radius, segments, r, g, b, a)
   }
   _draw_ring_sector_fallback(cx, cy, normalized_inner, outer_radius, 0.0, TAU, segments, r, g, b, a)
}

fn draw_circle_lines(f64 cx, f64 cy, f64 radius, any color, f64 thickness=0.02, int segments=256) bool {
   "Draws the outline of a circle."
   draw_ring(cx, cy, max(0.0, radius - thickness / 2.0), radius + thickness / 2.0, color, segments)
}

fn draw_circle_v(any center, f64 radius, any color) bool {
   "Draws a filled circle from a vector-like center."
   draw_circle(float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0)), radius, color)
}

fn draw_circle_lines_v(any center, f64 radius, any color, f64 thickness=1.0) bool {
   "Draws a circle outline from a vector-like center."
   draw_circle_lines(float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0)), radius, color, thickness)
}

fn draw_circle_sector(any center, f64 radius, f64 start_deg, f64 end_deg, int segments, any color) bool {
   "Draws a filled circle sector."
   draw_sector(float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0)), 0.0, radius, start_deg, end_deg, color, segments)
}

fn draw_circle_sector_lines(any center, f64 radius, f64 start_deg, f64 end_deg, int segments, any color, f64 thickness=1.0) bool {
   "Draws a circle sector outline."
   def cx, cy = float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0))
   draw_arc(cx, cy, radius, start_deg, end_deg, color, thickness, segments)
   def a0, a1 = start_deg * PI / 180.0, end_deg * PI / 180.0
   draw_line_2d(cx, cy, cx + cos(a0) * radius, cy + sin(a0) * radius, color, thickness)
   draw_line_2d(cx, cy, cx + cos(a1) * radius, cy + sin(a1) * radius, color, thickness)
   true
}

fn _draw_filled_fan_2d(f64 cx, f64 cy, f64 rx, f64 ry, int segments, any color, f64 rot=0.0) bool {
   if rx <= 0 || ry <= 0 { return false }
   if segments < 3 { segments = 3 }
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, alpha = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if _backend == BACKEND_VK {
      lib_vkr.draw_fan_2d(cx, cy, rx, ry, segments, rot, TAU, r, g, b, alpha)
      return true
   }
   _draw_filled_fan_fallback(cx, cy, rx, ry, segments, rot, r, g, b, alpha)
}

fn draw_polygon(f64 cx, f64 cy, int sides, f64 radius, any color, f64 rotation_deg=0.0) bool {
   "Draws a regular filled polygon."
   if sides < 3 { sides = 3 }
   _draw_filled_fan_2d(cx, cy, radius, radius, sides, color, rotation_deg * PI / 180.0)
}

fn draw_ellipse(f64 cx, f64 cy, f64 rx, f64 ry, any color, int segments=256) bool {
   "Draws a filled ellipse."
   _draw_filled_fan_2d(cx, cy, rx, ry, segments, color, 0.0)
}

fn draw_ellipse_v(any center, f64 rx, f64 ry, any color, int segments=256) bool {
   "Draws a filled ellipse from a vector-like center."
   draw_ellipse(float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0)), rx, ry, color, segments)
}

fn _draw_radial_polyline_fallback(
   f64 cx,
   f64 cy,
   f64 rx,
   f64 ry,
   f64 start_rad,
   f64 span_rad,
   int steps,
   any color,
   f64 thickness,
   bool closed=false
) bool {
   if steps < 1 { steps = 1 }
   def limit = closed ? steps : steps + 1
   if limit <= 1 { return true }
   def f64 first_x = cx + cos(start_rad) * rx
   def f64 first_y = cy + sin(start_rad) * ry
   mut f64 prev_x = first_x
   mut f64 prev_y = first_y
   mut int i = 1
   while i < limit {
      def angle = start_rad + (span_rad * float(i) / float(steps))
      def f64 cur_x = cx + cos(angle) * rx
      def f64 cur_y = cy + sin(angle) * ry
      draw_line_2d(prev_x, prev_y, cur_x, cur_y, color, thickness)
      prev_x = cur_x
      prev_y = cur_y
      i += 1
   }
   if closed {
      draw_line_2d(prev_x, prev_y, first_x, first_y, color, thickness)
   }
   true
}

fn draw_rect_lines_ex(any rec, f64 thickness, any color) bool {
   "Draws a rectangle outline from a rectangle value."
   draw_rect_lines(rect_x(rec), rect_y(rec), rect_w(rec), rect_h(rec), color, thickness)
}

fn draw_ellipse_lines(f64 cx, f64 cy, f64 rx, f64 ry, any color, f64 thickness=0.02, int segments=72) bool {
   "Draws the outline of an ellipse."
   if rx <= 0 || ry <= 0 { return false }
   if segments < 8 { segments = 8 }
   if _backend == BACKEND_VK {
      def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
      def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
      lib_vkr.draw_ellipse_lines_2d(cx, cy, rx, ry, thickness, segments, r, g, b, a)
      return true
   }
   _draw_radial_polyline_fallback(cx, cy, rx, ry, 0.0, TAU, segments, color, thickness, true)
}

fn draw_ellipse_lines_v(any center, f64 rx, f64 ry, any color, f64 thickness=1.0, int segments=72) bool {
   "Draws an ellipse outline from a vector-like center."
   draw_ellipse_lines(float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0)), rx, ry, color, thickness, segments)
}

fn draw_arc(f64 cx, f64 cy, f64 radius, f64 start_deg, f64 end_deg, any color, f64 thickness=0.02, int segments=32) bool {
   "Draws an arc segment outline."
   if radius <= 0 { return false }
   if end_deg < start_deg { def t = start_deg start_deg = end_deg end_deg = t }
   def span = end_deg - start_deg
   if span <= 0 { return false }
   mut steps = max(2, int((float(segments) * span) / 360.0))
   def start = start_deg * PI / 180.0
   def span_rad = span * PI / 180.0
   if _backend == BACKEND_VK {
      def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
      def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
      lib_vkr.draw_arc_2d(cx, cy, radius, start, span_rad, thickness, steps, r, g, b, a)
      return true
   }
   _draw_radial_polyline_fallback(cx, cy, radius, radius, start, span_rad, steps, color, thickness, false)
}

fn draw_sector(
   f64 cx,
   f64 cy,
   f64 inner_radius,
   f64 outer_radius,
   f64 start_deg,
   f64 end_deg,
   any color,
   int segments=32
) bool {
   "Draws a filled sector(pie slice/ring segment)."
   ;; 0.0, not 0: older compilers kept an int 0 assigned in a branch raw,
   ;; and the next compare read the f64 bits as an integer (no sector drew).
   if inner_radius < 0.0 { inner_radius = 0.0 }
   if outer_radius <= inner_radius { return false }
   if end_deg < start_deg { def t = start_deg start_deg = end_deg end_deg = t }
   def span = end_deg - start_deg
   if span <= 0 { return false }
   mut steps = max(1, int((float(segments) * span) / 360.0))
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   def start = start_deg * PI / 180.0
   def span_rad = span * PI / 180.0
   if _backend == BACKEND_VK {
      lib_vkr.draw_sector_2d(cx, cy, inner_radius, outer_radius, start, span_rad, steps, r, g, b, a)
      return true
   }
   _draw_ring_sector_fallback(cx, cy, inner_radius, outer_radius, start, span_rad, steps, r, g, b, a)
}

fn draw_ring_lines(any center, f64 inner_radius, f64 outer_radius, f64 start_deg, f64 end_deg, int segments, any color, f64 thickness=1.0) bool {
   "Draws the outline of a ring sector."
   def cx, cy = float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0))
   draw_arc(cx, cy, inner_radius, start_deg, end_deg, color, thickness, segments)
   draw_arc(cx, cy, outer_radius, start_deg, end_deg, color, thickness, segments)
   def a0, a1 = start_deg * PI / 180.0, end_deg * PI / 180.0
   draw_line_2d(cx + cos(a0) * inner_radius, cy + sin(a0) * inner_radius, cx + cos(a0) * outer_radius, cy + sin(a0) * outer_radius, color, thickness)
   draw_line_2d(cx + cos(a1) * inner_radius, cy + sin(a1) * inner_radius, cx + cos(a1) * outer_radius, cy + sin(a1) * outer_radius, color, thickness)
   true
}

fn draw_triangle_lines(any v1, any v2, any v3, any color, f64 thickness=1.0) bool {
   "Draws a triangle outline."
   draw_line_ex(v1, v2, thickness, color)
   draw_line_ex(v2, v3, thickness, color)
   draw_line_ex(v3, v1, thickness, color)
   true
}

fn draw_triangle_fan(list points, any color) bool {
   "Draws a triangle fan where points[0] is the center."
   if !is_list(points) || points.len < 3 { return false }
   mut tris = list((points.len - 2) * 3)
   mut i = 1
   while i + 1 < points.len {
      tris = tris.append([vector.at(points[0], 0, 0.0), vector.at(points[0], 1, 0.0), 0.0])
      tris = tris.append([vector.at(points[i], 0, 0.0), vector.at(points[i], 1, 0.0), 0.0])
      tris = tris.append([vector.at(points[i + 1], 0, 0.0), vector.at(points[i + 1], 1, 0.0), 0.0])
      i += 1
   }
   draw_triangles(tris, color)
}

fn draw_triangle_strip(list points, any color) bool {
   "Draws a triangle strip."
   if !is_list(points) || points.len < 3 { return false }
   mut tris = list((points.len - 2) * 3)
   mut i = 0
   while i + 2 < points.len {
      def a = (i % 2 == 0) ? points[i] : points[i + 1]
      def b = (i % 2 == 0) ? points[i + 1] : points[i]
      def c = points[i + 2]
      tris = tris.append([vector.at(a, 0, 0.0), vector.at(a, 1, 0.0), 0.0])
      tris = tris.append([vector.at(b, 0, 0.0), vector.at(b, 1, 0.0), 0.0])
      tris = tris.append([vector.at(c, 0, 0.0), vector.at(c, 1, 0.0), 0.0])
      i += 1
   }
   draw_triangles(tris, color)
}

fn draw_poly(any center, int sides, f64 radius, f64 rotation_deg, any color) bool {
   "Draws a regular filled polygon."
   draw_polygon(float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0)), sides, radius, color, rotation_deg)
}

fn draw_poly_lines(any center, int sides, f64 radius, f64 rotation_deg, any color, f64 thickness=1.0) bool {
   "Draws a regular polygon outline."
   draw_poly_lines_ex(center, sides, radius, rotation_deg, thickness, color)
}

fn draw_poly_lines_ex(any center, int sides, f64 radius, f64 rotation_deg, f64 thickness, any color) bool {
   "Draws a regular polygon outline with explicit thickness."
   sides = max(3, int(sides))
   def cx, cy = float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0))
   def rot = rotation_deg * PI / 180.0
   mut pts = list(sides)
   mut i = 0
   while i < sides {
      def a = rot + TAU * float(i) / float(sides)
      pts = pts.append([cx + cos(a) * radius, cy + sin(a) * radius])
      i += 1
   }
   i = 0
   while i < sides {
      draw_line_ex(pts[i], pts[(i + 1) % sides], thickness, color)
      i += 1
   }
   true
}

fn check_collision_recs(any a, any b) bool {
   "Returns true when two rectangles overlap."
   rect_x(a) < rect_x(b) + rect_w(b) && rect_x(a) + rect_w(a) > rect_x(b) &&
   rect_y(a) < rect_y(b) + rect_h(b) && rect_y(a) + rect_h(a) > rect_y(b)
}

fn check_collision_circles(any center1, f64 radius1, any center2, f64 radius2) bool {
   "Returns true when two circles overlap."
   def dx = float(vector.at(center2, 0, 0.0)) - float(vector.at(center1, 0, 0.0))
   def dy = float(vector.at(center2, 1, 0.0)) - float(vector.at(center1, 1, 0.0))
   def r = radius1 + radius2
   dx * dx + dy * dy <= r * r
}

fn check_collision_point_rec(any point, any rec) bool {
   "Returns true when a point lies inside a rectangle."
   def px, py = float(vector.at(point, 0, 0.0)), float(vector.at(point, 1, 0.0))
   px >= rect_x(rec) && px <= rect_x(rec) + rect_w(rec) && py >= rect_y(rec) && py <= rect_y(rec) + rect_h(rec)
}

fn check_collision_point_circle(any point, any center, f64 radius) bool {
   "Returns true when a point lies inside a circle."
   def dx = float(vector.at(point, 0, 0.0)) - float(vector.at(center, 0, 0.0))
   def dy = float(vector.at(point, 1, 0.0)) - float(vector.at(center, 1, 0.0))
   dx * dx + dy * dy <= radius * radius
}

fn check_collision_circle_rec(any center, f64 radius, any rec) bool {
   "Returns true when a circle overlaps a rectangle."
   def cx, cy = float(vector.at(center, 0, 0.0)), float(vector.at(center, 1, 0.0))
   def rx, ry, rw, rh = rect_x(rec), rect_y(rec), rect_w(rec), rect_h(rec)
   def nx = max(rx, min(cx, rx + rw))
   def ny = max(ry, min(cy, ry + rh))
   def dx, dy = cx - nx, cy - ny
   dx * dx + dy * dy <= radius * radius
}

fn check_collision_point_triangle(any p, any a, any b, any c) bool {
   "Returns true when a point lies inside a triangle."
   def px, py = float(vector.at(p, 0, 0.0)), float(vector.at(p, 1, 0.0))
   def ax, ay = float(vector.at(a, 0, 0.0)), float(vector.at(a, 1, 0.0))
   def bx, by = float(vector.at(b, 0, 0.0)), float(vector.at(b, 1, 0.0))
   def cx, cy = float(vector.at(c, 0, 0.0)), float(vector.at(c, 1, 0.0))
   def d1 = (px - bx) * (ay - by) - (ax - bx) * (py - by)
   def d2 = (px - cx) * (by - cy) - (bx - cx) * (py - cy)
   def d3 = (px - ax) * (cy - ay) - (cx - ax) * (py - ay)
   def has_neg = d1 < 0.0 || d2 < 0.0 || d3 < 0.0
   def has_pos = d1 > 0.0 || d2 > 0.0 || d3 > 0.0
   !(has_neg && has_pos)
}

fn check_collision_point_line(any p, any a, any b, int threshold=1) bool {
   "Returns true when a point is within threshold pixels of a line segment."
   def px, py = float(vector.at(p, 0, 0.0)), float(vector.at(p, 1, 0.0))
   def ax, ay = float(vector.at(a, 0, 0.0)), float(vector.at(a, 1, 0.0))
   def bx, by = float(vector.at(b, 0, 0.0)), float(vector.at(b, 1, 0.0))
   def dx, dy = bx - ax, by - ay
   def len2 = dx * dx + dy * dy
   if len2 <= 0.0000001 { return check_collision_point_circle(p, a, float(threshold)) }
   mut t = ((px - ax) * dx + (py - ay) * dy) / len2
   if t < 0.0 { t = 0.0 }
   if t > 1.0 { t = 1.0 }
   def qx, qy = ax + dx * t, ay + dy * t
   def ex, ey = px - qx, py - qy
   ex * ex + ey * ey <= float(threshold * threshold)
}

fn check_collision_lines(any a0, any a1, any b0, any b1) any {
   "Returns the line intersection point as vec2, or nil when segments do not intersect."
   def x1, y1 = float(vector.at(a0, 0, 0.0)), float(vector.at(a0, 1, 0.0))
   def x2, y2 = float(vector.at(a1, 0, 0.0)), float(vector.at(a1, 1, 0.0))
   def x3, y3 = float(vector.at(b0, 0, 0.0)), float(vector.at(b0, 1, 0.0))
   def x4, y4 = float(vector.at(b1, 0, 0.0)), float(vector.at(b1, 1, 0.0))
   def den = (x1 - x2) * (y3 - y4) - (y1 - y2) * (x3 - x4)
   if abs(den) <= 0.0000001 { return nil }
   def t = ((x1 - x3) * (y3 - y4) - (y1 - y3) * (x3 - x4)) / den
   def u = ((x1 - x3) * (y1 - y2) - (y1 - y3) * (x1 - x2)) / den
   if t < 0.0 || t > 1.0 || u < 0.0 || u > 1.0 { return nil }
   vector.vec2(x1 + t * (x2 - x1), y1 + t * (y2 - y1))
}

fn get_collision_rec(any a, any b) dict {
   "Returns the overlap rectangle for two rectangles, or an empty rectangle."
   def x1 = max(rect_x(a), rect_x(b))
   def y1 = max(rect_y(a), rect_y(b))
   def x2 = min(rect_x(a) + rect_w(a), rect_x(b) + rect_w(b))
   def y2 = min(rect_y(a) + rect_h(a), rect_y(b) + rect_h(b))
   if x2 <= x1 || y2 <= y1 { return rect(0.0, 0.0, 0.0, 0.0) }
   rect(x1, y1, x2 - x1, y2 - y1)
}

fn draw_rect_rounded_sdf(f64 x, f64 y, f64 w, f64 h, f64 radius, any color) bool {
   "Draws a smooth filled rectangle with rounded corners."
   if w <= 0 || h <= 0 { return false }
   if radius <= 0 { return draw_rect(x, y, w, h, color) }
   def max_r = min(w, h) / 2.0
   if radius > max_r { radius = max_r }
   if _backend == BACKEND_VK {
      def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
      def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
      return lib_vkr.draw_rounded_rect_sdf(x, y, w, h, radius, r, g, b, a)
   }
   ;; One chord per ~0.06 px of radial error at UI sizes. This affects
   ;; only the SDF fallback, never an explicit segment count.
   def int segments=radius<=2.0 ? 16 : (radius<=6.0 ? 24 : (radius<=12.0 ? 32 : 48))
   draw_rect_rounded(x, y, w, h, radius, color, segments)
}

fn draw_glass_panel(f64 x, f64 y, f64 w, f64 h, f64 radius, any color,
   f64 blur=8.0, f64 refraction=1.5, f64 rim_width=1.5, f64 rim_strength=0.28) bool {
   "Draws a frosted rounded glass panel. Vulkan samples the current framebuffer; other backends draw a translucent rounded tint and rim."
   if w <= 0.0 || h <= 0.0 { return false }
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 0.78)
   if _backend == BACKEND_VK {
      return lib_vkr.draw_glass_panel(x, y, w, h, radius, r, g, b, a, blur, refraction, rim_width, rim_strength)
   }
   def tint = [r, g, b, min(a, 0.42)]
   draw_rect_rounded_sdf(x, y, w, h, radius, tint)
   draw_rect_rounded_sdf_outline(x, y, w, h, radius, max(0.5, rim_width), [1.0, 1.0, 1.0, min(0.65, rim_strength)])
   true
}

mut _sdf_outline_rect = [0.0, 0.0, 0.0, 0.0]

fn draw_rect_rounded_sdf_outline(f64 x, f64 y, f64 w, f64 h, f64 radius, f64 thickness, any color) bool {
   "Draws a rounded-rectangle outline. Vulkan evaluates the stroke in its SDF; OpenGL and software use the rounded line mesh."
   if w <= 0.0 || h <= 0.0 || thickness <= 0.0 { return false }
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if a <= 0.0 { return false }
   if _backend == BACKEND_VK && radius > 0.0 {
      return lib_vkr.draw_rounded_rect_outline_sdf(x, y, w, h, radius, thickness, r, g, b, a)
   }
   if radius <= 0.0 { return draw_rect_lines(x, y, w, h, color, thickness) }
   ;; The line mesh is centred on its path. The Vulkan stroke lies inside the
   ;; rectangle, so move the path in by half a stroke.
   def f64 inset = min(thickness, min(w, h)) * 0.5
   _sdf_outline_rect[0] = x + inset
   _sdf_outline_rect[1] = y + inset
   _sdf_outline_rect[2] = w - inset * 2.0
   _sdf_outline_rect[3] = h - inset * 2.0
   draw_rect_rounded_lines_ex(_sdf_outline_rect, max(0.5, radius - inset), 48, thickness, color)
}

fn draw_rect_rounded_sdf_outline_clipped(f64 x, f64 y, f64 w, f64 h, f64 radius, f64 thickness, any color, any clip) bool {
   "Draws a rounded-rectangle outline whose pixels are clipped to `clip` [x, y, w, h]."
   if w <= 0.0 || h <= 0.0 || thickness <= 0.0 { return false }
   if !is_list(clip) || clip.len < 4 { return draw_rect_rounded_sdf_outline(x, y, w, h, radius, thickness, color) }
   def cx = max(x, float(clip.get(0, 0.0)))
   def cy = max(y, float(clip.get(1, 0.0)))
   def cx1 = min(x + w, float(clip.get(0, 0.0)) + max(0.0, float(clip.get(2, 0.0))))
   def cy1 = min(y + h, float(clip.get(1, 0.0)) + max(0.0, float(clip.get(3, 0.0))))
   if cx1 <= cx || cy1 <= cy { return false }
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if a <= 0.0 { return false }
   if _backend == BACKEND_VK && radius > 0.0 {
      return lib_vkr.draw_rounded_rect_outline_sdf_clipped(x, y, w, h, radius, thickness, r, g, b, a, clip)
   }
   scissor_push(cx, cy, cx1 - cx, cy1 - cy)
   def ok = draw_rect_rounded_sdf_outline(x, y, w, h, radius, thickness, color)
   scissor_pop()
   ok
}

fn draw_rect_rounded_sdf_clipped(f64 x, f64 y, f64 w, f64 h, f64 radius, any color, any clip) bool {
   "Draws a rounded SDF rect clipped to `clip` [x, y, w, h] and restores the previous scissor."
   if !is_list(clip) || clip.len < 4 { return draw_rect_rounded_sdf(x, y, w, h, radius, color) }
   def cx = max(x, float(clip.get(0, 0.0)))
   def cy = max(y, float(clip.get(1, 0.0)))
   def cx1 = min(x + w, float(clip.get(0, 0.0)) + max(0.0, float(clip.get(2, 0.0))))
   def cy1 = min(y + h, float(clip.get(1, 0.0)) + max(0.0, float(clip.get(3, 0.0))))
   if cx1 <= cx || cy1 <= cy { return false }
   if _backend == BACKEND_VK && radius > 0.0 {
      def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
      def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
      return lib_vkr.draw_rounded_rect_sdf_clipped(x, y, w, h, radius, r, g, b, a, clip)
   }
   scissor_push(cx, cy, cx1 - cx, cy1 - cy)
   def ok = draw_rect_rounded_sdf(x, y, w, h, radius, color)
   scissor_pop()
   ok
}

fn _draw_shadow_mesh(f64 cx, f64 cy, f64 hw, f64 hh, f64 radius, f64 blur, f64 r, f64 g, f64 b, f64 a) bool {
   ;; Draw the solid interior and a non-overlapping strip for each coverage
   ;; interval. A stack of translucent rounded rectangles would blend the
   ;; same pixel repeatedly and produce a different shadow color.
   def int arc_steps = 8
   def int perimeter = 4 * (arc_steps + 1)
   def int bands = 6
   def int vertex_bytes = perimeter * (3 + bands * 6) * VERTEX_STRIDE
   def ptr vertices = _shape_scratch_alloc(vertex_bytes + (bands + 1) * 4)
   if !vertices { return false }
   def ptr colors = vertices + vertex_bytes
   mut int k = 0
   while k <= bands {
      def f64 t = float(k) / float(bands)
      store32(colors, render_shared.pack_rgba_u32(r, g, b, a * (1.0 - t * t * (3.0 - 2.0 * t))), k * 4)
      k += 1
   }
   def f64 inner = -float(min(1.0, min(hw, hh)))
   def f64 step = (float(max(0.5, min(blur, 2048.0))) + 1.0 - inner) / float(bands)
   def f64 angle_step = 1.5707963267948966 / float(arc_steps)
   mut int edge = 0
   mut int at = 0
   while edge < perimeter {
      def int next = (edge + 1) % perimeter
      def int c0 = int(edge / (arc_steps + 1))
      def int c1 = int(next / (arc_steps + 1))
      def f64 angle0 = float(c0 * arc_steps + edge % (arc_steps + 1)) * angle_step
      def f64 angle1 = float(c1 * arc_steps + next % (arc_steps + 1)) * angle_step
      def f64 ux = float(cos(angle0))
      def f64 uy = float(sin(angle0))
      def f64 vx = float(cos(angle1))
      def f64 vy = float(sin(angle1))
      def f64 sx = c0 == 0 || c0 == 3 ? 1.0 : -1.0
      def f64 sy = c0 < 2 ? 1.0 : -1.0
      def f64 tx = c1 == 0 || c1 == 3 ? 1.0 : -1.0
      def f64 ty = c1 < 2 ? 1.0 : -1.0
      def f64 rr = max(0.0, radius + inner)
      mut f64 x0 = cx + sx * (hw + inner - rr) + ux * rr
      mut f64 y0 = cy + sy * (hh + inner - rr) + uy * rr
      mut f64 x1 = cx + tx * (hw + inner - rr) + vx * rr
      mut f64 y1 = cy + ty * (hh + inner - rr) + vy * rr
      mut int col0 = load32(colors, 0)
      render_shared.store_vertex64_typed(vertices, at, cx, cy, 0.0, 0.0, 0.0, col0)
      render_shared.store_vertex64_typed(vertices, at + 1, x0, y0, 0.0, 0.0, 0.0, col0)
      render_shared.store_vertex64_typed(vertices, at + 2, x1, y1, 0.0, 0.0, 0.0, col0)
      at += 3
      k = 1
      while k <= bands {
         def f64 d = inner + float(k) * step
         def f64 ro = max(0.0, radius + d)
         def f64 x2 = cx + sx * (hw + d - ro) + ux * ro
         def f64 y2 = cy + sy * (hh + d - ro) + uy * ro
         def f64 x3 = cx + tx * (hw + d - ro) + vx * ro
         def f64 y3 = cy + ty * (hh + d - ro) + vy * ro
         def int col1 = load32(colors, k * 4)
         render_shared.store_vertex64_typed(vertices, at, x0, y0, 0.0, 0.0, 0.0, col0)
         render_shared.store_vertex64_typed(vertices, at + 1, x2, y2, 0.0, 0.0, 0.0, col1)
         render_shared.store_vertex64_typed(vertices, at + 2, x3, y3, 0.0, 0.0, 0.0, col1)
         render_shared.store_vertex64_typed(vertices, at + 3, x0, y0, 0.0, 0.0, 0.0, col0)
         render_shared.store_vertex64_typed(vertices, at + 4, x3, y3, 0.0, 0.0, 0.0, col1)
         render_shared.store_vertex64_typed(vertices, at + 5, x1, y1, 0.0, 0.0, 0.0, col0)
         x0 = x2
         y0 = y2
         x1 = x3
         y1 = y3
         col0 = col1
         at += 6
         k += 1
      }
      edge += 1
   }
   _reset_material_state()
   draw_vertices(vertices, at)
}

fn draw_rect_rounded_shadow_sdf(f64 x, f64 y, f64 w, f64 h, f64 radius, f64 blur, f64 offset_x, f64 offset_y, any color) bool {
   "Draws a soft rounded-rectangle shadow. Vulkan evaluates its SDF in one quad; OpenGL and software interpolate a feather mesh."
   if !_active_win || w <= 0.0 || h <= 0.0 || blur <= 0.0 { return false }
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if a <= 0.0 { return false }
   if _backend == BACKEND_VK {
      return lib_vkr.draw_rounded_rect_shadow_sdf(x, y, w, h, radius, blur, offset_x, offset_y, r, g, b, a)
   }
   if _backend != BACKEND_GL && _backend != BACKEND_MOCK { return false }
   def f64 hw = w * 0.5
   def f64 hh = h * 0.5
   _draw_shadow_mesh(x + hw + offset_x, y + hh + offset_y, hw, hh, float(clamp(radius, 0.0, min(hw, hh))), blur, r, g, b, a)
}

fn draw_rect_rounded_shadow_sdf_clipped(f64 x, f64 y, f64 w, f64 h, f64 radius, f64 blur, f64 offset_x, f64 offset_y, any color, any clip) bool {
   "Draws a rounded shadow and clips its blurred pixels to `clip` [x, y, w, h]."
   if !is_list(clip) || clip.len < 4 || w <= 0.0 || h <= 0.0 || blur <= 0.0 { return false }
   def pad_x = blur * 2.0 + abs(offset_x)
   def pad_y = blur * 2.0 + abs(offset_y)
   def x0, y0 = x - pad_x + offset_x, y - pad_y + offset_y
   def x1, y1 = x + w + pad_x + offset_x, y + h + pad_y + offset_y
   def cx = max(x0, float(clip.get(0, 0.0)))
   def cy = max(y0, float(clip.get(1, 0.0)))
   def cx1 = min(x1, float(clip.get(0, 0.0)) + max(0.0, float(clip.get(2, 0.0))))
   def cy1 = min(y1, float(clip.get(1, 0.0)) + max(0.0, float(clip.get(3, 0.0))))
   if cx1 <= cx || cy1 <= cy { return false }
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if a <= 0.0 { return false }
   if _backend == BACKEND_VK {
      return lib_vkr.draw_rounded_rect_shadow_sdf(x, y, w, h, radius, blur, offset_x, offset_y, r, g, b, a, [cx, cy, cx1 - cx, cy1 - cy])
   }
   if _backend != BACKEND_GL && _backend != BACKEND_MOCK { return false }
   scissor_push(cx, cy, cx1 - cx, cy1 - cy)
   def ok = draw_rect_rounded_shadow_sdf(x, y, w, h, radius, blur, offset_x, offset_y, color)
   scissor_pop()
   ok
}

fn draw_rect_rounded_lines_ex(any rec, f64 radius, int segments, f64 thickness, any color) bool {
   "Draws a rounded rectangle outline from a rectangle value."
   def x, y, w, h = rect_x(rec), rect_y(rec), rect_w(rec), rect_h(rec)
   if w <= 0.0 || h <= 0.0 { return false }
   if radius <= 0.0 { return draw_rect_lines(x, y, w, h, color, thickness) }
   def max_r = min(w, h) * 0.5
   if radius > max_r { radius = max_r }
   if _backend == BACKEND_GL && lib_glr.draw_rounded_outline_2d(x,y,w,h,radius,segments,thickness,render_shared.color_u32(color)) { return true }
   draw_line_2d(x + radius, y, x + w - radius, y, color, thickness)
   draw_line_2d(x + radius, y + h, x + w - radius, y + h, color, thickness)
   draw_line_2d(x, y + radius, x, y + h - radius, color, thickness)
   draw_line_2d(x + w, y + radius, x + w, y + h - radius, color, thickness)
   mut int seg = segments
   if seg < 4 { seg = 4 }
   draw_arc(x + radius, y + radius, radius, 180.0, 270.0, color, thickness, seg)
   draw_arc(x + w - radius, y + radius, radius, 270.0, 360.0, color, thickness, seg)
   draw_arc(x + w - radius, y + h - radius, radius, 0.0, 90.0, color, thickness, seg)
   draw_arc(x + radius, y + h - radius, radius, 90.0, 180.0, color, thickness, seg)
   true
}

fn draw_rect_rounded_lines(any rec, f64 radius, int segments, any color) bool {
   "Draws a one-pixel rounded rectangle outline."
   draw_rect_rounded_lines_ex(rec, radius, segments, 1.0, color)
}

fn draw_star(f64 cx, f64 cy, f64 inner_radius, f64 outer_radius, int pts, any color, f64 rotation_deg=0.0) bool {
   "Draws a filled star shape."
   pts = max(2, int(pts))
   if inner_radius <= 0 { inner_radius = outer_radius * 0.5 }
   def total, rot = pts * 2, rotation_deg * PI / 180.0
   def r, g = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def b, a = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if _backend == BACKEND_VK {
      lib_vkr.draw_star_2d(cx, cy, inner_radius, outer_radius, pts, rot, r, g, b, a)
      return true
   }
   def verts = _shape_scratch_alloc(total * 3 * VERTEX_STRIDE)
   if !verts { return false }
   mut vi, i = 0, 0
   while i < total {
      def a0, a1 = rot + (float(i) / float(total)) * TAU, rot + (float(i + 1) / float(total)) * TAU
      mut r0, r1 = (i % 2 == 0) ? outer_radius : inner_radius, (i % 2 == 0) ? inner_radius : outer_radius
      vi = _store_fan_tri_c4(verts, vi, cx, cy,
         cx+cos(a0)*r0, cy+sin(a0)*r0,
         cx+cos(a1)*r1, cy+sin(a1)*r1,
         r, g, b, a)
      i += 1
   }
   _draw_triangles_impl(verts, total, false)
}

fn _draw_grid_static_buffer(any cached) bool {
   if !cached { return false }
   def owner = _static_buffer_backend(cached)
   if owner == "gl" || _backend == BACKEND_GL {
      lib_glr.bind_default_texture()
      lib_glr.set_vertex_color_mode(1)
      lib_glr.draw_static_buffer(cached)
      lib_glr.set_vertex_color_mode(0)
      return true
   }
   lib_vkr.bind_default_texture()
   lib_vkr.set_vertex_color_mode(1)
   lib_vkr.draw_static_buffer(cached)
   lib_vkr.set_vertex_color_mode(0)
   true
}

fn _static_buffer_tag() str {
   _backend == BACKEND_GL ? "gl" : "vk"
}

fn _static_cache_prefix() str {
   _static_buffer_tag() + ":"
}

fn _tag_static_buffer(any sbuf, str backend) any {
   if is_dict(sbuf) { sbuf["backend"] = backend }
   sbuf
}

fn _static_buffer_backend(any sbuf) str {
   if !is_dict(sbuf) { return "" }
   def b = sbuf.get("backend", "")
   if b == "gl" || b == "vk" { return b }
   if sbuf.get("memory", 0) || sbuf.get("imemory", 0) { return "vk" }
   if _backend == BACKEND_GL { return "gl" }
   "vk"
}

fn _create_static_buffer_backend(?ptr buf, int count) any {
   if !buf || count <= 0 { return 0 }
   if _backend == BACKEND_GL {
      return _tag_static_buffer(lib_glr.create_static_buffer(buf, count), "gl")
   }
   _tag_static_buffer(lib_vkr.create_static_buffer(buf, count), "vk")
}

fn _destroy_static_buffer_backend(any sbuf) bool {
   if !is_dict(sbuf) { return false }
   def owner = _static_buffer_backend(sbuf)
   if owner == "gl" {
      lib_glr.destroy_static_buffer(sbuf)
      return true
   }
   lib_vkr.destroy_static_buffer(sbuf)
   true
}

fn _draw_grid_lines(int slices, f64 spacing, any minor_col, any major_col, f64 thickness, f64 dx=0.0, f64 dz=0.0) bool {
   def extent = float(slices) * spacing
   if _backend == BACKEND_MOCK && _mvp_matrix {
      ;; Software path: pack colours once and draw from scalars, so a grid of
      ;; hundreds of lines allocates no endpoint lists per frame.
      def int minor = _cpu_pack_color_from(minor_col)
      def int major = _cpu_pack_color_from(major_col)
      def f64 px = max(thickness * float(min(_cpu_w, _cpu_h)) * 0.5, 1.0)
      mut j = 0 - slices
      while j <= slices {
         def f64 d = float(j) * spacing
         def int c = (j == 0) ? major : minor
         _cpu_line_world_xyz(dx - extent, 0.0, dz + d, dx + extent, 0.0, dz + d, c, px)
         _cpu_line_world_xyz(dx + d, 0.0, dz - extent, dx + d, 0.0, dz + extent, c, px)
         j += 1
      }
      return true
   }
   mut i = 0 - slices
   while i <= slices {
      def d = float(i) * spacing
      def col = (i == 0) ? major_col : minor_col
      _draw_line_impl([dx - extent, 0.0, dz + d], [dx + extent, 0.0, dz + d], col, thickness)
      _draw_line_impl([dx + d, 0.0, dz - extent], [dx + d, 0.0, dz + extent], col, thickness)
      i += 1
   }
   true
}

fn _grid_scale_alpha(int color_u32, f64 k) int {
   "Returns a packed colour with its alpha byte multiplied by `k`."
   def a = int(float((color_u32 >> 24) & 255) * clamp(k, 0.0, 1.0) + 0.5)
   ((a & 255) << 24) | (color_u32 & 0x00FFFFFF)
}

fn _grid_write_fading_segment(
   ptr p, int idx,
   f64 x1, f64 z1, f64 x2, f64 z2, f64 y,
   f64 thickness, int color_near, int color_far
) int {
   "Internal: writes one ground-plane line quad whose colour runs from `color_near` at(x1,z1) to `color_far` at(x2,z2)."
   def dx, dz = x2 - x1, z2 - z1
   def l = sqrt(dx * dx + dz * dz)
   if l == 0.0 { return idx }
   def nx, nz = -dz / l * (thickness * 0.5), dx / l * (thickness * 0.5)
   render_shared.push_vertex64(p + (idx + 0) * VERTEX_STRIDE, x1 + nx, y, z1 + nz, 0.0, 0.0, color_near, 0)
   render_shared.push_vertex64(p + (idx + 1) * VERTEX_STRIDE, x1 - nx, y, z1 - nz, 0.0, 0.0, color_near, 0)
   render_shared.push_vertex64(p + (idx + 2) * VERTEX_STRIDE, x2 - nx, y, z2 - nz, 0.0, 0.0, color_far, 0)
   render_shared.push_vertex64(p + (idx + 3) * VERTEX_STRIDE, x1 + nx, y, z1 + nz, 0.0, 0.0, color_near, 0)
   render_shared.push_vertex64(p + (idx + 4) * VERTEX_STRIDE, x2 - nx, y, z2 - nz, 0.0, 0.0, color_far, 0)
   render_shared.push_vertex64(p + (idx + 5) * VERTEX_STRIDE, x2 + nx, y, z2 + nz, 0.0, 0.0, color_far, 0)
   idx + 6
}

fn _grid_write_xz_fading_line_list(
   ptr buf, int idx, int slices, f64 spacing, f64 extent,
   f64 dx, f64 dz, int minor_col, int major_col, f64 y=0.0
) int {
   "Internal: writes the fading XZ grid as a line list(2 vertices per segment)."
   ;; Same fade as the quad grid, but rasterized as 1-pixel lines: the width is
   ;; constant on screen at every distance and resolution, so near lines no
   ;; longer fatten and far lines no longer break into dots.
   mut i = 0 - slices
   while i <= slices {
      def d = float(i) * spacing
      def t = float(i) / float(slices)
      def base = (i == 0) ? major_col : minor_col
      def mid = _grid_scale_alpha(base, 1.0 - t * t)
      def edge = _grid_scale_alpha(base, 0.0)
      render_shared.push_vertex64(buf + (idx + 0) * VERTEX_STRIDE, dx, y, dz + d, 0.0, 0.0, mid, 0)
      render_shared.push_vertex64(buf + (idx + 1) * VERTEX_STRIDE, dx - extent, y, dz + d, 0.0, 0.0, edge, 0)
      render_shared.push_vertex64(buf + (idx + 2) * VERTEX_STRIDE, dx, y, dz + d, 0.0, 0.0, mid, 0)
      render_shared.push_vertex64(buf + (idx + 3) * VERTEX_STRIDE, dx + extent, y, dz + d, 0.0, 0.0, edge, 0)
      render_shared.push_vertex64(buf + (idx + 4) * VERTEX_STRIDE, dx + d, y, dz, 0.0, 0.0, mid, 0)
      render_shared.push_vertex64(buf + (idx + 5) * VERTEX_STRIDE, dx + d, y, dz - extent, 0.0, 0.0, edge, 0)
      render_shared.push_vertex64(buf + (idx + 6) * VERTEX_STRIDE, dx + d, y, dz, 0.0, 0.0, mid, 0)
      render_shared.push_vertex64(buf + (idx + 7) * VERTEX_STRIDE, dx + d, y, dz + extent, 0.0, 0.0, edge, 0)
      idx += 8
      i += 1
   }
   idx
}

fn _draw_grid_static_lines(any cached) bool {
   if !cached { return false }
   def owner = _static_buffer_backend(cached)
   if owner == "gl" || _backend == BACKEND_GL {
      lib_glr.bind_default_texture()
      lib_glr.set_vertex_color_mode(1)
      lib_glr.draw_static_buffer(cached, true, 1.0)
      lib_glr.set_vertex_color_mode(0)
      return true
   }
   lib_vkr.bind_default_texture()
   lib_vkr.set_vertex_color_mode(1)
   lib_vkr.draw_static_buffer(cached, true, 1.0)
   lib_vkr.set_vertex_color_mode(0)
   true
}

fn _grid_screen_lines_enabled() bool {
   "Screen-space(1 px) grid lines; NY_UI_GRID_QUADS=1 restores world-width quads."
   !ui_profile.env_truthy_cached("NY_UI_GRID_QUADS")
}

fn _grid_write_xz_fading_lines(
   ptr buf, int idx, int slices, f64 spacing, f64 extent,
   f64 dx, f64 dz, f64 thickness, int minor_col, int major_col, f64 y=0.0
) int {
   "Internal: writes an XZ grid that fades to transparent toward its edge."
   ;; Each line is two quads meeting at its midpoint. The midpoint alpha falls
   ;; off with the line's distance from the grid centre and both ends are
   ;; transparent, so the far field dissolves instead of aliasing into dots
   ;; and the grid has no visible outer boundary.
   mut i = 0 - slices
   while i <= slices {
      def d = float(i) * spacing
      def t = float(i) / float(slices)
      def base = (i == 0) ? major_col : minor_col
      def mid = _grid_scale_alpha(base, 1.0 - t * t)
      def edge = _grid_scale_alpha(base, 0.0)
      idx = _grid_write_fading_segment(buf, idx, dx, dz + d, dx - extent, dz + d, y, thickness, mid, edge)
      idx = _grid_write_fading_segment(buf, idx, dx, dz + d, dx + extent, dz + d, y, thickness, mid, edge)
      idx = _grid_write_fading_segment(buf, idx, dx + d, dz, dx + d, dz - extent, y, thickness, mid, edge)
      idx = _grid_write_fading_segment(buf, idx, dx + d, dz, dx + d, dz + extent, y, thickness, mid, edge)
      i += 1
   }
   idx
}

fn _grid_write_xz_static_lines(
   ptr buf,
   int idx,
   int slices,
   f64 spacing,
   f64 extent,
   f64 dx,
   f64 dz,
   f64 thickness,
   int minor_col,
   int major_col,
   f64 y=0.0
) int {
   mut i = 0 - slices
   while i <= slices {
      def d = float(i) * spacing
      def col = (i == 0) ? major_col : minor_col
      idx = _grid_write_thick_line(buf, idx, dx - extent, y, dz + d, dx + extent, y, dz + d, thickness, col)
      idx = _grid_write_thick_line(buf, idx, dx + d, y, dz - extent, dx + d, y, dz + extent, thickness, col)
      i += 1
   }
   idx
}

fn draw_grid(
   int slices=10,
   f64 spacing=1.0,
   any minor_col=[0.3, 0.34, 0.4, 0.55],
   any major_col=[0.58, 0.62, 0.7, 0.95],
   f64 thickness=0.01
) bool {
   "Draws a grid on the ground plane(XZ)."
   slices = int(max(1, int(slices)))
   def f64 extent = float(slices) * spacing
   if _backend == BACKEND_VK || (_backend == BACKEND_GL && !lib_glr.capabilities().get("software_upload", false)) {
      def key = _static_cache_prefix() + _grid_cache_key(slices, spacing, thickness, minor_col, major_col)
      mut any cached = _grid_cache.get(key, 0)
      if !cached {
         def int minor = _pack_color_from(minor_col, 0.3, 0.3, 0.3, 0.55)
         def int major = _pack_color_from(major_col, 0.58, 0.62, 0.7, 0.95)
         def int line_count = (slices * 2 + 1) * 2
         def int vert_count = line_count * 6
         def buf = malloc(vert_count * VERTEX_STRIDE)
         if !buf { return false }
         def int idx = _grid_write_xz_static_lines(buf, 0, slices, spacing, extent, 0.0, 0.0, thickness, minor, major)
         cached = _create_static_buffer_backend(buf, idx)
         free(buf)
         _grid_cache[key] = cached
      }
      _draw_grid_static_buffer(cached)
      return true
   }
   _draw_grid_lines(slices, spacing, minor_col, major_col, thickness)
}

fn draw_grid_pair(
   int fine_slices, f64 fine_spacing, any fine_minor_col, any fine_major_col, f64 fine_thickness,
   int coarse_slices, f64 coarse_spacing, any coarse_minor_col, any coarse_major_col, f64 coarse_thickness,
   f64 coarse_dx=0.0, f64 coarse_dz=0.0, bool fade=false
) bool {
   "Draws fine+coarse XZ grids as one cached static buffer. With `fade`, lines dissolve toward the grid edge on GPU backends."
   fine_slices = int(max(1, int(fine_slices)))
   coarse_slices = int(max(1, int(coarse_slices)))
   if _backend == BACKEND_VK || (_backend == BACKEND_GL && !lib_glr.capabilities().get("software_upload", false)) {
      def int fine_minor = _pack_color_from(fine_minor_col, 0.3, 0.3, 0.3, 0.55)
      def int fine_major = _pack_color_from(fine_major_col, 0.58, 0.62, 0.7, 0.95)
      def int coarse_minor = _pack_color_from(coarse_minor_col, 0.3, 0.3, 0.3, 0.55)
      def int coarse_major = _pack_color_from(coarse_major_col, 0.58, 0.62, 0.7, 0.95)
      def f64 rdx = float(int(float(coarse_dx) * 1000.0)) / 1000.0
      def f64 rdz = float(int(float(coarse_dz) * 1000.0)) / 1000.0
      mut key = "pair:" + to_str(fine_slices)
      + ":" + to_str(fine_spacing)
      + ":" + to_str(fine_thickness)
      + ":" + to_str(fine_minor)
      + ":" + to_str(fine_major)
      + ":" + to_str(coarse_slices)
      + ":" + to_str(coarse_spacing)
      + ":" + to_str(coarse_thickness)
      + ":" + to_str(coarse_minor)
      + ":" + to_str(coarse_major)
      + ":" + to_str(rdx)
      + ":" + to_str(rdz)
      + (fade ? ":fade" : "")
      + ((fade && _grid_screen_lines_enabled()) ? ":px" : "")
      key = _static_cache_prefix() + key
      mut any cached = _grid_cache.get(key, 0)
      if !cached {
         def f64 fine_extent = float(fine_slices) * float(fine_spacing)
         def f64 coarse_extent = float(coarse_slices) * float(coarse_spacing)
         def int fine_lines = (fine_slices * 2 + 1) * 2
         def int coarse_lines = (coarse_slices * 2 + 1) * 2
         def int vert_count = (fine_lines + coarse_lines) * (fade ? 12 : 6)
         def buf = malloc(vert_count * VERTEX_STRIDE)
         if !buf { return false }
         mut int idx = 0
         if fade && _grid_screen_lines_enabled() {
            idx = _grid_write_xz_fading_line_list(buf, 0, fine_slices, fine_spacing, fine_extent, 0.0, 0.0, fine_minor, fine_major, 0.0)
            idx = _grid_write_xz_fading_line_list(buf, idx, coarse_slices, coarse_spacing, coarse_extent, rdx, rdz, coarse_minor, coarse_major, 0.001)
         } elif fade {
            idx = _grid_write_xz_fading_lines(buf, 0, fine_slices, fine_spacing, fine_extent, 0.0, 0.0, fine_thickness, fine_minor, fine_major, 0.0)
            idx = _grid_write_xz_fading_lines(buf, idx, coarse_slices, coarse_spacing, coarse_extent, rdx, rdz, coarse_thickness, coarse_minor, coarse_major, 0.001)
         } else {
            idx = _grid_write_xz_static_lines(buf, 0, fine_slices, fine_spacing, fine_extent, 0.0, 0.0, fine_thickness, fine_minor, fine_major, 0.0)
            idx = _grid_write_xz_static_lines(buf, idx, coarse_slices, coarse_spacing, coarse_extent, rdx, rdz, coarse_thickness, coarse_minor, coarse_major, 0.001)
         }
         cached = _create_static_buffer_backend(buf, idx)
         free(buf)
         _grid_cache[key] = cached
      }
      if fade && _grid_screen_lines_enabled() { _draw_grid_static_lines(cached) } else { _draw_grid_static_buffer(cached) }
      return true
   }
   _draw_grid_lines(fine_slices, fine_spacing, fine_minor_col, fine_major_col, fine_thickness)
   _draw_grid_lines(coarse_slices, coarse_spacing, coarse_minor_col, coarse_major_col, coarse_thickness, coarse_dx, coarse_dz)
   true
}

fn draw_grid_pair_axes(f64 coarse_dx, f64 coarse_dz, f64 axes_dx, f64 axes_dz) bool {
   "Draws the editor fine+coarse XZ grid plus centered RGB axes as one cached static buffer."
   if _backend != BACKEND_VK && _backend != BACKEND_GL { return false }
   if _backend == BACKEND_GL && lib_glr.capabilities().get("software_upload", false) {
      draw_grid_pair(
         72, 1.0,
         [0.11, 0.12, 0.14, 0.28],
         [0.18, 0.20, 0.24, 0.58],
         0.008,
         24, 10.0,
         [0.20, 0.24, 0.30, 0.18],
         [0.36, 0.42, 0.52, 0.72],
         0.014,
         coarse_dx,
         coarse_dz
      )
      draw_line([axes_dx - 18.0, 0.0, axes_dz], [axes_dx + 18.0, 0.0, axes_dz], [1.0, 0.15, 0.05, 1.0], 0.08)
      draw_line([axes_dx, -18.0, axes_dz], [axes_dx, 18.0, axes_dz], [0.15, 1.0, 0.05, 1.0], 0.08)
      draw_line([axes_dx, 0.0, axes_dz - 18.0], [axes_dx, 0.0, axes_dz + 18.0], [0.05, 0.15, 1.0, 1.0], 0.08)
      return true
   }
   _ensure_grid_axes_cache_lists()
   def fine_slices = 72
   def fine_spacing = 1.0
   def fine_thickness = 0.008
   def coarse_slices = 24
   def coarse_spacing = 10.0
   def coarse_thickness = 0.014
   def qrdx = int(float(coarse_dx) * 1000.0)
   def qrdz = int(float(coarse_dz) * 1000.0)
   def qadx = int(float(axes_dx) * 1000.0)
   def qadz = int(float(axes_dz) * 1000.0)
   mut any cached = 0
   if qrdx == _grid_axes_last_qrdx
   && qrdz == _grid_axes_last_qrdz
   && qadx == _grid_axes_last_qadx
   && qadz == _grid_axes_last_qadz{
      cached = _grid_axes_last_cache
   }
   def rdx, rdz = float(qrdx) / 1000.0, float(qrdz) / 1000.0
   def adx, adz = float(qadx) / 1000.0, float(qadz) / 1000.0
   mut key = ""
   if !cached {
      key = _static_cache_prefix() + "editor_grid_axes:" + to_str(rdx) + ":" + to_str(rdz) + ":" + to_str(adx) + ":" + to_str(adz)
      cached = (key == _grid_axes_last_key) ? _grid_axes_last_cache : 0
   }
   if !cached {
      mut ci = 0
      while ci < _grid_axes_cache_keys.len {
         if _grid_axes_cache_keys.get(ci, "") == key {
            cached = _grid_axes_cache_vals.get(ci, 0)
            _grid_axes_last_key = key
            _grid_axes_last_cache = cached
            _grid_axes_last_qrdx = qrdx
            _grid_axes_last_qrdz = qrdz
            _grid_axes_last_qadx = qadx
            _grid_axes_last_qadz = qadz
            break
         }
         ci += 1
      }
   }
   if !cached {
      def fine_minor = color_pack(0.11, 0.12, 0.14, 0.28)
      def fine_major = color_pack(0.18, 0.20, 0.24, 0.58)
      def coarse_minor = color_pack(0.20, 0.24, 0.30, 0.18)
      def coarse_major = color_pack(0.36, 0.42, 0.52, 0.72)
      def red = color_pack(1.0, 0.15, 0.05, 1.0)
      def green = color_pack(0.15, 1.0, 0.05, 1.0)
      def blue = color_pack(0.05, 0.15, 1.0, 1.0)
      def fine_extent = float(fine_slices) * fine_spacing
      def coarse_extent = float(coarse_slices) * coarse_spacing
      def fine_lines = (fine_slices * 2 + 1) * 2
      def coarse_lines = (coarse_slices * 2 + 1) * 2
      def vert_count = (fine_lines + coarse_lines + 3) * 6
      def buf = malloc(vert_count * VERTEX_STRIDE)
      if !buf { return false }
      mut idx = _grid_write_xz_static_lines(buf, 0, fine_slices, fine_spacing, fine_extent, 0.0, 0.0, fine_thickness, fine_minor, fine_major, 0.0)
      idx = _grid_write_xz_static_lines(buf, idx, coarse_slices, coarse_spacing, coarse_extent, rdx, rdz, coarse_thickness, coarse_minor, coarse_major, 0.001)
      def axis_y = 0.002
      idx = _grid_write_thick_line(buf, idx, adx - 18.0, axis_y, adz, adx + 18.0, axis_y, adz, 0.08, red)
      idx = _grid_write_thick_line(buf, idx, adx, -18.0 + axis_y, adz, adx, 18.0 + axis_y, adz, 0.08, green)
      idx = _grid_write_thick_line(buf, idx, adx, axis_y, adz - 18.0, adx, axis_y, adz + 18.0, 0.08, blue)
      cached = _create_static_buffer_backend(buf, idx)
      free(buf)
      if cached {
         _grid_axes_cache_keys = _grid_axes_cache_keys.append(key)
         _grid_axes_cache_vals = _grid_axes_cache_vals.append(cached)
         if _grid_axes_cache_vals.len > 16 {
            def old = _grid_axes_cache_vals.get(0, 0)
            if old { _destroy_static_buffer_backend(old) }
            _grid_axes_cache_keys = slice(_grid_axes_cache_keys, 1, _grid_axes_cache_keys.len, 1)
            _grid_axes_cache_vals = slice(_grid_axes_cache_vals, 1, _grid_axes_cache_vals.len, 1)
         }
         _grid_axes_last_key = key
         _grid_axes_last_cache = cached
         _grid_axes_last_qrdx = qrdx
         _grid_axes_last_qrdz = qrdz
         _grid_axes_last_qadx = qadx
         _grid_axes_last_qadz = qadz
      }
   }
   if !cached { return false }
   _draw_grid_static_buffer(cached)
}

fn draw_axes(f64 length=1.0, f64 thickness=0.02) bool {
   "Draws RGB colored axes(XYZ)."
   if _backend == BACKEND_VK || _backend == BACKEND_GL {
      def key = _static_cache_prefix() + f"{float(length)}:{float(thickness)}"
      mut cached = _axes_cache.get(key, 0)
      if !cached {
         def built = mesh_build_axes(length, thickness)
         if is_dict(built) {
            cached = mesh_create_ex(built.get("ptr", 0), built.get("cnt", 0), {"unlit": true, "vc_mode": 1}, false)
            if cached { _axes_cache[key] = cached }
            def bptr = built.get("ptr", 0)
            if bptr { free(bptr) }
         }
      }
      if cached { draw_mesh(cached) }
      return bool(cached)
   }
   _draw_line_impl([-length, 0.0, 0.0], [length, 0.0, 0.0], RED, thickness)
   _draw_line_impl([0.0, -length, 0.0], [0.0, length, 0.0], GREEN, thickness)
   _draw_line_impl([0.0, 0.0, -length], [0.0, 0.0, length], BLUE, thickness)
   true
}

fn draw_cube(list pos, f64 size, any color) bool {
   "Draws a colored 3D cube."
   def x, y, z = pos.get(0, 0.0), pos.get(1, 0.0), pos.get(2, 0.0)
   if _is_web() {
      return _web_gl_draw_cube(x, y, z, size,
         _color_at(color, 0, 1.0), _color_at(color, 1, 1.0),
         _color_at(color, 2, 1.0), _color_at(color, 3, 1.0))
   }
   if _backend == BACKEND_VK {
      def col = _pack_color_from(color)
      lib_vkr.draw_cube_3d(x, y, z, size, 0.0, 0.0, 0.0, col)
      return true
   }
   def s = size / 2.0
   def p000, p001, p010, p011 = [x-s, y-s, z-s], [x-s, y-s, z+s], [x-s, y+s, z-s], [x-s, y+s, z+s]
   def p100, p101, p110, p111 = [x+s, y-s, z-s], [x+s, y-s, z+s], [x+s, y+s, z-s], [x+s, y+s, z+s]
   draw_quad(p001, p101, p111, p011, color) draw_quad(p000, p010, p110, p100, color)
   draw_quad(p010, p011, p111, p110, color) draw_quad(p000, p100, p101, p001, color)
   draw_quad(p000, p001, p011, p010, color) draw_quad(p100, p110, p111, p101, color)
   true
}

fn init() bool {
   "Initializes the graphics library with default settings."
   lib_uiw.set_blit_handler(blit_buffer)
   if _backend_pref == BACKEND_MOCK { init_mock_surface(800, 600) } else {
      init_window(800, 600, "Nytrix GFX")
   }
   true
}

fn shutdown() bool {
   if _scene_planes { clusters.release(_scene_planes) _scene_planes=0 }
   _planes_ready=false
   "Shuts down the graphics library and releases all resources."
   _texture_cache_writer_flush()
   close_window()
   true
}

fn camera_init(list pos, f64 yaw, f64 pitch, f64 aspect=1.33) list {
   "Initializes a 3D camera object with position and orientation."
   def ryaw = yaw * PI / 180.0
   def rpitch = pitch * PI / 180.0
   def front = vec3(sin(ryaw) * cos(rpitch), sin(rpitch), -cos(ryaw) * cos(rpitch))
   def target = [pos.get(0, 0.0) + at(front, 0, 0.0), pos.get(1, 0.0) + at(front, 1, 0.0), pos.get(2, 0.0) + at(front, 2, 0.0)]
   mut cam = list()
   cam = cam.append(pos)
   cam = cam.append(target)
   cam = cam.append(vec3(0.0, 1.0, 0.0))
   cam = cam.append(120.0)
   cam = cam.append(yaw)
   cam = cam.append(pitch)
   cam = cam.append(aspect)
   cam
}

fn camera_update(list camera) list {
   "Updates the camera's target position based on its orientation."
   def yaw = camera.get(4)
   def pitch = camera.get(5)
   def pos = camera.get(0)
   def ryaw = yaw * PI / 180.0
   def rpitch = pitch * PI / 180.0
   mut target = camera.get(1)
   def fx, fy = sin(ryaw) * cos(rpitch), sin(rpitch)
   def fz = -cos(ryaw) * cos(rpitch)
   if is_list(target) {
      target[0] = pos.get(0) + fx
      target[1] = pos.get(1) + fy
      target[2] = pos.get(2) + fz
   } else {
      target = vec3(pos.get(0) + fx, pos.get(1) + fy, pos.get(2) + fz)
      camera[1] = target
   }
   camera
}

fn __cam_compute_vectors(f64 yaw, f64 pitch, any out) any {
   def y, p = float(yaw), float(pitch)
   def cp = cos(p)
   def fx = sin(y) * cp
   def fy = sin(p)
   def fz = -cos(y) * cp
   if is_list(out) || is_dict(out) {
      out[2] = fx
      out[3] = fy
      out[4] = fz
   }
   out
}

fn camera_set_look_at(any camera, list target) any {
   "Explicitly sets the camera's look-at target."
   camera[1] = target
   camera
}

fn _mat4_copy_into(any src, int off, list dst) list {
   ;; Writes through a parameter: indexed stores on an aliased module global
   ;; clone the whole buffer on every element (16 clones per draw).
   mut i = 0
   while i < 16 { dst[2 + i] = float(src.get(off + i, 0.0)) i += 1 }
   dst
}

fn set_model_matrix(any mat) bool {
   "Sets the transformation matrix for subsequent 3D draw calls."
   if _is_web() && is_list(mat) && mat.len == 18 {
      _model_matrix = mat
      return _web_matrix(mat, 1)
   }
   if _backend == BACKEND_VK && is_list(mat) && mat.len == 18 {
      _model_matrix = mat
      lib_vkr.set_model_matrix(mat)
      return true
   }
   if !_mat4_valid(_scratch_model_set) {
      _scratch_model_set = mat4_identity()
   }
   def off = _mat4_data_off(mat)
   ;; Drop the alias first: while _model_matrix shares the scratch buffer,
   ;; every element write below cloned it (one matrix allocation per draw).
   _model_matrix = 0
   if off >= 0 {
      _mat4_copy_into(mat, off, _scratch_model_set)
   } elif !_mat4_valid(_scratch_ident) {
      mat4_identity_into(_scratch_model_set)
   }
   _model_matrix = (off >= 0 || !_mat4_valid(_scratch_ident)) ? _scratch_model_set : _scratch_ident
   if _is_web() { return _web_matrix(_model_matrix,1) }
   if _backend == BACKEND_VK { lib_vkr.set_model_matrix(_model_matrix) }
   elif _backend == BACKEND_GL { lib_glr.set_model_matrix(_model_matrix) }
   true
}

fn _set_model_matrix_owned(list mat, any f32_copy=0) bool {
   "set_model_matrix for a render-layout matrix the caller keeps unchanged
   while it is current(a part's cached draw matrix): no scratch copy. With
   its f32 copy, Vulkan takes the 64 bytes directly."
   _model_matrix = mat
   if _is_web() {
      def ptr raw = __ffi_untag_ptr(f32_copy)
      if raw { return _web_matrix_f32(raw, 1) }
      return _web_matrix(mat, 1)
   }
   if _backend == BACKEND_VK {
      def ptr raw = __ffi_untag_ptr(f32_copy)
      if raw { lib_vkr.set_model_matrix_f32(raw) } else { lib_vkr.set_model_matrix(mat) }
   }
   elif _backend == BACKEND_GL { lib_gl_state.set_model_matrix(mat,__ffi_untag_ptr(f32_copy)) }
   true
}

fn log(any msg) bool {
   "Prints a formatted GFX log message."
   ui_profile.print_text("[GFX] " + str(msg))
   true
}

fn _snapshot_flatten_straight(any data, int w, int h) bool {
   "Composites a straight-alpha RGBA buffer(the mock renderer's) over black and makes it opaque, so a snapshot shows what the GPU backends store: premultiplied bytes."
   if !data || w <= 0 || h <= 0 { return false }
   mut int i = 0
   def int end = w * h * 4
   while i < end {
      def int a = load8(data, i + 3)
      if a < 255 {
         store8(data, (load8(data, i) * a + 127) / 255, i)
         store8(data, (load8(data, i + 1) * a + 127) / 255, i + 1)
         store8(data, (load8(data, i + 2) * a + 127) / 255, i + 2)
         store8(data, 255, i + 3)
      }
      i += 4
   }
   true
}

fn _snapshot_fill_alpha(ptr data, int w, int h) bool {
   if !data || w <= 0 || h <= 0 { return false }
   mut ai = 3
   def aend = w * h * 4
   while ai < aend {
      store8(data, 255, ai)
      ai += 4
   }
   true
}

fn _snapshot_data_ptr(any value) ptr {
   mut ptr data = __ffi_untag_ptr(value)
   if (int(data) & 1) != 0 { data = __ffi_untag_ptr(data) }
   data
}

fn _snapshot_hash_line(ptr data, int w, int h) str {
   if !data || w <= 0 || h <= 0 { return "" }
   def n = w * h * 4
   if n <= 0 { return "" }
   ;; Hash visible RGB bytes directly. Alpha is forced opaque in snapshots and
   ;; is not part of the displayed mock surface; hashing through a boxed bytes
   ;; value also made the result depend on the execution route.
   mut hash32 = 2166136261
   mut off = 0
   while off < n {
      if (off & 3) != 3 {
         hash32 = ((hash32 ^ (load8(data, off) & 255)) * 16777619) & 4294967295
      }
      off += 1
   }
   "FB_HASH: " + lib_str.to_hex(hash32)
}

fn mock_framebuffer_hash_line() str {
   "Hashes the active mock surface directly, avoiding dynamic pointer boxing."
   if _backend != BACKEND_MOCK || !_cpu_buf || _cpu_w <= 0 || _cpu_h <= 0 {
      return ""
   }
   _snapshot_hash_line(_cpu_buf, _cpu_w, _cpu_h)
}

fn _snapshot_cache_hash(ptr data, int w, int h) bool {
   def line = _snapshot_hash_line(data, w, h)
   if line.len <= 0 { return false }
   ui_profile.set_framebuffer_hash_line(line)
}

fn _snapshot_trace(any msg) any {
   if ui_profile.env_truthy_cached("NY_UI_SNAPSHOT_TRACE") { print("[snapshot] " + to_str(msg)) }
}

fn _gl_capture_trace(any msg) any {
   if ui_profile.env_truthy_cached("NY_GL_CAPTURE_TRACE") { print("[gl:capture] " + to_str(msg)) }
}

fn _gl_clear_capture() {
   if _gl_capture_pixels { free(_gl_capture_pixels) }
   _gl_capture_pixels = 0
   _gl_capture_w = 0
   _gl_capture_h = 0
   _gl_capture_ready = false
   _gl_capture_pending = false
}

fn _gl_store_capture(any fb) bool {
   _gl_clear_capture()
   if !is_dict(fb) { return false }
   def data = fb.get("data", 0)
   def w = int(fb.get("width", 0))
   def h = int(fb.get("height", 0))
   if !data || w <= 0 || h <= 0 {
      if data { free(data) }
      return false
   }
   _gl_capture_pixels = data
   _gl_capture_w = w
   _gl_capture_h = h
   _gl_capture_ready = true
   _gl_capture_trace("stored")
   true
}

fn read_framebuffer() any {
   "Reads the active backend framebuffer into a `{width,height,data,bpp}` dict."
   if _backend == BACKEND_GL {
      ;; Like Vulkan, transfer a requested frame to its first reader.
      ;; The front buffer after swap can be empty, especially on GLX.
      if _gl_capture_ready && _gl_capture_pixels {
         def captured = {"width": _gl_capture_w, "height": _gl_capture_h, "data": _gl_capture_pixels, "channels": 4, "bpp": 4}
         _gl_capture_pixels = 0
         _gl_capture_w = 0
         _gl_capture_h = 0
         _gl_capture_ready = false
         _snapshot_trace("gl cached")
         return captured
      }
      _snapshot_trace("gl read")
      def fb = lib_glr.read_framebuffer()
      if is_dict(fb) && !fb.contains("bpp") { fb["bpp"] = 4 }
      return fb
   }
   if _backend == BACKEND_VK {
      mut fb = lib_vkr.read_framebuffer()
      if is_dict(fb) && !fb.contains("bpp") { fb["bpp"] = 4 }
      return fb
   }
   if _backend == BACKEND_MOCK && _cpu_buf != 0 && _cpu_w > 0 && _cpu_h > 0 {
      def bytes_n = _cpu_w * _cpu_h * 4
      def out = malloc(bytes_n)
      if !out { return 0 }
      memcpy(out, _cpu_buf, bytes_n)
      return {"width": _cpu_w, "height": _cpu_h, "data": out, "bpp": 4,
         "channels": 4, "mock_opaque": true}
   }
   0
}

fn snapshot(str filename) bool {
   "Saves the current framebuffer to an image file. Supports TGA, PNG, BMP formats based on extension."
   if _backend == BACKEND_MOCK && _cpu_buf != 0 && _cpu_w > 0 && _cpu_h > 0 {
      def owned = bytes(_cpu_w * _cpu_h * 4)
      memcpy(owned, _cpu_buf, _cpu_w * _cpu_h * 4)
      _snapshot_flatten_straight(owned, _cpu_w, _cpu_h)
      def fb = {"width": _cpu_w, "height": _cpu_h, "data": owned, "channels": 4, "bpp": 4}
      match lib_img.save(fb, filename) { ok(ignoredok) -> { ignoredok  _snapshot_cache_hash(_cpu_buf, _cpu_w, _cpu_h)  return true } err(ignorederr) -> { ignorederr  return false } }
   }
   if _backend == BACKEND_GL {
      _snapshot_trace("gl begin")
      mut fb = read_framebuffer()
      if !is_dict(fb) { return false }
      def ptr data = _snapshot_data_ptr(fb.get("data", 0))
      def w = int(fb.get("width", 0))
      def h = int(fb.get("height", 0))
      if !data || w <= 0 || h <= 0 { if data { free(data) } return false }
      _snapshot_trace("gl dims " + to_str(w) + "x" + to_str(h))
      _snapshot_fill_alpha(data, w, h)
      _snapshot_trace("gl alpha")
      def owned = bytes(w * h * 4)
      memcpy(owned, data, w * h * 4)
      fb = {"width": w, "height": h, "data": owned, "channels": 4, "bpp": 4}
      _snapshot_trace("gl copy")
      if !fb { if data { free(data) } return false }
      mut saved_ok = false
      _snapshot_trace("gl save " + filename)
      def save_result = lib_img.save(fb, filename)
      match save_result { ok(ignoredok) -> { ignoredok  saved_ok = true } err(save_error) -> { _snapshot_trace("gl save error " + to_str(save_error))  saved_ok = false } }
      _snapshot_trace("gl saved " + to_str(saved_ok))
      if saved_ok { _snapshot_cache_hash(data, w, h) }
      if data { free(data) }
      return saved_ok
   }
   if _backend == BACKEND_VK {
      _snapshot_trace("vk begin")
      mut any fb = lib_vkr.read_framebuffer()
      _snapshot_trace("vk read")
      if !fb || !is_dict(fb) { return false }
      def ptr data = _snapshot_data_ptr(fb.get("data", 0))
      def w = int(fb.get("width", 0))
      def h = int(fb.get("height", 0))
      if !data || w <= 0 || h <= 0 { if data { free(data) } return false }
      _snapshot_trace("vk dims " + to_str(w) + "x" + to_str(h))
      _snapshot_fill_alpha(data, w, h)
      _snapshot_trace("vk alpha")
      if ui_profile.env_truthy_cached("NY_UI_SNAPSHOT_TRACE") {
         def center = ((h / 2) * w + (w / 2)) * 4
         _snapshot_trace("vk pixels corner=" + to_str(load8(data, 0)) + "," + to_str(load8(data, 1)) + "," + to_str(load8(data, 2)) +
            " center=" + to_str(load8(data, center)) + "," + to_str(load8(data, center + 1)) + "," + to_str(load8(data, center + 2)))
      }
      def owned = bytes(w * h * 4)
      memcpy(owned, data, w * h * 4)
      fb = {"width": w, "height": h, "data": owned, "channels": 4, "bpp": 4}
      _snapshot_trace("vk copy")
      if !fb { if data { free(data) } return false }
      mut saved_ok = false
      _snapshot_trace("vk save " + filename)
      match lib_img.save(fb, filename) { ok(ignoredok) -> { ignoredok  saved_ok = true } err(ignorederr) -> { ignorederr  saved_ok = false } }
      _snapshot_trace("vk saved " + to_str(saved_ok))
      if saved_ok { _snapshot_cache_hash(data, w, h) }
      if data { free(data) }
      return saved_ok
   }
   false
}

fn request_frame_capture() bool {
   "Requests that the active backend make the frame available to the next read_framebuffer() or snapshot()."
   if _backend == BACKEND_VK { lib_vkr.request_frame_capture() return true }
   if _backend == BACKEND_GL {
      _gl_capture_trace("request pending ready=" + to_str(_gl_capture_ready))
      _gl_capture_pending = true
      return true
   }
   if _backend == BACKEND_MOCK { return true }
   false
}

fn set_backend_type(int type) bool {
   "Configures the preferred graphics backend(must be called before init)."
   def t = int(type)
   _tty_mode = t == BACKEND_TTY
   if t == BACKEND_TTY {
      _backend_pref = BACKEND_MOCK
      _backend_requested = BACKEND_TTY
      _backend_auto_requested = false
      lib_atlas.atlas_set_backend("mock")
   } elif t == BACKEND_MOCK {
      _backend_pref = t
      _backend_requested = t
      _backend_auto_requested = false
      lib_atlas.atlas_set_backend("mock")
   } elif t == BACKEND_GL {
      _backend_pref = t
      _backend_requested = t
      _backend_auto_requested = false
      lib_atlas.atlas_set_backend("gl")
   } elif t == BACKEND_VK {
      _backend_pref = t
      _backend_requested = t
      _backend_auto_requested = false
      lib_atlas.atlas_set_backend("vk")
   } elif t == BACKEND_AUTO {
      _backend_pref = 2
      _backend_requested = 5
      _backend_auto_requested = true
      lib_atlas.atlas_set_backend("vk")
   } else {
      _backend_pref = 2
      _backend_requested = 5
      _backend_auto_requested = true
      lib_atlas.atlas_set_backend("vk")
   }
   true
}

fn apply_backend_name(any requested_backend) bool {
   "Applies the preferred renderer backend from a name such as auto, gl, vk, or mock."
   if ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") {
      def replay_backend = ui_profile.env_lower_cached("NYTRIX_UI_REPLAY_BACKEND")
      if replay_backend.len == 0 {
         return set_backend_type(BACKEND_MOCK)
      }
      requested_backend = replay_backend
   }
   def backend = lib_str.lower(lib_str.strip(to_str(requested_backend)))
   if backend == "auto" { return set_backend_type(BACKEND_AUTO) }
   if backend == "gl" || backend == "opengl" || backend == "webgl" {
      return set_backend_type(BACKEND_GL)
   }
   if backend == "" || backend == "vk" || backend == "vulkan" {
      return set_backend_type(BACKEND_VK)
   }
   if backend == "native" || backend == "gpu" {
      return set_backend_type(BACKEND_AUTO)
   }
   if backend == "mock" || backend == "cpu" || backend == "software" {
      return set_backend_type(BACKEND_MOCK)
   }
   if render_tty.requested_by_name(backend) {
      return set_backend_type(BACKEND_TTY)
   }
   true
}

fn apply_backend_env(str name="NY_UI_RENDER_BACKEND") bool {
   "Applies the preferred renderer backend from an environment variable."
   if ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") {
      return apply_backend_name("mock")
   }
   def str requested = ui_profile.env_lower_cached(name)
   if requested == "" && render_tty.auto_selected() { return set_backend_type(BACKEND_TTY) }
   apply_backend_name(requested)
}

fn apply_verbose_argv(int start_index=1, any argv=nil) bool {
   "Enables verbose UI/render/input tracing from argv, e.g. -v or --verbose."
   ui_profile.apply_verbose_argv(start_index, argv)
}

fn apply_backend_argv(int start_index=1, any argv=nil) bool {
   "Applies renderer backend flags from supplied or process argv, e.g. --gl, --vk, or --mock."
   mut i = int(max(0, start_index))
   def cli_argv = is_list(argv) ? argv : process_args.args()
   mut found = false
   if ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") {
      apply_backend_name("mock")
      found = true
   }
   if apply_verbose_argv(start_index, cli_argv) { found = true }
   while i < cli_argv.len {
      def token = lib_str.lower(lib_str.strip(to_str(cli_argv.get(i, ""))))
      if token == "-gl" || token == "--gl" || token == "-opengl" || token == "--opengl" {
         apply_backend_name("gl")
         found = true
      } elif token == "-webgl" || token == "--webgl" {
         apply_backend_name("webgl")
         found = true
      } elif token == "-vk" || token == "--vk" || token == "-vulkan" || token == "--vulkan" {
         apply_backend_name("vk")
         found = true
      } elif token == "-mock" || token == "--mock" || token == "-cpu" || token == "--cpu" || token == "-software" || token == "--software" {
         apply_backend_name("mock")
         found = true
      } elif token == "-auto" || token == "--auto" || token == "--render-auto" {
         apply_backend_name("auto")
         found = true
      }
      i += 1
   }
   found
}

fn get_backend_type() int {
   "Returns the requested backend type."
   _backend_requested
}

fn _scissor_effective_rect(f64 x, f64 y, f64 w, f64 h) list {
   ;; Match scissor_push normalization so a caller can tell whether the next
   ;; push would leave the active backend scissor rectangle unchanged.
   mut rx, ry = float(x), float(y)
   mut rw, rh = max(0.0, float(w)), max(0.0, float(h))
   if rx < 0.0 {
      rw += rx
      rx = 0.0
   }
   if ry < 0.0 {
      rh += ry
      ry = 0.0
   }
   if _last_win_w > 0.0 && rx + rw > _last_win_w { rw = max(0.0, _last_win_w - rx) }
   if _last_win_h > 0.0 && ry + rh > _last_win_h { rh = max(0.0, _last_win_h - ry) }
   if _scissor_stack.len > 0 {
      def prev = _scissor_stack.get(_scissor_stack.len - 1, [rx, ry, rw, rh])
      def ax0 = float(prev.get(0, 0.0))
      def ay0 = float(prev.get(1, 0.0))
      def ax1 = ax0 + float(prev.get(2, 0.0))
      def ay1 = ay0 + float(prev.get(3, 0.0))
      def cx0 = max(ax0, rx)
      def cy0 = max(ay0, ry)
      def cx1 = min(ax1, rx + rw)
      def cy1 = min(ay1, ry + rh)
      rx, ry = cx0, cy0
      rw, rh = max(0.0, cx1 - cx0), max(0.0, cy1 - cy0)
   }
   [rx, ry, rw, rh]
}

fn scissor_push_is_noop(f64 x, f64 y, f64 w, f64 h) bool {
   "Reports whether scissor_push would leave the active backend scissor rectangle unchanged."
   _ensure_scissor_stack()
   def rect = _scissor_effective_rect(x, y, w, h)
   if _backend == BACKEND_VK {
      return lib_vkr.scissor_rect_unchanged(
         int(float(rect.get(0, 0.0))),
         int(float(rect.get(1, 0.0))),
         int(float(rect.get(2, 0.0))),
         int(float(rect.get(3, 0.0)))
      )
   }
   false
}

fn scissor_push(f64 x, f64 y, f64 w, f64 h) bool {
   "Enables scissor testing for the specified rectangular area."
   _ensure_scissor_stack()
   def rect = _scissor_effective_rect(x, y, w, h)
   def rx, ry = float(rect.get(0, 0.0)), float(rect.get(1, 0.0))
   def rw, rh = float(rect.get(2, 0.0)), float(rect.get(3, 0.0))
   _scissor_stack = _scissor_stack.append(rect)
   _cpu_sync_scissor()
   if _backend == BACKEND_VK { lib_vkr.set_scissor_rect(int(rx), int(ry), int(rw), int(rh)) }
   elif _backend == BACKEND_GL {
      lib_glr.set_scissor_rect(int(rx), int(ry), int(rw), int(rh))
   }
   true
}

fn scissor_pop() bool {
   "Disables scissor testing."
   _ensure_scissor_stack()
   if _scissor_stack.len > 0 { _scissor_stack = slice(_scissor_stack, 0, _scissor_stack.len - 1) }
   _cpu_sync_scissor()
   if _backend == BACKEND_VK {
      if _scissor_stack.len > 0 {
         def rect = _scissor_stack.get(_scissor_stack.len - 1, [0.0, 0.0, _last_win_w, _last_win_h])
         lib_vkr.set_scissor_rect(int(rect.get(0, 0.0)), int(rect.get(1, 0.0)), int(rect.get(2, 0.0)), int(rect.get(3, 0.0)))
      } else {
         lib_vkr.reset_scissor_rect()
      }
   } elif _backend == BACKEND_GL {
      if _scissor_stack.len > 0 {
         def rect = _scissor_stack.get(_scissor_stack.len - 1, [0.0, 0.0, _last_win_w, _last_win_h])
         lib_glr.set_scissor_rect(int(rect.get(0, 0.0)), int(rect.get(1, 0.0)), int(rect.get(2, 0.0)), int(rect.get(3, 0.0)))
      } else {
         lib_glr.reset_scissor_rect()
      }
   }
   true
}

fn draw_scissored(f64 x, f64 y, f64 w, f64 h, fnptr draw_fn) any {
   "Runs any renderer draw callback inside a nested rectangular clip. Every primitive and backend draw is clipped by the same scissor state. The previous clip is restored even when the callback returns early."
   if !draw_fn || !scissor_push(x, y, w, h) { return false }
   defer { scissor_pop() }
   draw_fn()
}

mut _texture_cache = dict(8)
mut _texture_disk_path_cache = dict(64)
mut _texture_source_sig_cache = dict(256)
def _TEXTURE_CACHE_ABI = "v15"
def _TEXTURE_CACHE_PATH_LIMIT = 2048
def _TEXTURE_SOURCE_SIG_LIMIT = 4096
mut _texture_decode_mu = 0
mut _texture_cache_writer_mu = 0
mut _texture_cache_writer_jobs = []
mut _texture_cache_writer_thread = 0
mut _texture_cache_writer_stop = false
mut _tex_cache_enabled = -1
mut _tex_disable_write_cache = -1

fn _ensure_texture_caches() any {
   if !is_dict(_texture_cache) { _texture_cache = dict(8) }
   if !is_dict(_texture_disk_path_cache) { _texture_disk_path_cache = dict(64) }
   if !is_dict(_texture_source_sig_cache) { _texture_source_sig_cache = dict(256) }
   if !is_list(_texture_cache_writer_jobs) { _texture_cache_writer_jobs = [] }
}

fn _tex_cache_init() bool {
   _ensure_texture_caches()
   if _tex_cache_enabled >= 0 { return false }
   _tex_cache_enabled = ui_profile.env_toggle_cached("NY_TEX_CACHE", true) ? 1 : 0
   true
}

fn _texture_disable_disk_cache_writes() bool {
   if _tex_disable_write_cache != -1 { return _tex_disable_write_cache == 1 }
   if ui_profile.env_truthy_cached("NY_TEX_DISABLE_WRITE") {
      _tex_disable_write_cache = 1
      return true
   }
   _tex_disable_write_cache = 0
   _tex_disable_write_cache == 1
}

fn _texture_async_disk_cache_writes() bool {
   ui_profile.env_truthy_cached("NY_TEX_ASYNC_WRITE") ||
   ui_profile.env_truthy_cached("NY_TEX_ASYNC_WRITES")
}

fn _texture_source_sig(any path) str {
   _ensure_texture_caches()
   if !is_str(path) || path.len == 0 || lib_str.startswith(path, "data:") { return "" }
   def norm = lib_path.normalize(path)
   if _texture_source_sig_cache.contains(norm) { return to_str(_texture_source_sig_cache.get(norm, "")) }
   if !lib_fs.is_file(norm) {
      _texture_source_sig_cache[norm] = ""
      return ""
   }
   match os_sys.sys_open(norm, 0, 0) {
      ok(fd) -> {
         def probe_cap = 128
         def buf = malloc(probe_cap)
         if !buf {
            _ = os_sys.sys_close(fd)
            _texture_source_sig_cache[norm] = ""
            return ""
         }
         def rr = os_sys.sys_read(fd, buf, probe_cap)
         _ = os_sys.sys_close(fd)
         if is_err(rr) {
            free(buf)
            _texture_source_sig_cache = cache.cache_put_reset(_texture_source_sig_cache,
               norm,
               "",
               _TEXTURE_SOURCE_SIG_LIMIT,
               256)
            return ""
         }
         def rn = int(unwrap(rr))
         if rn <= 0 {
            free(buf)
            _texture_source_sig_cache = cache.cache_put_reset(_texture_source_sig_cache,
               norm,
               "",
               _TEXTURE_SOURCE_SIG_LIMIT,
               256)
            return ""
         }
         def prefix = init_str(buf, rn)
         def sig = lib_str.to_hex(lib_hash.xxh32("src0|" + to_str(rn) + "|" + prefix)) + "_" + lib_str.to_hex(lib_hash.xxh32("src1|" + norm + "|" + prefix))
         _texture_source_sig_cache = cache.cache_put_reset(_texture_source_sig_cache,
            norm,
            sig,
            _TEXTURE_SOURCE_SIG_LIMIT,
            256)
         return sig
      }
      err(ignorederr) -> { ignorederr
         _texture_source_sig_cache = cache.cache_put_reset(_texture_source_sig_cache,
            norm,
            "",
            _TEXTURE_SOURCE_SIG_LIMIT,
            256)
         ""
      }
   }
}

fn _texture_cache_key_for(any path, any format, bool use_mipmaps=false, int filter=-1, int wrap_s=10497, int wrap_t=10497, str usage="") str {
   def norm = (is_str(path) && path.len > 0 && !lib_str.startswith(path, "data:")) ? lib_path.normalize(path) : to_str(path)
   mut key = norm + ":" + to_str(format) + ":" + to_str(use_mipmaps ? 1 : 0) + ":" + to_str(int(filter)) + ":" + to_str(int(wrap_s)) + ":" + to_str(int(wrap_t))
   def sig = _texture_source_sig(norm)
   if sig.len > 0 { key = key + ":src=" + sig }
   if usage != "" { key = key + ":bcn2=" + usage }
   key
}

fn _texture_disk_cache_path_for(any path, any format, bool use_mipmaps=false, int filter=-1, int wrap_s=10497, int wrap_t=10497, str usage="") str {
   _ensure_texture_caches()
   if !is_str(path) || path.len == 0 || lib_str.startswith(path, "data:") { return "" }
   def key = _texture_cache_key_for(path, format, use_mipmaps, filter, wrap_s, wrap_t, usage)
   if _texture_disk_path_cache.contains(key) { return to_str(_texture_disk_path_cache.get(key, "")) }
   def h0, h1 = lib_str.to_hex(lib_hash.xxh32("tex|" + key)), lib_str.to_hex(lib_hash.xxh32("ntex|" + key))
   def out = lib_path.join(cache_dir(), "ny_tex_" + _TEXTURE_CACHE_ABI + "_" + h0 + "_" + h1 + ".ntex")
   _texture_disk_path_cache = cache.cache_put_reset(_texture_disk_path_cache, key, out, _TEXTURE_CACHE_PATH_LIMIT, 64)
   out
}

fn _texture_cache_writer_mutex() any {
   if !_texture_cache_writer_mu { _texture_cache_writer_mu = mutex_new() }
   _texture_cache_writer_mu
}

fn _texture_decode_mutex() any {
   if !_texture_decode_mu { _texture_decode_mu = mutex_new() }
   _texture_decode_mu
}

fn _texture_decode_serial_enabled() bool {
   ui_profile.env_truthy_cached("NY_IMAGE_SERIAL")
}

fn _texture_load_image_native(any path) any {
   "Decode a texture source through the repo image loaders.
   This replaces the old implicit native hook so non-predecoded one-texture
   glTF materials do not fall through to a missing dynamic symbol."
   if !is_str(path) || path.len == 0 { return 0 }
   if lib_str.find(path, "data:") == 0 {
      def comma = lib_str.find(path, ",")
      if comma < 0 { return 0 }
      def payload = lib_str.str_slice(path, comma + 1, path.len)
      def bytes = (lib_str.find(path, ";base64,") >= 0) ? str_base.decode64(payload) : payload
      if !bytes { return 0 }
      mut ext = ""
      if lib_str.find(path, "image/png") >= 0 { ext = ".png" }
      elif lib_str.find(path, "image/jpeg") >= 0 || lib_str.find(path, "image/jpg") >= 0 { ext = ".jpg" }
      elif lib_str.find(path, "image/webp") >= 0 { ext = ".webp" }
      elif lib_str.find(path, "image/bmp") >= 0 { ext = ".bmp" }
      elif lib_str.find(path, "image/gif") >= 0 { ext = ".gif" }
      return lib_img.decode(bytes, ext)
   }
   lib_img.load(path)
}

fn _texture_load_image_locked(any path) any {
   if !_texture_decode_serial_enabled() { return _texture_load_image_native(path) }
   def mu = _texture_decode_mutex()
   if mu { mutex_lock(mu) }
   def img = _texture_load_image_native(path)
   if mu { mutex_unlock(mu) }
   img
}

fn _texture_cache_write_job(any path, int w, int h, int format, bool use_mipmaps, any pixels_ptr) bool {
   if !path || path == "" || !pixels_ptr || w <= 0 || h <= 0 {
      if pixels_ptr { free(pixels_ptr) }
      return false
   }
   if file_exists(path) {
      free(pixels_ptr)
      return true
   }
   if use_mipmaps && format != 9 {
      mut levels = 1
      mut tw = max(1, int(w))
      mut th = max(1, int(h))
      while tw > 1 || th > 1 {
         tw, th = max(1, tw >> 1), max(1, th >> 1)
         levels += 1
      }
      def payload_bytes = render_texture.rgba_mip_total_bytes(w, h)
      def mip_pixels = render_texture.generate_rgba_mips(pixels_ptr, w, h, true)
      free(pixels_ptr)
      if !mip_pixels { return false }
      def ok = _texture_cache_write_ntex(path, w, h, format, levels, mip_pixels, payload_bytes)
      free(mip_pixels)
      return ok
   }
   def ok = _texture_cache_write_ntex(path, w, h, format, 1, pixels_ptr, w * h * 4)
   free(pixels_ptr)
   ok
}

fn _texture_cache_writer_loop() int {
   _ensure_texture_caches()
   while true {
      mut any job = 0
      def mu = _texture_cache_writer_mutex()
      if mu { mutex_lock(mu) }
      if is_list(_texture_cache_writer_jobs) && _texture_cache_writer_jobs.len > 0 {
         job = _texture_cache_writer_jobs.get(0, 0)
         _texture_cache_writer_jobs = slice(_texture_cache_writer_jobs, 1, _texture_cache_writer_jobs.len, 1)
      }
      def should_stop = _texture_cache_writer_stop && (!is_list(_texture_cache_writer_jobs) || _texture_cache_writer_jobs.len == 0)
      if mu { mutex_unlock(mu) }
      if is_dict(job) {
         _ = _texture_cache_write_job(
            to_str(job.get("path", "")),
            int(job.get("w", 0)),
            int(job.get("h", 0)),
            int(job.get("format", 37)),
            bool(job.get("use_mipmaps", false)),
            job.get("pixels", 0))
         continue
      }
      if should_stop { break }
      msleep(2)
   }
   0
}

fn _texture_cache_writer_ensure() any {
   if _texture_disable_disk_cache_writes() { return 0 }
   if !_texture_async_disk_cache_writes() { return 0 }
   if _texture_cache_writer_thread { return _texture_cache_writer_thread }
   _texture_cache_writer_stop = false
   _texture_cache_writer_thread = thread_spawn(fn() {
         _texture_cache_writer_loop()
      })
   _texture_cache_writer_thread
}

fn _texture_cache_enqueue_write(any path, int w, int h, int format, bool use_mipmaps, any pixels) bool {
   _ensure_texture_caches()
   if !path || path == "" || !pixels || w <= 0 || h <= 0 { return false }
   if _texture_disable_disk_cache_writes() { return false }
   def bytes = w * h * 4
   if bytes <= 0 { return false }
   def max_bytes = _texture_cache_write_max_bytes()
   if max_bytes > 0 && bytes > max_bytes { return false }
   def dup = malloc(bytes)
   if !dup { return false }
   memcpy(dup, pixels, bytes)
   def th = _texture_cache_writer_ensure()
   if !th { return _texture_cache_write_job(path, w, h, format, use_mipmaps, dup) }
   def job = {"path": path, "w": int(w), "h": int(h), "format": int(format), "use_mipmaps": use_mipmaps, "pixels": dup}
   def mu = _texture_cache_writer_mutex()
   if mu { mutex_lock(mu) }
   _texture_cache_writer_jobs = _texture_cache_writer_jobs.append(job)
   if mu { mutex_unlock(mu) }
   true
}

fn _texture_cache_writer_flush() bool {
   if !_texture_cache_writer_thread { return false }
   _texture_cache_writer_stop = true
   thread_join(_texture_cache_writer_thread)
   _texture_cache_writer_thread = 0
   _texture_cache_writer_stop = false
   true
}

fn _texture_cache_write_ntex(
   str path,
   int w,
   int h,
   int format,
   int mip_levels,
   ptr pixels,
   int payload_bytes
)  bool {
   if !path || path == "" || !pixels || payload_bytes <= 0 { return false }
   mut blob = bytes(32 + payload_bytes)
   if !blob { return false }
   store8(blob, 78, 0)
   store8(blob, 84, 1)
   store8(blob, 69, 2)
   store8(blob, 88, 3)
   store32(blob, 1, 4)
   store32(blob, int(w), 8)
   store32(blob, int(h), 12)
   store32(blob, int(format), 16)
   store32(blob, int(mip_levels), 20)
   store32(blob, int(payload_bytes), 24)
   store32(blob, 0, 28)
   def ptr dst = __ffi_untag_ptr(blob)
   memcpy(dst + 32, pixels, payload_bytes)
   match file_write(path, blob) { ok(ignoredok) -> { ignoredok  true } err(ignorederr) -> { ignorederr  false } }
}

fn _ntex_mmap_close(int mapped, int sz) {
   #linux {
      if mapped != 0 && sz > 0 {
         mut int sys_munmap = 11
         #aarch64 { sys_munmap = 215 } #elif arm { sys_munmap = 91 } #endif
         def _ = __syscall(sys_munmap, mapped, sz, 0, 0, 0, 0)
      }
   } #endif
}

fn _texture_cache_try_upload_ntex(
   str cache_path,
   int format,
   int filter,
   int wrap_s,
   int wrap_t,
   str cache_key,
   bool use_cache,
   bool trace_on=false,
   bool deep_on=false,
   int t0=0,
   str usage=""
)  int {
   if !_texture_gpu_ready() { return -2 }
   if !cache_path || cache_path == "" { return -2 }
   mut ptr data_ptr = 0
   mut int data_len = 0
   mut int mmap_addr = 0
   mut int mmap_sz = 0
   mut any owned_data = 0
   ;; Keep the mapping address out of generic lists. Boxing a page-aligned
   ;; address as a dynamic value can probe memory before the mapped region.
   #linux {
      def int fd = __open_raw(cache_path, 0, 0)
      if fd >= 0 {
         mut int sys_lseek = 8
         mut int sys_mmap = 9
         #aarch64 { sys_lseek = 62 sys_mmap = 222 } #elif arm { sys_lseek = 19 sys_mmap = 192 } #endif
         mmap_sz = __syscall(sys_lseek, fd, 0, 2, 0, 0, 0)
         if mmap_sz >= 32 {
            mmap_addr = __syscall(sys_mmap, 0, mmap_sz, 1, 2, fd, 0)
            if mmap_addr < 0 && mmap_addr >= -4095 { mmap_addr = 0 }
         }
         def _ = __close(fd)
      }
   } #endif
   if mmap_addr != 0 && mmap_sz >= 32 {
      data_ptr = mmap_addr
      data_len = mmap_sz
   } else {
      if !file_exists(cache_path) { return -2 }
      def rd = file_read(cache_path)
      if !is_ok(rd) { return -2 }
      owned_data = unwrap(rd)
      if !owned_data || owned_data.len < 32 { return -2 }
      data_ptr = __ffi_untag_ptr(owned_data)
      data_len = owned_data.len
   }
   if load8(data_ptr, 0) != 78 || load8(data_ptr, 1) != 84 || load8(data_ptr, 2) != 69 || load8(data_ptr, 3) != 88 {
      _ntex_mmap_close(mmap_addr, mmap_sz)
      return -2
   }
   if load32(data_ptr, 4) != 1 {
      _ntex_mmap_close(mmap_addr, mmap_sz)
      return -2
   }
   def w, h = load32(data_ptr, 8), load32(data_ptr, 12)
   def fmt = load32(data_ptr, 16)
   def levels = load32(data_ptr, 20)
   def payload = load32(data_ptr, 24)
   def compressed = render_texture.bc_block_bytes(fmt) > 0
   def compatible = usage == "" ? fmt == format : render_bcn.format_matches_usage(fmt, usage, format)
   if usage != "" && fmt == 141 && _backend != BACKEND_VK {
      _ntex_mmap_close(mmap_addr, mmap_sz)
      return -2
   }
   if w <= 0 || h <= 0 || payload <= 0 || !compatible || data_len != 32 + payload || (compressed && render_texture.bc_mip_bytes(w, h, fmt, levels) != payload) {
      _ntex_mmap_close(mmap_addr, mmap_sz)
      return -2
   }
   def gt0 = deep_on ? ticks() : 0
   mut tex_id = -1
   if _backend == BACKEND_GL {
      tex_id = lib_glr.create_texture_ex(w, h, data_ptr + 32, fmt, filter, wrap_s, wrap_t, levels > 1, payload, usage)
   } else {
      tex_id = lib_vkr.create_texture_ex(w, h, data_ptr + 32, fmt, filter, wrap_s, wrap_t, levels > 1, payload)
   }
   _ntex_mmap_close(mmap_addr, mmap_sz)
   if compressed {
      if tex_id < 0 { return -2 }
      def actual = (_backend == BACKEND_GL) ? lib_glr.texture_format(tex_id) : lib_vkr.texture_format(tex_id)
      if actual != fmt { return -2 }
   } else { tex_id = _texture_recover_upload_id(tex_id, w, h) }
   def upload_ms = deep_on ? (ui_profile.elapsed_ms(gt0)) : 0.0
   tex_id = _texture_trace_upload_result(cache_path, "ntex", trace_on, deep_on, tex_id, w, h, fmt, filter, 4, 0.0, 0.0, upload_ms, t0)
   if tex_id < 0 { return -1 }
   if tex_id >= 0 {
      if use_cache && cache_key != "" { _texture_cache[cache_key] = tex_id }
      if trace_on { ui_profile.print_text("[tex] total path=" + cache_path + " cache=ntex ms=" + to_str(ui_profile.elapsed_ms(t0))) }
   }
   return tex_id
}

fn _texture_trace_enabled() bool {
   ui_profile.env_truthy_cached("NY_TEX_TRACE")
}

fn _texture_deep_trace_enabled() bool {
   ui_profile.debug_deep_enabled()
}

fn _texture_skip_enabled() bool {
   ui_profile.env_truthy_cached("NY_TEX_SKIP")
}

fn _texture_stable_upload_id(any candidate) int {
   mut tex_id = int(candidate)
   if tex_id >= 0 && tex_id < MAX_TEXTURES { return tex_id }
   if tex_id < 0 { return -1 }
   def stable_tex_id = int((_backend == BACKEND_GL) ? lib_glr.last_created_texture_id() : lib_vkr.last_created_texture_id())
   def tex_count = int((_backend == BACKEND_GL) ? lib_glr.texture_count() : lib_vkr.texture_count())
   mut latest_tex_id = -1
   if tex_count > 0 { latest_tex_id = tex_count - 1 }
   mut out = tex_id
   if stable_tex_id >= 0 { if stable_tex_id < MAX_TEXTURES { out = stable_tex_id } }
   if out < 0 || out >= MAX_TEXTURES { if latest_tex_id >= 0 { if latest_tex_id < MAX_TEXTURES { out = latest_tex_id } } }
   return out
}

fn _texture_cached_id_valid(int tex_id) bool {
   "Reject invalid or destroyed texture slots and the default 1x1 white fallback."
   if tex_id < 0 || tex_id >= MAX_TEXTURES { return false }
   def sz = (_backend == BACKEND_GL) ? lib_glr.texture_size(tex_id) : lib_vkr.texture_size(tex_id)
   if !is_list(sz) || sz.len < 2 { return false }
   def tw, th = int(sz.get(0, 0)), int(sz.get(1, 0))
   if tw <= 0 || th <= 0 { return false }
   if tex_id == 0 { return tw > 1 || th > 1 }
   return true
}

fn _texture_uploaded_id_matches(int tex_id, int w, int h) bool {
   if tex_id < 0 || tex_id >= MAX_TEXTURES { return false }
   if w <= 0 || h <= 0 { return _texture_cached_id_valid(tex_id) }
   def sz = (_backend == BACKEND_GL) ? lib_glr.texture_size(tex_id) : lib_vkr.texture_size(tex_id)
   if is_list(sz) && sz.len >= 2 {
      def tw, th = int(sz.get(0, 0)), int(sz.get(1, 0))
      if tw > 0 && th > 0 { return tw == w && th == h }
   }
   if w > 1 || h > 1 { return tex_id > 0 }
   return tex_id >= 0
}

fn _texture_recover_upload_id(any candidate, int w, int h) int {
   mut tex_id = _texture_stable_upload_id(candidate)
   if _texture_uploaded_id_matches(tex_id, w, h) { return tex_id }
   def stable_tex_id = int((_backend == BACKEND_GL) ? lib_glr.last_created_texture_id() : lib_vkr.last_created_texture_id())
   if _texture_uploaded_id_matches(stable_tex_id, w, h) { return stable_tex_id }
   def tex_count = int((_backend == BACKEND_GL) ? lib_glr.texture_count() : lib_vkr.texture_count())
   if tex_count > 0 {
      def latest_tex_id = tex_count - 1
      if _texture_uploaded_id_matches(latest_tex_id, w, h) { return latest_tex_id }
   }
   return tex_id
}

fn _texture_load_gltf_attempt(str path, int format, bool use_mips, bool allow_disk_cache, int filter, int wrap_s, int wrap_t, str usage="") int {
   if _texture_is_dds(path) { return _texture_load_bc_dds(path, format, use_mips, filter, wrap_s, wrap_t, true, usage) }
   mut tex_id = texture_load_ex(path, format, use_mips, allow_disk_cache, filter, wrap_s, wrap_t, true, usage)
   if _texture_cached_id_valid(tex_id) { return tex_id }
   if !use_mips {
      tex_id = texture_load_ex(path, format, true, allow_disk_cache, filter, wrap_s, wrap_t, true, usage)
      if _texture_cached_id_valid(tex_id) { return tex_id }
   } else {
      tex_id = texture_load_ex(path, format, false, false, filter, wrap_s, wrap_t, false, usage)
      if _texture_cached_id_valid(tex_id) { return tex_id }
   }
   return -1
}

fn _texture_live_cache_key(
   str path,
   int format,
   bool use_mipmaps,
   int filter,
   int wrap_s,
   int wrap_t,
   str cache_key="",
   str usage=""
)  str {
   def key = to_str(cache_key)
   key == "" ? _texture_cache_key_for(path, format, use_mipmaps, filter, wrap_s, wrap_t, usage) : (usage == "" ? key : key + ":bcn2=" + usage)
}

fn _texture_disk_cache_path_maybe(
   str path,
   int format,
   bool use_mipmaps,
   int filter,
   int wrap_s,
   int wrap_t,
   bool allow_disk_cache=true,
   str usage=""
)  str {
   if !allow_disk_cache || !is_str(path) || path.len == 0 || lib_str.startswith(path, "data:") { return "" }
   _texture_disk_cache_path_for(path, format, use_mipmaps, filter, wrap_s, wrap_t, usage)
}

fn texture_load(str path) int {
   "Loads an image file as linear RGBA8 or linear BCn DDS. Use texture_load_ex for explicit control."
   return texture_load_ex(path, 37)
}

fn _texture_gpu_ready() bool {
   (_backend == BACKEND_VK && lib_vkr._get_device() != 0) || _backend == BACKEND_GL
}

fn _texture_is_dds(str path) bool {
   if lib_str.startswith(path, "data:") {
      return lib_str.startswith(path, "data:image/vnd-ms.dds;") || lib_str.startswith(path, "data:image/x-dds;") || lib_str.startswith(path, "data:image/dds;")
   }
   lib_str.endswith(lib_str.lower(path), ".dds")
}

fn _texture_load_bc_dds(str path, int requested_format, bool use_mips, int filter, int wrap_s, int wrap_t, bool use_live_cache, str usage="") int {
   if !_texture_gpu_ready() || _texture_skip_enabled() { return -1 }
   mut any data = 0
   if lib_str.startswith(path, "data:") {
      def comma = lib_str.find(path, ",")
      if comma < 0 || lib_str.find(path, ";base64,") < 0 { return -1 }
      data = str_base.decode64(lib_str.str_slice(path, comma + 1, path.len))
   } else {
      def rd = file_read(path)
      if !is_ok(rd) { return -1 }
      data = unwrap(rd)
   }
   ;; Explicit BC requests must match the DDS format; RGBA8/43 requests
   ;; express material color space and select a compatible BC view of the bytes.
   def semantic = requested_format == 37 || requested_format == 43
   def info = render_texture.parse_bc_dds(data, semantic ? 0 : requested_format)
   if !is_dict(info) { return -1 }
   def source_format = int(info.get("format", 0))
   def format = semantic ? render_texture.bc_color_space_format(source_format, requested_format == 43) : source_format
   if format <= 0 { return -1 }
   ;; Existing glTF shaders read complete RGB, GB or alpha channels. Do not
   ;; silently substitute reduced-channel BC4/5 or HDR BC6H for those maps.
   ;; Native DDS loading outside the glTF material path still supports them.
   if usage != "" && format >= 139 && format <= 144 {
      if !(format == 139 && render_bcn.red_mask_usage(usage)) && !(format == 141 && (usage == "normal" || usage == "clearcoat_normal") && _backend == BACKEND_VK) { return -1 }
   }
   def w, h = int(info.get("width", 0)), int(info.get("height", 0))
   def levels = use_mips ? int(info.get("levels", 0)) : 1
   def bytes = render_texture.bc_mip_bytes(w, h, format, levels)
   if bytes <= 0 { return -1 }
   _ensure_texture_caches()
   _tex_cache_init()
   def use_cache = _tex_cache_enabled == 1 && use_live_cache
   def key = _texture_live_cache_key(path, format, levels > 1, filter, wrap_s, wrap_t)
   if use_cache {
      def cached = int(_texture_cache.get(key, -1))
      if _texture_cached_id_valid(cached) {
         def cached_format = (_backend == BACKEND_GL) ? lib_glr.texture_format(cached) : lib_vkr.texture_format(cached)
         if cached_format == format { return cached }
      }
   }
   def ptr source = __ffi_untag_ptr(data)
   def ptr pixels = source + int(info.get("offset", 0))
   mut id = -1
   if _backend == BACKEND_GL { id = lib_glr.create_texture_ex(w, h, pixels, format, filter, wrap_s, wrap_t, levels > 1, bytes) }
   elif _backend == BACKEND_VK { id = lib_vkr.create_texture_ex(w, h, pixels, format, filter, wrap_s, wrap_t, levels > 1, bytes) }
   ;; Never recover a rejected compressed upload using an unrelated old slot.
   if id < 0 { return -1 }
   def actual_format = (_backend == BACKEND_GL) ? lib_glr.texture_format(id) : lib_vkr.texture_format(id)
   if actual_format != format || !_texture_uploaded_id_matches(id, w, h) { return -1 }
   if _backend == BACKEND_VK { lib_vkr.set_texture_debug_meta(id, path, key) }
   if use_cache { _texture_cache[key] = id }
   id
}

fn texture_hdr_cache_ready(str path, bool mips=true, int filter=1, int wrap_s=10497, int wrap_t=33071) bool {
   "True when a linear HDR block cache exists (distinct from display RGBA8)."
   def target = _texture_disk_cache_path_maybe(path, 143, mips, filter, wrap_s, wrap_t, true, "hdr-v2")
   target != "" && file_exists(target)
}

fn texture_try_load_hdr_cached(str path, bool mips=true, int filter=1, int wrap_s=10497, int wrap_t=33071) int {
   if !_texture_gpu_ready() || _texture_skip_enabled() { return -2 }
   _tex_cache_init()
   def key = _texture_live_cache_key(path, 143, mips, filter, wrap_s, wrap_t, "", "hdr-v2")
   if _tex_cache_enabled == 1 {
      def id = int(_texture_cache.get(key, -1))
      if _texture_cached_id_valid(id) { return id }
   }
   def target = _texture_disk_cache_path_maybe(path, 143, mips, filter, wrap_s, wrap_t, true, "hdr-v2")
   if target == "" || !file_exists(target) { return -2 }
   _texture_cache_try_upload_ntex(target, 143, filter, wrap_s, wrap_t, key, _tex_cache_enabled == 1)
}

fn texture_upload_hdr(dict im, str path, bool mips=true, bool disk_cache=true, int filter=1, int wrap_s=10497, int wrap_t=33071) int {
   "Uploads decoded linear RGBA16F radiance as BC6H UFLOAT, with float or display RGBA8 fallback. Alpha is not part of environment radiance."
   if !_texture_gpu_ready() || _texture_skip_enabled() || !is_dict(im) || !im.get("linear_hdr", false) || int(im.get("format", 0)) != 97 { return -1 }
   def int w = int(im.get("width", 0))
   def int h = int(im.get("height", 0))
   def raw_data = im.get("data", 0)
   if w <= 0 || h <= 0 || w > 32768 || h > 32768 || w * h > 67108864 || (!is_str(raw_data) && !is_bytes(raw_data)) || raw_data.len != w * h * 8 { return -1 }
   _tex_cache_init()
   def key = _texture_live_cache_key(path, 143, mips, filter, wrap_s, wrap_t, "", "hdr-v2")
   if _tex_cache_enabled == 1 && path != "" {
      def id = int(_texture_cache.get(key, -1))
      if _texture_cached_id_valid(id) { return id }
   }
   def ptr source = __ffi_untag_ptr(raw_data)
   def int levels = mips ? render_texture.rgba_mip_level_count(w, h) : 1
   def int size = render_texture.bc_mip_bytes(w, h, 143, levels)
   def target = _texture_disk_cache_path_maybe(path, 143, mips, filter, wrap_s, wrap_t, disk_cache, "hdr-v2")
   def ptr blocks = size > 0 ? malloc(size) : 0
   mut int id = -1
   if blocks && render_bcn.encode_hdr_into(source, w, h, mips, blocks, size) {
      if _backend == BACKEND_VK { id = lib_vkr.create_texture_ex(w, h, blocks, 143, filter, wrap_s, wrap_t, mips, size) }
      elif _backend == BACKEND_GL { id = lib_glr.create_texture_ex(w, h, blocks, 143, filter, wrap_s, wrap_t, mips, size) }
      if id > 0 {
         def actual = _backend == BACKEND_GL ? lib_glr.texture_format(id) : lib_vkr.texture_format(id)
         if actual != 143 || !_texture_uploaded_id_matches(id, w, h) { id = -1 }
      }
      if id > 0 && disk_cache && !_texture_disable_disk_cache_writes() {
         def cap = _texture_cache_write_max_bytes()
         if target != "" && !file_exists(target) && (cap <= 0 || size <= cap) { _ = _texture_cache_write_ntex(target, w, h, 143, levels, blocks, size) }
      }
   }
   if blocks { free(blocks) }
   ;; Use native linear half floats if BC6H is unavailable. The Vulkan
   ;; generic uploader accepts an exact precomputed half mip chain.
   if id <= 0 && _backend == BACKEND_VK {
      if mips {
         def int n = render_bcn.half_mip_bytes(w, h, true)
         def ptr tail = malloc(n)
         if tail && render_bcn.generate_half_mips(source, w, h, tail, n) { id = lib_vkr.create_texture_ex(w, h, tail, 97, filter, wrap_s, wrap_t, true, n) }
         if tail { free(tail) }
      }
      if id <= 0 { id = lib_vkr.create_texture_ex(w, h, source, 97, filter, wrap_s, wrap_t, false, 0) }
   }
   ;; Legacy GL's software/fixed-function fallback is an LDR display path.
   ;; Preserve its old EXR preview convention without labeling it HDR.
   if id <= 0 {
      def ptr display_pixels = malloc(w * h * 4)
      if !display_pixels { return -1 }
      mut int i = 0
      while i < w * h {
         mut int c = 0
         while c < 3 {
            def f64 v = hdr.half_value(load16(source, i * 8 + c * 2))
            store8(display_pixels, int(pow(v / (1.0 + v), 1.0 / 2.2) * 255.0 + 0.5), i * 4 + c)
            c += 1
         }
         store8(display_pixels, 255, i * 4 + 3)
         i += 1
      }
      if _backend == BACKEND_GL { id = lib_glr.create_texture_ex(w, h, display_pixels, 37, filter, wrap_s, wrap_t, mips, 0) }
      elif _backend == BACKEND_VK { id = lib_vkr.create_texture_ex(w, h, display_pixels, 37, filter, wrap_s, wrap_t, mips, 0) }
      free(display_pixels)
   }
   if id <= 0 { return -1 }
   if _backend == BACKEND_VK { lib_vkr.set_texture_debug_meta(id, path, key) }
   if _tex_cache_enabled == 1 && path != "" { _texture_cache[key] = id }
   id
}

fn texture_load_hdr(str path, bool mips=true, bool disk_cache=true, int filter=1, int wrap_s=10497, int wrap_t=33071) int {
   "Loads true HDR radiance from EXR or native BC6H DDS."
   if _texture_is_dds(path) {
      def id = _texture_load_bc_dds(path, 143, mips, filter, wrap_s, wrap_t, true)
      if id > 0 { return id }
      return _texture_load_bc_dds(path, 144, mips, filter, wrap_s, wrap_t, true)
   }
   if !lib_str.endswith(lib_str.lower(path), ".exr") { return -1 }
   if disk_cache {
      def id = texture_try_load_hdr_cached(path, mips, filter, wrap_s, wrap_t)
      if id > 0 { return id }
   }
   def im = hdr_exr.load_hdr_path(path)
   if !is_dict(im) { return -1 }
   texture_upload_hdr(im, path, mips, disk_cache, filter, wrap_s, wrap_t)
}

fn texture_disk_cache_ready(
   str path,
   int format=37,
   bool use_mipmaps=false,
   int filter=-1,
   int wrap_s=10497,
   int wrap_t=10497,
   str usage=""
)  bool {
   "Returns true when a valid `.ntex` disk cache entry already exists for `path`."
   _ensure_texture_caches()
   if !is_str(path) || path.len == 0 || lib_str.startswith(path, "data:") { return false }
   if _texture_is_dds(path) || (format >= 131 && format <= 146) { return false }
   _tex_cache_init()
   def disk_cache_path = _texture_disk_cache_path_maybe(path, format, use_mipmaps, filter, wrap_s, wrap_t, true, usage)
   disk_cache_path != "" && file_exists(disk_cache_path)
}

fn texture_try_load_cached_ex(
   str path,
   int format=37,
   bool use_mipmaps=false,
   int filter=-1,
   int wrap_s=10497,
   int wrap_t=10497,
   str usage=""
)  int {
   "Returns a texture id from memory/disk cache without decoding the source image; returns -2 on cache miss."
   _ensure_texture_caches()
   if !is_str(path) || path.len == 0 || lib_str.startswith(path, "data:") { return -2 }
   if _texture_is_dds(path) || (format >= 131 && format <= 146) { return -2 }
   if _texture_skip_enabled() { return -2 }
   _tex_cache_init()
   def use_cache = _tex_cache_enabled == 1
   def cache_key = _texture_live_cache_key(path, format, use_mipmaps, filter, wrap_s, wrap_t, "", usage)
   if use_cache {
      def cached = _texture_cache.get(cache_key, -2)
      if cached != -2 {
         if _texture_cached_id_valid(cached) { return cached }
         _texture_cache = _texture_cache.delete(cache_key)
      }
   }
   def disk_cache_path = _texture_disk_cache_path_maybe(path, format, use_mipmaps, filter, wrap_s, wrap_t, true, usage)
   if disk_cache_path != "" && file_exists(disk_cache_path) {
      return _texture_cache_try_upload_ntex(disk_cache_path,
         format,
         filter,
         wrap_s,
         wrap_t,
         cache_key,
         use_cache,
         false,
         false,
         0, usage)
   }
   return -2
}

fn texture_load_ex(
   str path,
   int format=37,
   bool use_mipmaps=false,
   bool allow_disk_cache=true,
   int filter=-1,
   int wrap_s=10497,
   int wrap_t=10497,
   bool use_live_cache=true,
   str usage=""
)  int {
   "Loads images in explicit formats (37=linear, 43=sRGB). Static material usage selects BCn compression; empty usage keeps RGBA. DDS also accepts its native BCn format (0)."
   _ensure_texture_caches()
   if !_texture_gpu_ready() { return -1 }
   def trace_on = _texture_trace_enabled()
   def deep_on = _texture_deep_trace_enabled()
   def t0 = (trace_on || deep_on) ? ticks() : 0
   if _texture_skip_enabled() { return 0 }
   if _texture_is_dds(path) || (format >= 131 && format <= 146) || format == 0 {
      return _texture_load_bc_dds(path, format, use_mipmaps, filter, wrap_s, wrap_t, use_live_cache, usage)
   }
   _tex_cache_init()
   def use_cache = _tex_cache_enabled == 1 && use_live_cache
   def cache_key = _texture_live_cache_key(path, format, use_mipmaps, filter, wrap_s, wrap_t, "", usage)
   def disk_cache_path = _texture_disk_cache_path_maybe(path,
      format,
      use_mipmaps,
      filter,
      wrap_s,
      wrap_t,
      allow_disk_cache, usage)
   if use_cache {
      def cached = _texture_cache.get(cache_key, -2)
      if cached != -2 {
         if _texture_cached_id_valid(cached) {
            if deep_on { ui_profile.print_text("[tex:deep] cache_hit path=" + path + " tex=" + to_str(cached) + " fmt=" + to_str(format) + " filter=" + to_str(int(filter))) }
            return cached
         }
         _texture_cache = _texture_cache.delete(cache_key)
         if deep_on { ui_profile.print_text("[tex:deep] cache_drop_invalid path=" + path + " tex=" + to_str(cached)) }
      }
   }
   if disk_cache_path != "" && file_exists(disk_cache_path) {
      def cached_tex = _texture_cache_try_upload_ntex(disk_cache_path,
         format,
         filter,
         wrap_s,
         wrap_t,
         cache_key,
         use_cache,
         trace_on,
         deep_on,
         t0, usage)
      if cached_tex >= 0 { return cached_tex }
   }
   mut any img = 0
   mut loaded_from_disk_cache = false
   def dt0 = deep_on ? ticks() : 0
   if !img || !is_dict(img) { img = _texture_load_image_locked(path) }
   def decode_ms = deep_on ? (ui_profile.elapsed_ms(dt0)) : 0.0
   if !img || !is_dict(img) { ui_profile.print_text("[tex] FAIL decode src path=" + path) }
   if img && is_dict(img) && loaded_from_disk_cache && format != 9 {
      def cached_channels = int(img.get("channels", img.get("bpp", 4)))
      if cached_channels == 1 {
         if _texture_trace_enabled() { ui_profile.print_text("[tex] cache reload src path=" + path + " reason=unexpected_grayscale") }
         img = _texture_load_image_locked(path)
         loaded_from_disk_cache = false
      }
   }
   if !img || !is_dict(img) { return -1 }
   def tex_id = _texture_upload_image_ex(img,
      path,
      format,
      use_mipmaps,
      allow_disk_cache,
      filter,
      wrap_s,
      wrap_t,
      cache_key,
      disk_cache_path,
      use_cache,
      loaded_from_disk_cache,
      decode_ms,
      trace_on,
      deep_on,
      t0, true, usage)
   return tex_id
}

fn texture_upload_image_ex(
   dict img,
   str path,
   int format=37,
   bool use_mipmaps=false,
   bool allow_disk_cache=true,
   int filter=-1,
   int wrap_s=10497,
   int wrap_t=10497,
   str cache_key="",
   bool take_ownership=true,
   str usage=""
)  int {
   "Uploads a decoded image dict; static material usage selects native BCn compression and a separate cache identity."
   _ensure_texture_caches()
   if !img || !is_dict(img) { return -1 }
   if format >= 131 && format <= 146 {
      if take_ownership { lib_img.free(img) }
      return -1
   }
   if !_texture_gpu_ready() {
      if take_ownership { lib_img.free(img) }
      return -1
   }
   def trace_on = _texture_trace_enabled()
   def deep_on = _texture_deep_trace_enabled()
   def t0 = (trace_on || deep_on) ? ticks() : 0
   if _texture_skip_enabled() {
      if take_ownership { lib_img.free(img) }
      return 0
   }
   _tex_cache_init()
   def use_cache = _tex_cache_enabled == 1
   def cache_key_live = _texture_live_cache_key(path, format, use_mipmaps, filter, wrap_s, wrap_t, cache_key, usage)
   def disk_cache_path = _texture_disk_cache_path_maybe(path,
      format,
      use_mipmaps,
      filter,
      wrap_s,
      wrap_t,
      allow_disk_cache, usage)
   if use_cache && cache_key_live != "" {
      def cached = _texture_cache.get(cache_key_live, -2)
      if cached != -2 {
         def img_w, img_h = _dict_int(img, "width", 0), _dict_int(img, "height", 0)
         if _texture_uploaded_id_matches(cached, img_w, img_h) {
            if take_ownership { lib_img.free(img) }
            if deep_on { ui_profile.print_text("[tex:deep] cache_hit_upload path=" + path + " tex=" + to_str(cached) + " fmt=" + to_str(format) + " filter=" + to_str(int(filter))) }
            return cached
         }
         _texture_cache = _texture_cache.delete(cache_key_live)
         if deep_on { ui_profile.print_text("[tex:deep] cache_drop_invalid_upload path=" + path + " tex=" + to_str(cached)) }
      }
   }
   return _texture_upload_image_ex(img,
      path,
      format,
      use_mipmaps,
      allow_disk_cache,
      filter,
      wrap_s,
      wrap_t,
      cache_key_live,
      disk_cache_path,
      use_cache,
      false,
      0.0,
      trace_on,
      deep_on,
      t0,
      take_ownership, usage)
}

fn _texture_temp_alloc(any img, bool free_img, int bytes) ptr {
   def ptr = malloc(bytes)
   if !ptr && free_img { lib_img.free(img) }
   ptr
}

fn _texture_prepare_upload_pixels(
   dict img,
   ?ptr pixels,
   int w,
   int h,
   int channels,
   int format,
   bool free_img
) list {
   "Returns [upload_pixels, temp_pixels, channels] with on-demand format conversion."
   mut upload_pixels = pixels
   mut temp_pixels = 0
   if format == 9 {
      if channels != 1 {
         temp_pixels = _texture_temp_alloc(img, free_img, w * h)
         if !temp_pixels { return [0, 0, -1] }
         mut pi = 0
         while pi < w * h {
            def src = pixels + pi * channels
            def r = load8(src, 0)
            def g = channels > 1 ? load8(src, 1) : r
            def b = channels > 2 ? load8(src, 2) : r
            store8(temp_pixels, int((int(r) + int(g) + int(b)) / 3) & 255, pi)
            pi += 1
         }
         upload_pixels = temp_pixels
         channels = 1
      }
   } elif channels != 4 {
      temp_pixels = _texture_temp_alloc(img, free_img, w * h * 4)
      if !temp_pixels { return [0, 0, -1] }
      mut pi = 0
      while pi < w * h {
         def src = pixels + pi * channels
         def dst = temp_pixels + pi * 4
         if channels == 3 {
            store8(dst, load8(src, 0), 0)
            store8(dst, load8(src, 1), 1)
            store8(dst, load8(src, 2), 2)
            store8(dst, 255, 3)
         } elif channels == 2 {
            def g = load8(src, 0)
            store8(dst, g, 0)
            store8(dst, g, 1)
            store8(dst, g, 2)
            store8(dst, load8(src, 1), 3)
         } elif channels == 1 {
            def g = load8(src, 0)
            store8(dst, g, 0)
            store8(dst, g, 1)
            store8(dst, g, 2)
            store8(dst, 255, 3)
         } else {
            store8(dst, 255, 0)
            store8(dst, 255, 1)
            store8(dst, 255, 2)
            store8(dst, 255, 3)
         }
         pi += 1
      }
      upload_pixels = temp_pixels
      channels = 4
   }
   return [upload_pixels, temp_pixels, channels]
}

fn _texture_cache_src(bool loaded_from_disk_cache, str cache_label="") str {
   cache_label.len > 0 ? cache_label : (loaded_from_disk_cache ? "disk" : "src")
}

fn _texture_trace_upload_result(str path, str cache_src, bool trace_on, bool deep_on, int tex_id, int w, int h, int format, int filter, int channels, f64 decode_ms, f64 convert_ms, f64 upload_ms, int t0) int {
   if !_texture_uploaded_id_matches(tex_id, w, h) {
      if trace_on || deep_on {
         ui_profile.print_text(
            "[tex] gpu upload invalid path=" + path
            + " cache=" + cache_src
            + " tex=" + to_str(tex_id)
            + " expected=" + to_str(w) + "x" + to_str(h)
            + " fmt=" + to_str(format)
         )
      }
      return -1
   }
   if trace_on {
      ui_profile.print_text(
         "[tex] gpu upload path=" + path
         + " cache=" + cache_src
         + " " + to_str(w) + "x" + to_str(h)
         + " fmt=" + to_str(format)
         + " filter=" + to_str(int(filter))
         + " ms=" + to_str(upload_ms)
      )
   }
   if deep_on {
      ui_profile.print_text(
         "[tex:deep] path=" + path +
         " w=" + to_str(w) +
         " h=" + to_str(h) +
         " channels=" + to_str(channels) +
         " decode_ms=" + to_str(decode_ms) +
         " convert_ms=" + to_str(convert_ms) +
         " upload_ms=" + to_str(upload_ms) +
         " total_ms=" + to_str(ui_profile.elapsed_ms(t0)) +
         " cache=" + cache_src
      )
   }
   tex_id
}

fn _texture_upload_image_ex(
   dict img, str path, int format=37,
   bool use_mipmaps=false, bool allow_disk_cache=true, int filter=-1,
   int wrap_s=10497, int wrap_t=10497,
   str cache_key="", str disk_cache_path="",
   bool use_cache=true, bool loaded_from_disk_cache=false,
   f64 decode_ms=0.0, bool trace_on=false, bool deep_on=false,
   int t0=0, bool free_img=true, str usage=""
) int {
   "Uploads a decoded image dict to a GPU texture, handling format conversion and cache bookkeeping."
   _ensure_texture_caches()
   if !img || !is_dict(img) { return -1 }
   if !_texture_gpu_ready() {
      if free_img { lib_img.free(img) }
      return -1
   }
   def w, h = _dict_int(img, "width", 0), _dict_int(img, "height", 0)
   def pixels = img.get("data", 0)
   if w <= 0 || h <= 0 || !pixels {
      if trace_on || deep_on { ui_profile.print_text("[tex] skip upload invalid size path=" + path + " w=" + to_str(w) + " h=" + to_str(h)) }
      if free_img { lib_img.free(img) }
      return -1
   }
   mut channels = _dict_int(img, "channels", 0)
   if channels <= 0 || channels > 4 {
      def raw_bpp = _dict_int(img, "bpp", 0)
      if raw_bpp > 4 && raw_bpp % 8 == 0 { channels = raw_bpp / 8 } elif raw_bpp > 0 && raw_bpp <= 4 { channels = raw_bpp }
   }
   if channels <= 0 || channels > 4 { channels = 4 }
   def ct0 = deep_on ? ticks() : 0
   def prep = _texture_prepare_upload_pixels(img, pixels, w, h, channels, format, free_img)
   def upload_pixels = prep.get(0, 0)
   def temp_pixels = prep.get(1, 0)
   channels = int(prep.get(2, channels))
   if channels < 0 { return -1 }
   def upload_src = upload_pixels
   def upload_prebaked_bytes = 0
   def convert_ms = deep_on ? (ui_profile.elapsed_ms(ct0)) : 0.0
   def gt0 = deep_on ? ticks() : 0
   mut tex_id = -1
   mut int gpu_format = format
   ;; Static material textures use native compressed blocks. A failed or
   ;; unsupported compressed upload falls through to the original RGBA path.
   ;; BC5 material normals require the Vulkan shader's Z reconstruction.
   if usage != "" && channels == 4 && upload_src && (format == 37 || format == 43) {
      def ptr raw = __ffi_untag_ptr(upload_src)
      def int candidate = render_bcn.select_format(raw, w, h, usage, format)
      if candidate > 0 && (candidate != 141 || _backend == BACKEND_VK) {
         def int levels = use_mipmaps ? render_texture.rgba_mip_level_count(w, h) : 1
         def int encoded_size = render_texture.bc_mip_bytes(w, h, candidate, levels)
         def ptr blocks = encoded_size > 0 ? malloc(encoded_size) : 0
         if blocks && render_bcn.encode_into(raw, w, h, candidate, use_mipmaps, blocks, encoded_size) {
            if _backend == BACKEND_GL { tex_id = lib_glr.create_texture_ex(w, h, blocks, candidate, filter, wrap_s, wrap_t, use_mipmaps, encoded_size) }
            elif _backend == BACKEND_VK { tex_id = lib_vkr.create_texture_ex(w, h, blocks, candidate, filter, wrap_s, wrap_t, use_mipmaps, encoded_size) }
            if tex_id >= 0 {
               def actual = (_backend == BACKEND_GL) ? lib_glr.texture_format(tex_id) : lib_vkr.texture_format(tex_id)
               if actual != candidate || !_texture_uploaded_id_matches(tex_id, w, h) { tex_id = -1 }
            }
            if tex_id >= 0 {
               gpu_format = candidate
               if allow_disk_cache && disk_cache_path != "" && !file_exists(disk_cache_path) && !_texture_disable_disk_cache_writes() {
                  def int cap = _texture_cache_write_max_bytes()
                  if cap <= 0 || encoded_size <= cap {
                     def saved = _texture_cache_write_ntex(disk_cache_path, w, h, candidate, levels, blocks, encoded_size)
                     if trace_on { ui_profile.print_text("[tex] bcn cache saved=" + to_str(saved)) }
                  }
               }
            }
         }
         if blocks { free(blocks) }
      }
   }
   if tex_id < 0 && _backend == BACKEND_GL {
      tex_id = lib_glr.create_texture_ex(
         w,
         h,
         upload_src,
         format,
         filter,
         wrap_s,
         wrap_t,
         use_mipmaps,
         upload_prebaked_bytes, usage
      )
   } elif tex_id < 0 {
      tex_id = lib_vkr.create_texture_ex(
         w,
         h,
         upload_src,
         format,
         filter,
         wrap_s,
         wrap_t,
         use_mipmaps,
         upload_prebaked_bytes
      )
   }
   if gpu_format == format { tex_id = _texture_recover_upload_id(tex_id, w, h) }
   def upload_ms = deep_on ? (ui_profile.elapsed_ms(gt0)) : 0.0
   def cache_src = _texture_cache_src(loaded_from_disk_cache)
   tex_id = _texture_trace_upload_result(path, cache_src, trace_on, deep_on, tex_id, w, h, gpu_format, filter, channels, decode_ms, convert_ms, upload_ms, t0)
   if trace_on && tex_id < 0 {
      ui_profile.print_text(
         "[tex] gpu upload failed path=" + path
         + " " + to_str(w) + "x" + to_str(h)
         + " fmt=" + to_str(format)
         + " filter=" + to_str(int(filter))
         + " channels=" + to_str(channels)
         + " cache=" + cache_src
      )
   }
   if allow_disk_cache
   && usage == ""
   && !loaded_from_disk_cache
   && disk_cache_path != ""
   && !file_exists(disk_cache_path)
   && upload_pixels
   && channels == 4
   && format != 9
   && !_texture_disable_disk_cache_writes(){
      _ = _texture_cache_enqueue_write(disk_cache_path, w, h, format, use_mipmaps, upload_pixels)
   }
   if free_img { lib_img.free(img) }
   if temp_pixels { free(temp_pixels) }
   if tex_id < 0 { return -1 }
   if _backend == BACKEND_VK { lib_vkr.set_texture_debug_meta(tex_id, path, cache_key) }
   if use_cache && cache_key != "" { _texture_cache[cache_key] = tex_id }
   if trace_on { ui_profile.print_text("[tex] total path=" + path + " cache=" + cache_src + " ms=" + to_str(ui_profile.elapsed_ms(t0))) }
   return tex_id
}

fn texture_load_gltf(str uri, str base_path="", str usage="color", int filter=-1, any sampler_info=0) int {
   "Loads a glTF texture URI, choosing sRGB(43) for authored color maps and UNORM(37) for data maps."
   _ensure_texture_caches()
   if ui_profile.env_present_cached("NY_RENDER_DEBUG") { ui_profile.print_text("[render] loading texture: " + to_str(uri)) }
   if !is_str(uri) || uri.len == 0 { return -1 }
   def allow_disk_cache = usage != "emissive"
   def format = render_texture.material_texture_format(usage)
   def sampler_uses_mips = is_dict(sampler_info) && bool(sampler_info.get("min_uses_mips", false))
   def is_base_color = (usage == "base_color" || usage == "albedo" || usage == "diffuse" || usage == "color")
   if _tex_mips_cache < 0 {
      if ui_profile.env_present_cached("NY_TEX_MIPS") {
         _tex_mips_cache = ui_profile.env_toggle_cached("NY_TEX_MIPS", true) ? 1 : 0
      } else {
         _tex_mips_cache = ui_profile.env_toggle_cached("NY_TEX_MIPS", false) ? 1 : 0
      }
   }
   mut use_mips = _tex_mips_cache == 1 || sampler_uses_mips
   mut wrap_s = is_dict(sampler_info) ? int(sampler_info.get("wrap_s", 10497)) : 10497
   mut wrap_t = is_dict(sampler_info) ? int(sampler_info.get("wrap_t", 10497)) : 10497
   ;; Viewer-safe default for glTF base-color atlases.  Many sample glTFs pack
   ;; UV islands next to black/transparent padding.  Hardware/generated mips can
   ;; bleed that padding back into the island and create the ugly black bands
   ;; visible on Avocado.  Keep the authored/default wrap modes intact: glTF's
   ;; default sampler is REPEAT, and tests such as Unicode/TextureSettings rely
   ;; on it.
   if is_base_color && !ui_profile.env_truthy_cached("NY_GLTF_BASE_KEEP_SAMPLER") {
      if !ui_profile.env_truthy_cached("NY_GLTF_BASE_MIPS") { use_mips = false }
      if ui_profile.env_truthy_cached("NY_GLTF_BASE_CLAMP") {
         wrap_s = 33071
         wrap_t = 33071
      }
   }
   mut tex_filter = filter
   if tex_filter < 0 {
      if is_dict(sampler_info) && (sampler_info.get("mag_linear", false) || sampler_info.get("min_linear", false) || sampler_info.get("min_uses_mips", false)) { tex_filter = 1 }
      else if is_dict(sampler_info) && (sampler_info.get("mag_nearest", false) || sampler_info.get("min_nearest", false)) { tex_filter = 0 }
      else { tex_filter = 1 }
   }
   if lib_str.find(uri, "data:") == 0 { return _texture_load_gltf_attempt(uri, format, use_mips, false, tex_filter, wrap_s, wrap_t, usage) }
   mut norm_uri = uri
   if lib_str.startswith(norm_uri, "./") { norm_uri = lib_str.str_slice(norm_uri, 2, norm_uri.len) }
   norm_uri = lib_path.normalize(norm_uri)
   mut tex_id = _texture_load_gltf_attempt(norm_uri, format, use_mips, allow_disk_cache, tex_filter, wrap_s, wrap_t, usage)
   if tex_id > 0 { return tex_id }
   def _uri_is_already_resolved = lib_path.is_abs(norm_uri) || lib_str.startswith(norm_uri, base_path)
   if base_path.len > 0 && !_uri_is_already_resolved {
      def full = lib_path.normalize(lib_path.join(base_path, norm_uri))
      tex_id = _texture_load_gltf_attempt(full, format, use_mips, allow_disk_cache, tex_filter, wrap_s, wrap_t, usage)
      if tex_id > 0 { return tex_id }
   }
   if lib_str.startswith(uri, "./") && base_path.len > 0 && !_uri_is_already_resolved {
      def clean = lib_str.str_slice(uri, 2, uri.len)
      def full = lib_path.normalize(lib_path.join(base_path, clean))
      tex_id = _texture_load_gltf_attempt(full, format, use_mips, allow_disk_cache, tex_filter, wrap_s, wrap_t, usage)
      if tex_id > 0 { return tex_id }
   }
   return -1
}

mut int _texture_destroy_gen = 0
mut dict _mock_tex_sizes = dict(8)
mut dict _mock_tex_pixels = dict(8)
mut int _mock_next_tex = 1

fn texture_destroy_generation() int {
   "Returns a monotonically increasing counter incremented whenever a texture is destroyed."
   _texture_destroy_gen
}

fn texture_destroy(int tex) bool {
   "Releases a texture and its GPU memory."
   _ensure_texture_caches()
   if !is_int(tex) || tex <= 0 { return false }
   def cache_keys = dict_keys(_texture_cache)
   mut i = 0
   def cache_keys_n = cache_keys.len
   while i < cache_keys_n {
      def str k = to_str(cache_keys[i])
      if int(_texture_cache.get(k, -1)) == tex { _texture_cache = _texture_cache.delete(k) }
      i += 1
   }
   if _backend == BACKEND_GL { lib_glr.destroy_texture(tex) }
   elif _backend == BACKEND_VK { lib_vkr.destroy_texture(tex) }
   elif _backend == BACKEND_MOCK {
      if is_dict(_mock_tex_sizes) { _mock_tex_sizes = _mock_tex_sizes.delete(tex) }
      if is_dict(_mock_tex_pixels) { _mock_tex_pixels = _mock_tex_pixels.delete(tex) }
   } else { return false }
   _texture_destroy_gen += 1
   true
}

fn texture_update_rgba(int tex,int w,int h,ptr pixels) bool {
   "Replace a preview texture without allocating another descriptor."
   if tex<0 || w<=0 || h<=0 || !pixels { return false }
   if _backend==BACKEND_MOCK {
      if _mock_tex_sizes.get(tex,[])!=[w,h] { return false }
      _mock_tex_pixels[tex]=pixels
      return true
   }
   if _backend==BACKEND_VK { return lib_vkr.update_texture_rect(tex,0,0,w,h,pixels) }
   if _backend==BACKEND_GL { return lib_glr.update_texture_rect(tex,0,0,w,h,pixels) }
   false
}

fn texture_update_part(int tex,int x,int y,int w,int h,ptr pixels) bool {
   "Replace a rectangle of a texture, in the format it was made with."
   if tex<0 || w<=0 || h<=0 || !pixels { return false }
   if _backend==BACKEND_VK { return lib_vkr.update_texture_rect(tex,x,y,w,h,pixels) }
   if _backend==BACKEND_GL { return lib_glr.update_texture_rect(tex,x,y,w,h,pixels) }
   false
}

fn texture_create_rgba(int w, int h, any pixels, int format=37, int filter=1, int wrap_s=10497, int wrap_t=10497, bool use_mipmaps=false) int {
   "Creates a backend texture from raw RGBA-like pixel memory."
   if w <= 0 || h <= 0 || !pixels { return -1 }
   if format >= 131 && format <= 146 { return -1 }
   ;; The id a backend returns from create_texture_ex is not dependable across
   ;; routes (callers saw another texture's slot), so it is resolved the same
   ;; way the file loaders do: against the slot the backend created last.
   if _backend == BACKEND_GL { return _texture_recover_upload_id(lib_glr.create_texture_ex(w, h, pixels, format, filter, wrap_s, wrap_t, use_mipmaps, 0), w, h) }
   if _backend == BACKEND_VK { return _texture_recover_upload_id(lib_vkr.create_texture_ex(w, h, pixels, format, filter, wrap_s, wrap_t, use_mipmaps, 0), w, h) }
   if _backend == BACKEND_MOCK {
      if !is_dict(_mock_tex_sizes) { _mock_tex_sizes = dict(8) }
      if !is_dict(_mock_tex_pixels) { _mock_tex_pixels = dict(8) }
      def id = _mock_next_tex
      _mock_next_tex += 1
      _mock_tex_sizes[id] = [w, h]
      _mock_tex_pixels[id] = pixels
      return id
   }
   -1
}

fn create_cubemap(int face_size, list face_pixels_list) any {
   "Creates a cubemap texture from 6 RGBA8 face buffers on the active backend."
   if face_size <= 0 { return 0 }
   if !is_list(face_pixels_list) || face_pixels_list.len < 6 { return 0 }
   if _backend == BACKEND_GL { return lib_glr.create_cubemap(face_size, face_pixels_list) }
   lib_vkr.create_cubemap(face_size, face_pixels_list)
}

fn texture_bind_default() bool {
   "Binds the active backend's default white texture."
   if _backend == BACKEND_GL { return lib_glr.bind_default_texture() }
   if _backend == BACKEND_VK { lib_vkr.bind_default_texture() return true }
   false
}

fn texture_bind(int tex, int slot=0) bool {
   "Binds a texture to the specified shader sampler slot."
   slot
   if !is_int(tex) || tex <= 0 { return false }
   if _backend == BACKEND_GL { lib_glr.bind_texture(tex) return true }
   if _backend != BACKEND_VK { return false }
   lib_vkr.bind_texture(tex)
   true
}

fn texture_last_created_id() int {
   "Returns the latest texture id created by the active backend, or -1."
   if _backend == BACKEND_GL { return int(lib_glr.last_created_texture_id()) }
   if _backend == BACKEND_VK { return int(lib_vkr.last_created_texture_id()) }
   -1
}

fn texture_count() int {
   "Returns the number of live textures known by the active backend."
   if _backend == BACKEND_GL { return int(lib_glr.texture_count()) }
   if _backend == BACKEND_VK { return int(lib_vkr.texture_count()) }
   0
}

fn texture_size(int tex) list {
   "Returns [width, height] for a live texture id, or [0, 0] if unavailable."
   if !is_int(tex) || tex <= 0 { return [0, 0] }
   if _backend == BACKEND_MOCK {
      if !is_dict(_mock_tex_sizes) { return [0, 0] }
      def sz = _mock_tex_sizes.get(tex, 0)
      return is_list(sz) ? sz : [0, 0]
   }
   if _backend == BACKEND_GL {
      def gl_sz = lib_glr.texture_size(tex)
      return is_list(gl_sz) ? gl_sz : [0, 0]
   }
   if _backend != BACKEND_VK { return [0, 0] }
   def sz = lib_vkr.texture_size(tex)
   is_list(sz) ? sz : [0, 0]
}

fn draw_texture(int tex, f64 x, f64 y, f64 scale=1.0, any color=WHITE) bool {
   "Draws a texture at the given position with optional scale."
   if !is_int(tex) || tex <= 0 { return false }
   if scale <= 0.0 { return false }
   if _backend == BACKEND_MOCK {
      if !_cpu_buf || _cpu_w <= 0 || _cpu_h <= 0 { return false }
      if !is_dict(_mock_tex_sizes) || !is_dict(_mock_tex_pixels) { return false }
      def msz = _mock_tex_sizes.get(tex, 0)
      def px = _mock_tex_pixels.get(tex, 0)
      if !is_list(msz) || !is_list(px) { return false }
      def w, h = int(msz.get(0, 0)), int(msz.get(1, 0))
      if w <= 0 || h <= 0 || px.len < w * h * 4 { return false }
      def cr, cg = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
      def cb, ca = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
      def ox, oy = int(x), int(y)
      def tw, th = max(1, int(float(w) * scale)), max(1, int(float(h) * scale))
      mut dy = 0
      while dy < th {
         def py = oy + dy
         if py >= 0 && py < _cpu_h {
            def sy = min(h - 1, (dy * h) / th)
            mut dx = 0
            while dx < tw {
               def px_x = ox + dx
               if px_x >= 0 && px_x < _cpu_w {
                  def sx = min(w - 1, (dx * w) / tw)
                  def idx = ((sy * w) + sx) * 4
                  def r8 = float(int(px.get(idx, 0))) / 255.0 * cr
                  def g8 = float(int(px.get(idx + 1, 0))) / 255.0 * cg
                  def b8 = float(int(px.get(idx + 2, 0))) / 255.0 * cb
                  def a8 = float(int(px.get(idx + 3, 255))) / 255.0 * ca
                  store32(_cpu_buf, _cpu_pack_color(r8, g8, b8, a8), ((py * _cpu_w) + px_x) * 4)
               }
               dx += 1
            }
         }
         dy += 1
      }
      return true
   }
   if _backend != BACKEND_VK && _backend != BACKEND_GL { return false }
   def sz = (_backend == BACKEND_GL) ? lib_glr.texture_size(tex) : lib_vkr.texture_size(tex)
   if !is_list(sz) { return false }
   def w, h = sz.get(0, 0), sz.get(1, 0)
   if w <= 0 || h <= 0 { return false }
   def cr, cg = _color_at(color, 0, 1.0), _color_at(color, 1, 1.0)
   def cb, ca = _color_at(color, 2, 1.0), _color_at(color, 3, 1.0)
   if _backend == BACKEND_GL {
      lib_glr.draw_rect_tex(x, y, float(w) * scale, float(h) * scale, tex, cr, cg, cb, ca)
      return true
   }
   lib_vkr.draw_rect_tex(x, y, int(w * scale), int(h * scale), tex, cr, cg, cb, ca)
   true
}

fn font_load(str path, int size, any filter=FONT_FILTER_DEFAULT, any glyphs=nil) int {
   "Loads a TrueType font. Optional glyphs limits eager preparation; other glyphs load on demand."
   if _is_web() { return _web_font(path,size) }
   def id = _font_load_impl(path, size, int(filter), glyphs)
   if id { _default_font_fail_sizes = _default_font_fail_sizes.delete(max(4, size)) }
   if !id && _is_debug() { ui_profile.print_text("[GFX] Font load failed: " + to_str(path)) }
   id
}

fn font_load_lcd(str path, int size, any filter=FONT_FILTER_DEFAULT, any glyphs=nil) int {
   "Loads a TrueType font with horizontal RGB coverage for opaque Vulkan and native OpenGL windows. Transparent windows and software OpenGL use grayscale coverage."
   def id = _font_load_impl(path, size, int(filter), glyphs, true)
   if id { _default_font_fail_sizes = _default_font_fail_sizes.delete(max(4, size)) }
   if !id && _is_debug() { ui_profile.print_text("[GFX] LCD font load failed: " + to_str(path)) }
   id
}

fn font_at_size(int font, int size) int {
   "Returns a cached size variant of a loaded face, or the default face when font is zero."
   if size <= 0 { return font }
   if font <= 0 { return _ensure_default_font(size) }
   def face = _font_get(font)
   if !face { return _ensure_default_font(size) }
   if int(face.get("size", 0)) == size { return font }
   if face.get("_kind", "") == "builtin" { return _font_builtin_create(size) }
   mut variants = face.get("_size_variants", 0)
   if is_dict(variants) {
      def hit = variants.get(size, 0)
      if hit && _font_get(hit) { return hit }
   }
   def variant = _font_load_impl(to_str(face.get("path", "")), size, int(face.get("filter", FONT_FILTER_DEFAULT)), nil, _dict_bool(face, "lcd", false))
   if variant > 0 {
      if !is_dict(variants) { variants = dict(8) }
      variants[size] = variant
      face["_size_variants"] = variants
      return variant
   }
   font
}

fn font_load_first(list paths, int size, any filter=FONT_FILTER_DEFAULT, any glyphs=nil) int {
   "Loads the first available font from `paths`, resolving repo-relative paths when needed."
   if _is_web() { return _web_font(paths.get(0,""),size) }
   if !is_list(paths) || paths.len == 0 { return 0 }
   mut i = 0
   def paths_n = paths.len
   while i < paths_n {
      def raw = paths[i]
      if raw && is_str(raw) && raw.len > 0 {
         mut resolved = lib_path.resolve_repo_asset(raw)
         if !is_str(resolved) { resolved = raw }
         if resolved.len == 0 { resolved = raw }
         def fid = font_load(resolved, size, filter, glyphs)
         if fid { return fid }
      }
      i += 1
   }
   0
}

fn font_allow_color_fallback(int font, bool enabled=true) bool {
   "Enables or disables color-emoji fallback for a loaded font."
   def font_id = _resolve_text_font(font)
   mut f = _font_get(font_id)
   if !is_dict(f) { return false }
   f["allow_color_fallback"] = !!enabled
   _font_set(font_id, f)
   true
}

fn font_destroy(int font) bool {
   "Unloads a font and releases its memory and glyph caches."
   if _is_web() { return _web_font_free(font)!=0 }
   if !is_int(font) || font <= 0 { return false }
   if _backend == BACKEND_VK { renderer_wait_idle() }
   lib_vk_font.invalidate_text_run_cache()
   def font_obj = _font_get(font)
   if font_obj {
      _font_destroy_glyph_bitmaps(font, font_obj)
      _font_free_fast_glyphs(font_obj)
      _font_apply_atlas_chain(font_obj, false, true)
      if font_obj.get("data", 0) && is_dict(font_obj.get("info", 0)) { lib_ttf.unload(font_obj.get("info", 0)) }
   }
   _fonts = _fonts.delete(font)
   _font_dirty = _font_dirty.delete(font)
   _font_gpu_ready = _font_gpu_ready.delete(font)
   _font_sync_fast_id = -1
   if _default_font_id == font {
      _default_font_id = 0
      _default_font_fail_sizes = dict(8)
   }
   true
}

@jit
fn draw_text(int font, any text, f64 x, f64 y, any color=WHITE, f64 letter_spacing=0.0) bool {
   "Draws text at screen coordinates. Optional letter_spacing adjusts the gap between successive glyphs, in pixels."
   if _is_web() { return _web_text(_cpu_buf,_cpu_w,_cpu_h,font,to_str(text),x,y,_pack_color_from(color,1.0,1.0,1.0,1.0,true),letter_spacing)!=0 }
   if letter_spacing == 0.0 { return _draw_text_impl(font, text, x, y, color) }
   def s = is_str(text) ? text : to_str(text)
   def font_id = _resolve_text_font(font)
   def face = _font_get(font_id)
   if face && face.get("info", 0) {
      return _draw_text_ttf(font_id, s, x, y, color, letter_spacing)
   }
   def px = face ? float(face.get("scale", 1.45)) : 1.45
   def line_height = face ? float(face.get("line_height", 13.6)) : 13.6
   _draw_text_builtin(s, x, y, color, letter_spacing, px, line_height)
}

fn measure_text(int font, any text, f64 letter_spacing=0.0) list {
   "Returns [width, height] of text in pixels, with the same optional glyph spacing as draw_text."
   if _is_web() { return [_web_width(font,to_str(text),letter_spacing),_web_height(font)] }
   if !is_str(text) { text = to_str(text) }
   def font_id = _resolve_text_font(font)
   def before_prime = _font_get(font_id)
   if !before_prime { return [0.0, 0.0] }
   def line_h = before_prime.get("line_height", 16.0)
   def glyphs_ptr0 = before_prime.get("fast_glyphs", 0)
   if glyphs_ptr0 && letter_spacing == 0.0 && _text_is_simple_ascii(text) && !ui_profile.env_truthy_cached("NY_VK_FORCE_SHAPE_ASCII") &&
   _ascii_text_shapes_plainly(font_id, text) {
      _font_maybe_prime_string(font_id, text)
      def page0 = load64(glyphs_ptr0, 0)
      if page0 {
         mut pen_ascii = 0.0
         mut ok_ascii = true
         def tn = text.len
         mut ti = 0
         while ti < tn {
            def g_off = ptr_add(page0, (load8(text, ti) & 255) * 48)
            if load32(g_off, 40) == 0 {
               ok_ascii = false
               break
            }
            pen_ascii += load32_f32(g_off, 0)
            ti += 1
         }
         if ok_ascii { return [pen_ascii, line_h] }
      }
   }
   if !lib_shape.supports(text) { return [0.0, line_h] }
   _font_prime_string(font_id, text)
   def f = _font_get(font_id)
   if !f { return [0.0, 0.0] }
   def glyphs_ptr = f.get("fast_glyphs", 0)
   def info = f.get("info", 0)
   def size = f.get("size", 16.0)
   def line_h2 = f.get("line_height", line_h)
   if info {
      def shaped = _ttf_measure_native_shape(font_id, f, text, letter_spacing)
      if shaped.get(0, false) { return [float(shaped.get(1, 0.0)), line_h2] }
   }
   if !glyphs_ptr { return [float(text.len) * line_h2 * 0.5, line_h2] }
   mut pen_x = 0.0
   mut max_x = 0.0
   mut lines = 1
   mut prev_gi = -1
   def n = text.len
   mut i = 0
   while i < n {
      def nxt = _utf8_next_cp(text, i, n)
      def int cp = int(nxt.get(0, 0))
      i = int(nxt.get(1, i + 1))
      if cp == 10 {
         if pen_x > max_x { max_x = pen_x }
         pen_x = 0.0
         lines += 1
         prev_gi = -1
         continue
      }
      if cp == 13 { prev_gi = -1 continue }
      if cp == 9 {
         def sp_tab = lib_vkr._vkr_glyph_get_off(glyphs_ptr, 32)
         def tab_cell = (sp_tab && load32(sp_tab, 40) != 0) ? load32_f32(sp_tab, 0) : line_h2 * 0.5
         def tab_w = max(1.0, tab_cell * 4.0)
         def rel_x = letter_spacing != 0.0 ? max(0.0, pen_x) : pen_x
         pen_x = float(int(rel_x / tab_w) + 1) * tab_w
         prev_gi = -1
         continue
      }
      if prev_gi >= 0 && letter_spacing != 0.0 { pen_x += letter_spacing }
      mut gi = 0
      if info {
         gi = lib_ttf.get_glyph_index(info, cp)
         if gi == 0 && cp != 63 { gi = lib_ttf.get_glyph_index(info, 63) }
         if prev_gi >= 0 && gi > 0 { pen_x += float(lib_ttf.get_kern(info, prev_gi, gi, int(size))) }
      }
      def g_off = lib_vkr._vkr_glyph_get_off(glyphs_ptr, cp)
      if g_off && load32(g_off, 40) != 0 {
         def adv = load32_f32(g_off, 0)
         pen_x += adv
      } else {
         def sp_off = lib_vkr._vkr_glyph_get_off(glyphs_ptr, 32)
         def cells = cp > 255 && (info || letter_spacing == 0.0) ? 2.0 : 1.0
         if sp_off && load32(sp_off, 40) != 0 { pen_x += load32_f32(sp_off, 0) * cells } else { pen_x += line_h2 * 0.5 * cells }
      }
      prev_gi = gi
   }
   if pen_x > max_x { max_x = pen_x }
   [max_x, float(lines) * line_h2]
}

fn measure_text_plain(int font, any text) f64 {
   "Fast unshaped advance sum for ASCII UI fitting. Avoids shaper calls per unique string."
   if !is_str(text) { text = to_str(text) }
   def font_id = _resolve_text_font(font)
   def f = _font_get(font_id)
   if !f { return 0.0 }
   def f64 line_h = float(f.get("line_height", 16.0))
   def n = text.len
   def glyphs_ptr = f.get("fast_glyphs", 0)
   if !glyphs_ptr || n <= 0 { return float(n) * line_h * 0.5 }
   def page0 = load64(glyphs_ptr, 0)
   if !page0 { return float(n) * line_h * 0.5 }
   mut f64 pen = 0.0
   mut i = 0
   while i < n {
      def g_off = ptr_add(page0, (load8(text, i) & 255) * 48)
      if load32(g_off, 40) != 0 { pen += load32_f32(g_off, 0) } else { pen += line_h * 0.5 }
      i += 1
   }
   pen
}

fn measure_text_fast_fit_bound(int font, any text) f64 {
   "Returns a conservative width upper bound for simple Latin/ASCII text from loaded fast-glyph advances, or -1 when exact shaping is required."
   if !is_str(text) { return -1.0 }
   def s = text
   def n = s.len
   if n <= 0 || n > 128 { return -1.0 }
   def font_id = _resolve_text_font(font)
   def f = _font_get(font_id)
   if !f { return -1.0 }
   def ptr root_ptr = f.get("fast_glyphs", 0)
   if !root_ptr { return -1.0 }
   mut f64 sum = 0.0
   mut int count = 0
   mut i = 0
   while i < n {
      def b0 = load8(s, i) & 255
      mut int cp = 0
      if b0 < 128 {
         if b0 < 32 || b0 == 127 { return -1.0 }
         cp = b0
         i += 1
      } elif b0 >= 0xC2 && b0 < 0xE0 && i + 1 < n {
         def b1 = load8(s, i + 1) & 255
         if (b1 & 0xC0) != 0x80 { return -1.0 }
         cp = ((b0 & 31) << 6) | (b1 & 63)
         if cp < 0xA0 || cp > 0x024F { return -1.0 }
         i += 2
      } elif b0 >= 0xE0 && b0 < 0xF0 && i + 2 < n {
         def b1 = load8(s, i + 1) & 255
         def b2 = load8(s, i + 2) & 255
         if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 { return -1.0 }
         cp = ((b0 & 15) << 12) | ((b1 & 63) << 6) | (b2 & 63)
         if cp < 0x2000 || cp > 0x206F { return -1.0 }
         i += 3
      } else {
         return -1.0
      }
      def page_idx = cp >> 8
      if page_idx >= 16 { return -1.0 }
      def ptr page = load64(root_ptr, page_idx * 8)
      if !page { return -1.0 }
      def off = ptr_add(page, (cp & 255) * 48)
      if load32(off, 40) == 0 { return -1.0 }
      def adv = load32_f32(off, 0)
      if adv <= 0.0 && cp != 32 { return -1.0 }
      sum += float(adv)
      count += 1
   }
   if count <= 0 { return -1.0 }
   sum + float(count) * 0.75 + 2.0
}

mut _mt_cache = dict(256)

fn _ensure_mt_cache() dict {
   if !is_dict(_mt_cache) { _mt_cache = dict(256) }
   _mt_cache
}

@jit
fn measure_text_fast(int font, any text) list {
   "Cached version of measure_text for repeated short strings."
   if !is_str(text) { return measure_text(font, text) }
   if text.len > 256 { return measure_text(font, text) }
   def key = to_str(font) + ":" + text
   def mtc = _ensure_mt_cache()
   def res = mtc.get(key, 0)
   if res { return res }
   def sz = measure_text(font, text)
   _mt_cache = cache.cache_put_reset(mtc, key, sz, 4096, 256)
   sz
}

fn draw_text_centered(int font, any text, f64 cx, f64 cy, any color=WHITE) bool {
   "Draws text centered on both axes so the measured pixel box is centered at(cx, cy)."
   def m = measure_text_fast(font, text)
   def fw = m.len > 0 ? m[0] : 0.0
   def fh = m.len > 1 ? m[1] : 0.0
   draw_text(font, text, cx - fw * 0.5, cy - fh * 0.5, color)
}

fn draw_text_centered_x(int font, any text, f64 cx, f64 y, any color=WHITE) bool {
   "Draws text centered horizontally on x but with the line box top placed at y(a normal draw_text y)."
   def m = measure_text_fast(font, text)
   def fw = m.len > 0 ? m[0] : 0.0
   draw_text(font, text, cx - fw * 0.5, y, color)
}

fn draw_text_pair(int big_font, any main, int sub_font=0, any sub="", f64 cx=0.0, f64 cy=0.0, f64 gap=24.0, any color=WHITE) bool {
   "Draws a large `main` title and a smaller `sub` subtitle as one vertically centered pair around cy. Pass sub_font=0 to draw only the main line."
   def mh = measure_text_fast(big_font, main)
   def mw = mh.len > 0 ? mh[0] : 0.0
   def fh = mh.len > 1 ? mh[1] : 0.0
   mut sub_w = 0.0
   mut sub_h = 0.0
   if sub_font > 0 {
      def sh = measure_text_fast(sub_font, sub)
      sub_w = sh.len > 0 ? sh[0] : 0.0
      sub_h = sh.len > 1 ? sh[1] : 0.0
   }
   def block_h = fh + sub_h + gap
   def top = cy - block_h * 0.5
   draw_text(big_font, main, cx - mw * 0.5, top, color)
   if sub_font > 0 {
      draw_text(sub_font, sub, cx - sub_w * 0.5, top + fh + gap, color)
   }
   true
}

fn terminal_fast_text_supported() bool {
   "Returns true when the active backend exposes the packed terminal glyph path."
   if _backend == BACKEND_GL { return _font_can_use_fast_gl_text() }
   if _backend == BACKEND_VK { return _font_can_use_fast_vk_text() }
   false
}

fn font_fast_glyph_present(ptr glyphs_ptr, int cp) bool {
   "Returns true when a prebuilt fast glyph exists for the active backend."
   if !glyphs_ptr { return false }
   if _backend == BACKEND_VK {
      if !_font_can_use_fast_vk_text() { return false }
      return bool(lib_vkr._vkr_glyph_present(glyphs_ptr, cp))
   }
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() {
      def off = _gl_fast_glyph_off(glyphs_ptr, cp)
      if !off || load32(off, render_shared.GLYPH_PRESENT) == 0 { return false }
      def bw = load32_f32(off, render_shared.GLYPH_BW)
      def bh = load32_f32(off, render_shared.GLYPH_BH)
      if bw <= 0.0 || bh <= 0.0 { return cp == 32 || cp == 160 }
      _backend_texture_id_valid(_fast_glyph_texture_id(off))
   }
   false
}

fn font_fast_glyph_texture(ptr glyphs_ptr, int cp) int {
   "Returns the texture id for a prebuilt fast glyph, or -1 if unavailable."
   if !glyphs_ptr { return -1 }
   if _backend == BACKEND_VK {
      if !_font_can_use_fast_vk_text() { return -1 }
      def off = lib_vkr._vkr_glyph_get_off(glyphs_ptr, cp)
      return _fast_glyph_texture_id(off)
   }
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() {
      def off = _gl_fast_glyph_off(glyphs_ptr, cp)
      return _fast_glyph_texture_id(off)
   }
   -1
}

fn _gl_draw_text_glyph_fast(ptr glyphs_ptr, f64 x, f64 baseline_y, int cp, int color_u32) bool {
   if _backend != BACKEND_GL || !glyphs_ptr { return false }
   mut g_off = _gl_fast_glyph_off(glyphs_ptr, cp)
   ;; Terminal fast text must not draw a '?' / tofu rectangle for missing
   ;; glyphs.  Return false so vterm can route the codepoint through the
   ;; normal fallback/font-chain path instead of leaving white blocks.
   if !g_off || load32(g_off, render_shared.GLYPH_PRESENT) == 0 { return false }
   def bw = load32_f32(g_off, render_shared.GLYPH_BW)
   def bh = load32_f32(g_off, render_shared.GLYPH_BH)
   if bw <= 0.0 || bh <= 0.0 { return false }
   def tex_id = _fast_glyph_texture_id(g_off)
   if tex_id <= 0 { return false }
   def verts = _shape_scratch_alloc(VERTEX_STRIDE * 6)
   if !verts { return false }
   def gx = floor(x + load32_f32(g_off, render_shared.GLYPH_XOFF) + 0.5)
   def gy = floor(baseline_y - load32_f32(g_off, render_shared.GLYPH_YOFF) + 0.5)
   def col = (load32(g_off, render_shared.GLYPH_IS_COLOR) & 1) != 0 ? 0xffffffff : color_u32
   _gl_store_text_quad(
      verts,
      gx,
      gy,
      bw,
      bh,
      load32_f32(g_off, render_shared.GLYPH_U1),
      load32_f32(g_off, render_shared.GLYPH_V1),
      load32_f32(g_off, render_shared.GLYPH_U2),
      load32_f32(g_off, render_shared.GLYPH_V2),
      col
   )
   _gl_fast_text_flush(verts, 1, tex_id)
   true
}

fn _gl_draw_terminal_glyph_fast(any glyphs_ptr, f64 cell_x, f64 baseline_y, int cp, int color_u32) bool {
   if _backend != BACKEND_GL || !glyphs_ptr { return false }
   mut g_off = _gl_fast_glyph_off(glyphs_ptr, cp)
   if !g_off || load32(g_off, render_shared.GLYPH_PRESENT) == 0 { return false }
   mut bw = load32_f32(g_off, render_shared.GLYPH_BW)
   mut bh = load32_f32(g_off, render_shared.GLYPH_BH)
   if bw <= 0.0 || bh <= 0.0 { return false }
   def tex_id = _fast_glyph_texture_id(g_off)
   if tex_id <= 0 { return false }
   mut gx = floor(cell_x + load32_f32(g_off, render_shared.GLYPH_XOFF) + 0.5)
   mut gy = floor(baseline_y - load32_f32(g_off, render_shared.GLYPH_YOFF) + 0.5)
   def verts = _shape_scratch_alloc(VERTEX_STRIDE * 6)
   if !verts { return false }
   def col = (load32(g_off, render_shared.GLYPH_IS_COLOR) & 1) != 0 ? 0xffffffff : color_u32
   _gl_store_text_quad(
      verts,
      gx,
      gy,
      bw,
      bh,
      load32_f32(g_off, render_shared.GLYPH_U1),
      load32_f32(g_off, render_shared.GLYPH_V1),
      load32_f32(g_off, render_shared.GLYPH_U2),
      load32_f32(g_off, render_shared.GLYPH_V2),
      col
   )
   _gl_fast_text_flush(verts, 1, tex_id)
   true
}

fn draw_text_glyph_fast(ptr glyphs_ptr, f64 x, f64 y, int cp, any color, int tex_id=-1) bool {
   "Draws one glyph through the active backend fast path when available."
   def packed = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
   if _backend == BACKEND_VK && glyphs_ptr {
      if !_font_can_use_fast_vk_text() { return false }
      def g_off = lib_vkr._vkr_glyph_get_off(glyphs_ptr, cp)
      if !g_off || load32(g_off, render_shared.GLYPH_PRESENT) == 0 { return false }
      def gt = _fast_glyph_texture_id(g_off)
      if gt < 0 { return false }
      lib_vkr.__vkr_draw_text_glyph(glyphs_ptr, 0, x, y, cp, packed, tex_id)
      return true
   }
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() && glyphs_ptr {
      return _gl_draw_text_glyph_fast(glyphs_ptr, x, y, cp, packed)
   }
   false
}

fn _gl_draw_terminal_line_ptr(ptr line_ptr, int co, f64 px, f64 baseline_y, f64 cw, ptr glyphs_ptr, int skip_mask, int reverse_mask) bool {
   if _backend != BACKEND_GL || !line_ptr || !glyphs_ptr || co <= 0 { return false }
   ;; Batched fast path: allocate one scratch buffer for the whole line and
   ;; accumulate quads, flushing only when the glyph texture changes (rare —
   ;; most lines share one atlas page) or at end-of-line. The previous code
   ;; called _gl_draw_terminal_glyph_fast per cell, which issued one GL
   ;; draw_vertices call per visible cell — up to ~1920 draw calls for an
   ;; 80x24 terminal. This rewrite collapses that to 1-N draw calls.
   def cap = co * VERTEX_STRIDE * 6
   def verts = _shape_scratch_alloc(cap)
   if !verts { return false }
   mut glyphs = 0
   mut cur_tex = -1
   mut flush_off = 0
   mut drew = false
   mut c = 0
   while c < co {
      def off = c * 16
      def cp = load32(line_ptr, off)
      if cp > 32 {
         def md = load32(line_ptr, off + 12)
         if (md & skip_mask) == 0 {
            def g_off = _gl_fast_glyph_off(glyphs_ptr, cp)
            if g_off && load32(g_off, render_shared.GLYPH_PRESENT) != 0 {
               def bw = load32_f32(g_off, render_shared.GLYPH_BW)
               def bh = load32_f32(g_off, render_shared.GLYPH_BH)
               if bw > 0.0 && bh > 0.0 {
                  def tex_id = _fast_glyph_texture_id(g_off)
                  if tex_id > 0 {
                     ;; Flush pending batch when texture changes so each draw
                     ;; call uses a single atlas texture.
                     if cur_tex != -1 && cur_tex != tex_id && glyphs > 0 {
                        if _gl_fast_text_flush(verts + flush_off, glyphs, cur_tex) { drew = true }
                        flush_off += glyphs * VERTEX_STRIDE * 6
                        glyphs = 0
                     }
                     mut fg = load32(line_ptr, off + 4) | 0xff000000
                     if (md & reverse_mask) != 0 {
                        fg = load32(line_ptr, off + 8) | 0xff000000
                     }
                     def col = (load32(g_off, render_shared.GLYPH_IS_COLOR) & 1) != 0 ? 0xffffffff : fg
                     def gx = floor(px + float(c) * cw + load32_f32(g_off, render_shared.GLYPH_XOFF) + 0.5)
                     def gy = floor(baseline_y - load32_f32(g_off, render_shared.GLYPH_YOFF) + 0.5)
                     _gl_store_text_quad(
                        verts + flush_off + glyphs * VERTEX_STRIDE * 6,
                        gx, gy, bw, bh,
                        load32_f32(g_off, render_shared.GLYPH_U1),
                        load32_f32(g_off, render_shared.GLYPH_V1),
                        load32_f32(g_off, render_shared.GLYPH_U2),
                        load32_f32(g_off, render_shared.GLYPH_V2),
                        col
                     )
                     glyphs += 1
                     cur_tex = tex_id
                  }
               }
            }
         }
      }
      c += 1
   }
   if glyphs > 0 && cur_tex > 0 {
      if _gl_fast_text_flush(verts + flush_off, glyphs, cur_tex) { drew = true }
   }
   drew
}

fn draw_terminal_line_fast_ptr(ptr line_ptr, int cols, f64 x, f64 baseline_y, f64 cell_w, ptr glyphs_ptr, int skip_mask, int reverse_mask) bool {
   "Draws one terminal cell line through the active backend fast path when available."
   if !line_ptr || !glyphs_ptr || cols <= 0 { return false }
   if _backend == BACKEND_VK {
      if !_font_can_use_fast_vk_text() { return false }
      lib_vk_font.draw_terminal_line_ptr(line_ptr, cols, x, baseline_y, cell_w, glyphs_ptr, skip_mask, reverse_mask)
      return true
   }
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() {
      return _gl_draw_terminal_line_ptr(line_ptr, cols, x, baseline_y, cell_w, glyphs_ptr, skip_mask, reverse_mask)
   }
   false
}

fn _font_metric_line_height(dict f) f64 {
   def size = _dict_num(f, "size", 16.0)
   mut h = _dict_num(f, "line_height", size)
   if h <= 0.0 { h = size }
   h
}

fn _font_metric_source(int font) any { _font_get(font) }

fn font_line_height(int font) f64 {
   "Returns the configured line height for a font."
   def f = _font_metric_source(font)
   if !f { return 0.0 }
   _font_metric_line_height(f)
}

fn font_cell_advance(int font, int cp=48) f64 {
   "Pen advance the glyph atlas draws for `cp` (ASCII), in pixels. Hinted rasterizers round
   it to whole pixels, so it can differ from `measure_text` ; lay out monospace grids with this."
   def font_id = _resolve_text_font(font)
   def f = _font_get(font_id)
   def fallback = measure_text(font, chr(cp))
   if !f || cp < 0 || cp > 255 { return fallback.len > 0 ? float(fallback.get(0, 0.0)) : 0.0 }
   _font_maybe_prime_string(font_id, chr(cp))
   def glyphs_ptr = f.get("fast_glyphs", 0)
   def page0 = glyphs_ptr ? load64(glyphs_ptr, 0) : 0
   if page0 {
      def g_off = ptr_add(page0, cp * 48)
      if load32(g_off, 40) != 0 { return load32_f32(g_off, 0) }
   }
   fallback.len > 0 ? float(fallback.get(0, 0.0)) : 0.0
}

fn font_ascent(int font) f64 {
   "Returns the configured ascent for a font."
   def f = _font_metric_source(font)
   if !f { return 0.0 }
   mut a = _dict_num(f, "ascent", 0.0)
   if a <= 0.0 { a = _font_metric_line_height(f) * 0.8 }
   a
}

fn _font_defer_flush_mode() bool {
   if _font_defer_flush_enabled != -1 { return _font_defer_flush_enabled == 1 }
   _font_defer_flush_enabled = ui_profile.env_toggle_cached("NY_FONT_DEFER_FLUSH", true) ? 1 : 0
   _font_defer_flush_enabled == 1
}

fn draw_rect_fast(f64 x, f64 y, f64 w, f64 h, int c_u32) bool {
   "Draws a rectangle using a pre-packed color."
   if _backend == BACKEND_VK {
      lib_vkr.draw_rect_fast(x, y, w, h, c_u32)
      return true
   }
   if _backend == BACKEND_GL { return lib_glr.draw_rect_fast(x, y, w, h, c_u32) }
   if _backend == BACKEND_MOCK { return _cpu_draw_rect_packed(x, y, w, h, c_u32) }
   def a, b = float((c_u32 >> 24) & 255) / 255.0, float((c_u32 >> 16) & 255) / 255.0
   def g, r = float((c_u32 >> 8) & 255) / 255.0, float(c_u32 & 255) / 255.0
   draw_rect(x, y, w, h, [r, g, b, a])
}

fn draw_rect_outline_fast(f64 x, f64 y, f64 w, f64 h, int c_u32) bool {
   "Draws a 1px rectangle outline using a pre-packed color."
   if _backend == BACKEND_VK {
      lib_vkr.draw_rect_outline_fast(x, y, w, h, c_u32)
      return true
   }
   if _backend == BACKEND_GL {
      lib_glr.draw_rect_outline_fast(x, y, w, h, c_u32)
      return true
   }
   draw_rect_fast(x, y, w, 1.0, c_u32)
   draw_rect_fast(x, y + h - 1.0, w, 1.0, c_u32)
   draw_rect_fast(x, y, 1.0, h, c_u32)
   draw_rect_fast(x + w - 1.0, y, 1.0, h, c_u32)
   true
}

@jit
fn draw_rects_fast_ptr(ptr rects, int count, int stride=20) int {
   "Draws packed rect records: f32 x,y,w,h + u32 color."
   if count <= 0 || !rects { return 0 }
   if _backend == BACKEND_VK { return lib_vkr.draw_rects_fast_ptr(rects, count, stride) }
   if _backend == BACKEND_GL { return lib_glr.draw_rects_fast_ptr(rects, count, stride) }
   if _mock_fast_fill_enabled() { return count }
   if stride < 20 { stride = 20 }
   if _is_web() {
      return _web_rects(_cpu_buf,_cpu_w,_cpu_h,rects,count,stride,_cpu_clip_x0,_cpu_clip_y0,_cpu_clip_x1,_cpu_clip_y1)
   }
   mut i = 0
   while i < count {
      def rec = rects + i * stride
      draw_rect_fast(
         load32_f32(rec, 0), load32_f32(rec, 4),
         load32_f32(rec, 8), load32_f32(rec, 12),
         load32(rec, 16)
      )
      i += 1
   }
   count
}

@jit
fn draw_rects_sdf_ptr(ptr rects, int count, int stride=20) int {
   "Draws packed rect records through the rounded SDF pipeline when the backend supports it."
   if count <= 0 || !rects { return 0 }
   if _backend == BACKEND_VK { return lib_vkr.draw_rects_sdf_ptr(rects, count, stride) }
   if _mock_fast_fill_enabled() { return count }
   if stride < 32 { stride = 32 }
   mut i = 0
   while i < count {
      def rec = rects + i * stride
      def radius = load32_f32(rec, 20)
      if load32(rec, 24) == 1 {
         draw_rect_rounded_sdf_outline(load32_f32(rec, 0), load32_f32(rec, 4), load32_f32(rec, 8), load32_f32(rec, 12), radius, load32_f32(rec, 28), load32(rec, 16))
      } elif radius > 0.0 {
         draw_rect_rounded_sdf(load32_f32(rec, 0), load32_f32(rec, 4), load32_f32(rec, 8), load32_f32(rec, 12), radius, load32(rec, 16))
      } else { draw_rect_fast(load32_f32(rec, 0), load32_f32(rec, 4), load32_f32(rec, 8), load32_f32(rec, 12), load32(rec, 16)) }
      i += 1
   }
   count
}

@jit
fn draw_lines_2d_fast_ptr(ptr lines, int count, int stride=24) int {
   "Draws packed 2D line records: f32 x1,y1,x2,y2,thickness + u32 color."
   if count <= 0 || !lines { return 0 }
   if _backend == BACKEND_VK { return lib_vkr.draw_lines_2d_fast_ptr(lines, count, stride) }
   if _backend == BACKEND_GL { return lib_glr.draw_lines_2d_fast_ptr(lines, count, stride) }
   if stride < 24 { stride = 24 }
   mut i = 0
   while i < count {
      def rec = lines + i * stride
      draw_line_2d(
         load32_f32(rec, 0), load32_f32(rec, 4),
         load32_f32(rec, 8), load32_f32(rec, 12),
         load32(rec, 20), load32_f32(rec, 16)
      )
      i += 1
   }
   count
}

@jit
fn _font_can_use_fast_vk_text() bool {
   ;; Vulkan editor/terminal text must use the atlas path by default.  The
   ;; CPU/rect fallback is useful for diagnostics, but full editor frames can
   ;; generate too many per-pixel quads and make text disappear or drop frames.
   ;;
   ;; Debug toggles:
   ;;   NY_VK_SAFE_TEXT=1      force slow CPU/rect glyph fallback
   ;;   NY_VK_FAST_TEXT=0      disable atlas fast text
   ;;   NY_VK_FAST_TEXT=1      force atlas fast text
   ;;   NY_VK_TEXTURE_TEXT=1   force texture-glyph debug path
   if _backend != BACKEND_VK { return false }
   def int gen = ui_profile.env_generation()
   if gen != _font_fast_vk_env_gen {
      _font_fast_vk_env_gen = gen
      _font_fast_vk_env_val = !ui_profile.env_truthy_cached("NY_VK_SAFE_TEXT")
      if _font_fast_vk_env_val && ui_profile.env_present_cached("NY_VK_FAST_TEXT") {
         _font_fast_vk_env_val = ui_profile.env_enabled_cached("NY_VK_FAST_TEXT")
      }
   }
   _font_fast_vk_env_val
}

@jit
fn _font_can_use_fast_gl_text() bool {
   ;; Atlas text retains glyph coverage through ordinary alpha blending.
   ;; Keep the bitmap path available for diagnostics and visual comparisons.
   _backend == BACKEND_GL && ui_profile.env_toggle_cached("NY_GL_FAST_TEXT", true)
}

@jit
fn _font_vk_safe_cpu_text() bool {
   ;; Slow safety path for debugging only.  It rasterizes real TTF glyph pixels
   ;; into rects, so it remains useful when diagnosing atlas/driver issues,
   ;; but it is too expensive to be the default editor renderer.
   _backend == BACKEND_VK &&
   !_font_can_use_fast_vk_text() &&
   !ui_profile.env_truthy_cached("NY_VK_TEXTURE_TEXT")
}

fn _gl_text_baseline_y(any y, any ascent) f64 {
   floor(float(y) + float(ascent) + 0.5)
}

fn _gl_fast_glyph_off(ptr glyphs_ptr, int cp) ptr {
   if !glyphs_ptr || !_font_unicode_scalar_valid(cp) { return 0 }
   def page_idx = cp >> 8
   if page_idx >= 4352 { return 0 }
   def page = load64(glyphs_ptr, page_idx * 8)
   if !page { return 0 }
   ptr_add(page, (cp & 255) * 48)
}

fn _fast_glyph_texture_id(ptr glyph_off) int {
   if !glyph_off { return -1 }
   def raw = load32(glyph_off, render_shared.GLYPH_TEX)
   raw >= 2147483648 ? raw - 4294967296 : raw
}

fn _gl_store_text_quad(ptr p, f64 x, f64 y, f64 w, f64 h, f64 u1, f64 v1, f64 u2, f64 v2, int color_u32) bool {
   def x2 = x + w
   def y2 = y + h
   if gl_inspection.mode==0 {
      return render_shared.store_ui_quad(p,x,y,x2,y2,u1,v1,u2,v2,color_u32)
   }
   render_shared.store_vertex64_typed(p, 0, x,  y,  0.0, u1, v1, color_u32, 0)
   render_shared.store_vertex64_typed(p, 1, x,  y2, 0.0, u1, v2, color_u32, 0)
   render_shared.store_vertex64_typed(p, 2, x2, y2, 0.0, u2, v2, color_u32, 0)
   render_shared.store_vertex64_typed(p, 3, x2, y2, 0.0, u2, v2, color_u32, 0)
   render_shared.store_vertex64_typed(p, 4, x2, y,  0.0, u2, v1, color_u32, 0)
   render_shared.store_vertex64_typed(p, 5, x,  y,  0.0, u1, v1, color_u32, 0)
   true
}

fn _gl_fast_text_flush(ptr verts, int glyphs, int tex_id) bool {
   if !verts || glyphs <= 0 || tex_id < 0 { return false }
   if ui_profile.env_truthy_cached("NY_GL_TEXT_TRACE") {
      ui_profile.print_text("[gl:text] glyphs=" + to_str(glyphs) +
         " tex=" + to_str(tex_id) +
         " uv0=(" + to_str(load32_f32(verts, 12)) + "," + to_str(load32_f32(verts, 16)) + ")" +
         " uv1=(" + to_str(load32_f32(verts + VERTEX_STRIDE * 2, 12)) + "," + to_str(load32_f32(verts + VERTEX_STRIDE * 2, 16)) + ")" +
         " color=0x" + lib_str.to_hex(load32(verts, 20)))
   }
   ;; Fast text bypasses draw_rect_tex_uv(), so it must reset the GL UI material
   ;; itself.  Otherwise a previous textured/rotated draw can leave the texture
   ;; matrix or alternate UV offset active, which samples a thin atlas strip and
   ;; stretches it through the glyph quad.
   lib_glr.set_ui_material(-1, 0, 12)
   lib_glr.draw_vertices(verts, glyphs * 6, tex_id)
}

;; The header stores pending glyph count, atlas ID and capacity. Draws consume
;; vertices immediately, so long lines reuse a bounded scratch span in order.
def int GL_TEXT_BATCH_GLYPHS = 1024

fn _gl_text_batch(int bytes) ptr {
   if bytes <= 0 { return 0 }
   def int limit = min(bytes, GL_TEXT_BATCH_GLYPHS)
   def ptr batch = _shape_scratch_alloc(16 + limit * VERTEX_STRIDE * 6)
   if !batch { return 0 }
   store32(batch, 0, 0)
   store32(batch, 0, 4)
   store32(batch, limit, 8)
   batch
}

fn _gl_finish_text_batch(ptr batch) {
   def int count = load32(batch, 0)
   if count > 0 { _gl_fast_text_flush(batch + 16, count, load32(batch, 4)) }
}

fn _gl_append_text(ptr batch, int font_id, str text, f64 x, f64 y, int color_u32, ptr glyphs_ptr, f64 ascent, f64 line_h) bool {
   def ptr verts = batch + 16
   mut pen_x, pen_y = x, _gl_text_baseline_y(y, ascent)
   mut i = 0
   def n = text.len
   mut prev_gi = -1
   mut space_adv = -1.0
   mut int cur_tex = load32(batch, 4)
   mut int glyphs = load32(batch, 0)
   def int limit = load32(batch, 8)
   mut total = 0
   while i < n {
      mut int cp = load8(text, i) & 255
      if cp < 128 { i += 1 }
      else {
         def nxt = _utf8_next_cp(text, i, n)
         cp = int(nxt.get(0, 63))
         i = int(nxt.get(1, i + 1))
         if cp < 0 { cp = 63 }
      }
      if cp == 9 || cp == 10 || cp == 13 {
         def ctrl = _ttf_apply_control_cp(font_id, cp, line_h, x, pen_x, pen_y, prev_gi, space_adv)
         pen_x, pen_y = _list_num_safe(ctrl, 1, pen_x), _list_num_safe(ctrl, 2, pen_y)
         prev_gi = int(_list_any_safe(ctrl, 3, prev_gi))
         space_adv = _list_num_safe(ctrl, 4, space_adv)
         continue
      }
      mut g_off = _gl_fast_glyph_off(glyphs_ptr, cp)
      if !g_off || load32(g_off, render_shared.GLYPH_PRESENT) == 0 {
         g_off = _gl_fast_glyph_off(glyphs_ptr, 63)
      }
      if !g_off || load32(g_off, render_shared.GLYPH_PRESENT) == 0 {
         pen_x += float(line_h) * 0.5
         continue
      }
      def bw = load32_f32(g_off, render_shared.GLYPH_BW)
      if bw <= 0.0 {
         pen_x += load32_f32(g_off, render_shared.GLYPH_ADV)
         continue
      }
      def tex_id = _fast_glyph_texture_id(g_off)
      if tex_id <= 0 {
         pen_x += load32_f32(g_off, render_shared.GLYPH_ADV)
         continue
      }
      if glyphs >= limit || (cur_tex != tex_id && glyphs > 0) {
         _gl_fast_text_flush(verts, glyphs, cur_tex)
         glyphs = 0
      }
      cur_tex = tex_id
      def gx = floor(pen_x + load32_f32(g_off, render_shared.GLYPH_XOFF) + 0.5)
      def gy = floor(pen_y - load32_f32(g_off, render_shared.GLYPH_YOFF) + 0.5)
      def color = (load32(g_off, render_shared.GLYPH_IS_COLOR) & 1) != 0 ? 0xffffffff : color_u32
      _gl_store_text_quad(
         verts + glyphs * VERTEX_STRIDE * 6,
         gx, gy, bw, load32_f32(g_off, render_shared.GLYPH_BH),
         load32_f32(g_off, render_shared.GLYPH_U1), load32_f32(g_off, render_shared.GLYPH_V1),
         load32_f32(g_off, render_shared.GLYPH_U2), load32_f32(g_off, render_shared.GLYPH_V2),
         color
      )
      glyphs += 1
      total += 1
      pen_x += load32_f32(g_off, render_shared.GLYPH_ADV)
   }
   store32(batch, glyphs, 0)
   store32(batch, cur_tex, 4)
   total > 0
}

fn _gl_draw_text_fast_inner(int font_id, str text, f64 x, f64 y, int color_u32, any glyphs_ptr, f64 ascent, f64 line_h) bool {
   if _backend != BACKEND_GL || !is_str(text) || text.len <= 0 || !glyphs_ptr { return false }
   _font_maybe_prime_string(font_id, text)
   _font_sync_and_ensure_gpu(font_id)
   def ptr batch = _gl_text_batch(text.len)
   if !batch { return false }
   def drew = _gl_append_text(batch, font_id, text, x, y, color_u32, glyphs_ptr, ascent, line_h)
   _gl_finish_text_batch(batch)
   drew
}

fn _gl_draw_text_runs_flat_inner(int font_id, list runs, int color_u32, any glyphs_ptr, f64 ascent, f64 line_h, int stride=3, int color_slot=-1) bool {
   if _backend != BACKEND_GL || !is_list(runs) || runs.len < stride || !glyphs_ptr { return false }
   ;; The flat callers have primed the whole list and uploaded dirty pages.
   ;; Per-run color travels in each vertex. Only atlas changes force a flush.
   def int n = runs.len
   mut int bytes = 0
   mut int i = 0
   while i + stride <= n && bytes < GL_TEXT_BATCH_GLYPHS {
      def label = runs[i]
      if is_str(label) { bytes += label.len }
      i += stride
   }
   def ptr batch = _gl_text_batch(bytes)
   if !batch { return false }
   mut drew = false
   i = 0
   while i + stride <= n {
      def text = runs[i]
      if is_str(text) && text.len > 0 {
         def run_color = color_slot >= 0 ? int(runs[i + color_slot]) : color_u32
         if _gl_append_text(batch, font_id, text, float(runs[i + 1]), float(runs[i + 2]), run_color, glyphs_ptr, ascent, line_h) { drew = true }
      }
      i += stride
   }
   _gl_finish_text_batch(batch)
   drew
}

@inline
@jit
fn _font_sync_and_ensure_gpu(int font_id) bool {
   def want_backend = lib_atlas.atlas_get_backend()
   if _font_sync_fast_id == font_id && _font_sync_fast_backend == want_backend { return true }
   if _font_dirty.len > 0 && _font_dirty.get(font_id, false) {
      _font_flush_atlases(font_id)
      _font_dirty = _font_dirty.delete(font_id)
      _font_sync_fast_id = -1
   }
   _font_ensure_gpu_atlases(font_id)
   if _font_gpu_ready.get(font_id, false) && _font_gpu_backend.get(font_id, "") == want_backend {
      _font_sync_fast_id = font_id
      _font_sync_fast_backend = want_backend
   } else { _font_sync_fast_id = -1 }
   true
}

@jit
fn font_prepare(int font, any text=" ") int {
   "Primes a font string, ensures its atlas is available, and returns the resolved font id."
   if _is_web() { return font }
   def font_id = _resolve_text_font(font)
   if font_id <= 0 { return 0 }
   if is_str(text) && text.len > 0 { _font_maybe_prime_string(font_id, text) }
   _font_sync_and_ensure_gpu(font_id)
   font_id
}

;; Transform ordinary native font-atlas glyphs as geometry. The animation
;; supplies only a pose, never an image or a cached animation frame.
@noinline
fn _text_pose_point(f64 x,f64 y,f64 px,f64 py,f64 rotation,f64 sx,f64 sy,list perspective) list {
   def f64 dx=x-px,dy=y-py
   if perspective.len>=4 {
      def f64 rz=float(perspective[0]),ay=float(perspective[1]),ax=float(perspective[2]),distance=max(1.0,float(perspective[3]))
      def f64 x1=dx*cos(rz)-dy*sin(rz),y1=dx*sin(rz)+dy*cos(rz)
      def f64 x2=x1*cos(ay),z2=-x1*sin(ay)
      def f64 y3=y1*cos(ax)-z2*sin(ax),z3=y1*sin(ax)+z2*cos(ax)
      def f64 f=distance/max(1.0,distance-z3)
      return [px+x2*f,py+y3*f]
   }
   def f64 co=cos(rotation),si=sin(rotation),xx=dx*sx,yy=dy*sy
   [px+xx*co-yy*si,py+xx*si+yy*co]
}

@noinline
@effects(all)
fn draw_text_transformed(int font,str value,f64 x,f64 y,f64 size,int color,f64 rotation=0.0,f64 sx=1.0,f64 sy=1.0,list pivot=[],list perspective=[]) bool {
   "Centered text with affine or perspective pose, evaluated on the render owner using ordinary glyph atlas quads."
   if value.len==0 || size<=0.0 || sx==0.0 || sy==0.0 || ((color>>24)&255)==0 { return true }
   if !(size<=512.0 && abs(x)<=1000000.0 && abs(y)<=1000000.0 && abs(rotation)<=1000000.0 && abs(sx)<=64.0 && abs(sy)<=64.0) { return false }
   def int fid=font_prepare(font,value)
   def any raw=_font_get(fid)
   if !is_dict(raw) { return false }
   def dict f=raw
   def f64 base=max(1.0,float(f.get("size",16.0))),ratio=size/base
   def f64 line_h=font_line_height(fid),ascent=font_ascent(fid)
   def f64 px=pivot.len>=2 ? float(pivot[0]) : x,py=pivot.len>=2 ? float(pivot[1]) : y
   def bool identity=abs(rotation)<0.000001 && abs(sx-1.0)<0.000001 && abs(sy-1.0)<0.000001 && perspective.len<4
   if identity && abs(ratio-1.0)<0.001 {
      def list m=measure_text_fast(fid,value)
      return draw_text(fid,value,x-float(m.get(0,0.0))*0.5,y-line_h*0.5,color)
   }
   if _backend!=BACKEND_GL && _backend!=BACKEND_VK { return false }
   def ptr root=f.get("fast_glyphs",0)
   if !root { return false }
   mut list glyphs=[]
   mut f64 width=0.0
   mut int at=0
   while at<value.len && glyphs.len<128 {
      def list next=_utf8_next_cp(value,at,value.len)
      def int cp=int(next.get(0,63))
      at=max(at+1,int(next.get(1,at+1)))
      mut ptr g=_gl_fast_glyph_off(root,cp)
      if !g || load32(g,render_shared.GLYPH_PRESENT)==0 { g=_gl_fast_glyph_off(root,63) }
      if !g || load32(g,render_shared.GLYPH_PRESENT)==0 { continue }
      glyphs=glyphs.append(g)
      width+=load32_f32(g,render_shared.GLYPH_ADV)*ratio
   }
   if glyphs.len==0 { return false }
   def ptr verts=_shape_scratch_alloc(6*VERTEX_STRIDE)
   if !verts { return false }
   mut f64 pen=x-width*0.5
   def f64 baseline=y+(ascent-line_h*0.5)*ratio
   for item in glyphs {
      def ptr g=item
      def f64 w=load32_f32(g,render_shared.GLYPH_BW)*ratio,h=load32_f32(g,render_shared.GLYPH_BH)*ratio
      def int tex=_fast_glyph_texture_id(g)
      if w>0.0 && h>0.0 && _backend_texture_id_valid(tex) {
         def f64 left=pen+load32_f32(g,render_shared.GLYPH_XOFF)*ratio,top=baseline-load32_f32(g,render_shared.GLYPH_YOFF)*ratio
         def list a=_text_pose_point(left,top,px,py,rotation,sx,sy,perspective)
         def list b=_text_pose_point(left,top+h,px,py,rotation,sx,sy,perspective)
         def list d=_text_pose_point(left+w,top+h,px,py,rotation,sx,sy,perspective)
         def list e=_text_pose_point(left+w,top,px,py,rotation,sx,sy,perspective)
         def f64 u0=load32_f32(g,render_shared.GLYPH_U1),v0=load32_f32(g,render_shared.GLYPH_V1),u1=load32_f32(g,render_shared.GLYPH_U2),v1=load32_f32(g,render_shared.GLYPH_V2)
         def int ink=(load32(g,render_shared.GLYPH_IS_COLOR)&1)!=0 ? (color&0xff000000)|0xffffff : color
         def int index=_backend==BACKEND_VK ? tex : 0
         render_shared.store_vertex64_typed(verts,0,float(a[0]),float(a[1]),0.0,u0,v0,ink,index)
         render_shared.store_vertex64_typed(verts,1,float(b[0]),float(b[1]),0.0,u0,v1,ink,index)
         render_shared.store_vertex64_typed(verts,2,float(d[0]),float(d[1]),0.0,u1,v1,ink,index)
         render_shared.store_vertex64_typed(verts,3,float(d[0]),float(d[1]),0.0,u1,v1,ink,index)
         render_shared.store_vertex64_typed(verts,4,float(e[0]),float(e[1]),0.0,u1,v0,ink,index)
         render_shared.store_vertex64_typed(verts,5,float(a[0]),float(a[1]),0.0,u0,v0,ink,index)
         _=draw_vertices(verts,6,tex)
      }
      pen+=load32_f32(g,render_shared.GLYPH_ADV)*ratio
   }
   true
}

@jit
fn _draw_text_runs_list(int font_id, list runs, any color) bool {
   mut i = 0
   def n = runs.len
   while i < n {
      def run = runs[i]
      if is_list(run)&& run.len >= 3 { draw_text(font_id, run.get(0, ""), float(run.get(1, 0.0)), float(run.get(2, 0.0)), color) }
      i += 1
   }
   true
}

@jit
fn _draw_text_builtin_runs_list(list runs, any color) bool {
   mut i = 0
   def n = runs.len
   while i < n {
      def run = runs[i]
      if is_list(run)&& run.len >= 3 { _draw_text_builtin(run.get(0, ""), float(run.get(1, 0.0)), float(run.get(2, 0.0)), color) }
      i += 1
   }
   true
}

@jit
fn _prime_text_runs_list(int font_id, list runs) bool {
   mut i = 0
   def n = runs.len
   while i < n {
      def run = runs[i]
      if is_list(run) && run.len >= 1 { _font_maybe_prime_string(font_id, run.get(0, "")) }
      i += 1
   }
   true
}

@jit
fn _draw_text_runs_flat_list(int font_id, list runs, any color) bool {
   mut i = 0
   def n = runs.len
   while i + 2 < n {
      draw_text(font_id, runs[i], float(runs[i + 1]), float(runs[i + 2]), color)
      i += 3
   }
   true
}

@jit
fn _draw_text_runs_flat_color_list(int font_id, list runs) bool {
   mut i = 0
   def n = runs.len
   while i + 3 < n {
      draw_text(font_id, runs[i], float(runs[i + 1]), float(runs[i + 2]), int(runs[i + 3]))
      i += 4
   }
   true
}

@jit
fn _draw_text_builtin_runs_flat_list(list runs, any color) bool {
   mut i = 0
   def n = runs.len
   while i + 2 < n {
      _draw_text_builtin(runs[i], float(runs[i + 1]), float(runs[i + 2]), color)
      i += 3
   }
   true
}

@jit
fn _prime_text_runs_flat_list(int font_id, list runs) bool {
   mut i = 0
   def n = runs.len
   while i + 2 < n {
      def text = runs[i]
      if is_str(text) { _font_maybe_prime_string(font_id, text) }
      i += 3
   }
   true
}

@jit
fn _prime_text_runs_flat_color_list(int font_id, list runs) bool {
   def f = _font_get(font_id)
   if !f { return false }
   _prime_text_runs_flat_color_list_font(font_id, f, runs)
}

@jit
fn _prime_text_runs_flat_color_list_font(int font_id, any f, list runs) bool {
   def ascii_ready = f.get("ascii_preprimed", false) && _font_prime_mode() != 2
   mut any memo = 0
   mut i = 0
   def n = runs.len
   while i + 3 < n {
      def text = runs[i]
      if is_str(text) {
         mut need_prime = !ascii_ready
         if !need_prime {
            def tn = text.len
            mut j = 0
            while j + 8 <= tn {
               if (load64(text, j) & 0x8080808080808080) != 0 { need_prime = true break }
               j += 8
            }
            if !need_prime {
               while j < tn {
                  if (load8(text, j) & 128) != 0 { need_prime = true break }
                  j += 1
               }
            }
         }
         if need_prime {
            if !is_dict(memo) {
               memo = f.get("_prime_memo", 0)
               if !is_dict(memo) { memo = dict(64) f["_prime_memo"] = memo }
            }
            if !bool(memo.get(text, false)) {
               if _font_prime_string(font_id, text) { memo[text] = true }
            }
         }
      }
      i += 4
   }
   true
}

@jit
fn draw_text_batch(int font, list lines, f64 x, f64 y, f64 spacing, int color_u32) bool {
   "Draws multiple lines of text with minimal interpreter overhead."
   def font_id = _resolve_text_font(font)
   def n_lines = is_list(lines) ? lines.len : 0
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() && !_font_uses_lcd(font_id) {
      _font_sync_and_ensure_gpu(font_id)
      def f = _font_get(font_id)
      def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
      if glyphs_ptr {
         mut gi = 0
         mut drew_gl = false
         while gi < n_lines {
            drew_gl = _gl_draw_text_fast_inner(font_id, to_str(lines[gi]), x, y + float(gi) * float(spacing), color_u32, glyphs_ptr, f.get("ascent", 0.0), f.get("line_height", f.get("size", 16.0))) || drew_gl
            gi += 1
         }
         return drew_gl
      }
   }
   if _backend != BACKEND_VK || !_font_can_use_fast_vk_text() || _font_uses_lcd(font_id) {
      mut i = 0
      while i < n_lines {
         draw_text(font_id, lines[i], x, y + float(i) * float(spacing), color_u32)
         i += 1
      }
      return true
   }
   mut i = 0 while i < n_lines {
      _font_maybe_prime_string(font_id, lines[i])
      i += 1
   }
   _font_sync_and_ensure_gpu(font_id)
   def col = _pack_color_from(color_u32, 1.0, 1.0, 1.0, 1.0, true)
   def f = _font_get(font_id)
   def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
   if glyphs_ptr {
      lib_vkr.draw_text_batch(font_id, lines, x, y, spacing, col)
      return true
   }
   mut fi = 0
   while fi < n_lines {
      def line = lines[fi]
      def ly = y + float(fi) * float(spacing)
      if !_draw_text_ttf_fast(font_id, line, x, ly, col) {
         _draw_text_builtin(line, x, ly, col)
      }
      fi += 1
   }
   true
}

@jit
fn draw_text_runs(int font, list runs, any color=WHITE) bool {
   "Draws arbitrary [text, x, y] runs with shared font/color using the fastest backend path."
   def font_id = _resolve_text_font(font)
   def n_runs = is_list(runs) ? runs.len : 0
   if n_runs <= 0 { return false }
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() && !_font_uses_lcd(font_id) {
      _prime_text_runs_list(font_id, runs)
      _font_sync_and_ensure_gpu(font_id)
      def f = _font_get(font_id)
      def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
      if glyphs_ptr {
         def col_gl = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
         mut i_gl = 0
         mut drew_gl = false
         while i_gl < n_runs {
            def run = runs.get(i_gl, 0)
            if is_list(run) && run.len >= 3 {
               drew_gl = _gl_draw_text_fast_inner(font_id, to_str(run.get(0, "")), float(run.get(1, 0.0)), float(run.get(2, 0.0)), col_gl, glyphs_ptr, f.get("ascent", 0.0), f.get("line_height", f.get("size", 16.0))) || drew_gl
            }
            i_gl += 1
         }
         return drew_gl
      }
   }
   if !_font_can_use_fast_vk_text() || _font_uses_lcd(font_id) {
      _draw_text_runs_list(font_id, runs, color)
      return true
   }
   _prime_text_runs_list(font_id, runs)
   _font_sync_and_ensure_gpu(font_id)
   def col = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
   def f = _font_get(font_id)
   def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
   if glyphs_ptr {
      lib_vkr.draw_text_runs_ptr(font_id, runs, col, glyphs_ptr, f.get("ascent", 0.0), f.get("line_height", f.get("size", 16.0)))
      return true
   }
   _draw_text_builtin_runs_list(runs, col)
   true
}

@jit
fn draw_text_runs_flat(int font, list runs, any color=WHITE) bool {
   "Draws flat [text, x, y, ...] runs with shared font/color using the fastest backend path."
   def font_id = _resolve_text_font(font)
   def n = is_list(runs) ? runs.len : 0
   if n < 3 { return false }
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() && !_font_uses_lcd(font_id) {
      _prime_text_runs_flat_list(font_id, runs)
      _font_sync_and_ensure_gpu(font_id)
      def f = _font_get(font_id)
      def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
      if glyphs_ptr {
         def col_gl = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
         return _gl_draw_text_runs_flat_inner(font_id, runs, col_gl, glyphs_ptr, f.get("ascent", 0.0), f.get("line_height", f.get("size", 16.0)))
      }
   }
   if !_font_can_use_fast_vk_text() || _font_uses_lcd(font_id) {
      if _mock_fast_text_enabled() { return _draw_text_mock_flat_bars(runs, color) }
      _draw_text_runs_flat_list(font_id, runs, color)
      return true
   }
   _prime_text_runs_flat_list(font_id, runs)
   _font_sync_and_ensure_gpu(font_id)
   def f = _font_get(font_id)
   def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
   def col = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
   if glyphs_ptr {
      lib_vkr.draw_text_runs_flat_ptr(font_id, runs, col, glyphs_ptr, f.get("ascent", 0.0), f.get("line_height", f.get("size", 16.0)))
      return true
   }
   _draw_text_builtin_runs_flat_list(runs, col)
   true
}

@jit
fn draw_text_runs_flat_colors(int font, list runs) bool {
   "Draws flat [text, x, y, color, ...] runs with shared font and per-run packed colors."
   def font_id = _resolve_text_font(font)
   def n = is_list(runs) ? runs.len : 0
   if n < 4 { return false }
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() && !_font_uses_lcd(font_id) {
      _prime_text_runs_flat_color_list(font_id, runs)
      _font_sync_and_ensure_gpu(font_id)
      def f = _font_get(font_id)
      def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
      if glyphs_ptr {
         if _gl_draw_text_runs_flat_inner(font_id, runs, 0xffffffff, glyphs_ptr, f.get("ascent", 0.0), f.get("line_height", f.get("size", 16.0)), 4, 3) {
            return true
         }
      }
      _draw_text_runs_flat_color_list(font_id, runs)
      return true
   }
   if !_font_can_use_fast_vk_text() || _font_uses_lcd(font_id) {
      if _mock_fast_text_enabled() { return _draw_text_mock_flat_color_bars(runs) }
      _draw_text_runs_flat_color_list(font_id, runs)
      return true
   }
   def prof_t = ui_profile.enabled() ? ui_profile.now() : 0
   _prime_text_runs_flat_color_list(font_id, runs)
   if prof_t > 0 { ui_profile.mark("txt.prime", prof_t) prof_t = ui_profile.now() }
   _font_sync_and_ensure_gpu(font_id)
   if prof_t > 0 { ui_profile.mark("txt.sync", prof_t) prof_t = ui_profile.now() }
   def f = _font_get(font_id)
   def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
   if glyphs_ptr {
      lib_vkr.draw_text_runs_flat_color_ptr(font_id, runs, glyphs_ptr, f.get("ascent", 0.0), f.get("line_height", f.get("size", 16.0)))
      if prof_t > 0 { ui_profile.mark("txt.submit", prof_t) }
      return true
   }
   _draw_text_builtin_runs_flat_color_batched(runs)
   true
}

@jit
fn _draw_text_segment_fast(int font_id, list runs) bool {
   if !is_list(runs) || runs.len < 4 { return false }
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() && !_font_uses_lcd(font_id) {
      def f = _font_get(font_id)
      if f { _prime_text_runs_flat_color_list_font(font_id, f, runs) }
      _font_sync_and_ensure_gpu(font_id)
      def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
      if glyphs_ptr {
         def lh = f.get("line_height", nil)
         def line_h = lh != nil ? lh : f.get("size", 16.0)
         if _gl_draw_text_runs_flat_inner(font_id, runs, 0xffffffff, glyphs_ptr, f.get("ascent", 0.0), line_h, 4, 3) { return true }
      }
      _draw_text_runs_flat_color_list(font_id, runs)
      return true
   }
   if !_font_can_use_fast_vk_text() || _font_uses_lcd(font_id) {
      if _mock_fast_text_enabled() { return _draw_text_mock_flat_color_bars(runs) }
      _draw_text_runs_flat_color_list(font_id, runs)
      return true
   }
   def f = _font_get(font_id)
   if f { _prime_text_runs_flat_color_list_font(font_id, f, runs) }
   _font_sync_and_ensure_gpu(font_id)
   def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
   if glyphs_ptr {
      if !_text_batch_open { _begin_text_batch() _text_batch_open = true }
      def lh = f.get("line_height", nil)
      def line_h = lh != nil ? lh : f.get("size", 16.0)
      lib_vkr.draw_text_runs_flat_color_ptr_into(font_id, runs, glyphs_ptr, f.get("ascent", 0.0), line_h)
      return true
   }
   _draw_text_builtin_runs_flat_color_batched(runs)
   true
}

@jit
fn draw_text_segments_flat(list segments, int tail_font, list tail_runs) bool {
   "Draws a frame's font-segmented text run queue in one renderer text batch."
   def has_tail = is_list(tail_runs) && tail_runs.len >= 4
   if !is_list(segments) || (segments.len < 2 && !has_tail) { return false }
   _text_batch_open = false
   mut i = 0
   while i + 1 < segments.len {
      def seg = segments[i + 1]
      if is_list(seg) && seg.len >= 4 {
         def font = int(segments[i])
         def font_id = _resolve_text_font(font)
         if !_draw_text_segment_fast(font_id, seg) { _text_batch_open = false }
      }
      i += 2
   }
   if has_tail {
      def font_id = _resolve_text_font(tail_font)
      if !_draw_text_segment_fast(font_id, tail_runs) { _text_batch_open = false }
   }
   _text_batch_open = false
   true
}

@jit
fn _font_ascii_preprimed(str text) bool {
   if _font_prime_mode() == 2 { return false }
   mut i = 0
   def n = text.len
   while i + 8 <= n {
      if (load64(text, i) & 0x8080808080808080) != 0 { return false }
      i += 8
   }
   while i < n {
      if (load8(text, i) & 128) != 0 { return false }
      i += 1
   }
   true
}

@jit
fn _font_maybe_prime_string(int font_id, any text) bool {
   if !is_str(text) { return false }
   def f = _font_get(font_id)
   if f && f.get("ascii_preprimed", false) && _font_ascii_preprimed(text) { return true }
   _font_prime_string(font_id, text)
}

@jit
fn _font_prime_string(int font_id, any text) bool {
   if !is_str(text) { return false }
   def f = _font_get(font_id)
   if !f { return false }
   def ptr root_ptr = f.get("fast_glyphs", 0)
   if !root_ptr { return false }
   def n = text.len
   def ptr page0 = load64(root_ptr, 0)
   mut i = 0 while i < n {
      def b0 = load8(text, i) & 255
      if b0 < 128 {
         i += 1
         if b0 > 0 && (!page0 || load32(page0, b0 * 48 + 40) == 0) {
            _font_sync_fast_glyph(font_id, b0)
            if !page0 { page0 = load64(root_ptr, 0) }
         }
      } else {
         def nxt = _utf8_next_cp(text, i, n)
         def cp = int(nxt.get(0, 0))
         i = int(nxt.get(1, i + 1))
         if cp <= 0 || !_font_unicode_scalar_valid(cp) { continue }
         def page_idx = cp >> 8
         if page_idx >= 4352 { continue }
         def ptr page_ptr = load64(root_ptr, page_idx * 8)
         if !page_ptr || load32(page_ptr, (cp & 255) * 48 + 40) == 0 {
            _font_sync_fast_glyph(font_id, cp)
         }
      }
   }
   true
}

@jit
fn _resolve_text_font(int font) int {
   mut font_id = 0
   if is_int(font) && font > 0 { font_id = font }
   if font_id == 0 { font_id = _ensure_default_font(16) }
   font_id
}

fn _ascii_text_shapes_plainly(int font_id, str text) bool {
   ;; The ASCII fast paths read per-codepoint atlas advances and skip the
   ;; shaper, which is exact only when shaping maps each byte to its cmap glyph
   ;; with no offsets and no kerning, ligature, or contextual change. Decide
   ;; that once per font and string with the shaper itself, so kerned pairs
   ;; ("AV") and ligatures ("ffi") keep shaped output while plain UI labels
   ;; stay on the fast path.
   if !_font_get(font_id) { return false }
   _font_maybe_prime_string(font_id, text)
   def font_obj = _font_get(font_id)
   mut memo = font_obj.get("_ascii_plain", 0)
   if !is_dict(memo) || memo.len > 8192 {
      memo = dict(256)
      font_obj["_ascii_plain"] = memo
   }
   def known = int(memo.get(text, 0))
   if known != 0 { return known == 1 }
   mut plain = true
   def glyphs_ptr = font_obj.get("fast_glyphs", 0)
   def path = to_str(font_obj.get("path", ""))
   if !glyphs_ptr || !lib_shape.available() || path.len == 0 {
      plain = false
   } else {
      def shaped = lib_shape.shape(path, int(font_obj.get("size", 16)), text)
      def face = lib_shape.load_font(path)
      def page0 = load64(glyphs_ptr, 0)
      if !is_list(shaped) || shaped.len != text.len || !is_dict(face) || !page0 {
         plain = false
      } else {
         mut i = 0
         while plain && i < shaped.len {
            def item = shaped[i]
            def cp = load8(text, i) & 255
            def g_off = ptr_add(page0, cp * 48)
            if int(item.get(0, 0)) != lib_shape.glyph_index(face, cp) ||
            int(item.get(1, -1)) != i ||
            float(item.get(3, 0.0)) != 0.0 || float(item.get(4, 0.0)) != 0.0 ||
            float(item.get(5, 0.0)) != 0.0 || load32(g_off, 40) == 0 ||
            abs(float(item.get(2, 0.0)) - load32_f32(g_off, 0)) > 0.01 {
               plain = false
            }
            i += 1
         }
      }
   }
   memo[text] = plain ? 1 : 2
   plain
}

@jit
fn _text_is_simple_ascii(str s) bool {
   def n = s.len
   if n <= 0 { return false }
   mut i = 0
   while i < n {
      def b = load8(s, i) & 255
      if b < 32 || b > 126 { return false }
      i += 1
   }
   true
}

@jit
fn _draw_text_impl(int font, any text, f64 x, f64 y, any color=WHITE) bool {
   if !is_str(text) { text = to_str(text) }
   if _backend == BACKEND_MOCK && ui_profile.env_truthy_cached("NYTRIX_UI_REPLAY") {
      def replay_text_mode = ui_profile.env_lower_cached("NY_UI_MOCK_TEXT_FAST")
      if (replay_text_mode == "bar" || replay_text_mode == "bars") && text.len > 0 {
         def packed = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
         def width = min(max(3.0, float(text.len) * 6.5), 4096.0)
         draw_rect_fast(x, y + 8.0, width, 2.0, packed)
         return true
      }
      return _draw_text_builtin(text, x, y, color)
   }
   def font_id = _resolve_text_font(font)
   ;; Only once a GPU renderer is live (`_backend` defaults to Vulkan before
   ;; init), and only for strings the shaper leaves unchanged.
   def simple_ascii = _active_win && (_backend == BACKEND_VK || _backend == BACKEND_GL) &&
   _text_is_simple_ascii(text)
   if simple_ascii && font_id > 0 && _ascii_text_shapes_plainly(font_id, text) {
      if _backend == BACKEND_VK && _font_can_use_fast_vk_text() && !ui_profile.env_truthy_cached("NY_VK_FORCE_SHAPE_ASCII") {
         def packed = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
         if _draw_text_ttf_fast(font_id, text, x, y, packed) { return true }
      }
      if _backend == BACKEND_GL && _font_can_use_fast_gl_text() && !_font_uses_lcd(font_id) && !ui_profile.env_truthy_cached("NY_GL_FORCE_SHAPE_ASCII") {
         def f = _font_get(font_id)
         def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
         if glyphs_ptr {
            def packed = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
            if _gl_draw_text_fast_inner(font_id, text, x, y, packed, glyphs_ptr, f.get("ascent", 0.0), f.get("line_height", f.get("size", 16.0))) { return true }
         }
      }
   }
   if !lib_shape.supports(text) { return true }
   def use_native_shape = font_id > 0 && _shape_eligible(text) && lib_shape.available()
   if use_native_shape && (_backend == BACKEND_VK || _backend == BACKEND_GL) {
      if _draw_text_ttf(font_id, text, x, y, color) { return true }
   }
   if _backend == BACKEND_VK && font_id > 0 {
      def packed = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
      if _draw_text_ttf_fast(font_id, text, x, y, packed) { return true }
      ;; When Vulkan fast text is disabled, do not fall back to the tiny
      ;; builtin debug font.  That was the source of the unreadable blocky
      ;; terminal.  Use the real TTF glyph path; by default it rasterizes into
      ;; safe dynamic rects instead of sampling an unready atlas texture.
      if _draw_text_ttf(font_id, text, x, y, color) { return true }
      _draw_text_builtin(text, x, y, packed)
      return true
   }
   if _backend == BACKEND_GL && _font_can_use_fast_gl_text() && !_font_uses_lcd(font_id) && font_id > 0 {
      def f = _font_get(font_id)
      def ptr glyphs_ptr = f ? f.get("fast_glyphs", 0) : 0
      if glyphs_ptr {
         def packed = _pack_color_from(color, 1.0, 1.0, 1.0, 1.0, true)
         if _gl_draw_text_fast_inner(font_id, text, x, y, packed, glyphs_ptr, f.get("ascent", 0.0), f.get("line_height", f.get("size", 16.0))) { return true }
      }
   }
   if font_id > 0 && _draw_text_ttf(font_id, text, x, y, color) { return true }
   _draw_text_builtin(text, x, y, color)
   true
}

fn _font_uses_lcd(int font_id) bool {
   _dict_bool(_font_get(font_id), "lcd", false)
}

@jit
fn _draw_text_ttf_fast(int font_id, str text, f64 x, f64 y, int packed_color) bool {
   if _backend == BACKEND_VK && !_font_can_use_fast_vk_text() { return false }
   def f = _font_get(font_id)
   if !f || f.get("lcd", false) { return false }
   def glyphs_ptr = f.get("fast_glyphs", 0)
   if !glyphs_ptr { return false }
   _font_maybe_prime_string(font_id, text)
   _font_sync_and_ensure_gpu(font_id)
   def ascent = f.get("ascent", 0.0)
   def f_size = float(f.get("size", 16.0))
   def line_h = f.get("line_height", f_size)
   lib_vkr.__vkr_draw_text(font_id, text, x, y, packed_color, glyphs_ptr, ascent, line_h, 0)
   true
}

fn draw_text_3d(int font, any text, list pos, f64 size, any color=WHITE) bool {
   "Draws text in 3D space."
   if !is_list(pos) { return false }
   mut font_id = font
   if (!is_int(font_id) || font_id <= 0) && size > 0 { font_id = _ensure_default_font(int(size)) }
   draw_text(font_id, text, pos.get(0, 0.0), pos.get(1, 0.0), color)
}

fn mesh_build_grid(int radius=200, f64 spacing=5.0, f64 thickness=0.04, any color=[0.12, 0.15, 0.18, 1.0]) any {
   "Builds XZ grid mesh data as solid quads and returns `{ptr, cnt}`."
   def size = float(radius) * spacing
   def buf = malloc((radius * 2 + 1) * 12 * VERTEX_STRIDE)
   if !buf { return 0 }
   def c = color_pack(color.get(0), color.get(1), color.get(2), color.get(3))
   def thick = float(thickness) * 2.0
   mut idx = 0
   mut gi = 0 - radius
   while gi <= radius {
      def v = float(gi) * spacing
      idx = _grid_write_thick_line(buf, idx, -size, 0.0, v, size, 0.0, v, thick, c)
      idx = _grid_write_thick_line(buf, idx, v, 0.0, -size, v, 0.0, size, thick, c)
      gi += 1
   }
   {"ptr": buf, "cnt": idx}
}

fn mesh_build_axes(f64 length=1.0, f64 thickness=0.12) any {
   "Builds centered RGB axis sticks as a static triangle mesh."
   def vert_count = 36 * 3
   def buf = malloc(vert_count * VERTEX_STRIDE)
   if !buf { return 0 }
   def red = color_pack(1.0, 0.15, 0.05, 1.0)
   def green = color_pack(0.15, 1.0, 0.05, 1.0)
   def blue = color_pack(0.05, 0.15, 1.0, 1.0)
   mut idx = 0
   idx = _grid_write_thick_line(buf, idx, -length, 0.0, 0.0, length, 0.0, 0.0, thickness, red)
   idx = _grid_write_thick_line(buf, idx, 0.0, -length, 0.0, 0.0, length, 0.0, thickness, green)
   idx = _grid_write_thick_line(buf, idx, 0.0, 0.0, -length, 0.0, 0.0, length, thickness, blue)
   {"ptr": buf, "cnt": idx}
}

fn mesh_create(?ptr p, int count, bool is_lines=false) any {
   "Creates a static GPU mesh from raw vertex data(count vertices, packed stride)."
   mesh_create_ex(p, count, 0, is_lines)
}

fn mesh_create_static(?ptr p, int count, bool is_lines=false, any opts=0) any {
   "Creates a mesh backed by a static GPU buffer."
   mut mopts = is_dict(opts) ? opts : dict(4)
   mopts["storage"] = "static"
   mesh_create_ex(p, count, mopts, is_lines)
}

fn mesh_create_cpu(?ptr p, int count, bool is_lines=false, any opts=0) any {
   "Creates a mesh backed by host memory only."
   mut mopts = is_dict(opts) ? opts : dict(4)
   mopts["storage"] = "cpu"
   mesh_create_ex(p, count, mopts, is_lines)
}

fn _mesh_options(any opts, bool is_lines, bool indexed=false) list {
   def has_opts = is_dict(opts)
   def use_points = has_opts && opts.get("is_points", false)
   if use_points { is_lines = false }
   elif !is_lines && has_opts && opts.get("is_lines", false) { is_lines = true }
   [
      use_points,
      is_lines,
      has_opts ? opts.get("storage", "static") : "static",
      has_opts && opts.get("unlit", false),
      has_opts && opts.get("no_cull", false),
      has_opts ? opts.get("vc_mode", false) : false,
      indexed && has_opts && opts.get("index_type_u32", false)
   ]
}

fn _mesh_render_flags(bool use_points, bool is_lines, bool use_unlit, bool use_nocull, bool indexed=false) int {
   mut flags = use_points ? _MESH_GPU_POINTS : (is_lines ? _MESH_GPU_LINES : 0)
   if use_unlit { flags = flags | _MESH_GPU_UNLIT }
   if use_nocull { flags = flags | _MESH_GPU_NOCULL }
   if indexed { flags = flags | _MESH_GPU_INDEXED }
   flags
}

fn _mesh_base_result(int count, int idx_count, list opt) dict {
   def use_points = opt.get(0, false)
   def is_lines = opt.get(1, false)
   def use_unlit = opt.get(3, false)
   def use_nocull = opt.get(4, false)
   mut res = {
      "count": count, "is_lines": is_lines, "is_points": use_points,
      "draw_count": count, "draw_lines": is_lines, "draw_points": use_points,
      "draw_unlit": use_unlit, "draw_nocull": use_nocull
   }
   if idx_count > 0 {
      res["index_count"] = idx_count
      res["draw_index_count"] = idx_count
   } else {
      res["vc_mode"] = opt.get(5, false)
   }
   if use_unlit { res["unlit"] = true }
   if use_nocull { res["no_cull"] = true }
   res
}

fn _mesh_cpu_result(dict res, ?ptr p, int flags, ?ptr idx_ptr=nil, bool idx_u32=false) dict {
   res["ptr"] = p
   if idx_ptr {
      res["idx_ptr"] = idx_ptr
      res["index_type_u32"] = idx_u32
   }
   res["render_flags"] = flags
   res
}

fn _mesh_cpu_indexed_result(dict res, ?ptr p, int count, ?ptr idx_ptr, int idx_count, int flags, bool idx_u32=false) dict {
   mut out = _mesh_cpu_result(res, p, flags, idx_ptr, idx_u32)
   if !ui_profile.env_toggle_cached("NY_GLTF_DYNAMIC_GPU_INDEX", true) { return out }
   mut any sbuf = 0
   if _backend == BACKEND_GL {
      sbuf = lib_glr.create_static_index_buffer(idx_ptr, idx_count, idx_u32)
   } elif _backend == BACKEND_VK {
      sbuf = _tag_static_buffer(lib_vkr.create_static_index_buffer(idx_ptr, idx_count, idx_u32), "vk")
   } else {
      return out
   }
   if !sbuf { return out }
   def ih = sbuf.get("ibuf", 0)
   if !ih {
      _destroy_static_buffer_backend(sbuf)
      return out
   }
   def io = int(sbuf.get("ioffset", 0))
   out["sbuf"] = sbuf
   out["ibuf"] = ih
   out["ibuf_offset"] = io
   out["index_count"] = idx_count
   out["draw_index_count"] = idx_count
   out["dynamic_vertices"] = true
   out["gpu_draw"] = [0, 0, ih, io, count, idx_count, flags, idx_u32]
   out["gpu_draw_slab"] = _mesh_gpu_draw_slab(0, 0, ih, io, count, idx_count, flags, idx_u32)
   out
}

mut int _hiz_mesh_serial=0

fn _mesh_static_result(
   dict res,
   ?ptr p,
   dict sbuf,
   int flags,
   int count,
   ?ptr idx_ptr=nil,
   int idx_count=0
)  dict {
   def indexed = idx_ptr && idx_count > 0
   def final_idx_count = indexed ? sbuf.get("index_count", idx_count) : 0
   def idx_u32 = indexed ? sbuf.get("index_type_u32", false) : false
   def gh = sbuf.get("handle", 0)
   def go = sbuf.get("offset", 0)
   def ih = indexed ? sbuf.get("ibuf", 0) : 0
   def io = indexed ? sbuf.get("ioffset", 0) : 0
   res["ptr"] = p
   if indexed {
      res["idx_ptr"] = idx_ptr
      res["ibuf"] = ih
      res["ibuf_offset"] = io
      res["index_type_u32"] = idx_u32
      res["index_count"] = final_idx_count
      res["draw_index_count"] = final_idx_count
   }
   res["sbuf"] = sbuf
   res["backend"] = _static_buffer_backend(sbuf)
   res["sbuf_handle"] = gh
   res["sbuf_offset"] = go
   res["render_flags"] = flags
   res["gpu_draw"] = indexed ? [gh, go, ih, io, count, final_idx_count, flags, idx_u32] : [gh, go, 0, 0, count, 0, flags]
   ;; GL buffer names are integers. The pointer slab is for native Vulkan handles.
   res["gpu_draw_slab"] = res["backend"]=="gl" ? 0 : _mesh_gpu_draw_slab(gh, go, ih, io, count, final_idx_count, flags, idx_u32)
   _hiz_mesh_serial+=1
   res["hiz_mesh_serial"]=_hiz_mesh_serial
   res
}

fn mesh_create_ex(?ptr p, int count, any opts=0, bool is_lines=false) any {
   "Creates a mesh from raw vertex data. `opts.storage` may be `static` or `cpu`."
   if !p || count <= 0 { return 0 }
   def opt = _mesh_options(opts, is_lines, false)
   def use_points = opt.get(0, false)
   is_lines = opt.get(1, false)
   def storage = opt.get(2, "static")
   def use_unlit = opt.get(3, false)
   def use_nocull = opt.get(4, false)
   mut res = _mesh_base_result(count, 0, opt)
   def flags = _mesh_render_flags(use_points, is_lines, use_unlit, use_nocull, false)
   if storage == "cpu" || _backend == BACKEND_MOCK { return _mesh_cpu_result(res, p, flags) }
   if _backend == BACKEND_GL {
      def sbuf_gl = lib_glr.create_static_buffer(p, count)
      if !sbuf_gl { return _mesh_cpu_result(res, p, flags) }
      return _mesh_static_result(res, p, sbuf_gl, flags, count)
   }
   def sbuf = _tag_static_buffer(lib_vkr.create_static_buffer(p, count), "vk")
   if !sbuf { return 0 }
   _mesh_static_result(res, p, sbuf, flags, count)
}

fn _mesh_dag_uniform_vertices(ptr p,int count) bool {
   ;; A reduced triangle must not interpolate different authored colors or
   ;; select a different texture. Restrict this path to uniform opaque data.
   def int color=load32(p,20)
   def int tex=load32(p,60)
   if ((color>>24)&255)!=255 { return false }
   if tex!=0 && tex!=0xffffffff { return false }
   mut int i=0
   while i<count {
      if load32(p,i*VERTEX_STRIDE+20)!=color || load32(p,i*VERTEX_STRIDE+60)!=tex { return false }
      i+=1
   }
   true
}

fn mesh_dag_scene_eligible(dict part) bool {
   "Restrict opt-in static scene LOD to resident opaque triangle primitives; textured/lit reductions require an attribute-certified graph."
   if _backend!=BACKEND_VK || !ui_profile.env_truthy_cached("NY_UI_CLUSTER_DAG") ||
   int(part.get("skin_idx",-1))>=0 || int(part.get("morph_target_count",0))>0 || part.get("morphable",false) ||
   part.get("instanced_part",false) || part.get("flip_winding",false) || int(part.get("primitive_mode",4))!=4 ||
   (int(part.get("alpha_u32",0))&3)!=0 ||
   (int(part.get("bsdf0_u32",0))&0x00ff0000)!=0 || (int(part.get("bsdf5_u32",0))&0xffff)!=0 { return false }
   def ptr p=part.get("vptr",0)
   def int count=int(part.get("vcnt",0))
   def int icnt=int(part.get("icnt",0))
   if !p || !part.get("iptr",0) || count<=0 || count>32768 || icnt<768 || icnt>24576 || icnt%3!=0 { return false }
   if ui_profile.env_truthy_cached("NY_UI_MESH_TASK_MATERIALS") { return true }
   part.get("unlit",false) && int(part.get("tex_id",-1))<0 && int(part.get("normal_tex_id",-1))<0 &&
   int(part.get("emissive_tex_id",-1))<0 && int(part.get("occlusion",-1))<0 &&
   (int(part.get("material_u32",0x0000ff00))&0x7fff0000)==0 &&
   int(part.get("ext2_tex_word",0x80000000))==0x80000000 && _mesh_dag_uniform_vertices(p,count)
}

fn _mesh_dag_simple_slab(ptr p) bool {
   ;; Recheck live texture and optical state before using a reduced cut.
   ;; Material edits may have invalidated the original scene eligibility.
   p && load32(p,20)==0xffffffff && load32(p,12)==0xffffffff && load32(p,28)==0xffffffff &&
   (load32(p,4)&0x7fff0000)==0 && (load32(p,100)&0xffff)==0xffff &&
   load32(p,152)==0x80000000 && (load32(p,36)&0x00ff0000)==0 && (load32(p,148)&0xffff)==0
}

def int _LOD_MIN_INDICES=60000

fn _mesh_lod_chain(ptr p,int count,ptr idx,int icnt,bool wide) any {
   "Levels at 1/4, 1/16, 1/64 of the triangles (meshopt simplify_sloppy), each with its model-space error; 0 if none helps."
   if ui_profile.env_truthy_cached("NY_UI_NO_LOD") { return 0 }
   def ptr scratch=malloc(icnt*4+8)
   if !scratch { return 0 }
   defer { free(scratch) }
   def ptr out=ptr_add(scratch,8)
   mut f64 lx=1e30,ly=1e30,lz=1e30,hx=-1e30,hy=-1e30,hz=-1e30
   mut int v=0
   while v<count {
      def f64 x=load32_f32(p,v*VERTEX_STRIDE),y=load32_f32(p,v*VERTEX_STRIDE+4),z=load32_f32(p,v*VERTEX_STRIDE+8)
      lx=min(lx,x) ly=min(ly,y) lz=min(lz,z) hx=max(hx,x) hy=max(hy,y) hz=max(hz,z)
      v+=1
   }
   mut list levels=[]
   mut int target=icnt/4
   mut int last=icnt
   while target>=900 {
      def f64 err=mesh_dag.simplify_sloppy(p,count,VERTEX_STRIDE,idx,icnt,wide,target,out)
      def int n=int(load64(scratch,0))
      if !(err>0.0) || n<300 || n*4>last*3 { break }
      def buf=_tag_static_buffer(lib_vkr.create_static_index_buffer(out,n,true),"vk")
      if !is_dict(buf) || !buf.get("ibuf",0) { break }
      levels=levels.append({"buffer":buf,"count":n,"error":err})
      last=n
      target/=4
   }
   if ui_profile.env_truthy_cached("NY_LOD_TRACE") { eprint("[lod] chain "+to_str(icnt/3)+" tris -> "+to_str(levels.len)+" levels "+(levels.len>0 ? to_str(int(levels[levels.len-1]["count"])/3) : "")) }
   if levels.len==0 { return 0 }
   {"levels":levels,"center":[(lx+hx)*0.5,(ly+hy)*0.5,(lz+hz)*0.5]}
}

fn _mesh_lod_release(dict m) {
   def chain=m.get("lod_chain",0)
   if is_dict(chain) { for lv in chain["levels"] { _destroy_static_buffer_backend(lv["buffer"]) } }
   m["lod_chain"]=0
}

fn _mesh_draw_lod(dict m,int vb,int vo,any pipe,f64 width) bool {
   ;; The coarsest level whose geometric error stays under NY_UI_LOD_PIXELS
   ;; (default 1) on screen; false keeps the full mesh.
   def chain=m.get("lod_chain",0)
   if !is_dict(chain) || !vk_state._current_mvp || !vk_state._current_model { return false }
   def list c=chain["center"]
   def f64 h=float(vk_state._swapchain_extent_h)
   def f64 budget=_lod_pixel_budget()
   mut any pick=0
   for lv in chain["levels"] {
      if mesh_dag.lod_pixels(vk_state._current_mvp,vk_state._current_model,float(c[0]),float(c[1]),float(c[2]),float(lv["error"]),h)>budget { break }
      pick=lv
   }
   if !is_dict(pick) { return false }
   def buf=pick["buffer"]
   lib_vkr.draw_static_buffer_indexed_raw(vb,vo,int(buf.get("ibuf")),int(buf.get("ioffset",0)),int(pick["count"]),false,width,pipe,1,false)
   true
}

mut f64 _lod_budget=-1.0

fn _lod_pixel_budget() f64 {
   if _lod_budget<0.0 {
      def str raw=ui_profile.env_trim_cached("NY_UI_LOD_PIXELS")
      _lod_budget=raw.len>0 ? max(0.0,float(raw)) : 1.0
   }
   _lod_budget
}

fn upload_begin() {
   "Collects the static meshes made until upload_end into one upload, instead of a wait for each. Make nothing but meshes in between."
   if _backend == BACKEND_VK { lib_vkr.upload_begin() }
}

fn upload_end() {
   "Sends the collected meshes and waits once."
   if _backend == BACKEND_VK { lib_vkr.upload_end() }
}

fn mesh_create_indexed(?ptr p, int count, ?ptr idx_ptr, int idx_count, any opts=0, bool is_lines=false) any {
   "Creates an indexed mesh from raw vertex and index data. Optional cluster_dag=true builds conservative mixed LODs for static uniform unlit triangles; cluster_lod_pixels defaults to 1.0."
   if !p || count <= 0 || !idx_ptr || idx_count <= 0 { return 0 }
   def opt = _mesh_options(opts, is_lines, true)
   def use_points = opt.get(0, false)
   is_lines = opt.get(1, false)
   def storage = opt.get(2, "static")
   def use_unlit = opt.get(3, false)
   def use_nocull = opt.get(4, false)
   def use_u32 = opt.get(6, false)
   mut res = _mesh_base_result(count, idx_count, opt)
   def flags = _mesh_render_flags(use_points, is_lines, use_unlit, use_nocull, true)
   if storage == "cpu" || _backend == BACKEND_MOCK { return _mesh_cpu_indexed_result(res, p, count, idx_ptr, idx_count, flags, use_u32) }
   if _backend == BACKEND_GL {
      mut gl_opts = 0
      if use_u32 {
         gl_opts = dict(4)
         gl_opts["index_type_u32"] = true
      }
      def sbuf_gl = lib_glr.create_static_indexed_buffer(p, count, idx_ptr, idx_count, gl_opts)
      if !sbuf_gl { return _mesh_cpu_indexed_result(res, p, count, idx_ptr, idx_count, flags, use_u32) }
      return _mesh_static_result(res, p, sbuf_gl, flags, count, idx_ptr, idx_count)
   }
   mut buf_opts = 0
   if use_u32 {
      buf_opts = dict(4)
      buf_opts["index_type_u32"] = true
   }
   if is_dict(opts) && opts.get("no_cpu_copy", false) {
      if !is_dict(buf_opts) { buf_opts = dict(4) }
      buf_opts["no_cpu_copy"] = true
   }
   if mesh_tasks.general() && !use_points && !is_lines && (!is_dict(opts) || opts.get("mesh_tasks",true)) {
      if !is_dict(buf_opts) { buf_opts=dict(4) }
      buf_opts["mesh_task_storage"]=true
   }
   def sbuf = _tag_static_buffer(lib_vkr.create_static_indexed_buffer(p, count, idx_ptr, idx_count, buf_opts), "vk")
   if !sbuf { return 0 }
   mut out = _mesh_static_result(res, p, sbuf, flags, count, idx_ptr, idx_count)
   ;; Borrow only the dedicated storage-capable VBO, retaining exact native
   ;; handle bits from the raw draw slab. Skinned streams stay independent.
   mut int task_vertex=0
   if sbuf.get("mesh_task_storage",false) && !sbuf.get("shared",false) {
      def ptr raw_draw=_scene_gpu_slab_ptr(out.get("gpu_draw_slab",0))
      if raw_draw { task_vertex=load64_h(raw_draw,0) }
   }
   ;; Optional independently selectable cluster groups. Keep the original
   ;; buffer and existing task/frustum/HZB routes as the fail-open baseline.
   def want_dag=is_dict(opts) ? opts.get("cluster_dag",ui_profile.env_truthy_cached("NY_UI_CLUSTER_DAG")) : ui_profile.env_truthy_cached("NY_UI_CLUSTER_DAG")
   def bool material_dag=ui_profile.env_truthy_cached("NY_UI_MESH_TASK_MATERIALS")
   if want_dag && !use_points && !is_lines && count<=32768 &&
   int(out.get("draw_index_count",0))==idx_count &&
   (material_dag || (use_unlit && _mesh_dag_uniform_vertices(p,count))) {
      def ptr graph=mesh_dag.build(p,count,VERTEX_STRIDE,idx_ptr,idx_count,use_u32,4,material_dag)
      if graph {
         def extra=_tag_static_buffer(lib_vkr.create_static_index_buffer(mesh_dag.indices(graph),mesh_dag.index_count(graph),true),"vk")
         if is_dict(extra) && extra.get("ibuf",0) {
            out["mesh_dag_data"]=graph
            out["mesh_dag_material_safe"]=material_dag
            out["mesh_dag_buffer"]=extra
            out["mesh_dag_pixels"]=is_dict(opts) ? float(opts.get("cluster_lod_pixels",1.0)) : 1.0
            if mesh_tasks.general() && (!is_dict(opts) || opts.get("mesh_tasks",true)) {
               def ptr gpu=mesh_tasks.upload_dag(graph,p,count,task_vertex)
               if gpu {
                  out["mesh_dag_task_data"]=gpu
                  out["mesh_dag_task_generation"]=mesh_tasks.generation()
               }
            }
         } else {
            if extra { _destroy_static_buffer_backend(extra) }
            mesh_dag.release(graph)
         }
      }
   }
   ;; Big static parts (the scans) get a discrete LOD chain: reduced index
   ;; lists over the same vertex buffer, picked per draw by screen error.
   ;; Past 200k triangles a part is merged architecture spanning a hall, too
   ;; wide for one error point; it keeps its meshlet culling instead.
   if !is_lines && !use_points && storage=="static" && idx_count>=_LOD_MIN_INDICES && idx_count<=600000 && idx_count%3==0 &&
   int(out.get("draw_index_count",0))==idx_count && (!is_dict(opts) || opts.get("lod",true)) {
      def chain=_mesh_lod_chain(p,count,idx_ptr,idx_count,use_u32)
      if is_dict(chain) { out["lod_chain"]=chain }
   }
   ;; Static triangle meshes can retain lossless local bounds and vertex
   ;; remaps for the indexed fallback. GPU upload/ownership is unchanged.
   def cluster_default=ui_profile.env_truthy_cached("NY_UI_MESHLET_CULL") || mesh_tasks.general()
   if !is_lines && !use_points && idx_count>=6 &&
   int(out.get("draw_index_count",0))==idx_count &&
   (is_dict(opts) ? opts.get("clustered",cluster_default) : cluster_default) {
      def ptr packed=meshlets.build(p,count,VERTEX_STRIDE,idx_ptr,idx_count,use_u32)
      if meshlets.meshlet_count(packed)>1 {
         out["meshlet_data"]=packed
         if mesh_tasks.general() && (!is_dict(opts) || opts.get("mesh_tasks",true)) {
            def ptr gpu=mesh_tasks.upload(packed,p,count,task_vertex)
            if gpu {
               out["mesh_task_data"]=gpu
               out["mesh_task_generation"]=mesh_tasks.generation()
            }
         }
      } else { meshlets.release(packed) }
   }
   out
}

fn mesh_create_skinned(ptr vertices,int count,ptr idx,int icnt,ptr joints,ptr weights,int joint_count,any opts=0) any {
   "Create a skinned indexed triangle mesh. Takes ownership of vertices and indices on success; copies four u32 joint IDs and f32 weights per vertex. Pose updates use mesh_set_skin_pose. GPU task deformation has a lazy CPU indexed fallback."
   if !vertices || !idx || count<1 || icnt<3 || icnt%3!=0 { return 0 }
   def opt=_mesh_options(opts,false,true)
   if opt.get(0,false) || opt.get(1,false) { return 0 }
   def bool wide=opt.get(6,false)
   mut int i=0
   while i<icnt {
      def int id=wide ? int(load32(idx,i*4)) : int(load16(idx,i*2))
      if id<0 || id>=count { return 0 }
      i+=1
   }
   def ptr skin=mesh_skin.create(vertices,joints,weights,count,joint_count)
   if !skin { return 0 }
   def bool unlit=opt.get(3,false)
   def bool nocull=opt.get(4,false)
   def int flags=_mesh_render_flags(false,false,unlit,nocull,true)
   def dict res=_mesh_base_result(count,icnt,opt)
   def dict m=_mesh_cpu_indexed_result(res,vertices,count,idx,icnt,flags,wide)
   m["dynamic_vertices"]=true
   m["mesh_skin_data"]=skin
   if _backend==BACKEND_VK && (unlit || ui_profile.env_truthy_cached("NY_UI_MESH_TASK_MATERIALS")) &&
   mesh_tasks.general() && (!is_dict(opts) || opts.get("mesh_tasks",true)) {
      def ptr packed=meshlets.build(mesh_skin.bind_vertices(skin),count,VERTEX_STRIDE,idx,icnt,wide)
      if packed {
         def ptr gpu=mesh_tasks.upload_skin(packed,mesh_skin.bind_vertices(skin),count,mesh_skin.joints(skin),mesh_skin.weights(skin),joint_count)
         meshlets.release(packed)
         if gpu {
            m["mesh_skin_task_data"]=gpu
            m["mesh_skin_task_generation"]=mesh_tasks.generation()
         }
      }
   }
   m
}

fn mesh_set_skin_pose(dict m,ptr matrices,int count) bool {
   "Copy an affine f32 column-major joint palette. The previous pose is retained if validation fails."
   def ptr skin=m.get("mesh_skin_data",0)
   mesh_skin.set_pose(skin,matrices,count)
}

fn mesh_attach_gltf_skin(dict m,dict part) bool {
   "Attach an immutable task-skin resource to an existing glTF dynamic indexed mesh. Retain the ordinary CPU skin for bounds and alternate passes."
   if ui_profile.env_truthy_cached("NY_SKIN_TRACE") {
      print("[skin] attach vk="+to_str(_backend==BACKEND_VK)+" tasks="+to_str(mesh_tasks.available())+" dyn="+to_str(m.get("dynamic_vertices",false))+
         " alpha="+to_str(int(part.get("alpha_u32",0))&3)+" flip="+to_str(part.get("flip_winding",false))+" morph="+to_str(part.get("morphable",false))+
         " unlit="+to_str(part.get("unlit",false))+" tex="+to_str(part.get("tex_id",-1))+" vcnt="+to_str(part.get("skin_vcnt",part.get("vcnt",0)))+
         " mcount="+to_str(m.get("count",0))+" icnt="+to_str(m.get("index_count",0))+" jcnt="+to_str(part.get("skin_joint_count",0))+" ix="+to_str(m.get("idx_ptr",0)!=0))
   }
   ;; OpenGL has no task shader: it takes the same parts and the same joint
   ;; palette, and runs the shader's CPU twin (geometry/skin.ny) instead, so a
   ;; character poses identically on both backends.
   def bool cpu_twin=_backend==BACKEND_GL && !lib_gl_state._soft_enabled()
   if (!cpu_twin && (_backend!=BACKEND_VK || !mesh_tasks.available() || !mesh_tasks.skin_wanted())) ||
   !m.get("dynamic_vertices",false) ||
   (int(part.get("alpha_u32",0))&3)!=0 || part.get("flip_winding",false) || part.get("morphable",false) ||
   (int(part.get("bsdf0_u32",0))&0x00ff0000)!=0 || (int(part.get("bsdf5_u32",0))&0xffff)!=0 ||
   int(part.get("morph_target_count",0))>0 || int(part.get("primitive_mode",4))!=4 ||
   m.get("mesh_skin_data",0) { return false }
   if cpu_twin {
      def int tcount=int(part.get("skin_vcnt",part.get("vcnt",0)))
      if tcount!=int(m.get("count",0)) || !m.get("ptr",0) { return false }
      def ptr tskin=mesh_skin.create(part.get("skin_bind_vptr",0),part.get("skin_joints_ptr",0),part.get("skin_weights_ptr",0),
         tcount,int(part.get("skin_joint_count",0)))
      if !tskin { return false }
      m["mesh_skin_data"]=tskin
      m["mesh_skin_scene"]=true
      m["mesh_skin_cpu_twin"]=true
      m["mesh_skin_pose_ready"]=false
      return true
   }
   ;; Lit and textured skins draw through the material task shader (checked
   ;; against the CPU skin on the player: same image).
   ;; (Any material: the material task shader handles lit and textured skins.)
   def int count=int(part.get("skin_vcnt",part.get("vcnt",0)))
   def int jcnt=int(part.get("skin_joint_count",0))
   def ptr bind=part.get("skin_bind_vptr",0)
   def ptr ids=part.get("skin_joints_ptr",0)
   def ptr weights=part.get("skin_weights_ptr",0)
   def ptr ix=m.get("idx_ptr",0)
   def int icnt=int(m.get("index_count",0))
   if count!=int(m.get("count",0)) || !ix || icnt<3 || jcnt<1 || jcnt>256 { return false }
   def ptr skin=mesh_skin.create(bind,ids,weights,count,jcnt)
   if !skin { return false }
   def ptr packed=meshlets.build(mesh_skin.bind_vertices(skin),count,VERTEX_STRIDE,ix,icnt,bool(m.get("index_type_u32",false)))
   if !packed { mesh_skin.release(skin) return false }
   def ptr gpu=mesh_tasks.upload_skin(packed,mesh_skin.bind_vertices(skin),count,mesh_skin.joints(skin),mesh_skin.weights(skin),jcnt)
   meshlets.release(packed)
   if !gpu { mesh_skin.release(skin) return false }
   m["mesh_skin_data"]=skin
   m["mesh_skin_task_data"]=gpu
   m["mesh_skin_task_generation"]=mesh_tasks.generation()
   m["mesh_skin_scene"]=true
   m["mesh_skin_pose_ready"]=false
   true
}

fn mesh_update_gltf_skin(dict part,any gltf_data,any anim_mats,any cache) bool {
   def m=part.get("mesh",0)
   if !is_dict(m) { return false }
   def bool task_skin=m.get("mesh_skin_scene",false)
   def bool want_gibs=_backend==BACKEND_VK && ui_profile.env_truthy_cached("NY_UI_GIBS")
   if !task_skin && !want_gibs { return false }
   def rec=gltf.gltf_skin_palette(part,gltf_data,anim_mats,cache)
   if want_gibs {
      ;; The legacy CPU glTF deformation has its own bind sidecars. Keep
      ;; only the certified joint and current matrix for GIBS, independent
      ;; of mesh shader support and lifetime of the palette cache.
      mut int bone=int(m.get("__gibs_gltf_bone",-2))
      if bone==-2 {
         bone=gibs_pool.single_bone_raw(part.get("skin_joints_ptr",0),part.get("skin_weights_ptr",0),
            int(part.get("skin_vcnt",part.get("vcnt",0))))
         m["__gibs_gltf_bone"]=bone
      }
      m["__gibs_gltf_skin"]=true
      mut list matrix=[]
      if bone>=0 && !part.get("morphable",false) && int(part.get("morph_target_count",0))==0 &&
      is_list(rec) && rec.get(1,0) && bone<int(rec.get(2,0)) {
         def ptr joint=rec.get(1,0)+bone*64
         for k in range(16) { matrix=matrix.append(load32_f32(joint,k*4)) }
      }
      m["__gibs_gltf_matrix"]=matrix
   }
   if !task_skin { return false }
   def bool ok=is_list(rec) && mesh_set_skin_pose(m,rec.get(1,0),int(rec.get(2,0))) && mesh_skin.scene_pose_safe(m.get("mesh_skin_data",0))
   m["mesh_skin_pose_ready"]=ok
   ;; GL's CPU twin of the task shader writes the live vertex stream now; the
   ;; scene then skips the legacy glTF CPU skin for this part.
   if ok && m.get("mesh_skin_cpu_twin",false) { return mesh_skin.deform(m.get("mesh_skin_data",0),m.get("ptr",0),true) }
   ok
}

fn _mesh_gpu_draw_slab(
   any sbuf_handle,
   any sbuf_offset,
   any ibuf,
   any ibuf_offset,
   int draw_count,
   int idx_count,
   int flags,
   bool idx_u32=false
)  ptr {
   "Packs immutable GPU draw state into a raw slab."
   mut slab = malloc(__layout_size("MeshGpuDrawSlab"))
   if !slab { return 0 }
   memset(slab, 0, __layout_size("MeshGpuDrawSlab"))
   store_layout(
      slab, "MeshGpuDrawSlab",
      sbuf_handle, sbuf_offset, ibuf, ibuf_offset,
      int(draw_count), int(idx_count), int(flags), idx_u32 ? 1 : 0
   )
   slab
}

fn mesh_set_bounds(dict m, any min, any max) dict {
   "Attaches world-space AABB bounds to a mesh for culling."
   if !is_dict(m) { return m }
   m["min"] = min
   m["max"] = max
   m
}

fn _mesh_bounds_info(dict m) list {
   def bmin = m.get("min", [-1.0, -1.0, -1.0])
   def bmax = m.get("max", [ 1.0,  1.0,  1.0])
   def min_x, min_y, min_z =
   _list_num_safe(bmin, 0, -1.0), _list_num_safe(bmin, 1, -1.0), _list_num_safe(bmin, 2, -1.0)
   def max_x, max_y, max_z =
   _list_num_safe(bmax, 0,  1.0), _list_num_safe(bmax, 1,  1.0), _list_num_safe(bmax, 2,  1.0)
   [min_x,
      min_y,
      min_z,
      max_x,
      max_y,
      max_z,
      max_x - min_x,
      max_y - min_y,
      max_z - min_z,
      (min_x + max_x) * 0.5,
      (min_y + max_y) * 0.5,
      (min_z + max_z) * 0.5]
}

fn _mesh_store_fit(dict m, f64 scale, f64 cx, f64 min_y, f64 cz, f64 target_z) dict {
   m["fit_scale"] = scale
   m["fit_tx"] = 0.0 - cx * scale
   m["fit_ty"] = 0.0 - min_y * scale
   m["fit_tz"] = target_z - cz * scale
   m
}

fn mesh_fit_world(any m, f64 target_longest=16.0, f64 z_offset=0.0) any {
   "Computes a stable world fit from cached mesh bounds and stores it on the mesh."
   if !is_dict(m) { return m }
   def bi = _mesh_bounds_info(m)
   def sx, sy, sz = bi.get(6, 0.0), bi.get(7, 0.0), bi.get(8, 0.0)
   def longest = max(sx, max(sy, sz))
   def scale = (longest > 0.0001) ? (target_longest / longest) : 1.0
   _mesh_store_fit(m, scale, bi.get(9, 0.0), bi.get(1, 0.0), bi.get(11, 0.0), z_offset)
}

fn mesh_fit_perspective(any m, f64 fovy_deg, f64 aspect=16.0 / 9.0, f64 distance=25.0, f64 fill=0.9, f64 z_center=0.0) any {
   "Fits a bounded mesh into a perspective view frustum at a chosen distance."
   if !is_dict(m) { return m }
   def bi = _mesh_bounds_info(m)
   def sx, sy, sz = bi.get(6, 0.0), bi.get(7, 0.0), bi.get(8, 0.0)
   def longest = max(sx, max(sy, sz))
   mut safe_aspect = aspect
   mut safe_dist = distance
   mut safe_fill = fill
   if safe_aspect < 0.1 { safe_aspect = 0.1 }
   if safe_dist < 0.01 { safe_dist = 0.01 }
   if safe_fill < 0.05 { safe_fill = 0.05 }
   if safe_fill > 1.0 { safe_fill = 1.0 }
   def fovy = max(1.0, min(170.0, fovy_deg)) * PI / 180.0
   def view_h = max(0.001, 2.0 * tan(fovy * 0.5) * safe_dist * safe_fill)
   def view_w = max(0.001, view_h * safe_aspect)
   mut sx_fit, sy_fit = 1e9, 1e9
   if sx > 0.0001 { sx_fit = view_w / sx }
   if sy > 0.0001 { sy_fit = view_h / sy }
   mut scale = min(sx_fit, sy_fit)
   if scale <= 0.0 || scale > 1e8 { scale = (longest > 0.0001) ? (min(view_w, view_h) / longest) : 1.0 }
   _mesh_store_fit(m, scale, bi.get(9, 0.0), bi.get(1, 0.0), bi.get(11, 0.0), z_center)
}

fn mesh_fit_camera(any m, f64 fovy_deg, f64 aspect=16.0 / 9.0, f64 fill=0.9, f64 target_y_bias=0.35) any {
   "Fits a bounded mesh and stores a suggested camera pose that frames it."
   if !is_dict(m) { return m }
   mut fm = m
   def bi = _mesh_bounds_info(fm)
   def min_x, min_y, min_z = bi.get(0, -1.0), bi.get(1, -1.0), bi.get(2, -1.0)
   def max_x, max_y, max_z = bi.get(3,  1.0), bi.get(4,  1.0), bi.get(5,  1.0)
   def sx, sy, sz = bi.get(6, 2.0), bi.get(7, 2.0), bi.get(8, 2.0)
   def cx, cy_mid, cz = bi.get(9, 0.0), bi.get(10, 0.0), bi.get(11, 0.0)
   mut cy = min_y + sy * target_y_bias
   if cy < min_y { cy = min_y }
   if cy > max_y { cy = max_y }
   mut safe_aspect = aspect
   mut safe_fill = fill
   if safe_aspect < 0.1 { safe_aspect = 0.1 }
   if safe_fill < 0.05 { safe_fill = 0.05 }
   if safe_fill > 0.98 { safe_fill = 0.98 }
   def fovy, fovx = max(1.0, min(170.0, fovy_deg)) * PI / 180.0, 2.0 * atan(tan(fovy * 0.5) * safe_aspect)
   def half_v, half_h = max(0.05, fovy * 0.5 * safe_fill), max(0.05, fovx * 0.5 * safe_fill)
   def dist_y = (sy > 0.0001) ? ((sy * 0.5) / tan(half_v)) : 1.0
   def dist_x = (sx > 0.0001) ? ((sx * 0.5) / tan(half_h)) : 1.0
   def dist_z = sz * 0.75 + 2.0
   def dist = max(dist_z, max(dist_x, dist_y))
   def cam_y = cy_mid + max(sy * 0.18, 2.0)
   def cam_z = max_z + dist
   def pitch = atan2(cy - cam_y, max(0.001, cam_z - cz)) * 180.0 / PI
   fm["fit_scale"] = 1.0
   fm["fit_tx"] = 0.0 - cx
   fm["fit_ty"] = 0.0 - min_y
   fm["fit_tz"] = 0.0 - cz
   fm["fit_world_min"] = [min_x, min_y, min_z]
   fm["fit_world_max"] = [max_x, max_y, max_z]
   fm["fit_cam_x"] = 0.0
   fm["fit_cam_y"] = cam_y - min_y
   fm["fit_cam_z"] = cam_z - cz
   fm["fit_cam_yaw"] = 0.0
   fm["fit_cam_pitch"] = pitch
   fm["fit_target_x"] = 0.0
   fm["fit_target_y"] = cy - min_y
   fm["fit_target_z"] = 0.0
   fm
}

fn mesh_load(str path, any color=WHITE) any {
   "Loads an OBJ file and returns a native vertex buffer {ptr, count}."
   def obj = lib_obj.load_obj(path)
   if !obj { return 0 }
   def list = lib_obj.mesh_from_obj(obj)
   def count = list.len
   if count == 0 { return 0 }
   def buf = malloc(count * VERTEX_STRIDE)
   if !buf { return 0 }
   def packed = _pack_color_from(color)
   mut min_x, min_y, min_z = 1e9, 1e9, 1e9
   mut max_x, max_y, max_z = -1e9, -1e9, -1e9
   mut i = 0
   while i < count {
      def entry = list[i]
      def p = entry.get(0)
      def uv = entry.get(1)
      def n = entry.get(2)
      def px = _list_num_safe(p, 0, 0.0)
      def py = _list_num_safe(p, 1, 0.0)
      def pz = _list_num_safe(p, 2, 0.0)
      if px < min_x { min_x = px } if px > max_x { max_x = px }
      if py < min_y { min_y = py } if py > max_y { max_y = py }
      if pz < min_z { min_z = pz } if pz > max_z { max_z = pz }
      def off = buf + i * VERTEX_STRIDE
      store32_f32(off, px, 0)
      store32_f32(off, py, 4)
      store32_f32(off, pz, 8)
      store32_f32(off, _list_num_safe(uv, 0, 0.0), 12)
      store32_f32(off, _list_num_safe(uv, 1, 0.0), 16)
      store32(off, packed, 20)
      store32_f32(off, _list_num_safe(n, 0, 0.0), 24)
      store32_f32(off, _list_num_safe(n, 1, 0.0), 28)
      store32_f32(off, _list_num_safe(n, 2, 0.0), 32)
      store32_f32(off, 0.0, 36)
      store32_f32(off, 0.0, 40)
      store32(off, 0, 44)
      i += 1
   }
   mut sbuf = 0
   if _backend == BACKEND_VK || _backend == BACKEND_GL { sbuf = _create_static_buffer_backend(buf, count) }
   return {"ptr": buf, "count": count, "sbuf": sbuf, "min": [min_x, min_y, min_z], "max": [max_x, max_y, max_z]}
}

fn _ptr_key(any p) str { __ptr_key(p) }

fn _mark_ptr_once(any p, dict seen) dict {
   if p == 0 { return seen }
   def key = _ptr_key(p)
   if key == "" || seen.get(key, 0) { return seen }
   seen[key] = 1
   seen
}

fn _free_ptr_once(any p, dict seen) dict {
   if p == 0 { return seen }
   def key = _ptr_key(p)
   if key == "" || seen.get(key, 0) { return seen }
   seen[key] = 1
   free(p)
   seen
}

fn _free_ptr_list_once(list ptrs, dict seen) dict {
   mut out = seen
   mut i = 0
   def ptrs_n = ptrs.len
   while i < ptrs_n {
      out = _free_ptr_once(ptrs.get(i, 0), out)
      i += 1
   }
   out
}

fn mesh_destroy(any m) bool {
   "Unloads a mesh and releases its resources."
   if is_dict(m) {
      def sbuf = m.get("sbuf", 0)
      def gpu_draw_slab = m.get("gpu_draw_slab", 0)
      if gpu_draw_slab {
         free(gpu_draw_slab)
         m["gpu_draw_slab"] = 0
      }
      def packed_meshlets=m.get("meshlet_data",0)
      if packed_meshlets {
         meshlets.release(packed_meshlets)
         m["meshlet_data"]=0
      }
      def gpu_meshlets=m.get("mesh_task_data",0)
      if gpu_meshlets {
         mesh_tasks.release(gpu_meshlets,int(m.get("mesh_task_generation",0)))
         m["mesh_task_data"]=0
      }
      _mesh_lod_release(m)
      def ptr graph=m.get("mesh_dag_data",0)
      if graph {
         _destroy_static_buffer_backend(m.get("mesh_dag_buffer",0))
         mesh_dag.release(graph)
         m["mesh_dag_data"]=0
      }
      m["mesh_dag_buffer"]=0
      def ptr graph_gpu=m.get("mesh_dag_task_data",0)
      if graph_gpu {
         mesh_tasks.release(graph_gpu,int(m.get("mesh_dag_task_generation",0)))
         m["mesh_dag_task_data"]=0
      }
      def ptr skin_gpu=m.get("mesh_skin_task_data",0)
      if skin_gpu {
         mesh_tasks.release(skin_gpu,int(m.get("mesh_skin_task_generation",0)))
         m["mesh_skin_task_data"]=0
      }
      ;; Task descriptors may borrow this immutable VBO. Release them first.
      if sbuf {
         _destroy_static_buffer_backend(sbuf)
         m["sbuf"] = 0
         m["ibuf"] = 0
      }
      def ptr skin=m.get("mesh_skin_data",0)
      if skin { mesh_skin.release(skin) m["mesh_skin_data"]=0 }
      if m.get("asset_pool",0) {
         assets.release(m.get("asset_pool"))
         m["asset_pool"]=0
      }
      mut seen_ptrs = dict(2)
      seen_ptrs = _free_ptr_list_once([m.get("ptr", 0), m.get("idx_ptr", 0)], seen_ptrs)
      m["ptr"] = 0
      m["idx_ptr"] = 0
   }
   true
}

fn _clear_active_scene_cache() bool {
   _active_scene_group = 0
   _active_scene_gpu_slab = 0
   _active_scene_render_parts = 0
   _active_scene_gpu_parts = 0
   _active_scene_count = 0
   _active_scene_blend_start = 0
   _active_scene_has_blend = true
   _active_scene_model_baked = false
   _active_scene_parts_baked = false
   _active_scene_light_slab = 0
   _active_scene_light_count = 0
   _active_scene_have_lights = false
   _active_scene_gpu_ready = false
   _active_scene_force_cpu_anim = false
   _active_scene_cpu_optical_start = -1
   if _backend == BACKEND_VK {
      lib_vkr.set_scene_lights_slab(0, 0)
      _reset_material_state()
   }
   true
}

fn renderer_scene_visibility_changed() bool {
   "Invalidates draw-list and packed visibility caches after an editor visibility transaction."
   _clear_active_scene_cache()
   _vis_cache_slab=0
   _vis_flat_valid=false
   _vis_flat_slab=0
   hiz.set_active_revision(0)
   hiz.set_previous_revision(0)
   if _backend==BACKEND_VK { lib_vkr.invalidate_flat_mdi_bake() }
   true
}

mut ptr _sub_cull_save = 0
mut int _sub_cull_cap = 0
mut int _sub_cull_count = 0
mut ptr _sub_cull_slab = 0
mut bool _sub_cull_on = false
mut int _sub_cull_seen = -1
mut int _sub_cull_total = 0
mut list _sub_cull_part = []
mut list _sub_cull_world = []
mut ptr _sub_cull_planes = 0

fn renderer_subview_culling(bool on, any view_proj=0) list {
   "While on, packed scene draws keep only the parts inside the frustum of view_proj (a narrow extra pass such as a scope). Returns [visible, total] parts of the packed draws culled since it was turned on (-1 visible when none culled)."
   def list out=[_sub_cull_seen,_sub_cull_total]
   _sub_cull_on=false
   if on && is_list(view_proj) {
      if !_sub_cull_planes { _sub_cull_planes=clusters.create(1) }
      _sub_cull_on=_sub_cull_planes && (_backend==BACKEND_VK ? clusters.frustum_vk(_sub_cull_planes,view_proj) : clusters.frustum(_sub_cull_planes,view_proj))
   }
   _sub_cull_seen=-1
   _sub_cull_total=0
   if !on && _sub_cull_count>0 { _=renderer_subview_uncull() }
   out
}

fn renderer_subview_cull(ptr slab, int count, any gpu_parts) int {
   "Cull a packed scene slab against the planes of the current view while renderer_subview_culling is on, keeping the visibility words for renderer_subview_uncull. Returns the visible part count, or -1 when nothing was culled."
   if !_sub_cull_on { return -1 }
   if _sub_cull_count>0 { _=renderer_subview_uncull() }
   if _backend!=BACKEND_VK || !slab || count<=0 || !is_list(gpu_parts) || gpu_parts.len<count { return -1 }
   if count>_sub_cull_cap {
      if _sub_cull_save { free(_sub_cull_save) }
      _sub_cull_save=zalloc(count*4)
      _sub_cull_cap=_sub_cull_save ? count : 0
      if !_sub_cull_cap { return -1 }
   }
   def ptr boxes=_vis_plane_boxes(slab,gpu_parts,count)
   if !boxes { return -1 }
   ;; The boxes follow the records' models: packed static slabs only (a
   ;; slab whose part models move every frame is never culled here).
   mut int i=0
   while i<count {
      store32(_sub_cull_save,load32_h(slab+i*256,228),i*4)
      i+=1
   }
   _sub_cull_count=count
   _sub_cull_slab=slab
   _=clusters.cull_boxes(_sub_cull_planes,boxes,_vis_box_flags,count,slab,256,228)
   ;; Parts the main pass had hidden stay hidden.
   mut int seen=0
   i=0
   while i<count {
      if load32_h(_sub_cull_save,i*4)==0 { store32(slab+i*256,0,228) }
      elif load32_h(slab+i*256,228)!=0 { seen+=1 }
      i+=1
   }
   _vis_flat_valid=false
   _vis_cache_slab=0
   _sub_cull_seen=_sub_cull_seen<0 ? seen : _sub_cull_seen+seen
   _sub_cull_total+=count
   seen
}

fn _sub_cull_part_visible(dict part, any model) bool {
   ;; A part under the subview's planes with its draw model (a render
   ;; matrix); parts without usable bounds, skinned or morphing, are drawn.
   if !_mat4_valid(model) || int(part.get("skin_idx",-1))>=0 || part.get("morphable",false) || part.get("baked_vertices",false) { return true }
   def any b=part.get("local_bounds",0)
   ;; Only bounds known to be local: min/max may be a world box.
   if !is_list(b) || b.len<2 { return true }
   def any lo=b[0],hi=b[1]
   if !is_list(lo) || !is_list(hi) || lo.len<3 || hi.len<3 || !_scene_bounds_cullable(lo,hi) { return true }
   clusters.intersects_lohi(_sub_cull_planes,lo,hi,model)
}

fn _sub_cull_raw_visible(dict part, ptr f32m) bool {
   ;; A raw-model part under the subview's planes; skinned and morphing parts
   ;; (their bounds do not follow the pose) are always drawn.
   if int(part.get("skin_idx",-1))>=0 || part.get("morphable",false) || part.get("baked_vertices",false) { return true }
   def any b=part.get("local_bounds",0)
   ;; Only bounds known to be local: min/max may be a world box.
   if !is_list(b) || b.len<2 { return true }
   def any lo=b[0],hi=b[1]
   if !is_list(lo) || !is_list(hi) || lo.len<3 || hi.len<3 || !_scene_bounds_cullable(lo,hi) { return true }
   if _sub_cull_part.len!=18 { _sub_cull_part=mat4_identity() _sub_cull_world=mat4_identity() }
   mut int k=0
   while k<16 {
      _sub_cull_part[2+k]=float(load32_f32(f32m,k*4))
      k+=1
   }
   clusters.intersects_lohi(_sub_cull_planes,lo,hi,_sub_cull_part)
}

mut ptr _sub_rigid_save = 0
mut int _sub_rigid_cap = 0

fn _sub_cull_rigid(ptr slab, int count, list indices, list render_parts, any base_model) int {
   ;; Hide the rigid dynamic parts outside the subview's planes (their live
   ;; model is in the slab at 64, under base_model). Bits are kept in
   ;; _sub_rigid_save for _sub_uncull_rigid. Returns how many stay visible.
   if count>_sub_rigid_cap {
      if _sub_rigid_save { free(_sub_rigid_save) }
      _sub_rigid_save=zalloc(count*4)
      _sub_rigid_cap=_sub_rigid_save ? count : 0
      if !_sub_rigid_save { return -1 }
   }
   if _sub_cull_part.len!=18 { _sub_cull_part=mat4_identity() _sub_cull_world=mat4_identity() }
   def bool composed=_mat4_valid(base_model)
   mut int seen=0
   mut int ri=0
   while ri<count {
      def ptr base=slab+ri*256
      def int bit=load32_h(base,228)
      store32(_sub_rigid_save,bit,ri*4)
      if bit!=0 {
         mut bool vis=true
         def int pi=int(indices[ri])
         def part=pi>=0 && pi<render_parts.len ? render_parts[pi] : 0
         if is_dict(part) && int(part.get("skin_idx",-1))<0 && !part.get("morphable",false) && !part.get("baked_vertices",false) {
            def any b=part.get("local_bounds",0)
            def any lo=is_list(b) && b.len>=2 ? b[0] : 0
            def any hi=is_list(b) && b.len>=2 ? b[1] : 0
            if is_list(lo) && is_list(hi) && lo.len>=3 && hi.len>=3 && _scene_bounds_cullable(lo,hi) {
               mut int k=0
               while k<16 {
                  _sub_cull_part[2+k]=float(load32_f32(base+64,k*4))
                  k+=1
               }
               def list m=composed ? mat4_mul_into(base_model,_sub_cull_part,_sub_cull_world) : _sub_cull_part
               vis=clusters.intersects_lohi(_sub_cull_planes,lo,hi,m)
            }
         }
         if vis { seen+=1 } else { store32(base,0,228) }
      }
      ri+=1
   }
   seen
}

fn _sub_uncull_rigid(ptr slab, int count) bool {
   if !_sub_rigid_save || count>_sub_rigid_cap { return false }
   mut int ri=0
   while ri<count {
      store32(slab+ri*256,load32_h(_sub_rigid_save,ri*4),228)
      ri+=1
   }
   true
}

fn renderer_subview_uncull() bool {
   "Put back the visibility words renderer_subview_cull replaced."
   if _sub_cull_count<=0 || !_sub_cull_slab || !_sub_cull_save { _sub_cull_count=0 return false }
   mut int i=0
   while i<_sub_cull_count {
      store32(_sub_cull_slab+i*256,load32_h(_sub_cull_save,i*4),228)
      i+=1
   }
   _sub_cull_count=0
   _sub_cull_slab=0
   _vis_flat_valid=false
   _vis_cache_slab=0
   true
}

fn _mesh_gpu_handles(any m) list {
   if !is_dict(m) { return [] }
   def sbuf = m.get("sbuf", 0)
   if !is_dict(sbuf) { return [] }
   [sbuf.get("handle", 0), sbuf.get("memory", 0), sbuf.get("ibuf", 0), sbuf.get("imemory", 0)]
}

fn _mark_mesh_gpu_handles_for_destroy(any m, dict freed) dict {
   mut out = freed
   def handles = _mesh_gpu_handles(m)
   mut hi = 0
   def handles_n = handles.len
   while hi < handles_n {
      def h = handles[hi]
      if h != 0 { out[_ptr_key(h)] = 1 }
      hi += 1
   }
   out
}

fn _mesh_clear_shared_gpu_handles(any m, dict freed) any {
   mut out = m
   if !is_dict(out) { return out }
   def handles = _mesh_gpu_handles(out)
   mut hi = 0
   def handles_n = handles.len
   while hi < handles_n {
      def h = handles[hi]
      if h != 0 && freed.get(_ptr_key(h), 0) {
         out["sbuf"] = 0
         out["ibuf"] = 0
         return out
      }
      hi += 1
   }
   out
}

fn _mesh_mark_or_clear_ptr(any m, str key, dict freed) list {
   mut out_m = m
   mut out_freed = freed
   def p = out_m.get(key, 0)
   if p == 0 { return [out_m, out_freed] }
   if out_freed.get(_ptr_key(p), 0) { out_m[key] = 0 } else { out_freed = _mark_ptr_once(p, out_freed) }
   [out_m, out_freed]
}

fn _mesh_prepare_for_destroy(any m, dict freed) list {
   mut out_m = _mesh_clear_shared_gpu_handles(m, freed)
   mut out_freed = _free_ptr_list_once([out_m.get("ptr", 0), out_m.get("idx_ptr", 0)], freed)
   out_freed = _mark_mesh_gpu_handles_for_destroy(out_m, out_freed)
   def packed_mark=_mesh_mark_or_clear_ptr(out_m,"meshlet_data",out_freed)
   out_m,out_freed=packed_mark[0],packed_mark[1]
   def task_mark=_mesh_mark_or_clear_ptr(out_m,"mesh_task_data",out_freed)
   out_m,out_freed=task_mark[0],task_mark[1]
   def dag_mark=_mesh_mark_or_clear_ptr(out_m,"mesh_dag_data",out_freed)
   out_m,out_freed=dag_mark[0],dag_mark[1]
   def dag_gpu_mark=_mesh_mark_or_clear_ptr(out_m,"mesh_dag_task_data",out_freed)
   out_m,out_freed=dag_gpu_mark[0],dag_gpu_mark[1]
   def skin_mark=_mesh_mark_or_clear_ptr(out_m,"mesh_skin_data",out_freed)
   out_m,out_freed=skin_mark[0],skin_mark[1]
   def skin_gpu_mark=_mesh_mark_or_clear_ptr(out_m,"mesh_skin_task_data",out_freed)
   out_m,out_freed=skin_gpu_mark[0],skin_gpu_mark[1]
   out_m["ptr"] = 0
   out_m["idx_ptr"] = 0
   [out_m, out_freed]
}

fn _queue_part_ptr(any part, str key, dict seen) {
   def p = part.get(key, 0)
   if p == 0 { return }
   part[key] = 0
   def address = _ptr_key(p)
   if seen.get(address, 0) { return }
   seen[address] = 1
   seen["pending"] = seen["pending"].append(p)
}

fn _queue_part_ptrs(dict part, dict seen) {
   _queue_part_ptr(part, "vptr", seen)
   _queue_part_ptr(part, "iptr", seen)
   _queue_part_ptr(part, "skin_bind_vptr", seen)
   _queue_part_ptr(part, "skin_joints_ptr", seen)
   _queue_part_ptr(part, "skin_weights_ptr", seen)
   _queue_part_ptr(part, "skin_runtime_slab", seen)
   ;; Expanded instances borrow the source slab across material edits.
   if !is_dict(part.get("instance_source",0)) {
      _queue_part_ptr(part, "material_slab", seen)
   }
}

fn _destroy_group_textures_enabled(any group) bool {
   if !is_dict(group) { return false }
   if ui_profile.env_truthy_cached("NY_UI_KEEP_SCENE_TEXTURES") { return false }
   if ui_profile.env_truthy_cached("NY_UI_DESTROY_SCENE_TEXTURES") { return true }
   false
}

fn _destroy_tex_once(any tex, dict seen) dict {
   mut out = seen
   if !is_int(tex) { return out }
   def tid = int(tex)
   if tid <= 0 || tid >= MAX_TEXTURES { return out }
   def key = to_str(tid)
   if out.get(key, 0) { return out }
   out[key] = true
   texture_destroy(tid)
   out
}

fn _destroy_packed_ext2_tex_once(any word, dict seen) dict {
   if !is_int(word) { return seen }
   def w = int(word)
   def kind = band(bshr(w, 24), 0xff)
   if kind == 0 || band(w, 0x80000000) != 0 { return seen }
   def tid = band(w, 0xffff)
   if tid == 0xffff { return seen }
   _destroy_tex_once(tid, seen)
}

fn _destroy_texture_dict_keys(any rec, list keys_in, dict seen) dict {
   mut out = seen
   if !is_dict(rec) { return out }
   mut ki = 0
   def keys_n = keys_in.len
   while ki < keys_n {
      out = _destroy_tex_once(rec.get(keys_in[ki], -1), out)
      ki += 1
   }
   out = _destroy_packed_ext2_tex_once(rec.get("ext2_tex_word", 0x80000000), out)
   out
}

fn _destroy_group_textures_once(any group) bool {
   if !_destroy_group_textures_enabled(group) { return false }
   mut seen_tex = dict(32)
   def mat_keys = ["base", "normal", "metallic_roughness", "occlusion", "emissive"]
   def part_keys = ["tex_id", "normal_tex_id", "emissive_tex_id", "occlusion", "occlusion_tex_id", "metallic_roughness"]
   def recs = group.get("mat_records", [])
   if is_list(recs) {
      mut ri = 0
      def recs_n = recs.len
      while ri < recs_n {
         seen_tex = _destroy_texture_dict_keys(recs[ri], mat_keys, seen_tex)
         ri += 1
      }
   }
   def parts_live = group.get("parts", [])
   if is_list(parts_live) {
      mut pi = 0
      def parts_live_n = parts_live.len
      while pi < parts_live_n {
         seen_tex = _destroy_texture_dict_keys(parts_live[pi], part_keys, seen_tex)
         pi += 1
      }
   }
   true
}

fn _mesh_group_clear_destroyed_state(any group) bool {
   if !is_dict(group) { return false }
   group["gpu_resources"] = []
   group["hybrid_resources"] = []
   group["hybrid_gpu_count"] = 0
   group["parts"] = []
   group["gpu_parts"] = []
   group["gpu_parts_count"] = 0
   group["scene_lights_count"] = 0
   group["scene_lights_slab_cap"] = 0
   group["scene_lights_revision"] = 0
   group["scene_lights"] = []
   group["__scene_lights_pool"] = 0
   group["gpu_draw_state"] = [0, 0, 0, 0, 0, 0, 0, 0, 0]
   true
}

fn _mesh_group_free_draw_state_slabs(any group, dict freed) dict {
   mut out = freed
   if !is_dict(group) { return out }
   def gpu_state = group.get("gpu_draw_state", 0)
   if is_list(gpu_state) {
      if gpu_state.len >= 2 { out = _free_ptr_once(gpu_state.get(0, 0), out) }
      if gpu_state.len >= 9 {
         out = _free_ptr_once(gpu_state.get(6, 0), out)
      } elif gpu_state.len >= 7 {
         out = _free_ptr_once(gpu_state.get(5, 0), out)
      }
   }
   out
}

fn mesh_group_destroy(any group) bool {
   "Destroys every mesh in a grouped mesh scene, or a single mesh fallback."
   if !is_dict(group) { return false }
   if to_int(group) == to_int(_active_scene_group) { _clear_active_scene_cache() }
   mut freed_ptrs = dict(16)
   freed_ptrs = _mesh_group_free_draw_state_slabs(group, freed_ptrs)
   def gpu_parts_slab = group.get("gpu_parts_slab", 0)
   freed_ptrs = _free_ptr_once(gpu_parts_slab, freed_ptrs)
   if gpu_parts_slab { group["gpu_parts_slab"] = 0 }
   def hybrid_gpu_slab = group.get("hybrid_gpu_slab", 0)
   freed_ptrs = _free_ptr_once(hybrid_gpu_slab, freed_ptrs)
   if hybrid_gpu_slab { group["hybrid_gpu_slab"] = 0 lib_vkr.invalidate_flat_mdi_bake() }
   def hybrid_dyn_rigid_slab = group.get("hybrid_dyn_rigid_slab", 0)
   if hybrid_dyn_rigid_slab {
      lib_vkr.invalidate_flat_mdi_slab(_scene_gpu_slab_ptr(hybrid_dyn_rigid_slab))
      freed_ptrs = _free_ptr_once(hybrid_dyn_rigid_slab, freed_ptrs)
      group["hybrid_dyn_rigid_slab"] = 0
      group["hybrid_dyn_rigid_count"] = 0
   }
   def hybrid_dyn_rigid_resources = group.get("hybrid_dyn_rigid_resources", [])
   if is_list(hybrid_dyn_rigid_resources) {
      mut rhi = 0
      def rhi_n = hybrid_dyn_rigid_resources.len
      while rhi < rhi_n {
         mut rhm = hybrid_dyn_rigid_resources[rhi]
         if is_dict(rhm) {
            def rhprep = _mesh_prepare_for_destroy(rhm, freed_ptrs)
            rhm, freed_ptrs = rhprep.get(0, rhm), rhprep.get(1, freed_ptrs)
            mesh_destroy(rhm)
            hybrid_dyn_rigid_resources[rhi] = rhm
         }
         rhi += 1
      }
   }
   def scene_lights_slab = group.get("scene_lights_slab", 0)
   freed_ptrs = _free_ptr_once(scene_lights_slab, freed_ptrs)
   if scene_lights_slab { group["scene_lights_slab"] = 0 }
   group["scene_lights_slab_cap"] = 0
   group["scene_lights_revision"] = 0
   _destroy_group_textures_once(group)
   if group.get("mat_records", 0) { group["mat_records"] = [] }
   def hybrid_resources = group.get("hybrid_resources", [])
   if is_list(hybrid_resources) {
      mut hi = 0
      def hybrid_resources_n = hybrid_resources.len
      while hi < hybrid_resources_n {
         mut hm = hybrid_resources[hi]
         if is_dict(hm) {
            def hprep = _mesh_prepare_for_destroy(hm, freed_ptrs)
            hm, freed_ptrs = hprep.get(0, hm), hprep.get(1, freed_ptrs)
            mesh_destroy(hm)
            hybrid_resources[hi] = hm
         }
         hi += 1
      }
   }
   def gpu_resources = group.get("gpu_resources", [])
   if is_list(gpu_resources) {
      mut gi = 0
      def gpu_resources_n = gpu_resources.len
      while gi < gpu_resources_n {
         mut gm = gpu_resources[gi]
         if is_dict(gm) {
            def prepared = _mesh_prepare_for_destroy(gm, freed_ptrs)
            gm, freed_ptrs = prepared.get(0, gm), prepared.get(1, freed_ptrs)
            mesh_destroy(gm)
            gpu_resources[gi] = gm
         }
         gi += 1
      }
   }
   ;; A dynamic dictionary read can inspect a pointer's type header.
   ;; Clear every display and picking alias before freeing the storage.
   freed_ptrs["pending"] = []
   if is_list(group.get("physics_source",0)) {
      for source in group["physics_source"] {
         if is_dict(source) { _queue_part_ptrs(source,freed_ptrs) }
      }
      group["physics_source"]=[]
   }
   def parts = group.get("parts", 0)
   if !is_list(parts) {
      mesh_destroy(group)
      for p in freed_ptrs["pending"] { free(p) }
      _mesh_group_clear_destroyed_state(group)
      return true
   }
   def parts_n = parts.len
   mut i = 0
   while i < parts_n {
      def part = parts[i]
      if is_dict(part) {
         _queue_part_ptrs(part, freed_ptrs)
         mut m = part.get("mesh", 0)
         if is_dict(m) {
            _queue_part_ptr(m,"material_slab",freed_ptrs)
            m = _mesh_clear_shared_gpu_handles(m, freed_ptrs)
            def ptr_mark = _mesh_mark_or_clear_ptr(m, "ptr", freed_ptrs)
            m, freed_ptrs = ptr_mark.get(0, m), ptr_mark.get(1, freed_ptrs)
            def idx_mark = _mesh_mark_or_clear_ptr(m, "idx_ptr", freed_ptrs)
            m, freed_ptrs = idx_mark.get(0, m), idx_mark.get(1, freed_ptrs)
            def packed_mark = _mesh_mark_or_clear_ptr(m, "meshlet_data", freed_ptrs)
            m, freed_ptrs = packed_mark[0], packed_mark[1]
            def task_mark = _mesh_mark_or_clear_ptr(m, "mesh_task_data", freed_ptrs)
            m, freed_ptrs = task_mark[0], task_mark[1]
            def dag_mark = _mesh_mark_or_clear_ptr(m, "mesh_dag_data", freed_ptrs)
            m, freed_ptrs = dag_mark[0], dag_mark[1]
            def dag_gpu_mark = _mesh_mark_or_clear_ptr(m, "mesh_dag_task_data", freed_ptrs)
            m, freed_ptrs = dag_gpu_mark[0], dag_gpu_mark[1]
            def skin_mark = _mesh_mark_or_clear_ptr(m, "mesh_skin_data", freed_ptrs)
            m, freed_ptrs = skin_mark[0], skin_mark[1]
            def skin_gpu_mark = _mesh_mark_or_clear_ptr(m, "mesh_skin_task_data", freed_ptrs)
            m, freed_ptrs = skin_gpu_mark[0], skin_gpu_mark[1]
            m["ptr"] = 0
            m["idx_ptr"] = 0
            freed_ptrs = _mark_mesh_gpu_handles_for_destroy(m, freed_ptrs)
            mesh_destroy(m)
            part["mesh"] = m
         }
         parts[i] = part
      }
      i += 1
   }
   for p in freed_ptrs["pending"] { free(p) }
   _mesh_group_clear_destroyed_state(group)
   true
}

fn mesh_retire(any m) bool {
   "Queues a mesh for deferred destruction. Useful for streamed mesh replacement."
   if is_dict(m) { _retired_meshes = _retired_meshes.append(m) return true }
   false
}

fn mesh_collect_retired(int limit=0) int {
   "Destroys queued retired meshes. `limit<=0` drains the whole queue."
   if _retired_meshes.len <= 0 { return 0 }
   def n = (limit <= 0 || limit >= _retired_meshes.len) ? _retired_meshes.len : limit
   mut i = 0
   while i < n {
      mesh_destroy(_retired_meshes[i])
      i += 1
   }
   if n >= _retired_meshes.len { _retired_meshes = [] } else { _retired_meshes = slice(_retired_meshes, n, _retired_meshes.len, 1) }
   n
}

fn _cpu_project_vertex_at(?ptr p, int off, any mvp) any {
   def f64 x = float(load32_f32(p, off))
   def f64 y = float(load32_f32(p, off + 4))
   def f64 z = float(load32_f32(p, off + 8))
   _cpu_project_vertex(x, y, z, mvp)
}

fn _cpu_draw_projected_thick_line(any p0, any p1, f64 width, int color) bool {
   if !p0 || !p1 { return false }
   def x0, y0 = p0.get(0, 0.0), p0.get(1, 0.0)
   def x1, y1 = p1.get(0, 0.0), p1.get(1, 0.0)
   def dx, dy = x1 - x0, y1 - y0
   def len = sqrt(dx * dx + dy * dy)
   if len <= 0.000001 { return false }
   def px, py = -dy / len * (width * 0.5), dx / len * (width * 0.5)
   _cpu_draw_triangle(x0 + px, y0 + py, x0 - px, y0 - py, x1 - px, y1 - py, color)
   _cpu_draw_triangle(x0 + px, y0 + py, x1 - px, y1 - py, x1 + px, y1 + py, color)
   true
}

fn _cpu_draw_mesh_mock_lines(?ptr p, int count, f64 width, any mvp) bool {
   mut i = 0
   while i + 1 < count {
      def off0, off1 = i * VERTEX_STRIDE, (i + 1) * VERTEX_STRIDE
      def p0, p1 = _cpu_project_vertex_at(p, off0, mvp), _cpu_project_vertex_at(p, off1, mvp)
      if p0 && p1 {
         def c = _cpu_color_from_vk_packed(load32(p, off0 + 20))
         _cpu_draw_projected_thick_line(p0, p1, width, c)
      }
      i += 2
   }
   true
}

fn _cpu_draw_mesh_mock_tris(?ptr p, int count, any mvp) bool {
   mut i = 0
   while i + 2 < count {
      def off0, off1 = i * VERTEX_STRIDE, (i + 1) * VERTEX_STRIDE
      def off2 = (i + 2) * VERTEX_STRIDE
      def p0 = _cpu_project_vertex_at(p, off0, mvp)
      def p1 = _cpu_project_vertex_at(p, off1, mvp)
      def p2 = _cpu_project_vertex_at(p, off2, mvp)
      if p0 && p1 && p2 {
         def c = _cpu_color_from_vk_packed(load32(p, off0 + 20))
         _cpu_draw_triangle(
            p0.get(0, 0.0), p0.get(1, 0.0),
            p1.get(0, 0.0), p1.get(1, 0.0),
            p2.get(0, 0.0), p2.get(1, 0.0),
            c
         )
      }
      i += 3
   }
   true
}

fn _cpu_draw_mesh_mock_indexed(?ptr p, int count, ?ptr indices, int index_count, bool index_u32, bool lines, f64 width, any mvp) bool {
   def int step = lines ? 2 : 3
   def int index_size = index_u32 ? 4 : 2
   mut int i = 0
   while i + step <= index_count {
      def int a = index_u32 ? load32(indices, i * index_size) : load16(indices, i * index_size)
      def int b = index_u32 ? load32(indices, (i + 1) * index_size) : load16(indices, (i + 1) * index_size)
      mut int c = 0
      if !lines { c = index_u32 ? load32(indices, (i + 2) * index_size) : load16(indices, (i + 2) * index_size) }
      if a >= 0 && a < count && b >= 0 && b < count && (lines || (c >= 0 && c < count)) {
         def p0 = _cpu_project_vertex_at(p, a * VERTEX_STRIDE, mvp)
         def p1 = _cpu_project_vertex_at(p, b * VERTEX_STRIDE, mvp)
         if p0 && p1 {
            def int color = _cpu_color_from_vk_packed(load32(p, a * VERTEX_STRIDE + 20))
            if lines {
               _cpu_draw_projected_thick_line(p0, p1, width, color)
            } else {
               def p2 = _cpu_project_vertex_at(p, c * VERTEX_STRIDE, mvp)
               if p2 {
                  _cpu_draw_triangle(p0.get(0, 0.0), p0.get(1, 0.0),
                     p1.get(0, 0.0), p1.get(1, 0.0),
                     p2.get(0, 0.0), p2.get(1, 0.0), color)
               }
            }
         }
      }
      i += step
   }
   true
}

fn _draw_mesh_mock(dict m, bool is_lines=false, f64 width=1.0) bool {
   def ptr = m.get("ptr", 0)
   def count = m.get("count", 0)
   if !ptr || count <= 0 { return false }
   def lines = is_lines || m.get("is_lines", false)
   def index_ptr = m.get("idx_ptr", 0)
   def int index_count = int(m.get("index_count", 0))
   if _is_web() && !lines && !m.get("is_points",false) {
      def slab=m.get("material_slab",0)
      def int base_color=int(m.get("base_color_u32",0xffffffff))
      def int base_alpha=int(m.get("alpha_u32",0))
      mut int base_flags=m.get("index_type_u32",false) ? 1 : 0
      if m.get("unlit",false) { base_flags+=2 }
      if (int(m.get("vc_mode",0))&5)!=0 { base_flags+=4 }
      if !m.get("dynamic_vertices",false) && !m.get("mesh_skin_data",0) {
         m["_web_draw"] = [ptr, count, index_ptr, index_count, slab, base_flags, base_color, base_alpha]
      }
      def int color=slab ? load32(slab,0) : base_color
      def int alpha=slab ? load32(slab,24) : base_alpha
      mut int flags=base_flags
      if _web_unlit && (flags&2)==0 { flags+=2 }
      if (alpha&3)==2 { flags+=8 }
      if _web_mesh(ptr,count,index_ptr,index_count,flags,color) { return true }
   }
   _cpu_mul_active_mvp_into(_cull_mvp)
   if index_ptr && index_count > 0 {
      return _cpu_draw_mesh_mock_indexed(ptr, count, index_ptr, index_count,
         bool(m.get("index_type_u32", false)), lines, width, _cull_mvp)
   }
   if lines {
      _cpu_draw_mesh_mock_lines(ptr, count, width, _cull_mvp)
      return true
   }
   _cpu_draw_mesh_mock_tris(ptr, count, _cull_mvp)
}

fn _draw_mesh_gl_fast(dict m, bool is_lines=false, f64 width=1.0) bool {
   if !is_dict(m) || _backend != BACKEND_GL { return false }
   ;; Animated skin/morph meshes rewrite their CPU vertex stream every frame.
   ;; Do not let the GL path silently promote them to a static VBO/IBO, or GL
   ;; keeps drawing the first uploaded pose while the animation sampler advances.
   ;; The GL draw record already has offsets and integer object names.
   ;; Read the live material slab every draw, including pointer overrides.
   def gpu=m.get("gpu_draw",0)
   def slab=m.get("material_slab",0)
   if slab && is_list(gpu) && gpu.len>=8 && gpu[0] && gpu[2] && int(gpu[5])>0 &&
   !m.get("dynamic_vertices",false) && !ui_profile.env_truthy_cached("NY_MESH_PIPE_TRACE") {
      def int flags=int(gpu[6])
      def points=(flags&_MESH_GPU_POINTS)!=0 || load32(slab,140)!=0
      def lines=!points && (is_lines || (flags&_MESH_GPU_LINES)!=0 || load32(slab,120)!=0)
      def nocull=(flags&_MESH_GPU_NOCULL)!=0 || m.get("draw_nocull",m.get("no_cull",false))
      lib_glr.set_unlit(points || lines || (flags&_MESH_GPU_UNLIT)!=0 || load32(slab,128)!=0)
      lib_glr.set_mesh_raster_state(nocull && !points && !lines,load32(slab,156)!=0)
      lib_glr.set_material_from_slab_base(slab,int(m.get("tex_id",-1)),int(m.get("vc_mode",0)))
      return lib_glr.draw_static_buffer_indexed_raw(gpu[0],gpu[1],gpu[2],gpu[3],gpu[5],lines,width,0,gpu[7] ? 1 : 0,points,!lines && !points)
   }
   def dynamic_vertices = m.get("dynamic_vertices", false) ? true : false
   mut gpu_slab = dynamic_vertices ? 0 : m.get("gpu_draw_slab", 0)
   mut source = _mesh_unpack_draw_source(m, gpu_slab)
   mut sbuf_handle = _list_any_safe(source, 0, 0)
   mut sbuf_offset = _list_any_safe(source, 1, 0)
   mut ibuf = _list_any_safe(source, 2, 0)
   mut ibuf_offset = _list_any_safe(source, 3, 0)
   mut draw_count = int(_list_any_safe(source, 4, 0))
   mut idx_count = int(_list_any_safe(source, 5, 0))
   mut gpu_flags = int(_list_any_safe(source, 6, 0))
   mut idx_u32 = !!_list_any_safe(source, 7, false)
   def cpu_ptr_for_upgrade = m.get("ptr", 0)
   def cpu_idx_for_upgrade = m.get("idx_ptr", 0)
   if dynamic_vertices {
      ;; Force the live CPU vertex path for deformed animation frames.
      ;; Static GL buffers are only safe for rigid/node-transform animation.
      sbuf_handle = 0
      ibuf = 0
      gpu_slab = 0
   }
   if !dynamic_vertices && (!sbuf_handle || !ibuf) && cpu_ptr_for_upgrade && cpu_idx_for_upgrade && idx_count > 0 &&
   !m.get("gl_static_upgrade_failed", false) && ui_profile.env_toggle_cached("NY_GL_DYNAMIC_STATIC_INDEX", true){
      mut any gl_opts = 0
      if idx_u32 {
         gl_opts = dict(4)
         gl_opts["index_type_u32"] = true
      }
      def gl_sbuf = lib_glr.create_static_indexed_buffer(cpu_ptr_for_upgrade, draw_count, cpu_idx_for_upgrade, idx_count, gl_opts)
      if gl_sbuf {
         def old_slab = m.get("gpu_draw_slab", 0)
         if old_slab { free(old_slab) }
         m["sbuf"] = gl_sbuf
         m["backend"] = "gl"
         m["sbuf_handle"] = gl_sbuf.get("handle", 0)
         m["sbuf_offset"] = gl_sbuf.get("offset", 0)
         m["ibuf"] = gl_sbuf.get("ibuf", 0)
         m["ibuf_offset"] = gl_sbuf.get("ioffset", 0)
         m["index_type_u32"] = idx_u32
         m["gpu_draw"] = [gl_sbuf.get("handle", 0), gl_sbuf.get("offset", 0), gl_sbuf.get("ibuf", 0), gl_sbuf.get("ioffset", 0), draw_count, idx_count, gpu_flags, idx_u32]
         ;; GL object names are small integer handles, not native pointers.
         ;; Keep the upgraded draw source as a list so handle 1/2/etc. survive
         ;; intact instead of being interpreted through the raw ptr slab path.
         m["gpu_draw_slab"] = 0
         gpu_slab = 0
         source = _mesh_unpack_draw_source(m, gpu_slab)
         sbuf_handle = _list_any_safe(source, 0, 0)
         sbuf_offset = _list_any_safe(source, 1, 0)
         ibuf = _list_any_safe(source, 2, 0)
         ibuf_offset = _list_any_safe(source, 3, 0)
      } else {
         m["gl_static_upgrade_failed"] = true
      }
   }
   def material_slab = m.get("material_slab", 0)
   def mat_state = _mesh_unpack_material_state(m, material_slab)
   def cpu_tex_id = int(_list_any_safe(mat_state, 0, -1))
   def mesh_lines = !!_list_any_safe(mat_state, 1, false)
   def mesh_points = !!_list_any_safe(mat_state, 2, false)
   def mesh_unlit = !!_list_any_safe(mat_state, 3, false)
   def mesh_flip = !!_list_any_safe(mat_state, 4, false)
   def _lines_flag  = band(gpu_flags, _MESH_GPU_LINES) != 0
   def _points_flag = band(gpu_flags, _MESH_GPU_POINTS) != 0
   def _unlit_flag  = band(gpu_flags, _MESH_GPU_UNLIT) != 0
   def _nocull_flag = band(gpu_flags, _MESH_GPU_NOCULL) != 0
   mut mesh_nocull = false
   if !_nocull_flag {
      if m.contains("draw_nocull") { mesh_nocull = m.get("draw_nocull", false) }
      else { mesh_nocull = m.get("no_cull", false) }
   }
   def cpu_ptr_trace = m.get("ptr", 0)
   def cpu_idx_ptr_trace = m.get("idx_ptr", 0)
   def points = _points_flag || mesh_points
   def lines = !points && (is_lines || _lines_flag || mesh_lines)
   def vc_mode = int(m.get("vc_mode", 0))
   ;; Constant PBR factors still use the authored vertex normals.
   def use_unlit = _unlit_flag || mesh_unlit || points || lines
   def use_nocull = (_nocull_flag || mesh_nocull) && !lines && !points
   def use_material_color = !lines && !points
   if ui_profile.env_truthy_cached("NY_MESH_PIPE_TRACE") {
      ui_profile.print_text("[mesh:gl] draw=" + to_str(draw_count) +
         " idx=" + to_str(idx_count) +
         " sbuf=" + to_str(sbuf_handle) +
         " ibuf=" + to_str(ibuf) +
         " cpu=" + to_str(cpu_ptr_trace != 0) +
         " cpu_idx=" + to_str(cpu_idx_ptr_trace != 0) +
         " tex=" + to_str(cpu_tex_id) +
         " base=0x" + lib_str.to_hex(material_slab ? load32(material_slab, 0) : int(m.get("base_color_u32", 0xffffffff))) +
         " matword=0x" + lib_str.to_hex(material_slab ? load32(material_slab, 4) : int(m.get("material_u32", 0x0000ff00))) +
         " bsdf4=0x" + lib_str.to_hex(material_slab ? load32(material_slab, 144) : int(m.get("bsdf4_u32", 0))) +
         " ext2=0x" + lib_str.to_hex(material_slab ? load32(material_slab, 152) : int(m.get("ext2_tex_word", 0x80000000))) +
         " alpha=0x" + lib_str.to_hex(material_slab ? load32(material_slab, 24) : int(m.get("alpha_u32", 0))) +
         " vc=" + to_str(vc_mode) +
         " lines=" + to_str(lines) +
         " points=" + to_str(points) +
         " unlit=" + to_str(use_unlit) +
         " nocull=" + to_str(use_nocull) +
         " flip=" + to_str(mesh_flip) +
         " mat=" + to_str(material_slab != 0))
   }
   lib_glr.set_unlit(use_unlit)
   lib_glr.set_mesh_raster_state(use_nocull, mesh_flip)
   if cpu_tex_id > 0 { lib_glr.bind_texture(cpu_tex_id) }
   else { lib_glr.bind_default_texture() }
   if material_slab { lib_glr.set_material_from_slab_base(material_slab, cpu_tex_id, vc_mode) } else {
      lib_glr.set_material_packed(
         int(m.get("base_color_u32", 0xffffffff)),
         int(m.get("material_u32", 0x0000ff00)),
         int(m.get("emissive_u32", 0)),
         int(m.get("emissive_tex_id", -1)),
         int(m.get("emissive_uv_set", 0)),
         cpu_tex_id,
         int(m.get("alpha_u32", 0)),
         int(m.get("occlusion_tex_id", -1)),
         int(m.get("occlusion_uv_set", 0)),
         int(m.get("bsdf0_u32", 0)),
         int(m.get("bsdf1_u32", 0)),
         int(m.get("bsdf2_u32", 0)),
         int(m.get("bsdf3_u32", 0)),
         int(m.get("bsdf4_u32", 0)),
         int(m.get("bsdf5_u32", 0)),
         int(m.get("base_uv_xf0", 0)),
         int(m.get("base_uv_xf1", 0)),
         int(m.get("normal_uv_xf0", 0)),
         int(m.get("normal_uv_xf1", 0)),
         int(m.get("mr_uv_xf0", 0)),
         int(m.get("mr_uv_xf1", 0)),
         int(m.get("occlusion_uv_xf0", 0)),
         int(m.get("occlusion_uv_xf1", 0)),
         int(m.get("emissive_uv_xf0", 0)),
         int(m.get("emissive_uv_xf1", 0)),
         int(m.get("normal_tex_id", -1)),
         int(m.get("ext2_tex_word", 0x80000000)),
         vc_mode
      )
   }
   if dynamic_vertices {
      sbuf_handle = 0
      ibuf = 0
   }
   mut sbuf_id = 0
   mut ibuf_id = 0
   if !is_none(sbuf_handle) { sbuf_id = int(to_int(sbuf_handle)) }
   if !is_none(ibuf) { ibuf_id = int(to_int(ibuf)) }
   mut ok = false
   if sbuf_id != 0 && ibuf_id != 0 && idx_count > 0 {
      ok = lib_glr.draw_static_buffer_indexed_raw(sbuf_id, sbuf_offset, ibuf_id, ibuf_offset, idx_count, lines, width, 0, idx_u32 ? 1 : 0, points, use_material_color)
   } else {
      def cpu_ptr = m.get("ptr", 0)
      if idx_count > 0 {
         def cpu_idx_ptr = m.get("idx_ptr", 0)
         if cpu_ptr && cpu_idx_ptr {
            if lib_glr.draw_vertices_indexed_raw(cpu_ptr,draw_count,0,cpu_idx_ptr,idx_count,
               idx_u32 ? 1 : 0,cpu_tex_id,lines,width,0,points,use_material_color) { return true }
            def exp = render_utils.gltf_expand_indexed_vertices(cpu_ptr, draw_count, cpu_idx_ptr, idx_count, idx_u32)
            if exp {
               if points { ok = lib_glr.draw_points_raw(exp, idx_count, cpu_tex_id, use_material_color) }
               elif lines { ok = lib_glr.draw_lines_raw(exp, int(idx_count / 2), width, use_material_color) }
               else { ok = lib_glr.draw_vertices(exp, idx_count, cpu_tex_id, use_material_color) }
               free(exp)
            }
         }
      } elif sbuf_id != 0 {
         ok = lib_glr.draw_static_buffer_raw(sbuf_id, sbuf_offset, draw_count, lines, width, 0, points, use_material_color)
      } elif cpu_ptr && draw_count > 0 {
         if points { ok = lib_glr.draw_points_raw(cpu_ptr, draw_count, cpu_tex_id, use_material_color) }
         elif lines { ok = lib_glr.draw_lines_raw(cpu_ptr, int(draw_count / 2), width, use_material_color) }
         else { ok = lib_glr.draw_vertices(cpu_ptr, draw_count, cpu_tex_id, use_material_color) }
      }
   }
   lib_glr.set_mesh_raster_state(true, false)
   ok
}

fn mesh_slab(any m) ptr {
   "The raw draw record of a mesh that lives on the GPU, for `block_run`; 0 when it has none."
   if !is_dict(m) || _backend!=BACKEND_VK { return 0 }
   def ptr slab=_scene_gpu_slab_ptr(m.get("gpu_draw_slab",0))
   slab
}

fn block_grass(int sky,int near,int mid) bool {
   "The island meadow's grass on the block world's own ground. Call inside `block_view` with the world's model matrix set."
   if _backend!=BACKEND_VK { return false }
   def ?handle pipe=vk_pipeline.block_grass_pipeline()
   if !pipe { return false }
   lib_vkr.set_unlit(true)
   lib_vkr.bind_default_texture()
   _set_material_packed_defaults(0x0000ff00,-1,sky,-1,0x80000000,257)
   lib_vkr.draw_block_grass(pipe,near,mid)
}

fn block_trees_ready() bool {
   "Can the block world grow the island's painted trees here?"
   _backend==BACKEND_VK && bool(vk_pipeline.block_tree_pipeline())
}

fn block_tree_vertices(f64 tall,f64 away) int {
   "Vertices to spend on trees up to `tall` metres, `away` metres from the eye. Matches leafShare in meadow.glsl."
   mut f64 share=5.0*tall/max(away,1.0)
   if share>1.0 { share=1.0 } if share<0.16 { share=0.16 }
   def int cards=min(int(460.0*share)+2,460)
   away<150.0 ? 384+2760+720 : 384+6*cards
}

fn block_trees(ptr items,int count) bool {
   "Painted trees on the block world, a chunk an item as `draw_painted_trees` in the Vulkan backend says. Call inside `block_view` with the world's model matrix set."
   if _backend!=BACKEND_VK || !items || count<=0 { return false }
   def ?handle pipe=vk_pipeline.block_tree_pipeline()
   if !pipe { return false }
   lib_vkr.set_unlit(true)
   lib_vkr.bind_default_texture()
   _set_material_packed_defaults(0x0000ff00,-1,load32(items,8),-1,0x80000000,257)
   lib_vkr.draw_painted_trees(pipe,items,count)
}

fn block_run(ptr items,int count) bool {
   "Draws chunks of the block world in one go, inside `block_view`. Items are laid out as `draw_mesh_run` in the Vulkan backend says. False where it is not available: draw the meshes one by one."
   if _backend!=BACKEND_VK || count<=0 || !items { return false }
   lib_vkr.set_unlit(true)
   lib_vkr.bind_default_texture()
   _set_material_packed_defaults(0x0000ff00,-1,load32(items,8),-1,0x80000000,257)
   def ?handle solid=vk_pipeline.block_pipeline(0)
   def ?handle fading=vk_pipeline.block_pipeline(1)
   lib_vkr.draw_mesh_run(items,count,solid,fading)
}

fn draw_mesh(dict m, bool is_lines=false, f64 width=1.0) bool {
   "Draws a 3D mesh using the direct GPU-buffer path."
   if !is_dict(m) { return false }
   if _is_web() && _backend == BACKEND_MOCK && !is_lines {
      def wd = m.get("_web_draw", 0)
      if is_list(wd) {
         def slab = wd[4]
         def int color = slab ? load32(slab, 0) : wd[6]
         def int alpha = slab ? load32(slab, 24) : wd[7]
         mut int flags = wd[5]
         if _web_unlit && (flags & 2) == 0 { flags += 2 }
         if (alpha & 3) == 2 { flags += 8 }
         if _web_mesh(wd[0], wd[1], wd[2], wd[3], flags, color) { return true }
      }
   }
   if _backend!=BACKEND_VK && m.get("mesh_skin_data",0) && !m.get("mesh_skin_scene",false) {
      if !mesh_skin.deform(m.get("mesh_skin_data"),m.get("ptr",0)) { return false }
   }
   if _backend == BACKEND_MOCK {
      return _draw_mesh_mock(m, is_lines, width)
   }
   if _backend == BACKEND_GL {
      ;; Game casters (game.draw_shadow) feed the GL sun cascades only.
      if gl_shadow.collecting() { return is_lines || gl_shadow.collect(m,_model_matrix) }
      return _draw_mesh_gl_fast(m, is_lines, width)
   }
   if _backend != BACKEND_VK { return false }
   _draw_mesh_vk_fast(m, is_lines, width)
}

fn _mesh_pipe_override(
   bool lines,
   bool points,
   bool mesh_blend,
   bool use_unlit,
   bool use_nocull,
   bool mesh_flip
)  int {
   if !lines && !points {
      if mesh_blend {
         if use_unlit {
            if mesh_flip { return use_nocull ? lib_vkr._get_mesh_alpha_unlit_nocull_flip_pipeline() : lib_vkr._get_mesh_alpha_unlit_flip_pipeline() }
            return use_nocull ? lib_vkr._get_mesh_alpha_unlit_nocull_pipeline() : lib_vkr._get_mesh_alpha_unlit_pipeline()
         }
         if mesh_flip { return use_nocull ? lib_vkr._get_mesh_alpha_nocull_flip_pipeline() : lib_vkr._get_mesh_alpha_flip_pipeline() }
         return use_nocull ? lib_vkr._get_mesh_alpha_nocull_pipeline() : lib_vkr._get_mesh_alpha_pipeline()
      }
      if use_unlit {
         if mesh_flip { return use_nocull ? lib_vkr._get_mesh_opaque_unlit_nocull_flip_pipeline() : lib_vkr._get_flip_unlit_pipeline() }
         return use_nocull ? lib_vkr._get_mesh_opaque_unlit_nocull_pipeline() : lib_vkr._get_mesh_opaque_unlit_pipeline()
      }
      if mesh_flip { return use_nocull ? lib_vkr._get_mesh_opaque_nocull_flip_pipeline() : lib_vkr._get_flip_pipeline() }
      return use_nocull ? lib_vkr._get_mesh_opaque_nocull_pipeline() : lib_vkr._get_mesh_opaque_pipeline()
   }
   if use_nocull { return use_unlit ? lib_vkr._get_unlit_nocull_pipeline() : lib_vkr._get_nocull_pipeline() }
   0
}

fn _mesh_unpack_draw_source(dict m, any gpu_slab) list {
   mut any gpu_draw = 0
   mut _has_gpu = false
   mut gpu_draw_len = 0
   if gpu_slab { _has_gpu = true } else {
      gpu_draw = m.get("gpu_draw", 0)
      if is_list(gpu_draw) { _has_gpu = true gpu_draw_len = gpu_draw.len }
   }
   mut gpu_flags = 0
   mut idx_u32 = false
   mut sbuf_handle = 0
   mut sbuf_offset = 0
   mut ibuf = 0
   mut ibuf_offset = 0
   mut draw_count = 0
   mut idx_count = 0
   if gpu_slab {
      def ptr gslab = _scene_gpu_slab_ptr(gpu_slab)
      sbuf_handle = load64_h(gslab, 0)
      sbuf_offset = load64_h(gslab, 8)
      ibuf = load64_h(gslab, 16)
      ibuf_offset = load64_h(gslab, 24)
      draw_count = load32_h(gslab, 32)
      idx_count = load32_h(gslab, 36)
      gpu_flags = load32_h(gslab, 40)
      idx_u32 = load32_h(gslab, 44) != 0
   } elif _has_gpu {
      sbuf_handle, sbuf_offset = gpu_draw.get(0, 0), gpu_draw.get(1, 0)
      ibuf, ibuf_offset = gpu_draw.get(2, 0), gpu_draw.get(3, 0)
      draw_count = int(gpu_draw.get(4, 0))
      idx_count = int(gpu_draw.get(5, 0))
      gpu_flags = int(gpu_draw.get(6, 0))
      if gpu_draw_len > 7 { idx_u32 = gpu_draw.get(7, false) }
   } else {
      def sbuf_dict = m.get("sbuf", 0)
      mut sbuf_handle_fallback = 0
      mut sbuf_offset_fallback = 0
      if is_dict(sbuf_dict) { sbuf_handle_fallback, sbuf_offset_fallback = sbuf_dict.get("handle", 0), sbuf_dict.get("offset", 0) }
      sbuf_handle, sbuf_offset = m.get("sbuf_handle", sbuf_handle_fallback), m.get("sbuf_offset", sbuf_offset_fallback)
      ibuf, ibuf_offset = m.get("ibuf", 0), m.get("ibuf_offset", 0)
      draw_count = int(m.get("draw_count", -1))
      if draw_count < 0 { draw_count = int(m.get("count", 0)) }
      idx_count = int(m.get("draw_index_count", -1))
      if idx_count < 0 { idx_count = int(m.get("index_count", 0)) }
      gpu_flags = int(m.get("render_flags", 0))
      idx_u32 = m.get("index_type_u32", false)
   }
   [sbuf_handle, sbuf_offset, ibuf, ibuf_offset, draw_count, idx_count, gpu_flags, idx_u32, _has_gpu]
}

fn _mesh_unpack_material_state(dict m, any material_slab) list {
   mut cpu_tex_id = -1
   mut mesh_lines = false
   mut mesh_points = false
   mut mesh_unlit = false
   mut mesh_flip = false
   mut mesh_alpha_u32 = 0
   if material_slab {
      cpu_tex_id = _slab_i32(material_slab, 20)
      ;; If the slab was built before the texture id was finalized, keep the
      ;; mesh/part texture id as a base-color fallback.  This fixes GL/VK
      ;; material slabs that otherwise fall back to gray baseColorFactor while
      ;; the vertex/mesh record still has the correct glTF base texture.
      if cpu_tex_id <= 0 { cpu_tex_id = int(m.get("tex_id", -1)) }
      ;; Keep this aligned with render.utils.VkrMaterialSlab pack(4).
      ;; There are two 64-bit ptr fields after normal_tex_word:
      ;;   mesh at 104, model at 112, then is_lines at 120.
      ;; A previous GL-only fix used offsets 116/136/124/152, which read the
      ;; upper half of the model pointer as is_lines.  That made normal indexed
      ;; triangle meshes draw as GL_LINES/wireframe.
      mesh_lines = load32(material_slab, 120) != 0
      mesh_points = load32(material_slab, 140) != 0
      mesh_unlit = load32(material_slab, 128) != 0
      mesh_flip = load32(material_slab, 156) != 0
      mesh_alpha_u32 = load32(material_slab, 24)
   } else {
      cpu_tex_id = int(m.get("tex_id", -1))
      if m.contains("draw_lines") { mesh_lines = m.get("draw_lines", false) }
      else { mesh_lines = m.get("is_lines", false) }
      if m.contains("draw_points") { mesh_points = m.get("draw_points", false) }
      else { mesh_points = m.get("is_points", false) }
      if m.contains("draw_unlit") { mesh_unlit = m.get("draw_unlit", false) }
      else { mesh_unlit = m.get("unlit", false) }
      mesh_flip = m.get("flip_winding", false)
      mesh_alpha_u32 = int(m.get("alpha_u32", 0))
   }
   [cpu_tex_id, mesh_lines, mesh_points, mesh_unlit, mesh_flip, mesh_alpha_u32]
}

fn _mesh_draw_dispatch(?ptr p, int count, int tex_id, bool lines, bool points, f64 width, int pipe_override=0) bool {
   _mesh_diag("dispatch enter")
   if pipe_override {
      _mesh_diag("dispatch bind override")
      lib_vkr.bind_pipeline(pipe_override)
      _mesh_diag("dispatch bound override")
   }
   if points {
      _mesh_diag("dispatch points")
      lib_vkr.draw_points_raw(p, count, tex_id)
   } elif lines {
      _mesh_diag("dispatch lines")
      lib_vkr.draw_lines_raw(p, count / 2, width)
   } else {
      _mesh_diag("dispatch vertices")
      lib_vkr.draw_vertices_raw(p, count, tex_id, pipe_override)
      _mesh_diag("dispatch vertices done")
   }
   if pipe_override {
      _mesh_diag("dispatch reset pipeline")
      lib_vkr.bind_pipeline(0)
   }
   true
}

fn _mesh_draw_dispatch_rewind(?ptr p, int count, int tex_id, bool lines, bool points, f64 width, int pipe_override=0, bool cpu_rewind=false) bool {
   if cpu_rewind {
      def rew = render_utils.gltf_rewind_triangle_vertices(p, count)
      if rew {
         _mesh_draw_dispatch(rew, count, tex_id, lines, points, width, pipe_override)
         free(rew)
         return true
      }
   }
   _mesh_draw_dispatch(p, count, tex_id, lines, points, width, pipe_override)
}

fn _mesh_draw_primitive_markers(?ptr p, int count, bool lines, bool points, f64 width) bool {
   if !p || count <= 0 || (!lines && !points) { return false }
   mut mi = 0
   while mi < 18 {
      _scratch_marker_model[mi] = _list_num_safe(_model_matrix, mi, (mi == 0 || mi == 1) ? 4.0 : ((mi == 2 || mi == 7 || mi == 12 || mi == 17) ? 1.0 : 0.0))
      mi += 1
   }
   def m00, m01 = _list_num_safe(_scratch_marker_model, 2, 1.0), _list_num_safe(_scratch_marker_model, 3, 0.0)
   def m02 = _list_num_safe(_scratch_marker_model, 4, 0.0)
   def m10 = _list_num_safe(_scratch_marker_model, 6, 0.0)
   def m11 = _list_num_safe(_scratch_marker_model, 7, 1.0)
   def m12 = _list_num_safe(_scratch_marker_model, 8, 0.0)
   def m20 = _list_num_safe(_scratch_marker_model, 10, 0.0)
   def m21 = _list_num_safe(_scratch_marker_model, 11, 0.0)
   def m22 = _list_num_safe(_scratch_marker_model, 12, 1.0)
   def tx = _list_num_safe(_scratch_marker_model, 14, 0.0)
   def ty = _list_num_safe(_scratch_marker_model, 15, 0.0)
   def tz = _list_num_safe(_scratch_marker_model, 16, 0.0)
   set_model_matrix(_scratch_ident)
   def thick = max(0.045, float(width) * 0.070)
   if points {
      def radius = thick * 2.8
      def max_points = 512
      def point_step = max(1, int(count / max_points))
      mut i = 0
      while i < count {
         def off = i * VERTEX_STRIDE
         def x = load32_f32(p, off + _VKR_OFF_X)
         def y = load32_f32(p, off + _VKR_OFF_Y)
         def z = load32_f32(p, off + _VKR_OFF_Z)
         def x0 = x - radius
         def x1 = x + radius
         def y0 = y - radius
         def y1 = y + radius
         def z0 = z - radius
         def z1 = z + radius
         lib_vkr.draw_line_3d(
            x0 * m00 + y * m10 + z * m20 + tx, x0 * m01 + y * m11 + z * m21 + ty, x0 * m02 + y * m12 + z * m22 + tz,
            x1 * m00 + y * m10 + z * m20 + tx, x1 * m01 + y * m11 + z * m21 + ty, x1 * m02 + y * m12 + z * m22 + tz,
            thick, 1.0, 1.0, 1.0, 1.0
         )
         lib_vkr.draw_line_3d(
            x * m00 + y0 * m10 + z * m20 + tx, x * m01 + y0 * m11 + z * m21 + ty, x * m02 + y0 * m12 + z * m22 + tz,
            x * m00 + y1 * m10 + z * m20 + tx, x * m01 + y1 * m11 + z * m21 + ty, x * m02 + y1 * m12 + z * m22 + tz,
            thick, 1.0, 1.0, 1.0, 1.0
         )
         lib_vkr.draw_line_3d(
            x * m00 + y * m10 + z0 * m20 + tx, x * m01 + y * m11 + z0 * m21 + ty, x * m02 + y * m12 + z0 * m22 + tz,
            x * m00 + y * m10 + z1 * m20 + tx, x * m01 + y * m11 + z1 * m21 + ty, x * m02 + y * m12 + z1 * m22 + tz,
            thick, 1.0, 1.0, 1.0, 1.0
         )
         i += point_step
      }
      set_model_matrix(_scratch_marker_model)
      return true
   }
   def seg_count = int(count / 2)
   def max_segments = 768
   def seg_step = max(1, int(seg_count / max_segments))
   mut seg_i = 0
   while seg_i < seg_count {
      def i, a = seg_i * 2, i * VERTEX_STRIDE
      def b = (i + 1) * VERTEX_STRIDE
      def ax = load32_f32(p, a + _VKR_OFF_X)
      def ay = load32_f32(p, a + _VKR_OFF_Y)
      def az = load32_f32(p, a + _VKR_OFF_Z)
      def bx = load32_f32(p, b + _VKR_OFF_X)
      def by = load32_f32(p, b + _VKR_OFF_Y)
      def bz = load32_f32(p, b + _VKR_OFF_Z)
      lib_vkr.draw_line_3d(
         ax * m00 + ay * m10 + az * m20 + tx,
         ax * m01 + ay * m11 + az * m21 + ty,
         ax * m02 + ay * m12 + az * m22 + tz,
         bx * m00 + by * m10 + bz * m20 + tx,
         bx * m01 + by * m11 + bz * m21 + ty,
         bx * m02 + by * m12 + bz * m22 + tz,
         thick,
         1.0,
         1.0,
         1.0,
         1.0
      )
      seg_i += seg_step
   }
   set_model_matrix(_scratch_marker_model)
   true
}

fn _mesh_draw_hiz_spans(ptr packed,ptr depth,list model,int sbuf,int sbuf_off,int ibuf,int ibuf_off,
   int elem_bytes,int index_type,f64 width,any pipeline,int span_total,bool sample_free=false) {
   "Refine frustum-visible indexed meshlet runs against prior opaque depth
   and/or sample-free raster bounds. Coalesce surviving index runs."
   def recs=meshlets.records(packed)
   def n=meshlets.meshlet_count(packed)
   mut int mi=0
   for si in range(span_total) {
      def int first=meshlets.span_first(packed,si)
      def int end=first+meshlets.span_count(packed,si)
      mut int cursor=first
      mut int run_first= -1
      mut int run_count=0
      while mi<n && int(load32(recs+48*mi,4))*3<first { mi+=1 }
      while mi<n && cursor<end {
         def rec=recs+48*mi
         def int at=int(load32(rec,4))*3
         def int count=int(load32(rec,12))*3
         ;; A corrupt or partial span must be drawn in full. Meshlet source
         ;; order normally makes the following branch unreachable.
         if at!=cursor || count<3 || at+count>end {
            lib_vkr.draw_static_buffer_indexed_raw(sbuf,sbuf_off,ibuf,ibuf_off+elem_bytes*first,
               end-first,false,width,pipeline,index_type,false)
            run_count=0
            cursor=end
            break
         }
         if (sample_free && hiz.sample_free_local_box(rec,model,_line_view_proj,
               int(vk_state._swapchain_extent_w),int(vk_state._swapchain_extent_h))) ||
         (depth && hiz.occluded_local_box(depth,rec,model)) {
            if run_count>0 {
               lib_vkr.draw_static_buffer_indexed_raw(sbuf,sbuf_off,ibuf,ibuf_off+elem_bytes*run_first,
                  run_count,false,width,pipeline,index_type,false)
               run_count=0
            }
         } else {
            if run_count==0 { run_first=at }
            run_count+=count
         }
         cursor+=count
         mi+=1
      }
      if cursor<end {
         lib_vkr.draw_static_buffer_indexed_raw(sbuf,sbuf_off,ibuf,ibuf_off+elem_bytes*first,
            end-first,false,width,pipeline,index_type,false)
      } elif run_count>0 {
         lib_vkr.draw_static_buffer_indexed_raw(sbuf,sbuf_off,ibuf,ibuf_off+elem_bytes*run_first,
            run_count,false,width,pipeline,index_type,false)
      }
   }
}

fn _mesh_draw_dag(dict m,int vb,int vo,int original_count,any pipe,bool nocull,f64 width) bool {
   if !vk_state.frame_open() || vk_state._is_wireframe || bool(vk_state._use_custom_pc) ||
   !vk_state._current_frame_cb || !pipe { return false }
   if pipe!=(nocull ? vk_state._mesh_opaque_nocull_pipeline : vk_state._mesh_opaque_pipeline) { return false }
   def ptr graph=m.get("mesh_dag_data",0)
   if !graph || mesh_dag.source_count(graph)!=original_count { return false }
   def extra=m.get("mesh_dag_buffer",0)
   if !is_dict(extra) || !extra.get("ibuf",0) { return false }
   def f64 pixels=float(m.get("mesh_dag_pixels",1.0))
   def int fw=int(vk_state._swapchain_extent_w)
   def int fh=int(vk_state._swapchain_extent_h)
   def int n=mesh_dag.select_cut_f32(graph,vk_state._current_mvp,vk_state._current_model,
      float(fw),float(fh),pixels)
   ;; If the cut is entirely fine, keep the existing task/frustum/HZB path.
   if n<=0 || mesh_dag.cut_indices(graph)>=original_count { return false }
   def int ib=extra.get("ibuf")
   def int off=int(extra.get("ioffset",0))
   mut int i=0
   while i<n {
      def int id=mesh_dag.cut_node(graph,i)
      def int first=mesh_dag.node_first(graph,id)
      mut int count=mesh_dag.node_indices(graph,id)
      i+=1
      ;; Coalesce neighboring spans without mixing replacement groups.
      while i<n {
         def int next=mesh_dag.cut_node(graph,i)
         if mesh_dag.node_first(graph,next)!=first+count { break }
         count+=mesh_dag.node_indices(graph,next)
         i+=1
      }
      lib_vkr.draw_static_buffer_indexed_raw(vb,vo,ib,off+4*first,count,false,width,pipe,1,false)
   }
   true
}

fn _draw_mesh_vk_fast(dict m, bool is_lines=false, f64 width=1.0, bool restore_unlit=true) bool {
   if !is_dict(m) || _backend != BACKEND_VK { return false }
   def dm_prof = _hy_prof_on
   def dm_t0 = dm_prof ? ticks() : 0
   _refresh_mesh_diag()
   _mesh_diag("start")
   def gpu_slab=m.get("gpu_draw_slab",0)
   ;; Non-dispatchable VkBuffer values are integers; keep their low bit
   ;; intact all the way through the static indexed fallback.
   mut int sbuf_handle=0
   mut int sbuf_offset=0
   mut int ibuf=0
   mut int ibuf_offset=0
   mut draw_count,idx_count,gpu_flags=0,0,0
   mut idx_u32,_has_gpu=false,false
   if gpu_slab {
      def ptr gslab = _scene_gpu_slab_ptr(gpu_slab)
      sbuf_handle=load64_h(gslab,0)
      sbuf_offset=load64_h(gslab,8)
      ibuf=load64_h(gslab,16)
      ibuf_offset=load64_h(gslab,24)
      draw_count=load32_h(gslab,32)
      idx_count=load32_h(gslab,36)
      gpu_flags=load32_h(gslab,40)
      idx_u32=load32_h(gslab,44)!=0
      _has_gpu=true
   } else {
      def source=_mesh_unpack_draw_source(m,0)
      sbuf_handle=source[0] sbuf_offset=source[1] ibuf=source[2] ibuf_offset=source[3]
      draw_count=int(source[4]) idx_count=int(source[5]) gpu_flags=int(source[6])
      idx_u32=bool(source[7]) _has_gpu=bool(source[8])
   }
   _mesh_diag("source")
   def index_type=idx_u32 ? 1 : 0
   ;; A typed pointer: its field loads below compile to plain loads instead
   ;; of a checked runtime load each (registry and map lookups per field).
   def ptr material_slab=_scene_gpu_slab_ptr(m.get("material_slab",0))
   mut cpu_tex_id,mesh_alpha_u32= -1,0
   mut mesh_lines,mesh_points,mesh_unlit,mesh_flip=false,false,false,false
   if material_slab {
      cpu_tex_id=int(load32(material_slab,20))
      if cpu_tex_id > 2147483647 { cpu_tex_id -= 4294967296 }
      if cpu_tex_id<=0 { cpu_tex_id=int(m.get("tex_id",-1)) }
      mesh_lines=load32(material_slab,120)!=0
      mesh_points=load32(material_slab,140)!=0
      mesh_unlit=load32(material_slab,128)!=0
      mesh_flip=load32(material_slab,156)!=0
      mesh_alpha_u32=load32(material_slab,24)
   } else {
      def fields=_mesh_unpack_material_state(m,0)
      cpu_tex_id=int(fields[0]) mesh_lines=bool(fields[1]) mesh_points=bool(fields[2])
      mesh_unlit=bool(fields[3]) mesh_flip=bool(fields[4]) mesh_alpha_u32=int(fields[5])
   }
   _mesh_diag("material state")
   def mesh_bsdf0_u32 = material_slab ? load32(material_slab, 36) : int(m.get("bsdf0_u32", 0))
   def mesh_bsdf5_u32 = material_slab ? load32(material_slab, 148) : int(m.get("bsdf5_u32", 0))
   def mesh_optical = band(bshr(mesh_bsdf0_u32, 16), 255) > 0 || band(mesh_bsdf5_u32, 0xffff) > 0
   def dynamic_vertices = m.get("dynamic_vertices", false)
   def _lines_flag  = band(gpu_flags, _MESH_GPU_LINES) != 0
   def _points_flag = band(gpu_flags, _MESH_GPU_POINTS) != 0
   def _unlit_flag  = band(gpu_flags, _MESH_GPU_UNLIT) != 0
   def _nocull_flag = band(gpu_flags, _MESH_GPU_NOCULL) != 0
   mut mesh_nocull = false
   if !_nocull_flag {
      if m.contains("draw_nocull") { mesh_nocull = m.get("draw_nocull", false) }
      else { mesh_nocull = m.get("no_cull", false) }
   }
   def mesh_blend = ((mesh_alpha_u32 & 3) == 2) || mesh_optical
   def points     = _points_flag || mesh_points
   def lines      = !points && (is_lines || _lines_flag || mesh_lines)
   def use_unlit  = _unlit_flag  || mesh_unlit || points
   def use_nocull = (_nocull_flag || mesh_nocull) && !lines && !points
   _mesh_diag("flags")
   def log_mesh = _mesh_deep_log_on && _deep_should_log_mesh()
   mut any cpu_ptr = 0
   mut any cpu_idx_ptr = 0
   if dynamic_vertices || !sbuf_handle || log_mesh {
      cpu_ptr = m.get("ptr", 0)
      if idx_count > 0 { cpu_idx_ptr = m.get("idx_ptr", 0) }
   }
   ;; Lazily promote stable CPU meshes to immutable GPU buffers so they avoid
   ;; re-expanding/re-uploading vertices on every frame. Non-indexed unlit
   ;; helper geometry is very small and was paying the dynamic-stream path
   ;; every frame; keep skinned/morphable meshes on their CPU update path.
   if !sbuf_handle && !dynamic_vertices && cpu_ptr && !m.get("__vk_lazy_tried", false) {
      def lazy_indexed = idx_count > 0 && cpu_idx_ptr
      def lazy_plain = idx_count <= 0 && draw_count > 0 &&
      !m.get("mesh_skin_data", 0) && !m.get("morphable", false) &&
      !m.get("baked_vertices", false)
      if lazy_indexed || lazy_plain {
         m["__vk_lazy_tried"] = true
         if _backend == BACKEND_VK {
            if lazy_indexed {
               mut lazy_opts = 0
               if idx_u32 {
                  lazy_opts = dict(4)
                  lazy_opts["index_type_u32"] = true
               }
               def lazy_sbuf = lib_vkr.create_static_indexed_buffer(cpu_ptr, draw_count, cpu_idx_ptr, idx_count, lazy_opts)
               if is_dict(lazy_sbuf) && lazy_sbuf.get("handle", 0) {
                  sbuf_handle = lazy_sbuf.get("handle", 0)
                  sbuf_offset = lazy_sbuf.get("offset", 0)
                  ibuf = lazy_sbuf.get("ibuf", 0)
                  ibuf_offset = lazy_sbuf.get("ioffset", 0)
                  def lazy_slab = _mesh_gpu_draw_slab(sbuf_handle, sbuf_offset, ibuf, ibuf_offset, draw_count, idx_count, gpu_flags, idx_u32)
                  if lazy_slab {
                     m["gpu_draw_slab"] = lazy_slab
                     m["gpu_draw"] = [sbuf_handle, sbuf_offset, ibuf, ibuf_offset, draw_count, idx_count, gpu_flags, idx_u32]
                     m["sbuf"] = lazy_sbuf
                  }
               }
            } else {
               def lazy_sbuf = lib_vkr.create_static_buffer(cpu_ptr, draw_count)
               if is_dict(lazy_sbuf) && lazy_sbuf.get("handle", 0) {
                  ;; The mesh already owns its CPU vertices; drop the descriptor's
                  ;; redundant CPU mirror rather than duplicating it for life.
                  def lazy_cpu = lazy_sbuf.get("cpu_ptr", 0)
                  if lazy_cpu { free(lazy_cpu) lazy_sbuf["cpu_ptr"] = 0 }
                  sbuf_handle = lazy_sbuf.get("handle", 0)
                  sbuf_offset = lazy_sbuf.get("offset", 0)
                  ibuf = 0
                  ibuf_offset = 0
                  def lazy_slab = _mesh_gpu_draw_slab(sbuf_handle, sbuf_offset, 0, 0, draw_count, 0, gpu_flags, false)
                  if lazy_slab {
                     m["gpu_draw_slab"] = lazy_slab
                     m["gpu_draw"] = [sbuf_handle, sbuf_offset, 0, 0, draw_count, 0, gpu_flags, false]
                     m["sbuf"] = lazy_sbuf
                  }
               }
            }
         }
      }
   }
   def cpu_rewind = mesh_flip && cpu_ptr && !sbuf_handle && !lines && !points
   def bool block_world=use_unlit && !mesh_blend && !use_nocull && !mesh_flip && !lines && !points && (int(m.get("vc_mode",0))&256)!=0
   def pipe_override = block_world ? vk_pipeline.block_pipeline(bool(m.get("veil",false)) ? 2 : (((mesh_alpha_u32>>24)&127)<127 ? 1 : 0)) : _mesh_pipe_override(lines,
      points,
      mesh_blend,
      use_unlit,
      use_nocull,
      cpu_rewind ? false : mesh_flip)
   _mesh_diag("pipeline")
   if _mesh_pipe_trace {
      ui_profile.print_text("[mesh:pipe] draw=" + to_str(draw_count) +
         " idx=" + to_str(idx_count) +
         " tex=" + to_str(cpu_tex_id) +
         " lines=" + to_str(lines) +
         " points=" + to_str(points) +
         " unlit=" + to_str(use_unlit) +
         " nocull=" + to_str(use_nocull) +
         " flip=" + to_str(mesh_flip) +
         " alpha=" + lib_str.to_hex(mesh_alpha_u32) +
         " pipe=" + to_str(pipe_override) +
         " gpu=" + to_str(_has_gpu) +
         " cpu=" + to_str(cpu_ptr != 0) +
         " rewind=" + to_str(cpu_rewind))
   }
   if log_mesh { ui_profile.print_text("[mesh_fast] draw=" + to_str(draw_count) + " idx=" + to_str(idx_count) + " lines=" + to_str(lines) + " points=" + to_str(points) + " unlit=" + to_str(use_unlit) + " nocull=" + to_str(use_nocull) + " gpu=" + to_str(_has_gpu) + " cpu=" + to_str(cpu_ptr != 0)) }
   def dm_t1 = dm_prof ? ticks() : 0
   if dm_prof { _dm_src_ns += dm_t1 - dm_t0 _dm_calls += 1 if dynamic_vertices { _dm_dyn += 1 } }
   _mesh_diag("before unlit")
   if use_unlit { lib_vkr.set_unlit(true) }
   else { lib_vkr.set_unlit(false) }
   _mesh_diag("after unlit")
   if cpu_tex_id >= 0 { lib_vkr.bind_texture(cpu_tex_id) }
   else { lib_vkr.bind_default_texture() }
   _mesh_diag("after texture")
   if material_slab { lib_vkr.set_material_from_slab_cached(material_slab, 144, 148, 152, m.get("vc_mode", false)) } else {
      _set_material_packed_defaults(
         0x0000ff00,
         cpu_tex_id,
         int(m.get("alpha_u32", 0)),
         -1,
         0x80000000,
         m.get("vc_mode", false)
      )
   }
   _mesh_diag("after material")
   if lines && !points && !sbuf_handle && _mesh_env_primitive_line_markers {
      def marker_ptr = m.get("ptr", 0)
      if _mesh_draw_primitive_markers(marker_ptr, draw_count, lines, points, width) {
         if restore_unlit && use_unlit { lib_vkr.set_unlit(false) }
         return true
      }
   }
   def dm_t2 = dm_prof ? ticks() : 0
   if dm_prof { _dm_bind_ns += dm_t2 - dm_t1 }
   _mesh_diag("before dispatch")
   if _mesh_env_small_triangles && bool(m.get("small_triangles",true)) &&
   !lines && !points && use_nocull && !mesh_flip && !mesh_blend &&
   !dynamic_vertices && !m.get("mesh_skin_data",0) && !m.get("mesh_dag_data",0) &&
   cpu_tex_id<0 && mesh_alpha_u32==0 {
      def ptr verts=m.get("ptr",0)
      def ptr inds=m.get("idx_ptr",0)
      if verts && (idx_count==0 || inds) &&
      draw_small_triangles(verts,draw_count,inds,idx_count,idx_u32,pipe_override) {
         if restore_unlit && use_unlit { lib_vkr.set_unlit(false) }
         return true
      }
   }
   mut bool skin_drawn=false
   def ptr skin=m.get("mesh_skin_data",0)
   if skin {
      def ptr gpu=m.get("mesh_skin_task_data",0)
      def bool scene_skin=m.get("mesh_skin_scene",false)
      def bool simple_skin=use_unlit && (!material_slab || (scene_skin && _mesh_dag_simple_slab(material_slab))) && cpu_tex_id<0
      if gpu && _planes_ready && !lines && !points && !mesh_blend && !mesh_flip &&
      (simple_skin || _mesh_env_task_materials || scene_skin) && (mesh_alpha_u32&3)==0 &&
      (!scene_skin || m.get("mesh_skin_pose_ready",false)) {
         skin_drawn=draw_mesh_tasks(gpu,int(m.get("mesh_skin_task_generation",0)),use_nocull,idx_count,
            pipe_override,2,0.0,scene_skin,mesh_skin.pose(skin),mesh_skin.joint_count(skin))
      }
      ;; Record the colour pass only: a shadow cascade may miss the task path
      ;; (no slot left), and flipping this flag there made the update skip
      ;; the CPU skin on alternate frames.
      if scene_skin && !_planes_shadow && m.get("mesh_skin_gpu_drawn",false)!=skin_drawn {
         m["mesh_skin_gpu_drawn"]=skin_drawn
         if ui_profile.env_truthy_cached("NY_SKIN_TRACE") { print("[skin] gpu_drawn="+to_str(skin_drawn)+" gpu="+to_str(gpu!=0)+" planes="+to_str(_planes_ready)+" simple="+to_str(simple_skin)+" mats="+to_str(_mesh_env_task_materials)+" ready="+to_str(m.get("mesh_skin_pose_ready",false))+" blend="+to_str(mesh_blend)+" flip="+to_str(mesh_flip)) }
      }
      ;; A scene skin the task shader drew last frame skipped its CPU skin in
      ;; the update. The passes it cannot draw (the sun's cascades, depth
      ;; prepasses) deform this frame's pose here, once: drawing the old
      ;; stream left the player's shadow where the task path took over.
      if !skin_drawn && scene_skin && m.get("mesh_skin_cpu_stale",false) {
         m["mesh_skin_cpu_stale"]=false
         def int t0=ticks()
         _=mesh_skin.deform(skin,m.get("ptr",0))
         if ui_profile.env_truthy_cached("NY_SKIN_TRACE") {
            _skin_late_ns+=ticks()-t0 _skin_late_n+=1
            if _skin_late_n%120==0 { print("[skin] late deform avg_us="+to_str(float(_skin_late_ns)/1000.0/120.0)+" verts="+to_str(mesh_skin.vertex_count(skin))) _skin_late_ns=0 }
         }
      }
      ;; The live CPU vertex stream is regenerated only when needed.
      if !skin_drawn && !scene_skin && !mesh_skin.deform(skin,m.get("ptr",0)) {
         if restore_unlit && use_unlit { lib_vkr.set_unlit(false) }
         return false
      }
   }
   def bool gibs_skin=lib_vkr.gibs_capture_active() && (skin || dynamic_vertices || m.get("__gibs_gltf_skin",false))
   if gibs_skin {
      mut int bone=-1
      mut ?ptr joint=0
      if m.get("__gibs_gltf_skin",false) {
         bone=int(m.get("__gibs_gltf_bone",-1))
         joint=gibs_pool.joint_ptr(m.get("__gibs_gltf_matrix",0))
      } elif skin && !m.get("mesh_skin_scene",false) {
         bone=int(m.get("__gibs_single_bone",-2))
         if bone==-2 {
            bone=gibs_pool.single_bone(skin)
            m["__gibs_single_bone"]=bone
         }
         if bone>=0 { joint=mesh_skin.pose(skin)+bone*64 }
      }
      lib_vkr.gibs_skin_begin(skin ? int(skin) : to_int(m),bone,joint)
   }
   if skin_drawn {
      if dm_prof { _dm_disp_dyn_n+=1 }
   } elif dynamic_vertices && ibuf != 0 && idx_count > 0 && cpu_ptr {
      def dd0 = dm_prof ? ticks() : 0
      ;; A scene skin deforms once in the update, never during the draw.
      def bool stable_verts = skin && m.get("mesh_skin_scene",false)
      if gpu_slab {
         ;; Keep the native handle intact at the typed draw boundary, including odd Vulkan handles.
         def ptr indexed_slab=_scene_gpu_slab_ptr(gpu_slab)
         lib_vkr.draw_vertices_indexed_raw(cpu_ptr,draw_count,load64_h(indexed_slab,16),load64_h(indexed_slab,24),
            idx_count,index_type,cpu_tex_id,lines,width,pipe_override,points,stable_verts)
      } else {
         lib_vkr.draw_vertices_indexed_raw(cpu_ptr, draw_count, ibuf, ibuf_offset, idx_count, index_type, cpu_tex_id, lines, width, pipe_override, points, stable_verts)
      }
      if dm_prof { _dm_disp_dyn_ns += ticks() - dd0 _dm_disp_dyn_n += 1 }
   } elif sbuf_handle {
      def ds0 = dm_prof ? ticks() : 0
      if ibuf != 0 && idx_count > 0 {
         mut bool task_drawn=false
         ;; A textured/lit reduction is allowed only for a graph whose
         ;; collapsed fans were certified to preserve the entire vertex ABI.
         def bool simple_task=use_unlit && (!material_slab || (m.get("mesh_dag_scene",false) && _mesh_dag_simple_slab(material_slab))) && cpu_tex_id<0
         def bool material_task=_mesh_env_task_materials
         if _planes_ready && !lines && !points && !mesh_blend && !mesh_flip && !dynamic_vertices && (mesh_alpha_u32&3)==0 {
            if hiz.previous_draw_revision()==0 && m.get("mesh_dag_data",0) &&
            (simple_task || (material_task && m.get("mesh_dag_material_safe",false))) {
               def ptr graph_gpu=m.get("mesh_dag_task_data",0)
               if graph_gpu {
                  def f64 budget=float(m.get("mesh_dag_pixels",1.0))
                  task_drawn=draw_mesh_tasks(graph_gpu,int(m.get("mesh_dag_task_generation",0)),use_nocull,idx_count,
                     pipe_override,1,budget,bool(m.get("mesh_dag_debug",false)))
               }
               if !task_drawn { task_drawn=_mesh_draw_dag(m,sbuf_handle,sbuf_offset,idx_count,pipe_override,use_nocull,width) }
            }
            if !task_drawn && ((simple_task && !material_slab) || material_task) {
               def ptr gpu=m.get("mesh_task_data",0)
               if gpu {
                  task_drawn=draw_mesh_tasks(gpu,int(m.get("mesh_task_generation",0)),use_nocull,idx_count,pipe_override)
               }
            }
         }
         if !task_drawn && !lines && !points && !dynamic_vertices && m.get("lod_chain",0) {
            task_drawn=_mesh_draw_lod(m,sbuf_handle,sbuf_offset,pipe_override,width)
         }
         if !task_drawn {
            mut int span_total=-1
            mut ptr packed=0
            if _planes_ready && !lines && !points && !mesh_blend && !dynamic_vertices && is_list(_model_matrix) {
               packed=m.get("meshlet_data",0)
               if packed && meshlets.source_index_count(packed)==idx_count {
                  span_total=meshlets.select_spans(packed,_scene_planes,_model_matrix)
               }
            }
            if span_total<0 {
               lib_vkr.draw_static_buffer_indexed_raw(sbuf_handle, sbuf_offset, ibuf, ibuf_offset, idx_count, lines, width, pipe_override, index_type, points)
            } else {
               def int element_bytes=idx_u32 ? 4 : 2
               def int revision=hiz.draw_revision()
               def ptr depth=revision>0 && !mesh_blend && !mesh_flip && (mesh_alpha_u32&3)==0 ? meshlet_depth(revision) : 0
               def sample_free=vk_state._cfg_msaa==1 && !vk_state._is_wireframe &&
               _mat4_valid(_line_view_proj) && _mesh_env_subpixel_cull
               if span_total>0 && (depth || sample_free) {
                  _mesh_draw_hiz_spans(packed,depth,_model_matrix,sbuf_handle,sbuf_offset,ibuf,ibuf_offset,
                     element_bytes,index_type,width,pipe_override,span_total,sample_free)
               } else {
                  mut int si=0
                  while si<span_total {
                     def first=meshlets.span_first(packed,si)
                     def size=meshlets.span_count(packed,si)
                     lib_vkr.draw_static_buffer_indexed_raw(sbuf_handle,sbuf_offset,ibuf,ibuf_offset+element_bytes*first,size,false,width,pipe_override,index_type,false)
                     si+=1
                  }
               }
            }
         }
      } else {
         lib_vkr.draw_static_buffer_raw(sbuf_handle, sbuf_offset, draw_count, lines, width, pipe_override, points)
      }
      if dm_prof { _dm_disp_static_ns += ticks() - ds0 _dm_disp_static_n += 1 }
   } elif idx_count > 0 && cpu_ptr && cpu_idx_ptr {
      def de0 = dm_prof ? ticks() : 0
      if dm_prof && _dm_dbg_prints < 3 {
         _dm_dbg_prints += 1
         print("[dmdbg] keys=" + to_str(dict_keys(m)) + " dynv=" + to_str(m.get("dynamic_vertices", 0)) + " gpu=" + to_str(m.get("gpu_draw", 0)) + " slab=" + to_str(int(m.get("gpu_draw_slab", 0))) + " sbufh=" + to_str(sbuf_handle) + " ibuf=" + to_str(ibuf) + " draw=" + to_str(draw_count) + " idx=" + to_str(idx_count) + " cpu=" + to_str(bool(cpu_ptr)) + " cpuidx=" + to_str(bool(cpu_idx_ptr)))
      }
      def exp = render_utils.gltf_expand_indexed_vertices(cpu_ptr, draw_count, cpu_idx_ptr, idx_count, idx_u32)
      if dm_prof { _dm_expand_ns += ticks() - de0 _dm_expand_n += 1 }
      if exp {
         if _deep_should_log_mesh() {
            def ax, ay, az = load32_f32(exp, _VKR_OFF_X), load32_f32(exp, _VKR_OFF_Y), load32_f32(exp, _VKR_OFF_Z)
            def bx, by, bz =
            load32_f32(exp + VERTEX_STRIDE, _VKR_OFF_X),
            load32_f32(exp + VERTEX_STRIDE, _VKR_OFF_Y),
            load32_f32(exp + VERTEX_STRIDE, _VKR_OFF_Z)
            def cx, cy, cz =
            load32_f32(exp + VERTEX_STRIDE * 2, _VKR_OFF_X),
            load32_f32(exp + VERTEX_STRIDE * 2, _VKR_OFF_Y),
            load32_f32(exp + VERTEX_STRIDE * 2, _VKR_OFF_Z)
            ui_profile.print_text("[mesh_fast:exp0] A=(" + to_str(ax) + "," + to_str(ay) + "," + to_str(az) + ") B=(" + to_str(bx) + "," + to_str(by) + "," + to_str(bz) + ") C=(" + to_str(cx) + "," + to_str(cy) + "," + to_str(cz) + ")")
         }
         _mesh_draw_dispatch_rewind(exp, idx_count, cpu_tex_id, lines, points, width, pipe_override, cpu_rewind)
         free(exp)
      }
   } elif cpu_ptr {
      _mesh_draw_dispatch_rewind(cpu_ptr, draw_count, cpu_tex_id, lines, points, width, pipe_override, cpu_rewind)
   } else {
      _mesh_draw_dispatch(m.get("ptr"), draw_count, -1, lines, points, width, 0)
   }
   if gibs_skin { lib_vkr.gibs_skin_end() }
   _mesh_diag("after dispatch")
   if dm_prof { _dm_disp_ns += ticks() - dm_t2 }
   if restore_unlit && use_unlit { lib_vkr.set_unlit(false) }
   true
}

fn _model_matrix_to_render_mat(any model_m) any {
   if !is_list(model_m) { return 0 }
   def n = model_m.len
   if n == 18 {
      def m0, m1 = model_m.get(0, 0), model_m.get(1, 0)
      if (is_int(m0) || is_float(m0)) && (is_int(m1) || is_float(m1)) && int(m0) == 4 && int(m1) == 4 { return model_m }
   }
   if n == 18 && is_str(model_m.get(16, 0)) {
      _scratch_model_conv[0] = 4 _scratch_model_conv[1] = 4
      mut _i = 0 while _i < 16 { _scratch_model_conv[2 + _i] = _list_num_safe(model_m, _i, 0.0) _i += 1 }
      return _scratch_model_conv
   }
   if n == 16 {
      _scratch_model_conv[0] = 4
      _scratch_model_conv[1] = 4
      mut _i = 0
      while _i < 16 {
         _scratch_model_conv[2 + _i] = _list_num_safe(model_m, _i, 0.0)
         _i += 1
      }
      return _scratch_model_conv
   }
   0
}

fn _num_from_any(any v, f64 fallback=0.0) f64 {
   if is_int(v) || is_float(v) { return float(v) }
   if is_bool(v) { return v ? 1.0 : 0.0 }
   fallback
}

fn _dict_num(any d, str key, f64 fallback=0.0) f64 {
   if !is_dict(d) { return fallback }
   _num_from_any(d.get(key, fallback), fallback)
}

fn _dict_int(any d, str key, int fallback=0) int { int(_dict_num(d, key, float(fallback))) }

fn _dict_bool(any d, str key, bool fallback=false) bool {
   if !is_dict(d) { return fallback }
   def v = d.get(key, fallback)
   if is_bool(v) { return v }
   if is_int(v) || is_float(v) { return float(v) != 0.0 }
   fallback
}

fn _list_num_safe(any xs, int idx, f64 fallback=0.0) f64 {
   if !is_list(xs) || idx < 0 || idx >= xs.len { return fallback }
   _num_from_any(xs.get(idx, fallback), fallback)
}

fn _list_int_safe(any xs, int idx, int fallback=0) int { int(_list_num_safe(xs, idx, float(fallback))) }

fn _list_any_safe(any xs, int idx, any fallback=0) any {
   if !is_list(xs) || idx < 0 || idx >= xs.len { return fallback }
   xs[idx]
}

fn _cpu_part_is_optical(any part) bool {
   if !is_dict(part) { return false }
   def slab = part.get("material_slab", 0)
   if slab {
      def bsdf0, bsdf5 = load32(slab, 36), load32(slab, 148)
      return (((bshr(bsdf0, 16) & 255) > 0) || ((bsdf5 & 255) > 0) || ((bshr(bsdf5, 8) & 255) > 0))
   }
   def mesh = part.get("mesh", 0)
   def mesh_is_dict = is_dict(mesh)
   mut any mslab = 0
   if mesh_is_dict { mslab = mesh.get("material_slab", 0) }
   if mslab {
      def bsdf0, bsdf5 = load32(mslab, 36), load32(mslab, 148)
      return (((bshr(bsdf0, 16) & 255) > 0) || ((bsdf5 & 255) > 0) || ((bshr(bsdf5, 8) & 255) > 0))
   }
   def mesh_bsdf0 = mesh_is_dict ? int(mesh.get("bsdf0_u32", 0)) : 0
   def bsdf0 = int(part.get("bsdf0_u32", mesh_bsdf0))
   def mesh_bsdf5 = mesh_is_dict ? int(mesh.get("bsdf5_u32", 0)) : 0
   def bsdf5 = int(part.get("bsdf5_u32", mesh_bsdf5))
   ((bshr(bsdf0, 16) & 255) > 0) || ((bsdf5 & 255) > 0) || ((bshr(bsdf5, 8) & 255) > 0)
}

fn _cpu_part_after_capture(any part) bool {
   ;; Optical and alpha-blend parts draw after the scene-colour capture.
   _cpu_part_is_optical(part) || (is_dict(part) && (int(part.get("alpha_u32", 0)) & 3) == 2)
}

fn _cpu_parts_optical_mixed(any parts, int optical_start) bool {
   if !is_list(parts) { return false }
   mut i = optical_start + 1
   while i < parts.len {
      if !_cpu_part_after_capture(parts[i]) { return true }
      i += 1
   }
   false
}

fn _cpu_parts_optical_start(any parts) int {
   if !is_list(parts) { return 0 }
   def parts_n = parts.len
   mut i = 0
   while i < parts_n {
      if _cpu_part_is_optical(parts[i]) { return i }
      i += 1
   }
   parts_n
}

fn _active_scene_clamp_ranges() bool {
   if _active_scene_optical_start < 0 { _active_scene_optical_start = 0 }
   if _active_scene_optical_start > _active_scene_count { _active_scene_optical_start = _active_scene_count }
   if _active_scene_blend_start < 0 { _active_scene_blend_start = 0 }
   if _active_scene_blend_start > _active_scene_count { _active_scene_blend_start = _active_scene_count }
   true
}

fn _active_scene_refresh_cpu_anim(dict group) bool {
   _active_scene_group = group
   _active_scene_render_parts = group.get("parts", _active_scene_render_parts)
   def rigid_gpu_ready = _group_rigid_gpu_anim_draw_ready(group)
   _active_scene_gpu_slab = _scene_gpu_slab_ptr(rigid_gpu_ready ? group.get("gpu_parts_slab", 0) : 0)
   _active_scene_gpu_parts = rigid_gpu_ready ? group.get("gpu_parts", _active_scene_gpu_parts) : group.get("gpu_parts", 0)
   _active_scene_gpu_ready = rigid_gpu_ready
   _active_scene_model_baked = false
   _active_scene_parts_baked = false
   _active_scene_force_cpu_anim = !rigid_gpu_ready
   if rigid_gpu_ready {
      def next_count = int(group.get("gpu_parts_count", 0))
      if next_count != _active_scene_count { _active_scene_cpu_optical_start = -1 }
      _active_scene_count = next_count
      _active_scene_optical_start = int(group.get("gpu_optical_start", 0))
      _active_scene_blend_start = int(group.get("gpu_blend_start", next_count))
      _active_scene_has_blend = group.get("has_blend", true) ? true : false
      _active_scene_has_optical = group.get("has_optical", false) ? true : false
   } elif is_list(_active_scene_render_parts) {
      def next_count = _active_scene_render_parts.len
      if next_count != _active_scene_count { _active_scene_cpu_optical_start = -1 }
      _active_scene_count = next_count
   } else {
      _active_scene_count = 0
      _active_scene_cpu_optical_start = -1
   }
   _active_scene_clamp_ranges()
   def light_state = group.get("gpu_draw_state", 0)
   if is_list(light_state) && light_state.len >= 9 {
      _active_scene_light_slab = _scene_gpu_slab_ptr(light_state.get(6, 0))
      _active_scene_light_count = int(light_state.get(7, 0))
   } else if is_list(light_state) && light_state.len >= 7 {
      _active_scene_light_slab = _scene_gpu_slab_ptr(light_state.get(5, 0))
      _active_scene_light_count = int(light_state.get(6, 0))
   } else {
      _active_scene_light_slab = _scene_gpu_slab_ptr(group.get("scene_lights_slab", 0))
      _active_scene_light_count = int(group.get("scene_lights_count", 0))
   }
   _active_scene_have_lights = _active_scene_light_count > 0
   true
}

fn _scene_group_static_pose_gpu_ready(dict group, bool gpu_ready) bool {
   bool(group.get("static_pose_gpu_ready", false)) &&
   !bool(group.get("anim_playing", false)) &&
   !bool(group.get("anim_time_override", false)) &&
   gpu_ready
}

fn _scene_group_anim_runtime_active(dict group) bool {
   if !is_dict(group.get("gltf_data", 0)) { return false }
   def has_anim = int(group.get("anim_count", 0)) > 0 || int(group.get("skin_count", 0)) > 0 || int(group.get("morph_target_count", 0)) > 0
   if !has_anim { return false }
   if bool(group.get("anim_playing", false)) || bool(group.get("anim_time_override", false)) { return true }
   ;; Standalone renderer users may call draw_mesh_group() without the UI
   ;; engine's update() driver. Keep glTF node/morph animations live by
   ;; default unless explicitly disabled.
   _refresh_mod_env()
   _mod_gltf_autoplay
}

fn _scene_group_force_cpu_anim(dict group, bool gpu_ready) bool {
   if !_scene_group_anim_runtime_active(group) { return false }
   !_scene_group_static_pose_gpu_ready(group, gpu_ready)
}

fn _bind_scene_lights_for_draw(
   bool have_scene_lights,
   any light_slab,
   int light_count,
   any light_list
) bool {
   if _backend != BACKEND_VK { return true }
   lib_vkr.set_scene_unit_scale(_active_scene_unit_scale)
   if have_scene_lights {
      if light_slab {
         lib_vkr.set_scene_lights_slab(light_slab, light_count, _draw_lights_revision)
      } else {
         lib_vkr.set_scene_lights(light_list)
      }
   } else {
      lib_vkr.set_scene_lights_slab(0, 0)
   }
   true
}

fn _scene_set_unlit_if_changed(bool part_unlit, int last_unlit) int {
   def want_unlit = part_unlit ? 1 : 0
   if _backend != BACKEND_VK { return want_unlit }
   if want_unlit != last_unlit {
      lib_vkr.set_unlit(want_unlit == 1)
      return want_unlit
   }
   last_unlit
}

;; Bumped whenever the matrix a CPU scene group is drawn under changes, so a
;; part's cached draw matrix is reused only under the same scene matrix.
mut int _scene_draw_epoch = 1
mut list _scene_draw_epoch_model = []
mut bool _scene_draw_epoch_have = false
mut bool _scene_draw_epoch_baked = false

fn _scene_draw_epoch_note(any saved_model, bool have_saved_model, bool parts_baked) int {
   mut same = _scene_draw_epoch_have == have_saved_model && _scene_draw_epoch_baked == parts_baked &&
   _scene_draw_epoch_model.len == 18 && is_list(saved_model) && saved_model.len == 18
   mut i = 2
   while same && i < 18 {
      if float(_scene_draw_epoch_model[i]) != float(saved_model[i]) { same = false }
      i += 1
   }
   if !same {
      _scene_draw_epoch += 1
      if !is_list(_scene_draw_epoch_model) || _scene_draw_epoch_model.len != 18 {
         _scene_draw_epoch_model = mat4_identity()
      }
      if is_list(saved_model) && saved_model.len == 18 {
         mut k = 2
         while k < 18 {
            _scene_draw_epoch_model[k] = float(saved_model[k])
            k += 1
         }
      }
      _scene_draw_epoch_have = have_saved_model
      _scene_draw_epoch_baked = parts_baked
   }
   _scene_draw_epoch
}

fn _scene_part_draw_model(dict part, any saved_model, bool have_saved_model, bool parts_baked) any {
   "The matrix a CPU part is drawn with: its model in render layout, under the
   scene matrix unless baked. Kept on the part while its model list and the
   scene matrix(epoch) stay the same, so static parts skip the conversion
   and the multiply every frame. 0 means the part draws with the scene
   matrix itself."
   def model_src = part.get("model", 0)
   def cached = part.get("__draw_model", 0)
   ;; Compared by address: model lists are replaced, never edited in place,
   ;; and the part keeps the source alive so its address cannot be reused.
   def ptr src_addr = __ffi_untag_ptr(model_src)
   def ptr cached_src_addr = __ffi_untag_ptr(part.get("__draw_src", 0))
   if is_list(cached) && int(part.get("__draw_epoch", 0)) == _scene_draw_epoch && src_addr != 0 &&
   src_addr == cached_src_addr {
      return cached
   }
   def render_model = _model_matrix_to_render_mat(model_src)
   mut have_render_model = false
   if is_list(render_model) { if render_model.len == 18 { have_render_model = true } }
   if !have_render_model { return 0 }
   mut out = is_list(cached) && cached.len == 18 ? cached : mat4_identity()
   if parts_baked {
      mut k = 2
      while k < 18 {
         out[k] = float(render_model[k])
         k += 1
      }
   } elif have_saved_model {
      mat4_mul_into(saved_model, render_model, out)
   } else {
      return 0
   }
   part["__draw_model"] = out
   part["__draw_src"] = model_src
   part["__draw_epoch"] = _scene_draw_epoch
   part["__draw_ver"] = int(part.get("__draw_ver", 0)) + 1
   ;; A native f32 copy for the Vulkan push constants (see _set_model_matrix_owned).
   mut ptr f32m = __ffi_untag_ptr(part.get("__draw_model_f32", 0))
   if !f32m {
      f32m = malloc(64)
      if f32m { part["__draw_model_f32"] = f32m }
   }
   if f32m {
      mut k = 0
      while k < 16 {
         store32_f32(f32m, float(out[2 + k]), k * 4)
         k += 1
      }
   }
   out
}

fn _scene_part_planes_visible(dict part, list draw_model) bool {
   "Frustum test of a part drawn with its cached draw matrix. Its world box is
   kept with the matrix version, so a static part pays six plane tests."
   if !part.contains("local_bounds") || int(part.get("skin_idx",-1))>=0 ||
   part.get("morphable",false) || part.get("baked_vertices",false) { return true }
   def int ver = int(part.get("__draw_ver", 0))
   mut ptr box = __ffi_untag_ptr(part.get("__world_box", 0))
   if !box || int(part.get("__world_box_ver", -1)) != ver {
      if !box {
         box = malloc(48)
         if !box { return true }
         part["__world_box"] = box
      }
      if !clusters.world_box(part.get("local_bounds"), draw_model, box) { return true }
      part["__world_box_ver"] = ver
   }
   clusters.intersects_box(_scene_planes, box) &&
   (!rooms.on() || rooms.sees(load64_f64(box,0),load64_f64(box,8),load64_f64(box,16),load64_f64(box,24),load64_f64(box,32),load64_f64(box,40)))
}

mut ptr _scene_raw_base_f32 = 0
mut int _scene_raw_base_epoch = -1
mut int _scene_raw_base_state = -1

@jit
fn _scene_raw_mat_mul_f32(ptr a, ptr b, ptr out) bool {
   if !a || !b || !out { return false }
   def f64 a0 = load32_f32(a, 0)
   def f64 a1 = load32_f32(a, 4)
   def f64 a2 = load32_f32(a, 8)
   def f64 a3 = load32_f32(a, 12)
   def f64 a4 = load32_f32(a, 16)
   def f64 a5 = load32_f32(a, 20)
   def f64 a6 = load32_f32(a, 24)
   def f64 a7 = load32_f32(a, 28)
   def f64 a8 = load32_f32(a, 32)
   def f64 a9 = load32_f32(a, 36)
   def f64 a10 = load32_f32(a, 40)
   def f64 a11 = load32_f32(a, 44)
   def f64 a12 = load32_f32(a, 48)
   def f64 a13 = load32_f32(a, 52)
   def f64 a14 = load32_f32(a, 56)
   def f64 a15 = load32_f32(a, 60)
   def f64 b0 = load64_f64(b, 0)
   def f64 b1 = load64_f64(b, 8)
   def f64 b2 = load64_f64(b, 16)
   def f64 b3 = load64_f64(b, 24)
   def f64 b4 = load64_f64(b, 32)
   def f64 b5 = load64_f64(b, 40)
   def f64 b6 = load64_f64(b, 48)
   def f64 b7 = load64_f64(b, 56)
   def f64 b8 = load64_f64(b, 64)
   def f64 b9 = load64_f64(b, 72)
   def f64 b10 = load64_f64(b, 80)
   def f64 b11 = load64_f64(b, 88)
   def f64 b12 = load64_f64(b, 96)
   def f64 b13 = load64_f64(b, 104)
   def f64 b14 = load64_f64(b, 112)
   def f64 b15 = load64_f64(b, 120)
   store32_f32(out, a0 * b0 + a4 * b1 + a8 * b2 + a12 * b3, 0)
   store32_f32(out, a1 * b0 + a5 * b1 + a9 * b2 + a13 * b3, 4)
   store32_f32(out, a2 * b0 + a6 * b1 + a10 * b2 + a14 * b3, 8)
   store32_f32(out, a3 * b0 + a7 * b1 + a11 * b2 + a15 * b3, 12)
   store32_f32(out, a0 * b4 + a4 * b5 + a8 * b6 + a12 * b7, 16)
   store32_f32(out, a1 * b4 + a5 * b5 + a9 * b6 + a13 * b7, 20)
   store32_f32(out, a2 * b4 + a6 * b5 + a10 * b6 + a14 * b7, 24)
   store32_f32(out, a3 * b4 + a7 * b5 + a11 * b6 + a15 * b7, 28)
   store32_f32(out, a0 * b8 + a4 * b9 + a8 * b10 + a12 * b11, 32)
   store32_f32(out, a1 * b8 + a5 * b9 + a9 * b10 + a13 * b11, 36)
   store32_f32(out, a2 * b8 + a6 * b9 + a10 * b10 + a14 * b11, 40)
   store32_f32(out, a3 * b8 + a7 * b9 + a11 * b10 + a15 * b11, 44)
   store32_f32(out, a0 * b12 + a4 * b13 + a8 * b14 + a12 * b15, 48)
   store32_f32(out, a1 * b12 + a5 * b13 + a9 * b14 + a13 * b15, 52)
   store32_f32(out, a2 * b12 + a6 * b13 + a10 * b14 + a14 * b15, 56)
   store32_f32(out, a3 * b12 + a7 * b13 + a11 * b14 + a15 * b15, 60)
   true
}

fn _scene_raw_base_model_f32(any saved_model, bool have_saved_model, bool parts_baked) ptr {
   if !have_saved_model || parts_baked { return 0 }
   def int state = (have_saved_model ? 1 : 0) | (parts_baked ? 2 : 0)
   if _scene_raw_base_f32 && _scene_raw_base_epoch == _scene_draw_epoch && _scene_raw_base_state == state { return _scene_raw_base_f32 }
   if !_scene_raw_base_f32 { _scene_raw_base_f32 = malloc(64) }
   if !_scene_raw_base_f32 { return 0 }
   def model = _scene_draw_epoch_model
   if is_list(model) && model.len >= 18 {
      mut k = 0
      while k < 16 {
         store32_f32(_scene_raw_base_f32, float(model.get(2 + k, 0.0)), k * 4)
         k += 1
      }
   } else {
      mut k = 0
      while k < 16 {
         def v = (k == 0 || k == 5 || k == 10 || k == 15) ? 1.0 : 0.0
         store32_f32(_scene_raw_base_f32, v, k * 4)
         k += 1
      }
   }
   _scene_raw_base_epoch = _scene_draw_epoch
   _scene_raw_base_state = state
   _scene_raw_base_f32
}

@jit
fn _scene_raw_part_model_f32(dict part, ptr raw_model, any saved_model, bool have_saved_model, bool parts_baked) ptr {
   mut ptr f32m = __ffi_untag_ptr(part.get("__draw_model_f32", 0))
   if !f32m {
      f32m = malloc(64)
      if f32m { part["__draw_model_f32"] = f32m }
   }
   if !f32m || !raw_model { return 0 }
   def ptr base = _scene_raw_base_model_f32(saved_model, have_saved_model, parts_baked)
   if base && !parts_baked {
      _scene_raw_mat_mul_f32(base, raw_model, f32m)
   } else {
      mut k = 0
      while k < 16 {
         store32_f32(f32m, load64_f64(raw_model, k * 8), k * 4)
         k += 1
      }
   }
   f32m
}

fn _scene_draw_cpu_part(
   dict part,
   any saved_model,
   bool have_saved_model,
   bool parts_baked,
   int last_unlit,
   int cluster_part= -1
) int {
   def cprof = _hy_prof_on
   def cp_t0 = cprof ? ticks() : 0
   if !is_dict(part) || !part.get("visible", true) { return last_unlit }
   def mesh = part.get("mesh", 0)
   def ptr raw_model = __ffi_untag_ptr(part.get("__raw_model", 0))
   def offset=part.get("editor_transform",0)
   if raw_model && _backend == BACKEND_VK && !is_list(offset) {
      def ptr f32m = _scene_raw_part_model_f32(part, raw_model, saved_model, have_saved_model, parts_baked)
      if !f32m { return last_unlit }
      if _sub_cull_on && !_sub_cull_raw_visible(part, f32m) { return last_unlit }
      lib_vkr.set_model_matrix_f32(f32m)
      if cluster_part>=0 && !part.get("is_lines",false) && is_dict(mesh) && _meshlet_preview(mesh,cluster_part) { return 1 }
      last_unlit = _scene_set_unlit_if_changed(part.get("unlit", false), last_unlit)
      ;; The scene draw paths reset unlit after the whole group; avoiding
      ;; draw_mesh's per-part reset keeps the tracked state coherent and
      ;; prevents a flush/state change between adjacent parts.
      if _backend == BACKEND_VK { _draw_mesh_vk_fast(mesh, part.get("is_lines", false), float(part.get("width", 1.0)), false) }
      else { draw_mesh(mesh, part.get("is_lines", false), float(part.get("width", 1.0))) }
      if cprof { _hy_cpu_mesh_ns += ticks() - cp_t0 }
      return last_unlit
   }
   mut part_model=0
   if is_list(offset) {
      mut local=mat4_identity()
      if raw_model {
         for i in range(16) { local[i+2]=load64_f64(raw_model,i*8) }
      } else {
         def m=_model_matrix_to_render_mat(part.get("model",0))
         if is_list(m) { local=m }
      }
      part_model=mat4_mul(offset,local)
      if have_saved_model && !parts_baked { part_model=mat4_mul(saved_model,part_model) }
   } else { part_model=_scene_part_draw_model(part,saved_model,have_saved_model,parts_baked) }
   def draw_model = is_list(part_model) ? part_model : saved_model
   if _sub_cull_on && !_sub_cull_part_visible(part, draw_model) { return last_unlit }
   if _planes_ready && is_list(part_model) {
      if !_scene_part_planes_visible(part, part_model) {
         if cprof { _hy_cpu_vis_ns += ticks() - cp_t0 }
         return last_unlit
      }
   } elif !_scene_part_frustum_visible(part, draw_model) {
      if cprof { _hy_cpu_vis_ns += ticks() - cp_t0 }
      return last_unlit
   }
   def cp_t1 = cprof ? ticks() : 0
   if cprof { _hy_cpu_vis_ns += cp_t1 - cp_t0 }
   def part_lines=part.get("is_lines",false)
   def part_unlit=part.get("unlit",false)
   def part_width=float(part.get("width",1.0))
   if _is_web() && _backend == BACKEND_MOCK && !part_lines && cluster_part < 0 && is_list(part_model) && !is_list(offset) && is_dict(mesh) {
      def ptr raw = __ffi_untag_ptr(part.get("__draw_model_f32", 0))
      def wd = mesh.get("_web_draw", 0)
      if raw && is_list(wd) {
         _model_matrix = part_model
         last_unlit = _scene_set_unlit_if_changed(part_unlit, last_unlit)
         def slab = wd[4]
         def int color = slab ? load32(slab, 0) : wd[6]
         def int alpha = slab ? load32(slab, 24) : wd[7]
         mut int flags = wd[5]
         if _web_unlit && (flags & 2) == 0 { flags += 2 }
         if (alpha & 3) == 2 { flags += 8 }
         if _web_draw_mesh_f32(raw, wd[0], wd[1], wd[2], wd[3], flags, color) { return last_unlit }
      }
   }
   ;; The part owns its cached draw matrix and rewrites it only when it is
   ;; drawn again, so it can be current without a copy.
   if is_list(part_model) && !is_list(offset) {
      _set_model_matrix_owned(part_model, part.get("__draw_model_f32", 0))
   } else {
      set_model_matrix(draw_model)
   }
   if cluster_part>=0 && !part_lines && is_dict(mesh) && _meshlet_preview(mesh,cluster_part) { return 1 }
   last_unlit = _scene_set_unlit_if_changed(part_unlit, last_unlit)
   def cp_t2 = cprof ? ticks() : 0
   if cprof { _hy_cpu_model_ns += cp_t2 - cp_t1 }
   if _backend == BACKEND_VK { _draw_mesh_vk_fast(mesh, part_lines, part_width, false) }
   else { draw_mesh(mesh, part_lines, part_width) }
   if cprof { _hy_cpu_mesh_ns += ticks() - cp_t2 }
   last_unlit
}

fn _scene_gpu_slab_ptr(any value) ptr {
   mut ptr slab = __ffi_untag_ptr(value)
   if (int(slab) & 1) != 0 { slab = __ffi_untag_ptr(slab) }
   slab
}

fn _scene_cache_group(dict group) bool {
   _active_scene_group = group
   _active_scene_unit_scale = float(group.get("fit_scale", 1.0)) * float(group.get("edit_scale", 1.0))
   _active_scene_gpu_slab = 0
   _active_scene_render_parts = group.get("parts", 0)
   _active_scene_gpu_parts = group.get("gpu_parts", 0)
   _active_scene_count = 0
   _active_scene_optical_start = 0
   _active_scene_blend_start = 0
   _active_scene_has_optical = false
   _active_scene_has_blend = true
   _active_scene_model_baked = false
   _active_scene_parts_baked = group.get("parts_model_baked", false) ? true : false
   _active_scene_light_slab = 0
   _active_scene_light_count = 0
   _active_scene_have_lights = false
   _active_scene_gpu_ready = false
   _active_scene_cpu_optical_start = -1
   def gpu_state = group.get("gpu_draw_state", 0)
   mut have_gpu_state = false
   if is_list(gpu_state) { if gpu_state.len >= 7 { have_gpu_state = true } }
   if have_gpu_state {
      _active_scene_gpu_slab = _scene_gpu_slab_ptr(gpu_state.get(0, 0))
      _active_scene_count = int(gpu_state.get(1, 0))
      if gpu_state.len >= 9 {
         _active_scene_optical_start = int(gpu_state.get(2, 0))
         _active_scene_blend_start = int(gpu_state.get(3, 0))
         _active_scene_has_blend = int(gpu_state.get(4, 1)) != 0
         _active_scene_model_baked = int(gpu_state.get(5, 0)) != 0
         _active_scene_light_slab = _scene_gpu_slab_ptr(gpu_state.get(6, 0))
         _active_scene_light_count = int(gpu_state.get(7, 0))
         _active_scene_has_optical = int(gpu_state.get(8, 0)) != 0
         if !_active_scene_has_optical && !_active_scene_gpu_slab && (group.get("has_optical", false)? true : false) { _active_scene_has_optical = true }
      } else {
         _active_scene_optical_start = int(group.get("gpu_optical_start", 0))
         _active_scene_blend_start = int(gpu_state.get(2, 0))
         _active_scene_has_blend = int(gpu_state.get(3, 1)) != 0
         _active_scene_model_baked = int(gpu_state.get(4, 0)) != 0
         _active_scene_light_slab = _scene_gpu_slab_ptr(gpu_state.get(5, 0))
         _active_scene_light_count = int(gpu_state.get(6, 0))
         _active_scene_has_optical = group.get("has_optical", false) ? true : false
      }
   } else {
      def group_scene_lights_init = group.get("scene_lights", 0)
      def gpu_parts = group.get("gpu_parts", 0)
      _active_scene_light_slab = _scene_gpu_slab_ptr(group.get("scene_lights_slab", 0))
      if _active_scene_light_slab { _active_scene_light_count = int(group.get("scene_lights_count", 0)) } elif is_list(group_scene_lights_init) { _active_scene_light_count = group_scene_lights_init.len } else { _active_scene_light_count = 0 }
      _active_scene_has_blend, _active_scene_has_optical = group.get("has_blend", true), group.get("has_optical", false) ? true : false
      _active_scene_model_baked = group.get("gpu_model_baked", false) ? true : false
      _active_scene_parts_baked = group.get("parts_model_baked", _active_scene_model_baked) ? true : false
      _active_scene_gpu_slab = _scene_gpu_slab_ptr(group.get("gpu_parts_slab", 0))
      if _active_scene_gpu_slab { _active_scene_count = int(group.get("gpu_parts_count", 0)) } elif is_list(gpu_parts) { _active_scene_count = gpu_parts.len } else { _active_scene_count = 0 }
      _active_scene_optical_start = int(group.get("gpu_optical_start", 0))
      _active_scene_blend_start = int(group.get("gpu_blend_start", 0))
   }
   _active_scene_clamp_ranges()
   _active_scene_have_lights = _active_scene_light_count > 0
   _active_scene_gpu_ready = bool(_active_scene_gpu_slab) && _active_scene_count > 0
   _active_scene_force_cpu_anim = _scene_group_force_cpu_anim(group, _active_scene_gpu_ready)
   true
}

mut int _hy_calls = 0
mut int _hy_vis_ns = 0
mut int _hy_gpu_ns = 0
mut int _hy_cpu_ns = 0
mut bool _hy_prof_on = false
mut int _hy_cpu_vis_ns = 0
mut int _hy_cpu_model_ns = 0
mut int _hy_cpu_mesh_ns = 0
mut int _dm_src_ns = 0
mut int _dm_bind_ns = 0
mut int _dm_disp_ns = 0
mut int _dm_calls = 0
mut int _dm_dyn = 0
mut int _dm_disp_static_ns = 0
mut int _dm_disp_dyn_ns = 0
mut int _dm_disp_other_ns = 0
mut int _dm_disp_static_n = 0
mut int _dm_disp_dyn_n = 0
mut int _dm_disp_other_n = 0
mut int _dm_expand_n = 0
mut int _dm_expand_ns = 0
mut int _dm_quiet_n = 0
mut int _dm_dbg_prints = 0
mut int _gp_calls = 0
mut int _gp_vis_ns = 0
mut int _gp_gpu_ns = 0

fn _scene_draw_group_gpu(
   any gpu_slab, int gpu_part_count, int gpu_optical_start, int gpu_blend_start,
   any render_parts_cached, any gpu_parts_cached,
   bool group_model_baked, bool group_has_optical, bool group_has_blend,
   bool have_scene_lights, any group_scene_light_slab, int group_scene_light_count, any group_scene_lights,
   bool force_cpu_draw
) bool {
   if _backend == BACKEND_GL {
      return _scene_draw_group_gpu_gl(gpu_slab, gpu_part_count, render_parts_cached, gpu_parts_cached, group_model_baked, force_cpu_draw)
   }
   if _backend != BACKEND_VK || gpu_part_count <= 0 || !bool(gpu_slab) || force_cpu_draw { return false }
   def gp_on = _mesh_perf_test_enabled()
   def gp_v0 = gp_on ? ticks() : 0
   def gpu_visible_count = _scene_update_gpu_visibility_slab(gpu_slab, gpu_part_count, render_parts_cached, gpu_parts_cached, group_model_baked)
   ;; This slab's part models move every frame (rigid animation): its
   ;; record boxes would be stale, so a subview pass draws it whole.
   if gp_on { _gp_vis_ns += ticks() - gp_v0 }
   _bind_scene_lights_for_draw(have_scene_lights, group_scene_light_slab, group_scene_light_count, group_scene_lights)
   if gpu_visible_count <= 0 {
      lib_vkr.set_mask(0)
      _reset_material_state()
      lib_vkr.set_unlit(false)
      return true
   }
   ;; The rigid-anim GPU path rewrites this slab's per-part models every
   ;; frame, so MDI metadata baking is not valid here.
   lib_vkr.set_flat_mdi_parts_baked(false)
   ;; Baked scene parts already carry the fitted part model in the GPU slab.
   ;; Keep the current scene/edit model alive so rotations and sky transforms
   ;; are composed by the flat renderer, and keep mask 0 so normals/tangents
   ;; rotate with the final model.
   lib_vkr.set_mask(0)
   mut gpu_drawn = 0
   def gp_g0 = gp_on ? ticks() : 0
   if gpu_part_count == 1
   && gpu_optical_start == 0
   && gpu_blend_start >= gpu_part_count
   && !group_has_optical
   && !group_has_blend{
      gpu_drawn += lib_vkr.draw_part0_flat_no_restore(gpu_slab)
   } else {
      if gpu_optical_start > 0 { gpu_drawn += lib_vkr.draw_parts_flat_range_no_restore(gpu_slab, 0, gpu_optical_start, 0) }
      if group_has_optical && gpu_optical_start < gpu_part_count {
         lib_vkr.capture_scene_color_resume_pass()
         ;; After scene-color capture starts, keep optical and alpha-blend parts
         ;; in one authored-order translucent range.
         gpu_drawn += lib_vkr.draw_parts_flat_range_no_restore(gpu_slab, gpu_optical_start, gpu_part_count, 0)
      } else {
         if gpu_optical_start < gpu_blend_start { gpu_drawn += lib_vkr.draw_parts_flat_range_no_restore(gpu_slab, gpu_optical_start, gpu_blend_start, 0) }
         if group_has_blend && gpu_blend_start < gpu_part_count {
            gpu_drawn += lib_vkr.draw_parts_flat_range_no_restore(gpu_slab, gpu_blend_start, gpu_part_count, 1)
         } elif gpu_drawn <= 0 && gpu_part_count > 0 {
            gpu_drawn += lib_vkr.draw_parts_flat_range_no_restore(gpu_slab, 0, gpu_part_count, 0)
         }
      }
   }
   lib_vkr.clear_scene_color_capture()
   if gp_on {
      _gp_gpu_ns += ticks() - gp_g0
      _gp_calls += 1
      if _gp_calls >= 24 {
         print("[gpprof] calls=" + to_str(_gp_calls) + " vis_us=" + to_str(float(_gp_vis_ns) / 1000.0 / float(_gp_calls)) + " gpu_us=" + to_str(float(_gp_gpu_ns) / 1000.0 / float(_gp_calls)) + " count=" + to_str(gpu_part_count) + " visible=" + to_str(gpu_visible_count))
         _gp_calls, _gp_vis_ns, _gp_gpu_ns = 0, 0, 0
      }
   }
   if gpu_drawn <= 0 {
      lib_vkr.set_mask(0)
      return false
   }
   _reset_material_state()
   lib_vkr.set_mask(0)
   lib_vkr.set_unlit(false)
   true
}

fn _scene_gpu_part_model_from_slab(ptr base, any out) any {
   mut dst = out
   if !_mat4_valid(dst) { dst = mat4_identity() }
   mut i = 0
   while i < 16 {
      dst[2 + i] = load32_f32(base + 64, i * 4)
      i += 1
   }
   dst
}

fn _scene_draw_group_gpu_gl(
   any gpu_slab, int gpu_part_count, any render_parts_cached, any gpu_parts_cached,
   bool group_model_baked, bool force_cpu_draw
) bool {
   if _backend != BACKEND_GL || gpu_part_count <= 0 || !bool(gpu_slab) || force_cpu_draw { return false }
   def gpu_visible_count = _scene_update_gpu_visibility_slab(gpu_slab, gpu_part_count, render_parts_cached, gpu_parts_cached, group_model_baked)
   if gpu_visible_count <= 0 { return true }
   mut saved_model2 = _scratch_model_saved_b
   if !_mat4_valid(saved_model2) { saved_model2 = mat4_identity() }
   mut have_saved_model = false
   if is_list(_model_matrix) && len(_model_matrix) == 18 {
      mut si = 0
      while si < 18 {
         saved_model2[si] = _model_matrix[si]
         si += 1
      }
      have_saved_model = true
   }
   mut drawn = 0
   mut i = 0
   while i < gpu_part_count {
      def base = gpu_slab + i * 256
      def vis = load32(base, 228)
      if vis != 0 {
         def tex_id = load32(base, 0)
         def sbuf = load64_h(base, 16)
         def sbuf_off = load64_h(base, 24)
         def ibuf = load64_h(base, 32)
         def ibuf_off = load64_h(base, 40)
         def idx_count = load32(base, 48)
         def vertex_count = load32(base, 52)
         def index_type = load32(base, 56)
         def prim = load32(base, 60)
         if ui_profile.env_truthy_cached("NY_MESH_PIPE_TRACE") && i < 4 {
            ui_profile.print_text("[mesh:gpu_gl] i=" + to_str(i) +
               " vis=" + to_str(vis) +
               " sbuf=" + to_str(sbuf) +
               " ibuf=" + to_str(ibuf) +
               " idx=" + to_str(idx_count) +
               " vtx=" + to_str(vertex_count) +
               " tex=" + to_str(tex_id))
         }
         if sbuf && ((ibuf && idx_count > 0) || vertex_count > 0) {
            def part_vc_mode = load32(base, 248)
            def part_unlit = load32(base, 132) != 0 || prim != 0
            def normal_word = load32(base, 236)
            mut part_nocull = band(normal_word, 0x40000) != 0 || prim != 0
            mut part_flip = band(normal_word, 0x20000) != 0
            if is_list(gpu_parts_cached) && i < gpu_parts_cached.len {
               def rec = gpu_parts_cached[i]
               if is_list(rec) {
                  if (int(rec.get(8, 0)) & 4) != 0 { part_nocull = true }
                  if int(rec.get(44, 0)) != 0 { part_flip = true }
               }
            }
            lib_glr.set_unlit(part_unlit)
            lib_glr.set_mesh_raster_state(part_nocull, part_flip)
            lib_glr.set_material_packed(
               load32(base, 136), load32(base, 140), load32(base, 144),
               load32(base, 148), load32(base, 152), tex_id,
               load32(base, 160), load32(base, 164), load32(base, 168),
               load32(base, 172), load32(base, 176), load32(base, 180),
               load32(base, 184), load32(base, 232), load32(base, 240),
               load32(base, 188), load32(base, 192), load32(base, 196),
               load32(base, 200), load32(base, 204), load32(base, 208),
               load32(base, 212), load32(base, 216), load32(base, 220),
               load32(base, 224), load32(base, 236), load32(base, 244),
               part_vc_mode
            )
            def part_model = _scene_gpu_part_model_from_slab(base, _scratch_model_saved_a)
            if have_saved_model && _mat4_valid(part_model) {
               mat4_mul_into(saved_model2, part_model, _scratch_model_mul)
               set_model_matrix(_scratch_model_mul)
            } elif group_model_baked {
               set_model_matrix(_scratch_ident)
            } else {
               set_model_matrix(part_model)
            }
            mut bool submitted = false
            if ibuf && idx_count > 0 {
               submitted = lib_glr.draw_static_buffer_indexed_raw(sbuf, sbuf_off, ibuf, ibuf_off, idx_count, prim == 1, 1.0, 0, index_type, prim == 2, true)
            } else {
               submitted = lib_glr.draw_static_buffer_raw(sbuf, sbuf_off, vertex_count, prim == 1, 1.0, 0, prim == 2, true)
            }
            if submitted { drawn += 1 }
         }
      }
      i += 1
   }
   if have_saved_model { set_model_matrix(saved_model2) }
   _reset_material_state()
   lib_glr.set_unlit(false)
   drawn > 0
}

fn _scene_draw_group_cpu(
   any render_parts,
   int render_count,
   bool force_cpu_anim,
   bool group_parts_baked,
   bool group_has_optical,
   bool group_has_blend,
   bool have_scene_lights,
   any group_scene_light_slab,
   int group_scene_light_count,
   any group_scene_lights
) bool {
   def cpu_parts_baked = force_cpu_anim ? false : group_parts_baked
   mut cpu_optical_start = _active_scene_cpu_optical_start
   if cpu_optical_start < 0 {
      cpu_optical_start = group_has_optical ? _cpu_parts_optical_start(render_parts) : render_count
      _active_scene_cpu_optical_start = cpu_optical_start
      _active_scene_cpu_optical_mixed = group_has_optical && _cpu_parts_optical_mixed(render_parts, cpu_optical_start)
   }
   if cpu_optical_start < 0 { cpu_optical_start = 0 }
   if cpu_optical_start > render_count { cpu_optical_start = render_count }
   mut last_unlit = -1
   def cpu_blend_start = group_has_blend ? _active_scene_blend_start : render_count
   if !_mat4_valid(_scratch_model_saved_b) {
      _scratch_model_saved_b = mat4_identity()
   }
   mut saved_model2 = _scratch_model_saved_b
   mut have_saved_model = false
   if is_list(_model_matrix) && len(_model_matrix) == 18 {
      mut si = 0
      while si < 18 {
         saved_model2[si] = _model_matrix[si]
         si += 1
      }
      have_saved_model = true
   }
   _bind_scene_lights_for_draw(have_scene_lights, group_scene_light_slab, group_scene_light_count, group_scene_lights)
   if _backend == BACKEND_VK { lib_vkr.set_mask(0) }
   _ = _scene_draw_epoch_note(saved_model2, have_saved_model, cpu_parts_baked)
   if _backend==BACKEND_GL && gl_inspection.mode==5 && !gl_lit.nested && gl_shadow.begin_depth() {
      for idx in range(render_count) {
         def part=render_parts[idx]
         if !is_dict(part) || !part.get("visible",true) || int(part.get("primitive_mode",4))!=4 ||
         (int(part.get("alpha_u32",0))&3)!=0 || _cpu_part_is_optical(part) { continue }
         def mesh=part.get("mesh",0)
         if !is_dict(mesh) { continue }
         if _scene_part_draw_model(part,saved_model2,have_saved_model,cpu_parts_baked) {
            ;; Only boxes known to be local, and never a posed part's.
            def any box=part.get("local_bounds",0)
            def bool boxed=is_list(box) && box.len>1 && int(part.get("skin_idx",-1))<0 &&
            !part.get("morphable",false) && !part.get("baked_vertices",false) && _scene_bounds_cullable(box[0],box[1])
            gl_shadow.submit(mesh,__ffi_untag_ptr(part.get("__draw_model_f32",0)),boxed ? box[0] : 0,boxed ? box[1] : 0)
         }
      }
      gl_shadow.end_depth()
   }
   ;; View prepass (Vulkan geometry pass 2): bloom energy and depth for the
   ;; compatibility lit shader's glow and screen bounce.
   def bool gl_full=_backend==BACKEND_GL && gl_inspection.mode!=0 && gl_lit.ready()
   if gl_full && !gl_lit.nested {
      ;; Vulkan geometry passes 2 (view depth, glow) and 3 (opaque radiance).
      for pass in range(2,4) {
         if !gl_lit.begin_pass(pass) { continue }
         mut int pass_unlit= -1
         for idx in range(render_count) {
            def part=render_parts[idx]
            if is_dict(part) && !_cpu_part_after_capture(part) {
               pass_unlit=_scene_draw_cpu_part(part,saved_model2,have_saved_model,cpu_parts_baked,pass_unlit)
            }
         }
         gl_lit.end_pass()
      }
   }
   if _backend==BACKEND_GL && !gl_full && gl_inspection.mode==5 && gl_screen.begin_capture() {
      for idx in range(render_count) {
         def part=render_parts[idx]
         if !is_dict(part) || !part.get("visible",true) || int(part.get("primitive_mode",4))!=4 ||
         (int(part.get("alpha_u32",0))&3)!=0 || _cpu_part_is_optical(part) { continue }
         def mesh=part.get("mesh",0)
         if !is_dict(mesh) { continue }
         if _scene_part_draw_model(part,saved_model2,have_saved_model,cpu_parts_baked) {
            gl_screen.submit(mesh,__ffi_untag_ptr(part.get("__draw_model_f32",0)))
         }
      }
      gl_screen.end_capture()
   }
   if cpu_optical_start > 0 {
      mut i = 0
      while i < cpu_optical_start {
         def part = render_parts[i]
         last_unlit = _scene_draw_cpu_part(part, saved_model2, have_saved_model, cpu_parts_baked, last_unlit)
         i += 1
      }
   }
   if (_backend == BACKEND_VK || gl_full) && group_has_optical && cpu_optical_start < render_count && _active_scene_cpu_optical_mixed {
      ;; Unsorted parts: every opaque/mask part must reach the capture, or
      ;; glass shows the sky where it should refract them (and its depth
      ;; then hides them). Optical and blend parts keep authored order.
      mut i = cpu_optical_start
      while i < render_count {
         def part = render_parts[i]
         if !_cpu_part_after_capture(part) {
            last_unlit = _scene_draw_cpu_part(part, saved_model2, have_saved_model, cpu_parts_baked, last_unlit)
         }
         i += 1
      }
      if gl_full { gl_lit.capture_scene() } else { lib_vkr.capture_scene_color_resume_pass() }
      i = cpu_optical_start
      while i < render_count {
         def part = render_parts[i]
         if _cpu_part_after_capture(part) {
            last_unlit = _scene_draw_cpu_part(part, saved_model2, have_saved_model, cpu_parts_baked, last_unlit)
         }
         i += 1
      }
   } elif (_backend == BACKEND_VK || gl_full) && group_has_optical && cpu_optical_start < render_count {
      if gl_full { gl_lit.capture_scene() } else { lib_vkr.capture_scene_color_resume_pass() }
      mut i = cpu_optical_start
      while i < render_count {
         def part = render_parts[i]
         last_unlit = _scene_draw_cpu_part(part, saved_model2, have_saved_model, cpu_parts_baked, last_unlit)
         i += 1
      }
   } else {
      mut pass = 1
      while pass <= 2 {
         mut i = (pass == 1) ? cpu_optical_start : cpu_blend_start
         def pass_end = (pass == 1) ? cpu_blend_start : render_count
         while i < pass_end {
            def part = render_parts[i]
            last_unlit = _scene_draw_cpu_part(part, saved_model2, have_saved_model, cpu_parts_baked, last_unlit)
            i += 1
         }
         pass += 1
      }
   }
   if _backend == BACKEND_VK { lib_vkr.clear_scene_color_capture() }
   if gl_full { gl_lit.clear_capture() }
   set_model_matrix(saved_model2)
   _reset_material_state()
   if _backend == BACKEND_VK { lib_vkr.set_unlit(false) }
   true
}

fn _scene_group_edit_active(any group) bool {
   if !is_dict(group) { return false }
   abs(float(group.get("edit_tx", 0.0))) > 0.000001 ||
   abs(float(group.get("edit_ty", 0.0))) > 0.000001 ||
   abs(float(group.get("edit_tz", 0.0))) > 0.000001 ||
   abs(float(group.get("edit_rx", 0.0))) > 0.000001 ||
   abs(float(group.get("edit_ry", 0.0))) > 0.000001 ||
   abs(float(group.get("edit_rz", 0.0))) > 0.000001 ||
   abs(float(group.get("edit_scale", 1.0)) - 1.0) > 0.000001
}

fn _hybrid_physics_ok(dict group, list parts, dict phys) bool {
   "A physics world poses only the nodes in its player_pose (the bound
   skeleton). The static hybrid slab stays valid while no static part sits
   under one of them ; checked once per pose shape. NY_HYBRID_PHYSICS=0
   keeps physics scenes on the CPU part loop."
   _refresh_mod_env()
   if !_mod_hy_physics { return false }
   def pose = phys.get("player_pose", 0)
   if !is_dict(pose) { return false }
   def int stamp = to_int(pose) * 131 + pose.len
   if int(group.get("hybrid_phys_stamp", -1)) == stamp { return bool(group.get("hybrid_phys_ok", false)) }
   group["hybrid_phys_stamp"] = stamp
   group["hybrid_phys_ok"] = false
   def gd = group.get("gltf_data", 0)
   if !is_dict(gd) || !is_dict(gd.get("gltf", 0)) { return false }
   def nodes = gd["gltf"].get("nodes", [])
   if !is_list(nodes) { return false }
   def int n = nodes.len
   mut list parent = list(n)
   mut int i = 0
   while i < n { parent[i] = -1 i += 1 }
   i = 0
   while i < n {
      def nd = nodes[i]
      if is_dict(nd) {
         for kid in nd.get("children", []) {
            def int k = int(kid)
            if k >= 0 && k < n { parent[k] = i }
         }
      }
      i += 1
   }
   ;; Every part index the hybrid draws dynamically.
   mut dict dyn = dict(64)
   for key in ["hybrid_dyn_opaque", "hybrid_dyn_translucent", "hybrid_dyn_rigid_indices"] {
      def l = group.get(key, 0)
      if is_list(l) { for idx in l { dyn[int(idx)] = true } }
   }
   i = 0
   while i < parts.len {
      def part = parts[i]
      if !dyn.get(i, false) && is_dict(part) {
         mut int nd = int(part.get("node_idx", -1))
         mut int guard = 0
         while nd >= 0 && nd < n && guard < 64 {
            if pose.contains(nd) {
               if _mesh_hybrid_trace_enabled() { ui_profile.print_text("[hybrid:trace] physics posed node " + to_str(nd) + " over static part " + to_str(i)) }
               return false
            }
            nd = int(parent[nd])
            guard += 1
         }
      }
      i += 1
   }
   group["hybrid_phys_ok"] = true
   true
}

fn _scene_draw_group_hybrid(
   any group,
   any render_parts,
   bool have_scene_lights,
   any group_scene_light_slab,
   int group_scene_light_count,
   any group_scene_lights
) bool {
   def bool _hy_trace = _mesh_hybrid_trace_enabled()
   if _hy_trace { ui_profile.print_text("[hybrid:trace] enter is_dict=" + to_str(is_dict(group)) + " backend_ok=" + to_str(_backend == BACKEND_VK) + " list=" + to_str(is_list(render_parts)) + " parts=" + to_str(is_list(render_parts) ? render_parts.len : -1) + " hlen=" + to_str(int(group.get("hybrid_parts_len", -999))) + " hcount=" + to_str(int(group.get("hybrid_gpu_count", 0))) + " hslab=" + to_str(to_int(group.get("hybrid_gpu_slab", 0)) != 0)) }
   if !is_dict(group) || _backend != BACKEND_VK || !is_list(render_parts) { return false }
   def ptr hybrid_slab = _scene_gpu_slab_ptr(group.get("hybrid_gpu_slab", 0))
   def int hybrid_count = int(group.get("hybrid_gpu_count", 0))
   if !hybrid_slab || hybrid_count <= 0 { if _hy_trace { ui_profile.print_text("[hybrid:trace] fail slab/count slab=" + to_str(bool(hybrid_slab)) + " count=" + to_str(hybrid_count)) } return false }
   if int(group.get("hybrid_parts_len", -1)) != render_parts.len { if _hy_trace { ui_profile.print_text("[hybrid:trace] fail parts_len") } return false }
   if group.contains("physics_edits") { if _hy_trace { ui_profile.print_text("[hybrid:trace] fail physics_edits") } return false }
   def phys = group.get("physics", 0)
   if is_dict(phys) && phys.get("world", 0) && !_hybrid_physics_ok(group, render_parts, phys) { if _hy_trace { ui_profile.print_text("[hybrid:trace] fail physics_world") } return false }
   if _gltf_force_cpu_blend_enabled() { if _hy_trace { ui_profile.print_text("[hybrid:trace] fail force_cpu_blend") } return false }
   if !_mat4_valid(_scratch_model_saved_b) {
      _scratch_model_saved_b = mat4_identity()
   }
   mut saved_model2 = _scratch_model_saved_b
   mut have_saved_model = false
   if is_list(_model_matrix) && len(_model_matrix) == 18 {
      mut si = 0
      while si < 18 {
         saved_model2[si] = _model_matrix[si]
         si += 1
      }
      have_saved_model = true
   }
   def hybrid_parts_baked = bool(group.get("parts_model_baked", false))
   def hy_on = _mesh_perf_test_enabled()
   _hy_prof_on = hy_on
   def hy_v0 = hy_on ? ticks() : 0
   def prev_skip_cull = _active_scene_skip_part_cull
   _active_scene_skip_part_cull = false
   mut int gpu_visible = _scene_update_gpu_visibility_slab(hybrid_slab, hybrid_count, 0, group.get("hybrid_gpu_parts", 0), hybrid_parts_baked)
   _active_scene_skip_part_cull = prev_skip_cull
   ;; A narrow extra pass (renderer_subview_culling) keeps only its parts.
   if _sub_cull_on {
      def int sub_seen=renderer_subview_cull(hybrid_slab, hybrid_count, group.get("hybrid_gpu_parts", 0))
      if sub_seen>=0 { gpu_visible=sub_seen }
   }
   defer { if _sub_cull_count>0 { _=renderer_subview_uncull() } }
   if hy_on { _hy_vis_ns += ticks() - hy_v0 }
   _bind_scene_lights_for_draw(have_scene_lights, group_scene_light_slab, group_scene_light_count, group_scene_lights)
   lib_vkr.set_mask(0)
   _ = _scene_draw_epoch_note(saved_model2, have_saved_model, hybrid_parts_baked)
   mut int hybrid_optical_start = int(group.get("hybrid_optical_start", hybrid_count))
   mut int hybrid_blend_start = int(group.get("hybrid_blend_start", hybrid_count))
   if hybrid_optical_start < 0 { hybrid_optical_start = 0 }
   if hybrid_optical_start > hybrid_count { hybrid_optical_start = hybrid_count }
   if hybrid_blend_start < 0 { hybrid_blend_start = 0 }
   if hybrid_blend_start > hybrid_count { hybrid_blend_start = hybrid_count }
   def hybrid_has_optical = bool(group.get("hybrid_has_optical", false))
   def hybrid_has_blend = bool(group.get("hybrid_has_blend", false))
   def dyn_has_optical = bool(group.get("hybrid_dyn_has_optical", false))
   def any_optical = hybrid_has_optical || dyn_has_optical
   def int opaque_end = any_optical ? hybrid_optical_start : (hybrid_has_blend ? hybrid_blend_start : hybrid_count)
   ;; The hybrid slab is packed once and only its visibility flags change per
   ;; frame (animated parts live in the CPU dyn lists), so its baked part
   ;; models and materials are stable and safe for MDI even while animations
   ;; play.
   lib_vkr.set_flat_mdi_parts_baked(true)
   def hy_g0 = hy_on ? ticks() : 0
   if gpu_visible > 0 && opaque_end > 0 {
      _ = lib_vkr.draw_parts_flat_range_no_restore(hybrid_slab, 0, opaque_end, 0)
   }
   if hy_on { _hy_gpu_ns += ticks() - hy_g0 }
   mut int last_unlit = -1
   mut int dyn_drawn = 0
   def ptr rigid_slab = _scene_gpu_slab_ptr(group.get("hybrid_dyn_rigid_slab", 0))
   def int rigid_count = int(group.get("hybrid_dyn_rigid_count", 0))
   def rigid_indices = group.get("hybrid_dyn_rigid_indices", 0)
   if rigid_slab && rigid_count > 0 && is_list(rigid_indices) && rigid_indices.len == rigid_count {
      def int geo_rev = int(group.get("geometry_revision", 0))
      if geo_rev != int(group.get("hybrid_dyn_rigid_sync_rev", -1)) {
         mut int ri = 0
         mut int rvis_count = 0
         while ri < rigid_count {
            def int pi = int(rigid_indices[ri])
            def ptr base = rigid_slab + ri * 256
            if pi >= 0 && pi < render_parts.len {
               def part = render_parts[pi]
               def bool vis = is_dict(part) && part.get("visible", true)
               store32(base, vis ? 1 : 0, 228)
               if vis {
                  rvis_count += 1
                  def ptr raw_model = __ffi_untag_ptr(part.get("__raw_model", 0))
                  if raw_model {
                     mut int mk = 0
                     while mk < 16 {
                        store32_f32(base + 64, load64_f64(raw_model, mk * 8), mk * 4)
                        mk += 1
                     }
                     store32(base, 0, 252)
                  } else {
                     def pm = part.get("model", 0)
                     if is_list(pm) && (pm.len == 18 || pm.len == 16) {
                        ;; Two 18-long layouts: renderer [4,4,m00..m15] and glTF
                        ;; [m00..m15,"mat4",400] (animated node matrices). Reading
                        ;; the glTF one at offset 2 skewed the matrix by two
                        ;; columns and threw clip-driven rigid parts (the
                        ;; pendulum wave) off screen.
                        def int moff = (pm.len == 18 && !is_str(pm[16])) ? 2 : 0
                        mut int mk = 0
                        while mk < 16 {
                           store32_f32(base + 64, float(pm[moff + mk]), mk * 4)
                           mk += 1
                        }
                        store32(base, 0, 252)
                     }
                  }
               }
            } else {
               store32(base, 0, 228)
            }
            ri += 1
         }
         group["hybrid_dyn_rigid_sync_rev"] = geo_rev
         group["hybrid_dyn_rigid_visible"] = rvis_count
      }
      mut int rigid_vis = int(group.get("hybrid_dyn_rigid_visible", rigid_count))
      def bool rigid_sub=_sub_cull_on && rigid_vis>0
      if rigid_sub { rigid_vis=_sub_cull_rigid(rigid_slab,rigid_count,rigid_indices,render_parts,hybrid_parts_baked ? 0 : (have_saved_model ? saved_model2 : 0)) }
      if rigid_vis > 0 {
         def hy_rg0 = hy_on ? ticks() : 0
         if hybrid_parts_baked {
            set_model_matrix(mat4_identity())
         } elif have_saved_model {
            set_model_matrix(saved_model2)
         }
         _ = lib_vkr.update_flat_mdi_models(rigid_slab, rigid_count)
         _ = lib_vkr.draw_parts_flat_range_no_restore(rigid_slab, 0, rigid_count, 0)
         dyn_drawn += rigid_vis
         if hy_on { _hy_gpu_ns += ticks() - hy_rg0 }
      }
      if rigid_sub { _=_sub_uncull_rigid(rigid_slab,rigid_count) }
   }
   def hy_c0 = hy_on ? ticks() : 0
   def dyn_opaque = group.get("hybrid_dyn_opaque", 0)
   if is_list(dyn_opaque) {
      for idx in dyn_opaque {
         def int pi = int(idx)
         if pi >= 0 && pi < render_parts.len {
            last_unlit = _scene_draw_cpu_part(render_parts[pi], saved_model2, have_saved_model, hybrid_parts_baked, last_unlit)
            dyn_drawn += 1
         }
      }
   }
   if hy_on { _hy_cpu_ns += ticks() - hy_c0 }
   def dyn_trans = group.get("hybrid_dyn_translucent", 0)
   def have_static_trans = gpu_visible > 0 && opaque_end < hybrid_count
   def have_dyn_trans = is_list(dyn_trans) && dyn_trans.len > 0
   if have_static_trans || have_dyn_trans {
      if have_saved_model { set_model_matrix(saved_model2) }
      def hy_gt0 = hy_on ? ticks() : 0
      if any_optical {
         lib_vkr.capture_scene_color_resume_pass()
         if have_static_trans {
            _ = lib_vkr.draw_parts_flat_range_no_restore(hybrid_slab, opaque_end, hybrid_count, 0)
         }
      } else {
         if have_static_trans {
            if opaque_end < hybrid_blend_start {
               _ = lib_vkr.draw_parts_flat_range_no_restore(hybrid_slab, opaque_end, hybrid_blend_start, 0)
            }
            if hybrid_blend_start < hybrid_count {
               _ = lib_vkr.draw_parts_flat_range_no_restore(hybrid_slab, hybrid_blend_start, hybrid_count, 1)
            }
         }
      }
      if hy_on { _hy_gpu_ns += ticks() - hy_gt0 }
      def hy_ct0 = hy_on ? ticks() : 0
      if have_dyn_trans {
         for idx in dyn_trans {
            def int pi = int(idx)
            if pi >= 0 && pi < render_parts.len {
               last_unlit = _scene_draw_cpu_part(render_parts[pi], saved_model2, have_saved_model, hybrid_parts_baked, last_unlit)
               dyn_drawn += 1
            }
         }
      }
      if hy_on { _hy_cpu_ns += ticks() - hy_ct0 }
   }
   ;; Certification is scoped to this immutable hybrid slab, not the next
   ;; unrelated draw group or editor overlay.
   lib_vkr.set_flat_mdi_parts_baked(false)
   if int(group.get("hybrid_gpu_visible", -1)) != gpu_visible { group["hybrid_gpu_visible"] = gpu_visible }
   def hybrid_culled = max(0, hybrid_count - gpu_visible)
   if int(group.get("hybrid_gpu_culled", -1)) != hybrid_culled { group["hybrid_gpu_culled"] = hybrid_culled }
   if int(group.get("hybrid_dyn_drawn", -1)) != dyn_drawn { group["hybrid_dyn_drawn"] = dyn_drawn }
   lib_vkr.clear_scene_color_capture()
   if have_saved_model { set_model_matrix(saved_model2) }
   _reset_material_state()
   lib_vkr.set_mask(0)
   lib_vkr.set_unlit(false)
   if hy_on {
      _hy_calls += 1
      if _hy_calls >= 24 {
         print("[hyprof] calls=" + to_str(_hy_calls) + " vis_us=" + to_str(float(_hy_vis_ns) / 1000.0 / float(_hy_calls)) + " gpu_us=" + to_str(float(_hy_gpu_ns) / 1000.0 / float(_hy_calls)) + " cpu_us=" + to_str(float(_hy_cpu_ns) / 1000.0 / float(_hy_calls)) + " cvis_us=" + to_str(float(_hy_cpu_vis_ns) / 1000.0 / float(_hy_calls)) + " cmodel_us=" + to_str(float(_hy_cpu_model_ns) / 1000.0 / float(_hy_calls)) + " cmesh_us=" + to_str(float(_hy_cpu_mesh_ns) / 1000.0 / float(_hy_calls)) + " gpu=" + to_str(hybrid_count) + " visible=" + to_str(gpu_visible) + " dyn=" + to_str(dyn_drawn) + " vc_hit=" + to_str(_vis_cache_hits) + " vc_miss=" + to_str(_vis_cache_misses) + " vc_reason=" + to_str(_vis_miss_reason) + " dm_src=" + to_str(float(_dm_src_ns) / 1000.0 / float(_hy_calls)) + " dm_bind=" + to_str(float(_dm_bind_ns) / 1000.0 / float(_hy_calls)) + " dm_disp=" + to_str(float(_dm_disp_ns) / 1000.0 / float(_hy_calls)) + " dm_calls=" + to_str(_dm_calls) + " dm_dyn=" + to_str(_dm_dyn) + " dstat=" + to_str(float(_dm_disp_static_ns) / 1000.0 / float(_hy_calls)) + "/" + to_str(_dm_disp_static_n) + " ddyn=" + to_str(float(_dm_disp_dyn_ns) / 1000.0 / float(_hy_calls)) + "/" + to_str(_dm_disp_dyn_n) + " dexp=" + to_str(float(_dm_expand_ns) / 1000.0 / float(_hy_calls)) + "/" + to_str(_dm_expand_n) + " dq=" + to_str(_dm_quiet_n) + " fr=" + to_str(_gltf_frustum_cull_enabled()) + " mvpv=" + to_str(_mat4_valid(_mvp_matrix)) + " skip=" + to_str(_active_scene_skip_part_cull))
         _hy_calls, _hy_vis_ns, _hy_gpu_ns, _hy_cpu_ns = 0, 0, 0, 0
         _hy_cpu_vis_ns, _hy_cpu_model_ns, _hy_cpu_mesh_ns = 0, 0, 0
         _vis_cache_hits, _vis_cache_misses, _vis_miss_reason = 0, 0, 0
         _dm_src_ns, _dm_bind_ns, _dm_disp_ns, _dm_calls, _dm_dyn = 0, 0, 0, 0, 0
         _dm_disp_static_ns, _dm_disp_dyn_ns, _dm_disp_static_n, _dm_disp_dyn_n = 0, 0, 0, 0
         _dm_expand_ns, _dm_expand_n, _dm_quiet_n = 0, 0, 0
      }
   }
   if _hy_trace { ui_profile.print_text("[hybrid:trace] done gpu_visible=" + to_str(gpu_visible) + " dyn_drawn=" + to_str(dyn_drawn) + " count=" + to_str(hybrid_count)) }
   true
}

fn _hiz_affine_values(any matrix) list {
   def int off=_mat4_data_off(matrix)
   if off<0 { return [] }
   if float(matrix[off+3])!=0.0 || float(matrix[off+7])!=0.0 ||
   float(matrix[off+11])!=0.0 || float(matrix[off+15])!=1.0 { return [] }
   mut list values=[]
   for i in range(16) {
      def f64 v=float(matrix[off+i])
      if !(abs(v)<=1e20) { return [] }
      values=values.append(v)
   }
   values
}

fn hiz_group_signature(any group,any model) list {
   "Certify the resident, wholly opaque rigid per-part scene path. Copy the depth-relevant state so edits cannot reuse an old certificate."
   def bool trace=ui_profile.env_truthy_cached("NYTRIX_VK_HIZ_TRACE")
   if _backend!=BACKEND_VK || !is_dict(group) || !ui_profile.env_truthy_cached("NYTRIX_VK_HIZ") ||
   group.get("gpu_parts_slab",0) || int(group.get("gpu_parts_count",0))>0 ||
   group.get("hybrid_gpu_slab",0) || int(group.get("hybrid_gpu_count",0))>0 ||
   group.get("anim_playing",false) || group.get("anim_time_override",false) ||
   int(group.get("anim_count",0))>0 || int(group.get("skin_count",0))>0 ||
   int(group.get("morph_target_count",0))>0 || group.get("physics",false) ||
   group.contains("physics_edits") || group.get("virtual_textures",0) ||
   _scene_group_edit_active(group) { if trace { print("HZB-SIGNATURE-REJECT",1) } return [] }
   def list root=_hiz_affine_values(model)
   def any parts=group.get("parts",0)
   def any gpu_state=group.get("gpu_draw_state",0)
   if is_list(gpu_state) && (gpu_state.get(0,0) || int(gpu_state.get(1,0))>0) { if trace { print("HZB-SIGNATURE-REJECT",2) } return [] }
   if root.len!=16 || !is_list(parts) || parts.len<1 || parts.len>4096 { if trace { print("HZB-SIGNATURE-REJECT",3,root.len) } return [] }
   mut list signature=[to_int(group),int(group.get("geometry_revision",0)),bool(group.get("parts_model_baked",false)),parts.len]
   for value in root { signature=signature.append(value) }
   mut bool candidate=false
   for part_index in range(parts.len) {
      def any part=parts.get(part_index,0)
      if !is_dict(part) || int(part.get("skin_idx",-1))>=0 || int(part.get("morph_target_count",0))>0 ||
      part.get("morphable",false) || part.get("instanced_part",false) || part.get("baked_vertices",false) ||
      part.get("is_lines",false) || part.get("is_points",false) || part.get("flip_winding",false) ||
      int(part.get("primitive_mode",4))!=4 || (int(part.get("alpha_u32",0))&3)!=0 ||
      (int(part.get("bsdf0_u32",0))&0x00ff0000)!=0 || (int(part.get("bsdf5_u32",0))&65535)!=0 { if trace { print("HZB-SIGNATURE-REJECT",4,is_dict(part),part.get("skin_idx",-1),part.get("morph_target_count",0),part.get("morphable",false),part.get("instanced_part",false),part.get("baked_vertices",false),part.get("is_lines",false),part.get("is_points",false),part.get("flip_winding",false),part.get("primitive_mode",4),part.get("alpha_u32",0),part.get("bsdf0_u32",0),part.get("bsdf5_u32",0)) } return [] }
      def any mesh=part.get("mesh",0)
      if !is_dict(mesh) || mesh.get("dynamic_vertices",false) || mesh.get("mesh_skin_data",0) ||
      mesh.get("impostor",false) || mesh.get("is_lines",false) || mesh.get("is_points",false) ||
      mesh.get("flip_winding",false) || int(mesh.get("hiz_mesh_serial",0))<=0 ||
      !mesh.get("sbuf_handle",0) ||
      (mesh.get("mesh_dag_data",0) && !mesh.get("mesh_dag_material_safe",false)) ||
      mesh.get("mesh_dag_debug",false) { if trace { print("HZB-SIGNATURE-REJECT",5) } return [] }
      def ptr gpu=_scene_gpu_slab_ptr(mesh.get("gpu_draw_slab",0))
      def ptr material=_scene_gpu_slab_ptr(mesh.get("material_slab",0))
      if !gpu || !load64_h(gpu,0) || !load64_h(gpu,16) || (load32(gpu,40)&17)!=0 ||
      int(load32(gpu,36))<3 || int(load32(gpu,36))%3!=0 { if trace { print("HZB-SIGNATURE-REJECT",6) } return [] }
      def int alpha=material ? int(load32(material,24)) : int(mesh.get("alpha_u32",0))
      def int bsdf0=material ? int(load32(material,36)) : int(mesh.get("bsdf0_u32",0))
      def int bsdf5=material ? int(load32(material,148)) : int(mesh.get("bsdf5_u32",0))
      if (alpha&3)!=0 || (bsdf0&0x00ff0000)!=0 || (bsdf5&65535)!=0 ||
      (material && (load32(material,120)!=0 || load32(material,140)!=0 || load32(material,156)!=0)) { if trace { print("HZB-SIGNATURE-REJECT",7) } return [] }
      def any pm=part.get("model",0)
      def list matrix=pm ? _hiz_affine_values(_model_matrix_to_render_mat(pm)) : []
      if pm && matrix.len!=16 { if trace { print("HZB-SIGNATURE-REJECT",8) } return [] }
      signature=signature.append(to_int(part)).append(int(mesh.get("hiz_mesh_serial",0))).append(bool(part.get("visible",true)))
      signature=signature.append(to_int(gpu)).append(to_int(material)).append(int(mesh.get("geometry_revision",0)))
      signature=signature.append(bool(mesh.get("draw_nocull",false))).append(bool(mesh.get("no_cull",false))).append(int(mesh.get("vc_mode",0)))
      signature=signature.append(float(mesh.get("mesh_dag_pixels",1.0))).append(matrix.len)
      for value in matrix { signature=signature.append(value) }
      ;; Raw handle words avoid losing bits in the integer representation.
      for word in range(12) { signature=signature.append(int(load32(gpu,word*4))) }
      if material {
         for word in range(26) { signature=signature.append(int(load32(material,word*4))) }
         for off in [120,128,140,144,148,152,156] { signature=signature.append(int(load32(material,off))) }
      } else {
         signature=signature.append(alpha).append(bsdf0).append(bsdf5).append(int(mesh.get("tex_id",-1)))
      }
      def any bounds=part.get("local_bounds",0)
      if is_list(bounds) {
         if bounds.len!=2 || !is_list(bounds[0]) || !is_list(bounds[1]) ||
         bounds[0].len!=3 || bounds[1].len!=3 { if trace { print("HZB-SIGNATURE-REJECT",9) } return [] }
         signature=signature.append(6)
         for point in bounds {
            for value in point { signature=signature.append(float(value)) }
         }
      } else { signature=signature.append(0) }
      if mesh.get("mesh_task_data",0) { candidate=true }
   }
   if trace { print("HZB-SIGNATURE-OUT",candidate,signature.len) }
   candidate ? signature : []
}

;; Use the same triangle boundaries as the culling path. Split shared
;; vertices only in the transient debug stream so adjacent colors stay flat.
fn _meshlet_preview(dict m,int part_id) bool {
   def ptr src=m.get("ptr",0),ix=m.get("idx_ptr",0)
   def int n=int(m.get("count",0)),ic=int(m.get("index_count",0))
   if !src || n<3 || (ic>0 && !ix) || m.get("is_points",false) { return false }
   def bool wide=m.get("index_type_u32",false)
   def ptr cached=m.get("meshlet_data",0)
   def bool build=ic>0 && meshlets.source_index_count(cached)!=ic
   def ptr packed=build ? meshlets.build(src,n,VERTEX_STRIDE,ix,ic,wide) : cached
   defer { if build { meshlets.release(packed) } }
   if ic>0 && !packed { return false }
   def int total=ic>0 ? ic : n-n%3
   def int cap=min(total,24576)
   def ptr buf=malloc(cap*VERTEX_STRIDE)
   if !buf { return false }
   defer { free(buf) }
   def ptr records=meshlets.records(packed)
   mut int first=0,cluster=0,used=0
   while first<total {
      ;; In a non-indexed triangle soup each triangle uses three unique vertices.
      def int end=ic>0 ? first+3*int(load32(records,cluster*48+12)) : min(total,first+255)
      def int seed=(part_id*307+cluster+1)*2654435761
      def int rgb=0xff000000 | 0x303030 | ((seed>>8)&0xcfcfcf)
      while first<end {
         def int vertex=ic==0 ? first : (wide ? int(load32(ix,first*4)) : int(load16(ix,first*2)))
         def ptr dst=ptr_add(buf,used*VERTEX_STRIDE)
         memcpy(dst,ptr_add(src,vertex*VERTEX_STRIDE),VERTEX_STRIDE)
         store32(dst,rgb,render_shared.OFF_C)
         store32(dst,0,render_shared.OFF_TEX)
         used+=1 first+=1
         if used==cap || first==total {
            if !draw_effect_vertices(buf,used,true) { return false }
            used=0
         }
      }
      cluster+=1
   }
   true
}

fn draw_mesh_group(any group,bool color_clusters=false) bool {
   "Draws a grouped mesh scene, binding per-part textures when present."
   if !is_dict(group) { return false }
   def bool hiz_scope=hiz.group_revision()>0 &&
   (hiz.active_revision()==hiz.group_revision() || hiz.previous_revision()==hiz.group_revision())
   if hiz_scope { _=hiz.begin_group(hiz_group_signature(group,_model_matrix)) }
   defer { if hiz_scope { hiz.end_group() } }
   _draw_lights_revision = int(group.get("scene_lights_revision", 0))
   if to_int(group) != to_int(_active_scene_group) { _scene_cache_group(group) }
   mut force_cpu_anim = _scene_group_force_cpu_anim(group, _active_scene_gpu_ready)
   if _backend == BACKEND_GL && is_dict(group.get("gltf_data", 0)) && (
      bool(group.get("anim_playing", false)) ||
      int(group.get("anim_count", 0)) > 0 ||
      int(group.get("skin_count", 0)) > 0 ||
      int(group.get("morph_target_count", 0)) > 0
   ){
      force_cpu_anim = true
   }
   _active_scene_force_cpu_anim = force_cpu_anim
   mut force_cpu_draw = force_cpu_anim || (_active_scene_has_blend && _gltf_force_cpu_blend_enabled())
   if force_cpu_anim {
      group = _apply_group_gltf_animation(group)
      _active_scene_refresh_cpu_anim(group)
      if _group_rigid_gpu_anim_draw_ready(group) {
         _scene_cache_group(group)
         force_cpu_anim = false
         _active_scene_force_cpu_anim = false
         force_cpu_draw = _active_scene_has_blend && _gltf_force_cpu_blend_enabled()
      }
   }
   def gpu_slab = _active_scene_gpu_slab
   def gpu_part_count = _active_scene_count
   mut gpu_optical_start = _active_scene_optical_start
   mut gpu_blend_start = _active_scene_blend_start
   def group_has_optical = _active_scene_has_optical
   def group_has_blend = _active_scene_has_blend
   mut group_model_baked = _active_scene_model_baked
   mut group_parts_baked = _active_scene_parts_baked
   def group_scene_light_slab = _active_scene_light_slab
   def group_scene_light_count = _active_scene_light_count
   def have_scene_lights = _active_scene_have_lights
   def render_parts_cached = _active_scene_render_parts
   def gpu_parts_cached = _active_scene_gpu_parts
   def editor_hidden=int(group.get("editor_hidden_count",0))>0
   def group_has_edit = _scene_group_edit_active(group)
   if group_has_edit {
      group_model_baked = false
      group_parts_baked = false
   }
   _active_scene_skip_part_cull = editor_hidden || group_has_edit || bool(group.get("anim_playing", false)) || bool(group.get("anim_time_override", false)) || bool(group.get("anim_gpu_rigid_ready", false))
   def group_scene_lights = (have_scene_lights && !group_scene_light_slab) ? group.get("scene_lights", 0) : 0
   if color_clusters && is_list(render_parts_cached) && render_parts_cached.len>0 {
      def bool valid=_mat4_valid(_model_matrix)
      def base=mat4_identity()
      if valid {
         def off=_mat4_data_off(_model_matrix)
         for j in range(16) { base[j+2]=float(_model_matrix[j+off]) }
      }
      _=_scene_draw_epoch_note(base,valid,!force_cpu_anim && group_parts_baked)
      mut int last= -1
      for i in range(render_parts_cached.len) {
         last=_scene_draw_cpu_part(render_parts_cached[i],base,valid,!force_cpu_anim && group_parts_baked,last,i)
      }
      if valid { set_model_matrix(base) }
      _reset_material_state()
      set_unlit(false)
      return true
   }
   if !group.get("parts_moved",false) && _scene_draw_group_gpu(
      gpu_slab,
      gpu_part_count,
      gpu_optical_start,
      gpu_blend_start,
      (editor_hidden || int(group.get("editor_visibility_revision",0))>0) ? 0 : render_parts_cached,
      gpu_parts_cached,
      group_model_baked,
      group_has_optical,
      group_has_blend,
      have_scene_lights,
      group_scene_light_slab,
      group_scene_light_count,
      group_scene_lights,
      force_cpu_draw
   ){ return true }
   def render_parts = render_parts_cached
   if ui_profile.env_truthy_cached("NY_MESH_PIPE_TRACE") {
      ui_profile.print_text("[mesh:group] backend=" + to_str(_backend) +
         " parts=" + to_str(is_list(render_parts) ? render_parts.len : -1) +
         " active_count=" + to_str(_active_scene_count) +
         " gpu_slab=" + to_str(gpu_slab != 0) +
         " gpu_parts=" + to_str(is_list(gpu_parts_cached) ? gpu_parts_cached.len : -1) +
         " force_cpu=" + to_str(force_cpu_draw) +
         " baked=" + to_str(group_parts_baked))
   }
   if !is_list(render_parts) { return false }
   ;; The GPU part count can exceed the available CPU fallback parts.  A
   ;; GPU-only scene has no CPU records to index when GPU submission fails.
   def int render_count = min((_active_scene_count > 0) ? _active_scene_count : len(render_parts), len(render_parts))
   if render_count <= 0 { return false }
   if !group.get("parts_moved",false) && !editor_hidden && !group_has_edit && _scene_draw_group_hybrid(
      group,
      render_parts,
      have_scene_lights,
      group_scene_light_slab,
      group_scene_light_count,
      group_scene_lights
   ){ return true }
   ;; The GL view prepass scales screen radii like the Vulkan scene.params.x.
   if _backend == BACKEND_GL { gl_screen.set_unit_scale(float(group.get("fit_scale", 1.0)) * float(group.get("edit_scale", 1.0))) }
   _scene_draw_group_cpu(
      render_parts,
      render_count,
      force_cpu_anim,
      group_parts_baked,
      group_has_optical,
      group_has_blend,
      have_scene_lights,
      group_scene_light_slab,
      group_scene_light_count,
      group_scene_lights
   )
   true
}

@inline
fn _mat4_data_off(any m) int {
   if !is_list(m) { return -1 }
   def int n = len(m)
   if n >= 18 && int(m.get(0, 0)) == 4 && int(m.get(1, 0)) == 4 { return 2 }
   if n >= 16 { return 0 }
   -1
}

@inline
fn _mat4_valid(any m) bool { _mat4_data_off(m) >= 0 }

fn horizontal_mul_mvp(f64 x, f64 y, f64 z, int row, any m) f64 {
   "Multiplies point [x,y,z,1] by one row of a column-major MVP matrix."
   def off = _mat4_data_off(m)
   if off < 0 { return row == 3 ? 1.0 : 0.0 }
   x * float(m.get(off + row, 0.0)) + y * float(m.get(off + 4 + row, 0.0)) + z * float(m.get(off + 8 + row, 0.0)) + float(m.get(off + 12 + row, 0.0))
}

@inline
fn _scene_bounds_cullable(any min, any max) bool {
   if !is_list(min) || !is_list(max) || min.len < 3 || max.len < 3 { return false }
   def f64 sx = abs(float(max.get(0, 0.0)) - float(min.get(0, 0.0)))
   def f64 sy = abs(float(max.get(1, 0.0)) - float(min.get(1, 0.0)))
   def f64 sz = abs(float(max.get(2, 0.0)) - float(min.get(2, 0.0)))
   (sx + sy + sz) > 0.000001
}

@inline
@jit
fn _is_aabb_visible_xform(list min, list max, list mvp, any model=0) bool {
   if !_mat4_valid(mvp) { return true }
   if !_scene_bounds_cullable(min, max) { return true }
   def mo = _mat4_data_off(mvp)
   def f64 x1 = float(min.get(0, 0.0))
   def f64 y1 = float(min.get(1, 0.0))
   def f64 z1 = float(min.get(2, 0.0))
   def f64 x2 = float(max.get(0, 0.0))
   def f64 y2 = float(max.get(1, 0.0))
   def f64 z2 = float(max.get(2, 0.0))
   def f64 p00 = float(mvp.get(mo + 0, 0.0))
   def f64 p10 = float(mvp.get(mo + 1, 0.0))
   def f64 p20 = float(mvp.get(mo + 2, 0.0))
   def f64 p30 = float(mvp.get(mo + 3, 1.0))
   def f64 p01 = float(mvp.get(mo + 4, 0.0))
   def f64 p11 = float(mvp.get(mo + 5, 0.0))
   def f64 p21 = float(mvp.get(mo + 6, 0.0))
   def f64 p31 = float(mvp.get(mo + 7, 0.0))
   def f64 p02 = float(mvp.get(mo + 8, 0.0))
   def f64 p12 = float(mvp.get(mo + 9, 0.0))
   def f64 p22 = float(mvp.get(mo + 10, 0.0))
   def f64 p32 = float(mvp.get(mo + 11, 0.0))
   def f64 p03 = float(mvp.get(mo + 12, 0.0))
   def f64 p13 = float(mvp.get(mo + 13, 0.0))
   def f64 p23 = float(mvp.get(mo + 14, 0.0))
   def f64 p33 = float(mvp.get(mo + 15, 1.0))
   def use_model = _mat4_valid(model)
   mut f64 m00, f64 m10, f64 m20, f64 m01, f64 m11, f64 m21 = 1.0, 0.0, 0.0, 0.0, 1.0, 0.0
   mut f64 m02, f64 m12, f64 m22, f64 m03, f64 m13, f64 m23 = 0.0, 0.0, 1.0, 0.0, 0.0, 0.0
   if use_model {
      def oo = _mat4_data_off(model)
      m00 = float(model.get(oo + 0, 1.0))
      m10 = float(model.get(oo + 1, 0.0))
      m20 = float(model.get(oo + 2, 0.0))
      m01 = float(model.get(oo + 4, 0.0))
      m11 = float(model.get(oo + 5, 1.0))
      m21 = float(model.get(oo + 6, 0.0))
      m02 = float(model.get(oo + 8, 0.0))
      m12 = float(model.get(oo + 9, 0.0))
      m22 = float(model.get(oo + 10, 1.0))
      m03 = float(model.get(oo + 12, 0.0))
      m13 = float(model.get(oo + 13, 0.0))
      m23 = float(model.get(oo + 14, 0.0))
   }
   def f64 midx = (x1 + x2) * 0.5
   def f64 midy = (y1 + y2) * 0.5
   def f64 midz = (z1 + z2) * 0.5
   def f64 ex = abs(x2 - x1) * 0.5
   def f64 ey = abs(y2 - y1) * 0.5
   def f64 ez = abs(z2 - z1) * 0.5
   mut f64 ax, f64 bx, f64 cx, f64 dx = 0.0, 0.0, 0.0, 0.0
   mut f64 ay, f64 by, f64 cy, f64 dy = 0.0, 0.0, 0.0, 0.0
   mut f64 az, f64 bz, f64 cz, f64 dz = 0.0, 0.0, 0.0, 0.0
   mut f64 aw, f64 bw, f64 cw, f64 dw = 0.0, 0.0, 0.0, 0.0
   if use_model {
      ax = p00*m00 + p01*m10 + p02*m20
      bx = p00*m01 + p01*m11 + p02*m21
      cx = p00*m02 + p01*m12 + p02*m22
      dx = p00*m03 + p01*m13 + p02*m23 + p03
      ay = p10*m00 + p11*m10 + p12*m20
      by = p10*m01 + p11*m11 + p12*m21
      cy = p10*m02 + p11*m12 + p12*m22
      dy = p10*m03 + p11*m13 + p12*m23 + p13
      az = p20*m00 + p21*m10 + p22*m20
      bz = p20*m01 + p21*m11 + p22*m21
      cz = p20*m02 + p21*m12 + p22*m22
      dz = p20*m03 + p21*m13 + p22*m23 + p23
      aw = p30*m00 + p31*m10 + p32*m20
      bw = p30*m01 + p31*m11 + p32*m21
      cw = p30*m02 + p31*m12 + p32*m22
      dw = p30*m03 + p31*m13 + p32*m23 + p33
   } else {
      ax = p00 bx = p01 cx = p02 dx = p03
      ay = p10 by = p11 cy = p12 dy = p13
      az = p20 bz = p21 cz = p22 dz = p23
      aw = p30 bw = p31 cw = p32 dw = p33
   }
   def f64 ccx = ax*midx + bx*midy + cx*midz + dx
   def f64 ccy = ay*midx + by*midy + cy*midz + dy
   def f64 ccz = az*midx + bz*midy + cz*midz + dz
   def f64 ccw = aw*midx + bw*midy + cw*midz + dw
   def f64 eex = abs(ax)*ex + abs(bx)*ey + abs(cx)*ez
   def f64 eey = abs(ay)*ex + abs(by)*ey + abs(cy)*ez
   def f64 eez = abs(az)*ex + abs(bz)*ey + abs(cz)*ez
   def f64 eew = abs(aw)*ex + abs(bw)*ey + abs(cw)*ez
   def f64 eps = 0.0001
   if ccx + ccw + eex + eew < -eps { return false }
   if ccw - ccx + eew + eex < -eps { return false }
   if ccy + ccw + eey + eew < -eps { return false }
   if ccw - ccy + eew + eey < -eps { return false }
   if ccz + eez < -eps { return false }
   if ccw - ccz + eew + eez < -eps { return false }
   true
}

fn _is_aabb_visible_model(any min, any max, any model, any mvp) bool { _is_aabb_visible_xform(min, max, mvp, model) }

fn _scene_part_frustum_visible(any part, any model) bool {
   if !is_dict(part) { return true }
   if _planes_ready {
      if !part.contains("local_bounds") || !_mat4_valid(model) || int(part.get("skin_idx",-1))>=0 ||
      part.get("morphable",false) || part.get("baked_vertices",false) { return true }
      return clusters.intersects(_scene_planes,part.get("local_bounds"),model)
   }
   if !_gltf_frustum_cull_enabled() || !_mat4_valid(_mvp_matrix) || _active_scene_skip_part_cull { return true }
   def bmin = part.get("min", 0)
   def bmax = part.get("max", 0)
   if !_scene_bounds_cullable(bmin, bmax) { return true }
   _is_aabb_visible_model(bmin, bmax, model, _mvp_matrix)
}

fn _scene_effective_part_model(any render_model, any scene_model, bool group_model_baked) any {
   if !_mat4_valid(render_model) { return scene_model }
   if _mat4_valid(scene_model) {
      mat4_mul_into(scene_model, render_model, _scratch_model_mul)
      return _scratch_model_mul
   }
   render_model
}

fn _scene_gpu_part_frame_visible_from_part(any part, any scene_model, bool group_model_baked) bool {
   if is_dict(part) && !part.get("visible", true) { return false }
   if !is_dict(part) { return true }
   if !_gltf_frustum_cull_enabled() || !_mat4_valid(_mvp_matrix) || _active_scene_skip_part_cull { return true }
   def bmin = part.get("min", 0)
   def bmax = part.get("max", 0)
   if !_scene_bounds_cullable(bmin, bmax) { return true }
   def render_model = _model_matrix_to_render_mat(part.get("model", 0))
   def model = _scene_effective_part_model(render_model, scene_model, group_model_baked)
   _is_aabb_visible_model(bmin, bmax, model, _mvp_matrix)
}

fn _scene_gpu_part_frame_visible_from_rec(any rec, any scene_model, bool group_model_baked) bool {
   if is_list(rec) && _list_int_safe(rec, 37, 1) == 0 { return false }
   if !is_list(rec) { return true }
   if !_gltf_frustum_cull_enabled() || !_mat4_valid(_mvp_matrix) || _active_scene_skip_part_cull { return true }
   def bmin = _list_any_safe(rec, 38, 0)
   def bmax = _list_any_safe(rec, 39, 0)
   if !_scene_bounds_cullable(bmin, bmax) { return true }
   def render_model = _model_matrix_to_render_mat(_list_any_safe(rec, 10, 0))
   def model = _scene_effective_part_model(render_model, scene_model, group_model_baked)
   _is_aabb_visible_model(bmin, bmax, model, _mvp_matrix)
}

mut list _vis_mvp_scene = []
mut int _vis_cache_slab = 0
mut int _vis_cache_count = 0
mut int _vis_cache_parts_addr = 0
mut bool _vis_cache_baked = false
mut list _vis_cache_mvp = []
mut list _vis_cache_model = []
mut int _vis_cache_result = 0
mut int _vis_cache_hits = 0
mut int _vis_cache_misses = 0
mut int _vis_miss_reason = 0
mut int _vis_flat_slab = 0
mut int _vis_flat_count = 0
mut int _vis_flat_parts = 0
mut int _vis_flat_result = 0
mut bool _vis_flat_valid = false
mut any _vis_plane_identity = nil
mut ptr _vis_box_buf = 0
mut ptr _vis_box_flags = 0
mut int _vis_box_cap = 0
mut int _vis_box_parts = 0
mut int _vis_box_slab = 0
mut ptr _vis_box_tmp = 0
mut bool _planes_shadow = false
mut int _skin_late_ns = 0
mut int _skin_late_n = 0
mut any _vis_node_scene = nil
mut int _vis_box_count = 0
mut list _vis_box_key = []

fn _vis_box_model_at(bool scene_model,int k) f64 {
   if !scene_model { return (k==0 || k==5 || k==10 || k==15) ? 1.0 : 0.0 }
   def int off=_mat4_data_off(_model_matrix)
   float(_model_matrix.get(off+k,0.0))
}

fn _vis_rec_node_model(any raw_model,bool scene_model) any {
   ;; The record's node model as a render matrix (times the scene model), or
   ;; 0 when it is missing or the identity.
   if !is_list(raw_model) { return 0 }
   mut any rmodel=0
   def int rlen=raw_model.len
   if rlen==18 {
      def m0,m1=raw_model.get(0,0),raw_model.get(1,0)
      if (is_int(m0) || is_float(m0)) && (is_int(m1) || is_float(m1)) && int(m0)==4 && int(m1)==4 { rmodel=raw_model }
      else { rmodel=_model_matrix_to_render_mat(raw_model) }
   } elif rlen==16 { rmodel=_model_matrix_to_render_mat(raw_model) }
   if !_mat4_valid(rmodel) { return 0 }
   def int o=_mat4_data_off(rmodel)
   mut bool ident=true
   mut int k=0
   while k<16 && ident {
      def f64 want=(k==0 || k==5 || k==10 || k==15) ? 1.0 : 0.0
      if float(rmodel.get(o+k,0.0))!=want { ident=false }
      k+=1
   }
   if ident { return 0 }
   if !scene_model { return rmodel }
   if !_mat4_valid(_vis_node_scene) { _vis_node_scene=mat4_identity() }
   mat4_mul_into(_model_matrix,rmodel,_vis_node_scene)
   _vis_node_scene
}

fn _vis_box_union(ptr a,ptr b) {
   ;; Grow box a (center, half extents as six f64) to hold box b.
   mut int k=0
   while k<3 {
      def f64 alo=load64_f64(a,k*8)-load64_f64(a,24+k*8)
      def f64 ahi=load64_f64(a,k*8)+load64_f64(a,24+k*8)
      def f64 blo=load64_f64(b,k*8)-load64_f64(b,24+k*8)
      def f64 bhi=load64_f64(b,k*8)+load64_f64(b,24+k*8)
      def f64 lo=alo<blo ? alo : blo
      def f64 hi=ahi>bhi ? ahi : bhi
      store64_f64(a,(lo+hi)*0.5,k*8)
      store64_f64(a,(hi-lo)*0.5,24+k*8)
      k+=1
   }
}

fn _vis_plane_boxes(ptr slab_ptr,any gpu_parts,int count) ptr {
   ;; World boxes of the static GPU parts, rebuilt only when the part list or
   ;; the scene model changes. Flags: 1 test, 2 always drawn (no usable
   ;; bounds), 4 hidden. One build per
   ;; scene, then a plane test per part per pass.
   def bool scene_model=_mat4_valid(_model_matrix)
   def int parts_addr=int(__ffi_untag_ptr(gpu_parts))
   mut bool ok=_vis_box_buf && parts_addr==_vis_box_parts && int(slab_ptr)==_vis_box_slab && count==_vis_box_count && _vis_box_key.len==16
   if ok {
      mut int k=0
      while k<16 && ok {
         if _vis_box_model_at(scene_model,k)!=float(_vis_box_key[k]) { ok=false }
         k+=1
      }
   }
   if ok { return _vis_box_buf }
   if count>_vis_box_cap {
      if _vis_box_buf { free(_vis_box_buf) }
      if _vis_box_flags { free(_vis_box_flags) }
      _vis_box_buf=zalloc(count*48)
      _vis_box_flags=zalloc(count)
      _vis_box_cap=_vis_box_buf && _vis_box_flags ? count : 0
      if !_vis_box_cap { _vis_box_buf=0 _vis_box_flags=0 return 0 }
   }
   if !_mat4_valid(_vis_plane_identity) { _vis_plane_identity=mat4_identity() }
   if !_vis_box_tmp { _vis_box_tmp=zalloc(48) }
   mut i=0
   while i<count {
      def rec=gpu_parts.get(i,0)
      mut int flag=2
      ;; An instanced record (36) draws every copy of its mesh from one
      ;; record; its box covers one copy, so it is never culled here. A
      ;; hidden record (37) is read once, as the flat cache below does.
      if is_list(rec) && rec.len>37 && int(rec.get(37,1))==0 { flag=4 }
      elif is_list(rec) && rec.len>39 && int(rec.get(36,0))==0 {
         def bmin=rec.get(38,0)
         def bmax=rec.get(39,0)
         if is_list(bmin) && is_list(bmax) && bmin.len>=3 && bmax.len>=3 {
            ;; Records disagree on the bounds' space: merged and baked parts
            ;; hold a world box, instanced ones a local box under the node
            ;; model (10). Keep the union of both readings, so neither culls
            ;; a part the other would draw.
            def any pm=scene_model ? _model_matrix : _vis_plane_identity
            def ptr out=_vis_box_buf+i*48
            if clusters.world_box([bmin,bmax],pm,out) {
               flag=1
               def any nm=_vis_rec_node_model(rec.get(10,0),scene_model)
               if _mat4_valid(nm) && _vis_box_tmp && clusters.world_box([bmin,bmax],nm,_vis_box_tmp) { _vis_box_union(out,_vis_box_tmp) }
            }
         }
      }
      store8(_vis_box_flags,flag,i)
      i+=1
   }
   mut list key=[]
   mut int k2=0
   while k2<16 {
      key.append(_vis_box_model_at(scene_model,k2))
      k2+=1
   }
   _vis_box_key=key
   _vis_box_parts=parts_addr
   _vis_box_slab=int(slab_ptr)
   _vis_box_count=count
   _vis_box_buf
}

fn _scene_update_gpu_visibility_slab(ptr slab_ptr, int count, any render_parts, any gpu_parts, bool group_model_baked) int {
   if !slab_ptr || count <= 0 { return 0 }
   def rec_stride = lib_vkr.CULL_PART_STRIDE
   def vis_off = lib_vkr.CULL_PART_VIS_OFF
   def have_render_parts = is_list(render_parts) && render_parts.len >= count
   def have_gpu_parts = is_list(gpu_parts) && gpu_parts.len >= count
   if !have_render_parts && !have_gpu_parts {
      mut vi = 0
      while vi < count {
         store32(slab_ptr + vi * rec_stride, 1, vis_off)
         vi += 1
      }
      return count
   }
   def frustum_on = _gltf_frustum_cull_enabled() && _mat4_valid(_mvp_matrix) && !_active_scene_skip_part_cull
   if have_gpu_parts && !have_render_parts && !frustum_on && _planes_ready && !_active_scene_skip_part_cull && _slab_plane_cull_enabled() {
      ;; Views set through set_view_proj (the engine camera and every shadow
      ;; cascade) carry their own planes but no _mvp_matrix, so the test below
      ;; would keep all parts. Cull against the planes of the current pass:
      ;; each cascade then draws only the parts inside its own slice. The
      ;; renderer keys its indirect slices on these bits, so passes of one
      ;; frame keep their own.
      def ptr boxes=_vis_plane_boxes(slab_ptr,gpu_parts,count)
      if !boxes { return count }
      def int pcount=clusters.cull_boxes(_scene_planes,boxes,_vis_box_flags,count,slab_ptr,rec_stride,vis_off)-
      (_planes_shadow ? rooms.cast(boxes,_vis_box_flags,count,slab_ptr,rec_stride,vis_off) : rooms.cull(boxes,_vis_box_flags,count,slab_ptr,rec_stride,vis_off))
      ;; The slab now holds this pass's bits: neither cache may answer for it.
      _vis_flat_valid=false
      _vis_cache_slab=0
      return pcount
   }
   if have_gpu_parts && !have_render_parts {
      if !frustum_on {
         def ptr flat_parts_ptr = __ffi_untag_ptr(gpu_parts)
         if _vis_flat_valid && int(slab_ptr) == _vis_flat_slab && count == _vis_flat_count && int(flat_parts_ptr) == _vis_flat_parts {
            _vis_cache_hits += 1
            return _vis_flat_result
         }
         _vis_cache_misses += 1
         _vis_miss_reason = 8
         mut gi = 0
         mut gvis = 0
         while gi < count {
            def rec = gpu_parts.get(gi, 0)
            mut vis = true
            if is_list(rec) && rec.len > 37 { vis = int(rec.get(37, 1)) != 0 }
            store32(slab_ptr + gi * rec_stride, vis ? 1 : 0, vis_off)
            if vis { gvis += 1 }
            gi += 1
         }
         _vis_flat_slab = int(slab_ptr)
         _vis_flat_count = count
         _vis_flat_parts = int(flat_parts_ptr)
         _vis_flat_result = gvis
         _vis_flat_valid = true
         return gvis
      }
      def ptr cache_parts_ptr = __ffi_untag_ptr(gpu_parts)
      mut bool vis_cache_ok = int(slab_ptr) == _vis_cache_slab && _vis_cache_count == count &&
      int(cache_parts_ptr) == _vis_cache_parts_addr && _vis_cache_baked == group_model_baked &&
      is_list(_vis_cache_mvp) && _vis_cache_mvp.len == 16 && is_list(_vis_cache_model) && _vis_cache_model.len == 16
      if vis_cache_ok {
         def moff = _mat4_data_off(_mvp_matrix)
         mut ck = 0
         while ck < 16 && vis_cache_ok {
            if float(_mvp_matrix.get(moff + ck, 0.0)) != float(_vis_cache_mvp.get(ck, 0.0)) { vis_cache_ok = false }
            ck += 1
         }
         if vis_cache_ok {
            if _mat4_valid(_model_matrix) {
               def soff = _mat4_data_off(_model_matrix)
               ck = 0
               while ck < 16 && vis_cache_ok {
                  if float(_model_matrix.get(soff + ck, 0.0)) != float(_vis_cache_model.get(ck, 0.0)) { vis_cache_ok = false }
                  ck += 1
               }
            } else {
               ck = 0
               while ck < 16 && vis_cache_ok {
                  def iv = (ck == 0 || ck == 5 || ck == 10 || ck == 15) ? 1.0 : 0.0
                  if float(_vis_cache_model.get(ck, 0.0)) != iv { vis_cache_ok = false }
                  ck += 1
               }
            }
         }
      }
      if vis_cache_ok {
         _vis_cache_hits += 1
         return _vis_cache_result
      }
      _vis_cache_misses += 1
      if int(slab_ptr) != _vis_cache_slab { _vis_miss_reason = 1 }
      elif _vis_cache_count != count { _vis_miss_reason = 2 }
      elif int(cache_parts_ptr) != _vis_cache_parts_addr { _vis_miss_reason = 3 }
      elif _vis_cache_baked != group_model_baked { _vis_miss_reason = 4 }
      elif !(is_list(_vis_cache_mvp) && _vis_cache_mvp.len == 16) { _vis_miss_reason = 5 }
      else {
         def moffd = _mat4_data_off(_mvp_matrix)
         mut dk = 0
         mut mv_ok = true
         while dk < 16 && mv_ok {
            if float(_mvp_matrix.get(moffd + dk, 0.0)) != float(_vis_cache_mvp.get(dk, 0.0)) { mv_ok = false }
            dk += 1
         }
         if !mv_ok { _vis_miss_reason = 6 }
         else { _vis_miss_reason = 7 }
      }
      mut any vis_mvp = _mvp_matrix
      if _mat4_valid(_model_matrix) {
         if !is_list(_vis_mvp_scene) || _vis_mvp_scene.len != 18 { _vis_mvp_scene = mat4_identity() }
         mat4_mul_into(_mvp_matrix, _model_matrix, _vis_mvp_scene)
         vis_mvp = _vis_mvp_scene
      }
      mut gcount = 0
      mut i = 0
      while i < count {
         def rec = gpu_parts.get(i, 0)
         mut vis = true
         if is_list(rec) && rec.len > 37 {
            if int(rec.get(37, 1)) == 0 { vis = false }
            elif rec.len > 39 {
               def bmin = rec.get(38, 0)
               def bmax = rec.get(39, 0)
               if is_list(bmin) && is_list(bmax) && bmin.len >= 3 && bmax.len >= 3 {
                  def raw_model = rec.get(10, 0)
                  mut rmodel = 0
                  if is_list(raw_model) {
                     def rlen = raw_model.len
                     if rlen == 18 {
                        def m0, m1 = raw_model.get(0, 0), raw_model.get(1, 0)
                        if (is_int(m0) || is_float(m0)) && (is_int(m1) || is_float(m1)) && int(m0) == 4 && int(m1) == 4 { rmodel = raw_model }
                        else { rmodel = _model_matrix_to_render_mat(raw_model) }
                     } elif rlen == 16 { rmodel = _model_matrix_to_render_mat(raw_model) }
                  }
                  vis = _is_aabb_visible_xform(bmin, bmax, vis_mvp, rmodel)
               }
            }
         }
         store32(slab_ptr + i * rec_stride, vis ? 1 : 0, vis_off)
         if vis { gcount += 1 }
         i += 1
      }
      if !is_list(_vis_cache_mvp) || _vis_cache_mvp.len != 16 { _vis_cache_mvp = [0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0] }
      if !is_list(_vis_cache_model) || _vis_cache_model.len != 16 { _vis_cache_model = [0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0] }
      def cmo = _mat4_data_off(_mvp_matrix)
      mut ci = 0
      while ci < 16 {
         _vis_cache_mvp[ci] = float(_mvp_matrix.get(cmo + ci, 0.0))
         if _mat4_valid(_model_matrix) {
            _vis_cache_model[ci] = float(_model_matrix.get(_mat4_data_off(_model_matrix) + ci, 0.0))
         } else {
            _vis_cache_model[ci] = (ci == 0 || ci == 5 || ci == 10 || ci == 15) ? 1.0 : 0.0
         }
         ci += 1
      }
      _vis_cache_slab = int(slab_ptr)
      _vis_cache_count = count
      _vis_cache_parts_addr = int(cache_parts_ptr)
      _vis_cache_baked = group_model_baked
      _vis_cache_result = gcount
      return gcount
   }
   if count <= 2 || !frustum_on {
      mut visible_count_fast = 0
      mut fi = 0
      while fi < count {
         mut visible_fast = true
         if have_render_parts {
            def part = render_parts[fi]
            if is_dict(part) { visible_fast = part.get("visible", true) }
         } else {
            def rec = gpu_parts[fi]
            if is_list(rec) { visible_fast = _list_int_safe(rec, 37, 1) != 0 }
         }
         store32(slab_ptr + fi * rec_stride, visible_fast ? 1 : 0, vis_off)
         if visible_fast { visible_count_fast += 1 }
         fi += 1
      }
      return visible_count_fast
   }
   def scene_model = _mat4_valid(_model_matrix) ? _model_matrix : _scratch_ident
   mut visible_count = 0
   mut i = 0
   while i < count {
      mut visible = true
      if have_render_parts { visible = _scene_gpu_part_frame_visible_from_part(render_parts[i], scene_model, group_model_baked) } else { visible = _scene_gpu_part_frame_visible_from_rec(gpu_parts[i], scene_model, group_model_baked) }
      store32(slab_ptr + i * rec_stride, visible ? 1 : 0, vis_off)
      if visible { visible_count += 1 }
      i += 1
   }
   visible_count
}

fn set_wireframe(bool enabled) bool {
   "Enables or disables wireframe rendering mode(where supported)."
   if _backend == BACKEND_VK { lib_vkr.set_wireframe(enabled) }
   elif _backend == BACKEND_GL {
      lib_glr.set_wireframe(enabled)
   }
   true
}

#main {
   assert(color_pack(1.0, 0.0, 0.0, 1.0) != color_pack(0.0, 1.0, 0.0, 1.0), "render color pack")
   assert(BACKEND_NONE == 0 && BACKEND_MOCK == 3, "render backend constants")
   def glyph_off = malloc(render_shared.GLYPH_STRIDE)
   if !glyph_off { panic("fast glyph test allocation") }
   store32(glyph_off, 0xffffffff, render_shared.GLYPH_TEX)
   assert(_fast_glyph_texture_id(glyph_off) == -1, "fast glyph unavailable texture sentinel")
   store32(glyph_off, 17, render_shared.GLYPH_TEX)
   assert(_fast_glyph_texture_id(glyph_off) == 17, "fast glyph texture id")
   free(glyph_off)
   print("✓ core.os.render self-test passed")
}
