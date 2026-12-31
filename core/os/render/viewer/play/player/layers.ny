;; Inputs to the character graph live on the character, never globally.
module core.os.render.viewer.play.player.layers(hit,react,active,base)
use core
use core.math (exp,abs)
use core.os.render.viewer.graphics.geometry.quaternion (qaxis,qmul,qnorm,bound)

;; Local pitch and roll impulses in degrees/sec. Each hit has its own
;; clock. Opposing hits cancel by rotation composition, without restarting
;; an older reaction. Upper arms affect descendants via the skeleton.
fn hit(dict b,int bone,f64 pitch,f64 roll) bool {
   if bone<2 || bone>13 { return false }
   def queue=b.get("impacts",[])
   if queue.len>=8 { return false }
   b["impacts"]=queue.append([bone,b["clock"],bound(pitch,-600.0,600.0),bound(roll,-600.0,600.0)])
   true
}

fn active(dict b) bool { b.contains("impacts") && b["impacts"].len>0 }

fn react(dict b,dict pose,list ids) {
   if !active(b) { return }
   mut list live=[]
   for event in b["impacts"] {
      def f64 t=float(b["clock"])-float(event[1])
      if t<0.0 || t>=0.58 { continue }
      live=live.append(event)
      ;; Exact critically damped impulse response, independent of render Hz.
      def f64 pulse=t*exp(-15.0*t)
      def int joint=int(event[0])
      def int root=joint<=3 ? 2 : joint<=7 ? 4 : joint<=11 ? 8 : 12
      for j in range(root,joint+1) {
         def rec=pose.get(ids[j],{})
         if !rec.contains("R") { continue }
         if !rec.contains("base_rotation") { rec["base_rotation"]=rec["R"] }
         def f64 w=pulse*(j==joint ? 1.0 : 0.26/float(joint-j))
         rec["R"]=qnorm(qmul(qmul(qaxis(0,w*float(event[2])),qaxis(2,w*float(event[3]))),rec["R"]))
      }
   }
   b["impacts"]=live
}

;; Hysteresis keeps small speed fluctuations from retriggering clip fades.
fn base(dict b,f64 forward,f64 speed2) str {
   if float(b["mantle"])>0.0 { return "climb" }
   if float(b["air"])>0.0 { return "air" }
   if float(b["landing"])<0.46 { return "land" }
   if float(b["stride"])<0.045 { return "idle" }
   def last=b.get("gait_mode","")
   if forward<(last=="back" ? -0.06 : -0.20) { return "back" }
   speed2>(last=="run" ? 9.92 : 11.56) ? "run" : "walk"
}
