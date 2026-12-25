;; Instrument front panel. Every editable value belongs to the project;
;; the plots describe the built-in voice's parameter-space DSP, not a scope.
module core.os.render.viewer.daw.instrument(draw,source_preview,filter_db)
use core
use core.math (sin,cos,sqrt,log10,pow,min,max)
use core.str as str
use core.os.path as path
use core.os.sound.source.synth as oscillator
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.modulation as mod
use core.os.sound.daw.rack as rack
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.daw.session as session
use core.os.render.viewer.daw.modular as modular
use core.os.render.viewer.daw.effects as effects
use core.os.render.viewer.daw.design as design
use core.os.render.viewer.daw.graph as paint
use core.os.render.viewer.daw.waveforms as waveforms
use core.os.render.viewer.daw.soundfont as sfui
use core.os.render.viewer.daw.actions as action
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
   if next!=value { session.update(s,t,field,next) }
}

fn _knob(dict s,dict t,str field,str label,f64 lo=0.0,f64 hi=1.0,f64 fallback=0.0) {
   def f64 value=float(t.get(field,fallback))
   def f64 next=gui.knob(field,label,value,lo,hi)
   if next!=value { session.update(s,t,field,next) }
}

fn _plot(str label,f64 height,int lane,bool bipolar=false) list {
   def f64 z=gui.scale()
   gui.spacer_px(height*z)
   def list r=gui.last_item_rect()
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def int base=gui.theme_color_u32("window")
   def int edge=gui.theme_color_u32("border")
   def int grid=gui.theme_color_u32("text_dim",0.15)
   def int axis=gui.theme_color_u32("text_dim",0.30)
   _=gui.paint_rounded_rect(x,y,w,h,7.0*z,edge)
   _=gui.paint_rounded_rect(x+1.0,y+1.0,max(1.0,w-2.0),max(1.0,h-2.0),6.0*z,base)
   def f64 left=x+8.0*z,top=y+22.0*z
   def f64 pw=max(1.0,w-16.0*z),ph=max(1.0,h-39.0*z)
   gui.push_clip_rect(r)
   gui.paint_text(left,y+4.0*z,label,gui.theme_color("text_dim"),true)
   for i in range(5) {
      def f64 px=left+pw*float(i)*0.25
      def f64 py=top+ph*float(i)*0.25
      gui.paint_rect(px,top,1.0,ph,grid)
      gui.paint_rect(left,py,pw,1.0,bipolar && i==2 ? axis : grid)
   }
   gui.pop_clip_rect()
   [left,top,pw,ph]
}

fn _caption(list r,str first,str last) {
   def f64 x=float(r[0]),y=float(r[1])+float(r[3])+2.0,w=float(r[2]),z=gui.scale()
   gui.paint_text(x,y,first,gui.theme_color("text_dim"),true)
   gui.paint_text(max(x,w+x-float(last.len)*6.7*z),y,last,gui.theme_color("text_dim"),true)
}

fn _trace(list r,list<f64> values,int lane,bool bipolar=false,bool muted=false) {
   if values.len<2 { return }
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def f64 z=gui.scale()
   def list ink=muted ? gui.theme_color("text_dim") : design.track_color(lane)
   def int shadow=gui.theme_color_u32("accent",0.14)
   mut list points=[]
   for i in range(values.len) {
      def f64 v=bipolar ? (values[i]+1.0)*0.5 : values[i]
      def f64 px=x+w*float(i)/float(values.len-1)
      def f64 py=y+h*(1.0-max(0.0,min(1.0,v)))
      points=points.append([px,py])
   }
   paint.begin_clip(r)
   if !muted { _=paint.stroke(points,shadow,5.0*z) }
   _=paint.stroke(points,ink,1.8*z)
   paint.end_clip()
}

fn source_preview(int patch,f64 phase,f64 warp=0.0,int wave=0,f64 pulse_width=0.5,f64 sub=0.0) f64 {
   "One source oscillator at fixed C4 note-on parameters before unison, external modulation, ADSR and filter. Bell and sub span two cycles."
   def f64 base=phase-float(int(phase))
   def f64 at=base+warp*0.15*sin(TAU*base)
   def f64 a=at*TAU
   ;; Same band-limited wave function and 48 kHz reference note as the voice.
   def f64 step=TAU*261.625565/48000.0
   if patch==12 { return 0.7*sin(a)+0.3*sin(3.0*a) }
   if patch<1 || patch>7 { return 0.0 }
   mut f64 sample=0.0
   if wave>0 {
      def int kind=wave>=3 ? wave+1 : wave
      sample=oscillator.wave_sample(kind,a,wave==4 ? pulse_width : 0.5,step)
   } elif patch==1 { sample=sin(a) }
   elif patch<=4 { sample=oscillator.wave_sample(4,a,0.5,step) }
   elif patch==5 { sample=0.55*sin(a)+0.45*oscillator.wave_sample(3,a,0.5,step) }
   elif patch==6 { sample=sin(a+4.0*sin(a*2.0)) }
   elif patch==7 { sample=sin(a+2.2*sin(a*3.5+(int(phase)%2==1 ? TAU*0.5 : 0.0))) }
   ;; The renderer crossfades toward a sine one octave below, up to 50%.
   ;; That oscillator uses the unwarped phase and spans two main cycles.
   def f64 mix=sub*0.5
   sample*(1.0-mix)+mix*sin(TAU*phase*0.5)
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

fn _module(int lane,str name,str detail) {
   def f64 z=gui.scale()
   def list r=gui._layout_rect(gui.remaining_w(),28.0*z)
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2])
   gui.paint_rounded_rect(x,y,w,28.0*z,4.0*z,design.tint(lane,0.12))
   gui.paint_rect(x,y+5.0*z,3.0*z,18.0*z,design.track_color(lane))
   gui.push_clip_rect(r)
   gui.paint_text(x+10.0*z,y+6.0*z,name,gui.theme_color("text"))
   if w>=390.0*z { gui.paint_text(x+156.0*z,y+7.0*z,detail,gui.theme_color("text_dim"),true) }
   gui.pop_clip_rect()
}

fn _source(dict s,dict t,int lane) {
   def int patch=int(t["patch"])
   def bool pitched=patch>=1 && patch<=7
   def int wave=pitched ? int(t.get("osc_wave",0)) : 0
   def f64 sub=pitched ? float(t.get("sub",0.0)) : 0.0
   def f64 pulse_width=float(t.get("pulse_width",0.5))
   _module(lane,"Source",_source_name(patch,wave))
   if pitched {
      def int selected=gui.combo_box("osc_wave","Oscillator A",["Patch original","Sine","Triangle","Saw","Pulse"],wave)
      if selected!=wave { session.update(s,t,"osc_wave",selected) }
   }
   def bool file_source=patch==8 || patch==11 || patch==12
   def bool linked=file_source && t["sample"]!=""
   if linked {
      gui.spacer_px(104.0*gui.scale())
      _=waveforms.inspector(s,t,gui.last_item_rect(),design.track_color(lane))
      gui.tooltip(path.basename(t["sample"]))
   } elif patch>=1 && patch<=7 || patch==12 {
      def bool fm=wave==0 && (patch==6 || patch==7)
      def int second=pitched ? int(t.get("layer_wave",0)) : 0
      def list r=_plot(second>0 ? "C4 · A + B" : (fm ? "C4 · frozen FM onset" : "C4 · one oscillator"),96.0,lane,true)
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
      _trace(r,values,lane,true)
      _caption(r,"0°",cycles==2.0 ? "720°" : "360°")
      gui.tooltip("Source mix before unison, modulation, ADSR and filtering. C4 at 48 kHz.")
      if pitched {
         if wave==4 { _field(s,t,"pulse_width","Pulse width",0.05,0.95,0.5) }
         modular.layer_controls(s,t)
         _field(s,t,"sub","Sub · octave below")
      }
   } elif patch==0 {
      def list r=_plot("Kick model · MIDI 36",112.0,lane,true)
      mut list<f64> values=[]
      for i in range(97) {
         def f64 at=0.12*float(i)/96.0
         values=values.append(sin(TAU*(48.0*at+2.7*at/(0.016+at)))/(1.0+13.0*at))
      }
      _trace(r,values,lane,true)
      _caption(r,"0","120 ms")
   } elif patch==8 {
      def list r=_plot("Procedural grains · C4 reference",112.0,lane,true)
      mut list<f64> values=[]
      for i in range(257) { values=values.append(_grain_at(0.128*float(i)/256.0,float(t.get("grain_ms",64.0))*0.001)) }
      _trace(r,values,lane,true)
      _caption(r,"0","128 ms")
   } elif patch==9 || patch==10 {
      def list r=_plot(patch==9 ? "Seeded noise · C4 onset" : "Initial string excitation · C4",112.0,lane,true)
      mut list<f64> values=[]
      ;; Initial seed and LCG match the voice. The string's first delay
      ;; pass plays its initialized noise, before Karplus-Strong feedback.
      mut int seed=731+60*13
      def int samples=patch==9 ? 97 : int(48000.0/261.625565)
      for i in range(samples) {
         seed=(seed*1664525+1013904223)&2147483647
         values=values.append(float(seed)/1073741824.0-1.0)
      }
      _trace(r,values,lane,true)
      _caption(r,"0",str.to_fixed(float(samples)/48.0,2)+" ms")
   } else {
      def list r=_plot("Source",112.0,lane)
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
   } else { gui.text_colored("Single source voice","text_dim") }
}

fn filter_db(f64 tone,f64 hz,f64 env=1.0,f64 rate=48000.0,f64 resonance=0.0) f64 {
   "Small-signal response of the voice filter at fixed parameters. Includes its routed blend with the TPT resonant low-pass."
   def f64 alpha=0.012+0.97*tone*tone*env
   def f64 pole=1.0-alpha
   def f64 omega=TAU*hz/rate
   def f64 pr=1.0-pole*cos(omega),pi=pole*sin(omega)
   def f64 pp=pr*pr+pi*pi
   def f64 res=mod.unit_range(resonance)
   mut f64 real=alpha*pr/pp,imag= -alpha*pi/pp
   if res>0.0 {
      ;; Bilinear transform of the actual TPT filter, expressed with
      ;; half-angle sine/cosine so Nyquist is well-defined. Blend complex
      ;; responses, not dB magnitudes; the DSP blends the sample outputs.
      def f64 g=alpha/(2.0-alpha),k=1.414213562373095-1.1*res
      def f64 c=cos(omega*0.5),si=sin(omega*0.5)
      def f64 num=g*g*c*c
      def f64 sr=num-si*si,sim=k*g*si*c
      def f64 ss=sr*sr+sim*sim
      real+=(num*sr/ss-real)*res
      imag+=( -num*sim/ss-imag)*res
   }
   20.0*log10(max(0.000000000001,sqrt(real*real+imag*imag)))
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
   _module(lane,"Filter & drive","Low pass  →  soft drive")
   def f64 tone=float(t["tone"])
   def int patch=int(t["patch"])
   def bool pitched=patch>=1 && patch<=7
   def f64 res=pitched ? float(t.get("filter_resonance",0.0)) : 0.0
   def bool acid=patch==4
   def f64 env=acid ? float(t["sustain"]) : 1.0
   def list reference=_filter_reference(s,t)
   def bool routed=reference.len==2
   def f64 ceiling=routed || res>0.0 ? 12.0 : 0.0
   def list r=_plot(routed ? "Base / held C4 · 48 kHz" : (acid ? "Sustain response · 48 kHz" : "Base response · 48 kHz"),96.0,lane)
   mut list<f64> values=[]
   mut list<f64> animated=[]
   for i in range(81) {
      def f64 hz=20.0*pow(1200.0,float(i)/80.0)
      values=values.append((48.0+filter_db(tone,hz,env,48000.0,res))/(48.0+ceiling))
      if routed { animated=animated.append((48.0+filter_db(float(reference[0]),hz,env,48000.0,float(reference[1])))/(48.0+ceiling)) }
   }
   _trace(r,values,lane,false,routed)
   if routed { _trace(r,animated,lane,false) }
   _caption(r,"20 Hz","24 kHz")
   gui.begin_columns(2,7.0*gui.scale())
   _knob(s,t,"tone","Cutoff")
   gui.next_column()
   _knob(s,t,"drive","Drive")
   gui.end_columns()
   if pitched { _field(s,t,"filter_resonance","Resonance") }
   if routed { gui.text_colored("Held C4 · velocity 1 · silent followers","text_dim") }
   if acid { gui.text_colored("Cutoff follows amplitude envelope","text_dim") }
   gui.text_colored(ceiling>0.0 ? "Response · -48 to +12 dB" : "Response · -48 to 0 dB","text_dim")
   if action.button("filterMod","filter","Filter modulation") { _graph(s,1) }
}

fn _envelope(dict s,dict t,int lane) {
   _module(lane,"Amplitude","Linear ADSR")
   def list r=_plot("Note held through decay + 160 ms",112.0,lane)
   def f64 attack=float(t["attack"]),decay=float(t["decay"]),sustain=float(t["sustain"]),release=float(t["release"])
   def f64 hold=0.16
   def f64 total=max(0.001,attack+decay+hold+release)
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def list points=[[x,y+h],[x+w*attack/total,y],[x+w*(attack+decay)/total,y+h*(1.0-sustain)],[x+w*(attack+decay+hold)/total,y+h*(1.0-sustain)],[x+w,y+h]]
   paint.begin_clip(r)
   _=paint.stroke(points,gui.theme_color_u32("accent",0.15),5.0*gui.scale())
   _=paint.stroke(points,design.track_color(lane),2.0*gui.scale())
   for p in points { _=gui.paint_rounded_rect(float(p[0])-2.0,float(p[1])-2.0,4.0,4.0,2.0,design.track_color(lane)) }
   paint.end_clip()
   _caption(r,"0",str.to_fixed(total,2)+" s")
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
   if action.button("amplitudeMod","waveform","Amplitude modulation") { _graph(s,1) }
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
   design.section("Modulation",to_str(routes.len)+" / "+to_str(mod.limit)+" voice routes")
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
      def list r=_plot(labels[selected]+" · C4",90.0,lane,true)
      def list<f64> values=_motion_values(s,t,picked,duration,adsr)
      _trace(r,values,lane,true)
      _caption(r,"0",str.to_fixed(duration,2)+" s")
      gui.push_id("route"+to_str(picked))
      if !adsr {
         gui.begin_columns(2,7.0*gui.scale())
         route["rate"]=gui.slider_float("rate","Rate (Hz)",rate,0.05,32.0)
         gui.next_column()
      }
      route["depth"]=gui.slider_float("depth","Depth",float(route["depth"]),-1.0,1.0)
      if !adsr { gui.end_columns() }
      gui.pop_id()
      _=modular.set_route(s,lane,picked,route)
   } else {
      def list r=_plot("LFO / envelope preview",90.0,lane,true)
      gui.push_clip_rect(r)
      gui.paint_text(float(r[0])+4.0,float(r[1])+4.0,"No timed modulation route on this track",gui.theme_color("text_dim"),true)
      gui.pop_clip_rect()
   }
   gui.layout_row([0.0,0.0],5.0*gui.scale())
   def int from=gui.combo_box("motionFrom","Source",mod.sources,int(s.get("motion_from",0)))
   def int dest=gui.combo_box("motionTo","Destination",mod.targets,int(s.get("motion_to",0)))
   s["motion_from"]=from s["motion_to"]=dest
   gui.finish_layout_row()
   if gui.button("motionConnect",mod.sources[from]+" → "+mod.targets[dest],gui.remaining_w()) {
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
   design.section("Macros","Project controls · routed destinations only")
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

;; Use the same processor factory and validation as the graph. The library
;; adds to the chosen chain and leaves existing slots in their current order.
fn _library(dict s,int lane,int strip,f64 z) {
   def bool wide=gui.remaining_w()>=780.0*z
   def int cols=wide ? 4 : (gui.remaining_w()>=400.0*z ? 2 : 1)
   def list slots=modular.chain(s,lane,strip)
   if slots.len==rack.slots { return }
   if slots.len==0 {
      gui.text_colored("Start with a chain","text_dim")
      def list presets=[
         ["Velvet keys",[31,10,28]],["Glass echo",[37,12,17]],
         ["Cut bass",[35,34,14]],["Tape drift",[26,36,38]]]
      for i in range(presets.len) {
         if i%cols==0 && cols>1 { gui.layout_row(wide ? [0.0,0.0,0.0,0.0] : [0.0,0.0],6.0*z) }
         def list preset=presets[i]
         def list ids=preset[1]
         if gui.button("chain"+to_str(i),preset[0],0.0,32.0*z,design.track_style(lane)) {
            mut list chain=[]
            for id in ids { chain=chain.append(effects.create(int(id))) }
            _=modular.set_chain(s,lane,strip,chain)
            return
         }
         gui.tooltip(rack.kinds[ids[0]]+"  →  "+rack.kinds[ids[1]]+"  →  "+rack.kinds[ids[2]])
      }
   }
   gui.separator()
   gui.text_colored("Add a processor   ·   "+to_str(rack.slots-slots.len)+" slots free","text_dim")
   for row in range((effects.categories.len-2+cols)/cols) {
      if cols>1 { gui.begin_columns(cols,10.0*z) }
      mut bool added=false
      for col in range(cols) {
         if col>0 { gui.next_column() }
         def int group=row*cols+col+1
         if group>=effects.categories.len || added || (strip==5 && group==1) { continue }
         _module(lane,effects.categories[group],"")
         for k in range(rack.kinds.len) {
            if effects.category(k)!=group || !effects.allowed(k,strip==5) { continue }
            if gui.button("insert"+to_str(k),rack.kinds[k],gui.remaining_w(),25.0*z) {
               added=modular.add_slot(s,lane,strip,k)
               break
            }
            gui.tooltip(effects.description(k))
         }
      }
      if cols>1 { gui.end_columns() }
      if added { return }
   }
}

;; Full-width insert cards use the graph's slot operations. A strip is
;; always explicit, so changing tracks cannot redirect edits to a bus.
fn _inserts(dict s,int lane,f64 z) {
   def int scope=gui.tab_strip("fxScope",["Track","Per voice","Delay send"],int(s.get("front_scope",0)))
   s["front_scope"]=scope
   def int strip=[0,5,6][scope]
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
         _module(lane,to_str(i+1)+"   "+rack.kinds[k],"")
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
   _library(s,lane,strip,z)
}

fn draw(dict s,int lane,f64 footer) {
   def dict t=s["doc"]["tracks"][lane]
   def f64 z=gui.scale()
   gui.begin_scroll_area("instrumentBody",0.0,max(1.0,gui.remaining_h(footer)))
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
      if width>=600.0*z { gui.layout_row([0.0,152.0*z],8.0*z) }
      def int page=gui.tab_strip("frontPage",["Sound","Envelope","Motion","FX"],int(s.get("synth_front_page",0)))
      s["synth_front_page"]=page
      if width>=600.0*z {
         if gui.button("patchGrid","Grid · "+to_str(t.get("grid",[]).len)+" modules",0.0) { _graph(s,4,"patchOut") }
         gui.finish_layout_row()
      }
      if page==0 {
         if width>=1000.0*z { gui.begin_columns([1.08,1.0,1.0],14.0*z) }
         elif width>=560.0*z { gui.begin_columns([1.15,1.0],10.0*z) }
         _source(s,t,lane)
         if width>=560.0*z { gui.next_column() } else { gui.separator() }
         if width>=1000.0*z { _envelope(s,t,lane) gui.next_column() }
         _filter(s,t,lane)
         if width>=560.0*z { gui.end_columns() }
      } elif page==1 {
         _envelope(s,t,lane)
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
