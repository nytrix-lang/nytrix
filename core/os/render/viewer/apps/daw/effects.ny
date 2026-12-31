;; Stable processor catalog shared by the graph and contextual rack.
;; Categories are display-only: the project always stores the DSP kind ID.
module core.os.render.viewer.apps.daw.effects(recipes,banks,recipe,recipe_kinds,matches,categories,category,allowed,amount_label,rate_label,description,create,choose,change_kind,edit_parameters)
use core
use core.str as str
use core.math (max,min)
use core.os.sound.daw.rack as rack
use core.os.sound.daw.equalizer as eq
use core.os.sound.daw.sculpt as sculpt
use core.os.render.viewer.apps.daw.graph as graph
use core.os.render.viewer.apps.daw.eqgraph as eq_graph
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.interface.toolkit.gui as gui

def list categories=["All processors","Time / rhythm","Dynamics","Space","Color","Filter / EQ","Modulation","Utility"]
def list groups=[7,7,7,4,4,6,6,5,5,3,6,6,6,2,2,7,5,3,2,2,2,6,5,5,1,1,4,2,3,4,1,5,5,5,4,5,6,4,5]
def list amounts=["Gain","Width","", "Drive","Bit reduction","Depth","Depth","Cutoff","Cutoff","Feedback","Depth","Feedback","Depth","Threshold","Threshold","Pan","Vowel low","Decay","Transient shape","Threshold","Ceiling","Shift","", "Threshold","Crossfade shape","Slice cycles","Color depth","Dynamics depth","Decay","Bit reduction","Gate depth","Cutoff","Center","Center","Folds","Sensitivity","Angle","Level","Tilt"]
def list rates=["","","","","","Speed","Frequency","Resonance","Resonance","Delay time","Speed","Speed","Speed","Recovery","Recovery","","Vowel high","Damping","Response","Recovery speed","Recovery speed","","","Recovery speed","Grain length","Slice length","Age","Response speed","Damping","Sample hold","Slice length","Resonance","Resonance","Q","Brightness","Resonance","Speed","Brightness","Pivot"]
def list details=[
   "Adjust the signal level before the next stage.",
   "Mid/side stereo balance; center is the original width.",
   "Remove DC offset and very low frequency drift.",
   "Soft clipping with adjustable input drive.",
   "Reduce bit depth for digital texture.",
   "Periodic stereo amplitude modulation.",
   "Multiply the signal by a bipolar oscillator.",
   "Resonant state-variable low-pass filter.",
   "Four-stage saturating resonant low-pass filter.",
   "Short feedback delay for resonant comb tones.",
   "Modulated stereo delay for width and movement.",
   "Short modulated feedback delay.",
   "Cascaded all-pass phase modulation.",
   "Stereo-linked threshold gate with optional sidechain.",
   "Stereo-linked compression with optional sidechain.",
   "Balance the left and right channel.",
   "Two resonant formant bands.",
   "Damped feedback-delay network ambience.",
   "Emphasize or soften the initial attack.",
   "Three-band downward dynamics.",
   "Lookahead peak control; serial processing only.",
   "Shift the signal frequencies by a fixed offset.",
   "Eight peaking bands with a measured DSP response.",
   "Signal-dependent eight-band equalization.",
   "Two crossfaded half-rate heads follow the song tempo. Serial mixer only.",
   "Capture a tempo-synced slice and repeat it. Serial mixer only.",
   "Tape-like saturation, wobble, filtering and colored noise.",
   "Stereo-linked three-band upward and downward dynamics.",
   "Stereo diffusion and damped feedback ambience.",
   "Sample hold and quantization for digital degradation.",
   "Tempo-synced amplitude chopping. Serial mixer only.",
   "Resonant high pass for removing low frequencies.",
   "Focus the signal around a resonant band.",
   "Reject a narrow band around the selected frequency.",
   "Fold peaks into new harmonics and smooth the result.",
   "An envelope follower sweeps a resonant band with the input level.",
   "Rotate the stereo image with a sinusoidal oscillator.",
   "Full-wave rectifier with DC removal for octave harmonics.",
   "Balance bass against treble around a movable pivot."
]

;; New inserts keep their group, labels, explanation and starting sound together.
def list extra=[
   [3,"Feedback","Echo time","Bounce repeats across the stereo field in time with the song.",0.48,0.75,0.34],
   [3,"Feedback","Grain length","Crossfade backward slices of the incoming signal on the beat.",0.36,0.75,0.42],
   [1,"Depth","Pulse length","Duck on each beat division and ease back to full level.",0.72,1.0,1.0],
   [1,"Depth","Step length","Sweep a low pass through an eight-step rhythmic pattern.",0.86,0.5,0.92],
   [4,"Layer level","Window","Blend a granular octave above the original pitch.",0.55,0.46,0.38],
   [4,"Layer level","Window","Blend a granular octave below the original pitch.",0.62,0.8,0.44],
   [6,"Depth","Speed","Shift pitch gently with a continuously moving delay.",0.17,0.63,1.0],
   [6,"Drift","Speed","Layer three moving taps with offset stereo phases.",0.53,0.4,0.45],
   [5,"Root","Decay","Excite three tuned resonators at the root, fifth and octave.",0.4,0.5,0.48],
   [4,"Intensity","Crossover","Saturate the upper frequencies while preserving bass.",0.34,0.46,0.76],
   [4,"Drive","Tone","Asymmetric clipping adds even harmonics before tone shaping.",0.28,0.55,0.48],
   [2,"Softness","Rise time","Suppress the initial transient for swelling textures.",0.9,0.54,1.0],
   [3,"Delay","Delayed side","Delay one channel for width. Check the mix in mono.",0.42,1.0,0.6],
   [6,"Depth","Speed","Move the stereo balance from side to side.",0.74,0.29,1.0],
   [1,"Depth","Cycle","Tempo-synced or audio-triggered shape (pump, gate, trance gate, stutter, half speed, tape stop or drawn) on volume, filter, pan, width, crush, drive, time or noise, per band. Serial mixer only.",0.85,0.5,1.0],
   [2,"Depth","Release","Spectral sidechain: each of nine octave bands dips by the chosen track's level in that band, carving room for it.",0.6,0.3,1.0],
   [4,"Semitones","Window","Granular pitch shift up to an octave either way.",0.7917,0.5,1.0],
   [4,"Sample rate","Filter","Retro 8-bit sampler: aliasing hold rate, no anti-alias filter, dark output filter.",0.3,0.4,1.0],
   [2,"Drive","Softness","Push into a fixed -1 dB ceiling with a hard or rounded knee.",0.4,0.3,1.0]
]

def list banks=["Starters","Tracker","Breakcore","Lush","Pump & space"]

;; [name, processors, bank]. A processor is a kind ID or
;; [kind, amount, rate, mix, options, key] for tuned presets. Shaper options
;; are shape + 16*target + 256*band + 1024*trigger (see sculpt.pack).
def list recipes=[
   ["Velvet keys",[31,10,28],0],["Glass echo",[37,12,17],0],
   ["Cut bass",[35,34,14],0],["Tape drift",[26,36,38],0],
   ["Orbit",[46,52,39],0],["Night bloom",[50,43,28],0],
   ["Broken steps",[42,29,25],0],["Deep voltage",[44,49,14],0],
   ["Ghost choir",[43,40,28],0],["Wire garden",[47,45,46],0],
   ["Side pulse",[41,48,39],0],["Soft focus",[50,51,17],0],
   ["Tracker crunch",[[56,0.3,0.35,1.0],[1,0.2,0.45,1.0],[3,0.35,0.45,0.5]],1],
   ["LED filter",[[56,0.15,0.9,1.0],[1,0.25,0.45,1.0]],1],
   ["Chip echo",[[56,0.45,0.5,1.0],[39,0.4,0.75,0.3]],1],
   ["Module hall",[[56,0.35,0.45,1.0],[28,0.45,0.55,0.22],[1,0.3,0.45,1.0]],1],
   ["Lo-fi arp",[[56,0.6,0.6,1.0],[53,0.8,0.25,1.0,10],[39,0.3,0.5,0.25]],1],
   ["Amen mangle",[[53,1.0,0.5,1.0,100],[25,0.33,0.5,1.0],[57,0.55,0.25,1.0]],2],
   ["Gated crunch",[[49,0.45,0.55,1.0],[53,1.0,0.5,1.0,2],[57,0.45,0.2,1.0]],2],
   ["Tape stop",[[53,1.0,1.0,1.0,101]],2],
   ["Glitch stretch",[[24,0.85,0.5,1.0],[53,1.0,0.25,1.0,106],[29,0.35,0.3,0.6]],2],
   ["Reverse rush",[[40,0.6,0.75,0.6],[53,0.9,0.75,1.0,6],[57,0.4,0.4,1.0]],2],
   ["Crushed breaks",[[29,0.45,0.35,1.0],[53,0.9,0.25,1.0,65],[57,0.5,0.2,1.0]],2],
   ["Half-time drop",[[53,1.0,0.75,1.0,99],[57,0.35,0.5,1.0]],2],
   ["Shimmer wash",[[55,1.0,0.6,0.35],[28,0.92,0.35,0.6],[46,0.6,0.35,0.5]],3],
   ["Cloud pad",[[46,0.7,0.3,0.6],[10,0.4,0.3,0.5],[28,0.95,0.45,0.65],[1,0.8,0.45,1.0]],3],
   ["Endless",[[50,0.9,0.7,1.0],[28,1.0,0.3,0.75],[17,0.9,0.4,0.35],[1,0.75,0.45,1.0]],3],
   ["Dream glide",[[45,0.15,0.3,1.0],[46,0.5,0.3,0.5],[39,0.5,0.75,0.3],[28,0.85,0.4,0.5]],3],
   ["Octave halo",[[43,0.5,0.46,0.3],[44,0.5,0.8,0.25],[28,0.9,0.35,0.55],[1,0.75,0.45,1.0]],3],
   ["Tidal wash",[[53,0.6,1.0,1.0,24],[28,0.95,0.4,0.7],[46,0.6,0.25,0.5]],3],
   ["Sidechain pump",[[53,0.85,0.5,1.0,0]],4],
   ["Bass pump",[[53,0.95,0.5,1.0,256]],4],
   ["Trance gate",[[53,1.0,0.75,1.0,2]],4],
   ["Filter rise",[[53,0.9,1.0,1.0,22]],4],
   ["Pulse pan",[[53,0.8,0.5,1.0,40]],4],
   ["Follow pump",[[53,0.9,0.25,1.0,1024,1]],4],
   ["Make space",[[54,0.6,0.3,1.0,128,1]],4],
   ["Vocal pocket",[[54,0.7,0.35,1.0,99,1]],4],
   ["Kick duck",[[54,0.8,0.2,1.0,32,1]],4],
   ["Submerged",[[7,0.28,0.14,0.95],[46,0.22,0.16,0.24],[28,0.68,0.23,0.32]],3],
   ["Radio booth",[[32,0.54,0.24,0.94],[3,0.32,0.5,0.48],[14,0.44,0.35,0.76]],1]
]

fn recipe_kinds(int index) list {
   if index<0 || index>=recipes.len { return [] }
   mut list out=[]
   def list items=recipes[index][1]
   for item in items { out=out.append(is_list(item) ? int(item[0]) : int(item)) }
   out
}

fn recipe(int index,bool voice=false) list {
   if index<0 || index>=recipes.len { return [] }
   mut chain=[]
   def list items=recipes[index][1]
   for item in items {
      def int k=is_list(item) ? int(item[0]) : int(item)
      if !allowed(k,voice) { return [] }
      def dict fx=create(k)
      if is_list(item) {
         fx["amount"]=float(item[1]) fx["rate"]=float(item[2]) fx["mix"]=float(item[3])
         if item.len>4 { fx["opts"]=int(item[4]) }
         if item.len>5 { fx["key"]=int(item[5]) }
      }
      chain=chain.append(fx)
   }
   chain
}

fn matches(int k,str query) bool {
   if query=="" { return true }
   def words=str.lower(rack.kinds[k]+" "+categories[category(k)]+" "+description(k)+" "+amount_label(k)+" "+rate_label(k))
   for word in str.split_words(str.lower(query)) {
      if !str.str_contains(words,word) { return false }
   }
   true
}

fn category(int k) int { k>=39 && k<rack.kinds.len ? int(extra[k-39][0]) : k>=0 && k<groups.len ? int(groups[k]) : 0 }

fn allowed(int k,bool voice=false) bool { k>=0 && k<rack.kinds.len && !(voice && rack.time_kind(k)) }

fn amount_label(int k) str { k>=39 && k<rack.kinds.len ? to_str(extra[k-39][1]) : k>=0 && k<amounts.len ? amounts[k] : "Amount" }

fn rate_label(int k) str { k>=39 && k<rack.kinds.len ? to_str(extra[k-39][2]) : k>=0 && k<rates.len ? rates[k] : "Rate" }

fn description(int k) str { k>=39 && k<rack.kinds.len ? to_str(extra[k-39][3]) : k>=0 && k<details.len ? details[k] : "" }

fn create(int k) dict {
   mut f64 a=0.5,b=0.45,m=1.0
   if k>=39 && k<rack.kinds.len {
      def row=extra[k-39]
      a=float(row[4]) b=float(row[5]) m=float(row[6])
   } elif k==24 { a=0.85 b=0.5 }
   elif k==25 { a=0.33 b=0.5 }
   elif k==26 { a=0.4 b=0.5 m=0.5 }
   elif k==27 { a=0.4 b=0.5 m=0.65 }
   elif k==28 { a=0.55 b=0.6 m=0.28 }
   elif k==29 { a=0.3 b=0.25 m=0.65 }
   elif k==30 { a=0.6 b=0.5 }
   elif k==17 { m=0.3 }
   elif k==31 { a=0.12 }
   elif k==34 || k==37 { a=0.28 m=0.35 }
   elif k==35 || k==36 { m=0.65 }
   elif k==38 { a=0.65 }
   def dict fx={"kind":k,"bypass":false,"amount":a,"rate":b,"mix":m,"route":0,"key":0}
   if k==53 { fx["opts"]=0 fx["steps"]=[1.0,0.2,0.6,0.2,1.0,0.2,0.6,0.2,1.0,0.2,0.6,0.2,1.0,0.6,0.4,0.2] }
   elif k==54 { fx["opts"]=128 }
   fx
}

fn choose(dict s,str id,int current,bool voice=false) int {
   ;; Filtering never changes the processor until the user picks a kind.
   ;; The placeholder is local to the chooser, not a serialized effect ID.
   def str key="effect_category_"+id
   def str prev=key+"_kind"
   if int(s.get(prev,-2))!=current {
      s[key]=category(current)
      s[prev]=current
   }
   def int old=int(s.get(key,0))
   def int group=gui.combo_box(id+"category","Category",categories,old)
   s[key]=group
   mut list ids=[-1],names=["Choose processor..."]
   mut int selected=0
   for k in range(rack.kinds.len) {
      if !allowed(k,voice) || (group!=0 && category(k)!=group) { continue }
      if k==current { selected=ids.len }
      ids=ids.append(k)
      names=names.append(rack.kinds[k])
   }
   def int picked=gui.combo_box(id,"Processor",names,selected,0.0,8)
   if voice { gui.tooltip("Tempo-buffered processors belong on the track, send or bus rack.") }
   def int kind=int(ids[picked])
   kind<0 ? current : kind
}

fn change_kind(dict s,dict fx,int k,bool voice=false) bool {
   if !allowed(k,voice) || int(fx["kind"])==k { return false }
   def dict defaults=create(k)
   ;; Keep bypass and wet balance as intentional strip controls. Reset the
   ;; old algorithm's unrelated amount and rate, and constrain serial DSP.
   fx["kind"]=k
   fx["amount"]=defaults["amount"]
   fx["rate"]=defaults["rate"]
   if rack.time_kind(k) || k==20 { fx["route"]=0 }
   fx["key"]=0
   if defaults.contains("opts") { fx["opts"]=defaults["opts"] }
   if defaults.contains("steps") { fx["steps"]=defaults["steps"] }
   session.edit(s)
   true
}

fn _slider(dict s,str id,dict fx,str field,str label) {
   if label=="" { return }
   session.update(s,fx,field,gui.slider_float(id+field,label,float(fx[field]),0.0,1.0))
}

def list cycles=["1/4 beat","1/2 beat","1 beat","2 beats","4 beats"]

fn _sources(dict s,str first,str prefix="") list {
   mut list keys=[first]
   def list tracks=s["doc"]["tracks"]
   for lane in tracks { keys=keys.append(prefix+to_str(lane["name"])) }
   keys
}

fn _shape_view(dict s,str id,dict fx,int shape,f64 height) {
   ;; One cycle of the selected curve. Drawn shapes are painted in place.
   def f64 z=gui.scale()
   def list rect=gui._layout_rect(gui.remaining_w(),height*z)
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w<40.0*z || h<8.0 { return }
   graph.panel(rect,gui.theme_color("surface"),5.0*z)
   def list steps=fx.get("steps",[])
   def f64 px=x+4.0*z,py=y+4.0*z,pw=w-8.0*z,ph=h-8.0*z
   if shape==11 && steps.len==16 && gui.mouse_down() && !gui.drag_active() {
      def list m=gui.mouse_xy(),o=gui.mouse_press_xy()
      def f64 mx=float(m[0]),my=float(m[1]),ox=float(o[0]),oy=float(o[1])
      if ox>=x && ox<x+w && oy>=y && oy<y+h && mx>=px && mx<px+pw {
         def int i=int((mx-px)/pw*16.0)
         mut f64 v=1.0-(my-py)/ph
         v=v<0.0 ? 0.0 : (v>1.0 ? 1.0 : float(int(v*20.0+0.5))/20.0)
         if i>=0 && i<16 && abs(float(steps[i])-v)>0.001 {
            def list next=clone(steps)
            next[i]=v
            session.update(s,fx,"steps",next)
         }
      }
   }
   def int ink=gui.theme_color_u32("accent")
   def int dim=gui.theme_color_u32("text_dim",0.2)
   for q in range(5) { gui.paint_rect(px+pw*float(q)*0.25,py,1.0,ph,dim) }
   if shape==11 && steps.len==16 {
      for i in range(16) {
         def f64 v=float(fx["steps"][i])
         gui.paint_rect(px+pw*float(i)/16.0+z,py+ph*(1.0-v),pw/16.0-2.0*z,max(1.0,ph*v),gui.theme_color_u32("accent",0.35))
      }
   }
   mut list coords=[]
   for i in range(97) {
      def f64 p=float(i)/96.0
      def f64 v=shape==11 ? _drawn(fx,p<1.0 ? p : 0.999) : sculpt.shape_level(shape,p<1.0 ? p : 0.999,0,0)
      coords=coords.append([px+pw*p,py+ph*(1.0-v)])
   }
   graph.stroke(coords,ink,1.6*z)
}

fn _drawn(dict fx,f64 p) f64 {
   def list steps=fx.get("steps",[])
   if steps.len!=16 { return 1.0 }
   def f64 at=p*16.0
   def int i=int(at)&15
   def f64 a=float(steps[i])
   a+(float(steps[(i+1)&15])-a)*(at-float(int(at)))
}

fn _prefixed(str prefix,list items) list {
   mut list out=[]
   for item in items { out=out.append(prefix+to_str(item)) }
   out
}

fn _shaper(dict s,str id,dict fx) {
   ;; Wide strips: the curve, then two short rows of self-describing
   ;; choices. Narrow panels stack labelled controls.
   def list o=sculpt.unpack(int(fx.get("opts",0)))
   def int shape=int(o[0])
   def bool wide=gui.remaining_w()>=640.0*gui.scale()
   if wide { gui.begin_columns(5,8.0*gui.scale()) }
   _shape_view(s,id,fx,shape,wide ? 48.0 : 56.0)
   if wide { gui.next_column() }
   def int next=gui.combo_box(id+"shape",wide ? "" : "Shape",sculpt.shapes,shape,0.0,12)
   gui.tooltip("Shape · pick a curve, or Drawn to paint 16 steps in the graph")
   def int target=gui.combo_box(id+"target",wide ? "" : "Target",_prefixed(wide ? "On " : "",sculpt.targets),int(o[1]),0.0,8)
   gui.tooltip("What the shape moves. Time drags the playhead: tape stop, half speed, stutter")
   if wide { gui.next_column() }
   def int band=gui.combo_box(id+"band",wide ? "" : "Band",_prefixed("",["Full band","Low band","Mid band","High band"]),int(o[2]))
   gui.tooltip("Shape the whole signal or only the low, mid or high band")
   def int prior=int(float(fx["rate"])*4.0+0.5)
   def int cycle=gui.combo_box(id+"rate",wide ? "" : "Cycle",_prefixed(wide ? "Every " : "",cycles),prior)
   gui.tooltip("Length of one pass of the shape")
   if cycle!=prior { session.update(s,fx,"rate",float(cycle)*0.25) }
   if wide { gui.next_column() }
   def int trigger=gui.combo_box(id+"trigger",wide ? "" : "Trigger",["Tempo sync","Audio trigger"],int(o[3]))
   gui.tooltip("Tempo loops the shape; Audio restarts it on each hit")
   if next==11 && shape!=11 {
      ;; Start the drawing from the curve the user was looking at.
      mut list steps=[]
      for i in range(16) { steps=steps.append(float(int(sculpt.shape_level(shape,float(i)/16.0,0,0)*20.0+0.5))/20.0) }
      session.update(s,fx,"steps",steps)
   }
   session.update(s,fx,"opts",sculpt.pack(next,target,band,trigger))
   if trigger==1 {
      def int key=int(fx.get("key",0))
      def int picked=gui.combo_box(id+"follow",wide ? "" : "Follow",_sources(s,wide ? "Hits here" : "This signal",wide ? "Hits on " : ""),key)
      gui.tooltip("Restart on hits from this signal or another track")
      if picked!=key { session.update(s,fx,"key",picked) }
   }
   if wide { gui.next_column() }
   _slider(s,id,fx,"amount","Depth")
   if !wide { _slider(s,id,fx,"mix","Dry / wet") }
   if wide { gui.end_columns() }
}

fn _ducker(dict s,str id,dict fx) {
   def bool wide=gui.remaining_w()>=560.0*gui.scale()
   if wide { gui.begin_columns(4,8.0*gui.scale()) }
   def int key=int(fx.get("key",0))
   def int picked=gui.combo_box(id+"key",wide ? "" : "Make room for",_sources(s,"This signal",wide ? "Room for " : ""),key)
   gui.tooltip("The track whose sound carves matching bands out of this one")
   if picked!=key { session.update(s,fx,"key",picked) }
   if wide { gui.next_column() }
   def list names=["50 Hz","100 Hz","200 Hz","400 Hz","800 Hz","1.6 kHz","3.2 kHz","6.4 kHz","12.8 kHz"]
   def int opts=int(fx.get("opts",128))
   def int lo=gui.combo_box(id+"low",wide ? "" : "From",_prefixed(wide ? "From " : "",names),min(8,opts&15),0.0,9)
   gui.tooltip("Only bands in this range are carved")
   mut int hi=gui.combo_box(id+"high",wide ? "" : "To",_prefixed(wide ? "To " : "",names),min(8,(opts>>4)&15),0.0,9)
   gui.tooltip("Only bands in this range are carved")
   if hi<lo { hi=lo }
   session.update(s,fx,"opts",lo+hi*16)
   if wide { gui.next_column() }
   _slider(s,id,fx,"amount","Depth")
   if wide { gui.next_column() }
   _slider(s,id,fx,"rate","Release")
   if !wide { _slider(s,id,fx,"mix","Dry / wet") }
   if wide { gui.end_columns() }
}

fn edit_parameters(dict s,str id,dict fx) {
   def int k=int(fx["kind"])
   if k==53 { _shaper(s,id,fx) return }
   if k==54 { _ducker(s,id,fx) return }
   if k==22 || k==23 {
      def list bands=fx.get("bands",[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0])
      eq_graph.draw(s,id,bands,k==23)
      gui.begin_columns(2,8.0*gui.scale())
      for band in range(8) {
         if band>0 { gui.next_column() }
         def f64 old=float(bands[band])
         def f64 next=gui.drag_float(id+"band"+to_str(band),eq.labels[band],old,0.1,-12.0,12.0,1)
         if next!=old {
            bands[band]=next
            fx["bands"]=bands
            session.edit(s)
         }
      }
      gui.end_columns()
      if k==23 { _slider(s,id,fx,"amount",amount_label(k)) _slider(s,id,fx,"rate",rate_label(k)) }
   } elif k==21 {
      def int hz=int((float(fx["amount"])-0.5)*2000.0)
      def int next=gui.drag_int(id+"shift","Shift (Hz)",hz,1.0,-1000,1000)
      if next!=hz { session.update(s,fx,"amount",0.5+float(next)/2000.0) }
   } else {
      if k==25 {
         def int cycles=2+int(float(fx["amount"])*6.0+0.5)
         def int next=gui.drag_int(id+"amount","Slice cycles",cycles,0.25,2,8)
         if next!=cycles { session.update(s,fx,"amount",float(next-2)/6.0) }
      } elif k==55 {
         def int semis=int(float(fx["amount"])*24.0+0.5)-12
         def int next=gui.drag_int(id+"amount","Semitones",semis,0.1,-12,12)
         if next!=semis { session.update(s,fx,"amount",float(next+12)/24.0) }
      } elif k==47 {
         def a=float(fx["amount"])
         def hz=55.0+825.0*a*a
         def next=gui.drag_float(id+"amount","Root (Hz)",hz,0.25,55.0,880.0,1)
         if next!=hz { session.update(s,fx,"amount",__flt_sqrt((next-55.0)/825.0)) }
      } else { _slider(s,id,fx,"amount",amount_label(k)) }
      if rack.time_kind(k) {
         def list divisions=k==24 ? ["1/4 beat","1/2 beat","1 beat","2 beats","4 beats"] : ["1/16 beat","1/8 beat","1/4 beat","1/2 beat","1 beat"]
         def int prior=int(float(fx["rate"])*4.0+0.5)
         def int next=gui.combo_box(id+"rate",rate_label(k),divisions,prior)
         if next!=prior { session.update(s,fx,"rate",float(next)*0.25) }
      } elif k==51 {
         def old=float(fx["rate"])<0.5 ? 0 : 1
         def side=gui.combo_box(id+"rate","Delayed side",["Left","Right"],old)
         if side!=old { session.update(s,fx,"rate",float(side)) }
      } else { _slider(s,id,fx,"rate",rate_label(k)) }
   }
   _slider(s,id,fx,"mix","Dry / wet")
}
