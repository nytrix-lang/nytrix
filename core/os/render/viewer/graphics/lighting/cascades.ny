;; Camera-space cascade splits. The far map retains the complete caster
;; bounds and all three maps keep its light-space Z range, so off-screen
;; casters between the sun and a receiver are never excluded by slice depth.
module core.os.render.viewer.graphics.lighting.cascades(plan,fit_sun,record_casters,same_casters)
use core
use core.math
use core.common as common
use core.os.render.viewer.graphics.geometry.matrix as matrices

mut int _trace_n=0

;; Sun shadow distance, in metres of camera depth.
def f64 FAR_METRES=160.0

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

;; Each split cuts the same four rays. Project their endpoints once per
;; view. Light-space XY is affine along a ray, including off-axis views.
fn _sun_rays(list sun,list inv) list {
   mut rays=[]
   for y in [-1.0,1.0] {
      for x in [-1.0,1.0] {
         def a=_unproject(inv,float(x),float(y),0.0)
         def b=_unproject(inv,float(x),float(y),1.0)
         if a.len!=4 || b.len!=4 { return [] }
         def start=matrices.mat4_mul_vec4(sun,a)
         def end=matrices.mat4_mul_vec4(sun,b)
         rays=rays.append([start[0],start[1],float(end[0])-float(start[0]),float(end[1])-float(start[1])])
      }
   }
   rays
}

fn _slice(list sun,list rays,f64 t0,f64 t1,int width,int height) list {
   if rays.len!=4 { return sun }
   mut f64 lx=1e30, ly=1e30, hx=-1e30, hy=-1e30
   for ray in rays {
      def f64 x=float(ray[0]),y=float(ray[1]),dx=float(ray[2]),dy=float(ray[3])
      def f64 x0=x+dx*t0,x1=x+dx*t1,y0=y+dy*t0,y1=y+dy*t1
      lx=min(lx,min(x0,x1)) ly=min(ly,min(y0,y1))
      hx=max(hx,max(x0,x1)) hy=max(hy,max(y0,y1))
   }
   lx=float(max(-1.0,lx)) ly=float(max(-1.0,ly))
   hx=float(min(1.0,hx)) hy=float(min(1.0,hy))
   if hx<=lx || hy<=ly { return sun }
   if width<8 || height<8 { return sun }
   ;; Square texels on the tile's own aspect: a square extent stretched
   ;; over a 16:9 tile left one axis's texels 1.8 times as long. The texel
   ;; size climbs a ladder of 1/16 octaves, so turning the camera does not
   ;; rescale the map every frame (edges crawled); the center snaps to
   ;; whole texels. Padding covers the PCF/VSM kernel.
   ;; Reserve filter support in pixels. A percentage border consumed
   ;; dozens of texels on each side and got wider with resolution.
   def f64 guard=min(17.0,0.12*float(min(width,height)))
   def f64 need=max((hx-lx)*0.5/(float(width)-2.0*guard),(hy-ly)*0.5/(float(height)-2.0*guard))
   if !(need>0.0) { return sun }
   def f64 texel=pow(2.0,ceil(log2(need)*16.0)/16.0)
   ;; An axis that would pass the whole map keeps the whole map.
   def f64 half_x=float(min(1.0,texel*float(width))),half_y=float(min(1.0,texel*float(height)))
   if half_x>=0.999 && half_y>=0.999 { return sun }
   def f64 step_x=2.0*half_x/float(width),step_y=2.0*half_y/float(height)
   def f64 cx=clamp(floor((lx+hx)*0.5/step_x+0.5)*step_x,-1.0+half_x,1.0-half_x)
   def f64 cy=clamp(floor((ly+hy)*0.5/step_y+0.5)*step_y,-1.0+half_y,1.0-half_y)
   def crop=matrices.mat4_identity()
   crop[2]=1.0/half_x crop[7]=1.0/half_y
   crop[14]=-cx/half_x crop[15]=-cy/half_y
   matrices.mat4_mul(crop,sun)
}

fn _gap2(list a,list b) f64 {
   def f64 x=float(a[0])-float(b[0]),y=float(a[1])-float(b[1]),z=float(a[2])-float(b[2])
   x*x+y*y+z*z
}

;; What the sphere fit needs from a perspective view: the eye, the axis per
;; unit of camera depth, the squared tangent of the corner rays, and a world
;; anchor near the eye in light space. [] for a degenerate view.
fn _view_cone(list sun,list inv,f64 near,f64 far,f64 cell) list {
   mut f64 ax=0.0,ay=0.0,az=0.0,bx=0.0,by=0.0,bz=0.0,k2=0.0
   mut list ends=[]
   for y in [-1.0,1.0] {
      for x in [-1.0,1.0] {
         def a=_unproject(inv,float(x),float(y),0.0),b=_unproject(inv,float(x),float(y),1.0)
         if a.len!=4 || b.len!=4 { return [] }
         ax+=0.25*float(a[0]) ay+=0.25*float(a[1]) az+=0.25*float(a[2])
         bx+=0.25*float(b[0]) by+=0.25*float(b[1]) bz+=0.25*float(b[2])
         ends=ends.append(b)
      }
   }
   ;; The mean corner: temporal jitter moves all four alike.
   for b in ends { k2=float(max(k2,_gap2(b,[bx,by,bz]))) }
   def f64 span=far-near
   def f64 dx=(bx-ax)/span,dy=(by-ay)/span,dz=(bz-az)/span
   def f64 s2=dx*dx+dy*dy+dz*dz
   if !(s2>0.0) || !(k2>0.0) || !(cell>0.0) { return [] }
   def f64 ex=ax-dx*near,ey=ay-dy*near,ez=az-dz*near
   def anchor=matrices.mat4_mul_vec4(sun,[floor(ex/cell+0.5)*cell,floor(ey/cell+0.5)*cell,floor(ez/cell+0.5)*cell,1.0])
   [ex,ey,ez,dx,dy,dz,k2/(far*far*s2),sqrt(s2),float(anchor[0]),float(anchor[1])]
}

;; Steady tile: the sphere around the slice n..f of the view, so turning
;; keeps the texel size, on a texel grid anchored near the eye, so a moving
;; sun does not drag the grid under the receivers. Fitting the exact corners
;; saved a few texels and made every edge crawl with the camera.
fn _ball(list sun,list cone,f64 n,f64 f,int width,int height) list {
   if cone.len<10 { return sun }
   def f64 k2=float(cone[6])
   mut f64 at=0.5*(f+n)*(1.0+k2),r=0.0
   if at>=f { at=f r=f*sqrt(k2) }
   else { r=0.5*sqrt((f-n)*(f-n)+2.0*(f*f+n*n)*k2+(f+n)*(f+n)*k2*k2) }
   r=r*float(cone[7])
   def c=matrices.mat4_mul_vec4(sun,[float(cone[0])+at*float(cone[3]),float(cone[1])+at*float(cone[4]),float(cone[2])+at*float(cone[5]),1.0])
   def f64 rx=r*sqrt(float(sun[2])*float(sun[2])+float(sun[6])*float(sun[6])+float(sun[10])*float(sun[10]))
   def f64 ry=r*sqrt(float(sun[3])*float(sun[3])+float(sun[7])*float(sun[7])+float(sun[11])*float(sun[11]))
   def f64 guard=min(17.0,0.12*float(min(width,height)))
   def f64 need=max(rx/(float(width)-2.0*guard),ry/(float(height)-2.0*guard))
   if !(need>0.0) { return sun }
   ;; Eighth-octave steps: a small change of lens or split keeps the size.
   def f64 texel=pow(2.0,ceil(log2(need)*8.0-0.01)/8.0)
   def f64 half_x=float(min(1.0,texel*float(width))),half_y=float(min(1.0,texel*float(height)))
   if half_x>=0.999 && half_y>=0.999 { return sun }
   def f64 step_x=2.0*half_x/float(width),step_y=2.0*half_y/float(height)
   def f64 ax=float(cone[8]),ay=float(cone[9])
   def f64 cx=half_x>=0.999 ? 0.0 : ax+floor((float(c[0])-ax)/step_x+0.5)*step_x
   def f64 cy=half_y>=0.999 ? 0.0 : ay+floor((float(c[1])-ay)/step_y+0.5)*step_y
   def crop=matrices.mat4_identity()
   crop[2]=1.0/half_x crop[7]=1.0/half_y
   crop[14]=-cx/half_x crop[15]=-cy/half_y
   matrices.mat4_mul(crop,sun)
}

fn plan(list sun,list vp,list low,list high,int width,int height,bool first=false) any {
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
   ;; Camera depths use the fitted scene's coordinates. In play a
   ;; metre can be just 0.075 units. A fixed split then spreads the
   ;; first map across 55 metres and erases the hands and feet.
   ;; Use the camera itself so the first frame and secondary views
   ;; also work before the play state is available. The walking lens
   ;; clips at 4 cm. Keep the studio's one-unit reference for longer lenses.
   def f64 unit=float(min(1.0,near/0.04))
   mut f64 s0=lo+span/3.0,s1=lo+span*2.0/3.0
   if perspective && unit>0.0 && span>3.0*unit {
      ;; The chase camera needs the entire boom in the first tile. At eye
      ;; height 4.5 m keeps the feet and hands at about a centimetre a
      ;; texel and also covers props a few steps away (at 3.25 m a
      ;; domino row 4 m off fell into the 4 cm mid tile).
      ;; Looking down puts most of that frustum below the floor. Tighten
      ;; both splits continuously for the hands, feet and their shadows.
      ;; Keep the full near range at normal walking and aiming angles.
      def f64 down=(float(a[1])-float(b[1]))/(far-near)
      def f64 t=first ? clamp((down-0.56)/0.38,0.0,1.0) : 0.0
      def f64 focus=t*t*(3.0-2.0*t)
      def f64 close=(first ? 4.5-2.0*focus : 5.0)*unit
      def f64 base=float(max(lo,unit))
      def f64 ratio=float(max(hi/base,1.0))
      s0=clamp(s0*0.10+base*pow(ratio,1.0/3.0)*0.90,lo+0.5*unit,min(lo+close,hi-2.0*unit))
      ;; The middle tile runs to 24 m. Ending it at 19 m
      ;; left everything past the next exhibit to the far tile's 12 cm.
      s1=clamp(s1*0.10+base*pow(ratio,2.0/3.0)*0.90,s0+unit,min(lo+(24.0-10.0*focus)*unit,hi-unit))
   }
   ;; Wide cross-fades: neighbouring tiles differ several times in texel
   ;; size, and a short blend showed as a seam that walked with the camera.
   def f64 blend0=float(min(s0-lo,s1-s0))*0.18
   def f64 blend1=float(min(s1-s0,hi-s1))*0.22
   def f64 invspan=1.0/(far-near)
   ;; About 16 m. A power of two: the unit read back from the lens is noisy.
   def cone=perspective ? _view_cone(sun,inv,near,far,pow(2.0,floor(log2(16.0*unit)+0.5))) : []
   def bool steady=cone.len>0
   def rays=steady ? [] : _sun_rays(sun,inv)
   def m0=steady ? _ball(sun,cone,lo,s0+blend0,width,height) :
   _slice(sun,rays,(lo-near)*invspan,(s0+blend0-near)*invspan,width,height)
   def m1=steady ? _ball(sun,cone,s0-blend0,s1+blend1,width,height) :
   _slice(sun,rays,(s0-blend0-near)*invspan,(s1+blend1-near)*invspan,width,height)
   ;; The far tile was the whole fitted scene: the lab island put a metre
   ;; and more under each texel, so walls past the mid split cast stairs.
   ;; It now covers the view out to FAR_METRES; past that the sun casts
   ;; nothing. Its Z range is still the sun's, so no caster is lost.
   def f64 reach=perspective && unit>0.0 ? float(min(hi,lo+FAR_METRES*unit)) : hi
   def m2=reach>s1+unit ? (steady ? _ball(sun,cone,s1-blend1,reach,width,height) : _slice(sun,rays,(s1-blend1-near)*invspan,(reach-near)*invspan,width,height)) : sun
   if common.env_lower("NY_CASCADE_TRACE")!="" {
      _trace_n+=1
      if _trace_n%10==1 {
         ;; Texel footprint of each tile in metres (one unit is `unit` m^-1).
         mut list texels=[]
         for m in [m0,m1,m2] {
            def f64 ax=sqrt(float(m[2])*float(m[2])+float(m[6])*float(m[6])+float(m[10])*float(m[10]))
            def f64 ay=sqrt(float(m[3])*float(m[3])+float(m[7])*float(m[7])+float(m[11])*float(m[11]))
            texels=texels.append([2.0/max(ax*float(width),1e-12)/max(unit,1e-9),2.0/max(ay*float(height),1e-12)/max(unit,1e-9)])
         }
         print("[cascade] near",near,"far",far,"lo",lo,"hi",hi,"s0",s0,"s1",s1,"m0_full",m0==sun,"m1_full",m1==sun,"unit",unit,"texel_m",texels)
      }
   }
   {"near":m0,"mid":m1,"far":m2,"split0":s0,"split1":s1,"blend0":blend0,"blend1":blend1,"perspective":perspective,
      "reach":perspective && reach<hi ? reach : 0.0}
}

fn fit_sun(list low,list high,f64 dx,f64 dy,f64 dz) list {
   "Orthographic sun view-projection around the bounds (Vulkan clip space), as
   the Vulkan studio pass fits it. dx,dy,dz points toward the sun, unit length."
   if low.len<3 || high.len<3 { return [] }
   def f64 x=(float(low[0])+float(high[0]))*0.5,y=(float(low[1])+float(high[1]))*0.5,z=(float(low[2])+float(high[2]))*0.5
   def f64 w=float(high[0])-float(low[0]),h=float(high[1])-float(low[1]),d=float(high[2])-float(low[2])
   def f64 r=float(max(0.01,sqrt(w*w+h*h+d*d)*0.51))
   def bool polar=dy>0.999 || dy< -0.999
   def view=matrices.mat4_identity()
   def proj=matrices.mat4_identity()
   def out=matrices.mat4_identity()
   matrices.mat4_look_at_into_xyz(x+2.0*r*dx,y+2.0*r*dy,z+2.0*r*dz,x,y,z,0.0,polar ? 0.0 : 1.0,polar ? 1.0 : 0.0,view)
   matrices.mat4_ortho_into(-r,r,-r,r,r*0.95,r*3.05,proj)
   matrices.mat4_mul_into(proj,view,out)
   out
}

;; Keep identities only. Retaining a scene here would pin every texture
;; after travel. Copy the transform because the camera owner mutates it.
fn record_casters(dict key,dict mesh,list model,any surface) {
   key["mesh"]=int(__ffi_untag_ptr(mesh))
   key["surface"]=is_dict(surface) ? int(__ffi_untag_ptr(surface)) : 0
   key["geometry"]=int(mesh.get("geometry_revision",0))
   if !key.contains("model") || key["model"].len!=model.len { key["model"]=list(model.len) }
   def list snapshot=key["model"]
   mut int i=0
   while i<model.len { snapshot[i]=model[i] i+=1 }
}

fn same_casters(dict key,dict mesh,list model,any surface) bool {
   if int(key.get("mesh",0))!=int(__ffi_untag_ptr(mesh)) ||
   int(key.get("surface",0))!=(is_dict(surface) ? int(__ffi_untag_ptr(surface)) : 0) ||
   key.get("geometry",-1)!=int(mesh.get("geometry_revision",0)) { return false }
   if is_dict(surface) && (surface.get("dynamic_vertices",false) || surface.get("skinned",false) || surface.get("animated",false)) { return false }
   def list snapshot=key["model"]
   if model.len<16 || snapshot.len!=model.len { return false }
   mut int i=model.len==18 ? 2 : 0
   while i<model.len {
      if float(model[i])!=float(snapshot[i]) { return false }
      i+=1
   }
   true
}
