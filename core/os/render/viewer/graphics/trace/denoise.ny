;; Spatial filter for progressively accumulated, frozen-camera samples.
;; Guide words are f32 distance and normal, followed by a packed material
;; and aligned f64 world hit coordinates and luminance M2. Position rejects
;; parallel layers that have nearly identical depth, material and shading normal.
;; Raw radiance remains available for comparison and export.
module core.os.render.viewer.graphics.trace.denoise(pixel,guide_stride,observe,variance)
use core
use core.math (sqrt)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.render.viewer.graphics.lighting.surfels as radial

def int guide_stride=56

fn observe(ptr guide,int i,f64 old_mean,f64 sample,int n) {
   if !guide || n<1 { return }
   def ptr g=guide+i*guide_stride
   def delta=sample-old_mean
   def m2=read_f(g,6)+delta*(delta-delta/float(n))
   if m2>=0.0 && m2<1e100 { write_f(g,6,m2) }
}

fn variance(ptr raw,ptr guide,int i) f64 {
   def n=read_f(raw,4*i+3)
   n>1.0 ? high(0.0,read_f(guide+i*guide_stride,6))/(n*(n-1.0)) : 0.0
}

fn _compatible(ptr guide,int j,f64 depth,f64 nx,f64 ny,f64 nz,int material,f64 x,f64 y,f64 z) f64 {
   def f64 other=load32_f32(guide,j)
   if depth==0.0 { return other==0.0 ? 1.0 : 0.0 }
   if other<=0.0 || int(load32(guide,j+16))!=material { return 0.0 }
   def f64 delta=abs(depth-other)
   def f64 tolerance=high(0.001,0.065*low(depth,other))
   if delta>=tolerance { return 0.0 }
   def f64 ox=load32_f32(guide,j+4)
   def f64 oy=load32_f32(guide,j+8)
   def f64 oz=load32_f32(guide,j+12)
   def f64 alignment=nx*ox+ny*oy+nz*oz
   if alignment<=0.8 { return 0.0 }
   def f64 dx=read_f(guide+j,3)-x
   def f64 dy=read_f(guide+j,4)-y
   def f64 dz=read_f(guide+j,5)-z
   def f64 span=sqrt(dx*dx+dy*dy+dz*dz)
   ;; Symmetric tangent-plane separation avoids light bleeding between
   ;; nearby parallel surfaces. Permit curvature proportional to the
   ;; separation and normal variation, not distance from the camera.
   def f64 plane=high(abs(nx*dx+ny*dy+nz*dz),abs(ox*dx+oy*dy+oz*dz))
   def f64 plane_tol=0.00001+span*(0.02+0.5*sqrt(high(0.0,1.0-alignment)))
   if !(plane<plane_tol) { return 0.0 }
   (1.0-delta/tolerance)*low(1.0,(alignment-0.8)*5.0)*(1.0-plane/plane_tol)
}

fn pixel(ptr raw,ptr guide,ptr output,int w,int h,int i,int scales=3,ptr depth_map=0,ptr tree=0) {
   def int at=4*i
   def int g=guide_stride*i
   def f64 depth=load32_f32(guide,g)
   def f64 nx=load32_f32(guide,g+4)
   def f64 ny=load32_f32(guide,g+8)
   def f64 nz=load32_f32(guide,g+12)
   def int material=int(load32(guide,g+16))
   def f64 px=read_f(guide+g,3)
   def f64 py=read_f(guide+g,4)
   def f64 pz=read_f(guide+g,5)
   def f64 r=read_f(raw,at)
   def f64 green=read_f(raw,at+1)
   def f64 b=read_f(raw,at+2)
   def f64 lum=r*0.2126+green*0.7152+b*0.0722
   def int x=i%w
   def int y=i/w
   def f64 noise=variance(raw,guide,i)
   mut f64 result_r=r
   mut f64 result_g=green
   mut f64 result_b=b
   mut f64 result_var=noise
   mut f64 min_r=r mut f64 min_g=green mut f64 min_b=b
   mut f64 max_r=r mut f64 max_g=green mut f64 max_b=b
   mut int step=1
   mut int level=0
   ;; Independent pixel means at progressively wider spacings. Each
   ;; estimate uses the original (never recursively blurred) radiance.
   ;; Larger footprints are admitted only when consistent with the
   ;; finer estimate's measured sampling uncertainty. Correlated scales
   ;; are blended conservatively, not treated as independent samples.
   while level<scales && level<3 {
      mut f64 accum_r=r
      mut f64 accum_g=green
      mut f64 accum_b=b
      mut f64 sum=1.0
      mut f64 var_sum=noise
      mut int sy=y-2*step
      while sy<=y+2*step {
         if sy>=0 && sy<h {
            mut int sx=x-2*step
            while sx<=x+2*step {
               if sx>=0 && sx<w && (sx!=x || sy!=y) {
                  def int j=sy*w+sx
                  def f64 guidance=_compatible(guide,guide_stride*j,depth,nx,ny,nz,material,px,py,pz)
                  if guidance>0.0 && radial.visible(depth_map,tree,guide,guide_stride,i,j) {
                     def int dx=(x-sx)/step
                     def int dy=(y-sy)/step
                     def int p=4*j
                     def f64 rr=read_f(raw,p)
                     def f64 gg=read_f(raw,p+1)
                     def f64 bb=read_f(raw,p+2)
                     if level==0 {
                        min_r=low(min_r,rr) min_g=low(min_g,gg) min_b=low(min_b,bb)
                        max_r=high(max_r,rr) max_g=high(max_g,gg) max_b=high(max_b,bb)
                     }
                     def f64 luma=rr*0.2126+gg*0.7152+bb*0.0722
                     def f64 weight=guidance/(1.0+0.5*float(dx*dx+dy*dy)+2.0*abs(luma-lum))
                     accum_r+=rr*weight
                     accum_g+=gg*weight
                     accum_b+=bb*weight
                     sum+=weight
                     var_sum+=weight*weight*variance(raw,guide,j)
                  }
               }
               sx+=step
            }
         }
         sy+=step
      }
      def f64 sr=low(max_r,high(min_r,accum_r/sum))
      def f64 sg=low(max_g,high(min_g,accum_g/sum))
      def f64 sb=low(max_b,high(min_b,accum_b/sum))
      def f64 sv=var_sum/(sum*sum)
      if level==0 {
         result_r=sr result_g=sg result_b=sb result_var=sv
      } else {
         def f64 difference=abs((sr-result_r)*0.2126+(sg-result_g)*0.7152+(sb-result_b)*0.0722)
         def f64 tolerance=2.5*sqrt(high(0.0,result_var+sv))
         if tolerance>1e-10 && difference<tolerance && sum>1.0 {
            def f64 blend=0.75*(1.0-difference/tolerance)*result_var/high(1e-20,result_var+sv)
            result_r+=(sr-result_r)*blend
            result_g+=(sg-result_g)*blend
            result_b+=(sb-result_b)*blend
            ;; Covariance is unknown: use the conservative perfect-
            ;; correlation upper bound instead of promising a variance gain.
            def f64 sigma=(1.0-blend)*sqrt(result_var)+blend*sqrt(sv)
            result_var=sigma*sigma
         }
      }
      if noise<=1e-20 { break }
      step*=2 level+=1
   }
   ;; A cached cell mean is shared only by a pairwise-visible subset.
   ;; Clamp it to the fine neighborhood before accepting it as another
   ;; noisy estimate; this avoids importing unrelated bright radiance.
   if noise>1e-20 && depth_map && tree {
      def ptr cell=radial.shared(depth_map,tree,raw,guide,guide_stride,i)
      if cell {
         def f64 sr=low(max_r,high(min_r,read_f(cell,0)))
         def f64 sg=low(max_g,high(min_g,read_f(cell,1)))
         def f64 sb=low(max_b,high(min_b,read_f(cell,2)))
         def f64 sv=read_f(cell,3)
         def f64 difference=abs((sr-result_r)*0.2126+(sg-result_g)*0.7152+(sb-result_b)*0.0722)
         def f64 tolerance=2.5*sqrt(high(0.0,result_var+sv))
         if tolerance>1e-10 && difference<tolerance {
            def f64 blend=0.5*(1.0-difference/tolerance)*result_var/high(1e-20,result_var+sv)
            result_r+=(sr-result_r)*blend result_g+=(sg-result_g)*blend result_b+=(sb-result_b)*blend
         }
      }
   }
   write_f(output,at,result_r)
   write_f(output,at+1,result_g)
   write_f(output,at+2,result_b)
   write_f(output,at+3,read_f(raw,at+3))
}
