;; Coordinates the simulated landing, the get-up pose and the camera.
module core.os.render.viewer.engine.world.parts.rise(spot,duration,phase,lead)
use core
use core.math (sqrt,abs,cos,sin)
use core.math.physics.trace as cast
use core.math.physics.bvh (low,high)

fn duration(f64 up,f64 travel) f64 {
   "A side landing needs time to turn onto a supporting arm. Allow extra time to gather the feet on a nearby clear patch."
   1.0+0.18*high(0.0,1.0-abs(up)*2.0)+0.24*low(1.0,high(0.0,travel))
}

fn phase(dict body) f64 {
   def f64 seconds=high(0.1,float(body.get("rise_time",1.0)))
   low(1.0,high(0.0,float(body["clock"])/seconds))
}

fn lead(int joint,f64 tilt) f64 {
   "The lower shoulder and hip start first. Fade the stagger away as the shoulders level."
   def f64 side=low(1.0,high(-1.0,tilt))
   if (joint>=5 && joint<=7) || (joint>=14 && joint<=17) { return high(0.0,-side)*0.085 }
   if (joint>=9 && joint<=11) || (joint>=18 && joint<=21) { return high(0.0,side)*0.085 }
   0.0
}

fn spot(ptr q,ptr tree,f64 x,f64 y,f64 z,f64 steep) list {
   "Find support for the standing capsule. Rank each ring by height change and slope, excluding paths across walls."
   for ring in [0.0,0.28,0.55,0.9,1.18] {
      mut list best=[]
      mut f64 score=1e6
      for k in range(float(ring)==0.0 ? 1 : 12) {
         def f64 a=0.5235987755982988*float(k),cx=x+float(ring)*cos(a),cz=z+float(ring)*sin(a)
         if !cast.sphere(q,tree,cx,y+0.32,cz,0.0,-1.18,0.0,0.18) || cast.start_solid(q) || cast.normal(q,1)<steep { continue }
         def f64 foot=y+0.32-1.18*cast.fraction(q)+0.004
         def f64 cost=abs(foot-y)+0.38*(1.0-cast.normal(q,1))
         if cost>=score { continue }
         if float(ring)>0.0 && cast.sphere(q,tree,x,y+0.18,z,cx-x,foot-y,cz-z,0.14) { continue }
         if cast.sphere(q,tree,cx,foot,cz,0.0,1.42,0.0,0.18) { continue }
         best=[cx,foot,cz] score=cost
      }
      if best.len>0 { return best }
   }
   []
}
