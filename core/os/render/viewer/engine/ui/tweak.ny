;; One line of the inspector for one setting of ui/options.ny. A page only
;; names the settings it shows: the kind of control, the range, the words and
;; the value come from the table, and changes go through options.change, so
;; they are saved with the player's other options.
module core.os.render.viewer.engine.ui.tweak(row,worded,rows,tune,heading,note,button_row,columns,wrapped)
use core
use core.math (floor,max)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.engine.ui.options as options
use core.os.render.viewer.graphics.effects.style as style

fn tune(dict st,str id,f64 v) bool {
   "Change a setting and tell the runtime to redraw and save."
   if !options.change(id,v) { return false }
   st["lighting_changed"]=true
   st["options_changed"]=true
   true
}

fn _rest(str id) f64 {
   ;; Style knobs know their own rest; other settings return to what this
   ;; machine started with.
   if str.startswith(id,"fx_") {
      def list r=style.row(str.str_slice(id,3,id.len))
      if r.len>0 { return float(r[9]) }
   }
   options.default_of(id)
}

fn _said(str wid,str label,f64 v,f64 lo,f64 hi,str words,f64 w) f64 {
   def int font=gui._numeric_font(gui._font_small_id())
   gui._slider_fmt_cache[gui._wid(wid)]=[v,words,font,gui._text_fit_width(font,words),false]
   gui.slider_float(wid,label,v,lo,hi,w)
}

fn _cells() { gui.layout_row([gui.remaining_w()-20.0*gui.scale(),17.0*gui.scale()],3.0*gui.scale()) }

fn worded(str id,str label,f64 v,f64 lo,f64 hi,str words) f64 {
   "A slider outside the options table, as wide as the ones in it, that shows `words` for its value."
   _cells()
   def f64 next=_said(id,label,v,lo,hi,words,0.0)
   gui.finish_layout_row()
   next
}

fn _slider(str id,list spec,f64 v,f64 w) f64 {
   def f64 lo=float(spec[6]),hi=float(spec[7])
   ;; The slider prints plain decimals. Its number cache is filled first, so
   ;; that it shows the menu's own words: 35%, Off, +0.5 EV.
   mut f64 next=_said("tweak_"+id,options.label(id),v,lo,hi,options.shown(id),w)
   if next==v { return v }
   ;; A fifth of the menu's step: fine enough to tune, round enough to repeat.
   def f64 unit=float(spec[8])>=1.0 ? float(spec[8]) : float(spec[8])*0.2
   floor(next/unit+0.5)*unit
}

fn row(dict st,str id) bool {
   "Draw one setting. True when it changed."
   def list spec=options.row_spec(id)
   if spec.len==0 || to_str(spec[3])=="run" { return false }
   def str kind=to_str(spec[3])
   def f64 v=options.value(id),rest=_rest(id),z=gui.scale()
   def bool off=abs(v-rest)>0.0005
   mut f64 next=v
   _cells()
   if kind=="toggle" { next=gui.checkbox("tweak_"+id,options.label(id),v>0.5) ? 1.0 : 0.0 }
   elif kind=="choice" {
      def list items=options.item_names(id)
      next=float(gui.combo_box("tweak_"+id,options.label(id),items,int(v),0.0,10))
   } else { next=_slider(id,spec,v,0.0) }
   _=gui.tooltip(options.describe(id))
   ;; The same cell stays empty at rest, so every control ends on one line.
   def list side=gui.last_item_rect()
   def list cell=gui._layout_rect(17.0*z,float(side[3]))
   if off {
      def f64 h=17.0*z
      def list at=[float(cell[0]),float(side[1])+(kind=="toggle" ? (float(side[3])-h)*0.5 : float(side[3])-h),float(cell[2]),h]
      if gui.icon_button_at("reset_"+id,_undo(),"",at,false,nil,"Reset "+options.label(id)) { next=rest }
      _=gui.tooltip("Back to rest")
   }
   next!=v && tune(st,id,next)
}

fn _undo() any { icons.icon_sprite("undo") }

fn rows(dict st,list ids) {
   for id in ids { _=row(st,to_str(id)) }
}

fn heading(str id,str label,bool open=true) bool { gui.collapsing_header(id,label,open) }
mut dict _wraps={}

fn wrapped(str text,f64 width,int most,int font=0) list {
   "Text broken into at most `most` lines that fit; the last one ends in dots when words are left."
   def int face=font>0 ? font : gui._font_small_id()
   def str key=text+"|"+to_str(int(width))+"|"+to_str(most)+"|"+to_str(face)
   if _wraps.contains(key) { return _wraps[key] }
   if _wraps.len>400 { _wraps={} }
   def list words=str.split_words(text)
   mut list out=[]
   mut str line=""
   mut int i=0
   while i<words.len {
      def str word=to_str(words[i]),longer=line=="" ? word : line+" "+word
      if line!="" && gui._text_fit_width(face,longer)>width {
         if out.len==most-1 {
            while line.len>1 && gui._text_fit_width(face,line+"...")>width { line=str.str_slice(line,0,line.len-1) }
            out=out.append(line+"...")
            line=""
            break
         }
         out=out.append(line)
         line=word
      } else { line=longer }
      i+=1
   }
   if line!="" { out=out.append(line) }
   _wraps[key]=own(out)
   _wraps[key]
}

fn note(str text) {
   "A quiet sentence over the width of the panel."
   for line in wrapped(text,gui.remaining_w()-4.0*gui.scale(),6,gui._font_body()) { gui.text_colored(line,"text_dim") }
}

fn columns(f64 least,int most) int {
   "How many equal cells of at least `least` points fit in a row."
   def int n=int(gui.remaining_w()/max(1.0,(least+3.0)*gui.scale()))
   n<1 ? 1 : (n>most ? most : n)
}

fn button_row(str id,list labels,int chosen,f64 least) int {
   "A grid of choices with one lit. Returns the one clicked, or -1."
   mut int picked= -1
   ;; Cells are as wide as the longest name, so that none is cut.
   mut f64 wide=least
   for name in labels { wide=max(wide,gui._text_fit_width(gui._font_body(),to_str(name))/gui.scale()+10.0) }
   def int cols=columns(wide,labels.len<6 ? labels.len : 6)
   mut list widths=[]
   for _ in range(cols) { widths=widths.append(0.0) }
   for i in range(labels.len) {
      if i%cols==0 { gui.layout_row(widths,3.0*gui.scale()) }
      if gui.segment(id+"_"+to_str(i),to_str(labels[i]),i==chosen,1.0,24.0*gui.scale()) { picked=i }
   }
   gui.finish_layout_row()
   gui.spacer_px(3.0*gui.scale())
   picked
}
