;; Deterministic field-style queries: gather a broad body box once, then
;; sweep many small sphere samples against its intersecting BVH leaves.
use core
use core.math.physics.bvh as tri
use core.math.physics.trace as trace

fn elevation(int x,int z) f64 { 0.035*float((x*13+z*17)%7) }
def int SIDE=28
def f64 UNIT=0.25
def ptr tree=tri.create(2*SIDE*SIDE)
for z in range(SIDE) {
   for x in range(SIDE) {
      def f64 a=UNIT*float(x)-3.5,b=UNIT*float(z)-3.5
      assert(tri.add(tree,a,elevation(x,z),b,a+UNIT,elevation(x+1,z),b,
            a,elevation(x,z+1),b+UNIT),"triangle 1")
      assert(tri.add(tree,a+UNIT,elevation(x+1,z),b,a+UNIT,elevation(x+1,z+1),b+UNIT,
            a,elevation(x,z+1),b+UNIT),"triangle 2")
   }
}

assert(tri.build(tree),"build")
def ptr q=trace.query(),ref=trace.query()
def ptr leaves=malloc(4*8192)
assert(q && ref && leaves,"query scratch")
def int count=trace.gather(q,tree,0.0,0.0,0.0,0.0,0.0,0.0,4.0,leaves,8192)
assert(count>0 && count<=8192,"gathered leaves")

;; Sample centres and sweeps remain wholly in the gathered bounds.
fn x_at(int i) f64 { 0.064*float(i%109)-3.46 }

fn z_at(int i) f64 { 0.063*float((i*43)%109)-3.4 }

;; Half the casts begin near the surface (contact settling); the others
;; approach from above. Either way the full-tree query is the reference.
fn y_at(int i) f64 { i%2==0 ? 0.09+0.004*float((i*3)%7) : 0.36+0.02*float((i*3)%11) }

fn dx_at(int i) f64 { 0.013*float((i*7)%11-5) }

fn dz_at(int i) f64 { 0.011*float((i*17)%13-6) }
mut int hits=0,solids=0,hash=0
def int before=int(__runtime_alloc_count())
def started=ticks()
for i in range(24000) {
   def bool hit=trace.sphere_in(q,tree,leaves,count,x_at(i),y_at(i),z_at(i),
      dx_at(i),-0.64,dz_at(i),0.018,false)
   if hit { hits+=1 }
   if trace.start_solid(q) { solids+=1 }
   hash+=int(trace.fraction(q)*100000.0)+trace.owner(q)*17
}

def f64 ms=float(ticks()-started)*0.000001
def int allocations=int(__runtime_alloc_count())-before
print("trace sphere batch",ms,"ms",allocations,"allocs",count,"leaves",hits,"hits",solids,"solids",hash,"hash")
assert(allocations==0,"queries allocate nothing")

;; Full-tree traversal must produce the same earliest hit, normal, owner and
;; starting-solid classification as a gathered-leaf query for every sample.
for i in range(2400) {
   def f64 x=x_at(i),y=y_at(i),z=z_at(i),dx=dx_at(i),dz=dz_at(i)
   def bool subset=trace.sphere_in(q,tree,leaves,count,x,y,z,dx,-0.64,dz,0.018,false)
   def bool full=trace.sphere(ref,tree,x,y,z,dx,-0.64,dz,0.018)
   assert(subset==full,"hit parity")
   assert(trace.fraction(q)==trace.fraction(ref) && trace.owner(q)==trace.owner(ref),"fraction/owner parity")
   assert(trace.start_solid(q)==trace.start_solid(ref),"solid parity")
   if full {
      for axis in range(3) { assert(trace.normal(q,axis)==trace.normal(ref,axis),"normal parity") }
   }
}

;; Attached collision trees are scanned after the gathered base leaves.
;; An early base hit must preserve the earliest owner and start-solid flag,
;; and queries with no base candidates must still visit the attachment.
def ptr extension=tri.create(4)
assert(tri.add(extension,0.0,0.0,-3.0,0.0,0.7,-3.0,0.0,0.7,3.0,3001),"extension wall 1")
assert(tri.add(extension,0.0,0.0,-3.0,0.0,0.7,3.0,0.0,0.0,3.0,3002),"extension wall 2")
assert(tri.add(extension,7.5,0.0,-0.5,8.5,0.0,-0.5,8.5,0.0,0.5,3003),"extension far 1")
assert(tri.add(extension,7.5,0.0,-0.5,8.5,0.0,0.5,7.5,0.0,0.5,3004),"extension far 2")
assert(tri.build(extension) && tri.attach(tree,extension),"extension attached")
for i in range(2400) {
   def f64 x=x_at(i),y=y_at(i),z=z_at(i),dx=dx_at(i),dz=dz_at(i)
   def bool subset=trace.sphere_in(q,tree,leaves,count,x,y,z,dx,-0.64,dz,0.018,true)
   def bool full=trace.sphere(ref,tree,x,y,z,dx,-0.64,dz,0.018)
   assert(subset==full && trace.fraction(q)==trace.fraction(ref) &&
      trace.owner(q)==trace.owner(ref) && trace.start_solid(q)==trace.start_solid(ref),"attached result parity")
   for axis in range(3) { assert(trace.normal(q,axis)==trace.normal(ref,axis),"attached normal parity") }
}

assert(trace.sphere_in(q,tree,leaves,0,8.0,0.3,0.0,0.0,-0.5,0.0,0.018,true),"attached hit with empty base")
def f64 got=trace.fraction(q)
def int owner=trace.owner(q)
assert(trace.sphere(ref,tree,8.0,0.3,0.0,0.0,-0.5,0.0,0.018) &&
   trace.fraction(ref)==got && trace.owner(ref)==owner,"attached empty-base parity")
assert(!trace.sphere_in(q,tree,leaves,0,8.0,0.3,0.0,0.0,-0.5,0.0,0.018,false),"attachment scan opt-out")
assert(tri.attach(tree,0),"detached")
tri.destroy(extension)
free(leaves)
free(q)
free(ref)
tri.destroy(tree)
0
