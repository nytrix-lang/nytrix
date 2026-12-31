;; Keywords: viewer widgets ui controls panels os render
;; Small reusable UI widgets for viewer panels, controls, and editor chrome.
;; References:
;; - core.os.render.viewer.interface.toolkit.gui
module core.os.render.viewer.interface.toolkit.widgets(
   apply_colors, C_BG, C_PANEL, C_PANEL_ALT, C_BOX, C_LINE, C_TEXT, C_MUTED, C_DIM, C_ACCENT, C_ACCENT_HI,
   C_KEY_IDLE, C_KEY_HOVER, C_KEY_DOWN,
   text_w, text_h, text_right, text_center, hit, fits, preview, limit_text,
   panel, button, text_box, keycap, signal_chip, chip_w, sphere, axis
)

use core
use core.str as str
use core.math (clamp, max, min)
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.theme as appearance

def _initial = appearance.palette(appearance.preferred())
mut C_BG = _initial.get("bg_canvas")
mut C_PANEL = _initial.get("window")
mut C_PANEL_ALT = _initial.get("header")
mut C_BOX = _initial.get("surface")
mut C_LINE = _initial.get("border")
mut C_TEXT = _initial.get("text")
mut C_MUTED = _initial.get("text_dim")
mut C_DIM = _initial.get("surface_active")
mut C_ACCENT = _initial.get("accent")
mut C_ACCENT_HI = _initial.get("accent")
mut C_KEY_IDLE = _initial.get("surface")
mut C_KEY_HOVER = _initial.get("surface_hover")
mut C_KEY_DOWN = _initial.get("press")

fn apply_colors(dict parts) {
   "Refresh the standalone viewer controls when the GUI palette changes."
   C_BG = parts.get("bg_canvas", C_BG)
   C_PANEL = parts.get("window", C_PANEL)
   C_PANEL_ALT = parts.get("header", C_PANEL_ALT)
   C_BOX = parts.get("surface", C_BOX)
   C_LINE = parts.get("border", C_LINE)
   C_TEXT = parts.get("text", C_TEXT)
   C_MUTED = parts.get("text_dim", C_MUTED)
   C_DIM = parts.get("surface_active", C_DIM)
   C_ACCENT = parts.get("accent", C_ACCENT)
   C_ACCENT_HI = parts.get("accent", C_ACCENT_HI)
   C_KEY_IDLE = parts.get("surface", C_KEY_IDLE)
   C_KEY_HOVER = parts.get("surface_hover", C_KEY_HOVER)
   C_KEY_DOWN = parts.get("press", C_KEY_DOWN)
}

fn _field(f64 x,f64 y,f64 w,f64 h,f64 radius,any fill,any edge,f64 stroke) {
   gfx.draw_rect_rounded_sdf(x,y,w,h,radius,fill)
   gfx.draw_rect_rounded_sdf_outline(x,y,w,h,radius,stroke,edge)
}

fn text_w(any font, any label, any font_lg=0, any font_md=0, f64 px=9.5) f64 {
   "Measures `label` with the loaded font(cached); estimates per code point without one."
   def s = to_str(label)
   if is_int(font) && int(font) > 0 && s.len > 0 {
      def w = float(gfx.measure_text_fast(int(font), s).get(0, 0.0))
      if w > 0.0 { return w }
   }
   def char_w = font == font_lg ? 21.0 : (font == font_md ? 12.5 : px)
   float(str.utf8_len(s)) * char_w
}

fn text_h(any font, any font_lg=0, any font_md=0) f64 {
   "Returns the expected line height for a loaded UI font."
   font == font_lg ? 38.0 : (font == font_md ? 24.0 : 18.0)
}

fn text_right(any font, any label, f64 right_x, f64 y, any color, any font_lg=0, any font_md=0) int {
   "Draws a label aligned to a right edge."
   gfx.draw_text(font, label, right_x - text_w(font, label, font_lg, font_md), y, color)
   0
}

fn text_center(any font, any label, f64 cx, f64 y, any color, any font_lg=0, any font_md=0) int {
   "Draws a label centered around an x coordinate."
   gfx.draw_text(font, label, cx - text_w(font, label, font_lg, font_md) * 0.5, y, color)
   0
}

fn hit(f64 px, f64 py, f64 x, f64 y, f64 w, f64 h) bool {
   "Tests whether a point is inside a rectangle."
   px >= x && px < x + w && py >= y && py < y + h
}

fn fits(f64 y, f64 bottom, f64 h) bool {
   "Tests whether a block fits before a bottom edge."
   y + h <= bottom
}

fn preview(str s, int limit) str {
   "Returns an ASCII preview clipped with an ellipsis."
   if s.len <= limit { return s }
   if limit <= 3 { return str.str_slice(s, 0, limit) }
   str.str_slice(s, 0, limit - 3) + "..."
}

fn limit_text(str s, int limit) str {
   "Returns a UTF-8 safe prefix limited by codepoint count."
   if str.utf8_len(s) <= limit { return s }
   str.utf8_slice(s, 0, limit)
}

fn panel(any font_sm, f64 x, f64 y, f64 w, f64 h, str title, any accent=C_ACCENT) int {
   "Draws a compact titled panel frame."
   _field(x,y,w,h,8.0,C_PANEL_ALT,C_LINE,1.0)
   gfx.draw_rect_rounded_sdf(x+10.0,y+6.0,min(w-20.0,24.0),2.0,1.0,accent)
   gfx.draw_text(font_sm, title, x + 10.0, y + 13.0, C_MUTED)
   0
}

fn button(any font, str label, f64 x, f64 y, f64 w, f64 h, f64 mx, f64 my, bool click, any color=C_ACCENT) bool {
   "Draws a button and returns true on a clicked hover."
   def hover = hit(mx, my, x, y, w, h)
   def down = hover && click
   def fill = down ? C_KEY_DOWN : (hover ? C_KEY_HOVER : C_KEY_IDLE)
   def border = down ? C_ACCENT_HI : (hover ? color : C_LINE)
   _field(x,y,w,h,6.0,fill,border,down ? 2.0 : 1.0)
   gfx.draw_text(font, label, x + w * 0.5 - text_w(font, label) * 0.5, y + max(6.0, h * 0.26), C_TEXT)
   hover && click
}

fn text_box(any font_body, any font_small, str label, str value, f64 x, f64 y, f64 w, f64 h, bool active=false, bool caret=false, int max_chars=0) int {
   "Draws a single-line text box with optional active caret."
   def shown = preview(value, max_chars > 0 ? max_chars : int(max(8.0, (w - 28.0) / 9.8)))
   gfx.draw_text(font_small, label, x, y - 17.0, C_MUTED)
   _field(x,y,w,h,6.0,C_BOX,active ? C_ACCENT : C_LINE,active ? 2.0 : 1.0)
   gfx.draw_text(font_body, shown, x + 10.0, y + max(6.0, h * 0.24), value.len > 0 ? C_TEXT : C_MUTED)
   if active && caret {
      def cx = min(x + w - 14.0, x + 12.0 + text_w(font_body, shown))
      gfx.draw_rect(cx, y + 8.0, 2.0, max(8.0, h - 16.0), C_ACCENT_HI)
   }
   0
}

fn keycap(any font_md, f64 x, f64 y, f64 size, str label, bool pressed, any color=C_ACCENT) int {
   "Draws one fixed-size keyboard key."
   def fill = pressed ? C_KEY_DOWN : C_KEY_IDLE
   _field(x,y,size,size,6.0,fill,pressed ? color : C_LINE,pressed ? 2.0 : 1.0)
   text_center(font_md, label, x + size * 0.5, y + size * 0.5 - text_h(font_md, 0, font_md) * 0.5, C_TEXT, 0, font_md)
   0
}

fn chip_w(any font_sm, any label) f64 {
   "Returns a compact status chip width."
   max(52.0, text_w(font_sm, label) + 18.0)
}

fn signal_chip(any font_sm, f64 x, f64 y, str label, bool active, any color=C_ACCENT) f64 {
   "Draws a status chip and returns its width."
   def tw = text_w(font_sm, label)
   def w = max(52.0, tw + 18.0)
   _field(x,y,w,24.0,4.0,active ? C_KEY_DOWN : C_DIM,active ? color : C_LINE,1.0)
   gfx.draw_text(font_sm, label, x + (w - tw) * 0.5, y + 6.0, active ? C_TEXT : C_MUTED)
   w
}

fn sphere(f64 cx, f64 cy, f64 r, any color, bool active=false) int {
   "Draws a small lit circular control marker."
   def halo = active ? 0.14 : 0.08
   gfx.draw_circle(cx, cy, r + 14.0, gfx.color_alpha(color, halo))
   gfx.draw_circle(cx, cy, r, color)
   gfx.draw_circle(cx - r * 0.28, cy - r * 0.32, max(3.0, r * 0.28), gfx.color_alpha(C_TEXT, active ? 0.20 : 0.12))
   gfx.draw_circle_lines(cx, cy, r + 14.0, gfx.color_alpha(color, active ? 0.30 : 0.20), 1.5)
   0
}

fn axis(bool neg, bool pos) f64 {
   "Converts negative/positive button states to an axis value."
   mut out = 0.0
   if neg { out -= 1.0 }
   if pos { out += 1.0 }
   out
}

#main {
   assert(hit(5.0, 5.0, 0.0, 0.0, 10.0, 10.0) && !hit(12.0, 5.0, 0.0, 0.0, 10.0, 10.0), "widget hit")
   assert(fits(2.0, 10.0, 8.0) && !fits(3.0, 10.0, 8.0), "widget fit")
   assert(preview("abcdef", 4) == "a..." && limit_text("abc", 8) == "abc", "widget text")
   assert(axis(true, false) == -1.0 && axis(false, true) == 1.0, "widget axis")
   print("✓ viewer widgets test passed")
}
