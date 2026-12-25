;; Stable ordering with a bounded amount of load-time work. The caller
;; supplies world bounds only for certified opaque rigid triangle parts.
module core.os.render.viewer.visibility.order(bounds,disjoint,order)
use core

fn bounds(any lo,any hi) list {
   if !is_list(lo) || !is_list(hi) || lo.len<3 || hi.len<3 { return [] }
   def f64 a0=float(lo[0]), b0=float(hi[0])
   if !(abs(a0)<=1e12 && abs(b0)<=1e12 && a0<=b0) { return [] }
   def f64 a1=float(lo[1]), b1=float(hi[1])
   if !(abs(a1)<=1e12 && abs(b1)<=1e12 && a1<=b1) { return [] }
   def f64 a2=float(lo[2]), b2=float(hi[2])
   if !(abs(a2)<=1e12 && abs(b2)<=1e12 && a2<=b2) { return [] }
   [lo,hi]
}

fn disjoint(any a,any b) bool {
   if !is_list(a) || !is_list(b) || a.len!=2 || b.len!=2 { return false }
   def alo=a[0], ahi=a[1], blo=b[0], bhi=b[1]
   mut f64 al=float(alo[0]), ah=float(ahi[0]), bl=float(blo[0]), bh=float(bhi[0])
   mut f64 margin=0.00001*(1.0+max(max(abs(al),abs(ah)),max(abs(bl),abs(bh))))
   if ah+margin<bl || bh+margin<al { return true }
   al=float(alo[1]) ah=float(ahi[1]) bl=float(blo[1]) bh=float(bhi[1])
   margin=0.00001*(1.0+max(max(abs(al),abs(ah)),max(abs(bl),abs(bh))))
   if ah+margin<bl || bh+margin<al { return true }
   al=float(alo[2]) ah=float(ahi[2]) bl=float(blo[2]) bh=float(bhi[2])
   margin=0.00001*(1.0+max(max(abs(al),abs(ah)),max(abs(bl),abs(bh))))
   if ah+margin<bl || bh+margin<al { return true }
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
