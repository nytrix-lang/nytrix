;; One sound session owns the game mix. The caller supplies scene geometry
;; and gameplay observations. No window, renderer or game imports belong here.
module core.os.sound.game(prepare,prepare_steps,listen,events,environment,step,close)
use core
use core.os.sound.backend as audio
use core.os.sound.game.acoustics as acoustics
use core.os.sound.game.ambience as ambience
use core.os.sound.game.foley as foley
use core.os.sound.game.footfalls as footfalls

fn prepare() {
   "Warm the action and outdoor clip banks without starting a device."
   foley.prepare()
   ambience.prepare()
}

fn prepare_steps() { footfalls.prepare() }

fn listen(?ptr tree,list eye,list forward,list right,f64 dt) {
   "Borrow the current collision tree for spatial occlusion and room response."
   acoustics.listen(tree,eye,forward,right,dt)
}

fn step(str material,int count,bool landing,bool crouched,f64 stride,f64 gain=1.0) {
   footfalls.play(material,count,landing,crouched,stride,gain)
}

fn events(dict player,dict actions,dict heard,int sprung,f64 bounce=-1.0,f64 gain=1.0,dict vitals={},f64 dt=0.0) {
   "Compare movement, action and vitals with the caller's per-character history."
   foley.update(player,actions,heard,sprung,bounce,gain,vitals,dt)
}

fn environment(f64 x,f64 y,f64 z,bool outdoors,bool submerged,list coast,f64 wind,f64 clouds,f64 gain,f64 dt) {
   "Coast is the shoreline proximity and horizontal direction to open water."
   ambience.update(x,y,z,outdoors,submerged,coast,wind,clouds,gain,dt)
}

fn close() {
   "Stop the shared mixer once before releasing any buffers read by its thread."
   if audio.is_ready() { audio.shutdown() }
   acoustics.close()
   ambience.close()
   foley.close()
   footfalls.close()
}
