;; Everything a body does to water, in one place for the pool, the sea and
;; the block world: splash, wake, bubbles, and the drips on the way out. All
;; of it lives in the shared particle pool (effects.ny).
module core.os.render.viewer.engine.world.ground.wet(step,spray)
use core
use core.math (sin,cos,sqrt)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.parts.effects as effects

def f64 DRIP_TIME=3.5 ; seconds a body keeps dripping
def f64 STRIDE=0.42 ; metres between two rings of a wake

fn step(dict state,dict body,list eye,f64 level,f64 dt) {
   "Advance the water around a body. `level` is the surface at its place, far below on dry land."
   if !state.contains("wet") { state["wet"]={"depth":0.0,"x":float(body["x"]),"z":float(body["z"]),"way":0.0,"drip":0.0,"beat":0.0,"air":0.0} }
   def w=state["wet"]
   def f64 x=float(body["x"]),y=float(body["y"]),z=float(body["z"]),was=float(w["depth"])
   def f64 depth=level> -900.0 && level>y ? level-y : 0.0
   def f64 mx=x-float(w["x"]),mz=z-float(w["z"]),moved=sqrt(mx*mx+mz*mz)
   w["depth"]=depth w["x"]=x w["z"]=z
   ;; A jump across the map is not a stroke.
   if moved>3.0 {
      w["way"]=0.0 w["drip"]=0.0 w["air"]=0.0
      return
   }
   if dt<=0.0 { return }
   def f64 fall=0.0-float(body.get("vy",0.0))
   if was<=0.05 && depth>0.05 && depth<2.0+fall*dt {
      def f64 power=low(1.0,high(0.12,fall/8.0))
      effects.splash([x,level,z],power)
      if fall>2.5 { effects.bubbles([x,level-0.6,z],level,int(6.0+14.0*power),0.35) }
   }
   if depth>0.05 && depth<1.9 {
      w["way"]=float(w["way"])+moved
      if float(w["way"])>=STRIDE && moved>0.00001 {
         w["way"]=float(w["way"])-STRIDE
         if float(w["way"])>STRIDE { w["way"]=0.0 }
         def f64 pace=moved/high(dt,0.001)
         effects.wake([x,level,z],[mx/moved,0.0,mz/moved],low(1.0,pace/4.0))
      }
      w["drip"]=DRIP_TIME
   }
   if depth>0.05 { w["drip"]=DRIP_TIME }
   if eye.len==3 && level> -900.0 && float(eye[1])<level-0.05 {
      w["drip"]=DRIP_TIME w["air"]=float(w["air"])-dt
      if float(w["air"])<=0.0 {
         ;; Breath comes in short chains, just below the view.
         def f64 yaw=float(body.get("yaw",0.0))*0.017453292519943295
         effects.bubbles([float(eye[0])+0.45*sin(yaw),float(eye[1])-0.28,float(eye[2])-0.45*cos(yaw)],level,4,0.07)
         w["air"]=1.6
      }
   }
   if depth<=0.05 && float(w["drip"])>0.0 {
      def f64 left=float(w["drip"])
      w["drip"]=left-dt w["beat"]=float(w["beat"])-dt
      if float(w["beat"])<=0.0 {
         effects.drip([x,y+0.35+0.7*left/DRIP_TIME,z],y)
         w["beat"]=0.047+0.26*(1.0-left/DRIP_TIME)
      }
   }
}

fn spray(list foot,f64 power) {
   "The foot of a waterfall: beads thrown up out of a low cloud."
   effects.spray(foot,power)
}
