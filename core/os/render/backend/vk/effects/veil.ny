;; The finished picture's depth as a texture, for passes that lay air over
;; it: the clouds and the rain of the block world (NY_BLOCK_VEIL in lit.frag).
module core.os.render.backend.vk.effects.veil(depth,release)
use core
use core.common as common
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.renderer as renderer
use core.os.render.backend.vk.texture as tex
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.vulkan as vk

mut ?handle _device=0
mut ?handle _buffer=0
mut ?handle _memory=0
mut ?ptr _scratch=0
mut int _slot= -1
mut int _w=0,_h=0

fn release() {
   if _device && _device==vks._device {
      if _slot>=0 { tex.destroy_texture(_slot) }
      if _buffer { vk.destroy_buffer(_device,_buffer,0) }
      if _memory { vk.free_memory(_device,_memory,0) }
   }
   if _scratch { free(_scratch) }
   _device=0 _buffer=0 _memory=0 _scratch=0 _slot= -1 _w=0 _h=0
}

fn depth() int {
   "Copies the depth drawn so far and returns its texture, or -1."
   if !common.reverse_depth() || !renderer.temporal_depth_available() { return -1 }
   def int w=int(vks._swapchain_extent_w),h=int(vks._swapchain_extent_h)
   if _device!=vks._device || _w!=w || _h!=h {
      vk.device_wait_idle(vks._device)
      release()
      _device=vks._device _w=w _h=h
      if w<=0 || h<=0 || w*h>33554432 { return -1 }
      _scratch=zalloc(160)
      def storage=buffers.create_gpu_storage_buffer(0,w*h*4,3)
      if is_dict(storage) { _buffer=storage.get("handle",0) _memory=storage.get("memory",0) }
      _slot=tex.create_texture_ex(w,h,0,100,0,33071,33071,false)
   }
   if !_buffer || !_scratch || _slot<0 { return -1 }
   renderer.capture_temporal_scene(_slot,_buffer,_scratch) ? _slot : -1
}
