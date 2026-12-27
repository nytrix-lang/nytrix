module core.os.sound.game.footfalls(prepare,play,close,synthesize)
use core
use core.math (sin,exp)
use core.os.sound.backend as audio
use core.os.sound.source as source
use core.os.sound.game.synth as synth
use core.os.sound.game.acoustics as acoustics

;; Steps play at the ear through the room, so halls answer them.
fn _step(any clip,f64 pitch,f64 gain,f64 pan) {
   if !acoustics.play_local(clip,gain,pitch,pan,0.45) { audio.play(clip,pitch,gain,false,pan) }
}

mut list clips=[]
mut dict _fall_soft={}
mut bool attempted=false

fn synthesize(int variant) list {
   ;; Low heel resonance, a delayed toe contact and filtered sole noise.
   def ptr pcm=malloc(9600)
   mut int seed=31+variant
   mut f64 grain=0.0
   for i in range(4800) {
      def f64 t=float(i)/24000.0
      seed=(seed*16807)%2147483647
      grain+=0.19*(float(seed)/1073741824.0-1.0-grain)
      def f64 heel=sin(6.2831853*((77.0+float(variant)*3.0)*t+0.71*(1.0-exp(-65.0*t))))
      def f64 u=t-0.037
      def f64 toe=u>0.0 ? sin(694.0*u)*exp(-45.0*u) : 0.0
      def f64 env=(1.0-exp(-650.0*t))*(1.0-t*5.0)
      def f64 sample=env*((heel+grain*0.78)*exp(-29.0*t)+0.33*toe)
      store16(pcm,int(14000.0*sample),i*2)
   }
   source.make_memory_source(pcm,9600,1,24000,16)
}

fn prepare() {
   if os()=="web" { return }
   if !attempted {
      attempted=true
      clips=[synthesize(0),synthesize(1),synthesize(2)]
      for kind in ["grass","sand","rock","water","metal","wood"] { _fall_soft[kind]=[synth.footstep(kind,0),synth.footstep(kind,1),synth.footstep(kind,2)] }
   }
}

fn play(str kind,int count,bool impact,bool low,f64 stride,f64 volume) {
   if kind=="" { return }
   def f64 gain=(impact ? 0.16 : (low ? 0.036 : 0.068+0.033*stride))*volume
   prepare()
   if clips.len==0 { return }
   if _fall_soft.contains(kind) {
      ;; Alternate feet left and right, never the same take twice.
      _step(_fall_soft[kind][count%3],(impact ? 0.80 : 0.93)+0.026*float(count%5),gain*(kind=="water" ? 1.6 : 1.4),(count&1)==0 ? -0.09 : 0.09)
      return
   }
   _step(clips[count%3],impact ? 0.78 : 0.91+0.018*float(count%5),gain,(count&1)==0 ? -0.07 : 0.07)
}

fn close() {
   if clips.len>0 {
      for clip in clips { synth.release(clip) }
      for kind in ["grass","sand","rock","water","metal","wood"] { if _fall_soft.contains(kind) { for clip in _fall_soft[kind] { synth.release(clip) } } }
      _fall_soft={}
      clips=[]
   }
   attempted=false
}
