;; Spatial filter for progressively accumulated, frozen-camera samples.
;; Guide words are f32 distance and normal, followed by a packed material.
;; Raw radiance remains available for comparison and export.
module core.os.ui.render.framework.denoise(pixel)
use core
use core.math.physics.bvh (read_f,write_f,low,high)

fn _compatible(ptr guide,int j,f64 depth,f64 nx,f64 ny,f64 nz,int material) f64 {
   def f64 other=load32_f32(guide,j)
   if depth==0.0 { return other==0.0 ? 1.0 : 0.0 }
   if other<=0.0 || int(load32(guide,j+16))!=material { return 0.0 }
   def f64 delta=abs(depth-other)
   def f64 tolerance=high(0.001,0.065*low(depth,other))
   if delta>=tolerance { return 0.0 }
   def f64 alignment=nx*load32_f32(guide,j+4)+ny*load32_f32(guide,j+8)+nz*load32_f32(guide,j+12)
   if alignment<=0.8 { return 0.0 }
   (1.0-delta/tolerance)*low(1.0,(alignment-0.8)*5.0)
}

fn pixel(ptr raw,ptr guide,ptr output,int w,int h,int i) {
   def int at=4*i
   def int g=20*i
   def f64 depth=load32_f32(guide,g)
   def f64 nx=load32_f32(guide,g+4)
   def f64 ny=load32_f32(guide,g+8)
   def f64 nz=load32_f32(guide,g+12)
   def int material=int(load32(guide,g+16))
   def f64 r=read_f(raw,at)
   def f64 green=read_f(raw,at+1)
   def f64 b=read_f(raw,at+2)
   def f64 lum=r*0.2126+green*0.7152+b*0.0722
   mut f64 accum_r=r
   mut f64 accum_g=green
   mut f64 accum_b=b
   mut f64 sum=1.0
   def int x=i%w
   def int y=i/w
   mut int sy=y-2
   while sy<=y+2 {
      if sy>=0 && sy<h {
         mut int sx=x-2
         while sx<=x+2 {
            if sx>=0 && sx<w && (sx!=x || sy!=y) {
               def int j=sy*w+sx
               def f64 guidance=_compatible(guide,20*j,depth,nx,ny,nz,material)
               if guidance>0.0 {
                  def int dx=x-sx
                  def int dy=y-sy
                  def int p=4*j
                  def f64 rr=read_f(raw,p)
                  def f64 gg=read_f(raw,p+1)
                  def f64 bb=read_f(raw,p+2)
                  def f64 luma=rr*0.2126+gg*0.7152+bb*0.0722
                  def f64 weight=guidance/(1.0+0.5*float(dx*dx+dy*dy)+2.0*abs(luma-lum))
                  accum_r+=rr*weight
                  accum_g+=gg*weight
                  accum_b+=bb*weight
                  sum+=weight
               }
            }
            sx+=1
         }
      }
      sy+=1
   }
   write_f(output,at,accum_r/sum)
   write_f(output,at+1,accum_g/sum)
   write_f(output,at+2,accum_b/sum)
   write_f(output,at+3,read_f(raw,at+3))
}
