;; Native opt-in Vulkan timestamp and MSAA2 initialization probe.
;; NY_VK_QUEUE_TIMESTAMPS=1 NY_VK_GRAPHICS_TIMING_LOG=1
;; NY_VK_GRAPHICS_STAGE_TRACE=1 NY_VK_VALIDATION=1
use core
use core.os.render as gfx
use core.os.render.backend.vk.compute.queues as queues
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk as vk

assert(gfx.set_backend_type(gfx.BACKEND_VK),"Vulkan")
assert(gfx.init_window(320,240,"timestamps and MSAA2",0,false,false,2),"initialize")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"native GPU")
print("MSAA-REQUESTED",2,"ACTUAL",vks._cfg_msaa)
for i in range(24) {
   assert(gfx.begin_frame_clear(0xff171b24),"begin fresh")
   queues.graphics_mark(0)
   gfx.draw_rect(0.0,0.0,160.0,120.0,0xffff0000)
   queues.graphics_mark(1)
   gfx.draw_rect(160.0,120.0,160.0,120.0,0xff00ff00)
   queues.graphics_mark(2)
   assert(gfx.end_frame(),"submit")
}

vk.wait_idle()
for slot in range(vks.MAX_FRAMES_IN_FLIGHT) {
   queues.graphics_collect(slot)
   def result=queues.graphics_timings(slot)
   assert(float(gfx.renderer_frame_stats().get("gpu_ms",0.0))>0.0,"completed frame time in profiler")
   assert(float(result.get("ns",0.0))>0.0,"completed device timestamp interval")
}

def stage_rows=queues.last_graphics_stages()
assert(stage_rows.len>=2,"completed GPU stage intervals are available to the profiler")
for row in stage_rows { assert(row.len==2 && int(row[0])>=0 && float(row[1])>=0.0,"GPU stage row is [marker, elapsed_ms]") }
assert(gfx.renderer_frame_stats().get("gpu_stages",[]).len>=2,"renderer profiler publishes completed GPU stages")
assert(gfx.shutdown(),"shutdown")
print("GRAPHICS-TIMESTAMP-PROBE-OK")
exit(0)
