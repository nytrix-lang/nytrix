;; Small DAW-specific visual vocabulary shared across the editor's music views.
;; The surface and foreground remain theme-owned; track identity stays stable.
module core.os.render.viewer.apps.daw.design(track_color,blend,tint,track_style,section,level_text,clock,beat,hold_peak)
use core
use core.math (min,max,log10)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui

def list colors=[
   [0.94,0.47,0.39,1.0],[0.31,0.77,0.65,1.0],[0.64,0.58,0.96,1.0],
   [0.94,0.72,0.36,1.0],[0.38,0.65,0.95,1.0],[0.85,0.51,0.75,1.0]]

fn track_color(int lane) list {
   ;; Use explicit typed indexing; dynamic max() can lose integer identity
   ;; in the native array indexing path.
   if lane<0 || lane>=colors.len { return colors[0] }
   colors[lane]
}

fn blend(list a,list b,f64 amount) list {
   def t=max(0.0,min(1.0,amount))
   [float(a[0])*(1.0-t)+float(b[0])*t,float(a[1])*(1.0-t)+float(b[1])*t,float(a[2])*(1.0-t)+float(b[2])*t,1.0]
}

fn tint(int lane,f64 strength=0.16) list { blend(gui.theme_color("surface"),track_color(lane),strength) }

;; Use dense slots for the three states of each channel. Rebuild on theme edits.
mut list _styles=[]
mut int _style_revision= -1

fn track_style(int lane,bool selected=false,bool occupied=true) dict {
   def int revision=gui.theme_revision()
   if revision!=_style_revision || _styles.len==0 {
      _styles=list(colors.len*3)
      for i in range(colors.len*3) { _styles=_styles.append(nil) }
      _style_revision=revision
   }
   if lane<0 || lane>=colors.len { lane=0 }
   def int slot=lane*3+(selected ? 2 : (occupied ? 1 : 0))
   if is_dict(_styles[slot]) { return _styles[slot] }
   def color=track_color(lane),text=gui.theme_color("text")
   def bg=tint(lane,selected ? 0.21 : (occupied ? 0.075 : 0.0))
   def edge=selected ? color : (occupied ? gui.theme_color("border") : bg)
   def style={"active":{"background":bg,"border":edge,"text":text},
      "hovered":{"background":tint(lane,selected ? 0.27 : 0.14),"border":color,"text":text},
      "pressed":{"background":tint(lane,0.32),"border":color,"text":text}}
   _styles[slot]=style
   style
}

fn section(str name,str context="") {
   gui.text_colored(name,"text")
   if context!="" { gui.text_colored(context,"text_dim") }
}

fn level_text(int peak) str {
   if peak<=0 { return "-inf dBFS" }
   str.to_fixed(20.0*log10(float(peak)/32767.0),1)+" dBFS"
}

fn _two(int n) str { (n<10 ? "0" : "")+to_str(n) }

fn clock(int frames,int rate=48000) str {
   def ms=int(max(0,frames))*1000/max(1,rate)
   def seconds=ms/1000
   _two(seconds/60)+":"+_two(seconds%60)+"."+_two((ms%1000)/10)
}

fn beat(f64 phase,int beats) int {
   "One-based beat in the current bar. Clamp the final playback sample."
   def int n=beats>0 ? beats : 1
   def int at=int(phase*float(n))
   at<0 ? 1 : (at>=n ? n : at+1)
}

fn hold_peak(dict s,int peak,int now) int {
   "Keep a transient readable for 900 ms, independent of display rate."
   if peak>=int(s.get("meter_peak",0)) || now>=int(s.get("meter_until",0)) {
      s["meter_peak"]=peak
      s["meter_until"]=now+900000000
   }
   int(s["meter_peak"])
}
