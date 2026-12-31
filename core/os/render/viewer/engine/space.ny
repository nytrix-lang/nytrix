;; Scene-space construction helpers. All 3D matrices use the renderer's
;; column-major layout. Domain errors return an empty list.
module core.os.render.viewer.engine.space(through,repeat_frames,apparent_size,rotate4,project4,
   box4,slice4,ball_shift,ball_walk,anamorph)
use core
use core.math (sin,cos,sqrt,exp)
use core.math.float (is_nan,is_inf)
use core.os.render.viewer.graphics.geometry.matrix as m
use core.os.render.viewer.engine.world.parts.aperture as gate

fn _finite(any x) bool {
   (is_float(x) || is_int(x)) && !is_nan(float(x)) && !is_inf(float(x))
}

fn _vector(any p,int n) bool {
   if !is_list(p) || p.len!=n { return false }
   for x in p { if !_finite(x) { return false } }
   true
}

fn through(list path) list {
   "Compose an ordered path of [entry, exit] frames. Cycles are allowed."
   if path.len>64 { return [] }
   mut result=m.mat4_identity()
   for pair in path {
      if !is_list(pair) || pair.len<2 || !gate.valid(pair[0]) || !gate.valid(pair[1]) { return [] }
      result=m.mat4_mul(gate.link(pair[0],pair[1]),result)
   }
   result
}

fn repeat_frames(list root,list branches,int depth,int budget=256) list {
   "Breadth-first placement for repeating rooms and fractals. The budget includes the root."
   if depth<0 || depth>32 || budget<1 || budget>4096 || branches.len>64 ||
   !_vector(root,18) || root[0]!=4 || root[1]!=4 { return [] }
   for b in branches { if !_vector(b,18) || b[0]!=4 || b[1]!=4 { return [] } }
   mut frames=[root]
   mut start=0
   for level in range(depth) {
      def stop=frames.len
      for i in range(start,stop) {
         for branch in branches {
            if frames.len==budget { return frames }
            def next=m.mat4_mul(frames[i],branch)
            if !_vector(next,18) { return [] }
            frames=frames.append(next)
         }
      }
      start=stop
   }
   frames
}

fn apparent_size(list eye,list centre,f64 scale) list {
   "Scale about a pinhole camera. The object changes range while its silhouette stays fixed."
   if scale<=0.0 || !_finite(scale) || !_vector(eye,3) || !_vector(centre,3) { return [] }
   def out=m.mat4_scale(scale,scale,scale)
   for i in range(3) { out[14+i]=float(eye[i])+(float(centre[i])-eye[i])*scale }
   out
}

fn rotate4(list p,int i,int j,f64 radians) list {
   "Rotate a 4D point in any one of its six coordinate planes."
   if !_vector(p,4) || i<0 || j<0 || i>=4 || j>=4 || i==j || !_finite(radians) { return [] }
   def q=p.clone()
   def f64 c=cos(radians),s=sin(radians)
   q[i]=float(p[i])*c-float(p[j])*s
   q[j]=float(p[i])*s+float(p[j])*c
   q
}

fn project4(list p,f64 distance=3.0) list {
   "Perspective from the positive W axis onto W=0, rejecting points behind the eye."
   if !_vector(p,4) || !_finite(distance) || distance<=0.0 || distance-float(p[3])<=0.00001 { return [] }
   def f64 k=distance/(distance-float(p[3]))
   [k*float(p[0]),k*float(p[1]),k*float(p[2])]
}

fn ball_shift(list p,list offset) list {
   "Möbius translation in the open unit Poincaré ball. Apply the negative offset to undo it."
   if !_vector(p,3) || !_vector(offset,3) { return [] }
   mut f64 a=0.0,b=0.0,c=0.0
   for i in range(3) {
      a+=float(offset[i])*offset[i]
      b+=float(p[i])*p[i]
      c+=float(offset[i])*p[i]
   }
   def f64 den=1.0+2.0*c+a*b
   if a>=1.0 || b>=1.0 || den<1e-12 { return [] }
   mut q=[]
   for i in range(3) { q=q.append(((1.0+2.0*c+b)*offset[i]+(1.0-a)*p[i])/den) }
   q
}

fn box4(list half) list {
   "A 4D box as [16 corners, 48 tetrahedra]: eight boundary cubes, six tetrahedra each."
   if !_vector(half,4) { return [] }
   mut points=[],cells=[]
   for i in range(16) {
      points=points.append([(i&1)!=0 ? float(half[0]) : -float(half[0]),(i&2)!=0 ? float(half[1]) : -float(half[1]),
            (i&4)!=0 ? float(half[2]) : -float(half[2]),(i&8)!=0 ? float(half[3]) : -float(half[3])])
   }
   for axis in range(4) {
      mut free=[]
      for k in range(4) { if k!=axis { free=free.append(1<<k) } }
      for side in range(2) {
         def int base=side<<axis,last=base|int(free[0])|int(free[1])|int(free[2])
         ;; One tetrahedron per order of leaving the first corner.
         for order in [[0,1],[0,2],[1,0],[1,2],[2,0],[2,1]] {
            def int first=base|int(free[order[0]])
            cells=cells.append([base,first,first|int(free[order[1]]),last])
         }
      }
   }
   return [points,cells]
}

fn slice4(list points,list cells,f64 w=0.0) list {
   "Cut a 4D solid by the hyperplane W=w: triangles and quads of the 3D object a player meets there."
   mut faces=[]
   if !_finite(w) { return faces }
   for cell in cells {
      mut below=[],above=[]
      for i in cell { if float(points[i][3])<w { below=below.append(points[i]) } else { above=above.append(points[i]) } }
      if below.len==0 || above.len==0 { continue }
      mut face=[]
      for i in range(below.len) {
         for k in range(above.len) {
            ;; Two and two: walk the quad around, not across.
            def a=below[i],b=above[i==1 ? above.len-1-k : k]
            def f64 t=(w-float(a[3]))/(float(b[3])-float(a[3]))
            face=face.append([float(a[0])+t*(float(b[0])-float(a[0])),float(a[1])+t*(float(b[1])-float(a[1])),
                  float(a[2])+t*(float(b[2])-float(a[2]))])
         }
      }
      faces=faces.append(face)
   }
   faces
}

fn ball_walk(list position,list step) list {
   "Move through hyperbolic space by `step`, in metres of the walker's own ground. Never reaches the rim."
   if !_vector(position,3) || !_vector(step,3) { return [] }
   def f64 d=sqrt(float(step[0])*step[0]+float(step[1])*step[1]+float(step[2])*step[2])
   if d<1e-12 { return position.clone() }
   ;; A hyperbolic length d is tanh(d/2) from the centre of the ball.
   def f64 e=exp(-d),k=(1.0-e)/((1.0+e)*d)
   def list q=ball_shift([k*float(step[0]),k*float(step[1]),k*float(step[2])],position)
   if q.len!=3 { return position.clone() }
   ;; Past about 28 m from the centre a double cannot tell the walker from the rim: stop there.
   def f64 r=sqrt(float(q[0])*q[0]+float(q[1])*q[1]+float(q[2])*q[2]),limit=1.0-1e-12
   if r<=limit { return q }
   def f64 s=limit/r
   return [q[0]*s,q[1]*s,q[2]*s]
}

fn anamorph(list eye,list points,list depths) list {
   "Scatter a drawing in depth: each point slides along its sight line, so the pieces join up only from `eye`."
   if !_vector(eye,3) || points.len!=depths.len { return [] }
   mut out=[]
   for i in range(points.len) {
      if !_vector(points[i],3) || !_finite(depths[i]) || float(depths[i])<=0.0 { return [] }
      def f64 k=float(depths[i])
      out=out.append([float(eye[0])+k*(float(points[i][0])-eye[0]),float(eye[1])+k*(float(points[i][1])-eye[1]),
            float(eye[2])+k*(float(points[i][2])-eye[2])])
   }
   out
}
