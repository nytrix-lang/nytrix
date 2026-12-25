;; Six-neighbour connectivity for small editable solid grids. Foundation is
;; an explicit mask; decorative water and nearby disconnected objects cannot
;; support a component merely because they share its bounding box.
module core.math.physics.supportgrid(classify)
use core

fn classify(ptr cells,ptr foundation,int nx,int ny,int nz) dict {
   "Borrow both grids. Return component index lists and their foundation contact."
   def int volume=nx*ny*nz
   if !cells || nx<1 || ny<1 || nz<1 || nx>128 || ny>128 || nz>128 || volume>262144 { return {} }
   def ptr seen=zalloc(volume)
   def ptr queue=malloc(volume*8)
   if !seen || !queue {
      if seen { free(seen) } if queue { free(queue) }
      return {}
   }
   defer { free(seen) free(queue) }
   mut list parts=[]
   mut int occupied=0
   for first in range(volume) {
      if load8(cells,first)==0 || load8(seen,first)!=0 { continue }
      mut int head=0,tail=1
      mut bool supported=false
      mut list indices=[]
      store64(queue,first,0)
      store8(seen,1,first)
      while head<tail {
         def int at=load64(queue,head*8)
         head+=1
         indices=indices.append(at)
         if foundation && load8(foundation,at)!=0 { supported=true }
         def int x=at%nx,y=(at/nx)%ny,z=at/(nx*ny)
         for side in range(6) {
            def int axis=side/2,sign=side%2==0 ? -1 : 1
            def int position=axis==0 ? x : axis==1 ? y : z
            def int extent=axis==0 ? nx : axis==1 ? ny : nz
            if position+sign<0 || position+sign>=extent { continue }
            def int next=at+sign*(axis==0 ? 1 : axis==1 ? nx : nx*ny)
            if load8(cells,next)!=0 && load8(seen,next)==0 {
               store8(seen,1,next)
               store64(queue,next,tail*8)
               tail+=1
            }
         }
      }
      occupied+=tail
      parts=parts.append({"indices":indices,"supported":supported})
   }
   {"components":parts,"occupied":occupied}
}
