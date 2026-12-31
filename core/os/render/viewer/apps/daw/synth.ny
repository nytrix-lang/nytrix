;; Keywords: synth piano keyboard supersaw fx delay reverb chorus flanger bitcrusher ui example
;; Shared keyboard instrument workspace for the DAW.
module core.os.render.viewer.apps.daw.synth(run,draw_workspace,release_workspace,workspace_lane,pointer_note)
use core
use core.common as common
use core.os.args as args
use core.os.path as path
use core.os.fixture (ready, start_ui, tick_ui, quit_key, next_ui_key, exit_status)
use core.math
use core.os.sound as snd
use core.os.sound.daw.keyboard as synth
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.sound.midi as midi
use core.os.render.window.consts (WINDOW_CENTER, WINDOW_FOCUS_ON_SHOW, KEY_A, KEY_W, KEY_S, KEY_E, KEY_D, KEY_F, KEY_T, KEY_G, KEY_Y, KEY_H, KEY_U, KEY_J, KEY_K, KEY_O, KEY_L, KEY_P, KEY_SEMICOLON, KEY_Z, KEY_X, KEY_SPACE, KEY_1, KEY_2, KEY_3, KEY_4, KEY_5, KEY_6, KEY_7, KEY_ESCAPE)
use core.os.render as gfx
use core.os.render.viewer.base.host.cache as app_cache
use core.os (ticks)
use core.os.render.viewer as viewer
use core.os.render.window as window
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.engine as engine
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.modular as modular
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.waveforms as waveforms
use core.os.render.viewer.apps.daw.presets as presets
use core.os.render.viewer.apps.daw.soundfont as sfui
use core.os.render.viewer.apps.daw.tracker as tracker
use core.os.render.viewer.apps.daw.instrument as panel
use core.os.render.viewer.apps.daw.instrument_controls as controls
use core.os.render.viewer.apps.daw.actions as action

def RATE = 48000
def W0 = 1280
def H0 = 760
def UI_MIN_W = 1140.0
def FLAGS = WINDOW_CENTER | WINDOW_FOCUS_ON_SHOW
def list<int> KEY_CODES = own([
      KEY_A, KEY_W, KEY_S, KEY_E, KEY_D, KEY_F, KEY_T, KEY_G, KEY_Y,
      KEY_H, KEY_U, KEY_J, KEY_K, KEY_O, KEY_L, KEY_P, KEY_SEMICOLON
   ])
def list<int> NOTE_OFFSETS = own([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16])
def list<str> KEY_LABELS = own(["A", "W", "S", "E", "D", "F", "T", "G", "Y", "H", "U", "J", "K", "O", "L", "P", ";"])
def list<str> NOTE_LABELS = own(["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B", "C", "C#", "D", "D#", "E"])
def list<bool> BLACK_KEYS = own([false, true, false, true, false, false, true, false, true, false, true, false, false, true, false, true, false])
def list<int> WHITE_KEY_INDEX = own([0, 0, 1, 1, 2, 3, 3, 4, 4, 5, 5, 6, 7, 7, 8, 8, 9])
def list<str> PRESETS = synth.presets
mut AUDIO_OK = false
mut list<any> SRC = own([])
mut OCT = 1
mut list<bool> held = own([])
mut list<any> inst = own([])
mut last = "-"
mut patch = "wide"
mut pulse = 0.0
mut mouse_note = -1
mut p_master = 0.74
mut p_drive = 0.045
mut p_comp = 0.24
mut p_hpf = 42.0
mut p_lpf = 13500.0
mut p_delay = 0.025
mut p_time = 0.16
mut p_fb = 0.10
mut p_reverb = 0.035
mut p_chorus = 0.18
mut p_flanger = 0.0
mut p_crush = 0.0
mut p_trem = 0.0
mut p_pan = 0.06
mut p_fx = true
mut str preset_file="NySynth.nysynth"
mut str preset_status=""
mut fx_dirty = false
mut font_title = 0
mut font_body = 0
mut font_small = 0
mut font_key = 0
mut mx = 0.0
mut my = 0.0
mut md = false
mut mp = false
mut md_prev = false
mut drag_id = ""

fn max_f64(f64 a, f64 b) f64 { a > b ? a : b }

fn min_f64(f64 a, f64 b) f64 { a < b ? a : b }

fn clamp_f64(f64 value, f64 lower, f64 upper) f64 {
   min_f64(max_f64(value, lower), upper)
}

fn midi_for(int semi) int { 48 + OCT * 12 + semi }

fn note_name(int midi, str name) str { name + to_str(midi / 12 - 1) }

fn pct(f64 v) str { to_str(int(clamp01(v) * 100.0 + 0.5)) + "%" }

fn hz(f64 v) str { int(v) >= 1000 ? (to_str(int(v / 1000.0 + 0.5)) + "k") : to_str(int(v)) }

fn ms(f64 v) str { to_str(int(v * 1000.0 + 0.5)) + "ms" }

fn build_sources() {
   def list sounds=synth.sources(RATE)
   ;; Keep both source lists in one owned slot; plain module any slots were
   ;; not retained and the voice dropped before mixing.
   SRC=own([sounds[0], sounds[1]])
}

fn current_patch() dict {
   {"version":1,"preset":patch,"octave":OCT,"master":p_master,"enabled":p_fx,
      "effects":{"drive":p_drive, "comp":p_comp, "hpf":p_hpf, "lpf":p_lpf, "delay":p_delay, "delay_time":p_time, "feedback":p_fb, "reverb":p_reverb, "chorus":p_chorus, "flanger":p_flanger, "crush":p_crush, "trem":p_trem, "autopan":p_pan}}
}

fn apply_fx() {
   if !AUDIO_OK { return }
   synth.configure(p_master,p_fx,current_patch()["effects"])
}

fn _set_effects(dict values) {
   p_drive=float(values.get("drive"))
   p_comp=float(values.get("comp"))
   p_hpf=float(values.get("hpf"))
   p_lpf=float(values.get("lpf"))
   p_delay=float(values.get("delay"))
   p_time=float(values.get("delay_time"))
   p_fb=float(values.get("feedback"))
   p_reverb=float(values.get("reverb"))
   p_chorus=float(values.get("chorus"))
   p_flanger=float(values.get("flanger"))
   p_crush=float(values.get("crush"))
   p_trem=float(values.get("trem"))
   p_pan=float(values.get("autopan"))
}

fn set_preset(str name) {
   def dict values=synth.settings(name)
   if values.len==0 { return }
   patch=name
   _set_effects(values)
   apply_fx()
}

fn restore_patch(dict doc) bool {
   if !synth.valid_patch(doc) { return false }
   panic_notes()
   patch=doc["preset"] OCT=int(doc["octave"]) p_master=float(doc["master"]) p_fx=doc["enabled"]
   _set_effects(doc["effects"])
   apply_fx()
   true
}

;; MIDI keyboard input through core.os.sound.midi (ALSA, WinMM, CoreMIDI). Every
;; readable hardware/software source is connected at start; other programs
;; can also connect to the "Nytrix Synth" virtual input. NY_SYNTH_MIDI=0 disables.
mut any MIDI_STREAMS = []
mut MIDI_SOURCES = 0
mut midi_voices = dict(64)
mut midi_sustain = false
mut midi_sustained = []

fn midi_init() bool {
   if common.env_trim("NY_SYNTH_MIDI") == "0" { return false }
   ;; A virtual input other programs can connect to, plus every connected
   ;; keyboard/controller opened directly (works on Linux, Windows, macOS).
   def v = midi.open_virtual_input("Nytrix Synth")
   if is_dict(v) { MIDI_STREAMS = MIDI_STREAMS.append(v) }
   def devs = midi.list_devices()
   mut i = 0
   while i < devs.len {
      def any d = devs.get(i, 0)
      if is_dict(d) && bool(d.get("input", false)) {
         def s = midi.open_input(d)
         if is_dict(s) {
            MIDI_STREAMS = MIDI_STREAMS.append(s)
            MIDI_SOURCES += 1
         }
      }
      i += 1
   }
   print("midi in: backend=" + midi.backend_name() + " sources=" + to_str(MIDI_SOURCES) + " virtual=" + to_str(is_dict(v)))
   MIDI_STREAMS.len > 0
}

fn midi_key(int ch, int note) str { to_str(ch) + ":" + to_str(note) }

fn midi_release(str key) {
   def h = midi_voices.get(key, 0)
   if h { stop_note(h) }
   midi_voices = midi_voices.delete(key)
   return
}

fn midi_poll() {
   if MIDI_STREAMS.len == 0 { return }
   mut events = []
   mut si = 0
   while si < MIDI_STREAMS.len {
      def any st = MIDI_STREAMS.get(si, 0)
      def got = midi.read_messages(st, 0, ["clock", "active_sensing"])
      mut gi = 0
      while gi < got.len {
         def any ev = got.get(gi, 0)
         if is_dict(ev) { events = events.append(ev) }
         gi += 1
      }
      si += 1
   }
   mut i = 0
   while i < events.len {
      def any ev = events.get(i, {})
      def kind = to_str(ev.get("type", ""))
      def ch = int(ev.get("channel", 0))
      def note = int(ev.get("note", 0))
      def vel = int(ev.get("velocity", 0))
      if kind == "note_on" && vel > 0 {
         def key = midi_key(ch, note)
         midi_release(key)
         def h = play_note_vel(note, float(vel) / 127.0)
         if h { midi_voices[key] = h }
         if common.env_truthy("NY_SYNTH_MIDI_TRACE") { print("midi note_on ch=" + to_str(ch) + " note=" + to_str(note) + " vel=" + to_str(vel)) }
         last = note_name(note, NOTE_LABELS[note % 12])
         pulse = 1.0
      } elif kind == "note_off" || kind == "note_on" {
         def key = midi_key(ch, note)
         if midi_sustain { midi_sustained = midi_sustained.append(key) } else { midi_release(key) }
      } elif kind == "control_change" {
         def cc = int(ev.get("controller", 0))
         def value = int(ev.get("value", 0))
         if cc == 64 {
            midi_sustain = value >= 64
            if !midi_sustain {
               mut k = 0
               while k < midi_sustained.len {
                  midi_release(to_str(midi_sustained[k]))
                  k += 1
               }
               midi_sustained = []
            }
         } elif cc == 120 || cc == 123 {
            panic_notes()
         }
      }
      i += 1
   }
   return
}

fn play_note_vel(int note,f64 velocity=1.0) any {
   if !AUDIO_OK { return 0 }
   synth.play(SRC.get(0,0),SRC.get(1,0),note,velocity)
}

fn stop_note(any h) {
   if h { snd.stop(h) }
   return
}

fn trigger_idx(int i) {
   if i < 0 || i >= KEY_CODES.len || held[i] { return }
   def midi = midi_for(NOTE_OFFSETS[i])
   held[i] = true
   inst[i] = play_note_vel(midi)
   last = note_name(midi, NOTE_LABELS[i])
   pulse = 1.0
   return
}

fn release_idx(int i) {
   if i < 0 || i >= KEY_CODES.len || !held[i] { return }
   held[i] = false
   stop_note(inst[i])
   inst[i] = 0
   return
}

fn init_state() {
   mut list<bool> keys=[]
   mut list<any> voices=[]
   for i in range(KEY_CODES.len) {
      keys=keys.append(false)
      voices=voices.append(0)
   }
   held=own(keys)
   inst=own(voices)
   return
}

fn panic_notes() {
   snd.stop_all()
   midi_voices = dict(64)
   midi_sustained = []
   mut i = 0
   while i < inst.len { inst[i] = 0 held[i] = false i += 1 }
   mouse_note = -1
   return
}

fn active_count() int {
   mut n = 0
   mut i = 0
   while i < held.len { if held[i] { n += 1 } i += 1 }
   n
}

fn update_pointer(any win, f64 view_w, f64 view_h) {
   def mv = viewer.mouse_view(win, view_w, view_h)
   mx = float(mv.get(2, 0.0)) * view_w / max_f64(1.0, float(mv.get(0, view_w)))
   my = float(mv.get(3, 0.0)) * view_h / max_f64(1.0, float(mv.get(1, view_h)))
   md = window.mouse_down(win, 0)
   mp = md && !md_prev
   return
}

fn finish_pointer() {
   md_prev = md
   if !md { drag_id = "" }
   return
}

fn update_keys(any win) {
   if window.key_pressed(win, KEY_Z) && OCT > -1 { panic_notes() OCT -= 1 }
   if window.key_pressed(win, KEY_X) && OCT < 4 { panic_notes() OCT += 1 }
   if window.key_pressed(win, KEY_SPACE) { panic_notes() }
   if window.key_pressed(win, KEY_1) { set_preset("clean") }
   if window.key_pressed(win, KEY_2) { set_preset("wide") }
   if window.key_pressed(win, KEY_3) { set_preset("echo") }
   if window.key_pressed(win, KEY_4) { set_preset("space") }
   if window.key_pressed(win, KEY_5) { set_preset("lofi") }
   if window.key_pressed(win, KEY_6) { set_preset("crush") }
   if window.key_pressed(win, KEY_7) { set_preset("flange") }
   mut i = 0
   while i < KEY_CODES.len {
      def down = window.key_down(win, KEY_CODES[i])
      if down && !held[i] { trigger_idx(i) } elif !down && held[i] && mouse_note != i { release_idx(i) }
      i += 1
   }
   return
}

fn text(int f, str s, f64 x, f64 y, any color) { gfx.draw_text(f, s, x, y, color) return }

fn hit(f64 x, f64 y, f64 w, f64 h) bool { viewer.hit(x, y, w, h, mx, my) }

fn button(str id, str label, f64 x, f64 y, f64 w, f64 h, bool on=false) bool {
   def hov = hit(x, y, w, h)
   def bg = gui.theme_color(on ? "surface_active" : (hov ? "surface_hover" : "surface"))
   def fg = on ? gui.theme_color("text") : (hov ? gui.theme_color("info") : gui.theme_color("text_dim"))
   gfx.draw_rect_rounded(x, y, w, h, 11.0, bg, 16)
   if on { gfx.draw_rect_rounded(x + 8.0, y + h - 6.0, w - 16.0, 3.0, 2.0, gui.theme_color("accent"), 8) }
   text(font_small, label, x + 12.0, y + 9.0, fg)
   mp && hov
}

fn slider(str id, str label, f64 x, f64 y, f64 w, f64 value, f64 lo, f64 hi, str readout, any color) f64 {
   def track_y = y + 24.0
   def hov = hit(x, track_y - 10.0, w, 28.0)
   if mp && hov { drag_id = id }
   mut out = value
   if drag_id == id && md {
      def f64 next_value = lo + clamp_f64((mx - x) / max_f64(1.0, w), 0.0, 1.0) * (hi - lo)
      if next_value != out {
         out = next_value
         fx_dirty = true
      }
   }
   def f64 t = clamp_f64((out - lo) / max_f64(0.000001, hi - lo), 0.0, 1.0)
   text(font_small, label, x, y, gui.theme_color("text"))
   def str shown=id=="hpf" || id=="lpf" ? hz(out) : (id=="time" ? ms(out) : pct(out))
   text(font_small, shown, x + w - 54.0, y, gui.theme_color("text_dim"))
   gfx.draw_rect_rounded(x, track_y, w, 8.0, 4.0, gui.theme_color("window"), 8)
   gfx.draw_rect_rounded(x, track_y, max_f64(4.0, w * t), 8.0, 4.0, color, 8)
   gfx.draw_circle(x + w * t, track_y + 4.0, hov || drag_id == id ? 7.0 : 5.5, color, 24)
   out
}

fn draw_header(f64 sw) {
   gfx.draw_rect_rounded(28.0, 24.0, sw - 56.0, 126.0, 22.0, gui.theme_color("surface"), 22)
   text(font_title, "Nytrix Synth", 54.0, 48.0, gui.theme_color("text"))
   text(font_body, "click keys/sliders · 1-7 presets · Z/X octave · SPACE panic", 56.0, 94.0, gui.theme_color("text_dim"))
   text(font_small, "A S D F G H J K L ;  /  W E T Y U O P", 56.0, 124.0, gui.theme_color("text_dim"))
   def status = AUDIO_OK ? ("audio=" + snd.get_backend_name()) : "audio=none"
   def c = AUDIO_OK ? gui.theme_color("ok") : gui.theme_color("danger")
   def x = sw - 420.0
   def fx_clicked = button("fx_toggle", p_fx ? "FX ON" : "FX OFF", x, 54.0, 86.0, 32.0, p_fx)
   if fx_clicked { p_fx = !p_fx apply_fx() }
   text(font_small, status, x + 104.0, 62.0, c)
   text(font_small, "oct " + to_str(OCT) + "  on " + to_str(active_count()) + "  last " + last + (MIDI_STREAMS.len > 0 ? "  midi " + to_str(MIDI_SOURCES) : ""), x + 104.0, 96.0, gui.theme_color("text"))
   if pulse > 0.0 { gfx.draw_circle(sw - 54.0, 87.0, 16.0 + pulse * 32.0, gui.theme_color_alpha("accent",pulse*0.28), 64) }
   gfx.draw_circle(sw - 54.0, 87.0, 16.0, active_count() > 0 ? gui.theme_color("ok") : gui.theme_color("border"), 48)
   return
}

fn draw_panel(f64 sw, f64 sh) {
   def x = 28.0
   def y = 162.0
   def w = sw - 56.0
   def h = 188.0
   gfx.draw_rect_rounded(x, y, w, h, 22.0, gui.theme_color("surface"), 22)
   text(font_body, "Patch", x + 24.0, y + 28.0, gui.theme_color("text"))
   mut bx = x + 24.0
   mut i = 0
   while i < PRESETS.len {
      def name = PRESETS[i]
      if button("preset_" + name, to_str(i + 1) + " " + name, bx, y + 52.0, 94.0, 34.0, patch == name) { set_preset(name) }
      bx += 102.0
      i += 1
   }
   def sx = x + 24.0
   def sy = y + 102.0
   def col = (w - 72.0) / 4.0
   p_master = slider("master", "Master", sx, sy, col - 20.0, p_master, 0.0, 1.0, pct(p_master), gui.theme_color("ok"))
   p_drive = slider("drive", "Drive", sx + col, sy, col - 20.0, p_drive, 0.0, 1.0, pct(p_drive), gui.theme_color("accent"))
   p_comp = slider("comp", "Comp", sx + col * 2.0, sy, col - 20.0, p_comp, 0.0, 1.0, pct(p_comp), gui.theme_color("info"))
   p_crush = slider("crush", "Bitcrush", sx + col * 3.0, sy, col - 20.0, p_crush, 0.0, 1.0, pct(p_crush), gui.theme_color("danger"))
   p_hpf = slider("hpf", "High Pass", sx, sy + 54.0, col - 20.0, p_hpf, 10.0, 600.0, hz(p_hpf), gui.theme_color("info"))
   p_lpf = slider("lpf", "Low Pass", sx + col, sy + 54.0, col - 20.0, p_lpf, 1000.0, 22000.0, hz(p_lpf), gui.theme_color("info"))
   p_chorus = slider("chorus", "Chorus", sx + col * 2.0, sy + 54.0, col - 20.0, p_chorus, 0.0, 1.0, pct(p_chorus), gui.theme_color("accent"))
   p_flanger = slider("flanger", "Flanger", sx + col * 3.0, sy + 54.0, col - 20.0, p_flanger, 0.0, 1.0, pct(p_flanger), gui.theme_color("accent"))
   return
}

fn draw_fx_panel(f64 sw, f64 sh) {
   def x = 28.0
   def y = 368.0
   def w = sw - 56.0
   def h = 146.0
   def col = (w - 72.0) / 4.0
   gfx.draw_rect_rounded(x, y, w, h, 22.0, gui.theme_color("surface"), 22)
   text(font_body, "Delay / Space / Motion", x + 24.0, y + 28.0, gui.theme_color("text"))
   def sx = x + 24.0
   def sy = y + 58.0
   p_delay = slider("delay", "Delay", sx, sy, col - 20.0, p_delay, 0.0, 1.0, pct(p_delay), gui.theme_color("ok"))
   p_time = slider("time", "Time", sx + col, sy, col - 20.0, p_time, 0.025, 1.0, ms(p_time), gui.theme_color("ok"))
   p_fb = slider("fb", "Feedback", sx + col * 2.0, sy, col - 20.0, p_fb, 0.0, 0.9, pct(p_fb), gui.theme_color("ok"))
   p_reverb = slider("reverb", "Reverb", sx + col * 3.0, sy, col - 20.0, p_reverb, 0.0, 1.0, pct(p_reverb), gui.theme_color("info"))
   p_trem = slider("trem", "Tremolo", sx, sy + 54.0, col - 20.0, p_trem, 0.0, 1.0, pct(p_trem), gui.theme_color("accent"))
   p_pan = slider("pan", "AutoPan", sx + col, sy + 54.0, col - 20.0, p_pan, 0.0, 1.0, pct(p_pan), gui.theme_color("accent"))
   if button("load_patch", "LOAD", sx + col * 2.0, sy + 44.0, 72.0, 34.0) {
      preset_status=restore_patch(synth.load_patch(preset_file)) ? "Loaded" : "Invalid preset"
   }
   if button("save_patch", "SAVE", sx + col * 2.0 + 80.0, sy + 44.0, 72.0, 34.0) {
      preset_status=synth.save_patch(preset_file,current_patch()) ? "Saved" : "Save failed"
   }
   text(font_small,preset_status!="" ? preset_status+" · "+path.basename(preset_file) : path.basename(preset_file),sx+col*2.0,sy+22.0,gui.theme_color("text_dim"))
   if button("panic", "PANIC", sx + col * 3.0, sy + 44.0, 112.0, 34.0, false) { panic_notes() }
   return
}

fn draw_key(f64 x, f64 y, f64 w, f64 h, bool black, bool on, str k, str name) {
   def fill = on ? (black ? gui.theme_color("accent") : gui.theme_color("info")) : (black ? gui.theme_color("window") : gui.theme_color("text"))
   def fg = (black || on) ? gui.theme_color("text") : gui.theme_color("bg_canvas")
   gfx.draw_rect_rounded(x, y, w, h, black ? 9.0 : 14.0, fill, 18)
   if on { gfx.draw_rect_rounded(x + 8.0, y + 8.0, w - 16.0, 5.0, 3.0, gui.theme_color("text"), 8) }
   elif black { gfx.draw_rect_rounded(x + 7.0, y + 7.0, w - 14.0, 4.0, 3.0, gui.theme_color("surface_hover"), 8) }
   text(font_key, k, x + 14.0, y + 16.0, fg)
   text(font_body, name, x + 14.0, y + h - 40.0, fg)
   return
}

fn key_hit_idx(f64 key_x, f64 key_y, f64 key_w, f64 key_h, f64 black_w, f64 black_h) int {
   mut i = 0
   while i < KEY_CODES.len {
      if BLACK_KEYS[i] {
         def x = key_x + (float(WHITE_KEY_INDEX[i]) + 1.0) * key_w - black_w * 0.5 - 3.0
         if hit(x, key_y, black_w, black_h) { return i }
      }
      i += 1
   }
   i = 0
   while i < KEY_CODES.len {
      if !BLACK_KEYS[i] {
         def x = key_x + float(WHITE_KEY_INDEX[i]) * key_w
         if hit(x, key_y, key_w - 6.0, key_h) { return i }
      }
      i += 1
   }
   -1
}

fn update_mouse_piano(f64 key_x, f64 key_y, f64 key_w, f64 key_h, f64 black_w, f64 black_h) {
   if !md && mouse_note >= 0 { release_idx(mouse_note) mouse_note = -1 }
   if mp {
      def idx = key_hit_idx(key_x, key_y, key_w, key_h, black_w, black_h)
      if idx >= 0 { mouse_note = idx trigger_idx(idx) }
   }
   return
}

fn draw_keyboard(f64 sw, f64 sh) {
   def key_x = 42.0
   def f64 dock_h = min_f64(240.0, max_f64(180.0, sh * 0.25))
   def key_y = sh - dock_h - 22.0
   def key_h = dock_h - 44.0
   def key_w = (sw - key_x * 2.0) / 10.0
   def black_w = key_w * 0.56
   def black_h = key_h * 0.58
   gfx.draw_rect_rounded(key_x - 18.0, key_y - 18.0, sw - key_x * 2.0 + 36.0, key_h + 36.0, 24.0, gui.theme_color("window"), 24)
   text(font_small, "PIANO", key_x - 4.0, key_y - 42.0, gui.theme_color("text_dim"))
   update_mouse_piano(key_x, key_y, key_w, key_h, black_w, black_h)
   mut i = 0
   while i < KEY_CODES.len {
      if !BLACK_KEYS[i] {
         def x = key_x + float(WHITE_KEY_INDEX[i]) * key_w
         draw_key(x, key_y, key_w - 6.0, key_h, false, held[i], KEY_LABELS[i], NOTE_LABELS[i])
      }
      i += 1
   }
   i = 0
   while i < KEY_CODES.len {
      if BLACK_KEYS[i] {
         def x = key_x + (float(WHITE_KEY_INDEX[i]) + 1.0) * key_w - black_w * 0.5 - 3.0
         draw_key(x, key_y, black_w, black_h, true, held[i], KEY_LABELS[i], NOTE_LABELS[i])
      }
      i += 1
   }
   return
}

fn draw_ui(f64 sw, f64 sh) {
   gfx.set_ortho_2d(0.0, sw, 0.0, sh)
   gfx.draw_rect(0.0, 0.0, sw, sh, gui.theme_color("bg_canvas"))
   draw_header(sw)
   draw_panel(sw, sh)
   draw_fx_panel(sw, sh)
   draw_keyboard(sw, sh)
   return
}

fn draw_frame(f64 sw,f64 sh) {
   gfx.clear_background(gui.theme_color("bg_canvas"))
   draw_ui(sw,sh)
   if fx_dirty { apply_fx() fx_dirty=false }
   finish_pointer()
}

fn _held_mask() int {
   mut int mask=0
   for i in range(held.len) { if held[i] { mask=mask|(1<<i) } }
   mask
}

fn load_fonts() {
   mut list<str> fonts = []
   if is_list(viewer.FONT_CANDIDATES) { fonts = viewer.FONT_CANDIDATES }
   font_title = gfx.font_load_first(fonts, 30)
   font_body = gfx.font_load_first(fonts, 18)
   font_small = gfx.font_load_first(fonts, 14)
   font_key = gfx.font_load_first(fonts, 16)
   if font_title { gfx.font_allow_color_fallback(font_title, true) }
   if font_body { gfx.font_allow_color_fallback(font_body, true) viewer.set_font(font_body) }
   if font_small { gfx.font_allow_color_fallback(font_small, true) }
   if font_key { gfx.font_allow_color_fallback(font_key, true) }
   return
}

;; Embedded instrument workspace. These controls use the project and the
;; session's existing voice/event queue, never the standalone mixer.
fn workspace_lane(dict s) int {
   if s.get("session_mode",false) { return int(s.get("track",0)) }
   def int arm=int(s.get("arm",-1))
   arm>=0 && arm<tl.TRACKS ? arm : max(0,min(tl.TRACKS-1,int(s.get("track",0))))
}

fn release_workspace(dict s) {
   controls.release_hit(s,true)
   s["env_handle"]=0
   if is_list(s.get("held",{}).get("synth:pointer")) {
      _=session.perform(s,"synth:pointer",0,0)
   }
   s["synth_mouse"]=-1
}

fn pointer_note(dict s,int offset) bool {
   if offset<0 { release_workspace(s) return true }
   if offset>=KEY_CODES.len { return false }
   def int note=(int(s["octave"])+1)*12+offset
   if note>127 || note<1 { return false }
   def item=s["held"].get("synth:pointer")
   if is_list(item) {
      if item[0]==workspace_lane(s) && item[1]==note { return true }
      if !session.perform(s,"synth:pointer",0,0) { return false }
   }
   def bool ok=session.perform(s,"synth:pointer",note,100)
   s["synth_mouse"]=ok ? offset : -1
   ok
}

fn _workspace_held(dict s,int lane,int note) bool {
   for value in dict_keys(s["held"]) {
      def item=s["held"].get(value)
      if is_list(item) && item[0]==lane && item[1]==note { return true }
   }
   false
}

fn _piano_rect(list bounds,int i,f64 z) list {
   def f64 x=float(bounds[0])
   def f64 y=float(bounds[1])
   def f64 w=float(bounds[2])/10.0
   def f64 h=float(bounds[3])
   def f64 black=w*0.58
   if BLACK_KEYS[i] { return [x+float(WHITE_KEY_INDEX[i]+1)*w-black*0.5,y,black,h*0.58] }
   [x+float(WHITE_KEY_INDEX[i])*w,y,max(1.0,w-z),h]
}

fn _piano_index(list bounds,f64 x,f64 y,f64 z) int {
   for pass in [true,false] {
      for i in range(KEY_CODES.len) {
         if BLACK_KEYS[i]!=pass { continue }
         def rect=_piano_rect(bounds,i,z)
         if viewer.hit(float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),x,y) { return i }
      }
   }
   -1
}

fn _workspace_piano(dict s,int lane,f64 scale,f64 h) {
   gui.spacer_px(h)
   def bounds=gui.last_item_rect()
   def over=gui.item_hovered() && !gui.any_popup_open()
   def int press=gui.mouse_press_seq()
   def bool down=gui.mouse_down()
   if down && press!=s.get("synth_press",-1) {
      s["synth_press"]=press
      def at=gui.mouse_press_xy()
      def int picked=over ? _piano_index(bounds,float(at[0]),float(at[1]),scale) : -1
      s["synth_pointer_capture"]=picked>=0
   }
   if !down || gui.any_popup_open() {
      s["synth_pointer_capture"]=false
      if is_list(s["held"].get("synth:pointer")) { release_workspace(s) }
   } elif s.get("synth_pointer_capture",false) {
      def at=gui.mouse_xy()
      def int picked=over ? _piano_index(bounds,float(at[0]),float(at[1]),scale) : -1
      if picked!=int(s.get("synth_mouse",-1)) { _=pointer_note(s,picked) }
   }
   def int base=(int(s["octave"])+1)*12
   for black in [false,true] {
      for i in range(KEY_CODES.len) {
         if BLACK_KEYS[i]!=black { continue }
         def rect=_piano_rect(bounds,i,scale)
         def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),kh=float(rect[3])
         def bool on=_workspace_held(s,lane,base+i)
         ;; A piano remains a piano in either a dark or light UI theme.
         def list fill=on ? design.track_color(lane) : (black ? [0.16,0.16,0.17,1.0] : [0.86,0.86,0.85,1.0])
         def list ink=black && !on ? [0.92,0.92,0.92,1.0] : [0.12,0.12,0.12,1.0]
         gui.paint_rect(x,y,w,kh,fill)
         gui.paint_rect(x,y,w,max(1.0,scale),on ? design.track_color(lane) : gui.theme_color("border"))
         if black && !on { gui.paint_rect(x,y+kh-3.0*scale,w,3.0*scale,[0.09,0.09,0.10,1.0]) }
         if w>=18.0*scale {
            ;; Keep the white-key caption below the black-key footprint.
            ;; Two stacked lines would overlap accidentals in a compact piano.
            def label=!black && w>=36.0*scale ? note_name(base+i,NOTE_LABELS[i])+"/"+KEY_LABELS[i] : KEY_LABELS[i]
            gui.push_clip_rect(rect)
            gui.paint_text(x+4.0*scale,y+kh-18.0*scale,label,ink,true)
            gui.pop_clip_rect()
         }
      }
   }
}

fn _audition_height(f64 width,f64 scale) f64 {
   def f64 row=max(36.0*scale,gui._labelled_h("Octave"))
   def f64 gap=gui.layout_gap()
   ;; The track selector already names the live destination. Keep the
   ;; footer to one control row and a meter, even in a compact dock.
   row+2.0*gap+8.0*scale+(width<180.0*scale ? row+gap : 0.0)
}

fn _piano_height(dict s,f64 width,f64 scale,f64 audition) f64 {
   if !s.get("synth_keys",true) { return 0.0 }
   ;; Leave room for the chosen view's navigation and at least one usable
   ;; content row. A short dock gets a shorter piano, not a second toolbar.
   mut f64 body=88.0*scale
   if !s.get("synth_front",false) && !s.get("synth_presets",false) {
      body+=(width>=620.0*scale ? 28.0 : 56.0)*scale
      if int(s.get("synth_graph",0))==3 { body+=gui._labelled_h("Insert strip") }
   }
   def f64 available=gui.remaining_h()-audition-body
   if available<36.0*scale { return 0.0 }
   min(available,(width>=640.0*scale ? 60.0 : 48.0)*scale)
}

fn _live_controls(dict s,f64 scale) {
   def octave=gui.combo_box("octave","Octave",["0","1","2","3","4","5","6","7","8"],int(s["octave"]))
   gui.tooltip("Octave for the live keyboard")
   if octave!=int(s["octave"]) {
      release_workspace(s)
      session.release_keys(s)
      s["synth_pointer_capture"]=false
      s["octave"]=octave
   }
   if action.button("release","stop","Release","Release held keyboard and MIDI notes",0.0,max(36.0*scale,gui._labelled_h("Octave"))) {
      session.release_keys(s)
      release_workspace(s)
      s["synth_pointer_capture"]=false
   }
}

fn _audition_strip(dict s,int lane,f64 scale,bool piano,f64 piano_h) {
   gui.separator()
   def f64 width=gui.remaining_w()
   if width>=340.0*scale {
      gui.layout_row([0.0,78.0*scale,98.0*scale],6.0*scale)
      def notes=s.get("held",{})
      mut count=0
      for key in dict_keys(notes) {
         def held=notes.get(key)
         if is_list(held) && int(held[0])==lane { count+=1 }
      }
      def track=s["doc"]["tracks"][lane]
      def hint=width>=660.0*scale ? (int(track["patch"])==0 ? "   ·   Use the pads for kick, snare and hi-hat" : "   ·   A W S E D F T G   ·   Z / X octave") : ""
      gui.text_cell("Audition  ·  "+to_str(track["name"])+(count>0 ? "   ·   Held "+to_str(count) : hint))
   } else {
      if width>=180.0*scale { gui.layout_row([0.0,98.0*scale],6.0*scale) }
   }
   _live_controls(s,scale)
   gui.finish_layout_row()
   def ptr e=s.get("engine",0)
   def int peak=e ? engine.track_peak(e,lane) : 0
   gui.spacer_px(4.0*scale)
   waveforms.meter(gui.last_item_rect(),peak,false)
   gui.spacer_px(3.0*scale)
   if piano { _workspace_piano(s,lane,scale,piano_h) }
   else {
      if is_list(s["held"].get("synth:pointer")) { release_workspace(s) }
      s["synth_pointer_capture"]=false
   }
}

fn draw_workspace(dict s) {
   controls.release_hit(s)
   gui.push_id("synth")
   def scale=gui.scale()
   def tracks=s["doc"]["tracks"]
   mut names=[]
   for track in tracks { names=names.append(track["name"]) }
   mut int lane=workspace_lane(s)
   ;; Keep the actual audition destination, track and source in one place.
   ;; The same selection survives switching the graph and preset library.
   def bool inline_source=gui.remaining_w()>=280.0*scale
   def low=gui.remaining_h()<400.0*scale
   def inline_keys=low && gui.remaining_w()>=564.0*scale
   ;; Preserve explicit graph entry points and compact graph navigation.
   ;; A fresh desktop Instrument opens on the hands-on front panel.
   if !s.contains("synth_front") {
      s["synth_front"]=(s.get("studio",false) || gui.remaining_w()>=850.0*scale) && !s.contains("synth_graph") && !s.contains("synth_node")
   }
   ;; Keep source, page and keyboard controls together on a wide panel.
   ;; The routing graph has its own mode tabs and keeps a separate row.
   def bool joined=!low && gui.remaining_w()>=940.0*scale && (s.get("synth_front",false) || s.get("synth_presets",false))
   def f64 page_h=joined ? gui._labelled_h("Track") : 27.0*scale
   if joined { gui.layout_row([0.0,0.0,72.0*scale,86.0*scale,86.0*scale,86.0*scale,76.0*scale],5.0*scale) }
   elif inline_keys { gui.layout_row([0.0,0.0,66.0*scale,69.0*scale,90.0*scale],6.0*scale) }
   elif inline_source { gui.layout_row([0.0,0.0,65.0*scale],6.0*scale) }
   elif gui.remaining_w()>=190.0*scale { gui.layout_row([0.0,82.0*scale],6.0*scale) }
   def int next=gui.combo_box("track","Track",names,lane)
   gui.tooltip("Select the instrument and audition track")
   if next!=lane {
      session.release_keys(s)
      release_workspace(s)
      _=session.select_track(s,next)
      if s.get("arm",-1)>=0 { s["arm"]=next }
      lane=next
      s["synth_node"]=""
      s["synth_edit"]=false
      s["synth_scroll_reset"]=true
      s["synth_pointer_capture"]=false
      s["synth_sf_library"]=0
   }
   if s.contains("synth_workspace_lane") && s["synth_workspace_lane"]!=lane {
      session.release_keys(s)
      release_workspace(s)
      s["synth_node"]="" s["synth_edit"]=false s["synth_scroll_reset"]=true
      s["synth_pointer_capture"]=false
      s["synth_sf_library"]=0
   }
   s["synth_workspace_lane"]=lane
   if !s.get("session_mode",false) { _=session.select_track(s,lane) }
   if s.get("session_mode",false) && int(s.get("arm",-1))>=0 && int(s["arm"])!=lane {
      session.release_keys(s)
      release_workspace(s)
      s["arm"]=lane
   }
   if inline_source {
      modular.draw_source(s,lane,"Instrument source")
   }
   def armed=s.get("arm",-1)==lane
   if action.button("arm","record","Arm","Record keyboard and MIDI notes on this track",0.0,max(36.0*scale,gui._labelled_h("Track")),armed) {
      session.release_keys(s)
      s["arm"]=armed ? -1 : lane
   }
   if inline_keys { _live_controls(s,scale) }
   if !joined {
      gui.finish_layout_row()
      if !inline_source { modular.draw_source(s,lane,"Instrument source") }
      gui.spacing(0.5)
   }
   def bool one_row=gui.remaining_w()>=280.0*scale
   def bool separated=gui.remaining_w()>=500.0*scale
   def bool wide_graph=!joined && gui.remaining_w()>=940.0*scale
   mut bool page_selected=false
   ;; A page selector is a small control group on desktop, with the
   ;; independent piano switch aligned to the other edge.
   if !joined && separated { gui.layout_row([90.0*scale,90.0*scale,90.0*scale,0.0,76.0*scale],4.0*scale) }
   elif !joined { gui.layout_row(one_row ? [0.0,0.0,0.0,66.0*scale] : [0.0,0.0,0.0],4.0*scale) }
   if gui.segment("front","Panel",s.get("synth_front",false) && !s.get("synth_presets",false),0.0,page_h,true) {
      page_selected=true
      s["synth_front"]=true s["synth_presets"]=false
   }
   gui.tooltip("Edit the instrument front panel")
   if gui.segment("graph","Graph",!s.get("synth_front",false) && !s.get("synth_presets",false),0.0,page_h,true) {
      page_selected=true
      s["synth_front"]=false s["synth_presets"]=false
   }
   gui.tooltip("Edit the signal path, modulation, routing and insert rack")
   if gui.segment("presets","Presets",s.get("synth_presets",false),0.0,page_h,true) {
      page_selected=true
      s["synth_presets"]=true
      s["synth_sf_library"]=0
   }
   gui.tooltip(modular.soundfont_active(s,lane) ? "Browse SoundFont programs and instrument snapshots" : "Browse instrument presets and snapshots")
   def bool inline_mode=wide_graph && !s.get("synth_front",false) && !s.get("synth_presets",false)
   if inline_mode { _=modular.mode_switch(s) }
   elif !joined && separated { gui.text_cell("") }
   ;; Preserve an explicit piano choice. In short windows start with room
   ;; for the sound controls and keep keyboard audition available.
   def bool auto_keys=!low && gui.remaining_h()>=370.0*scale
   def bool keys=s.get("synth_keys",auto_keys)
   if gui.segment("keyboard","Piano",keys,one_row ? 0.0 : min(gui.remaining_w(),90.0*scale),page_h,true) {
      s["synth_keys"]=!keys
      if keys { release_workspace(s) s["synth_pointer_capture"]=false }
   }
   gui.tooltip("Show or hide the playable piano")
   gui.finish_layout_row()
   gui.spacing(0.5)
   mut bool show_strip=!inline_keys && (!low || s.get("synth_keys",false))
   def f64 audition_h=show_strip ? max(56.0*scale,_audition_height(gui.remaining_w(),scale)) : 0.0
   def f64 piano_h=s.get("synth_keys",auto_keys) ? _piano_height(s,gui.remaining_w(),scale,audition_h) : 0.0
   ;; A shallow dock can host either the editor or the keys. Keep the
   ;; current patch page intact while the piano borrows its space.
   s["synth_piano_only"]=false
   if low && s.get("synth_keys",false) && piano_h<=0.0 {
      if page_selected {
         show_strip=false
         s["synth_keys"]=false
         release_workspace(s)
         s["synth_pointer_capture"]=false
      } else {
         if !inline_keys && gui.remaining_h()>=gui._labelled_h("Octave")+42.0*scale {
            gui.layout_row([0.0,98.0*scale],6.0*scale)
            _live_controls(s,scale)
            gui.finish_layout_row()
         }
         s["synth_piano_only"]=true
         s["synth_piano_visible"]=true
         _workspace_piano(s,lane,scale,max(1.0,gui.remaining_h()))
         gui.pop_id()
         return
      }
   }
   def bool piano=piano_h>0.0
   s["synth_piano_visible"]=piano
   def f64 footer=piano_h+(show_strip ? audition_h : 0.0)
   if s.get("synth_presets",false) {
      gui.begin_scroll_area("presetsBody",0.0,max(1.0,gui.remaining_h(footer)))
      mut bool programs=false
      if modular.soundfont_active(s,lane) {
         gui.push_id("synth")
         def int mode=gui.tab_strip("soundfontPresetView",["Bank / program","Instrument snapshots"],int(s.get("synth_sf_library",0)))
         s["synth_sf_library"]=mode
         programs=mode==0
         if programs { sfui.draw(s,lane) }
         gui.pop_id()
      }
      if !programs { presets.draw(s,lane,scale) }
      gui.end_scroll_area()
   } elif s.get("synth_front",false) { panel.draw(s,lane,footer) }
   else { modular.draw(s,lane,footer,false,inline_mode) }
   ;; The scroll body restores the root widget ID prefix. Re-enter Synth so
   ;; the live audition controls keep their existing accessibility IDs.
   gui.pop_id()
   gui.push_id("synth")
   if show_strip { _audition_strip(s,lane,scale,piano,piano_h) }
   elif piano { _workspace_piano(s,lane,scale,piano_h) }
   else {
      if is_list(s["held"].get("synth:pointer")) { release_workspace(s) }
      s["synth_pointer_capture"]=false
   }
   gui.pop_id()
}

fn run(list options=args.args()) int {
   "Explicit legacy keyboard instrument, with its own patch file workflow."
   ;; CLI dispatch accepts the separator used by the DAW command line.
   def list argv=options.get(1,"")=="--" ? [options.get(0,"")]+slice(options,2,options.len) : options
   if args.flag_from(argv,"--help") || args.flag_from(argv,"-h") {
      print("daw --legacy-synth [--preset FILE] [FRAMES]")
      print("  --preset FILE or --preset=FILE loads a NySynth .nysynth patch.")
      print("  NY_SYNTH_PRESET selects the Save/Load file (default NySynth.nysynth).")
      print("  FRAMES is the optional legacy fixture frame limit.")
      return 0
   }
   def str requested=args.value_from(argv,"--preset","")
   if args.flag_from(argv,"--preset") && requested=="" { eprint("Use --preset FILE to open a NySynth preset.") return 2 }
   def str configured=common.env_trim("NY_SYNTH_PRESET")
   preset_file=requested!="" ? requested : (configured!="" ? configured : "NySynth.nysynth")
   def dict startup=requested!="" ? synth.load_patch(requested) : {}
   if requested!="" && startup.len==0 { eprint("Invalid NySynth preset: "+requested) return 2 }
   gfx.apply_backend_env()
   gfx.apply_backend_argv(1,argv)
   mut win = gfx.init_window(W0, H0, "Nytrix Lush Synth", FLAGS, false, true, 1)
   if !win { eprint("Cannot open the synth window") return 1 }
   ready("synth")
   def mock_backend = is_dict(win) && !!win.get("_mock", false)
   def fx = start_ui(0, 0, mock_backend,false)
   def int want=args.first_positive_int_from(argv)
   if want>0 { fx.set(0,want) }
   window.set_exit_key(win, KEY_ESCAPE)
   load_fonts()
   AUDIO_OK = gfx.get_backend_type() == int(gfx.BACKEND_MOCK) ? false : snd.init(true)
   if AUDIO_OK { build_sources() }
   init_state()
   set_preset("wide")
   if startup.len>0 { _=restore_patch(startup) preset_status="Loaded" }
   ;; Replays and audio-less runs stay deterministic unless MIDI is requested.
   if common.env_trim("NY_SYNTH_MIDI") == "1" || (AUDIO_OK && !common.env_truthy("NYTRIX_UI_REPLAY")) { midi_init() }
   print("audio backend=" + snd.get_backend_name() + " ok=" + to_str(AUDIO_OK))
   def cache=own(app_cache.create())
   mut int last_tick=ticks()
   while !gfx.window_should_close(win) && tick_ui(fx) {
      if quit_key(next_ui_key(fx)) { break }
      if mock_backend && !common.env_truthy("NYTRIX_UI_REPLAY") {
         if !gfx.begin_frame_clear(gui.theme_color("bg_canvas")) { continue }
         text(font_title, "Nytrix Lush Synth", 24.0, 24.0, gui.theme_color("text"))
         gfx.end_frame()
         continue
      }
      _=window.replay_window_frame(win)
      def fb = gfx.get_active_backend()==int(gfx.BACKEND_GL) ? window.get_framebuffer_size(win) : gfx.framebuffer_size_f64(W0, H0)
      def f64 fb_w = max_f64(1.0, float(fb.get(0, W0)))
      def f64 fb_h = max_f64(1.0, float(fb.get(1, H0)))
      def f64 ui_scale = min_f64(1.0, min_f64(fb_w / UI_MIN_W, fb_h / float(H0)))
      def ui_w = fb_w / ui_scale
      def ui_h = fb_h / ui_scale
      update_pointer(win, ui_w, ui_h)
      def int now=ticks()
      def f64 dt=common.env_truthy("NYTRIX_UI_REPLAY") ?
      float(common.env_int_clamped("NYTRIX_FIXTURE_FRAME_MS",16,1,1000))/1000.0 : float(now-last_tick)/1000000000.0
      last_tick=now
      if pulse > 0.0 { pulse = max_f64(0.0, pulse - dt * 2.8) }
      update_keys(win)
      midi_poll()
      app_cache.prepare(cache,int(fb_w),int(fb_h),[gui.theme_revision(),mx,my,OCT,patch,last,_held_mask(),
            p_master,p_drive,p_comp,p_hpf,p_lpf,p_delay,p_time,p_fb,p_reverb,p_chorus,p_flanger,p_crush,p_trem,p_pan,p_fx,
            preset_status,preset_file,MIDI_STREAMS.len,MIDI_SOURCES],
         md || md_prev || mp || pulse>0.0 || mouse_note>=0 || drag_id!="" || fx_dirty)
      if app_cache.present(cache,gui.theme_color("bg_canvas"),fn() { draw_frame(ui_w,ui_h) }) { continue }
      if !gfx.begin_frame() { continue }
      draw_frame(ui_w,ui_h)
      if gfx.end_frame() { app_cache.drawn(cache) }
   }
   panic_notes()
   mut msi = 0
   while msi < MIDI_STREAMS.len { midi.close_stream(MIDI_STREAMS.get(msi, 0)) msi += 1 }
   MIDI_STREAMS=[] MIDI_SOURCES=0
   snd.shutdown()
   gfx.close_window()
   exit_status(fx)
}
