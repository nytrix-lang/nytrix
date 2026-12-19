;; Explicit standalone audio diagnostic; never used by the interactive startup tone.
module core.os.render.viewer.daw.diagnostics(run)
use core
use core.common as common
use core.os (ticks,msleep)
use core.os.fs as fs
use core.os.sound as snd
use core.os.sound.backend as backend
use core.os.sound.source.synth (make_sine_source, write_synth_wav)

fn run(list args) int {
   mut bool play=true
   mut str output="build/examples/sound-generated.wav"
   mut int i=0
   while i<args.len {
      def token=to_str(args[i])
      if token=="--no-play" { play=false }
      elif token=="--output" && i+1<args.len { i+=1 output=to_str(args[i]) }
      elif token=="--help" || token=="-h" {
         print("daw --sound-test [--no-play] [--output FILE]")
         return 0
      } else { eprint("Unknown sound-test option "+token) return 2 }
      i+=1
   }
   if output=="" { eprint("Choose a WAV output path.") return 2 }
   if output=="build/examples/sound-generated.wav" {
      for folder in ["build","build/examples"] {
         if !fs.is_dir(folder) && is_err(fs.make_dir(folder)) { eprint("output directory creation failed: "+folder) return 1 }
      }
   }
   def tone=make_sine_source(440.0,1.2,48000,0.04,false)
   if !tone { eprint("tone generation failed") return 1 }
   def wrote=write_synth_wav(tone,output)
   free(tone[1]["ptr"])
   if !wrote { eprint("WAV write failed") return 1 }
   print("generated=",output)
   print("format=PCM S16LE rate=48000Hz channels=1 duration=1.2s peak<=0.04FS")
   def render_backend=common.env_lower("NY_UI_RENDER_BACKEND")
   if !play || common.env_truthy("NYTRIX_UI_REPLAY") || common.env_truthy("NY_UI_HEADLESS") ||
      common.env_truthy("NY_UI_HEADLESS_GUI") || common.env_truthy("NY_UI_HEADLESS_SIM") ||
      common.env_truthy("NY_UI_REAL_HEADLESS_SIM") || common.env_truthy("NY_UI_OFFLINE") ||
      render_backend=="mock" || render_backend=="software" || render_backend=="cpu" {
      print("playback skipped (offline)")
      return 0
   }
   if backend.is_ready() { eprint("Audio backend is already in use.") return 1 }
   def loaded=snd.load(output)
   if !loaded { snd.shutdown() eprint("WAV load failed") return 1 }
   if !snd.init(false) { snd.shutdown() eprint("audio backend initialization failed") return 1 }
   defer { snd.shutdown() }
   snd.set_master_volume(1.0)
   def playback=snd.play(loaded,1.0,1.0,false,0.0)
   if !playback { eprint("audio playback failed") return 1 }
   def deadline=ticks()+5000000000
   while snd.is_playing(playback) && ticks()<deadline { msleep(10) }
   if snd.is_playing(playback) { eprint("audio playback timed out") return 1 }
   print("played=440Hz sine backend=",snd.get_backend_name()," PCM=1:1 master=1.0")
   0
}
