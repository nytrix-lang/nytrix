;; Session settings shared by the inspector and the running Museum.
module core.os.render.viewer.engine.world.practice(auto_rise,rest_time,reset_delay,swim_speed,wall_time,scope_zoom,ridge_zoom,hook_range,mix_gain,fx_scale,always_health,reset,configure,
   pad_look,pad_curve,pad_boost,pad_ads,pad_invert,pad_configure,pad_rumble,rumble_configure,pad_triggers,show_fps,fps_configure,show_compass,compass_configure,sentries,sentries_configure,lens_view)
use core
use core.common as cmn

mut bool auto_rise=true
mut bool always_health=true
mut f64 rest_time=0.60
mut f64 reset_delay=5.0
mut f64 swim_speed=1.0
mut f64 wall_time=1.9
mut f64 scope_zoom=2.8
mut f64 ridge_zoom=5.0
mut int _lens_view= -1

fn lens_view() bool {
   "Scopes magnify inside the lens and give the whole view only part of their power (NY_SCOPE_LENS=0: the whole view zooms)."
   if _lens_view<0 { _lens_view=cmn.env_falsey("NY_SCOPE_LENS") ? 0 : 1 }
   _lens_view==1
}

mut f64 mix_gain=0.65
mut f64 fx_scale=1.0
mut f64 hook_range=80.0

;; Gamepad look: degrees per second of yaw at full tilt (pitch is 72% of
;; it), the response exponent past the dead zone, how much a held full
;; tilt speeds the turn up (0.6 means up to 1.6x), the share of speed kept
;; down the sights, and inverted vertical look.
mut f64 pad_look=230.0
mut f64 pad_curve=2.0
mut f64 pad_boost=0.6
mut f64 pad_ads=0.52
mut bool pad_invert=false

;; Controller rumble strength: 0 turns it off, 1 is the designed level.
mut f64 pad_rumble=1.0

;; DualSense adaptive trigger resistance.
mut bool pad_triggers=true

;; A small frame-rate counter in the top left corner.
mut bool show_fps=false

fn fps_configure(bool on) { show_fps=on }
mut bool show_compass=true

fn compass_configure(bool on) { show_compass=on }

;; Sentries in the parkour yard shoot at the player.
mut bool sentries=true

fn sentries_configure(bool on) { sentries=on }

fn rumble_configure(f64 level,bool feel=true) {
   if level>=0.0 && level<=2.0 { pad_rumble=level }
   pad_triggers=feel
}

fn pad_configure(f64 look,f64 curve,f64 boost,f64 ads,bool invert) {
   if !(look>=80.0 && look<=400.0 && curve>=1.0 && curve<=3.0 && boost>=0.0 && boost<=1.0 && ads>=0.25 && ads<=1.0) { return }
   pad_look=look pad_curve=curve pad_boost=boost pad_ads=ads pad_invert=invert
}

fn configure(bool rise,bool health,f64 rest,f64 delay,f64 swim,f64 wall,f64 zoom,f64 ridge,f64 hook,f64 gain=0.65,f64 density=1.0) {
   if !(rest>=0.25 && rest<=3.0 && delay>=1.0 && delay<=15.0 && swim>=0.5 && swim<=2.0 &&
      wall>=0.5 && wall<=3.0 && zoom>=1.0 && zoom<=4.0 && ridge>=2.0 && ridge<=8.0 && hook>=5.0 && hook<=150.0 && gain>=0.0 && gain<=1.0 && density>=0.0 && density<=1.5) { return }
   auto_rise=rise always_health=health rest_time=rest reset_delay=delay
   swim_speed=swim wall_time=wall scope_zoom=zoom ridge_zoom=ridge hook_range=hook mix_gain=gain fx_scale=density
}

fn reset() {
   auto_rise=true always_health=true
   mix_gain=0.65 fx_scale=1.0
   rest_time=0.60 reset_delay=5.0 swim_speed=1.0 wall_time=1.9 scope_zoom=2.8 ridge_zoom=5.0 hook_range=80.0
   pad_look=230.0 pad_curve=2.0 pad_boost=0.6 pad_ads=0.52 pad_invert=false pad_rumble=1.0 pad_triggers=true show_fps=false show_compass=true sentries=true
}
