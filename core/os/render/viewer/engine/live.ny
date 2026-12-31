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
;; On only with hot reload (`--hot`, `-hot` or NY_HOT=1, see core.os.hot).
;; NY_LIVE=0 turns off both the shader watch and the frame's reactions even
;; then; NYTRIX_HOT_OFF=1 turns off code swaps.
;; References:
;; - core.os.hot
;; - core.os.render.backend.vk.renderer
module core.os.render.viewer.engine.live(frame, enabled, on_shaders, shader_reloads, last, generator_key, set_render_wait)
use core
use core.common as cmn
use core.os.hot as hot
use core.os.fs as fs
use core.os (file_read)
use core.math.hash as digest
use core.os.path as ospath
use core.os.render.backend.vk.renderer as vk_renderer
use core.os.render.backend.vk.lighting.prepass as light_prepass
use core.os.render.backend.vk.effects.fxaa as fxaa
use core.os.render.backend.vk.effects.style as vk_style
use core.os.render.backend.vk.effects.temporal as taa
use core.os.render.backend.vk.effects.dof as dof

mut int _state=0 ;; 0 unset, 1 on, -1 off
mut list _shader_ids=[]
mut list _shader_hooks=[]
mut int _shader_reloads=0
mut str _last=""
mut list _render_wait=[]

fn set_render_wait(any wait) {
   "A threaded editor must finish the previous draw before replacing renderer resources."
   _render_wait=[wait]
   hot.on_reload(wait,"engine.render_wait")
}

mut bool _building=false
mut int _next_scan=0
mut int _pending_save=0

fn generator_key(str name) str {
   "Fingerprint the mesh builder and its scene adapter only when loading or swapping code."
   if name!="terrain" && name!="foliage" { return "" }
   mut str key=name
   for folder in ["graphics/geometry","engine/world/ground"] {
      def str path=ospath.resolve_repo_asset("core/os/render/viewer/"+folder+"/"+name+".ny")
      match file_read(path) {
         ok(source) -> { key+="|"+digest.sha256_hex(source) }
         err(code) -> { return "" }
      }
   }
   key
}

fn enabled() bool {
   "True unless NY_LIVE=0 or `--no-hot`."
   if _state==0 { _state=(cmn.env_falsey("NY_LIVE") || hot.disabled()) ? -1 : 1 }
   _state>0
}

fn last() str {
   "What the last live change did, for a status line."
   _last
}

fn shader_reloads() int { _shader_reloads }

fn on_shaders(any hook) {
   "Notify shader consumers once per save batch, including hosts without a Vulkan device."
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
   vk_style.release()
   light_prepass.release()
}

fn _reload_shaders() {
   def int t0=ticks()
   for wait in _render_wait { wait() }
   def bool ok=vk_renderer.reload_shaders()
   if ok { _release_passes() }
   _shader_reloads+=1
   for h in _shader_hooks { h() }
   def str ms=to_str(int(float(ticks()-t0)/1e6))
   _say(ok ? "shaders reloaded in "+ms+" ms" : "shader compile failed: fix and save again")
}

fn frame(int swapped) bool {
   "Drive file reloads and report status transitions once, even during a long code build."
   if !enabled() { return false }
   if _state==1 {
      _state=2
      _watch_shaders()
      hot.on_reload(fn() { _release_passes() }, "engine.passes")
   }
   mut bool event=false
   if swapped==2 && !_building {
      _say("building code…")
      event=true
   } elif swapped==1 || swapped== -1 {
      _say("code: "+hot.status())
      event=true
   }
   _building=swapped==2
   ;; Poll at 20 Hz instead of pumping the OS queue once per shader per
   ;; rendered frame. Coalesce editor writes and include-file saves.
   def int now=ticks()
   if now>=_next_scan {
      _next_scan=now+50000000
      if hot.any_changed(_shader_ids) { _pending_save=now+75000000 }
      if _pending_save>0 && now>=_pending_save {
         _pending_save=0
         _reload_shaders()
         event=true
      }
   }
   event
}
