module core.os.render.viewer.engine.ui.liquid(draw)
use core
use core.os.render.viewer.engine.ui.tweak as tweak
use core.os.render.viewer.graphics.environment.liquid as water

fn _gain(str id,str label,f64 v,f64 limit) f64 {
   tweak.worded("liquid_"+id,label,v,0.0,limit,to_str(int(v*100.0+0.5))+"%")
}

fn draw(dict state) {
   def int effect=tweak.button_row("water_mode",["Off","Screen-space","Volumetric"],water.mode,77.0)
   def int tier=tweak.button_row("water_quality",["Low","Balanced","High"],water.quality,72.0)
   def int view=tweak.button_row("water_view",["Scene","Waterline","Caustics","Flow","Depth"],water.debug,61.0)
   def f64 radius=_gain("blend","Blend radius",water.blend,4.0)
   def f64 haze=_gain("fog","Density",water.density,3.0)
   def f64 light=_gain("light","Caustics",water.caustics,3.0)
   def f64 rays=_gain("shafts","Light shafts",water.shafts,2.0)
   def f64 bend=_gain("flow","Distortion",water.distortion,2.0)
   def f64 soft=_gain("blur","Distance blur",water.blur,2.0)
   if effect>=0 || tier>=0 || view>=0 || radius!=water.blend || haze!=water.density || light!=water.caustics || rays!=water.shafts || bend!=water.distortion || soft!=water.blur {
      water.configure(effect<0 ? water.mode : effect,tier<0 ? water.quality : tier,view<0 ? water.debug : view,radius,haze,light,bend,soft,rays)
      state["lighting_changed"]=true
   }
}
