;; A conservative CPU depth pyramid for meshlet cuts. The caller supplies
;; depth and the matching column-major world-to-clip transform for this pass.
module core.os.render.viewer.graphics.visibility.hiz(create,release,build,build_view,occluded,occluded_box,occluded_local_box,sample_free_local_box,set_active_revision,active_revision,set_previous_revision,previous_revision,certify_group,validate_group,group_revision,begin_group,end_group,draw_revision,previous_draw_revision)
use core
use core.math (max,min,ceil,floor)
use core.tbuf (i64buf_load,i64buf_store,f64buf_load,f64buf_store,f32buf_load,f32buf_store)
use core.os.render.viewer.base.diagnostics.dump as profile

;; A view-depth prepass publishes its approved snapshot only after the
;; occluders have been drawn. The prepass itself must never consume the old
;; pyramid or it could erase the geometry that makes culling conservative.
mut int _active_revision=0
mut int _previous_revision=0
mut int _group_revision=1073741824
mut list _group_signature=[]
mut bool _group_drawing=false

fn set_active_revision(int revision) { _active_revision=revision>0 ? revision : 0 }

fn active_revision() int { _active_revision }

fn set_previous_revision(int revision) { _previous_revision=revision>0 ? revision : 0 }

fn previous_revision() int { _previous_revision }

fn group_revision() int { _group_signature.len>0 ? _group_revision : 0 }

fn draw_revision() int {
   _active_revision==_group_revision && !_group_drawing ? 0 : _active_revision
}

fn previous_draw_revision() int { _group_drawing ? _previous_revision : 0 }

fn begin_group(list signature) bool {
   _group_drawing=validate_group(signature)
   _group_drawing
}

fn end_group() { _group_drawing=false }

fn _same_signature(list signature) bool {
   if signature.len==0 || signature.len!=_group_signature.len { return false }
   for i in range(signature.len) {
      if signature[i]!=_group_signature[i] { return false }
   }
   true
}

fn certify_group(list signature) int {
   ;; Keep scalar copies, not aliases to mutable scene/material/model lists.
   if !_same_signature(signature) {
      _group_revision+=1
      ;; The caller can reuse and mutate its list after certification. Keep
      ;; an independent snapshot so altered occluders cannot validate against
      ;; the same changed storage and consume stale depth.
      _group_signature=clone(signature)
   }
   if profile.env_truthy_cached("NYTRIX_VK_HIZ_TRACE") {
      print("HZB-CERTIFY",signature.len,_group_signature.len,_group_revision)
   }
   group_revision()
}

fn validate_group(list signature) bool {
   def int revision=group_revision()
   if revision<=0 || (_active_revision!=revision && _previous_revision!=revision) { return false }
   if _same_signature(signature) { return true }
   if profile.env_truthy_cached("NYTRIX_VK_HIZ_TRACE") {
      print("HZB-SIGNATURE-MISMATCH",signature.len,_group_signature.len)
      for i in range(min(signature.len,_group_signature.len)) {
         if signature[i]!=_group_signature[i] {
            print("HZB-SIGNATURE-WORD",i,signature[i],_group_signature[i])
            break
         }
      }
   }
   _active_revision=0
   _previous_revision=0
   false
}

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

fn build_view(ptr z,ptr depth,int count,ptr vp,bool flip_y=false,bool reversed=false) bool {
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
   _reduce(z,depth,count,reversed)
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
   "Conservatively test the bounding cube of a world-space sphere."
   if radius<0.0 { return false }
   occluded_box(z,x-radius,y-radius,pz-radius,x+radius,y+radius,pz+radius)
}

fn occluded_box(ptr z,f64 lx,f64 ly,f64 lz,f64 hx,f64 hy,f64 hz) bool {
   "Test a world-space AABB against the completed Hi-Z pyramid. Project every
   corner, use its nearest depth and cover every overlapping pixel. Fail open
   for clipping, unknown depth, or malformed bounds."
   if !z || i64buf_load(z,2)==0 || !(lx<=hx && ly<=hy && lz<=hz) ||
   !(abs(lx)<=1e30 && abs(ly)<=1e30 && abs(lz)<=1e30 &&
      abs(hx)<=1e30 && abs(hy)<=1e30 && abs(hz)<=1e30) { return false }
   mut u,v,s,t,d=1.0,1.0,-1.0,-1.0,1.0
   mut i=0
   while i<8 {
      def a=(i&1)==0 ? lx : hx
      def b=(i&2)==0 ? ly : hy
      def c=(i&4)==0 ? lz : hz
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

fn occluded_local_box(ptr z,ptr rec,list model) bool {
   "Conservatively transform a 48-byte meshlet record's local AABB into a
   world AABB, then query Hi-Z. Invalid or perspective models stay visible."
   if !z || !rec || model.len<16 { return false }
   def off=model.len>=18 ? 2 : 0
   if float(model[off+3])!=0.0 || float(model[off+7])!=0.0 ||
   float(model[off+11])!=0.0 || float(model[off+15])!=1.0 { return false }
   mut i=0
   while i<16 {
      if !(abs(float(model[off+i]))<=1e30) { return false }
      i+=1
   }
   def f64 lx=load32_f32(rec,16)
   def f64 ly=load32_f32(rec,20)
   def f64 lz=load32_f32(rec,24)
   def f64 hx=load32_f32(rec,32)
   def f64 hy=load32_f32(rec,36)
   def f64 hz=load32_f32(rec,40)
   if !(lx<=hx && ly<=hy && lz<=hz) { return false }
   def f64 x=(lx+hx)*0.5
   def f64 y=(ly+hy)*0.5
   def f64 zz=(lz+hz)*0.5
   def f64 ex=(hx-lx)*0.5
   def f64 ey=(hy-ly)*0.5
   def f64 ez=(hz-lz)*0.5
   def f64 ax=float(model[off])
   def f64 ay=float(model[off+1])
   def f64 az=float(model[off+2])
   def f64 bx=float(model[off+4])
   def f64 by=float(model[off+5])
   def f64 bz=float(model[off+6])
   def f64 cx=float(model[off+8])
   def f64 cy=float(model[off+9])
   def f64 cz=float(model[off+10])
   def f64 wx=ax*x+bx*y+cx*zz+float(model[off+12])
   def f64 wy=ay*x+by*y+cy*zz+float(model[off+13])
   def f64 wz=az*x+bz*y+cz*zz+float(model[off+14])
   def f64 rx=abs(ax)*ex+abs(bx)*ey+abs(cx)*ez
   def f64 ry=abs(ay)*ex+abs(by)*ey+abs(cy)*ez
   def f64 rz=abs(az)*ex+abs(bz)*ey+abs(cz)*ez
   occluded_box(z,wx-rx,wy-ry,wz-rz,wx+rx,wy+ry,wz+rz)
}

fn sample_free_local_box(ptr rec,list model,list vp,int width,int height) bool {
   "Conservatively reject a triangle meshlet whose entire projected AABB
   misses every single-sample pixel center. Call ONLY for MSAA=1 and filled
   triangles, never wireframe, points or lines. Fail open near clipping,
   uncertain transforms or viewport edges. This does not read Hi-Z depth."
   if !rec || (model.len!=16 && model.len!=18) ||
   (vp.len!=16 && vp.len!=18) || width<2 || height<2 { return false }
   def mo=model.len-16
   def vo=vp.len-16
   if float(model[mo+3])!=0.0 || float(model[mo+7])!=0.0 ||
   float(model[mo+11])!=0.0 || float(model[mo+15])!=1.0 { return false }
   mut j=0
   while j<16 {
      if !(abs(float(model[mo+j]))<=1e20 && abs(float(vp[vo+j]))<=1e20) { return false }
      j+=1
   }
   def f64 lx=load32_f32(rec,16), ly=load32_f32(rec,20), lz=load32_f32(rec,24)
   def f64 hx=load32_f32(rec,32), hy=load32_f32(rec,36), hz=load32_f32(rec,40)
   if !(lx<=hx && ly<=hy && lz<=hz) { return false }
   mut f64 u=1e30, v=1e30, s= -1e30, t= -1e30
   for i in range(8) {
      def f64 x=(i&1)==0 ? lx : hx
      def f64 y=(i&2)==0 ? ly : hy
      def f64 z=(i&4)==0 ? lz : hz
      def f64 mx=x*float(model[mo])+y*float(model[mo+4])+z*float(model[mo+8])+float(model[mo+12])
      def f64 my=x*float(model[mo+1])+y*float(model[mo+5])+z*float(model[mo+9])+float(model[mo+13])
      def f64 mz=x*float(model[mo+2])+y*float(model[mo+6])+z*float(model[mo+10])+float(model[mo+14])
      def f64 mw=1.0
      def f64 cx=mx*float(vp[vo])+my*float(vp[vo+4])+mz*float(vp[vo+8])+mw*float(vp[vo+12])
      def f64 cy=mx*float(vp[vo+1])+my*float(vp[vo+5])+mz*float(vp[vo+9])+mw*float(vp[vo+13])
      def f64 cz=mx*float(vp[vo+2])+my*float(vp[vo+6])+mz*float(vp[vo+10])+mw*float(vp[vo+14])
      def f64 cw=mx*float(vp[vo+3])+my*float(vp[vo+7])+mz*float(vp[vo+11])+mw*float(vp[vo+15])
      if !(cw>1e-6 && cz>1e-5*cw && cz<(1.0-1e-5)*cw) { return false }
      def f64 px=(cx/cw+1.0)*0.5*float(width)
      def f64 py=(cy/cw+1.0)*0.5*float(height)
      if !(px>0.5 && px<float(width)-0.5 && py>0.5 && py<float(height)-0.5) { return false }
      u=min(u,px) v=min(v,py) s=max(s,px) t=max(t,py)
   }
   ;; The 1/4-pixel guard covers float32 vertex-transform rounding and
   ;; viewport/edge setup differences. Rejection needs a guaranteed empty
   ;; center interval on either axis (not just a subpixel area heuristic).
   def f64 guard=0.25
   ceil(u-0.5-guard)>floor(s-0.5+guard) ||
   ceil(v-0.5-guard)>floor(t-0.5+guard)
}
