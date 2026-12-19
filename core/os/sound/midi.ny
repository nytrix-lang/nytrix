;; Keywords: midi portmidi sysex codec alsa winmm coremidi sound os
;; Native MIDI I/O front end: message constructors, a byte-stream codec, and a
;; portable device/stream API over the OS backends in core.os.sound.backend
;; (midi.alsa on Linux, midi.winmm on Windows, midi.coremidi on macOS).
;;
;; Messages are dicts: {"type": "note_on", "channel": 0, "note": 60,
;; "velocity": 100}. Received messages also carry "time_ns" (monotonic
;; receive time) and "device" (the stream's device id). Types: note_on, note_off,
;; poly_pressure, control_change, program_change, channel_pressure,
;; pitch_bend (value -8192..8191), sysex (data: bytes including F0..F7),
;; song_position, song_select, mtc_quarter, tune_request, clock, start,
;; continue, stop, active_sensing, reset.
;;
;; Portable stream API (Linux ALSA sequencer, Windows WinMM, macOS CoreMIDI):
;;   def devs = midi.list_devices()              ;; inputs and outputs, every OS
;;   def kb = midi.open_input(midi.find_device("keystation", true))
;;   def msgs = midi.read_messages(kb, 10)       ;; wait up to 10 ms
;;   midi.write_message(out_stream, midi.note_on(0, 60, 100))
;; Sequencer-specific routing (clients, ports, subscriptions) lives in
;; core.os.sound.backend.midi.alsa.
;;
;; Portable stream API (Linux ALSA sequencer, Windows WinMM, macOS CoreMIDI):
;;   def devs = midi.list_devices()              ;; inputs and outputs, every OS
;;   def kb = midi.open_input(midi.find_device("keystation", true))
;;   def msgs = midi.read_messages(kb, 10)       ;; wait up to 10 ms
;;   midi.write_message(out_stream, midi.note_on(0, 60, 100))
;; The ALSA client API below (open_client, create_port, ...) stays available
;; for sequencer-specific routing.
;;
;; Portable stream API (Linux ALSA sequencer, Windows WinMM, macOS CoreMIDI):
;;   def devs = midi.list_devices()              ;; inputs and outputs, every OS
;;   def kb = midi.open_input(midi.find_device("keystation", true))
;;   def msgs = midi.read_messages(kb, 10)       ;; wait up to 10 ms
;;   midi.write_message(out_stream, midi.note_on(0, 60, 100))
;; The ALSA client API below (open_client, create_port, ...) stays available
;; for sequencer-specific routing.
;;
;; Portable stream API (Linux ALSA sequencer, Windows WinMM, macOS CoreMIDI):
;;   def devs = midi.list_devices()              ;; inputs and outputs, every OS
;;   def kb = midi.open_input(midi.find_device("keystation", true))
;;   def msgs = midi.read_messages(kb, 10)       ;; wait up to 10 ms
;;   midi.write_message(out_stream, midi.note_on(0, 60, 100))
;; The ALSA client API below (open_client, create_port, ...) stays available
;; for sequencer-specific routing.
;;
;; Feature matrix against PortMidi (reference: pkg.odin-lang.org/vendor/portmidi):
;;                       Linux (ALSA seq)   Windows (WinMM)   macOS (CoreMIDI)
;; - device enumeration  list_devices       list_devices      list_devices
;; - input / output      open_input/_output on every backend
;; - virtual ports       yes                no (WinMM limit)  yes
;; - timestamps          monotonic ns at receive (PortMidi Pt_Time equivalent)
;; - sysex               in and out on every backend, chunked input re-assembled
;; - filters             read_messages(stream, ms, ["clock", ...]) (Pm_SetFilter)
;; - raw device nodes    raw_open/raw_send/raw_receive (Linux /dev/snd/midiC*D*)
;; References:
;; - core.os.sound
;; - core.os.sound.backend.midi.alsa / .winmm / .coremidi
module core.os.sound.midi(
   note_on, note_off, control_change, program_change, pitch_bend, channel_pressure, poly_pressure, sysex,
   encode, parser, parse, parse_bytes, message_type_name,
   backend_name, list_devices, find_device, open_input, open_output, open_virtual_input, open_virtual_output,
   read_messages, write_message, close_stream, raw_devices, raw_open, raw_close, raw_send, raw_receive,
   osc_valid_event, osc_normalize, osc_map_event, osc_valid_address, osc_encode_midi,
   osc_encode_ints, osc_encode_event, osc_decode, osc_send_udp
)

use core
use core.str as str
use core.os.sound.backend.midi.alsa as seq
use core.os.sound.ump as ump
use core.os.sound.backend.midi.winmm as mm_winmm
use core.os.sound.backend.midi.coremidi as mm_coremidi
use core.os.net.socket as sock

;; ---------------------------------------------------------------------------
;; Message constructors
fn _clamp7(any v) int {
   def i = int(v)
   if i < 0 { return 0 }
   if i > 127 { return 127 }
   i
}

fn _chan(any c) int { int(c) & 15 }

fn note_on(int channel, int note, int velocity=100) dict {
   "Returns a note-on message."
   {"type": "note_on", "channel": _chan(channel), "note": _clamp7(note), "velocity": _clamp7(velocity)}
}

fn note_off(int channel, int note, int velocity=0) dict {
   "Returns a note-off message."
   {"type": "note_off", "channel": _chan(channel), "note": _clamp7(note), "velocity": _clamp7(velocity)}
}

fn poly_pressure(int channel, int note, int pressure) dict {
   "Returns a polyphonic key-pressure message."
   {"type": "poly_pressure", "channel": _chan(channel), "note": _clamp7(note), "pressure": _clamp7(pressure)}
}

fn control_change(int channel, int controller, int value) dict {
   "Returns a control-change message."
   {"type": "control_change", "channel": _chan(channel), "controller": _clamp7(controller), "value": _clamp7(value)}
}

fn program_change(int channel, int program) dict {
   "Returns a program-change message."
   {"type": "program_change", "channel": _chan(channel), "program": _clamp7(program)}
}

fn channel_pressure(int channel, int pressure) dict {
   "Returns a channel-pressure(aftertouch) message."
   {"type": "channel_pressure", "channel": _chan(channel), "pressure": _clamp7(pressure)}
}

fn pitch_bend(int channel, int value) dict {
   "Returns a pitch-bend message; `value` is -8192..8191 with 0 centred."
   mut v = int(value)
   if v < -8192 { v = -8192 }
   if v > 8191 { v = 8191 }
   {"type": "pitch_bend", "channel": _chan(channel), "value": v}
}

fn sysex(any data) dict {
   "Returns a system-exclusive message. Adds the F0/F7 framing when absent."
   mut bytes = []
   def src = is_list(data) ? data : []
   mut last = -1
   if src.len == 0 || int(src.get(0, 0)) != 0xF0 {
      bytes = bytes.append(0xF0)
      last = 0xF0
   }
   mut i = 0
   while i < src.len {
      last = int(src.get(i, 0)) & 255
      bytes = bytes.append(last)
      i += 1
   }
   ;; Track the last byte directly: reading it back with `bytes.get` from
   ;; this raw-int list returned a mis-decoded value and doubled the F7.
   if last != 0xF7 { bytes = bytes.append(0xF7) }
   {"type": "sysex", "data": bytes}
}

;; ---------------------------------------------------------------------------
;; Byte codec
fn _simple_status(str kind) int {
   match kind {
      "tune_request" -> { return 0xF6 }
      "clock" -> { return 0xF8 }
      "start" -> { return 0xFA }
      "continue" -> { return 0xFB }
      "stop" -> { return 0xFC }
      "active_sensing" -> { return 0xFE }
      "reset" -> { return 0xFF }
      _ -> {}
   }
   -1
}

fn encode(dict msg) list {
   "Encodes a message dict as MIDI wire bytes(no running status)."
   def kind = to_str(msg.get("type", ""))
   def ch = _chan(msg.get("channel", 0))
   match kind {
      "note_on" -> { return [0x90 | ch, _clamp7(msg.get("note", 0)), _clamp7(msg.get("velocity", 0))] }
      "note_off" -> { return [0x80 | ch, _clamp7(msg.get("note", 0)), _clamp7(msg.get("velocity", 0))] }
      "poly_pressure" -> { return [0xA0 | ch, _clamp7(msg.get("note", 0)), _clamp7(msg.get("pressure", 0))] }
      "control_change" -> { return [0xB0 | ch, _clamp7(msg.get("controller", 0)), _clamp7(msg.get("value", 0))] }
      "program_change" -> { return [0xC0 | ch, _clamp7(msg.get("program", 0))] }
      "channel_pressure" -> { return [0xD0 | ch, _clamp7(msg.get("pressure", 0))] }
      "pitch_bend" -> {
         def raw = int(msg.get("value", 0)) + 8192
         return [0xE0 | ch, raw & 127, (raw >> 7) & 127]
      }
      "song_position" -> {
         def beats = int(msg.get("value", 0))
         return [0xF2, beats & 127, (beats >> 7) & 127]
      }
      "song_select" -> { return [0xF3, _clamp7(msg.get("value", 0))] }
      "mtc_quarter" -> { return [0xF1, _clamp7(msg.get("value", 0))] }
      "sysex" -> {
         def framed = sysex(msg.get("data", []))
         return framed.get("data", [])
      }
      _ -> {}
   }
   def st = _simple_status(kind)
   if st >= 0 { return [st] }
   []
}

fn _data_len(int status) int {
   "Number of data bytes that follow a status byte."
   def hi = status & 0xF0
   if hi == 0xC0 || hi == 0xD0 { return 1 }
   if hi >= 0x80 && hi <= 0xE0 { return 2 }
   if status == 0xF1 || status == 0xF3 { return 1 }
   if status == 0xF2 { return 2 }
   0
}

fn message_type_name(int status) str {
   "Returns the message type name for a status byte."
   def hi = status & 0xF0
   match hi {
      0x80 -> { return "note_off" }
      0x90 -> { return "note_on" }
      0xA0 -> { return "poly_pressure" }
      0xB0 -> { return "control_change" }
      0xC0 -> { return "program_change" }
      0xD0 -> { return "channel_pressure" }
      0xE0 -> { return "pitch_bend" }
      _ -> {}
   }
   match status {
      0xF0 -> { return "sysex" }
      0xF1 -> { return "mtc_quarter" }
      0xF2 -> { return "song_position" }
      0xF3 -> { return "song_select" }
      0xF6 -> { return "tune_request" }
      0xF8 -> { return "clock" }
      0xFA -> { return "start" }
      0xFB -> { return "continue" }
      0xFC -> { return "stop" }
      0xFE -> { return "active_sensing" }
      0xFF -> { return "reset" }
      _ -> {}
   }
   "unknown"
}

fn _decode(int status, int d1, int d2) dict {
   def kind = message_type_name(status)
   def ch = status & 15
   match kind {
      "note_on" -> { return {"type": "note_on", "channel": ch, "note": d1, "velocity": d2} }
      "note_off" -> { return {"type": "note_off", "channel": ch, "note": d1, "velocity": d2} }
      "poly_pressure" -> { return {"type": "poly_pressure", "channel": ch, "note": d1, "pressure": d2} }
      "control_change" -> { return {"type": "control_change", "channel": ch, "controller": d1, "value": d2} }
      "program_change" -> { return {"type": "program_change", "channel": ch, "program": d1} }
      "channel_pressure" -> { return {"type": "channel_pressure", "channel": ch, "pressure": d1} }
      "pitch_bend" -> { return {"type": "pitch_bend", "channel": ch, "value": (d1 | (d2 << 7)) - 8192} }
      "song_position" -> { return {"type": "song_position", "value": d1 | (d2 << 7)} }
      "song_select" -> { return {"type": "song_select", "value": d1} }
      "mtc_quarter" -> { return {"type": "mtc_quarter", "value": d1} }
      _ -> {}
   }
   {"type": kind}
}

fn parser() dict {
   "Returns a fresh streaming parser state for `parse`."
   {"running": 0, "need": 0, "data": [], "sysex": [], "in_sysex": false}
}

fn parse(dict state, any bytes) list {
   "Feeds wire bytes to a parser state and returns the completed messages.
   Handles running status, real-time bytes interleaved anywhere(including
   inside sysex), and sysex split across calls."
   mut out = []
   if !is_list(bytes) { return out }
   mut i = 0
   while i < bytes.len {
      def b = int(bytes.get(i, 0)) & 255
      i += 1
      if b >= 0xF8 {
         ;; Real-time bytes never disturb running status or a pending sysex.
         if b != 0xF9 && b != 0xFD { out = out.append({"type": message_type_name(b)}) }
         continue
      }
      if bool(state.get("in_sysex", false)) {
         if b == 0xF7 {
            state["sysex"] = state.get("sysex", []).append(0xF7)
            out = out.append({"type": "sysex", "data": state.get("sysex", [])})
            state["sysex"] = []
            state["in_sysex"] = false
            continue
         }
         if b < 0x80 {
            state["sysex"] = state.get("sysex", []).append(b)
            continue
         }
         ;; Any other status byte terminates an unfinished sysex; keep the
         ;; bytes as a framed message so data is never silently lost.
         state["sysex"] = state.get("sysex", []).append(0xF7)
         out = out.append({"type": "sysex", "data": state.get("sysex", []), "truncated": true})
         state["sysex"] = []
         state["in_sysex"] = false
      }
      if b == 0xF0 {
         state["in_sysex"] = true
         state["sysex"] = [0xF0]
         state["running"] = 0
         continue
      }
      if b >= 0x80 {
         state["data"] = []
         if b >= 0xF0 {
            ;; System common clears running status.
            state["running"] = 0
            def n = _data_len(b)
            if n == 0 {
               if b != 0xF7 && b != 0xF4 && b != 0xF5 { out = out.append({"type": message_type_name(b)}) }
               state["need"] = 0
               state["pending"] = 0
            } else {
               state["need"] = n
               state["pending"] = b
            }
         } else {
            state["running"] = b
            state["pending"] = b
            state["need"] = _data_len(b)
         }
         continue
      }
      ;; Data byte.
      mut status = int(state.get("pending", 0))
      if status == 0 {
         status = int(state.get("running", 0))
         if status == 0 { continue }
         state["pending"] = status
         state["need"] = _data_len(status)
      }
      mut data = state.get("data", [])
      data = data.append(b)
      state["data"] = data
      if data.len >= int(state.get("need", 0)) {
         out = out.append(_decode(status, int(data.get(0, 0)), int(data.get(1, 0))))
         state["data"] = []
         ;; Channel messages keep running status; system common does not.
         state["pending"] = 0
         if status >= 0xF0 { state["running"] = 0 }
      }
   }
   out
}

fn parse_bytes(any bytes) list {
   "Parses a complete byte list into messages."
   parse(parser(), bytes)
}

fn _filtered(any filter, str kind) bool {
   if !is_list(filter) { return false }
   mut i = 0
   while i < filter.len {
      if to_str(filter.get(i, "")) == kind { return true }
      i += 1
   }
   false
}

;; ---------------------------------------------------------------------------
;; Portable stream API
;; One shared sequencer client per process on Linux; every stream is a port.
;; Untyped dict globals: `mut any x = dict(8)` currently never holds the
;; dict (see etc/docs/learn/quirks.md, open representation defects), and an int-initialised slot
;; mis-types a later dict, so both start as real dicts.
mut _alsa = dict(4)
mut _alsa_pending = dict(8)

fn backend_name() str {
   "Returns the MIDI backend for this OS: alsa, winmm, coremidi, or none."
   #linux { return "alsa" } #endif
   #windows { return "winmm" } #endif
   #macos { return "coremidi" } #endif
   "none"
}

fn _alsa_client() any {
   if !bool(_alsa.get("open", false)) {
      def c = seq.open_client("Nytrix")
      if is_dict(c) { _alsa = c }
   }
   bool(_alsa.get("open", false)) ? _alsa : 0
}

fn list_devices() list {
   "Lists MIDI devices on every OS as dicts {id, name, input, output,
   backend}. `input` devices can be opened with `open_input` (keyboards,
   controllers) ; `output` devices with `open_output` (synths, interfaces)."
   def b = backend_name()
   if b == "winmm" { return mm_winmm.devices() }
   if b == "coremidi" { return mm_coremidi.devices() }
   if b != "alsa" { return [] }
   def cl = _alsa_client()
   def own = seq.client_id(cl)
   def raw = seq.devices(cl)
   mut out = []
   mut i = 0
   while i < raw.len {
      def any d = raw.get(i, {})
      def c = int(d.get("client", -1))
      ;; Skip the kernel System client (timer/announce) and our own ports.
      if c != 0 && c != own && (bool(d.get("input", false)) || bool(d.get("output", false))) {
         out = out.append({
               "id": "alsa:" + to_str(c) + ":" + to_str(d.get("port", 0)),
               "name": to_str(d.get("client_name", "")) + ": " + to_str(d.get("name", "")),
               "input": bool(d.get("input", false)),
               "output": bool(d.get("output", false)),
               "backend": "alsa",
               "client": c,
               "port": int(d.get("port", 0))
            })
      }
      i += 1
   }
   out+seq.ump_devices()
}

fn find_device(str query, bool input=true) any {
   "Returns the first device whose id or name contains `query` (case
   insensitive) and supports the direction, or 0."
   def q = str.lower(query)
   def devs = list_devices()
   mut i = 0
   while i < devs.len {
      def any d = devs.get(i, 0)
      if !is_dict(d) {
         i += 1
         continue
      }
      def dir_ok = input ? bool(d.get("input", false)) : bool(d.get("output", false))
      if dir_ok && (q.len == 0 || str.str_contains(str.lower(to_str(d.get("name", ""))), q) || str.lower(to_str(d.get("id", ""))) == q) { return d }
      i += 1
   }
   0
}

fn _resolve(any dev, bool input) any {
   if is_dict(dev) { return dev }
   if is_str(dev) { return find_device(dev, input) }
   0
}

fn _stream(str backend, str kind, any dev, any handle) dict {
   return {"backend": backend, "kind": kind, "device": is_dict(dev) ? dev.get("id", "") : "", "name": is_dict(dev) ? dev.get("name", "") : "", "handle": handle, "parser": parser(), "open": true}
}

fn open_input(any dev) any {
   "Opens an input device(dict from list_devices, or an id/name query).
   Returns a stream or 0."
   def d = _resolve(dev, true)
   if !is_dict(d) { return 0 }
   def b = to_str(d.get("backend", ""))
   if b == "winmm" {
      def h = mm_winmm.open_input(int(d.get("index", 0)))
      return is_dict(h) ? _stream(b, "in", d, h) : 0
   }
   if b == "coremidi" {
      def h = mm_coremidi.open_input(int(d.get("index", 0)))
      return is_dict(h) ? _stream(b, "in", d, h) : 0
   }
   if b=="alsa-ump" {
      def h=seq.ump_open(d.get("path",""),seq.PORT_INPUT)
      return is_dict(h) ? _stream(b,"in",d,h) : 0
   }
   if b != "alsa" { return 0 }
   def cl = _alsa_client()
   def port = seq.create_port(cl, "in " + to_str(d.get("name", "")), seq.PORT_INPUT)
   if port < 0 { return 0 }
   if !seq.connect_input(cl, port, int(d.get("client", 0)), int(d.get("port", 0))) {
      seq.delete_port(cl, port)
      return 0
   }
   _stream(b, "in", d, {"port": port, "client": int(d.get("client", 0)), "src_port": int(d.get("port", 0))})
}

fn open_output(any dev) any {
   "Opens an output device. Returns a stream or 0."
   def d = _resolve(dev, false)
   if !is_dict(d) { return 0 }
   def b = to_str(d.get("backend", ""))
   if b == "winmm" {
      def h = mm_winmm.open_output(int(d.get("index", 0)))
      return is_dict(h) ? _stream(b, "out", d, h) : 0
   }
   if b == "coremidi" {
      def h = mm_coremidi.open_output(int(d.get("index", 0)))
      return is_dict(h) ? _stream(b, "out", d, h) : 0
   }
   if b=="alsa-ump" {
      def h=seq.ump_open(d.get("path",""),seq.PORT_OUTPUT)
      return is_dict(h) ? _stream(b,"out",d,h) : 0
   }
   if b != "alsa" { return 0 }
   def cl = _alsa_client()
   def port = seq.create_port(cl, "out " + to_str(d.get("name", "")), seq.PORT_OUTPUT)
   if port < 0 { return 0 }
   if !seq.connect_output(cl, port, int(d.get("client", 0)), int(d.get("port", 0))) {
      seq.delete_port(cl, port)
      return 0
   }
   _stream(b, "out", d, {"port": port, "client": int(d.get("client", 0)), "dst_port": int(d.get("port", 0))})
}

fn open_virtual_input(str name) any {
   "Creates an input other programs can send to(ALSA port, CoreMIDI
   destination). WinMM has no virtual ports and returns 0."
   def b = backend_name()
   if b == "coremidi" {
      def h = mm_coremidi.open_virtual_input(name)
      return is_dict(h) ? _stream(b, "in", {"id": "virtual:" + name, "name": name}, h) : 0
   }
   if b != "alsa" { return 0 }
   def port = seq.create_port(_alsa_client(), name, seq.PORT_INPUT)
   port < 0 ? 0 : _stream(b, "in", {"id": "virtual:" + name, "name": name}, {"port": port, "virtual": true})
}

fn open_virtual_output(str name) any {
   "Creates an output other programs can connect to and receive from."
   def b = backend_name()
   if b == "coremidi" {
      def h = mm_coremidi.open_virtual_output(name)
      return is_dict(h) ? _stream(b, "out", {"id": "virtual:" + name, "name": name}, h) : 0
   }
   if b != "alsa" { return 0 }
   def port = seq.create_port(_alsa_client(), name, seq.PORT_OUTPUT)
   port < 0 ? 0 : _stream(b, "out", {"id": "virtual:" + name, "name": name}, {"port": port, "virtual": true})
}

fn _stamp(list msgs, str device) list {
   def now = __monotonic_ns_raw()
   mut i = 0
   while i < msgs.len {
      def any m = msgs.get(i, 0)
      if is_dict(m) {
         if int(m.get("time_ns", 0)) == 0 { m["time_ns"] = now }
         m["device"] = device
      }
      i += 1
   }
   msgs
}

fn read_messages(any stream, int timeout_ms=0, any filter=0) list {
   "Returns the messages received on an input stream, waiting up to
   `timeout_ms` (0 polls, negative waits). `filter` drops listed types."
   if !is_dict(stream) || !bool(stream.get("open", false)) || to_str(stream.get("kind", "")) != "in" { return [] }
   def b = to_str(stream.get("backend", ""))
   def dev = to_str(stream.get("device", ""))
   if b == "winmm" || b == "coremidi" {
      def chunks = b == "winmm" ? mm_winmm.read_bytes(stream.get("handle", 0), timeout_ms) : mm_coremidi.read_bytes(stream.get("handle", 0), timeout_ms)
      mut out = []
      mut i = 0
      while i < chunks.len {
         def msgs = parse(stream.get("parser", parser()), chunks.get(i, []))
         mut k = 0
         while k < msgs.len {
            def any m = msgs.get(k, 0)
            if is_dict(m) && !_filtered(filter, to_str(m.get("type", ""))) { out = out.append(m) }
            k += 1
         }
         i += 1
      }
      return _stamp(out, dev)
   }
   if b=="alsa-ump" {
      def incoming=seq.ump_receive(stream["handle"],timeout_ms)
      if _filtered(filter,"midi2") { return [] }
      mut out=[]
      for msg in incoming {
         mut bool drop=false
         for decoded in ump.decode(msg.get("words",[])) {
            if _filtered(filter,to_str(decoded.get("type",""))) { drop=true }
         }
         if !drop { out=out.append(msg) }
      }
      return _stamp(out,dev)
   }
   if b != "alsa" { return [] }
   ;; The shared client's fd carries every port: sort events into per-port
   ;; queues so several open inputs never steal each other's messages.
   def port = int(stream.get("handle", {}).get("port", -1))
   def key = to_str(port)
   if _alsa_pending.get(key, []).len == 0 {
      ;; The fd is shared by all input ports. Decode before applying any
      ;; stream-local filter so another stream's events are never discarded.
      def got = seq.receive(_alsa_client(), timeout_ms)
      mut i = 0
      while i < got.len {
         def any ev = got.get(i, 0)
         if is_dict(ev) {
            def pk = to_str(ev.get("port", -1))
            _alsa_pending[pk] = _alsa_pending.get(pk, []).append(ev)
         }
         i += 1
      }
   }
   def mine = _alsa_pending.get(key, [])
   _alsa_pending = _alsa_pending.delete(key)
   mut out = []
   for ev in mine {
      if is_dict(ev) && !_filtered(filter, to_str(ev.get("type", ""))) { out = out.append(ev) }
   }
   _stamp(out, dev)
}

fn write_message(any stream, dict msg) bool {
   "Sends one message on an output stream."
   if !is_dict(stream) || !bool(stream.get("open", false)) || to_str(stream.get("kind", "")) != "out" { return false }
   def b = to_str(stream.get("backend", ""))
   if b == "winmm" { return mm_winmm.write_bytes(stream.get("handle", 0), encode(msg)) }
   if b == "coremidi" { return mm_coremidi.write_bytes(stream.get("handle", 0), encode(msg)) }
   if b=="alsa-ump" {
      def dict handle=stream["handle"]
      if msg.get("type","")=="midi2" {
         def words=msg.get("words",[])
         return is_list(words) && seq.ump_write(handle,words)
      }
      def list packets=ump.legacy(encode(msg))
      for packet in packets { if !seq.ump_write(handle,packet) { return false } }
      return packets.len>0
   }
   if msg.get("type","")=="midi2" { return false }
   if b != "alsa" { return false }
   seq.send(_alsa_client(), int(stream.get("handle", {}).get("port", -1)), msg)
}

fn close_stream(any stream) bool {
   "Closes a stream opened with open_input/open_output/open_virtual_*."
   if !is_dict(stream) || !bool(stream.get("open", false)) { return false }
   def b = to_str(stream.get("backend", ""))
   stream["open"] = false
   if b == "winmm" { return mm_winmm.close(stream.get("handle", 0)) }
   if b == "coremidi" { return mm_coremidi.close(stream.get("handle", 0)) }
   if b=="alsa-ump" { return seq.raw_close(stream["handle"]) }
   if b != "alsa" { return false }
   def h = stream.get("handle", {})
   def port = int(h.get("port", -1))
   def cl = _alsa_client()
   if !bool(h.get("virtual", false)) {
      if to_str(stream.get("kind", "")) == "in" {
         seq.disconnect_input(cl, port, int(h.get("client", 0)), int(h.get("src_port", 0)))
      } else {
         seq.disconnect_output(cl, port, int(h.get("client", 0)), int(h.get("dst_port", 0)))
      }
   }
   _alsa_pending = _alsa_pending.delete(to_str(port))
   seq.delete_port(cl, port)
}

;; ---------------------------------------------------------------------------
;; Raw MIDI device nodes (Linux): wire bytes through the codec.
fn raw_devices() list {
   "Lists raw MIDI device nodes(/dev/snd/midiC*D*) on Linux."
   seq.raw_devices()
}

fn raw_open(str path) any {
   "Opens a raw MIDI node for reading and writing. Returns a handle or 0."
   def h = seq.raw_open(path)
   if !is_dict(h) { return 0 }
   h["parser"] = parser()
   h
}

fn raw_close(any handle) bool {
   "Closes a raw MIDI handle."
   seq.raw_close(handle)
}

fn raw_send(any handle, dict msg) bool {
   "Encodes and writes one message to a raw MIDI handle."
   seq.raw_write_bytes(handle, encode(msg))
}

fn raw_receive(any handle, int timeout_ms=0) list {
   "Reads and parses pending messages from a raw MIDI handle."
   if !is_dict(handle) { return [] }
   def chunks = seq.raw_read_bytes(handle, timeout_ms)
   mut out = []
   mut i = 0
   while i < chunks.len {
      def msgs = parse(handle.get("parser", parser()), chunks.get(i, []))
      mut k = 0
      while k < msgs.len {
         def any m = msgs.get(k, 0)
         if is_dict(m) { out = out.append(m) }
         k += 1
      }
      i += 1
   }
   _stamp(out, to_str(handle.get("path", "")))
}

;; ---------------------------------------------------------------------------
;; OSC 1.0 single-message subset for native MIDI1 short events.
;; Inspiration: https://github.com/mmalex/midi2osc (the /notes ,m wire
;; convention). This implementation uses Nytrix's own MIDI and UDP APIs.
;; Encoding, decoding and mapping never open a socket or MIDI device.

fn _osc_between(any value,int lo,int hi) bool {
   is_int(value) && int(value)>=lo && int(value)<=hi
}

fn _osc_seven(dict event,str field) bool { _osc_between(event.get(field),0,127) }

fn _osc_channel_kind(str kind) bool {
   kind=="note_on" || kind=="note_off" || kind=="poly_pressure" ||
   kind=="control_change" || kind=="program_change" ||
   kind=="channel_pressure" || kind=="pitch_bend"
}

fn osc_valid_event(any event) bool {
   "Strict native MIDI1 short-message validation; never silently clamp bad input."
   if !is_dict(event) || !is_str(event.get("type")) { return false }
   def str kind=event.get("type","")
   if _osc_channel_kind(kind) && !_osc_between(event.get("channel"),0,15) { return false }
   if kind=="note_on" || kind=="note_off" { return _osc_seven(event,"note") && _osc_seven(event,"velocity") }
   if kind=="poly_pressure" { return _osc_seven(event,"note") && _osc_seven(event,"pressure") }
   if kind=="control_change" { return _osc_seven(event,"controller") && _osc_seven(event,"value") }
   if kind=="program_change" { return _osc_seven(event,"program") }
   if kind=="channel_pressure" { return _osc_seven(event,"pressure") }
   if kind=="pitch_bend" { return _osc_between(event.get("value"),-8192,8191) }
   if kind=="song_position" { return _osc_between(event.get("value"),0,16383) }
   if kind=="song_select" || kind=="mtc_quarter" { return _osc_seven(event,"value") }
   return kind=="tune_request" || kind=="clock" || kind=="start" ||
      kind=="continue" || kind=="stop" || kind=="active_sensing" || kind=="reset"
}

fn osc_normalize(any event) any {
   "Independent canonical MIDI dictionary; zero-velocity note-on is note-off."
   if !osc_valid_event(event) { return {} }
   def str kind=event.get("type","")
   def int ch=int(event.get("channel",0))
   if kind=="note_on" {
      def int note=int(event["note"]),velocity=int(event["velocity"])
      if velocity==0 { return note_off(ch,note,0) }
      return note_on(ch,note,velocity)
   }
   if kind=="note_off" { return note_off(ch,int(event["note"]),int(event["velocity"])) }
   if kind=="poly_pressure" { return poly_pressure(ch,int(event["note"]),int(event["pressure"])) }
   if kind=="control_change" { return control_change(ch,int(event["controller"]),int(event["value"])) }
   if kind=="program_change" { return program_change(ch,int(event["program"])) }
   if kind=="channel_pressure" { return channel_pressure(ch,int(event["pressure"])) }
   if kind=="pitch_bend" { return pitch_bend(ch,int(event["value"])) }
   if kind=="song_position" || kind=="song_select" || kind=="mtc_quarter" {
      return {"type":kind,"value":int(event["value"])}
   }
   return {"type":kind}
}

fn osc_map_event(any event,dict config={}) any {
   "Pure filter/remap. channel=-1 means all; output_channel=-1 preserves channel.
   cc_from and cc_to must both be -1 (off), or both valid CC numbers.
   Empty kind means all. No event is forwarded automatically."
   def input=config.get("channel",-1)
   def output=config.get("output_channel",-1)
   def from=config.get("cc_from",-1)
   def to=config.get("cc_to",-1)
   def kind=config.get("kind","")
   if !_osc_between(input,-1,15) || !_osc_between(output,-1,15) ||
      !_osc_between(from,-1,127) || !_osc_between(to,-1,127) ||
      ((from==-1)!=(to==-1)) || !is_str(kind) { return {} }
   def dict out=osc_normalize(event)
   if out.len==0 || (kind!="" && out.get("type")!=kind) { return {} }
   if input>=0 && (!out.contains("channel") || int(out.get("channel",-1))!=int(input)) { return {} }
   if output>=0 && out.contains("channel") { out["channel"]=int(output) }
   if from>=0 && out.get("type")=="control_change" && int(out["controller"])==int(from) {
      out["controller"]=int(to)
   }
   return out
}

fn osc_valid_address(str address) bool {
   ;; Exact, bounded ASCII paths. No wildcard patterns, control characters,
   ;; embedded NUL or empty segments. Not a general OSC pattern matcher.
   if address.len<2 || address.len>128 || load8(address,0)!=47 { return false }
   mut int previous=47
   for i in range(1,address.len) {
      def int c=load8(address,i)
      if c==47 {
         if previous==47 { return false }
      } elif !((c>=48 && c<=57) || (c>=65 && c<=90) ||
         (c>=97 && c<=122) || c==45 || c==46 || c==95) { return false }
      previous=c
   }
   previous!=47
}

@inline
fn _osc_padded(int n) int { (n+4)&~3 }

fn _osc_copy(ptr p,int off,str text) {
   for i in range(text.len) { store8(p,load8(text,i),off+i) }
}

fn _osc_put_i32(ptr p,int off,int value) {
   for i in range(4) { store8(p,(value>>(24-i*8))&255,off+i) }
}

fn _osc_get_i32(str data,int off) int {
   mut int value=0
   for i in range(4) { value=(value<<8)|(load8(data,off+i)&255) }
   value>=2147483648 ? value-4294967296 : value
}

fn osc_encode_midi(any event,str address="/notes",int port=0) str {
   "OSC ,m: port ID followed by MIDI status and two data bytes."
   if !osc_valid_address(address) || port<0 || port>255 { return "" }
   def dict message=osc_normalize(event)
   if message.len==0 { return "" }
   def list raw=encode(message)
   if raw.len<1 || raw.len>3 { return "" }
   def int a=_osc_padded(address.len),n=a+8
   def ptr p=bytes_new_raw(n+1)
   if !p { return "" }
   memset(p,0,n+1)
   _osc_copy(p,0,address)
   store8(p,44,a) store8(p,109,a+1)
   store8(p,port,a+4)
   for i in range(raw.len) { store8(p,int(raw.get(i,0)),a+5+i) }
   return init_str(p,n)
}

fn osc_encode_ints(str address,list values) str {
   "OSC signed big-endian int32 arguments, at most eight."
   if !osc_valid_address(address) || values.len>8 { return "" }
   for value in values { if !_osc_between(value,-2147483648,2147483647) { return "" } }
   def int a=_osc_padded(address.len),tags=_osc_padded(values.len+1),n=a+tags+values.len*4
   def ptr p=bytes_new_raw(n+1)
   if !p { return "" }
   memset(p,0,n+1)
   _osc_copy(p,0,address)
   store8(p,44,a)
   for i in range(values.len) {
      store8(p,105,a+1+i)
      _osc_put_i32(p,a+tags+4*i,int(values.get(i,0)))
   }
   return init_str(p,n)
}

fn osc_encode_event(any event,str prefix="/midi") str {
   "Semantic OSC paths: /midi/<native type>, zero-based channel first,
   then note/controller and value; pitch bend is signed, not unsigned."
   if !osc_valid_address(prefix) { return "" }
   def dict ev=osc_normalize(event)
   if ev.len==0 { return "" }
   def str kind=ev["type"]
   def int ch=int(ev.get("channel",0))
   def str address=prefix+"/"+kind
   if kind=="note_on" || kind=="note_off" { return osc_encode_ints(address,[ch,int(ev["note"]),int(ev["velocity"])]) }
   if kind=="poly_pressure" { return osc_encode_ints(address,[ch,int(ev["note"]),int(ev["pressure"])]) }
   if kind=="control_change" { return osc_encode_ints(address,[ch,int(ev["controller"]),int(ev["value"])]) }
   if kind=="program_change" { return osc_encode_ints(address,[ch,int(ev["program"])]) }
   if kind=="channel_pressure" { return osc_encode_ints(address,[ch,int(ev["pressure"])]) }
   if kind=="pitch_bend" { return osc_encode_ints(address,[ch,int(ev["value"])]) }
   if ev.contains("value") { return osc_encode_ints(address,[int(ev["value"])]) }
   return osc_encode_ints(address,[])
}

fn _osc_error(str message) any { {"ok":false,"error":message} }

fn _osc_string_end(str data,int start,int maximum) int {
   mut int i=start
   while i<data.len && i-start<=maximum {
      if load8(data,i)==0 { return i }
      i+=1
   }
   -1
}

fn _osc_zero_padding(str data,int end,int next) bool {
   if next>data.len { return false }
   for i in range(end,next) { if load8(data,i)!=0 { return false } }
   true
}

fn _osc_short_length(int status) int {
   if status>=128 && status<=239 {
      def int hi=status&240
      return hi==192 || hi==208 ? 2 : 3
   }
   if status==241 || status==243 { return 2 }
   if status==242 { return 3 }
   if status==246 || status==248 || status==250 || status==251 ||
      status==252 || status==254 || status==255 { return 1 }
   0
}

fn osc_decode(str data) any {
   "Decode one exact OSC message: ,m or zero to eight i arguments.
   No bundles, mixed tags, SysEx or MIDI2. Reject trailing bytes and bad padding."
   if data.len<8 || data.len>256 || (data.len&3)!=0 { return _osc_error("Invalid OSC packet length") }
   def int end=_osc_string_end(data,0,128)
   if end<0 { return _osc_error("Invalid OSC address") }
   def str address=slice(data,0,end)
   def int a=_osc_padded(end)
   if !osc_valid_address(address) || !_osc_zero_padding(data,end,a) || a>=data.len { return _osc_error("Invalid OSC address or padding") }
   def int t=_osc_string_end(data,a,9)
   if t<=a || load8(data,a)!=44 { return _osc_error("Invalid OSC type tag") }
   def int b=a+_osc_padded(t-a)
   if !_osc_zero_padding(data,t,b) { return _osc_error("Invalid OSC tag padding") }
   def str tags=slice(data,a,t)
   if tags==",m" {
      if data.len!=b+4 { return _osc_error("Invalid OSC MIDI payload length") }
      def int port=load8(data,b),status=load8(data,b+1),d1=load8(data,b+2),d2=load8(data,b+3)
      def int n=_osc_short_length(status)
      if n==0 || d1>127 || d2>127 || (n<3 && d2!=0) || (n<2 && d1!=0) {
         return _osc_error("Invalid MIDI short message")
      }
      mut list raw=[status]
      if n>=2 { raw=raw.append(d1) }
      if n>=3 { raw=raw.append(d2) }
      def list messages=parse_bytes(raw)
      if messages.len!=1 { return _osc_error("Invalid MIDI message") }
      def dict ev=osc_normalize(messages.get(0,{}))
      if ev.len==0 { return _osc_error("Unsupported MIDI message") }
      return {"ok":true,"address":address,"tags":tags,"port":port,"event":ev,"values":[port,status,d1,d2]}
   }
   def int count=t-a-1
   if count>8 || data.len!=b+count*4 { return _osc_error("Invalid OSC argument length") }
   mut list values=[]
   for i in range(count) {
      if load8(data,a+1+i)!=105 { return _osc_error("Unsupported OSC type tag") }
      values=values.append(_osc_get_i32(data,b+i*4))
   }
   return {"ok":true,"address":address,"tags":tags,"values":values}
}

fn osc_send_udp(str packet,str ip,int port,bool enabled=false) any {
   "Explicit one-shot output. Disabled by default; no DNS or device scan.
   Only literal unicast IPv4 destinations, validated OSC packets. No socket
   survives the call, and a successful send means queued locally, not delivered."
   if !enabled { return {"ok":false,"attempted":false,"error":"OSC output disabled"} }
   if ip.len<7 || ip.len>15 || port<1 || port>65535 { return {"ok":false,"attempted":false,"error":"Invalid IPv4 destination"} }
   def int parsed=sock.ipv4_parse(ip)
   if parsed==0 || sock.ipv4_format(parsed)!=ip || (parsed&255)==0 || (parsed&255)>=224 {
      return {"ok":false,"attempted":false,"error":"Use a literal unicast IPv4 address"}
   }
   def dict checked=osc_decode(packet)
   if !checked.get("ok",false) { return {"ok":false,"attempted":false,"error":"Invalid OSC packet"} }
   def int fd=sock.udp_socket()
   if fd<0 { return {"ok":false,"attempted":true,"error":"Could not open UDP socket"} }
   mut int sent= -1
   if sock.socket_set_nonblocking(fd,true)>=0 { sent=sock.udp_sendto(fd,ip,port,packet) }
   _=sock.close_socket(fd)
   if sent!=packet.len { return {"ok":false,"attempted":true,"error":"UDP send failed"} }
   return {"ok":true,"attempted":true,"bytes":sent}
}
