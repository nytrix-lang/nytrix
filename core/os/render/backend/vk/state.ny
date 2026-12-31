;; Keywords: render vulkan gpu state os ui
;; Shared Vulkan renderer state for frames, resources, debug counters, and cached handles.
;; References:
;; - core.os.render.backend.vk
;; - core.os.render
;; - core.os.render.viewer.graphics.geometry.matrix
module core.os.render.backend.vk.state(set_window_ref, window_ref, _frame_draw_calls, _total_draw_calls, _static_vbo_ptr, _static_off_ptr, VERTEX_STRIDE, _VKR_VERT_STRIDE, _VKR_OFF_X, _VKR_OFF_Y, _VKR_OFF_Z, _VKR_OFF_U, _VKR_OFF_V, _VKR_OFF_C, _VKR_OFF_TEX, _VKR_OFF_NX, _VKR_OFF_NY, _VKR_OFF_NZ, _VKR_OFF_TX, _VKR_OFF_TY, _VKR_OFF_TZ, _VKR_OFF_TW, _VKR_OFF_U2, _VKR_OFF_V2, _VKR_GLYPH_STRIDE, _VKR_G_ADV, _VKR_G_XOFF, _VKR_G_YOFF, _VKR_G_BW, _VKR_G_BH, _VKR_G_U1, _VKR_G_V1, _VKR_G_U2, _VKR_G_V2, _VKR_G_TEX, _VKR_G_PRESENT, _VKR_G_IS_COLOR, _scratch_model_saved_a, _scratch_model_saved_b, _scratch_model_mul, _scratch_model_conv, _snapshot_model_matrix, _cfg_vsync, _cfg_filter, _cfg_vert_spv, _cfg_frag_spv, _cfg_msaa, _debug_gfx_enabled, _instance, _physical_device, _device, _graphics_queue, _present_queue, _graphics_family_index, _present_family_index, _surface, _surface_handle, _swapchain, _swapchain_image_count, _swapchain_images, _swapchain_image_views, _swapchain_format, _swapchain_extent_w, _swapchain_extent_h, _render_pass, _framebuffers, _depth_image, _depth_memory, _depth_view, _msaa_color_image, _msaa_color_memory, _msaa_color_view, _command_pool, _command_buffers, _descriptor_set_layout, _pipeline_layout, _pipeline, _nocull_pipeline, _unlit_pipeline, _unlit_nocull_pipeline, _line_pipeline, _sdf_line_pipeline, _point_pipeline, _wire_pipeline, _circle_pipeline, _ring_pipeline, _rounded_rect_pipeline, _lcd_attenuate_pipeline, _lcd_ink_pipeline, _flip_pipeline, _flip_unlit_pipeline, _skybox_pipeline, _meadow_pipeline, _meadow_water_pipeline, _meadow_p2, _meadow_p4, _meadow_p5, _meadow_p6, _meadow_p7, _meadow_p8, _meadow_p9, _meadow_p10, _skybox_ds_cache, _skybox_ds_tex_id, _mesh_opaque_pipeline, _mesh_opaque_nocull_pipeline, _mesh_opaque_nocull_flip_pipeline, _mesh_opaque_unlit_pipeline, _block_fade_pipeline, _block_veil_pipeline, _block_grass_pipeline, _block_tree_pipeline, _mesh_opaque_unlit_nocull_pipeline, _mesh_opaque_unlit_nocull_flip_pipeline, _mesh_alpha_pipeline, _mesh_alpha_nocull_pipeline, _mesh_alpha_nocull_flip_pipeline, _mesh_alpha_unlit_pipeline, _mesh_alpha_unlit_nocull_pipeline, _mesh_alpha_unlit_nocull_flip_pipeline, _mesh_alpha_flip_pipeline, _mesh_alpha_unlit_flip_pipeline, _mesh_fast_opaque_pipeline, _mesh_fast_opaque_nocull_pipeline, _mesh_fast_opaque_flip_pipeline, _mesh_fast_opaque_nocull_flip_pipeline, _mesh_fast_env_opaque_pipeline, _mesh_fast_env_opaque_nocull_pipeline, _mesh_fast_env_opaque_flip_pipeline, _mesh_fast_env_opaque_nocull_flip_pipeline, _vert_module, _frag_module, _frag_fast_module, _frag_fast_env_module, _is_wireframe, _descriptor_set_layout_ubo, _bindless_enabled, _bda_enabled, _bindless_ds, _ubo_enabled, _vertex_capacity, _current_frame_vertex_offset, _vertex_buffer, _vertex_buffer_raw, _vertex_memory, _vertex_map, _local_vertex_map, _vertex_offset, _last_flush_offset, _vertex_limit_hit, _dynamic_vbo_bound, _staging_buffer, _staging_memory, _staging_map, _staging_capacity, _static_mega_buffer, _static_mega_memory, _static_mega_capacity, _static_mega_used, _static_mega_index_buffer, _static_mega_index_memory, _static_mega_index_capacity, _static_mega_index_used, _ubo_buffer, _ubo_memory, _ubo_map, _ubo_staging, _ubo_map_size, _ubo_stride, _ubo_descriptor_sets, _default_texture, _default_normal_texture, _default_black_texture, _default_sampler, _nearest_sampler, _linear_sampler, _sampler_cache, _descriptor_pool, _textures, _texture_ds_cache, _material_ds_cache, _texture_fmt_cache, _free_texture_ids, _bindless_overflow_warned, _current_texture_id, _current_tex_index, _batch_texture_id, _batch_tex_index, _current_is_unlit, _last_is_unlit, _current_vc_mode, _last_vc_mode, _current_double_sided_lighting, _image_available_semaphores, _render_finished_semaphores, _in_flight_fences, _sem_avail_slab, _sem_finish_slab, _fences_slab, _cmd_bufs_slab, _ubo_ds_slab, _framebuffers_slab, _current_frame, _current_frame_cb, _current_frame_ubo_ds, _image_index, _total_frames, _pc_buffer, _pc_buffer_custom, _use_custom_pc, _current_mvp, _current_model, _frame_open, _window_ref, _upload_cb, _upload_alloc, _upload_bi, _upload_bar1, _upload_bar2, _upload_region, _upload_si, _upload_cb_arr, _upload_cb_ptr, _flush_off, _flush_buf, _last_bound_tex_id, _last_bound_ds, _last_bound_ubo_ds, _target_pipeline, _last_bound_pipe, _pc_dirty, _last_is_mask, _clear_ca, _clear_rect, _upload_fence, _upload_fence_ptr, _quad_template, _flush_reason, _flush_total, _flush_reason_tex, _flush_reason_pipe, _flush_reason_static, _flush_reason_special, _flush_reason_vertex_full, _pipeline_bind_count, _descriptor_bind_count, _prim_rect_quads, _prim_outline_quads, _prim_line_quads, _prim_raw_lines, _prim_raw_points, _prim_text_calls, _prim_text_glyphs, _last_prim_rect_quads, _last_prim_outline_quads, _last_prim_line_quads, _last_prim_raw_lines, _last_prim_raw_points, _last_prim_text_calls, _last_prim_text_glyphs, _frame_dynamic_draw_calls, _frame_static_draw_calls, _frame_indexed_draw_calls, _last_frame_draw_calls, _last_frame_dynamic_draw_calls, _last_frame_static_draw_calls, _last_frame_indexed_draw_calls, _frame_static_submitted_vertices, _last_static_submitted_vertices, record_draw_call, record_triangles, _last_triangles, record_static_vertices, reset_frame_draw_stats, publish_frame_draw_stats, _last_flush_total, _last_pipeline_bind_count, _last_descriptor_bind_count, _last_submitted_vertices, _frame_begin_cpu_us, _frame_end_cpu_us, _frame_flush_cpu_us, _frame_sync_pc_cpu_us, _last_frame_begin_cpu_us, _last_frame_end_cpu_us, _last_frame_flush_cpu_us, _last_frame_sync_pc_cpu_us, _last_static_vbo, _last_static_vbo_off, _last_static_ibuf, _last_static_ibuf_off, _last_static_ibuf_type, _last_line_width, _upload_slab, _mat_slab, _frame_slab, _svbo_slab, _scene_capture_slab, _scene_capture_src_bar, _scene_capture_dst_bar, _scene_capture_copy_region, _readback_slab, _readback_ai, _readback_cb_p, _readback_bi, _readback_barrier, _readback_region, _readback_s_info, _capture_request, _capture_ready, _capture_pixels, _capture_w, _capture_h, _ptr_fence, _ptr_img_idx, _ptr_bi, _ptr_clear, _ptr_ri, _ptr_vp, _ptr_sci, _ptr_dsl, _ptr_ds, _ptr_sub, _ptr_wait_sems, _ptr_sig_sems, _ptr_stages, _clear_r, _clear_g, _clear_b, _clear_a, MAX_FRAMES_IN_FLIGHT, MAX_TEXTURES, _UBO_SIZE, _SCENE_LIGHT_MAX, _SCENE_LIGHT_UBO_SIZE, _fps_last_time, _fps_count, _fps_curr, _swapchain_recreate_pending, _swapchain_recreate_force, _pending_resize_w, _pending_resize_h, _frame_time_sec, _mvp_dirty, _model_dirty, _blit_tex_id, _current_window_flags, _cam_pos_x, _cam_pos_y, _cam_pos_z, _current_env_tex_id, _current_env_spec_tex_id, _last_metallic, _last_roughness, _current_metallic, _current_roughness, _current_base_color_u32, _current_metallic_roughness_u32, _current_emissive_u32, _current_emissive_tex_id, _current_emissive_uv_set, _current_base_tex_id, _current_normal_tex_id, _current_alpha_u32, _current_occlusion_tex_id, _current_occlusion_uv_set, _current_ext2_tex_word, _current_base_uv_xf0, _current_base_uv_xf1, _current_normal_uv_xf0, _current_normal_uv_xf1, _current_mr_uv_xf0, _current_mr_uv_xf1, _current_occlusion_uv_xf0, _current_occlusion_uv_xf1, _current_emissive_uv_xf0, _current_emissive_uv_xf1, _current_bsdf0_u32, _current_bsdf1_u32, _current_bsdf2_u32, _current_bsdf3_u32, _current_bsdf4_u32, _current_bsdf5_u32, _scene_light_count, _scene_light0_pos_type, _scene_light0_color_range, _scene_light0_dir_outer, _scene_light1_pos_type, _scene_light1_color_range, _scene_light1_dir_outer, _scene_lights_dirty, _scene_light_slab_src, _scene_light_slab_src_count, _scene_light_slab_revision, _scene_light_ubo_slab, _set_vertex_offset, _advance_vertex_offset, _model_matrix, _scratch_ident, _peel_draw_word, _peel_flip_pipeline, _multi_draw_indirect)
use core
use core.os.render.viewer.graphics.geometry.matrix

fn _state_alloc(any size) ptr {
   def p = zalloc(size)
   if !p { panic("vulkan state allocation failed") }
   p
}

;; Independent of the per-material draw mask, which scene buckets reset.
mut int _peel_draw_word = 0
mut ?handle _peel_flip_pipeline = 0
mut bool _multi_draw_indirect = false
mut _frame_draw_calls = 0
mut _total_draw_calls = 0
mut _current_window_flags = 0
mut ?ptr _static_vbo_ptr = 0
mut ?ptr _static_off_ptr = 0
def VERTEX_STRIDE = 64
def _VKR_VERT_STRIDE = 64
def _VKR_OFF_X = 0
def _VKR_OFF_Y = 4
def _VKR_OFF_Z = 8
def _VKR_OFF_U = 12
def _VKR_OFF_V = 16
def _VKR_OFF_C = 20
def _VKR_OFF_NX = 24
def _VKR_OFF_NY = 28
def _VKR_OFF_NZ = 32
def _VKR_OFF_TX = 36
def _VKR_OFF_TY = 40
def _VKR_OFF_TZ = 44
def _VKR_OFF_TW = 48
def _VKR_OFF_U2 = 52
def _VKR_OFF_V2 = 56
def _VKR_OFF_TEX = 60
def _VKR_GLYPH_STRIDE = 48
def _VKR_G_ADV = 0
def _VKR_G_XOFF = 4
def _VKR_G_YOFF = 8
def _VKR_G_BW = 12
def _VKR_G_BH = 16
def _VKR_G_U1 = 20
def _VKR_G_V1 = 24
def _VKR_G_U2 = 28
def _VKR_G_V2 = 32
def _VKR_G_TEX = 36
def _VKR_G_PRESENT = 40
def _VKR_G_IS_COLOR = 44
def MAX_TEXTURES = 4096
def MAX_FRAMES_IN_FLIGHT = 4
def _SCENE_LIGHT_MAX = 128

;; SceneBlock std140: 8 lights x 3 vec4, 160 bytes of lighting parameters
;; (including shadowOptions), then the 80-byte voxel matrix/atlas and
;; 160-byte cascade matrices/splits/atlas tails, then the Forward+ header,
;; bounds, global mask, 120 additional lights and 512 cluster masks.
;; Keep allocation, descriptor range and all copies on the same contract.
def _SCENE_LIGHT_UBO_SIZE = 8 * 48 + 160 + 80 + 160 + 64 + 120 * 48 + 512 * 16 + 96
def _UBO_SIZE = _SCENE_LIGHT_UBO_SIZE
mut ?handle _descriptor_set_layout_ubo = 0
mut _bindless_enabled = true
mut _bda_enabled = false
mut ?handle _bindless_ds = 0
mut _ubo_enabled = false
mut ?handle _ubo_buffer = 0
mut ?handle _ubo_memory = 0
mut ?ptr _ubo_map = 0
mut ?ptr _ubo_staging = 0
mut _ubo_map_size = 0
mut _ubo_stride = _UBO_SIZE
mut _ubo_descriptor_sets = []
mut ?handle _last_bound_ubo_ds = 0
mut _cfg_vsync = false
mut _cfg_filter = 0
mut _cfg_vert_spv = ""
mut _cfg_frag_spv = ""
mut _cfg_msaa = 4
mut _debug_gfx_enabled = false
mut ?handle _instance = 0
mut ?handle _physical_device = 0
mut ?handle _device = 0
mut ?handle _graphics_queue = 0
mut ?handle _present_queue = 0
mut _graphics_family_index = 0
mut _present_family_index = 0
mut ?ptr _surface = 0
mut ?handle _surface_handle = 0
mut ?handle _swapchain = 0
mut _swapchain_image_count = 0
mut _swapchain_images = []
mut _swapchain_image_views = []
mut _swapchain_format = 0
mut _swapchain_extent_w = 0
mut _swapchain_extent_h = 0
mut ?handle _render_pass = 0
mut _framebuffers = []
mut ?handle _depth_image = 0
mut ?handle _depth_memory = 0
mut ?handle _depth_view = 0
mut ?handle _msaa_color_image = 0
mut ?handle _msaa_color_memory = 0
mut ?handle _msaa_color_view = 0
mut ?handle _command_pool = 0
mut _command_buffers = []
mut ?handle _descriptor_set_layout = 0
mut ?handle _pipeline_layout = 0
mut ?handle _pipeline = 0
mut ?handle _nocull_pipeline = 0
mut ?handle _unlit_pipeline = 0
mut ?handle _unlit_nocull_pipeline = 0
mut ?handle _mesh_opaque_pipeline = 0
mut ?handle _mesh_opaque_nocull_pipeline = 0
mut ?handle _mesh_opaque_nocull_flip_pipeline = 0
mut ?handle _mesh_opaque_unlit_pipeline = 0
mut ?handle _block_fade_pipeline = 0
mut ?handle _block_veil_pipeline = 0
mut ?handle _block_grass_pipeline = 0
mut ?handle _block_tree_pipeline = 0
mut ?handle _mesh_opaque_unlit_nocull_pipeline = 0
mut ?handle _mesh_opaque_unlit_nocull_flip_pipeline = 0
mut ?handle _mesh_alpha_pipeline = 0
mut ?handle _mesh_alpha_nocull_pipeline = 0
mut ?handle _mesh_alpha_nocull_flip_pipeline = 0
mut ?handle _mesh_alpha_unlit_pipeline = 0
mut ?handle _mesh_alpha_unlit_nocull_pipeline = 0
mut ?handle _mesh_alpha_unlit_nocull_flip_pipeline = 0
mut ?handle _mesh_alpha_flip_pipeline = 0
mut ?handle _mesh_alpha_unlit_flip_pipeline = 0
mut ?handle _mesh_fast_opaque_pipeline = 0
mut ?handle _mesh_fast_opaque_nocull_pipeline = 0
mut ?handle _mesh_fast_opaque_flip_pipeline = 0
mut ?handle _mesh_fast_opaque_nocull_flip_pipeline = 0
mut ?handle _mesh_fast_env_opaque_pipeline = 0
mut ?handle _mesh_fast_env_opaque_nocull_pipeline = 0
mut ?handle _mesh_fast_env_opaque_flip_pipeline = 0
mut ?handle _mesh_fast_env_opaque_nocull_flip_pipeline = 0
mut ?handle _flip_pipeline = 0
mut ?handle _flip_unlit_pipeline = 0
mut ?handle _line_pipeline = 0
mut ?handle _sdf_line_pipeline = 0
mut ?handle _point_pipeline = 0
mut ?handle _wire_pipeline = 0
mut ?handle _circle_pipeline = 0
mut ?handle _ring_pipeline = 0
mut ?handle _rounded_rect_pipeline = 0
mut ?handle _lcd_attenuate_pipeline = 0
mut ?handle _lcd_ink_pipeline = 0
mut ?handle _skybox_pipeline = 0
mut ?handle _meadow_pipeline = 0
mut ?handle _meadow_water_pipeline = 0
mut ?handle _meadow_p2 = 0
mut ?handle _meadow_p4 = 0
mut ?handle _meadow_p5 = 0
mut ?handle _meadow_p6 = 0
mut ?handle _meadow_p7 = 0
mut ?handle _meadow_p8 = 0
mut ?handle _meadow_p9 = 0
mut ?handle _meadow_p10 = 0
mut ?handle _skybox_ds_cache = 0
mut _skybox_ds_tex_id = -1
mut ?handle _vert_module = 0
mut ?handle _frag_module = 0
mut ?handle _frag_fast_module = 0
mut ?handle _frag_fast_env_module = 0
mut _is_wireframe = false
mut _vertex_capacity = 67108864
mut _current_frame_vertex_offset = 0
mut ?handle _vertex_buffer = 0
mut ?ptr _vertex_buffer_raw = 0
mut ?handle _vertex_memory = 0
mut ?ptr _vertex_map = 0
mut ?ptr _local_vertex_map = 0
mut _vertex_offset = 0
mut _last_flush_offset = 0
mut _vertex_limit_hit = false
mut _dynamic_vbo_bound = false
mut ?handle _staging_buffer = 0
mut ?handle _staging_memory = 0
mut ?ptr _staging_map = 0
mut _staging_capacity = 134217728
mut bool _capture_request = false
mut bool _capture_ready = false
mut ?ptr _capture_pixels = 0
mut int _capture_w = 0
mut int _capture_h = 0
mut ?handle _static_mega_buffer = 0
mut ?handle _static_mega_memory = 0
mut _static_mega_capacity = 134217728
mut _static_mega_used = 0
mut ?handle _static_mega_index_buffer = 0
mut ?handle _static_mega_index_memory = 0
mut _static_mega_index_capacity = 67108864
mut _static_mega_index_used = 0
mut _default_texture = 0
mut _default_normal_texture = 0
mut _default_black_texture = 0
mut ?handle _default_sampler = 0
mut ?handle _nearest_sampler = 0
mut ?handle _linear_sampler = 0
mut _sampler_cache = dict(16)
mut ?handle _descriptor_pool = 0
mut _textures = []
mut _texture_ds_cache = []
mut _material_ds_cache = dict(64)
mut ?ptr _texture_fmt_cache = 0
mut _free_texture_ids = []
mut _bindless_overflow_warned = false
mut _current_texture_id = -1
mut _current_tex_index = 0
mut _batch_texture_id = -1
mut _batch_tex_index = 0
mut _current_is_unlit = 0
mut _last_is_unlit = 0
mut _current_vc_mode = 0
mut _last_vc_mode = 0
mut _current_double_sided_lighting = 0
mut _current_base_color = [1.0, 1.0, 1.0, 1.0]
mut _current_base_tex_id = -1
mut _current_normal_tex_id = -1
mut _current_alpha_u32 = 0
mut _current_occlusion_tex_id = -1
mut _current_occlusion_uv_set = 0
mut _current_base_uv_xf0 = 0
mut _current_base_uv_xf1 = 0
mut _current_normal_uv_xf0 = 0
mut _current_normal_uv_xf1 = 0
mut _current_mr_uv_xf0 = 0
mut _current_mr_uv_xf1 = 0
mut _current_occlusion_uv_xf0 = 0
mut _current_occlusion_uv_xf1 = 0
mut _current_emissive_uv_xf0 = 0
mut _current_emissive_uv_xf1 = 0
mut _current_bsdf0_u32 = 0
mut _current_bsdf1_u32 = 0
mut _current_bsdf2_u32 = 0
mut _current_bsdf3_u32 = 0
mut _current_bsdf4_u32 = 0
mut _current_bsdf5_u32 = 0
mut _scene_light_count = 0
mut _scene_light0_pos_type = [0.0, 0.0, 0.0, 0.0]
mut _scene_light0_color_range = [0.0, 0.0, 0.0, 0.0]
mut _scene_light0_dir_outer = [0.0, 0.0, -1.0, 0.0]
mut _scene_light1_pos_type = [0.0, 0.0, 0.0, 0.0]
mut _scene_light1_color_range = [0.0, 0.0, 0.0, 0.0]
mut _scene_light1_dir_outer = [0.0, 0.0, -1.0, 0.0]
mut _scene_lights_dirty = true
mut _scene_light_slab_src = 0
mut _scene_light_slab_src_count = -1
mut _scene_light_slab_revision = 0
mut _scene_light_ubo_slab = _state_alloc(_SCENE_LIGHT_UBO_SIZE)
mut _last_metallic = -1.0
mut _last_roughness = -1.0
mut _current_metallic = 0.0
mut _current_roughness = 1.0
mut _image_available_semaphores = []
mut _render_finished_semaphores = []
mut _in_flight_fences = []
mut ?ptr _sem_avail_slab  = 0
mut ?ptr _sem_finish_slab = 0
mut ?ptr _fences_slab     = 0
mut ?ptr _cmd_bufs_slab   = 0
mut ?ptr _ubo_ds_slab     = 0
mut ?ptr _framebuffers_slab = 0
mut _current_frame = 0
mut ?handle _current_frame_cb = 0
mut ?handle _current_frame_ubo_ds = 0
mut _image_index = 0
mut _total_frames = 0
mut ?ptr _pc_buffer = 0
mut ?ptr _pc_buffer_custom = 0
mut ?ptr _current_mvp = 0
mut ?ptr _current_model = 0
mut _frame_open = false
mut any _window_ref = nil

;; Written through these accessors: an assignment from another module loses the
;; declared `any` storage and would decode the window dict as an integer.
fn set_window_ref(any win) any {
   _window_ref = win
   win
}

fn window_ref() any { "Returns the window the renderer is bound to." _window_ref }

fn set_frame_open(bool open) bool {
   "Records whether a frame is open."
   _frame_open = open
   _frame_open
}

@inline
fn frame_open() bool {
   "Returns whether a frame is open."
   _frame_open
}

mut _use_custom_pc = false
mut ?ptr _upload_slab = 0
mut ?ptr _mat_slab = 0
mut ?ptr _frame_slab = 0
mut ?ptr _svbo_slab = 0
mut ?ptr _scene_capture_slab = 0
mut ?ptr _scene_capture_src_bar = 0
mut ?ptr _scene_capture_dst_bar = 0
mut ?ptr _scene_capture_copy_region = 0
mut ?ptr _readback_slab = 0
mut ?ptr _readback_ai = 0
mut ?ptr _readback_cb_p = 0
mut ?ptr _readback_bi = 0
mut ?ptr _readback_barrier = 0
mut ?ptr _readback_region = 0
mut ?ptr _readback_s_info = 0
mut ?handle _upload_cb = 0
mut ?ptr _upload_alloc = 0
mut ?ptr _upload_bi = 0
mut ?ptr _upload_bar1 = 0
mut ?ptr _upload_bar2 = 0
mut ?ptr _upload_region = 0
mut ?ptr _upload_si = 0
mut ?ptr _upload_cb_arr = 0
mut ?ptr _upload_cb_ptr = 0
mut ?ptr _flush_off = 0
mut ?ptr _flush_buf = 0
mut _last_bound_tex_id = -1
mut ?handle _last_bound_ds = 0
mut ?handle _target_pipeline = 0
mut ?handle _last_bound_pipe = 0
mut _pc_dirty = false
mut _last_is_mask = 0
mut ?ptr _clear_ca = 0
mut ?ptr _clear_rect = 0
mut ?handle _upload_fence = 0
mut ?ptr _upload_fence_ptr = 0
mut ?ptr _quad_template = 0
mut _flush_reason = 0
mut _flush_total = 0
mut _flush_reason_tex = 0
mut _flush_reason_pipe = 0
mut _flush_reason_static = 0
mut _flush_reason_special = 0
mut _flush_reason_vertex_full = 0
mut _pipeline_bind_count = 0
mut _descriptor_bind_count = 0
mut _prim_rect_quads = 0
mut _prim_outline_quads = 0
mut _prim_line_quads = 0
mut _prim_raw_lines = 0
mut _prim_raw_points = 0
mut _prim_text_calls = 0
mut _prim_text_glyphs = 0
mut _last_prim_rect_quads = 0
mut _last_prim_outline_quads = 0
mut _last_prim_line_quads = 0
mut _last_prim_raw_lines = 0
mut _last_prim_raw_points = 0
mut _last_prim_text_calls = 0
mut _last_prim_text_glyphs = 0
mut _frame_dynamic_draw_calls = 0
mut _frame_static_draw_calls = 0
mut _frame_indexed_draw_calls = 0
mut _last_frame_draw_calls = 0
mut _last_frame_dynamic_draw_calls = 0
mut _last_frame_static_draw_calls = 0
mut _last_frame_indexed_draw_calls = 0
mut int _frame_triangles = 0
mut int _last_triangles = 0

@inline
fn record_triangles(int elements) {
   ;; Count complete primitives per triangle-list call. Lines and points
   ;; never enter this counter, including physics overlay streams.
   _frame_triangles += int(elements / 3)
}

mut _frame_static_submitted_vertices = 0
mut _last_static_submitted_vertices = 0

@inline
fn record_draw_call(bool dynamic_draw, bool indexed_draw) bool {
   "Counts one draw call in the frame and lifetime statistics."
   _total_draw_calls += 1
   _frame_draw_calls += 1
   if dynamic_draw { _frame_dynamic_draw_calls += 1 }
   else { _frame_static_draw_calls += 1 }
   if indexed_draw { _frame_indexed_draw_calls += 1 }
   true
}

@inline
fn record_static_vertices(int count) bool {
   "Accumulates static geometry vertex/index draw counts for frame statistics."
   if count > 0 { _frame_static_submitted_vertices += count }
   true
}

fn reset_frame_draw_stats() bool {
   "Clears the per-frame draw statistics."
   _frame_draw_calls = 0
   _frame_dynamic_draw_calls = 0
   _frame_static_draw_calls = 0
   _frame_indexed_draw_calls = 0
   _frame_triangles = 0
   _frame_static_submitted_vertices = 0
   true
}

fn publish_frame_draw_stats() bool {
   "Publishes the current frame's draw statistics."
   _last_frame_draw_calls = _frame_draw_calls
   _last_frame_dynamic_draw_calls = _frame_dynamic_draw_calls
   _last_frame_static_draw_calls = _frame_static_draw_calls
   _last_frame_indexed_draw_calls = _frame_indexed_draw_calls
   _last_triangles = _frame_triangles
   _last_static_submitted_vertices = _frame_static_submitted_vertices
   true
}

mut _last_flush_total = 0
mut _last_pipeline_bind_count = 0
mut _last_descriptor_bind_count = 0
mut _last_submitted_vertices = 0
mut f64 _frame_begin_cpu_us = 0.0
mut f64 _frame_end_cpu_us = 0.0
mut f64 _frame_flush_cpu_us = 0.0
mut f64 _frame_sync_pc_cpu_us = 0.0
mut f64 _last_frame_begin_cpu_us = 0.0
mut f64 _last_frame_end_cpu_us = 0.0
mut f64 _last_frame_flush_cpu_us = 0.0
mut f64 _last_frame_sync_pc_cpu_us = 0.0
mut ?handle _last_static_vbo = 0
mut _last_static_vbo_off = 0
mut _last_static_ibuf = 0
mut _last_static_ibuf_off = -1
mut _last_static_ibuf_type = -1
mut _last_line_width = -1.0
mut ?ptr _ptr_fence = 0
mut ?ptr _ptr_img_idx = 0
mut ?ptr _ptr_bi = 0
mut ?ptr _ptr_clear = 0
mut ?ptr _ptr_ri = 0
mut ?ptr _ptr_vp = 0
mut ?ptr _ptr_sci = 0
mut ?ptr _ptr_dsl = 0
mut ?ptr _ptr_ds = 0
mut ?ptr _ptr_sub = 0
mut ?ptr _ptr_wait_sems = 0
mut ?ptr _ptr_sig_sems = 0
mut ?ptr _ptr_stages = 0
mut _cam_pos_x = 0.0
mut _cam_pos_y = 0.0
mut _cam_pos_z = 0.0
mut _current_env_tex_id = -1
mut _current_env_spec_tex_id = -1
mut _current_base_color_u32 = 0xffffffff
mut _current_metallic_roughness_u32 = 0
mut _current_emissive_u32 = 0
mut _current_emissive_tex_id = -1
mut _current_emissive_uv_set = 0
mut _current_ext2_tex_word = 0x80000000
mut _clear_r = 0.002
mut _clear_g = 0.002
mut _clear_b = 0.005
mut _clear_a = 1.0
mut _fps_last_time = 0.0
mut _fps_count = 0
mut _fps_curr = 0
mut _frame_time_sec = 0.0
mut _swapchain_recreate_pending = false
mut _swapchain_recreate_force = false
mut _pending_resize_w = 0
mut _pending_resize_h = 0
mut _mvp_dirty = true
mut _model_dirty = true
mut _blit_tex_id = -1
mut _scratch_model_mul = mat4_identity()
mut _scratch_model_conv = mat4_identity()

fn _set_vertex_offset(any n) int {
   _vertex_offset = n
   0
}

fn _advance_vertex_offset(any n) int {
   _vertex_offset += n
   0
}

fn _snapshot_model_matrix(ptr dst) ptr {
   if !_scratch_model_saved_a { _scratch_model_saved_a = _state_alloc(72) }
   if !_scratch_model_saved_b { _scratch_model_saved_b = _state_alloc(72) }
   if !dst { dst = _scratch_model_saved_a }
   if _current_model {
      memcpy(dst, _current_model, 64)
   } else {
      memset(dst, 0, 64)
      store32_f32(dst, 1.0, 0)
      store32_f32(dst, 1.0, 20)
      store32_f32(dst, 1.0, 40)
      store32_f32(dst, 1.0, 60)
   }
   dst
}

mut _scratch_model_saved_a = _state_alloc(72)
mut _scratch_model_saved_b = _state_alloc(72)
mut _model_matrix = mat4_identity()
mut _scratch_ident = mat4_identity()
