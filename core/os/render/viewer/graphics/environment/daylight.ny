;; Time of day for the open island. The sun and the moon move over a sky at
;; 35 degrees north in early summer; air.glsl rebuilds the same orbits from
;; the day fraction, so the sky, the meadow and lit surfaces agree. The
;; clock starts at the authored sun (60 degrees high in the south-west).
module core.os.render.viewer.graphics.environment.daylight *
use core
use core.math (sin, cos, exp, pow, acos, PI)
use core.os.time (ticks)

mut int _seen=0
mut int _start=0

fn mark() {
   "Called by a drawing that shows the open sky this frame."
   _seen=ticks()
}

fn live() bool {
   "True while something drew the open sky in the last second."
   _seen>0 && ticks()-_seen<1000000000
}

;; The pause menu's time of day: a start hour and a day length in minutes
;; that replace the caller's (negative keeps the caller's). Setting either
;; restarts the clock from that hour.
mut f64 hour_override= -1.0
mut f64 minutes_override= -1.0

;; The inspector follows the actual clock, including scene and command-line
;; defaults, without advancing it a second time during UI layout.
mut f64 clock_hour=13.968
mut f64 clock_minutes=24.0
mut f64 _scene_hour=13.968
mut f64 _scene_minutes=24.0

fn configure(f64 hour,f64 minutes) {
   "Start hour (0..24, negative: the scene's) and minutes per day (0 holds the hour, negative: the scene's)."
   if hour!=hour_override || minutes!=minutes_override { _start=0 }
   hour_override=hour<24.0 ? hour : -1.0
   minutes_override=minutes
   clock_hour=hour_override>=0.0 ? hour_override : _scene_hour
   clock_minutes=minutes>=0.0 ? minutes : _scene_minutes
}

fn advance(f64 start_hour,f64 minutes) f64 {
   "Day fraction (0 midnight, 0.5 noon): start_hour plus real time, a whole day every `minutes` minutes (0 stops the clock)."
   def int now=ticks()
   if _start==0 { _start=now }
   mut f64 f=(hour_override>=0.0 ? hour_override : start_hour)/24.0
   def f64 span=minutes_override>=0.0 ? minutes_override : minutes
   if span>0.0 { f+=float(now-_start)*0.000000001/(span*60.0) }
   _scene_hour=start_hour _scene_minutes=minutes
   clock_minutes=span
   def f64 fraction=f-float(int(f))
   clock_hour=24.0*fraction
   fraction
}

;; How strong the sun and moon shine on lit surfaces, and how many stops the
;; eye opens at night. Both leave the clock alone.
mut f64 strength=1.0
mut f64 night_lift=1.1

fn set_light(f64 power,f64 night) bool {
   if !(power>=0.0 && power<=4.0 && night>=0.0 && night<=4.0) || (power==strength && night==night_lift) { return false }
   strength=power night_lift=night
   true
}

fn _orbit(f64 f,f64 lag,f64 decl) list {
   ;; Hour angle from local noon; east +x, north -z, up +y, then the
   ;; compass turned 0.398 rad so 13.97 h meets the authored sun.
   def f64 h=2.0*PI*(f-lag-0.5)
   def f64 lat=0.6108652
   def f64 e= -cos(decl)*sin(h)
   def f64 u=sin(lat)*sin(decl)+cos(lat)*cos(decl)*cos(h)
   def f64 n=cos(lat)*sin(decl)-sin(lat)*cos(decl)*cos(h)
   def f64 c=0.9217807,s=0.3876649
   [e*c-n*s,u,-n*c-e*s]
}

fn sun(f64 f) list { _orbit(f,0.0,0.3490659) }

fn moon(f64 f) list { _orbit(f,0.40,-0.2792527) }

fn _air_mass(f64 up) f64 {
   mut f64 a=up
   if a< -0.02 { a= -0.02 }
   if a>1.0 { a=1.0 }
   1.0/(a+0.15*pow(93.885-acos(a)*57.29578,-1.253))
}

fn _ramp(f64 a,f64 b,f64 x) f64 {
   mut f64 t=(x-a)/(b-a)
   if t<0.0 { t=0.0 }
   if t>1.0 { t=1.0 }
   t*t*(3.0-2.0*t)
}

fn key(f64 f) list {
   "[x,y,z toward the key light, r,g,b, intensity, sky fill, exposure stops]."
   def list s=sun(f)
   def f64 sy=float(s[1])
   def f64 night=1.0-_ramp(-0.18,0.08,sy)
   def f64 fill=1.0-0.74*night
   def f64 lift=night_lift*night
   if sy> -0.10 {
      ;; Transmittance of air.glsl's airDepth, relative to the authored
      ;; 60 degree sun so the starting frame keeps its colour.
      def f64 m=_air_mass(sy),m0=_air_mass(0.8660254),fade=_ramp(-0.10,0.02,sy)
      def f64 r=exp(-0.1089*(m-m0))*fade,g=exp(-0.1885*(m-m0))*fade,b=exp(-0.3159*(m-m0))*fade
      return [float(s[0]),sy,float(s[2]),r,0.945*g,0.84*b,3.4*strength,fill,lift]
   }
   def list o=moon(f)
   def f64 lit=0.5-0.5*(float(o[0])*float(s[0])+float(o[1])*sy+float(o[2])*float(s[2]))
   def f64 power=0.42*lit*_ramp(-0.02,0.12,float(o[1]))*(1.0-_ramp(-0.15,-0.10,sy))
   [float(o[0]),float(o[1]),float(o[2]),0.62,0.72,1.0,power*strength,fill,lift]
}
