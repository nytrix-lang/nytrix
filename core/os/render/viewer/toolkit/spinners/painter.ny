;; GUI replay for the native ImSpinner command model. The geometry is
;; generated in logical pixels; only this module maps it to framebuffer
;; coordinates. All submissions use the GUI's ordered, retained-safe batch.
module core.os.render.viewer.toolkit.spinners.painter(paint)
use core
use core.math (sin,cos,sqrt,ceil,floor,abs,min,max,clamp)
use core.os.render as gfx
use core.os.render.viewer.toolkit.gui as gui

def f64 PI=3.141592653589793
def f64 TAU=6.283185307179586
;; queue_color_triangles allows at most 8192 vertices. Keep complete tris.
def int MESH_LIMIT=8190*3

fn _finite(f64 x) bool { x>= -10000000.0 && x<=10000000.0 }

fn _valid_rect(list r) bool {
   if r.len!=4 { return false }
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   _finite(x) && _finite(y) && _finite(w) && _finite(h) && _finite(x+w) && _finite(y+h)
}

fn _nonempty(list r) bool { float(r[2])>0.0 && float(r[3])>0.0 }

fn _hard_rect(list r) list {
   ;; Integer inward edges make this a hard cell clip on every backend.
   ;; Only the scissor is quantized: the actual geometry is never snapped.
   def f64 x=float(ceil(float(r[0]))),y=float(ceil(float(r[1])))
   def f64 right=float(floor(float(r[0])+max(0.0,float(r[2]))))
   def f64 bottom=float(floor(float(r[1])+max(0.0,float(r[3]))))
   [x,y,max(0.0,right-x),max(0.0,bottom-y)]
}

fn _intersection(list a,list b) list {
   def f64 x=max(float(a[0]),float(b[0])),y=max(float(a[1]),float(b[1]))
   def f64 right=min(float(a[0])+float(a[2]),float(b[0])+float(b[2]))
   def f64 bottom=min(float(a[1])+float(a[3]),float(b[1])+float(b[3]))
   [x,y,max(0.0,right-x),max(0.0,bottom-y)]
}

fn _visible(list clip,f64 x1,f64 y1,f64 x2,f64 y2) bool {
   x2>float(clip[0]) && y2>float(clip[1]) &&
      x1<float(clip[0])+float(clip[2]) && y1<float(clip[1])+float(clip[3])
}

fn _flush(dict batch) bool {
   def list v=batch["mesh"]
   batch["mesh"]=[]
   batch["sdf_run"]=false
   if v.len==0 { return true }
   gui.paint_triangles(v)
}

fn _queue(dict batch,list v) bool {
   if v.len==0 { return true }
   batch["sdf_run"]=false
   def list pending=batch["mesh"]
   if v.len<=MESH_LIMIT && pending.len+v.len<=MESH_LIMIT {
      if pending.len==0 { batch["mesh"]=v return true }
      mut list out=pending
      for item in v { out=out.append(item) }
      batch["mesh"]=out
      return true
   }
   if !_flush(batch) { return false }
   mut int first=0
   while v.len-first>MESH_LIMIT {
      if !gui.paint_triangles(slice(v,first,first+MESH_LIMIT)) { return false }
      first+=MESH_LIMIT
   }
   batch["mesh"]=first==0 ? v : slice(v,first,v.len)
   true
}

fn _sdf(dict batch,f64 x,f64 y,f64 w,f64 h,f64 radius,int color) bool {
   ;; Flex's existing unsnapped rounded packet supports overlays too.
   ;; Drain preceding triangles/text once per SDF run; consecutive dots
   ;; share the packed rounded-quad batch. Tiny shapes use coverage meshes
   ;; because the analytic shader's quad ends at the nominal boundary.
   if !bool(batch["sdf_run"]) {
      if !_flush(batch) { return false }
      gui._flush_text_runs()
      batch["sdf_run"]=true
   }
   bool(gui._draw_flex_rounded_values(x,y,w,h,radius,0.0,color))
}

fn _vertex(list v,list p,int ink) list {
   v.append(float(p[0])).append(float(p[1])).append(ink)
}

fn _tri(list v,list a,list b,list c,int ca,int cb,int cc) list {
   mut list out=_vertex(v,a,ca)
   out=_vertex(out,b,cb)
   _vertex(out,c,cc)
}

fn _quad(list v,list a,list b,list c,list d,int ca,int cb,int cc,int cd) list {
   def list out=_tri(v,a,b,c,ca,cb,cc)
   _tri(out,a,c,d,ca,cc,cd)
}

fn _alpha(int ink,f64 coverage) int {
   (ink&0xffffff)|(int(float((ink>>24)&255)*clamp(coverage,0.0,1.0)+0.5)<<24)
}

fn _offset(list p,list n,f64 distance) list {
   [float(p[0])+float(n[0])*distance,float(p[1])+float(n[1])*distance]
}

fn _polar(f64 x,f64 y,f64 r,f64 a) list {
   [x+cos(a)*r,y+sin(a)*r]
}

fn _distance(list a,list b) f64 {
   def f64 dx=float(a[0])-float(b[0]),dy=float(a[1])-float(b[1])
   sqrt(dx*dx+dy*dy)
}

fn _normal(list a,list b) list {
   def f64 dx=float(b[0])-float(a[0]),dy=float(b[1])-float(a[1])
   def f64 len=sqrt(dx*dx+dy*dy)
   len>0.000001 ? [-dy/len,dx/len] : [0.0,1.0]
}

fn _join(list a,list b,f64 limit=3.0) list {
   def f64 ax=float(a[0]),ay=float(a[1]),bx=float(b[0]),by=float(b[1])
   def f64 dot=ax*bx+ay*by
   if dot< -0.999 { return b }
   def f64 x=(ax+bx)/(1.0+dot),y=(ay+by)/(1.0+dot)
   def f64 len=sqrt(x*x+y*y)
   len>limit ? [x*limit/len,y*limit/len] : [x,y]
}

fn _clean(list points,bool closed) list {
   mut list out=[]
   for raw in points {
      if !is_list(raw) || raw.len<2 { return [] }
      def f64 x=float(raw[0]),y=float(raw[1])
      if !_finite(x) || !_finite(y) { return [] }
      if out.len>0 {
         def list p=out[out.len-1]
         if abs(float(p[0])-x)+abs(float(p[1])-y)<0.00001 { continue }
      }
      out=out.append([x,y])
   }
   if closed && out.len>1 && _distance(out[0],out[out.len-1])<0.00001 {
      out=slice(out,0,out.len-1)
   }
   out
}

fn _points_visible(list clip,list points,f64 margin) bool {
   if points.len==0 { return false }
   def list p=points[0]
   mut f64 l=float(p[0]),t=float(p[1]),r=l,b=t
   for raw in points {
      def f64 x=float(raw[0]),y=float(raw[1])
      l=min(l,x) t=min(t,y) r=max(r,x) b=max(b,y)
   }
   _visible(clip,l-margin,t-margin,r+margin,b+margin)
}

fn _steps(f64 radius,f64 sweep,int low=2) int {
   ;; Chord error <= roughly 0.15 physical pixel before the hard cap.
   int(clamp(float(ceil(abs(sweep)*sqrt(max(1.0,radius)/1.2))),float(low),256.0))
}

fn _arc_points(f64 x,f64 y,f64 r,f64 a,f64 sweep,int n,bool closed) list {
   mut list pts=[]
   for i in range(closed ? n : n+1) {
      pts=pts.append(_polar(x,y,r,a+sweep*float(i)/float(n)))
   }
   pts
}

fn _disk_mesh(f64 x,f64 y,f64 r,int ink) list {
   ;; One shared center fan, and a centered one-pixel coverage fringe.
   ;; For a subpixel disk retain a one-pixel support and conserve its
   ;; approximate integrated area instead of inflating it into a 1px dot.
   def f64 inside=max(0.0,r-0.5),outside=max(1.0,r+0.5)
   def f64 coverage=min(1.0,3.0*r*r/(inside*inside+inside*outside+outside*outside))
   def int solid=_alpha(ink,coverage),clear=ink&0xffffff
   def int n=_steps(outside,TAU,12)
   def list center=[x,y]
   mut list a=_polar(x,y,inside,0.0),b=_polar(x,y,outside,0.0),v=[]
   for i in range(1,n+1) {
      def f64 angle=TAU*float(i)/float(n)
      def list q=_polar(x,y,inside,angle),e=_polar(x,y,outside,angle)
      if inside>0.0 { v=_tri(v,center,a,q,solid,solid,solid) }
      v=_quad(v,a,b,e,q,solid,clear,clear,solid)
      a=q b=e
   }
   v
}

fn _dot(dict batch,list clip,f64 x,f64 y,f64 r,int ink) bool {
   if !_finite(x) || !_finite(y) || !_finite(r) { return false }
   if r<=0.0 || ((ink>>24)&255)==0 || !_visible(clip,x-r-1.0,y-r-1.0,x+r+1.0,y+r+1.0) { return true }
   if bool(batch["vk"]) && r>=3.0 {
      return _sdf(batch,x-r,y-r,r*2.0,r*2.0,r,ink)
   }
   _queue(batch,_disk_mesh(x,y,r,ink))
}

fn _area(list pts) f64 {
   ;; Relative origin reduces cancellation for a small shape far from zero.
   def list anchor=pts[0]
   def f64 x=float(anchor[0]),y=float(anchor[1])
   mut f64 total=0.0
   for i in range(1,pts.len-1) {
      def list a=pts[i],b=pts[i+1]
      total+=(float(a[0])-x)*(float(b[1])-y)-(float(a[1])-y)*(float(b[0])-x)
   }
   total*0.5
}

fn _fill_mesh(list pts,int ink,bool sector=false) list {
   ;; Fill is convex except for sectors over 180 degrees, which remain
   ;; star-shaped about their first (apex) vertex. The boundary gets one
   ;; joined AA fringe, never a set of independently blended triangles.
   def int n=pts.len
   if n<3 { return [] }
   def f64 area=_area(pts)
   if abs(area)<0.00000001 { return [] }
   def f64 sign=area>0.0 ? 1.0 : -1.0
   mut f64 cx=0.0,cy=0.0
   for p in pts { cx+=float(p[0]) cy+=float(p[1]) }
   cx/=float(n) cy/=float(n)
   mut f64 inset=0.5
   ;; The average point lies inside a convex polygon. Limit inset to its
   ;; nearest edge for very thin shapes; avoid a reversed inner contour.
   if !sector {
      for i in range(n) {
         def list a=pts[i],b=pts[(i+1)%n],normal=_normal(a,b)
         def f64 dist=((cx-float(a[0]))*float(normal[0])+(cy-float(a[1]))*float(normal[1]))*sign
         inset=min(inset,max(0.0,dist*0.85))
      }
   }
   mut list inner=[],outer=[]
   for i in range(n) {
      def list p=pts[i],prior=pts[(i+n-1)%n],next=pts[(i+1)%n]
      def list j=_join(_normal(prior,p),_normal(p,next))
      inner=inner.append(_offset(p,j,sign*inset))
      outer=outer.append(_offset(p,j,-sign*0.5))
   }
   def f64 ai=abs(_area(inner)),ao=abs(_area(outer))
   def int solid=_alpha(ink,min(1.0,abs(area)/max(0.00000001,(ai+ao)*0.5))),clear=ink&0xffffff
   mut list v=[]
   for i in range(1,n-1) { v=_tri(v,inner[0],inner[i],inner[i+1],solid,solid,solid) }
   for i in range(n) {
      def int j=(i+1)%n
      v=_quad(v,inner[i],outer[i],outer[j],inner[j],solid,clear,clear,solid)
   }
   v
}

fn _fill(dict batch,list clip,list points,int ink,bool sector=false) bool {
   def list pts=_clean(points,true)
   if pts.len<3 { return true }
   if !_points_visible(clip,pts,2.0) || ((ink>>24)&255)==0 { return true }
   _queue(batch,_fill_mesh(pts,ink,sector))
}

fn _rounded_points(f64 x,f64 y,f64 w,f64 h,f64 radius) list {
   def f64 r=clamp(radius,0.0,min(w,h)*0.5)
   if r<0.00001 { return [[x,y],[x+w,y],[x+w,y+h],[x,y+h]] }
   def list centers=[[x+w-r,y+r],[x+w-r,y+h-r],[x+r,y+h-r],[x+r,y+r]]
   def int n=_steps(r,PI*0.5,3)
   mut list pts=[]
   for j in range(4) {
      def list p=centers[j]
      for i in range(n+1) {
         def f64 a=(float(j)-1.0)*PI*0.5+PI*0.5*float(i)/float(n)
         pts=pts.append(_polar(float(p[0]),float(p[1]),r,a))
      }
   }
   pts
}

fn _rect_fill(dict batch,list clip,f64 x,f64 y,f64 w,f64 h,f64 radius,int ink) bool {
   if !_finite(x) || !_finite(y) || !_finite(w) || !_finite(h) || !_finite(radius) { return false }
   if w<=0.0 || h<=0.0 || !_visible(clip,x-1.0,y-1.0,x+w+1.0,y+h+1.0) { return true }
   def f64 r=clamp(radius,0.0,min(w,h)*0.5)
   ;; Integer-aligned flat fills already have exact pixel coverage; keep
   ;; them on the cheaper native packed-rectangle path.
   if !bool(batch["overlay"]) && r==0.0 && x==float(floor(x)) && y==float(floor(y)) &&
      w==float(floor(w)) && h==float(floor(h)) { return _sdf(batch,x,y,w,h,0.0,ink) }
   if bool(batch["vk"]) && r>=1.5 && min(w,h)>=6.0 { return _sdf(batch,x,y,w,h,r,ink) }
   _fill(batch,clip,_rounded_points(x,y,w,h,r),ink)
}

fn _cap(list v,list p,list normal,f64 direction,f64 inside,f64 outside,int solid,int clear) list {
   ;; A half disk touches the strip's endpoint cross-section exactly.
   ;; The cap does not cover the adjacent segment a second time.
   def f64 nx=float(normal[0]),ny=float(normal[1])
   def f64 tx=ny*direction,ty=-nx*direction
   def int n=_steps(outside,PI,6)
   mut list a=_offset(p,normal,inside),b=_offset(p,normal,outside),out=v
   for i in range(1,n+1) {
      def f64 a0=PI*float(i)/float(n)
      def list d=[nx*cos(a0)+tx*sin(a0),ny*cos(a0)+ty*sin(a0)]
      def list q=_offset(p,d,inside),e=_offset(p,d,outside)
      if inside>0.0 { out=_tri(out,p,a,q,solid,solid,solid) }
      out=_quad(out,a,b,e,q,solid,clear,clear,solid)
      a=q b=e
   }
   out
}

fn _stroke_normals(list pts,bool closed) list {
   def int n=pts.len
   mut list normals=[]
   for i in range(n) {
      def list p=pts[i]
      if !closed && i==0 { normals=normals.append(_normal(p,pts[1])) }
      elif !closed && i==n-1 { normals=normals.append(_normal(pts[n-2],p)) }
      else { normals=normals.append(_join(_normal(pts[(i+n-1)%n],p),_normal(p,pts[(i+1)%n]),2.0)) }
   }
   normals
}

fn _stroke_band(list v,list p,list q,list a,list b,f64 wa,f64 wb,int ink) list {
   def f64 ai=max(0.0,wa*0.5-0.5),ao=max(1.0,wa*0.5+0.5)
   def f64 bi=max(0.0,wb*0.5-0.5),bo=max(1.0,wb*0.5+0.5)
   def int ca=_alpha(ink,min(1.0,wa)),cb=_alpha(ink,min(1.0,wb)),clear=ink&0xffffff
   def list p1=_offset(p,a,ai),p2=_offset(p,a,-ai)
   def list p3=_offset(p,a,ao),p4=_offset(p,a,-ao)
   def list q1=_offset(q,b,bi),q2=_offset(q,b,-bi)
   def list q3=_offset(q,b,bo),q4=_offset(q,b,-bo)
   mut list out=v
   if ai>0.0 || bi>0.0 { out=_quad(out,p1,p2,q2,q1,ca,ca,cb,cb) }
   out=_quad(out,p3,p1,q1,q3,clear,ca,cb,clear)
   _quad(out,p2,p4,q4,q2,ca,clear,clear,cb)
}

fn _stroke_mesh(list pts,f64 width,int ink,bool closed) list {
   ;; Connected cross-sections form a continuous core and coverage fringe.
   ;; A closed path joins its seam rather than painting two overlapping caps.
   def int n=pts.len
   def f64 inside=max(0.0,width*0.5-0.5),outside=max(1.0,width*0.5+0.5)
   def int solid=_alpha(ink,min(1.0,width)),clear=ink&0xffffff
   def list normals=_stroke_normals(pts,closed)
   mut list v=[]
   if !closed { v=_cap(v,pts[0],normals[0],-1.0,inside,outside,solid,clear) }
   for i in range(closed ? n : n-1) {
      def int j=(i+1)%n
      v=_stroke_band(v,pts[i],pts[j],normals[i],normals[j],width,width,ink)
   }
   if !closed { v=_cap(v,pts[n-1],normals[n-1],1.0,inside,outside,solid,clear) }
   v
}

fn _profile_mesh(list pts,list widths,list colors,bool closed) list {
   ;; Consecutive upstream AddLine calls often describe one tapered or
   ;; colored curve. Share the join, rather than layering translucent
   ;; capsule ends. Each segment keeps its color and exact centerline;
   ;; adjacent widths meet at their average and retain the original width
   ;; at the segment midpoint.
   def int n=pts.len,count=widths.len
   def list normals=_stroke_normals(pts,closed)
   mut list v=[]
   if !closed {
      def f64 w=float(widths[0])
      def int ink=int(colors[0])
      v=_cap(v,pts[0],normals[0],-1.0,max(0.0,w*0.5-0.5),max(1.0,w*0.5+0.5),_alpha(ink,min(1.0,w)),ink&0xffffff)
   }
   for i in range(count) {
      def int j=(i+1)%n
      def f64 w=float(widths[i])
      def f64 wa=!closed && i==0 ? w : (w+float(widths[(i+count-1)%count]))*0.5
      def f64 wb=!closed && i==count-1 ? w : (w+float(widths[(i+1)%count]))*0.5
      def int ink=int(colors[i])
      def list p=pts[i],q=pts[j]
      if abs(wa-w)+abs(wb-w)<0.00001 {
         v=_stroke_band(v,p,q,normals[i],normals[j],w,w,ink)
      } else {
         def list mid=[(float(p[0])+float(q[0]))*0.5,(float(p[1])+float(q[1]))*0.5]
         def list edge=_normal(p,q)
         v=_stroke_band(v,p,mid,normals[i],edge,wa,w,ink)
         v=_stroke_band(v,mid,q,edge,normals[j],w,wb,ink)
      }
   }
   if !closed {
      def f64 w=float(widths[count-1])
      def int ink=int(colors[count-1])
      v=_cap(v,pts[n-1],normals[n-1],1.0,max(0.0,w*0.5-0.5),max(1.0,w*0.5+0.5),_alpha(ink,min(1.0,w)),ink&0xffffff)
   }
   v
}

fn _stroke(dict batch,list clip,list points,f64 width,int ink,bool closed=false) bool {
   if !_finite(width) { return false }
   if width<=0.0 || ((ink>>24)&255)==0 { return true }
   def list pts=_clean(points,closed)
   if pts.len==0 { return true }
   if !_points_visible(clip,pts,width+1.0) { return true }
   if pts.len==1 {
      def list p=pts[0]
      return _dot(batch,clip,float(p[0]),float(p[1]),width*0.5,ink)
   }
   _queue(batch,_stroke_mesh(pts,width,ink,closed && pts.len>=3))
}

fn _line_point(list cmd,int at,f64 cx,f64 cy,f64 scale) list {
   [cx+float(cmd[at])*scale,cy+float(cmd[at+1])*scale]
}

fn _line_run(dict batch,list clip,list commands,int start,f64 cx,f64 cy,f64 scale) int {
   ;; Return the next command index, or -1 on submission failure. Do not
   ;; join across other primitives, disjoint lines, degenerate lines or
   ;; U-turns: those remain independent in the authored draw order.
   def list first=commands[start]
   def list a=_line_point(first,1,cx,cy,scale),b=_line_point(first,3,cx,cy,scale)
   def f64 w=float(first[5])*scale
   def int ink=int(first[6])
   if !_finite(w) || w<=0.0 || !_finite(float(a[0])) || !_finite(float(a[1])) ||
      !_finite(float(b[0])) || !_finite(float(b[1])) { return -1 }
   if _distance(a,b)<0.00001 {
      return _dot(batch,clip,float(a[0]),float(a[1]),w*0.5,ink) ? start+1 : -1
   }
   mut list points=[a,b],widths=[w],colors=[ink]
   mut f64 max_width=w
   mut int at=start+1
   mut bool closed=false
   while at<commands.len && widths.len<1024 {
      def any raw=commands[at]
      if !is_list(raw) || raw.len!=7 || to_str(raw[0])!="line" { break }
      def list cmd=raw
      def list p=_line_point(cmd,1,cx,cy,scale),q=_line_point(cmd,3,cx,cy,scale)
      def f64 thick=float(cmd[5])*scale
      if !_finite(thick) || thick<=0.0 || !_finite(float(p[0])) || !_finite(float(p[1])) ||
         !_finite(float(q[0])) || !_finite(float(q[1])) { break }
      def list last=points[points.len-1],prior=points[points.len-2]
      if _distance(last,p)>0.00001 || _distance(last,q)<0.00001 { break }
      def list n0=_normal(prior,last),n1=_normal(last,q)
      if float(n0[0])*float(n1[0])+float(n0[1])*float(n1[1])< -0.95 { break }
      widths=widths.append(thick)
      colors=colors.append(int(cmd[6]))
      max_width=max(max_width,thick)
      at+=1
      if points.len>=3 && _distance(q,points[0])<0.00001 {
         closed=true
         break
      }
      points=points.append(q)
   }
   if !_points_visible(clip,points,max_width+1.0) { return at }
   if widths.len==1 {
      return _stroke(batch,clip,points,w,ink) ? at : -1
   }
   _queue(batch,_profile_mesh(points,widths,colors,closed)) ? at : -1
}

fn _ring_mesh(f64 x,f64 y,f64 r,f64 width,int ink) list {
   ;; Analytic radial cross-sections for full turns: no seam and no caps,
   ;; including rings so wide that their inner hole closes.
   def f64 r0=max(0.0,r-width*0.5),r1=r+width*0.5
   if r0<=0.00001 { return _disk_mesh(x,y,r1,ink) }
   def f64 left=max(0.0,r0-0.5),right=r1+0.5
   def f64 a=width<1.0 ? r : r0+0.5,b=width<1.0 ? r : r1-0.5
   def f64 lo=width<1.0 ? max(0.0,r-1.0) : left,hi=width<1.0 ? r+1.0 : right
   def int solid=_alpha(ink,min(1.0,width)),clear=ink&0xffffff
   def list radii=[lo,a,b,hi],colors=[clear,solid,solid,clear]
   def int n=_steps(hi,TAU,12)
   mut list v=[]
   for i in range(n) {
      def f64 from=TAU*float(i)/float(n),to=TAU*float(i+1)/float(n)
      for band in range(3) {
         def f64 rlo=float(radii[band]),rhi=float(radii[band+1])
         if rhi<=rlo { continue }
         def int c0=int(colors[band]),c1=int(colors[band+1])
         v=_quad(v,_polar(x,y,rlo,from),_polar(x,y,rhi,from),_polar(x,y,rhi,to),_polar(x,y,rlo,to),c0,c1,c1,c0)
      }
   }
   v
}

fn _arc(dict batch,list clip,f64 x,f64 y,f64 r,f64 start,f64 end,f64 width,int ink) bool {
   if !_finite(x) || !_finite(y) || !_finite(r) || !_finite(start) || !_finite(end) || !_finite(width) { return false }
   if r<=0.0 || width<=0.0 || ((ink>>24)&255)==0 { return true }
   def f64 margin=r+width*0.5+1.0
   if !_visible(clip,x-margin,y-margin,x+margin,y+margin) { return true }
   ;; The source command can explicitly sweep multiple turns. A completed
   ;; turn is one continuous ring; only intentional repeated turns blend.
   mut f64 sweep=clamp(end-start,-TAU*8.0,TAU*8.0)
   def f64 direction=sweep<0.0 ? -1.0 : 1.0
   while abs(sweep)>=TAU-0.000001 {
      if !_queue(batch,_ring_mesh(x,y,r,width,ink)) { return false }
      sweep-=direction*TAU
   }
   if abs(sweep)<0.000001 { return true }
   def int n=_steps(r+width*0.5,sweep)
   _stroke(batch,clip,_arc_points(x,y,r,start,sweep,n,false),width,ink)
}

fn _sector(dict batch,list clip,f64 x,f64 y,f64 r,f64 start,f64 end,int ink) bool {
   if !_finite(x) || !_finite(y) || !_finite(r) || !_finite(start) || !_finite(end) { return false }
   if r<=0.0 || !_visible(clip,x-r-1.0,y-r-1.0,x+r+1.0,y+r+1.0) { return true }
   def f64 sweep=clamp(end-start,-TAU,TAU)
   if abs(sweep)<0.000001 { return true }
   if abs(sweep)>=TAU-0.000001 { return _dot(batch,clip,x,y,r,ink) }
   mut list pts=[[x,y]]
   def int n=_steps(r,sweep)
   for p in _arc_points(x,y,r,start,sweep,n,false) { pts=pts.append(p) }
   _fill(batch,clip,pts,ink,abs(sweep)>PI)
}

fn _transform_points(list source,f64 cx,f64 cy,f64 scale) list {
   mut list out=[]
   if source.len>1024 { return out }
   for p in source {
      if !is_list(p) || p.len<2 { return [] }
      def f64 x=cx+float(p[0])*scale,y=cy+float(p[1])*scale
      if !_finite(x) || !_finite(y) { return [] }
      out=out.append([x,y])
   }
   out
}

fn _text(list cmd,f64 cx,f64 cy,f64 scale,int font) bool {
   def f64 x=cx+float(cmd[1])*scale,y=cy+float(cmd[2])*scale,size=float(cmd[4])*scale
   def f64 rotation=float(cmd[6]),sx=float(cmd[7]),sy=float(cmd[8])
   if !_finite(x) || !_finite(y) || !_finite(size) || !_finite(rotation) || !_finite(sx) || !_finite(sy) { return false }
   if size<=0.0 || sx==0.0 || sy==0.0 { return true }
   def list p=cmd[9],persp=cmd[10]
   def list pivot=p.len>=2 ? [cx+float(p[0])*scale,cy+float(p[1])*scale] : [x,y]
   if !_finite(float(pivot[0])) || !_finite(float(pivot[1])) { return false }
   mut list perspective=[]
   if persp.len>=4 {
      def f64 rz=float(persp[0]),ay=float(persp[1]),ax=float(persp[2]),distance=float(persp[3])*scale
      if !_finite(rz) || !_finite(ay) || !_finite(ax) || !_finite(distance) { return false }
      perspective=[rz,ay,ax,distance]
   }
   gui.paint_transformed_text(font,to_str(cmd[3]),x,y,size,int(cmd[5]),rotation,sx,sy,pivot,perspective)
}

fn _replay(dict batch,list clip,list cmd,f64 cx,f64 cy,f64 scale,int font) bool {
   def str kind=to_str(cmd[0])
   if kind=="dot" && cmd.len==5 {
      return _dot(batch,clip,cx+float(cmd[1])*scale,cy+float(cmd[2])*scale,float(cmd[3])*scale,int(cmd[4]))
   }
   if kind=="arc" && cmd.len==8 {
      return _arc(batch,clip,cx+float(cmd[1])*scale,cy+float(cmd[2])*scale,float(cmd[3])*scale,float(cmd[4]),float(cmd[5]),float(cmd[6])*scale,int(cmd[7]))
   }
   if kind=="sector" && cmd.len==7 {
      return _sector(batch,clip,cx+float(cmd[1])*scale,cy+float(cmd[2])*scale,float(cmd[3])*scale,float(cmd[4]),float(cmd[5]),int(cmd[6]))
   }
   if kind=="line" && cmd.len==7 {
      def list points=[[cx+float(cmd[1])*scale,cy+float(cmd[2])*scale],[cx+float(cmd[3])*scale,cy+float(cmd[4])*scale]]
      return _stroke(batch,clip,points,float(cmd[5])*scale,int(cmd[6]))
   }
   if (kind=="rect" && cmd.len==7) || (kind=="outline" && cmd.len==8) {
      def f64 x=cx+float(cmd[1])*scale,y=cy+float(cmd[2])*scale
      def f64 w=(float(cmd[3])-float(cmd[1]))*scale,h=(float(cmd[4])-float(cmd[2]))*scale
      if !_finite(x) || !_finite(y) || !_finite(w) || !_finite(h) { return false }
      if w<=0.0 || h<=0.0 { return true }
      if kind=="rect" { return _rect_fill(batch,clip,x,y,w,h,float(cmd[6])*scale,int(cmd[5])) }
      def f64 radius=float(cmd[7])*scale,width=float(cmd[5])*scale
      if !_finite(radius) || !_finite(width) { return false }
      if !_visible(clip,x-width-1.0,y-width-1.0,x+w+width+1.0,y+h+width+1.0) { return true }
      return _stroke(batch,clip,_rounded_points(x,y,w,h,radius),width,int(cmd[6]),true)
   }
   if (kind=="poly" && cmd.len==3) || (kind=="path" && cmd.len==5) {
      if !is_list(cmd[1]) { return false }
      def list points=_transform_points(cmd[1],cx,cy,scale)
      if points.len==0 { return false }
      if kind=="poly" { return _fill(batch,clip,points,int(cmd[2])) }
      return _stroke(batch,clip,points,float(cmd[2])*scale,int(cmd[3]),bool(cmd[4]))
   }
   if kind=="text" && cmd.len==11 {
      if !_flush(batch) { return false }
      gui._flush_text_runs()
      return _text(cmd,cx,cy,scale,font)
   }
   false
}

@effects(all)
fn paint(dict c,list bounds,int font=0) bool {
   "Replay ordered spinner commands inside a hard framebuffer cell. c.scale, when positive, overrides the uniform fit in physical px per logical px."
   if !gui.enabled() || !_valid_rect(bounds) { return false }
   def f64 w=float(bounds[2]),h=float(bounds[3]),radius=float(c.get("radius",0.0))
   if w<=0.0 || h<=0.0 || radius<=0.0 || !_finite(radius) { return false }
   def f64 cx=float(bounds[0])+w*0.5,cy=float(bounds[1])+h*0.5
   def f64 fitted=min(w,h)/(radius*2.0)
   def f64 override=float(c.get("scale",0.0))
   def f64 scale=override>0.0 ? override : fitted
   if !_finite(scale) || scale<=0.0 { return false }
   def list commands=c.get("commands",[])
   if commands.len>8192 { return false }
   def list base=_hard_rect(bounds)
   def list host=gui._current_clip()
   mut list clip=_valid_rect(host) ? _intersection(base,_hard_rect(host)) : base
   if !_nonempty(clip) { return true }
   gui.push_clip_rect(clip)
   mut list stack=[]
   ;; The flex-rounded overlay command currently loses the packed tint
   ;; during replay (confirmed by a magenta dot becoming white on Vulkan).
   ;; Use the same subpixel AA geometry as other backends in popups; it
   ;; preserves the exact ink and avoids the lossy flex overlay path.
   def bool overlay=gui._ov_depth>0
   def dict batch={"mesh":[],"sdf_run":false,"vk":gfx.get_active_backend()==gfx.BACKEND_VK && !overlay,"overlay":overlay}
   mut bool ok=true
   mut int at=0
   while at<commands.len {
      def any raw=commands[at]
      at+=1
      if !is_list(raw) || raw.len==0 { ok=false break }
      def list cmd=raw
      def str kind=to_str(cmd[0])
      if kind=="clip" {
         if cmd.len!=2 || !is_list(cmd[1]) || !_valid_rect(cmd[1]) || stack.len>=16 { ok=false break }
         if !_flush(batch) { ok=false break }
         def list q=cmd[1]
         def list next=[cx+float(q[0])*scale,cy+float(q[1])*scale,float(q[2])*scale,float(q[3])*scale]
         if !_valid_rect(next) { ok=false break }
         stack=stack.append(clip)
         clip=_intersection(clip,_hard_rect(next))
         if _nonempty(clip) { gui.push_clip_rect(clip) }
         continue
      }
      if kind=="unclip" {
         if stack.len==0 || cmd.len!=1 { ok=false break }
         if !_flush(batch) { ok=false break }
         if _nonempty(clip) { gui.pop_clip_rect() }
         clip=stack[stack.len-1]
         stack=slice(stack,0,stack.len-1)
         continue
      }
      ;; Empty nested rectangles deliberately suppress all primitives.
      if !_nonempty(clip) { continue }
      if kind=="line" && cmd.len==7 {
         def int next=_line_run(batch,clip,commands,at-1,cx,cy,scale)
         if next<0 { ok=false break }
         at=next
         continue
      }
      if !_replay(batch,clip,cmd,cx,cy,scale,font) { ok=false break }
   }
   if !_flush(batch) { ok=false }
   ;; Restore the caller's scissor even if the command list was truncated,
   ;; malformed, unbalanced or a batch failed. No renderer resources owned.
   while stack.len>0 {
      if _nonempty(clip) { gui.pop_clip_rect() }
      clip=stack[stack.len-1]
      stack=slice(stack,0,stack.len-1)
      ok=false
   }
   gui.pop_clip_rect()
   ok && !bool(c.get("truncated",false))
}
