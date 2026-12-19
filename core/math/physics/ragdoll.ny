;; Bind authored joint pivots in topological order, independent of node ids.
module core.math.physics.ragdoll(preferred_skin,bind,drive,max_error,pose)
use core
use core.math (sqrt)
use core.math.physics.trig (angle_sin,angle_cos)
use core.math.physics.storage as arena
use core.math.physics.ik as ik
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

fn bind(ptr w,dict data,int skin= -1,f64 x=0.0,f64 y=0.0,f64 z=0.0) int {
   "Build an articulated particle chain from one glTF skin. Ignore a non-deforming root marker."
   def doc=data.get("gltf",{})
   def nodes=doc.get("nodes",[])
   def selected = skin < 0 ? preferred_skin(data) : skin
   def joints=doc.get("skins",[]).get(selected < 0 ? 0 : selected,{}).get("joints",[])
   if joints.len<2 || arena.body_count(w)+joints.len>arena.capacity(w) { return 0 }
   def matrices=gltf.gltf_rebuild_animated_mats(data,{})
   def start=arena.body_count(w)
   mut ids=dict(joints.len*2)
   mut levels=dict(joints.len*2)
   mut pass=0
   while pass<joints.len {
      mut progress=false
      for id in joints {
         def i=int(id)
         if int(ids.get(i,0))!=0 { continue }
         def node=nodes.get(i,{})
         def p=_parent(nodes,joints,i)
         def name=str.lower(to_str(node.get("name","")))
         if p<0 && name=="root" { ids[i]= -1 continue }
         def parent=p<0 ? -1 : int(ids.get(p,0))
         if parent==0 { continue }
         def mat=matrices.get(i,0)
         if !is_list(mat) || mat.len<16 { continue }
         def level=parent<0 ? 0 : int(levels.get(p,0))+1
         def r=name=="head" ? 0.1 : name=="hips" || name=="chest" ? 0.125 : 0.052
         def mass=level<3 ? 3.0 : 1.0
         def h=arena.add_body(w,arena.DYNAMIC,arena.SPHERE,x+float(mat[12]),y+float(mat[13]),z+float(mat[14]),r,r,r,mass,0.65)
         def a=arena.resolve(w,h)
         ids[i]=h levels[i]=level
         ik.bind(w,name,h)
         write_f(w,a+34,2.0) write_f(w,a+35,65533.0)
         ;; Linear damping in inverse seconds for the articulated particles.
         write_f(w,a+45,1.9)
         write_f(w,a+41,float(i))
         write_f(w,a+42,float(mat[12])) write_f(w,a+43,float(mat[13])) write_f(w,a+44,float(mat[14]))
         if parent>0 {
            def parent_name=str.lower(to_str(nodes.get(p,{}).get("name","")))
            def knee=str.find(parent_name,"shin")>=0
            def elbow=str.find(parent_name,"forearm")>=0
            def joint_type=knee || elbow ? links.REVOLUTE : links.SWING_TWIST
            def k=links.attach(w,parent,h,joint_type,1000-level,1.0,0.0,0.0,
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

fn pose(ptr w,dict mats) {
   "Update preallocated glTF world matrices for rendering. Align each parent's bind direction with its live link."
   mut i=1
   while i<=arena.body_count(w) {
      def a=arena.body(i)
      write_f(w,a+46,0.0)
      if read_f(w,a+45)==0.0 { i+=1 continue }
      def m=mats.get(int(read_f(w,a+41)),0)
      if is_list(m) && m.len>=16 {
         m[12]=read_f(w,a) m[13]=read_f(w,a+1) m[14]=read_f(w,a+2)
      }
      i+=1
   }
   i=0
   while i<arena.joint_count(w) {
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
