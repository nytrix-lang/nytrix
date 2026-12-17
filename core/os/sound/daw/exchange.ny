;; One control thread, one render thread. A producer can only acquire a
;; retired slot. The consumer retires its previous plan at a block boundary.
module core.os.sound.daw.exchange(create,release,acquire,publish,abandon,consume,active,push,pop)
use core
use core.os.atomic as atom
use core.tbuf (i64buf_store,i64buf_load)

;; Cache-line-separated queue cursors followed by 256 integer event codes.
fn create() ptr {
   def q=malloc(2240)
   if !q { return 0 }
   atom.atomic_store(q,0,0)
   atom.atomic_store(q,0,64)
   atom.atomic_store(q,-1,128)
   atom.atomic_store(q,0,136)
   atom.atomic_store(q,1,144)
   atom.atomic_store(q,0,152)
   q
}

fn release(ptr q) { if q { free(q) } }

fn push(ptr q,int event) bool {
   if event<0 { return false }
   def put=int(atom.atomic_load(q,0))
   def next=(put+1)&255
   if next==int(atom.atomic_load(q,64)) { return false }
   i64buf_store(q,24+put,event)
   atom.atomic_store(q,next,0)
   true
}

fn pop(ptr q) int {
   def read=int(atom.atomic_load(q,64))
   if read==int(atom.atomic_load(q,0)) { return -1 }
   def event=i64buf_load(q,24+read)
   atom.atomic_store(q,(read+1)&255,64)
   event
}

fn acquire(ptr q) int {
   if atom.atomic_compare_exchange(q,0,2,144) { return 0 }
   if atom.atomic_compare_exchange(q,0,2,152) { return 1 }
   -1
}

fn abandon(ptr q,int slot) bool {
   slot>=0 && slot<2 && atom.atomic_compare_exchange(q,2,0,144+8*slot)
}

fn publish(ptr q,int slot) bool {
   if slot<0 || slot>1 || !atom.atomic_compare_exchange(q,2,1,144+8*slot) { return false }
   atom.atomic_store(q,slot,128)
   true
}

fn active(ptr q) int { int(atom.atomic_load(q,136)) }

fn consume(ptr q) int {
   def old=active(q)
   def next=int(atom.atomic_exchange(q,-1,128))
   if next<0 { return old }
   atom.atomic_store(q,next,136)
   atom.atomic_store(q,0,144+8*old)
   next
}
