;; Display-only source analysis. The worker reads actual decoded frames, then
;; hands a bounded immutable min/max pyramid to the UI thread. No audio
;; callback, transport state or project document is touched.
module core.os.render.viewer.apps.daw.waveforms(build,release,bounds,request,close,paint,sample,inspector,peak_db,peak_level,peak_label,meter,meter_scale,scope,spectrum,spectrum_frequency,spectrum_level)
use core
use core.math (min,max,log10)
use core.str as str
use core.os (thread_spawn,thread_join)
use core.os.atomic as atom
use core.os.sound.stream as stream
use core.os.sound.mixer as mixer
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.spectrogram as history

def int MAX_FRAMES=16000000
def int MAX_BINS=16384
def int CACHE_LIMIT=8

fn _wave_cancelled(ptr stop) bool { stop && atom.atomic_load(stop)!=0 }

;; At most 16384 base buckets, two channels, and less than twice as many
;; buckets across all coarser levels. Each bucket holds signed float extrema.
;; Small files retain single-frame precision; very large files retain every
;; sample's extrema within a bounded (power-of-two) frame interval.
fn build(str file,ptr stop=0) dict {
   if file=="" || _wave_cancelled(stop) { return {} }
   def st=stream.open(file)
   if !is_dict(st) { return {} }
   defer { _=stream.close(st) }
   def int frames=stream.length(st)
   def int channels=int(st.get("channels",0))
   mut int rate=0
   if frames<1 || frames>MAX_FRAMES || channels<1 || channels>32 { return {} }
   def int bands=channels==2 ? 2 : 1
   mut int step=1
   while (frames+step-1)/step>MAX_BINS { step*=2 }
   def int count=(frames+step-1)/step
   def int stride=bands*8
   mut int capacity=count
   mut int size=count
   while size>1 { size=(size+1)/2 capacity+=size }
   ;; A single explicitly owned buffer avoids boxing the individual level
   ;; pointers through a dynamic list. All levels remain immutable after build.
   def ptr base=malloc(capacity*stride)
   if !base { return {} }
   mut bool complete=false
   defer { if !complete { free(base) } }
   mut int at=0
   while at<frames {
      if _wave_cancelled(stop) { return {} }
      ;; Chunk boundaries align to every possible base bucket. Each decoded
      ;; range is independently owned and freed before the next decode.
      def int amount=min(32768,frames-at)
      def src=stream.read_range(st,at,amount)
      if !is_list(src) || src.get(0)!="SOUND_SOURCE" { return {} }
      def meta=get_item(src,1,{})
      def ptr pcm=meta.get("ptr",0)
      def int fmt=int(meta.get("sample_fmt",0))
      def int bits=int(meta.get("bits",0))
      if !pcm { return {} }
      if at==0 { rate=int(meta.get("rate",0)) }
      if rate<1 || int(meta.get("rate",0))!=rate || int(meta.get("total_frames",0))!=amount || int(meta.get("channels",0))!=channels || fmt<1 || fmt>5 {
         free(pcm)
         return {}
      }
      mut int i=0
      while i<amount {
         def int last=min(i+step,amount)
         def int slot=((at+i)/step)*stride
         mut int band=0
         while band<bands {
            mut f64 lo=2.0
            mut f64 hi=-2.0
            mut int f=i
            while f<last {
               mut int c=bands==2 ? band : 0
               def int end=bands==2 ? band+1 : channels
               while c<end {
                  mut f64 v=mixer.sample_at(pcm,f,c,channels,fmt,bits)
                  ;; Preserve over-range float samples as a visible rail
                  ;; warning; ignore non-finite invalid decoded samples.
                  if !(v>=-2.0 && v<=2.0) {
                     v=v>2.0 ? 2.0 : (v< -2.0 ? -2.0 : 0.0)
                  }
                  lo=min(lo,v)
                  hi=max(hi,v)
                  c+=1
               }
               f+=1
            }
            store32_f32(base,lo,slot+band*8)
            store32_f32(base,hi,slot+band*8+4)
            band+=1
         }
         i=last
      }
      free(pcm)
      at+=amount
   }
   mut int n=count
   mut int prior=0
   mut int offset=count*stride
   while n>1 {
      if _wave_cancelled(stop) { return {} }
      def int next=(n+1)/2
      for i in range(next) {
         def int a=prior+i*2*stride
         def int b=prior+min(i*2+1,n-1)*stride
         for band in range(bands) {
            def int k=band*8
            store32_f32(base,min(load32_f32(base,a+k),load32_f32(base,b+k)),offset+i*stride+k)
            store32_f32(base,max(load32_f32(base,a+k+4),load32_f32(base,b+k+4)),offset+i*stride+k+4)
         }
      }
      prior=offset
      offset+=next*stride
      n=next
   }
   complete=true
   {"frames":frames,"rate":rate,"channels":channels,"bands":bands,"step":step,"data":base,"count":count}
}

fn release(dict item) {
   "Release an independently built analysis. Cached request results are borrowed until the next request or close."
   def ptr data=item.get("data",0)
   if data { free(data) item["data"]=0 }
}

fn _wave_raw_bounds(ptr data,int frames,int step,int bands,int count,int first,int last,int channel,ptr output) {
   mut int n=count
   if frames<1 || step<1 || bands<1 || !data || n<1 || last<=first || last<=0 || first>=frames {
      store32_f32(output,0.0,0)
      store32_f32(output,0.0,4)
      return
   }
   mut int a=max(0,first)/step
   mut int b=(min(frames,last)+step-1)/step
   mut f64 lo=2.0
   mut f64 hi=-2.0
   mut int offset=0
   def int stride=bands*8
   def int first_channel=channel>=0 && channel<bands ? channel : 0
   def int end_channel=channel>=0 && channel<bands ? channel+1 : bands
   ;; Cover the interval using aligned pyramid nodes. Work is logarithmic
   ;; even for an entire multi-minute file, not proportional to its frames.
   while a<b && n>0 {
      if (a&1)!=0 {
         def int pos=offset+a*stride
         mut int c=first_channel
         while c<end_channel {
            def f64 v=load32_f32(data,pos+c*8)
            def f64 u=load32_f32(data,pos+c*8+4)
            if v<lo { lo=v }
            if u>hi { hi=u }
            c+=1
         }
         a+=1
      }
      if a<b && (b&1)!=0 {
         b-=1
         def int pos=offset+b*stride
         mut int c=first_channel
         while c<end_channel {
            def f64 v=load32_f32(data,pos+c*8)
            def f64 u=load32_f32(data,pos+c*8+4)
            if v<lo { lo=v }
            if u>hi { hi=u }
            c+=1
         }
      }
      a/=2 b/=2
      offset+=n*stride
      n=n==1 ? 0 : (n+1)/2
   }
   store32_f32(output,lo<=hi ? lo : 0.0,0)
   store32_f32(output,lo<=hi ? hi : 0.0,4)
}

fn bounds(dict item,int first,int last,int channel=-1) list {
   "Signed extrema of a half-open source frame range; channel -1 includes both stereo channels. Ranges round out to the finest retained bucket."
   def ptr output=malloc(8)
   if !output { return [0.0,0.0] }
   _wave_raw_bounds(item.get("data",0),int(item.get("frames",0)),int(item.get("step",0)),int(item.get("bands",0)),int(item.get("count",0)),first,last,channel,output)
   def f64 lo=load32_f32(output,0)
   def f64 hi=load32_f32(output,4)
   free(output)
   [lo,hi]
}

fn _wave_worker(dict job) {
   job["result"]=build(job["file"],job["stop"])
   atom.atomic_store(job["done"],1)
}

fn _wave_release(dict job) {
   if job.get("done",0) { atom.atomic_free(job["done"]) }
   if job.get("stop",0) { atom.atomic_free(job["stop"]) }
}

fn _wave_remember(dict s,str file,dict result) {
   def list cache=s.get("waveform_cache",[])
   mut list next=[]
   for entry in cache { if entry["file"]!=file { next=next.append(entry) } }
   if next.len>=CACHE_LIMIT {
      def int expired=next.len-CACHE_LIMIT+1
      for i in range(expired) { release(next[i]["result"]) }
      next=slice(next,expired,next.len)
   }
   s["waveform_cache"]=next.append({"file":file,"result":result})
}

;; Keep internal helper names distinct from the file manager and other
;; viewer modules in a full native editor build.
fn _wave_poll(dict s) {
   def thread=s.get("waveform_thread",0)
   if !thread { return }
   def dict job=s["waveform_job"]
   if atom.atomic_load(job["done"])==0 { return }
   _=thread_join(thread)
   def dict data=job.get("result",{})
   if !_wave_cancelled(job["stop"]) {
      ;; Remember failures too; a bad file must not start a new decoder
      ;; every frame. Closing/reloading the project allows a fresh attempt.
      _wave_remember(s,job["file"],data.len>0 ? data : {"failed":true})
   } else { release(data) }
   _wave_release(job)
   s["waveform_thread"]=0 s["waveform_job"]={}
}

fn request(dict s,str file) dict {
   "Return a ready immutable analysis, an empty pending result, or {failed:true}."
   _wave_poll(s)
   if file=="" { return {} }
   def list cache=s.get("waveform_cache",[])
   for i in range(cache.len) {
      def entry=cache[i]
      if entry["file"]==file {
         if i+1<cache.len { _wave_remember(s,file,entry["result"]) }
         return entry["result"]
      }
   }
   if s.get("waveform_thread",0) { return {} }
   def job={"file":file,"done":atom.atomic_i64(),"stop":atom.atomic_i64(),"result":{}}
   if job["done"] && job["stop"] {
      def thread=thread_spawn(_wave_worker,job)
      if int(thread)>0 { s["waveform_thread"]=thread s["waveform_job"]=job return {} }
   }
   _wave_release(job)
   def failed={"failed":true}
   _wave_remember(s,file,failed)
   failed
}

fn close(dict s) {
   history.close(s)
   def thread=s.get("waveform_thread",0)
   if thread {
      def dict job=s["waveform_job"]
      atom.atomic_store(job["stop"],1)
      _=thread_join(thread)
      release(job.get("result",{}))
      _wave_release(job)
   }
   for entry in s.get("waveform_cache",[]) { release(entry["result"]) }
   s["waveform_thread"]=0 s["waveform_job"]={}
   s["waveform_cache"]=[]
}

fn _wave_unit(f64 v) f64 { min(1.0,max(0.0,v)) }

fn _wave_clamp_sample(f64 v) f64 {
   if !(v>=-1.0 && v<=1.0) { return v>1.0 ? 1.0 : (v< -1.0 ? -1.0 : 0.0) }
   v
}

fn _wave_baseline(list rect,any color) {
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w>0.0 && h>=1.0 { gui.paint_rect(x,y+(h-1.0)*0.5,w,1.0,color) }
}

fn _wave_mix_ink(any ink,f64 amount) int {
   ;; A little of the theme foreground helps quieter peaks remain visible
   ;; against colored clip tiles on both dark and light palettes.
   if is_int(ink) { return int(ink) }
   def list c=is_list(ink) ? ink : gui.theme_color("accent")
   def list fg=gui.theme_color("text")
   def f64 a=1.0-amount
   gui.pack_rgba(float(c[0])*a+float(fg[0])*amount,float(c[1])*a+float(fg[1])*amount,float(c[2])*a+float(fg[2])*amount,1.0)
}

fn _wave_alpha(int ink,f64 alpha) int {
   (ink&0xffffff)|(int(_wave_unit(alpha)*255.0+0.5)<<24)
}

fn _wave_vert(list vertices,f64 x,f64 y,int color) list {
   ;; Use the typed collection method; the raw append intrinsic can
   ;; untag an already-native packed color at a nested call boundary.
   vertices.append(x).append(y).append(color)
}

fn _wave_strip(list vertices,f64 x0,f64 a0,f64 b0,f64 x1,f64 a1,f64 b1,int ca,int cb) list {
   ;; Interpolated GPU color fill between two measured boundaries.
   ;; Every submitted vertex is a real extrema or a baseline within it.
   mut list v=_wave_vert(vertices,x0,a0,ca)
   v=_wave_vert(v,x0,b0,cb)
   v=_wave_vert(v,x1,b1,cb)
   v=_wave_vert(v,x0,a0,ca)
   v=_wave_vert(v,x1,b1,cb)
   _wave_vert(v,x1,a1,ca)
}

fn _wave_stroke(list lines,f64 x0,f64 y0,f64 x1,f64 y1,int ink,f64 width) list {
   lines.append([x0,y0,x1,y1,ink,width])
}

fn _wave_trace_fill(list vertices,f64 x0,f64 y0,f64 x1,f64 y1,f64 base,int top,int bottom) list {
   ;; A signed trace may cross zero. Split its filled area exactly at
   ;; that crossing, avoiding overlapping or inverted triangles.
   if (y0<base && y1>base) || (y0>base && y1<base) {
      def f64 cross=x0+(x1-x0)*(base-y0)/(y1-y0)
      mut list v=_wave_vert(vertices,x0,y0,top)
      v=_wave_vert(v,x0,base,bottom)
      v=_wave_vert(v,cross,base,bottom)
      v=_wave_vert(v,cross,base,bottom)
      v=_wave_vert(v,x1,base,bottom)
      return _wave_vert(v,x1,y1,top)
   }
   _wave_strip(vertices,x0,y0,base,x1,y1,base,top,bottom)
}

fn _wave_fixed(f64 value,int places) str {
   ;; The standard formatter truncates rather than rounds on some native
   ;; builds. Format axis labels from rounded integral subunits.
   def int factor=places==2 ? 100 : (places==1 ? 10 : 1)
   def int units=int(max(0.0,value)*float(factor)+0.5)
   if places<=0 { return to_str(units) }
   def int fraction=units%factor
   to_str(units/factor)+"."+(places==2 && fraction<10 ? "0" : "")+to_str(fraction)
}

fn _wave_grid(list rect,bool rails=true) {
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def int major=gui.theme_color_u32("border")
   def int minor=gui.theme_color_u32("text_dim",0.17)
   _wave_baseline(rect,gui.theme_color_u32("text_dim",0.48))
   if rails && h>=16.0 {
      gui.paint_rect(x,y,w,1.0,major)
      gui.paint_rect(x,y+h-1.0,w,1.0,major)
      if h>=36.0 {
         gui.paint_rect(x,y+h*0.25,w,1.0,minor)
         gui.paint_rect(x,y+h*0.75,w,1.0,minor)
      }
   }
}

fn _wave_paint_band(dict item,list rect,any ink,int first,int last,bool reverse,int channel,bool detailed) {
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w<1.0 || h<2.0 || last<=first { return }
   def ptr data=item.get("data",0)
   def int frames=int(item.get("frames",0))
   def int step=int(item.get("step",0))
   def int bands=int(item.get("bands",0))
   def int bins=int(item.get("count",0))
   if !data || step<1 || bins<1 { return }
   ;; One reusable native result slot for the entire band, not two boxed
   ;; floats and a list for every pixel of every clip in every frame.
   def ptr pair=malloc(8)
   if !pair { return }
   defer { free(pair) }
   _wave_grid(rect,h>=26.0)
   ;; Small clips use the single batched min/max envelope, with no mesh
   ;; construction or per-column SDF draw. Detail plots use GPU gradients
   ;; and SDF boundary strokes with a fixed maximum geometry budget.
   def bool detail=detailed && w>=130.0*gui.scale() && h>=22.0*gui.scale()
   def int count=min(detail ? 512 : 384,max(1,int(w)))
   def f64 dx=w/float(count)
   def int span=last-first
   def int warn=gui.theme_color_u32("danger")
   def int body=_wave_mix_ink(ink,0.12)
   def f64 mid=y+(h-1.0)*0.5
   def f64 amp=(h-1.0)*0.5
   if !detail {
      for i in range(count) {
         def int a=i*span/count
         def int b=max(a+1,(i+1)*span/count)
         if reverse { _wave_raw_bounds(data,frames,step,bands,bins,last-b,last-a,channel,pair) }
         else { _wave_raw_bounds(data,frames,step,bands,bins,first+a,first+b,channel,pair) }
         def f64 lo=load32_f32(pair,0)
         def f64 hi=load32_f32(pair,4)
         def f64 top=mid-_wave_clamp_sample(hi)*amp
         def f64 bottom=mid-_wave_clamp_sample(lo)*amp
         if lo!=0.0 || hi!=0.0 { gui.paint_rect(x+float(i)*dx,top,dx,max(1.0,bottom-top),body) }
         if hi>=1.0 { gui.paint_rect(x+float(i)*dx,top,dx,min(2.0,h),warn) }
         if lo<=-1.0 { gui.paint_rect(x+float(i)*dx,bottom-1.0,dx,min(2.0,h),warn) }
      }
      return
   }
   mut list fill=list(count*36)
   mut list lines=list(count*2)
   mut list rail=list(count*2)
   def int ridge=_wave_alpha(body,0.92)
   def int outer=_wave_alpha(body,0.48)
   def int inner=_wave_alpha(body,0.11)
   mut f64 px=x+0.5
   mut f64 pt=mid
   mut f64 pb=mid
   mut f64 pc=mid
   for i in range(count) {
      def int a=i*span/count
      def int b=max(a+1,(i+1)*span/count)
      if reverse { _wave_raw_bounds(data,frames,step,bands,bins,last-b,last-a,channel,pair) }
      else { _wave_raw_bounds(data,frames,step,bands,bins,first+a,first+b,channel,pair) }
      def f64 lo=load32_f32(pair,0)
      def f64 hi=load32_f32(pair,4)
      def f64 top=mid-_wave_clamp_sample(hi)*amp
      def f64 bottom=mid-_wave_clamp_sample(lo)*amp
      def f64 xx=count==1 ? x+w*0.5 : x+0.5+float(i)*(w-1.0)/float(count-1)
      def f64 center=max(top,min(bottom,mid))
      if i>0 {
         fill=_wave_strip(fill,px,pt,pc,xx,top,center,outer,inner)
         fill=_wave_strip(fill,px,pc,pb,xx,center,bottom,inner,outer)
         ;; Avoid doubling the stroke at a single-valued sample; do not
         ;; draw a second artificial baseline over silence.
         if pt!=mid || top!=mid || pb!=mid || bottom!=mid {
            lines=_wave_stroke(lines,px,pt,xx,top,ridge,1.10)
            if pb!=pt || bottom!=top { lines=_wave_stroke(lines,px,pb,xx,bottom,ridge,1.10) }
         }
      }
      if hi>=1.0 { rail=_wave_stroke(rail,xx,top,xx,top+1.5,warn,1.5) }
      if lo<=-1.0 { rail=_wave_stroke(rail,xx,bottom-1.5,xx,bottom,warn,1.5) }
      px=xx pt=top pb=bottom pc=center
   }
   gui.push_clip_rect(rect)
   if fill.len>0 { _=gui.paint_triangles(fill) }
   if lines.len>0 { _=gui.paint_lines(lines) }
   if rail.len>0 { _=gui.paint_lines(rail) }
   gui.pop_clip_rect()
}

fn paint(dict item,list rect,any ink,f64 start=0.0,f64 end=1.0,bool reverse=false,bool stereo=false,bool detailed=true) bool {
   "Paint a normalized source range with fixed amplitude scale and signed extrema."
   def int frames=int(item.get("frames",0))
   if frames<1 || rect.len<4 || float(rect[2])<1.0 || float(rect[3])<2.0 || !(start>=0.0 && end<=1.0 && end>start) { return false }
   def int first=min(frames-1,int(start*float(frames)))
   def int last=min(frames,max(first+1,int(end*float(frames))))
   if stereo && int(item.get("bands",0))==2 && float(rect[3])>=10.0 {
      def f64 h=(float(rect[3])-2.0)*0.5
      _wave_paint_band(item,[rect[0],rect[1],rect[2],h],ink,first,last,reverse,0,detailed)
      _wave_paint_band(item,[rect[0],float(rect[1])+h+2.0,rect[2],h],ink,first,last,reverse,1,detailed)
   } else { _wave_paint_band(item,rect,ink,first,last,reverse,-1,detailed) }
   true
}

fn sample(dict s,dict track,list rect,any ink,bool stereo=false) bool {
   "Paint the sampler's selected, optionally reversed source range."
   def str file=track.get("sample","")
   def int patch=int(track.get("patch",11))
   if file=="" || (patch!=8 && patch!=11 && patch!=12) { return false }
   def item=request(s,file)
   paint(item,rect,ink,float(track.get("start",0.0)),float(track.get("end",1.0)),track.get("reverse",false),stereo,false)
}

fn _wave_time(f64 seconds) str {
   if seconds<1.0 { return _wave_fixed(seconds*1000.0,0)+" ms" }
   _wave_fixed(seconds,seconds>=10.0 ? 1 : 2)+" s"
}

fn inspector(dict s,dict track,list rect,any ink) bool {
   "Paint the whole source and indicate the selected sampler range."
   if rect.len<4 || float(rect[2])<1.0 || float(rect[3])<2.0 { return false }
   def str file=track.get("sample","")
   if file=="" { return false }
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def int panel=gui.theme_color_u32("surface")
   def int dim=gui.theme_color_u32("text_dim")
   def int grid=gui.theme_color_u32("text_dim",0.18)
   def int edge=gui.theme_color_u32("accent")
   if w>=80.0 && h>=32.0 { _=gui.paint_rounded_rect(x,y,w,h,4.0*gui.scale(),panel) }
   else { gui.paint_rect(x,y,w,h,panel) }
   def item=request(s,file)
   if int(item.get("frames",0))<1 || !item.get("data",0) {
      _wave_grid(rect)
      if w>=100.0 && h>=20.0 { gui.paint_text(x+5.0,y+3.0,item.get("failed",false) ? "Audio unavailable" : "Reading audio...",gui.theme_color("text_dim"),true) }
      return false
   }
   def f64 scale=gui.scale()
   def f64 line=14.0*scale
   def bool detail=w>=190.0*scale && h>=64.0*scale
   def bool stereo=int(item.get("bands",0))==2
   def int channels=int(item.get("channels",0))
   def int rate=int(item.get("rate",0))
   def f64 seconds=float(item.get("frames",0))/float(max(1,rate))
   def f64 left=x+(detail ? 22.0*scale : 1.0)
   def f64 top=y+(detail ? line+2.0 : 1.0)
   def f64 pw=max(1.0,x+w-left-2.0)
   def f64 ph=max(2.0,y+h-top-(detail ? line+1.0 : 1.0))
   def f64 a=_wave_unit(float(track.get("start",0.0)))
   def f64 b=_wave_unit(float(track.get("end",1.0)))
   if detail {
      def str ch=stereo ? "Stereo" : (channels==1 ? "Mono" : to_str(channels)+" ch")
      gui.paint_text(x+4.0*scale,y+1.0,ch+"  "+_wave_fixed(float(rate)/1000.0,rate%1000==0 ? 0 : 1)+" kHz",dim,true)
      def str duration=_wave_time(seconds)
      gui.paint_text(x+w-(float(duration.len)*7.0+4.0)*scale,y+1.0,duration,dim,true)
      if w>=350.0*scale {
         gui.paint_text(x+w*0.46,y+1.0,track.get("reverse",false) ? "REV / ±1 FS" : "±1 FS",dim,true)
      } elif w>=310.0*scale && track.get("reverse",false) {
         gui.paint_text(x+w*0.50,y+1.0,"REV",edge,true)
      }
   }
   ;; The same full-source time axis anchors both channels and the two
   ;; selection boundaries. Excluded audio remains visible at lower contrast.
   def int divisions=pw>=300.0*scale ? 4 : 2
   if detail {
      for i in range(divisions+1) {
         def f64 px=min(left+pw-1.0,left+pw*float(i)/float(divisions))
         gui.paint_rect(px,top,1.0,ph,grid)
      }
   }
   _=paint(item,[left,top,pw,ph],ink,0.0,1.0,false,true)
   def int shade=gui.theme_color_u32("window",0.64)
   if a>0.0 { gui.paint_rect(left,top,pw*a,ph,shade) }
   if b<1.0 { gui.paint_rect(left+pw*b,top,pw*(1.0-b),ph,shade) }
   def f64 sx=min(left+pw-2.0,left+pw*a)
   def f64 ex=max(left,min(left+pw-2.0,left+pw*b))
   if detail {
      _=gui.paint_lines([[sx+0.5,top+1.0,sx+0.5,top+ph-1.0,edge,1.4],[ex+0.5,top+1.0,ex+0.5,top+ph-1.0,edge,1.4]])
      _=gui.paint_rounded_rect(sx,top,min(5.0,pw),3.0,1.0,edge)
      _=gui.paint_rounded_rect(max(left,ex-3.0),top,min(5.0,pw),3.0,1.0,edge)
   } else {
      gui.paint_rect(sx,top,2.0,ph,edge)
      gui.paint_rect(ex,top,2.0,ph,edge)
   }
   if detail {
      if stereo {
         gui.paint_text(x+5.0*scale,top+ph*0.25-line*0.5,"L",dim,true)
         gui.paint_text(x+5.0*scale,top+ph*0.75-line*0.5,"R",dim,true)
      } else { gui.paint_text(x+5.0*scale,top+ph*0.5-line*0.5,channels==1 ? "M" : "Σ",dim,true) }
      def f64 ty=top+ph+1.0
      gui.paint_text(left,ty,"0",dim,true)
      def str half=_wave_time(seconds*0.5)
      if pw>=185.0*scale { gui.paint_text(left+pw*0.5-float(half.len)*3.5*scale,ty,half,dim,true) }
      def str last=_wave_time(seconds)
      gui.paint_text(left+pw-float(last.len)*7.0*scale,ty,last,dim,true)
   }
   true
}

fn peak_db(int peak) f64 {
   "Convert engine's unquantized peak (32767 = 0 dBFS) to dBFS."
   peak>0 ? 20.0*log10(float(peak)/32767.0) : -120.0
}

fn peak_level(int peak) f64 { _wave_unit((peak_db(peak)+60.0)/60.0) }

fn peak_label(int peak) str {
   if peak>32767 { return "CLIP" }
   if peak<=0 { return "-inf dB" }
   str.to_fixed(peak_db(peak),1)+" dB"
}

fn _wave_meter_segment(f64 x,f64 y,f64 w,f64 h,f64 lo,f64 hi,f64 value,bool vertical,int ink,bool detail) {
   def f64 amount=min(hi,value)-lo
   if amount<=0.0 { return }
   if !detail {
      if vertical { gui.paint_rect(x,y+h*(1.0-lo-amount),w,h*amount,ink) }
      else { gui.paint_rect(x+w*lo,y,w*amount,h,ink) }
      return
   }
   ;; A quiet cross-rail highlight, not an exaggerated intensity scale.
   ;; The calibrated length of each segment is unchanged.
   mut list vertices=list(18)
   def int shadow=_wave_alpha(ink,0.64)
   if vertical {
      def f64 a=y+h*(1.0-lo-amount)
      def f64 b=a+h*amount
      vertices=_wave_vert(vertices,x,a,shadow)
      vertices=_wave_vert(vertices,x,b,shadow)
      vertices=_wave_vert(vertices,x+w,b,ink)
      vertices=_wave_vert(vertices,x,a,shadow)
      vertices=_wave_vert(vertices,x+w,b,ink)
      vertices=_wave_vert(vertices,x+w,a,ink)
      _=gui.paint_triangles(vertices)
   } else {
      def f64 a=x+w*lo
      vertices=_wave_strip(vertices,a,y,y+h,a+w*amount,y,y+h,ink,shadow)
      _=gui.paint_triangles(vertices)
   }
}

fn meter(list rect,int peak,bool vertical=false) {
   "Draw a logarithmic -60..0 dBFS peak meter with a distinct clipping rail."
   if rect.len<4 { return }
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w<=0.0 || h<=0.0 { return }
   def f64 value=peak_level(peak)
   def int rail=gui.theme_color_u32("border")
   def int empty=gui.theme_color_u32("surface")
   def bool detail=w>=7.0 && h>=7.0
   if detail { _=gui.paint_rounded_rect(x,y,w,h,2.0,rail) }
   else { gui.paint_rect(x,y,w,h,rail) }
   def f64 pad=w>=5.0 && h>=5.0 ? 1.0 : 0.0
   def f64 ix=x+pad,iy=y+pad,iw=w-pad*2.0,ih=h-pad*2.0
   if detail { _=gui.paint_rounded_rect(ix,iy,iw,ih,1.0,empty) }
   else { gui.paint_rect(ix,iy,iw,ih,empty) }
   _wave_meter_segment(ix,iy,iw,ih,0.0,0.8,value,vertical,gui.theme_color_u32("ok"),detail)
   _wave_meter_segment(ix,iy,iw,ih,0.8,1.0,value,vertical,gui.theme_color_u32("warn"),detail)
   ;; Major ticks at -48, -36, -24 and -12 dBFS. Never draw ticks over
   ;; a two-pixel transport/clip meter.
   if vertical ? ih>=60.0 && iw>=5.0 : iw>=80.0 && ih>=5.0 {
      def int tick=gui.theme_color_u32("window",0.76)
      for i in range(1,5) {
         def f64 q=float(i)*0.2
         if vertical { gui.paint_rect(ix,iy+ih*(1.0-q),iw,1.0,tick) }
         else { gui.paint_rect(ix+iw*q,iy,1.0,ih,tick) }
      }
   }
   if peak>0 && value>0.0 && (vertical ? ih>=32.0 : iw>=48.0) {
      def int cap=gui.theme_color_u32("text")
      if vertical { gui.paint_rect(ix,iy+ih*(1.0-value),iw,min(1.0,ih),cap) }
      else { gui.paint_rect(min(ix+iw-1.0,ix+iw*value),iy,min(1.0,iw),ih,cap) }
   }
   if peak>32767 {
      if vertical { gui.paint_rect(x,y,w,min(h,3.0),gui.theme_color("danger")) }
      else { def f64 cap=min(w,3.0) gui.paint_rect(x+w-cap,y,cap,h,gui.theme_color("danger")) }
   }
}

fn meter_scale(list rect,int peak,bool vertical=false) {
   "Peak meter with a fixed dBFS scale. Uses plain meter geometry in compact space."
   if rect.len<4 { return }
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def f64 scale=gui.scale()
   def f64 line=14.0*scale
   def int dim=gui.theme_color_u32("text_dim")
   if vertical && w>=46.0*scale && h>=100.0*scale {
      def f64 bar=w-30.0*scale
      def f64 top=y+line*0.5
      def f64 hh=h-line
      meter([x,top,bar,hh],peak,true)
      for i in range(6) {
         def f64 yy=top+1.0+(hh-2.0)*(1.0-float(i)*0.2)
         gui.paint_rect(x+bar,yy,3.0*scale,1.0,dim)
         gui.paint_text(x+bar+5.0*scale,yy-line*0.5,to_str(-60+12*i),dim,true)
      }
      return
   }
   if !vertical && w>=180.0*scale && h>=25.0*scale {
      def f64 hh=h-line-2.0
      meter([x,y,w,hh],peak,false)
      for i in range(6) {
         def f64 xx=x+1.0+(w-2.0)*float(i)*0.2
         def str label=to_str(-60+12*i)
         def f64 tw=float(label.len)*7.0*scale
         gui.paint_rect(min(x+w-1.0,xx),y+hh,1.0,2.0,dim)
         gui.paint_text(max(x,min(x+w-tw,xx-tw*0.5)),y+hh+2.0,label,dim,true)
      }
      return
   }
   meter(rect,peak,vertical)
}

fn _wave_plot_box(list rect,bool labels) list {
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w>=80.0 && h>=32.0 { _=gui.paint_rounded_rect(x,y,w,h,4.0*gui.scale(),gui.theme_color_u32("surface")) }
   else { gui.paint_rect(x,y,w,h,gui.theme_color_u32("surface")) }
   if !labels { return [x+1.0,y+1.0,max(1.0,w-2.0),max(2.0,h-2.0)] }
   def f64 scale=gui.scale()
   def f64 gutter=29.0*scale
   [x+gutter,y+5.0*scale,max(1.0,w-gutter-4.0*scale),max(2.0,h-22.0*scale)]
}

fn scope(list rect,list samples,any ink) {
   "Paint actual signed monitor samples on a fixed +/-1 scale."
   if rect.len<4 { return }
   if float(rect[2])<4.0 || float(rect[3])<4.0 { return }
   def f64 scale=gui.scale()
   def bool labels=float(rect[2])>=170.0*scale && float(rect[3])>=70.0*scale
   def box=_wave_plot_box(rect,labels)
   def f64 x=float(box[0]),y=float(box[1]),w=float(box[2]),h=float(box[3])
   def int dim=gui.theme_color_u32("text_dim")
   def int grid=gui.theme_color_u32("text_dim",0.18)
   def f64 line=14.0*scale
   _wave_grid(box)
   if labels {
      gui.paint_text(float(rect[0])+4.0*scale,y,"+1",dim,true)
      gui.paint_text(float(rect[0])+4.0*scale,y+h*0.5-line*0.5,"0",dim,true)
      gui.paint_text(float(rect[0])+4.0*scale,y+h-line,"-1",dim,true)
      ;; monitor.read retains every second frame of a 512-frame/48 kHz
      ;; block, i.e. 24 kHz scope samples. Labels follow the actual window.
      def f64 ms=float(samples.len>0 ? samples.len : 256)/24.0
      for i in range(5) {
         def f64 xx=min(x+w-1.0,x+w*float(i)*0.25)
         gui.paint_rect(xx,y,1.0,h,grid)
      }
      gui.paint_text(x,y+h+2.0,"0",dim,true)
      def str middle=_wave_fixed(ms*0.5,1)+" ms"
      gui.paint_text(x+w*0.5-float(middle.len)*3.5*scale,y+h+2.0,middle,dim,true)
      def str end=_wave_fixed(ms,1)+" ms"
      gui.paint_text(x+w-float(end.len)*7.0*scale,y+h+2.0,end,dim,true)
   }
   if samples.len==0 {
      if w>=125.0*scale && h>=20.0*scale { gui.paint_text(x+6.0*scale,y+4.0*scale,"No live snapshot",dim,true) }
      return
   }
   def int n=samples.len
   def int count=min(n,min(256,max(1,int(w))))
   def f64 mid=y+(h-1.0)*0.5
   def f64 amp=(h-1.0)*0.5
   def int trace=_wave_mix_ink(ink,0.12)
   ;; Keep the first, last and both extrema of each bucket in temporal
   ;; order. At normal zoom all actual samples are shown. Narrow graphs
   ;; still retain isolated peaks, without aliasing into a false line.
   mut list lines=list(min(n,count*4))
   mut list fill=list(min(n,count*4)*18)
   def int ridge=_wave_alpha(trace,0.94)
   def int area_top=_wave_alpha(trace,0.26)
   def int area_base=_wave_alpha(trace,0.03)
   mut int prev=-1
   mut f64 px=x+0.5
   mut f64 py=mid
   for i in range(count) {
      def int a=i*n/count
      def int b=max(a+1,(i+1)*n/count)
      mut int lowest=a
      mut int highest=a
      mut f64 lo=_wave_clamp_sample(float(samples[a]))
      mut f64 hi=lo
      for j in range(a,b) {
         def f64 sample=_wave_clamp_sample(float(samples[j]))
         if sample<lo { lo=sample lowest=j }
         if sample>hi { hi=sample highest=j }
      }
      for j in [a,min(lowest,highest),max(lowest,highest),b-1] {
         def int index=int(j)
         if index<=prev { continue }
         def f64 xx=x+0.5+float(index)*(w-1.0)/float(n)
         def f64 yy=mid-_wave_clamp_sample(float(samples[index]))*amp
         if prev>=0 && (py!=mid || yy!=mid) {
            lines=_wave_stroke(lines,px,py,xx,yy,ridge,1.5)
            if labels { fill=_wave_trace_fill(fill,px,py,xx,yy,mid,area_top,area_base) }
         }
         prev=index px=xx py=yy
      }
   }
   gui.push_clip_rect(box)
   if fill.len>0 { _=gui.paint_triangles(fill) }
   if lines.len>0 { _=gui.paint_lines(lines) }
   gui.pop_clip_rect()
}

fn spectrum_frequency(int bin) f64 {
   "Frequency in Hz of an actual 512-frame FFT bin at the monitor's 48 kHz sample rate."
   float(bin)*93.75
}

fn spectrum_level(f64 value) f64 {
   "Decode the monitor's normalized spectrum value to the displayed dBFS range."
   if !(value>=0.0 && value<=1.0) { return value>1.0 ? 0.0 : -80.0 }
   (value-1.0)*80.0
}

fn _wave_frequency_pos(f64 hz) f64 {
   if hz<=93.75 { return 0.0 }
   if hz>=24000.0 { return 1.0 }
   log10(hz/93.75)/log10(256.0)
}

fn spectrum(list rect,list bins,any ink) {
   "Draw real monitor FFT bins with a logarithmic frequency axis and -80..0 dBFS magnitude scale. DC is omitted."
   if rect.len<4 || float(rect[2])<4.0 || float(rect[3])<4.0 { return }
   def f64 scale=gui.scale()
   def bool labels=float(rect[2])>=200.0*scale && float(rect[3])>=70.0*scale
   def box=_wave_plot_box(rect,labels)
   def f64 x=float(box[0]),y=float(box[1]),w=float(box[2]),h=float(box[3])
   def int dim=gui.theme_color_u32("text_dim")
   def int grid=gui.theme_color_u32("text_dim",0.18)
   def int body=_wave_mix_ink(ink,0.10)
   def f64 line=14.0*scale
   for i in range(5) {
      def f64 yy=min(y+h-1.0,y+h*float(i)*0.25)
      gui.paint_rect(x,yy,w,1.0,grid)
      if labels {
         gui.paint_text(float(rect[0])+2.0*scale,max(y,min(y+h-line,yy-line*0.5)),to_str(-20*i),dim,true)
      }
   }
   for hz in [100.0,200.0,500.0,1000.0,2000.0,5000.0,10000.0,20000.0] {
      def f64 xx=x+w*_wave_frequency_pos(float(hz))
      gui.paint_rect(xx,y,1.0,h,grid)
   }
   if labels {
      gui.paint_text(x,y+h+2.0,"93.75",dim,true)
      if w>=290.0*scale { gui.paint_text(x+w*_wave_frequency_pos(200.0)-9.0*scale,y+h+2.0,"200",dim,true) }
      gui.paint_text(x+w*_wave_frequency_pos(1000.0)-6.0*scale,y+h+2.0,"1k",dim,true)
      if w>=290.0*scale { gui.paint_text(x+w*_wave_frequency_pos(2000.0)-6.0*scale,y+h+2.0,"2k",dim,true) }
      if w>=245.0*scale { gui.paint_text(x+w*_wave_frequency_pos(10000.0)-8.0*scale,y+h+2.0,"10k",dim,true) }
      gui.paint_text(x+w-24.0*scale,y+h+2.0,"24k",dim,true)
   }
   if bins.len<2 {
      if w>=125.0*scale && h>=20.0*scale { gui.paint_text(x+6.0*scale,y+4.0*scale,"No live snapshot",dim,true) }
      return
   }
   ;; Group only the FFT bins that fall on the same display pixel. The
   ;; highest measured magnitude and its actual frequency survive; the
   ;; connected contour is an interpolation between these display points,
   ;; not a finer-resolution FFT. Do not invent a bin at Nyquist.
   def int n=min(256,bins.len)
   mut list fill=list(n*18)
   mut list lines=list(n)
   def int ridge=_wave_alpha(body,0.98)
   def int area_top=_wave_alpha(body,0.38)
   def int area_base=_wave_alpha(body,0.04)
   def f64 floor=y+h-1.0
   mut bool first=true
   mut f64 px=x+0.5
   mut f64 py=floor
   mut int i=1
   while i<n {
      mut int best=i
      mut f64 level=_wave_unit((spectrum_level(float(bins[i]))+80.0)/80.0)
      def int col=int((w-1.0)*_wave_frequency_pos(spectrum_frequency(i)))
      i+=1
      while i<n && int((w-1.0)*_wave_frequency_pos(spectrum_frequency(i)))==col {
         def f64 next=_wave_unit((spectrum_level(float(bins[i]))+80.0)/80.0)
         if next>level { level=next best=i }
         i+=1
      }
      def f64 xx=x+0.5+(w-1.0)*_wave_frequency_pos(spectrum_frequency(best))
      def f64 yy=floor-(h-1.0)*level
      if !first && (py!=floor || yy!=floor) {
         fill=_wave_strip(fill,px,py,floor,xx,yy,floor,area_top,area_base)
         lines=_wave_stroke(lines,px,py,xx,yy,ridge,1.6)
      }
      first=false px=xx py=yy
   }
   gui.push_clip_rect(box)
   if fill.len>0 { _=gui.paint_triangles(fill) }
   if lines.len>0 { _=gui.paint_lines(lines) }
   gui.pop_clip_rect()
}
