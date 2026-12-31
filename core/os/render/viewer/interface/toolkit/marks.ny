;; Tiny, resolution-specific coverage masks for shared checked states.
;; A check is the union of two round-ended strokes, not overlapping pixel stamps.
module core.os.render.viewer.interface.toolkit.marks(check_spans)
use core
use core.math (min,max,clamp)

;; Only physical sizes 7..48 are possible at the GUI's .5..3 scale.
;; Bound the cache even when a caller supplies a size outside that range.
mut dict _checks = {}

fn _segment_sq(f64 x,f64 y,f64 ax,f64 ay,f64 bx,f64 by) f64 {
   def dx=bx-ax,dy=by-ay
   def t=clamp(((x-ax)*dx+(y-ay)*dy)/(dx*dx+dy*dy),0.0,1.0)
   def rx=x-ax-dx*t,ry=y-ay-dy*t
   rx*rx+ry*ry
}

fn _coverage(int x,int y,f64 ax,f64 ay,f64 bx,f64 by,f64 cx,f64 cy,f64 radius) int {
   ;; Pixels well inside/outside the stroke need no subpixel samples.
   def px=float(x)+0.5,py=float(y)+0.5
   def d=min(_segment_sq(px,py,ax,ay,bx,by),_segment_sq(px,py,bx,by,cx,cy))
   def outer=radius+0.707107
   if d>=outer*outer { return 0 }
   def inner=radius-0.707107
   if inner>0.0 && d<=inner*inner { return 255 }
   ;; Supersample only the edge. Take the union before compositing so the
   ;; bend never receives double ink. The resulting alpha is theme-neutral.
   def r2=radius*radius
   mut int hits=0
   for sy in range(4) {
      for sx in range(4) {
         def fx=float(x)+(float(sx)+0.5)*0.25
         def fy=float(y)+(float(sy)+0.5)*0.25
         if min(_segment_sq(fx,fy,ax,ay,bx,by),_segment_sq(fx,fy,bx,by,cx,cy))<=r2 { hits+=1 }
      }
   }
   int((hits*255+8)/16)
}

fn check_spans(int pixels,bool menu=false) list {
   "Cached flat [x,y,width,coverage] runs in physical pixels. No textures or theme colors."
   def int n=int(clamp(pixels,1,48))
   def int key=n*2+(menu ? 1 : 0)
   ;; Validate the value, not just membership: numeric dictionary membership
   ;; can report a hit for an empty slot after the table grows. A miss must
   ;; generate the mask rather than returning nil to the paint loop.
   def cached=_checks.get(key,nil)
   if is_list(cached) && cached.len>0 && cached.len%4==0 { return cached }
   def u=float(n)
   ;; Menu marks are open glyphs; box marks leave a clear inset at the border.
   def ax=u*(menu ? 0.19 : 0.25),ay=u*0.49
   def bx=u*(menu ? 0.40 : 0.44),by=u*(menu ? 0.70 : 0.68)
   def cx=u*(menu ? 0.81 : 0.76),cy=u*(menu ? 0.27 : 0.32)
   def radius=max(0.55,u*(menu ? 0.066 : 0.064))
   mut list spans=[]
   for y in range(n) {
      mut int start=0
      mut int prev=0
      for x in range(n+1) {
         mut int a=0
         if x<n { a=_coverage(x,y,ax,ay,bx,by,cx,cy,radius) }
         if a!=prev {
            if prev>0 {
               spans=spans.append(start).append(y).append(x-start).append(prev)
            }
            start=x
            prev=a
         }
      }
   }
   _checks[key]=spans
   spans
}
