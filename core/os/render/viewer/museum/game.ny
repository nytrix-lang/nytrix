;; The Museum as an engine game: its scene recipes, the training range, the
;; HUD panels and the editor's Game section, handed to the engine through
;; engine/game.ny. Nothing in the engine imports this module; a host that
;; wants the Museum calls register() before it starts the engine or editor
;; (etc/labs/demo/game.ny, and etc/labs/editor.ny by default).
;;
;; Hooks take and return `any` (see engine/game.ny); each one casts and
;; forwards to the module that owns the behaviour.
module core.os.render.viewer.museum.game(hooks, register)
use core
use core.math (sin,cos)
use core.os.render.viewer.engine.game as engine_game
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.museum.session as session
use core.os.render.viewer.museum.panel as panel
use core.os.render.viewer.engine.world.training as training
use core.os.render.viewer.engine.world.rangeview as rangeview
use core.os.render.viewer.engine.world.hud as hud
use core.os.render.viewer.engine.world.island as island
use core.os.render.viewer.engine.world.meadow as meadow
use core.os.render.viewer.engine.world.ambience as ambience
use core.os.render.viewer.engine.world.foley as foley
use core.os.render.viewer.engine.world.platforms as platforms
use core.os.render.viewer.engine.world.ropes as ropes
use core.os.render.viewer.engine.world.pickups as pickups
use core.os.render.viewer.engine.world.sandbox as lab
use core.os.render.viewer.engine.world.attachments as attach
use core.os.render.viewer.engine.world.doors as doors
use core.os.render.viewer.engine.world.streaming as streaming
use core.os.render.viewer.engine.world.acoustics as acoustics

;; ---- Scenes ---------------------------------------------------------------

fn _is_scene(any spec) any { route.is_scene(to_str(spec)) }

fn _title(any spec) any { route.title(to_str(spec)) }

fn _prepare(any spec,any live_ground) any { session.prepare(to_str(spec),bool(live_ground)) }

fn _scene_key(any spec,any live_ground) any {
   def str s=to_str(spec)
   ;; Only the cached hall scenes have a key; the rest regenerate on load.
   s==route.park || s==route.pieces || s==route.chamber || s==route.lab ? session.cache_key(s,bool(live_ground)) : ""
}

fn _startup() any { route.startup_scene("") }

fn _info(any spec) any {
   def str s=to_str(spec)
   if !route.is_scene(s) { return {} }
   def bool range=s==route.park || s==route.pieces || s==route.lab
   {"playable":range || s==route.chamber,
    "practice":range,
    "entries":range ? ["Museum Entry","Lab Entry"] : [],
    "backdrop":s==route.park || s==route.pieces,
    "frame_shot":true}
}

fn _previews() any { route.previews() }

fn _console(any cmd,any parts) any {
   if to_str(cmd)!="museum" { return {} }
   def list p=parts
   def str variant=to_str(p.get(1,""))
   if variant=="tests" {
      mut list lines=[]
      for entry in route.previews() { lines=lines.append("load "+entry["spec"]) }
      return {"log":lines}
   }
   def str target=variant=="" ? route.park : "museum:"+variant
   if !route.is_scene(target) {
      return {"log":["Use museum, museum pieces, museum chamber, museum motion, museum servo or museum tests"]}
   }
   {"load":target}
}

;; ---- World ----------------------------------------------------------------

fn _water(any x,any y,any z) any { island.water(float(x),float(y),float(z)) }

fn _ground(any x,any z) any { island.ground(float(x),float(z)) }

fn _outside(any x,any z) any { island.outside(float(x),float(z)) }

;; The buried halls: no sunlight below -3 m outside the hatch shaft.
fn _indoors(any x,any y,any z) any {
   def f64 ex=float(x),ey=float(y),ez=float(z)
   ey< -3.0 && island.bunker(ex,ez)<0.5 && (ex+3.0)*(ex+3.0)+(ez+10.1)*(ez+10.1)>9.0
}

;; The halls and the hatch shaft into them.
fn _underground(any x,any y,any z) any {
   def f64 ex=float(x),ez=float(z)
   island.bunker(ex,ez)<0.5 || (ex+3.0)*(ex+3.0)+(ez+10.1)*(ez+10.1)<=9.0
}

fn _surface(any x,any y,any z) any { island.surface(float(x),float(y),float(z)) }

;; ---- Play -----------------------------------------------------------------

fn _start() any {
   ;; Snapshot the exhibits before the player binds.
   rangeview.prepare()
   foley.prepare()
   ambience.prepare()
   0
}

fn _update(any state,any body,any eye,any q,any tree,any sim,any dt) any {
   training.update(state,body,eye,q,tree,sim,float(dt))
   streaming.update(tree,float(body["x"]),float(body["z"]))
   ;; The ear follows the view; the room estimate follows the ear.
   def f64 a=float(body["yaw"])*0.01745329252,pitch=float(body["pitch"])*0.01745329252
   acoustics.listen(tree,eye,[sin(a)*cos(pitch),sin(pitch),-cos(a)*cos(pitch)],[cos(a),0.0,sin(a)],float(dt))
   0
}

fn _background(any d,any body,any dt,any fallen) any { training.background(d,body,float(dt),bool(fallen)) 0 }

fn _punch(any d,any dt) any { training.punch(d,float(dt)) }

fn _resolve_shot(any state,any body,any q,any tree) any { training.resolve_shot(state,body,q,tree) 0 }

fn _recall(any d,any body,any sim) any { pickups.recall(d,body,sim) }

fn _cross(any d,any body,any sim,any q,any tree,any dt) any { lab.cross(d,body,sim,q,tree,float(dt)) }

fn _traversal() any {
   {"ropes":ropes.anchors(),"ladders":ropes.ladders(),"zips":ropes.zips(),"poles":ropes.poles()}
}

fn _optic(any d,any slot) any { attach.optic_kind(d,int(slot)) }

fn _platforms(any state,any body,any nodes,any q,any dt) any { platforms.update(state,body,nodes,q,float(dt)) 0 }

fn _platforms_after(any state,any body) any { platforms.after(state,body) 0 }

fn _mine_context(any state,any body,any sim,any eye,any forward) any {
   training.mine_context(state,body,sim,eye,forward)
}

fn _frame(any state,any body,any practice,any dt) any {
   foley.update(state)
   ambience.update(body,bool(practice),float(dt))
   0
}

fn _drift(any eye,any dt) any {
   def list e=eye
   ambience.update({"x":e[0],"y":e[1],"z":e[2]},true,float(dt))
   0
}

fn _keypad(any d,any code) any { doors.try_code(d,to_str(code)) }

;; ---- Draw -----------------------------------------------------------------

fn _draw_world(any state,any world) any {
   platforms.draw(state,world)
   rangeview.draw(state,world)
   0
}

fn _hud(any state,any font,any big,any w,any h,any free,any vp) any {
   hud.draw(state,font,big,float(w),float(h),bool(free),vp)
   0
}

fn _inspect_pick(any state) any { hud.inspect_pick(state) }

fn _inspect_step(any state,any sx,any sy) any { hud.inspect_step(state,int(sx),int(sy)) }

fn _wheel_pick(any state) any { hud.wheel_pick(state) }

fn _backdrop_prepare() any { meadow.prepare() }

fn _backdrop_ready(any scene) any { meadow.ready(scene) }

fn _sky_frame(any x,any y,any z) any { meadow.sky_frame(float(x),float(y),float(z)) }

fn _backdrop_draw(any args) any {
   def list a=args
   meadow.draw(a[0],float(a[1]),float(a[2]),float(a[3]),float(a[4]),float(a[5]),float(a[6]),
      float(a[7]),float(a[8]),float(a[9]),float(a[10]),int(a[11]))
}

fn _release_play() any {
   streaming.release()
   rangeview.release()
   platforms.release()
   foley.close()
   ambience.close()
   0
}

fn _release_gpu() any { meadow.release() 0 }

fn _panel(any scene) any { panel.draw(scene) 0 }

fn hooks() dict {
   "The Museum's hook table for engine.game.register."
   {"name":"Museum",
    "is_scene":_is_scene,"title":_title,"prepare":_prepare,"scene_key":_scene_key,"startup":_startup,"info":_info,
    "previews":_previews,"console":_console,
    "water":_water,"ground":_ground,"outside":_outside,"indoors":_indoors,"underground":_underground,"surface":_surface,
    "start":_start,"update":_update,"background":_background,"punch":_punch,
    "resolve_shot":_resolve_shot,"recall":_recall,"cross":_cross,"traversal":_traversal,
    "optic":_optic,"platforms":_platforms,"platforms_after":_platforms_after,
    "mine_context":_mine_context,"frame":_frame,"drift":_drift,"keypad":_keypad,
    "draw_world":_draw_world,"hud":_hud,"inspect_pick":_inspect_pick,"inspect_step":_inspect_step,
    "wheel_pick":_wheel_pick,"backdrop_prepare":_backdrop_prepare,"backdrop_ready":_backdrop_ready,
    "sky_frame":_sky_frame,"backdrop_draw":_backdrop_draw,"release_play":_release_play,
    "release_gpu":_release_gpu,"panel":_panel}
}

fn register() {
   "Make the Museum the engine's game."
   engine_game.register(hooks())
}
