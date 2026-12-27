;; The lab as a test bench, on the live stage world (the scene's physics):
;;
;; Timeline: a snapshot every half second, the last minute kept (fewer
;; when the world is big). `,` steps back one checkpoint and holds the
;; world there; `.` steps forward, and past the newest it runs live
;; again, from wherever it was left. The player is not rewound.
;;
;; Probe: what is under the crosshair: the body (its node name, shape,
;; mass, speed, sleep) and its contacts this tick (count, summed normal
;; and friction impulse, deepest overlap), or the static hit point and
;; normal. `P` shows it on screen; NY_PROBE=1 also prints a `[probe]` line
;; every half second for drives to read.
module core.os.render.viewer.engine.world.suite(remember,scrub,held,timeline_text,probe,probe_lines,toggle_probe,EVERY)
use core
use core.math (sqrt,abs)
use core.common as cmn
use core.math.physics.storage as st
use core.math.physics.trace as cast
use core.math.physics.world as world
use core.math.physics.bvh (read_f,low,high)

;; Half a second at 60 Hz.
def int EVERY=30

;; At most a minute, and at most this many bytes of snapshots.
def int KEEP=120
def int BUDGET=268435456

;; ---------------------------------------------------------------- timeline
fn _fresh() dict { {"shots":[],"at":-1,"source":0,"first":0,"count":0,"limit":0,"hold":false} }

fn _copy(dict tl) dict { _fresh() }

fn _drop(dict tl) {
   for s in tl.get("shots",[]) { st.destroy(s) }
   tl["shots"]=[] tl["first"]=0 tl["count"]=0 tl["limit"]=0 tl["at"]= -1 tl["source"]=0 tl["hold"]=false
}

fn _timeline(dict state) dict {
   if !is_dict(state.get("timeline",0)) {
      if !world.own(state,"timeline",_fresh(),_copy,_drop) { return {} }
   }
   state["timeline"]
}

fn remember(dict state) {
   "Keep a checkpoint every EVERY ticks, reusing the oldest arena once full."
   def ptr w=state.get("world",0)
   if !w { return }
   def dict tl=_timeline(state)
   if tl.len==0 { return }
   if __ffi_untag_ptr(tl["source"])!=__ffi_untag_ptr(w) {
      _drop(tl)
      tl["source"]=w
      tl["limit"]=min(KEEP,int(BUDGET/st.snapshot_bytes(w)))
   }
   def int limit=int(tl["limit"])
   if limit<1 || bool(tl["hold"]) || int(read_f(w,3))%EVERY!=0 { return }
   ;; 'at' and 'count' are chronological. Physical slots stay in place,
   ;; including discarded future checkpoints when resuming an earlier pose.
   def list shots=tl["shots"]
   def int first=int(tl["first"]),next=int(tl["at"])+1
   def int slot=(first+next)%limit
   if slot==shots.len {
      def ptr copy=st.snapshot(w)
      if !copy { return }
      tl["shots"]=shots.append(copy)
   } elif !st.restore(shots[slot],w) { return }
   if next==limit { tl["first"]=(first+1)%limit }
   def int count=min(next+1,limit)
   tl["count"]=count
   tl["at"]=count-1
}

fn held(dict state) bool {
   "True while the timeline holds the world at a checkpoint."
   def tl=state.get("timeline",0)
   is_dict(tl) && bool(tl.get("hold",false))
}

fn scrub(dict state,int dir) str {
   "Step the world back (-1) or forward (+1) one checkpoint; forward past the newest runs live again."
   def ptr w=state.get("world",0)
   if !w { return "No world" }
   def dict tl=_timeline(state)
   if tl.len==0 { return "No timeline" }
   def list shots=tl["shots"]
   def int count=int(tl["count"])
   if count==0 || __ffi_untag_ptr(tl["source"])!=__ffi_untag_ptr(w) { return "No checkpoints yet" }
   mut int at=int(tl["at"])
   if dir>0 && at>=count-1 {
      tl["hold"]=false
      return "Live"
   }
   at=int(low(float(count-1),high(0.0,float(at+dir))))
   def int slot=(int(tl["first"])+at)%int(tl["limit"])
   if !st.restore(w,shots[slot]) { return "Restore failed" }
   tl["at"]=at
   tl["hold"]=true
   timeline_text(state)
}

fn timeline_text(dict state) str {
   def tl=state.get("timeline",0)
   if !is_dict(tl) { return "" }
   def int n=int(tl.get("count",0))
   if n==0 { return "" }
   def f64 back=float(n-1-int(tl["at"]))*float(EVERY)/60.0
   bool(tl.get("hold",false)) ? "Timeline  "+(back<0.01 ? "newest checkpoint" : "-"+to_str(back)+" s")+"  held  ( , back   . forward )" : "Timeline  live  "+to_str(n)+" checkpoints  ( , back )"
}

;; ---------------------------------------------------------------- probe
mut bool _probe_on=false
mut int _probe_log= -1

fn toggle_probe() bool {
   _probe_on=!_probe_on
   _probe_on
}

fn _kind(int k) str {
   k==st.SPHERE ? "sphere" : (k==st.BOX ? "box" : (k==st.CAPSULE ? "capsule" : (k==st.HULL ? "hull" : (k==st.FIELD ? "mesh" : (k==st.COMPOUND ? "compound" : "shape")))))
}

;; The nearest body whose bounding sphere the ray meets, as [row, distance].
fn _pick(ptr w,list eye,list dir,f64 far) list {
   def f64 ex=float(eye[0]),ey=float(eye[1]),ez=float(eye[2])
   def f64 dx=float(dir[0]),dy=float(dir[1]),dz=float(dir[2])
   mut int best=0
   mut f64 near=far
   for i in range(st.body_count(w)) {
      def int a=st.body(i+1)
      def f64 hx=read_f(w,a+7),hy=read_f(w,a+8),hz=read_f(w,a+9)
      def f64 r=sqrt(hx*hx+hy*hy+hz*hz)
      if r<=0.0 || r>8.0 { continue }
      def f64 px=read_f(w,a)-ex,py=read_f(w,a+1)-ey,pz=read_f(w,a+2)-ez
      def f64 t=px*dx+py*dy+pz*dz
      if t<0.0 || t>near { continue }
      def f64 qx=px-dx*t,qy=py-dy*t,qz=pz-dz*t
      ;; Boxes are picked a little inside their corners.
      if qx*qx+qy*qy+qz*qz<=r*r*0.7 { best=a near=t }
   }
   [best,near]
}

fn probe(dict state,dict scene,list eye,list dir) dict {
   "Probe the world along the view ray; {} when the probe is off."
   if !_probe_on && !cmn.env_truthy("NY_PROBE") { return {} }
   def ptr w=state.get("world",0)
   if !w || !is_list(eye) || eye.len<3 || !is_list(dir) || dir.len<3 { return {} }
   mut f64 far=30.0
   mut dict out={"hit":"none"}
   ;; The static scene first: a body behind a wall is not under the crosshair.
   def ptr tree=state.get("tree",0)
   if tree {
      def ptr q=st.scratch(w)
      if cast.ray(q,tree,float(eye[0]),float(eye[1]),float(eye[2]),float(dir[0])*far,float(dir[1])*far,float(dir[2])*far) {
         def f64 f=cast.fraction(q)
         far=f*far
         out={"hit":"static","distance":far,
            "point":[float(eye[0])+float(dir[0])*far,float(eye[1])+float(dir[1])*far,float(eye[2])+float(dir[2])*far],
            "normal":[cast.normal(q,0),cast.normal(q,1),cast.normal(q,2)]}
      }
   }
   def list pick=_pick(w,eye,dir,far)
   def int a=int(pick[0])
   if a>0 {
      mut int n=0
      mut f64 push,rub,deep=0.0,0.0,0.0
      for i in range(st.contact_count(w)) {
         def int j=st.contact(w,i)
         if int(read_f(w,j))!=a && int(read_f(w,j+1))!=a { continue }
         n+=1
         push+=read_f(w,j+6)
         def f64 fx=read_f(w,j+7),fy=read_f(w,j+8),fz=read_f(w,j+9)
         rub+=sqrt(fx*fx+fy*fy+fz*fz)
         deep=high(deep,-read_f(w,j+5))
      }
      def f64 vx=read_f(w,a+3),vy=read_f(w,a+4),vz=read_f(w,a+5)
      def f64 inv=read_f(w,a+6)
      mut str name="body "+to_str(st.dense_body_index(a))
      def int node=int(read_f(w,a+41))
      def data=scene.get("gltf_data",0)
      if node>=0 && is_dict(data) {
         def nodes=data.get("gltf",{}).get("nodes",[])
         if is_list(nodes) && node<nodes.len { name=to_str(nodes[node].get("name",name)) }
      }
      out={"hit":"body","name":name,"distance":float(pick[1]),"kind":_kind(int(read_f(w,a+10))),
         "mass":inv>0.0 ? 1.0/inv : 0.0,"speed":sqrt(vx*vx+vy*vy+vz*vz),"asleep":read_f(w,a+14)>0.0,
         "contacts":n,"normal":push,"friction":rub,"overlap":deep,"y":read_f(w,a+1)}
   }
   if cmn.env_truthy("NY_PROBE") {
      def int frame=int(read_f(w,3))
      if frame/EVERY!=_probe_log {
         _probe_log=frame/EVERY
         mut str line=""
         for l in probe_lines(out) { line=line.len>0 ? line+" | "+to_str(l) : to_str(l) }
         print("[probe]",line)
      }
   }
   out
}

fn _f(f64 v,int places=2) str {
   mut f64 k=1.0
   for i in range(places) { k*=10.0 }
   to_str(float(int(v*k+(v<0.0 ? -0.5 : 0.5)))/k)
}

fn probe_lines(dict p) list {
   "Short lines for the HUD panel and the [probe] log."
   def str hit=to_str(p.get("hit","none"))
   if hit=="body" {
      return [to_str(p["name"])+"  ("+to_str(p["kind"])+", "+_f(float(p["mass"]),1)+" kg"+(bool(p["asleep"]) ? ", asleep" : "")+")",
         "speed "+_f(float(p["speed"]))+" m/s   y "+_f(float(p["y"]))+"   at "+_f(float(p["distance"]),1)+" m",
         "contacts "+to_str(p["contacts"])+"   normal "+_f(float(p["normal"]),3)+" N s   friction "+_f(float(p["friction"]),3)+" N s",
         "deepest overlap "+_f(float(p["overlap"])*1000.0,1)+" mm"]
   }
   if hit=="static" {
      def list q=p["point"]
      def list n=p["normal"]
      return ["static scene at "+_f(float(p["distance"]),1)+" m",
         "point "+_f(float(q[0]))+", "+_f(float(q[1]))+", "+_f(float(q[2])),
         "normal "+_f(float(n[0]))+", "+_f(float(n[1]))+", "+_f(float(n[2]))]
   }
   ["nothing within 30 m"]
}
