;; CPU-only regression of the same generation claims used immediately before
;; shader compilation. No device, shader compiler or Vulkan queues required.
use core
use core.os.render.backend.vk.geometry.tasks as tasks
use core.os.render.backend.vk.depth as depth
use core.os.render.backend.vk.state as vk

assert(!tasks.available(),"CPU-only lifecycle probe")
def int mesh_generation=tasks.generation()
def int first=depth.task_generation()
assert(!tasks._hiz_can_claim(first+1,first,true),"generation change cannot replace a resident pipeline outside idle retirement")
assert(tasks._claim_hiz_attempt(first,false),"ordinary first build can attempt")
assert(tasks._claim_hiz_attempt(first,true),"DAG first build independently can attempt")

;; Simulate shader/pipeline creation returning failure after its claim.
;; No pipeline handles are published, exactly as with a missing shader.
for i in range(1000) {
   assert(!tasks._claim_hiz_attempt(first,false),"ordinary failure is memoized")
   assert(!tasks._claim_hiz_attempt(first,true),"DAG failure is memoized")
}

assert(tasks._hiz_request_pending(false) && tasks._hiz_request_pending(true),"both failed requests retained for resize")
assert(!tasks._hiz_access_ready(first,0),"failed variants cannot consume depth")

;; The renderer uses these hooks on either side of replacing depth storage
;; at device idle. With no native allocations, this is a CPU-only transition.
tasks.depth_release_idle()
depth.release()
def int second=depth.task_generation()
assert(second!=first,"new depth generation")
tasks.depth_rebuild_idle()
assert(tasks.generation()==mesh_generation,"resize preserves uploaded mesh generation")
assert(tasks._hiz_request_pending(false) && tasks._hiz_request_pending(true),"resize retains requested variants")
assert(tasks._claim_hiz_attempt(second,true),"DAG can retry after resize")
assert(tasks._claim_hiz_attempt(second,false),"ordinary can retry after resize")
assert(!tasks._claim_hiz_attempt(second,true) && !tasks._claim_hiz_attempt(second,false),"one retry per resized generation")

;; First activation by a lazy upload during recording must not consume a
;; previous capture in the same frame (it may lack the task-read barrier).
vk.set_frame_open(true)
def int frame=int(vk._total_frames)
tasks._enable_hiz_access(second)
assert(!tasks._hiz_access_ready(second,frame),"same-frame lazy activation fails open")
assert(tasks._hiz_access_ready(second,frame+1),"next frame eligible")
assert(!tasks._hiz_access_ready(first,frame+1),"old depth generation ineligible")
tasks._enable_hiz_access(second)
assert(!tasks._hiz_access_ready(second,frame),"second variant cannot bypass lazy activation guard")
vk.set_frame_open(false)
tasks.depth_release_idle()
depth.release()
def int third=depth.task_generation()
assert(!tasks._hiz_access_ready(second,frame+1),"retired access no longer eligible")
assert(tasks._claim_hiz_attempt(third,false) && tasks._claim_hiz_attempt(third,true),"second resize permits independent retries")
tasks._enable_hiz_access(third)
assert(tasks._hiz_access_ready(third,frame),"idle activation can consume next real capture")
tasks.shutdown()
assert(!tasks._hiz_request_pending(false) && !tasks._hiz_request_pending(true),"full shutdown forgets old requests")
assert(tasks.generation()!=mesh_generation,"full shutdown invalidates mesh resources")
assert(!tasks._hiz_access_ready(third,frame),"shutdown retires access")
assert(tasks._claim_hiz_attempt(third,false) && tasks._claim_hiz_attempt(third,true),"new device lifecycle can attempt again")
tasks.shutdown()
print("HIZ-TASK-LIFECYCLE-OK 2000 suppressed retries, two generation transitions, late activation, shutdown")
