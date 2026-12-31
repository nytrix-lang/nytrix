;; Keywords: humanoid skeleton T-pose joints proportions fingers bind skin
;; A square T-pose from a few body proportions. Shoulder, elbow and wrist
;; share one line at right angles to the spine; hip, knee and ankle share one
;; plumb line; palms face the floor and fingers lie straight. The names and
;; order are the ones the movement, hand and ragdoll solvers bind to.
module core.os.render.viewer.play.player.rig.skeleton(proportions,joints,attach,FAN,PHALANGES)
use core
use core.math.parse.3d.gltf.builder as gb
use core.os.render.viewer.graphics.geometry.vector as v
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qrotate,qinverse,qnorm,qbetween,qaxes)

fn proportions(dict change={}) dict {
   "Default measurements in mm. Pass only the ones to change."
   def d={"hips":981.0,"waist":1040.0,"chest":1246.0,"neck":1497.0,"head":1624.0,"spine_z":-20.0,
      "collar":22.0,"shoulder":158.0,"upper_arm":291.0,"forearm":240.0,"arm_y":1423.0,"arm_z":-55.0,
      "leg_x":110.0,"leg_z":-28.0,"hip_y":928.0,"thigh":413.0,"shin":413.0,"toe_y":34.0,"toe_z":104.0}
   for key in change.keys() { d[key]=change[key] }
   d
}

;; The hand's own frame, shared with the grip solver: knuckles as seen from
;; the wrist in metres, and each finger joint's turn in an open resting grip.
def list KNUCKLES=[[-0.011,-0.032,0.034],[0.022,-0.050,0.079],[0.040,-0.048,0.065],[0.050,-0.045,0.049],[0.058,-0.045,0.030]]
def list PHALANGES=[[0.0380,0.0220],[0.0426,0.0253],[0.0480,0.0281],[0.0431,0.0272],[0.0316,0.0198]]
def list RESTING=[[[-0.4232,-0.4563,0.0704,0.7796],[0.1513,0.0661,-0.0961,0.9816],[0.1851,-0.0019,0.0069,0.9827]],
   [[-0.1994,0.4530,0.0448,0.8678],[0.2629,-0.0101,0.0757,0.9618],[0.0535,0.0073,0.0383,0.9978]],
   [[-0.2117,0.4460,0.0836,0.8656],[0.3606,-0.0028,0.0313,0.9322],[0.0289,0.0150,0.0469,0.9984]],
   [[-0.1423,0.4369,0.1271,0.8790],[0.3793,-0.0011,-0.0585,0.9234],[0.0446,0.0077,0.0158,0.9989]],
   [[-0.0853,0.4372,0.1365,0.8849],[0.2775,-0.0002,-0.0607,0.9588],[0.1143,-0.0226,-0.0533,0.9918]]]

;; Where each left digit points in the T-pose.
def list FAN=[[0.74,-0.16,0.66],[1.0,0.0,0.050],[1.0,0.0,0.0],[1.0,0.0,-0.045],[1.0,0.0,-0.095]]
def list DIGITS=["Thumb","Index","Middle","Ring","Pinky"]

fn _across(list p,f64 side) list { [side*float(p[0]),float(p[1]),float(p[2])] }

fn _reflect(list q,f64 side) list { side>0.0 ? q : [float(q[0]),-float(q[1]),-float(q[2]),float(q[3])] }

fn _add(list out,str name,int parent,list at,list q,list grip=[]) int {
   append(out,{"name":name,"parent":parent,"at":at,"q":q,"grip":grip})
   out.len-1
}

fn _digits(list out,int hand,f64 side,str tail) {
   def list q=out[hand]["q"],wrist=out[hand]["at"]
   for i in range(5) {
      mut list at=v.vmad(wrist,qrotate(q,_across(KNUCKLES[i],side)),1000.0)
      def dir=v.vunit(_across(FAN[i],side))
      mut list held=q
      mut int parent=hand
      for j in range(3) {
         def grip=_reflect(qnorm(RESTING[i][j]),side)
         held=qmul(held,grip)
         ;; Straighten the resting finger without rolling its hinge.
         ;; The solver takes the fingertip to carry on from the bone before.
         def ahead=j<2 ? [0.0,-1.0,0.0] : qrotate(qinverse(grip),[0.0,-1.0,0.0])
         def straight=qnorm(qmul(qbetween(qrotate(held,ahead),dir),held))
         parent=_add(out,to_str(DIGITS[i])+to_str(j+1)+tail,parent,at,straight,grip)
         if j<2 { at=v.vmad(at,dir,1000.0*float(PHALANGES[i][j])) }
      }
   }
}

fn joints(dict size) list {
   "The 52 joints as {name,parent,at,q,grip}: bind position in mm and bind rotation."
   mut list out=[]
   def still=[0.0,0.0,0.0,1.0]
   def f64 z=size["spine_z"],arm=size["shoulder"],y=size["arm_y"],az=size["arm_z"]
   _=_add(out,"Root",-1,[0.0,0.0,0.0],still)
   _=_add(out,"Hips",0,[0.0,size["hips"],z],still)
   _=_add(out,"Spine",1,[0.0,size["waist"],z],still)
   _=_add(out,"Chest",2,[0.0,size["chest"],z],still)
   for side in [1.0,-1.0] {
      def str tail=side>0.0 ? ".L" : ".R"
      def f64 s=side,elbow=arm+float(size["upper_arm"])
      def int collar=_add(out,"Clavicle"+tail,3,[s*float(size["collar"]),y,az],still)
      def int upper=_add(out,"UpperArm"+tail,collar,[s*arm,y,az],still)
      def int fore=_add(out,"Forearm"+tail,upper,[s*elbow,y,az],still)
      ;; Knuckles across the body, fingers out, palm down.
      def along=v.vunit(_across(KNUCKLES[2],s))
      def span=v.vsub(_across(KNUCKLES[1],s),_across(KNUCKLES[4],s))
      def edge=v.vunit(v.vmad(span,along,-v.vdot(span,along)))
      def out_x=[s,0.0,0.0],front=[0.0,0.0,1.0]
      def turn=qmul(qaxes(out_x,front,v.vcross(out_x,front)),qinverse(qaxes(along,edge,v.vcross(along,edge))))
      _=_add(out,"Hand"+tail,fore,[s*(elbow+float(size["forearm"])),y,az],qnorm(turn))
   }
   _=_add(out,"Neck",3,[0.0,size["neck"],z],still)
   _=_add(out,"Head",12,[0.0,size["head"],z],still)
   for side in [1.0,-1.0] {
      def str tail=side>0.0 ? ".L" : ".R"
      def f64 x=side*float(size["leg_x"]),lz=size["leg_z"],hip=size["hip_y"]
      def f64 knee=hip-float(size["thigh"])
      def int thigh=_add(out,"Thigh"+tail,1,[x,hip,lz],still)
      def int shin=_add(out,"Shin"+tail,thigh,[x,knee,lz],still)
      def int foot=_add(out,"Foot"+tail,shin,[x,knee-float(size["shin"]),lz],still)
      _=_add(out,"Toe"+tail,foot,[x,size["toe_y"],lz+float(size["toe_z"])],still)
   }
   _digits(out,7,1.0,".L")
   _digits(out,11,-1.0,".R")
   out
}

fn attach(dict ctx,list joint,int mesh,str name,list eye,f64 height) {
   "Write the joints, one skin and a default scene for `mesh`. `eye` is the lens in head space, in metres."
   def doc=ctx["doc"]
   def bytes slab=bytes(64*joint.len)
   def ptr inverse=slab
   mut list ids=[]
   for i in range(joint.len) {
      def j=joint[i]
      mut list children=[]
      for c in range(i+1,joint.len) { if int(joint[c]["parent"])==i { children=children.append(c) } }
      def int up=int(j["parent"])
      def back=up<0 ? [0.0,0.0,0.0,1.0] : qinverse(joint[up]["q"])
      def from=up<0 ? [0.0,0.0,0.0] : joint[up]["at"]
      def node={"name":j["name"],"translation":v.vscale(qrotate(back,v.vsub(j["at"],from)),0.001),"rotation":qnorm(qmul(back,j["q"]))}
      if children.len>0 { node["children"]=children }
      ;; The grip solver bends each finger from this turn, not the T-pose.
      if j["grip"].len==4 { node["extras"]={"grip":j["grip"]} }
      if j["name"]=="Head" { node["extras"]={"eye":eye} }
      ids=ids.append(gb.push(doc,"nodes",node))
      def turn=qinverse(j["q"])
      def columns=[[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],v.vscale(j["at"],-0.001)]
      for c in range(4) {
         def col=qrotate(turn,columns[c])
         for a in range(3) { store32_f32(inverse,float(col[a]),64*i+16*c+4*a) }
         store32_f32(inverse,c==3 ? 1.0 : 0.0,64*i+16*c+12)
      }
   }
   gb.push(doc,"skins",{"name":name,"joints":ids,"skeleton":0,"inverseBindMatrices":gb.add_accessor(ctx,slab,5126,"MAT4",joint.len)})
   def int skin=gb.push(doc,"nodes",{"name":name+" / Body","mesh":mesh,"skin":0,"extras":{"playerSkin":true}})
   def int root=gb.push(doc,"nodes",{"name":name,"children":[0],"extras":{"playerRig":true,"heightMeters":height,"restPose":"T-pose"}})
   doc["scenes"]=[{"name":name,"nodes":[root,skin],"extras":{"metersPerUnit":1}}]
}
