;; Render the same nodes the solver steps. Each grid borrows the shared
;; packed scratch buffer and is consumed before the next surface starts.
module core.os.render.viewer.play.museum.live(draw,hud,submit)
use core
use core.math (sin,cos,sqrt,abs,floor)
use core.math.physics.bvh (read_f,write_f)
use core.math.physics.soft as xp
use core.math.physics.wavetank as tank
use core.os.render as gfx
use core.os.render.viewer.base.shared (store_vertex64_typed)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.play.museum.lenses as lenses
use core.os.render.viewer.play.museum.dynamics as lab

fn _sphere(f64 x,f64 y,f64 z,f64 r,bool buoy) {
   def ptr g=solid.grid_buffer(17*32)
   if !g { return }
   mut int j=0
   while j<=16 {
      def f64 t=0.1963495408*float(j),ny=cos(t),s=sin(t)
      def int tint=buoy ? (j==6 || j==7 ? 0xffd5faff : 0xff2158ff) : 0xff4aa0e8
      mut int i=0
      while i<32 {
         def f64 a=0.1963495408*float(i),nx=s*sin(a),nz=s*cos(a)
         store_vertex64_typed(g,j*32+i,x+r*nx,y+r*ny,z+r*nz,buoy ? 40.0 : 48.0,0.24,tint,0,nx,ny,nz)
         i+=1
      }
      j+=1
   }
   solid.emit_grid(17,32,-1,true)
}

;; ---- Fine surfaces ------------------------------------------------------------
;; The solvers run on coarse grids. What is drawn is a smooth sheet through
;; their nodes, FINE times as dense each way, so neither water nor fabric
;; shows its cells.
def int FINE=3
mut ptr _coarse=0 ; the nodes of one field after the other
mut ptr _strips=0 ; refined along the rows
mut ptr _sheet=0 ; refined both ways
mut int _room=0

fn _open(int fields,int cols,int rows) bool {
   def int n=fields*((cols-1)*FINE+1)*((rows-1)*FINE+1)
   if n<=_room { return true }
   free(_coarse) free(_strips) free(_sheet)
   _coarse=malloc(8*n) _strips=malloc(8*n) _sheet=malloc(8*n)
   _room=_coarse && _strips && _sheet ? n : 0
   _room>0
}

fn _row(ptr from,int first,int stride,int n,ptr to,int at,int step) {
   ;; Catmull-Rom through n samples; the ends run on straight.
   mut int i=0
   while i<n-1 {
      def f64 b=read_f(from,first+i*stride),c=read_f(from,first+(i+1)*stride)
      def f64 a=i>0 ? read_f(from,first+(i-1)*stride) : 2.0*b-c
      def f64 d=i<n-2 ? read_f(from,first+(i+2)*stride) : 2.0*c-b
      mut int k=0
      while k<FINE {
         def f64 t=float(k)/float(FINE)
         write_f(to,at+(i*FINE+k)*step,b+0.5*t*(c-a+t*(2.0*a-5.0*b+4.0*c-d+t*(3.0*(b-c)+d-a))))
         k+=1
      }
      i+=1
   }
   write_f(to,at+(n-1)*FINE*step,read_f(from,first+(n-1)*stride))
}

fn _refine(int fields,int cols,int rows) {
   def int wide=(cols-1)*FINE+1,tall=(rows-1)*FINE+1
   for f in range(fields) {
      mut int r=0
      while r<rows { _row(_coarse,(f*rows+r)*cols,1,cols,_strips,r*wide,1) r+=1 }
      mut int c=0
      while c<wide { _row(_strips,c,wide,rows,_sheet,f*wide*tall+c,wide) c+=1 }
   }
}

fn _mix(int a,int b,f64 k) int {
   def f64 t=k<0.0 ? 0.0 : (k>1.0 ? 1.0 : k)
   mut int c=0xff000000,i=0
   while i<3 {
      def f64 u=float((a>>(8*i))&255),v=float((b>>(8*i))&255)
      c=c|(int(u+(v-u)*t)<<(8*i))
      i+=1
   }
   c
}

fn _tank(ptr p,f64 x,f64 z,bool debug) {
   if !_open(1,tank.W,tank.H) { return }
   for j in range(tank.H) { for i in range(tank.W) { write_f(_coarse,j*tank.W+i,tank.height(p,i,j)) } }
   _refine(1,tank.W,tank.H)
   def int wide=(tank.W-1)*FINE+1,tall=(tank.H-1)*FINE+1
   def f64 d=tank.DX/float(FINE)
   def ptr g=solid.grid_buffer((tall+1)*wide)
   if !g { return }
   ;; The first row folds down behind the glass. Its winding faces -Z.
   mut int j= -1
   while j<tall {
      def int row=(j<0 ? 0 : j)*wide
      mut int i=0
      while i<wide {
         def int k=row+i
         def f64 h=read_f(_sheet,k)
         def f64 l=read_f(_sheet,i>0 ? k-1 : k),r=read_f(_sheet,i<wide-1 ? k+1 : k)
         def f64 t=read_f(_sheet,j>0 ? k-wide : k),b=read_f(_sheet,j>=0 && j<tall-1 ? k+wide : k)
         def f64 nx=j<0 ? 0.0 : l-r,ny=j<0 ? 0.0 : 2.0*d,nz=j<0 ? -1.0 : t-b
         def f64 q=1.0/sqrt(nx*nx+ny*ny+nz*nz)
         mut int color=0xff8c5e0c
         if debug {
            color=h>0.0 ? _mix(0xff584033,0xff40cfff,h*70.0) : _mix(0xff584033,0xffff8339,-h*70.0)
         } elif j>=0 {
            ;; Deep in the troughs, light through the crests; where the
            ;; surface is a lens the light gathers, and steep tops break.
            def f64 lens=(l+r+t+b-4.0*h)/(d*d)
            color=h<0.0 ? _mix(0xffa88818,0xff7a4c08,-h*26.0) : _mix(0xffa88818,0xffd8d85a,h*22.0)
            if lens<0.0 { color=_mix(color,0xfff2ffd8,-lens*0.055) }
            def f64 steep=(nx*nx+nz*nz)/(4.0*d*d)
            if h>0.026 { color=_mix(color,0xffffffff,(h-0.026)*22.0*(0.35+2.5*steep)) }
         } else { color=_mix(0xff8c5e0c,0xffb8a040,0.45+h*9.0) }
         store_vertex64_typed(g,(j+1)*wide+i,x+d*float(i)-0.5*float(tank.W-1)*tank.DX,j<0 ? 0.832 : 1.015+h,
            z+d*float(j<0 ? 0 : j)-0.5*float(tank.H-1)*tank.DX,40.0,debug ? 0.85 : 0.07,color,0,nx*q,ny*q,nz*q)
         i+=1
      }
      j+=1
   }
   solid.emit_grid(tall+1,wide,-1,false)
   _sphere(x,1.015+tank.heave(p),z,0.10,true)
}

;; A satin flag: broad diagonal bands over deep red, a gold hem, and a sheen
;; that shows on every fold.
fn _weave(f64 u,f64 v) int {
   def f64 rim=min(min(u,1.0-u)*2.4,(1.0-v)*1.7)
   if rim<0.045 { return 0xff62c4f2 }
   if rim<0.062 { return 0xff1c2478 }
   def f64 band=u*2.4+v*1.7,f=band*2.0-floor(band*2.0)
   def f64 edge=min(f,1.0-f)
   f<0.5 ? _mix(0xff2a34b8,0xff3c50d8,edge*5.0) : _mix(0xff5e2c1c,0xff7a4028,edge*5.0)
}

fn _cloth(ptr p,f64 x,f64 z,bool debug) {
   def int n=lab.COLS,m=lab.ROWS
   if !_open(3,n,m) { return }
   mut int i=0
   while i<n*m {
      for f in range(3) { write_f(_coarse,f*n*m+i,xp.position(p,i,f)) }
      i+=1
   }
   _refine(3,n,m)
   def int wide=(n-1)*FINE+1,tall=(m-1)*FINE+1,all=wide*tall
   def ptr g=solid.grid_buffer(all)
   if !g { return }
   i=0
   while i<all {
      def int col=i%wide,row=i/wide
      def int l=col==0 ? i : i-1,r=col==wide-1 ? i : i+1,t=row==0 ? i : i-wide,b=row==tall-1 ? i : i+wide
      def f64 ax=read_f(_sheet,r)-read_f(_sheet,l),ay=read_f(_sheet,all+r)-read_f(_sheet,all+l),az=read_f(_sheet,2*all+r)-read_f(_sheet,2*all+l)
      def f64 bx=read_f(_sheet,b)-read_f(_sheet,t),by=read_f(_sheet,all+b)-read_f(_sheet,all+t),bz=read_f(_sheet,2*all+b)-read_f(_sheet,2*all+t)
      def f64 nx=ay*bz-az*by,ny=az*bx-ax*bz,nz=ax*by-ay*bx,k=1.0/sqrt(nx*nx+ny*ny+nz*nz+1e-14)
      mut int color=_weave(float(col)/float(wide-1),float(row)/float(tall-1))
      if debug {
         def f64 rest=(row==0 || row==tall-1 ? 1.0 : 2.0)*0.155/float(FINE),long=sqrt(bx*bx+by*by+bz*bz)
         color=row==0 && col%(4*FINE)==0 ? 0xffeaffff : _mix(0xffb7d43c,0xff296bff,(long/rest-1.0)*40.0)
      }
      store_vertex64_typed(g,row*wide+wide-1-col,x+read_f(_sheet,i),read_f(_sheet,all+i),z+read_f(_sheet,2*all+i),40.0,debug ? 0.9 : 0.42,color,0,nx*k,ny*k,nz*k)
      i+=1
   }
   solid.emit_grid(tall,wide,-1,false)
   _sphere(x+lab.ball(),1.65,z+0.16,0.37,false)
}

;; ---- The bust and its hair ------------------------------------------------
;; The solver moves forty guides, twenty a side from the nape to the temple.
;; Each neighbouring pair shares a seam on the scalp. Duplicate the seam
;; at the ends so tapering locks can part without stretching a web between tips.
def int GUIDES=20
def int ACROSS=5 ; columns from one guide to the next
def int COLUMNS=(ACROSS+1)*(GUIDES-1)
def int DOWN=21
def int FACE_ROWS=40
def int FACE_COLS=52
mut ptr _spots=0 ; rest of the skin: x y z and tone a corner
mut ptr _bust=0 ; the face, shaped once: position, normal

fn _bump(f64 x,f64 y,f64 cx,f64 cy,f64 rx,f64 ry) f64 {
   def f64 u=(x-cx)/rx,v=(y-cy)/ry,d=u*u+v*v
   d>=1.0 ? 0.0 : (1.0-d)*(1.0-d)
}

fn _feature(f64 theta,f64 phi,ptr out) {
   ;; A plain mannequin face: skull, tapered jaw, brow, nose, lips.
   def f64 ny=cos(theta),s=sin(theta),nx=s*sin(phi),nz= -s*cos(phi)
   def f64 low=ny<0.0 ? -ny : 0.0,jaw=low*low*(3.0-2.0*low),front=nz<0.0 ? -nz : 0.0
   mut f64 px=0.355*nx*(1.0-0.36*jaw),py=0.40*ny*(ny<0.0 ? 1.12 : 1.0),pz=0.395*nz*(1.0-0.22*jaw)
   pz-=0.075*jaw*front
   if front>0.0 {
      def f64 side=abs(px)
      def f64 bridge=_bump(px,py,0.0,-0.050,0.070,0.150),tip=_bump(px,py,0.0,-0.110,0.075,0.070)
      pz-=0.030*bridge+0.030*tip
      pz+=0.015*_bump(side,py,0.140,0.005,0.110,0.075)
      pz-=0.006*_bump(px,py,0.0,-0.212,0.095,0.030)+0.006*_bump(px,py,0.0,-0.250,0.080,0.030)
      pz-=0.012*_bump(px,py,0.0,-0.350,0.120,0.090)
   }
   store64_f64(out,px,0) store64_f64(out,py,8) store64_f64(out,pz,16)
}

fn _shape_bust() bool {
   if _bust { return true }
   _bust=malloc(48*FACE_ROWS*FACE_COLS)
   def ptr t=malloc(72)
   if !_bust || !t { free(_bust) free(t) _bust=0 return false }
   for j in range(FACE_ROWS) { for i in range(FACE_COLS) {
         ;; Columns crowd toward the face.
         def f64 u=6.2831853*float(i)/float(FACE_COLS),phi=u-0.55*sin(u),e=0.004
         mut f64 theta=3.14159265*float(j)/float(FACE_ROWS-1)
         def f64 at=theta<0.03 ? 0.03 : (theta>3.11 ? 3.11 : theta)
         _feature(theta,phi,t) _feature(at+e,phi,t+24) _feature(at,phi+e,t+48)
         def ptr out=_bust+48*(j*FACE_COLS+i)
         __copy_mem(out,t,24)
         _feature(at,phi,t)
         def f64 ax=load64_f64(t,24)-load64_f64(t,0),ay=load64_f64(t,32)-load64_f64(t,8),az=load64_f64(t,40)-load64_f64(t,16)
         def f64 bx=load64_f64(t,48)-load64_f64(t,0),by=load64_f64(t,56)-load64_f64(t,8),bz=load64_f64(t,64)-load64_f64(t,16)
         mut f64 nx=ay*bz-az*by,ny=az*bx-ax*bz,nz=ax*by-ay*bx
         mut f64 k=1.0/sqrt(nx*nx+ny*ny+nz*nz+0.000000000001)
         if nx*load64_f64(t,0)+ny*load64_f64(t,8)+nz*load64_f64(t,16)<0.0 { k= -k }
         store64_f64(out,nx*k,24) store64_f64(out,ny*k,32) store64_f64(out,nz*k,40)
      } }
   free(t)
   true
}

fn _head(f64 x,f64 z) {
   if !_shape_bust() { return }
   def ptr g=solid.grid_buffer(FACE_ROWS*FACE_COLS)
   if !g { return }
   for i in range(FACE_ROWS*FACE_COLS) {
      def ptr v=_bust+48*i
      store_vertex64_typed(g,i,x+load64_f64(v,0),2.05+load64_f64(v,8),z+load64_f64(v,16),40.0,0.46,0xffc3ccd6,0,
         load64_f64(v,24),load64_f64(v,32),load64_f64(v,40))
   }
   solid.emit_grid(FACE_ROWS,FACE_COLS,-1,true)
}

fn _shade(int from,int to,f64 k) int {
   mut int c=0xff000000
   for i in range(3) {
      def f64 a=float((from>>(8*i))&255),b=float((to>>(8*i))&255)
      c=c|(int(a+(b-a)*k)<<(8*i))
   }
   c
}

fn _smooth(f64 a,f64 b,f64 v) f64 { def f64 t=v<=a ? 0.0 : (v>=b ? 1.0 : (v-a)/(b-a)) t*t*(3.0-2.0*t) }

fn _along(ptr p,int guide,f64 t,int axis) f64 {
   ;; A smooth curve through the knots of one guide.
   def f64 u=t*float(lab.KNOTS-1)
   mut int j=int(u) if j>lab.KNOTS-2 { j=lab.KNOTS-2 }
   def f64 f=u-float(j)
   def int k=guide*lab.KNOTS+j
   def f64 b=xp.position(p,k,axis),c=xp.position(p,k+1,axis)
   def f64 a=j>0 ? xp.position(p,k-1,axis) : 2.0*b-c,d=j<lab.KNOTS-2 ? xp.position(p,k+2,axis) : 2.0*c-b
   b+0.5*f*(c-a+f*(2.0*a-5.0*b+4.0*c-d+f*(3.0*(b-c)+d-a)))
}

fn _mane(ptr p,f64 x,f64 z,int half) {
   if !_spots { _spots=malloc(32*COLUMNS*DOWN) }
   if !_spots { return }
   ;; The guides at every height first, then the skin between them.
   def f64 side=half==0 ? -1.0 : 1.0
   for r in range(DOWN) {
      def f64 v=float(r)/float(DOWN-1)
      for c in range(COLUMNS) {
         def int g=c/(ACROSS+1)
         def f64 f=float(c%(ACROSS+1))/float(ACROSS),across=2.0*f-1.0
         ;; Locks end at different heights, each in a point of its own.
         def f64 cut=0.84+0.16*abs(sin(float(g)*2.3+float(half))),t=v*(1.0-(1.0-cut)*_smooth(0.52,1.0,v))
         def f64 draw=_smooth(0.62,1.0,v),w=0.5+0.5*across*(1.0-0.90*draw)
         def int k=half*GUIDES+g
         mut f64 px=_along(p,k,t,0)*(1.0-w)+_along(p,k+1,t,0)*w
         mut f64 py=_along(p,k,t,1)*(1.0-w)+_along(p,k+1,t,1)*w
         mut f64 pz=_along(p,k,t,2)*(1.0-w)+_along(p,k+1,t,2)*w
         ;; The two sides close over the parting.
         if r==0 { px*=0.025 py=2.05+0.432 pz*=1.04 }
         ;; Shared broad waves, then variation in each free end. Lock the
         ;; secondary motion to the guide coordinates to keep it on the head.
         def f64 wave=draw*(0.012+0.014*draw)*sin(11.0*v+float(g)*1.78+side)
         px+=side*wave pz+=0.7*wave
         def f64 up=py>2.05 ? py-2.05 : 0.0,len_=1.0/sqrt(px*px+up*up+pz*pz+0.0001)
         def f64 round=sqrt(max(0.0,1.0-across*across)),fat=0.012+(0.026+0.010*sin(float(g)*1.7))*round*_smooth(0.0,0.22,v)*(1.0-0.55*draw)
         px+=px*len_*fat py+=up*len_*fat pz+=pz*len_*fat
         def ptr at=_spots+32*(r*COLUMNS+c)
         store64_f64(at,px,0) store64_f64(at,py,8) store64_f64(at,pz,16)
         ;; Dark in the grooves and at the root, light over the round.
         store64_f64(at,(0.24+0.62*round)*(0.55+0.45*_smooth(0.0,0.35,v))+0.10*sin(float(g)*3.1)+0.16*draw,24)
      }
   }
   for lock in range(GUIDES-1) {
      def ptr g=solid.grid_buffer((ACROSS+1)*DOWN)
      if !g { return }
      for r in range(DOWN) { for c in range(ACROSS+1) {
            def int col=lock*(ACROSS+1)+c,i=r*COLUMNS+col
            def ptr at=_spots+32*i,l=at-(c>0 ? 32 : 0),h=at+(c<ACROSS ? 32 : 0)
            def ptr a=_spots+32*(r>0 ? i-COLUMNS : i),b=_spots+32*(r<DOWN-1 ? i+COLUMNS : i)
            def f64 ux=load64_f64(h,0)-load64_f64(l,0),uy=load64_f64(h,8)-load64_f64(l,8),uz=load64_f64(h,16)-load64_f64(l,16)
            def f64 vx=load64_f64(b,0)-load64_f64(a,0),vy=load64_f64(b,8)-load64_f64(a,8),vz=load64_f64(b,16)-load64_f64(a,16)
            def f64 px=load64_f64(at,0),py=load64_f64(at,8),pz=load64_f64(at,16)
            mut f64 nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx
            if nx*nx+ny*ny+nz*nz<1e-14 { nx=px ny=max(py-2.05,0.0) nz=pz }
            mut f64 k=1.0/sqrt(nx*nx+ny*ny+nz*nz+1e-16)
            if nx*px+ny*max(py-2.05,0.0)+nz*pz<0.0 { k= -k }
            def f64 tone=min(1.0,max(0.0,load64_f64(at,24))),v=float(r)/float(DOWN-1)
            def f64 u=(float(lock)+float(c)/float(ACROSS))/float(GUIDES-1)
            def int tint=tone<0.5 ? _shade(0xff141222,0xff264077,2.0*tone) : _shade(0xff264077,0xff6095ce,2.0*tone-1.0)
            store_vertex64_typed(g,r*(ACROSS+1)+c,x+px,py,z+pz,41.0+u,v,tint,0,nx*k,ny*k,nz*k)
         } }
      solid.emit_grid(DOWN,ACROSS+1,-1,false)
      ;; A few fine flyaways separate from the silhouette below the part.
      def ptr strand=solid.grid_buffer(2*DOWN)
      if !strand { return }
      for r in range(DOWN) {
         def f64 v=float(r)/float(DOWN-1),phase=float(lock)*2.41+side
         def ptr base=_spots+32*(r*COLUMNS+lock*(ACROSS+1)+2)
         def f64 px=load64_f64(base,0),py=load64_f64(base,8),pz=load64_f64(base,16)
         def f64 up=max(0.0,py-2.05),inv=1.0/sqrt(px*px+pz*pz+up*up+0.00001)
         def f64 lift=(0.012+0.010*sin(phase+v*9.0))*_smooth(0.08,0.72,v)+0.006*v
         for edge in range(2) {
            def f64 d=0.012*v*sin(v*8.0+phase)+(edge==0 ? -1.0 : 1.0)*0.0026*(1.0-v*v)
            store_vertex64_typed(strand,2*r+edge,x+px+(px*lift-pz*d)*inv,py+up*lift*inv,z+pz+(pz*lift+px*d)*inv,
               40.0,0.44,lock%3==0 ? 0xff507eb3 : 0xff2e4878,0,px*inv,up*inv,pz*inv)
         }
      }
      solid.emit_grid(DOWN,2,-1,false)
   }
}

fn _guides(ptr p,f64 x,f64 z) {
   ;; What the solver sees: every guide as a thin line, pinned knots in blue.
   for i in range(lab.LOCKS) {
      def f64 a=0.16+2.15*float(i%GUIDES)/19.0,side=i<GUIDES ? -1.0 : 1.0,dx=side*cos(a),dz= -sin(a)
      def ptr g=solid.grid_buffer(2*lab.KNOTS)
      if !g { return }
      for j in range(lab.KNOTS) {
         def int k=i*lab.KNOTS+j,color=j<2 ? 0xff47beff : 0xffd5eb51
         def f64 px=x+xp.position(p,k,0),py=xp.position(p,k,1),pz=z+xp.position(p,k,2)
         for edge in range(2) {
            def f64 d=(edge==0 ? -side : side)*0.005
            store_vertex64_typed(g,j*2+edge,px+dx*d,py,pz+dz*d,40.0,0.34,color,0,-side*dz,0.0,side*dx)
         }
      }
      solid.emit_grid(lab.KNOTS,2,-1,false)
   }
}

fn _hair(ptr p,f64 x,f64 z,bool debug) {
   _head(x,z)
   if debug { _guides(p,x,z) } else { _mane(p,x,z,0) _mane(p,x,z,1) }
}

fn submit(int i) {
   if !lab.visible(i) || !lab.data(i) { return }
   def ptr p=lab.data(i)
   def f64 x=plan.live_x(i)
   if i==0 { _tank(p,x,plan.LIVE_Z,lab.debug(i)) }
   elif i==1 { _cloth(p,x,plan.LIVE_Z,lab.debug(i)) }
   else { _hair(p,x,plan.LIVE_Z,lab.debug(i)) }
}

fn draw(list world) {
   if !lab.visible(0) && !lab.visible(1) && !lab.visible(2) { return }
   gfx.set_model_matrix(world)
   gfx.set_unlit(false)
   mut int i=0
   while i<3 {
      if lab.visible(i) && gfx.world_box_visible(plan.live_x(i),1.75,plan.LIVE_Z,2.2,1.7,1.8) { lab.show(i) submit(i) }
      i+=1
   }
   solid.flush()
}

def list _titles=["01    Ripple tank","02    Wind cloth","03    Hair dynamics"]
def list _help=["Splash","Gust","Comb"]
def list _legend=["Gold crests / blue troughs","Orange above 2% stretch","Gold roots / cyan guides"]
def list _measure=["Peak","Billow","Tip drift"]
mut int _last= -1,_sample= -1
mut str _hint=""

fn hud(int font,f64 w,f64 h) {
   def int i=lab.active()
   if w<320.0 || h<320.0 { return }
   if i<0 {
      def str note=lenses.caption()
      if note=="" { return }
      def f64 span=w<440.0 ? w-12.0 : 424.0
      gfx.draw_rect_sharp((w-span)*0.5,h*0.17-17.0,span,34.0,gui.theme_color_alpha("popup",0.94),7.0)
      gfx.draw_text_centered(font,note,w*0.5,h*0.17,gui.theme_color("text"))
      return
   }
   def int key=i+(lab.debug(i) ? 4 : 0)+(lab.paused() ? 8 : 0),sample=lab.steps()/9
   if key!=_last || (lab.debug(i) && sample!=_sample) {
      _last=key _sample=sample
      _hint=lab.debug(i) ? _legend[i]+"    "+_measure[i]+" "+to_str(int(1000.0*lab.reading(i)))+" mm" :
      "Shoot or use pads     "+_help[i]+"    /    Inspect"
      if lab.paused() { _hint="Paused    /    Step on "+_help[i]+" to resume" }
   }
   def f64 wide=w<460.0 ? w-12.0 : 448.0
   gfx.draw_rect_sharp((w-wide)*0.5,h*0.17-26.0,wide,52.0,gui.theme_color_alpha("popup",0.94),7.0)
   gfx.draw_text_centered(font,_titles[i],w*0.5,h*0.17-10.0,gui.theme_color("text"))
   gfx.draw_text_centered(font,w<440.0 && lab.debug(i) && !lab.paused() ? _legend[i] : _hint,w*0.5,h*0.17+10.0,gui.theme_color("text_dim"))
}
