;; Independent, static world-space PBR diffuse fallbacks. Each owns a compact
;; directional / UV / photon / SH transport representation, reconstructed into
;; the EXACT existing Engine/Vulkan 48-byte-header RGBA8 irradiance atlas ABI.
;; Materials, vertices, glTF UV sets, bindless descriptors and renderer draw
;; paths are unchanged. Alpha preserves authored surface support; RGB is
;; sqrt-encoded so the PBR material shader does linear-light trilinear gathers.
;;
;; cards:    six axial exposed-surface charts, projecting receiver normals.
;; lightmap: three world-space planar UV charts with bilinear filtered texels.
;; probes:   4^3/8^3 clipmap, each probe owns nine RGB SH coefficients;
;;           stable blue-noise threshold chooses the coarse/fine transition.
;; photons:  BVH-traced deterministic photon paths, two surface bounces;
;;           KD-tree radius-two kernel density estimate at receivers.
;; prt:      nine per-texel cosine/BSP visibility SH transport coefficients,
;;           environment relighting reuses transfer without BVH re-tracing.
module core.os.render.viewer.graphics.world.lighting(create,bake,release,mode_valid,stats,blue_noise,clipmap_level,scroll)
use core
use core.math (sqrt,sin,cos,floor)
use core.os.render.viewer.graphics.trace.rays as ray
use core.os.render.viewer.graphics.geometry.kdtree as kd
use core.os.render.viewer.graphics.geometry.bsp as bsp
use core.math.physics.bvh as tri

def f64 PI=3.141592653589793
def int CARD_STRIDE=16
def int SH_STRIDE=108
def int PROBE_COARSE=4
def int PROBE_FINE=8
def int PHOTONS=768
def int PRT_DIRS=24

;; Integer grid points within squared radius five: 1+6+12+8+6+24.
def int PHOTON_NEIGHBORS=57

;; Offline deterministic toroidal dart-ranking of Gaussian-penalized closest
;; pairs (sigma^2=2.6, seed 3471). Unlike ordered Bayer thresholds, all
;; low-rank prefixes disperse without regular checkerboard/horizontal bands.
def list BLUE_NOISE=[60,3,54,11,20,1,27,44,
   23,48,31,46,62,36,55,8,
   34,17,9,25,6,40,14,50,
   63,41,56,37,52,19,29,4,
   13,21,0,28,10,47,58,39,
   49,30,45,61,22,35,2,24,
   7,57,15,5,51,16,42,53,
   18,38,26,43,33,59,12,32]

fn mode_valid(str name) bool {
   name=="cards" || name=="probes" || name=="lightmap" ||
   name=="photons" || name=="prt" || name=="planar" || name=="specular" || name=="off"
}

fn stats(dict cache) dict {
   if !is_dict(cache) { return {} }
   {"mode":cache.get("mode",""),"texels":cache.get("texels",0),
      "surface_cards":cache.get("surface_cards",0),
      "lightmap_texels":cache.get("lightmap_texels",0),
      "sh_coefficients":cache.get("sh_coefficients",0),
      "probe_count":cache.get("probe_count",0),
      "probe_updates":cache.get("probe_updates",0),
      "probe_reused":cache.get("probe_reused",0),
      "probe_scrolls":cache.get("probe_scrolls",0),
      "probe_coarse_origin":cache.get("probe_coarse_origin",[]),
      "probe_fine_origin":cache.get("probe_fine_origin",[]),
      "photon_paths":cache.get("photon_paths",0),
      "photon_hits":cache.get("photon_hits",0),
      "photon_second_hits":cache.get("photon_second_hits",0),
      "photon_kd_points":cache.get("photon_kd_points",0),
      "photon_kd_queries":cache.get("photon_kd_queries",0),
      "photon_kd_tests":cache.get("photon_kd_tests",0),
      "prt_visibility_rays":cache.get("prt_visibility_rays",0),
      "prt_occluded":cache.get("prt_occluded",0),
      "prt_bsp_nodes":cache.get("prt_bsp_nodes",0),
      "prt_bsp_oblique_nodes":cache.get("prt_bsp_oblique_nodes",0),
      "prt_bsp_tests":cache.get("prt_bsp_tests",0)}
}

fn _valid(ptr source) bool {
   if !source { return false }
   def int r=int(load32(source,8)),t=int(load32(source,12))
   r>=2 && r<=64 && t>=1 && t<=8 && t*t>=r &&
   int(load32(source,0))==t*r && int(load32(source,4))==r*int((r+t-1)/t) &&
   load64_f64(source,16)>1.0e-12
}

fn _idx(int r,int x,int y,int z) int { x+r*(y+r*z) }

fn _src_off(ptr source,int x,int y,int z) int {
   def int r=int(load32(source,8)), t=int(load32(source,12))
   4*(x+(z%t)*r+int(load32(source,0))*(y+int(z/t)*r))
}

fn _packed(ptr source,int x,int y,int z) int {
   def int r=int(load32(source,8))
   if x<0 || y<0 || z<0 || x>=r || y>=r || z>=r { return 0 }
   int(load32(source+48,_src_off(source,x,y,z)))
}

fn _occupied(ptr source,int x,int y,int z) bool {
   (_packed(source,x,y,z)&0xff000000)!=0
}

fn _color(ptr source,int x,int y,int z) list {
   def int rgb=_packed(source,x,y,z)
   if (rgb&0xff000000)==0 { return [0.0,0.0,0.0] }
   def f64 r=float(rgb&255)/255.0
   def f64 g=float((rgb>>8)&255)/255.0
   def f64 b=float((rgb>>16)&255)/255.0
   [r*r,g*g,b*b]
}

fn _basis(f64 x,f64 y,f64 z) list {
   [0.282095,0.488603*y,0.488603*z,0.488603*x,
      1.092548*x*y,1.092548*y*z,0.315392*(3.0*z*z-1.0),
      1.092548*x*z,0.546274*(x*x-y*y)]
}

fn _norm(f64 x,f64 y,f64 z) list {
   def f64 inv=1.0/max(1.0e-12,sqrt(x*x+y*y+z*z))
   [x*inv,y*inv,z*inv]
}

fn _normal(ptr source,int x,int y,int z) list {
   def f64 nx=float(int(_occupied(source,x-1,y,z))-int(_occupied(source,x+1,y,z)))
   def f64 ny=float(int(_occupied(source,x,y-1,z))-int(_occupied(source,x,y+1,z)))
   def f64 nz=float(int(_occupied(source,x,y,z-1))-int(_occupied(source,x,y,z+1)))
   nx==0.0 && ny==0.0 && nz==0.0 ? [0.0,1.0,0.0] : _norm(nx,ny,nz)
}

fn _channel(int face,int x,int y,int z,int r) int {
   def int axis=int(face/2)
   def int a=axis==0 ? y : x
   def int b=axis==2 ? y : z
   face*r*r+a+r*b
}

fn _chart_push(ptr chart,int index,list rgb) {
   def ptr p=chart+index*CARD_STRIDE
   for c in range(3) { store32_f32(p,float(load32_f32(p,4*c))+float(rgb.get(c,0.0)),4*c) }
   store32_f32(p,float(load32_f32(p,12))+1.0,12)
}

fn _chart_color(ptr chart,int index) list {
   def ptr p=chart+index*CARD_STRIDE
   def f64 count=float(load32_f32(p,12))
   if count<=0.0 { return [0.0,0.0,0.0] }
   [float(load32_f32(p,0))/count,float(load32_f32(p,4))/count,
      float(load32_f32(p,8))/count]
}

fn _blue(int x,int y,int z) f64 {
   ;; 8x8 best-candidate blue-noise rank tile, with depthwise permutation.
   ;; No temporal random noise, repeated camera evaluations remain identical.
   def int xx=(x+17*z)&7,yy=(y+11*z)&7
   float((int(BLUE_NOISE[xx+8*yy])+z*17)&63)/64.0
}

fn blue_noise(int x,int y,int z) f64 { _blue(x,y,z) }

fn clipmap_level(int pixels) f64 {
   ;; 32px near the coarse-to-fine transition are spatially dithered."
   clamp((float(pixels)-128.0)/192.0,0.0,1.0)
}

fn _charts(dict cache,bool directional) {
   def ptr source=cache.get("source",0)
   def int r=int(cache.get("res",0))
   def int count=directional ? 6 : 3
   def ptr charts=zalloc(count*r*r*CARD_STRIDE)
   if !charts { return }
   mut int faces=0
   for z in range(r) { for y in range(r) { for x in range(r) {
            if !_occupied(source,x,y,z) { continue }
            def rgb=_color(source,x,y,z)
            if directional {
               for face in range(6) {
                  def int axis=int(face/2),side=face&1
                  def int dx=axis==0 ? (side==0 ? -1 : 1) : 0
                  def int dy=axis==1 ? (side==0 ? -1 : 1) : 0
                  def int dz=axis==2 ? (side==0 ? -1 : 1) : 0
                  if !_occupied(source,x+dx,y+dy,z+dz) {
                     _chart_push(charts,_channel(face,x,y,z,r),rgb)
                     faces+=1
                  }
               }
            } else {
               ;; Tri-planar object-space lightmap UV charts, not six face cards.
               ;; Per-texel irradiance is averaged across all projected surfaces.
               for axis in range(3) {
                  def int u=axis==0 ? y : x
                  def int v=axis==2 ? y : z
                  _chart_push(charts,axis*r*r+u+r*v,rgb)
               }
            }
         } } }
   cache["data"]=charts
   cache["texels"]=count*r*r
   if directional { cache["surface_cards"]=faces }
   else { cache["lightmap_texels"]=3*r*r }
}

fn _nearest_color(ptr source,int x,int y,int z,int radius) list {
   def int r=int(load32(source,8))
   x=clamp(x,0,r-1) y=clamp(y,0,r-1) z=clamp(z,0,r-1)
   if _occupied(source,x,y,z) { return _color(source,x,y,z) }
   for dist in range(1,radius+1) {
      for axis in range(3) { for side in range(2) {
            def int step=side==0 ? -dist : dist
            def int xx=x+(axis==0 ? step : 0)
            def int yy=y+(axis==1 ? step : 0)
            def int zz=z+(axis==2 ? step : 0)
            if _occupied(source,xx,yy,zz) { return _color(source,xx,yy,zz) }
         } }
   }
   [0.0,0.0,0.0]
}

fn _probe_coeff(ptr source,ptr probe,int x,int y,int z,f64 step) {
   ;; Probe identity is its absolute lattice coordinate. Scrolling merely
   ;; changes which slots are resident; all overlapping coefficients stay
   ;; byte-for-byte identical. The origin of the lattice is the source
   ;; atlas origin, not the current camera or camera-local indices.
   def int cx=floor((float(x)+0.5)*step)
   def int cy=floor((float(y)+0.5)*step)
   def int cz=floor((float(z)+0.5)*step)
   def int radius=max(1,int(step))
   memset(probe,0,SH_STRIDE)
   for axis in range(3) { for side in range(2) {
         def f64 sign=side==0 ? -1.0 : 1.0
         def f64 dx=axis==0 ? sign : 0.0
         def f64 dy=axis==1 ? sign : 0.0
         def f64 dz=axis==2 ? sign : 0.0
         def int xx=cx+int(dx)*radius,yy=cy+int(dy)*radius,zz=cz+int(dz)*radius
         def rgb=_nearest_color(source,xx,yy,zz,radius*2)
         def basis=_basis(dx,dy,dz)
         for k in range(9) { for c in range(3) {
               def int off=12*k+4*c
               def f64 value=float(load32_f32(probe,off))+
               float(rgb.get(c,0.0))*float(basis[k])*(2.0*PI/3.0)
               store32_f32(probe,value,off)
            } }
      } }
}

fn _probe_slot(ptr probes,int dim,int x,int y,int z) ptr {
   probes+SH_STRIDE*_idx(dim,x&(dim-1),y&(dim-1),z&(dim-1))
}

fn _scroll_level(dict cache,ptr probes,int dim,f64 step,str key,list origin) int {
   def list old=cache.get(key,[])
   def int ox=int(origin[0]),oy=int(origin[1]),oz=int(origin[2])
   def bool resident=old.len==3
   if resident && ox==int(old[0]) && oy==int(old[1]) && oz==int(old[2]) { return 0 }
   def int ax=resident ? int(old[0]) : 0
   def int ay=resident ? int(old[1]) : 0
   def int az=resident ? int(old[2]) : 0
   def ptr source=cache.get("source",0)
   mut int updated=0
   for z in range(oz,oz+dim) { for y in range(oy,oy+dim) { for x in range(ox,ox+dim) {
            if resident && x>=ax && x<ax+dim && y>=ay && y<ay+dim && z>=az && z<az+dim { continue }
            _probe_coeff(source,_probe_slot(probes,dim,x,y,z),x,y,z,step)
            updated+=1
         } } }
   cache[key]=origin
   updated
}

fn scroll(dict cache,f64 eye_x,f64 eye_y,f64 eye_z) bool {
   "Snap the two SH clipmap windows to the eye in authored source units.
   Keep overlap in their toroidal storage, evaluating only entering slabs."
   if cache.get("mode","")!="probes" || !cache.get("data",0) || !cache.get("data2",0) { return false }
   def ptr source=cache.get("source",0)
   def f64 r=float(cache.get("res",0)),h=load64_f64(source,16)
   ;; This cache belongs to one bounded static asset; camera travel outside
   ;; the volume focuses its nearest edge rather than chasing empty space.
   def f64 x=clamp((eye_x-load64_f64(source,24))/h,0.0,r)
   def f64 y=clamp((eye_y-load64_f64(source,32))/h,0.0,r)
   def f64 z=clamp((eye_z-load64_f64(source,40))/h,0.0,r)
   def f64 cs=r*2.0/float(PROBE_COARSE),fs=r/float(PROBE_FINE)
   def list coarse=[floor(x/cs)-int(PROBE_COARSE/2),floor(y/cs)-int(PROBE_COARSE/2),floor(z/cs)-int(PROBE_COARSE/2)]
   def list fine=[floor(x/fs)-int(PROBE_FINE/2),floor(y/fs)-int(PROBE_FINE/2),floor(z/fs)-int(PROBE_FINE/2)]
   def int updated=_scroll_level(cache,cache.get("data",0),PROBE_COARSE,cs,"probe_coarse_origin",coarse)+
   _scroll_level(cache,cache.get("data2",0),PROBE_FINE,fs,"probe_fine_origin",fine)
   if updated==0 { return false }
   cache["probe_updates"]=updated
   cache["probe_reused"]=int(cache.get("probe_count",0))-updated
   cache["probe_scrolls"]=int(cache.get("probe_scrolls",0))+1
   true
}

fn _probes(dict cache) {
   def ptr coarse=zalloc(PROBE_COARSE*PROBE_COARSE*PROBE_COARSE*SH_STRIDE)
   def ptr fine=zalloc(PROBE_FINE*PROBE_FINE*PROBE_FINE*SH_STRIDE)
   if !coarse || !fine {
      if coarse { free(coarse) }
      if fine { free(fine) }
      return
   }
   cache["data"]=coarse cache["data2"]=fine
   cache["probe_count"]=PROBE_COARSE*PROBE_COARSE*PROBE_COARSE+
   PROBE_FINE*PROBE_FINE*PROBE_FINE
   cache["sh_coefficients"]=9
   cache["texels"]=int(cache.get("probe_count",0))
   def ptr source=cache.get("source",0)
   def f64 middle=float(cache.get("res",0))*load64_f64(source,16)*0.5
   _=scroll(cache,load64_f64(source,24)+middle,load64_f64(source,32)+middle,load64_f64(source,40)+middle)
}

fn _hash(int i) int {
   mut int x=(i*1664525+1013904223)&0xffffffff
   x=(x^(x>>16))*2246822519
   x=(x^(x>>13))*3266489917
   (x^(x>>16))&0x7fffffff
}

fn _rand(int key) f64 { float(_hash(key)&0xffff)/65535.0 }

fn _deposit(ptr flux,int r,int x,int y,int z,list color,f64 weight) {
   if x<0 || y<0 || z<0 || x>=r || y>=r || z>=r { return }
   def ptr p=flux+16*_idx(r,x,y,z)
   for c in range(3) {
      store32_f32(p,float(load32_f32(p,4*c))+weight*float(color.get(c,0.0)),4*c)
   }
   store32_f32(p,float(load32_f32(p,12))+weight,12)
}

fn _photon_index(ptr flux,int r,int visits) ptr {
   ;; At most one unique occupied cell per successful deposit. The payload
   ;; is the original dense grid index; RGB sums and kernel stay identical.
   if visits<=0 { return 0 }
   def ptr points=zalloc(32*visits)
   if !points { return 0 }
   mut int n=0
   for i in range(r*r*r) {
      if load32_f32(flux+16*i,12)<=0.0 { continue }
      ;; Explicit integer coordinates before conversion to f64: a float
      ;; context can otherwise make division produce fractional grid cells.
      def int x=i%r,y=int(i/r)%r,z=int(i/(r*r))
      tri.write_f(points,4*n,float(x))
      tri.write_f(points,4*n+1,float(y))
      tri.write_f(points,4*n+2,float(z))
      tri.write_f(points,4*n+3,float(i))
      n+=1
   }
   def ptr index=kd.create(points,n)
   free(points)
   index
}

fn _photons(dict cache,bool spatial) {
   def ptr source=cache.get("source",0),tree=cache.get("tree",0)
   if !tree { return }
   def int r=int(cache.get("res",0))
   def ptr flux=zalloc(r*r*r*16)
   if !flux { return }
   def f64 h=load64_f64(source,16)
   def f64 ox=load64_f64(source,24),oy=load64_f64(source,32),oz=load64_f64(source,40)
   def f64 mid_x=ox+0.5*float(r)*h,mid_y=oy+0.5*float(r)*h,mid_z=oz+0.5*float(r)*h
   def f64 span=float(r)*h
   def ptr hit=zalloc(64)
   if !hit { free(flux) return }
   mut int visits=0,second_hits=0
   for i in range(PHOTONS) {
      ;; Project deterministic low-discrepancy photons inward from all six
      ;; faces of an enclosing emitter cube; real BVH hits and two bounces.
      def int axis=i%3,side=(i/3)&1
      def f64 face_side=side==0 ? -1.0 : 1.0
      def f64 a=(_rand(i*7+19)-0.5)*span
      def f64 b=(_rand(i*13+37)-0.5)*span
      mut f64 px=mid_x+(axis==0 ? face_side*span : axis==1 ? a : b)
      mut f64 py=mid_y+(axis==1 ? face_side*span : axis==2 ? a : b)
      mut f64 pz=mid_z+(axis==2 ? face_side*span : axis==0 ? a : b)
      ;; Every fourth path emits from a point source within the object's
      ;; bounds. This captures genuine interreflection in enclosed geometry
      ;; where exterior sky photons mostly reflect away from the surface.
      if i%4==0 {
         px=mid_x+0.12*span*(_rand(i*19+3)-0.5)
         py=mid_y+0.12*span*(_rand(i*23+5)-0.5)
         pz=mid_z+0.12*span*(_rand(i*29+7)-0.5)
      }
      def dir=_norm(mid_x+(_rand(i*17+2)-0.5)*span*0.8-px,
         mid_y+(_rand(i*31+5)-0.5)*span*0.8-py,
         mid_z+(_rand(i*23+11)-0.5)*span*0.8-pz)
      mut f64 dx=float(dir[0]),dy=float(dir[1]),dz=float(dir[2])
      mut f64 energy=1.0
      for bounce in range(2) {
         if !ray.hit(hit,tree,px,py,pz,dx,dy,dz,span*4.0) { break }
         def f64 t=tri.read_f(hit,0)
         px+=dx*t py+=dy*t pz+=dz*t
         def int x=int((px-ox)/h),y=int((py-oy)/h),z=int((pz-oz)/h)
         if x>=0 && y>=0 && z>=0 && x<r && y<r && z<r {
            def color=_nearest_color(source,x,y,z,2)
            _deposit(flux,r,x,y,z,color,energy)
            visits+=1
            if bounce==1 { second_hits+=1 }
         }
         def f64 nx=tri.read_f(hit,1),ny=tri.read_f(hit,2),nz=tri.read_f(hit,3)
         ;; Cosine hemisphere oriented to the hit normal. Reject backfacing
         ;; bounce directions deterministically, offset to avoid self-hits.
         def f64 u=2.0*PI*_rand(i*29+bounce*101+3)
         def f64 v=_rand(i*47+bounce*73+9)
         def f64 sx=sqrt(v)*cos(u),sy=sqrt(v)*sin(u),sz=sqrt(1.0-v)
         def tangent=_norm(-ny,nx,0.1)
         def bitangent=_norm(ny*float(tangent[2])-nz*float(tangent[1]),
            nz*float(tangent[0])-nx*float(tangent[2]),
            nx*float(tangent[1])-ny*float(tangent[0]))
         dx=nx*sz+sx*float(tangent[0])+sy*float(bitangent[0])
         dy=ny*sz+sx*float(tangent[1])+sy*float(bitangent[1])
         dz=nz*sz+sx*float(tangent[2])+sy*float(bitangent[2])
         px+=nx*h*0.02 py+=ny*h*0.02 pz+=nz*h*0.02
         energy*=0.45
      }
   }
   free(hit)
   cache["data"]=flux cache["photon_paths"]=PHOTONS
   cache["photon_hits"]=visits cache["photon_second_hits"]=second_hits
   cache["texels"]=r*r*r
   if spatial {
      def ptr index=_photon_index(flux,r,visits)
      cache["data2"]=index
      cache["photon_kd_points"]=kd.point_count(index)
   }
}

fn _prt(dict cache,bool spatial) {
   def ptr source=cache.get("source",0),tree=cache.get("tree",0)
   if !tree { return }
   def int r=int(cache.get("res",0))
   def ptr coeff=zalloc(r*r*r*9*4)
   if !coeff { return }
   mut ptr index=spatial ? bsp.create(tree) : 0
   def ptr work=index ? zalloc(24) : 0
   if index && !work { bsp.release(index) index=0 }
   def f64 h=load64_f64(source,16)
   def f64 ox=load64_f64(source,24),oy=load64_f64(source,32),oz=load64_f64(source,40)
   mut int count=0,blocked=0
   for z in range(r) { for y in range(r) { for x in range(r) {
            if !_occupied(source,x,y,z) { continue }
            def normal=_normal(source,x,y,z)
            def f64 nx=float(normal[0]),ny=float(normal[1]),nz=float(normal[2])
            def f64 px=ox+(float(x)+0.5)*h+0.06*h*nx
            def f64 py=oy+(float(y)+0.5)*h+0.06*h*ny
            def f64 pz=oz+(float(z)+0.5)*h+0.06*h*nz
            for s in range(PRT_DIRS) {
               ;; Golden-angle stratification, full sphere, cosine-weighted by
               ;; the surface normal. Transfer is geometry-only and may be relit.
               def f64 zz=1.0-2.0*(float(s)+0.5)/float(PRT_DIRS)
               def f64 angle=2.399963229728653*float(s)
               def f64 rr=sqrt(max(0.0,1.0-zz*zz))
               def f64 dx=rr*cos(angle),dy=rr*sin(angle),dz=zz
               def f64 cosine=max(0.0,nx*dx+ny*dy+nz*dz)
               if cosine<=0.0 { continue }
               count+=1
               def bool occluded=index ? bsp.hit(0,index,tree,work,px,py,pz,dx,dy,dz,h*float(r)*4.0,true) :
               ray.hit(0,tree,px,py,pz,dx,dy,dz,h*float(r)*4.0,true)
               if occluded {
                  blocked+=1
                  continue
               }
               def basis=_basis(dx,dy,dz)
               for k in range(9) {
                  def int off=4*(9*_idx(r,x,y,z)+k)
                  store32_f32(coeff,float(load32_f32(coeff,off))+
                     cosine*float(basis[k])*(4.0*PI/float(PRT_DIRS)),off)
               }
            }
         } } }
   cache["data"]=coeff cache["sh_coefficients"]=9
   cache["prt_visibility_rays"]=count cache["prt_occluded"]=blocked
   cache["texels"]=r*r*r
   if index {
      cache["prt_bsp_nodes"]=bsp.nodes(index)
      cache["prt_bsp_oblique_nodes"]=bsp.oblique_nodes(index)
      cache["prt_bsp_tests"]=int(tri.read_f(work,2))
      free(work) bsp.release(index)
   }
}

fn create(ptr source,ptr tree,str mode,bool spatial=true) dict {
   "Caches one real static-light transport representation per object.
   The caller retains the source atlas and any BVH until release.
   Disable spatial indexing to compare against the original grid/BVH paths."
   if !_valid(source) || !mode_valid(mode) || mode=="off" || mode=="planar" || mode=="specular" { return {} }
   if (mode=="photons" || mode=="prt") && !tree { return {} }
   mut dict result={"mode":mode,"source":source,"tree":tree,
      "res":int(load32(source,8)),"data":0,"data2":0,
      "texels":0,"surface_cards":0,"lightmap_texels":0,
      "probe_count":0,"sh_coefficients":0,
      "photon_paths":0,"photon_hits":0,"photon_second_hits":0,
      "prt_visibility_rays":0,"prt_occluded":0}
   if mode=="cards" { _charts(result,true) }
   elif mode=="lightmap" { _charts(result,false) }
   elif mode=="probes" { _probes(result) }
   elif mode=="photons" { _photons(result,spatial) }
   elif mode=="prt" { _prt(result,spatial) }
   if !result.get("data",0) { return {} }
   result
}

fn release(dict cache) bool {
   if !is_dict(cache) { return false }
   mut bool had=false
   def ptr a=cache.get("data",0),b=cache.get("data2",0)
   if a { free(a) cache["data"]=0 had=true }
   if b { free(b) cache["data2"]=0 had=true }
   cache["source"]=0 cache["tree"]=0
   had
}

fn _lightmap_sample(dict cache,int x,int y,int z) list {
   def ptr chart=cache.get("data",0)
   def int r=int(cache.get("res",0))
   def ptr src=cache.get("source",0)
   def normal=_normal(src,x,y,z)
   def f64 ax=abs(float(normal[0])),ay=abs(float(normal[1])),az=abs(float(normal[2]))
   def int axis=ax>=ay && ax>=az ? 0 : ay>=az ? 1 : 2
   mut f64 rr,gg,bb,weight=0.0,0.0,0.0,0.0
   ;; Nine-tap 2D bilinear lightmap filter. The UV chart samples remain
   ;; bounded to their own 2D projection; no crossing material/space axes.
   for dv in range(-1,2) { for du in range(-1,2) {
         def int u=axis==0 ? clamp(y+du,0,r-1) : clamp(x+du,0,r-1)
         def int v=axis==2 ? clamp(y+dv,0,r-1) : clamp(z+dv,0,r-1)
         def col=_chart_color(chart,axis*r*r+u+r*v)
         def f64 w=du==0 && dv==0 ? 4.0 : du==0 || dv==0 ? 2.0 : 1.0
         rr+=float(col[0])*w gg+=float(col[1])*w bb+=float(col[2])*w weight+=w
      } }
   [rr/max(weight,1.0),gg/max(weight,1.0),bb/max(weight,1.0)]
}

fn _card_sample(dict cache,int x,int y,int z) list {
   def ptr src=cache.get("source",0),chart=cache.get("data",0)
   def int r=int(cache.get("res",0))
   mut f64 rr,gg,bb,w=0.0,0.0,0.0,0.0
   for face in range(6) {
      def int axis=int(face/2),side=face&1
      def int dx=axis==0 ? (side==0 ? -1 : 1) : 0
      def int dy=axis==1 ? (side==0 ? -1 : 1) : 0
      def int dz=axis==2 ? (side==0 ? -1 : 1) : 0
      if _occupied(src,x+dx,y+dy,z+dz) { continue }
      def color=_chart_color(chart,_channel(face,x,y,z,r))
      rr+=float(color[0]) gg+=float(color[1]) bb+=float(color[2]) w+=1.0
   }
   if w<=0.0 { return _color(src,x,y,z) }
   [rr/w,gg/w,bb/w]
}

fn _sh_probe(ptr probes,int dim,f64 step,list origin,f64 x,f64 y,f64 z,list normal) list {
   def int ox=int(origin[0]),oy=int(origin[1]),oz=int(origin[2])
   def f64 px=clamp((x+0.5)/step-0.5-float(ox),0.0,float(dim-1))
   def f64 py=clamp((y+0.5)/step-0.5-float(oy),0.0,float(dim-1))
   def f64 pz=clamp((z+0.5)/step-0.5-float(oz),0.0,float(dim-1))
   def int ix=int(px),iy=int(py),iz=int(pz)
   def f64 fx=px-float(ix),fy=py-float(iy),fz=pz-float(iz)
   def basis=_basis(float(normal[0]),float(normal[1]),float(normal[2]))
   mut f64 rr,gg,bb=0.0,0.0,0.0
   for oct in range(8) {
      def int xx=min(dim-1,ix+(oct&1))
      def int yy=min(dim-1,iy+((oct>>1)&1))
      def int zz=min(dim-1,iz+((oct>>2)&1))
      def f64 wx=(oct&1)==0 ? 1.0-fx : fx
      def f64 wy=(oct&2)==0 ? 1.0-fy : fy
      def f64 wz=(oct&4)==0 ? 1.0-fz : fz
      def f64 w=wx*wy*wz
      if w<=0.0 { continue }
      def ptr probe=_probe_slot(probes,dim,xx+ox,yy+oy,zz+oz)
      for k in range(9) {
         rr+=w*float(load32_f32(probe,12*k))*float(basis[k])
         gg+=w*float(load32_f32(probe,12*k+4))*float(basis[k])
         bb+=w*float(load32_f32(probe,12*k+8))*float(basis[k])
      }
   }
   [max(0.0,rr),max(0.0,gg),max(0.0,bb)]
}

fn _probe_sample(dict cache,int x,int y,int z,int pixels) list {
   def ptr source=cache.get("source",0)
   def f64 r=float(cache.get("res",0))
   def normal=_normal(source,x,y,z)
   def f64 fs=r/float(PROBE_FINE),cs=r*2.0/float(PROBE_COARSE)
   def list origin=cache.get("probe_fine_origin",[])
   ;; Fade across the outer fine-probe cell, leaving only coarse data outside
   ;; the fine window. A fixed world-space rank tile avoids temporal noise.
   def f64 px=(float(x)+0.5)/fs-float(origin[0])
   def f64 py=(float(y)+0.5)/fs-float(origin[1])
   def f64 pz=(float(z)+0.5)/fs-float(origin[2])
   def f64 edge=min(min(px,float(PROBE_FINE)-px),min(min(py,float(PROBE_FINE)-py),min(pz,float(PROBE_FINE)-pz)))
   def bool near=clipmap_level(pixels)*clamp(edge,0.0,1.0)>_blue(x,y,z)
   _sh_probe(near ? cache.get("data2",0) : cache.get("data",0),
      near ? PROBE_FINE : PROBE_COARSE,near ? fs : cs,
      near ? origin : cache.get("probe_coarse_origin",[]),float(x),float(y),float(z),normal)
}

fn _photon_sample(dict cache,int x,int y,int z,ptr work) list {
   def int r=int(cache.get("res",0))
   def ptr photons=cache.get("data",0)
   mut f64 rr,gg,bb=0.0,0.0,0.0
   def ptr index=cache.get("data2",0)
   if index && work {
      def int n=kd.radius(index,work,PHOTON_NEIGHBORS,float(x),float(y),float(z),5.0,work+8*PHOTON_NEIGHBORS)
      ;; Match the original dz/dy/dx accumulation order exactly. A unique
      ;; integer-grid cell is stored once, so the 57-slot bound is exact.
      for i in range(1,n) {
         def f64 value=tri.read_f(work,i)
         mut int j=i
         while j>0 && tri.read_f(work,j-1)>value {
            tri.write_f(work,j,tri.read_f(work,j-1)) j-=1
         }
         tri.write_f(work,j,value)
      }
      for i in range(n) {
         def int k=int(tri.read_f(work,i))
         def int dx=k%r-x,dy=int(k/r)%r-y,dz=int(k/(r*r))-z
         def f64 w=1.0/(1.0+float(dx*dx+dy*dy+dz*dz))
         def ptr p=photons+16*k
         rr+=w*float(load32_f32(p,0)) gg+=w*float(load32_f32(p,4))
         bb+=w*float(load32_f32(p,8))
      }
   } else { for dz in range(-2,3) { for dy in range(-2,3) { for dx in range(-2,3) {
               def int xx=x+dx,yy=y+dy,zz=z+dz
               if xx<0 || yy<0 || zz<0 || xx>=r || yy>=r || zz>=r { continue }
               def f64 d2=float(dx*dx+dy*dy+dz*dz)
               if d2>5.0 { continue }
               def ptr p=photons+16*_idx(r,xx,yy,zz)
               def f64 w=1.0/(1.0+d2)
               rr+=w*float(load32_f32(p,0)) gg+=w*float(load32_f32(p,4))
               bb+=w*float(load32_f32(p,8))
            } } } }
   ;; Photon *density*, not the mean of hit colors: each emitted photon owns
   ;; 128/PHOTONS normalized units of source power, accumulated with a compact
   ;; 2-cell spatial kernel and divided by its disk footprint. An occluder
   ;; changes deposited flux and therefore the receiver's illumination.
   def f64 norm=float(PHOTONS)*PI*4.0/128.0
   [clamp(rr/norm,0.0,1.0),clamp(gg/norm,0.0,1.0),clamp(bb/norm,0.0,1.0)]
}

fn _prt_sample(dict cache,int x,int y,int z,list sun) list {
   def ptr src=cache.get("source",0),p=cache.get("data",0)
   def int r=int(cache.get("res",0))
   def normal=_norm(float(sun.get(0,0.0)),float(sun.get(1,1.0)),float(sun.get(2,0.0)))
   def basis=_basis(float(normal[0]),float(normal[1]),float(normal[2]))
   mut f64 transfer=0.0
   for k in range(9) {
      transfer+=float(load32_f32(p,4*(9*_idx(r,x,y,z)+k)))*float(basis[k])
   }
   def albedo=_color(src,x,y,z)
   def f64 energy=clamp(transfer*2.7,0.0,1.5)
   [float(albedo[0])*energy,float(albedo[1])*energy,float(albedo[2])*energy]
}

fn bake(dict cache,int pixels=384,list sun=[0.35,0.85,0.4]) ptr {
   "Returns a NEW owned shader-compatible 3D irradiance atlas. Source
   is borrowed ; caller owns this output and may rebake probe transitions or
   PRT sky direction with no source transport recalc / no ray re-tracing."
   if !is_dict(cache) || !cache.get("data",0) { return 0 }
   def ptr src=cache.get("source",0)
   if !_valid(src) { return 0 }
   def int r=int(cache.get("res",0))
   def int w=int(load32(src,0)),h=int(load32(src,4))
   def ptr out=zalloc(48+4*w*h)
   if !out { return 0 }
   memcpy(out,src,48)
   def str mode=to_str(cache.get("mode",""))
   def ptr work=mode=="photons" && cache.get("data2",0) ? zalloc(8*(PHOTON_NEIGHBORS+1)) : 0
   mut int queries=0
   for z in range(r) { for y in range(r) { for x in range(r) {
            def int color=_packed(src,x,y,z)
            if (color&0xff000000)==0 { continue }
            mut list rgb=[0.0,0.0,0.0]
            if mode=="cards" { rgb=_card_sample(cache,x,y,z) }
            elif mode=="lightmap" { rgb=_lightmap_sample(cache,x,y,z) }
            elif mode=="probes" { rgb=_probe_sample(cache,x,y,z,pixels) }
            elif mode=="photons" { rgb=_photon_sample(cache,x,y,z,work) if work { queries+=1 } }
            elif mode=="prt" { rgb=_prt_sample(cache,x,y,z,sun) }
            def int red=int(255.0*sqrt(clamp(float(rgb.get(0,0.0)),0.0,1.0))+0.5)
            def int green=int(255.0*sqrt(clamp(float(rgb.get(1,0.0)),0.0,1.0))+0.5)
            def int blue=int(255.0*sqrt(clamp(float(rgb.get(2,0.0)),0.0,1.0))+0.5)
            store32(out+48,(color&0xff000000)|red|(green<<8)|(blue<<16),_src_off(src,x,y,z))
         } } }
   if work {
      cache["photon_kd_queries"]=queries
      cache["photon_kd_tests"]=int(tri.read_f(work,PHOTON_NEIGHBORS))
      free(work)
   }
   out
}
