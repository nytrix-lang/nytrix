;; Hand continuity. When a movement, a weapon or a strike replaces the source
;; of an arm's pose, the difference to the last pose is kept as an offset
;; and let go on a critically damped curve. Nothing trails between changes.
module core.os.render.viewer.play.player.rig.carry(rotvec,turned,ease,arms,reach,hold,sling,hand_turn,SEATED)
use core
use core.math (sin,cos,sqrt,atan2,exp)
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qnorm,qinverse,qrotate,qaxes,qslerp)

;; Each hand's palm (wrist to middle pad) and pinky-to-index directions in
;; its own joint: left, then right (gait `_grip_arm`).
def list HAND_LOCAL=[[[0.082,-0.081,0.067],[-0.038,-0.008,0.052]],[[-0.082,-0.081,0.067],[0.038,-0.008,0.052]]]

fn rotvec(list q) list {
   "A unit quaternion as axis times angle (radians), the short way round."
   def f64 s=float(q[3])<0.0 ? -1.0 : 1.0
   def f64 x=s*float(q[0]),y=s*float(q[1]),z=s*float(q[2])
   def f64 n=sqrt(x*x+y*y+z*z)
   def f64 k=n<0.0000001 ? 2.0 : 2.0*atan2(n,s*float(q[3]))/n
   [x*k,y*k,z*k]
}

fn _smooth(f64 x) f64 {
   def f64 t=x<0.0 ? 0.0 : (x>1.0 ? 1.0 : x)
   t*t*(3.0-2.0*t)
}

fn turned(list r) list {
   "The quaternion of an axis-times-angle vector."
   def f64 a=sqrt(vec.vdot(r,r))
   def f64 k=a<0.0000001 ? 0.5 : sin(0.5*a)/a
   [float(r[0])*k,float(r[1])*k,float(r[2])*k,cos(0.5*a)]
}

fn _basis(list palm,list width) list {
   def x=vec.vunit(palm),y=vec.vunit(vec.vcross(palm,width))
   qaxes(x,y,vec.vcross(x,y))
}

;; A hand's rotation from where its palm and width directions point.
fn hand_turn(list palm,list width,int side) list {
   qmul(_basis(palm,width),qinverse(_basis(HAND_LOCAL[side][0],HAND_LOCAL[side][1])))
}

fn _world(list axes,list v) list { vec.vadd(vec.vscale(axes[1],float(v[0])),vec.vmad(vec.vscale(axes[2],float(v[1])),axes[3],float(v[2]))) }

fn _part(list axes,list v) list { [vec.vdot(v,axes[1]),vec.vdot(v,axes[2]),vec.vdot(v,axes[3])] }

fn _view_turn(list view) list { qaxes(view[1],view[2],vec.vscale(view[3],-1.0)) }

fn ease(list x,list v,f64 rate,f64 dt) list {
   "One exact step of a critically damped return to zero: [x, v]."
   def f64 e=exp(-rate*dt)
   def push=vec.vmad(v,x,rate)
   [vec.vscale(vec.vmad(x,push,dt),e),vec.vscale(vec.vmad(v,push,-rate*dt),e)]
}

;; Bare arms settle into a new movement in about a quarter of a second, and
;; fall from a weapon that was put away in a third.
def f64 ARM_RATE=17.0
def f64 DROP_RATE=12.0

;; Letting go of a slung weapon to climb, and taking it back, turns an arm by
;; up to half a circle. An offset that large swings wide, so the arm closes on
;; the moving goal over a fixed time instead.
def f64 REACH_TIME=0.27

fn reach(dict binding,dict pose,list ids,str key,f64 dt) bool {
   "Bring both arms from their last pose to the new source after a change of `key`. True until they are there."
   def past=binding.get("arm_past",[])
   if past.len!=2 || dt<=0.0001 || dt>=0.1 { binding["reach_t"]=1.0 binding["reach_key"]=key return false }
   mut f64 t=float(binding.get("reach_t",1.0))
   if key!=binding.get("reach_key",key) { t=0.0 }
   binding["reach_key"]=key
   if t>=1.0 { return false }
   def f64 on=t+dt/REACH_TIME
   def f64 k=on>=1.0 ? 1.0 : 1.0-(1.0-_smooth(on))/(1.0-_smooth(t))
   binding["reach_t"]=on>=1.0 ? 1.0 : on
   for i in range(8) {
      def rec=pose.get(ids[i+4])
      if !rec.contains("base_rotation") { rec["base_rotation"]=rec["R"] }
      rec["R"]=qnorm(qslerp(past[1][i],rec["R"],k))
   }
   on<1.0
}

fn arms(dict binding,dict pose,list ids,str key,bool free,f64 dt) {
   "Carry both arms across a change of `key`. `free` is false while a weapon places the hands; the pose is only remembered then."
   def past=binding.get("arm_past",[])
   def bool usable=past.len==2 && dt>0.0001 && dt<0.1
   mut list now=[]
   for j in range(4,12) { now=now.append(pose.get(ids[j])["R"]) }
   mut list shift=binding.get("arm_shift",[])
   if !usable || !free { shift=[] }
   elif key!=binding.get("arm_key","") {
      ;; Continue the old motion for this frame; the next one shows how fast
      ;; the new motion moves, and the offset takes the difference in speed.
      shift=[]
      binding["arm_rate"]=binding.get("arm_free",true) ? ARM_RATE : DROP_RATE
      for i in range(8) {
         def speed=rotvec(qmul(past[1][i],qinverse(past[0][i])))
         def onward=qmul(turned(speed),past[1][i])
         shift=shift.append([rotvec(qmul(onward,qinverse(now[i]))),vec.vscale(speed,1.0/dt),now[i]])
      }
   } elif shift.len==8 {
      mut f64 most=0.0
      for i in range(8) {
         def s=shift[i]
         mut list v=s[1]
         if s.len==3 { v=vec.vsub(v,vec.vscale(rotvec(qmul(now[i],qinverse(s[2]))),1.0/dt)) }
         def next=ease(s[0],v,float(binding.get("arm_rate",ARM_RATE)),dt)
         shift[i]=next
         def f64 left=vec.vdot(next[0],next[0])+0.0025*vec.vdot(next[1],next[1])
         if left>most { most=left }
      }
      if most<0.0000005 { shift=[] }
   }
   if shift.len==8 {
      for i in range(8) {
         def rec=pose.get(ids[i+4])
         if !rec.contains("base_rotation") { rec["base_rotation"]=rec["R"] }
         now[i]=qnorm(qmul(turned(shift[i][0]),now[i]))
         rec["R"]=now[i]
      }
   }
   binding["arm_shift"]=shift
   binding["arm_key"]=key
   binding["arm_free"]=free
   binding["arm_past"]=[past.len==2 ? past[1] : now,now]
}

;; How fast a fresh weapon leaves the hand's old place, and the support hand
;; closes on it.
def f64 CARRY_RATE=17.0
def f64 SUPPORT_RATE=15.0

fn _begin(dict b) list {
   def g=b["grip"],c=b["contacts"],view=b["hold_view"],at=b.get("hand_at",[]),from=b.get("hold_was",[])
   if at.len!=5 || from.len!=4 || float(b["clock"])-float(at[0])>0.1 { return [] }
   ;; Turn and move the old hands with the view since they were posed.
   def vq=_view_turn(view)
   def back=qinverse(vq),onto=qmul(vq,qinverse(_view_turn(from)))
   def rp=vec.vadd(view[0],qrotate(onto,vec.vsub(at[3],from[0]))),lp=vec.vadd(view[0],qrotate(onto,vec.vsub(at[1],from[0])))
   def rq=qmul(onto,at[4]),lq=qmul(onto,at[2])
   def grip=vec.vadd(g[0],_world(g,[c[6],c[7],c[8]]))
   def turn=qmul(rq,qinverse(hand_turn(_world(g,[c[9],c[10],c[11]]),_world(g,[c[15],c[16],c[17]]),1)))
   ;; The weapon as it now sits in that hand, to read the other one in.
   def held=[vec.vadd(rp,qrotate(turn,vec.vsub(g[0],grip))),qrotate(turn,g[1]),qrotate(turn,g[2]),qrotate(turn,g[3])]
   mut list off=[qrotate(back,vec.vsub(rp,grip)),rotvec(qmul(back,qmul(turn,vq))),vec.vsub(_part(held,vec.vsub(lp,held[0])),[c[0],c[1],c[2]]),
      vec.vsub(_part(held,qrotate(lq,HAND_LOCAL[0][0])),[c[3],c[4],c[5]]),vec.vsub(_part(held,qrotate(lq,HAND_LOCAL[0][1])),[c[12],c[13],c[14]])]
   mut list out=[]
   for v in off { out=out.append([v,[0.0,0.0,0.0]]) }
   out
}

def f64 SEATED=0.80

fn sling(dict b,list hips,list chest) list {
   "Carry the held weapon toward its place on the body by `sling` (0 to 1): a pistol to the right hip, anything longer across the back. Returns how much the left and right hands still hold it."
   def f64 s=float(b.get("sling",0.0))
   if s<=0.0 || b.get("grip",[]).len!=4 { return [1.0,1.0] }
   def g=b["grip"]
   def bool pistol=int(b.get("slot",0))==0
   ;; Rig +X is the left side, +Z ahead.
   def frame=pistol ? hips : chest
   ;; Let the strap take up changes in velocity. Sample once per body
   ;; clock tick so shadow and colour poses cannot integrate it twice.
   def f64 now=float(b.get("clock",0.0))
   def velocity=[float(b.get("vx",0.0)),float(b.get("vy",0.0)),float(b.get("vz",0.0))]
   def spring=b.get("strap",[])
   def f64 dt=spring.len==4 ? now-float(spring[0]) : 1.0
   if dt<0.0 || dt>0.1 { b["strap"]=[now,velocity,[0.0,0.0,0.0],[0.0,0.0,0.0]] }
   elif dt>0.0 {
      def impulse=vec.vmad(spring[3],vec.vsub(spring[1],velocity),pistol ? 0.06 : 0.12)
      def next=ease(spring[2],impulse,pistol ? 22.0 : 15.0,dt)
      b["strap"]=[now,velocity,next[0],next[1]]
   }
   def drift=b["strap"][2]
   def f64 scale=1.0/sqrt(1.0+vec.vdot(drift,drift)*1600.0)
   def mount=vec.vadd(frame[0],qrotate(frame[1],pistol ? [-0.200,-0.045,0.015] : [-0.075,0.075,-0.175]))
   def at=vec.vmad(mount,drift,scale)
   def f=vec.vunit(qrotate(frame[1],pistol ? [0.0,-0.99,0.14] : [0.46,-0.89,-0.04]))
   def lean=qrotate(frame[1],pistol ? [0.0,0.14,0.99] : [0.89,0.46,0.0])
   def u=vec.vunit(vec.vsub(lean,vec.vscale(f,vec.vdot(lean,f))))
   ;; One reversible path. First fold the muzzle down across the body,
   ;; then roll the receiver past the right shoulder and seat it. The
   ;; pistol takes a tighter path down the hip. The last part of the
   ;; phase is reserved for taking the firing hand off the seated grip.
   def f64 w=_smooth(s/SEATED)
   if w>=1.0 {
      b["grip"]=[at,vec.vcross(f,u),u,f]
   } else {
      def f64 arc=4.0*w*(1.0-w)
      def offset=qrotate(chest[1],pistol ? [-0.075,0.015,0.055] : [-0.295,0.112,0.042])
      def p=vec.vmad(vec.vmad(g[0],vec.vsub(at,g[0]),w),offset,arc)
      def start=qaxes(g[1],g[2],vec.vscale(g[3],-1.0))
      def goal=qaxes(vec.vcross(f,u),u,vec.vscale(f,-1.0))
      ;; Use the intermediate orientation for both directions. A single
      ;; shortest arc can reverse at 180 degrees as the view turns.
      def down=qrotate(chest[1],pistol ? [0.0,-0.8,0.6] : [-0.60,-0.64,0.48])
      def up=qrotate(chest[1],[0.0,0.6,0.8])
      def fold=qaxes(vec.vcross(down,up),up,vec.vscale(down,-1.0))
      def turn=qslerp(qslerp(start,fold,w),qslerp(fold,goal,w),w)
      b["grip"]=[p,qrotate(turn,[1.0,0.0,0.0]),qrotate(turn,[0.0,1.0,0.0]),qrotate(turn,[0.0,0.0,-1.0])]
   }
   ;; The left hand leads onto the wall and returns last. Phase-only
   ;; weights keep a cancelled climb continuous, even on a paused pose.
   def hands=[1.0-_smooth(s/0.21),1.0-_smooth((s-(pistol ? 0.53 : 0.28))/(pistol ? 0.25 : 0.26))]
   if b.get("fingers",[]).len==4 { b["fingers"]=[b["fingers"][0],b["fingers"][1],float(b["fingers"][2])*hands[0],float(b["fingers"][3])*hands[1]] }
   hands
}

fn hold(dict b,f64 dt) {
   "A fresh weapon appears in the firing hand where that hand is, and both ease to the hold together; the support hand reaches over to it."
   def bool fresh=b.get("hand_swap",false)
   b["hand_swap"]=false
   def g=b["grip"],c=b.get("contacts",[])
   if c.len<18 || !b.contains("hold_view") { b["hand_off"]=[] return }
   if fresh { b["hand_off"]=_begin(b) }
   def off=b.get("hand_off",[])
   if off.len!=5 { return }
   def vq=_view_turn(b["hold_view"])
   def grip=vec.vadd(g[0],_world(g,[c[6],c[7],c[8]]))
   def turn=qmul(vq,qmul(turned(off[1][0]),qinverse(vq)))
   def at=vec.vadd(grip,qrotate(vq,off[0][0]))
   b["grip"]=[vec.vadd(at,qrotate(turn,vec.vsub(g[0],grip))),qrotate(turn,g[1]),qrotate(turn,g[2]),qrotate(turn,g[3])]
   mut list hands=c.clone()
   for k in range(3) {
      hands[k]=float(c[k])+float(off[2][0][k])
      hands[3+k]=float(c[3+k])+float(off[3][0][k])
      hands[12+k]=float(c[12+k])+float(off[4][0][k])
   }
   b["contacts"]=hands
   ;; Until it arrives the support hand has open fingers.
   def f64 far=sqrt(vec.vdot(off[2][0],off[2][0]))
   def f64 near=far<0.16 ? 1.0-far/0.16 : 0.0
   if b.get("fingers",[]).len==4 { b["fingers"]=[b["fingers"][0],b["fingers"][1],float(b["fingers"][2])*near,b["fingers"][3]] }
   mut list next=[]
   for i in range(5) { next=next.append(ease(off[i][0],off[i][1],i<2 ? CARRY_RATE : SUPPORT_RATE,dt)) }
   b["hand_off"]=far<0.0006 && vec.vdot(next[0][0],next[0][0])<0.0000004 && vec.vdot(next[1][0],next[1][0])<0.00001 ? [] : next
}
