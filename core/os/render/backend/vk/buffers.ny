;; Keywords: render vulkan gpu buffers os ui
;; Vulkan buffer allocation, upload, staging, and lifetime management.
;; References:
;; - core.os.render.backend.vk
;; - core.os.render
;; - core.os.render.viewer.graphics.geometry.matrix
module core.os.render.backend.vk.buffers(mapped_readback, _copy_buffer_region, _upload_host_to_buffer, mapped_commands, create_static_buffer, create_static_index_buffer, create_static_indexed_buffer, buffer_device_address, static_buffer_address, create_gpu_storage_buffer, create_gpu_indirect_buffer, upload_submissions, _paired_staging_offset, _create_vertex_buffer, _create_staging_buffer, _create_uniform_buffer, _create_descriptor_pool, _find_memory_type, _copy_buffer, _destroy_bound_buffer, _ensure_upload_cb, _begin_upload_cb, _submit_upload_cb, upload_begin, upload_end)
use core
use core.mem (__copy_mem)
use core.os (exit)
use core.os.render.viewer.base.diagnostics.dump as ui_profile
use core.os.render.backend.vk.state
use core.os.render.backend.vk.vulkan

mut int _upload_submissions = 0

;; An open batch: many small meshes share one submission and one wait. The
;; staging buffer fills from the front until it closes.
mut bool _batch_wanted = false
mut bool _batch_open = false
mut int _batch_used = 0
mut ptr _mem_props_cache = 0
mut _mem_props_device = 0
mut int _mem_props_valid = 0

fn upload_submissions() int { _upload_submissions }

fn _buf_trace_enabled() bool {
   ui_profile.env_truthy_cached("NY_VK_BUFFER_TRACE") || ui_profile.debug_enabled()
}

fn _buf_trace(any msg) any {
   if _buf_trace_enabled() { ui_profile.print_text("[gfx:vulkan:buffer] " + to_str(msg)) }
}

fn _frames_in_flight() int { 4 }

fn _positive_int(any value, int fallback) int {
   if is_int(value) && int(value) > 0 { return int(value) }
   fallback
}

fn _vertex_capacity_value() int { _positive_int(_vertex_capacity, 67108864) }

fn _staging_capacity_value() int { _positive_int(_staging_capacity, 134217728) }

fn _vk_buffer_create_info_type() int { 12 }

fn _vk_memory_allocate_info_type() int { 5 }

fn _vk_memory_allocate_flags_info_type() int { 1000060000 }

fn _vk_descriptor_pool_create_info_type() int { 33 }

fn _vk_usage_vertex() int { 0x00000080 }

fn _vk_usage_index() int { 0x00000040 }

fn _vk_usage_uniform() int { 0x00000010 }

fn _vk_usage_transfer_src() int { 0x00000001 }

fn _vk_usage_transfer_dst() int { 0x00000002 }

fn _vk_usage_storage() int { 0x00000020 }

fn _vk_usage_indirect() int { 0x00000100 }

fn _vk_usage_shader_device_address() int { 0x00020000 }

fn _vk_memory_device_local() int { 0x00000001 }

fn _vk_memory_host_visible_coherent() int { 0x00000006 }

fn _vk_memory_allocate_device_address() int { 0x00000002 }

fn _vk_descriptor_combined_image_sampler() int { 1 }

fn _vk_descriptor_uniform_buffer() int { 6 }

fn _max_textures_value() int { 4096 }

fn _vk_sharing_mode_exclusive() int { 0 }

fn _vk_buffer_device_address_info_type() int { 1000244001 }

fn _vk_descriptor_pool_free_descriptor_set() int { 0x00000001 }

fn _vk_command_buffer_allocate_info_type() int { 40 }

fn _vk_command_buffer_begin_info_type() int { 42 }

fn _ubo_size_value() int { int(_SCENE_LIGHT_UBO_SIZE) }

fn _buffer_create_info(int size, int usage) ?ptr {
   def ci = zalloc(56)
   if !ci { return 0 }
   store32(ci, _vk_buffer_create_info_type(), 0)
   store64_h(ci, size, 24)
   store32(ci, usage, 32)
   store32(ci, _vk_sharing_mode_exclusive(), 36)
   ci
}

fn _memory_alloc_info(handle size, int mem_type_index) ?ptr {
   def ai = zalloc(64)
   if !ai { return 0 }
   store32(ai, _vk_memory_allocate_info_type(), 0)
   store64_h(ai, size, 16)
   store32(ai, mem_type_index, 24)
   ai
}

fn _destroy_bound_buffer(?handle buf, ?handle mem) int {
   if buf { destroy_buffer(_device, buf, 0) }
   if mem { free_memory(_device, mem, 0) }
   0
}

fn _bound_buffer_result(?ptr buf_ptr, ?ptr mem_ptr, handle alloc_size) ?ptr {
   def out = zalloc(24)
   if !out { return 0 }
   __copy_mem(out, buf_ptr, 8)
   __copy_mem(out + 8, mem_ptr, 8)
   store64_h(out, alloc_size, 16)
   out
}

fn _create_bound_buffer(int size, int usage, int properties, int sharing_family=-1) any {
   if size <= 0 {
      _buf_trace("create_bound_buffer invalid size=" + to_str(size))
      return 0
   }
   def ci = _buffer_create_info(size, usage)
   if !ci {
      _buf_trace("create_bound_buffer alloc BufferCreateInfo failed size=" + to_str(size))
      return 0
   }
   defer { free(ci) }
   ;; VkBufferCreateInfo::pQueueFamilyIndices lives through vkCreateBuffer.
   ;; Existing buffers stay exclusive unless a second family is requested.
   mut ptr families=0
   defer { if families { free(families) } }
   if sharing_family>=0 && sharing_family!=_graphics_family_index {
      families=zalloc(8)
      if !families { return 0 }
      store32(families,_graphics_family_index,0)
      store32(families,sharing_family,4)
      store32(ci,1,36)
      store32(ci,2,40)
      store64_h(ci,families,48)
   }
   def buf_ptr = zalloc(8)
   if !buf_ptr {
      _buf_trace("create_bound_buffer alloc buf_ptr failed size=" + to_str(size))
      return 0
   }
   defer { free(buf_ptr) }
   def create_res = create_buffer(_device, ci, 0, buf_ptr)
   if create_res != 0 {
      _buf_trace("create_buffer failed code=" + to_str(create_res) + " size=" + to_str(size) + " usage=0x" + to_hex(usage))
      return 0
   }
   def buf = load64_h(buf_ptr, 0)
   if !buf {
      _buf_trace("create_buffer returned null handle size=" + to_str(size))
      return 0
   }
   def mem_req = zalloc(24)
   if !mem_req {
      _buf_trace("memory requirements alloc failed size=" + to_str(size))
      destroy_buffer(_device, buf, 0)
      return 0
   }
   defer { free(mem_req) }
   get_buffer_memory_requirements(_device, buf, mem_req)
   def alloc_size = load64_h(mem_req, 0)
   def type_bits = load32(mem_req, 16)
   mut mem_type = -1
   if properties == _vk_memory_host_visible_coherent() {
      ;; Prefer host-visible memory that is also DEVICE_LOCAL (ReBAR/resizable
      ;; BAR) for the dynamic vertex/UBO/staging streams; fall back when a
      ;; device exposes only system-memory host-visible types.
      mem_type = _find_memory_type(type_bits, properties | _vk_memory_device_local())
   }
   if mem_type == -1 { mem_type = _find_memory_type(type_bits, properties) }
   if mem_type == -1 {
      _buf_trace("memory type not found size=" + to_str(size) + " alloc=" + to_str(alloc_size) + " bits=0x" + to_hex(type_bits) + " props=0x" + to_hex(properties))
      destroy_buffer(_device, buf, 0)
      return 0
   }
   def alloc_info = _memory_alloc_info(alloc_size, mem_type)
   if !alloc_info {
      _buf_trace("memory alloc info failed size=" + to_str(size) + " alloc=" + to_str(alloc_size) + " type=" + to_str(mem_type))
      destroy_buffer(_device, buf, 0)
      return 0
   }
   defer { free(alloc_info) }
   mut alloc_flags = 0
   if _bda_enabled && ((usage & _vk_usage_shader_device_address()) != 0) {
      alloc_flags = zalloc(24)
      if !alloc_flags {
         _buf_trace("memory alloc flags failed size=" + to_str(size))
         destroy_buffer(_device, buf, 0)
         return 0
      }
      memset(alloc_flags, 0, 24)
      store32(alloc_flags, _vk_memory_allocate_flags_info_type(), 0)
      store32(alloc_flags, _vk_memory_allocate_device_address(), 16)
      store64_h(alloc_info, alloc_flags, 8)
   }
   defer { if alloc_flags { free(alloc_flags) } }
   def mem_ptr = zalloc(8)
   if !mem_ptr {
      _buf_trace("memory handle pointer alloc failed size=" + to_str(size))
      destroy_buffer(_device, buf, 0)
      return 0
   }
   defer { free(mem_ptr) }
   def alloc_res = allocate_memory(_device, alloc_info, 0, mem_ptr)
   if alloc_res != 0 {
      _buf_trace("allocate_memory failed code=" + to_str(alloc_res) + " size=" + to_str(size) + " alloc=" + to_str(alloc_size) + " type=" + to_str(mem_type) + " usage=0x" + to_hex(usage))
      destroy_buffer(_device, buf, 0)
      return 0
   }
   def mem = load64_h(mem_ptr, 0)
   if !mem {
      _buf_trace("allocate_memory returned null size=" + to_str(size) + " alloc=" + to_str(alloc_size) + " type=" + to_str(mem_type))
      destroy_buffer(_device, buf, 0)
      return 0
   }
   def bind_res = bind_buffer_memory(_device, buf, mem, 0)
   if bind_res != 0 {
      _buf_trace("bind_buffer_memory failed code=" + to_str(bind_res) + " size=" + to_str(size) + " alloc=" + to_str(alloc_size) + " type=" + to_str(mem_type))
      _destroy_bound_buffer(buf, mem)
      return 0
   }
   if _buf_trace_enabled() {
      _buf_trace("created size=" + to_str(size) + " alloc=" + to_str(alloc_size) + " type=" + to_str(mem_type) + " usage=0x" + to_hex(usage) + " props=0x" + to_hex(properties))
   }
   def out = _bound_buffer_result(buf_ptr, mem_ptr, alloc_size)
   if !out {
      _destroy_bound_buffer(buf, mem)
      return 0
   }
   out
}

fn _map_memory_ptr(?handle mem, handle size) ?ptr {
   if !mem || size <= 0 {
      _buf_trace("map_memory invalid mem=0x" + to_hex(int(mem)) + " size=" + to_str(size))
      return 0
   }
   def map_ptr = zalloc(8)
   if !map_ptr {
      _buf_trace("map_memory pointer alloc failed size=" + to_str(size))
      return 0
   }
   defer { free(map_ptr) }
   def map_res = map_memory(_device, mem, 0, size, 0, map_ptr)
   if map_res != 0 {
      _buf_trace("map_memory failed code=" + to_str(map_res) + " mem=0x" + to_hex(int(mem)) + " size=" + to_str(size))
      return 0
   }
   ;; vkMapMemory writes a raw address. Normalize it before pointer arithmetic.
   def ptr p = __ffi_untag_ptr(load64(map_ptr, 0))
   if !p { _buf_trace("map_memory returned null mem=0x" + to_hex(int(mem)) + " size=" + to_str(size)) }
   p
}

fn buffer_device_address(?handle buf) int {
   "Returns the GPU virtual address for a buffer when BDA is enabled."
   if !_bda_enabled || !buf { return 0 }
   def info = zalloc(24)
   if !info { return 0 }
   defer { free(info) }
   store32(info, _vk_buffer_device_address_info_type(), 0)
   store64_h(info, buf, 16)
   get_buffer_device_address(_device, info)
}

fn static_buffer_address(any desc) int {
   "Returns the GPU address stored on a static buffer descriptor, including any mega-buffer offset."
   if !is_dict(desc) { return 0 }
   def cached = int(desc.get("address", 0))
   if cached != 0 { return cached }
   def base = buffer_device_address(desc.get("handle", 0))
   if base == 0 { return 0 }
   def addr = base + int(desc.get("offset", 0))
   desc["address"] = addr
   addr
}

fn _static_buffer_desc(?handle buf, ?handle mem, int count, int off=-1, ?handle ibuf=0, ?handle imem=0, int idx_count=0, int idx_off=-1, bool use_u32=false) dict {
   mut out = {"handle": buf, "memory": mem, "count": count}
   if off >= 0 {
      out["offset"] = off
      out["shared"] = true
   }
   if ibuf {
      out["ibuf"] = ibuf
      out["imemory"] = imem
      out["index_count"] = idx_count
      out["index_type_u32"] = use_u32
      if idx_off >= 0 { out["ioffset"] = idx_off }
   }
   out
}

fn _create_staging_buffer() bool {
   def staging_cap = _staging_capacity_value()
   _staging_capacity = staging_cap
   def b = _create_bound_buffer(staging_cap, _vk_usage_transfer_dst() | _vk_usage_transfer_src(), _vk_memory_host_visible_coherent())
   if !b { return false }
   _staging_buffer, _staging_memory = load64_h(b, 0), load64_h(b, 8)
   def map_size = load64_h(b, 16)
   free(b)
   _staging_map = _map_memory_ptr(_staging_memory, map_size)
   if _staging_map { return true }
   _destroy_bound_buffer(_staging_buffer, _staging_memory)
   _staging_buffer = 0
   _staging_memory = 0
   false
}

fn _create_descriptor_pool() bool {
   def tex_count = _max_textures_value()
   def max_sets = 1
   def pool_sizes = zalloc(24)
   if !pool_sizes { return false }
   defer { free(pool_sizes) }
   store32(pool_sizes, _vk_descriptor_combined_image_sampler(), 0)
   store32(pool_sizes, tex_count + 64, 4)
   store32(pool_sizes, _vk_descriptor_uniform_buffer(), 8)
   store32(pool_sizes, _frames_in_flight(), 12)
   ;; Binding 1 of the UBO layout: per-frame static part-data storage buffer.
   store32(pool_sizes, 7, 16) ;; VK_DESCRIPTOR_TYPE_STORAGE_BUFFER
   store32(pool_sizes, _frames_in_flight() + 8, 20)
   def pool_ci = zalloc(40)
   if !pool_ci { return false }
   defer { free(pool_ci) }
   store32(pool_ci, _vk_descriptor_pool_create_info_type(), 0)
   ;; Sets are never individually freed; only the UPDATE_AFTER_BIND flag
   ;; (bit 1) is needed for the bindless set.
   store32(pool_ci, (_bindless_enabled ? 2 : 0), 16)
   store32(pool_ci, max_sets + _frames_in_flight() + 64, 20)
   store32(pool_ci, 3, 24)
   store64_h(pool_ci, pool_sizes, 32)
   def pool_ptr = zalloc(8)
   if !pool_ptr { return false }
   defer { free(pool_ptr) }
   if create_descriptor_pool(_device, pool_ci, 0, pool_ptr) != 0 { return false }
   _descriptor_pool = load64_h(pool_ptr, 0)
   _descriptor_pool != 0
}

fn _create_uniform_buffer() bool {
   def align = 256
   def ubo_size = _ubo_size_value()
   _ubo_stride = (ubo_size + align - 1) & (-align)
   def int total = int(_ubo_stride) * _frames_in_flight()
   if _buf_trace_enabled() {
      _buf_trace("uniform start ubo_size=" + to_str(ubo_size) + " stride=" + to_str(_ubo_stride) + " total=" + to_str(total))
   }
   def b = _create_bound_buffer(total, _vk_usage_uniform(), _vk_memory_host_visible_coherent())
   if !b {
      _buf_trace("uniform create_bound_buffer failed total=" + to_str(total))
      return false
   }
   _ubo_buffer, _ubo_memory = load64_h(b, 0), load64_h(b, 8)
   def size = load64_h(b, 16)
   free(b)
   _ubo_map = _map_memory_ptr(_ubo_memory, size)
   if !_ubo_map {
      _buf_trace("uniform map failed size=" + to_str(size) + " mem=0x" + to_hex(int(_ubo_memory)))
      _destroy_bound_buffer(_ubo_buffer, _ubo_memory)
      _ubo_buffer = 0
      _ubo_memory = 0
      return false
   }
   _ubo_map_size = size
   ;; The scene/light UBO is written directly into the persistent mapped
   ;; range; the old full-size staging mirror was allocated but never read.
   true
}

fn _find_memory_type(int type_filter, int properties) int {
   if !_mem_props_cache {
      _mem_props_cache = zalloc(520)
      if !_mem_props_cache { return -1 }
      _mem_props_valid = 0
   }
   if _mem_props_valid == 0 || _mem_props_device != _physical_device {
      get_physical_device_memory_properties(_physical_device, _mem_props_cache)
      _mem_props_device = _physical_device
      _mem_props_valid = 1
   }
   def mem_props = _mem_props_cache
   def count = load32(mem_props, 0)
   mut i = 0
   while i < count {
      if (type_filter & (1 << i)) != 0 {
         def flags = load32(mem_props, 4 + i * 8)
         if (flags & properties) == properties { return i }
      }
      i += 1
   }
   -1
}

fn _copy_buffer(?handle src, ?handle dst, int size, bool host_readback=false) bool {
   _copy_buffer_region(src, dst, 0, 0, size, host_readback)
}

fn upload_begin() {
   "Starts collecting mesh uploads into one submission, until upload_end."
   _batch_wanted = true
}

fn _batch_close() bool {
   if !_batch_open { return true }
   _batch_open = false
   _batch_used = 0
   def cb = _upload_cb
   ;; Every write is visible to the draws, tasks and copies that follow.
   _record_transfer_barrier(cb, 0x10000, 0x8000) ;; ALL_COMMANDS / MEMORY_READ
   _finish_buffer_copy(cb)
}

fn upload_end() bool {
   "Submits the collected mesh uploads and waits for them."
   _batch_wanted = false
   _batch_close()
}

fn _ensure_upload_cb() any {
   if _batch_open && !_batch_close() { return 0 }
   if !_upload_alloc || !_upload_cb_ptr { return 0 }
   if _upload_cb != 0 {
      if reset_command_buffer(_upload_cb, 0) != 0 { return 0 }
      return _upload_cb
   }
   memset(_upload_alloc, 0, 32)
   store32(_upload_alloc, _vk_command_buffer_allocate_info_type(), 0)
   store64_h(_upload_alloc, _command_pool, 16)
   store32(_upload_alloc, 0, 24)
   store32(_upload_alloc, 1, 28)
   if allocate_command_buffers(_device, _upload_alloc, _upload_cb_ptr) != 0 { return 0 }
   _upload_cb = load64(_upload_cb_ptr, 0)
   _upload_cb
}

fn _begin_upload_cb(any cb) bool {
   if !cb || !_upload_bi { return false }
   memset(_upload_bi, 0, 32)
   store32(_upload_bi, _vk_command_buffer_begin_info_type(), 0)
   store32(_upload_bi, 1, 16)
   def res = begin_command_buffer(cb, _upload_bi)
   if res != 0 {
      _buf_trace("begin upload command buffer failed code=" + to_str(res))
      return false
   }
   true
}

fn _submit_upload_cb(any cb) bool {
   if !cb || !_upload_si || !_upload_cb_arr || !_upload_cb_ptr || !_upload_fence_ptr || !_upload_fence { return false }
   memset(_upload_si, 0, 72)
   store32(_upload_si, VK_STRUCTURE_TYPE_SUBMIT_INFO, 0)
   store32(_upload_si, 1, 40)
   store64_h(_upload_cb_arr, load64(_upload_cb_ptr, 0), 0)
   store64_h(_upload_si, _upload_cb_arr, 48)
   def reset_res = reset_fences(_device, 1, _upload_fence_ptr)
   if reset_res != 0 {
      _buf_trace("reset upload fence failed code=" + to_str(reset_res))
      return false
   }
   ;; Use the same owned handle slot for reset, submission, and wait. Keeping
   ;; another global copy is unnecessary and can diverge from the slot.
   def ?handle fence = load64_h(_upload_fence_ptr, 0)
   def submit_res = queue_submit(_graphics_queue, 1, _upload_si, fence)
   if submit_res != 0 {
      _buf_trace("submit upload command buffer failed code=" + to_str(submit_res))
      return false
   }
   def wait_res = wait_for_fences(_device, 1, _upload_fence_ptr, 1, 5_000_000_000) ;; 5 second timeout
   if wait_res != 0 {
      ;; Callers may immediately destroy destinations or reuse the shared
      ;; staging and command buffer. A timed-out wait proves neither safe.
      ;; Device loss is equivalent to completion for resource lifetime.
      if wait_res != -4 {
         ;; A second bounded wait gives a slow driver a chance to retire.
         ;; Do not replace the timeout with an unbounded queue-idle wait.
         def retire_res = wait_for_fences(_device, 1, _upload_fence_ptr, 1, 5_000_000_000)
         if retire_res != 0 && retire_res != -4 {
            ;; A catchable panic could return to a caller that reuses staging.
            eprint("Vulkan upload could not retire submitted resources")
            exit(1)
         }
      }
      _upload_submissions += 1
      _buf_trace("wait upload fence failed code=" + to_str(wait_res))
      return false
   }
   _upload_submissions += 1
   true
}

fn _record_buffer_copy(any cb, ?handle src, ?handle dst, int src_off, int dst_off, int size) {
   store64_h(_upload_region, src_off, 0)
   store64_h(_upload_region, dst_off, 8)
   store64_h(_upload_region, size, 16)
   cmd_copy_buffer(cb, int(src), int(dst), 1, _upload_region)
}

fn _record_transfer_barrier(any cb, int dst_stage, int dst_access) {
   memset(_upload_region, 0, 24)
   store32(_upload_region, 46, 0) ;; VkMemoryBarrier
   store32(_upload_region, VK_ACCESS_TRANSFER_WRITE_BIT, 16)
   store32(_upload_region, dst_access, 20)
   cmd_pipeline_barrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, dst_stage, 0, 1, _upload_region, 0, 0, 0, 0)
}

fn _finish_buffer_copy(any cb) bool {
   def end_res = end_command_buffer(cb)
   if end_res != 0 {
      _buf_trace("end upload command buffer failed code=" + to_str(end_res))
      return false
   }
   _submit_upload_cb(cb)
}

fn _copy_buffer_region(?handle src, ?handle dst, int src_off, int dst_off, int size, bool host_readback=false) bool {
   if size <= 0 || !src || !dst || !_device || !_graphics_queue || !_upload_bi || !_upload_region || !_upload_si || !_upload_cb_arr || !_upload_fence_ptr || !_upload_fence { return false }
   def cb = _ensure_upload_cb()
   if !cb { return false }
   if !_begin_upload_cb(cb) { return false }
   ;; Explicit coherent readback from a previously transfer-written source.
   ;; The ordinary single-upload path retains its existing recording.
   if host_readback { _record_transfer_barrier(cb, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_ACCESS_TRANSFER_READ_BIT) }
   _record_buffer_copy(cb, src, dst, src_off, dst_off, size)
   if host_readback { _record_transfer_barrier(cb, 0x4000, 0x2000) } ;; HOST / HOST_READ
   _finish_buffer_copy(cb)
}

fn _upload_host_to_buffer(?ptr src_ptr, ?handle dst_buf, int size, int dst_off=0) bool {
   def staging_cap = _staging_capacity_value()
   if !src_ptr || !dst_buf || size <= 0 || !_staging_map || staging_cap <= 0 { return false }
   if _batch_open && !_batch_close() { return false }
   mut off = 0
   while off < size {
      def chunk = min(staging_cap, size - off)
      __copy_mem(_staging_map, src_ptr + off, chunk)
      if !_copy_buffer_region(_staging_buffer, dst_buf, 0, dst_off + off, chunk) { return false }
      off += chunk
   }
   true
}

fn _paired_staging_offset(int vsize, int isize, int capacity) int {
   ;; Align the second source range without rounding the actual copy size.
   ;; Subtraction checks also avoid overflowing a combined byte count.
   if vsize <= 0 || isize <= 0 || vsize > capacity { return -1 }
   def int pad = (4 - (vsize & 3)) & 3
   if pad > capacity - vsize { return -1 }
   def int off = vsize + pad
   if isize > capacity - off { return -1 }
   off
}

fn _upload_indexed_pair(?ptr vert_ptr, ?handle vbuf, int vsize, ?ptr idx_ptr, ?handle ibuf, int isize, int ioff) bool {
   if !vert_ptr || !idx_ptr || !vbuf || !ibuf || !_device || !_graphics_queue ||
   !_staging_buffer || !_staging_map || !_upload_bi || !_upload_region || !_upload_si ||
   !_upload_cb_arr || !_upload_fence_ptr || !_upload_fence { return false }
   if ioff < 0 || ioff != _paired_staging_offset(vsize, isize, _staging_capacity_value()) { return false }
   if _batch_wanted {
      def int whole = (ioff + isize + 15) & -16
      if _batch_open && _batch_used + whole > _staging_capacity_value() && !_batch_close() { return false }
      if !_batch_open {
         def first = _ensure_upload_cb()
         if !first || !_begin_upload_cb(first) { return false }
         _batch_open = true
         _batch_used = 0
      }
      __copy_mem(_staging_map + _batch_used, vert_ptr, vsize)
      __copy_mem(_staging_map + _batch_used + ioff, idx_ptr, isize)
      _record_buffer_copy(_upload_cb, _staging_buffer, vbuf, _batch_used, 0, vsize)
      _record_buffer_copy(_upload_cb, _staging_buffer, ibuf, _batch_used + ioff, 0, isize)
      _batch_used += whole
      return true
   }
   def cb = _ensure_upload_cb()
   if !cb || !_begin_upload_cb(cb) { return false }
   ;; Both copies must observe their own source bytes until the shared fence
   ;; retires. There is only one staging allocation and no extra host buffer.
   __copy_mem(_staging_map, vert_ptr, vsize)
   __copy_mem(_staging_map + ioff, idx_ptr, isize)
   _record_buffer_copy(cb, _staging_buffer, vbuf, 0, 0, vsize)
   _record_buffer_copy(cb, _staging_buffer, ibuf, ioff, 0, isize)
   ;; The indexed pair can be read by vertex/index input, mesh/task shaders
   ;; or a transfer. Make both writes visible before subsequent queue reads.
   _record_transfer_barrier(cb, 0x10000, 0x8000) ;; ALL_COMMANDS / MEMORY_READ
   _finish_buffer_copy(cb)
}

fn _create_device_local_buffer(int size, int usage, int sharing_family=-1) any {
   mut final_usage = usage | _vk_usage_transfer_dst()
   if _bda_enabled && (final_usage & _vk_usage_storage()) != 0 {
      final_usage = final_usage | _vk_usage_shader_device_address()
   }
   _create_bound_buffer(size, final_usage, _vk_memory_device_local(),sharing_family)
}

fn _copy_cpu_buffer(?ptr src_ptr, int size) ?ptr {
   if !src_ptr || size <= 0 { return 0 }
   def dst = malloc(size)
   if !dst { return 0 }
   __copy_mem(dst, src_ptr, size)
   dst
}

fn create_static_buffer(?ptr src_ptr, int count) any {
   "Creates a static GPU vertex buffer and uploads data to it. Returns a buffer descriptor dict."
   if !src_ptr || count <= 0 { return 0 }
   def size = count * _VKR_VERT_STRIDE
   def db = _create_device_local_buffer(size, _vk_usage_vertex())
   if !db { return 0 }
   def d_buf = load64_h(db, 0)
   def d_mem = load64_h(db, 8)
   free(db)
   if !_upload_host_to_buffer(src_ptr, d_buf, size) {
      _destroy_bound_buffer(d_buf, d_mem)
      return 0
   }
   def out = _static_buffer_desc(d_buf, d_mem, count)
   def cpu = _copy_cpu_buffer(src_ptr, size)
   if cpu {
      out["cpu_ptr"] = cpu
      out["cpu_count"] = count
   }
   out
}

fn create_static_index_buffer(?ptr idx_ptr, int idx_count, bool use_u32=false) any {
   "Creates a static GPU index buffer for dynamic vertex streams."
   if !idx_ptr || idx_count <= 0 { return 0 }
   def isize = idx_count * (use_u32 ? 4 : 2)
   def ib = _create_device_local_buffer(isize, _vk_usage_index())
   if !ib { return 0 }
   def di_buf = load64_h(ib, 0)
   def di_mem = load64_h(ib, 8)
   free(ib)
   if !_upload_host_to_buffer(idx_ptr, di_buf, isize) {
      _destroy_bound_buffer(di_buf, di_mem)
      return 0
   }
   def out = _static_buffer_desc(0, 0, 0, -1, di_buf, di_mem, idx_count, -1, use_u32)
   def cpu_idx = _copy_cpu_buffer(idx_ptr, isize)
   if cpu_idx {
      out["cpu_idx_ptr"] = cpu_idx
      out["cpu_idx_count"] = idx_count
      out["cpu_index_type_u32"] = use_u32
   }
   out
}

fn create_static_indexed_buffer(?ptr vert_ptr, int count, ?ptr idx_ptr, int idx_count, any opts=0) any {
   "Creates static GPU vertex and index buffers with indexed drawing."
   if !vert_ptr || count <= 0 || !idx_ptr || idx_count <= 0 { return 0 }
   def use_u32 = is_dict(opts) && opts.get("index_type_u32", false)
   def vsize = count * _VKR_VERT_STRIDE
   def isize = idx_count * (use_u32 ? 4 : 2)
   if vsize <= 0 || isize <= 0 { return 0 }
   def bool paired_enabled = !ui_profile.env_present_cached("NYTRIX_VK_PAIRED_UPLOADS") ||
   ui_profile.env_truthy_cached("NYTRIX_VK_PAIRED_UPLOADS")
   def int pair_off = paired_enabled ?
   _paired_staging_offset(vsize, isize, _staging_capacity_value()) : -1
   def bool paired = pair_off >= 0
   ;; Optional transfer-source usage enables exact diagnostic readback.
   def int readback_usage = is_dict(opts) && opts.get("transfer_src", false) ? _vk_usage_transfer_src() : 0
   ;; A task shader can borrow the immutable vertex allocation. Bound the
   ;; descriptor range by Vulkan's guaranteed maxStorageBufferRange.
   def bool task_storage=is_dict(opts) && opts.get("mesh_task_storage",false) && vsize<=134217728
   def db = _create_device_local_buffer(vsize, _vk_usage_vertex() | (task_storage ? _vk_usage_storage() : 0) | readback_usage)
   if !db { return 0 }
   def d_buf = load64_h(db, 0)
   def d_mem = load64_h(db, 8)
   free(db)
   if !paired && !_upload_host_to_buffer(vert_ptr, d_buf, vsize) {
      _destroy_bound_buffer(d_buf, d_mem)
      return 0
   }
   def ib = _create_device_local_buffer(isize, _vk_usage_index() | readback_usage)
   if !ib {
      _destroy_bound_buffer(d_buf, d_mem)
      return 0
   }
   def di_buf = load64_h(ib, 0)
   def di_mem = load64_h(ib, 8)
   free(ib)
   def bool uploaded = paired ? _upload_indexed_pair(vert_ptr, d_buf, vsize, idx_ptr, di_buf, isize, pair_off) :
   _upload_host_to_buffer(idx_ptr, di_buf, isize)
   if !uploaded {
      _destroy_bound_buffer(di_buf, di_mem)
      _destroy_bound_buffer(d_buf, d_mem)
      return 0
   }
   def out = _static_buffer_desc(d_buf, d_mem, count, -1, di_buf, di_mem, idx_count, -1, use_u32)
   if task_storage { out["mesh_task_storage"]=true }
   if !(is_dict(opts) && opts.get("no_cpu_copy", false)) {
      def cpu = _copy_cpu_buffer(vert_ptr, vsize)
      if cpu {
         out["cpu_ptr"] = cpu
         out["cpu_count"] = count
      }
      def cpu_idx = _copy_cpu_buffer(idx_ptr, isize)
      if cpu_idx {
         out["cpu_idx_ptr"] = cpu_idx
         out["cpu_idx_count"] = idx_count
         out["cpu_index_type_u32"] = use_u32
      }
   }
   out
}

fn create_gpu_storage_buffer(?ptr src_ptr, int size, int usage=0,int sharing_family=-1) any {
   "Creates a GPU-only SSBO-style buffer. If src_ptr is provided, data is uploaded through staging."
   if size <= 0 { return 0 }
   def storage_usage = _vk_usage_storage() | usage
   def db = _create_device_local_buffer(size, storage_usage,sharing_family)
   if !db { return 0 }
   def d_buf = load64_h(db, 0)
   def d_mem = load64_h(db, 8)
   free(db)
   if src_ptr && !_upload_host_to_buffer(src_ptr, d_buf, size) {
      _destroy_bound_buffer(d_buf, d_mem)
      return 0
   }
   mut out = {"handle": d_buf, "memory": d_mem, "size": size, "usage": storage_usage}
   def addr = buffer_device_address(d_buf)
   if addr != 0 { out["address"] = addr }
   out
}

fn create_gpu_indirect_buffer(int draw_count, bool indexed=true) any {
   "Creates a GPU-only indirect-draw buffer for compute-written draw commands."
   if draw_count <= 0 { return 0 }
   def stride = indexed ? 20 : 16
   def usage = _vk_usage_indirect() | _vk_usage_storage()
   mut out = create_gpu_storage_buffer(0, draw_count * stride, usage)
   if is_dict(out) {
      out["draw_count"] = draw_count
      out["stride"] = stride
      out["indexed"] = indexed
   }
   out
}

fn mapped_commands(int size,int extra_usage=0,bool host_reads=false) ?ptr {
   "Allocate a coherent storage and indirect buffer. Return [buffer,memory,map]."
   _mapped_buffer(size, _vk_usage_storage() | _vk_usage_indirect() | extra_usage,host_reads)
}

fn mapped_readback(int size) ?ptr {
   "Allocate a coherent transfer destination. Return [buffer,memory,map]."
   _mapped_buffer(size, _vk_usage_transfer_dst())
}

fn _mapped_buffer(int size, int usage,bool host_reads=false) ?ptr {
   ;; Reading individual guide values from write-combined VRAM is slow.
   ;; Prefer HOST_CACHED for read-heavy consumers only.
   mut any b=0
   if host_reads { b=_create_bound_buffer(size,usage,_vk_memory_host_visible_coherent()|8) }
   if !b { b=_create_bound_buffer(size,usage,_vk_memory_host_visible_coherent()) }
   if !b { return 0 }
   def p = _map_memory_ptr(load64_h(b,8), load64_h(b,16))
   if !p {
      _destroy_bound_buffer(load64_h(b,0), load64_h(b,8))
      free(b)
      return 0
   }
   store64(b,p,16)
   b
}

fn _create_vertex_buffer() bool {
   def vertex_cap = _vertex_capacity_value()
   _vertex_capacity = vertex_cap
   def total = vertex_cap * _frames_in_flight()
   def b = _create_bound_buffer(total, _vk_usage_vertex(), _vk_memory_host_visible_coherent())
   if !b { return false }
   _vertex_buffer, _vertex_memory = load64_h(b, 0), load64_h(b, 8)
   if !_vertex_buffer_raw { _vertex_buffer_raw = zalloc(8) }
   if _vertex_buffer_raw { __copy_mem(_vertex_buffer_raw, b, 8) }
   def map_size = load64_h(b, 16)
   free(b)
   _vertex_map = _map_memory_ptr(_vertex_memory, map_size)
   if !_vertex_map {
      _destroy_bound_buffer(_vertex_buffer, _vertex_memory)
      _vertex_buffer = 0
      if _vertex_buffer_raw { store64(_vertex_buffer_raw, 0, 0) }
      _vertex_memory = 0
      return false
   }
   _local_vertex_map = _vertex_map
   true
}
