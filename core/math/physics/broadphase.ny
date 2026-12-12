;; A dynamic tree of velocity-expanded bounds. Leaves have stable body ids.
;; Branches come from the second half of a fixed arena. Nodes hold bounds,
;; parent, left, right, height, sleeping and allocated flags.
module core.math.physics.broadphase(create,destroy,offset,erase,update,set_sleeping,query,sweep,raycast,depth)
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
   "Insert or refit if the predicted sweep escapes its old fat AABB."
   if id<0 || id>=int(read_f(p,0)) { return false }
   def j=offset(id)
   def ax,ay,az=x-ex+low(dx,0.0),y-ey+low(dy,0.0),z-ez+low(dz,0.0)
   def bx,by,bz=x+ex+high(dx,0.0),y+ey+high(dy,0.0),z+ez+high(dz,0.0)
   if read_f(p,j+11)>0.0 {
      if ax>=read_f(p,j) && ay>=read_f(p,j+1) && az>=read_f(p,j+2) &&
      bx<=read_f(p,j+3) && by<=read_f(p,j+4) && bz<=read_f(p,j+5) { return false }
      erase(p,id)
   }
   write_f(p,j,ax-margin) write_f(p,j+1,ay-margin) write_f(p,j+2,az-margin)
   write_f(p,j+3,bx+margin) write_f(p,j+4,by+margin) write_f(p,j+5,bz+margin)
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
   write_f(p,j+10,asleep ? 1.0 : 0.0)
   _refit(p,_parent(p,j))
}

fn _visit(ptr p,int j,ptr bounds,ptr out,int n,int limit,bool active_only) int {
   if j==0 || n>=limit || (active_only && read_f(p,j+10)>0.0) || !overlap(p,j,bounds,0) { return n }
   if _left(p,j)==0 {
      write_f(out,n,float((j-4)/12))
      return n+1
   }
   def next=_visit(p,_left(p,j),bounds,out,n,limit,active_only)
   _visit(p,_right(p,j),bounds,out,next,limit,active_only)
}

fn query(ptr p,ptr bounds,ptr out,int capacity,bool active_only=false) int {
   "Return candidate body ids in caller-owned f64 storage."
   _visit(p,_top(p),bounds,out,0,capacity,active_only)
}

fn sweep(ptr p,ptr scratch,ptr out,int limit,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,
   f64 ex,f64 ey,f64 ez,bool active_only=false) int {
   write_f(scratch,0,x-ex+low(dx,0.0)) write_f(scratch,3,x+ex+high(dx,0.0))
   write_f(scratch,1,y-ey+low(dy,0.0)) write_f(scratch,4,y+ey+high(dy,0.0))
   write_f(scratch,2,z-ez+low(dz,0.0)) write_f(scratch,5,z+ez+high(dz,0.0))
   def n=query(p,scratch,out,limit,active_only)
   write_f(scratch,0,x) write_f(scratch,1,y) write_f(scratch,2,z)
   write_f(scratch,3,dx) write_f(scratch,4,dy) write_f(scratch,5,dz)
   write_f(scratch,6,ex) write_f(scratch,7,ey) write_f(scratch,8,ez)
   mut i,w=0,0
   while i<n {
      def j=offset(int(read_f(out,i)))
      mut lo,hi=0.0,1.0
      mut a=0
      while a<3 && lo<=hi {
         def d=read_f(scratch,a+3)
         if d!=0.0 {
            def t0=(read_f(p,j+a)-read_f(scratch,a+6)-read_f(scratch,a))/d
            def t1=(read_f(p,j+a+3)+read_f(scratch,a+6)-read_f(scratch,a))/d
            lo=high(lo,low(t0,t1)) hi=low(hi,high(t0,t1))
         }
         a+=1
      }
      if lo<=hi { write_f(out,w,read_f(out,i)) w+=1 }
      i+=1
   }
   w
}

fn raycast(ptr p,ptr scratch,ptr out,int limit,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz) int {
   sweep(p,scratch,out,limit,x,y,z,dx,dy,dz,0.0,0.0,0.0)
}
