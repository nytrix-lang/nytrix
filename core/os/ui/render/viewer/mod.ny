;; Keywords: viewer app runtime ui editor os render
;; Public viewer facade that wires runtime, window, input, and UI helpers together.
;; References:
;; - core.os.ui.render.viewer.runtime
;; - core.os.ui.render.viewer.loop
module core.os.ui.render.viewer(
   new_text_context, set_font, begin_text, flush_text, text_run_count, text_char_count,
   FONT_CANDIDATES, TERMINAL_FONT_DEFAULT, TERMINAL_FONT_CANDIDATES,
   default_override, default_font_size, font_filter_mode, default_font_filter,
   font_from_candidates, terminal_font_map, terminal_cell_size, normalize_mod,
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
use core.common as common
use core.math (clamp, max)
use core.os.path as ospath
use core.os.ui.window.consts
use core.os.ui.render
use core.os.ui.window as ui_window
use core.os.ui.window.native as win_native
use core.os.ui.render.viewer.term
use core.os.ui.render.viewer.vterm
use core.os.ui.render.viewer.gamepad
use core.os.ui.render.viewer.dock
use core.os.ui.render.viewer.keyboard
use core.os.ui.render.viewer.clipboard
use core.os.ui.render.viewer.widgets
use core.os.ui.assets.viewer as assets
use core.os.ui.render.viewer.icons
use core.os.ui.render.viewer.gizmo
use core.os.ui.render.viewer.gui
use core.os.ui.render.viewer.editor
use core.os.ui.render.viewer.app
use core.os.ui.render.viewer.batch
use core.os.ui.render.viewer.bootstrap
use core.os.ui.render.viewer.idle
use core.os.ui.render.viewer.loop
use core.os.ui.render.viewer.runtime
use core.str as str

fn new_text_context(any font=0) dict {
   "Creates independent font, measurement, and text-batch state for one viewer."
   {"font": font, "widths": dict(64), "line_h": -1.0,
      "runs": [], "run_count": 0, "char_count": 0}
}

;; Compatibility state for callers that do not supply their own context.
mut font = 0
mut _text_width_cache = dict(64)
mut _line_h_cache = -1.0
mut _text_runs = []
mut _text_run_count = 0
mut _text_char_count = 0

fn _text_context(any context) dict {
   if is_dict(context) { return context }
   {"font": font, "widths": _text_width_cache, "line_h": _line_h_cache,
      "runs": _text_runs, "run_count": _text_run_count, "char_count": _text_char_count}
}

fn _save_text_context(any context, dict state) int {
   if !is_dict(context) {
      font = state.get("font", 0)
      _text_width_cache = state.get("widths", dict(64))
      _line_h_cache = float(state.get("line_h", -1.0))
      _text_runs = state.get("runs", [])
      _text_run_count = int(state.get("run_count", 0))
      _text_char_count = int(state.get("char_count", 0))
   }
   0
}

def C_BG = render.color_rgb(0.0, 0.0, 0.0)
def C_PANEL = render.color_rgb(0.031, 0.031, 0.031)
def C_PANEL_ALT = render.color_rgb(0.075, 0.075, 0.094)
def C_IDLE = render.color_rgb(0.082, 0.082, 0.106)
def C_TEXT = render.color_rgb(0.961, 0.961, 0.965)
def C_MUTED = render.color_rgb(0.776, 0.776, 0.792)
def C_SUBTLE = render.color_rgb(0.502, 0.502, 0.529)
def C_ACCENT = render.color_rgb(0.624, 0.525, 0.851)
def C_ACCENT_SOFT = render.color_rgb(0.094, 0.075, 0.129)
def C_ACTIVE = render.color_rgb(0.337, 0.239, 0.486)
def C_ACTIVE_SOFT = render.color_rgb(0.149, 0.106, 0.208)
def C_ACTIVE_HI = render.color_rgb(0.741, 0.663, 0.925)
def C_ACTIVE_RING = render.color_rgb(0.431, 0.353, 0.588)
def C_BLACK = render.color_rgb(0.0, 0.0, 0.0)
def C_MID = render.color_rgb(0.157, 0.145, 0.192)
def C_STICK = render.color_rgb(0.063, 0.063, 0.078)

;; Controller-only palette. Keep this isolated from generic GUI button colors.
;; Important: face/menu/bumper/D-pad/stick/trigger all reuse this same palette.
;; There are no per-button colors, so A/B/X/Y, menu buttons, and bumpers cannot drift
;; into green/blue/red depending on the control identity or a shared GUI theme tweak.
def C_PAD_IDLE = render.color_rgb(0.078, 0.075, 0.098)
def C_PAD_EDGE = render.color_rgb(0.153, 0.141, 0.196)
def C_PAD_DOWN = render.color_rgb(0.365, 0.247, 0.549)
def C_PAD_DOWN_EDGE = C_PAD_EDGE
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

fn _pad_fill(bool down) any { down ? C_PAD_DOWN : C_PAD_IDLE }

fn _pad_edge(bool down) any { down ? C_PAD_DOWN_EDGE : C_PAD_EDGE }

fn _btn_color(any st, any button) any { _pad_fill(gamepad.pad_button(st, button)) }

fn _btn_ring_color(any st, any button) any { _pad_edge(gamepad.pad_button(st, button)) }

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

fn _draw_pad_shell(f64 off_x, f64 off_y, f64 s, any st, f64 lt, f64 rt) int {
   _round_rect(_gx(off_x, s, 175), _gy(off_y, s, 110), _gs(s, 460), _gs(s, 220), _gs(s, 33), C_PANEL)
   _round_rect(_gx(off_x, s, 215), _gy(off_y, s, 98), _gs(s, 100), _gs(s, 10), _gs(s, 5), _btn_color(st, win_native.GAMEPAD_BUTTON_LEFT_BUMPER))
   _round_rect(_gx(off_x, s, 495), _gy(off_y, s, 98), _gs(s, 100), _gs(s, 10), _gs(s, 5), _btn_color(st, win_native.GAMEPAD_BUTTON_RIGHT_BUMPER))
   def tx_l = _gx(off_x, s, 151)
   def tx_r = _gx(off_x, s, 644)
   def ty = _gy(off_y, s, 110)
   def tw = _gs(s, 15)
   def th = _gs(s, 70)
   _round_rect(tx_l, ty, tw, th, _gs(s, 5), C_IDLE)
   _round_rect(tx_r, ty, tw, th, _gs(s, 5), C_IDLE)
   def lt_t = _trigger01(lt)
   def rt_t = _trigger01(rt)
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
   _disc(_gx(off_x, s, 365), _gy(off_y, s, 170), _gs(s, 12), _btn_ring_color(st, win_native.GAMEPAD_BUTTON_BACK))
   _disc(_gx(off_x, s, 405), _gy(off_y, s, 170), _gs(s, 12), _btn_ring_color(st, win_native.GAMEPAD_BUTTON_GUIDE))
   _disc(_gx(off_x, s, 445), _gy(off_y, s, 170), _gs(s, 12), _btn_ring_color(st, win_native.GAMEPAD_BUTTON_START))
   _disc(_gx(off_x, s, 365), _gy(off_y, s, 170), _gs(s, 9), _btn_color(st, win_native.GAMEPAD_BUTTON_BACK))
   _disc(_gx(off_x, s, 405), _gy(off_y, s, 170), _gs(s, 9), _btn_color(st, win_native.GAMEPAD_BUTTON_GUIDE))
   _disc(_gx(off_x, s, 445), _gy(off_y, s, 170), _gs(s, 9), _btn_color(st, win_native.GAMEPAD_BUTTON_START))
   return 0
}

fn _draw_face_button(f64 off_x, f64 off_y, f64 s, any st, int button, f64 cx, f64 cy) int {
   def down = gamepad.pad_button(st, button)
   _disc(_gx(off_x, s, cx), _gy(off_y, s, cy), _gs(s, 17), down ? C_PAD_DOWN_EDGE : C_PAD_EDGE)
   _disc(_gx(off_x, s, cx), _gy(off_y, s, cy), _gs(s, 14), down ? C_PAD_DOWN : C_PAD_IDLE)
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
   if gamepad.pad_button(st, win_native.GAMEPAD_BUTTON_DPAD_UP) {
      _round_rect(_gx(off_x, s, 247), _gy(off_y, s, 147), _gs(s, 24), _gs(s, 29), _gs(s, 4), C_PAD_DOWN)
      rect(_gx(off_x, s, 247), _gy(off_y, s, 158), _gs(s, 24), _gs(s, 18), C_PAD_DOWN)
      draw_triangle([dc_x, dc_y, 0.0], [_gx(off_x, s, 247), _gy(off_y, s, 176), 0.0], [_gx(off_x, s, 271), _gy(off_y, s, 176), 0.0], C_PAD_DOWN)
   }
   if gamepad.pad_button(st, win_native.GAMEPAD_BUTTON_DPAD_DOWN) {
      _round_rect(_gx(off_x, s, 247), _gy(off_y, s, 201), _gs(s, 24), _gs(s, 30), _gs(s, 4), C_PAD_DOWN)
      rect(_gx(off_x, s, 247), _gy(off_y, s, 201), _gs(s, 24), _gs(s, 16), C_PAD_DOWN)
      draw_triangle([dc_x, dc_y, 0.0], [_gx(off_x, s, 271), _gy(off_y, s, 201), 0.0], [_gx(off_x, s, 247), _gy(off_y, s, 201), 0.0], C_PAD_DOWN)
   }
   if gamepad.pad_button(st, win_native.GAMEPAD_BUTTON_DPAD_LEFT) {
      _round_rect(_gx(off_x, s, 217), _gy(off_y, s, 176), _gs(s, 30), _gs(s, 25), _gs(s, 4), C_PAD_DOWN)
      rect(_gx(off_x, s, 232), _gy(off_y, s, 176), _gs(s, 15), _gs(s, 25), C_PAD_DOWN)
      draw_triangle([dc_x, dc_y, 0.0], [_gx(off_x, s, 247), _gy(off_y, s, 201), 0.0], [_gx(off_x, s, 247), _gy(off_y, s, 176), 0.0], C_PAD_DOWN)
   }
   if gamepad.pad_button(st, win_native.GAMEPAD_BUTTON_DPAD_RIGHT) {
      _round_rect(_gx(off_x, s, 271), _gy(off_y, s, 176), _gs(s, 30), _gs(s, 25), _gs(s, 4), C_PAD_DOWN)
      rect(_gx(off_x, s, 271), _gy(off_y, s, 176), _gs(s, 15), _gs(s, 25), C_PAD_DOWN)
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
   def knob = gamepad.pad_button(st, button) ? C_PAD_DOWN : C_STICK
   _disc(center_x, center_y, _gs(s, 42), C_BLACK)
   _disc(center_x, center_y, _gs(s, 36), C_PAD_IDLE)
   rect(center_x - travel, center_y - max(1.0, _gs(s, 1)), travel * 2.0, max(1.0, _gs(s, 2)), C_PAD_EDGE)
   rect(center_x - max(1.0, _gs(s, 1)), center_y - travel, max(1.0, _gs(s, 2)), travel * 2.0, C_PAD_EDGE)
   if gamepad.axis_i100(sx) != 0 || gamepad.axis_i100(sy) != 0 {
      def shaft_r = max(2.0, _gs(s, 4))
      draw_line_2d(center_x, center_y, knob_x, knob_y, C_PAD_EDGE, shaft_r * 2.0)
      _disc(center_x, center_y, shaft_r, C_PAD_EDGE)
   }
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
   def key_tag = "NY_" + str.upper(to_str(tag)) + "_" + str.upper(to_str(suffix))
   def key_shared = "NY_UI_" + str.upper(to_str(suffix))
   def tag_value = common.env_trim(key_tag)
   if tag_value.len > 0 { return tag_value }
   common.env_trim(key_shared)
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
   match mode {
      "nearest", "point", "pixel" -> { return FONT_FILTER_NEAREST }
      "linear", "bilinear", "smooth" -> { return FONT_FILTER_LINEAR }
      _ -> fallback
   }
}

;; Returns the result of the `default_font_filter` operation.
fn default_font_filter(any tag, int fallback=FONT_FILTER_DEFAULT, str suffix="FONT_FILTER") int {
   def raw = default_override(tag, suffix)
   raw.len == 0 ? fallback : font_filter_mode(str.lower(str.strip(raw)), fallback)
}

;; Returns the result of the `font_from_candidates` operation.
fn font_from_candidates(int size, list candidates=FONT_CANDIDATES, int font_filter=-1) int {
   mut i = 0
   while i < candidates.len {
      def raw = candidates.get(i, "")
      def resolved = ospath.resolve_repo_asset(raw)
      def path = resolved.len > 0 ? resolved : raw
      def filter = str.find(str.lower(raw), "monocraft") >= 0 ? FONT_FILTER_NEAREST : font_filter
      def f = font_load(path, size, filter)
      if f { return f }
      i += 1
   }
   0
}

;; Returns the result of the `terminal_font_map` operation.
fn terminal_font_map(any size, int font_filter=FONT_FILTER_NEAREST, int emoji_filter=FONT_FILTER_LINEAR, str reg_path="", str bold_path="", str ital_path="", str emoji_path="", bool emoji_on=true) dict {
   mut f = 0
   def font_size = int(size)
   if reg_path.len > 0 {
      f = font_load(reg_path, font_size, font_filter)
   } else {
      f = font_from_candidates(font_size, TERMINAL_FONT_CANDIDATES, font_filter)
   }
   if !f { f = font_load(TERMINAL_FONT_DEFAULT, font_size, font_filter) }
   mut bold = f
   mut italic = f
   mut emoji = f
   if bold_path.len > 0 { bold = common.value_or(font_load(bold_path, font_size, font_filter), f) }
   if ital_path.len > 0 { italic = common.value_or(font_load(ital_path, font_size, font_filter), f) }
   if emoji_on {
      def ep = (emoji_path.len > 0) ? emoji_path : "/usr/share/fonts/noto/NotoColorEmoji.ttf"
      emoji = common.value_or(font_load(ep, font_size, emoji_filter), f)
   }
   {"regular": f, "bold": bold, "italic": italic, "emoji": emoji}
}

;; Returns the result of the `terminal_cell_size` operation.
fn terminal_cell_size(any font_id, any font_size) list {
   def fs = float(font_size)
   if !font_id { return [max(1.0, fs * 0.6), max(1.0, max(fs, 20.0))] }
   def f = _font_get(font_id)
   def ascent = f ? float(f.get("ascent", fs * 0.80)) : (fs * 0.80)
   def descent = f ? float(f.get("descent", 0.0 - fs * 0.20)) : (0.0 - fs * 0.20)
   ;; Terminal grids use mono advance, but keep enough row height for real
   ;; terminal glyph overhang.  Box drawing fonts rely on this to connect rows.
   def zero = measure_text_fast(font_id, "0")
   mut cw = float(zero.get(0, 0.0))
   if cw <= 1.0 { cw = float(measure_text_fast(font_id, "M").get(0, 0.0)) }
   if cw <= 1.0 { cw = fs * 0.6 }
   mut ch = (ascent - descent) * 1.18
   if ch <= 1.0 { ch = float(measure_text_fast(font_id, "Mg").get(1, 0.0)) }
   if ch <= 1.0 { ch = fs }
   def ch_min = fs * 1.05
   def ch_max = fs * 1.45
   if ch < ch_min { ch = ch_min }
   if ch > ch_max { ch = ch_max }
   def env_lh = common.env_trim("NY_TERM_LINE_HEIGHT")
   if env_lh.len > 0 {
      def scale = str.atof(env_lh)
      if scale > 0.50 && scale < 3.00 { ch = fs * scale }
      elif scale >= 4.0 && scale <= 256.0 { ch = scale }
   }
   [max(1.0, float(int(cw + 0.5))), max(1.0, float(int(ch + 0.5)))]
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
   print("✓ core.os.ui.render.viewer self-test passed")
}
