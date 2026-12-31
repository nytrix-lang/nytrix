;; Timed lane drills on the firing range. Standing on a lane's start mat
;; (museum/design.ny, _firing) lays that lane's targets flat, counts down
;; three seconds, then lets them pop up one after another for 30 seconds.
;; Each takedown scores (a headshot counts double) and the target comes
;; back up after a short random wait. When time runs out the lane resets
;; and the best score per lane is kept for the session.
module core.os.render.viewer.engine.world.range.drill(update,on_down,pad_x,lane_z,LANES,PAD_X)
use core
use core.math (sqrt,abs)
use core.common as cmn
use core.os.render.viewer.engine.world.player.progress as progress
use core.os.render.viewer.engine.world.ground.island as island

def f64 PAD_X=76.4
def f64 RUN=30.0
def f64 COUNT=3.0
mut list LANES=[["Precision",19.5],["Steel row",23.5],["Movers",27.5],["Close quarters",31.5]]

fn pad_x() f64 { PAD_X }

fn lane_z(int lane) f64 { float(LANES[lane][1]) }

fn _roll(dict d) f64 {
   mut int s=int(d.get("drill_seed",12345))
   s=(s*1103515245+12345)&0x7fffffff
   d["drill_seed"]=s
   float((s>>8)&0xffff)/65535.0
}

fn _in_lane(dict target,int lane) bool {
   def home=target["home"]
   def f64 x=float(home[0]),z=float(home[1]),c=float(LANES[lane][1])
   x>38.0 && x<74.0 && z>c-2.0 && z<=c+2.0
}

;; Lay a target flat at once, away from the line, with a wait before it rises.
fn _flatten(dict target,f64 wait) {
   target["axis"]=[0.0,0.0,1.0] target["tip"]=[-1.0,0.0,0.0]
   target["down"]=true target["hp"]=0.0
   target["tilt"]=1.5708 target["spin"]=0.0
   target["time"]=wait
}

fn _start(dict d,int lane) {
   d["drill"]={"lane":lane,"count":COUNT,"time":RUN,"score":0,"heads":0,"result":0.0}
   for target in d["targets"] {
      if _in_lane(target,lane) { _flatten(target,COUNT+0.3+1.6*_roll(d)) }
   }
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[drill] start lane",lane,LANES[lane][0]) }
}

fn _finish(dict d) {
   def run=d["drill"]
   def int lane=int(run["lane"])
   def best=d.get("drill_best",[0,0,0,0])
   def int score=int(run["score"])
   run["best"]=score>int(best[lane])
   if score>int(best[lane]) { best[lane]=score }
   d["drill_best"]=best
   run["result"]=5.0 run["time"]=0.0
   progress.award(d,score*2,"Drill")
   for target in d["targets"] {
      if _in_lane(target,lane) && target.get("down",false) { target["time"]=0.0 }
   }
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[drill] done lane",lane,"score",score,"heads",run["heads"],"best",best[lane]) }
}

fn update(dict d,dict b,f64 dt) {
   "Start, run and finish lane drills. Call once a frame with the player body."
   ;; The range is in the training wing: lab only.
   if !island.halls() { return }
   def f64 bx=float(b["x"]),bz=float(b["z"])
   mut int on= -1
   if b.get("ground",false) && abs(bx-pad_x())<0.6 {
      mut int i=0
      while i<LANES.len {
         if abs(bz-lane_z(i))<0.6 { on=i }
         i+=1
      }
   }
   ;; Step off the mat before another run can start.
   def bool armed=d.get("drill_armed",true)
   def run=d.get("drill",{})
   def bool live=run.len>0 && (float(run["count"])>0.0 || float(run["time"])>0.0)
   if on>=0 && armed && !live { _start(d,on) d["drill_armed"]=false return }
   if on<0 { d["drill_armed"]=true }
   if run.len==0 { return }
   if float(run["result"])>0.0 { run["result"]=float(run["result"])-dt if float(run["result"])<=0.0 { d["drill"]={} } return }
   if float(run["count"])>0.0 { run["count"]=float(run["count"])-dt return }
   run["time"]=float(run["time"])-dt
   if float(run["time"])<=0.0 { _finish(d) }
}

fn on_down(dict d,dict target,bool head) bool {
   "A lane target fell. During a run it scores and comes back soon; true when the drill took it."
   def run=d.get("drill",{})
   if run.len==0 || float(run["count"])>0.0 || float(run["time"])<=0.0 { return false }
   if !_in_lane(target,int(run["lane"])) { return false }
   run["score"]=int(run["score"])+(head ? 2 : 1)
   if head { run["heads"]=int(run["heads"])+1 }
   target["time"]=0.7+1.6*_roll(d)
   true
}
