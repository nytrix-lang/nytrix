use core
use core.math.physics.storage as st
use core.math.physics.bvh as tri
use core.math.physics.solver as solver
use core.math.physics.broadphase as db

def w=st.create(208)
mut i=0
while i<16 {
   def id=st.add_body(w,2,2,float(i)*6.0,-0.25,0.0,2.0,0.25,2.0)
   st.velocity(w,id,0.15,0.0,0.0)
   mut j=0
   while j<12 {
      st.add_body(w,1,2,float(i)*6.0,float(j)+0.5,0.0,0.5,0.5,0.5)
      j+=1
   }
   i+=1
}

i=0
while i<12 { solver.step(w) i+=1 }

fn measure(ptr w,int expected) {
   mut n,a,c=0,0,0
   def int allocations=__runtime_alloc_count()
   def start=ticks()
   while n<240 {
      assert(solver.step(w),"overflow")
      c+=st.contact_count(w) a+=st.active_count(w)
      n+=1
   }
   def ms=float(ticks()-start)*0.000001
   def int delta=__runtime_alloc_count()-allocations
   assert(delta==0,"unexpected allocation in physics step")
   assert(a==expected && c==expected,"stack activity and contact totals")
   print("runtime allocations",delta)
   print("240 ticks (ms), active, contacts, ms/tick, bodies/s, contacts/s",ms,a,c,ms/240.0,1000.0*float(a)/ms,1000.0*float(c)/ms)
}

measure(w,46080)
i=0
while i<16 { st.velocity(w,st.handle_for(w,st.body(i*13+1)),0.0,0.0,0.0) i+=1 }
i=0
while i<120 { solver.step(w) i+=1 }
measure(w,0)
def p=st.layer(w)
def q=st.scratch(w)
def out=st.results(w)

fn scan(ptr p,ptr q,ptr out,bool indexed) int {
   def start=ticks()
   mut i,n=0,0
   while i<20000 {
      def x=float(i%96)
      tri.write_f(q,0,x) tri.write_f(q,3,x+1.0)
      tri.write_f(q,1,0.0) tri.write_f(q,4,2.0)
      tri.write_f(q,2,-0.1) tri.write_f(q,5,0.1)
      if indexed { n+=db.query(p,q,out,208,false) }
      else {
         mut j=1
         while j<=208 {
            if tri.overlap(p,db.offset(j),q,0) { tri.write_f(out,n%208,float(j)) n+=1 }
            j+=1
         }
      }
      i+=1
   }
   print("indexed, 20k queries ms, matches",indexed,float(ticks()-start)*0.000001,n)
   n
}

assert(scan(p,q,out,false)==scan(p,q,out,true),"same candidates")
st.destroy(w)
0
