;; Deterministic opaque voxel foliage. A four-byte seed reconstructs the
;; complete occupancy/material volume; only exterior cube faces are submitted
;; to the existing Engine mesh renderer. No physics or mesh/task pipeline hooks.
module core.os.render.viewer.graphics.geometry.foliage(create,release,occupied,exposed_faces)
use core
use core.os.render as gfx

def int NX=15
def int NY=22
def int NZ=15
def int CELLS=NX*NY*NZ

fn _at(int x,int y,int z) int { x+NX*(y+NY*z) }

fn _hash(int seed,int x,int y,int z) int {
   mut int v=(seed ^ (x*73856093) ^ (y*19349663) ^ (z*83492791)) & 0xffffffff
   v=(v ^ (v>>13))*1274126177
   v=(v ^ (v>>16)) & 0x7fffffff
   v
}

fn _cell(ptr grid,int x,int y,int z) int {
   if x<0 || y<0 || z<0 || x>=NX || y>=NY || z>=NZ { return 0 }
   int(load8(grid,_at(x,y,z)))
}

fn _make_grid(int seed) ptr {
   def ptr p=zalloc(CELLS)
   if !p { return 0 }
   ;; A tapered solid trunk with deterministic jogs; brown voxels never rely
   ;; on alpha-test cards and cast the same opaque depth as leaf voxels.
   def int lean_x=(_hash(seed,1,1,1)%3)-1
   def int lean_z=(_hash(seed,2,2,2)%3)-1
   mut y=0
   while y<15 {
      def int cx=7+(y>=10 ? lean_x : 0)
      def int cz=7+(y>=9 ? lean_z : 0)
      def int radius=y<4 ? 1 : 0
      mut x=cx-radius
      while x<=cx+radius {
         mut z=cz-radius
         while z<=cz+radius { store8(p,1,_at(x,y,z)) z+=1 }
         x+=1
      }
      y+=1
   }
   ;; Three elevated branch beams. The hash determines extent and direction;
   ;; foliage below overrides bark only in empty cells.
   for branch in range(4) {
      def int direction=_hash(seed,branch,91,5)%4
      def int level=9+branch*2
      def int extent=2+_hash(seed,branch,33,7)%4
      for step in range(1,extent+1) {
         def int bx=7+(direction==0 ? step : direction==1 ? -step : 0)
         def int bz=7+(direction==2 ? step : direction==3 ? -step : 0)
         store8(p,1,_at(bx,level,bz))
      }
   }
   ;; The canopy consists of overlapping opaque voxel clusters, with a
   ;; bounded per-voxel hash instead of sequence-dependent RNG traversal.
   for z in range(NZ) {
      for y in range(7,NY) {
         for x in range(NX) {
            if _cell(p,x,y,z)==0 {
               mut in_crown=false
               for cluster in range(5) {
                  def int cx=7+(_hash(seed,cluster,5,21)%7)-3
                  def int cy=12+(_hash(seed,cluster,6,22)%8)
                  def int cz=7+(_hash(seed,cluster,7,23)%7)-3
                  def int dx=x-cx
                  def int dy=y-cy
                  def int dz=z-cz
                  ;; Uneven but repeatable leaf mass with a full 3D silhouette.
                  if dx*dx*6+dy*dy*5+dz*dz*6 <= 83+(_hash(seed,x,y,z)%35) {
                     in_crown=true
                  }
               }
               if in_crown {
                  store8(p,2+_hash(seed,x,y,z)%3,_at(x,y,z))
               }
            }
         }
      }
   }
   p
}

fn occupied(ptr grid) int {
   if !grid { return 0 }
   mut n=0
   for i in range(CELLS) { if load8(grid,i)!=0 { n+=1 } }
   n
}

fn exposed_faces(ptr grid) int {
   if !grid { return 0 }
   mut n=0
   for z in range(NZ) {
      for y in range(NY) {
         for x in range(NX) {
            if _cell(grid,x,y,z)!=0 {
               if !_cell(grid,x-1,y,z) { n+=1 }
               if !_cell(grid,x+1,y,z) { n+=1 }
               if !_cell(grid,x,y-1,z) { n+=1 }
               if !_cell(grid,x,y+1,z) { n+=1 }
               if !_cell(grid,x,y,z-1) { n+=1 }
               if !_cell(grid,x,y,z+1) { n+=1 }
            }
         }
      }
   }
   n
}

fn _vertex(ptr base,int index,f64 x,f64 y,f64 z,int color,f64 nx,f64 ny,f64 nz) {
   _=gfx.push_vertex(base+index*64,x,y,z,0.0,0.0,color,0,nx,ny,nz)
}

fn _face(ptr vertices,int face,int x,int y,int z,int axis,int side,int color) {
   def f64 ox=float(x)-7.5
   def f64 oy=float(y)
   def f64 oz=float(z)-7.5
   def f64 fixed=float(side)
   ;; Plane corners in (u,v) coordinates; no internal face is ever emitted.
   def f64 px=ox+(axis==0 ? fixed : 0.0)
   def f64 py=oy+(axis==1 ? fixed : 0.0)
   def f64 pz=oz+(axis==2 ? fixed : 0.0)
   def f64 ux=axis==0 ? 0.0 : 1.0
   def f64 uy=axis==0 ? 1.0 : 0.0
   def f64 uz=0.0
   def f64 vx=0.0
   def f64 vy=axis==2 ? 1.0 : 0.0
   def f64 vz=axis==2 ? 0.0 : 1.0
   ;; Axis 0: u=Y,v=Z. Axis 1: u=X,v=Z. Axis 2: u=X,v=Y.
   def f64 ax=px+ux
   def f64 ay=py+uy
   def f64 az=pz+uz
   def f64 bx=px+ux+vx
   def f64 by=py+uy+vy
   def f64 bz=pz+uz+vz
   def f64 cx=px+vx
   def f64 cy=py+vy
   def f64 cz=pz+vz
   def f64 nx=axis==0 ? (side==1 ? 1.0 : -1.0) : 0.0
   def f64 ny=axis==1 ? (side==1 ? 1.0 : -1.0) : 0.0
   def f64 nz=axis==2 ? (side==1 ? 1.0 : -1.0) : 0.0
   ;; Cull-independent triangle pairs while preserving per-face normals.
   def int first=face*6
   _vertex(vertices,first,px,py,pz,color,nx,ny,nz)
   _vertex(vertices,first+1,ax,ay,az,color,nx,ny,nz)
   _vertex(vertices,first+2,bx,by,bz,color,nx,ny,nz)
   _vertex(vertices,first+3,px,py,pz,color,nx,ny,nz)
   _vertex(vertices,first+4,bx,by,bz,color,nx,ny,nz)
   _vertex(vertices,first+5,cx,cy,cz,color,nx,ny,nz)
}

fn create(int seed) dict {
   "Builds an opaque, seed-reproducible Engine mesh. Release with foliage.release."
   def ptr grid=_make_grid(seed)
   if !grid { return {} }
   def int count=occupied(grid)
   def int faces=exposed_faces(grid)
   if count==0 || faces==0 { free(grid) return {} }
   def ptr vertices=malloc(faces*6*64)
   if !vertices { free(grid) return {} }
   mut face=0
   for z in range(NZ) {
      for y in range(NY) {
         for x in range(NX) {
            def int kind=_cell(grid,x,y,z)
            if kind!=0 {
               ;; Native packed mesh colors are ABGR (0xAABBGGRR).
               def int color=kind==1 ? 0xff294363 : kind==2 ? 0xff417b36 : kind==3 ? 0xff509e44 : 0xff2e6936
               for axis in range(3) {
                  for side in range(2) {
                     def int nx=x+(axis==0 ? (side==1 ? 1 : -1) : 0)
                     def int ny=y+(axis==1 ? (side==1 ? 1 : -1) : 0)
                     def int nz=z+(axis==2 ? (side==1 ? 1 : -1) : 0)
                     if !_cell(grid,nx,ny,nz) {
                        _face(vertices,face,x,y,z,axis,side,color)
                        face+=1
                     }
                  }
               }
            }
         }
      }
   }
   free(grid)
   ;; vc_mode=1 is required for the native material pipeline to read per-
   ;; vertex leaf/bark colors; without it the same geometry shades white.
   def m=gfx.mesh_create_cpu(vertices,faces*6,false,{"unlit":false,"no_cull":true,"vc_mode":1})
   if !is_dict(m) { free(vertices) return {} }
   {"mesh":m,"seed":seed,"seed_bytes":4,"occupied":count,"faces":faces,"triangles":faces*2}
}

fn release(dict foliage) bool {
   if !is_dict(foliage) { return false }
   def m=foliage.get("mesh",0)
   is_dict(m) && gfx.mesh_destroy(m)
}
