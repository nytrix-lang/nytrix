;; A dynamic tree of velocity-expanded bounds. Leaves have stable body ids.
;; Branches come from the second half of a fixed arena. Nodes hold bounds,
;; parent, left, right, height, sleeping and allocated flags.
module core.math.physics.broadphase(create,destroy,offset,erase,update,set_sleeping,query,sweep,raycast,closest,depth)
use core
use core.math.physics.bvh (read_f,write_f,low,high,area,include_box,overlap)

fn offset(int id) int { 4+id*12 }

fn _left(ptr p,int j) int { int(read_f(p,j+7)) }

fn _right(ptr p,int j) int { int(read_f(p,j+8)) }

fn _parent(ptr p,int j) int { int(read_f(p,j+6)) }

fn _top(ptr p) int { int(read_f(p,1)) }

fn depth(ptr p) int { _top(p)==0 ? 0 : int(read_f(p,_top(p)+9))+1 }

fn create(int capacity) ptr {
   "Create a fixed-capacity tree with one stable leaf per body."
   if capacity<=0 || capacity>10000000 { return 0 }
   def bytes=8*offset(capacity*2)
   def p=malloc(bytes)
   if !p { return 0 }
   memset(p,0,bytes)
   write_f(p,0,float(capacity))
   write_f(p,2,float(offset(capacity)))
   mut i=capacity
   while i<2*capacity-1 { write_f(p,offset(i)+6,float(offset(i+1))) i+=1 }
   p
}

fn destroy(ptr p) { if p { free(p) } }

fn _link(ptr p,int parent,int prev,int child) {
   if parent==0 { write_f(p,1,float(child)) }
   elif _left(p,parent)==prev { write_f(p,parent+7,float(child)) }
   else { write_f(p,parent+8,float(child)) }
   write_f(p,child+6,float(parent))
}

fn _combine(ptr p,int j) {
   def a,b=_left(p,j),_right(p,j)
   memcpy(p+j*8,p+a*8,48)
   include_box(p,j,p,b)
   write_f(p,j+9,1.0+high(read_f(p,a+9),read_f(p,b+9)))
   write_f(p,j+10,low(read_f(p,a+10),read_f(p,b+10)))
}

fn _refit(ptr p,int start) {
   mut j=start
   while j>0 {
      def a,b=_left(p,j),_right(p,j)
      def d=read_f(p,b+9)-read_f(p,a+9)
      if d>1.0 || d< -1.0 {
         def taller=d>0.0 ? b : a
         def l,r=_left(p,taller),_right(p,taller)
         def shorter=read_f(p,l+9)<read_f(p,r+9) ? l : r
         _link(p,_parent(p,j),j,taller)
         _link(p,j,taller,shorter)
         _link(p,taller,shorter,j)
         _combine(p,j)
         j=taller
      }
      _combine(p,j)
      j=_parent(p,j)
   }
}

fn erase(ptr p,int id) bool {
   if id<0 || id>=int(read_f(p,0)) { return false }
   def j=offset(id)
   if read_f(p,j+11)==0.0 { return false }
   write_f(p,j+11,0.0)
   write_f(p,j+10,0.0)
   def up=_parent(p,j)
   if up==0 { write_f(p,1,0.0) return true }
   def other=_left(p,up)==j ? _right(p,up) : _left(p,up)
   def ancestor=_parent(p,up)
   _link(p,ancestor,up,other)
   write_f(p,up+6,read_f(p,2))
   write_f(p,2,float(up))
   _refit(p,ancestor)
   true
}

fn _cost(ptr p,int a,int b) f64 {
   def x=high(read_f(p,a+3),read_f(p,b+3))-low(read_f(p,a),read_f(p,b))
   def y=high(read_f(p,a+4),read_f(p,b+4))-low(read_f(p,a+1),read_f(p,b+1))
   def z=high(read_f(p,a+5),read_f(p,b+5))-low(read_f(p,a+2),read_f(p,b+2))
   x*y+y*z+z*x-area(p,a)
}

fn update(ptr p,int id,f64 x,f64 y,f64 z,f64 ex,f64 ey,f64 ez,
   f64 dx=0.0,f64 dy=0.0,f64 dz=0.0,f64 margin=0.02) bool {
   "Refit when the predicted sweep escapes the proxy or leaves excessive slack."
   if id<0 || id>=int(read_f(p,0)) { return false }
   def j=offset(id)
   def ax,ay,az=x-ex+low(dx,0.0),y-ey+low(dy,0.0),z-ez+low(dz,0.0)
   def bx,by,bz=x+ex+high(dx,0.0),y+ey+high(dy,0.0),z+ez+high(dz,0.0)
   mut shrink=false
   if read_f(p,j+11)>0.0 {
      if ax>=read_f(p,j) && ay>=read_f(p,j+1) && az>=read_f(p,j+2) &&
      bx<=read_f(p,j+3) && by<=read_f(p,j+4) && bz<=read_f(p,j+5) {
         ;; After braking, discard a long obsolete sweep. Leave room for
         ;; ordinary drift within the margin without constantly refitting.
         def slack=4.0*margin
         if ax-read_f(p,j)<=slack && ay-read_f(p,j+1)<=slack && az-read_f(p,j+2)<=slack &&
         read_f(p,j+3)-bx<=slack && read_f(p,j+4)-by<=slack && read_f(p,j+5)-bz<=slack { return false }
         shrink=true
      } else {
         ;; Moving an existing proxy preserves sleep. An erased id reused
         ;; by a different body must always start awake.
         def sleeping=read_f(p,j+10)
         erase(p,id)
         write_f(p,j+10,sleeping)
      }
   }
   write_f(p,j,ax-margin) write_f(p,j+1,ay-margin) write_f(p,j+2,az-margin)
   write_f(p,j+3,bx+margin) write_f(p,j+4,by+margin) write_f(p,j+5,bz+margin)
   if shrink { _refit(p,_parent(p,j)) return true }
   write_f(p,j+11,1.0)
   if _top(p)==0 { _link(p,0,0,j) return true }
   mut other=_top(p)
   while _left(p,other)>0 {
      def a,b=_left(p,other),_right(p,other)
      other=_cost(p,a,j)<_cost(p,b,j) ? a : b
   }
   def branch=int(read_f(p,2))
   write_f(p,2,read_f(p,branch+6))
   _link(p,_parent(p,other),other,branch)
   write_f(p,branch+7,float(other)) write_f(p,other+6,float(branch))
   write_f(p,branch+8,float(j)) write_f(p,j+6,float(branch))
   _refit(p,branch)
   true
}

fn set_sleeping(ptr p,int id,bool asleep) {
   if id<0 || id>=int(read_f(p,0)) { return }
   def j=offset(id)
   if read_f(p,j+11)==0.0 { return }
   def state=asleep ? 1.0 : 0.0
   if read_f(p,j+10)==state { return }
   write_f(p,j+10,state)
   ;; Sleep changes neither geometry nor height. Stop at the first unchanged branch.
   mut up=_parent(p,j)
   while up>0 {
      def both=low(read_f(p,_left(p,up)+10),read_f(p,_right(p,up)+10))
      if both==read_f(p,up+10) { return }
      write_f(p,up+10,both)
      up=_parent(p,up)
   }
}

fn _visit(ptr p,int j,ptr bounds,ptr out,int n,int limit,bool active_only) int {
   if j==0 || n>=limit || (active_only && read_f(p,j+10)>0.0) || !overlap(p,j,bounds,0) { return n }
   if _left(p,j)==0 {
      write_f(out,n,float((j-4)/12))
      return n+1
   }
   def next=_visit(p,_left(p,j),bounds,out,n,limit,active_only)
   if next>=limit { return next }
   _visit(p,_right(p,j),bounds,out,next,limit,active_only)
}

fn query(ptr p,ptr bounds,ptr out,int capacity,bool active_only=false) int {
   "Return candidate body ids in caller-owned f64 storage."
   _visit(p,_top(p),bounds,out,0,capacity,active_only)
}

@inline
fn _entry(ptr p,int j,ptr q,f64 maximum) f64 {
   ;; Clip the segment against each branch expanded by the moving half extents.
   mut lo,hi=0.0,maximum
   mut a=0
   while a<3 {
      def x,d,e=read_f(q,a),read_f(q,a+3),read_f(q,a+6)
      def left=read_f(p,j+a)-e-x
      def right=read_f(p,j+a+3)+e-x
      if d==0.0 {
         if left>0.0 || right<0.0 { return 2.0 }
      } else {
         def t0=left/d
         def t1=right/d
         lo=high(lo,low(t0,t1)) hi=low(hi,high(t0,t1))
         if lo>hi { return 2.0 }
      }
      a+=1
   }
   lo
}

fn _cast(ptr p,int j,ptr q,ptr out,int n,int limit,bool active_only) int {
   if j==0 || n>=limit || (active_only && read_f(p,j+10)>0.0) { return n }
   if _entry(p,j,q,1.0)>1.0 { return n }
   if _left(p,j)==0 {
      write_f(out,n,float((j-4)/12))
      return n+1
   }
   def next=_cast(p,_left(p,j),q,out,n,limit,active_only)
   if next>=limit { return next }
   _cast(p,_right(p,j),q,out,next,limit,active_only)
}

@inline
fn _segment(ptr scratch,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 ex,f64 ey,f64 ez) {
   write_f(scratch,0,x) write_f(scratch,1,y) write_f(scratch,2,z)
   write_f(scratch,3,dx) write_f(scratch,4,dy) write_f(scratch,5,dz)
   write_f(scratch,6,ex) write_f(scratch,7,ey) write_f(scratch,8,ez)
}

fn _nearest(ptr p,int j,ptr q,ptr hit,f64 t,bool active_only) {
   def a=_left(p,j)
   if a==0 {
      def id=float((j-4)/12)
      if t<read_f(hit,1) || read_f(hit,0)<0.0 || id<read_f(hit,0) {
         write_f(hit,0,id) write_f(hit,1,t)
      }
      return
   }
   def b=_right(p,j)
   def far=read_f(hit,1)
   def ta=active_only && read_f(p,a+10)>0.0 ? 2.0 : _entry(p,a,q,far)
   def tb=active_only && read_f(p,b+10)>0.0 ? 2.0 : _entry(p,b,q,far)
   ;; The nearer subtree can shorten the remaining search. Keep equal
   ;; distances eligible so insertion order cannot determine the winner.
   if ta<=tb {
      if ta<=far { _nearest(p,a,q,hit,ta,active_only) }
      if tb<=read_f(hit,1) { _nearest(p,b,q,hit,tb,active_only) }
   } else {
      if tb<=far { _nearest(p,b,q,hit,tb,active_only) }
      if ta<=read_f(hit,1) { _nearest(p,a,q,hit,ta,active_only) }
   }
}

fn closest(ptr p,ptr scratch,ptr hit,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,
   f64 ex=0.0,f64 ey=0.0,f64 ez=0.0,bool active_only=false) bool {
   "Closest broadphase proxy, not a shape contact. Write [id, fraction] or [-1, 1] to two doubles. Scratch holds nine doubles."
   write_f(hit,0,-1.0) write_f(hit,1,1.0)
   def root=_top(p)
   if root==0 || (active_only && read_f(p,root+10)>0.0) { return false }
   _segment(scratch,x,y,z,dx,dy,dz,ex,ey,ez)
   def t=_entry(p,root,scratch,1.0)
   if t>1.0 { return false }
   _nearest(p,root,scratch,hit,t,active_only)
   read_f(hit,0)>=0.0
}

fn sweep(ptr p,ptr scratch,ptr out,int limit,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,
   f64 ex,f64 ey,f64 ez,bool active_only=false) int {
   "Collect swept AABB intersections in tree order. Scratch holds nine doubles."
   ;; With motion on at most one axis the swept volume is exactly a box.
   if (dx==0.0 && (dy==0.0 || dz==0.0)) || (dy==0.0 && dz==0.0) {
      write_f(scratch,0,x-ex+low(dx,0.0)) write_f(scratch,3,x+ex+high(dx,0.0))
      write_f(scratch,1,y-ey+low(dy,0.0)) write_f(scratch,4,y+ey+high(dy,0.0))
      write_f(scratch,2,z-ez+low(dz,0.0)) write_f(scratch,5,z+ez+high(dz,0.0))
      return query(p,scratch,out,limit,active_only)
   }
   _segment(scratch,x,y,z,dx,dy,dz,ex,ey,ez)
   _cast(p,_top(p),scratch,out,0,limit,active_only)
}

fn raycast(ptr p,ptr scratch,ptr out,int limit,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz) int {
   sweep(p,scratch,out,limit,x,y,z,dx,dy,dz,0.0,0.0,0.0)
}
