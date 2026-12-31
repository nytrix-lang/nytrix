;; Screen-space, one-bounce diffuse radiance cache for a frozen primary
;; hit buffer. Adaptive 16/8/4 pixel leaves share a surface probe only
;; when their material, normal and tangent planes agree. Each probe owns
;; an 8x8 hemisphere-octahedral radiance map and 4x4,2x2,1x1 weighted mips.
module core.os.render.viewer.graphics.lighting.screen(create,release,reset,step,ready,probes,rays_cast,filled,leaf_count,owner,leaf_size,lookup,lookup_direction,resolve)
use core
use core.math (sqrt)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.render.viewer.graphics.trace.rays as ray
use core.os.render.viewer.graphics.lighting.sampling as lights

def int header=24
def int record=16+85*4
def int directions=64

fn _w(ptr p) int { int(read_f(p,0)) }

fn _h(ptr p) int { int(read_f(p,1)) }

fn _count(ptr p) int { _w(p)*_h(p) }

fn _map(ptr p) ptr { p+header*8 }

fn _queue(ptr p) ptr { _map(p)+_count(p)*4 }

fn _records(ptr p) ptr { _queue(p)+_count(p)*4 }

fn _probe(ptr p,int k) ptr { _records(p)+k*record*8 }

fn probes(ptr p) int { p ? int(read_f(p,5)) : 0 }

fn rays_cast(ptr p) int { p ? int(read_f(p,10)) : 0 }

fn filled(ptr p) int { p ? int(read_f(p,9)) : 0 }

fn ready(ptr p) bool { p && read_f(p,3)==3.0 }

fn leaf_count(ptr p,int size) int { p && (size==16 || size==8 || size==4) ? int(read_f(p,size==16 ? 11 : (size==8 ? 12 : 13))) : 0 }

fn create(int w,int h) ptr {
   if w<1 || h<1 || w>8192 || h>8192 || w*h>262144 { return 0 }
   def int leaves=((w+3)/4)*((h+3)/4)
   def ptr p=zalloc(header*8+w*h*8+leaves*record*8)
   if p {
      write_f(p,0,float(w)) write_f(p,1,float(h)) write_f(p,2,float(leaves))
   }
   p
}

fn release(ptr p) { if p { free(p) } }

fn reset(ptr p) {
   if p { memset(p+24,0,(header-3)*8+_count(p)*8) }
}

fn owner(ptr p,int i) int {
   if !p || i<0 || i>=_count(p) { return -1 }
   load32(_map(p),i*4)-1
}

fn leaf_size(ptr p,int i) int {
   def k=owner(p,i)
   k>=0 ? int(read_f(_probe(p,k),1)) : 0
}

fn _valid(ptr g) bool {
   def f64 d=load32_f32(g,0)
   def f64 nx=load32_f32(g,4) def f64 ny=load32_f32(g,8) def f64 nz=load32_f32(g,12)
   def f64 n=nx*nx+ny*ny+nz*nz
   d>0.0 && d<1e12 && n>0.81 && n<1.21 &&
   abs(read_f(g,3))<1e12 && abs(read_f(g,4))<1e12 && abs(read_f(g,5))<1e12
}

fn _compatible(ptr a,ptr b) bool {
   if !_valid(a) || !_valid(b) || load32(a,16)!=load32(b,16) { return false }
   def f64 da=load32_f32(a,0) def f64 db=load32_f32(b,0)
   if abs(da-db)>high(0.001,0.12*low(da,db)) { return false }
   def f64 nx=load32_f32(a,4) def f64 ny=load32_f32(a,8) def f64 nz=load32_f32(a,12)
   def f64 ox=load32_f32(b,4) def f64 oy=load32_f32(b,8) def f64 oz=load32_f32(b,12)
   def f64 alignment=nx*ox+ny*oy+nz*oz
   if alignment<0.92 { return false }
   def f64 x=read_f(b,3)-read_f(a,3) def f64 y=read_f(b,4)-read_f(a,4) def f64 z=read_f(b,5)-read_f(a,5)
   def f64 span=sqrt(x*x+y*y+z*z)
   def f64 plane=high(abs(nx*x+ny*y+nz*z),abs(ox*x+oy*y+oz*z))
   plane<=0.00001+span*(0.02+0.35*sqrt(high(0.0,1.0-alignment)))
}

fn _assign(ptr p,int pixel,int k) {
   store32(_map(p),k+1,pixel*4)
   def n=int(read_f(p,7))
   store32(_queue(p),pixel,n*4)
   write_f(p,7,float(n+1))
}

fn _leaf(ptr p,ptr guide,int stride,int x0,int y0,int size) {
   def w=_w(p) def h=_h(p)
   def x1=int(low(float(w),float(x0+size))) def y1=int(low(float(h),float(y0+size)))
   if x0>=x1 || y0>=y1 { return }
   mut int anchor=-1 mut int best=10000
   mut int valid=0
   for y in range(y0,y1) {
      for x in range(x0,x1) {
         def i=y*w+x
         if !_valid(guide+i*stride) { continue }
         valid+=1
         def d=abs(2*(x-x0)-(size-1))+abs(2*(y-y0)-(size-1))
         if d<best { best=d anchor=i }
      }
   }
   if anchor<0 { return }
   def ptr a=guide+anchor*stride
   mut bool uniform=valid==(x1-x0)*(y1-y0)
   if uniform {
      for y in range(y0,y1) {
         for x in range(x0,x1) {
            if !_compatible(a,guide+(y*w+x)*stride) { uniform=false break }
         }
         if !uniform { break }
      }
   }
   if !uniform && size>4 {
      def child=size/2
      _leaf(p,guide,stride,x0,y0,child)
      _leaf(p,guide,stride,x0+child,y0,child)
      _leaf(p,guide,stride,x0,y0+child,child)
      _leaf(p,guide,stride,x0+child,y0+child,child)
      return
   }
   def k=probes(p)
   if k>=int(read_f(p,2)) { return }
   def ptr q=_probe(p,k)
   memset(q,0,record*8)
   write_f(q,0,float(anchor)) write_f(q,1,float(size))
   write_f(p,5,float(k+1))
   def slot=size==16 ? 11 : (size==8 ? 12 : 13)
   write_f(p,slot,read_f(p,slot)+1.0)
   ;; A homogeneous rectangle has no holes. At minimum resolution,
   ;; seed only the anchor and let the bounded connected fill assign
   ;; compatible neighbours, never jump across a background gap.
   if uniform {
      for y in range(y0,y1) { for x in range(x0,x1) { _assign(p,y*w+x,k) } }
   } else { _assign(p,anchor,k) }
}

fn _connected(ptr p,ptr tree,ptr a,ptr b) bool {
   if !tree { return true }
   def f64 bias=high(0.00001,high(load32_f32(a,0),load32_f32(b,0))*1e-7)
   def f64 x=read_f(a,3)+bias*load32_f32(a,4)
   def f64 y=read_f(a,4)+bias*load32_f32(a,8)
   def f64 z=read_f(a,5)+bias*load32_f32(a,12)
   def f64 dx=read_f(b,3)+bias*load32_f32(b,4)-x
   def f64 dy=read_f(b,4)+bias*load32_f32(b,8)-y
   def f64 dz=read_f(b,5)+bias*load32_f32(b,12)-z
   def f64 d=sqrt(dx*dx+dy*dy+dz*dz)
   d<=2.0*bias || !ray.hit(p+128,tree,x,y,z,dx/d,dy/d,dz/d,d-bias,true)
}

fn _fill_neighbor(ptr p,ptr tree,ptr guide,int stride,int i,int j,int k) {
   if owner(p,j)>=0 { return }
   def anchor=int(read_f(_probe(p,k),0))
   def w=_w(p)
   if abs(j%w-anchor%w)>16 || abs(j/w-anchor/w)>16 { return }
   def ptr a=guide+anchor*stride def ptr b=guide+j*stride
   if !_compatible(a,b) || !_compatible(guide+i*stride,b) || !_connected(p,tree,a,b) { return }
   _assign(p,j,k)
   write_f(p,9,read_f(p,9)+1.0)
}

fn _random(int seed) f64 {
   def x=(seed*1664525+1013904223)&0xffffffff
   def y=((x^(x>>16))*2246822519)&0xffffffff
   float((y^(y>>13))&0xffffff)/16777216.0
}

fn _trace(ptr scratch,ptr tree,ptr lamps,ptr dst,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,int seed) {
   ;; Match the bucket GI/Indirect AOV: direct emitter hits at this first
   ;; bounce are excluded; their direct contribution belongs to the direct
   ;; lighting pass. Light reflected by the secondary hit is included.
   mut f64 r=0.0 mut f64 g=0.0 mut f64 b=0.0
   if ray.hit(scratch,tree,x,y,z,dx,dy,dz,1e12) {
      def f64 d=read_f(scratch,0)
      def f64 nx=read_f(scratch,1) def f64 ny=read_f(scratch,2) def f64 nz=read_f(scratch,3)
      def color=int(read_f(scratch,4))&0xffffff
      x+=d*dx+nx*0.00001 y+=d*dy+ny*0.00001 z+=d*dz+nz*0.00001
      def f64 sun=nx*0.36+ny*0.80+nz*0.48
      if sun>0.0 && !ray.hit(scratch,tree,x,y,z,0.36,0.80,0.48,1e12,true) {
         r=sun g=sun*0.96 b=sun*0.88
      }
      if lamps && lights.sample(lamps,tree,scratch,x,y,z,nx,ny,nz,_random(seed),_random(seed+1),_random(seed+2),false) {
         r+=read_f(scratch,0) g+=read_f(scratch,1) b+=read_f(scratch,2)
      }
      r*=float(color&255)/255.0 g*=float((color>>8)&255)/255.0 b*=float((color>>16)&255)/255.0
   } else {
      def f64 sky=0.15+0.32*high(0.0,dy)
      r=sky*0.72 g=sky*0.88 b=sky
   }
   write_f(dst,0,r) write_f(dst,1,g) write_f(dst,2,b)
}

fn _bake(ptr p,ptr tree,ptr lamps,ptr guide,int stride,int k) {
   def ptr q=_probe(p,k)
   def ptr a=guide+int(read_f(q,0))*stride
   mut f64 nx=load32_f32(a,4) mut f64 ny=load32_f32(a,8) mut f64 nz=load32_f32(a,12)
   def f64 norm=sqrt(nx*nx+ny*ny+nz*nz)
   nx/=norm ny/=norm nz/=norm
   mut f64 tx=abs(ny)<0.9 ? nz : 0.0
   mut f64 ty=abs(ny)<0.9 ? 0.0 : -nz
   mut f64 tz=abs(ny)<0.9 ? -nx : ny
   def f64 tn=sqrt(tx*tx+ty*ty+tz*tz)
   tx/=tn ty/=tn tz/=tn
   def f64 bx=ny*tz-nz*ty def f64 by=nz*tx-nx*tz def f64 bz=nx*ty-ny*tx
   write_f(q,2,nx) write_f(q,3,ny) write_f(q,4,nz)
   write_f(q,5,tx) write_f(q,6,ty) write_f(q,7,tz)
   write_f(q,8,bx) write_f(q,9,by) write_f(q,10,bz)
   def f64 bias=high(0.00001,float(load32_f32(a,0))*1e-7)
   def f64 x=read_f(a,3)+nx*bias def f64 y=read_f(a,4)+ny*bias def f64 z=read_f(a,5)+nz*bias
   for j in range(directions) {
      ;; Rotated square -> diamond on the upper octahedron. The
      ;; Jacobian is proportional to inverse length cubed; multiply by
      ;; cosine for the Lambertian mip hierarchy.
      def f64 u=(float(j%8)+0.5)*0.25-1.0
      def f64 v=(float(j/8)+0.5)*0.25-1.0
      def f64 lx=(u+v)*0.5 def f64 ly=(u-v)*0.5
      def f64 lz=1.0-abs(lx)-abs(ly)
      def f64 len2=lx*lx+ly*ly+lz*lz
      def f64 inv=1.0/sqrt(len2)
      def f64 dx=(tx*lx+bx*ly+nx*lz)*inv
      def f64 dy=(ty*lx+by*ly+ny*lz)*inv
      def f64 dz=(tz*lx+bz*ly+nz*lz)*inv
      def ptr dst=q+8*(16+j*4)
      _trace(p+128,tree,lamps,dst,x,y,z,dx,dy,dz,k*719+j*37)
      write_f(dst,3,lz/(len2*len2))
   }
   mut int offset=0 mut int dim=8
   while dim>1 {
      def next=offset+dim*dim
      def edge=dim/2
      for y0 in range(edge) {
         for x0 in range(edge) {
            mut f64 r=0.0 mut f64 g=0.0 mut f64 b=0.0 mut f64 weight=0.0
            for dy in range(2) {
               for dx in range(2) {
                  def ptr c=q+8*(16+4*(offset+(y0*2+dy)*dim+x0*2+dx))
                  def f64 w=read_f(c,3)
                  r+=read_f(c,0)*w g+=read_f(c,1)*w b+=read_f(c,2)*w weight+=w
               }
            }
            def ptr dst=q+8*(16+4*(next+y0*edge+x0))
            write_f(dst,0,r/weight) write_f(dst,1,g/weight) write_f(dst,2,b/weight) write_f(dst,3,weight)
         }
      }
      offset=next dim=edge
   }
   write_f(q,11,1.0)
   write_f(p,10,read_f(p,10)+float(directions))
}

fn step(ptr p,ptr tree,ptr lamps,ptr guide,int stride) bool {
   "One bounded classification tile, flood-fill batch, or 64-direction probe bake."
   if !p || !tree || !guide || stride<48 || ready(p) { return false }
   def phase=int(read_f(p,3))
   if phase==0 {
      def cols=(_w(p)+15)/16
      def n=int(read_f(p,4))
      _leaf(p,guide,stride,(n%cols)*16,(n/cols)*16,16)
      write_f(p,4,float(n+1))
      if n+1>=cols*((_h(p)+15)/16) { write_f(p,3,1.0) }
   } elif phase==1 {
      mut int head=int(read_f(p,8))
      def stop=head+128
      def w=_w(p) def h=_h(p)
      while head<int(read_f(p,7)) && head<stop {
         def i=load32(_queue(p),head*4)
         def k=owner(p,i)
         if i%w>0 { _fill_neighbor(p,tree,guide,stride,i,i-1,k) }
         if i%w+1<w { _fill_neighbor(p,tree,guide,stride,i,i+1,k) }
         if i/w>0 { _fill_neighbor(p,tree,guide,stride,i,i-w,k) }
         if i/w+1<h { _fill_neighbor(p,tree,guide,stride,i,i+w,k) }
         head+=1
      }
      write_f(p,8,float(head))
      if head>=int(read_f(p,7)) { write_f(p,3,2.0) }
   } else {
      def k=int(read_f(p,6))
      if k<probes(p) { _bake(p,tree,lamps,guide,stride,k) write_f(p,6,float(k+1)) }
      if k+1>=probes(p) { write_f(p,3,3.0) }
   }
   true
}

fn lookup(ptr p,int pixel,f64 u,f64 v,int mip,ptr out) bool {
   "Sample a probe in local hemi-oct coordinates (-1..1), including weighted mip 3 for diffuse radiance."
   def k=owner(p,pixel)
   if !ready(p) || k<0 || !out || mip<0 || mip>3 || !(abs(u)<=1.0 && abs(v)<=1.0) { return false }
   def ptr q=_probe(p,k)
   if read_f(q,11)==0.0 { return false }
   def dim=8>>mip
   def offset=mip==0 ? 0 : (mip==1 ? 64 : (mip==2 ? 80 : 84))
   def x=int(low(float(dim-1),(u+1.0)*float(dim)*0.5))
   def y=int(low(float(dim-1),(v+1.0)*float(dim)*0.5))
   def ptr src=q+8*(16+4*(offset+y*dim+x))
   write_f(out,0,read_f(src,0)) write_f(out,1,read_f(src,1)) write_f(out,2,read_f(src,2))
   true
}

fn lookup_direction(ptr p,int pixel,f64 x,f64 y,f64 z,int mip,ptr out) bool {
   "Map a world direction into the probe's tangent frame and sample its hemisphere-octahedral mip."
   def k=owner(p,pixel)
   if !ready(p) || k<0 { return false }
   def ptr q=_probe(p,k)
   def f64 lx=x*read_f(q,5)+y*read_f(q,6)+z*read_f(q,7)
   def f64 ly=x*read_f(q,8)+y*read_f(q,9)+z*read_f(q,10)
   def f64 lz=x*read_f(q,2)+y*read_f(q,3)+z*read_f(q,4)
   def f64 norm=abs(lx)+abs(ly)+abs(lz)
   if lz<0.0 || !(norm>1e-12 && norm<1e12) { return false }
   lookup(p,pixel,(lx+ly)/norm,(lx-ly)/norm,mip,out)
}

fn resolve(ptr p,ptr raw,ptr guide,int stride,ptr out,int i,bool albedo=false) bool {
   "Resolve cached diffuse incoming radiance, optionally multiplied by receiver albedo. Missing/unshareable cells retain the original independent estimate."
   def ptr dst=out+i*32
   if !lookup(p,i,0.0,0.0,3,dst) {
      memcpy(dst,raw+i*32,32)
      return false
   }
   if albedo {
      def c=load32(guide,i*stride+16)
      for k in range(3) { write_f(dst,k,read_f(dst,k)*float((c>>(k*8))&255)/255.0) }
   }
   write_f(dst,3,read_f(raw,i*4+3))
   true
}
