;; Focused runtime probe for rotated boxes settling on a dense triangle floor.
;; Includes the BVH leaf candidates whose triangles are outside a box sweep.
use core
use core.math (sin,cos)
use core.math.physics.storage as st
use core.math.physics.bvh as tri
use core.math.physics.solver as solver

def int SIDE=18
def ptr floor=tri.create(2*SIDE*SIDE)
for z in range(SIDE) {
   for x in range(SIDE) {
      def f64 xx=float(x)*0.6-5.4,zz=float(z)*0.6-5.4
      assert(tri.add(floor,xx,0.0,zz,xx,0.0,zz+0.6,xx+0.6,0.0,zz),"floor triangle 1")
      assert(tri.add(floor,xx+0.6,0.0,zz,xx,0.0,zz+0.6,xx+0.6,0.0,zz+0.6),"floor triangle 2")
   }
}

assert(tri.build(floor),"floor BVH")
def ptr w=st.create(24,floor)
def f64 s=sin(0.17),c=cos(0.17)
for z in range(4) {
   for x in range(4) {
      def id=st.add_body(w,st.DYNAMIC,st.BOX,-2.25+float(x)*1.5,0.72,-2.25+float(z)*1.5,0.45,0.45,0.45)
      def int a=st.resolve(w,id)
      assert(a>0,"box added")
      tri.write_f(w,a+23,s*0.6) tri.write_f(w,a+25,s*0.8) tri.write_f(w,a+26,c)
   }
}

mut int active=0,contacts=0
def int allocs=int(__runtime_alloc_count())
def started=ticks()
for frame in range(180) {
   assert(solver.step(w),"step")
   active+=st.active_count(w)
   contacts+=st.contact_count(w)
}

def f64 ms=float(ticks()-started)*0.000001
def int allocations=int(__runtime_alloc_count())-allocs
print("convex-mesh settle",ms,"ms",allocations,"allocs",active,"active",contacts,"contacts",solver.checksum(w),"checksum")
assert(allocations==0,"zero allocations")
assert(active==592,"stable active-body count")
assert(contacts==496,"stable resting contact count")
assert(solver.checksum(w)==1356775877,"deterministic settled state")
st.destroy(w)
tri.destroy(floor)
0
