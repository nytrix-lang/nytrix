;; Optional D32 readback. Reuse each slice only after its existing frame
;; fence has signaled. Never wait for the GPU merely to answer a cull query.
module core.os.ui.render.vk.depth(init,release,rotate,record_depth,matching,enabled)
use core
use core.os.ui.render.framework.hiz as hiz
use core.os.ui.render.vk.state (_device)
use core.os.ui.render.vk.buffers (mapped_readback)
use core.os.ui.render.vk.vulkan
use core.os.ui.render.dump as profile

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
mut int _hiz_stride=0

fn enabled() bool { _hiz_pyramid!=0 }

fn release() {
   if _hiz_mapped { unmap_memory(_device,_hiz_memory) _hiz_mapped=0 }
   if _hiz_destination { destroy_buffer(_device,_hiz_destination,0) _hiz_destination=0 }
   if _hiz_memory { free_memory(_device,_hiz_memory,0) _hiz_memory=0 }
   if _hiz_slab { free(_hiz_slab) _hiz_slab=0 }
   if _hiz_pyramid { hiz.release(_hiz_pyramid) _hiz_pyramid=0 }
   _hiz_stamp=0
   _hiz_ready=0
   _hiz_slots=0
}

fn init(int w,int h,int frames) bool {
   release()
   if !profile.env_truthy_cached("NYTRIX_VK_HIZ") || w<=0 || h<=0 ||
   w>16384 || h>16384 || frames<1 || frames>8 || w*h*frames>67108864 { return false }
   _hiz_width=w _hiz_height=h _hiz_slots=frames
   _hiz_stride=(4*w*h+255)&(-256)
   _hiz_slab=zalloc(192+frames*72)
   _hiz_pyramid=hiz.create(w,h)
   if !_hiz_slab || !_hiz_pyramid { release() return false }
   def result=mapped_readback(_hiz_stride*frames)
   if !result { release() return false }
   _hiz_destination=load64_h(result,0)
   _hiz_memory=load64_h(result,8)
   _hiz_mapped=load64(result,16)
   free(result)
   true
}

fn rotate(int frame) {
   _hiz_stamp=0
   _hiz_ready=0
   if !_hiz_pyramid || frame<0 || frame>=_hiz_slots { return }
   _hiz_stamp=_hiz_slab+192+72*frame
   _hiz_offset=frame*_hiz_stride
   def revision=load64_h(_hiz_stamp,0)
   store64_h(_hiz_stamp,0,0)
   if revision<=0 { return }
   memcpy(_hiz_slab+128,_hiz_stamp+8,64)
   if hiz.build_view(_hiz_pyramid,_hiz_mapped+_hiz_offset,_hiz_width*_hiz_height,_hiz_slab+128,true) { _hiz_ready=revision }
}

fn matching(ptr vp,int revision) ptr {
   if revision<=0 || revision!=_hiz_ready || !vp || !_hiz_slab || memcmp(vp,_hiz_slab+128,64)!=0 { return 0 }
   _hiz_pyramid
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
   store64_h(region,_hiz_offset,0)
   store32(region,2,16)
   store32(region,1,28)
   store32(region,_hiz_width,44)
   store32(region,_hiz_height,48)
   store32(region,1,52)
   cmd_copy_image_to_buffer(cb,image,6,_hiz_destination,1,region)
   _=VkImageMemoryBarrierColor(bar,image,0x800,0x600,6,3)
   store32(bar,2,48)
   cmd_pipeline_barrier(cb,0x1000,0x300,0,0,0,0,0,1,bar)
   store64_h(_hiz_stamp,revision,0)
   memcpy(_hiz_stamp+8,vp,64)
   _hiz_stamp=0
}
