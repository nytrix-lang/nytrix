;; A compact per-view optical description shared by GL and Vulkan. Slots
;; 0..27 use the normal look header (matrices, eye, sun and depth mapping).
module core.os.render.viewer.graphics.effects.liquid(frame,coast,finish,pending,reset,needed,region)
use core
use core.math (min,max,sqrt)
use core.os.render.viewer.graphics.environment.liquid as water
use core.os.render.viewer.graphics.environment.ocean as ocean
use core.os.render.viewer.graphics.environment.weather as weather

mut list _coast=[]
mut dict _history={}
mut bool _drawn=false
mut f64 _clock=0.0,_level=0.0,_cover=0.0,_wind=1.0,_storm=0.0,_portal=0.0
mut bool _near=false
mut list _volumes=[]

fn needed() bool { _drawn && _near && water.mode>0 }

fn region(list volumes,f64 level,f64 t,f64 cover,f64 wind,f64 storm,f64 portal=0.0) {
   "Submit the current world before style.fill. Portal is the local light contribution."
   _drawn=true _near=true _volumes=volumes _level=level _clock=t
   _cover=cover _wind=wind _storm=storm _portal=portal
}

mut list pending=[]

fn reset() { _coast=[] _history={} _drawn=false pending=[] }

fn coast(f64 level,f64 x,f64 y,f64 z) {
   if _coast.len==0 { _coast=[water.sea(level)] }
   region(_coast,level,ocean.time(),weather.local_cover(x,z),ocean.wind(),ocean.storm())
   _near=y<level+0.18 || bool(_history.get("wet",false)) || _clock-float(_history.get("crossed",-10.0))<1.65
}

;; Rotate world directions into the previous camera, expressed along
;; today's axes. Store the vector part of the shortest quaternion.
fn _turn(dict history,list vp) list {
   if vp.len!=18 { return [0.0,0.0,0.0] }
   def list prev=history.get("view",vp)
   history["view"]=clone(vp)
   mut f64 x=0.0,y=0.0,z=0.0,trace=0.0
   for i in [2,3,5] {
      def f64 a=float(prev[i]),b=float(prev[i+4]),c=float(prev[i+8])
      def f64 u=float(vp[i]),v=float(vp[i+4]),w=float(vp[i+8])
      def f64 s=1.0/sqrt(max(1e-12,(a*a+b*b+c*c)*(u*u+v*v+w*w)))
      x+=(b*w-c*v)*s y+=(c*u-a*w)*s z+=(a*v-b*u)*s
      trace+=(a*u+b*v+c*w)*s
   }
   if trace< -0.999 { return [0.0,1.0,0.0] }
   def f64 f=0.5/sqrt(1.0+trace)
   [x*f,y*f,z*f]
}

fn frame(dict history,list volumes,list eye,f64 level,f64 t,f64 storm,list rect,f64 wind=1.0,f64 flash=0.0,f64 portal=0.0,bool horizon=false,f64 swell=0.36,list vp=[]) list {
   "Normalized top-left viewport XYWH. Horizon fills an empty far plane in an open sea study."
   if water.mode==0 || rect.len!=4 || eye.len!=3 { return [] }
   if float(rect[0])<0.0 || float(rect[1])<0.0 || float(rect[2])<=0.0 || float(rect[3])<=0.0 ||
   float(rect[0])+float(rect[2])>1.000001 || float(rect[1])+float(rect[3])>1.000001 { return [] }
   def list last=history.get("eye",eye)
   history["eye"]=[eye[0],eye[1],eye[2]]
   def dict q=water.camera(history,volumes,eye,t)
   def f64 y=float(eye[1]),lens=float(q["lens"])
   if !q["inside"] && !horizon && (y<level-0.1 || y>level+0.18) && lens<=0.0 { return [] }
   mut bool ocean_view=false
   for w in volumes { if w["shape"]=="ocean" { ocean_view=true break } }
   if !q["inside"] && !ocean_view && lens<=0.0 { return [] }
   def f64 surface=ocean_view ? level : (q["inside"] ? y+float(q["depth"]) : y-1.0)
   def f64 strength=q["inside"] ? float(q["weight"]) : 1.0
   def list a=q["absorption"],s=q["scatter"],lo=q["deep"],hi=q["shallow"],flow=q["current"]
   def int tier=int(min(water.quality,int(q["quality"])))
   def list turn=_turn(history,vp)
   ;; Mode, tier and debug index share one exact integer in the 256-byte block.
   def int flags=water.mode+4*tier+16*water.debug
   [rect[0],rect[1],rect[2],rect[3],
      surface,t,storm,ocean_view ? wind : -1.0,
      float(flags),turn[0],turn[1],lens,
      a[0],a[1],a[2],water.density*float(q["density"])*strength,
      s[0],s[1],s[2],water.shafts,
      lo[0],lo[1],lo[2],water.caustics*float(q["caustics"])*strength,
      hi[0],hi[1],hi[2],max(1.0,float(q["refraction"])),
      flow[0],flow[2],water.distortion*float(q["distortion"]),water.blur*float(q["blur"]),
      0.62*flash+0.35*portal,turn[2],horizon ? 1.0 : 0.0,swell,
      float(eye[0])-float(last[0]),float(eye[1])-float(last[1]),float(eye[2])-float(last[2])]
}

fn finish(list eye,list vp) {
   pending=[]
   if !_drawn { return }
   _drawn=false
   if !_near { return }
   pending=frame(_history,_volumes,eye,_level,_clock,_cover,[0.0,0.0,1.0,1.0],_wind,weather.flash(_clock,_cover),_portal,false,_storm,vp)
}
