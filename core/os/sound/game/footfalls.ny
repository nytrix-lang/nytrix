module core.os.sound.game.footfalls(prepare,play,close)
use core
use core.math (min,max)
use core.os.sound.backend as audio
use core.os.sound.game.synth as synth
use core.os.sound.game.acoustics as acoustics

;; Steps play at the ear through the room, so halls answer them.
fn _step(any clip,f64 pitch,f64 gain,f64 pan) {
   if !acoustics.play_local(clip,gain,pitch,pan,0.45) { audio.play(clip,pitch,gain,false,pan) }
}

mut int _fall_last= -1
mut dict _fall_soft={}
mut bool attempted=false

;; Takes of one step, by ground.
def int TAKES=5

fn _grounds() list { return ["concrete","grass","sand","rock","water","metal","wood","snow","gravel"] }

;; What brings every ground to the same loudness.
fn _trim(str kind) f64 { kind=="sand" || kind=="water" ? 0.68 : 1.0 }

fn prepare() {
   if os()=="web" { return }
   if !attempted {
      attempted=true
      for kind in _grounds() {
         mut list takes=[]
         for i in range(TAKES) { takes=takes.append(synth.footstep(kind,i)) }
         _fall_soft[kind]=takes
      }
   }
}

fn play(str kind,int count,bool impact,bool low,f64 stride,f64 volume,f64 rain=0.0) {
   if kind=="" { return }
   prepare()
   if _fall_soft.len==0 { return }
   def str ground=_fall_soft.contains(kind) ? kind : "concrete"
   ;; No two feet alike: another take each time, a little pitch and weight.
   def f64 speed=max(0.0,min(1.6,stride))
   def int mixed=(count*7+3)%11
   mut int take=(count*3+int(count/5))%TAKES
   if take==_fall_last { take=(take+1)%TAKES }
   _fall_last=take
   def f64 gain=(impact ? 0.150 : (low ? 0.026 : 0.050+0.032*speed))*volume*_trim(ground)*(0.88+0.022*float(mixed))
   def f64 pan=(count&1)==0 ? -0.08 : 0.08
   def f64 rate=(impact ? 0.84 : 0.91+0.07*speed)+0.010*float(mixed)
   _step(_fall_soft[ground][take],rate,gain,pan)
   if rain>0.02 && ground!="water" && ground!="snow" {
      _step(_fall_soft["water"][(take+2)%TAKES],rate*1.17,gain*min(1.0,rain)*0.43,pan)
   }
}

fn close() {
   for kind in dict_keys(_fall_soft) { for clip in _fall_soft[kind] { synth.release(clip) } }
   _fall_soft={} _fall_last= -1
   attempted=false
}
