;; One sound session owns the game mix. The caller supplies scene geometry
;; and gameplay observations. No window, renderer or game imports belong here.
module core.os.sound.game(frame_cost,enabled,prepare,prepare_steps,listen,events,environment,storm,step,close)
use core
use core.os (monotonic_ns)
use core.os.sound.backend as audio
use core.common as cmn
use core.os.sound.buses as buses
use core.os.sound.mixer as mixer
use core.os.sound.game.acoustics as acoustics
use core.os.sound.game.ambience as ambience
use core.os.sound.game.foley as foley
use core.os.sound.game.footfalls as footfalls

;; Room above the everyday level: the loudest events stay well under full
;; scale and quiet detail is still heard.
mut f64 EVENTS=0.55
mut f64 STEPS=0.80
mut f64 WORLD=0.90
mut f64 _rain=0.0
mut str _biome=""
mut bool _configured=false

;; Read the backend once per session, including calls from the footstep path.
mut int _enabled= -1
mut bool _measure=false
mut int _update_ns=0

fn frame_cost(bool measure) f64 {
   "Return main-thread audio update milliseconds and arm the next frame."
   def f64 elapsed=_measure ? float(_update_ns)/1000000.0 : -1.0
   _update_ns=0
   _measure=measure
   elapsed
}

fn enabled() bool {
   if _enabled<0 { _enabled=cmn.env_lower("NY_AUDIO_BACKEND")=="none" ? 0 : 1 }
   _enabled==1
}

fn prepare(bool outdoor=true,bool coast=true,str biome="") {
   "Warm the action and outdoor clip banks without starting a device."
   if !enabled() { return }
   _biome=biome
   EVENTS=0.0055*float(cmn.env_int_clamped("NY_AUDIO_EVENTS",100,0,150))
   STEPS=0.008*float(cmn.env_int_clamped("NY_AUDIO_STEPS",100,0,150))
   WORLD=0.009*float(cmn.env_int_clamped("NY_AUDIO_WORLD",100,0,150))
   ;; Re-entering play can reuse the same device and its live ring.
   if !_configured {
      _configured=true
      mixer.dynamics(true,0.01*float(cmn.env_int_clamped("NY_AUDIO_DUCK",60,0,100)))
      _=buses.level(buses.EFFECTS,1.0,0.01*float(cmn.env_int_clamped("NY_AUDIO_REFLECTIONS",9,0,100)))
      _=buses.level(buses.DIVE,0.01*float(cmn.env_int_clamped("NY_AUDIO_DIVE",100,0,150)),0.12)
      buses.normalize(0.01*float(cmn.env_int_clamped("NY_AUDIO_RMS",0,0,50)))
   }
   foley.prepare()
   if outdoor { ambience.prepare(coast) }
}

fn prepare_steps() { if enabled() { footfalls.prepare() } }

fn listen(?ptr tree,list eye,list forward,list right,f64 dt) {
   "Borrow the current collision tree for spatial occlusion and room response."
   if !enabled() { return }
   def int start=_measure ? monotonic_ns() : 0
   acoustics.listen(tree,eye,forward,right,dt)
   if _measure { _update_ns+=monotonic_ns()-start }
}

fn step(str material,int count,bool landing,bool crouched,f64 stride,f64 gain=1.0) {
   if !enabled() { return }
   def int start=_measure ? monotonic_ns() : 0
   footfalls.play(material,count,landing,crouched,stride,gain*STEPS,_rain)
   if _measure { _update_ns+=monotonic_ns()-start }
}

fn events(dict player,dict actions,dict heard,int sprung,f64 bounce=-1.0,f64 gain=1.0,dict vitals={},f64 dt=0.0) {
   "Compare movement, action and vitals with the caller's per-character history."
   if !enabled() { return }
   def int start=_measure ? monotonic_ns() : 0
   foley.update(player,actions,heard,sprung,bounce,gain*EVENTS,vitals,dt)
   if _measure { _update_ns+=monotonic_ns()-start }
}

fn environment(f64 x,f64 y,f64 z,bool outdoors,bool submerged,list coast,f64 wind,f64 clouds,f64 gain,f64 dt,f64 metres= -1.0,f64 hour=12.0,str biome="",dict water={}) {
   "Coast is [shoreline proximity, direction x, direction z]; empty when the scene has no shore or wildlife biome."
   if !enabled() { return }
   def int start=_measure ? monotonic_ns() : 0
   def bool inside=water.len>0 ? bool(water.get("inside",false)) && float(water.get("depth",0.0))>0.0 : submerged
   if water.len>0 { acoustics.liquid(water,dt) } else { acoustics.submerge(inside,dt,metres) }
   ambience.update(x,y,z,outdoors,inside,coast,wind,clouds,gain*WORLD,dt,hour,biome=="" ? _biome : biome)
   if _measure { _update_ns+=monotonic_ns()-start }
}

fn storm(f64 fall,bool roofed,list flash,f64 gain,f64 dt) {
   "Rain and thunder; `flash` is [compass angle, power] in the frame lightning strikes."
   if !enabled() { return }
   def int start=_measure ? monotonic_ns() : 0
   _rain=roofed ? 0.0 : fall
   ambience.storm(fall,roofed,flash,gain*WORLD,dt)
   if _measure { _update_ns+=monotonic_ns()-start }
}

fn close() {
   "Stop the shared mixer once before releasing any buffers read by its thread."
   _enabled= -1 _rain=0.0 _biome="" _configured=false
   if audio.is_ready() { audio.shutdown() }
   mixer.dynamics(false)
   acoustics.close()
   ambience.close()
   foley.close()
   footfalls.close()
}
