;; A bounded CPU tessellation fallback. Every patch retains the same finest
;; edge samples at every tier; transition cells fan into those exact samples.
;; Interior cells use the requested power-of-two stride without skirts.
module core.os.render.viewer.geometry.terrain(patch_size,patch_count,vertex_count,height,indices,index_count,create_mesh)
use core
use core.math (sin,cos,sqrt)
use core.os.render as gfx

def int patch_size=16
def int patch_count=4
def int vertex_count=289

fn height(int seed,f64 x,f64 z) f64 {
   def f64 phase=float(seed%997)*0.017
   3.5+1.6*sin(x*0.17+phase)*cos(z*0.13-phase)+0.8*sin((x+z)*0.39+phase)+0.35*cos((x-z)*0.72)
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

fn indices(ptr out,int step) int {
   "Write up to 1536 u16 indices; returns count. Null out counts only."
   if step!=1 && step!=2 && step!=4 { return 0 }
   mut int n=0
   mut int z=0
   while z<16 {
      mut int x=0
      while x<16 {
         if step==1 || (x>0 && z>0 && x+step<16 && z+step<16) {
            n=_tri(out,n,_vertex(x,z),_vertex(x,z+step),_vertex(x+step,z+step))
            n=_tri(out,n,_vertex(x,z),_vertex(x+step,z+step),_vertex(x+step,z))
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

fn create_mesh(int seed,int px,int pz,int step,bool static_gpu=true) dict {
   "Build one indexed patch tier. Ownership transfers to the ordinary mesh lifecycle."
   if px<0 || pz<0 || px>=patch_count || pz>=patch_count { return {} }
   def int count=index_count(step)
   if count==0 { return {} }
   def ptr v=malloc(vertex_count*64)
   def ptr idx=malloc(count*2)
   if !v || !idx {
      if v { free(v) }
      if idx { free(idx) }
      return {}
   }
   _=indices(idx,step)
   for iz in range(17) {
      for ix in range(17) {
         def f64 x=float(px*16+ix-32)
         def f64 z=float(pz*16+iz-32)
         def f64 y=height(seed,x,z)
         def f64 nx=height(seed,x-0.25,z)-height(seed,x+0.25,z)
         def f64 nz=height(seed,x,z-0.25)-height(seed,x,z+0.25)
         def f64 inv=1.0/sqrt(nx*nx+0.25+nz*nz)
         def int green=95+int(y*13.0)
         def int color=0xff000000|(50<<16)|(green<<8)|(35+int(y*6.0))
         _=gfx.push_vertex(v+64*_vertex(ix,iz),x,y,z,(x+32.0)/64.0,(z+32.0)/64.0,color,0,nx*inv,0.5*inv,nz*inv)
      }
   }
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
