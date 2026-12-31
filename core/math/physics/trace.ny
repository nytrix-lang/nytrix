;; A query is a reusable f64 scratch buffer, one per thread. Slots 0..5
;; hold swept bounds, 6..11 hit output, 12..22 motion, 23..30 SAT scratch.
module core.math.physics.trace(recover, recover_in, query, gather, sphere_in, fraction, normal, owner, start_solid, position, ray, debug_ray, sphere, capsule, box, slide, walk)
use core
use core.math (sqrt)
use core.tbuf (f64buf_new)
use core.math.physics.bvh (read_f, write_f, low, high, BVH_ROOT, stride, triangle, face, overlap)
use core.math.physics.bvh as trees
use core.math.physics.narrowphase (round_face, box_face, closest)

fn query() ptr { f64buf_new(38) }

fn fraction(ptr q) f64 { read_f(q,6) }

fn normal(ptr q,int axis) f64 { read_f(q,7+axis) }

fn start_solid(ptr q) bool { read_f(q,10)>0.0 }

fn owner(ptr q) int { int(read_f(q,11)) }

fn position(ptr q,int axis) f64 { read_f(q,31+axis) }

fn _cast(ptr q,ptr tree,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,
   f64 r,f64 h,f64 ex,f64 ey,f64 ez) bool {
   write_f(q,0,x+low(dx,0.0)-ex) write_f(q,3,x+high(dx,0.0)+ex)
   write_f(q,1,y+low(dy,0.0)-ey) write_f(q,4,y+high(dy,0.0)+ey+h)
   write_f(q,2,z+low(dz,0.0)-ez) write_f(q,5,z+high(dz,0.0)+ez)
   write_f(q,6,1.0) write_f(q,10,0.0) write_f(q,11,-1.0)
   write_f(q,7,0.0) write_f(q,8,0.0) write_f(q,9,0.0)
   write_f(q,12,x) write_f(q,13,y) write_f(q,14,z)
   write_f(q,15,dx) write_f(q,16,dy) write_f(q,17,dz)
   write_f(q,18,r) write_f(q,19,h)
   write_f(q,20,ex) write_f(q,21,ey) write_f(q,22,ez)
   mut ptr at=tree
   while at { _scan(q,at,r) at=trees.attachment(at) }
   fraction(q)<1.0
}

fn _scan(ptr q,ptr tree,f64 r) {
   if !tree || read_f(tree,2)==0.0 || !overlap(q,0,tree,BVH_ROOT) { return }
   mut node=BVH_ROOT
   def end=int(read_f(tree,BVH_ROOT+8))
   while node<end {
      if overlap(q,0,tree,node) {
         def n=int(read_f(tree,node+7))
         if n>0 {
            mut k=face(tree,int(read_f(tree,node+6)))
            def stop=k+n*triangle
            while k<stop {
               if r>0.0 { round_face(q,tree,k) } else { box_face(q,tree,k) }
               k+=triangle
            }
         }
         node+=stride
      } else {
         def skip=int(read_f(tree,node+8))
         if skip<=node { return }
         node=skip
      }
   }
}

fn gather(ptr q,ptr tree,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 r,ptr out,int cap) int {
   "Write to out (int32 each) the leaves overlapping the box swept by a sphere of radius r, in walk order. Return the count, or -1 when more than cap."
   ;; Only the base tree's leaves are gathered (offsets are local to it).
   ;; sphere_in walks every attached tree in full afterwards, in the same
   ;; order as a full cast, so attachments no longer force the slow path.
   write_f(q,0,x+low(dx,0.0)-r) write_f(q,3,x+high(dx,0.0)+r)
   write_f(q,1,y+low(dy,0.0)-r) write_f(q,4,y+high(dy,0.0)+r)
   write_f(q,2,z+low(dz,0.0)-r) write_f(q,5,z+high(dz,0.0)+r)
   if !tree || read_f(tree,2)==0.0 { return 0 }
   mut int n=0
   mut node=BVH_ROOT
   def end=int(read_f(tree,BVH_ROOT+8))
   while node<end {
      if overlap(q,0,tree,node) {
         if int(read_f(tree,node+7))>0 {
            if n>=cap { return -1 }
            store32(out,node,n*4)
            n+=1
         }
         node+=stride
      } else {
         def skip=int(read_f(tree,node+8))
         if skip<=node { return n }
         node=skip
      }
   }
   n
}

fn sphere_in(ptr q,ptr tree,ptr leaves,int count,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 r,bool scan_attached=true) bool {
   "sphere over only the leaves from gather. When the gather box holds this cast's box, the leaves tested and their order match a full walk, so the result is the same."
   write_f(q,0,x+low(dx,0.0)-r) write_f(q,3,x+high(dx,0.0)+r)
   write_f(q,1,y+low(dy,0.0)-r) write_f(q,4,y+high(dy,0.0)+r)
   write_f(q,2,z+low(dz,0.0)-r) write_f(q,5,z+high(dz,0.0)+r)
   write_f(q,6,1.0) write_f(q,10,0.0) write_f(q,11,-1.0)
   write_f(q,7,0.0) write_f(q,8,0.0) write_f(q,9,0.0)
   write_f(q,12,x) write_f(q,13,y) write_f(q,14,z)
   write_f(q,15,dx) write_f(q,16,dy) write_f(q,17,dz)
   write_f(q,18,r) write_f(q,19,0.0)
   write_f(q,20,r) write_f(q,21,r) write_f(q,22,r)
   if !tree { return false }
   mut int i=0
   while i<count {
      def int node=load32(leaves,i*4)
      if overlap(q,0,tree,node) {
         mut k=face(tree,int(read_f(tree,node+6)))
         def stop=k+int(read_f(tree,node+7))*triangle
         while k<stop {
            round_face(q,tree,k)
            k+=triangle
         }
         ;; A solid-start hit at time zero is already the earliest possible
         ;; result. Later triangles cannot change its owner or normal: the
         ;; narrowphase only replaces a hit at a strictly smaller fraction.
         if read_f(q,6)==0.0 && read_f(q,10)>0.0 { return true }
      }
      i+=1
   }
   if !scan_attached { return fraction(q)<1.0 }
   mut ptr at=trees.attachment(tree)
   while at { _scan(q,at,r) at=trees.attachment(at) }
   fraction(q)<1.0
}

fn ray(ptr q,ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz) bool {
   _cast(q,p,x,y,z,dx,dy,dz,0.0,0.0,0.0,0.0,0.0)
}

fn debug_ray(ptr q,ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,ptr row) bool {
   "One eight-double record per selected ray. Kind 4 hit or 5 miss, origin, clipped displacement, owner."
   def bool hit=ray(q,p,x,y,z,dx,dy,dz)
   if row {
      def f64 t=hit ? fraction(q) : 1.0
      write_f(row,0,hit ? 4.0 : 5.0)
      write_f(row,1,x) write_f(row,2,y) write_f(row,3,z)
      write_f(row,4,dx*t) write_f(row,5,dy*t) write_f(row,6,dz*t)
      write_f(row,7,hit ? float(owner(q)) : -1.0)
   }
   hit
}

fn box(ptr q,ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 ex,f64 ey,f64 ez) bool {
   _cast(q,p,x,y,z,dx,dy,dz,0.0,0.0,ex,ey,ez)
}

fn sphere(ptr q,ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 r) bool {
   _cast(q,p,x,y,z,dx,dy,dz,r,0.0,r,r,r)
}

fn capsule(ptr q,ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 r,f64 h) bool {
   "The starting position is the lower sphere centre. h is the distance between caps."
   _cast(q,p,x,y,z,dx,dy,dz,r,h,r,r,r)
}

fn _position(ptr q,f64 x,f64 y,f64 z) {
   write_f(q,31,x) write_f(q,32,y) write_f(q,33,z)
}

fn slide(ptr q,ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 r,f64 h=0.0) {
   "Advance to contact and project the unconsumed motion onto successive contact planes."
   mut a,b,c=x,y,z
   mut u,v,w=dx,dy,dz
   mut i=0
   while i<5 && u*u+v*v+w*w>1e-16 {
      if !capsule(q,p,a,b,c,u,v,w,r,h) { a+=u b+=v c+=w break }
      def nx,ny,nz=normal(q,0),normal(q,1),normal(q,2)
      def t=fraction(q)
      a+=u*t+nx*1e-6
      b+=v*t+ny*1e-6
      c+=w*t+nz*1e-6
      def inward=low(0.0,nx*u+ny*v+nz*w)
      if inward>=0.0 { break }
      u=(u-inward*nx)*(1.0-t)
      v=(v-inward*ny)*(1.0-t)
      w=(w-inward*nz)*(1.0-t)
      i+=1
   }
   _position(q,a,b,c)
}

fn walk(ptr q,ptr p,f64 x,f64 y,f64 z,f64 dx,f64 dz,f64 r,f64 h,f64 step_height) {
   "Compare grounded slide and raised paths. Reject ceilings, steep landings and unsupported steps."
   slide(q,p,x,y,z,dx,0.0,dz,r,h)
   def a,b,c=position(q,0),position(q,1),position(q,2)
   def flat=(a-x)*dx+(c-z)*dz
   if step_height<=0.0 || flat>=dx*dx+dz*dz-1e-10 { return }
   if !capsule(q,p,x,y,z,0.0,-0.002,0.0,r,h) || normal(q,1)<0.65 { return }
   if capsule(q,p,x,y,z,0.0,step_height,0.0,r,h) { return }
   slide(q,p,x,y+step_height,z,dx,0.0,dz,r,h)
   def u,v,w=position(q,0),position(q,1),position(q,2)
   def drop=step_height+0.002
   if (u-x)*dx+(w-z)*dz>flat && capsule(q,p,u,v,w,0.0,-drop,0.0,r,h) && normal(q,1)>=0.65 {
      _position(q,u,v-drop*fraction(q)+1e-6,w)
   } else { _position(q,a,b,c) }
}

fn recover(ptr q,ptr tree,f64 x,f64 y,f64 z,f64 r) bool {
   "Deepest sphere contact for correcting residual joint projection overlap."
   write_f(q,0,x-r) write_f(q,1,y-r) write_f(q,2,z-r)
   write_f(q,3,x+r) write_f(q,4,y+r) write_f(q,5,z+r)
   mut best=r*r
   mut ptr at=tree
   while at {
      if read_f(at,2)>0.0 && overlap(q,0,at,BVH_ROOT) {
         mut node=BVH_ROOT
         def end=int(read_f(at,BVH_ROOT+8))
         while node<end {
            if overlap(q,0,at,node) {
               mut k=face(at,int(read_f(at,node+6)))
               def stop=k+int(read_f(at,node+7))*triangle
               while k<stop {
                  def d=closest(q,x,y,z,read_f(at,k),read_f(at,k+1),read_f(at,k+2),
                     read_f(at,k+3),read_f(at,k+4),read_f(at,k+5),read_f(at,k+6),read_f(at,k+7),read_f(at,k+8))
                  if d<best && d>1e-20 {
                     best=d
                     write_f(q,11,read_f(at,k+12))
                     memcpy(q+56,q+224,24)
                  }
                  k+=triangle
               }
               node+=stride
            } else {
               def skip=int(read_f(at,node+8))
               if skip<=node { break }
               node=skip
            }
         }
      }
      at=trees.attachment(at)
   }
   if best>=r*r { return false }
   def dist=sqrt(best)
   write_f(q,6,dist-r)
   write_f(q,7,read_f(q,7)/dist)
   write_f(q,8,read_f(q,8)/dist)
   write_f(q,9,read_f(q,9)/dist)
   true
}

fn recover_in(ptr q,ptr tree,ptr leaves,int count,f64 x,f64 y,f64 z,f64 r,bool scan_attached=true) bool {
   "recover over only the leaves from gather. Result matches full recover when the gather box holds this sphere's box."
   write_f(q,0,x-r) write_f(q,1,y-r) write_f(q,2,z-r)
   write_f(q,3,x+r) write_f(q,4,y+r) write_f(q,5,z+r)
   mut best=r*r
   if tree {
      mut int i=0
      while i<count {
         def int node=load32(leaves,i*4)
         if overlap(q,0,tree,node) {
            mut k=face(tree,int(read_f(tree,node+6)))
            def stop=k+int(read_f(tree,node+7))*triangle
            while k<stop {
               def d=closest(q,x,y,z,read_f(tree,k),read_f(tree,k+1),read_f(tree,k+2),
                  read_f(tree,k+3),read_f(tree,k+4),read_f(tree,k+5),read_f(tree,k+6),read_f(tree,k+7),read_f(tree,k+8))
               if d<best && d>1e-20 {
                  best=d
                  write_f(q,11,read_f(tree,k+12))
                  memcpy(q+56,q+224,24)
               }
               k+=triangle
            }
         }
         i+=1
      }
      if scan_attached {
         mut ptr at=trees.attachment(tree)
         while at {
            if read_f(at,2)>0.0 && overlap(q,0,at,BVH_ROOT) {
               mut node=BVH_ROOT
               def end=int(read_f(at,BVH_ROOT+8))
               while node<end {
                  if overlap(q,0,at,node) {
                     mut k=face(at,int(read_f(at,node+6)))
                     def stop=k+int(read_f(at,node+7))*triangle
                     while k<stop {
                        def d=closest(q,x,y,z,read_f(at,k),read_f(at,k+1),read_f(at,k+2),
                           read_f(at,k+3),read_f(at,k+4),read_f(at,k+5),read_f(at,k+6),read_f(at,k+7),read_f(at,k+8))
                        if d<best && d>1e-20 {
                           best=d
                           write_f(q,11,read_f(at,k+12))
                           memcpy(q+56,q+224,24)
                        }
                        k+=triangle
                     }
                     node+=stride
                  } else {
                     def skip=int(read_f(at,node+8))
                     if skip<=node { break }
                     node=skip
                  }
               }
            }
            at=trees.attachment(at)
         }
      }
   }
   if best>=r*r { return false }
   def dist=sqrt(best)
   write_f(q,6,dist-r)
   write_f(q,7,read_f(q,7)/dist)
   write_f(q,8,read_f(q,8)/dist)
   write_f(q,9,read_f(q,9)/dist)
   true
}
