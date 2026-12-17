;; A conservative CPU depth pyramid for meshlet cuts. The caller supplies
;; depth and the matching column-major world-to-clip transform for this pass.
module core.os.ui.render.framework.hiz(create,release,build,build_view,occluded)
use core
use core.math (max,min)
use core.tbuf (i64buf_load,i64buf_store,f64buf_load,f64buf_store,f32buf_load,f32buf_store)

fn create(int w,int h) ptr {
   if w<=0 || h<=0 || w>16384 || h>16384 { return 0 }
   mut x,y=w,h
   mut cells=0
   while true {
      cells+=x*y
      if x==1 && y==1 { break }
      x=(x+1)>>1 y=(y+1)>>1
   }
   def z=malloc(160+4*cells)
   if z { i64buf_store(z,0,w) i64buf_store(z,1,h) i64buf_store(z,2,0) }
   z
}

fn release(ptr z) { if z { free(z) } }

fn build(ptr z,ptr depth,int count,list vp,bool reversed=false,bool gl=false) bool {
   "Input is tightly packed f32 in [0,1]. Row zero maps to NDC y=-1. Invalid samples are holes."
   if !z { return false }
   i64buf_store(z,2,0)
   mut w,h=i64buf_load(z,0),i64buf_load(z,1)
   if !depth || count!=w*h || (vp.len!=16 && vp.len!=18) { return false }
   mut i=0
   while i<16 {
      def v=float(vp[vp.len-16+i])
      if !(v>= -1e30 && v<=1e30) { return false }
      f64buf_store(z,4+i,v)
      i+=1
   }
   i64buf_store(z,3,gl ? 1 : 0)
   _reduce(z,depth,count,reversed)
}

fn build_view(ptr z,ptr depth,int count,ptr vp,bool flip_y=false) bool {
   "Build from the exact GPU f32 view projection. Negative-height Vulkan
   viewports reverse the Y row, so the depth buffer needs no row copy."
   if !z { return false }
   i64buf_store(z,2,0)
   if !depth || !vp || count!=i64buf_load(z,0)*i64buf_load(z,1) { return false }
   mut i=0
   while i<16 {
      def v=float(f32buf_load(vp,i))
      if !(v>= -1e30 && v<=1e30) { return false }
      f64buf_store(z,4+i,flip_y && (i&3)==1 ? -v : v)
      i+=1
   }
   i64buf_store(z,3,0)
   _reduce(z,depth,count,false)
}

fn _reduce(ptr z,ptr depth,int count,bool reversed) bool {
   mut w,h=i64buf_load(z,0),i64buf_load(z,1)
   mut i=0
   while i<count {
      def d=float(f32buf_load(depth,i))
      f32buf_store(z,40+i,d>=0.0 && d<=1.0 ? (reversed ? 1.0-d : d) : 1.0)
      i+=1
   }
   mut base=40
   while w>1 || h>1 {
      def next=base+w*h
      def stride=(w+1)>>1
      mut y=0
      while y<h {
         mut x=0
         while x<w {
            def a=base+x+y*w
            mut far=float(f32buf_load(z,a))
            if x+1<w { far=max(far,float(f32buf_load(z,a+1))) }
            if y+1<h {
               far=max(far,float(f32buf_load(z,a+w)))
               if x+1<w { far=max(far,float(f32buf_load(z,a+w+1))) }
            }
            f32buf_store(z,next+(y>>1)*stride+(x>>1),far)
            x+=2
         }
         y+=2
      }
      base=next w=stride h=(h+1)>>1
   }
   i64buf_store(z,2,reversed ? 2 : 1)
   true
}

fn occluded(ptr z,f64 x,f64 y,f64 pz,f64 radius) bool {
   if !z || i64buf_load(z,2)==0 || radius<0.0 { return false }
   mut u,v,s,t,d=1.0,1.0,-1.0,-1.0,1.0
   mut i=0
   while i<8 {
      def a=x+((i&1)==0 ? -radius : radius)
      def b=y+((i&2)==0 ? -radius : radius)
      def c=pz+((i&4)==0 ? -radius : radius)
      def k=a*f64buf_load(z,7)+b*f64buf_load(z,11)+c*f64buf_load(z,15)+f64buf_load(z,19)
      if !(k>1e-7) { return false }
      def xx=(a*f64buf_load(z,4)+b*f64buf_load(z,8)+c*f64buf_load(z,12)+f64buf_load(z,16))/k
      def yy=(a*f64buf_load(z,5)+b*f64buf_load(z,9)+c*f64buf_load(z,13)+f64buf_load(z,17))/k
      def clip=(a*f64buf_load(z,6)+b*f64buf_load(z,10)+c*f64buf_load(z,14)+f64buf_load(z,18))/k
      def zz=i64buf_load(z,3)==1 ? clip*0.5+0.5 : clip
      if !(zz>=0.0 && zz<=1.0 && xx>= -1.0 && xx<=1.0 && yy>= -1.0 && yy<=1.0) { return false }
      u=min(u,xx) v=min(v,yy) s=max(s,xx) t=max(t,yy)
      d=min(d,i64buf_load(z,2)==2 ? 1.0-zz : zz)
      i+=1
   }
   mut w,h=i64buf_load(z,0),i64buf_load(z,1)
   mut left=int((u+1.0)*0.5*float(w))
   mut top=int((v+1.0)*0.5*float(h))
   mut right=int((s+1.0)*0.5*float(w))
   mut bottom=int((t+1.0)*0.5*float(h))
   if right>=w || bottom>=h { return false }
   mut base=40
   while right-left>1 || bottom-top>1 {
      base+=w*h
      w=(w+1)>>1 h=(h+1)>>1
      top=top>>1 bottom=bottom>>1 left=left>>1 right=right>>1
   }
   while top<=bottom {
      mut col=left
      while col<=right {
         if float(f32buf_load(z,base+top*w+col))+0.00001>=d { return false }
         col+=1
      }
      top+=1
   }
   true
}
