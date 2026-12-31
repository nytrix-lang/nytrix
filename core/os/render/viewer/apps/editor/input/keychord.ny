;; Keywords: editor keychord shortcuts input os ui render viewer text
;; Editor key chord parsing and shortcut matching helpers.
;; References:
;; - core.os.render.viewer.interface.events.keyboard
module core.os.render.viewer.apps.editor.input.keychord(
   PREFIX_TIMEOUT, empty_state, tick, clear, pending, describe, event_chord, command_chord
)

use core
use core.str as str
use core.os.render.viewer.apps.editor.input.commands as commands
use core.os.render.window.consts as key

def PREFIX_TIMEOUT = 8.0

;; Returns the result of the `empty_state` operation.
fn empty_state() dict {
   {"prefix": "", "timer": 0.0}
}

;; Returns the result of the `tick` operation.
fn tick(dict st, f64 dt) dict {
   if to_str(st.get("prefix", "")).len > 0 {
      st["timer"] = float(st.get("timer", 0.0)) - dt
      if float(st.get("timer", 0.0)) <= 0.0 { st = clear(st) }
   }
   st
}

;; Returns the result of the `clear` operation.
fn clear(dict st) dict {
   st["prefix"] = ""
   st["timer"] = 0.0
   st
}

;; Returns true when pending.
fn pending(dict st) bool {
   to_str(st.get("prefix", "")).len > 0
}

;; Returns the result of the `describe` operation.
fn describe(dict st) str {
   to_str(st.get("prefix", ""))
}

fn _mods(any data) int {
   int(data.get("mods", data.get("mod", 0)))
}

fn _key_name(int k) str {
   match k {
      key.KEY_A..key.KEY_Z -> chr(97 + (k - key.KEY_A))
      key.KEY_0..key.KEY_9 -> chr(48 + (k - key.KEY_0))
      key.KEY_TAB -> "TAB"
      key.KEY_ENTER -> "RET"
      key.KEY_ESCAPE -> "ESC"
      key.KEY_BACKSPACE -> "BACKSPACE"
      key.KEY_DELETE -> "DELETE"
      key.KEY_SPACE -> "SPC"
      key.KEY_LEFT -> "LEFT"
      key.KEY_RIGHT -> "RIGHT"
      key.KEY_UP -> "UP"
      key.KEY_DOWN -> "DOWN"
      key.KEY_HOME -> "HOME"
      key.KEY_END -> "END"
      key.KEY_PAGE_UP -> "PGUP"
      key.KEY_PAGE_DOWN -> "PGDN"
      key.KEY_KP_0..key.KEY_KP_9 -> "KP" + to_str(k - key.KEY_KP_0)
      key.KEY_KP_ADD -> "+"
      key.KEY_KP_SUBTRACT -> "-"
      key.KEY_KP_MULTIPLY -> "*"
      key.KEY_KP_DIVIDE -> "/"
      key.KEY_KP_DECIMAL -> "."
      key.KEY_KP_ENTER -> "RET"
      key.KEY_KP_EQUAL -> "="
      key.KEY_MINUS -> "-"
      key.KEY_EQUAL -> "="
      key.KEY_SEMICOLON -> ";"
      key.KEY_APOSTROPHE -> "'"
      key.KEY_COMMA -> ","
      key.KEY_PERIOD -> "."
      key.KEY_SLASH -> "/"
      key.KEY_GRAVE -> "`"
      key.KEY_LEFT_BRACKET -> "["
      key.KEY_RIGHT_BRACKET -> "]"
      key.KEY_BACKSLASH -> "\\"
      key.KEY_F1..key.KEY_F25 -> "F" + to_str(k - key.KEY_F1 + 1)
      _ -> "KEY" + to_str(k)
   }
}

fn _shifted_printable_name(int k) str {
   match k {
      key.KEY_0 -> ")"
      key.KEY_1 -> "!"
      key.KEY_2 -> "@"
      key.KEY_3 -> "#"
      key.KEY_4 -> "$"
      key.KEY_5 -> "%"
      key.KEY_6 -> "^"
      key.KEY_7 -> "&"
      key.KEY_8 -> "*"
      key.KEY_9 -> "("
      key.KEY_MINUS -> "_"
      key.KEY_EQUAL -> "+"
      key.KEY_SEMICOLON -> ":"
      key.KEY_APOSTROPHE -> "\""
      key.KEY_COMMA -> "<"
      key.KEY_PERIOD -> ">"
      key.KEY_SLASH -> "?"
      key.KEY_GRAVE -> "~"
      key.KEY_LEFT_BRACKET -> "{"
      key.KEY_RIGHT_BRACKET -> "}"
      key.KEY_BACKSLASH -> "|"
      _ -> ""
   }
}

fn event_chord(any data) str {
   "Returns a normalized chord like C-x, M-x, C-Shift-p, C-+."
   def mods = _mods(data)
   def k = int(data.get("key", key.KEY_NULL))
   def shifted = (mods & key.MOD_SHIFT) != 0
   def shifted_name = shifted ? _shifted_printable_name(k) : ""
   mut out = ""
   if (mods & key.MOD_CONTROL) != 0 { out += "C-" }
   if (mods & (key.MOD_ALT)) != 0 { out += "M-" }
   if (mods & (key.MOD_SUPER | key.MOD_META)) != 0 { out += "S-" }
   if shifted && shifted_name.len <= 0 { out += "Shift-" }
   out + (shifted_name.len > 0 ? shifted_name : _key_name(k))
}

fn command_chord(dict st, any data, any context=nil) list {
   "Returns [next_state, command] where command can be a complete chord or empty while waiting for a suffix."
   def prefix = to_str(st.get("prefix", ""))
   ;; Native events include the modifier press before the shifted suffix.
   ;; It is not a command, and must not consume an unfinished leader chord.
   def pressed=int(data.get("key",0))
   if prefix!="" && pressed>=key.KEY_LEFT_SHIFT && pressed<=key.KEY_RIGHT_SUPER { return [st,""] }
   mut ch=event_chord(data)
   ;; Emacs leader notation uses uppercase suffixes (f S, e Y), while
   ;; standalone shifted keys keep their explicit Shift- modifier.
   if prefix!="" && str.startswith(ch,"Shift-") && ch.len==7 {
      def k=int(data.get("key",0))
      if k>=key.KEY_A && k<=key.KEY_Z { ch=chr(65+k-key.KEY_A) }
   }
   ;; Any explicitly bound keyboard-quit key can cancel an unfinished chord.
   ;; Ctrl+G stays Go to Line; Ctrl+Alt+G is the default cancel alias.
   if commands.id_for_chord(ch, context) == "cancel" {
      return [clear(st), "cancel"]
   }
   def full = prefix.len > 0 ? prefix + " " + ch : ch
   if commands.has_chord_prefix(full, context) {
      st["prefix"] = full
      st["timer"] = PREFIX_TIMEOUT
      return [st, ""]
   }
   [prefix.len > 0 ? clear(st) : st, full]
}

#main {
   mut st = empty_state()
   def a = command_chord(st, {"key": key.KEY_SPACE, "mods": key.MOD_CONTROL})
   st = a.get(0)
   assert(pending(st) && to_str(a.get(1, "")) == "", "keychord prefix")
   def b1 = command_chord(st, {"key": key.KEY_F, "mods": 0})
   st = b1.get(0)
   def b = command_chord(st, {"key": key.KEY_S, "mods": 0})
   assert(to_str(b.get(1, "")) == "C-SPC f s", "keychord sequence")
   def c = command_chord(empty_state(), {"key": key.KEY_SPACE, "mods": key.MOD_CONTROL})
   def d = command_chord(c.get(0), {"key": key.KEY_L, "mods": 0})
   def e = command_chord(d.get(0), {"key": key.KEY_S, "mods": 0})
   assert(to_str(e.get(1, "")) == "C-SPC l s", "keychord long sequence")
   assert(event_chord({"key": key.KEY_EQUAL, "mods": key.MOD_SHIFT | key.MOD_CONTROL}) == "C-+", "keychord shifted punctuation")
   assert(event_chord({"key": key.KEY_KP_ADD, "mods": key.MOD_CONTROL}) == "C-+", "keychord keypad add")
   assert(event_chord({"key": key.KEY_P, "mods": key.MOD_SHIFT | key.MOD_CONTROL}) == "C-Shift-p", "keychord shifted letter")
   assert(commands.keymap() == "unified", "one keymap")
   assert(to_str(command_chord(empty_state(), {"key": key.KEY_G, "mods": key.MOD_CONTROL}).get(1, "")) == "C-g", "Ctrl+G opens Go to Line")
   assert(commands.id_for_chord(event_chord({"key": key.KEY_SPACE, "mods": key.MOD_CONTROL | key.MOD_SHIFT})) == "set-mark", "Ctrl+Shift+Space sets mark")
   def r0 = command_chord(empty_state(), {"key": key.KEY_C, "mods": key.MOD_CONTROL})
   assert(!pending(r0.get(0)) && commands.id_for_chord(to_str(r0.get(1, ""))) == "copy", "Ctrl+C copies immediately")
   def xr = command_chord(empty_state(), {"key": key.KEY_SPACE, "mods": key.MOD_CONTROL})
   def xs = command_chord(xr.get(0), {"key": key.KEY_X, "mods": 0})
   def xb = command_chord(xs.get(0), {"key": key.KEY_B, "mods": 0})
   assert(to_str(xb.get(1, "")) == "C-SPC x b" && commands.id_for_chord("C-SPC x b") == "switch-buffer", "unified buffer prefix")
   def cancelled = command_chord(xs.get(0), {"key": key.KEY_G, "mods": key.MOD_CONTROL | key.MOD_ALT})
   assert(to_str(cancelled.get(1, "")) == "cancel" && !pending(cancelled.get(0)), "keyboard quit interrupts an unfinished leader chord")
   print("✓ viewer editor keychord test passed")
}
