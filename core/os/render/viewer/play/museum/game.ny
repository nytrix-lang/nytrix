;; The Museum as an engine game: its scene recipes, the training range, the
;; HUD panels and the editor's Game section, handed to the engine through
;; engine/game.ny. Nothing in the engine imports this module; a host that
;; wants the Museum calls register() before it starts the engine or editor
;; (etc/labs/demo/game.ny, and etc/labs/editor.ny by default).
;;
;; Hooks take and return `any` (see engine/game.ny); each one casts and
;; forwards to the module that owns the behaviour.
;;
;; Run this file for the Museum alone: a smaller, quicker build without the
;; editor, for LAN play, captures, profiling and the browser. `--help` lists
;; the options.
;;   ny core/os/render/viewer/play/museum/game.ny --museum-lab
;;   ./make web core/os/render/viewer/play/museum/game.ny --out build/web/museum --assets etc/assets/models --assets etc/assets/themes --assets etc/assets/fonts --preload-all
module core.os.render.viewer.play.museum.game(hooks, register)
use core
use core.math.physics.bvh (low,high)
use core.os (exit)
use core.os.render.viewer.graphics.voxel.terrain as terrain
use core.os.render.viewer.play.museum.coop as coop
use core.os.args as args
use core.os.render.viewer.engine.game as engine_game
use core.os.render.viewer.engine.standalone as standalone
use core.os.render.viewer.play.museum.play as play
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.play.museum.session as session
use core.os.render.viewer.play.museum.panel as panel

fn _is_scene(any spec) any { route.is_scene(to_str(spec)) }

fn _title(any spec) any { route.title(to_str(spec)) }

fn _prepare(any spec,any live_ground) any { session.prepare(to_str(spec),bool(live_ground)) }

fn _scene_key(any spec,any live_ground) any {
   def str s=to_str(spec)
   ;; Only the cached hall scenes have a key; the rest regenerate on load.
   s==route.park || s==route.pieces || s==route.lab ? session.cache_key(s,bool(live_ground)) : ""
}

fn _startup() any {
   if args.flag("--museum-lab") || args.flag("--museum") { return route.lab }
   if args.flag("--museum-voxel") || args.flag("--museum-terrain") { return route.quarry }
   if args.flag("--museum-park") || args.flag("--museum-island") { return route.park }
   route.startup_scene("")
}

fn _info(any spec) any {
   def str s=to_str(spec)
   if !route.is_scene(s) { return {} }
   def bool range=s==route.quarry || s==route.park || s==route.pieces || s==route.lab
   {"playable":range,
      "practice":range,"lazy":s==route.quarry || s==route.park,
      "draw_ground":s==route.quarry,
      "entries":s==route.quarry ? ["Voxel Entry"] : range ? ["Terrain Entry","Lab Entry"] : [],
      "backdrop":s==route.park,
      ;; Metres the camera must reach, where the scene is larger than usual.
      "far":s==route.quarry ? 65536.0 : (s==route.park ? 9200.0 : 0.0),
      "frame_shot":true}
}

fn _previews() any { route.previews() }

fn _console(any cmd,any parts) any {
   if to_str(cmd)!="museum" { return {} }
   def list p=parts
   def str variant=to_str(p.get(1,""))
   if variant=="freeze" {
      terrain.freeze(!terrain.frozen())
      return {"log":[terrain.frozen() ? "Voxel streaming frozen" : "Voxel streaming resumed"]}
   }
   if variant=="tests" {
      mut list lines=[]
      for entry in route.previews() { lines=lines.append("load "+entry["spec"]) }
      return {"log":lines}
   }
   def str target=variant=="" ? route.lab : (variant=="island" ? route.park : (variant=="voxel" || variant=="terrain" ? route.quarry : "museum:"+variant))
   if !route.is_scene(target) {
      return {"log":["Use museum lab, museum terrain, museum island, museum pieces, museum motion, museum servo or museum tests"]}
   }
   {"load":target}
}

fn _panel(any scene) any { panel.draw(scene) coop.panel() 0 }

fn _generated() dict {
   def dict game=play.world_hooks()
   game["is_scene"]=_is_scene
   game["title"]=_title
   game["prepare"]=_prepare
   game["scene_key"]=_scene_key
   game["startup"]=_startup
   game["info"]=_info
   game["previews"]=_previews
   game["console"]=_console
   game
}

fn hooks() dict {
   "The editor attaches its Game section only when hosting the Museum."
   def dict game=_generated()
   game["panel"]=_panel
   game
}

fn register() {
   "Make the Museum the engine's game."
   engine_game.register(hooks())
}

fn _host_alone() int {
   "Host the Museum without the editor. In a browser, walk straight in."
   def dict mine=_generated()
   if comptime { os() == "web" } { mine["play"]=true }
   engine_game.register(mine)
   standalone.run()
}

#main { exit(_host_alone()) }
