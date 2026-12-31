;; Dump the real startup lockup animation as deterministic PNG frames.
;; Run offscreen without a display server:
;;   env -u DISPLAY -u WAYLAND_DISPLAY -u WAYLAND_SOCKET \
;;   NY_UI_BACKEND=none NY_UI_HEADLESS=1 NYTRIX_VK_ALLOW_HEADLESS=1 \
;;   NY_UI_RENDER_FALLBACK=0 NY_BOOT_FRAMES=build/boot-frames \
;;   <this binary>
;; Every frame seeks straight to its own timestamp; nothing waits for the
;; animation to play in real time.
use core
use core.common as common
use core.os (run)
use core.os.render as gfx
use core.os.render.viewer.base.boot as boot
use core.os.render.viewer.base.host.batch as batch
use core.os.render.viewer.film.recorder as rec

def str dir=common.env_trim("NY_BOOT_FRAMES")

if dir.len==0 { dir="build/boot-frames" }
def int width=common.env_int_clamped("NY_BOOT_WIDTH",1600,16,8192)
def int height=common.env_int_clamped("NY_BOOT_HEIGHT",900,16,8192)
def int count=common.env_int_clamped("NY_BOOT_FRAME_COUNT",36,1,100000)
assert(run("mkdir",["-p",dir])==0,"create boot frame directory")
def dict session=rec.open({"dir":dir,"width":width,"height":height,"fps":30.0,"prefix":"frame"})
defer { rec.close(session) }
assert(boot.prepare(),"boot artwork")
defer { boot.release() }
batch.set_packet_recording(true)
defer { batch.set_packet_recording(false) batch.shutdown() }
for i in range(count) {
   _=rec.lock_at(session,rec.frame_time(session,i))
   batch.queue_begin_frame(gfx.BLACK)
   batch.queue_ortho(0.0,float(session["width"]),float(session["height"]),0.0)
   boot.draw_in(rec.frame_time(session,i)*1000.0,float(session["width"]),float(session["height"]))
   batch.queue_frame_capture()
   batch.queue_end_frame()
   def packet=batch.take_frame()
   assert(batch.draw_frame(packet)>=0,"render boot frame "+to_str(i))
   batch.release_frame(packet)
   assert(rec.capture_index(session,i),"save boot frame "+to_str(i))
}

print("BOOT-FRAMES-OK",session["width"],session["height"],session["captured"],session["backend"])
