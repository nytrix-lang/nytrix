;; Rooms and doorways. A room is a box with walls. From outside, what is in it
;; shows only through a door, or over a wall when there is no roof; from inside
;; the same holds for the world outside. A box that passes the view's six planes
;; is asked here too, so nothing is drawn, posed or stepped behind a wall.
;;
;;   rooms.build([[x0,x1,z0,z1,top,roofed,[[axis,at,from,to,top],..]],..])
;;     axis 0: a door in a wall across x, `at` its x, from..to along z.
;;     axis 1: a door in a wall across z, `at` its z, from..to along x.
;;   rooms.aim(planes)   take the eye from a view's planes (clusters.ny)
;;   rooms.sees(...)     may any of this world box show?
;;
;; Rooms are given in the scene's own metres. The renderer may draw that scene
;; scaled and moved: place() takes the matrix, and until it has been called no
;; room hides anything. sees() takes world boxes, shows() boxes in scene metres.
;;
;; Every answer errs towards true. The eye comes out of the planes, so a scope,
;; a portal and a mirror each get their own; a view without one eye (a shadow
;; map) asks nothing.
module core.os.render.viewer.graphics.visibility.rooms(build,forget,total,aim,off,on,eye,inside,sees,shows,cull,sealed,cast,casts,place)
use core
use core.math (abs)
use core.math.physics.bvh (read_f,write_f)
use core.os.render.viewer.graphics.geometry.clusters as clusters

;; A room is ROOM numbers: x0 x1 z0 z1 top roofed doors inside, then DOORS
;; doors of 5: axis at from to top.
def int DOORS=6
def int ROOM=38

;; Half a wall and the reveal of a door.
def f64 WALL=0.35
mut ptr _rooms=0
mut int _count=0
mut bool _on=false
mut int _sealed= -1
mut bool _placed=false
mut f64 _size=1.0,_tx=0.0,_ty=0.0,_tz=0.0
mut f64 _ex=0.0,_ey=0.0,_ez=0.0

fn forget() {
   if _rooms { free(_rooms) }
   _rooms=0 _count=0 _on=false _sealed= -1 _placed=false
}

fn build(list rooms) {
   "Replace the rooms. They stay until the next build or forget."
   forget()
   if rooms.len==0 { return }
   _rooms=zalloc(rooms.len*ROOM*8)
   if !_rooms { return }
   for i in range(rooms.len) {
      def list r=rooms[i],doors=r[6]
      def ptr p=_rooms+i*ROOM*8
      for k in range(5) { write_f(p,k,float(r[k])) }
      write_f(p,5,bool(r[5]) ? 1.0 : 0.0)
      def int n=doors.len>DOORS ? DOORS : doors.len
      write_f(p,6,float(n))
      for j in range(n) {
         def list door=doors[j]
         for k in range(5) { write_f(p,8+j*5+k,float(door[k])) }
      }
   }
   _count=rooms.len
}

fn place(list world) {
   "Say how scene metres become world space. Only an even scale and a move are followed; anything else turns the rooms off."
   def int a=world.len>=18 ? 2 : 0
   if world.len<16 { _placed=false return }
   def f64 s=float(world[a])
   _placed=s>0.0 && abs(float(world[a+5])-s)<0.0001*s && abs(float(world[a+10])-s)<0.0001*s &&
   abs(float(world[a+1]))+abs(float(world[a+2]))+abs(float(world[a+4]))+abs(float(world[a+6]))+abs(float(world[a+8]))+abs(float(world[a+9]))<0.0001*s
   if !_placed { _on=false _sealed= -1 return }
   _size=s _tx=float(world[a+12]) _ty=float(world[a+13]) _tz=float(world[a+14])
}

fn total() int { _count }

fn off() { _on=false }

fn on() bool { _on }

fn eye() list { [_ex,_ey,_ez] }

fn aim(ptr planes) bool {
   "Find the eye where three sides of the view meet. False, and no room asks anything, when they do not."
   _on=false
   if _count==0 || !_placed || !planes { return false }
   def f64 ax=read_f(planes,8),ay=read_f(planes,9),az=read_f(planes,10),ad=read_f(planes,11)
   def f64 bx=read_f(planes,12),by=read_f(planes,13),bz=read_f(planes,14),bd=read_f(planes,15)
   def f64 cx=read_f(planes,16),cy=read_f(planes,17),cz=read_f(planes,18),cd=read_f(planes,19)
   def f64 ux=by*cz-bz*cy,uy=bz*cx-bx*cz,uz=bx*cy-by*cx,det=ax*ux+ay*uy+az*uz
   if abs(det)<0.00001 { return false }
   def f64 vx=cy*az-cz*ay,vy=cz*ax-cx*az,vz=cx*ay-cy*ax
   def f64 wx=ay*bz-az*by,wy=az*bx-ax*bz,wz=ax*by-ay*bx
   _ex=(-(ad*ux+bd*vx+cd*wx)/det-_tx)/_size
   _ey=(-(ad*uy+bd*vy+cd*wy)/det-_ty)/_size
   _ez=(-(ad*uz+bd*vz+cd*wz)/det-_tz)/_size
   for i in range(_count) {
      def ptr p=_rooms+i*ROOM*8
      ;; 1 inside, 0 outside, 2 in the wall itself: then this room hides nothing.
      def bool wide=_ex>read_f(p,0)-WALL && _ex<read_f(p,1)+WALL && _ez>read_f(p,2)-WALL && _ez<read_f(p,3)+WALL
      def bool deep=_ex>read_f(p,0)+WALL && _ex<read_f(p,1)-WALL && _ez>read_f(p,2)+WALL && _ez<read_f(p,3)-WALL
      def bool under=read_f(p,5)<0.5 || _ey<read_f(p,4)
      write_f(p,7,deep && under ? 1.0 : (wide && under ? 2.0 : 0.0))
   }
   _on=true
   _sealed= -1
   def int at=inside()
   if at>=0 && read_f(_rooms+at*ROOM*8,5)>0.5 && !_door_in_view(planes,_rooms+at*ROOM*8) { _sealed=at }
   true
}

fn _door_in_view(ptr planes,ptr p) bool {
   ;; Two metres to spare: shadows are drawn first, with the last frame's answer.
   for j in range(int(read_f(p,6))) {
      def ptr q=p+(8+j*5)*8
      def bool across=read_f(q,0)<0.5
      def f64 at=read_f(q,1),mid=(read_f(q,2)+read_f(q,3))*0.5,half=(read_f(q,3)-read_f(q,2))*0.5+2.0
      def f64 x=across ? at : mid,z=across ? mid : at,hx=across ? 2.0 : half,hz=across ? half : 2.0
      if clusters.intersects_extents(planes,x*_size+_tx,1.5*_size+_ty,z*_size+_tz,hx*_size,4.0*_size,hz*_size) { return true }
   }
   false
}

fn sealed() int { "The roofed room the last view was in with none of its doors in sight, or -1." _sealed }

fn casts(f64 cx,f64 cy,f64 cz,f64 hx,f64 hy,f64 hz) bool {
   "May this world box throw a shadow anyone sees?"
   if _sealed<0 || _count==0 { return true }
   def ptr p=_rooms+_sealed*ROOM*8
   def f64 x=(cx-_tx)/_size,z=(cz-_tz)/_size,w=hx/_size+WALL,d=hz/_size+WALL
   x+w>read_f(p,0) && x-w<read_f(p,1) && z+d>read_f(p,2) && z-d<read_f(p,3)
}

fn cast(ptr boxes,ptr flags,int n,ptr slab,int stride,int vis_off) int {
   "Keep a shadow map to the sealed room's own parts: nothing else throws a shadow anyone sees. How many went."
   if _sealed<0 || _count==0 || !boxes || !flags || !slab { return 0 }
   def ptr p=_rooms+_sealed*ROOM*8
   def f64 x0=(read_f(p,0)-WALL)*_size+_tx,x1=(read_f(p,1)+WALL)*_size+_tx,z0=(read_f(p,2)-WALL)*_size+_tz,z1=(read_f(p,3)+WALL)*_size+_tz
   mut int gone=0
   mut int i=0
   while i<n {
      if load8(flags,i)==1 && load32(slab,i*stride+vis_off)!=0 {
         def ptr b=boxes+i*48
         def f64 cx=read_f(b,0),cz=read_f(b,2),hx=read_f(b,3),hz=read_f(b,5)
         if cx+hx<x0 || cx-hx>x1 || cz+hz<z0 || cz-hz>z1 { store32(slab,0,i*stride+vis_off) gone+=1 }
      }
      i+=1
   }
   gone
}

fn inside() int {
   "The number of the room the eye is in, or -1."
   if !_on { return -1 }
   for i in range(_count) { if read_f(_rooms+i*ROOM*8,7)==1.0 { return i } }
   -1
}

fn _through(ptr p,f64 cx,f64 cy,f64 cz,f64 hx,f64 hy,f64 hz) bool {
   def int n=int(read_f(p,6))
   for j in range(n) {
      def ptr q=p+(8+j*5)*8
      def bool across=read_f(q,0)<0.5
      def f64 at=read_f(q,1),from=read_f(q,2)-WALL,to=read_f(q,3)+WALL,top=read_f(q,4)+WALL
      def f64 eu=across ? _ex : _ez,ea=across ? _ez : _ex
      def f64 cu=across ? cx : cz,hu=across ? hx : hz,ca=across ? cz : cx,ha=across ? hz : hx
      def f64 d=at-eu
      if abs(d)<WALL+0.1 {
         if ea>from-0.2 && ea<to+0.2 { return true }
         continue
      }
      ;; Only what reaches past the door's plane.
      if d>0.0 ? cu+hu<at-WALL : cu-hu>at+WALL { continue }
      def f64 u=(cu-eu)/d,w=hu/abs(d)
      def f64 a=from-ea,b=to-ea,c=top-_ey
      if (ca-ea)+ha-u*a+w*abs(a)<0.0 { continue }
      if (ca-ea)-ha-u*b-w*abs(b)>0.0 { continue }
      if (cy-_ey)-hy-u*c-w*abs(c)>0.0 { continue }
      return true
   }
   false
}

fn _above(f64 side,f64 eu,f64 cu,f64 hu,f64 rise,f64 high) bool {
   ;; May the line from the eye clear the wall at `side` on its way to the box?
   def f64 d=side-eu
   if abs(d)<WALL { return true }
   if d>0.0 ? cu+hu<side : cu-hu>side { return false }
   high-(cu-eu)/d*rise+hu*abs(rise/d)>0.0
}

fn _over(ptr p,f64 cx,f64 cy,f64 cz,f64 hx,f64 hy,f64 hz) bool {
   if read_f(p,5)>0.5 { return false }
   def f64 rise=read_f(p,4)-0.1-_ey,high=cy+hy-_ey
   _above(read_f(p,0),_ex,cx,hx,rise,high) || _above(read_f(p,1),_ex,cx,hx,rise,high) ||
   _above(read_f(p,2),_ez,cz,hz,rise,high) || _above(read_f(p,3),_ez,cz,hz,rise,high)
}

fn sees(f64 cx,f64 cy,f64 cz,f64 hx,f64 hy,f64 hz) bool {
   "May any part of this world box show past the walls? Centre and half extents."
   if !_on { return true }
   shows((cx-_tx)/_size,(cy-_ty)/_size,(cz-_tz)/_size,hx/_size,hy/_size,hz/_size)
}

fn shows(f64 cx,f64 cy,f64 cz,f64 hx,f64 hy,f64 hz) bool {
   "The same for a box in scene metres."
   if !_on { return true }
   for i in range(_count) {
      def ptr p=_rooms+i*ROOM*8
      def f64 at=read_f(p,7)
      if at==2.0 { continue }
      def f64 x0=read_f(p,0),x1=read_f(p,1),z0=read_f(p,2),z1=read_f(p,3)
      if at==1.0 {
         ;; Inside: whatever touches the room, its walls included, shows.
         if cx+hx>x0-WALL && cx-hx<x1+WALL && cz+hz>z0-WALL && cz-hz<z1+WALL { continue }
      } else {
         ;; Outside: only what stands wholly within the walls can be hidden.
         if cx-hx<x0+0.05 || cx+hx>x1-0.05 || cz-hz<z0+0.05 || cz+hz>z1-0.05 { continue }
         if read_f(p,5)>0.5 && cy+hy>read_f(p,4) { continue }
      }
      if !_through(p,cx,cy,cz,hx,hy,hz) && !_over(p,cx,cy,cz,hx,hy,hz) { return false }
   }
   true
}

fn cull(ptr boxes,ptr flags,int n,ptr slab,int stride,int vis_off) int {
   "Hide the parts of a slab that clusters.cull_boxes kept and no doorway shows. How many went."
   if !_on || !boxes || !flags || !slab { return 0 }
   mut int gone=0
   mut int i=0
   while i<n {
      if load8(flags,i)==1 && load32(slab,i*stride+vis_off)!=0 {
         def ptr b=boxes+i*48
         if !sees(read_f(b,0),read_f(b,1),read_f(b,2),read_f(b,3),read_f(b,4),read_f(b,5)) { store32(slab,0,i*stride+vis_off) gone+=1 }
      }
      i+=1
   }
   gone
}
