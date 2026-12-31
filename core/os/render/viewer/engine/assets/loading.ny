;; Keywords: engine loading progress assets async os ui render viewer scene
;; Loading state and progress UI helpers for model and asset changes.
;; References:
;; - core.os.render.viewer.graphics.assets.batch
;; - core.os.render.viewer.graphics.scene
module core.os.render.viewer.engine.assets.loading(draw_card, draw_status, draw_startup_card, draw_startup_status,
   status_commands, startup_commands, startup_status_commands, fit_text)
use core
use core.math
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui

fn _line(any value) str {
   if value == nil { return "" }
   def s = str.str_replace(to_str(value), "\n", " ")
   str.strip(str.str_replace(str.str_replace(s, "\r", " "), "\t", " "))
}

fn fit_text(str value, f64 width, any measure, bool keep_tail=false) str {
   "Fits one line against the supplied pixel measurement without splitting UTF-8 characters."
   if width <= 0.0 { return "" }
   if float(measure(value)) <= width { return value }
   def ell = "..."
   if float(measure(ell)) > width { return "" }
   def n = str.utf8_len(value)
   mut lo = 1
   mut hi = n - 1
   mut best = ell
   while lo <= hi {
      def count = int((lo + hi) / 2)
      def tail = keep_tail ? int(count / 2) : 0
      def candidate = str.utf8_slice(value, 0, count-tail) + ell + str.utf8_slice(value, n-tail, n)
      if float(measure(candidate)) <= width {
         best = candidate
         lo = count+1
      } else { hi = count-1 }
   }
   best
}

;; Command rows share the actual render geometry with CPU-only probes:
;; ["rect", [x,y,w,h], theme role, alpha]
;; ["text", [x,y,w,h], theme role, line, title font?, retain suffix?, centered?]
fn _pulse(f64 phase,int index) f64 {
   def f64 t=phase>=0.0 && phase<1e9 ? phase : 0.0
   0.575+0.275*cos(t*4.0-float(index)*2.0943951023931953)
}

fn status_commands(any viewport, any stage, any file, f64 scale=1.0, f64 progress=-1.0, f64 phase=0.0) list {
   "A nonmodal status in the bottom right. Only measured progress gets a track."
   if !is_list(viewport) || viewport.len!=4 || !(scale>0.0) { return [] }
   def vw,vh=float(viewport[2]),float(viewport[3])
   if vw<140.0*scale || vh<100.0*scale { return [] }
   def label=_line(stage),name=_line(file)
   def known=progress>=0.0 && progress<=1.0
   def margin=12.0*scale
   def w=min(320.0*scale,vw-2.0*margin)
   def h=(name.len>0 ? 52.0 : 34.0)*scale
   def x=float(viewport[0])+vw-w-margin
   def y=float(viewport[1])+vh-h-margin
   def tx=x+14.0*scale,tw=w-26.0*scale
   mut list out=[
      ["rect",[x,y,w,h],"popup",0.97],
      ["rect",[x+4.0*scale,y+6.0*scale,3.0*scale,h-12.0*scale],"accent",known ? 1.0 : _pulse(phase,0)],
      ["text",[tx,y+5.0*scale,tw,20.0*scale],"text",label.len>0 ? label : "Loading asset",false,false]
   ]
   if name.len>0 {
      out=out.append(["text",[tx,y+25.0*scale,tw,18.0*scale],"text_dim",name,false,true])
   }
   if known {
      def by=y+h-5.0*scale
      out=out.append(["rect",[tx,by,tw,3.0*scale],"surface_hover",1.0])
      if progress>0.0 { out=out.append(["rect",[tx,by,tw*progress,3.0*scale],"accent",1.0]) }
   }
   out
}

fn startup_status_commands(any viewport, any stage, any file, f64 scale=1.0, f64 phase=0.0) list {
   "A centered first-load card. Three tiles assemble upward on GPU upload. No estimated percentage."
   if !is_list(viewport) || viewport.len!=4 || !(scale>0.0) { return [] }
   def vw,vh=float(viewport[2]),float(viewport[3])
   if vw<140.0*scale || vh<100.0*scale { return [] }
   def label=_line(stage),name=_line(file)
   def w=min(304.0*scale,vw-24.0*scale)
   def h=(name.len>0 ? 98.0 : 76.0)*scale
   if vh<h+24.0*scale { return status_commands(viewport,label,name,scale,-1.0,phase) }
   def x=float(viewport[0])+(vw-w)*0.5
   def y=float(viewport[1])+(vh-h)*0.5
   def tx=x+14.0*scale,tw=w-28.0*scale
   mut list out=[["chamfer",[x,y,w,h],[0.05,0.05,0.09,0.95],12.0*scale]]
   def uploading=label=="Uploading scene"
   for i in range(3) {
      def wave=_pulse(phase,i)
      def rise=(wave-0.30)*14.0
      def px=x+w*0.5+(float(i)*16.0-22.0)*scale
      def py=y+(uploading ? 24.0-rise : 20.0-rise*0.5)*scale
      out=out.append(["rect",[px,py,12.0*scale,(uploading ? 4.0 : 6.0)*scale],"accent",wave])
   }
   out=out.append(["text",[tx,y+34.0*scale,tw,24.0*scale],"text",label.len>0 ? label : "Loading asset",true,false,true])
   if name.len>0 { out=out.append(["text",[tx,y+60.0*scale,tw,22.0*scale],"text_dim",name,false,true,true]) }
   out
}

fn startup_commands(f64 ww, f64 wh, any label, f64 scale=1.0, f64 phase=0.0) list {
   "Compatibility layout for callers supplying a single startup label."
   startup_status_commands([0.0,0.0,ww,wh],"Loading",label,scale,phase)
}

fn _chamfer_left(f64 x, f64 y, f64 cut, f64 yy) f64 {
   x+max(0.0,min(cut,cut-(yy-y)))
}

fn _chamfer_right(f64 x, f64 w, f64 y, f64 h, f64 cut, f64 yy) f64 {
   x+w-max(0.0,min(cut,cut-(y+h-yy)))
}

fn _chamfer_edge_cov(f64 x, f64 y, f64 w, f64 h, f64 cut, f64 top, f64 bot, int px) f64 {
   ;; Fraction of the pixel column inside the polygon across this scanline
   ;; band, sampled vertically so diagonal cuts get true subpixel coverage.
   def int samples = 8
   def f64 step = (bot-top)/float(samples)
   mut f64 sum = 0.0
   for s in range(samples) {
      def f64 ys = top+(float(s)+0.5)*step
      def f64 l = _chamfer_left(x,y,cut,ys)
      def f64 r = _chamfer_right(x,w,y,h,cut,ys)
      sum += max(0.0,min(float(px+1),r)-max(float(px),l))
   }
   sum/float(samples)
}

fn _draw_chamfer(f64 x, f64 y, f64 w, f64 h, f64 cut, f64 cr, f64 cg, f64 cb, f64 ca) {
   ;; Scanline fill with subpixel coverage on the cut diagonal corners so the
   ;; panel and progress bar edges stay smooth at every scale.
   if w <= 0.0 || h <= 0.0 || ca <= 0.0 { return }
   if cut <= 0.5 {
      gfx.draw_rect_fast(x,y,w,h,gfx.color_pack(cr,cg,cb,ca))
      return
   }
   def int py0 = int(floor(y)), py1 = int(ceil(y+h))
   for py in range(py0,py1) {
      def f64 top = max(y,float(py)), bot = min(y+h,float(py+1))
      if bot <= top { continue }
      def f64 vcov = bot-top
      mut f64 lmin = 1e30, lmax = -1e30, rmin = 1e30, rmax = -1e30
      for s in range(8) {
         def f64 ys = top+(float(s)+0.5)/8.0*(bot-top)
         def f64 l = _chamfer_left(x,y,cut,ys)
         def f64 r = _chamfer_right(x,w,y,h,cut,ys)
         lmin=min(lmin,l) lmax=max(lmax,l)
         rmin=min(rmin,r) rmax=max(rmax,r)
      }
      if rmax <= lmin { continue }
      def int start = int(ceil(lmax)), end = int(floor(rmin))
      def int x0 = int(floor(lmin)), x1 = int(ceil(rmax))
      def int edge_stop = end > start ? start : x1
      if end > start {
         gfx.draw_rect_fast(float(start),float(py),float(end-start),1.0,
            gfx.color_pack(cr,cg,cb,ca*vcov))
      }
      for px in range(x0,edge_stop) {
         def f64 cov = _chamfer_edge_cov(x,y,w,h,cut,top,bot,px)*vcov
         if cov > 0.001 {
            gfx.draw_rect_fast(float(px),float(py),1.0,1.0,gfx.color_pack(cr,cg,cb,ca*cov))
         }
      }
      if end > start {
         for px in range(end,x1) {
            def f64 cov = _chamfer_edge_cov(x,y,w,h,cut,top,bot,px)*vcov
            if cov > 0.001 {
               gfx.draw_rect_fast(float(px),float(py),1.0,1.0,gfx.color_pack(cr,cg,cb,ca*cov))
            }
         }
      }
   }
}

fn _draw_commands(list commands, int title_font, int ui_font) bool {
   for cmd in commands {
      def r = cmd[1]
      def x, y, w, h = float(r[0]), float(r[1]), float(r[2]), float(r[3])
      def role = cmd[0] == "fill" || cmd[0] == "round" || cmd[0] == "chamfer" ? "" : to_str(cmd[2])
      if cmd[0] == "chamfer" {
         ;; The top-left and bottom-right corners are cut diagonally.
         def c = cmd[2]
         _draw_chamfer(x,y,w,h,float(cmd[3]),float(c[0]),float(c[1]),float(c[2]),float(c[3]))
      } elif cmd[0] == "round" {
         gfx.draw_rect_rounded_sdf(x,y,w,h,float(cmd[3]),cmd[2])
      } elif cmd[0] == "fill" {
         def c = cmd[2]
         gfx.draw_rect_fast(x,y,w,h,gfx.color_pack(float(c[0]),float(c[1]),float(c[2]),float(c[3])))
      } elif cmd[0] == "rect" {
         gfx.draw_rect_fast(x,y,w,h,gui.theme_color_u32(role,float(cmd[3])))
      } else {
         def font = bool(cmd[4]) ? title_font : ui_font
         def value = to_str(cmd[3])
         if value.len > 0 {
            def measure = fn(str s) f64 {
               def measured = float(gfx.measure_text_fast(font,s).get(0,0.0))
               ;; The builtin fallback advances by raw bytes at 1.45*6 pixels.
               measured > 0.0 ? measured : float(s.len)*8.7
            }
            def fitted = fit_text(value,w,measure,bool(cmd[5]))
            if fitted.len > 0 {
               def text_h = float(gfx.measure_text_fast(font,fitted).get(1,0.0))
               if text_h <= h {
                  def text_x = bool(cmd.get(6,false)) ? x+max(0.0,(w-measure(fitted))*0.5) : x
                  ;; A glyph can have bearings outside its measured advance.
                  gfx.scissor_push(x,y,w,h)
                  gfx.draw_text(font,fitted,text_x,y,gui.theme_color(role))
                  gfx.scissor_pop()
               }
            }
         }
      }
   }
   commands.len > 0
}

fn draw_status(any viewport, int ui_font, any stage, any file, f64 scale=1.0, f64 progress=-1.0, int title_font=0, f64 phase=-1.0) bool {
   "Draws loading status over the viewport without dimming the scene or capturing input."
   def f64 t = phase >= 0.0 ? phase : float(ticks())*1e-9
   _draw_commands(status_commands(viewport,stage,file,scale,progress,t),title_font != 0 ? title_font : ui_font,ui_font)
}

fn draw_card(f64 phase, f64 ww, f64 wh, int title_font, int ui_font, any label, any detail="Preparing asset") bool {
   "Compatibility entry point for the compact status card on an undocked viewport."
   draw_status([0.0,0.0,ww,wh],ui_font,detail,label,gui.scale())
}

fn draw_startup_status(any viewport, int title_font, int ui_font, any stage, any file, f64 scale=1.0, f64 phase=0.0) bool {
   "Draws the first-load status within the empty viewport. The caller supplies real stage and file labels."
   _draw_commands(startup_status_commands(viewport,stage,file,scale,phase),title_font,ui_font)
}

fn draw_startup_card(f64 ww, f64 wh, int title_font, int ui_font, any label, f64 scale=1.0, f64 phase=0.0) bool {
   "Draws a centered status card on an otherwise empty startup frame."
   draw_startup_status([0.0,0.0,ww,wh],title_font,ui_font,"Loading",label,scale,phase)
}

#main {
   assert(status_commands([0.0,0.0,800.0,450.0],"Preparing asset","Milky.glb",1.0,-1.0,0.5).len == 4, "loading status commands")
   assert(status_commands([0.0,0.0,800.0,450.0],"Preparing asset","Milky.glb",1.0,0.5).len == 6, "loading status progress")
   print("✓ viewer loading self-test passed")
}
