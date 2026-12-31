;; Immutable triangle BSP. Candidate planes include arbitrary face normals,
;; axes and an oblique diagonal. A triangle wholly on one side descends;
;; coplanar and straddling triangles remain at the node, exactly once.
;; The source BVH supplies immutable triangle/normal/owner records only.
module core.os.render.viewer.graphics.geometry.bsp(create,release,nodes,oblique_nodes,hit)
use core
use core.math.physics.bvh as tri
use core.math.physics.bvh (read_f,write_f,low,high)

def int HEADER=4
def int STRIDE=8

fn nodes(ptr p) int { p ? int(read_f(p,1)) : 0 }

fn oblique_nodes(ptr p) int { p ? int(read_f(p,2)) : 0 }

fn _node(int id) int { HEADER+STRIDE*id }

fn _indices(ptr p) int { HEADER+2*STRIDE*int(read_f(p,0)) }

fn _face(ptr p,int i) int { int(read_f(p,_indices(p)+i)) }

fn _swap(ptr p,int i,int j) {
   if i==j { return }
   def int base=_indices(p)
   def f64 a=read_f(p,base+i)
   write_f(p,base+i,read_f(p,base+j))
   write_f(p,base+j,a)
}

fn _dot(ptr source,int a,f64 nx,f64 ny,f64 nz) f64 {
   nx*read_f(source,a)+ny*read_f(source,a+1)+nz*read_f(source,a+2)
}

fn _side(ptr source,int a,f64 nx,f64 ny,f64 nz,f64 plane,f64 epsilon) int {
   def f64 x=_dot(source,a,nx,ny,nz),y=_dot(source,a+3,nx,ny,nz),z=_dot(source,a+6,nx,ny,nz)
   if high(x,high(y,z))<plane-epsilon { return -1 }
   if low(x,low(y,z))>plane+epsilon { return 1 }
   0
}

fn _build(ptr p,ptr source,int first,int end,int depth) int {
   def int id=nodes(p),at=_node(id),n=end-first
   write_f(p,1,float(id+1))
   write_f(p,at+4,float(first)) write_f(p,at+5,float(n))
   write_f(p,at+6,-1.0) write_f(p,at+7,-1.0)
   if n<=4 || depth>=24 { return id }
   def f64 epsilon=read_f(p,3)
   mut f64 best=float(n)*float(n),px=0.0,py=0.0,pz=0.0,split=0.0
   for candidate in range(7) {
      mut f64 nx=candidate==0 ? 1.0 : 0.0
      mut f64 ny=candidate==1 ? 1.0 : 0.0
      mut f64 nz=candidate==2 ? 1.0 : 0.0
      if candidate==3 { nx=0.5773502691896258 ny=nx nz=nx }
      if candidate>=4 {
         def int face=_face(p,first+(candidate-4)*(n-1)/2)
         nx=read_f(source,face+9) ny=read_f(source,face+10) nz=read_f(source,face+11)
      }
      mut f64 lo=1e100,hi=-1e100
      for i in range(first,end) {
         def int a=_face(p,i)
         def f64 c=(_dot(source,a,nx,ny,nz)+_dot(source,a+3,nx,ny,nz)+_dot(source,a+6,nx,ny,nz))/3.0
         lo=low(lo,c) hi=high(hi,c)
      }
      if hi-lo<=2.0*epsilon { continue }
      def f64 plane=lo+0.5*(hi-lo)
      mut int left=0,right=0
      for i in range(first,end) {
         def int side=_side(source,_face(p,i),nx,ny,nz,plane,epsilon)
         if side<0 { left+=1 }
         elif side>0 { right+=1 }
      }
      ;; Penalize triangles tested at every query through this node. A split
      ;; must strictly reduce the estimated candidate work.
      def f64 score=float(n-left-right)*float(n)+float(left)*float(left)+float(right)*float(right)
      if score<best { best=score px=nx py=ny pz=nz split=plane }
   }
   if best>=float(n)*float(n) { return id }
   mut int l=first,i=first,r=end
   while i<r {
      def int side=_side(source,_face(p,i),px,py,pz,split,epsilon)
      if side<0 { _swap(p,i,l) i+=1 l+=1 }
      elif side>0 { r-=1 _swap(p,i,r) }
      else { i+=1 }
   }
   write_f(p,at,px) write_f(p,at+1,py) write_f(p,at+2,pz) write_f(p,at+3,split)
   write_f(p,at+4,float(l)) write_f(p,at+5,float(r-l))
   if (abs(px)>1e-8 && abs(py)>1e-8) || (abs(px)>1e-8 && abs(pz)>1e-8) ||
   (abs(py)>1e-8 && abs(pz)>1e-8) { write_f(p,2,read_f(p,2)+1.0) }
   if l>first { write_f(p,at+6,float(_build(p,source,first,l,depth+1))) }
   if r<end { write_f(p,at+7,float(_build(p,source,r,end,depth+1))) }
   id
}

fn create(ptr source) ptr {
   "Build a bounded static index over an already finalized source BVH.
   The caller retains the unmodified source until the last query."
   if !source || tri.nodes(source)<=0 { return 0 }
   def int n=tri.face_count(source)
   if n<1 || n>65536 { return 0 }
   def ptr p=zalloc(8*(HEADER+2*STRIDE*n+n))
   if !p { return 0 }
   write_f(p,0,float(n))
   mut f64 scale=1.0
   for i in range(n) {
      def int face=tri.face(source,i)
      write_f(p,_indices(p)+i,float(face))
      for k in range(12) {
         def f64 v=read_f(source,face+k)
         if !(abs(v)<=1e24) { free(p) return 0 }
         scale=high(scale,abs(v))
      }
   }
   write_f(p,3,1e-10*scale)
   _build(p,source,0,n,0)
   p
}

fn release(ptr p) { if p { free(p) } }

fn _triangle(ptr source,int a,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz) f64 {
   def f64 ax=read_f(source,a),ay=read_f(source,a+1),az=read_f(source,a+2)
   def f64 ux=read_f(source,a+3)-ax,uy=read_f(source,a+4)-ay,uz=read_f(source,a+5)-az
   def f64 vx=read_f(source,a+6)-ax,vy=read_f(source,a+7)-ay,vz=read_f(source,a+8)-az
   def f64 px=dy*vz-dz*vy,py=dz*vx-dx*vz,pz=dx*vy-dy*vx
   def f64 det=ux*px+uy*py+uz*pz
   if abs(det)<1e-14 { return -1.0 }
   def f64 sx=x-ax,sy=y-ay,sz=z-az
   def f64 u=(sx*px+sy*py+sz*pz)/det
   if u<0.0 || u>1.0 { return -1.0 }
   def f64 qx=sy*uz-sz*uy,qy=sz*ux-sx*uz,qz=sx*uy-sy*ux
   def f64 v=(dx*qx+dy*qy+dz*qz)/det
   if v<0.0 || u+v>1.0 { return -1.0 }
   (vx*qx+vy*qy+vz*qz)/det
}

fn _trace(ptr p,ptr source,int id,ptr work,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,bool shadow) bool {
   if id<0 { return false }
   def int at=_node(id),first=int(read_f(p,at+4)),end=first+int(read_f(p,at+5))
   for i in range(first,end) {
      def int a=_face(p,i)
      write_f(work,2,read_f(work,2)+1.0)
      def f64 t=_triangle(source,a,x,y,z,dx,dy,dz)
      def f64 best=read_f(work,0)
      def int winner=int(read_f(work,1))
      if t>1e-7 && (t<best || (t==best && winner>0 && a<winner)) {
         write_f(work,0,t) write_f(work,1,float(a))
         if shadow { return true }
      }
   }
   def int left=int(read_f(p,at+6)),right=int(read_f(p,at+7))
   if left<0 && right<0 { return false }
   def f64 nx=read_f(p,at),ny=read_f(p,at+1),nz=read_f(p,at+2)
   def f64 origin=nx*x+ny*y+nz*z-read_f(p,at+3)
   def f64 direction=nx*dx+ny*dy+nz*dz
   ;; Test the near side first. Recompute the far-side reach after a closer
   ;; hit. Retain a numerical margin for cancellation in projected endpoints.
   for side in range(2) {
      def f64 best=read_f(work,0)
      def f64 finish=origin+direction*best
      def f64 eps=read_f(p,3)+1e-12*(abs(x)+abs(y)+abs(z)+best*(abs(dx)+abs(dy)+abs(dz)))
      def bool go_left=(origin<=0.0 && side==0) || (origin>0.0 && side==1)
      if go_left {
         if left>=0 && low(origin,finish)<=eps {
            if _trace(p,source,left,work,x,y,z,dx,dy,dz,shadow) && shadow { return true }
         }
      } else {
         if right>=0 && high(origin,finish)>=-eps {
            if _trace(p,source,right,work,x,y,z,dx,dy,dz,shadow) && shadow { return true }
         }
      }
   }
   false
}

fn hit(ptr q,ptr p,ptr source,ptr work,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,
   f64 limit,bool shadow=false,int face_slot=-1) bool {
   "Exact closest/double-sided or any-hit query, in the rays.hit ABI.
   Caller supplies 3 f64 work slots ; slot 2 accumulates triangle tests."
   if !p || !source || !work || (!shadow && !q) || !(limit>1e-7 && limit<=1e100) ||
   !(abs(x)<=1e100 && abs(y)<=1e100 && abs(z)<=1e100 &&
      abs(dx)<=1e100 && abs(dy)<=1e100 && abs(dz)<=1e100) { return false }
   write_f(work,0,limit) write_f(work,1,0.0)
   if _trace(p,source,0,work,x,y,z,dx,dy,dz,shadow) && shadow { return true }
   def int a=int(read_f(work,1))
   if !a { return false }
   def f64 nx=read_f(source,a+9),ny=read_f(source,a+10),nz=read_f(source,a+11)
   def f64 sign=dx*nx+dy*ny+dz*nz>0.0 ? -1.0 : 1.0
   write_f(q,0,read_f(work,0))
   write_f(q,1,nx*sign) write_f(q,2,ny*sign) write_f(q,3,nz*sign)
   write_f(q,4,read_f(source,a+12))
   if face_slot>=5 { write_f(q,face_slot,float(a)) }
   true
}
