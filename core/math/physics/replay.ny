;; A session tape borrows one fixed-topology world. Capture the initial
;; warm caches and DBVH once, then store only input commands and checksums.
module core.math.physics.replay(begin,release,record,play,length)
use core
use core.math.physics.storage as arena
use core.math.physics.bvh (read_f,write_f)
use core.math.physics.broadphase as db
use core.math.physics.solver as solver
use core.math.physics.ragdoll as rig
use core.math.physics.reaction as reaction

fn length(ptr tape) int { int(read_f(tape,0)) }

fn begin(ptr w,int frames=36000) ptr {
   if !w || frames<1 || frames>1000000 { return 0 }
   def bytes=8*int(read_f(w,19))
   def tree_bytes=8*db.offset((arena.capacity(w)+1)*2)
   def tape=malloc(64+bytes+tree_bytes+56*frames)
   if !tape { return 0 }
   write_f(tape,0,0.0) write_f(tape,1,float(frames))
   write_f(tape,2,float(bytes)) write_f(tape,3,float(tree_bytes))
   store64(tape,w,32)
   memcpy(tape+64,w,bytes)
   memcpy(tape+64+bytes,arena.layer(w),tree_bytes)
   tape
}

fn release(ptr tape) { if tape { free(tape) } }

fn _input(ptr w,int op,int id,f64 x,f64 y,f64 z) bool {
   if op==1 { return solver.impulse(w,id,x,y,z) }
   if op==2 { return arena.velocity(w,id,x,y,z) }
   if op==3 { rig.drive(w,x>0.0) return true }
   if op==4 { return reaction.enable(w,x>0.0) }
   ;; An inspector nudge can coincide with a drive toggle on a paused tick.
   if op==5 {
      if id==1 { rig.drive(w,false) }
      if id==2 { rig.drive(w,true) }
      if id==3 && !reaction.enable(w,true) { return false }
      return solver.impulse(w,reaction.chest(w),x,y,z)
   }
   op==0
}

fn record(ptr tape,int op=0,int id=0,f64 x=0.0,f64 y=0.0,f64 z=0.0) bool {
   if !tape || length(tape)>=int(read_f(tape,1)) { return false }
   def w=load64(tape,32)
   if !_input(w,op,id,x,y,z) || !solver.step(w) { return false }
   def j=8+int((read_f(tape,2)+read_f(tape,3))/8.0)+length(tape)*7
   write_f(tape,j,float(op)) write_f(tape,j+1,float(id))
   write_f(tape,j+2,x) write_f(tape,j+3,y) write_f(tape,j+4,z)
   write_f(tape,j+5,float(solver.checksum(w)))
   write_f(tape,0,float(length(tape)+1))
   true
}

fn play(ptr tape) int {
   "Restore and verify every tick. Return first divergent frame, zero on success."
   if !tape || !length(tape) { return -1 }
   def w=load64(tape,32)
   def bytes=int(read_f(tape,2))
   def n=int(read_f(tape,3))
   memcpy(w,tape+64,bytes)
   memcpy(arena.layer(w),tape+64+bytes,n)
   mut i=0
   while i<length(tape) {
      def j=8+int((bytes+n)/8)+i*7
      if !_input(w,int(read_f(tape,j)),int(read_f(tape,j+1)),read_f(tape,j+2),read_f(tape,j+3),read_f(tape,j+4)) ||
      !solver.step(w) || solver.checksum(w)!=int(read_f(tape,j+5)) { return i+1 }
      i+=1
   }
   0
}
