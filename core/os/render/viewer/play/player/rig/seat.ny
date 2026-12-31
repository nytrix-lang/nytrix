;; Keywords: driver seat pose steering hands pedals ik
;; The player as a driver. The whole body is placed on the car's own frame:
;; hips in the seat, both hands round the rim of the steering wheel and
;; turning with it, the right one leaving for the gear lever, feet on the
;; pedals. The pose is built from the calm standing one, so any rig that
;; walks can also drive.
module core.os.render.viewer.play.player.rig.seat(sit,blend,copy)
use core
use core.math (sin,cos,sqrt)
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qnorm,qslerp,qaxis,qrotate,qinverse,qaxes)
use core.os.render.viewer.play.player.locomotion as body
use core.os.render.viewer.graphics.geometry.car as shape

fn _on(list at,list q,list p) list { vec.vadd(at,qrotate(q,p)) }

fn copy(dict pose) dict {
   "A pose of its own, safe to change."
   def out=dict(48)
   for id in pose.keys() {
      def key=pose[id]
      if !is_dict(key) { continue }
      def rec={"node":key.get("node",id)}
      if key.contains("R") { rec["R"]=clone(key["R"]) }
      if key.contains("T") { rec["T"]=clone(key["T"]) }
      out[id]=rec
   }
   out
}

fn blend(dict a,dict b,f64 t,int root) dict {
   "Between two poses, joint by joint. The root keeps the place `b` gives it when t is 1."
   def out=dict(48)
   for id in b.keys() {
      def two=b[id],one=a.get(id,0)
      if !is_dict(one) || !one.contains("R") || !two.contains("R") { out[id]=two continue }
      def rec={"node":two.get("node",id),"R":qslerp(one["R"],two["R"],t)}
      if two.contains("T") { rec["T"]=one.contains("T") ? vec.vmad(one["T"],vec.vsub(two["T"],one["T"]),t) : two["T"] }
      out[id]=rec
   }
   out
}

;; Rotation that lays a hand's own palm and finger directions along two in the world.
fn _hand(dict set,list palm,list along) list {
   def a=vec.vunit(set["palm"]),c=vec.vunit(vec.vcross(a,set["along"])),b=vec.vcross(c,a)
   def x=vec.vunit(palm),z=vec.vunit(vec.vcross(x,along)),y=vec.vcross(z,x)
   qnorm(qmul(qaxes(x,y,z),qinverse(qaxes(a,b,c))))
}

fn sit(dict binding,dict data,dict calm,list at,list q,dict want) dict {
   "The driver's pose for a car at `at` turned by `q`. want: turn of the wheel, lever fore, lever across, reach 0..1 of the right hand for the lever, throttle, brake, clutch 0..1, look and nod in degrees, lean and dive in g."
   def nodes=data["gltf"]["nodes"],ids=binding["ids"]
   def int arm=int(binding["arm"])
   def pose=copy(calm)
   def f64 lean=float(want["lean"]),dive=float(want["dive"])
   ;; Hips first: the root hangs from the seat.
   def hip_id=int(ids[1])
   def rest=pose[hip_id].contains("T") ? pose[hip_id]["T"] : nodes[hip_id]["translation"]
   def seat=shape.SEAT()
   pose[arm]={"node":arm,"R":q,"T":_on(at,q,vec.vsub(seat,rest))}
   mut turn=body.bone_turn(pose,hip_id,qmul(q,qaxis(0,-24.0)),q,1.0)
   turn=body.bone_turn(pose,int(ids[2]),qmul(q,qmul(qaxis(2,lean*1.6),qaxis(0,-13.0+dive*1.5))),turn,1.0)
   turn=body.bone_turn(pose,int(ids[3]),qmul(q,qmul(qaxis(2,lean*3.4),qaxis(0,-5.0+dive*3.0))),turn,1.0)
   def chest=turn
   ;; The head stays level with the road and looks into the corner.
   def look=qmul(qaxis(1,-float(want["look"])),qaxis(0,-float(want["nod"])))
   turn=body.bone_turn(pose,int(ids[12]),qmul(q,qmul(qaxis(2,lean*1.5),qslerp([0.0,0.0,0.0,1.0],look,0.4))),chest,1.0)
   turn=body.bone_turn(pose,int(ids[13]),qmul(q,qmul(qaxis(2,-lean*1.2),look)),turn,1.0)
   ;; Legs. The right foot crosses between throttle and brake, the left one
   ;; rests beside the clutch.
   def f64 brake=float(want["brake"]),gas=float(want["throttle"]),clutch=float(want["clutch"])
   def f64 over=brake>0.02 ? (brake*8.0>1.0 ? 1.0 : brake*8.0) : 0.0
   for side in [0,1] {
      def bool left=side==0
      def int j=left ? 14 : 18
      def f64 press=left ? clutch : (over>0.5 ? brake : gas)
      def f64 px=left ? 0.520-0.050*clutch : shape.PEDAL_X(0)+(shape.PEDAL_X(1)-shape.PEDAL_X(0))*over+0.012
      def ankle=_on(at,q,[px,-0.085+0.012*press,(left ? 0.405+0.035*clutch : 0.400+0.040*press)])
      def chain=body.bone_chain(pose,nodes,ids,arm,[1,j,j+1,j+2])
      def shin=body.bone_limb(pose,nodes,ids,chain,j,ankle,qrotate(q,[left ? 0.30 : -0.16,1.0,0.35]),1.0)
      def foot=body.bone_turn(pose,int(ids[j+2]),qmul(q,qmul(qaxis(1,left ? 6.0 : -4.0),qaxis(0,-40.0+18.0*press))),shin,1.0)
      _=body.bone_turn(pose,int(ids[j+3]),foot,foot,1.0)
   }
   ;; Arms.
   def pivot=shape.STEER_PIVOT()
   def rim=qmul(q,qmul(qaxis(0,shape.STEER_TILT*57.29578),qaxis(2,float(want["turn"])*57.29578)))
   def column=qmul(q,qaxis(0,shape.STEER_TILT*57.29578))
   def hub=_on(at,q,pivot)
   def f64 grab=float(want["reach"])
   for side in [0,1] {
      def bool left=side==0
      def set=binding.get(left ? "fingers_left" : "fingers_right",{})
      if set.len==0 { continue }
      def f64 s=left ? 1.0 : -1.0
      ;; At a quarter to three, a little above: palm to the hub, fingers over the far side.
      def f64 a=1.36
      def spoke=qrotate(rim,[s*sin(a),cos(a),0.0]),deep=qrotate(column,[0.0,0.0,1.0])
      def list palm=vec.vunit(vec.vmad(vec.vscale(spoke,-1.0),deep,0.42)),along=vec.vmad(deep,spoke,0.30)
      mut list turn_to=_hand(set,palm,along)
      mut list hold=vec.vadd(hub,vec.vmad(vec.vscale(spoke,shape.STEER_R+0.014),deep,-0.004))
      mut list pole=qrotate(q,[s*0.75,-1.0,-0.25])
      if !left && grab>0.0 {
         ;; The knob under the palm.
         def lever=qmul(q,qmul(qaxis(0,float(want["fore"])*57.29578),qaxis(2,float(want["across"])*57.29578)))
         def knob=vec.vadd(_on(at,q,shape.LEVER_PIVOT()),qrotate(lever,[0.0,0.268,0.0]))
         def down=_hand(set,qrotate(q,[0.25,-1.0,0.10]),qrotate(q,[0.25,-0.10,1.0]))
         ;; Off the rim, over, and down on the knob.
         def f64 e=grab*grab*(3.0-2.0*grab)
         hold=vec.vadd(vec.vmad(hold,vec.vsub(knob,hold),e),qrotate(q,[0.0,0.035*sin(3.14159265*e),-0.03*sin(3.14159265*e)]))
         turn_to=qslerp(turn_to,down,e)
         pole=vec.vmad(pole,vec.vsub(qrotate(q,[-0.6,-1.0,-0.6]),pole),e)
      }
      def int j=left ? 5 : 9
      def wrist=vec.vsub(hold,qrotate(turn_to,set["centre"]))
      ;; The collar gives a little toward the wheel.
      def chain=body.bone_chain(pose,nodes,ids,arm,left ? [1,2,3,4,5,6,7] : [1,2,3,8,9,10,11])
      def fore=body.bone_limb(pose,nodes,ids,chain,j,wrist,pole,1.0)
      _=body.bone_turn(pose,int(ids[j+2]),turn_to,fore,1.0)
      def f64 open=!left ? sin(3.14159265*grab)*0.55 : 0.0
      def list curl=set["fist"],slack=set["rest"],fingers=set["ids"]
      for k in range(fingers.len) { pose[int(fingers[k])]={"node":int(fingers[k]),"R":qslerp(slack[k],curl[k],0.80-open)} }
   }
   pose
}
