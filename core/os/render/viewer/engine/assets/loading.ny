;; Keywords: engine loading progress assets async os ui render viewer scene
;; Loading state and progress UI helpers for model and asset changes.
;; References:
;; - core.os.render.viewer.assets.batch
;; - core.os.render.viewer.scene
module core.os.render.viewer.engine.assets.loading(draw_card, draw_status, draw_startup_card, draw_startup_status,
   status_commands, startup_commands, startup_status_commands, fit_text)
use core
use core.math
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.toolkit.gui as gui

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
fn status_commands(any viewport, any stage, any file, f64 scale=1.0, f64 progress=-1.0) list {
   "Returns a small nonmodal status card inside the viewport's bottom-right corner. Progress is a supplied fraction or unknown."
   if !is_list(viewport) || viewport.len != 4 || !(scale > 0.0) { return [] }
   def vw, vh = float(viewport[2]), float(viewport[3])
   if vw < 140.0*scale || vh < 120.0*scale { return [] }
   def label = _line(stage)
   def name = _line(file)
   def known = progress >= 0.0 && progress <= 1.0
   def margin = 12.0*scale
   def w = min(320.0*scale, vw-2.0*margin)
   def h = (name.len > 0 ? 52.0 : 34.0)*scale + (known ? 4.0*scale : 0.0)
   def x = float(viewport[0])+vw-w-margin
   def y = float(viewport[1])+vh-h-margin
   def tx = x+14.0*scale
   def tw = w-26.0*scale
   mut out = [
      ["rect", [x,y,w,h], "popup", 0.92],
      ["rect", [x+5.0*scale,y+8.0*scale,2.0*scale,h-16.0*scale], "accent", 0.9],
      ["text", [tx,y+8.0*scale,tw,18.0*scale], "text", label.len > 0 ? label : "Loading asset", false, false]
   ]
   if name.len > 0 {
      out = out.append(["text", [tx,y+26.0*scale,tw,18.0*scale], "text_dim", name, false, true])
   }
   if known {
      def by = y+h-5.0*scale
      out = out.append(["rect", [tx,by,tw,2.0*scale], "surface_hover", 1.0])
      if progress > 0.0 {
         out = out.append(["rect", [tx,by,tw*progress,2.0*scale], "accent", 1.0])
      }
   }
   out
}

fn startup_status_commands(any viewport, any stage, any file, f64 scale=1.0, f64 phase=0.0) list {
   "Returns a quiet centered first-load status with indeterminate dots. Phase is elapsed seconds, independent of work completed."
   if !is_list(viewport) || viewport.len != 4 || !(scale > 0.0) { return [] }
   def vw, vh = float(viewport[2]), float(viewport[3])
   if vw < 140.0*scale || vh < 100.0*scale { return [] }
   def label = _line(stage)
   def name = _line(file)
   def margin = 12.0*scale
   def w = min(304.0*scale,vw-2.0*margin)
   def h = (name.len > 0 ? 98.0 : 76.0)*scale
   if vh < h+2.0*margin { return status_commands(viewport,label,name,scale) }
   def x = float(viewport[0])+(vw-w)*0.5
   def y = float(viewport[1])+(vh-h)*0.5
   def tx = x+14.0*scale
   def tw = w-28.0*scale
   def cx = x+w*0.5
   mut out = [
      ["rect", [x,y,w,h], "popup", 0.90]
   ]
   ;; Three fixed-size dots crossfade smoothly in a repeating wave. No
   ;; track, sweep length, counter or fill is tied to elapsed time.
   def t = phase >= 0.0 && phase < 1e9 ? phase : 0.0
   for i in range(3) {
      def pulse = 0.5+0.5*sin(t*4.0-float(i)*2.09439510239)
      def dx = cx+(float(i)-1.0)*11.0*scale-2.5*scale
      out = out.append(["rect", [dx,y+17.0*scale,5.0*scale,5.0*scale], "accent", 0.30+0.55*pulse])
   }
   out = out.append(["text", [tx,y+34.0*scale,tw,24.0*scale], "text", label.len > 0 ? label : "Loading asset", true, false, true])
   if name.len > 0 {
      out = out.append(["text", [tx,y+62.0*scale,tw,20.0*scale], "text_dim", name, false, true, true])
   }
   out
}

fn startup_commands(f64 ww, f64 wh, any label, f64 scale=1.0, f64 phase=0.0) list {
   "Compatibility layout for callers supplying a single startup label."
   startup_status_commands([0.0,0.0,ww,wh],"NYTRIX",label,scale,phase)
}

fn _draw_commands(list commands, int title_font, int ui_font) bool {
   for cmd in commands {
      def r = cmd[1]
      def x, y, w, h = float(r[0]), float(r[1]), float(r[2]), float(r[3])
      def role = to_str(cmd[2])
      if cmd[0] == "rect" {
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

fn draw_status(any viewport, int ui_font, any stage, any file, f64 scale=1.0, f64 progress=-1.0) bool {
   "Draws loading status over the viewport without dimming the scene or capturing input."
   _draw_commands(status_commands(viewport,stage,file,scale,progress),ui_font,ui_font)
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
   draw_startup_status([0.0,0.0,ww,wh],title_font,ui_font,"NYTRIX",label,scale,phase)
}

#main {
   assert(status_commands([0.0,0.0,800.0,450.0],"Preparing asset","Duck.glb").len == 4, "loading status commands")
   print("✓ viewer loading self-test passed")
}
