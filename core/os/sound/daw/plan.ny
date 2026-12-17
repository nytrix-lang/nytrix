;; Control-thread compilation. Each plan owns its decoded mono tables until
;; the audio thread returns the slot. Nothing in a published plan is mutable.
module core.os.sound.daw.plan(create,release,compile,track,modulation_at,routing,lines,frames,cell,at,rate)
use core
use core.os.sound.daw.modulation as modulator
use core.os.sound.daw.curves as curves
use core.os.sound.daw.latency as latency
use core.os.sound.daw.rack as rack
use core.math (pow)
use core.os.sound.res as res
use core.os.sound.mixer as mixer
use core.os.sound.daw.timeline as tl
use core.tbuf (i64buf_store,i64buf_load,f64buf_store,f64buf_load)

;; Header, up to 256 timing triples plus sentinel, 6 x (32 controls + 128 cells),
;; then the MIDI phase increments shared by all tracks.
;; Each track has a 128-key map of offsets into its sample descriptors
;; and up to four additional descriptors. No pointer outlives its plan.
def int routing=rack.limit+6*144
def int lines=routing+6*10

;; Word 799 is between the timing sentinel and the first track.
def int automation=lines+latency.lines
def int modulation_base=automation+12*curves.words
def int size=modulation_base+6*modulator.words

@inline
fn modulation_at(int index) int { modulation_base+index*modulator.words }

@noinline
fn _curve_base(int controls) int {
   if controls<800 || controls>=1760 { return -1 }
   automation+((controls-800)/160)*(2*curves.words)
}

@inline
fn zone_map(int index) int { rack.limit+144*index }

fn create() ptr {
   def p=malloc(size*8)
   if p { memset(p,0,size*8) }
   p
}

@inline
fn track(int index) int { 800+160*index }

fn frames(ptr p) int { i64buf_load(p,1) }

fn rate(ptr p) int { i64buf_load(p,3) }

fn cell(ptr p,int step) int { i64buf_load(p,17+step*3) }

fn at(ptr p,int step) int { i64buf_load(p,16+step*3) }

fn _clear(ptr p) {
   mut i=0
   while i<tl.TRACKS {
      def ptr table=load64(p,(track(i)+20)*8)
      if table { free(table) }
      mut j=0
      while j<4 {
         def ptr extra=load64(p,(zone_map(i)+128+j*4)*8)
         if extra { free(extra) }
         j+=1
      }
      i+=1
   }
   memset(p,0,size*8)
}

fn release(ptr p) { if p { _clear(p) free(p) } }

fn _sample(ptr p,int a,dict t) bool {
   def src=res.load(t.get("sample"))
   if !is_list(src) || src.get(0)!="SOUND_SOURCE" { return false }
   def m=src[1]
   def channels=int(m.get("channels"))
   def n=int(m.get("total_frames"))
   def bits=int(m.get("bits"))
   def hz=int(m.get("rate"))
   def fmt=int(m.get("sample_fmt"))
   def ptr data=m.get("ptr")
   if !data || n<2 || n>16000000 || channels<1 || channels>32 || hz<1 || fmt<1 || fmt>5 { return false }
   def first=int(float(t.get("start",0.0))*float(n))
   def end=int(float(t.get("end",1.0))*float(n))
   if end-first<2 { return false }
   def table=malloc(4*(end-first))
   if !table { return false }
   store64(p,table,a*8)
   i64buf_store(p,a+3,int(t["root"]))
   i64buf_store(p,a+1,end-first)
   f64buf_store(p,a+2,float(hz)/float(rate(p)))
   def reverse=t.get("reverse",false)
   mut i=0
   while i<end-first {
      def f=reverse ? end-1-i : first+i
      mut v=0.0
      mut channel=0
      while channel<channels {
         v+=mixer.sample_at(data,f,channel,channels,fmt,bits)
         channel+=1
      }
      v/=float(channels)
      if !(v>= -1.0 && v<=1.0) { v=0.0 }
      store32_f32(table,v,4*i)
      i+=1
   }
   true
}

fn _zones(ptr p,int lane,dict t) bool {
   def a=track(lane)
   def base=zone_map(lane)
   i64buf_store(p,a+24,base)
   f64buf_store(p,a+25,float(t["stretch"]))
   i64buf_store(p,a+26,int(t["choke"]))
   i64buf_store(p,a+31,t.get("one_shot",false) ? 1 : 0)
   if t["sample"]=="" { return t["patch"]!=11 }
   if !_sample(p,a+20,t) { return false }
   mut offsets=[a+20]
   for zone in t["zones"] {
      def pos=base+128+4*(offsets.len-1)
      if !_sample(p,pos,zone) { return false }
      offsets=offsets.append(pos)
   }
   mut key=0
   while key<128 {
      mut distance=129
      for offset in offsets {
         def int index=int(offset)
         def delta=key-i64buf_load(p,index+3)
         def d=delta<0 ? -delta : delta
         if d<distance {
            distance=d
            i64buf_store(p,base+key,index)
         }
      }
      key+=1
   }
   true
}

fn compile(ptr p,dict doc,int hz) bool {
   if !p || (hz!=44100 && hz!=48000 && hz!=96000) || !tl.valid(doc) { return false }
   _clear(p)
   def n=tl.compile_map(ptr_add(p,128),hz,doc["bars"],float(doc["swing"]))
   if !n { return false }
   i64buf_store(p,0,n)
   i64buf_store(p,1,at(p,n))
   f64buf_store(p,2,float(doc["master"]))
   i64buf_store(p,3,hz)
   i64buf_store(p,4,int(float(doc["delay_ms"])*float(hz)/1000.0))
   f64buf_store(p,5,float(doc["feedback"]))
   ;; Slots 6–13 map marker jumps directly to compiled steps.
   i64buf_store(p,14,doc["bars"].len)
   mut marker,offset=0,0
   for bar in doc["bars"] {
      i64buf_store(p,6+marker,offset)
      offset+=int(bar[2])*16/int(bar[3])
      marker+=1
   }
   def order=tl.order(doc["tracks"])
   if order.len!=tl.TRACKS { return false }
   i64buf_store(p,15,latency.compile(p,lines,doc,order))
   def macros=doc.get("macros",modulator.default_macros())
   mut solo=false
   for t in doc["tracks"] { if t.get("solo",false) { solo=true } }
   mut i=0
   for t in doc["tracks"] {
      def a=track(i)
      def row=routing+i*10
      i64buf_store(p,row,int(order[i]))
      mut mask=0
      for j in range(8) {
         def amount=float(t["sends"][j])
         f64buf_store(p,row+2+j,amount)
         if amount>0.0 { mask=mask | (1<<j) }
      }
      if mask!=0 { i64buf_store(p,799,i64buf_load(p,799) | 1) }
      i64buf_store(p,row+1,mask)
      i64buf_store(p,a,int(t["patch"]))
      def muted=t.get("mute",false) || (solo && !t.get("solo",false))
      mut f64 level=float(t["gain"])
      if muted { level=0.0 }
      f64buf_store(p,a+1,level)
      mut k=2
      for field in ["pan","tone","send","drive","width","detune","attack","decay","sustain","release"] {
         f64buf_store(p,a+k,float(t.get(field)))
         k+=1
      }
      i64buf_store(p,a+12,int(t["unison"]))
      i64buf_store(p,a+13,int(t["modulation"]))
      f64buf_store(p,a+14,float(t["depth"]))
      f64buf_store(p,a+15,float(t["ratio"]))
      f64buf_store(p,a+16,float(t["warp"]))
      i64buf_store(p,a+17,int(t["group"]))
      def f64 polarity=t["phase"] ? -1.0 : 1.0
      f64buf_store(p,a+18,polarity)
      f64buf_store(p,a+27,float(t["pan_depth"]))
      f64buf_store(p,a+28,float(t["pan_hz"])/float(hz))
      i64buf_store(p,a+19,t["pre"] && !muted ? 1 : 0)
      rack.compile(p,i,t["rack"])
      rack.compile(p,rack.sends+i,t["send_rack"])
      mut slot=0
      while slot<4 {
         rack.compile(p,rack.voices+i*4+slot,t["voice_rack"])
         slot+=1
      }
      ;; Track slots 29 and 30 hold offsets, or zero for the fast bypass.
      def gain=t.get("gain_curve",[])
      def warp=t.get("warp_markers",[])
      if gain.len>0 || warp.len>0 {
         def int base=_curve_base(a)
         if base<0 { return false }
         if gain.len>0 {
            if !curves.compile(p,base,gain,false) { return false }
            i64buf_store(p,a+29,base)
         }
         if warp.len>0 {
            if !curves.compile(p,base+curves.words,warp,true) { return false }
            i64buf_store(p,a+30,base+curves.words)
         }
      }
      def routes=t.get("routes",[])
      if routes.len>0 {
         if !modulator.compile(p,modulation_at(i),t,macros,hz) { return false }
         for route in routes {
            if route["source"]==5 { i64buf_store(p,799,i64buf_load(p,799) | 2) }
         }
      }
      if !_zones(p,i,t) { return false }
      k=0
      for clip in t["patterns"] {
         for note in clip {
            def cmd=int(t["commands"][k])
            def delta=cmd>=768 ? cmd-816 : 0
            def pitch=int(note)+delta
            def midi=note==0 ? 0 : (pitch<1 ? 1 : (pitch>127 ? 127 : pitch))
            def word=(cmd>=768 ? 0 : cmd)*128+midi
            i64buf_store(p,a+32+k,word)
            k+=1
         }
      }
      i+=1
   }
   for bus in doc["buses"] { rack.compile(p,i,bus) i+=1 }
   ;; Avoid copying the six detector levels unless a gate or compressor
   ;; actually reads a sidechain. The callback never walks the graph.
   for strip in range(rack.channels) {
      def base=rack.base+24*strip
      for slot in range(i64buf_load(p,base)) {
         def code=i64buf_load(p,base+1+slot*4)
         if code>=4096 && ((code&255)==14 || (code&255)==15) {
            i64buf_store(p,799,i64buf_load(p,799) | 2)
         }
      }
   }
   i=0
   while i<128 {
      f64buf_store(p,1760+i,440.0*pow(2.0,float(i-69)/12.0)/float(hz))
      i+=1
   }
   true
}
