;; Cloth pennants for flag poles: a triangular flag of 9 x 5 particles
;; whose hoist column is pinned to the pole. Verlet steps at 90 Hz with
;; structural, shear and bend links (8 passes, so it barely stretches);
;; light-cloth gravity, and wind along the same
;; direction the grass leans (meadow.glsl), gusting and pushing on the
;; cloth by how square it faces the wind. Drawn two-sided through the
;; solid batch with per-triangle shading.
module core.os.render.viewer.engine.world.pennant(draw)
use core
use core.math (sin,cos,sqrt,abs)
use core.math.physics.bvh (low,high)
use core.tbuf (f64buf_new,f64buf_load,f64buf_store,i64buf_new,i64buf_load,i64buf_store)
use core.os.render.viewer.environment.weather as weather
use core.os.render.viewer.engine.world.solid as solid

def int COLS=9
def int ROWS=5
def int COUNT=45
def f64 STEP=0.011111111111111112
def int SLOTS=8
def int LINKS=270

;; All state lives in module buffers indexed by slot (no handles in dicts):
;; positions and previous positions (COUNT x 3 per slot), link rest
;; lengths (LINKS per slot), and per slot [clock, carried time].
mut ptr _links=0
mut int _link_count=0
mut ptr _pos=0
mut ptr _old=0
mut ptr _rests=0
mut ptr _times=0
mut list _ids=[]

;; Pairs of particle indices: rows, columns, both diagonals, and every
;; second column for stiffness against folding.
fn _build_links() {
   if _links { return }
   def int most=COUNT*6
   _links=i64buf_new(most*2)
   mut int n=0
   mut int c=0
   while c<COLS {
      mut int r=0
      while r<ROWS {
         def int i=c*ROWS+r
         if r+1<ROWS { _=i64buf_store(_links,n*2,i) _=i64buf_store(_links,n*2+1,i+1) n+=1 }
         if c+1<COLS {
            _=i64buf_store(_links,n*2,i) _=i64buf_store(_links,n*2+1,i+ROWS) n+=1
            if r+1<ROWS {
               _=i64buf_store(_links,n*2,i) _=i64buf_store(_links,n*2+1,i+ROWS+1) n+=1
               _=i64buf_store(_links,n*2,i+1) _=i64buf_store(_links,n*2+1,i+ROWS) n+=1
            }
         }
         if c+2<COLS { _=i64buf_store(_links,n*2,i) _=i64buf_store(_links,n*2+1,i+2*ROWS) n+=1 }
         r+=1
      }
      c+=1
   }
   _link_count=n
}

;; Rest shape in the flag's own frame: u along the fly (0 at the pole),
;; v down from the top. The hoist spans `tall`; the tip sits at mid height.
fn _rest(int i,f64 tall,f64 fly) list {
   def int c=i/ROWS,r=i%ROWS
   def f64 u=float(c)/float(COLS-1),k=float(r)/float(ROWS-1)
   [fly*u,-(tall*k*(1.0-u)+0.5*tall*u)]
}

fn _make(int slot,f64 x,f64 y,f64 z,f64 tall,f64 fly,f64 ox,f64 oz) {
   _build_links()
   if !_pos {
      _pos=f64buf_new(SLOTS*COUNT*3) _old=f64buf_new(SLOTS*COUNT*3)
      _rests=f64buf_new(SLOTS*LINKS) _times=f64buf_new(SLOTS*2)
   }
   def int base=slot*COUNT*3
   mut int i=0
   while i<COUNT {
      def at=_rest(i,tall,fly)
      def f64 u=float(at[0]),v=float(at[1])
      _=f64buf_store(_pos,base+i*3,x+ox*u) _=f64buf_store(_pos,base+i*3+1,y+v) _=f64buf_store(_pos,base+i*3+2,z+oz*u)
      _=f64buf_store(_old,base+i*3,x+ox*u) _=f64buf_store(_old,base+i*3+1,y+v) _=f64buf_store(_old,base+i*3+2,z+oz*u)
      i+=1
   }
   mut int k=0
   while k<_link_count {
      def int a=base+i64buf_load(_links,k*2)*3,b=base+i64buf_load(_links,k*2+1)*3
      def f64 dx=f64buf_load(_pos,a)-f64buf_load(_pos,b),dy=f64buf_load(_pos,a+1)-f64buf_load(_pos,b+1),dz=f64buf_load(_pos,a+2)-f64buf_load(_pos,b+2)
      _=f64buf_store(_rests,slot*LINKS+k,sqrt(dx*dx+dy*dy+dz*dz))
      k+=1
   }
   _=f64buf_store(_times,slot*2,0.0) _=f64buf_store(_times,slot*2+1,0.0)
}

;; One 90 Hz step: integrate the free particles, pin the hoist, then relax
;; the links. `base` is the slot's first coordinate.
fn _step(int slot,f64 x,f64 y,f64 z,f64 tall,f64 clock,f64 seed) {
   def int base=slot*COUNT*3
   ;; Wind: the grass's direction, gusting; a little crosswise flutter.
   def f64 gust=0.55+0.45*sin(clock*1.3+seed)*sin(clock*0.71+seed*2.0)
   def f64 force=3.5+6.5*weather.speed()*gust
   def f64 wx=0.8854*force+0.9*sin(clock*2.9+seed),wz=0.4648*force+0.9*cos(clock*2.3+seed*1.7)
   def f64 h2=STEP*STEP
   mut int i=ROWS
   while i<COUNT {
      def int c=i/ROWS,r=i%ROWS
      ;; The cloth's normal from its neighbours, for how it catches wind.
      mut int ia=i
      mut int ib=i
      mut int ja=i
      mut int jb=i
      if c+1<COLS { ia=i+ROWS }
      if c>0 { ib=i-ROWS }
      if r+1<ROWS { ja=i+1 }
      if r>0 { jb=i-1 }
      def int pa=base+ia*3,pb=base+ib*3,qa=base+ja*3,qb=base+jb*3
      def f64 ax=f64buf_load(_pos,pa)-f64buf_load(_pos,pb),ay=f64buf_load(_pos,pa+1)-f64buf_load(_pos,pb+1),az=f64buf_load(_pos,pa+2)-f64buf_load(_pos,pb+2)
      def f64 bx=f64buf_load(_pos,qa)-f64buf_load(_pos,qb),by=f64buf_load(_pos,qa+1)-f64buf_load(_pos,qb+1),bz=f64buf_load(_pos,qa+2)-f64buf_load(_pos,qb+2)
      mut f64 nx=ay*bz-az*by
      mut f64 ny=az*bx-ax*bz
      mut f64 nz=ax*by-ay*bx
      def f64 nl=sqrt(nx*nx+ny*ny+nz*nz)
      mut f64 push=0.0
      if nl>0.000001 { nx=nx/nl ny=ny/nl nz=nz/nl push=nx*wx+nz*wz }
      def f64 fx=wx*0.9+nx*push*2.6,fy=ny*push*2.6-4.5,fz=wz*0.9+nz*push*2.6
      def int at=base+i*3
      mut int k=0
      while k<3 {
         def f64 now=f64buf_load(_pos,at+k),old=f64buf_load(_old,at+k)
         mut f64 a=fx
         if k==1 { a=fy }
         if k==2 { a=fz }
         _=f64buf_store(_old,at+k,now)
         _=f64buf_store(_pos,at+k,now+(now-old)*0.97+a*h2)
         k+=1
      }
      i+=1
   }
   mut int r=0
   while r<ROWS {
      def int at=base+r*3
      _=f64buf_store(_pos,at,x) _=f64buf_store(_pos,at+1,y-tall*float(r)/float(ROWS-1)) _=f64buf_store(_pos,at+2,z)
      _=f64buf_store(_old,at,x) _=f64buf_store(_old,at+1,y-tall*float(r)/float(ROWS-1)) _=f64buf_store(_old,at+2,z)
      r+=1
   }
   mut int pass=0
   while pass<8 {
      mut int k=0
      while k<_link_count {
         def int la=i64buf_load(_links,k*2),lb=i64buf_load(_links,k*2+1)
         def int a=base+la*3,b=base+lb*3
         def f64 dx=f64buf_load(_pos,b)-f64buf_load(_pos,a),dy=f64buf_load(_pos,b+1)-f64buf_load(_pos,a+1),dz=f64buf_load(_pos,b+2)-f64buf_load(_pos,a+2)
         def f64 d=sqrt(dx*dx+dy*dy+dz*dz)
         if d>0.000001 {
            def f64 want=f64buf_load(_rests,slot*LINKS+k)
            mut f64 wa=1.0
            mut f64 wb=1.0
            if la<ROWS { wa=0.0 }
            if lb<ROWS { wb=0.0 }
            if wa+wb>0.0 {
               def f64 q=(d-want)/d/(wa+wb)
               _=f64buf_store(_pos,a,f64buf_load(_pos,a)+dx*q*wa) _=f64buf_store(_pos,a+1,f64buf_load(_pos,a+1)+dy*q*wa) _=f64buf_store(_pos,a+2,f64buf_load(_pos,a+2)+dz*q*wa)
               _=f64buf_store(_pos,b,f64buf_load(_pos,b)-dx*q*wb) _=f64buf_store(_pos,b+1,f64buf_load(_pos,b+1)-dy*q*wb) _=f64buf_store(_pos,b+2,f64buf_load(_pos,b+2)-dz*q*wb)
            }
         }
         k+=1
      }
      pass+=1
   }
}

fn _face(int base,int a,int b,int c,f64 tr,f64 tg,f64 tb) {
   def int pa=base+a*3,pb=base+b*3,pc=base+c*3
   def f64 ax=f64buf_load(_pos,pa),ay=f64buf_load(_pos,pa+1),az=f64buf_load(_pos,pa+2)
   def f64 bx=f64buf_load(_pos,pb),by=f64buf_load(_pos,pb+1),bz=f64buf_load(_pos,pb+2)
   def f64 cx=f64buf_load(_pos,pc),cy=f64buf_load(_pos,pc+1),cz=f64buf_load(_pos,pc+2)
   def f64 ux=bx-ax,uy=by-ay,uz=bz-az,vx=cx-ax,vy=cy-ay,vz=cz-az
   def f64 nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx
   def f64 nl=sqrt(nx*nx+ny*ny+nz*nz)
   mut f64 lit=0.62
   ;; Two-sided: light from a high sun on either face, soft in the folds.
   if nl>0.0000001 { lit=0.50+0.55*abs((nx*0.42+ny*0.80+nz*0.30)/nl) }
   def int color=solid.pack([tr*lit,tg*lit,tb*lit])
   solid.vertex(ax,ay,az,color) solid.vertex(bx,by,bz,color) solid.vertex(cx,cy,cz,color)
   solid.vertex(ax,ay,az,color) solid.vertex(cx,cy,cz,color) solid.vertex(bx,by,bz,color)
}

fn _slot(int id) int {
   mut int i=0
   while i<_ids.len { if int(_ids[i])==id { return i } i+=1 }
   -1
}

fn draw(int id,f64 x,f64 y,f64 z,f64 tall,f64 fly,f64 now,list tint,any eye=0) {
   "Step and draw pennant `id` hoisted at [x, y, z] (its top) on a pole: hoist `tall`, fly length `fly`, colour `tint`. With `eye` ([x, y, z]) a flag past 30 m holds its shape and one past 90 m is not drawn."
   mut f64 far=0.0
   if is_list(eye) && eye.len==3 {
      def f64 ex=float(eye[0])-x,ey=float(eye[1])-y,ez=float(eye[2])-z
      far=ex*ex+ey*ey+ez*ez
   }
   if far>8100.0 { return }
   mut int slot=_slot(id)
   if slot<0 {
      if _ids.len>=SLOTS { return }
      slot=_ids.len
      _ids=_ids.append(id)
      _make(slot,x,y,z,tall,fly,0.8854,0.4648)
      _=f64buf_store(_times,slot*2,now)
   }
   def f64 last=f64buf_load(_times,slot*2)
   mut f64 dt=now-last
   if dt<0.0 || dt>0.25 { dt=STEP }
   _=f64buf_store(_times,slot*2,now)
   mut f64 left=f64buf_load(_times,slot*2+1)+dt
   mut int steps=0
   if far>900.0 { left=0.0 }
   while left>=STEP && steps<6 {
      _step(slot,x,y,z,tall,now-left,float(id)*1.37)
      left-=STEP
      steps+=1
   }
   if left>STEP { left=0.0 }
   _=f64buf_store(_times,slot*2+1,left)
   def int base=slot*COUNT*3
   def f64 tr=float(tint[0]),tg=float(tint[1]),tb=float(tint[2])
   mut int c=0
   while c<COLS-1 {
      mut int r=0
      while r<ROWS-1 {
         def int i=c*ROWS+r
         _face(base,i,i+ROWS,i+1,tr,tg,tb)
         _face(base,i+1,i+ROWS,i+ROWS+1,tr,tg,tb)
         r+=1
      }
      c+=1
   }
}
