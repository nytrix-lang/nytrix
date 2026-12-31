;; Fists, the katana and a blow with the gun.
module core.os.render.viewer.engine.world.weapons.melee(melee, katana, bash)
use core
use core.os.render.viewer.engine.world.exhibits.sandbox as lab
use core.common as cmn
use core.os.render.viewer.engine.world.exhibits.controls as controls
use core.os.render.viewer.engine.world.exhibits.gallery as gallery
use core.math (sin,cos,sqrt,abs,atan2)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qrotate)
use core.os.render.viewer.engine.world.weapons.loose as loose
use core.os.render.viewer.engine.world.weapons.service as service
use core.os.render.viewer.engine.world.weapons.muzzle as muzzle
use core.os.render.viewer.engine.world.range.targets as lanes
use core.os.render.viewer.engine.world.weapons.hold as hold

;; Hands: a three-hit combo. Jab with the lead hand, cross with the rear,
;; hook with the lead again. A press within 0.45 s of the last strike
;; chains to the next; a press during a strike is kept for its end. The
;; contact lands 42% of the way in, after the wind-up.
mut list _strike_time=[0.30,0.36,0.44]
mut list _strike_force=[10.0,16.0,21.0]

;; Charged melee, for fists and the katana. A press still strikes at once;
;; keep holding after that blow ends and the next one winds up over 0.9 s.
;; Letting go throws it, scaled by the share wound (a release under 15% is
;; dropped). Returns the share on the release frame, else 0. b["charge"]
;; drives the coil pose and the HUD bar.
def f64 MELEE_WIND=0.9

fn _charge(dict d,dict b,bool busy,f64 dt) f64 {
   def bool held=d.get("fire_held",false)
   mut f64 c=float(d.get("melee_charge",0.0))
   mut f64 out=0.0
   if held && !busy {
      c=low(1.0,c+dt/MELEE_WIND) d["charging"]=true
   } elif !held && d.get("charging",false) {
      if c>=0.15 { out=c }
      c=0.0 d["charging"]=false
   } elif !held { c=0.0 d["charging"]=false }
   d["melee_charge"]=c
   b["charge"]=d.get("charging",false) ? c : 0.0
   out
}

;; A heavy blow lunges: up to 5 m/s along the look on the ground.
fn _lunge(dict b,list f,f64 heavy) {
   if !b["ground"] { return }
   def f64 push=1.5+3.5*heavy
   b["vx"]=float(b["vx"])+float(f[0])*push b["vz"]=float(b["vz"])+float(f[2])*push
}

fn _snap(f64 t) f64 {
   if t<0.12 { return 0.0 }
   if t<0.38 { def f64 u=(t-0.12)/0.26 return 1.0-(1.0-u)*(1.0-u)*(1.0-u) }
   if t<0.50 { return 1.0 }
   def f64 u=(t-0.50)/0.50
   1.0-u*u*(3.0-2.0*u)
}

fn melee(dict d,dict b,ptr q,ptr tree,list f,bool tap,f64 dt) {
   def f64 old=float(d.get("melee",0.0))
   if tap && old>0.0 { d["buffer"]=0.25 }
   d["buffer"]=high(0.0,float(d.get("buffer",0.0))-dt)
   d["chain"]=high(0.0,float(d.get("chain",0.0))-dt)
   def f64 heavy=_charge(d,b,old>0.0 || tap,dt)
   if heavy>0.0 && old<=0.0 {
      ;; A wound-up hook from the rear hand: longer, harder, lunging.
      d["combo"]=2.0 d["fist"]=0 d["strike_len"]=0.50 d["heavy"]=heavy d["buffer"]=0.0
      d["melee"]=0.50 b["fist"]=0 b["punch_kind"]=2.0
      _lunge(b,f,heavy)
      return
   }
   def bool start=old<=0.0 && (tap || float(d["buffer"])>0.0)
   if start {
      d["heavy"]=0.0
      def int next=float(d["chain"])>0.0 ? (int(float(d.get("combo",2.0)))+1)%3 : 0
      d["combo"]=float(next) d["buffer"]=0.0
      d["fist"]=next==1 ? 1 : 0
      d["strike_len"]=float(_strike_time[next])
   }
   def int kind=int(float(d.get("combo",0.0)))
   def f64 span=float(d.get("strike_len",0.36))
   def f64 left=start ? span : high(0.0,old-dt)
   d["melee"]=left b["fist"]=int(d.get("fist",0)) b["punch_kind"]=float(kind)
   if left<=0.0 && old>0.0 { d["chain"]=0.45 }
   ;; Guard stays up through the combo window, then drops.
   b["guard"]=low(1.0,high(0.0,float(b.get("guard",0.0))+(left>0.0 || float(d["chain"])>0.0 ? 7.0 : -3.0)*dt))
   def f64 phase=1.0-left/span
   ;; A short load, a snap that lands at 0.42, a beat on the target, and an
   ;; unhurried way back.
   b["jab"]=left>0.0 ? _snap(phase) : 0.0
   def f64 contact=span*0.58
   if old<=contact || left>contact { return }
   def f64 heavy=float(d.get("heavy",0.0))
   b["kick"]=float(b.get("kick",0.0))+0.10+0.05*float(kind)+0.25*heavy
   _strike(d,b,q,tree,f,float(_strike_force[kind])*(1.0+2.5*heavy),(2.4+0.8*float(kind))*(1.0+2.0*heavy),1.12+0.6*heavy,24.0+8.0*heavy)
   d["hit_heavy"]=heavy
   d["heavy"]=0.0
}

;; One close blow from the chest: a loose body is shoved, a target takes
;; the force. Shared by the punches, the bash and the katana. Melee does not need
;; exact aim: when the centre line misses, a fan of lines up to `spread`
;; degrees either side (and a little up and down) looks for a target or a
;; loose body, nearest the centre first, and the blow turns onto it. A
;; target found off centre also pulls the body a step in, so the hit
;; connects instead of stopping short.
fn _strike(dict d,dict b,ptr q,ptr tree,list f,f64 force,f64 shove,f64 reach=1.12,f64 spread=24.0) {
   def origin=[b["x"],float(b["y"])+1.21-0.62*float(b["crouch"]),b["z"]]
   mut list aim=f
   mut f64 distance=reach
   mut int hit= -1,item=0
   mut f64 wall=reach
   def list fan=[[0.0,0.0],[0.35,0.0],[-0.35,0.0],[0.0,0.35],[0.0,-0.45],[0.7,0.0],[-0.7,0.0],[1.0,0.0],[-1.0,0.0],[0.5,-0.6],[-0.5,-0.6]]
   for k in range(fan.len) {
      def f64 yaw=float(fan[k][0])*spread*0.01745329252,lift=float(fan[k][1])*spread*0.01745329252
      def f64 c=cos(yaw),s=sin(yaw)
      def dir=vec.vunit([float(f[0])*c-float(f[2])*s,float(f[1])+lift,float(f[0])*s+float(f[2])*c])
      ;; Off-centre lines reach a little less, like the tip of an arc.
      def f64 span=reach*(1.0-0.12*abs(float(fan[k][0])))
      mut f64 far=span
      if cast.sphere(q,tree,origin[0],origin[1],origin[2],dir[0]*far,dir[1]*far,dir[2]*far,0.075) { far*=cast.fraction(q) }
      if k==0 { wall=far }
      mut int got= -1
      for i in range(d["targets"].len) {
         def f64 t=lanes.board_hit(d["targets"][i],origin,dir,far)
         if t<far { far=t got=i }
      }
      def int body=lab.nearest(d["loose"],q,tree,origin,dir,far)
      if body>0 || got>=0 { aim=dir distance=far hit=got item=body break }
   }
   ;; A blow that meets a gallery figure or the bag shoves it.
   def gal=gallery.ray(d,origin,f,item>0 || hit>=0 ? distance : wall)
   if int(gal[0])!=0 { gallery.hit(d,int(gal[0]),f,shove*9.0) d["contact_sound"]=true d["swings"]=int(d.get("swings",0))+1 return }
   ;; A blow along the centre line that meets a control button presses it.
   if controls.strike(d,origin,f,item>0 || hit>=0 ? distance : wall) { d["contact_sound"]=true d["swings"]=int(d.get("swings",0))+1 return }
   if item>0 {
      def at=loose.frame(d["loose"],item)
      loose.strike(d["loose"],item,at[0],vec.vscale(aim,shove))
   } elif hit>=0 {
      lanes.fall(d,hit,aim,vec.vmad(origin,aim,distance),force)
      d["score"]=int(d["score"])+1
   }
   ;; Step into a target that was found off centre or at the far end.
   if (item>0 || hit>=0) && b["ground"] && distance>0.55 {
      def f64 step=low(2.2,(distance-0.55)*3.0)
      b["vx"]=float(b["vx"])+float(aim[0])*step b["vz"]=float(b["vz"])+float(aim[2])*step
   }
   if cmn.env_truthy("NY_MELEE_TRACE") { print("[strike] hit",hit,"item",item,"distance",distance,"dot",vec.vdot(aim,f)) }
   d["contact_sound"]=item>0 || hit>=0 || wall<reach
   d["swings"]=int(d.get("swings",0))+1
}

def f64 KATANA=0.62

;; Right hand just behind the guard, left at the pommel, both wrists under
;; the handle, fingers over the top, index toward the blade.
fn _katana_hands() list {
   [-0.035,-0.045,-0.205,0.070,0.100,0.020,
      0.035,-0.045,-0.070,-0.070,0.100,0.020,
      0.0,0.008,0.060,0.0,0.008,0.060]
}

def list KATANA_GUARD=[0.05,-0.33,0.45,-0.01,0.77,0.65]

;; First person holds it higher and further right, so the hands stay in view
;; and the blade crosses toward the centre, clear of the reticle.
def list KATANA_EYE=[0.111,-0.156,0.457,-0.27,0.68,0.67]
def f64 WIND=0.25
def f64 FINISH=0.625

;; Diagonal forehand, returning diagonal and a centred overhead cut. The
;; angular path passes through the sight line even on a steep wind-up.
;; The hands start down first, extend through contact and draw back in.
fn _cut_pose(int kind,f64 t) list {
   def bool overhead=kind==2
   def f64 side=kind==0 ? 0.72 : (overhead ? 0.0 : -0.78)
   def f64 lift=sqrt(1.0-side*side)
   def f64 swing=_smooth01(t/WIND)*(1.0-_smooth01((t-FINISH)/(1.0-FINISH)))
   def f64 sweep=_smooth01((t-WIND)/(FINISH-WIND))
   def f64 hands=_smooth01((t-WIND+0.035)/(FINISH-WIND))
   def f64 angle=(overhead ? 1.78 : 1.54)*(1.0-sweep)-(overhead ? 0.80 : 1.07)*sweep
   def f64 height=0.25-0.44*hands
   def f64 reach=0.30+0.10*hands+0.115*sin(hands*3.14159265359)
   def f64 away=sin(angle)
   [swing,side,lift,angle,[0.035+side*height,-0.295+lift*height,reach,side*away,lift*away,cos(angle)]]
}

;; The blade has weight. Grip and blade direction chase the keyed pose
;; through an underdamped spring kept relative to the body, so turning the
;; view drags the sword after the look and settles with a little sway, and a
;; cut carries on past its finish before it comes back. Cuts use a stiffer,
;; looser spring than the guard. Substeps keep it stable on long frames; a
;; fresh draw (or a gap over 0.3 s) starts at the keyed pose.
fn _katana_spring(dict d,list origin,list p0,list a0,f64 dt,bool cutting) list {
   def rel=vec.vsub(p0,origin)
   def f64 now=float(d.get("lab_time",0.0))
   def bool stale=!d.contains("kat_x") || now-float(d.get("kat_seen",-1.0))>0.3
   d["kat_seen"]=now
   if stale || dt<=0.0 {
      if stale { d["kat_x"]=rel d["kat_v"]=[0.0,0.0,0.0] d["kat_a"]=a0 d["kat_w"]=[0.0,0.0,0.0] d["kat_up"]=[] }
      return [vec.vadd(origin,d["kat_x"]),d["kat_a"],[0.0,0.0,0.0]]
   }
   def f64 k=cutting ? 520.0 : 150.0
   def f64 c=2.0*sqrt(k)*(cutting ? 0.50 : 0.62)
   mut list x=d["kat_x"]
   mut list v=d["kat_v"]
   mut list a=d["kat_a"]
   mut list w=d["kat_w"]
   def f64 span=low(dt,0.1)
   def int n=int(span/0.006)+1
   def f64 h=span/float(n)
   for i in range(n) {
      v=vec.vadd(v,vec.vscale(vec.vsub(vec.vscale(vec.vsub(rel,x),k),vec.vscale(v,c)),h))
      x=vec.vadd(x,vec.vscale(v,h))
      w=vec.vadd(w,vec.vscale(vec.vsub(vec.vscale(vec.vsub(a0,a),k*1.2),vec.vscale(w,c*1.1)),h))
      a=vec.vunit(vec.vadd(a,vec.vscale(w,h)))
   }
   ;; The arms only give so far: the grip trails at most 18 cm.
   def gap=vec.vsub(x,rel)
   def f64 far=sqrt(vec.vdot(gap,gap))
   if far>0.18 { x=vec.vadd(rel,vec.vscale(gap,0.18/far)) v=vec.vscale(v,0.5) }
   ;; Limit body-relative guard travel even when the lag correction fires.
   ;; Keep the spring velocity consistent with the accepted displacement.
   def step=vec.vsub(x,d["kat_x"])
   def f64 travel=sqrt(vec.vdot(step,step)),budget=3.05*span
   if travel>budget {
      v=vec.vscale(step,budget/(travel*span))
      x=vec.vmad(d["kat_x"],v,span)
   }
   d["kat_x"]=x d["kat_v"]=v d["kat_a"]=a d["kat_w"]=w
   if cmn.env_truthy("NY_MELEE_TRACE") { def lagv=vec.vsub(rel,x) print("[katana] lag",sqrt(vec.vdot(lagv,lagv)),"turn",vec.vdot(a,a0)) }
   ;; Tip velocity (blade 0.75 m), body-relative.
   [vec.vadd(origin,x),a,vec.vadd(v,vec.vscale(w,0.75))]
}

fn _smooth01(f64 t) f64 {
   def f64 x=low(1.0,high(0.0,t))
   x*x*(3.0-2.0*x)
}

;; The guard's least room in front of the chest, from outside and from the
;; eye. At 0.22 both forearms lay against the belly, so they could only
;; clear it with folded wrists.
def f64 KATANA_ROOM=0.35
def f64 KATANA_EYE_ROOM=0.27

;; How far ahead the sword looks for a wall, the knuckles' reach past the
;; guard, and the closest the hilt comes to the shoulders' line.
def f64 KATANA_LOOK=1.10
def f64 KATANA_HANDS=0.045
def f64 KATANA_NEAR=0.16

;; The farthest the guard sits from the chest looking straight down in first
;; person, within both arms' reach.
def f64 KATANA_DOWN_ROOM=0.36

;; Sines of the pitch the sword frame follows: 34 degrees cutting, 12 at guard.
def f64 KATANA_CUT_PITCH=0.559
def f64 KATANA_GUARD_PITCH=0.208

fn katana(dict d,dict b,ptr q,ptr tree,list f,bool tap,f64 dt,list tools) {
   def f64 old=float(d.get("katana",0.0))
   def f64 heavy=_charge(d,b,old>0.0 || tap,dt)
   mut bool begin=false
   if tap && old<=0.0 {
      ;; A heavy overhead ends the diagonal pair. Resume on the first side.
      d["katana_kind"]=int(d.get("katana_kind",1))==0 ? 1 : 0
      d["katana_len"]=KATANA d["heavy"]=0.0
      begin=true
   } elif heavy>0.0 && old<=0.0 {
      d["katana_kind"]=2 d["katana_len"]=KATANA*1.3 d["heavy"]=heavy
      _lunge(b,f,heavy)
      begin=true
   }
   if begin { d["katana"]=float(d["katana_len"]) d["katana_hit"]=false d["katana_swish"]=false d["buffer"]=0.0 }
   def f64 span=float(d.get("katana_len",KATANA))
   ;; Hit-stop: the blade holds still a moment where it bites.
   def f64 stop=float(d.get("katana_stop",0.0))
   d["katana_stop"]=high(0.0,stop-dt)
   def f64 moving=high(0.0,dt-stop)
   def f64 left=begin ? span : high(0.0,old-moving)
   d["katana"]=left
   def int kind=int(d.get("katana_kind",0))
   def f64 t=left>0.0 ? 1.0-left/span : 0.0
   def arc=_cut_pose(kind,t)
   def f64 swing=float(arc[0]),side=float(arc[1]),lift=float(arc[2])
   def cut=arc[4]
   mut list g=[]
   for k in range(6) { g=g.append(float(KATANA_GUARD[k])*(1.0-swing)+float(cut[k])*swing) }
   ;; The sword frame follows the look only 34 degrees up or down during a
   ;; cut, and 12 at the guard: at a steep pitch the keyed offsets carry the
   ;; hands over the head or back into the body (looking down, the guard
   ;; at the navel swung under the ribs: katana_down TORSO 83 of 151).
   ;; Strikes still aim along the full look.
   mut list r=d["right"]
   def f64 flat=sqrt(float(f[0])*float(f[0])+float(f[2])*float(f[2]))
   def f64 cutting=swing
   def f64 reach=KATANA_CUT_PITCH*cutting+KATANA_GUARD_PITCH*(1.0-cutting)
   def f64 sp=low(reach,high(-reach,float(f[1])))
   def f64 cp=sqrt(1.0-sp*sp)
   mut list fk=vec.vcross([0.0,1.0,0.0],r)
   if flat>0.01 { fk=[float(f[0])/flat*cp,sp,float(f[2])/flat*cp] }
   mut list u=vec.vcross(r,fk)
   ;; In flight the sword's frame is the body's own.
   def f64 fly=low(1.0,high(0.0,float(b.get("fly_w",0.0))))
   def turn=hold.flight_turn(b)
   def bool flown=fly>0.0 && turn.len==4
   if flown {
      def frame=hold.blend_frame([[0.0,0.0,0.0],r,u,fk],[[0.0,0.0,0.0],qrotate(turn,[1.0,0.0,0.0]),qrotate(turn,[0.0,1.0,0.0]),qrotate(turn,[0.0,0.0,-1.0])],fly)
      r=frame[1] u=frame[2] fk=frame[3]
   }
   def bob=hold.chase(d,"blade_bob","blade_bob_v",sin(float(b["phase"])*12.566370614)*float(b["stride"]),54.0,dt)*0.012
   def f64 rest=1.0-swing
   def f64 fp=b.get("eye_pose",b.get("first_person",false)) ? rest*(1.0-low(1.0,high(0.0,float(b.get("fly_w",0.0))))) : 0.0
   for k in range(6) { g[k]=float(g[k])+(float(KATANA_EYE[k])-float(KATANA_GUARD[k]))*fp }
   mut list p0=muzzle.along(muzzle.along(muzzle.along(d["origin"],r,float(g[0])),u,float(g[1])+bob),fk,float(g[2]))
   ;; Looking down, the pitched keys carried a cut's finish back beside the
   ;; left hip and the right forearm crossed the belly (pose matrix
   ;; katana_down TORSO 19 of 136). The hands keep the guard's room in
   ;; front of the chest, measured level along the body.
   def spine=hold.spine_now(b)
   if spine.len==2 && (flat>0.01 || flown) {
      def list level=flown ? fk : [float(f[0])/flat,0.0,float(f[2])/flat]
      def f64 room=vec.vdot(vec.vsub(p0,spine[1]),level)
      def f64 least=KATANA_ROOM+(KATANA_EYE_ROOM-KATANA_ROOM)*fp
      if room<least { p0=muzzle.along(p0,level,least-room) }
      ;; First person, looking down, the body stands back of the lens (gait
      ;; `_contacts` anchor) and the eye-hung guard ended 0.56 m out from the
      ;; chest, 10 cm past both hands (left hand open off the handle).
      def f64 down=!flown && b.get("eye_pose",b.get("first_person",false)) ? service.smooth((-float(f[1])-hold.FP_DOWN_FROM)/(1.0-hold.FP_DOWN_FROM)) : 0.0
      if down>0.0 && room>KATANA_DOWN_ROOM { p0=muzzle.along(p0,level,(KATANA_DOWN_ROOM-room)*down) }
   }
   ;; At a wall the hilt comes in toward the ribs and the resting blade tips
   ;; up; both hands and the blade used to stand inside it.
   if flat>0.01 && !flown && float(b["mantle"])<=0.0 && float(b.get("sling",0.0))<=0.0 {
      def list level=[float(f[0])/flat,0.0,float(f[2])/flat]
      def f64 along=vec.vdot(vec.vsub(p0,d["origin"]),level)
      def from=muzzle.along(p0,level,-along)
      if cast.sphere(q,tree,from[0],from[1],from[2],level[0]*KATANA_LOOK,0.0,level[2]*KATANA_LOOK,0.05) {
         ;; Ahead of the walk by as long as the blade's spring trails it.
         def f64 pace=float(b["vx"])*float(level[0])+float(b["vz"])*float(level[2])
         def f64 open=KATANA_LOOK*cast.fraction(q)-low(0.25,0.14*high(0.0,pace))
         def f64 hilt=high(low(along,KATANA_NEAR),low(along,open-KATANA_HANDS))
         p0=muzzle.along(p0,level,hilt-along)
         def f64 tip=high(-0.15,(open-hilt)/0.75),lead=float(g[3])*vec.vdot(r,level)+float(g[4])*vec.vdot(u,level)+float(g[5])*vec.vdot(fk,level)
         if lead>tip {
            def f64 k=(lead-tip)*rest
            g[4]=float(g[4])+k*0.8 g[5]=float(g[5])-k
         }
      }
   }
   ;; Clear the reticle at rest and show the flat of the blade. Keep
   ;; the same finish and reach on every cut in both camera modes.
   def ahead0=vec.vunit(muzzle.along(muzzle.along(vec.vscale(r,float(g[3])),u,float(g[4])),fk,float(g[5])))
   def sprung=_katana_spring(d,d["origin"],p0,ahead0,moving,left>0.0)
   def p=sprung[0],ahead=sprung[1]
   ;; The spine points opposite the tip velocity. Rotate the cut-plane
   ;; tangent with the actual sprung blade, so the edge doesn't turn
   ;; flat when the sword is vertical or the player looks up.
   def raised=muzzle.along(vec.vscale(r,side),u,lift)
   def f64 high_side=vec.vdot(ahead,raised),outward=vec.vdot(ahead,fk)
   def tangent=muzzle.along(vec.vscale(raised,outward),fk,-high_side)
   def f64 align=_smooth01(t/0.32)*(1.0-_smooth01((t-0.65)/0.35))
   def want=muzzle.along(vec.vscale(muzzle.along(u,r,0.22*fp),1.0-align),tangent,align)
   def tipv=sprung[2]
   def across=vec.vsub(tipv,vec.vscale(ahead,vec.vdot(tipv,ahead)))
   def f64 speed=sqrt(vec.vdot(across,across))
   mut list up=vec.vsub(want,vec.vscale(ahead,vec.vdot(want,ahead)))
   if vec.vdot(up,up)<1e-6 {
      def fallback=abs(vec.vdot(ahead,u))<0.92 ? u : r
      up=vec.vsub(fallback,vec.vscale(ahead,vec.vdot(fallback,ahead)))
   }
   up=vec.vunit(up)
   def f64 roll= -0.41*rest-1.0*fp
   up=muzzle.along(vec.vscale(up,cos(roll)),vec.vcross(ahead,up),sin(roll))
   ;; Roll the blade about its own axis toward that, at most 30 rad/s, so a
   ;; reversal turns the wrist instead of snapping through the flat.
   def prev=d.get("kat_up",[])
   if prev.len==3 && moving>0.0 {
      mut list was=vec.vsub(prev,vec.vscale(ahead,vec.vdot(prev,ahead)))
      if vec.vdot(was,was)>1e-6 {
         was=vec.vunit(was)
         def f64 ang=atan2(vec.vdot(vec.vcross(was,up),ahead),vec.vdot(was,up))
         def f64 cap=18.0*low(moving,0.1)
         def f64 step=ang>cap ? cap : (ang< -cap ? -cap : ang)
         up=vec.vunit(muzzle.along(vec.vscale(was,cos(step)),vec.vcross(ahead,was),sin(step)))
      }
   }
   if moving==0.0 && prev.len==3 { up=prev }
   d["kat_up"]=up
   if cmn.env_truthy("NY_MELEE_TRACE") && speed>1.0 && left>0.0 { print("[katana] edge lead",-vec.vdot(up,vec.vunit(across)),"speed",speed,"t",t) }
   b["grip"]=[p,vec.vcross(ahead,up),up,ahead]
   ;; The katana's own solved hold (rangeview: grips.load) when it
   ;; exists; the authored contacts and the rifle's fingers otherwise.
   def own=tools[muzzle.KATANA_SLOT].get("hold",{})
   b["contacts"]=own.get("contacts",[]).len>=18 ? own["contacts"] : _katana_hands()
   b["tracked"]=true
   b["support_fit"]=1.0
   b["lower"]=0.0
   def borrowed=own.contains("left") ? own : tools[1].get("hold",{})
   b["fingers"]=borrowed.contains("left") ? [borrowed["left"],borrowed["right"],1.0,1.0] : []
   b["katana_phase"]=left>0.0 ? high(0.001,t) : 0.0
   if cmn.env_truthy("NY_MELEE_TRACE") && left>0.0 { print("[katana] kind",kind,"t",t) }
   ;; The blade whistles as the cut starts (foley counts `blades`).
   if left>0.0 && t>=WIND && !d.get("katana_swish",true) {
      d["katana_swish"]=true
      d["blades"]=int(d.get("blades",0))+1
      d["blade_heavy"]=float(d.get("heavy",0.0))
   }
   ;; Register one strike as the real blade crosses the aim plane. A
   ;; coarse step may jump straight across it, or even past recovery.
   if old>0.0 && !d.get("katana_hit",true) && (left<=0.0 || t>=0.68 || (t>0.40 && high_side<=0.065 && outward>0.0)) {
      d["katana_hit"]=true
      def f64 hh=float(d.get("heavy",0.0))
      b["kick"]=float(b.get("kick",0.0))+0.10+0.25*hh
      _strike(d,b,q,tree,f,34.0*(1.0+1.2*hh),4.0*(1.0+1.5*hh),1.9+0.2*hh,kind==2 ? 30.0 : 50.0)
      if d.get("contact_sound",false) { d["katana_stop"]=0.07+0.05*hh d["blade_hits"]=int(d.get("blade_hits",0))+1 }
      d["hit_heavy"]=hh
      d["heavy"]=0.0
   }
}

fn bash(dict d,dict b,ptr q,ptr tree,list f,bool press,f64 dt) {
   def f64 old=float(d.get("bash",0.0))
   mut f64 left=high(0.0,old-dt)
   if press && !d.get("bash_held",false) && old<=0.0 {
      left=hold.BASH d["bash_hit"]=false
      if cmn.env_truthy("NY_MELEE_TRACE") { print("[bash] start held",d.get("held",-1)) }
   }
   d["bash_held"]=press
   d["bash"]=left
   if left>0.0 && 1.0-left/hold.BASH>=0.40 && !d.get("bash_hit",true) {
      d["bash_hit"]=true
      b["kick"]=float(b.get("kick",0.0))+0.15
      d["blame"]="Bash"
      _strike(d,b,q,tree,f,14.0,4.0,1.3,24.0)
      d.remove("blame")
   }
}
