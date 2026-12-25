;; Keywords: live edit hot reload shaders engine
;; Live editing for the engine, the editor and the game.
;;
;; The frame loop calls `frame(hot.step())`. `hot.step()` swaps in code
;; rebuilt from a saved .ny file and runs the reload hooks: the engine's own
;; (passes rebuild their pipelines, a game scene whose generator changed is
;; rebuilt in place around the player) and any a game adds with
;; `hot.on_reload`. `frame` then reloads saved GLSL: every file under the
;; shader folder is watched, and a save rebuilds the graphics pipelines
;; between two frames, with nothing else touched.
;;
;; On by default. NY_LIVE=0 turns off both the shader watch and the frame's
;; reactions; NYTRIX_HOT_OFF=1 turns off code swaps (see core.os.hot).
;; References:
;; - core.os.hot
;; - core.os.render.backend.vk.renderer
module core.os.render.viewer.engine.live(frame, enabled, on_shaders, shader_reloads, last)
use core
use core.common as cmn
use core.os.hot as hot
use core.os.fs as fs
use core.os.path as ospath
use core.os.render.backend.vk.renderer as vk_renderer
use core.os.render.backend.vk.lighting.prepass as light_prepass
use core.os.render.backend.vk.effects.fxaa as fxaa
use core.os.render.backend.vk.effects.temporal as taa
use core.os.render.backend.vk.effects.dof as dof

mut int _state=0          ;; 0 unset, 1 on, -1 off
mut list _shader_ids=[]
mut list _shader_hooks=[]
mut int _shader_reloads=0
mut str _last=""

fn enabled() bool {
   "True unless NY_LIVE=0."
   if _state==0 { _state=cmn.env_falsey("NY_LIVE") ? -1 : 1 }
   _state>0
}

fn last() str {
   "What the last live change did, for a status line."
   _last
}

fn shader_reloads() int { _shader_reloads }

fn on_shaders(any hook) {
   "Run `hook()` after the graphics pipelines were rebuilt from saved shaders."
   _shader_hooks=_shader_hooks.append(hook)
}

fn _shader_dir() str {
   def str env=cmn.env_trim("NY_UI_SHADER_DIR")
   if env.len>0 && fs.is_dir(env) { return env }
   ospath.resolve_repo_asset("etc/assets/shaders")
}

fn _watch_shaders() {
   def str dir=_shader_dir()
   if dir.len==0 || !fs.is_dir(dir) { return }
   mut list paths=[]
   for name in fs.list_dir(dir) {
      def str n=to_str(name)
      if n.endswith(".glsl") { paths=paths.append(ospath.join(dir,n)) }
   }
   _shader_ids=hot.watch_all(paths)
}

fn _say(str text) {
   _last=text
   print("[live] "+text)
}

fn _release_passes() {
   ;; Passes whose shaders are Ny strings or GLSL files rebuild on next use.
   fxaa.release()
   taa.release()
   dof.release()
   light_prepass.release()
}

fn _reload_shaders() {
   def int t0=ticks()
   def bool ok=vk_renderer.reload_shaders()
   _release_passes()
   _shader_reloads+=1
   for h in _shader_hooks { h() }
   def str ms=to_str(int(float(ticks()-t0)/1e6))
   _say(ok ? "shaders reloaded in "+ms+" ms" : "shader compile failed: fix and save again")
}

fn frame(int swapped) {
   "Call once a frame with hot.step()'s result."
   if !enabled() { return }
   if _state==1 {
      _state=2
      _watch_shaders()
      hot.on_reload(fn() { _release_passes() }, "engine.passes")
   }
   if swapped==1 { _say("code: "+hot.status()) }
   elif swapped== -1 { _say("code: "+hot.status()) }
   if hot.any_changed(_shader_ids) { _reload_shaders() }
}
