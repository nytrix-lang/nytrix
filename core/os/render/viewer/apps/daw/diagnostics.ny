;; Explicit standalone audio diagnostic; never used by the interactive startup tone.
module core.os.render.viewer.apps.daw.diagnostics(run,score_export)
use core
use core.common as common
use core.os (ticks,msleep,file_read,file_exists)
use core.os.sound.game.score as score
use core.os.sound.source as source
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
   ;; Verify the saved mono PCM stream even on machines without a device.
   def result=file_read(output)
   if !is_ok(result) { eprint("Cannot read back the diagnostic WAV") return 1 }
   def bytes=unwrap(result)
   if bytes.len!=44+57600*2 || load32(bytes,0)!=0x46464952 || load32(bytes,8)!=0x45564157 ||
   load16(bytes,20)!=1 || load16(bytes,22)!=1 || load32(bytes,24)!=48000 ||
   load16(bytes,34)!=16 || load32(bytes,36)!=0x61746164 || load32(bytes,40)!=115200 {
      eprint("Unexpected WAV header or duration")
      return 1
   }
   mut int peak=0,offset=44
   while offset<bytes.len {
      def int sample=load16(bytes,offset)&65535
      def int magnitude=sample>32767 ? 65536-sample : sample
      if magnitude>peak { peak=magnitude }
      offset+=2
   }
   if peak<1200 || peak>1311 { eprint("Unexpected diagnostic peak "+to_str(peak)) return 1 }
   print("peak_s16=",peak)
   print("generated=",output)
   print("format=PCM S16LE rate=48000Hz channels=1 duration=1.2s peak<=0.04FS")
   def render_backend=common.env_lower("NY_UI_RENDER_BACKEND")
   if !play || common.env_lower("NY_AUDIO_BACKEND")=="none" || common.env_truthy("NYTRIX_UI_REPLAY") || common.env_truthy("NY_UI_HEADLESS") ||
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

fn score_export(str prefix) int {
   "Bounce an adaptive score and its five synchronized layers without opening audio."
   if prefix=="" { eprint("Choose an output prefix for --score.") return 2 }
   if file_exists(prefix+".wav") { eprint("Score mix already exists.") return 1 }
   def bank=score.render(common.env_int_clamped("NY_MUSIC_SEED",371,0,65535))
   defer { score.release(bank) }
   def mix=score.preview(bank,["explore","explore","explore","tension","tension","conflict","conflict","conflict",
         "underwater","underwater","underwater","victory","victory","victory","calm","calm"])
   if mix.len==0 { eprint("Score render failed.") return 1 }
   defer { free(mix[1]["ptr"]) }
   if !score.export_stems(bank,prefix) { eprint("Check the output directory and choose a new stem prefix.") return 1 }
   if !source.write_wav(mix,prefix+".wav") { eprint("Stems saved but mix write failed.") return 1 }
   print("Score",prefix+".wav","and five 48 kHz stems",score.names)
   0
}
