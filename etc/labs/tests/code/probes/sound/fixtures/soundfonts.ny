;; Generates the original test-only SF2/SF3 banks next to this file (no third-party samples).
;;   ny etc/labs/tests/code/probes/sound/fixtures/soundfonts.ny [OUTPUT_DIR]
;; This program builds the SoundFont RIFF tables. ffmpeg/libvorbis is only needed to
;; regenerate the compressed SF3 fixture, never to load or play it.
use core
use core.str as str
use core.math (sin)
use core.os (file_read, file_write, file_remove)
use core.os.path as path
use core.os.args (args)
use core.os.subprocess (run_capture)

def RATE = 48000
def COUNT = 4800
def PI = 3.14159265358979323846

fn le(int v, int n) str {
   "Little-endian `n`-byte encoding of v (two's complement)."
   mut b = str.Builder(n)
   mut i = 0
   while i < n {
      b = str.builder_append_byte(b, (v >> (8 * i)) & 255)
      i += 1
   }
   str.builder_to_str(b)
}

fn zeros(int n) str {
   mut b = str.Builder(n + 1)
   mut i = 0
   while i < n { b = str.builder_append_byte(b, 0) i += 1 }
   str.builder_to_str(b)
}

fn name(str text) str {
   def t = text.len > 20 ? str.str_slice(text, 0, 20) : text
   t + zeros(20 - t.len)
}

fn chunk(str tag, str data) str { tag + le(data.len, 4) + data + zeros(data.len % 2) }

fn group(str tag, str data) str { chunk("LIST", tag + data) }

fn hh(int a, int b) str { le(a, 2) + le(b, 2) }

fn generate(bool compressed, str dir) int {
   mut b = str.Builder(COUNT * 2 + 16)
   mut i = 0
   while i < COUNT {
      b = str.builder_append(b, le(int(22000.0 * sin(2.0 * PI * float(i) / 120.0)), 2))
      i += 1
   }
   def raw = str.builder_to_str(b)
   mut sample = ""
   mut sample_type = 1
   mut end = COUNT
   mut version = le(2, 2) + le(1, 2)
   if compressed {
      ;; A newly synthesized, original 400-Hz tone encoded directly as Ogg.
      def rawp = path.join(dir, ".tone.s16le")
      def oggp = path.join(dir, ".tone.ogg")
      file_write(rawp, raw)
      def r = run_capture(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-f", "s16le", "-ar", to_str(RATE),
         "-ac", "1", "-i", rawp, "-c:a", "libvorbis", "-q:a", "5", "-f", "ogg", oggp], [], nil, false)
      if !bool(r.get("ok", false)) { print("ffmpeg failed: " + to_str(r.get("stdout", ""))) return 1 }
      sample = unwrap(file_read(oggp))
      file_remove(rawp)
      file_remove(oggp)
      sample_type = 17
      end = sample.len
      version = le(3, 2) + le(0, 2)
   } else { sample = raw + zeros(92) }
   mut phdr = ""
   def presets = [["Fixture Sine", 0, 0], ["Fixture Left", 3, 7], ["Fixture Drums", 128, 0], ["EOP", 0, 0]]
   i = 0
   for p in presets {
      phdr = phdr + name(to_str(p.get(0))) + le(int(p.get(2)), 2) + le(int(p.get(1)), 2) + le(i, 2) + le(0, 4) + le(0, 4) + le(0, 4)
      i += 1
   }
   mut pbag = ""
   for k in 0..3 { pbag = pbag + hh(k, 0) }
   mut pgen = ""
   for k in 0..2 { pgen = pgen + hh(41, k) }
   pgen = pgen + hh(0, 0)
   mut inst = ""
   i = 0
   for label in ["Fixture center", "Fixture left", "Fixture percussion", "EOI"] { inst = inst + name(label) + le(i, 2) i += 1 }
   mut ibag = ""
   for k in 0..3 { ibag = ibag + hh(4 * k, 0) }
   ;; Pan, 1-ms release, loop mode, sample ID (which must be last).
   mut igen = ""
   for pan in [0, -450, 450] { igen = igen + hh(17, pan) + hh(38, -12000) + hh(54, 1) + hh(53, 0) }
   igen = igen + hh(0, 0)
   def shdr = name("Generated tone") + le(0, 4) + le(end, 4) + le(120, 4) + le(COUNT - 120, 4) + le(RATE, 4) + le(60, 1) + le(0, 1) + le(0, 2) + le(sample_type, 2)
      + name("EOS") + le(end, 4) + le(end, 4) + le(end, 4) + le(end, 4) + le(RATE, 4) + le(0, 1) + le(0, 1) + le(0, 2) + le(1, 2)
   def pdta = chunk("phdr", phdr) + chunk("pbag", pbag) + chunk("pmod", zeros(10)) + chunk("pgen", pgen) + chunk("inst", inst)
      + chunk("ibag", ibag) + chunk("imod", zeros(10)) + chunk("igen", igen) + chunk("shdr", shdr)
   def info = chunk("ifil", version) + chunk("isng", "EMU8000" + zeros(1)) + chunk("INAM", "Nytrix original test tones" + zeros(2))
   def payload = "sfbk" + group("INFO", info) + group("sdta", chunk("smpl", sample)) + group("pdta", pdta)
   file_write(path.join(dir, compressed ? "nytrix-tone.sf3" : "nytrix-tone.sf2"), chunk("RIFF", payload))
   0
}

def DEFAULT_DIR = "etc/labs/tests/code/probes/sound/fixtures"

fn main() int {
   def ag = args()
   def dir = ag.len > 1 ? to_str(ag.get(1)) : DEFAULT_DIR
   if generate(false, dir) != 0 { return 1 }
   generate(true, dir)
}

exit(main())
