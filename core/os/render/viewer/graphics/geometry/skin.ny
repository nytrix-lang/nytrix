;; Immutable bind geometry and skin sidecars with a copied joint palette.
;; The CPU implementation is the conservative fallback for the mesh shader.
module core.os.render.viewer.graphics.geometry.skin(create,release,bind_vertices,joints,weights,pose,joint_count,vertex_count,set_pose,scene_pose_safe,deform,dirty)
use core
use core.math (sqrt)

def int _header=64

fn release(ptr p) { if p { free(p) } }

fn vertex_count(ptr p) int { p ? int(load32(p,0)) : 0 }

fn joint_count(ptr p) int { p ? int(load32(p,4)) : 0 }

fn bind_vertices(ptr p) ptr { p ? ptr_add(p,_header) : 0 }

fn joints(ptr p) ptr { p ? ptr_add(p,int(load32(p,8))) : 0 }

fn weights(ptr p) ptr { p ? ptr_add(p,int(load32(p,12))) : 0 }

fn pose(ptr p) ptr { p ? ptr_add(p,int(load32(p,16))) : 0 }

fn dirty(ptr p) bool { p && load32(p,20)!=0 }

fn create(ptr bind,ptr ids,ptr ws,int vcnt,int jcnt) ptr {
   "Copy the bind vertices and four u32 joint IDs / four f32 weights per vertex. The initial pose is identity."
   if !bind || !ids || !ws || vcnt<1 || vcnt>1048576 || jcnt<1 || jcnt>256 { return 0 }
   mut int v=0
   mut f64 max_position=0.0
   mut f64 max_normal=0.0
   while v<vcnt {
      mut int k=0
      while k<4 {
         def f64 w=load32_f32(ws,v*16+k*4)
         def int j=load32(ids,v*16+k*4)
         if !(w>=0.0 && w<=1e6) || (w>0.000001 && (j<0 || j>=jcnt)) { return 0 }
         k+=1
      }
      k=0
      while k<16 {
         ;; Color and texture index are integer words; other attributes
         ;; must be finite before entering either deformation path.
         if k!=5 && k!=15 {
            def f64 value=abs(load32_f32(bind,v*64+k*4))
            if !(value<=1e12) { return 0 }
            if k<3 { max_position=max(max_position,value) }
            if k>=6 && k<9 { max_normal=max(max_normal,value) }
         }
         k+=1
      }
      v+=1
   }
   def int jo=_header+vcnt*64
   def int wo=jo+vcnt*16
   def int po=wo+vcnt*16
   def ptr p=zalloc(po+jcnt*64)
   if !p { return 0 }
   store32(p,vcnt,0) store32(p,jcnt,4) store32(p,jo,8) store32(p,wo,12) store32(p,po,16)
   store32(p,1,20)
   store32_f32(p,max_position*1.000001,24)
   store32_f32(p,max_normal*1.000001,28)
   memcpy(bind_vertices(p),bind,vcnt*64)
   memcpy(joints(p),ids,vcnt*16)
   memcpy(weights(p),ws,vcnt*16)
   def ptr matrices=pose(p)
   v=0
   while v<jcnt {
      store32_f32(matrices,1.0,v*64)
      store32_f32(matrices,1.0,v*64+20)
      store32_f32(matrices,1.0,v*64+40)
      store32_f32(matrices,1.0,v*64+60)
      v+=1
   }
   p
}

fn set_pose(ptr p,ptr matrices,int count) bool {
   "Validate and copy an affine column-major joint palette. Invalid poses leave the previous pose unchanged."
   if !p || !matrices || count!=joint_count(p) { return false }
   mut int i=0
   while i<count {
      mut int k=0
      while k<16 {
         def f64 v=load32_f32(matrices,i*64+k*4)
         if !(abs(v)<=1e12) { return false }
         if (k==3 || k==7 || k==11) && abs(v)>0.000001 { return false }
         if k==15 && abs(v-1.0)>0.000001 { return false }
         k+=1
      }
      i+=1
   }
   memcpy(pose(p),matrices,count*64)
   store32(p,1,20)
   true
}

fn scene_pose_safe(ptr p) bool {
   "Respect the legacy glTF CPU skin's finite-coordinate range. Bound every convex weighted transform by the maximum absolute bind position/normal, without per-vertex work."
   if !p { return false }
   def f64 pos=load32_f32(p,24)
   def f64 normal=load32_f32(p,28)
   def ptr matrices=pose(p)
   mut int i=0
   while i<joint_count(p) {
      mut int r=0
      while r<3 {
         def int off=i*64+r*4
         def f64 bound=abs(load32_f32(matrices,off))+abs(load32_f32(matrices,off+16))+abs(load32_f32(matrices,off+32))
         if !(bound*pos+abs(load32_f32(matrices,off+48))<999999.0 && bound*normal*2.0<999999.0) { return false }
         r+=1
      }
      i+=1
   }
   true
}

fn deform(ptr p,ptr out,bool scene=false) bool {
   "Deform positions, normals and tangent directions; all UV, color and material words are copied unchanged.
   scene follows meshlet.skin.mesh.glsl for loaded glTF skins: authored tangents and their sign stay static."
   if !p || !out { return false }
   if !dirty(p) { return true }
   def int count=vertex_count(p)
   def ptr src=bind_vertices(p)
   def ptr ids=joints(p)
   def ptr ws=weights(p)
   def ptr mats=pose(p)
   memcpy(out,src,count*64)
   mut int v=0
   while v<count {
      def int side=v*16
      def int base=v*64
      mut f64 sum=0.0
      mut int k=0
      while k<4 {
         def f64 w=load32_f32(ws,side+k*4)
         if w>0.000001 { sum+=w }
         k+=1
      }
      if sum>0.000001 {
         ;; Blend the four bones once; a walk per matrix element cost most
         ;; of the frame where the processor skins the player (OpenGL).
         mut f64 a=0.0,b=0.0,c=0.0,d=0.0,e=0.0,f=0.0,g=0.0,h=0.0,ii=0.0,mx=0.0,my=0.0,mz=0.0
         k=0
         while k<4 {
            def f64 w=load32_f32(ws,side+k*4)
            if w>0.000001 {
               def ptr bone=mats+load32(ids,side+k*4)*64
               def f64 share=w/sum
               a+=load32_f32(bone,0)*share
               d+=load32_f32(bone,4)*share
               g+=load32_f32(bone,8)*share
               b+=load32_f32(bone,16)*share
               e+=load32_f32(bone,20)*share
               h+=load32_f32(bone,24)*share
               c+=load32_f32(bone,32)*share
               f+=load32_f32(bone,36)*share
               ii+=load32_f32(bone,40)*share
               mx+=load32_f32(bone,48)*share
               my+=load32_f32(bone,52)*share
               mz+=load32_f32(bone,56)*share
            }
            k+=1
         }
         def f64 x=load32_f32(src,base)
         def f64 y=load32_f32(src,base+4)
         def f64 z=load32_f32(src,base+8)
         store32_f32(out,a*x+b*y+c*z+mx,base)
         store32_f32(out,d*x+e*y+f*z+my,base+4)
         store32_f32(out,g*x+h*y+ii*z+mz,base+8)
         ;; Match glTF's weighted linear normal transform; normalize only
         ;; nonzero directions, preserving degenerate authored normals.
         mut int off=24
         while off<=(scene ? 24 : 36) {
            def f64 nx=load32_f32(src,base+off)
            def f64 ny=load32_f32(src,base+off+4)
            def f64 nz=load32_f32(src,base+off+8)
            def f64 tx=a*nx+b*ny+c*nz
            def f64 ty=d*nx+e*ny+f*nz
            def f64 tz=g*nx+h*ny+ii*nz
            def f64 len=sqrt(tx*tx+ty*ty+tz*tz)
            if len>0.000001 && len<1e30 {
               store32_f32(out,tx/len,base+off)
               store32_f32(out,ty/len,base+off+4)
               store32_f32(out,tz/len,base+off+8)
            }
            off+=12
         }
         def f64 det=a*(e*ii-f*h)-b*(d*ii-f*g)+c*(d*h-e*g)
         if det<0.0 && !scene { store32_f32(out,-load32_f32(src,base+48),base+48) }
      }
      v+=1
   }
   store32(p,0,20)
   true
}
