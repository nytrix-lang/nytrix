;; The pause menu's Options: one table of settings in seven tabs. Style and
;; Image list the knobs of effects/style.ny. Every row
;; reads and writes a live knob (lighting, the scene effects, practice
;; tuning, the pad, the clock), so a change shows on the next frame. The
;; runtime owns a few values itself (look speed, field of view, window,
;; VSync, frame cap, performance overlay) and reads them back from here.
;; All values are numbers: a toggle is 0 or 1, a choice its index. The
;; options file stores only values that differ from the defaults, captured
;; once before the saved file applies, so a device's own look (plain on a
;; CPU rasterizer, the game look on a GPU) stays the default.
module core.os.render.viewer.engine.ui.options(TABS,item_names,render_choices,render_available,tab_rows,row_spec,land_command,find,kind,label,describe,search,value,change,step,shown,fraction,
   seed,capture_defaults,defaults_ready,default_of,reset_tab,reset_all,lines,json,parse_line,saved_count,ui_motion,revision,graphics_revision,
   preset_index,PRESETS,aa_available,renderer_switch,clear_renderer_switch,frame_cap_ns)
use core
use core.math (floor)
use core.str as str
use core.common as cmn
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.backend.vk.effects.fxaa as fxaa
use core.os.render.backend.gl.state as gl_state
use core.os.render.backend.gl.resolve as gl_resolve
use core.os.render.backend.vk.effects.temporal as taa
use core.os.render.backend.vk.effects.dof as dof
use core.os.render.backend.vk.renderer as vk_pass
use core.os.render.viewer.engine.world.player.practice as tuning
use core.os.render.viewer.engine.world.player.pad as pad
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.graphics.voxel.terrain as terrain
use core.os.render.viewer.graphics.environment.moods as moods
use core.os.render.viewer.graphics.effects.style as style
use core.os.render as gfx

def list TABS=["Display","Graphics","Style","Image","Controls","Audio","Gameplay","World"]
def list PRESETS=["Low","Medium","High","Ultra","Custom"]
def list _HOURS=[-1.0,6.0,9.0,12.5,16.0,19.5,23.0]
def list _DAYS=[-1.0,0.0,12.0,48.0,96.0]
def list _CAPS=[0.0,30.0,60.0,90.0,120.0,144.0,165.0,180.0,240.0,360.0]
def list _SOFT=[0.0,lighting.NATURAL_SUN,2.0]
def list _GI=[0.0,0.45,0.9]

;; [id, tab, label, kind, description, items or minimum, maximum, step].
;; kind: "toggle", "choice", "range" or "run" (a row that opens a page).
mut list _rows=[]

fn _tint_names() list {
   mut list out=[]
   for t in lighting.SUN_TINTS() { out=out.append(to_str(t[0])) }
   out
}

fn _weather_names() list {
   mut list out=[]
   for k in weather.KINDS() { out=out.append(to_str(k[0])) }
   out.append("Custom")
}

;; Rows that set many others at once; their last item is a mix of one's own.
fn _whole(str id) bool { id=="fx_look" || id=="weather" || id=="mood" }

fn _table() list {
   if _rows.len>0 { return _rows }
   _rows=[
      ["window",0,"Window mode","choice","Play in a window or fill the screen.",["Windowed","Fullscreen"],0.0,0.0],
      ["vsync",0,"VSync","toggle","Wait for the display refresh: no tearing, a little more input latency.",[],0.0,0.0],
      ["frame_cap",0,"Frame-rate limit","choice","Cap the frame rate to save power and keep fans quiet.",["Unlimited","30 fps","60 fps","90 fps","120 fps","144 fps","165 fps","180 fps","240 fps","360 fps"],0.0,0.0],
      ["fov",0,"Field of view","range","Horizontal view angle in play. Wider sees more; narrower magnifies.",[],50.0,120.0,5.0],
      ["fps",0,"Frame-rate counter","toggle","A small frame-rate readout in the top-left corner.",[],0.0,0.0],
      ["renderer",0,"Renderer","choice","Vulkan or OpenGL. The window reopens on the new renderer with your settings.",["Vulkan","OpenGL"],0.0,0.0],
      ["perf",0,"Performance overlay","choice","The F3 live view: frame timing, CPU and renderer counters.",["Off","Overview","Frame graph","CPU breakdown","Renderer","Scene","All","System"],0.0,0.0],
      ["motion",0,"Menu animation","toggle","Fade and rise menus in and out.",[],0.0,0.0],
      ["copy_json",0,"Copy settings as JSON","run","Copy every current setting to the clipboard as JSON.",[],0.0,0.0],
      ["preset",1,"Quality preset","choice","Sets shadows, anti-aliasing and effects at once. Screen-space effects stay off: turn them on below.",PRESETS,0.0,0.0],
      ["aa",1,"Anti-aliasing","choice","Smooths jagged edges. Smooth FXAA is the default on Vulkan. TAA uses frame history.",["Off","FXAA","TAA"],0.0,0.0],
      ["msaa",1,"MSAA","choice","Multisample anti-aliasing samples. Changing it restarts the game to rebuild the renderer.",["Off","2x","4x","8x"],0.0,0.0],
      ["tex_filter",1,"Texture filter","choice","Nearest keeps textures crisp; Linear smooths them. Changing it restarts the renderer.",["Nearest","Linear"],0.0,0.0],
      ["fxaa_edges",1,"FXAA edges","choice","Vulkan FXAA. Higher sensitivity catches faint edges and thin highlights.",["Crisp","Balanced","Smooth"],0.0,0.0],
      ["taa_motion",1,"TAA response","choice","Vulkan TAA. Responsive reduces trails in motion. Stable favors still shots.",["Responsive","Balanced","Stable"],0.0,0.0],
      ["taa_detail",1,"TAA sharpness","range","Recover fine detail after temporal filtering on Vulkan.",[],0.0,1.0,0.05],
      ["shadows",1,"Shadows","choice","Sun shadows. Cascades keep near shadows sharp; VSM blurs their edges.",["Off","Single map","Cascaded","Cascaded VSM"],0.0,0.0],
      ["shadow_soft",1,"Shadow softness","choice","Crisp edges, or penumbrae that widen with distance from the caster.",["Crisp","Natural","Soft"],0.0,0.0],
      ["shadow_detail",1,"Shadow detail","choice","Size of the sun's shadow maps. Higher is sharper and takes more video memory.",["Window","2K","3K","4K"],0.0,0.0],
      ["contact_rays",1,"Ray-traced contacts","choice","Trace short rays toward the sun in screen space. Requires sun shadows.",lighting.RAY_LEVELS,0.0,0.0],
      ["ao",1,"Ambient occlusion","choice","Darkens creases and contact points. GTAO is the most accurate.",["Off","SSAO","HBAO","GTAO"],0.0,0.0],
      ["ao_gain",1,"Occlusion strength","range","Intensity of contact shade. Zero turns occlusion off.",[],0.0,2.0,0.05],
      ["gi",1,"Global illumination","choice","Sunlight bouncing off surfaces into shade.",["Off","Low","High"],0.0,0.0],
      ["light_radius",1,"Occlusion radius","range","Distance searched for nearby occluders and bounced light.",[],0.02,1.0,0.02],
      ["reflections",1,"Reflections","toggle","Screen-space reflections on glossy floors, water and metal.",[],0.0,0.0],
      ["bloom",1,"Bloom","range","Glow around lamps, muzzle flashes and the sun.",[],0.0,1.0,0.05],
      ["dof",1,"Depth of field","toggle","Blur what is far from the focus point.",[],0.0,0.0],
      ["lens_focus",1,"Focus distance","range","Depth of field on Vulkan. Zero follows the centre of the frame.",[],0.0,50.0,0.5],
      ["lens_blur",1,"Lens blur","range","Strength of out-of-focus blur with Vulkan depth of field.",[],0.25,2.0,0.05],
      ["effects",1,"Effects density","range","Sparks, smoke and debris particles.",[],0.0,1.5,0.25],
      ["tone",1,"Tone mapping","choice","How bright light is mapped to the screen.",lighting.TONES,0.0,0.0],
      ["exposure",1,"Brightness","range","Exposure in stops: raise it if the image is too dark.",[],-2.0,2.0,0.25],
      ["mood",1,"Atmosphere","choice","Hour, weather and colours in one step. Everything it sets can be changed after.",moods.names(),0.0,0.0],
      ["time",1,"Time of day","choice","The hour the island's clock starts from.",["Scene default","Dawn","Morning","Noon","Afternoon","Dusk","Night"],0.0,0.0],
      ["day_length",1,"Day cycle","choice","How fast the sun moves: real minutes per day, or frozen.",["Scene default","Frozen","12 minutes","48 minutes","96 minutes"],0.0,0.0],
      ["daylight",1,"Daylight strength","range","How strongly the sun and the moon light the land.",[],0.0,3.0,0.1],
      ["night",1,"Night brightness","range","How far the eye opens in the dark, in stops.",[],0.0,3.0,0.1],
      ["sun_hand",1,"Sun by hand","toggle","Take the sun off its clock and place it yourself with the rows below.",[],0.0,0.0],
      ["sun_turn",1,"Sun direction","range","Compass direction of a sun placed by hand.",[],-180.0,180.0,5.0],
      ["sun_height",1,"Sun height","range","Height of a sun placed by hand, in degrees over the horizon.",[],0.0,90.0,2.5],
      ["sun_power",1,"Sun strength","range","Strength of a sun placed by hand.",[],0.0,12.0,0.25],
      ["sun_tint",1,"Sun colour","choice","Colour of a sun placed by hand.",_tint_names(),0.0,0.0],
      ["weather",1,"Weather","choice","Clouds, wind, rain and haze in one step.",_weather_names(),0.0,0.0],
      ["clouds",1,"Cloud coverage","range","Base cloud amount before local weather arrives.",[],0.0,1.0,0.05],
      ["wind",1,"Wind speed","range","Rate of cloud movement and wave animation.",[],0.0,4.0,0.1],
      ["fronts",1,"Moving weather","toggle","Allow storm cells to drift between valleys.",[],0.0,0.0],
      ["falling",1,"What falls","choice","Rain or snow from heavy cloud in the block world, or what each height and land asks for.",weather.FALLS,0.0,0.0],
      ["w_style",7,"Style","choice","Blocks, or natural land with painted trees. One world in two looks.",terrain.STYLES,0.0,0.0],
      ["w_shape",7,"Landscape","choice","Which country is made. Flat is an empty plane for building models.",terrain.SHAPES,0.0,0.0],
      ["w_seed",7,"Seed","range","Every number is another world. 0 is the original.",[],0.0,999.0,1.0],
      ["w_relief",7,"Mountain height","range","Scale of the whole relief.",[],0.3,2.0,0.1],
      ["w_woods",7,"Trees","range","How densely the woods stand.",[],0.0,2.0,0.1],
      ["w_islands",7,"Floating islands","toggle","Islands in the sky with their streams and falls.",[],0.0,0.0],
      ["w_caves",7,"Caves","toggle","Tunnels, halls and crystal caves in the rock.",[],0.0,0.0],
      ["w_sculpt",7,"Model studio","run","An empty plane, blocks, mirror and undo: build a model and export it.",[],0.0,0.0],
      ["w_mirror",7,"Mirror strokes","toggle","Repeat every stroke on the other side of the plane x = 0.",[],0.0,0.0],
      ["w_undo",7,"Undo last stroke","run","Also Ctrl+Z in play. Ctrl+Y does it again.",[],0.0,0.0],
      ["w_export",7,"Export model","run","Save everything built here as a GLB file.",[],0.0,0.0],
      ["fog",1,"Voxel haze","choice","Atmospheric perspective over distant terrain.",["Clear","Natural","Misty","Dense"],0.0,0.0],
      ["spectral",1,"Ocean spectrum","toggle","Add four FFT wave scales to voxel water.",[],0.0,0.0],
      ["waves",1,"Sea swell","range","Height of the waves around the island, over what the wind raises.",[],0.0,3.0,0.1],
      ["foam",1,"Shore foam","toggle","Animate broken foam around voxel shores and rocks.",[],0.0,0.0],
      ["bindings",4,"Key bindings","run","Rebind keyboard keys and controller buttons.",[],0.0,0.0],
      ["guide",4,"Controls guide","run","Every key and button in one list.",[],0.0,0.0],
      ["look",4,"Mouse sensitivity","range","How far the view turns per mouse movement.",[],0.2,3.0,0.1],
      ["look_y",4,"Vertical sensitivity","range","Vertical look speed relative to horizontal.",[],0.5,2.0,0.1],
      ["mouse_ads",4,"Mouse aiming speed","range","Mouse speed at full aim, before the scope zoom adjustment.",[],0.2,1.0,0.05],
      ["invert_mouse",4,"Invert mouse Y","toggle","Moving the mouse forward looks down.",[],0.0,0.0],
      ["pad_look",4,"Controller look speed","range","Turn rate at full stick tilt, in degrees per second.",[],80.0,400.0,10.0],
      ["deadzone",4,"Stick dead zone","range","Stick travel ignored around the centre. Raise it if the view drifts.",[],0.04,0.30,0.02],
      ["invert",4,"Invert controller Y","toggle","Pushing the look stick forward looks down.",[],0.0,0.0],
      ["rumble",4,"Vibration","range","Controller rumble strength. 0% turns it off.",[],0.0,2.0,0.1],
      ["triggers",4,"Adaptive triggers","toggle","Trigger resistance on a DualSense.",[],0.0,0.0],
      ["trigger_gain",4,"Trigger strength","range","Adaptive trigger resistance strength on a DualSense. Lower is subtler; 0% releases the springs.",[],0.0,1.0,0.05],
      ["trigger_feel",4,"Trigger feel","choice","How adaptive triggers respond: Soft is a gentle ramp, Standard keeps the sear, Firm has the strongest break.",["Soft","Standard","Firm"],0.0,0.0],
      ["legend",4,"Controller icons","choice","Choose the face buttons shown in play prompts.",["Auto","PlayStation","Xbox"],0.0,0.0],
      ["pad_curve",4,"Stick response","range","Higher values make small movements more precise.",[],1.0,3.0,0.1],
      ["pad_ads",4,"Controller aiming speed","range","Fraction of turn speed when looking down sights.",[],0.25,1.0,0.05],
      ["pad_boost",4,"Turn boost","range","Extra speed at full stick travel.",[],0.0,1.0,0.05],
      ["pad_vertical",4,"Controller vertical speed","range","Vertical stick speed relative to horizontal turning.",[],0.4,1.4,0.05],
      ["wheel_curve",4,"Steering response","range","Higher values soften steering near the centre of the stick.",[],1.0,2.4,0.1],
      ["pedal_dead",4,"Pedal dead zone","range","Trigger travel ignored before the throttle and brake engage.",[],0.0,0.3,0.025],
      ["volume",5,"Master volume","range","Overall game volume.",[],0.0,1.0,0.05],
      ["ambience",5,"Ambience","range","Wind, surf and birds, relative to the master volume.",[],0.0,1.0,0.05],
      ["effects_volume",5,"Effects","range","Footsteps, impacts and weapons, relative to the master volume.",[],0.0,1.0,0.05],
      ["camera",6,"Starting camera","choice","The view play starts in. F5 still cycles views.",["First person","Third person"],0.0,0.0],
      ["shake",6,"Camera shake","range","How far recoil kicks the view.",[],0.0,1.5,0.25],
      ["speed_fov",6,"Speed field of view","range","The view widens when sprinting and sliding.",[],0.0,1.5,0.25],
      ["sway",6,"HUD sway","toggle","The HUD lags a little behind turns and jumps.",[],0.0,0.0],
      ["speed_lines",6,"Speed lines","toggle","Streaks at the screen edges at high speed.",[],0.0,0.0],
      ["crosshair",6,"Crosshair","toggle","The aim reticle at the screen centre.",[],0.0,0.0],
      ["reticle_mode",6,"Crosshair style","choice","Choose moving ticks, a fixed sight, a dot or a clear upper sight line.",["Dynamic","Fixed","Dot","T shape"],0.0,0.0],
      ["marker_mode",6,"Hit confirmation","choice","Show hits at the sight. Headshots get a second pair of ticks.",["Off","Color","Monochrome"],0.0,0.0],
      ["reticle_scale",6,"Crosshair size","range","Scale the crosshair and hit markers independently of the HUD.",[],0.65,1.6,0.05],
      ["compass",6,"Compass","toggle","The bearing strip at the top of the screen.",[],0.0,0.0],
      ["tips",6,"Attachment hint","toggle","Show the fitting shortcut when carrying a firearm.",[],0.0,0.0],
      ["auto_rise",6,"Automatic recovery","toggle","Stand after the body settles and there is room above.",[],0.0,0.0],
      ["rest_time",6,"Recovery delay","range","Time at rest before automatic recovery.",[],0.25,3.0,0.05],
      ["always_health",6,"Always show health","toggle","Keep full health visible outside combat.",[],0.0,0.0],
      ["swim_speed",6,"Swimming speed","range","Movement speed in the water.",[],0.5,2.0,0.1],
      ["wall_time",6,"Wall run duration","range","Maximum time spent running along a wall.",[],0.5,3.0,0.1],
      ["hook_range",6,"Grapple range","range","Maximum distance to the hook anchor.",[],5.0,150.0,5.0],
      ["sentries",6,"Sentries fire","toggle","Sentries in the drill yard shoot at you.",[],0.0,0.0]]
   ;; A look sets many knobs at once, so it stands first and loads first.
   _rows=_rows.append(["fx_look",2,"Look","choice","A finished style in one step. Every knob below stays yours to change.",style.LOOKS(),0.0,0.0,0.0])
   for r in style.rows() { _rows=_rows.append(["fx_"+to_str(r[0]),2+int(r[1]),r[2],r[3],r[4],r[5],r[6],r[7],r[8]]) }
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
   for r in _table() {
      if int(r[1])!=tab { continue }
      def id=to_str(r[0])
      if id=="fxaa_edges" && !fxaa.supported() { continue }
      if (id=="taa_motion" || id=="taa_detail") && !taa.supported() { continue }
      if (id=="lens_focus" || id=="lens_blur") && !dof.supported() { continue }
      out=out.append(id)
   }
   out
}

fn row_spec(str id) list {
   def int i=find(id)
   i<0 ? [] : _table()[i]
}

fn search(str query) list {
   "Option ids matching every word of `query` (case-insensitive) in the label, description, tab or id, in tab order."
   def str q=str.lower(str.strip(query))
   def list words=q.len==0 ? [] : str.split(q," ")
   mut list out=[]
   for t in range(TABS.len) {
      for id0 in tab_rows(t) {
         def str id=to_str(id0)
         if words.len==0 { out=out.append(id) continue }
         def str hay=str.lower(to_str(TABS[t])+" "+label(id)+" "+describe(id)+" "+id)
         mut bool ok=true
         for w in words {
            def str word=to_str(w)
            if word.len>0 && str.find(hay,word)<0 { ok=false break }
         }
         if ok { out=out.append(id) }
      }
   }
   out
}

fn kind(str id) str { def list r=row_spec(id) r.len>0 ? to_str(r[3]) : "" }

fn label(str id) str { def list r=row_spec(id) r.len>0 ? to_str(r[2]) : "" }

fn describe(str id) str {
   if id=="shadows" && gfx.get_active_backend()==gfx.BACKEND_GL { return "OpenGL uses cascaded sun shadows. Adjust their edges with Shadow softness." }
   if id=="aa" && _gl_aa() { return "FXAA smooths scene edges before the HUD is drawn." }
   if id=="aa" && !aa_available() { return "The multisampled window already smooths edges. NY_UI_MSAA=1 allows FXAA and TAA." }
   def list r=row_spec(id)
   r.len>0 ? to_str(r[4]) : ""
}

fn _items(str id) list {
   if id=="aa" && (_gl_aa() || (fxaa.supported() && !taa.supported())) { return ["Off","FXAA"] }
   def list r=row_spec(id)
   r.len>0 && is_list(r[5]) ? r[5] : []
}

fn item_names(str id) list { "The words of a choice row, as this device offers them." _items(id) }

fn render_choices(str id) list {
   "Discrete render options shared by the editor and play menu."
   def r=row_spec(id)
   if r.len==0 || int(r[1])<1 || int(r[1])>3 { return [] }
   if r[3]=="toggle" { return ["Off","On"] }
   if r[3]!="choice" || id=="preset" { return [] }
   _items(id)
}

fn render_available(str id,int index) bool {
   if index<0 || index>=render_choices(id).len { return false }
   if id=="aa" { return aa_available() }
   if id=="taa_motion" { return taa.supported() }
   if id=="fxaa_edges" { return fxaa.supported() }
   if gfx.get_active_backend()==gfx.BACKEND_GL {
      if id=="shadows" { return index==0 || index==2 }
      if id=="shadow_detail" { return false }
   }
   true
}

fn _gl_aa() bool { gfx.get_active_backend()==gfx.BACKEND_GL && !gl_state._soft_enabled() && gl_resolve.samples()<=1 }

fn aa_available() bool { _gl_aa() || fxaa.supported() || taa.supported() }

fn frame_cap_ns() int {
   "Selected frame period, or zero for unlimited."
   def int cap=int(_CAPS.get(int(value("frame_cap")),0))
   cap>0 ? 1000000000/cap : 0
}

;; Values the runtime applies itself, and the menu's own.
mut dict _local={"mouse_ads":0.52,"pad_vertical":0.72,"wheel_curve":1.32,"pedal_dead":0.05,"look":1.0,"fov":120.0,"window":0.0,"vsync":0.0,"frame_cap":0.0,"perf":0.0,"motion":-1.0,"time":0.0,"day_length":0.0,"msaa":0.0,"tex_filter":0.0}
mut int _rev=0
mut int _grev=0

fn revision() int { "Bumped by every change (the runtime re-applies its own values)." _rev }

fn graphics_revision() int { "Bumped by a change that alters the rendered image." _grev }

fn ui_motion() bool {
   if float(_local["motion"])<0.0 { _local["motion"]=cmn.env_trim("NY_UI_MOTION")=="0" ? 0.0 : 1.0 }
   float(_local["motion"])>0.5
}

fn _styled(str id) bool { str.startswith(id,"fx_") }

fn _knob(str id) str { str.str_slice(id,3,id.len) }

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
   if _styled(id) { return id=="fx_look" ? float(style.look()) : style.value(_knob(id)) }
   if id=="mood" { return float(_mood_index()) }
   if id=="weather" { return float(weather.kind()) }
   if id=="falling" { return float(weather.falling) }
   if id=="waves" { return weather.waves }
   if id=="daylight" { return daylight.strength }
   if id=="night" { return daylight.night_lift }
   if id=="sun_hand" { return _b(lighting.override_sun) }
   if id=="sun_turn" { return lighting.azimuth }
   if id=="sun_height" { return lighting.elevation }
   if id=="sun_power" { return lighting.intensity }
   if id=="sun_tint" { return float(lighting.sun_tint()) }
   if id=="w_mirror" { return _b(terrain.block_mirror()) }
   if str.startswith(id,"w_") { return terrain.land_setting(str.str_slice(id,2,id.len)) }
   if id=="clouds" { return weather.coverage() }
   if id=="wind" { return weather.speed() }
   if id=="fronts" { return _b(weather.evolving()) }
   if id=="spectral" { return _b(weather.spectral) }
   if id=="foam" { return _b(weather.foam) }
   if id=="fog" { return float(weather.fog) }
   if id=="preset" { return float(preset_index()) }
   if id=="renderer" { return float(_renderer_req>=0 ? _renderer_req : (gfx.get_active_backend()==gfx.BACKEND_GL ? 1 : 0)) }
   if id=="shadows" {
      if !lighting.shadows { return 0.0 }
      return gfx.get_active_backend()==gfx.BACKEND_GL ? 2.0 : float(lighting.shadow_mode+1)
   }
   if id=="shadow_soft" { return float(_near(_SOFT,lighting.sun_diameter)) }
   if id=="shadow_detail" { return float(vk_pass.shadow_detail()) }
   if id=="contact_rays" { return float(lighting.contact_rays) }
   if id=="ao" { return lighting.contact>0.0 ? float(lighting.ao_mode+1) : 0.0 }
   if id=="gi" { return float(_near(_GI,lighting.indirect)) }
   if id=="reflections" { return _b(lighting.reflections) }
   if id=="fxaa_edges" { return float(fxaa.quality()) }
   if id=="taa_motion" { return float(taa.balance()) }
   if id=="taa_detail" { return taa.sharpen() }
   if id=="lens_focus" { return dof.focus_setting() }
   if id=="lens_blur" { return dof.aperture() }
   if id=="ao_gain" { return lighting.contact }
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
   if id=="trigger_gain" { return tuning.pad_trigger_gain }
   if id=="trigger_feel" { return float(tuning.pad_trigger_feel) }
   if id=="volume" { return tuning.mix_gain }
   if id=="ambience" { return tuning.ambience_gain }
   if id=="effects_volume" { return tuning.effects_gain }
   if id=="camera" { return _b(tuning.third_person) }
   if id=="shake" { return tuning.camera_shake }
   if id=="speed_fov" { return tuning.speed_fov }
   if id=="sway" { return _b(tuning.hud_sway) }
   if id=="light_radius" { return lighting.radius }
   if id=="legend" { return float(pad.legend) }
   if id=="pad_curve" { return tuning.pad_curve }
   if id=="pad_ads" { return tuning.pad_ads }
   if id=="pad_boost" { return tuning.pad_boost }
   if id=="tips" { return _b(tuning.show_tips) }
   if id=="auto_rise" { return _b(tuning.auto_rise) }
   if id=="rest_time" { return tuning.rest_time }
   if id=="always_health" { return _b(tuning.always_health) }
   if id=="swim_speed" { return tuning.swim_speed }
   if id=="wall_time" { return tuning.wall_time }
   if id=="hook_range" { return tuning.hook_range }
   if id=="speed_lines" { return _b(tuning.speed_lines) }
   if id=="reticle_mode" { return float(tuning.reticle_mode) }
   if id=="marker_mode" { return float(tuning.marker_mode) }
   if id=="reticle_scale" { return tuning.reticle_scale }
   if id=="crosshair" { return _b(tuning.show_reticle) }
   if id=="compass" { return _b(tuning.show_compass) }
   if id=="sentries" { return _b(tuning.sentries) }
   0.0
}

;; Renderer the player picked but the process is not running yet (-1 = none).
mut int _renderer_req= -1

fn clear_renderer_switch() { _renderer_req= -1 }

fn renderer_switch() str {
   "\"gl\" or \"vk\" when the Renderer option asks for the other backend, else \"\" (the runtime relaunches)."
   _renderer_req<0 ? "" : (_renderer_req==1 ? "gl" : "vk")
}

fn _surface(bool cast,f64 ao,f64 glow,int curve,f64 ev) bool {
   lighting.set_surface(lighting.display,curve,ev,cast,ao,glow)
}

fn _sun(bool on,f64 turn,f64 height,f64 power) bool {
   lighting.set_sun(on,turn,height,power,lighting.red,lighting.green,lighting.blue)
}

fn _rest_of(str id) f64 {
   ;; Where a mood leaves a setting it does not name.
   _styled(id) ? float(style.row(_knob(id))[9]) : 0.0
}

mut int _mood=0,_mood_a= -1,_mood_b= -1
mut f64 _mood_hour= -2.0

fn _mood_index() int {
   ;; Comparing every mood reads some two hundred values, so the answer is
   ;; kept until a setting or the hour moves.
   if _mood_a==_rev && _mood_b==style.revision() && _mood_hour==daylight.hour_override { return _mood }
   _mood_a=_rev _mood_b=style.revision() _mood_hour=daylight.hour_override
   def list all=moods.MOODS()
   _mood=all.len
   for i in range(all.len) {
      if abs(float(all[i][1])-daylight.hour_override)>0.01 { continue }
      mut bool same=true
      for id0 in moods.touched() {
         def str id=to_str(id0)
         if same && abs(value(id)-_mood_value(all[i][2],id))>0.001 { same=false }
      }
      if same { _mood=i return i }
   }
   _mood
}

fn _mood_value(list sets,str id) f64 {
   for p in sets { if to_str(p[0])==id { return float(p[1]) } }
   _rest_of(id)
}

fn _set_mood(int n) bool {
   if n<0 || n>=moods.MOODS().len { return false }
   def list m=moods.MOODS()[n]
   def f64 hour=float(m[1])
   def bool moved=daylight.hour_override!=hour
   ;; A mood holds its hour, or golden light would be gone within a minute.
   if moved { daylight.configure(hour,hour<0.0 ? -1.0 : 0.0) }
   if hour>=0.0 && lighting.override_sun { _=_sun(false,lighting.azimuth,lighting.elevation,lighting.intensity) }
   mut bool changed=moved
   for id0 in moods.touched() {
      def str id=to_str(id0)
      if _set_raw(id,_mood_value(m[2],id)) { changed=true }
   }
   changed
}

fn _set_weather(int n) bool {
   if !weather.set_kind(n) { return false }
   def list air=weather.KINDS()[n][6]
   for id in ["haze","mist","wet","snow","cloudy"] {
      mut f64 amount=0.0
      for p in air { if to_str(p[0])==id { amount=float(p[1]) } }
      _=style.change(id,amount)
   }
   true
}

fn _set_raw(str id,f64 v) bool {
   if id=="mood" { return _set_mood(int(floor(v+0.5))) }
   if id=="weather" { return _set_weather(int(floor(v+0.5))) }
   if id=="falling" { return weather.fall(int(floor(v+0.5))) }
   if id=="waves" { return weather.swell(v) }
   if id=="daylight" { return daylight.set_light(v,daylight.night_lift) }
   if id=="night" { return daylight.set_light(daylight.strength,v) }
   if id=="sun_hand" { return _sun(v>0.5,lighting.azimuth,lighting.elevation,lighting.intensity) }
   if id=="sun_turn" { return _sun(lighting.override_sun,v,lighting.elevation,lighting.intensity) }
   if id=="sun_height" { return _sun(lighting.override_sun,lighting.azimuth,v,lighting.intensity) }
   if id=="sun_power" { return _sun(lighting.override_sun,lighting.azimuth,lighting.elevation,v) }
   if id=="sun_tint" { return lighting.set_sun_tint(int(floor(v+0.5))) }
   if _styled(id) { return id=="fx_look" ? style.set_look(int(floor(v+0.5))) : style.change(_knob(id),v) }
   if id=="w_mirror" { return terrain.block_mirror(v>0.5 ? 1 : 0)==(v>0.5) }
   if str.startswith(id,"w_") { return terrain.land_configure(str.str_slice(id,2,id.len),v) }
   if id=="clouds" { return weather.configure(v,weather.speed(),weather.evolving()) }
   if id=="wind" { return weather.configure(weather.coverage(),v,weather.evolving()) }
   if id=="fronts" { return weather.configure(weather.coverage(),weather.speed(),v>0.5) }
   if id=="spectral" || id=="foam" || id=="fog" {
      return weather.set_water(id=="spectral" ? v>0.5 : weather.spectral,
         id=="foam" ? v>0.5 : weather.foam,
         id=="fog" ? int(v) : weather.fog)
   }
   ;; Clamped, validated writes into the live knobs.
   def bool on=v>0.5
   def int n=int(floor(v+0.5))
   if _local.contains(id) {
      ;; The clock can have moved under the menu: a mood and the inspector set it.
      if float(_local[id])==v && !(id=="time" && daylight.hour_override!=float(_HOURS[int(v)])) { return false }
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
      if n>0 && lighting.set_shadow_mode(gfx.get_active_backend()==gfx.BACKEND_GL ? 1 : n-1) { c=true }
      return c
   }
   if id=="shadow_soft" { return lighting.set_sun_diameter(float(_SOFT[n])) }
   if id=="shadow_detail" { return vk_pass.set_shadow_detail(n) }
   if id=="fxaa_edges" { return fxaa.set_quality(n) }
   if id=="taa_motion" { return taa.set_resolve(n,taa.sharpen()) }
   if id=="taa_detail" { return taa.set_resolve(taa.balance(),v) }
   if id=="ao_gain" { return _surface(lighting.shadows,v,lighting.bloom,lighting.tone,lighting.exposure) }
   if id=="lens_focus" && dof.focus_setting()!=v { dof.set_focus(v) return true }
   if id=="lens_blur" && dof.aperture()!=v { dof.set_aperture(v) return true }
   if id=="contact_rays" { return lighting.set_contact_rays(n) }
   if id=="ao" {
      mut bool c=_surface(lighting.shadows,n>0 ? (lighting.contact>0.0 ? lighting.contact : 1.0) : 0.0,lighting.bloom,lighting.tone,lighting.exposure)
      if n>0 && lighting.set_ao_mode(n-1) { c=true }
      return c
   }
   if id=="light_radius" { return lighting.set_indirect(lighting.indirect,v) }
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
   elif id=="legend" { pad.set_legend(n) }
   elif id=="tips" { tuning.tips_configure(on) }
   elif id=="auto_rise" || id=="always_health" || id=="rest_time" || id=="swim_speed" || id=="wall_time" || id=="hook_range" {
      tuning.configure(id=="auto_rise" ? on : tuning.auto_rise,id=="always_health" ? on : tuning.always_health,
         id=="rest_time" ? v : tuning.rest_time,tuning.reset_delay,id=="swim_speed" ? v : tuning.swim_speed,
         id=="wall_time" ? v : tuning.wall_time,tuning.scope_zoom,tuning.ridge_zoom,
         id=="hook_range" ? v : tuning.hook_range,tuning.mix_gain,tuning.fx_scale)
   }
   elif id=="pad_look" || id=="pad_curve" || id=="pad_boost" || id=="pad_ads" {
      tuning.pad_configure(id=="pad_look" ? v : tuning.pad_look,id=="pad_curve" ? v : tuning.pad_curve,
         id=="pad_boost" ? v : tuning.pad_boost,id=="pad_ads" ? v : tuning.pad_ads,tuning.pad_invert)
   }
   elif id=="invert" { tuning.pad_configure(tuning.pad_look,tuning.pad_curve,tuning.pad_boost,tuning.pad_ads,on) }
   elif id=="deadzone" { pad.set_deadzone(v) }
   elif id=="rumble" { tuning.rumble_configure(v,tuning.pad_triggers) }
   elif id=="triggers" { tuning.rumble_configure(tuning.pad_rumble,on) }
   elif id=="trigger_gain" { tuning.trigger_configure(v,tuning.pad_trigger_feel) }
   elif id=="trigger_feel" { tuning.trigger_configure(tuning.pad_trigger_gain,int(v)) }
   elif id=="volume" { tuning.mix_configure(v,tuning.ambience_gain,tuning.effects_gain) }
   elif id=="ambience" { tuning.mix_configure(tuning.mix_gain,v,tuning.effects_gain) }
   elif id=="effects_volume" { tuning.mix_configure(tuning.mix_gain,tuning.ambience_gain,v) }
   elif id=="sway" { tuning.hud_configure(on,tuning.speed_lines,tuning.show_reticle) }
   elif id=="speed_lines" { tuning.hud_configure(tuning.hud_sway,on,tuning.show_reticle) }
   elif id=="reticle_mode" { tuning.sight_configure(int(v),tuning.marker_mode) }
   elif id=="marker_mode" { tuning.sight_configure(tuning.reticle_mode,int(v)) }
   elif id=="reticle_scale" { tuning.reticle_configure(v) }
   elif id=="crosshair" { tuning.hud_configure(tuning.hud_sway,tuning.speed_lines,on) }
   elif id=="compass" { tuning.compass_configure(on) }
   elif id=="sentries" { tuning.sentries_configure(on) }
   else { return false }
   value(id)!=before
}

fn _graphic(str id) bool {
   _styled(id) || id=="mood" || id=="weather" || id=="falling" || id=="waves" || id=="daylight" || id=="night" || str.startswith(id,"sun_") ||
   id=="fxaa_edges" || id=="taa_motion" || id=="taa_detail" || id=="lens_blur" || id=="lens_focus" || id=="ao_gain" ||
   id=="clouds" || id=="wind" || id=="fronts" || id=="spectral" || id=="foam" || id=="fog" ||
   id=="light_radius" || id=="shadows" || id=="shadow_soft" || id=="shadow_detail" || id=="contact_rays" || id=="ao" || id=="gi" || id=="reflections" || id=="aa" || id=="bloom" ||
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

;; [shadows, softness, shadow detail, occlusion, illumination, reflections, AA, effects, contact rays]
;; No preset turns the screen-space passes on: they read a few raw depths per
;; pixel and leave teeth along edges, which no quality level should add.
def list _PRESET_VALUES=[[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.5,0.0],[2.0,1.0,1.0,0.0,0.0,0.0,1.0,1.0,0.0],
   [2.0,1.0,2.0,0.0,0.0,0.0,1.0,1.0,0.0],[2.0,1.0,3.0,0.0,0.0,0.0,1.0,1.5,0.0]]
def list _PRESET_KEYS=["shadows","shadow_soft","shadow_detail","ao","gi","reflections","aa","effects","contact_rays"]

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

fn land_command(str id,str file="") bool {
   "Run a row of the World tab: undo, redo, the model studio, or an export to `file`."
   if id=="w_undo" { return terrain.block_undo() }
   if id=="w_redo" { return terrain.block_redo() }
   if id=="w_export" { return terrain.block_export(file) }
   if id!="w_sculpt" { return false }
   ;; The flat world with blocks, a mirror and the build tool.
   for row in [["shape",6.0],["style",0.0],["islands",0.0]] { _=terrain.land_configure(row[0],row[1]) }
   terrain.block_mirror(1)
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
   if id=="shadows" && gfx.get_active_backend()==gfx.BACKEND_GL { return change(id,v>0.5 ? 0.0 : 2.0) }
   if k=="toggle" { return change(id,v>0.5 ? 0.0 : 1.0) }
   if k=="choice" {
      ;; Custom is where the preset lands, never a step target.
      def int n=id=="preset" ? 4 : (_whole(id) ? _items(id).len-1 : _items(id).len)
      if n<=0 { return false }
      mut int i=int(v)+dir
      if id=="preset" && int(v)>=4 { i=dir>0 ? 0 : 3 }
      if _whole(id) && int(v)>=n { i=dir>0 ? 0 : n-1 }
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
   if _styled(id) { return style.shown(_knob(id)) }
   if id=="rest_time" || id=="wall_time" { return _short(v)+" s" }
   if id=="lens_focus" { return v>0.0 ? _short(v)+" m" : "Auto" }
   if id=="hook_range" { return _short(v)+" m" }
   if id=="light_radius" || id=="pad_curve" { return _short(v) }
   if id=="sun_turn" || id=="sun_height" { return (v< -0.5 ? "-" : "")+to_str(int(floor(abs(v)+0.5)))+" deg" }
   if id=="sun_power" { return _short(v) }
   if id=="w_seed" { return to_str(int(floor(v+0.5))) }
   if id=="night" { return "+"+_short(v)+" EV" }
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
      if to_str(r[3])=="run" || id=="preset" || id=="renderer" || id=="weather" { continue } ; every part of the weather has a row
      def f64 v=value(id)
      if _captured && _defaults.contains(id) && abs(float(_defaults[id])-v)<0.0005 { continue }
      t=t+"opt."+id+"="+_number(v)+"\n"
   }
   t
}

fn json() str {
   "Every current option as a JSON object of id to numeric value (run actions omitted)."
   mut str out="{"
   mut bool first=true
   ;; Include saved knobs even if the current backend hides them in
   ;; the menu. A copied configuration should survive a backend switch.
   for r in _table() {
      if r[3]=="run" { continue }
      def str id=to_str(r[0])
      if !first { out=out+"," }
      first=false
      out=out+"\n  \""+id+"\": "+_number(value(id))
   }
   out+"\n}"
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
