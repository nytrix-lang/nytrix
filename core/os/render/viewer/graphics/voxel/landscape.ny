;; Seeded solid voxel dioramas. Terrain and vegetation are native material
;; cells, not textured cards or smooth height-field triangles.
module core.os.render.viewer.graphics.voxel.landscape(create,release,grid,biomes,palette,NX,NY,NZ)
use core
use core.math (sin,cos,sqrt,max,min,abs)
use core.os.render.viewer.graphics.voxel.meshing as surface

def int NX=44
def int NY=28
def int NZ=44
def int SEA=5

fn biomes() list { ["Alpine","Mesa","Atoll"] }

fn _hash(int seed,int x,int z,int salt) int {
   mut int v=(seed ^ (x*73856093) ^ (z*19349663) ^ (salt*83492791))&0xffffffff
   v=(v^(v>>13))*1274126177
   (v^(v>>16))&0x7fffffff
}

fn _at(int x,int y,int z) int { x+NX*(y+NY*z) }

fn _put(ptr p,int x,int y,int z,int kind,bool empty=false) {
   if x<0 || y<0 || z<0 || x>=NX || y>=NY || z>=NZ { return }
   def int i=_at(x,y,z)
   if !empty || load8(p,i)==0 { store8(p,kind,i) }
}

fn _height(int seed,int biome,int x,int z) int {
   def f64 xx=(float(x)-21.5)/19.0
   def f64 zz=(float(z)-21.5)/19.0
   def f64 phase=float(seed%997)*0.017
   def f64 ripple=0.11*sin(xx*7.0+phase)+0.08*cos(zz*9.0-phase)+0.05*sin((xx+zz)*13.0+phase)
   def f64 r=sqrt(xx*xx+zz*zz)+ripple
   def f64 peak=max(0.0,1.0-sqrt((xx+0.21)*(xx+0.21)+(zz+0.23)*(zz+0.23))*1.55)
   mut f64 h=3.0+max(0.0,1.0-r)*9.5+peak*8.0
   if biome==1 {
      h=3.0+max(0.0,1.0-r)*6.5+peak*9.0+1.6*sin(xx*8.0+phase)
      if h>9.0 { h=9.0+float(int((h-9.0)/2.0))*2.0 }
   } elif biome==2 {
      h=3.0+max(0.0,1.0-abs(r-0.60)*4.2)*5.5+peak*1.5
   }
   int(max(3.0,min(20.0,h)))
}

fn palette(int biome=0) list {
   ;; ABGR, tuned for the surface mesher's fixed directional illumination.
   ;; 1 basalt, 2 rock, 3 soil, 4/5 grass, 6 sand, 7/8 water,
   ;; 9 surf, 10 bark, 11/12 foliage, 13 snow, 14 trail, 15 flowers.
   if biome==1 {
      return [0,0xff3d4353,0xff5578ae,0xff4272bc,0xff6093ca,0xff72add9,
         0xff9ec6e7,0xff967658,0xffb7a16d,0xffe6d9b0,0xff395d80,
         0xff477f58,0xff64a56e,0xffd0e0e9,0xffb5cbe6,0xff6eb4ee]
   }
   if biome==2 {
      return [0,0xff485b61,0xff8a9e99,0xff648ba1,0xff71b575,0xff88c986,
         0xffb8d7e4,0xffa07b35,0xffc7b454,0xffe7e4bd,0xff46799a,
         0xff4b8c2c,0xff72bd57,0xffedf5ee,0xffb4d2da,0xffcfb2ef]
   }
   [0,0xff404954,0xff7b8189,0xff527b97,0xff668e53,0xff78a865,
      0xffa9c5d8,0xff967041,0xffb18a4d,0xffd6d8b0,0xff405d7a,
      0xff3f6938,0xff528c47,0xffedf1e8,0xffa1b9c9,0xff83c8ed]
}

fn _pine(ptr p,int seed,int x,int y,int z) {
   def int tall=4+_hash(seed,x,z,19)%2
   for level in range(1,tall+1) { _put(p,x,y+level,z,10,true) }
   for level in range(2,tall+2) {
      def int radius=level<=3 ? 2 : level<tall+1 ? 1 : 0
      for dz in range(-radius,radius+1) {
         for dx in range(-radius,radius+1) {
            if abs(dx)+abs(dz)<=radius+1 {
               _put(p,x+dx,y+level,z+dz,level>=tall ? 12 : 11,true)
            }
         }
      }
   }
}

fn _palm(ptr p,int x,int y,int z) {
   for h in range(1,5) { _put(p,x,y+h,z,10,true) }
   for d in range(-2,3) {
      _put(p,x+d,y+5,z,12,true)
      _put(p,x,y+5,z+d,11,true)
      if abs(d)==2 {
         _put(p,x+d,y+4,z,11,true)
         _put(p,x,y+4,z+d,11,true)
      }
   }
   _put(p,x,y+6,z,12,true)
}

fn grid(int seed,int biome=0) ptr {
   "Return an owned byte grid. The caller frees it after meshing or editing."
   if seed<0 || seed>4294967295 || biome<0 || biome>=3 { return 0 }
   def ptr p=zalloc(NX*NY*NZ)
   def ptr heights=malloc(NX*NZ)
   if !p || !heights {
      if p { free(p) }
      if heights { free(heights) }
      return 0
   }
   defer { free(heights) }
   for z in range(NZ) {
      for x in range(NX) { store8(heights,_height(seed,biome,x,z),x+NX*z) }
   }
   for z in range(NZ) {
      for x in range(NX) {
         def int h=load8(heights,x+NX*z)
         ;; A solid, layered cutaway with a continuous ocean plane.
         for y in range(h+1) {
            mut int kind=y<2 ? 1 : y<h-2 ? 2 : 3
            if y==h {
               kind=h<=SEA+1 ? 6 : biome==0 && h>=16 ? 13 : 4
               if kind==4 && _hash(seed,x,z,7)%13<3 { kind=5 }
               ;; Meandering trail from the beach to the uplands.
               def f64 trail=21.5+5.0*sin(float(z)*0.16+float(seed%31)*0.12)
               if biome!=2 && h>SEA+1 && h<15 && z>7 && z<36 && abs(float(x)-trail)<0.85 { kind=14 }
            }
            _put(p,x,y,z,kind)
         }
         if h<SEA {
            mut bool coast=false
            for dz in range(-1,2) {
               for dx in range(-1,2) {
                  if x+dx>=0 && x+dx<NX && z+dz>=0 && z+dz<NZ &&
                  load8(heights,x+dx+NX*(z+dz))>=SEA { coast=true }
               }
            }
            for y in range(h+1,SEA+1) {
               _put(p,x,y,z,y==SEA && coast ? 9 : h==SEA-1 ? 8 : 7)
            }
         }
      }
   }
   ;; Spaced seed-dependent vegetation. Keep the trail and snow clear.
   for bz in range(2,9) {
      for bx in range(2,9) {
         def int x=bx*4+_hash(seed,bx,bz,1)%3-1
         def int z=bz*4+_hash(seed,bx,bz,2)%3-1
         def int y=load8(heights,x+NX*z)
         def int kind=surface.cell(p,NX,NY,NZ,x,y,z)
         if (kind==4 || kind==5) && y>SEA+1 && y<15 && _hash(seed,x,z,3)%5!=0 {
            if biome==0 { _pine(p,seed,x,y,z) }
            elif biome==2 { _palm(p,x,y,z) }
            else {
               for h in range(1,4) { _put(p,x,y+h,z,11,true) }
               _put(p,x-1,y+2,z,12,true)
               _put(p,x+1,y+1,z,12,true)
               _put(p,x+1,y+2,z,11,true)
            }
         }
      }
   }
   p
}

fn create(int seed,int biome=0,bool greedy=true,bool ambient=true,bool static_gpu=false) dict {
   def ptr p=grid(seed,biome)
   if !p { return {} }
   defer { free(p) }
   def dict result=surface.build(p,NX,NY,NZ,palette(biome),greedy,ambient,static_gpu,
      [-22.0,-2.0,-22.0])
   if result.len>0 {
      result["seed"]=seed
      result["biome"]=biome
      result["seed_bytes"]=4
      result["volume"]=NX*NY*NZ
   }
   result
}

fn release(dict world) bool { surface.release(world) }
