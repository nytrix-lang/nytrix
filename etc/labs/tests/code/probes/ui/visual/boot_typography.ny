;; Native framebuffer regression for the startup animation. The host can
;; provide a 1600x900 framebuffer directly or an 800x450 Wayland surface at 2x.
use core
use core.os (env,file_write,msleep)
use core.common as common
use core.os.render as gfx
use core.os.render.window as window
use core.os.render.viewer.base.boot as boot
use core.os.render.viewer.base.host.batch as batch
use core.math.parse.img.png as png

fn render(f64 timeline,int w,int h,list fb,bool immediate=false) ptr {
   batch.queue_begin_frame(gfx.BLACK)
   batch.queue_ortho(0.0,float(fb[0]),float(fb[1]),0.0)
   if immediate {
      ;; The immediate path uses the 800x450 reference canvas. Consume
      ;; begin/ortho before drawing directly, just as a standalone host.
      def first=batch.take_frame()
      assert(batch.draw_frame(first)>=0,"begin immediate boot")
      batch.release_frame(first)
      boot.draw(timeline)
   } else { boot.draw_in(timeline,float(w),float(h)) }
   batch.queue_frame_capture()
   batch.queue_end_frame()
   def packet=batch.take_frame()
   assert(batch.draw_frame(packet)>=0,"consume boot packet")
   batch.release_frame(packet)
   def im=gfx.read_framebuffer()
   assert(is_dict(im) && int(im.get("width",0))==int(fb[0]) && int(im.get("height",0))==int(fb[1]),"native framebuffer extent: "+to_str([im.get("width",0),im.get("height",0),fb]))
   def ptr p=gfx._snapshot_data_ptr(im.get("data",0))
   assert(p,"captured framebuffer pixels")
   p
}

@inline
fn rgb(ptr p,int stride,int x,int y) int { load32(p,(y*stride+x)*4)&0xffffff }

;; Measure non-backdrop ink, including native antialias coverage.
def int BG=0
def int INK=0xfff8f3

fn ink_bounds(ptr p,int stride,int w,int h) list {
   mut int left=w
   mut int top=h
   mut int right=0
   mut int bottom=0
   mut int y=0
   while y<h {
      mut int x=0
      while x<w {
         if rgb(p,stride,x,y)!=BG {
            if x<left { left=x }
            if y<top { top=y }
            if x+1>right { right=x+1 }
            if y+1>bottom { bottom=y+1 }
         }
         x+=1
      }
      y+=1
   }
   [left,top,right,bottom]
}

fn verify_lockup(ptr p,int stride,int w,int h,bool label) list {
   assert(rgb(p,stride,0,0)==BG && rgb(p,stride,w-1,h-1)==BG,"opaque clean backdrop")
   def list b=ink_bounds(p,stride,w,h)
   def int left=int(b[0]),top=int(b[1]),right=int(b[2]),bottom=int(b[3])
   assert(right>left && bottom>top,"visible vector mark")
   assert(left>0 && top>0 && right<w && bottom<h,"no clipped ink")
   assert(abs(left+right-w)<=max(2,w/70) && abs(top+bottom-h)<=max(2,h/80),"centered lockup: "+to_str([w,h,b]))
   if label {
      mut int blank_rows=0
      mut int ink_bands=0
      mut bool previous_row=false
      mut int edge=0,solid=0,brand=0
      for y in range(top,bottom) {
         mut bool occupied=false
         for x in range(left,right) {
            def int c=rgb(p,stride,x,y)
            if c!=BG {
               occupied=true
               if y>top+(bottom-top)*3/4 {
                  if (c&255)>230 && ((c>>8)&255)>230 && ((c>>16)&255)>230 { solid+=1 }
                  else { edge+=1 }
               } elif ((c>>16)&255)>(c&255)+30 { brand+=1 }
            }
         }
         if occupied && !previous_row { ink_bands+=1 }
         previous_row=occupied
         if !occupied { blank_rows+=1 }
      }
      ;; Wide fallback faces may make the title wider than the full lockup
      ;; is tall. Verify the three separate vertical artwork bands instead
      ;; of imposing the default font's bounding-box aspect ratio.
      assert(ink_bands>=3,"separate mark, caption and title bands: "+to_str([w,h,b,ink_bands]))
      assert(blank_rows>=2 && edge>0 && solid>0 && brand>0,"separate SVG brand mark and antialiased ASCII title")
   } else {
      assert(abs((right-left)-(bottom-top))<=max(3,(right-left)/12),"mark only fallback")
   }
   b
}

fn save_capture(ptr p,int stride,int w,int h,str target) {
   ;; Vulkan capture is consumed by read_framebuffer. Encode that exact
   ;; already-verified image rather than requesting a second readback.
   def int count=w*h*4
   def ptr data=bytes_new_raw(count+1)
   assert(data,"capture storage")
   for y in range(h) {
      memcpy(data+y*w*4,p+y*stride*4,w*4)
   }
   mut int off=3
   while off<count {
      store8(data,255,off)
      off+=4
   }
   def encoded=png.encode({"width":w,"height":h,"channels":4,"data":init_str(data,count)})
   assert(is_str(encoded) && is_ok(file_write(target,encoded)),"save actual framebuffer")
}

fn hold(int w,int h,list fb,str target,bool immediate=false,bool label=true) {
   def ptr p=render(boot.HOLD_END,w,h,fb,immediate)
   defer { free(p) }
   if target!="" { save_capture(p,int(fb[0]),w,h,target) }
   _=verify_lockup(p,int(fb[0]),w,h,label)
}

fn overlay_capture(f64 timeline,int w,int h,list fb) ptr {
   batch.queue_begin_frame(gfx.BLACK)
   batch.queue_ortho(0.0,float(fb[0]),float(fb[1]),0.0)
   ;; Nonblack, asymmetric background catches double blending under the
   ;; logo as well as missing or overlapping rectangles in the backdrop.
   batch.queue_rect(0.0,0.0,float(w/2),float(h),0xff987050)
   batch.queue_rect(float(w/2),0.0,float(w-w/2),float(h),0xff3048b0)
   boot.overlay_in(timeline,float(w),float(h))
   batch.queue_frame_capture()
   batch.queue_end_frame()
   def packet=batch.take_frame()
   assert(batch.draw_frame(packet)>=0,"consume crossfade packet")
   batch.release_frame(packet)
   def im=gfx.read_framebuffer()
   assert(is_dict(im),"crossfade framebuffer")
   def ptr p=gfx._snapshot_data_ptr(im.get("data",0))
   assert(p,"crossfade readback")
   p
}

@inline
fn mix_channel(int fg,int bg,int got,int alpha8,int shift) bool {
   def int a=(fg>>shift)&255
   def int b=(bg>>shift)&255
   def int value=(got>>shift)&255
   def int expected=(a*alpha8+b*(255-alpha8)+127)/255
   abs(expected-value)<=2
}

fn verify_mix(ptr actual,ptr splash,int stride,int w,int h,int alpha8) {
   for y in range(h) {
      for x in range(w) {
         def int bg=x<w/2 ? 0x987050 : 0x3048b0
         def int fg=rgb(splash,stride,x,y)
         def int got=rgb(actual,stride,x,y)
         if !mix_channel(fg,bg,got,alpha8,0) || !mix_channel(fg,bg,got,alpha8,8) ||
         !mix_channel(fg,bg,got,alpha8,16) {
            assert(false,"single group blend: "+to_str([x,y,alpha8,fg,bg,got]))
         }
      }
   }
}

fn check_crossfade(int w,int h,list fb,str prefix) {
   def ptr splash=render(boot.HOLD_END,w,h,fb)
   defer { free(splash) }
   ;; The first fade frame completely covers the real editor.
   for phase in [0.0,0.25,0.5,0.75,1.0] {
      def f64 u=float(phase)
      def int opacity=int(255.0*(1.0-u*u*(3.0-2.0*u))+0.5)
      def f64 t=boot.HOLD_END+(boot.CYCLE-boot.HOLD_END)*u
      def ptr p=overlay_capture(t,w,h,fb)
      verify_mix(p,splash,int(fb[0]),w,h,opacity)
      if prefix!="" && w==800 && opacity==128 { save_capture(p,int(fb[0]),w,h,prefix+"-crossfade-800.png") }
      free(p)
   }
}

;; The runtime advances only after successful presents. A long first or
;; subsequent cold-frame stall cannot advance through the title or fade.
assert(boot.advance(0.0,5000.0)<=50.0,"cold frame time is bounded")
assert(boot.advance(100.0,-50.0)==100.0,"clock cannot run backwards")
assert(boot.advance(boot.REVEAL_END-1.0,5000.0)==boot.REVEAL_END,"settled artwork cannot be skipped")
assert(boot.advance(boot.HOLD_END-1.0,5000.0)==boot.HOLD_END,"opaque handoff frame is mandatory")
assert(boot.advance(boot.HOLD_END,5000.0)<=boot.HOLD_END+50.0,"fade cannot skip on a slow editor warmup")
assert(boot.advance(boot.CYCLE-1.0,5000.0)==boot.CYCLE,"fade terminates exactly")
assert(boot.CYCLE>=1500.0 && boot.CYCLE<=1650.0 && boot.CYCLE-boot.HOLD_END==400.0,"short real-time transition")
mut f64 timeline=0.0
mut int frames=0
while timeline<boot.CYCLE {
   timeline=boot.advance(timeline,1000.0/60.0)
   frames+=1
}

assert(frames>=94 && frames<=99,"ordinary 60Hz duration: "+to_str(frames))
def backend=to_str(env("NY_BOOT_TEST_BACKEND"))=="vk" ? gfx.BACKEND_VK : gfx.BACKEND_GL
assert(gfx.set_backend_type(backend))

;; In a 2x Wayland compositor the window's logical size is 800x450.
def half=to_str(env("NY_BOOT_TEST_HIDPI"))=="1"
assert(gfx.init_window(half ? 800 : 1600,half ? 450 : 900,"Boot typography probe",0,false,false,1),"native window")
assert(gfx.get_active_backend()==backend,"actual renderer, no fallback")
defer { gfx.shutdown() }
mut list fb=[0,0]
mut list reported=[0,0]
mut int stable_frames=0

;; A plausible initial configure can precede the real swapchain extent.
;; Poll and present before accepting it, then require three consecutive
;; readbacks to agree with the configured size. Each warmup readback is owned
;; and released here, so no cached capture leaks into the artwork assertions.
for i in range(60) {
   _=window.poll_events()
   reported=gfx.get_framebuffer_size()
   mut bool captured=false
   if gfx.begin_frame_clear(gfx.BLACK) {
      _=gfx.request_frame_capture()
      if gfx.end_frame() {
         def image=gfx.read_framebuffer()
         if is_dict(image) {
            def int cw=int(image.get("width",0)),ch=int(image.get("height",0))
            def ptr pixels=gfx._snapshot_data_ptr(image.get("data",0))
            if pixels {
               free(pixels)
               captured=true
               if cw>=1600 && ch>=900 && cw==int(reported[0]) && ch==int(reported[1]) {
                  stable_frames=cw==int(fb[0]) && ch==int(fb[1]) ? stable_frames+1 : 1
               } else { stable_frames=0 }
               fb=[cw,ch]
            }
         }
      }
   }
   if !captured { stable_frames=0 }
   if stable_frames>=3 { break }
   msleep(10)
}

assert(stable_frames>=3,"stable configured and captured framebuffer extent: "+to_str([reported,fb,stable_frames]))
assert(int(fb[0])>=1600 && int(fb[1])>=900,"1600x900 physical test surface")
def str prefix=common.env_trim("NY_BOOT_TEST_OUTPUT")
assert(boot.prepare(),"bundled scalable monospace and SVG raster")
defer { boot.release() }
batch.set_packet_recording(true)
defer { batch.set_packet_recording(false) batch.shutdown() }
hold(800,450,fb,prefix!="" ? prefix+"-800.png" : "")
hold(321,181,fb,prefix!="" ? prefix+"-small.png" : "")
hold(1279,899,fb,prefix!="" ? prefix+"-odd.png" : "")
hold(1600,900,fb,prefix!="" ? prefix+"-2x.png" : "")
hold(800,450,fb,prefix!="" ? prefix+"-immediate.png" : "",true)

;; Capture the actual procedural transition, not just the static hold.
def ptr first=render(0.0,800,450,fb)
def ptr initial_overlay=overlay_capture(0.0,800,450,fb)
verify_mix(initial_overlay,first,int(fb[0]),800,450,255)
free(initial_overlay)
def ptr settled=render(boot.HOLD_END,800,450,fb)
def list initial=ink_bounds(first,int(fb[0]),800,450)
def list final=ink_bounds(settled,int(fb[0]),800,450)
assert(int(initial[3])-int(initial[1])>160,"initial ASCII emblem and title form a complete lockup")
assert(int(initial[2])-int(initial[0])>150,"initial artwork is not a cropped fragment")
assert(int(final[3])-int(final[1])>=int(initial[3])-int(initial[1])-3,"gentle settle")

if prefix!="" { save_capture(first,int(fb[0]),800,450,prefix+"-reveal-0.png") }
free(first)
for phase in [160.0,320.0,480.0,640.0,800.0,879.0,880.0] {
   def ptr p=render(float(phase),800,450,fb)
   def list b=ink_bounds(p,int(fb[0]),800,450)
   assert(int(b[2])-int(b[0])>150 && int(b[3])-int(b[1])>160,"whole artwork visible throughout")
   if prefix!="" { save_capture(p,int(fb[0]),800,450,prefix+"-reveal-"+to_str(int(phase))+".png") }
   if float(phase)==879.0 || float(phase)==880.0 {
      ;; The preceding reveal and hold use exactly the same artwork.
      verify_mix(p,settled,int(fb[0]),800,450,255)
   }
   free(p)
}

free(settled)
def ptr hidden=render(boot.CYCLE,800,450,fb)
assert(rgb(hidden,int(fb[0]),400,225)==0,"completed animation draws nothing")
free(hidden)
hold(60,55,fb,"",false,false)

;; Missing faces still produce a centered smooth mark. Verify the bundled
;; fallback directly as well as lazy preparation and resizing during fade.
assert(!boot.prepare("missing-font.ttf"),"missing face")
hold(800,450,fb,prefix!="" ? prefix+"-missing-face.png" : "",false,false)
assert(boot.prepare("etc/assets/fonts/quantico.ttf"),"bundled alternate scalable face")
hold(800,450,fb,prefix!="" ? prefix+"-alternate-face.png" : "")
boot.release()
hold(800,450,fb,"")
check_crossfade(800,450,fb,prefix)
check_crossfade(321,181,fb,prefix)
print("BOOT-CROSSFADE-OK")
print("BOOT-TYPOGRAPHY-OK",fb,frames)
