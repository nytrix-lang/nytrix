;; Keywords: viewer app runtime ui editor os render
;; Public viewer facade that wires runtime, window, input, and UI helpers together.
;; References:
;; - core.os.render.viewer.base.host.runtime
;; - core.os.render.viewer.base.host.loop
module core.os.render.viewer(
   new_text_context, set_font, begin_text, flush_text, text_run_count, text_char_count,
   FONT_CANDIDATES, TERMINAL_FONT_DEFAULT, TERMINAL_FONT_CANDIDATES,
   default_override, default_font_size, font_filter_mode, default_font_filter,
   font_from_candidates, terminal_font_map, terminal_cell_size, terminal_grid_size, normalize_mod,
   framebuffer_size, mouse_view, hit,
   text_w, queue_text, fit_text, draw_text_fit, draw_text_right_fit, line_h,
   rect, panel, draw_axis_meter, draw_button_chip, draw_stage_frame,
   controller_fit_scale, draw_controller,
   C_BG, C_PANEL, C_PANEL_ALT, C_IDLE, C_TEXT, C_MUTED, C_SUBTLE, C_ACCENT,
   C_ACCENT_SOFT, C_ACTIVE, C_ACTIVE_SOFT, C_BLACK, C_MID, C_STICK, CONTROLLER_DRAW_SCALE,
   term, vterm, gamepad, dock, keyboard, clipboard, widgets, assets, icons, gizmo, gui, editor,
   app, batch, bootstrap, idle, loop, runtime
)

use core
use core.math (clamp, max)
use core.os.render.window.consts
use core.os.render
use core.os.render.window as ui_window
use core.os.render.window.native as win_native
use core.os.render.viewer.apps.term
use core.os.render.viewer.apps.term.vterm
use core.os.render.viewer.apps.term.terminal as terminal_api
use core.os.render.viewer.interface.events.gamepad
use core.os.render.viewer.interface.toolkit.dock
use core.os.render.viewer.interface.events.keyboard
use core.os.render.viewer.interface.events.clipboard
use core.os.render.viewer.interface.toolkit.widgets
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render.viewer.interface.toolkit.icons
use core.os.render.viewer.interface.toolkit.gizmo
use core.os.render.viewer.interface.toolkit.gui
use core.os.render.viewer.apps.editor
use core.os.render.viewer.base.host.app
use core.os.render.viewer.base.host.batch
use core.os.render.viewer.base.host.bootstrap
use core.os.render.viewer.base.host.idle
use core.os.render.viewer.base.host.loop
use core.os.render.viewer.base.host.runtime
use core.str as str

;; Compatibility state for callers that do not supply their own context.
;; Keep one reusable context so text calls do not allocate a dict per call.
mut _default_text_context = 0

fn new_text_context(any font=0) dict {
   "Creates independent font, measurement, and text-batch state for one viewer."
   {"font": font, "widths": dict(64), "line_h": -1.0,
      "runs": [], "run_count": 0, "char_count": 0}
}

fn _text_context(any context) dict {
   if is_dict(context) { return context }
   if !is_dict(_default_text_context) {
      _default_text_context = {"font": 0, "widths": dict(64), "line_h": -1.0,
         "runs": [], "run_count": 0, "char_count": 0}
   }
   _default_text_context
}

fn _save_text_context(any context, dict state) int {
   0
}

def C_BG = vec4(0.0, 0.0, 0.0, 1.0)
def C_PANEL = vec4(0.031, 0.031, 0.031, 1.0)
def C_PANEL_ALT = vec4(0.075, 0.075, 0.094, 1.0)
def C_IDLE = vec4(0.082, 0.082, 0.106, 1.0)
def C_TEXT = vec4(0.961, 0.961, 0.965, 1.0)
def C_MUTED = vec4(0.776, 0.776, 0.792, 1.0)
def C_SUBTLE = vec4(0.502, 0.502, 0.529, 1.0)
def C_ACCENT = vec4(0.624, 0.525, 0.851, 1.0)
def C_ACCENT_SOFT = vec4(0.094, 0.075, 0.129, 1.0)
def C_ACTIVE = vec4(0.337, 0.239, 0.486, 1.0)
def C_ACTIVE_SOFT = vec4(0.149, 0.106, 0.208, 1.0)
def C_ACTIVE_HI = vec4(0.741, 0.663, 0.925, 1.0)
def C_ACTIVE_RING = vec4(0.431, 0.353, 0.588, 1.0)
def C_BLACK = vec4(0.0, 0.0, 0.0, 1.0)
def C_MID = vec4(0.157, 0.145, 0.192, 1.0)
def C_STICK = vec4(0.225, 0.212, 0.279, 1.0)

;; Controller-only palette. Keep this isolated from generic GUI button colors.
;; Important: face/menu/bumper/D-pad/stick/trigger all reuse this same palette.
;; There are no per-button colors, so A/B/X/Y, menu buttons, and bumpers cannot drift
;; into green/blue/red depending on the control identity or a shared GUI theme tweak.
def C_PAD_IDLE = vec4(0.078, 0.075, 0.098, 1.0)
def C_PAD_EDGE = vec4(0.315, 0.294, 0.395, 1.0)
def C_PAD_DOWN = vec4(0.765, 0.644, 1.0, 1.0)
def C_PAD_DOWN_EDGE = C_TEXT
def C_PAD_AXIS = C_PAD_DOWN
def C_PAD_MARK = C_PAD_DOWN
def CONTROLLER_DRAW_SCALE = 0.86
def FONT_CANDIDATES = assets.MONO_FONT_CANDIDATES
def TERMINAL_FONT_DEFAULT = assets.TERM_FONT_DEFAULT
def TERMINAL_FONT_CANDIDATES = assets.TERM_FONT_CANDIDATES

fn _packed_color(color) int {
   if is_int(color) { return int(color) }
   color_pack(
      float(color.get(0, 1.0)),
      float(color.get(1, 1.0)),
      float(color.get(2, 1.0)),
      float(color.get(3, 1.0)),
   )
}

;; Returns true when rect.
fn rect(any x, any y, any w, any h, any color) bool {
   draw_rect_fast(float(x), float(y), float(w), float(h), _packed_color(color))
}

fn _round_rect(any x, any y, any w, any h, any radius, any color) bool {
   draw_rect_rounded_sdf(x, y, w, h, radius, color)
}

fn _disc(any cx, any cy, any radius, any color) bool {
   draw_rect_rounded_sdf(cx - radius, cy - radius, radius * 2.0, radius * 2.0, radius, color)
}

;; Returns the result of the `text_w` operation.
fn text_w(any label, any context=nil) f64 {
   def state = _text_context(context)
   def widths = state.get("widths")
   def cached = widths.get(label, -1.0)
   if cached >= 0.0 { return cached }
   def tw = float(measure_text_fast(state.get("font", 0), label).get(0, 0.0))
   widths[label] = tw
   state["widths"] = widths
   _save_text_context(context, state)
   tw
}

;; Returns the result of the `queue_text` operation.
fn queue_text(any label, any x, any y, any color, any context=nil) int {
   def state = _text_context(context)
   def s = to_str(label)
   if s.len <= 0 { return 0 }
   state["run_count"] = int(state.get("run_count", 0)) + 1
   state["char_count"] = int(state.get("char_count", 0)) + s.len
   mut runs = state.get("runs", [])
   runs = runs.append(s)
   runs = runs.append(float(x))
   runs = runs.append(float(y))
   runs = runs.append(_packed_color(color))
   state["runs"] = runs
   _save_text_context(context, state)
   0
}

;; Returns the result of the `flush_text` operation.
fn flush_text(any context=nil) int {
   def state = _text_context(context)
   def runs = state.get("runs", [])
   if is_list(runs) && runs.len > 0 {
      draw_text_runs_flat_colors(state.get("font", 0), runs)
      state["runs"] = []
      _save_text_context(context, state)
   }
   0
}

;; Returns the result of the `fit_text` operation.
fn fit_text(any label, any max_w, any context=nil) str {
   if max_w <= 0.0 { return "" }
   def s = to_str(label)
   if text_w(s, context) <= max_w { return s }
   def ell = "..."
   def ell_w = text_w(ell, context)
   if max_w <= ell_w { return "" }
   mut hi = s.len
   while hi > 0 {
      def cand = str.str_slice(s, 0, hi) + ell
      if text_w(cand, context) <= max_w { return cand }
      hi -= 1
   }
   ell
}

;; Draws the text fit in the current render state.
fn draw_text_fit(any label, any x, any y, any max_w, any color, any context=nil) int {
   def s = fit_text(label, max_w, context)
   if s.len > 0 { queue_text(s, x, y, color, context) }
   0
}

;; Draws the text right fit in the current render state.
fn draw_text_right_fit(any label, any right_x, any y, any max_w, any color, any context=nil) int {
   def s = fit_text(label, max_w, context)
   if s.len > 0 { queue_text(s, right_x - text_w(s, context), y, color, context) }
   0
}

fn _pad_lit(any st, int button) bool {
   def mask = int(st.get("highlight", -1))
   mask >= 0 ? (mask & (1 << button)) != 0 : gamepad.pad_button(st, button)
}

fn _pad_fill(bool down) any { down ? C_PAD_DOWN : C_PAD_IDLE }

fn _pad_edge(bool down) any { down ? C_PAD_DOWN_EDGE : C_PAD_EDGE }

fn _btn_color(any st, any button) any { _pad_fill(_pad_lit(st, button)) }

fn _btn_ring_color(any st, any button) any { _pad_edge(_pad_lit(st, button)) }

fn _trigger01(any value) f64 {
   ;; Backends differ: some expose triggers as -1..1, others as 0..1.
   ;; Treat exact/near zero as rest so a resting trigger does not draw a half-lit bar.
   def v = clamp(float(value), -1.0, 1.0)
   if v <= -0.05 { return clamp((v + 1.0) * 0.5, 0.0, 1.0) }
   clamp(v, 0.0, 1.0)
}

;; Returns the result of the `panel` operation.
fn panel(any x, any y, any w, any h, any title, any accent=0) int {
   rect(x, y, w, h, C_PANEL)
   rect(x + 1.0, y + 1.0, w - 2.0, h - 2.0, C_PANEL_ALT)
   rect(x, y, w, 3.0, accent ? accent : C_SUBTLE)
   draw_text_fit(title, x + 16.0, y + 26.0, max(24.0, w - 32.0), C_TEXT)
   0
}

;; Draws the axis meter in the current render state.
fn draw_axis_meter(any label, any value, any x, any y, any w) int {
   def axis_i = gamepad.axis_i100(value)
   def mag_i = axis_i < 0 ? -axis_i : axis_i
   def fill_col = mag_i > 4 ? C_PAD_AXIS : C_SUBTLE
   def value_s = gamepad.fixed2(value)
   def value_w = text_w(value_s)
   def bar_x = x + 32.0
   def bar_w = max(24.0, w - 44.0 - value_w)
   def mid_x = bar_x + bar_w * 0.5
   queue_text(label, x, y + 12.0, C_MUTED)
   rect(bar_x, y + 5.0, bar_w, 8.0, C_IDLE)
   rect(mid_x - 1.0, y + 4.0, 2.0, 10.0, C_SUBTLE)
   if axis_i >= 0 {
      rect(mid_x, y + 5.0, (bar_w * 0.5) * gamepad.axis_f(axis_i), 8.0, fill_col)
   } else {
      def neg_w = (bar_w * 0.5) * gamepad.axis_f(-axis_i)
      rect(mid_x - neg_w, y + 5.0, neg_w, 8.0, fill_col)
   }
   queue_text(value_s, x + w - value_w, y + 12.0, C_TEXT)
   0
}

;; Draws the button chip in the current render state.
fn draw_button_chip(any label, any active, any x, any y, any w) int {
   rect(x, y, w, 22.0, active ? C_PAD_DOWN : C_IDLE)
   rect(x, y, w, active ? 2.0 : 1.0, active ? C_PAD_DOWN_EDGE : C_SUBTLE)
   def shown = fit_text(label, max(0.0, w - 8.0))
   def tw = text_w(shown)
   def tx = x + ((w - tw) * 0.5)
   if shown.len > 0 { queue_text(shown, tx, y + 15.0, C_TEXT) }
   0
}

;; Draws the stage frame in the current render state.
fn draw_stage_frame(any x, any y, any w, any h) int {
   rect(x, y, w, h, C_PANEL)
   rect(x + 1.0, y + 1.0, w - 2.0, h - 2.0, C_BG)
   rect(x, y, w, 2.0, C_SUBTLE)
   rect(x, y + h - 1.0, w, 1.0, C_SUBTLE)
   rect(x, y, 1.0, h, C_SUBTLE)
   rect(x + w - 1.0, y, 1.0, h, C_SUBTLE)
   0
}

fn _gx(f64 off_x, f64 s, f64 v) f64 { off_x + v * s }

fn _gy(f64 off_y, f64 s, f64 v) f64 { off_y + v * s }

fn _gs(f64 s, f64 v) f64 { v * s }

fn _pad_label(any st, int button, f64 x, f64 y, f64 width, any ink=C_TEXT) int {
   def label = gamepad.button_chip_label(st, button)
   def w = text_w(label)
   if w <= width { queue_text(label, x - w * 0.5, y - line_h() * 0.5, ink) }
   0
}

fn _draw_pad_shell(f64 off_x, f64 off_y, f64 s, any st, f64 lt, f64 rt) int {
   _round_rect(_gx(off_x, s, 175), _gy(off_y, s, 110), _gs(s, 460), _gs(s, 220), _gs(s, 33), C_PAD_EDGE)
   _round_rect(_gx(off_x, s, 177), _gy(off_y, s, 112), _gs(s, 456), _gs(s, 216), _gs(s, 31), C_MID)
   _round_rect(_gx(off_x, s, 215), _gy(off_y, s, 98), _gs(s, 100), _gs(s, 10), _gs(s, 5), _btn_color(st, win_native.GAMEPAD_BUTTON_LEFT_BUMPER))
   _round_rect(_gx(off_x, s, 495), _gy(off_y, s, 98), _gs(s, 100), _gs(s, 10), _gs(s, 5), _btn_color(st, win_native.GAMEPAD_BUTTON_RIGHT_BUMPER))
   _pad_label(st, win_native.GAMEPAD_BUTTON_LEFT_BUMPER, _gx(off_x, s, 265), _gy(off_y, s, 83), s * 70)
   _pad_label(st, win_native.GAMEPAD_BUTTON_RIGHT_BUMPER, _gx(off_x, s, 545), _gy(off_y, s, 83), s * 70)
   def tx_l = _gx(off_x, s, 151)
   def tx_r = _gx(off_x, s, 644)
   def ty = _gy(off_y, s, 110)
   def tw = _gs(s, 15)
   def th = _gs(s, 70)
   _round_rect(tx_l, ty, tw, th, _gs(s, 5), C_IDLE)
   _round_rect(tx_r, ty, tw, th, _gs(s, 5), C_IDLE)
   def lt_t = st.get("mapped",false) ? (lt+1.0)*0.5 : _trigger01(lt)
   def rt_t = st.get("mapped",false) ? (rt+1.0)*0.5 : _trigger01(rt)
   def lt_h = th * lt_t
   def rt_h = th * rt_t
   if lt_t > 0.01 {
      def fill = lt_h < _gs(s, 4) ? _gs(s, 4) : lt_h
      _round_rect(tx_l, ty + th - fill, tw, fill, _gs(s, 5), C_PAD_DOWN)
   }
   if rt_t > 0.01 {
      def fill = rt_h < _gs(s, 4) ? _gs(s, 4) : rt_h
      _round_rect(tx_r, ty + th - fill, tw, fill, _gs(s, 5), C_PAD_DOWN)
   }
   rect(tx_l - _gs(s, 2), ty + th - lt_h, tw + _gs(s, 4), max(1.0, _gs(s, 2)), C_PAD_MARK)
   rect(tx_r - _gs(s, 2), ty + th - rt_h, tw + _gs(s, 4), max(1.0, _gs(s, 2)), C_PAD_MARK)
   return 0
}

fn _draw_menu_cluster(f64 off_x, f64 off_y, f64 s, any st) int {
   _pad_label(st, win_native.GAMEPAD_BUTTON_BACK, _gx(off_x, s, 365), _gy(off_y, s, 197), s * 36)
   _pad_label(st, win_native.GAMEPAD_BUTTON_GUIDE, _gx(off_x, s, 405), _gy(off_y, s, 197), s * 36)
   _pad_label(st, win_native.GAMEPAD_BUTTON_START, _gx(off_x, s, 445), _gy(off_y, s, 197), s * 36)
   _disc(_gx(off_x, s, 365), _gy(off_y, s, 170), _gs(s, 12), _btn_ring_color(st, win_native.GAMEPAD_BUTTON_BACK))
   _disc(_gx(off_x, s, 405), _gy(off_y, s, 170), _gs(s, 12), _btn_ring_color(st, win_native.GAMEPAD_BUTTON_GUIDE))
   _disc(_gx(off_x, s, 445), _gy(off_y, s, 170), _gs(s, 12), _btn_ring_color(st, win_native.GAMEPAD_BUTTON_START))
   _disc(_gx(off_x, s, 365), _gy(off_y, s, 170), _gs(s, 9), _btn_color(st, win_native.GAMEPAD_BUTTON_BACK))
   _disc(_gx(off_x, s, 405), _gy(off_y, s, 170), _gs(s, 9), _btn_color(st, win_native.GAMEPAD_BUTTON_GUIDE))
   _disc(_gx(off_x, s, 445), _gy(off_y, s, 170), _gs(s, 9), _btn_color(st, win_native.GAMEPAD_BUTTON_START))
   return 0
}

fn _draw_face_button(f64 off_x, f64 off_y, f64 s, any st, int button, f64 cx, f64 cy) int {
   def down = _pad_lit(st, button)
   def ink = down ? C_BLACK : C_TEXT
   if down { _disc(_gx(off_x,s,cx), _gy(off_y,s,cy), _gs(s,23), C_ACTIVE_RING) }
   _disc(_gx(off_x, s, cx), _gy(off_y, s, cy), _gs(s, down ? 19 : 17), down ? C_PAD_DOWN_EDGE : C_PAD_EDGE)
   _disc(_gx(off_x, s, cx), _gy(off_y, s, cy), _gs(s, 14), down ? C_PAD_DOWN : C_PAD_IDLE)
   def x, y = _gx(off_x, s, cx), _gy(off_y, s, cy)
   if !st.get("mapped", false) || !gamepad.is_sony_pad(st) { return _pad_label(st, button, x, y, s * 28, ink) }
   def r = s * 6.5
   def t = max(1.0, s * 1.8)
   if button == win_native.GAMEPAD_BUTTON_CROSS {
      draw_line_2d(x-r, y-r, x+r, y+r, ink, t)
      draw_line_2d(x-r, y+r, x+r, y-r, ink, t)
   } elif button == win_native.GAMEPAD_BUTTON_TRIANGLE {
      draw_line_2d(x, y-r, x+r, y+r, ink, t)
      draw_line_2d(x, y-r, x-r, y+r, ink, t)
      draw_line_2d(x-r, y+r, x+r, y+r, ink, t)
   } else {
      def radius = button == win_native.GAMEPAD_BUTTON_CIRCLE ? r : 0.0
      _round_rect(x-r, y-r, r*2.0, r*2.0, radius, ink)
      _round_rect(x-r+t, y-r+t, (r-t)*2.0, (r-t)*2.0, max(0.0, radius-t), _pad_fill(down))
   }
   return 0
}

fn _draw_face_cluster(f64 off_x, f64 off_y, f64 s, any st) int {
   _draw_face_button(off_x, off_y, s, st, win_native.GAMEPAD_BUTTON_SQUARE, 516, 191)
   _draw_face_button(off_x, off_y, s, st, win_native.GAMEPAD_BUTTON_CROSS, 551, 227)
   _draw_face_button(off_x, off_y, s, st, win_native.GAMEPAD_BUTTON_CIRCLE, 587, 191)
   _draw_face_button(off_x, off_y, s, st, win_native.GAMEPAD_BUTTON_TRIANGLE, 551, 155)
   return 0
}

fn _draw_dpad(f64 off_x, f64 off_y, f64 s, any st) int {
   _round_rect(_gx(off_x, s, 245), _gy(off_y, s, 145), _gs(s, 28), _gs(s, 88), _gs(s, 4), C_PAD_EDGE)
   _round_rect(_gx(off_x, s, 215), _gy(off_y, s, 174), _gs(s, 88), _gs(s, 29), _gs(s, 4), C_PAD_EDGE)
   _round_rect(_gx(off_x, s, 247), _gy(off_y, s, 147), _gs(s, 24), _gs(s, 84), _gs(s, 4), C_PAD_IDLE)
   _round_rect(_gx(off_x, s, 217), _gy(off_y, s, 176), _gs(s, 84), _gs(s, 25), _gs(s, 4), C_PAD_IDLE)
   def dc_x = _gx(off_x, s, 259)
   def dc_y = _gy(off_y, s, 188.5)
   if _pad_lit(st, win_native.GAMEPAD_BUTTON_DPAD_UP) {
      _round_rect(_gx(off_x, s, 247), _gy(off_y, s, 147), _gs(s, 24), _gs(s, 29), _gs(s, 4), C_PAD_DOWN)
      _round_rect(_gx(off_x, s, 247), _gy(off_y, s, 158), _gs(s, 24), _gs(s, 18), 0.0, C_PAD_DOWN)
      draw_triangle([dc_x, dc_y, 0.0], [_gx(off_x, s, 247), _gy(off_y, s, 176), 0.0], [_gx(off_x, s, 271), _gy(off_y, s, 176), 0.0], C_PAD_DOWN)
   }
   if _pad_lit(st, win_native.GAMEPAD_BUTTON_DPAD_DOWN) {
      _round_rect(_gx(off_x, s, 247), _gy(off_y, s, 201), _gs(s, 24), _gs(s, 30), _gs(s, 4), C_PAD_DOWN)
      _round_rect(_gx(off_x, s, 247), _gy(off_y, s, 201), _gs(s, 24), _gs(s, 16), 0.0, C_PAD_DOWN)
      draw_triangle([dc_x, dc_y, 0.0], [_gx(off_x, s, 271), _gy(off_y, s, 201), 0.0], [_gx(off_x, s, 247), _gy(off_y, s, 201), 0.0], C_PAD_DOWN)
   }
   if _pad_lit(st, win_native.GAMEPAD_BUTTON_DPAD_LEFT) {
      _round_rect(_gx(off_x, s, 217), _gy(off_y, s, 176), _gs(s, 30), _gs(s, 25), _gs(s, 4), C_PAD_DOWN)
      _round_rect(_gx(off_x, s, 232), _gy(off_y, s, 176), _gs(s, 15), _gs(s, 25), 0.0, C_PAD_DOWN)
      draw_triangle([dc_x, dc_y, 0.0], [_gx(off_x, s, 247), _gy(off_y, s, 201), 0.0], [_gx(off_x, s, 247), _gy(off_y, s, 176), 0.0], C_PAD_DOWN)
   }
   if _pad_lit(st, win_native.GAMEPAD_BUTTON_DPAD_RIGHT) {
      _round_rect(_gx(off_x, s, 271), _gy(off_y, s, 176), _gs(s, 30), _gs(s, 25), _gs(s, 4), C_PAD_DOWN)
      _round_rect(_gx(off_x, s, 271), _gy(off_y, s, 176), _gs(s, 15), _gs(s, 25), 0.0, C_PAD_DOWN)
      draw_triangle([dc_x, dc_y, 0.0], [_gx(off_x, s, 271), _gy(off_y, s, 176), 0.0], [_gx(off_x, s, 271), _gy(off_y, s, 201), 0.0], C_PAD_DOWN)
   }
   return 0
}

fn _draw_stick(f64 off_x, f64 off_y, f64 s, any st, f64 cx, f64 cy, f64 ax, f64 ay, int button) int {
   def sx = clamp(ax, -1.0, 1.0)
   def sy = clamp(ay, -1.0, 1.0)
   def center_x = _gx(off_x, s, cx)
   def center_y = _gy(off_y, s, cy)
   def travel = _gs(s, 30)
   def knob_x = center_x + sx * travel
   def knob_y = center_y + sy * travel
   def knob = _pad_lit(st, button) ? C_PAD_DOWN : C_STICK
   _disc(center_x, center_y, _gs(s, 42), C_BLACK)
   _disc(center_x, center_y, _gs(s, 36), C_PAD_IDLE)
   rect(center_x - travel, center_y - max(1.0, _gs(s, 1)), travel * 2.0, max(1.0, _gs(s, 2)), C_PAD_EDGE)
   rect(center_x - max(1.0, _gs(s, 1)), center_y - travel, max(1.0, _gs(s, 2)), travel * 2.0, C_PAD_EDGE)
   if gamepad.axis_i100(sx) != 0 || gamepad.axis_i100(sy) != 0 {
      def shaft_r = max(2.0, _gs(s, 4))
      draw_line_2d(center_x, center_y, knob_x, knob_y, C_PAD_EDGE, shaft_r * 2.0)
      _disc(center_x, center_y, shaft_r, C_PAD_EDGE)
   }
   if _pad_lit(st, button) { _disc(knob_x, knob_y, _gs(s, 29), C_PAD_DOWN_EDGE) }
   _disc(knob_x, knob_y, _gs(s, 25), knob)
   return 0
}

;; Draws the controller in the current render state.
fn draw_controller(any st, f64 x, f64 y, f64 w, f64 h) int {
   def ref_min_x = 151.0
   def ref_min_y = 98.0
   def ref_w = 508.0
   def ref_h = 232.0
   def zone_x = x
   def zone_y = y
   def zone_w = max(220.0, w)
   def zone_h = max(140.0, h)
   def sx = zone_w / ref_w
   def sy = zone_h / ref_h
   def fit_s = (sx < sy) ? sx : sy
   def s = fit_s * CONTROLLER_DRAW_SCALE
   def off_x = zone_x + (zone_w - ref_w * s) * 0.5 - ref_min_x * s
   def off_y = zone_y + (zone_h - ref_h * s) * 0.5 - ref_min_y * s
   def lx = gamepad.display_axis_slot(st, win_native.GAMEPAD_AXIS_LEFT_X)
   def ly = gamepad.display_axis_slot(st, win_native.GAMEPAD_AXIS_LEFT_Y)
   def rx = gamepad.display_axis_slot(st, win_native.GAMEPAD_AXIS_RIGHT_X)
   def ry = gamepad.display_axis_slot(st, win_native.GAMEPAD_AXIS_RIGHT_Y)
   def lt = gamepad.display_axis_slot(st, win_native.GAMEPAD_AXIS_LEFT_TRIGGER)
   def rt = gamepad.display_axis_slot(st, win_native.GAMEPAD_AXIS_RIGHT_TRIGGER)
   _draw_pad_shell(off_x, off_y, s, st, lt, rt)
   _draw_menu_cluster(off_x, off_y, s, st)
   _draw_face_cluster(off_x, off_y, s, st)
   _draw_dpad(off_x, off_y, s, st)
   _draw_stick(off_x, off_y, s, st, 345, 260, lx, ly, win_native.GAMEPAD_BUTTON_LEFT_THUMB)
   _draw_stick(off_x, off_y, s, st, 465, 260, rx, ry, win_native.GAMEPAD_BUTTON_RIGHT_THUMB)
   return 0
}

;; Returns the result of the `line_h` operation.
fn line_h(any context=nil) f64 {
   def state = _text_context(context)
   if float(state.get("line_h", -1.0)) > 0.0 { return float(state.get("line_h")) }
   def sz = measure_text_fast(state.get("font", 0), "Mg")
   def h = float(sz.get(1, 18.0))
   state["line_h"] = h > 0.0 ? h : 18.0
   _save_text_context(context, state)
   float(state.get("line_h"))
}

;; Returns the result of the `controller_fit_scale` operation.
fn controller_fit_scale(any w, any h) f64 {
   if w <= 0.0 || h <= 0.0 { return 0.0 }
   min(w / 508.0, h / 232.0) * CONTROLLER_DRAW_SCALE
}

;; Returns the result of the `framebuffer_size` operation.
fn framebuffer_size(any win, any fallback_w=1280, any fallback_h=720) list {
   def fb = ui_window.get_framebuffer_size(win)
   mut f64 w = float(fb.get(0, 0))
   mut f64 h = float(fb.get(1, 0))
   if w <= 0.0 { w = float(fallback_w) }
   if h <= 0.0 { h = float(fallback_h) }
   [max(1.0, w), max(1.0, h)]
}

;; Returns the result of the `mouse_view` operation.
fn mouse_view(any win, any fallback_w=1280, any fallback_h=720) list {
   def fb = framebuffer_size(win, fallback_w, fallback_h)
   def ws = ui_window.size(win)
   def mouse = ui_window.mouse_pos(win)
   def sw = float(fb.get(0, fallback_w))
   def sh = float(fb.get(1, fallback_h))
   def ww = max(1.0, float(ws.get(0, fallback_w)))
   def wh = max(1.0, float(ws.get(1, fallback_h)))
   [sw, sh, float(mouse.get(0, 0.0)) * sw / ww, float(mouse.get(1, 0.0)) * sh / wh]
}

;; Returns true when hit.
fn hit(f64 x, f64 y, f64 w, f64 h, f64 mx, f64 my) bool {
   mx >= x && mx <= x + w && my >= y && my <= y + h
}

;; Updates the mod and returns the resulting state.
fn normalize_mod(any mods) int {
   int(mods) & (MOD_SHIFT | MOD_CONTROL | MOD_ALT | MOD_SUPER | MOD_META)
}

;; Returns the result of the `default_override` operation.
fn default_override(any tag, any suffix) str {
   terminal_api.default_override(tag, suffix)
}

;; Returns the result of the `default_font_size` operation.
fn default_font_size(any tag, f64 fallback, str suffix="FONT_SIZE") f64 {
   def raw = default_override(tag, suffix)
   if raw.len == 0 { return fallback }
   def f64 parsed = str.atof(raw)
   min(max(parsed, 8.0), 96.0)
}

;; Returns the result of the `font_filter_mode` operation.
fn font_filter_mode(any mode, int fallback) int {
   terminal_api.font_filter_mode(mode, fallback)
}

;; Returns the result of the `default_font_filter` operation.
fn default_font_filter(any tag, int fallback=FONT_FILTER_DEFAULT, str suffix="FONT_FILTER") int {
   terminal_api.default_font_filter(tag, fallback, suffix)
}

;; Returns the result of the `font_from_candidates` operation.
fn font_from_candidates(int size, list candidates=FONT_CANDIDATES, int font_filter=-1) int {
   terminal_api.font_from_candidates(size, candidates, font_filter)
}

;; Returns the result of the `terminal_font_map` operation.
fn terminal_font_map(any size, int font_filter=FONT_FILTER_NEAREST, int emoji_filter=FONT_FILTER_LINEAR, str reg_path="", str bold_path="", str ital_path="", str emoji_path="", bool emoji_on=true, any fallback_font=0) dict {
   terminal_api.terminal_font_map(size, font_filter, emoji_filter, reg_path, bold_path, ital_path, emoji_path, emoji_on, fallback_font)
}

;; Returns the result of the `terminal_cell_size` operation.
fn terminal_cell_size(any font_id, any font_size) list {
   terminal_api.terminal_cell_size(font_id, font_size)
}

fn terminal_grid_size(any pixel_w, any pixel_h, any cell_w, any cell_h,
   int max_cols=320, int max_rows=160, int min_cols=0, int min_rows=0) list {
   "Converts a pixel viewport into terminal cells using the same limits as vterm."
   terminal_api.terminal_grid_size(pixel_w, pixel_h, cell_w, cell_h, max_cols, max_rows, min_cols, min_rows)
}

fn set_font(any f, any context=nil) int {
   "Sets the font used by viewer text batching."
   def state = _text_context(context)
   state["font"] = f
   state["widths"] = dict(64)
   state["line_h"] = -1.0
   _save_text_context(context, state)
   0
}

fn begin_text(any context=nil) int {
   "Clears queued text and frame counters."
   def state = _text_context(context)
   state["runs"] = []
   state["run_count"] = 0
   state["char_count"] = 0
   _save_text_context(context, state)
   0
}

fn text_run_count(any context=nil) int {
   "Returns queued text run count for the current frame."
   int(_text_context(context).get("run_count", 0))
}

fn text_char_count(any context=nil) int {
   "Returns queued text character count for the current frame."
   int(_text_context(context).get("char_count", 0))
}

#main {
   assert(controller_fit_scale(508.0, 232.0) > 0.0, "gamepad viewer fit scale")
   assert(hit(0.0, 0.0, 4.0, 4.0, 2.0, 2.0) && !hit(0.0, 0.0, 4.0, 4.0, 5.0, 2.0), "viewer hit")
   assert(normalize_mod(MOD_CONTROL | 0x100000) == MOD_CONTROL, "viewer mod mask")
   assert(terminal_cell_size(0, 16.0).get(1) >= 16.0, "viewer terminal cell size")
   assert(terminal_grid_size(801.0, 601.0, 10.0, 20.0, 320, 160, 1, 1).get(0) == 80, "viewer terminal grid size")
   print("✓ core.os.render.viewer self-test passed")
}
