;; Authored Museum miniature recipes. CPU byte grids are owned by the recipe;
;; no window, camera, physics arena or renderer is created here.
module core.os.render.viewer.graphics.voxel.diorama(recipe,release,grid,palette,bridge_grid,NX,NY,NZ,SEED)
use core
use core.math (sin,min,max,sqrt,abs)

fn _cell(ptr p,int x,int y,int z) int {
   if x<0 || y<0 || z<0 || x>=NX || y>=NY || z>=NZ { return 0 }
   int(load8(p,x+NX*(y+NY*z)))
}

;; River Crossing: authored materials, terrain, foliage and physical bridge.
def int NX=48
def int NY=24
def int NZ=40
def int SEED=24681357
def int BX=18
def int BZ=23
def int BNX=12
def int BNY=3
def int BNZ=4

;; Author colors in ordinary RGB; the native voxel mesher stores ABGR.
fn _rgb(int c) int { 0xff000000|((c&255)<<16)|(c&0xff00)|((c>>16)&255) }

fn palette() list {
   [0,_rgb(0x50595a),_rgb(0xa18b70),_rgb(0x97ba79),_rgb(0x87aa6c),_rgb(0xd6c6a5),
      _rgb(0x4c9fbd),_rgb(0x79c1cd),_rgb(0x87664a),_rgb(0x39634d),_rgb(0x54875a),
      _rgb(0x8db56f),_rgb(0xf1dfbc),_rgb(0xad674c),_rgb(0x365966),_rgb(0xa9a99e),
      _rgb(0xbde2e2),_rgb(0xc5a17a),_rgb(0xc7865b),_rgb(0x866044),_rgb(0xe4c36e),_rgb(0xbdb68d),
      _rgb(0x7d9d65),_rgb(0x708e5b),_rgb(0xb2a58b),_rgb(0x9e9877)]
}

fn _hash(int seed,int x,int z,int salt) int {
   mut int v=(seed^(x*73856093)^(z*19349663)^(salt*83492791))&0xffffffff
   v=(v^(v>>13))*1274126177
   (v^(v>>16))&0x7fffffff
}

fn _at(int x,int y,int z) int { x+NX*(y+NY*z) }

fn _put(ptr p,int x,int y,int z,int kind,bool empty=false) {
   if x<0 || y<0 || z<0 || x>=NX || y>=NY || z>=NZ { return }
   def int i=_at(x,y,z)
   if !empty || load8(p,i)==0 { store8(p,kind,i) }
}

fn _river(int seed,int z) int {
   ;; Keep the crossing straight and its bank colliders exact.
   if z>=17 && z<=31 { return 24 }
   def f64 t=float(z<17 ? 17-z : z-31)
   24+int(4.0*sin(t*0.20+float(seed%31)*0.08)*float(min(1.0,t/5.0)))
}

fn _height(int seed,int x,int z) int {
   def int distance=abs(x-_river(seed,z))
   if x>=_river(seed,z)-4 && x<_river(seed,z)+4 { return 0 }
   ;; Flat banks at the crossing and a clear, quiet cottage garden.
   if z>=17 && z<=31 || (x>=4 && x<=17 && z>=6 && z<=23) { return 3 }
   def f64 dx=(float(x)-37.0-float(seed%5)*0.5)/13.0
   def f64 dz=(float(z)-9.0)/16.0
   def f64 hill=max(0.0,1.0-sqrt(dx*dx+dz*dz))
   def f64 left=max(0.0,1.0-sqrt(pow2((float(x)-7.0)/12.0)+pow2((float(z)-4.0)/10.0)))
   def f64 taper=min(1.0,float(z<17 ? 17-z : z-31)/5.0)
   int(3.0+taper*float(min(1.0,float(max(0,distance-4))*0.25))*(hill*9.0+left*4.0))
}

fn pow2(f64 x) f64 { x*x }

fn _spruce(ptr p,int seed,int x,int y,int z,bool small=false) {
   def int height=(small ? 5 : 8)+_hash(seed,x,z,19)%(small ? 2 : 4)
   for level in range(1,height-1) { _put(p,x,y+level,z,8,true) }
   for level in range(3,height+1) {
      def int remaining=height-level
      def int radius=remaining>=4 && !small ? (remaining%3==0 ? 1 : 2) : remaining>=1 ? 1 : 0
      for dz in range(-radius,radius+1) {
         for dx in range(-radius,radius+1) {
            if int(abs(dx))+int(abs(dz))<=radius+1 {
               def int kind=remaining<=1 ? 11 : level%3==0 ? 9 : 10
               _put(p,x+dx,y+level,z+dz,kind)
            }
         }
      }
   }
}

fn _cottage(ptr p) {
   ;; One small gabled shelter, with readable windows, door and eaves.
   for z in range(9,15) {
      for x in range(7,14) {
         _put(p,x,4,z,15)
         for y in range(5,9) {
            if x==7 || x==13 || z==9 || z==14 {
               def bool door=z==14 && x==10 && y<=7
               def bool window=(z==14 && (x==8 || x==12) && y==7) ||
               (x==13 && (z==11 || z==12) && y==7)
               _put(p,x,y,z,door ? 19 : window ? 14 : 12)
            }
         }
      }
   }
   for z in range(8,16) {
      for x in range(6,15) {
         def int level=9+int(min(x-6,14-x))
         _put(p,x,level,z,x==10 || z==8 || z==15 ? 18 : 13)
         if (z==9 || z==14) && x>=7 && x<=13 {
            for y in range(9,level) { _put(p,x,y,z,12) }
         }
      }
   }
   for y in range(11,15) { _put(p,8,y,10,y==14 ? 1 : 15) }
   _put(p,10,4,15,17)
}

fn _ground_shadows(ptr p,int seed) {
   ;; Bake directional shadows from the actual occupied cells, using the
   ;; same sun direction as the bridge renderer. Keep the shadowed materials
   ;; separate from geometry so the generic greedy mesher stays unchanged.
   for z in range(NZ) {
      for x in range(NX) {
         def int y=_height(seed,x,z)
         def int kind=int(load8(p,_at(x,y,z)))
         def int shade=kind==3 ? 22 : kind==4 ? 23 : kind==5 ? 24 : kind==21 ? 25 : 0
         if shade==0 || _cell(p,x,y+1,z)!=0 { continue }
         for i in range(1,13) {
            if _cell(p,x-int(float(i)*0.8+0.5),y+i,z+int(float(i)*0.37+0.5))!=0 {
               _put(p,x,y,z,shade)
               break
            }
         }
      }
   }
}

fn grid(int seed=SEED) ptr {
   "Owned solid-cell world. Seed only; no model storage."
   if seed<0 || seed>4294967295 { return 0 }
   def ptr p=zalloc(NX*NY*NZ)
   if !p { return 0 }
   for z in range(NZ) {
      def int center=_river(seed,z)
      for x in range(NX) {
         def int h=_height(seed,x,z)
         def bool path=(z>=BZ && z<BZ+BNZ && (x<BX || x>=BX+BNX) && x>4 && x<43) ||
         (x>=9 && x<=11 && z>=15 && z<BZ)
         for y in range(h+1) {
            def int kind=y==0 ? 1 : y<h ? 2 : h<3 ? 1 : path ? 5 : (x==center-5 || x==center+4) ? 21 : _hash(seed,x/3,z/3,1)%5==0 ? 4 : 3
            _put(p,x,y,z,kind)
         }
         if h==0 {
            _put(p,x,1,z,6)
            def bool shallow=x==center-4 || x==center+3
            def bool glint=!shallow && (z==5 || z==18 || z==34) && x>=center-1 && x<=center+1
            _put(p,x,2,z,shallow ? 7 : glint ? 16 : 6)
         }
      }
   }
   _cottage(p)
   ;; Spaced groves frame the clearing, leaving the footbridge and path open.
   def list grove=[[3,7],[5,18],[15,5],[18,10],[4,32],[12,35],
      [34,5],[40,9],[32,12],[44,16],[38,16],[44,34],[34,36]]
   for loc in grove {
      def list pos=loc
      def int x=int(pos[0])
      def int z=int(pos[1])
      _spruce(p,seed,x,_height(seed,x,z),z,z>30)
   }
   ;; Small stone banks and a few low rocks, not random visual noise.
   for loc in [[17,15],[29,14],[18,32],[30,33],[43,26]] {
      def list pos=loc
      def int x=int(pos[0])
      def int z=int(pos[1])
      def int y=_height(seed,x,z)+1
      _put(p,x,y,z,15,true)
      _put(p,x+1,y,z,15,true)
      _put(p,x,y+1,z,15,true)
   }
   ;; A little garden beside the cottage and a few sheltered meadow flowers.
   for loc in [[6,15],[6,16],[14,15],[14,16],[15,15],[7,28],[8,29],[39,30]] {
      def list pos=loc
      def int x=int(pos[0]),z=int(pos[1])
      _put(p,x,_height(seed,x,z)+1,z,20,true)
   }
   _ground_shadows(p,seed)
   p
}

fn bridge_grid() ptr {
   "The original 82-cell bridge, with timber material IDs 26 through 29."
   def ptr p=zalloc(BNX*BNY*BNZ)
   if !p { return 0 }
   for x in range(BNX) {
      for z in range(BNZ) {
         store8(p,x%3==0 ? 26 : 27,x+BNX*BNY*z)
         if z==0 || z==BNZ-1 {
            store8(p,29,x+BNX*(2+BNY*z))
            if x==0 || x==3 || x==6 || x==9 || x==11 {
               store8(p,28,x+BNX*(1+BNY*z))
            }
         }
      }
   }
   p
}

fn recipe(str kind,int seed=SEED) dict {
   "Owned terrain and bounded editable lattice, offsets measured from tabletop centre."
   if (kind!="river" && kind!="yard") || seed<0 || seed>4294967295 { return {} }
   def int nx=16,ny=kind=="river" ? 10 : 12,nz=kind=="river" ? 8 : 12
   def ptr cells=zalloc(nx*ny*nz)
   def ptr anchors=zalloc(nx*ny*nz)
   def ptr land=kind=="river" ? grid(seed) : zalloc(16*12)
   if !cells || !anchors || !land {
      if cells { free(cells) } if anchors { free(anchors) } if land { free(land) }
      return {}
   }
   mut list colors=palette()
   colors=colors.append(_rgb(0xcaa783)).append(_rgb(0xd4b68d)).append(_rgb(0x98714e)).append(_rgb(0xcfa77a))
   if kind=="river" {
      def ptr bridge=bridge_grid()
      if !bridge { free(cells) free(anchors) free(land) return {} }
      for z in range(4) { for y in range(3) { for x in range(12) {
               store8(cells,load8(bridge,x+12*(y+3*z)),x+2+nx*(y+ny*(z+2)))
            } } }
      free(bridge)
      for z in range(nz) { for x in range(nx) {
            if x<4 || x>=12 { store8(anchors,1,x+nx*ny*z) }
         } }
   } else {
      memset(land,1,16*12)
      for z in range(nz) { for x in range(nx) { store8(anchors,1,x+nx*ny*z) } }
      ;; A supported arch and a separate narrow tower. Removing a foot tests
      ;; actual connected support; adding blocks uses the same editable grid.
      for z in range(4,7) { for y in range(8) { for x in range(3,12) {
               if y>=6 || x<=4 || x>=10 { store8(cells,y>=6 ? 17 : 12,x+nx*(y+ny*z)) }
            } } }
      for z in range(8,10) { for y in range(9) { for x in range(13,15) {
               store8(cells,y==8 ? 13 : 15,x+nx*(y+ny*z))
            } } }
   }
   def dict terrain={"nx":kind=="river" ? NX : 16,"ny":kind=="river" ? NY : 1,
      "nz":kind=="river" ? NZ : 12,"cells":land,"offset":kind=="river" ? [-24,0,-20] : [-8,-1,-6]}
   {"kind":kind,"seed":seed,"nx":nx,"ny":ny,"nz":nz,"cells":cells,"anchors":anchors,
      "offset":kind=="river" ? [-8,4,1] : [-8,0,-6],"palette":colors,"static":terrain,
      "placeable":[17,15,12,13,1],"water":[6,7,16],"initial_dynamic":kind=="river"}
}

fn release(dict r) bool {
   for key in ["cells","anchors"] {
      def ptr p=r.get(key,0)
      if p { free(p) r[key]=0 }
   }
   def dict land=r.get("static",{})
   def ptr p=land.get("cells",0)
   if p { free(p) land["cells"]=0 }
   true
}
