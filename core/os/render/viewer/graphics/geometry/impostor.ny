;; Orthographic, alpha-cutout impostor atlas baked against an authored BVH.
module core.os.render.viewer.graphics.geometry.impostor(view_count,columns,rows,basis,nearest,bake_tile)
use core
use core.math (sqrt,max,min)
use core.math.physics.bvh as tri
use core.os.render.viewer.graphics.trace.rays as rays

def int view_count=98
def int columns=10
def int rows=10

fn _code(int index) int {
   ;; Omit the interior 3×3×3 lattice from the 5×5×5 cube.
   if index<25 { return index }
   if index>=73 { return index+27 }
   def int ring=(index-25)%16
   def int layer=int((index-25)/16)+1
   def int offset=ring<5 ? ring : ring>=11 ? ring+9 :
   (int((ring-5)/2)+1)*5+((ring-5)%2)*4
   layer*25+offset
}

fn basis(int index) list {
   "Returns [normal, right, up] for an evenly distributed cube direction."
   if index<0 || index>=view_count { return [] }
   def int code=_code(index)
   def f64 x=float(code%5-2), y=float(int(code/5)%5-2), z=float(int(code/25)-2)
   def f64 length=sqrt(x*x+y*y+z*z)
   def f64 nx=x/length, ny=y/length, nz=z/length
   def f64 horizontal=sqrt(nx*nx+nz*nz)
   def f64 rx=horizontal>0.0 ? nz/horizontal : 1.0
   def f64 rz=horizontal>0.0 ? -nx/horizontal : 0.0
   [nx,ny,nz,rx,0.0,rz,ny*rz,nz*rx-nx*rz,-ny*rx]
}

fn nearest(f64 x,f64 y,f64 z,int previous=-1) int {
   "Chooses the nearest view with a small angular deadband."
   def f64 length=sqrt(x*x+y*y+z*z)
   if length<1e-8 { return previous>=0 && previous<view_count ? previous : 0 }
   mut int best=0
   mut f64 score=-2.0, old_score=-2.0
   for i in range(view_count) {
      def int code=_code(i)
      def f64 dx=float(code%5-2), dy=float(int(code/5)%5-2), dz=float(int(code/25)-2)
      def f64 value=(dx*x+dy*y+dz*z)/sqrt(dx*dx+dy*dy+dz*dz)
      if value>score { best=i score=value }
      if i==previous { old_score=value }
   }
   score-old_score<=0.009*length ? previous : best
}

fn bake_tile(ptr tree,ptr rgba,int index,int size,f64 cx,f64 cy,f64 cz,f64 radius) bool {
   "Writes a view tile into a zero-initialized RGBA atlas. Misses remain transparent."
   if !tree || !rgba || size<8 || size>128 || radius<=0.0 { return false }
   def axes=basis(index)
   if axes.len!=9 { return false }
   def f64 nx=axes[0], ny=axes[1], nz=axes[2]
   def f64 rx=axes[3], rz=axes[5], ux=axes[6], uy=axes[7], uz=axes[8]
   def ptr hit=malloc(40)
   if !hit { return false }
   defer { free(hit) }
   def f64 sx=cx+nx*radius*1.1, sy=cy+ny*radius*1.1, sz=cz+nz*radius*1.1
   def int base_x=(index%columns)*size
   def int base_y=int(index/columns)*size
   for y in range(size) {
      def f64 v=(1.0-(2.0*float(y)+1.0)/float(size))*radius
      for x in range(size) {
         def f64 u=((2.0*float(x)+1.0)/float(size)-1.0)*radius
         if !rays.hit(hit,tree,sx+rx*u+ux*v,sy+uy*v,sz+rz*u+uz*v,-nx,-ny,-nz,2.2*radius) { continue }
         def int color=int(tri.read_f(hit,4))
         def f64 facing=tri.read_f(hit,1)*(-0.4)+tri.read_f(hit,2)*0.82+tri.read_f(hit,3)*0.42
         def f64 light=0.56+0.44*max(0.0,min(1.0,facing))
         def int r=int(float(color&255)*light+0.5)
         def int g=int(float((color>>8)&255)*light+0.5)
         def int b=int(float((color>>16)&255)*light+0.5)
         store32(rgba,r|(g<<8)|(b<<16)|0xff000000,4*((base_y+y)*columns*size+base_x+x))
      }
   }
   true
}
