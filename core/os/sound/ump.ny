;; Universal MIDI Packet framing. Words use the native byte order at the
;; ALSA RawMIDI and CLAP boundaries.
module core.os.sound.ump(word_count,valid,write_words,legacy,decode,configure_alsa_framing,receive_alsa_framed)
use core
use core.mem

fn word_count(int header_word) int {
   def int format=(header_word>>28)&15
   ;; The packet format nibble fixes packet width, including reserved types.
   if format<=2 || format==6 || format==7 { return 1 }
   if format<=4 || format<=10 && format>=8 { return 2 }
   if format==11 || format==12 { return 3 }
   4
}

fn valid(any words) bool {
   if !is_list(words) || words.len<1 || words.len>4 { return false }
   for item in words {
      if !is_int(item) || item<0 || item>0xffffffff { return false }
   }
   words.len==word_count(int(words[0]))
}

fn write_words(ptr destination,list words) {
   for i in range(words.len) { store32(destination,int(words[i]),4*i) }
}

fn _channel_message(int status,int d1,int d2) dict {
   def int hi=status&0xf0
   def int ch=status&15
   if hi==0x80 { return {"type":"note_off","channel":ch,"note":d1&127,"velocity":d2&127} }
   if hi==0x90 { return {"type":"note_on","channel":ch,"note":d1&127,"velocity":d2&127} }
   if hi==0xA0 { return {"type":"poly_pressure","channel":ch,"note":d1&127,"pressure":d2&127} }
   if hi==0xB0 { return {"type":"control_change","channel":ch,"controller":d1&127,"value":d2&127} }
   if hi==0xC0 { return {"type":"program_change","channel":ch,"program":d1&127} }
   if hi==0xD0 { return {"type":"channel_pressure","channel":ch,"pressure":d1&127} }
   if hi==0xE0 { return {"type":"pitch_bend","channel":ch,"value":((d2&127)<<7|d1&127)-8192} }
   {"type":"unknown"}
}

fn _realtime_name(int status) str {
   if status==0xF6 { return "tune_request" }
   if status==0xF8 { return "clock" }
   if status==0xFA { return "start" }
   if status==0xFB { return "continue" }
   if status==0xFC { return "stop" }
   if status==0xFE { return "active_sensing" }
   if status==0xFF { return "reset" }
   "unknown"
}

fn decode(any words) list {
   "Decodes one Universal MIDI Packet into message dicts (MIDI 1.0 and 2.0 channel voice, realtime)."
   mut list out=[]
   if !valid(words) { return out }
   def int header=int(words[0])
   def int format=(header>>28)&15
   if format==1 {
      def int status=(header>>16)&255
      if status==0xF6 || status>=0xF8 { out=out.append({"type":_realtime_name(status)}) }
      elif status==0xF1 { out=out.append({"type":"mtc_quarter","value":(header>>8)&127}) }
      elif status==0xF2 { out=out.append({"type":"song_position","value":((header&127)<<7)|((header>>8)&127)}) }
      elif status==0xF3 { out=out.append({"type":"song_select","value":(header>>8)&127}) }
      elif status>=0x80 && status<=0xEF {
         out=out.append(_channel_message(status,(header>>8)&127,header&127))
      }
      return out
   }
   if format==2 {
      def int status=(header>>16)&255
      if status>=0x80 && status<=0xEF {
         out=out.append(_channel_message(status,(header>>8)&127,header&127))
      }
      return out
   }
   if format==4 {
      def int w1=int(words[1])
      def int kind=(header>>20)&15
      def int channel=(header>>16)&15
      def int d1=(header>>8)&255
      if kind==8 || kind==9 {
         def int velocity=(w1>>16)&65535
         def int value=velocity>>9
         def str t=kind==9 && value>0 ? "note_on" : "note_off"
         out=out.append({"type":t,"channel":channel,"note":d1&127,"velocity":value})
      } elif kind==0xA {
         out=out.append({"type":"poly_pressure","channel":channel,"note":d1&127,"pressure":(w1>>25)&127})
      } elif kind==0xB {
         out=out.append({"type":"control_change","channel":channel,"controller":d1&127,"value":(w1>>25)&127})
      } elif kind==0xC {
         out=out.append({"type":"program_change","channel":channel,"program":(w1>>24)&127})
      } elif kind==0xD {
         out=out.append({"type":"channel_pressure","channel":channel,"pressure":(w1>>25)&127})
      } elif kind==0xE {
         out=out.append({"type":"pitch_bend","channel":channel,"value":(w1>>18)-8192})
      } elif kind==0x6 {
         out=out.append({"type":"per_note_pitch_bend","channel":channel,"note":d1&127,"value":(w1>>18)-8192})
      }
      return out
   }
   if format==3 {
      def int phase=(header>>20)&15
      def int count=(header>>16)&15
      if count>=0 && count<=6 && phase==0 {
         mut list data=[0xF0]
         def int second=int(words[1])
         mut int i=0
         while i<count {
            def int b=i==0 ? (header>>8)&127 : i==1 ? header&127 : i==2 ? (second>>24)&127 : i==3 ? (second>>16)&127 : i==4 ? (second>>8)&127 : second&127
            data=data.append(b)
            i+=1
         }
         data=data.append(0xF7)
         out=out.append({"type":"sysex","data":data})
      }
      return out
   }
   out
}

fn legacy(list bytes) list {
   "Converts one legacy MIDI message into group-zero UMP packets."
   if bytes.len==0 { return [] }
   def int status=int(bytes[0])
   if status>=128 && status!=240 && bytes.len<=3 {
      def int a=int(bytes.get(1,0))
      def int b=int(bytes.get(2,0))
      def int format=status<240 ? 0x20000000 : 0x10000000
      return [[format|(status<<16)|(a<<8)|b]]
   }
   if status!=240 || bytes.len<2 || int(bytes[bytes.len-1])!=247 { return [] }
   def int end=bytes.len-1
   mut int at=1
   mut list packets=[]
   while at<end || packets.len==0 {
      def int count=min(6,end-at)
      def bool last=at+count==end
      def int phase=at==1 ? (last ? 0 : 1) : (last ? 3 : 2)
      mut int first=0x30000000|(phase<<20)|(count<<16)
      mut int second=0
      for i in range(count) {
         def int b=int(bytes[at+i])&127
         if i<2 { first=first|(b<<(8*(1-i))) }
         else { second=second|(b<<(8*(5-i))) }
      }
      packets=packets.append([first,second])
      at+=count
   }
   packets
}

;; Timestamped ALSA RawMIDI UMP input.  The 32-byte framing records carry
;; CLOCK_MONOTONIC timestamps taken when the kernel receives each byte batch;
;; record boundaries do not necessarily coincide with UMP packet boundaries.
;; The legacy unframed path is retained by the caller when configure fails.
;; Linux sound/asound.h, 64-bit userspace ABI.
def _IOCTL_USER_PVERSION = 0x40045702
def _IOCTL_PARAMS = 0xc0305710
def _RAWMIDI_VERSION = 0x020005
def _INPUT_STREAM = 1
def _INPUT_PARAMS_SIZE = 48
def _MODE_TSTAMP_MONOTONIC = 0x11
def _FRAMING_SIZE = 32
def _FRAMING_PAYLOAD_SIZE = 16
def _READ_SIZE = 1024

fn _ioctl(int fd, int request, ptr arg) int {
   ;; The runtime's ioctl ABI untags odd scalars.  Tag both integer arguments.
   int(__ioctl(__tag(fd), __tag(request & 0xffffffff), arg))
}

fn configure_alsa_framing(int fd) bool {
   "Enables 32-byte ALSA RawMIDI timestamp frames on an open UMP input fd.
   Returns false if the driver or kernel does not support framed input."
   #linux {
      if fd < 0 { return false }
      ;; Without USER_PVERSION the kernel silently clears PARAMS.mode.
      def version = zalloc_or_panic(8, "ALSA UMP protocol version")
      store32(version, _RAWMIDI_VERSION, 0)
      def version_ok = _ioctl(fd, _IOCTL_USER_PVERSION, version) >= 0
      free(version)
      if !version_ok { return false }

      ;; struct snd_rawmidi_params (LP64): stream@0, buffer_size@8,
      ;; avail_min@16, no_active_sensing@24, mode@28, reserved@32.
      def params = zalloc_or_panic(_INPUT_PARAMS_SIZE, "ALSA UMP input params")
      store32(params, _INPUT_STREAM, 0)
      store64(params, 8192, 8)
      store64(params, _FRAMING_SIZE, 16)
      store32(params, _MODE_TSTAMP_MONOTONIC, 28)
      def ok = _ioctl(fd, _IOCTL_PARAMS, params) >= 0
      free(params)
      return ok
   } #endif
   false
}

fn receive_alsa_framed(dict handle) list {
   "Reads timestamped ALSA UMP frames, reconstructing packets across frames.
   Each packet includes its first word's kernel time_ns and time_source."
   mut output = []
   if !bool(handle.get("open", false)) { return output }
   def buffer = handle.get("buf", 0)
   def fd = int(handle.get("fd", -1))
   if !buffer || fd < 0 { return output }

   ;; No data packet can contain more than four UMP words.  Keep incomplete
   ;; packets between reads, including the first word's kernel timestamp.
   mut pending = handle.get("ump_frame_words", [])
   mut stamp = int(handle.get("ump_frame_time", 0))
   if !is_list(pending) || pending.len > 3 { pending = [] stamp = 0 }
   while true {
      def n = __read_fd_raw(fd, buffer, _READ_SIZE)
      if n <= 0 { break }
      mut off = 0
      while off + _FRAMING_SIZE <= n {
         ;; struct snd_rawmidi_framing_tstamp, packed:
         ;; frame_type@0, length@1, tv_nsec@4, tv_sec@8, data@16.
         def frame_type = load8(buffer, off)
         def length = load8(buffer, off + 1)
         def nanos = load32(buffer, off + 4)
         def seconds = load64(buffer, off + 8)
         if frame_type != 0 || length < 4 || length > _FRAMING_PAYLOAD_SIZE ||
            (length & 3) != 0 || nanos >= 1000000000 || seconds < 0 || seconds > 9223372035 {
            ;; Discard an incomplete packet when a frame is corrupt; do not
            ;; combine words across an unknown or malformed kernel record.
            pending = []
            stamp = 0
         } else {
            def at_ns = seconds * 1000000000 + nanos
            mut i = 0
            while i < length {
               if pending.len == 0 { stamp = at_ns }
               pending = pending.append(load32(buffer, off + 16 + i))
               def count = word_count(int(pending.get(0, 0)))
               if pending.len >= count {
                  if valid(pending) {
                     output = output.append({"type": "midi2", "words": pending,
                           "time_ns": stamp, "time_source": "alsa-rawmidi"})
                  }
                  pending = []
                  stamp = 0
               }
               i += 4
            }
         }
         off += _FRAMING_SIZE
      }
      ;; A RawMIDI framed read always returns whole 32-byte records.  In
      ;; case a synthetic or malformed fd violates this, reject its tail.
      if off != n { pending = [] stamp = 0 }
      ;; The caller already polls for readiness.  A second read could block
      ;; on a test pipe or another fd without O_NONBLOCK.
      break
   }
   handle["ump_frame_words"] = pending
   handle["ump_frame_time"] = stamp
   output
}
