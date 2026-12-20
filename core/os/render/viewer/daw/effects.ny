;; Stable processor catalog shared by the graph and contextual rack.
;; Categories are display-only: the project always stores the DSP kind ID.
module core.os.render.viewer.daw.effects(categories,category,allowed,amount_label,rate_label,description,create,choose,change_kind,edit_parameters)
use core
use core.os.sound.daw.rack as rack
use core.os.sound.daw.equalizer as eq
use core.os.render.viewer.daw.eqgraph as eq_graph
use core.os.render.viewer.daw.session as session
use core.os.render.viewer.toolkit.gui as gui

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

fn category(int k) int { k>=0 && k<groups.len ? int(groups[k]) : 0 }

fn allowed(int k,bool voice=false) bool { k>=0 && k<rack.kinds.len && !(voice && rack.time_kind(k)) }

fn amount_label(int k) str { k>=0 && k<amounts.len ? amounts[k] : "Amount" }

fn rate_label(int k) str { k>=0 && k<rates.len ? rates[k] : "Rate" }

fn description(int k) str { k>=0 && k<details.len ? details[k] : "" }

fn create(int k) dict {
   mut f64 a=0.5,b=0.45,m=1.0
   if k==24 { a=0.85 b=0.5 }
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
   {"kind":k,"bypass":false,"amount":a,"rate":b,"mix":m,"route":0,"key":0}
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
   session.edit(s)
   true
}

fn _slider(dict s,str id,dict fx,str field,str label) {
   if label=="" { return }
   session.update(s,fx,field,gui.slider_float(id+field,label,float(fx[field]),0.0,1.0))
}

fn edit_parameters(dict s,str id,dict fx) {
   def int k=int(fx["kind"])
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
      } else { _slider(s,id,fx,"amount",amount_label(k)) }
      if rack.time_kind(k) {
         def list divisions=k==24 ? ["1/4 beat","1/2 beat","1 beat","2 beats","4 beats"] : ["1/16 beat","1/8 beat","1/4 beat","1/2 beat","1 beat"]
         def int prior=int(float(fx["rate"])*4.0+0.5)
         def int next=gui.combo_box(id+"rate",rate_label(k),divisions,prior)
         if next!=prior { session.update(s,fx,"rate",float(next)*0.25) }
      } else { _slider(s,id,fx,"rate",rate_label(k)) }
   }
   _slider(s,id,fx,"mix","Dry / wet")
}
