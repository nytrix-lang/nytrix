;; Camera-space cascade splits. The far map retains the complete caster
;; bounds and all three maps keep its light-space Z range, so off-screen
;; casters between the sun and a receiver are never excluded by slice depth.
module core.os.render.viewer.lighting.cascades(plan)
use core
use core.math
use core.common as common
use core.os.render.viewer.geometry.matrix as matrices

mut int _trace_n=0

fn _unproject(list inv,f64 x,f64 y,f64 z) list {
   def q=matrices.mat4_mul_vec4(inv,[x,y,z,1.0])
   def f64 w=float(q[3])
   if abs(w)<0.00000001 { return [] }
   [float(q[0])/w,float(q[1])/w,float(q[2])/w,1.0]
}

fn _camera_depth(list vp,list world,bool perspective) f64 {
   def q=matrices.mat4_mul_vec4(vp,world)
   perspective ? float(q[3]) : float(q[2])/max(0.00000001,float(q[3]))
}

fn _slice(list sun,list inv,f64 t0,f64 t1,int width,int height) list {
   mut f64 lx=1e30, ly=1e30, hx=-1e30, hy=-1e30
   for y in [-1.0,1.0] {
      for x in [-1.0,1.0] {
         def a=_unproject(inv,float(x),float(y),0.0)
         def b=_unproject(inv,float(x),float(y),1.0)
         if a.len!=4 || b.len!=4 { return sun }
         for t in [t0,t1] {
            def f64 k=float(t)
            def q=matrices.mat4_mul_vec4(sun,[float(a[0])+(float(b[0])-float(a[0]))*k,
                  float(a[1])+(float(b[1])-float(a[1]))*k,float(a[2])+(float(b[2])-float(a[2]))*k,1.0])
            lx=float(min(lx,float(q[0]))) ly=float(min(ly,float(q[1])))
            hx=float(max(hx,float(q[0]))) hy=float(max(hy,float(q[1])))
         }
      }
   }
   lx=float(max(-1.0,lx)) ly=float(max(-1.0,ly))
   hx=float(min(1.0,hx)) hy=float(min(1.0,hy))
   if hx<=lx || hy<=ly { return sun }
   ;; Use one square light-space extent and round it outward; snap its
   ;; center to the actual tile texels. Padding covers the PCF/VSM kernel.
   def f64 half=float(min(1.0,ceil(max(hx-lx,hy-ly)*0.55*128.0+1.0)/128.0))
   if half>=0.999 || width<8 || height<8 { return sun }
   def f64 step_x=2.0*half/float(width),step_y=2.0*half/float(height)
   def f64 cx=clamp(floor((lx+hx)*0.5/step_x+0.5)*step_x,-1.0+half,1.0-half)
   def f64 cy=clamp(floor((ly+hy)*0.5/step_y+0.5)*step_y,-1.0+half,1.0-half)
   def crop=matrices.mat4_identity()
   crop[2]=1.0/half crop[7]=1.0/half
   crop[14]=-cx/half crop[15]=-cy/half
   matrices.mat4_mul(crop,sun)
}

fn plan(list sun,list vp,list low,list high,int width,int height) any {
   if sun.len!=18 || vp.len!=18 || low.len<3 || high.len<3 || width<8 || height<8 { return 0 }
   def bool perspective=abs(float(vp[5]))+abs(float(vp[9]))+abs(float(vp[13]))>0.000001
   def inv=matrices.mat4_inverse(vp)
   def a=_unproject(inv,0.0,0.0,0.0)
   def b=_unproject(inv,0.0,0.0,1.0)
   if a.len!=4 || b.len!=4 { return 0 }
   def f64 near=_camera_depth(vp,a,perspective),far=_camera_depth(vp,b,perspective)
   if !(far>near+0.000001) || (perspective && near<=0.0) { return 0 }
   mut f64 lo=1e30,hi=-1e30
   for z in [low[2],high[2]] {
      for y in [low[1],high[1]] {
         for x in [low[0],high[0]] {
            def f64 d=_camera_depth(vp,[float(x),float(y),float(z),1.0],perspective)
            lo=float(min(lo,d)) hi=float(max(hi,d))
         }
      }
   }
   lo=float(max(lo,near)) hi=float(min(hi,far))
   if !(hi>lo+0.00001) { return 0 }
   def f64 span=hi-lo
   ;; Practical split for perspective: mostly logarithmic (lambda 0.9),
   ;; measured from at least 1 m, so the near map covers the first ~20 m at
   ;; full resolution. The old 0.45 log weight stretched it to ~90 m over a
   ;; large park and stair-stepped every shadow edge near the player.
   mut f64 s0=lo+span/3.0,s1=lo+span*2.0/3.0
   if perspective {
      def f64 base=float(max(lo,1.0))
      def f64 ratio=float(max(hi/base,1.0))
      s0=float(max(lo+0.5,s0*0.10+base*pow(ratio,1.0/3.0)*0.90))
      s1=float(max(s0+1.0,s1*0.10+base*pow(ratio,2.0/3.0)*0.90))
   }
   def f64 blend0=float(min(s0-lo,s1-s0))*0.12
   def f64 blend1=float(min(s1-s0,hi-s1))*0.12
   def f64 invspan=1.0/(far-near)
   def m0=_slice(sun,inv,(lo-near)*invspan,(s0+blend0-near)*invspan,width,height)
   def m1=_slice(sun,inv,(s0-blend0-near)*invspan,(s1+blend1-near)*invspan,width,height)
   if common.env_lower("NY_CASCADE_TRACE")!="" {
      _trace_n+=1
      if _trace_n%120==1 { print("[cascade] near",near,"far",far,"lo",lo,"hi",hi,"s0",s0,"s1",s1,"m0_full",m0==sun,"m1_full",m1==sun) }
   }
   {"near":m0,"mid":m1,"split0":s0,"split1":s1,"blend0":blend0,"blend1":blend1,"perspective":perspective}
}
