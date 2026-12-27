;; Small DAW-specific visual vocabulary shared across the editor's music views.
;; The surface and foreground remain theme-owned; track identity stays stable.
module core.os.render.viewer.daw.design(track_color,blend,tint,track_style,section,level_text,clock)
use core
use core.math (min,max,log10)
use core.str as str
use core.os.render.viewer.toolkit.gui as gui

def list colors=[
   [0.94,0.47,0.39,1.0],[0.31,0.77,0.65,1.0],[0.64,0.58,0.96,1.0],
   [0.94,0.72,0.36,1.0],[0.38,0.65,0.95,1.0],[0.85,0.51,0.75,1.0]]

fn track_color(int lane) list {
   ;; Use explicit typed indexing; dynamic max() can lose integer identity
   ;; in the native array indexing path.
   if lane<0 || lane>=6 { return colors[0] }
   colors[lane]
}

fn blend(list a,list b,f64 amount) list {
   def t=max(0.0,min(1.0,amount))
   [float(a[0])*(1.0-t)+float(b[0])*t,float(a[1])*(1.0-t)+float(b[1])*t,float(a[2])*(1.0-t)+float(b[2])*t,1.0]
}

fn tint(int lane,f64 strength=0.16) list { blend(gui.theme_color("surface"),track_color(lane),strength) }

;; The GUI consumes styles read-only. Retain at most two per channel,
;; and replace them as a group when the theme editor changes any token.
mut _styles=dict(12)
mut int _style_revision= -1

fn track_style(int lane,bool selected=false) dict {
   def int revision=gui.theme_revision()
   if revision!=_style_revision { _styles=dict(12) _style_revision=revision }
   if lane<0 || lane>=6 { lane=0 }
   def int slot=lane*2+(selected ? 1 : 0)
   if _styles.contains(slot) { return _styles[slot] }
   def bg=tint(lane,selected ? 0.30 : 0.10)
   def edge=selected ? track_color(lane) : gui.theme_color("border")
   def style={"active":{"background":bg,"border":edge,"text":gui.theme_color("text")},
      "hovered":{"background":tint(lane,0.24),"border":track_color(lane),"text":gui.theme_color("text")},
      "pressed":{"background":tint(lane,0.36),"border":track_color(lane),"text":gui.theme_color("text")}}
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
