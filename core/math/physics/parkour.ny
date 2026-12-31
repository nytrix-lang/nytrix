;; World-space fixtures, metres. The lower capsule centre is 0.18 m above
;; the soles. Bars run along X, beams along Z. No scene dependencies here.
module core.math.physics.parkour(balance,bar)
use core
use core.math (sin,cos,abs,atan2)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast

fn balance(dict b,list beams,f64 dt) {
   "Select a narrow tread only while supported at its top. Fade the pose off at either end."
   def f64 was=float(b.get("balance",0.0))
   mut bool on=false
   if b["ground"] && !b["low"] && float(b["roll"])<=0.0 && float(b["slide"])<=0.0 && float(b["mantle"])<=0.0 {
      for beam in beams {
         ;; centre X, tread Y, centre Z, half length, half width
         if abs(float(b["x"])-float(beam[0]))>float(beam[4])+0.025 ||
         abs(float(b["z"])-float(beam[2]))>float(beam[3]) ||
         abs(float(b["y"])-0.18-float(beam[1]))>0.065 { continue }
         b["beam_x"]=beam[0]
         b["beam_half"]=beam[4]
         on=true
         break
      }
   }
   b["on_beam"]=on
   b["balance"]=on ? low(1.0,was+dt*5.0) : high(0.0,was-dt*6.0)
}

;; The pivot to centre of mass is shorter than the full hanging height.
;; The legs fold under acceleration. The body follows the same arc as the
;; contact solver, with a small residual when the hands first catch.
def f64 RADIUS=1.04
def f64 DROP=1.89

fn _catch(dict b,list bars) bool {
   if b["ground"] || b.get("hook",false) || b.get("on_rope",false) || b.get("gliding",false) ||
   b.get("swimming",false) || b.get("on_zip",false) || b.get("on_ladder",false) ||
   float(b["roll"])>0.0 || float(b.get("flip",0.0))>0.0 || b["low"] ||
   float(b["clock"])<float(b.get("bar_after",0.0)) || !b["held"] { return false }
   for rail in bars {
      def f64 dz=float(b["z"])-float(rail[2])
      if abs(dz)>0.42 || abs(float(b["x"])-float(rail[0]))>float(rail[3])-0.24 { continue }
      def f64 dy=float(b["y"])+DROP-float(rail[1])
      if dy< -0.32 || dy>0.48 { continue }
      def f64 a=atan2(dz,RADIUS)
      def f64 v=(cos(a)*float(b["vz"])+sin(a)*float(b["vy"]))/RADIUS
      b["bar_anchor"]=[b["x"],rail[1],rail[2]]
      b["bar_exit"]=0.0
      b["bar_angle"]=a b["bar_rate"]=low(3.2,high(-3.2,v))
      b["bar_dy"]=dy-RADIUS*(1.0-cos(a))
      b["bar_dz"]=dz-RADIUS*sin(a)
      b["bar_time"]=0.0 b["on_bar"]=true
      b["bar_rest"]=0.0 b["bar_idle"]=0.0
      b["bar_face"]=cos(float(b["yaw"])*0.01745329252)>=0.0 ? -1.0 : 1.0
      b["jump"]=0.0 b["grace"]=0.0 b["wall"]=0.0 b["scramble"]=0.0
      b["launched"]=false b["roll_queue"]=0.0 b["slide"]=0.0
      b["vx"]=0.0 b["pivot"]=false b["stride"]=0.0 b["bank"]=0.0
      return true
   }
   false
}

fn _release(dict b,bool jump) {
   b["on_bar"]=false b["bar_after"]=float(b["clock"])+0.40
   b["bar_exit"]=float(b["clock"])+0.18
   def p=b["bar_anchor"]
   b["bar_offset"]=[float(p[0])-float(b["x"]),float(p[1])-float(b["y"]),float(p[2])-float(b["z"])]
   b["jump"]=0.0 b["space_fresh"]=false b["launched"]=true
   if jump {
      ;; Keep the tangent at release. A small push also lets a stationary
      ;; player jump away without first having to pump the swing.
      b["vy"]=high(0.0,float(b["vy"]))+4.4
      b["vz"]=float(b["vz"])+1.4*float(b["bar_face"])
   }
}

fn bar(dict b,list bars,ptr q,ptr tree,f64 dt,f64 wish,bool duck) bool {
   "Hold jump to catch and hang on, move along the swing to pump, let go of jump to fly off or crouch to drop."
   if !b.get("on_bar",false) && (duck || !_catch(b,bars)) { return false }
   if duck || bars.len==0 || b.get("swimming",false) || !b["held"] {
      _release(b,!duck && bars.len>0 && !b.get("swimming",false))
      return true
   }
   def p=b["bar_anchor"]
   def f64 time=float(b["bar_time"])+dt
   def f64 a=float(b["bar_angle"]),v=float(b["bar_rate"])
   ;; Semi-implicit pendulum at the controller substep rate. Pumping is
   ;; strongest at the bottom. Damping allows a quiet hands-only hang.
   def f64 torque=6.4*wish*cos(a)-9.81*sin(a)/RADIUS-0.94*v
   mut f64 rate=low(3.6,high(-3.6,v+dt*torque))
   def f64 next=low(1.24,high(-1.24,a+rate*dt))
   if abs(next)>=1.24 && next*rate>0.0 { rate=0.0 }
   def f64 t=low(1.0,time/0.18),remain=1.0-t*t*(3.0-2.0*t)
   def f64 y=float(p[1])-DROP+RADIUS*(1.0-cos(next))+float(b["bar_dy"])*remain
   def f64 z=float(p[2])+RADIUS*sin(next)+float(b["bar_dz"])*remain
   def f64 dy=y-float(b["y"]),dz=z-float(b["z"])
   if dy*dy+dz*dz>0.0000000001 && cast.capsule(q,tree,b["x"],b["y"],b["z"],0.0,dy,dz,0.18,1.42) {
      _release(b,false)
      return true
   }
   b["y"]=y b["z"]=z b["vy"]=RADIUS*sin(next)*rate b["vz"]=RADIUS*cos(next)*rate
   b["bar_time"]=time b["bar_angle"]=next b["bar_rate"]=rate
   ;; Wait through brief pauses at either end of the swing. Only let
   ;; go with the spare hand after settling below the rail.
   def bool quiet=abs(wish)<0.02 && abs(next)<0.10 && abs(rate)<0.26
   def f64 idle=quiet ? float(b.get("bar_idle",0.0))+dt : 0.0
   def f64 rest=float(b.get("bar_rest",0.0))
   b["bar_idle"]=idle
   b["bar_rest"]=idle>0.85 ? low(1.0,rest+dt*1.9) : high(0.0,rest-dt*3.4)
   b["air"]=time b["feet"]=float(b["bar_face"])<0.0 ? 0.0 : 180.0
   b["roll_press"]=false
   true
}
