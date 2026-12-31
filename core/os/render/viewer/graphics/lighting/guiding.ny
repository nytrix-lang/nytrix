;; Pilot-trained 6x6 directional irradiance maps for the adaptive diffuse
;; renderer. Each bin has equal cosine-weighted hemisphere measure. A
;; two-level row/sector CDF guides a defensive mixture; the production
;; estimator evaluates the same solid-angle PDF for both BSDF and light MIS.
;; All learning samples are discarded before independent production rays.
module core.os.render.viewer.graphics.lighting.guiding(create,release,reset,observe,build,cell_for,pdf,sample,direction_bin,trained)
use core
use core.math (sqrt,cos,sin,atan2)
use core.math.physics.bvh (read_f,write_f,low,high)

def int _header=80
def int _record=52
def int _step=4
def f64 _pi=3.141592653589793
def f64 _mix=0.25

fn _pixels(ptr p) int { int(read_f(p,0)*read_f(p,1)) }

fn _cells(ptr p) int { int(read_f(p,2)*read_f(p,3)) }

fn _observations(ptr p) ptr { p+8*_header }

fn _cell(ptr p,int k) ptr { _observations(p)+64*_pixels(p)+8*_record*k }

fn trained(ptr p) int { p ? int(read_f(p,4)) : 0 }

fn create(int w,int h) ptr {
   if w<1 || h<1 || w*h>262144 { return 0 }
   def int cols=(w+_step-1)/_step def int rows=(h+_step-1)/_step
   def ptr p=zalloc(8*_header+64*w*h+8*_record*cols*rows)
   if p {
      write_f(p,0,float(w)) write_f(p,1,float(h))
      write_f(p,2,float(cols)) write_f(p,3,float(rows))
   }
   p
}

fn release(ptr p) { if p { free(p) } }

fn reset(ptr p) {
   if p { memset(p+32,0,8*(_header-4)+64*_pixels(p)+8*_record*_cells(p)) }
}

fn _length(f64 x,f64 y,f64 z) f64 { sqrt(x*x+y*y+z*z) }

fn direction_bin(f64 nx,f64 ny,f64 nz,f64 dx,f64 dy,f64 dz) int {
   def f64 mu=nx*dx+ny*dy+nz*dz
   if mu<=0.0 { return -1 }
   mut f64 tx=abs(ny)<0.9 ? nz : 0.0
   mut f64 ty=abs(ny)<0.9 ? 0.0 : -nz
   mut f64 tz=abs(ny)<0.9 ? -nx : ny
   def f64 length=_length(tx,ty,tz)
   if length<1e-10 { return -1 }
   tx/=length ty/=length tz/=length
   def f64 bx=ny*tz-nz*ty def f64 by=nz*tx-nx*tz def f64 bz=nx*ty-ny*tx
   mut f64 phi=atan2(dx*bx+dy*by+dz*bz,dx*tx+dy*ty+dz*tz)
   if phi<0.0 { phi+=2.0*_pi }
   def int sector=int(low(5.0,phi*3.0/_pi))
   def int ring=int(low(5.0,high(0.0,6.0*(1.0-mu*mu))))
   ring*6+sector
}

fn observe(ptr p,int i,int n,f64 dx,f64 dy,f64 dz,f64 value) {
   if !p || i<0 || i>=_pixels(p) || n<1 || n>4 || !(value>=0.0 && value<1e12) { return }
   def ptr a=_observations(p)+64*i+16*(n-1)
   store32_f32(a,dx,0) store32_f32(a,dy,4) store32_f32(a,dz,8) store32_f32(a,value,12)
}

fn build(ptr p,ptr guide,int stride) {
   if !p || !guide || stride<48 { return }
   def int w=int(read_f(p,0)) def int h=int(read_f(p,1))
   def int cols=int(read_f(p,2))
   def ptr sums=p+64 def ptr counts=sums+36*8
   mut int active=0
   for k in range(_cells(p)) {
      def ptr c=_cell(p,k)
      memset(c,0,8*_record)
      def int x0=(k%cols)*_step def int y0=(k/cols)*_step
      mut int anchor=-1 mut int best=100
      for slot in range(16) {
         def int x=x0+slot%_step def int y=y0+slot/_step
         if x>=w || y>=h { continue }
         def int d=abs(2*(x-x0)-3)+abs(2*(y-y0)-3)
         if d<best && load32_f32(guide,(y*w+x)*stride)>0.0 { best=d anchor=y*w+x }
      }
      if anchor<0 { continue }
      def ptr g=guide+anchor*stride
      def f64 x=read_f(g,3) def f64 y=read_f(g,4) def f64 z=read_f(g,5)
      def f64 nx=load32_f32(g,4) def f64 ny=load32_f32(g,8) def f64 nz=load32_f32(g,12)
      def f64 depth=load32_f32(g,0)
      def int material=int(load32(g,16))
      memset(sums,0,72*8)
      mut f64 total=0.0 mut int n=0 mut f64 extent=0.0
      for slot in range(16) {
         def int xx=x0+slot%_step def int yy=y0+slot/_step
         if xx>=w || yy>=h { continue }
         def int i=yy*w+xx
         def ptr q=guide+i*stride
         def f64 d=load32_f32(q,0)
         if d<=0.0 || int(load32(q,16))!=material || abs(d-depth)>0.065*low(d,depth) { continue }
         def f64 ox=load32_f32(q,4) def f64 oy=load32_f32(q,8) def f64 oz=load32_f32(q,12)
         def f64 ax=read_f(q,3)-x def f64 ay=read_f(q,4)-y def f64 az=read_f(q,5)-z
         def f64 span=_length(ax,ay,az)
         if nx*ox+ny*oy+nz*oz<0.95 || high(abs(nx*ax+ny*ay+nz*az),abs(ox*ax+oy*ay+oz*az))>0.00001+0.03*span { continue }
         extent=high(extent,span)
         for s in range(4) {
            def ptr a=_observations(p)+64*i+16*s
            def f64 dx=load32_f32(a,0) def f64 dy=load32_f32(a,4) def f64 dz=load32_f32(a,8)
            def f64 value=load32_f32(a,12)
            def int b=direction_bin(nx,ny,nz,dx,dy,dz)
            if b<0 || !(value>=0.0 && value<1e12) { continue }
            write_f(sums,b,read_f(sums,b)+value)
            write_f(counts,b,read_f(counts,b)+1.0)
            total+=value n+=1
         }
      }
      if n<4 || !(total>1e-10) { continue }
      def f64 prior=total/float(n)
      mut f64 mass=0.0
      for b in range(36) {
         ;; A prior prevents empty pilot bins from appearing black. All
         ;; directions also retain the 75% baseline cosine component.
         def f64 weight=(read_f(sums,b)+prior)/(read_f(counts,b)+1.0)
         write_f(c,10+b,weight) mass+=weight
      }
      if !(mass>0.0) { continue }
      mut f64 marginal=0.0
      for row in range(6) {
         for col in range(6) {
            def int b=row*6+col
            def f64 prob=read_f(c,10+b)/mass
            write_f(c,10+b,prob) marginal+=prob
         }
         write_f(c,46+row,row==5 ? 1.0 : marginal)
      }
      write_f(c,0,x) write_f(c,1,y) write_f(c,2,z)
      write_f(c,3,nx) write_f(c,4,ny) write_f(c,5,nz)
      write_f(c,6,depth) write_f(c,7,float(material))
      write_f(c,8,high(extent*1.5,depth*0.01)) write_f(c,9,1.0)
      active+=1
   }
   write_f(p,4,float(active))
}

fn cell_for(ptr p,int i,f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz,f64 depth,int material) ptr {
   if !p || i<0 || i>=_pixels(p) { return 0 }
   def int w=int(read_f(p,0))
   def int k=(i%w)/_step+int(i/w/_step)*int(read_f(p,2))
   def ptr c=_cell(p,k)
   if read_f(c,9)==0.0 || int(read_f(c,7))!=material || abs(depth-read_f(c,6))>0.065*low(depth,read_f(c,6)) { return 0 }
   def f64 ox=read_f(c,3) def f64 oy=read_f(c,4) def f64 oz=read_f(c,5)
   def f64 ax=x-read_f(c,0) def f64 ay=y-read_f(c,1) def f64 az=z-read_f(c,2)
   def f64 span=_length(ax,ay,az)
   if span>read_f(c,8) || nx*ox+ny*oy+nz*oz<0.95 || high(abs(nx*ax+ny*ay+nz*az),abs(ox*ax+oy*ay+oz*az))>0.00001+0.03*span { return 0 }
   c
}

fn pdf(ptr c,f64 nx,f64 ny,f64 nz,f64 dx,f64 dy,f64 dz) f64 {
   def f64 cosine=high(0.0,nx*dx+ny*dy+nz*dz)/_pi
   if !c || cosine<=0.0 { return cosine }
   def int b=direction_bin(nx,ny,nz,dx,dy,dz)
   b>=0 ? cosine*(1.0-_mix+_mix*36.0*read_f(c,10+b)) : cosine
}

fn sample(ptr c,ptr out,f64 nx,f64 ny,f64 nz,f64 choice,f64 u,f64 v) f64 {
   if !c || !out { return 0.0 }
   mut f64 radial_u=u mut f64 azimuth=v
   if choice<_mix {
      def f64 target=choice/_mix
      mut int row=0
      while row<5 && target>=read_f(c,46+row) { row+=1 }
      mut f64 cumulative=row>0 ? read_f(c,45+row) : 0.0
      mut int col=0
      while col<5 && target>=cumulative+read_f(c,10+row*6+col) {
         cumulative+=read_f(c,10+row*6+col) col+=1
      }
      radial_u=(float(row)+u)/6.0 azimuth=(float(col)+v)/6.0
   }
   def f64 mu=sqrt(high(0.0,1.0-radial_u)) def f64 rr=sqrt(radial_u)
   def f64 phi=azimuth*2.0*_pi
   mut f64 tx=abs(ny)<0.9 ? nz : 0.0
   mut f64 ty=abs(ny)<0.9 ? 0.0 : -nz
   mut f64 tz=abs(ny)<0.9 ? -nx : ny
   def f64 length=_length(tx,ty,tz)
   if length<1e-10 { return 0.0 }
   tx/=length ty/=length tz/=length
   def f64 bx=ny*tz-nz*ty def f64 by=nz*tx-nx*tz def f64 bz=nx*ty-ny*tx
   def f64 a=rr*cos(phi) def f64 b=rr*sin(phi)
   def f64 dx=nx*mu+tx*a+bx*b def f64 dy=ny*mu+ty*a+by*b def f64 dz=nz*mu+tz*a+bz*b
   write_f(out,0,dx) write_f(out,1,dy) write_f(out,2,dz)
   pdf(c,nx,ny,nz,dx,dy,dz)
}
