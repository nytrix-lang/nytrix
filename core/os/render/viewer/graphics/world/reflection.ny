;; Static reflected radiance captured against the authored BVH. The captured
;; directional probes and mirror-plane image share the existing reflection
;; sampler slot but use separate magic-tagged RGBA8 layouts.
;; Misses carry alpha zero so environment/SSR fallback remains available.
module core.os.render.viewer.graphics.world.reflection(specular,planar,plane)
use core
use core.math (sqrt,sin,cos,floor)
use core.math.physics.bvh as tri
use core.os.render.viewer.graphics.trace.rays as ray

def f64 PI=3.141592653589793
def int PROBE_W=128
def int PROBE_H=33
def int PLANE_W=64
def int PLANE_H=65

fn _valid(ptr source,ptr tree) bool {
   if !source || !tree { return false }
   def int r=int(load32(source,8)),t=int(load32(source,12))
   r>=2 && r<=64 && t>=1 && t<=8 && t*t>=r &&
   int(load32(source,0))==t*r && int(load32(source,4))==r*int((r+t-1)/t) &&
   load64_f64(source,16)>1e-12
}

fn _texel(ptr source,int x,int y,int z) int {
   def int r=int(load32(source,8)),t=int(load32(source,12))
   if x<0 || y<0 || z<0 || x>=r || y>=r || z>=r { return 0 }
   int(load32(source+48,4*(x+(z%t)*r+int(load32(source,0))*(y+int(z/t)*r))))
}

fn _capture(ptr source,ptr tree,ptr hit,list p,list d) int {
   def f64 h=load64_f64(source,16),span=h*float(load32(source,8))
   if !ray.hit(hit,tree,float(p[0]),float(p[1]),float(p[2]),float(d[0]),float(d[1]),float(d[2]),span*8.0) { return 0 }
   def f64 t=tri.read_f(hit,0)
   def int x=int(floor((float(p[0])+t*float(d[0])-load64_f64(source,24))/h))
   def int y=int(floor((float(p[1])+t*float(d[1])-load64_f64(source,32))/h))
   def int z=int(floor((float(p[2])+t*float(d[2])-load64_f64(source,40))/h))
   def int c=_texel(source,x,y,z)
   if (c&0xff000000)!=0 { return c|0xff000000 }
   ;; A triangle can sit exactly on a voxel boundary. Recover the closest
   ;; occupied radiance cell without losing the actual ray intersection.
   for axis in range(3) {
      for side in [-1,1] {
         def int v=_texel(source,x+(axis==0 ? side : 0),y+(axis==1 ? side : 0),z+(axis==2 ? side : 0))
         if (v&0xff000000)!=0 { return v|0xff000000 }
      }
   }
   ;; Conservative material-albedo fallback for subvoxel triangles.
   int(tri.read_f(hit,4))&0x00ffffff|0xff000000
}

fn specular(ptr source,ptr tree) dict {
   if !_valid(source,tree) { return {} }
   def ptr pixels=zalloc(PROBE_W*PROBE_H*4),hit=malloc(5*8)
   if !pixels || !hit { if pixels { free(pixels) } if hit { free(hit) } return {} }
   store32(pixels,0x01505357,0) ;; WSP1
   def f64 span=load64_f64(source,16)*float(load32(source,8))
   mut int hits=0
   for probe in range(8) {
      def p=[load64_f64(source,24)+span*(0.25+0.5*float(probe&1)),
         load64_f64(source,32)+span*(0.25+0.5*float((probe>>1)&1)),
         load64_f64(source,40)+span*(0.25+0.5*float((probe>>2)&1))]
      for y in range(16) {
         def f64 theta=PI*(float(y)+0.5)/16.0
         for x in range(32) {
            def f64 phi=2.0*PI*((float(x)+0.5)/32.0-0.5)
            def d=[cos(phi)*sin(theta),cos(theta),sin(phi)*sin(theta)]
            def int c=_capture(source,tree,hit,p,d)
            if c!=0 { hits+=1 }
            store32(pixels,c,4*(x+(probe%4)*32+PROBE_W*(1+y+int(probe/4)*16)))
         }
      }
   }
   free(hit)
   {"mode":"specular","pixels":pixels,"width":PROBE_W,"height":PROBE_H,
      "probe_count":8,"capture_rays":4096,"capture_hits":hits}
}

fn plane(dict doc,ptr tree) dict {
   ;; One authored, axis-aligned mirror plane. Without an override, use the
   ;; lowest horizontal surface of the model (ground plane convention).
   def extras=doc.get("extras",{})
   if is_dict(extras) && extras.contains("nytrixPlanarReflection") {
      def p=extras.get("nytrixPlanarReflection",{})
      if !is_dict(p) || !p.contains("coordinate") { return {} }
      def int axis=int(p.get("axis",1))
      if axis<0 || axis>2 { return {} }
      return {"axis":axis,"coordinate":float(p.get("coordinate",0.0))}
   }
   {"axis":1,"coordinate":tri.read_f(tree,tri.BVH_ROOT+1)}
}

fn planar(ptr source,ptr tree,int axis,f64 coordinate,list eye) dict {
   if !_valid(source,tree) || axis<0 || axis>2 || eye.len<3 { return {} }
   def f64 h=load64_f64(source,16),span=h*float(load32(source,8))
   def f64 f=(coordinate-load64_f64(source,24+axis*8))/span
   if f<0.0 || f>1.0 || abs(float(eye[axis])-coordinate)<h*0.001 { return {} }
   def ptr pixels=zalloc(PLANE_W*PLANE_H*4),hit=malloc(5*8)
   if !pixels || !hit { if pixels { free(pixels) } if hit { free(hit) } return {} }
   def int side=float(eye[axis])>coordinate ? 1 : -1
   def int packed=int(f*65535.0+0.5)
   store32(pixels,0x014c5057,0) ;; WPL1
   store32(pixels,axis|((packed&255)<<8)|((packed>>8)<<16)|((side>0 ? 1 : 0)<<24),4)
   def int a=(axis+1)%3,b=(axis+2)%3
   mut int hits=0
   mut list p=[0.0,0.0,0.0]
   p[axis]=coordinate
   for y in range(64) {
      p[b]=load64_f64(source,24+b*8)+span*(float(y)+0.5)/64.0
      for x in range(64) {
         p[a]=load64_f64(source,24+a*8)+span*(float(x)+0.5)/64.0
         ;; A ray from the mirrored eye through each plane point is the
         ;; physically reflected view ray. Offset only its launch point.
         def f64 dx=float(p[0])-float(eye[0]),dy=float(p[1])-float(eye[1]),dz=float(p[2])-float(eye[2])
         def f64 len=sqrt(dx*dx+dy*dy+dz*dz)
         def d=[dx/len,dy/len,dz/len]
         d[axis]=-float(d[axis])
         p[axis]=coordinate+float(side)*h*0.002
         def int c=_capture(source,tree,hit,p,d)
         p[axis]=coordinate
         if c!=0 { hits+=1 }
         store32(pixels,c,4*(x+PLANE_W*(y+1)))
      }
   }
   free(hit)
   {"mode":"planar","pixels":pixels,"width":PLANE_W,"height":PLANE_H,
      "axis":axis,"coordinate":coordinate,"capture_rays":4096,"capture_hits":hits}
}
