;; A single turn shared by the airborne pose and the landing roll.
;; Angles are expressed as fractions of a revolution about a world axis.
module core.os.render.viewer.play.player.rig.tumble(sample,rotation)
use core
use core.math (sin,cos,min,max)

fn _ease(f64 x) f64 {
   def f64 t=min(1.0,max(0.0,x))
   t*t*(3.0-2.0*t)
}

fn sample(dict history,dict b) f64 {
   "One history per animated player. Replaying a second camera at the same time leaves the pose unchanged."
   def f64 t=float(b["clock"]),phase=float(b.get("flip",0.0))
   def f64 last=float(history.get("phase",0.0)),dt=t-float(history.get("clock",t))
   history["clock"]=t
   if phase>0.0 {
      if last<=0.0 || phase<last || dt<0.0 {
         history["x"]=b["flip_x"] history["z"]=b["flip_z"]
      }
      history["phase"]=phase
      history["landing"]=false
      return phase
   }
   if last<=0.0 { return 0.0 }
   if dt<0.0 || dt>0.25 || b.get("swimming",false) || b.get("gliding",false) || float(b.get("mantle",0.0))>0.0 {
      history["phase"]=0.0
      return 0.0
   }
   ;; The controller may begin a roll partway through its clock. Carry
   ;; the actual airborne angle across contact, even for back/side landings.
   if !history.get("landing",false) {
      history["start"]=t-dt history["from"]=last history["landing"]=true
      def f64 roll=float(b.get("roll",0.0))
      history["duration"]=roll>0.0 ? max(0.08,(0.86-roll)*0.64+dt) : max(0.055,(1.0-last)*0.52)
   }
   def f64 u=(t-float(history["start"]))/float(history["duration"])
   def f64 from=float(history["from"])
   def f64 next=u>=1.0 ? 0.0 : from+(1.0-from)*u
   history["phase"]=next
   next
}

fn rotation(dict history,f64 phase,f64 feet) list {
   "Turn about the committed takeoff axis in the current pelvis frame."
   def f64 a=feet*0.017453292519943295,x=float(history["x"]),z=float(history["z"])
   def f64 half=3.14159265359*_ease(phase)
   [(sin(a)*x-cos(a)*z)*sin(half),0.0,(cos(a)*x+sin(a)*z)*sin(half),cos(half)]
}
