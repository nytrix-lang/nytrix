;; Keywords: render vulkan gpu os ui
;; Vulkan renderer core for frames, command buffers, swapchains, and presentation.
;; References:
;; - core.os.render.backend.vk
;; - core.os.render
;; - core.os.render.viewer.graphics.geometry.matrix
module core.os.render.backend.vk.renderer(compute_available, run_ready, run_done, reload_shaders, set_vsync, meadow_blades, meadow_sky, meadow_ready, warm_meadow_step, grains_step, invalidate_pc, inspection_targets, inspection_scene_supported, ui_cache_epoch, ui_cache_image, ui_cache_supported, ui_cache_guard, ui_cache_loaded, peel_prepare, peel_layer_begin, peel_layer_end, peel_capture, instancing_allowed, draw_flat_instanced, gibs_draw_owner, gibs_capture_active, gibs_skin_begin, gibs_skin_end, draw_mesh_tasks, bake_reflection_atlas, meshlet_depth, begin_geometry_pass, finish_geometry_pass, shadow_width, shadow_moments, shadow_height, shadow_detail, set_shadow_detail, configure_lighting, set_voxel_irradiance, renderer_config, init, _update_default_mvp, _mvp_matrix, set_model_matrix, set_model_matrix_f32, set_mvp, set_ortho, set_perspective, set_frame_time_sec, set_skip_default_mvp, begin_frame, set_unlit, set_target_pipeline, set_double_sided, set_vertex_color_mode, _sync_pc, _flush, _check_flush, set_next_frame_load_color, set_scissor_rect, reset_scissor_rect, set_scissor_clip, scissor_rect_unchanged, end_frame, _end_frame_internal, clear, clear_depth, set_clear_color, shutdown, set_wireframe, request_frame_capture, _take_frame_capture, capture_scene_color_resume_pass, scene_color_capture_texture_id, clear_scene_color_capture, temporal_depth_available, temporal_color_format, capture_temporal_scene, capture_temporal_history, portal_capture, portal_release, portal_current, portal_clip, block_view, set_lens, _create_instance, _create_surface, _pick_physical_device, _create_logical_device, _choose_composite_alpha, _choose_present_mode, set_mask, _create_headless_image, _create_swapchain, _create_swapchain_image_views, _destroy_swapchain_objects, _recreate_swapchain, _create_image_views, _create_depth_resources, _create_render_pass, _create_framebuffers, _create_sync_objects, _create_command_pool, _create_command_buffers, notify_window_resize, get_swapchain_size, get_swapchain_width, get_swapchain_height, get_swapchain_image_count, frame_stats, set_cam_pos, set_env_tex, set_env_spec_tex, set_scene_lights, set_scene_lights_slab, set_scene_unit_scale, set_ui_material, set_material_from_slab, set_material_from_slab_base, set_material_from_slab_cached, draw_parts_flat, draw_parts_flat_range, draw_parts_flat_range_no_restore, draw_parts_flat_range_state_no_restore, draw_part_flat_no_restore, draw_part0_flat_no_restore, draw_part0_flat_state_no_restore, draw_part0_flat_direct, debug_stage, set_flat_mdi_parts_baked, invalidate_flat_mdi_bake, invalidate_flat_mdi_slab, update_flat_mdi_models)
use core
use core.os.render.backend.vk.geometry.indirect as stream
use core.os.render.backend.vk.compute.queues as async_compute
use core.os.render.backend.vk.lighting.reflections as reflection_compute
use core.os.render.backend.vk.depth as visibility
use core.os.render.viewer.graphics.visibility.hiz as mesh_hiz
use core.os.render.backend.vk.depth.capture as temporal_capture
use core.os.render.backend.vk.depth.peel as peel
use core.os.render.backend.vk.depth.hiz as screen_hiz
use core.os.render.backend.vk.lighting.shadows as shadow_atlas
use core.os.render.backend.vk.lighting.clusters as forward_plus
use core.os.render.backend.vk.lighting.binning as forward_compute
use core.os.render.backend.vk.lighting.prepass as light_prepass
use core.os.render.backend.vk.lighting.gibs as gibs
use core.os.render.backend.vk.compute.blades as blades
use core.os.render.backend.vk.compute.grains as grains
use core.mem
use core.math
use core.math.matrix
use core.math.simd as simmd
use core.os.render.viewer.graphics.geometry.matrix (mat4_identity)
use core.os.render.window.native as native
use core.os.render.window as lib_uiw
use core.os.render.window.consts
use core.os.render.window.consts (WINDOW_TRANSPARENT)
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render.backend.vk.state as vk_state
use core.os.render.backend.vk.geometry.tasks as mesh_tasks
use core.os.render.backend.vk.compute.triangles as small_raster
use core.os.render.backend.vk.utils
use core.os.render.backend.vk.buffers
use core.os.render.backend.vk.texture
use core.os.render.viewer.graphics.texture (texture_format_is_srgb)
use core.os.render.viewer.graphics.texture.virtual.registry as vt_registry
use core.os.render.backend.vk.pipeline
use core.os.render.backend.vk.draw (draw_static_buffer_raw, draw_static_buffer_indexed_raw, draw_static_instanced, draw_vertices_raw)
use core.os.render.backend.vk.vulkan
use core.os (msleep, ticks)
use core.os.path as ospath
use core.os.process as proc
use core.math.parse.data.json
use core.str as text
use core.common as common

fn _renderer_alloc(int size) ptr {
   def p = zalloc(size)
   if !p { panic("vulkan renderer allocation failed") }
   p
}

mut _flush_diag_counter = 0
mut int _mesh_instance_api=0
mut int _vk_capture_trace_mode = -1

fn _vk_capture_trace() bool {
   if _vk_capture_trace_mode < 0 { _vk_capture_trace_mode = common.env_truthy("NY_VK_CAPTURE_TRACE") ? 1 : 0 }
   _vk_capture_trace_mode == 1
}

mut int _flush_diag_gen = 0
mut bool _flush_diag_on = false

@inline
fn _flush_diag_enabled() bool {
   def int gen = ui_profile.env_generation()
   if _flush_diag_gen != gen {
      _flush_diag_on = ui_profile.env_truthy_cached("NY_GLTF_FORCE_GROUP_DIAG") || ui_profile.env_truthy_cached("NY_VK_PIPE_TRACE")
      _flush_diag_gen = gen
   }
   _flush_diag_on && _flush_diag_counter < 24
}

fn _flush_diag(str msg) any {
   if !_flush_diag_enabled() { return 0 }
   if _flush_diag_counter < 24 { ui_profile.print_text("[vk:flush:diag] " + msg) }
   _flush_diag_counter += 1
   0
}

fn _num_from_any(any v, any fallback=0) any {
   if is_int(v) || is_float(v) { return float(v) }
   if is_bool(v) { return v ? 1.0 : 0.0 }
   fallback
}

fn _list_num_safe(any xs, int idx, any fallback=0) any {
   ;; Public render APIs accept both ordinary lists and fixed vector tuples.
   ;; Treating tuples as empty silently serialized directional lights as zero.
   if !(is_list(xs) || is_tuple(xs)) || idx < 0 || idx >= xs.len { return fallback }
   _num_from_any(xs.get(idx, fallback), fallback)
}

fn _scene_light_exposure_from_peak(any peak_light_value) any {
   def peak = float(peak_light_value)
   if peak <= 128.0 { return 1.0 }
   128.0 / peak
}

fn _handle_ok(any h) bool {
   if is_int(h) { return h != 0 }
   true
}

fn _frames_in_flight() int { 4 }
mut bool _queue_compute = false

fn compute_available() bool { _queue_compute && bool(_device) }

fn _ubo_size_value() int { int(vk_state._SCENE_LIGHT_UBO_SIZE) }

fn _scene_light_max_value() int { forward_plus.light_max() }

fn _scene_light_ubo_size_value() int { int(vk_state._SCENE_LIGHT_UBO_SIZE) }

;; Byte offset of the scene-parameter vec4 that follows the light arrays.
fn _scene_params_ubo_offset() int { 384 }

;; World units per authored glTF unit introduced by the viewer fit/edit scale.
;; Volume absorption divides it out so attenuation distances stay authored.
mut f64 _scene_unit_scale = 1.0

fn _vk_stype_descriptor_set_allocate_info() int { 34 }

fn _vk_stype_write_descriptor_set() int { 35 }

fn _vk_descriptor_uniform_buffer() int { 6 }

fn _headless_swapchain_sentinel() int { 0x8000000001 }

fn _allow_headless_surface() bool {
   common.env_truthy("NYTRIX_VK_ALLOW_HEADLESS") || common.env_truthy("NY_UI_HEADLESS")
}

fn _same_int_value(int a, int b) bool { a == b }
mut _vk_headless_bench_skip_default_mvp = -1
mut bool _vk_skip_default_mvp_runtime = false
mut _cfg_present_policy = ""

fn set_skip_default_mvp(bool on) bool {
   _vk_skip_default_mvp_runtime = on
   on
}

fn _skip_default_mvp_this_frame() bool {
   if _vk_skip_default_mvp_runtime { return true }
   if _vk_headless_bench_skip_default_mvp != -1 { return _vk_headless_bench_skip_default_mvp == 1 }
   _vk_headless_bench_skip_default_mvp = (common.env_truthy("NY_UI_BENCH") && common.env_truthy("NY_UI_HEADLESS")) ? 1 : 0
   _vk_headless_bench_skip_default_mvp == 1
}

def VK_NOT_READY, VK_TIMEOUT = 1, 2
def _WAYLAND_ACQUIRE_TIMEOUT_NS = 16000000
mut _active_scissor_x, _active_scissor_y, _active_scissor_w, _active_scissor_h = -1, -1, -1, -1
mut _vk_pc_trace_logs = 0

@inline
fn _store_mat4(any dst, any mat) bool {
   if !dst { ui_profile.print_text("[vk] _store_mat4: null ptr") return false }
   if !is_list(mat) || mat.len != 16 { return false }
   mut i = 0
   while i < 16 {
      store32_f32(dst, __load_item_fast(mat, i), ((i & 3) * 16) + ((i >> 2) * 4))
      i += 1
   }
   true
}

fn _store_mat4_cm(ptr dst, any mat) bool {
   if dst == 0 { ui_profile.print_text("[vk] _store_mat4_cm: null ptr") return false }
   store_mat4_cm_raw(dst, mat, true)
}

fn _store_identity_mat4(?ptr dst) bool {
   if dst == 0 { ui_profile.print_text("[vk] _store_identity_mat4: null ptr") return false }
   memset(dst, 0, 64)
   store32_f32(dst, 1.0, 0)
   store32_f32(dst, 1.0, 20)
   store32_f32(dst, 1.0, 40)
   store32_f32(dst, 1.0, 60)
   true
}

fn renderer_config(any vsync, any filter, any vert_spv_path, any frag_spv_path, any msaa) any {
   "Configures the renderer. Must be called BEFORE init_window().
   vsync: true/false(default false)
   filter: 0 for NEAREST, 1 for LINEAR(default 0)
   vert_spv_path: path to custom vertex shader .spv or empty for default
   frag_spv_path: path to custom fragment shader .spv or empty for default
   msaa: number of MSAA samples(1, 2, 4, 8) (default 4)"
   _cfg_present_policy = is_str(vsync) ? text.lower(vsync) : ""
   if _cfg_present_policy.len > 0 {
      _cfg_vsync = (_cfg_present_policy == "fifo" || _cfg_present_policy == "vsync")
   } elif ui_profile.env_present_cached("NY_UI_VSYNC") {
      _cfg_vsync = ui_profile.env_truthy_cached("NY_UI_VSYNC")
   } else {
      _cfg_vsync = is_nil(vsync) ? false : !!vsync
   }
   _cfg_filter = filter ? 1 : 0
   _cfg_vert_spv = vert_spv_path
   _cfg_frag_spv = frag_spv_path
   def s = int(msaa)
   if s >= 8 { _cfg_msaa = 8 }
   elif s >= 4 { _cfg_msaa = 4 }
   elif s >= 2 { _cfg_msaa = 2 }
   else { _cfg_msaa = 1 }
}

mut _last_mvp_w, _last_mvp_h = -1, -1
mut _current_is_ortho, _last_ortho_valid = false, false
mut _last_ortho_l, _last_ortho_r, _last_ortho_b, _last_ortho_t = 0.0, 0.0, 0.0, 0.0
mut _last_ortho_n, _last_ortho_f = 0.0, 0.0
mut _last_persp_valid = false
mut _last_persp_fovy, _last_persp_aspect, _last_persp_near, _last_persp_far = 0.0, 0.0, 0.0, 0.0
mut _vk_markers_enabled, _ident_mat = false, 0
mut _logged_suboptimal_acquire, _logged_suboptimal_present = false, false

;; One-shot per frame: when _vertex_limit_hit trips we used to silently drop
;; the rest of the frame's text with no diagnostic. Track whether we have
;; already logged the truncation for this frame so we surface the issue once
;; instead of spamming on every subsequent _check_flush call.
mut _logged_vertex_limit_hit = false
mut _logged_waiting_acquire, _suboptimal_recreate_attempted = false, false
mut _verbose_last_report_frame, _deep_last_report_frame = -1, -1
mut _old_swapchain_hint, _backend_is_wayland_cached, _backend_is_win32_cached = 0, -1, -1
mut _vk_deep_debug, _vk_deep_emit_frame = -1, 0
mut _vk_deep_begin_recreate_ms, _vk_deep_begin_acquire_ms = 0.0, 0.0
mut _vk_deep_begin_wait_ms, _vk_deep_begin_reset_fence_ms = 0.0, 0.0
mut _vk_deep_begin_cmd_ms, _vk_deep_begin_rp_ms, _vk_deep_begin_vp_ms = 0.0, 0.0, 0.0
mut _vk_deep_begin_total_ms, _vk_deep_end_flush_ms = 0.0, 0.0
mut _vk_deep_end_cmd_ms, _vk_deep_end_submit_ms, _vk_deep_end_present_ms = 0.0, 0.0, 0.0
mut _vk_deep_end_total_ms = 0.0
mut _depth_format, _render_pass_load, _render_pass_load_color_clear_depth = 126, 0, 0
mut bool _temporal_depth_transfer = false
mut bool _small_raster_transfer = false
mut list _small_raster_slots = []
mut int _small_raster_last_frame = -1
mut int _small_raster_used = 0
mut int _small_raster_runs = 0
mut int _small_raster_dispatches = 0
mut _next_begin_load_color = false
mut int _ui_cache_epoch=0
mut int _ui_cache_expected_epoch=-1
mut int _ui_cache_expected_images=0
mut bool _ui_cache_did_load=false

fn ui_cache_epoch() int { _ui_cache_epoch }

fn ui_cache_image() int { int(_image_index) }

fn ui_cache_supported() bool { _cfg_msaa<=1 && _framebuffers_count>0 && _handle_ok(_render_pass_load_color_clear_depth) }

fn ui_cache_guard(int epoch,int images=0) { _ui_cache_expected_epoch=epoch _ui_cache_expected_images=images }

fn ui_cache_loaded() bool { _ui_cache_did_load }
mut _scene_color_capture_tex_id, _active_scene_color_tex_id = -1, -1
mut _scene_color_capture_w, _scene_color_capture_h = 0, 0
mut int _scene_color_capture_levels = 1
mut bool _scene_mips_ready = false
mut int _solid_capture_tex_id = -1
mut int _solid_capture_format = 0
mut int _solid_capture_key = -1

;; Studio targets are separate from the opaque-color capture used by glass.
;; Mode 1 packs orthographic sun depth, mode 2 packs view depth and emission.
;; Mode 3 stores opaque radiance for screen-space reflections.
mut int _geometry_pass = 0
mut bool _restore_wireframe = false
mut int _sun_depth = -1
mut int _view_depth = -1
mut int _reflection_source = -1
mut int _gibs_geometry = -1
mut int _gibs_owner = 0
mut ?ptr _gibs_skin_joint=0
mut int _gibs_skin_key=0
mut int _gibs_skin_index=-1
mut int _gibs_frame_atlas=-1
mut bool _gibs_radiance_frame=false
mut int _pass_width = 0
mut int _pass_height = 0
mut any _lighting_block = 0
mut ptr _shadow_cascade_block = 0
mut ptr _lighting_prev = 0
mut ptr _shadow_cascade_prev = 0
mut bool _lighting_initialized = false
mut ptr _voxel_lighting = 0
mut int _voxel_texture = -1
mut bool _lp_first_pass=false
mut bool _lp_frame_ready=false

;; Inspection only: a successful producer in this frame, never allocation
;; alone, makes an auxiliary target eligible for the editor.
mut int _inspection_mask=0

fn _inspection_color_format(int format) bool {
   format==37 || format==43 || format==44 || format==50 || format==97 || format==100
}

fn _inspection_texture(int slot) dict {
   if !_bindless_ds || slot<=0 || slot>=1024 || slot>=_textures.len { return {} }
   def t=_textures.get(slot,0)
   if !is_dict(t) || !t.get("image",0) || !t.get("view",0) ||
   !t.get("sampler",0) || !t.get("bindless_synced",false) || t.get("is_cubemap",false) { return {} }
   if t.get("bindless_synced_view",0)!=t.get("view",0) ||
   t.get("bindless_synced_sampler",0)!=t.get("sampler",0) { return {} }
   def int fmt=int(t.get("format",0))
   def int w=int(t.get("width",0)),h=int(t.get("height",0))
   if !_inspection_color_format(fmt) || w<=0 || h<=0 { return {} }
   {"texture":slot,"width":w,"height":h,"format":fmt}
}

fn inspection_scene_supported() bool {
   vk_state.frame_open() && _geometry_pass==0 && !!_bindless_ds && !!_render_pass_load &&
   !!_frame_draw_image() && _inspection_color_format(_render_color_format())
}

fn inspection_targets() dict {
   "Borrow only sampleable color images produced by completed work in the open frame."
   if !vk_state.frame_open() || _geometry_pass!=0 { return {} }
   mut dict out={}
   def list slots=[
      ["scene_color",_active_scene_color_tex_id],
      ["sun_depth",(_inspection_mask&2)!=0 ? _sun_depth : -1],
      ["view_depth",(_inspection_mask&4)!=0 ? _view_depth : -1],
      ["reflection_source",(_inspection_mask&8)!=0 ? _reflection_source : -1],
      ["screen_hiz",(_inspection_mask&128)!=0 ? screen_hiz.texture_id() : -1],
      ["shadow_atlas",(_inspection_mask&256)!=0 ? shadow_atlas.texture_id() : -1]]
   for slot in slots {
      def target=_inspection_texture(int(slot[1]))
      if target.len>0 { out[slot[0]]=target }
   }
   out
}

fn _release_geometry_targets(bool all=true) {
   _inspection_mask=0
   light_prepass.release()
   _lp_first_pass=false _lp_frame_ready=false
   screen_hiz.release()
   shadow_atlas.release()
   _drop_shadow_target()
   _shadow_w=0 _shadow_h=0
   gibs.release()
   ;; The meadow's blade and probe buffers do not depend on the screen
   ;; size and are read through raw device addresses (push constants): only
   ;; shutdown frees them. Freed on a resize mid-frame, the frames still in
   ;; flight and this frame's recorded meadow compute read freed memory
   ;; (GPUVM faults, ring timeouts and MODE1 resets on RDNA4, 2026-12-25).
   if all { blades.release() grains.release() }
   if _gibs_geometry >= 0 { destroy_texture(_gibs_geometry) }
   _gibs_geometry = -1
   _gibs_frame_atlas=-1
   _gibs_radiance_frame=false
   gibs_skin_end()
   if _sun_depth >= 0 { destroy_texture(_sun_depth) }
   if _view_depth >= 0 { destroy_texture(_view_depth) }
   if _reflection_source >= 0 { destroy_texture(_reflection_source) }
   _reflection_source = -1
   _sun_depth = -1
   _view_depth = -1
   _geometry_pass = 0
   _lighting_initialized = false
   if _lighting_block { free(_lighting_block) _lighting_block = 0 }
   if _shadow_cascade_block { free(_shadow_cascade_block) _shadow_cascade_block=0 }
   if _lighting_prev { free(_lighting_prev) _lighting_prev=0 }
   if _shadow_cascade_prev { free(_shadow_cascade_prev) _shadow_cascade_prev=0 }
}

;; The sun draws into a target of its own. It used to borrow the window's,
;; so shadows were only as fine as the window was large.
mut int _shadow_detail= -1
mut int _shadow_w=0
mut int _shadow_h=0
mut bool _shadow_open=false
mut ?handle _shadow_color=0
mut ?handle _shadow_color_mem=0
mut ?handle _shadow_color_view=0
mut ?handle _shadow_depth=0
mut ?handle _shadow_depth_mem=0
mut ?handle _shadow_depth_view=0
mut ?handle _shadow_fb=0
mut bool _shadow_tried=false

fn set_shadow_detail(int level) bool {
   "Texels of each sun tile. -1 follows the device; 0 the window's size, 1 to 3 finer."
   if level< -1 || level>3 || level==_shadow_detail { return false }
   _shadow_detail=level
   true
}

fn shadow_detail() int {
   "The level in use: 0 the window's size, 1 to 3 finer."
   def int asked=ui_profile.env_int_cached("NY_SHADOW_DETAIL",-1,-1,3)
   if asked>=0 { return asked }
   if _shadow_detail>=0 { return _shadow_detail }
   ;; Discrete cards take the finest map, shared memory a middling one and
   ;; a CPU rasterizer keeps the window's.
   _device_type==2 ? 3 : (_device_type==1 || _device_type==3 ? 1 : 0)
}

;; The variance method stores a second value for every texel below the
;; first. Six rows of 4096 pass the 16384 texel image limit, so it keeps 2048.
mut bool _shadow_moments=false

fn shadow_moments(bool on) { _shadow_moments=on }

fn shadow_width() int {
   def int level=_cfg_msaa>1 ? 0 : shadow_detail()
   level<=0 ? _swapchain_extent_w : (level==1 ? 2048 : (level==2 ? 3072 : 4096))
}

fn shadow_height() int {
   def int level=_cfg_msaa>1 ? 0 : shadow_detail()
   level<=0 ? _swapchain_extent_h : (level==1 ? 1536 : (level==2 || _shadow_moments ? 2048 : 4096))
}

fn _drop_shadow_target() {
   if _shadow_fb { destroy_framebuffer(_device,_shadow_fb,0) }
   if _shadow_color_view { destroy_image_view(_device,_shadow_color_view,0) }
   if _shadow_depth_view { destroy_image_view(_device,_shadow_depth_view,0) }
   if _shadow_color { destroy_image(_device,_shadow_color,0) }
   if _shadow_depth { destroy_image(_device,_shadow_depth,0) }
   if _shadow_color_mem { free_memory(_device,_shadow_color_mem,0) }
   if _shadow_depth_mem { free_memory(_device,_shadow_depth_mem,0) }
   _shadow_fb=0 _shadow_color_view=0 _shadow_depth_view=0 _shadow_color=0 _shadow_depth=0
   _shadow_color_mem=0 _shadow_depth_mem=0
   _shadow_tried=false _shadow_open=false
}

;; [image, memory, view] of a device-local attachment, or 0.
fn _attachment(int w,int h,int format,int usage,int aspect) any {
   def p=_renderer_alloc(256)
   if !p { return 0 }
   defer { free(p) }
   memset(p,0,256)
   store32(p,VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,0)
   store32(p,1,20) store32(p,format,24) store32(p,w,28) store32(p,h,32) store32(p,1,36)
   store32(p,1,40) store32(p,1,44) store32(p,1,48) store32(p,usage,56)
   if create_image(_device,p,0,p+88)!=0 { return 0 }
   def image=load64_h(p,88)
   get_image_memory_requirements(_device,image,p+96)
   def type_bits=load32(p,112)
   store32(p,VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,128)
   store64_h(p,load64_h(p,96),144)
   store32(p,_find_memory_type(type_bits,VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT),152)
   if allocate_memory(_device,p+128,0,p+160)!=0 { destroy_image(_device,image,0) return 0 }
   def memory=load64_h(p,160)
   if bind_image_memory(_device,image,memory,0)!=0 { destroy_image(_device,image,0) free_memory(_device,memory,0) return 0 }
   memset(p,0,88)
   store32(p,VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,0)
   store64_h(p,image,24)
   store32(p,1,32) store32(p,format,36) store32(p,aspect,56) store32(p,1,64) store32(p,1,72)
   if create_image_view(_device,p,0,p+168)!=0 { destroy_image(_device,image,0) free_memory(_device,memory,0) return 0 }
   [image,memory,load64_h(p,168)]
}

fn _shadow_target_ready() bool {
   if _shadow_tried { return !!_shadow_fb }
   _shadow_tried=true
   def color=_attachment(_shadow_w,_shadow_h,_render_color_format(),0x11,1)
   if !is_list(color) { return false }
   _shadow_color=color[0] _shadow_color_mem=color[1] _shadow_color_view=color[2]
   def deep=_attachment(_shadow_w,_shadow_h,_depth_format,0x20,2)
   if !is_list(deep) { return false }
   _shadow_depth=deep[0] _shadow_depth_mem=deep[1] _shadow_depth_view=deep[2]
   def p=_renderer_alloc(96)
   if !p { return false }
   memset(p,0,96)
   store64_h(p,_shadow_color_view,64) store64_h(p,_shadow_depth_view,72)
   store32(p,VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,0)
   store64_h(p,_render_pass,24)
   store32(p,2,32) store64_h(p,p+64,40)
   store32(p,_shadow_w,48) store32(p,_shadow_h,52) store32(p,1,56)
   def made=create_framebuffer(_device,p,0,p+80)
   if made==0 { _shadow_fb=load64_h(p,80) }
   free(p)
   !!_shadow_fb
}

;; Leave the window's pass and open the sun's, cleared to far.
fn _open_shadow_pass() bool {
   if _shadow_w==_swapchain_extent_w && _shadow_h==_swapchain_extent_h { return false }
   if _cfg_msaa>1 || !_shadow_target_ready() || !_handle_ok(_render_pass_load) { return false }
   _flush()
   cmd_end_render_pass(_current_frame_cb)
   VkImageMemoryBarrierColor(_ptr_ri,_frame_draw_image(),VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
      VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT|0x80,_frame_draw_image_pass_layout(),VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL)
   cmd_pipeline_barrier(_current_frame_cb,VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
      VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,0,0,0,0,0,1,_ptr_ri)
   for i in range(4) { store32_f32(_ptr_clear,1.0,4*i) }
   store32_f32(_ptr_clear,_vk_reverse_z_cached ? 0.0 : 1.0,16)
   store32(_ptr_clear,0,20)
   _shadow_open=true
   _open_pass(_render_pass,_shadow_fb,_shadow_w,_shadow_h,2,_ptr_clear)
   true
}

fn _geometry_target(bool mipmaps,int w=0,int h=0) int {
   def id = create_texture_ex(w>0 ? w : _swapchain_extent_w, h>0 ? h : _swapchain_extent_h, 0, _render_color_format(), 1, 33071, 33071, mipmaps)
   if id >= 0 { bindless_sync_texture_slot(id) }
   id
}

fn begin_geometry_pass(int mode) bool {
   "Begin an auxiliary pass before sky, material and overlay draws."
   if mode < 1 || mode > 6 || !vk_state.frame_open() || _geometry_pass != 0 { return false }
   _inspection_mask=_inspection_mask&(~(1<<mode))
   if mode==2 { _inspection_mask=_inspection_mask&(~128) }
   if mode==1 && (_inspection_mask&256)!=0 { _inspection_mask=_inspection_mask&(~256) }
   if mode == 2 { screen_hiz.invalidate() }
   if _pass_width != _swapchain_extent_w || _pass_height != _swapchain_extent_h {
      ;; Earlier frames may still be reading these targets on the GPU.
      _ = device_wait_idle(_device)
      _release_geometry_targets(false)
      _pass_width = _swapchain_extent_w
      _pass_height = _swapchain_extent_h
   }
   if mode==1 && (_shadow_w!=shadow_width() || _shadow_h!=shadow_height()) {
      if _shadow_w>0 {
         _ = device_wait_idle(_device)
         shadow_atlas.release()
         if _sun_depth>=0 { destroy_texture(_sun_depth) _sun_depth= -1 }
      }
      _drop_shadow_target()
      _shadow_w=shadow_width() _shadow_h=shadow_height()
   }
   if mode == 1 && _sun_depth < 0 { _sun_depth = _geometry_target(false,_shadow_w,_shadow_h) }
   if mode == 2 && _view_depth < 0 { _view_depth = _geometry_target(true) }
   if mode == 3 && _reflection_source < 0 { _reflection_source = _geometry_target(true) }
   if mode == 4 {
      if !_queue_compute || _format_is_srgb(_render_color_format()) { return false }
      if _gibs_geometry < 0 { _gibs_geometry = _geometry_target(false) }
      ;; Mode 4 may run without mode 3. Do not bind a never-filled mip
      ;; chain; the geometry image is a valid one-level dummy sampler.
      def radiance_tex=_reflection_source>=0 ? _reflection_source : _gibs_geometry
      if _gibs_geometry < 0 ||
      !gibs.prepare(_gibs_geometry,_pass_width,_pass_height,radiance_tex) { return false }
      gibs.begin_capture()
      _gibs_owner=0
      gibs_skin_end()
   }
   if mode>=5 {
      if !_queue_compute || _cfg_msaa!=1 || _lp_frame_ready { return false }
      if mode==5 {
         _lp_first_pass=false
         if !light_prepass.prepare(_pass_width,_pass_height,_render_color_format()) { return false }
      } elif !_lp_first_pass { return false }
   }
   if (mode == 1 && _sun_depth < 0) || (mode == 2 && _view_depth < 0) ||
   (mode == 3 && _reflection_source < 0) { return false }
   def bool own=mode==1 && _open_shadow_pass()
   ;; A map of another size than the window can only be drawn by its own pass.
   if mode==1 && !own && (_shadow_w!=_swapchain_extent_w || _shadow_h!=_swapchain_extent_h) { return false }
   if own {}
   elif mode == 4 || mode>=5 { clear(0.0,0.0,0.0,0.0) }
   elif mode == 3 { clear(0.0,0.0,0.0,1.0) }
   else { clear(1.0, 1.0, mode == 1 ? 1.0 : 0.0, 1.0) }
   if !own { clear_depth() }
   _restore_wireframe = _is_wireframe
   _is_wireframe = false
   _geometry_pass = mode
   _pc_dirty = true
   true
}

fn meshlet_depth(int revision) ptr {
   "Borrow this frame's completed Hi-Z pyramid for geometry.select_cut.
   Use a unique positive revision per occluder set, changing it on any
   geometry, transform, visibility or opacity edit. Zero disables reuse."
   if !vk_state.frame_open() || _geometry_pass!=0 { return 0 }
   visibility.matching(_current_mvp,revision)
}

fn finish_geometry_pass(int revision=0, bool screen_hierarchy=false,int cascade=-1,bool variance=false,bool keep_cached=false,int flush_shadow=-1) bool {
   "Copy the packed target, then restore the normal material shader path."
   if _geometry_pass == 0 { return false }
   _flush()
   def int mode=_geometry_pass
   def target = mode>=5 ? light_prepass.target(mode) : mode == 1 ? _sun_depth : mode == 2 ? _view_depth : mode == 4 ? _gibs_geometry : _reflection_source
   def levels = mode == 1 || mode >= 4 ? 1 : _capture_mip_levels(_pass_width, _pass_height)
   _geometry_pass = 0
   _is_wireframe = _restore_wireframe
   _pc_dirty = true
   def reduce = screen_hierarchy && target == _view_depth &&
   !ui_profile.env_truthy_cached("NY_UI_SSR_LINEAR") &&
   screen_hiz.prepare(target,_pass_width,_pass_height)
   ;; A cascade atlas is inspectable only after all three reductions in
   ;; the same frame, not just because an older atlas remains allocated.
   if mode==1 && cascade==0 && !keep_cached { _inspection_mask=_inspection_mask&(~3840) }
   def shadow_tile=target==_sun_depth && cascade>=0 && shadow_atlas.prepare(target,_shadow_w,_shadow_h,cascade,keep_cached,variance) ? cascade : -1
   def ok = _copy_frame_attachment(target, levels, false, target == _view_depth ? revision : 0,0,0,0,reduce,shadow_tile,variance,flush_shadow)
   if _shadow_open {
      cmd_end_render_pass(_current_frame_cb)
      _shadow_open=false
      _begin_load_render_pass()
   }
   if ok { _inspection_mask=_inspection_mask|(1<<mode) }
   if ok && reduce && screen_hiz.texture_id()>=0 { _inspection_mask=_inspection_mask|128 }
   if shadow_tile>=0 && !ok { _inspection_mask=_inspection_mask&(~(512<<shadow_tile)) }
   if ok && shadow_tile==2 && (_inspection_mask&3584)==3584 && shadow_atlas.texture_id()>=0 {
      _inspection_mask=_inspection_mask|256
   }
   if target==_reflection_source { _gibs_radiance_frame=ok }
   if target==_gibs_geometry {
      gibs_skin_end()
      if !ok { _gibs_frame_atlas=-1 }
      _=_sync_scene_light_ubo()
   }
   if mode==5 { _lp_first_pass=ok }
   if mode==6 {
      _lp_frame_ready=ok && _lp_frame_ready
      _lp_first_pass=false
      _scene_light_frame_mask=0
      _=_sync_scene_light_ubo()
   }
   clear_depth()
   ok && (mode!=6 || _lp_frame_ready)
}

fn configure_lighting(any sun_vp, bool shadow, bool depth, f64 ao, f64 bloom, f64 exposure,
   int tone, int display, f64 sx, f64 sy, f64 sz, f64 energy, f64 red, f64 green, f64 blue, bool overcast, bool captured,
   f64 indirect=0.0, bool reflections=true, f64 radius=0.22, f64 sun_diameter=0.0, int ao_mode=2,any cascades=0,int shadow_mode=0,bool peel=false,f64 sky_fill=1.0) bool {
   "Stage the std140 scene tail. The light slab may be rebound by later mesh buckets."
   if !_lighting_block { _lighting_block = _renderer_alloc(156) }
   if !_lighting_block { return false }
   def ptr buf = _lighting_block
   memset(buf, 0, 156)
   store32_f32(buf, exposure, 0)
   store32_f32(buf, float(tone), 4)
   store32_f32(buf, float(display), 8)
   if shadow && _store_mat4_cm(buf+12, sun_vp) { store32_f32(buf, float(_sun_depth+1), 76) }
   if depth { store32_f32(buf, peel ? -float(_view_depth+1) : float(_view_depth+1), 80) }
   store32_f32(buf, ao, 84)
   store32_f32(buf, bloom, 88)
   store32_f32(buf, sx, 92)
   store32_f32(buf, sy, 96)
   store32_f32(buf, sz, 100)
   store32_f32(buf, energy, 104)
   store32_f32(buf, red, 108)
   store32_f32(buf, green, 112)
   store32_f32(buf, blue, 116)
   ;; sunColor.w: 1 overcast, 0 open sky, -1-f a sky fill of f (buried halls).
   store32_f32(buf, overcast ? 1.0 : (sky_fill<0.999 ? -1.0-max(sky_fill,0.0) : 0.0), 120)
   if captured { store32_f32(buf, float(_reflection_source+1), 124) }
   store32_f32(buf, captured ? indirect : 0.0, 128)
   store32_f32(buf, captured && reflections ? 1.0 : 0.0, 132)
   store32_f32(buf, radius, 136)
   store32_f32(buf, sun_diameter, 140)
   if depth && captured && reflections { store32_f32(buf,float(screen_hiz.texture_id()+1),144) }
   store32_f32(buf,float(ao_mode),148)
   if !_shadow_cascade_block { _shadow_cascade_block=_renderer_alloc(160) }
   if _shadow_cascade_block {
      def ptr tail=_shadow_cascade_block
      memset(tail,0,160)
      def atlas=shadow_atlas.texture_id()
      if shadow && atlas>=0 && shadow_mode>0 && is_dict(cascades) &&
      _store_mat4_cm(tail,cascades.get("near",0)) && _store_mat4_cm(tail+64,cascades.get("mid",0)) {
         store32_f32(tail,float(cascades.get("split0",0.0)),128)
         store32_f32(tail,float(cascades.get("split1",0.0)),132)
         store32_f32(tail,float(cascades.get("blend0",0.0)),136)
         store32_f32(tail,float(cascades.get("blend1",0.0)),140)
         store32_f32(tail,float(atlas+1),144)
         store32_f32(tail,float(_shadow_w),148)
         store32_f32(tail,float(_shadow_h),152)
         store32_f32(tail,float(cascades.get("perspective",false) ? shadow_mode : -shadow_mode),156)
      }
   }
   if !_lighting_prev { _lighting_prev = zalloc(156) }
   if !_shadow_cascade_prev { _shadow_cascade_prev = zalloc(160) }
   mut bool changed = !_lighting_initialized || !_lighting_prev || !_shadow_cascade_prev
   if !changed {
      if memcmp(_lighting_block, _lighting_prev, 156) != 0 { changed = true }
      elif _shadow_cascade_block && memcmp(_shadow_cascade_block, _shadow_cascade_prev, 160) != 0 { changed = true }
   }
   def int frame_bit = 1 << int(_current_frame)
   if !changed {
      ;; Same lighting/cascade payload as the last configuration: each frame
      ;; slot keeps the last copied UBO contents, so only fill this slot when
      ;; its bit is not already live.
      if band(_scene_light_frame_mask, frame_bit) != 0 { return true }
      _scene_lights_dirty = true
      if _sync_scene_light_ubo() {
         _scene_lights_dirty = false
         _scene_light_frame_mask = _scene_light_frame_mask | frame_bit
         return true
      }
      return false
   }
   if _lighting_prev { memcpy(_lighting_prev, _lighting_block, 156) }
   if _shadow_cascade_prev {
      if _shadow_cascade_block { memcpy(_shadow_cascade_prev, _shadow_cascade_block, 160) }
      else { memset(_shadow_cascade_prev, 0, 160) }
   }
   _lighting_initialized = true
   _scene_light_frame_mask = 0
   _scene_lights_dirty = true
   if _sync_scene_light_ubo() {
      _scene_lights_dirty = false
      _scene_light_frame_mask = frame_bit
      return true
   }
   false
}

;; Two 72-byte image barriers, then one 88-byte VkImageCopy/VkImageBlit region.
fn _scene_capture_slab_bytes() int { 72 + 72 + 88 }

fn _capture_mip_levels(int w, int h) int {
   mut n = 1
   mut d = max(w, h)
   while d > 1 {
      d = d / 2
      n += 1
   }
   n
}

;; Downsamples capture level i-1 into level i with linear blits, leaving every
;; level in SHADER_READ_ONLY. Level 0 must be in TRANSFER_DST on entry.
fn _record_scene_capture_mips(any cb, any image, int w, int h, int levels, ?ptr bar, ?ptr region) any {
   mut sw, sh = w, h
   mut i = 1
   while i < levels {
      def dw, dh = max(1, sw / 2), max(1, sh / 2)
      VkImageMemoryBarrierColor(bar, image, VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_TRANSFER_READ_BIT,
         VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
      store32(bar, i - 1, 52)
      cmd_pipeline_barrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, 0, 0, 0, 1, bar)
      _store_present_blit_region(region, sw, sh, dw, dh)
      store32(region, i - 1, 4)
      store32(region, i, 44)
      cmd_blit_image(cb, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, region, VK_FILTER_LINEAR)
      sw, sh = dw, dh
      i += 1
   }
   ;; Levels 0..levels-2 are TRANSFER_SRC, the last one TRANSFER_DST.
   if levels > 1 {
      VkImageMemoryBarrierColor(bar, image, VK_ACCESS_TRANSFER_READ_BIT, VK_ACCESS_SHADER_READ_BIT,
         VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, 0, 1, levels - 1)
      cmd_pipeline_barrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0, 0, 0, 0, 0, 1, bar)
   }
   VkImageMemoryBarrierColor(bar, image, VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_SHADER_READ_BIT,
      VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
   store32(bar, levels - 1, 52)
   cmd_pipeline_barrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT, 0, 0, 0, 0, 0, 1, bar)
   0
}

mut _swapchain_image_views_count, _framebuffers_count, _command_buffers_count = 0, 0, 0
mut _image_available_semaphores_count, _render_finished_semaphores_count, _in_flight_fences_count = 0, 0, 0
mut _scene_light_frame_mask = 0
mut _trace_light_bind, _trace_light_detail, _trace_group, _trace_mat, _handles_valid = false, false, false, false, false
mut bool _frame_color_clear_override = false
mut bool _frame_load_color_pass = false
mut _proc_trace_next_sample_frame_vk = 0
mut _pending_resize_stamp_ns = 0
mut _resize_debounce_ms_cache = -1
mut _scene_light_tmp_slab = 0
mut _current_emissive_tex_word, _current_base_tex_word = 0x80000000, 0x80000000
mut _current_occlusion_tex_word, _current_normal_tex_word = 0x80000000, 0x80000000
mut _current_material_key = 0
mut _current_mat_slab_cache, _current_mat_slab_ptr = 0, 0
mut int _material_state_serial = 1
mut ?ptr _slab_mat_cache_ptr = 0
mut int _slab_mat_cache_vc = -1
mut int _slab_mat_cache_serial = -1
mut ptr _slab_mat_cache_bytes = 0
mut _flat_fast_on = -1
mut _material_state_no_sync = -1
mut _flat_cache_last_tex, _flat_cache_last_unlit = -2147483647, 0
mut _flat_cache_last_mat_ptr, _flat_cache_last_mat_key = 0, 0
mut _main_deletion_queue, _frame_deletion_queues = [], [[], [], [], []]
mut _draw_images, _draw_image_views, _draw_image_memories = [], [], []
mut _draw_image_views_count, _draw_image_format, _draw_extent_w, _draw_extent_h = 0, 0, 0, 0
mut _vk_offscreen_draw_mode = -1
mut _present_copy_slab, _present_dst_bar, _present_copy_region = 0, 0, 0
def _DQ_IMAGE_VIEW, _DQ_IMAGE_MEMORY = 1, 2
def VK_FORMAT_FEATURE_BLIT_SRC_BIT, VK_FORMAT_FEATURE_BLIT_DST_BIT = 0x00000400, 0x00000800

@inline
fn _backend_is_wayland_fast() bool {
   if _backend_is_wayland_cached < 0 { _backend_is_wayland_cached = (lib_uiw.backend() == "wayland") ? 1 : 0 }
   _backend_is_wayland_cached == 1
}

@inline
fn _backend_is_win32_fast() bool {
   if _backend_is_win32_cached < 0 { _backend_is_win32_cached = (lib_uiw.backend() == "win32") ? 1 : 0 }
   _backend_is_win32_cached == 1
}

fn _surface_wait_timeout_ns() int {
   #windows { return _WAYLAND_ACQUIRE_TIMEOUT_NS }
   #else { return _WAYLAND_ACQUIRE_TIMEOUT_NS }
   #endif
}

fn _pump_host_messages_if_needed() any {
   #windows { lib_uiw.poll_events() }
   #endif
}

fn _wait_for_fence_with_host_pump(any fence, int timeout_ns) int {
   store64_h(_ptr_fence, fence, 0)
   if !_backend_is_win32_fast() {
      return wait_for_fences(_device, 1, _ptr_fence, 1, timeout_ns)
   }
   mut elapsed = 0
   mut slice = 1000000
   if timeout_ns >= 0 && timeout_ns < slice { slice = timeout_ns }
   while true {
      _pump_host_messages_if_needed()
      def res = wait_for_fences(_device, 1, _ptr_fence, 1, slice)
      _pump_host_messages_if_needed()
      if !_same_int_value(res, VK_NOT_READY) && !_same_int_value(res, VK_TIMEOUT) { return res }
      if timeout_ns < 0 { return res }
      elapsed += slice
      if elapsed >= timeout_ns { return res }
      msleep(0)
   }
   VK_TIMEOUT
}

fn _vk_profile_every() int {
   ui_profile.env_int_cached("NY_VK_PROFILE_EVERY", 120, 1, 1000000)
}

fn _vk_deep_every() int {
   ui_profile.env_int_cached("NY_DEBUG_DEEP_EVERY", 60, 1, 1000000)
}

mut int _vk_profile_gen = 0
mut bool _vk_profile_on = false
mut int _last_flush_reason_tex = 0
mut int _last_flush_reason_pipe = 0
mut int _last_flush_reason_static = 0
mut int _last_flush_reason_special = 0
mut int _last_flush_reason_vertex_full = 0
mut bool _pc_full_valid = false
mut bool _pc_model_only_ok = false

@inline
fn _vk_profile_enabled() bool {
   def int gen = ui_profile.env_generation()
   if _vk_profile_gen != gen {
      _vk_profile_on = ui_profile.env_truthy_cached("NY_VK_PROFILE_TRACE") || ui_profile.render_introspect_enabled()
      _vk_profile_gen = gen
   }
   _vk_profile_on
}

fn _vk_frame_scratch_ready() bool {
   if _handles_valid { return true }
   _handle_ok(_ptr_fence) && _handle_ok(_ptr_img_idx) && _handle_ok(_ptr_bi) && _handle_ok(_ptr_clear) &&
   _handle_ok(_ptr_ri) && _handle_ok(_ptr_vp) && _handle_ok(_ptr_sci) && _handle_ok(_flush_off) &&
   _handle_ok(_flush_buf) && _handle_ok(_pc_buffer) && _handle_ok(_current_mvp) && _handle_ok(_current_model)
}

fn _vk_refresh_handles_valid() bool {
   _handles_valid = _handle_ok(_device) && _handle_ok(_render_pass) && _handle_ok(_ubo_map) && _handle_ok(_vertex_buffer) && _vk_frame_scratch_ready()
   _handles_valid
}

fn _vk_frame_targets_ready(any has_surface=-1) bool {
   def surface_live = int(has_surface) >= 0 ? bool(has_surface) : _has_valid_surface()
   if surface_live && !_handle_ok(_swapchain) { return false }
   if !_framebuffers_slab || !_cmd_bufs_slab || !_sem_avail_slab || !_sem_finish_slab || !_fences_slab { return false }
   if _framebuffers_count < 1
   || _command_buffers_count < 1
   || _image_available_semaphores_count < 1
   || _render_finished_semaphores_count < 1
   || _in_flight_fences_count < 1{
      return false
   }
   if _current_frame < 0 || _current_frame >= _command_buffers_count { return false }
   if _current_frame >= _image_available_semaphores_count
   || _in_flight_fences_count < _frames_in_flight(){
      return false
   }
   if _render_finished_semaphores_count < _swapchain_image_count { return false }
   if _offscreen_draw_enabled()
   && (_draw_image_views_count < _swapchain_image_count
      || _draw_images.len < _swapchain_image_count){
      return false
   }
   true
}

fn _vk_alloc_handle_slab(?ptr old, int count) ?ptr {
   _vk_stage("handle_slab.enter")
   if old {
      _vk_stage("handle_slab.free")
      __free(old)
   }
   _vk_stage("handle_slab.count")
   if count < 1 { return 0 }
   _vk_stage("handle_slab.alloc")
   def p = _renderer_alloc(count * 8)
   _vk_stage("handle_slab.memset")
   if p { memset(p, 0, count * 8) }
   _vk_stage("handle_slab.done")
   p
}

fn _vk_handle_slab_ready(any slab, int count, int idx) bool {
   if !slab || count < 1 || idx < 0 || idx >= count { return false }
   _handle_ok(load64_h(slab, int(idx) * 8))
}

fn _depth_format_supported(int fmt) bool {
   if !_physical_device || fmt <= 0 { return false }
   mut props = _renderer_alloc(16)
   get_physical_device_format_properties(_physical_device, fmt, props)
   def optimal = load32(props, 4)
   free(props)
   band(optimal, 0x00000200) != 0
}

fn _choose_depth_format() int {
   def candidates = [126, 124, 129]
   mut i = 0
   def candidates_n = candidates.len
   while i < candidates_n {
      def fmt = int(candidates[i])
      if _depth_format_supported(fmt) { return fmt }
      i += 1
   }
   126
}

fn _dq_flush_item(any item) bool {
   if !is_list(item) || item.len < 2 || _device == 0 { return false }
   def kind = int(item.get(0, 0))
   if kind == _DQ_IMAGE_VIEW {
      def view = item.get(1, 0)
      if view { destroy_image_view(_device, view, 0) }
      return true
   }
   if kind == _DQ_IMAGE_MEMORY {
      def image = item.get(1, 0)
      def memory = item.get(2, 0)
      if image { destroy_image(_device, image, 0) }
      if memory { free_memory(_device, memory, 0) }
      return true
   }
   false
}

fn _dq_flush(any queue) list {
   if !is_list(queue) { return [] }
   mut i = queue.len - 1
   while i >= 0 {
      _dq_flush_item(queue[i])
      i -= 1
   }
   []
}

fn _dq_push_main(int kind, any a, any b=0, any c=0) bool {
   if !is_list(_main_deletion_queue) { _main_deletion_queue = [] }
   _main_deletion_queue = _main_deletion_queue.append([kind, a, b, c])
   true
}

fn _flush_main_deletion_queue() bool {
   _main_deletion_queue = _dq_flush(_main_deletion_queue)
   true
}

fn _ensure_frame_deletion_queues() bool {
   if is_list(_frame_deletion_queues) && _frame_deletion_queues.len >= _frames_in_flight() { return true }
   _frame_deletion_queues = []
   mut i = 0
   while i < _frames_in_flight() {
      _frame_deletion_queues = _frame_deletion_queues.append([])
      i += 1
   }
   true
}

fn _flush_frame_deletion_queue(int frame_idx) bool {
   if !is_list(_frame_deletion_queues) || _frame_deletion_queues.len < _frames_in_flight() { _ensure_frame_deletion_queues() }
   def idx = int(frame_idx)
   if idx < 0 || idx >= _frame_deletion_queues.len { return false }
   def q = _frame_deletion_queues.get(idx, [])
   if !is_list(q) || q.len <= 0 { return true }
   _frame_deletion_queues[idx] = _dq_flush(q)
   true
}

fn _offscreen_draw_enabled() bool {
   if _vk_offscreen_draw_mode != -1 { return _vk_offscreen_draw_mode == 1 }
   if ui_profile.env_present_cached("NY_VK_OFFSCREEN_DRAW") {
      _vk_offscreen_draw_mode = ui_profile.env_truthy_cached("NY_VK_OFFSCREEN_DRAW") ? 1 : 0
   } else {
      _vk_offscreen_draw_mode = 0
   }
   _vk_offscreen_draw_mode == 1
}

fn _format_optimal_supports(int fmt, int feature) bool {
   if !_physical_device || fmt <= 0 { return false }
   mut props = _renderer_alloc(16)
   get_physical_device_format_properties(_physical_device, fmt, props)
   def optimal = load32(props, 4)
   free(props)
   band(optimal, feature) != 0
}

fn _choose_draw_image_format() int {
   if !_offscreen_draw_enabled() { return _swapchain_format }
   if common.env_lower("NY_VK_DRAW_IMAGE_FORMAT") == "swapchain" { return _swapchain_format }
   if _format_optimal_supports(VK_FORMAT_R16G16B16A16_SFLOAT, VK_FORMAT_FEATURE_BLIT_SRC_BIT) &&
   _format_optimal_supports(_swapchain_format, VK_FORMAT_FEATURE_BLIT_DST_BIT){
      return VK_FORMAT_R16G16B16A16_SFLOAT
   }
   _swapchain_format
}

fn _prepare_draw_image_format() bool {
   _draw_image_format = _choose_draw_image_format()
   if _draw_image_format <= 0 { _draw_image_format = _swapchain_format }
   true
}

fn _render_color_format() int {
   if _offscreen_draw_enabled() {
      if _draw_image_format <= 0 { _prepare_draw_image_format() }
      return _draw_image_format
   }
   _swapchain_format
}

fn _format_is_srgb(int fmt) bool {
   texture_format_is_srgb(fmt)
}

fn _srgb_to_linear_channel(any x) f64 {
   mut c = float(x)
   if c <= 0.0 { return 0.0 }
   if c >= 1.0 { return 1.0 }
   if c <= 0.04045 { return c / 12.92 }
   float(__flt_pow((c + 0.055) / 1.055, 2.4))
}

fn _clear_color_channel(any x) f64 {
   _format_is_srgb(_render_color_format()) ? _srgb_to_linear_channel(x) : float(x)
}

fn _render_final_color_layout() int {
   if _offscreen_draw_enabled() { return VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL }
   _has_valid_surface() ? VK_IMAGE_LAYOUT_PRESENT_SRC_KHR : VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
}

fn _frame_draw_image() any {
   if _offscreen_draw_enabled() { return _draw_images.get(_image_index, 0) }
   _swapchain_images.get(_image_index, 0)
}

fn _frame_draw_image_pass_layout() int { _render_final_color_layout() }
mut _vk_debug_verbose = -1
mut _vk_debug_basic = 0
mut _vk_begin_false_logs = 0
mut _vk_debug_stage = ""
mut int _vk_stage_trace_gen = 0
mut bool _vk_stage_trace_on = false
mut int _vk_env_cache_gen = -1
mut int _vk_frame_sleep_ms_cached = 0
mut bool _vk_trace_proc_cached = false
mut bool _vk_reverse_z_cached = false
mut bool _flat_pc_cache_default = true

fn _vk_refresh_frame_env_cache() {
   def int gen = ui_profile.env_generation()
   if _vk_env_cache_gen == gen { return }
   _vk_env_cache_gen = gen
   _vk_stage_trace_gen = gen
   _vk_stage_trace_on = ui_profile.env_truthy_cached("NY_VK_STAGE_TRACE")
   _vk_profile_gen = gen
   _vk_profile_on = ui_profile.env_truthy_cached("NY_VK_PROFILE_TRACE") || ui_profile.render_introspect_enabled()
   _flush_diag_gen = gen
   _flush_diag_on = ui_profile.env_truthy_cached("NY_GLTF_FORCE_GROUP_DIAG") || ui_profile.env_truthy_cached("NY_VK_PIPE_TRACE")
   _vk_frame_sleep_ms_cached = ui_profile.env_present_cached("NY_VK_FRAME_SLEEP_MS") ? ui_profile.env_int_cached("NY_VK_FRAME_SLEEP_MS", 0, 0, 64) : 0
   _vk_trace_proc_cached = ui_profile.trace_process_enabled()
   _vk_reverse_z_cached = common.reverse_depth()
   _flat_fast_env_gen = gen
   _flat_fast_on = common.env_toggle("NY_VK_FLAT_FAST_ON", true) ? 1 : 0
   _fr_prof_env_gen = gen
   _fr_prof_env_on = ui_profile.env_truthy_cached("NY_UI_PERF_TEST")
   _scene_fast_trace_gen = gen
   _scene_fast_trace_cached_flag = ui_profile.env_truthy_cached("NY_SCENE_FAST_TRACE")
   _flat_pc_cache_default = ui_profile.env_toggle_cached("NY_VK_FLAT_PC_CACHE", true)
}

@inline
@jit
fn _vk_stage(str stage) bool {
   if !_vk_stage_trace_on { return true }
   _vk_debug_stage = stage
   ui_profile.print_text("[gfx:vulkan:stage] " + _vk_debug_stage)
   true
}

fn debug_stage() str {
   "Runs the debug stage operation."
   _vk_debug_stage
}

fn _vk_begin_trace_enabled() bool { _vk_debug_basic == 1 || vk_state._debug_gfx_enabled || ui_profile.env_truthy_cached("NY_VK_BEGIN_TRACE") }
mut int _swapchain_lost_since_ns = 0
mut int _swapchain_lost_retry_ns = 0

fn _vk_begin_false(str reason) bool {
   if _vk_begin_trace_enabled() && _vk_begin_false_logs < 48 {
      _vk_begin_false_logs += 1
      ui_profile.print_text("[gfx:vulkan] begin_frame false reason=" + reason +
         " frame=" + to_str(_current_frame) +
         " image=" + to_str(_image_index) +
         " extent=" + to_str(_swapchain_extent_w) + "x" + to_str(_swapchain_extent_h) +
         " pending=" + to_str(_swapchain_recreate_pending) +
         " swap_imgs=" + to_str(_swapchain_image_count) +
         " fb=" + to_str(_framebuffers_count) +
         " cmd=" + to_str(_command_buffers_count) +
         " sem=" + to_str(_image_available_semaphores_count) +
         " fence=" + to_str(_in_flight_fences_count))
   }
   false
}

fn _vk_validation_enabled() bool {
   ui_profile.env_truthy_cached("NY_VK_VALIDATION")
}

fn _debug_deep() bool {
   if _vk_deep_debug == -1 { _vk_deep_debug = ui_profile.debug_deep_enabled() ? 1 : 0 }
   _vk_deep_debug == 1
}

fn _vk_deep_should_emit(int frame) bool {
   (int(frame) % _vk_deep_every()) == 0
}

fn _vk_init_trace_enabled() bool {
   if _debug_deep() { return true }
   ui_profile.env_truthy_cached("NY_VK_INIT_TRACE")
}

fn _vk_init_trace(str stage, any t0) any {
   _pump_host_messages_if_needed()
   if !_vk_init_trace_enabled() { return 0.0 }
   def ms = ui_profile.elapsed_ms(t0)
   ui_profile.print_text("[vk:init] " + stage + "=" + to_str(ms) + "ms")
   ms
}

fn _resize_debounce_ms() int {
   if _resize_debounce_ms_cache < 0 {
      _resize_debounce_ms_cache = ui_profile.env_int_cached("NY_VK_RESIZE_DEBOUNCE_MS", 24, 0, 1000)
   }
   _resize_debounce_ms_cache
}

fn _resize_debounce_waiting(bool force) bool {
   if force || _pending_resize_stamp_ns <= 0 { return false }
   def ms = _resize_debounce_ms()
   if ms <= 0 { return false }
   (float(ticks() - _pending_resize_stamp_ns) / 1000000.0) < float(ms)
}

fn _schedule_swapchain_recreate(bool force=false) bool {
   if _pending_resize_w <= 0 { _pending_resize_w = _swapchain_extent_w }
   if _pending_resize_h <= 0 { _pending_resize_h = _swapchain_extent_h }
   if _pending_resize_stamp_ns <= 0 { _pending_resize_stamp_ns = ticks() }
   _swapchain_recreate_pending = true
   if force { _swapchain_recreate_force = true }
   _suboptimal_recreate_attempted = false
   true
}

mut list _portal_images=[]

;; World gates: while set, draws keep only what lies on the positive side of
;; an upright plane (heading of its normal, distance), in lit.frag.
mut int _portal_clip=0
mut f64 _portal_clip_a=0.0,_portal_clip_d=0.0

fn portal_clip(bool enabled,f64 heading,f64 distance) {
   if _vertex_offset != _last_flush_offset { _flush() }
   _portal_clip=enabled ? 0x08000000 : 0
   _portal_clip_a=heading _portal_clip_d=distance
   _pc_dirty=true _pc_model_only_ok=false
}

;; The block world reaches thirty kilometres. Its vertices write reversed
;; depth from the lens planes alone, which equals what every other draw gets
;; through the flipped viewport but keeps all 24 bits far away.
mut bool _block_on=false
mut f64 _lens_near=0.0,_lens_far=0.0,_block_near=0.0,_block_far=0.0
mut int _block_noise=0xffff,_block_info=0

fn set_lens(f64 near,f64 far) { _lens_near=near _lens_far=far }

fn _depth_viewport(bool flipped) {
   if !_current_frame_cb { return }
   store32_f32(_ptr_vp,0.0,0) store32_f32(_ptr_vp,float(_swapchain_extent_h),4)
   store32_f32(_ptr_vp,float(_swapchain_extent_w),8) store32_f32(_ptr_vp,-float(_swapchain_extent_h),12)
   store32_f32(_ptr_vp,flipped ? 1.0 : 0.0,16) store32_f32(_ptr_vp,flipped ? 0.0 : 1.0,20)
   cmd_set_viewport(_current_frame_cb,0,1,_ptr_vp)
}

fn block_view(bool enabled,int noise,int info) {
   if _vertex_offset != _last_flush_offset { _flush() }
   if _block_on && _block_near>0.0 { _depth_viewport(true) }
   _block_on=enabled _block_noise=noise _block_info=info _block_near=0.0 _block_far=0.0
   if enabled && _vk_reverse_z_cached && _current_mvp {
      ;; Rows 2 and 3 of a perspective matrix are parallel; their ratio and
      ;; offset give the planes. Prefer the exact ones when they agree.
      def ptr m=_current_mvp
      def f64 x=load32_f32(m,12),y=load32_f32(m,28),z=load32_f32(m,44),w=load32_f32(m,60),l=x*x+y*y+z*z
      if l>0.25 {
         def f64 a=(x*load32_f32(m,8)+y*load32_f32(m,24)+z*load32_f32(m,40))/l,n=a*w-load32_f32(m,56)
         if _lens_near>0.0 && n>_lens_near*0.94 && n<_lens_near*1.06 { _block_near=_lens_near _block_far=_lens_far }
         elif n>0.0 && a>1.0 { _block_near=n _block_far=n*a/(a-1.0) }
         if _block_near>0.0 { _depth_viewport(false) }
      }
   }
   _pc_dirty=true _pc_model_only_ok=false
}

fn portal_current(int slot) int {
   slot>=0 && slot<_portal_images.len ? int(_portal_images[slot]) : -1
}

fn portal_release() {
   for id in _portal_images { if int(id)>=0 { destroy_texture(int(id)) } }
   _portal_images=[]
}

;; Dedicated single-level targets. Ordinary transmission and scope copies
;; must never overwrite a neighbouring aperture. Swapchain teardown owns
;; invalidation, including size and colour-format changes.
fn portal_capture(int slot) int {
   if slot<0 || slot>=3 || _geometry_pass!=0 || !vk_state.frame_open() { return -1 }
   if _portal_images.len==0 { _portal_images=[-1,-1,-1] }
   mut int id=int(_portal_images[slot])
   if id<0 {
      id=create_texture_ex(_swapchain_extent_w,_swapchain_extent_h,0,_render_color_format(),1,33071,33071,false)
      if id<0 { return -1 }
      bindless_sync_texture_slot(id)
      _portal_images[slot]=id
   }
   _copy_frame_attachment(id,1,false) ? id : -1
}

fn _destroy_scene_color_capture_tex() any {
   _scene_mips_ready = false
   if _scene_color_capture_tex_id >= 0 { destroy_texture(_scene_color_capture_tex_id) }
   if _solid_capture_tex_id >= 0 { destroy_texture(_solid_capture_tex_id) }
   _scene_color_capture_tex_id = -1
   _active_scene_color_tex_id = -1
   _solid_capture_tex_id = -1
   _solid_capture_format = 0
   _solid_capture_key = -1
   _scene_color_capture_w = 0
   _scene_color_capture_h = 0
   0
}

fn _env_linear_word(int tex_id) int {
   if tex_id < 0 { return 0 }
   def fmt = texture_format(tex_id)
   (fmt == 97 || fmt == 143 || fmt == 144 || _format_is_srgb(fmt)) ? 0x00400000 : 0
}

fn _packed_env_spec_word() int {
   _current_env_spec_tex_id < 0 ? -1 : (_current_env_spec_tex_id | _env_linear_word(_current_env_spec_tex_id))
}

fn _packed_env_scene_word() int {
   if _active_scene_color_tex_id >= 0 {
      def scene_word = band(_active_scene_color_tex_id + 1, 0x7ff)
      def env_word = (_current_env_tex_id >= 0) ? band(_current_env_tex_id + 1, 0x7ff) : 0
      return bor(0x80000000, bor(scene_word, bshl(env_word, 11))) | _env_linear_word(_current_env_tex_id)
   }
   _current_env_tex_id < 0 ? -1 : (_current_env_tex_id | _env_linear_word(_current_env_tex_id))
}

fn _ensure_scene_color_capture_tex() bool {
   if _swapchain_extent_w <= 0 || _swapchain_extent_h <= 0 { return false }
   def capture_format = _render_color_format()
   if _scene_color_capture_tex_id >= 0 {
      def tex_obj = _textures.get(_scene_color_capture_tex_id, 0)
      if is_dict(tex_obj) &&
      _scene_color_capture_w == _swapchain_extent_w &&
      _scene_color_capture_h == _swapchain_extent_h &&
      int(tex_obj.get("format", 0)) == capture_format {
         return true
      }
   }
   _destroy_scene_color_capture_tex()
   ;; Full mip chain: rough transmission samples blurrier levels (built by
   ;; _record_scene_capture_mips on transmission captures).
   def tex_id = create_texture_ex(_swapchain_extent_w, _swapchain_extent_h, 0, capture_format, 1, 33071, 33071, true)
   if tex_id < 0 { return false }
   _scene_color_capture_tex_id = tex_id
   _scene_color_capture_w = _swapchain_extent_w
   _scene_color_capture_h = _swapchain_extent_h
   _scene_color_capture_levels = _capture_mip_levels(_swapchain_extent_w, _swapchain_extent_h)
   bindless_sync_texture_slot(tex_id)
   true
}

fn _begin_load_render_pass() bool {
   if !vk_state.frame_open() { return false }
   if !_handle_ok(_render_pass_load) { return false }
   if !_vk_handle_slab_ready(_framebuffers_slab, _framebuffers_count, _image_index) { return false }
   def fb = load64_h(_framebuffers_slab, _image_index * 8)
   if !_handle_ok(fb) { return false }
   _open_pass(_render_pass_load, fb, _swapchain_extent_w, _swapchain_extent_h)
   if _clip_sw >= 0 { _=_apply_scissor_rect_i32(0, 0, _swapchain_extent_w, _swapchain_extent_h) }
   true
}

fn _open_pass(handle pass, handle fb, int width, int height, int clears=0, any values=0) {
   store32(_ptr_ri, VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO, 0)
   store64_h(_ptr_ri, 0, 8)
   store64_h(_ptr_ri, pass, 16)
   store64_h(_ptr_ri, fb, 24)
   store32(_ptr_ri, 0, 32)
   store32(_ptr_ri, 0, 36)
   store32(_ptr_ri, width, 40)
   store32(_ptr_ri, height, 44)
   store32(_ptr_ri, clears, 48)
   store64_h(_ptr_ri, values, 56)
   cmd_begin_render_pass(_current_frame_cb, _ptr_ri, 0)
   store32_f32(_ptr_vp, 0.0, 0)
   store32_f32(_ptr_vp, float(height), 4)
   store32_f32(_ptr_vp, float(width), 8)
   store32_f32(_ptr_vp, -float(height), 12)
   def reversed_depth=_vk_reverse_z_cached
   store32_f32(_ptr_vp, reversed_depth ? 1.0 : 0.0, 16)
   store32_f32(_ptr_vp, reversed_depth ? 0.0 : 1.0, 20)
   cmd_set_viewport(_current_frame_cb, 0, 1, _ptr_vp)
   store32(_ptr_sci, 0, 0)
   store32(_ptr_sci, 0, 4)
   store32(_ptr_sci, width, 8)
   store32(_ptr_sci, height, 12)
   cmd_set_scissor(_current_frame_cb, 0, 1, _ptr_sci)
   _active_scissor_x, _active_scissor_y = 0, 0
   _active_scissor_w, _active_scissor_h = width, height
   _last_bound_pipe = 0
   _last_bound_ds = 0
   _last_bound_ubo_ds = 0
   _last_static_vbo = 0
   _last_static_vbo_off = 0
   _last_static_ibuf = 0
   _last_static_ibuf_off = -1
   _last_static_ibuf_type = -1
   _last_line_width = -1.0
   _dynamic_vbo_bound = false
   _pc_dirty = true
}

fn set_next_frame_load_color(bool enabled) any {
   "Requests the next begin_frame to load the existing color attachment instead of clearing it."
   _next_begin_load_color = enabled ? true : false
}

;; A clip every scissor is intersected with (w<0: none): a picture-in-picture
;; view (a rifle scope) redraws the world into one rectangle, and the
;; overlay resets inside that pass must not reopen the whole frame.
mut int _clip_sx=0
mut int _clip_sy=0
mut int _clip_sw= -1
mut int _clip_sh= -1

@jit
fn _apply_scissor_rect_i32(int x, int y, int w, int h) bool {
   if !vk_state.frame_open() || !_current_frame_cb { return false }
   ;; The sun map is always drawn whole, whatever part of the window is open.
   if _shadow_open { return true }
   mut sx, sy = int(x), int(y)
   mut sw, sh = int(w), int(h)
   if sx < 0 {
      sw += sx
      sx = 0
   }
   if sy < 0 {
      sh += sy
      sy = 0
   }
   if sw < 0 { sw = 0 }
   if sh < 0 { sh = 0 }
   if sx > _swapchain_extent_w { sx = _swapchain_extent_w }
   if sy > _swapchain_extent_h { sy = _swapchain_extent_h }
   if sx + sw > _swapchain_extent_w { sw = max(0, _swapchain_extent_w - sx) }
   if sy + sh > _swapchain_extent_h { sh = max(0, _swapchain_extent_h - sy) }
   if _clip_sw >= 0 {
      def int x1 = min(sx + sw, _clip_sx + _clip_sw)
      def int y1 = min(sy + sh, _clip_sy + _clip_sh)
      sx = max(sx, _clip_sx)
      sy = max(sy, _clip_sy)
      sw = max(0, x1 - sx)
      sh = max(0, y1 - sy)
   }
   if sx == _active_scissor_x && sy == _active_scissor_y && sw == _active_scissor_w && sh == _active_scissor_h { return true }
   if _vertex_offset != _last_flush_offset { _flush() }
   store32(_ptr_sci, sx, 0)
   store32(_ptr_sci, sy, 4)
   store32(_ptr_sci, sw, 8)
   store32(_ptr_sci, sh, 12)
   cmd_set_scissor(_current_frame_cb, 0, 1, _ptr_sci)
   _active_scissor_x, _active_scissor_y = sx, sy
   _active_scissor_w, _active_scissor_h = sw, sh
   true
}

fn scissor_rect_unchanged(int x, int y, int w, int h) bool {
   "Reports whether an integer scissor rectangle matches the active Vulkan scissor."
   if !vk_state.frame_open() || !_current_frame_cb { return false }
   mut sx, sy = int(x), int(y)
   mut sw, sh = int(w), int(h)
   if sx < 0 {
      sw += sx
      sx = 0
   }
   if sy < 0 {
      sh += sy
      sy = 0
   }
   if sw < 0 { sw = 0 }
   if sh < 0 { sh = 0 }
   if sx > _swapchain_extent_w { sx = _swapchain_extent_w }
   if sy > _swapchain_extent_h { sy = _swapchain_extent_h }
   if sx + sw > _swapchain_extent_w { sw = max(0, _swapchain_extent_w - sx) }
   if sy + sh > _swapchain_extent_h { sh = max(0, _swapchain_extent_h - sy) }
   sx == _active_scissor_x && sy == _active_scissor_y && sw == _active_scissor_w && sh == _active_scissor_h
}

fn set_scissor_rect(int x, int y, int w, int h) bool {
   "Applies a clipped scissor rectangle for subsequent draw calls."
   _apply_scissor_rect_i32(x, y, w, h)
}

fn reset_scissor_rect() bool {
   "Restores scissor to the full swapchain extent."
   _apply_scissor_rect_i32(0, 0, _swapchain_extent_w, _swapchain_extent_h)
}

fn set_scissor_clip(int x, int y, int w, int h) bool {
   "Intersects every later scissor with this rectangle; w<0 removes the clip."
   if w < 0 || h < 0 {
      _clip_sw = -1
      _clip_sh = -1
   } else {
      _clip_sx, _clip_sy = x, y
      _clip_sw, _clip_sh = w, h
   }
   _apply_scissor_rect_i32(0, 0, _swapchain_extent_w, _swapchain_extent_h)
}

fn invalidate_pc() {
   "A draw pushed bytes outside the shared constant state: push all of it next time."
   _pc_dirty = true
   _pc_full_valid = false
}

mut ?ptr _meadow_pcs_scratch = 0
mut bool _meadow_blades_warmed = false

fn meadow_ready() bool {
   meadow_pipelines_ready() && _meadow_blades_warmed
}

fn warm_meadow_step() int {
   "Warm one meadow pipeline (or the blade compute program) per frame. Returns 1 ready, 0 in progress, -1 unavailable."
   if meadow_ready() { return 1 }
   def int p = warm_meadow_pipeline_step()
   if p <= 0 { return p }
   if !_meadow_blades_warmed {
      _=blades.ready()
      _meadow_blades_warmed = true
   }
   1
}

fn meadow_blades(list near, list mid) int {
   "Cull the near and mid grass bands on the GPU. Returns the record address, or 0 to draw them directly."
   if _geometry_pass != 0 || !vk_state.frame_open() || !_current_frame_cb || _use_custom_pc { return 0 }
   ;; A short matrix could leave a previous pass's mode in the push
   ;; constants. The compute shader also uses this field to select writes.
   if near.len!=18 || mid.len!=18 || float(near[7])!=1.0 || float(mid[7])!=2.0 { return 0 }
   if !_scene_light_ubo_slab || !blades.ready() { return 0 }
   if !_meadow_pcs_scratch { _meadow_pcs_scratch = zalloc(512) }
   def ?ptr pcs = _meadow_pcs_scratch
   if !pcs { return 0 }
   ;; Stage each band's constants exactly as its draw would push them.
   set_model_matrix(near)
   _pc_dirty = true
   _sync_pc()
   memcpy(pcs, _pc_buffer, 256)
   set_model_matrix(mid)
   _pc_dirty = true
   _sync_pc()
   memcpy(pcs + 256, _pc_buffer, 256)
   _flush()
   cmd_end_render_pass(_current_frame_cb)
   ;; scene.sun sits at byte 480 of the std140 scene block (display.glsl).
   def bool ok = blades.record(_current_frame_cb, pcs, pcs + 256, _scene_light_ubo_slab + 480, _total_frames)
   invalidate_pc()
   _begin_load_render_pass()
   ok ? blades.address() : 0
}

fn meadow_sky(list frame_mat) bool {
   "Compute the 6 frame-constant sky/sun/light vec4s (FRAME_SKY) once per frame without full blade culling."
   if _geometry_pass != 0 || !vk_state.frame_open() || !_current_frame_cb || _use_custom_pc { return false }
   if frame_mat.len!=18 || !_scene_light_ubo_slab { return false }
   if !_meadow_pcs_scratch { _meadow_pcs_scratch = zalloc(512) }
   def ?ptr pcs = _meadow_pcs_scratch
   if !pcs { return false }
   set_model_matrix(frame_mat)
   _pc_dirty = true
   _sync_pc()
   memcpy(pcs, _pc_buffer, 256)
   _flush()
   cmd_end_render_pass(_current_frame_cb)
   def bool ok = blades.record_sky_only(_current_frame_cb, pcs, _scene_light_ubo_slab + 480, _total_frames)
   invalidate_pc()
   _begin_load_render_pass()
   ok
}

fn grains_step(ptr params, int frame, int substeps) bool {
   "Advance the granular station one frame: break the main pass, record its compute substeps, resume."
   if _geometry_pass != 0 || !vk_state.frame_open() || !_current_frame_cb || _use_custom_pc { return false }
   if !grains.live() { return false }
   _flush()
   cmd_end_render_pass(_current_frame_cb)
   def bool ok = grains.record(_current_frame_cb, params, frame, substeps)
   invalidate_pc()
   _begin_load_render_pass()
   ok
}

fn _capture_levels(bool base_only) int {
   ;; Initialize every subresource in the bindless view once. FXAA and
   ;; temporal resolves read only LOD 0. Transmission always refreshes all.
   base_only && _scene_mips_ready ? 1 : _scene_color_capture_levels
}

fn capture_scene_color_resume_pass(bool base_only=false) bool {
   "Capture scene color, optionally updating only the full resolution level."
   ;; Inside a picture-in-picture clip the capture taken before it stands:
   ;; recapturing would copy the half-drawn inset over the frame outside it.
   if _clip_sw >= 0 && _active_scene_color_tex_id >= 0 { return true }
   if _geometry_pass != 0 || !vk_state.frame_open() || !_current_frame_cb { return false }
   if !_ensure_scene_color_capture_tex() { return false }
   return _copy_frame_attachment(_scene_color_capture_tex_id, _capture_levels(base_only), true)
}

fn peel_prepare(int layers) bool {
   if !temporal_depth_available() || _geometry_pass!=0 || !vk_state.frame_open() ||
   _is_wireframe || !_bindless_ds { return false }
   if !_get_mesh_opaque_pipeline() || !_get_mesh_opaque_nocull_pipeline() ||
   !_get_mesh_opaque_nocull_flip_pipeline() { return false }
   peel.prepare(_swapchain_extent_w,_swapchain_extent_h,_render_color_format(),layers)
}

fn peel_layer_begin(int previous) bool {
   if previous>=1024 || previous< -1 || !vk_state.frame_open() || _geometry_pass!=0 { return false }
   _flush()
   _peel_draw_word=0x20000000 | ((previous+1)<<16)
   _pc_model_only_ok=false
   _pc_dirty=true
   clear(0.0,0.0,0.0,0.0)
   clear_depth()
   true
}

fn peel_layer_end() {
   _flush()
   _peel_draw_word=0
   _pc_model_only_ok=false
   _pc_dirty=true
}

fn peel_capture(int color,int depth) bool {
   if !temporal_depth_available() || _geometry_pass!=0 || !vk_state.frame_open() ||
   _peel_draw_word!=0 { return false }
   def target=_textures.get(depth,0)
   if !is_dict(target) || int(target.get("format",0))!=100 { return false }
   _copy_frame_attachment(color,1,false,0,target.get("image",0),peel.buffer(),peel.scratch())
}

fn temporal_depth_available() bool {
   _temporal_depth_transfer && _cfg_msaa == 1 && _depth_format == 126 && !!_depth_image
}

fn temporal_color_format() int { _render_color_format() }

fn capture_temporal_scene(int depth_slot, handle buffer, ptr scratch) bool {
   "Capture completed scene color and actual D32 depth, then resume drawing."
   if !temporal_depth_available() || _geometry_pass != 0 || !vk_state.frame_open() ||
   !_current_frame_cb || !buffer || !scratch || depth_slot < 0 { return false }
   def target = _textures.get(depth_slot, 0)
   if !is_dict(target) || int(target.get("format",0)) != 100 ||
   int(target.get("width",0)) != _swapchain_extent_w ||
   int(target.get("height",0)) != _swapchain_extent_h { return false }
   def image = target.get("image",0)
   if !_handle_ok(image) || !_ensure_scene_color_capture_tex() { return false }
   _copy_frame_attachment(_scene_color_capture_tex_id, _capture_levels(true), true, 0, image, buffer, scratch)
}

fn capture_temporal_history(int target) bool {
   "Save the resolved scene only, never the later UI, to a history image."
   if _geometry_pass != 0 || !vk_state.frame_open() { return false }
   def tex = _textures.get(target, 0)
   if !is_dict(tex) || int(tex.get("format",0)) != _render_color_format() ||
   int(tex.get("width",0)) != _swapchain_extent_w ||
   int(tex.get("height",0)) != _swapchain_extent_h { return false }
   _copy_frame_attachment(target, 1, false)
}

fn _copy_frame_attachment(int target, int levels, bool use_for_transmission, int revision=0,
   any temporal_depth=0, any temporal_buffer=0, any temporal_scratch=0, bool screen_reduce=false,int shadow_tile=-1,bool shadow_variance=false,int shadow_flush=-1) bool {
   if target < 0 || !_current_frame_cb || !vk_state.frame_open() { return false }
   def tex_obj = _textures.get(target, 0)
   if !is_dict(tex_obj) { return false }
   def dst_image = tex_obj.get("image", 0)
   if !_handle_ok(dst_image) { return false }
   def bool sun=_shadow_open
   def src_image = sun ? _shadow_color : _frame_draw_image()
   def int full_w=sun ? _shadow_w : _swapchain_extent_w,full_h=sun ? _shadow_h : _swapchain_extent_h
   if !_handle_ok(src_image) { return false }
   ;; Fail before ending the current pass, including on scratch allocation
   ;; or an unavailable resume target. AA must leave the scene drawable.
   if !_handle_ok(_render_pass_load) || !_vk_handle_slab_ready(_framebuffers_slab, _framebuffers_count, _image_index) { return false }
   if !_handle_ok(load64_h(_framebuffers_slab, _image_index * 8)) { return false }
   if !_scene_capture_slab {
      _scene_capture_slab = _renderer_alloc(_scene_capture_slab_bytes())
      if !_scene_capture_slab { return false }
      memset(_scene_capture_slab, 0, _scene_capture_slab_bytes())
      _scene_capture_src_bar = _scene_capture_slab
      _scene_capture_dst_bar = _scene_capture_slab + 72
      _scene_capture_copy_region = _scene_capture_slab + 144
   }
   def src_bar = _scene_capture_src_bar
   def dst_bar = _scene_capture_dst_bar
   def copy_region = _scene_capture_copy_region
   if !src_bar || !dst_bar || !copy_region { return false }
   if use_for_transmission && target == _scene_color_capture_tex_id &&
   !temporal_depth && !screen_reduce && shadow_tile < 0 && !shadow_variance &&
   vk_state._frame_draw_calls == 0 && vk_state._frame_static_draw_calls == 0 &&
   vk_state._frame_dynamic_draw_calls == 0 && vk_state._frame_indexed_draw_calls == 0 &&
   _vertex_offset == 0 && _last_flush_offset == 0 &&
   !_frame_color_clear_override && !_frame_load_color_pass &&
   ui_profile.env_toggle_cached("NY_VK_CAPTURE_CLEAR_FAST", true) {
      ;; Nothing has been drawn this frame, so the scene color is exactly the
      ;; frame clear color. Immediate-vertex passes such as the skybox do not
      ;; bump the draw counters, so require an empty vertex stream too.
      def int capture_fmt = _render_color_format()
      if (capture_fmt == 37 || capture_fmt == 43 || capture_fmt == 44 || capture_fmt == 50) &&
      ui_profile.env_toggle_cached("NY_VK_CAPTURE_SOLID_FAST", true) {
         ;; A solid frame clear color can be sampled from a cached 1x1 texture,
         ;; leaving the current render pass open instead of ending it to copy
         ;; or clear the full capture mip chain.
         def int cr = int(clamp(_clear_r, 0.0, 1.0) * 255.0 + 0.5)
         def int cg = int(clamp(_clear_g, 0.0, 1.0) * 255.0 + 0.5)
         def int cb = int(clamp(_clear_b, 0.0, 1.0) * 255.0 + 0.5)
         def int ca = int(clamp(_clear_a, 0.0, 1.0) * 255.0 + 0.5)
         def bool bgra = capture_fmt == 44 || capture_fmt == 50
         def int key = (bgra ? (cb << 16) | (cg << 8) | cr : (cr << 16) | (cg << 8) | cb) | (ca << 24)
         if _solid_capture_tex_id < 0 || _solid_capture_format != capture_fmt {
            if _solid_capture_tex_id >= 0 { destroy_texture(_solid_capture_tex_id) }
            def px = _renderer_alloc(4)
            store8(px, bgra ? cb : cr, 0)
            store8(px, cg, 1)
            store8(px, bgra ? cr : cb, 2)
            store8(px, ca, 3)
            _solid_capture_tex_id = create_texture_ex(1, 1, px, capture_fmt)
            free(px)
            _solid_capture_format = capture_fmt
            _solid_capture_key = -1
         }
         if _solid_capture_tex_id >= 0 {
            if _solid_capture_key != key {
               def px = _renderer_alloc(4)
               store8(px, bgra ? cb : cr, 0)
               store8(px, cg, 1)
               store8(px, bgra ? cr : cb, 2)
               store8(px, ca, 3)
               if update_texture_rect(_solid_capture_tex_id, 0, 0, 1, 1, px) {
                  _solid_capture_key = key
               }
               free(px)
            }
            _active_scene_color_tex_id = _solid_capture_tex_id
            _pc_dirty = true
            return true
         }
      }
      ;; Otherwise clear every capture mip directly instead of copying the
      ;; attachment and blitting the full mip chain.
      def capture_levels = max(1, levels)
      _flush()
      cmd_end_render_pass(_current_frame_cb)
      VkImageMemoryBarrierColor(dst_bar,
         dst_image,
         0,
         VK_ACCESS_TRANSFER_WRITE_BIT,
         VK_IMAGE_LAYOUT_UNDEFINED,
         VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
         0,
         1,
         capture_levels)
      cmd_pipeline_barrier(_current_frame_cb,
         VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
         VK_PIPELINE_STAGE_TRANSFER_BIT,
         0, 0, 0, 0, 0, 1, dst_bar)
      def clear_range = copy_region
      def clear_color = copy_region + 20
      memset(clear_range, 0, 36)
      store32(clear_range, VK_IMAGE_ASPECT_COLOR_BIT, 0)
      store32(clear_range, 0, 4)
      store32(clear_range, capture_levels, 8)
      store32(clear_range, 0, 12)
      store32(clear_range, 1, 16)
      store32_f32(clear_color, _clear_color_channel(_clear_r), 0)
      store32_f32(clear_color, _clear_color_channel(_clear_g), 4)
      store32_f32(clear_color, _clear_color_channel(_clear_b), 8)
      store32_f32(clear_color, _clear_a, 12)
      cmd_clear_color_image(_current_frame_cb, dst_image,
         VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, clear_color, 1, clear_range)
      VkImageMemoryBarrierColor(dst_bar,
         dst_image,
         VK_ACCESS_TRANSFER_WRITE_BIT,
         VK_ACCESS_SHADER_READ_BIT,
         VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
         VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
         0,
         1,
         capture_levels)
      cmd_pipeline_barrier(_current_frame_cb,
         VK_PIPELINE_STAGE_TRANSFER_BIT,
         VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT,
         0, 0, 0, 0, 0, 1, dst_bar)
      if use_for_transmission { _active_scene_color_tex_id = target }
      _pc_dirty = true
      _begin_load_render_pass()
      return true
   }
   _flush()
   cmd_end_render_pass(_current_frame_cb)
   _shadow_open=false
   if revision > 0 { visibility.record_depth(_current_frame_cb, _depth_image, _current_mvp, revision) }
   if temporal_depth {
      temporal_capture.record(_current_frame_cb, _depth_image, temporal_depth, temporal_buffer,
         temporal_scratch, _swapchain_extent_w, _swapchain_extent_h)
   }
   ;; Colour writes of the opaque pass must be visible to the copy.
   VkImageMemoryBarrierColor(src_bar,
      src_image,
      VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
      VK_ACCESS_TRANSFER_READ_BIT,
      _frame_draw_image_pass_layout(),
      VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL)
   ;; Discard only the levels being rewritten.
   def capture_levels = max(1, levels)
   VkImageMemoryBarrierColor(dst_bar,
      dst_image,
      VK_ACCESS_SHADER_READ_BIT,
      VK_ACCESS_TRANSFER_WRITE_BIT,
      VK_IMAGE_LAYOUT_UNDEFINED,
      VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
      0,
      1,
      capture_levels)
   cmd_pipeline_barrier(_current_frame_cb,
      VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
      VK_PIPELINE_STAGE_TRANSFER_BIT,
      0,
      0,
      0,
      0,
      0,
      1,
      src_bar)
   cmd_pipeline_barrier(_current_frame_cb,
      VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT | (target == _view_depth || target == _sun_depth || target == _gibs_geometry || target == _reflection_source ||
         target==light_prepass.target(5) || target==light_prepass.target(6) ? 0x800 : 0),
      VK_PIPELINE_STAGE_TRANSFER_BIT,
      0,
      0,
      0,
      0,
      0,
      1,
      dst_bar)
   memset(copy_region, 0, 68)
   store32(copy_region, VK_IMAGE_ASPECT_COLOR_BIT, 0)
   store32(copy_region, 0, 4)
   store32(copy_region, 0, 8)
   store32(copy_region, 1, 12)
   store32(copy_region, 0, 16)
   store32(copy_region, 0, 20)
   store32(copy_region, 0, 24)
   store32(copy_region, VK_IMAGE_ASPECT_COLOR_BIT, 28)
   store32(copy_region, 0, 32)
   store32(copy_region, 0, 36)
   store32(copy_region, 1, 40)
   store32(copy_region, full_w, 56)
   store32(copy_region, full_h, 60)
   store32(copy_region, 1, 64)
   if _clip_sw>0 && _clip_sh>0 && _portal_images.contains(target) {
      store32(copy_region,_clip_sx,16) store32(copy_region,_clip_sy,20)
      store32(copy_region,_clip_sx,44) store32(copy_region,_clip_sy,48)
      store32(copy_region,_clip_sw,56) store32(copy_region,_clip_sh,60)
   }
   cmd_copy_image(_current_frame_cb,
      src_image,
      VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
      dst_image,
      VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
      1,
      copy_region)
   VkImageMemoryBarrierColor(src_bar,
      src_image,
      VK_ACCESS_TRANSFER_READ_BIT,
      VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT | 0x80,
      VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
      VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL)
   cmd_pipeline_barrier(_current_frame_cb,
      VK_PIPELINE_STAGE_TRANSFER_BIT,
      VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
      0,
      0,
      0,
      0,
      0,
      1,
      src_bar)
   _record_scene_capture_mips(_current_frame_cb, dst_image, full_w, full_h, capture_levels, dst_bar, copy_region)
   if target == _scene_color_capture_tex_id && capture_levels == _scene_color_capture_levels { _scene_mips_ready = true }
   if screen_reduce { _ = screen_hiz.record(_current_frame_cb) }
   if shadow_tile>=0 && shadow_atlas.record(_current_frame_cb,shadow_tile,shadow_variance,shadow_flush) {
      _inspection_mask=_inspection_mask|(512<<shadow_tile)
   }
   if target==_gibs_geometry {
      def recorded=gibs.record(_current_frame_cb,_current_mvp,_gibs_radiance_frame,
         _cam_pos_x,_cam_pos_y,_cam_pos_z,float(ui_profile.env_int_cached("NY_UI_GIBS_INNER_HALF",1,1,100000)))
      _gibs_frame_atlas=recorded && _gibs_radiance_frame ? gibs.texture_id() : -1
   }
   if target==light_prepass.target(6) && _lp_first_pass {
      _lp_frame_ready=light_prepass.record(_current_frame_cb,_current_mvp,_scene_light_ubo_slab,int(_current_frame),
         _cam_pos_x,_cam_pos_y,_cam_pos_z,_vk_reverse_z_cached)
   }
   if use_for_transmission { _active_scene_color_tex_id = target }
   _pc_dirty = true
   _begin_load_render_pass()
}

fn scene_color_capture_texture_id() int {
   "Returns the current scene-color capture texture, or -1 when no capture is active."
   _active_scene_color_tex_id
}

fn clear_scene_color_capture() any {
   "Runs the clear scene color capture operation."
   if _active_scene_color_tex_id < 0 || _clip_sw >= 0 { return 0 }
   _active_scene_color_tex_id = -1
   _pc_dirty = true
   0
}

fn _render_pass_dependency() any {
   def dep = _renderer_alloc(28)
   store32(dep, -1, 0)
   store32(dep, 0, 4)
   ;; Color and depth attachment transitions precede CLEAR/LOAD and writes,
   ;; including passes resumed after a scene capture.
   store32(dep, 0x00000700, 8)
   store32(dep, 0x00000700, 12)
   store32(dep, 0x00000500, 16)
   store32(dep, 0x00000780, 20)
   store32(dep, 0, 24)
   dep
}

fn _store_attachment_desc(
   any atts,
   int off,
   int format,
   int samples,
   int load_op,
   int store_op,
   int stencil_load_op,
   int stencil_store_op,
   int initial_layout,
   int final_layout
) any {
   store32(atts, format, off + 4)
   store32(atts, samples, off + 8)
   store32(atts, load_op, off + 12)
   def safe_store_op = off == 36 && format == 126 && samples == 1 &&
   (visibility.enabled() || _temporal_depth_transfer) ? 0 : (store_op == 2 ? 1 : store_op)
   def safe_stencil_store_op = stencil_store_op == 2 ? 1 : stencil_store_op
   store32(atts, safe_store_op, off + 16)
   store32(atts, stencil_load_op, off + 20)
   store32(atts, safe_stencil_store_op, off + 24)
   store32(atts, initial_layout, off + 28)
   store32(atts, final_layout, off + 32)
}

fn _create_render_pass_handle(any atts, int att_count, any subpass_desc) ?handle {
   def create_info = _renderer_alloc(64)
   store32(create_info, VK_STRUCTURE_TYPE_RENDER_PASS_CREATE_INFO, 0)
   store32(create_info, att_count, 20)
   store64_h(create_info, atts, 24)
   store32(create_info, 1, 32)
   store64_h(create_info, subpass_desc, 40)
   store32(create_info, 1, 48)
   store64_h(create_info, _render_pass_dependency(), 56)
   def pass_ptr = _renderer_alloc(8)
   if create_render_pass(_device, create_info, 0, pass_ptr) != 0 { return 0 }
   load64_h(pass_ptr, 0)
}

fn _create_load_render_pass(any msaa, int final_color_layout) bool {
   if _render_pass_load { destroy_render_pass(_device, _render_pass_load, 0) _render_pass_load = 0 }
   def color_format = _render_color_format()
   if msaa {
      mut atts = _renderer_alloc(108)
      _store_attachment_desc(atts, 0, color_format, _cfg_msaa, 0, 0, 2, 2, 2, 2)
      _store_attachment_desc(atts, 36, _depth_format, _cfg_msaa, 0, 0, 2, 2, 3, 3)
      _store_attachment_desc(atts, 72, color_format, 1, 2, 0, 2, 2, 0, final_color_layout)
      mut car = _renderer_alloc(8) store32(car, 0, 0) store32(car, 2, 4)
      mut dar = _renderer_alloc(8) store32(dar, 1, 0) store32(dar, 3, 4)
      mut rar = _renderer_alloc(8) store32(rar, 2, 0) store32(rar, 2, 4)
      mut sd = _renderer_alloc(72)
      store32(sd, 0, 4)
      store32(sd, 1, 24)
      store64_h(sd, car, 32)
      store64_h(sd, rar, 40)
      store64_h(sd, dar, 48)
      _render_pass_load = _create_render_pass_handle(atts, 3, sd)
      return _render_pass_load != 0
   }
   mut atts = _renderer_alloc(72)
   _store_attachment_desc(atts, 0, color_format, 1, 0, 0, 2, 2, final_color_layout, final_color_layout)
   _store_attachment_desc(atts, 36, _depth_format, 1, 0, 2, 2, 2, 3, 3)
   mut car = _renderer_alloc(8) store32(car, 0, 0) store32(car, 2, 4)
   mut dar = _renderer_alloc(8) store32(dar, 1, 0) store32(dar, 3, 4)
   mut sd = _renderer_alloc(72)
   store32(sd, 0, 4)
   store32(sd, 1, 24)
   store64_h(sd, car, 32)
   store64_h(sd, dar, 48)
   _render_pass_load = _create_render_pass_handle(atts, 2, sd)
   _render_pass_load != 0
}

fn _create_load_color_clear_depth_render_pass(any msaa, int final_color_layout) bool {
   if _render_pass_load_color_clear_depth {
      destroy_render_pass(_device, _render_pass_load_color_clear_depth, 0)
      _render_pass_load_color_clear_depth = 0
   }
   def color_format = _render_color_format()
   if msaa {
      mut atts = _renderer_alloc(108)
      _store_attachment_desc(atts, 0, color_format, _cfg_msaa, 0, 0, 2, 2, 2, 2)
      _store_attachment_desc(atts, 36, _depth_format, _cfg_msaa, 1, 0, 2, 2, 3, 3)
      _store_attachment_desc(atts, 72, color_format, 1, 2, 0, 2, 2, 0, final_color_layout)
      mut car = _renderer_alloc(8) store32(car, 0, 0) store32(car, 2, 4)
      mut dar = _renderer_alloc(8) store32(dar, 1, 0) store32(dar, 3, 4)
      mut rar = _renderer_alloc(8) store32(rar, 2, 0) store32(rar, 2, 4)
      mut sd = _renderer_alloc(72)
      store32(sd, 0, 4)
      store32(sd, 1, 24)
      store64_h(sd, car, 32)
      store64_h(sd, rar, 40)
      store64_h(sd, dar, 48)
      _render_pass_load_color_clear_depth = _create_render_pass_handle(atts, 3, sd)
      return _render_pass_load_color_clear_depth != 0
   }
   mut atts = _renderer_alloc(72)
   _store_attachment_desc(atts, 0, color_format, 1, 0, 0, 2, 2, 2, final_color_layout)
   _store_attachment_desc(atts, 36, _depth_format, 1, 1, 2, 2, 2, 3, 3)
   mut car = _renderer_alloc(8) store32(car, 0, 0) store32(car, 2, 4)
   mut dar = _renderer_alloc(8) store32(dar, 1, 0) store32(dar, 3, 4)
   mut sd = _renderer_alloc(72)
   store32(sd, 0, 4)
   store32(sd, 1, 24)
   store64_h(sd, car, 32)
   store64_h(sd, dar, 48)
   _render_pass_load_color_clear_depth = _create_render_pass_handle(atts, 2, sd)
   _render_pass_load_color_clear_depth != 0
}

comptime template _vk_init_stage_guard(name, call_fn, stage_label, dbg_only){
   fn ${name}() bool {
      if !call_fn() {
         if dbg_only { if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] init failed stage=" + stage_label) } } else { ui_profile.print_text("[gfx:vulkan] init failed stage=" + stage_label) }
         return false
      }
      true
   }
}

comptime emit _vk_init_stage_guard(_vk_init_stage_create_vertex_buffer, _create_vertex_buffer, "create_vertex_buffer", true)
comptime emit _vk_init_stage_guard(_vk_init_stage_create_staging_buffer, _create_staging_buffer, "create_staging_buffer", true)
comptime emit _vk_init_stage_guard(_vk_init_stage_create_descriptor_pool, _create_descriptor_pool, "create_descriptor_pool", true)
comptime emit _vk_init_stage_guard(_vk_init_stage_create_uniform_buffer, _create_uniform_buffer, "create_uniform_buffer", true)
comptime emit _vk_init_stage_guard(_vk_init_stage_create_ubo_descriptor_sets, _create_ubo_descriptor_sets, "create_ubo_descriptor_sets", true)
comptime emit _vk_init_stage_guard(_vk_init_stage_create_default_texture, _create_default_texture, "create_default_texture", true)

fn _vk_check_vertex_buffer() bool { _vertex_buffer != 0 }

fn _vk_check_staging_buffer() bool { _staging_buffer != 0 }

fn _vk_check_descriptor_pool() bool { _descriptor_pool && _descriptor_pool != 0 }

fn _vk_check_uniform_buffer() bool { _ubo_buffer != 0 }

fn _vk_check_ubo_descriptor_sets() bool {
   if !_ubo_ds_slab { return false }
   mut i = 0
   while i < _frames_in_flight() {
      if load64(_ubo_ds_slab, i * 8) == 0 { return false }
      i += 1
   }
   true
}

comptime template _vk_init_run_checked(name, stage_fn, stage_label, check_fn, fail_msg){
   fn ${name}() bool {
      def t0 = ticks()
      if !stage_fn() { return false }
      if !check_fn() {
         print(fail_msg)
         return false
      }
      _vk_init_trace(stage_label, t0)
      true
   }
}

comptime emit _vk_init_run_checked(_vk_init_run_vertex_buffer,
   _vk_init_stage_create_vertex_buffer, "create_vertex_buffer",
   _vk_check_vertex_buffer, "[gfx:vulkan] vertex buffer creation failed: null handle")
comptime emit _vk_init_run_checked(_vk_init_run_staging_buffer,
   _vk_init_stage_create_staging_buffer, "create_staging_buffer",
   _vk_check_staging_buffer, "[gfx:vulkan] staging buffer creation failed: null handle")
comptime emit _vk_init_run_checked(_vk_init_run_descriptor_pool,
   _vk_init_stage_create_descriptor_pool, "create_descriptor_pool",
   _vk_check_descriptor_pool, "[gfx:vulkan] descriptor pool creation failed: null handle")
comptime emit _vk_init_run_checked(_vk_init_run_uniform_buffer,
   _vk_init_stage_create_uniform_buffer, "create_uniform_buffer",
   _vk_check_uniform_buffer, "[gfx:vulkan] uniform buffer creation failed: null handle")
comptime emit _vk_init_run_checked(_vk_init_run_ubo_descriptor_sets,
   _vk_init_stage_create_ubo_descriptor_sets, "create_ubo_descriptor_sets",
   _vk_check_ubo_descriptor_sets, "[gfx:vulkan] UBO descriptor sets allocation failed: none allocated")

fn init(any win) bool {
   "Initializes the Vulkan renderer for the given window."
   def init_t0 = ticks()
   mut stage_t0 = init_t0
   _handles_valid = false
   vk_state.set_window_ref(win)
   _check_debug_env()
   _backend_is_wayland_cached = (lib_uiw.backend() == "wayland") ? 1 : 0
   _backend_is_win32_cached = (lib_uiw.backend() == "win32") ? 1 : 0
   _vk_deep_debug, _vk_debug_basic, _vk_debug_verbose = ui_profile.debug_deep_enabled() ? 1 : 0, ui_profile.gfx_frame_trace_enabled() ? 1 : 0, ui_profile.debug_verbose_enabled() ? 1 : 0
   def light_trace_raw = ui_profile.env_lower_cached("NY_UI_LIGHT_TRACE")
   _trace_light_bind, _trace_light_detail = light_trace_raw == "bind", light_trace_raw == "1"
   _trace_group, _trace_mat = ui_profile.env_truthy_cached("NY_UI_GROUP_TRACE"), ui_profile.env_truthy_cached("NY_UI_MAT_TRACE")
   _vk_init_trace("check_debug_env", stage_t0)
   if win {
      def flags = int(win.get("flags", 0))
      _current_window_flags = flags
      if band(flags, 32) {
         _clear_r, _clear_g, _clear_b, _clear_a = 0.0, 0.0, 0.0, 0.0
      }
   }
   if ui_profile.env_present_cached("NYTRIX_VK_VERTEX_MB") {
      def n = ui_profile.env_int_cached("NYTRIX_VK_VERTEX_MB", 0, 0, 262144)
      if n >= 8 { _vertex_capacity = n * 1024 * 1024 }
   }
   if ui_profile.env_present_cached("NYTRIX_VK_STAGING_MB") {
      def n = ui_profile.env_int_cached("NYTRIX_VK_STAGING_MB", 0, 0, 262144)
      if n >= 16 { _staging_capacity = n * 1024 * 1024 }
   }
   if common.env_truthy("NYTRIX_VK_MARKERS") { _vk_markers_enabled = true }
   if common.env_present("RENDERDOC")
   || common.env_present("RENDERDOC_CAPTUREOPTS")
   || common.env_present("RENDERDOC_CMD"){
      _vk_markers_enabled = true
   }
   if common.env_truthy("NYTRIX_FAST") {
      _cfg_vsync = false
      _cfg_filter = 0
      if common.env_truthy("NY_UI_FAST_MSAA_OFF") { _cfg_msaa = 1 }
   }
   stage_t0 = ticks()
   if !_create_instance() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_instance") return false }
   if !_instance || _instance == 0 { ui_profile.print_text("[gfx:vulkan] instance creation failed: null handle") return false }
   _vk_init_trace("create_instance", stage_t0)
   stage_t0 = ticks()
   if !_create_surface(win) { ui_profile.print_text("[gfx:vulkan] init failed stage=create_surface") return false }
   if _surface == 0 { ui_profile.print_text("[gfx:vulkan] surface creation failed: null handle") return false }
   _vk_init_trace("create_surface", stage_t0)
   stage_t0 = ticks()
   if !_pick_physical_device() { ui_profile.print_text("[gfx:vulkan] init failed stage=pick_physical_device") return false }
   if _physical_device == 0 { ui_profile.print_text("[gfx:vulkan] physical device selection failed: null handle") return false }
   _vk_init_trace("pick_physical_device", stage_t0)
   stage_t0 = ticks()
   if !_create_logical_device() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_logical_device") return false }
   if _device == 0 { ui_profile.print_text("[gfx:vulkan] logical device creation failed: null handle") return false }
   _vk_init_trace("create_logical_device", stage_t0)
   stage_t0 = ticks()
   if !_create_swapchain(win) { ui_profile.print_text("[gfx:vulkan] init failed stage=create_swapchain") return false }
   if _swapchain == 0 { ui_profile.print_text("[gfx:vulkan] swapchain creation failed: null handle") return false }
   _vk_init_trace("create_swapchain", stage_t0)
   stage_t0 = ticks()
   if !_create_swapchain_image_views() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_image_views") return false }
   if _swapchain_image_views_count < 1 { ui_profile.print_text("[gfx:vulkan] swapchain image views creation failed: none allocated") return false }
   _vk_init_trace("create_image_views", stage_t0)
   stage_t0 = ticks()
   if !_prepare_draw_image_format() { ui_profile.print_text("[gfx:vulkan] init failed stage=prepare_draw_image_format") return false }
   _vk_init_trace("prepare_draw_image_format", stage_t0)
   stage_t0 = ticks()
   if !_create_depth_resources() {
      if _cfg_msaa > 1 {
         def requested_msaa = _cfg_msaa
         _destroy_depth_msaa_resources()
         _cfg_msaa = 1
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] MSAA " + to_str(requested_msaa) + "x unsupported for depth/color target; falling back to 1x") }
      }
      if !_create_depth_resources() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_depth_resources") return false }
   }
   if _depth_image == 0 || _depth_view == 0 { ui_profile.print_text("[gfx:vulkan] depth resources creation failed: null handle") return false }
   _vk_init_trace("create_depth_resources", stage_t0)
   stage_t0 = ticks()
   if !_create_render_pass() {
      if _cfg_msaa > 1 {
         def requested_msaa = _cfg_msaa
         _destroy_depth_msaa_resources()
         _cfg_msaa = 1
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] MSAA " + to_str(requested_msaa) + "x render pass unsupported; falling back to 1x") }
         if !_create_depth_resources() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_depth_resources_msaa_fallback") return false }
      }
      if !_create_render_pass() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_render_pass") return false }
   }
   if _render_pass == 0 { ui_profile.print_text("[gfx:vulkan] render pass creation failed: null handle") return false }
   _vk_init_trace("create_render_pass", stage_t0)
   stage_t0 = ticks()
   if !_create_graphics_pipeline() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_graphics_pipeline") return false }
   if _pipeline == 0 { ui_profile.print_text("[gfx:vulkan] graphics pipeline creation failed: null handle") return false }
   for ctx in _small_raster_slots {
      def bool ready=small_raster.init_lit(ctx)
      if ui_profile.env_truthy_cached("NY_UI_SMALL_TRIANGLES_TRACE") { print("SMALL-RASTER lit init",ready) }
   }
   _vk_init_trace("create_graphics_pipeline", stage_t0)
   stage_t0 = ticks()
   if !_create_draw_images() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_draw_images") return false }
   _vk_init_trace("create_draw_images", stage_t0)
   stage_t0 = ticks()
   if !_create_framebuffers() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_framebuffers") return false }
   if _framebuffers_count < 1 { ui_profile.print_text("[gfx:vulkan] framebuffer creation failed: none allocated") return false }
   _vk_init_trace("create_framebuffers", stage_t0)
   stage_t0 = ticks()
   if !_create_sync_objects() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_sync_objects") return false }
   if !_image_available_semaphores || !_render_finished_semaphores || !_in_flight_fences { ui_profile.print_text("[gfx:vulkan] sync objects creation failed: missing semaphores/fences") return false }
   _vk_init_trace("create_sync_objects", stage_t0)
   stage_t0 = ticks()
   _create_command_pool()
   if !_command_pool || _command_pool == 0 { ui_profile.print_text("[gfx:vulkan] command pool creation failed: null handle") return false }
   _vk_init_trace("create_command_pool", stage_t0)
   stage_t0 = ticks()
   if !_create_command_buffers() { ui_profile.print_text("[gfx:vulkan] init failed stage=create_command_buffers") return false }
   if _command_buffers_count < 1 { ui_profile.print_text("[gfx:vulkan] command buffer allocation failed: none allocated") return false }
   _vk_init_trace("create_command_buffers", stage_t0)
   if !_vk_init_run_vertex_buffer() { return false }
   _ = stream.init(_frames_in_flight(), _queue_compute)
   if !_vk_init_run_staging_buffer() { return false }
   if !_vk_init_run_descriptor_pool() { return false }
   if !_vk_init_run_uniform_buffer() { return false }
   if !_vk_init_run_ubo_descriptor_sets() { return false }
   _upload_cb = 0
   _upload_slab = _renderer_alloc(368)
   memset(_upload_slab, 0, 368)
   _upload_alloc, _upload_bi, _upload_bar1, _upload_bar2 = _upload_slab, _upload_slab + 32, _upload_slab + 64, _upload_slab + 136
   _upload_region, _upload_si, _upload_cb_arr = _upload_slab + 208, _upload_slab + 264, _upload_slab + 336
   _upload_cb_ptr, _flush_off, _flush_buf = _upload_slab + 344, _upload_slab + 352, _upload_slab + 360
   mut fence_ci = _renderer_alloc(24)
   store32(fence_ci, VK_STRUCTURE_TYPE_FENCE_CREATE_INFO, 0)
   store32(fence_ci, 0, 16)
   _upload_fence_ptr = _renderer_alloc(8)
   def upload_fence_res = create_fence(_device, fence_ci, 0, _upload_fence_ptr)
   if upload_fence_res != 0 {
      ui_profile.print_text("[gfx:vulkan] upload fence creation failed code=" + to_str(upload_fence_res))
      return false
   }
   _upload_fence = load64_h(_upload_fence_ptr, 0)
   if !_upload_fence {
      ui_profile.print_text("[gfx:vulkan] upload fence creation returned null")
      return false
   }
   free(fence_ci)
   def _mat_slab_bytes = 128 + shader_pc_bytes() * 2
   _mat_slab = _renderer_alloc(_mat_slab_bytes)
   memset(_mat_slab, 0, _mat_slab_bytes)
   _current_mvp      = _mat_slab
   _current_model    = _mat_slab + 64
   _pc_buffer        = _mat_slab + 128
   _pc_buffer_custom = _mat_slab + 128 + shader_pc_bytes()
   _ident_mat = mat4_identity()
   _reset_texture_descriptor_state()
   if _texture_fmt_cache { free(_texture_fmt_cache) }
   _texture_fmt_cache = _renderer_alloc(MAX_TEXTURES)
   memset(_texture_fmt_cache, 0, MAX_TEXTURES)
   _frame_slab = _renderer_alloc(712)
   memset(_frame_slab, 0, 712)
   _ptr_fence      = _frame_slab
   _ptr_img_idx    = _frame_slab + 8
   _ptr_bi         = _frame_slab + 16
   _ptr_clear      = _frame_slab + 80
   _ptr_ri         = _frame_slab + 176
   _ptr_vp         = _frame_slab + 304
   _ptr_sci        = _frame_slab + 336
   _ptr_dsl        = _frame_slab + 368
   _ptr_ds         = _frame_slab + 376
   _ptr_sub        = _frame_slab + 392
   _ptr_wait_sems  = _frame_slab + 520
   _ptr_sig_sems   = _frame_slab + 552
   _ptr_stages     = _frame_slab + 584
   store32(_ptr_bi, VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO, 0)
   store32(_ptr_bi, VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT, 16)
   store32(_ptr_sub, VK_STRUCTURE_TYPE_SUBMIT_INFO, 0)
   store64_h(_ptr_sub, 0, 8)
   store64_h(_ptr_sub, _ptr_wait_sems, 24)
   store64_h(_ptr_sub, _ptr_stages, 32)
   store32(_ptr_sub, 1, 40)
   store64_h(_ptr_sub, _ptr_sub + 80, 48)
   store64_h(_ptr_sub, _ptr_sig_sems, 64)
   store32(_ptr_stages, VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT, 0)
   _quad_template = _renderer_alloc(_VKR_VERT_STRIDE * 6)
   _init_quad_template()
   if !_vk_init_stage_create_default_texture() { return false }
   _svbo_slab = _renderer_alloc(16)
   memset(_svbo_slab, 0, 16)
   _static_vbo_ptr = _svbo_slab
   _static_off_ptr = _svbo_slab + 8
   store64_h(_static_off_ptr, 0, 0)
   _scene_capture_slab = _renderer_alloc(_scene_capture_slab_bytes())
   if _scene_capture_slab {
      memset(_scene_capture_slab, 0, _scene_capture_slab_bytes())
      _scene_capture_src_bar = _scene_capture_slab
      _scene_capture_dst_bar = _scene_capture_slab + 72
      _scene_capture_copy_region = _scene_capture_slab + 144
   }
   _update_default_mvp(vk_state.window_ref())
   _vk_refresh_handles_valid()
   _vk_init_trace("total", init_t0)
   true
}

fn _update_default_mvp(any win) any {
   def w, h = float(_swapchain_extent_w), float(_swapchain_extent_h)
   if int(w) == _last_mvp_w && int(h) == _last_mvp_h &&
   _last_ortho_valid && _current_is_ortho &&
   _last_ortho_l == 0.0 && _last_ortho_r == w &&
   _last_ortho_b == h && _last_ortho_t == 0.0 &&
   _last_ortho_n == -1.0 && _last_ortho_f == 1.0{
      return 0
   }
   _last_mvp_w, _last_mvp_h = int(w), int(h)
   set_ortho(0.0, w, 0.0, h, -1.0, 1.0)
}

fn _mvp_matrix() list {
   mut m = mat4_identity()
   if _current_mvp { memcpy(m + 16, _current_mvp, 128) }
   return m
}

fn set_model_matrix(any mat) any {
   "Updates the Model matrix for subsequent 3D draw calls."
   if !_handle_ok(_current_model) || !is_list(mat) { return 0 }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 2
      _flush()
   }
   def changed = _store_mat4_cm(_current_model, mat)
   if !changed {
      _model_dirty = false
      return 0
   }
   _model_dirty = true
   _pc_dirty = true
   0
}

fn set_model_matrix_f32(?ptr src) any {
   "Updates the Model matrix from 16 column-major f32 values at `src` (a
   caller-kept copy), comparing raw bytes instead of converting list items."
   if !_handle_ok(_current_model) || !src { return 0 }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 2
      _flush()
   }
   ;; Unchanged bytes leave the dirty flag alone: an earlier set this frame
   ;; may still need its push.
   if memcmp(_current_model, src, 64) == 0 { return 0 }
   memcpy(_current_model, src, 64)
   _model_dirty = true
   _pc_dirty = true
   0
}

fn set_mvp(any mat) any {
   "Updates the View-Projection matrix for the renderer."
   if _handle_ok(_current_mvp) && is_list(mat) {
      if _vertex_offset != _last_flush_offset { _flush() }
      if _store_mat4_cm(_current_mvp, mat) {
         _mvp_dirty = true
         _pc_dirty = true
         _current_is_ortho = false
         _last_ortho_valid = false
         _last_persp_valid = false
      }
   }
   0
}

fn set_ortho(any l, any r, any b, any t, any n, any f) any {
   "Sets the MVP matrix to an orthographic projection(row-major memory layout, Vulkan clip Z=[0,1])."
   if b < t { def tmp = b b = t t = tmp }
   if !_handle_ok(_current_mvp) { return 0 }
   def lf = float(l)
   def rf = float(r)
   def bf = float(b)
   def tf = float(t)
   def nf = float(n)
   def ff = float(f)
   if _last_ortho_valid && _current_is_ortho &&
   _last_ortho_l == lf && _last_ortho_r == rf &&
   _last_ortho_b == bf && _last_ortho_t == tf &&
   _last_ortho_n == nf && _last_ortho_f == ff{
      return 0
   }
   def rl = rf - lf
   def tb = tf - bf
   def fnv = ff - nf
   if rl == 0.0 || tb == 0.0 || fnv == 0.0 { return 0 }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 2
      _flush()
   }
   memset(_current_mvp, 0, 64)
   store32_f32(_current_mvp, 2.0 / rl, 0)
   store32_f32(_current_mvp, 2.0 / tb, 20)
   store32_f32(_current_mvp, 1.0 / fnv, 40)
   store32_f32(_current_mvp, 1.0, 60)
   store32_f32(_current_mvp, -(rf + lf) / rl, 48)
   store32_f32(_current_mvp, -(tf + bf) / tb, 52)
   store32_f32(_current_mvp, -nf / fnv, 56)
   _mvp_dirty = true
   _pc_dirty = true
   _current_is_ortho = true
   _last_ortho_valid = true
   _last_ortho_l = lf
   _last_ortho_r = rf
   _last_ortho_b = bf
   _last_ortho_t = tf
   _last_ortho_n = nf
   _last_ortho_f = ff
   _last_persp_valid = false
   0
}

fn _mat4_perspective(any fov, any aspect, any near, any far) list {
   def f = 1.0 / tan(float(fov) * 0.5)
   def nf = 1.0 / (float(near) - float(far))
   [
      f/float(aspect), 0.0, 0.0, 0.0,
      0.0, f, 0.0, 0.0,
      0.0, 0.0, float(far)*nf, float(near)*float(far)*nf,
      0.0, 0.0, -1.0, 0.0
   ]
}

fn set_perspective(any fovy, any aspect, any near, any far) any {
   "Sets the View-Projection matrix to a perspective projection."
   fovy, aspect, near, far = float(fovy), float(aspect), float(near), float(far)
   if _last_persp_valid && !_current_is_ortho &&
   _last_persp_fovy == fovy && _last_persp_aspect == aspect &&
   _last_persp_near == near && _last_persp_far == far{
      return 0
   }
   def mat = _mat4_perspective(fovy, aspect, near, far)
   if _handle_ok(_current_mvp) && is_list(mat) {
      if _vertex_offset != _last_flush_offset {
         _flush_reason = 2
         _flush()
      }
      if _store_mat4(_current_mvp, mat) {
         _mvp_dirty = true
         _pc_dirty = true
         _current_is_ortho = false
         _last_ortho_valid = false
         _last_persp_valid = true
         _last_persp_fovy = fovy
         _last_persp_aspect = aspect
         _last_persp_near = near
         _last_persp_far = far
      }
   }
   0
}

fn set_frame_time_sec(f64 t) any {
   "Sets the frame time uniform used by animated materials and debug shaders."
   _frame_time_sec = t
}

fn draw_parts_flat(?ptr slab_ptr, int count, int pass_num) int {
   "Draws flat packed scene parts with minimal interpreter overhead."
   draw_parts_flat_range(slab_ptr, 0, count, pass_num)
}

fn draw_parts_flat_range(?ptr slab_ptr, int start_idx, int end_idx, int pass_num) int {
   "Draws a contiguous flat packed range and restores the caller model matrix."
   _draw_parts_flat_range_impl(slab_ptr, start_idx, end_idx, pass_num, true, true)
}

fn draw_parts_flat_range_no_restore(?ptr slab_ptr, int start_idx, int end_idx, int pass_num) int {
   "Draws a contiguous flat packed range without restoring model matrix."
   _draw_parts_flat_range_impl(slab_ptr, start_idx, end_idx, pass_num, false, true)
}

fn draw_parts_flat_range_state_no_restore(?ptr slab_ptr, int start_idx, int end_idx, int pass_num) int {
   "Draws packed parts using cached material state while still validating bindless texture slots."
   def safe_sync = !common.env_truthy("NY_VK_MATERIAL_STATE_NO_SYNC")
   _draw_parts_flat_range_impl(slab_ptr, start_idx, end_idx, pass_num, false, safe_sync)
}

fn draw_part_flat_no_restore(?ptr slab_ptr, int idx, int pass_num) int {
   "Draws one packed scene part without the flat-range loop overhead."
   _draw_part_flat_base_no_restore(slab_ptr + idx * 256)
}

@jit
fn _flat_part_active(?ptr base) bool { !!base && load32_h(base, 228) != 0 }

@jit
fn _sync_flat_part_model(?ptr base) any {
   def model_ptr = base + 64
   if memcmp(model_ptr, _current_model, 64) != 0 {
      memcpy(_current_model, model_ptr, 64)
      _model_dirty = true
      _pc_dirty = true
   }
   0
}

@inline
fn _mat4_ptr_is_identity(?ptr p) bool {
   if !p { return false }
   ;; IEEE-754 1.0f == 0x3f800000; 0.0f == 0x00000000 (treat +0.0 as exact identity).
   if load32(p, 0) != 0x3f800000 || load32(p, 20) != 0x3f800000 ||
   load32(p, 40) != 0x3f800000 || load32(p, 60) != 0x3f800000 { return false }
   (load64(p, 4) | load32(p, 12) | load32(p, 16) | load64(p, 24) |
      load64(p, 32) | load64(p, 44) | load64(p, 52)) == 0
}

@inline
fn _mat4_ptr_mul_store(any a, any b, any dst) bool {
   if !a || !b || !dst { return false }
   simmd.mat4_mul_ptr(a, b, dst)
   true
}

fn _sync_flat_part_model_composed(?ptr base, ?ptr base_model) any {
   if !base_model || _mat4_ptr_is_identity(base_model) { return _sync_flat_part_model(base) }
   def model_ptr = base + 64
   if !_scratch_model_saved_b || !_current_model {
      _mat4_ptr_mul_store(base_model, model_ptr, _current_model)
      _model_dirty = true
      _pc_dirty = true
      return 0
   }
   _mat4_ptr_mul_store(base_model, model_ptr, _scratch_model_saved_b)
   if memcmp(_scratch_model_saved_b, _current_model, 64) == 0 { return 0 }
   memcpy(_current_model, _scratch_model_saved_b, 64)
   _model_dirty = true
   _pc_dirty = true
   0
}

fn _restore_flat_base_model(any base_model) bool {
   if !base_model || !_current_model || memcmp(base_model, _current_model, 64) == 0 { return false }
   memcpy(_current_model, base_model, 64)
   _model_dirty = true
   _pc_dirty = true
   true
}

fn _sync_flat_part_shading(?ptr base, bool sync_tex=true, bool sync_mat=true, bool trace=false) any {
   if sync_tex {
      def tex_id = load32_h(base, 0)
      if tex_id >= 0 { bind_texture(tex_id) }
      else { bind_default_texture() }
   }
   def is_unlit = load32_h(base, 132) != 0
   if is_unlit != _current_is_unlit { set_unlit(is_unlit) }
   if !sync_mat { return 0 }
   def mat_ptr = base + 136
   def mat_key = load32_h(base, 128)
   if trace && _trace_group {
      ui_profile.print_text("[group:draw0] tex=" + to_str(load32_h(base, 0)) +
         " matKey=" + to_str(load32_h(base, 128)) +
         " matTex=" + to_str(load32_h(mat_ptr, 20)) +
         " mat=0x" + text.to_hex(load32_h(mat_ptr, 4)) +
         " normal=0x" + text.to_hex(load32_h(mat_ptr, 100)))
   }
   if mat_key != 0 { _set_material_from_part_slab_key(mat_ptr, mat_key) }
   else { _set_material_from_part_slab(mat_ptr) }
   0
}

mut int _flat_fast_env_gen = -1
mut int _fr_prof_env_gen = -1
mut bool _fr_prof_env_on = false
mut int _scene_fast_trace_gen = -1
mut bool _scene_fast_trace_cached_flag = false

@jit
fn _vk_flat_fast_on_cached() bool {
   if _vk_env_cache_gen < 0 { _vk_refresh_frame_env_cache() }
   _flat_fast_on == 1
}

fn _fr_prof_enabled() bool {
   if _vk_env_cache_gen < 0 { _vk_refresh_frame_env_cache() }
   _fr_prof_env_on
}

fn _scene_fast_trace_cached() bool {
   if _vk_env_cache_gen < 0 { _vk_refresh_frame_env_cache() }
   _scene_fast_trace_cached_flag
}

@jit
fn _draw_flat_part_buffers_loaded(
   ?ptr base,
   any sbuf,
   int soff,
   any ibuf,
   int ioff,
   int idx_count,
   int draw_count,
   int index_type,
   int topo,
   any pipe,
   bool flat_fast_on
) int {
   def is_lines = topo == 1
   def is_points = topo == 2
   ;; Decode the Ny integer at the slab boundary. Passing the boxed value
   ;; directly to a typed parameter can send a tagged handle to Vulkan.
   mut ?handle use_pipe = int(pipe)
   if topo == 0 && _is_wireframe && _wire_pipeline && _geometry_pass == 0 { use_pipe = _wire_pipeline }
   if topo == 0 && use_pipe && flat_fast_on && _draw_static_mesh_part_fast(sbuf, soff, ibuf, ioff, idx_count, draw_count, index_type, use_pipe) {
      return 1
   } elif ibuf && idx_count > 0 {
      return draw_static_buffer_indexed_raw(sbuf, soff, ibuf, ioff, idx_count, is_lines, 1.0, use_pipe, index_type, is_points) ? 1 : 0
   } else {
      return draw_static_buffer_raw(sbuf, soff, draw_count, is_lines, 1.0, use_pipe, is_points) ? 1 : 0
   }
}

fn instancing_allowed() bool {
   vk_state.frame_open() && _geometry_pass==0 && _peel_draw_word==0 && _portal_clip==0 && !_is_wireframe && !_use_custom_pc && _mat4_ptr_is_identity(_current_model)
}

fn draw_flat_instanced(ptr base,any matrices,int count,?handle pipe) bool {
   if !instancing_allowed() || !_flat_part_active(base) || !pipe { return false }
   _sync_flat_part_shading(base,true,true,false)
   def ok=draw_static_instanced(load64(base,16),load64_h(base,24),load64(base,32),load64_h(base,40),load32_h(base,48),load32_h(base,56),matrices,count,pipe)
   if _current_is_unlit { set_unlit(false) }
   ok
}

@jit
fn _draw_flat_part_buffers(?ptr base) int {
   def sbuf = load64(base, 16)
   if !sbuf { return 0 }
   def soff = load64_h(base, 24)
   def ibuf = load64(base, 32)
   def ioff = load64_h(base, 40)
   def idx_count = load32_h(base, 48)
   def draw_count = load32_h(base, 52)
   def index_type = load32_h(base, 56)
   def topo = load32_h(base, 60)
   _draw_flat_part_buffers_loaded(base, sbuf, soff, ibuf, ioff, idx_count, draw_count, index_type, topo, load64(base, 8), _vk_flat_fast_on_cached())
}

@jit
fn _flat_range_sync_model_cache_raw(?ptr base, int last_model_key) int {
   def model_key = load32_h(base, 252)
   if model_key != 0 && model_key == last_model_key && !_model_dirty { return last_model_key }
   _sync_flat_part_model(base)
   model_key
}

@jit
fn _flat_range_sync_model_cache_composed(?ptr base, int last_model_key, any base_model) int {
   def model_key = load32_h(base, 252)
   if model_key != 0 && model_key == last_model_key && !_model_dirty { return last_model_key }
   def model_ptr = base + 64
   _mat4_ptr_mul_store(base_model, model_ptr, _current_model)
   _model_dirty = true
   _pc_dirty = true
   model_key
}

;; These values live only for a synchronous scalar range submission. Scene
;; capture and environment changes happen outside the range.
mut bool _flat_pc_cache_active = false
mut int _flat_pc_env_scene = 0
mut int _flat_pc_env_spec = 0

@jit
fn _flat_range_reset_shading_cache() any {
   _flat_cache_last_tex = -2147483647
   _flat_cache_last_unlit = _current_is_unlit ? 1 : 0
   _flat_cache_last_mat_ptr = 0
   _flat_cache_last_mat_key = 0
   0
}

@jit
fn _flat_range_sync_shading_cache(?ptr base, bool sync_material_textures) bool {
   mut changed = false
   if sync_material_textures {
      def tex_id = load32_h(base, 0)
      if tex_id != _flat_cache_last_tex {
         if _fr_prof_on {
            _fr_tex_changes += 1
            def tx0 = ticks()
            if tex_id >= 0 { bind_texture(tex_id) }
            else { bind_default_texture() }
            _fr_tex_ns += ticks() - tx0
         } else {
            if tex_id >= 0 { bind_texture(tex_id) }
            else { bind_default_texture() }
         }
         _flat_cache_last_tex = tex_id
         changed = true
      }
   }
   def is_unlit = load32_h(base, 132) != 0
   def want_unlit = is_unlit ? 1 : 0
   if want_unlit != _flat_cache_last_unlit {
      if _fr_prof_on { _fr_unlit_changes += 1 }
      set_unlit(is_unlit)
      _flat_cache_last_unlit = want_unlit
      changed = true
   }
   def mat_ptr = base + 136
   def mat_key = load32_h(base, 128)
   if mat_key != 0 {
      if mat_key != _flat_cache_last_mat_key {
         if _fr_prof_on {
            _fr_mat_changes += 1
            def mx0 = ticks()
            if sync_material_textures { _set_material_from_part_slab_key(mat_ptr, mat_key) }
            else { _set_material_from_part_slab_key_no_sync(mat_ptr, mat_key) }
            _fr_mat_ns += ticks() - mx0
         } else {
            if sync_material_textures { _set_material_from_part_slab_key(mat_ptr, mat_key) }
            else { _set_material_from_part_slab_key_no_sync(mat_ptr, mat_key) }
         }
         _flat_cache_last_mat_key = mat_key
         _flat_cache_last_mat_ptr = mat_ptr
         changed = true
      }
   } elif mat_ptr != _flat_cache_last_mat_ptr {
      if !_flat_cache_last_mat_ptr || memcmp(mat_ptr, _flat_cache_last_mat_ptr, 116) != 0 {
         _set_material_from_part_slab(mat_ptr)
         changed = true
      }
      _flat_cache_last_mat_key = 0
      _flat_cache_last_mat_ptr = mat_ptr
   }
   changed
}

fn draw_part0_flat_no_restore(?ptr slab_ptr) int {
   "Draws packed scene part 0 without index arithmetic for single-part hot paths."
   if _scene_fast_trace_cached() {
      ui_profile.print_text("[scene:fast:vk] single active=" + to_str(_flat_part_active(slab_ptr)) +
         " slab=" + to_str(int(slab_ptr)) + " visible=" + to_str(slab_ptr ? load32_h(slab_ptr, 228) : -1))
   }
   if !_flat_part_active(slab_ptr) { return 0 }
   def base_model = _snapshot_model_matrix(_scratch_model_saved_a)
   _sync_flat_part_model_composed(slab_ptr, base_model)
   _sync_flat_part_shading(slab_ptr, true, true, true)
   def drawn = _draw_flat_part_buffers(slab_ptr)
   if drawn && _current_is_unlit { set_unlit(false) }
   _restore_flat_base_model(base_model)
   drawn
}

fn draw_part0_flat_state_no_restore(?ptr slab_ptr) int {
   "Draws packed scene part 0 assuming material and texture state were already loaded."
   if !_handle_ok(_current_frame_cb) || !_handle_ok(_pipeline_layout) || !_handle_ok(_current_model) { return 0 }
   if !_flat_part_active(slab_ptr) { return 0 }
   def base_model = _snapshot_model_matrix(_scratch_model_saved_a)
   _sync_flat_part_model_composed(slab_ptr, base_model)
   _sync_flat_part_shading(slab_ptr, false, false, false)
   def drawn = _draw_flat_part_buffers(slab_ptr)
   if drawn && _current_is_unlit { set_unlit(false) }
   _restore_flat_base_model(base_model)
   drawn
}

mut int _direct_part0_last_slab = 0

fn draw_part0_flat_direct(?ptr slab_ptr) int {
   "Ultra-fast draw for a pre-bound static 1-part scene with zero matrix snapshot/restore."
   if !slab_ptr { return 0 }
   if int(slab_ptr) != _direct_part0_last_slab || _model_dirty {
      _sync_flat_part_model_composed(slab_ptr, _current_model)
      _direct_part0_last_slab = int(slab_ptr)
   }
   _draw_flat_part_buffers(slab_ptr)
}

fn _draw_part_flat_base_no_restore(?ptr base) int {
   if !_handle_ok(_current_frame_cb) || !_handle_ok(_pipeline_layout) || !_handle_ok(_current_model) { return 0 }
   if !_flat_part_active(base) { return 0 }
   def base_model = _snapshot_model_matrix(_scratch_model_saved_a)
   _sync_flat_part_model_composed(base, base_model)
   _sync_flat_part_shading(base, true, true, false)
   def drawn = _draw_flat_part_buffers(base)
   if drawn && _current_is_unlit { set_unlit(false) }
   _restore_flat_base_model(base_model)
   drawn
}

mut _flat_model_cache_slab = 0
mut int _flat_model_cache_cap = 0
mut int _flat_model_cache_used = 0
mut int _flat_model_cache_slab_key = 0
mut _flat_model_cache_meta = 0
mut int _fr_calls = 0
mut int _fr_parts = 0
mut int _fr_model_ns = 0
mut int _fr_shade_ns = 0
mut int _fr_draw_ns = 0
mut bool _fr_prof_on = false
mut int _fr_chk_ns = 0
mut int _fr_pipe_ns = 0
mut int _fr_pc_ns = 0
mut int _fr_vb_ns = 0
mut int _fr_cmd_ns = 0
mut int _fr_stat_ns = 0
mut int _fr_tex_changes = 0
mut int _fr_unlit_changes = 0
mut int _fr_mat_changes = 0
mut int _fr_mat_reloads = 0
mut int _fr_tex_ns = 0
mut int _fr_mat_ns = 0

fn _flat_model_cache_prepare(?ptr slab_ptr, int end_idx, any base_model) ptr {
   if !slab_ptr || !base_model || end_idx <= 0 { return 0 }
   if !_flat_model_cache_meta { _flat_model_cache_meta = _renderer_alloc(128) }
   def ptr meta = _flat_model_cache_meta
   if !meta { return 0 }
   def ptr slab_first = slab_ptr + 64
   def ptr meta_first = meta + 64
   mut valid = _flat_model_cache_slab_key == int(slab_ptr) && memcmp(meta, base_model, 64) == 0 &&
   memcmp(meta_first, slab_first, 64) == 0
   if !valid {
      memcpy(meta, base_model, 64)
      memcpy(meta + 64, slab_first, 64)
      _flat_model_cache_slab_key = int(slab_ptr)
      _flat_model_cache_used = 0
   }
   if end_idx > _flat_model_cache_cap {
      mut new_cap = _flat_model_cache_cap
      if new_cap < 64 { new_cap = 64 }
      while new_cap < end_idx { new_cap = new_cap * 2 }
      if _flat_model_cache_slab { free(_flat_model_cache_slab) }
      _flat_model_cache_slab = _renderer_alloc(new_cap * 64)
      _flat_model_cache_cap = new_cap
      _flat_model_cache_used = 0
   }
   def ptr cache_ptr = _flat_model_cache_slab
   if !cache_ptr { return 0 }
   mut fi = _flat_model_cache_used
   while fi < end_idx {
      def ptr mp = slab_ptr + fi * 256 + 64
      def ptr cp = cache_ptr + fi * 64
      _mat4_ptr_mul_store(base_model, mp, cp)
      fi += 1
   }
   if end_idx > _flat_model_cache_used { _flat_model_cache_used = end_idx }
   cache_ptr
}

@jit
fn _flat_range_sync_model_cache_cached(?ptr base, int idx, ptr cache_base, int last_model_key) int {
   def model_key = load32_h(base, 252)
   if model_key != 0 && model_key == last_model_key && !_model_dirty { return last_model_key }
   def ptr src = cache_base + idx * 64
   memcpy(_current_model, src, 64)
   _model_dirty = true
   model_key
}

@jit
fn _draw_static_mesh_part_fast(any sbuf, int soff, any ibuf, int ioff, int idx_count, int draw_count, int index_type, ?handle pipe) bool {
   def fp = _fr_prof_on
   def t0 = fp ? ticks() : 0
   if !vk_state.frame_open() || !sbuf || (!ibuf && draw_count <= 0) || (ibuf && idx_count <= 0) || !pipe { return false }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 3
      _flush()
   }
   def cb = _current_frame_cb
   if fp { _fr_chk_ns += ticks() - t0 }
   def t1 = fp ? ticks() : 0
   if !_vkr_bind_pipeline_if_needed(cb, pipe) { return false }
   def ubo_ds = _current_frame_ubo_ds
   if _bindless_ds && (_bindless_ds != _last_bound_ds || ubo_ds != _last_bound_ubo_ds) {
      store64_h(_ptr_ds, _bindless_ds, 0)
      store64_h(_ptr_ds, ubo_ds, 8)
      cmd_bind_descriptor_sets(cb, 0, _pipeline_layout, 0, 2, _ptr_ds, 0, 0)
      _last_bound_ds = _bindless_ds
      _last_bound_ubo_ds = ubo_ds
      _descriptor_bind_count += 1
   }
   def t2 = fp ? ticks() : 0
   if fp { _fr_pipe_ns += t2 - t1 }
   if _geometry_pass==4 { gibs_draw_owner(int(sbuf),soff) }
   _sync_pc()
   def t3 = fp ? ticks() : 0
   if fp { _fr_pc_ns += t3 - t2 }
   if !_static_vbo_ptr || !_static_off_ptr {
      _flush_diag("static mesh binding scratch unavailable")
      return false
   }
   def can_base_vertex = (soff % _VKR_VERT_STRIDE) == 0
   def vbo_bind_off = can_base_vertex ? 0 : soff
   def first_vertex = can_base_vertex ? int(soff / _VKR_VERT_STRIDE) : 0
   if _dynamic_vbo_bound || sbuf != _last_static_vbo || vbo_bind_off != _last_static_vbo_off {
      store64_h(_static_vbo_ptr, sbuf, 0)
      store64_h(_static_off_ptr, vbo_bind_off, 0)
      cmd_bind_vertex_buffers(cb, 0, 1, _static_vbo_ptr, _static_off_ptr)
      _last_static_vbo = sbuf
      _last_static_vbo_off = vbo_bind_off
      _dynamic_vbo_bound = false
   }
   if ibuf {
      def idx_shift = (index_type == 1) ? 2 : 1
      def idx_mask = (1 << idx_shift) - 1
      def can_base_index = (ioff & idx_mask) == 0
      def ibo_bind_off = can_base_index ? 0 : ioff
      def first_index = can_base_index ? (ioff >> idx_shift) : 0
      if ibuf != _last_static_ibuf || ibo_bind_off != _last_static_ibuf_off || index_type != _last_static_ibuf_type {
         cmd_bind_index_buffer(cb, ibuf, ibo_bind_off, index_type)
         _last_static_ibuf = ibuf
         _last_static_ibuf_off = ibo_bind_off
         _last_static_ibuf_type = index_type
      }
      if _flush_diag_on && _flush_diag_counter < 24 {
         _flush_diag("static indexed count=" + to_str(idx_count) + " first=" + to_str(first_index) + " vertex=" + to_str(first_vertex))
      }
      def t4 = fp ? ticks() : 0
      if fp { _fr_vb_ns += t4 - t3 }
      stream.indexed(cb, idx_count, first_index, first_vertex)
      def t5 = fp ? ticks() : 0
      if fp { _fr_cmd_ns += t5 - t4 }
      vk_state.record_triangles(idx_count)
      vk_state.record_static_vertices(idx_count)
      vk_state.record_draw_call(false, true)
      if fp { _fr_stat_ns += ticks() - t5 }
   } else {
      def t4 = fp ? ticks() : 0
      if fp { _fr_vb_ns += t4 - t3 }
      cmd_draw(cb, draw_count, 1, first_vertex, 0)
      def t5 = fp ? ticks() : 0
      if fp { _fr_cmd_ns += t5 - t4 }
      vk_state.record_triangles(draw_count)
      vk_state.record_static_vertices(draw_count)
      vk_state.record_draw_call(false, false)
      if fp { _fr_stat_ns += ticks() - t5 }
   }
   true
}

;; ---- static multi-draw-indirect (MDI) draw path -------------------------
;; Replaces the per-part interpreter loop for baked static part slabs: one
;; pass builds contiguous same-state runs of VkDrawIndexedIndirectCommand
;; records (part index in firstInstance), then each run is submitted with a
;; single cmd_draw_indexed_indirect. Per-part model + material words live in
;; the part-data storage buffer (_mdi_part_buf, binding 1).
mut ptr _mdi_run_slab = 0
mut ptr _mdi_run_cache = 0
mut ptr _mdi_vis_cache = 0
mut ptr _mdi_cmd_scratch = 0
mut ptr _mdi_run_tmp = 0
mut int _mdi_run_count = 0
mut int _mdi_cmd_count = 0
mut int _mdi_last_part = -1
mut int _mdi_bake_revision = 1
mut int _mdi_bake_stamp = 0
mut int _mdi_cursor_parts = 0
mut ptr _mdi_slot_keys = 0
mut ptr _mdi_slab_revs = 0
mut ptr _mdi_range_reuse = 0
mut int _MDI_MAX_SLABS = 4
mut int _MDI_REUSE_CAP = 32
mut int _mdi_cursor_frame = -1
mut int _mdi_cursor_cmds = 0
mut bool _mdi_device_supported = false
mut int _mdi_draw_limit = 0
mut bool _mdi_storage_supported = false
mut int _flat_mdi_parts_baked = 0
mut int _mdi_env_cached = -1
mut int _mdi_env_gen = -1
mut int _mdi_trace_gen = -1
mut int _prof_mdi_frames = 0
mut int _prof_mdi_build_ns = 0
mut int _prof_mdi_submit_ns = 0
mut int _prof_mdi_runs = 0
mut int _prof_mdi_cmds = 0
mut int _prof_mdi_fallbacks = 0
mut int _prof_mdi_hits = 0
mut int _prof_mdi_misses = 0

fn invalidate_flat_mdi_bake() any {
   "Invalidates the certified slab revision, including recycled addresses."
   _mdi_bake_revision += 1
   _flat_model_cache_slab_key = 0
   _flat_model_cache_used = 0
   0
}

fn invalidate_flat_mdi_slab(?ptr slab_ptr) any {
   "Invalidates one slab's cached MDI metadata without disturbing other baked slabs."
   def int key = int(slab_ptr)
   if key == 0 { return 0 }
   if !_mdi_slab_revs { _mdi_slab_revs = zalloc(_MDI_MAX_SLABS * 16) }
   if !_mdi_slab_revs { return invalidate_flat_mdi_bake() }
   mut int found = -1
   mut int empty = -1
   mut int i = 0
   while i < _MDI_MAX_SLABS {
      def int k = load64(_mdi_slab_revs, i * 16)
      if k == key { found = i break }
      if empty < 0 && k == 0 { empty = i }
      i += 1
   }
   if found >= 0 {
      store64(_mdi_slab_revs, load64(_mdi_slab_revs, found * 16 + 8) + 1, found * 16 + 8)
   } elif empty >= 0 {
      store64(_mdi_slab_revs, key, empty * 16)
      store64(_mdi_slab_revs, 1, empty * 16 + 8)
   } else {
      invalidate_flat_mdi_bake()
   }
   0
}

fn _mdi_slab_rev(int key) int {
   if !_mdi_slab_revs || key == 0 { return 0 }
   mut int i = 0
   while i < _MDI_MAX_SLABS {
      if load64(_mdi_slab_revs, i * 16) == key {
         return load64(_mdi_slab_revs, i * 16 + 8)
      }
      i += 1
   }
   0
}

fn set_flat_mdi_parts_baked(bool v) any {
   "Reports whether the slab's per-part models are baked and stable across frames."
   _flat_mdi_parts_baked = v ? 1 : 0
   0
}

fn _mdi_slice_base(int sk_idx) int {
   if sk_idx == 0 { return 0 }
   if sk_idx == 1 { return 6144 }
   if sk_idx == 2 { return 7168 }
   if sk_idx == 3 { return 7680 }
   -1
}

fn _mdi_slice_limit(int sk_idx) int {
   if sk_idx == 0 { return 6144 }
   if sk_idx == 1 { return 1024 }
   if sk_idx == 2 { return 512 }
   if sk_idx == 3 { return 512 }
   0
}

mut ptr _mdi_mat_tmp = 0

fn update_flat_mdi_models(?ptr slab_ptr, int count) bool {
   "Updates per-part model matrices in-place in the baked _mdi_part_map slice without invalidating metadata or indirect runs."
   if !slab_ptr || count <= 0 || !_mdi_part_map || !_mdi_slot_keys || !_current_model { return false }
   def int slot = int(_current_frame)
   if slot < 0 || slot >= _frames_in_flight() { return false }
   def int key = int(slab_ptr)
   def int slab_rev = _mdi_slab_rev(key)
   def ptr sk_base = _mdi_slot_keys + slot * _MDI_MAX_SLABS * 112
   mut int sk_idx = -1
   mut int si = 0
   while si < _MDI_MAX_SLABS {
      if load64(sk_base + si * 112, 0) == key { sk_idx = si break }
      si += 1
   }
   if sk_idx < 0 { return false }
   def ptr sk = sk_base + sk_idx * 112
   if load64_h(sk, 8) != _mdi_bake_revision || load64_h(sk, 104) != slab_rev || load32_h(sk, 16) < count { return false }
   def int part_base = load32_h(sk, 96)
   def int part_limit = _mdi_slice_limit(sk_idx)
   if part_base < 0 || count > part_limit || part_base + count > _MDI_PART_CAP { return false }
   def base_model = _current_model
   def bool base_model_identity = _mat4_ptr_is_identity(base_model)
   def bool model_match = (base_model_identity && load32(sk, 20) == 1) || memcmp(sk + 32, base_model, 64) == 0
   if !model_match { return false }
   if !base_model_identity && !_mdi_mat_tmp { _mdi_mat_tmp = malloc(64) }
   def ptr md = _mdi_part_map + (slot * int(_MDI_PART_CAP) + part_base) * int(_MDI_PART_RECORD)
   mut int i = 0
   while i < count {
      def ptr src = slab_ptr + i * 256 + 64
      def ptr dst = md + i * _MDI_PART_RECORD
      if base_model_identity {
         memcpy(dst, src, 64)
      } elif _mdi_mat_tmp {
         _mat4_ptr_mul_store(base_model, src, _mdi_mat_tmp)
         memcpy(dst, _mdi_mat_tmp, 64)
      } else {
         _mat4_ptr_mul_store(base_model, src, dst)
      }
      i += 1
   }
   true
}

fn _mdi_enabled_cached() bool {
   def int gen = ui_profile.env_generation()
   if _mdi_env_gen != gen {
      _mdi_env_gen = gen
      ;; Custom shader layouts may not implement the per-part SSBO ABI.
      def bool custom = common.env_trim("NY_UI_SHADER_DIR").len>0 || (is_str(_cfg_vert_spv) && _cfg_vert_spv.len>0) || (is_str(_cfg_frag_spv) && _cfg_frag_spv.len>0) || common.env_truthy("NY_UI_VIRTUAL_TEXTURES")
      _mdi_env_cached = common.env_toggle("NY_VK_MDI", true) && !common.env_truthy("NY_VK_NO_MDI") && !custom ? 1 : 0
   }
   _mdi_env_cached == 1
}

mut int _mdi_trace_cached = -1

fn _mdi_trace() bool {
   def int gen = ui_profile.env_generation()
   if _mdi_trace_gen != gen {
      _mdi_trace_gen = gen
      _mdi_trace_cached = common.env_truthy("NY_MDI_TRACE") ? 1 : 0
   }
   _mdi_trace_cached == 1
}

;; Run record: [0]=pipe, [8]=sbuf, [16]=ibuf, [24]=index_type,
;; [28]=first command byte offset, [32]=part count, [40]=total indices (48 B).
fn _mdi_sync_texture(int id) bool {
   id < 0 || (id < MAX_TEXTURES && bindless_sync_texture_slot(id))
}

fn _mdi_sync_material(ptr mp) bool {
   def int base_tex = _norm_i32(load32_h(mp, 20))
   def int normal_tid = band(load32_h(mp, 100), 0xffff)
   def int mr_tid = band(bshr(load32_h(mp, 4), 16), 0x7fff) - 1
   def int ext2 = load32_h(mp, 108)
   ;; Prime every material on bake, including currently invisible parts.
   ;; A cull mask can reveal a part without ever visiting the scalar path.
   _mdi_sync_texture(base_tex) && vt_registry.table_for(base_tex) < 0 &&
   _mdi_sync_texture(_norm_i32(load32_h(mp, 12))) &&
   _mdi_sync_texture(_norm_i32(load32_h(mp, 28))) &&
   _mdi_sync_texture(mr_tid) &&
   (normal_tid >= MAX_TEXTURES || _mdi_sync_texture(normal_tid)) &&
   ((ext2 & 0x80000000) != 0 || band(ext2, 0xffff) >= MAX_TEXTURES || _mdi_sync_texture(band(ext2, 0xffff)))
}

fn _mdi_bake_metadata(ptr slab_ptr, int first, int count, int slot, int part_base, ptr model, bool model_identity) bool {
   ;; Compose with the same CPU function as the scalar path. The shader
   ;; receives identity as its group model, avoiding different rounding
   ;; from composing a nonidentity transform on the GPU.
   if !_mdi_part_map || slot < 0 || slot >= _frames_in_flight() || first < 0 || first > count || part_base < 0 || part_base + count > _MDI_PART_CAP { return false }
   def ptr md = _mdi_part_map + (slot * int(_MDI_PART_CAP) + part_base) * int(_MDI_PART_RECORD)
   mut i = first
   while i < count {
      def ptr base = slab_ptr + i * 256
      def ptr dst = md + i * _MDI_PART_RECORD
      if model_identity { memcpy(dst, base + 64, 64) }
      else { _mat4_ptr_mul_store(model, base + 64, dst) }
      def ptr mp = base + 136
      if !_mdi_sync_material(mp) { return false }
      store32(dst, 0, 64) ;; isMask (no mask, no geometry pass)
      store32(dst, load32_h(base, 132) != 0 ? 1 : 0, 68) ;; isUnlit
      store32(dst, load32_h(mp, 0), 72) ;; baseColor
      store32(dst, load32_h(mp, 4), 76) ;; metallic/roughness
      store32(dst, 0, 80) ;; viewportW: global (pushed)
      store32(dst, 0, 84) ;; viewportH: global (pushed)
      store32(dst, load32_h(mp, 96), 88) ;; bsdf4
      store32(dst, load32_h(mp, 104), 92) ;; bsdf5
      store32(dst, 0, 96) ;; camPos.x: global (pushed)
      store32(dst, 0, 100)
      store32(dst, 0, 104)
      store32(dst, load32_h(mp, 8), 108) ;; emissive
      store32(dst, _pack_emissive_tex_word(_norm_i32(load32_h(mp, 12)), load32_h(mp, 16)), 112)
      store32(dst, _pack_base_tex_word(_norm_i32(load32_h(mp, 20)), load32_h(mp, 112)), 116)
      store32(dst, load32_h(mp, 24), 120) ;; alpha
      store32(dst, _pack_occlusion_tex_word(_norm_i32(load32_h(mp, 28)), load32_h(mp, 32)), 124)
      store32(dst, load32_h(mp, 36), 128) ;; bsdf0
      store32(dst, load32_h(mp, 40), 132) ;; bsdf1
      store32(dst, load32_h(mp, 44), 136) ;; bsdf2
      store32(dst, load32_h(mp, 48), 140) ;; bsdf3
      store32(dst, load32_h(mp, 52), 144) ;; baseUvXf0
      store32(dst, load32_h(mp, 56), 148) ;; baseUvXf1
      store32(dst, load32_h(mp, 60), 152) ;; normalUvXf0
      store32(dst, load32_h(mp, 64), 156) ;; normalUvXf1
      store32(dst, load32_h(mp, 68), 160) ;; mrUvXf0
      store32(dst, load32_h(mp, 72), 164) ;; mrUvXf1
      store32(dst, load32_h(mp, 76), 168) ;; occlusionUvXf0
      store32(dst, load32_h(mp, 80), 172) ;; occlusionUvXf1
      store32(dst, load32_h(mp, 84), 176) ;; emissiveUvXf0
      store32(dst, load32_h(mp, 88), 180) ;; emissiveUvXf1
      store32(dst, _pack_normal_tex_word_current(_norm_normal_tex_word(load32_h(mp, 100)), load32_h(mp, 64)), 184)
      store32(dst, load32_h(mp, 108), 188) ;; ext2 tex word
      i += 1
   }
   true
}

fn _mdi_pipeline_supported(int p) bool {
   ;; Only built-in triangle variants with the lit shader's PartData ABI.
   p != 0 && (p == _pipeline || p == _nocull_pipeline ||
      p == _unlit_pipeline || p == _unlit_nocull_pipeline ||
      p == _flip_pipeline || p == _flip_unlit_pipeline ||
      p == _mesh_opaque_pipeline || p == _mesh_opaque_nocull_pipeline ||
      p == _mesh_opaque_nocull_flip_pipeline || p == _mesh_opaque_unlit_pipeline || p == _block_fade_pipeline ||
      p == _mesh_opaque_unlit_nocull_pipeline || p == _mesh_opaque_unlit_nocull_flip_pipeline ||
      p == _mesh_fast_opaque_pipeline || p == _mesh_fast_opaque_nocull_pipeline ||
      p == _mesh_fast_opaque_flip_pipeline || p == _mesh_fast_opaque_nocull_flip_pipeline ||
      p == _mesh_fast_env_opaque_pipeline || p == _mesh_fast_env_opaque_nocull_pipeline ||
      p == _mesh_fast_env_opaque_flip_pipeline || p == _mesh_fast_env_opaque_nocull_flip_pipeline ||
      p == _mesh_alpha_pipeline || p == _mesh_alpha_nocull_pipeline ||
      p == _mesh_alpha_nocull_flip_pipeline || p == _mesh_alpha_unlit_pipeline ||
      p == _mesh_alpha_unlit_nocull_pipeline || p == _mesh_alpha_unlit_nocull_flip_pipeline ||
      p == _mesh_alpha_flip_pipeline || p == _mesh_alpha_unlit_flip_pipeline)
}

fn _mdi_ensure_run_cache() bool {
   if !_mdi_draw_map && !_mdi_ensure_draw_buffer() { return false }
   def int capacity = _frames_in_flight() * int(_MDI_PART_CAP)
   if !_mdi_run_slab { _mdi_run_slab = malloc(capacity * 48) }
   if !_mdi_run_cache { _mdi_run_cache = zalloc(capacity * 32) }
   if !_mdi_vis_cache { _mdi_vis_cache = malloc(capacity) }
   if !_mdi_cmd_scratch { _mdi_cmd_scratch = malloc(capacity * 20) }
   if !_mdi_run_tmp { _mdi_run_tmp = malloc(48) }
   if !_mdi_slot_keys { _mdi_slot_keys = zalloc(_frames_in_flight() * _MDI_MAX_SLABS * 112) }
   if !_mdi_range_reuse { _mdi_range_reuse = zalloc(_frames_in_flight() * _MDI_REUSE_CAP * 40) }
   !!_mdi_run_slab && !!_mdi_run_cache && !!_mdi_vis_cache && !!_mdi_cmd_scratch && !!_mdi_run_tmp && !!_mdi_slot_keys && !!_mdi_range_reuse
}

@jit
fn _mdi_visibility_hash(ptr slab_ptr, int start_idx, int end_idx) int {
   ;; Visibility words of a part range folded into one key, so passes that
   ;; cull differently in one frame (shadow cascades) never share a slice.
   mut int h = 1469598103
   mut int i = start_idx
   while i < end_idx {
      def int active = load32_h(slab_ptr + i * 256, 228) != 0 ? 1 : 0
      h = ((h * 31) + active + 1) & 0x3fffffffffff
      i += 1
   }
   h
}

@jit
fn _mdi_visibility_matches(ptr slab_ptr, int start_idx, int end_idx, ptr mask) bool {
   mut int i = start_idx
   while i < end_idx {
      def int active = load32_h(slab_ptr + i * 256, 228) != 0 ? 1 : 0
      if active != load8(mask, i - start_idx) { return false }
      i += 1
   }
   true
}

@jit
fn _mdi_build_runs(ptr slab_ptr, int start_idx, int end_idx, int slot, int base_cmd, int stamp, int part_base) bool {
   ;; Reserve the entire range length even when some parts are culled.
   ;; Thus command and run regions never overlap and their addresses remain
   ;; stable as visibility changes. Each fence slot owns its own regions.
   if slot < 0 || slot >= _frames_in_flight() || start_idx < 0 || end_idx <= start_idx ||
   end_idx > _MDI_PART_CAP || base_cmd < 0 || base_cmd + end_idx - start_idx > _MDI_PART_CAP { return false }
   def int range_base = slot * int(_MDI_PART_CAP) + base_cmd
   def ptr rs = _mdi_run_slab + range_base * 48
   def ptr cache = _mdi_run_cache + range_base * 32
   def ptr mask = _mdi_vis_cache + range_base
   def int cached_start = load32_h(cache, 8)
   def int cached_end = load32_h(cache, 12)
   if load64_h(cache, 0) == stamp && cached_start == start_idx && cached_end == end_idx &&
   _mdi_visibility_matches(slab_ptr, start_idx, end_idx, mask) {
      _mdi_run_count = load32_h(cache, 16)
      _mdi_cmd_count = load32_h(cache, 20)
      _mdi_last_part = load32_h(cache, 24) - 1
      _prof_mdi_hits += 1
      return true
   }
   _prof_mdi_misses += 1
   ;; A different range length can overlap every later cached reservation
   ;; in this slot. Drop those headers before writing, including on failure.
   ;; When the range footprint is unchanged only this header must be invalidated.
   if cached_start == start_idx && cached_end == end_idx {
      store64_h(cache, 0, 0)
   } else {
      memset(cache, 0, (int(_MDI_PART_CAP) - base_cmd) * 32)
   }
   def int stride = _VKR_VERT_STRIDE
   def ptr dm = _mdi_draw_map + slot * int(_MDI_PART_CAP) * 20
   mut int cmds = base_cmd
   mut int runs = 0
   mut int last_part = -1
   mut int run_idx = -1
   mut int run_parts = 0
   mut int run_indices = 0
   mut int run_pipe = 0
   mut int run_sbuf = 0
   mut int run_ibuf = 0
   mut int run_itype = -1
   mut bool all_opaque = true
   mut i = start_idx
   while i < end_idx {
      def ptr base = slab_ptr + i * 256
      def int active = load32_h(base, 228) != 0 ? 1 : 0
      store8(mask, active, i - start_idx)
      if active == 0 { i += 1 continue }
      if (load32_h(base + 136, 24) & 3) == 2
      || band(bshr(load32_h(base + 136, 36), 16), 255) > 0
      || (load32_h(base + 136, 104) & 0xffff) != 0 { all_opaque = false }
      def pipe = int(load64(base, 8))
      def sbuf = int(load64(base, 16))
      def soff = load64_h(base, 24)
      def ibuf = int(load64(base, 32))
      def ioff = load64_h(base, 40)
      def idx_count = load32_h(base, 48)
      def index_type = load32_h(base, 56)
      def topo = load32_h(base, 60)
      def int idx_size = (index_type == 1) ? 4 : 2
      ;; Whole-or-nothing: every part must be an aligned indexed triangle so
      ;; the whole range can go through MDI; otherwise the caller falls back
      ;; to the scalar loop for the entire range.
      if topo != 0 || !_mdi_pipeline_supported(pipe) || !sbuf || !ibuf || idx_count <= 0 ||
      (index_type != 0 && index_type != 1) || soff < 0 || ioff < 0 ||
      (soff % stride) != 0 || (ioff % idx_size) != 0 ||
      soff / stride > 0x7fffffff || ioff / idx_size > 0xffffffff { return false }
      if run_idx < 0 || pipe != run_pipe || sbuf != run_sbuf || ibuf != run_ibuf || index_type != run_itype ||
      run_parts >= _mdi_draw_limit || run_indices + idx_count > 0xffffffff {
         if run_idx >= 0 {
            store32(rs, run_parts, run_idx * 48 + 32)
            store32(rs, run_indices, run_idx * 48 + 40)
         }
         if runs >= end_idx - start_idx { return false }
         run_idx = runs
         runs += 1
         store64(rs, pipe, run_idx * 48)
         store64(rs, sbuf, run_idx * 48 + 8)
         store64(rs, ibuf, run_idx * 48 + 16)
         store32(rs, index_type, run_idx * 48 + 24)
         store32(rs, slot * int(_MDI_PART_CAP) * 20 + cmds * 20, run_idx * 48 + 28)
         run_parts = 0
         run_indices = 0
         run_pipe = pipe
         run_sbuf = sbuf
         run_ibuf = ibuf
         run_itype = index_type
      }
      if cmds >= _MDI_PART_CAP { return false }
      store32(dm, idx_count, cmds * 20)
      store32(dm, 1, cmds * 20 + 4)
      store32(dm, ioff / idx_size, cmds * 20 + 8)
      store32(dm, soff / stride, cmds * 20 + 12)
      store32(dm, i + part_base, cmds * 20 + 16)
      cmds += 1
      run_parts += 1
      run_indices += idx_count
      last_part = i
      i += 1
   }
   if run_idx >= 0 {
      store32(rs, run_parts, run_idx * 48 + 32)
      store32(rs, run_indices, run_idx * 48 + 40)
   }
   def int range_cmds = cmds - base_cmd
   ;; Opaque ranges are order-independent under depth testing. Stable-sort
   ;; runs by full bind state and merge adjacent equal states so a packed
   ;; scene with interleaved material/cull variants does not rebind the same
   ;; pipeline dozens of times per frame.
   if all_opaque && runs > 1 {
      def ptr tmp = _mdi_run_tmp
      mut a = 1
      while a < runs {
         memcpy(tmp, rs + a * 48, 48)
         def t_pipe = load64(tmp, 0)
         def t_sbuf = load64(tmp, 8)
         def t_ibuf = load64(tmp, 16)
         def t_itype = load32_h(tmp, 24)
         mut b = a
         while b > 0 {
            def ptr prev = rs + (b - 1) * 48
            def p_pipe = load64(prev, 0)
            def p_sbuf = load64(prev, 8)
            def p_ibuf = load64(prev, 16)
            def p_itype = load32_h(prev, 24)
            def bool ordered = p_pipe < t_pipe
            || (p_pipe == t_pipe && p_sbuf < t_sbuf)
            || (p_pipe == t_pipe && p_sbuf == t_sbuf && p_ibuf < t_ibuf)
            || (p_pipe == t_pipe && p_sbuf == t_sbuf && p_ibuf == t_ibuf && p_itype <= t_itype)
            if ordered { break }
            memcpy(rs + b * 48, prev, 48)
            b -= 1
         }
         memcpy(rs + b * 48, tmp, 48)
         a += 1
      }
      def int buf_base = slot * int(_MDI_PART_CAP) * 20
      def ptr scratch = _mdi_cmd_scratch + slot * int(_MDI_PART_CAP) * 20
      mut int out_cmds = 0
      mut int out_runs = 0
      mut int rr = 0
      while rr < runs {
         def ptr src = rs + rr * 48
         def pipe = int(load64(src, 0))
         def sbuf = int(load64(src, 8))
         def ibuf = int(load64(src, 16))
         def itype = load32_h(src, 24)
         def cmd_off = load32_h(src, 28)
         def nparts = load32_h(src, 32)
         def run_indices = load32_h(src, 40)
         memcpy(scratch + out_cmds * 20, dm + (cmd_off - buf_base), nparts * 20)
         def bool merge = false
         if out_runs > 0 {
            def ptr prev = rs + (out_runs - 1) * 48
            merge = int(load64(prev, 0)) == pipe && int(load64(prev, 8)) == sbuf
            && int(load64(prev, 16)) == ibuf && load32_h(prev, 24) == itype
         }
         if merge {
            def ptr prev = rs + (out_runs - 1) * 48
            store32(prev, load32_h(prev, 32) + nparts, 32)
            store32(prev, load32_h(prev, 40) + run_indices, 40)
         } else {
            def ptr dst = rs + out_runs * 48
            store64(dst, pipe, 0)
            store64(dst, sbuf, 8)
            store64(dst, ibuf, 16)
            store32(dst, itype, 24)
            store32(dst, buf_base + (base_cmd + out_cmds) * 20, 28)
            store32(dst, nparts, 32)
            store32(dst, run_indices, 40)
            out_runs += 1
         }
         out_cmds += nparts
         rr += 1
      }
      memcpy(dm + base_cmd * 20, scratch, out_cmds * 20)
      runs = out_runs
   }
   _mdi_run_count = runs
   _mdi_cmd_count = range_cmds
   _mdi_last_part = last_part
   store32(cache, start_idx, 8)
   store32(cache, end_idx, 12)
   store32(cache, runs, 16)
   store32(cache, _mdi_cmd_count, 20)
   store32(cache, last_part + 1, 24)
   store64_h(cache, stamp, 0)
   true
}

@jit
fn _mdi_try_draw(ptr slab_ptr, int start_idx, int end_idx, any base_model, bool base_model_identity) int {
   def bool mdi_trace_on = _mdi_trace()
   if !_mdi_enabled_cached() || _flat_mdi_parts_baked == 0 {
      if mdi_trace_on { ui_profile.print_text("[mdi:skip] enabled=" + to_str(_mdi_enabled_cached()) + " baked=" + to_str(_flat_mdi_parts_baked)) }
      return -1
   }
   ;; Geometry modes 1/2/3/5/6 use the same material ABI and a global
   ;; pass selector; mode 4 additionally requires a per-draw GIBS owner.
   if !_mdi_device_supported || !_mdi_part_full || _geometry_pass == 4 ||
   _peel_draw_word != 0 || _is_wireframe || _last_is_mask != 0 ||
   !vk_state.frame_open() || !_vk_flat_fast_on_cached() { return -1 }
   if !_bindless_ds || !_current_frame_ubo_ds || _use_custom_pc ||
   !_handle_ok(_current_frame_cb) || !_handle_ok(_pipeline_layout) ||
   !_static_vbo_ptr || !_static_off_ptr || !base_model {
      if mdi_trace_on { ui_profile.print_text("[mdi:skip] bindless=" + to_str(_bindless_ds != 0) + " custom_pc=" + to_str(_use_custom_pc) + " cb=" + to_str(_handle_ok(_current_frame_cb)) + " layout=" + to_str(_handle_ok(_pipeline_layout))) }
      return -1
   }
   if start_idx < 0 || end_idx <= start_idx || end_idx > _MDI_PART_CAP { return -1 }
   def t_b0 = mdi_trace_on ? ticks() : 0
   def key = int(slab_ptr)
   def slot = int(_current_frame)
   if slot < 0 || slot >= _frames_in_flight() || !_mdi_ensure_run_cache() { return -1 }
   def frame_key = int(_total_frames)
   if frame_key != _mdi_cursor_frame {
      _mdi_cursor_frame = frame_key
      _mdi_cursor_cmds = 0
      _mdi_cursor_parts = 0
      memset(_mdi_range_reuse + slot * _MDI_REUSE_CAP * 40, 0, _MDI_REUSE_CAP * 40)
   }
   def int slab_rev = _mdi_slab_rev(key)
   ;; Find or allocate one of _MDI_MAX_SLABS entries for this frame slot.
   def ptr sk_base = _mdi_slot_keys + slot * _MDI_MAX_SLABS * 112
   mut int sk_idx = -1
   mut int si = 0
   mut int free_idx = -1
   while si < _MDI_MAX_SLABS {
      def ptr cand = sk_base + si * 112
      def int ck = load64(cand, 0)
      if ck == key { sk_idx = si break }
      if free_idx < 0 && ck == 0 { free_idx = si }
      si += 1
   }
   if sk_idx < 0 {
      if free_idx >= 0 { sk_idx = free_idx }
      else {
         if _mdi_cursor_cmds > 0 { return -1 }
         sk_idx = 0
      }
   }
   def ptr sk = sk_base + sk_idx * 112
   def bool model_match = (base_model_identity && load32(sk, 20) == 1) ||
   memcmp(sk + 32, base_model, 64) == 0
   def int cur_part_base = load32_h(sk, 96)
   def same_bake = load64(sk, 0) == key && load64_h(sk, 8) == _mdi_bake_revision &&
   load64_h(sk, 104) == slab_rev && model_match
   def int part_limit = _mdi_slice_limit(sk_idx)
   def int fixed_base = _mdi_slice_base(sk_idx)
   if fixed_base < 0 || end_idx > part_limit || fixed_base + end_idx > _MDI_PART_CAP { return -1 }
   mut int part_base = fixed_base
   if !same_bake {
      _mdi_bake_stamp += 1
      store64(sk, key, 0)
      store64_h(sk, _mdi_bake_revision, 8)
      store32(sk, 0, 16)
      store32(sk, base_model_identity ? 1 : 0, 20)
      store64_h(sk, _mdi_bake_stamp, 24)
      store32(sk, part_base, 96)
      store64(sk, slab_rev, 104)
      memcpy(sk + 32, base_model, 64)
   }
   def int slot_count = load32_h(sk, 16)
   if slot_count < end_idx {
      if !_mdi_bake_metadata(slab_ptr, slot_count, end_idx, slot, part_base, base_model, base_model_identity) {
         if mdi_trace_on { ui_profile.print_text("[mdi:skip] bake failed count=" + to_str(end_idx)) }
         return -1
      }
      store32(sk, end_idx, 16)
   }
   def int stamp = load64_h(sk, 24)
   ;; Reuse an already-built indirect command/run slice for the same
   ;; (stamp, start_idx, end_idx) within this frame (multiple --studio passes).
   ;; The commands are read when the GPU runs the frame, so a slice built
   ;; for one visibility must not serve a pass that culls differently.
   def ptr rr_base = _mdi_range_reuse + slot * _MDI_REUSE_CAP * 40
   def int vis_hash = _mdi_visibility_hash(slab_ptr, start_idx, end_idx)
   mut int use_base_cmd = -1
   mut int ri = 0
   while ri < _MDI_REUSE_CAP {
      def ptr re = rr_base + ri * 40
      if load64(re, 0) == stamp && load32_h(re, 8) == start_idx && load32_h(re, 12) == end_idx &&
      load64(re, 32) == vis_hash {
         use_base_cmd = load32_h(re, 16)
         _mdi_run_count = load32_h(re, 20)
         _mdi_cmd_count = load32_h(re, 24)
         _mdi_last_part = load32_h(re, 28) - 1
         _prof_mdi_hits += 1
         break
      }
      ri += 1
   }
   mut int base_cmd = use_base_cmd
   if base_cmd < 0 {
      base_cmd = _mdi_cursor_cmds
      if base_cmd + end_idx - start_idx > _MDI_PART_CAP { return -1 }
      if !_mdi_build_runs(slab_ptr, start_idx, end_idx, slot, base_cmd, stamp, part_base) {
         if mdi_trace_on { ui_profile.print_text("[mdi:skip] run build failed start=" + to_str(start_idx) + " end=" + to_str(end_idx)) }
         return -1
      }
      _mdi_cursor_cmds = base_cmd + end_idx - start_idx
      mut int wi = 0
      while wi < _MDI_REUSE_CAP {
         def ptr re = rr_base + wi * 40
         if load64(re, 0) == 0 {
            store64(re, stamp, 0)
            store32(re, start_idx, 8)
            store32(re, end_idx, 12)
            store32(re, base_cmd, 16)
            store32(re, _mdi_run_count, 20)
            store32(re, _mdi_cmd_count, 24)
            store32(re, _mdi_last_part + 1, 28)
            store64(re, vis_hash, 32)
            break
         }
         wi += 1
      }
   }
   if mdi_trace_on { _prof_mdi_build_ns += ticks() - t_b0 }
   if mdi_trace_on { ui_profile.print_text("[mdi:call] frame=" + to_str(_total_frames) + " start=" + to_str(start_idx) + " end=" + to_str(end_idx) + " runs=" + to_str(_mdi_run_count) + " cmds=" + to_str(_mdi_cmd_count) + " base_cmd=" + to_str(base_cmd)) }
   if _mdi_cmd_count == 0 { return 0 }
   def t_s0 = mdi_trace_on ? ticks() : 0
   def cb = _current_frame_cb
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 3
      _flush()
   }
   _pc_model_only_ok = false
   ;; Refresh the staging push constants without pushing them yet; the MDI
   ;; push below sends the same full block with the per-part flag patched in,
   ;; so an immediate _sync_pc() would submit it twice on dirty frames.
   _sync_pc(true)
   ;; Push the global push constants once with the MDI flag (bit 28 of
   ;; isMask); the shaders then take per-part words from the SSBO. The flag
   ;; is patched into the staging PC and restored right after the push so
   ;; later scalar draws keep their own isMask value.
   def saved_mask = load32(_pc_buffer, 128)
   store32(_pc_buffer, bor(saved_mask, 0x10000000), 128)
   _store_identity_mat4(_pc_buffer + 64)
   cmd_push_constants(cb, _pipeline_layout, 0x00000001 | 0x00000010, 0, shader_pc_bytes(), _pc_buffer)
   store32(_pc_buffer, saved_mask, 128)
   memcpy(_pc_buffer + 64, _current_model, 64)
   ;; The GPU now has the MDI-flagged push constant; any following scalar draw
   ;; must re-push its own isMask word instead of relying on the cached state.
   _pc_dirty = true
   _pc_full_valid = false
   _bind_descriptors(cb)
   def ptr rs = _mdi_run_slab + (slot * int(_MDI_PART_CAP) + base_cmd) * 48
   mut r = 0
   mut drawn_parts = 0
   while r < _mdi_run_count {
      def pipe = int(load64(rs, r * 48))
      def sbuf = int(load64(rs, r * 48 + 8))
      def ibuf = int(load64(rs, r * 48 + 16))
      def itype = load32_h(rs, r * 48 + 24)
      def cmd_off = load32_h(rs, r * 48 + 28)
      def nparts = load32_h(rs, r * 48 + 32)
      def run_indices = load32_h(rs, r * 48 + 40)
      if nparts <= 0 { r += 1 continue }
      ;; Every pipeline/buffer and all binding scratch were prevalidated.
      ;; Once recording starts, a scalar fallback would duplicate draws.
      _ = _vkr_bind_pipeline_if_needed(cb, pipe)
      _ = _bind_static_vertex_buffer(cb, sbuf, 0)
      _ = _bind_static_index_buffer(cb, ibuf, 0, itype)
      cmd_draw_indexed_indirect(cb, _mdi_draw_buf, cmd_off, nparts, 20)
      vk_state.record_triangles(run_indices)
      vk_state.record_static_vertices(run_indices)
      vk_state.record_draw_call(false, true)
      drawn_parts += nparts
      r += 1
   }
   ;; The scalar range leaves its last visible material and texture active.
   ;; Preserve that state for intervening dynamic draws and overlays.
   if _mdi_last_part >= 0 { _sync_flat_part_shading(slab_ptr + _mdi_last_part * 256, true, true, false) }
   if mdi_trace_on { _prof_mdi_submit_ns += ticks() - t_s0 }
   _prof_mdi_frames += 1
   _prof_mdi_runs += _mdi_run_count
   _prof_mdi_cmds += _mdi_cmd_count
   if _prof_mdi_frames >= 24 {
      if mdi_trace_on {
         ui_profile.print_text("[mdiprof] frames=" + to_str(_prof_mdi_frames) +
            " build_us=" + to_str(float(_prof_mdi_build_ns) / 1000.0 / float(_prof_mdi_frames)) +
            " submit_us=" + to_str(float(_prof_mdi_submit_ns) / 1000.0 / float(_prof_mdi_frames)) +
            " runs=" + to_str(_prof_mdi_runs) + " cmds=" + to_str(_prof_mdi_cmds) +
            " fallbacks=" + to_str(_prof_mdi_fallbacks) +
            " hits=" + to_str(_prof_mdi_hits) + " misses=" + to_str(_prof_mdi_misses))
      }
      _prof_mdi_frames, _prof_mdi_build_ns, _prof_mdi_submit_ns = 0, 0, 0
      _prof_mdi_runs, _prof_mdi_cmds, _prof_mdi_fallbacks = 0, 0, 0
      _prof_mdi_hits, _prof_mdi_misses = 0, 0
   }
   drawn_parts
}

fn _draw_parts_flat_range_impl(
   ?ptr slab_ptr,
   int start_idx,
   int end_idx,
   int pass_num,
   bool restore_model,
   bool sync_material_textures
) int {
   "Draws a contiguous range of flat packed scene parts with minimal interpreter overhead."
   if _scene_fast_trace_cached() {
      ui_profile.print_text("[scene:fast:vk] frame=" + to_str(_handle_ok(_current_frame_cb)) +
         " layout=" + to_str(_handle_ok(_pipeline_layout)) + " model=" + to_str(_handle_ok(_current_model)) +
         " slab=" + to_str(bool(slab_ptr)) + " start=" + to_str(start_idx) + " end=" + to_str(end_idx))
   }
   if !_handle_ok(_current_frame_cb) || !_handle_ok(_pipeline_layout) || !_handle_ok(_current_model) { return 0 }
   if !slab_ptr || end_idx <= start_idx { return 0 }
   def saved_model = restore_model ? _snapshot_model_matrix(_scratch_model_saved_b) : 0
   def base_model = restore_model ? saved_model : _snapshot_model_matrix(_scratch_model_saved_a)
   mut drawn = 0
   _flat_range_reset_shading_cache()
   def flat_fast_on = _vk_flat_fast_on_cached()
   def base_model_identity = !base_model || _mat4_ptr_is_identity(base_model)
   if _flat_mdi_parts_baked != 0 && sync_material_textures {
      def mdi_n = _mdi_try_draw(slab_ptr, int(start_idx), int(end_idx), base_model, base_model_identity)
      if mdi_n < 0 { _prof_mdi_fallbacks += 1 }
      if mdi_n >= 0 {
         ;; _mdi_try_draw only reads _current_model and already restores the
         ;; push-constant staging state, so no model copy or extra dirtying is needed.
         if _current_is_unlit { set_unlit(false) }
         return mdi_n
      }
   }
   _flat_pc_cache_active = _flat_pc_cache_default
   if _flat_pc_cache_active {
      _flat_pc_env_scene = _packed_env_scene_word()
      _flat_pc_env_spec = _packed_env_spec_word()
   }
   mut ptr cache_base = 0
   if !base_model_identity { cache_base = _flat_model_cache_prepare(slab_ptr, int(end_idx), base_model) }
   def trace_part_models = _trace_light_detail
   mut last_model_key = 0
   mut traced_part = 0
   def fr_on = _fr_prof_enabled()
   _fr_prof_on = fr_on
   def trace_group_end = _trace_group ? (int(start_idx) + common.env_int_clamped("NY_UI_GROUP_TRACE_LIMIT", 6, 1, 4096)) : 0
   mut i = int(start_idx)
   while i < int(end_idx) {
      def base = slab_ptr + i * 256
      if !_flat_part_active(base) { i += 1 continue }
      def fr_t0 = fr_on ? ticks() : 0
      if base_model_identity { last_model_key = _flat_range_sync_model_cache_raw(base, last_model_key) }
      elif cache_base { last_model_key = _flat_range_sync_model_cache_cached(base, i, cache_base, last_model_key) }
      else { last_model_key = _flat_range_sync_model_cache_composed(base, last_model_key, base_model) }
      if fr_on { def fr_t1 = ticks() _fr_model_ns += fr_t1 - fr_t0 _fr_parts += 1 }
      if trace_part_models && traced_part < 6 {
         print("[vk:part] idx=" + to_str(i) + " model_t=(" +
            to_str(load32_f32(base + 64, 48)) + "," +
            to_str(load32_f32(base + 64, 52)) + "," +
            to_str(load32_f32(base + 64, 56)) + ")")
         traced_part += 1
      }
      def fr_s0 = fr_on ? ticks() : 0
      def shade_changed = _flat_range_sync_shading_cache(base, sync_material_textures)
      if fr_on { _fr_shade_ns += ticks() - fr_s0 }
      _pc_model_only_ok = _model_dirty && !shade_changed && _pc_full_valid && !_mvp_dirty && !_use_custom_pc
      def sbuf = load64(base, 16)
      if !sbuf { i += 1 continue }
      def soff = load64_h(base, 24)
      def ibuf = load64(base, 32)
      def ioff = load64_h(base, 40)
      def idx_count = load32_h(base, 48)
      def draw_count = load32_h(base, 52)
      def index_type = load32_h(base, 56)
      def topo = load32_h(base, 60)
      def pipe = load64(base, 8)
      if _trace_group && i < trace_group_end {
         def mat_ptr = base + 136
         ui_profile.print_text("[group:draw] part=" + to_str(i) +
            " sbuf=" + to_str(sbuf) +
            " ibuf=" + to_str(ibuf) +
            " soff=" + to_str(soff) +
            " ioff=" + to_str(ioff) +
            " draw=" + to_str(draw_count) +
            " idx=" + to_str(idx_count) +
            " itype=" + to_str(index_type) +
            " topo=" + to_str(topo) +
            " tex=" + to_str(load32_h(base, 0)) +
            " matKey=" + to_str(load32_h(base, 128)) +
            " matTex=" + to_str(load32_h(mat_ptr, 20)) +
            " normal=0x" + text.to_hex(load32_h(mat_ptr, 100)))
      }
      def fr_d0 = fr_on ? ticks() : 0
      def part_drawn = _draw_flat_part_buffers_loaded(base, sbuf, soff, ibuf, ioff, idx_count, draw_count, index_type, topo, pipe, flat_fast_on)
      _pc_model_only_ok = false
      if fr_on { _fr_draw_ns += ticks() - fr_d0 }
      if _trace_group && i < trace_group_end {
         ui_profile.print_text("[group:draw-result] part=" + to_str(i) +
            " result=" + to_str(part_drawn) +
            " draws=" + to_str(vk_state._frame_draw_calls) +
            " static=" + to_str(vk_state._frame_static_draw_calls) +
            " indexed=" + to_str(vk_state._frame_indexed_draw_calls))
      }
      drawn += part_drawn
      i += 1
   }
   _flat_pc_cache_active = false
   if saved_model && _current_model {
      memcpy(_current_model, saved_model, 64)
      _model_dirty = true
      _pc_dirty = true
   } elif base_model {
      _restore_flat_base_model(base_model)
   }
   if _current_is_unlit { set_unlit(false) }
   if fr_on {
      _fr_calls += 1
      if _fr_calls >= 24 {
         print("[frprof] calls=" + to_str(_fr_calls) + " parts=" + to_str(_fr_parts) + " model_us=" + to_str(float(_fr_model_ns) / 1000.0 / float(_fr_calls)) + " shade_us=" + to_str(float(_fr_shade_ns) / 1000.0 / float(_fr_calls)) + " draw_us=" + to_str(float(_fr_draw_ns) / 1000.0 / float(_fr_calls)) + " chk_us=" + to_str(float(_fr_chk_ns) / 1000.0 / float(_fr_calls)) + " pipe_us=" + to_str(float(_fr_pipe_ns) / 1000.0 / float(_fr_calls)) + " pc_us=" + to_str(float(_fr_pc_ns) / 1000.0 / float(_fr_calls)) + " vb_us=" + to_str(float(_fr_vb_ns) / 1000.0 / float(_fr_calls)) + " cmd_us=" + to_str(float(_fr_cmd_ns) / 1000.0 / float(_fr_calls)) + " stat_us=" + to_str(float(_fr_stat_ns) / 1000.0 / float(_fr_calls)) + " fpflag=" + to_str(_fr_prof_on) + " base_id=" + to_str(base_model_identity) + " tch=" + to_str(_fr_tex_changes) + " uch=" + to_str(_fr_unlit_changes) + " mch=" + to_str(_fr_mat_changes) + " mrl=" + to_str(_fr_mat_reloads) + " tex_ms=" + to_str(float(_fr_tex_ns)/1000.0/float(_fr_calls)) + " mat_ms=" + to_str(float(_fr_mat_ns)/1000.0/float(_fr_calls)))
         _fr_calls, _fr_parts, _fr_model_ns, _fr_shade_ns, _fr_draw_ns = 0, 0, 0, 0, 0
         _fr_chk_ns, _fr_pipe_ns, _fr_pc_ns, _fr_vb_ns, _fr_cmd_ns, _fr_stat_ns = 0, 0, 0, 0, 0, 0
         _fr_tex_changes, _fr_unlit_changes, _fr_mat_changes, _fr_mat_reloads = 0, 0, 0, 0
         _fr_tex_ns, _fr_mat_ns = 0, 0
      }
   }
   drawn
}

fn _vk_begin_frame_prepare_swapchain(bool has_surface) bool {
   if _swapchain_recreate_pending {
      mut cur_ww = _pending_resize_w > 0 ? _pending_resize_w : _swapchain_extent_w
      mut cur_wh = _pending_resize_h > 0 ? _pending_resize_h : _swapchain_extent_h
      if cur_ww <= 0 || cur_wh <= 0 { return _vk_begin_false("pending_invalid_size") }
      _pending_resize_w, _pending_resize_h = cur_ww, cur_wh
   }
   if _swapchain_recreate_pending {
      _vk_stage("begin.recreate")
      def _t_recreate = _vk_profile_enabled() ? ticks() : 0
      def force_recreate = _swapchain_recreate_force
      if _resize_debounce_waiting(force_recreate) {
         _vk_stage("begin.recreate.defer")
      } else {
         _swapchain_recreate_pending = false
         _swapchain_recreate_force = false
         if !force_recreate && _pending_resize_w > 0 && _pending_resize_h > 0 &&
         _same_int_value(_pending_resize_w, _swapchain_extent_w) &&
         _same_int_value(_pending_resize_h, _swapchain_extent_h){
            _pending_resize_w, _pending_resize_h = 0, 0
            _pending_resize_stamp_ns = 0
         } else {
            _vk_stage("begin.recreate.call")
            if !_recreate_swapchain() { return _vk_begin_false("recreate_failed") }
            _pending_resize_w, _pending_resize_h = 0, 0
            _pending_resize_stamp_ns = 0
         }
      }
      if has_surface && !_handle_ok(_swapchain) {
         ui_profile.print_text("[begin_frame] FAIL: swapchain unavailable after recreate")
         return false
      }
      if _framebuffers_count < 1 {
         ui_profile.print_text("[begin_frame] FAIL: no framebuffers after recreate")
         return false
      }
      if _command_buffers_count < 1 {
         ui_profile.print_text("[begin_frame] FAIL: no command buffers after recreate")
         return false
      }
      if !_vk_frame_scratch_ready() { ui_profile.print_text("[begin_frame] FAIL: frame scratch buffers unavailable after recreate") return _vk_begin_false("scratch_after_recreate") }
      if !_vk_frame_targets_ready(has_surface) { ui_profile.print_text("[begin_frame] FAIL: frame targets unavailable after recreate") return _vk_begin_false("targets_after_recreate") }
   }
   true
}

fn _vk_begin_frame_acquire_image(bool has_surface, bool backend_is_wayland, bool backend_is_win32, bool _deep_on) bool {
   _vk_stage("begin.fence")
   _vk_stage("begin.fence.slab")
   if !_vk_handle_slab_ready(_fences_slab, _in_flight_fences_count, _current_frame) { return _vk_begin_false("fence_slab_not_ready") }
   _vk_stage("begin.fence.load")
   def fence = load64_h(_fences_slab, _current_frame * 8)
   if !_handle_ok(fence) { ui_profile.print_text("[begin_frame] FAIL: null fence at frame=" + to_str(_current_frame)) return false }
   def _t_wait = _deep_on ? ticks() : 0
   mut fence_wait_timeout = -1
   if has_surface && (backend_is_wayland || backend_is_win32) {
      fence_wait_timeout = _surface_wait_timeout_ns()
   }
   _vk_stage("begin.fence.wait")
   def wf = _wait_for_fence_with_host_pump(fence, fence_wait_timeout)
   _vk_stage("begin.fence.waited")
   if _deep_on { _vk_deep_begin_wait_ms = ui_profile.elapsed_ms(_t_wait) }
   if _same_int_value(wf, VK_NOT_READY) || _same_int_value(wf, VK_TIMEOUT) { return _vk_begin_false("fence_wait_timeout") }
   if wf { return _vk_begin_false("fence_wait_error_" + to_str(wf)) }
   ;; A slot's graphics fence proves that its binary compute dependency has
   ;; been consumed and that generated vertex data is no longer being read.
   async_compute.retire_graphics(_current_frame)
   _vk_stage("begin.fence.flush_delete")
   _flush_frame_deletion_queue(_current_frame)
   mut acq = 0
   _vk_stage("begin.frame.index_check")
   if _current_frame < 0 || _current_frame >= _frames_in_flight() {
      ui_profile.print_text("[begin_frame] FAIL: invalid frame index=" + to_str(_current_frame))
      return false
   }
   if has_surface {
      _vk_stage("begin.acquire.surface")
      if !_vk_handle_slab_ready(_sem_avail_slab, _image_available_semaphores_count, _current_frame) { return _vk_begin_false("sem_avail_not_ready") }
      def sem = load64_h(_sem_avail_slab, _current_frame * 8)
      def _t_acquire = _deep_on ? ticks() : 0
      mut acquire_timeout = -1
      if backend_is_wayland || backend_is_win32 {
         acquire_timeout = _surface_wait_timeout_ns()
      }
      if _vk_debug_basic == 1 {
         def backend_name = lib_uiw.backend()
         ui_profile.print_text("[gfx:vulkan] begin_frame before acquire backend=" + backend_name +
            " extent=" + to_str(_swapchain_extent_w) + "x" + to_str(_swapchain_extent_h) +
            " timeout_ns=" + to_str(acquire_timeout))
      }
      if backend_is_win32 { _pump_host_messages_if_needed() }
      acq = acquire_next_image_khr(_device, _swapchain, acquire_timeout, sem, 0, _ptr_img_idx)
      if backend_is_win32 { _pump_host_messages_if_needed() }
      if _vk_debug_basic == 1 { ui_profile.print_text("[gfx:vulkan] begin_frame after acquire result=" + to_str(acq)) }
      if _same_int_value(acq, VK_NOT_READY) || _same_int_value(acq, VK_TIMEOUT) {
         if _vk_debug_basic == 1 && !_logged_waiting_acquire {
            _logged_waiting_acquire = true
            def backend_name = lib_uiw.backend()
            ui_profile.print_text("[gfx:vulkan] acquire waiting backend=" + backend_name +
               " extent=" + to_str(_swapchain_extent_w) + "x" + to_str(_swapchain_extent_h) +
               " flags=0x" + text.to_hex(_current_window_flags))
         }
         return _vk_begin_false("acquire_wait")
      }
      _logged_waiting_acquire = false
      if _same_int_value(acq, -1000001004) {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] acquire out_of_date") }
         _schedule_swapchain_recreate(true)
         return _vk_begin_false("acquire_out_of_date")
      }
      if _same_int_value(acq, 1000001003) {
         if vk_state._debug_gfx_enabled && !_logged_suboptimal_acquire {
            ui_profile.print_text("[gfx:vulkan] acquire suboptimal continuing=true")
            _logged_suboptimal_acquire = true
         }
         _suboptimal_recreate_attempted = false
      }
      if !_same_int_value(acq, 0) && !_same_int_value(acq, 1000001003) { return _vk_begin_false("acquire_error_" + to_str(acq)) }
      if _deep_on { _vk_deep_begin_acquire_ms = ui_profile.elapsed_ms(_t_acquire) }
      _image_index = load32(_ptr_img_idx, 0)
   } else {
      _vk_stage("begin.acquire.headless")
      if _swapchain_image_count < 1 {
         ui_profile.print_text("[begin_frame] FAIL: invalid headless image count=" + to_str(_swapchain_image_count))
         return _vk_begin_false("headless_image_count")
      }
      _image_index = (_image_index + 1) % _swapchain_image_count
   }
   true
}

fn _vk_begin_frame_record_commands(bool _deep_on, bool has_surface) bool {
   if _vk_stage_trace_on { _vk_stage("begin.acquire.done") }
   if _vk_stage_trace_on { _vk_stage("begin.reset_fence") }
   def _t_reset_fence = _deep_on ? ticks() : 0
   reset_fences(_device, 1, _ptr_fence)
   if _deep_on { _vk_deep_begin_reset_fence_ms = ui_profile.elapsed_ms(_t_reset_fence) }
   if _vk_stage_trace_on { _vk_stage("begin.image.validate") }
   if _image_index >= _framebuffers_count {
      ui_profile.print_text("[begin_frame] FAIL: invalid image_index=" + to_str(_image_index))
      return false
   }
   if !_vk_handle_slab_ready(_framebuffers_slab, _framebuffers_count, _image_index) { return _vk_begin_false("framebuffer_slab_not_ready") }
   if _vk_stage_trace_on { _vk_stage("begin.image.framebuffer") }
   def fb = load64_h(_framebuffers_slab, _image_index * 8)
   if !_handle_ok(fb) { ui_profile.print_text("[begin_frame] FAIL: null or zero framebuffer at index=" + to_str(_image_index)) return false }
   def bool guarded=_ui_cache_expected_epoch>=0
   def bool valid_cache=!guarded || (_ui_cache_expected_epoch==_ui_cache_epoch && ui_cache_supported() && _image_index>=0 && _image_index<30 && (_ui_cache_expected_images & (1<<_image_index))!=0)
   def use_load_color_pass = _next_begin_load_color && valid_cache && _handle_ok(_render_pass_load_color_clear_depth)
   _ui_cache_did_load=guarded && use_load_color_pass
   _frame_load_color_pass = use_load_color_pass
   _ui_cache_expected_epoch=-1
   _ui_cache_expected_images=0
   _next_begin_load_color = false
   _frame_color_clear_override = false
   if !_handles_valid && !_vk_frame_scratch_ready() { ui_profile.print_text("[begin_frame] FAIL: frame scratch buffers unavailable before command recording") return false }
   if _vk_stage_trace_on { _vk_stage("begin.command.slab") }
   if !_vk_handle_slab_ready(_cmd_bufs_slab, _command_buffers_count, _current_frame) { return _vk_begin_false("cmd_slab_not_ready") }
   def cb = load64(_cmd_bufs_slab, _current_frame * 8)
   if !_handle_ok(cb) { ui_profile.print_text("[begin_frame] FAIL: null or zero command buffer") return false }
   def _t_begin_cmd = _deep_on ? ticks() : 0
   if _vk_stage_trace_on { _vk_stage("begin.command.reset") }
   def rcb = reset_command_buffer(cb, 0)
   if rcb != 0 { return _vk_begin_false("reset_command_buffer_failed_" + to_str(rcb)) }
   if _vk_stage_trace_on { _vk_stage("begin.command.begin") }
   if begin_command_buffer(cb, _ptr_bi) { return _vk_begin_false("begin_command_buffer_failed") }
   async_compute.graphics_begin(cb,_current_frame)
   if _vk_stage_trace_on { _vk_stage("begin.command.began") }
   stream.begin(cb, _current_frame)
   visibility.rotate(_current_frame)
   if _deep_on { _vk_deep_begin_cmd_ms = ui_profile.elapsed_ms(_t_begin_cmd) }
   if _vk_markers_enabled { vk_debug_marker_begin(cb, "Frame " + to_str(_total_frames), 0xFFFFFFFF) }
   if _vk_stage_trace_on { _vk_stage("begin.renderpass.setup") }
   mut clear_count = 0
   mut clear_values = 0
   if use_load_color_pass {
      store32_f32(_ptr_clear, _vk_reverse_z_cached ? 0.0 : 1.0, 16)
      store32(_ptr_clear, 0, 20)
      clear_count = 2
      clear_values = _ptr_clear
   } else {
      def cr = _clear_color_channel(_clear_r)
      def cg = _clear_color_channel(_clear_g)
      def cbg = _clear_color_channel(_clear_b)
      store32_f32(_ptr_clear, cr, 0)
      store32_f32(_ptr_clear, cg, 4)
      store32_f32(_ptr_clear, cbg, 8)
      store32_f32(_ptr_clear, _clear_a, 12)
      store32_f32(_ptr_clear, _vk_reverse_z_cached ? 0.0 : 1.0, 16)
      store32(_ptr_clear, 0, 20)
      clear_count = 2
      clear_values = _ptr_clear
   }
   store32(_ptr_ri, VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO, 0)
   store64_h(_ptr_ri, 0, 8)
   store64_h(_ptr_ri, use_load_color_pass ? _render_pass_load_color_clear_depth : _render_pass, 16)
   store64_h(_ptr_ri, fb, 24)
   store32(_ptr_ri, 0, 32)
   store32(_ptr_ri, 0, 36)
   store32(_ptr_ri, _swapchain_extent_w, 40)
   store32(_ptr_ri, _swapchain_extent_h, 44)
   store32(_ptr_ri, clear_count, 48)
   store64_h(_ptr_ri, clear_values, 56)
   def _t_begin_rp = _deep_on ? ticks() : 0
   if _vk_markers_enabled { vk_debug_marker_begin(cb, "RenderPass", 0x3366FFFF) }
   if _vk_stage_trace_on { _vk_stage("begin.renderpass.begin") }
   cmd_begin_render_pass(cb, _ptr_ri, 0)
   if _vk_stage_trace_on { _vk_stage("begin.renderpass.began") }
   if _deep_on { _vk_deep_begin_rp_ms = ui_profile.elapsed_ms(_t_begin_rp) }
   if _vk_stage_trace_on { _vk_stage("begin.viewport") }
   store32_f32(_ptr_vp, 0.0, 0)
   store32_f32(_ptr_vp, float(_swapchain_extent_h), 4)
   store32_f32(_ptr_vp, float(_swapchain_extent_w), 8)
   store32_f32(_ptr_vp, -float(_swapchain_extent_h), 12)
   def reversed_depth=_vk_reverse_z_cached
   store32_f32(_ptr_vp, reversed_depth ? 1.0 : 0.0, 16)
   store32_f32(_ptr_vp, reversed_depth ? 0.0 : 1.0, 20)
   cmd_set_viewport(cb, 0, 1, _ptr_vp)
   ;; Polygon-line draws can precede any explicit line stream. Set the
   ;; dynamic width in each new command buffer along with viewport state.
   cmd_set_line_width(cb, 1.0)
   def _t_vp = _deep_on ? ticks() : 0
   if _vk_stage_trace_on { _vk_stage("begin.scissor") }
   _clip_sw = -1
   _clip_sh = -1
   store32(_ptr_sci, 0, 0)
   store32(_ptr_sci, 0, 4)
   store32(_ptr_sci, _swapchain_extent_w, 8)
   store32(_ptr_sci, _swapchain_extent_h, 12)
   cmd_set_scissor(cb, 0, 1, _ptr_sci)
   _active_scissor_x, _active_scissor_y = 0, 0
   _active_scissor_w, _active_scissor_h = _swapchain_extent_w, _swapchain_extent_h
   if _vk_stage_trace_on { _vk_stage("begin.dynamic.done") }
   if _deep_on { _vk_deep_begin_vp_ms = ui_profile.elapsed_ms(_t_vp) }
   _current_frame_cb = cb
   _current_frame_ubo_ds = load64_h(_ubo_ds_slab, _current_frame * 8)
   _peel_draw_word=0
   _inspection_mask=0
   _lp_first_pass=false
   if _lp_frame_ready {
      _lp_frame_ready=false
      _scene_light_frame_mask=0
   }
   _gibs_radiance_frame=false
   if _gibs_frame_atlas>=0 {
      _gibs_frame_atlas=-1
      _scene_light_frame_mask=0
   }
   ;; A previous frame's negative view-depth slot certifies a peel only for
   ;; that completed prepass. Clear it before draws even if a caller skips
   ;; postfx.prepare_scene entirely this frame.
   if _lighting_block && load32_f32(_lighting_block,80)<0.0 {
      store32_f32(_lighting_block,0.0,80)
      _=_sync_scene_light_ubo()
   }
   ;; The fence for this frame has completed. Other frames can still sample
   ;; their own descriptor ranges while this slot is being repopulated.
   if band(_scene_light_frame_mask, 1 << _current_frame) == 0 { _ = _sync_scene_light_ubo() }
   _total_frames += 1
   _fps_count += 1
   if (_total_frames % 60) == 0 {
      _fps_curr = _fps_count
      _fps_count = 0
   }
   true
}

fn begin_frame() bool {
   "Prepares the renderer for a new frame(sync, acquire image, begin recording)."
   _vk_refresh_frame_env_cache()
   if _vk_stage_trace_on { _vk_stage("begin.enter") }
   def _prof_on = _vk_profile_on
   def _t_begin = ticks()
   def _profile_frame = _total_frames + 1
   def _deep_on = (_vk_deep_debug == 1) && ((_prof_on && ((_profile_frame % _vk_profile_every()) == 0)) || ((_profile_frame % _vk_deep_every()) == 0))
   def _t_begin_deep = _deep_on ? ticks() : 0
   if _vk_stage_trace_on { _vk_stage("begin.validate") }
   if !_handles_valid {
      if !_handle_ok(_device) { ui_profile.print_text("[begin_frame] FAIL: no device") return false }
      if !_handle_ok(_render_pass) { ui_profile.print_text("[begin_frame] FAIL: no render pass") return false }
      if !_handle_ok(_ubo_map) { ui_profile.print_text("[begin_frame] FAIL: no UBO map(uniform buffer not allocated or null)") return false }
      if !_handle_ok(_vertex_buffer) { ui_profile.print_text("[begin_frame] FAIL: no vertex buffer allocated") return false }
      if !_vk_frame_scratch_ready() { ui_profile.print_text("[begin_frame] FAIL: frame scratch buffers unavailable") return false }
      _handles_valid = true
   }
   def has_surface = _has_valid_surface_fast()
   def backend_is_wayland = has_surface && _backend_is_wayland_fast()
   def backend_is_win32 = has_surface && _backend_is_win32_fast()
   if _swapchain_image_count < 1 {
      ;; A failed recreation leaves no images: the surface is minimised, the
      ;; compositor is idle or locked, or the output went away. Retry on a
      ;; 100 ms cadence and yield in between; retrying and logging on every
      ;; call pinned a core and wrote tens of thousands of lines while the
      ;; screen was locked.
      def now_ns = ticks()
      if has_surface && (now_ns - _swapchain_lost_retry_ns) >= 100000000 {
         _swapchain_lost_retry_ns = now_ns
         _schedule_swapchain_recreate(true)
         _vk_begin_frame_prepare_swapchain(has_surface)
      }
      if _swapchain_image_count < 1 {
         if _swapchain_lost_since_ns == 0 {
            _swapchain_lost_since_ns = now_ns
            ui_profile.print_text("[begin_frame] swapchain unavailable; waiting for the surface")
         }
         msleep(16)
         return false
      }
   }
   if _swapchain_lost_since_ns != 0 {
      ui_profile.print_text("[begin_frame] swapchain restored after " +
         to_str((ticks() - _swapchain_lost_since_ns) / 1000000) + " ms")
      _swapchain_lost_since_ns = 0
   }
   if _framebuffers_count < 1 { ui_profile.print_text("[begin_frame] FAIL: no framebuffers allocated") return false }
   if _command_buffers_count < 1 { ui_profile.print_text("[begin_frame] FAIL: no command buffers allocated") return false }
   if !_vk_frame_targets_ready(has_surface) { ui_profile.print_text("[begin_frame] FAIL: frame targets unavailable") return false }
   if _vk_stage_trace_on { _vk_stage("begin.resize") }
   if (_swapchain_recreate_pending || has_surface) && !_vk_begin_frame_prepare_swapchain(has_surface) { return false }
   if _vk_stage_trace_on { _vk_stage("begin.reset") }
   vk_state.set_frame_open(false)
   _active_scene_color_tex_id = -1
   _flush_total = 0
   _flush_reason_tex = 0
   _flush_reason_pipe = 0
   _flush_reason_static = 0
   _flush_reason_special = 0
   _flush_reason_vertex_full = 0
   _pipeline_bind_count = 0
   _descriptor_bind_count = 0
   _prim_rect_quads = 0
   _prim_outline_quads = 0
   _prim_line_quads = 0
   _prim_raw_lines = 0
   _prim_raw_points = 0
   _prim_text_calls = 0
   _prim_text_glyphs = 0
   vk_state.reset_frame_draw_stats()
   _frame_begin_cpu_us = 0.0
   _frame_end_cpu_us = 0.0
   _frame_flush_cpu_us = 0.0
   _frame_sync_pc_cpu_us = 0.0
   _vk_deep_emit_frame = 0
   if _deep_on || _prof_on {
      _vk_deep_begin_recreate_ms = 0.0
      _vk_deep_begin_acquire_ms = 0.0
      _vk_deep_begin_wait_ms = 0.0
      _vk_deep_begin_reset_fence_ms = 0.0
      _vk_deep_begin_cmd_ms = 0.0
      _vk_deep_begin_rp_ms = 0.0
      _vk_deep_begin_vp_ms = 0.0
      _vk_deep_begin_total_ms = 0.0
      _vk_deep_end_flush_ms = 0.0
      _vk_deep_end_cmd_ms = 0.0
      _vk_deep_end_submit_ms = 0.0
      _vk_deep_end_present_ms = 0.0
      _vk_deep_end_total_ms = 0.0
   }
   if _vk_stage_trace_on { _vk_stage("begin.maybe_recreate") }
   if _deep_on && _vk_deep_should_emit(_profile_frame) && _deep_last_report_frame != _profile_frame {
      _deep_last_report_frame = _profile_frame
      print(
         "[vk] frame=" + to_str(_profile_frame)
         + " " + to_str(_swapchain_extent_w) + "x" + to_str(_swapchain_extent_h)
         + " img=" + to_str(_current_frame) + "/" + to_str(_swapchain_image_count)
      )
   }
   if !_vk_begin_frame_acquire_image(has_surface, backend_is_wayland, backend_is_win32, _deep_on) { return false }
   if !_vk_begin_frame_record_commands(_deep_on, has_surface) { return false }
   vk_state.set_frame_open(true)
   if _vk_stage_trace_on { _vk_stage("begin.mvp") }
   if !_skip_default_mvp_this_frame() { _update_default_mvp(vk_state.window_ref()) }
   if _vk_stage_trace_on { _vk_stage("begin.mvp.done") }
   if _vk_stage_trace_on { _vk_stage("begin.vertex.reset") }
   _vertex_offset = 0
   _last_flush_offset = 0
   _vertex_limit_hit = false
   _logged_vertex_limit_hit = false
   _current_frame_vertex_offset = _current_frame * _vertex_capacity
   if _vertex_map { _local_vertex_map = _vertex_map + _current_frame_vertex_offset }
   else { _local_vertex_map = 0 }
   if _vk_stage_trace_on { _vk_stage("begin.state.reset") }
   _last_bound_ds = 0
   _last_bound_tex_id = -1
   _last_bound_pipe = 0
   _last_bound_ubo_ds = 0
   _last_static_vbo = 0
   _last_static_vbo_off = 0
   _last_static_ibuf = 0
   _last_static_ibuf_off = -1
   _last_static_ibuf_type = -1
   _last_line_width = -1.0
   _target_pipeline = _pipeline
   _use_custom_pc = 0
   _current_texture_id = -1
   _current_tex_index = 0
   _batch_texture_id = -1
   _batch_tex_index = 0
   _mvp_dirty = true
   _pc_dirty = true
   _last_is_mask = 0
   if _vk_stage_trace_on { _vk_stage("begin.pipeline.validate") }
   mut frame_pipe = _pipeline
   if !_handle_ok(frame_pipe) {
      frame_pipe = _get_nocull_pipeline()
      if !_handle_ok(frame_pipe) { frame_pipe = _get_unlit_nocull_pipeline() }
   }
   if !_handle_ok(frame_pipe) { ui_profile.print_text("[begin_frame] FAIL: no graphics pipeline") return false }
   if !_handle_ok(_vertex_buffer) { ui_profile.print_text("[begin_frame] FAIL: vertex buffer is null or zero") return false }
   if _vk_stage_trace_on { _vk_stage("begin.flush.ptrs") }
   store64_h(_flush_off, _current_frame_vertex_offset, 0)
   store64_h(_flush_buf, _vertex_buffer, 0)
   _dynamic_vbo_bound = false
   if _vk_stage_trace_on { _vk_stage("begin.pc.init") }
   _store_identity_mat4(_current_model)
   _mvp_dirty = true
   _model_dirty = true
   _pc_dirty = true
   _pc_full_valid = false
   _pc_model_only_ok = false
   _last_is_mask = 0
   _last_is_unlit = _current_is_unlit
   _frame_begin_cpu_us = float(ticks() - _t_begin) / 1000.0
   if _deep_on { _vk_deep_begin_total_ms = ui_profile.elapsed_ms(_t_begin_deep) }
   if _vk_stage_trace_on { _vk_stage("begin.done open=" + to_str(vk_state.frame_open())) }
   true
}

@jit
fn set_unlit(bool unlit) any {
   "Marks lighting mode for subsequent draws without forcing an immediate flush."
   def val = unlit ? 1 : 0
   if val != _current_is_unlit {
      if _vk_stage_trace_on { _vk_stage("unlit.enter open=" + to_str(vk_state.frame_open())) }
      if _vertex_offset != _last_flush_offset { _flush() }
      _current_is_unlit = val
      _pc_dirty = true
      if _vk_stage_trace_on { _vk_stage("unlit.done open=" + to_str(vk_state.frame_open())) }
   }
   0
}

@jit
fn set_target_pipeline(?handle target) bool {
   "Selects the pipeline for later draws, flushing pending vertices when it changes."
   if _target_pipeline != target {
      if _vertex_offset != _last_flush_offset {
         _flush_reason = 4
         _flush()
      }
      _target_pipeline = target
      if _use_custom_pc != 0 {
         _use_custom_pc = 0
         _pc_dirty = true
         _pc_full_valid = false
      }
   }
   true
}

fn set_double_sided(bool enabled) any {
   "Marks subsequent lit draws as true double-sided surfaces so only those flip normals on backfaces."
   def val = enabled ? 1 : 0
   if val != _current_double_sided_lighting {
      if _vertex_offset != _last_flush_offset { _flush() }
      _current_double_sided_lighting = val
      def m = int(_current_metallic * 255.0) & 255
      def ro = int(_current_roughness * 255.0) & 255
      _current_metallic_roughness_u32 = m | (ro << 8)
      _pc_dirty = true
   }
   0
}

@jit
fn set_vertex_color_mode(int vc_mode) any {
   "Marks how subsequent draws use vertex color: 0=off, 1=primary, 4=multiply."
   def val = vc_mode
   if val != _current_vc_mode {
      if _vertex_offset != _last_flush_offset {
         _flush_reason = 2
         _flush()
      }
      _current_vc_mode = val
      _current_material_key = 0
      _material_state_serial += 1
      _current_base_tex_word = _pack_base_tex_word(_current_base_tex_id, _current_vc_mode)
      _pc_dirty = true
   }
   0
}

fn set_material(any base_color, any metallic, any roughness) any {
   "Sets PBR material parameters for subsequent draws."
   _current_base_color = base_color
   _current_metallic = metallic
   _current_roughness = roughness
   def r, g = int(base_color.get(0, 1.0) * 255.0) & 255, int(base_color.get(1, 1.0) * 255.0) & 255
   def b, a = int(base_color.get(2, 1.0) * 255.0) & 255, int(base_color.get(3, 1.0) * 255.0) & 255
   _current_base_color_u32 = r | (g << 8) | (b << 16) | (a << 24)
   def m = int(metallic * 255.0) & 255
   def ro = int(roughness * 255.0) & 255
   _current_metallic_roughness_u32 = m | (ro << 8)
   _current_emissive_u32 = 0
   _current_emissive_tex_id = -1
   _current_base_tex_id = -1
   _current_alpha_u32 = 0
   _current_occlusion_tex_id = -1
   _current_occlusion_uv_set = 0
   _current_base_uv_xf0 = 0
   _current_base_uv_xf1 = 0
   _current_normal_uv_xf0 = 0
   _current_normal_uv_xf1 = 0
   _current_mr_uv_xf0 = 0
   _current_mr_uv_xf1 = 0
   _current_occlusion_uv_xf0 = 0
   _current_occlusion_uv_xf1 = 0
   _current_emissive_uv_xf0 = 0
   _current_emissive_uv_xf1 = 0
   _current_bsdf0_u32 = 0
   _current_bsdf1_u32 = 0
   _current_bsdf2_u32 = 0
   _current_bsdf3_u32 = 0
   _current_bsdf4_u32 = 0
   _current_bsdf5_u32 = 0
   _current_ext2_tex_word = 0x80000000
   _current_vc_mode = 0
   _current_emissive_tex_word = 0x80000000
   _current_base_tex_word = 0x80000000
   _current_occlusion_tex_word = 0x80000000
   _current_normal_tex_word = 0x80000000
   _current_material_key = 0
   _material_state_serial += 1
   _pc_dirty = true
   0
}

fn _norm_i32(int v) int {
   if v > 2147483647 { return v - 4294967296 }
   return v
}

fn _norm_normal_tex_word(int v) int {
   def tid = band(v, 0xffff)
   if tid >= MAX_TEXTURES { return bor(band(v, 0xfffe0000), 0xffff) }
   v
}

fn _pack_emissive_tex_word(int tex_id, int uv_set) int {
   if tex_id < 0 { return 0x80000000 }
   mut word = band(tex_id, 0xffff)
   if band(uv_set, 1) != 0 { word = word | 0x10000 }
   if band(uv_set, 2) != 0 { word = word | 0x20000 }
   if band(uv_set, 4) != 0 { word = word | 0x40000 }
   word
}

@inline
fn _pack_base_tex_word(int tex_id, int vc_mode) int {
   mut flags = 0
   if band(vc_mode, 1) != 0 { flags = flags | 0x40000000 }
   if band(vc_mode, 4) != 0 { flags = flags | 0x10000000 }
   if band(vc_mode, 2) != 0 { flags = flags | 0x20000000 }
   if band(vc_mode, 8) != 0 { flags = flags | 0x04000000 }
   if band(vc_mode, 16) != 0 { flags = flags | 0x08000000 }
   if band(vc_mode, 32) != 0 { flags = flags | 0x02000000 }
   if band(vc_mode, 64) != 0 { flags = flags | 0x01000000 }
   ;; Bit 22 marks prelit voxel receivers of the dynamic sun map.
   if band(vc_mode, 128) != 0 { flags = flags | 0x00400000 }
   ;; Bit 21 selects the block world material and its weather payload.
   if band(vc_mode, 256) != 0 { flags = flags | 0x00200000 }
   if tex_id >= 0 && !_format_is_srgb(texture_format(tex_id)) { flags = flags | 0x02000000 }
   ;; Bit 23 is reserved for virtual base color. Keep the actual tail ID in
   ;; CPU material state for ownership, cache identity, and ordinary fallback.
   def table = vt_registry.table_for(tex_id)
   if table >= 0 { return table | flags | 0x00800000 }
   (tex_id >= 0 ? band(tex_id, 0xffff) : 0x80000000) | flags
}

fn _pack_occlusion_tex_word(int tex_id, int uv_set) int {
   if tex_id < 0 { return 0x80000000 }
   mut word = band(tex_id, 0xffff)
   if uv_set == 1 { word = word | 0x10000 }
   word
}

fn _pack_normal_tex_word_current(int normal_tex_id, int normal_uv_xf1) int {
   def normal_tid = band(normal_tex_id, 0xffff)
   if normal_tid < MAX_TEXTURES {
      ;; Bit 20 is reserved for unsigned BC5 normal-Z reconstruction.
      mut word = bor(band(normal_tex_id, 0xffee0000), normal_tid)
      if texture_format(normal_tid) == 141 { word = word | 0x100000 }
      if band(normal_uv_xf1, 0x40000000) != 0 { word = word | 0x10000 }
      return word
   }
   bor(band(normal_tex_id, 0xffee0000), 0xffff)
}

@inline
fn _material_state_no_sync_cached() bool {
   if _material_state_no_sync < 0 { _material_state_no_sync = common.env_truthy("NY_VK_MATERIAL_STATE_NO_SYNC") ? 1 : 0 }
   _material_state_no_sync == 1
}

@inline
fn _sync_current_material_texture_slots_impl(bool honor_no_sync_env) any {
   "Ensures every texture referenced by the current material has a valid bindless slot."
   if honor_no_sync_env && _material_state_no_sync_cached() { return 0 }
   if _current_base_tex_id >= 0 { bindless_sync_texture_slot(_current_base_tex_id) }
   def mr_word = band(bshr(_current_metallic_roughness_u32, 16), 0x7fff)
   def mr_tid = mr_word > 0 ? mr_word - 1 : -1
   if mr_tid >= 0 { bindless_sync_texture_slot(mr_tid) }
   def normal_tid = band(_current_normal_tex_id, 0xffff)
   if normal_tid < MAX_TEXTURES { bindless_sync_texture_slot(normal_tid) }
   if _current_emissive_tex_id >= 0 { bindless_sync_texture_slot(_current_emissive_tex_id) }
   if _current_occlusion_tex_id >= 0 { bindless_sync_texture_slot(_current_occlusion_tex_id) }
   if (_current_ext2_tex_word & 0x80000000) == 0 {
      def ext2_tid = band(_current_ext2_tex_word, 0xffff)
      if ext2_tid < MAX_TEXTURES { bindless_sync_texture_slot(ext2_tid) }
   }
   0
}

@jit
fn set_ui_material(int base_tex_id = -1, int alpha_u32 = 0, int vc_mode = 12) any {
   "Sets the compact material state used by 2D UI, text, and terminal draws."
   def next_base_tex_id = _norm_i32(base_tex_id)
   def next_base_tex_word = _pack_base_tex_word(next_base_tex_id, vc_mode)
   if _current_base_color_u32 == 0xffffffff &&
   _current_metallic_roughness_u32 == 0 &&
   _current_emissive_u32 == 0 &&
   _current_emissive_tex_id == -1 &&
   _current_emissive_uv_set == 0 &&
   _current_base_tex_id == next_base_tex_id &&
   _current_base_tex_word == next_base_tex_word &&
   _current_normal_tex_id == -1 &&
   _current_alpha_u32 == alpha_u32 &&
   _current_occlusion_tex_id == -1 &&
   _current_occlusion_uv_set == 0 &&
   _current_bsdf0_u32 == 0 &&
   _current_bsdf1_u32 == 0 &&
   _current_bsdf2_u32 == 0 &&
   _current_bsdf3_u32 == 0 &&
   _current_bsdf4_u32 == 0 &&
   _current_bsdf5_u32 == 0 &&
   _current_base_uv_xf0 == 0 &&
   _current_base_uv_xf1 == 0 &&
   _current_normal_uv_xf0 == 0 &&
   _current_normal_uv_xf1 == 0 &&
   _current_mr_uv_xf0 == 0 &&
   _current_mr_uv_xf1 == 0 &&
   _current_occlusion_uv_xf0 == 0 &&
   _current_occlusion_uv_xf1 == 0 &&
   _current_emissive_uv_xf0 == 0 &&
   _current_emissive_uv_xf1 == 0 &&
   _current_ext2_tex_word == 0x80000000 &&
   _current_vc_mode == vc_mode{
      return 0
   }
   _current_material_key = 0
   _material_state_serial += 1
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 2
      _flush()
   }
   _current_base_color_u32 = 0xffffffff
   _current_metallic_roughness_u32 = 0
   _current_emissive_u32 = 0
   _current_emissive_tex_id = -1
   _current_emissive_uv_set = 0
   _current_base_tex_id = next_base_tex_id
   _current_normal_tex_id = -1
   _current_alpha_u32 = alpha_u32
   _current_occlusion_tex_id = -1
   _current_occlusion_uv_set = 0
   _current_bsdf0_u32 = 0
   _current_bsdf1_u32 = 0
   _current_bsdf2_u32 = 0
   _current_bsdf3_u32 = 0
   _current_bsdf4_u32 = 0
   _current_bsdf5_u32 = 0
   _current_base_uv_xf0 = 0
   _current_base_uv_xf1 = 0
   _current_normal_uv_xf0 = 0
   _current_normal_uv_xf1 = 0
   _current_mr_uv_xf0 = 0
   _current_mr_uv_xf1 = 0
   _current_occlusion_uv_xf0 = 0
   _current_occlusion_uv_xf1 = 0
   _current_emissive_uv_xf0 = 0
   _current_emissive_uv_xf1 = 0
   _current_ext2_tex_word = 0x80000000
   _current_vc_mode = vc_mode
   _current_emissive_tex_word = 0x80000000
   _current_base_tex_word = next_base_tex_word
   _current_occlusion_tex_word = 0x80000000
   _current_normal_tex_word = -1
   if next_base_tex_id >= 0 { bind_texture(next_base_tex_id) }
   _pc_dirty = true
   0
}

fn set_material_packed(
   int base_color_u32, int material_u32, int emissive_u32 = 0, int emissive_tex_id = -1,
   int emissive_uv_set = 0, int base_tex_id = -1, int alpha_u32 = 0, int occlusion_tex_id = -1,
   int occlusion_uv_set = 0, int bsdf0_u32 = 0, int bsdf1_u32 = 0, int bsdf2_u32 = 0,
   int bsdf3_u32 = 0, int bsdf4_u32 = 0, int bsdf5_u32 = 0, int base_uv_xf0 = 0,
   int base_uv_xf1 = 0, int normal_uv_xf0 = 0, int normal_uv_xf1 = 0, int mr_uv_xf0 = 0,
   int mr_uv_xf1 = 0, int occlusion_uv_xf0 = 0, int occlusion_uv_xf1 = 0,
   int emissive_uv_xf0 = 0, int emissive_uv_xf1 = 0, int normal_tex_id = -1,
   int ext2_tex_word = 0x80000000, int vc_mode = 0
) any {
   "Sets packed base-color/material words directly for subsequent draws."
   def next_base_color_u32 = base_color_u32
   def next_material_u32 = material_u32
   def next_emissive_u32 = emissive_u32
   def next_emissive_tex_id = _norm_i32(emissive_tex_id)
   def next_emissive_uv_set = emissive_uv_set
   def next_base_tex_id = _norm_i32(base_tex_id)
   def next_normal_tex_id = _norm_normal_tex_word(normal_tex_id)
   def next_alpha_u32 = alpha_u32
   def next_occlusion_tex_id = _norm_i32(occlusion_tex_id)
   def next_occlusion_uv_set = occlusion_uv_set
   def next_bsdf0_u32 = bsdf0_u32
   def next_bsdf1_u32 = bsdf1_u32
   def next_bsdf2_u32 = bsdf2_u32
   def next_bsdf3_u32 = bsdf3_u32
   def next_bsdf4_u32 = bsdf4_u32
   def next_bsdf5_u32 = bsdf5_u32
   def next_base_uv_xf0 = base_uv_xf0
   def next_base_uv_xf1 = base_uv_xf1
   def next_normal_uv_xf0 = normal_uv_xf0
   def next_normal_uv_xf1 = normal_uv_xf1
   def next_mr_uv_xf0 = mr_uv_xf0
   def next_mr_uv_xf1 = mr_uv_xf1
   def next_occlusion_uv_xf0 = occlusion_uv_xf0
   def next_occlusion_uv_xf1 = occlusion_uv_xf1
   def next_emissive_uv_xf0 = emissive_uv_xf0
   def next_emissive_uv_xf1 = emissive_uv_xf1
   def next_ext2_tex_word = ext2_tex_word
   def next_vc_mode = vc_mode
   def next_emissive_tex_word = _pack_emissive_tex_word(next_emissive_tex_id, next_emissive_uv_set)
   def next_base_tex_word = _pack_base_tex_word(next_base_tex_id, next_vc_mode)
   def next_occlusion_tex_word = _pack_occlusion_tex_word(next_occlusion_tex_id, next_occlusion_uv_set)
   def next_normal_tex_word = _pack_normal_tex_word_current(next_normal_tex_id, next_normal_uv_xf1)
   if _current_base_color_u32 == next_base_color_u32 &&
   _current_metallic_roughness_u32 == next_material_u32 &&
   _current_emissive_u32 == next_emissive_u32 &&
   _current_emissive_tex_id == next_emissive_tex_id &&
   _current_emissive_uv_set == next_emissive_uv_set &&
   _current_base_tex_id == next_base_tex_id &&
   _current_base_tex_word == next_base_tex_word &&
   _current_normal_tex_id == next_normal_tex_id &&
   _current_alpha_u32 == next_alpha_u32 &&
   _current_occlusion_tex_id == next_occlusion_tex_id &&
   _current_occlusion_uv_set == next_occlusion_uv_set &&
   _current_bsdf0_u32 == next_bsdf0_u32 &&
   _current_bsdf1_u32 == next_bsdf1_u32 &&
   _current_bsdf2_u32 == next_bsdf2_u32 &&
   _current_bsdf3_u32 == next_bsdf3_u32 &&
   _current_bsdf4_u32 == next_bsdf4_u32 &&
   _current_bsdf5_u32 == next_bsdf5_u32 &&
   _current_base_uv_xf0 == next_base_uv_xf0 &&
   _current_base_uv_xf1 == next_base_uv_xf1 &&
   _current_normal_uv_xf0 == next_normal_uv_xf0 &&
   _current_normal_uv_xf1 == next_normal_uv_xf1 &&
   _current_mr_uv_xf0 == next_mr_uv_xf0 &&
   _current_mr_uv_xf1 == next_mr_uv_xf1 &&
   _current_occlusion_uv_xf0 == next_occlusion_uv_xf0 &&
   _current_occlusion_uv_xf1 == next_occlusion_uv_xf1 &&
   _current_emissive_uv_xf0 == next_emissive_uv_xf0 &&
   _current_emissive_uv_xf1 == next_emissive_uv_xf1 &&
   _current_ext2_tex_word == next_ext2_tex_word &&
   _current_vc_mode == next_vc_mode{
      return 0
   }
   _current_material_key = 0
   _material_state_serial += 1
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 2
      _flush()
   }
   _current_base_color_u32 = next_base_color_u32
   _current_metallic_roughness_u32 = next_material_u32
   _current_emissive_u32 = next_emissive_u32
   _current_emissive_tex_id = next_emissive_tex_id
   _current_emissive_uv_set = next_emissive_uv_set
   _current_base_tex_id = next_base_tex_id
   _current_normal_tex_id = next_normal_tex_id
   _current_alpha_u32 = next_alpha_u32
   _current_occlusion_tex_id = next_occlusion_tex_id
   _current_occlusion_uv_set = next_occlusion_uv_set
   _current_bsdf0_u32 = next_bsdf0_u32
   _current_bsdf1_u32 = next_bsdf1_u32
   _current_bsdf2_u32 = next_bsdf2_u32
   _current_bsdf3_u32 = next_bsdf3_u32
   _current_bsdf4_u32 = next_bsdf4_u32
   _current_bsdf5_u32 = next_bsdf5_u32
   _current_base_uv_xf0 = next_base_uv_xf0
   _current_base_uv_xf1 = next_base_uv_xf1
   _current_normal_uv_xf0 = next_normal_uv_xf0
   _current_normal_uv_xf1 = next_normal_uv_xf1
   _current_mr_uv_xf0 = next_mr_uv_xf0
   _current_mr_uv_xf1 = next_mr_uv_xf1
   _current_occlusion_uv_xf0 = next_occlusion_uv_xf0
   _current_occlusion_uv_xf1 = next_occlusion_uv_xf1
   _current_emissive_uv_xf0 = next_emissive_uv_xf0
   _current_emissive_uv_xf1 = next_emissive_uv_xf1
   _current_ext2_tex_word = next_ext2_tex_word
   _current_vc_mode = next_vc_mode
   _current_emissive_tex_word = next_emissive_tex_word
   _current_base_tex_word = next_base_tex_word
   _current_occlusion_tex_word = next_occlusion_tex_word
   _current_normal_tex_word = next_normal_tex_word
   if _current_base_tex_id >= 0 { bind_texture(_current_base_tex_id) }
   def mr_word = band(bshr(_current_metallic_roughness_u32, 16), 0x7fff)
   def mr_tid = mr_word > 0 ? mr_word - 1 : -1
   def normal_tid = band(_current_normal_tex_id, 0xffff)
   if mr_tid >= 0 { bindless_sync_texture_slot(mr_tid) }
   if normal_tid < MAX_TEXTURES { bindless_sync_texture_slot(normal_tid) }
   if _current_emissive_tex_id >= 0 { bindless_sync_texture_slot(_current_emissive_tex_id) }
   if _current_occlusion_tex_id >= 0 { bindless_sync_texture_slot(_current_occlusion_tex_id) }
   if (_current_ext2_tex_word & 0x80000000) == 0 {
      def ext2_tid = band(_current_ext2_tex_word, 0xffff)
      if ext2_tid < MAX_TEXTURES { bindless_sync_texture_slot(ext2_tid) }
   }
   if _trace_mat {
      def _base_tex_path = _texture_meta(_current_base_tex_id, "path", "")
      def _emit_tex_path = _texture_meta(_current_emissive_tex_id, "path", "")
      ui_profile.print_text("[vk:mat] base=0x" + text.to_hex(_current_base_color_u32) +
         " mat=0x" + text.to_hex(_current_metallic_roughness_u32) +
         " baseTex=" + to_str(_current_base_tex_id) +
         " basePath=" + to_str(_base_tex_path) +
         " emitTex=" + to_str(_current_emissive_tex_id) +
         " emitPath=" + to_str(_emit_tex_path) +
         " emit=0x" + text.to_hex(_current_emissive_u32) +
         " alpha=0x" + text.to_hex(_current_alpha_u32) +
         " occTex=" + to_str(_current_occlusion_tex_id) +
         " nrmTex=" + to_str(_current_normal_tex_id) +
         " ext2=0x" + text.to_hex(_current_ext2_tex_word) +
         " baseUvXf=0x" + text.to_hex(_current_base_uv_xf0) + "/0x" + text.to_hex(_current_base_uv_xf1) +
         " vc=" + to_str(_current_vc_mode) +
         " bsdf0=0x" + text.to_hex(_current_bsdf0_u32) +
         " bsdf1=0x" + text.to_hex(_current_bsdf1_u32) +
         " bsdf2=0x" + text.to_hex(_current_bsdf2_u32) +
         " bsdf3=0x" + text.to_hex(_current_bsdf3_u32) +
         " bsdf4=0x" + text.to_hex(_current_bsdf4_u32) +
         " bsdf5=0x" + text.to_hex(_current_bsdf5_u32))
   }
   _pc_dirty = true
   0
}

@inline
fn _set_material_from_slab_offsets(?ptr p, int bsdf4_off, int bsdf5_off, int ext2_off, int vc_mode) any {
   if !p { return 0 }
   set_material_packed(
      load32_h(p, 0),
      load32_h(p, 4),
      load32_h(p, 8),
      load32_h(p, 12),
      load32_h(p, 16),
      load32_h(p, 20),
      load32_h(p, 24),
      load32_h(p, 28),
      load32_h(p, 32),
      load32_h(p, 36),
      load32_h(p, 40),
      load32_h(p, 44),
      load32_h(p, 48),
      load32_h(p, bsdf4_off),
      load32_h(p, bsdf5_off),
      load32_h(p, 52),
      load32_h(p, 56),
      load32_h(p, 60),
      load32_h(p, 64),
      load32_h(p, 68),
      load32_h(p, 72),
      load32_h(p, 76),
      load32_h(p, 80),
      load32_h(p, 84),
      load32_h(p, 88),
      load32_h(p, 100),
      load32_h(p, ext2_off),
      vc_mode
   )
   0
}

fn set_material_from_slab_cached(?ptr p, int bsdf4_off=144, int bsdf5_off=148, int ext2_off=152, int vc_mode=0) any {
   "Sets material state from an immutable material slab, skipping unchanged repeats."
   if !p { return 0 }
   if _slab_mat_cache_serial == _material_state_serial &&
   _slab_mat_cache_ptr == p && _slab_mat_cache_vc == vc_mode &&
   _slab_mat_cache_bytes && memcmp(p, _slab_mat_cache_bytes, 160) == 0 { return 0 }
   if !_slab_mat_cache_bytes { _slab_mat_cache_bytes = malloc(160) }
   _set_material_from_slab_offsets(p, bsdf4_off, bsdf5_off, ext2_off, vc_mode)
   if _slab_mat_cache_bytes {
      memcpy(_slab_mat_cache_bytes, p, 160)
      _slab_mat_cache_ptr = p
      _slab_mat_cache_vc = vc_mode
      _slab_mat_cache_serial = _material_state_serial
   }
   0
}

fn _set_material_from_part_slab(?ptr p) any {
   if !p { return 0 }
   _set_material_from_slab_offsets(p, 96, 104, 108, load32_h(p, 112))
}

@inline
fn _cache_current_part_material(?ptr p) any {
   if !p { return 0 }
   if !_current_mat_slab_cache { _current_mat_slab_cache = _renderer_alloc(116) }
   memcpy(_current_mat_slab_cache, p, 116)
   _current_mat_slab_ptr = p
   0
}

@inline
fn _current_part_material_cached(?ptr p, int key) bool {
   key != 0 && key == _current_material_key && _current_mat_slab_cache &&
   vt_registry.word_matches(_current_base_tex_id, _current_base_tex_word) &&
   memcmp(p, _current_mat_slab_cache, 116) == 0
}

@inline
fn _current_part_material_fields_match(?ptr p, int key) bool {
   key != 0 && key == _current_material_key &&
   _current_base_color_u32 == load32_h(p, 0) &&
   _current_metallic_roughness_u32 == load32_h(p, 4) &&
   _current_emissive_u32 == load32_h(p, 8) &&
   _current_emissive_tex_id == _norm_i32(load32_h(p, 12)) &&
   _current_emissive_uv_set == load32_h(p, 16) &&
   _current_base_tex_id == _norm_i32(load32_h(p, 20)) &&
   vt_registry.word_matches(_current_base_tex_id, _current_base_tex_word) &&
   _current_alpha_u32 == load32_h(p, 24) &&
   _current_occlusion_tex_id == _norm_i32(load32_h(p, 28)) &&
   _current_occlusion_uv_set == load32_h(p, 32) &&
   _current_bsdf0_u32 == load32_h(p, 36) &&
   _current_bsdf1_u32 == load32_h(p, 40) &&
   _current_bsdf2_u32 == load32_h(p, 44) &&
   _current_bsdf3_u32 == load32_h(p, 48) &&
   _current_base_uv_xf0 == load32_h(p, 52) &&
   _current_base_uv_xf1 == load32_h(p, 56) &&
   _current_normal_uv_xf0 == load32_h(p, 60) &&
   _current_normal_uv_xf1 == load32_h(p, 64) &&
   _current_mr_uv_xf0 == load32_h(p, 68) &&
   _current_mr_uv_xf1 == load32_h(p, 72) &&
   _current_occlusion_uv_xf0 == load32_h(p, 76) &&
   _current_occlusion_uv_xf1 == load32_h(p, 80) &&
   _current_emissive_uv_xf0 == load32_h(p, 84) &&
   _current_emissive_uv_xf1 == load32_h(p, 88) &&
   _current_bsdf4_u32 == load32_h(p, 96) &&
   _current_normal_tex_id == _norm_normal_tex_word(load32_h(p, 100)) &&
   _current_bsdf5_u32 == load32_h(p, 104) &&
   _current_ext2_tex_word == load32_h(p, 108) &&
   _current_vc_mode == load32_h(p, 112)
}

@inline
fn _load_current_part_material(?ptr p, int key) any {
   _current_material_key = key
   _material_state_serial += 1
   _current_base_color_u32 = load32_h(p, 0)
   _current_metallic_roughness_u32 = load32_h(p, 4)
   _current_emissive_u32 = load32_h(p, 8)
   _current_emissive_tex_id = _norm_i32(load32_h(p, 12))
   _current_emissive_uv_set = load32_h(p, 16)
   _current_base_tex_id = _norm_i32(load32_h(p, 20))
   _current_alpha_u32 = load32_h(p, 24)
   _current_occlusion_tex_id = _norm_i32(load32_h(p, 28))
   _current_occlusion_uv_set = load32_h(p, 32)
   _current_bsdf0_u32 = load32_h(p, 36)
   _current_bsdf1_u32 = load32_h(p, 40)
   _current_bsdf2_u32 = load32_h(p, 44)
   _current_bsdf3_u32 = load32_h(p, 48)
   _current_base_uv_xf0 = load32_h(p, 52)
   _current_base_uv_xf1 = load32_h(p, 56)
   _current_normal_uv_xf0 = load32_h(p, 60)
   _current_normal_uv_xf1 = load32_h(p, 64)
   _current_mr_uv_xf0 = load32_h(p, 68)
   _current_mr_uv_xf1 = load32_h(p, 72)
   _current_occlusion_uv_xf0 = load32_h(p, 76)
   _current_occlusion_uv_xf1 = load32_h(p, 80)
   _current_emissive_uv_xf0 = load32_h(p, 84)
   _current_emissive_uv_xf1 = load32_h(p, 88)
   _current_bsdf4_u32 = load32_h(p, 96)
   _current_normal_tex_id = _norm_normal_tex_word(load32_h(p, 100))
   _current_bsdf5_u32 = load32_h(p, 104)
   _current_ext2_tex_word = load32_h(p, 108)
   _current_vc_mode = load32_h(p, 112)
   _cache_current_part_material(p)
   _current_emissive_tex_word = _pack_emissive_tex_word(_current_emissive_tex_id, _current_emissive_uv_set)
   _current_base_tex_word = _pack_base_tex_word(_current_base_tex_id, _current_vc_mode)
   _current_occlusion_tex_word = _pack_occlusion_tex_word(_current_occlusion_tex_id, _current_occlusion_uv_set)
   _current_normal_tex_word = _pack_normal_tex_word_current(_current_normal_tex_id, _current_normal_uv_xf1)
   0
}

@inline
fn _trace_current_part_material(int key) any {
   if _trace_mat {
      def _base_tex_path = _texture_meta(_current_base_tex_id, "path", "")
      ui_profile.print_text("[vk:matpart] key=" + to_str(key) +
         " base=0x" + text.to_hex(_current_base_color_u32) +
         " mat=0x" + text.to_hex(_current_metallic_roughness_u32) +
         " baseTex=" + to_str(_current_base_tex_id) +
         " basePath=" + to_str(_base_tex_path) +
         " nrmTex=" + to_str(_current_normal_tex_id) +
         " ext2=0x" + text.to_hex(_current_ext2_tex_word) +
         " vc=" + to_str(_current_vc_mode))
   }
   0
}

@inline
fn _set_material_from_part_slab_key_impl(?ptr p, int key, bool bind_base_texture) any {
   if !p { return 0 }
   if _current_part_material_cached(p, key) || _current_part_material_fields_match(p, key) { return 0 }
   if _vertex_offset != _last_flush_offset {
      _flush_reason = 2
      _flush()
   }
   _fr_mat_reloads += 1
   _load_current_part_material(p, key)
   if bind_base_texture && _current_base_tex_id >= 0 { bind_texture(_current_base_tex_id) }
   _sync_current_material_texture_slots_impl(!bind_base_texture)
   _trace_current_part_material(key)
   _pc_dirty = true
   0
}

fn _set_material_from_part_slab_key(?ptr p, int key) any {
   _set_material_from_part_slab_key_impl(p, key, true)
}

fn _set_material_from_part_slab_key_no_sync(?ptr p, int key) any {
   _set_material_from_part_slab_key_impl(p, key, false)
}

fn set_material_from_slab(?ptr p, int vc_mode = 0) any {
   "Sets material state from the standard 160-byte renderer material slab."
   _set_material_from_slab_offsets(p, 144, 148, 152, vc_mode)
}

fn set_cam_pos(f64 x, f64 y, f64 z) any {
   "Sets camera world-space position for PBR specular calculations."
   def nx, ny = x, y
   def nz = z
   if nx == _cam_pos_x && ny == _cam_pos_y && nz == _cam_pos_z { return 0 }
   _cam_pos_x, _cam_pos_y = nx, ny
   _cam_pos_z = nz
   _pc_dirty = true
   0
}

fn set_env_tex(int tex_id) any {
   "Sets the active environment/sky texture id for lit shading."
   def next_id = tex_id
   if next_id == _current_env_tex_id { return 0 }
   _current_env_tex_id = next_id
   if _trace_mat { ui_profile.print_text("[vk:env] diffuse=" + to_str(_current_env_tex_id) + " spec=" + to_str(_current_env_spec_tex_id)) }
   _pc_dirty = true
   0
}

fn set_env_spec_tex(int tex_id) any {
   "Sets the active specular IBL texture id for lit shading."
   def next_id = tex_id
   if next_id == _current_env_spec_tex_id { return 0 }
   _current_env_spec_tex_id = next_id
   if _trace_mat { ui_profile.print_text("[vk:env] diffuse=" + to_str(_current_env_tex_id) + " spec=" + to_str(_current_env_spec_tex_id)) }
   _pc_dirty = true
   0
}

fn _pack_light_ubo_slab() any {
   if !_scene_light_ubo_slab { return 0 }
   def light_max = 8
   def light_ubo_size = _scene_light_ubo_size_value()
   memset(_scene_light_ubo_slab, 0, light_ubo_size)
   def pos_base = 0
   def color_base = light_max * 16
   def dir_base = light_max * 32
   def l0 = 0
   def l1 = 16
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_pos_type,   0, 0.0), pos_base + l0 + 0)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_pos_type,   1, 0.0), pos_base + l0 + 4)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_pos_type,   2, 0.0), pos_base + l0 + 8)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_pos_type,   3, 0.0), pos_base + l0 + 12)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_pos_type,   0, 0.0), pos_base + l1 + 0)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_pos_type,   1, 0.0), pos_base + l1 + 4)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_pos_type,   2, 0.0), pos_base + l1 + 8)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_pos_type,   3, 0.0), pos_base + l1 + 12)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_color_range,0, 0.0), color_base + l0 + 0)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_color_range,1, 0.0), color_base + l0 + 4)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_color_range,2, 0.0), color_base + l0 + 8)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_color_range,3, 0.0), color_base + l0 + 12)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_color_range,0, 0.0), color_base + l1 + 0)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_color_range,1, 0.0), color_base + l1 + 4)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_color_range,2, 0.0), color_base + l1 + 8)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_color_range,3, 0.0), color_base + l1 + 12)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_dir_outer,  0, 0.0), dir_base + l0 + 0)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_dir_outer,  1, 0.0), dir_base + l0 + 4)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_dir_outer,  2,-1.0), dir_base + l0 + 8)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light0_dir_outer,  3, 0.0), dir_base + l0 + 12)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_dir_outer,  0, 0.0), dir_base + l1 + 0)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_dir_outer,  1, 0.0), dir_base + l1 + 4)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_dir_outer,  2,-1.0), dir_base + l1 + 8)
   store32_f32(_scene_light_ubo_slab, _list_num_safe(_scene_light1_dir_outer,  3, 0.0), dir_base + l1 + 12)
   0
}

fn _sync_scene_light_ubo() bool {
   def light_ubo_size = _scene_light_ubo_size_value()
   ;; Scenes without punctual lights still need the scene-parameter vec4.
   if !_scene_light_ubo_slab {
      _scene_light_ubo_slab = _renderer_alloc(light_ubo_size)
      if _scene_light_ubo_slab { memset(_scene_light_ubo_slab, 0, light_ubo_size) }
   }
   if _trace_light_bind {
      print(
         "[vk:ubo-guard] map=" + to_str(_ubo_map) +
         " slab=" + to_str(_scene_light_ubo_slab) +
         " stride=" + to_str(_ubo_stride) +
         " map_size=" + to_str(_ubo_map_size) +
         " need=" + to_str(light_ubo_size)
      )
   }
   if !_ubo_map || !_scene_light_ubo_slab || _ubo_stride <= 0 || _ubo_map_size < light_ubo_size { return false }
   def frame = int(_current_frame)
   if _trace_light_bind { ui_profile.print_text("[vk:ubo-frame] " + to_str(frame)) }
   if frame < 0 || frame >= _frames_in_flight() { return false }
   def bo = frame * int(_ubo_stride)
   if _trace_light_bind { ui_profile.print_text("[vk:ubo-bo] " + to_str(bo)) }
   if bo < 0 || bo + light_ubo_size > int(_ubo_map_size) { return false }
   store32_f32(_scene_light_ubo_slab, _scene_unit_scale, _scene_params_ubo_offset())
   if _lighting_initialized { __copy_mem(_scene_light_ubo_slab + 388, _lighting_block, 156) }
   else { memset(_scene_light_ubo_slab + 388, 0, 156) }
   store32_f32(_scene_light_ubo_slab,float(_gibs_frame_atlas+1),540)
   if _voxel_texture>=0 && _voxel_lighting { __copy_mem(_scene_light_ubo_slab+544,_voxel_lighting,80) }
   else { memset(_scene_light_ubo_slab+544,0,80) }
   if _shadow_cascade_block { __copy_mem(_scene_light_ubo_slab+624,_shadow_cascade_block,160) }
   else { memset(_scene_light_ubo_slab+624,0,160) }
   memset(_scene_light_ubo_slab+14800,0,96)
   if _lp_frame_ready && light_prepass.matches_lights(_scene_light_ubo_slab,frame) {
      light_prepass.stage_uniform(_scene_light_ubo_slab+14800)
   }
   ;; With the Forward+ header cleared the shader reads only the first
   ;; eight lights, scene parameters and the separate prepass tail.
   if load32(_scene_light_ubo_slab, 784) == 0 {
      __copy_mem(_ubo_map + bo, _scene_light_ubo_slab, 800)
      __copy_mem(_ubo_map + bo + 14800, _scene_light_ubo_slab + 14800, 96)
   } else { __copy_mem(_ubo_map + bo, _scene_light_ubo_slab, light_ubo_size) }
   if _trace_light_bind {
      print(
         "[vk:ubo] frame=" + to_str(frame) +
         " bo=" + to_str(bo) +
         " p0=(" +
         to_str(load32_f32(_scene_light_ubo_slab, 0)) + "," +
         to_str(load32_f32(_scene_light_ubo_slab, 4)) + "," +
         to_str(load32_f32(_scene_light_ubo_slab, 8)) + "," +
         to_str(load32_f32(_scene_light_ubo_slab, 12)) + ") c0=(" +
         to_str(load32_f32(_scene_light_ubo_slab, 16)) + "," +
         to_str(load32_f32(_scene_light_ubo_slab, 20)) + "," +
         to_str(load32_f32(_scene_light_ubo_slab, 24)) + "," +
         to_str(load32_f32(_scene_light_ubo_slab, 28)) + ")"
      )
   }
   true
}

fn _scene_light_scratch_slab() int {
   def light_max = _scene_light_max_value()
   if !_scene_light_tmp_slab { _scene_light_tmp_slab = _renderer_alloc(light_max * 56) }
   if _scene_light_tmp_slab { memset(_scene_light_tmp_slab, 0, light_max * 56) }
   _scene_light_tmp_slab
}

fn set_scene_lights(any lights) any {
   "Sets up to 128 punctual scene lights for subsequent 3D draws."
   mut new_count = 0
   mut new_l0p = [0.0,0.0,0.0,0.0]
   mut new_l0c = [0.0,0.0,0.0,0.0]
   mut new_l0d = [0.0,0.0,-1.0,0.0]
   mut new_l1p = [0.0,0.0,0.0,0.0]
   mut new_l1c = [0.0,0.0,0.0,0.0]
   mut new_l1d = [0.0,0.0,-1.0,0.0]
   mut tmp_slab = 0
   mut peak_light_value = 0.0
   if is_list(lights) && lights.len > 0 { tmp_slab = _scene_light_scratch_slab() }
   if is_list(lights) {
      mut i = 0
      def light_max = _scene_light_max_value()
      while i < lights.len && new_count < light_max {
         def l = lights[i]
         if is_dict(l) {
            def pos = l.get("position", [0.0,0.0,0.0])
            def dir = l.get("direction", [0.0,0.0,-1.0])
            def col = l.get("color", [1.0,1.0,1.0])
            def intensity = _num_from_any(l.get("intensity", 1.0), 1.0)
            def range = _num_from_any(l.get("range", 0.0), 0.0)
            def outer = _num_from_any(l.get("outer_cone_cos", 0.0), 0.0)
            def typ_s = to_str(l.get("type", "point"))
            def typ = typ_s == "directional" ? 0.0 : (typ_s == "spot" ? 2.0 : 1.0)
            def px = float(pos.get(0, 0.0))
            def py = float(pos.get(1, 0.0))
            def pz = float(pos.get(2, 0.0))
            def cr = float(col.get(0, 1.0))
            def cg = float(col.get(1, 1.0))
            def cb = float(col.get(2, 1.0))
            def dx = float(dir.get(0, 0.0))
            def dy = float(dir.get(1, 0.0))
            def dz = float(dir.get(2, -1.0))
            def light_peak = max(
               cr,
               max(cg, cb)
            ) * intensity
            if light_peak > peak_light_value { peak_light_value = light_peak }
            def pos_type = [px, py, pz, typ]
            def col_rng = [
               cr * intensity,
               cg * intensity,
               cb * intensity,
               range
            ]
            def dir_out = [dx, dy, dz, outer]
            if new_count == 0 {
               new_l0p, new_l0c = pos_type, col_rng
               new_l0d = dir_out
            } elif new_count == 1 {
               new_l1p, new_l1c = pos_type, col_rng
               new_l1d = dir_out
            }
            if tmp_slab {
               def dst = tmp_slab + new_count * 56
               store32_f32(dst, px, 0)
               store32_f32(dst, py, 4)
               store32_f32(dst, pz, 8)
               store32_f32(dst, cr, 12)
               store32_f32(dst, cg, 16)
               store32_f32(dst, cb, 20)
               store32_f32(dst, intensity, 24)
               store32_f32(dst, range, 28)
               store32(dst, int(typ), 32)
               store32_f32(dst, dx, 36)
               store32_f32(dst, dy, 40)
               store32_f32(dst, dz, 44)
               store32_f32(dst, outer, 48)
            }
            new_count += 1
         }
         i += 1
      }
   }
   _scene_light_count = new_count
   _scene_light0_pos_type = new_l0p
   _scene_light0_color_range = new_l0c
   _scene_light0_dir_outer = new_l0d
   _scene_light1_pos_type = new_l1p
   _scene_light1_color_range = new_l1c
   _scene_light1_dir_outer = new_l1d
   ;; The immediate renderer's common world rig is a key sun plus fill.  Pack
   ;; that proven two-light form directly instead of round-tripping it through
   ;; the transient slab serializer used by packed scene groups.
   if new_count <= 2 {
      _scene_light_slab_src = 0
      _scene_light_slab_src_count = -1
      _scene_light_frame_mask = 0
      _scene_light_slab_revision = 0
      _scene_lights_dirty = true
      _pc_dirty = true
      _pack_light_ubo_slab()
      if _sync_scene_light_ubo() {
         _scene_lights_dirty = false
         _scene_light_frame_mask = 1 << int(_current_frame)
      }
      return 0
   }
   if tmp_slab {
      def scene_exposure = _scene_light_exposure_from_peak(peak_light_value)
      if scene_exposure < 0.999999 {
         mut si = 0
         while si < new_count {
            def dst = tmp_slab + si * 56
            store32_f32(dst, load32_f32(dst, 12) * scene_exposure, 12)
            store32_f32(dst, load32_f32(dst, 16) * scene_exposure, 16)
            store32_f32(dst, load32_f32(dst, 20) * scene_exposure, 20)
            si += 1
         }
      }
      set_scene_lights_slab(tmp_slab, new_count)
      _scene_light_slab_src = 0
      _scene_light_slab_src_count = -1
      _scene_light_slab_revision = 0
      return 0
   }
   _scene_lights_dirty = true
   _pc_dirty = true
   _pack_light_ubo_slab()
   if _sync_scene_light_ubo() { _scene_lights_dirty = false }
   0
}

fn bake_reflection_atlas(ptr rgba,int width,int height,int res,int tiles) ptr {
   if !_queue_compute || _frame_open { return 0 }
   reflection_compute.bake(rgba,width,height,res,tiles)
}

fn set_voxel_irradiance(int texture,int res,int tiles,list world_to_cell,int reflection=-1) {
   if texture<0 && _voxel_texture<0 { return }
   if texture>=0 {
      if !_voxel_lighting { _voxel_lighting=_renderer_alloc(80) }
      if !_voxel_lighting { return }
      if texture!=_voxel_texture { _=bindless_sync_texture_slot(texture) }
      if reflection>=0 && (texture!=_voxel_texture || load32_f32(_voxel_lighting,76)!=float(reflection+1)) {
         _=bindless_sync_texture_slot(reflection)
      }
      store32_f32(_voxel_lighting,float(texture+1),64)
      store32_f32(_voxel_lighting,float(res),68)
      store32_f32(_voxel_lighting,float(tiles),72)
      store32_f32(_voxel_lighting,float(reflection+1),76)
      mut int i=0
      while i<16 {
         store32_f32(_voxel_lighting,float(world_to_cell.get(2+i,0.0)),i*4)
         i+=1
      }
   }
   _voxel_texture=texture
   _scene_light_frame_mask=0
   if _sync_scene_light_ubo() { _scene_light_frame_mask=1<<int(_current_frame) }
}

fn set_scene_unit_scale(f64 scale) any {
   "Sets the viewer fit/edit scale(world units per authored unit) for lit shading."
   def s = scale > 0.0 ? scale : 1.0
   if s == _scene_unit_scale { return 0 }
   _scene_unit_scale = s
   _scene_light_frame_mask = 0
   if _sync_scene_light_ubo() { _scene_light_frame_mask = 1 << int(_current_frame) }
   0
}

mut int _last_forward_flags=-1

fn _forward_flags() int {
   def int override=forward_plus.flags()
   if override>=0 { return override }
   (ui_profile.env_toggle_cached("NY_VK_FORWARD_PLUS",true) ? 1 : 0) |
   (ui_profile.env_truthy_cached("NY_VK_FORWARD_PLUS_GPU") ? 2 : 0) |
   (ui_profile.env_truthy_cached("NY_VK_FORWARD_PLUS_DEBUG") ? 4 : 0)
}

fn set_scene_lights_slab(?ptr slab_ptr, int count, int revision=0) any {
   "Optimized path to set scene lights from a packed slab.
   Format: [pos:12][color:12][intensity:4][range:4][type:4][dir:12][outer:4][pad:4] = 56 bytes per light."
   if _trace_light_bind { ui_profile.print_text("[vk:slab-fn] enter") }
   def frame = int(_current_frame)
   def frame_bit = 1 << frame
   if !slab_ptr {
      if _scene_light_slab_src == 0
      && _scene_light_slab_src_count == 0
      && band(_scene_light_frame_mask, frame_bit) != 0{
         return 0
      }
      if !(_scene_light_slab_src == 0 && _scene_light_slab_src_count == 0) { _scene_light_frame_mask = 0 }
      _scene_light_count = 0
      _scene_light_slab_src = 0
      _scene_light_slab_src_count = 0
      _scene_light_slab_revision = 0
      _scene_light0_pos_type = [0.0,0.0,0.0,0.0]
      _scene_light0_color_range = [0.0,0.0,0.0,0.0]
      _scene_light0_dir_outer = [0.0,0.0,-1.0,0.0]
      _scene_light1_pos_type = [0.0,0.0,0.0,0.0]
      _scene_light1_color_range = [0.0,0.0,0.0,0.0]
      _scene_light1_dir_outer = [0.0,0.0,-1.0,0.0]
      if _scene_light_ubo_slab { memset(_scene_light_ubo_slab, 0, _scene_light_ubo_size_value()) }
      _scene_lights_dirty = true
      _pc_dirty = true
      if _sync_scene_light_ubo() {
         _scene_lights_dirty = false
         _scene_light_frame_mask = _scene_light_frame_mask | frame_bit
      }
      return 0
   }
   mut n = count
   def light_max = _scene_light_max_value()
   if n < 0 { n = 0 }
   if n > light_max { n = light_max }
   def int forward_flags=_forward_flags()
   if slab_ptr == _scene_light_slab_src && n == _scene_light_slab_src_count && forward_flags==_last_forward_flags && revision == _scene_light_slab_revision {
      if band(_scene_light_frame_mask, frame_bit) != 0 { return 0 }
      _scene_lights_dirty = true
      _pc_dirty = true
      if _sync_scene_light_ubo() {
         _scene_lights_dirty = false
         _scene_light_frame_mask = _scene_light_frame_mask | frame_bit
      }
      return 0
   }
   _scene_light_frame_mask = 0
   _scene_light_count = n
   _scene_light_slab_src = slab_ptr
   _scene_light_slab_src_count = n
   _last_forward_flags=forward_flags
   _scene_light_slab_revision = revision
   mut peak_light_value = 0.0
   mut pi = 0
   while pi < n {
      def src = slab_ptr + pi * 56
      def intensity = load32_f32(src, 24)
      def light_peak = max(load32_f32(src, 12), max(load32_f32(src, 16), load32_f32(src, 20))) * intensity
      if light_peak > peak_light_value { peak_light_value = light_peak }
      pi += 1
   }
   def scene_exposure = _scene_light_exposure_from_peak(peak_light_value)
   if !_scene_light_ubo_slab { _scene_light_ubo_slab = _renderer_alloc(_scene_light_ubo_size_value()) }
   if !_scene_light_ubo_slab { return 0 }
   def s = _scene_light_ubo_slab
   memset(s, 0, _scene_light_ubo_size_value())
   def pos_base = 0
   def color_base = 8 * 16
   def dir_base = 8 * 32
   mut i = 0
   while i < max(8,n) {
      if i < n { forward_plus.pack(s,slab_ptr+i*56,i,scene_exposure) }
      elif i < 8 { store32_f32(s+dir_base+i*16,-1.0,8) }
      i += 1
   }
   def bool clustered=(forward_flags&1)!=0
   def bool gpu_bins=clustered && (forward_flags&2)!=0 && _queue_compute
   forward_plus.build(s,n,clustered,!gpu_bins)
   mut bool gpu_built=false
   if gpu_bins && n>8 {
      gpu_built=forward_compute.bin(s)
      if !gpu_built { forward_plus.bin_cpu(s) }
   }
   if n>8 && (forward_flags&4)!=0 { store32(s,load32(s,796)|2,796) }
   if n>8 && ui_profile.env_truthy_cached("NY_VK_FORWARD_PLUS_TRACE") {
      print("[vk:forward+] lights",n,"mode",load32(s,788),"gpu",gpu_built,
         "dispatches",forward_compute.dispatches())
   }
   if _trace_light_detail {
      ui_profile.print_text("[vk:lights] count=" + to_str(n))
      mut ti = 0
      while ti < n && ti < 4 {
         def pos_dst = s + pos_base + ti * 16
         def color_dst = s + color_base + ti * 16
         def dir_dst = s + dir_base + ti * 16
         print(
            "  l[" + to_str(ti) + "] pos=(" +
            to_str(load32_f32(pos_dst, 0)) + "," +
            to_str(load32_f32(pos_dst, 4)) + "," +
            to_str(load32_f32(pos_dst, 8)) + ") type=" +
            to_str(load32_f32(pos_dst, 12)) + " color=(" +
            to_str(load32_f32(color_dst, 0)) + "," +
            to_str(load32_f32(color_dst, 4)) + "," +
            to_str(load32_f32(color_dst, 8)) + ") range=" +
            to_str(load32_f32(color_dst, 12)) + " dir=(" +
            to_str(load32_f32(dir_dst, 0)) + "," +
            to_str(load32_f32(dir_dst, 4)) + "," +
            to_str(load32_f32(dir_dst, 8)) + ") outer=" +
            to_str(load32_f32(dir_dst, 12))
         )
         ti += 1
      }
   }
   _scene_lights_dirty = true
   _pc_dirty = true
   if _sync_scene_light_ubo() {
      _scene_lights_dirty = false
      _scene_light_frame_mask = _scene_light_frame_mask | frame_bit
   }
   0
}

@jit
fn set_mask(int m) any {
   "Marks mask mode for subsequent draws without forcing an immediate flush."
   def val = m
   if val != _last_is_mask {
      if _vertex_offset != _last_flush_offset { _flush() }
      _last_is_mask = val
      _pc_dirty = true
   }
   0
}

fn run_ready() bool {
   "Whether draws may skip the per-draw bookkeeping: the colour pass, with the built-in push constants."
   _geometry_pass==0 && !_use_custom_pc && !_vk_capture_trace()
}

fn run_done() {
   "Forget the material and matrix a run of chunks left in the push constants."
   _material_state_serial+=1 _current_material_key=0
   _model_dirty=true _pc_dirty=true _pc_model_only_ok=false
}

fn gibs_draw_owner(int key,int subkey) {
   if _geometry_pass!=4 { return }
   if _gibs_skin_key {
      _gibs_owner=gibs.owner_id(_gibs_skin_key,_gibs_skin_index,_current_model,_gibs_skin_joint,true)
   } else { _gibs_owner=gibs.owner_id(key,subkey,_current_model) }
   _pc_model_only_ok=false
   _pc_dirty=true
}

fn gibs_capture_active() bool {
   "True only while the current Vulkan command buffer records the live GIBS
   geometry capture ; CPU skin preparation can otherwise use its normal path."
   _geometry_pass==4 && vk_state.frame_open()
}

fn gibs_skin_begin(any skin,int bone,?ptr joint) {
   "The GIBS owner's rigid transform includes exactly one deforming joint.
   Ambiguous multi-bone skins send a null joint and retain safe fallback."
   if !gibs_capture_active() { return }
   _gibs_skin_key=int(skin)
   _gibs_skin_index=bone
   _gibs_skin_joint=bone>=0 ? joint : 0
}

fn gibs_skin_end() {
   _gibs_skin_joint=0
   _gibs_skin_key=0
   _gibs_skin_index=-1
}

@jit
fn _sync_pc(bool task_only=false) any {
   def _prof_on = _vk_profile_on
   def _t0 = _prof_on ? ticks() : 0
   ;; An expression joining two optional pointers would yield a tagged word.
   mut ptr pc_ptr = _pc_buffer
   if _use_custom_pc { pc_ptr = _pc_buffer_custom }
   if _pc_model_only_ok {
      _pc_model_only_ok = false
      def fast_cb = _current_frame_cb
      if !task_only && !_use_custom_pc && _pc_full_valid && !_mvp_dirty && _model_dirty && fast_cb && _pipeline_layout {
         memcpy(pc_ptr + 64, _current_model, 64)
         _model_dirty = false
         _pc_dirty = false
         cmd_push_constants(fast_cb, _pipeline_layout, 0x00000001 | 0x00000010, 64, 64, pc_ptr + 64)
         if _prof_on { _frame_sync_pc_cpu_us += float(ticks() - _t0) / 1000.0 }
         return 0
      }
   }
   mut bool mats_dirty = true
   if !_use_custom_pc {
      ;; Every setter marks _pc_dirty; skip the field-by-field drift checks for
      ;; the common already-staged draw when no push-constant input is dirty.
      if !_pc_dirty && !_mvp_dirty && !_model_dirty { return 0 }
      if _current_is_unlit != _last_is_unlit { _last_is_unlit = _current_is_unlit _pc_dirty = true }
      if _current_vc_mode != _last_vc_mode { _last_vc_mode = _current_vc_mode _pc_dirty = true }
      if _current_metallic != _last_metallic { _pc_dirty = true }
      if _current_roughness != _last_roughness { _pc_dirty = true }
      mats_dirty = _mvp_dirty || _model_dirty
      if mats_dirty { _pc_dirty = true }
      if !_pc_dirty { return 0 }
      if _mvp_dirty {
         memcpy(pc_ptr, _current_mvp, 64)
         _mvp_dirty = false
      }
      if _model_dirty {
         memcpy(pc_ptr + 64, _current_model, 64)
         _model_dirty = false
      }
      store32(pc_ptr, _last_is_mask | (_geometry_pass << 8) | (_geometry_pass==4 ? (_gibs_owner << 16) : 0) | _peel_draw_word | _portal_clip, 128)
      store32(pc_ptr, _last_is_unlit, 132)
      store32(pc_ptr, _current_base_color_u32, 136)
      store32(pc_ptr, _current_metallic_roughness_u32, 140)
      def flat_cached = _flat_pc_cache_active && !task_only
      store32(pc_ptr, flat_cached ? _flat_pc_env_scene : _packed_env_scene_word(), 144)
      store32(pc_ptr, flat_cached ? _flat_pc_env_spec : _packed_env_spec_word(), 148)
      store32(pc_ptr, _current_bsdf4_u32, 152)
      store32(pc_ptr, _current_bsdf5_u32, 156)
      store32_f32(pc_ptr, _cam_pos_x, 160)
      store32_f32(pc_ptr, _cam_pos_y, 164)
      store32_f32(pc_ptr, _cam_pos_z, 168)
      store32(pc_ptr, _current_emissive_u32, 172)
      store32(pc_ptr, _current_emissive_tex_word, 176)
      store32(pc_ptr, _current_base_tex_word, 180)
      store32(pc_ptr, _current_alpha_u32, 184)
      store32(pc_ptr, _current_occlusion_tex_word, 188)
      if flat_cached && _current_material_key != 0 && _current_mat_slab_cache {
         ;; A nonzero material key owns an exact slab copy. The four BSDF
         ;; words and ten UV transform words have the same contiguous layout.
         memcpy(pc_ptr + 192, _current_mat_slab_cache + 36, 56)
      } else {
         store32(pc_ptr, _current_bsdf0_u32, 192)
         store32(pc_ptr, _current_bsdf1_u32, 196)
         store32(pc_ptr, _current_bsdf2_u32, 200)
         store32(pc_ptr, _current_bsdf3_u32, 204)
         store32(pc_ptr, _current_base_uv_xf0, 208)
         store32(pc_ptr, _current_base_uv_xf1, 212)
         store32(pc_ptr, _current_normal_uv_xf0, 216)
         store32(pc_ptr, _current_normal_uv_xf1, 220)
         store32(pc_ptr, _current_mr_uv_xf0, 224)
         store32(pc_ptr, _current_mr_uv_xf1, 228)
         store32(pc_ptr, _current_occlusion_uv_xf0, 232)
         store32(pc_ptr, _current_occlusion_uv_xf1, 236)
         store32(pc_ptr, _current_emissive_uv_xf0, 240)
         store32(pc_ptr, _current_emissive_uv_xf1, 244)
         if _block_on {
            store32(pc_ptr,_block_noise,192) store32_f32(pc_ptr,_block_near,196)
            store32_f32(pc_ptr,_block_far,200) store32(pc_ptr,_block_info,204)
         }
         if _portal_clip!=0 { store32_f32(pc_ptr,_portal_clip_a,240) store32_f32(pc_ptr,_portal_clip_d,244) }
      }
      store32(pc_ptr, _current_normal_tex_word, 248)
      store32(pc_ptr, _current_ext2_tex_word, 252)
      _last_metallic = _current_metallic
      _last_roughness = _current_roughness
   }
   def cb = _current_frame_cb
   if !task_only && cb && _pipeline_layout && _pc_dirty {
      if _vk_capture_trace() && _vk_pc_trace_logs < 24 {
         _vk_pc_trace_logs += 1
         ui_profile.print_text("[vk:pc] frame=" + to_str(_total_frames) +
            " mvp=(" + to_str(load32_f32(pc_ptr, 0)) + "," + to_str(load32_f32(pc_ptr, 20)) + "," + to_str(load32_f32(pc_ptr, 40)) + "," + to_str(load32_f32(pc_ptr, 60)) + ")" +
            " mvp_t=(" + to_str(load32_f32(pc_ptr, 48)) + "," + to_str(load32_f32(pc_ptr, 52)) + "," + to_str(load32_f32(pc_ptr, 56)) + ")" +
            " model_diag=(" + to_str(load32_f32(pc_ptr, 64)) + "," + to_str(load32_f32(pc_ptr, 84)) + "," + to_str(load32_f32(pc_ptr, 104)) + "," + to_str(load32_f32(pc_ptr, 124)) + ")" +
            " model_t=(" + to_str(load32_f32(pc_ptr, 112)) + "," + to_str(load32_f32(pc_ptr, 116)) + "," + to_str(load32_f32(pc_ptr, 120)) + ")" +
            " mask=" + to_str(load32(pc_ptr, 128)) +
            " unlit=" + to_str(load32(pc_ptr, 132)) +
            " base=0x" + text.to_hex(load32(pc_ptr, 136)) +
            " mat=0x" + text.to_hex(load32(pc_ptr, 140)) +
            " env=0x" + text.to_hex(load32(pc_ptr, 144)) +
            " spec=" + to_str(load32(pc_ptr, 148)) +
            " btex=0x" + text.to_hex(load32(pc_ptr, 180)) +
            " alpha=0x" + text.to_hex(load32(pc_ptr, 184)) +
            " baseUvXf=0x" + text.to_hex(load32(pc_ptr, 208)) + "/0x" + text.to_hex(load32(pc_ptr, 212)) +
            " ntex=0x" + text.to_hex(load32(pc_ptr, 248)))
      }
      def int pc_bytes = shader_pc_bytes()
      if !_use_custom_pc && _pc_full_valid && !mats_dirty && pc_bytes > 128 {
         cmd_push_constants(cb, _pipeline_layout, 0x00000001 | 0x00000010, 128, pc_bytes - 128, pc_ptr + 128)
      } else {
         cmd_push_constants(cb, _pipeline_layout, 0x00000001 | 0x00000010, 0, pc_bytes, pc_ptr)
         _pc_full_valid = true
      }
      _pc_dirty = false
   }
   if _prof_on { _frame_sync_pc_cpu_us += float(ticks() - _t0) / 1000.0 }
   0
}

fn invalidate_mesh_task_state(bool keep_pipeline=false) {
   ;; Task/mesh and indexed draws have incompatible pipeline layouts.
   ;; The next ordinary draw must bind descriptors and push the full PC.
   if !keep_pipeline { _last_bound_pipe=0 }
   _last_bound_ds=0
   _last_bound_ubo_ds=0
   _pc_model_only_ok=false
   _pc_full_valid=false
   _pc_dirty=true
}

fn draw_mesh_tasks(ptr data,int gen,bool nocull,int icnt,?handle pipe_override,int variant=0,f64 budget=0.0,bool debug=false,ptr pose=0,int joint_count=0) bool {
   ;; Keep alternate passes, custom shaders, wireframe, mirrored and alpha
   ;; pipelines on the established indexed path.
   def bool certified_prepass=_geometry_pass==2 && variant==0 && mesh_hiz.previous_draw_revision()>0
   def bool previous=certified_prepass && ui_profile.env_truthy_cached("NYTRIX_VK_HIZ_PREVIOUS")
   ;; Large certified opaque depth passes can use GPU frustum rejection even
   ;; when history is unavailable. This is the lossless task shader, never
   ;; an uncertified/stale HZB query.
   def bool large_prepass=certified_prepass && mesh_tasks.prepass_worthwhile(data,gen)
   ;; Skinned GPU mesh tasks use the same fragment shader and render pass in
   ;; the depth prepass and the sun's maps. A body that cast its shadow from
   ;; the CPU was bent vertex by vertex every frame: two thirds of the Lab's.
   def bool skin_prepass=(_geometry_pass==1 || _geometry_pass==2) && variant==2 && pose!=0 && joint_count>0
   if !data || !mesh_tasks.available() || !vk_state.frame_open() || !_current_frame_cb ||
   (_geometry_pass!=0 && !previous && !large_prepass && !skin_prepass) || _peel_draw_word!=0 || _is_wireframe || bool(_use_custom_pc) || !pipe_override { return false }
   if pipe_override!=(nocull ? _mesh_opaque_nocull_pipeline : _mesh_opaque_pipeline) { return false }
   if _vertex_offset!=_last_flush_offset {
      _flush_reason=3
      _flush()
   }
   ;; Pack the shared PC once; the mesh pipeline pushes it with its own
   ;; layout. An indexed fallback or subsequent draw repushes after invalidation.
   _sync_pc(true)
   def ok=variant==0 ? mesh_tasks.record(data,gen,_current_frame_cb,nocull,icnt,previous,large_prepass) :
   mesh_tasks.record_variant(data,gen,_current_frame_cb,nocull,icnt,variant,budget,debug,pose,joint_count)
   invalidate_mesh_task_state(ok)
   if !ok { return false }
   ;; These are input triangles; the task stage's surviving primitive
   ;; count is not available without an enabled pipeline-statistics query.
   vk_state.record_triangles(icnt)
   vk_state.record_static_vertices(icnt)
   vk_state.record_draw_call(false,false)
   _descriptor_bind_count+=1
   true
}

fn _small_raster_release() {
   for ctx in _small_raster_slots { small_raster.release(ctx) }
   _small_raster_slots=[]
   _small_raster_transfer=false
   _small_raster_last_frame=-1
   _small_raster_used=0
   _small_raster_runs=0
}

fn _small_raster_capable() bool {
   if !ui_profile.env_truthy_cached("NY_UI_SMALL_TRIANGLES") ||
   _vk_reverse_z_cached ||
   _cfg_msaa!=1 || _depth_format!=126 || !_temporal_depth_transfer ||
   (_has_valid_surface() && !_offscreen_draw_enabled()) { return false }
   def int fmt=_render_color_format()
   if (fmt!=37 && fmt!=44) || !_format_optimal_supports(126,0x8000) ||
   !_format_optimal_supports(fmt,0x4000) || !_format_optimal_supports(fmt,0x8000) { return false }
   def ptr props=zalloc(1024)
   if !props { return false }
   defer { free(props) }
   get_physical_device_properties(_physical_device,props)
   ;; VkPhysicalDeviceLimits::subPixelPrecisionBits, 64-bit Vulkan ABI.
   if load32(props,544)!=8 { return false }
   store32(props,0,0)
   get_physical_device_queue_family_properties(_physical_device,props,0)
   def int n=load32(props,0)
   if n<1 || n>4096 || _graphics_family_index<0 || _graphics_family_index>=n { return false }
   def ptr families=zalloc(n*24)
   if !families { return false }
   get_physical_device_queue_family_properties(_physical_device,props,families)
   def bool compute=(load32(families,_graphics_family_index*24)&2)!=0
   free(families)
   compute
}

fn _small_raster_create_slots() {
   if ui_profile.env_truthy_cached("NY_UI_SMALL_TRIANGLES_TRACE") {
      print("SMALL-RASTER capability",_small_raster_transfer,"depth",_depth_format,"transfer",_temporal_depth_transfer,"color",_render_color_format(),"samples",_cfg_msaa)
   }
   if !_small_raster_transfer { return }
   for i in range(_frames_in_flight()) {
      def ptr ctx=small_raster.create(_swapchain_extent_w,_swapchain_extent_h,8192,true)
      if !ctx { _small_raster_release() return }
      _small_raster_slots=_small_raster_slots.append(ctx)
   }
}

fn small_triangle_dispatches() int { _small_raster_dispatches }

fn draw_small_triangles(ptr vertices,int vcnt,ptr indices,int icnt,bool wide,?handle pipe_override) bool {
   "Optional opaque mesh raster path. Unsupported draws retain their original hardware order."
   if ui_profile.env_truthy_cached("NY_UI_SMALL_TRIANGLES_TRACE") {
      print("SMALL-RASTER route",_small_raster_transfer,_small_raster_slots.len,_current_frame,_total_frames,_small_raster_last_frame,"pipe",pipe_override==_mesh_opaque_nocull_pipeline,"unlit",_current_is_unlit,"base",text.to_hex(_current_base_color_u32),"texture",text.to_hex(_current_base_tex_word),"alpha",_current_alpha_u32,"scissor",_active_scissor_x,_active_scissor_y,_active_scissor_w,_active_scissor_h,"extent",_swapchain_extent_w,_swapchain_extent_h,"load",bool(_render_pass_load))
   }
   if !_small_raster_transfer ||
   _current_frame<0 || _current_frame>=_small_raster_slots.len ||
   !vertices || !vk_state.frame_open() || !_current_frame_cb ||
   _geometry_pass!=0 || _peel_draw_word!=0 || _is_wireframe || bool(_use_custom_pc) ||
   !_mesh_opaque_nocull_pipeline || pipe_override!=_mesh_opaque_nocull_pipeline ||
   _current_base_color_u32!=0xffffffff || _current_alpha_u32!=0 || (_current_base_uv_xf1&0x80000000)!=0 ||
   (_current_base_tex_word!=0x80000000 && _current_base_tex_word!=0xc0000000) ||
   _active_scissor_x!=0 || _active_scissor_y!=0 ||
   _active_scissor_w!=_swapchain_extent_w || _active_scissor_h!=_swapchain_extent_h ||
   !_handle_ok(_render_pass_load) || !_vk_handle_slab_ready(_framebuffers_slab,_framebuffers_count,_image_index) { return false }
   def color=_frame_draw_image()
   if !_handle_ok(color) || !_handle_ok(_depth_image) ||
   !_handle_ok(load64_h(_framebuffers_slab,_image_index*8)) { return false }
   if _small_raster_last_frame!=_total_frames {
      _small_raster_last_frame=_total_frames
      _small_raster_used=0
      _small_raster_runs=0
   }
   def ptr ctx=_small_raster_slots[_current_frame]
   def bool lit=!_current_is_unlit
   if lit && ui_profile.env_truthy_cached("NY_UI_SMALL_TRIANGLES_TRACE") {
      print("SMALL-RASTER lit",small_raster.lit_available(ctx),bool(_bindless_ds),bool(_current_frame_ubo_ds),"mr",text.to_hex(_current_metallic_roughness_u32),"normal",text.to_hex(_current_normal_tex_word),"emissive",text.to_hex(_current_emissive_tex_word),"occlusion",text.to_hex(_current_occlusion_tex_word),"ext",text.to_hex(_current_ext2_tex_word),"bsdf",text.to_hex(_current_bsdf0_u32),text.to_hex(_current_bsdf4_u32),text.to_hex(_current_bsdf5_u32))
   }
   ;; Explicit material maps need perspective UV derivatives and alpha /
   ;; culling must be decided before depth ownership. Leave those on hardware.
   if lit && (!small_raster.lit_available(ctx) || !_bindless_ds || !_current_frame_ubo_ds ||
      (_current_metallic_roughness_u32&0x7fff0000)!=0 ||
      (_current_normal_tex_word&0xffff)<1024 ||
      ((_current_normal_tex_word&0x80000)!=0 && (_current_normal_tex_word&0x40000)==0) ||
      (_current_emissive_tex_word&0x80000000)==0 || (_current_occlusion_tex_word&0x80000000)==0 ||
      (_current_ext2_tex_word&0x80000000)==0 || (_current_bsdf0_u32&0xff0000)!=0 ||
      _current_bsdf4_u32!=0 || _current_bsdf5_u32!=0) { return false }
   def int n=indices ? icnt : vcnt
   def int total=int(n/3)
   def int count=small_raster.pack_mesh(ctx,vertices,vcnt,indices,icnt,wide,_current_model,_current_mvp,
      _render_color_format(),_current_base_tex_word==0xc0000000,_small_raster_used,lit)
   if count<1 { return false }
   def ptr flags=small_raster.mesh_flags(ctx)
   mut int runs=0
   mut int i=0
   while i<total {
      if load8(flags,i)!=0 && (i==0 || load8(flags,i-1)==0) { runs+=1 }
      i+=1
   }
   ;; Bound attachment copies and reserve every fallback vertex before any
   ;; commands are recorded. Exceeding either budget retains the full draw.
   if runs+_small_raster_runs>8 || _vertex_limit_hit || _vertex_offset+(total-count)*192>_vertex_capacity { return false }
   if ui_profile.env_truthy_cached("NY_UI_SMALL_TRIANGLES_TRACE") { print("SMALL-RASTER packed",count,"hardware",total-count,"runs",runs) }
   i=0
   while i<total {
      def bool small=load8(flags,i)!=0
      mut int end=i+1
      while end<total && (load8(flags,end)!=0)==small { end+=1 }
      def int size=end-i
      if small {
         _flush()
         mut ptr material=0
         if lit { _sync_pc() material=_pc_buffer }
         cmd_end_render_pass(_current_frame_cb)
         assert(small_raster.record_attachments(ctx,_current_frame_cb,color,_depth_image,_frame_draw_image_pass_layout(),size,_small_raster_used+i,
               material,_bindless_ds,_current_frame_ubo_ds),"hybrid compute record")
         _begin_load_render_pass()
         invalidate_mesh_task_state()
         _small_raster_dispatches+=1
         vk_state.record_triangles(size*3)
         vk_state.record_static_vertices(size*3)
         vk_state.record_draw_call(false,false)
      } else {
         mut ptr raw=vertices+i*192
         if indices {
            raw=small_raster.mesh_scratch(ctx)
            mut int k=0
            while k<size*3 {
               def int ix=wide ? int(load32(indices,(i*3+k)*4)) : int(load16(indices,(i*3+k)*2))
               memcpy(raw+k*64,vertices+ix*64,64)
               k+=1
            }
         }
         ;; Raw upload copies the scratch immediately into the frame's
         ;; dynamic VBO, retaining source triangle and LEQUAL tie order.
         assert(draw_vertices_raw(raw,size*3,-1,pipe_override),"hybrid hardware fallback")
      }
      i=end
   }
   _small_raster_used+=total
   _small_raster_runs+=runs
   true
}

@jit
fn _flush() any {
   if !vk_state.frame_open() { return 0 }
   if _vertex_offset == _last_flush_offset { return 0 }
   def _prof_on = _vk_profile_on
   def _t0 = _prof_on ? ticks() : 0
   _flush_total += 1
   if _flush_reason == 1 { _flush_reason_tex += 1 }
   elif _flush_reason == 2 { _flush_reason_pipe += 1 }
   elif _flush_reason == 3 { _flush_reason_static += 1 }
   elif _flush_reason == 4 { _flush_reason_special += 1 }
   elif _flush_reason == 5 { _flush_reason_vertex_full += 1 }
   def count = (_vertex_offset - _last_flush_offset) / _VKR_VERT_STRIDE
   if count <= 0 {
      _last_flush_offset = _vertex_offset
      _flush_reason = 0
      return 0
   }
   def first_vert = _last_flush_offset / _VKR_VERT_STRIDE
   def cb = _current_frame_cb
   mut ?handle target = _target_pipeline
   if target == _pipeline {
      if _current_is_unlit != 0 {
         def up = _unlit_nocull_pipeline != 0 ? _unlit_nocull_pipeline : _get_unlit_nocull_pipeline()
         if up != 0 { target = up }
      }
      else { target = _pipeline }
   }
   if _is_wireframe && _wire_pipeline != 0 { if target == _pipeline || target == _unlit_pipeline { target = _wire_pipeline } }
   if _flush_diag_on { _flush_diag("before bind pipeline") }
   if !_vkr_bind_pipeline_if_needed(cb, target) {
      _last_flush_offset = _vertex_offset
      _flush_reason = 0
      return 0
   }
   if _flush_diag_on { _flush_diag("after bind pipeline") }
   def ubo_ds = _current_frame_ubo_ds
   if _bindless_ds && (_bindless_ds != _last_bound_ds || ubo_ds != _last_bound_ubo_ds) {
      if _flush_diag_on { _flush_diag("before descriptors") }
      store64_h(_ptr_ds, _bindless_ds, 0)
      store64_h(_ptr_ds, ubo_ds, 8)
      cmd_bind_descriptor_sets(cb, 0, _pipeline_layout, 0, 2, _ptr_ds, 0, 0)
      _last_bound_ds = _bindless_ds
      _last_bound_ubo_ds = ubo_ds
      _descriptor_bind_count += 1
      if _flush_diag_on { _flush_diag("after descriptors") }
   }
   if _flush_diag_on { _flush_diag("before pc") }
   if _pc_dirty || _mvp_dirty || _model_dirty || _use_custom_pc || _pc_model_only_ok { _sync_pc() }
   if _flush_diag_on { _flush_diag("after pc") }
   if _flush_diag_on { _flush_diag("before vbo") }
   _vkr_bind_dynamic_vertex_buffer(cb)
   if _flush_diag_on { _flush_diag("after vbo") }
   if (_vk_deep_debug == 1) && (_total_frames % 300) == 0 {
      print(
         "[vk:flush] first=" + to_str(first_vert)
         + " cnt=" + to_str(count)
         + " pipe=0x" + text.to_hex(target)
         + " tex=" + to_str(_current_texture_id)
         + " unlit=" + to_str(_current_is_unlit)
      )
   }
   if _vk_capture_trace() {
      ui_profile.print_text("[vk:flush] first=" + to_str(first_vert) +
         " count=" + to_str(count) +
         " pipe=0x" + text.to_hex(target) +
         " tex=" + to_str(_current_texture_id) +
         " btex=0x" + text.to_hex(_current_base_tex_word) +
         " alpha=0x" + text.to_hex(_current_alpha_u32) +
         " vc=" + to_str(_current_vc_mode))
   }
   if _vk_markers_enabled { vk_debug_marker_begin(cb, "Flush Batch", 0x00FF00FF) }
   if _flush_diag_on { _flush_diag("before draw") }
   cmd_draw(cb, count, 1, first_vert, 0)
   vk_state.record_triangles(count)
   if _flush_diag_on { _flush_diag("after draw") }
   if _vk_markers_enabled { vk_debug_marker_end(cb) }
   vk_state.record_draw_call(true, false)
   _last_flush_offset = _vertex_offset
   _flush_reason = 0
   _batch_texture_id = _current_texture_id
   _batch_tex_index = _current_tex_index
   if _prof_on { _frame_flush_cpu_us += float(ticks() - _t0) / 1000.0 }
   0
}

@jit
fn _check_flush(int bytes) bool {
   if _vertex_limit_hit {
      ;; Surface the truncation once per frame so a single oversized text run
      ;; (e.g. paste of 174K+ chars, which exceeds the 64MB vertex buffer)
      ;; does not blank out the rest of the frame's text with no diagnostic.
      if !_logged_vertex_limit_hit {
         _logged_vertex_limit_hit = true
         if vk_state._debug_gfx_enabled {
            ui_profile.print_text("[gfx:vulkan] vertex buffer full — text runs truncated for the rest of this frame(bytes=" + to_str(bytes) + ")")
         }
      }
      return false
   }
   if _vertex_offset + bytes > _vertex_capacity {
      _flush_reason = 5
      _flush()
      if _vertex_offset + bytes > _vertex_capacity {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] vertex buffer full current_frame=true") }
         _vertex_limit_hit = true
         return false
      }
   }
   true
}

fn end_frame() bool {
   "Finalizes rendering and presents the frame to the swapchain image."
   _end_frame_internal(true)
}

fn _vk_end_frame_record_capture(any cb, bool has_surface) bool {
   if _capture_request {
      def w, h = _swapchain_extent_w, _swapchain_extent_h
      def size = w * h * 4
      if w > 0 && h > 0 && _staging_buffer && _staging_map && _staging_capacity >= size {
         def ptr readback_slab = _ensure_readback_slab()
         if readback_slab {
            def ptr barrier = ptr_add(readback_slab, 72)
            def ptr region = ptr_add(readback_slab, 144)
            def src_image = _swapchain_images.get(_image_index)
            if barrier && region && _handle_ok(src_image) {
               def old_layout = has_surface ? VK_IMAGE_LAYOUT_PRESENT_SRC_KHR : VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
               _record_image_readback_to_buffer(cb,
                  src_image,
                  old_layout,
                  _staging_buffer,
                  w,
                  h,
                  barrier,
                  region,
                  VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT)
            }
         }
      }
   }
   true
}

fn _vk_end_frame_download_capture(bool has_surface) bool {
   if _capture_request {
      _capture_request = false
      _capture_ready = false
      ;; Software Vulkan may JIT the material shader on the first submit.
      ;; Allow that one cold capture to finish before reading its staging buffer.
      def capture_timeout = _device_type==4 ? 60000000000 : 5000000000
      def capture_wait_res = wait_for_fences(_device, 1, _ptr_fence, 1, capture_timeout)
      if capture_wait_res == 0 {
         def w, h = _swapchain_extent_w, _swapchain_extent_h
         def size = w * h * 4
         if _staging_map && w > 0 && h > 0 && _staging_capacity >= size {
            if _capture_pixels { free(_capture_pixels) _capture_pixels = 0 }
            def pixels = _renderer_alloc(size)
            if pixels {
               __copy_mem(pixels, _staging_map, size)
               _vkr_bgra_to_rgba_if_needed(pixels, size, _swapchain_format)
               if _debug_gfx_enabled || _vk_capture_trace() || common.env_truthy("NY_GLTF_INDEX_TRACE") {
                  def p0 = size >= 4 ? (load8(pixels, 0) | (load8(pixels, 1) << 8) | (load8(pixels, 2) << 16) | (load8(pixels, 3) << 24)) : 0
                  def pc = size >= 4 ? (((h / 2) * w + (w / 2)) * 4) : 0
                  def c0 = (pc >= 0 && pc + 3 < size) ? (load8(pixels, pc) | (load8(pixels, pc + 1) << 8) | (load8(pixels, pc + 2) << 16) | (load8(pixels, pc + 3) << 24)) : 0
                  ui_profile.print_text("[vk:capture] frame=" + to_str(_total_frames) +
                     " draws=" + to_str(vk_state._frame_draw_calls) +
                     " dyn=" + to_str(vk_state._frame_dynamic_draw_calls) +
                     " static=" + to_str(vk_state._frame_static_draw_calls) +
                     " indexed=" + to_str(vk_state._frame_indexed_draw_calls) +
                     " img=" + to_str(_image_index) +
                     " surface=" + to_str(has_surface) +
                     " p0=0x" + text.to_hex(p0) +
                     " pc=0x" + text.to_hex(c0))
                  if _local_vertex_map && _vertex_offset >= _VKR_VERT_STRIDE {
                     ui_profile.print_text("[vk:capture:geom] v0=(" +
                        to_str(load32_f32(_local_vertex_map, _VKR_OFF_X)) + "," +
                        to_str(load32_f32(_local_vertex_map, _VKR_OFF_Y)) + "," +
                        to_str(load32_f32(_local_vertex_map, _VKR_OFF_Z)) + ")" +
                        " c=0x" + text.to_hex(load32(_local_vertex_map, _VKR_OFF_C)) +
                        " voff=" + to_str(_vertex_offset))
                  }
                  ui_profile.print_text("[vk:capture:mvp] m00=" + to_str(load32_f32(_pc_buffer, 0)) +
                     " m11=" + to_str(load32_f32(_pc_buffer, 20)) +
                     " m22=" + to_str(load32_f32(_pc_buffer, 40)) +
                     " m33=" + to_str(load32_f32(_pc_buffer, 60)) +
                     " isUnlit=" + to_str(load32(_pc_buffer, 132)) +
                     " vertexColor=" + to_str(_current_vc_mode) +
                     " baseTex=0x" + text.to_hex(_current_base_tex_word))
               }
               _capture_pixels = pixels
               _capture_w = w
               _capture_h = h
               _capture_ready = true
            }
         }
      }
      elif _debug_gfx_enabled || _vk_capture_trace() {
         ui_profile.print_text("[gfx:vulkan] capture fence wait failed code=" + to_str(capture_wait_res))
      }
   }
   true
}

fn _vk_end_frame_present_image(bool backend_is_win32, bool _deep_on) bool {
   def sc = _swapchain
   def img_idx = _image_index
   mut scs = _ptr_ri
   store64_h(scs, sc, 0)
   mut idxs = scs + 8
   store32(idxs, img_idx, 0)
   mut pi = _ptr_ri + 32
   store32(pi, VK_STRUCTURE_TYPE_PRESENT_INFO_KHR, 0)
   store64_h(pi, 0, 8)
   store32(pi, 1, 16)
   store64_h(pi, _ptr_sig_sems, 24)
   store32(pi, 1, 32)
   store64_h(pi, scs, 40)
   store64_h(pi, idxs, 48)
   store64_h(pi, 0, 56)
   if _vk_debug_basic == 1 {
      ui_profile.print_text("[gfx:vulkan] pre-present stats draws=" + to_str(vk_state._frame_draw_calls) +
         " dyn=" + to_str(vk_state._frame_dynamic_draw_calls) +
         " static=" + to_str(vk_state._frame_static_draw_calls) +
         " indexed=" + to_str(vk_state._frame_indexed_draw_calls) +
         " flush=" + to_str(_flush_total) +
         " verts=" + to_str(_vertex_offset / _VKR_VERT_STRIDE))
      ui_profile.print_text("[gfx:vulkan] end_frame before present image=" + to_str(img_idx))
   }
   def _t_present = _deep_on ? ticks() : 0
   if backend_is_win32 { _pump_host_messages_if_needed() }
   def pr = queue_present_khr(_present_queue, pi)
   if backend_is_win32 { _pump_host_messages_if_needed() }
   if _deep_on { _vk_deep_end_present_ms = ui_profile.elapsed_ms(_t_present) }
   if _vk_debug_basic == 1 { ui_profile.print_text("[gfx:vulkan] end_frame after present result=" + to_str(pr)) }
   if pr == 0xC460C464 || pr == -1000001004 {
      vk_state.set_frame_open(false)
      ;; A surface can become out-of-date without changing its extent.
      ;; Do not let the same-size resize debounce cancel recovery.
      _schedule_swapchain_recreate(true)
      return false
   }
   if pr == 1000001003 {
      if vk_state._debug_gfx_enabled && !_logged_suboptimal_present {
         ui_profile.print_text("[gfx:vulkan] present suboptimal continuing=true")
         _logged_suboptimal_present = true
      }
   } elif pr != 0 {
      if vk_state._debug_gfx_enabled {
         ui_profile.print_text("[gfx:vulkan] present failed code=" + to_str(pr) + " — scheduling recreate")
      }
      vk_state.set_frame_open(false)
      _schedule_swapchain_recreate(true)
      return false
   }
   if backend_is_win32 { _pump_host_messages_if_needed() }
   true
}

fn _end_frame_internal(bool present) bool {
   def _prof_on = _vk_profile_on
   def _t_end = ticks()
   def _profile_frame = _total_frames
   def _deep_on = (_vk_deep_debug == 1) && ((_prof_on && ((_profile_frame % _vk_profile_every()) == 0)) || ((_profile_frame % _vk_deep_every()) == 0))
   def _t_end_deep = _deep_on ? ticks() : 0
   if !vk_state.frame_open() { return false }
   def has_surface = _has_valid_surface_fast()
   def backend_is_win32 = has_surface && _backend_is_win32_fast()
   if !_handles_valid && !_vk_frame_targets_ready(has_surface) { return false }
   def _t_flush = _deep_on ? ticks() : 0
   if _vertex_offset != _last_flush_offset { _flush() }
   stream.seal()
   if _deep_on { _vk_deep_end_flush_ms = ui_profile.elapsed_ms(_t_flush) }
   def cb = _current_frame_cb
   cmd_end_render_pass(cb)
   async_compute.graphics_end(cb,_current_frame)
   if _offscreen_draw_enabled() && !_record_draw_image_to_swapchain(cb, has_surface) { return false }
   if _capture_request && !_vk_end_frame_record_capture(cb, has_surface) { return false }
   if _vk_markers_enabled {
      vk_debug_marker_end(cb)
      vk_debug_marker_end(cb)
   }
   def _t_end_cmd = _deep_on ? ticks() : 0
   def ecb = end_command_buffer(cb)
   vk_state.set_frame_open(false)
   if _deep_on { _vk_deep_end_cmd_ms = ui_profile.elapsed_ms(_t_end_cmd) }
   if ecb != 0 { return false }
   mut int wait_count=0
   if has_surface {
      def sem_avail = load64_h(_sem_avail_slab, _current_frame * 8)
      def sem_finish = load64_h(_sem_finish_slab, _image_index * 8)
      store64_h(_ptr_wait_sems, sem_avail, 0)
      store64_h(_ptr_sig_sems, sem_finish, 0)
      store32(_ptr_stages,
         _offscreen_draw_enabled() ? (VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT | VK_PIPELINE_STAGE_TRANSFER_BIT) : VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
         0)
      wait_count=1
   }
   ;; Wait only for producers that published data for this frame, at their
   ;; earliest graphics consumer stage (ALL_COMMANDS for generic resources).
   def int async_sem=async_compute.semaphore(_current_frame)
   if async_sem {
      store64_h(_ptr_wait_sems,async_sem,wait_count*8)
      store32(_ptr_stages,async_compute.wait_stage(_current_frame),wait_count*4)
      wait_count+=1
   }
   def int copy_sem=async_compute.semaphore(_current_frame,true)
   if copy_sem {
      store64_h(_ptr_wait_sems,copy_sem,wait_count*8)
      store32(_ptr_stages,async_compute.wait_stage(_current_frame,true),wait_count*4)
      wait_count+=1
   }
   if wait_count>0 {
      store32(_ptr_sub, wait_count, 16)
      store64_h(_ptr_sub, _ptr_wait_sems, 24)
      store64_h(_ptr_sub, _ptr_stages, 32)
   } else {
      store32(_ptr_sub, 0, 16)
      store64_h(_ptr_sub, 0, 24)
      store64_h(_ptr_sub, 0, 32)
   }
   store64_h(_ptr_sub + 80, cb, 0)
   if has_surface {
      store32(_ptr_sub, 1, 56)
      store64_h(_ptr_sub, _ptr_sig_sems, 64)
   } else {
      store32(_ptr_sub, 0, 56)
      store64_h(_ptr_sub, 0, 64)
   }
   def fence = load64_h(_fences_slab, _current_frame * 8)
   if _vk_debug_basic == 1 {
      ui_profile.print_text("[gfx:vulkan] end_frame before submit frame=" + to_str(_current_frame) +
         " image=" + to_str(_image_index))
   }
   def _t_submit = _deep_on ? ticks() : 0
   if backend_is_win32 { _pump_host_messages_if_needed() }
   def sub_res = queue_submit(_graphics_queue, 1, _ptr_sub, fence)
   if backend_is_win32 { _pump_host_messages_if_needed() }
   if _deep_on { _vk_deep_end_submit_ms = ui_profile.elapsed_ms(_t_submit) }
   if _vk_debug_basic == 1 { ui_profile.print_text("[gfx:vulkan] end_frame after submit result=" + to_str(sub_res)) }
   if sub_res != 0 { return false }
   if async_sem { async_compute.mark_graphics_submitted(_current_frame) }
   if copy_sem { async_compute.mark_graphics_submitted(_current_frame,true) }
   gibs.trace()
   if _capture_request && !_vk_end_frame_download_capture(has_surface) { return false }
   if present && has_surface && _swapchain != 0 {
      if !_vk_end_frame_present_image(backend_is_win32, _deep_on) { return false }
   }
   if _vk_frame_sleep_ms_cached > 0 { msleep(_vk_frame_sleep_ms_cached) }
   vk_state.publish_frame_draw_stats()
   _last_flush_total = _flush_total
   _last_flush_reason_tex = _flush_reason_tex
   _last_flush_reason_pipe = _flush_reason_pipe
   _last_flush_reason_static = _flush_reason_static
   _last_flush_reason_special = _flush_reason_special
   _last_flush_reason_vertex_full = _flush_reason_vertex_full
   _last_pipeline_bind_count = _pipeline_bind_count
   _last_descriptor_bind_count = _descriptor_bind_count
   _last_submitted_vertices = int(_vertex_offset / _VKR_VERT_STRIDE) + vk_state._last_static_submitted_vertices
   _last_prim_rect_quads = _prim_rect_quads
   _last_prim_outline_quads = _prim_outline_quads
   _last_prim_line_quads = _prim_line_quads
   _last_prim_raw_lines = _prim_raw_lines
   _last_prim_raw_points = _prim_raw_points
   _last_prim_text_calls = _prim_text_calls
   _last_prim_text_glyphs = _prim_text_glyphs
   _frame_end_cpu_us = float(ticks() - _t_end) / 1000.0
   _last_frame_begin_cpu_us = _frame_begin_cpu_us
   _last_frame_end_cpu_us = _frame_end_cpu_us
   _last_frame_flush_cpu_us = _frame_flush_cpu_us
   _last_frame_sync_pc_cpu_us = _frame_sync_pc_cpu_us
   if _deep_on { _vk_deep_end_total_ms = ui_profile.elapsed_ms(_t_end_deep) }
   if _vk_trace_proc_cached {
      mut proc_every_frames = ui_profile.env_int_cached("NY_TRACE_PROC_EVERY_FRAMES", 120, 1, 1000000)
      if !common.env_present("NY_TRACE_PROC_EVERY_FRAMES") && common.env_present("NY_TRACE") {
         def tm = common.env_lower("NY_TRACE")
         if tm == "spam" || tm == "3" { proc_every_frames = 1 }
         elif tm == "deep" || tm == "2" || tm == "full" || tm == "verbose" { proc_every_frames = 30 }
         else { proc_every_frames = 120 }
      }
      if _total_frames <= 2 || proc_every_frames <= 1 || _proc_trace_next_sample_frame_vk <= 0 || _total_frames >= _proc_trace_next_sample_frame_vk {
         if ui_profile.trace_process_sample(_total_frames, "vk-end") {
            _proc_trace_next_sample_frame_vk = _total_frames + proc_every_frames
         }
      }
   }
   _current_frame = (_current_frame + 1) % _frames_in_flight()
   if _deep_on && _vk_deep_should_emit(_total_frames) {
      ui_profile.print_text("[vk:end] frame=" + to_str(_total_frames) +
         " draws=" + to_str(vk_state._frame_draw_calls) +
         " verts=" + to_str(_vertex_offset / _VKR_VERT_STRIDE) +
         " present=" + to_str(present) +
         " acq_ms=" + to_str(_vk_deep_begin_acquire_ms) +
         " wait_ms=" + to_str(_vk_deep_begin_wait_ms) +
         " resetf_ms=" + to_str(_vk_deep_begin_reset_fence_ms) +
         " begin_cmd_ms=" + to_str(_vk_deep_begin_cmd_ms) +
         " begin_rp_ms=" + to_str(_vk_deep_begin_rp_ms) +
         " vp_ms=" + to_str(_vk_deep_begin_vp_ms) +
         " flush_ms=" + to_str(_vk_deep_end_flush_ms) +
         " end_cmd_ms=" + to_str(_vk_deep_end_cmd_ms) +
         " submit_ms=" + to_str(_vk_deep_end_submit_ms) +
         " present_ms=" + to_str(_vk_deep_end_present_ms) +
         " begin_total_ms=" + to_str(_vk_deep_begin_total_ms) +
         " end_total_ms=" + to_str(_vk_deep_end_total_ms) +
         " flush_tex=" + to_str(_flush_reason_tex) +
         " flush_pipe=" + to_str(_flush_reason_pipe) +
         " flush_static=" + to_str(_flush_reason_static) +
         " flush_special=" + to_str(_flush_reason_special) +
         " flush_full=" + to_str(_flush_reason_vertex_full))
   }
   if _total_frames < 8 && ui_profile.dump_trace_enabled() {
      ui_profile.print_text("[vk:dump] frame=" + to_str(_total_frames) +
         " draws=" + to_str(vk_state._frame_draw_calls) +
         " dyn=" + to_str(vk_state._frame_dynamic_draw_calls) +
         " static=" + to_str(vk_state._frame_static_draw_calls) +
         " indexed=" + to_str(vk_state._frame_indexed_draw_calls) +
         " flush=" + to_str(_flush_total) +
         " valids=" + to_str(_handles_valid) +
         " open=" + to_str(vk_state.frame_open()) +
         " img=" + to_str(_image_index) +
         " curr=" + to_str(_current_frame) +
         " cb=" + to_str(cb) +
         " pipe=" + to_str(_pipeline) +
         " boundPipe=" + to_str(_last_bound_pipe) +
         " layout=" + to_str(_pipeline_layout) +
         " ds=" + to_str(_bindless_ds) +
         " boundDs=" + to_str(_last_bound_ds) +
         " uboDs=" + to_str(load64_h(_ubo_ds_slab, _current_frame * 8)) +
         " boundUboDs=" + to_str(_last_bound_ubo_ds) +
         " vbo=" + to_str(_vertex_buffer) +
         " mapped=" + to_str(_vertex_map) +
         " local=" + to_str(_local_vertex_map) +
         " off=" + to_str(_vertex_offset) +
         " lastFlush=" + to_str(_last_flush_offset) +
         " limit=" + to_str(_vertex_limit_hit) +
         " reason=" + to_str(_flush_reason))
   }
   true
}

fn clear(any r, any g, any b, any a) any {
   "Commands the GPU to clear the current color attachment."
   _vk_stage("clear.enter open=" + to_str(vk_state.frame_open()))
   if !vk_state.frame_open() { return 0 }
   _frame_color_clear_override = true
   _flush()
   if _clear_ca == 0 { _clear_ca = _renderer_alloc(24) _clear_rect = _renderer_alloc(24) }
   def cb = load64(_cmd_bufs_slab, _current_frame * 8)
   store32(_clear_ca, VK_IMAGE_ASPECT_COLOR_BIT, 0)
   store32(_clear_ca, 0, 4)
   store32_f32(_clear_ca, _clear_color_channel(r), 8)
   store32_f32(_clear_ca, _clear_color_channel(g), 12)
   store32_f32(_clear_ca, _clear_color_channel(b), 16)
   store32_f32(_clear_ca, a, 20)
   store32(_clear_rect, 0, 0) store32(_clear_rect, 0, 4)
   store32(_clear_rect, _swapchain_extent_w, 8) store32(_clear_rect, _swapchain_extent_h, 12)
   store32(_clear_rect, 0, 16)
   store32(_clear_rect, 1, 20)
   cmd_clear_attachments(cb, 1, _clear_ca, 1, _clear_rect)
   0
}

fn clear_depth(int x=0,int y=0,int w= -1,int h= -1) any {
   "Clears the depth buffer, ensuring subsequent depth passes render correctly over past layers. A rectangle (w>=0) clears only that part."
   if !vk_state.frame_open() { return 0 }
   _flush()
   if _clear_ca == 0 { _clear_ca = _renderer_alloc(24) _clear_rect = _renderer_alloc(24) }
   def cb = load64(_cmd_bufs_slab, _current_frame * 8)
   store32(_clear_ca, 2, 0)
   store32(_clear_ca, 0, 4)
   store32_f32(_clear_ca, _vk_reverse_z_cached ? 0.0 : 1.0, 8)
   store32(_clear_ca, 0, 12)
   mut int rx=0
   mut int ry=0
   mut int rw=_swapchain_extent_w
   mut int rh=_swapchain_extent_h
   if w>=0 && h>=0 {
      rx=max(0,min(x,_swapchain_extent_w)) ry=max(0,min(y,_swapchain_extent_h))
      rw=max(0,min(x+w,_swapchain_extent_w)-rx) rh=max(0,min(y+h,_swapchain_extent_h)-ry)
      if rw==0 || rh==0 { return 0 }
   }
   store32(_clear_rect, rx, 0) store32(_clear_rect, ry, 4)
   store32(_clear_rect, rw, 8) store32(_clear_rect, rh, 12)
   store32(_clear_rect, 0, 16)
   store32(_clear_rect, 1, 20)
   cmd_clear_attachments(cb, 1, _clear_ca, 1, _clear_rect)
   0
}

fn set_clear_color(any r, any g, any b, any a=1.0) any {
   "Sets the clear color for the next begin_frame."
   _clear_r, _clear_g, _clear_b, _clear_a = float(r), float(g), float(b), float(a)
   0
}

fn _destroy_surface_storage() any {
   if _surface != 0 {
      def surf = _raw_surface_handle()
      if surf != 0 && surf != 0x8000000000 { destroy_surface_khr(_instance, surf, 0) }
      free(_surface)
      _surface = 0
      _surface_handle = 0
   }
   0
}

fn _destroy_depth_msaa_resources() any {
   _small_raster_release()
   _temporal_depth_transfer = false
   ;; Init fallback has not recorded work; resize/shutdown wait device idle
   ;; before reaching this point. Retire task layouts before depth sets.
   mesh_tasks.depth_release_idle()
   visibility.release()
   if _depth_view != 0 { destroy_image_view(_device, _depth_view, 0) _depth_view = 0 }
   if _depth_image != 0 { destroy_image(_device, _depth_image, 0) _depth_image = 0 }
   if _depth_memory { free_memory(_device, _depth_memory, 0) _depth_memory = 0 }
   if _msaa_color_view { destroy_image_view(_device, _msaa_color_view, 0) _msaa_color_view = 0 }
   if _msaa_color_image { destroy_image(_device, _msaa_color_image, 0) _msaa_color_image = 0 }
   if _msaa_color_memory { free_memory(_device, _msaa_color_memory, 0) _msaa_color_memory = 0 }
   0
}

fn _destroy_sync_objects() any {
   if _device == 0 { return 0 }
   mut i = 0
   while i < _image_available_semaphores_count {
      def sem = load64_h(_sem_avail_slab, i * 8)
      if sem { destroy_semaphore(_device, sem, 0) }
      i += 1
   }
   i = 0
   while i < _render_finished_semaphores_count {
      def sem = load64_h(_sem_finish_slab, i * 8)
      if sem { destroy_semaphore(_device, sem, 0) }
      i += 1
   }
   i = 0
   while i < _in_flight_fences_count {
      def fence = load64_h(_fences_slab, i * 8)
      if fence { destroy_fence(_device, fence, 0) }
      i += 1
   }
   _image_available_semaphores = []
   _render_finished_semaphores = []
   _in_flight_fences = []
   _image_available_semaphores_count = 0
   _render_finished_semaphores_count = 0
   _in_flight_fences_count = 0
   if _sem_avail_slab { free(_sem_avail_slab) _sem_avail_slab = 0 }
   if _sem_finish_slab { free(_sem_finish_slab) _sem_finish_slab = 0 }
   if _fences_slab { free(_fences_slab) _fences_slab = 0 }
   0
}

fn _reset_texture_descriptor_state() any {
   _bindless_ds = 0
   _default_texture = -1
   _default_normal_texture = -1
   _default_black_texture = -1
   _default_sampler = 0
   _nearest_sampler = 0
   _linear_sampler = 0
   _sampler_cache = dict(16)
   _textures = []
   _texture_ds_cache = []
   _material_ds_cache = dict(64)
   _free_texture_ids = []
   _bindless_overflow_warned = false
   _current_texture_id = -1
   _current_tex_index = 0
   _batch_texture_id = -1
   _batch_tex_index = 0
   _current_env_tex_id = -1
   _current_env_spec_tex_id = -1
   _current_base_tex_id = -1
   _current_normal_tex_id = -1
   _current_emissive_tex_id = -1
   _current_occlusion_tex_id = -1
   _current_ext2_tex_word = 0x80000000
   _current_material_key = 0
   _current_mat_slab_ptr = 0
   _last_bound_tex_id = -1
   _last_bound_ds = 0
   _last_bound_ubo_ds = 0
   _skybox_ds_cache = 0
   _skybox_ds_tex_id = -1
   0
}

fn _destroy_pipelines() {
   ;; Pipelines and shader modules only: layouts, render passes and the
   ;; command pool stay, so a shader reload rebuilds just what it must.
   invalidate_flat_mdi_bake()
   def pipelines = [
      _pipeline,
      _nocull_pipeline, _unlit_pipeline, _unlit_nocull_pipeline, _mesh_opaque_pipeline,
      _mesh_opaque_nocull_pipeline, _mesh_opaque_nocull_flip_pipeline, _mesh_opaque_unlit_pipeline, _block_fade_pipeline, _block_veil_pipeline, _block_grass_pipeline, _block_tree_pipeline, _mesh_opaque_unlit_nocull_pipeline,
      _mesh_opaque_unlit_nocull_flip_pipeline, _mesh_alpha_pipeline, _mesh_alpha_nocull_pipeline, _mesh_alpha_nocull_flip_pipeline,
      _mesh_alpha_unlit_pipeline, _mesh_alpha_unlit_nocull_pipeline, _mesh_alpha_unlit_nocull_flip_pipeline, _mesh_alpha_flip_pipeline,
      _mesh_alpha_unlit_flip_pipeline, _mesh_fast_opaque_pipeline, _mesh_fast_opaque_nocull_pipeline, _mesh_fast_opaque_flip_pipeline,
      _mesh_fast_opaque_nocull_flip_pipeline, _mesh_fast_env_opaque_pipeline, _mesh_fast_env_opaque_nocull_pipeline, _mesh_fast_env_opaque_flip_pipeline,
      _mesh_fast_env_opaque_nocull_flip_pipeline, _flip_pipeline, _flip_unlit_pipeline, _line_pipeline,
      _sdf_line_pipeline, _point_pipeline, _wire_pipeline, _circle_pipeline,
      _ring_pipeline, _rounded_rect_pipeline, _lcd_attenuate_pipeline, _lcd_ink_pipeline, _skybox_pipeline, _meadow_pipeline, _meadow_water_pipeline, _target_pipeline
   ]
   mut seen = dict(64)
   mut i = 0
   while i < pipelines.len {
      def pipeline = pipelines.get(i, 0)
      def key = to_str(pipeline)
      if pipeline && !seen.get(key, false) {
         destroy_pipeline(_device, pipeline, 0)
         seen[key] = true
      }
      i += 1
   }
   release_blend_pipelines(_target_pipeline)
   release_meadow_passes()
   _meadow_blades_warmed = false
   _pipeline = 0
   _nocull_pipeline = 0
   _unlit_pipeline = 0
   _unlit_nocull_pipeline = 0
   _mesh_opaque_pipeline = 0
   _mesh_opaque_nocull_pipeline = 0
   _mesh_opaque_nocull_flip_pipeline = 0
   _mesh_opaque_unlit_pipeline = 0
   _block_fade_pipeline = 0
   _block_veil_pipeline = 0
   _block_grass_pipeline = 0
   _block_tree_pipeline = 0
   _mesh_opaque_unlit_nocull_pipeline = 0
   _mesh_opaque_unlit_nocull_flip_pipeline = 0
   _mesh_alpha_pipeline = 0
   _mesh_alpha_nocull_pipeline = 0
   _mesh_alpha_nocull_flip_pipeline = 0
   _mesh_alpha_unlit_pipeline = 0
   _mesh_alpha_unlit_nocull_pipeline = 0
   _mesh_alpha_unlit_nocull_flip_pipeline = 0
   _mesh_alpha_flip_pipeline = 0
   _mesh_alpha_unlit_flip_pipeline = 0
   _mesh_fast_opaque_pipeline = 0
   _mesh_fast_opaque_nocull_pipeline = 0
   _mesh_fast_opaque_flip_pipeline = 0
   _mesh_fast_opaque_nocull_flip_pipeline = 0
   _mesh_fast_env_opaque_pipeline = 0
   _mesh_fast_env_opaque_nocull_pipeline = 0
   _mesh_fast_env_opaque_flip_pipeline = 0
   _mesh_fast_env_opaque_nocull_flip_pipeline = 0
   _flip_pipeline = 0
   _flip_unlit_pipeline = 0
   _line_pipeline = 0
   _sdf_line_pipeline = 0
   _point_pipeline = 0
   _wire_pipeline = 0
   _circle_pipeline = 0
   _ring_pipeline = 0
   _rounded_rect_pipeline = 0
   _lcd_attenuate_pipeline = 0
   _lcd_ink_pipeline = 0
   _skybox_pipeline = 0
   _meadow_pipeline = 0
   _meadow_water_pipeline = 0
   _target_pipeline = 0
   _last_bound_pipe = 0
   if _vert_module { destroy_shader_module(_device, _vert_module, 0) }
   if _frag_module { destroy_shader_module(_device, _frag_module, 0) }
   if _frag_fast_module { destroy_shader_module(_device, _frag_fast_module, 0) }
   if _frag_fast_env_module { destroy_shader_module(_device, _frag_fast_env_module, 0) }
   _vert_module = 0
   _frag_module = 0
   _frag_fast_module = 0
   _frag_fast_env_module = 0
   release_shader_module_cache()
}

fn reload_shaders() bool {
   "Rebuilds the graphics pipelines from the shader sources on disk, keeping layouts, passes and every resource. The lit pipeline comes back at once; the rest rebuild on first use. On a compile error keep the active pipelines until a later save succeeds."
   if !_device || !_pipeline_layout || !_render_pass { return false }
   if !prepare_shader_reload(blades.address()!=0) { return false }
   if device_wait_idle(_device)!=0 { return false }
   _destroy_pipelines()
   blades.release()
   _meadow_blades_warmed = false
   _create_graphics_pipeline(true,true)
}

fn _destroy_pipeline_resources() any {
   _destroy_pipelines()
   if _pipeline_layout { destroy_pipeline_layout(_device, _pipeline_layout, 0) }
   if _descriptor_set_layout { destroy_descriptor_set_layout(_device, _descriptor_set_layout, 0) }
   if _descriptor_set_layout_ubo { destroy_descriptor_set_layout(_device, _descriptor_set_layout_ubo, 0) }
   if _render_pass_load { destroy_render_pass(_device, _render_pass_load, 0) }
   if _render_pass_load_color_clear_depth { destroy_render_pass(_device, _render_pass_load_color_clear_depth, 0) }
   if _render_pass { destroy_render_pass(_device, _render_pass, 0) }
   if _command_pool { destroy_command_pool(_device, _command_pool, 0) }
   if _upload_fence_ptr {
      def fence = load64_h(_upload_fence_ptr, 0)
      if fence { destroy_fence(_device, fence, 0) }
      free(_upload_fence_ptr)
   }
   _upload_fence_ptr = 0
   _upload_fence = 0
   _upload_cb = 0
   0
}

fn shutdown() any {
   "Shuts down the Vulkan renderer and releases all associated resources."
   _handles_valid = false
   _mesh_instance_api=0
   if _device == 0 {
      _destroy_surface_storage()
      if _instance { destroy_instance(_instance, 0) }
      _instance = 0
      _physical_device = 0
      _device = 0
      _surface = 0
      _surface_handle = 0
      _graphics_queue = 0
      _present_queue = 0
      _swapchain = 0
      _render_pass = 0
      _render_pass_load = 0
      _render_pass_load_color_clear_depth = 0
      vk_state.set_window_ref(0)
      if _scene_light_tmp_slab { free(_scene_light_tmp_slab) }
      _scene_light_tmp_slab = 0
      if _current_mat_slab_cache { free(_current_mat_slab_cache) }
      _current_mat_slab_cache = 0
      _current_mat_slab_ptr = 0
      if _slab_mat_cache_bytes { free(_slab_mat_cache_bytes) }
      _slab_mat_cache_bytes = 0
      _slab_mat_cache_ptr = 0
      _slab_mat_cache_vc = -1
      _slab_mat_cache_serial = -1
      return 0
   }
   device_wait_idle(_device)
   async_compute.release()
   forward_compute.release()
   mesh_tasks.shutdown()
   stream.release()
   vk_state.set_frame_open(false)
   peel.release()
   _release_geometry_targets()
   if _voxel_lighting { free(_voxel_lighting) _voxel_lighting=0 }
   _voxel_texture=-1
   _destroy_scene_color_capture_tex()
   _destroy_sync_objects()
   _destroy_swapchain_objects()
   _destroy_depth_msaa_resources()
   if _vertex_buffer != 0 { destroy_buffer(_device, _vertex_buffer, 0) }
   if _ubo_buffer != 0 { destroy_buffer(_device, _ubo_buffer, 0) }
   if _vertex_memory != 0 { free_memory(_device, _vertex_memory, 0) }
   if _ubo_memory != 0 { free_memory(_device, _ubo_memory, 0) }
   if _staging_buffer != 0 { destroy_buffer(_device, _staging_buffer, 0) }
   if _staging_memory { free_memory(_device, _staging_memory, 0) }
   def samplers = dict_values(_sampler_cache)
   mut sampler_i = 0
   while sampler_i < samplers.len {
      def ?handle sampler = int(samplers.get(sampler_i, 0))
      if sampler && sampler != _nearest_sampler && sampler != _linear_sampler {
         destroy_sampler(_device, sampler, 0)
      }
      sampler_i += 1
   }
   if _nearest_sampler { destroy_sampler(_device, _nearest_sampler, 0) }
   if _linear_sampler && _linear_sampler != _nearest_sampler { destroy_sampler(_device, _linear_sampler, 0) }
   if _descriptor_pool { destroy_descriptor_pool(_device, _descriptor_pool, 0) }
   _mdi_release()
   if _scene_capture_slab { free(_scene_capture_slab) }
   _scene_capture_slab = 0
   _scene_capture_src_bar = 0
   _scene_capture_dst_bar = 0
   _scene_capture_copy_region = 0
   if _present_copy_slab { free(_present_copy_slab) }
   _present_copy_slab = 0
   _present_dst_bar = 0
   _present_copy_region = 0
   if _meadow_pcs_scratch { free(_meadow_pcs_scratch) }
   _meadow_pcs_scratch = 0
   _release_readback_slab()
   _capture_request = false
   _capture_ready = false
   if _capture_pixels { free(_capture_pixels) }
   _capture_pixels = 0
   _capture_w = 0
   _capture_h = 0
   if _scene_light_tmp_slab { free(_scene_light_tmp_slab) }
   _scene_light_tmp_slab = 0
   if _current_mat_slab_cache { free(_current_mat_slab_cache) }
   _current_mat_slab_cache = 0
   _current_mat_slab_ptr = 0
   if _slab_mat_cache_bytes { free(_slab_mat_cache_bytes) }
   _slab_mat_cache_bytes = 0
   _slab_mat_cache_ptr = 0
   _slab_mat_cache_vc = -1
   _slab_mat_cache_serial = -1
   mut i = 0
   def textures_n = _textures.len
   while i < textures_n {
      def tex = _textures.get(i)
      def view = tex.get("view", 0)
      def img = tex.get("image", 0)
      def mem = tex.get("memory", 0)
      if view { destroy_image_view(_device, view, 0) }
      if img { destroy_image(_device, img, 0) }
      if mem { free_memory(_device, mem, 0) }
      i += 1
   }
   _textures = []
   _texture_ds_cache = []
   _free_texture_ids = []
   if _texture_fmt_cache { free(_texture_fmt_cache) }
   _texture_fmt_cache = 0
   _reset_texture_descriptor_state()
   _destroy_pipeline_resources()
   if _device != 0 { destroy_device(_device, 0) }
   _destroy_surface_storage()
   if _instance { destroy_instance(_instance, 0) }
   _instance = 0
   _physical_device = 0
   _device = 0
   _graphics_queue = 0
   _present_queue = 0
   _surface = 0
   _surface_handle = 0
   _swapchain = 0
   _render_pass = 0
   _render_pass_load = 0
   _render_pass_load_color_clear_depth = 0
   _command_pool = 0
   _descriptor_pool = 0
   _default_sampler = 0
   _nearest_sampler = 0
   _linear_sampler = 0
   _descriptor_set_layout = 0
   _descriptor_set_layout_ubo = 0
   _pipeline_layout = 0
   _pipeline = 0
   _nocull_pipeline = 0
   _unlit_pipeline = 0
   _mesh_opaque_pipeline = 0
   _mesh_opaque_nocull_pipeline = 0
   _mesh_opaque_nocull_flip_pipeline = 0
   _mesh_opaque_unlit_pipeline = 0
   _block_fade_pipeline = 0
   _block_veil_pipeline = 0
   _block_grass_pipeline = 0
   _block_tree_pipeline = 0
   _mesh_opaque_unlit_nocull_pipeline = 0
   _mesh_opaque_unlit_nocull_flip_pipeline = 0
   _mesh_alpha_pipeline = 0
   _mesh_alpha_nocull_pipeline = 0
   _mesh_alpha_nocull_flip_pipeline = 0
   _mesh_alpha_unlit_pipeline = 0
   _mesh_alpha_unlit_nocull_pipeline = 0
   _mesh_alpha_unlit_nocull_flip_pipeline = 0
   _mesh_alpha_flip_pipeline = 0
   _mesh_alpha_unlit_flip_pipeline = 0
   _mesh_fast_opaque_pipeline = 0
   _mesh_fast_opaque_nocull_pipeline = 0
   _mesh_fast_opaque_flip_pipeline = 0
   _mesh_fast_opaque_nocull_flip_pipeline = 0
   _mesh_fast_env_opaque_pipeline = 0
   _mesh_fast_env_opaque_nocull_pipeline = 0
   _mesh_fast_env_opaque_flip_pipeline = 0
   _mesh_fast_env_opaque_nocull_flip_pipeline = 0
   _line_pipeline = 0
   _sdf_line_pipeline = 0
   _wire_pipeline = 0
   _circle_pipeline = 0
   _ring_pipeline = 0
   _rounded_rect_pipeline = 0
   _vert_module = 0
   _frag_module = 0
   _frag_fast_module = 0
   _frag_fast_env_module = 0
   vk_state.set_window_ref(0)
   0
}

fn set_wireframe(bool enabled) any {
   "Enables or disables wireframe rendering globally."
   if enabled && !_wire_pipeline { _ = _ensure_wire_pipeline() }
   _is_wireframe = !!enabled
   if ui_profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] wire",_is_wireframe, _wire_pipeline != 0) }
   if _vertex_offset != _last_flush_offset { _flush() }
   0
}

fn request_frame_capture() any {
   "Requests a staging-buffer readback to be recorded for the current frame."
   _capture_request = true
   0
}

fn _take_frame_capture() any {
   if !_capture_ready || !_capture_pixels || _capture_w <= 0 || _capture_h <= 0 { return 0 }
   def result = {"data": _capture_pixels, "width": _capture_w, "height": _capture_h, "bpp": 4}
   _capture_pixels = 0
   _capture_w = 0
   _capture_h = 0
   _capture_ready = false
   result
}

fn _ensure_present_copy_slab() bool {
   if !_present_copy_slab {
      _present_copy_slab = _renderer_alloc(160)
      if !_present_copy_slab { return false }
      memset(_present_copy_slab, 0, 160)
      _present_dst_bar = _present_copy_slab
      _present_copy_region = _present_copy_slab + 72
   }
   _present_dst_bar != 0 && _present_copy_region != 0
}

fn _store_present_copy_region(any region, int w, int h) any {
   memset(region, 0, 88)
   store32(region, VK_IMAGE_ASPECT_COLOR_BIT, 0)
   store32(region, 0, 4)
   store32(region, 0, 8)
   store32(region, 1, 12)
   store32(region, VK_IMAGE_ASPECT_COLOR_BIT, 28)
   store32(region, 0, 32)
   store32(region, 0, 36)
   store32(region, 1, 40)
   store32(region, w, 56)
   store32(region, h, 60)
   store32(region, 1, 64)
   0
}

fn _store_present_blit_region(any region, int src_w, int src_h, int dst_w, int dst_h) any {
   memset(region, 0, 88)
   store32(region, VK_IMAGE_ASPECT_COLOR_BIT, 0)
   store32(region, 0, 4)
   store32(region, 0, 8)
   store32(region, 1, 12)
   store32(region, src_w, 28)
   store32(region, src_h, 32)
   store32(region, 1, 36)
   store32(region, VK_IMAGE_ASPECT_COLOR_BIT, 40)
   store32(region, 0, 44)
   store32(region, 0, 48)
   store32(region, 1, 52)
   store32(region, dst_w, 68)
   store32(region, dst_h, 72)
   store32(region, 1, 76)
   0
}

fn _record_draw_image_to_swapchain(any cb, bool has_surface) bool {
   if !_offscreen_draw_enabled() { return true }
   if !_ensure_present_copy_slab() { return false }
   def src_image = _draw_images.get(_image_index, 0)
   def dst_image = _swapchain_images.get(_image_index, 0)
   if !_handle_ok(src_image) || !_handle_ok(dst_image) { return false }
   def dst_final_layout = has_surface ? VK_IMAGE_LAYOUT_PRESENT_SRC_KHR : VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
   def dst_bar = _present_dst_bar
   def region = _present_copy_region
   VkImageMemoryBarrierColor(dst_bar,
      dst_image,
      0,
      VK_ACCESS_TRANSFER_WRITE_BIT,
      VK_IMAGE_LAYOUT_UNDEFINED,
      VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL)
   cmd_pipeline_barrier(cb,
      VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
      VK_PIPELINE_STAGE_TRANSFER_BIT,
      0,
      0,
      0,
      0,
      0,
      1,
      dst_bar)
   if _draw_image_format == _swapchain_format
   && _draw_extent_w == _swapchain_extent_w
   && _draw_extent_h == _swapchain_extent_h{
      _store_present_copy_region(region, _swapchain_extent_w, _swapchain_extent_h)
      cmd_copy_image(cb,
         src_image,
         VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
         dst_image,
         VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
         1,
         region)
   } else {
      _store_present_blit_region(region, _draw_extent_w, _draw_extent_h, _swapchain_extent_w, _swapchain_extent_h)
      cmd_blit_image(cb,
         src_image,
         VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
         dst_image,
         VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
         1,
         region,
         VK_FILTER_LINEAR)
   }
   VkImageMemoryBarrierColor(dst_bar,
      dst_image,
      VK_ACCESS_TRANSFER_WRITE_BIT,
      0,
      VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
      dst_final_layout)
   cmd_pipeline_barrier(cb,
      VK_PIPELINE_STAGE_TRANSFER_BIT,
      has_surface ? VK_PIPELINE_STAGE_BOTTOM_OF_PIPE_BIT : VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
      0,
      0,
      0,
      0,
      0,
      1,
      dst_bar)
   true
}

fn _create_instance() bool {
   def exts_list = native.required_extensions()
   mut e_count = 0
   mut e_ptrs = 0
   if is_list(exts_list) && exts_list.len >= 2 {
      e_count = int(exts_list.get(0, 0))
      e_ptrs = exts_list.get(1, 0)
      if e_count < 0 || !e_ptrs {
         e_count = 0
         e_ptrs = 0
      }
   }
   if vk_state._debug_gfx_enabled {
      ui_profile.print_text("[gfx:vulkan] required instance extensions=" + to_str(e_count))
      mut ei = 0
      while ei < e_count {
         ui_profile.print_text("[gfx:vulkan]   ext " + text.cstr_to_str(load64(e_ptrs, ei * 8)))
         ei += 1
      }
   }
   mut debug_utils_ok = false
   mut portability_enum_ok = false
   mut properties2_ok = false
   mut ext_count_ptr = _renderer_alloc(4)
   store32(ext_count_ptr, 0, 0)
   if enumerate_instance_extension_properties(0, ext_count_ptr, 0) == 0 {
      def ext_count = load32(ext_count_ptr, 0)
      if ext_count > 0 {
         mut ext_props = _renderer_alloc(ext_count * 260)
         if enumerate_instance_extension_properties(0, ext_count_ptr, ext_props) == 0 {
            mut i = 0
            while i < ext_count {
               def name = text.cstr_to_str(ext_props + i * 260)
               if name && eq(name, "VK_EXT_debug_utils") { debug_utils_ok = true }
               elif name && eq(name, "VK_KHR_portability_enumeration") { portability_enum_ok = true }
               elif name && eq(name, "VK_KHR_get_physical_device_properties2") { properties2_ok = true }
               i += 1
            }
         }
         free(ext_props)
      }
   }
   free(ext_count_ptr)
   mut extra_exts = 0
   if debug_utils_ok { extra_exts += 1 }
   if portability_enum_ok { extra_exts += 1 }
   if properties2_ok { extra_exts += 1 }
   mut all_ext_ptrs = 0
   if e_count + extra_exts > 0 { all_ext_ptrs = _renderer_alloc((e_count + extra_exts) * 8) }
   mut i = 0 while i < e_count {
      store64_h(all_ext_ptrs, load64_h(e_ptrs, i * 8), i * 8)
      i += 1
   }
   if debug_utils_ok {
      mut debug_ext_name = _renderer_alloc(32) strcpy(debug_ext_name, "VK_EXT_debug_utils")
      store64_h(all_ext_ptrs, debug_ext_name, e_count * 8)
      e_count += 1
   } else {
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] ext VK_EXT_debug_utils unavailable") }
   }
   if portability_enum_ok {
      mut portability_ext_name = _renderer_alloc(48) strcpy(portability_ext_name, "VK_KHR_portability_enumeration")
      store64_h(all_ext_ptrs, portability_ext_name, e_count * 8)
      e_count += 1
   }
   if properties2_ok {
      mut properties2_ext_name = _renderer_alloc(56) strcpy(properties2_ext_name, "VK_KHR_get_physical_device_properties2")
      store64_h(all_ext_ptrs, properties2_ext_name, e_count * 8)
      e_count += 1
   }
   mut layer_ptrs = 0
   mut layer_count = 0
   if _vk_validation_enabled() {
      mut lc_vptr = _renderer_alloc(4)
      store32(lc_vptr, 0, 0)
      if enumerate_instance_layer_properties(lc_vptr, 0) == 0 {
         def lc_v = load32(lc_vptr, 0)
         if lc_v > 0 {
            mut lprops_v = _renderer_alloc(lc_v * 520)
            if enumerate_instance_layer_properties(lc_vptr, lprops_v) == 0 {
               mut found_val = false
               mut jv = 0
               while jv < lc_v && !found_val {
                  def lname = text.cstr_to_str(lprops_v + jv * 520)
                  if lname && eq(lname, "VK_LAYER_KHRONOS_validation") { found_val = true }
                  jv += 1
               }
               if found_val {
                  mut val_name = _renderer_alloc(32)
                  strcpy(val_name, "VK_LAYER_KHRONOS_validation")
                  mut new_lptrs = _renderer_alloc((layer_count + 1) * 8)
                  mut ci = 0
                  while ci < layer_count {
                     store64_h(new_lptrs, load64_h(layer_ptrs, ci * 8), ci * 8)
                     ci += 1
                  }
                  store64_h(new_lptrs, val_name, layer_count * 8)
                  if layer_ptrs { free(layer_ptrs) }
                  layer_ptrs = new_lptrs
                  layer_count += 1
                  ui_profile.print_text("[gfx:vulkan] validation layer ENABLED(NY_VK_VALIDATION=1) — stderr for VK errors")
               } else {
                  ui_profile.print_text("[gfx:vulkan] NY_VK_VALIDATION=1 but VK_LAYER_KHRONOS_validation not installed — install vulkan-validation-layers")
               }
            }
            free(lprops_v)
         }
      }
      free(lc_vptr)
   }
   mut instance = 0
   mut tried_compat_retry = false
   mut last_res_code = 0
   mut api_versions = [0x00403000, 0x00402000, 0x00401000, 0x00400000]
   mut v_i = 0
   def api_versions_n = api_versions.len
   while v_i < api_versions_n {
      def api_version = api_versions.get(v_i)
      mut app_info = _renderer_alloc(48)
      store32(app_info, VK_STRUCTURE_TYPE_APPLICATION_INFO, 0)
      store64_h(app_info, 0, 8)
      store64_h(app_info, 0, 16)
      store32(app_info, 1, 24)
      store64_h(app_info, 0, 32)
      store32(app_info, 1, 40)
      store32(app_info, api_version, 44)
      mut create_info = _renderer_alloc(64)
      store32(create_info, VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, 0)
      store32(create_info, portability_enum_ok ? 1 : 0, 16)
      mut validation_features = 0
      mut disabled_validation_features = 0
      if vk_state._debug_gfx_enabled && layer_count > 0 {
         disabled_validation_features = _renderer_alloc(4)
         store32(disabled_validation_features, 0, 0)
         validation_features = _renderer_alloc(48)
         memset(validation_features, 0, 48)
         store32(validation_features, 1000247000, 0)
         store32(validation_features, 1, 32)
         store64_h(validation_features, disabled_validation_features, 40)
         store64_h(create_info, validation_features, 8)
      }
      store64_h(create_info, app_info, 24)
      store32(create_info, layer_count, 32)
      store64_h(create_info, layer_ptrs, 40)
      store32(create_info, e_count, 48)
      store64_h(create_info, all_ext_ptrs, 56)
      mut inst_ptr = _renderer_alloc(8)
      store32(inst_ptr, 0, 0) store32(inst_ptr, 0, 4)
      def res_tagged = vk_create_instance(create_info, 0, inst_ptr)
      def res_code = vk_result_code(res_tagged)
      def inst_after = load64(inst_ptr, 0)
      if res_code == 0 && inst_after != 0 {
         instance = inst_after
         free(inst_ptr)
         if validation_features { free(validation_features) }
         if disabled_validation_features { free(disabled_validation_features) }
         free(create_info, app_info)
         if instance {
            if vk_state._debug_gfx_enabled && tried_compat_retry { ui_profile.print_text("[gfx:vulkan] instance api_compat_fallback=true") }
            _instance = instance
            _mesh_instance_api=int(api_version)
            if vk_state._debug_gfx_enabled {
               def rawp = _renderer_alloc(8)
               store64(rawp, _instance, 0)
               ui_profile.print_text("[gfx:vulkan] instance raw_dec=" + to_str(load64(rawp, 0)))
               free(rawp)
               _dbg_handle("instance", _instance)
            }
            return true
         }
         ui_profile.print_text("[gfx:vulkan] create_instance returned null instance")
         return false
      }
      free(inst_ptr)
      if validation_features { free(validation_features) }
      if disabled_validation_features { free(disabled_validation_features) }
      free(create_info, app_info)
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] create_instance failed code=" + to_str(res_code) + " api=0x" + text.to_hex(api_version)) }
      last_res_code = res_code
      if res_code != -9 { return false }
      tried_compat_retry = true
      v_i += 1
   }
   if vk_state._debug_gfx_enabled && last_res_code == -9 { ui_profile.print_text("[gfx:vulkan] no compatible Vulkan ICD driver") }
   false
}

fn _create_surface(any win) bool {
   def no_surface_env = common.env_lower("NY_UI_BACKEND") == "none" || common.env_truthy("NY_UI_REAL_HEADLESS_SIM") || common.env_truthy("NY_UI_HEADLESS_SIM")
   if !win || no_surface_env || lib_uiw.backend() == "none" {
      if !_allow_headless_surface() {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] headless surface disabled no_window=true") }
         return false
      }
      _surface = _renderer_alloc(8)
      memset(_surface, 0, 8)
      store64(_surface, 0x8000000000, 0)
      _surface_handle = 0x8000000000
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] headless surface sentinel installed") }
      return true
   }
   if !win { return false }
   _surface = _renderer_alloc(8)
   store64(_surface, 0, 0)
   def res = native.create_surface(_instance, win, 0, _surface)
   if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] native.create_surface res=" + to_str(res) + " raw=0x" + text.to_hex(int(load64(_surface, 0)))) }
   if res != 0 {
      ui_profile.print_text("[gfx:vulkan] create_surface failed res=" + to_str(res))
      free(_surface)
      _surface = 0
      return false
   }
   def raw_surface = load64_h(_surface, 0)
   if raw_surface == 0 || raw_surface == 0x8000000000 {
      ui_profile.print_text("[gfx:vulkan] create_surface returned invalid handle=0x" + text.to_hex(int(raw_surface)))
      free(_surface)
      _surface = 0
      _surface_handle = 0
      return false
   }
   _surface_handle = load64_h(_surface, 0)
   if vk_state._debug_gfx_enabled { _dbg_handle("surface", _surface_handle) }
   true
}

fn _raw_surface_handle() any {
   if _surface_handle == 0x8000000000 { return _surface_handle }
   if _surface != 0 {
      def raw = load64_h(_surface, 0)
      if raw == 0 || raw == 0x8000000000 { return raw }
      if raw { return raw }
   }
   _surface_handle
}

fn _has_valid_surface() bool {
   def raw = _raw_surface_handle()
   def handle_bits = int(raw)
   if handle_bits == 0 { return false }
   if handle_bits == 0x8000000000 { return false }
   true
}

@inline
fn _has_valid_surface_fast() bool { _surface_handle != 0 && _surface_handle != 0x8000000000 }

;; The selected adapter's deviceName and its largest device-local heap
;; in MB, for the stats overlay.
mut str _device_label = ""
mut int _device_vram_mb = 0

;; VkPhysicalDeviceType of the adapter: 1 integrated, 2 discrete, 3 virtual, 4 CPU.
mut int _device_type = 0

@inline
fn _pick_physical_device() bool {
   mut c_ptr = _renderer_alloc(4)
   store32(c_ptr, 0, 0)
   mut pd_res = enumerate_physical_devices(_instance, c_ptr, 0)
   if pd_res != 0 {
      ui_profile.print_text("[gfx:vulkan] vkEnumeratePhysicalDevices(count) failed code=" + to_str(pd_res))
      free(c_ptr)
      return false
   }
   def count = load32(c_ptr, 0)
   if count == 0 {
      ui_profile.print_text("[gfx:vulkan] vkEnumeratePhysicalDevices(count)=0")
      free(c_ptr)
      return false
   }
   mut p_ptr = _renderer_alloc(count * 8)
   pd_res = enumerate_physical_devices(_instance, c_ptr, p_ptr)
   if pd_res != 0 {
      ui_profile.print_text("[gfx:vulkan] vkEnumeratePhysicalDevices(devices) failed code=" + to_str(pd_res) + " count=" + to_str(count))
      free(c_ptr, p_ptr)
      return false
   }
   ;; The second enumeration can return fewer devices than the initial query.
   def int available = min(count, load32(c_ptr, 0))
   free(c_ptr)
   if available <= 0 { free(p_ptr) return false }
   def ptr props = _renderer_alloc(1024)
   mut best_dev = load64(p_ptr, 0)
   mut best_score = -1
   mut di = 0
   while di < available {
      def cand = load64(p_ptr, di * 8)
      get_physical_device_properties(cand, props)
      def dtype = load32(props, 16)
      mut score = 1
      if dtype == 2 { score = 4 }
      elif dtype == 1 { score = 3 }
      elif dtype == 3 { score = 2 }
      elif dtype == 4 { score = 0 }
      if score > best_score {
         best_score = score
         best_dev = cand
      }
      di += 1
   }
   _physical_device = best_dev
   get_physical_device_properties(_physical_device, props)
   _device_type = load32(props, 16)
   ;; VkPhysicalDeviceProperties::limits, verified against the 64-bit ABI:
   ;; maxStorageBufferRange=324, maxDrawIndirectCount=560,
   ;; minStorageBufferOffsetAlignment=624. Descriptor offsets are per slot.
   _mdi_draw_limit = load32_h(props, 560)
   def int mdi_range = int(_MDI_PART_CAP) * int(_MDI_PART_RECORD)
   def int mdi_align = load64_h(props, 624)
   _mdi_storage_supported = mdi_align > 0 && mdi_range % mdi_align == 0 &&
   mdi_range <= load32_h(props, 324)
   ;; deviceName is an inline UTF-8 array, not a string literal. Read
   ;; only the selected adapter and keep the scan inside its 256 bytes.
   ;; Kept for the stats overlay (frame_stats "device").
   mut name = text.Builder(256)
   mut i = 0
   while i < 256 {
      def byte = load8(props, 20 + i) & 255
      if byte == 0 { break }
      name = text.builder_append_byte(name, byte)
      i += 1
   }
   _device_label = text.builder_to_str(name)
   text.builder_free(name)
   ;; VkPhysicalDeviceMemoryProperties: memoryHeapCount at 260, then
   ;; 16-byte VkMemoryHeap {size u64, flags u32} from 264 (520 bytes).
   def heaps = _renderer_alloc(520)
   memset(heaps, 0, 520)
   get_physical_device_memory_properties(_physical_device, heaps)
   mut int heap_i = 0
   mut int vram = 0
   def int heap_n = load32_h(heaps, 260)
   while heap_i < heap_n && heap_i < 16 {
      def int heap_size = load64_h(heaps, 264 + heap_i * 16)
      if (load32_h(heaps, 272 + heap_i * 16) & 1) != 0 && heap_size > vram { vram = heap_size }
      heap_i += 1
   }
   _device_vram_mb = vram / 1048576
   free(heaps)
   if vk_state._debug_gfx_enabled {
      def device_name = _device_label
      def rawp = _renderer_alloc(8)
      store64(rawp, _physical_device, 0)
      ui_profile.print_text("[gfx:vulkan] physical raw_dec=" + to_str(load64(rawp, 0)))
      free(rawp)
      ui_profile.print_text("[gfx:vulkan] gpu=" + to_str(device_name))
      _dbg_handle("physical", _physical_device)
   }
   free(p_ptr, props)
   true
}

fn _physical_device_bda_supported() bool {
   if !_physical_device || common.env_truthy("NY_VK_BDA_OFF") { return false }
   def features2 = _renderer_alloc(256)
   def bda = _renderer_alloc(32)
   memset(features2, 0, 256)
   memset(bda, 0, 32)
   store32(features2, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, 0)
   store32(bda, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_BUFFER_DEVICE_ADDRESS_FEATURES, 0)
   store64_h(features2, bda, 8)
   get_physical_device_features2(_physical_device, features2)
   def ok = load32(bda, 16) != 0
   free(features2, bda)
   ok
}

fn _create_logical_device() bool {
   mut count_ptr = _renderer_alloc(4)
   store32(count_ptr, 0, 0)
   get_physical_device_queue_family_properties(_physical_device, count_ptr, 0)
   def count = load32(count_ptr, 0)
   if count == 0 { return false }
   def prop_stride = 24
   mut props = _renderer_alloc(count * prop_stride)
   get_physical_device_queue_family_properties(_physical_device, count_ptr, props)
   mut graphics_family = -1
   mut present_family = -1
   mut support_ptr = _renderer_alloc(4)
   mut i = 0
   while i < count {
      def flags = load32(props, i * prop_stride)
      mut present_supported = true
      if _has_valid_surface() {
         def surf = _raw_surface_handle()
         store32(support_ptr, 0, 0)
         def ps = get_physical_device_surface_support_khr(_instance, _physical_device, i, surf, support_ptr)
         present_supported = (ps == 0) && (load32(support_ptr, 0) != 0)
         if present_supported && present_family == -1 { present_family = i }
      }
      if (flags & 1) != 0 {
         if graphics_family == -1 { graphics_family = i }
         if present_supported {
            graphics_family = i
            if present_family == -1 { present_family = i }
            break
         }
      }
      i += 1
   }
   if !_has_valid_surface() && present_family == -1 { present_family = graphics_family }
   if graphics_family == -1 { return false }
   if present_family == -1 {
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] no present-capable queue family for surface") }
      return false
   }
   _queue_compute = (load32(props, graphics_family * prop_stride) & 2) != 0
   _graphics_family_index = graphics_family
   _present_family_index = present_family
   def priorities=_renderer_alloc(12)
   def queue_create_info=_renderer_alloc(160)
   mut list queue_plan=async_compute.plan_queues(props,count,graphics_family,present_family,priorities,queue_create_info,
      common.env_toggle("NY_VK_ASYNC_COMPUTE",true),!common.env_truthy("NY_VK_ASYNC_COMPUTE_OFF"),!common.env_truthy("NY_VK_ASYNC_TRANSFER_OFF"))
   def int queue_info_count=queue_plan[0]
   mut res = -1
   mut dev_ptr = _renderer_alloc(8)
   mut ext1 = _renderer_alloc(32)
   strcpy(ext1, "VK_KHR_swapchain")
   mut ext2, ext3 = _renderer_alloc(40), _renderer_alloc(40)
   strcpy(ext2, "VK_EXT_descriptor_indexing")
   strcpy(ext3, "VK_KHR_maintenance3")
   mut ext_ptrs = _renderer_alloc(40)
   mut create_info = _renderer_alloc(72)
   mut dev_features = _renderer_alloc(232)
   mut di_feat = _renderer_alloc(104)
   mut supported_features2 = _renderer_alloc(256)
   mut supported_di_feat = _renderer_alloc(104)
   mut bda_feat = 0
   memset(supported_features2, 0, 256)
   memset(supported_di_feat, 0, 104)
   store32(supported_features2, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, 0)
   store32(supported_di_feat, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DESCRIPTOR_INDEXING_FEATURES, 0)
   store64_h(supported_features2, supported_di_feat, 8)
   get_physical_device_features2(_physical_device, supported_features2)
   def supported_core = supported_features2 + 16
   def bindless_feature_supported =
   load32(supported_di_feat, 32) != 0 &&
   load32(supported_di_feat, 60) != 0 &&
   load32(supported_di_feat, 80) != 0 &&
   load32(supported_di_feat, 84) != 0 &&
   load32(supported_di_feat, 92) != 0
   def enable_bindless_features = bindless_feature_supported && !common.env_truthy("NY_VK_BINDLESS_OFF")
   mut int mesh_limit=enable_bindless_features ? mesh_tasks.probe(_physical_device,_mesh_instance_api) : 0
   def mesh_ext=mesh_limit>0 ? _renderer_alloc(24) : 0
   def mesh_feat=mesh_limit>0 ? _renderer_alloc(40) : 0
   defer { if mesh_ext { free(mesh_ext) } if mesh_feat { free(mesh_feat) } }
   def want_bda = _physical_device_bda_supported()
   if want_bda { bda_feat = _renderer_alloc(32) }
   ;; VK_KHR_swapchain requires the VK_KHR_surface instance extension, which
   ;; headless (offscreen) devices do not enable; they never create one.
   def want_swapchain_ext = _has_valid_surface()
   mut ext_count = 0
   if want_swapchain_ext {
      store64_h(ext_ptrs, ext1, 0)
      ext_count = 1
   }
   if enable_bindless_features {
      store64_h(ext_ptrs, ext2, ext_count * 8)
      store64_h(ext_ptrs, ext3, (ext_count + 1) * 8)
      ext_count += 2
   }
   mut str timestamp_ext=async_compute.timestamp_extension(_physical_device)
   def ptr timestamp_name=timestamp_ext.len>0 ? _renderer_alloc(40) : 0
   defer { if timestamp_name { free(timestamp_name) } }
   if timestamp_name {
      strcpy(timestamp_name,timestamp_ext)
      store64_h(ext_ptrs,timestamp_name,ext_count*8)
      ext_count+=1
   }
   if mesh_limit>0 {
      strcpy(mesh_ext,"VK_EXT_mesh_shader")
      store64_h(ext_ptrs,mesh_ext,ext_count*8)
      ext_count+=1
   }
   memset(create_info, 0, 72)
   store32(create_info, VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, 0)
   store32(create_info, 0, 8) store32(create_info, 0, 12)
   store32(create_info, 0, 16)
   store32(create_info, queue_info_count, 20)
   store64_h(create_info, queue_create_info, 24)
   store32(create_info, 0, 32)
   store32(create_info, 0, 40) store32(create_info, 0, 44)
   store32(create_info, ext_count, 48)
   store64_h(create_info, ext_ptrs, 56)
   store32(create_info, 0, 64) store32(create_info, 0, 68)
   memset(dev_features, 0, 232)
   if load32(supported_core, 36) != 0 { store32(dev_features, 1, 36) }
   if load32(supported_core, 40) != 0 { store32(dev_features, 1, 40) }
   _multi_draw_indirect = load32(supported_core, 36) != 0
   _mdi_device_supported = load32(supported_core, 36) != 0 && load32(supported_core, 40) != 0 &&
   _mdi_draw_limit > 0 && _mdi_storage_supported
   if load32(supported_core, 52) != 0 { store32(dev_features, 1, 52) }
   if load32(supported_core, 60) != 0 { store32(dev_features, 1, 60) }
   ;; VkPhysicalDeviceFeatures.textureCompressionBC (feature 22).
   if load32(supported_core, 88) != 0 { store32(dev_features, 1, 88) }
   if load32(supported_core, 136) != 0 { store32(dev_features, 1, 136) }
   if load32(supported_core, 156) != 0 { store32(dev_features, 1, 156) }
   if load32(supported_core, 160) != 0 { store32(dev_features, 1, 160) }
   store64_h(create_info, dev_features, 64)
   memset(di_feat, 0, 104)
   store32(di_feat, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DESCRIPTOR_INDEXING_FEATURES, 0)
   if enable_bindless_features {
      store32(di_feat, 1, 32)
      store32(di_feat, 1, 60)
      store32(di_feat, 1, 80)
      store32(di_feat, 1, 84)
      store32(di_feat, 1, 92)
   }
   if bda_feat && enable_bindless_features {
      memset(bda_feat, 0, 32)
      store32(bda_feat, VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_BUFFER_DEVICE_ADDRESS_FEATURES, 0)
      store32(bda_feat, 1, 16)
      store64_h(di_feat, bda_feat, 8)
   }
   if enable_bindless_features { store64_h(create_info, di_feat, 8) }
   elif vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] descriptor indexing unavailable; creating basic swapchain device") }
   if mesh_limit>0 {
      store32(mesh_feat,1000328000,0)
      store64_h(mesh_feat,di_feat,8)
      store32(mesh_feat,1,16) store32(mesh_feat,1,20)
      store64_h(create_info,mesh_feat,8)
   }
   store32(dev_ptr, 0, 0) store32(dev_ptr, 0, 4)
   _bda_enabled = false
   res = create_device(_physical_device, create_info, 0, dev_ptr)
   if res!=0 && mesh_limit>0 {
      ;; The extension is optional. Retry with the unchanged indexed feature
      ;; chain, preserving BDA/BCn and descriptor indexing negotiation.
      mesh_limit=0
      ext_count-=1
      store32(create_info,ext_count,48)
      store64_h(create_info,di_feat,8)
      store64_h(dev_ptr,0,0)
      res=create_device(_physical_device,create_info,0,dev_ptr)
   }
   if res != 0 && bda_feat {
      if vk_state._debug_gfx_enabled { ui_profile.print_text(f"[gfx:vulkan] BDA create_device failed code={res}; retrying without BDA") }
      store64_h(di_feat, 0, 8)
      store32(dev_ptr, 0, 0) store32(dev_ptr, 0, 4)
      res = create_device(_physical_device, create_info, 0, dev_ptr)
   } elif res == 0 && bda_feat && enable_bindless_features {
      _bda_enabled = true
   }
   if res!=0 && timestamp_ext.len>0 {
      timestamp_ext=""
      ext_count-=1
      store32(create_info,ext_count,48)
      store64_h(dev_ptr,0,0)
      res=create_device(_physical_device,create_info,0,dev_ptr)
   }
   if res!=0 && (queue_plan[1]>=0 || queue_plan[5]>=0) {
      queue_plan=async_compute.plan_queues(props,count,graphics_family,present_family,priorities,queue_create_info,false)
      store32(create_info,queue_plan[0],20)
      store64_h(dev_ptr,0,0)
      res=create_device(_physical_device,create_info,0,dev_ptr)
   }
   if res != 0 {
      if vk_state._debug_gfx_enabled { ui_profile.print_text(f"[gfx:vulkan] bindless create_device failed code={res}") }
      return false
   }
   _bindless_enabled = enable_bindless_features
   _device = load64(dev_ptr, 0)
   init_pipeline_cache(_device)
   mesh_tasks.enable(mesh_limit)
   if vk_state._debug_gfx_enabled { _dbg_handle("device", _device) }
   mut q_ptr = _renderer_alloc(8)
   store32(q_ptr, 0, 0) store32(q_ptr, 0, 4)
   get_device_queue(_device, graphics_family, 0, q_ptr)
   _graphics_queue = load64(q_ptr, 0)
   _=async_compute.init(queue_plan,_physical_device,_frames_in_flight(),timestamp_ext.len>0)
   if vk_state._debug_gfx_enabled { _dbg_handle("queue", _graphics_queue) }
   if present_family == graphics_family { _present_queue = _graphics_queue } else {
      store32(q_ptr, 0, 0) store32(q_ptr, 0, 4)
      get_device_queue(_device, present_family, 0, q_ptr)
      _present_queue = load64(q_ptr, 0)
   }
   true
}

fn _choose_surface_format() list {
   mut count_ptr = _renderer_alloc(4)
   store32(count_ptr, 0, 0)
   def surf = _raw_surface_handle()
   if surf == 0 || surf == 0x8000000000 { return [VK_FORMAT_B8G8R8A8_UNORM, VK_COLOR_SPACE_SRGB_NONLINEAR_KHR] }
   mut rc = get_physical_device_surface_formats_khr(_instance, _physical_device, surf, count_ptr, 0)
   if rc != 0 { return [VK_FORMAT_B8G8R8A8_UNORM, VK_COLOR_SPACE_SRGB_NONLINEAR_KHR] }
   def count = load32(count_ptr, 0)
   if count <= 0 { return [VK_FORMAT_B8G8R8A8_UNORM, VK_COLOR_SPACE_SRGB_NONLINEAR_KHR] }
   def stride = 8
   mut formats_ptr = _renderer_alloc(count * stride)
   rc = get_physical_device_surface_formats_khr(_instance, _physical_device, surf, count_ptr, formats_ptr)
   if rc != 0 { return [VK_FORMAT_B8G8R8A8_UNORM, VK_COLOR_SPACE_SRGB_NONLINEAR_KHR] }
   mut chosen_format = load32(formats_ptr, 0)
   mut chosen_space = load32(formats_ptr, 4)
   mut i = 0
   while i < count {
      def off = i * stride
      def fmt = load32(formats_ptr, off)
      def cs = load32(formats_ptr, off + 4)
      if fmt == VK_FORMAT_B8G8R8A8_UNORM && cs == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR {
         chosen_format = fmt
         chosen_space = cs
         break
      }
      if fmt == 37 && cs == VK_COLOR_SPACE_SRGB_NONLINEAR_KHR {
         chosen_format = fmt
         chosen_space = cs
      } elif fmt == 44 {
         chosen_format = fmt
         chosen_space = cs
      } elif fmt == 37 {
         chosen_format = fmt
         chosen_space = cs
      }
      i += 1
   }
   [chosen_format, chosen_space]
}

fn _choose_composite_alpha(int supported_flags, bool transparent=false) int {
   if transparent {
      if band(supported_flags, 2) { return 2 }
      if band(supported_flags, 4) { return 4 }
      if band(supported_flags, 8) { return 8 }
      if band(supported_flags, 1) { return 1 }
      return 1
   }
   if band(supported_flags, 1) { return 1 }
   if band(supported_flags, 2) { return 2 }
   if band(supported_flags, 4) { return 4 }
   if band(supported_flags, 8) { return 8 }
   1
}

fn _choose_present_mode() int {
   mut count_ptr = _renderer_alloc(4)
   def surf = _raw_surface_handle()
   if surf == 0 || surf == 0x8000000000 { return VK_PRESENT_MODE_FIFO_KHR }
   get_physical_device_surface_present_modes_khr(_instance, _physical_device, surf, count_ptr, 0)
   def count = load32(count_ptr, 0)
   mut modes_ptr = _renderer_alloc(count * 4)
   get_physical_device_surface_present_modes_khr(_instance, _physical_device, surf, count_ptr, modes_ptr)
   mut mailbox_supported = false
   mut immediate_supported = false
   mut i = 0
   while i < count {
      def mode = load32(modes_ptr, i * 4)
      if mode == VK_PRESENT_MODE_MAILBOX_KHR { mailbox_supported = true }
      if mode == VK_PRESENT_MODE_IMMEDIATE_KHR { immediate_supported = true }
      i += 1
   }
   free(count_ptr, modes_ptr)
   def forced = common.env_lower("NY_VK_PRESENT_MODE")
   if forced.len > 0 {
      if forced == "fifo" { return VK_PRESENT_MODE_FIFO_KHR }
      if forced == "mailbox" && mailbox_supported { return VK_PRESENT_MODE_MAILBOX_KHR }
      if forced == "immediate" && immediate_supported { return VK_PRESENT_MODE_IMMEDIATE_KHR }
   }
   if _cfg_present_policy == "immediate" || _cfg_present_policy == "unlimited" {
      if immediate_supported { return VK_PRESENT_MODE_IMMEDIATE_KHR }
      if mailbox_supported { return VK_PRESENT_MODE_MAILBOX_KHR }
      return VK_PRESENT_MODE_FIFO_KHR
   }
   if lib_uiw.backend() == "wayland" {
      ;; FIFO blocks inside vkQueuePresentKHR until the compositor sends a
      ;; frame callback. After a burst of client resizes a compositor can stop
      ;; sending them, and the application froze in the driver (a headless
      ;; Weston stress hung on every run). When uncapped (!vsync), prefer
      ;; IMMEDIATE; otherwise MAILBOX is tear-free and never blocks.
      if !_cfg_vsync && immediate_supported { return VK_PRESENT_MODE_IMMEDIATE_KHR }
      if mailbox_supported { return VK_PRESENT_MODE_MAILBOX_KHR }
      return VK_PRESENT_MODE_FIFO_KHR
   }
   if lib_uiw.backend() == "win32" {
      if mailbox_supported { return VK_PRESENT_MODE_MAILBOX_KHR }
      if immediate_supported { return VK_PRESENT_MODE_IMMEDIATE_KHR }
      return VK_PRESENT_MODE_FIFO_KHR
   }
   if common.env_truthy("NYTRIX_FAST") {
      if immediate_supported { return VK_PRESENT_MODE_IMMEDIATE_KHR }
      if mailbox_supported { return VK_PRESENT_MODE_MAILBOX_KHR }
      return VK_PRESENT_MODE_FIFO_KHR
   }
   if _cfg_vsync { return VK_PRESENT_MODE_FIFO_KHR } else {
      if mailbox_supported { return VK_PRESENT_MODE_MAILBOX_KHR }
      if immediate_supported { return VK_PRESENT_MODE_IMMEDIATE_KHR }
      return VK_PRESENT_MODE_FIFO_KHR
   }
}

mut list _headless_memory = []

;; A surface owns its swapchain images. The headless path allocates them
;; itself and must release each pair after its framebuffer and view.
fn _release_headless_images() {
   mut i = 0
   while i < _headless_memory.len {
      destroy_image(_device, _swapchain_images.get(i), 0)
      free_memory(_device, _headless_memory.get(i), 0)
      i += 1
   }
   _headless_memory = []
}

fn _create_headless_image(int w, int h) any {
   def scratch = _renderer_alloc(184)
   defer { free(scratch) }
   def img_ci = scratch
   store32(img_ci, VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, 0)
   store32(img_ci, 1, 20)
   store32(img_ci, 37, 24)
   store32(img_ci, w, 28)
   store32(img_ci, h, 32)
   store32(img_ci, 1, 36)
   store32(img_ci, 1, 40)
   store32(img_ci, 1, 44)
   store32(img_ci, 1, 48)
   store32(img_ci, 0, 52)
   store32(img_ci,
      VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT,
      56)
   store32(img_ci, 0, 60)
   store32(img_ci, 0, 80)
   def p = scratch + 88
   if create_image(_device, img_ci, 0, p) != 0 { return 0 }
   def img = load64_h(p, 0)
   if img == 0 { return 0 }
   def req = scratch + 96
   get_image_memory_requirements(_device, img, req)
   def mem_type = _find_memory_type(load32(req, 16), VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
   def ai = scratch + 120
   store32(ai, VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, 0)
   store64_h(ai, load64_h(req, 0), 16)
   store32(ai, mem_type, 24)
   if mem_type < 0 || allocate_memory(_device, ai, 0, p) != 0 {
      destroy_image(_device, img, 0)
      return 0
   }
   def mem = load64_h(p, 0)
   if mem == 0 || bind_image_memory(_device, img, mem, 0) != 0 {
      destroy_image(_device, img, 0)
      if mem { free_memory(_device, mem, 0) }
      return 0
   }
   _headless_memory = _headless_memory.append(mem)
   img
}

fn _create_swapchain_with_old(any win, any old_sc) bool {
   _vk_stage("swapchain.with_old")
   _old_swapchain_hint = old_sc
   def ok = _create_swapchain(win)
   _old_swapchain_hint = 0
   ok
}

fn _surface_caps_need_windows_retry(any win, int cur_w, int cur_h, int min_w, int min_h, int max_w, int max_h) bool {
   #windows {
      if !win { return false }
      if cur_w == 0xFFFFFFFF && cur_h == 0xFFFFFFFF { return false }
      if cur_w <= 1 || cur_h <= 1 { return true }
      if min_w <= 1 || min_h <= 1 { return true }
      if max_w <= 1 || max_h <= 1 { return true }
      if cur_w > 32768 || cur_h > 32768 { return true }
   }
   #endif
   false
}

fn _surface_extent_usable(int w, int h) bool {
   if w <= 1 || h <= 1 { return false }
   #windows {
      if w > 32768 || h > 32768 { return false }
   }
   #endif
   true
}

fn _surface_bound_usable(int w, int h) bool {
   if w <= 1 || h <= 1 { return false }
   #windows {
      if w > 32768 || h > 32768 { return false }
   }
   #endif
   true
}

fn _swapchain_create_retry_limit() int {
   #windows { return 8 }
   #else { return 1 }
   #endif
}

fn _settle_window_for_swapchain(any win, int attempt) any {
   #windows {
      if win { lib_uiw.show(win) }
      lib_uiw.poll_events()
      msleep(16 + attempt * 8)
   }
   #endif
   0
}

fn _window_swapchain_extent(any win, int fallback_w, int fallback_h) list {
   mut w, h = fallback_w, fallback_h
   if win && is_dict(win) {
      w = int(win.get("w", w))
      h = int(win.get("h", h))
   }
   if win {
      def fb = lib_uiw.get_framebuffer_size(win)
      if is_list(fb) && fb.len >= 2 {
         def fw, fh = int(fb.get(0, 0)), int(fb.get(1, 0))
         if fw > 1 && fh > 1 { return [fw, fh] }
      }
      def sz = lib_uiw.size(win)
      if is_list(sz) && sz.len >= 2 {
         def sw, sh = int(sz.get(0, 0)), int(sz.get(1, 0))
         if sw > 1 && sh > 1 { return [sw, sh] }
      }
   }
   if w <= 1 { w = fallback_w }
   if h <= 1 { h = fallback_h }
   [w, h]
}

fn _vk_create_headless_swapchain(any win) bool {
   _vk_stage("swapchain.headless")
   if !_allow_headless_surface() {
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] headless swapchain disabled no_surface=true") }
      return false
   }
   _swapchain_extent_w, _swapchain_extent_h = 400, 300
   if win { _swapchain_extent_w, _swapchain_extent_h = win.get("w", 400), win.get("h", 300) }
   _swapchain_format = 37
   def img_cnt = _frames_in_flight()
   _swapchain_image_count = img_cnt
   _swapchain_images = []
   mut i = 0
   while i < img_cnt {
      def img = _create_headless_image(_swapchain_extent_w, _swapchain_extent_h)
      if img == 0 {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] headless image creation failed index=" + to_str(i)) }
         _release_headless_images()
         _swapchain_images = []
         _swapchain_image_count = 0
         return false
      }
      _swapchain_images = _swapchain_images.append(img)
      i += 1
   }
   _swapchain = _headless_swapchain_sentinel()
   true
}

fn _create_swapchain(any win) bool {
   _vk_stage("swapchain.enter")
   if !_has_valid_surface() {
      return _vk_create_headless_swapchain(win)
   }
   _vk_stage("swapchain.caps")
   mut caps = _renderer_alloc(128)
   def surf = _raw_surface_handle()
   if surf == 0 || surf == 0x8000000000 {
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] invalid surface handle before swapchain creation") }
      return false
   }
   mut caps_res = 0
   mut caps_attempt = 0
   mut cur_w, cur_h = 0, 0
   mut min_w, min_h = 0, 0
   mut max_w, max_h = 0, 0
   while true {
      caps_res = get_physical_device_surface_capabilities_khr(_instance, _physical_device, surf, caps)
      if caps_res != 0 {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] get_surface_capabilities failed code=" + to_str(caps_res)) }
         return false
      }
      cur_w, cur_h = load32(caps, 8), load32(caps, 12)
      min_w, min_h = load32(caps, 16), load32(caps, 20)
      max_w, max_h = load32(caps, 24), load32(caps, 28)
      if !_surface_caps_need_windows_retry(win, cur_w, cur_h, min_w, min_h, max_w, max_h) { break }
      caps_attempt += 1
      if caps_attempt >= 20 { break }
      if caps_attempt == 1 { lib_uiw.show(win) }
      lib_uiw.poll_events()
      msleep(16)
   }
   ;; On Wayland the surface has no extent of its own, so a recreate must never
   ;; drop to the default: prefer the size the app reported, then the last one.
   def fallback_w = _pending_resize_w > 0 ? _pending_resize_w : (_swapchain_extent_w > 0 ? _swapchain_extent_w : 400)
   def fallback_h = _pending_resize_h > 0 ? _pending_resize_h : (_swapchain_extent_h > 0 ? _swapchain_extent_h : 300)
   def req_extent = _window_swapchain_extent(win, int(fallback_w), int(fallback_h))
   if vk_state._debug_gfx_enabled {
      ui_profile.print_text("[gfx:vulkan] extent lookup raw=" + to_str(win) + " ref=" + to_str(vk_state.window_ref()) + " is_dict=" + to_str(is_dict(win)) + " fb=" + to_str(lib_uiw.get_framebuffer_size(win)) +
         " size=" + to_str(lib_uiw.size(win)) + " pending=" + to_str(_pending_resize_w) + "x" + to_str(_pending_resize_h) + " req=" + to_str(req_extent))
   }
   mut req_w, req_h = int(req_extent.get(0, fallback_w)), int(req_extent.get(1, fallback_h))
   mut w, h = req_w, req_h
   if cur_w != 0xFFFFFFFF && cur_h != 0xFFFFFFFF && _surface_extent_usable(cur_w, cur_h) {
      w, h = cur_w, cur_h
   } else {
      if _surface_bound_usable(min_w, min_h) {
         if w < min_w { w = min_w }
         if h < min_h { h = min_h }
      }
      if _surface_bound_usable(max_w, max_h) {
         if w > max_w { w = max_w }
         if h > max_h { h = max_h }
      }
   }
   if w <= 1 || h <= 1 {
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] swapchain extent invalid after caps retry cur=" + to_str(cur_w) + "x" + to_str(cur_h) + " min=" + to_str(min_w) + "x" + to_str(min_h) + " max=" + to_str(max_w) + "x" + to_str(max_h) + " choose=" + to_str(w) + "x" + to_str(h)) }
      return false
   }
   _swapchain_extent_w, _swapchain_extent_h = w, h
   mut min_imgs = load32(caps, 0)
   mut max_imgs = load32(caps, 4)
   mut count = min_imgs + 1
   if max_imgs > 0 && count > max_imgs { count = max_imgs }
   def pre_transform = load32(caps, 40)
   def supported_alpha = load32(caps, 44)
   _vk_stage("swapchain.alpha")
   def want_transparent = win && band(int(win.get("flags", 0)), WINDOW_TRANSPARENT)
   def composite_alpha = _choose_composite_alpha(supported_alpha, want_transparent)
   if vk_state._debug_gfx_enabled && want_transparent && composite_alpha == 1 { ui_profile.print_text("[gfx:vulkan] transparent requested alpha_modes=opaque_only") }
   _vk_stage("swapchain.format")
   def sf = _choose_surface_format()
   def sfmt = sf.get(0, VK_FORMAT_B8G8R8A8_UNORM)
   def scol = sf.get(1, VK_COLOR_SPACE_SRGB_NONLINEAR_KHR)
   _vk_stage("swapchain.present_mode")
   def present_mode = _choose_present_mode()
   if vk_state._debug_gfx_enabled {
      ui_profile.print_text("[gfx:vulkan] swapchain caps minImgs=" + to_str(min_imgs) +
         " maxImgs=" + to_str(max_imgs) +
         " cur=" + to_str(cur_w) + "x" + to_str(cur_h) +
         " min=" + to_str(min_w) + "x" + to_str(min_h) +
         " max=" + to_str(max_w) + "x" + to_str(max_h) +
         " choose=" + to_str(w) + "x" + to_str(h) +
         " alphaFlags=" + to_str(supported_alpha) +
         " alpha=" + to_str(composite_alpha) +
         " transform=" + to_str(pre_transform) +
         " fmt=" + to_str(sfmt) +
         " cs=" + to_str(scol) +
         " present=" + to_str(present_mode))
   }
   _vk_stage("swapchain.create_info")
   mut create_info = _renderer_alloc(128)
   store32(create_info, VK_STRUCTURE_TYPE_SWAPCHAIN_CREATE_INFO_KHR, 0)
   store64_h(create_info, surf, 24)
   store32(create_info, count, 32)
   _swapchain_format = sfmt
   store32(create_info, _swapchain_format, 36)
   store32(create_info, scol, 40)
   store32(create_info, w, 44)
   store32(create_info, h, 48)
   store32(create_info, 1, 52)
   store32(create_info, VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT | 2, 56)
   if _graphics_family_index != _present_family_index {
      def qfi = _renderer_alloc(8)
      store32(qfi, _graphics_family_index, 0)
      store32(qfi, _present_family_index, 4)
      store32(create_info, 1, 60)
      store32(create_info, 2, 64)
      store64_h(create_info, qfi, 72)
   } else {
      store32(create_info, VK_SHARING_MODE_EXCLUSIVE, 60)
      store32(create_info, 0, 64)
      store32(create_info, 0, 72)
   }
   store32(create_info, pre_transform, 80)
   store32(create_info, composite_alpha, 84)
   store32(create_info, present_mode, 88)
   store32(create_info, (common.env_truthy("NY_UI_HEADLESS") || common.env_truthy("NYTRIX_AUTO_DUMP")) ? 0 : 1, 92)
   store64_h(create_info, _old_swapchain_hint, 96)
   mut sc_ptr = _renderer_alloc(8)
   store32(sc_ptr, 0, 0)
   store32(sc_ptr, 0, 4)
   _vk_stage("swapchain.create_call")
   mut res = -1
   mut create_attempt = 0
   def retry_limit = _swapchain_create_retry_limit()
   while create_attempt < retry_limit {
      store32(sc_ptr, 0, 0)
      store32(sc_ptr, 0, 4)
      res = create_swapchain_khr(_device, create_info, 0, sc_ptr)
      if res == 0 { break }
      if vk_state._debug_gfx_enabled {
         ui_profile.print_text("[gfx:vulkan] vkCreateSwapchainKHR failed attempt=" +
            to_str(create_attempt + 1) + "/" + to_str(retry_limit) +
            " code=" + to_str(res) +
            " extent=" + to_str(w) + "x" + to_str(h))
      }
      create_attempt += 1
      if create_attempt < retry_limit { _settle_window_for_swapchain(win, create_attempt) }
   }
   if res != 0 {
      ui_profile.print_text("[gfx:vulkan] vkCreateSwapchainKHR failed code=" + to_str(res) +
         " attempts=" + to_str(create_attempt) +
         " extent=" + to_str(w) + "x" + to_str(h) +
         " min=" + to_str(min_w) + "x" + to_str(min_h) +
         " max=" + to_str(max_w) + "x" + to_str(max_h) +
         " present=" + to_str(present_mode))
      return false
   }
   _swapchain = load64_h(sc_ptr, 0)
   if _swapchain == 0 || _swapchain == 0x8000000000 || _swapchain == 0xc000000000 {
      ui_profile.print_text("[gfx:vulkan] invalid swapchain handle=0x" + text.to_hex(int(_swapchain)))
      return false
   }
   if vk_state._debug_gfx_enabled { _dbg_handle("swapchain", _swapchain) }
   _vk_stage("swapchain.images_count")
   mut img_count_ptr = _renderer_alloc(4)
   def rc_img_count = get_swapchain_images_khr(_device, _swapchain, img_count_ptr, 0)
   if rc_img_count != 0 {
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] get_swapchain_images(count) failed code=" + to_str(rc_img_count) + " swapchain=0x" + text.to_hex(int(_swapchain))) }
      return false
   }
   def allocated_count = load32(img_count_ptr, 0)
   if allocated_count < 1 {
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] get_swapchain_images(count) returned 0") }
      free(img_count_ptr)
      return false
   }
   _vk_stage("swapchain.images_list")
   mut img_count_ptr2 = _renderer_alloc(4)
   store32(img_count_ptr2, allocated_count, 0)
   mut img_ptrs_raw = _renderer_alloc(allocated_count * 8)
   def rc_imgs = get_swapchain_images_khr(_device, _swapchain, img_count_ptr2, img_ptrs_raw)
   if rc_imgs != 0 {
      if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] get_swapchain_images(list) failed code=" + to_str(rc_imgs) + " swapchain=0x" + text.to_hex(int(_swapchain))) }
      free(img_count_ptr) free(img_count_ptr2) free(img_ptrs_raw)
      return false
   }
   def returned_count = load32(img_count_ptr2, 0)
   _swapchain_image_count = (returned_count > 0 && returned_count <= allocated_count) ? returned_count : allocated_count
   _swapchain_images = []
   mut i = 0
   while i < _swapchain_image_count {
      def img_h = load64_h(img_ptrs_raw, i * 8)
      if !img_h || img_h == 0 {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] null swapchain image at index=" + to_str(i)) }
         free(img_count_ptr) free(img_count_ptr2) free(img_ptrs_raw)
         return false
      }
      _swapchain_images = _swapchain_images.append(img_h)
      i += 1
   }
   free(img_count_ptr, img_count_ptr2, img_ptrs_raw)
   lib_uiw.surface_buffer_ready(win, w, h)
   true
}

fn _create_swapchain_image_views() bool {
   _swapchain_image_views = []
   mut i = 0
   while i < _swapchain_image_count {
      def image_handle = _swapchain_images.get(i, 0)
      if !_handle_ok(image_handle) {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] invalid swapchain image at index=" + to_str(i)) }
         return false
      }
      mut ci = _renderer_alloc(80)
      store32(ci, VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, 0)
      store32(ci, 0, 8) store32(ci, 0, 12)
      store32(ci, 0, 16)
      store64_h(ci, image_handle, 24)
      store32(ci, 1, 32)
      store32(ci, _swapchain_format, 36)
      store32(ci, VK_IMAGE_ASPECT_COLOR_BIT, 56)
      store32(ci, 0, 60)
      store32(ci, 1, 64)
      store32(ci, 0, 68)
      store32(ci, 1, 72)
      mut view_ptr = _renderer_alloc(8)
      store32(view_ptr, 0, 0) store32(view_ptr, 0, 4)
      def iv_res = create_image_view(_device, ci, 0, view_ptr)
      if iv_res != 0 {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] create_image_view failed code=" + to_str(iv_res) + " index=" + to_str(i)) }
         free(ci) free(view_ptr) return false
      }
      def view_h = load64_h(view_ptr, 0)
      if !_handle_ok(view_h) {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] create_image_view returned null index=" + to_str(i)) }
         free(ci) free(view_ptr) return false
      }
      _swapchain_image_views = _swapchain_image_views.append(view_h)
      free(ci, view_ptr)
      i += 1
   }
   _swapchain_image_views_count = _swapchain_image_views.len
   true
}

fn _destroy_swapchain_objects() any {
   portal_release()
   if _device == 0 { return 0 }
   mut i = 0
   while i < _framebuffers_count {
      def fb = _framebuffers.get(i, 0)
      if fb { destroy_framebuffer(_device, fb, 0) }
      i += 1
   }
   _framebuffers = []
   _framebuffers_count = 0
   _destroy_draw_images_queued()
   _flush_main_deletion_queue()
   i = 0
   while i < _swapchain_image_views_count {
      def iv = _swapchain_image_views.get(i, 0)
      if iv { destroy_image_view(_device, iv, 0) }
      i += 1
   }
   _swapchain_image_views = []
   _swapchain_image_views_count = 0
   _release_headless_images()
   if _swapchain == _headless_swapchain_sentinel() { _swapchain = 0 }
   elif _swapchain != 0 {
      destroy_swapchain_khr(_device, _swapchain, 0)
      _swapchain = 0
   }
   _swapchain_images = []
   _swapchain_image_count = 0
   _image_available_semaphores_count = 0
   _render_finished_semaphores_count = 0
   _in_flight_fences_count = 0
   0
}

fn _recreate_swapchain() bool {
   _vk_stage("recreate.enter")
   if common.env_truthy("NY_RS_TIME") { print("RS " + "recreate.enter t=" + to_str(ticks() / 1000000)) }
   if !vk_state.window_ref() || _device == 0 { return false }
   if device_wait_idle(_device)!=0 { return false }
   _release_geometry_targets(false)
   _pass_width = 0
   _pass_height = 0
   _destroy_sync_objects()
   def old_swapchain = _swapchain
   _swapchain = 0
   mut i = 0
   while i < _framebuffers_count {
      def fb = _framebuffers.get(i, 0)
      if fb { destroy_framebuffer(_device, fb, 0) }
      i += 1
   }
   _framebuffers = []
   _framebuffers_count = 0
   _destroy_draw_images_queued()
   _flush_main_deletion_queue()
   i = 0
   while i < _swapchain_image_views_count {
      def iv = _swapchain_image_views.get(i, 0)
      if iv { destroy_image_view(_device, iv, 0) }
      i += 1
   }
   _swapchain_image_views = []
   _swapchain_image_views_count = 0
   _release_headless_images()
   _swapchain_images = []
   _swapchain_image_count = 0
   _destroy_depth_msaa_resources()
   _vk_stage("recreate.create_swapchain")
   if common.env_truthy("NY_RS_TIME") { print("RS " + "recreate.create_swapchain t=" + to_str(ticks() / 1000000)) }
   def ok = _create_swapchain_with_old(vk_state.window_ref(), old_swapchain)
   if old_swapchain != 0 && old_swapchain != _headless_swapchain_sentinel() { destroy_swapchain_khr(_device, old_swapchain, 0) }
   if !ok { return false }
   if _swapchain == 0 { ui_profile.print_text("[gfx:vulkan] _recreate_swapchain: swapchain null after create") return false }
   if _swapchain_image_count < 1 { ui_profile.print_text("[gfx:vulkan] _recreate_swapchain: zero image count after create") return false }
   if !_create_sync_objects() { return false }
   _vk_stage("recreate.image_views")
   if common.env_truthy("NY_RS_TIME") { print("RS " + "recreate.image_views t=" + to_str(ticks() / 1000000)) }
   if !_create_swapchain_image_views() { return false }
   if _swapchain_image_views_count < 1 { return false }
   _vk_stage("recreate.draw_format")
   if common.env_truthy("NY_RS_TIME") { print("RS " + "recreate.draw_format t=" + to_str(ticks() / 1000000)) }
   if !_prepare_draw_image_format() { return false }
   _vk_stage("recreate.depth")
   if common.env_truthy("NY_RS_TIME") { print("RS " + "recreate.depth t=" + to_str(ticks() / 1000000)) }
   if !_create_depth_resources() { return false }
   ;; Restore the depth-dependent variants at the same idle boundary,
   ;; before rotating the frame slot or recording its first depth capture.
   mesh_tasks.depth_rebuild_idle()
   _vk_stage("recreate.draw_images")
   if common.env_truthy("NY_RS_TIME") { print("RS " + "recreate.draw_images t=" + to_str(ticks() / 1000000)) }
   if !_create_draw_images() { return false }
   _vk_stage("recreate.framebuffers")
   if common.env_truthy("NY_RS_TIME") { print("RS " + "recreate.framebuffers t=" + to_str(ticks() / 1000000)) }
   if !_create_framebuffers() { return false }
   if _framebuffers_count < 1 { return false }
   true
}

fn _create_image_views() bool {
   _swapchain_image_views = []
   mut i = 0
   while i < _swapchain_image_count {
      def image_handle = _swapchain_images.get(i, 0)
      if !_handle_ok(image_handle) {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] invalid swapchain image at index=" + to_str(i)) }
         return false
      }
      mut create_info = _renderer_alloc(80)
      store32(create_info, VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, 0)
      store32(create_info, 0, 8) store32(create_info, 0, 12)
      store32(create_info, 0, 16)
      store64_h(create_info, image_handle, 24)
      store32(create_info, 1, 32)
      store32(create_info, _swapchain_format, 36)
      store32(create_info, VK_IMAGE_ASPECT_COLOR_BIT, 56)
      store32(create_info, 0, 60)
      store32(create_info, 1, 64)
      store32(create_info, 0, 68)
      store32(create_info, 1, 72)
      mut view_ptr = _renderer_alloc(8)
      def iv_res = create_image_view(_device, create_info, 0, view_ptr)
      if iv_res != 0 { return false }
      def view_h = load64_h(view_ptr, 0)
      _swapchain_image_views = _swapchain_image_views.append(view_h)
      free(create_info) free(view_ptr)
      i += 1
   }
   true
}

fn _destroy_draw_images_queued() bool {
   mut i = 0
   while i < _draw_image_views_count {
      def image = _draw_images.get(i, 0)
      def view = _draw_image_views.get(i, 0)
      def memory = _draw_image_memories.get(i, 0)
      if image || memory { _dq_push_main(_DQ_IMAGE_MEMORY, image, memory) }
      if view { _dq_push_main(_DQ_IMAGE_VIEW, view) }
      i += 1
   }
   _draw_images = []
   _draw_image_views = []
   _draw_image_memories = []
   _draw_image_views_count = 0
   _draw_extent_w = 0
   _draw_extent_h = 0
   true
}

fn _create_draw_image_one(int width, int height, int format) any {
   mut img_ci = _renderer_alloc(88)
   memset(img_ci, 0, 88)
   store32(img_ci, VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, 0)
   store32(img_ci, 0, 16)
   store32(img_ci, 1, 20)
   store32(img_ci, format, 24)
   store32(img_ci, width, 28)
   store32(img_ci, height, 32)
   store32(img_ci, 1, 36)
   store32(img_ci, 1, 40)
   store32(img_ci, 1, 44)
   store32(img_ci, 1, 48)
   store32(img_ci, 0, 52)
   store32(img_ci,
      VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_STORAGE_BIT | VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
      56)
   store32(img_ci, VK_SHARING_MODE_EXCLUSIVE, 60)
   store32(img_ci, 0, 80)
   mut img_ptr = _renderer_alloc(8)
   if create_image(_device, img_ci, 0, img_ptr) != 0 {
      free(img_ci) free(img_ptr)
      return 0
   }
   def image = load64_h(img_ptr, 0)
   if !image {
      free(img_ci) free(img_ptr)
      return 0
   }
   mut mem_req = _renderer_alloc(24)
   get_image_memory_requirements(_device, image, mem_req)
   def size = load64_h(mem_req, 0)
   def type_bits = load32(mem_req, 16)
   def mem_type = _find_memory_type(type_bits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
   mut alloc_info = _renderer_alloc(64)
   memset(alloc_info, 0, 64)
   store32(alloc_info, VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, 0)
   store64_h(alloc_info, size, 16)
   store32(alloc_info, mem_type, 24)
   mut mem_ptr = _renderer_alloc(8)
   if allocate_memory(_device, alloc_info, 0, mem_ptr) != 0 {
      destroy_image(_device, image, 0)
      free(img_ci) free(img_ptr) free(mem_req) free(alloc_info) free(mem_ptr)
      return 0
   }
   def memory = load64_h(mem_ptr, 0)
   if !memory || bind_image_memory(_device, image, memory, 0) != 0 {
      if memory { free_memory(_device, memory, 0) }
      destroy_image(_device, image, 0)
      free(img_ci) free(img_ptr) free(mem_req) free(alloc_info) free(mem_ptr)
      return 0
   }
   mut view_ci = _renderer_alloc(80)
   memset(view_ci, 0, 80)
   store32(view_ci, VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, 0)
   store64_h(view_ci, image, 24)
   store32(view_ci, 1, 32)
   store32(view_ci, format, 36)
   store32(view_ci, VK_IMAGE_ASPECT_COLOR_BIT, 56)
   store32(view_ci, 1, 64)
   store32(view_ci, 1, 72)
   mut view_ptr = _renderer_alloc(8)
   if create_image_view(_device, view_ci, 0, view_ptr) != 0 {
      free_memory(_device, memory, 0)
      destroy_image(_device, image, 0)
      free(img_ci) free(img_ptr) free(mem_req) free(alloc_info) free(mem_ptr) free(view_ci) free(view_ptr)
      return 0
   }
   def view = load64_h(view_ptr, 0)
   free(img_ci) free(img_ptr) free(mem_req) free(alloc_info) free(mem_ptr) free(view_ci) free(view_ptr)
   if !view {
      free_memory(_device, memory, 0)
      destroy_image(_device, image, 0)
      return 0
   }
   [image, memory, view]
}

fn _create_draw_images() bool {
   _destroy_draw_images_queued()
   _flush_main_deletion_queue()
   if !_offscreen_draw_enabled() { return true }
   if _swapchain_image_count < 1 || _swapchain_extent_w <= 0 || _swapchain_extent_h <= 0 { return false }
   _prepare_draw_image_format()
   _draw_extent_w, _draw_extent_h = _swapchain_extent_w, _swapchain_extent_h
   mut i = 0
   while i < _swapchain_image_count {
      def made = _create_draw_image_one(_draw_extent_w, _draw_extent_h, _draw_image_format)
      if !is_list(made) || made.len < 3 {
         _destroy_draw_images_queued()
         _flush_main_deletion_queue()
         return false
      }
      _draw_images = _draw_images.append(made[0])
      _draw_image_memories = _draw_image_memories.append(made[1])
      _draw_image_views = _draw_image_views.append(made[2])
      i += 1
   }
   _draw_image_views_count = _draw_image_views.len
   true
}

fn _create_depth_resources() bool {
   _prepare_draw_image_format()
   _depth_format = _choose_depth_format()
   def depth_format = _depth_format
   def samples = _cfg_msaa
   mut img_ci = _renderer_alloc(88)
   store32(img_ci, VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, 0)
   store32(img_ci, 0, 16)
   store32(img_ci, 1, 20)
   store32(img_ci, depth_format, 24)
   store32(img_ci, _swapchain_extent_w, 28)
   store32(img_ci, _swapchain_extent_h, 32)
   store32(img_ci, 1, 36)
   store32(img_ci, 1, 40)
   store32(img_ci, 1, 44)
   store32(img_ci, samples, 48)
   store32(img_ci, 0, 52)
   def capture = samples == 1 && depth_format == 126 && visibility.init(_swapchain_extent_w, _swapchain_extent_h, _frames_in_flight())
   _temporal_depth_transfer = false
   if samples == 1 && depth_format == 126 {
      def props = zalloc(12)
      if props {
         get_physical_device_format_properties(_physical_device, depth_format, props)
         _temporal_depth_transfer = (load32(props,4) & 0x4000) != 0
         free(props)
      }
   }
   _small_raster_transfer=_small_raster_capable()
   store32(img_ci, ((capture || _temporal_depth_transfer) ? 33 : 32) | (_small_raster_transfer ? 2 : 0), 56)
   store32(img_ci, 0, 60)
   store32(img_ci, 0, 64)
   store32(img_ci, 0, 80)
   mut img_ptr = _renderer_alloc(8)
   if create_image(_device, img_ci, 0, img_ptr) != 0 { return false }
   _depth_image = load64_h(img_ptr, 0)
   mut mem_req = _renderer_alloc(24)
   get_image_memory_requirements(_device, _depth_image, mem_req)
   def d_size = load64_h(mem_req, 0)
   def d_bits = load32(mem_req, 16)
   def d_mtype = _find_memory_type(d_bits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
   mut alloc_info = _renderer_alloc(64)
   store32(alloc_info, VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, 0)
   store64_h(alloc_info, d_size, 16)
   store32(alloc_info, d_mtype, 24)
   mut mem_ptr = _renderer_alloc(8)
   if allocate_memory(_device, alloc_info, 0, mem_ptr) != 0 { return false }
   _depth_memory = load64_h(mem_ptr, 0)
   bind_image_memory(_device, _depth_image, _depth_memory, 0)
   mut view_ci = _renderer_alloc(80)
   store32(view_ci, VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, 0)
   store64_h(view_ci, _depth_image, 24)
   store32(view_ci, 1, 32)
   store32(view_ci, depth_format, 36)
   store32(view_ci, 0x00000002, 56)
   store32(view_ci, 1, 64)
   store32(view_ci, 1, 72)
   mut view_ptr = _renderer_alloc(8)
   if create_image_view(_device, view_ci, 0, view_ptr) != 0 { return false }
   _depth_view = load64_h(view_ptr, 0)
   if samples > 1 {
      def color_format = _render_color_format()
      mut ci2 = _renderer_alloc(88)
      store32(ci2, VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO, 0)
      store32(ci2, 0, 16)
      store32(ci2, 1, 20)
      store32(ci2, color_format, 24)
      store32(ci2, _swapchain_extent_w, 28)
      store32(ci2, _swapchain_extent_h, 32)
      store32(ci2, 1, 36)
      store32(ci2, 1, 40)
      store32(ci2, 1, 44)
      store32(ci2, samples, 48)
      store32(ci2, 0, 52)
      store32(ci2, 0x00000010, 56)
      store32(ci2, 0, 60)
      store32(ci2, 0, 64)
      store32(ci2, 0, 80)
      mut ip2 = _renderer_alloc(8)
      if create_image(_device, ci2, 0, ip2) != 0 { return false }
      _msaa_color_image = load64_h(ip2, 0)
      mut mr2 = _renderer_alloc(24)
      get_image_memory_requirements(_device, _msaa_color_image, mr2)
      def c_size = load64_h(mr2, 0)
      def c_bits = load32(mr2, 16)
      def c_mtype = _find_memory_type(c_bits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)
      mut ai2 = _renderer_alloc(64)
      store32(ai2, VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO, 0)
      store64_h(ai2, c_size, 16)
      store32(ai2, c_mtype, 24)
      mut mp2 = _renderer_alloc(8)
      if allocate_memory(_device, ai2, 0, mp2) != 0 { return false }
      _msaa_color_memory = load64_h(mp2, 0)
      bind_image_memory(_device, _msaa_color_image, _msaa_color_memory, 0)
      mut vc2 = _renderer_alloc(80)
      store32(vc2, VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO, 0)
      store64_h(vc2, _msaa_color_image, 24)
      store32(vc2, 1, 32)
      store32(vc2, color_format, 36)
      store32(vc2, 0x00000001, 56)
      store32(vc2, 1, 64)
      store32(vc2, 1, 72)
      mut vp2 = _renderer_alloc(8)
      if create_image_view(_device, vc2, 0, vp2) != 0 { return false }
      _msaa_color_view = load64_h(vp2, 0)
   }
   _small_raster_create_slots()
   true
}

fn _create_render_pass() bool {
   def samples = _cfg_msaa
   def msaa = samples > 1
   def color_format = _render_color_format()
   def final_color_layout = _render_final_color_layout()
   if msaa {
      mut atts = _renderer_alloc(108)
      _store_attachment_desc(atts, 0, color_format, samples, 1, 0, 2, 2, 0, 2)
      _store_attachment_desc(atts, 36, _depth_format, samples, 1, 0, 2, 2, 0, 3)
      ;; The resolve target is fully overwritten by the MSAA resolve; do not
      ;; clear it (and do not supply a third clear value).
      _store_attachment_desc(atts, 72, color_format, 1, 2, 0, 2, 2, 0, final_color_layout)
      mut car = _renderer_alloc(8) store32(car, 0, 0) store32(car, 2, 4)
      mut dar = _renderer_alloc(8) store32(dar, 1, 0) store32(dar, 3, 4)
      mut rar = _renderer_alloc(8) store32(rar, 2, 0) store32(rar, 2, 4)
      mut sd = _renderer_alloc(72)
      store32(sd, 0, 4)
      store32(sd, 1, 24)
      store64_h(sd, car, 32)
      store64_h(sd, rar, 40)
      store64_h(sd, dar, 48)
      _render_pass = _create_render_pass_handle(atts, 3, sd)
   } else {
      mut atts = _renderer_alloc(72)
      _store_attachment_desc(atts, 0, color_format, 1, 1, 0, 2, 2, 0, final_color_layout)
      _store_attachment_desc(atts, 36, _depth_format, 1, 1, 2, 2, 2, 0, 3)
      mut car = _renderer_alloc(8) store32(car, 0, 0) store32(car, 2, 4)
      mut dar = _renderer_alloc(8) store32(dar, 1, 0) store32(dar, 3, 4)
      mut sd = _renderer_alloc(72)
      store32(sd, 0, 4)
      store32(sd, 1, 24)
      store64_h(sd, car, 32)
      store64_h(sd, dar, 48)
      _render_pass = _create_render_pass_handle(atts, 2, sd)
   }
   if !_render_pass { return false }
   _create_load_render_pass(msaa, final_color_layout)
   _create_load_color_clear_depth_render_pass(msaa, final_color_layout)
}

fn _create_framebuffers() bool {
   _ui_cache_epoch+=1
   _vk_stage("framebuffers.start")
   _framebuffers = []
   _framebuffers_count = 0
   if _offscreen_draw_enabled() && _draw_image_views_count < _swapchain_image_count { return false }
   _vk_stage("framebuffers.after_offscreen")
   _vk_stage("framebuffers.alloc_slab")
   _framebuffers_slab = _vk_alloc_handle_slab(_framebuffers_slab, _swapchain_image_count)
   if !_framebuffers_slab { return false }
   _vk_stage("framebuffers.loop")
   def msaa = _cfg_msaa > 1
   mut i = 0
   while i < _swapchain_image_count {
      _vk_stage("framebuffers.item")
      mut attach_ptr = 0
      mut att_count = 0
      def color_view = _offscreen_draw_enabled() ? _draw_image_views.get(i, 0) : _swapchain_image_views.get(i, 0)
      if !_handle_ok(color_view) { return false }
      if msaa {
         attach_ptr = _renderer_alloc(24)
         store64_h(attach_ptr, _msaa_color_view, 0)
         store64_h(attach_ptr, _depth_view, 8)
         store64_h(attach_ptr, color_view, 16)
         att_count = 3
      } else {
         attach_ptr = _renderer_alloc(16)
         store64_h(attach_ptr, color_view, 0)
         store64_h(attach_ptr, _depth_view, 8)
         att_count = 2
      }
      mut create_info = _renderer_alloc(64)
      store32(create_info, VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO, 0)
      store64_h(create_info, _render_pass, 24)
      store32(create_info, att_count, 32)
      store64_h(create_info, attach_ptr, 40)
      store32(create_info, _swapchain_extent_w, 48)
      store32(create_info, _swapchain_extent_h, 52)
      store32(create_info, 1, 56)
      mut fb_ptr = _renderer_alloc(8)
      if !fb_ptr { free(attach_ptr) free(create_info) return false }
      memset(fb_ptr, 0, 8)
      def fb_res = create_framebuffer(_device, create_info, 0, fb_ptr)
      def fb = load64_h(fb_ptr, 0)
      free(attach_ptr, create_info, fb_ptr)
      if fb_res != 0 || !fb || fb == 0 {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] create_framebuffer failed i=" + to_str(i) + " res=" + to_str(fb_res) + " h=0x" + text.to_hex(fb)) }
         return false
      }
      if vk_state._debug_gfx_enabled { _dbg_handle(f"framebuffer {i}", fb) }
      _framebuffers = _framebuffers.append(fb)
      store64_h(_framebuffers_slab, fb, i * 8)
      i += 1
   }
   _vk_stage("framebuffers.count")
   _framebuffers_count = _framebuffers.len
   true
}

fn _create_sync_objects() bool {
   _image_available_semaphores = []
   _render_finished_semaphores = []
   _in_flight_fences = []
   _sem_avail_slab = _vk_alloc_handle_slab(_sem_avail_slab, _frames_in_flight())
   _sem_finish_slab = _vk_alloc_handle_slab(_sem_finish_slab, _swapchain_image_count)
   _fences_slab = _vk_alloc_handle_slab(_fences_slab, _frames_in_flight())
   if !_sem_avail_slab || !_sem_finish_slab || !_fences_slab {
      if ui_profile.env_truthy_cached("NY_VK_DESCRIPTOR_TRACE") {
         ui_profile.print_text("[gfx:vulkan] sync slab allocation failed frames=" + to_str(_frames_in_flight()) +
            " sem_avail=" + to_str(_sem_avail_slab) +
            " sem_finish=" + to_str(_sem_finish_slab) +
            " fences=" + to_str(_fences_slab))
      }
      return false
   }
   _image_available_semaphores_count = 0
   _render_finished_semaphores_count = 0
   _in_flight_fences_count = 0
   mut i = 0
   while i < _frames_in_flight() {
      mut si = _renderer_alloc(24)
      store32(si, VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, 0)
      store32(si, 0, 8) store32(si, 0, 12)
      store32(si, 0, 16)
      mut sem1 = _renderer_alloc(8)
      def s1_res = create_semaphore(_device, si, 0, sem1)
      if s1_res != 0 {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] create semaphore image_available failed res=" + to_str(s1_res) + " stype=" + to_str(load32(si, 0))) }
         return false
      }
      def sem1_h = load64_h(sem1, 0)
      _image_available_semaphores = _image_available_semaphores.append(sem1_h)
      _image_available_semaphores_count = _image_available_semaphores.len
      store64_h(_sem_avail_slab, sem1_h, i * 8)
      mut fi = _renderer_alloc(24)
      store32(fi, VK_STRUCTURE_TYPE_FENCE_CREATE_INFO, 0)
      store32(fi, 0, 8) store32(fi, 0, 12)
      store32(fi, 1, 16)
      mut fence = _renderer_alloc(8)
      def f_res = create_fence(_device, fi, 0, fence)
      if f_res != 0 {
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] create fence failed res=" + to_str(f_res) + " stype=" + to_str(load32(fi, 0))) }
         return false
      }
      def fence_h = load64_h(fence, 0)
      _in_flight_fences = _in_flight_fences.append(fence_h)
      _in_flight_fences_count = _in_flight_fences.len
      store64_h(_fences_slab, fence_h, i * 8)
      i += 1
   }
   mut sem_info = _renderer_alloc(24)
   if !sem_info { return false }
   store32(sem_info, VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO, 0)
   store32(sem_info, 0, 8)
   store32(sem_info, 0, 12)
   store32(sem_info, 0, 16)
   i = 0
   while i < _swapchain_image_count {
      mut sem_ptr = _renderer_alloc(8)
      if !sem_ptr { free(sem_info) return false }
      def sem_res = create_semaphore(_device, sem_info, 0, sem_ptr)
      if sem_res != 0 {
         free(sem_info, sem_ptr)
         if vk_state._debug_gfx_enabled { ui_profile.print_text("[gfx:vulkan] create semaphore render_finished failed res=" + to_str(sem_res)) }
         return false
      }
      def sem_h = load64_h(sem_ptr, 0)
      _render_finished_semaphores = _render_finished_semaphores.append(sem_h)
      _render_finished_semaphores_count = _render_finished_semaphores.len
      store64_h(_sem_finish_slab, sem_h, i * 8)
      free(sem_ptr)
      i += 1
   }
   free(sem_info)
   true
}

fn _create_command_pool() bool {
   mut create_info = _renderer_alloc(32)
   store32(create_info, VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO, 0)
   store32(create_info, 2, 16)
   store32(create_info, _graphics_family_index, 20)
   mut pool_ptr = _renderer_alloc(8)
   def cp_res = create_command_pool(_device, create_info, 0, pool_ptr)
   if cp_res != 0 { return false }
   _command_pool = load64_h(pool_ptr, 0)
   true
}

fn _create_command_buffers() bool {
   mut ai = _renderer_alloc(32)
   store32(ai, VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO, 0)
   store64_h(ai, _command_pool, 16)
   store32(ai, 0, 24)
   store32(ai, _frames_in_flight(), 28)
   mut bufs_ptr = _renderer_alloc(_frames_in_flight() * 8)
   def cb_res = allocate_command_buffers(_device, ai, bufs_ptr)
   if cb_res != 0 { return false }
   _command_buffers = []
   _cmd_bufs_slab = _vk_alloc_handle_slab(_cmd_bufs_slab, _frames_in_flight())
   if !_cmd_bufs_slab { return false }
   mut i = 0
   while i < _frames_in_flight() {
      def cb_h = load64(bufs_ptr, i * 8)
      _command_buffers = _command_buffers.append(cb_h)
      store64_h(_cmd_bufs_slab, cb_h, i * 8)
      i += 1
   }
   _command_buffers_count = _command_buffers.len
   true
}

;; ---- static multi-draw-indirect (MDI) part data -------------------------
;; One host-visible storage buffer holds, per static scene part: the composed
;; model matrix (64 B) plus the 32 push-constant words that start at byte 128
;; (isMask..mrTexIndex, 128 B) = 192 B per part. The draw call passes the part
;; index via firstInstance; the lit shaders load the record and override the
;; pushed per-part words. Global words (viewportW/H, camPos) stay zero here.
mut int _MDI_PART_RECORD = 192
mut int _MDI_PART_CAP = 8192
mut ?handle _mdi_part_buf = 0
mut ?handle _mdi_part_mem = 0
mut ptr _mdi_part_map = 0
mut bool _mdi_part_full = false
mut ?handle _mdi_draw_buf = 0
mut ?handle _mdi_draw_mem = 0
mut ptr _mdi_draw_map = 0

fn _mdi_ensure_part_buffer() ?handle {
   "Creates (once) the host-visible part-data storage buffer used by MDI draws."
   if _mdi_part_buf { return _mdi_part_buf }
   ;; Even scalar pipelines statically declare this storage binding. A
   ;; one-record dummy is sufficient unless the actual indirect path is on.
   _mdi_part_full = _mdi_device_supported && _mdi_enabled_cached() && _bindless_enabled
   mut int bytes = _mdi_part_full ? _frames_in_flight() * int(_MDI_PART_CAP) * int(_MDI_PART_RECORD) : int(_MDI_PART_RECORD)
   mut b = _create_bound_buffer(bytes, _vk_usage_storage(), _vk_memory_host_visible_coherent())
   while true {
      if b {
         _mdi_part_buf, _mdi_part_mem = load64_h(b, 0), load64_h(b, 8)
         def size = load64_h(b, 16)
         free(b)
         _mdi_part_map = _map_memory_ptr(_mdi_part_mem, size)
         if _mdi_part_map { break }
         _destroy_bound_buffer(_mdi_part_buf, _mdi_part_mem)
         _mdi_part_buf, _mdi_part_mem = 0, 0
      }
      if !_mdi_part_full { return 0 }
      _mdi_part_full = false
      bytes = int(_MDI_PART_RECORD)
      b = _create_bound_buffer(bytes, _vk_usage_storage(), _vk_memory_host_visible_coherent())
   }
   memset(_mdi_part_map, 0, bytes)
   _mdi_part_buf
}

fn _mdi_ensure_draw_buffer() bool {
   "Creates (once) the host-visible indirect-draw buffer for MDI runs."
   if _mdi_draw_buf { return true }
   def bytes = _frames_in_flight() * int(_MDI_PART_CAP) * 20
   def b = _create_bound_buffer(bytes, _vk_usage_indirect(), _vk_memory_host_visible_coherent())
   if !b { return false }
   _mdi_draw_buf, _mdi_draw_mem = load64_h(b, 0), load64_h(b, 8)
   def size = load64_h(b, 16)
   free(b)
   _mdi_draw_map = _map_memory_ptr(_mdi_draw_mem, size)
   if !_mdi_draw_map {
      _destroy_bound_buffer(_mdi_draw_buf, _mdi_draw_mem)
      _mdi_draw_buf, _mdi_draw_mem = 0, 0
      return false
   }
   true
}

fn _mdi_release() {
   if _mdi_part_map && _mdi_part_mem { unmap_memory(_device, _mdi_part_mem) }
   if _mdi_draw_map && _mdi_draw_mem { unmap_memory(_device, _mdi_draw_mem) }
   _destroy_bound_buffer(_mdi_part_buf, _mdi_part_mem)
   _destroy_bound_buffer(_mdi_draw_buf, _mdi_draw_mem)
   _mdi_part_buf, _mdi_part_mem, _mdi_part_map = 0, 0, 0
   _mdi_draw_buf, _mdi_draw_mem, _mdi_draw_map = 0, 0, 0
   if _mdi_run_slab { free(_mdi_run_slab) }
   if _mdi_run_cache { free(_mdi_run_cache) }
   if _mdi_vis_cache { free(_mdi_vis_cache) }
   if _mdi_cmd_scratch { free(_mdi_cmd_scratch) }
   if _mdi_run_tmp { free(_mdi_run_tmp) }
   if _mdi_slot_keys { free(_mdi_slot_keys) }
   if _mdi_slab_revs { free(_mdi_slab_revs) }
   if _mdi_mat_tmp { free(_mdi_mat_tmp) _mdi_mat_tmp = 0 }
   if _mdi_range_reuse { free(_mdi_range_reuse) }
   _mdi_run_slab, _mdi_run_cache, _mdi_vis_cache, _mdi_cmd_scratch, _mdi_run_tmp, _mdi_slot_keys, _mdi_slab_revs, _mdi_range_reuse = 0, 0, 0, 0, 0, 0, 0, 0
   _mdi_run_count, _mdi_cmd_count, _mdi_last_part = 0, 0, -1
   _mdi_cursor_frame, _mdi_cursor_cmds = -1, 0
   _mdi_part_full, _mdi_device_supported = false, false
   _multi_draw_indirect = false
   _mdi_storage_supported, _mdi_draw_limit = false, 0
   _mdi_env_cached = -1
   _mdi_env_gen = -1
   _flat_mdi_parts_baked = 0
   invalidate_flat_mdi_bake()
}

fn _create_ubo_descriptor_sets() bool {
   if !_descriptor_pool || !_descriptor_set_layout_ubo || !_ubo_buffer { return false }
   ;; Never bind a uniform-only buffer to a storage descriptor or advertise
   ;; a range larger than the allocation. Disabled MDI uses a valid dummy.
   def mdi_ds_buf = _mdi_ensure_part_buffer()
   if !mdi_ds_buf { return false }
   def int mdi_range = _mdi_part_full ? int(_MDI_PART_CAP) * int(_MDI_PART_RECORD) : int(_MDI_PART_RECORD)
   _ubo_descriptor_sets = []
   _ubo_ds_slab = _vk_alloc_handle_slab(_ubo_ds_slab, _frames_in_flight())
   if !_ubo_ds_slab { return false }
   mut i = 0
   while i < _frames_in_flight() {
      mut dsl_ptr = _renderer_alloc(8)
      store64_h(dsl_ptr, _descriptor_set_layout_ubo, 0)
      mut alloc_ds = _renderer_alloc(40)
      store32(alloc_ds, _vk_stype_descriptor_set_allocate_info(), 0)
      store64_h(alloc_ds, _descriptor_pool, 16)
      store32(alloc_ds, 1, 24)
      store64_h(alloc_ds, dsl_ptr, 32)
      mut ds_ptr = _renderer_alloc(8)
      if allocate_descriptor_sets(_device, alloc_ds, ds_ptr) != 0 { return false }
      def ds = load64_h(ds_ptr, 0)
      mut buf_info = _renderer_alloc(24)
      store64_h(buf_info, _ubo_buffer, 0)
      store64_h(buf_info, i * int(_ubo_stride), 8)
      store64_h(buf_info, _ubo_size_value(), 16)
      mut mdi_info = _renderer_alloc(24)
      store64_h(mdi_info, mdi_ds_buf, 0)
      store64_h(mdi_info, _mdi_part_full ? i * mdi_range : 0, 8)
      store64_h(mdi_info, mdi_range, 16)
      mut write = _renderer_alloc(128)
      memset(write, 0, 128)
      store32(write, _vk_stype_write_descriptor_set(), 0)
      store64_h(write, ds, 16)
      store32(write, 0, 24)
      store32(write, 0, 28)
      store32(write, 1, 32)
      store32(write, _vk_descriptor_uniform_buffer(), 36)
      store64_h(write, buf_info, 48)
      ;; Second write: binding 1 = part-data storage buffer.
      store32(write, _vk_stype_write_descriptor_set(), 64)
      store64_h(write, ds, 64 + 16)
      store32(write, 1, 64 + 24)
      store32(write, 0, 64 + 28)
      store32(write, 1, 64 + 32)
      store32(write, 7, 64 + 36) ;; VK_DESCRIPTOR_TYPE_STORAGE_BUFFER
      store64_h(write, mdi_info, 64 + 48)
      update_descriptor_sets(_device, 2, write, 0, 0)
      store64_h(_ubo_ds_slab, ds, i * 8)
      free(dsl_ptr) free(alloc_ds) free(ds_ptr)
      free(buf_info) free(mdi_info) free(write)
      i += 1
   }
   _ubo_descriptor_sets = [1]
   true
}

fn notify_window_resize(int w, int h) bool {
   "Notifies the renderer that the window has been resized."
   _vk_stage("resize.notify open=" + to_str(vk_state.frame_open()))
   if w <= 0 || h <= 0 { return false }
   if _same_int_value(_pending_resize_w, int(w)) && _same_int_value(_pending_resize_h, int(h)) { return true }
   if _same_int_value(_swapchain_extent_w, int(w)) && _same_int_value(_swapchain_extent_h, int(h)) { return true }
   _pending_resize_w, _pending_resize_h = int(w), int(h)
   if _pending_resize_stamp_ns <= 0 { _pending_resize_stamp_ns = ticks() }
   _swapchain_recreate_pending = true
   _swapchain_recreate_force = false
   _suboptimal_recreate_attempted = false
   _logged_suboptimal_acquire = false
   _logged_suboptimal_present = false
   true
}

fn set_vsync(bool on) bool {
   "Switch the present mode while running (the pause menu's VSync): the swapchain is rebuilt on the next frame. False when unchanged."
   if on==bool(_cfg_vsync) { return false }
   _cfg_vsync = on
   _cfg_present_policy = ""
   if _device == 0 { return true }
   _schedule_swapchain_recreate(true)
}

fn get_swapchain_size() list {
   "Returns the current swapchain dimensions as [w, h]."
   [_swapchain_extent_w, _swapchain_extent_h]
}

fn get_swapchain_width() int {
   "Runs the get swapchain width operation."
   _swapchain_extent_w
}

fn get_swapchain_height() int {
   "Runs the get swapchain height operation."
   _swapchain_extent_h
}

fn get_swapchain_image_count() int {
   "Runs the get swapchain image count operation."
   _swapchain_image_count
}

fn frame_stats() dict {
   "Returns live frame draw/vertex/flush/CPU timing counters for the Vulkan backend."
   def f64 begin_us = _last_frame_begin_cpu_us
   def f64 syncpc_us = _last_frame_sync_pc_cpu_us
   def f64 flush_us = _last_frame_flush_cpu_us
   def f64 end_us = _last_frame_end_cpu_us
   {
      "device": _device_label,
      "vram_mb": _device_vram_mb,
      "device_type": _device_type,
      "gpu_ms": async_compute.last_graphics_ms(),
      "recording_ms": async_compute.last_recording_stages(),
      "gpu_stages": async_compute.last_graphics_stages(),
      "draws": vk_state._last_frame_draw_calls,
      "dynamic_draws": vk_state._last_frame_dynamic_draw_calls,
      "static_draws": vk_state._last_frame_static_draw_calls,
      "indexed_draws": vk_state._last_frame_indexed_draw_calls,
      "indirect_draws": stream.submitted(),
      "samples": int(_cfg_msaa),
      "extent_w": int(_swapchain_extent_w),
      "extent_h": int(_swapchain_extent_h),
      "vertex_limit_hit": bool(vk_state._vertex_limit_hit),
      "current_draws": vk_state._frame_draw_calls,
      "flushes": _last_flush_total,
      "flush_tex": _last_flush_reason_tex,
      "flush_pipe": _last_flush_reason_pipe,
      "flush_static": _last_flush_reason_static,
      "flush_special": _last_flush_reason_special,
      "flush_vertex_full": _last_flush_reason_vertex_full,
      "pipeline_binds": _last_pipeline_bind_count,
      "descriptor_binds": _last_descriptor_bind_count,
      "submitted_vertices": _last_submitted_vertices,
      "triangles": vk_state._last_triangles,
      "begin_ms": float(begin_us) / 1000.0,
      "syncpc_ms": float(syncpc_us) / 1000.0,
      "flush_ms": float(flush_us) / 1000.0,
      "end_ms": float(end_us) / 1000.0,
      "cpu_ms": float(begin_us + end_us) / 1000.0,
      "prim_rect_quads": _last_prim_rect_quads,
      "prim_outline_quads": _last_prim_outline_quads,
      "prim_line_quads": _last_prim_line_quads,
      "prim_raw_lines": _last_prim_raw_lines,
      "prim_raw_points": _last_prim_raw_points,
      "prim_text_calls": _last_prim_text_calls,
      "prim_text_glyphs": _last_prim_text_glyphs,
   }
}
