;; A whole atmosphere in one step: the hour, the weather and the look of the
;; picture together. The Options menu, the inspector and the command line
;; share this table; ui/options.ny applies it, so every value stays a normal
;; setting that can be changed afterwards.
module core.os.render.viewer.graphics.environment.moods(MOODS,names,touched)
use core

;; [name, hour (-1: the scene's own), [[option, value]...]]. Hours are of
;; the island's early summer: sunrise near 5, sunset near 19. Weather is a
;; place in weather.KINDS(). What a mood does not name goes back to rest.
mut list _moods=[]

fn MOODS() list {
   if _moods.len==0 {
      _moods=[["Natural",-1.0,[]],
         ["First light",5.5,[["weather",2.0],["fx_glow",0.3],["fx_shafts",0.5],["fx_temp",0.2],["fx_soft",0.2],["fx_vignette",0.2]]],
         ["Foggy dawn",5.9,[["weather",9.0],["fx_haze",0.45],["fx_soft",0.25],["fx_temp",-0.1],["fx_saturation",0.85],["fx_vignette",0.2]]],
         ["High noon",12.0,[["weather",1.0],["fx_contrast",1.1],["fx_vibrance",0.3],["fx_sharpen",0.2]]],
         ["Golden hour",18.1,[["weather",2.0],["fx_glow",0.4],["fx_shafts",0.7],["fx_flare",0.5],["fx_temp",0.35],["fx_vibrance",0.25],["fx_vignette",0.25]]],
         ["Blue hour",19.3,[["weather",2.0],["exposure",0.5],["fx_glow",0.35],["fx_temp",-0.45],["fx_tint",0.1],["fx_vignette",0.35]]],
         ["Moonlit",23.4,[["weather",1.0],["exposure",0.75],["fx_glow",0.3],["fx_temp",-0.3],["fx_contrast",1.05],["fx_vignette",0.35]]],
         ["Grey drizzle",10.0,[["weather",5.0],["fx_drops",0.3],["fx_temp",-0.2],["fx_saturation",0.75],["fx_vignette",0.25]]],
         ["Thunderstorm",16.5,[["weather",6.0],["fx_drops",0.45],["fx_temp",-0.25],["fx_saturation",0.7],["fx_contrast",1.12],["fx_vignette",0.45],["fx_grain",0.15]]],
         ["Storm night",22.0,[["weather",6.0],["exposure",0.75],["fx_drops",0.45],["fx_temp",-0.35],["fx_contrast",1.08],["fx_vignette",0.5]]],
         ["Snow day",11.0,[["weather",7.0],["fx_temp",-0.25],["fx_soft",0.2],["fx_saturation",0.8],["fx_frost",0.3],["fx_highs",0.15]]],
         ["Heat wave",14.0,[["weather",1.0],["fx_haze",0.25],["fx_hazetone",1.0],["fx_wobble",0.35],["fx_temp",0.5],["fx_contrast",1.08],["fx_glow",0.25]]],
         ["Violet dusk",18.8,[["weather",3.0],["fx_haze",0.35],["fx_hazetone",2.0],["fx_tint",0.35],["fx_split",0.4],["fx_vibrance",0.4],["fx_glow",0.4],["fx_vignette",0.3]]],
         ["Faded postcard",15.0,[["weather",2.0],["fx_fade",0.55],["fx_temp",0.3],["fx_saturation",0.8],["fx_grain",0.25],["fx_vignette",0.35]]],
         ["Daydream",8.5,[["weather",2.0],["fx_soft",0.6],["fx_glow",0.5],["fx_knee",0.55],["fx_tint",0.12],["fx_lows",0.2]]]]
   }
   _moods
}

fn names() list {
   "Menu names; the last one is whatever the player mixed."
   mut list out=[]
   for m in MOODS() { out=out.append(to_str(m[0])) }
   out.append("Custom")
}

mut list _ids=[]

fn touched() list {
   "Every option some mood sets, weather first since it moves the haze."
   if _ids.len==0 {
      for m in MOODS() { for p in m[2] {
            def str id=to_str(p[0])
            if !_ids.contains(id) { _ids=_ids.append(id) }
         } }
   }
   _ids
}
