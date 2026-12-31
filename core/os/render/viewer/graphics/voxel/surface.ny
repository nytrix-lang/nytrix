;; Surface voxels for authored triangle scenes. A sparse table holds packed
;; 10-bit coordinates and a material word. The horizon mesh merges runs of
;; coplanar faces with identical material, without an instance buffer.
module core.os.render.viewer.graphics.voxel.surface(bake,release,occupied,surface,radiance_surface,irradiance_atlas)
use core
use core.math (sqrt)
use core.math.physics.bvh as tri
use core.math.physics.bvh (low,high,read_f,write_f)
use core.tbuf (i64buf_load,i64buf_store)

fn occupied(ptr p) int { p ? i64buf_load(p,0) : 0 }

fn release(ptr p) { if p { free(p) } }

;; Empty grid cells at 0 and res+1 ensure neighbors never wrap around.
fn _slot(ptr p,int key) int {
   def mask=i64buf_load(p,1)
   mut hash=((key^(key>>13))*2654435761)&mask
   while true {
      def i=8+hash*2
      def at=i64buf_load(p,i)
      if at==0 || at==key { return i }
      hash=(hash+1)&mask
   }
   0
}

fn _insert(ptr p,int x,int y,int z,int color) bool {
   def key=x+(y<<10)+(z<<20)
   def i=_slot(p,key)
   if i64buf_load(p,i)==key { return true }
   def n=occupied(p)
   if n*4>i64buf_load(p,1)*3 { return false }
   i64buf_store(p,i,key)
   i64buf_store(p,i+1,color)
   i64buf_store(p,0,n+1)
   true
}

fn _sample(ptr p,ptr tree,int i) bool {
   def step=read_f(p,5)
   def x=read_f(tree,i)
   def y=read_f(tree,i+1)
   def z=read_f(tree,i+2)
   def ux,uy,uz=read_f(tree,i+3)-x,read_f(tree,i+4)-y,read_f(tree,i+5)-z
   def vx,vy,vz=read_f(tree,i+6)-x,read_f(tree,i+7)-y,read_f(tree,i+8)-z
   def span=high(abs(ux)+abs(vx),high(abs(uy)+abs(vy),abs(uz)+abs(vz)))
   def n=1+int(span/step*1.5)
   def owner=int(read_f(tree,i+12))
   def max_cell=read_f(p,6)-1.0
   mut a=0
   while a<=n {
      def u=float(a)/float(n)
      mut b=0
      while b<=n-a {
         def v=float(b)/float(n)
         def xx=(x+u*ux+v*vx-read_f(p,2))/step
         def yy=(y+u*uy+v*vy-read_f(p,3))/step
         def zz=(z+u*uz+v*vz-read_f(p,4))/step
         if !_insert(p,1+int(low(max_cell,high(0.0,xx))),1+int(low(max_cell,high(0.0,yy))),
            1+int(low(max_cell,high(0.0,zz))),owner) { return false }
         b+=1
      }
      a+=1
   }
   true
}

fn bake(ptr tree,int resolution) ptr {
   if !tree || tri.nodes(tree)<1 || resolution<2 || resolution>256 { return 0 }
   def root=tri.BVH_ROOT
   def extent=high(read_f(tree,root+3)-read_f(tree,root),high(read_f(tree,root+4)-read_f(tree,root+1),
         read_f(tree,root+5)-read_f(tree,root+2)))
   if !(extent>1e-10) { return 0 }
   mut slots=128
   while slots<16*resolution*resolution { slots*=2 }
   def bytes=64+16*slots
   def p=malloc(bytes)
   if !p { return 0 }
   memset(p,0,bytes)
   i64buf_store(p,1,slots-1)
   write_f(p,2,read_f(tree,root)) write_f(p,3,read_f(tree,root+1)) write_f(p,4,read_f(tree,root+2))
   write_f(p,5,extent/float(resolution)) write_f(p,6,float(resolution))
   mut i=0
   while i<tri.face_count(tree) {
      if !_sample(p,tree,tri.face(tree,i)) { release(p) return 0 }
      i+=1
   }
   p
}

fn _exposed(ptr p,int key,int offset,int color) bool {
   def i=_slot(p,key)
   i64buf_load(p,i)==key && i64buf_load(p,i+1)==color && i64buf_load(p,_slot(p,key+offset))==0
}

fn _span(ptr p,int key,int along,int offset,int color) int {
   if !_exposed(p,key,offset,color) || _exposed(p,key-along,offset,color) { return 0 }
   mut int n=1
   while _exposed(p,key+along*n,offset,color) { n+=1 }
   n
}

fn _quad(ptr tree,ptr p,int key,int axis,int side,int run,int rows,int color) {
   ;; Compute both corners from integer grid coordinates so adjacent
   ;; rectangles have identical endpoints after conversion to f32.
   def h=read_f(p,5)
   def ix=(key&1023)-1+(axis==0 ? side : 0)
   def iy=((key>>10)&1023)-1+(axis==1 ? side : 0)
   def iz=(key>>20)-1+(axis==2 ? side : 0)
   def x=read_f(p,2)+h*float(ix)
   def y=read_f(p,3)+h*float(iy)
   def z=read_f(p,4)+h*float(iz)
   def a=read_f(p,2)+h*float(ix+(axis==2 ? run : axis==1 ? rows : 0))
   def b=read_f(p,3)+h*float(iy+(axis==0 ? run : axis==2 ? rows : 0))
   def c=read_f(p,4)+h*float(iz+(axis==1 ? run : axis==0 ? rows : 0))
   def ux,uy,uz=axis==2 ? a : x,axis==0 ? b : y,axis==1 ? c : z
   def vx,vy,vz=axis==1 ? a : x,axis==2 ? b : y,axis==0 ? c : z
   if side==1 {
      _ = tri.add(tree,x,y,z,ux,uy,uz,a,b,c,color)
      _ = tri.add(tree,x,y,z,a,b,c,vx,vy,vz,color)
   } else {
      _ = tri.add(tree,x,y,z,a,b,c,ux,uy,uz,color)
      _ = tri.add(tree,x,y,z,vx,vy,vz,a,b,c,color)
   }
}

fn _emit(ptr p,ptr tree,bool merge,ptr light=0) int {
   def end=8+2*(i64buf_load(p,1)+1)
   mut i,faces=8,0
   while i<end {
      def key=i64buf_load(p,i)
      if key!=0 {
         def color=i64buf_load(p,i+1)
         mut face=0
         while face<6 {
            def axis=face>>1
            def side=face&1
            def offset=(1<<(10*axis))*(side==1 ? 1 : -1)
            def along=1<<(10*((axis+1)%3))
            if i64buf_load(p,_slot(p,key+offset))==0 {
               mut int run=1
               mut int rows=1
               if merge {
                  ;; A unique lower-left corner owns each rectangle, independent
                  ;; of sparse table iteration order. Never cross material seams,
                  ;; holes or partially covered rows. No dense grid or visit set.
                  def across=1<<(10*((axis+2)%3))
                  run=_span(p,key,along,offset,color)
                  if run>0 {
                     if _span(p,key-across,along,offset,color)==run { run=0 }
                     elif tree {
                        while _span(p,key+across*rows,along,offset,color)==run { rows+=1 }
                     }
                  }
               }
               if run>0 {
                  if tree { _quad(tree,p,key,axis,side,run,rows,light ? _radiance_color(light,i) : color) }
                  faces+=2
               }
            }
            face+=1
         }
      }
      i+=2
   }
   faces
}

fn surface(ptr p,bool merge) ptr {
   if !p || occupied(p)==0 { return 0 }
   def count=_emit(p,0,merge)
   if count>2000000 { return 0 }
   def tree=tri.create(count)
   if !tree { return 0 }
   _ = _emit(p,tree,merge)
   if !tri.build(tree,false) { tri.destroy(tree) return 0 }
   tree
}

;; Static diffuse irradiance preview. A sparse voxel stores one color, so
;; transport represents each cell isotropically. Each axis ray must cross
;; empty cells before exchanging energy with the first visible surface.
fn _axis_receiver(ptr p,int key,int axis,int side,int resolution,int distance) int {
   def int shift=axis*10
   def int coordinate=(key>>shift)&1023
   def int delta=side*(1<<shift)
   mut int n=1
   while n<=distance {
      def int sample=coordinate+side*n
      if sample<1 || sample>resolution { return 0 }
      def int at=_slot(p,key+delta*n)
      if i64buf_load(p,at)!=0 { return n==1 ? 0 : at }
      n+=1
   }
   0
}

fn _lit_from_above(ptr p,int key,int resolution) bool {
   mut int y=((key>>10)&1023)+1
   mut int above=key+1024
   while y<=resolution {
      if i64buf_load(p,_slot(p,above))!=0 { return false }
      y+=1
      above+=1024
   }
   true
}

fn _albedo(int color,int channel) f64 {
   def f64 encoded=float((color>>(channel*8))&255)/255.0
   encoded*encoded
}

fn _radiance(ptr p,int bounces,bool incoming_only=false) ptr {
   def int res=int(read_f(p,6))
   if res<2 || res>64 || bounces<0 || bounces>4 { return 0 }
   def int slots=i64buf_load(p,1)+1
   ;; Per slot: 6 neighbor indices, 3 direct values, and two RGB buffers.
   def ptr scratch=zalloc(60*slots)
   if !scratch { return 0 }
   def ptr direct=ptr_add(scratch,24*slots)
   mut ptr src=ptr_add(direct,12*slots)
   mut ptr dst=ptr_add(src,12*slots)
   mut int slot=0
   while slot<slots {
      def int at=8+2*slot
      def int key=i64buf_load(p,at)
      if key!=0 {
         def int color=i64buf_load(p,at+1)
         def f64 sun=_lit_from_above(p,key,res) ? 0.8 : 0.0
         mut int channel=0
         while channel<3 {
            def int offset=slot*12+4*channel
            def f64 strength=channel==0 ? sun : (channel==1 ? sun*0.94 : sun*0.83)
            def f64 flux=strength*_albedo(color,channel)
            store32_f32(direct,flux,offset)
            store32_f32(src,flux,offset)
            channel+=1
         }
         if bounces>0 {
            mut int side=0
            while side<6 {
               def int hit=_axis_receiver(p,key,side>>1,(side&1)==0 ? -1 : 1,res,12)
               store32(scratch,hit,slot*24+side*4)
               side+=1
            }
         }
      }
      slot+=1
   }
   if incoming_only && bounces==0 { memset(src,0,12*slots) }
   mut int bounce=0
   while bounce<bounces {
      slot=0
      def bool last=incoming_only && bounce==bounces-1
      while slot<slots {
         def int at=8+2*slot
         if i64buf_load(p,at)!=0 {
            def int color=i64buf_load(p,at+1)
            mut f64 r=0.0
            mut f64 g=0.0
            mut f64 b=0.0
            mut int side=0
            while side<6 {
               def int hit=load32(scratch,slot*24+side*4)
               if hit!=0 {
                  def int offset=((hit-8)/2)*12
                  r+=load32_f32(src,offset)
                  g+=load32_f32(src,offset+4)
                  b+=load32_f32(src,offset+8)
               }
               side+=1
            }
            ;; Six samples at 0.105 each keep transport below unit gain
            ;; even in a closed, perfectly reflecting cavity.
            def int offset=slot*12
            store32_f32(dst,last ? 0.105*r : load32_f32(direct,offset)+0.105*_albedo(color,0)*r,offset)
            store32_f32(dst,last ? 0.105*g : load32_f32(direct,offset+4)+0.105*_albedo(color,1)*g,offset+4)
            store32_f32(dst,last ? 0.105*b : load32_f32(direct,offset+8)+0.105*_albedo(color,2)*b,offset+8)
         }
         slot+=1
      }
      def ptr prior=src
      src=dst
      dst=prior
      bounce+=1
   }
   ;; Move the selected RGB buffer into the beginning of the same allocation.
   memcpy(scratch,src,12*slots)
   scratch
}

fn _radiance_color(ptr radiance,int at) int {
   def int offset=((at-8)/2)*12
   def int r=int(255.0*sqrt(low(1.0,load32_f32(radiance,offset)))+0.5)
   def int g=int(255.0*sqrt(low(1.0,load32_f32(radiance,offset+4)))+0.5)
   def int b=int(255.0*sqrt(low(1.0,load32_f32(radiance,offset+8)))+0.5)
   r|(g<<8)|(b<<16)
}

fn radiance_surface(ptr grid,int bounces=2) ptr {
   "Build an unlit display mesh from the static, multi-bounce voxel cache without changing the source grid."
   if !grid || occupied(grid)==0 { return 0 }
   def ptr light=_radiance(grid,bounces)
   if !light { return 0 }
   defer { free(light) }
   def int count=_emit(grid,0,false)
   if count>2000000 { return 0 }
   def ptr tree=tri.create(count)
   if !tree { return 0 }
   _=_emit(grid,tree,false,light)
   if !tri.build(tree,false) { tri.destroy(tree) return 0 }
   tree
}

fn irradiance_atlas(ptr grid,int bounces=2,bool incoming_only=true) ptr {
   "Pack occupied cells into an owned atlas. Header: 4 i32 dimensions, f64 spacing and XYZ origin, followed by RGBA8 pixels."
   if !grid || occupied(grid)==0 { return 0 }
   def ptr light=_radiance(grid,bounces,incoming_only)
   if !light { return 0 }
   defer { free(light) }
   def int res=int(read_f(grid,6))
   ;; At most 512×512 under the supported 64-cell limit.
   mut int tiles=1
   while tiles*tiles<res { tiles+=1 }
   def int width=tiles*res
   def int height=((res+tiles-1)/tiles)*res
   def ptr atlas=zalloc(48+width*height*4)
   if !atlas { return 0 }
   store32(atlas,width,0) store32(atlas,height,4)
   store32(atlas,res,8) store32(atlas,tiles,12)
   store64_f64(atlas,read_f(grid,5),16)
   store64_f64(atlas,read_f(grid,2),24)
   store64_f64(atlas,read_f(grid,3),32)
   store64_f64(atlas,read_f(grid,4),40)
   def ptr pixels=ptr_add(atlas,48)
   def int end=8+2*(i64buf_load(grid,1)+1)
   mut int cell=8
   while cell<end {
      def int key=i64buf_load(grid,cell)
      if key!=0 {
         def int x=(key&1023)-1
         def int y=((key>>10)&1023)-1
         def int z=(key>>20)-1
         def int px=x+(z%tiles)*res
         def int py=y+int(z/tiles)*res
         ;; Square-root encoding preserves precision near black. Alpha marks occupancy.
         store32(pixels,_radiance_color(light,cell)|0xff000000,4*(px+py*width))
      }
      cell+=2
   }
   atlas
}
