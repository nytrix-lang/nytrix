;; Native Vulkan full static UI color cache; every actual swapchain image
;; must contain the same revision before present-only frames may load it.
use core
use core.os.render as gfx
use core.os.render.viewer.base.host.reuse as reuse
use core.os.render.backend.vk.renderer as vk

mut int W=320, H=240
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Static UI cache",0,false,false,1),"real native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK) && vk.ui_cache_supported(),"single-sample native cache")
def st=reuse.make()
mut opts={"enabled":true,"gui_frame":true,"win_w":W,"win_h":H,"warmup":1,"revision":1,"theme_revision":1,"redraw_interval":0}
mut int paint=1

@effects(all)
fn draw_ui() {
   gfx.end_mode_3d()
   gfx.draw_rect_fast(12.0,12.0,float(W-24),float(H-24),0xff342a24)
   gfx.draw_rect_fast(24.0,26.0,160.0,45.0,paint==1 ? 0xff20d020 : 0xff3030e0)
   gfx.draw_rect_fast(32.0,90.0,80.0,30.0,0x88d08040)
   gfx.draw_rect_fast(42.0,96.0,80.0,30.0,0x8840c0d0)
   gfx.draw_rect_fast(200.0,36.0,60.0,150.0,0xffd0c0a0)
}

@effects(all)
fn capture_hash() int {
   def fb=gfx.read_framebuffer()
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p && int(fb.get("width",0))==W && int(fb.get("height",0))==H,"native framebuffer extent")
   mut int h=2166136261
   for i in range(W*H*4) { h=((h^load8(p,i))*16777619)&0xffffffff }
   free(p)
   h
}

@effects(all)
fn full(dict state,dict o) list {
   assert(gfx.begin_frame_clear(0xff171b24),"begin full UI frame")
   draw_ui()
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit full UI")
   reuse.note_full_draw(state,o)
   def stats=gfx.renderer_frame_stats()
   [capture_hash(),int(stats.get("draws",0))]
}

@effects(all)
fn warm(dict state,dict o) list {
   mut list last=[]
   mut int n=0
   while !reuse.should_present(state,o) && n<32 { last=full(state,o) n+=1 }
   assert(reuse.should_present(state,o),"all native images certified after full draw: "+to_str(state))
   assert(n>0 && int(last[1])>0,"actual UI draw commands")
   last
}

@effects(all)
fn cached(dict state,dict o,int expected) {
   gfx.request_frame_capture()
   assert(reuse.try_present(state,o,draw_ui),"native present-only frame")
   assert(vk.ui_cache_loaded(),"actual Vulkan load pass used")
   assert(int(gfx.renderer_frame_stats().get("draws",0))==0,"zero native draws in cached pass")
   assert(capture_hash()==expected,"byte-identical native UI framebuffer")
}

def first=warm(st,opts)
for i in range(6) { cached(st,opts,int(first[0])) }
opts["revision"]=2
paint=2
assert(!reuse.should_present(st,opts),"content revision invalidates all images")
def second=warm(st,opts)
assert(int(second[0])!=int(first[0]),"revision actually changes framebuffer")
cached(st,opts,int(second[0]))
opts["theme_revision"]=2
assert(!reuse.should_present(st,opts),"theme change invalidates")
def third=warm(st,opts)
assert(int(third[0])==int(second[0]),"unchanged pixels after theme metadata revision")
reuse.mark_event_seen(st)
assert(!reuse.should_present(st,opts),"input retires cached image mask")
reuse.note_events_seen(st,false)
assert(!reuse.should_present(st,opts),"event clear cannot resurrect old image mask")
def again=warm(st,opts)
cached(st,opts,int(again[0]))
opts["terminal_open"]=true
assert(!reuse.should_present(st,opts),"active terminal prevents static cache")
opts["terminal_open"]=false
_=warm(st,opts)

;; Real framebuffer recreation, even if window dimensions haven't changed
;; yet in caller opts, must not load a previous epoch's image.
def int old_epoch=vk.ui_cache_epoch()
assert(vk.notify_window_resize(W+16,H),"request real swapchain recreation")
msleep(150)
assert(reuse.try_present(st,opts,draw_ui),"recreation race draws same acquired frame")
assert(vk.ui_cache_epoch()!=old_epoch && !vk.ui_cache_loaded(),"epoch mismatch selected full clear pass")
assert(int(gfx.renderer_frame_stats().get("draws",0))>0,"actual fallback full UI drawn")
assert(!reuse.should_present(st,opts),"new epoch must warm every image")
def resized=warm(st,opts)
cached(st,opts,int(resized[0]))
opts["win_w"]=W+16
assert(!reuse.should_present(st,opts),"resize invalidates even before renderer recreation")
print("VK-UI-CACHE-OK images="+to_str(gfx.get_swapchain_image_count())+" full_draws="+to_str(first[1])+" cached_draws=0 first="+to_str(first[0])+" revision="+to_str(second[0])+" epoch="+to_str(old_epoch)+"/"+to_str(vk.ui_cache_epoch()))
gfx.shutdown()
