;; The walking armature stays resident. Targets are expressed in the
;; interpolated chassis frame, so the controls and hands share one clock.
module core.os.render.viewer.play.player.rig.driver(pose)
use core
use core.math (sin,cos)
use core.os.render.viewer.play.player.locomotion as limbs
use core.os.render.viewer.play.player.rig.seat as seated
use core.os.render.viewer.graphics.geometry.car as shape
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qrotate,qaxis,qslerp,bound)

fn _ease(f64 t,f64 a,f64 b) f64 {
   def f64 u=bound((t-a)/(b-a),0.0,1.0)
   u*u*u*(10.0+u*(6.0*u-15.0))
}

fn _blend(list a,list b,f64 t) list { vec.vmad(a,vec.vsub(b,a),t) }

fn _at(dict frame,list p) list { vec.vadd(frame["origin"],qrotate(frame["rotation"],p)) }

fn pose(dict state,dict data) {
   def nodes=data["gltf"]["nodes"]
   def binding=state.get("binding",{})
   if !binding.contains("ids") || !state.contains("driver") { return }
   def ids=binding["ids"],arm=binding["arm"],calm=binding.get("calm",{})
   if ids.len<22 { return }
   def frame=state["driver"],rot=frame["rotation"],controls=frame["controls"]
   def f64 t=float(frame["seat"]),walk=_ease(t,0.0,0.30),lift=_ease(t,0.23,0.55),slide=_ease(t,0.46,0.84),sit=_ease(t,0.73,0.97)
   def f64 duck=_ease(t,0.14,0.43)*(1.0-sit)
   ;; Walk to a spot behind the open door, duck under the roof line, then
   ;; slide across to the seat. Leaving runs the same path backwards.
   def f64 way=float(frame.get("way",1.0))
   def bool bike=frame.get("moto",false)
   def bool covered=frame.get("covered",false)
   def stand=frame.get("stand",frame["outside"])
   def from=_blend(frame["outside"],stand,walk)
   def face=qmul(rot,qaxis(1,(bike ? -16.0 : -80.0)*way))
   def turn=qslerp(qslerp(qaxis(1,180.0-float(frame["yaw"])),face,_ease(t,0.05,0.34)),rot,_ease(t,0.45,0.84))
   ;; Follow a curved path over the sill. The cushion takes the weight
   ;; before the shoulders straighten and the trailing foot settles.
   def hip=bike ? [0.0,0.436,-0.19] : shape.SEAT()
   def sill=_at(frame,bike ? [0.29*way,0.56,-0.18] : [0.96*way,covered ? 0.055 : 0.155,-0.28])
   def f64 settle=0.084*(1.0-_ease(t,0.69,0.86))-0.013*sin(3.14159265*_ease(t,0.83,0.99))
   def cushion=_at(frame,[hip[0],float(hip[1])+settle,hip[2]])
   ;; Load the planted leg before clearing the sill. Keep the hip low
   ;; under the roof, with a short lateral transfer onto the cushion.
   def f64 shift=sin(3.14159265*lift),stride=sin(6.28318531*walk)
   def hips=vec.vadd(_blend(_blend(from,sill,lift),cushion,slide),
      qrotate(rot,[way*(0.034*stride+0.048*shift),0.018*stride*stride-0.037*shift, -0.075*shift]))
   def pose=dict(32)
   pose[arm]={"node":arm,"T":vec.vsub(hips,qrotate(turn,[0.0,0.87,0.0])),"R":turn}
   for j in range(1,22) {
      def int id=int(ids[j])
      def rest=calm.get(id,{})
      def rec={"node":id,"R":qslerp(rest.get("R",[0.0,0.0,0.0,1.0]),[0.0,0.0,0.0,1.0],lift)}
      if j==1 { rec["T"]=[0.0,0.87,0.0] }
      if j==2 || j==3 { rec["R"]=qmul(qaxis(0,bike ? 12.0*lift+(2.0*float(frame["dive"])-6.0*float(frame.get("weight",0.0)))*sit : (covered ? 31.0 : 20.0)*duck+3.0*sit),rec["R"]) }
      if j==12 {
         rec["R"]=qmul(qaxis(0,bike ? -19.0*lift : -17.0*duck-6.0*sit),rec["R"])
         rec["S"]=frame["cockpit"] ? [0.001,0.001,0.001] : [1.0,1.0,1.0]
      }
      pose[id]=rec
   }
   ;; Let the same calibrated palms and phalanges used by the walking
   ;; rig wrap the rim. Shift reach and body load share the render pose.
   mut dict riding={}
   if !bike && t>0.62 {
      def want={"turn":controls[0],"fore":controls[1],"across":controls[2],"reach":controls[5],
         "throttle":controls[3],"brake":controls[4],"clutch":controls[5],"lean":frame["lean"],"dive":frame["dive"],
         "look":-float(controls[0])*6.0,"nod":0.0}
      riding=seated.sit(binding,data,pose,frame["origin"],rot,want)
      riding[ids[12]]["S"]=pose[ids[12]]["S"]
      if t>=1.0 {
         state["player_pose"]=riding state["pose_changed"]=true
         return
      }
   }
   def arms=limbs.arm_chains(pose,nodes,ids,arm)
   for i in range(2) {
      def f64 s=i==0 ? 1.0 : -1.0
      def int j=5+4*i,k=14+4*i
      if bike {
         def f64 a=float(frame.get("bar",0.0)),x=0.297*s
         def palm=_at(frame,[x*cos(a)-0.38*sin(a),0.615,0.73-x*sin(a)-0.38*cos(a)])
         def f64 hold=_ease(t,0.08,0.52)
         def fore=limbs.bone_limb(pose,nodes,ids,arms[i],j,palm,qrotate(turn,[s*0.68,-1.0,-0.2]),hold)
         _=limbs.bone_turn(pose,ids[j+2],qmul(turn,qaxis(1,-s*90.0)),fore,hold)
         ;; Near boot takes the peg. The far boot sweeps above the tail.
         def bool near=s==way
         def f64 u=near ? _ease(t,0.21,0.51) : _ease(t,0.34,0.89)
         def f64 arc=sin(3.14159265*u)
         def boot=vec.vadd(from,qrotate(turn,[s*0.12,-0.766,0.0]))
         def f64 foot_down=near ? sit*float(frame.get("foot_down",0.0)) : 0.0
         def peg=_at(frame,[s*(0.193+0.098*foot_down),-0.075-0.335*foot_down,-0.142])
         def foot=vec.vadd(_blend(boot,peg,u),qrotate(rot,[way*(near ? 0.0 : -0.205)*arc,(near ? 0.126 : 0.91)*arc,(near ? 0.06 : -0.49)*arc]))
         def leg=limbs.bone_chain(pose,nodes,ids,arm,[1,k,k+1,k+2])
         def shin=limbs.bone_limb(pose,nodes,ids,leg,k,foot,qrotate(turn,[s*0.43,0.42,1.0]),1.0)
         _=limbs.bone_turn(pose,ids[k+2],qmul(turn,qaxis(0,-11.0*u)),shin,1.0)
         continue
      }
      def f64 angle=float(controls[0]),tilt=shape.STEER_TILT
      def f64 dx=s*shape.STEER_R*cos(angle),dy=s*shape.STEER_R*sin(angle)
      def grip=vec.vadd(shape.STEER_PIVOT(),[dx,dy*cos(tilt),dy*sin(tilt)-0.055])
      def shifter=vec.vadd(shape.LEVER_PIVOT(),[-0.20*sin(float(controls[2])),0.21,0.20*sin(float(controls[1]))])
      def hand=_blend(grip,shifter,i==1 ? float(controls[5]) : 0.0)
      def bool leading=(i==0)==(way>0.0)
      def hold=leading ? [way*0.69,0.39,0.29] : [way*0.66,0.45,-0.43]
      def target=_at(frame,_blend(hold,hand,_ease(t,leading ? 0.42 : 0.63,leading ? 0.78 : 0.94)))
      def f64 reach=_ease(t,0.035,0.39)
      def fore=limbs.bone_limb(pose,nodes,ids,arms[i],j,target,qrotate(turn,[s*0.68,-1.0,-0.2]),reach)
      _=limbs.bone_turn(pose,ids[j+2],qmul(turn,qaxis(1,-s*90.0)),fore,reach)
      ;; The inside leg clears the sill first. The trailing foot pushes
      ;; from the ground to the step before swinging into the footwell.
      def f64 delay=leading ? 0.0 : 0.15
      def f64 step=_ease(t,0.27+delay,0.50+delay),inside=_ease(t,0.50+delay,0.80+delay)
      def int pedal=i==0 ? 2 : (float(controls[4])>0.01 ? 1 : 0)
      def where=[shape.PEDAL_X(pedal),-0.108,0.401+0.055*float(controls[3+pedal])]
      ;; Plant each foot in world space while the other takes its step.
      ;; Mirroring the approach swaps the support leg, also on exit.
      def f64 plant_t=leading ? _ease(t,0.0,0.16) : _ease(t,0.12,0.305)
      def toe=[s*0.12,-0.766,0.0]
      def start=vec.vadd(frame["outside"],qrotate(qaxis(1,180.0-float(frame["yaw"])),toe))
      def stop=vec.vadd(stand,qrotate(face,toe))
      def ground=_blend(start,stop,plant_t)
      ground[1]=float(ground[1])+0.094*sin(3.14159265*plant_t)
      def f64 arc=0.14*sin(3.14159265*step)+0.085*sin(3.14159265*inside)
      def plant=_blend(_blend(ground,_at(frame,[0.80*way,-0.072,leading ? 0.11 : -0.19]),step),_at(frame,where),inside)
      def foot=vec.vadd(plant,qrotate(rot,[0.0,arc,0.0]))
      def leg=limbs.bone_chain(pose,nodes,ids,arm,[1,k,k+1,k+2])
      def shin=limbs.bone_limb(pose,nodes,ids,leg,k,foot,qrotate(turn,[s*0.16,1.0,0.72]),1.0)
      _=limbs.bone_turn(pose,ids[k+2],qmul(turn,qaxis(0,-21.0*inside)),shin,1.0)
   }
   if riding.len>0 {
      ;; Blending two elbow solutions can switch the arc of the forearm
      ;; halfway through a reach. Interpolate the actual grip positions,
      ;; then solve once on the blended torso using a stable elbow pole.
      def f64 w=_ease(t,0.62,1.0)
      def result=seated.blend(pose,riding,w,arm)
      def start=limbs.arm_chains(pose,nodes,ids,arm)
      def end=limbs.arm_chains(riding,nodes,ids,arm)
      for i in range(2) {
         def int j=5+4*i
         def f64 side=i==0 ? 1.0 : -1.0
         for k in range(j,j+3) { result[ids[k]]["R"]=pose[ids[k]]["R"] }
         def chain=limbs.bone_chain(result,nodes,ids,arm,[1,2,3,j-1,j,j+1,j+2])
         def hand=_blend(start[i][0][6],end[i][0][6],w)
         def fore=limbs.bone_limb(result,nodes,ids,chain,j,hand,qrotate(turn,[side*0.75,-1.0,-0.25]),1.0)
         _=limbs.bone_turn(result,ids[j+2],qslerp(start[i][1][6],end[i][1][6],w),fore,1.0)
      }
      result[ids[12]]["S"]=pose[ids[12]]["S"]
      state["player_pose"]=result
   } else { state["player_pose"]=pose }
   state["pose_changed"]=true
}
