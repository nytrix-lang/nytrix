;; Progressive diffuse diagnostic renderer. One owned accumulator, a frozen
;; inverse camera matrix and a borrowed triangle tree. Scheduling cannot change
;; a pixel's random sequence. Each pixel has independent RGB and sample count.
module core.os.render.viewer.graphics.trace.buckets(create,import_wave,retarget,release,next,finished,tiles,completed,tile,next_tile,work,pixels,linear,output_linear,filtering,filter_ready,show_filtered,filtered,emissive_count,depth_probes,guided_cells,sorted_rays,ray_waves,proxy_tested,proxy_rejected,proxy_marched,radiance_enabled,radiance_probes,radiance_rays,radiance_filled,orders,passes)
use core
use core.math (sqrt,cos,sin,floor)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.render.viewer.graphics.trace.rays as rays
use core.os.render.viewer.graphics.lighting.sampling as lights
use core.os.render.viewer.graphics.trace.denoise as filter
use core.os.render.viewer.graphics.trace.adaptive as budget
use core.os.render.viewer.graphics.lighting.surfels as radial
use core.os.render.viewer.graphics.lighting.guiding as guiding
use core.os.render.viewer.graphics.lighting.screen as radiance
use core.os.render.viewer.graphics.trace.queue as queue
use core.os.render.viewer.graphics.geometry.sdf as sdf_proxy
use core.common as radiance_env

def list orders=["Spiral","Hilbert","Scanline"]
def list passes=["Beauty","Albedo","Normal","Depth","AO","GI","Direct","Indirect"]

;; Slots 48..59 hold a unit light frame (axis, tangent, bitangent) and
;; linear RGB, shared by every tile and preserved across camera retargets.
def int _header=60
def int _pilot=4

fn tiles(ptr p) int { int(read_f(p,9)) }

fn completed(ptr p) int { int(read_f(p,10)) }

fn emissive_count(ptr p) int { p ? lights.emitter_count(load64(p,288)) : 0 }

fn _budget(ptr p) ptr { load64(p,320) }

fn _radial(ptr p) ptr { load64(p,328) }

fn depth_probes(ptr p) int { p ? radial.probes(_radial(p)) : 0 }

fn _guiding(ptr p) ptr { load64(p,344) }

fn guided_cells(ptr p) int { p ? guiding.trained(_guiding(p)) : 0 }

fn _queue(ptr p) ptr { load64(p,360) }

fn sorted_rays(ptr p) int { p ? queue.sorted_rays(_queue(p)) : 0 }

fn ray_waves(ptr p) int { p ? queue.waves(_queue(p)) : 0 }

fn _proxy(ptr p) ptr { load64(p,368) }

fn proxy_tested(ptr p) int { p ? sdf_proxy.tested(_proxy(p)) : 0 }

fn proxy_rejected(ptr p) int { p ? sdf_proxy.rejected(_proxy(p)) : 0 }

fn proxy_marched(ptr p) int { p ? sdf_proxy.marched(_proxy(p)) : 0 }

fn _radiance(ptr p) ptr { load64(p,352) }

fn radiance_enabled(ptr p) bool { p && _radiance(p)!=0 }

fn radiance_probes(ptr p) int { p ? radiance.probes(_radiance(p)) : 0 }

fn radiance_rays(ptr p) int { p ? radiance.rays_cast(_radiance(p)) : 0 }

fn radiance_filled(ptr p) int { p ? radiance.filled(_radiance(p)) : 0 }

fn work(ptr p) int {
   def a=_budget(p)
   a && budget.steps(a)>0 ? tiles(p)*_pilot+budget.steps(a) : tiles(p)*int(read_f(p,8))
}

fn _sampled(ptr p) bool { completed(p)>=work(p) }

fn _count(ptr p) int { int(read_f(p,6))*int(read_f(p,7)) }

fn _has_filter(ptr p) bool { read_f(p,32)>0.0 }

fn filter_ready(ptr p) bool { _has_filter(p) && int(read_f(p,33))>=_count(p) }

fn filtering(ptr p) bool { _sampled(p) && _has_filter(p) && !filter_ready(p) }

fn finished(ptr p) bool { _sampled(p) && !filtering(p) }

fn linear(ptr p) ptr { p+8*(_header+tiles(p)) }

;; Keep all f64 arrays eight-byte aligned even for odd pixel counts.
fn _guide(ptr p) ptr { linear(p)+32*_count(p) }

fn _filtered_linear(ptr p) ptr { _guide(p)+filter.guide_stride*_count(p) }

fn _raw_pixels(ptr p) ptr { _has_filter(p) ? _filtered_linear(p)+36*_count(p) : linear(p)+32*_count(p) }

fn filtered(ptr p) bool { filter_ready(p) && read_f(p,34)>0.0 }

fn show_filtered(ptr p,bool enabled) bool {
   if !filter_ready(p) || enabled==filtered(p) { return false }
   write_f(p,34,enabled ? 1.0 : 0.0)
   true
}

fn output_linear(ptr p) ptr { filtered(p) ? _filtered_linear(p) : linear(p) }

fn pixels(ptr p) ptr { filtered(p) ? _filtered_linear(p)+32*_count(p) : _raw_pixels(p) }

fn release(ptr p) {
   if p { sdf_proxy.release(_proxy(p)) queue.release(_queue(p)) }
   if p { guiding.release(_guiding(p)) }
   if p { radiance.release(_radiance(p)) }
   if p { lights.release(load64(p,288)) budget.release(_budget(p)) radial.release(_radial(p)) free(p) }
}

fn tile(ptr p,int k) int { k>=0 && k<tiles(p) ? int(read_f(p,_header+k)) : -1 }

fn next_tile(ptr p) int {
   if !p || _sampled(p) { return -1 }
   def n=completed(p)
   def a=_budget(p)
   tile(p,a && n>=_pilot*tiles(p) ? budget.tile_index(a,n-_pilot*tiles(p)) : n%tiles(p))
}

fn _schedule(ptr p,int w,int h,int order) {
   mut n=0
   if order==0 {
      mut x,y=int((w-1)/2),int((h-1)/2)
      mut dx,dy=1,0
      mut span,step,turn=1,0,0
      while n<w*h {
         if x>=0 && x<w && y>=0 && y<h { write_f(p,_header+n,float(y*w+x)) n+=1 }
         x+=dx y+=dy step+=1
         if step==span {
            def prev=dx
            dx=0-dy dy=prev
            turn+=1 step=0
            if (turn&1)==0 { span+=1 }
         }
      }
      return
   }
   mut dim=1
   while dim<w || dim<h { dim*=2 }
   mut i=0
   while n<w*h {
      if order==2 { write_f(p,_header+n,float(n)) n+=1 continue }
      mut x,y,s,t=0,0,1,i
      while s<dim {
         def rx=(t>>1)&1
         def ry=(t^rx)&1
         if ry==0 {
            def old=x
            x=rx==1 ? s-1-y : y
            y=rx==1 ? s-1-old : old
         }
         x+=s*rx y+=s*ry t=t>>2 s*=2
      }
      if x<w && y<h { write_f(p,_header+n,float(y*w+x)) n+=1 }
      i+=1
   }
}

fn _key_frame(ptr p,list key) {
   def list source=key.len==6 ? key : [0.36,0.80,0.48,1.0,0.96,0.88]
   def f64 x=float(source[0]),y=float(source[1]),z=float(source[2])
   def f64 length=sqrt(x*x+y*y+z*z)
   if length<0.000001 { return }
   def f64 nx=x/length,ny=y/length,nz=z/length
   def f64 span=sqrt(nx*nx+nz*nz)
   def f64 tx=span>0.000001 ? nz/span : 1.0,tz=span>0.000001 ? -nx/span : 0.0
   write_f(p,48,nx) write_f(p,49,ny) write_f(p,50,nz)
   write_f(p,51,tx) write_f(p,52,0.0) write_f(p,53,tz)
   write_f(p,54,ny*tz) write_f(p,55,nz*tx-nx*tz) write_f(p,56,-ny*tx)
   for i in range(3) { write_f(p,57+i,high(0.0,float(source[3+i]))) }
}

fn create(ptr tree,list inverse,int w,int h,int size,int order,int spp,int pass_id,int bounces=1,bool denoise=false,list emitters=[],bool adaptive=false,bool screen_cache=false,bool sort_rays=true,bool sdf_trace=false,f64 sun_diameter=0.0,list key=[]) ptr {
   if !tree || inverse.len!=18 || w<1 || h<1 || w>8192 || h>8192 || w*h>16777216 ||
   size<4 || size>256 || order<0 || order>2 || spp<1 || spp>4096 || pass_id<0 || pass_id>=8 || bounces<0 || bounces>8 { return 0 }
   def cols=int((w+size-1)/size)
   def rows=int((h+size-1)/size)
   def enabled=denoise && (pass_id==0 || pass_id==4 || pass_id==5 || pass_id==6 || pass_id==7)
   if enabled && w*h>4194304 { return 0 }
   def bytes=8*(_header+cols*rows)+(enabled ? 72+filter.guide_stride : 36)*w*h
   def p=malloc(bytes)
   if !p { return 0 }
   memset(p,0,bytes)
   _key_frame(p,key)
   store64(p,tree,40)
   if sdf_trace { write_f(p,47,1.0) store64(p,sdf_proxy.create(tree,16),368) }
   store64(p,lights.create(tree,emitters),288)
   if adaptive && spp>=8 && pass_id==0 { store64(p,budget.create(w*h,cols*rows),320) }
   if adaptive && enabled && pass_id==0 { store64(p,radial.create(w,h),328) }
   if load64(p,320) && enabled && bounces>0 { store64(p,guiding.create(w,h),344) }
   if sort_rays && adaptive && pass_id==0 && size<=64 && bounces>0 { store64(p,queue.create(size*size),360) }
   ;; Optional biased one-bounce cache output, with raw samples retained.
   ;; Other AOVs and multi-bounce transport use their ordinary estimator.
   if enabled && (pass_id==5 || pass_id==7) && bounces==1 && (screen_cache || radiance_env.env_truthy("NY_UI_SCREEN_RADIANCE")) {
      store64(p,radiance.create(w,h),352)
   }
   write_f(p,6,float(w)) write_f(p,7,float(h)) write_f(p,8,float(spp))
   write_f(p,9,float(cols*rows)) write_f(p,11,float(size)) write_f(p,12,float(cols))
   write_f(p,13,float(pass_id)) write_f(p,14,float(bounces))
   ;; Store the solid angle divided by 2 pi. A zero diameter preserves
   ;; the directional-light estimator for existing callers.
   write_f(p,15,1.0-cos(low(10.0,high(0.0,sun_diameter))*0.008726646259971648))
   if enabled { write_f(p,32,1.0) write_f(p,34,1.0) }
   mut i=0
   while i<16 { write_f(p,16+i,float(inverse[i+2])) i+=1 }
   _schedule(p,cols,rows,order)
   p
}

fn retarget(ptr p,ptr tree,list inverse,bool geometry_changed=false,list emitters=[]) bool {
   "Changes the source geometry or camera and clears the previous view's samples and denoising guides."
   if !p || !tree || inverse.len!=18 { return false }
   mut bool changed=geometry_changed || load64(p,40)!=tree
   for i in range(16) {
      def value=float(inverse[i+2])
      if value!=read_f(p,16+i) { changed=true }
   }
   if !changed { return false }
   if geometry_changed || load64(p,40)!=tree {
      lights.release(load64(p,288))
      sdf_proxy.release(_proxy(p))
      store64(p,read_f(p,47)>0.0 ? sdf_proxy.create(tree,16) : 0,368)
      store64(p,lights.create(tree,emitters),288)
   }
   store64(p,tree,40)
   for i in range(16) { write_f(p,16+i,float(inverse[i+2])) }
   write_f(p,10,0.0)
   write_f(p,33,0.0)
   budget.reset(_budget(p))
   radial.reset(_radial(p))
   guiding.reset(_guiding(p))
   queue.reset(_queue(p))
   radiance.reset(_radiance(p))
   write_f(p,42,0.0)
   memset(linear(p),0,(_has_filter(p) ? 72+filter.guide_stride : 36)*_count(p))
   true
}

fn _random(int seed) f64 {
   def x=(seed*1664525+1013904223)&0xffffffff
   def y=((x^(x>>16))*2246822519)&0xffffffff
   float((y^(y>>13))&0xffffff)/16777216.0
}

fn _encode(f64 value) int { int(255.0*sqrt(low(1.0,high(0.0,value)))+0.5) }

fn _ray_start(ptr p,ptr path,f64 u,f64 v) bool {
   def row=read_f(p,19)*u+read_f(p,23)*v+read_f(p,31)
   def end=row+read_f(p,27)*0.5
   if abs(row)<1e-15 || abs(end)<1e-15 { return false }
   def ax=read_f(p,16)*u+read_f(p,20)*v+read_f(p,28)
   def ay=read_f(p,17)*u+read_f(p,21)*v+read_f(p,29)
   def az=read_f(p,18)*u+read_f(p,22)*v+read_f(p,30)
   mut x,y,z=ax/row,ay/row,az/row
   mut dx,dy,dz=(ax+read_f(p,24)*0.5)/end-x,(ay+read_f(p,25)*0.5)/end-y,(az+read_f(p,26)*0.5)/end-z
   def length=high(1e-16,sqrt(dx*dx+dy*dy+dz*dz))
   dx/=length dy/=length dz/=length
   write_f(path,5,x) write_f(path,6,y) write_f(path,7,z)
   write_f(path,8,dx) write_f(path,9,dy) write_f(path,10,dz)
   write_f(path,14,1.0) write_f(path,15,1.0) write_f(path,16,1.0)
   true
}

fn _pixel(ptr p,ptr tree,int i,f64 u,f64 v,int seed,ptr out,ptr rgba,ptr guide,ptr pilot=0,ptr path=0) bool {
   def row=read_f(p,19)*u+read_f(p,23)*v+read_f(p,31)
   def end=row+read_f(p,27)*0.5
   if abs(row)<1e-15 || abs(end)<1e-15 { return false }
   def ax=read_f(p,16)*u+read_f(p,20)*v+read_f(p,28)
   def ay=read_f(p,17)*u+read_f(p,21)*v+read_f(p,29)
   def az=read_f(p,18)*u+read_f(p,22)*v+read_f(p,30)
   mut x,y,z=ax/row,ay/row,az/row
   mut dx,dy,dz=(ax+read_f(p,24)*0.5)/end-x,(ay+read_f(p,25)*0.5)/end-y,(az+read_f(p,26)*0.5)/end-z
   def length=high(1e-16,sqrt(dx*dx+dy*dy+dz*dz))
   dx/=length dy/=length dz/=length
   if path {
      if read_f(path,4)<0.0 { return false }
      x=read_f(path,5) y=read_f(path,6) z=read_f(path,7)
      dx=read_f(path,8) dy=read_f(path,9) dz=read_f(path,10)
   }
   def mode=int(read_f(p,13))
   def max_depth=int(read_f(p,14))
   mut r,g,b=0.0,0.0,0.0
   mut tr,tg,tb=1.0,1.0,1.0
   def ptr lamps=load64(p,288)
   def ptr training=_guiding(p)
   mut bool record_direction=false
   mut f64 learn_x=0.0 mut f64 learn_y=0.0 mut f64 learn_z=0.0 mut f64 direct_lum=0.0
   mut f64 previous_pdf=0.0
   mut int depth=0
   if path {
      depth=int(read_f(path,4))
      r=read_f(path,11) g=read_f(path,12) b=read_f(path,13)
      tr=read_f(path,14) tg=read_f(path,15) tb=read_f(path,16)
      previous_pdf=read_f(path,17) record_direction=read_f(path,18)>0.0
      learn_x=read_f(path,19) learn_y=read_f(path,20) learn_z=read_f(path,21) direct_lum=read_f(path,22)
   }
   while depth<=max_depth {
      if !rays.hit(p,tree,x,y,z,dx,dy,dz,1e12,false,35,_proxy(p)) {
         if mode==0 || (depth>0 && (mode==5 || mode==7)) {
            def light=0.15+0.32*high(0.0,dy)
            r+=light*tr*0.72 g+=light*tg*0.88 b+=light*tb
         }
         break
      }
      def distance=read_f(p,0)
      def nx,ny,nz=read_f(p,1),read_f(p,2),read_f(p,3)
      def owner=int(read_f(p,4))
      def color=owner&0xffffff
      if depth==0 && guide && read_f(out,4*i+3)==0.0 {
         def int pos=filter.guide_stride*i
         store32_f32(guide,distance,pos)
         store32_f32(guide,nx,pos+4)
         store32_f32(guide,ny,pos+8)
         store32_f32(guide,nz,pos+12)
         store32(guide,color,pos+16)
         write_f(guide+pos,3,x+distance*dx)
         write_f(guide+pos,4,y+distance*dy)
         write_f(guide+pos,5,z+distance*dz)
      }
      if depth==0 && training && pilot && guide {
         def ptr q=guide+i*filter.guide_stride
         def f64 d=load32_f32(q,0)
         def f64 ax=x+distance*dx-read_f(q,3) def f64 ay=y+distance*dy-read_f(q,4) def f64 az=z+distance*dz-read_f(q,5)
         record_direction=d>0.0 && int(load32(q,16))==color && abs(d-distance)<0.065*low(d,distance) && nx*load32_f32(q,4)+ny*load32_f32(q,8)+nz*load32_f32(q,12)>0.95 && abs(nx*ax+ny*ay+nz*az)<0.00001+0.03*sqrt(ax*ax+ay*ay+az*az)
      }
      def ar,ag,ab=float(color&255)/255.0,float((color>>8)&255)/255.0,float((color>>16)&255)/255.0
      if mode==1 { r=ar g=ag b=ab break }
      if mode==2 { r=0.5+nx*0.5 g=0.5+ny*0.5 b=0.5+nz*0.5 break }
      if mode==3 { r=1.0/(1.0+distance) g=r b=r break }
      ;; The BSDF-sampled hit competes with the light sampling technique
      ;; at the preceding vertex. Camera hits have no competing PDF.
      if lamps && (mode==0 || (mode==6 && depth==0) || ((mode==5 || mode==7) && depth>1)) {
         def hit=lights.find_face(lamps,int(read_f(p,35)))
         if hit>=0 {
            mut f64 balance=1.0
            if depth>0 {
               def pdf=lights.solid_pdf_at(lamps,hit,x,y,z,distance*distance,abs(nx*dx+ny*dy+nz*dz))
               balance=previous_pdf>0.0 ? previous_pdf/(previous_pdf+pdf) : 0.0
            }
            r+=tr*lights.emission(lamps,hit,0)*balance
            g+=tg*lights.emission(lamps,hit,1)*balance
            b+=tb*lights.emission(lamps,hit,2)*balance
         }
      }
      x+=distance*dx+nx*0.00001 y+=distance*dy+ny*0.00001 z+=distance*dz+nz*0.00001
      def ptr directional=depth==0 && !pilot && training && max_depth>0 ? guiding.cell_for(training,i,x-nx*0.00001,y-ny*0.00001,z-nz*0.00001,nx,ny,nz,distance,color) : 0
      if mode!=5 || depth>0 { tr*=ar tg*=ag tb*=ab }
      if mode==0 || mode==6 || depth>0 {
         mut f64 sx=read_f(p,48),sy=read_f(p,49),sz=read_f(p,50)
         def f64 disk=read_f(p,15)
         if disk>0.0 {
            ;; Uniform solid angle around the unit sun. Two independent
            ;; dimensions per bounce, identical for scalar and queued rays.
            def f64 c=1.0-disk*_random(seed+depth*71+11)
            def f64 a=6.283185307179586*_random(seed+depth*71+12)
            def f64 radius=sqrt(high(0.0,1.0-c*c)),u=radius*cos(a),v=radius*sin(a)
            sx=sx*c+read_f(p,51)*u+read_f(p,54)*v
            sy=sy*c+read_f(p,55)*v
            sz=sz*c+read_f(p,53)*u+read_f(p,56)*v
         }
         def sun=nx*sx+ny*sy+nz*sz
         if sun>0.0 && !rays.hit(p,tree,x,y,z,sx,sy,sz,1e12,true,-1,_proxy(p)) {
            r+=tr*sun*read_f(p,57) g+=tg*sun*read_f(p,58) b+=tb*sun*read_f(p,59)
         }
      }
      if lamps && (mode==0 || mode==6 || ((mode==5 || mode==7) && depth>0)) {
         def ptr scratch=p+296
         if lights.sample(lamps,tree,scratch,x,y,z,nx,ny,nz,_random(seed+depth*71+5),
            _random(seed+depth*71+6),_random(seed+depth*71+7),mode!=6 && depth<max_depth,true,directional,_proxy(p)) {
            r+=tr*read_f(scratch,0) g+=tg*read_f(scratch,1) b+=tb*read_f(scratch,2)
         }
      }
      if mode==6 || (depth==max_depth && mode!=4) { break }
      if directional {
         def ptr scratch=p+296
         previous_pdf=guiding.sample(directional,scratch,nx,ny,nz,_random(seed+8),_random(seed+9),_random(seed+10))
         dx=read_f(scratch,0) dy=read_f(scratch,1) dz=read_f(scratch,2)
         if previous_pdf<=0.0 { break }
         def f64 weight=high(0.0,nx*dx+ny*dy+nz*dz)/(3.141592653589793*previous_pdf)
         tr*=weight tg*=weight tb*=weight
      } else {
         ;; A uniform unit vector plus the surface normal yields a cosine lobe.
         def theta=6.283185307*_random(seed+depth*71+3)
         def h=2.0*_random(seed+depth*71+4)-1.0
         def radial=sqrt(high(0.0,1.0-h*h))
         dx=nx+cos(theta)*radial dy=ny+h dz=nz+sin(theta)*radial
         def norm=high(1e-12,sqrt(dx*dx+dy*dy+dz*dz))
         dx/=norm dy/=norm dz/=norm
         previous_pdf=high(0.0,nx*dx+ny*dy+nz*dz)/3.141592653589793
      }
      if depth==0 && record_direction {
         learn_x=dx learn_y=dy learn_z=dz direct_lum=r*0.2126+g*0.7152+b*0.0722
      }
      if mode==4 {
         r=rays.hit(p,tree,x,y,z,dx,dy,dz,1.0,true,-1,_proxy(p)) ? 0.0 : 1.0
         g=r b=r break
      }
      depth+=1
      if path && depth<=max_depth {
         write_f(path,4,float(depth))
         write_f(path,5,x) write_f(path,6,y) write_f(path,7,z)
         write_f(path,8,dx) write_f(path,9,dy) write_f(path,10,dz)
         write_f(path,11,r) write_f(path,12,g) write_f(path,13,b)
         write_f(path,14,tr) write_f(path,15,tg) write_f(path,16,tb)
         write_f(path,17,previous_pdf) write_f(path,18,record_direction ? 1.0 : 0.0)
         write_f(path,19,learn_x) write_f(path,20,learn_y) write_f(path,21,learn_z) write_f(path,22,direct_lum)
         return true
      }
   }
   def n=read_f(out,4*i+3)+1.0
   if record_direction { guiding.observe(training,i,int(n),learn_x,learn_y,learn_z,high(0.0,r*0.2126+g*0.7152+b*0.0722-direct_lum)) }
   if pilot || guide {
      def old=read_f(out,4*i)*0.2126+read_f(out,4*i+1)*0.7152+read_f(out,4*i+2)*0.0722
      def sample=r*0.2126+g*0.7152+b*0.0722
      if pilot { budget.observe(pilot,i,old,sample,int(n)) }
      if guide { filter.observe(guide,i,old,sample,int(n)) }
   }
   r=read_f(out,4*i)+(r-read_f(out,4*i))/n
   g=read_f(out,4*i+1)+(g-read_f(out,4*i+1))/n
   b=read_f(out,4*i+2)+(b-read_f(out,4*i+2))/n
   write_f(out,4*i,r) write_f(out,4*i+1,g) write_f(out,4*i+2,b) write_f(out,4*i+3,n)
   store8(rgba,_encode(r),4*i) store8(rgba,_encode(g),4*i+1)
   store8(rgba,_encode(b),4*i+2) store8(rgba,255,4*i+3)
   false
}

fn import_wave(ptr p,ptr data,int wave) bool {
   "Finish one uniform GPU sample. Preserve HDR export and the same edge-aware filter as CPU tiles."
   if !p || !data || _budget(p) || _sampled(p) || completed(p)!=wave*tiles(p) { return false }
   def ptr out=linear(p),rgba=_raw_pixels(p),guide=_has_filter(p) ? _guide(p) : 0
   for i in range(_count(p)) {
      def ptr src=data+64*i
      store32(rgba,load32(src,48),4*i)
      for j in range(3) { write_f(out,4*i+j,load32_f32(src,4*j)) }
      write_f(out,4*i+3,float(wave+1))
      if guide {
         def ptr q=guide+filter.guide_stride*i
         if !wave {
            store32_f32(q,load32_f32(src,28),0)
            memcpy(q+4,src+16,12)
            store32(q,int(load32_f32(src,44)),16)
            for j in range(3) { write_f(q,3+j,load32_f32(src,32+4*j)) }
         }
         write_f(q,6,load32_f32(src,12))
      }
   }
   write_f(p,10,float((wave+1)*tiles(p)))
   true
}

fn _filter_chunk(ptr p) bool {
   def ptr cache=_radiance(p)
   if cache && !radiance.ready(cache) {
      return radiance.step(cache,load64(p,40),load64(p,288),_guide(p),filter.guide_stride)
   }
   def ptr map=_radial(p)
   mut int built=int(read_f(p,42))
   if map && built<radial.cell_count(map) {
      def int end=built+4<radial.cell_count(map) ? built+4 : radial.cell_count(map)
      while built<end {
         _=radial.build_cell(map,load64(p,40),_guide(p),filter.guide_stride,built)
         built+=1
      }
      write_f(p,42,float(built))
      return true
   }
   def int w=int(read_f(p,6))
   def int h=int(read_f(p,7))
   def int count=w*h
   def ptr out=_filtered_linear(p)
   def ptr rgba=out+32*count
   mut int i=int(read_f(p,33))
   def int end=i+128<count ? i+128 : count
   while i<end {
      if cache {
         _=radiance.resolve(cache,linear(p),_guide(p),filter.guide_stride,out,i,int(read_f(p,13))==7)
      } else {
         filter.pixel(linear(p),_guide(p),out,w,h,i,3,map,load64(p,40))
      }
      store8(rgba,_encode(read_f(out,4*i)),4*i)
      store8(rgba,_encode(read_f(out,4*i+1)),4*i+1)
      store8(rgba,_encode(read_f(out,4*i+2)),4*i+2)
      store8(rgba,255,4*i+3)
      i+=1
   }
   write_f(p,33,float(i))
   true
}

fn next(ptr p) bool {
   if !p || finished(p) { return false }
   if filtering(p) { return _filter_chunk(p) }
   def n=completed(p)
   def w,h=int(read_f(p,6)),int(read_f(p,7))
   def size,cols=int(read_f(p,11)),int(read_f(p,12))
   def a=_budget(p)
   def pilot_steps=_pilot*tiles(p)
   def final=a && n>=pilot_steps
   def scheduled=final ? budget.tile_index(a,n-pilot_steps) : n%tiles(p)
   def id=tile(p,scheduled)
   def x0,y0=(id%cols)*size,int(id/cols)*size
   def tree=load64(p,40)
   def out,rgba=linear(p),_raw_pixels(p)
   def ptr guide=_has_filter(p) ? _guide(p) : 0
   def pass=final ? budget.pass_index(a,scheduled,n-pilot_steps)+_pilot : int(n/tiles(p))
   def pass_seed=pass*10000019
   def ptr queued=_queue(p)
   if queued { queue.begin_tile(queued) }
   mut y=y0
   while y<h && y<y0+size {
      mut x=x0
      while x<w && x<x0+size {
         def i=y*w+x
         if !final || pass-_pilot<budget.target(a,i) {
            def seed=pass_seed+i*719
            def u=(float(x)+_random(seed))*2.0/float(w)-1.0
            def v=1.0-(float(y)+_random(seed+1))*2.0/float(h)
            if queued {
               def ptr path=queue.push(queued,i,seed,u,v)
               if path {
                  if !_ray_start(p,path,u,v) { write_f(path,4,-1.0) }
               } else { _=_pixel(p,tree,i,u,v,seed,out,rgba,guide,final ? 0 : a) }
            } else { _=_pixel(p,tree,i,u,v,seed,out,rgba,guide,final ? 0 : a) }
         }
         x+=1
      }
      y+=1
   }
   if queued {
      while queue.active_count(queued)>0 {
         queue.sort(queued,tree)
         queue.begin_wave(queued)
         def int active=queue.active_count(queued)
         for rank in range(active) {
            def ptr path=queue.path_at(queued,rank)
            if _pixel(p,tree,int(read_f(path,0)),read_f(path,2),read_f(path,3),int(read_f(path,1)),out,rgba,guide,final ? 0 : a,path) {
               queue.keep(queued,rank)
            }
         }
         queue.end_wave(queued)
      }
   }
   write_f(p,10,float(n+1))
   if a && n+1==pilot_steps {
      _=budget.allocate(a,p+8*_header,w,h,size,cols,_pilot,int(read_f(p,8))-_pilot)
      if _guiding(p) { guiding.build(_guiding(p),guide,filter.guide_stride) }
      ;; Discard the pilot mean; final samples are independent of their budget.
      ;; Keep the pilot display until each tile receives its first final sample.
      memset(out,0,32*w*h)
      if guide { memset(guide,0,filter.guide_stride*w*h) }
   }
   true
}
