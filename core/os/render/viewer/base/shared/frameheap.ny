;; One collection boundary for visible frames and CPU-only simulations.
module core.os.render.viewer.base.shared.frameheap(finish)
use core

;; Young bytes at which a frame waits for a collection instead of leaving it to
;; the background. The background collector rests ten times as long as it
;; worked, two seconds or more after a slow cycle, and a busy scene makes 50 MB
;; a second. A lower value fires before the rest is over, every time: each
;; blocking collection earns the next one, and the game stops for 0.2 s a second.
def int WAIT_BYTES=201326592

fn finish() {
   "Service the active frame collector. Keep a long background cycle from accumulating unbounded pose temporaries."
   if __heap_collect(17)>=WAIT_BYTES { _=__heap_collect(1) }
   else { _=__heap_collect(0) }
}
