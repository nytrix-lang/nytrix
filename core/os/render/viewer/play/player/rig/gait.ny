;; Native armature pose, Reach / Step cycle and support-sole grounding.
;; Joint local axes use the common glTF bind basis. This is equivalent to
;; conjugating the Blender bone-local rotations by their bind orientations.
module core.os.render.viewer.play.player.rig.gait(rest_rotation,pose_rotation,player_pose,aim_angles,player_binding,world_pose,ground_height,sole_vertices,rotation_keys,hips_keys)
use core
use core.str as str
use core.os.render.viewer.play.player.rig.tumble as tumble
use core.math.parse.3d.gltf.animation as anim
use core.math (sin,cos,sqrt,acos,abs,exp,atan2)
use core.os.render.viewer.play.player.rig.geometry as geo
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qnorm,qslerp,qaxis,qrotate,qinverse,qbetween,bound)
use core.os.render.viewer.play.player.locomotion as body
use core.os.render.viewer.play.player.layers as layers
use core.os.render.viewer.play.player.motion_graph as graph
use core.os (file_read)
use core.os.render.viewer.play.player.trigger as finger
use core.os.render.viewer.play.player.traversal as moves
use core.os.render.viewer.play.player.rig.carry as carry
use core.os.render.viewer.play.player.rig.secondary as secondary
use core.os.render.viewer.play.player.rig.hinge as hinge
use core.math.physics.grasp as grasp
use core.common as cmn

fn rest_rotation(int j) list {
   if j==5 || j==9 { return qaxis(2,j==5 ? -62.0 : 62.0) }
   if j==6 || j==10 { return qaxis(1,j==6 ? -14.0 : 14.0) }
   if j==14 || j==18 { return qaxis(2,j==14 ? 3.0 : -3.0) }
   if j==16 || j==20 { return qaxis(2,j==16 ? -3.0 : 3.0) }
   [0.0,0.0,0.0,1.0]
}

;; The authored automatic Bezier handles flatten extrema and endpoints.
;; With uniformly spaced keys and a monotonic middle key, continuous
;; acceleration gives a slope 1.5 times the mean of the adjacent secants.
;; Evaluate quaternion components separately before normalization, as the
;; source animation did, rather than interpolating the angle directly.
fn _phase(f64 t,list keys) f64 {
   def f64 x=bound(t,0.0,float(keys.len-1))
   def int i=min(keys.len-2,int(x))
   def f64 u=x-float(i)
   def f64 a=keys[i]
   def f64 b=keys[i+1]
   ;; Monotonic cubic, flattening the peak/trough handles.
   mut f64 m0=0.0
   mut f64 m1=0.0
   if i>0 {
      def f64 before=a-float(keys[i-1])
      def f64 after=b-a
      if before*after>0.0 { m0=0.75*(before+after) }
   }
   if i+2<keys.len {
      def f64 before=b-a
      def f64 after=float(keys[i+2])-b
      if before*after>0.0 { m1=0.75*(before+after) }
   }
   def f64 u2=u*u
   def f64 u3=u2*u
   (2.0*u3-3.0*u2+1.0)*a+(u3-2.0*u2+u)*m0+(-2.0*u3+3.0*u2)*b+(u3-u2)*m1
}

fn _key_rotation(int axis,f64 degrees,f64 t,list phases) list {
   mut list sin_keys=[]
   mut list cos_keys=[]
   for phase in phases {
      def f64 half=degrees*float(phase)*0.008726646259971648
      sin_keys=sin_keys.append(sin(half))
      cos_keys=cos_keys.append(cos(half))
   }
   def f64 s=_phase(t,sin_keys)
   def f64 c=_phase(t,cos_keys)
   qnorm([axis==0 ? s : 0.0,axis==1 ? s : 0.0,axis==2 ? s : 0.0,c])
}

fn pose_rotation(int j,bool step,f64 t) list {
   def r=rest_rotation(j)
   if step {
      def f64 s=(j==5 || j==14 || j==15) ? 1.0 : -1.0
      def list stride=[0.0,1.0,0.0,-1.0,0.0]
      if j==5 || j==9 { return qmul(r,_key_rotation(0,-17.0*s,t*2.0,stride)) }
      if j==14 || j==18 { return qmul(r,_key_rotation(0,24.0*s,t*2.0,stride)) }
      if j==15 || j==19 {
         def list knee=j==15 ? [0.0,1.0,0.0,0.0,0.0] : [0.0,0.0,0.0,1.0,0.0]
         return qmul(r,_key_rotation(0,-26.0,t*2.0,knee))
      }
      return r
   }
   if j==5 || j==6 {
      def f64 a=sin(1.5707963267948966*bound(t,0.0,2.0))
      def f64 b=sin(1.5707963267948966*bound(t-2.0,0.0,2.0))
      def f64 first=a*a
      def f64 second=b*b
      if j==5 {
         return qmul(qmul(qaxis(1,9.0*first-12.0*second),qaxis(0,-75.0*first-45.0*second)),r)
      }
      return qmul(qaxis(0,-22.0*first-51.0*second),r)
   }
   def list phases=[0.0,1.0,0.0,-0.65,0.0]
   if j==3 { return _key_rotation(1,8.0,t,phases) }
   if j==13 { return _key_rotation(1,16.0,t,phases) }
   r
}

fn _active(int j,bool step) bool {
   if step { return j==5 || j==9 || j==14 || j==15 || j==18 || j==19 }
   j==3 || j==5 || j==6 || j==13
}

fn rotation_keys(bool step,int j) list {
   def int frames=step ? 60 : 120
   if !_active(j,step) { return [rest_rotation(j),rest_rotation(j)] }
   mut list out=[]
   for i in range(frames+1) { out=out.append(qnorm(pose_rotation(j,step,float(i)/30.0))) }
   out
}

fn _sample_joint_rotation(int j,bool step,f64 t) list {
   ;; Interpolate the actual 30 Hz quaternion keys, as a glTF LINEAR sampler.
   if !_active(j,step) { return rest_rotation(j) }
   def int max_key=step ? 60 : 120
   def f64 frame=bound(t*30.0,0.0,float(max_key))
   def int first=int(frame)
   def int next=min(first+1,max_key)
   qslerp(pose_rotation(j,step,float(first)/30.0),pose_rotation(j,step,float(next)/30.0),frame-float(first))
}

fn world_pose(list piv,list parents,bool animated,bool step,f64 t,f64 hip_y=0.0) list {
   mut list positions=[]
   mut list rotations=[]
   for j in range(piv.len) {
      def int parent=parents[j]
      def r=animated ? _sample_joint_rotation(j,step,t) : rest_rotation(j)
      mut list local=parent<0 ? piv[j] : vec.vsub(piv[j],piv[parent])
      if j==1 { local=vec.vadd(local,[0.0,hip_y,0.0]) }
      if parent<0 {
         positions=positions.append(local)
         rotations=rotations.append(r)
      } else {
         positions=positions.append(vec.vadd(positions[parent],qrotate(rotations[parent],local)))
         rotations=rotations.append(qmul(rotations[parent],r))
      }
   }
   [positions,rotations]
}

fn sole_vertices(list parts) list {
   mut list soles=[]
   for part in parts {
      ;; Include every geometry section on these bones, including sockets.
      def int j=part["joint"]
      if j==16 || j==17 || j==20 || j==21 {
         soles=soles.append([j,part["positions"]])
      }
   }
   soles
}

fn ground_height(list sole,list piv,list world) f64 {
   mut f64 lowest=100.0
   def positions=world[0]
   def rotations=world[1]
   for part in sole {
      def int j=part[0]
      def q=rotations[j]
      def f64 y=positions[j][1]
      ;; Only Y of the rotated vertex is needed. Avoid allocating vectors
      ;; in the 120 Hz support-sole scan.
      def f64 rx=2.0*(float(q[0])*float(q[1])+float(q[2])*float(q[3]))
      def f64 ry=1.0-2.0*(float(q[0])*float(q[0])+float(q[2])*float(q[2]))
      def f64 rz=2.0*(float(q[1])*float(q[2])-float(q[0])*float(q[3]))
      def p=piv[j]
      for v in part[1] {
         def f64 h=y+rx*(float(v[0])-float(p[0]))+ry*(float(v[1])-float(p[1]))+rz*(float(v[2])-float(p[2]))
         if h<lowest { lowest=h }
      }
   }
   lowest
}

fn hips_keys(list parts,bool step) list {
   def piv=geo.joint_pivots()
   def parents=geo.joint_parents()
   ;; Reach animates the chest, arm and head only. Neither foot has an
   ;; animated ancestor, so its support height is constant for all 481 samples.
   if !step { return [piv[1],piv[1]] }
   def soles=sole_vertices(parts)
   def f64 rest=ground_height(soles,piv,world_pose(piv,parents,false,step,0.0))
   def int frames=240
   mut list keys=[]
   mut f64 amplitude=0.0
   for i in range(frames+1) {
      def world=world_pose(piv,parents,true,step,float(i)/120.0)
      def f64 correction=rest-ground_height(soles,piv,world)
      if abs(correction)>amplitude { amplitude=abs(correction) }
      keys=keys.append([0.0,float(piv[1][1])+correction,0.0])
   }
   if amplitude<0.00001 { return [piv[1],piv[1]] }
   keys
}

;; Resolve composed node indices once. Do not animate an unrelated imported
;; skin merely because it has the same number of bones.
fn _same_name(str value,str expected) bool {
   ;; Worker-decoded names can have a different string identity.
   value.len==expected.len && str.startswith(value,expected)
}

;; The bind pose already has curved fingers. Flatten each phalanx in
;; the planted wrist frame once, preserving bone lengths and thumb spread.
;; Local +Z points along the floor, with the wrist 45 mm above it.
fn _plant_hand(dict h,list nodes,f64 side) list {
   def forward=vec.vunit([0.0,-0.17,1.0])
   def align=qbetween(h["middle"],forward)
   def span=qrotate(align,vec.vsub(h["knuckles"][0],h["knuckles"][1]))
   def across=vec.vunit(vec.vsub(span,vec.vscale(forward,vec.vdot(span,forward))))
   def wrist=qmul(qbetween(across,[side,0.0,0.0]),align)
   mut list joints=[]
   def ids=h["ids"]
   for i in range(int(h["digits"])) {
      mut list parent=wrist
      mut f64 y=0.045
      for k in range(3) {
         def int index=3*i+k
         def n=nodes[ids[index]]
         y+=float(qrotate(parent,n["translation"])[1])
         def local=grasp.resting(n)
         if k==2 { joints=joints.append(local) continue }
         def next=qmul(parent,local)
         def ray=qrotate(next,nodes[ids[index+1]]["translation"])
         def f64 len=sqrt(vec.vdot(ray,ray))
         def f64 dy=bound(((k==0 ? 0.024 : 0.022)-y)/max(0.001,len),-0.65,0.65)
         def f64 spread=side*(i==0 ? (k==0 ? 0.76 : 0.53) : (2.4-float(i))*0.095)
         def f64 flat=sqrt(1.0-dy*dy)
         def dir=[sin(spread)*flat,dy,cos(spread)*flat]
         def solved=qnorm(qmul(qbetween(ray,dir),next))
         joints=joints.append(qmul(qinverse(parent),solved))
         parent=solved
      }
   }
   [wrist,joints]
}

fn player_binding(dict doc) dict {
   def list nodes=doc.get("nodes",[])
   def names=geo.joint_names()
   def dict binding=dict(2)
   def skins=doc.get("skins",[])
   for idx in range(skins.len) {
      def skin=skins[idx]
      def list ids=skin.get("joints",[])
      if ids.len<names.len { continue }
      mut bool matches=true
      for j in range(names.len) {
         if !_same_name(nodes.get(ids[j],{}).get("name",""),names[j]) { matches=false break }
      }
      if !matches { continue }
      for i in range(nodes.len) {
         def node=nodes[i]
         if int(node.get("children",[]).get(0,-1))==int(ids[0]) && node.get("extras",{}).get("playerRig",false) {
            binding["skin"]=idx
            binding["arm"]=i
            ;; Finger joints follow the body joints. The locomotion layers
            ;; only see the body; `_fingers` poses the rest.
            mut list body_ids=[]
            for j in range(names.len) { body_ids=body_ids.append(int(ids[j])) }
            binding["ids"]=body_ids
            ;; Measure the standing eye from this model's actual head chain.
            ;; The eye lies 55 mm above and 60 mm in front of Head unless
            ;; the model says where its lens is.
            def eye_local=nodes[ids[13]].get("extras",{}).get("eye",[0.0,0.055,0.060])
            def rest={}
            rest[i]={"T":[0.0,0.0,0.0],"R":[0.0,0.0,0.0,1.0]}
            for joint in body_ids { rest[int(joint)]={"R":nodes[int(joint)].get("rotation",[0.0,0.0,0.0,1.0])} }
            def head=body.bone_chain(rest,nodes,body_ids,i,[1,2,3,12,13])
            def eye=vec.vadd(head[0][4],qrotate(head[1][4],eye_local))
            binding["eye_local"]=eye_local
            binding["eye_height"]=float(eye[1])-0.18
            binding["hip_height"]=float(head[0][0][1])-0.18
            for side in [["fingers_left",7],["fingers_right",11]] {
               def joint=nodes[ids[int(side[1])]]
               def axis=vec.vunit(qrotate(qinverse(joint.get("rotation",[0.0,0.0,0.0,1.0])),joint["translation"]))
               binding[int(side[1])==7 ? "wrist_left" : "wrist_right"]=axis
               def h=grasp.hand(nodes,int(ids[int(side[1])]))
               if h.len>0 {
                  def plant=_plant_hand(h,nodes,int(side[1])==7 ? -1.0 : 1.0)
                  binding[side[0]]={"ids":h["ids"],"centre":h["centre"],"palm":h["palm"],"edge":h["edge"],"along":h["along"],"rest":grasp.relaxed(h),"fist":grasp.relaxed(h,2.5),"flat":grasp.relaxed(h,0.35),"plant":plant[1],"down":plant[0],"hook":grasp.relaxed(h,1.9)}
                  grasp.release(h)
               }
            }
            def clips=dict(12)
            def animations=doc.get("animations",[])
            for k in range(animations.len) {
               def clip=animations[k]
               if !clip.get("extras",{}).contains("source") { continue }
               def name=clip.get("name","")
               for action in ["Idle","Walk","Run","Backpedal","Takeoff","Airborne","Land","Walk land","Run land"] {
                  if _same_name(name,action) || _same_name(name,"motion / "+action) { clips[action]=k }
               }
            }
            if clips.len==9 {
               binding["clips"]=clips
               binding["left"]=_arm_basis(nodes,ids,5,1.0)
               binding["right"]=_arm_basis(nodes,ids,9,-1.0)
            }
            break
         }
      }
   }
   binding
}

;; Planar two-link IK in the shoulder's pitch plane. Both returned angles
;; are degrees. Clamp to a reachable triangle before evaluating acos.
fn aim_angles(f64 upper,f64 lower,f64 reach) list {
   if upper<=0.0 || lower<=0.0 { return [0.0,0.0] }
   def f64 d=bound(reach,abs(upper-lower)+0.000001,upper+lower)
   def f64 a=(upper*upper+d*d-lower*lower)/(2.0*upper*d)
   def f64 b=(d*d-upper*upper-lower*lower)/(2.0*upper*lower)
   [57.29577951308232*acos(bound(a,-1.0,1.0)),57.29577951308232*acos(bound(b,-1.0,1.0))]
}

;; Turn the two measured bind segments into a common horizontal basis.
;; This also handles the controller's bent elbows in its relaxed bind pose.
fn _align_arm(list segment,f64 side) list {
   def d=vec.vunit(segment)
   qnorm([0.0,side*float(d[2]),-side*float(d[1]),1.0+side*float(d[0])])
}

fn _arm_basis(list nodes,list ids,int j,f64 side) list {
   def a=nodes[ids[j+1]]["translation"]
   def b=nodes[ids[j+2]]["translation"]
   def q=_align_arm(a,side)
   [sqrt(vec.vdot(a,a)),sqrt(vec.vdot(b,b)),q,[-q[0],-q[1],-q[2],q[3]],_align_arm(b,side)]
}

fn _player_clip(dict binding,dict data,str name,f64 t,bool phase=false) dict {
   def int idx=binding["clips"][name]
   def f64 duration=float(anim.gltf_animation_info(data,idx)["duration"])
   mut f64 time=t
   if phase { time=t*duration }
   elif name=="Idle" || name=="Airborne" {
      time=t-duration*float(int(t/duration))
   } else { time=bound(t,0.0,duration-0.0001) }
   def sample=anim.gltf_sample_animation(data,idx,time,false)
   return sample
}

;; Name the clip in play. The pose eases whenever this changes.
fn _action(dict b) str {
   def f64 heading=float(b["feet"])*0.017453292519943295
   def f64 vx=float(b["vx"]),vz=float(b["vz"])
   layers.base(b,vx*sin(heading)-vz*cos(heading),vx*vx+vz*vz)
}

;; Relaxed stance, sampled once. Airborne arms, landings and climbs fade
;; toward it instead of holding the raised hands of the jump clip.
fn _calm(dict binding,dict data) dict {
   if binding.contains("calm") { return binding["calm"] }
   def clip=_player_clip(binding,data,"Idle",0.0)
   def pose=dict(32)
   for id in binding["ids"] {
      def key=clip.get(int(id))
      if !is_dict(key) { continue }
      def rec={"R":key["R"].clone()}
      if key.contains("T") { rec["T"]=key["T"].clone() }
      pose[int(id)]=rec
   }
   binding["calm"]=pose
   body.stance(binding,data["gltf"]["nodes"])
   pose
}

fn _mix(list ids,dict a,dict b,f64 t) dict {
   def pose=dict(32)
   for joint in ids {
      def int id=int(joint)
      def key=a.get(id),other=b.get(id)
      if !is_dict(key) { continue }
      if !is_dict(other) || !key.contains("R") { pose[id]=key continue }
      def rec={"R":qslerp(key["R"],other["R"],t)}
      if key.contains("T") && other.contains("T") {
         rec["T"]=vec.vmad(key["T"],vec.vsub(other["T"],key["T"]),t)
      }
      pose[id]=rec
   }
   pose
}

fn _slide_hip() list { qmul(qaxis(1,-16.0),qmul(qaxis(0,-34.0),qaxis(2,-9.0))) }

;; Aim the slide legs along the floor, whatever the lean of the pelvis.
fn _slide_leg(dict binding,int j) list {
   if !binding.contains("slide_legs") {
      def made=dict(8)
      def back=qinverse(_slide_hip())
      def list left=qbetween([0.0,-1.0,0.0],qrotate(back,vec.vunit([0.10,0.03,1.0])))
      def list right=qbetween([0.0,-1.0,0.0],qrotate(back,vec.vunit([-0.62,-0.10,0.78])))
      made[14]=left made[18]=right
      made[15]=qbetween([0.0,-1.0,0.0],qrotate(qinverse(qmul(_slide_hip(),left)),vec.vunit([0.03,-0.07,1.0])))
      made[19]=qbetween([0.0,-1.0,0.0],qrotate(qinverse(qmul(_slide_hip(),right)),vec.vunit([0.88,-0.05,-0.12])))
      binding["slide_legs"]=made
   }
   def dict legs=binding["slide_legs"]
   legs.get(j)
}

fn _ease(f64 x) f64 { def f64 t=bound(x,0.0,1.0) t*t*(3.0-2.0*t) }

;; Curl fast, stay round, then open early enough to land on the feet.
fn _tuck(f64 roll) f64 { roll<=0.0 ? 0.0 : _ease(roll/0.22)*(1.0-_ease((roll-0.70)/0.30)) }

fn _motion(dict binding,dict data,dict b,str action) dict {
   def bool back=action=="back"
   def bool run=action=="run" || (action=="land" && float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"])>11.56)
   def f64 air=float(b["air"]),land=float(b["landing"]),climb=float(b["mantle"])
   if climb>0.0 || float(b.get("swim",0.0))>0.35 { return _calm(binding,data) }
   if air>0.0 {
      if !b["launched"] || air>=0.24 { return _player_clip(binding,data,"Airborne",air) }
      def takeoff=_player_clip(binding,data,"Takeoff",0.15+air)
      ;; Cut to the next clip, the chest and both arms jumped 8 cm mid-air.
      return air<0.10 ? takeoff : _mix(binding["ids"],takeoff,_player_clip(binding,data,"Airborne",air),_ease((air-0.10)/0.14))
   }
   if land<0.46 {
      ;; The clips crouch as if from a tall drop. Scale that by the speed
      ;; at touchdown, and rise out of it into the current gait.
      def bool walking=float(b["stride"])>0.35
      def f64 force=bound((float(b.get("touchdown",5.0))-3.4)/6.0,0.0,1.0)
      def hit=_player_clip(binding,data,run ? "Run land" : (walking ? "Walk land" : "Land"),land)
      def after=walking ? _player_clip(binding,data,back ? "Backpedal" : (run ? "Run" : "Walk"),float(b["phase"]),true) : _calm(binding,data)
      return _mix(binding["ids"],after,hit,(walking ? 0.26+0.52*force : 0.30+0.70*force)*(1.0-_ease((land-0.12)/0.34)))
   }
   if float(b["stride"])<0.045 { return _player_clip(binding,data,"Idle",float(b["clock"])) }
   return _player_clip(binding,data,back ? "Backpedal" : (run ? "Run" : "Walk"),float(b["phase"]),true)
}

fn _torso_yaw(f64 delta) f64 {
   def f64 wrapped=delta-360.0*float(int(delta/360.0))
   bound(wrapped>180.0 ? wrapped-360.0 : wrapped< -180.0 ? wrapped+360.0 : wrapped,-62.0,62.0)
}

;; Solve the two rigid links in world space. Keep the elbow below and
;; outside the sightline. Limit extension instead of stretching the skin.
fn _arm_frame(dict pose,list nodes,list ids,int arm,int j) list {
   mut list base=pose.get(arm)["T"],parent=pose.get(arm)["R"]
   for k in [1,2,3,j-1,j] {
      def rec=pose.get(ids[k])
      base=vec.vadd(base,qrotate(parent,rec.get("T",nodes[ids[k]]["translation"])))
      if k!=j { parent=qmul(parent,rec["R"]) }
   }
   def a=nodes[ids[j+1]]["translation"],c=nodes[ids[j+2]]["translation"]
   def f64 upper=sqrt(vec.vdot(a,a)),lower=sqrt(vec.vdot(c,c))
   def hand=nodes[ids[j+2]]
   [base,parent,a,c,upper,lower,hand.contains("rotation") ? hand["rotation"] : [0.0,0.0,0.0,1.0]]
}

mut bool _place_read=false
mut bool _place_on=true

;; Where the weapon sits is free while it is not in the sights: try nearby
;; spots in the view's right, up and forward axes, turn each to point at
;; what the crosshair is on, and keep the one the arms hold best. Scored
;; on each hand's reach from its shoulder (never past 97% of the arm, best
;; near 82%, not cramped under 50%), on staying below and right of the
;; crosshair at the hip, and on a small pull back to the authored spot.
;; The choice eases in and fades out as the sights come up.
;; Default off: across suite runs it cost the rifle's trigger wrist more
;; when looking down (relay_floor 0 -> 26..36 flagged frames) than it saved
;; walking (relay_walk 12 -> 0). NY_GUN_PLACE=1 turns it on.
fn _place_receiver(dict b,list frames,f64 dt) {
   if !_place_read { _place_read=true _place_on=cmn.env_truthy("NY_GUN_PLACE") }
   def axes=b["grip"],c=b.get("contacts",[])
   if !_place_on || c.len<12 || frames.len<2 { return }
   def f64 aim=bound(float(b.get("aim",0.0)),0.0,1.0)
   ;; Looking down the search fights the rifle's trigger wrist (suite:
   ;; relay_floor 0 -> 35 flagged frames), so it fades out past 15 degrees.
   def f64 down=bound((-float(b.get("pitch",0.0))-15.0)/20.0,0.0,1.0)
   def f64 free=(1.0-aim)*(1.0-bound(float(b.get("lower",0.0)),0.0,1.0))*(1.0-down)
   def f64 a=float(b["yaw"])*0.017453292519943295,pt=float(b["pitch"])*0.017453292519943295
   def vf=[sin(a)*cos(pt),sin(pt),-cos(a)*cos(pt)]
   def vr=[cos(a),0.0,sin(a)]
   def vu=vec.vcross(vr,vf)
   def eye=b.get("head_eye",[]).len==3 ? b["head_eye"] : vec.vadd(axes[0],vec.vscale(vf,-0.45))
   def goal=vec.vadd(eye,vec.vscale(vf,12.0))
   def p0=axes[0]
   mut list best=[0.0,0.0,0.0]
   mut f64 low_cost=1.0e9
   if free>0.02 {
      for dx in [-0.05,0.0,0.05] { for dy in [-0.10,-0.05,0.0,0.04] { for dz in [-0.12,-0.06,0.0,0.06] {
               def off=vec.vadd(vec.vadd(vec.vscale(vr,dx),vec.vscale(vu,dy)),vec.vscale(vf,dz))
               def p=vec.vadd(p0,off)
               def turn=qbetween(axes[3],vec.vunit(vec.vsub(goal,p)))
               def r=qrotate(turn,axes[1]),u=qrotate(turn,axes[2]),f=qrotate(turn,axes[3])
               mut f64 cost=2.0*vec.vdot(off,off)
               for i in [0,1] {
                  def k=i*6,frame=frames[i]
                  def t=vec.vadd(p,vec.vadd(vec.vscale(r,c[k]),vec.vmad(vec.vscale(u,c[k+1]),f,c[k+2])))
                  def f64 reach=float(frame[4])+float(frame[5])
                  def f64 d=sqrt(vec.vdot(vec.vsub(t,frame[0]),vec.vsub(t,frame[0])))/reach
                  if d>0.97 { cost+=40.0*(d-0.97) }
                  if d<0.50 { cost+=8.0*(0.50-d) }
                  cost+=3.0*(d-0.82)*(d-0.82)
               }
               def rel=vec.vsub(p,eye)
               def f64 h=vec.vdot(rel,vu),side=vec.vdot(rel,vr)
               if h> -0.14 { cost+=30.0*(h+0.14)*(h+0.14) }
               if side<0.05 { cost+=20.0*(0.05-side)*(0.05-side) }
               if cost<low_cost { low_cost=cost best=off }
            } } }
   }
   def last=b.get("place_off",[0.0,0.0,0.0])
   def f64 ease=1.0-exp(-8.0*bound(dt,0.0,0.1))
   def want=vec.vscale(best,free)
   def now=vec.vadd(last,vec.vscale(vec.vsub(want,last),ease))
   b["place_off"]=now
   if vec.vdot(now,now)<0.0000001 { return }
   def p=vec.vadd(p0,now)
   def turn=qbetween(axes[3],vec.vunit(vec.vsub(goal,p)))
   axes[0]=p axes[1]=qrotate(turn,axes[1]) axes[2]=qrotate(turn,axes[2]) axes[3]=qrotate(turn,axes[3])
}

fn _eye_weight(dict b) f64 {
   b.get("eye_pose",b.get("first_person",false)) ? 1.0-bound(float(b.get("fly_w",0.0)),0.0,1.0) : 0.0
}

;; Intersect both reach spheres along the sight line. Retract the whole
;; receiver so the sight stays centered and neither wrist leaves its socket.
fn _fit_receiver(dict b,list frames) {
   def axes=b["grip"],c=b.get("contacts",[])
   if c.len<12 { return }
   def f=axes[3]
   ;; Moving a sword back along its blade can drag both wrists into
   ;; the ribs. It has no sight line, so fit it directly to both arms.
   def int slot=int(b.get("slot",-1))
   def bool sword=slot==4
   ;; Reserve bend at the support arm on long handguards in chase view.
   ;; Bring the complete hold inward so neither hand slides along the gun.
   def f64 reserve=(slot==2 || slot==3 || slot==5) ? 0.052*(1.0-_eye_weight(b)) : 0.0
   mut f64 retreat=0.0
   ;; Seen from outside, seat the stock ahead of the shoulder. The grip sat
   ;; 28 cm from the joint, too close for the firing wrist to stay straight.
   ;; Aiming it goes further out and 5 cm down: on the lens line the firing
   ;; wrist folded to 65 degrees under the chin.
   if !sword && int(b["tool"])!=0 {
      def f64 outside=1.0-_eye_weight(b),sighted=outside*bound(float(b.get("aim",0.0)),0.0,1.0)
      axes[0]=vec.vmad(vec.vmad(vec.vmad(axes[0],f,0.04*(outside+sighted)),axes[1],0.02*sighted),axes[2],-0.05*sighted)
   }
   for i in [0,1] {
      if sword { break }
      def k=i*6,frame=frames[i]
      def delta=vec.vadd(vec.vsub(axes[0],frame[0]),vec.vadd(vec.vscale(axes[1],c[k]),vec.vmad(vec.vscale(axes[2],c[k+1]),f,c[k+2])))
      def f64 reach=float(frame[4])+float(frame[5])-0.004-(i==0 ? reserve : 0.0)
      def f64 along=vec.vdot(delta,f)
      def f64 span=reach*reach-vec.vdot(delta,delta)+along*along
      if along>0.0 {
         mut f64 correction=along-sqrt(span>0.0 ? span : 0.0)
         ;; A hand on its way to the pouch does not pull the weapon back.
         if i==0 { correction*=float(b.get("support_fit",1.0)) }
         if correction>retreat { retreat=correction }
      }
   }
   ;; Folded away it is not on that line, and near full stretch the way back
   ;; along it grows without bound: draw it straight to the shoulder below.
   ;; Carried across the chest at a sprint it is not on the sight line either:
   ;; every stride pumped a rifle 25 cm back along its own barrel.
   def f64 across=int(b["tool"])==0 ? 0.0 : _ease(float(b.get("dash",0.0)))*(1.0-bound(float(b.get("aim",0.0)),0.0,1.0))
   def f64 tucked=_ease(float(b.get("folded",0.0)))
   def f64 folded=sword ? 0.0 : (tucked>across ? tucked : across)
   retreat*=1.0-folded
   if retreat>0.0 { axes[0]=vec.vsub(axes[0],vec.vscale(f,bound(retreat,0.0,0.25))) }
   ;; Seen from outside, the sight line need not stay on the lens axis. A
   ;; receiver still past either reach sphere (steep pitch, full lean) is
   ;; drawn straight toward that shoulder, up to 0.3 m in all, so the
   ;; hands stay on it instead of falling short.
   ;; First person keeps the lens axis: 3 cm of pull at most. Looking up
   ;; past 45 degrees the retreat alone left the hands 2-10 cm short, so
   ;; there, from the hip, the pull grows to the full 0.3 m. Level and
   ;; down it stays small (pulling there bent the floor-view wrists).
   mut f64 cap=0.3
   if !sword && b.get("eye_pose",b.get("first_person",false)) {
      def f64 up=bound((float(b.get("pitch",0.0))-15.0)/30.0,0.0,1.0)
      def f64 loose=up*(1.0-bound(float(b.get("aim",0.0)),0.0,1.0))
      cap+=(0.03+0.27*(folded>loose ? folded : loose)-cap)*_eye_weight(b)
   }
   ;; Leaning away stretches the rear arm straight across the chest and its
   ;; wrist folds. Carry the hilt toward that shoulder before it does.
   if sword && _eye_weight(b)<1.0 {
      def frame=frames[0]
      def toward=vec.vunit(vec.vsub(frame[0],frames[1][0]))
      for pass in range(3) {
         def delta=vec.vsub(vec.vadd(axes[0],vec.vadd(vec.vscale(axes[1],c[0]),vec.vmad(vec.vscale(axes[2],c[1]),f,c[2]))),frame[0])
         def f64 tight=bound((sqrt(vec.vdot(delta,delta))/(float(frame[4])+float(frame[5]))-0.88)/0.12,0.0,1.0)
         axes[0]=vec.vmad(axes[0],toward,0.06*tight*(1.0-_eye_weight(b)))
      }
   }
   _draw_in(b,frames,reserve,cap)
}

;; Bring a tool back inside both reach spheres. Clearing the torso of a body
;; that leans back in a slide pushed the hilt 10 cm out of the firing hand.
fn _draw_in(dict b,list frames,f64 reserve,f64 cap) {
   def axes=b["grip"],c=b.get("contacts",[])
   if c.len<12 { return }
   def f=axes[3]
   ;; Alternate between the two reach spheres; the cap bounds how far the
   ;; tool ends up from its place, not the path the passes took.
   def start=axes[0]
   for pass in range(10) {
      mut f64 worst=0.0
      mut list toward=[0.0,0.0,0.0]
      for i in [0,1] {
         def k=i*6,frame=frames[i]
         def target=vec.vadd(axes[0],vec.vadd(vec.vscale(axes[1],c[k]),vec.vmad(vec.vscale(axes[2],c[k+1]),f,c[k+2])))
         def delta=vec.vsub(target,frame[0])
         def f64 length=sqrt(vec.vdot(delta,delta))
         def f64 excess=(length-(float(frame[4])+float(frame[5])-0.004-(i==0 ? reserve : 0.0)))*(i==0 ? float(b.get("support_fit",1.0)) : 1.0)
         if excess>worst && length>0.0001 { worst=excess toward=vec.vscale(delta,-1.0/length) }
      }
      if worst<=0.0005 { break }
      axes[0]=vec.vmad(axes[0],toward,worst)
   }
   def moved=vec.vsub(axes[0],start)
   def f64 far=sqrt(vec.vdot(moved,moved))
   if far>cap { axes[0]=vec.vmad(start,moved,cap/far) }
}

mut bool _hand_trace=false
mut bool _hand_trace_read=false

;; NY_HAND_DEBUG=1: record each hand's wrist target, palm direction and
;; posed wrist for the overlay in rangeview (_hand_debug).
mut bool _hand_debug=false
mut bool _wrist_fix=true
mut bool _wrist_fix_read=false

;; Hand-local vectors to world through the two grip directions: the palm
;; (wrist to middle pad) and the pinky-to-index width. Both pairs fix the
;; rigid hand's whole orientation, so this gives where any hand axis ends
;; up before the forearm is posed.
fn _hand_map(list v,list palm_l,list edge_l,list palm_w,list width_w) list {
   def xl=vec.vunit(palm_l),yl=vec.vunit(vec.vcross(palm_l,edge_l))
   def zl=vec.vcross(xl,yl)
   def xw=vec.vunit(palm_w),yw=vec.vunit(vec.vcross(palm_w,width_w))
   def zw=vec.vcross(xw,yw)
   vec.vadd(vec.vscale(xw,vec.vdot(v,xl)),vec.vmad(vec.vscale(yw,vec.vdot(v,yl)),zw,vec.vdot(v,zl)))
}

fn _axis_angle(list axis,f64 rad) list {
   def f64 h=0.5*rad,s=sin(h)
   [float(axis[0])*s,float(axis[1])*s,float(axis[2])*s,cos(h)]
}

mut bool _elbow_read=false
mut f64 _elbow_y= -0.30
mut f64 _elbow_k=0.90

;; NY_ELBOW_FLOOR (percent, default 30: the firing elbow's direction is
;; clamped to y <= -0.30) and NY_ELBOW_BLEND (percent of the swivel toward the
;; hand's own axis, default 90) for tuning against the pose matrix.
fn _elbow_floor() f64 {
   if !_elbow_read {
      _elbow_read=true
      _elbow_y= -float(cmn.env_int_clamped("NY_ELBOW_FLOOR",30,0,95))/100.0
      _elbow_k=float(cmn.env_int_clamped("NY_ELBOW_BLEND",90,0,100))/100.0
   }
   _elbow_y
}

fn _elbow_blend() f64 { _=_elbow_floor() _elbow_k }

fn _grip_arm(dict pose,list frame,list ids,dict b,int j,f64 weight) {
   if !_hand_trace_read { _hand_trace_read=true _hand_trace=cmn.env_truthy("NY_HAND_TRACE") _hand_debug=cmn.env_truthy("NY_HAND_DEBUG") }
   if !_wrist_fix_read { _wrist_fix_read=true _wrist_fix=!cmn.env_truthy("NY_WRIST_FIX_OFF") }
   def axes=b["grip"]
   def p=axes[0],r=axes[1],u=axes[2],f=axes[3]
   def bool support=j==5,pistol=int(b["tool"])==0
   def f64 side=support ? -1.0 : 1.0
   def f64 service=float(b.get("service",0.0))
   def f64 z=support ? (pistol ? -0.084 : 0.036)-0.115*service : (pistol ? -0.145 : -0.16)
   def f64 y=support ? (pistol ? -0.100 : -0.064)-0.135*service : -0.104
   mut list target=vec.vadd(vec.vmad(p,f,z),vec.vmad(vec.vscale(u,y),r,side*0.041))
   mut list palm=vec.vadd(vec.vscale(f,0.073),vec.vmad(vec.vscale(u,0.039),r,-side*0.041))
   def contact=b.get("contacts",[])
   if contact.len>=12 {
      def int k=support ? 0 : 6
      target=vec.vadd(p,vec.vadd(vec.vscale(r,contact[k]),vec.vmad(vec.vscale(u,contact[k+1]),f,contact[k+2])))
      palm=vec.vadd(vec.vscale(r,contact[k+3]),vec.vmad(vec.vscale(u,contact[k+4]),f,contact[k+5]))
   }
   if _hand_debug {
      def rec=b.get("hand_debug",{})
      if support { rec["support_t"]=target rec["support_palm"]=palm }
      else { rec["trigger_t"]=target rec["trigger_palm"]=palm }
      b["hand_debug"]=rec
   }
   ;; Leaning into a high sight line can put the handguard beyond even
   ;; a straight arm. Take up the residual at the first-person collar,
   ;; in chest space, without moving the sight or lengthening the bones.
   if weight>0.99 && contact.len>=12 && b.get("eye_pose",b.get("first_person",false)) &&
   !b.get("one_pose",false) && (!support || (float(b.get("support_fit",1.0))>=0.99 && b.get("hand_off",[]).len==0)) {
      def gap=vec.vsub(target,frame[0])
      def f64 span=sqrt(vec.vdot(gap,gap)),reach=float(frame[4])+float(frame[5])-0.004
      def collar=pose.get(ids[j-1])
      if span>reach && collar.contains("T") {
         def shift=vec.vscale(gap,(span-reach)/span)
         def chest=qmul(frame[1],qinverse(collar["R"]))
         collar["T"]=vec.vadd(collar["T"],qrotate(qinverse(chest),shift))
         frame[0]=vec.vadd(frame[0],shift)
      }
   }
   def base=frame[0],parent=frame[1],a=frame[2],c=frame[3]
   def f64 upper=float(frame[4]),lower=float(frame[5])
   def delta=vec.vsub(target,base)
   def f64 length=sqrt(vec.vdot(delta,delta))
   if length<0.0001 { return }
   def dir=vec.vscale(delta,1.0/length)
   def f64 d=bound(length,abs(upper-lower)+0.001,upper+lower-0.001)
   if _hand_trace { print("[hand]",support ? "support" : "trigger","tool",b["tool"],"aim",b.get("aim",0.0),"fp",b.get("eye_pose",b.get("first_person",false)),"short",length-d,"reach",upper+lower,"length",length,"service",service) }
   ;; Bias the support elbow down and the trigger elbow out. Keep the
   ;; previous bend plane near a singularity instead of dropping IK.
   def f64 flare=(support ? 0.23 : 0.40)+0.13*service
   ;; Blend the pole toward gravity on steep pitch. The elbow should
   ;; remain below the arm rather than swivel across the face.
   def f64 incline=bound((abs(float(f[1]))-0.35)/0.55,0.0,1.0)
   mut list pole=vec.vsub(vec.vscale(r,side*flare),vec.vadd(vec.vscale(u,1.0-0.60*incline),[0.0,0.60*incline,0.0]))
   ;; "Down" for an elbow is the body's own down while gliding.
   def list body_turn=b.get("gliding",false) && b.get("glide_q",[]).len==4 ? b["glide_q"] : b.get("flight_pose_q",[])
   def f64 aloft=body_turn.len==4 ? bound(float(b.get("fly_w",0.0)),0.0,1.0) : 0.0
   ;; Wrists roll with the blade, elbows stay on the body side of
   ;; the hilt. A firearm instead follows its receiver in first person.
   def f64 eye_weight=int(b.get("slot",-1))==4 ? 0.0 : _eye_weight(b)
   if eye_weight<1.0 {
      ;; Seen from outside, elbows hang from the shoulders. They do not
      ;; follow a receiver that is slung across the chest.
      def f64 heading=float(b["feet"])*0.017453292519943295
      def f64 open=side*(support ? 0.34 : 0.46)
      mut list relaxed=[cos(heading)*open-0.18*sin(heading),-1.0,sin(heading)*open+0.18*cos(heading)]
      if aloft>0.0 { relaxed=vec.vmad(relaxed,vec.vsub(qrotate(body_turn,[open,-1.0,0.18]),relaxed),aloft) }
      pole=vec.vmad(relaxed,vec.vsub(pole,relaxed),eye_weight)
   }
   mut list normal=vec.vsub(pole,vec.vscale(dir,vec.vdot(pole,dir)))
   def str elbow_key=support ? "support_plane" : "trigger_plane"
   def last=b.get(elbow_key,[])
   if last.len==3 && vec.vdot(normal,normal)<0.16 {
      def prior=vec.vsub(last,vec.vscale(dir,vec.vdot(last,dir)))
      def f64 keep=1.0-bound(vec.vdot(normal,normal)/0.16,0.0,1.0)
      normal=vec.vmad(normal,prior,keep*keep)
   }
   if vec.vdot(normal,normal)<0.000001 { normal=vec.vcross(dir,f) }
   if vec.vdot(normal,normal)<0.000001 { normal=vec.vcross(dir,r) }
   def f64 along=(upper*upper-lower*lower+d*d)/(2.0*d)
   ;; Where the gripping hand's own axis must point. The forearm should
   ;; run along it, or the rigid wrist folds past its range.
   def bool mapped=_wrist_fix && contact.len>=18 && frame.len>6
   mut list hand_axis=[]
   mut list width_w=[]
   def palm_l=contact.len>=18 ? [-side*0.082,-0.081,0.067] : [-side*0.033,-0.070,0.055]
   def edge_l=[side*0.038,-0.008,0.052]
   if mapped {
      def int offset=support ? 12 : 15
      width_w=vec.vadd(vec.vscale(r,contact[offset]),vec.vmad(vec.vscale(u,contact[offset+1]),f,contact[offset+2]))
      hand_axis=vec.vunit(_hand_map(qrotate(qinverse(frame[6]),vec.vunit(c)),palm_l,edge_l,palm,width_w))
      ;; Swivel the elbow toward the side that lines the forearm up with
      ;; the hand, more as the wrist would bend further. Elbows still stay
      ;; below the shoulder line.
      def f64 rad=sqrt(abs(upper*upper-along*along))
      def n0=vec.vunit(normal)
      def fa=vec.vunit(vec.vsub(vec.vscale(dir,d),vec.vmad(vec.vscale(dir,along),n0,rad)))
      def f64 swing=acos(bound(vec.vdot(fa,hand_axis),-1.0,1.0))*57.29577951308232
      def perp=vec.vsub(hand_axis,vec.vscale(dir,vec.vdot(hand_axis,dir)))
      if vec.vdot(perp,perp)>0.0004 {
         mut list best=vec.vscale(vec.vunit(perp),-1.0)
         ;; Elbows may come out to about 45 degrees below level (a rifle's
         ;; firing elbow, a pistol's support elbow); hanging them straight
         ;; down stands the forearm up under a hand that points ahead.
         ;; The support elbow settles at -0.55 as the view tips past 35
         ;; degrees down, clear of the view.
         ;; Elbows hang: raised to shoulder height, the support forearm lay
         ;; flat across the chest and both arms stuck out like wings.
         mut f64 floor_=_elbow_floor()
         if support { floor_=pistol ? -0.55 : -0.78 }
         elif !pistol { floor_-=0.40*(1.0-bound(float(b.get("aim",0.0)),0.0,1.0)) }
         if support {
            def f64 tip=bound((-float(b.get("pitch",0.0))-35.0)/25.0,0.0,1.0)*(1.0-aloft)
            floor_=floor_+(-0.55-floor_)*tip
         }
         if aloft>0.5 { best=qrotate(qinverse(body_turn),best) }
         if float(best[1])>floor_ {
            def f64 flat=sqrt(float(best[0])*float(best[0])+float(best[2])*float(best[2]))
            def f64 keep=flat>0.0001 ? sqrt(1.0-floor_*floor_)/flat : 0.0
            best=[float(best[0])*keep,floor_,float(best[2])*keep]
         }
         if aloft>0.5 { best=qrotate(body_turn,best) }
         def f64 k=bound((swing-20.0)/40.0,0.0,1.0)*_elbow_blend()
         ;; The clamp above tilts `best` off the bend plane: project the
         ;; blend back so the elbow stays on the reach circle.
         def mix=vec.vadd(vec.vscale(n0,1.0-k),vec.vscale(best,k))
         normal=vec.vsub(mix,vec.vscale(dir,vec.vdot(mix,dir)))
         if vec.vdot(normal,normal)<0.000001 { normal=n0 }
      }
   }
   b[elbow_key]=vec.vunit(normal)
   def elbow=vec.vmad(vec.vscale(dir,along),b[elbow_key],sqrt(abs(upper*upper-along*along)))
   def forearm=vec.vsub(vec.vscale(dir,d),elbow)
   if _hand_debug {
      ;; Pose check: an arm that cannot reach its contact, or an elbow bent
      ;; against its pole or up above the shoulder-to-hand line.
      def rec=b.get("hand_debug",{})
      def str key=support ? "support" : "trigger"
      mut list flags=[]
      if length-d>0.01 { flags=flags.append("short "+to_str(int((length-d)*1000.0))+" mm") }
      def bend=b[elbow_key]
      if vec.vdot(bend,vec.vsub(pole,vec.vscale(dir,vec.vdot(pole,dir))))< -0.05 { flags=flags.append("elbow against pole") }
      if float(bend[1])>0.35 { flags=flags.append("elbow up") }
      rec[key+"_flags"]=flags
      rec[key+"_shoulder"]=base
      rec[key+"_elbow"]=vec.vadd(base,elbow)
      b["hand_debug"]=rec
   }
   ;; The player has rigid hands. Align the middle finger pad
   ;; with the grip and retain the authored pinky-to-index direction.
   def rest=[a,c,contact.len>=18 ? [-side*0.082,-0.081,0.067] : [-side*0.033,-0.070,0.055]]
   def goal=[elbow,forearm,palm]
   for k in range(3) {
      def rec=pose.get(ids[j+k])
      ;; Temporal smoothing must start from the animation before IK.
      if !rec.contains("base_rotation") { rec["base_rotation"]=rec["R"] }
      def current=qmul(parent,rec["R"])
      def correction=qbetween(qrotate(current,rest[k]),goal[k])
      mut list aligned=qmul(correction,current)
      if k==1 && mapped {
         ;; Pronation lives in the forearm. Roll it about its own axis so
         ;; the wrist keeps only a small share of the grip's twist.
         def fw=vec.vunit(forearm)
         def bind_y=qrotate(qmul(aligned,frame[6]),vec.vunit(vec.vcross(palm_l,edge_l)))
         def goal_y=vec.vunit(vec.vcross(palm,width_w))
         def sa=vec.vsub(bind_y,vec.vscale(fw,vec.vdot(bind_y,fw)))
         def sb=vec.vsub(goal_y,vec.vscale(fw,vec.vdot(goal_y,fw)))
         if vec.vdot(sa,sa)>0.0004 && vec.vdot(sb,sb)>0.0004 {
            def ua=vec.vunit(sa),ub=vec.vunit(sb)
            def f64 cosv=bound(vec.vdot(ua,ub),-1.0,1.0)
            def f64 sinv=vec.vdot(fw,vec.vcross(ua,ub))
            def f64 theta=atan2(sinv,cosv)
            aligned=qnorm(qmul(_axis_angle(fw,0.8*theta),aligned))
         }
      }
      if k==2 && contact.len>=18 {
         def int offset=support ? 12 : 15
         def width=vec.vadd(vec.vscale(r,contact[offset]),vec.vmad(vec.vscale(u,contact[offset+1]),f,contact[offset+2]))
         def edge=qrotate(aligned,[side*0.038,-0.008,0.052])
         def src=vec.vunit(vec.vcross(palm,edge))
         def dst=vec.vunit(vec.vcross(palm,width))
         ;; At a half turn the generic shortest arc has no unique axis.
         def axis=vec.vunit(palm)
         def twist=vec.vdot(src,dst)< -0.999999 ? [axis[0],axis[1],axis[2],0.0] : qbetween(src,dst)
         aligned=qmul(twist,aligned)
      }
      if k==2 && support && frame.len>6 {
         ;; A hand away from the weapon (reaching for the pouch during a
         ;; reload) hangs in line with its forearm instead of keeping the
         ;; hold's turn: the hold's orientation came out up to 150 degrees
         ;; off the forearm at the hip.
         def f64 free=1.0-bound(float(b.get("support_fit",1.0)),0.0,1.0)
         if free>0.001 { aligned=qnorm(qslerp(aligned,qmul(parent,frame[6]),free)) }
      }
      if k==2 && _hand_debug { b["hand_debug"][support ? "support_q" : "trigger_q"]=aligned }
      ;; The hold fixes the hand on the weapon; the wrist range is the
      ;; arm's job (forearm roll above, elbow swivel in `_clear_arms`). Turning
      ;; the hand toward the forearm to cap the bend flipped the support palm
      ;; out over the handguard looking up (move-and-look suite TURN).
      def next=qmul(qinverse(parent),aligned)
      rec["R"]=qnorm(qslerp(rec["R"],next,weight))
      parent=qmul(parent,rec["R"])
      if k==2 && _hand_debug && frame.len>6 {
         ;; Wrist range for the pose check: swing off the forearm axis
         ;; past 70 degrees, or a total turn past 110, reads as broken.
         def delta=qmul(qinverse(frame[6]),rec["R"])
         def axis=vec.vunit(qrotate(qinverse(frame[6]),c))
         def f64 swing=acos(bound(vec.vdot(axis,qrotate(delta,axis)),-1.0,1.0))*57.29577951308232
         def f64 total=2.0*acos(bound(abs(float(delta[3])),0.0,1.0))*57.29577951308232
         def hd=b.get("hand_debug",{})
         def str key=support ? "support" : "trigger"
         mut list flags=hd.get(key+"_flags",[])
         if swing>70.0 { flags=flags.append("wrist swing "+to_str(int(swing))) }
         if total>110.0 { flags=flags.append("wrist turn "+to_str(int(total))) }
         hd[key+"_flags"]=flags
         hd[key+"_swing"]=swing
         b["hand_debug"]=hd
      }
      if k==2 && _hand_trace && frame.len>6 {
         ;; Wrist articulation against the bind pose: swing off the
         ;; forearm axis and twist around it, in degrees.
         def bind=frame[6]
         def delta=qmul(qinverse(bind),rec["R"])
         def axis=vec.vunit(qrotate(qinverse(bind),c))
         def moved=qrotate(delta,axis)
         def f64 swing=acos(bound(vec.vdot(axis,moved),-1.0,1.0))*57.29577951308232
         def f64 w=abs(float(delta[3]))
         def f64 total=2.0*acos(bound(w,0.0,1.0))*57.29577951308232
         print("[wrist]",support ? "support" : "trigger","tool",b["tool"],"aim",b.get("aim",0.0),"swing",swing,"total",total)
      }
   }
}

def f64 STEP_OFF_LEAN=0.3

fn _controller_pose(dict binding,dict data,dict b) dict {
   ;; 1. Locomotion and transition selection.
   def str action=_action(b)
   b["gait_mode"]=action
   def samples=_motion(binding,data,b,action)
   def f64 dt=float(b["clock"])-float(binding.get("time",-1.0))
   ;; Flight uses one motion history regardless of the active camera. The
   ;; stateful filters remain continuous when their response rate changes.
   def bool flying=float(b.get("fly_w",0.0))>0.0
   def bool had_eye_pose=b.contains("eye_pose")
   def bool eye_pose=b.get("eye_pose",b.get("first_person",false))
   if flying { b["eye_pose"]=false }
   def mass=body.momentum(binding,b,dt)
   if flying {
      if had_eye_pose { b["eye_pose"]=eye_pose } else { b.remove("eye_pose") }
   }
   ;; 2. Additive actions use the sampled pose and per-character history.
   def result=_actions(binding,data,b,samples,action,mass)
   ;; 3. Keep impulses out of the next frame's animation history.
   if !binding.contains("motion_graph") {
      mut str path=cmn.env_trim("NY_PLAYER_MOTION")
      if path=="" && cmn.env_truthy("NY_PLAYER_KELP") { path="etc/assets/models/kelp.json" }
      binding["motion_graph"]={}
      if path!="" {
         def raw=file_read(path)
         if is_ok(raw) { binding["motion_graph"]=graph.create(graph.decode(unwrap(raw))) }
      }
   }
   def motion=binding["motion_graph"]
   if motion.len>0 {
      graph.advance(motion,b,dt)
      graph.apply(motion,result,binding["ids"],int(binding["arm"]))
      b["motion_events"]=motion["events"]
      b["motion_delta"]=motion["delta"]
   }
   layers.react(b,result,binding["ids"])
   ;; 4. Resolve contacts before publishing the completed frame.
   _contacts(binding,data,b,result,mass,dt)
   if motion.len>0 && b.contains("motion_targets") {
      graph.reach(motion,b["motion_targets"],result,data["gltf"]["nodes"],binding["ids"],int(binding["arm"]))
   }
   if b.contains("hand_contact") || b.contains("hand_contacts") { graph.contact(b,result,data["gltf"]["nodes"],binding["ids"],int(binding["arm"])) }
   hinge.settle(result,data["gltf"]["nodes"],binding["ids"],int(binding["arm"]))
   _fingers(binding,b,result,dt)
   binding["previous"]=result
   binding["time"]=b["clock"]
   result
}

;; Pose the fingers from what the hands are doing. `fingers` on the player is
;; [left joints,right joints,left weight,right weight] of a solved grip.
fn _fingers(dict binding,dict b,dict result,f64 dt) {
   if !binding.contains("fingers_left") { return }
   def grip=b.get("fingers",[])
   def f64 run=bound((float(b["stride"])-0.55)/0.45,0.0,1.0)*(float(b["air"])>0.0 ? 0.3 : 1.0)
   def bool rail=b.get("on_bar",false) || b.get("on_ladder",false) || b.get("on_zip",false)
   def f64 hang=rail || (float(b["mantle"])>0.0 && float(b["mantle"])<0.55) ? 1.0 : 0.0
   def f64 flat=float(b.get("swim",0.0))>float(b["prone"]) ? float(b.get("swim",0.0)) : float(b["prone"])
   for side in range(2) {
      def set=binding[side==0 ? "fingers_left" : "fingers_right"]
      def ids=set["ids"]
      def bool held=grip.len==4 && b.get("grip",[]).len==4
      def f64 goal=held ? float(grip[2+side]) : 0.0
      def str key=side==0 ? "curl_left" : "curl_right"
      ;; Hands open and close in about a tenth of a second.
      def f64 rate=1.0-exp(-22.0*(dt>0.0 && dt<0.2 ? dt : 0.2))
      def state=b.get(key,[0.0,0.0,0.0,0.0])
      ;; Guard and punches close the free hands into fists.
      def f64 guard=float(b.get("guard",0.0)),jab=float(b.get("jab",0.0))
      def f64 fight=b.get("armed",false) ? 0.0 : (guard>jab ? guard : jab)
      ;; Climbing a face, empty hands open flat against it.
      def f64 climb=(b.get("armed",false) ? float(b.get("sling",0.0)) : 1.0)*float(b.get("scramble",0.0))
      def f64 clench=(run>fight*1.6 ? run : fight*1.6)*(1.0-climb)
      def f64 palm=rail ? 0.0 : bound(flat>climb ? flat : climb,0.22*float(b.get("balance",0.0)),1.0)
      def f64 hook=side==0 && b.get("on_bar",false) ? 1.0-bound(float(b.get("bar_rest",0.0))*4.0,0.0,1.0) : hang
      def list want=[goal,clench*(1.0-goal),hook*(1.0-goal),palm*(1.0-goal)]
      mut list now=[]
      for k in range(4) { now=now.append(float(state[k])+(float(want[k])-float(state[k]))*rate) }
      b[key]=now
      def curl=b.get("on_bar",false) || float(b.get("bar_exit",0.0))>float(b["clock"]) ? set.get("bar_hook",set["hook"]) : set["hook"]
      for k in range(ids.len) {
         mut list q=set["rest"][k]
         if float(now[1])>0.01 { q=qslerp(q,set["fist"][k],float(now[1])*0.62) }
         if float(now[3])>0.01 { q=qslerp(q,set["flat"][k],now[3]) }
         if float(now[2])>0.01 { q=qslerp(q,curl[k],now[2]) }
         if !held && float(b["prone"])>0.01 && b["ground"] {
            q=qslerp(q,set["plant"][k],float(b["prone"]))
         }
         if held && float(now[0])>0.01 {
            mut list contact=grip[side][k]
            if side==1 && k>=3 && k<=5 && b.contains("trigger_poses") {
               contact=finger.joint(contact,b["trigger_poses"],k,float(b["trigger_pressure"]))
            }
            q=qslerp(q,contact,now[0])
         }
         result[int(ids[k])]={"R":q}
      }
   }
}

fn _actions(dict binding,dict data,dict b,dict samples,str action,dict mass) dict {
   def list ids=binding["ids"]
   def f64 dt=float(b["clock"])-float(binding.get("time",-1.0))
   def f64 feet=float(b["feet"]),yaw=_torso_yaw(float(mass["look"]))
   def f64 roll=float(b.get("roll",0.0))
   ;; An air flip tucks hard and spins the body once about the hips.
   if !binding.contains("tumble") { binding["tumble"]={} }
   def turn_state=binding["tumble"]
   def f64 flip=tumble.sample(turn_state,b)
   def f64 flip_tuck=flip>0.0 ? _ease(flip/0.24)*(1.0-_ease((flip-0.64)/0.36)) : 0.0
   def f64 tuck=_tuck(roll)>flip_tuck ? _tuck(roll) : flip_tuck
   def f64 upright=(1.0-float(b["prone"]))*(1.0-tuck)*(1.0-float(b.get("slide_pose",0.0)))*(float(b["mantle"])>0.0 ? 0.0 : 1.0)
   def f64 surge=float(mass["pitch"])*upright,sweep=float(mass["roll"])*upright
   def f64 lean=float(b["lean"]),recoil=float(b["kick"]),prone=float(b["prone"])
   ;; A climb hangs from the lip, throws the chest over it, then stands.
   def f64 reach_up=float(b["mantle"])
   def bool climbing=reach_up>0.0,vaulting=b.get("vault",false)
   def f64 rise_over=vaulting ? 0.16 : 0.28
   ;; Stepping off the top of a ladder the deck is at the knees: no hang
   ;; and only a slight lean, or the body sat down on the edge.
   def f64 over=climbing && b.get("ladder_exit",false) ? STEP_OFF_LEAN : 1.0
   def f64 climb=climbing ? over*_ease((reach_up-rise_over)/0.24)*(1.0-_ease((reach_up-0.68)/0.32)) : 0.0
   def f64 hang=climbing && !vaulting && over>=1.0 ? _ease(reach_up/0.14)*(1.0-_ease((reach_up-0.22)/0.22)) : 0.0
   ;; A vault never stops: keep the chest over the hands from the first frame.
   def f64 dash=climbing && vaulting ? 11.0*_ease(reach_up/0.10)*(1.0-_ease((reach_up-0.20)/0.70)) : 0.0
   def f64 tall=climbing ? bound((float(b["ledge"][4])-1.2)/0.5,0.0,1.0) : 0.0
   def bool armed=b.get("armed",false)
   def bool tracked=armed && b.get("tracked",false)
   def f64 aim=bound(armed ? float(b["aim"]) : 0.0,0.0,1.0)
   def f64 pitch=bound(-float(mass["nod"])*(0.55+0.38*aim)-5.0*recoil,-68.0,62.0)
   def f64 stroke=sin(float(b["phase"])*6.28318530718)*float(b["stride"])
   def list crawl_left_right=[body.crawl(b,-1.0),body.crawl(b,1.0)]
   def f64 back_crawl=float(b.get("crawl_push",b.get("crawl_back",false) ? 1.0 : 0.0))
   def f64 across=float(b.get("crawl_side",0.0))
   def f64 crawl_rock=0.55*(float(crawl_left_right[0][2])-float(crawl_left_right[1][2]))
   def int arm=binding["arm"]
   def bool first=b.get("eye_pose",b.get("first_person",false))
   ;; Use raw camera pitch for near-plane clearance. Filtered spine angles
   ;; can lag the camera by several frames on a fast downward flick.
   def f64 t_down=first ? bound((-float(b["pitch"])-24.0)/52.0,0.0,1.0) : 0.0
   def f64 down=t_down*t_down*(3.0-2.0*t_down)*_eye_weight(b)
   binding["down"]=down
   def f64 left=float(b.get("left",0.0)),right=float(b.get("right",0.0))
   def f64 sink=bound(-(left<right ? left : right),0.0,0.16)
   def f64 duck=float(b.get("crouch",0.0)),bank=float(b.get("bank",0.0))
   def f64 pump=sin(float(b["clock"])*18.0)*abs(bank)
   def f64 slide=_ease(float(b.get("slide_pose",0.0)))*(1.0-tuck)*(1.0-prone)
   def f64 fold=duck*(1.0-tuck)*(1.0-slide)
   ;; Preserve the clip at rest. Limit the crouch cycle to roughly 56 mm
   ;; of lateral travel and 36 mm of rise across the two foot contacts.
   def f64 gait=float(b["phase"])*6.28318530718
   def f64 weight=fold*bound(float(b["stride"]),0.0,1.0)
   def f64 rise=(0.075+0.018*(1.0-cos(2.0*gait)))*weight
   def f64 dip=float(mass["dip"])
   def f64 brake=sin(3.14159265*bound(float(b.get("brake",0.0))/0.28,0.0,1.0))*(1.0-prone)*(1.0-tuck)*(climbing ? 0.0 : 1.0)
   def f64 drop=0.36*fold*(1.0-slide)-rise+0.13*dip+0.047*brake+(vaulting ? 0.24 : 0.34)*climb+0.20*hang*tall
   ;; Reach for the ground just before contact.
   def f64 near=b["ground"] ? 0.0 : float(b.get("near",0.0))
   def touch=near>0.01 ? _player_clip(binding,data,"Land",0.0) : samples
   ;; The first-person collars slide between a rifle's seat, a pistol's and
   ;; empty hands; set at once, both shoulders jumped 14 cm at every change.
   def f64 collar_k=dt>0.0 && dt<0.2 ? 1.0-exp(-14.0*dt) : 1.0
   def f64 collar_want=tracked ? 1.0 : 0.0,rifle_want=tracked && int(b["tool"])!=0 && int(b.get("slot",-1))!=4 ? 1.0 : 0.0
   def f64 collar_was=float(binding.get("collar_on",collar_want)),rifle_was=float(binding.get("collar_rifle",rifle_want))
   def f64 collar_on=collar_was+(collar_want-collar_was)*collar_k,collar_rifle=tracked ? rifle_was+(rifle_want-rifle_was)*collar_k : rifle_was
   binding["collar_on"]=collar_on binding["collar_rifle"]=collar_rifle
   def result=dict(32)
   def last=binding.get("previous",{})
   ;; Ease into a new clip, then track it closely.
   if binding.get("action","")!=action { binding["action"]=action binding["shift"]=b["clock"] }
   def f64 since=bound((float(b["clock"])-float(binding.get("shift",0.0)))/0.26,0.0,1.0)
   def f64 blend=dt>0.0 ? 1.0-exp(-(10.0+20.0*since+30.0*tuck)*dt) : 1.0
   ;; Airborne arms ride beside the ribs. They trail the push, then lift
   ;; and open a little on the way down for balance.
   def calm=_calm(binding,data)
   def bool aloft=action=="air" && !armed
   def f64 falling=bound(-float(b["vy"])/6.5,0.0,1.0)
   def f64 pace=bound(sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"]))/5.4,0.0,1.0)
   ;; A running jump is a bound: the lead thigh drives forward, the trail
   ;; leg folds back under the hip, and the lead knee opens to reach for
   ;; the floor on the way down. The lead leg alternates every takeoff.
   def bool bounding=action=="air" && b.get("launched",false) && !climbing && flip<=0.0 && roll<=0.0
   def f64 split=bounding ? bound((pace*5.4-2.2)/4.0,0.0,1.0)*_ease(float(b["air"])/0.14) : 0.0
   def f64 reach_down=bound(-float(b["vy"])/4.0,0.0,1.0)
   def int lead=int(b.get("lead",0))
   def f64 counter=split>0.0001 ? (lead==0 ? 1.0 : -1.0)*split : sin(float(b["phase"])*6.28318530718)*pace
   ;; Reach for the floor, then hug the shins.
   def f64 dive=flip>0.0 ? 0.0 : _ease(roll/0.10)*(1.0-_ease((roll-0.16)/0.16))
   result[arm]={"node":arm,"T":[b["x"],float(b["y"])-0.18,b["z"]],"R":qaxis(1,180.0-feet)}
   ;; 2. Compose local action masks before physics and contacts.
   for j in range(1,22) {
      def int id=int(ids[j])
      def key=samples.get(id)
      mut list r=near>0.01 && j>=14 ? qslerp(key["R"],touch.get(id)["R"],near) : key["R"]
      def f64 side=(j>=4 && j<=7) || (j>=14 && j<=17) ? 1.0 : -1.0
      if aloft && j>=4 && j<=11 {
         r=qslerp(calm.get(id)["R"],r,0.16)
         if j==5 || j==9 { r=qmul(qmul(qaxis(2,side*(7.0+17.0*falling)),qaxis(0,-6.0-10.0*falling+side*24.0*counter)),r) }
         if j==6 || j==10 { r=qmul(qaxis(0,-16.0-12.0*falling-10.0*pace),r) }
      }
      ;; Loose wrists follow the forearm instead of flapping with the clip.
      if (j==7 || j==11) && !armed { r=qslerp(r,calm.get(id)["R"],0.40+0.35*pace) }
      if tuck>0.0001 {
         mut list ball=calm.get(id)["R"]
         if j==1 { ball=[0.0,0.0,0.0,1.0] }
         if j==2 || j==3 { ball=qaxis(0,j==2 ? 30.0 : 36.0) }
         if j==12 || j==13 { ball=qaxis(0,j==12 ? 30.0 : 27.0) }
         if j==14 || j==18 { ball=qaxis(0,j==14 ? -119.0 : -108.0) }
         if j==15 || j==19 { ball=qaxis(0,j==15 ? 132.0 : 124.0) }
         if j==16 || j==20 { ball=qaxis(0,18.0) }
         if j==5 || j==9 { ball=qmul(qaxis(0,-44.0-52.0*dive),ball) }
         if j==6 || j==10 { ball=qmul(qaxis(0,-46.0+30.0*dive),ball) }
         r=qslerp(r,ball,tuck)
      }
      if split>0.0001 && j>=14 && j<=20 && j!=17 {
         def bool front=(lead==0)==(j<18)
         mut list stride=r
         if j==14 || j==18 { stride=front ? qaxis(0,-(62.0-20.0*reach_down)) : qaxis(0,28.0) }
         if j==15 || j==19 { stride=front ? qaxis(0,64.0-52.0*reach_down) : qaxis(0,92.0-30.0*reach_down) }
         if j==16 || j==20 { stride=front ? qaxis(0,-6.0) : qaxis(0,30.0) }
         r=qslerp(r,stride,split)
      }
      if slide>0.0001 {
         ;; Down on the right hip: left leg out in front, right shin folded
         ;; under it, chest back and the free hand trailing for balance.
         mut list seat=calm.get(id)["R"]
         if j==1 { seat=_slide_hip() }
         if j==2 || j==3 { seat=qaxis(0,j==2 ? 7.0 : 11.0) }
         if j==12 || j==13 { seat=qaxis(0,j==12 ? 9.0 : 8.0) }
         if j==16 { seat=qaxis(0,-8.0) }
         if j==14 || j==15 || j==18 || j==19 { seat=_slide_leg(binding,j) }
         if j==20 { seat=qaxis(0,34.0) }
         if j==5 { seat=qmul(qmul(qaxis(2,13.0),qaxis(0,-38.0)),seat) }
         if j==6 { seat=qmul(qaxis(0,-32.0),seat) }
         if j==9 { seat=qmul(qmul(qaxis(2,-27.0),qaxis(0,44.0)),seat) }
         if j==10 { seat=qmul(qaxis(0,-8.0),seat) }
         r=qslerp(r,seat,slide)
      }
      if prone>0.0001 {
         ;; Low crawl. The knee on the reaching side draws up beside the
         ;; hip, pushes back flat, and the pelvis rocks over it.
         ;; The knee keeps time with the hand on its side (locomotion
         ;; crawl): it draws up while that hand reaches and pushes back as
         ;; it pulls, so the pelvis yaws toward the drawn knee and the chest
         ;; counters. Rig +X is the left side, crawl's -1.
         def stroke_side=crawl_left_right[side>0.0 ? 0 : 1]
         def f64 drive=float(stroke_side[2])
         ;; In a strafe the leading knee opens and the other follows.
         ;; Let the toe trail the knee while the hand is airborne.
         def f64 sweep_leg=drive*(53.0-13.0*abs(across)-side*10.0*across)
         def f64 clear=float(stroke_side[1])
         mut list flat=[0.0,0.0,0.0,1.0]
         if j==1 { flat=qmul(qaxis(0,87.0),qaxis(1,8.0*crawl_rock)) }
         if j==2 { flat=qmul(qaxis(0,-4.0-3.0*back_crawl),qaxis(1,-5.0*crawl_rock)) }
         if j==3 { flat=qmul(qaxis(0,-8.0-6.0*back_crawl),qaxis(1,-7.0*crawl_rock)) }
         if j==12 || j==13 { flat=qaxis(0,j==12 ? -24.0 : -30.0) }
         if j==14 || j==18 { flat=qmul(qaxis(2,side*(9.0+sweep_leg)),qaxis(0,-20.0*drive)) }
         if j==15 || j==19 { flat=qmul(qaxis(2,-side*(sweep_leg+6.0*drive)),qaxis(0,3.0+15.0*drive+4.0*clear)) }
         if j==16 || j==20 { flat=qaxis(0,72.0-18.0*drive-6.0*clear) }
         r=qslerp(r,flat,prone)
         ;; Going down and getting up pass through a kneel: hips and knees
         ;; fold most at the midpoint, so the body lowers onto its knees and
         ;; stretches out, instead of tipping over straight like a plank
         ;; about the toes (pose matrix 2026-12-25). Cradle rests the knees
         ;; on the floor.
         def f64 kneel=sin(3.14159265359*prone)
         if kneel>0.001 {
            if j==14 || j==18 { r=qmul(qaxis(0,-80.0*kneel),r) }
            if j==15 || j==19 { r=qmul(qaxis(0,110.0*kneel),r) }
            if j==16 || j==20 { r=qmul(qaxis(0,-30.0*kneel),r) }
         }
      }
      mut list bend=[]
      if j>=14 && j<=21 {
         def str leg=j<18 ? "left" : "right"
         ;; Two equal 413 mm links, bent in the sagittal plane. Crawling,
         ;; rolling and climbing use this; standing legs are solved by IK.
         ;; Foot clearance belongs to standing legs; lying down it only
         ;; folds a knee up into the air.
         ;; Out of a slide the knees bend as the feet take the floor: straight
         ;; for longer, they propped the hips up and the whole body dropped.
         def f64 lift=bound((float(b.get(leg,0.0))+sink+drop)*(1.0-_ease(tuck*4.0))*(1.0-_ease(slide*1.6))*(1.0-prone),0.0,0.59)
         def f64 flex=acos(1.0-lift/0.826)*57.2957795
         if j==14 || j==18 { bend=qaxis(0,-flex) }
         if j==15 || j==19 { bend=qaxis(0,2.0*flex) }
         if j==16 || j==20 { bend=qaxis(0,-flex+57.3*float(b.get(leg+"_tilt",0.0))) }
      }
      if j==2 || j==3 || j==12 || j==13 {
         def f64 w=j==2 ? 0.14 : (j==3 ? 0.35 : (j==12 ? 0.18 : 0.33))
         ;; In a relaxed stance, look mostly with the neck. The shoulders
         ;; are free to swing rather than pitching both arms with the lens.
         def f64 nod=armed ? w : j==2 ? 0.08 : j==3 ? 0.16 : j==12 ? 0.30 : 0.46
         r=qmul(qmul(qaxis(1,w*yaw),qaxis(0,nod*pitch*(j<=3 ? 1.0-0.60*down : 1.0))),r)
         ;; A lean bends through the whole back, more in the chest than
         ;; the waist, while the neck and head give a third of it back so
         ;; the eyes stay close to level.
         if j==3 { r=qmul(qaxis(2,15.0*lean+7.0*bank+2.5*float(b["sway"])),r) }
         if j==2 { r=qmul(qaxis(2,8.0*lean),r) }
         if j==12 { r=qmul(qaxis(2,-5.0*lean),r) }
         if j==13 { r=qmul(qaxis(2,-7.0*lean),r) }
         ;; Seen from outside, the cheek comes down onto an aimed stock.
         if tracked && (j==12 || j==13) && int(b["tool"])!=0 && int(b.get("slot",-1))!=4 {
            def f64 cheek=aim*(1.0-tuck)*(1.0-prone)*(1.0-_eye_weight(b))
            r=qmul(qmul(qaxis(2,(j==12 ? 9.0 : 7.0)*cheek),qaxis(0,(j==12 ? 9.0 : -3.0)*cheek)),r)
         }
      }
      ;; Draw the firing shoulder back opposite the extended support arm.
      def bool rifle=tracked && j==8 && int(b["tool"])!=0 && int(b.get("slot",-1))!=4
      if rifle {
         r=qmul(qaxis(1,-30.0*(1.0-tuck)*(1.0-climb)),r)
      }
      if tracked && j==4 {
         def f64 reach=int(b["tool"])==0 ? 15.0 : 38.0
         r=qmul(qaxis(1,-reach*(1.0-tuck)*(1.0-climb)*(1.0-down)),r)
      }
      if j==5 || j==6 || j==9 || j==10 {
         def basis=binding[side>0.0 ? "left" : "right"]
         def f64 reach=float(b.get("reach",0.48))-0.07*recoil-prone*(0.092+side*0.058*stroke)
         def ik=aim_angles(basis[0],basis[1],reach)
         mut list ready=[]
         if j==5 || j==9 {
            def f64 angle=float(ik[0])+pitch*0.51-5.0*recoil-90.0*prone-(armed ? 3.0 : 11.0)*aim*_eye_weight(b)+25.0*float(b.get("lower",0.0))
            def f64 converge=side>0.0 ? 18.0-8.0*aim : 18.0+8.0*aim
            ready=qmul(qmul(qaxis(0,angle),qaxis(1,-90.0*side-(armed ? converge*side : 0.0))),basis[2])
         } else {
            ready=qmul(qmul(basis[3],qaxis(2,side*float(ik[1]))),basis[4])
         }
         r=qslerp(r,ready,armed ? 1.0-tuck : bound(aim+prone,0.0,1.0))
      }
      ;; Momentum: the pelvis and chest take the lean, the thighs give it
      ;; back so the soles keep their contact, and the head stays level.
      if j<=3 {
         def f64 part=j==1 ? 0.34 : (j==2 ? 0.26 : 0.40)
         r=qmul(qmul(qaxis(0,part*surge+(j==1 ? 0.0 : 9.0*dip)),qaxis(2,part*sweep)),r)
      }
      if j==14 || j==18 { r=qmul(qmul(qaxis(0,-0.34*surge),qaxis(2,-0.34*sweep)),r) }
      if j==12 || j==13 { r=qmul(qmul(qaxis(0,-0.42*surge-7.0*dip),qaxis(2,-0.38*sweep)),r) }
      ;; Weight shift precedes the trailing knee. Drive alternating strides
      ;; from elapsed wall contact while the normal ground cycle is paused.
      if j==1 {
         if roll>0.0 && flip<=0.0 {
            ;; Transform the ground-plane roll axis into the pelvis frame.
            ;; A change of look direction must not steer a committed roll.
            def f64 heading=feet*0.017453292519943295
            def f64 dx=float(b.get("roll_x",sin(heading))),dz=float(b.get("roll_z",-cos(heading)))
            def f64 turn=bound(roll/0.86,0.0,1.0)
            def f64 half=3.14159265359*(0.35*turn+0.65*_ease(turn))
            def f64 rx=sin(heading)*dx-cos(heading)*dz
            def f64 rz=cos(heading)*dx+sin(heading)*dz
            r=qmul([rx*sin(half),0.0,rz*sin(half),cos(half)],r)
         }
         if flip>0.0 {
            r=qmul(tumble.rotation(turn_state,flip,feet),r)
         }
         r=qmul(qaxis(2,-23.0*bank),qmul(qaxis(0,(vaulting ? 9.0 : 27.0)*climb-5.0*hang),r))
         if brake>0.001 { r=qmul(qaxis(1,9.0*brake*float(b.get("pivot_side",1.0))),r) }
      }
      if j==2 || j==3 { r=qmul(qaxis(0,19.0*fold+(vaulting ? 12.0 : 21.0)*climb-4.0*hang+dash),r) }
      if j==12 || j==13 { r=qmul(qaxis(0,-17.0*fold-(vaulting ? 14.0 : 24.0)*climb-9.0*hang),r) }
      if j==14 || j==18 { r=qmul(qaxis(0,side*31.0*pump),r) }
      if j==15 || j==19 { r=qmul(qaxis(0,21.0*(abs(bank)+side*pump)),r) }
      if j==5 || j==9 {
         r=qmul(qaxis(2,-side*19.0*abs(bank)),qmul(qaxis(0,side*25.0*pump),r))
      }
      def previous=last.get(id,dict(0))
      if previous.contains("R") { r=qslerp(previous.get("base_rotation",previous["R"]),r,blend) }
      def rec={"node":id,"R":qnorm(r)}
      if bend.len>0 { rec["bend"]=bend }
      ;; Leave the collar behind the near plane while extending the
      ;; first-person arm rig to its calibrated receiver position.
      ;; One pose for both views keeps the collars anatomical: the receiver
      ;; retracts along the sight line instead (_fit_receiver).
      if first && collar_on>0.001 && (j==4 || j==8) && !b.get("one_pose",false) {
         def joint=data["gltf"]["nodes"][id]
         rec["T"]=vec.vadd(joint["translation"],vec.vscale([0.0,-0.045*down,0.143*(j==8 ? 1.0-collar_rifle : 1.0)*(1.0-down)],_eye_weight(b)*collar_on))
      }
      ;; Hide the neck and its helmet subtree together. Write the scale
      ;; every frame: a pose override keeps its last scale, so leaving first
      ;; person (V, or a fall) otherwise left the body running headless.
      if j==12 { rec["S"]=b.get("first_person",false) ? [0.001,0.001,0.001] : [1.0,1.0,1.0] }
      if j==1 {
         def t=key["T"]
         ;; Damp only the clip's bounce while crouched, not its height.
         def f64 stand=0.955+(float(t[1])-0.955)*(1.0-weight)
         ;; Over stairs the hips glide while the knees take each riser: a
         ;; little under the body going up, hardly above it going down.
         def f64 glide=bound(float(b.get("stair",0.0)),-0.035,0.13)*(1.0-prone)*(1.0-tuck)
         def f64 y=0.17-glide-sink-drop-0.30*tuck+0.25*flip_tuck-0.55*slide+(stand-0.17)*cos(prone*1.57079632679)
         def f64 lateral=float(t[0])*(1.0-weight)+0.028*cos(gait)*weight
         mut list hip=[lateral*(1.0-prone)+0.023*crawl_rock*prone+0.10*bank,y+0.012*prone*crawl_rock*crawl_rock,float(t[2])*(1.0-prone)]
         if previous.contains("T") {
            def held=previous.get("base_translation",previous["T"])
            hip=vec.vmad(held,vec.vsub(hip,held),blend)
         }
         rec["T"]=hip
      }
      result[id]=rec
   }
   def f64 sunk=float(binding.get("sunk",sink+drop))
   binding["sunk"]=sunk+(sink+drop-sunk)*blend
   binding["contact_weight"]=climbing ? 0.0 : 1.0-_ease(tuck*1.6)
   binding["tuck"]=tuck
   binding["slide"]=slide
   ;; The feet keep the floor until a slide has the hips most of the way
   ;; down. Let go sooner, the straight legs propped the body 17 cm up first.
   ;; `slid` is how far the posed legs have followed.
   def f64 slid=float(binding.get("slid",slide))+(slide-float(binding.get("slid",slide)))*blend
   binding["slid"]=slid
   binding["leg_weight"]=(1.0-prone)*(1.0-_ease(((slid<slide ? slid : slide)-0.5)*2.0))
   result
}

fn _anchor_view(dict binding,dict result,list nodes,dict b,f64 back,bool floating=false) {
   def f64 fly=bound(float(b.get("fly_w",0.0)),0.0,1.0)
   if fly>=1.0 { return }
   def root=result.get(binding["arm"])
   def before=root["T"]
   body.anchor(binding,result,nodes,b,back,floating)
   if fly>0.0 { root["T"]=vec.vmad(root["T"],vec.vsub(before,root["T"]),fly) }
}

;; What places bare arms right now. A change starts a hand-over (carry.arms).
fn _arm_source(dict b) str {
   def f64 jab=float(b.get("jab",0.0))
   mut str s=b.get("gait_mode","")
   for on in [b.get("armed",false),jab>0.0,jab>0.0 && int(b.get("fist",0))!=0,b["ground"],float(b["roll"])>0.0,float(b["mantle"])>0.0,
      float(b["slide"])>0.0,float(b.get("pickup",0.0))>0.0,b.get("on_rope",false),b.get("on_bar",false),b.get("on_ladder",false),b.get("swimming",false),b.get("hook",false),
      b.get("gliding",false),float(b.get("flip",0.0))>0.0] { s=s+(on ? "1" : "0") }
   s
}

;; How far the first-person body steps back of the lens, armed, looking
;; straight down (on top of the level 0.06).
def f64 FP_BACK_ARMED=0.18

fn _contacts(dict binding,dict data,dict b,dict result,dict mass,f64 dt) {
   def ids=binding["ids"],arm=binding["arm"]
   def bool first=b.get("eye_pose",b.get("first_person",false)),armed=b.get("armed",false)
   def bool tracked=armed && b.get("tracked",false)
   def f64 prone=float(b["prone"]),weight=float(binding["contact_weight"])
   def nodes=data["gltf"]["nodes"]
   if first {
      ;; Anchor the actual head landmark, retaining room for a receiver
      ;; and for the collar when looking down. Armed, FP_BACK_ARMED: the
      ;; looking-down hold (training FP_DOWN_*) sits under the lens. With
      ;; the shoulders 0.45 m back (0.235) the hands only reached it out of
      ;; view; at 0.12 a support elbow at shoulder height crossed the view.
      def f64 flat=b.get("one_pose",false) ? 0.06 : 0.41
      _anchor_view(binding,result,nodes,b,(armed ? 0.06 : 0.015)+flat*prone+(armed ? FP_BACK_ARMED : 0.145)*float(binding["down"]))
   }
   if !first && b.contains("stand_off") {
      def root=result.get(arm)
      root["T"]=vec.vadd(root["T"],b["stand_off"])
   }
   body.stair_lean(binding,result,nodes,b,dt)
   ;; Plant the shoes first, then rest the body on whatever is lowest:
   ;; cradled first, the planted legs pushed the soles back under the floor
   ;; as a body went down to prone (pose matrix 29-pronex SINK).
   body.plant(binding,result,nodes,b,dt,float(binding["sunk"]),weight*float(binding["leg_weight"]))
   body.cradle(binding,result,nodes,b)
   ;; Traversal first, so a weapon follows the chest it is held against.
   body.traverse(binding,result,nodes,b,dt)
   moves.scramble(binding,result,nodes,b)
   moves.grapple(binding,result,nodes,b)
   moves.swing(binding,result,nodes,b)
   moves.rope(binding,result,nodes,b)
   moves.ladder(binding,result,nodes,b)
   moves.zipline(binding,result,nodes,b)
   if b.get("on_bar",false) || float(b.get("bar_exit",0.0))>float(b["clock"]) { moves.bar(binding,result,nodes,b) }
   elif float(b.get("balance",0.0))>0.0 { moves.balance(binding,result,nodes,b) }
   moves.swim(binding,result,nodes,b)
   moves.fly(binding,result,nodes,b)
   ;; Swimming rotates about the hips after the standing anchor. Follow
   ;; the finished head so the chest cannot swing through the FPS lens.
   if first && float(b.get("swim",0.0))>0.01 {
      _anchor_view(binding,result,nodes,b,armed ? 0.06 : 0.015,true)
   }
   if (first || tracked) && armed && b.get("grip",[]).len==4 {
      def f64 slung=float(b.get("sling",0.0))
      mut f64 grasp=weight
      mut list left_frame=[],right_frame=[]
      ;; Once seated the weapon depends only on the spine. Skip both
      ;; reach solves and receiver fitting until the draw starts again.
      if slung<carry.SEATED {
         def f64 held=body.stow(binding,result,nodes,b)
         if held>grasp { grasp=held }
         left_frame=_arm_frame(result,nodes,ids,arm,5)
         right_frame=_arm_frame(result,nodes,ids,arm,9)
         def frames=[left_frame,right_frame]
         _place_receiver(b,frames,dt)
         _fit_receiver(b,frames)
         _receiver_clear(b,_torso_frame(binding,result,nodes,left_frame[0],right_frame[0]))
         _draw_in(b,frames,0.0,0.3*(1.0-_eye_weight(b))+0.03*_eye_weight(b))
         carry.hold(b,dt)
      } else {
         b["hand_swap"]=false
         if b.get("hand_off",[]).len>0 { b["hand_off"]=[] }
      }
      mut list hands=[1.0,1.0]
      if slung>0.0 {
         def spine=body.bone_chain(result,nodes,ids,arm,[1,2,3])
         hands=carry.sling(b,[spine[0][0],spine[1][0]],[spine[0][2],spine[1][2]])
         grasp=1.0
      }
      if float(hands[1])>0.0 { _grip_arm(result,right_frame,ids,b,9,grasp*float(hands[1])) }
      if float(hands[0])>0.0 {
         def f64 lip=slung>0.0 ? 0.0 : float(binding.get("lip",0.0))
         _grip_arm(result,left_frame,ids,b,5,grasp*float(hands[0])*(1.0-lip))
      }
   }
   if b.contains("probe") { body.clear(binding,result,nodes,b,b["probe"][0],b["probe"][1]) }
   _clear_arms(binding,result,nodes,b,dt)
   ;; Authored nyGrip profiles specify exact wrists. Only a solved
   ;; finger hold supplies a palm contact to pivot around.
   if tracked && b.get("fingers",[]).len==4 && float(b.get("sling",0.0))<=0.0 &&
   b.get("grip",[]).len==4 && weight>0.99 &&
   binding.contains("fingers_left") && binding.contains("fingers_right") {
      ;; Allow a blade cut its full arc. A shouldered gun has a fixed
      ;; contact, so settle the hand before the forearm reaches 50 degrees.
      def int slot=int(b.get("slot",-1))
      def bool long_gun=int(b.get("tool",0))!=0 && slot!=4
      for j in [5,9] {
         ;; The support fingers wrap under the rail. Moving that palm
         ;; past its solved contact would lift a finger through the top.
         def f64 bend=(long_gun && j==9) || (slot==0 && j==5) ? 0.669130606 : PALM_BEND
         if j==5 && float(binding.get("lip",0.0))>0.01 { continue }
         if float(binding.get("wrist_bent",[-1.0,-1.0])[j==5 ? 0 : 1])>=bend+0.001 { continue }
         def chain=body.bone_chain(result,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
         _seat_palm(binding,result,nodes,j,chain,b,bend)
      }
   }
   def bool placed=tracked && b.get("grip",[]).len==4
   ;; Smooth the wall transition only while the hands are free. The sling
   ;; already interpolates each arm onto its contact. A second blend after
   ;; IK would leave the firing hand chasing the receiver during the draw.
   if placed && float(b.get("sling",0.0))>=carry.SEATED {
      _=carry.reach(binding,result,ids,float(b["mantle"])>0.0 ? "wall" : "free",dt)
   } elif binding.contains("reach_key") {
      binding.remove("reach_key")
      binding.remove("reach_t")
   }
   carry.arms(binding,result,ids,_arm_source(b)+binding.get("action",""),!placed,dt)
   moves.toss(binding,result,nodes,b)
   if !placed || b.get("hand_watch",false) {
      ;; Where the hands are, for the next weapon to start from.
      def l=body.bone_chain(result,nodes,ids,arm,[1,2,3,4,5,6,7]),r=body.bone_chain(result,nodes,ids,arm,[1,2,3,8,9,10,11])
      b["hand_at"]=[float(b["clock"]),l[0][6],l[1][6],r[0][6],r[1][6]]
   }
   if tracked && float(b.get("service",0.0))>0.0 && b.get("grip",[]).len==4 {
      ;; Convert the final support wrist back into the same local frame
      ;; as grips._contacts so the spare follows the hand after arm IK.
      def support=body.bone_chain(result,nodes,ids,arm,[1,2,3,4,5,6,7])
      def axes=b["grip"],rotation=support[1][6]
      mut list palm=[]
      for v in [vec.vsub(support[0][6],axes[0]),qrotate(rotation,[0.082,-0.081,0.067]),qrotate(rotation,[-0.038,-0.008,0.052])] {
         for i in [1,2,3] { palm=palm.append(vec.vdot(v,axes[i])) }
      }
      b["service_hand"]=palm
   } elif b.contains("service_hand") { b.remove("service_hand") }
   if _hand_debug {
      ;; Where the wrists really ended up, after every pass.
      def rec=b.get("hand_debug",{})
      def support=body.bone_chain(result,nodes,ids,arm,[1,2,3,4,5,6,7])
      def trigger=body.bone_chain(result,nodes,ids,arm,[1,2,3,8,9,10,11])
      rec["support_at"]=support[0][6] rec["trigger_at"]=trigger[0][6]
      ;; How far each hand ended up turned from its hold (degrees).
      for side in [["support",support],["trigger",trigger]] {
         def want=rec.get(to_str(side[0])+"_q",[])
         if want.len==4 { rec[to_str(side[0])+"_turn"]=2.0*acos(bound(abs(_qdot(want,side[1][1][6])),0.0,1.0))*57.29577951308232 }
      }
      rec["armed"]=armed && b.get("grip",[]).len==4
      b["hand_debug"]=rec
   }
   ;; The shoulder camera hangs the weapon from this height. Without it a
   ;; landing drops the body away from the gun.
   def frame=body.chest(binding,result,nodes)
   def list middle=frame[0]
   ;; Advance hanging cloth and attached gear on the chest frame. The state is
   ;; owned by whoever created it under b["secondary"]; recall simply steps it.
   if is_dict(b.get("secondary",0)) && b["secondary"].len>0 {
      def list back=qrotate(frame[1],[0.0,-0.05,-0.09])
      def list at=vec.vadd(middle,back)
      def list vel=[float(b["vx"]),float(b.get("vy",0.0)),float(b["vz"])]
      def list lag=secondary.step_body(b,at,frame[1],vel,dt>0.0 ? dt : 1.0/60.0)
      b["secondary_at"]=at b["secondary_far"]=lag
   }
   b["torso"]=float(middle[1])-float(b["y"])
   ;; Pelvis and chest in the world, so the weapon can stay out of the body.
   b["spine_at"]=[body.hips(binding,result,nodes),middle]
   ;; Where the body stood when the spine was posed: the weapon reads the
   ;; spine a frame later and shifts it by the body's travel since.
   b["spine_from"]=[float(b["x"]),float(b["y"]),float(b["z"])]
}

fn player_pose(dict binding,dict b,dict data={}) dict {
   if binding.contains("clips") && data.contains("gltf") { return _controller_pose(binding,data,b) }
   if !binding.contains("arm") { return {} }
   def list ids=binding["ids"]
   def f64 feet=float(b["feet"]),yaw=_torso_yaw(feet-float(b["yaw"]))
   def f64 aim=float(b["aim"]),lean=float(b["lean"]),recoil=float(b["kick"])
   def f64 pitch=-float(b["pitch"])*(0.55+0.38*aim)-5.0*recoil
   def f64 phase=float(b["phase"]),stride=float(b["stride"])
   def f64 heading=feet*0.017453292519943295
   def f64 ahead=float(b["vx"])*sin(heading)-float(b["vz"])*cos(heading)
   def f64 cycle=ahead< -0.1 ? 1.0-phase : phase
   def f64 lift=b["ground"] ? 0.0 : bound(0.5+float(b["vy"])*0.09,0.0,1.0)
   def f64 bob=sin(phase*6.28318530718)
   def ik=aim_angles(0.281,0.238,float(b.get("reach",0.48))-0.07*recoil)
   def int arm=binding["arm"]
   def result=dict(24)
   result[arm]={"node":arm,"T":[b["x"],float(b["y"])-0.18,b["z"]],"R":qaxis(1,180.0-feet)}
   for j in [1,2,3,5,6,9,10,12,13,14,15,18,19] {
      mut r=rest_rotation(j)
      if j==2 || j==3 || j==12 || j==13 {
         def f64 w=j==2 ? 0.14 : (j==3 ? 0.35 : (j==12 ? 0.18 : 0.33))
         r=qmul(qaxis(1,w*yaw),qaxis(0,w*pitch))
         if j==3 { r=qmul(qaxis(2,-11.0*lean-14.0*float(b.get("bank",0.0))+2.5*float(b["sway"])),r) }
      } elif j==5 || j==9 || j>=14 {
         r=qslerp(r,pose_rotation(j,true,2.0*cycle),bound(stride,0.0,1.0))
         if j==5 || j==9 {
            def f64 side=j==5 ? 1.0 : -1.0
            def ready=qmul(qaxis(0,float(ik[0])+pitch*0.51-5.0*recoil),qaxis(1,-90.0*side))
            r=qslerp(r,ready,aim)
         } elif j==14 || j==18 { r=qmul(qaxis(0,(j==14 ? -28.0 : -12.0)*lift),r) }
         else { r=qmul(qaxis(0,39.0*lift),r) }
      } elif j==6 || j==10 {
         r=qslerp(r,qaxis(2,(j==6 ? 1.0 : -1.0)*float(ik[1])),aim)
      }
      def rec={"node":ids[j],"R":qnorm(r)}
      if j==1 { rec["T"]=[0.0,0.87-0.032*bob*bob*stride-0.083*float(b["land"]),0.0] }
      result[ids[j]]=rec
   }
   result
}

;; Arm-versus-torso clearance. The torso is an elliptic profile along the
;; hips-to-neck line, measured from the robot's plates (pelvis, abdomen,
;; chest). Elbows and forearms that sink into it swivel about the
;; shoulder-to-wrist line, so a hand on a grip or a rung stays put.
mut bool _arm_clear_read=false
mut bool _arm_clear=true
mut bool _arm_clear_trace=false

fn _torso_depth(list frame,list p,f64 limb) f64 {
   def rel=vec.vsub(p,frame[0])
   _torso_profile(vec.vdot(rel,frame[1]),vec.vdot(rel,frame[2]),vec.vdot(rel,frame[3]),limb)
}

fn _torso_profile(f64 h,f64 lateral,f64 front,f64 limb) f64 {
   if h< -0.10 || h>0.62 { return 0.0 }
   mut f64 w=0.135
   mut f64 d=0.082
   if h>0.15 && h<=0.34 { w=0.092 d=0.072 }
   if h>0.34 { def f64 t=bound((h-0.34)/0.26,0.0,1.0) w=0.118+0.047*t d=0.100 }
   def f64 x=lateral/(w+limb)
   def f64 z=front/(d+limb)
   def f64 e=x*x+z*z
   if e>=1.0 { return 0.0 }
   (1.0-sqrt(e))*(d+limb)
}

;; Contact a limb may keep with the torso shell before the arm clearance
;; swivels the elbow: the pose check's own TORSO threshold. Clearing every
;; graze swung the katana's elbows 40-90 degrees on nearly every frame and
;; folded the wrists past 60 (move-and-look suite WRIST).
def f64 ARM_CONTACT=0.01

fn _arm_contact(list frame,list p,f64 limb) f64 {
   def f64 d=_torso_depth(frame,p,limb)
   d>ARM_CONTACT ? d-ARM_CONTACT : 0.0
}

fn _arm_depth(list frame,list elbow,list wrist) f64 {
   ;; Check the forearm midpoint as well as both thirds. An elbow and
   ;; wrist on opposite sides of the chest can both appear clear.
   mut f64 sum=_arm_contact(frame,elbow,0.045)
   def span=vec.vsub(wrist,elbow)
   sum+=_arm_contact(frame,vec.vmad(elbow,span,0.33),0.042)
   sum+=_arm_contact(frame,vec.vmad(elbow,span,0.50),0.042)
   sum+_arm_contact(frame,vec.vmad(elbow,span,0.67),0.040)
}

;; Wrist against contact in the arm clearance search: ten degrees of wrist
;; past 45 cost about as much as 5 cm of summed contact. At 0.11 the search
;; bought any clearance with the wrist (rifle firing hand p90 121 degrees).
def f64 ARM_WRIST_WEIGHT=3.0

;; The same weight in third person (see `_clear_arms`).
def f64 ARM_WRIST_OUTSIDE=0.11

;; A firing hand keeps its finger on the trigger from outside too. More
;; than this traded the wrist for forearms through the chest plate.
def f64 ARM_WRIST_FIRING=0.20

;; Cost of a wrist bent past 45 degrees between the forearm (elbow to
;; wrist) and the hand's knuckle line, for the arm clearance search.
fn _wrist_excess(list wrist,list elbow,list knuckle) f64 {
   def fw=vec.vunit(vec.vsub(wrist,elbow))
   def f64 bend=acos(bound(vec.vdot(fw,knuckle),-1.0,1.0))
   bend>0.785 ? 0.096*(bend-0.785) : 0.0
}

fn _qdot(list a,list b) f64 { float(a[0])*float(b[0])+float(a[1])*float(b[1])+float(a[2])*float(b[2])+float(a[3])*float(b[3]) }

;; How far an elbow sits short of its own side of the body: at least
;; ELBOW_SIDE out from the midline. Clearing the chest alone let the
;; katana guard swing both elbows up and across, the upper arms crossed in
;; an X over the chest plate (pose matrix 03-melee). `out` is +1 for the
;; right arm, -1 for the left.
def f64 ELBOW_SIDE=0.06

fn _arm_crossing(list frame,list elbow,f64 out,f64 least=ELBOW_SIDE) f64 {
   def f64 x=vec.vdot(vec.vsub(elbow,frame[0]),frame[2])*out
   x<least ? least-x : 0.0
}

;; A shouldered gun turns the chest and carries its grip to the midline or
;; past it. Holding that elbow ELBOW_SIDE out folded the firing wrist to 90
;; degrees and dragged the finger off the trigger. Let it hang under the
;; line from shoulder to wrist instead, at most ELBOW_HANG inside it.
def f64 ELBOW_HANG=0.06

fn _elbow_side(list frame,list shoulder,list wrist,list elbow,f64 out) f64 {
   def axis=vec.vsub(wrist,shoulder)
   def f64 t=vec.vdot(vec.vsub(elbow,shoulder),axis)/vec.vdot(axis,axis)
   def f64 x=vec.vdot(vec.vsub(vec.vmad(shoulder,axis,t),frame[0]),frame[2])*out-ELBOW_HANG
   x<ELBOW_SIDE ? x : ELBOW_SIDE
}

;; The torso profile's frame on the posed body: [hips, up to the neck,
;; across to the right shoulder, forward]. Across runs between the shoulder
;; joints (upper-arm roots): the clavicle roots both sit on the spine 2 mm
;; apart, so an axis from them pointed anywhere and the depth test measured
;; along a random line (pose matrix katana, relay_floor).
fn _torso_frame(dict binding,dict pose,list nodes,list cl,list cr) list {
   def spine=body.bone_chain(pose,nodes,binding["ids"],binding["arm"],[1,2,3,12])
   _torso_axes(spine[0][0],spine[0][3],cl,cr)
}

fn _torso_axes(list hips,list neck,list cl,list cr) list {
   def up=vec.vunit(vec.vsub(neck,hips))
   def across=vec.vsub(cr,cl)
   def lat=vec.vunit(vec.vsub(across,vec.vscale(up,vec.vdot(across,up))))
   [hips,up,lat,vec.vcross(up,lat)]
}

;; Last word on where the receiver sits: after the stow and the reach fit,
;; on this frame's pose, push it out of the torso profile the arm clearance
;; and the pose check use. Samples run along the barrel from just behind
;; the grip (the stock belongs at the shoulder) plus both hand contacts.
;; The weapon's own test runs a frame earlier on a pelvis-to-chest capsule
;; that ends mid-torso: with the body pitched over a rifle folded against a
;; wall the grip sat 6 cm above its cap, inside the upper chest (pose matrix
;; wallrun_gun landing, TORSO 9 and WEAPON 8 frames).
def f64 RECEIVER_REACH=0.40
def f64 RECEIVER_LIMB=0.02

fn _receiver_clear(dict b,list frame) {
   def axes=b["grip"],c=b.get("contacts",[])
   mut list offsets=[]
   for i in range(7) { offsets=offsets.append([0.0,0.0,-0.05+(RECEIVER_REACH+0.05)*float(i)/6.0]) }
   if c.len>=12 { for k in [0,6] { offsets=offsets.append([float(c[k]),float(c[k+1]),float(c[k+2])]) } }
   mut list p=axes[0]
   for pass_i in range(3) {
      mut f64 deepest=0.0
      mut list push=[]
      for o in offsets {
         def pt=vec.vadd(p,vec.vadd(vec.vscale(axes[1],float(o[0])),vec.vmad(vec.vscale(axes[2],float(o[1])),axes[3],float(o[2]))))
         def f64 dep=_torso_depth(frame,pt,RECEIVER_LIMB)
         if dep>deepest {
            deepest=dep
            ;; Out along the profile's own normal, level with the sample.
            def rel=vec.vsub(pt,frame[0])
            def f64 x=vec.vdot(rel,frame[2]),z=vec.vdot(rel,frame[3])
            def out=vec.vadd(vec.vscale(frame[2],x),vec.vscale(frame[3],z>0.0 ? z : 0.0))
            push=vec.vdot(out,out)>0.000001 ? vec.vunit(out) : frame[3]
         }
      }
      if deepest<=0.0 { break }
      p=vec.vmad(p,push,deepest+0.004)
   }
   axes[0]=p
}

;; Cosine of 64 degrees between hand and forearm.
def f64 PALM_BEND=0.438371

;; Solve at the palm, not the wrist. The two can be a hand span apart
;; during a cut. A turn about the wrist alone pulls the fingers off the
;; handle. Carry the wrist around the contact and reach again instead.
fn _seat_palm(dict binding,dict pose,list nodes,int j,list chain,dict b,f64 bend) {
   def ids=binding["ids"]
   def set=binding[j==5 ? "fingers_left" : "fingers_right"]
   def axis=binding[j==5 ? "wrist_left" : "wrist_right"]
   def pivot=set["centre"]
   def anchor=vec.vadd(chain[0][6],qrotate(chain[1][6],pivot))
   def axes=b["grip"]
   def outward=vec.vscale(axes[1],j==5 ? -1.0 : 1.0)
   def bool seated=j==9 || float(b.get("service",0.0))<=0.0
   def f64 limit=vec.vdot(vec.vsub(anchor,axes[0]),outward)-0.010
   mut list links=chain
   for pass in range(6) {
      def fore=vec.vunit(vec.vsub(links[0][6],links[0][5]))
      def hand=links[1][6],ahead=qrotate(hand,axis)
      def f64 dot=bound(vec.vdot(ahead,fore),-1.0,1.0)
      if dot>=bend { return }
      def f64 turn=1.0-acos(bend)/acos(dot)
      def q=qslerp([0.0,0.0,0.0,1.0],qbetween(ahead,fore),turn)
      mut list next=qnorm(qmul(q,hand))
      ;; The bend correction can roll a wrist through the receiver.
      ;; Rotate about the fixed contact on the same side of the grip.
      def offset=qrotate(next,pivot)
      def f64 across=vec.vdot(offset,outward)
      if seated && across>limit {
         def flat=vec.vmad(offset,outward,-across)
         def f64 span=vec.vdot(offset,offset)-limit*limit
         if span>0.0 && vec.vdot(flat,flat)>0.000001 {
            def edge=vec.vmad(vec.vscale(outward,limit),vec.vunit(flat),sqrt(span))
            next=qnorm(qmul(qbetween(offset,edge),next))
         }
      }
      def target=vec.vsub(anchor,qrotate(next,pivot))
      ;; The elbow keeps its bend. Pushing it back here threw it 6 cm into
      ;; the ribs in the frame a wrist reached its limit.
      def pole=vec.vsub(links[0][5],links[0][4])
      def parent=body.bone_limb(pose,nodes,ids,links,j,target,pole,1.0)
      _=body.bone_turn(pose,ids[j+2],next,parent,1.0)
      if pass<5 { links=body.bone_chain(pose,nodes,ids,binding["arm"],[1,2,3,j-1,j,j+1,j+2]) }
   }
}

fn _half_turn(f64 a) f64 { a>3.14159265358979 ? a-6.28318530717959 : a< -3.14159265358979 ? a+6.28318530717959 : a }

;; Hands on a weapon leave the elbow one freedom: its place on the circle
;; about the shoulder-to-wrist line. Score that whole circle every frame and
;; walk toward the best spot from where the elbow stood last frame. Picking
;; afresh each frame let two equal spots trade places, and an elbow jumped up
;; to 45 cm in one frame.
def f64 ELBOW_EASE=16.0
def f64 ELBOW_TURN=8.0

;; How far outside its hand a rifle's support elbow stays, across the view.
;; From the eye it needs twice as much: closer in, the wrist passes its limit
;; and the fingers climb over the rail. Both hands share a pistol's grip, so
;; its arms only stay uncrossed.
def f64 ELBOW_ASIDE=0.10

;; Costs: contact with the torso (per metre), wrist bend, a rifle's support
;; elbow riding high, an elbow inside its hand, contact met on the way to a
;; better spot, and leaving where it stands (per radian).
def f64 ELBOW_DEEP=10.0
def f64 ELBOW_SINK=1.0
def f64 ELBOW_INSIDE=3.0
def f64 ELBOW_PATH=5.0

;; Pull towards the shoulder line while aiming at the floor.
def f64 ELBOW_LIFT=0.05
def f64 ELBOW_STAY=0.002

fn _profile_contact(f64 h,f64 x,f64 z,f64 limb) f64 {
   def f64 d=_torso_profile(h,x,z,limb)-ARM_CONTACT
   d>0.0 ? d : 0.0
}

;; The torso is at most 165 mm wide on either side, 100 mm deep.
;; A segment entirely beyond one face misses every sample of the profile.
fn _forearm_depth(f64 h,f64 x,f64 z,f64 wh,f64 wx,f64 wz) f64 {
   if (z>=0.145 && wz>=0.145) || (z<= -0.145 && wz<= -0.145) ||
   (x>=0.210 && wx>=0.210) || (x<= -0.210 && wx<= -0.210) { return 0.0 }
   def f64 dh=wh-h,dx=wx-x,dz=wz-z
   _profile_contact(h,x,z,0.045)+
   _profile_contact(h+dh*0.33,x+dx*0.33,z+dz*0.33,0.042)+
   _profile_contact(h+dh*0.50,x+dx*0.50,z+dz*0.50,0.042)+
   _profile_contact(h+dh*0.67,x+dx*0.67,z+dz*0.67,0.040)
}

;; The elbow's turn about shoulder-to-wrist, in radians from where the grip
;; solve left it. `b["elbow_at"]` holds each side's last bend direction in
;; the torso's own axes.
fn _elbow_turn(dict b,list frame,list chain,list knuckle,int side,f64 dt) f64 {
   def shoulder=chain[0][4],elbow=chain[0][5],wrist=chain[0][6]
   def axis=vec.vunit(vec.vsub(wrist,shoulder)),arm=vec.vsub(elbow,shoulder)
   def f64 along=vec.vdot(arm,axis)
   def centre=vec.vmad(shoulder,axis,along),bend=vec.vsub(arm,vec.vscale(axis,along))
   def f64 radius=sqrt(vec.vdot(bend,bend))
   if radius<0.004 { return 0.0 }
   def want=vec.vscale(bend,1.0/radius)
   def int slot=int(b.get("slot",-1))
   def f64 out=side==1 ? 1.0 : -1.0,outside=1.0-_eye_weight(b)
   def bool gun=int(b["tool"])!=0 && slot!=4
   def f64 least=side==1 && (gun || slot==4) ? _elbow_side(frame,shoulder,wrist,elbow,out) : ELBOW_SIDE
   ;; Aiming at the floor, the firing elbow lifts over the stock.
   def f64 raise_=side==1 && gun ? 0.10*bound((-float(b["grip"][3][1])-0.50)/0.25,0.0,1.0) : 0.0
   def f64 top=vec.vdot(vec.vsub(shoulder,frame[0]),frame[1])+0.06+raise_
   def f64 view=float(b["yaw"])*0.017453292519943295,flown=bound(float(b.get("fly_w",0.0)),0.0,1.0)
   ;; Start that lift early. Waiting until the low elbow had folded the wrist
   ;; past its limit pulled the finger off the trigger on the way up.
   ;; Both the view and the gun must point down: a gun also dips as it is
   ;; drawn after a climb.
   def f64 lift=side==1 && gun ? ELBOW_LIFT*(1.0-flown)*bound((-float(b["pitch"])-24.0)/6.0,0.0,1.0)*bound((-float(b["grip"][3][1])-0.50)/0.10,0.0,1.0) : 0.0
   def f64 wrist_weight=ARM_WRIST_FIRING+(ARM_WRIST_WEIGHT-ARM_WRIST_FIRING)*(1.0-outside)
   def f64 hang=side==0 && gun ? ELBOW_SINK*(1.0-0.7*outside) : 0.0
   ;; Across the view on foot; in flight the whole hold rolls with the gun.
   def across=vec.vunit(vec.vmad(vec.vscale([cos(view),0.0,sin(view)],1.0-flown),b["grip"][1],flown))
   def list aside=[float(across[0])*out,float(across[1])*out,float(across[2])*out,slot==4 ? -1.0 : (side==0 && slot!=0 ? ELBOW_ASIDE*(2.0-outside) : 0.0)]
   ;; Start from last frame's direction, carried onto this frame's circle.
   mut list from=want
   def kept=b.get("elbow_at",[[],[]])[side]
   mut bool fresh=true
   if kept.len==4 {
      def f64 since=float(b["clock"])-float(kept[3])
      if since>=0.0 && since<0.1 {
         def was=vec.vadd(vec.vscale(frame[1],kept[0]),vec.vmad(vec.vscale(frame[2],kept[1]),frame[3],kept[2]))
         def flat=vec.vsub(was,vec.vscale(axis,vec.vdot(was,axis)))
         if vec.vdot(flat,flat)>0.01 { from=vec.vunit(flat) fresh=false }
      }
   }
   def tangent=vec.vcross(axis,from)
   ;; Project the reach circle once. Each trial is a pair of scalar
   ;; weights on the same two radii. Forearm length is invariant too.
   def centre_rel=vec.vsub(centre,frame[0]),end_rel=vec.vsub(wrist,frame[0])
   def f64 ch=vec.vdot(centre_rel,frame[1]),cx=vec.vdot(centre_rel,frame[2]),cz=vec.vdot(centre_rel,frame[3])
   def f64 wh=vec.vdot(end_rel,frame[1]),wx=vec.vdot(end_rel,frame[2]),wz=vec.vdot(end_rel,frame[3])
   def f64 fh=vec.vdot(from,frame[1]),fx=vec.vdot(from,frame[2]),fz=vec.vdot(from,frame[3])
   def f64 th0=vec.vdot(tangent,frame[1]),tx=vec.vdot(tangent,frame[2]),tz=vec.vdot(tangent,frame[3])
   def fore=vec.vsub(wrist,elbow),offset=vec.vsub(wrist,centre)
   def f64 inv_len=1.0/sqrt(vec.vdot(fore,fore))
   def f64 wc=vec.vdot(offset,knuckle),wf=vec.vdot(from,knuckle),wt=vec.vdot(tangent,knuckle)
   def f64 ac=float(aside[3])+vec.vdot(offset,aside),af=vec.vdot(from,aside),at=vec.vdot(tangent,aside)
   mut f64 best=1.0e9,goal=0.0,through=0.0
   mut f64 span=0.2617993877991494
   ;; Walk both ways, then bisect around the winner three times. Charge
   ;; for crossing the ribs in the coarse walk, as well as ending inside.
   for level in range(4) {
      def f64 mid=goal
      for direction in range(2) {
         def f64 sign=(direction==0)==(level==0) ? 1.0 : -1.0
         mut f64 path=0.0
         for i in range(level==0 ? direction : 1,level==0 ? 13 : 2) {
            if level==0 && !fresh && ELBOW_PATH*path>=best { break }
            def f64 angle=mid+sign*float(i)*span
            def f64 u=radius*cos(angle),v=radius*sin(angle)
            def f64 h=ch+fh*u+th0*v,x=cx+fx*u+tx*v,z=cz+fz*u+tz*v
            def f64 dep=_forearm_depth(h,x,z,wh,wx,wz)
            if level==0 {
               if i==0 { through=dep } elif dep-through>path { path=dep-through }
            }
            def f64 rise=h-top,cross=least-x*out,inside=ac-af*u-at*v
            mut f64 cost=ELBOW_DEEP*dep+(cross>0.0 ? cross : 0.0)+hang*(rise+0.30)
            if rise>0.0 { cost+=4.0*rise }
            elif lift>0.0 { cost-=lift*rise }
            if inside>0.0 { cost+=ELBOW_INSIDE*inside }
            if !fresh { cost+=ELBOW_PATH*path+ELBOW_STAY*abs(angle) }
            if cost>=best { continue }
            def f64 alignment=(wc-wf*u-wt*v)*inv_len
            if alignment<0.7073882691671998 {
               cost+=wrist_weight*0.096*(acos(bound(alignment,-1.0,1.0))-0.785)
            }
            if cost<best { best=cost goal=angle }
         }
      }
      span*=0.5
   }
   def f64 pace=bound(dt,0.0,0.1)
   ;; Leave a contact up to twice as fast.
   def f64 hurry=1.0+bound(through/0.03,0.0,1.0)
   def f64 turn=fresh ? goal : bound(goal*(1.0-exp(-ELBOW_EASE*hurry*pace)),-ELBOW_TURN*hurry*pace,ELBOW_TURN*hurry*pace)
   def now=vec.vmad(vec.vscale(from,cos(turn)),tangent,sin(turn))
   mut list both=b.get("elbow_at",[[],[]])
   both[side]=[vec.vdot(now,frame[1]),vec.vdot(now,frame[2]),vec.vdot(now,frame[3]),float(b["clock"])]
   b["elbow_at"]=both
   atan2(vec.vdot(axis,vec.vcross(want,now)),vec.vdot(want,now))
}

;; Turn an arm about its shoulder-to-wrist line. The wrist stays put.
fn _swivel_arm(dict pose,list ids,list chain,int j,list axis,f64 th) {
   if abs(th)<0.0005 { return }
   def q=_axis_angle(axis,th)
   def upper=pose.get(ids[j]),hand=pose.get(ids[j+2])
   if !upper.contains("base_rotation") { upper["base_rotation"]=upper["R"] }
   if !hand.contains("base_rotation") { hand["base_rotation"]=hand["R"] }
   upper["R"]=qnorm(qmul(qinverse(chain[1][3]),qmul(q,chain[1][4])))
   ;; Forearm keeps its local turn; the hand keeps its world turn.
   def fore=qmul(q,chain[1][5])
   hand["R"]=qnorm(qmul(qinverse(fore),chain[1][6]))
}

fn _clear_arms(dict binding,dict pose,list nodes,dict b,f64 dt) {
   if !_arm_clear_read {
      _arm_clear_read=true
      _arm_clear=!cmn.env_truthy("NY_ARM_CLEAR_OFF")
      _arm_clear_trace=cmn.env_truthy("NY_ARM_CLEAR_TRACE")
   }
   if !_arm_clear { return }
   def ids=binding["ids"],arm=binding["arm"]
   ;; Both shoulders are fixed while each arm swivels about its wrist axis.
   def chains=body.arm_chains(pose,nodes,ids,arm)
   def left=chains[0],right=chains[1]
   def frame=_torso_axes(left[0][0],chains[2],left[0][4],right[0][4])
   def hips=frame[0],up=frame[1]
   mut list swing=b.get("arm_clear",[0.0,0.0])
   if swing.len!=2 { swing=[0.0,0.0] }
   def f64 rate=bound(dt*16.0,0.0,1.0)
   ;; Seen from outside the arms keep the old balance: a straight wrist there
   ;; left the forearms through the belly (body suite TORSO 1 -> 23,
   ;; third-person katana 20 -> 60), while in first person the folded wrist is
   ;; what shows.
   def f64 cost_wrist=ARM_WRIST_OUTSIDE+(ARM_WRIST_WEIGHT-ARM_WRIST_OUTSIDE)*_eye_weight(b)
   def bool held=b.get("tracked",false) && b.get("grip",[]).len==4
   mut list bent=[-1.0,-1.0]
   binding["wrist_bent"]=bent
   for side in range(2) {
      def int j=side==0 ? 5 : 9
      def chain=side==0 ? left : right
      def shoulder=chain[0][4],elbow=chain[0][5],wrist=chain[0][6]
      def axis0=vec.vsub(wrist,shoulder)
      def f64 reach=sqrt(vec.vdot(axis0,axis0))
      if held && reach>0.05 {
         def knuckle=qrotate(chain[1][6],binding[j==5 ? "wrist_left" : "wrist_right"])
         def axis=vec.vscale(axis0,1.0/reach)
         def f64 th=_elbow_turn(b,frame,chain,knuckle,side,dt)
         _swivel_arm(pose,ids,chain,j,axis,th)
         ;; How straight that leaves the wrist, for `_seat_palm`.
         bent[side]=vec.vdot(knuckle,vec.vunit(vec.vsub(axis0,qrotate(_axis_angle(axis,th),vec.vsub(elbow,shoulder)))))
         swing[side]=0.0
         continue
      }
      mut f64 target=0.0
      def f64 out=j==9 ? 1.0 : -1.0
      def f64 before=_arm_depth(frame,elbow,wrist)+_arm_crossing(frame,elbow,out,ELBOW_SIDE)
      mut f64 after=before
      if before>0.0 && reach>0.05 {
         def axis=vec.vscale(axis0,1.0/reach)
         def f64 top=vec.vdot(vec.vsub(shoulder,hips),up)+0.06
         ;; Each valid elbow lies on a circle about shoulder-to-wrist.
         ;; Build its basis once so both candidate directions share the
         ;; same radius. Bias toward the previous side to avoid flipping
         ;; branches when the weapon passes straight across the torso.
         def offset=vec.vsub(elbow,shoulder)
         def centre=vec.vmad(shoulder,axis,vec.vdot(offset,axis))
         def radial=vec.vsub(elbow,centre),tangent=vec.vcross(axis,radial)
         def f64 last=float(swing[side])
         def knuckle=qrotate(chain[1][6],binding[j==5 ? "wrist_left" : "wrist_right"])
         mut f64 best=before+cost_wrist*_wrist_excess(wrist,elbow,knuckle)+0.002*abs(last)
         for step in range(1,21) {
            def f64 angle=float(step)*0.13089969389957
            def base=vec.vmad(centre,radial,cos(angle))
            def f64 sn=sin(angle)
            for sign in [1.0,-1.0] {
               def f64 th=sign*angle
               def e2=vec.vmad(base,tangent,sign*sn)
               def f64 dep=_arm_depth(frame,e2,wrist)+_arm_crossing(frame,e2,out,ELBOW_SIDE)
               ;; Elbows do not lift past the shoulder line to clear.
               def f64 high=vec.vdot(vec.vsub(e2,hips),up)>top ? 1.0 : 0.0
               def f64 cost=dep+high+cost_wrist*_wrist_excess(wrist,e2,knuckle)+0.00025*float(step)+0.002*abs(_half_turn(th-last))
               if cost<best { best=cost target=th after=dep }
            }
         }
      }
      ;; Move out of contact quickly, then ease back into the authored pose.
      ;; Touching the body, leave at once: a slower arm trailed a leaning
      ;; chest and sank into it.
      def f64 blend=before>after+0.002 ? 1.0-exp(-65.0*bound(dt,0.0,0.1)) : rate
      ;; Take the short way round: an elbow passing over the top went from
      ;; +170 to -120 degrees and dropped through the bottom for one frame.
      def f64 th=_half_turn(float(swing[side])+_half_turn(target-float(swing[side]))*blend)
      swing[side]=th
      if _arm_clear_trace && (before>0.0 || abs(th)>0.01) { print("[armclear]",side==0 ? "left" : "right","depth",before,"left",after,"target",target,"swing",th) }
      if reach<=0.05 { continue }
      def axis1=vec.vscale(axis0,1.0/reach)
      ;; The next weapon's elbows start from here.
      def arm1=vec.vsub(elbow,shoulder)
      def flat=qrotate(_axis_angle(axis1,th),vec.vmad(arm1,axis1,-vec.vdot(arm1,axis1)))
      if vec.vdot(flat,flat)>0.0001 {
         def way=vec.vunit(flat)
         mut list both=b.get("elbow_at",[[],[]])
         both[side]=[vec.vdot(way,up),vec.vdot(way,frame[2]),vec.vdot(way,frame[3]),float(b["clock"])]
         b["elbow_at"]=both
      }
      _swivel_arm(pose,ids,chain,j,axis1,th)
   }
   b["arm_clear"]=swing
}
