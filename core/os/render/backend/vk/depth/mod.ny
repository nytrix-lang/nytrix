;; Optional D32 readback. Reuse each slice only after its existing frame
;; fence has signaled. Never wait for the GPU merely to answer a cull query.
module core.os.render.backend.vk.depth(init,release,rotate,record_depth,matching,enabled,task_layout,task_generation,current_set,previous_set,task_culled,previous_culled,task_counts,pyramid_levels,pyramid_word_offset,pyramid_depth_at,set_task_access,cpu_builds)
use core
use core.common as common
use core.os.path as ospath
use core.os.render.viewer.visibility.hiz as hiz
use core.os.render.backend.vk.state (_device)
use core.os.render.backend.vk.buffers (_find_memory_type)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source)
use core.os.render.backend.vk.vulkan
use core.os.render.viewer.diagnostics.dump as profile

mut ?handle _hiz_destination=0
mut ?handle _hiz_memory=0
mut ?ptr _hiz_mapped=0
mut ?ptr _hiz_slab=0
mut ?ptr _hiz_pyramid=0
mut ?ptr _hiz_stamp=0
mut int _hiz_width=0
mut int _hiz_height=0
mut int _hiz_slots=0
mut int _hiz_offset=0
mut int _hiz_ready=0
mut int _hiz_cpu_prior=-1
mut bool _hiz_cpu_built=false
mut int _hiz_cpu_builds=0
mut int _hiz_stride=0
mut int _hiz_frame= -1
mut int _hiz_previous_frame= -1
mut int _hiz_frame_slots=0
mut bool _hiz_temporal=false
mut ptr _hiz_frame_toggle=0
mut int _hiz_current_revision=0
mut int _hiz_task_access=0
mut ?ptr _hiz_task_slab=0
mut ?handle _hiz_task_layout=0
mut ?handle _hiz_task_pool=0
mut bool _hiz_task_attempted=false
mut int _hiz_task_generation=0
mut ?handle _hiz_compute_layout=0
mut ?handle _hiz_compute_pipeline=0
mut int _hiz_level_count=0
mut int _hiz_word_count=0

fn task_generation() int { _hiz_task_generation }
fn cpu_builds() int { _hiz_cpu_builds }
fn pyramid_levels() int { _hiz_compute_pipeline ? _hiz_level_count : 0 }

fn pyramid_word_offset(int level) int {
   "Offset in u32 elements relative to a frame's depth SSBO descriptor.
   Level 0 is the copied D32 image; higher levels hold the conservative
   maximum of 2x2 children. Return -1 for invalid levels."
   if level<0 || level>=_hiz_level_count { return -1 }
   mut off=4
   mut w=_hiz_width
   mut h=_hiz_height
   for i in range(level) {
      off+=w*h
      w=(w+1)/2
      h=(h+1)/2
   }
   off
}

fn pyramid_depth_at(int level,int x,int y) f64 {
   "Diagnostic only: read a completed max-depth mip after its frame fence.
   Never call while the GPU might still be recording or writing this slice."
   if !_hiz_mapped || _hiz_current_revision<=0 || level<0 ||
      level>=_hiz_level_count || _hiz_task_access==0 ||
      int(load32(_hiz_mapped+_hiz_offset,12))!=_hiz_level_count { return -1.0 }
   mut w=_hiz_width
   mut h=_hiz_height
   for i in range(level) { w=(w+1)/2 h=(h+1)/2 }
   if x<0 || y<0 || x>=w || y>=h { return -1.0 }
   def off=pyramid_word_offset(level)+y*w+x
   load32_f32(_hiz_mapped+_hiz_offset,4*off)
}

fn _hiz_depth_word_count(int w,int h) int {
   mut total=0
   while w>0 && h>0 {
      total+=w*h
      if w==1 && h==1 { break }
      w=(w+1)/2
      h=(h+1)/2
   }
   total
}

fn _hiz_reduction_source() str {
   def dir=profile.env_trim_cached("NY_UI_SHADER_DIR")
   def path=dir.len>0 ? ospath.join(dir,"hiz.reduce.comp.glsl") :
      ospath.resolve_repo_asset("etc/assets/shaders/hiz.reduce.comp.glsl")
   def res=file_read(path)
   if is_ok(res) && is_str(unwrap(res)) { return unwrap(res) }
   ""
}

fn _create_compute() bool {
   "Allocate the single-buffer max-depth pyramid compute path at mesh upload
   time, before the first frame uses a task pipeline. Failure preserves the
   small-footprint level-zero scan, with pyramid level count advertised as 0."
   if _hiz_compute_pipeline { return true }
   if !_hiz_task_slab || !_hiz_task_layout || _hiz_level_count<2 { return false }
   def raw_source=_hiz_reduction_source()
   def shader_source=profile.env_truthy_cached("NYTRIX_VK_REVERSE_Z") ?
      raw_source.replace("#version 450","#version 450\n#define NY_VK_REVERSE_Z 1") : raw_source
   if shader_source.len==0 { return false }
   def shader=create_shader_module_from_source(shader_source,"comp")
   if !shader { return false }
   def slab=_hiz_task_slab
   store32(slab,32,176) store32(slab,0,180) store32(slab,24,184)
   def ci=VkPipelineLayoutCreateInfo(1,slab,1,slab+176)
   if create_pipeline_layout(_device,ci,0,slab+16)!=0 {
      free(ci)
      destroy_shader_module(_device,shader,0)
      return false
   }
   free(ci)
   _hiz_compute_layout=load64_h(slab,16)
   strcpy(slab+208,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,slab+208)
   def info=slab+48
   memset(info,0,128)
   store32(info,29,0)
   memcpy(info+24,stage,48)
   store64_h(info,_hiz_compute_layout,72)
   store32(info,-1,88)
   free(stage)
   def built=create_compute_pipelines(_device,0,1,info,0,slab+24)
   destroy_shader_module(_device,shader,0)
   if built!=0 { return false }
   _hiz_compute_pipeline=load64_h(slab,24)
   bool(_hiz_compute_pipeline)
}

fn _hiz_storage_readback(int size) ptr {
   "A coherent TRANSFER_DST | STORAGE buffer. GPU task reads see the just-
   copied D32 image; the CPU still waits for the ordinary frame fence."
   def ptr out=zalloc(80)
   if !out { return 0 }
   def ci=VkBufferCreateInfo(size,0x22,0)
   if !ci { free(out) return 0 }
   def created=create_buffer(_device,ci,0,out)
   free(ci)
   if created!=0 { free(out) return 0 }
   def buffer=load64_h(out,0)
   get_buffer_memory_requirements(_device,buffer,out+32)
   def mtype=_find_memory_type(load32(out+32,16),6)
   if mtype<0 { destroy_buffer(_device,buffer,0) free(out) return 0 }
   def allocation=VkMemoryAllocateInfo(int(load64_h(out+32,0)),mtype)
   if !allocation { destroy_buffer(_device,buffer,0) free(out) return 0 }
   def result=allocate_memory(_device,allocation,0,out+8)
   free(allocation)
   if result!=0 { destroy_buffer(_device,buffer,0) free(out) return 0 }
   def memory=load64_h(out,8)
   if bind_buffer_memory(_device,buffer,memory,0)!=0 ||
      map_memory(_device,memory,0,size,0,out+16)!=0 {
      destroy_buffer(_device,buffer,0)
      free_memory(_device,memory,0)
      free(out)
      return 0
   }
   out
}

fn _release_task_sets() {
   _hiz_task_access=0
   if _hiz_compute_pipeline { destroy_pipeline(_device,_hiz_compute_pipeline,0) _hiz_compute_pipeline=0 }
   if _hiz_compute_layout { destroy_pipeline_layout(_device,_hiz_compute_layout,0) _hiz_compute_layout=0 }
   if _hiz_task_pool { destroy_descriptor_pool(_device,_hiz_task_pool,0) _hiz_task_pool=0 }
   if _hiz_task_layout { destroy_descriptor_set_layout(_device,_hiz_task_layout,0) _hiz_task_layout=0 }
   if _hiz_task_slab { free(_hiz_task_slab) _hiz_task_slab=0 }
}

fn _task_sets_failed() bool {
   ;; No caller has received a layout yet, so these incomplete allocations
   ;; cannot be in a recorded command buffer. Leave the attempt guard set.
   _release_task_sets()
   false
}

fn _create_task_sets() bool {
   if _hiz_task_attempted || _hiz_task_layout || !_hiz_destination || _hiz_slots<1 ||
      _hiz_stride>134217728 ||
      !profile.env_truthy_cached("NYTRIX_VK_HIZ_CURRENT") { return false }
   _hiz_task_attempted=true
   _hiz_task_slab=zalloc(256+8*_hiz_slots)
   if !_hiz_task_slab { return false }
   ;; TASK | COMPUTE | FRAGMENT; the latter permits read-only postfx reuse
   ;; with a separate compatible layout without altering the task pipeline.
   def binding=VkDescriptorSetLayoutBinding(0,7,1,112,0)
   if !binding { return _task_sets_failed() }
   def ci=VkDescriptorSetLayoutCreateInfo(1,binding)
   if !ci { free(binding) return _task_sets_failed() }
   def result=create_descriptor_set_layout(_device,ci,0,_hiz_task_slab)
   free(ci) free(binding)
   if result!=0 { return _task_sets_failed() }
   _hiz_task_layout=load64_h(_hiz_task_slab,0)
   if !_hiz_task_layout { return _task_sets_failed() }
   def tmp=_hiz_task_slab+48
   memset(tmp,0,128)
   store32(tmp,33,0)
   store32(tmp,_hiz_slots,20)
   store32(tmp,1,24)
   store64_h(tmp,tmp+40,32)
   store32(tmp,7,40)
   store32(tmp,_hiz_slots,44)
   if create_descriptor_pool(_device,tmp,0,_hiz_task_slab+8)!=0 { return _task_sets_failed() }
   _hiz_task_pool=load64_h(_hiz_task_slab,8)
   if !_hiz_task_pool { return _task_sets_failed() }
   for i in range(_hiz_slots) {
      def set_ptr=_hiz_task_slab+256+8*i
      memset(tmp,0,128)
      store32(tmp,34,0)
      store64_h(tmp,_hiz_task_pool,16)
      store32(tmp,1,24)
      store64_h(tmp,_hiz_task_slab,32)
      if allocate_descriptor_sets(_device,tmp,set_ptr)!=0 || !load64_h(set_ptr,0) { return _task_sets_failed() }
      memset(tmp,0,128)
      store32(tmp,35,0)
      store64_h(tmp,load64_h(set_ptr,0),16)
      store32(tmp,1,32)
      store32(tmp,7,36)
      store64_h(tmp,tmp+64,48)
      store64_h(tmp,_hiz_destination,64)
      store64_h(tmp,i*_hiz_stride,72)
      store64_h(tmp,_hiz_stride,80)
      update_descriptor_sets(_device,1,tmp,0,0)
   }
   _=_create_compute()
   true
}

fn task_layout() ?handle {
   if !_hiz_task_layout && !_create_task_sets() { return 0 }
   _hiz_task_layout
}

fn set_task_access(bool enabled) { _hiz_task_access=enabled ? 1 : 0 }

fn current_set(ptr vp,int revision) ?handle {
   if !_hiz_task_access || !_hiz_task_slab || !_hiz_task_layout ||
      revision<=0 || revision!=_hiz_current_revision ||
      _hiz_frame<0 || _hiz_frame>=_hiz_slots || !vp ||
      memcmp(vp,_hiz_slab+192,64)!=0 { return 0 }
   load64_h(_hiz_task_slab,256+8*_hiz_frame)
}

fn previous_set(ptr vp,int revision) ?handle {
   ;; The prior region belongs to the same already-waited frame slot. The
   ;; current capture writes a different region until this slot's next fence.
   if !_hiz_temporal || !_hiz_task_access || !_hiz_task_slab || !_hiz_task_layout ||
      _hiz_previous_frame<0 || revision<=0 || revision!=_hiz_ready ||
      !vp || memcmp(vp,_hiz_slab+128,64)!=0 { return 0 }
   load64_h(_hiz_task_slab,256+8*_hiz_previous_frame)
}

fn previous_culled() int {
   if !_hiz_temporal || !_hiz_mapped || _hiz_previous_frame<0 { return 0 }
   int(load32(_hiz_mapped+_hiz_previous_frame*_hiz_stride,8))
}

fn task_counts(bool previous=false) list {
   "Fence-completed GPU counters: frustum, HZB, cone, sample-free, emitted meshlets, emitted triangles. Enable NYTRIX_VK_HIZ_STATS before device init."
   def int slot=previous ? _hiz_previous_frame : _hiz_frame
   if !_hiz_mapped || !_hiz_task_access || slot<0 || slot>=_hiz_slots ||
      (!previous && _hiz_current_revision<=0) { return [0,0,0,0,0,0] }
   def ptr stats=_hiz_mapped+slot*_hiz_stride+16+4*_hiz_word_count
   mut list counts=[]
   for i in range(6) { counts=counts.append(int(load32(stats,i*4))) }
   counts
}

fn task_culled() int {
   "Read only after a fence or device idle. Zero during an unrecorded frame."
   if !_hiz_mapped || !_hiz_task_access || _hiz_current_revision<=0 { return 0 }
   int(load32(_hiz_mapped+_hiz_offset,8))
}

fn enabled() bool { _hiz_pyramid!=0 }

fn release() {
   hiz.set_active_revision(0)
   hiz.set_previous_revision(0)
   _hiz_task_generation+=1
   _hiz_current_revision=0 _hiz_task_access=0 _hiz_frame= -1
   _hiz_previous_frame= -1
   _release_task_sets()
   _hiz_task_attempted=false
   if _hiz_mapped { unmap_memory(_device,_hiz_memory) _hiz_mapped=0 }
   if _hiz_destination { destroy_buffer(_device,_hiz_destination,0) _hiz_destination=0 }
   if _hiz_memory { free_memory(_device,_hiz_memory,0) _hiz_memory=0 }
   if _hiz_slab { free(_hiz_slab) _hiz_slab=0 }
   if _hiz_frame_toggle { free(_hiz_frame_toggle) _hiz_frame_toggle=0 }
   if _hiz_pyramid { hiz.release(_hiz_pyramid) _hiz_pyramid=0 }
   _hiz_stamp=0
   _hiz_ready=0
   _hiz_cpu_prior=-1 _hiz_cpu_built=false _hiz_cpu_builds=0
   _hiz_slots=0
   _hiz_frame_slots=0
   _hiz_temporal=false
   _hiz_level_count=0
   _hiz_word_count=0
}

fn init(int w,int h,int frames) bool {
   release()
   if !profile.env_truthy_cached("NYTRIX_VK_HIZ") || w<=0 || h<=0 ||
   w>16384 || h>16384 || frames<1 || frames>8 || w*h*frames>67108864 { return false }
   _hiz_width=w _hiz_height=h _hiz_frame_slots=frames
   _hiz_temporal=profile.env_truthy_cached("NYTRIX_VK_HIZ_PREVIOUS") &&
      profile.env_truthy_cached("NYTRIX_VK_HIZ_CURRENT") && w*h*frames<=33554432
   _hiz_slots=_hiz_temporal ? frames*2 : frames
   if _hiz_temporal {
      _hiz_frame_toggle=zalloc(frames*4)
      if !_hiz_frame_toggle { release() return false }
   }
   ;; Per-frame 16-byte header: width,height, GPU rejection count, mip count.
   ;; Level zero remains the contiguous copied D32 buffer for CPU reads;
   ;; levels 1..n are tightly packed GPU-computed max-depth reductions.
   _hiz_word_count=_hiz_depth_word_count(w,h)
   mut mw=w
   mut mh=h
   _hiz_level_count=1
   while mw>1 || mh>1 {
      mw=(mw+1)/2 mh=(mh+1)/2
      _hiz_level_count+=1
   }
   _hiz_stride=(16+4*_hiz_word_count+24+255)&(-256)
   ;; Independent previous-completed VP (+128) and current-recorded VP (+192).
   ;; Overwriting the former would incorrectly validate stale CPU Hi-Z after a
   ;; camera change while the scene revision stays the same.
   _hiz_slab=zalloc(256+_hiz_slots*72)
   _hiz_pyramid=hiz.create(w,h)
   if !_hiz_slab || !_hiz_pyramid { release() return false }
   def result=_hiz_storage_readback(_hiz_stride*_hiz_slots)
   if !result { release() return false }
   _hiz_destination=load64_h(result,0)
   _hiz_memory=load64_h(result,8)
   _hiz_mapped=load64(result,16)
   free(result)
   true
}

fn rotate(int frame) {
   ;; A pyramid may be reused only after this frame's certified opaque
   ;; prepass. A frame without one must never inherit the previous frame's
   ;; active revision when later draws happen to share the same camera.
   hiz.set_active_revision(0)
   hiz.set_previous_revision(0)
   _hiz_current_revision=0
   _hiz_frame= -1
   _hiz_previous_frame= -1
   _hiz_stamp=0
   _hiz_ready=0
   _hiz_cpu_prior=-1
   _hiz_cpu_built=false
   if !_hiz_pyramid || frame<0 || frame>=_hiz_frame_slots { return }
   mut int prior=frame
   _hiz_frame=frame
   if _hiz_temporal {
      def int ping=int(load32(_hiz_frame_toggle,frame*4))
      prior=frame*2+ping
      _hiz_frame=frame*2+(1-ping)
      store32(_hiz_frame_toggle,1-ping,frame*4)
   }
   def ptr prior_stamp=_hiz_slab+256+72*prior
   def int revision=load64_h(prior_stamp,0)
   def int prior_offset=prior*_hiz_stride
   if revision>0 {
      memcpy(_hiz_slab+128,prior_stamp+8,64)
      ;; The completed GPU mip chain is already conservative. Validate the
      ;; same camera as the CPU builder, but do not reduce its D32 image again
      ;; on the CPU unless an indexed draw actually requests that pyramid.
      mut bool finite=true
      for i in range(16) {
         def f64 v=load32_f32(_hiz_slab+128,i*4)
         if !(v>= -1e30 && v<=1e30) { finite=false break }
      }
      if finite {
         _hiz_ready=revision
         _hiz_cpu_prior=prior
         if !_hiz_task_access && !_build_cpu_pyramid() { _hiz_ready=0 }
         if _hiz_temporal && _hiz_task_access &&
            int(load32(_hiz_mapped+prior_offset,12))==_hiz_level_count {
            _hiz_previous_frame=prior
            store32(_hiz_mapped+prior_offset,0,8)
            memset(_hiz_mapped+prior_offset+16+4*_hiz_word_count,0,24)
         }
      }
   }
   _hiz_stamp=_hiz_slab+256+72*_hiz_frame
   _hiz_offset=_hiz_frame*_hiz_stride
   store32(_hiz_mapped+_hiz_offset,_hiz_width,0)
   store32(_hiz_mapped+_hiz_offset,_hiz_height,4)
   store32(_hiz_mapped+_hiz_offset,0,8)
   store32(_hiz_mapped+_hiz_offset,0,12)
   memset(_hiz_mapped+_hiz_offset+16+4*_hiz_word_count,0,24)
   store64_h(_hiz_stamp,0,0)
}

fn _build_cpu_pyramid() bool {
   if _hiz_cpu_built { return true }
   if _hiz_cpu_prior<0 || _hiz_cpu_prior>=_hiz_slots || !_hiz_mapped { return false }
   ;; Called after the prior slot's fence and before the current command
   ;; buffer is submitted. The same slice is safe even without ping-pong.
   _hiz_cpu_built=hiz.build_view(_hiz_pyramid,_hiz_mapped+_hiz_cpu_prior*_hiz_stride+16,
      _hiz_width*_hiz_height,_hiz_slab+128,true,profile.env_truthy_cached("NYTRIX_VK_REVERSE_Z"))
   if _hiz_cpu_built { _hiz_cpu_builds+=1 }
   else { _hiz_cpu_prior=-1 }
   _hiz_cpu_built
}

fn matching(ptr vp,int revision) ptr {
   if revision<=0 || revision!=_hiz_ready || !vp || !_hiz_slab || memcmp(vp,_hiz_slab+128,64)!=0 { return 0 }
   _build_cpu_pyramid() ? _hiz_pyramid : 0
}

fn _hiz_buffer_barrier(any cb,int source_stage,int target_stage,int source_access,int target_access) {
   def bar=_hiz_slab
   memset(bar,0,56)
   store32(bar,44,0) ;; VkBufferMemoryBarrier
   store32(bar,source_access,16)
   store32(bar,target_access,20)
   store32(bar,-1,24) store32(bar,-1,28)
   store64_h(bar,_hiz_destination,32)
   store64_h(bar,_hiz_offset,40)
   store64_h(bar,_hiz_stride,48)
   cmd_pipeline_barrier(cb,source_stage,target_stage,0,0,0,1,bar,0,0)
}

fn _record_max_depth_mips(any cb) bool {
   if !_hiz_compute_pipeline || !_hiz_compute_layout || !_hiz_task_slab ||
      _hiz_level_count<2 || _hiz_frame<0 || _hiz_frame>=_hiz_slots { return false }
   _hiz_buffer_barrier(cb,0x1000,0x800,0x1000,0x20)
   cmd_bind_pipeline(cb,1,_hiz_compute_pipeline)
   cmd_bind_descriptor_sets(cb,1,_hiz_compute_layout,0,1,
      _hiz_task_slab+256+8*_hiz_frame,0,0)
   def push=_hiz_task_slab+176
   mut width=_hiz_width
   mut height=_hiz_height
   mut source=4
   for level in range(1,_hiz_level_count) {
      def target=source+width*height
      def tw=(width+1)/2
      def th=(height+1)/2
      store32(push,source,0)
      store32(push,target,4)
      store32(push,width,8)
      store32(push,height,12)
      store32(push,tw,16)
      store32(push,th,20)
      cmd_push_constants(cb,_hiz_compute_layout,32,0,24,push)
      cmd_dispatch(cb,(tw*th+63)/64,1,1)
      ;; Every reduction level consumes the previous level's shader writes.
      _hiz_buffer_barrier(cb,0x800,0x800,0x40,0x20)
      source=target width=tw height=th
   }
   true
}

fn record_depth(any cb,handle image,ptr vp,int revision) {
   if !_hiz_stamp || !vp || revision<=0 || !image { return }
   def bar=_hiz_slab
   def region=_hiz_slab+72
   ;; EARLY/LATE_FRAGMENT_TESTS -> TRANSFER. Only the depth aspect is
   ;; present on D32_SFLOAT. Bring it back before resuming the render pass.
   _=VkImageMemoryBarrierColor(bar,image,0x400,0x800,3,6)
   store32(bar,2,48)
   cmd_pipeline_barrier(cb,0x300,0x1000,0,0,0,0,0,1,bar)
   store64_h(region,_hiz_offset+16,0)
   store32(region,2,16)
   store32(region,1,28)
   store32(region,_hiz_width,44)
   store32(region,_hiz_height,48)
   store32(region,1,52)
   cmd_copy_image_to_buffer(cb,image,6,_hiz_destination,1,region)
   _=VkImageMemoryBarrierColor(bar,image,0x800,0x600,6,3)
   store32(bar,2,48)
   cmd_pipeline_barrier(cb,0x1000,0x300,0,0,0,0,0,1,bar)
   if _hiz_task_access==1 {
      ;; Build the entire same-frame max-depth pyramid before entering the
      ;; material pass; each compute reduction has an explicit data hazard.
      def made_mips=_record_max_depth_mips(cb)
      store32(_hiz_mapped+_hiz_offset,made_mips ? _hiz_level_count : 0,12)
      ;; D32 transfer writes and later compute writes become task reads.
      _hiz_buffer_barrier(cb,0x1800,0x80000,0x1040,0x60)
   }
   store64_h(_hiz_stamp,revision,0)
   memcpy(_hiz_stamp+8,vp,64)
   memcpy(_hiz_slab+192,vp,64)
   _hiz_current_revision=revision
   _hiz_stamp=0
}
