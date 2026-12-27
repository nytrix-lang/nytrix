;; Shared studio controls. Values are read at frame boundaries, outside the draw loop.
module core.os.render.viewer.lighting *
use core
use core.math
use core.str as str
use core.common as common

def list VIEWS = ["Lit", "Normals", "Roughness / metallic", "AO", "Indirect light"]
def list TONES = ["PBR Neutral", "ACES", "AgX (fit)"]
def list AO_METHODS = ["SSAO", "HBAO", "GTAO"]
def list SHADOW_METHODS=["Single PCF","Cascaded PCF","Cascaded VSM"]

;; Infer flag types so cross-module reads retain canonical booleans in native builds.
mut overcast = false
mut reflections = false
mut shadows = false
mut int shadow_mode=1
mut f64 indirect = 0.0
mut f64 radius = 0.22
mut f64 contact = 0.0
mut int ao_mode = 2
mut f64 bloom = 0.0
mut int display = 0
mut int tone = 0
mut f64 exposure = 0.0
mut override_sun = false

;; Set each frame by a game when the eye is somewhere no sunlight reaches
;; (the Museum's buried halls): the sun casts no shadow maps and gives no
;; light, which saves the three cascade passes.
mut bool sun_blocked = false

fn set_sun_blocked(bool on) bool { sun_blocked = on  on }
mut f64 azimuth = -38.66
mut f64 elevation = 47.55
mut f64 intensity = 2.25
def f64 NATURAL_SUN = 0.53
mut f64 sun_diameter = NATURAL_SUN
mut f64 red = 1.0
mut f64 green = 0.94
mut f64 blue = 0.855

fn studio(bool enabled) {
   "Enable the optional auxiliary passes. Preserve file lights and the active lens."
   reflections = enabled
   shadows = enabled
   shadow_mode=1
   def sm=common.env_lower("NY_UI_SHADOW_MODE")
   if sm=="single" { shadow_mode=0 }
   elif sm=="vsm" { shadow_mode=2 }
   sun_diameter = enabled ? NATURAL_SUN : 0.0
   indirect = enabled ? 0.45 : 0.0
   radius = 0.22
   contact = enabled ? 1.35 : 0.0
   bloom = enabled ? 0.38 : 0.0
   tone = enabled ? 2 : 0
   ao_mode = 2
   def method=common.env_lower("NY_UI_AO_MODE")
   if method=="ssao" { ao_mode=0 }
   elif method=="hbao" { ao_mode=1 }
}

fn game_look() {
   "Play uses cascaded sun shadows, AO, screen-space GI, PBR Neutral tones and soft bloom."
   reflections = false
   shadows = true
   sun_diameter = NATURAL_SUN
   shadow_mode = 1
   def sm=common.env_lower("NY_UI_SHADOW_MODE")
   if sm=="single" { shadow_mode=0 }
   elif sm=="vsm" { shadow_mode=2 }
   ;; Limit screen contacts to nearby surfaces. Wider searches pick up
   ;; unrelated silhouettes across the gaps between narrow exhibits.
   radius = 0.15
   contact = 0.85
   if common.env_lower("NY_GAME_AO")=="0" { contact=0.0 }
   ;; Gain for screen-space bounce. The surfel pass has its own NY_UI_GIBS switch.
   indirect = 0.45
   def gi=common.env_lower("NY_GAME_GI")
   if gi=="0" || gi=="off" { indirect=0.0 }
   bloom = 0.2
   tone = 0
   ao_mode = 2
}

fn set_shadow_mode(int mode) bool {
   if mode<0 || mode>=SHADOW_METHODS.len || mode==shadow_mode { return false }
   shadow_mode=mode
   true
}

fn set_ao_mode(int mode) bool {
   if mode<0 || mode>=AO_METHODS.len || mode==ao_mode { return false }
   ao_mode=mode
   true
}

fn set_view(str name) bool {
   match str.lower(name) {
      "lit" -> { display = 0 }
      "normals" -> { display = 1 }
      "roughness", "metallic", "mr" -> { display = 2 }
      "ao" -> { display = 3 }
      "gi" -> { display = 4 }
      _ -> { return false }
   }
   true
}

fn active() bool {
   overcast || reflections || shadows || indirect > 0.0 || contact > 0.0 || bloom > 0.0 || display != 0 || tone != 0 || exposure != 0.0 || override_sun
}

fn set_surface(int mode, int mapper, f64 ev, bool cast, f64 ao, f64 glow) bool {
   "Commit a validated view state. Return whether the viewport needs redraw."
   if mode < 0 || mode >= VIEWS.len || mapper < 0 || mapper >= TONES.len { return false }
   if mode == display && mapper == tone && ev == exposure && shadows == cast && contact == ao && bloom == glow { return false }
   display = mode
   tone = mapper
   exposure = clamp(ev,-8.0,8.0)
   shadows = cast
   contact = clamp(ao,0.0,3.0)
   bloom = clamp(glow,0.0,2.0)
   true
}

fn set_sun(bool enabled, f64 az, f64 el, f64 energy, f64 r, f64 g, f64 b) bool {
   "Override directional lights only. Existing point and spot lights stay active."
   if enabled == override_sun && az == azimuth && el == elevation && energy == intensity &&
   red == r && green == g && blue == b { return false }
   override_sun = enabled
   azimuth = clamp(az,-180.0,180.0)
   elevation = clamp(el,0.0,90.0)
   intensity = clamp(energy,0.0,25.0)
   red = clamp(r,0.0,1.0)
   green = clamp(g,0.0,1.0)
   blue = clamp(b,0.0,1.0)
   true
}

fn set_sun_diameter(f64 degrees) bool {
   "Set the angular diameter in degrees. Zero keeps the compact shadow filter."
   if !(degrees>=0.0 || degrees<0.0) { return false }
   def diameter=clamp(degrees,0.0,12.0)
   if diameter==sun_diameter { return false }
   sun_diameter=diameter
   true
}

fn set_indirect(f64 gain, f64 distance) bool {
   "Adjust one-bounce screen lighting and the local horizon search radius."
   def g = clamp(gain,0.0,2.0)
   def r = clamp(distance,0.02,1.0)
   if g==indirect && r==radius { return false }
   indirect=g
   radius=r
   true
}

fn set_reflections(bool enabled) bool {
   "Toggle view-space reflections with a fallback to the environment map."
   if enabled == reflections { return false }
   reflections = enabled
   true
}

fn set_overcast(bool enabled) bool {
   "Use the same constant irradiance for the sky, specular and diffuse probes."
   if enabled == overcast { return false }
   overcast = enabled
   true
}
