;; Keywords: capture tour stations parity screenshots debug
;; Debug camera tour for backend parity captures (GL vs VK).
;; NY_TOUR="stack;gallery;sea=10,4,-30,90,-5" visits each lab station
;; (plan.stations), explicit "label=x,y,z,yaw[,pitch]" (scene metres),
;; "label=@dx,dy,dz,yaw[,pitch]" (from the spawn point) or "label=~" (spawn),
;; waits NY_TOUR_SETTLE seconds (default 4) and NY_TOUR_FRAMES frames
;; (default 6), snapshots the frame to NY_TOUR_DIR/<label>.png, then moves
;; on; after the last view the process exits. Default off.
module core.os.render.viewer.engine.world.exhibits.tour(step)
use core
use core.common as cmn
use core.str as sstr
use core.os (exit, ticks)
use core.os.render as gfx
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.graphics.environment.weather as weather

mut int _phase=0
mut list _views=[]
mut int _idx=0
mut int _t0=0
mut int _frames=0
mut f64 _sx=0.0
mut f64 _sy=0.0
mut f64 _sz=0.0

fn _parse() list {
   mut list out=[]
   def str spec=cmn.env_trim("NY_TOUR")
   if spec.len==0 { return out }
   for raw in sstr.split(spec,";") {
      def str e=sstr.strip(to_str(raw))
      if e.len==0 { continue }
      if e=="all" {
         for row in plan.stations() {
            def pos=row[2]
            out=out.append([row[0],pos[0],pos[1],pos[2],pos[3],pos[4]])
         }
         continue
      }
      def int eq=sstr.find(e,"=")
      if eq>0 && sstr.str_slice(e,eq+1,e.len)=="~" {
         ;; "label=~": stay where the scene spawned the player.
         out=out.append([sstr.str_slice(e,0,eq),0.0,0.0,0.0,0.0,0.0,true])
      } elif eq>0 {
         ;; "label=@dx,dy,dz,yaw,pitch": offset from the spawn point.
         mut str body=sstr.str_slice(e,eq+1,e.len)
         def bool rel=sstr.startswith(body,"@")
         if rel { body=sstr.str_slice(body,1,body.len) }
         def list p=sstr.split(body,",")
         if p.len>=4 {
            out=out.append([sstr.str_slice(e,0,eq),to_str(p[0]).atof()+(rel ? _sx : 0.0),to_str(p[1]).atof()+(rel ? _sy : 0.0),
                  to_str(p[2]).atof()+(rel ? _sz : 0.0),to_str(p[3]).atof(),p.len>=5 ? to_str(p[4]).atof() : 0.0])
         }
      } else {
         def list p=plan.station(e)
         if p.len==5 { out=out.append([e,float(p[0]),float(p[1]),float(p[2]),float(p[3]),float(p[4])]) }
         else { print("[tour] unknown station",e) }
      }
   }
   out
}

fn _place(dict state,list v) {
   def b=state.get("player",0)
   if !is_dict(b) { return }
   b["x"]=float(v[1]) b["y"]=float(v[2]) b["z"]=float(v[3])
   b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0
   b["yaw"]=float(v[4]) b["feet"]=float(v[4])
   state["spawn_yaw"]=[float(v[4]),1000000]
   state["spawn_pitch"]=float(v[5])
}

fn step(dict state,dict sim) {
   "Advances the NY_TOUR capture tour (no-op when NY_TOUR is unset)."
   if _phase<0 { return }
   if _phase==0 {
      def sp=state.get("player",{})
      _sx=float(sp.get("x",0.0)) _sy=float(sp.get("y",0.0)) _sz=float(sp.get("z",0.0))
      _views=_parse()
      if _views.len==0 { _phase= -1 return }
      _phase=1 _idx=0 _t0=ticks() _frames=0
      ;; Still clouds: the sky phase integrates wind over wall time, which
      ;; differs between backends of different frame rates.
      ;; A pinned wind clock already repeats; its showers stay.
      if !cmn.env_present("NY_WIND_TIME") { _=weather.configure(weather.coverage(),0.0,false) }
      def caps=gfx.backend_capabilities()
      def str rend=to_str(caps.get("renderer",""))
      print("[tour] views",_views.len,"backend",caps.get("active",""),"renderer",rend)
      ;; Parity captures are software-only: refuse a hardware GL context.
      if caps.get("opengl",false) && sstr.find(sstr.lower(rend),"llvmpipe")<0 {
         print("[tour] abort: GL renderer is not llvmpipe")
         exit(3)
      }
   }
   if _idx>=_views.len { return }
   def v=_views[_idx]
   if v.len<7 {
      ;; Re-pin every frame so gravity, input or the controller cannot drift it.
      _place(state,v)
      sim["yaw"]=float(v[4]) sim["target_yaw"]=float(v[4])
      sim["pitch"]=float(v[5]) sim["target_pitch"]=float(v[5])
   }
   _frames+=1
   ;; The first view also waits out the splash fade (NY_TOUR_WARMUP, default 12 s).
   def f64 settle=float(_idx==0 ? cmn.env_int_clamped("NY_TOUR_WARMUP",12,0,300) : cmn.env_int_clamped("NY_TOUR_SETTLE",4,0,120))
   def int need=cmn.env_int_clamped("NY_TOUR_FRAMES",6,1,1000)
   def f64 age=float(ticks()-_t0)/1e9
   if _phase==1 && age>=settle && _frames>=need {
      gfx.request_frame_capture()
      _phase=2 _frames=0
      return
   }
   if _phase==2 && _frames>=2 {
      mut str dir=cmn.env_trim("NY_TOUR_DIR")
      if dir.len==0 { dir="." }
      def str path=dir+"/"+to_str(v[0])+".png"
      def bool ok=gfx.snapshot(path)
      def pl=state.get("player",{})
      print("[tour] shot",v[0],ok ? "ok" : "fail",path,"t",age,"at",pl.get("x",0.0),pl.get("y",0.0),pl.get("z",0.0),"yaw",sim.get("yaw",0.0),"pitch",sim.get("pitch",0.0))
      _idx+=1 _phase=1 _t0=ticks() _frames=0
      if _idx>=_views.len {
         print("[tour] done")
         exit(0)
      }
   }
}
