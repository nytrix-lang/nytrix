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
use core.os.args as args
use core.os.render.viewer.environment.ocean as ocean
use core.os.render.viewer.engine.world.plan as plan
use core.os.render.viewer.engine.game as engine_game
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.museum.session as session
use core.os.render.viewer.museum.panel as panel
use core.os.render.viewer.engine.world.training as training
use core.os.render.viewer.engine.world.rangeview as rangeview
use core.os.render.viewer.engine.world.hud as hud
use core.os.render.viewer.engine.world.island as island
use core.os.render.viewer.engine.world.meadow as meadow
use core.os.sound.game as game_audio
use core.os.render.viewer.engine.world.practice as tuning
use core.os.render.viewer.engine.world.effects as effects
use core.os.render.viewer.engine.world.platforms as platforms
use core.os.render.viewer.engine.world.portals as portals
use core.os.render.viewer.engine.world.ropes as ropes
use core.os.render.viewer.engine.world.pickups as pickups
use core.os.render.viewer.engine.world.sandbox as lab
use core.os.render.viewer.engine.world.attachments as attach
use core.os.render.viewer.engine.world.doors as doors
use core.os.render.viewer.engine.world.streaming as streaming
use core.os.render.viewer.environment.weather as weather

;; ---- Scenes ---------------------------------------------------------------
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
   if args.flag("--museum-terrain") || args.flag("--museum-park") { return route.park }
   route.startup_scene("")
}

fn _info(any spec) any {
   def str s=to_str(spec)
   if !route.is_scene(s) { return {} }
   def bool range=s==route.park || s==route.pieces || s==route.lab
   {"playable":range,
      "practice":range,
      "peer":s==route.lab ? route.park : (s==route.park ? route.lab : ""),
      "entries":range ? ["Terrain Entry","Lab Entry"] : [],
      "backdrop":s==route.park,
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
   def str target=variant=="" ? route.lab : (variant=="terrain" ? route.park : "museum:"+variant)
   if !route.is_scene(target) {
      return {"log":["Use museum lab, museum terrain, museum pieces, museum motion, museum servo or museum tests"]}
   }
   {"load":target}
}

;; ---- World ----------------------------------------------------------------
;; The scene the play hooks run in, from the last traversal() call (every
;; practice frame): the debug lab has its own fixtures and water.
mut bool _in_lab=false

fn _water(any x,any y,any z) any {
   if _in_lab { return plan.pool_level(float(x),float(z)) }
   island.water(float(x),float(y),float(z))+ocean.displacement(float(x),float(z))
}

fn _ground(any x,any z) any { island.ground(float(x),float(z)) }

fn _outside(any x,any z) any { island.outside(float(x),float(z)) }

;; Both play scenes are open to daylight.
fn _indoors(any x,any y,any z) any { false }

fn _underground(any x,any y,any z) any {
   ;; The halls (museum, training wing) are the lab's; the terrain has none.
   island.halls()
}

fn _play_surface(any x,any y,any z) any { island.surface(float(x),float(y),float(z)) }

;; ---- Play -----------------------------------------------------------------
fn _play_start() any {
   ;; Snapshot the exhibits before the player binds.
   rangeview.prepare()
   game_audio.prepare()
   0
}

fn _update(any state,any body,any eye,any q,any tree,any sim,any dt) any {
   training.update(state,body,eye,q,tree,sim,float(dt))
   if !_in_lab { streaming.update(tree,float(body["x"]),float(body["z"])) }
   ;; The ear follows the view; the room estimate follows the ear.
   def f64 a=float(body["yaw"])*0.01745329252,pitch=float(body["pitch"])*0.01745329252
   game_audio.listen(tree,eye,[sin(a)*cos(pitch),sin(pitch),-cos(a)*cos(pitch)],[cos(a),0.0,sin(a)],float(dt))
   0
}

fn _background(any d,any body,any dt,any fallen) any { training.background(d,body,float(dt),bool(fallen)) 0 }

fn _punch(any d,any dt) any { training.punch(d,float(dt)) }

fn _resolve_shot(any state,any body,any q,any tree) any { training.resolve_shot(state,body,q,tree) 0 }

fn _recall(any d,any body,any sim) any { pickups.recall(d,body,sim) }

fn _cross(any d,any body,any sim,any q,any tree,any dt) any { lab.cross(d,body,sim,q,tree,float(dt)) }
mut dict _lab_fixtures={}
mut dict _park_fixtures={}

fn _traversal(any spec) any {
   portals.use_scene(to_str(spec))
   def bool is_lab=to_str(spec)==route.lab || to_str(spec)==route.pieces
   _in_lab=is_lab
   island.set_halls(_in_lab)
   ropes.use_scene(_in_lab ? "lab" : "park")
   if is_lab && _lab_fixtures.len>0 { return _lab_fixtures }
   if !is_lab && _park_fixtures.len>0 { return _park_fixtures }
   def fixtures={"ropes":ropes.anchors(),"ladders":ropes.ladders(),"zips":ropes.zips(),"poles":ropes.poles(),"lab":_in_lab}
   if is_lab { _lab_fixtures=fixtures } else { _park_fixtures=fixtures }
   fixtures
}

fn _optic(any d,any slot) any { attach.optic_kind(d,int(slot)) }

fn _platforms(any state,any body,any nodes,any q,any dt) any { platforms.update(state,body,nodes,q,float(dt)) 0 }

fn _platforms_after(any state,any body) any { platforms.after(state,body) 0 }

fn _mine_context(any state,any body,any sim,any eye,any forward) any {
   training.mine_context(state,body,sim,eye,forward)
}

fn _environment(f64 x,f64 y,f64 z,bool outdoors,bool submerged,f64 dt) {
   game_audio.environment(x,y,z,outdoors,submerged,outdoors ? island.shore(x,z) : [0.0,0.0,1.0],
      weather.speed(),weather.coverage(),tuning.mix_gain*tuning.ambience_gain,dt)
}

fn _play_frame(any state,any body,any practice,any dt) any {
   if !state.contains("heard") { state["heard"]=dict(16) }
   game_audio.events(body,state.get("drill",{}),state["heard"],int(state.get("sprung",0)),
      effects.bounces()>0 ? effects.bounce_speed() : -1.0,tuning.mix_gain*tuning.effects_gain,state.get("vitals",{}),float(dt))
   _environment(float(body["x"]),float(body["y"]),float(body["z"]),bool(practice),float(body.get("water_depth",0.0))>1.64,float(dt))
   0
}

fn _drift(any eye,any dt) any {
   def list e=eye
   _environment(float(e[0]),float(e[1]),float(e[2]),true,false,float(dt))
   0
}

fn _keypad(any d,any code) any { doors.try_code(d,to_str(code)) }

;; ---- Draw -----------------------------------------------------------------
fn _draw_world(any state,any world) any {
   platforms.draw(state,world)
   rangeview.draw(state,world)
   portals.draw(state,world)
   0
}

fn _draw_shadow(any scene,any world) any {
   portals.cast(world)
   rangeview.cast_player(scene,scene["physics"],world)
   0
}

fn _apertures(any state) any { portals.views(state) }

fn _view_link(any state,any eye) any { portals.view_link(state,eye) }

fn _straddle(any state) any { portals.straddle(state) }

fn _draw_held(any state,any world) any { rangeview.draw_held(state,world) 0 }

fn _scope_pass(any state) any { rangeview.subview(state) }

fn _scope_overlay(any state,any req) any {
   rangeview.subview_done(state,req)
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
      float(a[7]),float(a[8]),float(a[9]),float(a[10]),int(a[11]),a.len>12 && bool(a[12]))
}

fn _release_play() any {
   _lab_fixtures={} _park_fixtures={}
   ropes.release()
   ocean.reset()
   streaming.release()
   rangeview.release()
   platforms.release()
   0
}

fn _release_gpu() any { meadow.release() portals.release() 0 }

fn _panel(any scene) any { panel.draw(scene) 0 }

;; Hook names stay unique across modules: one that another module also uses
;; for a variable or function is stored without its calling convention, and
;; every argument after the first arrives empty.
fn hooks() dict {
   "The Museum's hook table for engine.game.register."
   {"name":"Museum",
      "is_scene":_is_scene,"title":_title,"prepare":_prepare,"scene_key":_scene_key,"startup":_startup,"info":_info,
      "previews":_previews,"console":_console,
      "water":_water,"ground":_ground,"outside":_outside,"indoors":_indoors,"underground":_underground,"surface":_play_surface,
      "start":_play_start,"update":_update,"background":_background,"punch":_punch,
      "resolve_shot":_resolve_shot,"recall":_recall,"cross":_cross,"traversal":_traversal,
      "optic":_optic,"platforms":_platforms,"platforms_after":_platforms_after,
      "mine_context":_mine_context,"frame":_play_frame,"drift":_drift,"keypad":_keypad,
      "apertures":_apertures,"draw_world":_draw_world,"draw_held":_draw_held,"view_link":_view_link,"straddle":_straddle,"draw_shadow":_draw_shadow,"subview":_scope_pass,"subview_done":_scope_overlay,"hud":_hud,"inspect_pick":_inspect_pick,"inspect_step":_inspect_step,
      "wheel_pick":_wheel_pick,"backdrop_prepare":_backdrop_prepare,"backdrop_ready":_backdrop_ready,
      "sky_frame":_sky_frame,"backdrop_draw":_backdrop_draw,"release_play":_release_play,
      "release_gpu":_release_gpu,"panel":_panel}
}

fn register() {
   "Make the Museum the engine's game."
   engine_game.register(hooks())
}
