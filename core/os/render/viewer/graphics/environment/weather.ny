;; Shared by the Environment inspector and the Vulkan sky stream.
;; Read settings through typed accessors; configure validates updates together.
module core.os.render.viewer.graphics.environment.weather(gust,snow_step,snow_layer,FALLS,falling,fall,waves,swell,pace,run,KINDS,kind,set_kind,showers,set_water,spectral,foam,fog,local_cover,cell,coverage,speed,evolving,noise_texture,configure,use_noise,sky_time,advance,cloud_cover,fronts,strike,flash)
use core
use core.math (sin,floor,exp)
use core.common as common

mut bool spectral=true
mut bool foam=true
mut int fog=1

fn set_water(bool waves,bool froth,int haze) bool {
   if haze<0 || haze>3 || (spectral==waves && foam==froth && fog==haze) { return false }
   spectral=waves
   foam=froth
   fog=haze
   true
}

;; What falls from the clouds: what the height and the land ask for, or one
;; thing everywhere. The block world reads it through ui/environs.ny.
def list FALLS=["As the land has it","Rain","Snow"]
mut int falling=0

fn fall(int what) bool {
   if what<0 || what>=FALLS.len || what==falling { return false }
   falling=what
   true
}

;; Swell of the open sea beside the wind's own, 1 is natural.
mut f64 waves=1.0

fn swell(f64 size) bool {
   if !(size>=0.0 && size<=3.0) || size==waves { return false }
   waves=size
   true
}

;; Clouds, rain and swell keep the pace of the world when it is slowed.
mut f64 pace=1.0

fn run(f64 rate) { pace=rate<0.0 ? 0.0 : rate }
mut f64 _coverage=0.36
mut f64 _speed=1.0
mut bool _evolving=true

;; Baked Perlin-Worley sheet that shapes the clouds; -1 until it is loaded.
mut int _noise_texture= -1

fn coverage() f64 { _coverage }

fn speed() f64 { _speed }

fn evolving() bool { _evolving }

fn noise_texture() int { _noise_texture }

fn configure(f64 cover,f64 wind,bool evolve) bool {
   if !(cover>=0.0 && cover<=1.0 && wind>=0.0 && wind<=4.0) { return false }
   if cover==_coverage && wind==_speed && evolve==_evolving { return false }
   _coverage=cover
   _speed=wind
   _evolving=evolve
   true
}

;; Weather in one step: [name, cover, wind, moving fronts, what falls, haze,
;; what it does to the ground and the air as knobs of effects/style.ny].
;; Clouds move in every open world; those knobs carry the rest of the weather
;; to the places whose own shaders know nothing of rain.
;; Rain starts at 0.70 of cover and lightning at 0.82 (air.glsl), so the
;; rainy kinds stay under the second number and the storm goes over it.
mut list _kinds=[]

fn KINDS() list {
   if _kinds.len==0 {
      _kinds=[["Changing",0.36,1.0,true,0,1,[]],["Clear",0.0,0.6,false,0,0,[]],["Fair",0.28,0.8,false,0,1,[]],["Cloudy",0.5,1.0,false,0,1,[["cloudy",0.5]]],
         ["Overcast",0.68,1.1,false,0,1,[]],["Rain",0.81,1.4,false,1,2,[["wet",0.55]]],["Storm",1.0,2.8,false,1,2,[["wet",0.8],["haze",0.15]]],
         ["Snow",0.81,0.6,false,2,2,[["snow",0.8]]],["Mist",0.45,0.3,false,0,2,[["mist",0.45]]],["Fog",0.62,0.15,false,0,3,[["mist",0.7],["haze",0.35]]]]
   }
   _kinds
}

fn kind() int {
   "The kind of weather the settings match, or KINDS().len for a mix of one's own."
   def list all=KINDS()
   for i in range(all.len) {
      def list k=all[i]
      if abs(float(k[1])-_coverage)<0.0005 && abs(float(k[2])-_speed)<0.0005 && bool(k[3])==_evolving && int(k[4])==falling && int(k[5])==fog { return i }
   }
   all.len
}

fn set_kind(int n) bool {
   if n<0 || n>=KINDS().len || n==kind() { return false }
   def list k=KINDS()[n]
   _=configure(float(k[1]),float(k[2]),bool(k[3]))
   _=set_water(spectral,foam,int(k[5]))
   _=fall(int(k[4]))
   true
}

mut int _pinned= -2

fn sky_time(f64 seconds) f64 {
   "The clouds' clock. NY_WIND_TIME pins it with the wind and the swell, so that two captures show the same sky."
   if _pinned== -2 { _pinned=common.env_int_clamped("NY_WIND_TIME",-1,-1,86400) }
   _pinned>=0 ? float(_pinned) : seconds
}

fn use_noise(int texture) {
   "Give the sky its cloud noise sheet."
   _noise_texture=texture
}

;; One wind clock for the sky, cloud shadows and surface ripples. Multiple
;; views in the same frame only advance by the time between calls.
mut int _last=0
mut f64 _phase=0.0

fn advance(int now) f64 {
   if _last>0 && now>_last && now-_last<1000000000 { _phase+=float(now-_last)*1e-9*_speed*pace }
   _last=now
   _phase=sky_time(_phase)
   _phase
}

mut f64 _front=0.0 ; 0 outside the block world, 1 where fronts pass

fn fronts(bool on) { _front=on ? 1.0 : 0.0 }

;; The same bounded arithmetic in air.glsl is exact in single precision.
;; A sine hash drifts by whole seconds between CPU and shader implementations.
fn _hash(f64 n) f64 {
   def int a=(int(n)*109+71)%4096
   float((a*a+127)%4096)/4096.0
}

fn flash(f64 now,f64 cover) f64 {
   "The sky's multi-stroke flash envelope for the water resolve."
   if cover<=0.82 { return 0.0 }
   def f64 t=now-1024.0*floor(now/1024.0),slot=floor(t/8.0),x=t-slot*8.0-_hash(slot+3.0)*5.0
   if x<0.0 || x>1.1 || _hash(slot+71.0)>0.72 { return 0.0 }
   def f64 f=exp(-x*13.0)+0.75*exp(-abs(x-0.16)*26.0)+(_hash(slot+19.0)>=0.5 ? 0.55*exp(-abs(x-0.37)*18.0) : 0.0)
   _smooth(0.82,0.93,cover)*(f>1.0 ? 1.0 : f)
}

fn _smooth(f64 a,f64 b,f64 x) f64 {
   def f64 t=x<=a ? 0.0 : (x>=b ? 1.0 : (x-a)/(b-a))
   t*t*(3.0-2.0*t)
}

fn _gust_corner(int x,int z) f64 {
   def int n=(x*193+z*997+71)&4095
   float((n*n+127)&4095)/4096.0
}

fn _gust_value(f64 x,f64 z) f64 {
   def int i=int(floor(x)),j=int(floor(z))
   def f64 u=_smooth(0.0,1.0,x-float(i)),v=_smooth(0.0,1.0,z-float(j))
   def f64 a=_gust_corner(i,j)*(1.0-u)+_gust_corner(i+1,j)*u
   def f64 b=_gust_corner(i,j+1)*(1.0-u)+_gust_corner(i+1,j+1)*u
   a*(1.0-v)+b*v
}

fn gust(f64 x,f64 z,f64 seconds) f64 {
   "The vegetation and rain field in air.glsl, sampled in world metres."
   def f64 u=x*0.055-0.80*seconds*0.34,v=z*0.055-0.42*seconds*0.34
   _gust_value(u,v)*0.68+_gust_value(u*2.7+9.1,v*2.7+9.1)*0.32
}

fn snow_step(f64 depth,bool flakes,f64 cover,f64 seconds) f64 {
   "Surface snow fraction. Rain thaws the layer faster than clear skies."
   def f64 precipitation=_smooth(0.70,0.90,cover)
   def f64 rate=flakes ? 0.06*precipitation-0.003 : -0.006-0.11*precipitation
   def f64 next=depth+rate*(seconds>0.0 ? seconds : 0.0)
   next<0.0 ? 0.0 : (next>1.0 ? 1.0 : next)
}

;; Keep independent histories for the island and block world. A portal or
;; second eye samples the same clock, without counting another frame.
mut list _layers=[0.0,0.0]
mut list _sampled=[0,0]

fn snow_layer(int world,bool flakes,f64 cover,int now) f64 {
   if world<0 || world>=_layers.len { return 0.0 }
   if _pinned== -2 { _=sky_time(0.0) }
   if _pinned>=0 { return snow_step(0.0,flakes,cover,float(_pinned)) }
   def int prev=int(_sampled[world])
   if now<=prev { return float(_layers[world]) }
   _sampled[world]=now
   if prev>0 && now-prev<1000000000 {
      _layers[world]=snow_step(float(_layers[world]),flakes,cover,float(now-prev)*1e-9*pace)
   }
   float(_layers[world])
}

fn strike(f64 before,f64 now,f64 cover) list {
   "The lightning between two clock times: its compass angle and strength, or an empty list. Same slots as lightning() in air.glsl."
   def f64 power=_smooth(0.82,0.93,cover)
   def f64 t=now-1024.0*floor(now/1024.0),slot=floor(t/8.0),begin=slot*8.0+_hash(slot+3.0)*5.0
   if power<=0.0 || now<=before || t<begin || t-(now-before)>=begin || _hash(slot+71.0)>0.72 { return [] }
   [6.2831853*_hash(slot+37.0),power]
}

mut int _held= -2

fn cell(f64 x,f64 z,f64 seconds) f64 {
   ;; Interference between three translating fronts forms closed cells.
   ;; Frequencies are integer multiples of the shader's 1024 s loop.
   def f64 t=seconds*0.006135923151542565
   def f64 a=sin(x*0.0039+z*0.0016-5.0*t)
   def f64 b=sin(z*0.0052-x*0.0019+3.0*t+1.9)
   def f64 c=sin(x*0.0083+z*0.0047-11.0*t+0.9*a)
   _smooth(0.10,0.83,0.46*a+0.38*b+0.16*c)
}

fn showers() bool {
   "Whether rain crosses the land as moving cells: off when the cover is pinned or the weather stands still."
   _=cloud_cover()
   _held<0 && _evolving
}

fn local_cover(f64 x,f64 z) f64 {
   def f64 base=cloud_cover()
   if _held>=0 || !_evolving { return base }
   base+(1.0-base)*cell(x,z,_phase)
}

fn cloud_cover() f64 {
   "The share of sky under cloud now. NY_CLOUD_COVER holds it, 0 to 100."
   if _held== -2 { _held=common.env_int_clamped("NY_CLOUD_COVER",-1,-1,100) }
   if _held>=0 { return float(_held)*0.01 }
   if _front>0.0 && _evolving {
      ;; Fair spells with drifting heaps, then a front: cloud, rain, a storm
      ;; at its heart, and clear air behind it. About eleven minutes round.
      def f64 k=_phase*0.006135923151542565
      def f64 wave=0.62*sin(2.0*k)+0.38*sin(k+1.9)
      return _coverage+(1.0-_coverage)*_smooth(0.12,0.86,wave)-0.12*_smooth(0.1,0.8,0.0-wave)
   }
   _coverage+(_evolving ? _coverage*(1.0-_coverage)*0.48*sin(_phase*0.041) : 0.0)
}
