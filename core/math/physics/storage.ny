;; One owned arena. Offsets in f64 slots, handles use a 16-bit slot index
;; and a generation. Slot zero is reserved for the static triangle layer.
module core.math.physics.storage *
use core
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.broadphase as db

def int STATIC=0
def int DYNAMIC=1
def int KINEMATIC=2
def int SPHERE=1
def int BOX=2
def int CAPSULE=3
def int FIELD=4
def int HULL=5

;; A compound root carries mass and pose. Its attached shapes own collision.
;; Voxel children reserve negative node ids below -1 for packed cell keys.
def int COMPOUND=6
def int BODY=48
def int CONTACT=103

;; A live constraint needs prepared arms and masses. The next tick needs
;; only its keys, normal, impulses and cache link. The worker reuses this
;; memory after matching, requiring at most 3 * ROWS * n + n + 1 slots.
def int WARM_STRIDE=19
def int JOINT=32
def int ROWS=12

;; Header 64..69 holds a world look target, blend and bounded yaw/pitch.
def int HEAD=72

;; Body: xyz, vxyz, inverse mass, half bounds, geometry, motion, friction,
;; bounce, sleep, quiet time, island parent, initial xyz, omega, quaternion,
;; inverse inertia, handle slot, sensor, field, hull, group, mask, next shape.
@inline
fn body(int dense) int { HEAD+dense*BODY }

@inline
fn dense_body_index(int offset) int { int((offset-body(0))/(body(1)-body(0))) }

fn capacity(ptr w) int { int(read_f(w,0)) }

fn body_count(ptr w) int { int(read_f(w,1)) }

fn contact_count(ptr w) int { int(read_f(w,2)) }

fn active_count(ptr w) int { int(read_f(w,11)) }

fn joint_count(ptr w) int { int(read_f(w,9)) }

fn event_count(ptr w) int { int(read_f(w,10)) }

fn contact(ptr w,int i) int { int(read_f(w,16))+i*CONTACT }

fn warm_start(ptr w) int { contact(w,ROWS*capacity(w)) }

fn joint(ptr w,int i) int { int(read_f(w,17))+i*JOINT }

fn event(ptr w,int i) int { int(read_f(w,18))+3*i }

fn scratch(ptr w) ptr { w+8*int(read_f(w,19)) }

fn results(ptr w) ptr { w+8*(int(read_f(w,19))+2048) }

fn layer(ptr w) ptr { load64(w,104) }

fn geometry(ptr w) ptr { load64(w,96) }

fn shape(ptr w,int a) ptr { load64(w,8*(a+32)) }

fn mesh(ptr w,int a) ptr { load64(w,8*(a+33)) }

fn _map(ptr w,int slot) int { body(capacity(w)+1)+2*slot }

;; State (including the warm-contact copy), then scratch, query results and
;; three pose coordinates per possible body, including slot zero.
fn _arena_slots(int state_end,int n) int { state_end+2048+n+3*(n+1) }

fn create(int n,ptr tree=0,int steps=4,f64 hz=55.0,f64 damping=1.0) ptr {
   "One world per simulation. The world borrows static trees and cached distance fields."
   if n<1 || n>65534 || steps<1 || steps>64 { return 0 }
   def contacts=body(n+1)+2*(n+1)
   def joints=contacts+(CONTACT+WARM_STRIDE)*ROWS*n
   def events=joints+JOINT*n*2
   def tmp=events+3*(ROWS+2)*n
   def bytes=8*_arena_slots(tmp,n)
   def w=malloc(bytes)
   if !w { return 0 }
   def broad=db.create(n+1)
   if !broad { free(w) return 0 }
   memset(w,0,bytes)
   write_f(w,0,float(n)) write_f(w,4,1.0/60.0)
   write_f(w,5,float(steps)) write_f(w,6,hz) write_f(w,7,damping) write_f(w,8,-9.81)
   store64(w,tree,96) store64(w,broad,104)
   write_f(w,16,float(contacts)) write_f(w,17,float(joints))
   write_f(w,18,float(events)) write_f(w,19,float(tmp))
   write_f(w,20,1.0)
   write_f(w,body(0)+12,0.7)
   mut i=1
   while i<=n {
      write_f(w,_map(w,i),float(i+1))
      write_f(w,_map(w,i)+1,1.0)
      i+=1
   }
   w
}

fn snapshot_bytes(ptr w) int {
   "Bytes owned by one checkpoint, including scratch and the moving tree."
   def int n=capacity(w)
   8*(_arena_slots(int(read_f(w,19)),n)+db.offset((n+1)*2))
}

fn snapshot(ptr w) ptr {
   "Copy the integration state, constraints, pair cache and moving tree. Static geometry is borrowed."
   if !w { return 0 }
   def n=capacity(w)
   def copy=create(n,geometry(w))
   if !copy { return 0 }
   def moving=layer(copy)
   memcpy(copy,w,8*int(read_f(w,19)))
   store64(copy,moving,104)
   memcpy(moving,layer(w),8*db.offset((n+1)*2))
   copy
}

fn restore(ptr w,ptr copy) bool {
   "Write a snapshot of this same world back over it. The live moving tree keeps its buffer."
   if !w || !copy || capacity(w)!=capacity(copy) || read_f(w,19)!=read_f(copy,19) { return false }
   def moving=layer(w)
   memcpy(w,copy,8*int(read_f(copy,19)))
   store64(w,moving,104)
   memcpy(moving,layer(copy),8*db.offset((capacity(w)+1)*2))
   true
}

fn destroy(ptr w) {
   if w { db.destroy(layer(w)) free(w) }
}

fn handle_for(ptr w,int a) int {
   if a==body(0) { return 0 }
   def slot=int(read_f(w,a+30))
   slot+65536*int(read_f(w,_map(w,slot)+1))
}

fn resolve(ptr w,int handle) int {
   def slot=handle & 65535
   if slot==0 || slot>capacity(w) { return 0 }
   def at=_map(w,slot)
   if int(read_f(w,at+1))!=(handle>>16) { return 0 }
   def index=int(read_f(w,at))
   if index<=0 || index>body_count(w) || int(read_f(w,body(index)+30))!=slot { return 0 }
   body(index)
}

fn add_body(ptr w,int mode,int kind,f64 x,f64 y,f64 z,f64 ex,f64 ey,f64 ez,
   f64 mass=1.0,f64 friction=0.65,f64 bounce=0.0,ptr field=0,ptr hull=0) int {
   "Return a generation handle, or zero on invalid shape or capacity exhaustion."
   if body_count(w)>=capacity(w) || mode<0 || mode>2 || kind<1 || kind>COMPOUND ||
   ex<=0.0 || ey<=0.0 || ez<=0.0 || (mode==DYNAMIC && mass<=1e-12) ||
   (kind==FIELD && !field) || (kind==HULL && !hull) { return 0 }
   def slot=int(read_f(w,20))
   def i=body_count(w)+1
   def a=body(i)
   memset(w+8*a,0,BODY*8)
   write_f(w,20,read_f(w,_map(w,slot)))
   write_f(w,_map(w,slot),float(i)) write_f(w,1,float(i))
   write_f(w,a,x) write_f(w,a+1,y) write_f(w,a+2,z)
   write_f(w,a+6,mode==DYNAMIC ? 1.0/mass : 0.0)
   write_f(w,a+7,ex) write_f(w,a+8,ey) write_f(w,a+9,ez)
   write_f(w,a+10,float(kind)) write_f(w,a+11,float(mode))
   write_f(w,a+12,high(0.0,friction)) write_f(w,a+13,low(1.0,high(0.0,bounce)))
   write_f(w,a+16,float(a)) write_f(w,a+26,1.0)
   def factor=(kind==SPHERE ? 5.0 : 3.0)*read_f(w,a+6)
   write_f(w,a+27,factor/high(1e-12,ey*ey+ez*ez))
   write_f(w,a+28,factor/high(1e-12,ex*ex+ez*ez))
   write_f(w,a+29,factor/high(1e-12,ex*ex+ey*ey))
   write_f(w,a+30,float(slot))
   store64(w,field,(a+32)*8) store64(w,hull,(a+33)*8)
   write_f(w,a+34,1.0) write_f(w,a+35,65535.0)
   write_f(w,a+37,1.0) write_f(w,a+41,-1.0)
   handle_for(w,a)
}

fn erase_body(ptr w,int handle) bool {
   "Compact the dense row. References outside the world use handles, never row offsets."
   mut a=resolve(w,handle)
   if !a { return false }
   if read_f(w,a+36)==0.0 {
      mut child=body_count(w)
      while child>0 {
         if int(read_f(w,body(child)+36))==handle { erase_body(w,handle_for(w,body(child))) }
         child-=1
      }
      a=resolve(w,handle)
   }
   mut row=body(1)
   while row<=body(body_count(w)) {
      if read_f(w,row+14)>0.0 { wake(w,row) }
      row+=BODY
   }
   def slot=handle & 65535
   def last=body(body_count(w))
   db.erase(layer(w),int((a-HEAD)/BODY))
   if a!=last {
      db.erase(layer(w),body_count(w))
      memcpy(w+a*8,w+last*8,BODY*8)
      write_f(w,_map(w,int(read_f(w,a+30))),float((a-HEAD)/BODY))
   }
   write_f(w,_map(w,slot),read_f(w,20))
   write_f(w,_map(w,slot)+1,read_f(w,_map(w,slot)+1)+1.0)
   write_f(w,20,float(slot))
   write_f(w,1,float(body_count(w)-1))
   write_f(w,2,0.0)
   mut i=0
   while i<joint_count(w) {
      def k=joint(w,i)
      if int(read_f(w,k))==handle || int(read_f(w,k+1))==handle {
         write_f(w,9,float(joint_count(w)-1))
         ;; Keep priority order intact when removing a parent or child.
         mut row_index=i
         while row_index<joint_count(w) {
            def slot_row=joint(w,row_index)
            memcpy(w+8*slot_row,w+8*(slot_row+JOINT),8*JOINT)
            row_index+=1
         }
      } else { i+=1 }
   }
   true
}

fn emit_event(ptr w,int kind,int a,int b) {
   def n=event_count(w)
   if n>=(ROWS+2)*capacity(w) { return }
   def k=event(w,n)
   write_f(w,k,float(kind)) write_f(w,k+1,float(handle_for(w,a))) write_f(w,k+2,float(handle_for(w,b)))
   write_f(w,10,float(n+1))
}

fn island(ptr w,int a) int {
   mut i=a
   while int(read_f(w,i+16))!=i { i=int(read_f(w,i+16)) }
   i
}

fn connect(ptr w,int a,int b) {
   if read_f(w,a+6)==0.0 || read_f(w,b+6)==0.0 { return }
   def x,y=island(w,a),island(w,b)
   if x<y { write_f(w,y+16,float(x)) }
   elif x>y { write_f(w,x+16,float(y)) }
}

fn wake(ptr w,int a) {
   if read_f(w,a+6)==0.0 { return }
   if read_f(w,a+14)>0.0 {
      def key=read_f(w,a+40)
      mut i=1
      while i<=body_count(w) {
         def row=body(i)
         if read_f(w,row+14)>0.0 && read_f(w,row+40)==key {
            emit_event(w,2,row,body(0))
            db.set_sleeping(layer(w),i,false)
            write_f(w,row+14,0.0) write_f(w,row+15,0.0)
         }
         i+=1
      }
   }
   write_f(w,a+14,0.0) write_f(w,a+15,0.0)
}

fn velocity(ptr w,int id,f64 x,f64 y,f64 z) bool {
   def a=resolve(w,id)
   if !a || read_f(w,a+11)==0.0 { return false }
   wake(w,a)
   write_f(w,a+3,x) write_f(w,a+4,y) write_f(w,a+5,z)
   true
}

fn owner_row(ptr w,int row) int {
   def h=int(read_f(w,row+36))
   h==0 ? row : resolve(w,h)
}

fn describe(ptr w) dict {
   "Reports the row layout this arena actually uses, so an audit can diff it against the docs."
   def int n=capacity(w)
   def int state_end=int(read_f(w,19))
   { "body_stride":BODY,"contact_stride":CONTACT,"warm_stride":WARM_STRIDE,"joint_stride":JOINT,"event_stride":3,
      "head":HEAD,"rows":ROWS,"capacity":n,
      "bodies":body_count(w),"contacts":contact_count(w),
      "joints":joint_count(w),"events":event_count(w),
      "state_bytes":8*state_end,"scratch_bytes":8*2048,"result_bytes":8*n,
      "pose_bytes":8*3*(n+1),"arena_bytes":8*_arena_slots(state_end,n),
      "broadphase_bytes":8*db.offset((n+1)*2) }
}

fn add_shape(ptr w,int parent,int kind,f64 x,f64 y,f64 z,f64 ex,f64 ey,f64 ez,
   bool sensor=false,ptr field=0,ptr hull=0) int {
   "Attach a translated collider in body space. Only the owner integrates momentum."
   def a=resolve(w,parent)
   if !a || read_f(w,a+36)!=0.0 || kind==COMPOUND { return 0 }
   def h=add_body(w,KINEMATIC,kind,read_f(w,a)+x,read_f(w,a+1)+y,read_f(w,a+2)+z,
      ex,ey,ez,1.0,read_f(w,a+12),read_f(w,a+13),field,hull)
   if !h { return 0 }
   def b=resolve(w,h)
   write_f(w,b+31,sensor ? 1.0 : 0.0)
   write_f(w,b+36,float(parent))
   write_f(w,b+42,x) write_f(w,b+43,y) write_f(w,b+44,z)
   wake(w,a)
   h
}
