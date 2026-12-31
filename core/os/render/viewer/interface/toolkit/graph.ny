;; Reusable graph drawing in physical framebuffer pixels.
;; Draw between begin_clip/end_clip (before graph labels). The same host
;; packet is used by immediate and retained GUI frames. No renderer state is
;; owned here. Vulkan uses the existing analytic rounded/capsule shaders;
;; other backends use an antialiased triangle mesh for connected strokes.
module core.os.render.viewer.interface.toolkit.graph(panel,rounded,begin_clip,end_clip,grid,line,stroke,segments,curve,handle,snap_rect,curve_points,area)
use core
use core.math (floor,round,ceil,sqrt,sin,cos,min,max)
use core.os.render as gfx
use core.os.render.viewer.base.shared (color_component)
use core.os.render.viewer.interface.toolkit.gui as gui

def f64 PI=3.141592653589793
def int MESH_LIMIT=8190*3

fn _valid(f64 x) bool {
   ;; Both comparisons fail for NaN. Keep positions inside the range where
   ;; f32 uploads and native scissor conversion remain well-defined.
   x>= -10000000.0 && x<=10000000.0
}

fn _packed_graph_ink(any color) int {
   if is_int(color) { return int(color) }
   gfx.color_pack(color_component(color,0),color_component(color,1),color_component(color,2),color_component(color,3))
}

fn _point(list p) bool {
   p.len>=2 && _valid(float(p[0])) && _valid(float(p[1]))
}

fn snap_rect(list rect) list {
   "Snap both edges independently; adjacent rectangles share pixel edges."
   if rect.len!=4 { return [] }
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if !_valid(x) || !_valid(y) || !_valid(w) || !_valid(h) || w<0.0 || h<0.0 || !_valid(x+w) || !_valid(y+h) { return [] }
   def f64 left=float(round(x)),top=float(round(y))
   [left,top,float(round(x+w))-left,float(round(y+h))-top]
}

fn begin_clip(list rect) {
   "Always pair with end_clip. Empty/invalid bounds clip all drawing."
   def list r=snap_rect(rect)
   if r.len==4 { gui.push_clip_rect(r) }
   else { gui.push_clip_rect(0.0,0.0,0.0,0.0) }
}

fn end_clip() { gui.pop_clip_rect() }

fn _vert(list out,f64 x,f64 y,int color) list {
   out.append(x).append(y).append(color)
}

fn _tri(list out,list a,list b,list c,int ca,int cb,int cc) list {
   mut list v=_vert(out,float(a[0]),float(a[1]),ca)
   v=_vert(v,float(b[0]),float(b[1]),cb)
   _vert(v,float(c[0]),float(c[1]),cc)
}

fn _quad(list out,list a,list b,list c,list d,int ca,int cb,int cc,int cd) list {
   def list v=_tri(out,a,b,c,ca,cb,cc)
   _tri(v,a,c,d,ca,cc,cd)
}

fn _offset(list p,list n,f64 radius) list {
   [float(p[0])+float(n[0])*radius,float(p[1])+float(n[1])*radius]
}

fn _length(f64 x,f64 y) f64 { sqrt(x*x+y*y) }

fn _normal(list a,list b) list {
   def f64 dx=float(b[0])-float(a[0]),dy=float(b[1])-float(a[1])
   def f64 len=_length(dx,dy)
   len>0.00001 ? [-dy/len,dx/len] : [0.0,1.0]
}

fn _join(list a,list b) list {
   ;; Shared miter cross-section. Bound sharp corners so a reversing
   ;; waveform cannot grow an unbounded spike outside its clip.
   def f64 ax=float(a[0]),ay=float(a[1]),bx=float(b[0]),by=float(b[1])
   def f64 dot=ax*bx+ay*by
   if dot< -0.95 { return b }
   def f64 nx=(ax+bx)/(1.0+dot),ny=(ay+by)/(1.0+dot)
   def f64 len=_length(nx,ny)
   len>2.0 ? [nx*2.0/len,ny*2.0/len] : [nx,ny]
}

fn _cap(list out,list p,list n,f64 sign,f64 inner,f64 outer,int ink) list {
   ;; A semicircle closes each end of the strip. Its diameter shares the
   ;; strip's end cross-section, so translucent caps do not overpaint it.
   def f64 nx=float(n[0]),ny=float(n[1]),tx=ny*sign,ty= -nx*sign
   def int clear=ink&0xffffff
   def int steps=int(max(6,min(24,ceil(PI*outer/2.0))))
   mut list v=out
   mut list a=_offset(p,n,inner),b=_offset(p,n,outer)
   for i in range(1,steps+1) {
      def f64 angle=PI*float(i)/float(steps)
      def list d=[nx*cos(angle)+tx*sin(angle),ny*cos(angle)+ty*sin(angle)]
      def list c=_offset(p,d,inner),e=_offset(p,d,outer)
      v=_tri(v,p,a,c,ink,ink,ink)
      v=_quad(v,a,b,e,c,ink,clear,clear,ink)
      a=c b=e
   }
   v
}

fn _emit(list vertices) bool {
   if vertices.len==0 { return true }
   mut int first=0
   while first<vertices.len {
      def int size=int(min(MESH_LIMIT,vertices.len-first))
      if !gui.paint_triangles(slice(vertices,first,first+size)) { return false }
      first+=size
   }
   true
}

fn area(list points,f64 baseline,any color) bool {
   "Shade a trace to a horizontal baseline, fading to transparent at the axis."
   if points.len<2 || !_valid(baseline) { return false }
   def int ink=_packed_graph_ink(color),clear=ink&0xffffff
   mut vertices=[]
   mut a=points[0]
   if !_point(a) { return false }
   for i in range(1,points.len) {
      def b=points[i]
      if !_point(b) { return false }
      def f64 x0=float(a[0]),x1=float(b[0]),y0=float(a[1]),y1=float(b[1])
      if x1<x0 { return false }
      if x1>x0 {
         ;; Split a sign change at zero to avoid overlapping triangles.
         if (y0-baseline)*(y1-baseline)<0.0 {
            def cross=[x0+(x1-x0)*(baseline-y0)/(y1-y0),baseline]
            vertices=_tri(vertices,a,cross,[x0,baseline],ink,clear,clear)
            vertices=_tri(vertices,cross,b,[x1,baseline],clear,ink,clear)
         } else {
            vertices=_quad(vertices,a,b,[x1,baseline],[x0,baseline],ink,ink,clear,clear)
         }
      }
      a=b
   }
   _emit(vertices)
}

fn _mesh_path(list points,f64 width,int ink) bool {
   ;; Core and 1px alpha fringe share cross-sections at every join. This is
   ;; a GPU triangle stream, not CPU pixel plotting or repeated circles.
   def f64 inner=max(0.0,width*0.5-0.5),outer=width*0.5+0.5
   def int clear=ink&0xffffff
   def list a=points[0],b=points[1]
   mut list v=[],n=_normal(a,b)
   v=_cap(v,a,n,-1.0,inner,outer,ink)
   for i in range(1,points.len) {
      def list p=points[i-1],q=points[i]
      def list edge=_normal(p,q)
      def list next=i+1<points.len ? _join(edge,_normal(q,points[i+1])) : edge
      def list p1=_offset(p,n,inner),p2=_offset(p,n,-inner)
      def list p3=_offset(p,n,outer),p4=_offset(p,n,-outer)
      def list q1=_offset(q,next,inner),q2=_offset(q,next,-inner)
      def list q3=_offset(q,next,outer),q4=_offset(q,next,-outer)
      v=_quad(v,p1,p2,q2,q1,ink,ink,ink,ink)
      v=_quad(v,p3,p1,q1,q3,clear,ink,ink,clear)
      v=_quad(v,p2,p4,q4,q2,ink,clear,clear,ink)
      n=next
      if v.len>=MESH_LIMIT-3000 {
         if !_emit(v) { return false }
         v=[]
      }
   }
   v=_cap(v,points[points.len-1],n,1.0,inner,outer,ink)
   _emit(v)
}

fn _rounded_mesh(list r,f64 radius,int ink) bool {
   ;; Convex rounded fill with a one-pixel alpha fringe on GL. A real SDF
   ;; rounded quad is used on Vulkan, where the shader already has AA.
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def f64 inner=max(0.0,radius-0.5),outer=radius+0.5
   def list center=[x+w*0.5,y+h*0.5]
   def list corners=[[x+w-radius,y+h-radius],[x+radius,y+h-radius],[x+radius,y+radius],[x+w-radius,y+radius]]
   def int steps=int(max(4,min(24,ceil(radius*0.5))))
   def int clear=ink&0xffffff
   mut list v=[],prev=[],fringe=[],first=[],first_fringe=[]
   for corner in range(4) {
      def list c=corners[corner]
      for i in range(steps+1) {
         def f64 a=PI*0.5*(float(corner)+float(i)/float(steps))
         def list n=[cos(a),sin(a)]
         def list p=_offset(c,n,inner),q=_offset(c,n,outer)
         if prev.len==0 { first=p first_fringe=q }
         else {
            v=_tri(v,center,prev,p,ink,ink,ink)
            v=_quad(v,prev,fringe,q,p,ink,clear,clear,ink)
         }
         prev=p fringe=q
      }
   }
   v=_tri(v,center,prev,first,ink,ink,ink)
   v=_quad(v,prev,fringe,first_fringe,first,ink,clear,clear,ink)
   _emit(v)
}

fn rounded(list rect,f64 radius,any color) bool {
   "Rounded fill in physical pixels. Vulkan is analytic; GL uses AA mesh."
   def list r=snap_rect(rect)
   if r.len!=4 || !_valid(radius) || radius<0.0 { return false }
   def f64 w=float(r[2]),h=float(r[3])
   if w<=0.0 || h<=0.0 { return true }
   def f64 rad=min(radius,min(w,h)*0.5)
   if rad<0.5 || gfx.get_active_backend()==gfx.BACKEND_VK {
      return gui.paint_rounded_rect(float(r[0]),float(r[1]),w,h,rad<0.5 ? 0.0 : rad,color)
   }
   def int ink=_packed_graph_ink(color)
   _rounded_mesh(r,rad,ink)
}

fn panel(list rect,any color,f64 radius=6.0) bool {
   "Draw a graph panel; all dimensions and corner radius are physical pixels."
   rounded(rect,radius,color)
}

fn handle(f64 x,f64 y,f64 radius,any color,any edge=nil) bool {
   "Draw an editable node. The optional edge is a one-pixel outline."
   if !_valid(x) || !_valid(y) || !_valid(radius) || radius<=0.0 { return false }
   def f64 r=max(1.0,radius)
   if is_nil(edge) { return rounded([x-r,y-r,2.0*r,2.0*r],r,color) }
   if !rounded([x-r,y-r,2.0*r,2.0*r],r,edge) { return false }
   if r<=1.0 { return true }
   rounded([x-r+1.0,y-r+1.0,2.0*r-2.0,2.0*r-2.0],r-1.0,color)
}

fn grid(list rect,int columns,int rows,any color,int major_every=4,any major_color=nil) bool {
   "Draw subdivisions inside rect. Major marks are every N divisions."
   def list r=snap_rect(rect)
   if r.len!=4 || columns<0 || rows<0 || columns>16384 || rows>16384 { return false }
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   if w<1.0 || h<1.0 { return true }
   def int minor=_packed_graph_ink(color),major=is_nil(major_color) ? minor : _packed_graph_ink(major_color)
   def int every=major_every>0 ? major_every : 1
   ;; Multiple logical divisions may round onto the same physical pixel.
   ;; Resolve duplicate coordinates before submitting, preferring major ink.
   mut int prior=-1,ink=minor
   for i in range(1,columns) {
      def int at=round(w*float(i)/float(columns))
      if at<=0 || at>=int(w) { continue }
      if at!=prior {
         if prior>=0 && !gui.paint_rect(x+float(prior),y,1.0,h,ink) { return false }
         prior=at ink=minor
      }
      if i%every==0 { ink=major }
   }
   if prior>=0 && !gui.paint_rect(x+float(prior),y,1.0,h,ink) { return false }
   prior=-1 ink=minor
   for i in range(1,rows) {
      def int at=round(h*float(i)/float(rows))
      if at<=0 || at>=int(h) { continue }
      if at!=prior {
         if prior>=0 && !gui.paint_rect(x,y+float(prior),w,1.0,ink) { return false }
         prior=at ink=minor
      }
      if i%every==0 { ink=major }
   }
   if prior>=0 && !gui.paint_rect(x,y+float(prior),w,1.0,ink) { return false }
   true
}

fn _clean(list points) list {
   mut list out=[]
   for p in points {
      if !is_list(p) || !_point(p) { return [] }
      def f64 x=float(p[0]),y=float(p[1])
      if out.len>0 {
         def list prior=out[out.len-1]
         if abs(x-float(prior[0]))+abs(y-float(prior[1]))<0.0001 { continue }
      }
      out=out.append([x,y])
   }
   out
}

fn _axis(list a,list b,f64 width,int ink) bool {
   ;; Pixel-aligned one-pixel sample bars and guide marks use the cheaper
   ;; packed rect batch. Thick / diagonal strokes use the AA path below.
   def f64 x1=float(a[0]),y1=float(a[1]),x2=float(b[0]),y2=float(b[1])
   if abs(x1-x2)<0.0001 {
      def f64 y=float(round(min(y1,y2))),end=float(round(max(y1,y2)))
      return gui.paint_rect(float(floor(x1)),y,1.0,max(1.0,end-y),ink)
   }
   if abs(y1-y2)<0.0001 {
      def f64 x=float(round(min(x1,x2))),end=float(round(max(x1,x2)))
      return gui.paint_rect(x,float(floor(y1)),max(1.0,end-x),1.0,ink)
   }
   false
}

fn _straight(list a,list b) bool {
   abs(float(a[0])-float(b[0]))<0.0001 || abs(float(a[1])-float(b[1]))<0.0001
}

fn _stroke_clean(list points,int ink,f64 width) bool {
   if points.len==0 { return true }
   if points.len==1 {
      def list p=points[0]
      return handle(float(p[0]),float(p[1]),width*0.5,ink)
   }
   if points.len==2 && width<=1.0 && _straight(points[0],points[1]) { return _axis(points[0],points[1],width,ink) }
   ;; Opaque connected strokes use the actual Vulkan SDF capsule stream.
   ;; Translucent connected paths use the shared AA mesh to avoid
   ;; accumulating alpha at adjacent capsule caps.
   if gfx.get_active_backend()==gfx.BACKEND_VK && (points.len==2 || ((ink>>24)&255)==255) {
      mut list lines=[]
      for i in range(1,points.len) {
         def list a=points[i-1],b=points[i]
         lines=lines.append([float(a[0]),float(a[1]),float(b[0]),float(b[1]),ink,width])
      }
      return gui.paint_lines(lines)
   }
   _mesh_path(points,width,ink)
}

fn stroke(list points,any color,f64 width=2.0) bool {
   "Draw a connected path with round caps, in framebuffer pixels."
   if !_valid(width) || width<=0.0 || width>4096.0 { return false }
   if points.len==0 { return true }
   def list clean=_clean(points)
   if clean.len==0 { return false }
   _stroke_clean(clean,_packed_graph_ink(color),max(1.0,width))
}

fn line(f64 x1,f64 y1,f64 x2,f64 y2,any color,f64 width=1.5) bool {
   stroke([[x1,y1],[x2,y2]],color,width)
}

fn segments(list lines,any color,f64 width=1.0) bool {
   "Draw independent [x1,y1,x2,y2] segments; 1px axis bars share the rect batch."
   if !_valid(width) || width<=0.0 || width>4096.0 { return false }
   for row in lines {
      if !is_list(row) || row.len!=4 { return false }
      for j in range(4) { if !_valid(float(row[j])) { return false } }
   }
   def int ink=_packed_graph_ink(color)
   def f64 thick=max(1.0,width)
   for row in lines {
      def list a=[float(row[0]),float(row[1])],b=[float(row[2]),float(row[3])]
      if thick<=1.0 && _straight(a,b) {
         if !_axis(a,b,thick,ink) { return false }
      } else {
         if !_stroke_clean(_clean([a,b]),ink,thick) { return false }
      }
   }
   true
}

fn _distance_sq(list a,list b,list p) f64 {
   def f64 dx=float(b[0])-float(a[0]),dy=float(b[1])-float(a[1])
   def f64 ux=float(p[0])-float(a[0]),uy=float(p[1])-float(a[1])
   def f64 len=dx*dx+dy*dy
   def f64 t=len>0.000001 ? max(0.0,min(1.0,(ux*dx+uy*dy)/len)) : 0.0
   def f64 x=ux-t*dx,y=uy-t*dy
   x*x+y*y
}

fn _mid(list a,list b) list {
   [(float(a[0])+float(b[0]))*0.5,(float(a[1])+float(b[1]))*0.5]
}

fn _flatten(list out,list a,list b,list c,list d,int depth) list {
   ;; Physical-pixel tolerance, including curves whose control points
   ;; project outside the endpoint segment. Recursion is strictly bounded.
   if depth>=9 || (_distance_sq(a,d,b)<=0.1225 && _distance_sq(a,d,c)<=0.1225) { return out.append(d) }
   def list ab=_mid(a,b),bc=_mid(b,c),cd=_mid(c,d)
   def list abc=_mid(ab,bc),bcd=_mid(bc,cd),m=_mid(abc,bcd)
   def list left=_flatten(out,a,ab,abc,m,depth+1)
   _flatten(left,m,bcd,cd,d,depth+1)
}

fn curve_points(f64 x1,f64 y1,f64 c1x,f64 c1y,f64 c2x,f64 c2y,f64 x2,f64 y2) list {
   "Adaptive cubic Bezier points, including exact endpoints (max 513)."
   def list a=[x1,y1],b=[c1x,c1y],c=[c2x,c2y],d=[x2,y2]
   if !_point(a) || !_point(b) || !_point(c) || !_point(d) { return [] }
   _flatten([a],a,b,c,d,0)
}

fn curve(f64 x1,f64 y1,f64 c1x,f64 c1y,f64 c2x,f64 c2y,f64 x2,f64 y2,any color,f64 width=2.0) bool {
   def list points=curve_points(x1,y1,c1x,c1y,c2x,c2y,x2,y2)
   points.len>0 && stroke(points,color,width)
}
