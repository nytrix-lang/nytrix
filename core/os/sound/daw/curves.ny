;; Gain points are [time, level, incoming, outgoing]. Handles sit at one
;; third of the adjacent interval. Warp markers are [playback, source].
;; Both axes are normalized to the song or to the trimmed sample.
module core.os.sound.daw.curves(limit,words,valid,compile,evaluate,split,preview,shape,reverse_time,preset)
use core
use core.tbuf (i64buf_store,i64buf_load,f64buf_store,f64buf_load)

def int limit=16
def int words=1+6*(limit-1)

fn valid(any points,bool warp) bool {
   if !is_list(points) || points.len==1 || points.len>limit { return false }
   if points.len==0 { return true }
   mut x,y= -1.0, -1.0
   for point in points {
      if !is_list(point) || point.len!=(warp ? 2 : 4) { return false }
      for value in point {
         if (!is_int(value) && !is_float(value)) || !(float(value)>=0.0 && float(value)<=1.0) { return false }
      }
      if float(point[0])-x<0.000001 || (warp && float(point[1])-y<0.000001) { return false }
      x=float(point[0]) y=float(point[1])
   }
   float(points[0][0])==0.0 && x==1.0 && (!warp || (float(points[0][1])==0.0 && y==1.0))
}

;; Each segment stores its start, inverse duration and four polynomial
;; coefficients. Resolve all dynamic project data before publishing a plan.
fn compile(ptr buf,int base,list points,bool warp) bool {
   if !buf || base<0 || !valid(points,warp) { return false }
   i64buf_store(buf,base,0)
   if points.len==0 { return true }
   mut i=0
   while i+1<points.len {
      def a=points[i]
      def b=points[i+1]
      def x=float(a[0])
      def duration=float(b[0])-x
      if duration<0.000001 { return false }
      def start=float(a[1])
      def end=float(b[1])
      def pos=base+1+6*i
      f64buf_store(buf,pos,x)
      f64buf_store(buf,pos+1,1.0/duration)
      f64buf_store(buf,pos+2,start)
      if warp {
         f64buf_store(buf,pos+3,end-start)
         f64buf_store(buf,pos+4,0.0)
         f64buf_store(buf,pos+5,0.0)
      } else {
         def out=float(a[3])
         def incoming=float(b[2])
         f64buf_store(buf,pos+3,3.0*(out-start))
         f64buf_store(buf,pos+4,3.0*(start-2.0*out+incoming))
         f64buf_store(buf,pos+5,end-start+3.0*(out-incoming))
      }
      i+=1
   }
   i64buf_store(buf,base,i)
   true
}

;; Bounded binary search supports marker jumps and block-size independent
;; playback without mutable automation cursors in the render thread.
fn evaluate(ptr buf,int base,f64 x) f64 {
   mut lo=0
   mut hi=i64buf_load(buf,base)
   if hi<=0 || hi>=limit { return 1.0 }
   while hi-lo>1 {
      def mid=(lo+hi)>>1
      if x<f64buf_load(buf,base+1+6*mid) { hi=mid } else { lo=mid }
   }
   def a=base+1+6*lo
   def u=(x-f64buf_load(buf,a))*f64buf_load(buf,a+1)
   def t=u<0.0 ? 0.0 : (u>1.0 ? 1.0 : u)
   f64buf_load(buf,a+2)+t*(f64buf_load(buf,a+3)+t*(f64buf_load(buf,a+4)+t*f64buf_load(buf,a+5)))
}

;; Split at the midpoint by de Casteljau subdivision so adding an edit
;; point does not change the sound. Leave the old points intact for undo.
fn split(list points,int index,bool warp) list {
   if !valid(points,warp) || points.len>=limit || index<0 || index+1>=points.len { return points }
   def a=points[index]
   def b=points[index+1]
   if float(b[0])-float(a[0])<0.000002 || (warp && float(b[1])-float(a[1])<0.000002) { return points }
   def x=(float(a[0])+float(b[0]))*0.5
   def y=float(a[1])
   def end=float(b[1])
   mut result=[]
   for i in range(points.len) {
      if i==index {
         if warp {
            result=result.append(a).append([x,(y+end)*0.5]).append(b)
         } else {
            def left=(y+float(a[3]))*0.5
            def middle=(float(a[3])+float(b[2]))*0.5
            def right=(float(b[2])+end)*0.5
            def u=(left+middle)*0.5
            def v=(middle+right)*0.5
            result=result.append([a[0],y,a[2],left]).append([x,(u+v)*0.5,u,v]).append([b[0],end,right,b[3]])
         }
      } elif i!=index+1 { result=result.append(points[i]) }
   }
   result
}

fn shape(list points,bool smooth) list {
   "Rebuild handles without moving knots. Harmonic means flatten peaks and preserve monotonic segments."
   if !valid(points,false) || points.len<2 { return points }
   mut list out=[]
   for i in range(points.len) {
      def a=points[i],b=points[i>0 ? i-1 : i],c=points[i+1<points.len ? i+1 : i]
      def f64 y=float(a[1]),left=float(a[0])-float(b[0]),right=float(c[0])-float(a[0])
      mut f64 u=left>0.0 ? (y-float(b[1]))/left : 0.0
      mut f64 v=right>0.0 ? (float(c[1])-y)/right : 0.0
      if smooth && left>0.0 && right>0.0 {
         u=u*v>0.0 ? 2.0*u*v/(u+v) : 0.0
         v=u
      }
      out=out.append([a[0],y,y-u*left/3.0,y+v*right/3.0])
   }
   out
}

fn preview(list points,bool warp) list {
   "Sample the same polynomial as the audio thread, in plot coordinates."
   def p=malloc(words*8)
   if !p { return [] }
   mut values=[]
   if compile(p,0,points,warp) {
      for i in range(97) { values=values.append(2.0*evaluate(p,0,float(i)/96.0)-1.0) }
   }
   free(p)
   values
}

fn reverse_time(list points,bool warp=false) list {
   "Mirror knots and swap handle roles. Reverse both axes for a monotone warp."
   if !valid(points,warp) { return points }
   mut list out=[]
   for i in range(points.len) {
      def row=points[points.len-1-i]
      def f64 x=1.0-float(row[0])
      out=out.append(warp ? [x,1.0-float(row[1])] : [x,row[1],row[3],row[2]])
   }
   valid(out,warp) ? out : points
}

fn preset(bool swell) list {
   "A gentle swell or a plucked envelope with a short attack."
   def f64 at=swell ? 0.62 : 0.016
   [[0.0,0.0,0.0,0.0],[at,1.0,1.0,swell ? 1.0 : 0.28],[1.0,0.0,0.0,0.0]]
}
