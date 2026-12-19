;; Convex support and signed distance. Scratch layout in f64 slots:
;; query 0..31, support points 32..175, oriented faces 192..863,
;; horizon pairs 864..1439. Cap iterations and keep the last valid plane.
module core.math.physics.convex(distance,rotate,support,linear_cast,sweep_radius,angular_speed,sync_compound)
use core
use core.math (sqrt)
use core.math.physics.trig (angle_sin,angle_cos)
use core.math.physics.storage as arena
use core.math.physics.bvh (read_f,write_f,low,high,face,face_count,triangle)
use core.math.physics.narrowphase (closest)

fn rotate(ptr w,int a,ptr q,int j,f64 u,f64 v,f64 t,bool inverse=false) {
   def x,y,z=read_f(w,a+23),read_f(w,a+24),read_f(w,a+25)
   def s=inverse ? -read_f(w,a+26) : read_f(w,a+26)
   def i,k,l=2.0*(y*t-z*v),2.0*(z*u-x*t),2.0*(x*v-y*u)
   write_f(q,j,u+s*i+y*l-z*k)
   write_f(q,j+1,v+s*k+z*i-x*l)
   write_f(q,j+2,t+s*l+x*k-y*i)
}

;; Synchronize a compound child using the parent transform and rigid motion.
fn sync_compound(ptr w,int a,int parent,ptr q) {
   rotate(w,parent,q,0,read_f(w,a+42),read_f(w,a+43),read_f(w,a+44))
   def x,y,z=read_f(q,0),read_f(q,1),read_f(q,2)
   write_f(w,a,read_f(w,parent)+x)
   write_f(w,a+1,read_f(w,parent+1)+y)
   write_f(w,a+2,read_f(w,parent+2)+z)
   memcpy(w+8*(a+23),w+8*(parent+23),32)
   write_f(w,a+14,read_f(w,parent+14))
   if int(read_f(w,parent+10))==arena.COMPOUND {
      def u,v,t=read_f(w,parent+20),read_f(w,parent+21),read_f(w,parent+22)
      write_f(w,a+3,read_f(w,parent+3)+v*z-t*y)
      write_f(w,a+4,read_f(w,parent+4)+t*x-u*z)
      write_f(w,a+5,read_f(w,parent+5)+u*y-v*x)
      memcpy(w+8*(a+20),w+8*(parent+20),24)
   } else { memcpy(w+8*(a+3),w+8*(parent+3),24) }
}

fn support(ptr w,int a,ptr q,int j,f64 dx,f64 dy,f64 dz) {
   rotate(w,a,q,16,dx,dy,dz,true)
   def x,y,z=read_f(q,16),read_f(q,17),read_f(q,18)
   def kind=int(read_f(w,a+10))
   def ex,ey,ez=read_f(w,a+7),read_f(w,a+8),read_f(w,a+9)
   mut u,v,t=0.0,0.0,0.0
   if kind==arena.HULL {
      def p=arena.mesh(w,a)
      mut best= -1e30
      mut i=face(p,0)
      def end=face(p,face_count(p))
      while i<end {
         mut k=i
         while k<i+9 {
            def d=read_f(p,k)*x+read_f(p,k+1)*y+read_f(p,k+2)*z
            if d>best { best=d u=read_f(p,k) v=read_f(p,k+1) t=read_f(p,k+2) }
            k+=3
         }
         i+=triangle
      }
   } elif kind==arena.BOX {
      u=x<0.0 ? -ex : ex
      v=y<0.0 ? -ey : ey
      t=z<0.0 ? -ez : ez
   } else {
      def r=low(ex,low(ey,ez))
      def k=r/sqrt(high(1e-30,x*x+y*y+z*z))
      if x<0.0 { u=x*k+r-ex } else { u=x*k+ex-r }
      if y<0.0 { v=y*k+r-ey } else { v=y*k+ey-r }
      if z<0.0 { t=z*k+r-ez } else { t=z*k+ez-r }
   }
   rotate(w,a,q,j,u,v,t)
}

fn _point(ptr w,int a,int b,ptr q,int j,f64 x,f64 y,f64 z) {
   support(w,a,q,8,x,y,z)
   support(w,b,q,11,-x,-y,-z)
   mut i=0
   while i<3 {
      write_f(q,j+i,read_f(w,a+i)-read_f(w,b+i)+read_f(q,8+i)-read_f(q,11+i))
      i+=1
   }
}

fn _dot(ptr q,int j,f64 x,f64 y,f64 z) f64 {
   x*read_f(q,j)+y*read_f(q,j+1)+z*read_f(q,j+2)
}

fn _plane(ptr q,int j,int a,int b,int c,int opposite) bool {
   def x,y,z=read_f(q,a),read_f(q,a+1),read_f(q,a+2)
   def u,v,t=read_f(q,b)-x,read_f(q,b+1)-y,read_f(q,b+2)-z
   def i,k,l=read_f(q,c)-x,read_f(q,c+1)-y,read_f(q,c+2)-z
   def nx,ny,nz=v*l-t*k,t*i-u*l,u*k-v*i
   def len=sqrt(nx*nx+ny*ny+nz*nz)
   if len<1e-14 { return false }
   def d=nx*x+ny*y+nz*z
   def flip=opposite>0 ? _dot(q,opposite,nx,ny,nz)>d : d<0.0
   def s=flip ? -1.0/len : 1.0/len
   write_f(q,j,float(a)) write_f(q,j+1,float(flip ? c : b)) write_f(q,j+2,float(flip ? b : c))
   write_f(q,j+3,nx*s) write_f(q,j+4,ny*s) write_f(q,j+5,nz*s) write_f(q,j+6,d*s)
   true
}

fn _edge(ptr q,int n,int a,int b) int {
   mut i=864
   while i<n {
      if read_f(q,i)==float(b) && read_f(q,i+1)==float(a) {
         if i<n-2 { memcpy(q+i*8,q+(n-2)*8,16) }
         return n-2
      }
      i+=2
   }
   write_f(q,n,float(a)) write_f(q,n+1,float(b))
   n+2
}

fn _epa(ptr w,int a,int b,ptr q) f64 {
   mut end=220
   mut vertex=44
   mut depth=0.0
   while vertex<176 {
      mut j=192
      mut best=1e30
      while j<end {
         if read_f(q,j+6)<best { best=read_f(q,j+6) memcpy(q,q+(j+3)*8,24) }
         j+=7
      }
      def x,y,z=read_f(q,0),read_f(q,1),read_f(q,2)
      write_f(q,0,-x) write_f(q,1,-y) write_f(q,2,-z)
      depth= -high(0.0,best)
      _point(w,a,b,q,vertex,x,y,z)
      if _dot(q,vertex,x,y,z)<=best+1e-7 { break }
      j=192
      mut edges=864
      while j<end {
         if _dot(q,j+3,read_f(q,vertex),read_f(q,vertex+1),read_f(q,vertex+2))>read_f(q,j+6)+1e-9 {
            def u,v,t=int(read_f(q,j)),int(read_f(q,j+1)),int(read_f(q,j+2))
            edges=_edge(q,edges,u,v) edges=_edge(q,edges,v,t) edges=_edge(q,edges,t,u)
            end-=7
            if j<end { memcpy(q+j*8,q+end*8,56) }
         } else { j+=7 }
      }
      if edges==864 { break }
      j=864
      while j<edges && end<864 {
         if _plane(q,end,int(read_f(q,j)),int(read_f(q,j+1)),vertex,0) { end+=7 }
         j+=2
      }
      if end<=192 || end>=864 { break }
      vertex+=3
   }
   depth
}

fn distance(ptr w,int a,int b,ptr q) f64 {
   "GJK with closest-feature simplex reduction. EPA returns penetration and a B to A normal."
   mut x,y,z=read_f(w,b)-read_f(w,a),read_f(w,b+1)-read_f(w,a+1),read_f(w,b+2)-read_f(w,a+2)
   if x*x+y*y+z*z<1e-18 { x=1.0 }
   mut n,it=0,0
   mut prev=1e30
   while it<36 {
      it+=1
      def len=sqrt(high(1e-30,x*x+y*y+z*z))
      def j=32+n*3
      _point(w,a,b,q,j,x,y,z)
      def sep= -_dot(q,j,x,y,z)/len
      write_f(q,0,-x/len) write_f(q,1,-y/len) write_f(q,2,-z/len)
      if prev<1e29 && prev-sep<1e-8 { return sep }
      n+=1
      if n==1 {
         x= -read_f(q,32) y= -read_f(q,33) z= -read_f(q,34)
      } elif n==2 {
         def u,v,t=read_f(q,35)-read_f(q,32),read_f(q,36)-read_f(q,33),read_f(q,37)-read_f(q,34)
         def k=low(1.0,high(0.0,-_dot(q,32,u,v,t)/high(1e-24,u*u+v*v+t*t)))
         x= -read_f(q,32)-k*u y= -read_f(q,33)-k*v z= -read_f(q,34)-k*t
         if x*x+y*y+z*z<1e-20 {
            if u*u>t*t { x= -v y=u z=0.0 } else { x=0.0 y= -t z=v }
            prev=1e30
            continue
         }
      } else {
         mut best=1e30
         mut i=0
         mut inside=n==4
         mut count=0
         while i<(n==4 ? 4 : 1) {
            def u,v,t=32+3*i,32+3*((i+1)%4),32+3*((i+2)%4)
            def k=192+i*7
            if !_plane(q,k,u,v,t,n==4 ? 32+3*((i+3)%4) : 0) { return high(0.0,sep) }
            if n==3 || read_f(q,k+6)< -1e-10 {
               inside=false
               def d=closest(q,0.0,0.0,0.0,read_f(q,u),read_f(q,u+1),read_f(q,u+2),
                  read_f(q,v),read_f(q,v+1),read_f(q,v+2),read_f(q,t),read_f(q,t+1),read_f(q,t+2))
               if d<best {
                  best=d x=read_f(q,28) y=read_f(q,29) z=read_f(q,30)
                  def mask=d<1e-20 ? 0 : int(read_f(q,27))
                  count=0
                  if (mask & 2)==0 { memcpy(q+8*48,q+8*u,24) count=1 }
                  if (mask & 4)==0 { memcpy(q+8*(48+3*count),q+8*v,24) count+=1 }
                  if (mask & 1)==0 { memcpy(q+8*(48+3*count),q+8*t,24) count+=1 }
                  if d<1e-20 { x=read_f(q,k+3) y=read_f(q,k+4) z=read_f(q,k+5) }
               }
            }
            i+=1
         }
         if inside { return _epa(w,a,b,q) }
         memcpy(q+8*32,q+8*48,count*24)
         n=count
         if best<1e-20 { prev=1e30 continue }
      }
      prev=sqrt(x*x+y*y+z*z)
      if prev<1e-12 { return 0.0 }
   }
   prev
}

fn angular_speed(ptr w,int a) f64 {
   if int(read_f(w,a+10))==arena.SPHERE { return 0.0 }
   def x,y,z=read_f(w,a+20),read_f(w,a+21),read_f(w,a+22)
   sqrt(x*x+y*y+z*z)
}

fn sweep_radius(ptr w,int a) f64 {
   def x,y,z=read_f(w,a+7),read_f(w,a+8),read_f(w,a+9)
   sqrt(x*x+y*y+z*z)
}

fn _advance(ptr w,int a,ptr q,int j,f64 t) {
   mut i=0
   while i<3 { write_f(w,a+i,read_f(q,j+i)+t*read_f(w,a+3+i)) i+=1 }
   def angle=angular_speed(w,a)*t*0.5
   def scale=angle<1e-10 ? 0.5*t : 0.5*t*angle_sin(angle)/angle
   def x,y,z=read_f(w,a+20)*scale,read_f(w,a+21)*scale,read_f(w,a+22)*scale
   def c=angle_cos(angle)
   def u,v,r,s=read_f(q,j+3),read_f(q,j+4),read_f(q,j+5),read_f(q,j+6)
   write_f(w,a+23,c*u+x*s+y*r-z*v)
   write_f(w,a+24,c*v+y*s+z*u-x*r)
   write_f(w,a+25,c*r+z*s+x*v-y*u)
   write_f(w,a+26,c*s-x*u-y*v-z*r)
}

fn linear_cast(ptr w,int a,int b,ptr q,f64 dt) f64 {
   "Conservative advancement with a Lipschitz bound on angular closing speed. Preserve the initial transforms."
   def x,y,z=read_f(w,a+3)-read_f(w,b+3),read_f(w,a+4)-read_f(w,b+4),read_f(w,a+5)-read_f(w,b+5)
   def angular=angular_speed(w,a)*sweep_radius(w,a)+angular_speed(w,b)*sweep_radius(w,b)
   memcpy(q+8*1500,w+8*a,24) memcpy(q+8*1503,w+8*(a+23),32)
   memcpy(q+8*1507,w+8*b,24) memcpy(q+8*1510,w+8*(b+23),32)
   mut t=0.0
   mut iter=0
   while iter<48 {
      def gap=distance(w,a,b,q)
      if gap<=1e-5 { break }
      def closing=angular-_dot(q,0,x,y,z)
      if closing<1e-12 { t=dt break }
      t+=gap/closing
      if t>=dt { t=dt break }
      _advance(w,a,q,1500,t)
      _advance(w,b,q,1507,t)
      iter+=1
   }
   memcpy(w+8*a,q+8*1500,24) memcpy(w+8*(a+23),q+8*1503,32)
   memcpy(w+8*b,q+8*1507,24) memcpy(w+8*(b+23),q+8*1510,32)
   t/high(1e-12,dt)
}
