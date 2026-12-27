;; Offline sound synthesis for the practice range. Every clip starts from a
;; physical event: a pressure pulse, a struck bar or plate, rubbed cloth.
;; Filters are topology-preserving, partials stay below 12 kHz and the room
;; is a small feedback network, so nothing aliases and tails stay smooth.
;;
;; Finished clips are cached on disk (cache_dir()/synth/<version>/), one
;; s16 stereo file per call and arguments. The version digests this file's
;; size and mtime (the executable's in an installed build) with
;; CACHE_EDITION and the rate, so editing the synthesis regenerates and
;; older versions are removed. NY_SYNTH_CACHE=0 turns it off.
module core.os.sound.game.synth(footstep,surf,breeze,bird,spring,shot,strike,plate,thud,swish,service,release,marker,boom,casing,clunk,crate,whoosh,chime,hushed,tail,rocket,splash,zap,scrape,servo,beat,gale,click)
use core
use core.math (sin,cos,exp,sqrt,tan)
use core.os.sound.source as source
use core.os (file_write,file_rename,file_remove)
use core.os.path as path
use core.os.fs as fs
use core.os.sys as sys
use core.math.hash as digest
use core.common as cmn
use core.str (str_slice)

def f64 RATE=48000.0
def f64 TURN=6.283185307179586
mut int _syn_seed=1

;; Raise when clips change without this file changing.
def int CACHE_EDITION=2
mut str _syn_dir=""
mut str _syn_pending=""

fn _stamp(str file) str {
   "Size and mtime (with nanoseconds) of `file`; empty when missing."
   #linux {
      def ptr info=malloc(256)
      if !info { return "" }
      defer { free(info) }
      mut number=332
      #aarch64 { number=291 } #endif
      if sys.syscall(number,-100,file,0,2047,info)!=0 { return "" }
      return to_str(load64_i(info,40))+"."+to_str(load64_i(info,112))+"."+to_str(load32(info,120))
   }
   #endif
   ""
}

fn _cache_dir() str {
   "This version's clip folder, made on first use; empty when off."
   if _syn_dir!="" { return _syn_dir=="-" ? "" : _syn_dir }
   _syn_dir="-"
   if cmn.env_falsey("NY_SYNTH_CACHE") { return "" }
   def str src=path.resolve_repo_asset("core/os/sound/game/synth.ny")
   def str stamp=src.len>0 ? _stamp(src) : "exe="+_stamp("/proc/self/exe")
   if stamp=="" || stamp=="exe=" { return "" }
   def str key=str_slice(digest.sha256_hex("synth-"+to_str(CACHE_EDITION)+"|"+to_str(RATE)+"|"+stamp),0,16)
   def str top=path.join(path.cache_dir(),"synth")
   if !fs.is_dir(top) { _=fs.make_dir(top) }
   def str dir=path.join(top,key)
   if !fs.is_dir(dir) {
      ;; A new version: drop the clips of older ones.
      for name in fs.list_dir(top) {
         def str old=path.join(top,to_str(name))
         if !fs.is_dir(old) { continue }
         for clip in fs.list_dir(old) { _=file_remove(path.join(old,to_str(clip))) }
         _=fs.remove_dir(old)
      }
      _=fs.make_dir(dir)
   }
   if fs.is_dir(dir) { _syn_dir=dir }
   _syn_dir=="-" ? "" : _syn_dir
}

fn _recall(str name) list {
   "The cached clip for this call, or [] after noting where _finish stores it."
   _syn_pending=""
   def str dir=_cache_dir()
   if dir=="" { return [] }
   def str file=path.join(dir,name+".pcm")
   ;; Straight into the clip buffer: a file string per sound would stay behind
   ;; when the program runs without collection.
   mut int fd= -1
   match sys.sys_open(file,0,0) { ok(h) -> { fd=int(h) } err(e) -> { _=e } }
   if fd>=0 {
      mut int room=262144,n=0
      mut ptr pcm=malloc(room)
      while pcm {
         mut int k=0
         match sys.sys_read(fd,pcm+n,room-n) { ok(r) -> { k=int(r) } err(e) -> { _=e } }
         if k<=0 { break }
         n+=k
         if n==room {
            def ptr wider=malloc(room*2)
            if wider { memcpy(wider,pcm,n) }
            free(pcm)
            pcm=wider room*=2
         }
      }
      _=sys.sys_close_quiet(fd)
      if pcm && n>=4 && n%4==0 { return source.make_memory_source(pcm,n,2,int(RATE),16) }
      if pcm { free(pcm) }
   }
   _syn_pending=file
   []
}

fn _keep(ptr pcm,int n) {
   "Store a finished clip under the pending name, atomically."
   if _syn_pending=="" { return }
   def str file=_syn_pending
   _syn_pending=""
   mut b=bytes(n)
   memcpy(b,pcm,n)
   def str part=file+".part"
   match file_write(part,b) {
      ok(k) -> { if int(k)!=n { _=file_remove(part) return } }
      err(e) -> { _=e return }
   }
   match file_rename(part,file) { ok(z) -> { _=z } err(e) -> { _=e _=file_remove(part) } }
}

fn _seed(int s) { _syn_seed=((s*1103515245+12345)>>3)&0x3fffffff }

fn _noise() f64 {
   _syn_seed=(_syn_seed*1103515245+12345)&0x7fffffff
   float((_syn_seed>>12)&0xffff)/32767.5-1.0
}

;; A clip in progress: the frame count, then a stereo mix of two f64 per frame.
fn _open(f64 seconds) ptr {
   def int frames=int(seconds*RATE)
   def ptr clip=malloc(16+frames*16)
   memset(clip,0,16+frames*16)
   f64buf_store(clip,0,float(frames))
   clip
}

fn _mix(ptr clip) ptr { ptr_add(clip,16) }

fn _frames(ptr clip) int { int(f64buf_load(clip,0)) }

fn _finish(ptr clip,f64 peak,bool tail=true) list {
   "Remove the offset, soften the end, scale to the peak and store as s16. Frees the mix."
   def ptr mix=_mix(clip)
   def int frames=_frames(clip)
   mut f64 top=0.0001,xl=0.0,xr=0.0,yl=0.0,yr=0.0
   for i in range(frames) {
      ;; 18 Hz high-pass.
      def f64 l=f64buf_load(mix,i*2),r=f64buf_load(mix,i*2+1)
      yl=0.99765*(yl+l-xl) yr=0.99765*(yr+r-xr)
      xl=l xr=r
      f64buf_store(mix,i*2,yl) f64buf_store(mix,i*2+1,yr)
      if yl*yl>top { top=yl*yl }
      if yr*yr>top { top=yr*yr }
   }
   def f64 gain=32000.0*peak/sqrt(top)
   def ptr pcm=malloc(frames*4)
   for i in range(frames) {
      ;; Ramp individual transients over 0.25 ms. Ambient loops already
      ;; crossfade at the seam and must retain their endpoint levels.
      def f64 left=float(frames-1-i)/2400.0
      def f64 attack=tail && i<12 ? float(i)/12.0 : 1.0
      def f64 g=gain*attack*(tail && left<1.0 ? left*left*(3.0-2.0*left) : 1.0)
      store16(pcm,int(f64buf_load(mix,i*2)*g),i*4)
      store16(pcm,int(f64buf_load(mix,i*2+1)*g),i*4+2)
   }
   free(clip)
   _keep(pcm,frames*4)
   source.make_memory_source(pcm,frames*4,2,int(RATE),16)
}

;; Rounds peaks off without folding harmonics back.
fn _soft(f64 x) f64 { x/sqrt(1.0+x*x) }

;; State-variable filter over a mono ramp of cutoffs. `kind`: 0 low, 1 band.
;; Adds noise * envelope(attack, decay) to the mix.
fn _air(ptr clip,f64 at,f64 gain,f64 attack,f64 decay,f64 from,f64 to,f64 sweep,f64 q,int kind,f64 spread) {
   def ptr mix=_mix(clip)
   def int first=int(at*RATE),frames=_frames(clip)
   def int sides=spread>0.0 ? 2 : 1
   for side in range(sides) {
      mut f64 a=0.0,b=0.0,g=0.0,d=0.0
      def f64 k=1.0/q
      for i in range(first,frames) {
         def f64 t=float(i-first)/RATE
         def f64 level=exp(-decay*t)
         if level<0.0004 { break }
         ;; Coefficients move slowly; refresh them every 16 frames.
         if (i-first)%16==0 {
            g=tan(3.14159265359*(to+(from-to)*exp(-sweep*t))/RATE)
            d=1.0/(1.0+g*(g+k))
         }
         def f64 v=_noise()-b
         def f64 band=d*(a+g*v)
         def f64 lowp=b+g*band
         mut f64 x=lowp
         if kind==1 { x=k*band }
         a=2.0*band-a
         b=2.0*lowp-b
         def f64 y=gain*x*level*(1.0-exp(-attack*t))
         if spread>0.0 {
            f64buf_store(mix,i*2+side,f64buf_load(mix,i*2+side)+y*(1.0+spread))
            f64buf_store(mix,i*2+1-side,f64buf_load(mix,i*2+1-side)+y*(1.0-spread))
         } else {
            f64buf_store(mix,i*2,f64buf_load(mix,i*2)+y)
            f64buf_store(mix,i*2+1,f64buf_load(mix,i*2+1)+y)
         }
      }
   }
}

;; One damped partial. High modes die sooner, as in solid metal.
fn _mode(ptr clip,f64 at,f64 gain,f64 pitch,f64 decay,f64 phase=0.0,f64 pan=0.0) {
   if pitch>12000.0 || gain==0.0 { return }
   def ptr mix=_mix(clip)
   def int first=int(at*RATE),frames=_frames(clip)
   def f64 w=TURN*pitch/RATE,fall=exp(-decay/RATE)
   ;; Two-term recurrence: no sine call per frame.
   def f64 c=2.0*fall*sin(w+1.57079632679),e=fall*fall
   mut f64 y1=sin(phase-w)/fall,y2=sin(phase-2.0*w)/e
   mut int i=first
   def int last=first+int(8.0*RATE/decay)
   while i<frames && i<last {
      def f64 y=c*y1-e*y2
      y2=y1 y1=y
      def f64 t=float(i-first)
      def f64 v=gain*y*(t<24.0 ? t/24.0 : 1.0)
      f64buf_store(mix,i*2,f64buf_load(mix,i*2)+v*(1.0-pan))
      f64buf_store(mix,i*2+1,f64buf_load(mix,i*2+1)+v*(1.0+pan))
      i+=1
   }
}

;; Free bar and flat plate mode ratios.
mut list _bar=[1.0,2.756,5.404,8.933]
mut list _flat=[1.0,1.594,2.136,2.296,2.653,2.918,3.156,3.501,4.060,4.601,5.132]

fn _tap(ptr clip,f64 at,f64 gain,f64 pitch,f64 decay,f64 pan=0.0) {
   "Small steel part: bar modes under a short contact click."
   for i in range(4) {
      def f64 r=float(_bar[i])
      _mode(clip,at,gain/(1.0+0.75*float(i)),pitch*r,decay*(0.7+0.3*r),0.0,pan)
   }
   _air(clip,at,gain*0.9,9000.0,900.0,3.2*pitch,2.4*pitch,300.0,0.9,1,0.0)
}

;; Late sound of an open hall. Four delays feed each other through a
;; lossless mix; a one-pole filter in each loop darkens the tail.
fn _hall(ptr clip,f64 gain,f64 seconds,f64 dark) {
   def ptr mix=_mix(clip)
   def int frames=_frames(clip)
   def list sizes=[1433,1867,2309,2903]
   def int span=3072
   def ptr lines=malloc(4*span*8)
   memset(lines,0,4*span*8)
   def ptr s=malloc(8*16)
   memset(s,0,8*16)
   for k in range(4) { f64buf_store(s,4+k,exp(-6.9078*float(sizes[k])/(seconds*RATE))) }
   def int n0=sizes[0],n1=sizes[1],n2=sizes[2],n3=sizes[3]
   def f64 g0=f64buf_load(s,4),g1=f64buf_load(s,5),g2=f64buf_load(s,6),g3=f64buf_load(s,7)
   mut f64 a0=0.0,a1=0.0,a2=0.0,a3=0.0,cut=0.0
   for i in range(frames) {
      def f64 x=0.5*(f64buf_load(mix,i*2)+f64buf_load(mix,i*2+1))
      ;; Keep the lowest octave out of the room, where it only muddies.
      cut+=0.018*(x-cut)
      def f64 feed=x-cut
      a0+=dark*(f64buf_load(lines,i%n0)*g0-a0)
      a1+=dark*(f64buf_load(lines,span+i%n1)*g1-a1)
      a2+=dark*(f64buf_load(lines,2*span+i%n2)*g2-a2)
      a3+=dark*(f64buf_load(lines,3*span+i%n3)*g3-a3)
      def f64 half=0.5*(a0+a1+a2+a3)
      f64buf_store(lines,i%n0,feed+a0-half)
      f64buf_store(lines,span+i%n1,feed+a1-half)
      f64buf_store(lines,2*span+i%n2,a2-half-feed)
      f64buf_store(lines,3*span+i%n3,a3-half-feed)
      f64buf_store(mix,i*2,f64buf_load(mix,i*2)+gain*(a0-0.6*a2+0.4*a3))
      f64buf_store(mix,i*2+1,f64buf_load(mix,i*2+1)+gain*(a1-0.6*a3+0.4*a2))
   }
   free(lines) free(s)
}

fn _drive(ptr clip,f64 amount) {
   def ptr mix=_mix(clip)
   for i in range(_frames(clip)*2) { f64buf_store(mix,i,_soft(amount*f64buf_load(mix,i))) }
}

fn _blast(ptr clip,f64 at,f64 gain,f64 width) {
   "Friedlander pulse: a sharp front, then a shallow suction behind it."
   def ptr mix=_mix(clip)
   def int first=int(at*RATE)
   mut f64 smooth=0.0
   for i in range(first,_frames(clip)) {
      def f64 t=float(i-first)/RATE
      if t>12.0*width { break }
      smooth+=0.62*((1.0-t/width)*exp(-t/width)-smooth)
      f64buf_store(mix,i*2,f64buf_load(mix,i*2)+gain*smooth)
      f64buf_store(mix,i*2+1,f64buf_load(mix,i*2+1)+gain*smooth)
   }
}

fn _drop(ptr clip,f64 at,f64 gain,f64 from,f64 to,f64 sweep,f64 decay) {
   "Sine that falls onto its final pitch: the push felt in the chest."
   def ptr mix=_mix(clip)
   def int first=int(at*RATE)
   for i in range(first,_frames(clip)) {
      def f64 t=float(i-first)/RATE
      def f64 level=exp(-decay*t)
      if level<0.0005 { break }
      def f64 y=gain*level*(1.0-exp(-700.0*t))*sin(TURN*(to*t+(from-to)*(1.0-exp(-sweep*t))/sweep))
      f64buf_store(mix,i*2,f64buf_load(mix,i*2)+y)
      f64buf_store(mix,i*2+1,f64buf_load(mix,i*2+1)+y)
   }
}

fn shot(int tool,int variant) list {
   "One gunshot: 0 pistol, 1 rifle, 2 heavy, 3 marksman, 4 the AK-12. Variants differ slightly in pitch and noise."
   def list cached=_recall("shot"+"-"+to_str(tool)+"-"+to_str(variant)) if cached.len>0 { return cached }
   def f64 v=1.0+0.025*(float(variant)-1.0)
   _seed(911+tool*77+variant*13)
   def bool rifle=tool==1 || tool==4
   def ptr clip=_open(tool==3 ? 1.45 : rifle ? 0.75 : (tool==0 ? 0.80 : 1.15))
   def f64 width=v*(tool==0 ? 0.00062 : (tool==1 ? 0.00050 : (tool==4 ? 0.00068 : 0.00105)))
   ;; Muzzle pulse, then the same pulse off the floor a moment later.
   _blast(clip,0.0,3.4,width)
   _blast(clip,0.0041*v,-1.1,width*1.7)
   ;; Escaping gas: wide at first, then only its body.
   _air(clip,0.0,tool==2 ? 3.6 : 3.0,6000.0,tool==1 ? 62.0 : (tool==0 ? 54.0 : (tool==4 ? 50.0 : 34.0)),5200.0*v,(tool==2 ? 520.0 : 820.0)*v,150.0,0.62,0,0.0)
   _air(clip,0.0,tool==1 ? 1.35 : 1.5,8500.0,rifle ? 78.0 : (tool==0 ? 68.0 : 52.0),5100.0,2350.0,85.0,0.6,1,0.0)
   ;; Report body: noise through a low-pass closing onto the chest range,
   ;; so the weight comes from air, not a tone.
   _air(clip,0.0,tool==2 ? 2.4 : 1.8,4000.0,tool==2 ? 16.0 : 24.0,1400.0*v,(tool==2 ? 180.0 : 240.0)*v,40.0,0.8,0,0.25)
   _drop(clip,0.0,tool==0 ? 0.42 : (tool==1 ? 0.42 : 0.44),tool==2 ? 165.0 : 215.0,v*(tool==0 ? 78.0 : (tool==1 ? 66.0 : (tool==4 ? 55.0 : 47.0))),46.0,tool==2 ? 14.0 : 21.0)
   if tool==3 {
      ;; A short crack and two later returns from the range walls.
      _blast(clip,0.001,2.1,0.00031*v)
      _blast(clip,0.094*v,0.67,width*2.1)
      _blast(clip,0.173*v,-0.38,width*2.8)
   }
   ;; Short, low receiver resonance carries the report on small speakers.
   _mode(clip,0.008,tool==1 ? 0.12 : 0.18,(tool==0 ? 265.0 : 188.0)*v,51.0)
   _drive(clip,1.06)
   ;; No baked room: the acoustics (acoustics.ny, spatial.ny) add the room
   ;; the shooter actually stands in, dry on the meadow, ringing in halls.
   ;; Slide or bolt travels back, then home, just behind the blast.
   if tool==4 {
      ;; Its long stroke piston: a heavier carrier, heard as low steel.
      _mode(clip,0.026,0.13,238.0*v,34.0,0.4,0.05) _mode(clip,0.027,0.07,611.0*v,52.0,1.0,-0.05)
   }
   def f64 back=tool==0 ? 0.034 : (rifle ? 0.030 : 0.052)
   _tap(clip,back,0.040,1650.0*v,120.0,0.06)
   _tap(clip,back+(rifle ? 0.030 : 0.042),0.052,1240.0*v,95.0,0.06)
   _finish(clip,0.90)
}

fn boom(int variant) list {
   "Barrel explosion, game style: one hard punch, a short crunchy body and a dark tail. Tight rather than a long simulated roar."
   def list cached=_recall("boom"+"-"+to_str(variant)) if cached.len>0 { return cached }
   def f64 v=1.0+0.04*(float(variant)-0.5)
   _seed(1301+variant*29)
   def ptr clip=_open(2.0)
   ;; Punch: a fast pulse and a kick that drops from 150 to 48 Hz in 0.1 s.
   _blast(clip,0.0,2.6,0.0028*v)
   _drop(clip,0.0,0.75,150.0*v,52.0*v,26.0,13.0)
   ;; Crunch: dense low-mid noise that closes fast; no high hiss.
   _air(clip,0.0,4.4,2500.0,9.0,1800.0*v,220.0,14.0,0.75,0,0.3)
   _air(clip,0.0,2.0,4000.0,22.0,1100.0,450.0,18.0,1.0,1,0.25)
   ;; Tail: a dark rumble that settles under a second.
   _air(clip,0.03,2.0,40.0,3.2,330.0,90.0,2.4,0.8,0,0.5)
   ;; A few chunky debris knocks, low and dull.
   for k in range(5) {
      def f64 at=0.22+0.16*float(k)+0.04*_noise()
      _air(clip,at,0.30*(1.0-0.13*float(k)),3500.0,55.0,1300.0,500.0,30.0,0.9,0,0.6*_noise())
   }
   _drive(clip,2.2)
   ;; The room comes from the acoustics at play time.
   _finish(clip,0.95)
}

fn clunk(int variant) list {
   "A dropped weapon: a dull polymer and steel body hitting the floor, a short low rattle of loose parts, then one smaller bounce."
   def list cached=_recall("clunk"+"-"+to_str(variant)) if cached.len>0 { return cached }
   _seed(3701+variant*53)
   def f64 v=1.0+0.05*(float(variant)-1.0)
   def ptr clip=_open(0.40)
   for hop in range(2) {
      def f64 at=hop==0 ? 0.0 : 0.072+0.01*_noise()
      def f64 g=hop==0 ? 1.0 : 0.38
      _drop(clip,at,0.11*g,128.0*v,82.0*v,60.0,40.0)
      _air(clip,at,1.25*g,6000.0,42.0,1300.0*v,260.0,40.0,0.8,0,0.15)
      ;; Loose steel parts: low, close partials that die fast.
      _mode(clip,at+0.002,0.09*g,410.0*v,52.0,0.3,0.1)
      _mode(clip,at+0.004,0.07*g,668.0*v,70.0,1.1,-0.1)
      _mode(clip,at+0.006,0.05*g,1090.0*v,95.0,2.0,0.05)
      _air(clip,at+0.01,0.30*g,900.0,38.0,1900.0,1100.0,20.0,1.0,1,0.3)
   }
   _finish(clip,0.78)
}

fn crate(int variant) list {
   "A wooden crate landing: hollow box modes over a soft knock of noise."
   def list cached=_recall("crate"+"-"+to_str(variant)) if cached.len>0 { return cached }
   _seed(3901+variant*71)
   def f64 v=1.0+0.06*(float(variant)-1.0)
   def ptr clip=_open(0.30)
   _air(clip,0.0,1.3,5000.0,36.0,1100.0*v,240.0,35.0,0.8,0,0.2)
   _mode(clip,0.0,0.09,176.0*v,38.0,0.2,0.05)
   _mode(clip,0.0,0.11,402.0*v,44.0,0.9,-0.08)
   _mode(clip,0.0,0.07,731.0*v,62.0,1.7,0.08)
   _drop(clip,0.0,0.09,120.0*v,80.0*v,50.0,36.0)
   _finish(clip,0.76)
}

fn whoosh(f64 seconds,int seed) list {
   "A limb or blade cutting air: a low band that sweeps up and back down while it passes, no hiss."
   def list cached=_recall("whoosh"+"-"+to_str(seconds)+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(seconds)
   def ptr mix=_mix(clip)
   def int frames=_frames(clip)
   for side in range(2) {
      mut f64 a=0.0,b=0.0,g=0.0,d=0.0
      for i in range(frames) {
         def f64 t=float(i)/float(frames)
         ;; Fast rise, slower fall, peaking a third of the way in.
         def f64 hump=t<0.33 ? sin(4.76*t) : cos(2.34*(t-0.33))
         if i%16==0 {
            g=tan(3.14159265359*(150.0+430.0*hump)/RATE)
            d=1.0/(1.0+g*(g+1.1))
         }
         def f64 v=_noise()-b
         def f64 band=d*(a+g*v),lowp=b+g*band
         a=2.0*band-a
         b=2.0*lowp-b
         def f64 y=(0.65*band+0.35*lowp)*hump*hump
         f64buf_store(mix,i*2+side,f64buf_load(mix,i*2+side)+y*(1.0+(side==0 ? -0.4 : 0.4)*(t-0.4)))
      }
   }
   _finish(clip,0.70)
}

fn casing(int variant) list {
   "Spent brass on a hard floor: a thin tube rings in several inharmonic partials for a few tens of milliseconds, over a gritty contact, then hops twice more, each softer."
   def list cached=_recall("casing"+"-"+to_str(variant)) if cached.len>0 { return cached }
   _seed(3301+variant*61)
   def f64 v=1.0+0.06*(float(variant)-1.0)
   def ptr clip=_open(0.42)
   ;; Thin-walled tube modes (shell bending), not a free bar.
   def list ratio=[1.0,1.53,2.19,2.94,3.81]
   mut f64 at=0.0,hit=1.0
   for hop in range(3) {
      def f64 pan=0.25*_noise()
      for k in range(5) {
         def f64 r=float(ratio[k])*(1.0+0.012*_noise())
         _mode(clip,at,0.11*hit/(1.0+0.6*float(k)),2900.0*v*r,(70.0+38.0*float(k))*(1.0+0.6*float(hop)),0.7*float(k),pan)
      }
      ;; The contact itself: a short grain of noise, darker than the ring.
      _air(clip,at,0.55*hit,16000.0,420.0,3800.0,1600.0,200.0,0.9,1,pan)
      _air(clip,at,0.30*hit,9000.0,260.0,900.0,500.0,100.0,0.8,0,0.0)
      at+=(0.085+0.03*_noise())*(1.0-0.35*float(hop))
      hit*=0.42
   }
   _finish(clip,0.62)
}

fn strike(f64 pitch,f64 decay,f64 seconds,int seed) list {
   "Small steel contact."
   def list cached=_recall("strike"+"-"+to_str(pitch)+"-"+to_str(decay)+"-"+to_str(seconds)+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(seconds)
   _tap(clip,0.0,0.7,pitch,decay)
   _finish(clip,0.80)
}

fn marker(int seed) list {
   "Hit confirmation: a tight tick over a soft wooden body, gone in 80 ms."
   def list cached=_recall("marker"+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(0.08)
   ;; Two inharmonic upper partials give the tick its edge; a low body
   ;; partial keeps it from sounding like a click track.
   _mode(clip,0.0,0.42,2870.0,150.0)
   _mode(clip,0.0,0.22,4410.0,210.0,0.6)
   _mode(clip,0.0,0.30,1180.0,95.0,0.3)
   _air(clip,0.0,0.45,14000.0,750.0,7200.0,4300.0,260.0,0.8,1,0.0)
   ;; A transient, not a loop: take the normal end fade so it stops on 0.
   _finish(clip,0.74)
}

fn chime(int seed) list {
   "Pickup: two glassy bell notes a fifth apart (A5, then E6 70 ms later), 0.45 s."
   def list cached=_recall("chime"+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(0.45)
   for note in [[0.0,880.0,-0.15],[0.07,1318.5,0.15]] {
      def f64 at=float(note[0]),f=float(note[1]),pan=float(note[2])
      ;; A bell-like set: the fundamental rings longest, the upper
      ;; partials (2, 3 and an inharmonic 4.2) sparkle and die first.
      _mode(clip,at,0.34,f,9.0,0.0,pan)
      _mode(clip,at,0.16,f*2.0,14.0,0.3,pan)
      _mode(clip,at,0.09,f*3.0,22.0,0.7,pan)
      _mode(clip,at,0.05,f*4.2,34.0,0.2,pan)
   }
   _finish(clip,0.62)
}

fn plate(f64 pitch,f64 seconds,int seed) list {
   "Hanging steel target. Each mode is a close pair, so the ring beats slowly."
   def list cached=_recall("plate"+"-"+to_str(pitch)+"-"+to_str(seconds)+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(seconds)
   for i in range(_flat.len) {
      def f64 r=float(_flat[i])
      def f64 gain=(i%3==1 ? 0.75 : 0.5)/(0.7+0.3*r),fall=(4.2+2.9*r+0.58*r*r)/seconds
      def f64 pan=i%2==0 ? 0.22 : -0.22
      _mode(clip,0.0,gain,pitch*r,fall,0.3*float(i),pan)
      _mode(clip,0.0,gain*0.6,pitch*r*1.0035+1.3,fall*1.1,1.1*float(i),-pan)
   }
   _air(clip,0.0,1.15,6700.0,440.0,4900.0,2200.0,200.0,0.8,1,0.0)
   _drop(clip,0.0,0.7,320.0,170.0,60.0,38.0)
   _finish(clip,0.82)
}

fn thud(f64 pitch,f64 bright,f64 decay,f64 seconds,int seed) list {
   "Soft mass on a hard floor: palm, hip or grit."
   def list cached=_recall("thud"+"-"+to_str(pitch)+"-"+to_str(bright)+"-"+to_str(decay)+"-"+to_str(seconds)+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(seconds)
   ;; Mostly the dull noise of the contact; the falling sine is only body.
   _drop(clip,0.0,0.34,pitch*1.9,pitch,70.0,decay*1.3)
   _air(clip,0.0,1.5,3200.0,decay*1.8,bright*0.55,pitch*2.4,60.0,0.75,0,0.15)
   _air(clip,0.0,1.1,2600.0,decay*1.5,bright,bright*0.35,55.0,0.7,0,0.0)
   _air(clip,0.004,0.22,1800.0,decay*0.9,bright*2.2,bright,30.0,0.8,1,0.35)
   _finish(clip,0.80)
}

fn swish(f64 seconds,f64 from,f64 to,int seed) list {
   "Cloth and air: a band of noise that opens and closes while it crosses the ears."
   def list cached=_recall("swish"+"-"+to_str(seconds)+"-"+to_str(from)+"-"+to_str(to)+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(seconds)
   def ptr mix=_mix(clip)
   def int frames=_frames(clip)
   for side in range(2) {
      mut f64 a=0.0,b=0.0,g=0.0,d=0.0
      for i in range(frames) {
         def f64 t=float(i)/float(frames)
         def f64 hump=sin(3.14159265359*t)
         if i%16==0 {
            g=tan(3.14159265359*(from+(to-from)*hump)/RATE)
            d=1.0/(1.0+g*(g+1.5))
         }
         def f64 v=_noise()-b
         def f64 band=d*(a+g*v),lowp=b+g*band
         a=2.0*band-a
         b=2.0*lowp-b
         ;; Weave: the level flutters a little, as folds slide over folds.
         def f64 y=band*hump*hump*(0.86+0.14*sin(TURN*19.0*seconds*t+float(side)))
         f64buf_store(mix,i*2+side,f64buf_load(mix,i*2+side)+y*(1.0+(side==0 ? -0.5 : 0.5)*(t-0.5)))
      }
   }
   _finish(clip,0.70)
}

fn _clack(ptr clip,f64 at,f64 gain,f64 body,f64 bright,f64 pan=0.0) {
   "A part snapping home in the hand: a bright grain, a dull body, and close modes that die at once."
   _air(clip,at,gain*0.9,24000.0,780.0,bright*1.2,bright,400.0,0.75,1,0.0)
   _air(clip,at,gain*1.1,9000.0,170.0,body*1.6,body,120.0,0.6,1,0.0)
   def list ratio=[1.0,1.37,1.83,2.41,3.12]
   for k in range(5) {
      def f64 r=float(ratio[k])*(1.0+0.015*_noise())
      _mode(clip,at+0.0006*float(k),gain*0.10/(1.0+0.5*float(k)),body*r,240.0+110.0*float(k),0.9*float(k),pan)
   }
}

fn service(int part,int seed) list {
   "Reload steps: 0 magazine out, 1 magazine in, 2 bolt home, 3 dry trigger."
   def list cached=_recall("service"+"-"+to_str(part)+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(part==3 ? 0.06 : 0.26)
   if part==0 {
      ;; The release button, then the magazine sliding free of the well.
      _clack(clip,0.0,0.55,820.0,3600.0,-0.1)
      _air(clip,0.010,0.20,60.0,16.0,1500.0,800.0,10.0,1.1,1,0.25)
      _clack(clip,0.135,0.16,520.0,2300.0,0.1)
   } elif part==1 {
      ;; A short scrape up the well, the seat, and the catch a moment later.
      _air(clip,0.0,0.22,180.0,40.0,1300.0,2000.0,25.0,1.1,1,0.2)
      _clack(clip,0.050,1.00,430.0,2900.0)
      _clack(clip,0.062,0.45,950.0,4200.0,0.05)
   } elif part==2 {
      ;; The handle pulled back over the spring, then let go: chk-chk.
      _air(clip,0.0,0.24,90.0,26.0,2600.0,1500.0,18.0,1.2,1,0.3)
      _clack(clip,0.0,0.40,700.0,3300.0)
      _clack(clip,0.085,0.95,560.0,3000.0)
      _clack(clip,0.094,0.38,1250.0,4600.0,0.05)
   } else { _clack(clip,0.0,0.6,1100.0,4200.0) }
   _finish(clip,0.80)
}

fn _wrap(ptr clip,f64 fade) list {
   "Cross the end of a clip into its start, for a loop without a seam."
   def int all=_frames(clip),n=int(fade*RATE),keep=all-n
   def ptr mix=_mix(clip)
   for i in range(n) {
      def f64 t=float(i)/float(n),a=sqrt(t),b=sqrt(1.0-t)
      for side in range(2) { f64buf_store(mix,i*2+side,f64buf_load(mix,i*2+side)*a+f64buf_load(mix,(keep+i)*2+side)*b) }
   }
   f64buf_store(clip,0,float(keep))
   _finish(clip,0.80,false)
}

fn footstep(str ground,int variant) list {
   "One step on grass, sand, rock or in water."
   def list cached=_recall("footstep"+"-"+to_str(ground)+"-"+to_str(variant)) if cached.len>0 { return cached }
   _seed(1500+variant*37+ground.len*101)
   def f64 v=1.0+0.07*(float(variant)-1.0)
   def ptr clip=_open(ground=="water" ? 0.42 : 0.24)
   if ground=="grass" {
      ;; Muffled: a soft heel into turf, the sole rolling onto the toe,
      ;; and stems brushing low and quiet. No bright crackle.
      _drop(clip,0.0,0.14,96.0*v,72.0,55.0,44.0)
      _air(clip,0.0,1.10,700.0,30.0,430.0*v,220.0,24.0,1.40,1,0.12)
      _air(clip,0.058+0.01*_noise(),0.42,500.0,34.0,620.0*v,260.0,20.0,0.70,0,0.18)
      for i in range(2) { _air(clip,0.020+0.045*float(i)+0.008*_noise(),0.10,420.0,58.0,(1350.0+260.0*_noise())*v,980.0,18.0,0.60,1,0.35) }
   } elif ground=="sand" {
      ;; Grains shear under the heel and again under the toe.
      _drop(clip,0.0,0.18,92.0*v,58.0,60.0,55.0)
      _air(clip,0.0,0.62,260.0,27.0,2300.0*v,900.0,14.0,0.6,0,0.12)
      _air(clip,0.055,0.50,190.0,30.0,3200.0*v,1500.0,16.0,0.7,1,0.20)
   } elif ground=="water" {
      _drop(clip,0.0,0.50,150.0*v,62.0,30.0,22.0)
      _air(clip,0.0,0.95,420.0,17.0,2600.0*v,620.0,9.0,0.7,0,0.35)
      for i in range(6) { _drop(clip,0.05+0.040*float(i)+0.012*_noise(),0.105,(440.0+170.0*_noise())*v,(810.0+290.0*_noise())*v,38.0,62.0) }
   } elif ground=="metal" {
      ;; Heel on a steel plate: a dull knock, then the plate rings a little,
      ;; inharmonic and short so a run does not turn into chimes.
      _drop(clip,0.0,0.20,150.0*v,104.0,90.0,62.0)
      _air(clip,0.0,0.55,4200.0,80.0,2100.0*v,900.0,50.0,1.0,0,0.1)
      _mode(clip,0.002,0.075,(612.0+18.0*_noise())*v,24.0,0.0,-0.05)
      _mode(clip,0.002,0.050,(1427.0+40.0*_noise())*v,31.0,0.4,0.05)
      _mode(clip,0.002,0.030,(2573.0+60.0*_noise())*v,40.0,1.1,0.0)
      _mode(clip,0.041,0.035,(1427.0+40.0*_noise())*v,36.0,0.7,0.04)
   } elif ground=="wood" {
      ;; Heel on boards: a hollow mid thump from the cavity under the deck.
      _drop(clip,0.0,0.26,180.0*v,118.0,70.0,52.0)
      _mode(clip,0.001,0.070,(232.0+8.0*_noise())*v,30.0,0.0,0.0)
      _air(clip,0.0,0.60,3800.0,60.0,900.0*v,480.0,40.0,1.4,0,0.1)
      _air(clip,0.038,0.18,1400.0,55.0,1300.0*v,700.0,30.0,1.0,1,0.2)
   } else {
      ;; Heel on stone: a short dull knock of noise, a little grit after.
      _drop(clip,0.0,0.24,165.0*v,96.0,90.0,70.0)
      _air(clip,0.0,0.85,5000.0,70.0,1500.0*v,420.0,60.0,0.8,0,0.1)
      _tap(clip,0.0,0.20,870.0*v,190.0,0.0)
      _air(clip,0.001,0.22,2200.0,80.0,3000.0*v,1600.0,40.0,0.9,1,0.1)
      _air(clip,0.040,0.10,1100.0,60.0,2400.0*v,1400.0,30.0,0.9,1,0.2)
   }
   _finish(clip,0.72)
}

;; Noise through a moving low-pass on each ear, under a slow envelope.
fn _wash(ptr clip,f64 gain,f64 low_hz,f64 high_hz,f64 period,f64 shift,f64 rest,f64 lean) {
   def ptr mix=_mix(clip)
   for side in range(2) {
      mut f64 a=0.0,b=0.0,c=0.0,k=0.0,level=0.0
      for i in range(_frames(clip)) {
         if i%32==0 {
            def f64 t=float(i)/RATE/period+shift+0.03*float(side)
            def f64 u=t-float(int(t))
            ;; Quick rise, long draw back.
            def f64 swell=u<0.28 ? 0.5-0.5*cos(3.14159265*u/0.28) : exp(-3.4*(u-0.28))
            level=rest+(1.0-rest)*swell
            k=1.0-exp(-TURN*(low_hz+(high_hz-low_hz)*swell)/RATE)
         }
         a+=k*(_noise()-a) b+=k*(a-b) c+=0.0022*(b-c)
         f64buf_store(mix,i*2+side,f64buf_load(mix,i*2+side)+gain*level*(b-c)*(1.0+(side==0 ? -lean : lean)))
      }
   }
}

fn surf(int seed) list {
   "Seamless shore: three trains of small waves that never line up."
   def list cached=_recall("surf"+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(16.0)
   ;; Mostly the low roll of the water; the hiss of a breaking crest stays
   ;; under 2.4 kHz and comes only with each swell.
   _wash(clip,0.90,220.0,1500.0,7.5,0.10,0.10,0.10)
   _wash(clip,0.45,360.0,2400.0,5.0,0.55,0.03,-0.16)
   _wash(clip,0.75,90.0,420.0,15.0,0.30,0.50,0.0)
   _wrap(clip,1.0)
}

fn breeze(int seed) list {
   "Seamless wind through leaves."
   def list cached=_recall("breeze"+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(13.0)
   ;; A soft low body and a faint leaf rustle; no steady high hiss.
   _wash(clip,0.85,150.0,480.0,6.0,0.2,0.40,0.12)
   _wash(clip,0.20,1100.0,3000.0,4.0,0.6,0.08,-0.20)
   _wash(clip,0.08,1800.0,3800.0,3.0,0.1,0.05,0.22)
   _wrap(clip,1.0)
}

fn bird(int kind) list {
   "Short calls: 0 and 1 songbirds, 2 a gull."
   def list cached=_recall("bird"+"-"+to_str(kind)) if cached.len>0 { return cached }
   _seed(2100+kind)
   def ptr clip=_open(kind==2 ? 1.5 : 1.1)
   if kind==2 {
      for i in range(3) {
         def f64 at=0.02+0.40*float(i)
         _drop(clip,at,0.42,1650.0-90.0*float(i),1040.0,7.0,7.5)
         _drop(clip,at+0.004,0.20,3300.0-180.0*float(i),2080.0,7.0,9.0)
         _air(clip,at,0.10,60.0,9.0,2600.0,1900.0,6.0,3.0,1,0.0)
      }
   } else {
      for i in range(kind==0 ? 6 : 4) {
         def f64 at=0.02+(kind==0 ? 0.115 : 0.19)*float(i)+0.012*_noise()
         def f64 from=kind==0 ? 3900.0+700.0*_noise() : 2700.0+260.0*float(i)
         _drop(clip,at,0.34,from,from*(kind==0 ? 1.32 : 0.80),36.0,kind==0 ? 44.0 : 22.0)
      }
   }
   _hall(clip,0.30,1.1,0.42)
   _finish(clip,0.62)
}

fn spring() list {
   "Pad release: a wound coil and the air it throws."
   def list cached=_recall("spring") if cached.len>0 { return cached }
   _seed(2207)
   def ptr clip=_open(0.75)
   ;; A pneumatic piston: the plate knocks, compressed air vents in a
   ;; falling hiss and the frame thumps. No rising tone, which read as a toy.
   _air(clip,0.0,1.3,3000.0,22.0,900.0,170.0,30.0,0.8,0,0.2)
   _drop(clip,0.0,0.30,140.0,70.0,30.0,18.0)
   _tap(clip,0.0,0.16,940.0,110.0)
   _air(clip,0.008,0.60,180.0,7.5,4200.0,1500.0,6.0,0.9,1,0.35)
   _air(clip,0.010,0.45,300.0,9.0,2200.0,700.0,5.0,0.7,0,0.3)
   _finish(clip,0.78)
}

;; ---- Clips for the rest of play -------------------------------------------
fn hushed(int tool,int variant) list {
   "A suppressed shot: the gas leaves slowly, so there is no crack; the action is as loud as the muzzle."
   def list cached=_recall("hushed"+"-"+to_str(tool)+"-"+to_str(variant)) if cached.len>0 { return cached }
   _seed(5101+tool*83+variant*17)
   def f64 v=1.0+0.03*(float(variant)-1.0)
   def ptr clip=_open(0.42)
   _drop(clip,0.0,0.40,190.0*v,tool==0 ? 92.0 : 74.0,55.0,34.0)
   _air(clip,0.0,1.7,2600.0,46.0,1500.0*v,300.0,70.0,0.7,0,0.0)
   _air(clip,0.002,0.42,900.0,30.0,2600.0*v,1200.0,30.0,0.8,1,0.12)
   def f64 back=tool==0 ? 0.030 : 0.026
   _clack(clip,back,0.34,760.0*v,3000.0,0.05)
   _clack(clip,back+0.036,0.30,540.0*v,2500.0,0.05)
   _finish(clip,0.82)
}

fn tail(int variant) list {
   "What open ground sends back after a loud shot: a few soft, dark returns that spread and fade."
   def list cached=_recall("tail"+"-"+to_str(variant)) if cached.len>0 { return cached }
   _seed(5303+variant*41)
   def ptr clip=_open(1.5)
   for k in range(6) {
      def f64 at=0.055+0.105*float(k)+0.022*_noise(),g=exp(-0.55*float(k))
      _air(clip,at,1.1*g,120.0,9.0,900.0*g+260.0,170.0,7.0,0.7,0,0.55*_noise())
   }
   _air(clip,0.05,0.9,30.0,4.2,420.0,120.0,3.0,0.7,0,0.4)
   _finish(clip,0.72)
}

fn rocket() list {
   "A launch: the charge thumps, the motor lights and tears away."
   def list cached=_recall("rocket") if cached.len>0 { return cached }
   _seed(5501)
   def ptr clip=_open(1.35)
   _blast(clip,0.0,1.5,0.0024)
   _drop(clip,0.0,0.62,140.0,54.0,30.0,15.0)
   _air(clip,0.0,2.6,2600.0,16.0,1300.0,260.0,22.0,0.75,0,0.1)
   _air(clip,0.035,2.0,55.0,3.6,1900.0,360.0,2.6,0.8,0,0.35)
   _air(clip,0.040,0.7,70.0,4.6,3000.0,900.0,3.0,0.9,1,0.3)
   _drive(clip,1.3)
   _finish(clip,0.88)
}

fn splash(int variant) list {
   "A body meeting water: a slap, the hollow it leaves closing, then drops."
   def list cached=_recall("splash"+"-"+to_str(variant)) if cached.len>0 { return cached }
   _seed(5701+variant*37)
   def f64 v=1.0+0.07*(float(variant)-1.0)
   def ptr clip=_open(0.95)
   _air(clip,0.0,2.0,1500.0,13.0,2100.0*v,480.0,14.0,0.7,0,0.25)
   _air(clip,0.012,0.7,260.0,8.0,3400.0,1500.0,7.0,0.8,1,0.35)
   _drop(clip,0.045,0.34,210.0*v,95.0,18.0,13.0)
   for k in range(7) { _drop(clip,0.16+0.085*float(k)+0.02*_noise(),0.055*exp(-0.22*float(k)),900.0+500.0*_noise(),1500.0+500.0*_noise(),45.0,60.0) }
   _finish(clip,0.76)
}

fn zap(int variant) list {
   "An electric discharge: a hard snap, then grains of arc that thin out."
   def list cached=_recall("zap"+"-"+to_str(variant)) if cached.len>0 { return cached }
   _seed(5903+variant*43)
   def ptr clip=_open(0.50)
   _blast(clip,0.0,1.1,0.0007)
   _air(clip,0.0,1.0,9000.0,40.0,4200.0,1500.0,40.0,0.8,1,0.0)
   mut f64 at=0.012
   for k in range(14) {
      _air(clip,at,0.75*exp(-0.16*float(k)),14000.0,420.0,2900.0+900.0*_noise(),1900.0,80.0,1.1,1,0.5*_noise())
      at+=0.016+0.012*float(k)*0.35+0.007*_noise()
   }
   _mode(clip,0.0,0.05,100.0,9.0) _mode(clip,0.0,0.035,200.0,10.0,0.7)
   _finish(clip,0.70)
}

fn scrape() list {
   "A slide: cloth and soles dragging over a hard floor, slowing down."
   def list cached=_recall("scrape") if cached.len>0 { return cached }
   _seed(6101)
   def ptr clip=_open(0.62)
   _air(clip,0.0,1.4,90.0,4.4,1500.0,420.0,4.0,0.7,0,0.2)
   _air(clip,0.0,0.5,120.0,5.5,2600.0,1300.0,4.0,0.9,1,0.3)
   for k in range(9) { _air(clip,0.02+0.052*float(k)+0.012*_noise(),0.34*exp(-0.2*float(k)),4000.0,120.0,1100.0+300.0*_noise(),700.0,40.0,0.9,1,0.4*_noise()) }
   _finish(clip,0.72)
}

fn servo() list {
   "A powered door: a latch lets go, a motor turns up, runs and settles."
   def list cached=_recall("servo") if cached.len>0 { return cached }
   _seed(6301)
   def ptr clip=_open(0.72)
   _clack(clip,0.0,0.40,420.0,1900.0)
   for part in [[1.0,0.12],[2.01,0.07],[3.02,0.035]] {
      _drop(clip,0.03,float(part[1]),74.0*float(part[0]),132.0*float(part[0]),14.0,3.6)
   }
   _air(clip,0.03,0.55,40.0,4.0,700.0,380.0,4.0,0.8,0,0.2)
   _finish(clip,0.62)
}

fn beat() list {
   "A heartbeat from inside: two soft, low knocks."
   def list cached=_recall("beat") if cached.len>0 { return cached }
   _seed(6500)
   def ptr clip=_open(0.46)
   _drop(clip,0.0,0.62,78.0,46.0,20.0,22.0) _air(clip,0.0,0.45,900.0,40.0,210.0,90.0,30.0,0.7,0,0.0)
   _drop(clip,0.19,0.44,70.0,42.0,20.0,24.0) _air(clip,0.19,0.30,900.0,44.0,190.0,85.0,30.0,0.7,0,0.0)
   _finish(clip,0.80)
}

fn gale(int seed) list {
   "Air rushing past the ears, seamless: the game sets its level and pitch from speed."
   def list cached=_recall("gale"+"-"+to_str(seed)) if cached.len>0 { return cached }
   _seed(seed)
   def ptr clip=_open(7.0)
   _wash(clip,0.90,420.0,900.0,2.3,0.1,0.72,0.10)
   _wash(clip,0.35,1300.0,2400.0,1.7,0.5,0.60,-0.14)
   _wrap(clip,0.8)
}

fn click(int variant) list {
   "A small control under the finger: 0 a button, 1 a refusal."
   def list cached=_recall("click"+"-"+to_str(variant)) if cached.len>0 { return cached }
   _seed(6700+variant)
   def ptr clip=_open(0.16)
   _clack(clip,0.0,0.50,variant==0 ? 900.0 : 420.0,variant==0 ? 3200.0 : 1500.0)
   if variant==0 { _mode(clip,0.018,0.10,1240.0,48.0) }
   else { _drop(clip,0.02,0.20,190.0,150.0,12.0,26.0) _drop(clip,0.085,0.18,170.0,132.0,12.0,34.0) }
   _finish(clip,0.62)
}

fn release(list clip) { free(clip[1]["ptr"]) }
