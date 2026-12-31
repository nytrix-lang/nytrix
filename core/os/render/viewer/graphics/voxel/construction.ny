;; Scene-owned editable miniatures. The fixed lattice is supported only by
;; explicit foundation cells. Detached components use the existing rigid
;; voxel kernel, retaining cell handles, angular momentum and exact boxes.
module core.os.render.viewer.graphics.voxel.construction(create,duplicate,release,get,aim,edit,step,prepare,draw,
   collision,dynamic_collision,snapshot,restore,release_snapshot,reset,stats,MAX_CELLS,MAX_FRAGMENTS)
use core
use core.math (abs,sqrt,min,max,floor)
use core.math.physics.storage as st
use core.math.physics.solver as solver
use core.math.physics.voxel as vox
use core.math.physics.supportgrid as support
use core.math.physics.bvh as bvh
use core.math.physics.bvh (read_f,write_f)
use core.os.render.viewer.graphics.voxel.meshing as surface
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render as gfx

def int MAX_CELLS=512
def int MAX_FRAGMENTS=128

fn _construction_volume(dict s) int { int(s["nx"])*int(s["ny"])*int(s["nz"]) }

fn _construction_index(dict s,int x,int y,int z) int { x+int(s["nx"])*(y+int(s["ny"])*z) }

fn _construction_inside(dict s,int x,int y,int z) bool {
   x>=0 && y>=0 && z>=0 && x<int(s["nx"]) && y<int(s["ny"]) && z<int(s["nz"])
}

fn _construction_coord(dict s,int i) list {
   def int nx=int(s["nx"]),ny=int(s["ny"])
   [i%nx,(i/nx)%ny,i/(nx*ny)]
}

fn _construction_copy(ptr p,int n) ptr {
   def ptr out=malloc(n)
   if out { memcpy(out,p,n) }
   out
}

fn _construction_count(ptr p,int n) int {
   mut int count=0
   for i in range(n) { if load8(p,i)!=0 { count+=1 } }
   count
}

fn _construction_water(int material) bool { material==6 || material==7 || material==16 }

fn _construction_lower(dict s,list offset) list {
   def list origin=s["origin"]
   def f64 h=float(s["cell"])
   [float(origin[0])+h*float(offset[0]),float(origin[1])+h*float(offset[1]),float(origin[2])+h*float(offset[2])]
}

fn _construction_position(dict s,list c) list {
   def list low=s["lower"]
   def f64 h=float(s["cell"])
   [float(low[0])+h*(float(c[0])+0.5),float(low[1])+h*(float(c[1])+0.5),float(low[2])+h*(float(c[2])+0.5)]
}

fn get(dict s,int x,int y,int z) int {
   if !s.get("cells",0) || !_construction_inside(s,x,y,z) { return 0 }
   int(load8(s["cells"],_construction_index(s,x,y,z)))
}

fn collision(dict s) ptr { s.get("tree",0) }

fn dynamic_collision(dict s) ptr { s.get("dynamic_tree",0) }

fn _construction_rotate(list q,list p,bool inverse=false) list {
   def f64 sign=inverse ? -1.0 : 1.0
   def f64 x=sign*float(q[0]),y=sign*float(q[1]),z=sign*float(q[2]),w=float(q[3])
   def f64 a=float(p[0]),b=float(p[1]),c=float(p[2])
   def f64 tx=2.0*(y*c-z*b),ty=2.0*(z*a-x*c),tz=2.0*(x*b-y*a)
   [a+w*tx+y*tz-z*ty,b+w*ty+z*tx-x*tz,c+w*tz+x*ty-y*tx]
}

fn _construction_pose(ptr w,int root) list {
   def int a=st.resolve(w,root)
   if !a { return [] }
   [read_f(w,a),read_f(w,a+1),read_f(w,a+2),read_f(w,a+23),read_f(w,a+24),read_f(w,a+25),read_f(w,a+26)]
}

fn _construction_point(list pose,list p) list {
   if pose.len==0 { return p }
   def list rotated=_construction_rotate([pose[3],pose[4],pose[5],pose[6]],p)
   [float(pose[0])+float(rotated[0]),float(pose[1])+float(rotated[1]),float(pose[2])+float(rotated[2])]
}

fn _construction_frame(list pose) list {
   def list q=[pose[3],pose[4],pose[5],pose[6]]
   def list x=_construction_rotate(q,[1.0,0.0,0.0]),y=_construction_rotate(q,[0.0,1.0,0.0]),z=_construction_rotate(q,[0.0,0.0,1.0])
   [4,4,x[0],x[1],x[2],0.0,y[0],y[1],y[2],0.0,z[0],z[1],z[2],0.0,pose[0],pose[1],pose[2],1.0]
}

;; Exact exposed cube faces. The stable reserved tree can be rebuilt in
;; place while its non-owning attachment and all outside pointers survive.
fn _construction_corner(int axis,int plane,int u,int v,list origin,f64 h,list pose) list {
   def f64 x=float(axis==0 ? plane : axis==1 ? v : u)*h+float(origin[0])
   def f64 y=float(axis==0 ? u : axis==1 ? plane : v)*h+float(origin[1])
   def f64 z=float(axis==0 ? v : axis==1 ? u : plane)*h+float(origin[2])
   _construction_point(pose,[x,y,z])
}

fn _construction_tri(ptr tree,list a,list b,list c,int owner) bool {
   bvh.add(tree,float(a[0]),float(a[1]),float(a[2]),float(b[0]),float(b[1]),float(b[2]),float(c[0]),float(c[1]),float(c[2]),owner)
}

fn _construction_faces(ptr tree,ptr cells,int nx,int ny,int nz,list origin,f64 h,list pose=[],int owner=0,bool filter_water=false) int {
   mut int faces=0
   for z in range(nz) { for y in range(ny) { for x in range(nx) {
            def int kind=surface.cell(cells,nx,ny,nz,x,y,z)
            if kind==0 || (filter_water && _construction_water(kind)) { continue }
            for axis in range(3) { for side in range(2) {
                  def int sign=side==1 ? 1 : -1
                  def int neighbor=surface.cell(cells,nx,ny,nz,x+(axis==0 ? sign : 0),y+(axis==1 ? sign : 0),z+(axis==2 ? sign : 0))
                  if neighbor!=0 && !(filter_water && _construction_water(neighbor)) { continue }
                  faces+=2
                  if !tree { continue }
                  def int plane=(axis==0 ? x : axis==1 ? y : z)+side
                  def int u=axis==0 ? y : axis==1 ? z : x,v=axis==0 ? z : axis==1 ? x : y
                  def list a=_construction_corner(axis,plane,u,v,origin,h,pose),b=_construction_corner(axis,plane,u+1,v,origin,h,pose)
                  def list c=_construction_corner(axis,plane,u+1,v+1,origin,h,pose),d=_construction_corner(axis,plane,u,v+1,origin,h,pose)
                  if side==1 { if !_construction_tri(tree,a,b,c,owner) || !_construction_tri(tree,a,c,d,owner) { return -1 } }
                  else { if !_construction_tri(tree,a,c,b,owner) || !_construction_tri(tree,a,d,c,owner) { return -1 } }
               } }
         } } }
   faces
}

fn _construction_finish_tree(ptr tree) bool { bvh.face_count(tree)==0 || bvh.build(tree) }

fn _construction_rebuild_fixed(dict s) bool {
   def ptr tree=s["tree"]
   write_f(tree,0,0.0) write_f(tree,2,0.0)
   def dict land=s["static"]
   if _construction_faces(tree,land["cells"],int(land["nx"]),int(land["ny"]),int(land["nz"]),s["static_lower"],float(s["cell"]),[],0,true)<0 { return false }
   if _construction_faces(tree,s["cells"],int(s["nx"]),int(s["ny"]),int(s["nz"]),s["lower"],float(s["cell"]))<0 { return false }
   _construction_finish_tree(tree)
}

fn _construction_rebuild_dynamic(dict s) bool {
   def ptr tree=s["dynamic_tree"],w=s["arena"]
   write_f(tree,0,0.0) write_f(tree,2,0.0)
   def list fragments=s["fragments"]
   def f64 h=float(s["cell"])
   for item in fragments {
      def dict f=item
      def list pivot=f["pivot"],pose=_construction_pose(w,int(f["root"]))
      if pose.len!=7 { return false }
      if _construction_faces(tree,f["cells"],int(s["nx"]),int(s["ny"]),int(s["nz"]),
         [-h*float(pivot[0]),-h*float(pivot[1]),-h*float(pivot[2])],h,pose,int(f["root"]))<0 { return false }
      f["pose"]=pose
   }
   s["dynamic_dirty"]=false
   _construction_finish_tree(tree)
}

fn _construction_free_fragment(dict f) {
   def ptr cells=f.get("cells",0)
   if cells { free(cells) f["cells"]=0 }
   def dict mesh=f.get("mesh",{})
   if mesh.len>0 { _=surface.release(mesh) f["mesh"]={} }
}

fn _construction_free_fragments(list parts) { for item in parts { def dict f=item _construction_free_fragment(f) } }

fn _construction_make_parts(dict s,ptr source,list groups,bool unsupported=false) list {
   mut list parts=[]
   for item in groups {
      def dict group=item
      if unsupported && bool(group["supported"]) { continue }
      def list indices=group["indices"]
      def ptr cells=zalloc(_construction_volume(s))
      if !cells { _construction_free_fragments(parts) return [] }
      mut f64 x=0.0,y=0.0,z=0.0
      def int nx=int(s["nx"]),ny=int(s["ny"])
      for value in indices {
         def int i=int(value)
         store8(cells,load8(source,i),i)
         x+=float(i%nx)+0.5
         y+=float((i/nx)%ny)+0.5
         z+=float(i/(nx*ny))+0.5
      }
      def f64 n=float(indices.len)
      parts=parts.append({"cells":cells,"indices":indices,"pivot":[x/n,y/n,z/n],"root":0,"mesh":{},"pose":[],"cooldown":0.25})
   }
   parts
}

fn _construction_assign_roots(dict s,list parts) bool {
   def ptr w=s["arena"],scratch=s["scratch"]
   for item in parts {
      def dict f=item
      def list indices=f["indices"]
      def list c=_construction_coord(s,int(indices[0]))
      mut int matched=0
      for k in range(vox.component_count(scratch)) {
         def int root=vox.component_handle(scratch,k)
         if vox.cell_handle(w,root,int(c[0]),int(c[1]),int(c[2]))!=0 { matched=root break }
      }
      if matched==0 { return false }
      f["root"]=matched
   }
   true
}

fn _construction_spawn(dict s,ptr cells,list parts) bool {
   if parts.len==0 { return true }
   def list low=s["lower"]
   def f64 h=float(s["cell"])
   if vox.spawn(s["arena"],s["scratch"],cells,_construction_volume(s),int(s["nx"]),int(s["ny"]),int(s["nz"]),
      float(low[0]),float(low[1]),float(low[2]),h,max(0.001,h*h*h*500.0),0.7,0.08)!=parts.len { return false }
   assert(_construction_assign_roots(s,parts),"spawned components preserve lattice coordinates")
   mut list fragments=s["fragments"]
   for item in parts { fragments=fragments.append(item) }
   s["fragments"]=fragments
   s["dynamic_dirty"]=true
   true
}

fn stats(dict s) dict {
   if !s.get("arena",0) { return {"anchored":0,"detached":0,"fragments":0,"ticks":0,"crumbles":0} }
   def list fragments=s["fragments"]
   mut int detached=0
   for item in fragments { def dict f=item def list indices=f["indices"] detached+=indices.len }
   {"anchored":_construction_count(s["cells"],_construction_volume(s)),"detached":detached,"fragments":fragments.len,
      "ticks":s["ticks"],"crumbles":s["crumbles"],"mesh_builds":s["mesh_builds"]}
}

fn _construction_result(bool ok,str reason="",bool changed=false) dict { {"ok":ok,"changed":changed,"reason":reason} }

fn _construction_player_box(list p,list half,dict player) bool {
   if !player.contains("x") || !player.contains("y") || !player.contains("z") { return false }
   def f64 r=float(player.get("radius",0.18))
   def f64 dx=max(0.0,abs(float(player["x"])-float(p[0]))-float(half[0]))
   def f64 dz=max(0.0,abs(float(player["z"])-float(p[2]))-float(half[2]))
   def f64 low=float(player["y"])-r,high=float(player["y"])+float(player.get("height",1.42))+r
   dx*dx+dz*dz<r*r && float(p[1])+float(half[1])>low && float(p[1])-float(half[1])<high
}

fn _construction_collides_player(dict s,list c,dict player) bool {
   def f64 h=float(s["cell"])*0.5
   _construction_player_box(_construction_position(s,c),[h,h,h],player)
}

fn _construction_dynamic_overlap(dict s,list c) bool {
   def ptr w=s["arena"]
   def list p=_construction_position(s,c)
   def f64 h=float(s["cell"])
   mut int a=st.body(1)
   while a<=st.body(st.body_count(w)) {
      if read_f(w,a+36)>0.0 && abs(read_f(w,a)-float(p[0]))<h*1.37 &&
      abs(read_f(w,a+1)-float(p[1]))<h*1.37 && abs(read_f(w,a+2)-float(p[2]))<h*1.37 { return true }
      a+=st.BODY
   }
   false
}

fn _construction_cut(dict s,int root,int handle) dict {
   def ptr w=s["arena"]
   def int row=st.resolve(w,handle)
   if !row || int(read_f(w,row+36))!=root || read_f(w,row+41)>= -1.0 { return _construction_result(false,"That block has moved or was removed") }
   def list fragments=s["fragments"]
   mut dict old={}
   for item in fragments { def dict f=item if int(f["root"])==root { old=f break } }
   if old.len==0 { return _construction_result(false,"That fragment is no longer available") }
   def int key=-2-int(read_f(w,row+41))
   def int index=_construction_index(s,(key&1023)-1,((key>>10)&1023)-1,((key>>20)&1023)-1)
   def ptr candidate=_construction_copy(old["cells"],_construction_volume(s))
   if !candidate { return _construction_result(false,"Not enough memory to edit") }
   defer { free(candidate) }
   store8(candidate,0,index)
   def dict classified=support.classify(candidate,0,int(s["nx"]),int(s["ny"]),int(s["nz"]))
   if classified.len==0 { return _construction_result(false,"Not enough memory to edit") }
   def list groups=classified["components"]
   if fragments.len-1+groups.len>MAX_FRAGMENTS { return _construction_result(false,"Too many fragments; reset this miniature") }
   def list parts=_construction_make_parts(s,candidate,groups)
   if parts.len!=groups.len { return _construction_result(false,"Not enough memory to edit") }
   def int count=vox.cut(w,s["scratch"],root,handle)
   if count<0 { _construction_free_fragments(parts) return _construction_result(false,"Fragment capacity reached") }
   assert(count==parts.len && _construction_assign_roots(s,parts),"cut preserves connected cell groups")
   mut list next=[]
   for item in fragments { def dict f=item if int(f["root"])!=root { next=next.append(f) } }
   for item in parts { next=next.append(item) }
   _construction_free_fragment(old)
   s["fragments"]=next s["dynamic_dirty"]=true
   _construction_result(true,"",true)
}

fn edit(dict s,dict hit,bool place,int material,dict player={}) dict {
   "Edit the supported lattice, or cut a moving fragment. All capacity checks precede mutation."
   if !s.get("arena",0) || !hit.get("hit",false) { return _construction_result(false,"Aim at a block or the building foundation") }
   def int root=int(hit.get("root",0))
   if root!=0 {
      if place { return _construction_result(false,"Place blocks on the foundation or a supported block") }
      def dict result=_construction_cut(s,root,int(hit.get("handle",0)))
      if result["changed"] { assert(_construction_rebuild_dynamic(s),"detached cut collision") }
      return result
   }
   if !place && hit.get("foundation",false) { return _construction_result(false,"The foundation cannot be removed") }
   def list c=hit.get(place ? "adjacent" : "cell",[])
   if c.len!=3 || !_construction_inside(s,int(c[0]),int(c[1]),int(c[2])) { return _construction_result(false,"Outside this miniature's building area") }
   def int i=_construction_index(s,int(c[0]),int(c[1]),int(c[2]))
   def ptr cells=s["cells"]
   if place {
      def list allowed=s["placeable"]
      if !allowed.contains(material) { return _construction_result(false,"Choose a solid building material") }
      if load8(cells,i)!=0 { return _construction_result(false,"That cell is occupied") }
      mut bool attached=load8(s["anchors"],i)!=0
      for axis in range(3) { for side in [-1,1] {
            def int x=int(c[0])+(axis==0 ? int(side) : 0),y=int(c[1])+(axis==1 ? int(side) : 0),z=int(c[2])+(axis==2 ? int(side) : 0)
            if get(s,x,y,z)!=0 { attached=true }
         } }
      if !attached { return _construction_result(false,"Blocks must touch the foundation or a supported block") }
      if _construction_collides_player(s,c,player) || _construction_dynamic_overlap(s,c) { return _construction_result(false,"The space is occupied") }
   } elif load8(cells,i)==0 { return _construction_result(false,"That block was already removed") }
   def ptr candidate=_construction_copy(cells,_construction_volume(s))
   def ptr falling=zalloc(_construction_volume(s))
   if !candidate || !falling {
      if candidate { free(candidate) } if falling { free(falling) }
      return _construction_result(false,"Not enough memory to edit")
   }
   defer { free(candidate) free(falling) }
   store8(candidate,place ? material : 0,i)
   def dict classified=support.classify(candidate,s["anchors"],int(s["nx"]),int(s["ny"]),int(s["nz"]))
   if classified.len==0 { return _construction_result(false,"Not enough memory to edit") }
   def dict counts=stats(s)
   if int(classified["occupied"])+int(counts["detached"])>MAX_CELLS { return _construction_result(false,"Block limit reached; break blocks or reset") }
   def list groups=classified["components"]
   mut int detached_groups=0,detached_cells=0
   for item in groups {
      def dict group=item
      if bool(group["supported"]) { continue }
      detached_groups+=1
      def list indices=group["indices"]
      detached_cells+=indices.len
      for value in indices { def int j=int(value) store8(falling,load8(candidate,j),j) store8(candidate,0,j) }
   }
   if int(counts["fragments"])+detached_groups>MAX_FRAGMENTS ||
   st.body_count(s["arena"])+detached_cells+detached_groups>st.capacity(s["arena"]) { return _construction_result(false,"Fragment capacity reached; reset this miniature") }
   def list parts=_construction_make_parts(s,falling,groups,true)
   if parts.len!=detached_groups { return _construction_result(false,"Not enough memory to edit") }
   if !_construction_spawn(s,falling,parts) { _construction_free_fragments(parts) return _construction_result(false,"Could not create detached blocks") }
   memcpy(cells,candidate,_construction_volume(s))
   s["fixed_dirty"]=true
   assert(_construction_rebuild_fixed(s),"reserved fixed collision fits edited lattice")
   if s["dynamic_dirty"] { assert(_construction_rebuild_dynamic(s),"reserved detached collision fits live cells") }
   _construction_result(true,"",true)
}

fn _construction_ray_box(list eye,list direction,list center,f64 half,f64 reach) list {
   mut f64 entry= -1e30,exit=reach
   mut int entering=0,leaving=0,sign= -1,exit_sign=1
   for axis in range(3) {
      def f64 p=float(eye[axis])-float(center[axis]),d=float(direction[axis])
      if abs(d)<1e-12 { if abs(p)>half { return [] } continue }
      mut f64 a=(-half-p)/d,b=(half-p)/d
      mut int side= -1
      if a>b { def f64 swap=a a=b b=swap side=1 }
      if a>entry { entry=a entering=axis sign=side }
      if b<exit { exit=b leaving=axis exit_sign= -side }
      if entry>exit { return [] }
   }
   if exit<0.0 || entry>reach { return [] }
   entry>=0.0 ? [entry,entering,sign] : [exit,leaving,exit_sign]
}

fn _construction_hit(list ray,list c,int material,int root=0,int handle=0) dict {
   def int axis=int(ray[1]),side=int(ray[2])
   mut list adjacent=[c[0],c[1],c[2]],normal=[0.0,0.0,0.0]
   adjacent[axis]=int(adjacent[axis])+side normal[axis]=float(side)
   {"hit":true,"distance":ray[0],"cell":c,"adjacent":adjacent,"material":material,
      "root":root,"handle":handle,"normal":normal,"foundation":false}
}

fn aim(dict s,list eye,list forward,f64 reach) dict {
   "Nearest exact fixed cube or moving OBB, plus empty foundation for starting a build."
   if !s.get("arena",0) || eye.len!=3 || forward.len!=3 || !(reach>0.0) { return {"hit":false} }
   def f64 norm=sqrt(float(forward[0])*float(forward[0])+float(forward[1])*float(forward[1])+float(forward[2])*float(forward[2]))
   if norm<1e-12 { return {"hit":false} }
   def list direction=[float(forward[0])/norm,float(forward[1])/norm,float(forward[2])/norm]
   def f64 h=float(s["cell"])
   mut dict nearest={"hit":false}
   mut f64 best=reach
   def ptr cells=s["cells"]
   for i in range(_construction_volume(s)) {
      def int kind=int(load8(cells,i))
      if kind==0 { continue }
      def list c=_construction_coord(s,i),ray=_construction_ray_box(eye,direction,_construction_position(s,c),h*0.5,best)
      if ray.len==3 && float(ray[0])<=best { nearest=_construction_hit(ray,c,kind) best=float(ray[0]) }
   }
   def ptr w=s["arena"]
   def list fragments=s["fragments"]
   mut dict by_root={}
   for item in fragments { def dict f=item by_root[int(f["root"])]=f }
   mut int a=st.body(1)
   while a<=st.body(st.body_count(w)) {
      def int root=int(read_f(w,a+36))
      if root>0 && read_f(w,a+41)< -1.0 {
         def list q=[read_f(w,a+23),read_f(w,a+24),read_f(w,a+25),read_f(w,a+26)]
         def list local=_construction_rotate(q,[float(eye[0])-read_f(w,a),float(eye[1])-read_f(w,a+1),float(eye[2])-read_f(w,a+2)],true)
         def list ray=_construction_ray_box(local,_construction_rotate(q,direction,true),[0.0,0.0,0.0],h*0.5,best)
         if ray.len==3 && float(ray[0])<=best {
            def int key=-2-int(read_f(w,a+41))
            def list c=[(key&1023)-1,((key>>10)&1023)-1,((key>>20)&1023)-1]
            def dict f=by_root[root]
            nearest=_construction_hit(ray,c,int(load8(f["cells"],_construction_index(s,int(c[0]),int(c[1]),int(c[2])))),root,st.handle_for(w,a))
            nearest["normal"]=_construction_rotate(q,nearest["normal"])
            best=float(ray[0])
         }
      }
      a+=st.BODY
   }
   ;; Foundation is a plane at the editable grid's bottom, restricted to
   ;; marked cells. River water never supplies this placement target.
   def list low=s["lower"]
   if float(direction[1])< -1e-12 {
      def f64 t=(float(low[1])-float(eye[1]))/float(direction[1])
      if t>=0.0 && t<=best {
         def int x=int(floor((float(eye[0])+t*float(direction[0])-float(low[0]))/h))
         def int z=int(floor((float(eye[2])+t*float(direction[2])-float(low[2]))/h))
         if _construction_inside(s,x,0,z) && load8(s["anchors"],_construction_index(s,x,0,z))!=0 {
            nearest={"hit":true,"distance":t,"cell":[x,-1,z],"adjacent":[x,0,z],"material":1,
               "root":0,"handle":0,"normal":[0.0,1.0,0.0],"foundation":true}
         }
      }
   }
   nearest
}

fn _construction_impact(dict s) bool {
   ;; Require a real closing contact and a substantial loss of approach speed.
   ;; The solver relaxes its final substep impulse back to zero after a bounce,
   ;; so the integrated velocity response is the persistent impact evidence.
   ;; Gravity at rest cannot chip a block; a cooldown debounces one impact.
   def ptr w=s["arena"]
   def f64 threshold=max(1.2,sqrt(4.0*9.81*float(s["cell"])))
   def list fragments=s["fragments"]
   for item in fragments {
      def dict f=item
      if float(f["cooldown"])>0.0 { continue }
      def list indices=f["indices"]
      if indices.len<3 { continue }
      def int row=st.resolve(w,int(f["root"]))
      def list prior=f.get("velocity",[0.0,0.0,0.0,0.0,0.0,0.0])
      for k in range(st.contact_count(w)) {
         def int j=st.contact(w,k)
         def int a=int(read_f(w,j)),b=int(read_f(w,j+1))
         if a!=row && b!=row { continue }
         if read_f(w,j+13)!=0.0 { continue }
         def f64 sign=a==row ? 1.0 : -1.0
         def f64 nx=sign*read_f(w,j+2),ny=sign*read_f(w,j+3),nz=sign*read_f(w,j+4)
         def bool patch=read_f(w,j+15)>0.0
         def f64 px=patch ? read_f(w,j+20) : read_f(w,row)-nx*read_f(w,row+7)
         def f64 py=patch ? read_f(w,j+21) : read_f(w,row+1)-ny*read_f(w,row+8)
         def f64 pz=patch ? read_f(w,j+22) : read_f(w,row+2)-nz*read_f(w,row+9)
         def f64 x=px-read_f(w,row),y=py-read_f(w,row+1),z=pz-read_f(w,row+2)
         def f64 vx=float(prior[0])+float(prior[4])*z-float(prior[5])*y
         def f64 vy=float(prior[1])+float(prior[5])*x-float(prior[3])*z
         def f64 vz=float(prior[2])+float(prior[3])*y-float(prior[4])*x
         def f64 approach=vx*nx+vy*ny+vz*nz
         if approach>= -threshold { continue }
         def f64 after_x=read_f(w,row+3)+read_f(w,row+21)*z-read_f(w,row+22)*y
         def f64 after_y=read_f(w,row+4)+read_f(w,row+22)*x-read_f(w,row+20)*z
         def f64 after_z=read_f(w,row+5)+read_f(w,row+20)*y-read_f(w,row+21)*x
         if after_x*nx+after_y*ny+after_z*nz-approach<threshold*0.25 { continue }
         mut f64 distance=1e30
         mut int struck=0,child=st.body(1)
         while child<=st.body(st.body_count(w)) {
            if int(read_f(w,child+36))==int(f["root"]) {
               def f64 dx=read_f(w,child)-px,dy=read_f(w,child+1)-py,dz=read_f(w,child+2)-pz
               def f64 d=dx*dx+dy*dy+dz*dz
               if d<distance { distance=d struck=st.handle_for(w,child) }
            }
            child+=st.BODY
         }
         def dict result=_construction_cut(s,int(f["root"]),struck)
         if result["changed"] { s["crumbles"]=int(s["crumbles"])+1 return true }
      }
   }
   false
}

fn step(dict s,f64 dt) bool {
   if !s.get("arena",0) || !(dt>=0.0) { return false }
   def ptr w=s["arena"]
   s["accumulator"]=min(0.1,float(s["accumulator"])+min(dt,0.1))
   while float(s["accumulator"])>=1.0/60.0 {
      def list fragments=s["fragments"]
      for item in fragments {
         def dict f=item
         def int a=st.resolve(w,int(f["root"]))
         f["velocity"]=[read_f(w,a+3),read_f(w,a+4),read_f(w,a+5),read_f(w,a+20),read_f(w,a+21),read_f(w,a+22)]
         f["cooldown"]=max(0.0,float(f["cooldown"])-1.0/60.0)
      }
      if fragments.len>0 && !solver.step(w) { return false }
      s["ticks"]=int(s["ticks"])+1
      s["accumulator"]=max(0.0,float(s["accumulator"])-1.0/60.0)
      _=_construction_impact(s)
   }
   def list fragments=s["fragments"]
   for item in fragments {
      def dict f=item
      def list now=_construction_pose(w,int(f["root"])),old=f["pose"]
      if old.len!=7 { s["dynamic_dirty"]=true continue }
      for i in range(7) { if float(now[i])!=float(old[i]) { s["dynamic_dirty"]=true break } }
   }
   !s["dynamic_dirty"] || _construction_rebuild_dynamic(s)
}

fn prepare(dict s) int {
   "Build changed topology once. Rigid motion only changes model matrices."
   if !s.get("arena",0) { return -1 }
   def f64 h=float(s["cell"])
   def list colors=s["palette"]
   def dict land=s["static"]
   def dict cached_land=s["land_mesh"]
   if cached_land.len==0 {
      def dict built=surface.build(land["cells"],int(land["nx"]),int(land["ny"]),int(land["nz"]),colors,true,true,false,s["static_lower"],h)
      if built.len==0 { return -1 }
      s["land_mesh"]=built s["mesh_builds"]=int(s["mesh_builds"])+1
   }
   if s["fixed_dirty"] {
      def dict previous=s["fixed_mesh"]
      def int count=_construction_count(s["cells"],_construction_volume(s))
      def dict built=count>0 ? surface.build(s["cells"],int(s["nx"]),int(s["ny"]),int(s["nz"]),colors,true,true,false,s["lower"],h) : {}
      if count>0 && built.len==0 { return -1 }
      if previous.len>0 { _=surface.release(previous) }
      s["fixed_mesh"]=built s["fixed_dirty"]=false s["mesh_builds"]=int(s["mesh_builds"])+1
   }
   def list fragments=s["fragments"]
   for item in fragments {
      def dict f=item
      def dict mesh=f["mesh"]
      if mesh.len>0 { continue }
      def list pivot=f["pivot"]
      def dict built=surface.build(f["cells"],int(s["nx"]),int(s["ny"]),int(s["nz"]),colors,true,true,false,
         [-h*float(pivot[0]),-h*float(pivot[1]),-h*float(pivot[2])],h)
      if built.len==0 { return -1 }
      f["mesh"]=built s["mesh_builds"]=int(s["mesh_builds"])+1
   }
   mut int vertices=0
   for key in ["land_mesh","fixed_mesh"] { def dict m=s[key] vertices+=int(m.get("triangles",0))*3 }
   for item in fragments { def dict f=item def dict m=f["mesh"] vertices+=int(m["triangles"])*3 }
   vertices
}

fn draw(dict s,list world) bool {
   "Geometry uses world metres from create(); world is the caller's outer model matrix."
   if prepare(s)<0 { return false }
   _=gfx.set_model_matrix(world)
   for key in ["land_mesh","fixed_mesh"] {
      def dict built=s[key]
      if built.len>0 && !gfx.draw_mesh(built["mesh"]) { return false }
   }
   def list fragments=s["fragments"]
   for item in fragments {
      def dict f=item
      def dict built=f["mesh"]
      _=gfx.set_model_matrix(mat.mat4_mul(world,_construction_frame(_construction_pose(s["arena"],int(f["root"])))))
      if !gfx.draw_mesh(built["mesh"]) { _=gfx.set_model_matrix(world) return false }
   }
   _=gfx.set_model_matrix(world)
   true
}

fn _construction_clone_fragments(dict s,list fragments) list {
   mut list copies=[]
   for item in fragments {
      def dict f=item
      def ptr cells=_construction_copy(f["cells"],_construction_volume(s))
      if !cells { _construction_free_fragments(copies) return [] }
      copies=copies.append({"cells":cells,"indices":f["indices"],"pivot":f["pivot"],"root":f["root"],
            "cooldown":f["cooldown"],"mesh":{},"pose":[]})
   }
   copies
}

fn snapshot(dict s) dict {
   "Own a complete edit/play checkpoint, including detached topology and momentum."
   if !s.get("arena",0) { return {} }
   def ptr cells=_construction_copy(s["cells"],_construction_volume(s)),arena=st.snapshot(s["arena"])
   def list originals=s["fragments"],fragments=_construction_clone_fragments(s,originals)
   if !cells || !arena || fragments.len!=originals.len {
      if cells { free(cells) } if arena { st.destroy(arena) } _construction_free_fragments(fragments)
      return {}
   }
   {"cells":cells,"arena":arena,"fragments":fragments,"volume":_construction_volume(s),"owner":s["arena"],
      "ticks":s["ticks"],"crumbles":s["crumbles"],"accumulator":s["accumulator"]}
}

fn release_snapshot(dict snap) bool {
   def ptr cells=snap.get("cells",0),arena=snap.get("arena",0)
   if cells { free(cells) snap["cells"]=0 }
   if arena { st.destroy(arena) snap["arena"]=0 }
   _construction_free_fragments(snap.get("fragments",[])) snap["fragments"]=[]
   true
}

fn restore(dict s,dict snap) bool {
   if !s.get("arena",0) || !snap.get("arena",0) || !snap.get("cells",0) ||
   int(snap.get("volume",0))!=_construction_volume(s) || snap.get("owner",0)!=s["arena"] { return false }
   def list originals=snap["fragments"],fragments=_construction_clone_fragments(s,originals)
   if fragments.len!=originals.len { return false }
   if !st.restore(s["arena"],snap["arena"]) { _construction_free_fragments(fragments) return false }
   memcpy(s["cells"],snap["cells"],_construction_volume(s))
   _construction_free_fragments(s["fragments"]) s["fragments"]=fragments
   s["ticks"]=snap["ticks"] s["crumbles"]=snap["crumbles"] s["accumulator"]=snap["accumulator"]
   s["fixed_dirty"]=true s["dynamic_dirty"]=true
   _construction_rebuild_fixed(s) && _construction_rebuild_dynamic(s)
}

fn reset(dict s,dict player={}) bool {
   "Restore the authored exhibit only when no restored block encloses the player."
   def dict initial=s.get("initial",{})
   if initial.len==0 || !initial.get("arena",0) { return false }
   if player.contains("x") && player.contains("y") && player.contains("z") {
      def ptr cells=initial["cells"]
      for i in range(_construction_volume(s)) {
         if load8(cells,i)!=0 && _construction_collides_player(s,_construction_coord(s,i),player) { return false }
      }
      def ptr arena=initial["arena"]
      mut int a=st.body(1)
      while a<=st.body(st.body_count(arena)) {
         if read_f(arena,a+36)>0.0 && read_f(arena,a+41)< -1.0 {
            def list q=[read_f(arena,a+23),read_f(arena,a+24),read_f(arena,a+25),read_f(arena,a+26)]
            def list x=_construction_rotate(q,[read_f(arena,a+7),0.0,0.0])
            def list y=_construction_rotate(q,[0.0,read_f(arena,a+8),0.0])
            def list z=_construction_rotate(q,[0.0,0.0,read_f(arena,a+9)])
            def list extent=[abs(float(x[0]))+abs(float(y[0]))+abs(float(z[0])),
               abs(float(x[1]))+abs(float(y[1]))+abs(float(z[1])),abs(float(x[2]))+abs(float(y[2]))+abs(float(z[2]))]
            if _construction_player_box([read_f(arena,a),read_f(arena,a+1),read_f(arena,a+2)],extent,player) { return false }
         }
         a+=st.BODY
      }
   }
   restore(s,initial)
}

fn duplicate(dict s,ptr borrowed_base_tree=0) dict {
   "Independent edit/play owner, including its authored reset checkpoint."
   if !s.get("arena",0) { return {} }
   def dict land=s["static"]
   def dict recipe={"nx":s["nx"],"ny":s["ny"],"nz":s["nz"],"cells":s["cells"],"anchors":s["anchors"],
      "kind":s["kind"],"offset":s["offset"],"palette":s["palette"],"placeable":s["placeable"],
      "static":{"nx":land["nx"],"ny":land["ny"],"nz":land["nz"],"cells":land["cells"],"offset":s["static_offset"]}}
   def dict copy=create(recipe,s["origin"],float(s["cell"]),borrowed_base_tree)
   if copy.len==0 { return {} }
   def dict current=snapshot(s)
   if current.len==0 { _=release(copy) return {} }
   current["owner"]=copy["arena"]
   def ptr geometry=borrowed_base_tree ? borrowed_base_tree : copy["tree"]
   store64(current["arena"],geometry,96)
   def bool restored=restore(copy,current)
   _=release_snapshot(current)
   if !restored { _=release(copy) return {} }
   def dict original=s["initial"]
   def dict source={"nx":s["nx"],"ny":s["ny"],"nz":s["nz"],"arena":original["arena"],"cells":original["cells"],
      "fragments":original["fragments"],"ticks":original["ticks"],"crumbles":original["crumbles"],"accumulator":original["accumulator"]}
   def dict checkpoint=snapshot(source)
   if checkpoint.len==0 { _=release(copy) return {} }
   checkpoint["owner"]=copy["arena"] store64(checkpoint["arena"],geometry,96)
   _=release_snapshot(copy["initial"]) copy["initial"]=checkpoint
   copy
}

fn release(dict s) bool {
   "Idempotent. Owned trees must be unlinked by their borrower before release."
   _=release_snapshot(s.get("initial",{})) s["initial"]={}
   _construction_free_fragments(s.get("fragments",[])) s["fragments"]=[]
   for key in ["land_mesh","fixed_mesh"] {
      def dict built=s.get(key,{})
      if built.len>0 { _=surface.release(built) s[key]={} }
   }
   def ptr arena=s.get("arena",0),scratch=s.get("scratch",0)
   if arena { st.destroy(arena) s["arena"]=0 }
   if scratch { vox.release(scratch) s["scratch"]=0 }
   for key in ["tree","dynamic_tree"] {
      def ptr tree=s.get(key,0)
      if tree { _=bvh.attach(tree,0) bvh.destroy(tree) s[key]=0 }
   }
   for key in ["cells","anchors"] {
      def ptr p=s.get(key,0)
      if p { free(p) s[key]=0 }
   }
   def dict land=s.get("static",{})
   def ptr p=land.get("cells",0)
   if p { free(p) land["cells"]=0 }
   true
}

fn create(dict recipe,list origin,f64 cell,ptr borrowed_base_tree=0) dict {
   "Copy a CPU recipe into an independent scene owner. Origin is its tabletop centre."
   if origin.len!=3 || !(cell>=0.02 && cell<=1.0) { return {} }
   def int nx=int(recipe.get("nx",0)),ny=int(recipe.get("ny",0)),nz=int(recipe.get("nz",0))
   if nx<1 || ny<1 || nz<1 || nx>32 || ny>32 || nz>32 || nx*ny*nz>4096 ||
   !recipe.get("cells",0) || !recipe.get("anchors",0) { return {} }
   def list colors=recipe.get("palette",[]),offset=recipe.get("offset",[])
   def dict source=recipe.get("static",{})
   def int sx=int(source.get("nx",0)),sy=int(source.get("ny",0)),sz=int(source.get("nz",0))
   def list static_offset=source.get("offset",[])
   if colors.len<2 || colors.len>256 || offset.len!=3 || static_offset.len!=3 || !source.get("cells",0) ||
   sx<1 || sy<1 || sz<1 || sx>96 || sy>96 || sz>96 || sx*sy*sz>262144 { return {} }
   if _construction_count(recipe["cells"],nx*ny*nz)>MAX_CELLS { return {} }
   for i in range(nx*ny*nz) {
      def int kind=int(load8(recipe["cells"],i))
      if kind>=colors.len || _construction_water(kind) { return {} }
   }
   def ptr cells=_construction_copy(recipe["cells"],nx*ny*nz),anchors=_construction_copy(recipe["anchors"],nx*ny*nz)
   def ptr terrain=_construction_copy(source["cells"],sx*sy*sz)
   def dict s={"nx":nx,"ny":ny,"nz":nz,"cells":cells,"anchors":anchors,"kind":recipe.get("kind",""),
      "origin":[float(origin[0]),float(origin[1]),float(origin[2])],"cell":cell,"offset":offset,"static_offset":static_offset,"palette":colors,
      "static":{"nx":sx,"ny":sy,"nz":sz,"cells":terrain},"placeable":recipe.get("placeable",[]),
      "fragments":[],"land_mesh":{},"fixed_mesh":{},"fixed_dirty":true,"dynamic_dirty":true,
      "ticks":0,"crumbles":0,"mesh_builds":0,"accumulator":0.0,"initial":{}}
   if !cells || !anchors || !terrain { _=release(s) return {} }
   s["lower"]=_construction_lower(s,offset) s["static_lower"]=_construction_lower(s,static_offset)
   def int faces=_construction_faces(0,terrain,sx,sy,sz,s["static_lower"],cell,[],0,true)
   s["tree"]=bvh.create(max(1,faces+MAX_CELLS*12))
   s["dynamic_tree"]=bvh.create(MAX_CELLS*12)
   if !s["tree"] || !s["dynamic_tree"] { _=release(s) return {} }
   s["arena"]=st.create(MAX_CELLS+MAX_FRAGMENTS,borrowed_base_tree ? borrowed_base_tree : s["tree"])
   s["scratch"]=vox.create(MAX_CELLS)
   if !s["arena"] || !s["scratch"] { _=release(s) return {} }
   def bool dynamic=bool(recipe.get("initial_dynamic",false))
   def dict classified=support.classify(cells,dynamic ? 0 : anchors,nx,ny,nz)
   if classified.len==0 { _=release(s) return {} }
   def list groups=classified["components"]
   def list parts=_construction_make_parts(s,cells,groups,true)
   mut int count=0
   for item in groups { def dict group=item if !group["supported"] { count+=1 } }
   if parts.len!=count || parts.len>MAX_FRAGMENTS { _construction_free_fragments(parts) _=release(s) return {} }
   def ptr falling=zalloc(nx*ny*nz)
   if !falling { _construction_free_fragments(parts) _=release(s) return {} }
   for item in parts {
      def dict f=item
      def list indices=f["indices"]
      for value in indices { def int i=int(value) store8(falling,load8(cells,i),i) store8(cells,0,i) }
   }
   def bool spawned=_construction_spawn(s,falling,parts)
   free(falling)
   if !spawned { _construction_free_fragments(parts) _=release(s) return {} }
   if !_construction_rebuild_fixed(s) || !_construction_rebuild_dynamic(s) { _=release(s) return {} }
   def dict initial=snapshot(s)
   if initial.len==0 { _=release(s) return {} }
   s["initial"]=initial
   s
}
