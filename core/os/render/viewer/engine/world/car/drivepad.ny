;; Vehicle context consumes play actions before the walking controls see
;; them. Keep pause, remapping and the shared radial stick dead zone.
module core.os.render.viewer.engine.world.car.drivepad(read,gaze,zoom)
use core
use core.math (abs,exp,log,sin,cos,atan2)
use core.math.physics.bvh (low,high)
use core.os.render.window.input as key
use core.os.render.viewer.engine.world.player.pad as pad

fn zoom(int mode,f64 distance,f64 ticks) list {
   "One inward notch beyond close chase enters the cockpit."
   if mode==1 || mode==2 {
      if ticks>=0.0 { return [2,0.60] }
      return [0,0.60]
   }
   def f64 next=distance-0.10*ticks
   if next<0.56 { return [2,0.60] }
   [mode,high(0.60,low(2.0,next))]
}

fn gaze(dict state,dict sim,int mode,f64 dt,f64 pace) {
   "Accumulate mouse displacement and stick rate in radians. Free orbit stays in world space."
   def stick=sim.get("drive_look",[0.0,0.0])
   def bool free=mode==3
   def f64 rad=0.017453292519943295
   def f64 pan=float(sim.get("drive_pan",0.0))*rad
   def f64 tilt=float(sim.get("drive_tilt",0.0))*rad
   def f64 dx=pan+float(stick[0])*dt*2.85,dy=tilt-float(stick[1])*dt*1.85
   def bool init=state.get("mode",-1)!=mode
   mut f64 x=init ? (free ? float(sim.get("yaw",0.0))*rad-pan : 0.0) : float(state["yaw"])
   mut f64 y=init ? (free ? float(sim.get("pitch",0.0))*rad-tilt : 0.0) : float(state["pitch"])
   def bool moving=abs(dx)+abs(dy)>0.00001
   def f64 hold=moving ? 0.92 : high(0.0,float(state.get("hold",0.0))-dt)
   def f64 center=!free && !moving && hold==0.0 ? exp(-dt*(mode==0 ? low(4.8,pace*0.72) : 5.2)) : 1.0
   x=atan2(sin(x+dx),cos(x+dx))*center
   if mode==1 || mode==2 { x=high(-1.86,low(1.86,x)) }
   y=high(free ? -1.32 : -0.98,low(free ? 0.54 : 0.69,y+dy))*center
   state["mode"]=mode state["yaw"]=x state["pitch"]=y state["hold"]=hold
}

;; The walking stick is squared for fine steps. Undo most of that for the
;; wheel: half tilt gives about 40 percent of lock.
fn _wheel(f64 x,f64 curve) f64 {
   def f64 a=abs(x)
   if a<0.0005 { return 0.0 }
   def f64 y=exp(0.5*curve*log(a))
   x<0.0 ? -y : y
}

;; A finger resting on a trigger neither drives nor brakes.
fn _pedal(int side,f64 dead) f64 { low(1.0,high(0.0,(pad.trigger(side)-dead)/(0.95-dead))) }

fn read(dict state,dict sim,f64 curve=1.32,f64 dead=0.05,bool invert=false) bool {
   if !state.get("lab_scene",false) { return false }
   if !state.get("driving",false) {
      if state.get("inspect",{}).get("open",false) || state.get("wheel",{}).get("open",false) { return false }
      if state.get("rally_near",false) && (pad.pressed(pad.Y) || pad.pressed(pad.X)) {
         state["rally_action"]=key.KEY_F state["drive_pad"]=true
         return true
      }
      return false
   }
   def bool shop=state.get("garage",false),debug=state.get("rally_debug",false)
   def stick=pad.stick(0),look=pad.stick(1)
   def f64 steer=_wheel(float(stick[0]),curve),rt=_pedal(1,dead),lt=_pedal(0,dead)
   if abs(float(sim.get("drive_steer",0.0)))<1.0 { sim["drive_steer"]=steer }
   sim["drive_lean"]=shop || debug ? 0.0 : _wheel(float(stick[1]),curve)
   sim["drive_gas"]=rt sim["drive_brake"]=lt
   ;; B burns nitro, as in most racers; the view moves to R3.
   sim["drive_nitro"]=pad.down(pad.B) && !shop && !debug ? 1.0 : 0.0
   sim["move_x"]=0.0 sim["move_y"]=0.0
   sim["drive_look"]=invert ? [look[0],-float(look[1])] : look
   if pad.down(pad.A) && !shop { sim["key_space"]=true }
   mut int k=0
   ;; Triangle gets out as it gets in. In the garage it browses.
   if pad.pressed(pad.Y) && !shop && !debug { k=key.KEY_F }
   elif pad.pressed(pad.BACK) { k=key.KEY_U }
   elif shop || debug {
      if pad.pressed(pad.B) { k=shop ? key.KEY_U : key.KEY_H }
      elif pad.pressed(pad.Y) { k=key.KEY_P }
      elif pad.pressed(pad.UP) { k=key.KEY_UP }
      elif pad.pressed(pad.DOWN) { k=key.KEY_DOWN }
      elif pad.pressed(pad.LEFT) || pad.pressed(pad.LB) { k=key.KEY_LEFT }
      elif pad.pressed(pad.RIGHT) || pad.pressed(pad.RB) || pad.pressed(pad.A) { k=key.KEY_RIGHT }
      elif pad.pressed(pad.R3) { k=key.KEY_O }
   }
   elif pad.pressed(pad.X) { k=key.KEY_R }
   elif pad.pressed(pad.LB) { k=key.KEY_Z }
   elif pad.pressed(pad.RB) { k=key.KEY_X }
   elif pad.pressed(pad.UP) { k=key.KEY_J }
   elif pad.pressed(pad.DOWN) { k=key.KEY_T }
   elif pad.pressed(pad.RIGHT) { k=key.KEY_P }
   elif pad.pressed(pad.LEFT) { k=key.KEY_H }
   elif pad.pressed(pad.R3) { k=key.KEY_C }
   if k!=0 { state["rally_action"]=k }
   if k!=0 || abs(steer)+abs(float(look[0]))+rt+lt>0.04 || pad.down(pad.A) { state["drive_pad"]=true }
   true
}
