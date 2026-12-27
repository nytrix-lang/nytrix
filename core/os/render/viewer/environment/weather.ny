;; Shared by the Environment inspector and the Vulkan sky stream.
;; Read settings through typed accessors; configure validates updates together.
module core.os.render.viewer.environment.weather(coverage,speed,evolving,noise_texture,configure,use_noise,sky_time)
use core
use core.common as common

mut f64 _coverage=0.36
mut f64 _speed=1.0
mut bool _evolving=true

;; Baked Perlin-Worley sheet that shapes the clouds; -1 until it is loaded.
mut int _noise_texture= -1

fn coverage() f64 { _coverage }

fn speed() f64 { _speed }

fn evolving() bool { _evolving }

fn noise_texture() int { _noise_texture }

fn configure(f64 cover,f64 wind,bool evolve) bool {
   if !(cover>=0.0 && cover<=1.0 && wind>=0.0 && wind<=4.0) { return false }
   if cover==_coverage && wind==_speed && evolve==_evolving { return false }
   _coverage=cover
   _speed=wind
   _evolving=evolve
   true
}

mut int _pinned= -2

fn sky_time(f64 seconds) f64 {
   "The clouds' clock. NY_WIND_TIME pins it with the wind and the swell, so that two captures show the same sky."
   if _pinned== -2 { _pinned=common.env_int_clamped("NY_WIND_TIME",-1,-1,86400) }
   _pinned>=0 ? float(_pinned) : seconds
}

fn use_noise(int texture) {
   "Give the sky its cloud noise sheet."
   _noise_texture=texture
}
