;; Runtime adapter. Only the editor knows about commands and wall-clock time.
module core.os.render.viewer.engine.world.parts.physics(look,command,advance,drift,constrain,playing,edit)
use core
use core.str as str
use core.common as cmn
use core.math (abs,sqrt,exp,sin,cos,pow)
use core.os.render.viewer.play.player.rig.geometry as geo
use core.os.render.viewer.play.player.rig.driver as driver
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qrotate,qinverse,qbetween,qslerp,qnorm,qaxis)
use core.math.physics.storage as st
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.engine.world.exhibits.suite as suite
use core.os.render.viewer.engine.world.exhibits.tour as tour
use core.os.render.viewer.engine.world.exhibits.tas as tas
use core.math.physics.trace as cast
use core.math.physics.ragdoll as rag
use core.os.render.viewer.engine.world.player.practice as tuning
use core.math.physics.tumble as tumble
use core.os.render.viewer.engine.world.parts.rise as rise
use core.math.physics.skeleton as skeleton
use core.os.render.viewer.play.player.layers as layers
use core.os.render.viewer.play.player.locomotion as limbs
use core.os.render.viewer.engine.world.parts.blocks as blocks
use core.os.render.viewer.engine.game as game
use core.math.physics.instances as instances
use core.math.parse.3d.gltf as gltf
use core.math.physics.world as world
use core.math.physics.replay as tape
use core.math.physics.solver as solver
use core.math.physics.controller as controller
use core.math.physics.glider as glider
use core.os.render.viewer.engine.world.player.vitals as vitals
use core.os.render.viewer.play.player.rig.gait as gait
use core.math.physics.reaction as reaction
use core.math.physics.bvh as course_bvh
use core.math.physics.bvh (read_f,write_f,low,high)

;; Wall-run camera tilt in radians per unit of bank; the sign tilts away from the wall.
def f64 WALL_TILT=0.12
mut bool _one_read=false
mut bool _one_pose=false

fn playing(any scene) bool {
   if !is_dict(scene) { return false }
   def state = scene.get("physics", 0)
   is_dict(state) && bool(state.get("playing", false))
}

fn _stats(dict state,int start) {
   def ptr w=state.get("world")
   mut awake,asleep=0,0
   mut a=st.body(1)
   while a<=st.body(st.body_count(w)) {
      if read_f(w,a+6)>0.0 {
         if read_f(w,a+14)>0.0 { asleep+=1 } else { awake+=1 }
      }
      a+=st.BODY
   }
   state["active"]=awake state["sleeping"]=asleep
   state["contacts"]=st.contact_count(w)
   if state.get("react",false) { state["brace"]=reaction.effort(w) }
   state["frame"]=int(read_f(w,3))
   state["ms"]=float(ticks()-start)*0.000001
}

fn _tick(dict state) bool {
   def ptr w=state.get("world")
   if state.get("recording",false) { return tape.record(state.get("tape")) }
   if !state.contains("threaded") { state["threaded"]=cmn.env_truthy("NY_PHYS_THREADS") }
   if state["threaded"] && !state.get("physics_worker",0) && st.contact_count(w)>=128 && st.joint_count(w)==0 {
      state["physics_worker"]=solver.worker()
      if !state["physics_worker"] { state["threaded"]=false }
   }
   solver.step(w,1.0/60.0,8,state.get("physics_worker",0))
}

fn advance(dict scene,f64 dt) bool {
   def state=scene.get("physics",0)
   if !is_dict(state) || !state.get("playing",false) { return false }
   if suite.held(state) { return false }
   ;; NY_TIME_SCALE_PCT slows the simulation for frame-by-frame captures.
   if !state.contains("time_scale") { state["time_scale"]=float(cmn.env_int_clamped("NY_TIME_SCALE_PCT",100,1,400))/100.0 }
   _=blocks.step(state,low(0.1,high(0.0,dt))*float(state.get("rate",1.0))*float(state["time_scale"]))
   mut clock=float(state.get("clock",0.0))+low(0.1,high(0.0,dt))*float(state.get("rate",1.0))*float(state["time_scale"])
   def start=ticks()
   def step=1.0/60.0
   ;; At most NY_PHYS_MAX_STEPS (default 2) ticks a frame; older debt is
   ;; dropped. Catching up six ticks after one slow frame made the next frame
   ;; slow too, and bodies waking together then held the game at 15-20 fps
   ;; for ten frames at a time. Under load the world now runs briefly slow.
   if !state.contains("max_steps") { state["max_steps"]=float(cmn.env_int_clamped("NY_PHYS_MAX_STEPS",2,1,6)) }
   clock=low(clock,step*(float(state["max_steps"])+0.5))
   mut changed=false
   ;; The lab timeline can hold the world at a checkpoint (suite.scrub).
   def bool lab_scene=state.get("lab_scene",false)
   while clock>=step {
      if !_tick(state) {
         state["playing"]=false state["recording"]=false state["error"]="Contact or tape capacity exceeded"
         break
      }
      ;; Catch the boundary even when this display frame spans several ticks.
      if lab_scene && !state.get("museum_live",false) { suite.remember(state) }
      changed=true
      clock-=step
   }
   state["clock"]=clock
   if changed { _stats(state,start) }
   if lab_scene {
      def d=state.get("drill",{})
      if is_dict(d) && d.contains("eye") && d.contains("forward") { state["probe"]=suite.probe(state,scene,d["eye"],d["forward"]) }
   }
   if changed && state.get("museum_live",false) { _replay(state,dt) }
   changed
}

;; Museum exhibits replay. Once every body has slept for a few seconds,
;; the gallery world returns to how it stood when play began, so the
;; slides, rebounds and cascades run again instead of lying still. A
;; body the player holds or has just knocked stays awake and holds the
;; replay off. The copy belongs to one world: a rebuilt world takes a
;; fresh copy, and the old one is released.
fn _exhibit_copy(dict checkpoint) dict {
   ;; A new play arena captures its own initial pose on its first tick.
   {"arena":0,"source":0,"still":0.0}
}

fn _exhibit_release(dict checkpoint) {
   st.destroy(checkpoint.get("arena",0))
   checkpoint["arena"]=0 checkpoint["source"]=0 checkpoint["still"]=0.0
}

fn _replay(dict state,f64 dt) {
   def ptr w=state.get("world",0)
   if !w { return }
   if !state.get("exhibit",0) {
      if !world.own(state,"exhibit",_exhibit_copy({}),_exhibit_copy,_exhibit_release) { return }
   }
   def checkpoint=state["exhibit"]
   if __ffi_untag_ptr(checkpoint["source"])!=__ffi_untag_ptr(w) {
      _exhibit_release(checkpoint)
      checkpoint["arena"]=st.snapshot(w)
      if checkpoint["arena"] { checkpoint["source"]=w }
      return
   }
   if int(state.get("active",0))>0 { checkpoint["still"]=0.0 return }
   ;; Wait the usual four seconds of stillness.
   ;; The timeline owns the world while it holds a checkpoint.
   if suite.held(state) { checkpoint["still"]=0.0 return }
   def f64 still=float(checkpoint["still"])+low(0.1,high(0.0,dt))
   checkpoint["still"]=still
   if still<4.0 { return }
   def ptr copy=checkpoint["arena"]
   if copy && st.restore(w,copy) {
      checkpoint["still"]=0.0
      if cmn.env_truthy("NY_EXHIBIT_TRACE") { print("[exhibit] replay at",ticks()) }
   }
}

fn look(dict state,f64 x,f64 y,f64 z,f64 weight) bool {
   "Use the same quantized input for live edits and playback."
   if !(weight>=0.0 && weight<=1.0) { return false }
   def track=state.get("recording",false) ? state.get("tape") : 0
   tape.input(state.get("world",0),track,tape.Look,int(weight*1000.0+0.5),x,y,z)
}

fn _put_turn(ptr to,int i,list q) {
   for k in range(4) { store64_f64(to,float(q[k]),32*i+8*k) }
}

fn _get_turn(ptr from,int i) list {
   [load64_f64(from,32*i),load64_f64(from,32*i+8),load64_f64(from,32*i+16),load64_f64(from,32*i+24)]
}

;; Snapshot the simulated skeleton before destroying its arena. Use the
;; same bone rotations as ragdoll.pose. Cache local transforms only,
;; so movement during recovery carries the whole character with it.
fn _capture_fall(dict state,ptr w) dict {
   def bind=state["binding"],pose=state["player_pose"]
   def ids=bind["ids"],parents=geo.joint_parents()
   def arm=pose.get(bind["arm"])
   def points=dict(24),turns=dict(24)
   def bool whole=skeleton.solve(w)
   for i in range(st.body_count(w)) {
      def a=st.body(i+1)
      points[int(read_f(w,a+41))]=[read_f(w,a),read_f(w,a+1),read_f(w,a+2)]
      if whole { turns[int(read_f(w,a+41))]=skeleton.rotation(a) }
   }
   for i in range(whole ? 0 : st.joint_count(w)) {
      def j=st.joint(w,i)
      def a=st.resolve(w,int(read_f(w,j)))
      def b=st.resolve(w,int(read_f(w,j+1)))
      def id=int(read_f(w,a+41))
      if turns.contains(id) { continue }
      def delta=vec.vsub(points[int(read_f(w,b+41))],points[id])
      ;; Bind offset as ragdoll.pose reads it. The joint's own reference
      ;; direction follows the live body while the muscles run.
      def start=[read_f(w,b+42)-read_f(w,a+42),read_f(w,b+43)-read_f(w,a+43),read_f(w,b+44)-read_f(w,a+44)]
      if vec.vdot(delta,delta)>1e-10 && vec.vdot(start,start)>1e-10 { turns[id]=qbetween(start,delta) }
   }
   ;; Rebase the skeleton at the simulated pelvis. Keeping the original
   ;; armature origin would rotate the entire fall displacement on get-up.
   def hip=pose.get(ids[1])["T"]
   def root=vec.vsub(points[ids[1]],qrotate(arm["R"],hip))
   def chest=vec.vsub(points[ids[3]],points[ids[1]])
   def across=vec.vsub(points[ids[9]],points[ids[5]])
   def facing=vec.vcross(chest,across)
   ;; A body on its side (chest normal near level) rolls to hands and knees
   ;; like a face-down one; only a clearly face-up body rocks up over the
   ;; shoes. The plain sign test picked either at random for side landings
   ;; (facing y -0.06 and +0.005 in two 2026-12-22 falls).
   def f64 up_amount=float(facing[1])/high(0.001,sqrt(vec.vdot(facing,facing)))
   state["face_down"]=up_amount<0.35
   state["rise_up"]=up_amount
   state["rise_tilt"]=float(across[1])/high(0.001,sqrt(vec.vdot(across,across)))
   if cmn.env_truthy("NY_STEP_TRACE") { print("[getup] face_down",state["face_down"],"up",up_amount) }
   def local=dict(24)
   ;; Rotations by joint, four numbers each. Head and hands may have none of
   ;; their own; then they follow their parent.
   def ptr turn=zalloc(ids.len*64)
   _put_turn(turn,0,arm["R"]) _put_turn(turn,ids.len,arm["R"])
   for j in range(1,ids.len) {
      def id=ids[j]
      def int parent=int(parents[j])
      _put_turn(turn,j,qmul(_get_turn(turn,parent),pose.get(id)["R"]))
      def list spin=turns.get(id,[])
      if spin.len==4 { _put_turn(turn,ids.len+j,qmul(spin,_get_turn(turn,j))) }
      else { _put_turn(turn,ids.len+j,_get_turn(turn,j)) }
      def origin=j==1 ? root : points[ids[parent]]
      local[id]=[qnorm(qmul(qinverse(_get_turn(turn,ids.len+parent)),_get_turn(turn,ids.len+j))),
         qrotate(qinverse(_get_turn(turn,ids.len+parent)),vec.vsub(points[id],origin))]
   }
   free(turn)
   local[bind["arm"]]=[arm["R"],root]
   local
}

;; Share of the get-up spent reaching the squat.
def f64 SQUAT=0.52

;; Deep squat between lying and standing: weight over the shoes, chest over
;; the knees. Face down the hands push, face up they swing forward.
fn _squat(dict binding,bool prone) dict {
   def str key=prone ? "squat_push" : "squat_rock"
   if !binding.contains(key) {
      def calm=binding["calm"],ids=binding["ids"],made=dict(32)
      for j in range(1,ids.len) {
         def id=ids[j]
         mut list r=calm.get(id)["R"]
         if j==1 { r=qaxis(0,prone ? 38.0 : 16.0) }
         if j==2 || j==3 { r=qaxis(0,prone ? 13.0 : 19.0) }
         if j==12 || j==13 { r=qaxis(0,prone ? -21.0 : -14.0) }
         if j==14 { r=qmul(qaxis(2,9.0),qaxis(0,prone ? -132.0 : -112.0)) }
         if j==18 { r=qmul(qaxis(2,-9.0),qaxis(0,prone ? -112.0 : -104.0)) }
         if j==15 { r=qaxis(0,130.0) }
         if j==19 { r=qaxis(0,prone ? 126.0 : 128.0) }
         if j==16 { r=qaxis(0,prone ? -36.0 : -34.0) }
         if j==20 { r=qaxis(0,prone ? -34.0 : -40.0) }
         if j==5 || j==9 { r=qmul(qaxis(0,prone ? -78.0 : -58.0),r) }
         if j==6 || j==10 { r=qmul(qaxis(0,prone ? -8.0 : -30.0),r) }
         made[id]=r
      }
      binding[key]=made
   }
   binding[key]
}

fn _glide(f64 x) f64 {
   def f64 t=low(1.0,high(0.0,x))
   t*t*(3.0-2.0*t)
}

fn _recover(dict state,dict data,dict body) {
   def saved=body["recovery"]
   def t=rise.phase(body)
   if t>=1.0 || !state["binding"].contains("calm") {
      body["recovery"]=0 body["recovery_eye"]=[]
      state["binding"]["reset_contacts"]=true
      return
   }
   def bool prone=state.get("face_down",false)
   def pose=state["player_pose"],binding=state["binding"]
   def nodes=data["gltf"]["nodes"]
   def squat=_squat(binding,prone)
   ;; Two eased halves. Face down the hands and knees lead. Face up the
   ;; knees come to the chest first, then the trunk rocks over the shoes.
   def f64 travel=_glide(t/0.91)
   for i in range(binding["ids"].len) {
      def id=i==0 ? binding["arm"] : binding["ids"][i]
      def rec=pose.get(id),from=saved.get(id)
      def goal=rec.get("T",nodes[id].get("translation",[0.0,0.0,0.0]))
      ;; Never feed the physical blend back through clip smoothing.
      if !rec.contains("base_rotation") { rec["base_rotation"]=rec["R"] }
      if i==1 && !rec.contains("base_translation") { rec["base_translation"]=goal }
      def bool leg=i>=14,trunk=i<=3
      def f64 delay=rise.lead(i,float(body.get("rise_tilt",0.0)))
      def f64 begin=delay+(prone ? (trunk ? 0.05 : 0.0) : (leg ? 0.0 : (trunk ? 0.14 : 0.07)))
      def f64 finish=delay*0.45+(prone ? (trunk ? SQUAT : 0.46) : (leg ? 0.30 : SQUAT+0.04))
      def f64 gather=_glide((t-begin)/(finish-begin)),stand=_glide((t-SQUAT+0.10)/(1.10-SQUAT))
      def middle=i==0 ? rec["R"] : squat.get(id)
      rec["R"]=qslerp(qslerp(from[0],middle,gather),rec["R"],i==0 ? 0.0 : stand)
      rec["T"]=vec.vmad(from[1],vec.vsub(goal,from[1]),travel)
   }
   ;; Whatever is lowest carries the weight: chest and knees, then the shoes.
   ;; The shoes stay out of the floor to the end: the eased stand bent a
   ;; foot toe-down 5 cm into it after the cradle let go (pose matrix
   ;; 20-getup SINK).
   def f64 weight=_glide((1.0-t)/0.31)*_glide(t*7.0)
   limbs.cradle(binding,pose,nodes,body,high(0.0,weight),_glide(t*5.0))
}

fn _fall_copy(dict fall) dict {
   ;; A play session starts upright; the suspended edit fall keeps its arena.
   {"arena":0,"anchor":{},"age":0.0,"tick":0.0,"still":0.0}
}

fn _fall_release(dict fall) {
   def ptr w=fall.get("arena",0)
   fall["arena"]=0 fall["anchor"]={} fall["rise_requested"]=false
   fall["age"]=0.0 fall["tick"]=0.0 fall["still"]=0.0
   st.destroy(w)
}

fn _fall_owner(dict state) dict {
   if !state.get("fall",0) {
      if !world.own(state,"fall",_fall_copy({}),_fall_copy,_fall_release) { return {} }
   }
   state["fall"]
}

fn _stand(dict state,bool recover=false,list at=[]) {
   def fall=state.get("fall",{})
   def ptr w=fall.get("arena",0)
   if !w { return }
   def a=st.body(1)
   def b=state["player"]
   def safe=controller.spawn(read_f(w,a),read_f(w,a+1),read_f(w,a+2),float(b["yaw"]))
   if at.len==3 { safe["x"]=at[0] safe["y"]=at[1] safe["z"]=at[2] }
   else { controller.rejoin(safe,b,st.scratch(w),state["tree"]) }
   if recover {
      safe["recovery"]=_capture_fall(state,w)
      def f64 dx=float(safe["x"])-read_f(w,a),dz=float(safe["z"])-read_f(w,a+2)
      safe["rise_time"]=rise.duration(float(state["rise_up"]),sqrt(dx*dx+dz*dz))
      safe["rise_tilt"]=state["rise_tilt"]
      safe["recovery_eye"]=state.get("fall_eye",[])
      state["binding"]["previous"]={}
      state["binding"]["time"]=0.0
      state["drill"]["reload"]=0.0
      state["drill"]["flash"]=0.0
      state["drill"]["draw"]=1.0
      state["drill"]["pickup"]=false
      state["binding"]["reset_contacts"]=true
   }
   state["player"]=safe
   _fall_release(fall)
   state["player_pose"]={}
}

fn common_trace() bool { cmn.env_truthy("NY_RAGDOLL_TRACE") }

fn _collapse(dict state,dict data) {
   def pose=state.get("player_pose",{})
   if common_trace() { print("[ragdoll] pose",pose.len,"clips",state["binding"].contains("clips")) }
   if pose.len==0 || !state["binding"].contains("clips") { return }
   def fall=_fall_owner(state)
   if fall.len==0 { return }
   ;; Restore the locally hidden head before measuring live bone lengths.
   def neck=state["binding"]["ids"][12]
   pose.get(neck)["S"]=[1.0,1.0,1.0]
   def ptr w=st.create(24,state["tree"])
   if !w { return }
   def binding=state["binding"]
   def initial=dict(24)
   initial[binding["arm"]]=pose.get(binding["arm"])
   for i in range(1,binding["ids"].len) {
      def id=binding["ids"][i]
      initial[id]=pose.get(id)
   }
   def int count=rag.bind(w,data,binding.get("skin",-1),0.0,0.0,0.0,initial,float(state["player"]["feet"]))
   if common_trace() { print("[ragdoll] bound",count,"of",binding["ids"].len-1) }
   if count!=binding["ids"].len-1 { st.destroy(w) return }
   def b=state["player"]
   ;; Carry the last two animated samples into the physical links. Remove
   ;; pelvis drift first so the capsule owns the translational momentum.
   def f64 interval=float(b.get("sample_interval",0.0))
   def history=b.get("outgoing",{})
   def older=interval>=0.002 && interval<=0.10 && history.len>0 ? gltf.gltf_rebuild_animated_mats(data,history) : {}
   def root=st.body(1)
   def old_root=older.get(int(read_f(w,root+41)),[])
   mut f64 mass=0.0,px=0.0,py=0.0,pz=0.0
   for i in range(st.body_count(w)) {
      def a=st.body(i+1)
      def old=older.get(int(read_f(w,a+41)),[])
      mut f64 dx=0.0,dy=0.0,dz=0.0
      if old.len>=16 && old_root.len>=16 {
         dx=read_f(w,a)-read_f(w,root)-float(old[12])+float(old_root[12])
         dy=read_f(w,a+1)-read_f(w,root+1)-float(old[13])+float(old_root[13])
         dz=read_f(w,a+2)-read_f(w,root+2)-float(old[14])+float(old_root[14])
      }
      def f64 gain=0.72/high(0.002,high(interval,sqrt(dx*dx+dy*dy+dz*dz)/4.5))
      write_f(w,a+3,gain*dx) write_f(w,a+4,gain*dy) write_f(w,a+5,gain*dz)
      if read_f(w,a+6)>0.0 {
         def f64 m=1.0/read_f(w,a+6)
         mass+=m px+=m*gain*dx py+=m*gain*dy pz+=m*gain*dz
      }
   }
   ;; A swinging leg must not launch the whole body. Preserve relative
   ;; link velocities and give the centre of mass the incoming momentum.
   def f64 inv=mass>0.0 ? 1.0/mass : 0.0
   def f64 vx=float(b["vx"])-px*inv,vy=float(b["vy"])-py*inv,vz=float(b["vz"])-pz*inv
   for i in range(st.body_count(w)) {
      def a=st.body(i+1)
      write_f(w,a+3,read_f(w,a+3)+vx)
      write_f(w,a+4,read_f(w,a+4)+vy)
      write_f(w,a+5,read_f(w,a+5)+vz)
   }
   def a=st.body(1)
   def anchor=controller.spawn(read_f(w,a),read_f(w,a+1)-0.75,read_f(w,a+2),float(b["yaw"]))
   _fall_release(fall)
   fall["arena"]=w fall["anchor"]=anchor
   fall["prev_x"]=read_f(w,a) fall["prev_y"]=read_f(w,a+1) fall["prev_z"]=read_f(w,a+2)
}

;; Knocked out (vitals.out): lie for DOWN_TIME seconds with a countdown,
;; then stand at once with full health and shield; the next walking frame
;; moves the player to the checkpoint (the game's recall hook). True when it stood.
def f64 DOWN_TIME=3.0

fn _down(dict state,f64 dt) bool {
   def v=vitals.of(state)
   if !v.get("out",false) { return false }
   def d=state["drill"]
   def f64 t=float(d.get("down_t",0.0))+low(0.1,high(dt,0.0))
   d["down_t"]=t
   def int left=1+int(DOWN_TIME-t)
   d["post_msg"]="Down. Back at the checkpoint in "+to_str(left)
   d["post_msg_time"]=0.3
   if t<DOWN_TIME { return false }
   v["out"]=false v["health"]=1.0 v["shield"]=1.0 v["hurt"]=0.0
   d["down_t"]=0.0
   d["downs"]=int(d.get("downs",0))+1
   d["respawn"]=true
   d["sentry_grace"]=3.0
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[down] back, downs",d["downs"]) }
   _stand(state,false)
   true
}

fn _fallen(dict state,dict sim,f64 dt) bool {
   def fall=state.get("fall",{})
   def ptr w=fall.get("arena",0)
   if !w { return false }
   mut f64 t=float(fall["tick"])+low(0.1,high(dt,0.0))
   def a=st.body(1)
   mut bool advanced=false
   while t>=1.0/60.0 {
      fall["prev_x"]=read_f(w,a)
      fall["prev_y"]=read_f(w,a+1)
      fall["prev_z"]=read_f(w,a+2)
      def f64 age=float(fall["age"])
      if tumble.update(w,1.0/60.0,state["tree"]) { tumble.ground(w,1.0/60.0) }
      fall["age"]=age+1.0/60.0
      solver.step(w)
      tumble.contain(w,state["tree"])
      ;; Require both the pelvis and the mass-weighted links to slow down.
      ;; Require support, low velocity and space to rise at the same spot.
      def f64 vx=read_f(w,a+3),vy=read_f(w,a+4),vz=read_f(w,a+5)
      ;; Draped over an edge or creeping down a slope a body never lies quite
      ;; still: ask for less the longer it has been down, or once told to rise.
      def bool told=fall.get("rise_requested",false)
      def f64 patience=low(1.0,high(0.0,(age-(told ? 1.0 : 2.4))/2.4)),pace=vx*vx+vy*vy+vz*vz
      def bool quiet=pace<0.20+2.6*patience*patience && (patience>0.6 || tumble.settled(w))
      fall["still"]=quiet ? float(fall.get("still",0.0))+1.0/60.0 : 0.0
      ;; Knocked out: no standing up here; _down brings the player back.
      def bool requested=fall.get("rise_requested",false)
      def bool ready=requested ? (age>=1.1 && float(fall["still"])>=0.10) : (tuning.auto_rise && age>=1.25 && float(fall["still"])>=tuning.rest_time)
      if ready && !vitals.of(state).get("out",false) {
         def q=st.scratch(w)
         def f64 x=read_f(w,a),y=read_f(w,a+1),z=read_f(w,a+2)
         def spot=rise.spot(q,state["tree"],x,y,z,patience>0.5 ? 0.5 : 0.68)
         if spot.len==3 { _stand(state,true,spot) return false }
         ;; Afloat, or wedged where nobody can stand: rather out of it than
         ;; down for good.
         if age>5.0 && pace<6.0 { _stand(state,true) return false }
      }
      advanced=true
      t-=1.0/60.0
   }
   fall["tick"]=t
   ;; Render the camera between the two known pelvis samples. Never
   ;; extrapolate a fast impact through a collider.
   def f64 f=t*60.0
   def anchor=fall["anchor"]
   anchor["x"]=float(fall["prev_x"])*(1.0-f)+read_f(w,a)*f
   anchor["y"]=float(fall["prev_y"])*(1.0-f)+read_f(w,a+1)*f-0.75
   anchor["z"]=float(fall["prev_z"])*(1.0-f)+read_f(w,a+2)*f
   anchor["clock"]=float(anchor["clock"])+low(0.1,high(dt,0.0))
   anchor["yaw"]=float(sim.get("yaw",anchor["yaw"]))
   anchor["pitch"]=float(sim.get("pitch",0.0))
   state["trigger"]=false
   state["action"]=""
   if advanced { state["pose_changed"]=true }
   state["fall_eye"]=controller.view(anchor,st.scratch(w),state["tree"],1)
   true
}

fn command(dict scene,str action,int count=1) str {
   "Lazy scene construction keeps ordinary camera and material renders free of physics overhead."
   mut state=scene.get("physics",{})
   def data=scene.get("gltf_data",0)
   if !is_dict(data) { return "Load a glTF scene first" }
   if action=="stop" {
      if !state.get("edit_world",0) { return "Already stopped" }
      scene["physics"]=world.end_play(state)
      return "Edit state restored"
   }
   if action=="reset" {
      world.release(state)
      scene["physics"]={}
      if scene.contains("original_parts") {
         scene["parts"]=scene.get("original_parts")
         for part in scene.get("parts") {
            if part.contains("editor_visible") { part["visible"]=part.get("editor_visible") }
         }
      }
      scene["copies"]=[] scene["physics_edits"]={}
      scene["instance"]=0
      scene["node_drafts"]={}
      return "Reset"
   }
   if action=="toggle" { return command(scene,playing(scene) ? "pause" : "play",1) }
   if action=="pause" { state["playing"]=false return "Paused" }
   if action=="fly" {
      _stand(state)
      state["trigger"]=false state["action"]=""
      ;; The range and its player stay in the world. Without a range there
      ;; is nobody to leave behind.
      def bool stay=scene.get("practice",false) && state.contains("drill") && state.get("player",{}).contains("x")
      if state.get("walk",false) { state["return_player"]=state.get("player",{}) }
      state["walk"]=false state["ghost"]=stay state["idle_shoulder"]= -1
      if !stay { state["player"]={} state["player_pose"]={} }
      return "Fly camera"
   }
   if action=="kick" {
      if !state.get("walk",false) || !state.get("player",{}).contains("kick") { return "Start walking first" }
      controller.kick(state["player"])
      return "Recoil preview"
   }
   def rebuild=action=="ragdoll" || action=="rebuild"
   if !state.contains("world") || rebuild {
      ;; Uploaded primitives can be batched, skinned or stripped of CPU pointers.
      ;; Reacquire the original indexed glTF stream once per editable scene.
      def bool staged=cmn.env_truthy("NY_SCENE_STAGE_TRACE")
      def int t_source=ticks()
      if !scene.contains("physics_source") {
         def group=gltf.gltf_to_mesh_group_indexed(data,0,0)
         if !is_dict(group) { return "Missing CPU geometry" }
         scene["physics_source"]=group.get("parts",[])
      }
      def original=scene.get("physics_source",[])
      def edits=scene.get("physics_edits",{})
      def copies=scene.get("copies",[])
      def int t_expand=ticks()
      def parts=instances.expand(original,edits,copies,false)
      if parts.len==0 { return "Missing CPU geometry" }
      def int t_build=ticks()
      def next=world.build(data,parts,action=="ragdoll",edits,scene.get("draw_ground",false))
      if staged { print("[scene:stage] physics source_ms",float(t_expand-t_source)/1e6,"expand_ms",float(t_build-t_expand)/1e6,"build_ms",float(ticks()-t_build)/1e6,"parts",parts.len) }
      if !next.contains("world") { return to_str(next.get("error","Could not bind scene or skin")) }
      if !scene.contains("original_parts") {
         scene["original_parts"]=scene.get("parts",[])
         for part in scene.get("original_parts") { part["editor_visible"]=part.get("visible",true) }
      }
      scene["parts"]=instances.expand(scene.get("original_parts"),edits,copies,true)
      world.release(state)
      state=next
      state["has_torso"]=reaction.chest(state.get("world"))>0
      scene["physics"]=state
   }
   _=blocks.initialize(state,data)
   _=_fall_owner(state)
   if action=="play" || action=="step" || action=="start" || action=="ragdoll" || action=="record" {
      if !state.get("edit_world",0) {
         def int t_copy=ticks()
         def copy=world.begin_play(state)
         if cmn.env_truthy("NY_SCENE_STAGE_TRACE") { print("[scene:stage] physics begin_play_ms",float(ticks()-t_copy)/1e6) }
         if !copy.get("world",0) { return "Could not allocate simulation snapshot" }
         scene["physics"]=copy
         state=copy
      }
   }
   def ptr w=state.get("world")
   def start=ticks()
   if action=="colliders" || action=="bvh" || action=="hide" {
      state["debug"]=action=="colliders" ? 1 : action=="bvh" ? 2 : 0
      return "Overlay "+action
   }
   if action=="walk" || action=="follow" || action=="left" || action=="front" {
      _stand(state)
      if !st.geometry(w) { return "No static geometry" }
      state["walk"]=true
      if state.get("ghost",false) { state["ghost"]=false state["return_player"]=state["player"] state["player"]={} }
      state["binding"]=state.get("ragdoll",false) ? dict(0) : gait.player_binding(data.get("gltf",{}))
      state["shoulder"]=action=="walk" ? 0 : (action=="left" ? -1 : (action=="front" ? 2 : 1))
      state["player_pose"]={}
      if action=="walk" { return "Walk camera" }
      return state["binding"].len>0 ? "Follow robot" : "Shoulder camera"
   }
   def track=state.get("recording",false) ? state.get("tape") : 0
   if action=="nudge" || action=="impulse" || action=="impact" || action=="shot" {
      if !reaction.chest(w) { return "Bind a rig with a chest first" }
      def hard=action=="impact" || action=="shot"
      if !tape.input(w,track,tape.Nudge,0,hard ? -12.0 : 4.0,hard ? 0.0 : 1.5,hard ? 18.0 : 6.0) { return "Torso input rejected" }
      return hard ? "Torso impact" : "Torso impulse"
   }
   if action=="push" || action=="drop" {
      def drop=action=="drop"
      if !tape.input(w,track,tape.Push,0,0.0,drop ? -5.0 : 0.0,drop ? 0.0 : 1.0) { return "Rig input rejected" }
      return drop ? "Rig drop" : "Rig push"
   }
   if action=="grab" || action=="release" || action=="override" {
      if !state.get("react",false) { return "Enable reactive pose first" }
      if action=="override" {
         if !tape.input(w,track,tape.Override,count) { return "Override rejected" }
         return count<0 ? "Automatic response" : reaction.states[count]
      }
      if !tape.input(w,track,tape.Tether,0,action=="grab" ? 1.0 : 0.0) { return "Hand input rejected" }
      return action=="grab" ? "Hand pinned" : "Hand released"
   }
   if action=="react" || action=="drive" {
      def reactive=action=="react"
      if !state.get("ragdoll",false) { return "Bind a ragdoll first" }
      if reactive && !reaction.chest(w) { return "Bind a rig with a chest first" }
      def on=!state.get(action,false)
      if !tape.input(w,track,reactive ? tape.React : tape.Drive,0,on ? 1.0 : 0.0) { return "Motor input rejected" }
      state["react"]=reactive && on
      state["drive"]=!reactive && on
      if reactive { return on ? "Reactive pose on" : "Reactive pose off" }
      return on ? "Pose drive on" : "Pose drive off"
   }
   if action=="record" {
      def fresh=tape.begin(w)
      if !fresh { return "Tape allocation failed" }
      tape.release(state.get("tape",0))
      state["tape"]=fresh
      state["recording"]=true state["playing"]=true
      return "Recording"
   }
   if action=="replay" {
      if tape.pending(state.get("tape",0)) { return "Step once to record pending inputs" }
      state["recording"]=false state["playing"]=false
      def result=tape.play(state.get("tape",0))
      _stats(state,start)
      if result<0 { return "No recording" }
      if result>0 { return "Diverged on tick "+to_str(result) }
      return "Verified "+to_str(tape.length(state.get("tape")))+" ticks / "+to_str(solver.checksum(w))
   }
   if action=="step" {
      state["playing"]=false
      mut i=0
      while i<count && i<36000 {
         if !_tick(state) { return "Contact or tape capacity exceeded" }
         i+=1
      }
   } elif action=="play" || action=="ragdoll" || action=="start" { state["playing"]=true }
   elif action!="rebuild" { return "Unknown physics command" }
   _stats(state,start)
   "Frame "+to_str(state.get("frame"))+" / "+to_str(st.body_count(w))+" bodies / "+to_str(state.get("contacts"))+" contacts"
}

fn _wet_hands(dict state,dict body) {
   ;; Both arms are needed in the water. Put the weapon away on the way in
   ;; and give the same one back on the way out.
   if !state.contains("drill") { return }
   def d=state["drill"]
   def bool wet=body.get("swimming",false)
   if wet && int(d["held"])>=0 {
      d["dry"]=int(d["held"])
      state["action"]="select" state["slot"]= -1
   } elif wet { if state.get("action","")!="" && state["action"]!="fall" { state["action"]="" } }
   elif int(d.get("dry",-1))>=0 && body["ground"] {
      state["action"]="select" state["slot"]=int(d["dry"])
      d["dry"]= -1
   }
}

fn _present(dict state,dict scene,dict body,ptr q,ptr tree,int shoulder,bool first,f64 dt) {
   ;; Sample the player's pose for this display frame.
   if (shoulder!=0 || first) && state.get("binding",{}).len>0 {
      ;; Only decimate a settled breathing clip. All actions and view
      ;; changes invalidate immediately, including the first frame of a shot.
      def armed=body.get("armed",false)
      ;; The receiver is evaluated every frame, including at rest.
      def bool reaching=body.contains("hand_contact") || body.contains("hand_contacts") || body.get("interaction",{}).len>0 || body.contains("motion_targets") || body.contains("motion_delta")
      def steady=!reaching && !armed && float(body.get("jab",0.0))==0.0 && float(body.get("guard",0.0))<0.01 && float(body.get("hook_weight",0.0))<0.01 && float(body.get("holster",0.0))<=0.0
      def f64 now=float(body["clock"])
      def bool quiet=float(body.get("fly_w",0.0))<=0.0 && float(body.get("brake",0.0))<=0.0 && !body.get("wall_rotation",0) && !body.get("recovery",0) && !layers.active(body) && steady && body["ground"] && float(body["landing"])>=0.7 &&
      float(body["stride"])<0.001 && float(body["roll"])==0.0 && float(body["mantle"])==0.0 &&
      float(body["crouch"])<0.001 && !body["duck"] && !body["low"] && float(body["prone"])<0.001 &&
      (float(body["aim"])<0.001 || float(body["aim"])>0.999) && float(body["kick"])<0.001 && abs(float(body["lean"]))<0.001 &&
      abs(float(body["sway"]))<0.001 && abs(float(body["heave"]))<0.001 && !body.get("pivot",false)
      if quiet && state.get("idle_shoulder",-1)==shoulder && state.get("idle_first",false)==first &&
      state.get("idle_yaw",9999.0)==body["yaw"] && state.get("idle_pitch",9999.0)==body["pitch"] &&
      state.get("idle_feet",9999.0)==body["feet"] && state.get("idle_tool",-2)==body.get("tool",-1) &&
      state.get("idle_ads",false)==(float(body["aim"])>0.999) && state.get("player_pose",{}).len>0 &&
      dt>0.0 && now>=float(state["idle_time"]) && now-float(state["idle_time"])<1.0/30.0 { return }
      state["idle_shoulder"]=quiet ? shoulder : -1
      state["idle_tool"]=body.get("tool",-1)
      state["idle_ads"]=float(body["aim"])>0.999
      state["idle_first"]=first
      state["idle_yaw"]=body["yaw"]
      state["idle_pitch"]=body["pitch"]
      state["idle_feet"]=body["feet"]
      state["idle_time"]=now
      ;; Sample body and receiver on the same display frame.
      ;; Keep breathing in shoulder view. An idle, level first-person
      ;; camera cannot see the body, so avoid reskinning it every tick.
      def list key=[first,bool(body.get("recovery",0)),body.get("tool",-1),body["x"],body["y"],body["z"],body["yaw"],body["pitch"],body["feet"],body["phase"],body["reach"],
         int(float(body["stride"])*500.0),int(float(body["sway"])*500.0),int(float(body["land"])*500.0),
         int(float(body["aim"])*500.0),int(float(body["lean"])*500.0),int(float(body["kick"])*500.0),body["ground"],float(body.get("fly_w",0.0))]
      def bool visible=reaching || float(body.get("fly_w",0.0))>0.0 || float(body.get("jab",0.0))>0.0 || float(body.get("guard",0.0))>0.05 || float(body.get("hook_weight",0.0))>=0.01 || float(body.get("holster",0.0))>0.0 || body.get("recovery",0) || layers.active(body) || float(body["crouch"])>0.001 || body.get("armed",false) || !first || float(body["pitch"])< -18.0 || float(body["aim"])>0.001 ||
      float(body["prone"])>0.001 || float(body["landing"])<0.7 || !body["ground"]
      ;; A pending collapse needs a fresh pose even from an idle first-person
      ;; view, or a knock-out while standing still never drops the body.
      if (visible && state["binding"].contains("clips")) || state.get("player_pose",{}).len==0 || key!=state.get("player_key",[]) || body.get("collapse_pending",false) {
         state["player_key"]=key
         body["outgoing"]=state.get("player_pose",{})
         body["sample_interval"]=now-float(state["binding"].get("time",now))
         body["probe"]=[q,tree]
         state["player_pose"]=gait.player_pose(state["binding"],body,scene["gltf_data"])
         state["player_nodes"]=scene["gltf_data"]["gltf"]["nodes"]
         if body.get("recovery",0) { _recover(state,scene["gltf_data"],body) }
         state["pose_changed"]=true
         if body.get("collapse_pending",false) {
            body["collapse_pending"]=false
            _collapse(state,scene["gltf_data"])
         }
      }
   }
}

fn _flight_eye(dict binding,dict pose,list nodes,dict b,list eye,ptr q,ptr tree) list {
   def f64 fly=low(1.0,high(0.0,float(b.get("fly_w",0.0))))
   if fly<=0.0 || !binding.contains("arm") || pose.len==0 { return eye }
   def head=limbs.bone_chain(pose,nodes,binding["ids"],binding["arm"],[1,2,3,12,13])
   def anatomical=vec.vadd(head[0][4],qrotate(head[1][4],binding.get("eye_local",[0.0,0.055,0.060])))
   def heading=qmul(qaxis(1,-float(b["yaw"])),qaxis(0,float(b["pitch"])))
   def forward=qrotate(heading,[0.0,0.0,-1.0])
   ;; The helmet is hidden in FPS; retain six centimetres in front of its
   ;; eye landmark and follow the completed, shared pose rather than an
   ;; upright controller height. The same fly_w eases in and out.
   def target=vec.vmad(anatomical,forward,0.06)
   def lens=vec.vmad(eye,vec.vsub(target,eye),fly)
   ;; This chain already contains the chest (joint 3), so keep its typed
   ;; point instead of unpacking a second temporary chest-chain result.
   def list chest=head[0][2]
   def ray=vec.vsub(lens,chest)
   if cast.sphere(q,tree,chest[0],chest[1],chest[2],ray[0],ray[1],ray[2],0.085) {
      return vec.vmad(chest,ray,high(0.0,cast.fraction(q)-0.01))
   }
   lens
}

;; A lens within a hand of the water is cut open by its near plane: the
;; surface shows as a flat band with the bed bare below it. Keep to the side
;; the lens came from until it is through.
def f64 LENS_CLEAR=0.11

fn _dry_lens(dict body,list eye) list {
   def f64 y=float(eye[1]),level=game.water(float(eye[0]),float(eye[2]),y)
   if level< -900.0 { body["lens_under"]=false return eye }
   def f64 over=y-level
   def bool near=abs(over)<LENS_CLEAR
   def bool under=near ? bool(body.get("lens_under",over<0.0)) : over<0.0
   body["lens_under"]=under
   if !near { return eye }
   [eye[0],level+(under ? -LENS_CLEAR : LENS_CLEAR),eye[2]]
}

fn drift(dict scene,list eye,f64 dt) bool {
   "Keep the range alive under a free camera: platforms travel, targets fall and the player stands where they were left."
   def state=scene.get("physics",0)
   if !is_dict(state) || state.get("walk",false) || !state.get("ghost",false) { return false }
   def tree=state.get("tree",0),body=state.get("player",{})
   if !tree || !body.contains("x") { return false }
   def q=st.scratch(state.get("world"))
   game.platforms(state,body,scene["gltf_data"]["gltf"]["nodes"],q,dt)
   controller.advance(body,q,tree,{"yaw":body["yaw"],"pitch":0.0,"water_level":game.water(float(body["x"]),float(body["y"]),float(body["z"]))},dt)
   if dt>0.0 { game.platforms_after(state,body) }
   body["first_person"]=false body["eye_pose"]=false
   def int before=int(state.get("shoulder",0))
   state["shoulder"]=1 state["view_shoulder"]=1 state["trigger"]=false state["action"]=""
   state["defer_shot"]=false
   game.update(state,body,controller.view(body,q,tree,1),q,tree,{},dt)
   if state.contains("drill") { state["drill"]["eye"]=eye }
   _present(state,scene,body,q,tree,1,false,dt)
   state["shoulder"]=before
   true
}

;; The camera already follows the lower cap. Do not subtract the prone swim pose twice.
fn eye_height(dict body) f64 { float(controller.head_eye(body)[1]) }

fn _spawn_view(dict state,dict sim) {
   ;; Hold the requested view during startup, but never undo an accepted
   ;; mouse or stick movement, even on the first frame after a reload.
   def hold=state["spawn_yaw"]
   if int(hold[1])<=0 { return }
   def f64 yaw=float(hold[0])
   if sim.get("look_applied",false) {
      state["spawn_yaw"]=[yaw,0]
      return
   }
   sim["yaw"]=yaw sim["target_yaw"]=yaw
   if state.contains("spawn_pitch") {
      sim["pitch"]=float(state["spawn_pitch"])
      sim["target_pitch"]=float(state["spawn_pitch"])
   }
   state["spawn_yaw"]=[yaw,int(hold[1])-1]
}

fn constrain(dict scene,dict sim,f64 px,f64 py,f64 pz,f64 frame_dt) {
   def state=scene.get("physics",0)
   if !is_dict(state) { return }
   ;; NY_TIME_SCALE_PCT slows the player as well as the props (debug captures).
   if !state.contains("time_scale") { state["time_scale"]=float(cmn.env_int_clamped("NY_TIME_SCALE_PCT",100,1,400))/100.0 }
   def f64 dt=frame_dt*float(state["time_scale"])
   def tree=blocks.collision(state)
   if !tree || !state.get("walk",false) { return }
   def q=st.scratch(state.get("world"))
   def s=high(1e-8,float(scene.get("fit_scale",1.0)))
   def x,y,z=float(scene.get("fit_tx",0.0)),float(scene.get("fit_ty",0.0)),float(scene.get("fit_tz",0.0))
   ;; Bind the scene before station selection and the first water query.
   ;; Scene generation runs on a worker and never changes active play.
   def bool open_air=scene.get("practice",false)
   def dict reach=open_air ? game.traversal(to_str(scene.get("procedural_spec",""))) : {}
   if !state.get("player",{}).contains("x") {
      state["player"]=controller.spawn((px-x)/s,(py-y)/s-1.42,(pz-z)/s,float(sim.get("yaw",0.0)))
      ;; Debug: NY_SPAWN="x,y,z[,yaw[,pitch]]" starts the player there (scene metres,
      ;; yaw in degrees, 90 faces +X), for filming moves at a chosen wall or
      ;; ledge. Default off.
      mut str at=cmn.env_trim("NY_SPAWN")
      ;; A world gate's arrival ("x,y,z,yaw", runtime _poll_travel) wins.
      if to_str(state.get("arrive","")).len>0 { at=to_str(state["arrive"]) state["arrive"]="" }
      ;; NY_LAB_STATION=<name> starts at a lab station (plan.stations).
      def str named=cmn.env_trim("NY_LAB_STATION")
      if at.len==0 && named.len>0 && reach.get("lab",false) {
         def list p=plan.station(named)
         if p.len==5 {
            at=to_str(p[0])+","+to_str(p[1])+","+to_str(p[2])+","+to_str(p[3])+","+to_str(p[4])
            print("[station]",named,"at",at)
         } else {
            mut list known=[]
            for e in plan.stations() { known=known.append(to_str(e[0])) }
            print("[station] unknown",named,"· known:",known)
         }
      }
      if at.len>0 {
         def parts=at.split(",")
         if parts.len>=3 { state["player"]["x"]=to_str(parts[0]).atof() state["player"]["y"]=to_str(parts[1]).atof() state["player"]["z"]=to_str(parts[2]).atof() }
         if parts.len>=4 {
            def f64 yaw=to_str(parts[3]).atof()
            state["player"]["yaw"]=yaw state["player"]["feet"]=yaw
            state["spawn_yaw"]=[yaw,30]
            if parts.len>=5 { state["spawn_pitch"]=to_str(parts[4]).atof() }
         }
      }
      if state.get("return_player",{}).contains("x") {
         controller.rejoin(state["player"],state["return_player"],q,tree)
         state["return_player"]={}
      }
   }
   tour.step(state,sim)
   if state.contains("spawn_yaw") { _spawn_view(state,sim) }
   if state.get("action","")=="rise" {
      state["action"]=""
      def fall=state.get("fall",{})
      if fall.get("arena",0) { fall["rise_requested"]=true }
   }
   if state.get("action","")=="fall" && !state.get("driving",false) {
      state["action"]=""
      if state.get("fall",{}).get("arena",0) { if !vitals.of(state).get("out",false) { _stand(state,true) } }
      elif state.contains("drill") && !state.get("player",{}).get("recovery",0) { _collapse(state,scene["gltf_data"]) }
   }
   if _fallen(state,sim,dt) {
      if state.get("lab_scene",false) && !state.get("driving",false) {
         state["rally_action"]=0
         _=game.vehicle(state,state["player"],sim,q,tree,dt)
      }
      if scene.get("practice",false) && state.contains("drill") {
         game.platforms(state,{},scene["gltf_data"]["gltf"]["nodes"],q,dt)
         game.background(state["drill"],state["player"],low(0.1,high(dt,0.0)),true)
         state["trigger"]=false
         if _down(state,dt) { return }
      }
      def camera=state["fall_eye"]
      sim["cam_x"]=x+float(camera[0])*s
      sim["cam_y"]=y+float(camera[1])*s
      sim["cam_z"]=z+float(camera[2])*s
      return
   }
   def body=state["player"]
   def binding=state.get("binding",{})
   body["eye_height"]=float(binding.get("eye_height",1.42))
   body["hip_height"]=float(binding.get("hip_height",0.69))
   ;; Equipment is sampled before jump handling, including the first
   ;; frame after equipping wings at the waterline.
   if !state.contains("wings") { state["wings"]=cmn.env_int_clamped("NY_WINGS",0,0,1)==1 }
   body["wings"]=state.get("wings",false)
   def bool auto_glide=cmn.env_truthy("NY_START_GLIDE")
   if auto_glide && !body.get("glide_started",false) {
      body["glide_started"]=true body["wings"]=true
      glider.takeoff(body)
      body["vz"]= -28.0 body["vy"]= 2.0 body["fly_w"]=1.0 body["rocket"]=1.4
   }
   if state.contains("drill") && state["drill"].get("respawn",false) {
      ;; Back from going down: at the current checkpoint, or the first one.
      def d=state["drill"]
      d["respawn"]=false
      if int(d.get("checkpoint",-1))<0 { d["checkpoint"]=0 }
      _=game.recall(d,body,sim)
   }
   _wet_hands(state,body)
   if open_air {
      state["lab"]=true
      if state.contains("drill") && game.cross(state["drill"],body,sim,q,tree,dt) {
         state["binding"]["reset_contacts"]=true
      }
      game.platforms(state,body,scene["gltf_data"]["gltf"]["nodes"],q,dt)
      sim["water_level"]=game.water(float(body["x"]),float(body["y"]),float(body["z"]))
      sim["ropes"]=reach.get("ropes",[])
      sim["ladders"]=reach.get("ladders",[])
      sim["zips"]=reach.get("zips",[])
      sim["bars"]=reach.get("bars",[])
      sim["beams"]=reach.get("beams",[])
      sim["poles"]=reach.get("poles",[])
      ;; state["lab"] marks any play scene; this one only the debug lab.
      state["lab_scene"]=reach.get("lab",false)
      state["walk_geometry"]=0
      if state["lab_scene"] && game.vehicle(state,body,sim,q,tree,dt) {
         def camera=state["rally_eye"]
         driver.pose(state,scene["gltf_data"])
         sim["cam_x"]=x+float(camera[0])*s
         sim["cam_y"]=y+float(camera[1])*s
         sim["cam_z"]=z+float(camera[2])*s
         for field in ["vx","vy","vz","spdx","spdy","spdz"] { sim[field]=0.0 }
         game.platforms_after(state,body)
         return
      }
      sim["swim_speed"]=tuning.swim_speed
      sim["wall_limit"]=tuning.wall_time
      sim["hook_range"]=tuning.hook_range
   }
   ;; Borrow the extra course only during a player's collision queries.
   ;; Never leave a pointer in the scene when a new track replaces it.
   def ptr extra=open_air ? state.get("walk_geometry",0) : 0
   mut ptr tail=tree
   if extra {
      while course_bvh.attachment(tail) { tail=course_bvh.attachment(tail) }
      _=course_bvh.attach(tail,extra)
      state["walk_geometry"]=0
   }
   defer { if extra { _=course_bvh.attach(tail,0) } }
   ;; The feet planted during the rise belong to the crouch: once the body
   ;; stands, drop those contacts so the idle feet settle at standing height
   ;; (one sole stayed 6 cm under the floor otherwise).
   def bool rising=body.get("recovery",0) ? true : false
   if rising && rise.phase(body)>=1.0 {
      body["recovery"]=0 body["recovery_eye"]=[]
      if state.contains("binding") { state["binding"]["reset_contacts"]=true }
   }
   if state.get("was_rising",false) && !rising && state.contains("binding") { state["binding"]["reset_contacts"]=true }
   state["was_rising"]=rising
   ;; Do not translate the get-up target away from the simulated hips.
   ;; Rise through a crouch: gather the feet under the hips, then stand.
   if body.get("recovery",0) && rise.phase(body)<0.72 {
      controller.advance(body,q,tree,{"yaw":sim.get("yaw",body["yaw"]),"pitch":sim.get("pitch",0.0),"key_ctrl":true},dt)
   } else {
      ;; Sprinting spends stamina; winded, the run key does nothing.
      if state.contains("drill") && dt>0.0 && !body.get("gliding",false) {
         def f64 stick_x=float(sim.get("move_x",0.0)),stick_y=float(sim.get("move_y",0.0))
         def bool moving=sim.get("key_w",false) || sim.get("key_a",false) || sim.get("key_s",false) || sim.get("key_d",false) ||
         stick_x*stick_x+stick_y*stick_y>0.02
         _=vitals.run(state,sim.get("key_shift",false) && moving && body["ground"],dt)
         if moving && vitals.of(state).get("winded",false) { sim["key_shift"]=false }
         ;; The view breathes: 6 mm at rest, up to 15 mm out of stamina.
         body["puff"]=1.0-float(vitals.of(state).get("stamina",1.0))
         body["breath_amp"]=0.006
      }
      if auto_glide {
         def f64 gt=float(body.get("clock",0.0))
         def f64 bank=sin(gt*1.25)*0.65
         def bool do_roll=gt>=2.1 && gt<2.25
         if gt<3.5 { body["rocket"]=0.8 }
         controller.advance(body,q,tree,{"yaw":float(body["yaw"])+bank*24.0*dt,"pitch":float(body["pitch"])+(-4.0+5.0*sin(gt*0.9))*dt,"move_x":bank,"move_y":0.0,"key_shift":true,"key_space":gt<3.5,"key_z":do_roll},dt)
         body["held"]=false
      } elif rising {
         ;; Carry held walk input smoothly out of the squat. A held key
         ;; used to get up must not also jump, roll or launch a dash.
         def f64 ready=_glide((rise.phase(body)-0.72)/0.28)
         mut f64 side=float(sim.get("move_x",0.0)),forward=float(sim.get("move_y",0.0))
         if sim.get("key_d",false) { side+=1.0 }
         if sim.get("key_a",false) { side-=1.0 }
         if sim.get("key_w",false) { forward+=1.0 }
         if sim.get("key_s",false) { forward-=1.0 }
         controller.advance(body,q,tree,{"yaw":sim.get("yaw",body["yaw"]),"pitch":sim.get("pitch",0.0),"move_x":ready*side,"move_y":ready*forward},dt)
         body["held"]=sim.get("key_space",false)
      } else { tas.drive(state,scene.get("gltf_data",{}),sim,q,tree,dt) }
      ;; Safety net for the island: a body well below the heightfield (past
      ;; the collision grid, or squeezed through a seam while swimming) is
      ;; put back on top. The 0.6 m slack leaves normal contact to the mesh,
      ;; whose 2 m facets can sit a little off the smooth height.
      if open_air && !reach.get("lab",false) && game.outside(float(body["x"]),float(body["z"]))>1.0 {
         def f64 g=game.ground(float(body["x"]),float(body["z"]))
         if float(body["y"])<g-0.6 {
            body["y"]=g+0.18
            if float(body["vy"])<0.0 { body["vy"]=0.0 }
         }
      }
   }
   ;; In flight the glider owns the view: hand its nose back to the camera.
   if body.get("gliding",false) {
      sim["yaw"]=body["yaw"] sim["pitch"]=body["pitch"]
      sim["target_yaw"]=body["yaw"] sim["target_pitch"]=body["pitch"]
   }
   ;; Keep the last flight bank while the wings fold, then hand the view
   ;; back to the walking lean continuously with the same pose weight.
   def f64 flight_w=low(1.0,high(0.0,float(body.get("fly_w",0.0))))
   if body.get("gliding",false) {
      state["flight_roll"]=float(body.get("glide_roll",0.0))
      state["glide_roll"]=state["flight_roll"]
   } else {
      state["glide_roll"]=float(state.get("flight_roll",0.0))*flight_w+0.087*float(body.get("lean",0.0))*(1.0-flight_w)
      if flight_w<=0.0 { state["flight_roll"]=0.0 }
   }
   ;; On a wall run the view tilts away from the wall (about 7 degrees),
   ;; following the eased bank, so the run reads without looking down.
   if !body.get("gliding",false) { state["glide_roll"]=float(state["glide_roll"])+WALL_TILT*float(body.get("bank",0.0))*(1.0-flight_w) }
   ;; A nearby blast rocks the view, fading over half a second.
   def f64 quake=float(state.get("drill",{}).get("quake",0.0))
   if quake>0.0 {
      def f64 t=float(state["drill"].get("quake_time",0.0))
      state["glide_roll"]=float(state["glide_roll"])+quake*quake*0.06*(sin(t*47.0)+0.6*sin(t*83.0))
   }
   ;; The scope draws its own picture and must roll with the view.
   body["view_roll"]=state["glide_roll"]
   if open_air && dt>0.0 { game.platforms_after(state,body) }
   ;; Read the actual contact substep. A queued roll absorbs the landing.
   def f64 impact=float(body.get("impact_speed",0.0))
   def bool rolling=float(body["roll"])>0.0 || float(body.get("roll_queue",0.0))>0.0
   if impact>5.0 && !rolling { _=layers.hit(body,3,low(360.0,32.0*impact),0.0) }
   if open_air && dt>0.0 && state.contains("drill") {
      def bool under=eye_height(body)<game.water(float(body["x"]),float(body["y"]),float(body["z"]))-0.04
      def bool failed=impact>5.0 && vitals.land(state,impact,rolling),spent=vitals.update(state,under,dt)
      ;; Defer until the landing pose has been evaluated. The next
      ;; frame binds at ground height instead of the previous air pose.
      if (failed || spent) && !under && !body.get("recovery",0) { body["collapse_pending"]=true }
   }
   if state.get("hit_event",0) {
      def event=state["hit_event"]
      if event.len==3 { _=layers.hit(body,int(event[0]),float(event[1]),float(event[2])) }
      state["hit_event"]=0
   }
   ;; Optional scripted camera switch (centiseconds, e.g. NY_CAM_SWITCH_CS=110,270)
   ;; for deterministic 3rd-person <-> 1st-person captures.
   def str sw_spec=cmn.env_trim("NY_CAM_SWITCH_CS")
   if sw_spec.len>0 {
      def int now_cs=int(float(body.get("clock",0.0))*100.0)
      def int prev_cs=int(state.get("cam_sw_prev",-1))
      state["cam_sw_prev"]=now_cs
      if prev_cs>=0 {
         for tok in str.split(sw_spec,",") {
            def int mark=int(str.atof(str.strip(to_str(tok))))
            if mark>0 && prev_cs<mark && now_cs>=mark {
               state["shoulder"]=int(state.get("shoulder",0))==0 ? 1 : 0
            }
         }
      }
   }
   def int selected=int(state.get("shoulder",0))
   def int shoulder=selected==0 && scene.get("inspect_player",false) ? 1 : selected
   state["view_shoulder"]=shoulder
   if shoulder!=0 { state["cam_side"]=shoulder }
   def int active_side=int(state.get("cam_side",shoulder!=0 ? shoulder : 1))
   def f64 target_third=shoulder!=0 ? 1.0 : 0.0
   mut f64 cam_third=state.contains("cam_third") ? float(state["cam_third"]) : target_third
   if dt>0.0 {
      cam_third+= (target_third-cam_third)*(1.0-exp(-10.5*dt))
      if abs(cam_third-target_third)<0.002 { cam_third=target_third }
   } else { cam_third=target_third }
   state["cam_third"]=cam_third
   def f64 cam_w=cam_third*cam_third*(3.0-2.0*cam_third)
   mut list eye=cam_w<=0.001 ? controller.view(body,q,tree,0) : controller.view(body,q,tree,active_side)
   if cam_w>0.001 && cam_w<0.999 {
      def fp_eye=controller.head_eye(body)
      eye=vec.vadd(fp_eye,vec.vscale(vec.vsub(eye,fp_eye),cam_w))
   }
   if body.get("recovery",0) && body["recovery_eye"].len==3 {
      ;; Ease back along the unobstructed section of the camera boom.
      def t=rise.phase(body)
      def ray=vec.vsub(body["recovery_eye"],eye)
      mut f64 remain=1.0-t*t*(3.0-2.0*t)
      if cast.sphere(q,tree,eye[0],eye[1],eye[2],ray[0],ray[1],ray[2],0.085) {
         remain=low(remain,high(0.0,cast.fraction(q)-0.02))
      }
      eye=vec.vadd(eye,vec.vscale(ray,remain))
   }
   ;; A wall behind the player can push the boom into the helmet. Drop the
   ;; head for that moment or while gliding into first person.
   def bool inside=shoulder!=0 && abs(float(body.get("boom",1.0)))<(state.get("inside",false) ? 0.62 : 0.50)
   state["inside"]=inside
   def bool first=(cam_w<0.28 || inside) && scene.get("play_view",false) && state.get("binding",{}).contains("clips")
   body["first_person"]=first
   ;; One body pose for both cameras (NY_ONE_POSE): the shoulder view poses
   ;; the player exactly as first person does and only the camera moves, so
   ;; swapping views never changes the arms, the hold or the stance.
   if !_one_read { _one_read=true _one_pose=cmn.env_truthy("NY_ONE_POSE") }
   body["eye_pose"]=first || (_one_pose && scene.get("play_view",false) && state.get("binding",{}).contains("clips"))
   body["head_eye"]=controller.head_eye(body)
   body["one_pose"]=_one_pose
   if scene.get("practice",false) {
      state["defer_shot"]=true
      game.update(state,body,eye,q,tree,sim,dt)
      state["defer_shot"]=false
      if state.contains("drill") {
         def push=game.punch(state["drill"],dt)
         ;; The menu's camera shake scales the kick (0 holds the view still).
         sim["pitch"]=low(body.get("gliding",false) ? 270.0 : 88.0,float(sim.get("pitch",0.0))+float(push[0])*tuning.camera_shake)
         sim["yaw"]=float(sim.get("yaw",0.0))+float(push[1])*tuning.camera_shake
      }
   }
   ;; The lens opens with speed, and closes again when aiming.
   def f64 run=sqrt(float(body["vx"])*float(body["vx"])+float(body["vz"])*float(body["vz"]))
   def f64 wide=(high(0.0,low(1.0,(run-3.0)/4.4))*9.0+4.0*float(body.get("flow",0.0)))*(1.0-float(body["aim"]))*tuning.speed_fov
   body["lens"]=float(body.get("lens",0.0))+(wide-float(body.get("lens",0.0)))*low(1.0,dt*5.0)
   sim["fov_add"]=body["lens"]
   def int slot=int(body.get("slot",body.get("tool",-1)))
   def int optic_kind=state.contains("drill") ? game.optic(state["drill"],slot) : 0
   def f64 power=optic_kind==3 ? tuning.ridge_zoom : optic_kind==2 ? tuning.scope_zoom : 1.0
   def bool optic=first && power>1.0 && !body.get("recovery",0) &&
   float(state.get("drill",{}).get("draw",0.0))<0.05 &&
   float(body.get("service",0.0))<0.02 && float(body.get("lower",0.0))<0.05
   ;; An already-held aim key must not jump the lens to full power
   ;; when drawing a new rifle or finishing a reload.
   ;; Let the aperture settle onto the camera ray before magnifying it.
   ;; Release focus early if the stock folds or the barrel hits a jamb.
   def dict sight_state=state.get("drill",{})
   def f64 folded=float(sight_state.get("tuck",0.0))
   def f64 room=1.0-_glide((folded-0.015)/0.15)
   def bool aligned=optic && !body.get("wall_rotation",0) && !body.get("swimming",false) &&
   float(body.get("scramble",0.0))<0.04 && float(body.get("mantle",0.0))==0.0
   def f64 requested=aligned ? room*_glide((float(body["aim"])-0.60)/0.38) : 0.0
   def f64 previous=first && slot==int(body.get("optic_slot",-1)) ? float(body.get("optic",0.0)) : 0.0
   body["optic_slot"]=slot
   def f64 focus=requested+(previous-requested)*exp(-(requested<previous ? 34.0 : 20.0)*high(dt,0.0))
   body["optic"]=focus
   ;; With the real scope (rangeview draws the world again through the
   ;; ocular at the scope's power) the view itself keeps its field, as a
   ;; picture in picture; NY_SCOPE_LENS=0 zooms the whole view instead.
   def f64 view_power=tuning.lens_view() ? 1.0 : power
   body["zoom"]=1.0+(view_power-1.0)*focus
   ;; Aim sensitivity follows what the eye sees through the glass.
   body["aim_power"]=1.0+(power-1.0)*focus
   ;; Debug: NY_STUDY_ZOOM=N (percent) magnifies the view to inspect hands.
   def int study=cmn.env_int_clamped("NY_STUDY_ZOOM",100,100,800)
   if study>100 { body["zoom"]=float(body["zoom"])*float(study)/100.0 }
   for field in ["vx","vy","vz","spdx","spdy","spdz"] { sim[field]=0.0 }
   _present(state,scene,body,q,tree,shoulder,first,dt)
   if first && float(body.get("fly_w",0.0))>0.0 {
      eye=_flight_eye(binding,state.get("player_pose",{}),scene["gltf_data"]["gltf"]["nodes"],body,eye,q,tree)
      if state.contains("drill") { state["drill"]["eye"]=eye }
   }
   if shoulder==1 && body.contains("tas") { eye=tas.lens(body,q,tree,eye,dt) }
   eye=_dry_lens(body,eye)
   ;; The camera returns from the fall independently of the spine. Keep
   ;; the full helmet until the actual lens reaches the animated head.
   if first && body.get("recovery",0) && binding.contains("ids") {
      def pose=state["player_pose"],ids=binding["ids"]
      def chain=limbs.bone_chain(pose,state["player_nodes"],ids,binding["arm"],[1,2,3,12,13])
      def delta=vec.vsub(eye,chain[0][4])
      def f64 radius=state.get("lens_in_head",false) ? 0.32 : 0.245
      def bool close=vec.vdot(delta,delta)<radius*radius
      state["lens_in_head"]=close
      pose.get(ids[12])["S"]=close ? [0.001,0.001,0.001] : [1.0,1.0,1.0]
   } else { state["lens_in_head"]=false }
   sim["cam_x"]=x+float(eye[0])*s
   sim["cam_y"]=y+float(eye[1])*s
   sim["cam_z"]=z+float(eye[2])*s
   if cmn.env_truthy("NY_STAIR_TRACE") { print("[stair] x",body["x"],"z",body["z"],"y",body["y"],"stair",body.get("stair",0.0),"cam",sim["cam_y"],"ground",body["ground"]) }
   if scene.get("practice",false) { game.resolve_shot(state,body,q,tree) }
}

fn edit(dict scene,int idx,str action,dict settings) str {
   "Commit a rigid node edit atomically. Keep the prior world if classification fails."
   if scene.get("physics",{}).get("edit_world",0) { return "Stop playback before editing rigid bodies" }
   def nodes=scene.get("gltf_data",{}).get("gltf",{}).get("nodes",[])
   def old=scene.get("physics_edits",{})
   def copies=scene.get("copies",[])
   if idx<0 || idx>=nodes.len+copies.len { return "Choose a mesh node" }
   def source=idx<nodes.len ? idx : int(copies.get(idx-nodes.len).get("source"))
   def node=nodes.get(source,{})
   if !node.contains("mesh") || node.contains("skin") { return "Choose a rigid mesh node" }
   def edits=dict_clone(old)
   def config=dict_clone(settings)
   mut id=idx
   if action=="spawn" {
      id=nodes.len+copies.len
      def updated=clone(copies)
      scene["copies"]=updated.append({"source":source,"id":id})
      config["mode"]=1 config["hidden"]=false
      config["y"]=float(config.get("y",0.0))+1.0
      config["z"]=float(config.get("z",0.0))+1.2
   } elif action=="hide" { config["hidden"]=true }
   elif action=="show" { config["hidden"]=false }
   edits[id]=config
   scene["physics_edits"]=edits
   def result=command(scene,"rebuild",1)
   if !str.startswith(result,"Frame") {
      scene["copies"]=copies scene["physics_edits"]=old
   } else { scene["last_edit"]=id }
   result
}
