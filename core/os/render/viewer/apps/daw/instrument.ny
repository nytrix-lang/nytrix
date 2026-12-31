;; Instrument front panel. Every editable value belongs to the project;
;; the plots describe the built-in voice's parameter-space DSP, not a scope.
module core.os.render.viewer.apps.daw.instrument(draw,source_preview,filter_db)
use core
use core.os.render.viewer.apps.daw.chains as chains
use core.os.render.viewer.apps.daw.drops as drops
use core.math (sin,cos,sqrt,log10,pow,min,max)
use core.str as str
use core.os.path as path
use core.os.sound.source.synth as oscillator
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.modulation as mod
use core.os.sound.daw.rack as rack
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.instrument_controls as controls
use core.os.render.viewer.apps.daw.modular as modular
use core.os.render.viewer.apps.daw.effects as effects
use core.os.render.viewer.apps.daw.devices as devices
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.graph as paint
use core.os.render.viewer.apps.daw.scope as scope
use core.os.render.viewer.apps.daw.response as response
use core.os.render.viewer.apps.daw.waveforms as waveforms
use core.os.render.viewer.apps.daw.soundfont as sfui
use core.os.render.viewer.apps.daw.actions as action
use core.tbuf (i64buf_store,f64buf_store)

def f64 TAU=6.283185307179586

fn _graph(dict s,int view,str node="",int strip=0) {
   s["synth_front"]=false s["synth_presets"]=false
   s["synth_graph"]=view s["synth_node"]=node s["synth_strip"]=strip
   s["synth_edit"]=node!="" s["synth_scroll_reset"]=true
}

fn _field(dict s,dict t,str field,str label,f64 lo=0.0,f64 hi=1.0,f64 fallback=0.0) {
   def f64 value=float(t.get(field,fallback))
   def f64 next=gui.slider_float(field,label,value,lo,hi)
   action.hint(label)
   if next!=value { session.update(s,t,field,next) }
}

fn _knob(dict s,dict t,str field,str label,f64 lo=0.0,f64 hi=1.0,f64 fallback=0.0) {
   def f64 value=float(t.get(field,fallback))
   def f64 next=gui.knob(field,label,value,lo,hi)
   action.hint(label)
   if next!=value { session.update(s,t,field,next) }
}

fn source_preview(int patch,f64 phase,f64 warp=0.0,int wave=0,f64 pulse_width=0.5,f64 sub=0.0) f64 {
   response.source_preview(patch,phase,warp,wave,pulse_width,sub)
}

fn _source_name(int patch,int wave=0) str {
   if patch>=1 && patch<=7 && wave>0 { return ["","Sine oscillator","Triangle oscillator","Band-limited saw","Band-limited pulse"].get(wave,"Oscillator") }
   if patch==0 { return "Note-dependent drum models" }
   if patch==1 { return "Sine oscillator" }
   if patch>=2 && patch<=4 { return "Band-limited saw oscillator" }
   if patch==5 { return "Sine + square blend" }
   if patch==6 { return "FM · 2:1 at onset" }
   if patch==7 { return "FM · 3.5:1 at onset" }
   if patch==8 { return "Dual 64 ms grains" }
   if patch==9 { return "Seeded noise generator" }
   if patch==10 { return "Plucked delay line" }
   if patch==11 { return "Sample / key zones" }
   "Wavetable · harmonic fallback"
}

fn _grain_at(f64 at,f64 span) f64 {
   ;; Same C4 procedural source, complementary Hann windows and detuned
   ;; second layer as voices._sample when no audio table is linked.
   def f64 t=at/span
   def f64 u=t-float(int(t))
   def f64 second=u>=0.5 ? u-0.5 : u+0.5
   def f64 a=0.5-0.5*sin(TAU*(u+0.25))
   def f64 b=0.5-0.5*sin(TAU*(second+0.25))
   a*sin(TAU*261.625565*span*u)+b*sin(TAU*261.625565*span*second*1.013)
}

fn _scope_h(dict s) f64 { float(s.get("synth_plot_h",138.0)) }

fn _source(dict s,dict t,int lane) {
   def int patch=int(t["patch"])
   def bool pitched=patch>=1 && patch<=7
   def int wave=pitched ? int(t.get("osc_wave",0)) : 0
   def f64 sub=pitched ? float(t.get("sub",0.0)) : 0.0
   def f64 pulse_width=float(t.get("pulse_width",0.5))
   if !s.get("synth_minimal",false) { scope.heading(lane,"Source",_source_name(patch,wave),"osc") }
   def paired=s.get("synth_pair",false) && (pitched || patch==0)
   if paired { gui.begin_columns([1.18,1.0],16.0*gui.scale()) }
   def bool file_source=patch==8 || patch==11 || patch==12
   def bool linked=file_source && t["sample"]!=""
   if linked {
      gui.spacer_px(104.0*gui.scale())
      _=waveforms.inspector(s,t,gui.last_item_rect(),design.track_color(lane))
      gui.tooltip(path.basename(t["sample"]))
   } elif patch>=1 && patch<=7 || patch==12 {
      def bool fm=wave==0 && (patch==6 || patch==7)
      def int second=pitched ? int(t.get("layer_wave",0)) : 0
      def list r=scope.frame(second>0 ? "C4 · A + B" : (fm ? "C4 · frozen FM onset" : "C4 · one oscillator"),_scope_h(s),lane,true,"osc")
      mut list<f64> values=[]
      def f64 cycles=(patch==7 && wave==0) || sub>0.0 ? 2.0 : 1.0
      def f64 warp=float(t["warp"])
      def f64 ratio=pow(2.0,float(t.get("layer_tune",0.0))/12.0)
      def f64 mix=float(t.get("layer_mix",0.0))
      def int blend=int(t.get("layer_mode",0))
      for i in range(193) {
         def f64 phase=cycles*float(i)/192.0
         mut f64 value=source_preview(patch,phase,warp,wave,pulse_width,0.0)
         if second>0 {
            def f64 b=phase*ratio
            def f64 layer=oscillator.wave_sample(second>=3 ? second+1 : second,(b-float(int(b)))*TAU,pulse_width,TAU*ratio*261.625565/48000.0)
            def f64 wet=blend==1 ? value*layer : (blend==2 ? min(1.0,max(-1.0,value+layer)) : layer)
            value+=(wet-value)*mix
         }
         values=values.append(value*(1.0-sub*0.5)+sub*0.5*sin(TAU*phase*0.5))
      }
      scope.trace(r,values,lane,true)
      scope.caption(r,"0°",cycles==2.0 ? "720°" : "360°")
      gui.tooltip("Source mix before unison, modulation, ADSR and filtering. C4 at 48 kHz.")
      if paired { gui.next_column() }
      if pitched {
         def int selected=gui.combo_box("osc_wave","Oscillator A",["Patch original","Sine","Triangle","Saw","Pulse"],wave)
         action.hint("Oscillator A")
         if selected!=wave { session.update(s,t,"osc_wave",selected) }
         if wave==4 { _field(s,t,"pulse_width","Pulse width",0.05,0.95,0.5) }
         modular.layer_controls(s,t)
         _field(s,t,"sub","Sub · octave below")
      }
   } elif patch==0 {
      def list r=scope.frame("Kick model · MIDI 36",_scope_h(s),lane,true,"osc")
      mut list<f64> values=[]
      for i in range(97) {
         def f64 at=0.12*float(i)/96.0
         values=values.append(sin(TAU*(48.0*at+2.7*at/(0.016+at)))/(1.0+13.0*at))
      }
      scope.trace(r,values,lane,true)
      scope.caption(r,"0","120 ms")
      if paired { gui.next_column() }
      controls.kit(s,lane)
   } elif patch==8 {
      def list r=scope.frame("Procedural grains · C4 reference",_scope_h(s),lane,true,"osc")
      mut list<f64> values=[]
      for i in range(257) { values=values.append(_grain_at(0.128*float(i)/256.0,float(t.get("grain_ms",64.0))*0.001)) }
      scope.trace(r,values,lane,true)
      scope.caption(r,"0","128 ms")
   } elif patch==9 || patch==10 {
      def list r=scope.frame(patch==9 ? "Seeded noise · C4 onset" : "Initial string excitation · C4",_scope_h(s),lane,true,"osc")
      mut list<f64> values=[]
      ;; Initial seed and LCG match the voice. The string's first delay
      ;; pass plays its initialized noise, before Karplus-Strong feedback.
      mut int seed=731+60*13
      def int samples=patch==9 ? 97 : int(48000.0/261.625565)
      for i in range(samples) {
         seed=(seed*1664525+1013904223)&2147483647
         values=values.append(float(seed)/1073741824.0-1.0)
      }
      scope.trace(r,values,lane,true)
      scope.caption(r,"0",str.to_fixed(float(samples)/48.0,2)+" ms")
   } else {
      def list r=scope.frame("Source",112.0,lane)
      def str detail="Choose a sample in the source editor"
      gui.push_clip_rect(r)
      gui.paint_text(float(r[0])+4.0,float(r[1])+10.0,detail,gui.theme_color("text_dim"),true)
      gui.pop_clip_rect()
   }
   if file_source {
      modular.playback_controls(s,t)
      if action.button("sampleEdit","folder",linked ? "Sample / key zones" : "Link sample") { _graph(s,0,"osc") }
      if linked {
         session.update(s,t,"reverse",gui.checkbox("reverse","Reverse",t["reverse"]))
         gui.begin_columns(2,7.0*gui.scale())
         _field(s,t,"start","Start",0.0,float(t["end"])-0.001)
         gui.next_column()
         _field(s,t,"end","End",float(t["start"])+0.001,1.0)
         gui.end_columns()
      }
   }
   if patch!=0 && patch!=9 && patch!=10 && patch!=11 {
      gui.begin_columns(2,7.0*gui.scale())
      session.update(s,t,"unison",gui.slider_int("unison","Unison",int(t["unison"]),1,8))
      action.hint("Unison")
      gui.next_column()
      _field(s,t,"detune","Detune",0.0,0.05)
      gui.end_columns()
      if gui.collapsing_header("sourceDetail","Stereo & oscillator motion",false) {
         if pitched && int(t["unison"])>1 {
            _field(s,t,"phase_spread","Phase spread")
            gui.text_colored("Unison offsets: 0–"+str.to_fixed(90.0*float(t.get("phase_spread",0.0)),0)+"°","text_dim")
         }
         gui.begin_columns(2,7.0*gui.scale())
         _field(s,t,"width","Width")
         gui.next_column()
         _field(s,t,"warp","Warp")
         gui.end_columns()
         session.update(s,t,"modulation",gui.combo_box("oscMod","Oscillator mod",["Off","FM","PM","Ring","AM"],int(t["modulation"])))
         if int(t["modulation"])>0 {
            gui.begin_columns(2,7.0*gui.scale())
            _field(s,t,"depth","Depth")
            gui.next_column()
            _field(s,t,"ratio","Ratio",0.25,8.0)
            gui.end_columns()
         }
      }
   } elif patch==11 {
      _field(s,t,"stretch","Stretch",0.25,4.0)
      session.update(s,t,"one_shot",gui.checkbox("oneShot","One shot",t["one_shot"]))
      session.update(s,t,"choke",gui.combo_box("choke","Choke",["Off","1","2","3","4","5","6","7","8"],int(t["choke"])))
   } elif patch!=0 { gui.text_colored("Single source voice","text_dim") }
   if paired { gui.end_columns() }
}

fn filter_db(f64 tone,f64 hz,f64 env=1.0,f64 rate=48000.0,f64 resonance=0.0) f64 {
   response.filter_db(tone,hz,env,rate,resonance)
}

fn _filter_reference(dict s,dict t) list {
   def list routes=t["routes"]
   mut bool routed=false
   for route in routes { if int(route["target"])==0 || int(route["target"])==6 { routed=true break } }
   if !routed { return [] }
   def ptr plan=malloc(mod.words*8)
   def ptr voice=malloc(rack.voice_words*8)
   def int patch=int(t["patch"])
   mut f64 cutoff=float(t["tone"]),res=patch>=1 && patch<=7 ? float(t.get("filter_resonance",0.0)) : 0.0
   if plan && voice {
      memset(voice,0,rack.voice_words*8)
      i64buf_store(voice,0,60)
      f64buf_store(voice,4,float(t["sustain"]))
      f64buf_store(voice,19,1.0)
      if mod.compile(plan,0,t,s["doc"]["macros"],48000) {
         def int age=int((float(t["attack"])+float(t["decay"])+0.08)*48000.0)
         for i in range(routes.len) {
            def dict route=routes[i]
            def int target=int(route["target"])
            ;; The zeroed reference state supplies silence to followers,
            ;; including their polarity transform; this is not live input.
            if target==0 || target==6 {
               def f64 delta=mod.signal(voice,plan,0,0,i,age)
               if target==0 { cutoff+=delta } else { res+=delta }
            }
         }
      }
   }
   if plan { free(plan) }
   if voice { free(voice) }
   [mod.unit_range(cutoff),mod.unit_range(res)]
}

fn _filter(dict s,dict t,int lane) {
   if !s.get("synth_minimal",false) { scope.heading(lane,"Filter & drive","Low pass  →  soft drive","cutoff") }
   def paired=s.get("synth_pair",false)
   if paired { gui.begin_columns([1.18,1.0],16.0*gui.scale()) }
   def f64 tone=float(t["tone"])
   def int patch=int(t["patch"])
   def bool pitched=patch>=1 && patch<=7
   def f64 res=pitched ? float(t.get("filter_resonance",0.0)) : 0.0
   def bool acid=patch==4
   def f64 env=acid ? float(t["sustain"]) : 1.0
   def list reference=_filter_reference(s,t)
   def bool routed=reference.len==2
   def f64 ceiling=routed || res>0.0 ? 12.0 : 0.0
   def list r=scope.frame(routed ? "Base / held C4 · 48 kHz" : (acid ? "Sustain response · 48 kHz" : "Base response · 48 kHz"),_scope_h(s),lane,false,"cutoff")
   mut list<f64> values=[]
   mut list<f64> animated=[]
   for i in range(81) {
      def f64 hz=20.0*pow(1200.0,float(i)/80.0)
      values=values.append((48.0+filter_db(tone,hz,env,48000.0,res))/(48.0+ceiling))
      if routed { animated=animated.append((48.0+filter_db(float(reference[0]),hz,env,48000.0,float(reference[1])))/(48.0+ceiling)) }
   }
   scope.trace(r,values,lane,false,routed,"cutoff")
   if routed { scope.trace(r,animated,lane,false,false,"cutoff") }
   scope.caption(r,"20 Hz","24 kHz")
   if paired { gui.next_column() }
   gui.begin_columns(2,7.0*gui.scale())
   _knob(s,t,"tone","Cutoff")
   gui.next_column()
   _knob(s,t,"drive","Drive")
   gui.end_columns()
   if pitched { _field(s,t,"filter_resonance","Resonance") }
   if routed { gui.text_colored("Held C4 · velocity 1 · silent followers","text_dim") }
   if acid { gui.text_colored("Cutoff follows amplitude envelope","text_dim") }
   gui.text_colored(ceiling>0.0 ? "Response · -48 to +12 dB" : "Response · -48 to 0 dB","text_dim")
   if gui.remaining_w()>=260.0*gui.scale() { gui.layout_row([0.0,0.0],5.0*gui.scale()) }
   if gui.button("openFilter","Open filter",gui.remaining_w(),30.0*gui.scale()) {
      session.update(s,t,"tone",1.0)
      session.update(s,t,"drive",0.0)
      if pitched { session.update(s,t,"filter_resonance",0.0) }
   }
   gui.tooltip("Raise cutoff to maximum and clear drive and resonance")
   if action.button("filterMod","filter","Filter modulation") { _graph(s,1) }
   gui.finish_layout_row()
   if paired { gui.end_columns() }
}

fn _envelope(dict s,dict t,int lane) {
   if !s.get("synth_minimal",false) { scope.heading(lane,"Amplitude","Linear ADSR","env") }
   def paired=s.get("synth_pair",false)
   if paired { gui.begin_columns([1.18,1.0],16.0*gui.scale()) }
   def list r=scope.frame("Note held through decay + 160 ms",_scope_h(s),lane,false,"env")
   def f64 attack=float(t["attack"]),decay=float(t["decay"]),sustain=float(t["sustain"]),release=float(t["release"])
   def f64 hold=0.16
   def f64 total=max(0.001,attack+decay+hold+release)
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def list points=[[x,y+h],[x+w*attack/total,y],[x+w*(attack+decay)/total,y+h*(1.0-sustain)],[x+w*(attack+decay+hold)/total,y+h*(1.0-sustain)],[x+w,y+h]]
   def target=controls.envelope_handles(s,t,lane,r,points,hold)
   paint.begin_clip(r)
   def z=gui.scale()
   for i in range(4) {
      def left=float(points[i][0]),right=float(points[i+1][0])
      if right>left { gui.paint_rect(left,y,right-left,h,gui.theme_color_u32("accent",i%2==0 ? 0.06 : 0.025)) }
      if i>0 { gui.paint_rect(left,y,1.0,h,gui.theme_color_u32("text_dim",0.24)) }
   }
   def color=scope.ink("env",lane)
   scope.shade(points,y+h,color)
   _=paint.stroke(points,gui.theme_color_u32("accent",0.15),5.0*gui.scale())
   _=paint.stroke(points,color,2.0*gui.scale())
   paint.end_clip()
   for i in range(1,4) {
      def p=points[i]
      def radius=(target==i ? 6.0 : 4.0)*z
      _=gui.paint_rounded_rect(float(p[0])-radius,float(p[1])-radius,radius*2.0,radius*2.0,radius,target==i ? gui.theme_color("text") : color)
   }
   scope.caption(r,"0",str.to_fixed(total,2)+" s")
   if paired { gui.next_column() }
   gui.begin_columns(2,7.0*gui.scale())
   _field(s,t,"attack","Attack (s)")
   gui.next_column()
   _field(s,t,"decay","Decay (s)")
   gui.end_columns()
   gui.begin_columns(2,7.0*gui.scale())
   _field(s,t,"sustain","Sustain")
   gui.next_column()
   _field(s,t,"release","Release (s)")
   gui.end_columns()
   controls.shapes(s,t,lane)
   if action.button("amplitudeMod","waveform","Amplitude modulation") { _graph(s,1) }
   if paired { gui.end_columns() }
}

fn _motion_source(int source) bool { source<=4 || (source>=15 && source<=18) || source==20 }

fn _adsr_at(dict t,f64 at) f64 {
   def f64 a=float(t["attack"]),d=float(t["decay"]),s=float(t["sustain"]),r=float(t["release"])+1.0/48000.0
   if at<a { return at/a }
   if at<a+d { return 1.0-(1.0-s)*(at-a)/d }
   def f64 release_age=at-a-d-0.16
   release_age<=0.0 ? s : max(0.0,s*(1.0-release_age/r))
}

fn _motion_values(dict s,dict t,int picked,f64 duration,bool adsr) list<f64> {
   ;; Use the actual plan compiler and signal evaluator, including polarity,
   ;; arithmetic, depth, and deterministic random source. The reference
   ;; voice is C4; only time-based sources are evaluated here.
   def ptr plan=malloc(mod.words*8)
   def ptr voice=malloc(64)
   mut list<f64> values=[]
   if plan && voice {
      memset(voice,0,64)
      i64buf_store(voice,0,60)
      if mod.compile(plan,0,t,s["doc"]["macros"],48000) {
         for i in range(97) {
            def f64 at=duration*float(i)/96.0
            if adsr { f64buf_store(voice,4,_adsr_at(t,at)) }
            values=values.append(mod.signal(voice,plan,0,0,picked,int(at*48000.0)))
         }
      }
   }
   if plan { free(plan) }
   if voice { free(voice) }
   values
}

fn _motion(dict s,dict t,int lane) {
   def list routes=t["routes"]
   scope.heading(lane,"Motion",to_str(routes.len)+" / "+to_str(mod.limit)+" routes","mod")
   mut list<int> indices=[]
   mut list<str> labels=[]
   for i in range(routes.len) {
      def dict route=routes[i]
      def int source=int(route["source"])
      if _motion_source(source) {
         indices=indices.append(i)
         labels=labels.append(mod.sources[source]+" → "+mod.targets[int(route["target"])])
      }
   }
   mut int picked=-1
   if indices.len>0 {
      def int previous=int(s.get("synth_motion_pick",0))
      def int selected=indices.len>1 ? gui.combo_box("motionRoute","Preview route",labels,int(max(0,min(indices.len-1,previous)))) : 0
      s["synth_motion_pick"]=selected
      picked=indices[selected]
      def dict route=clone(routes[picked])
      def int source=int(route["source"])
      def f64 rate=float(route["rate"])
      def bool adsr=source==20
      def f64 cycles=source==3 ? 8.0 : (source==4 ? 1.0 : 2.0)
      def f64 duration=adsr ? float(t["attack"])+float(t["decay"])+0.16+float(t["release"])+1.0/48000.0 : cycles/rate
      def list r=scope.frame(labels[selected]+" · C4",132.0,lane,true,"mod")
      def list<f64> values=_motion_values(s,t,picked,duration,adsr)
      scope.trace(r,values,lane,true,false,"mod")
      scope.caption(r,"0",str.to_fixed(duration,2)+" s")
      gui.push_id("route"+to_str(picked))
      if !adsr {
         gui.begin_columns(2,7.0*gui.scale())
         route["rate"]=gui.slider_float("rate","Rate (Hz)",rate,0.05,32.0)
         action.hint("Rate (Hz)")
         gui.next_column()
      }
      route["depth"]=gui.slider_float("depth","Depth",float(route["depth"]),-1.0,1.0)
      action.hint("Depth")
      if !adsr { gui.end_columns() }
      gui.pop_id()
      _=modular.set_route(s,lane,picked,route)
   } else {
      ;; Evaluate a proposed patch without adding a route or changing undo.
      def source=int(s.get("motion_from",0))
      def dest=int(s.get("motion_to",0))
      if _motion_source(source) {
         def adsr=source==20
         def hold=adsr ? float(t["attack"])+float(t["decay"])+0.16+float(t["release"]) : (source==3 ? 4.0 : 1.0)
         def route={"source":source,"target":dest,"math":0,"lane":0,"rate":2.0,"depth":0.25}
         def env=source==4 && t["envelope"].len==0 ? [[0.0,0.0,0.0,0.0],[0.2,1.0,1.0,1.0],[1.0,0.0,0.0,0.0]] : t["envelope"]
         def plan={"routes":[route],"mod_steps":t["mod_steps"],"envelope":env}
         def r=scope.frame("Preview  ·  "+to_str(mod.sources[source])+"  →  "+to_str(mod.targets[dest]),130.0,lane,true,"mod")
         scope.trace(r,_motion_values(s,plan,0,hold,adsr),lane,true,false,"mod")
         scope.caption(r,"0",str.to_fixed(hold,2)+" s")
      } else {
         gui.text_colored("Connect a performance source to hear it as you play.","text_dim")
      }
   }
   gui.layout_row([0.0,0.0],5.0*gui.scale())
   def int from=gui.combo_box("motionFrom","Source",mod.sources,int(s.get("motion_from",0)))
   def int dest=gui.combo_box("motionTo","Destination",mod.targets,int(s.get("motion_to",0)))
   s["motion_from"]=from s["motion_to"]=dest
   gui.finish_layout_row()
   mut existing=false
   for route in routes { if int(route["source"])==from && int(route["target"])==dest { existing=true break } }
   if gui.button("motionConnect",(existing ? "Edit  " : "Connect  ")+mod.sources[from]+" → "+mod.targets[dest],gui.remaining_w(),28.0*gui.scale(),design.track_style(lane,true)) {
      def int index=modular.connect_route(s,lane,from,dest)
      if index>=0 {
         s["synth_patch_source"]=from
         _graph(s,1,"mod"+to_str(index))
      } else { gui.toast("Remove a cable to free a modulation slot.",true) }
   }
   if action.button("modulationGraph","mod","Open modulation matrix") { _graph(s,1,picked>=0 ? "mod"+to_str(picked) : "") }
}

fn _macros(dict s,dict t,int lane) {
   def list routes=t["routes"]
   def list macros=s["doc"]["macros"]
   scope.heading(lane,"Macros","Project controls","mod")
   def f64 width=gui.remaining_w()/gui.scale()
   def int columns=width>=640.0 ? 8 : (width>=300.0 ? 4 : (width>=150.0 ? 2 : 1))
   gui.begin_columns(columns,4.0*gui.scale())
   for i in range(macros.len) {
      if i>0 { gui.next_column() }
      def f64 old=float(macros[i])
      mut bool routed=false
      for route in routes { if int(route["source"])==i+7 { routed=true break } }
      def str label="M"+to_str(i+1)+(routed ? " *" : "")
      def f64 next=gui.knob("macro"+to_str(i),label,old,0.0,1.0)
      gui.tooltip(routed ? "Routed on selected track" : "Not routed on selected track")
      if next!=old { macros[i]=next session.edit(s) }
   }
   gui.end_columns()
}

fn _external(dict s,int lane) bool {
   for item in session.insert_slots(s) { if int(item.get("track",-1))==lane { return true } }
   false
}

fn _track_links(dict s,dict t,f64 z) {
   if gui.remaining_w()>=300.0*z { gui.layout_row([0.0,0.0],6.0*z) }
   if action.button("frontRack","rack","Track FX · "+to_str(t["rack"].len)+" inserts") { _graph(s,3,"rackInput",0) }
   if action.button("frontRouting","route","Output & sends") { _graph(s,2,"routing") }
   gui.finish_layout_row()
}

;; Full-width insert cards use the graph's slot operations. A strip is
;; always explicit, so changing tracks cannot redirect edits to a bus.
fn _inserts(dict s,int lane,f64 z) {
   def int scope=gui.tab_strip("fxScope",["Track","Per voice","Delay send"],int(s.get("front_scope",0)))
   drops.scopes(s,lane)
   s["front_scope"]=scope
   def int strip=chains.scope_strip(scope)
   def list slots=modular.chain(s,lane,strip)
   def f64 width=gui.remaining_w()
   def int columns=max(1,min(4,int(width/(245.0*z))))
   for row in range((slots.len+columns-1)/columns) {
      if columns>1 { gui.begin_columns(columns,10.0*z) }
      mut bool changed=false
      for col in range(columns) {
         if col>0 { gui.next_column() }
         def int i=row*columns+col
         if changed || i>=slots.len { continue }
         gui.push_id("inline"+to_str(strip)+"_"+to_str(i))
         def dict fx=slots[i]
         def int k=int(fx["kind"])
         def open=gui.button("device",to_str(i+1)+"   "+rack.kinds[k],gui.remaining_w(),28.0*z,design.track_style(lane))
         changed=drops.slot(s,lane,strip,i,rack.kinds[k])
         if open && !drops.active() { _graph(s,3,"slot"+to_str(i),strip) }
         gui.tooltip("Drag to reorder or copy to another track · Click for routing")
         gui.layout_row([0.0,86.0*z],4.0*z)
         session.update(s,fx,"bypass",gui.checkbox("bypass","Bypass",fx["bypass"]))
         if gui.button("edit","Routing",0.0) { _graph(s,3,"slot"+to_str(i),strip) }
         gui.tooltip(effects.description(k))
         gui.begin_disabled(fx["bypass"])
         effects.edit_parameters(s,"",fx)
         gui.end_disabled()
         gui.layout_row([0.0,0.0,0.0],3.0*z)
         gui.begin_disabled(i==0)
         if gui.button("earlier","Earlier",0.0) { changed=modular.move_slot(s,lane,strip,i,-1) }
         gui.end_disabled()
         gui.begin_disabled(i+1>=slots.len)
         if gui.button("later","Later",0.0) { changed=modular.move_slot(s,lane,strip,i,1) }
         gui.end_disabled()
         if gui.button("remove","Remove",0.0) { changed=modular.remove_slot(s,lane,strip,i) }
         gui.pop_id()
      }
      if columns>1 { gui.end_columns() }
      if changed { return }
   }
   devices.library(s,lane,strip,z)
}

fn _pages(dict s,dict t,bool focused,f64 z) int {
   ;; Stable page IDs let the active module survive a dock resize.
   def prior=int(s.get("synth_front_page",0))
   def width=gui.remaining_w()
   def roomy=width>=735.0*z
   if roomy { gui.layout_row([0.0,126.0*z],9.0*z) }
   def labels=focused ? (width>=430.0*z ? ["Source","Amp","Filter","Motion","FX","Output"] : ["Wave","Amp","Tone","Mod","FX","Out"]) : ["Sound","Envelope","Motion","FX"]
   def order=focused ? [0,1,4,2,3,5] : [0,1,2,3]
   mut active=0
   for i in range(order.len) { if int(order[i])==prior { active=i } }
   def chosen=gui.tab_strip("frontPage",labels,active)
   def page=int(order.get(chosen,0))
   if roomy {
      def count=t.get("grid",[]).len
      if gui.button("patchGrid",count>0 ? "Grid · "+to_str(count) : "Patch grid",gui.remaining_w()) { _graph(s,4,"patchOut") }
      gui.tooltip("Build a patch from oscillators, envelopes and processors")
      gui.finish_layout_row()
   }
   ;; Sound groups Source, Filter and Output together. Expanding the dock
   ;; should not forget which of those modules to reopen on the next resize.
   def remembered=!focused && page==0 && (prior==4 || prior==5) ? prior : page
   if remembered!=prior || focused!=s.get("synth_focused",false) || s.get("synth_front_reset",false) {
      s["synth_front_reset"]=false
      s["synth_focused"]=focused
      s["synth_front_page"]=remembered
      s["env_handle"]=0
      gui.scroll_area_ensure_visible("instrumentBody",0.0,1.0,gui.remaining_h())
   }
   page
}

fn _output(dict s,dict t,int lane,f64 z) {
   scope.heading(lane,"Track output","Shared with Mixer")
   controls.output(s,t,lane)
   _track_links(s,t,z)
}

fn draw(dict s,int lane,f64 footer) {
   def dict t=s["doc"]["tracks"][lane]
   def f64 z=gui.scale()
   def focused=gui.remaining_w()<920.0*z
   def builtin=!_external(s,lane) && !modular.soundfont_active(s,lane)
   def page=builtin ? _pages(s,t,focused,z) : 0
   def height=max(1.0,gui.remaining_h(footer))
   def paired=focused && gui.remaining_w()>=570.0*z && height<415.0*z
   def minimal=focused && height<215.0*z
   s["synth_pair"]=paired
   s["synth_minimal"]=minimal
   s["synth_plot_h"]=paired ? min(208.0,max(95.0,height/z-48.0)) : max(88.0,min(focused ? 175.0 : 186.0,height/z*(focused ? 0.39 : 0.34)))
   gui.begin_scroll_area("instrumentBody",0.0,height)
   gui.push_id("synth")
   if _external(s,lane) {
      design.section("Native instrument","Plug-in owns the voice processing")
      if action.button("nativeInspector","sound","Open native instrument controls") { _graph(s,0,"native") }
      _track_links(s,t,z)
   } elif modular.soundfont_active(s,lane) {
      design.section("SoundFont",sfui.detail(s,lane))
      gui.text_colored("The bank owns voice generators, filters and envelopes.","text_dim")
      sfui.draw(s,lane)
      _track_links(s,t,z)
   } else {
      def f64 width=gui.remaining_w()
      if page==0 && !focused {
         gui.begin_columns([1.08,1.0,1.0],16.0*z)
         _source(s,t,lane)
         gui.next_column()
         _envelope(s,t,lane)
         gui.next_column()
         _filter(s,t,lane)
         gui.end_columns()
         gui.spacing(1.0)
         gui.separator()
         _output(s,t,lane,z)
      } elif page==0 { _source(s,t,lane)
      } elif page==1 { _envelope(s,t,lane)
      } elif page==4 { _filter(s,t,lane)
      } elif page==5 { _output(s,t,lane,z)
      } elif page==3 { _inserts(s,lane,z) } else {
         if width>=720.0*z { gui.begin_columns([1.0,1.55],13.0*z) }
         _motion(s,t,lane)
         if width>=720.0*z { gui.next_column() } else { gui.separator() }
         _macros(s,t,lane)
         if width>=720.0*z { gui.end_columns() }
      }
   }
   gui.pop_id()
   gui.end_scroll_area()
}
