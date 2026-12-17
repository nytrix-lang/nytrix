;; One stepped parameter lane per insert. Points use project seconds, and
;; the worker follows the sample clock through seeks and arrangement loops.
module core.os.sound.daw.plugin.automation(bake,at,point,applied,mark)
use core
use core.os.sound.daw.plugin.insert as insert

def int step=64

fn bake(dict handle,dict lane,int rate) ptr {
   def list points=lane.get("points",[])
   def ptr out=zalloc(16+step*points.len)
   if !out { return 0 }
   store32(out,points.len,0)
   store32(out,0,4)
   def int id=int(lane.get("id",-1))
   mut int previous= -1
   for i in range(points.len) {
      def row=points[i]
      def int sample=int(float(row[0])*float(rate)+0.5)
      def ptr dst=ptr_add(out,16+i*step)
      if sample<=previous || !insert.prepare_parameter(handle,ptr_add(dst,8),id,float(row[1])) {
         free(out)
         return 0
      }
      store32(dst,sample,0)
      previous=sample
   }
   out
}

fn at(ptr lane,int sample) int {
   if sample<0 { return -1 }
   mut int lo=0
   mut int hi=load32(lane,0)
   while lo<hi {
      def int mid=(lo+hi)>>1
      if load32(lane,16+mid*step)<=sample { lo=mid+1 }
      else { hi=mid }
   }
   lo-1
}

fn point(ptr lane,int index) ptr { ptr_add(lane,24+index*step) }

fn applied(ptr lane) int { int(load32(lane,4))-1 }

fn mark(ptr lane,int index) { store32(lane,index+1,4) }
