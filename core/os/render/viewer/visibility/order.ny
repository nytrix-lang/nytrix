;; Stable ordering with a bounded amount of load-time work. The caller
;; supplies world bounds only for certified opaque rigid triangle parts.
module core.os.render.viewer.visibility.order(bounds,disjoint,order)
use core

fn bounds(any lo,any hi) list {
   if !is_list(lo) || !is_list(hi) || lo.len<3 || hi.len<3 { return [] }
   for axis in range(3) {
      def f64 a=float(lo[axis]), b=float(hi[axis])
      if !(abs(a)<=1e12 && abs(b)<=1e12 && a<=b) { return [] }
   }
   [lo,hi]
}

fn disjoint(any a,any b) bool {
   if !is_list(a) || !is_list(b) || a.len!=2 || b.len!=2 { return false }
   for axis in range(3) {
      def f64 al=float(a[0][axis]), ah=float(a[1][axis])
      def f64 bl=float(b[0][axis]), bh=float(b[1][axis])
      def f64 margin=0.00001*(1.0+max(max(abs(al),abs(ah)),max(abs(bl),abs(bh))))
      if ah+margin<bl || bh+margin<al { return true }
   }
   false
}

fn order(list parts,list keys,list boxes) list {
   "Stable adjacent exchanges preserve every uncertified, touching or overlapping pair."
   def int n=parts.len
   if n<2 || n>4096 || n!=keys.len || n!=boxes.len { return parts }
   mut int i=1, swaps=0
   while i<n && swaps<65536 {
      mut int j=i
      while j>0 && swaps<65536 && int(keys[j])<int(keys[j-1]) && disjoint(boxes[j],boxes[j-1]) {
         def item=parts[j-1], key=keys[j-1], box=boxes[j-1]
         parts[j-1]=parts[j] keys[j-1]=keys[j] boxes[j-1]=boxes[j]
         parts[j]=item keys[j]=key boxes[j]=box
         j-=1 swaps+=1
      }
      i+=1
   }
   parts
}
