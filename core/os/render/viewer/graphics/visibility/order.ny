;; Stable ordering with a bounded amount of load-time work. The caller
;; supplies world bounds only for certified opaque rigid triangle parts.
module core.os.render.viewer.graphics.visibility.order(bounds,disjoint,order)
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
   mut int first=1
   while first<n && int(keys[first])>=int(keys[first-1]) { first+=1 }
   if first==n { return parts }
   ;; Sort indices. Compute each axis tolerance once. Taking the larger
   ;; tolerance of a pair gives the same margin as disjoint().
   ;; Layout per 88-byte record: [0..71] = 3*(lo, hi, tol) f64, [72] = valid u32, [80] = packed pipeline / texture i64.
   def bytes scratch=bytes(92*n)
   def ptr base=scratch,ids=base+88*n
   for i in range(n) {
      def box=boxes[i]
      def ptr dst=base+88*i
      store32(ids,i,4*i)
      store64(dst,int(keys[i]),80)
      if !is_list(box) || box.len!=2 {
         store32(dst,0,72)
         continue
      }
      def lo_l=box[0], hi_l=box[1]
      def f64 x0=float(lo_l[0]), x1=float(hi_l[0])
      store64_f64(dst,x0,0) store64_f64(dst,x1,8)
      store64_f64(dst,0.00001*(1.0+max(abs(x0),abs(x1))),16)
      def f64 y0=float(lo_l[1]), y1=float(hi_l[1])
      store64_f64(dst,y0,24) store64_f64(dst,y1,32)
      store64_f64(dst,0.00001*(1.0+max(abs(y0),abs(y1))),40)
      def f64 z0=float(lo_l[2]), z1=float(hi_l[2])
      store64_f64(dst,z0,48) store64_f64(dst,z1,56)
      store64_f64(dst,0.00001*(1.0+max(abs(z0),abs(z1))),64)
      store32(dst,1,72)
   }
   mut int swaps=0,i=first
   while i<n && swaps<65536 {
      def ptr ai=base+88*i
      if load32(ai,72)==0 { i+=1 continue }
      mut int j=i
      def int key=load64(ai,80)
      def f64 ax0=load64_f64(ai,0), ax1=load64_f64(ai,8), axm=load64_f64(ai,16)
      def f64 ay0=load64_f64(ai,24), ay1=load64_f64(ai,32), aym=load64_f64(ai,40)
      def f64 az0=load64_f64(ai,48), az1=load64_f64(ai,56), azm=load64_f64(ai,64)
      while j>0 && swaps<65536 {
         def int prev=load32(ids,4*(j-1))
         def ptr bi=base+88*prev
         if key>=load64(bi,80) || load32(bi,72)==0 { break }
         def f64 bxm=load64_f64(bi,16), mx=axm>bxm ? axm : bxm
         mut bool apart=ax1+mx<load64_f64(bi,0) || load64_f64(bi,8)+mx<ax0
         if !apart {
            def f64 bym=load64_f64(bi,40), my=aym>bym ? aym : bym
            apart=ay1+my<load64_f64(bi,24) || load64_f64(bi,32)+my<ay0
            if !apart {
               def f64 bzm=load64_f64(bi,64), mz=azm>bzm ? azm : bzm
               apart=az1+mz<load64_f64(bi,48) || load64_f64(bi,56)+mz<az0
            }
         }
         if !apart { break }
         store32(ids,prev,4*j)
         j-=1 swaps+=1
      }
      store32(ids,i,4*j)
      i+=1
   }
   if swaps>0 {
      def list items=clone(parts),original=clone(keys),bounds_list=clone(boxes)
      for j in range(i) {
         def int at=load32(ids,4*j)
         if at==j { continue }
         parts[j]=items[at] keys[j]=original[at] boxes[j]=bounds_list[at]
      }
   }
   parts
}
