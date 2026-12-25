;; Whole-body poses for moving where the clips never go: strokes in the water
;; and steps straight up a wall. Both place the hands and shoes in world space,
;; so they stay on the surface at any speed or frame rate.
module core.os.render.viewer.player.traversal(swim,scramble,fly,grapple,ladder,zipline)
use core
use core.math (sin,cos,sqrt)
use core.common as cmn
use core.math.physics.controller as controller
use core.os.render.viewer.geometry.vector as geo
use core.os.render.viewer.geometry.quaternion (qmul,qnorm,qslerp,qaxis,qrotate,qbetween,bound)
use core.os.render.viewer.player.locomotion as body

fn _ease(f64 t) f64 { t*t*(3.0-2.0*t) }

fn _turns(f64 x) f64 { sin(6.28318530718*x) }

fn _spot(list base,list f,list u,list s,f64 ahead,f64 above,f64 side) list {
   geo.vmad(geo.vmad(geo.vmad(base,f,ahead),u,above),s,side)
}

fn fly(dict binding,dict pose,list nodes,dict b) {
   "Lie along the glide like a swimmer at speed: the body follows the nose and banks with the wings."
   def f64 w=bound(float(b.get("fly_w",0.0)),0.0,1.0)
   if w<=0.0 { b["flight_pose_q"]=[] return }
   def bool armed=b.get("armed",false)
   def ids=binding["ids"],arm=binding["arm"]
   ;; Level flight lies flat; a dive tips the head further down.
   def f64 tilt=(90.0-float(b["pitch"]))*w
   def f64 bank= -float(b.get("glide_roll",0.0))*57.29577951*w
   def root=pose.get(arm)
   def upright=root["R"]
   mut list turned=qnorm(qmul(upright,qmul(qaxis(0,tilt),qaxis(1,bank))))
   ;; Both views use the glider's full orientation, so loops and rolls never
   ;; flip at the vertical. The root faces +z at rest:
   ;; turn it to the glider's -z, then lay the head along the nose.
   if b.get("gliding",false) && b.get("glide_q",[]).len==4 { b["flight_pose_q"]=b["glide_q"] }
   ;; Folding clears the controller quaternion immediately. Retain the last
   ;; pose orientation until fly_w has faded, including its bank.
   def glide=b.get("flight_pose_q",[])
   if glide.len==4 {
      def list g=[float(glide[0]),float(glide[1]),float(glide[2]),float(glide[3])]
      turned=qnorm(qslerp(upright,qmul(g,qmul(qaxis(1,180.0),qaxis(0,90.0))),w))
   }
   def hips=pose.get(ids[1]).get("T",nodes[ids[1]]["translation"])
   def pivot=geo.vadd(root["T"],qrotate(upright,hips))
   root["T"]=geo.vsub(pivot,qrotate(turned,hips))
   root["R"]=turned
   ;; Both arms lie back along the sides, the legs stream straight and together, the
   ;; back arches a little and the head lifts to watch the way ahead.
   def calm=binding.get("calm",{})
   for j in [2,3,5,6,7,9,10,11,12,13,14,15,16,18,19,20] {
      if j>=ids.len || (armed && j>=5 && j<=11) { continue }
      def int id=int(ids[j])
      def node=pose.get(id,0)
      def rest=calm.get(id,0)
      if !is_dict(node) || !is_dict(rest) || !node.contains("R") || !rest.contains("R") { continue }
      mut list target=rest["R"]
      ;; Both arms lie back along the sides, mirrored (user, 2026-12-22):
      ;; no fist thrown forward.
      if j==5 { target=qmul(qaxis(0,14.0),qmul(qaxis(2,8.0),target)) }
      if j==9 { target=qmul(qaxis(0,14.0),qmul(qaxis(2,-8.0),target)) }
      if j==2 || j==3 { target=qaxis(0,-7.0) }
      if j==12 { target=qaxis(0,-26.0) }
      if j==13 { target=qaxis(0,-22.0) }
      if j==14 || j==18 { target=qmul(qaxis(0,4.0),target) }
      if j==16 || j==20 { target=qmul(qaxis(0,-28.0),target) }
      node["R"]=qslerp(node["R"],target,0.9*w)
   }
}

fn swim(dict binding,dict pose,list nodes,dict b) {
   "Crawl at the surface, breaststroke below it, scull while floating."
   def f64 w=float(b.get("swim",0.0))
   if w<0.01 || float(b["mantle"])>0.0 { return }
   def ids=binding["ids"],arm=binding["arm"]
   def f64 going=float(b.get("crest",0.0)),beat=float(b.get("stroke",0.0))
   def f64 depth=float(b.get("water_depth",0.0))
   def f64 under=_ease(bound((depth-1.42)/0.35,0.0,1.0))
   ;; Use the camera's same posture, with a quiet shoulder roll and no
   ;; extra high-frequency lift. Surface crawl stays long through the hips.
   def frame=controller.swim_frame(b)
   def f64 tilt=float(frame[0]),roll=float(frame[1])
   def root=pose.get(arm)
   def upright=root["R"],turned=qnorm(qmul(upright,qmul(qaxis(0,tilt),qaxis(1,roll))))
   def hips=pose.get(ids[1]).get("T",nodes[ids[1]]["translation"])
   def pivot=geo.vadd(root["T"],qrotate(upright,hips))
   def f64 float_up=float(frame[2])
   root["T"]=geo.vsub(geo.vadd(pivot,[0.0,float_up,0.0]),qrotate(turned,hips))
   root["R"]=turned
   ;; Lift the face into the stroke instead of pointing the helmet at the
   ;; seabed. The view's nod remains in the neck and head rotations.
   for j in [2,3,12,13] {
      def rec=pose.get(ids[j])
      def f64 arch=j<=3 ? 3.0 : (j==12 ? 22.0 : 28.0)
      if !rec.contains("base_rotation") { rec["base_rotation"]=rec["R"] }
      rec["R"]=qnorm(qmul(qaxis(0,-arch*going*(1.0-0.65*under)*w),rec["R"]))
   }
   def f=qrotate(turned,[0.0,1.0,0.0]),u=qrotate(turned,[0.0,0.0,-1.0]),s=qrotate(turned,[1.0,0.0,0.0])
   ;; Upright, `f` points up and `u` back: blend toward level axes so a
   ;; floating body sculls in front of its chest.
   def flat=qrotate(upright,[0.0,0.0,1.0])
   for j in [5,9] {
      def f64 side=j==5 ? 1.0 : -1.0
      def chain=body.bone_chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
      def shoulder=chain[0][4]
      def f64 at=beat+(j==5 ? 0.0 : 0.5),c=cos(6.28318530718*at),y=_turns(at)
      ;; One continuous recovery/pull loop; keep a bend at full reach so
      ;; the elbow never locks and flips at the front of the stroke.
      def raw=_spot(shoulder,f,u,s,0.025-0.43*c,0.26*y-0.065*y*y,side*(0.14+0.04*y))
      ;; The recovering hand skims the water, at most 30 cm over it: a
      ;; half-lying body would otherwise swing the arm straight up.
      def f64 top=float(b.get("water_level",1000.0))+0.23
      ;; Ease a high hand into the cap rather than flattening its arc at a
      ;; hard plane; the derivative stays continuous through water entry.
      def f64 excess=bound(float(raw[1])-top+0.08,0.0,1000.0)
      def crawl=[float(raw[0]),float(raw[1])-excess*excess/(excess+0.08),float(raw[2])]
      if j==9 && cmn.env_truthy("NY_SWIM_TRACE") { print("[swim] going",going,"tilt",tilt,"shoulder",float(shoulder[1]),"raw",float(raw[1]),"top",top) }
      ;; Breaststroke: both hands together, wide and back, then forward.
      def f64 pull=_turns(beat),reach=cos(6.28318530718*beat)
      def f64 sweep=0.5+0.5*pull
      def frog=_spot(shoulder,f,u,s,0.12+0.32*reach,-0.07-0.08*sweep,side*(0.10+0.25*sweep))
      def f64 fan=_turns(beat)
      def scull=[float(shoulder[0])+float(flat[0])*(0.27+0.035*fan)+float(s[0])*side*(0.21+0.10*fan),float(shoulder[1])-0.24+0.025*_turns(beat*2.0),
         float(shoulder[2])+float(flat[2])*(0.27+0.035*fan)+float(s[2])*side*(0.21+0.10*fan)]
      def swum=geo.vmad(crawl,geo.vsub(frog,crawl),under)
      def target=geo.vmad(scull,geo.vsub(swum,scull),_ease(bound(going*1.25,0.0,1.0)))
      def pole=geo.vadd(geo.vadd(geo.vscale(s,side*0.85),geo.vscale(u,0.45*(1.0-under)+0.10)),[0.0,-0.65*(1.0-_ease(bound((going-0.18)/0.46,0.0,1.0))),0.0])
      def forearm=body.bone_limb(pose,nodes,ids,chain,j,target,pole,w)
      ;; Open palms follow the forearm through the pull; a relaxed wrist
      ;; no longer remains twisted in its standing bind orientation.
      def hand=pose.get(ids[j+2])
      def world=qmul(forearm,hand["R"])
      def along=qrotate(forearm,nodes[ids[j+2]]["translation"])
      def fingers=qrotate(world,[side*0.04,-0.048,0.065])
      def palm=qmul(qbetween(fingers,along),world)
      _=body.bone_turn(pose,ids[j+2],palm,forearm,0.80*w)
   }
   for j in [14,18] {
      def f64 side=j==14 ? 1.0 : -1.0
      def chain=body.bone_chain(pose,nodes,ids,arm,[1,j,j+1,j+2])
      def hip=chain[0][1]
      def f64 kick=_turns(beat*3.0+(j==14 ? 0.0 : 0.5))
      def flutter=_spot(hip,f,u,s,-0.77,0.015+0.10*kick,side*0.025)
      def f64 fold=bound(cos(6.28318530718*(beat-0.12)),0.0,1.0)
      def frog=_spot(hip,f,u,s,-0.80+0.36*fold,-0.12*fold,side*(0.04+0.24*fold))
      def paddle=[float(hip[0])+float(flat[0])*(0.12+0.13*kick)+float(s[0])*side*0.06,float(hip[1])-0.74+0.05*kick,float(hip[2])+float(flat[2])*(0.12+0.13*kick)+float(s[2])*side*0.06]
      def swum=geo.vmad(flutter,geo.vsub(frog,flutter),under)
      def target=geo.vmad(paddle,geo.vsub(swum,paddle),_ease(bound(going*1.25,0.0,1.0)))
      _=body.bone_limb(pose,nodes,ids,chain,j,target,geo.vadd(geo.vscale(u,-1.0),geo.vadd(geo.vscale(s,side*0.6*under),geo.vscale(flat,1.0-going))),w)
      ;; Point the toes along the leg.
      def foot=pose.get(ids[j+2])
      if !foot.contains("base_rotation") { foot["base_rotation"]=foot["R"] }
      foot["R"]=qnorm(qslerp(foot["R"],qmul(foot["R"],qaxis(0,32.0)),w*going))
   }
}

;; Where the eye looks, 0.9 m out: strikes converge on it, so a punch
;; lands under the crosshair at any pitch. The eye sits about 0.17 m
;; above the shoulder joint and 0.18 m in from it.
fn _focus(list shoulder,list dir,list right,f64 side,f64 lift=0.12) list {
   geo.vmad(geo.vmad(geo.vmad(shoulder,right,-side*0.18),[0.0,1.0,0.0],lift),dir,0.9)
}

;; Boxing guard for one hand: fist 0.30 m out at cheek height, a little in
;; from its own shoulder, so the two fists frame the chin apart.
;; Seen from the eye the guard sits lower and further out so the fists
;; frame the bottom of the view instead of filling it.
fn _guard(list shoulder,list dir,list right,f64 side,bool eye=false) list {
   eye ? geo.vmad(geo.vmad(geo.vmad(shoulder,dir,0.44),right,side*0.02),[0.0,1.0,0.0],-0.02) :
   geo.vmad(geo.vmad(geo.vmad(shoulder,dir,0.30),right,side*0.06),[0.0,1.0,0.0],0.13)
}

fn _arm(list chain) f64 {
   def a=geo.vsub(chain[0][5],chain[0][4]),b=geo.vsub(chain[0][6],chain[0][5])
   sqrt(geo.vdot(a,a))+sqrt(geo.vdot(b,b))
}

fn grapple(dict binding,dict pose,list nodes,dict b) {
   def f64 jab=float(b.get("jab",0.0)),guard=float(b.get("guard",0.0))
   if (jab>0.0 || guard>0.01) && !b.get("armed",false) {
      def int j=int(b["fist"])!=0 ? 9 : 5
      def int kind=int(float(b.get("punch_kind",0.0)))
      def ids=binding["ids"]
      def f64 a=float(b["yaw"])*0.01745329252,p=float(b["pitch"])*0.01745329252
      def f64 side=j==5 ? -1.0 : 1.0
      def f64 e=_ease(jab)
      ;; The hips and chest turn into the strike: a cross and a hook put
      ;; the shoulder behind the fist, a jab barely turns.
      def f64 twist= -side*(kind==0 ? 7.0 : (kind==1 ? 22.0 : 18.0))*e
      for k in [2,3] {
         def node=pose.get(ids[k],0)
         if is_dict(node) && node.contains("R") { node["R"]=qmul(qaxis(1,twist*(k==2 ? 0.4 : 0.6)),node["R"]) }
      }
      ;; Strikes follow the look only part way up or down (34 degrees): a
      ;; body cannot punch at the sky, and melee hits do not need exact aim.
      ;; The guard stays at the chin (20 degrees) so it never covers the face.
      def f64 ps=bound(p,-0.6,0.6),pg=bound(p,-0.35,0.35)
      def dir=[sin(a)*cos(ps),sin(ps),-cos(a)*cos(ps)]
      def gdir=[sin(a)*cos(pg),sin(pg),-cos(a)*cos(pg)]
      def right=[cos(a),0.0,sin(a)]
      if jab>0.0 {
         def chain=body.bone_chain(pose,nodes,ids,binding["arm"],[1,2,3,j-1,j,j+1,j+2])
         mut target=[]
         mut pole=[side*cos(a),-1.0,side*sin(a)]
         if kind==2 {
            ;; Hook: the fist comes round from the side at shoulder height,
            ;; elbow up and out.
            def f64 sweep=1.0-e
            target=geo.vmad(geo.vmad(geo.vmad(chain[0][4],dir,0.20+0.24*e),right,-side*(0.10+0.34*sweep)),[0.0,1.0,0.0],0.04)
            pole=[side*cos(a)*1.0,0.35,side*sin(a)*1.0]
         } else {
            ;; Jab and cross start at the guard and drive straight out from
            ;; the shoulder at chin height, toward the crosshair, to an
            ;; almost locked arm. The elbow stays down and tucked.
            def line=geo.vunit(geo.vsub(_focus(chain[0][4],dir,right,side,0.05),chain[0][4]))
            def full=geo.vmad(chain[0][4],line,_arm(chain)*(kind==0 ? 0.95 : 0.98))
            def start=_guard(chain[0][4],gdir,right,-side,b.get("eye_pose",b.get("first_person",false)))
            target=geo.vmad(start,geo.vsub(full,start),e)
            pole=[side*cos(a)*0.45,-1.0,side*sin(a)*0.45]
         }
         _=body.bone_limb(pose,nodes,ids,chain,j,target,pole,e)
      }
      ;; The other fist guards the chin.
      def int g=j==5 ? 9 : 5
      def f64 gs=g==5 ? -1.0 : 1.0
      def gchain=body.bone_chain(pose,nodes,ids,binding["arm"],[1,2,3,g-1,g,g+1,g+2])
      def chin=_guard(gchain[0][4],gdir,right,-gs,b.get("eye_pose",b.get("first_person",false)))
      _=body.bone_limb(pose,nodes,ids,gchain,g,chin,[gs*cos(a)*0.45,-1.0,gs*sin(a)*0.45],0.85*_ease(guard))
      ;; Between punches the striking fist returns to its guard too.
      if jab<=0.0 {
         def jchain=body.bone_chain(pose,nodes,ids,binding["arm"],[1,2,3,j-1,j,j+1,j+2])
         ;; Winding up a heavy blow: the fist draws back past the shoulder
         ;; and out, elbow high, further the longer it is held.
         def f64 coil=_ease(bound(float(b.get("charge",0.0)),0.0,1.0))
         def guard_at=_guard(jchain[0][4],gdir,right,-side,b.get("eye_pose",b.get("first_person",false)))
         def drawn=geo.vmad(geo.vmad(geo.vmad(jchain[0][4],dir,-0.06),right,-side*0.32),[0.0,1.0,0.0],0.05)
         def hold=geo.vmad(guard_at,geo.vsub(drawn,guard_at),coil)
         def f64 rest=0.85*_ease(guard)
         _=body.bone_limb(pose,nodes,ids,jchain,j,hold,[side*cos(a)*(0.45+0.6*coil),-1.0+0.9*coil,side*sin(a)*(0.45+0.6*coil)],coil>rest ? coil : rest)
      }
   }
   ;; An equipped receiver already owns both hands. With hands free the
   ;; left wrist leads the line, easing out when the spring releases.
   def f64 weight=float(b.get("hook_weight",0.0))
   if weight<0.01 || b.get("armed",false) || !b.contains("anchor") || b.get("gliding",false) ||
   float(b["mantle"])>0.0 || b.get("swimming",false) || b.get("on_rope",false) { return }
   def ids=binding["ids"]
   def chain=body.bone_chain(pose,nodes,ids,binding["arm"],[1,2,3,4,5,6,7])
   def shoulder=chain[0][4]
   def line=geo.vunit(geo.vsub(b["anchor"],shoulder))
   def right=qrotate(pose.get(binding["arm"])["R"],[1.0,0.0,0.0])
   def target=geo.vmad(shoulder,line,0.50)
   def pole=geo.vadd(right,[0.0,-0.75,0.0])
   _=body.bone_limb(pose,nodes,ids,chain,5,target,pole,weight)
   if b.get("hook",false) {
      def fitted=body.bone_chain(pose,nodes,ids,binding["arm"],[1,2,3,4,5,6,7])
      b["line_start"]=fitted[0][6]
   }
}

;; Where a hanging rope meets height h: 0.2 m in front of the body (the
;; body hangs behind it), on the line from the top down past the hands.
;; ropes.draw uses the same point.
fn rope_point(dict b,f64 h) list {
   def f64 a=float(b["yaw"])*0.01745329252
   def at=b["anchor"]
   def f64 gx=float(b["x"])+0.2*sin(a),gz=float(b["z"])-0.2*cos(a),gy=float(b["y"])+1.95
   def f64 span=bound(float(at[1])-gy,0.05,1000.0)
   def f64 t=(float(at[1])-h)/span
   [float(at[0])+(gx-float(at[0]))*t,h,float(at[2])+(gz-float(at[2]))*t]
}

;; On a rope: both hands on it, one above the other. Climbing, each hand
;; grips while the body rises 0.3 m past it (fixed in the world), then lets
;; go and reaches above the other, so the hands go over each other. The legs
;; draw up with the shoes pinching the rope from either side.
fn rope(dict binding,dict pose,list nodes,dict b) {
   if !b.get("on_rope",false) || b.get("armed",false) || !b.contains("anchor") { return }
   def ids=binding["ids"],arm=binding["arm"]
   def f64 a=float(b["yaw"])*0.01745329252
   def f64 fx=sin(a),fz=-cos(a),rx=cos(a),rz=sin(a)
   def f64 y=float(b["y"]),phase=float(b.get("rope_phase",0.0))/0.6
   for k in [0,1] {
      def f64 side=k==0 ? 1.0 : -1.0
      def f64 v=phase+0.5*float(k)-float(int(phase+0.5*float(k)))
      ;; Grip: from 2.10 down to 1.80 above the body; reach: back up in an arc.
      def bool grip=v<0.5
      def f64 t=grip ? v/0.5 : (v-0.5)/0.5
      def f64 h=grip ? 2.10-0.30*t : 1.80+0.30*_ease(t)
      def f64 out=grip ? 0.0 : 0.07*sin(3.14159265359*t)
      def p=rope_point(b,y+h)
      def hand=[float(p[0])-fx*0.035+rx*side*(0.018+out),float(p[1]),float(p[2])-fz*0.035+rz*side*(0.018+out)]
      def int j=k==0 ? 9 : 5
      def limb=body.bone_chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
      _=body.bone_limb(pose,nodes,ids,limb,j,hand,[rx*side*0.9,-0.6,rz*side*0.9],1.0)
   }
   ;; Legs: knees up and forward, shoes meeting on the rope.
   for k in [0,1] {
      ;; (rx,rz) is the climber's right: the left leg (14) stays left.
      def f64 side=k==0 ? -1.0 : 1.0
      def int j=k==0 ? 14 : 18
      def p=rope_point(b,y+(k==0 ? 0.10 : 0.02))
      def foot=[float(p[0])+fx*(k==0 ? 0.05 : -0.05)+rx*side*0.04,float(p[1]),float(p[2])+fz*(k==0 ? 0.05 : -0.05)+rz*side*0.04]
      def chain=body.bone_chain(pose,nodes,ids,arm,[1,j,j+1,j+2])
      _=body.bone_limb(pose,nodes,ids,chain,j,foot,[fx+rx*side*0.4,0.3,fz+rz*side*0.4],1.0)
   }
}

;; On a zipline: both hands up on the handle under the cable, one ahead of
;; the other along it, knees drawn up a little and together, toes forward.
fn zipline(dict binding,dict pose,list nodes,dict b) {
   if !b.get("on_zip",false) || b.get("armed",false) { return }
   def list all=b.get("zip_list",[])
   def int i=int(b.get("zip_index",-1))
   if i<0 || i>=all.len { return }
   def c=all[i]
   def along=geo.vunit([float(c[3])-float(c[0]),float(c[4])-float(c[1]),float(c[5])-float(c[2])])
   def ids=binding["ids"],arm=binding["arm"]
   def f64 a=float(b["feet"])*0.01745329252
   def f64 fx=sin(a),fz=-cos(a),rx=cos(a),rz=sin(a)
   def grip=[float(b["x"]),float(b["y"])+1.85,float(b["z"])]
   for k in [0,1] {
      def f64 side=k==0 ? 1.0 : -1.0
      def int j=k==0 ? 9 : 5
      def hand=geo.vadd(geo.vmad(grip,along,0.06*side),[rx*side*0.03,0.0,rz*side*0.03])
      def limb=body.bone_chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
      _=body.bone_limb(pose,nodes,ids,limb,j,hand,[rx*side*0.9,-0.4,rz*side*0.9],1.0)
   }
   for k in [0,1] {
      def f64 side=k==0 ? -1.0 : 1.0
      def int j=k==0 ? 14 : 18
      def foot=[float(b["x"])+fx*0.28+rx*side*0.09,float(b["y"])+0.22,float(b["z"])+fz*0.28+rz*side*0.09]
      def chain=body.bone_chain(pose,nodes,ids,arm,[1,j,j+1,j+2])
      _=body.bone_limb(pose,nodes,ids,chain,j,foot,[fx,0.2,fz],1.0)
   }
}

;; On a ladder: hands on the rails, feet on the rungs, facing the wall.
;; Like the rope, each hand grips while the body rises 0.3 m past it and
;; then reaches up again; the feet step from rung to rung half a cycle
;; behind the opposite hand. Ladder faces come from the controller's list.
fn ladder(dict binding,dict pose,list nodes,dict b) {
   if !b.get("on_ladder",false) || b.get("armed",false) { return }
   def list all=b.get("ladder_list",[])
   def int i=int(b.get("ladder_index",-1))
   if i<0 || i>=all.len { return }
   def l=all[i]
   def ids=binding["ids"],arm=binding["arm"]
   def f64 nx=float(l[4]),nz=float(l[5]),cx=float(l[0]),cz=float(l[1])
   ;; Lateral axis along the rungs.
   def f64 rx= -nz,rz=nx
   def f64 y=float(b["y"]),phase=float(b.get("ladder_phase",0.0))/0.6
   ;; A pole (a 7th field) is held with the hands together and the knees
   ;; round it, not on two rails.
   def bool pole=l.len>6
   def f64 grip_w=pole ? 0.035 : 0.22,foot_w=pole ? 0.08 : 0.13
   for k in [0,1] {
      def f64 side=k==0 ? 1.0 : -1.0
      def f64 v=phase+0.5*float(k)-float(int(phase+0.5*float(k)))
      def bool grip=v<0.5
      def f64 t=grip ? v/0.5 : (v-0.5)/0.5
      def f64 h=grip ? 1.92-0.30*t : 1.62+0.30*_ease(t)
      def f64 out=grip ? 0.0 : 0.08*sin(3.14159265359*t)
      def hand=[cx+nx*(0.07+out)+rx*side*grip_w,y+h,cz+nz*(0.07+out)+rz*side*grip_w]
      ;; (rx,rz) is the climber's left (they face -n), as for the feet:
      ;; the left arm takes the +side rail. It used to be the right arm,
      ;; which crossed the hands over each other.
      def int j=k==0 ? 5 : 9
      def limb=body.bone_chain(pose,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
      _=body.bone_limb(pose,nodes,ids,limb,j,hand,[rx*side*0.9,-0.6,rz*side*0.9],1.0)
   }
   for k in [0,1] {
      def f64 side=k==0 ? 1.0 : -1.0
      ;; Opposite hand and foot move together.
      def f64 v=phase+0.5*float(1-k)-float(int(phase+0.5*float(1-k)))
      def bool plant=v<0.5
      def f64 t=plant ? v/0.5 : (v-0.5)/0.5
      ;; Rungs from 0.30 down to 0.0 over the body's feet: the hips ride
      ;; 0.78 m up and the leg reaches 0.82 m, so the old 0.10 to -0.20 range
      ;; stretched the planted leg out of reach and the solver flipped the
      ;; knee backwards (54 of 115 ladder frames in the pose matrix).
      def f64 h=plant ? 0.30-0.30*t : 0.0+0.30*_ease(t)
      def f64 out=plant ? 0.0 : 0.10*sin(3.14159265359*t)
      def int j=k==0 ? 14 : 18
      def foot=[cx+nx*(0.10+out)+rx*side*foot_w,y+h,cz+nz*(0.10+out)+rz*side*foot_w]
      def chain=body.bone_chain(pose,nodes,ids,arm,[1,j,j+1,j+2])
      _=body.bone_limb(pose,nodes,ids,chain,j,foot,[-nx+rx*side*0.2,0.4,-nz+rz*side*0.2],1.0)
   }
}

fn scramble(dict binding,dict pose,list nodes,dict b) {
   "Run up the wall ahead: shoes push in turn, hands climb over each other."
   def f64 w=float(b.get("scramble",0.0))
   if w<0.02 || float(b["mantle"])>0.0 || b["ground"] || !b.contains("wall_x") { return }
   def ids=binding["ids"],arm=binding["arm"]
   def f64 nx=float(b["wall_x"]),nz=float(b["wall_z"]),x=float(b["x"]),z=float(b["z"])
   def f64 beat=float(b.get("scramble_time",0.0))*2.7
   def f64 gap=float(b.get("wall_gap",0.18))
   for k in [0,1] {
      def f64 side=k==0 ? 1.0 : -1.0,at=beat+0.5*float(k),v=at-float(int(at))
      def bool push=v<0.58
      def f64 t=push ? v/0.58 : (v-0.58)/0.42,wave=push ? 0.0 : sin(3.14159265359*t),arc=wave*wave
      def int j=k==0 ? 14 : 18
      def chain=body.bone_chain(pose,nodes,ids,arm,[1,j,j+1,j+2])
      def f64 low=push ? 0.38+0.34*_ease(t) : 0.72-0.34*_ease(t),off=0.11-gap
      ;; (nz,-nx) is the climber's right; k 0 is the left leg (14), so it
      ;; goes to -side. It used to cross the shoes over each other.
      def f64 lat= -side
      def foot=[x+nx*(off+0.20*arc)+nz*lat*0.10,float(chain[0][1][1])-low,z+nz*(off+0.20*arc)-nx*lat*0.10]
      def r=body.bone_limb(pose,nodes,ids,chain,j,foot,[-nx+nz*lat*0.35,0.5,-nz-nx*lat*0.35],w)
      if binding.contains("flat") {
         _=body.bone_turn(pose,ids[j+2],qmul(pose.get(arm)["R"],qmul(qaxis(0,push ? -58.0+34.0*_ease(t) : -24.0-34.0*_ease(t)),binding["flat"][k])),r,w)
      }
      ;; The hand opposite the pushing shoe reaches.
      if b.get("armed",false) { continue }
      def int a=k==0 ? 9 : 5
      def f64 across=side
      def limb=body.bone_chain(pose,nodes,ids,arm,[1,2,3,a-1,a,a+1,a+2])
      ;; Palms go up the face above the head, shoulder width apart. The
      ;; height comes from the body, not the posed shoulder: reading the
      ;; posed joint fed each frame's reach into the next and shook.
      def f64 rise=push ? 0.62-0.30*_ease(t) : 0.32+0.30*_ease(t)
      def f64 shoulder=float(b["y"])+1.27
      ;; The wrist sits a palm's thickness off the face (4.5 cm) while the
      ;; hand is planted, and lifts off to swing past the other one.
      def hand=[x+nx*(0.06*arc+0.045-gap)+nz*across*0.17,shoulder+rise,z+nz*(0.06*arc+0.045-gap)-nx*across*0.17]
      ;; Elbows out to the side and down, never flipping across the chest.
      def forearm=body.bone_limb(pose,nodes,ids,limb,a,hand,[nx*0.35+nz*across,-0.9,nz*0.35-nx*across],w)
      ;; Palm flat on the wall: fingers up and leaning in, the index toward
      ;; the body's middle. Hand-local vectors as in riggait._grip_arm.
      def f64 hs=a==9 ? 1.0 : -1.0
      def pl=[-hs*0.082,-0.081,0.067],el=[hs*0.038,-0.008,0.052]
      def pw=geo.vunit([-nx*0.26,0.966,-nz*0.26])
      ;; Facing the wall, right = facing x up = (-n) x y.
      def ww=[-hs*nz,0.0,hs*nx]
      def q1=qbetween(geo.vunit(pl),pw)
      def src=geo.vunit(geo.vcross(pw,qrotate(q1,el)))
      def dst=geo.vunit(geo.vcross(pw,ww))
      def twist=geo.vdot(src,dst)< -0.999999 ? [float(pw[0]),float(pw[1]),float(pw[2]),0.0] : qbetween(src,dst)
      _=body.bone_turn(pose,ids[a+2],qmul(twist,q1),forearm,w)
   }
}
