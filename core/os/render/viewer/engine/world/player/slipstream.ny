;; What flight leaves in the air: soft vapour off the hands and boots, a jet
;; under each boot and a puff where the wings open. The trails follow the
;; drawn pose, so they sit on the limbs in every view and every manoeuvre.
module core.os.render.viewer.engine.world.player.slipstream(draw,reset)
use core
use core.math (sqrt)
use core.math.physics.bvh (low,high,read_f,write_f)
use core.os.render as gfx
use core.os.render.viewer.engine.world.parts.effects as effects
use core.os.render.viewer.graphics.geometry.quaternion (qrotate)
use core.os.render.viewer.play.player.locomotion as limbs

def int LIMBS=4
def int KEPT=40 ; points per trail
def int POINT=5 ; x, y, z, age, strength
def f64 LIFE=0.85 ; seconds a trail hangs in the air
def f64 BEAT=0.024 ; seconds between two points

;; Joints from the hips out to a hand or a sole.
def list HAND_L=[1,2,3,4,5,6,7]
def list HAND_R=[1,2,3,8,9,10,11]
def list FOOT_L=[1,14,15,16]
def list FOOT_R=[1,18,19,20]
mut ptr _trail=0
mut int _count=0
mut f64 _wait=0.0
mut f64 _glow=0.0
mut bool _was=false

fn reset() { _count=0 _wait=0.0 _glow=0.0 _was=false }

fn _at(int limb,int k) int { (limb*KEPT+k)*POINT }

fn _shift() {
   ;; Newest first. The arrays are short enough to move.
   def int n=_count<KEPT ? _count : KEPT-1
   for limb in range(LIMBS) {
      mut int k=n
      while k>0 {
         for c in range(POINT) { write_f(_trail,_at(limb,k)+c,read_f(_trail,_at(limb,k-1)+c)) }
         k-=1
      }
   }
   _count=n+1
}

fn _put(int limb,list p,f64 strength) {
   def int o=_at(limb,0)
   for c in range(3) { write_f(_trail,o+c,float(p[c])) }
   write_f(_trail,o+3,0.0)
   write_f(_trail,o+4,strength)
}

fn _age(f64 dt) {
   for limb in range(LIMBS) { for k in range(_count) { write_f(_trail,_at(limb,k)+3,read_f(_trail,_at(limb,k)+3)+dt) } }
   while _count>0 && read_f(_trail,_at(0,_count-1)+3)>LIFE { _count-=1 }
}

fn draw(dict state,list eye) {
   "Record the limbs and queue their trails. Call once a frame, before the effects are drawn."
   def b=state.get("player",{})
   def bool flying=b.get("gliding",false) && !state.get("fall",{}).get("arena",0)
   if !flying && _count==0 { _was=false return }
   if !_trail { _trail=malloc(LIMBS*KEPT*POINT*8) }
   def f64 dt=low(0.05,high(0.0,gfx.get_frame_time()))
   _age(dt)
   def pose=state.get("player_pose",{}),bind=state.get("binding",{})
   if flying && pose.len>0 && bind.contains("arm") && state.contains("player_nodes") {
      def list nodes=state["player_nodes"]
      def f64 vx=float(b.get("vx",0.0)),vy=float(b.get("vy",0.0)),vz=float(b.get("vz",0.0)),speed=sqrt(vx*vx+vy*vy+vz*vz)
      ;; Thin air has no water in it to turn to mist.
      def f64 thin=low(1.0,high(0.0,(float(b.get("y",0.0))-1200.0)/2300.0))
      def f64 push=low(1.0,float(b.get("rocket",0.0))*1.6)
      def f64 mist=low(1.0,high(0.0,(speed-9.0)/24.0))*(1.0-thin)
      def f64 want=low(1.0,0.35+0.35*mist+0.6*push)
      _glow+=(want-_glow)*low(1.0,dt*(want>_glow ? 12.0 : 3.5))
      def hl=limbs.bone_chain(pose,nodes,bind["ids"],bind["arm"],HAND_L),hr=limbs.bone_chain(pose,nodes,bind["ids"],bind["arm"],HAND_R)
      def fl=limbs.bone_chain(pose,nodes,bind["ids"],bind["arm"],FOOT_L),fr=limbs.bone_chain(pose,nodes,bind["ids"],bind["arm"],FOOT_R)
      def tips=[hl[0][6],hr[0][6],fl[0][3],fr[0][3]]
      if !_was {
         _count=0 _wait=0.0
         def list hips=fl[0][0]
         _=effects.burst("dust",[float(hips[0]),float(hips[1])-0.75,float(hips[2])],[0.0,-1.0,0.0],16,[0.88,0.93,0.98,0.20],4.2,0.7,0.16,3.2,3.4)
      }
      ;; The first point rides on the limb; a new one drops off every beat.
      _wait-=dt
      if _wait<=0.0 || _count==0 { _shift() _wait=BEAT }
      for i in range(LIMBS) { _put(i,tips[i],i<2 ? 0.75*mist : high(0.35+0.45*mist,push)) }
      if !b.get("first_person",false) || push>0.0 {
         for foot in [fl,fr] {
            ;; Out of the sole: down the shin, not down the world.
            def list ankle=foot[0][3],down=qrotate(foot[1][2],[0.0,-1.0,0.0])
            effects.jet(eye,[float(ankle[0])+0.10*float(down[0]),float(ankle[1])+0.10*float(down[1]),float(ankle[2])+0.10*float(down[2])],down,_glow)
         }
      }
   }
   _was=flying
   if _count<3 { return }
   for i in range(LIMBS) { effects.ribbon(eye,_trail,_at(i,0),_count,LIFE,i<2 ? 0.010 : 0.018,i<2 ? 0.05 : 0.10,float(i)*3.7,i<2 ? 0.0 : 0.45+0.55*_glow) }
}
