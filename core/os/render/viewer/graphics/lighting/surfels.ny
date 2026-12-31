;; Bounded CPU screen-cell surfels for the progressive GI filter. Each 4x4
;; screen cell chooses a valid primary hit and traces four deterministic
;; stratified distances in each of 16 outward radial bins. Moment queries
;; predict obstructed sharing; an exact segment test confirms low-confidence
;; pairs so angular binning cannot falsely darken a coplanar surface.
module core.os.render.viewer.graphics.lighting.surfels(create,release,reset,cell_count,probes,build_cell,probability,visible,shared)
use core
use core.math (sqrt,cos,sin,atan2)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.render.viewer.graphics.trace.rays as rays

def int _header=12
def int _record=54
def int _step=4
def f64 _pi=3.141592653589793

fn cell_count(ptr p) int { p ? int(read_f(p,2)*read_f(p,3)) : 0 }

fn probes(ptr p) int { p ? int(read_f(p,5)) : 0 }

fn _cell(ptr p,int k) ptr { p+8*(_header+_record*k) }

fn create(int w,int h) ptr {
   if w<1 || h<1 || w*h>262144 { return 0 }
   def int cols=(w+_step-1)/_step
   def int rows=(h+_step-1)/_step
   def ptr p=zalloc(8*(_header+cols*rows*_record))
   if p {
      write_f(p,0,float(w)) write_f(p,1,float(h))
      write_f(p,2,float(cols)) write_f(p,3,float(rows))
   }
   p
}

fn release(ptr p) { if p { free(p) } }

fn reset(ptr p) {
   if p { memset(p+40,0,8*(_header-5+_record*cell_count(p))) }
}

fn _distance(f64 x,f64 y,f64 z) f64 { sqrt(x*x+y*y+z*z) }

fn build_cell(ptr p,ptr tree,ptr guide,int stride,int k) bool {
   if !p || !tree || !guide || stride<48 || k<0 || k>=cell_count(p) { return false }
   def int w=int(read_f(p,0)) def int h=int(read_f(p,1))
   def int cols=int(read_f(p,2))
   def int x0=(k%cols)*_step def int y0=(k/cols)*_step
   def ptr c=_cell(p,k)
   memset(c,0,8*_record)
   mut int anchor=-1 mut int best=100
   mut int y=y0
   while y<h && y<y0+_step {
      mut int x=x0
      while x<w && x<x0+_step {
         def int i=y*w+x
         def int d=abs(2*(x-x0)-(_step-1))+abs(2*(y-y0)-(_step-1))
         if d<best && load32_f32(guide,i*stride)>0.0 { best=d anchor=i }
         x+=1
      }
      y+=1
   }
   if anchor<0 { return true }
   def ptr g=guide+anchor*stride
   def f64 x=read_f(g,3) def f64 yy=read_f(g,4) def f64 z=read_f(g,5)
   def f64 depth=load32_f32(g,0)
   mut f64 nx=load32_f32(g,4) mut f64 ny=load32_f32(g,8) mut f64 nz=load32_f32(g,12)
   def f64 norm=_distance(nx,ny,nz)
   if !(norm>0.9 && norm<1.1) { return true }
   nx/=norm ny/=norm nz/=norm
   mut f64 tx=abs(ny)<0.9 ? nz : 0.0
   mut f64 ty=abs(ny)<0.9 ? 0.0 : -nz
   mut f64 tz=abs(ny)<0.9 ? -nx : ny
   def f64 tn=_distance(tx,ty,tz)
   tx/=tn ty/=tn tz/=tn
   def f64 bx=ny*tz-nz*ty def f64 by=nz*tx-nx*tz def f64 bz=nx*ty-ny*tx
   ;; Local radius is bounded by the actual screen-neighborhood footprint,
   ;; not the complete world. A distant background cannot inflate moments.
   mut f64 extent=0.0
   mut int sy=y0-8
   while sy<y0+_step+8 {
      if sy>=0 && sy<h {
         mut int sx=x0-8
         while sx<x0+_step+8 {
            if sx>=0 && sx<w {
               def ptr q=guide+(sy*w+sx)*stride
               if load32_f32(q,0)>0.0 && int(load32(q,16))==int(load32(g,16)) {
                  def f64 dx=read_f(q,3)-x def f64 dy=read_f(q,4)-yy def f64 dz=read_f(q,5)-z
                  def f64 align=nx*load32_f32(q,4)+ny*load32_f32(q,8)+nz*load32_f32(q,12)
                  def f64 dist=_distance(dx,dy,dz)
                  if align>0.8 && abs(nx*dx+ny*dy+nz*dz)<0.0001+dist*0.1 { extent=high(extent,dist) }
               }
            }
            sx+=1
         }
      }
      sy+=1
   }
   def f64 limit=low(depth*0.25,extent*2.0)
   if !(limit>0.0001 && limit<1e10) { return true }
   write_f(c,0,x) write_f(c,1,yy) write_f(c,2,z)
   write_f(c,3,nx) write_f(c,4,ny) write_f(c,5,nz)
   write_f(c,6,tx) write_f(c,7,ty) write_f(c,8,tz)
   write_f(c,9,bx) write_f(c,10,by) write_f(c,11,bz)
   write_f(c,12,float(int(load32(g,16)))) write_f(c,13,depth)
   write_f(c,14,limit) write_f(c,15,float(anchor+1))
   def f64 bias=high(0.00001,depth*1e-7)
   for ring in range(4) {
      for sector in range(4) {
         mut f64 mean=0.0 mut f64 m2=0.0 mut int n=0
         for a in range(2) {
            for b in range(2) {
               def f64 phi=(float(sector)+(float(a)+0.5)*0.5)*_pi*0.5
               def f64 mu=(float(ring)+(float(b)+0.5)*0.5)*0.25
               def f64 r=sqrt(1.0-mu*mu)
               def f64 u=cos(phi)*r def f64 v=sin(phi)*r
               def f64 dx=tx*u+bx*v+nx*mu def f64 dy=ty*u+by*v+ny*mu def f64 dz=tz*u+bz*v+nz*mu
               def f64 d=rays.hit(p+48,tree,x+nx*bias,yy+ny*bias,z+nz*bias,dx,dy,dz,limit) ? read_f(p+48,0) : limit
               n+=1
               def f64 delta=d-mean
               mean+=delta/float(n) m2+=delta*(d-mean)
            }
         }
         def int slot=16+2*(ring*4+sector)
         write_f(c,slot,mean) write_f(c,slot+1,high(0.0,m2/float(n-1)))
      }
   }
   write_f(p,5,read_f(p,5)+64.0)
   true
}

fn probability(ptr p,ptr guide,int stride,int i,int j) f64 {
   if !p || !guide || i<0 || j<0 { return 1.0 }
   def int w=int(read_f(p,0)) def int h=int(read_f(p,1))
   if i>=w*h || j>=w*h { return 1.0 }
   def int k=(i%w)/_step+int(i/w/_step)*int(read_f(p,2))
   def ptr c=_cell(p,k)
   if read_f(c,15)==0.0 { return 1.0 }
   def ptr g=guide+i*stride def ptr q=guide+j*stride
   if load32_f32(g,0)<=0.0 || load32_f32(q,0)<=0.0 || int(load32(g,16))!=int(read_f(c,12)) { return 1.0 }
   def f64 nx=read_f(c,3) def f64 ny=read_f(c,4) def f64 nz=read_f(c,5)
   def f64 limit=read_f(c,14)
   def f64 ax=read_f(g,3)-read_f(c,0) def f64 ay=read_f(g,4)-read_f(c,1) def f64 az=read_f(g,5)-read_f(c,2)
   def f64 ad=_distance(ax,ay,az)
   if ad>limit*0.3 || abs(ax*nx+ay*ny+az*nz)>0.0001+ad*0.04 || nx*load32_f32(g,4)+ny*load32_f32(g,8)+nz*load32_f32(g,12)<0.9 { return 1.0 }
   def f64 dx=read_f(q,3)-read_f(c,0) def f64 dy=read_f(q,4)-read_f(c,1) def f64 dz=read_f(q,5)-read_f(c,2)
   def f64 distance=_distance(dx,dy,dz)
   if distance<=0.0001 || distance>=limit { return 1.0 }
   def f64 mu=(dx*nx+dy*ny+dz*nz)/distance
   if mu< -0.05 { return 1.0 }
   mut f64 phi=atan2(dx*read_f(c,9)+dy*read_f(c,10)+dz*read_f(c,11),dx*read_f(c,6)+dy*read_f(c,7)+dz*read_f(c,8))
   if phi<0.0 { phi+=2.0*_pi }
   def int sector=int(low(3.0,phi*2.0/_pi))
   def int ring=int(low(3.0,high(0.0,mu*4.0)))
   def int slot=16+2*(ring*4+sector)
   def f64 delta=distance-read_f(c,slot)-0.002*limit
   if delta<=0.0 { return 1.0 }
   def f64 variance=high(read_f(c,slot+1),0.0001*limit*limit)
   variance/(variance+delta*delta)
}

fn _segment_clear(ptr p,ptr tree,ptr guide,int stride,int i,int j) bool {
   def ptr a=guide+i*stride def ptr b=guide+j*stride
   def f64 bias=high(0.00001,high(load32_f32(a,0),load32_f32(b,0))*1e-7)
   def f64 x=read_f(a,3)+bias*load32_f32(a,4)
   def f64 y=read_f(a,4)+bias*load32_f32(a,8)
   def f64 z=read_f(a,5)+bias*load32_f32(a,12)
   def f64 dx=read_f(b,3)+bias*load32_f32(b,4)-x
   def f64 dy=read_f(b,4)+bias*load32_f32(b,8)-y
   def f64 dz=read_f(b,5)+bias*load32_f32(b,12)-z
   def f64 dist=_distance(dx,dy,dz)
   if dist<=2.0*bias { return true }
   !rays.hit(p+48,tree,x,y,z,dx/dist,dy/dist,dz/dist,dist-bias,true)
}

fn visible(ptr p,ptr tree,ptr guide,int stride,int i,int j) bool {
   if !p || !tree || (probability(p,guide,stride,i,j)>=0.5 && probability(p,guide,stride,j,i)>=0.5) { return true }
   ;; Chebyshev is an approximate prediction, not a proof. Confirm a
   ;; potentially occluded pair against the actual immutable scene BVH.
   _segment_clear(p,tree,guide,stride,i,j)
}

;; Lazily prepare one shared radiance estimate for the immutable 4x4 cell.
;; Only a pairwise-visible, material/plane-compatible subset participates.
;; The bitset identifies its exact membership; rejected pixels retain their
;; own local estimate. Raw sample means are never modified.
fn shared(ptr p,ptr tree,ptr raw,ptr guide,int stride,int i) ptr {
   if !p || !tree || !raw || !guide || stride<56 || i<0 { return 0 }
   def int w=int(read_f(p,0)) def int h=int(read_f(p,1))
   if i>=w*h { return 0 }
   def int x0=((i%w)/_step)*_step def int y0=((i/w)/_step)*_step
   def int k=x0/_step+(y0/_step)*int(read_f(p,2))
   def ptr c=_cell(p,k)
   def int anchor=int(read_f(c,15))-1
   if anchor<0 { return 0 }
   def ptr out=c+48*8
   if read_f(out,5)==0.0 {
      def f64 nx=read_f(c,3) def f64 ny=read_f(c,4) def f64 nz=read_f(c,5)
      def int material=int(read_f(c,12))
      def f64 depth=read_f(c,13)
      mut int mask=0
      mut f64 sum=0.0 mut f64 r=0.0 mut f64 g=0.0 mut f64 b=0.0 mut f64 var_sum=0.0
      for slot in range(16) {
         ;; Start with the anchor, then test other pixels in stable order.
         def int a=(anchor%w-x0)+_step*(anchor/w-y0)
         def int bit=(a+slot)%16
         def int x=x0+bit%_step def int y=y0+bit/_step
         if x>=w || y>=h { continue }
         def int j=y*w+x
         def ptr q=guide+j*stride
         def f64 d=load32_f32(q,0)
         if d<=0.0 || int(load32(q,16))!=material || abs(d-depth)>0.065*low(d,depth) { continue }
         def f64 ox=load32_f32(q,4) def f64 oy=load32_f32(q,8) def f64 oz=load32_f32(q,12)
         def f64 dx=read_f(q,3)-read_f(c,0) def f64 dy=read_f(q,4)-read_f(c,1) def f64 dz=read_f(q,5)-read_f(c,2)
         def f64 span=_distance(dx,dy,dz)
         if nx*ox+ny*oy+nz*oz<0.95 || span>read_f(c,14)*0.3 || high(abs(nx*dx+ny*dy+nz*dz),abs(ox*dx+oy*dy+oz*dz))>0.00001+0.03*span { continue }
         mut bool clear=true
         for prior in range(16) {
            if (mask & (1<<prior))!=0 {
               def int l=(y0+prior/_step)*w+x0+prior%_step
               if !_segment_clear(p,tree,guide,stride,j,l) { clear=false break }
            }
         }
         if !clear { continue }
         def f64 n=read_f(raw,4*j+3)
         if n<1.0 { continue }
         def f64 weight=low(n,16.0)
         def f64 variance=n>1.0 ? high(0.0,read_f(q,6))/(n*(n-1.0)) : 0.0
         sum+=weight
         r+=weight*read_f(raw,4*j) g+=weight*read_f(raw,4*j+1) b+=weight*read_f(raw,4*j+2)
         var_sum+=weight*weight*variance
         mask=mask|(1<<bit)
      }
      if sum>0.0 {
         write_f(out,0,r/sum) write_f(out,1,g/sum) write_f(out,2,b/sum)
         write_f(out,3,var_sum/(sum*sum)) write_f(out,4,float(mask))
      }
      write_f(out,5,1.0)
   }
   def int bit=(i%w-x0)+_step*(i/w-y0)
   (int(read_f(out,4)) & (1<<bit))!=0 ? out : 0
}
