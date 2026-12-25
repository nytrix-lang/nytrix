;; Import the indexed render group's CPU positions before upload or disposal.
;; The resulting BVH owns its geometry. Rendering never borrows physics memory.
module core.math.physics.collider(from_parts, convex, classify, centered)
use core
use core.math (sqrt)
use core.os (ticks)
use core.common as common
use core.math.physics.storage (BOX,SPHERE,CAPSULE,HULL,FIELD)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.bvh as tri
use core.math.physics.treecache as treecache

fn _size(dict part) int {
   if !part.get("visible",true) || !part.get("vptr",0) || int(part.get("primitive_mode",4))<4 { return 0 }
   part.get("iptr",0) ? int(part.get("icnt",0)) : int(part.get("vcnt",0))
}

fn _append(ptr tree,dict part,int stride,int n,bool local,bool material) {
   def ptr vp=part.get("vptr")
   def ip=part.get("iptr",0)
   def wide=bool(part.get("index_type_u32",false))
   def vc=int(part.get("vcnt",0))
   def id=material ? int(part.get("base_color_u32",0xffffff))&0xffffff : int(part.get("node_idx",-1))
   if vc<=0 || vc>50000000 { return }
   def mat=part.get("model",0)
   def m=is_list(mat) && mat.len>=16 && !local ? mat : [1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
   def k=m.len==18 && !is_str(m.get(16)) ? 2 : 0
   def a,bx,c,d=float(m[k]),float(m[k+4]),float(m[k+8]),float(m[k+12])
   def e,f,g,h=float(m[k+1]),float(m[k+5]),float(m[k+9]),float(m[k+13])
   def j,l,o,r=float(m[k+2]),float(m[k+6]),float(m[k+10]),float(m[k+14])
   def tmp=malloc(24*vc)
   if !tmp { return }
   mut i=0
   while i<vc {
      def x,y,z=float(load32_f32(vp,i*stride)),float(load32_f32(vp,i*stride+4)),float(load32_f32(vp,i*stride+8))
      tri.write_f(tmp,i*3,x*a+y*bx+z*c+d)
      tri.write_f(tmp,i*3+1,x*e+y*f+z*g+h)
      tri.write_f(tmp,i*3+2,x*j+y*l+z*o+r)
      i+=1
   }
   i=0
   while i+2<n {
      def u=ip ? (wide ? load32(ip,4*i) : load16(ip,2*i)) : i
      def v=ip ? (wide ? load32(ip,4*i+4) : load16(ip,2*i+2)) : i+1
      def w=ip ? (wide ? load32(ip,4*i+8) : load16(ip,2*i+4)) : i+2
      if u>=0 && u<vc && v>=0 && v<vc && w>=0 && w<vc {
         tri.add(tree,tri.read_f(tmp,3*u),tri.read_f(tmp,3*u+1),tri.read_f(tmp,3*u+2),
            tri.read_f(tmp,3*v),tri.read_f(tmp,3*v+1),tri.read_f(tmp,3*v+2),
            tri.read_f(tmp,3*w),tri.read_f(tmp,3*w+1),tri.read_f(tmp,3*w+2),id)
      }
      i+=3
   }
   free(tmp)
}

fn from_parts(list parts,int stride=64,bool local=false,bool edges=true,bool material=false) ptr {
   "Build in authored world space, or in local space for a moving mesh."
   if stride<12 { return 0 }
   def bool timing=common.env_truthy("NY_UI_BAKE_PROFILE")
   def int started=timing ? ticks() : 0
   mut total=0
   for part in parts { if is_dict(part) { total+=int(_size(part)/3) } }
   def tree=tri.create(total)
   if !tree { return 0 }
   for part in parts {
      if !is_dict(part) { continue }
      def n=_size(part)
      if n>=3 { _append(tree,part,stride,n,local,material) }
   }
   def int appended=timing ? ticks() : 0
   def int cached=treecache.key(tree,edges)
   if !treecache.restore(tree,cached) {
      if !tri.build(tree,edges) { tri.destroy(tree) return 0 }
      treecache.store(tree,cached)
   }
   if timing { print("[bake:collider] append",float(appended-started)/1e6,"build",float(ticks()-appended)/1e6) }
   tree
}

fn convex(ptr p) bool {
   "Every triangle of a convex solid lies on a supporting plane, independent of winding."
   if !p || tri.face_count(p)<4 { return false }
   def tolerance=1e-6*sqrt(tri.area(p,tri.BVH_ROOT))
   def begin=tri.face(p,0)
   def end=tri.face(p,tri.face_count(p))
   mut i=begin
   while i<end {
      def x,y,z=tri.read_f(p,i+9),tri.read_f(p,i+10),tri.read_f(p,i+11)
      def d=x*tri.read_f(p,i)+y*tri.read_f(p,i+1)+z*tri.read_f(p,i+2)
      mut pos,neg=false,false
      mut k=begin
      while k<end {
         mut j=k
         while j<k+9 {
            def v=x*tri.read_f(p,j)+y*tri.read_f(p,j+1)+z*tri.read_f(p,j+2)-d
            if v>tolerance { pos=true }
            if v< -tolerance { neg=true }
            if pos && neg { return false }
            j+=3
         }
         k+=tri.triangle
      }
      i+=tri.triangle
   }
   true
}

fn centered(list parts,ptr out) ptr {
   "Bake any authored rotation and nonuniform scale into a centred rigid shape."
   def ptr tree=from_parts(parts,64,false)
   if !tree { return 0 }
   mut k=0
   while k<3 {
      def a,b=read_f(tree,tri.BVH_ROOT+k),read_f(tree,tri.BVH_ROOT+k+3)
      write_f(out,k,(a+b)*0.5)
      write_f(out,k+3,high(0.00001,(b-a)*0.5))
      k+=1
   }
   mut i=tri.face(tree,0)
   while i<tri.face(tree,tri.face_count(tree)) {
      k=0
      while k<9 {
         write_f(tree,i+k,read_f(tree,i+k)-read_f(out,k%3))
         k+=1
      }
      i+=tri.triangle
   }
   if !tri.build(tree) { tri.destroy(tree) return 0 }
   tree
}

fn classify(ptr tree,ptr bounds) int {
   "Recognise analytic surfaces, including cap centres and long-axis capsule poles."
   def x,y,z=read_f(bounds,3),read_f(bounds,4),read_f(bounds,5)
   def axis=x>y && x>z ? 0 : y>z ? 1 : 2
   write_f(bounds,6,float(axis))
   def r=low(x,low(y,z))
   def h=read_f(bounds,3+axis)-r
   def eps=0.0001*r*r
   mut box=tri.face_count(tree)>=12
   mut rounded=tri.face_count(tree)>=32
   mut i=tri.face(tree,0)
   while i<tri.face(tree,tri.face_count(tree)) && (box || rounded) {
      mut j=i
      while j<i+9 {
         def a,b,c=read_f(tree,j),read_f(tree,j+1),read_f(tree,j+2)
         if a*a<x*x-eps || b*b<y*y-eps || c*c<z*z-eps { box=false }
         def u=read_f(tree,j+axis)
         def d=high(0.0,high(u,-u)-h)
         def err=a*a+b*b+c*c-u*u+d*d-r*r
         if err>eps || err< -eps { rounded=false }
         j+=3
      }
      i+=tri.triangle
   }
   if box && convex(tree) { return BOX }
   if rounded { return h<r*0.0001 ? SPHERE : CAPSULE }
   convex(tree) ? HULL : FIELD
}
