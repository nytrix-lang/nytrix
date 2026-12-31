;; Environment light selection, generated fallbacks and sky prefetch lifecycle.
module core.os.render.viewer.engine.world.light.environment(_reset_skybox_resources, _load_skybox, _load_fast_generated_skybox, _ensure_visible_skybox_ready, _world_ensure_generated_envs, _world_env_textures, _start_sky_prefetch, _world_ensure_scene_env_ready, _world_proof_batch_env_fallbacks, _world_env_background_state, _world_trace_parity, world_gui_draw_bg, world_proof_skybox)
use core
use core.os.render.viewer.graphics.scene.identity (active_scene)
use core.math
use core.os.render.viewer.engine.state
use core.os.render.viewer.engine.world.light.env
use core.os.render.viewer.engine.workspace
use core.os.render.viewer.graphics.assets.viewer as ui_assets
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene_engine

fn _reset_skybox_resources() bool {
   _finish_sky_prefetch()
   load_skybox(false, "off")
   true
}

fn _load_skybox(any visible=true, any source="") bool {
   ;; The startup worker writes the prefetched sky; wait for it before
   ;; touching skybox state from the main thread.
   _finish_sky_prefetch()
   load_skybox(bool(visible), to_str(source))
}

fn _load_fast_generated_skybox(any visible=true) bool {
   _finish_sky_prefetch()
   ;; A fallback sky is part of normal interactive rendering. Routing it
   ;; through the explicit sky command latched proof mode on every load.
   ensure_generated_skybox(bool(visible))
}

fn _ensure_visible_skybox_ready() bool {
   if skybox_tex_id >= 0 { return true }
   _load_fast_generated_skybox(true)
}

fn _world_ensure_generated_envs(
   batch_on, proof_on, gui_probe_on, studio_env, neutral_env, compare_reflect_env,
   compare_visible_env, optical_spec_env, feature_fallback_env
){
   def plan = scene_engine.generated_plan(
      _world_env_textures(), bool(batch_on), bool(proof_on), bool(gui_probe_on), _gui_env_mode,
      bool(studio_env), bool(neutral_env), bool(compare_reflect_env),
      bool(compare_visible_env), bool(optical_spec_env), bool(feature_fallback_env)
   )
   if bool(plan.get(0, false)) {
      build_generated_textures(
         plan.get(1, false),
         plan.get(2, false),
         plan.get(3, false),
         plan.get(4, false)
      )
      if bool(plan.get(5, false)) {
         def _discard_21 = _load_fast_generated_skybox(ui_profile.visible_skybox_default())
      }
   }
}

mut _world_env_texture_map = 0
mut int _world_env_flags_gen = -1
mut bool _world_env_disable = false
mut bool _world_env_visible_off = false
mut bool _world_env_show_off = false
mut bool _world_env_group_trace = false
mut bool _world_env_gui_draw_bg = false
mut bool _world_env_proof_skybox = false

fn _refresh_world_env_flags() bool {
   def int gen = ui_profile.env_generation()
   if gen != _world_env_flags_gen {
      _world_env_flags_gen = gen
      _world_env_disable = ui_profile.env_truthy_cached("NY_UI_DISABLE_ENV")
      _world_env_visible_off = ui_profile.env_present_cached("NY_UI_VISIBLE_SKYBOX") && !ui_profile.env_enabled_cached("NY_UI_VISIBLE_SKYBOX")
      _world_env_show_off = ui_profile.env_present_cached("NY_UI_SHOW_SKYBOX") && !ui_profile.env_enabled_cached("NY_UI_SHOW_SKYBOX")
      _world_env_group_trace = ui_profile.env_truthy_cached("NY_UI_GROUP_TRACE")
      _world_env_gui_draw_bg = ui_profile.env_truthy_cached("NY_UI_GUI_DRAW_ENV_BG")
      _world_env_proof_skybox = ui_profile.env_truthy_cached("NY_UI_PROOF_SKYBOX")
   }
   true
}

fn world_gui_draw_bg() bool { _ = _refresh_world_env_flags() _world_env_gui_draw_bg }

fn world_proof_skybox() bool { _ = _refresh_world_env_flags() _world_env_proof_skybox }

fn _world_env_textures() dict {
   ;; Reuse the lookup dictionary: environment resolution asks for it several
   ;; times per frame, and every caller only reads the current texture ids.
   if !is_dict(_world_env_texture_map) { _world_env_texture_map = dict(16) }
   def m = _world_env_texture_map
   m["compare_env"] = compare_env_tex_id
   m["compare_env_spec"] = compare_env_spec_tex_id
   m["compare_visible_env"] = compare_visible_env_tex_id
   m["compare_reflect_spec"] = compare_reflect_spec_tex_id
   m["neutral_env"] = neutral_env_tex_id
   m["neutral_env_spec"] = neutral_env_spec_tex_id
   m["skybox"] = skybox_tex_id
   m["skybox_spec"] = skybox_spec_tex_id
   m
}

fn _world_scene_env_allowed() bool {
   _ = _refresh_world_env_flags()
   !_world_env_disable && !_world_env_visible_off && !_world_env_show_off
}

mut int _sky_prefetch_thread = 0

fn _sky_prefetch_worker() {
   "Decodes the environment sky off the main thread; the main thread uploads it."
   prefetch_skybox_image("")
}

fn _start_sky_prefetch() bool {
   ;; Only an explicitly selected image sky needs background decoding.
   ;; The default atmosphere and generated environments have no image source.
   if skybox_tex_id >= 0 || _batch_dump_enabled() || ui_profile.env_truthy_cached("NY_UI_SKY_PREFETCH_OFF") { return false }
   ;; Runs that never show the sky (environment disabled, mock rendering,
   ;; scripted boot scenes) gain nothing from a second thread; the replay
   ;; probes crashed intermittently with it running beside the boot load.
   if ui_profile.env_truthy_cached("NY_UI_DISABLE_ENV") || ui_profile.env_lower_cached("NY_UI_RENDER_BACKEND") == "mock" ||
   ui_profile.env_trim_cached("NY_UI_BOOT_SCENE").len > 0 { return false }
   def source = ui_assets.skybox_source_arg("")
   if ui_assets.skybox_source_is_off(source) || ui_assets.skybox_source_is_generated(source) ||
   ui_assets.skybox_source_is_default_asset(source) { return false }
   def sky_path = ui_assets.skybox_resolve_source_path(source)
   if sky_path.len == 0 || gfx.texture_hdr_cache_ready(sky_path, true, 1, 10497, 33071) { return false }
   _sky_prefetch_thread = int(thread_spawn(_sky_prefetch_worker))
   _sky_prefetch_thread != 0
}

fn _finish_sky_prefetch() bool {
   if _sky_prefetch_thread == 0 { return false }
   thread_join(_sky_prefetch_thread)
   _sky_prefetch_thread = 0
   true
}

fn _world_ensure_scene_env_ready() bool {
   if !show_scene || !is_dict(active_scene) { return false }
   if skybox_tex_id >= 0 || compare_env_tex_id >= 0 || neutral_env_tex_id >= 0 || compare_visible_env_tex_id >= 0 {
      return true
   }
   if !_world_scene_env_allowed() { return false }
   if _load_skybox(true, "") { return true }
   _load_fast_generated_skybox(true)
}

fn _world_scene_has_lights() bool {
   if !is_dict(active_scene) {
      return false
   }
   mut has_scene_lights = int(active_scene.get("scene_lights_count", 0)) > 0
   if !has_scene_lights {
      def scene_lights_fallback = active_scene.get("scene_lights", 0)
      has_scene_lights = is_list(scene_lights_fallback) && scene_lights_fallback.len > 0
   }
   has_scene_lights
}

fn _world_proof_batch_env_fallbacks(
   env_tex, env_spec_tex, proof_on, batch_on, scene_env_sensitive_materials,
   scene_needs_reflect_spec, scene_needs_optical_spec, compare_visible_env
){
   def can_fallback = (proof_on || batch_on) && is_dict(active_scene) &&
   !_scene_pref_black_visible && _gui_env_mode != 4
   if !can_fallback { return [env_tex, env_spec_tex] }
   def has_lights = _world_scene_has_lights()
   def tex0 = _world_env_textures()
   if scene_engine.proof_needs_generated(tex0, int(env_tex), int(env_spec_tex), can_fallback, has_lights, bool(scene_env_sensitive_materials), bool(scene_needs_reflect_spec)) {
      def _discard_22 = build_generated_textures(true, true, true, scene_needs_reflect_spec)
   }
   def pair = scene_engine.proof_fallbacks(
      tex0, int(env_tex), int(env_spec_tex), can_fallback, has_lights,
      bool(scene_env_sensitive_materials), bool(scene_needs_reflect_spec), bool(scene_needs_optical_spec), bool(compare_visible_env)
   )
   mut out_env_tex = int(pair.get(0, env_tex))
   mut out_env_spec_tex = int(pair.get(1, env_spec_tex))
   if can_fallback && out_env_tex < 0 && skybox_tex_id < 0 {
      def _discard_23 = _load_fast_generated_skybox(false)
   }
   if can_fallback && out_env_tex < 0 {
      def sky_pair = scene_engine.skybox_fallback(tex0, out_env_tex, out_env_spec_tex, true)
      out_env_tex = int(sky_pair.get(0, out_env_tex))
      out_env_spec_tex = int(sky_pair.get(1, out_env_spec_tex))
   }
   [out_env_tex, out_env_spec_tex]
}

fn _world_env_background_state(env_tex, env_spec_tex, batch_on, proof_on, gui_probe_on, gui_probe_has_scene, compare_visible_env) {
   mut out_env_tex = env_tex
   mut out_env_spec_tex = env_spec_tex
   _ = _refresh_world_env_flags()
   def trace_background = _world_env_group_trace
   if trace_background {
      def _discard_background_trace = ui_profile.print_text("[ui:world] background.request.before skybox=" + to_str(skybox_enabled ? 1 : 0) +
         " compare=" + to_str(bool(compare_visible_env) ? 1 : 0) +
         " batch=" + to_str(bool(batch_on) ? 1 : 0) +
         " mode=" + to_str(_gui_env_mode) +
         " gui=" + to_str(_gui_enabled_now() ? 1 : 0) +
         " env_ready=" + to_str(out_env_tex >= 0 ? 1 : 0))
   }
   def draw_env_background = scene_engine.background_requested(
      skybox_enabled, bool(compare_visible_env), bool(batch_on), _gui_env_mode,
      bool(gui_probe_on), bool(gui_probe_has_scene), out_env_tex >= 0,
      _gui_enabled_now(), _scene_pref_black_visible,
      _world_env_gui_draw_bg, bool(proof_on),
      _world_env_proof_skybox
   )
   if trace_background {
      def _discard_background_trace = ui_profile.print_text("[ui:world] background.request.after draw=" + to_str(draw_env_background ? 1 : 0))
   }
   if draw_env_background && skybox_enabled && _ensure_visible_skybox_ready() && skybox_tex_id >= 0 {
      out_env_tex = skybox_tex_id
      if out_env_spec_tex < 0 {
         out_env_spec_tex = (skybox_spec_tex_id >= 0) ? skybox_spec_tex_id : skybox_tex_id
      }
   }
   elif draw_env_background && out_env_tex < 0 && _ensure_visible_skybox_ready() {
      out_env_tex = skybox_tex_id
      if out_env_spec_tex < 0 {
         out_env_spec_tex = (skybox_spec_tex_id >= 0) ? skybox_spec_tex_id : skybox_tex_id
      }
   }
   [out_env_tex, out_env_spec_tex, draw_env_background]
}

fn _world_trace_parity(env_tex, env_spec_tex, draw_env_background, scene_mat_mask, batch_on, proof_on, gui_probe_on) {
   if !ui_profile.parity_trace_enabled() { return }
   mut lights_count = 0
   if is_dict(active_scene) { lights_count = int(active_scene.get("scene_lights_count", 0)) }
   def sig = to_str(env_tex) + "|" + to_str(env_spec_tex) + "|" +
   to_str(draw_env_background ? 1 : 0) + "|" + to_str(scene_mat_mask) + "|" +
   to_str(lights_count) + "|" + to_str(_gui_env_mode) + "|" +
   to_str(batch_on ? 1 : 0) + "|" + to_str(proof_on ? 1 : 0) + "|" +
   to_str(gui_probe_on ? 1 : 0) + "|" + to_str(show_scene ? 1 : 0) + "|" + _loaded_scene_name
   if sig != _last_world_parity_sig {
      _last_world_parity_sig = sig
      def _discard_world_parity_trace = ui_profile.print_text("[parity:world] scene=" + _loaded_scene_name +
         " env=" + to_str(env_tex) +
         " spec=" + to_str(env_spec_tex) +
         " bg=" + to_str(draw_env_background ? 1 : 0) +
         " lights=" + to_str(lights_count) +
         " mask=" + to_str(scene_mat_mask) +
         " gui_env=" + to_str(_gui_env_mode) +
         " batch=" + to_str(batch_on ? 1 : 0) +
         " proof=" + to_str(proof_on ? 1 : 0) +
         " probe=" + to_str(gui_probe_on ? 1 : 0))
   }
}
