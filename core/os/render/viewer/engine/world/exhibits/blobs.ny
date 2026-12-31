;; SDF morph: metaballs and a shape that morphs, polygonized every frame
;; from one signed distance field and drawn physically lit with the
;; field's own gradient as the normal.
;;
;; Five balls orbit in a smooth union (polynomial smooth minimum, so two
;; balls bridge into one surface as they near). A sixth shape at the
;; centre morphs by blending its distance between a sphere, a rounded box
;; and a torus. Each ball has its own colour, and the surface colour is
;; blended by the same factor as the distance, so the paint flows across
;; the bridges (the material blend of a smooth-union SDF renderer).
;;
;; Polygonized by marching tetrahedra (six per cell) on an 18^3 grid over a
;; 1.3 m cube. The work is spread over frames (a few grid and cell rows a
;; call) into a back buffer; each finished mesh swaps to the front and is
;; replayed from the solid cache, so the cost is steady, about 2 ms a frame.
module core.os.render.viewer.engine.world.exhibits.blobs(advance,submit,version,draw,field,triangles_last,dist)
use core
use core.math (sin,cos,sqrt,abs)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os.render.viewer.engine.world.parts.solid as solid

def int N=18
def f64 SIZE=1.3
mut ptr _grid=0
mut ptr _cols=0
mut int _tris=0

fn triangles_last() int { _tris }
def list _paint=[[0.95,0.35,0.30],[0.98,0.72,0.20],[0.30,0.78,0.62],[0.32,0.55,0.95],[0.78,0.40,0.92],[0.90,0.90,0.92]]

;; Per frame: ball centres and radii (5 x 4) and the morph weights.
mut ptr _balls=0
mut f64 _m=0.0

fn _frame(f64 t) {
   if !_balls { _balls=malloc(8*20) }
   for i in range(5) {
      def f64 a=t*(0.6+0.13*float(i))+1.2566*float(i)
      def f64 rad=0.34+0.09*sin(t*0.7+float(i))
      write_f(_balls,i*4,rad*cos(a)) write_f(_balls,i*4+1,0.22*sin(t*0.9+2.1*float(i))) write_f(_balls,i*4+2,rad*sin(a))
      write_f(_balls,i*4+3,0.11+0.02*float(i%2))
   }
   _m=t*0.35-3.0*float(int(t*0.35/3.0))
}

;; The morphing core: sphere -> rounded box -> torus -> sphere.
fn _core(f64 x,f64 y,f64 z) f64 {
   def f64 sphere=sqrt(x*x+y*y+z*z)-0.2
   def f64 qx=abs(x)-0.13,qy=abs(y)-0.13,qz=abs(z)-0.13
   def f64 ox=high(qx,0.0),oy=high(qy,0.0),oz=high(qz,0.0)
   def f64 box=sqrt(ox*ox+oy*oy+oz*oz)+low(high(qx,high(qy,qz)),0.0)-0.05
   def f64 ring=sqrt(x*x+z*z)-0.19
   def f64 torus=sqrt(ring*ring+y*y)-0.07
   def f64 u=_m-float(int(_m))
   def f64 e=u*u*(3.0-2.0*u)
   if _m<1.0 { return sphere+(box-sphere)*e }
   if _m<2.0 { return box+(torus-box)*e }
   torus+(sphere-torus)*e
}

fn _dist(f64 x,f64 y,f64 z) f64 {
   mut f64 d=_core(x,y,z)
   for i in range(5) {
      def f64 dx=x-read_f(_balls,i*4),dy=y-read_f(_balls,i*4+1),dz=z-read_f(_balls,i*4+2)
      def f64 ball=sqrt(dx*dx+dy*dy+dz*dz)-read_f(_balls,i*4+3)
      def f64 h=low(1.0,high(0.0,0.5+0.5*(ball-d)/0.16))
      d=ball+(d-ball)*h-0.16*h*(1.0-h)
   }
   d
}

;; Packed colour at a point: the same blend as the distance, no lists.
mut ptr _pal=0

fn _color(f64 x,f64 y,f64 z) int {
   if !_pal {
      _pal=malloc(8*18)
      for i in range(6) { for q in range(3) { write_f(_pal,i*3+q,float(_paint[i][q])) } }
   }
   mut f64 d=_core(x,y,z)
   mut f64 r=read_f(_pal,15),g=read_f(_pal,16),b=read_f(_pal,17)
   for i in range(5) {
      def f64 dx=x-read_f(_balls,i*4),dy=y-read_f(_balls,i*4+1),dz=z-read_f(_balls,i*4+2)
      def f64 ball=sqrt(dx*dx+dy*dy+dz*dz)-read_f(_balls,i*4+3)
      def f64 h=low(1.0,high(0.0,0.5+0.5*(ball-d)/0.16))
      d=ball+(d-ball)*h-0.16*h*(1.0-h)
      def f64 w=1.0-h
      r+=(read_f(_pal,i*3)-r)*w g+=(read_f(_pal,i*3+1)-g)*w b+=(read_f(_pal,i*3+2)-b)*w
   }
   def int ri=int(low(1.0,high(0.0,r))*255.0),gi=int(low(1.0,high(0.0,g))*255.0),bi=int(low(1.0,high(0.0,b))*255.0)
   ri|(gi<<8)|(bi<<16)|0xff000000
}

;; Distance and colour at a point (centre-relative) for the current frame;
;; the colour blends by the same factor as the smooth union.
fn field(f64 x,f64 y,f64 z,f64 t) list {
   if !_balls { _frame(t) }
   mut f64 d=_core(x,y,z)
   mut f64 r=float(_paint[5][0]),g=float(_paint[5][1]),b=float(_paint[5][2])
   for i in range(5) {
      def f64 dx=x-read_f(_balls,i*4),dy=y-read_f(_balls,i*4+1),dz=z-read_f(_balls,i*4+2)
      def f64 ball=sqrt(dx*dx+dy*dy+dz*dz)-read_f(_balls,i*4+3)
      def f64 h=low(1.0,high(0.0,0.5+0.5*(ball-d)/0.16))
      d=ball+(d-ball)*h-0.16*h*(1.0-h)
      def c=_paint[i]
      r+=(float(c[0])-r)*(1.0-h) g+=(float(c[1])-g)*(1.0-h) b+=(float(c[2])-b)*(1.0-h)
   }
   [d,r,g,b]
}

fn _at(int i,int j,int k) int { (k*(N+1)+j)*(N+1)+i }

;; Tetrahedra of a cube by corner index (bit 0 x, bit 1 y, bit 2 z).
def list _tets=[[0,5,1,7],[0,1,3,7],[0,3,2,7],[0,2,6,7],[0,6,4,7],[0,4,5,7]]

;; _tets flattened into a table: corner q of tetrahedron i.
mut ptr _tet_tab=0

fn _tv(int i,int q) int { int(read_f(_tet_tab,i*4+q)) }

;; The current cell: per corner x, y, z, value, gradient (8 x 7), and three
;; cut points of the face being built (3 x 7: position, normal, colour).
mut ptr _cell=0
mut ptr _face=0

fn _g(int i,int j,int k) f64 {
   read_f(_grid,_at(i<0 ? 0 : (i>N ? N : i),j<0 ? 0 : (j>N ? N : j),k<0 ? 0 : (k>N ? N : k)))
}

;; The six tetrahedra of a cell share edges (all six the main diagonal):
;; each directed edge's cut is worked out once per cell and copied after.
mut ptr _cuts=0
mut ptr _cut_cell=0
mut int _cell_no=0

fn _cut(int slot,int a,int b) {
   def int e=a*8+b
   if read_f(_cut_cell,e)==float(_cell_no) {
      for q in range(7) { write_f(_face,slot*7+q,read_f(_cuts,e*7+q)) }
      return
   }
   _cut_new(slot,a,b)
   for q in range(7) { write_f(_cuts,e*7+q,read_f(_face,slot*7+q)) }
   write_f(_cut_cell,e,float(_cell_no))
}

fn _cut_new(int slot,int a,int b) {
   def f64 va=read_f(_cell,a*7+3),vb=read_f(_cell,b*7+3)
   def f64 s=va/(va-vb)
   for q in range(3) { write_f(_face,slot*7+q,read_f(_cell,a*7+q)+(read_f(_cell,b*7+q)-read_f(_cell,a*7+q))*s) }
   mut f64 nx=read_f(_cell,a*7+4)+(read_f(_cell,b*7+4)-read_f(_cell,a*7+4))*s
   mut f64 ny=read_f(_cell,a*7+5)+(read_f(_cell,b*7+5)-read_f(_cell,a*7+5))*s
   mut f64 nz=read_f(_cell,a*7+6)+(read_f(_cell,b*7+6)-read_f(_cell,a*7+6))*s
   def f64 l=sqrt(high(1e-12,nx*nx+ny*ny+nz*nz))
   write_f(_face,slot*7+3,nx/l) write_f(_face,slot*7+4,ny/l) write_f(_face,slot*7+5,nz/l)
   write_f(_face,slot*7+6,float(_color(read_f(_face,slot*7),read_f(_face,slot*7+1),read_f(_face,slot*7+2))))
}

;; Vertex buffers: 7 floats a vertex (position, normal, colour).
def int MAXV=12000
mut ptr _back=0
mut ptr _front=0
mut int _back_n=0
mut int _front_n=0
mut int _version=0
mut int _row=0
mut f64 _t=0.0

fn _put(int slot,f64 cx,f64 cy,f64 cz) {
   if _back_n>=MAXV { return }
   def int o=slot*7
   def int v=_back_n*7
   write_f(_back,v,cx+read_f(_face,o)) write_f(_back,v+1,cy+read_f(_face,o+1)) write_f(_back,v+2,cz+read_f(_face,o+2))
   write_f(_back,v+3,read_f(_face,o+3)) write_f(_back,v+4,read_f(_face,o+4)) write_f(_back,v+5,read_f(_face,o+5))
   write_f(_back,v+6,read_f(_face,o+6))
   _back_n+=1
}

;; Emit the face in _face slots 0, 1, 2, wound to look along the gradient.
fn _tri(f64 cx,f64 cy,f64 cz) {
   def f64 ux=read_f(_face,7)-read_f(_face,0),uy=read_f(_face,8)-read_f(_face,1),uz=read_f(_face,9)-read_f(_face,2)
   def f64 vx=read_f(_face,14)-read_f(_face,0),vy=read_f(_face,15)-read_f(_face,1),vz=read_f(_face,16)-read_f(_face,2)
   def f64 fx=uy*vz-uz*vy,fy=uz*vx-ux*vz,fz=ux*vy-uy*vx
   def f64 gx=read_f(_face,3)+read_f(_face,10)+read_f(_face,17)
   def f64 gy=read_f(_face,4)+read_f(_face,11)+read_f(_face,18)
   def f64 gz=read_f(_face,5)+read_f(_face,12)+read_f(_face,19)
   if fx*gx+fy*gy+fz*gz>0.0 { _put(0,cx,cy,cz) _put(1,cx,cy,cz) _put(2,cx,cy,cz) }
   else { _put(0,cx,cy,cz) _put(2,cx,cy,cz) _put(1,cx,cy,cz) }
   _tris+=1
}

fn _alloc() bool {
   if !_grid { _grid=malloc(8*(N+1)*(N+1)*(N+1)) _cell=malloc(8*56) _face=malloc(8*21) _back=malloc(8*7*MAXV) _front=malloc(8*7*MAXV) }
   if !_cuts {
      _cuts=malloc(8*7*64) _cut_cell=malloc(8*64)
      if _cut_cell { for e in range(64) { write_f(_cut_cell,e,-1.0) } }
   }
   if !_tet_tab {
      _tet_tab=malloc(8*24)
      ;; Literal corners: a module list literal can read back empty on the AOT route.
      def list t=[0,5,1,7, 0,1,3,7, 0,3,2,7, 0,2,6,7, 0,6,4,7, 0,4,5,7]
      if _tet_tab { for i in range(24) { write_f(_tet_tab,i,float(t[i])) } }
   }
   _grid && _cell && _face && _back && _front && _cuts && _cut_cell && _tet_tab
}

fn _grid_rows(int k0,int k1) {
   def f64 h=SIZE/float(N),o= -SIZE*0.5
   for k in range(k0,k1) {
      for j in range(N+1) {
         for i in range(N+1) { write_f(_grid,_at(i,j,k),_dist(o+h*float(i),o+h*float(j),o+h*float(k))) }
      }
   }
}

fn version() int { _version }

fn advance(f64 t,int rows=6) bool {
   "Do one slice of the next mesh (field time t is taken when it starts). True when a new mesh is ready."
   if !_alloc() { return false }
   def int stages=(N+1)+N
   if _row==0 { _t=t _frame(t) _back_n=0 _tris=0 }
   def int end=_row+rows>stages ? stages : _row+rows
   if _row<N+1 { _grid_rows(_row,int(low(float(N+1),float(end)))) }
   if end>N+1 { _cells(high(0.0,float(_row-(N+1))),end-(N+1),0.0,0.0,0.0) }
   _row=end
   if _row<stages { return false }
   _row=0
   def ptr swap=_front
   _front=_back _back=swap
   _front_n=_back_n
   _version+=1
   true
}

fn submit(f64 cx,f64 cy,f64 cz,f64 scale=1.0) {
   "Draw the front mesh at (cx, cy, cz), scaled, into the solid batch."
   for v in range(_front_n) {
      def int o=v*7
      solid.vertex_material(cx+read_f(_front,o)*scale,cy+read_f(_front,o+1)*scale,cz+read_f(_front,o+2)*scale,
         read_f(_front,o+3),read_f(_front,o+4),read_f(_front,o+5),int(read_f(_front,o+6)),5,0.22)
   }
}

fn draw(f64 cx,f64 cy,f64 cz,f64 t) {
   "Build a whole mesh for time t now and draw it (tests, stills)."
   _row=0
   while !advance(t,64) {}
   submit(cx,cy,cz)
}

fn _cells(f64 from,int k1,f64 cx,f64 cy,f64 cz) {
   def f64 h=SIZE/float(N),o= -SIZE*0.5
   def int k0=int(from)
   for k in range(k0,k1) {
      for j in range(N) {
         for i in range(N) {
            mut int below=0
            for c in range(8) { if read_f(_grid,_at(i+(c&1),j+((c>>1)&1),k+((c>>2)&1)))<0.0 { below+=1 } }
            if below==0 || below==8 { continue }
            _cell_no+=1
            for c in range(8) {
               def int a=i+(c&1),b=j+((c>>1)&1),e=k+((c>>2)&1)
               write_f(_cell,c*7,o+h*float(a)) write_f(_cell,c*7+1,o+h*float(b)) write_f(_cell,c*7+2,o+h*float(e))
               write_f(_cell,c*7+3,read_f(_grid,_at(a,b,e)))
               write_f(_cell,c*7+4,_g(a+1,b,e)-_g(a-1,b,e))
               write_f(_cell,c*7+5,_g(a,b+1,e)-_g(a,b-1,e))
               write_f(_cell,c*7+6,_g(a,b,e+1)-_g(a,b,e-1))
            }
            for ti in range(6) {
               def int t0=_tv(ti,0),t1=_tv(ti,1),t2=_tv(ti,2),t3=_tv(ti,3)
               def int m=(read_f(_cell,t0*7+3)<0.0 ? 1 : 0)|(read_f(_cell,t1*7+3)<0.0 ? 2 : 0)|(read_f(_cell,t2*7+3)<0.0 ? 4 : 0)|(read_f(_cell,t3*7+3)<0.0 ? 8 : 0)
               if m==0 || m==15 { continue }
               ;; One corner apart from the other three: one face.
               mut int lone= -1
               if m==1 || m==14 { lone=0 } elif m==2 || m==13 { lone=1 } elif m==4 || m==11 { lone=2 } elif m==8 || m==7 { lone=3 }
               if lone>=0 {
                  def int a=_tv(ti,lone)
                  mut int slot=0
                  for q in range(4) { if q!=lone { _cut(slot,a,_tv(ti,q)) slot+=1 } }
                  _tri(cx,cy,cz)
               } else {
                  ;; Two and two: a quad, as two faces.
                  mut int a0= -1,a1= -1,b0= -1,b1= -1
                  for q in range(4) {
                     def bool inside=(m>>q)&1==1
                     if inside { if a0<0 { a0=_tv(ti,q) } else { a1=_tv(ti,q) } }
                     else { if b0<0 { b0=_tv(ti,q) } else { b1=_tv(ti,q) } }
                  }
                  _cut(0,a0,b0) _cut(1,a0,b1) _cut(2,a1,b1) _tri(cx,cy,cz)
                  _cut(0,a0,b0) _cut(1,a1,b1) _cut(2,a1,b0) _tri(cx,cy,cz)
               }
            }
         }
      }
   }
}

fn dist(f64 x,f64 y,f64 z) f64 { "Distance only, for tests." _dist(x,y,z) }
