;; Spatial hierarchical importance sampling of emissive triangles. Morton
;; order clusters nearby emitters. A stochastic one-leaf cut uses flux and
;; distance bounds; the exact product of branch PDFs is available for MIS.
module core.os.render.viewer.graphics.lighting.tree(create,release,choose,probability)
use core
use core.math.physics.bvh as tri

def int stride=8

fn _node(int id) int { 1+stride*id }

fn _center(ptr source,int face,int axis) f64 {
   tri.read_f(source,face+axis)/3.0+tri.read_f(source,face+axis+3)/3.0+tri.read_f(source,face+axis+6)/3.0
}

fn _spread(int x) int {
   mut int v=x&1023
   v=(v|(v<<16))&0x030000ff
   v=(v|(v<<8))&0x0300f00f
   v=(v|(v<<4))&0x030c30c3
   (v|(v<<2))&0x09249249
}

fn _quantize(f64 x,f64 lo,f64 hi) int {
   hi>lo ? int(tri.low(1023.0,tri.high(0.0,(x-lo)/(hi-lo)*1023.0))) : 0
}

fn _radix(ptr a,ptr b,ptr counts,int n) ptr {
   mut ptr src=a
   mut ptr dst=b
   mut int shift=0
   while shift<30 {
      memset(counts,0,4096)
      mut int i=0
      while i<n {
         def bucket=(int(load32(src,8*i))>>shift)&1023
         store32(counts,int(load32(counts,4*bucket))+1,4*bucket)
         i+=1
      }
      mut int sum=0
      i=0
      while i<1024 {
         def v=int(load32(counts,4*i))
         store32(counts,sum,4*i)
         sum+=v i+=1
      }
      i=0
      while i<n {
         def key=int(load32(src,8*i))
         def bucket=(key>>shift)&1023
         def pos=int(load32(counts,4*bucket))
         store32(dst,key,8*pos)
         store32(dst,int(load32(src,8*i+4)),8*pos+4)
         store32(counts,pos+1,4*bucket)
         i+=1
      }
      def old=src src=dst dst=old
      shift+=10
   }
   src
}

fn create(ptr source,ptr table,int n,int header,int record_stride) ptr {
   if !source || !table || n<2 || n>100000 || record_stride<8 { return 0 }
   mut int leaves=1
   while leaves<n { leaves*=2 }
   def p=zalloc(8*(1+2*leaves*stride))
   def scratch=zalloc(16*n+4096)
   if !p || !scratch {
      if p { free(p) }
      if scratch { free(scratch) }
      return 0
   }
   mut f64 lx=1e100 mut f64 ly=1e100 mut f64 lz=1e100
   mut f64 hx=-1e100 mut f64 hy=-1e100 mut f64 hz=-1e100
   mut int i=0
   while i<n {
      def face=int(tri.read_f(table,header+i*record_stride))
      def x=_center(source,face,0) def y=_center(source,face,1) def z=_center(source,face,2)
      if !(abs(x)<1e50 && abs(y)<1e50 && abs(z)<1e50) { free(scratch) free(p) return 0 }
      lx=tri.low(lx,x) ly=tri.low(ly,y) lz=tri.low(lz,z)
      hx=tri.high(hx,x) hy=tri.high(hy,y) hz=tri.high(hz,z)
      i+=1
   }
   i=0
   while i<n {
      def k=header+i*record_stride
      def face=int(tri.read_f(table,k))
      def x=_quantize(_center(source,face,0),lx,hx)
      def y=_quantize(_center(source,face,1),ly,hy)
      def z=_quantize(_center(source,face,2),lz,hz)
      store32(scratch,_spread(x)|(_spread(y)<<1)|(_spread(z)<<2),8*i)
      store32(scratch,k,8*i+4)
      i+=1
   }
   def sorted=_radix(scratch,scratch+8*n,scratch+16*n,n)
   tri.write_f(p,0,float(leaves))
   i=0
   while i<n {
      def k=int(load32(sorted,8*i+4))
      def face=int(tri.read_f(table,k))
      def id=leaves+i
      def at=_node(id)
      mut int axis=0
      while axis<3 {
         def a=tri.read_f(source,face+axis)
         def b=tri.read_f(source,face+axis+3)
         def c=tri.read_f(source,face+axis+6)
         tri.write_f(p,at+axis,tri.low(a,tri.low(b,c)))
         tri.write_f(p,at+axis+3,tri.high(a,tri.high(b,c)))
         axis+=1
      }
      tri.write_f(p,at+6,tri.read_f(table,k+1)*tri.read_f(table,k+2))
      tri.write_f(p,at+7,float(k))
      tri.write_f(table,k+7,float(id))
      i+=1
   }
   free(scratch)
   i=leaves-1
   while i>0 {
      def at=_node(i) def a=_node(i*2) def b=_node(i*2+1)
      def wa=tri.read_f(p,a+6) def wb=tri.read_f(p,b+6)
      if wa<=0.0 { memcpy(p+8*at,p+8*b,56) }
      elif wb<=0.0 { memcpy(p+8*at,p+8*a,56) }
      else {
         mut int axis=0
         while axis<3 {
            tri.write_f(p,at+axis,tri.low(tri.read_f(p,a+axis),tri.read_f(p,b+axis)))
            tri.write_f(p,at+axis+3,tri.high(tri.read_f(p,a+axis+3),tri.read_f(p,b+axis+3)))
            axis+=1
         }
         tri.write_f(p,at+6,wa+wb)
      }
      i-=1
   }
   p
}

fn release(ptr p) { if p { free(p) } }

fn _importance(ptr p,int at,f64 x,f64 y,f64 z,f64 flux) f64 {
   def lx=tri.read_f(p,at) def ly=tri.read_f(p,at+1) def lz=tri.read_f(p,at+2)
   def hx=tri.read_f(p,at+3) def hy=tri.read_f(p,at+4) def hz=tri.read_f(p,at+5)
   def dx=tri.high(0.0,tri.high(lx-x,x-hx))
   def dy=tri.high(0.0,tri.high(ly-y,y-hy))
   def dz=tri.high(0.0,tri.high(lz-z,z-hz))
   def ex=hx-lx def ey=hy-ly def ez=hz-lz
   ;; Use distance to the nearest point of the cluster, not its center or
   ;; radius. A tiny relative floor only regularizes receivers inside it.
   flux/tri.high(1e-12,tri.high(dx*dx+dy*dy+dz*dz,1e-6*(ex*ex+ey*ey+ez*ez)))
}

fn _left(ptr p,int parent,f64 x,f64 y,f64 z) f64 {
   def a=_node(parent*2) def b=_node(parent*2+1)
   def wa=tri.read_f(p,a+6) def wb=tri.read_f(p,b+6)
   if wa<=0.0 { return 0.0 }
   if wb<=0.0 { return 1.0 }
   def flux=wa/(wa+wb)
   def ia=_importance(p,a,x,y,z,wa) def ib=_importance(p,b,x,y,z,wb)
   def spatial=ia+ib>0.0 && ia+ib<1e100 ? ia/(ia+ib) : flux
   ;; Keep a nonzero selection probability even for very distant emitters.
   tri.low(1.0-1e-10,tri.high(1e-10,0.9*spatial+0.1*flux))
}

fn choose(ptr p,f64 u,f64 x,f64 y,f64 z) int {
   if !p { return -1 }
   def leaves=int(tri.read_f(p,0))
   mut int id=1
   mut f64 r=tri.low(1.0-1e-15,tri.high(0.0,u))
   while id<leaves {
      def left=_left(p,id,x,y,z)
      if left>=1.0 || (left>0.0 && r<left) {
         if left<1.0 { r/=left }
         id*=2
      } else {
         if left>0.0 { r=(r-left)/(1.0-left) }
         id=id*2+1
      }
   }
   int(tri.read_f(p,_node(id)+7))
}

fn probability(ptr p,int leaf,f64 x,f64 y,f64 z) f64 {
   if !p { return 0.0 }
   def leaves=int(tri.read_f(p,0))
   if leaf<leaves || leaf>=2*leaves || tri.read_f(p,_node(leaf)+6)<=0.0 { return 0.0 }
   mut f64 prob=1.0
   mut int id=leaf
   while id>1 {
      def left=_left(p,id/2,x,y,z)
      prob*=((id&1)==0 ? left : 1.0-left)
      id/=2
   }
   prob
}
