;; Distance XPBD for cables, sheets and braced volumes. Storage belongs to
;; the caller. A zero inverse mass pins a node, a zero tear ratio disables
;; rupture. Lambda is accumulated across passes, never across ticks.
module core.math.physics.soft(create,release,node,link,intact,step,skin,torn,position,move)
use core
use core.math (sqrt)
use core.math.physics.bvh (read_f,write_f,low,high)

fn create(int count,int links) ptr {
   if count<1 || count>65536 || links<0 || links>524288 { return 0 }
   def int bytes=8*(4+count*7+links*6)
   def ptr p=malloc(bytes)
   if p { memset(p,0,bytes) write_f(p,0,float(count)) write_f(p,1,float(links)) }
   p
}

fn release(ptr p) { if p { free(p) } }

fn node(ptr p,int i,f64 x,f64 y,f64 z,f64 inverse=1.0) bool {
   if !p || i<0 || i>=int(read_f(p,0)) || inverse<0.0 { return false }
   def int a=4+i*7
   write_f(p,a,x) write_f(p,a+1,y) write_f(p,a+2,z)
   memcpy(p+(a+3)*8,p+a*8,24)
   write_f(p,a+6,inverse)
   true
}

fn position(ptr p,int i,int axis) f64 {
   if !p || i<0 || i>=int(read_f(p,0)) || axis<0 || axis>2 { return 0.0 }
   read_f(p,4+i*7+axis)
}

fn move(ptr p,int i,f64 dx,f64 dy,f64 dz) {
   if !p || i<0 || i>=int(read_f(p,0)) { return }
   def int a=4+i*7
   if read_f(p,a+6)==0.0 { return }
   write_f(p,a,read_f(p,a)+dx) write_f(p,a+1,read_f(p,a+1)+dy) write_f(p,a+2,read_f(p,a+2)+dz)
}

fn link(ptr p,int i,int j,f64 compliance=0.0,f64 tear=0.0) bool {
   if !p || i<0 || j<0 || i>=int(read_f(p,0)) || j>=int(read_f(p,0)) ||
   read_f(p,2)>=read_f(p,1) || compliance<0.0 || (tear!=0.0 && tear<=1.0) { return false }
   def int a=4+i*7,b=4+j*7,c=4+7*int(read_f(p,0))+6*int(read_f(p,2))
   def f64 x=read_f(p,a)-read_f(p,b),y=read_f(p,a+1)-read_f(p,b+1),z=read_f(p,a+2)-read_f(p,b+2)
   def f64 l=sqrt(x*x+y*y+z*z)
   if l<0.000001 { return false }
   write_f(p,c,float(a)) write_f(p,c+1,float(b)) write_f(p,c+2,l)
   write_f(p,c+3,compliance) write_f(p,c+4,l*tear)
   write_f(p,2,read_f(p,2)+1.0)
   true
}

fn intact(ptr p,int constraint) bool {
   p && constraint>=0 && constraint<int(read_f(p,2)) && read_f(p,6+7*int(read_f(p,0))+6*constraint)>0.0
}

fn torn(ptr p) int { int(read_f(p,3)) }

fn skin(ptr p,int i,int j,f64 weight,int axis) f64 {
   def f64 t=low(1.0,high(0.0,weight))
   position(p,i,axis)*(1.0-t)+position(p,j,axis)*t
}

fn step(ptr p,f64 h,int passes,f64 ax,f64 ay,f64 az,f64 floor,
   f64 cx=0.0,f64 cy=0.0,f64 cz=0.0,f64 radius=0.0) bool {
   if !p || !(h>0.0 && h<=0.05) || passes<1 || passes>64 { return false }
   def int end=4+7*int(read_f(p,0)),stop=end+6*int(read_f(p,2))
   def f64 drag=1.0/(1.0+1.4*h)
   mut int a=4
   while a<end {
      if read_f(p,a+6)>0.0 {
         mut int k=0
         while k<3 {
            def f64 x=read_f(p,a+k),acc=k==0 ? ax : (k==1 ? ay : az)
            write_f(p,a+k,x+(x-read_f(p,a+k+3))*drag+h*h*acc)
            write_f(p,a+k+3,x)
            k+=1
         }
      }
      a+=7
   }
   mut int pass=0
   while pass<passes {
      mut int c=end
      while c<stop {
         def f64 rest=read_f(p,c+2)
         if rest>0.0 {
            a=int(read_f(p,c))
            def int b=int(read_f(p,c+1))
            def f64 dx=read_f(p,a)-read_f(p,b),dy=read_f(p,a+1)-read_f(p,b+1),dz=read_f(p,a+2)-read_f(p,b+2)
            def f64 l=sqrt(dx*dx+dy*dy+dz*dz),wa=read_f(p,a+6),wb=read_f(p,b+6)
            if read_f(p,c+4)>0.0 && l>read_f(p,c+4) {
               write_f(p,c+2,0.0) write_f(p,3,read_f(p,3)+1.0)
            } elif l>1e-9 && wa+wb>0.0 {
               def f64 alpha=read_f(p,c+3)/(h*h),old=pass==0 ? 0.0 : read_f(p,c+5)
               def f64 delta=(rest-l-alpha*old)/(wa+wb+alpha)
               write_f(p,c+5,old+delta)
               mut int k=0
               while k<3 {
                  def f64 shift=delta*(read_f(p,a+k)-read_f(p,b+k))/l
                  write_f(p,a+k,read_f(p,a+k)+wa*shift)
                  write_f(p,b+k,read_f(p,b+k)-wb*shift)
                  k+=1
               }
            }
         }
         c+=6
      }
      a=4
      while a<end {
         if read_f(p,a+6)>0.0 {
            if radius>0.0 {
               def f64 x=read_f(p,a)-cx,y=read_f(p,a+1)-cy,z=read_f(p,a+2)-cz,d=x*x+y*y+z*z
               if d<radius*radius {
                  if d<1e-14 { write_f(p,a+1,cy+radius) }
                  else {
                     def f64 scale=radius/sqrt(d)
                     write_f(p,a,cx+x*scale) write_f(p,a+1,cy+y*scale) write_f(p,a+2,cz+z*scale)
                  }
               }
            }
            if read_f(p,a+1)<floor { write_f(p,a+1,floor) }
         }
         a+=7
      }
      pass+=1
   }
   true
}
