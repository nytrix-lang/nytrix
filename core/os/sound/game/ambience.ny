;; The island's own sound: surf that grows toward the shore, wind that follows
;; the weather, birds in the groves and gulls over the beach. Surf and calls
;; are placed sources (acoustics.ny): the surf comes from the seaward side,
;; birds sing from points in the trees, gulls call from over the water.
module core.os.sound.game.ambience(prepare,update,storm,close,profile)
use core
use core.math (exp,sin,cos,min,max)
use core.os.sound.buses as buses
use core.os.sound.game.acoustics as acoustics
use core.os.sound.backend as audio
use core.os.sound.game.synth as synth

mut dict _beds={}
mut any _call=0
mut any _flat_call=0

fn profile(str biome,bool outdoors,bool submerged,list coast,f64 wind,f64 clouds,f64 hour) dict {
   "Explicit habitat wins over stale shoreline data. Unknown scenes only get measured wind."
   def bool sky=outdoors && !submerged && biome!="lab" && biome!="bare"
   def bool shore=sky && (biome=="" || biome=="coast") && coast.len>=3 && float(coast[0])>=0.0
   def bool day=hour>=5.0 && hour<20.5
   def bool calls=sky && (shore || biome=="forest") && day && clouds<0.8
   def f64 speed=max(0.0,min(4.0,wind))
   mut str bed=""
   if submerged { bed="kelp" }
   elif sky {
      if biome=="alpine" || biome=="snow" { bed="snow" }
      elif biome=="desert" || biome=="quarry" { bed="desert" }
      elif biome=="urban" || biome=="forest" { bed=biome }
   }
   def f64 weather=1.0+0.25*speed+0.3*max(0.0,min(1.0,clouds))
   def f64 level=bed=="" ? 0.0 : (submerged ? 0.036 : (day ? 0.012 : 0.007)*weather)
   {"bed":bed,"level":level,"wind":sky ? 0.004*speed : 0.0,"shore":shore,"birds":calls,"gulls":calls && shore && float(coast[0])>34.0}
}

fn _bed(str kind,f64 gain,f64 dt) {
   if kind!="" && !_beds.contains(kind) {
      def clip=synth.habitat(kind,2417)
      _beds[kind]=[clip,audio.play(clip,1.0,0.0,true,0.0,kind=="kelp" ? buses.DIVE : buses.WORLD)]
   }
   for key in dict_keys(_beds) {
      def v=_beds[key][1]
      if is_list(v) { v[3]=float(v[3])+((kind==key ? gain : 0.0)-float(v[3]))*(1.0-exp(-3.2*dt)) }
   }
}

mut dict _amb={}
mut bool _amb_tried=false
mut int _amb_roll=91
mut f64 _amb_wait=3.0
mut int _amb_warmup=0

fn _pick() f64 {
   _amb_roll=(_amb_roll*1103515245+12345)&0x7fffffff
   float((_amb_roll>>9)&0xfff)/4095.0
}

fn prepare(bool coast=true) {
   "Build the loops while the scene loads without opening the audio device early."
   if os()=="web" { return }
   if !_amb_tried {
      _amb_tried=true
      _amb={"wind":synth.breeze(2302)}
   }
   if coast && !_amb.contains("surf") {
      _amb["surf"]=synth.surf(2301)
      if !_amb.contains("calls") { _amb["calls"]=[synth.bird(0),synth.bird(1),synth.bird(2)] }
      if _amb.contains("wind_voice") { _start_shore() }
   }
}

fn _start_loops() {
   if _amb.len==0 || _amb.contains("started") { return }
   _amb["started"]=true
   if !audio.init(true) { return }
   _amb["wind_voice"]=audio.play(_amb["wind"],1.0,0.0,true,0.0,buses.WORLD)
   if _amb.contains("surf") { _start_shore() }
}

fn _start_shore() {
   ;; Placed loop when the spatial path is up; flat otherwise.
   def surf=acoustics.play(_amb["surf"],[0.0,0.0,0.0],0.0,1.0,4.0,0.4,true,20.0,buses.WORLD)
   ;; The surf is a whole shoreline, not a point: half its bearing.
   if surf { surf["spread"]=0.5 _amb["surf_source"]=surf } else { _amb["surf_voice"]=audio.play(_amb["surf"],1.0,0.0,true,0.0,buses.WORLD) }
}

;; Voices are [clip, cursor, pitch, volume, loop, pan, id]; glide the volume.
fn _glide(str voice,f64 to,f64 dt) {
   if !_amb.contains(voice) { return }
   def v=_amb[voice]
   if is_list(v) && v.len>5 { v[3]=float(v[3])+(to-float(v[3]))*(1.0-exp(-(to==0.0 ? 6.0 : 0.55)*dt)) }
}

fn update(f64 x,f64 y,f64 z,bool outdoors,bool submerged,list coast,f64 wind,f64 clouds,f64 gain_scale,f64 dt,f64 hour=12.0,str biome="") {
   if dt<=0.0 { return }
   def env=profile(biome,outdoors,submerged,coast,wind,clouds,hour)
   def bool shore_biome=env["shore"]
   if outdoors || submerged { prepare(shore_biome) }
   if _amb.len==0 { return }
   if !_amb.contains("started") {
      if !outdoors && !submerged { return }
      if dt>0.0 && dt<0.10 { _amb_warmup+=1 }
      if _amb_warmup<20 { return }
      _start_loops()
   }
   if !_amb.contains("surf_source") && !_amb.contains("surf_voice") && !_amb.contains("wind_voice") { return }
   _bed(env["bed"],gain_scale*float(env["level"]),dt)
   if !env["birds"] {
      if _call { acoustics.stop(_call) _call=0 }
      if _flat_call { audio.stop(_flat_call) _flat_call=0 }
   }
   def f64 e=shore_biome ? float(coast[0]) : -1.0
   def f64 off=e>52.0 ? 0.0 : 52.0-e
   def f64 near=1.0/(1.0+0.045*off)
   def f64 surf=shore_biome ? 0.049*near*near+0.0015 : 0.0
   if _amb.contains("surf_source") {
      def src=_amb["surf_source"]
      def f64 g=float(src["gain"])
      src["gain"]=g+(surf*gain_scale-g)*(1.0-exp(-(surf==0.0 ? 6.0 : 0.55)*dt))
      if shore_biome {
         acoustics.move(src,[x+14.0*float(coast[1]),submerged ? y : -0.6,z+14.0*float(coast[2])])
      } else { src["gain"]=0.0 }
      acoustics.update()
   } elif !shore_biome && is_list(_amb.get("surf_voice")) { _amb["surf_voice"][3]=0.0 }
   else { _glide("surf_voice",surf*gain_scale,dt) }
   _glide("wind_voice",gain_scale*float(env["wind"])*(1.0+0.016*max(0.0,min(20.0,y))),dt)
   _amb_wait-=dt
   if _amb_wait>0.0 || !outdoors || dt<=0.0 { return }
   _amb_wait=10.0+20.0*_pick()
   if !env["birds"] { return }
   if !_amb.contains("calls") { _amb["calls"]=[synth.bird(0),synth.bird(1),synth.bird(2)] }
   def bool shore=env["gulls"] && _pick()>0.35
   def int call=shore ? 2 : (_pick()>0.5 ? 1 : 0)
   def f64 gain=gain_scale*(shore ? 0.013 : 0.010)*(0.6+0.4*_pick())
   ;; A bird in a crown 15-35 m off, a gull higher up over the water.
   def f64 a=6.2831853*_pick(),r=15.0+20.0*_pick()
   def list at=[x+r*cos(a),y+(shore ? 9.0 : 5.0)+4.0*_pick(),z+r*sin(a)]
   _call=acoustics.play(_amb["calls"][call],at,gain,0.92+0.16*_pick(),0.3,0.6,false,35.0,buses.WORLD)
   if !_call {
      _flat_call=audio.play(_amb["calls"][call],0.92+0.16*_pick(),gain,false,1.6*_pick()-0.8,buses.WORLD)
   }
}

mut dict _wet={}
mut list _claps=[] ; [seconds left, clip, gain, pan]

fn storm(f64 fall,bool roofed,list flash,f64 gain_scale,f64 dt) {
   "Rain at strength `fall`, and the thunder of a strike [compass angle, power] some seconds after its light."
   if fall<=0.0 && flash.len!=2 && _wet.len==0 { return }
   if _wet.len==0 {
      if os()=="web" || !audio.is_ready() { return }
      _wet={"rain":synth.rain(2310),"claps":[synth.thunder(0),synth.thunder(1)]}
      _wet["voice"]=audio.play(_wet["rain"],1.0,0.0,true,0.0,buses.WORLD)
   }
   def v=_wet["voice"]
   ;; Under a roof the fall is a murmur outside.
   def f64 to=gain_scale*0.055*fall*(roofed ? 0.30 : 1.0)
   if is_list(v) && v.len>5 { v[3]=float(v[3])+(to-float(v[3]))*(1.0-exp(-1.4*dt)) }
   if flash.len==2 {
      def f64 far=_pick()
      _claps=_claps.append([0.35+4.2*far,far<0.35 ? 0 : 1,gain_scale*float(flash[1])*(0.34-0.20*far)*(roofed ? 0.55 : 1.0),0.7*cos(float(flash[0]))])
   }
   if _claps.len==0 { return }
   mut list left=[]
   for c in _claps {
      c[0]=float(c[0])-dt
      if float(c[0])>0.0 { left=left.append(c) } else { audio.play(_wet["claps"][int(c[1])],0.90+0.18*_pick(),float(c[2]),false,float(c[3]),buses.WORLD) }
   }
   _claps=left
}

fn close() {
   if _wet.len>0 {
      synth.release(_wet["rain"])
      for clip in _wet["claps"] { synth.release(clip) }
   }
   _wet={} _claps=[]
   if _amb.len>0 {
      synth.release(_amb["wind"])
      if _amb.contains("surf") { synth.release(_amb["surf"]) }
   }
   for clip in _amb.get("calls",[]) { synth.release(clip) }
   for key in dict_keys(_beds) { synth.release(_beds[key][0]) }
   _beds={} _call=0 _flat_call=0
   _amb={}
   _amb_tried=false
   _amb_warmup=0 _amb_roll=91 _amb_wait=3.0
}
