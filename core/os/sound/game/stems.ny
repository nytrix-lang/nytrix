;; Opt-in procedural score or supplied, equal-length stems on a shared transport.
module core.os.sound.game.stems(prepare,update,close,envelope,control)
use core
use core.os.sound.game.score as score
use core.common as cmn
use core.math (exp)
use core.os.sound.backend as audio
use core.os.sound.res as res
use core.os.sound.source as source

mut list _voices=[]
mut list _bank=[]
mut dict _conductor={}

fn control(int part,f64 gain,bool mute=false,bool solo=false) bool {
   _bank.len>0 && score.control(_conductor,part,gain,mute,solo)
}

mut bool _ready=false
mut f64 _level=0.0
mut int _last= -1
mut f64 _duck=0.0

fn prepare() {
   if _ready { return }
   _ready=true
   def str path=cmn.env_trim("NY_MUSIC_BASE")
   _level=0.01*float(cmn.env_int_clamped("NY_MUSIC_GAIN",22,0,100))
   if path=="" {
      if cmn.env_truthy("NY_MUSIC_PROCEDURAL") {
         _bank=score.render(cmn.env_int_clamped("NY_MUSIC_SEED",371,0,65535))
         _conductor=score.create()
         _voices=audio.play_group(_bank)
      }
      return
   }
   def base=res.load(path)
   if !source.sound_info(base) || int(source.length(base))<=0 { return }
   mut list bank=[base]
   for key in ["NY_MUSIC_ACTION","NY_MUSIC_DIVE"] {
      def str other=cmn.env_trim(key)
      if other=="" { continue }
      def clip=res.load(other)
      if !source.sound_info(clip) || source.length(clip)!=source.length(base) || source.source_rate(clip)!=source.source_rate(base) {
         print("[music] stems must have identical frames and sample rate",key)
         return
      }
      bank=bank.append(clip)
   }
   _dive=cmn.env_trim("NY_MUSIC_DIVE")!="" ? bank.len-1 : -1
   _voices=audio.play_group(bank)
}

mut int _dive= -1

fn envelope(f64 before,bool firing,f64 dt) f64 {
   firing ? 0.68 : before*exp(-4.5*dt)
}

fn update(dict state,f64 gain,f64 depth,f64 dt) {
   if _voices.len==0 || dt<=0.0 { return }
   def int shots=int(state.get("drill",{}).get("shots",0))
   _duck=envelope(_duck,_last>=0 && shots>_last,dt)
   _last=shots
   def f64 action=state.get("driving",false) || _duck>0.03 ? 1.0 : 0.0
   def f64 water=depth>2.0 ? 1.0 : depth*0.5
   def f64 k=1.0-exp(-dt*(_duck>0.6 ? 42.0 : 3.2))
   def list levels=_bank.len>0 ? score.advance(_conductor,score.scene(state,depth,_duck),int(float(_voices[0][1]))) : []
   mut int i=0
   while i<_voices.len {
      def f64 weight=levels.len>0 ? float(levels[i]) : (i==0 ? 1.0-0.65*water : (i==_dive ? water : action*(1.0-water)))
      def v=_voices[i]
      v[3]=float(v[3])+k*(_level*gain*weight*(1.0-_duck)-float(v[3]))
      i+=1
   }
}

fn close() {
   for v in _voices { audio.stop(v) }
   score.release(_bank) _bank=[] _conductor={}
   _voices=[] _ready=false _last= -1 _duck=0.0
}
