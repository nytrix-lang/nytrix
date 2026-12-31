;; Shared simulation and presentation hooks. The host chooses how scenes
;; are supplied and whether to attach the editor panel.
module core.os.render.viewer.play.museum.play(world_hooks)
use core
use core.os.render.viewer.engine.world.player.practice as practice
use core.os.render.viewer.play.museum.listener as listener
use core.os.render.viewer.play.museum.effectshall as effectshall
use core.os.render.viewer.engine.world.exhibits.sandpit as sandpit
use core.os.render.viewer.engine.world.pieces as pieces
use core.os.render.viewer.graphics.effects.style as scene_style
use core.os.render.viewer.engine.world.ground.sculpt as sculpt
use core.os.render.viewer.graphics.geometry.relief as relief
use core.os.render.viewer.play.museum.voxel as voxel
use core.os.render.viewer.play.museum.rally as rally
use core.os.render.viewer.play.museum.lenses as lenses
use core.os.render.viewer.play.museum.dynamics as dynamics
use core.os.render.viewer.play.museum.live as live
use core.os.render.viewer.play.museum.tour as tour
use core.os.render.viewer.play.museum.coop as coop
use core.os.render.viewer.play.museum.trench as trench
use core.math (sin,cos)
use core.os (ticks)
use core.os.render.viewer.graphics.environment.ocean as ocean
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.graphics.visibility.rooms as rooms
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.engine.world.range.training as training
use core.os.render.viewer.engine.world.player.mining as mining
use core.os.render.viewer.engine.world.ground.wet as wet
use core.os.render.viewer.engine.world.range.rangeview as rangeview
use core.os.render.viewer.engine.world.player.hud as hud
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.ground.meadow as meadow
use core.os.sound.game as game_audio
use core.os.sound.game.stems as music
use core.os.render.viewer.engine.world.player.practice as tuning
use core.os.render.viewer.engine.world.parts.effects as effects
use core.os.render.viewer.engine.world.parts.platforms as platforms
use core.os.render.viewer.engine.world.parts.portals as portals
use core.os.render.viewer.engine.world.parts.ropes as ropes
use core.os.render.viewer.engine.world.player.pickups as pickups
use core.os.render.viewer.engine.world.exhibits.sandbox as lab
use core.os.render.viewer.engine.world.weapons.attachments as attach
use core.os.render.viewer.engine.world.parts.doors as doors
use core.os.render.viewer.engine.world.ground.streaming as streaming
use core.os.render.viewer.graphics.environment.weather as weather

mut bool _quarry_active=false

;; ---- World ----------------------------------------------------------------
;; The scene the play hooks run in, from the last traversal() call (every
;; practice frame): the debug lab has its own fixtures and water.
mut bool _in_lab=false

fn _water(any x,any y,any z) any {
   if _quarry_active { return voxel.water(float(x),float(z),float(y)) }
   if _in_lab { return plan.pool_level(float(x),float(z)) }
   island.water(float(x),float(y),float(z))+ocean.displacement(float(x),float(z))
}

fn _ear(list eye,list volumes=[]) dict {
   def f64 level=_quarry_active ? voxel.water(float(eye[0]),float(eye[2]),float(eye[1])) : island.sea
   listener.sample(eye,_in_lab,_quarry_active,level,volumes)
}

fn _ground(any x,any z) any { island.ground(float(x),float(z)) }

;; The island's height guard does not apply over the Quarry's own ground.
fn _outside(any x,any z) any { _quarry_active ? 0.0 : island.outside(float(x),float(z)) }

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
   coop.start()
   tour.start(727)
   rangeview.prepare()
   game_audio.prepare(!_in_lab,!_quarry_active)
   if game_audio.enabled() { music.prepare() }
   0
}

fn _update(any state,any body,any eye,any q,any tree,any sim,any dt) any {
   body["voxel_ground"]=_quarry_active
   state["landscape"]=!_quarry_active && !_in_lab
   training.update(state,body,eye,q,tree,sim,float(dt))
   if _quarry_active {
      voxel.keep(body) voxel.step(tree,float(body["x"]),float(body["z"]),float(body.get("vy",0.0)))
      voxel.falls(eye,float(dt))
   }
   elif _in_lab {
      ropes.advance(body,float(dt))
      def f64 x=body["x"],y=body["y"],z=body["z"]
      dynamics.advance(x,y,z,float(dt))
      lenses.update(x,y,z,float(dt))
   }
   else {
      streaming.update(tree,float(body["x"]),float(body["z"]))
      trench.update(state,body,float(dt))
   }
   def f64 level=float(_water(body["x"],body["y"],body["z"]))
   wet.step(state,body,eye,level,float(dt))
   ;; The chase camera and the swimmer can be on opposite sides of the surface.
   def ear=_ear(eye,state.get("liquid_volumes",[]))
   state["ear_water"]=ear
   state["ear_depth"]=ear["depth"]
   body["ear_depth"]=state["ear_depth"]
   ;; The camera may be high above a swimmer in a local current.
   def flow=listener.flow([body["x"],body["y"],body["z"]],_in_lab,_quarry_active,
      _quarry_active ? level : island.sea,state.get("liquid_volumes",[]))
   body["current_x"]=float(state.get("liquid_vx",flow[0]))
   body["current_z"]=float(state.get("liquid_vz",flow[2]))
   if !game_audio.enabled() { return 0 }
   ;; The ear follows the view; the room estimate follows the ear.
   def f64 a=float(body["yaw"])*0.01745329252,pitch=float(body["pitch"])*0.01745329252
   game_audio.listen(tree,eye,[sin(a)*cos(pitch),sin(pitch),-cos(a)*cos(pitch)],[cos(a),0.0,sin(a)],float(dt))
   0
}

fn _background(any d,any body,any dt,any fallen) any { training.background(d,body,float(dt),bool(fallen)) 0 }

fn _punch(any d,any dt) any { training.punch(d,float(dt)) }

fn _resolve_shot(any state,any body,any q,any tree) any {
   def dict d=state["drill"]
   def int shots=int(d.get("shots",0))
   training.resolve_shot(state,body,q,tree)
   if _in_lab && dynamics.active()>=0 && int(d.get("shots",0))!=shots && !d.get("blocked",false) {
      for point in d["ends"] { _=dynamics.strike(d["muzzle"],point) }
   }
   0
}

fn _recall(any d,any body,any sim) any { pickups.recall(d,body,sim) }

fn _cross(any d,any body,any sim,any q,any tree,any dt) any { lab.cross(d,body,sim,q,tree,float(dt)) }
mut dict _lab_fixtures={}
mut dict _park_fixtures={}

fn _traversal(any spec) any {
   def bool is_lab=to_str(spec)==route.lab || to_str(spec)==route.pieces
   _quarry_active=to_str(spec)==route.quarry
   if _in_lab && !is_lab { lenses.leave() dynamics.release() }
   _in_lab=is_lab
   island.set_halls(_in_lab)
   ;; Asked for every step: build only on arrival, or the rooms lose their place.
   if _in_lab { if rooms.total()==0 { rooms.build(plan.rooms()) } } else { rooms.forget() }
   if _quarry_active { return {"ropes":[],"ladders":[],"zips":[],"poles":[],"lab":false} }
   ropes.use_scene(_in_lab ? "lab" : "park")
   if is_lab && _lab_fixtures.len>0 { return _lab_fixtures }
   if !is_lab && _park_fixtures.len>0 { return _park_fixtures }
   def fixtures={"ropes":ropes.anchors(),"ladders":ropes.ladders(),"zips":ropes.zips(),"poles":ropes.poles(),"lab":_in_lab}
   if is_lab { fixtures["beams"]=plan.beams() fixtures["bars"]=plan.bars() _lab_fixtures=fixtures } else { _park_fixtures=fixtures }
   fixtures
}

fn _optic(any d,any slot) any { attach.optic_kind(d,int(slot)) }

fn _vehicle(any state,any body,any sim,any q,any tree,any dt) any {
   if !state.contains("drill") { return false }
   rally.update(state,body,sim,q,tree,float(dt))
}

fn _platforms(any state,any body,any nodes,any q,any dt) any { platforms.update(state,body,nodes,q,float(dt)) 0 }

fn _platforms_after(any state,any body) any { platforms.after(state,body) 0 }

fn _mine_context(any state,any body,any sim,any eye,any forward) any {
   mining.mine_context(state,body,sim,eye,forward)
}

mut f64 _heard=0.0
mut int _grove_x= -10000000,_grove_z= -10000000
mut bool _wooded=false

fn _habitat(f64 x,f64 z,list coast) str {
   if _quarry_active { return "quarry" }
   if _in_lab { return "lab" }
   if coast.len==0 { return "bare" }
   if float(coast[0])>=32.0 { return "coast" }
   ;; Query the actual generated stand only on changing tree cells.
   def int col=island.lattice_column(x),row=island.lattice_row(z)
   if col!=_grove_x || row!=_grove_z {
      _grove_x=col _grove_z=row
      mut int count=0
      for i in range(9) { if island.tree(col+i%3-1,row+i/3-1).len>0 { count+=1 } }
      _wooded=count>=3
   }
   _wooded ? "forest" : "grass"
}

fn _environment(f64 x,f64 y,f64 z,bool outdoors,dict water,f64 dt) {
   def f64 depth=float(water["depth"])
   def bool submerged=water["inside"]
   if _quarry_active || _heard>0.0 {
      def f64 now=weather.advance(ticks()),cover=_quarry_active ? weather.local_cover(x,z) : 0.0,wet=(cover-0.70)/0.20
      game_audio.storm(wet<0.0 ? 0.0 : (wet>1.0 ? 1.0 : wet),voxel.roofed(x,y+1.5,z),
         _heard>0.0 && _quarry_active ? weather.strike(_heard,now,cover) : [],tuning.mix_gain*tuning.ambience_gain,dt)
      _heard=_quarry_active ? now : (now>_heard+6.0 ? 0.0 : _heard)
   }
   def bool open=outdoors && !_in_lab && (!_quarry_active || !voxel.roofed(x,y+1.5,z))
   def coast=open && !_quarry_active && !submerged ? island.shore(x,z) : []
   def str habitat=_habitat(x,z,coast)
   game_audio.environment(x,y,z,open,submerged,coast,
      weather.speed(),_quarry_active ? weather.local_cover(x,z) : weather.coverage(),tuning.mix_gain*tuning.ambience_gain,dt,depth,daylight.clock_hour,habitat,water)
}

fn _play_frame(any state,any body,any practice,any dt) any {
   if !game_audio.enabled() { return 0 }
   if !state.contains("heard") { state["heard"]=dict(16) }
   music.update(state,tuning.mix_gain,float(state.get("ear_depth",0.0)),float(dt))
   game_audio.events(body,state.get("drill",{}),state["heard"],int(state.get("sprung",0)),
      effects.bounces()>0 ? effects.bounce_speed() : -1.0,tuning.mix_gain*tuning.effects_gain,state.get("vitals",{}),float(dt))
   _environment(float(body["x"]),float(body["y"]),float(body["z"]),bool(practice),state.get("ear_water",{"inside":false,"depth":0.0}),float(dt))
   0
}

fn _drift(any eye,any dt) any {
   if !game_audio.enabled() { return 0 }
   def list e=eye
   _environment(float(e[0]),float(e[1]),float(e[2]),true,_ear(e),float(dt))
   0
}

fn _keypad(any d,any code) any { doors.try_code(d,to_str(code)) }

;; ---- Draw -----------------------------------------------------------------
fn _museum_ground_pass(any state,any world) any {
   if _quarry_active { voxel.draw_ground(state,world) }
   0
}

fn _museum_water_pass(any state,any world) any {
   ;; Without a transform it only answers whether any water is in view.
   if !_quarry_active { return 0 }
   is_list(world) ? voxel.draw_water(state,world) : voxel.draw_water(state,[],true)
}

fn _draw_world(any state,any world) any {
   if _in_lab { rooms.place(world) }
   if _quarry_active {
      voxel.draw(state,world)
      ;; Keep the empty-hand mining path cheap. Equipped tools and spent
      ;; magazines still belong to the same player after a crossing.
      def drill=state.get("drill",{})
      if int(drill.get("held",-1))>=0 || drill.get("loose",{}).get("items",[]).len>0 { rangeview.draw(state,world) }
      else { rangeview.draw_block(state) }
   }
   else {
      platforms.draw(state,world)
      if !_in_lab { sculpt.outline(state.get("drill",{}).get("mine_aim",{})) }
      if !state.get("driving",false) { rangeview.draw(state,world) }
      if _in_lab { live.draw(world) rally.draw(state,world,false) }
   }
   if !_in_lab && !_quarry_active { trench.draw(world) }
   coop.draw(_quarry_active ? route.quarry : (_in_lab ? route.lab : route.park),world)
   if !state.get("driving",false) { rangeview.veils(state,world) }
   0
}

fn _draw_shadow(any scene,any world) any {
   if _in_lab { rally.draw(scene["physics"],world,true) }
   rangeview.cast_player(scene,scene["physics"],world)
   0
}

fn _apertures(any state) any { portals.views(state) }

fn _draw_held(any state,any world) any { if !state.get("driving",false) { rangeview.draw_held(state,world) } 0 }

fn _scope_pass(any state) any { rangeview.subview(state) }

fn _crisp_pass(any step) any { rangeview.crisp(int(step)) ? 1 : 0 }

fn _scope_overlay(any state,any req) any {
   rangeview.subview_done(state,req)
   0
}

fn _hud(any state,any font,any big,any w,any h,any free,any vp) any {
   if _in_lab && rally.hud(state,int(font),float(w),float(h)) { return 0 }
   hud.draw(state,font,big,float(w),float(h),bool(free),vp)
   if _in_lab && !bool(free) && !state.get("driving",false) &&
   !(state.contains("wheel") && state["wheel"].get("visible",false)) &&
   !(state.contains("inspect") && state["inspect"].get("open",false)) {
      live.hud(int(font),float(w),float(h))
   }
   if !_in_lab && !_quarry_active { trench.hud(int(font)) }
   coop.hud(font)
   0
}

fn _inspect_pick(any state) any { hud.inspect_pick(state) }

fn _inspect_step(any state,any sx,any sy) any { hud.inspect_step(state,int(sx),int(sy)) }

fn _wheel_pick(any state) any { hud.wheel_pick(state) }

fn _backdrop_prepare() any { meadow.prepare() }

fn _backdrop_ready(any scene) any { meadow.ready(scene) }

fn _sky_frame(any x,any y,any z) any {
   if !_quarry_active { weather.fronts(false) }
   scene_style.open_world(_in_lab ? 0.0 : 1.0)
   _quarry_active ? voxel.sky_frame(float(x),float(y),float(z)) : meadow.sky_frame(float(x),float(y),float(z))
}

fn _backdrop_draw(any args) any {
   def list a=args
   meadow.draw(a[0],float(a[1]),float(a[2]),float(a[3]),float(a[4]),float(a[5]),float(a[6]),
      float(a[7]),float(a[8]),float(a[9]),float(a[10]),int(a[11]),a.len>12 && bool(a[12]))
}

fn _release_destination(any spec) any {
   if spec==route.quarry { voxel.release() }
   ;; Unlink collision tiles while the destination still owns its BVH.
   if spec==route.park { streaming.release() meadow.release() relief.reset() }
   0
}

fn _museum_communication(any scene,any held,any dt) any {
   coop.update(scene,bool(held),float(dt),tuning.mix_gain)
   0
}

fn _release_play() any {
   rally.release()
   coop.close()
   music.close()
   trench.release()
   tour.stop()
   voxel.release()
   _lab_fixtures={} _park_fixtures={}
   ropes.release()
   rooms.forget()
   lenses.leave()
   dynamics.release()
   ocean.reset()
   streaming.release()
   rangeview.release()
   platforms.release()
   0
}

fn _release_gpu() any { rally.release() meadow.release() 0 }

;; Hook names stay unique across modules: one that another module also uses
;; for a variable or function is stored without its calling convention, and
;; every argument after the first arrives empty.
;; ---- Pieces of the Lab (engine/world/pieces.ny) ---------------------------
fn _sand_solid(any d) any { sandpit.draw(d) 0 }

fn _sand_release() any { sandpit.release() 0 }

;; The hall draws from formulas, outside the shared particle pool.
fn _hall_far(any d) any {
   def dict play=d
   effectshall.horizon(play.get("eye",[]))
   0
}

fn _hall_sheer(any d) any {
   def dict play=d
   effectshall.draw(play.get("eye",[]),float(play.get("lab_time",0.0)),practice.fx_scale)
   0
}

fn _hall_struck(any d,any at) any {
   def dict play=d
   effectshall.strike(play.get("eye",[]),at)>=0
}

fn _hall_crisp(any step) any { effectshall.crisp(int(step)) }

fn _hall_release() any { effectshall.release() 0 }

fn _add_pieces() {
   pieces.install("sand",{"solid":_sand_solid,"release":_sand_release})
   pieces.install("effects hall",{"far":_hall_far,"sheer":_hall_sheer,"struck":_hall_struck,"crisp":_hall_crisp,"release":_hall_release})
}

fn world_hooks() dict {
   _add_pieces()
   {"name":"Museum",
      "water":_water,"ground":_ground,"outside":_outside,"indoors":_indoors,"underground":_underground,"surface":_play_surface,
      "start":_play_start,"update":_update,"background":_background,"punch":_punch,
      "resolve_shot":_resolve_shot,"recall":_recall,"cross":_cross,"traversal":_traversal,
      "optic":_optic,"vehicle":_vehicle,"platforms":_platforms,"platforms_after":_platforms_after,
      "mine_context":_mine_context,"frame":_play_frame,"drift":_drift,"keypad":_keypad,
      "apertures":_apertures,"draw_ground":_museum_ground_pass,"draw_water":_museum_water_pass,"draw_world":_draw_world,"draw_crisp":_crisp_pass,"draw_held":_draw_held,"draw_shadow":_draw_shadow,"subview":_scope_pass,"subview_done":_scope_overlay,"hud":_hud,"inspect_pick":_inspect_pick,"inspect_step":_inspect_step,
      "wheel_pick":_wheel_pick,"backdrop_prepare":_backdrop_prepare,"backdrop_ready":_backdrop_ready,
      "sky_frame":_sky_frame,"backdrop_draw":_backdrop_draw,"release_play":_release_play,
      "communication":_museum_communication,"release_destination":_release_destination,"release_gpu":_release_gpu}
}
