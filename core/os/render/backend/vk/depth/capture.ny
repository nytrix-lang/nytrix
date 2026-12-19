;; GPU-only D32 -> R32_SFLOAT capture. D32 color aliasing is not legal with
;; vkCmdCopyImage; copy its depth aspect to a transfer buffer, then copy the
;; identical IEEE float bytes into a sampleable color image instead.
module core.os.render.backend.vk.depth.capture(record)
use core
use core.os.render.backend.vk.vulkan

fn record(any cb, handle source, handle target, handle buffer, ptr scratch, int w, int h) {
   ;; Called outside the render pass after depth attachment STORE.
   ;; The same scratch buffer is used in queue order across frames.
   def bar = scratch
   def region = scratch + 72
   def mb = scratch + 128
   memset(mb, 0, 24)
   store32(mb, 46, 0) ;; VkMemoryBarrier
   store32(mb, 0x800, 16) ;; preceding transfer read
   store32(mb, 0x1000, 20)
   cmd_pipeline_barrier(cb, 0x1000, 0x1000, 0, 1, mb, 0, 0, 0, 0)
   VkImageMemoryBarrierColor(bar, source, 0x600, 0x800, 3, 6)
   store32(bar, 2, 48) ;; depth aspect
   cmd_pipeline_barrier(cb, 0x300, 0x1000, 0, 0, 0, 0, 0, 1, bar)
   memset(region, 0, 56)
   store32(region, 2, 16)
   store32(region, 1, 28)
   store32(region, w, 44)
   store32(region, h, 48)
   store32(region, 1, 52)
   cmd_copy_image_to_buffer(cb, source, 6, buffer, 1, region)
   store32(mb, 0x1000, 16)
   store32(mb, 0x800, 20)
   cmd_pipeline_barrier(cb, 0x1000, 0x1000, 0, 1, mb, 0, 0, 0, 0)
   ;; Target may have been sampled two frames ago. Discard its old contents
   ;; after ordering all prior fragment reads before the transfer writes.
   VkImageMemoryBarrierColor(bar, target, 0x20, 0x1000, 5, 7)
   cmd_pipeline_barrier(cb, 0x80, 0x1000, 0, 0, 0, 0, 0, 1, bar)
   store32(region, 1, 16)
   cmd_copy_buffer_to_image(cb, buffer, target, 7, 1, region)
   VkImageMemoryBarrierColor(bar, target, 0x1000, 0x20, 7, 5)
   cmd_pipeline_barrier(cb, 0x1000, 0x80, 0, 0, 0, 0, 0, 1, bar)
   VkImageMemoryBarrierColor(bar, source, 0x800, 0x600, 6, 3)
   store32(bar, 2, 48)
   cmd_pipeline_barrier(cb, 0x1000, 0x300, 0, 0, 0, 0, 0, 1, bar)
}
