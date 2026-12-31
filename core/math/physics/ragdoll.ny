;; Bind authored joint pivots in topological order, independent of node ids.
module core.math.physics.ragdoll(preferred_skin,bind,drive,max_error,pose,trail,follow)
use core
use core.math (sqrt)
use core.math.physics.trig (angle_sin,angle_cos)
use core.math.physics.storage as arena
use core.math.physics.ik as ik
use core.math.physics.skeleton as skeleton
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.joints as links
use core.math.parse.3d.gltf as gltf
use core.str as str

fn _parent(list nodes,list joints,int index) int {
   for id in joints {
      for child in nodes.get(id,{}).get("children",[]) {
         if int(child)==index { return int(id) }
      }
   }
   -1
}

fn preferred_skin(dict data) int {
   def g = data.get("gltf", {})
   def idx = int(data.get("scene_index", g.get("scene", 0)))
   def extras = g.get("scenes", []).get(idx, {}).get("extras", {})
   def skin = is_dict(extras) ? int(extras.get("motionSkin", -1)) : -1
   skin >= 0 && skin < g.get("skins", []).len ? skin : -1
}

fn bind(ptr w,dict data,int skin= -1,f64 x=0.0,f64 y=0.0,f64 z=0.0,dict start_pose={},f64 heading=180.0) int {
   "Build an articulated particle chain from one glTF skin. Ignore a non-deforming root marker."
   def doc=data.get("gltf",{})
   def nodes=doc.get("nodes",[])
   def selected = skin < 0 ? preferred_skin(data) : skin
   def joints=doc.get("skins",[]).get(selected < 0 ? 0 : selected,{}).get("joints",[])
   ;; Finger joints add no bodies, so the room is checked per body below.
   if joints.len<2 || arena.body_count(w)+2>arena.capacity(w) { return 0 }
   def radians=(180.0-heading)*0.017453292519943295
   def axis_x,axis_z=angle_cos(radians),-angle_sin(radians)
   ;; The bind pose shares the asset's cached rest matrices (read only here).
   def matrices=gltf.gltf_rebuild_animated_mats(data,start_pose.len==0 ? {"__nodes":[]} : start_pose)
   def start=arena.body_count(w)
   mut list ids=[],levels=[]
   for idx in range(nodes.len) {
      ids=ids.append(0)
      levels=levels.append(0)
   }
   mut pass=0
   while pass<joints.len {
      mut progress=false
      for id in joints {
         def i=int(id)
         if i<0 || i>=nodes.len || int(ids[i])!=0 { continue }
         def node=nodes.get(i,{})
         def p=_parent(nodes,joints,i)
         def name=str.lower(to_str(node.get("name","")))
         if p<0 && name=="root" { ids[i]= -1 progress=true continue }
         ;; Fingers ride on the simulated hand instead of adding bodies.
         if p>=0 && p<nodes.len && (int(ids[p])== -2 || str.startswith(str.lower(to_str(nodes.get(p,{}).get("name",""))),"hand")) && int(ids[p])!=0 { ids[i]= -2 progress=true continue }
         if p>=nodes.len || (p>=0 && int(ids[p])==0) { continue }
         mut int parent= -1
         if p>=0 { parent=int(ids[p]) }
         def mat=matrices.get(i,0)
         if !is_list(mat) || mat.len<16 { continue }
         def level=parent<0 ? 0 : int(levels[p])+1
         def r=name=="head" ? 0.1 : name=="hips" || name=="chest" ? 0.125 : 0.052
         def mass=level<3 ? 3.0 : 1.0
         if arena.body_count(w)>=arena.capacity(w) { return 0 }
         def h=arena.add_body(w,arena.DYNAMIC,arena.SPHERE,x+float(mat[12]),y+float(mat[13]),z+float(mat[14]),r,r,r,mass,0.65)
         def a=arena.resolve(w,h)
         ids[i]=h levels[i]=level
         ik.bind(w,name,h)
         write_f(w,a+34,2.0) write_f(w,a+35,65533.0)
         ;; Dissipate low-amplitude swinging of passive limbs on steps.
         ;; 2.2/s gives a velocity half-life of about 0.32 s.
         write_f(w,a+45,2.2)
         write_f(w,a+41,float(i))
         write_f(w,a+42,float(mat[12])) write_f(w,a+43,float(mat[13])) write_f(w,a+44,float(mat[14]))
         if parent>0 {
            def parent_name=str.lower(to_str(nodes.get(p,{}).get("name","")))
            def knee=str.find(parent_name,"shin")>=0
            def elbow=str.find(parent_name,"forearm")>=0
            def joint_type=knee || elbow ? links.REVOLUTE : links.SWING_TWIST
            ;; Joints fold about the body's side axis. A forearm held out
            ;; along that axis, as in a T-pose, folds forward instead.
            mut f64 hinge_x=axis_x,hinge_y=0.0,hinge_z=axis_z
            if elbow {
               def up=arena.resolve(w,parent)
               def f64 dx=read_f(w,a)-read_f(w,up),dy=read_f(w,a+1)-read_f(w,up+1),dz=read_f(w,a+2)-read_f(w,up+2)
               def f64 along=dx*axis_x+dz*axis_z
               if along*along>0.5*(dx*dx+dy*dy+dz*dz) {
                  hinge_x=0.0 hinge_z=0.0
                  hinge_y=along<0.0 ? 1.0 : -1.0
               }
            }
            def k=links.attach(w,parent,h,joint_type,1000-level,hinge_x,hinge_y,hinge_z,
               knee ? -2.35 : -0.3,elbow ? 2.45 : knee ? 0.15 : 1.65)
            if k<0 { return 0 }
            def upper=str.find(parent_name,"upperarm")>=0
            def role=upper ? 2 : elbow ? 3 : parent_name=="chest" ? 4 : knee ? 5 : 1
            write_f(w,arena.joint(w,k)+21,float(role))
         }
         progress=true
      }
      if !progress { break }
      pass+=1
   }
   arena.body_count(w)-start
}

fn drive(ptr w,bool enabled) {
   write_f(w,54,0.0)
   "Drive toward the imported rest axes. Disabled links retain passive angular limits."
   mut i=0
   while i<arena.joint_count(w) {
      def j=arena.joint(w,i)
      if read_f(w,j+21)==0.0 { i+=1 continue }
      write_f(w,j+22,0.0) write_f(w,j+23,0.0)
      write_f(w,j+19,enabled ? 0.18 : 0.0)
      arena.wake(w,arena.resolve(w,int(read_f(w,j))))
      arena.wake(w,arena.resolve(w,int(read_f(w,j+1))))
      i+=1
   }
}

fn max_error(ptr w) f64 {
   mut error=0.0
   mut i=0
   while i<arena.joint_count(w) {
      def j=arena.joint(w,i)
      def a,b=arena.resolve(w,int(read_f(w,j))),arena.resolve(w,int(read_f(w,j+1)))
      def x,y,z=read_f(w,b)-read_f(w,a),read_f(w,b+1)-read_f(w,a+1),read_f(w,b+2)-read_f(w,a+2)
      def d=sqrt(x*x+y*y+z*z)-read_f(w,j+4)
      error=high(error,high(d,-d))
      i+=1
   }
   error
}

fn _rotate(list m,list q) {
   def f64 a=q[0],b=q[1],c=q[2],d=q[3]
   for col in [0,4,8] {
      def f64 x=m[col],y=m[col+1],z=m[col+2]
      def f64 tx=2.0*(b*z-c*y),ty=2.0*(c*x-a*z),tz=2.0*(a*y-b*x)
      m[col]=x+d*tx+b*tz-c*ty
      m[col+1]=y+d*ty+c*tx-a*tz
      m[col+2]=z+d*tz+a*ty-b*tx
   }
}

fn pose(ptr w,dict mats) {
   "Update preallocated glTF world matrices for rendering. A humanoid gets full bone rotations; other rigs align each parent's bind direction with its live link."
   def bool whole=skeleton.solve(w)
   mut i=1
   while i<=arena.body_count(w) {
      def a=arena.body(i)
      write_f(w,a+46,0.0)
      if read_f(w,a+45)==0.0 { i+=1 continue }
      def m=mats.get(int(read_f(w,a+41)),0)
      if is_list(m) && m.len>=16 {
         m[12]=read_f(w,a) m[13]=read_f(w,a+1) m[14]=read_f(w,a+2)
         if whole { _rotate(m,skeleton.rotation(a)) }
      }
      i+=1
   }
   i=0
   while !whole && i<arena.joint_count(w) {
      def j=arena.joint(w,i)
      def a,b=arena.resolve(w,int(read_f(w,j))),arena.resolve(w,int(read_f(w,j+1)))
      def m=mats.get(int(read_f(w,a+41)),0)
      if read_f(w,a+45)>0.0 && read_f(w,a+46)==0.0 && is_list(m) && m.len>=16 {
         write_f(w,a+46,1.0)
         def x,y,z=read_f(w,b)-read_f(w,a),read_f(w,b+1)-read_f(w,a+1),read_f(w,b+2)-read_f(w,a+2)
         def d=high(1e-10,sqrt(x*x+y*y+z*z))
         def nx,ny,nz=x/d,y/d,z/d
         def ux0,uy0,uz0=read_f(w,b+42)-read_f(w,a+42),read_f(w,b+43)-read_f(w,a+43),read_f(w,b+44)-read_f(w,a+44)
         def len0=high(1e-10,sqrt(ux0*ux0+uy0*uy0+uz0*uz0))
         def ax,ay,az=ux0/len0,uy0/len0,uz0/len0
         def ux,uy,uz=ay*nz-az*ny,az*nx-ax*nz,ax*ny-ay*nx
         def c=ax*nx+ay*ny+az*nz
         if c> -0.99999 {
            mut k=0
            while k<12 {
               def rx,ry,rz=float(m[k]),float(m[k+1]),float(m[k+2])
               def scale=(rx*ux+ry*uy+rz*uz)/(1.0+c)
               m[k]=rx*c+uy*rz-uz*ry+scale*ux
               m[k+1]=ry*c+uz*rx-ux*rz+scale*uy
               m[k+2]=rz*c+ux*ry-uy*rx+scale*uz
               k+=4
            }
         } elif d>1e-8 && len0>1e-8 {
            ;; The shortest arc at a half turn has no unique axis. Pick
            ;; the same perpendicular as rigmath.qbetween on recovery.
            def use_x=ax> -0.8 && ax<0.8
            def tx,ty,tz=use_x ? 0.0 : -az,use_x ? az : 0.0,use_x ? -ay : ax
            def inv=2.0/high(1e-10,tx*tx+ty*ty+tz*tz)
            mut k=0
            while k<12 {
               def rx,ry,rz=float(m[k]),float(m[k+1]),float(m[k+2])
               def scale=(rx*tx+ry*ty+rz*tz)*inv
               m[k]=scale*tx-rx
               m[k+1]=scale*ty-ry
               m[k+2]=scale*tz-rz
               k+=4
            }
         }
      }
      i+=1
   }
   ;; Rotate only the three basis columns of the fresh head matrix.
   ;; Translation, scale, the neck link and the collider stay untouched.
   if ik.look_axis(w,3)<=0.0 { return }
   def head=ik.body(w,5)
   if !head { return }
   def basis=mats.get(int(read_f(w,head+41)),0)
   if !is_list(basis) || basis.len<16 { return }
   def yaw,pitch=ik.look_axis(w,4),ik.look_axis(w,5)
   def cy,sy,cp,sp=angle_cos(yaw),angle_sin(yaw),angle_cos(pitch),angle_sin(pitch)
   mut col=0
   while col<12 {
      def u,v,t=float(basis[col]),float(basis[col+1]),float(basis[col+2])
      def depth=cp*t-sp*v
      basis[col]=cy*u+sy*depth
      basis[col+1]=cp*v+sp*t
      basis[col+2]=cy*depth-sy*u
      col+=4
   }
}

;; Joints below a hand have no bodies. Record where they sit on it before the
;; simulated pose is written, then carry them along.
fn _riders(dict data) list {
   if data.contains("_riders") { return data["_riders"] }
   def doc=data.get("gltf",{})
   def nodes=doc.get("nodes",[])
   mut list out=[]
   for skin in doc.get("skins",[]) {
      for id in skin.get("joints",[]) {
         def node=nodes[int(id)]
         if !str.startswith(str.lower(to_str(node.get("name",""))),"hand") { continue }
         mut list below=[],stack=[]
         for child in node.get("children",[]) { stack=stack.append(int(child)) }
         mut int at=0
         while at<stack.len {
            below=below.append(stack[at])
            for child in nodes[int(stack[at])].get("children",[]) { stack=stack.append(int(child)) }
            at+=1
         }
         if below.len>0 { out=out.append([int(id),below]) }
      }
   }
   data["_riders"]=out
   out
}

fn _local(dict node) list {
   "Column-major local matrix of a glTF node."
   if node.contains("matrix") {
      def m=node["matrix"]
      mut list out=[]
      for k in range(16) { out=out.append(float(m[k])) }
      return out
   }
   def t=node.get("translation",[0.0,0.0,0.0]),r=node.get("rotation",[0.0,0.0,0.0,1.0]),s=node.get("scale",[1.0,1.0,1.0])
   def f64 x=float(r[0]),y=float(r[1]),z=float(r[2]),w=float(r[3])
   def f64 sx=float(s[0]),sy=float(s[1]),sz=float(s[2])
   [(1.0-2.0*(y*y+z*z))*sx,(2.0*(x*y+z*w))*sx,(2.0*(x*z-y*w))*sx,0.0,
      (2.0*(x*y-z*w))*sy,(1.0-2.0*(x*x+z*z))*sy,(2.0*(y*z+x*w))*sy,0.0,
      (2.0*(x*z+y*w))*sz,(2.0*(y*z-x*w))*sz,(1.0-2.0*(x*x+y*y))*sz,0.0,
      float(t[0]),float(t[1]),float(t[2]),1.0]
}

fn _mul(list a,list b) list {
   mut list out=[]
   for col in range(4) {
      for row in range(4) {
         out=out.append(float(a[row])*float(b[col*4])+float(a[4+row])*float(b[col*4+1])+float(a[8+row])*float(b[col*4+2])+float(a[12+row])*float(b[col*4+3]))
      }
   }
   out
}

fn _ident() list { [1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0] }

fn _copy16(list m) list {
   mut list out=[]
   for k in range(16) { out=out.append(float(m[k])) }
   out
}

;; Static data per hand, built once: [hand, forearm, hand rest local,
;; [[joint, offset from hand at rest], ...]] with parents listed first.
fn _hands(dict data) list {
   if data.contains("_rider_hands") { return data["_rider_hands"] }
   def nodes=data.get("gltf",{}).get("nodes",[])
   mut list up=[]
   mut list rel=[]
   for k in range(nodes.len) {
      up=up.append(-1.0)
      rel=rel.append([])
   }
   for k in range(nodes.len) {
      for c in nodes[k].get("children",[]) { up[int(c)]=float(k) }
   }
   mut list out=[]
   for skin in data.get("gltf",{}).get("skins",[]) {
      for jid in skin.get("joints",[]) {
         def int hand=int(jid)
         if !str.startswith(str.lower(to_str(nodes[hand].get("name",""))),"hand") { continue }
         rel[hand]=_ident()
         ;; Breadth first, so every parent is placed before its children.
         mut list order=[]
         for c in nodes[hand].get("children",[]) { order=order.append(float(c)) }
         mut list joints=[]
         mut int bi=0
         while bi<order.len {
            def int id=int(float(order[bi]))
            bi+=1
            for c in nodes[id].get("children",[]) { order=order.append(float(c)) }
            def int parent=int(float(up[id]))
            if parent<0 { continue }
            def list base=rel[parent]
            if base.len<16 { continue }
            def list m=_mul(base,_local(nodes[id]))
            rel[id]=m
            joints=joints.append([float(id),m])
         }
         out=out.append([float(hand),float(up[hand]),_local(nodes[hand]),joints])
      }
   }
   data["_rider_hands"]=out
   out
}

fn trail(dict data,dict mats) list {
   "Note each hand and forearm before the simulation poses them."
   mut list out=[]
   for h in _hands(data) {
      def int hand=int(float(h[0]))
      def int arm=int(float(h[1]))
      def m=mats.get(hand,0)
      if !is_list(m) || m.len<16 { continue }
      def pm=mats.get(arm,0)
      def list arm_was=is_list(pm) && pm.len>=16 ? _copy16(pm) : []
      out=out.append([h,_copy16(m),arm_was])
   }
   out
}

fn follow(dict mats,list saved) {
   "Carry the fingers with each simulated hand. A hand the simulation did
   not move but whose forearm moved hangs from that forearm at rest."
   for r in saved {
      def list h=r[0]
      def list was=r[1]
      def list arm_was=r[2]
      def int hand=int(float(h[0]))
      def list m=mats.get(hand,[])
      if m.len<16 { continue }
      def bool moved=m[12]!=was[12] || m[13]!=was[13] || m[14]!=was[14] || m[0]!=was[0] || m[5]!=was[5]
      if !moved {
         if arm_was.len<16 { continue }
         def list pm=mats.get(int(float(h[1])),[])
         if pm.len<16 || (pm[12]==arm_was[12] && pm[13]==arm_was[13] && pm[14]==arm_was[14] && pm[0]==arm_was[0]) { continue }
         def list rest=h[2]
         def list hung=_mul(pm,rest)
         def hm=mats.get(hand,0)
         mut int k=0
         while k<16 {
            hm[k]=float(hung[k])
            k+=1
         }
      }
      ;; Fingers from the live hand and their rest offset. Nothing is
      ;; accumulated, so reused matrices cannot drift.
      def list joints=h[3]
      for pair in joints {
         def int id=int(float(pair[0]))
         def list off=pair[1]
         def list placed=_mul(m,off)
         def f=mats.get(id,0)
         if is_list(f) && f.len>=16 {
            mut int k=0
            while k<16 {
               f[k]=float(placed[k])
               k+=1
            }
         } else {
            mats[id]=placed
         }
      }
   }
}
