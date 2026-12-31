;; Real render-owner texture replacement. Run headless Vulkan with
;; NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_UI_HEADLESS_GUI=1
;; NY_UI_OFFSCREEN_CAPTURE=1 NYTRIX_VK_ALLOW_HEADLESS=1.
;; Set NY_ANIM_TEST_BACKEND=gl to run on an OpenGL window (e.g. Xvfb).
use core
use core.encoding (hex_decode_text)
use core.os (ticks,msleep,file_write,file_remove,temp_dir,pid,env)
use core.os.render as gfx
use core.os.render.viewer.apps.files.preview.panel as panel

fn pixel(int tex,int x,int y) int {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin animation draw")
   gfx.set_ortho_2d(0.0,120.0,80.0,0.0)
   assert(gfx.draw_rect_tex(0.0,0.0,120.0,80.0,tex,1.0,1.0,1.0,1.0),"draw composed texture")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit animation draw")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb["width"])==120 && int(fb["height"])==80,"readback")
   def ptr p=gfx._snapshot_data_ptr(fb["data"])
   assert(p,"readback pixels")
   defer { free(p) }
   load32(p,(y*120+x)*4)&0xffffff
}

fn color_near(int actual,int expected) bool {
   ;; Linear texture filtering at the raster sample center can mix a few
   ;; neighboring channel levels. The CPU fixture checks exact bytes.
   for channel in range(3) {
      def a=(actual>>(channel*8))&255,b=(expected>>(channel*8))&255
      if a-b>8 || b-a>8 { return false }
   }
   true
}

def gif=hex_decode_text("47494638396103000200810000000000ff000000ff000000ff21ff0b4e45545343415045322e30030102000021f90405050000002c00000000030002000002050cc3300c530021f9040d070000002c010000000200010000020204550021f90409090000002c00000100020001000002021c510021f904050b0000002c02000100010001000002025401003b")
def gl=env("NY_ANIM_TEST_BACKEND")=="gl"
assert(gfx.set_backend_type(gl ? gfx.BACKEND_GL : gfx.BACKEND_VK) && gfx.init_window(120,80,"Animation texture probe",0,false,false,1),"real renderer")
defer { gfx.shutdown() }
def file=temp_dir()+"/ny-animated-preview-gpu-"+to_str(pid())+".gif"
assert(is_ok(file_write(file,gif)),"GIF fixture")
defer { _=file_remove(file) }
def host=panel.create(),p=host["preview"]
defer { panel.close(host) }
panel.request(host,file)
def deadline=ticks()+10000000000
while p["result"].len==0 && ticks()<deadline {
   panel.prepare(host,false,0)
   msleep(2)
}

assert(p["result"].get("animation",{}).get("frame_count")==4,"real GIF worker")
panel.prepare(host,true,1000000000)
def tex=int(p["texture"])
assert(tex>0 && gfx.texture_size(tex)==[3,2],"private animation texture")
assert(color_near(pixel(tex,100,20),0x0000ff),"frame one red")
panel.prepare(host,true,1050000000)
assert(int(p["texture"])==tex && color_near(pixel(tex,100,20),0x00ff00),"same texture, frame two green")
assert(panel.animation_toggle(host),"pause playback")
panel.prepare(host,true,3000000000)
assert(color_near(pixel(tex,100,20),0x00ff00) && !panel.animation_active(host),"pause freezes real GPU texture")
assert(panel.animation_step(host,1),"step third frame")
panel.prepare(host,true,3000000000)
assert(int(p["texture"])==tex && color_near(pixel(tex,20,60),0xff0000) && color_near(pixel(tex,100,20),0x0000ff),"step + previous disposal")
p["pictureView"]["alpha"]=true
panel.prepare(host,true,3000000000)
def alpha=int(p["pictureView"]["alphaTexture"])
assert(alpha>0 && color_near(pixel(alpha,20,60),0xffffff),"initial alpha texture")
assert(panel.animation_step(host,1),"step fourth frame")
panel.prepare(host,true,3000000000)
assert(int(p["texture"])==tex && int(p["pictureView"]["alphaTexture"])==alpha,"reuse both GPU handles")
assert(color_near(pixel(alpha,20,60),0) && color_near(pixel(alpha,100,60),0xffffff),"background disposal updates alpha texture")
panel.close(host)
assert(gfx.texture_size(tex)==[0,0] && gfx.texture_size(alpha)==[0,0],"close releases both GPU textures")
print(gl ? "FILES-ANIMATION-GL-OK" : "FILES-ANIMATION-VULKAN-OK")
