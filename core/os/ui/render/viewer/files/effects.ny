;; Manager's non-destructive image and reference scene effects.
module core.os.ui.render.viewer.files.effects(init_effects, effect_key, backdrop, controls, panel_visible, toggle_panel)
use core
use core.common as common
use core.math (sin, cos, max, min)
use core.os.ui.window.consts as keyc
use core.os.ui.render as gfx
use core.os.ui.render.postfx as fx
use core.os.ui.render.viewer.gui as gui

mut bool _scene = false
mut bool _panel = true

fn scene(f64 w, f64 h, f64 t) any {
   ;; Sky, sun, hills, a row of saturated swatches, and a grey ramp: enough
   ;; color and contrast to judge every effect.
   gfx.draw_rect_gradient_v(0, 0, int(w), int(h * 0.62), [0.16, 0.36, 0.72, 1.0], [0.95, 0.62, 0.42, 1.0])
   gfx.draw_rect_gradient_v(0, int(h * 0.62), int(w), int(h * 0.38) + 1, [0.18, 0.42, 0.22, 1.0], [0.06, 0.16, 0.08, 1.0])
   def f64 sx = w * 0.70 + cos(t * 0.3) * w * 0.05
   def f64 sy = h * 0.34 + sin(t * 0.3) * h * 0.03
   gfx.draw_circle(sx, sy, h * 0.11, [1.0, 0.93, 0.62, 1.0])
   gfx.draw_circle(sx, sy, h * 0.15, [1.0, 0.86, 0.50, 0.25])
   mut int i = 0
   while i < 7 {
      def f64 fi = float(i)
      def f64 x = w * 0.06 + fi * w * 0.075
      def list cols = [[0.95, 0.20, 0.25, 1.0], [0.98, 0.58, 0.12, 1.0], [0.98, 0.88, 0.18, 1.0], [0.25, 0.80, 0.35, 1.0],
         [0.18, 0.62, 0.95, 1.0], [0.48, 0.32, 0.90, 1.0], [0.92, 0.38, 0.72, 1.0]]
      gfx.draw_rect(x, h * 0.70, w * 0.06, h * 0.10, cols.get(i, [1.0, 1.0, 1.0, 1.0]))
      i += 1
   }
   i = 0
   while i < 16 {
      def f64 g = float(i) / 15.0
      gfx.draw_rect(w * 0.06 + float(i) * w * 0.033, h * 0.84, w * 0.033, h * 0.06, [g, g, g, 1.0])
      i += 1
   }
   0
}

fn init_effects(bool demo=false) {
   _scene = demo
   _panel = true
   fx.set_mask(common.env_int_clamped("NY_POSTFX_MASK", demo ? 64 : 0, 0, 255))
}

fn panel_visible() bool { _panel }

fn toggle_panel() { _panel = !_panel }

fn backdrop(dict p, f64 w, f64 h, f64 top) {
   def t = gfx.get_time()
   def tex = int(p.get("texture", -1))
   def scale = gui.scale()
   def room = w - (_panel && w > 620.0 * scale ? 304.0 * scale : 0.0)
   def available = h - top
   if available < 1.0 { return }
   def item = p.get("result")
   def iw = float(item.get("width", 1))
   def ih = float(item.get("height", 1))
   def fit = min(room / iw, available / ih)
   def zoom = float(p.get("zoom", 1.0)) * fit
   def rw = _scene ? room : max(1.0, float(int(iw * zoom + 0.5)))
   def rh = _scene ? available : max(1.0, float(int(ih * zoom + 0.5)))
   def x = float(int((room - rw) * 0.5))
   def y = float(int(top + (available - rh) * 0.5))
   if !gfx.scissor_push(max(x, 0.0), max(y, top), min(rw, room), min(rh, available)) { return }
   gfx.set_ortho_2d(-x, w - x, h - y, -y)
   if _scene { scene(rw, rh, t) }
   elif tex > 0 { gfx.draw_rect_tex(0.0, 0.0, rw, rh, tex, 1.0, 1.0, 1.0, 1.0) }
   if !p.get("original", false) { fx.apply(rw, rh, t) }
   gfx.scissor_pop()
   gfx.set_ortho_2d(0.0, w, h, 0.0)
}

fn controls(dict p, f64 y, f64 w, f64 h) any {
   if !_panel { return 0 }
   def scale = gui.scale()
   def pw = min(w, 304.0 * scale)
   def rect = [w - pw, y, pw, h]
   if !gui.window_visible("fx_panel") { gui.show_window("fx_panel", true) }
   gui.apply_window_rect("fx_panel", rect)
   if !gui.begin_window("fx_panel", "", w - pw, y, pw, h, {"titlebar":false, "movable":false, "resizable":false, "closable":false}) { return 0 }
   gui.text("Image effects")
   gui.text_colored("1–8 toggle   0 off   Tab hide", "text_dim")
   if !p.get("demo", false) {
      gui.layout_row([0.0])
      _scene = gui.checkbox("scene", "Use test scene", _scene)
   }
   gui.layout_row([0.0, 0.0])
   if gui.button("off", "Turn off all") { fx.disable_all() p["original"] = false }
   if gui.button("compare", p.get("original", false) ? "Show edits" : "Original") {
      p["original"] = !p.get("original", false)
   }
   gui.tooltip("Compare with the unmodified image without losing the settings")
   gui.separator()
   ;; Bound to a typed local: `.len` read straight off the imported list
   ;; global is wrong on --native-only (etc/docs/learn/quirks.md, open representation defects).
   def list effects = fx.EFFECTS
   def titles = ["Tint", "Glow", "Invert", "Fade", "Grain", "Scanlines", "Vignette", "Letterbox"]
   gui.begin_scroll_area("effect_list", 0.0, max(50.0, gui.remaining_h() - 34.0 * scale))
   mut int i = 0
   while i < effects.len {
      def str name = to_str(effects.get(i, ""))
      gui.push_id("e" + to_str(i))
      def bool was = fx.enabled(name)
      gui.spacer_px(6.0 * scale)
      gui.layout_row([0.0])
      def bool on = gui.toggle("on", to_str(i + 1) + "   " + titles[i], was)
      if on != was { fx.enable(name, on) p["original"] = false }
      if on {
         mut f64 lo = 0.0
         mut f64 hi = 1.0
         if name == "letterbox" {
            lo = 1.2
            hi = 3.0
         }
         def f64 cur = fx.amount(name)
         def f64 next = gui.slider_float("amt", "amount", cur, lo, hi, 0.0)
         if next != cur { fx.set_amount(name, next) p["original"] = false }
         if name == "tint" || name == "glow" || name == "fade" {
            def c = fx.effect_color(name)
            def r = gui.slider_float("r", "Red", c[0], 0.0, 1.0)
            def g = gui.slider_float("g", "Green", c[1], 0.0, 1.0)
            def b = gui.slider_float("b", "Blue", c[2], 0.0, 1.0)
            if r != c[0] || g != c[1] || b != c[2] {
               fx.set_effect_color(name, r, g, b)
               p["original"] = false
            }
         }
      }
      gui.pop_id()
      i += 1
   }
   gui.end_scroll_area()
   gui.separator()
   gui.text_colored(p.get("original", false) ? "Original image" : to_str(fx.last_passes()) + (fx.last_passes() == 1 ? " pass" : " passes") + "   /   " + gfx.get_active_backend_name(), "text_dim")
   gui.end_window()
   0
}

fn effect_key(int k) any {
   def list effects = fx.EFFECTS
   if k >= keyc.KEY_1 && k <= keyc.KEY_8 { fx.toggle(to_str(effects.get(k - keyc.KEY_1, ""))) }
   if k == keyc.KEY_0 { fx.disable_all() }
   if k == keyc.KEY_TAB { _panel = !_panel }
   0
}
