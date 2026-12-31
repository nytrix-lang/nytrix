;; Pixel text built from a font's rasterized glyphs. Layout owns only run data.
module core.os.render.viewer.interface.text.pixel(build_layout,draw,draw_grid)
use core
use core.os.render as gfx
use core.os.render.viewer.base.host.batch as batch
use core.os.ui.font.truetype as ttf
use core.str as str
use core.math (min,max,round)

fn build_layout(str font_path,str text,int size) any {
   if size<1 || size>256 { return 0 }
   def font=ttf.load_path(font_path)
   if !is_dict(font) { return 0 }
   ;; Both raster backends convert this scale to the nominal integer ppem,
   ;; which must also be used for advances and kerning.
   def scale=ttf.scale_for_pixel_height(font,size)
   mut runs=[]
   mut pen=0
   mut previous=0
   mut left=0
   mut top=0
   mut right=0
   mut bottom=0
   mut ink=false
   mut i=0
   ;; Boot labels use ASCII. Reject unsupported input until UTF-8 shaping is available.
   while i<text.len {
      def cp=int(str.byte_at(text,i)) & 255
      if cp<32 || cp>126 { ttf.unload(font) return 0 }
      def glyph=ttf.get_glyph_index(font,cp)
      if previous!=0 { pen+=round(ttf.get_kern(font,previous,glyph,size)) }
      def bm=ttf.get_glyph_bitmap(font,scale,scale,glyph)
      mut gr=[]
      if is_dict(bm) {
         def w=int(bm.get("width",0)),h=int(bm.get("height",0))
         def data=bm.get("data",0)
         def ox=pen+int(bm.get("xoff",0)),oy= -int(bm.get("yoff",0))
         if data && w>0 && h>0 {
            for y in range(h) {
               mut x=0
               while x<w {
                  def coverage=int(load8(data,(y*w+x)*4+3))
                  if coverage>0 {
                     def start=x
                     x+=1
                     while x<w && int(load8(data,(y*w+x)*4+3))==coverage { x+=1 }
                     def rx=ox+start,ry=oy+y
                     if !ink {
                        left=rx top=ry right=ox+x bottom=ry+1 ink=true
                     } else {
                        left=min(left,rx) top=min(top,ry)
                        right=max(right,ox+x) bottom=max(bottom,ry+1)
                     }
                     gr=gr.append([rx,ry,x-start,coverage])
                  } else { x+=1 }
               }
            }
         }
         if data { free(data) }
      }
      runs=runs.append(gr)
      pen+=round(float(ttf.get_hmetrics(font,glyph,size).get(0,0.0)))
      previous=glyph
      i+=1
   }
   ttf.unload(font)
   {"glyphs":runs,"left":left,"top":top,"width":max(0,right-left),"height":max(0,bottom-top),"advance":pen}
}

fn draw(dict lay,f64 x,f64 y,f64 cell,int color,f64 alpha=1.0,int visible=1000000,
   bool queued=false,f64 scale=1.0,f64 tx=0.0,f64 ty=0.0) {
   if cell<=0.0 || alpha<=0.0 { return }
   def glyphs=lay.get("glyphs",[])
   def left=int(lay.get("left",0)),top=int(lay.get("top",0))
   for i in range(int(min(glyphs.len,max(0,visible)))) {
      for run in glyphs[i] {
         def rx=x+float(int(run[0])-left)*cell
         def ry=y+float(int(run[1])-top)*cell
         ;; Snap both edges after the full transform. Adjacent runs share
         ;; the same edge even at odd framebuffer sizes or fractional scales.
         def x0=round(tx+rx*scale),y0=round(ty+ry*scale)
         def x1=round(tx+(rx+float(run[2])*cell)*scale),y1=round(ty+(ry+cell)*scale)
         if x1<=x0 || y1<=y0 { continue }
         def packed=(color & 0x00ffffff) | (round(min(1.0,alpha)*float(run.get(3,255)))<<24)
         if queued { batch.queue_rect(float(x0),float(y0),float(x1-x0),float(y1-y0),packed) }
         else { gfx.draw_rect_fast(float(x0),float(y0),float(x1-x0),float(y1-y0),packed) }
      }
   }
}

;; The boot path uses a discrete pixel grid: no fractional transforms or
;; optional scale arguments enter the actual draw commands.
fn draw_grid(dict lay,int x,int y,int cell,int color,int alpha8,int visible,bool queued) {
   if cell<=0 || alpha8<=0 { return }
   def list glyphs=lay.get("glyphs",[])
   def int left=int(lay.get("left",0))
   def int top=int(lay.get("top",0))
   def int count=min(glyphs.len,max(0,visible))
   for i in range(count) {
      def list runs=glyphs[i]
      for r in runs {
         def list run=r
         def int rx=x+(int(run[0])-left)*cell
         def int ry=y+(int(run[1])-top)*cell
         def int rw=int(run[2])*cell
         def int packed=(color&0xffffff)|(((alpha8*int(run.get(3,255))+127)/255)<<24)
         if queued { batch.queue_rect(float(rx),float(ry),float(rw),float(cell),packed) }
         else { gfx.draw_rect_fast(float(rx),float(ry),float(rw),float(cell),packed) }
      }
   }
}
