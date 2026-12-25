;; Simulation gallery: five stations in the museum's south room, each
;; built on the engine's own physics, procedural animation or fields with
;; no external assets, drawn in immediate mode like the sentries. Four
;; stand in a row along the partition (z 26.9), the fifth in the centre of
;; the wings' first row.
;;
;;   Procedural martial arts (x -17.9): two fighters with no clips. Strikes,
;;     blocks, slips and recoveries are IK targets driven by timing and by
;;     what the other fighter is doing; the trunks ride springs.
;;   Active ragdoll (x -5.65): a figure of point masses on rods, stood up by
;;     PD muscles and a balance controller. A push takes a recovery step,
;;     a harder one (a shot, a punch, the katana) staggers it past its feet
;;     and it falls limp, then rises under its own muscles.
;;   Physics melee (x 5.65): a kinematic hand swings a blade made of bodies
;;     on rods, held by a wrist of limited strength, into a hanging bag. The
;;     blade's mass and momentum, not an animation, decide where it goes and
;;     how hard the bag swings; a heavy blade lags the hand and follows
;;     through.
;;   Particles (x 17.9): a stand that cycles the stylized effects (sparks,
;;     splinters, dust, a blast, a stun burst, flames).
;;   SDF morph (0, 32.8): metaballs in a smooth union around a core that
;;     morphs sphere, rounded box, torus, with the paint blended like the
;;     distance; polygonized from the field a slice a frame (blobs.ny).
;;
;; The stations have their own small physics world (ground slab, figure,
;; blade, bag), stepped at 60 Hz while the player is near.
;; NY_GALLERY_TRACE=1 logs update, draw and SDF build times once a second.
module core.os.render.viewer.engine.world.gallery(update,parts,draw,ray,hit,block,hint,stations)
use core
use core.math (sin,cos,sqrt,abs,atan2)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.storage as st
use core.math.physics.solver as solver
use core.math.physics.joints as joints
use core.math.physics.muscles as muscles
use core.os.render.viewer.engine.world.island as island
use core.os.render.viewer.engine.world.solid as solid
use core.os.render.viewer.engine.world.effects as effects
use core.os.render.viewer.geometry.vector as vec
use core.common as cmn
use core.os (ticks)
use core.os.render.viewer.engine.world.blobs as blobs
use core.os.render.viewer.engine.world.dummy as dummy

;; Laid out on the room's own grid: the front row stands against the
;; partition between the doorways (walls centred at x -17.35, -5.65, 5.65,
;; 17.35; the outer two line up with the wings at x -17.9 and 17.9), and
;; the SDF morph fills the empty centre slot of the wings' first row.
def f64 Z=26.9
def f64 MARTIAL_X= -17.9
def f64 RAG_X= -5.65
def f64 MELEE_X=5.65
def f64 FX_X=17.9
def f64 SDF_X=0.0
def f64 SDF_Z=32.8
def f64 STEP=0.016666666666666666

fn _floor() f64 { 0.1+island.DEPTH }

fn stations() list {
   "[name, x, z] of each station, for labels and tests."
   [["Procedural martial arts",MARTIAL_X,Z],["Active ragdoll",RAG_X,Z],["Physics melee",MELEE_X,Z],["Particles",FX_X,Z],["SDF morph",SDF_X,SDF_Z]]
}

;; ---------------------------------------------------------------- world

;; Figure points, facing -z (toward the doorways): name, x, y, z, radius,
;; mass. Rods: parent, child.
fn _points() list {
   ;; A relaxed stance: soft knees, the chest and head carried a little
   ;; forward, elbows bent and back, hands forward of the thighs.
   [["pelvis",0.0,0.94,0.01,0.12,12.0],["chest",0.0,1.29,-0.015,0.13,14.0],["head",0.0,1.61,-0.03,0.11,4.5],
    ["knee.L",-0.10,0.51,-0.045,0.06,4.0],["foot.L",-0.12,0.065,0.0,0.065,2.0],
    ["knee.R",0.10,0.51,-0.045,0.06,4.0],["foot.R",0.12,0.065,0.0,0.065,2.0],
    ["elbow.L",-0.24,1.06,0.04,0.05,1.8],["hand.L",-0.23,0.83,-0.06,0.05,1.0],
    ["elbow.R",0.24,1.06,0.04,0.05,1.8],["hand.R",0.23,0.83,-0.06,0.05,1.0]]
}

fn _rods() list {
   [[0,1],[1,2],[0,3],[3,4],[0,5],[5,6],[1,7],[7,8],[1,9],[9,10]]
}

def int GROUND=1
def int FIGURE=2
def int BLADE=4
def int BAG=8

fn _group(ptr w,int h,int group,int mask) {
   def int a=st.resolve(w,h)
   write_f(w,a+34,float(group)) write_f(w,a+35,float(mask))
}

fn _build() dict {
   def ptr w=st.create(48,0,4,55.0,1.0)
   def f64 fy=_floor()
   ;; One ground slab under the four stations.
   def int ground=st.add_body(w,st.STATIC,st.BOX,0.0,fy-0.1,Z,22.0,0.1,3.0,1.0,0.9,0.0)
   _group(w,ground,GROUND,65535)
   mut list figure=[]
   for p in _points() {
      def int h=st.add_body(w,st.DYNAMIC,st.SPHERE,RAG_X+float(p[1]),fy+float(p[2]),Z+float(p[3]),float(p[4]),float(p[4]),float(p[4]),float(p[5]),0.9,0.0)
      _group(w,h,FIGURE,GROUND|BLADE|BAG)
      figure=figure.append(h)
   }
   mut list rods=[]
   mut list bind=[]
   for r in _rods() {
      def int a=figure[int(r[0])],b=figure[int(r[1])]
      rods=rods.append(joints.attach(w,a,b,joints.BALL))
      def pa=_points()[int(r[0])],pb=_points()[int(r[1])]
      bind=bind.append([float(pb[1])-float(pa[1]),float(pb[2])-float(pa[2]),float(pb[3])-float(pa[3])])
   }
   ;; The melee rig: a kinematic hand, a blade of two bodies on rods (its
   ;; middle and its tip), and a bag hanging on a rod from a fixed hook.
   def list shoulder=_shoulder()
   def list start=_hand_at(0.0)
   def int hand=st.add_body(w,st.KINEMATIC,st.SPHERE,float(start[0]),float(start[1]),float(start[2]),0.04,0.04,0.04,1.0,0.5,0.0)
   _group(w,hand,0,0)
   def list out=vec.vunit(vec.vsub(start,shoulder))
   def list mid0=vec.vmad(start,out,0.42),tip0=vec.vmad(start,out,0.86)
   def int mid=st.add_body(w,st.DYNAMIC,st.SPHERE,float(mid0[0]),float(mid0[1]),float(mid0[2]),0.045,0.045,0.045,1.0,0.3,0.1)
   def int tip=st.add_body(w,st.DYNAMIC,st.SPHERE,float(tip0[0]),float(tip0[1]),float(tip0[2]),0.04,0.04,0.04,0.5,0.3,0.1)
   _group(w,mid,BLADE,GROUND|BAG|FIGURE) _group(w,tip,BLADE,GROUND|BAG|FIGURE)
   def int wrist=joints.attach(w,hand,mid,joints.BALL)
   def int blade=joints.attach(w,mid,tip,joints.BALL)
   def int hook=st.add_body(w,st.STATIC,st.SPHERE,MELEE_X+0.62,fy+2.55,Z,0.03,0.03,0.03,1.0,0.5,0.0)
   _group(w,hook,0,0)
   def int bag=st.add_body(w,st.DYNAMIC,st.SPHERE,MELEE_X+0.62,fy+1.30,Z,0.2,0.2,0.2,7.0,0.8,0.05)
   _group(w,bag,BAG,GROUND|BLADE|FIGURE)
   def int rope=joints.attach(w,hook,bag,joints.BALL)
   {"w":w,"figure":figure,"rods":rods,"bind":bind,"mode":0,"t":0.0,"strength":1.0,"home":[RAG_X,Z],
    "step":-1,"step_t":0.0,"step_to":[0.0,0.0],"hand":hand,"mid":mid,"tip":tip,"wrist":wrist,"blade":blade,
    "bag":bag,"hook":hook,"rope":rope,"swing":0.0,"bag_v":0.0,"hits":0,"falls":0,"clock":0.0,"fx_t":0.0,"fx_k":0,
    "fight":0.0}
}

fn _g(dict d) dict {
   if !d.contains("gallery") { d["gallery"]=_build() }
   d["gallery"]
}

fn _pos(ptr w,int h) list {
   def int a=st.resolve(w,h)
   [read_f(w,a),read_f(w,a+1),read_f(w,a+2)]
}

fn _vel(ptr w,int h) list {
   def int a=st.resolve(w,h)
   [read_f(w,a+3),read_f(w,a+4),read_f(w,a+5)]
}

fn _nudge(ptr w,int h,f64 x,f64 y,f64 z) {
   def int a=st.resolve(w,h)
   if read_f(w,a+14)>0.0 { st.wake(w,a) }
   write_f(w,a+3,read_f(w,a+3)+x) write_f(w,a+4,read_f(w,a+4)+y) write_f(w,a+5,read_f(w,a+5)+z)
}

fn _mass(ptr w,int h) f64 {
   def f64 im=read_f(w,st.resolve(w,h)+6)
   im>0.0 ? 1.0/im : 0.0
}

;; ------------------------------------------------------- active ragdoll

fn _com(dict g) list {
   def ptr w=g["w"]
   mut f64 x=0.0,y=0.0,z=0.0,m=0.0
   for h in g["figure"] {
      def p=_pos(w,int(h))
      def f64 k=_mass(w,int(h))
      x+=float(p[0])*k y+=float(p[1])*k z+=float(p[2])*k m+=k
   }
   [x/m,y/m,z/m]
}

;; Stand the figure back up at `home`: positions from the bind, at rest.
fn _place_figure(dict g) {
   def ptr w=g["w"]
   def f64 fy=_floor()
   def home=g["home"]
   def pts=_points()
   for i in range(pts.len) {
      def int a=st.resolve(w,int(g["figure"][i]))
      write_f(w,a,float(home[0])+float(pts[i][1])) write_f(w,a+1,fy+float(pts[i][2])) write_f(w,a+2,float(home[1])+float(pts[i][3]))
      for k in range(3) { write_f(w,a+17+k,read_f(w,a+k)) write_f(w,a+3+k,0.0) write_f(w,a+20+k,0.0) }
      st.wake(w,a)
   }
}

fn _ragdoll(dict g,f64 h) {
   def ptr w=g["w"]
   def fig=g["figure"]
   def f64 fy=_floor()
   def int mode=int(g["mode"])
   g["t"]=float(g["t"])+h
   def f64 t=float(g["t"])
   ;; Muscles: every rod pulls toward its standing direction, as strong as
   ;; the state allows. Limp on the floor, ramping back while rising.
   mut f64 strength=1.0
   ;; A hard blow knocks the tone out of the muscles for a moment.
   def f64 stun=high(0.0,float(g.get("stun",0.0))-h)
   g["stun"]=stun
   if mode==0 && stun>0.0 { strength=0.06 }
   if mode==1 { strength=0.05 }
   elif mode==2 { strength=0.25+0.75*low(1.0,t/1.6) }
   g["strength"]=strength
   def rods=g["rods"],bind=g["bind"]
   for i in range(rods.len) {
      def b=bind[i]
      def f64 limb=i>=2 ? 420.0 : 1500.0
      _=muscles.drive(w,int(rods[i]),float(b[0]),float(b[1]),float(b[2]),h,i>=6 ? 3.0 : 5.0,1.0,limb*strength)
   }
   def com=_com(g)
   def fl=_pos(w,int(fig[4])),fr=_pos(w,int(fig[6]))
   def f64 sx=(float(fl[0])+float(fr[0]))*0.5,sz=(float(fl[2])+float(fr[2]))*0.5
   def pelvis=_pos(w,int(fig[0])),chest=_pos(w,int(fig[1]))
   if mode==0 && stun<=0.0 {
      ;; Balance: legs hold the hips up, the trunk leans the centre of mass
      ;; back over the feet (an ankle and hip strategy with limited force).
      def f64 ox=float(com[0])-sx,oz=float(com[2])-sz
      for k in [0,1] {
         def int hb=int(fig[k])
         def v=_vel(w,hb)
         def p=_pos(w,hb)
         def f64 want=fy+(k==0 ? 0.95 : 1.30)
         def f64 lift=low(0.35,high(-0.35,((want-float(p[1]))*55.0-float(v[1])*9.0)*h))
         def f64 ax=low(0.05,high(-0.05,(-ox*24.0-float(v[0])*4.0)*h))
         def f64 az=low(0.05,high(-0.05,(-oz*24.0-float(v[2])*4.0)*h))
         _nudge(w,hb,ax,lift,az)
      }
      ;; Feet stay planted unless stepping: kill their sliding.
      def int stepping=int(g["step"])
      for k in [4,6] {
         if k==stepping { continue }
         def v=_vel(w,int(fig[k]))
         _nudge(w,int(fig[k]),-float(v[0])*0.6,0.0,-float(v[2])*0.6)
      }
      ;; A recovery step when the centre of mass leaves the feet.
      def f64 off=sqrt(ox*ox+oz*oz)
      if stepping<0 && off>0.13 {
         ;; The foot that is behind the fall direction swings through.
         def f64 ux=ox/off,uz=oz/off
         def f64 dl=(float(fl[0])-sx)*ux+(float(fl[2])-sz)*uz
         def int foot=dl<0.0 ? 4 : 6
         def f64 reach=low(0.55,off*2.4)
         def f64 side=foot==4 ? -0.11 : 0.11
         g["step"]=foot g["step_t"]=0.0
         g["step_to"]=[float(com[0])+ux*reach*0.5+side*abs(uz),float(com[2])+uz*reach*0.5+side*abs(ux)]
      }
      if int(g["step"])>=0 {
         def int foot=int(g["step"])
         g["step_t"]=float(g["step_t"])+h
         def f64 s=float(g["step_t"])/0.26
         def p=_pos(w,int(fig[foot]))
         def to=g["step_to"]
         def f64 left=high(0.03,0.26-float(g["step_t"]))
         def v=_vel(w,int(fig[foot]))
         def f64 vx=(float(to[0])-float(p[0]))/left,vz=(float(to[1])-float(p[2]))/left
         def f64 vy=s<0.5 ? 1.4 : -1.6
         _nudge(w,int(fig[foot]),vx-float(v[0]),vy-float(v[1]),vz-float(v[2]))
         if s>=1.0 { g["step"]= -1 }
      }
   }
   if mode==0 {
      ;; Down: the trunk tipped past 55 degrees or the hips under knee height.
      def tr=vec.vsub(chest,pelvis)
      def f64 n=sqrt(high(1e-9,vec.vdot(tr,tr)))
      if float(tr[1])/n<0.57 || float(pelvis[1])<fy+0.5 {
         g["mode"]=1 g["t"]=0.0 g["step"]= -1 g["falls"]=int(g["falls"])+1
      }
   } elif mode==1 {
      ;; Lie limp until the body has come to rest, at least 1.8 s.
      def v=_vel(w,int(fig[0]))
      if t>1.8 && vec.vdot(v,v)<0.05 {
         g["mode"]=2 g["t"]=0.0
         ;; Rise where it lies, drawn back onto the stand if it fell off.
         def f64 hx=float(pelvis[0])+(RAG_X-float(pelvis[0]))*0.6,hz=float(pelvis[2])+(Z-float(pelvis[2]))*0.6
         g["home"]=[hx,hz]
      }
   } else {
      ;; Rising: the muscles come back and the body is guided, through
      ;; its own velocities, toward the standing pose over `home`.
      def home=g["home"]
      def pts=_points()
      def f64 pull=low(1.0,h*7.0*low(1.0,t/0.5))
      for i in range(pts.len) {
         def int hb=int(fig[i])
         def p=_pos(w,hb),v=_vel(w,hb)
         def f64 tx=float(home[0])+float(pts[i][1]),ty=fy+float(pts[i][2]),tz=float(home[1])+float(pts[i][3])
         def f64 gx=(tx-float(p[0]))*3.2,gy=(ty-float(p[1]))*3.2,gz=(tz-float(p[2]))*3.2
         _nudge(w,hb,(gx-float(v[0]))*pull,(gy-float(v[1]))*pull,(gz-float(v[2]))*pull)
      }
      if t>1.6 {
         def tr=vec.vsub(chest,pelvis)
         def f64 n=sqrt(high(1e-9,vec.vdot(tr,tr)))
         if float(tr[1])/n>0.9 && float(pelvis[1])>fy+0.85 { g["mode"]=0 g["t"]=0.0 }
         elif t>3.5 { _place_figure(g) g["mode"]=0 g["t"]=0.0 }
      }
   }
   ;; Knocked well away (or through the floor): back on its stand.
   if abs(float(pelvis[0])-RAG_X)>3.5 || abs(float(pelvis[2])-Z)>3.0 || float(pelvis[1])<fy-1.0 {
      g["home"]=[RAG_X,Z] _place_figure(g) g["mode"]=0 g["t"]=0.0
   }
}

;; ---------------------------------------------------------- physics melee

fn _shoulder() list { [MELEE_X-0.30,_floor()+1.45,Z] }

;; The hand's path through one 2.8 s swing, as a function of time: it
;; winds up high behind the right shoulder (toward -x), cuts down and
;; across through the bag's side (+x) and recovers slowly.
fn _hand_at(f64 t) list {
   def f64 c=t-2.8*float(int(t/2.8))
   mut f64 a=0.0
   if c<1.1 { a= -1.9*_ease(c/1.1) }
   elif c<1.38 { a= -1.9+3.1*_ease((c-1.1)/0.28) }
   else { a=1.2-1.2*_ease((c-1.38)/1.42) }
   ;; Angle 0 points the arm forward-down at the bag; the swing plane is
   ;; tilted so the cut comes down from high.
   def s=_shoulder()
   def f64 r=0.52
   [float(s[0])+r*cos(a*0.9)*0.9,float(s[1])+0.26*sin(-a)+0.08,float(s[2])-r*sin(a*0.9)]
}

fn _ease(f64 t) f64 {
   def f64 x=low(1.0,high(0.0,t))
   x*x*(3.0-2.0*x)
}

fn _melee(dict g,f64 h) {
   def ptr w=g["w"]
   g["swing"]=float(g["swing"])+h
   def f64 t=float(g["swing"])
   def int hand=int(g["hand"])
   def ha=st.resolve(w,hand)
   def now=_hand_at(t)
   ;; Kinematic: set the velocity that carries it onto its path this step.
   for k in range(3) { write_f(w,ha+3+k,(float(now[k])-read_f(w,ha+k))/h) }
   ;; The wrist points the blade out along the arm with limited strength;
   ;; the blade itself is stiff. Heavy blades lag, overshoot and follow
   ;; through instead of tracking the hand.
   def s=_shoulder()
   def out=vec.vunit(vec.vsub(now,s))
   def f64 m=_mass(w,int(g["mid"]))+_mass(w,int(g["tip"]))
   _=muscles.drive(w,int(g["wrist"]),float(out[0]),float(out[1]),float(out[2]),h,6.0,0.8,180.0)
   def mid=_pos(w,int(g["mid"]))
   def along=vec.vunit(vec.vsub(mid,_pos(w,hand)))
   _=muscles.drive(w,int(g["blade"]),float(along[0]),float(along[1]),float(along[2]),h,14.0,1.0,900.0*m)
   ;; A hit: the bag's speed jumps.
   def v=_vel(w,int(g["bag"]))
   def f64 sp=sqrt(vec.vdot(v,v))
   if sp-float(g["bag_v"])>0.6 {
      g["hits"]=int(g["hits"])+1
      def p=_pos(w,int(g["bag"]))
      effects.impact(vec.vadd(p,[-0.2,0.0,0.0]),[-1.0,0.0,0.0],vec.vunit(v),false,1.0,"wood")
   }
   g["bag_v"]=sp
   ;; The bag settles slowly so the next cut meets it near rest.
   def bag=int(g["bag"])
   _nudge(w,bag,-float(v[0])*0.004,-float(v[1])*0.004,-float(v[2])*0.004)
}

;; ------------------------------------------------- procedural martial arts

;; Two-bone IK: the middle joint for a root and a target at lengths a, b,
;; bending toward `pole`.
fn _knee(list root,list target,f64 a,f64 b,list pole) list {
   def d=vec.vsub(target,root)
   def f64 len=sqrt(high(1e-9,vec.vdot(d,d)))
   def f64 l=low(len,a+b-0.001)
   def dir=vec.vscale(d,1.0/len)
   def f64 x=(a*a-b*b+l*l)/(2.0*l)
   def f64 y=sqrt(high(0.0,a*a-x*x))
   def side=vec.vsub(pole,vec.vscale(dir,vec.vdot(pole,dir)))
   def f64 sl=sqrt(vec.vdot(side,side))
   def bend=sl>1e-6 ? vec.vscale(side,1.0/sl) : [0.0,1.0,0.0]
   vec.vadd(vec.vadd(root,vec.vscale(dir,x)),vec.vscale(bend,y))
}

;; One fighter's joints for this instant. `me` and `them` are their hip
;; points on the floor plane; `act` is [kind, phase] of the move being
;; made: 0 guard, 1 jab, 2 cross, 3 kick, 4 block, 5 slip, 6 recoil.
fn _fighter(list me,list them,int kind,f64 ph,f64 sway,f64 clock) dict {
   def f64 fy=_floor()
   def f64 dx=float(them[0])-float(me[0]),dz=float(them[1])-float(me[1])
   def f64 dl=sqrt(high(1e-9,dx*dx+dz*dz))
   def f=[dx/dl,0.0,dz/dl]
   def r=[-float(f[2]),0.0,float(f[0])]
   def up=[0.0,1.0,0.0]
   ;; Strike curve: out fast, back slower.
   def f64 hit=ph<0.35 ? _ease(ph/0.35) : 1.0-_ease((ph-0.35)/0.65)
   ;; Trunk: a bob with the stance, a lean into strikes, back on a slip
   ;; or a recoil; `sway` is the spring the hits load.
   mut f64 lean=0.05*sin(clock*3.1)+float(sway)
   if kind==1 || kind==2 { lean+=0.16*hit }
   if kind==5 { lean-=0.20*hit }
   if kind==6 { lean-=0.30*hit }
   def f64 twist=kind==2 ? 0.35*hit : (kind==1 ? -0.12*hit : 0.0)
   def f64 bob=0.03*sin(clock*6.2)
   def base=[float(me[0]),fy,float(me[1])]
   def pelvis=vec.vadd(base,[0.0,0.92+bob-(kind==3 ? 0.04*hit : 0.0),0.0])
   def tf=vec.vunit(vec.vadd(vec.vscale(f,lean),up))
   def chest=vec.vmad(pelvis,tf,0.36)
   def head=vec.vmad(chest,tf,0.30)
   ;; Shoulders turn with the cross.
   def sr=vec.vunit(vec.vadd(vec.vscale(r,cos(twist)),vec.vscale(f,-sin(twist))))
   ;; Shoulders 0.12 m above the chest point, at a person's height.
   def shc=vec.vmad(chest,tf,0.12)
   def shl=vec.vmad(shc,sr,-0.19),shr=vec.vmad(shc,sr,0.19)
   ;; Guard: fists at the chin, elbows in.
   def gl=vec.vadd(vec.vmad(head,f,0.24),vec.vadd(vec.vscale(sr,-0.10),[0.0,-0.10,0.0]))
   def gr=vec.vadd(vec.vmad(head,f,0.20),vec.vadd(vec.vscale(sr,0.11),[0.0,-0.12,0.0]))
   mut list hl=gl
   mut list hr=gr
   def their_head=[float(them[0]),fy+1.58,float(them[1])]
   if kind==1 { hl=vec.vadd(gl,vec.vscale(vec.vsub(vec.vmad(their_head,f,-0.12),gl),hit*0.92)) }
   if kind==2 { hr=vec.vadd(gr,vec.vscale(vec.vsub(vec.vmad(their_head,f,-0.12),gr),hit*0.95)) }
   if kind==4 {
      ;; Block: the forearms rise across the face, toward the incoming fist.
      def f64 k=_ease(low(1.0,ph/0.2))*(ph>0.8 ? 1.0-_ease((ph-0.8)/0.2) : 1.0)
      hl=vec.vadd(gl,vec.vscale([0.0,0.10,0.0],k))
      hr=vec.vadd(gr,vec.vscale(vec.vadd([0.0,0.12,0.0],vec.vscale(sr,-0.08)),k))
   }
   def el=_knee(shl,hl,0.29,0.27,vec.vadd(vec.vscale(sr,-1.0),[0.0,-1.0,0.0]))
   def er=_knee(shr,hr,0.29,0.27,vec.vadd(sr,[0.0,-1.0,0.0]))
   ;; Legs: front foot ahead, back foot behind and out. The kick swings the
   ;; rear leg up to the ribs.
   def hipl=vec.vmad(pelvis,r,-0.10),hipr=vec.vmad(pelvis,r,0.10)
   def fl=vec.vadd(vec.vmad(base,f,0.24),vec.vscale(r,-0.14))
   mut list fr=vec.vadd(vec.vmad(base,f,-0.22),vec.vscale(r,0.18))
   if kind==3 {
      def kick=vec.vadd([float(them[0]),fy+1.05,float(them[1])],vec.vscale(f,-0.25))
      fr=vec.vadd(fr,vec.vscale(vec.vsub(kick,fr),hit))
   }
   def kl=_knee(hipl,fl,0.44,0.44,f)
   def kr=_knee(hipr,fr,0.44,0.44,kind==3 ? vec.vadd(f,[0.0,0.6,0.0]) : f)
   {"pelvis":pelvis,"chest":chest,"head":head,"shl":shl,"shr":shr,"el":el,"er":er,"hl":hl,"hr":hr,
    "hipl":hipl,"hipr":hipr,"kl":kl,"kr":kr,"fl":fl,"fr":fr}
}

;; The bout: one attacks a combo, the other reads each strike from its
;; wind-up and blocks or slips; one strike in three gets through and the
;; defender recoils and steps back. Roles swap every combo.
fn _bout(dict g) list {
   def f64 t=float(g["fight"])
   def f64 cycle=t-6.0*float(int(t/6.0))
   def int round=int(t/6.0)
   def bool a_attacks=round%2==0
   ;; Combo: jab, cross, kick, each 0.8 s, then 3.6 s of guard and footwork.
   mut int move=0
   mut f64 ph=0.0
   if cycle<2.4 {
      def int i=int(cycle/0.8)
      ph=(cycle-0.8*float(i))/0.8
      move=i==0 ? 1 : (i==1 ? 2 : 3)
   }
   ;; Which strike lands this round.
   def int lands=1+(round*7)%3
   def bool landed=move>0 && move==lands && ph>0.3
   mut int defend=0
   if move>0 { defend=landed ? 6 : (move==3 ? 5 : 4) }
   def f64 dph=landed ? (ph-0.3)/0.7 : ph
   ;; Footwork: they circle a little and the defender gives ground on a hit.
   def f64 ang=0.25*sin(t*0.4)
   def f64 gap=1.25+(landed ? 0.15*_ease(dph) : 0.0)
   def c=[MARTIAL_X,Z]
   def pa=[float(c[0])-cos(ang)*gap*0.5,float(c[1])-sin(ang)*gap*0.5]
   def pb=[float(c[0])+cos(ang)*gap*0.5,float(c[1])+sin(ang)*gap*0.5]
   def f64 sway=landed ? -0.25*sin(3.14159*low(1.0,dph))*(1.0-low(1.0,dph)) : 0.0
   def fa=_fighter(pa,pb,a_attacks ? move : defend,a_attacks ? ph : dph,a_attacks ? 0.0 : sway,t)
   def fb=_fighter(pb,pa,a_attacks ? defend : move,a_attacks ? dph : ph,a_attacks ? sway : 0.0,t+1.3)
   [fa,fb]
}

;; ---------------------------------------------------------------- particles

fn _particles(dict g,f64 dt) {
   ;; Six shows of 2.4 s, each effect repeated every 0.4 s through its slot
   ;; so the stand is never empty: steel sparks, splinters, stone dust, a
   ;; blast, a stun burst, flames.
   g["fx_t"]=float(g["fx_t"])+dt
   def f64 fy=_floor()
   def top=[FX_X,fy+1.12,Z]
   def f64 t=float(g["fx_t"])
   def int k=int(t/2.4)%6
   if k==5 { effects.burn(top,dt) }
   def int beat=int(t/0.4)
   if beat==int(g["fx_k"]) { return }
   g["fx_k"]=beat
   def f64 sx=0.12*sin(t*3.7),sz=0.12*cos(t*2.9)
   def at=vec.vadd(top,[sx,0.2,sz])
   if k==0 { effects.impact(at,[0.0,1.0,0.0],[0.4*sin(t),-1.0,0.3],true) }
   elif k==1 { effects.impact(at,[0.0,1.0,0.0],[0.0,-1.0,0.0],false,1.0,"wood") }
   elif k==2 { effects.impact(at,[0.0,1.0,0.0],[0.0,-1.0,0.0],false,1.0,"stone") }
   elif k==3 && beat%3==0 { effects.blast(vec.vadd(top,[0.0,0.3,0.0])) }
   elif k==4 && beat%2==0 { effects.stun(vec.vadd(top,[0.0,0.3,0.0])) }
}

;; ---------------------------------------------------------------- frame

fn update(dict state,dict d,dict b,list eye,list forward,f64 dt) {
   "Step the stations while the player is in or near the south room."
   def f64 px=float(b["x"]),pz=float(b["z"])
   if pz<12.0 || pz>46.0 || abs(px)>32.0 || float(b["y"])>island.DEPTH+6.0 { return }
   def g=_g(d)
   def ptr w=g["w"]
   def int t0=ticks()
   g["fight"]=float(g["fight"])+dt
   mut f64 clock=float(g["clock"])+low(0.1,high(0.0,dt))
   while clock>=STEP {
      _ragdoll(g,STEP)
      _melee(g,STEP)
      _=solver.step(w,STEP)
      clock-=STEP
   }
   g["clock"]=clock
   _particles(g,dt)
   d["gallery_hint"]=hint(d,eye,forward)
   g["update_ms"]=float(ticks()-t0)/1e6
   if cmn.env_truthy("NY_GALLERY_TRACE") {
      g["frames"]=int(g.get("frames",0))+1
      if int(g["frames"])%60==0 { print("[gallery] update_ms",g["update_ms"],"draw_ms",g.get("draw_ms",0.0),"blob_ms",g.get("blob_ms",0.0)) }
   }
}

fn ray(dict d,list start,list dir,f64 limit) list {
   "The nearest figure point, blade or bag along a ray: [handle, distance], or [0, limit]."
   if !d.contains("gallery") { return [0,limit] }
   def g=d["gallery"]
   def ptr w=g["w"]
   mut int best=0
   mut f64 at=limit
   mut list hs=[]
   for h in g["figure"] { hs=hs.append(int(h)) }
   hs=hs.append(int(g["bag"])).append(int(g["mid"])).append(int(g["tip"]))
   for h in hs {
      def int a=st.resolve(w,h)
      def f64 r=read_f(w,a+7)+0.05
      def f64 ox=float(start[0])-read_f(w,a),oy=float(start[1])-read_f(w,a+1),oz=float(start[2])-read_f(w,a+2)
      def f64 bb=ox*float(dir[0])+oy*float(dir[1])+oz*float(dir[2])
      def f64 disc=bb*bb-(ox*ox+oy*oy+oz*oz-r*r)
      if disc>=0.0 {
         def f64 t= -bb-sqrt(disc)
         if t>0.0 && t<at { at=t best=h }
      }
   }
   [best,at]
}

fn hit(dict d,int body,list dir,f64 power) {
   "A shot or a blow on a station body: an impulse along `dir` (N s)."
   if body==0 || !d.contains("gallery") { return }
   def g=d["gallery"]
   def ptr w=g["w"]
   _=solver.impulse(w,body,float(dir[0])*power,float(dir[1])*power*0.4,float(dir[2])*power)
   ;; The trunk takes some of a blow to a limb, so a hit reads as a shove.
   if g["figure"].contains(body) {
      ;; Past 30 N s the blow stuns: up to 0.7 s of slack muscles, so a
      ;; heavy hit topples it and a light one only staggers it.
      g["stun"]=high(float(g.get("stun",0.0)),low(0.7,(power-30.0)/60.0))
      for k in [0,1] { _=solver.impulse(w,int(g["figure"][k]),float(dir[0])*power*0.35,0.0,float(dir[2])*power*0.35) }
      g["hits"]=int(g["hits"])+1
   }
}

fn hint(dict d,list eye,list forward) str {
   "What the station under the view is, within 5 m."
   def f64 ex=float(eye[0]),ez=float(eye[2])
   for s in stations() {
      def f64 dx=float(s[1])-ex,dz=float(s[2])-ez
      def f64 dist=sqrt(dx*dx+dz*dz)
      if dist>5.0 || dist<0.3 { continue }
      if (dx*float(forward[0])+dz*float(forward[2]))/dist<0.93 { continue }
      def str n=to_str(s[0])
      if n=="Active ragdoll" {
         def g=d.get("gallery",{})
         def int m=int(g.get("mode",0))
         return "Active ragdoll  "+(m==0 ? "balancing: push, punch or shoot it" : (m==1 ? "down" : "getting up"))
      }
      if n=="Physics melee" { return "Physics melee  the blade follows the hand through its mass" }
      if n=="Procedural martial arts" { return "Procedural martial arts  no clips: strikes, blocks and recoveries from IK" }
      if n=="SDF morph" { return "SDF morph  metaballs in a smooth union, a core morphing sphere, box, torus" }
      return "Particles  stylized effects"
   }
   ""
}

fn block(dict d,dict b) {
   "The stands are solid to the walker; the ragdoll is pushed by the walker."
   def f64 foot=float(b["y"])-0.18
   if foot>_floor()+1.0 || foot+1.6<_floor() { return }
   for s in stations() {
      def f64 reach=to_str(s[0])=="Active ragdoll" ? 0.0 : 0.31+0.55
      if reach<=0.0 { continue }
      def f64 dx=float(b["x"])-float(s[1]),dz=float(b["z"])-float(s[2])
      def f64 d2=dx*dx+dz*dz
      if d2>=reach*reach { continue }
      def f64 dist=sqrt(high(d2,1e-8))
      def f64 nx=d2>1e-8 ? dx/dist : 1.0,nz=d2>1e-8 ? dz/dist : 0.0
      b["x"]=float(s[1])+nx*reach b["z"]=float(s[2])+nz*reach
      def f64 into=float(b["vx"])*nx+float(b["vz"])*nz
      if into<0.0 { b["vx"]=float(b["vx"])-into*nx b["vz"]=float(b["vz"])-into*nz }
   }
   ;; Walking into the figure shoves it, and the walker stops at its body.
   if !d.contains("gallery") { return }
   def g=d["gallery"]
   def ptr w=g["w"]
   for k in [0,1] {
      def p=_pos(w,int(g["figure"][k]))
      def f64 dx=float(b["x"])-float(p[0]),dz=float(b["z"])-float(p[2])
      def f64 d2=dx*dx+dz*dz
      def f64 reach=0.31+0.14
      if d2>=reach*reach { continue }
      def f64 dist=sqrt(high(d2,1e-8))
      def f64 nx=d2>1e-8 ? dx/dist : 1.0,nz=d2>1e-8 ? dz/dist : 0.0
      def f64 into=float(b["vx"])*nx+float(b["vz"])*nz
      if into<0.0 {
         _=solver.impulse(w,int(g["figure"][k]),into*nx*6.0,0.0,into*nz*6.0)
         b["vx"]=float(b["vx"])-into*nx b["vz"]=float(b["vz"])-into*nz
      }
      b["x"]=float(p[0])+nx*reach b["z"]=float(p[2])+nz*reach
   }
}

;; ---------------------------------------------------------------- drawing

fn _limb(list a,list c,f64 thick,list tint) {
   def u=vec.vsub(c,a)
   def f64 len=sqrt(vec.vdot(u,u))
   if len<1e-5 { return }
   def up=vec.vscale(u,1.0/len)
   def seed=abs(float(up[1]))<0.9 ? [0.0,1.0,0.0] : [1.0,0.0,0.0]
   def right=vec.vunit(vec.vcross(seed,up))
   def ahead=vec.vcross(right,up)
   solid.box(vec.vmad(a,u,0.5),right,up,ahead,thick,len,thick,tint)
}

fn _ball(list p,f64 r,list tint) { solid.box(p,[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],r*1.7,r*2.0,r*1.7,tint) }

;; The euphoria-style test dummy: smooth lit tapered capsules (dummy.ny)
;; in one matte plastic, built over euphoria's 21-part layout (pelvis,
;; spine, neck, head; per side clavicle, upper arm, forearm, hand, thigh,
;; calf, foot) with human proportions: a pelvis block, a waist narrower
;; than the ribcage, the ribcage widest under the shoulders, rounded
;; deltoids, limbs thick at the root and slim at the wrist and ankle, an
;; egg head with a narrower jaw. Pelvis, waist and ribcage differ a shade
;; so the parts read; small dark balls mark elbows and knees; `accent`
;; washes the ribcage so two figures stay apart.
fn _dummy(list pelvis,list chest,list head,list shl,list shr,list el,list er,list hl,list hr,
   list hipl,list hipr,list kl,list kr,list fl,list fr,list accent) {
   def list body=[0.82,0.81,0.78,1.0]
   def list shade=[0.71,0.70,0.68,1.0]
   def list joint=[0.30,0.31,0.33,1.0]
   def rib=[float(body[0])*0.72+float(accent[0])*0.28,float(body[1])*0.72+float(accent[1])*0.28,
      float(body[2])*0.72+float(accent[2])*0.28,1.0]
   def axis=vec.vunit(vec.vsub(chest,pelvis))
   def hips=vec.vunit(vec.vsub(hipr,hipl))
   def shoulders=vec.vunit(vec.vsub(shr,shl))
   def fwd=vec.vunit(vec.vcross(axis,hips))
   ;; Pelvis: a broad rounded block across the hip joints.
   dummy.taper(vec.vmad(hipl,axis,0.045),vec.vmad(hipr,axis,0.045),0.094,0.094,shade)
   ;; Waist: from the pelvis up, narrowing.
   def waist=vec.vmad(pelvis,axis,0.17)
   dummy.taper(vec.vmad(pelvis,axis,0.07),waist,0.098,0.092,body)
   ;; Ribcage: widening up to under the shoulders, and broad across them.
   def upper=vec.vmad(chest,axis,-0.04)
   dummy.taper(waist,upper,0.096,0.122,rib)
   def back=vec.vmad(upper,fwd,-0.025)
   dummy.taper(vec.vmad(back,shoulders,-0.08),vec.vmad(back,shoulders,0.08),0.10,0.10,rib)
   ;; Clavicles from the sternum, deltoids round each shoulder.
   def sternum=vec.vmad(chest,axis,0.02)
   dummy.taper(sternum,shl,0.05,0.045,shade)
   dummy.taper(sternum,shr,0.05,0.045,shade)
   dummy.sphere(shl,0.06,body)
   dummy.sphere(shr,0.06,body)
   ;; Neck up into the head; the head an egg with a narrower jaw. The head
   ;; sits a fixed, human neck length above the shoulders, leaning the way
   ;; the head point does, so a stretched rig never draws a giraffe.
   def shmid=vec.vscale(vec.vadd(shl,shr),0.5)
   def nk=vec.vunit(vec.vsub(head,shmid))
   def hc=vec.vmad(shmid,nk,0.21)
   dummy.taper(vec.vmad(shmid,nk,-0.02),vec.vmad(hc,nk,-0.06),0.058,0.05,shade)
   dummy.taper(vec.vadd(vec.vmad(hc,nk,-0.045),vec.vscale(fwd,0.012)),vec.vmad(hc,nk,0.035),0.08,0.104,body)
   ;; Arms: upper arm, forearm, hand.
   for side in [[shl,el,hl],[shr,er,hr]] {
      dummy.taper(side[0],side[1],0.056,0.044,body)
      dummy.sphere(side[1],0.043,joint)
      dummy.taper(side[1],side[2],0.046,0.034,body)
      def along=vec.vunit(vec.vsub(side[2],side[1]))
      dummy.taper(vec.vmad(side[2],along,0.02),vec.vmad(side[2],along,0.13),0.037,0.03,shade)
   }
   ;; Legs: thigh, calf, a foot from heel to toe.
   for side in [[hipl,kl,fl],[hipr,kr,fr]] {
      def ankle=vec.vmad(side[2],[0.0,1.0,0.0],0.08)
      dummy.taper(side[0],side[1],0.085,0.058,body)
      dummy.sphere(side[1],0.056,joint)
      dummy.taper(side[1],ankle,0.058,0.038,body)
      def heel=vec.vadd(vec.vmad(side[2],fwd,-0.045),[0.0,0.045,0.0])
      def toe=vec.vadd(vec.vmad(side[2],fwd,0.16),[0.0,0.03,0.0])
      dummy.taper(heel,toe,0.045,0.033,shade)
   }
}

fn _figure_draw(dict j,list skin,list cloth) {
   _dummy(j["pelvis"],j["chest"],j["head"],j["shl"],j["shr"],j["el"],j["er"],j["hl"],j["hr"],
      j["hipl"],j["hipr"],j["kl"],j["kr"],j["fl"],j["fr"],cloth)
}

fn _side(list from,list toward,list lat,f64 d) list {
   "From `from`, `d` along `lat` on the side `toward` lies."
   vec.vmad(from,lat,vec.vdot(vec.vsub(toward,from),lat)<0.0 ? -d : d)
}

fn _stand(list out,f64 x,f64 z,f64 w,f64 h,f64 dpt,list tint) list {
   out.append([[x,_floor()+h*0.5,z],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],w,h,dpt,tint])
}

fn parts(dict d) list {
   "Boxes to draw for the stands; the moving bodies draw straight into the batch."
   mut list out=[]
   def plinth=[0.30,0.31,0.33,1.0]
   def rim=[1.0,0.66,0.22,1.0]
   for s in stations() {
      ;; The SDF morph stands alone, so its slab is sized to its column.
      def f64 size=str(s[0])=="SDF morph" ? 1.8 : 2.5
      out=_stand(out,float(s[1]),float(s[2]),size,0.06,size,plinth)
      ;; An amber edge on the visitors' side.
      out=out.append([[float(s[1]),_floor()+0.065,float(s[2])-size*0.5],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],size,0.012,0.04,rim])
   }
   ;; The SDF morph's column, with a dark collar under the shapes.
   out=_stand(out,SDF_X,SDF_Z,0.5,1.0,0.5,[0.20,0.21,0.23,1.0])
   out=out.append([[SDF_X,_floor()+1.02,SDF_Z],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],0.8,0.05,0.8,[0.12,0.12,0.13,1.0]])
   ;; Particles stand and the melee post and gallows.
   out=_stand(out,FX_X,Z,0.5,1.1,0.5,[0.20,0.21,0.23,1.0])
   def f64 fy=_floor()
   out=out.append([[MELEE_X-0.30,fy+0.72,Z],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],0.14,1.44,0.14,[0.20,0.21,0.23,1.0]])
   out=out.append([[MELEE_X+0.62,fy+2.62,Z],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],0.9,0.08,0.08,[0.20,0.21,0.23,1.0]])
   out=out.append([[MELEE_X+1.02,fy+1.31,Z],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],0.08,2.62,0.08,[0.20,0.21,0.23,1.0]])
   out
}

fn draw(dict d) {
   "The figures, the blade and the bag, live."
   if !d.contains("gallery") { return }
   def g=d["gallery"]
   def int t0=ticks()
   def ptr w=g["w"]
   def fig=g["figure"]
   mut list p=[]
   for h in fig { p=p.append(_pos(w,int(h))) }
   def int mode=int(g["mode"])
   def cloth=mode==1 ? [0.55,0.30,0.25,1.0] : [0.32,0.42,0.55,1.0]
   def skin=[0.86,0.80,0.72,1.0]
   ;; The ragdoll's rods all meet at the pelvis and the chest; the dummy's
   ;; shoulders and hips sit out to the sides along the body's own lateral
   ;; axis (knee to knee, kept square to the spine).
   def spine=vec.vunit(vec.vsub(p[1],p[0]))
   mut lat=vec.vsub(p[5],p[3])
   lat=vec.vunit(vec.vsub(lat,vec.vscale(spine,vec.vdot(lat,spine))))
   ;; Shoulders 0.11 m above the chest point (its rods meet mid-chest).
   def top=vec.vmad(p[1],spine,0.11)
   def sh7=_side(top,p[7],lat,0.18),sh9=_side(top,p[9],lat,0.18)
   def hp3=_side(p[0],p[3],lat,0.10),hp5=_side(p[0],p[5],lat,0.10)
   _dummy(p[0],p[1],p[2],sh7,sh9,p[7],p[9],p[8],p[10],hp3,hp5,p[3],p[5],
      vec.vmad(p[4],[0.0,1.0,0.0],-0.065),vec.vmad(p[6],[0.0,1.0,0.0],-0.065),cloth)
   ;; Melee: arm from the post's shoulder to the hand, the blade, the bag.
   def hand=_pos(w,int(g["hand"])),mid=_pos(w,int(g["mid"])),tip=_pos(w,int(g["tip"]))
   dummy.capsule(_shoulder(),hand,0.045,[0.80,0.79,0.76,1.0])
   dummy.sphere(_shoulder(),0.06,[0.34,0.35,0.37,1.0])
   _limb(hand,vec.vmad(hand,vec.vunit(vec.vsub(mid,hand)),0.12),0.035,[0.35,0.22,0.12,1.0])
   _limb(vec.vmad(hand,vec.vunit(vec.vsub(mid,hand)),0.12),tip,0.03,[0.82,0.84,0.88,1.0])
   def bag=_pos(w,int(g["bag"])),hook=_pos(w,int(g["hook"]))
   solid.line(hook,bag,[0.12,0.12,0.12,1.0],0.012)
   dummy.capsule(vec.vadd(bag,[0.0,-0.18,0.0]),vec.vadd(bag,[0.0,0.18,0.0]),0.19,[0.55,0.40,0.24,1.0])
   ;; SDF morph: the mesh is rebuilt a few rows a frame (blobs.advance)
   ;; and each finished one replays from the solid cache; only within 16 m.
   def eye=d.get("eye",0)
   if is_list(eye) && eye.len==3 {
      def f64 ex=float(eye[0])-SDF_X,ez=float(eye[2])-SDF_Z
      if ex*ex+ez*ez<256.0 {
         def int tb=ticks()
         _=blobs.advance(float(g["fight"]))
         def key=[blobs.version()]
         if !solid.begin_cache(2,key) {
            blobs.submit(SDF_X,_floor()+1.6,SDF_Z,1.5)
            solid.end_cache(2,key)
         }
         g["blob_ms"]=float(ticks()-tb)/1e6
      }
   }
   ;; Martial arts.
   def two=_bout(g)
   _figure_draw(two[0],skin,[0.75,0.24,0.20,1.0])
   _figure_draw(two[1],skin,[0.22,0.30,0.62,1.0])
   g["draw_ms"]=float(ticks()-t0)/1e6
}
