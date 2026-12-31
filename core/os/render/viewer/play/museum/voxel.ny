;; Editable terrain supplies the geometry and collision at the spawn.
module core.os.render.viewer.play.museum.voxel(recipe,step,draw_ground,draw_water,draw,release,stats,water,keep,sky_frame,falls,roofed)
use core
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.viewer.graphics.voxel.terrain as terrain
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.engine.world.ground.wet as wet
use core.os.render.viewer.engine.world.parts.effects as effects

fn recipe() dict {
   {"name":"Voxel","version":1,"bare":true,"objects":[],"exhibits":[],"details":[],"geometry":{},"materials":{},
      "rigs":[{"variant":"motion","position":[0.0,0.0,0.0]}],
      "cameras":[{"name":"Voxel Entry","eye":[0.0,1.7,6.8],"target":[0.0,1.4,-3.0],"fov":60.0}],
      "lights":[{"name":"Sun","type":"directional","color":[1.0,0.94,0.83],"intensity":3.2,
            "rotation":[-0.46194,-0.331414,-0.191342,0.800103]}]}
}

fn step(ptr tree,f64 x,f64 z,f64 vy=0.0) { terrain.step(tree,x,z,vy) }

fn keep(dict body) {
   "Put a body that slipped into the rock back on the ground above it."
   def f64 x=float(body["x"]),z=float(body["z"])
   if !terrain.lost(x,float(body["y"]),z) && !(terrain.land_reshaped() && float(body["y"])<terrain.height(x,z)) { return }
   body["y"]=terrain.height(x,z)+1.0
   body["vx"]=0.0 body["vy"]=0.0 body["vz"]=0.0
}

fn roofed(f64 x,f64 y,f64 z) bool { !terrain.under_sky(x,y,z) }
mut any _sky=0

fn sky_frame(f64 x,f64 y,f64 z) list {
   "Sky payload: how deep the eye is, with a negative w marker."
   if !is_list(_sky) { _sky=mat.mat4_identity() }
   def list frame=_sky
   frame[2]=terrain.sea_level(x,z,y)-y
   ;; The sky shader hangs the clouds around this eye (deckEye in sky.vert.glsl).
   def bool open=terrain.under_sky(x,y,z),snow=terrain.snowing(x,y,z)
   terrain.shelter(!open,snow)
   terrain.eye(x,y,z)
   weather.fronts(true)
   frame[4]=(open ? (snow ? 2.0 : 1.0) : 3.0)+(weather.showers() ? 4.0 : 0.0)
   frame[6]=x frame[7]=y frame[8]=z
   frame[17]= -1.0
   frame
}

mut int _seed=7
mut f64 _spray_time=0.0

fn falls(list eye,f64 dt=0.016) {
   for p in terrain.fire_step(dt) {
      effects.burn(p,dt)
   }
   _spray_time+=dt
   if _spray_time<0.033 { return }
   _spray_time-=0.033
   if _spray_time>0.066 { _spray_time=0.066 }
   ;; Scatter samples near the viewer as well as over distant falls.
   if eye.len!=3 || int(effects.counts()[0])>330 { return }
   for i in range(8) {
      _seed=(_seed*1103515245+12345)&0x7fffffff
      def f64 spread=i<4 ? 0.008 : 0.055
      def f64 x=float(eye[0])+(float((_seed>>8)&1023)-511.5)*spread
      _seed=(_seed*1103515245+12345)&0x7fffffff
      def f64 z=float(eye[2])+(float((_seed>>8)&1023)-511.5)*spread,y=terrain.cascade(x,z)
      if y> -900.0 && abs(y-float(eye[1]))<32.0 { wet.spray([x,y,z],1.0) }
   }
}

fn water(f64 x,f64 z,f64 y=0.0) f64 { terrain.sea_level(x,z,y) }

fn stats() list { terrain.stats() }

fn release() { terrain.release() }

fn _dived(dict state) bool {
   def b=state.get("player",{})
   terrain.sea_level(float(b.get("x",0.0)),float(b.get("z",7.0)),float(b.get("y",0.0)))> -900.0
}

mut bool _asked=false

fn draw_water(dict state,list world,bool ask=false) int {
   "Rivers, lakes, falls and sea, over the finished picture. With `ask`, only tell if any are in view."
   ;; Only the main view asks first; a view through a gate goes without the
   ;; clouds that hang before its land.
   if ask { _asked=true }
   def int drawn=terrain.draw_water(world,_dived(state),ask)
   if !ask && _asked { terrain.veil(world,_dived(state)) _asked=false }
   drawn
}

fn draw_ground(dict state,list world) {
   def b=state.get("player",{})
   def f64 x=float(b.get("x",0.0)),z=float(b.get("z",7.0))
   _=terrain.draw(world,x,z,float(b.get("yaw",0.0)),float(b.get("pitch",0.0)),_dived(state))
}

fn draw(dict state,list world) {
   if profile.env_truthy_cached("NY_TAS_CLEAN") { return }
   if bool(state.get("drill",{}).get("mine_ready",false)) { terrain.outline(state["drill"],state["player"]) }
}
