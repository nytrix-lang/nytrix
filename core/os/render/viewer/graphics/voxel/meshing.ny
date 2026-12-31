;; Bounded opaque voxel surface extraction. Face masks are swept in the
;; three axis planes; only equal shaded materials merge into rectangles.
;; The input grid is borrowed. The returned mesh owns its vertex allocation.
module core.os.render.viewer.graphics.voxel.meshing(build,cell,release)
use core
use core.math (max,min)
use core.os.render as gfx
use core.os.render.viewer.base.shared (store_vertex64_typed)

fn cell(ptr grid,int nx,int ny,int nz,int x,int y,int z) int {
   if x<0 || y<0 || z<0 || x>=nx || y>=ny || z>=nz { return 0 }
   int(load8(grid,x+nx*(y+ny*z)))
}

fn _sample(ptr grid,int nx,int ny,int nz,int axis,int d,int u,int v) int {
   if axis==0 { return cell(grid,nx,ny,nz,d,u,v) }
   if axis==1 { return cell(grid,nx,ny,nz,v,d,u) }
   cell(grid,nx,ny,nz,u,v,d)
}

fn _shade(int color,f64 factor) int {
   def int r=int(float(color&255)*factor+0.5)
   def int g=int(float((color>>8)&255)*factor+0.5)
   def int b=int(float((color>>16)&255)*factor+0.5)
   0xff000000|(b<<16)|(g<<8)|r
}

fn _vertex(ptr out,int index,int axis,int side,int d,int u,int v,list origin,f64 size,int color) {
   def f64 x=float(axis==0 ? d : axis==1 ? v : u)*size+float(origin[0])
   def f64 y=float(axis==0 ? u : axis==1 ? d : v)*size+float(origin[1])
   def f64 z=float(axis==0 ? v : axis==1 ? u : d)*size+float(origin[2])
   def f64 normal=side==1 ? 1.0 : -1.0
   _=store_vertex64_typed(out,index,x,y,z,0.0,0.0,color,0,
      axis==0 ? normal : 0.0,axis==1 ? normal : 0.0,axis==2 ? normal : 0.0)
}

fn _quad(ptr out,int q,int axis,int side,int d,int u,int v,int w,int h,list origin,f64 size,int color) {
   def int i=q*6
   def int plane=d+side
   ;; Cyclic u/v axes have positive cross product. Reverse the negative
   ;; faces so the mesh is correct with normal back-face culling.
   _vertex(out,i,axis,side,plane,u,v,origin,size,color)
   if side==1 {
      _vertex(out,i+1,axis,side,plane,u+w,v,origin,size,color)
      _vertex(out,i+2,axis,side,plane,u+w,v+h,origin,size,color)
      _vertex(out,i+4,axis,side,plane,u+w,v+h,origin,size,color)
      _vertex(out,i+5,axis,side,plane,u,v+h,origin,size,color)
   } else {
      _vertex(out,i+1,axis,side,plane,u+w,v+h,origin,size,color)
      _vertex(out,i+2,axis,side,plane,u+w,v,origin,size,color)
      _vertex(out,i+4,axis,side,plane,u,v+h,origin,size,color)
      _vertex(out,i+5,axis,side,plane,u+w,v+h,origin,size,color)
   }
   _vertex(out,i+3,axis,side,plane,u,v,origin,size,color)
}

fn _sweep(ptr grid,int nx,int ny,int nz,ptr mask,ptr colors,bool greedy,bool ambient,ptr out,list origin,f64 size,ptr stats) int {
   mut int quads=0
   mut int exposed=0
   for axis in range(3) {
      def int depth=axis==0 ? nx : axis==1 ? ny : nz
      def int width=axis==0 ? ny : axis==1 ? nz : nx
      def int height=axis==0 ? nz : axis==1 ? nx : ny
      for side in range(2) {
         def int normal=side==1 ? 1 : -1
         for d in range(depth) {
            for v in range(height) {
               for u in range(width) {
                  def int material=_sample(grid,nx,ny,nz,axis,d,u,v)
                  mut int color=0
                  if material!=0 && _sample(grid,nx,ny,nz,axis,d+normal,u,v)==0 {
                     exposed+=1
                     mut int occlusion=0
                     if ambient {
                        ;; Face-local ambient occlusion from solid neighbors
                        ;; in the exterior plane. No renderer-specific shader.
                        if _sample(grid,nx,ny,nz,axis,d+normal,u-1,v)!=0 { occlusion+=1 }
                        if _sample(grid,nx,ny,nz,axis,d+normal,u+1,v)!=0 { occlusion+=1 }
                        if _sample(grid,nx,ny,nz,axis,d+normal,u,v-1)!=0 { occlusion+=1 }
                        if _sample(grid,nx,ny,nz,axis,d+normal,u,v+1)!=0 { occlusion+=1 }
                     }
                     color=load32(colors,4*(((axis*2+side)*5+occlusion)*256+material))
                  }
                  store32(mask,color,4*(u+width*v))
               }
            }
            for v in range(height) {
               mut int u=0
               while u<width {
                  def int color=load32(mask,4*(u+width*v))
                  if color==0 { u+=1 continue }
                  mut int w=1
                  mut int h=1
                  if greedy {
                     while u+w<width && load32(mask,4*(u+w+width*v))==color { w+=1 }
                     while v+h<height {
                        mut bool same=true
                        for k in range(w) {
                           if load32(mask,4*(u+k+width*(v+h)))!=color { same=false break }
                        }
                        if !same { break }
                        h+=1
                     }
                  }
                  for j in range(h) { memset(mask+4*(u+width*(v+j)),0,4*w) }
                  if out { _quad(out,quads,axis,side,d,u,v,w,h,origin,size,color) }
                  quads+=1
                  u+=w
               }
            }
         }
      }
   }
   if stats { store64(stats,exposed,0) }
   quads
}

fn build(ptr grid,int nx,int ny,int nz,list palette,bool greedy=true,bool ambient=true,bool static_gpu=false,list origin=[0.0,0.0,0.0],f64 size=1.0) dict {
   "Opaque byte material IDs (0=air), ABGR palette, exact-size mesh and surface counters."
   if !grid || nx<1 || ny<1 || nz<1 || nx>96 || ny>96 || nz>96 ||
   nx*ny*nz>262144 || palette.len<2 || palette.len>256 || origin.len!=3 || !(size>0.0 && size<=1000.0) { return {} }
   mut int occupied=0
   for i in range(nx*ny*nz) {
      def int kind=int(load8(grid,i))
      if kind>=palette.len { return {} }
      if kind!=0 { occupied+=1 }
   }
   if occupied==0 { return {} }
   def ptr mask=malloc(4*max(nx*ny,max(nx*nz,ny*nz)))
   def ptr colors=zalloc(6*5*256*4)
   def ptr stats=zalloc(8)
   if !mask || !colors || !stats {
      if mask { free(mask) }
      if colors { free(colors) }
      if stats { free(stats) }
      return {}
   }
   defer { free(mask) free(colors) free(stats) }
   def list sunlight=[0.64,0.84,0.48,1.0,0.77,0.92]
   for face in range(6) {
      for ao in range(5) {
         def f64 factor=float(sunlight[face])*(1.0-float(ao)*0.065)
         for kind in range(1,palette.len) {
            store32(colors,_shade(int(palette[kind]),factor),4*((face*5+ao)*256+kind))
         }
      }
   }
   def int quads=_sweep(grid,nx,ny,nz,mask,colors,greedy,ambient,0,origin,size,stats)
   def int exposed=load64(stats,0)
   if quads<=0 || quads>262144 { return {} }
   def ptr vertices=malloc(quads*6*64)
   if !vertices { return {} }
   if _sweep(grid,nx,ny,nz,mask,colors,greedy,ambient,vertices,origin,size,0)!=quads {
      free(vertices)
      return {}
   }
   def opts={"storage":static_gpu ? "static" : "cpu","unlit":true,"no_cull":false,"vc_mode":1}
   mut mesh=gfx.mesh_create_ex(vertices,quads*6,opts)
   if !is_dict(mesh) && static_gpu {
      opts["storage"]="cpu"
      mesh=gfx.mesh_create_ex(vertices,quads*6,opts)
   }
   if !is_dict(mesh) { free(vertices) return {} }
   {"mesh":mesh,"occupied":occupied,"faces":exposed,"quads":quads,
      "triangles":quads*2,"vertex_bytes":quads*384,"greedy":greedy,"ambient":ambient}
}

fn release(dict built) bool {
   def mesh=built.get("mesh",0)
   if !is_dict(mesh) { return false }
   def ok=gfx.mesh_destroy(mesh)
   if ok { built["mesh"]=0 }
   ok
}
