;; A bounded CPU tessellation fallback. Every patch retains the same finest
;; edge samples at every tier; transition cells fan into those exact samples.
;; Interior cells use the requested power-of-two stride without skirts.
module core.os.render.viewer.geometry.terrain(patch_size,patch_count,vertex_count,height,indices,index_count,create_mesh,build_field,mesh_from_field)
use core
use core.math (sin,cos,sqrt,abs)
use core.os.render.viewer.shared as vertex
use core.os.render as gfx

def int patch_size=16
def int patch_count=4
def int vertex_count=289

;; Seeded lattice noise. Work in a positive coordinate range over the
;; complete field and its one-sample halo so int() rounds down.
fn _hash(int seed,int x,int z) f64 {
   mut int h=(seed^(x*739393)^(z*19349663))&0xffffffff
   h=((h^(h>>16))*0x45d9f3b)&0xffffffff
   h=((h^(h>>16))*0x45d9f3b)&0xffffffff
   float(h^(h>>16))/4294967296.0
}

fn _smooth(f64 a,f64 b,f64 x) f64 {
   def f64 t=x<=a ? 0.0 : (x>=b ? 1.0 : (x-a)/(b-a))
   t*t*(3.0-2.0*t)
}

fn _noise(int seed,f64 x,f64 z) f64 {
   def int i=int(x),j=int(z)
   def f64 u=_smooth(0.0,1.0,x-float(i)),v=_smooth(0.0,1.0,z-float(j))
   def f64 a=_hash(seed,i,j),b=_hash(seed,i+1,j)
   def f64 c=_hash(seed,i,j+1),d=_hash(seed,i+1,j+1)
   def f64 lo=a+(b-a)*u
   lo+(c+(d-c)*u-lo)*v
}

fn _elevation(int seed,f64 x,f64 z,int style,f64 phase) f64 {
   ;; A winding drainage channel cuts through rotated, progressively finer
   ;; ridges. Keep the signed depth for the shallows in the colour pass.
   def f64 bend=8.5*sin(phase+z*0.095)+3.0*sin(phase*2.0-z*0.19)
   def f64 u=x-bend,v=z+4.0*cos(phase+x*0.13)
   def f64 broad=_noise(seed,8.0+u*0.052,8.0+v*0.052)
   def f64 ridge=1.0-abs(2.0*_noise(seed+1,12.0+(u+v)*0.073,12.0+(v-u)*0.073)-1.0)
   def f64 grain=_noise(seed+2,18.0+u*0.254,18.0+v*0.254)
   def f64 bank=abs(u)+2.4*(broad-0.5)
   def f64 shelf=_smooth(1.0,10.0,bank)
   def f64 relief=0.56*broad+0.35*ridge*ridge+0.09*grain
   if style==1 {
      def f64 crest=0.52*ridge+0.38*broad+0.10*grain
      return 0.32+6.65*crest*crest*(0.6+0.4*shelf)
   }
   if style==2 {
      def f64 h=4.0*_smooth(0.16,0.83,relief)*_smooth(2.0,12.0,bank)
      def f64 ledge=float(int(h))
      return 0.42+1.48*(ledge+_smooth(0.28,0.74,h-ledge))+0.46*grain
   }
   0.15+1.4*_smooth(0.0,4.0,bank)+shelf*(0.5+4.9*relief)
}

fn _surface(f64 y) f64 { y<0.92 ? 0.92 : y }

fn height(int seed,f64 x,f64 z,int style=0) f64 {
   _surface(_elevation(seed,x,z,style,6.283185307*_hash(seed,31,97)))
}

;; Palette values below use RGB, packed as ABGR only at the vertex boundary.
fn _mix(int a,int b,f64 t) int {
   def f64 s=1.0-t
   (int(float(a>>16)*s+float(b>>16)*t)<<16) |
   (int(float((a>>8)&255)*s+float((b>>8)&255)*t)<<8) |
   int(float(a&255)*s+float(b&255)*t)
}

fn _paint(int style,f64 y,f64 slope,f64 light,f64 fleck) int {
   mut int rgb=0
   if style==2 {
      rgb=_mix(0xd69b64,0xa44932,_smooth(0.7,3.8,y))
      rgb=_mix(rgb,0xffdb94,0.52*_smooth(0.6,0.95,cos(8.5*y))+0.35*_smooth(4.0,6.0,y))
   } elif y<0.92 {
      rgb=_mix(0x154667,0x52cdbf,_smooth(0.15,0.92,y))
      light=0.92+fleck*0.08
   } else {
      def f64 level=y+0.32*fleck
      rgb=_mix(0x215754,0xaec453,_smooth(1.25,4.8,level))
      def int sand=_mix(0x52cdbf,0xeed793,_smooth(0.92,1.28,y))
      rgb=_mix(sand,rgb,_smooth(1.28,1.95,y))
      def f64 stone=_smooth(0.08,0.35,slope)+(style==1 ? _smooth(2.3,3.8,level) : _smooth(4.0,5.6,level))
      rgb=_mix(rgb,style==1 ? 0x66768b : 0x99897a,stone>1.0 ? 1.0 : stone)
      rgb=_mix(rgb,0xf6faff,_smooth(3.75,4.75,level-2.6*slope)*(style==1 ? 1.0 : 0.36))
   }
   def int r=int(float(rgb>>16)*light)
   def int g=int(float((rgb>>8)&255)*light)
   def int b=int(float(rgb&255)*light)
   0xff000000|(b<<16)|(g<<8)|r
}

fn _field(int seed,int style,int x0,int z0,int size) ptr {
   def int pitch=size+2
   def ptr samples=malloc(pitch*pitch*8)
   if !samples { return 0 }
   defer { free(samples) }
   def ptr out=malloc(size*size*64)
   if !out { return 0 }
   def f64 phase=6.283185307*_hash(seed,31,97)
   for j in range(pitch) {
      for i in range(pitch) {
         store64_f64(samples,_elevation(seed,float(x0+i-1),float(z0+j-1),style,phase),8*(j*pitch+i))
      }
   }
   for j in range(size) {
      for i in range(size) {
         def ptr p=samples+8*((j+1)*pitch+i+1)
         def f64 raw=load64_f64(p,0),y=_surface(raw)
         def f64 w=_surface(load64_f64(p-8,0)),e=_surface(load64_f64(p+8,0))
         def f64 n=_surface(load64_f64(p-8*pitch,0)),s=_surface(load64_f64(p+8*pitch,0))
         def f64 dx=w-e,dz=n-s,inv=1.0/sqrt(dx*dx+4.0+dz*dz)
         def f64 fleck=_hash(seed,x0+i+32,z0+j+32)
         ;; Raking sunlight and local concavity give the unlit preview
         ;; depth even with the editor environment and shadows disabled.
         def f64 sun=(1.34-0.67*dx+0.31*dz)*inv
         def f64 shade=0.48+0.44*_smooth(-0.15,1.0,sun)+0.08*fleck-0.14*_smooth(0.0,1.5,w+e+n+s-4.0*y)
         def int color=_paint(style,raw,1.0-2.0*inv,shade,fleck)
         def f64 x=float(x0+i),z=float(z0+j)
         _=vertex.store_vertex64_typed(out,j*size+i,x,y,z,(x+32.0)/64.0,(z+32.0)/64.0,color,0,dx*inv,2.0*inv,dz*inv)
      }
   }
   out
}

fn build_field(int seed,int style=0) ptr {
   "One 65 by 65 grid shared by every patch and tier during construction. Caller frees."
   _field(seed,style,-32,-32,65)
}

fn _vertex(int x,int z) int { x+17*z }

fn _tri(ptr out,int n,int a,int b,int c) int {
   if out {
      store16(out,a,n*2)
      store16(out,b,(n+1)*2)
      store16(out,c,(n+2)*2)
   }
   n+3
}

fn _contrast(ptr a,ptr b) f64 {
   ;; Prefer diagonals along a contour. Colour also separates shallows
   ;; from deep water, where the surface itself is perfectly flat.
   def f64 dy=load32_f32(a,4)-load32_f32(b,4)
   def int dr=int(load8(a,20))-int(load8(b,20))
   def int dg=int(load8(a,21))-int(load8(b,21))
   def int db=int(load8(a,22))-int(load8(b,22))
   dy*dy*16384.0+float(dr*dr+dg*dg+db*db)
}

fn indices(ptr out,int step,ptr vertices=0) int {
   "Write up to 1536 u16 indices; returns count. Null out counts only."
   if step!=1 && step!=2 && step!=4 { return 0 }
   mut int n=0
   mut int z=0
   while z<16 {
      mut int x=0
      while x<16 {
         if step==1 || (x>0 && z>0 && x+step<16 && z+step<16) {
            def int a=_vertex(x,z),b=_vertex(x,z+step)
            def int c=_vertex(x+step,z+step),d=_vertex(x+step,z)
            if vertices && _contrast(vertices+64*b,vertices+64*d)<_contrast(vertices+64*a,vertices+64*c) {
               n=_tri(out,n,a,b,d)
               n=_tri(out,n,b,c,d)
            } else {
               n=_tri(out,n,a,b,c)
               n=_tri(out,n,a,c,d)
            }
         } else {
            def int mid=_vertex(x+int(step/2),z+int(step/2))
            ;; Walk the four edges in upward-facing winding. Only a patch
            ;; border is divided into unit segments; interior edges agree.
            def int left=x==0 ? 1 : step
            def int bottom=z+step==16 ? 1 : step
            def int right=x+step==16 ? 1 : step
            def int top=z==0 ? 1 : step
            mut int i=0
            while i<step {
               n=_tri(out,n,mid,_vertex(x,z+i),_vertex(x,z+i+left))
               i+=left
            }
            i=0
            while i<step {
               n=_tri(out,n,mid,_vertex(x+i,z+step),_vertex(x+i+bottom,z+step))
               i+=bottom
            }
            i=0
            while i<step {
               n=_tri(out,n,mid,_vertex(x+step,z+step-i),_vertex(x+step,z+step-i-right))
               i+=right
            }
            i=0
            while i<step {
               n=_tri(out,n,mid,_vertex(x+step-i,z),_vertex(x+step-i-top,z))
               i+=top
            }
         }
         x+=step
      }
      z+=step
   }
   n
}

fn index_count(int step) int { indices(0,step) }

fn create_mesh(int seed,int px,int pz,int step,bool static_gpu=true,int style=0) dict {
   "Standalone patch. Include the same halo as a whole field for matching normals."
   if px<0 || pz<0 || px>=patch_count || pz>=patch_count { return {} }
   def ptr field=_field(seed,style,px*16-32,pz*16-32,17)
   if !field { return {} }
   defer { free(field) }
   mesh_from_field(field,0,0,step,static_gpu,17)
}

fn mesh_from_field(ptr field,int px,int pz,int step,bool static_gpu=true,int pitch=65) dict {
   "Copy into independently owned buffers for the ordinary mesh lifecycle."
   if !field || px<0 || pz<0 || px>=patch_count || pz>=patch_count || (pitch!=65 && pitch!=17) ||
   (pitch==17 && (px!=0 || pz!=0)) { return {} }
   def int count=index_count(step)
   if count==0 { return {} }
   def ptr v=malloc(vertex_count*64)
   def ptr idx=malloc(count*2)
   if !v || !idx {
      if v { free(v) }
      if idx { free(idx) }
      return {}
   }
   for iz in range(17) {
      memcpy(v+64*17*iz,field+64*((pz*16+iz)*pitch+px*16),64*17)
   }
   _=indices(idx,step,v)
   def opts={"storage":static_gpu ? "static" : "cpu","unlit":true,"no_cull":true,"clustered":false,"cluster_dag":false}
   mut mesh=gfx.mesh_create_indexed(v,vertex_count,idx,count,opts)
   if !is_dict(mesh) && static_gpu {
      opts["storage"]="cpu"
      mesh=gfx.mesh_create_indexed(v,vertex_count,idx,count,opts)
   }
   if !is_dict(mesh) { free(v) free(idx) return {} }
   mesh["vc_mode"]=1
   mesh
}
