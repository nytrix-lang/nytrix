;; Control-thread compilation. Each plan owns its decoded mono tables until
;; the audio thread returns the slot. Nothing in a published plan is mutable.
module core.os.sound.daw.plan(create,release,compile,track,synth_at,grid_at,modulation_at,routing,lines,frames,cell,at,rate,poly_count,poly_event,poly_gate,sf_resource,sf_handle,beat_frames,beat_at)
use core
use core.os.sound.daw.grid as grid
use core.os.sound.daw.modulation as modulator
use core.os.sound.daw.curves as curves
use core.os.sound.daw.latency as latency
use core.os.sound.daw.rack as rack
use core.math (pow)
use core.os.sound.res as res
use core.os.sound.mixer as mixer
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.soundfont as sf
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

;; A count and up to sixteen packed events per onset, across all banks.
;; The producer fills these fixed slots; the callback walks only the count.
def int poly_base=modulation_base+6*modulator.words
def int poly_stride=17
def int poly_cells=tl.PATTERNS*tl.STEPS
def int sf_base=poly_base+tl.TRACKS*poly_cells*poly_stride

;; A stable quarter-note duration for each real timeline step. Do not
;; infer tempo from just one swung step (or a fabricated default BPM).
def int beat_base=sf_base+tl.TRACKS
def int source_base=beat_base+256

;; Append immutable oscillator controls after every existing packed region.
;; Do not consume legacy track offsets, which end at the note cells.
def int synth_base=source_base+tl.TRACKS
def int synth_stride=12
def int grid_base=synth_base+tl.TRACKS*synth_stride
def int size=grid_base+tl.TRACKS*grid.words

;; The producer owns the reference count. The consumer sees only the
;; immutable handle and exclusively mutates the synth it points to.
;; [handle, refs, rate, bank, program, path length, path bytes...]
fn sf_resource(ptr p,int lane) ptr { p ? load64(p,8*(sf_base+lane)) : 0 }

@inline
fn sf_handle(ptr resource) ptr { resource ? load64(resource,0) : 0 }

fn _sf_release(ptr resource) {
   if !resource { return }
   def int refs=i64buf_load(resource,1)-1
   if refs>0 { i64buf_store(resource,1,refs) return }
   sf.close(sf_handle(resource))
   free(resource)
}

fn _sf_matches(ptr resource,str file,int hz,int bank,int program) bool {
   if !resource || i64buf_load(resource,2)!=hz || i64buf_load(resource,3)!=bank ||
   i64buf_load(resource,4)!=program || i64buf_load(resource,5)!=file.len { return false }
   mut int i=0
   while i<file.len {
      if load8(resource,48+i)!=load8(file,i) { return false }
      i+=1
   }
   true
}

fn _soundfont(ptr p,ptr previous,int lane,dict t,int hz) bool {
   def str file=t.get("soundfont","")
   def int bank=int(t.get("sf_bank",0)),program=int(t.get("sf_program",0))
   def ptr prior=sf_resource(previous,lane)
   if _sf_matches(prior,file,hz,bank,program) {
      i64buf_store(prior,1,i64buf_load(prior,1)+1)
      store64(p,prior,(sf_base+lane)*8)
      return true
   }
   def ptr handle=sf.open(file,hz,bank,program)
   if !handle { return false }
   def ptr resource=malloc(48+file.len)
   if !resource { sf.close(handle) return false }
   store64(resource,handle,0)
   i64buf_store(resource,1,1) i64buf_store(resource,2,hz)
   i64buf_store(resource,3,bank) i64buf_store(resource,4,program)
   i64buf_store(resource,5,file.len)
   mut int i=0
   while i<file.len { store8(resource,load8(file,i),48+i) i+=1 }
   store64(p,resource,(sf_base+lane)*8)
   true
}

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

@inline
fn grid_at(int controls) int { grid_base+((controls-800)/160)*grid.words }

fn synth_at(int controls) int {
   synth_base+((controls-800)/160)*synth_stride
}

fn frames(ptr p) int { i64buf_load(p,1) }

fn rate(ptr p) int { i64buf_load(p,3) }

fn cell(ptr p,int step) int { i64buf_load(p,17+step*3) }

fn at(ptr p,int step) int { i64buf_load(p,16+step*3) }

@inline
fn beat_frames(ptr p,int step) int {
   def int count=i64buf_load(p,0)
   def int i=step<0 ? 0 : (step>=count ? count-1 : step)
   i64buf_load(p,beat_base+i)
}

@inline
fn beat_at(ptr p,int step,int frame) f64 {
   ;; Interpolate the actual compiled PPQ clock between rounded, swung
   ;; frame boundaries. Absolute phase is independent of callback size.
   def int count=i64buf_load(p,0)
   def int i=step<0 ? 0 : (step>=count ? count-1 : step)
   def int start=at(p,i)
   def int span=at(p,i+1)-start
   def int tick=i64buf_load(p,18+i*3)
   def int next=i64buf_load(p,21+i*3)
   (float(tick)+float(next-tick)*float(frame-start)/float(span))/960.0
}

fn _source_key(dict t) int {
   def int patch=int(t["patch"])
   if patch==13 { return hash([patch,t.get("soundfont",""),t.get("sf_bank",0),t.get("sf_program",0)]) }
   if patch==11 || patch==12 {
      return hash([patch,t.get("sample",""),t.get("root",60),t.get("zones",[])])
   }
   hash(patch)
}

@inline
fn _poly_cell(int lane,int source) int { poly_base+(lane*poly_cells+source)*poly_stride }

@inline
fn poly_count(ptr p,int lane,int source) int { i64buf_load(p,_poly_cell(lane,source)) }

@inline
fn poly_event(ptr p,int lane,int source,int index) int { i64buf_load(p,_poly_cell(lane,source)+1+index) }

fn poly_gate(ptr p,int step,int length) int {
   ;; Explicit durations follow the real swung sample boundaries. On a
   ;; shorter legacy bar, an event ends at the bar boundary.
   def int count=i64buf_load(p,0)
   mut int end=step+1
   while end<count && end<step+length && (cell(p,end)%tl.STEPS)!=0 { end+=1 }
   at(p,end)-at(p,step)
}

fn _compile_poly(ptr p,int lane,dict t) bool {
   def list banks=t.get("notes",[])
   if banks.len==0 { return true }
   if banks.len!=tl.PATTERNS { return false }
   for clip in range(tl.PATTERNS) {
      def list events=banks[clip]
      for event in events {
         def int start=int(event[0]),pitch=int(event[1]),length=int(event[2]),velocity=int(event[3])
         if start<0 || start>=tl.STEPS || pitch<1 || pitch>127 || length<1 || length>tl.STEPS-start || velocity<1 || velocity>127 { return false }
         def int base=_poly_cell(lane,clip*tl.STEPS+start)
         def int count=i64buf_load(p,base)
         if count>=poly_stride-1 { return false }
         i64buf_store(p,base+1+count,pitch|(length<<7)|(velocity<<13))
         i64buf_store(p,base,count+1)
      }
   }
   true
}

fn _clear(ptr p) {
   rack.release_time(p)
   mut i=0
   while i<tl.TRACKS {
      _sf_release(sf_resource(p,i))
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

fn _compile_sample_region(ptr p,int a,dict t) bool {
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
   if !_compile_sample_region(p,a+20,t) { return false }
   mut offsets=[a+20]
   for zone in t["zones"] {
      def pos=base+128+4*(offsets.len-1)
      if !_compile_sample_region(p,pos,zone) { return false }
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

fn compile(ptr p,dict doc,int hz,ptr previous=0) bool {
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
      def int count=int(bar[2])*16/int(bar[3])
      def int quarter=int(float(hz)*60.0/float(bar[1])+0.5)
      mut int j=0
      while j<count { i64buf_store(p,beat_base+offset+j,quarter) j+=1 }
      offset+=count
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
      def int patch=int(t["patch"])
      def int extra=synth_at(a)
      if t.contains("grid") { grid.compile(p,grid_at(a),t["grid"],hz) }
      if patch==8 || patch==11 {
         f64buf_store(p,extra+9,float(t.get("grain_ms",64.0))*0.001)
         f64buf_store(p,extra+10,float(t.get("grain_scan",0.45)))
         if patch==11 && !t.get("one_shot",false) { i64buf_store(p,extra+11,int(t.get("sample_loop",0))) }
      }
      if patch>=1 && patch<=7 {
         ;; Project IDs 3/4 map to the shared oscillator's saw/pulse IDs 4/5.
         def int wave=int(t.get("osc_wave",0))
         i64buf_store(p,extra,wave>=3 ? wave+1 : wave)
         f64buf_store(p,extra+1,float(t.get("pulse_width",0.5)))
         f64buf_store(p,extra+2,float(t.get("sub",0.0)))
         f64buf_store(p,extra+3,float(t.get("phase_spread",0.0)))
         f64buf_store(p,extra+4,float(t.get("filter_resonance",0.0)))
         def int second=int(t.get("layer_wave",0))
         i64buf_store(p,extra+5,second>=3 ? second+1 : second)
         f64buf_store(p,extra+6,float(t.get("layer_mix",0.0)))
         f64buf_store(p,extra+7,__flt_pow(2.0,float(t.get("layer_tune",0.0))/12.0))
         i64buf_store(p,extra+8,int(t.get("layer_mode",0)))
      }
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
      def int key=_source_key(t)
      i64buf_store(p,source_base+i,key)
      def bool preserve=previous && i64buf_load(previous,source_base+i)==key
      if !rack.compile(p,i,t["rack"],previous,preserve) ||
      !rack.compile(p,rack.sends+i,t["send_rack"],previous,preserve) { return false }
      mut slot=0
      while slot<rack.legacy_voices+rack.poly_voices {
         if !rack.compile(p,rack.voice_strip(i,slot),t["voice_rack"]) { return false }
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
      if int(t["patch"])==13 {
         ;; A dormant sample or wavetable must not block a SoundFont.
         if !_soundfont(p,previous,i,t,hz) { return false }
      } elif !_zones(p,i,t) { return false }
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
      if !_compile_poly(p,i,t) { return false }
      i+=1
   }
   for bus in doc["buses"] {
      if !rack.compile(p,i,bus,previous) { return false }
      i+=1
   }
   ;; Avoid copying the six detector levels unless a gate or compressor
   ;; actually reads a sidechain. The callback never walks the graph.
   for strip in range(rack.channels) {
      def base=rack.base+24*strip
      for slot in range(i64buf_load(p,base)) {
         def code=i64buf_load(p,base+1+slot*4)
         def int kind=code&255
         if ((code>>12)&7)>0 && (kind==14 || kind==15 || kind==54 || kind==55) {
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
