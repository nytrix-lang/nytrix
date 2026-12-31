;; Crop a captured framebuffer to the complex plane and encode its RGBA pixels.
module core.os.render.viewer.graphics.sets.image(encode_png)
use core
use core.math.parse.img.png as png

fn encode_png(ptr source,int frame_w,int frame_h,int width,int height) any {
   "Encode the left-hand viewport, excluding the sidebar. Does not take ownership of the source buffer."
   if !source || width<=0 || height<=0 || width>frame_w || height>frame_h ||
   width>32768 || height>32768 || width*height>16777216 { return 0 }
   ;; PNG encoders consume length-bearing byte sequences, not raw pointers.
   def rgba=bytes(width*height*4)
   if !rgba || rgba.len!=width*height*4 { return 0 }
   def ptr dst=__ffi_untag_ptr(rgba)
   def ptr src=__ffi_untag_ptr(source)
   for y in range(height) { memcpy(dst+y*width*4,src+y*frame_w*4,width*4) }
   png.encode({"width":width,"height":height,"channels":4,"data":rgba})
}
