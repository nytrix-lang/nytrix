;; Authored-space voxel ray grid. One byte per cell indexes a 255-color
;; palette (zero means empty); three packed occupancy levels skip empty
;; 8^3, 4^3 and 2^3 blocks. Dynamic bounding boxes rasterize into a second
;; layer and coarse candidate bitsets; exact OBB intersections refine them.
;; All ray queries and grid rebuilds reuse the same owned raw arena.
module core.os.render.viewer.graphics.voxel.rays(create,release,reset,reset_dynamic,seal_static,put_static,put_triangles,put_dynamic,trace,point,body_color,palette_count,palette_color,full_index,coarse_occupied,hit_body,hit_color,hit_time,hit_start,rays,skipped,steps,box_tests,raster_starts,pack_atlas,resolution,static_count,same_lattice,raster_cpu,raster_export,raster_import,raster_bytes,raster_gpu,dynamic_count)
use core
use core.math (floor)
use core.math.physics.convex as convex
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.bvh as tri

def int HEAD=28
def int RECORD=23
def int PALETTE_BYTES=1024
def int INF=1000000000

fn _n(ptr p,int k) int { int(read_f(p,k)) }

fn _cube(int n) int { n*n*n }

fn _dim(int res,int scale) int { int((res+scale-1)/scale) }

fn _mask_bytes(int res,int scale) int { int((_cube(_dim(res,scale))+7)/8) }

fn _align4(int n) int { (n+3)& ~3 }

fn _palette(ptr p) ptr { p+8*HEAD }

fn _records(ptr p) ptr { _palette(p)+PALETTE_BYTES }

fn _record(ptr p,int i) ptr { _records(p)+8*RECORD*i }

fn _static(ptr p) ptr { _records(p)+8*RECORD*_n(p,1) }

fn _dynamic(ptr p) ptr { _static(p)+_cube(_n(p,0)) }

fn _mask(ptr p,int scale) ptr {
   def res=_n(p,0)
   def start=_dynamic(p)+_cube(res)
   if scale==2 { return start }
   if scale==4 { return start+_mask_bytes(res,2) }
   start+_mask_bytes(res,2)+_mask_bytes(res,4)
}

fn _stride(ptr p) int { int((_n(p,1)+7)/8) }

fn _mask_total(int res) int { _mask_bytes(res,2)+_mask_bytes(res,4)+_mask_bytes(res,8) }

fn _static_masks(ptr p) ptr { _mask(p,8)+_mask_bytes(_n(p,0),8) }

fn _candidates(ptr p) ptr { _static_masks(p)+_mask_total(_n(p,0)) }

fn _visited(ptr p) ptr { _candidates(p)+_cube(_dim(_n(p,0),4))*_stride(p) }

fn _offset(int x,int y,int z,int dim) int { x+dim*(y+dim*z) }

fn _bit(ptr p,int i) bool { (load8(p,i>>3)&(1<<(i&7)))!=0 }

fn _set(ptr p,int i) { def at=i>>3 store8(p,load8(p,at)|(1<<(i&7)),at) }

fn _inside_grid(int res,int x,int y,int z) bool { x>=0 && y>=0 && z>=0 && x<res && y<res && z<res }

fn _finite(f64 x) bool { x>= -1e24 && x<=1e24 }

fn create(int res,int dynamic_capacity=0) ptr {
   if res<2 || res>64 || dynamic_capacity<0 || dynamic_capacity>512 { return 0 }
   def stride=int((dynamic_capacity+7)/8)
   def bytes=8*HEAD+PALETTE_BYTES+8*RECORD*dynamic_capacity+2*_cube(res)+
   2*_mask_total(res)+_cube(_dim(res,4))*stride+stride
   def ptr p=malloc(bytes)
   if !p { return 0 }
   memset(p,0,bytes)
   write_f(p,0,float(res)) write_f(p,1,float(dynamic_capacity)) write_f(p,16,float(bytes))
   p
}

fn release(ptr p) { if p { free(p) } }

fn reset(ptr p,f64 ox,f64 oy,f64 oz,f64 spacing) bool {
   if !p || !_finite(ox) || !_finite(oy) || !_finite(oz) || !(spacing>=1e-12 && spacing<=1e24) { return false }
   memset(_palette(p),0,_n(p,16)-8*HEAD)
   write_f(p,2,0.0) write_f(p,3,0.0)
   write_f(p,4,ox) write_f(p,5,oy) write_f(p,6,oz) write_f(p,7,spacing)
   memset(p+8*8,0,8*8)
   memset(p+8*23,0,8*5)
   true
}

fn resolution(ptr p) int { p ? _n(p,0) : 0 }

fn static_count(ptr p) int { p ? _n(p,23) : 0 }

fn dynamic_count(ptr p) int { p ? _n(p,2) : 0 }

fn raster_gpu(ptr p) bool { p && _n(p,25)==1 }

fn same_lattice(ptr p,f64 ox,f64 oy,f64 oz,f64 spacing) bool {
   p && read_f(p,4)==ox && read_f(p,5)==oy && read_f(p,6)==oz && read_f(p,7)==spacing
}

fn seal_static(ptr p) {
   ;; Keep the static palette prefix and occupancy while replacing dynamic
   ;; boxes in the same authored coordinate system.
   memcpy(_static_masks(p),_mask(p,2),_mask_total(resolution(p)))
   write_f(p,24,float(palette_count(p)))
}

fn reset_dynamic(ptr p) bool {
   if !p || read_f(p,7)<=0.0 { return false }
   def res=resolution(p)
   write_f(p,2,0.0) write_f(p,3,read_f(p,24))
   memset(p+8*8,0,8*8)
   write_f(p,25,0.0) write_f(p,26,0.0) write_f(p,27,-1.0)
   memset(_dynamic(p),0,_cube(res))
   memcpy(_mask(p,2),_static_masks(p),_mask_total(res))
   memset(_candidates(p),0,_cube(_dim(res,4))*_stride(p)+_stride(p))
   true
}

fn palette_count(ptr p) int { _n(p,3) }

fn palette_color(ptr p,int index) int { index>0 && index<=palette_count(p) ? int(load32(_palette(p),4*index)) : 0 }
mut dict _palette_index_cache = 0

fn _palette_index(ptr p,int color) int {
   def rgb=color&0xffffff
   def n=palette_count(p)
   if !is_dict(_palette_index_cache) { _palette_index_cache = dict(64) }
   def cached = int(_palette_index_cache.get(rgb, 0))
   if cached > 0 && cached <= n && (palette_color(p,cached)&0xffffff)==rgb { return cached }
   mut i=1
   mut best=1
   mut error=200000
   while i<=n {
      def c=palette_color(p,i)&0xffffff
      if c==rgb { _palette_index_cache[rgb]=i return i }
      ;; For more than 255 unique materials use the nearest palette color.
      ;; Index zero always remains empty, even when the material is black.
      if n==255 {
         def dr=(c&255)-(rgb&255)
         def dg=((c>>8)&255)-((rgb>>8)&255)
         def db=((c>>16)&255)-((rgb>>16)&255)
         def d=dr*dr+dg*dg+db*db
         if d<error { error=d best=i }
      }
      i+=1
   }
   if n==255 { _palette_index_cache[rgb]=best return best }
   store32(_palette(p),rgb|0xff000000,4*(n+1))
   write_f(p,3,float(n+1))
   _palette_index_cache[rgb]=n+1
   n+1
}

fn _occupy(ptr p,int x,int y,int z) {
   def res=_n(p,0)
   mut scale=2
   while scale<=8 {
      _set(_mask(p,scale),_offset(int(x/scale),int(y/scale),int(z/scale),_dim(res,scale)))
      scale*=2
   }
}

fn coarse_occupied(ptr p,int scale,int x,int y,int z) bool {
   if !p || (scale!=2 && scale!=4 && scale!=8) || !_inside_grid(_n(p,0),x,y,z) { return false }
   _bit(_mask(p,scale),_offset(int(x/scale),int(y/scale),int(z/scale),_dim(_n(p,0),scale)))
}

fn full_index(ptr p,int x,int y,int z,bool dynamic=false) int {
   if !p || !_inside_grid(_n(p,0),x,y,z) { return 0 }
   def i=_offset(x,y,z,_n(p,0))
   dynamic ? load8(_dynamic(p),i) : load8(_static(p),i)
}

fn put_static(ptr p,int x,int y,int z,int color) bool {
   if !p || !_inside_grid(_n(p,0),x,y,z) || read_f(p,7)<=0.0 { return false }
   def at=_offset(x,y,z,_n(p,0))
   if load8(_static(p),at)==0 { write_f(p,23,read_f(p,23)+1.0) }
   store8(_static(p),_palette_index(p,color),at)
   _occupy(p,x,y,z)
   true
}

fn _separated(f64 ax,f64 ay,f64 az,f64 ux,f64 uy,f64 uz,f64 vx,f64 vy,f64 vz,
   f64 wx,f64 wy,f64 wz) bool {
   def a=ax*ux+ay*uy+az*uz
   def b=ax*vx+ay*vy+az*vz
   def c=ax*wx+ay*wy+az*wz
   def radius=0.50000001*(abs(ax)+abs(ay)+abs(az))
   low(a,low(b,c))>radius || high(a,high(b,c))< -radius
}

fn _triangle_cell(ptr t,int k,f64 x,f64 y,f64 z,f64 inv) bool {
   ;; Triangle/cube separating axes: three box axes are already checked by
   ;; the raster bounds, then the triangle normal and nine edge cross axes.
   def ax=(read_f(t,k)-x)*inv, ay=(read_f(t,k+1)-y)*inv, az=(read_f(t,k+2)-z)*inv
   def bx=(read_f(t,k+3)-x)*inv, by=(read_f(t,k+4)-y)*inv, bz=(read_f(t,k+5)-z)*inv
   def cx=(read_f(t,k+6)-x)*inv, cy=(read_f(t,k+7)-y)*inv, cz=(read_f(t,k+8)-z)*inv
   if _separated(read_f(t,k+9),read_f(t,k+10),read_f(t,k+11),ax,ay,az,bx,by,bz,cx,cy,cz) { return false }
   mut edge=0
   while edge<3 {
      def u=edge==0 ? bx-ax : edge==1 ? cx-bx : ax-cx
      def v=edge==0 ? by-ay : edge==1 ? cy-by : ay-cy
      def w=edge==0 ? bz-az : edge==1 ? cz-bz : az-cz
      if _separated(0.0,w,-v,ax,ay,az,bx,by,bz,cx,cy,cz) ||
      _separated(-w,0.0,u,ax,ay,az,bx,by,bz,cx,cy,cz) ||
      _separated(v,-u,0.0,ax,ay,az,bx,by,bz,cx,cy,cz) { return false }
      edge+=1
   }
   true
}

fn put_triangles(ptr p,ptr tree) bool {
   "Conservative authored triangle surface rasterization into the shared byte grid."
   if !p || !tree || tri.nodes(tree)<1 || read_f(p,7)<=0.0 { return false }
   def res=resolution(p)
   def spacing=read_f(p,7)
   def inv=1.0/spacing
   def ox=read_f(p,4),oy=read_f(p,5),oz=read_f(p,6)
   mut i=0
   while i<tri.face_count(tree) {
      def k=tri.face(tree,i)
      mut axis=0
      while axis<3 {
         def a=read_f(tree,k+axis)
         def b=read_f(tree,k+3+axis)
         def c=read_f(tree,k+6+axis)
         def o=read_f(p,4+axis)
         write_f(p,17+axis,high(0.0,float(floor((low(a,low(b,c))-o)*inv-1e-8))))
         write_f(p,20+axis,low(float(res-1),float(floor((high(a,high(b,c))-o)*inv+1e-8))))
         axis+=1
      }
      mut z=_n(p,19)
      while z<=_n(p,22) {
         mut y=_n(p,18)
         while y<=_n(p,21) {
            mut x=_n(p,17)
            while x<=_n(p,20) {
               if full_index(p,x,y,z)==0 && _triangle_cell(tree,k,ox+(float(x)+0.5)*spacing,
                  oy+(float(y)+0.5)*spacing,oz+(float(z)+0.5)*spacing,inv) {
                  _=put_static(p,x,y,z,int(read_f(tree,k+12)))
               }
               x+=1
            }
            y+=1
         }
         z+=1
      }
      i+=1
   }
   true
}

fn body_color(ptr p,int i) int {
   i>=0 && i<_n(p,2) ? palette_color(p,_n(_record(p,i),16)) : 0
}

fn put_dynamic(ptr p,ptr world,int row,int color,bool raster=true) bool {
   "Conservatively rasterize an oriented physics box into the full-res layer. Candidate lists retain each exact box, including overlapping materials."
   if !p || !world || row<=0 || _n(p,2)>=_n(p,1) || read_f(p,7)<=0.0 { return false }
   def i=_n(p,2)
   def r=_record(p,i)
   def spacing=read_f(p,7)
   mut k=0
   while k<3 {
      def center=(read_f(world,row+k)-read_f(p,4+k))/spacing
      def extent=read_f(world,row+7+k)/spacing
      if !_finite(center) || !(extent>0.0 && extent<1e24) { return false }
      write_f(r,k,center) write_f(r,k+3,extent)
      convex.rotate(world,row,r,6+3*k,k==0 ? 1.0 : 0.0,k==1 ? 1.0 : 0.0,k==2 ? 1.0 : 0.0)
      k+=1
   }
   def res=_n(p,0)
   ;; Project actual half axes to the conservative raster bounds. A tiny
   ;; grid-space pad includes exact boundary/tie crossings.
   k=0
   while k<3 {
      def h=abs(read_f(r,6+k))*read_f(r,3)+abs(read_f(r,9+k))*read_f(r,4)+abs(read_f(r,12+k))*read_f(r,5)
      def lo=read_f(r,k)-h
      def hi=read_f(r,k)+h
      if !(lo>= -1e-7 && hi<=float(res)+1e-7) { return false }
      write_f(p,17+k,float(int(high(0.0,float(floor(lo-1e-7))))))
      write_f(p,20+k,float(int(low(float(res-1),float(floor(hi+1e-7))))))
      write_f(r,17+k,read_f(p,17+k)) write_f(r,20+k,read_f(p,20+k))
      k+=1
   }
   def index=_palette_index(p,color)
   write_f(r,15,float(row)) write_f(r,16,float(index))
   write_f(p,2,float(i+1))
   if raster { _raster_box(p,i) }
   true
}

fn _raster_box(ptr p,int i) {
   def r=_record(p,i)
   def index=_n(r,16)
   def res=resolution(p)
   mut z=_n(r,19)
   while z<=_n(r,22) {
      mut y=_n(r,18)
      while y<=_n(r,21) {
         mut x=_n(r,17)
         while x<=_n(r,20) {
            store8(_dynamic(p),index,_offset(x,y,z,res))
            _occupy(p,x,y,z)
            x+=1
         }
         y+=1
      }
      z+=1
   }
   def dim=_dim(res,4)
   z=int(_n(r,19)/4)
   while z<=int(_n(r,22)/4) {
      mut y=int(_n(r,18)/4)
      while y<=int(_n(r,21)/4) {
         mut x=int(_n(r,17)/4)
         while x<=int(_n(r,20)/4) {
            _set(_candidates(p)+_stride(p)*_offset(x,y,z,dim),i)
            x+=1
         }
         y+=1
      }
      z+=1
   }
}

fn raster_cpu(ptr p) {
   write_f(p,25,0.0)
   mut i=0
   while i<dynamic_count(p) { _raster_box(p,i) i+=1 }
}

fn _words(ptr p) int { int((_n(p,1)+31)/32) }

fn _gpu_fine(ptr p) int { 16+32*_n(p,1) }

fn _gpu_packed(ptr p) int { _gpu_fine(p)+4*_cube(resolution(p)) }

fn _gpu_masks(ptr p) int { _gpu_packed(p)+_align4(_cube(resolution(p))) }

fn _gpu_candidates(ptr p) int {
   def r=resolution(p)
   _gpu_masks(p)+_align4(_mask_bytes(r,2))+_align4(_mask_bytes(r,4))+_align4(_mask_bytes(r,8))
}

fn raster_bytes(ptr p) int { _gpu_candidates(p)+4*_words(p)*_cube(_dim(resolution(p),4)) }

fn raster_export(ptr p,ptr output) {
   ;; The GPU receives integer conservative bounds, avoiding differing
   ;; floating-point rounding at exact cell boundaries on the two backends.
   memset(output,0,raster_bytes(p))
   store32(output,resolution(p),0) store32(output,dynamic_count(p),4)
   store32(output,_n(p,1),8) store32(output,_words(p),12)
   mut i=0
   while i<dynamic_count(p) {
      def r=_record(p,i)
      mut j=0
      while j<6 {
         store32(output,_n(r,17+j),16+32*i+4*j)
         j+=1
      }
      store32(output,_n(r,16),16+32*i+24)
      i+=1
   }
}

fn raster_import(ptr p,ptr input) bool {
   if !p || !input || int(load32(input,0))!=resolution(p) ||
   int(load32(input,4))!=dynamic_count(p) || int(load32(input,8))!=_n(p,1) ||
   int(load32(input,12))!=_words(p) || int(load32(input,44))!=0x56525832 { return false }
   def res=resolution(p)
   memcpy(_dynamic(p),input+_gpu_packed(p),_cube(res))
   mut i=0
   mut scale=2
   mut offset=_gpu_masks(p)
   while scale<=8 {
      def bytes=_mask_bytes(res,scale)
      def mask=_mask(p,scale)
      i=0
      while i<bytes {
         store8(mask,load8(mask,i)|load8(input,offset+i),i)
         i+=1
      }
      offset+=_align4(bytes)
      scale*=2
   }
   def stride=_stride(p)
   def src=input+_gpu_candidates(p)
   def dst=_candidates(p)
   i=0
   while i<_cube(_dim(res,4)) {
      memcpy(dst+stride*i,src+4*_words(p)*i,stride)
      i+=1
   }
   write_f(p,25,1.0)
   true
}

fn hit_body(ptr p) int { _n(p,12) }

fn hit_time(ptr p) f64 { read_f(p,13) }

fn hit_start(ptr p) f64 { read_f(p,27) }

fn hit_color(ptr p) int { palette_color(p,_n(p,14)) }

fn rays(ptr p) int { _n(p,8) }

fn steps(ptr p) int { _n(p,9) }

fn skipped(ptr p) int { _n(p,10) }

fn box_tests(ptr p) int { _n(p,11) }

fn raster_starts(ptr p) int { _n(p,26) }

fn _count(ptr p,int slot) { write_f(p,slot,read_f(p,slot)+1.0) }

fn _box_hit(ptr r,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 near,f64 far) f64 {
   def u=x-read_f(r,0)
   def v=y-read_f(r,1)
   def t=z-read_f(r,2)
   mut lo,hi=near,far
   mut k=0
   while k<3 {
      def a=read_f(r,6+3*k)
      def b=read_f(r,7+3*k)
      def c=read_f(r,8+3*k)
      def o=u*a+v*b+t*c
      def d=dx*a+dy*b+dz*c
      def h=read_f(r,3+k)
      if abs(d)<1e-15 {
         if o< -h || o>h { return -1.0 }
      } else {
         def p=(-h-o)/d
         def q=(h-o)/d
         lo=high(lo,low(p,q)) hi=low(hi,high(p,q))
      }
      if hi<=lo { return -1.0 }
      k+=1
   }
   lo
}

fn _raster_entry(ptr r,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 near,f64 far) f64 {
   ;; A coarse candidate can be encountered before its own fine AABB.
   ;; Intersect the actual rasterized integer extent first. This yields a
   ;; conservative per-ray start for that box rather than the eye or the
   ;; enclosing scene grid. Exact OBB refinement starts at this point.
   mut lo,hi=near,far
   mut k=0
   while k<3 {
      def o=k==0 ? x : k==1 ? y : z
      def d=k==0 ? dx : k==1 ? dy : dz
      def a=read_f(r,17+k)
      def b=read_f(r,20+k)+1.0
      if abs(d)<1e-15 {
         if o<a || o>b { return -1.0 }
      } else {
         def u=(a-o)/d
         def v=(b-o)/d
         lo=high(lo,low(u,v)) hi=low(hi,high(u,v))
      }
      if hi<=lo { return -1.0 }
      k+=1
   }
   lo
}

fn _cell(f64 o,f64 d,f64 t,int res) int {
   def v=o+d*t
   ;; Typed floor: core.math.floor takes `number`, and boxing the f64 cost
   ;; one allocation on the first traced ray of each process.
   mut i=int(v)
   if float(i)>v { i-=1 }
   if d<0.0 && v-float(i)<1e-9 { i-=1 }
   elif d>0.0 && float(i+1)-v<1e-9 { i+=1 }
   int(low(float(res-1),high(0.0,float(i))))
}

fn _next(f64 o,f64 d,int cell,int scale) f64 {
   if abs(d)<1e-15 { return 1e30 }
   def lower=int(cell/scale)*scale
   if d>0.0 { return (float(lower+scale)-o)/d }
   (float(lower)-o)/d
}

fn trace(ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,int ignore_a=0,int ignore_b=0,f64 near=0.0,f64 far=1.0) int {
   "Return the nearest material palette index on a world-space segment. Clip to raster bounds, skip empty blocks and refine dynamic candidates exactly. Endpoint body ids can be excluded."
   if !p || !(near>=0.0 && far>near && far<=1.0) || read_f(p,7)<=0.0 { return 0 }
   _count(p,8)
   write_f(p,12,0.0) write_f(p,13,-1.0) write_f(p,14,0.0)
   write_f(p,27,-1.0)
   def scale=1.0/read_f(p,7)
   def ox=(x-read_f(p,4))*scale
   def oy=(y-read_f(p,5))*scale
   def oz=(z-read_f(p,6))*scale
   def vx=dx*scale
   def vy=dy*scale
   def vz=dz*scale
   if !_finite(ox) || !_finite(oy) || !_finite(oz) || !_finite(vx) || !_finite(vy) || !_finite(vz) ||
   vx*vx+vy*vy+vz*vz<1e-24 { return 0 }
   def res=_n(p,0)
   mut enter,exit=near,far
   mut k=0
   while k<3 {
      def o=k==0 ? ox : k==1 ? oy : oz
      def d=k==0 ? vx : k==1 ? vy : vz
      if abs(d)<1e-15 {
         if o<0.0 || o>=float(res) { return 0 }
      } else {
         def a= -o/d
         def b=(float(res)-o)/d
         enter=high(enter,low(a,b)) exit=low(exit,high(a,b))
      }
      k+=1
   }
   if exit<=enter { return 0 }
   def stride=_stride(p)
   def visited=_visited(p)
   if stride>0 { memset(visited,0,stride) }
   mut t=enter
   mut best=exit
   mut hit=0
   mut body=0
   mut start=-1.0
   mut iteration=0
   while t<exit && t<best && iteration<3*res+8 {
      def ix=_cell(ox,vx,t,res)
      def iy=_cell(oy,vy,t,res)
      def iz=_cell(oz,vz,t,res)
      mut block=1
      if !coarse_occupied(p,8,ix,iy,iz) { block=8 }
      elif !coarse_occupied(p,4,ix,iy,iz) { block=4 }
      elif !coarse_occupied(p,2,ix,iy,iz) { block=2 }
      if block>1 { _count(p,10) }
      else {
         _count(p,9)
         def index=full_index(p,ix,iy,iz)
         if index>0 { best=t hit=index body=0 start=-1.0 break }
         if full_index(p,ix,iy,iz,true)>0 {
            def candidates=_candidates(p)+stride*_offset(ix>>2,iy>>2,iz>>2,_dim(res,4))
            mut b=0
            while b<stride {
               def bits=load8(candidates,b)&(~load8(visited,b)&255)
               if bits!=0 {
                  store8(visited,load8(visited,b)|bits,b)
                  mut bit=0
                  while bit<8 {
                     if (bits&(1<<bit))!=0 {
                        def r=_record(p,b*8+bit)
                        def id=_n(r,15)
                        if id!=ignore_a && id!=ignore_b {
                           def entry=_raster_entry(r,ox,oy,oz,vx,vy,vz,t,best)
                           if entry>=t {
                              _count(p,26)
                              _count(p,11)
                              def local=_box_hit(r,ox+vx*entry,oy+vy*entry,oz+vz*entry,
                                 vx,vy,vz,0.0,best-entry)
                              def h=entry+local
                              if local>=0.0 && h<best { best=h hit=_n(r,16) body=id start=entry }
                           }
                        }
                     }
                     bit+=1
                  }
               }
               b+=1
            }
         }
      }
      def next=low(_next(ox,vx,ix,block),low(_next(oy,vy,iy,block),_next(oz,vz,iz,block)))
      if next<=t { t+=1e-10 } else { t=next }
      iteration+=1
   }
   if hit>0 {
      write_f(p,12,float(body)) write_f(p,13,best) write_f(p,14,float(hit))
      write_f(p,27,start)
   }
   hit
}

fn point(ptr p,f64 x,f64 y,f64 z) int {
   "Exact solid/material guide at a receiver point. Conservative dynamic raster cells alone do not classify points as solid."
   if !p || read_f(p,7)<=0.0 { return 0 }
   def scale=1.0/read_f(p,7)
   def ox=(x-read_f(p,4))*scale
   def oy=(y-read_f(p,5))*scale
   def oz=(z-read_f(p,6))*scale
   def res=_n(p,0)
   if !(ox>=0.0 && oy>=0.0 && oz>=0.0 && ox<float(res) && oy<float(res) && oz<float(res)) { return 0 }
   def ix=int(ox)
   def iy=int(oy)
   def iz=int(oz)
   def index=full_index(p,ix,iy,iz)
   if index>0 { return index }
   if full_index(p,ix,iy,iz,true)==0 { return 0 }
   def stride=_stride(p)
   def candidates=_candidates(p)+stride*_offset(ix>>2,iy>>2,iz>>2,_dim(res,4))
   mut b=0
   while b<stride {
      def bits=load8(candidates,b)
      if bits!=0 {
         mut bit=0
         while bit<8 {
            if (bits&(1<<bit))!=0 {
               def r=_record(p,b*8+bit)
               if _box_hit(r,ox,oy,oz,0.0,0.0,0.0,0.0,1.0)>=0.0 { return _n(r,16) }
            }
            bit+=1
         }
      }
      b+=1
   }
   0
}

fn pack_atlas(ptr source) ptr {
   "Pack the existing static RGBA radiance atlas into a palette plus byte indices and three bitmask levels. Texture header remains compatible with ordinary atlas upload."
   if !source { return 0 }
   def res=int(load32(source,8))
   def tiles=int(load32(source,12))
   def w=int(load32(source,0))
   def h=int(load32(source,4))
   if res<2 || res>64 || tiles<1 || tiles*tiles<res || w!=tiles*res || h!=int((res+tiles-1)/tiles)*res { return 0 }
   def p=create(res)
   if !p { return 0 }
   defer { release(p) }
   if !reset(p,0.0,0.0,0.0,1.0) { return 0 }
   mut z=0
   while z<res {
      mut y=0
      while y<res {
         mut x=0
         while x<res {
            def c=int(load32(source+48,4*(x+(z%tiles)*res+(y+int(z/tiles)*res)*w)))
            if ((c>>24)&255)>=128 { _=put_static(p,x,y,z,c) }
            x+=1
         }
         y+=1
      }
      z+=1
   }
   def bytes=4+PALETTE_BYTES+_align4(_cube(res))+
   _align4(_mask_bytes(res,2))+_align4(_mask_bytes(res,4))+_align4(_mask_bytes(res,8))
   def width=256
   def height=int((bytes+4*width-1)/(4*width))
   def ptr out=malloc(48+4*width*height)
   if !out { return 0 }
   memset(out,0,48+4*width*height)
   memcpy(out,source,48)
   store32(out,width,0) store32(out,height,4)
   def data=out+48
   store32(data,0x01505256,0) ;; VRP1 format discriminator
   memcpy(data+4,_palette(p),PALETTE_BYTES)
   memcpy(data+4+PALETTE_BYTES,_static(p),_cube(res))
   mut at=4+PALETTE_BYTES+_align4(_cube(res))
   mut scale=2
   while scale<=8 {
      memcpy(data+at,_mask(p,scale),_mask_bytes(res,scale))
      at+=_align4(_mask_bytes(res,scale))
      scale*=2
   }
   out
}
