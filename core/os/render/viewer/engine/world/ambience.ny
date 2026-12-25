;; The island's own sound: surf that grows toward the shore, wind that follows
;; the weather, birds in the groves and gulls over the beach. Surf and calls
;; are placed sources (acoustics.ny): the surf comes from the seaward side,
;; birds sing from points in the trees, gulls call from over the water.
module core.os.render.viewer.engine.world.ambience(prepare,update,close)
use core
use core.os.render.viewer.engine.world.practice as tuning
use core.math (exp,sin,cos,sqrt)
use core.os.render.viewer.engine.world.acoustics as acoustics
use core.os.sound.backend as audio
use core.os.render.viewer.environment.weather as weather
use core.os.render.viewer.engine.world.synth as synth
use core.os.render.viewer.engine.world.island as island

mut dict _amb={}
mut bool _amb_tried=false
mut int _amb_roll=91
mut f64 _amb_wait=3.0
mut int _amb_warmup=0

fn _pick() f64 {
   _amb_roll=(_amb_roll*1103515245+12345)&0x7fffffff
   float((_amb_roll>>9)&0xfff)/4095.0
}

fn prepare() {
   "Build the loops while the scene loads without opening the audio device early."
   if _amb_tried || os()=="web" { return }
   _amb_tried=true
   _amb={"surf":synth.surf(2301),"wind":synth.breeze(2302),"calls":[synth.bird(0),synth.bird(1),synth.bird(2)]}
}

fn _start_loops() {
   if _amb.len==0 || _amb.contains("started") { return }
   _amb["started"]=true
   if !audio.init(true) { return }
   ;; Placed loop when the spatial path is up; flat otherwise.
   def surf=acoustics.play(_amb["surf"],[0.0,0.0,0.0],0.0,1.0,4.0,0.4,true,20.0)
   ;; The surf is a whole shoreline, not a point: half its bearing.
   if surf { surf["spread"]=0.5 _amb["surf_source"]=surf } else { _amb["surf_voice"]=audio.play(_amb["surf"],1.0,0.0,true) }
   _amb["wind_voice"]=audio.play(_amb["wind"],1.0,0.0,true)
}

;; Voices are [clip, cursor, pitch, volume, loop, pan, id]; glide the volume.
fn _glide(str voice,f64 to,f64 dt) {
   def v=_amb[voice]
   if is_list(v) && v.len>5 { v[3]=float(v[3])+(to*tuning.mix_gain-float(v[3]))*(1.0-exp(-0.55*dt)) }
}

fn update(dict b,bool outdoors,f64 dt) {
   if outdoors { prepare() }
   if _amb.len==0 { return }
   if !_amb.contains("started") {
      if dt>0.0 && dt<0.10 { _amb_warmup+=1 }
      if _amb_warmup<20 { return }
      _start_loops()
   }
   if !_amb.contains("surf_source") && !_amb.contains("surf_voice") && !_amb.contains("wind_voice") { return }
   def f64 x=float(b["x"]),z=float(b["z"])
   def f64 m=island.massif(x,z),e=island.coast(x,z,island.outside(x,z),m),y=float(b["y"])
   def f64 off=e>52.0 ? 0.0 : 52.0-e
   def f64 near=1.0/(1.0+0.045*off)
   def bool submerged=float(b.get("water_depth",0.0))>1.64
   def f64 surf=outdoors ? (submerged ? 0.018 : 0.049*near*near+0.0015) : 0.0
   if _amb.contains("surf_source") {
      ;; The seaward side: of eight bearings 25 m out, the one furthest
      ;; past the coast line. The surf sits 14 m that way at sea level.
      mut f64 best=-1e9,bx=0.0,bz=1.0
      for k in range(8) {
         def f64 a=float(k)*0.785398,sx=x+25.0*cos(a),sz=z+25.0*sin(a)
         def f64 mm=island.massif(sx,sz)
         def f64 ee=island.coast(sx,sz,island.outside(sx,sz),mm)
         if ee>best { best=ee bx=cos(a) bz=sin(a) }
      }
      def src=_amb["surf_source"]
      def f64 g=float(src["gain"])
      src["gain"]=g+(surf*tuning.mix_gain-g)*(1.0-exp(-0.55*dt))
      acoustics.move(src,[x+14.0*bx,submerged ? y : -0.6,z+14.0*bz])
      acoustics.update()
   } else { _glide("surf_voice",surf,dt) }
   _glide("wind_voice",outdoors && !submerged ? (0.005+0.007*weather.speed())*(1.0+(y>0.0 ? 0.045*(y>20.0 ? 20.0 : y) : 0.0)) : 0.0,dt)
   _amb_wait-=dt
   if _amb_wait>0.0 || !outdoors || dt<=0.0 { return }
   _amb_wait=10.0+20.0*_pick()
   if submerged || weather.coverage()>0.8 { return }
   def bool shore=e>34.0 && _pick()>0.35
   def int call=shore ? 2 : (_pick()>0.5 ? 1 : 0)
   def f64 gain=tuning.mix_gain*(shore ? 0.013 : 0.010)*(0.6+0.4*_pick())
   ;; A bird in a crown 15-35 m off, a gull higher up over the water.
   def f64 a=6.2831853*_pick(),r=15.0+20.0*_pick()
   def list at=[x+r*cos(a),y+(shore ? 9.0 : 5.0)+4.0*_pick(),z+r*sin(a)]
   if !acoustics.play(_amb["calls"][call],at,gain,0.92+0.16*_pick(),0.3,0.6,false,35.0) {
      audio.play(_amb["calls"][call],0.92+0.16*_pick(),gain,false,1.6*_pick()-0.8)
   }
}

fn close() {
   if _amb.len>0 {
      if audio.is_ready() { audio.shutdown() }
      acoustics.close()
      synth.release(_amb["surf"]) synth.release(_amb["wind"])
      for clip in _amb["calls"] { synth.release(clip) }
   }
   _amb={}
   _amb_tried=false
   _amb_warmup=0
}
