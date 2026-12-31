;; Half-resolution voxel-space irradiance history for ordinary material
;; receivers. Each coarse probe accumulates stratified samples in linear
;; light, followed by a visibility-guided six-neighbor filter. The existing
;; material shader reconstructs the smaller volume trilinearly.
module core.os.render.viewer.graphics.voxel.receiver(create,release,reset,update,passes,resolution,tiles,width,height,probe_samples,mean,MAX_PASSES)
use core
use core.math (sqrt)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.render.viewer.graphics.voxel.scene as scene
use core.os.render.viewer.graphics.voxel.rays as ray

def int HEAD=16
def int MAX_PASSES=5

fn _n(ptr p,int k) int { int(read_f(p,k)) }

fn resolution(ptr p) int { _n(p,0) }

fn tiles(ptr p) int { _n(p,1) }

fn width(ptr p) int { resolution(p)*tiles(p) }

fn height(ptr p) int { int((resolution(p)+tiles(p)-1)/tiles(p))*resolution(p) }

fn passes(ptr p) int { p ? _n(p,3) : 0 }

fn probe_samples(ptr p) int { _n(p,8) }

fn _count(ptr p) int { _n(p,2) }

fn _means(ptr p) ptr { p+8*HEAD }

fn _filtered(ptr p) ptr { _means(p)+32*_count(p) }

fn _scratch(ptr p) ptr { _filtered(p)+24*_count(p) }

fn mean(ptr p,int i,int channel) f64 {
   i>=0 && i<_count(p) && channel>=0 && channel<3 ? read_f(_means(p),4*i+channel) : 0.0
}

fn create(int full_resolution) ptr {
   if full_resolution<4 || full_resolution>32 || full_resolution%2!=0 { return 0 }
   def res=int(full_resolution/2)
   def n=res*res*res
   mut t=1
   while t*t<res { t+=1 }
   def ptr p=malloc(8*HEAD+56*n+24)
   if !p { return 0 }
   memset(p,0,8*HEAD+56*n+24)
   write_f(p,0,float(res)) write_f(p,1,float(t)) write_f(p,2,float(n))
   p
}

fn release(ptr p) { if p { free(p) } }

fn reset(ptr p,f64 ox,f64 oy,f64 oz,f64 step) bool {
   if !p || !(step>0.0 && step<1e24) { return false }
   write_f(p,3,0.0) write_f(p,4,ox) write_f(p,5,oy) write_f(p,6,oz) write_f(p,7,step)
   write_f(p,8,0.0)
   memset(_means(p),0,56*_count(p)+24)
   true
}

fn _encode(f64 value) int { int(255.0*sqrt(low(1.0,high(0.0,value)))+0.5) }

fn _visible(ptr grid,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz) bool {
   ray.trace(grid,x,y,z,dx,dy,dz,0,0,0.00001,0.99999)==0
}

fn _accumulate(ptr p,ptr field) {
   def res=resolution(p)
   def step=read_f(p,7)
   def grid=scene.ray_grid(field)
   def pass=passes(p)
   def raw=_means(p)
   def out=_scratch(p)
   ;; Center first, followed by four tetrahedral offsets. The mean is
   ;; independent of frame time and has zero net spatial shift.
   def jitter=pass==0 ? 0.0 : step*0.25
   def index=pass-1
   def jx=(index&1)==0 ? -jitter : jitter
   def jy=(index&2)==0 ? -jitter : jitter
   def jz=((index&1)==0)==((index&2)==0) ? jitter : -jitter
   mut i=0
   while i<_count(p) {
      def x=read_f(p,4)+(float(i%res)+0.5)*step
      def y=read_f(p,5)+(float(int(i/res)%res)+0.5)*step
      def z=read_f(p,6)+(float(int(i/(res*res)))+0.5)*step
      def at=4*i
      if ray.point(grid,x,y,z)>0 {
         ;; A solid center supplies no receiver support. Never reuse
         ;; empty-space history after a moving fragment occupies it.
         write_f(raw,at,0.0) write_f(raw,at+1,0.0) write_f(raw,at+2,0.0) write_f(raw,at+3,0.0)
      } else {
         mut dx,dy,dz=jx,jy,jz
         if pass>0 && (ray.point(grid,x+dx,y+dy,z+dz)>0 || !_visible(grid,x,y,z,dx,dy,dz)) { dx=0.0 dy=0.0 dz=0.0 }
         scene.receiver_sample(field,x+dx,y+dy,z+dz,out)
         def n=read_f(raw,at+3)+1.0
         mut c=0
         while c<3 {
            def value=read_f(raw,at+c)
            write_f(raw,at+c,value+(read_f(out,c)-value)/n)
            c+=1
         }
         write_f(raw,at+3,n)
         write_f(p,8,read_f(p,8)+1.0)
      }
      i+=1
   }
   write_f(p,3,float(pass+1))
}

fn _filter(ptr p,ptr grid) {
   def raw=_means(p)
   def out=_filtered(p)
   def res=resolution(p)
   def step=read_f(p,7)
   mut i=0
   while i<_count(p) {
      def at=4*i
      if read_f(raw,at+3)==0.0 {
         write_f(out,3*i,0.0) write_f(out,3*i+1,0.0) write_f(out,3*i+2,0.0)
         i+=1 continue
      }
      def ix=i%res
      def iy=int(i/res)%res
      def iz=int(i/(res*res))
      def x=read_f(p,4)+(float(ix)+0.5)*step
      def y=read_f(p,5)+(float(iy)+0.5)*step
      def z=read_f(p,6)+(float(iz)+0.5)*step
      def r,g,b=read_f(raw,at),read_f(raw,at+1),read_f(raw,at+2)
      mut rr,gg,bb,weight=r,g,b,1.0
      mut side=0
      while side<6 {
         def axis=side>>1
         def sign=(side&1)==0 ? -1 : 1
         def coordinate=axis==0 ? ix : axis==1 ? iy : iz
         if coordinate+sign>=0 && coordinate+sign<res {
            def j=i+sign*(axis==0 ? 1 : axis==1 ? res : res*res)
            def k=4*j
            if read_f(raw,k+3)>0.0 && _visible(grid,x,y,z,
               axis==0 ? float(sign)*step : 0.0,axis==1 ? float(sign)*step : 0.0,axis==2 ? float(sign)*step : 0.0) {
               def a,c,d=read_f(raw,k),read_f(raw,k+1),read_f(raw,k+2)
               ;; Preserve shadow and albedo boundaries; isolated bright
               ;; samples cannot flood a dark neighborhood.
               def difference=abs(a-r)+abs(c-g)+abs(d-b)
               def w=0.15/(1.0+12.0*difference)
               rr+=a*w gg+=c*w bb+=d*w weight+=w
            }
         }
         side+=1
      }
      write_f(out,3*i,rr/weight) write_f(out,3*i+1,gg/weight) write_f(out,3*i+2,bb/weight)
      i+=1
   }
}

fn update(ptr p,ptr field,ptr pixels) bool {
   "Advance one bounded temporal pass and write the half-resolution RGBA8 irradiance atlas. Reset on geometry/residency change before calling again."
   if !p || !field || !pixels || read_f(p,7)<=0.0 || passes(p)>=MAX_PASSES { return false }
   _accumulate(p,field)
   _filter(p,scene.ray_grid(field))
   def res=resolution(p)
   def t=tiles(p)
   def w=width(p)
   memset(pixels,0,4*w*height(p))
   def out=_filtered(p)
   mut i=0
   while i<_count(p) {
      if read_f(_means(p),4*i+3)>0.0 {
         def z=int(i/(res*res))
         def px=i%res+(z%t)*res
         def py=int(i/res)%res+int(z/t)*res
         def c=_encode(read_f(out,3*i))|(_encode(read_f(out,3*i+1))<<8)|(_encode(read_f(out,3*i+2))<<16)|0xff000000
         store32(pixels,c,4*(px+w*py))
      }
      i+=1
   }
   true
}
