;; The inspector's Effects page: every knob of effects/style.ny, with the
;; finished looks above them. Knobs, looks and words are read from that
;; module's tables, so a knob added there appears here by itself.
module core.os.render.viewer.engine.ui.looks(draw,recipe,mix,compare,comparing,sections)
use core
use core.math (floor)
use core.os.time (ticks)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.ui.tweak as tweak
use core.os.render.viewer.engine.ui.options as options
use core.os.render.viewer.graphics.effects.style as style

;; A section runs from the knob named here to the next one of the list, in
;; the order of the table. A new knob joins the section it was put into.
def list _STARTS=[["ink","Ink"],["paint","Paint and pencil"],["dots","Print and relief"],["pixel","Pixels and letters"],["palette","Palette and paper"],
   ["scan","Old screens"],["glow","Light"],["sharpen","Lens"],["haze","Air and weather"],["caustic","Strange light"],["drops","On the glass"],["vignette","Film"],["saturation","Colour"]]
mut list _parts=[]
mut int _parted=0

fn sections() list {
   "[title, [knob ids]] in table order; no knob is left out."
   def list all=style.rows()
   if _parted==all.len { return _parts }
   mut dict at=dict(32)
   for s in _STARTS { at[to_str(s[0])]=to_str(s[1]) }
   mut list out=[],ids=[]
   mut str title="Effects"
   for r in all {
      def str id=to_str(r[0])
      if at.contains(id) {
         if ids.len>0 { out=out.append([title,ids]) }
         title=to_str(at[id]) ids=[]
      }
      ids=ids.append(id)
   }
   if ids.len>0 { out=out.append([title,ids]) }
   _parts=own(out) _parted=all.len
   _parts
}

fn _moved(str id) bool {
   def list r=style.row(id)
   r.len>0 && abs(style.value(id)-float(r[9]))>0.0005
}

fn _number(f64 v) str {
   def int q=int(floor(abs(v)*1000.0+0.5))
   mut str frac=to_str(q%1000)
   while frac.len<3 { frac="0"+frac }
   (v<0.0 ? "-" : "")+to_str(q/1000)+(q%1000==0 ? "" : "."+frac)
}

fn recipe() str {
   "The knobs away from rest as NY_STYLE reads them; empty at rest."
   mut str out=""
   for r in style.rows() {
      def str id=to_str(r[0])
      if _moved(id) { out=out+(out=="" ? "" : ",")+id+"="+_number(style.value(id)) }
   }
   out
}

mut int _seed=0

fn _roll(int n) int {
   _seed=(_seed*48271+11)%2147483647
   n>0 ? (_seed/7)%n : 0
}

fn mix(int seed=0) {
   "A few knobs at random over a clean picture."
   _seed=(seed!=0 ? seed : ticks()/1000)%2147483646+1
   _=options.change("fx_look",0.0)
   def list all=style.rows()
   def int many=3+_roll(4)
   for _ in range(many) {
      def list r=all[_roll(all.len)]
      def str id="fx_"+to_str(r[0])
      if to_str(r[3])=="choice" { _=options.change(id,float(_roll(r[5].len))) }
      else {
         ;; Stay off the ends: every effect at full strength is only noise.
         def f64 lo=float(r[6]),hi=float(r[7]),t=0.2+0.01*float(_roll(56))
         _=options.change(id,lo+(hi-lo)*t)
      }
   }
}

;; The mix that waits while the original picture is shown.
mut list _kept=[]
mut int _kept_look=0

fn comparing() bool { _kept.len>0 }

fn compare(bool original) bool {
   "Show the plain picture, or bring the mix back. True when the picture changed."
   if original==comparing() { return false }
   if original {
      if !style.active() { return false }
      mut list all=[]
      for r in style.rows() { all=all.append(style.value(to_str(r[0]))) }
      _kept=own(all) _kept_look=style.look()
      _=options.change("fx_look",0.0)
      return true
   }
   if _kept_look<style.LOOKS().len-1 { _=options.change("fx_look",float(_kept_look)) }
   else {
      def list t=style.rows()
      for i in range(t.len) { if i<_kept.len { _=options.change("fx_"+to_str(t[i][0]),float(_kept[i])) } }
   }
   _kept=[]
   true
}

fn _touch(dict st) {
   st["lighting_changed"]=true
   ;; The plain picture of a comparison is not a choice to remember.
   if !comparing() { st["options_changed"]=true }
}

mut str _find=""

fn _found() list {
   def list words=str.split_words(str.lower(_find))
   mut list out=[]
   for r in style.rows() {
      def str text=str.lower(to_str(r[0])+" "+to_str(r[2])+" "+to_str(r[4]))
      mut bool all=true
      for w in words { if str.find(text,to_str(w))<0 { all=false } }
      if all { out=out.append("fx_"+to_str(r[0])) }
   }
   out
}

fn _tools(dict st) {
   def bool wide=tweak.columns(74.0,4)>=4
   gui.layout_row(wide ? [0.0,0.0,0.0,0.0] : [0.0,0.0],3.0*gui.scale())
   if gui.segment("looks_compare",comparing() ? "Bring back" : "Original",comparing(),1.0,24.0*gui.scale(),true) {
      if compare(!comparing()) { _touch(st) }
   }
   _=gui.tooltip("Look at the plain picture, then bring the mix back.")
   if gui.segment("looks_mix","Surprise",false,1.0,24.0*gui.scale()) { _kept=[] mix() _touch(st) }
   _=gui.tooltip("A random mix of a few effects.")
   if !wide { gui.layout_row([0.0,0.0],3.0*gui.scale()) }
   if gui.segment("looks_copy","Copy",false,1.0,24.0*gui.scale()) { st["copy_text"]="NY_STYLE="+recipe() }
   _=gui.tooltip("Copy this mix as text for the NY_STYLE variable.")
   if gui.segment("looks_reset","Reset all",false,1.0,24.0*gui.scale()) { _kept=[] if options.change("fx_look",0.0) { _touch(st) } }
}

fn draw(dict st) {
   "The page. `st` collects the changes for the runtime."
   _tools(st)
   gui.finish_layout_row()
   gui.spacer_px(3.0*gui.scale())
   def list names=style.LOOKS()
   def int now=style.look()
   if tweak.heading("looks_gallery",comparing() ? "Looks" : "Looks: "+to_str(names[now])) {
      def int pick=tweak.button_row("look",names[0:names.len-1],comparing() ? -1 : now,92.0)
      if pick>=0 { _kept=[] if options.change("fx_look",float(pick)) { _touch(st) } }
   }
   _find=gui.input_text("looks_find","",_find,"Search effects",0.0)
   gui.begin_disabled(comparing())
   if str.strip(_find)!="" {
      def list ids=_found()
      if ids.len==0 { gui.text_colored("No effect of that name","text_dim") }
      tweak.rows(st,ids)
   } else {
      def list all=sections()
      for i in range(all.len) {
         mut int on=0
         for id in all[i][1] { if _moved(to_str(id)) { on+=1 } }
         ;; The count tells where a look comes from without opening anything.
         if tweak.heading("looks_part_"+to_str(i),to_str(all[i][0])+(on>0 ? "  "+to_str(on)+" on" : ""),i==0) {
            for id in all[i][1] { _=tweak.row(st,"fx_"+to_str(id)) }
         }
      }
   }
   gui.end_disabled()
}
