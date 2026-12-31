;; Same 32 by 32 lattice for diagonal, axial and stationary casts.
use core
use core.math.physics.broadphase as db

def tree=db.create(1024)
def q=malloc(72)
def out=malloc(8192)
mut i=0
while i<1024 {
   db.update(tree,i,float(i%32),float(int(i/32)),0.0,0.2,0.2,0.2)
   i+=1
}

fn scan(ptr tree,ptr q,ptr out,f64 dx,f64 dy,int expected) {
   mut n=0
   mut j=0
   def before=__runtime_alloc_count()
   def start=ticks()
   while j<6000 {
      n+=db.sweep(tree,q,out,1024,0.0,float(j%8),0.0,dx,dy,0.0,0.1,0.1,0.1)
      j+=1
   }
   def elapsed=float(ticks()-start)*0.000001
   assert(__runtime_alloc_count()==before,"sweeps allocated")
   assert(n==expected,"sweep count changed")
   print("dx, dy, hits, ms",dx,dy,n,elapsed)
}

scan(tree,q,out,30.0,23.0,204000)
scan(tree,q,out,30.0,0.0,186000)
scan(tree,q,out,0.0,0.0,6000)
db.destroy(tree)
free(q)
free(out)
