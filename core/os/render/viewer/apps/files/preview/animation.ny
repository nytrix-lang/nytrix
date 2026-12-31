;; Worker-side decode and render-owner playback clock for image previews.
;; Frames are immutable, composed RGBA8 canvases. No texture or window
;; access occurs here; the panel uploads only the currently selected frame.
module core.os.render.viewer.apps.files.preview.animation(candidate, decode, create, advance, toggle, seek, loop_toggle, delay_ns)
use core
use core.math.parse.img.gif as gif
use core.math.parse.img.webp as webp
use core.math.parse.img.apng as apng
use core.os.atomic as atom

def max_bytes=67108864
def max_frames=256

fn candidate(str ext,str data,ptr stop=0) bool {
   (ext==".gif" && gif.is_animation(data,stop)) || (ext==".webp" && webp.is_animation(data)) || (ext==".png" && apng.is_animation(data))
}

fn decode(str ext,str data,ptr stop=0) dict {
   if stop && atom.atomic_load(stop)!=0 { return {} }
   mut any result=0
   if ext==".gif" { result=gif.decode_frames(data,max_bytes,max_frames,stop) }
   elif ext==".webp" { result=webp.decode_frames(data,max_bytes,max_frames,stop) }
   elif ext==".png" { result=apng.decode_frames(data,max_bytes,max_frames,stop) }
   if !is_dict(result) { return {} }
   def frames=result.get("frames",[])
   def w=int(result.get("width",0)),h=int(result.get("height",0))
   if frames.len==0 || frames.len>max_frames || w<=0 || h<=0 ||
   w>16384 || h>16384 || w>max_bytes/(h*4) || frames.len>max_bytes/(w*h*4) { return {} }
   mut int duration=0
   mut ends=[]
   for frame in frames {
      if frame.get("data","").len!=w*h*4 { return {} }
      mut int delay=int(frame.get("duration",0))*1000000
      if ext==".gif" { delay=int(frame.get("delay",0))*10000000 }
      elif ext==".png" { delay=int(frame.get("duration_ns",delay)) }
      ;; Zero delay gets a useful default; retain ordinary 60fps/100fps
      ;; timings while bounding pathological sub-10ms wakeup requests.
      if delay<=0 { delay=100000000 }
      elif delay<10000000 { delay=10000000 }
      duration+=delay
      ends=ends.append(duration)
   }
   result["ends"]=ends
   result["duration_ns"]=duration
   result
}

fn create(dict anim) dict {
   {"index":0,"phase":0,"last":-1,"plays":0,"playing":true,"finished":false,
      "repeat":int(anim.get("loop_count",1))==0}
}

fn _limit(dict anim,dict state) int {
   if bool(state.get("repeat",false)) { return 0 }
   def count=int(anim.get("loop_count",1))
   count>1 ? count : 1
}

fn _frame_at(list ends,int phase) int {
   mut i=0
   while i+1<ends.len && phase>=int(ends[i]) { i+=1 }
   i
}

fn advance(dict anim,dict state,int now_ns,bool visible=true) int {
   def ends=anim.get("ends",[])
   if ends.len<=1 { return 0 }
   def duration=int(anim.get("duration_ns",0))
   if duration<=0 { return 0 }
   def old=int(state.get("last",-1))
   if !visible || !bool(state.get("playing",false)) {
      state["last"]=-1
      return int(state.get("index",0))
   }
   state["last"]=now_ns
   if old<0 || now_ns<=old { return int(state.get("index",0)) }
   ;; Skip missed frames arithmetically after slow renders or a stalled
   ;; host. Work is bounded by the frame count even after a long sleep.
   def elapsed=int(state.get("phase",0))+now_ns-old
   def passes=elapsed/duration
   def limit=_limit(anim,state)
   def played=int(state.get("plays",0))+passes
   if limit>0 && played>=limit {
      state["playing"]=false
      state["finished"]=true
      state["plays"]=limit
      state["phase"]=duration-1
      state["index"]=ends.len-1
      state["last"]=-1
   } else {
      def phase=elapsed%duration
      state["plays"]=limit==0 ? 0 : played
      state["phase"]=phase
      state["index"]=_frame_at(ends,phase)
   }
   int(state["index"])
}

fn seek(dict anim,dict state,int index) {
   def ends=anim.get("ends",[])
   if ends.len<=1 { return }
   mut int i=index
   if i<0 { i=0 }
   if i>=ends.len { i=ends.len-1 }
   state["index"]=i
   state["phase"]=i==0 ? 0 : int(ends[i-1])
   state["last"]=-1
   state["plays"]=0
   state["playing"]=false
   state["finished"]=false
}

fn toggle(dict anim,dict state) {
   if bool(state.get("playing",false)) {
      state["playing"]=false
   } else {
      if bool(state.get("finished",false)) { seek(anim,state,0) }
      state["playing"]=true
   }
   state["last"]=-1
}

fn loop_toggle(dict state) {
   state["repeat"]=!bool(state.get("repeat",false))
   state["plays"]=0
}

fn delay_ns(dict anim,dict state,int now_ns) int {
   ;; -1: no wakeup necessary; 0: a frame/control change is due.
   if !bool(state.get("playing",false)) { return -1 }
   def ends=anim.get("ends",[])
   if ends.len<=1 { return -1 }
   def i=int(state.get("index",0)),last=int(state.get("last",-1))
   if last<0 { return 0 }
   def elapsed=now_ns>last ? now_ns-last : 0
   def remaining=int(ends[i])-int(state.get("phase",0))-elapsed
   remaining>0 ? remaining : 0
}
