;; Progressive diffuse diagnostic renderer. One owned accumulator, a frozen
;; inverse camera matrix and a borrowed triangle tree. Scheduling cannot change
;; a pixel's random sequence. Each pixel has independent RGB and sample count.
module core.os.ui.render.framework.buckets(create,retarget,release,next,finished,tiles,completed,tile,pixels,linear,output_linear,filtering,filter_ready,show_filtered,filtered,orders,passes)
use core
use core.math (sqrt,cos,sin,floor)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.ui.render.framework.rays as rays
use core.os.ui.render.framework.denoise as filter

def list orders=["Spiral","Hilbert","Scanline"]
def list passes=["Beauty","Albedo","Normal","Depth","AO","GI","Direct","Indirect"]

fn tiles(ptr p) int { int(read_f(p,9)) }

fn completed(ptr p) int { int(read_f(p,10)) }

fn _sampled(ptr p) bool { completed(p)>=tiles(p)*int(read_f(p,8)) }

fn _count(ptr p) int { int(read_f(p,6))*int(read_f(p,7)) }

fn _has_filter(ptr p) bool { read_f(p,32)>0.0 }

fn filter_ready(ptr p) bool { _has_filter(p) && int(read_f(p,33))>=_count(p) }

fn filtering(ptr p) bool { _sampled(p) && _has_filter(p) && !filter_ready(p) }

fn finished(ptr p) bool { _sampled(p) && !filtering(p) }

fn linear(ptr p) ptr { p+8*(40+tiles(p)) }

fn _raw_pixels(ptr p) ptr { linear(p)+32*_count(p) }

fn _guide(ptr p) ptr { _raw_pixels(p)+4*_count(p) }

fn _filtered_linear(ptr p) ptr { _guide(p)+20*_count(p) }

fn filtered(ptr p) bool { filter_ready(p) && read_f(p,34)>0.0 }

fn show_filtered(ptr p,bool enabled) bool {
   if !filter_ready(p) || enabled==filtered(p) { return false }
   write_f(p,34,enabled ? 1.0 : 0.0)
   true
}

fn output_linear(ptr p) ptr { filtered(p) ? _filtered_linear(p) : linear(p) }

fn pixels(ptr p) ptr { filtered(p) ? _filtered_linear(p)+32*_count(p) : _raw_pixels(p) }

fn release(ptr p) { if p { free(p) } }

fn tile(ptr p,int k) int { k>=0 && k<tiles(p) ? int(read_f(p,40+k)) : -1 }

fn _schedule(ptr p,int w,int h,int order) {
   mut n=0
   if order==0 {
      mut x,y=int((w-1)/2),int((h-1)/2)
      mut dx,dy=1,0
      mut span,step,turn=1,0,0
      while n<w*h {
         if x>=0 && x<w && y>=0 && y<h { write_f(p,40+n,float(y*w+x)) n+=1 }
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
      if order==2 { write_f(p,40+n,float(n)) n+=1 continue }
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
      if x<w && y<h { write_f(p,40+n,float(y*w+x)) n+=1 }
      i+=1
   }
}

fn create(ptr tree,list inverse,int w,int h,int size,int order,int spp,int pass_id,int bounces=1,bool denoise=false) ptr {
   if !tree || inverse.len!=18 || w<1 || h<1 || w>8192 || h>8192 || w*h>16777216 ||
   size<4 || size>256 || order<0 || order>2 || spp<1 || spp>4096 || pass_id<0 || pass_id>=8 || bounces<0 || bounces>8 { return 0 }
   def cols=int((w+size-1)/size)
   def rows=int((h+size-1)/size)
   def enabled=denoise && (pass_id==0 || pass_id==4 || pass_id==5 || pass_id==6 || pass_id==7)
   if enabled && w*h>4194304 { return 0 }
   def bytes=8*(40+cols*rows)+(enabled ? 92 : 36)*w*h
   def p=malloc(bytes)
   if !p { return 0 }
   memset(p,0,bytes)
   store64(p,tree,40)
   write_f(p,6,float(w)) write_f(p,7,float(h)) write_f(p,8,float(spp))
   write_f(p,9,float(cols*rows)) write_f(p,11,float(size)) write_f(p,12,float(cols))
   write_f(p,13,float(pass_id)) write_f(p,14,float(bounces))
   if enabled { write_f(p,32,1.0) write_f(p,34,1.0) }
   mut i=0
   while i<16 { write_f(p,16+i,float(inverse[i+2])) i+=1 }
   _schedule(p,cols,rows,order)
   p
}

fn retarget(ptr p,ptr tree,list inverse,bool geometry_changed=false) bool {
   "Changes the source geometry or camera and clears the previous view's samples and denoising guides."
   if !p || !tree || inverse.len!=18 { return false }
   mut bool changed=geometry_changed || load64(p,40)!=tree
   for i in range(16) {
      def value=float(inverse[i+2])
      if value!=read_f(p,16+i) { changed=true }
   }
   if !changed { return false }
   store64(p,tree,40)
   for i in range(16) { write_f(p,16+i,float(inverse[i+2])) }
   write_f(p,10,0.0)
   write_f(p,33,0.0)
   memset(linear(p),0,(_has_filter(p) ? 92 : 36)*_count(p))
   true
}

fn _random(int seed) f64 {
   def x=(seed*1664525+1013904223)&0xffffffff
   def y=((x^(x>>16))*2246822519)&0xffffffff
   float((y^(y>>13))&0xffffff)/16777216.0
}

fn _encode(f64 value) int { int(255.0*sqrt(low(1.0,high(0.0,value)))+0.5) }

fn _pixel(ptr p,ptr tree,int i,f64 u,f64 v,int seed,ptr out,ptr rgba,ptr guide) {
   def row=read_f(p,19)*u+read_f(p,23)*v+read_f(p,31)
   def end=row+read_f(p,27)*0.5
   if abs(row)<1e-15 || abs(end)<1e-15 { return }
   def ax=read_f(p,16)*u+read_f(p,20)*v+read_f(p,28)
   def ay=read_f(p,17)*u+read_f(p,21)*v+read_f(p,29)
   def az=read_f(p,18)*u+read_f(p,22)*v+read_f(p,30)
   mut x,y,z=ax/row,ay/row,az/row
   mut dx,dy,dz=(ax+read_f(p,24)*0.5)/end-x,(ay+read_f(p,25)*0.5)/end-y,(az+read_f(p,26)*0.5)/end-z
   def length=high(1e-16,sqrt(dx*dx+dy*dy+dz*dz))
   dx/=length dy/=length dz/=length
   def mode=int(read_f(p,13))
   def max_depth=int(read_f(p,14))
   mut r,g,b=0.0,0.0,0.0
   mut tr,tg,tb=1.0,1.0,1.0
   mut depth=0
   while depth<=max_depth {
      if !rays.hit(p,tree,x,y,z,dx,dy,dz,1e12) {
         if mode==0 || (depth>0 && (mode==5 || mode==7)) {
            def light=0.15+0.32*high(0.0,dy)
            r+=light*tr*0.72 g+=light*tg*0.88 b+=light*tb
         }
         break
      }
      def distance=read_f(p,0)
      def nx,ny,nz=read_f(p,1),read_f(p,2),read_f(p,3)
      def color=int(read_f(p,4))
      if depth==0 && guide && read_f(out,4*i+3)==0.0 {
         def int pos=20*i
         store32_f32(guide,distance,pos)
         store32_f32(guide,nx,pos+4)
         store32_f32(guide,ny,pos+8)
         store32_f32(guide,nz,pos+12)
         store32(guide,color,pos+16)
      }
      def ar,ag,ab=float(color&255)/255.0,float((color>>8)&255)/255.0,float((color>>16)&255)/255.0
      if mode==1 { r=ar g=ag b=ab break }
      if mode==2 { r=0.5+nx*0.5 g=0.5+ny*0.5 b=0.5+nz*0.5 break }
      if mode==3 { r=1.0/(1.0+distance) g=r b=r break }
      x+=distance*dx+nx*0.00001 y+=distance*dy+ny*0.00001 z+=distance*dz+nz*0.00001
      if mode!=5 || depth>0 { tr*=ar tg*=ag tb*=ab }
      if mode==0 || mode==6 || depth>0 {
         def sun=nx*0.36+ny*0.80+nz*0.48
         if sun>0.0 && !rays.hit(p,tree,x,y,z,0.36,0.80,0.48,1e12,true) {
            r+=tr*sun g+=tg*sun*0.96 b+=tb*sun*0.88
         }
      }
      if mode==6 || (depth==max_depth && mode!=4) { break }
      ;; A uniform unit vector plus the surface normal yields a cosine lobe.
      def theta=6.283185307*_random(seed+depth*71+3)
      def h=2.0*_random(seed+depth*71+4)-1.0
      def radial=sqrt(high(0.0,1.0-h*h))
      dx=nx+cos(theta)*radial dy=ny+h dz=nz+sin(theta)*radial
      def norm=high(1e-12,sqrt(dx*dx+dy*dy+dz*dz))
      dx/=norm dy/=norm dz/=norm
      if mode==4 {
         r=rays.hit(p,tree,x,y,z,dx,dy,dz,1.0,true) ? 0.0 : 1.0
         g=r b=r break
      }
      depth+=1
   }
   def n=read_f(out,4*i+3)+1.0
   r=read_f(out,4*i)+(r-read_f(out,4*i))/n
   g=read_f(out,4*i+1)+(g-read_f(out,4*i+1))/n
   b=read_f(out,4*i+2)+(b-read_f(out,4*i+2))/n
   write_f(out,4*i,r) write_f(out,4*i+1,g) write_f(out,4*i+2,b) write_f(out,4*i+3,n)
   store8(rgba,_encode(r),4*i) store8(rgba,_encode(g),4*i+1)
   store8(rgba,_encode(b),4*i+2) store8(rgba,255,4*i+3)
}

fn _filter_chunk(ptr p) bool {
   def int w=int(read_f(p,6))
   def int h=int(read_f(p,7))
   def int count=w*h
   def ptr out=_filtered_linear(p)
   def ptr rgba=out+32*count
   mut int i=int(read_f(p,33))
   def int end=i+128<count ? i+128 : count
   while i<end {
      filter.pixel(linear(p),_guide(p),out,w,h,i)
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
   def id=tile(p,n%tiles(p))
   def x0,y0=(id%cols)*size,int(id/cols)*size
   def tree=load64(p,40)
   def out,rgba=linear(p),_raw_pixels(p)
   def ptr guide=_has_filter(p) ? _guide(p) : 0
   def pass_seed=int(n/tiles(p))*10000019
   mut y=y0
   while y<h && y<y0+size {
      mut x=x0
      while x<w && x<x0+size {
         def i=y*w+x
         def seed=pass_seed+i*719
         def u=(float(x)+_random(seed))*2.0/float(w)-1.0
         def v=1.0-(float(y)+_random(seed+1))*2.0/float(h)
         _pixel(p,tree,i,u,v,seed,out,rgba,guide)
         x+=1
      }
      y+=1
   }
   write_f(p,10,float(n+1))
   true
}
