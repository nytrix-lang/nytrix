;; The pause menu's Options: one table of settings in five tabs. Every row
;; reads and writes a live knob (lighting, the scene effects, practice
;; tuning, the pad, the clock), so a change shows on the next frame. The
;; runtime owns a few values itself (look speed, field of view, window,
;; VSync, frame cap, performance overlay) and reads them back from here.
;; All values are numbers: a toggle is 0 or 1, a choice its index. The
;; options file stores only values that differ from the defaults, captured
;; once before the saved file applies, so a device's own look (plain on a
;; CPU rasterizer, the game look on a GPU) stays the default.
module core.os.render.viewer.engine.ui.options(TABS,tab_rows,row_spec,find,kind,label,describe,value,change,step,shown,fraction,
   seed,capture_defaults,defaults_ready,default_of,reset_tab,reset_all,lines,parse_line,saved_count,ui_motion,revision,graphics_revision,
   preset_index,PRESETS,aa_available,renderer_switch,frame_cap_ns)
use core
use core.math (floor)
use core.str as str
use core.common as cmn
use core.os.render.viewer.lighting as lighting
use core.os.render.backend.vk.effects.fxaa as fxaa
use core.os.render.backend.gl.state as gl_state
use core.os.render.backend.gl.resolve as gl_resolve
use core.os.render.backend.vk.effects.temporal as taa
use core.os.render.backend.vk.effects.dof as dof
use core.os.render.viewer.engine.world.practice as tuning
use core.os.render.viewer.engine.world.pad as pad
use core.os.render.viewer.environment.daylight as daylight
use core.os.render as gfx

def list TABS=["Display","Graphics","Controls","Audio","Gameplay"]
def list PRESETS=["Low","Medium","High","Ultra","Custom"]
def list _HOURS=[-1.0,6.0,9.0,12.5,16.0,19.5,23.0]
def list _DAYS=[-1.0,0.0,12.0,48.0,96.0]
def list _CAPS=[0.0,30.0,60.0,90.0,120.0,144.0,165.0,180.0,240.0,360.0]
def list _SOFT=[0.0,lighting.NATURAL_SUN,2.0]
def list _GI=[0.0,0.45,0.9]

;; [id, tab, label, kind, description, items or minimum, maximum, step].
;; kind: "toggle", "choice", "range" or "run" (a row that opens a page).
mut list _rows=[]

fn _table() list {
   if _rows.len>0 { return _rows }
   _rows=[
      ["window",0,"Window mode","choice","Play in a window or fill the screen.",["Windowed","Fullscreen"],0.0,0.0],
      ["vsync",0,"VSync","toggle","Wait for the display refresh: no tearing, a little more input latency.",[],0.0,0.0],
      ["frame_cap",0,"Frame-rate limit","choice","Cap the frame rate to save power and keep fans quiet.",["Unlimited","30 fps","60 fps","90 fps","120 fps","144 fps","165 fps","180 fps","240 fps","360 fps"],0.0,0.0],
      ["fov",0,"Field of view","range","Horizontal view angle in play. Wider sees more; narrower magnifies.",[],50.0,110.0,5.0],
      ["fps",0,"Frame-rate counter","toggle","A small frame-rate readout in the top-left corner.",[],0.0,0.0],
      ["renderer",0,"Renderer","choice","Vulkan or OpenGL. The window reopens on the new renderer with your settings.",["Vulkan","OpenGL"],0.0,0.0],
      ["perf",0,"Performance overlay","choice","The F3 live view: frame timing, CPU and renderer counters.",["Off","Overview","Frame graph","CPU breakdown","Renderer","Scene","All"],0.0,0.0],
      ["motion",0,"Menu animation","toggle","Fade and rise menus in and out.",[],0.0,0.0],
      ["preset",1,"Quality preset","choice","Sets shadows, occlusion, lighting, reflections, anti-aliasing and effects at once.",PRESETS,0.0,0.0],
      ["shadows",1,"Shadows","choice","Sun shadows. Cascades keep near shadows sharp; VSM blurs their edges.",["Off","Single map","Cascaded","Cascaded VSM"],0.0,0.0],
      ["shadow_soft",1,"Shadow softness","choice","Crisp edges, or penumbrae that widen with distance from the caster.",["Crisp","Natural","Soft"],0.0,0.0],
      ["ao",1,"Ambient occlusion","choice","Darkens creases and contact points. GTAO is the most accurate.",["Off","SSAO","HBAO","GTAO"],0.0,0.0],
      ["gi",1,"Global illumination","choice","Sunlight bouncing off surfaces into shade.",["Off","Low","High"],0.0,0.0],
      ["reflections",1,"Reflections","toggle","Screen-space reflections on glossy floors, water and metal.",[],0.0,0.0],
      ["aa",1,"Anti-aliasing","choice","Smooths jagged edges. TAA is steadier; FXAA is cheaper.",["Off","FXAA","TAA"],0.0,0.0],
      ["bloom",1,"Bloom","range","Glow around lamps, muzzle flashes and the sun.",[],0.0,1.0,0.05],
      ["dof",1,"Depth of field","toggle","Blur what is far from the focus point.",[],0.0,0.0],
      ["effects",1,"Effects density","range","Sparks, smoke and debris particles.",[],0.0,1.5,0.25],
      ["tone",1,"Tone mapping","choice","How bright light is mapped to the screen.",lighting.TONES,0.0,0.0],
      ["exposure",1,"Brightness","range","Exposure in stops: raise it if the image is too dark.",[],-2.0,2.0,0.25],
      ["time",1,"Time of day","choice","The hour the island's clock starts from.",["Scene default","Dawn","Morning","Noon","Afternoon","Dusk","Night"],0.0,0.0],
      ["day_length",1,"Day cycle","choice","How fast the sun moves: real minutes per day, or frozen.",["Scene default","Frozen","12 minutes","48 minutes","96 minutes"],0.0,0.0],
      ["look",2,"Mouse sensitivity","range","How far the view turns per mouse movement.",[],0.2,3.0,0.1],
      ["look_y",2,"Vertical sensitivity","range","Vertical look speed relative to horizontal.",[],0.5,2.0,0.1],
      ["invert_mouse",2,"Invert mouse Y","toggle","Moving the mouse forward looks down.",[],0.0,0.0],
      ["pad_look",2,"Controller look speed","range","Turn rate at full stick tilt, in degrees per second.",[],80.0,400.0,10.0],
      ["deadzone",2,"Stick dead zone","range","Stick travel ignored around the centre. Raise it if the view drifts.",[],0.04,0.30,0.02],
      ["invert",2,"Invert controller Y","toggle","Pushing the look stick forward looks down.",[],0.0,0.0],
      ["rumble",2,"Vibration","range","Controller rumble strength. 0% turns it off.",[],0.0,2.0,0.1],
      ["triggers",2,"Adaptive triggers","toggle","Trigger resistance on a DualSense.",[],0.0,0.0],
      ["bindings",2,"Key bindings","run","Rebind keyboard keys and controller buttons.",[],0.0,0.0],
      ["guide",2,"Controls guide","run","Every key and button in one list.",[],0.0,0.0],
      ["volume",3,"Master volume","range","Overall game volume.",[],0.0,1.0,0.05],
      ["ambience",3,"Ambience","range","Wind, surf and birds, relative to the master volume.",[],0.0,1.0,0.05],
      ["effects_volume",3,"Effects","range","Footsteps, impacts and weapons, relative to the master volume.",[],0.0,1.0,0.05],
      ["camera",4,"Starting camera","choice","The view play starts in. F5 still cycles views.",["First person","Third person"],0.0,0.0],
      ["shake",4,"Camera shake","range","How far recoil kicks the view.",[],0.0,1.5,0.25],
      ["speed_fov",4,"Speed field of view","range","The view widens when sprinting and sliding.",[],0.0,1.5,0.25],
      ["sway",4,"HUD sway","toggle","The HUD lags a little behind turns and jumps.",[],0.0,0.0],
      ["speed_lines",4,"Speed lines","toggle","Streaks at the screen edges at high speed.",[],0.0,0.0],
      ["crosshair",4,"Crosshair","toggle","The aim reticle at the screen centre.",[],0.0,0.0],
      ["reticle_scale",4,"Crosshair size","range","Scale the crosshair and hit markers independently of the HUD.",[],0.65,1.6,0.05],
      ["compass",4,"Compass","toggle","The bearing strip at the top of the screen.",[],0.0,0.0],
      ["sentries",4,"Sentries fire","toggle","Sentries in the parkour yard shoot at you.",[],0.0,0.0]]
   _rows
}

fn find(str id) int {
   "Row index of an option id (-1 if none)."
   def list t=_table()
   for i in range(t.len) { if to_str(t[i][0])==id { return i } }
   -1
}

fn tab_rows(int tab) list {
   "Option ids on a tab, in order."
   mut list out=[]
   for r in _table() { if int(r[1])==tab { out=out.append(to_str(r[0])) } }
   out
}

fn row_spec(str id) list {
   def int i=find(id)
   i<0 ? [] : _table()[i]
}

fn kind(str id) str { def list r=row_spec(id) r.len>0 ? to_str(r[3]) : "" }

fn label(str id) str { def list r=row_spec(id) r.len>0 ? to_str(r[2]) : "" }

fn describe(str id) str {
   if id=="aa" && _gl_aa() { return "FXAA smooths scene edges before the HUD is drawn." }
   if id=="aa" && !aa_available() { return "The multisampled window already smooths edges. NY_UI_MSAA=1 allows FXAA and TAA." }
   def list r=row_spec(id)
   r.len>0 ? to_str(r[4]) : ""
}

fn _items(str id) list {
   if id=="aa" && _gl_aa() { return ["Off","FXAA"] }
   def list r=row_spec(id)
   r.len>0 && is_list(r[5]) ? r[5] : []
}

fn _gl_aa() bool { gfx.get_active_backend()==gfx.BACKEND_GL && !gl_state._soft_enabled() && gl_resolve.samples()<=1 }

fn aa_available() bool { _gl_aa() || fxaa.supported() || taa.supported() }

fn frame_cap_ns() int {
   "Selected frame period, or zero for unlimited."
   def int cap=int(_CAPS.get(int(value("frame_cap")),0))
   cap>0 ? 1000000000/cap : 0
}

;; Values the runtime applies itself, and the menu's own.
mut dict _local={"look":1.0,"fov":75.0,"window":0.0,"vsync":0.0,"frame_cap":0.0,"perf":0.0,"motion":-1.0,"time":0.0,"day_length":0.0}
mut int _rev=0
mut int _grev=0

fn revision() int { "Bumped by every change (the runtime re-applies its own values)." _rev }

fn graphics_revision() int { "Bumped by a change that alters the rendered image." _grev }

fn ui_motion() bool {
   if float(_local["motion"])<0.0 { _local["motion"]=cmn.env_trim("NY_UI_MOTION")=="0" ? 0.0 : 1.0 }
   float(_local["motion"])>0.5
}

fn _b(bool on) f64 { on ? 1.0 : 0.0 }

fn _near(list values,f64 v) int {
   mut int best=0
   for i in range(values.len) { if abs(float(values[i])-v)<abs(float(values[best])-v) { best=i } }
   best
}

fn value(str id) f64 {
   "The current value of an option (toggle 0/1, choice index, range value)."
   if _local.contains(id) {
      if id=="motion" { return _b(ui_motion()) }
      return float(_local[id])
   }
   if id=="preset" { return float(preset_index()) }
   if id=="renderer" { return float(_renderer_req>=0 ? _renderer_req : (gfx.get_active_backend()==gfx.BACKEND_GL ? 1 : 0)) }
   if id=="shadows" { return lighting.shadows ? float(lighting.shadow_mode+1) : 0.0 }
   if id=="shadow_soft" { return float(_near(_SOFT,lighting.sun_diameter)) }
   if id=="ao" { return lighting.contact>0.0 ? float(lighting.ao_mode+1) : 0.0 }
   if id=="gi" { return float(_near(_GI,lighting.indirect)) }
   if id=="reflections" { return _b(lighting.reflections) }
   if id=="aa" { return taa.requested() ? (_gl_aa() ? 1.0 : 2.0) : (fxaa.requested() ? 1.0 : 0.0) }
   if id=="bloom" { return lighting.bloom }
   if id=="dof" { return _b(dof.requested()) }
   if id=="effects" { return tuning.fx_scale }
   if id=="tone" { return float(lighting.tone) }
   if id=="exposure" { return lighting.exposure }
   if id=="fps" { return _b(tuning.show_fps) }
   if id=="look_y" { return tuning.mouse_y }
   if id=="invert_mouse" { return _b(tuning.mouse_invert) }
   if id=="pad_look" { return tuning.pad_look }
   if id=="deadzone" { return pad.deadzone() }
   if id=="invert" { return _b(tuning.pad_invert) }
   if id=="rumble" { return tuning.pad_rumble }
   if id=="triggers" { return _b(tuning.pad_triggers) }
   if id=="volume" { return tuning.mix_gain }
   if id=="ambience" { return tuning.ambience_gain }
   if id=="effects_volume" { return tuning.effects_gain }
   if id=="camera" { return _b(tuning.third_person) }
   if id=="shake" { return tuning.camera_shake }
   if id=="speed_fov" { return tuning.speed_fov }
   if id=="sway" { return _b(tuning.hud_sway) }
   if id=="speed_lines" { return _b(tuning.speed_lines) }
   if id=="reticle_scale" { return tuning.reticle_scale }
   if id=="crosshair" { return _b(tuning.show_reticle) }
   if id=="compass" { return _b(tuning.show_compass) }
   if id=="sentries" { return _b(tuning.sentries) }
   0.0
}

;; Renderer the player picked but the process is not running yet (-1 = none).
mut int _renderer_req= -1

fn renderer_switch() str {
   "\"gl\" or \"vk\" when the Renderer option asks for the other backend, else \"\" (the runtime relaunches)."
   _renderer_req<0 ? "" : (_renderer_req==1 ? "gl" : "vk")
}

fn _surface(bool cast,f64 ao,f64 glow,int curve,f64 ev) bool {
   lighting.set_surface(lighting.display,curve,ev,cast,ao,glow)
}

fn _set_raw(str id,f64 v) bool {
   ;; Clamped, validated writes into the live knobs.
   def bool on=v>0.5
   def int n=int(floor(v+0.5))
   if _local.contains(id) {
      if float(_local[id])==v { return false }
      _local[id]=v
      if id=="time" || id=="day_length" { daylight.configure(float(_HOURS[int(value("time"))]),float(_DAYS[int(value("day_length"))])) }
      return true
   }
   if id=="renderer" {
      def int cur=gfx.get_active_backend()==gfx.BACKEND_GL ? 1 : 0
      def int want=n==1 ? 1 : 0
      def int before=_renderer_req
      _renderer_req=want==cur ? -1 : want
      return _renderer_req!=before
   }
   if id=="shadows" {
      mut bool c=_surface(n>0,lighting.contact,lighting.bloom,lighting.tone,lighting.exposure)
      if n>0 && lighting.set_shadow_mode(n-1) { c=true }
      return c
   }
   if id=="shadow_soft" { return lighting.set_sun_diameter(float(_SOFT[n])) }
   if id=="ao" {
      mut bool c=_surface(lighting.shadows,n>0 ? (lighting.contact>0.0 ? lighting.contact : 1.0) : 0.0,lighting.bloom,lighting.tone,lighting.exposure)
      if n>0 && lighting.set_ao_mode(n-1) { c=true }
      return c
   }
   if id=="gi" { return lighting.set_indirect(float(_GI[n]),lighting.radius) }
   if id=="reflections" { return lighting.set_reflections(on) }
   if id=="aa" {
      def bool a=fxaa.set_enabled(n==1)
      def bool b=taa.set_enabled(n==2)
      return a || b
   }
   if id=="bloom" { return _surface(lighting.shadows,lighting.contact,v,lighting.tone,lighting.exposure) }
   if id=="dof" { return dof.set_enabled(on) }
   if id=="effects" {
      if tuning.fx_scale==v { return false }
      tuning.configure(tuning.auto_rise,tuning.always_health,tuning.rest_time,tuning.reset_delay,tuning.swim_speed,tuning.wall_time,
         tuning.scope_zoom,tuning.ridge_zoom,tuning.hook_range,tuning.mix_gain,v)
      return true
   }
   if id=="tone" { return _surface(lighting.shadows,lighting.contact,lighting.bloom,n,lighting.exposure) }
   if id=="exposure" { return _surface(lighting.shadows,lighting.contact,lighting.bloom,lighting.tone,v) }
   def f64 before=value(id)
   if before==v { return false }
   if id=="fps" { tuning.fps_configure(on) }
   elif id=="look_y" { tuning.view_configure(v,tuning.mouse_invert,tuning.camera_shake,tuning.speed_fov,tuning.third_person) }
   elif id=="invert_mouse" { tuning.view_configure(tuning.mouse_y,on,tuning.camera_shake,tuning.speed_fov,tuning.third_person) }
   elif id=="shake" { tuning.view_configure(tuning.mouse_y,tuning.mouse_invert,v,tuning.speed_fov,tuning.third_person) }
   elif id=="speed_fov" { tuning.view_configure(tuning.mouse_y,tuning.mouse_invert,tuning.camera_shake,v,tuning.third_person) }
   elif id=="camera" { tuning.view_configure(tuning.mouse_y,tuning.mouse_invert,tuning.camera_shake,tuning.speed_fov,on) }
   elif id=="pad_look" { tuning.pad_configure(v,tuning.pad_curve,tuning.pad_boost,tuning.pad_ads,tuning.pad_invert) }
   elif id=="invert" { tuning.pad_configure(tuning.pad_look,tuning.pad_curve,tuning.pad_boost,tuning.pad_ads,on) }
   elif id=="deadzone" { pad.set_deadzone(v) }
   elif id=="rumble" { tuning.rumble_configure(v,tuning.pad_triggers) }
   elif id=="triggers" { tuning.rumble_configure(tuning.pad_rumble,on) }
   elif id=="volume" { tuning.mix_configure(v,tuning.ambience_gain,tuning.effects_gain) }
   elif id=="ambience" { tuning.mix_configure(tuning.mix_gain,v,tuning.effects_gain) }
   elif id=="effects_volume" { tuning.mix_configure(tuning.mix_gain,tuning.ambience_gain,v) }
   elif id=="sway" { tuning.hud_configure(on,tuning.speed_lines,tuning.show_reticle) }
   elif id=="speed_lines" { tuning.hud_configure(tuning.hud_sway,on,tuning.show_reticle) }
   elif id=="reticle_scale" { tuning.reticle_configure(v) }
   elif id=="crosshair" { tuning.hud_configure(tuning.hud_sway,tuning.speed_lines,on) }
   elif id=="compass" { tuning.compass_configure(on) }
   elif id=="sentries" { tuning.sentries_configure(on) }
   else { return false }
   value(id)!=before
}

fn _graphic(str id) bool {
   id=="shadows" || id=="shadow_soft" || id=="ao" || id=="gi" || id=="reflections" || id=="aa" || id=="bloom" ||
   id=="dof" || id=="tone" || id=="exposure" || id=="time" || id=="day_length" || id=="preset"
}

fn _clamp(str id,f64 v) f64 {
   def list r=row_spec(id)
   if r.len==0 { return v }
   def str k=to_str(r[3])
   if k=="toggle" { return v>0.5 ? 1.0 : 0.0 }
   if k=="choice" {
      def int n=to_str(r[0])=="preset" ? 4 : _items(id).len
      mut f64 i=floor(v+0.5)
      if i<0.0 { i=0.0 }
      if i>float(n-1) { i=float(n-1) }
      return i
   }
   if k=="range" {
      def f64 lo=float(r[6]),hi=float(r[7])
      return v<lo ? lo : (v>hi ? hi : v)
   }
   v
}

;; [shadows, softness, occlusion, illumination, reflections, AA, effects]
def list _PRESET_VALUES=[[0.0,0.0,0.0,0.0,0.0,0.0,0.5],[2.0,0.0,1.0,0.0,0.0,1.0,1.0],
   [2.0,1.0,3.0,1.0,0.0,1.0,1.0],[2.0,1.0,3.0,2.0,1.0,2.0,1.5]]
def list _PRESET_KEYS=["shadows","shadow_soft","ao","gi","reflections","aa","effects"]

fn preset_index() int {
   "The quality preset the graphics match (4: Custom)."
   for p in range(_PRESET_VALUES.len) {
      mut bool same=true
      for i in range(_PRESET_KEYS.len) {
         def str id=to_str(_PRESET_KEYS[i])
         if id=="aa" && !aa_available() { continue }
         if abs(value(id)-_clamp(id,float(_PRESET_VALUES[p][i])))>0.001 { same=false }
      }
      if same { return p }
   }
   4
}

fn change(str id,f64 value) bool {
   "Set an option (clamped) and apply it live. True when anything changed."
   if find(id)<0 || kind(id)=="run" { return false }
   def f64 v=_clamp(id,value)
   mut bool changed=false
   if id=="preset" {
      def int p=int(v)
      if p>=4 { return false }
      for i in range(_PRESET_KEYS.len) {
         def str k=to_str(_PRESET_KEYS[i])
         if k=="aa" && !aa_available() { continue }
         if _set_raw(k,_clamp(k,float(_PRESET_VALUES[p][i]))) { changed=true }
      }
   } else { changed=_set_raw(id,v) }
   if changed {
      _rev+=1
      if _graphic(id) || id=="effects" { _grev+=1 }
   }
   changed
}

fn step(str id,int dir) bool {
   "Left (-1) or Right (+1) on a row: toggles flip, choices cycle, ranges move one step."
   def list r=row_spec(id)
   if r.len==0 { return false }
   def str k=to_str(r[3])
   def f64 v=value(id)
   if k=="toggle" { return change(id,v>0.5 ? 0.0 : 1.0) }
   if k=="choice" {
      ;; Custom is where the preset lands, never a step target.
      def int n=id=="preset" ? 4 : _items(id).len
      if n<=0 { return false }
      mut int i=int(v)+dir
      if id=="preset" && int(v)>=4 { i=dir>0 ? 0 : 3 }
      if id=="aa" && !aa_available() { return false }
      i=(i%n+n)%n
      return change(id,float(i))
   }
   if k=="range" {
      def f64 unit=float(r[8])
      return change(id,floor((v+float(dir)*unit)/unit+0.5)*unit)
   }
   false
}

fn _short(f64 v) str {
   ;; 0.25 -> "0.25", 0.5 -> "0.5", 2 -> "2".
   def int q=int(floor(v*100.0+0.5))
   def int whole=q/100,rem=q%100
   if rem==0 { return to_str(whole) }
   if rem%10==0 { return to_str(whole)+"."+to_str(rem/10) }
   to_str(whole)+"."+(rem<10 ? "0" : "")+to_str(rem)
}

fn _pct(f64 v) str { to_str(int(floor(v*100.0+0.5)))+"%" }

fn shown(str id) str {
   "The value as the menu shows it."
   def list r=row_spec(id)
   if r.len==0 { return "" }
   def str k=to_str(r[3])
   def f64 v=value(id)
   if k=="run" { return "" }
   if k=="toggle" { return v>0.5 ? "On" : "Off" }
   if k=="choice" {
      if id=="aa" && !aa_available() { return "Unavailable" }
      def list items=_items(id)
      def int i=int(v)
      return i>=0 && i<items.len ? to_str(items[i]) : ""
   }
   if id=="fov" { return to_str(int(floor(v+0.5)))+" deg" }
   if id=="pad_look" { return to_str(int(floor(v+0.5)))+" deg/s" }
   if id=="exposure" { return (v>0.0005 ? "+" : (v< -0.0005 ? "-" : ""))+_short(abs(v))+" EV" }
   _pct(v)
}

fn fraction(str id) f64 {
   "Where a range value sits between its ends (0..1), or -1 for other kinds."
   def list r=row_spec(id)
   if r.len==0 || to_str(r[3])!="range" { return -1.0 }
   def f64 lo=float(r[6]),hi=float(r[7])
   hi>lo ? (value(id)-lo)/(hi-lo) : 0.0
}

;; ---- Defaults and the options file -----------------------------------------
mut dict _defaults={}
mut bool _captured=false

fn seed(str id,f64 v) {
   "The runtime's starting value of one of its own options (before capture_defaults)."
   if _local.contains(id) { _local[id]=v }
}

fn capture_defaults() {
   "Remember every current value as its default (once, before the saved file applies)."
   if _captured { return }
   _captured=true
   for r in _table() {
      def str id=to_str(r[0])
      if to_str(r[3])!="run" && id!="preset" { _defaults[id]=value(id) }
   }
}

fn defaults_ready() bool { _captured }

fn default_of(str id) f64 { float(_defaults.get(id,value(id))) }

fn reset_tab(int tab) bool {
   "Restore one tab's options to their defaults."
   mut bool changed=false
   for id in tab_rows(tab) {
      def str k=to_str(id)
      if _defaults.contains(k) && change(k,float(_defaults[k])) { changed=true }
   }
   changed
}

fn reset_all() bool {
   mut bool changed=false
   for t in range(TABS.len) { if reset_tab(t) { changed=true } }
   changed
}

fn _number(f64 v) str {
   ;; Short, exact enough for the file: three decimals, no exponent.
   def bool neg=v<0.0
   def int q=int(floor(abs(v)*1000.0+0.5))
   mut str frac=to_str(q%1000)
   while frac.len<3 { frac="0"+frac }
   (neg ? "-" : "")+to_str(q/1000)+"."+frac
}

fn lines() str {
   "`opt.<id>=<value>` lines for every option away from its default."
   mut str t=""
   for r in _table() {
      def str id=to_str(r[0])
      if to_str(r[3])=="run" || id=="preset" || id=="renderer" { continue }
      def f64 v=value(id)
      if _captured && _defaults.contains(id) && abs(float(_defaults[id])-v)<0.0005 { continue }
      t=t+"opt."+id+"="+_number(v)+"\n"
   }
   t
}

fn _decimal(str value) bool {
   ;; An optional minus, digits and at most one dot; short values only.
   if value.len==0 || value.len>24 { return false }
   mut bool dot=false
   mut int digits=0
   for i in range(value.len) {
      def int c=str.byte_at(value,i)
      if c==45 && i==0 { continue }
      if c==46 && !dot { dot=true continue }
      if c<48 || c>57 { return false }
      digits+=1
   }
   digits>0
}

mut int _saved=0

fn saved_count() int { "Options applied from the file by parse_line." _saved }

fn parse_line(str k,str v) bool {
   "Apply one `opt.<id>=<value>` entry; damaged or unknown entries are ignored."
   if !str.startswith(k,"opt.") { return false }
   def str id=str.str_slice(k,4,k.len)
   if find(id)<0 || kind(id)=="run" || id=="preset" || id=="renderer" || !_decimal(v) { return false }
   _=change(id,str.atof(v))
   _saved+=1
   true
}
