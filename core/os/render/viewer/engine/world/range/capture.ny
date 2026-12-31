;; Point capture in the drill yard, under the sentries' guns. Standing
;; in the ring fills it in 8 s, at half rate while a sentry has the
;; player in sight; outside it drains in 16 s. A taken point holds for
;; 30 s, then turns neutral again so it can be retaken. The best time is
;; kept for the session.
module core.os.render.viewer.engine.world.range.capture(point,update,draw,RADIUS)
use core
use core.os.render.viewer.engine.world.ground.island as island
use core.math (sin,cos,sqrt,abs)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.parts.pennant as pennant
use core.common as cmn
use core.os.render.viewer.engine.world.player.progress as progress

def f64 RADIUS=2.2
def f64 FILL=8.0
def f64 DRAIN=16.0
def f64 HOLD=30.0

fn point() list {
   "The point as [x, floor y, z]."
   [59.5,0.1,1.0]
}

fn update(dict d,dict b,f64 dt) {
   "Fill, drain or hold the point; a taken point adds a feed line."
   if !d.contains("capture") { d["capture"]={"fill":0.0,"held":0.0,"inside":false,"time":0.0,"best":0.0,"taken":0} }
   def c=d["capture"]
   ;; The yard point is in the training wing: lab only.
   if !island.halls() { return }
   def p=point()
   def f64 dx=float(b["x"])-float(p[0]),dz=float(b["z"])-float(p[2]),dy=float(b["y"])-float(p[1])
   def bool inside=dx*dx+dz*dz<RADIUS*RADIUS && dy> -0.5 && dy<2.2
   c["inside"]=inside
   if float(c["held"])>0.0 {
      c["held"]=high(0.0,float(c["held"])-dt)
      if float(c["held"])<=0.0 { c["fill"]=0.0 c["time"]=0.0 }
      return
   }
   if inside {
      mut bool watched=false
      for t in d.get("turrets",[]) { if t["seen"] { watched=true } }
      c["watched"]=watched
      c["time"]=float(c["time"])+dt
      c["fill"]=low(1.0,float(c["fill"])+dt/FILL*(watched ? 0.5 : 1.0))
      if float(c["fill"])>=1.0 {
         c["held"]=HOLD
         c["taken"]=int(c["taken"])+1
         def f64 took=float(c["time"])
         c["last"]=took
         if float(c["best"])<=0.0 || took<float(c["best"]) { c["best"]=took }
         mut list lines=[{"by":"Yard point","what":"taken in "+to_str(int(took*10.0)/10)+"."+to_str(int(took*10.0)%10)+" s","head":false,"t":5.0}]
         for line in d.get("feed",[]) { if float(line["t"])>0.0 && lines.len<4 { lines=lines.append(line) } }
         d["feed"]=lines
         progress.award(d,50,"Point taken")
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[capture] taken in",took,"s") }
      }
   } else {
      c["watched"]=false
      c["fill"]=high(0.0,float(c["fill"])-dt/DRAIN)
      if float(c["fill"])<=0.0 { c["time"]=0.0 }
   }
}

fn draw(dict d,f64 now) {
   "The ring on the floor, filled round as it is taken, and a pole whose flag rises with it, above head height."
   if !island.halls() { return }
   def c=d.get("capture",{})
   def p=point()
   def f64 x=float(p[0]),y=float(p[1])+0.012,z=float(p[2])
   def f64 fill=float(c.get("fill",0.0)),held=float(c.get("held",0.0))
   def bool taken=held>0.0
   def f64 pulse=c.get("inside",false) ? 0.5+0.5*sin(now*6.0) : 0.0
   def base=[0.55,0.58,0.62,1.0]
   def lit=taken ? [0.40,0.95,0.55,1.0] : [1.0,0.62+0.1*pulse,0.22,1.0]
   def int n=48
   def int lit_c=solid.pack(lit),base_c=solid.pack(base)
   def f64 r0=RADIUS-0.09,r1=RADIUS+0.09
   mut int i=0
   while i<n {
      def f64 a0=6.2831853*float(i)/float(n),a1=6.2831853*float(i+1)/float(n)
      def int c=taken || float(i)<fill*float(n) ? lit_c : base_c
      def f64 s0=sin(a0),c0=cos(a0),s1=sin(a1),c1=cos(a1)
      ;; Straight into the batch: two triangles, no point lists.
      solid.vertex(x+s0*r0,y,z-c0*r0,c) solid.vertex(x+s0*r1,y,z-c0*r1,c) solid.vertex(x+s1*r1,y,z-c1*r1,c)
      solid.vertex(x+s0*r0,y,z-c0*r0,c) solid.vertex(x+s1*r1,y,z-c1*r1,c) solid.vertex(x+s1*r0,y,z-c1*r0,c)
      i+=1
   }
   ;; The flag stays above head height (2 m up) so it never fills the
   ;; view of a player standing at the pole.
   solid.line([x,y,z],[x,y+3.4,z],[0.16,0.17,0.19,1.0],0.05)
   def f64 top=y+2.45+0.9*(taken ? 1.0 : fill)
   mut list tone=[0.62,0.64,0.67,1.0]
   if fill>0.0 { tone=[1.0,0.62,0.22,1.0] }
   if taken { tone=[0.40,0.95,0.55,1.0] }
   pennant.draw(10,x,top,z,0.46,0.86,now,tone,d.get("eye",0))
}
