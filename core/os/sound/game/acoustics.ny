;; Game-side acoustics, after Steam Audio's simulators (direct_simulator,
;; reverb_estimator; github.com/ValveSoftware/steam-audio), ported as ideas:
;; - distance attenuation 1/max(d/min,1) with a 3 m minimum distance;
;; - air absorption per band, exp(-c*d), c={0.0002,0.0017,0.0182}/m;
;; - volumetric occlusion: rays from points around the source to the ear,
;;   visible/possible, so a source half behind a corner is half heard;
;; - transmission: the listener-to-source ray collects every surface it
;;   crosses and multiplies their per-band transmission (the square root
;;   once there are two or more faces, as Steam Audio assumes wall pairs);
;; - the room: rays bounce around the listener (three specular bounces,
;;   a rolling set of directions); mean free path and mean absorption per
;;   band give Eyring reverb times for the mixer's delay network, and the
;;   share of rays that hit anything sets how wet the room is (outdoors
;;   almost dry, the concrete halls ring).
;; Materials use Steam Audio's published presets, chosen from the hit:
;; concrete below the meadow, ground on upward faces, rock elsewhere.
module core.os.sound.game.acoustics(listen,play,play_local,move,stop,update,close,room,submerge,immersion,liquid,response)
use core
use core.math (sqrt,abs,min,max,log,exp,cos,sin,acos)
use core.os.sound.backend as audio
use core.os.sound.buses as buses
use core.os.sound.spatial as spatial
use core.math.physics.trace as trace
use core.common as cmn

def f64 MIN_DISTANCE=3.0
def list AIR=[0.0002,0.0017,0.0182]

;; [absorption low, mid, high, transmission low, mid, high]
;; The halls are concrete shells full of plinths, cases and tile: bare
;; concrete (0.05/0.07/0.08) rang for 8 s there; a furnished mix absorbs
;; about as much as plaster and fittings, with concrete's transmission.
def list CONCRETE=[0.14,0.18,0.24,0.015,0.002,0.001]
def list GROUND=[0.60,0.70,0.80,0.031,0.012,0.008]
def list ROCK=[0.13,0.20,0.24,0.015,0.002,0.001]
mut ?ptr _ac_tree=0
mut ?ptr _ac_q=0
mut list _ac_eye=[0.0,0.0,0.0]
mut list _ac_fwd=[0.0,0.0,-1.0]
mut list _ac_right=[1.0,0.0,0.0]
mut list _ac_voices=[]
mut int _ac_ray=0
mut f64 _ac_under=0.0
mut int _ac_frames=0

;; Rolling room statistics: path length, hits, escapes, absorption x3.
mut list _ac_stats=[0.0,0.0,0.0,0.0,0.0,0.0]
mut list _ac_room=[0.5,0.4,0.3,0.0]
mut bool _ac_swept_valid=false
mut f64 _ac_last_ex=0.0
mut f64 _ac_last_ey=0.0
mut f64 _ac_last_ez=0.0
mut ?ptr _ac_last_tree=0
mut int _ac_swept=0
mut int _ac_nocache=-1

fn _material(f64 y,f64 ny) list { y< -1.6 ? CONCRETE : (ny>0.7 ? GROUND : ROCK) }

fn immersion() f64 { _ac_under }

fn submerge(bool under,f64 dt,f64 metres= -1.0) {
   "Ears under water: highs vanish, mids sink, the low end stays."
   if dt<=0.0 { return }
   ;; The surface attenuates immediately. The deeper column progressively
   ;; absorbs the remaining top end. Legacy boolean callers retain full wet.
   def f64 target=!under ? 0.0 : (metres<0.0 ? 1.0 : 1.0-0.34*exp(-0.45*metres))
   _ac_under+=(target-_ac_under)*(1.0-exp(-14.0*dt))
   if !under && _ac_under<0.000001 { _ac_under=0.0 }
   buses.water(_ac_under)
   _apply_room()
}

fn liquid(dict sample,f64 dt) {
   "WaterVolume listener result in metres. Outside beats stale depth."
   def f64 depth=float(sample.get("depth",0.0))
   submerge(bool(sample.get("inside",false)) && depth>0.0,dt,max(0.0,depth))
}

fn _dull(int band) f64 { 1.0-_ac_under*(band==0 ? 0.25 : (band==1 ? 0.80 : 0.985)) }

fn _query() ptr {
   if !_ac_q { _ac_q=trace.query() }
   _ac_q
}

;; trace.ray tests every leaf the ray's whole box overlaps, so one long ray
;; through the halls touched most of their triangles (4 fps). March in 6 m
;; steps instead: the distance to the first hit along (dx,dy,dz)*len, or -1.
def f64 STEP=6.0

fn _cast(f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz,f64 len) f64 {
   if !_ac_tree || len<=0.0 { return -1.0 }
   def ptr q=_query()
   mut f64 t=0.0
   while t<len {
      def f64 s=min(STEP,len-t)
      if trace.ray(q,_ac_tree,x+dx*t,y+dy*t,z+dz*t,dx*s,dy*s,dz*s) { return t+trace.fraction(q)*s }
      t+=s
   }
   -1.0
}

;; Fraction of the segment a->b that is free (1 if nothing is hit).
fn _free(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz) f64 {
   def f64 dx=bx-ax,dy=by-ay,dz=bz-az
   def f64 len=sqrt(dx*dx+dy*dy+dz*dz)
   if len<1e-6 { return 1.0 }
   def f64 hit=_cast(ax,ay,az,dx/len,dy/len,dz/len,len)
   hit<0.0 ? 1.0 : hit/len
}

;; Per-band transmission along the ear->source segment.
fn _transmission(f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz) list {
   mut f64 tl=1.0,tm=1.0,th=1.0
   mut int hits=0
   mut f64 x=ax,y=ay,z=az
   def ptr q=_query()
   while hits<6 {
      def f64 dx=bx-x,dy=by-y,dz=bz-z
      def f64 len=sqrt(dx*dx+dy*dy+dz*dz)
      if len<0.02 { break }
      def f64 hit=_cast(x,y,z,dx/len,dy/len,dz/len,len)
      if hit<0.0 { break }
      def f64 f=hit/len
      x+=dx*f+dx/len*0.01 y+=dy*f+dy/len*0.01 z+=dz*f+dz/len*0.01
      def list m=_material(y,trace.normal(q,1))
      tl*=float(m[3]) tm*=float(m[4]) th*=float(m[5])
      hits+=1
   }
   if hits>1 { tl=sqrt(tl) tm=sqrt(tm) th=sqrt(th) }
   [tl,tm,th]
}

fn _params(dict v) {
   def list p=v["pos"]
   def f64 px=float(p[0]),py=float(p[1]),pz=float(p[2])
   def f64 ex=float(_ac_eye[0]),ey=float(_ac_eye[1]),ez=float(_ac_eye[2])
   def f64 dx=px-ex,dy=py-ey,dz=pz-ez
   def f64 d=sqrt(dx*dx+dy*dy+dz*dz)
   def f64 inv=d>0.001 ? 1.0/d : 0.0
   def f64 att=1.0/max(d/float(v.get("near",MIN_DISTANCE)),1.0)
   ;; Volumetric occlusion: the source point and four around it.
   mut f64 seen=1.0
   if _ac_tree && d>0.3 {
      def f64 r=float(v.get("radius",0.25))
      mut int ok=0
      def list offs=[[0.0,0.0,0.0],[r,0.0,0.0],[-r,0.0,0.0],[0.0,r,0.0],[0.0,0.0,r]]
      for o in offs {
         if _free(ex,ey,ez,px+float(o[0]),py+float(o[1]),pz+float(o[2]))>=0.999 { ok+=1 }
      }
      seen=float(ok)/5.0
   }
   mut list tr=[1.0,1.0,1.0]
   if seen<0.999 && _ac_tree { tr=_transmission(ex,ey,ez,px,py,pz) }
   mut list band=[0.0,0.0,0.0]
   for k in range(3) { band[k]=exp(-float(AIR[k])*d)*(seen+(1.0-seen)*float(tr[k])) }
   ;; "spread" (0..1) widens a large source (a shoreline) toward the middle.
   def f64 side=(dx*float(_ac_right[0])+dy*float(_ac_right[1])+dz*float(_ac_right[2]))*inv*(1.0-float(v.get("spread",0.0)))
   def f64 front=d>0.001 ? (dx*float(_ac_fwd[0])+dy*float(_ac_fwd[1])+dz*float(_ac_fwd[2]))*inv : 1.0
   ;; Reflections fall off slower than the direct sound and survive walls.
   def f64 send=float(v.get("send",1.0))*sqrt(att)
   spatial.set(v["slab"],float(v["gain"])*att,float(band[0])*_dull(0),float(band[1])*_dull(1),float(band[2])*_dull(2),side,front,send)
}

fn _bounce_room() {
   if !_ac_tree { return }
   if _ac_nocache<0 { _ac_nocache=cmn.env_truthy("NY_ACOUSTICS_NOCACHE") ? 1 : 0 }
   def f64 ex=float(_ac_eye[0]),ey=float(_ac_eye[1]),ez=float(_ac_eye[2])
   if _ac_nocache==0 {
      def f64 dx=ex-_ac_last_ex,dy=ey-_ac_last_ey,dz=ez-_ac_last_ez
      if !_ac_swept_valid || _ac_tree!=_ac_last_tree || dx*dx+dy*dy+dz*dz>0.0225 {
         _ac_last_ex=ex _ac_last_ey=ey _ac_last_ez=ez
         _ac_last_tree=_ac_tree
         _ac_swept=0
         _ac_swept_valid=true
      } elif _ac_swept>=96 {
         return
      }
   }
   def ptr q=_query()
   ;; 12 rays a frame over a 96-direction Fibonacci sphere.
   mut int n=0
   while n<12 {
      def int i=_ac_ray%96
      _ac_ray+=1
      def f64 zz=1.0-2.0*(float(i)+0.5)/96.0
      def f64 rr=sqrt(max(0.0,1.0-zz*zz)),phi=float(i)*2.39996323
      mut f64 dx=cos(phi)*rr,dy=zz,dz=sin(phi)*rr
      mut f64 x=ex,y=ey,z=ez
      mut int b=0
      while b<3 {
         ;; 60 m without a hit counts as open air.
         def f64 f=_cast(x,y,z,dx,dy,dz,60.0)
         if f<0.0 {
            _ac_stats[2]=float(_ac_stats[2])+1.0
            break
         }
         def f64 nx=trace.normal(q,0),ny=trace.normal(q,1),nz=trace.normal(q,2)
         x+=dx*f y+=dy*f z+=dz*f
         def list m=_material(y,ny)
         _ac_stats[0]=float(_ac_stats[0])+f
         _ac_stats[1]=float(_ac_stats[1])+1.0
         _ac_stats[3]=float(_ac_stats[3])+float(m[0])
         _ac_stats[4]=float(_ac_stats[4])+float(m[1])
         _ac_stats[5]=float(_ac_stats[5])+float(m[2])
         def f64 dn=dx*nx+dy*ny+dz*nz
         dx-=2.0*dn*nx dy-=2.0*dn*ny dz-=2.0*dn*nz
         x+=nx*0.02 y+=ny*0.02 z+=nz*0.02
         b+=1
      }
      n+=1
   }
   _ac_swept+=12
   ;; Forget slowly (about two seconds of rays) so the room follows the player.
   for k in range(6) { _ac_stats[k]=float(_ac_stats[k])*0.97 }
}

fn _estimate(f64 dt) {
   def f64 hits=float(_ac_stats[1]),esc=float(_ac_stats[2])
   if hits+esc<1.0 { return }
   def f64 mfp=hits>0.5 ? float(_ac_stats[0])/hits : 50.0
   ;; Eyring: T=0.161 V/(-S ln(1-a)) and V/S=mfp/4. An escaped ray counts
   ;; as fully absorbed.
   mut list t=[0.0,0.0,0.0]
   for k in range(3) {
      def f64 a=min(0.95,(float(_ac_stats[3+k])+esc)/(hits+esc))
      t[k]=max(0.1,min(4.0,0.04025*mfp/(-log(1.0-a))))
   }
   def f64 closed=hits/(hits+esc)
   def f64 wet=0.55*closed*closed
   def f64 k=1.0-exp(-1.5*dt)
   for i in range(3) { _ac_room[i]=float(_ac_room[i])+(float(t[i])-float(_ac_room[i]))*k }
   _ac_room[3]=float(_ac_room[3])+(wet-float(_ac_room[3]))*k
}

fn room() list {
   "Current reverb times (low, mid, high, seconds) and wet level."
   _ac_room
}

fn response() list {
   "Effective low, mid and high decay times, followed by wet gain."
   def f64 dry=1.0-_ac_under
   [dry*float(_ac_room[0])+1.65*_ac_under,dry*float(_ac_room[1])+0.58*_ac_under,
      dry*float(_ac_room[2])+0.12*_ac_under,dry*float(_ac_room[3])+0.32*_ac_under]
}

fn _apply_room() {
   def list r=response()
   spatial.reverb_set(float(r[0]),float(r[1]),float(r[2]),float(r[3]))
}

fn listen(?ptr tree,list eye,list forward,list right,f64 dt) {
   "Move the ear and refresh every live source and the room estimate."
   _ac_tree=tree _ac_eye=eye _ac_fwd=forward _ac_right=right
   _bounce_room()
   _estimate(dt)
   _apply_room()
   update()
   _ac_frames+=1
   if _ac_frames%120==0 && cmn.env_truthy("NY_ACOUSTICS_TRACE") {
      print("[acoustics] eye",int(float(eye[1])*10.0)/10,"reverb s",_ac_room[0],_ac_room[1],_ac_room[2],"wet",_ac_room[3],"voices",_ac_voices.len)
   }
}

fn update() {
   "Refresh the live sources' direct paths and drop finished ones."
   mut list keep=[]
   for v in _ac_voices {
      if !v["loop"] && !audio.is_playing(v["voice"]) {
         ;; The mixer has dropped it; its slab is no longer read.
         free(v["slab"])
         continue
      }
      if v.get("local",false) {
         spatial.set(v["slab"],float(v["gain"]),_dull(0),_dull(1),_dull(2),float(v["side"]),1.0,float(v["send"]))
      } else { _params(v) }
      keep=keep.append(v)
   }
   _ac_voices=keep
}

fn play(any clip,list pos,f64 gain,f64 pitch=1.0,f64 radius=0.25,f64 send=1.0,bool looping=false,f64 near=3.0,int bus=0) any {
   "Play a clip at a world point through occlusion, air, head cues and the room. Returns a handle for move/stop."
   def ptr slab=spatial.new()
   if !slab { return 0 }
   def dict v={"slab":slab,"pos":pos,"gain":gain,"radius":radius,"send":send,"loop":looping,"near":near}
   _params(v)
   def voice=audio.play_spatial(clip,slab,pitch,looping,bus)
   if !voice { free(slab) return 0 }
   v["voice"]=voice
   _ac_voices=_ac_voices.append(v)
   v
}

fn play_local(any clip,f64 gain,f64 pitch=1.0,f64 side=0.0,f64 send=1.0) any {
   "Play a clip at the ear (the player's own weapon and body) with the room's reverb."
   def ptr slab=spatial.new()
   if !slab { return 0 }
   spatial.set(slab,gain,_dull(0),_dull(1),_dull(2),side,1.0,send)
   def voice=audio.play_spatial(clip,slab,pitch,false)
   if !voice { free(slab) return 0 }
   def dict v={"slab":slab,"pos":_ac_eye,"gain":gain,"loop":false,"local":true,"side":side,"send":send,"voice":voice}
   _ac_voices=_ac_voices.append(v)
   v
}

fn move(any h,list pos) { if is_dict(h) { h["pos"]=pos } }

fn stop(any h) {
   if !is_dict(h) { return }
   audio.stop(h["voice"])
   h["loop"]=false
}

fn close() {
   "Forget every source (call after the mixer has stopped)."
   for v in _ac_voices { free(v["slab"]) }
   _ac_voices=[]
   if _ac_q { free(_ac_q) _ac_q=0 }
   _ac_tree=0 _ac_last_tree=0 _ac_swept_valid=false
   _ac_swept=0 _ac_frames=0 _ac_ray=0 _ac_under=0.0
   _ac_stats=[0.0,0.0,0.0,0.0,0.0,0.0]
   _ac_room=[0.5,0.4,0.3,0.0]
   _ac_eye=[0.0,0.0,0.0] _ac_fwd=[0.0,0.0,-1.0] _ac_right=[1.0,0.0,0.0]
   spatial.reverb_set(0.5,0.4,0.3,0.0)
   buses.water(0.0)
   spatial.reverb_clear()
}
