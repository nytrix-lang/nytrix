;; Collision for the one terrain (isle.glsl shape, island.ground) beyond the
;; island's prebuilt mesh (island.mesh: x -186..186, z -109..165). A 96 m
;; tile of 2 m cells follows the player there, with the same trunks and
;; boulders the shader draws on those cells (island.props_rows). Once the
;; player is 16 m from its centre the next tile is built a slice per frame:
;; height rows, lattice rows of trunks and boulders, then three trees (the
;; ground and two halves of the props), one a frame, before it is swapped
;; in. Its trees hang at the end of the world's borrowed collision chain
;; (tri.attach), behind construction blocks.
module core.os.render.viewer.engine.world.ground.streaming(update,release)
use core
use core.os.render.viewer.graphics.geometry.relief as relief
use core.math.physics.bvh as tri
use core.os.render.viewer.engine.world.ground.island as island

def f64 HALF=48.0
def f64 PACE=2.0
def f64 STEP=16.0
def int CELLS=48
mut list _parts=[]
mut ptr _root=0
mut int _version=0
mut f64 _cx=0.0
mut f64 _cz=0.0
mut bool _busy=false
mut f64 _nx=0.0
mut f64 _nz=0.0
mut int _row=0
mut int _prop=0
mut list _h=[]
mut list _sp=[]
mut list _si=[]
mut list _fresh=[]

fn _covered(f64 x0,f64 z0,f64 x1,f64 z1) bool {
   ;; Inside the island's own collision mesh.
   x0>= -186.0 && x1<=186.0 && z0>= -109.0 && z1<=165.0
}

fn _unlink(ptr part) {
   mut ptr at=_root
   mut int n=0
   while at && n<64 {
      def ptr next=tri.attachment(at)
      if next==part { _=tri.attach(at,tri.attachment(part)) return }
      at=next
      n+=1
   }
}

fn _linked(ptr part) bool {
   mut ptr at=_root
   mut int n=0
   while at && n<64 {
      if at==part { return true }
      at=tri.attachment(at)
      n+=1
   }
   false
}

fn _link(ptr part) {
   mut ptr at=_root
   mut int n=0
   while tri.attachment(at) && n<64 { at=tri.attachment(at) n+=1 }
   _=tri.attach(part,0)
   _=tri.attach(at,part)
}

fn _drop(list parts) {
   for part in parts {
      if _root { _unlink(part) }
      tri.destroy(part)
   }
}

fn release() {
   "Unlink and free the terrain tile, and any half-built one."
   _drop(_parts) _drop(_fresh)
   _parts=[] _fresh=[]
   _root=0
   _busy=false _h=[] _sp=[] _si=[]
}

fn _start(f64 cx,f64 cz) {
   _drop(_fresh)
   _busy=true _nx=cx _nz=cz _row=0 _prop=island.lattice_row(cz-HALF)
   _h=[] _sp=[] _si=[] _fresh=[]
}

fn _gather(int rows,int props) bool {
   ;; Heights, then trunks and boulders; true once both are complete.
   def int row=CELLS+1
   def f64 west=_nx-HALF,north=_nz-HALF
   mut int r=0
   while r<rows && _row<row {
      for i in range(row) { _h=_h.append(island.ground(west+float(i)*PACE,north+float(_row)*PACE)) }
      _row+=1 r+=1
   }
   if _row<row { return false }
   def int last=island.lattice_row(_nz+HALF)
   def int i0=island.lattice_column(west),i1=island.lattice_column(_nx+HALF)
   mut int k=0
   while k<props && _prop<=last {
      def stuff=island.props_rows(i0,i1,_prop,_prop+1)
      def int base=_sp.len/3
      _sp=_sp.extend(stuff["positions"])
      for index in stuff["indices"] { _si=_si.append(base+int(index)) }
      _prop+=1 k+=1
   }
   _prop>last
}

fn _ground() ptr {
   def int n=CELLS,row=CELLS+1
   def f64 west=_nx-HALF,north=_nz-HALF
   def ptr t=tri.create(2*n*n)
   if !t { return 0 }
   for j in range(n) { for i in range(n) {
         def f64 x0=west+float(i)*PACE,z0=north+float(j)*PACE,x1=x0+PACE,z1=z0+PACE
         if _covered(x0,z0,x1,z1) { continue }
         def f64 a=float(_h[j*row+i]),b=float(_h[j*row+i+1]),c=float(_h[(j+1)*row+i]),d=float(_h[(j+1)*row+i+1])
         ;; The island mesh's diagonal: (x+2,z) to (x,z+2).
         _=tri.add(t,x0,a,z0,x0,c,z1,x1,b,z0)
         _=tri.add(t,x1,b,z0,x0,c,z1,x1,d,z1)
      } }
   if !tri.build(t) { tri.destroy(t) return 0 }
   t
}

fn _props(int half) ptr {
   ;; Whole trunks and boulders stay in one half: split at a face boundary.
   def int faces=_si.len/3,cut=faces/2
   def int a0=half==0 ? 0 : cut,a1=half==0 ? cut : faces
   if a1<=a0 { return 0 }
   def ptr t=tri.create(a1-a0+1)
   if !t { return 0 }
   mut int k=a0*3
   while k<a1*3 {
      def int a=int(_si[k])*3,b=int(_si[k+1])*3,c=int(_si[k+2])*3
      _=tri.add(t,float(_sp[a]),float(_sp[a+1]),float(_sp[a+2]),float(_sp[b]),float(_sp[b+1]),float(_sp[b+2]),float(_sp[c]),float(_sp[c+1]),float(_sp[c+2]))
      k+=3
   }
   if !tri.build(t) { tri.destroy(t) return 0 }
   t
}

fn _step() bool {
   ;; One tree of the gathered tile a call; true when all three are done.
   def int stage=_fresh.len
   def ptr t=stage==0 ? _ground() : _props(stage-1)
   _fresh=_fresh.append(t)
   _fresh.len>=3
}

fn _swap() {
   _drop(_parts)
   mut list kept=[]
   for part in _fresh { if part { kept=kept.append(part) } }
   _parts=kept _fresh=[] _busy=false
   _h=[] _sp=[] _si=[]
   _cx=_nx _cz=_nz
}

fn update(ptr tree,f64 x,f64 z) {
   "Keep a terrain collision tile under the player wherever the island's mesh ends."
   if !tree { return }
   if tree!=_root { release() _root=tree }
   if _version!=relief.revision {
      ;; Invalidate partial rows as well as the finished tile.
      release() _root=tree _version=relief.revision
   }
   if _covered(x-HALF,z-HALF,x+HALF,z+HALF) {
      if _parts.len>0 || _busy { release() _root=tree }
      return
   }
   def f64 cx=STEP*float(int(x/STEP)),cz=STEP*float(int(z/STEP))-1.0
   if _parts.len==0 || abs(x-_cx)>HALF-PACE || abs(z-_cz)>HALF-PACE {
      ;; First use, or a jump past the tile: build it now.
      _start(cx,cz)
      while !_gather(CELLS+1,64) {}
      while !_step() {}
      _swap()
   } else if _busy {
      ;; About 25 frames a tile: 7 height rows or 2 lattice rows, then one tree.
      if _row<=CELLS || _prop<=island.lattice_row(_nz+HALF) { _=_gather(7,2) }
      else if _step() { _swap() }
   } else if abs(x-_cx)>STEP || abs(z-_cz)>STEP { _start(cx,cz) }
   for part in _parts { if !_linked(part) { _link(part) } }
}
