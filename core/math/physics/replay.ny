;; A tape borrows one fixed-topology world. Snapshot the warm caches and
;; moving tree once. Each tick ends at a cursor in the ordered input stream.
module core.math.physics.replay(begin,release,record,play,length,input,pending,Impulse,Velocity,Drive,React,Nudge,Tether,Override,Push,Look)
use core
use core.math.physics.storage as arena
use core.math.physics.ik as ik
use core.math.physics.bvh (read_f,write_f)
use core.math.physics.broadphase as db
use core.math.physics.solver as solver
use core.math.physics.ragdoll as rig
use core.math.physics.reaction as reaction

def int Impulse=1
def int Velocity=2
def int Drive=3
def int React=4
def int Nudge=5
def int Tether=6
def int Override=7
def int Push=8

;; Look stores the blend in thousandths in the integer command field.
def int Look=9

fn length(ptr tape) int { int(read_f(tape,0)) }

fn begin(ptr w,int frames=36000) ptr {
   if !w || frames<1 || frames>1000000 { return 0 }
   def bytes=8*int(read_f(w,19))
   def tree_bytes=8*db.offset((arena.capacity(w)+1)*2)
   ;; Two words per tick (input cursor, fingerprint) and five per command.
   ;; Commands share one budget across all ticks, including paused edits.
   def start=8+int((bytes+tree_bytes)/8)
   def tape=malloc(8*(start+2*frames+5*(frames+16)))
   if !tape { return 0 }
   write_f(tape,0,0.0) write_f(tape,1,float(frames))
   write_f(tape,2,float(bytes)) write_f(tape,3,float(tree_bytes))
   store64(tape,w,32)
   write_f(tape,5,0.0) write_f(tape,6,float(start)) write_f(tape,7,float(start+2*frames))
   memcpy(tape+64,w,bytes)
   memcpy(tape+64+bytes,arena.layer(w),tree_bytes)
   tape
}

fn release(ptr tape) { if tape { free(tape) } }

fn pending(ptr tape) bool {
   if !tape { return false }
   def n=length(tape)
   def end=n==0 ? 0 : int(read_f(tape,int(read_f(tape,6))+2*(n-1)))
   int(read_f(tape,5))!=end
}

fn _apply(ptr w,int op,int id,f64 x,f64 y,f64 z) bool {
   if op==Look { return ik.look_at(w,x,y,z,float(id)*0.001) }
   if op==Push { return reaction.push(w,x,y,z) }
   if op==Impulse { return solver.impulse(w,id,x,y,z) }
   if op==Velocity { return arena.velocity(w,id,x,y,z) }
   if op==Drive { rig.drive(w,x>0.0) return true }
   if op==React { return reaction.enable(w,x>0.0) }
   if op==Tether { return reaction.tether(w,x>0.0) }
   if op==Override { return reaction.override(w,id) }
   if op==Nudge {
      def torso=reaction.chest(w)
      if !arena.resolve(w,torso) { return false }
      if id==1 { rig.drive(w,false) }
      if id==2 { rig.drive(w,true) }
      if id==3 && !reaction.enable(w,true) { return false }
      return solver.impulse(w,torso,x,y,z)
   }
   false
}

fn input(ptr w,ptr tape,int op,int id=0,f64 x=0.0,f64 y=0.0,f64 z=0.0) bool {
   "Apply an input immediately. A zero tape selects ordinary live playback."
   if !w { return false }
   if !tape { return _apply(w,op,id,x,y,z) }
   def n=int(read_f(tape,5))
   def frames=int(read_f(tape,1))
   if load64(tape,32)!=w || length(tape)>=frames || n>=frames+16 { return false }
   if !_apply(w,op,id,x,y,z) { return false }
   def j=int(read_f(tape,7))+5*n
   write_f(tape,j,float(op)) write_f(tape,j+1,float(id))
   write_f(tape,j+2,x) write_f(tape,j+3,y) write_f(tape,j+4,z)
   write_f(tape,5,float(n+1))
   true
}

fn _fingerprint(ptr w) int {
   ;; Include effector targets, controller mode, age, anchor and joint drives.
   ;; A sleeping body can have the correct transform with the wrong controls.
   mut h=solver.checksum(w)
   mut k=24*2
   while k<arena.HEAD*2 {
      h=((h ^ load32(w,k*4))*16777619) & 0xFFFFFFFF
      k+=1
   }
   k=arena.joint(w,0)*2
   def end=arena.joint(w,arena.joint_count(w))*2
   while k<end {
      h=((h ^ load32(w,k*4))*16777619) & 0xFFFFFFFF
      k+=1
   }
   h
}

fn record(ptr tape,int op=0,int id=0,f64 x=0.0,f64 y=0.0,f64 z=0.0) bool {
   if !tape || length(tape)>=int(read_f(tape,1)) { return false }
   def w=load64(tape,32)
   if op!=0 && !input(w,tape,op,id,x,y,z) { return false }
   if !solver.step(w) { return false }
   def j=int(read_f(tape,6))+length(tape)*2
   write_f(tape,j,read_f(tape,5))
   write_f(tape,j+1,float(_fingerprint(w)))
   write_f(tape,0,float(length(tape)+1))
   true
}

fn play(ptr tape) int {
   "Return first divergent tick, zero on success, -1 if empty or -2 for unstepped input."
   if pending(tape) { return -2 }
   if !tape || !length(tape) { return -1 }
   def w=load64(tape,32)
   def bytes=int(read_f(tape,2))
   def n=int(read_f(tape,3))
   memcpy(w,tape+64,bytes)
   memcpy(arena.layer(w),tape+64+bytes,n)
   mut i,cursor=0,0
   while i<length(tape) {
      def j=int(read_f(tape,6))+i*2
      while cursor<int(read_f(tape,j)) {
         def k=int(read_f(tape,7))+cursor*5
         if !_apply(w,int(read_f(tape,k)),int(read_f(tape,k+1)),read_f(tape,k+2),read_f(tape,k+3),read_f(tape,k+4)) { return i+1 }
         cursor+=1
      }
      if !solver.step(w) || _fingerprint(w)!=int(read_f(tape,j+1)) { return i+1 }
      i+=1
   }
   0
}
