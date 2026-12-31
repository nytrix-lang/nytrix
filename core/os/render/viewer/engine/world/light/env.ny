;; Keywords: engine environment skybox lighting view os ui render viewer scene
;; Environment, skybox, lighting, and viewport background controls for the engine viewer.
;; References:
;; - core.os.render.viewer.graphics.assets.viewer
;; - core.os.render.viewer.graphics.scene
module core.os.render.viewer.engine.world.light.env(load_atmosphere_probe,load_skybox,ensure_generated_skybox, build_generated_textures, prefetch_skybox_image,lunar_albedo_texture,release_lunar_albedo)
use core
use core.str as str
use core.os.fs as osfs
use core.os.path as path
use core.os.render.viewer.graphics.assets.viewer as ui_assets
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render
use core.os.render.viewer.graphics.scene as render_scene
use core.os.render.viewer.apps.term as terminal
use core.os.render.viewer.engine.state
use core.math.parse.img as img
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.graphics.environment.spectrum as spectrum
use core.os.render.viewer.engine.game as game
use core.math.parse.img.exr as exr

fn _reset_skybox_texture_resources() {
   if skybox_tex_id >= 0 {
      texture_destroy(skybox_tex_id)
      if skybox_spec_tex_id == skybox_tex_id {
         skybox_spec_tex_id = -1
      }
      if compare_env_tex_id == skybox_tex_id {
         compare_env_tex_id = -1
         compare_env_spec_tex_id = -1
      }
      skybox_tex_id = -1
   }
   if skybox_im_hold && is_dict(skybox_im_hold) {
      img.free(skybox_im_hold)
      skybox_im_hold = nil
   }
   if skybox_spec_tex_id >= 0 {
      texture_destroy(skybox_spec_tex_id)
      skybox_spec_tex_id = -1
   }
   true
}

fn _reset_compare_env_resources() {
   if compare_env_tex_id >= 0 {
      texture_destroy(compare_env_tex_id)
      if compare_env_spec_tex_id == compare_env_tex_id {
         compare_env_spec_tex_id = -1
      }
      compare_env_tex_id = -1
   }
   if compare_env_im_hold && is_dict(compare_env_im_hold) {
      img.free(compare_env_im_hold)
      compare_env_im_hold = nil
   }
   if compare_env_spec_tex_id >= 0 {
      texture_destroy(compare_env_spec_tex_id)
      compare_env_spec_tex_id = -1
   }
   if compare_reflect_spec_tex_id >= 0 {
      texture_destroy(compare_reflect_spec_tex_id)
      compare_reflect_spec_tex_id = -1
   }
   if compare_reflect_env_im_hold && is_dict(compare_reflect_env_im_hold) {
      img.free(compare_reflect_env_im_hold)
      compare_reflect_env_im_hold = nil
   }
   true
}

fn _reset_compare_visible_env_resources() {
   if compare_visible_env_tex_id >= 0 {
      texture_destroy(compare_visible_env_tex_id)
      compare_visible_env_tex_id = -1
   }
   if compare_visible_env_im_hold && is_dict(compare_visible_env_im_hold) {
      img.free(compare_visible_env_im_hold)
      compare_visible_env_im_hold = nil
   }
   true
}

fn _reset_neutral_env_resources() {
   if neutral_env_tex_id >= 0 {
      texture_destroy(neutral_env_tex_id)
      if neutral_env_spec_tex_id == neutral_env_tex_id {
         neutral_env_spec_tex_id = -1
      }
      neutral_env_tex_id = -1
   }
   if neutral_env_im_hold && is_dict(neutral_env_im_hold) {
      img.free(neutral_env_im_hold)
      neutral_env_im_hold = nil
   }
   if neutral_env_spec_tex_id >= 0 {
      texture_destroy(neutral_env_spec_tex_id)
      neutral_env_spec_tex_id = -1
   }
   true
}

fn _env_keep_cpu_images() bool {
   ui_profile.env_truthy_cached("NY_UI_KEEP_ENV_CPU_IMAGES")
}

fn _reset_skybox_resources() {
   _reset_skybox_texture_resources()
   _reset_compare_env_resources()
   _reset_compare_visible_env_resources()
   _reset_neutral_env_resources()
   true
}

;; A decoded EXR sky prepared off the main thread. Written only by the scene
;; load worker, read on the main thread after that worker is joined.
mut any _sky_prefetch_path = ""
mut any _sky_prefetch_img = nil

fn prefetch_skybox_image(any source="") bool {
   "Decodes an explicitly selected EXR sky for a later upload; safe on a worker thread."
   if skybox_tex_id >= 0 || is_dict(_sky_prefetch_img) { return true }
   def source_arg = ui_assets.skybox_source_arg(source)
   if ui_assets.skybox_source_is_off(source_arg) || ui_assets.skybox_source_is_generated(source_arg) ||
   ui_assets.skybox_source_is_default_asset(source_arg) { return false }
   def path = ui_assets.skybox_resolve_source_path(source_arg)
   if !str.endswith(str.lower(path), ".exr") || !osfs.is_file(path) { return false }
   if texture_hdr_cache_ready(path, true, 1, 10497, 33071) { return true }
   def im = exr.load_hdr_path(path)
   if !is_dict(im) { return false }
   _sky_prefetch_img = im
   _sky_prefetch_path = path
   true
}

fn _take_prefetched_skybox_image(str path) any {
   if !is_dict(_sky_prefetch_img) { return nil }
   def im = _sky_prefetch_img
   def same = to_str(_sky_prefetch_path) == path
   _sky_prefetch_img = nil
   _sky_prefetch_path = ""
   if same { return im }
   img.free(im)
   nil
}

fn _discard_prefetched_skybox_image() {
   def im = _sky_prefetch_img
   _sky_prefetch_img = nil
   _sky_prefetch_path = ""
   if is_dict(im) { img.free(im) }
}

fn _load_skybox_source_tex(path, verbose) {
   if !osfs.is_file(path) {
      skybox_tex_id = -1
      skybox_spec_tex_id = -1
      skybox_enabled = false
      if verbose {
         terminal.log("skybox missing: " + path)
      }
      return -2
   }
   if str.endswith(str.lower(path), ".exr") {
      def cached_tex = texture_try_load_hdr_cached(path, true, 1, 10497, 33071)
      if cached_tex >= 0 {
         def stale = _take_prefetched_skybox_image(to_str(path))
         if is_dict(stale) { img.free(stale) }
         return cached_tex
      }
      mut exr_im = _take_prefetched_skybox_image(to_str(path))
      if !is_dict(exr_im) { exr_im = exr.load_hdr_path(path) }
      if exr_im && is_dict(exr_im) {
         return texture_upload_hdr(exr_im, path, true, true, 1, 10497, 33071)
      }
      if verbose {
         terminal.log("skybox exr decode failed: " + to_str(exr.last_error()))
      }
      return -1
   }
   texture_load_ex(path, 37, true, true, 1, 10497, 33071)
}

fn _install_skybox_tex(tex, visible) {
   skybox_tex_id = tex
   skybox_spec_tex_id = tex
   skybox_enabled = visible ? true : false
   true
}

fn _build_skybox_studio_env(env_w, env_h) {
   def studio_im = generate_studio_env_image(env_w, env_h)
   if studio_im && is_dict(studio_im) {
      def studio_tex = render_scene.upload_generated_texture(studio_im)
      if studio_tex >= 0 {
         compare_env_tex_id = studio_tex
         compare_env_spec_tex_id = studio_tex
      }
      if _env_keep_cpu_images() {
         compare_env_im_hold = studio_im
      } else {
         img.free(studio_im)
         compare_env_im_hold = nil
      }
   }
   true
}

fn _build_compare_reflect_env(env_w, env_h) {
   if !ui_profile.env_truthy_cached("NY_UI_ENABLE_COMPARE_REFLECT_SPEC") {
      return false
   }
   def compare_spec_im = generate_compare_reflect_env_image(env_w, env_h)
   if compare_spec_im && is_dict(compare_spec_im) {
      def compare_spec_tex = render_scene.upload_generated_texture(compare_spec_im)
      if compare_spec_tex >= 0 {
         compare_reflect_spec_tex_id = compare_spec_tex
         if _env_keep_cpu_images() {
            compare_reflect_env_im_hold = compare_spec_im
         } else {
            img.free(compare_spec_im)
            compare_reflect_env_im_hold = nil
         }
         return true
      }
      img.free(compare_spec_im)
   }
   false
}

fn _build_compare_visible_env(env_w, env_h) {
   def compare_visible_im = generate_compare_visible_env_image(env_w, env_h)
   if compare_visible_im && is_dict(compare_visible_im) {
      def compare_visible_tex = render_scene.upload_generated_texture(compare_visible_im)
      if compare_visible_tex >= 0 {
         compare_visible_env_tex_id = compare_visible_tex
      }
      if _env_keep_cpu_images() {
         compare_visible_env_im_hold = compare_visible_im
      } else {
         img.free(compare_visible_im)
         compare_visible_env_im_hold = nil
      }
      return compare_visible_tex >= 0
   }
   false
}

fn _build_neutral_env(env_w, env_h) {
   def neutral_im = generate_neutral_env_image(env_w, env_h)
   if neutral_im && is_dict(neutral_im) {
      def neutral_tex = render_scene.upload_generated_texture(neutral_im)
      if neutral_tex >= 0 {
         neutral_env_tex_id = neutral_tex
         neutral_env_spec_tex_id = neutral_tex
      }
      if _env_keep_cpu_images() {
         neutral_env_im_hold = neutral_im
      } else {
         img.free(neutral_im)
         neutral_env_im_hold = nil
      }
      return neutral_tex >= 0
   }
   false
}

fn build_generated_textures(studio=true, compare_visible=true, neutral=true, compare_reflect=false) bool {
   "Builds missing generated environment textures requested by the viewer world planner."
   ;; The browser 3D bridge accepts meshes and sun lighting, but cannot
   ;; upload a desktop IBL texture. Retrying every frame regenerates all
   ;; the pixels and leaves the same missing texture IDs.
   if comptime { os()=="web" } { return false }
   def env_w = ui_profile.generated_env_width(false, false)
   def env_h = max(1, env_w / 2)
   if bool(studio) && compare_env_tex_id < 0 { _build_skybox_studio_env(env_w, env_h) }
   if bool(compare_visible) && compare_visible_env_tex_id < 0 { _build_compare_visible_env(env_w, env_h) }
   if bool(neutral) && neutral_env_tex_id < 0 { _build_neutral_env(env_w, env_h) }
   if bool(compare_reflect) && compare_reflect_spec_tex_id < 0 { _build_compare_reflect_env(env_w, env_h) }
   true
}

fn load_skybox(visible=true, source="") {
   "Loads the viewer skybox and builds the derived environment textures."
   def verbose = ui_profile.env_truthy_cached("NY_UI_STARTUP_TRACE")
   def source_arg = ui_assets.skybox_source_arg(source)
   if ui_assets.skybox_source_is_off(source_arg) {
      _discard_prefetched_skybox_image()
      _reset_skybox_resources()
      skybox_enabled = false
      ui_profile.set_bool("NY_UI_PROOF_SKYBOX", false)
      if verbose { terminal.log("skybox disabled") }
      return false
   }
   if visible && source_arg.len > 0 {
      ui_profile.set_bool("NY_UI_PROOF_SKYBOX", true)
   }
   ;; An empty source and the legacy default-asset aliases use the generated
   ;; environment. External image skies are loaded only by an explicit path.
   if ui_assets.skybox_source_is_generated(source_arg) || ui_assets.skybox_source_is_default_asset(source_arg) {
      _discard_prefetched_skybox_image()
      _reset_skybox_resources()
      def ok = ensure_generated_skybox(visible)
      if verbose { terminal.log(ok ? "skybox generated: tex=" + to_str(skybox_tex_id) : "skybox generated failed") }
      return ok
   }
   def path = ui_assets.skybox_resolve_source_path(source_arg)
   _reset_skybox_resources()
   def tex = _load_skybox_source_tex(path, verbose)
   if tex == -2 {
      return false
   }
   if tex >= 0 {
      _install_skybox_tex(tex, visible)
      ;; Studio/neutral/compare environments are built on demand by the
      ;; engine's per-frame generated-env plan when a scene prefers one.
      ;; Building all of them here cost ~10 s on the first frame with a sky.
      if verbose {
         terminal.log("skybox loaded: tex=" + to_str(tex))
      }
      return true
   } else {
      skybox_tex_id = -1
      skybox_spec_tex_id = -1
      skybox_enabled = false
      if verbose {
         terminal.log("skybox load failed: " + path)
      }
   }
   false
}

fn _load_cloud_noise() {
   if spectrum.texture()<0 {
      def ptr pixels=spectrum.generate()
      if pixels {
         spectrum.install(texture_create_rgba(spectrum.SIZE,spectrum.SIZE,pixels))
         free(pixels)
      }
   }
   if weather.noise_texture()>=0 { return }
   def im=img.load(path.resolve_repo_asset("etc/assets/images/clouds.png"))
   if !im || !is_dict(im) { return }
   weather.use_noise(render_scene.upload_generated_texture(im,37,1,10497,10497,false))
   img.free(im)
}

mut int _lunar_albedo_tex= -1

fn lunar_albedo_texture() int { _lunar_albedo_tex>0 ? _lunar_albedo_tex : -1 }

fn release_lunar_albedo() {
   if spectrum.texture()>0 { texture_destroy(spectrum.texture()) }
   spectrum.install(-1)
   if _lunar_albedo_tex>0 { texture_destroy(_lunar_albedo_tex) }
   _lunar_albedo_tex= -1
}

fn _load_lunar_albedo() {
   if _lunar_albedo_tex>=0 || get_active_backend()!=BACKEND_VK { return }
   ;; Load before the frame starts. This is linear scalar data with clamped,
   ;; filtered mipmaps; its lifetime belongs to the engine environment.
   _lunar_albedo_tex=texture_load_ex(path.resolve_repo_asset("etc/assets/images/moon.png"),37,true,false,1,33071,33071,false)
}

fn load_atmosphere_probe() bool {
   "Provide indirect light for the procedural sky without an external image."
   if comptime { os()=="web" } { return false }
   game.backdrop_prepare()
   _load_cloud_noise()
   _load_lunar_albedo()
   def im=generate_env_image(4,128,64)
   if !im || !is_dict(im) { return false }
   def tex=render_scene.upload_generated_texture(im)
   img.free(im)
   if tex<0 { return false }
   _reset_skybox_texture_resources()
   _install_skybox_tex(tex,false)
}

fn ensure_generated_skybox(visible=true) {
   "Fill a missing environment without changing the capture mode or evicting other lighting textures."
   if skybox_tex_id >= 0 {
      return true
   }
   if comptime { os()=="web" } { return false }
   def env_w, env_h = ui_profile.generated_env_width(false, false), max(1, env_w / 2)
   mut im = compare_visible_env_im_hold && is_dict(compare_visible_env_im_hold) ? compare_visible_env_im_hold : 0
   def own_im = im ? false : true
   if !im {
      im = generate_compare_visible_env_image(env_w, env_h)
   }
   def tex = render_scene.upload_generated_texture(im)
   if tex < 0 {
      if own_im && im && is_dict(im) {
         img.free(im)
      }
      return false
   }
   skybox_tex_id = tex
   skybox_spec_tex_id = tex
   skybox_enabled = visible ? true : false
   if skybox_im_hold && is_dict(skybox_im_hold) {
      img.free(skybox_im_hold)
   }
   if _env_keep_cpu_images() {
      skybox_im_hold = own_im ? im : 0
   } else {
      if own_im && im && is_dict(im) { img.free(im) }
      skybox_im_hold = nil
   }
   true
}
