;; Things that leave the hand: spent magazines, thrown weapons, struck targets.
;; Each is one box. Its corners meet the scene, so it topples, rolls off an
;; edge and lies flat on whatever face it lands on. The stage solver keeps
;; its own exact replay; this one is small, warm and only for props.
module core.os.render.viewer.engine.world.weapons.loose(checkpoint,restore,guide,create,destroy,toss,strike,walker,update,frame,take,quat,settle,motion,relocate)
use core
use core.math (sqrt,abs,sin)
use core.math.physics.bvh (low,high,read_f,write_f)
use core.math.physics.trace as cast
use core.common as cmn
use core.os.render.viewer.engine.game as engine_game
use core.os.render.viewer.graphics.geometry.quaternion (qslerp,qmul,qinverse,qaxes)

def int LIMIT=48

;; Slot: position, velocity, rotation, spin, inverse mass, half extents,
;; inverse inertia, seconds alive, quiet time, asleep, handle, speed, and
;; corners resting on other items this step.
def int WIDE=32

;; Contact: arm, normal, bias, effective mass, normal and friction impulse.
def int TOUCH=16
def int P=0
def int V=3
def int Q=6
def int W=10
def int IM=13
def int HALF=14
def int II=17
def int AGE=20
def int QUIET=21
def int REST=22
def int ID=23
def int SPEED=24
def int HELD=25
def f64 H=0.008333333333333333

;; How far outside a box a corner still counts as touching it.
def f64 SLACK=0.006

fn create(ptr tree) dict {
   def int bytes=(LIMIT*WIDE+64*TOUCH+32+2*LIMIT)*8
   def ptr m=malloc(bytes)
   memset(m,0,bytes)
   {"world":m,"tree":tree,"query":cast.query(),"items":[],"tick":0.0,"knocks":[],"next":1,"walk":[]}
}

fn checkpoint(dict set) bytes {
   ;; Only the persistent slots travel in time. Keep the allocator,
   ;; query pointer, contact scratch space and current tree in place.
   def bytes slots=bytes(LIMIT*WIDE*8)
   memcpy(slots,set["world"],slots.len)
   slots
}

fn restore(dict set,bytes slots) {
   if slots.len==LIMIT*WIDE*8 && set.get("world",0) {
      memcpy(set["world"],slots,slots.len)
      set["knocks"]=[] set["walk_from"]=[]
   }
}

fn destroy(dict set) {
   def ptr m=set.get("world",0)
   if m { free(m) }
   def ptr q=set.get("query",0)
   if q { free(q) }
   set["world"]=0 set["query"]=0 set["items"]=[]
}

fn _without(list items,int gone) list {
   mut list out=[]
   for i in range(items.len) { if i!=gone { out=out.append(items[i]) } }
   out
}

;; Rotation whose columns are the three unit axes of a right-handed frame.
fn quat(list x,list y,list z) list { qaxes(x,y,z) }

fn _slot(ptr m,int id) int {
   for i in range(LIMIT) { if int(read_f(m,i*WIDE+ID))==id { return i*WIDE } }
   -1
}

fn _state(ptr m,int a) list {
   [read_f(m,a),read_f(m,a+1),read_f(m,a+2),read_f(m,a+Q),read_f(m,a+Q+1),read_f(m,a+Q+2),read_f(m,a+Q+3)]
}

;; Rotate xyz by the body (sign 1) or into its axes (sign -1); result at `o`.
fn _spin(ptr m,int a,f64 sign,f64 x,f64 y,f64 z,int o) {
   def f64 u=read_f(m,a+Q)*sign,v=read_f(m,a+Q+1)*sign,t=read_f(m,a+Q+2)*sign,s=read_f(m,a+Q+3)
   def f64 cx=2.0*(v*z-t*y),cy=2.0*(t*x-u*z),cz=2.0*(u*y-v*x)
   write_f(m,o,x+s*cx+v*cz-t*cy) write_f(m,o+1,y+s*cy+t*cx-u*cz) write_f(m,o+2,z+s*cz+u*cy-v*cx)
}

def int TMP=LIMIT*WIDE+64*TOUCH

;; Per step: each item's slot, then one item's near partners.
def int SLOTS=TMP+32
def int NEAR=SLOTS+LIMIT

;; World inverse inertia times a vector; result at TMP+3.
fn _turned(ptr m,int a,f64 x,f64 y,f64 z) {
   _spin(m,a,-1.0,x,y,z,TMP)
   _spin(m,a,1.0,read_f(m,TMP)*read_f(m,a+II),read_f(m,TMP+1)*read_f(m,a+II+1),read_f(m,TMP+2)*read_f(m,a+II+2),TMP+3)
}

fn _push(ptr m,int a,f64 rx,f64 ry,f64 rz,f64 jx,f64 jy,f64 jz) {
   def f64 k=read_f(m,a+IM)
   write_f(m,a+V,read_f(m,a+V)+jx*k) write_f(m,a+V+1,read_f(m,a+V+1)+jy*k) write_f(m,a+V+2,read_f(m,a+V+2)+jz*k)
   _turned(m,a,ry*jz-rz*jy,rz*jx-rx*jz,rx*jy-ry*jx)
   for i in range(3) { write_f(m,a+W+i,read_f(m,a+W+i)+read_f(m,TMP+3+i)) }
}

fn _wake(ptr m,int a) { write_f(m,a+REST,0.0) write_f(m,a+QUIET,0.0) }

fn toss(dict set,str kind,list p,list q,list half,f64 mass,list v,list spin,f64 keep= -1.0) int {
   "Add a box. `half` are its half extents in its own axes, `keep` the seconds it stays, below zero for good."
   def ptr m=set["world"]
   if !m { return 0 }
   mut items=set["items"]
   ;; A full world gives up its oldest spent item.
   if items.len>=LIMIT {
      for i in range(items.len) { if float(items[i]["keep"])>=0.0 { write_f(m,_slot(m,int(items[i]["id"]))+ID,0.0) items=_without(items,i) break } }
      set["items"]=items
   }
   def int a=_slot(m,0)
   if a<0 { return 0 }
   def int id=int(set["next"])
   set["next"]=id+1
   memset(m+a*8,0,WIDE*8)
   mut list h=[]
   for k in range(3) {
      write_f(m,a+k,float(p[k])) write_f(m,a+V+k,float(v[k])) write_f(m,a+W+k,float(spin[k]))
      h=h.append(high(0.006,float(half[k])))
      write_f(m,a+HALF+k,float(h[k]))
   }
   for k in range(4) { write_f(m,a+Q+k,float(q[k])) }
   write_f(m,a+IM,1.0/mass)
   for k in range(3) {
      def f64 e=float(h[(k+1)%3]),f=float(h[(k+2)%3])
      write_f(m,a+II+k,3.0/(mass*(e*e+f*f)))
   }
   write_f(m,a+ID,float(id))
   def now=_state(m,a)
   set["items"]=items.append({"id":id,"kind":kind,"half":h,"mass":mass,"keep":keep,"age":0.0,"last":now,"now":now})
   id
}

fn motion(dict set,int id) list {
   "Position, velocity, rotation and world spin of one item, or [] when it is gone."
   def ptr m=set["world"]
   if !m { return [] }
   def int a=_slot(m,id)
   if a<0 { return [] }
   [[read_f(m,a),read_f(m,a+1),read_f(m,a+2)],[read_f(m,a+V),read_f(m,a+V+1),read_f(m,a+V+2)],
      [read_f(m,a+Q),read_f(m,a+Q+1),read_f(m,a+Q+2),read_f(m,a+Q+3)],[read_f(m,a+W),read_f(m,a+W+1),read_f(m,a+W+2)]]
}

fn relocate(dict set,int id,list p,list v,list q,list w) {
   "Move an item at once (a gate): no interpolation streak from the old place."
   def ptr m=set["world"]
   def int i=_find(set,id)
   if !m || i<0 { return }
   def int a=_slot(m,id)
   if a<0 { return }
   for k in range(3) { write_f(m,a+k,float(p[k])) write_f(m,a+V+k,float(v[k])) write_f(m,a+W+k,float(w[k])) }
   for k in range(4) { write_f(m,a+Q+k,float(q[k])) }
   _wake(m,a)
   def now=_state(m,a)
   def item=set["items"][i]
   item["last"]=now item["now"]=now
}

fn settle(dict set,int id) {
   "Treat a body placed at rest (a stack, not a throw) as old enough to touch others from its first step."
   def ptr m=set["world"]
   def int a=_slot(m,id)
   if a>=0 { write_f(m,a+AGE,0.5) }
}

fn strike(dict set,int id,list at,list push) {
   "Hit an item at a world point with a momentum in kg m/s."
   def ptr m=set["world"]
   def int a=_slot(m,id)
   if a<0 { return }
   _wake(m,a)
   _push(m,a,float(at[0])-read_f(m,a),float(at[1])-read_f(m,a+1),float(at[2])-read_f(m,a+2),float(push[0]),float(push[1]),float(push[2]))
}

;; Damped velocity servo. Retain the prop solver and its contacts, even
;; when the player drags a box into a wall or swings it into a target.
fn guide(dict set,int id,list goal,f64 dt,list orientation=[]) {
   def ptr m=set["world"]
   def int a=_slot(m,id)
   if a<0 || dt<=0.0 { return }
   _wake(m,a)
   def f64 step=low(0.05,dt),blend=step*19.0/(1.0+step*19.0)
   ;; World-space angular drive. Always take the short quaternion arc.
   ;; Only change velocities, leaving contacts and inertia to the solver.
   mut list error=[]
   mut f64 drive=0.0
   if orientation.len==4 {
      def current=[read_f(m,a+Q),read_f(m,a+Q+1),read_f(m,a+Q+2),read_f(m,a+Q+3)]
      error=qmul(orientation,qinverse(current))
      def f64 scalar=float(error[3])
      drive=(scalar<0.0 ? -1.0 : 1.0)*low(26.0,6.0/sqrt(high(0.00001,1.0-scalar*scalar)))
   }
   def f64 spin_blend=step*32.0/(1.0+step*32.0)
   for k in range(3) {
      def f64 delta=float(goal[k])-read_f(m,a+k)
      def f64 v=read_f(m,a+V+k),want=low(9.0,high(-9.0,delta*8.0))
      write_f(m,a+V+k,v+(want-v)*blend+(k==1 ? 9.81*step : 0.0))
      def f64 spin=read_f(m,a+W+k)
      write_f(m,a+W+k,error.len==4 ? spin+(drive*float(error[k])-spin)*spin_blend : spin/(1.0+step*5.0))
   }
}

fn walker(dict set,f64 x,f64 y,f64 z,f64 vx,f64 vy,f64 vz,f64 height) {
   "Where the player stands, so feet and shoulders push things."
   set["walk"]=[x,y,z,vx,vy,vz,height]
}

fn _find(dict set,int id) int {
   def items=set["items"]
   ;; Toss appends monotonically increasing IDs and take preserves order.
   ;; Most permanent props still occupy their original slot.
   if id>0 && id<=items.len && int(items[id-1]["id"])==id { return id-1 }
   mut int first=0,end=items.len
   while first<end {
      def int mid=(first+end)/2
      def int current=int(items[mid]["id"])
      if current==id { return mid }
      if current<id { first=mid+1 } else { end=mid }
   }
   -1
}

fn take(dict set,int id) {
   "Remove one item, for a hand that picked it up."
   def int i=_find(set,id)
   if i<0 { return }
   def ptr m=set["world"]
   def int a=_slot(m,id)
   if a>=0 { write_f(m,a+ID,0.0) }
   set["items"]=_without(set["items"],i)
}

fn frame(dict set,int id) list {
   "Position and rotation between the last two steps."
   def int i=_find(set,id)
   if i<0 { return [] }
   def item=set["items"][i],a=item["last"],b=item["now"]
   ;; A body at rest keeps one pose list. Callers only read it.
   def rest=item.get("rest",0)
   mut bool still=true
   for k in range(7) { if float(a[k])!=float(b[k]) { still=false break } }
   if still && is_list(rest) {
      def p=rest[0],q=rest[1]
      if float(p[0])==float(b[0]) && float(p[1])==float(b[1]) && float(p[2])==float(b[2]) &&
      float(q[0])==float(b[3]) && float(q[1])==float(b[4]) && float(q[2])==float(b[5]) && float(q[3])==float(b[6]) { return rest }
   }
   if still {
      def pose=[[float(b[0]),float(b[1]),float(b[2])],[float(b[3]),float(b[4]),float(b[5]),float(b[6])]]
      item["rest"]=pose
      return pose
   }
   def f64 t=low(1.0,float(set["tick"])/H)
   [[float(a[0])+(float(b[0])-float(a[0]))*t,float(a[1])+(float(b[1])-float(a[1]))*t,float(a[2])+(float(b[2])-float(a[2]))*t],
      qslerp([a[3],a[4],a[5],a[6]],[b[3],b[4],b[5],b[6]],t)]
}

fn _speed_at(ptr m,int a,int o,int axis) f64 {
   def f64 rx=read_f(m,o),ry=read_f(m,o+1),rz=read_f(m,o+2),wx=read_f(m,a+W),wy=read_f(m,a+W+1),wz=read_f(m,a+W+2)
   if axis==0 { return read_f(m,a+V)+wy*rz-wz*ry }
   if axis==1 { return read_f(m,a+V+1)+wz*rx-wx*rz }
   read_f(m,a+V+2)+wx*ry-wy*rx
}

;; Record one contact of body `a`: arm r, normal n, gap, speed of the other
;; side along n. Returns the new count.
fn _touch(ptr m,int a,int n,f64 rx,f64 ry,f64 rz,f64 nx,f64 ny,f64 nz,f64 gap,f64 other) int {
   if n>=16 { return n }
   def int o=LIMIT*WIDE+n*TOUCH
   write_f(m,o,rx) write_f(m,o+1,ry) write_f(m,o+2,rz)
   write_f(m,o+3,nx) write_f(m,o+4,ny) write_f(m,o+5,nz)
   def f64 vn=_speed_at(m,a,o,0)*nx+_speed_at(m,a,o,1)*ny+_speed_at(m,a,o,2)*nz
   ;; Wanted speed along the normal: close the gap, press out of a
   ;; penetration softly, or spring back from a hard landing.
   mut f64 want=gap>0.0 ? -gap/H : low(1.6,-gap*0.22/H)
   if vn-other< -0.7 && gap<0.004 { want=high(want,-0.30*(vn-other)) }
   write_f(m,o+6,want+other)
   def f64 cx=ry*nz-rz*ny,cy=rz*nx-rx*nz,cz=rx*ny-ry*nx
   _turned(m,a,cx,cy,cz)
   write_f(m,o+7,1.0/(read_f(m,a+IM)+cx*read_f(m,TMP+3)+cy*read_f(m,TMP+4)+cz*read_f(m,TMP+5)))
   for k in range(4) { write_f(m,o+8+k,0.0) }
   if vn<read_f(m,TMP+8) { write_f(m,TMP+8,vn) }
   n+1
}

fn _corner(ptr m,int a,int c,int o) {
   def f64 x=read_f(m,a+HALF),y=read_f(m,a+HALF+1),z=read_f(m,a+HALF+2)
   _spin(m,a,1.0,(c&1)==0 ? -x : x,(c&2)==0 ? -y : y,(c&4)==0 ? -z : z,o)
}

;; A sphere against the box of body `a`. The box is pushed, the sphere is not.
fn _ball(ptr m,int a,int n,f64 x,f64 y,f64 z,f64 r,f64 vx,f64 vy,f64 vz) int {
   _spin(m,a,-1.0,x-read_f(m,a),y-read_f(m,a+1),z-read_f(m,a+2),TMP)
   mut f64 far=0.0
   for k in range(3) {
      def f64 e=read_f(m,a+HALF+k),l=read_f(m,TMP+k)
      write_f(m,TMP+k,low(e,high(-e,l)))
      write_f(m,TMP+3+k,low(e,high(-e,l))-l)
      far+=read_f(m,TMP+3+k)*read_f(m,TMP+3+k)
   }
   if far>=r*r { return n }
   mut f64 d=sqrt(far)
   if d<1e-7 {
      ;; The centre lies in the box. Find the minimum translation face
      ;; and push the box in the opposite direction.
      mut int axis=0
      mut f64 gap=1e9
      for k in range(3) {
         def f64 depth=read_f(m,a+HALF+k)-abs(read_f(m,TMP+k))
         if depth<gap { gap=depth axis=k }
         write_f(m,TMP+3+k,0.0)
      }
      def f64 sign=read_f(m,TMP+axis)<0.0 ? -1.0 : 1.0
      write_f(m,TMP+axis,sign*read_f(m,a+HALF+axis))
      write_f(m,TMP+3+axis,-sign)
      d= -gap
   }
   def f64 scale=far<1e-14 ? 1.0 : 1.0/d
   def f64 nx=read_f(m,TMP+3)*scale,ny=read_f(m,TMP+4)*scale,nz=read_f(m,TMP+5)*scale
   _spin(m,a,1.0,read_f(m,TMP),read_f(m,TMP+1),read_f(m,TMP+2),TMP+9)
   _spin(m,a,1.0,nx,ny,nz,TMP+12)
   _wake(m,a)
   def f64 ux=read_f(m,TMP+12),uy=read_f(m,TMP+13),uz=read_f(m,TMP+14)
   ;; Once a fast capsule has passed the contact plane, its trailing
   ;; samples must not drag the prop back or pin it against the floor.
   def f64 approach=vx*ux+vy*uy+vz*uz
   if vx*vx+vy*vy+vz*vz>64.0 && approach<1.0 { return n }
   _touch(m,a,n,read_f(m,TMP+9),read_f(m,TMP+10),read_f(m,TMP+11),ux,uy,uz,d-r,low(16.0,approach))
}

;; Gravity is already in the speed (update adds it before the pairs).
fn _step(ptr m,int a,ptr q,ptr tree,list walk) {
   write_f(m,TMP+8,0.0)
   mut int n=0
   def f64 px=read_f(m,a),py=read_f(m,a+1),pz=read_f(m,a+2)
   for c in range(8) {
      _corner(m,a,c,TMP+9)
      def f64 rx=read_f(m,TMP+9),ry=read_f(m,TMP+10),rz=read_f(m,TMP+11)
      ;; Look from the centre, which never enters a wall, to where the
      ;; corner is about to be.
      def int o=TMP+9
      def f64 dx=rx+H*_speed_at(m,a,o,0),dy=ry+H*_speed_at(m,a,o,1)-0.003,dz=rz+H*_speed_at(m,a,o,2)
      def f64 stretch=1.0+0.004/sqrt(dx*dx+dy*dy+dz*dz+0.000001)
      if !cast.ray(q,tree,px,py,pz,dx*stretch,dy*stretch,dz*stretch) { continue }
      def f64 f=cast.fraction(q)*stretch
      mut f64 nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
      if nx*dx+ny*dy+nz*dz>0.0 { nx= -nx ny= -ny nz= -nz }
      n=_touch(m,a,n,rx,ry,rz,nx,ny,nz,(rx-dx*f)*nx+(ry-dy*f)*ny+(rz-dz*f)*nz,0.0)
   }
   if walk.len==7 && read_f(m,a+AGE)>0.4 {
      def f64 x=float(walk[0]),y=float(walk[1]),z=float(walk[2]),tall=float(walk[6])
      for k in range(4) { n=_ball(m,a,n,x,y+0.20+(tall-0.40)*float(k)/3.0,z,0.21,float(walk[3]),float(walk[4]),float(walk[5])) }
   }
   for pass in range(8) {
      for i in range(n) {
         def int o=LIMIT*WIDE+i*TOUCH
         def f64 nx=read_f(m,o+3),ny=read_f(m,o+4),nz=read_f(m,o+5)
         def f64 vx=_speed_at(m,a,o,0),vy=_speed_at(m,a,o,1),vz=_speed_at(m,a,o,2),vn=vx*nx+vy*ny+vz*nz,mass=read_f(m,o+7)
         def f64 old=read_f(m,o+8),load=high(0.0,old+(read_f(m,o+6)-vn)*mass),j=load-old
         write_f(m,o+8,load)
         ;; Friction opposes the slide, up to a share of the load.
         mut f64 tx=read_f(m,o+9)-(vx-nx*vn)*mass*0.8,ty=read_f(m,o+10)-(vy-ny*vn)*mass*0.8,tz=read_f(m,o+11)-(vz-nz*vn)*mass*0.8
         def f64 most=0.55*load,size=sqrt(tx*tx+ty*ty+tz*tz)
         if size>most { def f64 k=size>0.0000001 ? most/size : 0.0 tx*=k ty*=k tz*=k }
         def f64 ox=read_f(m,o+9),oy=read_f(m,o+10),oz=read_f(m,o+11)
         write_f(m,o+9,tx) write_f(m,o+10,ty) write_f(m,o+11,tz)
         _push(m,a,read_f(m,o),read_f(m,o+1),read_f(m,o+2),nx*j+tx-ox,ny*j+ty-oy,nz*j+tz-oz)
      }
   }
   def bool held=n>0 || read_f(m,a+HELD)>0.0
   write_f(m,a+HELD,0.0)
   def f64 drag=held ? 1.0-1.1*H : 1.0-0.05*H,calm=held ? 1.0-2.6*H : 1.0-0.25*H
   for k in range(3) {
      write_f(m,a+V+k,read_f(m,a+V+k)*drag)
      write_f(m,a+W+k,low(40.0,high(-40.0,read_f(m,a+W+k)*calm)))
      write_f(m,a+k,read_f(m,a+k)+H*read_f(m,a+V+k))
   }
   ;; A narrow post can pass between all eight corner rays. Sweep the
   ;; inscribed sphere only when the centre moves more than its radius.
   def f64 dx=read_f(m,a)-px,dy=read_f(m,a+1)-py,dz=read_f(m,a+2)-pz
   def f64 radius=low(read_f(m,a+HALF),low(read_f(m,a+HALF+1),read_f(m,a+HALF+2)))
   if dx*dx+dy*dy+dz*dz>radius*radius && cast.sphere(q,tree,px,py,pz,dx,dy,dz,radius) {
      def f64 nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
      def f64 inward=dx*nx+dy*ny+dz*nz
      if inward< -0.00001 {
         def f64 stop=0.001-(1.0-cast.fraction(q))*inward
         for axis in range(3) {
            def f64 normal=axis==0 ? nx : (axis==1 ? ny : nz)
            write_f(m,a+axis,read_f(m,a+axis)+normal*stop)
            write_f(m,a+V+axis,read_f(m,a+V+axis)-1.3*normal*inward/H)
         }
         write_f(m,TMP+8,low(read_f(m,TMP+8),inward/H))
      }
   }
   def f64 u=read_f(m,a+Q),v=read_f(m,a+Q+1),t=read_f(m,a+Q+2),s=read_f(m,a+Q+3)
   def f64 x=0.5*H*read_f(m,a+W),y=0.5*H*read_f(m,a+W+1),z=0.5*H*read_f(m,a+W+2)
   def f64 e=u+s*x+y*t-z*v,f=v+s*y+z*u-x*t,g=t+s*z+x*v-y*u,h=s-x*u-y*v-z*t
   def f64 k=1.0/sqrt(e*e+f*f+g*g+h*h)
   write_f(m,a+Q,e*k) write_f(m,a+Q+1,f*k) write_f(m,a+Q+2,g*k) write_f(m,a+Q+3,h*k)
   _separate(m,a,q,tree)
   write_f(m,a+AGE,read_f(m,a+AGE)+H)
   mut f64 slow=0.0
   for i in range(3) { slow+=read_f(m,a+V+i)*read_f(m,a+V+i)+0.02*read_f(m,a+W+i)*read_f(m,a+W+i) }
   write_f(m,a+QUIET,held && slow<0.0016 ? read_f(m,a+QUIET)+H : 0.0)
   if read_f(m,a+QUIET)>0.5 { write_f(m,a+REST,1.0) for i in range(3) { write_f(m,a+V+i,0.0) write_f(m,a+W+i,0.0) } }
}

;; After the move no corner may stay inside the scene. Look from the centre
;; to each corner and lift the box out along the surface normal, dropping
;; the speed that drove it in. Two rounds settle a corner pushed by another.
fn _separate(ptr m,int a,ptr q,ptr tree) {
   for round in range(2) {
      mut bool moved=false
      for c in range(8) {
         _corner(m,a,c,TMP+9)
         def f64 rx=read_f(m,TMP+9),ry=read_f(m,TMP+10),rz=read_f(m,TMP+11)
         if !cast.ray(q,tree,read_f(m,a),read_f(m,a+1),read_f(m,a+2),rx,ry,rz) { continue }
         def f64 f=cast.fraction(q)
         if f>=1.0 { continue }
         mut f64 nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
         if nx*rx+ny*ry+nz*rz>0.0 { nx= -nx ny= -ny nz= -nz }
         def f64 deep=-(1.0-f)*(rx*nx+ry*ny+rz*nz)
         if deep<=0.0005 { continue }
         for k in range(3) { write_f(m,a+k,read_f(m,a+k)+deep*(k==0 ? nx : (k==1 ? ny : nz))) }
         def f64 vn=read_f(m,a+V)*nx+read_f(m,a+V+1)*ny+read_f(m,a+V+2)*nz
         if vn<0.0 { write_f(m,a+V,read_f(m,a+V)-vn*nx) write_f(m,a+V+1,read_f(m,a+V+1)-vn*ny) write_f(m,a+V+2,read_f(m,a+V+2)-vn*nz) }
         moved=true
      }
      if !moved { return }
   }
}

;; Corners of one box inside another push the two apart.
;; still: 0 both move, 1 a is held, 2 b is held (it is at rest and acts as
;; ground, so pushes on it neither sink it nor tip it).
fn _pair(ptr m,int a,int b,int still=0) int {
   def f64 dx=read_f(m,a)-read_f(m,b),dy=read_f(m,a+1)-read_f(m,b+1),dz=read_f(m,a+2)-read_f(m,b+2)
   mut int pushes=0
   ;; The face of b that a sits against, from a's centre in b's axes: a
   ;; crate resting on an equal one has its corners on b's edges, where
   ;; every axis ties, and only this picks the top face.
   _spin(m,b,-1.0,dx,dy,dz,TMP+12)
   mut f64 reach=0.0
   for k in range(3) { reach=high(reach,read_f(m,a+HALF+k)) }
   mut int facing=0
   mut f64 lean=0.0
   for k in range(3) {
      def f64 r=abs(read_f(m,TMP+12+k))/(read_f(m,b+HALF+k)+reach)
      if r>lean { lean=r facing=k }
   }
   ;; Besides the corners, points across a's face toward b: an offset box
   ;; touches its neighbour at only two diagonal corners and would rock on
   ;; that line; the face points carry the rest of the overlap.
   _spin(m,a,-1.0,-dx,-dy,-dz,TMP+12)
   mut int face=0
   mut f64 most=0.0
   for k in range(3) {
      def f64 r=abs(read_f(m,TMP+12+k))/read_f(m,a+HALF+k)
      if r>most { most=r face=k }
   }
   def f64 toward=read_f(m,TMP+12+face)>0.0 ? 1.0 : -1.0
   def int e1=(face+1)%3,e2=(face+2)%3
   ;; Small things (shards, magazines) settle on their corners alone.
   def int points=read_f(m,a+HALF+e1)>0.12 && read_f(m,a+HALF+e2)>0.12 ? 33 : 8
   for c in range(points) {
      if c<8 { _corner(m,a,c,TMP+9) } else {
         def int u=(c-8)%5,w=(c-8)/5
         if (u==0 || u==4) && (w==0 || w==4) { continue }
         mut f64 l0=0.0,l1=0.0,l2=0.0
         def f64 fv=toward*read_f(m,a+HALF+face),av=float(u-2)*0.5*read_f(m,a+HALF+e1),bv=float(w-2)*0.5*read_f(m,a+HALF+e2)
         if face==0 { l0=fv l1=av l2=bv } elif face==1 { l1=fv l2=av l0=bv } else { l2=fv l0=av l1=bv }
         _spin(m,a,1.0,l0,l1,l2,TMP+9)
      }
      def f64 rx=read_f(m,TMP+9),ry=read_f(m,TMP+10),rz=read_f(m,TMP+11)
      _spin(m,b,-1.0,dx+rx,dy+ry,dz+rz,TMP+12)
      ;; A corner within SLACK outside the box counts, as a gap to close.
      mut int axis= -1
      mut f64 depth=1.0e9
      for k in range(3) {
         def f64 d=read_f(m,b+HALF+k)+SLACK-abs(read_f(m,TMP+12+k))
         if d<=0.0 { axis= -1 break }
         if d<depth { depth=d axis=k }
      }
      if axis<0 { continue }
      def f64 along=read_f(m,b+HALF+facing)+SLACK-abs(read_f(m,TMP+12+facing))
      if along<0.05 { axis=facing depth=along }
      depth-=SLACK
      ;; Lying on another item calms it like lying on the floor.
      if still!=1 { write_f(m,a+HELD,read_f(m,a+HELD)+1.0) }
      if still!=2 { write_f(m,b+HELD,read_f(m,b+HELD)+1.0) }
      def f64 side=read_f(m,TMP+12+axis)>0.0 ? 1.0 : -1.0
      _spin(m,b,1.0,axis==0 ? side : 0.0,axis==1 ? side : 0.0,axis==2 ? side : 0.0,TMP+15)
      def f64 nx=read_f(m,TMP+15),ny=read_f(m,TMP+16),nz=read_f(m,TMP+17)
      def f64 bx=dx+rx,by=dy+ry,bz=dz+rz
      def int o=TMP+18
      write_f(m,o,rx) write_f(m,o+1,ry) write_f(m,o+2,rz)
      mut f64 vn=_speed_at(m,a,o,0)*nx+_speed_at(m,a,o,1)*ny+_speed_at(m,a,o,2)*nz
      write_f(m,o,bx) write_f(m,o+1,by) write_f(m,o+2,bz)
      vn-=_speed_at(m,b,o,0)*nx+_speed_at(m,b,o,1)*ny+_speed_at(m,b,o,2)*nz
      ;; A gap may close in one step; an overlap presses out softly.
      def f64 want=depth<0.0 ? depth/H : low(1.2,depth*0.12/H)+(vn< -0.8 ? -0.2*vn : 0.0)
      if vn>=want { continue }
      ;; A resting box holds still only under what lies on it; a side blow
      ;; wakes it and moves it.
      mut int hold=still
      if hold==2 && ny<0.7 { hold=0 }
      if hold==1 && ny> -0.7 { hold=0 }
      mut f64 weight=0.0
      if hold!=1 {
         weight+=read_f(m,a+IM)
         _turned(m,a,ry*nz-rz*ny,rz*nx-rx*nz,rx*ny-ry*nx)
         weight+=(ry*nz-rz*ny)*read_f(m,TMP+3)+(rz*nx-rx*nz)*read_f(m,TMP+4)+(rx*ny-ry*nx)*read_f(m,TMP+5)
      }
      if hold!=2 {
         weight+=read_f(m,b+IM)
         _turned(m,b,by*nz-bz*ny,bz*nx-bx*nz,bx*ny-by*nx)
         weight+=(by*nz-bz*ny)*read_f(m,TMP+3)+(bz*nx-bx*nz)*read_f(m,TMP+4)+(bx*ny-by*nx)*read_f(m,TMP+5)
      }
      if weight<=0.0 { continue }
      def f64 j=(want-vn)/weight
      if j<(hold==0 ? 0.02 : 0.0) { continue }
      ;; Friction takes out the slide of one box over the other, up to half
      ;; the push. It works on the centres, not the corner: corner friction
      ;; applied one corner at a time tips the box over its own drag, and
      ;; turns spin into drift. The spin calms like on the floor (HELD).
      mut f64 sx=read_f(m,a+V)-read_f(m,b+V),sy=read_f(m,a+V+1)-read_f(m,b+V+1),sz=read_f(m,a+V+2)-read_f(m,b+V+2)
      def f64 sn=sx*nx+sy*ny+sz*nz
      sx-=nx*sn sy-=ny*sn sz-=nz*sn
      def f64 ss=sqrt(sx*sx+sy*sy+sz*sz)
      mut f64 fx=0.0,fy=0.0,fz=0.0
      if ss>0.000001 {
         mut f64 tw=0.0
         if hold!=1 { tw+=read_f(m,a+IM) }
         if hold!=2 { tw+=read_f(m,b+IM) }
         def f64 f=low(0.5*j,ss/tw)/ss
         fx= -sx*f fy= -sy*f fz= -sz*f
      }
      ;; Wake only a sleeper: resetting the quiet time of an awake box on
      ;; every push would keep anything that bears weight from ever resting.
      pushes+=1
      if hold!=1 {
         if read_f(m,a+REST)>0.0 { _wake(m,a) }
         _push(m,a,rx,ry,rz,nx*j,ny*j,nz*j) _push(m,a,0.0,0.0,0.0,fx,fy,fz)
      }
      if hold!=2 {
         if read_f(m,b+REST)>0.0 { _wake(m,b) }
         _push(m,b,bx,by,bz,-nx*j,-ny*j,-nz*j) _push(m,b,0.0,0.0,0.0,-fx,-fy,-fz)
      }
   }
   pushes
}

;; Two boxes may touch: their bounding spheres, widened by SLACK, meet.
fn _close(ptr m,int a,int b) bool {
   def f64 dx=read_f(m,a)-read_f(m,b),dy=read_f(m,a+1)-read_f(m,b+1),dz=read_f(m,a+2)-read_f(m,b+2)
   mut f64 ra=0.0,rb=0.0
   for k in range(3) { ra+=read_f(m,a+HALF+k)*read_f(m,a+HALF+k) rb+=read_f(m,b+HALF+k)*read_f(m,b+HALF+k) }
   def f64 r=sqrt(ra)+sqrt(rb)+SLACK
   dx*dx+dy*dy+dz*dz<=r*r
}

fn _near(ptr m,int a,list walk) bool {
   if walk.len!=7 { return false }
   def f64 x=read_f(m,a)-float(walk[0]),z=read_f(m,a+2)-float(walk[2]),r=0.3+read_f(m,a+HALF)+read_f(m,a+HALF+1)+read_f(m,a+HALF+2)
   def f64 moving=float(walk[3])*float(walk[3])+float(walk[4])*float(walk[4])+float(walk[5])*float(walk[5])
   moving>0.01 && x*x+z*z<r*r
}

;; Water: Archimedes on four columns of the box, so it rights itself, tips
;; when hit and rides the swell. A box lighter than 0.42 of water lies 42%
;; deep instead of skating on top; one heavier than water sinks slowly.
;; core/math/physics/buoyancy.ny is the stage-solver twin.
def f64 DRAFT=0.42

fn _float(ptr m,int a,f64 level,f64 time) {
   def f64 x=read_f(m,a),y=read_f(m,a+1),z=read_f(m,a+2)
   def f64 hx=read_f(m,a+HALF),hy=read_f(m,a+HALF+1),hz=read_f(m,a+HALF+2)
   if y-hx-hy-hz>level+0.05 { return }
   def f64 qx=read_f(m,a+Q),qy=read_f(m,a+Q+1),qz=read_f(m,a+Q+2),qw=read_f(m,a+Q+3)
   ;; World axes of the box, times its half extents.
   def f64 ax=hx*(1.0-2.0*(qy*qy+qz*qz)),ay=hx*2.0*(qx*qy+qw*qz),az=hx*2.0*(qx*qz-qw*qy)
   def f64 bx=hy*2.0*(qx*qy-qw*qz),by=hy*(1.0-2.0*(qx*qx+qz*qz)),bz=hy*2.0*(qy*qz+qw*qx)
   def f64 cx=hz*2.0*(qx*qz+qw*qy),cy=hz*2.0*(qy*qz-qw*qx),cz=hz*(1.0-2.0*(qx*qx+qy*qy))
   ;; The most upright axis carries the columns, the other two place them.
   def f64 u=abs(ay),v=abs(by),w=abs(cy)
   def f64 u1=u/hx,v1=v/hy,w1=w/hz
   def int top=v1>=u1 && v1>=w1 ? 1 : (u1>=w1 ? 0 : 2)
   def f64 ex=top==0 ? bx : ax,ey=top==0 ? by : ay,ez=top==0 ? bz : az
   def f64 fx=top==2 ? bx : cx,fy=top==2 ? by : cy,fz=top==2 ? bz : cz
   def f64 tall=high(0.01,top==0 ? u : (top==1 ? v : w))
   def f64 volume=8.0*hx*hy*hz,mass=1.0/read_f(m,a+IM)
   def f64 rho=low(1000.0,mass/(volume*DRAFT))
   mut f64 wet=0.0
   for k in range(4) {
      def f64 s=k%2==0 ? 0.58 : -0.58,t=k<2 ? 0.58 : -0.58
      def f64 rx=s*ex+t*fx,ry=s*ey+t*fy,rz=s*ez+t*fz
      def f64 chop=0.013*sin(1.9*time+2.3*(x+rx))+0.009*sin(1.3*time-3.1*(z+rz))
      def f64 f=low(1.0,high(0.0,(level+chop-(y+ry-tall))/(2.0*tall)))
      if f<=0.0 { continue }
      wet+=0.25*f
      ;; Lift, and a brake on how fast this corner heaves.
      def f64 heave=read_f(m,a+V+1)+read_f(m,a+W+2)*rx-read_f(m,a+W)*rz
      _push(m,a,rx,ry,rz,0.0,0.25*f*(rho*volume*9.81-mass*3.4*heave)*H,0.0)
   }
   if wet<=0.0 { return }
   def f64 slow=1.0-low(0.9,1.3*wet*H),still=1.0-low(0.9,1.7*wet*H)
   write_f(m,a+V,read_f(m,a+V)*slow) write_f(m,a+V+2,read_f(m,a+V+2)*slow)
   for k in range(3) { write_f(m,a+W+k,read_f(m,a+W+k)*still) }
   write_f(m,a+REST,0.0) write_f(m,a+QUIET,0.0)
}

fn _level(dict set,list at) f64 {
   ;; The water over a point, or far below where it is dry.
   def list pool=set.get("water",[])
   def f64 x=float(at[0]),y=float(at[1]),z=float(at[2])
   if pool.len==5 { return x<float(pool[0]) || x>float(pool[1]) || z<float(pool[2]) || z>float(pool[3]) ? -1.0e6 : float(pool[4]) }
   set.get("surface",false) ? engine_game.water(x,y,z) : -1.0e6
}

fn update(dict set,f64 dt) {
   def ptr m=set["world"]
   set["knocks"]=[]
   mut items=set["items"]
   if !m || items.len==0 { return }
   def ptr q=set["query"]
   def ptr tree=set["tree"]
   ;; Sample the moving capsule on the same 120 Hz clock as the props.
   ;; Never sweep across a respawn, rewind, or a gap in player control.
   def end=set["walk"]
   def prev=set.get("walk_from",[])
   mut list walk=end
   mut bool sweep=false
   if end.len==7 && prev.len==7 && dt>0.0 && dt<=0.1 {
      def f64 dx=float(end[0])-float(prev[0]),dy=float(end[1])-float(prev[1]),dz=float(end[2])-float(prev[2])
      def f64 vx=float(end[3]),vy=float(end[4]),vz=float(end[5])
      def f64 limit=0.25+1.5*dt*sqrt(vx*vx+vy*vy+vz*vz)
      sweep=dx*dx+dy*dy+dz*dz<=limit*limit
      if sweep { walk=[end[0],end[1],end[2],vx,vy,vz,end[6]] }
   }
   set["walk_from"]=end
   set["sea"]=float(set.get("sea",0.0))+dt
   def f64 time=float(set["sea"])
   mut f64 t=float(set["tick"])+low(dt,0.1)
   def int count=items.len
   mut bool swims=false
   for i in range(count) {
      def int a=_slot(m,int(items[i]["id"]))
      write_f(m,SLOTS+i,float(a))
      ;; One look at the water a frame, and none for what lies asleep.
      def f64 level=a<0 || read_f(m,a+REST)>0.0 ? -1.0e6 : _level(set,items[i]["now"])
      items[i]["level"]=level
      if level> -1.0e5 { swims=true }
   }
   while t>=H {
      t-=H
      if sweep {
         def f64 mix=low(1.0,t/dt)
         for k in range(3) { walk[k]=float(end[k])+(float(prev[k])-float(end[k]))*mix }
      }
      for i in range(count) {
         def item=items[i]
         def int a=int(read_f(m,SLOTS+i))
         if a<0 { continue }
         if read_f(m,a+REST)>0.0 && !_near(m,a,walk) { item["last"]=item["now"] continue }
         ;; Gravity first, so the pushes between items hold it back.
         write_f(m,a+V+1,read_f(m,a+V+1)-9.81*H)
         if swims && float(item["level"])> -1.0e5 { _float(m,a,float(item["level"]),time) }
         ;; Fresh items (magazines leaving the gun together) ignore each
         ;; other briefly, but not something already at rest.
         mut int near=0
         for o in range(count) {
            def int b=int(read_f(m,SLOTS+o))
            if b>=0 && b!=a && (read_f(m,a+AGE)>0.12 || read_f(m,b+REST)>0.0) && _close(m,a,b) { write_f(m,NEAR+near,float(b)) near+=1 }
         }
         ;; A few rounds let the corners share the load evenly; stop once
         ;; nothing pushes. A resting partner holds still, like ground, and
         ;; skips its own turn: test its corners against this one here too.
         mut int round=0
         while near>0 && round<4 {
            mut int pushes=0
            for o in range(near) {
               def int b=int(read_f(m,NEAR+o))
               if read_f(m,b+REST)>0.0 { pushes+=_pair(m,a,b,2)+_pair(m,b,a,1) } else { pushes+=_pair(m,a,b) }
            }
            round=pushes>0 ? round+1 : 4
         }
         _step(m,a,q,tree,walk)
         def f64 hard= -read_f(m,TMP+8)
         if hard>0.9 && float(item["age"])>float(item.get("rang",-1.0))+0.07 { item["rang"]=item["age"] set["knocks"]=set["knocks"].append([item["kind"],hard,item["id"]]) }
         item["last"]=item["now"] item["now"]=_state(m,a)
      }
   }
   set["tick"]=t
   ;; NY_LOOSE_TRACE: every item's kind, position and sleep, once a second.
   if !set.contains("trace") { set["trace"]=cmn.env_truthy("NY_LOOSE_TRACE") }
   if set["trace"] {
      set["traced"]=float(set.get("traced",0.0))+dt
      if float(set["traced"])>=1.0 {
         set["traced"]=0.0
         for item in items { def int a=_slot(m,int(item["id"])) if a>=0 { print("[loose]",item["id"],item["kind"],read_f(m,a),read_f(m,a+1),read_f(m,a+2),"rest",read_f(m,a+REST)) } }
      }
   }
   mut int i=items.len-1
   while i>=0 {
      def item=items[i]
      item["age"]=float(item["age"])+dt
      if (float(item["keep"])>=0.0 && float(item["age"])>float(item["keep"])) || float(item["now"][1])< -40.0 { take(set,int(item["id"])) }
      i-=1
   }
}
