;; The inspector's Environment page: sky and time, weather, air, water and
;; light. Settings with a row in ui/options.ny are drawn from that table;
;; only the running clock and the sun's own colour are kept here.
module core.os.render.viewer.engine.ui.environs(draw,fallen)
use core
use core.math (asin,floor)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.ui.tweak as tweak
use core.os.render.viewer.engine.ui.liquid as liquid
use core.os.render.viewer.engine.ui.options as options
use core.os.render.viewer.graphics.environment.weather as weather
use core.os.render.viewer.graphics.environment.daylight as daylight
use core.os.render.viewer.graphics.effects.style as style
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.graphics.voxel.terrain as terrain

fn fallen(list sky) {
   "Make the sky of the block world drop what the weather asks for in place of what the land would. `sky` is the frame of museum/voxel.ny."
   if weather.falling==0 || sky.len<5 { return }
   def f64 word=float(sky[4])
   ;; 1 is rain, 2 snow, 3 under a roof; 4 is added while fronts move.
   def f64 cells=word>3.5 ? 4.0 : 0.0
   if word-cells<0.5 || word-cells>2.5 { return }
   def bool snow=weather.falling==2
   sky[4]=(snow ? 2.0 : 1.0)+cells
   terrain.shelter(false,snow)
}

fn _clock(f64 hour) str {
   def int m=int(60.0*hour+0.5)%1440
   (m/60<10 ? "0" : "")+to_str(m/60)+":"+(m%60<10 ? "0" : "")+to_str(m%60)
}

fn _height(f64 up) str {
   def int d=int(floor(abs(asin(up))*57.29578+0.5))
   d==0 ? "on the horizon" : to_str(d)+" deg "+(up>0.0 ? "up" : "under")
}

fn _tenth(f64 v) str { def int q=int(floor(v*10.0+0.5)) to_str(q/10)+"."+to_str(q%10) }

fn _time(dict st) {
   def f64 hour=daylight.clock_hour,span=daylight.clock_minutes,f=hour/24.0
   gui.text_colored("Sun "+_height(float(daylight.sun(f)[1])),"text_dim")
   gui.text_colored("Moon "+_height(float(daylight.moon(f)[1])),"text_dim")
   mut f64 at=tweak.worded("env_hour","Time of day",hour,0.0,23.983333,_clock(hour))
   mut f64 length=tweak.worded("env_day","Length of a day",span,0.0,span>120.0 ? span : 120.0,
      span<=0.0 ? "Still" : (span<1.0 ? "under a minute" : to_str(int(floor(span+0.5)))+" min"))
   _=gui.tooltip("Real minutes for a whole day. Zero holds the sun still.")
   gui.layout_row([0.0,0.0,0.0],3.0*gui.scale())
   if gui.small_button("env_still",span>0.0 ? "Hold" : "Run",0.0) { length=span>0.0 ? 0.0 : 24.0 }
   if gui.small_button("env_fast","Time lapse",0.0) { length=1.0 }
   _=gui.tooltip("A whole day in one minute")
   if gui.small_button("env_own","Reset",0.0) { at= -1.0 length= -1.0 }
   _=gui.tooltip("Back to the clock of the scene")
   gui.spacer_px(3.0*gui.scale())
   if abs(at-hour)>0.0005 || abs(length-span)>0.0005 {
      daylight.configure(at,length)
      st["lighting_changed"]=true
   }
   tweak.rows(st,["daylight","night"])
}

fn _sun(dict st) {
   tweak.rows(st,["sun_hand"])
   gui.begin_disabled(!lighting.override_sun)
   tweak.rows(st,["sun_turn","sun_height","sun_power","sun_tint"])
   def list was=[lighting.red,lighting.green,lighting.blue,1.0]
   def list ink=gui.color_edit4("env_sun_colour","Exact colour",was)
   if lighting.set_sun(lighting.override_sun,lighting.azimuth,lighting.elevation,lighting.intensity,float(ink[0]),float(ink[1]),float(ink[2])) { st["lighting_changed"]=true }
   gui.end_disabled()
   def f64 wide=tweak.worded("env_sun_size","Sun size",lighting.sun_diameter,0.0,12.0,_tenth(lighting.sun_diameter)+" deg")
   _=gui.tooltip("A wider sun casts softer shadows. The real one is half a degree.")
   if lighting.set_sun_diameter(wide) { st["lighting_changed"]=true }
}

fn _look_rows(list ids) list {
   ;; Air and lens knobs of the look, when the table has them.
   mut list out=[]
   for id in ids { if style.row(to_str(id)).len>0 { out=out.append("fx_"+to_str(id)) } }
   out
}

fn _grid(dict st,str id,f64 least) {
   ;; Every named setting of a whole; the mix of one's own is not a button.
   def list all=options.item_names(id)
   def int pick=tweak.button_row("env_"+id,all[0:all.len-1],int(options.value(id)),least)
   if pick>=0 { _=tweak.tune(st,id,float(pick)) }
}

fn draw(dict st) {
   "The page. `st` collects the changes for the runtime."
   if tweak.heading("env_moods","Atmosphere") { _grid(st,"mood",92.0) }
   if tweak.heading("env_time","Sky and time") { _time(st) }
   if tweak.heading("env_weather","Weather") {
      _grid(st,"weather",68.0)
      tweak.rows(st,["clouds","wind","fronts","falling"])
      tweak.rows(st,_look_rows(["wet","snow","cloudy"]))
   }
   if tweak.heading("env_air","Air") {
      tweak.rows(st,["fog"])
      tweak.rows(st,_look_rows(["haze","hazetone","mist","misttop","shafts","rainbow","wobble"]))
   }
   if tweak.heading("env_sun","Sun by hand",lighting.override_sun) { _sun(st) }
   if tweak.heading("env_water","Water",false) {
      tweak.rows(st,["waves","spectral","foam","reflections"])
      liquid.draw(st)
      tweak.rows(st,_look_rows(["caustic"]))
   }
   if tweak.heading("env_light","Light and shadow",false) {
      tweak.rows(st,["exposure","tone","bloom","shadows","shadow_soft","shadow_detail","contact_rays","ao","ao_gain","gi","light_radius"])
   }
}
