;; Independent Vulkan compute and transfer queues, per-frame command buffers,
;; fences and optional graphics-consumer semaphores. Submission is render-thread
;; owned. A copy lane can use a spare compute/transfer-capable queue when the
;; device has no dedicated transfer family.
module core.os.render.backend.vk.compute.queues(plan_queues,timestamp_extension,init,release,available,queue_family,queue_handle,share_buffer,begin,submit,wait,timings,semaphore,wait_stage,mark_graphics_submitted,retire_graphics,stats,submissions,graphics_dependencies,graphics_begin,graphics_end,graphics_collect,graphics_timings,graphics_mark,last_graphics_ms,last_graphics_stages,last_recording_stages)
use core
use core.os (monotonic_ns)
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device,_graphics_queue,_graphics_family_index,_current_frame,_current_frame_cb,_frame_open)
use core.common as common

#if comptime { os() != "web" } {
   extern "" {
      fn vkCreateQueryPool(ptr dev,ptr ci,ptr al,ptr out) i32
      fn vkDestroyQueryPool(ptr dev,?handle pool,ptr al)
      fn vkCmdResetQueryPool(ptr cb,?handle pool,u32 first,u32 count)
      fn vkCmdWriteTimestamp(ptr cb,u32 stage,?handle pool,u32 query)
      fn vkGetQueryPoolResults(ptr dev,?handle pool,u32 first,u32 count,u64 size,ptr data,u64 stride,u32 flags) i32
   }
} #else {
   fn vkCreateQueryPool(any _dev, any _ci, any _al, any _out) i32 { 0 }
   fn vkDestroyQueryPool(any _dev, any _pool, any _al) {}
   fn vkCmdResetQueryPool(any _cb, any _pool, any _first, any _count) {}
   fn vkCmdWriteTimestamp(any _cb, any _stage, any _pool, any _query) {}
   fn vkGetQueryPoolResults(any _dev, any _pool, any _first, any _count, any _size, any _data, any _stride, any _flags) i32 { 0 }
} #endif

;; Lane layout: queue, pool, slots, family/index/bits/family queue count,
;; slot count, submission count, graphics dependency count, two sharing
;; family indices, then 72 bytes of render-thread-owned begin/submit scratch.
;; Distinct private names avoid collisions with render modules.
mut ?ptr _async_compute_lane=0
mut ?ptr _async_transfer_lane=0
mut f64 _async_timestamp_period=0.0
mut bool _async_calibrated_timestamps=false
mut bool _async_timestamp_enabled=false
mut ?ptr _async_graphics_queries=0
mut int _async_graphics_query_count=0
mut int _async_graphics_timestamp_bits=0
mut f64 _last_graphics_ms=0.0
mut bool _async_graphics_log=false
mut bool _async_graphics_stages=false
mut int _async_graphics_sequence=0
mut list _last_recording_ms=[]
mut list _last_graphics_stage_ms=[]

;; Slot layout: command buffer, fence, semaphore, state, consumer stage, query pool,
;; timestamp start/end, result validity. State 0 idle, 1 recording,
;; 2 independent submission pending, 3 signal pending graphics submit,
;; 4 graphics submitted (retire after the graphics fence completes).
def SLOT_BYTES=64

;; Queries 0/1 bracket the frame. Marker IDs identify boundaries, not
;; chronology. Keep order and host timestamps in the same fence-owned slot.
def GRAPHICS_MARK_COUNT=14
def FRAME_SEQUENCE=32+8*GRAPHICS_MARK_COUNT
def ORDER_COUNT=FRAME_SEQUENCE+8
def ORDER_IDS=ORDER_COUNT+4
def HOST_BEGIN=176 ;; aligned after the 14 marker IDs
def GRAPHICS_QUERY_BYTES=HOST_BEGIN+8*(GRAPHICS_MARK_COUNT+2)

fn _queue_info(ptr ci,int family,int count,ptr priorities) {
   store32(ci,VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,0)
   store32(ci,family,20)
   store32(ci,count,24)
   store64_h(ci,priorities,32)
}

fn plan_queues(ptr props,int count,int graphics,int present,ptr priorities,ptr infos,bool allow=true,bool allow_compute=true,bool allow_copy=true) list {
   "Fill LP64 VkDeviceQueueCreateInfo[4] and 3 priorities. Return device queue plan for graphics/present, independent compute and copy."
   ;; [infoCount, computeFamily, index, timestampBits, familyQueueCount,
   ;;  copyFamily, index, timestampBits, familyQueueCount, graphicsBits]
   memset(infos,0,160)
   for i in range(3) { store32(priorities,0x3f800000,i*4) }
   mut int family=-1
   mut int index=-1
   if allow && allow_compute {
      ;; Prefer a compute-only family; do not share the presentation queue.
      for i in range(count) {
         def int flags=load32(props,i*24)
         def int n=load32(props,i*24+4)
         if (flags&2)!=0 && (flags&1)==0 && n>(i==present ? 1 : 0) {
            family=i
            index=i==present ? 1 : 0
            break
         }
      }
      if family<0 && (load32(props,graphics*24)&2)!=0 && load32(props,graphics*24+4)>1 {
         family=graphics
         index=1
      }
      if family<0 {
         for i in range(count) {
            def int n=load32(props,i*24+4)
            if i!=graphics && (load32(props,i*24)&2)!=0 && n>(i==present ? 1 : 0) {
               family=i
               index=i==present ? 1 : 0
               break
            }
         }
      }
   }
   mut int copy_family=-1, copy_index=-1, copy_rank=4
   if allow && allow_copy {
      for i in range(count) {
         def int flags=load32(props,i*24), n=load32(props,i*24+4)
         ;; Graphics and compute families also implicitly support transfer.
         if (flags&7)==0 { continue }
         mut int spare=(i==graphics || i==present) ? 1 : 0
         if i==family { spare=max(spare,index+1) }
         if spare>=n { continue }
         def int rank=(flags&3)==0 ? 0 : ((flags&1)==0 ? 1 : 2)
         if rank<copy_rank { copy_family=i copy_index=spare copy_rank=rank }
      }
   }
   mut int n=0
   for i in range(count) {
      mut int needed=(i==graphics || i==present) ? 1 : 0
      if i==family { needed=max(needed,index+1) }
      if i==copy_family { needed=max(needed,copy_index+1) }
      if needed>0 { _queue_info(infos+n*40,i,needed,priorities) n+=1 }
   }
   [n,family,index,family>=0 ? int(load32(props,family*24+8)) : 0,family>=0 ? int(load32(props,family*24+4)) : 0,
      copy_family,copy_index,copy_family>=0 ? int(load32(props,copy_family*24+8)) : 0,
      copy_family>=0 ? int(load32(props,copy_family*24+4)) : 0,int(load32(props,graphics*24+8))]
}

fn timestamp_extension(any physical) str {
   ;; A calibrated timestamp extension places all vkCmdWriteTimestamp results
   ;; in the same monotonic device time domain, including across queues.
   if !physical || !common.env_truthy("NY_VK_QUEUE_TIMESTAMPS") { return "" }
   def ptr p=zalloc(4)
   if !p { return "" }
   defer { free(p) }
   if enumerate_device_extension_properties(physical,p,0)!=0 { return "" }
   def int n=load32(p,0)
   if n<1 || n>4096 { return "" }
   def ptr ext=zalloc(n*260)
   if !ext { return "" }
   defer { free(ext) }
   if enumerate_device_extension_properties(physical,p,ext)!=0 { return "" }
   def str khr="VK_KHR_calibrated_timestamps", extension="VK_EXT_calibrated_timestamps"
   mut bool found_ext=false
   for i in range(int(load32(p,0))) {
      if memcmp(ext+i*260,cstr(khr),khr.len+1)==0 { return khr }
      if memcmp(ext+i*260,cstr(extension),extension.len+1)==0 { found_ext=true }
   }
   found_ext ? extension : ""
}

fn _lane(bool transfer) ptr { transfer ? _async_transfer_lane : _async_compute_lane }

fn available(bool transfer=false) bool { bool(_lane(transfer)) }

fn queue_family(bool transfer=false) int { def ptr lane=_lane(transfer) lane ? int(load32(lane,24)) : -1 }

fn queue_handle(bool transfer=false) ?handle { def ptr lane=_lane(transfer) lane ? load64_h(lane,0) : 0 }

fn _slot(ptr lane,int slot) ptr {
   if !lane || slot<0 || slot>=int(load32(lane,40)) { return 0 }
   def ptr slots=load64(lane,16)
   slots ? slots+slot*SLOT_BYTES : 0
}

fn _timestamp_pool(ptr p,ptr out,int count=2) {
   memset(p,0,64)
   store32(p,11,0) ;; VK_STRUCTURE_TYPE_QUERY_POOL_CREATE_INFO
   store32(p,2,20) ;; VK_QUERY_TYPE_TIMESTAMP
   store32(p,count,24)
   if vkCreateQueryPool(_device,p,0,out)!=0 { store64_h(out,0,0) }
}

fn _release_lane(ptr lane) {
   if !lane { return }
   def ptr slots=load64(lane,16)
   if _device && slots {
      for i in range(int(load32(lane,40))) {
         def ptr s=_slot(lane,i)
         def ?handle f=load64_h(s,8), sem=load64_h(s,16), q=load64_h(s,32)
         if f { destroy_fence(_device,f,0) }
         if sem { destroy_semaphore(_device,sem,0) }
         if q { vkDestroyQueryPool(_device,q,0) }
      }
   }
   def ?handle pool=load64_h(lane,8)
   if _device && pool { destroy_command_pool(_device,pool,0) }
   if slots { free(slots) }
   free(lane)
}

fn release() {
   ;; Renderer calls this after vkDeviceWaitIdle (or before any submissions).
   _release_lane(_async_compute_lane)
   _release_lane(_async_transfer_lane)
   _async_compute_lane=0 _async_transfer_lane=0
   if _async_graphics_queries {
      if _device {
         for i in range(_async_graphics_query_count) {
            def ?handle q=load64_h(_async_graphics_queries+i*GRAPHICS_QUERY_BYTES,0)
            if q { vkDestroyQueryPool(_device,q,0) }
         }
      }
      free(_async_graphics_queries)
      _async_graphics_queries=0
   }
   _async_graphics_query_count=0 _async_graphics_timestamp_bits=0
   _last_graphics_ms=0.0
   _async_graphics_log=false _async_graphics_stages=false _async_graphics_sequence=0
   _last_recording_ms=[]
   _last_graphics_stage_ms=[]
   _async_timestamp_period=0.0 _async_calibrated_timestamps=false _async_timestamp_enabled=false
}

fn _init_slots(ptr lane,int count,ptr p) bool {
   def ptr slots=zalloc(count*SLOT_BYTES)
   if !slots { return false }
   store64_h(lane,slots,16)
   store32(lane,count,40)
   memset(p,0,64)
   store32(p,VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,0)
   store32(p,2,16)
   store32(p,load32(lane,24),20)
   if create_command_pool(_device,p,0,lane+8)!=0 { return false }
   for i in range(count) {
      def ptr s=_slot(lane,i)
      memset(p,0,64)
      store32(p,VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,0)
      store64_h(p,load64_h(lane,8),16)
      store32(p,1,28)
      if allocate_command_buffers(_device,p,s)!=0 { return false }
      memset(p,0,64)
      store32(p,VK_STRUCTURE_TYPE_FENCE_CREATE_INFO,0)
      if create_fence(_device,p,0,s+8)!=0 { return false }
      store32(p,VK_STRUCTURE_TYPE_SEMAPHORE_CREATE_INFO,0)
      if create_semaphore(_device,p,0,s+16)!=0 { return false }
      if _async_timestamp_enabled && load32(lane,32)>0 && _async_timestamp_period>0.0 { _timestamp_pool(p,s+32) }
   }
   true
}

fn _init_lane(list plan,int off,int count,ptr p) ptr {
   def int family=plan[off], index=plan[off+1]
   if family<0 { return 0 }
   def ptr lane=zalloc(136)
   if !lane { return 0 }
   store32(lane,family,24) store32(lane,index,28)
   store32(lane,plan[off+2],32) store32(lane,plan[off+3],36)
   store32(lane,_graphics_family_index,52) store32(lane,family,56)
   get_device_queue(_device,family,index,lane)
   def ?handle queue=load64_h(lane,0)
   if !queue || queue==_graphics_queue || !_init_slots(lane,count,p) {
      _release_lane(lane)
      return 0
   }
   lane
}

fn init(list plan,any physical,int count,bool calibrated=false) bool {
   if !_device || count<1 { return false }
   def ptr p=zalloc(1024)
   if !p { return false }
   defer { free(p) }
   get_physical_device_properties(physical,p)
   ;; LP64 VkPhysicalDeviceProperties.limits.timestampPeriod (nanoseconds).
   _async_timestamp_period=load32_f32(p,720)
   _async_calibrated_timestamps=calibrated
   _async_timestamp_enabled=common.env_truthy("NY_VK_QUEUE_TIMESTAMPS")
   _async_graphics_log=_async_timestamp_enabled && common.env_truthy("NY_VK_GRAPHICS_TIMING_LOG")
   _async_graphics_stages=_async_timestamp_enabled && common.env_truthy("NY_VK_GRAPHICS_STAGE_TRACE")
   _async_compute_lane=_init_lane(plan,1,count,p)
   _async_transfer_lane=_init_lane(plan,5,count,p)
   if queue_handle(true) && queue_handle(true)==queue_handle() {
      _release_lane(_async_transfer_lane) _async_transfer_lane=0
   }
   def bool graphics_ts_on = _async_timestamp_enabled || !common.env_present("NY_VK_GPU_TIMESTAMPS") || common.env_truthy("NY_VK_GPU_TIMESTAMPS")
   if graphics_ts_on && int(plan[9])>0 && _async_timestamp_period>0.0 {
      _async_graphics_queries=zalloc(count*GRAPHICS_QUERY_BYTES)
      if _async_graphics_queries {
         _async_graphics_timestamp_bits=plan[9]
         _async_graphics_query_count=count
         for i in range(count) { _timestamp_pool(p,_async_graphics_queries+i*GRAPHICS_QUERY_BYTES,_async_graphics_stages ? 2+GRAPHICS_MARK_COUNT : 2) }
      }
   }
   if _async_trace_enabled() { print("[vk:async]",stats()) }
   available() || available(true)
}

fn share_buffer(ptr info,bool transfer=false) bool {
   "Configure concurrent sharing between graphics and the chosen lane. A semaphore dependency is still required."
   def ptr lane=_lane(transfer)
   if !lane || !info { return false }
   if int(load32(lane,24))!=_graphics_family_index {
      store32(info,1,36) ;; VK_SHARING_MODE_CONCURRENT
      store32(info,2,40)
      store64_h(info,lane+52,48)
   }
   true
}

mut int _async_trace_cached = -1

fn _async_trace_enabled() bool {
   if _async_trace_cached < 0 { _async_trace_cached = common.env_truthy("NY_VK_ASYNC_COMPUTE_TRACE") ? 1 : 0 }
   _async_trace_cached == 1
}

fn wait(int slot,bool transfer=false) bool {
   def ptr s=_slot(_lane(transfer),slot)
   if !s { return false }
   def int state=load32(s,24)
   if state==0 { return true }
   if state==1 { return false }
   if wait_for_fences(_device,1,s+8,1,5_000_000_000)!=0 { return false }
   def ?handle q=load64_h(s,32)
   if q && load32(s,56)==0 {
      if vkGetQueryPoolResults(_device,q,0,2,16,s+40,8,1)==0 {
         store32(s,1,56)
         if _async_trace_enabled() { print("[vk:async] GPU timestamps",transfer ? "copy" : "compute",timings(slot,transfer)) }
      }
   }
   if state==2 { store32(s,0,24) }
   true
}

fn begin(int slot,bool transfer=false) ?handle {
   "Begin an independent compute or copy command buffer for this slot."
   def ptr lane=_lane(transfer), s=_slot(lane,slot)
   if !s { return 0 }
   if load32(s,24)==2 && !wait(slot,transfer) { return 0 }
   if load32(s,24)!=0 { return 0 }
   def cb=load64(s,0)
   if reset_command_buffer(cb,0)!=0 { return 0 }
   def ptr p=lane+64
   memset(p,0,32)
   store32(p,VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,0)
   store32(p,1,16)
   if begin_command_buffer(cb,p)!=0 { return 0 }
   store32(s,1,24)
   store32(s,0,56)
   def ?handle q=load64_h(s,32)
   if q { vkCmdResetQueryPool(cb,q,0,2) vkCmdWriteTimestamp(cb,1,q,0) }
   cb
}

fn submit(int slot,bool signal_graphics=false,bool transfer=false,int consumer_stage=0x10000) bool {
   "Submit without host wait. Default graphics wait covers all commands; specify the first consuming stage when known."
   def ptr lane=_lane(transfer), s=_slot(lane,slot)
   if !s || load32(s,24)!=1 || (signal_graphics && consumer_stage==0) { return false }
   def ptr p=lane+64
   memset(p,0,72)
   def cb=load64(s,0)
   def ?handle q=load64_h(s,32)
   if q { vkCmdWriteTimestamp(cb,0x2000,q,1) }
   store32(s,0,24)
   if end_command_buffer(cb)!=0 || reset_fences(_device,1,s+8)!=0 { return false }
   store32(p,VK_STRUCTURE_TYPE_SUBMIT_INFO,0)
   store32(p,1,40)
   store64_h(p,s,48)
   if signal_graphics { store32(p,1,56) store64_h(p,s+16,64) }
   if queue_submit(queue_handle(transfer),1,p,load64_h(s,8))!=0 { return false }
   store32(s,signal_graphics ? 3 : 2,24)
   store32(s,signal_graphics ? consumer_stage : 0,28)
   store32(lane,int(load32(lane,44))+1,44)
   true
}

fn semaphore(int slot,bool transfer=false) ?handle {
   def ptr s=_slot(_lane(transfer),slot)
   if !s || load32(s,24)!=3 { return 0 }
   load64_h(s,16)
}

fn wait_stage(int slot,bool transfer=false) int {
   def ptr s=_slot(_lane(transfer),slot)
   s && load32(s,24)==3 ? int(load32(s,28)) : 0
}

fn mark_graphics_submitted(int slot,bool transfer=false) {
   def ptr lane=_lane(transfer), s=_slot(lane,slot)
   if s && load32(s,24)==3 {
      store32(s,4,24)
      store32(lane,int(load32(lane,48))+1,48)
   }
}

fn submissions(bool transfer=false) int { def ptr lane=_lane(transfer) lane ? int(load32(lane,44)) : 0 }

fn graphics_dependencies(bool transfer=false) int { def ptr lane=_lane(transfer) lane ? int(load32(lane,48)) : 0 }

fn _retire_lane(int slot,bool transfer) bool {
   def ptr s=_slot(_lane(transfer),slot)
   if !s { return true }
   if load32(s,24)==4 {
      if !wait(slot,transfer) { return false }
      store32(s,0,24)
   }
   load32(s,24)==0
}

fn retire_graphics(int slot) bool {
   "Call only after the consuming graphics submission's fence completed."
   def bool compute=_retire_lane(slot,false), copy=_retire_lane(slot,true)
   graphics_collect(slot)
   compute && copy
}

fn _interval_ticks(int start,int end,int bits) int {
   mut int elapsed=end-start
   if bits<64 { elapsed=elapsed&((1<<bits)-1) }
   elapsed
}

fn _interval_ns(int start,int end,int bits) f64 {
   float(_interval_ticks(start,end,bits))*_async_timestamp_period
}

fn _interval(int start,int end,int bits) dict {
   def int elapsed=_interval_ticks(start,end,bits)
   {"start":start,"end":end,"ticks":elapsed,"ns":float(elapsed)*_async_timestamp_period}
}

fn timings(int slot,bool transfer=false) dict {
   def ptr lane=_lane(transfer), s=_slot(lane,slot)
   if !s || load32(s,56)==0 { return {} }
   _interval(load64_h(s,40),load64_h(s,48),load32(lane,32))
}

fn _graphics_query(int slot) ptr {
   if !_async_graphics_queries || slot<0 || slot>=_async_graphics_query_count { return 0 }
   _async_graphics_queries+slot*GRAPHICS_QUERY_BYTES
}

fn graphics_begin(any cb,int slot) {
   def ptr p=_graphics_query(slot)
   if !p { return }
   def ?handle q=load64_h(p,0)
   if !q { return }
   store32(p,1,24) store32(p,0,28)
   _async_graphics_sequence+=1
   store64_i(p,_async_graphics_sequence,FRAME_SEQUENCE)
   vkCmdResetQueryPool(cb,q,0,_async_graphics_stages ? 2+GRAPHICS_MARK_COUNT : 2)
   if _async_graphics_stages {
      store32(p,0,ORDER_COUNT)
      store64_i(p,monotonic_ns(),HOST_BEGIN)
   }
   vkCmdWriteTimestamp(cb,1,q,0)
}

fn graphics_mark(int phase) {
   "Opt-in queue-progress boundary. No waits, allocation, or output here."
   if !_async_graphics_stages || !_frame_open || phase<0 || phase>=GRAPHICS_MARK_COUNT { return }
   def ptr p=_graphics_query(_current_frame)
   if !p || load32(p,24)!=1 || !_current_frame_cb { return }
   def int mask=load32(p,28), bit=1<<phase
   if (mask&bit)!=0 { return }
   vkCmdWriteTimestamp(_current_frame_cb,0x2000,load64_h(p,0),2+phase)
   def int index=load32(p,ORDER_COUNT)
   store8(p,phase,ORDER_IDS+index)
   store64_i(p,monotonic_ns(),HOST_BEGIN+8*(index+1))
   store32(p,index+1,ORDER_COUNT)
   store32(p,mask|bit,28)
}

fn graphics_end(any cb,int slot) {
   def ptr p=_graphics_query(slot)
   if !p || load32(p,24)!=1 { return }
   vkCmdWriteTimestamp(cb,0x2000,load64_h(p,0),1)
   if _async_graphics_stages { store64_i(p,monotonic_ns(),HOST_BEGIN+8*(GRAPHICS_MARK_COUNT+1)) }
   store32(p,2,24)
}

fn graphics_collect(int slot) {
   "Collect only after the associated graphics fence completed."
   def ptr p=_graphics_query(slot)
   if !p || load32(p,24)!=2 { return }
   if vkGetQueryPoolResults(_device,load64_h(p,0),0,2,16,p+8,8,1)!=0 { return }
   store32(p,3,24)
   def int start=load64_h(p,8), finish=load64_h(p,16)
   def f64 ns=_interval_ns(start,finish,_async_graphics_timestamp_bits)
   _last_graphics_ms=ns/1000000.0
   _last_recording_ms=[]
   _last_graphics_stage_ms=[]
   if _async_graphics_stages {
      def int count=load32(p,ORDER_COUNT)
      mut int previous=start,host=load64_i(p,HOST_BEGIN)
      for index in range(count+1) {
         def bool tail=index==count
         def int phase=tail ? GRAPHICS_MARK_COUNT : load8(p,ORDER_IDS+index)
         mut int current=finish
         if !tail {
            def ptr dst=p+32+phase*8
            if vkGetQueryPoolResults(_device,load64_h(p,0),2+phase,1,8,dst,8,1)!=0 {
               ;; A missing boundary invalidates the adjacent spans.
               _last_graphics_stage_ms=[]
               _last_recording_ms=[]
               break
            }
            current=load64_h(dst,0)
         }
         def int now=load64_i(p,HOST_BEGIN+8*(tail ? GRAPHICS_MARK_COUNT+1 : index+1))
         _last_recording_ms=_last_recording_ms.append(float(now-host)/1000000.0)
         _last_graphics_stage_ms=_last_graphics_stage_ms.append([phase,_interval_ns(previous,current,_async_graphics_timestamp_bits)/1000000.0])
         previous=current
         host=now
      }
   }
   if _async_graphics_log {
      def int sequence=load64_i(p,FRAME_SEQUENCE)
      print("[gpu:frame]",sequence,slot,ns)
      if _async_graphics_stages {
         for row in _last_graphics_stage_ms {
            print("[gpu:stage]",sequence,row[0],float(row[1])*1000000.0)
         }
      }
   }
}

fn last_graphics_ms() f64 { _last_graphics_ms }

fn last_recording_stages() list { _last_recording_ms }

fn last_graphics_stages() list { _last_graphics_stage_ms }

fn graphics_timings(int slot) dict {
   def ptr p=_graphics_query(slot)
   if !p || load32(p,24)!=3 { return {} }
   _interval(load64_h(p,8),load64_h(p,16),_async_graphics_timestamp_bits)
}

fn stats() dict {
   def ptr c=_async_compute_lane, t=_async_transfer_lane
   {"available":available(),"graphics_queue":_graphics_queue,"graphics_family":_graphics_family_index,
      "compute_queue":queue_handle(),"compute_family":queue_family(),"queue_index":c ? int(load32(c,28)) : -1,
      "queue_count":c ? int(load32(c,36)) : 0,"timestamp_bits":c ? int(load32(c,32)) : 0,
      "copy_available":available(true),"copy_queue":queue_handle(true),"copy_family":queue_family(true),
      "copy_index":t ? int(load32(t,28)) : -1,"copy_timestamp_bits":t ? int(load32(t,32)) : 0,
      "graphics_timestamp_bits":_async_graphics_timestamp_bits,"timestamp_period":_async_timestamp_period,
      "calibrated":_async_calibrated_timestamps,"submissions":submissions(),"copy_submissions":submissions(true)}
}
