;; Sections are [z, horizontal radius, vertical radius, center x, center y].
;; Local X/Y are signed multiples of the radii, Z is the span fraction.
module core.math.parse.3d.gltf.loft(shell,points,bezier)
use core
use core.math (sin,cos,abs)
use core.math.parse.3d.gltf.surface as surface

fn _valid(list stations) bool {
   if stations.len<2 || stations.len>256 { return false }
   mut f64 last= -1e39
   for row in stations {
      if !is_list(row) || row.len!=5 { return false }
      for v in row {
         if (!is_int(v) && !is_float(v)) || !(abs(float(v))<=3.4e38) { return false }
      }
      if float(row[0])<=last || float(row[1])<=0.0 || float(row[2])<=0.0 { return false }
      last=float(row[0])
   }
   true
}

fn shell(list stations,list contour=[],int sides=32) dict {
   "Loft an arbitrary closed XY profile along Z. Omit the contour for ellipses. Ends stay open."
   if !_valid(stations) || (contour.len==0 && (sides<3 || sides>4096)) { return {} }
   mut list shape=contour
   if shape.len==0 {
      for k in range(sides) {
         def f64 a=6.283185307179586*float(k)/float(sides)
         shape=shape.append([cos(a),sin(a)])
      }
   }
   mut list rows=[]
   for s in stations {
      mut list row=[]
      for p in shape {
         if !is_list(p) || p.len!=2 { return {} }
         for v in p { if !is_float(v) && !is_int(v) { return {} } }
         row=row.append([float(s[3])+float(p[0])*float(s[1]),float(s[4])+float(p[1])*float(s[2]),s[0]])
      }
      rows=rows.append(row)
   }
   surface.grid(rows,true)
}

fn points(list stations,str spans,str coords) bytes {
   "Evaluate an irregular loft. One interval index and three local doubles per control point preserve fine surface details."
   assert(_valid(stations) && spans.len>0 && coords.len==24*spans.len,"invalid loft")
   def bytes result=bytes(12*spans.len)
   def ptr dst=result,src=coords
   ;; Bit 7 selects the reverse direction, which keeps tiny depths
   ;; accurate next to a zero section even after editing its position.
   assert(stations.len<=129,"too many fitted sections")
   def bytes coeff=bytes(160*(stations.len-1))
   def ptr base=coeff
   for i in range(stations.len-1) {
      for k in range(5) {
         def f64 a=float(stations[i][k]),b=float(stations[i+1][k])
         store64_f64(base,a,160*i+8*k)
         store64_f64(base,b-a,160*i+40+8*k)
         store64_f64(base,b,160*i+80+8*k)
         store64_f64(base,a-b,160*i+120+8*k)
      }
   }
   for i in range(spans.len) {
      def int code=load8(spans,i),j=code&127
      def f64 t=load64_f64(src,24*i+16)
      assert(j+1<stations.len && t>=0.0 && t<=1.0,"loft sample outside span")
      def ptr a=base+160*j+80*(code>>7)
      for k in range(2) {
         def f64 r=load64_f64(a,8+8*k)+t*load64_f64(a,48+8*k)
         def f64 c=load64_f64(a,24+8*k)+t*load64_f64(a,64+8*k)
         def f64 offset=r*load64_f64(src,24*i+8*k)
         store32_f32(dst,c==0.0 ? offset : c+offset,12*i+4*k)
      }
      def f64 z=load64_f64(a,0),dz=t*load64_f64(a,40)
      store32_f32(dst,z==0.0 ? dz : z+dz,12*i+8)
   }
   result
}

fn _weights(int i,int steps) list {
   def f64 t=float(i)/float(steps),s=1.0-t
   [s*s*s,3.0*s*s*t,3.0*s*t*t,t*t*t]
}

fn bezier(list net,int columns=12,int rows=12) dict {
   "Sample a bicubic Bezier surface from four rows of four XYZ control points."
   if net.len!=4 || columns<1 || rows<1 || columns>256 || rows>256 { return {} }
   for line in net {
      if !is_list(line) || line.len!=4 { return {} }
      for point in line {
         if !is_list(point) || point.len!=3 { return {} }
         for v in point { if !is_float(v) && !is_int(v) { return {} } }
      }
   }
   mut list samples=[]
   for j in range(rows+1) {
      def wy=_weights(j,rows)
      mut list curve=[],row=[]
      for i in range(4) {
         mut list point=[]
         for k in range(3) {
            mut f64 value=0.0
            for b in range(4) { value+=float(net[b][i][k])*float(wy[b]) }
            point=point.append(value)
         }
         curve=curve.append(point)
      }
      for i in range(columns+1) {
         def wx=_weights(i,columns)
         mut list point=[]
         for k in range(3) {
            mut f64 value=0.0
            for b in range(4) { value+=float(curve[b][k])*float(wx[b]) }
            point=point.append(value)
         }
         row=row.append(point)
      }
      samples=samples.append(row)
   }
   surface.grid(samples)
}
