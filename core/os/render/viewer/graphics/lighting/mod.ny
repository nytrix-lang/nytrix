;; Shared studio controls. Values are read at frame boundaries, outside the draw loop.
module core.os.render.viewer.graphics.lighting *
use core
use core.math
use core.str as str
use core.common as common

def list VIEWS = ["Lit", "Normals", "Roughness / metallic", "AO", "Indirect light", "Sun visibility", "Refraction", "Face culling"]
def list VIEW_IDS=["lit","normals","mr","ao","gi","shadow","refraction","culling"]

;; Shader IDs 5 through 8 belong to Quarry's four world-specific views.
fn shader_view(int view) int { view>=5 ? view+4 : view }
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
def list RAY_LEVELS=["Off","8 steps","16 steps"]
mut int contact_rays=0

fn set_contact_rays(int mode) bool {
   if mode<0 || mode>=RAY_LEVELS.len || mode==contact_rays { return false }
   contact_rays=mode
   true
}

;; Share the existing std140 word without moving any of the atlas indices.
fn screen_modes() int { ao_mode+4*contact_rays }

fn trace_contacts() bool { contact_rays>0 && shadows && !sun_blocked && display==0 }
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

fn _ray_level() int {
   def steps=common.env_trim("NY_UI_CONTACT_RAYS")
   steps=="16" ? 2 : (steps=="8" ? 1 : 0)
}

fn studio(bool enabled) {
   "Enable the optional auxiliary passes. Preserve file lights and the active lens."
   contact_rays=enabled ? _ray_level() : 0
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
   "Play uses cascaded sun shadows, PBR Neutral tones and soft bloom."
   contact_rays=_ray_level()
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
   ;; Screen-space occlusion and bounce read a few unfiltered depth taps per
   ;; pixel: teeth along slanted edges, black ticks in narrow joints. Play
   ;; stays clean without them; the options menu or the environment
   ;; (NY_GAME_AO=1, NY_GAME_GI=1) turns them on.
   contact = common.env_truthy("NY_GAME_AO") ? 0.85 : 0.0
   ;; The surfel pass has its own NY_UI_GIBS switch.
   indirect = common.env_truthy("NY_GAME_GI") ? 0.45 : 0.0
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
   def str key=str.lower(name)
   if key=="roughness" || key=="metallic" { display=2 return true }
   for i in range(VIEW_IDS.len) { if VIEW_IDS[i]==key { display=i return true } }
   false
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

mut list _tints=[]

fn SUN_TINTS() list {
   "Colours for a sun set by hand: [name, r, g, b]."
   if _tints.len==0 {
      _tints=[["Sunlight",1.0,0.94,0.855],["White",1.0,1.0,1.0],["Golden",1.0,0.72,0.38],["Red",1.0,0.34,0.2],["Moonlight",0.55,0.68,1.0],
         ["Green",0.5,1.0,0.55],["Violet",0.76,0.48,1.0]]
   }
   _tints
}

fn sun_tint() int {
   "The nearest of SUN_TINTS."
   mut int best=0
   mut f64 far=9.0
   for i in range(SUN_TINTS().len) {
      def list t=SUN_TINTS()[i]
      def f64 off=abs(red-float(t[1]))+abs(green-float(t[2]))+abs(blue-float(t[3]))
      if off<far { far=off best=i }
   }
   best
}

fn set_sun_tint(int n) bool {
   if n<0 || n>=SUN_TINTS().len { return false }
   def list t=SUN_TINTS()[n]
   set_sun(override_sun,azimuth,elevation,intensity,float(t[1]),float(t[2]),float(t[3]))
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
