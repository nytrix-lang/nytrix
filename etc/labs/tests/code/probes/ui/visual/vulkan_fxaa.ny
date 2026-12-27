;; Native framebuffer oracle, no mock renderer:
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/vulkan_fxaa.ny
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk.effects.fxaa as fxaa
use core.os.render.backend.vk.state as vks

def int W = 160
def int H = 120
def int BLACK = gfx.color_pack(0.0,0.0,0.0,1.0)
def int WHITE = gfx.color_pack(1.0,1.0,1.0,1.0)
def int GREEN = gfx.color_pack(0.0,1.0,0.0,1.0)
def int RED = gfx.color_pack(1.0,0.0,0.0,1.0)
def bool MSAA_TEST = common.env_truthy("NY_FXAA_TEST_MSAA")

fn render(bool filter) ptr {
   fxaa.set_enabled(filter)
   assert(gfx.begin_frame_clear(gfx.BLACK), "begin native scene")
   gfx.set_ortho_2d(0.0,float(W),0.0,float(H))
   gfx.set_unlit(true)
   ;; A hard diagonal scene silhouette, plus deliberately asymmetric color
   ;; landmarks to detect a flipped capture or incorrect viewport mapping.
   gfx.draw_triangle([20.0,20.0,0.0],[128.0,82.0,0.0],[20.0,98.0,0.0],gfx.WHITE)
   gfx.draw_rect_fast(4.0,4.0,12.0,12.0,GREEN)
   gfx.draw_rect_fast(140.0,96.0,12.0,12.0,RED)
   ;; A lone bright sample has no directional gradient.
   gfx.draw_rect_fast(75.0,12.0,1.0,1.0,WHITE)
   assert(fxaa.apply() == (filter && !MSAA_TEST), "real pass follows the opt-in on supported targets")
   ;; An opaque high-contrast UI checker must remain identical with FXAA on.
   gfx.set_ortho_2d(0.0,float(W),0.0,float(H))
   gfx.set_unlit(true)
   gfx.draw_rect_fast(132.0,4.0,24.0,24.0,BLACK)
   for y in range(4) {
      for x in range(4) {
         if ((x+y)&1)==0 { gfx.draw_rect_fast(132.0+float(x)*6.0,4.0+float(y)*6.0,6.0,6.0,WHITE) }
      }
   }
   gfx.request_frame_capture()
   assert(gfx.end_frame(), "submit scene and crisp UI")
   def fb = gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width",0)) == W && int(fb.get("height",0)) == H, "native capture extent")
   def ptr pixels = gfx._snapshot_data_ptr(fb.get("data",0))
   assert(pixels,"native pixel data")
   pixels
}

gfx.set_backend_type(gfx.BACKEND_VK)
assert(gfx.init_window(W,H,"FXAA framebuffer regression",0,false,false,MSAA_TEST ? 4 : 1),"initialize offscreen Vulkan")
assert(gfx.vk_available(),"real Vulkan, no mock fallback")
assert(MSAA_TEST ? int(vks._cfg_msaa) == 4 && !fxaa.supported() : fxaa.supported(), "requested native target and FXAA compatibility")
def ptr raw = render(false)
def ptr aa = render(true)
def ptr warm = render(true)
def ptr again = render(false)
mut int softened = 0
mut int changed = 0
mut int flat_changes = 0
mut int overlay_changes = 0
mut int overlay_white = 0
mut int overlay_black = 0
mut int changed_when_off = 0

;; Y-down orthographic projection and native readback may use different row
;; order. Identify the UI corner from its white checker on the raw frame.
mut int top_white = 0
mut int bottom_white = 0
for y in range(4,28) {
   for x in range(132,156) {
      if load8(raw,(y*W+x)*4) > 250 { top_white += 1 }
      if load8(raw,((H-1-y)*W+x)*4) > 250 { bottom_white += 1 }
   }
}

def bool flipped = bottom_white > top_white
for y in range(H) {
   for x in range(W) {
      def sy = flipped ? H-1-y : y
      def int at = (sy*W+x)*4
      def int a = load8(raw,at)
      def int b = load8(aa,at)
      if load8(warm,at)!=b { assert(false,"repeat resolve agrees with first capture") }
      def bool same = int(abs(a-b)) <= 1 && int(abs(load8(raw,at+1)-load8(aa,at+1))) <= 1 && int(abs(load8(raw,at+2)-load8(aa,at+2))) <= 1
      if !same { changed += 1 }
      if x>=132 && x<156 && y>=4 && y<28 {
         if !same { overlay_changes += 1 }
         if a>250 { overlay_white += 1 }
         if a<5 { overlay_black += 1 }
      }
      ;; These rectangles are well inside the flat scene/background.
      if ((x>=32 && x<48 && y>=52 && y<65) || (x>=90 && x<110 && y>=10 && y<20)) && !same { flat_changes += 1 }
      if x>=20 && x<128 && y>=20 && y<98 && (a<5 || a>250) && b>5 && b<250 { softened += 1 }
      if load8(raw,at)!=load8(again,at) || load8(raw,at+1)!=load8(again,at+1) || load8(raw,at+2)!=load8(again,at+2) { changed_when_off += 1 }
   }
}

print(["FXAA pixels",changed,softened,flat_changes,overlay_changes,overlay_white,overlay_black,changed_when_off])

if MSAA_TEST {
   assert(changed == 0 && softened == 0,"unsupported multisample target remains unchanged")
} else {
   def int dot=((flipped ? H-1-12 : 12)*W+75)*4
   assert(load8(raw,dot)>250 && load8(aa,dot)>150 && load8(aa,dot)<245,"isolated highlights soften without disappearing")
   assert(softened>40 && changed>40 && changed<W*H/4,"FXAA changes hard edges, not the entire framebuffer")
}

assert(flat_changes==0,"flat scene stays unchanged")
assert(overlay_changes==0 && overlay_white>200 && overlay_black>200,"UI is crisp and unaffected")
assert(changed_when_off==0,"disabling restores original scene exactly")
def int green = ((flipped ? H-1-10 : 10)*W+10)*4
def int red = ((flipped ? H-1-102 : 102)*W+146)*4
assert(load8(raw,green)<5 && load8(raw,green+1)>250 && load8(aa,green)<5 && load8(aa,green+1)>250,"green landmark keeps location and channels")
assert(load8(raw,red)>250 && load8(raw,red+1)<5 && load8(aa,red)>250 && load8(aa,red+1)<5,"red landmark keeps location and channels")
free(raw,aa,warm,again)
fxaa.release()
gfx.shutdown()
print(MSAA_TEST ? "VULKAN-FXAA-MSAA-NOOP-OK" : "VULKAN-FXAA-PIXELS-OK")
