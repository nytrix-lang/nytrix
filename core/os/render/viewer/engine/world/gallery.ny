;; Simulation gallery: four stations in the museum's south room, each
;; built on the engine's own physics, procedural animation or fields with
;; no external assets, drawn in immediate mode like the sentries. They
;; stand in one row along the partition (z 26.9), one per doorway pier.
;;
;;   Procedural martial arts (x -17.9): two fighters with no clips. Strikes,
;;     blocks, slips and recoveries are IK targets driven by timing and by
;;     what the other fighter is doing; the trunks ride springs.
;;   Active ragdoll (x -5.65): a figure of point masses on rods, stood up by
;;     PD muscles and a balance controller. A push takes a recovery step,
;;     a harder one (a shot, a punch, the katana) staggers it past its feet
;;     and it falls limp, then rises under its own muscles.
;;   Particles (x 17.9): a stand that cycles the stylized effects (sparks,
;;     splinters, dust, a blast, a stun burst, flames).
;;   SDF morph (x 5.65): metaballs in a smooth union around a core that
;;     morphs sphere, rounded box, torus, with the paint blended like the
;;     distance; polygonized from the field a slice a frame (blobs.ny).
;;
;; The stations have their own small physics world (ground slab, figure,
;; no more), stepped at 60 Hz while the player is near.
;; NY_GALLERY_TRACE=1 logs update, draw and SDF build times once a second.
module core.os.render.viewer.engine.world.gallery(bout_pose,ragdoll_pose,update,parts,draw,ray,hit,block,hint,stations)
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
use core.str (atof)
use core.os (ticks)
use core.os.render.viewer.engine.world.blobs as blobs
use core.os.render.viewer.engine.world.dummy as dummy
use core.os.render.viewer.engine.world.mannequin as mannequin
use core.os.render as gfx

;; Laid out on the room's own grid: the front row stands against the
;; partition between the doorways (walls centred at x -17.35, -5.65, 5.65,
;; 17.35; the outer two line up with the wings at x -17.9 and 17.9).
def f64 Z=26.9
def f64 MARTIAL_X= -17.9
def f64 RAG_X= -5.65
def f64 FX_X=17.9
def f64 SDF_X=5.65
def f64 SDF_Z=Z
def f64 STEP=0.016666666666666666

fn _floor() f64 { 0.1 }
def f64 STAND_HEIGHT=0.06

fn _mat_top() f64 { _floor()+STAND_HEIGHT }

fn stations() list {
   "[name, x, z] of each station, for labels and tests."
   [["Procedural martial arts",MARTIAL_X,Z],["Active ragdoll",RAG_X,Z],["Particles",FX_X,Z],["SDF morph",SDF_X,SDF_Z]]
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

fn _group(ptr w,int h,int group,int mask) {
   def int a=st.resolve(w,h)
   write_f(w,a+34,float(group)) write_f(w,a+35,float(mask))
}

fn _build() dict {
   def ptr w=st.create(48,0,4,55.0,1.0)
   def f64 fy=_mat_top()
   ;; One ground slab under the four stations.
   def int ground=st.add_body(w,st.STATIC,st.BOX,0.0,fy-0.1,Z,22.0,0.1,3.0,1.0,0.9,0.0)
   _group(w,ground,GROUND,65535)
   mut list figure=[]
   for p in _points() {
      def int h=st.add_body(w,st.DYNAMIC,st.SPHERE,RAG_X+float(p[1]),fy+float(p[2]),Z+float(p[3]),float(p[4]),float(p[4]),float(p[4]),float(p[5]),0.9,0.0)
      _group(w,h,FIGURE,GROUND)
      ;; A rig particle (slot 45 > 0): its orientation comes from the rods,
      ;; so contact friction must not roll it. Rolling feet walked the
      ;; figure off its stand at about 0.25 m/s. The damping is negligible.
      write_f(w,st.resolve(w,h)+45,0.001)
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
   {"w":w,"figure":figure,"rods":rods,"bind":bind,"mode":0,"t":0.0,"strength":1.0,"home":[RAG_X,Z],
      "step":-1,"step_t":0.0,"step_to":[0.0,0.0],"hits":0,"falls":0,"clock":0.0,"fx_t":0.0,"fx_k":0,
      "axis":[0.0,1.0,0.0],"right":[1.0,0.0,0.0],"fight":0.0}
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
   def f64 fy=_mat_top()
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
   def f64 fy=_mat_top()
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

fn _ease(f64 t) f64 {
   def f64 x=low(1.0,high(0.0,t))
   x*x*(3.0-2.0*x)
}

;; ------------------------------------------------- procedural martial arts
;; Constrain the actual end effector before solving the elbow. Clamping
;; only the intermediate joint stretches the forearm on a long punch.
fn _reach(list root,list goal,f64 limit) list {
   def d=vec.vsub(goal,root)
   def f64 d2=vec.vdot(d,d)
   if d2<=limit*limit { return goal }
   vec.vmad(root,d,limit/sqrt(d2))
}

;; Two-bone IK: the middle joint for a root and a target at lengths a, b,
;; bending toward `pole`.
fn _knee(list root,list target,f64 a,f64 b,list pole) list {
   def d=vec.vsub(target,root)
   def f64 len=sqrt(high(1e-9,vec.vdot(d,d)))
   def f64 l=low(high(len,abs(a-b)+0.001),a+b-0.001)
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
   def f64 fy=_mat_top()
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
   ;; Transfer weight onto the planted foot. The rear knee chambers
   ;; before the kick, then folds again on recovery.
   def f64 drive=kind==3 ? 0.15 : (kind==1 || kind==2 ? 0.12 : 0.0)
   def pelvis=vec.vmad(vec.vadd(base,[0.0,0.90+bob-(kind==3 ? 0.04*hit : 0.0),0.0]),f,drive*hit)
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
   hl=_reach(shl,hl,0.559)
   hr=_reach(shr,hr,0.559)
   def el=_knee(shl,hl,0.29,0.27,vec.vadd(vec.vscale(sr,-1.0),[0.0,-1.0,0.0]))
   def er=_knee(shr,hr,0.29,0.27,vec.vadd(sr,[0.0,-1.0,0.0]))
   ;; Legs: front foot ahead, back foot behind and out. The kick swings the
   ;; rear leg up to the ribs.
   def hipl=vec.vmad(pelvis,r,-0.10),hipr=vec.vmad(pelvis,r,0.10)
   def fl=vec.vadd(vec.vmad(base,f,0.24),vec.vscale(r,-0.14))
   mut list fr=vec.vadd(vec.vmad(base,f,-0.22),vec.vscale(r,0.18))
   def f64 ankle=13.47*0.38/35.4
   if kind==3 {
      def kick=vec.vadd([float(them[0]),fy+1.05,float(them[1])],vec.vscale(f,-0.25))
      def f64 lift=4.0*hit*(1.0-hit)
      def aim=vec.vadd(vec.vmad(fr,vec.vsub(kick,fr),hit),[0.0,0.38*lift,0.0])
      fr=vec.vmad(_reach(hipr,vec.vmad(aim,up,ankle),0.879),up,-ankle)
   }
   ;; Solve to the ankle rather than the bottom of the shoe. The renderer
   ;; uses the same ankle offset at this 38 cm shoulder span.
   def kl=_knee(hipl,vec.vmad(fl,up,ankle),0.44,0.44,f)
   def kr=_knee(hipr,vec.vmad(fr,up,ankle),0.44,0.44,vec.vmad(f,up,kind==3 ? 0.6*hit : 0.0))
   {"pelvis":pelvis,"chest":chest,"head":head,"shl":shl,"shr":shr,"el":el,"er":er,"hl":hl,"hr":hr,
      "hipl":hipl,"hipr":hipr,"kl":kl,"kr":kr,"fl":fl,"fr":fr}
}

;; The bout: one attacks a combo, the other reads each strike from its
;; wind-up and blocks or slips; one strike in three gets through and the
;; defender recoils and steps back. Roles swap every combo.
fn bout_pose(f64 t) list {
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
   if move>0 && move!=lands { defend=move==3 ? 5 : 4 }
   if landed { defend=6 }
   def f64 dph=landed ? (ph-0.3)/0.7 : ph
   ;; Footwork: they circle a little and the defender gives ground on a hit.
   ;; Face across the mat diagonal so visitors approaching along either
   ;; aisle can see both fighters through the exchange.
   def f64 ang=0.62+0.18*sin(t*0.4)
   ;; Recover within the strike window so neither fighter teleports
   ;; back to their mark at the next combo boundary.
   def f64 retreat=landed ? _ease(dph/0.4)*_ease((1.0-dph)/0.6) : 0.0
   def f64 gap=1.08+0.12*retreat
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
   if !island.halls() { return }
   def f64 px=float(b["x"]),pz=float(b["z"])
   if pz<12.0 || pz>46.0 || abs(px)>32.0 || float(b["y"])>6.0 { return }
   def g=_g(d)
   def ptr w=g["w"]
   def int t0=ticks()
   def f64 elapsed=low(0.1,high(0.0,dt))
   g["fight"]=float(g["fight"])+elapsed
   ;; NY_GALLERY_KNOCK=s: one heavy shove on the ragdoll's chest s gallery
   ;; seconds in, so headless captures can show the fall, the limp pose and
   ;; the rise. Read once; -1 when unset.
   if !g.contains("knock_at") {
      def str knock=cmn.env_trim("NY_GALLERY_KNOCK")
      g["knock_at"]=knock=="" ? -1.0 : high(1.0,atof(knock))
   }
   def f64 knock_at=float(g["knock_at"])
   if knock_at>0.0 && float(g["fight"])>knock_at {
      g["knock_at"]=-1.0
      hit(d,int(g["figure"][1]),[0.0,0.0,1.0],70.0)
   }
   mut f64 clock=float(g["clock"])+elapsed
   while clock>=STEP {
      _ragdoll(g,STEP)
      _=solver.step(w,STEP)
      _track_spine(g,w)
      clock-=STEP
   }
   g["clock"]=clock
   _particles(g,elapsed)
   d["gallery_hint"]=hint(d,eye,forward)
   g["update_ms"]=float(ticks()-t0)/1e6
   if cmn.env_truthy("NY_GALLERY_TRACE") {
      g["frames"]=int(g.get("frames",0))+1
      if int(g["frames"])%60==0 { print("[gallery] update_ms",g["update_ms"],"draw_ms",g.get("draw_ms",0.0),"blob_ms",g.get("blob_ms",0.0)) }
   }
}

fn ray(dict d,list start,list dir,f64 limit) list {
   "The nearest ragdoll point along a ray: [handle, distance], or [0, limit]."
   if !d.contains("gallery") { return [0,limit] }
   def g=d["gallery"]
   def ptr w=g["w"]
   mut int best=0
   mut f64 at=limit
   mut list hs=[]
   for h in g["figure"] { hs=hs.append(int(h)) }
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
   if !island.halls() { return "" }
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
         return m==0 ? "Balance test   Push, punch or shoot" : (m==1 ? "Mannequin down" : "Regaining balance")
      }
      if n=="Procedural martial arts" { return "Sparring   Live strikes, blocks and recovery" }
      if n=="SDF morph" { return "SDF morph   Sphere, box and torus" }
      return "Particles   Sparks, smoke and fire"
   }
   ""
}

fn block(dict d,dict b) {
   "The stands are solid to the walker; the ragdoll is pushed by the walker."
   if !island.halls() { return }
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
;; The euphoria-style test dummy, one to one with the ALS ragdoll's
;; collision bodies (measured on its bind pose, in centimetres): lateral
;; capsules stacked up the trunk (pelvis, two spine, chest, upper chest),
;; clavicles from the sternum, a neck, the head lofted from the ALS head
;; mesh's own sections (dummy.head) with two eyes; limb capsules
;; spanning fixed fractions of each bone; a palm of two capsules with
;; three-phalanx fingers and a thumb; a foot capsule and a flat toe box.
;; Offsets scale by the figure's shoulder width against the ALS 35.4 cm,
;; the lower trunk also by its pelvis-to-shoulder height against 52.78 cm.
;; `accent` washes the chest so two figures stay apart.
;; o + f*x*sf + u*y*su + l*z*sf: a point given in a part frame.
fn _q(list o,list f,list u,list l,f64 sf,f64 su,f64 x,f64 y,f64 z) list {
   vec.vmad(vec.vmad(vec.vmad(o,f,x*sf),u,y*su),l,z*sf)
}

;; A capsule [ax,ay,az,bx,by,bz,r] in a part frame.
;; Written out per axis in _q's order (same sums, no lists): a figure has
;; about ninety of these a frame.
fn _part(list o,list f,list u,list l,f64 sf,f64 su,list c,list tint) {
   def f64 ox=float(o[0]),oy=float(o[1]),oz=float(o[2])
   def f64 fx=float(f[0]),fy=float(f[1]),fz=float(f[2])
   def f64 ux=float(u[0]),uy=float(u[1]),uz=float(u[2])
   def f64 lx=float(l[0]),ly=float(l[1]),lz=float(l[2])
   def f64 a0=float(c[0])*sf,a1=float(c[1])*su,a2=float(c[2])*sf
   def f64 b0=float(c[3])*sf,b1=float(c[4])*su,b2=float(c[5])*sf
   def f64 r=float(c[6])*sf
   dummy.taper_xyz(ox+fx*a0+ux*a1+lx*a2,oy+fy*a0+uy*a1+ly*a2,oz+fz*a0+uz*a1+lz*a2,
      ox+fx*b0+ux*b1+lx*b2,oy+fy*b0+uy*b1+ly*b2,oz+fz*b0+uz*b1+lz*b2,r,r,tint)
}

;; A capsule over the fractions t0..t1 of the bone a-b, radius r at t0
;; and r1 at t1 (r1<0: r all along).
fn _seg(list a,list b,f64 t0,f64 t1,f64 r,list tint,f64 r1=-1.0) {
   def d=vec.vsub(b,a)
   dummy.taper(vec.vmad(a,d,t0),vec.vmad(a,d,t1),r,r1<0.0 ? r : r1,tint)
}

;; The unit part of v square to a; `fallback` when v runs along a.
fn _square(list v,list a,list fallback) list {
   def w=vec.vsub(v,vec.vscale(a,vec.vdot(v,a)))
   vec.vdot(w,w)>1e-8 ? vec.vunit(w) : fallback
}

;; Hand parts from the wrist: along the forearm, toward the thumb, out
;; from the body. Palm (two capsules), thumb, then index to pinky.
fn _hand_parts() list {
   [[0.48,-1.55,-0.26,9.52,-2.54,-2.12,2.5],[1.09,3.38,0.08,10.13,2.39,-1.78,2.5],
      [6.55,3.79,-3.74,5.40,3.07,-3.06,2.22],[9.57,6.09,-6.29,8.20,5.54,-5.18,1.39],[12.01,6.90,-8.22,10.79,6.53,-7.28,1.09],
      [13.07,2.18,-2.88,15.03,1.99,-3.97,1.20],[16.58,1.79,-4.95,17.76,1.54,-5.97,1.02],[18.91,1.34,-6.88,19.84,1.13,-7.78,0.95],
      [13.45,-0.56,-2.25,15.49,-0.87,-3.27,1.34],[17.19,-1.12,-4.22,18.50,-1.34,-5.28,1.13],[20.01,-1.65,-6.36,21.04,-1.93,-7.22,1.04],
      [12.68,-2.97,-2.54,14.44,-3.36,-3.43,1.32],[16.31,-3.80,-4.52,17.51,-4.08,-5.55,1.11],[18.70,-4.35,-6.50,19.51,-4.51,-7.28,0.98],
      [11.20,-4.94,-2.76,12.60,-5.46,-3.37,1.19],[13.95,-5.97,-4.02,15.10,-6.39,-4.82,0.96],[16.33,-6.84,-5.59,17.05,-7.10,-6.12,0.80]]
}

;; Foot parts from the ankle: forward, up, out. The flat toe box as two
;; capsules across the foot; the heel-to-midfoot wedge is a taper (below).
fn _foot_parts() list {
   [[15.97,-11.02,4.77,15.97,-11.02,-2.23,2.45],[20.82,-11.02,4.77,20.82,-11.02,-2.23,2.45]]
}

mut list _hand_list=[]
mut list _foot_list=[]

fn _hands() list {
   if _hand_list.len==0 { _hand_list=_hand_parts() }
   _hand_list
}

fn _feet() list {
   if _foot_list.len==0 { _foot_list=_foot_parts() }
   _foot_list
}

fn _contact(list foot,list f,f64 scale) {
   ;; Fade the contact patch with foot height and keep it on its own mat.
   def f64 y=_mat_top()+0.002,h=abs(float(foot[1])-_mat_top())
   if h>=0.12 { return }
   def f64 fx=float(f[0]),fz=float(f[2])
   def f64 x=float(foot[0])+0.07*fx*scale,z=float(foot[2])+0.07*fz*scale
   if abs(z-Z)>1.0 || low(abs(x-RAG_X),abs(x-MARTIAL_X))>1.0 || !gfx.world_box_visible(x,y,z,0.28,0.01,0.28) { return }
   def f64 shade=0.16*(1.0-h/0.12)
   def int centre=solid.pack([0.30-shade,0.31-shade,0.33-shade,1.0])
   def int rim=solid.pack([0.30,0.31,0.33,1.0])
   mut f64 px=x+0.21*scale*fx,pz=z+0.21*scale*fz
   for i in range(1,13) {
      def f64 angle=float(i)*0.523598775598
      def f64 a=0.21*scale*cos(angle),b=0.115*scale*sin(angle)
      def f64 nx=x+fx*a-fz*b,nz=z+fz*a+fx*b
      solid.vertex(x,y,z,centre)
      solid.vertex(nx,y,nz,rim)
      solid.vertex(px,y,pz,rim)
      px=nx pz=nz
   }
}

fn _dummy(list pelvis,list chest,list head,list shl,list shr,list el,list er,list left_wrist,list right_wrist,
   list hipl,list hipr,list kl,list kr,list fl,list fr,list accent,list rig,list world) {
   def up=[0.0,1.0,0.0]
   def axis=vec.vunit(vec.vsub(chest,pelvis))
   def lat=_square(vec.vsub(hipr,hipl),axis,[1.0,0.0,0.0])
   def fwd=vec.vunit(vec.vcross(axis,lat))
   def shmid=vec.vscale(vec.vadd(shl,shr),0.5)
   def span=vec.vsub(shr,shl)
   def f64 s=high(0.002,sqrt(vec.vdot(span,span))/35.4)
   if rig.len==15 && world.len>0 {
      def foot_axis=_square(fwd,up,[0.0,0.0,-1.0])
      _contact(fl,foot_axis,s*100.0)
      _contact(fr,foot_axis,s*100.0)
      mannequin.draw(rig,world,pelvis,shmid,head,fwd,up,s*100.0,
         shl,shr,el,er,left_wrist,right_wrist,hipl,hipr,kl,kr,fl,fr,accent)
      return
   }
   ;; Asset-free gallery probes and minimal distributions use capsules.
   def list body=[0.82,0.81,0.78,1.0]
   def list shade=[0.71,0.70,0.68,1.0]
   def list eye=[0.22,0.23,0.25,1.0]
   def rib=[float(body[0])*0.72+float(accent[0])*0.28,float(body[1])*0.72+float(accent[1])*0.28,
      float(body[2])*0.72+float(accent[2])*0.28,1.0]
   def f64 su=high(0.002,vec.vdot(vec.vsub(shmid,pelvis),axis)/52.78)
   ;; Trunk: pelvis and the two spine bodies from the pelvis joint, the
   ;; chest and upper chest from between the shoulders.
   _part(pelvis,fwd,axis,lat,s,su,[-0.46,0.48,-3.55,-0.46,0.48,3.55,14.0],shade)
   _part(pelvis,fwd,axis,lat,s,su,[0.54,15.15,-3.68,0.54,15.15,3.68,12.48],body)
   _part(pelvis,fwd,axis,lat,s,su,[-0.23,29.98,-3.41,-0.23,29.98,3.41,14.0],body)
   _part(shmid,fwd,axis,lat,s,s,[5.11,-10.59,-3.79,5.11,-10.59,3.79,15.56],rib)
   _part(shmid,fwd,axis,lat,s,s,[-0.49,0.15,-8.0,-0.49,0.15,8.0,6.85],rib)
   ;; Neck and head lean with the head point: a neck capsule rising from
   ;; the upper chest into the skull base, the lofted ALS head over it
   ;; (dummy.head), two eyes set in the brow line.
   def nk=vec.vunit(vec.vsub(head,shmid))
   def hf=_square(fwd,nk,fwd)
   def head_lateral=vec.vunit(vec.vcross(hf,nk))
   _part(shmid,hf,nk,head_lateral,s,s,[-1.2,6.2,0.0,-3.5,13.5,0.0,6.0],shade)
   dummy.head(shmid,hf,nk,head_lateral,s,body)
   for z in [-3.55,3.55] { dummy.sphere(_q(shmid,hf,nk,head_lateral,s,s,9.25,21.6,z),1.4*s,eye) }
   ;; Arms: clavicle, upper arm, forearm, hand. `o` is the outward sign.
   for side in [[shl,el,left_wrist,-1.0],[shr,er,right_wrist,1.0]] {
      def sh=side[0],elbow=side[1],wrist=side[2]
      def f64 o=float(side[3])
      dummy.capsule(_q(sh,fwd,axis,lat,s,s,0.68,-1.57,-1.24*o),_q(shmid,fwd,axis,lat,s,s,6.57,0.69,4.68*o),7.2*s,shade)
      ;; The ALS limbs are straight capsules; these narrow a little to the
      ;; elbow, the wrist, the knee and the ankle.
      _seg(sh,elbow,0.09,0.87,6.1*s,body,5.2*s)
      _seg(elbow,wrist,0.06,0.81,4.7*s,body,3.7*s)
      def a=vec.vunit(vec.vsub(wrist,elbow))
      def w=_square(fwd,a,_square(axis,a,lat))
      mut n=vec.vunit(vec.vcross(a,w))
      if vec.vdot(n,lat)*o<0.0 { n=vec.vscale(n,-1.0) }
      for c in _hands() { _part(wrist,a,w,n,s,s,c,shade) }
   }
   ;; Legs: thigh, calf to an ankle 13.47 cm over the sole, foot and toes.
   for side in [[hipl,kl,fl,-1.0],[hipr,kr,fr,1.0]] {
      def hip=side[0],knee=side[1]
      def f64 o=float(side[3])
      def ankle=vec.vmad(side[2],up,13.47*s)
      _seg(hip,knee,0.12,0.87,9.2*s,body,7.2*s)
      _seg(knee,ankle,0.10,0.88,7.2*s,body,5.0*s)
      def ff=_square(fwd,up,fwd)
      def out=vec.vscale(lat,o)
      ;; A flat-soled wedge: tall at the heel, low toward the ball.
      dummy.taper(_q(ankle,ff,up,out,s,s,-1.43,-6.97,1.12),_q(ankle,ff,up,out,s,s,11.07,-9.87,1.12),6.5*s,3.6*s,shade)
      for c in _feet() { _part(ankle,ff,up,out,s,s,c,shade) }
   }
}

fn _figure_draw(dict j,list cloth,list rig,list world) {
   _dummy(j["pelvis"],j["chest"],j["head"],j["shl"],j["shr"],j["el"],j["er"],j["hl"],j["hr"],
      j["hipl"],j["hipr"],j["kl"],j["kr"],j["fl"],j["fr"],cloth,rig,world)
}

;; The solver has a central spine and point masses at the elbows and
;; knees, no shoulder or hip joints. Carry the shoulder line with the
;; spine each physics step. Crossed limbs cannot reverse the torso.
fn _track_spine(dict g,ptr w) {
   def fig=g["figure"]
   def delta=vec.vsub(_pos(w,int(fig[1])),_pos(w,int(fig[0])))
   if vec.vdot(delta,delta)<1e-10 { return }
   def axis=vec.vunit(delta)
   def old=g["axis"],right=g["right"]
   ;; Parallel transport by the shortest rotation from old to axis.
   def f64 den=1.0+vec.vdot(old,axis)
   mut lat=right
   if den>1e-6 {
      lat=vec.vmad(right,vec.vadd(old,axis),-vec.vdot(right,axis)/den)
   }
   ;; The muscles steer back toward the station's rest orientation.
   if int(g["mode"])!=1 && float(axis[1])>0.6 {
      def rest=_square([1.0,0.0,0.0],axis,lat)
      def f64 angle=atan2(vec.vdot(vec.vcross(lat,rest),axis),vec.vdot(lat,rest))
      def f64 turn=low(0.09,high(-0.09,angle*0.16))
      lat=vec.vadd(vec.vscale(lat,cos(turn)),vec.vscale(vec.vcross(axis,lat),sin(turn)))
   }
   g["axis"]=axis
   g["right"]=_square(lat,axis,right)
}

;; Fit two rigid segments to a simulated extremity. The middle particle
;; supplies the bend direction, never the length of the rendered mesh.
fn _limb(list root,list mid,list goal,list pole,f64 a,f64 b) list {
   def delta=vec.vsub(goal,root)
   def f64 len=sqrt(vec.vdot(delta,delta))
   def dir=len>1e-6 ? vec.vscale(delta,1.0/len) : [0.0,-1.0,0.0]
   def f64 reach=low(a+b-0.001,high(abs(a-b)+0.01,len))
   def end=vec.vmad(root,dir,reach)
   def guide=vec.vsub(mid,root)
   def flat=vec.vmad(guide,dir,-vec.vdot(guide,dir))
   mut bend=flat
   if vec.vdot(flat,flat)<1e-8 {
      def fallback=abs(float(dir[0]))<0.9 ? [1.0,0.0,0.0] : [0.0,0.0,1.0]
      bend=_square(pole,dir,fallback)
   }
   [_knee(root,end,a,b,bend),end]
}

fn ragdoll_pose(dict g) dict {
   "Rigid visual pose for the current physics step, shared by both render paths."
   def ptr w=g["w"]
   mut list p=[]
   for h in g["figure"] { p=p.append(_pos(w,int(h))) }
   def spine=g["axis"],lat=g["right"]
   def forward=vec.vcross(spine,lat)
   def top=vec.vmad(p[0],spine,0.46)
   def shl=vec.vmad(top,lat,-0.18),shr=vec.vmad(top,lat,0.18)
   def hipl=vec.vmad(p[0],lat,-0.10),hipr=vec.vmad(p[0],lat,0.10)
   def back=vec.vscale(forward,-1.0)
   def al=_limb(shl,p[7],p[8],back,0.34,0.251)
   def ar=_limb(shr,p[9],p[10],back,0.34,0.251)
   ;; The solver tracks a sphere centre 6.5 cm above the sole. The ALS
   ;; shin ends at the ankle, higher up by the same amount on both sides.
   def list up=[0.0,1.0,0.0]
   def f64 ankle=13.47*0.36/35.4
   def ll=_limb(hipl,p[3],vec.vmad(p[4],up,ankle-0.065),forward,0.435,0.38)
   def lr=_limb(hipr,p[5],vec.vmad(p[6],up,ankle-0.065),forward,0.435,0.38)
   def neck=vec.vsub(p[2],top)
   def head=vec.vmad(top,vec.vdot(neck,neck)>1e-8 ? vec.vunit(neck) : spine,0.21)
   {"pelvis":p[0],"chest":vec.vmad(p[0],spine,0.35),"head":head,
      "shl":shl,"shr":shr,"el":al[0],"er":ar[0],"hl":al[1],"hr":ar[1],
      "hipl":hipl,"hipr":hipr,"kl":ll[0],"kr":lr[0],
      "fl":vec.vmad(ll[1],up,-ankle),"fr":vec.vmad(lr[1],up,-ankle)}
}

fn _stand(list out,f64 x,f64 z,f64 w,f64 h,f64 dpt,list tint) list {
   out.append([[x,_floor()+h*0.5,z],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],w,h,dpt,tint])
}

mut list _parts=[]

fn parts(dict d) list {
   "Boxes to draw for the stands; the moving bodies draw straight into the batch."
   if !island.halls() { return [] }
   ;; The stands never move: one list for the session.
   if _parts.len==0 { _parts=_stands() }
   _parts
}

fn _stands() list {
   mut list out=[]
   def plinth=[0.30,0.31,0.33,1.0]
   def rim=[1.0,0.66,0.22,1.0]
   for s in stations() {
      ;; The SDF morph stands alone, so its slab is sized to its column.
      def f64 size=str(s[0])=="SDF morph" ? 1.8 : 2.5
      out=_stand(out,float(s[1]),float(s[2]),size,STAND_HEIGHT,size,plinth)
      ;; Match the edge strip to the training rig.
      def stripe=str(s[0])=="Active ragdoll" ? [0.2,0.2,1.0,1.0] : rim
      out=out.append([[float(s[1]),_mat_top()+0.005,float(s[2])-size*0.5],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],size,0.012,0.04,stripe])
   }
   ;; The SDF morph's column, with a dark collar under the shapes.
   out=_stand(out,SDF_X,SDF_Z,0.5,1.0,0.5,[0.20,0.21,0.23,1.0])
   out=out.append([[SDF_X,_floor()+1.02,SDF_Z],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],0.8,0.05,0.8,[0.12,0.12,0.13,1.0]])
   ;; The particles stand.
   out=_stand(out,FX_X,Z,0.5,1.1,0.5,[0.20,0.21,0.23,1.0])
   out
}

fn draw(dict d,list rig=[],list world=[]) {
   "The figures and the SDF morph, live."
   if !d.contains("gallery") { return }
   def g=d["gallery"]
   def int t0=ticks()
   def cloth=int(g["mode"])==1 ? [0.95,0.29,0.10,1.0] : [0.2,0.2,1.0,1.0]
   ;; Test the simulated pelvis, since the figure can leave its stand.
   ;; The simulation continues even outside the camera.
   def pelvis=_pos(g["w"],int(g["figure"][0]))
   if gfx.world_box_visible(float(pelvis[0]),float(pelvis[1]),float(pelvis[2]),2.0,2.0,2.0) {
      _figure_draw(ragdoll_pose(g),cloth,rig,world)
   }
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
   if gfx.world_box_visible(MARTIAL_X,_mat_top()+1.0,Z,3.0,2.0,3.0) {
      def two=bout_pose(float(g["fight"]))
      _figure_draw(two[0],[0.98,0.27,0.11,1.0],rig,world)
      _figure_draw(two[1],[0.13,0.47,0.98,1.0],rig,world)
   }
   g["draw_ms"]=float(ticks()-t0)/1e6
}
