;; Conservative draw ordering for static fully opaque parts. A depth interval
;; bounds every point of a part from the camera. Reorder only pairs whose
;; intervals are strictly separated; overlapping/coplanar/masked parts keep
;; their order so equal-depth and alpha-coverage pixels remain deterministic.
module core.os.render.viewer.graphics.visibility.overdraw(order,interval)
use core

fn interval(f64 center_distance,f64 radius) list {
   "Conservative near/far distance from an enclosing sphere. Unknown bounds
   fail open and block exchanges with neighboring parts."
   if !(center_distance>=0.0 && center_distance<=1e20 &&
      radius>=0.0 && radius<=1e20) { return [] }
   [max(0.0,center_distance-radius),center_distance+radius]
}

fn order(list parts,list bounds) list {
   "Stable insertion sort allowing only provably front-before-back adjacent
   swaps. Invalid bounds, ties and overlapping depth intervals are barriers."
   def n=parts.len
   if n<2 || n!=bounds.len || n>4096 { return parts }
   mut i=1
   while i<n {
      mut j=i
      while j>0 {
         def a=bounds.get(j-1,[])
         def b=bounds.get(j,[])
         if !is_list(a) || !is_list(b) || a.len<2 || b.len<2 ||
         !(float(b[1])+0.00001<float(a[0])) { break }
         def pa=parts[j-1]
         parts[j-1]=parts[j]
         parts[j]=pa
         bounds[j-1]=b
         bounds[j]=a
         j-=1
      }
      i+=1
   }
   parts
}
