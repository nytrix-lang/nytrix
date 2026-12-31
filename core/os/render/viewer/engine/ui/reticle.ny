;; Composite all the ticks against the live framebuffer in one draw.
module core.os.render.viewer.engine.ui.reticle(begin,tick,flush)
use core
use core.os.render as gfx
use core.os.render.viewer.base.shared as vertex

mut ptr buffer=0
mut int count=0

fn begin() {
   if !buffer { buffer=malloc(30*vertex.VERTEX_STRIDE) }
   count=0
}

fn tick(f64 x,f64 y,f64 w,f64 h,f64 alpha=1.0) {
   if !buffer || count>=30 || alpha<=0.0 { return }
   def int c=gfx.color_pack(alpha,alpha,alpha,alpha)
   for i in range(6) {
      def f64 px=i==1 || i==2 || i==4 ? x+w : x
      def f64 py=i==2 || i>=4 ? y+h : y
      _=vertex.store_vertex64_typed(buffer,count,px,py,0.0,0.0,0.0,c,0)
      count+=1
   }
}

fn flush() bool {
   if count==0 { return false }
   ;; Premultiplied white times (1 - destination) plus (1 - alpha)
   ;; times destination. At full opacity each channel is complemented.
   def int prior=gfx.blend_mode()
   def previous=prior==11 ? gfx.blend_factors(prior) : nil
   _=gfx.set_blend_factors(7,3)
   def bool ok=gfx.draw_vertices(buffer,count,-1)
   if prior==11 { _=gfx.set_blend_factors(int(previous[0]),int(previous[1])) }
   else { _=gfx.set_blend_mode(prior) }
   count=0
   ok
}
