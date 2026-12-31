;; Session settings shared by the inspector and the running Museum.
module core.os.render.viewer.engine.world.player.practice(show_tips,tips_configure,auto_rise,rest_time,reset_delay,swim_speed,wall_time,scope_zoom,ridge_zoom,hook_range,mix_gain,fx_scale,always_health,reset,configure,
   pad_look,pad_curve,pad_boost,pad_ads,pad_invert,pad_configure,pad_rumble,rumble_configure,pad_triggers,pad_trigger_gain,pad_trigger_feel,trigger_configure,show_fps,fps_configure,show_compass,compass_configure,sentries,sentries_configure,lens_view,
   ambience_gain,effects_gain,mix_configure,mouse_y,mouse_invert,camera_shake,speed_fov,third_person,view_configure,hud_sway,speed_lines,show_reticle,hud_configure,reticle_scale,reticle_configure,reticle_mode,marker_mode,sight_configure)
use core
use core.common as cmn
use core.os.render as gfx
use core.os.render.backend.gl.lit as gl_lit

mut bool auto_rise=true
mut bool always_health=true
mut bool show_tips=true

fn tips_configure(bool on) { show_tips=on }
mut f64 rest_time=0.60
mut f64 reset_delay=5.0
mut f64 swim_speed=1.0
mut f64 wall_time=1.9
mut f64 scope_zoom=2.8
mut f64 ridge_zoom=5.0
mut int _lens_view= -1

fn lens_view() bool {
   "Scopes are looked through: the lens shows the world at their power while the view keeps its field (NY_SCOPE_LENS=0 or a backend without scene captures: the whole view zooms)."
   if _lens_view<0 { _lens_view=cmn.env_falsey("NY_SCOPE_LENS") || cmn.env_falsey("NY_SCOPE_PIP") ? 0 : 1 }
   _lens_view==1 && (gfx.vk_available() || gl_lit.ready())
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

;; DualSense adaptive trigger resistance. Gain scales every resistance
;; strength (0 releases the springs); feel shapes how hard the sear bites:
;; 0 soft ramp, 1 standard break, 2 firm break.
mut bool pad_triggers=true
mut f64 pad_trigger_gain=0.30
mut int pad_trigger_feel=0

;; A small frame-rate counter in the top left corner.
mut bool show_fps=false

fn fps_configure(bool on) { show_fps=on }
mut bool show_compass=true

fn compass_configure(bool on) { show_compass=on }

;; Sentries in the drill yard shoot at the player.
mut bool sentries=true

fn sentries_configure(bool on) { sentries=on }

;; Pause-menu options (engine/ui/options.ny). Ambience (wind, surf, birds)
;; and effects (foley, footsteps) scale the master mix_gain. Mouse look:
;; vertical share of the sensitivity and inverted vertical look. Camera:
;; recoil kick and the speed widening of the lens (1 is the designed
;; amount, 0 off), and play starting behind the player. HUD: sway with
;; the view, sprint speed lines, the aim reticle. The flags are untyped,
;; as in lighting, so cross-module reads keep canonical booleans.
mut f64 ambience_gain=1.0
mut f64 effects_gain=1.0
mut f64 mouse_y=1.0
mut mouse_invert=false
mut f64 camera_shake=1.0
mut f64 speed_fov=1.0
mut third_person=false
mut hud_sway=true
mut speed_lines=true
mut show_reticle=true
mut f64 reticle_scale=1.0
mut int reticle_mode=0
mut int marker_mode=1

fn sight_configure(int style,int marker) {
   reticle_mode=style
   marker_mode=marker
}

fn mix_configure(f64 master,f64 ambience,f64 effects) {
   if master>=0.0 && master<=1.0 { mix_gain=master }
   if ambience>=0.0 && ambience<=1.0 { ambience_gain=ambience }
   if effects>=0.0 && effects<=1.0 { effects_gain=effects }
}

fn view_configure(f64 y,bool invert,f64 shake,f64 kick,bool third) {
   if y>=0.25 && y<=3.0 { mouse_y=y }
   if shake>=0.0 && shake<=2.0 { camera_shake=shake }
   if kick>=0.0 && kick<=2.0 { speed_fov=kick }
   mouse_invert=invert third_person=third
}

fn reticle_configure(f64 scale) { reticle_scale=scale<0.65 ? 0.65 : (scale>1.6 ? 1.6 : scale) }

fn hud_configure(bool sway,bool lines,bool reticle) { hud_sway=sway speed_lines=lines show_reticle=reticle }

fn rumble_configure(f64 level,bool feel=true) {
   if level>=0.0 && level<=2.0 { pad_rumble=level }
   pad_triggers=feel
}

fn trigger_configure(f64 gain,int feel) {
   if gain>=0.0 && gain<=1.0 { pad_trigger_gain=gain }
   if feel>=0 && feel<=2 { pad_trigger_feel=feel }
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
   auto_rise=true always_health=true show_tips=true
   mix_gain=0.65 fx_scale=1.0
   rest_time=0.60 reset_delay=5.0 swim_speed=1.0 wall_time=1.9 scope_zoom=2.8 ridge_zoom=5.0 hook_range=80.0
   pad_look=230.0 pad_curve=2.0 pad_boost=0.6 pad_ads=0.52 pad_invert=false pad_rumble=1.0 pad_triggers=true pad_trigger_gain=0.30 pad_trigger_feel=0 show_fps=false show_compass=true sentries=true
   ambience_gain=1.0 effects_gain=1.0 mouse_y=1.0 mouse_invert=false camera_shake=1.0 speed_fov=1.0 third_person=false
   hud_sway=true speed_lines=true show_reticle=true reticle_scale=1.0 reticle_mode=0 marker_mode=1
}
