;; Bounded voice routes per lane. A published plan contains only scalar controls,
;; eight steps and a compiled envelope. The callback never reads the project.
module core.os.sound.daw.modulation(words,limit,sources,targets,operations,polarities,default_steps,default_macros,valid_macros,valid,compile,signal,unit_range)
use core
use core.os.sound.daw.curves as curves
use core.tbuf (i64buf_store as put_i,i64buf_load as get_i,f64buf_store as put_f,f64buf_load as get_f)

;; Serialized IDs are append-only. Existing macro IDs and legacy DSP stay
;; exactly where they were in nydaw-1 and nyinstrument-1.
def list sources=["Sine","Triangle","Sample & hold","Steps","Envelope","Follower","Velocity","Macro 1","Macro 2","Macro 3","Macro 4","Macro 5","Macro 6","Macro 7","Macro 8","Rising saw","Falling saw","Square","Smooth random","Keytrack","ADSR"]
def list targets=["Cutoff","Drive","Amplitude","Width","Pan","Pitch","Resonance","Detune","Osc B mix","Pulse width","Osc B pitch"]
def list operations=["Linear","Absolute","Squared","Inverted"]
def list polarities=["Natural","Unipolar","Bipolar"]
def int limit=8
def int steps_offset=1+6*limit
def int envelope_offset=steps_offset+8
def int words=envelope_offset+curves.words

fn _in(any x,f64 lo,f64 hi) bool {
   (is_float(x) || is_int(x)) && float(x)>=lo && float(x)<=hi
}

fn default_steps() list { [1.0,0.5,-0.5,0.0,0.75,-1.0,0.25,-0.25] }

fn default_macros() list { [0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0] }

fn valid_macros(any values) bool {
   if !is_list(values) || values.len!=8 { return false }
   for value in values { if !_in(value,0.0,1.0) { return false } }
   true
}

fn valid(dict t) bool {
   def steps=t.get("mod_steps",default_steps())
   def routes=t.get("routes",[])
   if !is_list(steps) || steps.len!=8 || !is_list(routes) || routes.len>limit || !curves.valid(t.get("envelope",[]),false) { return false }
   for step in steps { if !_in(step,-1.0,1.0) { return false } }
   for r in routes {
      if !is_dict(r) { return false }
      ;; Last serialized IDs are ADSR (20) and oscillator B pitch (10).
      def source=r.get("source"),target=r.get("target")
      if !is_int(source) || source<0 || source>20 { return false }
      if !is_int(target) || target<0 || target>10 { return false }
      if !is_int(r.get("math")) || !_in(r["math"],0.0,3.0) { return false }
      if !is_int(r.get("polarity",0)) || !_in(r.get("polarity",0),0.0,2.0) { return false }
      if !is_int(r.get("lane")) || !_in(r["lane"],0.0,5.0) { return false }
      if !_in(r.get("depth"),-1.0,1.0) || !_in(r.get("rate"),0.05,32.0) { return false }
      if r["source"]==4 && t["envelope"].len==0 { return false }
   }
   true
}

fn compile(ptr p,int base,dict t,list macros,int hz) bool {
   def routes=t.get("routes",[])
   put_i(p,base,routes.len)
   for i in range(routes.len) {
      def r=routes.get(i)
      def int source=int(r["source"])
      def int a=base+1+6*i
      put_i(p,a,source)
      put_i(p,a+1,int(r["target"]))
      put_i(p,a+2,int(r["math"])|(int(r.get("polarity",0))<<2))
      put_f(p,a+3,float(r["depth"]))
      put_f(p,a+4,float(r["rate"])/float(hz))
      if source==5 { put_i(p,a+5,int(r["lane"])) }
      elif source>=7 && source<=14 { put_f(p,a+5,float(macros[source-7])) }
   }
   def steps=t.get("mod_steps",default_steps())
   for i in range(8) { put_f(p,base+steps_offset+i,float(steps[i])) }
   curves.compile(p,base+envelope_offset,t.get("envelope",[]),false)
}

@inline
fn unit_range(f64 x) f64 { x>1.0 ? 1.0 : (x<0.0 ? 0.0 : x) }

@inline
fn _random(int cycle,int note,int index) f64 {
   def int seed=((cycle+note*13+index)*1103515245+12345)&2147483647
   float((seed*1664525+1013904223)&2147483647)/1073741824.0-1.0
}

@inline
fn _bipolar(int source) bool { source<=3 || (source>=15 && source<=19) }

fn signal(ptr s,ptr p,int base,int v,int index,int age) f64 {
   def int a=base+1+index*6
   def int source=get_i(p,a)
   def f64 speed=get_f(p,a+4)
   mut f64 x=0.0
   if source<5 || (source>=15 && source<=18) {
      def f64 cycles=float(age)*speed
      def int whole=int(cycles)
      def f64 phase=cycles-float(whole)
      if source==0 { x=__flt_sin(6.283185307179586*phase) }
      elif source==1 { x=phase<0.5 ? 4.0*phase-1.0 : 3.0-4.0*phase }
      elif source==2 {
         ;; A deterministic sample for each cycle, independent of buffer boundaries.
         x=_random(whole,get_i(s,v),index)
      } elif source==3 { x=get_f(p,base+steps_offset+(whole&7)) }
      elif source==4 { x=curves.evaluate(p,base+envelope_offset,unit_range(cycles)) }
      elif source==15 { x=2.0*phase-1.0 }
      elif source==16 { x=1.0-2.0*phase }
      elif source==17 { x=phase<0.5 ? 1.0 : -1.0 }
      else {
         def f64 from=_random(whole,get_i(s,v),index)
         def f64 to=_random(whole+1,get_i(s,v),index)
         def f64 fade=phase*phase*(3.0-2.0*phase)
         x=from+(to-from)*fade
      }
   } elif source==5 {
      ;; Previous-frame detector avoids a dependency on mixer traversal order.
      def f64 input=unit_range(get_f(s,118+get_i(p,a+5)))
      ;; Keep legacy follower state in its original words. The additional
      ;; four routes have their own storage after the plucked-string delay.
      def int state=index<4 ? v+24+index : v+2080+index-4
      def f64 last=get_f(s,state)
      x=last+(input-last)*speed*(input>last ? 32.0 : 2.0)
      put_f(s,state,x)
   } elif source==6 { x=get_f(s,v+19) }
   elif source==19 { x=unit_range(float(get_i(s,v))/120.0)*2.0-1.0 }
   elif source==20 { x=unit_range(get_f(s,v+4)) }
   else { x=get_f(p,a+5) }
   def int math=get_i(p,a+2)
   def int polarity=math>>2
   if polarity==1 && _bipolar(source) { x=(x+1.0)*0.5 }
   elif polarity==2 && !_bipolar(source) { x=2.0*x-1.0 }
   def int op=math&3
   if op==1 && x<0.0 { x= -x }
   elif op==2 { x*=x }
   elif op==3 { x= -x }
   ;; At full positive depth an envelope-to-amplitude route follows the
   ;; authored levels. Zero depth leaves the ADSR alone.
   if source==4 && get_i(p,a+1)==2 && polarity==0 { x-=1.0 }
   x*get_f(p,a+3)
}
