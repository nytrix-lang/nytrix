;; Record all lanes at the same ring index, including zero-work samples.
module core.os.render.viewer.engine.editor.scope(sample, clear, release, draw, paused, size, read)
use core
use core.math (min,max)
use core.tbuf (f64buf_store,f64buf_load)
use core.os.render.viewer.interface.toolkit.gui as gui

def int capacity=240
mut ptr samples=0
mut int cursor=0
mut int size=0
mut bool paused=false
mut int zoom=0
def list lanes=["Frame","Render","UI","Physics"]
def list colors=["text","ok","accent","warn"]
def list ranges=["Auto fit","8.33 ms","16.67 ms","33.33 ms","100 ms"]
def list bounds=[0.0,8.33333,16.66667,33.33333,100.0]

fn clear() { size=0 cursor=0 }

fn release() {
   if samples { free(samples) samples=0 }
   clear()
}

fn _valid_ms(f64 value) f64 {
   if value<0.0 || is_nan(value) || is_inf(value) { return 0.0 }
   value
}

fn sample(f64 frame,f64 render,f64 ui,f64 physics) {
   if paused || frame<=0.0 || is_nan(frame) || is_inf(frame) { return }
   if !samples { samples=malloc(32*capacity) }
   if !samples { return }
   f64buf_store(samples,cursor,frame)
   f64buf_store(samples,capacity+cursor,_valid_ms(render))
   f64buf_store(samples,2*capacity+cursor,_valid_ms(ui))
   f64buf_store(samples,3*capacity+cursor,_valid_ms(physics))
   cursor=(cursor+1)%capacity
   if size<capacity { size+=1 }
}

fn read(int lane,int age) f64 {
   if lane<0 || lane>=4 || age<0 || age>=size { return 0.0 }
   f64buf_load(samples,lane*capacity+(cursor+capacity-age-1)%capacity)
}

fn draw() {
   def f64 scale=gui.scale()
   def f64 gap=5.0*scale
   def f64 room=gui.remaining_w()
   def bool inline_range=room>=310.0*scale
   def f64 action_width=min(86.0*scale,(room-gap)*0.5)
   if gui.button("scope_pause",paused ? "Resume" : "Pause",action_width) { paused=!paused }
   gui.same_line(gap)
   if gui.button("scope_clear","Clear",action_width) { clear() }
   if inline_range { gui.same_line(gap) }
   zoom=gui.combo_box("scope_zoom","Range",ranges,zoom,min(126.0*scale,gui.remaining_w()),5)
   if size==0 { gui.text_colored(paused ? "Resume to collect frame timings." : "Waiting for a frame.","text_dim") return }
   def f64 h=gui.remaining_h(8.0*scale)
   if h<32.0*scale { return }
   gui.spacer_px(h)
   def rect=gui.last_item_rect()
   def x,y,w=float(rect[0]),float(rect[1]),float(rect[2])
   def wide=w>=604.0*scale
   def left=x+(wide ? 174.0*scale : 0.0)
   def width=w-(left-x)
   def height=h-10.0*scale
   mut limit=float(bounds[zoom])
   mut i=0
   if zoom==0 {
      while i<size { limit=max(limit,read(0,i)) i+=1 }
      limit=max(1.0,limit*1.05)
   }
   def pitch=width/float(max(32,size))
   def grid=gui.theme_color("border")
   i=0
   while i<=4 {
      _ = gui.paint_rect(left,y+height*float(i)*0.25,width,1.0,grid)
      i+=1
   }
   mut lane=0
   while lane<4 {
      def color=gui.theme_color(colors[lane])
      if wide {
         def row=y+float(lane)*20.0*scale
         gui.paint_text(x,row,lanes[lane],color)
         def value=read(lane,0)
         gui.paint_text(x+75.0*scale,row,f"{value:.2f}"+" ms")
      }
      i=0
      mut prev=0.0
      while i<size {
         def value=height*min(1.0,max(0.0,read(lane,i)/limit))
         if i==0 { prev=value }
         def px=left+width-float(i+1)*pitch
         _ = gui.paint_rect(px,y+height-max(value,prev),max(1.0,pitch),abs(value-prev)+1.5,color)
         prev=value
         i+=1
      }
      lane+=1
   }
   if wide && height>106.0*scale { gui.paint_text(x,y+88.0*scale,"Range   "+f"{limit:.1f}"+" ms",gui.theme_color("text_dim")) }
}
