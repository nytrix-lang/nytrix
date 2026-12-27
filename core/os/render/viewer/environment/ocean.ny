;; Shared sea surface in world metres. Keep in step with meadow.glsl swellField.
module core.os.render.viewer.environment.ocean(swell_height,displacement,finish_frame,reset,time,wind,storm)
use core
use core.math (sin)
use core.os.time (ticks)
use core.common as common
use core.os.render.viewer.environment.weather as weather

;; The sky can draw before or after opaque geometry. Only completion of
;; the water pass advances the wave sample for the next simulation tick.
mut f64 _time=0.0
mut int _last=0
mut f64 _wind=1.0
mut f64 _storm=0.36

fn time() f64 { _time }

fn wind() f64 { _wind }

fn storm() f64 { _storm }

fn reset() {
   _time=0.0
   _last=0
   _wind=0.35+0.65*weather.speed()
   _storm=weather.coverage()
}

fn finish_frame() {
   def int now=ticks()
   if _last>0 && now>_last && now-_last<1000000000 {
      _time+=float(now-_last)*0.000000001*(0.4+0.6*weather.speed())
   }
   ;; NY_WIND_TIME pins the wind and the swell (seconds) so that two captures
   ;; show the same blades and waves.
   if common.env_present("NY_WIND_TIME") { _time=float(common.env_int_clamped("NY_WIND_TIME",0,0,86400)) }
   _last=now
   _wind=0.35+0.65*weather.speed()
   _storm=weather.coverage()
}

fn displacement(f64 x,f64 z) f64 {
   ;; Without a live ocean, use the static sea level.
   _last==0 ? 0.0 : swell_height(x,z,_time,_wind,_storm)
}

fn swell_height(f64 x,f64 z,f64 time,f64 wind,f64 storm) f64 {
   "The same bounded, curved swells as meadow.glsl::swellField."
   def f64 u=x*0.043+z*0.029+time*0.073+1.3
   def f64 v=x*-0.031+z*0.052-time*0.059+4.1
   def f64 su=sin(u),sv=sin(v)
   def f64 qx=x+3.2*su+1.7*sv,qz=z+2.4*sv-1.6*su
   mut f64 energy=0.42*wind+0.45*storm
   if energy<0.0 { energy=0.0 }
   if energy>1.0 { energy=1.0 }
   energy=0.46+0.89*energy
   energy*(0.020*sin(qx*0.23+qz*0.17-time*0.83+0.4)+
      0.017*sin(qx*-0.18+qz*0.31-time*1.11+2.1)+
      0.013*sin(qx*0.39+qz*-0.12-time*1.31+4.7)+
      0.010*sin(qx*-0.12+qz*-0.49-time*1.57+1.2))
}
