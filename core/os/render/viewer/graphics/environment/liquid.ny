;; WaterVolume geometry in scene metres. Camera history belongs to the caller.
module core.os.render.viewer.graphics.environment.liquid(volume,query,depth,inside,sea,configure,mode,quality,debug,blend,density,caustics,distortion,blur,shafts,camera)
use core
use core.math (floor,sqrt,min,max)
use core.os.render.viewer.graphics.environment.ocean as ocean

mut int mode=2
mut int quality=1
mut int debug=0
mut f64 blend=1.0,density=1.0,caustics=1.0,distortion=1.0,blur=1.0,shafts=1.0

fn configure(int effect,int tier,int view,f64 radius,f64 haze,f64 light,f64 bend,f64 soft,f64 rays) {
   mode=int(max(0,min(2,effect))) quality=int(max(0,min(2,tier))) debug=int(max(0,min(4,view)))
   blend=max(0.0,min(4.0,radius)) density=max(0.0,min(3.0,haze)) caustics=max(0.0,min(3.0,light))
   distortion=max(0.0,min(2.0,bend)) blur=max(0.0,min(2.0,soft)) shafts=max(0.0,min(2.0,rays))
}

fn volume(str shape,list data,int priority=0,f64 radius=0.5) dict {
   "Box and waterfall take min/max XYZ, sphere takes centre and radius. See _column for grid and river layouts."
   {"shape":shape,"data":data,"priority":priority,"radius":radius,"quality":2,
      "shallow":[0.045,0.78,0.83],"deep":[0.012,0.14,0.39],
      "absorption":[0.065,0.036,0.018],"scatter":[0.026,0.053,0.071],
      "density":1.0,"caustics":1.0,"refraction":1.333,"distortion":1.0,"blur":1.0,
      "current":shape=="waterfall" ? [0.0,-3.0,0.0] : [0.09,0.0,-0.05]}
}

fn sea(f64 level= -2.35) dict { volume("ocean",[level],-100,0.0) }

fn _cubic(list a,list b,list c,list d,int k,f64 t) f64 {
   def f64 p=float(a[k]),q=float(b[k]),r=float(c[k]),s=float(d[k])
   q+0.5*t*(r-p+t*(2.0*p-5.0*q+4.0*r-s+t*(3.0*(q-r)+s-p)))
}

fn _river(list nodes,f64 x,f64 y,f64 z) list {
   ;; Cardinal spline [x, surface, z, half width, bed depth]. Project onto
   ;; short chords in XZ, retaining the deepest interior at hairpins.
   mut list hit=[]
   mut f64 best= -1e20
   for i in range(nodes.len-1) {
      def list a=nodes[i>0 ? i-1 : i],b=nodes[i],c=nodes[i+1],d=nodes[i+2<nodes.len ? i+2 : i+1]
      mut f64 px=float(b[0]),pz=float(b[2])
      for j in range(1,13) {
         def f64 t=float(j)/12.0,qx=_cubic(a,b,c,d,0,t),qz=_cubic(a,b,c,d,2,t)
         def f64 u=qx-px,v=qz-pz,l=u*u+v*v
         def f64 h=max(0.0,min(1.0,((x-px)*u+(z-pz)*v)/max(l,1e-10))),s=t+(h-1.0)/12.0
         def f64 dx=x-px-u*h,dz=z-pz-v*h
         def f64 side=_cubic(a,b,c,d,3,s)-sqrt(dx*dx+dz*dz)
         if side>best {
            def f64 top=_cubic(a,b,c,d,1,s)
            hit=[top-y,min(side,y-top+_cubic(a,b,c,d,4,s))]
            best=side
         }
         px=qx pz=qz
      }
   }
   hit
}

fn _column(dict water,f64 x,f64 y,f64 z) list {
   ;; Signed depth, then clearance from the nearest bank or bed.
   def str shape=water["shape"]
   def list a=water["data"]
   if shape=="ocean" && a.len>0 { return [float(a[0])+ocean.displacement(x,z)-y,1e9] }
   if shape=="river" && a.len>=2 { return _river(a,x,y,z) }
   if shape=="sphere" && a.len>=4 {
      def f64 u=x-float(a[0]),v=z-float(a[2]),r=float(a[3]),h=r*r-u*u-v*v
      if r<=0.0 || h<=0.0 { return [] }
      def f64 dy=y-float(a[1])
      return [sqrt(h)-dy,min(sqrt(h)+dy,r-sqrt(u*u+v*v+dy*dy))]
   }
   if (shape=="box" || shape=="waterfall") && a.len>=6 {
      return [float(a[4])-y,min(y-float(a[1]),min(min(x-float(a[0]),float(a[3])-x),min(z-float(a[2]),float(a[5])-z)))]
   }
   ;; [origin xyz, spacing, nx, nz, samples, optional ny]. Heights are
   ;; absolute, voxel occupancy is X-fastest then Z then Y.
   if a.len<7 || float(a[3])<=0.0 { return [] }
   def f64 step=float(a[3]),u=(x-float(a[0]))/step,v=(z-float(a[2]))/step
   def int nx=int(a[4]),nz=int(a[5]),i=int(floor(u)),j=int(floor(v))
   def list grid=a[6]
   if i<0 || j<0 || i>=nx || j>=nz || grid.len<nx*nz { return [] }
   def int at=i+j*nx
   if shape=="heightfield" && i+1<nx && j+1<nz {
      def f64 f=u-float(i),g=v-float(j)
      def f64 h=(1.0-g)*((1.0-f)*float(grid[at])+f*float(grid[at+1]))+g*((1.0-f)*float(grid[at+nx])+f*float(grid[at+nx+1]))
      return [h-y,min(y-float(a[1]),step*min(min(u,v),min(float(nx-1)-u,float(nz-1)-v)))]
   }
   if shape=="voxel" && a.len>=8 {
      def int ny=int(a[7]),layer=nx*nz
      def f64 w=(y-float(a[1]))/step
      mut int k=int(floor(w))
      if k<0 || k>=ny || grid.len<layer*ny || !grid[at+k*layer] { return [] }
      mut int base=k
      while base>0 && grid[at+(base-1)*layer] { base-=1 }
      while k<ny && grid[at+k*layer] { k+=1 }
      return [(float(k)-w)*step,step*min(w-float(base),min(min(u,v),min(float(nx)-u,float(nz)-v)))]
   }
   []
}

fn _fade(f64 dist,f64 radius) f64 {
   if dist<0.0 { return 0.0 }
   if radius<=0.0 { return 1.0 }
   def f64 t=min(1.0,dist/radius)
   t*t*(3.0-2.0*t)
}

fn query(list volumes,f64 x,f64 y,f64 z) dict {
   "Physical membership is independent of visual quality. Equal priorities share coverage, higher groups fade over lower groups."
   mut dict out=volume("dry",[])
   out["depth"]=0.0 out["inside"]=false out["weight"]=0.0 out["current"]=[0.0,0.0,0.0]
   mut list hits=[]
   for w in volumes {
      def list hit=_column(w,x,y,z)
      if hit.len==0 || float(hit[0])<=0.0 || float(hit[1])<0.0 { continue }
      def f64 weight=_fade(min(float(hit[0]),float(hit[1])),float(w["radius"])*blend)
      hits=hits.append([w,float(hit[0]),weight])
      out["depth"]=max(float(out["depth"]),float(hit[0]))
      out["inside"]=true
   }
   if hits.len==0 { return out }
   mut f64 left=1.0
   mut list terms=[]
   while hits.len>0 && left>0.0 {
      mut int rank=int(hits[0][0]["priority"])
      for h in hits { if int(h[0]["priority"])>rank { rank=int(h[0]["priority"]) } }
      mut list rest=[],group=[]
      mut f64 total=0.0,free_area=1.0
      for h in hits {
         if int(h[0]["priority"])!=rank { rest=rest.append(h) continue }
         group=group.append(h) total+=float(h[2]) free_area*=1.0-float(h[2])
      }
      if total>0.0 {
         for h in group { terms=terms.append([h[0],left*(1.0-free_area)*float(h[2])/total]) }
         left*=free_area
      }
      hits=rest
   }
   def f64 amount=1.0-left
   out["weight"]=amount
   if amount<1e-9 { return out }
   mut f64 peak= -1.0
   for term in terms {
      def dict w=term[0]
      def f64 f=float(term[1])/amount
      if f>peak { out["shape"]=w["shape"] out["priority"]=w["priority"] out["quality"]=w["quality"] peak=f }
   }
   for key in ["density","caustics","refraction","distortion","blur"] {
      mut f64 val=0.0
      for term in terms { def dict profile=term[0] val+=float(profile.get(key,0.0))*float(term[1])/amount }
      out[key]=val
   }
   for key in ["shallow","deep","absorption","scatter","current"] {
      mut list c=[0.0,0.0,0.0]
      for term in terms {
         def dict profile=term[0]
         def list rgb=profile.get(key,[])
         for k in range(3) { c[k]=float(c[k])+float(rgb[k])*float(term[1])/amount }
      }
      out[key]=c
   }
   out
}

fn depth(list volumes,f64 x,f64 y,f64 z) f64 {
   "Metres to the highest connected surface at this point, zero outside."
   mut f64 d=0.0
   for w in volumes {
      def list hit=_column(w,x,y,z)
      if hit.len>0 && float(hit[1])>=0.0 { d=max(d,float(hit[0])) }
   }
   d
}

fn inside(list volumes,f64 x,f64 y,f64 z) bool { depth(volumes,x,y,z)>0.0 }

fn camera(dict history,list volumes,list eye,f64 seconds) dict {
   "One history per viewport. Only a genuine crossing wets the lens."
   def dict q=query(volumes,float(eye[0]),float(eye[1]),float(eye[2]))
   def bool wet=q["inside"]
   if history.get("wet",wet)!=wet { history["crossed"]=seconds }
   history["wet"]=wet
   def f64 age=seconds-float(history.get("crossed",seconds-10.0))
   q["lens"]=age<0.0 ? 0.0 : max(0.0,1.0-age/1.65)
   q
}
