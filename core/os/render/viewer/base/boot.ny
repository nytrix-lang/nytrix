;; Startup is a continuous native blend between two static artworks:
;; a real typographic ASCII rendering of the canonical logo and its SVG raster.
;; No animated images, segmented scanline effect, or per-frame CPU rasterization.
module core.os.render.viewer.base.boot(draw,draw_in,overlay_in,advance,prepare,release,prepared,REVEAL_END,HOLD_END,CYCLE)
use core
use core.common as common
use core.math as math
use core.os (file_exists,file_read)
use core.os.path as path
use core.math.parse.img.png as png
use core.os.render as gfx
use core.os.render.viewer.interface.text.pixel as glyphs
use core.os.render.viewer.base.host.batch as batch

def f64 VIEW_W, VIEW_H = 800.0,450.0
def f64 REVEAL_END = 880.0
def f64 HOLD_END,CYCLE = 1180.0,1580.0
def f64 MAX_FRAME_MS = 50.0
def int BACKDROP=0
def int INK=0xfff8f3
def int ACCENT=0xf0b6a5
def str LOGO="etc/assets/images/logo.png"
def str ALPHABET="ABCDEFGHIJKLMNOPQRSTUVWXYZ"
def str CAPTION="MADE WITH"
def str TITLE="NYTRIX"
def str ASCII=".:+=*#@"
mut bool attempted=false,reduced=false,ready=false
mut str face_path=""
mut ptr logo_source=0
mut int source_size=0
mut int final_tex= -1,ascii_tex= -1
mut int lockup_width=0,lockup_height=0,mark_size=0
mut int center_dx=0,center_dy=0

fn prepared() bool { attempted }

;; Texture creation/destruction belongs to the renderer owner. The editor
;; prepares before handing off its GL context and releases after joining
;; the worker. The two small immutable textures survive the startup only
;; as cached resources; frames borrow their handles.
@effects(all)
fn release() {
   if final_tex>0 { _=gfx.texture_destroy(final_tex) }
   if ascii_tex>0 { _=gfx.texture_destroy(ascii_tex) }
   final_tex= -1 ascii_tex= -1
   if logo_source { free(logo_source) }
   logo_source=0 source_size=0
   face_path=""
   lockup_width=0 lockup_height=0 mark_size=0
   center_dx=0 center_dy=0
   attempted=false ready=false
}

@effects(all)
fn _load_logo() bool {
   def raw=file_read(path.resolve_repo_asset(LOGO))
   if !is_ok(raw) { return false }
   def im=png.decode(unwrap(raw))
   if !is_dict(im) { return false }
   def int w=int(im.get("width",0)),h=int(im.get("height",0))
   def data=im.get("data",0)
   if !data || w<16 || w!=h || w>1024 { return false }
   def ptr owned=malloc(w*h*4)
   if !owned { return false }
   ;; The PNG has straight alpha, including faint colored shadow pixels.
   ;; Composite onto the splash backing before filtering or ASCII sampling;
   ;; discarding alpha would make those shadow colors fully opaque.
   def ptr source=__ffi_untag_ptr(data)
   mut int off=0
   while off<w*h*4 {
      def int rgba=load32(source,off)
      store32(owned,_mix(rgba,BACKDROP,(rgba>>24)&255)|0xff000000,off)
      off+=4
   }
   logo_source=owned
   source_size=w
   true
}

fn advance(f64 timeline,f64 elapsed_ms,bool destination_ready=true) f64 {
   ;; Capture tours compare scenes: end the logo with the first real frame,
   ;; however few frames a software renderer has drawn by then.
   if destination_ready && common.env_trim("NY_TOUR").len>0 { return CYCLE }
   def f64 dt=math.min(MAX_FRAME_MS,math.max(0.0,elapsed_ms))
   ;; Bound both transitions. A cold draw cannot skip the readable hold
   ;; or jump straight from the ASCII phase into the editor.
   if timeline<REVEAL_END { return math.min(REVEAL_END,timeline+dt) }
   if timeline<HOLD_END { return math.min(HOLD_END,timeline+dt) }
   ;; A hosted scene may still be loading or compiling its first real draw.
   ;; Keep the final artwork opaque until that destination has presented.
   if !destination_ready { return HOLD_END }
   math.min(CYCLE,timeline+dt)
}

@inline
fn _mix(int fg,int bg,int alpha) int {
   def int inv=255-alpha
   def int r=((fg&255)*alpha+(bg&255)*inv+127)/255
   def int g=(((fg>>8)&255)*alpha+((bg>>8)&255)*inv+127)/255
   def int b=(((fg>>16)&255)*alpha+((bg>>16)&255)*inv+127)/255
   r|(g<<8)|(b<<16)
}

@inline
fn _ease(f64 value) f64 {
   def f64 t=math.clamp01(value)
   t*t*(3.0-2.0*t)
}

;; Bilinear sampling from the SVG raster composited onto the splash backing.
;; Filtering covered colors keeps transparent margins and faint shadows clean.
@noinline
fn _sample_logo(int x,int y,int size) int {
   def int n=source_size
   def f64 fx=max(0.0,min(float(n-1),(float(x)+0.5)*float(n)/float(size)-0.5))
   def f64 fy=max(0.0,min(float(n-1),(float(y)+0.5)*float(n)/float(size)-0.5))
   def int ix=int(fx),iy=int(fy)
   def int nx=min(n-1,ix+1),ny=min(n-1,iy+1)
   def int ax=math.round((fx-float(ix))*255.0),ay=math.round((fy-float(iy))*255.0)
   def int top=_mix(load32(logo_source,(iy*n+nx)*4),load32(logo_source,(iy*n+ix)*4),ax)
   def int bottom=_mix(load32(logo_source,(ny*n+nx)*4),load32(logo_source,(ny*n+ix)*4),ax)
   _mix(bottom,top,ay)
}

@effects(all)
fn _mark(ptr canvas,int stride,int size,int left) {
   mut int y=0
   while y<size {
      mut int x=0
      while x<size {
         store32(canvas,_sample_logo(x,y,size),(y*stride+left+x)*4)
         x+=1
      }
      y+=1
   }
}

;; Temporary glyph coverage atlas for the two static artwork layers.
;; Header: cell width, common ink height; per ASCII glyph: byte offset/count.
;; Released immediately after the immutable artwork is uploaded.
@effects(all)
fn _atlas(int size,str alphabet=ALPHABET) ptr {
   if size<11 || face_path=="" { return 0 }
   def any lay=glyphs.build_layout(face_path,alphabet,size)
   if !is_dict(lay) { return 0 }
   def list letters=lay.get("glyphs",[])
   if letters.len!=alphabet.len { return 0 }
   def int top=int(lay.get("top",0)),height=int(lay.get("height",0))
   if height<=0 { return 0 }
   mut int total=0,max_width=1
   for raw in letters {
      def list runs=raw
      mut int left=1000000,right= -1000000
      for r in runs {
         def list run=r
         left=min(left,int(run[0]))
         right=max(right,int(run[0])+int(run[2]))
      }
      if right>left { max_width=max(max_width,right-left) }
      total+=runs.len
   }
   def int cell=max(max_width+max(2,math.round(float(size)*0.07)),math.round(float(size)*0.64))
   def int start=8+alphabet.len*8
   def ptr atlas=malloc(start+total*16)
   if !atlas { return 0 }
   store32(atlas,cell,0)
   store32(atlas,height,4)
   mut int at=start
   mut int i=0
   while i<letters.len {
      def list runs=letters[i]
      mut int left=1000000,right= -1000000
      for r in runs {
         def list run=r
         left=min(left,int(run[0]))
         right=max(right,int(run[0])+int(run[2]))
      }
      def int dx=(cell-(right-left))/2-left
      store32(atlas,at,8+i*8)
      store32(atlas,runs.len,12+i*8)
      for r in runs {
         def list run=r
         store32(atlas,int(run[0])+dx,at)
         store32(atlas,int(run[1])-top,at+4)
         store32(atlas,int(run[2]),at+8)
         store32(atlas,int(run[3]),at+12)
         at+=16
      }
      i+=1
   }
   atlas
}

fn _glyph(int code) int {
   mut int i=0
   while i<ALPHABET.len {
      if int(load8(ALPHABET,i))==code { return i }
      i+=1
   }
   -1
}

@inline
fn _label_width(ptr atlas,str value) int {
   if !atlas { return 0 }
   int(load32(atlas,0))*value.len
}

@inline
fn _label_height(ptr atlas) int {
   if !atlas { return 0 }
   int(load32(atlas,4))
}

@effects(all)
fn _stamp(ptr canvas,int stride,ptr atlas,str value,int y,int ink) {
   if !atlas { return }
   def int cell=load32(atlas,0)
   def int left=(stride-cell*value.len)/2
   mut int i=0
   while i<value.len {
      def int g=_glyph(int(load8(value,i)))
      if g>=0 {
         def int off=load32(atlas,8+g*8),count=load32(atlas,12+g*8)
         mut int j=0
         while j<count {
            def int at=off+j*16
            def int px=left+i*cell+load32(atlas,at),py=y+load32(atlas,at+4)
            def int run=load32(atlas,at+8),color=_mix(ink,0,load32(atlas,at+12))
            mut int k=0
            while k<run {
               store32(canvas,color,(py*stride+px+k)*4)
               k+=1
            }
            j+=1
         }
      }
      i+=1
   }
}

;; Paint an ASCII rendition from actual source colors. Every cell samples
;; the canonical SVG-derived logo; character density follows luminance.
;; Its silhouette is intentional typography, not random flashing letters.
@effects(all)
fn _ascii_mark(ptr canvas,int stride,int size,int left,ptr atlas) {
   if !atlas || !logo_source { return }
   def int cell=load32(atlas,0)
   def int gh=load32(atlas,4)
   def int cols=30
   def int pitch=max(cell+1,size/cols)
   def int row_pitch=max(gh+3,pitch+3)
   def int rows=max(1,size/row_pitch)
   def int nx=max(1,size/pitch)
   def int grid_x=(size-nx*pitch)/2
   def int grid_y=(size-rows*row_pitch)/2
   for row in range(rows) {
      for col in range(nx) {
         def int px=grid_x+col*pitch
         def int py=grid_y+row*row_pitch
         ;; Four area samples avoid a jagged one-sample boundary.
         def int c0=_sample_logo(px+pitch/4,py+row_pitch/4,size)
         def int c1=_sample_logo(px+pitch*3/4,py+row_pitch/4,size)
         def int c2=_sample_logo(px+pitch/4,py+row_pitch*3/4,size)
         def int c3=_sample_logo(px+pitch*3/4,py+row_pitch*3/4,size)
         def int c=_mix(_mix(c0,c1,128),_mix(c2,c3,128),128)
         def int peak=max(c&255,max((c>>8)&255,(c>>16)&255))
         if peak>=25 {
            def int lum=((c&255)*54+((c>>8)&255)*183+((c>>16)&255)*19)/256
            def int g=min(ASCII.len-1,max(0,lum*(ASCII.len-1)/255))
            def int off=load32(atlas,8+g*8),count=load32(atlas,12+g*8)
            ;; Lift the purple characters slightly so the center ribbon
            ;; stays legible, while preserving the original color family.
            def int ink=_mix(c,ACCENT,220)
            mut int j=0
            while j<count {
               def int at=off+j*16
               def int x=left+px+(pitch-cell)/2+load32(atlas,at)
               def int y=py+(row_pitch-gh)/2+load32(atlas,at+4)
               def int n=load32(atlas,at+8)
               def int color=_mix(ink,0,load32(atlas,at+12))
               mut int k=0
               while k<n {
                  if x+k>=left && x+k<left+size && y>=0 && y<size {
                     store32(canvas,color,(y*stride+x+k)*4)
                  }
                  k+=1
               }
               j+=1
            }
         }
      }
   }
}

@effects(all)
fn _upload(ptr pixels,int w,int h) int {
   ;; Opaque black backing is deliberate. Crossfading the settled group
   ;; over the live editor must blend every pixel exactly once.
   for i in range(w*h) {
      def int rgb=load32(pixels,i*4)&0xffffff
      store32(pixels,rgb|0xff000000,i*4)
   }
   gfx.texture_create_rgba(w,h,pixels,37,1,33071,33071,false)
}

@effects(all)
fn _build() bool {
   ;; A fixed 2x canvas allows fractional, linearly filtered motion at any
   ;; window size. Resize changes destination geometry, never GPU resources.
   def int mark=logo_source ? 444 : 0
   def ptr small=_atlas(38)
   def ptr big=_atlas(96)
   defer { if small { free(small) } if big { free(big) } }
   def int sw=_label_width(small,CAPTION),sh=_label_height(small)
   def int bw=_label_width(big,TITLE),bh=_label_height(big)
   def int gap1=sh>0 && mark>0 ? 22 : 0
   def int gap2=bh>0 && (mark>0 || sh>0) ? 22 : 0
   def int w=max(mark,max(sw,bw))
   def int st=mark+gap1,bt=st+sh+gap2
   def int h=bt+bh
   if w<=0 || h<=0 { return false }
   def ptr canvas=malloc(w*h*4)
   if !canvas { return false }
   defer { free(canvas) }
   memset(canvas,0,w*h*4)
   if mark>0 { _mark(canvas,w,mark,(w-mark)/2) }
   _stamp(canvas,w,small,CAPTION,st,ACCENT)
   _stamp(canvas,w,big,TITLE,bt,INK)
   mut int ink_left=w,ink_top=h,ink_right=0,ink_bottom=0
   for y in range(h) {
      for x in range(w) {
         if load32(canvas,(y*w+x)*4)!=0 {
            ink_left=min(ink_left,x)
            ink_top=min(ink_top,y)
            ink_right=max(ink_right,x+1)
            ink_bottom=max(ink_bottom,y+1)
         }
      }
   }
   if ink_right<=ink_left || ink_bottom<=ink_top { return false }
   final_tex=_upload(canvas,w,h)
   if final_tex<=0 { return false }
   ;; The second image is static source artwork, not an animation frame.
   ;; Only the continuous transform and opacity are evaluated every frame.
   if !reduced && mark>0 && face_path!="" {
      def ptr symbols=_atlas(21,ASCII)
      if symbols {
         memset(canvas,0,w*h*4)
         _ascii_mark(canvas,w,mark,(w-mark)/2,symbols)
         free(symbols)
         _stamp(canvas,w,small,CAPTION,st,_mix(ACCENT,0,150))
         _stamp(canvas,w,big,TITLE,bt,_mix(INK,0,150))
         ascii_tex=_upload(canvas,w,h)
      }
   }
   lockup_width=w lockup_height=h mark_size=mark
   center_dx=(w-ink_left-ink_right)/2
   center_dy=(h-ink_top-ink_bottom)/2
   true
}

@effects(all)
fn prepare(str font_path="") bool {
   release()
   attempted=true
   reduced=common.env_truthy("NY_UI_REDUCED_MOTION")
   def bool logo_ok=_load_logo()
   if font_path!="" {
      def str resolved=path.resolve_repo_asset(font_path)
      if file_exists(resolved) { face_path=resolved }
   } else {
      for candidate in ["etc/assets/fonts/profont.ttf","etc/assets/fonts/jetbrains.ttf","etc/assets/fonts/maplemono.ttf",
         "/usr/share/fonts/TTF/DejaVuSansMono.ttf","/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf"] {
         def str name=to_str(candidate)
         def str resolved=path.is_abs(name) ? name : path.resolve_repo_asset(name)
         if file_exists(resolved) { face_path=resolved break }
      }
   }
   def bool font_ok=face_path!=""
   ready=_build()
   if logo_source { free(logo_source) }
   logo_source=0 source_size=0
   face_path=""
   ready && logo_ok && font_ok
}

@inline
fn _rect(int x,int y,int w,int h,int alpha,bool record) {
   if w<=0 || h<=0 || alpha<=0 { return }
   def int packed=alpha<<24
   if record { _=batch.queue_rect(float(x),float(y),float(w),float(h),packed) }
   else { _=gfx.draw_rect_fast(float(x),float(y),float(w),float(h),packed) }
}

@effects(all)
fn _layer(int tex,f64 x,f64 y,f64 w,f64 h,f64 u1,f64 v1,f64 u2,f64 v2,f64 light,f64 alpha,bool record) {
   if tex<=0 || alpha<=0.0 { return }
   if record { _=batch.queue_rect_tex_uv(x,y,w,h,tex,u1,v1,u2,v2,light,light,light,alpha) }
   else { _=gfx.draw_rect_tex_uv(x,y,w,h,tex,u1,v1,u2,v2,light,light,light,alpha) }
}

@effects(all)
fn _draw(f64 timeline,f64 width,f64 height,bool record) {
   if width<1.0 || height<1.0 || timeline>=CYCLE { return }
   if !attempted { _=prepare() }
   def int w=int(width),h=int(height)
   def int opacity=timeline<=HOLD_END ? 255 : math.round(255.0*(1.0-_ease((timeline-HOLD_END)/(CYCLE-HOLD_END))))
   if opacity<=0 { return }
   if !ready {
      _rect(0,0,w,h,opacity,record)
      return
   }
   def f64 z=min(2.5,min(float(w)/VIEW_W,float(h)/VIEW_H))
   def bool only_mark=z<0.35 && mark_size>0
   def int sw=only_mark ? mark_size : lockup_width
   def int sh=only_mark ? mark_size : lockup_height
   def int dw=max(1,math.round(float(sw)*z*0.5)),dh=max(1,math.round(float(sh)*z*0.5))
   def int dx=only_mark ? 0 : math.round(float(center_dx)*z*0.5)
   def int dy=only_mark ? 0 : math.round(float(center_dy)*z*0.5)
   def int left=max(0,min(w-dw,(w-dw)/2+dx))
   def int top=max(0,min(h-dh,(h-dh)/2+dy))
   def f64 u1=only_mark ? float(lockup_width-mark_size)*0.5/float(lockup_width) : 0.0
   def f64 u2=only_mark ? u1+float(mark_size)/float(lockup_width) : 1.0
   def f64 v2=only_mark ? float(mark_size)/float(lockup_height) : 1.0
   if !reduced && timeline<REVEAL_END {
      _rect(0,0,w,h,255,record)
      def f64 grow=0.955+0.045*_ease(timeline/REVEAL_END)
      def f64 aw=float(dw)*grow,ah=float(dh)*grow
      def f64 x=float(left)+(float(dw)-aw)*0.5
      def f64 y=float(top)+(float(dh)-ah)*0.5
      def f64 light=0.22+0.78*_ease(timeline/250.0)
      def f64 dissolve=_ease((timeline-190.0)/(REVEAL_END-190.0))
      if ascii_tex>0 {
         _layer(ascii_tex,x,y,aw,ah,u1,0.0,u2,v2,light,1.0,record)
         _layer(final_tex,x,y,aw,ah,u1,0.0,u2,v2,1.0,dissolve,record)
      } else {
         _layer(final_tex,x,y,aw,ah,u1,0.0,u2,v2,light,1.0,record)
      }
      return
   }
   ;; Disjoint backdrop + one opaque artwork quad. No double alpha under
   ;; the emblem, and the final reveal geometry exactly matches the hold.
   _rect(0,0,w,top,opacity,record)
   _rect(0,top,left,dh,opacity,record)
   _rect(left+dw,top,w-left-dw,dh,opacity,record)
   _rect(0,top+dh,w,h-top-dh,opacity,record)
   _layer(final_tex,float(left),float(top),float(dw),float(dh),u1,0.0,u2,v2,1.0,float(opacity)/255.0,record)
}

fn draw(f64 timeline) { _draw(timeline,VIEW_W,VIEW_H,false) }

fn draw_in(f64 timeline,f64 width,f64 height,bool record=true) { _draw(timeline,width,height,record) }

fn overlay_in(f64 timeline,f64 width,f64 height) { _draw(timeline,width,height,true) }
