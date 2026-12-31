;; Procedural layer over the clip pose: inertia, leg planting with real
;; steps, and hands that find the ledge or the wall.
;; The foot lock limits and the turn delay follow the Advanced Locomotion
;; System (ALS-Community and ALS-Refactored, MIT). The stepping, reach and
;; momentum solvers are written for this rig.
module core.os.render.viewer.play.player.locomotion(crawl,hips,clear,momentum,plant,anchor,traverse,cradle,stow,chest,stance,stair_lean,bone_chain,arm_chains,bone_limb,bone_turn)
use core
use core.math (sin,cos,sqrt,abs,exp)
use core.math.physics.trace as cast
use core.math.physics.controller as controller
use core.common as cmn
use core.os.render.viewer.graphics.geometry.vector as geo
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qnorm,qslerp,qaxis,qrotate,qinverse,qbetween,bound,qaxes)

def f64 HEEL_DEPTH=0.104
def f64 BALL_DEPTH=0.056
def f64 STEP_TIME=0.27
def f64 TREAD_EASE=45.0
def f64 STEP_LIFT=0.062
def f64 STEP_ANGLE=27.0
def f64 STEP_REACH=0.15
def f64 FOOT_LIMIT=52.0
mut bool _foot_trace=false
mut bool _foot_trace_read=false

fn _turn(f64 delta) f64 {
   def f64 d=delta-360.0*float(int(delta/360.0))
   d>180.0 ? d-360.0 : (d< -180.0 ? d+360.0 : d)
}

;; Frame-rate independent decay with a half-life in seconds.
fn _settle(f64 x,f64 target,f64 half,f64 dt) f64 { target+(x-target)*exp(-0.69314718*dt/half) }

;; Exact critically damped spring. Returns [position, velocity].
fn _spring(f64 x,f64 v,f64 target,f64 half,f64 dt) list {
   def f64 w=1.67834699/half
   def f64 a=x-target
   def f64 b=v+a*w
   def f64 e=exp(-w*dt)
   [target+(a+b*dt)*e,(b-(a+b*dt)*w)*e]
}

fn _smooth(f64 t) f64 { t*t*(3.0-2.0*t) }

fn crawl(dict b,f64 side) list {
   "Signed travel along the stroke, palm clearance and knee draw. Left is -1."
   mut f64 p=float(b["phase"])+(side>0.0 ? 0.5 : 0.0)
   p-=float(int(p))
   if p<0.0 { p+=1.0 }
   def f64 w=bound(float(b["stride"])*1.95,0.0,1.0)
   def f64 reach=0.25*controller.crawl_stride*w
   def f64 draw=(0.5-0.5*cos(6.28318530718*p))*w
   if p<0.5 {
      ;; Match the planted hand's velocity at lift-off and touchdown.
      ;; The knuckles clear the ground before the arm swings through.
      def f64 u=p*2.0
      def f64 lift=sin(3.14159265359*u)
      return [reach*(4.0*_smooth(u)-2.0*u-1.0),lift*lift*w,draw]
   }
   [reach*(3.0-4.0*p),0.0,draw]
}

fn momentum(dict binding,dict b,f64 dt) dict {
   "Track the lag between the body's mass and its velocity. Drives lean, look and bounce."
   def f64 a=float(b["feet"])*0.017453292519943295
   def f64 vx=float(b["vx"]),vz=float(b["vz"])
   def f64 ahead=vx*sin(a)-vz*cos(a),side=vx*cos(a)+vz*sin(a)
   if !binding.contains("mass") || dt<=0.0 || dt>0.3 {
      if !binding.contains("mass") || dt>0.3 {
         binding["mass"]={"vx":vx,"vz":vz,"pitch":0.0,"dp":0.0,"roll":0.0,"dr":0.0,
            "look":0.0,"dl":0.0,"nod":float(b["pitch"]),"feet":float(b["feet"]),"dip":0.0,"dd":0.0}
      }
      return binding["mass"]
   }
   def m=binding["mass"]
   m["vx"]=_settle(m["vx"],vx,0.13,dt)
   m["vz"]=_settle(m["vz"],vz,0.13,dt)
   def f64 lx=vx-float(m["vx"]),lz=vz-float(m["vz"])
   def f64 surge=lx*sin(a)-lz*cos(a),sweep=lx*cos(a)+lz*sin(a)
   ;; A turning runner banks into the curve.
   def f64 rate=bound(_turn(float(b["feet"])-float(m["feet"]))/dt,-360.0,360.0)
   m["feet"]=b["feet"]
   def f64 grip=b["ground"] ? 1.0 : 0.35
   def f64 pitch=bound(4.6*surge+(ahead>0.0 ? 1.1*ahead : 0.55*ahead),-13.0,17.0)*grip
   def f64 roll=bound(3.4*sweep+0.6*side+0.006*rate*abs(ahead),-13.0,13.0)*grip
   def p=_spring(m["pitch"],m["dp"],pitch,0.085,dt)
   m["pitch"]=p[0] m["dp"]=p[1]
   def r=_spring(m["roll"],m["dr"],roll,0.095,dt)
   m["roll"]=r[0] m["dr"]=r[1]
   ;; The head leads and the torso follows the view.
   ;; ALS-Community filters aim in world space before subtracting actor
   ;; yaw. Unwrap against the previous view to cross +/-180 continuously.
   def f64 yaw=float(b["yaw"])
   def f64 old_view=float(m.get("view_yaw",yaw))
   def f64 view=old_view+_turn(yaw-old_view)*(1.0-exp(-(b.get("eye_pose",b.get("first_person",false)) ? 70.0 : 20.0)*dt))
   m["view_yaw"]=_turn(view)
   ;; Preserve the chosen shoulder across the rear seam while running.
   ;; At rest take a slower path through center when switching sides.
   def f64 relative=_turn(float(b["feet"])-view)
   def bool loose=!b.get("armed",false) && !b.get("eye_pose",b.get("first_person",false))
   def bool crossing=loose && abs(relative)>160.0 && abs(float(m["look"]))>45.0 && float(m["look"])*relative<0.0
   def f64 target=bound(crossing && vx*vx+vz*vz>0.09 ? -relative : relative,-86.0,86.0)
   def f64 half=loose ? (crossing ? 0.20 : 0.10) : b.get("eye_pose",b.get("first_person",false)) ? 0.014 : 0.045
   def l=_spring(m["look"],m["dl"],target,half,dt)
   m["look"]=l[0] m["dl"]=l[1]
   m["nod"]=_settle(m["nod"],b["pitch"],b.get("eye_pose",b.get("first_person",false)) ? 0.012 : 0.05,dt)
   def d=_spring(m["dip"],m["dd"],float(b["land"]),0.055,dt)
   m["dip"]=d[0] m["dd"]=d[1]
   m
}

;; Walk the chain down to `last`. Returns joint origins and world rotations.
fn _chain(dict pose,list nodes,list ids,int arm,list joints) list {
   ;; Written out in scalars: this runs about twenty times a frame and the
   ;; vector helpers made five short-lived lists for every joint.
   def root=pose.get(arm)
   def p=root["T"],r=root["R"]
   mut f64 px=float(p[0]),py=float(p[1]),pz=float(p[2])
   mut f64 x=float(r[0]),y=float(r[1]),z=float(r[2]),w=float(r[3])
   mut list points=[]
   mut list turns=[]
   for j in joints {
      def int id=int(ids[j])
      def rec=pose.get(id)
      def t=rec.contains("T") ? rec["T"] : nodes[id]["translation"]
      def f64 tx=float(t[0]),ty=float(t[1]),tz=float(t[2])
      def f64 cx=2.0*(y*tz-z*ty),cy=2.0*(z*tx-x*tz),cz=2.0*(x*ty-y*tx)
      px=px+tx+w*cx+y*cz-z*cy
      py=py+ty+w*cy+z*cx-x*cz
      pz=pz+tz+w*cz+x*cy-y*cx
      def q=rec["R"]
      def f64 a=float(q[0]),b=float(q[1]),c=float(q[2]),d=float(q[3])
      def f64 nx=w*a+x*d+y*c-z*b,ny_=w*b-x*c+y*d+z*a,nz=w*c+x*b-y*a+z*d,nw=w*d-x*a-y*b-z*c
      x=nx y=ny_ z=nz w=nw
      points=points.append([px,py,pz])
      turns=turns.append([x,y,z,w])
   }
   [points,turns]
}

fn arm_chains(dict pose,list nodes,list ids,int arm) list {
   "The left arm, the right arm and the neck, each as `bone_chain` from the hips; the spine is walked once."
   def left=_chain(pose,nodes,ids,arm,[1,2,3,4,5,6,7])
   def at=left[0],turn=left[1]
   ;; Hang the other branches from the chest.
   def chest={0:{"T":at[2],"R":turn[2]}}
   for j in [8,9,10,11,12] { chest[ids[j]]=pose.get(ids[j]) }
   def right=_chain(chest,nodes,ids,0,[8,9,10,11]),neck=_chain(chest,nodes,ids,0,[12])
   def rp=right[0],rt=right[1]
   [left,[[at[0],at[1],at[2],rp[0],rp[1],rp[2],rp[3]],[turn[0],turn[1],turn[2],rt[0],rt[1],rt[2],rt[3]]],neck[0][0]]
}

fn _turned(dict pose,int id,list world,list parent,f64 weight) list {
   def rec=pose.get(id)
   if !rec.contains("base_rotation") { rec["base_rotation"]=rec["R"] }
   rec["R"]=qnorm(qslerp(rec["R"],qmul(qinverse(parent),world),weight))
   return qmul(parent,rec["R"])
}

;; Two-link limb. Turn `upper` and `lower` so the end joint reaches the
;; target, bending toward `pole`. Bones keep their length.
fn _limb(dict pose,list nodes,list ids,list chain,int j,list target,list pole,f64 weight) list {
   def int k=chain[0].len-3
   def points=chain[0],turns=chain[1]
   def base=points[k]
   def parent=qmul(turns[k],qinverse(pose.get(ids[j])["R"]))
   def f64 upper=sqrt(geo.vdot(nodes[ids[j+1]]["translation"],nodes[ids[j+1]]["translation"]))
   def f64 lower=sqrt(geo.vdot(nodes[ids[j+2]]["translation"],nodes[ids[j+2]]["translation"]))
   def delta=geo.vsub(target,base)
   def f64 length=sqrt(geo.vdot(delta,delta))
   if length<0.0001 { return parent }
   def dir=geo.vscale(delta,1.0/length)
   def f64 limit=j==14 || j==18 ? sqrt(upper*upper+lower*lower+1.92252339*upper*lower) : upper+lower-0.0005
   def f64 d=bound(length,abs(upper-lower)+0.01,limit)
   mut list normal=geo.vsub(pole,geo.vscale(dir,geo.vdot(pole,dir)))
   if geo.vdot(normal,normal)<0.0000001 { normal=geo.vcross(dir,abs(float(dir[0]))<0.9 ? [1.0,0.0,0.0] : [0.0,0.0,1.0]) }
   def f64 along=(upper*upper-lower*lower+d*d)/(2.0*d)
   def f64 out=upper*upper-along*along
   def bend=geo.vmad(geo.vscale(dir,along),geo.vunit(normal),sqrt(out>0.0 ? out : 0.0))
   def shin=geo.vsub(geo.vscale(dir,d),bend)
   def first=qmul(qbetween(qrotate(turns[k],nodes[ids[j+1]]["translation"]),bend),turns[k])
   def r=_turned(pose,ids[j],first,parent,weight)
   def current=qmul(r,pose.get(ids[j+1])["R"])
   return _turned(pose,ids[j+1],qmul(qbetween(qrotate(current,nodes[ids[j+2]]["translation"]),shin),current),r,weight)
}

fn bone_chain(dict pose,list nodes,list ids,int arm,list joints) list {
   "World points and rotations down a list of joints."
   _chain(pose,nodes,ids,arm,joints)
}

fn bone_limb(dict pose,list nodes,list ids,list chain,int j,list target,list pole,f64 weight) list {
   "Reach a world point with an arm or a leg."
   _limb(pose,nodes,ids,chain,j,target,pole,weight)
}

fn bone_turn(dict pose,int id,list world,list parent,f64 weight) list {
   "Give one joint a world rotation."
   _turned(pose,id,world,parent,weight)
}

fn _foot() dict { {"on":false,"w":0.0,"p":[0.0,0.0,0.0],"yaw":0.0,"t":1.0,"from":[0.0,0.0,0.0],"was":0.0,"hold":0.0} }

;; Four independent travel weights, as in godot_als. Filter in the feet
;; frame so strafing can reverse through zero without flipping a knee.
fn _directions(dict binding,f64 vx,f64 vz,f64 angle,f64 dt,bool moving) list {
   def f64 along=vx*sin(angle)-vz*cos(angle),side=vx*cos(angle)+vz*sin(angle)
   def f64 total=abs(along)+abs(side)
   def f64 scale=moving && total>0.08 ? 1.0/total : 0.0
   def prev=binding.get("directions",[0.0,0.0,0.0,0.0])
   def bool snap=moving && !binding.get("moving",false)
   binding["moving"]=moving
   def f64 alpha=snap || dt>0.3 || dt<0.0 ? 1.0 : 1.0-exp(-6.9314718*dt)
   def signed=[along,-along,-side,side]
   for i in range(4) {
      def f64 target=float(signed[i])>0.0 ? float(signed[i])*scale : 0.0
      prev[i]=float(prev[i])+(target-float(prev[i]))*alpha
   }
   binding["directions"]=prev
   prev
}

mut bool _tread_read=false
mut bool _tread_off=false
mut bool _tread_trace=false

;; Ground height at one point, in the units of the controller's foot probe
;; (surface minus body y plus 0.18), from a small sphere cast straight down.
;; -9 when nothing walkable is under it.
fn _tread_h(any q,any tree,dict b,f64 x,f64 z) f64 {
   def f64 y=float(b["y"])
   ;; No normal test: on a tread nose the sphere meets the edge at a slant,
   ;; and that height (the upper tread) is the right answer there.
   def f64 reach=b.get("voxel_ground",false) ? 0.60 : 0.45
   if !cast.sphere(q,tree,x,y+reach-0.12,z,0.0,-2.0*reach,0.0,0.012) { return -9.0 }
   reach+0.048-2.0*reach*cast.fraction(q)
}

;; Stairs: a shoe touching down across a tread edge (heel on one step and
;; toes on the next, or toes out over a drop) would sit inside the step or
;; hang in the air. Probe the sole from heel (-0.08 m) to toe tip (+0.18 m)
;; along the foot; on an edge, slide the shoe along its heading onto the
;; step that holds most of it, 2 cm clear of the edge, at that step's
;; height. Returns [shift along the foot, height] or [] (flat ground).
fn _tread(dict b,f64 x,f64 z,f64 fx,f64 fz) list {
   if !_tread_read { _tread_read=true _tread_off=cmn.env_truthy("NY_TREAD_OFF") _tread_trace=cmn.env_truthy("NY_TREAD_TRACE") }
   if _tread_off { return [] }
   def probe=b.get("probe",0)
   if !is_list(probe) || probe.len<2 { return [] }
   def q=probe[0],tree=probe[1]
   if !q || !tree { return [] }
   def offs=[-0.08,-0.015,0.05,0.115,0.18]
   mut list hs=[]
   for s in offs { hs=hs.append(_tread_h(q,tree,b,x+fx*float(s),z+fz*float(s))) }
   if _tread_trace { print("[tread] probe",x,z,"dir",fx,fz,"heights",hs,"raw",b.get("left_raw",0.0),b.get("right_raw",0.0)) }
   ;; One edge at most under a shoe (treads are 0.25 m or more): the
   ;; largest height change between neighbouring samples, over 5 cm.
   mut int e= -1
   mut f64 jump=0.05
   for i in range(4) {
      def f64 a=float(hs[i]),c=float(hs[i+1])
      if a< -8.0 || c< -8.0 { return [] }
      if abs(c-a)>jump { jump=abs(c-a) e=i }
   }
   if e<0 { return [] }
   mut f64 lo=float(offs[e]),hi=float(offs[e+1])
   def f64 near=float(hs[e])
   for it in range(4) {
      def f64 mid=0.5*(lo+hi)
      if abs(_tread_h(q,tree,b,x+fx*mid,z+fz*mid)-near)<0.5*jump { lo=mid } else { hi=mid }
   }
   def f64 edge=0.5*(lo+hi)
   if _tread_trace { print("[tread] at",x,z,"heights",hs,"edge",edge) }
   if edge+0.08>=0.18-edge { return [edge-0.02-0.18,near] }
   [edge+0.02+0.08,float(hs[e+1])]
}

;; `_tread` for a planted foot, kept while the foot stays within 1 cm and
;; 3 degrees of where it was fitted: a standing foot costs no probes.
fn _planted_tread(dict foot,dict b,f64 x,f64 z,f64 heading) list {
   def last=foot.get("tread_fit",[])
   ;; Probe heights are relative to the capsule. Cache the world height so
   ;; lifting the pelvis onto the next block leaves this contact behind.
   if last.len==4 && abs(x-float(last[0]))<0.01 && abs(z-float(last[1]))<0.01 && abs(heading-float(last[2]))<0.05 { return last[3] }
   def fit=_tread(b,x,z,sin(heading),-cos(heading))
   if fit.len==2 { fit[1]=float(fit[1])+float(b["y"]) }
   foot["tread_fit"]=[x,z,heading,fit]
   fit
}

;; Climbing stairs the trunk leans into the flight, about 9 degrees on
;; foot and 5 with a weapon up (an upright trunk read as a backward lean
;; against the lifted knee). Smoothed over a quarter second.
fn stair_lean(dict binding,dict pose,list nodes,dict b,f64 dt) {
   def f64 up=b["ground"] && float(b["prone"])<0.02 && float(b["mantle"])==0.0 && float(b["roll"])==0.0 ?
   bound(float(b.get("treads",0.0)),0.0,1.0) : 0.0
   def f64 was=float(binding.get("stair_lean",0.0))
   def f64 lean=was+(up-was)*bound(dt*4.0,0.0,1.0)
   binding["stair_lean"]=lean
   if lean<0.002 { return }
   def ids=binding["ids"]
   def f64 deg=(b.get("armed",false) ? 5.0 : 9.0)*lean
   def f64 a=float(b["feet"])*0.017453292519943295
   def f64 h= -0.5*deg*0.017453292519943295
   ;; About the body's right axis; negative pitches the chest forward.
   def tilt=[cos(a)*sin(h),0.0,sin(a)*sin(h),cos(h)]
   def chain=_chain(pose,nodes,ids,binding["arm"],[1,2,3])
   _=_turned(pose,ids[2],qmul(tilt,chain[1][1]),chain[1][0],1.0)
}

;; Keep the toe above its contact plane by changing pitch, preserving
;; the horizontal heading and the imported foot length. A raised ankle
;; gets the full authored toe-off as soon as the shoe clears the floor.
fn _toe_clearance(list rotation,list offset,f64 minimum,f64 heading) list {
   def tip=qrotate(rotation,offset)
   def f64 x=float(tip[0]),y=float(tip[1]),z=float(tip[2])
   if y>=minimum { return rotation }
   ;; At vertical toe-off the horizontal projection changes sign.
   ;; Recover the planted heading instead of pitching the shoe backwards.
   def f64 length2=x*x+y*y+z*z
   if length2<1e-10 { return rotation }
   def f64 height=bound(minimum,y,0.0)
   def f64 fx=sin(heading),fz= -cos(heading)
   def f64 along=x*fx+z*fz
   def f64 bias=bound(0.35*sqrt(length2)-along,0.0,1.0)
   def f64 u=x+fx*bias,v=z+fz*bias
   def f64 scale=sqrt((length2-height*height)/(u*u+v*v))
   qnorm(qmul(qbetween(tip,[u*scale,height,v*scale]),rotation))
}

fn plant(dict binding,dict pose,list nodes,dict b,f64 dt,f64 lowered,f64 solve) {
   "Hold each idle foot at its world contact. Step, one foot at a time, when the body turns or drifts off it."
   if !_foot_trace_read { _foot_trace_read=true _foot_trace=cmn.env_truthy("NY_FOOT_TRACE") }
   def list ids=binding["ids"]
   def int arm=binding["arm"]
   ;; Like ALS-Refactored, invalidate a world lock on a discontinuity.
   ;; A teleported capsule cannot take a corrective step from the old room.
   def f64 dx_root=float(b["x"])-float(binding.get("plant_x",b["x"]))
   def f64 dz_root=float(b["z"])-float(binding.get("plant_z",b["z"]))
   ;; A grounded single-block rise is a stride, not a teleport.
   def bool block_step=b.get("voxel_ground",false) && b["ground"] && abs(float(b.get("treads",0.0)))>0.0
   def bool reset=binding.get("reset_contacts",false) || dt>0.3 || dt<0.0 || dx_root*dx_root+dz_root*dz_root>0.64 ||
   abs(float(b["y"])-float(binding.get("plant_y",b["y"])))>(block_step ? 0.54 : 0.48)
   ;; Smoothed climb rate (m/s, rising only): stairs and uphill slopes.
   def f64 risen=float(b["y"])-float(binding.get("plant_y",b["y"]))
   def f64 rate=!reset && dt>0.0001 && b["ground"] ? bound(risen/dt,0.0,3.0) : 0.0
   binding["climb"]=_settle(float(binding.get("climb",0.0)),rate,0.12,bound(dt,0.0,0.1))
   def f64 climb_lift=bound(0.08*float(binding["climb"]),0.0,0.12)
   binding["plant_x"]=b["x"]
   binding["plant_y"]=b["y"]
   binding["plant_z"]=b["z"]
   if !binding.contains("soles") || reset {
      binding["reset_contacts"]=false binding["moving"]=false
      binding["soles"]=[_foot(),_foot()]
      binding["sag"]=0.0
      binding["sag_velocity"]=0.0
   }
   def soles=binding["soles"]
   def f64 vx=float(b["vx"]),vz=float(b["vz"]),feet=float(b["feet"])
   def bool still=b["ground"] && vx*vx+vz*vz<0.05 && float(b["prone"])<0.02 && float(b["roll"])==0.0 && float(b["mantle"])==0.0
   def bool turning=still && b.get("pivot",false)
   def bool finish=still && !turning && binding.get("turning",false)
   binding["turning"]=turning
   def bool walking=!still && b["ground"] && solve>0.85 && float(b["stride"])>0.12 &&
   float(b["prone"])<0.02 && float(b["slide"])==0.0 && float(b["roll"])==0.0 && float(b["mantle"])==0.0
   def weights=_directions(binding,vx,vz,feet*0.017453292519943295,dt,walking)
   def f64 sideways=float(weights[3])-float(weights[2])
   def f64 lateral=float(weights[2])+float(weights[3])
   def legs=[[1,14,15,16],[1,18,19,20]]
   mut list chains=[]
   mut list goals=[]
   mut f64 drop=0.0
   for k in [0,1] {
      def foot=soles[k],other=soles[1-k]
      def chain=_chain(pose,nodes,ids,arm,legs[k])
      chains=chains.append(chain)
      ;; Settle into a staggered stance: right foot back, toes open.
      def f64 spread=0.35*float(b["aim"])+(b.get("armed",false) ? 0.35 : 0.0)+0.55*float(b.get("crouch",0.0))
      def f64 stagger=(k==0 ? 0.085 : -0.125)*bound(spread,0.0,1.0)
      def f64 open_toe=(k==0 ? -5.0 : 13.0)*bound(spread+0.25,0.0,1.0)
      def f64 heading=feet*0.017453292519943295
      def f64 sin_h=sin(heading),cos_h=cos(heading)
      ;; The clip's own sole path over the probed ground. Lowering the
      ;; pelvis bends the knees and never moves the contact.
      def f64 ground=lowered+float(b.get(k==0 ? "left" : "right",0.0))
      def f64 low=float(b.get("crouch",0.0))
      ;; Bring the feet under a crouched pelvis, or the rear knee and the
      ;; top of its foot end up on the floor.
      def f64 shift=still ? stagger+0.10*low : 0.0
      def rest=geo.vadd(chain[0][3],[sin_h*shift,ground,-cos_h*shift])
      def f64 aimed=still ? feet+open_toe : feet
      ;; A landing clip lifts a shoe while it absorbs the drop. Both soles
      ;; belong on the floor once the body is at rest.
      if still && binding.contains("ankles") {
         def f64 sole=float(b["y"])-0.18+float(binding["ankles"][k])+float(b.get(k==0 ? "left" : "right",0.0))
         rest[1]=sole
      }
      if walking {
         ;; Rotate the clip excursion about each hip. Retain the original
         ;; stance width and limit inward travel on cross steps.
         def stride=geo.vsub(chain[0][3],chain[0][1])
         def f64 along=float(stride[0])*sin_h-float(stride[2])*cos_h
         def f64 sign=b.get("gait_mode","")=="back" ? -1.0 : 1.0
         def f64 across=bound(along*sideways*sign,k==0 ? -0.21 : -0.045,k==0 ? 0.045 : 0.21)
         ;; On stairs the controller shortens the stride to two treads; the
         ;; clip's reach comes in to match, so the rear leg is not left
         ;; trailing three treads down in a lunge.
         def f64 flight=abs(float(b.get("treads",0.0)))
         def f64 shorten=along*bound(0.66*lateral+0.38*(1.0-bound(float(b["stride"]),0.0,1.0))+0.36*low+0.34*flight,0.0,0.8)
         rest[0]=float(rest[0])+across*cos_h-shorten*sin_h
         rest[2]=float(rest[2])+across*sin_h+shorten*cos_h
      }
      ;; Use ankle clearance as the contact curve. Hysteresis prevents
      ;; repeated planting on the same step. Let go before dragging a leg.
      def f64 height=float(chain[0][3][1])-float(b["y"])+0.18+lowered
      if !walking || height>0.145 { foot["spent"]=false }
      def bool stance=walking && !foot.get("spent",false) && height<(foot.get("stance",false) ? 0.135 : 0.108)
      if stance && !foot.get("stance",false) {
         ;; Touch down on the tread under the ankle, not the filtered height.
         mut f64 raw=float(b.get(k==0 ? "left_raw" : "right_raw",b.get(k==0 ? "left" : "right",0.0)))
         mut f64 sx=0.0,sz=0.0
         def fix=_tread(b,float(rest[0]),float(rest[2]),sin_h,-cos_h)
         if fix.len==2 { sx=sin_h*float(fix[0]) sz= -cos_h*float(fix[0]) raw=float(fix[1]) }
         foot["p"]=[float(rest[0])+sx,float(rest[1])-ground+lowered+raw,float(rest[2])+sz] foot["yaw"]=feet foot["w"]=1.0
         foot["tread"]=[sx,sz]
      }
      foot["stance"]=stance
      if stance {
         foot["on"]=false foot["t"]=1.0
         ;; Drift is measured from where the tread fit put the shoe.
         def tr=foot.get("tread",[0.0,0.0])
         def gap=geo.vsub([float(rest[0])+float(tr[0]),rest[1],float(rest[2])+float(tr[1])],foot["p"])
         def f64 drift=sqrt(float(gap[0])*float(gap[0])+float(gap[2])*float(gap[2]))
         foot["w"]=bound((0.16-drift)/0.08,0.0,1.0)
         if drift>=0.16 { foot["spent"]=true }
      } elif !still {
         ;; A slow start gets a full 160 ms release. At running speed the
         ;; capsule must not drag the old lock through the next half stride.
         foot["on"]=false foot["t"]=1.0
         def f64 release=bound(sqrt(vx*vx+vz*vz)/0.38,6.25,20.0)
         foot["w"]=b["ground"] && solve>0.5 ? bound(float(foot["w"])-bound(dt,0.0,0.16)*release,0.0,1.0) : 0.0
         if !b["ground"] || solve<=0.5 { foot["valid"]=false }
      } else {
         if !foot["on"] {
            foot["on"]=true foot["t"]=1.0 foot["hold"]=0.0
            foot["p"]=foot.get("valid",false) ? foot["last"] : rest
            foot["yaw"]=foot.get("valid",false) ? foot["last_yaw"] : aimed
            foot["w"]=1.0
         }
         ;; Lower a shoe that stopped in mid-air. Contacts stay put.
         def f64 hang=float(foot["p"][1])-float(rest[1])
         if hang<0.0 { foot["p"]=[foot["p"][0],rest[1],foot["p"][2]] }
         elif hang>0.002 { foot["p"]=[float(foot["p"][0]),float(rest[1])+hang*exp(-16.0*bound(dt,0.0,0.1)),float(foot["p"][2])] }
         def gap=geo.vsub(rest,foot["p"])
         def f64 off=sqrt(float(gap[0])*float(gap[0])+float(gap[2])*float(gap[2]))
         def f64 twist=abs(_turn(aimed-float(foot["yaw"])))
         foot["hold"]=float(foot["hold"])+dt
         ;; Alternate support on a shared clock. A half turn takes four
         ;; steps, so the knees never have to cross a full half circle.
         if turning || finish {
            def f64 arc=float(b["turn_arc"])
            def int count=abs(arc)>90.0 ? 4 : 2
            def f64 phase=finish ? float(count) : float(b["turn_time"])*float(count)
            def int index=int(phase)
            def int lead=arc>0.0 ? 1 : 0
            if index<count && k==(index+lead)%2 {
               if float(foot["t"])>=1.0 {
                  foot["from"]=foot["p"] foot["was"]=foot["yaw"]
               }
               def f64 t=phase-float(index)
               def f64 end=index>=count-2 ? 1.0 : (float(index)+1.5)/float(count)
               def f64 landing=float(b["turn_start"])+arc*_smooth(end)
               def offset=geo.vsub(rest,[b["x"],0.0,b["z"]])
               def dest=geo.vadd([b["x"],0.0,b["z"]],qrotate(qaxis(1,feet-landing),offset))
               foot["dest"]=dest foot["dest_yaw"]=landing+open_toe
               foot["p"]=geo.vmad(foot["from"],geo.vsub(dest,foot["from"]),_smooth(t))
               foot["yaw"]=float(foot["was"])+_turn(landing+open_toe-float(foot["was"]))*_smooth(t)
               foot["t"]=t
            } else {
               if float(foot["t"])<1.0 && foot.contains("dest") {
                  foot["p"]=foot["dest"] foot["yaw"]=foot["dest_yaw"]
               }
               foot["t"]=1.0
            }
            foot["hold"]=0.0
         } else {
            def bool due=off>STEP_REACH || twist>STEP_ANGLE || (float(foot["hold"])>0.34 && (off>0.055 || twist>9.0))
            if float(foot["t"])>=1.0 && float(other["t"])>=1.0 && due {
               foot["t"]=0.0 foot["from"]=foot["p"] foot["was"]=foot["yaw"]
            }
            if float(foot["t"])<1.0 {
               def f64 far=geo.vdot(geo.vsub(rest,foot["from"]),geo.vsub(rest,foot["from"]))
               def f64 t=bound(float(foot["t"])+dt/(far>0.09 ? 0.19 : STEP_TIME),0.0,1.0)
               def f64 s=_smooth(t)
               foot["t"]=t foot["hold"]=0.0
               foot["p"]=geo.vmad(foot["from"],geo.vsub(rest,foot["from"]),s)
               foot["yaw"]=float(foot["was"])+_turn(aimed-float(foot["was"]))*s
            }
         }
      }
      def f64 w=float(foot["w"])
      def f64 swing=float(foot["t"])<1.0 ? sin(3.14159265359*_smooth(float(foot["t"]))) : 0.0
      def hold=foot["p"]
      ;; Hold all three coordinates during support. Only the swinging
      ;; ankle follows the new tread height until touchdown.
      ;; A planted foot keeps its tread height while the body climbs past it
      ;; (stairs): with y from the clip it rose with the pelvis and floated
      ;; 0.3-0.5 m over the step it stood on.
      mut f64 held_y=still ? float(hold[1]) : float(rest[1])+(float(hold[1])-float(rest[1]))*w
      ;; Climbing, a foot in the air reaches the next tread before the
      ;; capsule steps up: lift it clear of the riser, easing off as the
      ;; clip brings the ankle down to contact height.
      if walking && !stance {
         held_y=held_y+climb_lift*(1.0-w)*_smooth(bound((height-0.108)/0.09,0.0,1.0))
         ;; Keep the swinging toe over a higher tread just ahead of it.
         def f64 ahead=float(b.get(k==0 ? "left_ahead" : "right_ahead",0.0))+lowered
         if ahead>ground { held_y=held_y+(ahead-ground)*(1.0-w) }
      }
      mut f64 gx=float(rest[0])+(float(hold[0])-float(rest[0]))*w
      mut f64 gz=float(rest[2])+(float(hold[2])-float(rest[2]))*w
      ;; A planted shoe stays on one tread. Touchdown fits it once, but the
      ;; stance blend back toward the clip and a stop on the flight left it
      ;; across an edge: heel on one step, ball 11-15 cm inside the riser of
      ;; the next (pose matrix stairs_up SINK 16 of 171).
      ;; A refit under a planted foot eases in over ~50 ms so it does not pop
      ;; the leg; at touchdown the shoe lands straight on its tread (eased,
      ;; a running climb set it down across the edge: stairs_run SINK 4).
      mut f64 slid=0.0
      ;; During a stride, swing comes from the clip, not the idle step timer.
      def bool planted=b["ground"] && (still ? swing==0.0 : stance) && binding.contains("ankles")
      if planted {
         def fit=_planted_tread(foot,b,gx,gz,heading)
         def f64 want=fit.len==2 ? float(fit[0]) : 0.0
         slid=foot.get("tread_on",false) ? float(foot.get("tread_slid",0.0)) : want
         slid=slid+(want-slid)*(1.0-exp(-TREAD_EASE*bound(dt,0.0,0.1)))
         gx=gx+sin_h*slid gz=gz-cos_h*slid
         if fit.len==2 {
            def f64 tread_y=float(fit[1])-0.18+float(binding["ankles"][k])
            held_y=still ? tread_y : (held_y<tread_y ? tread_y : held_y)
         }
      }
      foot["tread_slid"]=slid
      if !planted && foot.get("tread_on",false) { foot["tread_fit"]=[] }
      foot["tread_on"]=planted
      mut f64 past=float(b.get(k==0 ? "left_ahead" : "right_ahead",0.0))
      if walking && binding.contains("ankles") && !_tread_off {
         mut f64 under=float(b.get(k==0 ? "left_raw" : "right_raw",0.0))
         def f64 base=float(b["y"])-0.18+float(binding["ankles"][k])
         ;; World height: the pelvis drop is not part of it. Counted in, a
         ;; crouched walk trod the air 28 cm over the floor.
         mut f64 floor_y=base+(past>under ? past : under)
         ;; Controller samples lag the ankle during a step. Only on a
         ;; flight, sample the actual goal and keep the clip's swing
         ;; clearance relative to this tread, independent of pelvis lift.
         def f64 flight=abs(float(b.get("treads",0.0)))
         if flight>0.0 {
            def probe=b.get("probe",0)
            if is_list(probe) && probe.len>=2 && probe[0] && probe[1] {
               def f64 heel=_tread_h(probe[0],probe[1],b,gx,gz)
               def f64 ball=_tread_h(probe[0],probe[1],b,gx+0.13*sin_h,gz-0.13*cos_h)
               def f64 min_tread=block_step ? -0.53 : -0.40
               if heel>min_tread && ball>min_tread {
                  past=ball
                  floor_y=base+(ball>heel ? ball : heel)
                  def f64 lift=bound(height-0.126,0.0,0.24)*(1.0-w)
                  def f64 fit=floor_y+lift
                  held_y=held_y+(fit-held_y)*_smooth(flight)
               }
            }
         }
         if held_y<floor_y { held_y=floor_y }
      }
      ;; Rising out of a slide the clip's legs are longer than the hips are
      ;; high. A goal under the floor made `cradle` prop the body up.
      if !walking && !still && b["ground"] && binding.contains("ankles") && !_tread_off {
         def f64 sole_y=float(b["y"])-0.18+float(binding["ankles"][k])+float(b.get(k==0 ? "left_raw" : "right_raw",0.0))
         if held_y<sole_y { held_y=sole_y }
      }
      def goal=[gx,held_y+STEP_LIFT*swing,gz]
      if b.get("on_beam",false) {
         ;; Both shoes fit on the tread. Preserve the longitudinal stride.
         def f64 centre=float(b["beam_x"]),edge=bound(float(b["beam_half"])-0.055,0.0,0.10)
         def f64 offset=bound(float(gx)-centre,-edge,edge)
         goal[0]=float(gx)+(centre+offset-float(gx))*_smooth(float(b["balance"]))
      }
      foot["valid"]=b["ground"] && solve>0.5
      foot["last"]=[float(goal[0]),float(rest[1]),float(goal[2])]
      b[k==0 ? "left_probe" : "right_probe"]=foot["valid"] ? [goal[0],goal[2],b["clock"]] : []
      foot["last_yaw"]=feet+_turn(float(foot["yaw"])-feet)*w
      goals=goals.append([goal,swing,w,past])
      if _foot_trace { print("[foot]",k,"goal",goal,"rest_y",rest[1],"ground",ground,"walk",walking,"stance",stance,"w",w,"swing",swing,"y",b["y"],"ankle",binding.get("ankles",[0.0,0.0])[k],"height",height,"spent",foot.get("spent",false),"raw",b.get(k==0 ? "left_raw" : "right_raw",0.0)) }
      ;; Lower the pelvis when a planted leg would have to overstretch.
      def hip=chain[0][1]
      def f64 dx=float(goal[0])-float(hip[0]),dz=float(goal[2])-float(hip[2])
      ;; Port of the godot_als planted-leg reach constraint. Keep a
      ;; 16-degree bend reserve using the imported rig's link lengths.
      def j=k==0 ? 14 : 18
      def thigh=nodes[ids[j+1]]["translation"],shin=nodes[ids[j+2]]["translation"]
      def f64 upper2=geo.vdot(thigh,thigh),lower2=geo.vdot(shin,shin)
      def f64 span=upper2+lower2+1.92252339*sqrt(upper2*lower2)-dx*dx-dz*dz
      def f64 need=float(hip[1])-float(goal[1])-sqrt(span>0.01 ? span : 0.01)
      if need>drop { drop=need }
   }
   def f64 current=float(binding.get("sag",0.0))
   def spring=_spring(current,float(binding.get("sag_velocity",0.0)),bound(drop,0.0,0.20),
      drop>current ? 0.021 : 0.108,bound(dt,0.0,0.10))
   def f64 sag=bound(still && drop>float(spring[0]) ? drop : float(spring[0]),0.0,0.20)
   binding["sag_velocity"]=sag>0.0 && sag<0.20 ? spring[1] : 0.0
   binding["sag"]=sag
   def hips=pose.get(ids[1])
   if sag>0.0005 {
      hips["base_translation"]=hips["T"]
      def t=hips["T"]
      hips["T"]=[t[0],float(t[1])-sag,t[2]]
   }
   for k in [0,1] {
      def goal=goals[k]
      def int j=k==0 ? 14 : 18
      if solve<0.999 {
         ;; Traversal poses keep the authored bend, blended with contact.
         for i in range(3) {
            def rec=pose.get(ids[j+i])
            rec["base_rotation"]=rec["R"]
            rec["R"]=qnorm(qmul(rec["bend"],rec["R"]))
         }
         if solve<0.001 { continue }
      }
      def old=chains[k]
      def chain=_chain(pose,nodes,ids,arm,legs[k])
      def f64 toe=bound(_turn(feet-float(soles[k]["yaw"])),-FOOT_LIMIT,FOOT_LIMIT)*float(goal[2])
      ;; Knees track halfway between the pelvis and the toes.
      def bent=geo.vsub(old[0][2],geo.vscale(geo.vadd(old[0][1],old[0][3]),0.5))
      def a=(feet-0.6*toe)*0.017453292519943295
      def f64 rad=float(a)
      def pole=geo.vadd(geo.vscale(bent,4.0),[sin(rad)*0.55,0.0,-cos(rad)*0.55])
      def r=_limb(pose,nodes,ids,chain,j,goal[0],pole,solve)
      def f64 swing=float(goal[1])
      def f64 target_slope=bound(57.3*float(b.get(k==0 ? "left_tilt" : "right_tilt",0.0)),-28.0,28.0)
      def f64 slope=_settle(float(soles[k].get("slope",target_slope)),target_slope,0.045,bound(dt,0.0,0.1))
      soles[k]["slope"]=slope
      ;; Peel the heel first, then flatten the sole for contact.
      def f64 t=float(soles[k]["t"])
      def f64 bank=bound(57.3*float(b.get(k==0 ? "left_bank" : "right_bank",0.0)),-18.0,18.0)
      def f64 pitch=bound(slope+swing*(t<0.5 ? 17.0 : -7.0),-32.0,39.0)
      def tilt=qmul(qaxis(2,bank*(1.0-swing)),qaxis(0,pitch))
      def ankle=still && binding.contains("flat") ? qmul(pose.get(arm)["R"],binding["flat"][k]) : old[1][3]
      def sole=qmul(qaxis(1,toe),qmul(ankle,tilt))
      ;; Lock the corrected world rotation at touchdown. A supporting
      ;; foot must not follow the pelvis while the other one pivots.
      def foot=soles[k]
      def bool lock=still && t>=1.0 && solve>0.85
      mut list target=sole
      if lock && foot.get("locked",false) {
         target=foot["rotation"]
      } elif binding.contains("ankles") && b["ground"] && float(b["prone"])<0.02 && float(b["roll"])==0.0 && float(b["mantle"])==0.0 && (solve>0.30 || walking || still) {
         ;; Eased in with the contact: switched on at full weight, the toes
         ;; left the floor in one frame at the end of a slide and `cradle`
         ;; let the whole body fall 17 cm.
         def f64 firm=_smooth(bound((solve-0.30)/0.55,0.0,1.0))
         def raw=target
         def f64 ground_y=float(b["y"])-0.18+float(goal[3])
         ;; Smooth clip changes before the floor constraint so easing
         ;; never delays the lift needed to clear a tread.
         if !lock && foot.contains("rotation") {
            target=qslerp(foot["rotation"],target,1.0-exp(-38.0*bound(dt,0.0,0.1)))
         }
         target=_toe_clearance(target,nodes[ids[j+3]]["translation"],ground_y+BALL_DEPTH-float(goal[0][1]),rad)
         if firm<1.0 { target=qslerp(raw,target,firm) }
      }
      foot["rotation"]=target
      foot["locked"]=lock
      _=_turned(pose,ids[j+2],target,r,solve)
   }
}

fn anchor(dict binding,dict pose,list nodes,dict b,f64 back,bool floating=false) {
   "Keep the model's eye behind the stable lens; animation never drives camera jitter."
   def list ids=binding["ids"]
   def int arm=binding["arm"]
   def f64 a=float(b["yaw"])*0.017453292519943295
   def head=_chain(pose,nodes,ids,arm,[1,2,3,12,13])
   def eye=geo.vadd(head[0][4],qrotate(head[1][4],binding.get("eye_local",[0.0,0.055,0.060])))
   def root=pose.get(arm)
   def t=root["T"]
   ;; Follow the whole camera lean (controller.head_eye: 0.38 m at full
   ;; lean). With only part of it the eye, and the weapon hung from it,
   ;; sat up to 27 cm beside the neck and both arms stretched sideways.
   def f64 side=0.38*float(b["lean"])
   def target=b.get("head_eye",[float(b["x"])+side*cos(a),float(b["y"])+float(binding.get("eye_height",1.42)),float(b["z"])+side*sin(a)])
   def f64 lift=floating ? (float(target[1])-float(eye[1]))*bound(float(b.get("swim",0.0)),0.0,1.0) : 0.0
   root["T"]=[float(t[0])+float(target[0])-back*sin(a)-float(eye[0]),float(t[1])+lift,float(t[2])+float(target[2])+back*cos(a)-float(eye[2])]
}

fn hips(dict binding,dict pose,list nodes) list {
   "World origin of the pelvis."
   _chain(pose,nodes,binding["ids"],binding["arm"],[1])[0][0]
}

fn chest(dict binding,dict pose,list nodes) list {
   "World origin and rotation of the chest."
   def chain=_chain(pose,nodes,binding["ids"],binding["arm"],[1,2,3])
   [chain[0][2],chain[1][2]]
}

mut list _contact_radius=[0.0,0.12,0.12,0.13,0.0,0.07,0.05,0.045,0.0,0.07,0.05,0.045,0.08,0.115,0.09,0.06,0.05,0.035,0.09,0.06,0.05,0.035]

fn stance(dict binding,list nodes) {
   "Measure the standing soles once: rotation in the armature frame and ankle height."
   def ids=binding["ids"],arm=binding["arm"]
   def rest={}
   rest[arm]={"T":[0.0,0.0,0.0],"R":[0.0,0.0,0.0,1.0]}
   for id in ids { rest[id]=binding["calm"].get(int(id),{"R":[0.0,0.0,0.0,1.0]}) }
   def left=_chain(rest,nodes,ids,arm,[1,14,15,16]),right=_chain(rest,nodes,ids,arm,[1,18,19,20])
   binding["flat"]=[left[1][3],right[1][3]]
   binding["ankles"]=[max(HEEL_DEPTH,float(left[0][3][1])),max(HEEL_DEPTH,float(right[0][3][1]))]
}

fn cradle(dict binding,dict pose,list nodes,dict b,f64 hold=0.0,f64 floor=0.0) {
   "Rest a rolling body on whichever part of it is lowest. `hold` asks for the same outside a roll; `floor` only lifts what sank under the ground."
   ;; In free flight the pelvis follows the jump arc. The lowest limb
   ;; changes throughout the turn and cannot serve as a support point.
   if !b["ground"] && float(b.get("flip",0.0))>0.0 { return }
   def f64 slide=float(binding.get("slide",0.0)),roll=float(binding.get("tuck",0.0))
   def f64 flat=float(b["prone"]),low=slide>flat ? slide : flat
   def f64 most=roll>low ? roll : low
   def f64 tuck=hold>most ? hold : most
   def ids=binding["ids"],arm=binding["arm"]
   if tuck<0.001 && floor<0.001 { _hip_pace(binding,pose,b,0.0,false) return }
   mut f64 lowest=100.0
   for limb in [[1,2,3,12,13],[1,2,3,4,5,6,7],[1,2,3,8,9,10,11],[1,14,15,16,17],[1,18,19,20,21]] {
      def chain=_chain(pose,nodes,ids,arm,limb)
      def points=chain[0]
      for i in range(limb.len) {
         def f64 y=float(points[i][1])-float(_contact_radius[limb[i]])
         if float(_contact_radius[limb[i]])>0.0 && y<lowest { lowest=y }
      }
      if limb[1]==14 || limb[1]==18 {
         def f64 y=_sole_low(binding,chain,limb[1]==14 ? 0 : 1)
         if y<lowest { lowest=y }
      }
   }
   def hips=pose.get(ids[1])
   def t=hips["T"]
   hips["base_translation"]=t
   ;; Stay down until the shoes take the weight, but never leave a part
   ;; under the floor: going prone the soles sank 5 cm for the first
   ;; frames while the lowering weight was still small (pose matrix
   ;; 29-pronex and 31-prone-rifle SINK).
   def f64 gap=float(b["y"])-0.18-lowest
   mut f64 w=_smooth(bound(tuck*2.6,0.0,1.0))
   ;; A recovering capsule can rejoin well above its still airborne limbs.
   ;; Use the recovery blend itself for support. The faster prone/slide ramp
   ;; would amplify it a second time and snap the pelvis on the first frame.
   if floor>0.0 { w=gap>0.0 ? floor : (w<floor ? w : floor) }
   elif gap>0.0 { w=max(w,_smooth(bound(tuck*SINK_RAMP,0.0,1.0))) }
   hips["T"]=[t[0],float(t[1])+gap*w,t[2]]
   _hip_pace(binding,pose,b,gap*(1.0-w),roll<0.001 && flat<0.001 && hold<0.001)
}

;; The fastest the hips travel over the ground in and out of a slide (m/s),
;; and how deep a shoe may dip meanwhile. The lowest part of the body changes
;; as the legs swing out, and it carried hips and hands 11 cm in one frame.
def f64 HIP_PACE=3.6
def f64 HIP_DIP=0.05

fn _hip_pace(dict binding,dict pose,dict b,f64 under,bool ease) {
   def hips=pose.get(binding["ids"][1]),root=pose.get(binding["arm"])
   def t=hips["T"]
   def f64 base=float(root["T"][1])-float(b["y"]),now=base+float(t[1])
   def f64 dt=float(b["clock"])-float(binding.get("hips_seen",-1.0)),was=float(binding.get("hips_over",now))
   mut f64 at=now
   if ease && dt>0.0 && dt<0.1 {
      at=bound(now,was-HIP_PACE*dt,was+HIP_PACE*dt)
      if at<now+under-HIP_DIP { at=now+under-HIP_DIP }
      hips["T"]=[t[0],at-base,t[2]]
   }
   binding["hips_over"]=at binding["hips_seen"]=float(b["clock"])
}

;; How fast the lift out of the floor takes hold as a body goes down.
def f64 SINK_RAMP=8.0

;; The lowest point of a shoe: the heel and the ball of the foot, a sole's
;; depth under the ankle and toe joints along the foot's own down axis
;; (heights as posecheck measures soles). A sphere at the ankle missed the
;; heel by 5 cm whenever the foot was upright.
fn _sole_low(dict binding,list chain,int k) f64 {
   if !binding.contains("flat") { return 100.0 }
   def down=qrotate(chain[1][3],qrotate(qinverse(binding["flat"][k]),[0.0,-1.0,0.0]))
   def f64 heel=float(chain[0][3][1])+float(down[1])*HEEL_DEPTH
   def f64 ball=float(chain[0][4][1])+float(down[1])*BALL_DEPTH
   heel<ball ? heel : ball
}

;; Bring the receiver to the chest while the body rolls or climbs. Mesh and
;; both hands read the same axes, so neither can be left behind.
fn stow(dict binding,dict pose,list nodes,dict b) f64 {
   def f64 m=float(b["mantle"])
   def f64 w=m>0.0 ? _smooth(bound(m/0.14,0.0,1.0))*(1.0-_smooth(bound((m-0.74)/0.26,0.0,1.0))) : float(binding.get("tuck",0.0))
   if w<0.001 || (m>0.0 && float(b.get("sling",0.0))>0.0) { return 0.0 }
   def frame=chest(binding,pose,nodes),axes=b["grip"]
   def at=frame[0],q=frame[1]
   def bool pistol=int(b["tool"])==0
   ;; Rig +X is the left side. Rifles cross the chest, muzzle low and left.
   def ahead=geo.vunit(qrotate(q,pistol ? [0.30,-0.45,0.84] : [0.62,-0.62,0.48]))
   def flat=qrotate(q,pistol ? [0.0,0.84,0.45] : [0.30,0.66,0.68])
   def up=geo.vunit(geo.vsub(flat,geo.vscale(ahead,geo.vdot(flat,ahead))))
   def side=geo.vunit(geo.vcross(ahead,up))
   def hold=geo.vadd(at,qrotate(q,pistol ? [-0.07,0.06,0.27] : [-0.08,0.05,0.24]))
   axes[0]=geo.vmad(axes[0],geo.vsub(hold,axes[0]),w)
   def f=geo.vunit(geo.vmad(geo.vscale(axes[3],1.0-w),ahead,w))
   def lean=geo.vmad(geo.vscale(axes[2],1.0-w),up,w)
   def u=geo.vunit(geo.vsub(lean,geo.vscale(f,geo.vdot(lean,f))))
   axes[3]=f axes[2]=u axes[1]=geo.vunit(geo.vcross(f,u))
   w
}

;; One foot of a climb: from where it stood, to a brace on the wall, over
;; the lip and onto the ledge. The left knee goes first.
fn _climb_foot(dict binding,dict pose,list nodes,dict b,int k,list path,f64 ux,f64 uz,f64 n,f64 m) {
   def ids=binding["ids"],arm=binding["arm"]
   def bool vault=b.get("vault",false)
   def int j=k==0 ? 14 : 18
   def f64 side=k==0 ? -0.105 : 0.105
   def f64 edge=n-0.29
   def f64 surface=float(path[1])+float(path[4])-0.225
   def chain=_chain(pose,nodes,ids,arm,[1,j,j+1,j+2])
   def f64 hip=float(chain[0][1][1])
   def f64 leave=vault ? (k==0 ? 0.10 : 0.34) : (k==0 ? 0.44 : 0.62)
   def f64 arrive=vault ? (k==0 ? 0.46 : 0.86) : (k==0 ? 0.70 : 0.93)
   def f64 over=bound((m-leave)/(arrive-leave),0.0,1.0)
   ;; Walk up the face: one shoe pushes while the other finds a hold.
   def f64 climb=_smooth(bound(m/0.30,0.0,1.0))
   def f64 brace=hip-(k==0 ? 0.50+0.10*(1.0-climb) : 0.68-0.06*climb)
   def f64 low=float(path[1])-0.18+0.085
   def f64 stand=surface+0.085
   def f64 wall_y=brace<stand-0.10 ? (brace>low ? brace : low) : stand-0.10
   def f64 wall=edge-0.150
   def f64 rest=k==0 ? edge+0.12 : n+0.10
   def f64 t=_smooth(over)
   ;; Clear the lip before moving in over it.
   def f64 inward=_smooth(bound((over-0.30)/0.70,0.0,1.0))
   def f64 upward=_smooth(bound(over/0.62,0.0,1.0))
   def f64 along=wall+(rest-wall)*inward
   def f64 y=wall_y+(stand-wall_y)*upward+(vault ? 0.10 : 0.13)*sin(3.14159265359*over)
   mut list target=[float(path[0])+ux*along-uz*side,y,float(path[2])+uz*along+ux*side]
   def f64 enter=_smooth(bound(m/(vault ? 0.10 : 0.16),0.0,1.0))
   if enter<1.0 {
      def start=binding.get("climb_feet",[])
      if start.len==2 { target=geo.vmad(start[k],geo.vsub(target,start[k]),enter) }
   }
   def r=_limb(pose,nodes,ids,chain,j,target,[ux-uz*side*2.0,0.25,uz+ux*side*2.0],1.0)
   ;; Toes up against the wall, trailing in flight, flat on the ledge.
   def f64 pitch= -34.0*enter*(1.0-upward)+30.0*sin(3.14159265359*over)*(1.0-t)
   def sole=qmul(pose.get(arm)["R"],qmul(qaxis(0,pitch),binding["flat"][k]))
   _=_turned(pose,ids[j+2],sole,r,1.0)
}

fn _wrap(f64 x) f64 { x-float(int(x)) }

;; A curb step (controller _curb): the left knee lifts, the shoe arcs over
;; the lip and lands on the top, then the right one follows beside it.
;; Feet start where the walk left them and blend back to it at the end.
fn _curb_feet(dict binding,dict pose,list nodes,dict b) {
   def ids=binding["ids"],arm=binding["arm"]
   def f64 m=float(b["step_up"])
   def path=b["curb"]
   def f64 dx=float(path[3]),dz=float(path[5]),n=sqrt(dx*dx+dz*dz)
   if n<0.001 || !binding.contains("flat") { return }
   def f64 ux=dx/n,uz=dz/n
   if binding.get("curb_feet",[]).len!=2 {
      binding["curb_feet"]=[_chain(pose,nodes,ids,arm,[1,14,15,16])[0][3],_chain(pose,nodes,ids,arm,[1,18,19,20])[0][3]]
   }
   def start=binding["curb_feet"]
   def f64 w=_smooth(bound(m/0.08,0.0,1.0))*(1.0-_smooth(bound((m-0.90)/0.10,0.0,1.0)))
   if w<0.001 { return }
   def f64 stand=float(path[1])-0.18+float(path[6])+0.085
   def f64 face=float(path[7])+0.04
   for k in [0,1] {
      def int j=k==0 ? 14 : 18
      def f64 side=k==0 ? -0.105 : 0.105
      def f64 leave=k==0 ? 0.0 : 0.42,arrive=k==0 ? 0.55 : 0.95
      def f64 over=bound((m-leave)/(arrive-leave),0.0,1.0)
      def f64 up=_smooth(bound(over/0.55,0.0,1.0)),across=_smooth(bound((over-0.25)/0.75,0.0,1.0))
      ;; Land past the lip: the lead shoe a little ahead of the trailing one.
      def f64 rest=face+(k==0 ? 0.16 : 0.10)
      def from=start[k]
      def f64 fx=float(path[0])+ux*rest-uz*side,fz=float(path[2])+uz*rest+ux*side
      def f64 y=float(from[1])+(stand-float(from[1]))*up+0.07*sin(3.14159265359*over)
      def target=[float(from[0])+(fx-float(from[0]))*across,y,float(from[2])+(fz-float(from[2]))*across]
      def chain=_chain(pose,nodes,ids,arm,[1,j,j+1,j+2])
      def r=_limb(pose,nodes,ids,chain,j,target,[ux-uz*side*2.0,0.25,uz+ux*side*2.0],w)
      ;; Toe up while the knee lifts, flat on landing.
      def f64 pitch= -22.0*sin(3.14159265359*over)
      def sole=qmul(pose.get(arm)["R"],qmul(qaxis(0,pitch),binding["flat"][k]))
      _=_turned(pose,ids[j+2],sole,r,w)
   }
}

;; Run on the wall itself. Each shoe lands ahead of the hips, stays on the
;; panel while the body passes, then swings through clear of the face.
fn _wall_feet(dict binding,dict pose,list nodes,dict b,f64 bank) {
   def ids=binding["ids"],arm=binding["arm"]
   def f64 w=_smooth(bound(abs(bank)*1.5-0.12,0.0,1.0))
   if w<0.001 { return }
   def f64 nx=float(b["wall_x"]),nz=float(b["wall_z"])
   def f64 vx=float(b["vx"]),vz=float(b["vz"])
   ;; Only travel parallel to the panel can move a planted shoe.
   ;; Pressure into the panel and kick-off velocity must not bury the toes.
   def f64 tangent=vx*nz-vz*nx,speed=abs(tangent)
   def f64 dir=tangent/bound(speed,0.25,1000.0)
   def f64 ux=dir*nz,uz= -dir*nx
   ;; The flat shoe points down local +Z, with its top along +Y.
   ;; Resolve that frame from the wall, independent of the camera and
   ;; the pelvis. On release keep the last heading until both feet fade.
   def f64 sign=speed>0.25 ? (tangent<0.0 ? -1.0 : 1.0) : float(binding.get("wall_heading",1.0))
   binding["wall_heading"]=sign
   def panel=qaxes([0.0,sign,0.0],[nx,0.0,nz],[sign*nz,0.0,-sign*nx])
   def f64 beat=bound(speed/1.76,1.65,3.65),half=bound(0.25*speed/beat,0.0,0.44)
   ;; Capture the contact in world space. A moving pelvis, a change in
   ;; cadence or a different render rate must not drag the sole along it.
   def locks=binding.get("panel_feet",[[],[]])
   binding["panel_feet"]=locks
   ;; A stance lasts half a cycle. Counter the pelvis' vertical motion
   ;; during contact, then recover the height during the free stride.
   def f64 climb=bound(float(b.get("vy",0.0))*0.25/beat,-0.085,0.085)
   def f64 drive=bound(speed/7.0,0.0,1.0)
   for k in [0,1] {
      def int j=k==0 ? 14 : 18
      def chain=_chain(pose,nodes,ids,arm,[1,j,j+1,j+2])
      def f64 at=_wrap(float(b.get("wall_cycle",0.0))+0.5*float(k)+0.10)
      def bool planted=at<0.5
      def f64 u=planted ? at*2.0 : at*2.0-1.0
      ;; Match the planted velocity at both ends of the return stroke.
      def f64 travel=planted ? 1.0-2.0*u : 4.0*_smooth(u)-2.0*u-1.0
      def f64 along=half*travel
      def f64 arc=planted ? 0.0 : sin(3.14159265359*u)
      def f64 swing=arc*arc
      ;; The near shoe runs higher than the far one, as on a banked track.
      def bool near=(bank<0.0)==(k==0)
      def f64 y=float(chain[0][1][1])-(near ? 0.56 : 0.68)+climb*travel+(0.105+0.078*drive)*swing
      ;; Each shoe keeps its own lane: the far one 12 cm out from the near
      ;; one, and the near one swings only 6 cm off the panel, so it passes
      ;; inside the far lane instead of crossing it (pose matrix CROSS 31).
      def f64 heel=planted ? _smooth(bound((u-0.68)/0.32,0.0,1.0)) : 1.0-_smooth(bound(u*2.0,0.0,1.0))
      def f64 off=HEEL_DEPTH+0.058*heel-float(b.get("wall_gap",0.18))+(near ? 0.06 : 0.17)*swing+(near ? 0.0 : 0.12)
      mut list target=[float(b["x"])+nx*off+ux*along,y,float(b["z"])+nz*off+uz*along]
      def held=locks[k]
      if !planted || !controller.wall_live(b) {
         locks[k]=[]
      } elif held.len==0 || nx*float(held[1])+nz*float(held[2])<0.98 ||
      float(held[3])>u || geo.vdot(geo.vsub(held[0],target),geo.vsub(held[0],target))>0.04 {
         locks[k]=[target,nx,nz,u]
      } else {
         ;; Release over the last fifth of stance as the heel rolls up.
         held[3]=u
         def f64 pin=1.0-_smooth(bound((u-0.8)*5.0,0.0,1.0))
         target=geo.vmad(target,geo.vsub(held[0],target),pin)
      }
      def r=_limb(pose,nodes,ids,chain,j,target,[ux+nx*0.4,0.3,uz+nz*0.4],w)
      ;; Sole to the panel: roll the shoe toward the wall and push off the toe.
      def f64 toes=planted ? -6.0+6.0*_smooth(bound(u*5.0,0.0,1.0))+28.0*_smooth(bound((u-0.68)/0.32,0.0,1.0)) : 28.0-34.0*_smooth(u)-10.0*swing
      def relax=qaxis(2,(bank>0.0 ? -1.0 : 1.0)*27.0*swing)
      def lean=qmul(panel,qmul(relax,qmul(qaxis(0,toes),binding["flat"][k])))
      _=_turned(pose,ids[j+2],lean,r,w)
   }
}

;; Ladders, ropes and ziplines put the hands and shoes on the piece on
;; purpose. The wall sweep in `clear` hit the rails and rungs and bent the
;; limb off them for single frames (pose matrix 19-ladder: forearm and shin
;; POPs at every hand and foot swap).
fn _gripping(dict binding,dict b) bool {
   b.get("on_ladder",false) || float(binding.get("ladder_fade",0.0))>0.0 || b.get("on_rope",false) || b.get("on_zip",false) || b.get("on_bar",false)
}

fn clear(dict binding,dict pose,list nodes,dict b,ptr q,ptr tree) {
   "Keep limbs out of walls. A hand or shin that would enter one bends at the elbow or knee and rests on the surface."
   if !q || !tree || !b.contains("x") { return }
   def ids=binding["ids"],arm=binding["arm"]
   def bool busy=float(b["mantle"])>0.0 || float(b["roll"])>0.0
   if busy || _gripping(binding,b) { return }
   ;; Weapon hands are placed by the receiver, which has its own sweep.
   def limbs=b.get("armed",false) ? [14,18] : [5,9,14,18]
   for j in limbs {
      def bool leg=j>=14
      ;; Standing soles already follow the floor.
      if leg && b["ground"] && float(b["prone"])<0.5 && float(binding.get("slide",0.0))<0.5 { continue }
      if leg && abs(float(b["bank"]))>0.04 { continue }
      def chain=leg ? _chain(pose,nodes,ids,arm,[1,j,j+1,j+2]) : _chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
      def points=chain[0]
      def int last=points.len-1
      def root=points[last-2],middle=points[last-1],tip=points[last]
      def f64 radius=leg ? 0.055 : 0.050
      mut f64 dx=float(tip[0])-float(root[0]),dy=float(tip[1])-float(root[1]),dz=float(tip[2])-float(root[2])
      if !cast.sphere(q,tree,root[0],root[1],root[2],dx,dy,dz,radius) { continue }
      ;; Slide the remainder along the surface instead of stopping dead.
      def f64 t=cast.fraction(q),nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
      def f64 rest=1.0-t,into=(dx*nx+dy*ny+dz*nz)*rest
      if into>=0.0 { continue }
      def target=[float(root[0])+dx-nx*into,float(root[1])+dy-ny*into,float(root[2])+dz-nz*into]
      ;; Bend the way the joint already bends. A knee always bends forward:
      ;; read off a nearly straight leg, the bend pointed anywhere and the
      ;; surface normal flipped the knee backwards (pose matrix
      ;; 12-wallrun-gun KNEE as the run let go of the wall).
      mut list pole=geo.vscale(geo.vsub(middle,geo.vscale(geo.vadd(root,tip),0.5)),4.0)
      if leg {
         def f64 a=float(b["feet"])*0.017453292519943295
         pole=geo.vadd(pole,[sin(a),0.0,-cos(a)])
      }
      _=_limb(pose,nodes,ids,chain,j,target,geo.vadd(pole,[nx*0.5,ny*0.5,nz*0.5]),1.0)
   }
}

;; The body cannot rise past its own arms. Lower the hips until planted
;; palms are in reach; `over` lifts the seat clear as it crosses the lip.
fn _hang(dict binding,dict pose,list nodes,list lip,bool one,f64 w,f64 over) {
   def ids=binding["ids"],arm=binding["arm"]
   ;; Sit back from the wall so the knees have room to bend.
   def hips=pose.get(ids[1])
   def t=hips["T"]
   if !hips.contains("base_translation") { hips["base_translation"]=t }
   def at=_chain(pose,nodes,ids,arm,[1])[0][0]
   def f64 hx=float(at[0])-float(lip[0]),hz=float(at[2])-float(lip[2])
   def f64 back=float(t[2])-bound(0.39-sqrt(hx*hx+hz*hz),0.0,0.18)*w*(1.0-_smooth(over))
   hips["T"]=[t[0],t[1],back]
   mut f64 drop=0.0
   mut f64 seat=0.0
   for j in [5,9] {
      if one && j==9 { continue }
      def points=_chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])[0]
      def root=points[4]
      def f64 dx=float(root[0])-float(lip[0]),dz=float(root[2])-float(lip[2])
      def f64 reach=0.97*(sqrt(_gap(root,points[5]))+sqrt(_gap(points[5],points[6])))
      def f64 room=reach*reach-dx*dx-dz*dz
      def f64 need=float(root[1])-float(lip[1])-(room>0.01 ? sqrt(room) : 0.1)
      if need>drop { drop=need }
      seat=float(points[0][1])
   }
   def f64 most=seat-float(lip[1])+0.20-0.60*_smooth(over)
   if drop>most { drop=most }
   if drop<=0.0 { return }
   hips["T"]=[t[0],float(t[1])-drop*w,back]
}

;; Squared distance.
fn _gap(list a,list b) f64 {
   def d=geo.vsub(a,b)
   geo.vdot(d,d)
}

;; Stair rail: while the walker climbs or descends on foot, a waist-high
;; top beside it (a balustrade 0.75..1.15 m over the feet, within 0.62 m)
;; takes the palm on that side. Two rays: sideways at hip height to find
;; it, down onto it for its top. Returns [side (-1 left, 1 right), x, y, z]
;; of the top beside the shoulder, a little ahead, or [].
mut bool _rail_read=false
mut bool _rail_off=false

fn _rail(dict b,f64 angle,list shoulder_l,list shoulder_r) list {
   if !_rail_read { _rail_read=true _rail_off=cmn.env_truthy("NY_RAIL_OFF") }
   if _rail_off { return [] }
   def probe=b.get("probe",0)
   if !is_list(probe) || probe.len<2 { return [] }
   def q=probe[0],tree=probe[1]
   if !q || !tree { return [] }
   def f64 feet=float(b["y"])-0.18
   def f64 rx=cos(angle),rz=sin(angle),fx=sin(angle),fz= -cos(angle)
   for side in [1.0,-1.0] {
      def f64 sd=float(side)
      def f64 ox=float(b["x"]),oy=feet+0.72,oz=float(b["z"])
      if !cast.ray(q,tree,ox,oy,oz,rx*sd*0.62,0.0,rz*sd*0.62) { continue }
      def f64 reach=0.62*cast.fraction(q)
      def sh=sd>0.0 ? shoulder_r : shoulder_l
      ;; Over the top, 4 cm in from the face, beside the shoulder and a
      ;; hand's length ahead of it.
      def f64 px=float(sh[0])+fx*0.12,pz=float(sh[2])+fz*0.12
      def f64 lat=(px-ox)*rx+(pz-oz)*rz
      def f64 hx=px+rx*(sd*(reach+0.04)-lat),hz=pz+rz*(sd*(reach+0.04)-lat)
      if !cast.ray(q,tree,hx,feet+1.35,hz,0.0,-0.75,0.0) { continue }
      def f64 top=feet+1.35-0.75*cast.fraction(q)
      if top-feet<0.75 || top-feet>1.15 { continue }
      if cmn.env_truthy("NY_RAIL_TRACE") { print("[rail]",sd,reach,top-feet) }
      return [sd,hx,top,hz]
   }
   []
}

;; Reach with opposite hand and foot. During the support half-cycle both
;; position and orientation are fixed against the floor. Use the actual
;; palm normal and finger direction, independent of the forearm twist.
fn _crawl_contacts(dict binding,dict pose,list nodes,dict b,f64 prone) {
   def ids=binding["ids"],arm=binding["arm"]
   def f64 a=float(b["feet"])*0.017453292519943295
   def f64 reverse=float(b.get("crawl_push",b.get("crawl_back",false) ? 1.0 : 0.0))
   def f64 forward=float(b.get("crawl_forward",1.0)),across=float(b.get("crawl_side",0.0))
   def root=pose.get(arm),center=root["T"]
   def f64 ground=float(b["y"])-0.18
   def f64 lock=_smooth(bound((prone-0.45)/0.55,0.0,1.0))
   for k in range(2) {
      def f64 side=k==0 ? -1.0 : 1.0
      def lateral=[side*cos(a),0.0,side*sin(a)]
      if lock>0.0 && binding.contains("flat") {
         def int leg=k==0 ? 14 : 18
         def chain=_chain(pose,nodes,ids,arm,[1,leg,leg+1,leg+2])
         def cycle=crawl(b,-side)
         def f64 f= -0.682+forward*float(cycle[0])
         def f64 x=side*0.156+across*float(cycle[0])
         def f64 lift=float(cycle[1])
         def target=[float(center[0])+sin(a)*f+cos(a)*x,ground+0.083+0.055*lift,float(center[2])-cos(a)*f+sin(a)*x]
         def pole=geo.vadd(lateral,[0.0,-0.13,0.0])
         def parent=_limb(pose,nodes,ids,chain,leg,target,pole,lock)
         def tilt=qmul(qaxis(1,-side*11.0),qaxis(0,135.0+10.0*lift))
         def shoe=qmul(root["R"],qmul(tilt,binding["flat"][k]))
         _=_turned(pose,ids[leg+2],shoe,parent,lock)
      }
      if b.get("armed",false) { continue }
      def int j=k==0 ? 5 : 9
      def chain=_chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
      def cycle=crawl(b,side)
      ;; A hand 29 cm ahead of the shoulder bent the arm and raised the
      ;; elbow 13 cm (forearm 20 degrees off the floor). At 44 cm the
      ;; elbow reaches the ground and the forearm lies flat. A moving stroke
      ;; needs that length back, or the planted palm lifts at full reach.
      def f64 stroke=bound(float(b["stride"])*1.95,0.0,1.0)
      def f64 ahead=0.854-0.15*stroke-0.038*reverse+forward*float(cycle[0])
      def f64 out=side*0.23+across*float(cycle[0])
      def f64 lift=float(cycle[1])
      def target=[float(center[0])+sin(a)*ahead+cos(a)*out,ground+0.045+0.069*lift,float(center[2])-cos(a)*ahead+sin(a)*out]
      def parent=_limb(pose,nodes,ids,chain,j,target,geo.vadd(lateral,[0.0,-0.79,0.0]),prone)
      def hand=binding.get(k==0 ? "fingers_left" : "fingers_right",{})
      if !hand.contains("down") { continue }
      def turn=qmul(qaxis(1,side*(23.0-9.0*lift)),qaxis(0,-8.0*lift))
      def palm=qmul(root["R"],qmul(turn,hand["down"]))
      _=_turned(pose,ids[j+2],palm,parent,prone)
   }
}

;; Hands lead every traversal: the ledge takes both palms, a wall run
;; trails the near palm along the face.
fn traverse(dict binding,dict pose,list nodes,dict b,f64 dt) {
   def list ids=binding["ids"]
   def int arm=binding["arm"]
   def f64 climb=float(b["mantle"])
   binding["lip"]=0.0
   if climb<=0.0 { binding["climb_feet"]=[] }
   if float(b.get("step_up",0.0))>0.0 && b.contains("curb") { _curb_feet(binding,pose,nodes,b) }
   else { binding["curb_feet"]=[] }
   if climb>0.0 && b.contains("ledge") {
      def path=b["ledge"]
      def f64 dx=float(path[3]),dz=float(path[5])
      def f64 n=sqrt(dx*dx+dz*dz)
      if n<0.001 { return }
      def f64 ux=dx/n,uz=dz/n
      if binding.get("climb_feet",[]).len!=2 {
         binding["climb_feet"]=[_chain(pose,nodes,ids,arm,[1,14,15,16])[0][3],_chain(pose,nodes,ids,arm,[1,18,19,20])[0][3]]
      }
      ;; The lip sits 29 cm before the landing point.
      def f64 lip=n-0.29+0.05
      def f64 top=float(path[1])+float(path[4])-0.225+0.062
      def bool vault=b.get("vault",false),one=vault || (b.get("armed",false) && float(b.get("sling",0.0))<=0.0)
      def f64 leave=vault ? 0.52 : 0.60
      ;; Off a ladder the hands stay on its rails (traversal.ladder).
      def f64 w=b.get("ladder_exit",false) ? 0.0 : _smooth(bound(climb/(vault ? 0.12 : 0.16),0.0,1.0))*(1.0-_smooth(bound((climb-leave)/0.24,0.0,1.0)))
      binding["lip"]=w
      if w>0.001 { _hang(binding,pose,nodes,[float(path[0])+ux*lip,top,float(path[2])+uz*lip],one,w,bound((climb-0.36)/0.26,0.0,1.0)) }
      for k in [0,1] { _climb_foot(binding,pose,nodes,b,k,path,ux,uz,n,climb) }
      if w<0.001 { return }
      for j in [5,9] {
         ;; A vault or a carried weapon leaves the right hand free.
         if one && j==9 { continue }
         def f64 side=j==5 ? -0.21 : 0.21
         def target=[float(path[0])+ux*lip-uz*side,top,float(path[2])+uz*lip+ux*side]
         def chain=_chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
         def r=_limb(pose,nodes,ids,chain,j,target,[-uz*side*3.0-ux*0.5,-0.4,ux*side*3.0-uz*0.5],w)
         ;; Palms press down with the fingers over the lip.
         def world=qmul(r,pose.get(ids[j+2])["R"])
         def flat=qmul(qbetween(qrotate(world,[side<0.0 ? 0.033 : -0.033,-0.070,0.055]),[ux,-0.18,uz]),world)
         _=_turned(pose,ids[j+2],flat,r,w)
      }
      return
   }
   ;; Let the hands hang beside the hips. Preserve more of the clip as
   ;; cadence rises and leave traversal, falls and combat reactions alone.
   if !b.get("armed",false) && b["ground"] && float(b["roll"])==0.0 && float(b["slide"])==0.0 &&
   float(b["prone"])<0.01 && float(b["landing"])>0.46 && b.get("impacts",[]).len==0 {
      def f64 angle=float(b["feet"])*0.017453292519943295
      def f64 drive=bound(float(b["stride"]),0.0,1.0)
      def f64 swing=sin(float(b["phase"])*6.28318530718)*drive
      def f64 crouch=float(b.get("crouch",0.0))
      ;; On stairs (the body rising or sinking on foot) the hand on the rail
      ;; side glides along the rail top, its height eased over the steps.
      def f64 y=float(b["y"])
      def f64 last_y=float(binding.get("rail_last_y",y))
      binding["rail_last_y"]=y
      def f64 rate=float(binding.get("rail_rate",0.0))+((y-last_y)/(dt>0.0001 ? dt : 0.0001)-float(binding.get("rail_rate",0.0)))*bound(dt*6.0,0.0,1.0)
      binding["rail_rate"]=rate
      mut list rail=[]
      if abs(rate)>0.12 && drive>0.05 {
         rail=_rail(b,angle,_chain(pose,nodes,ids,arm,[1,2,3,4,5])[0][4],_chain(pose,nodes,ids,arm,[1,2,3,8,9])[0][4])
      }
      mut f64 rw=float(binding.get("rail_w",0.0))
      def f64 rside=float(binding.get("rail_side",0.0))
      if rail.len==4 && (rw<0.05 || float(rail[0])==rside) {
         rw=bound(rw+dt*4.0,0.0,1.0)
         binding["rail_side"]=float(rail[0])
         def f64 hy=binding.contains("rail_y") ? float(binding["rail_y"]) : float(rail[2])
         binding["rail_y"]=hy+(float(rail[2])-hy)*bound(dt*10.0,0.0,1.0)
         binding["rail_at"]=[float(rail[1]),float(binding["rail_y"]),float(rail[3])]
      } else {
         rw=bound(rw-dt*3.0,0.0,1.0)
         if rw<=0.0 && binding.contains("rail_y") { _=dict_remove(binding,"rail_y") }
      }
      binding["rail_w"]=rw
      for j in [5,9] {
         def f64 side=j==5 ? -1.0 : 1.0
         def chain=_chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
         if rw>0.001 && side==float(binding.get("rail_side",0.0)) && binding.contains("rail_at") {
            def at=binding["rail_at"]
            ;; The wrist 6 cm over the top, elbow out and down, palm flat
            ;; with the fingers ahead.
            def target=[float(at[0]),float(at[1])+0.06,float(at[2])]
            def r=_limb(pose,nodes,ids,chain,j,target,[side*cos(angle)*0.6,-0.5,side*sin(angle)*0.6],rw)
            def world=qmul(r,pose.get(ids[j+2])["R"])
            def flat=qmul(qbetween(qrotate(world,[side<0.0 ? 0.033 : -0.033,-0.070,0.055]),[sin(angle),-0.18,-cos(angle)]),world)
            _=_turned(pose,ids[j+2],flat,r,rw*0.8)
            continue
         }
         def f64 lead=0.052+0.12*crouch+0.17*side*swing
         ;; A side lean tilts the torso: hang along the body's own down axis
         ;; (pelvis from chest) and a little wider, or the far hand swings
         ;; into the hips (lean TORSO on 29 of 44 frames).
         def f64 tilt=bound(abs(float(b["lean"])),0.0,1.0)
         def f64 spread=side*(0.065+0.03*crouch+0.05*tilt)
         def f64 depth=0.49-0.07*crouch-0.055*drive
         def body_down=geo.vunit(geo.vsub(chain[0][0],chain[0][2]))
         def target=geo.vadd(chain[0][4],[cos(angle)*spread+sin(angle)*lead+float(body_down[0])*depth*tilt,
               -depth*(1.0-tilt)+float(body_down[1])*depth*tilt,sin(angle)*spread-cos(angle)*lead+float(body_down[2])*depth*tilt])
         def pole=[0.35*side*cos(angle)-sin(angle),-0.2,0.35*side*sin(angle)+cos(angle)]
         _=_limb(pose,nodes,ids,chain,j,target,pole,0.82-0.62*drive)
      }
   }
   def f64 pickup=float(b.get("pickup",0.0))
   if pickup>0.001 && b.contains("pickup_point") && b["ground"] && float(b["roll"])==0.0 {
      def f64 a=float(b["feet"])*0.017453292519943295
      def f64 w=pickup*pickup*(3.0-2.0*pickup)
      def target=b["pickup_point"]
      ;; Out of reach from a squat: bend forward at the spine, just enough
      ;; for the arm to get there (at most 70% of the way to the target).
      def first=_chain(pose,nodes,ids,arm,[1,2,3,8,9,10,11])
      def f64 span=0.92*(sqrt(geo.vdot(nodes[ids[10]]["translation"],nodes[ids[10]]["translation"]))+sqrt(geo.vdot(nodes[ids[11]]["translation"],nodes[ids[11]]["translation"])))
      def pivot=first[0][1]
      def arm_root=geo.vsub(first[0][4],pivot)
      def full=qbetween(geo.vunit(arm_root),geo.vunit(geo.vsub(target,pivot)))
      mut f64 bend=0.0
      while bend<0.7 && sqrt(geo.vdot(geo.vsub(geo.vadd(pivot,qrotate(qslerp([0.0,0.0,0.0,1.0],full,bend),arm_root)),target),geo.vsub(geo.vadd(pivot,qrotate(qslerp([0.0,0.0,0.0,1.0],full,bend),arm_root)),target)))>span { bend=bend+0.05 }
      if bend>0.0 { _=_turned(pose,ids[2],qmul(qslerp([0.0,0.0,0.0,1.0],full,bend),first[1][1]),first[1][0],w) }
      ;; The left hand steadies itself on the left knee.
      def knee=_chain(pose,nodes,ids,arm,[1,14,15])[0][2]
      def left=_chain(pose,nodes,ids,arm,[1,2,3,4,5,6,7])
      _=_limb(pose,nodes,ids,left,5,geo.vadd(knee,[sin(a)*0.04,0.07,-cos(a)*0.04]),[-cos(a),-0.3,-sin(a)],w*0.85)
      ;; The right hand reaches, elbow out to the side and down, and the
      ;; fingers point forward and down over the weapon.
      def chain=_chain(pose,nodes,ids,arm,[1,2,3,8,9,10,11])
      def r=_limb(pose,nodes,ids,chain,9,target,[0.5*cos(a),-0.7,0.5*sin(a)],w)
      def world=qmul(r,pose.get(ids[11])["R"])
      def palm=qmul(qbetween(qrotate(world,[-0.033,-0.070,0.055]),[sin(a)*0.55,-0.83,-cos(a)*0.55]),world)
      _=_turned(pose,ids[11],palm,r,w*0.8)
      return
   }
   def f64 prone=float(b["prone"])
   if prone>0.02 && b["ground"] {
      _crawl_contacts(binding,pose,nodes,b,prone)
   }
   def f64 bank=float(b["bank"])
   if abs(bank)>0.04 && b.contains("wall_x") && !b["ground"] && binding.contains("flat") { _wall_feet(binding,pose,nodes,b,bank) }
   elif binding.contains("panel_feet") { binding.remove("panel_feet") }
   if abs(bank)>0.04 && b.contains("wall_x") && !b.get("armed",false) && !b["ground"] {
      def int j=bank<0.0 ? 5 : 9
      def f64 nx=float(b["wall_x"]),nz=float(b["wall_z"])
      def f64 sway=0.052*sin(float(b.get("wall_cycle",0.0))*6.28318530718)
      def f64 reach=float(b.get("wall_gap",0.317))-0.082
      def f64 vx=float(b["vx"]),vz=float(b["vz"])
      ;; The elbow trails the direction of travel. At rest its horizontal
      ;; offset fades to zero instead of dividing by an absent ledge norm.
      def f64 speed=max(0.001,sqrt(vx*vx+vz*vz))
      def f64 tangent=vx*nz-vz*nx
      ;; The wall hand brushes the wall at chest height a little ahead,
      ;; rising and falling with the stride. At 1.17 m it sat beside the
      ;; head with the elbow cocked, like a guard (pose matrix 2026-12-25).
      ;; The elbow points down and out toward the wall: bent toward the
      ;; body it crossed the forearm over the chest.
      def f64 lead=(0.30+sway)*tangent/bound(abs(tangent),0.50,1000.0)
      def target=[float(b["x"])-nx*reach+nz*lead,float(b["y"])+1.04+0.6*sway,float(b["z"])-nz*reach-nx*lead]
      def chain=_chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
      _=_limb(pose,nodes,ids,chain,j,target,[-nx*0.35-vx/speed*0.4,-1.0,-nz*0.35-vz/speed*0.4],bound(abs(bank)*1.3-0.05,0.0,1.0))
   }
}
