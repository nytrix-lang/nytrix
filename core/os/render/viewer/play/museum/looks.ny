;; A compact live inspector for the engine's post pass. The shader table is
;; the authority for ranges, choice labels, help and rest values.
module core.os.render.viewer.play.museum.looks(draw)
use core
use core.str (lower,str_contains)
use core.math (abs,floor)
use core.os.render.viewer.graphics.effects.style as style
use core.os.render.viewer.interface.toolkit.gui as gui

mut list _looks=[],_views=[],_fields=[],_visible=[],_values=[]
mut list _saved=[]
mut str _query=""
mut int _filter=0,_page=0,_revision= -1
def list _tabs=["Style","Image","Changed"]
def list _ids=["fx_tab0","fx_tab1","fx_tab2"]

;; A depth-free driving grade, underwater light study and high-contrast
;; silhouette study. All use the same editable controls as named looks.
def list _recipes=[
   ["fx_drive","Rally","Lift dark road detail and soften highlights without copying depth",
      [["living",0.0],["lows",0.15],["highs",-0.20],["vibrance",0.15],["sharpen",0.15]]],
   ["fx_dive","Trench","Cool distant surfaces and add shallow water light",
      [["haze",0.35],["hazetone",5.0],["caustic",0.45],["temp",-0.15],["rim",0.10],["vignette",0.15]]],
   ["fx_plate","Ink","Trace silhouettes against muted colour and lifted shadows",
      [["ink",0.70],["inkwidth",1.25],["inktone",3.0],["saturation",0.40],["lows",0.10],["contrast",1.10]]]
]

def int PAGE=6

fn _index_fields() {
   _looks=style.LOOKS()
   for v in style.VIEWS { _views=_views.append(v[2]) }
   for r in style.rows() {
      def str id=to_str(r[0])
      _fields=_fields.append([r,"fx_"+id,"rest_"+id,lower(id+" "+to_str(r[2])),"Restore "+to_str(r[2])])
   }
}

fn _refresh() {
   if _revision==style.revision() { return }
   _values=[]
   _visible=[]
   def str needle=lower(_query)
   for i in range(_fields.len) {
      def list field=_fields[i],r=field[0]
      def f64 v=style.value(to_str(r[0]))
      _values=_values.append(v)
      if needle!="" {
         if !str_contains(field[3],needle) { continue }
      } elif _filter==2 {
         if abs(v-float(r[9]))<0.0001 { continue }
      } elif int(r[1])!=_filter { continue }
      _visible=_visible.append(i)
   }
   if _page*PAGE>=_visible.len { _page=_visible.len>0 ? (_visible.len-1)/PAGE : 0 }
   _revision=style.revision()
}

fn _snapshot() list {
   _refresh()
   [style.look(),style.view(),_values]
}

fn _compare() {
   def list current=_snapshot()
   def int look=int(_saved[0]),view=int(_saved[1])
   if look<_looks.len-1 { _=style.set_look(look) }
   else {
      for i in range(_fields.len) { _=style.change(_fields[i][0][0],float(_saved[2][i])) }
   }
   if view!=style.view() { _=style.set_view(style.VIEWS[view][0]) }
   _saved=current
}

fn _control(int i) {
   def list f=_fields[i],r=f[0]
   def str id=r[0]
   def f64 old=float(_values[i])
   mut f64 next=old
   if r[3]=="choice" { next=float(gui.combo_box(f[1],r[2],r[5],int(old))) }
   else {
      def f64 lo=float(r[6]),hi=float(r[7]),step=float(r[8])
      next=gui.slider_float(f[1],r[2],old,lo,hi)
      if next!=old && step>0.0 { next=lo+step*floor((next-lo)/step+0.5) }
   }
   _=gui.tooltip(r[4])
   if next!=old { _=style.change(id,next) }
   if _filter==2 && _query=="" {
      if gui.button(f[2],f[4]) { _=style.change(id,float(r[9])) }
   }
}

fn draw() {
   if !gui.collapsing_header("game_looks","Screen effects",false) { return }
   if _fields.len==0 { _index_fields() }
   def int look=style.look()
   def int pick=gui.combo_box("fx_look","Look",_looks,look)
   if pick!=look && pick<_looks.len-1 { _=style.set_look(pick) }
   def int view=style.view()
   def int to=gui.combo_box("fx_view","Inspect",_views,view)
   if to!=view { _=style.set_view(style.VIEWS[to][0]) }
   _=gui.tooltip(style.VIEWS[style.view()][3])
   def f64 column=gui.remaining_w()/3.0-4.0*gui.scale()
   for i in range(_recipes.len) {
      if i>0 { gui.same_line() }
      def list recipe=_recipes[i]
      if gui.button(recipe[0],recipe[1],column) {
         _saved=_snapshot()
         _=style.reset()
         if style.view()!=0 { _=style.set_view("") }
         for pair in recipe[3] { _=style.change(pair[0],float(pair[1])) }
         _filter=2 _page=0 _query="" _revision= -1
      }
      _=gui.tooltip(recipe[2])
   }
   if gui.button("fx_store","Store",column) { _saved=_snapshot() }
   _=gui.tooltip("Remember this look and inspection view for comparison")
   gui.same_line()
   gui.begin_disabled(_saved.len==0)
   if gui.button("fx_swap","Swap",column) && _saved.len>0 { _compare() }
   gui.end_disabled()
   _=gui.tooltip("Exchange the picture with the stored version")
   gui.same_line()
   if gui.button("fx_reset","Reset",column) {
      _saved=_snapshot()
      _=style.reset()
      if style.view()!=0 { _=style.set_view("") }
   }
   _=gui.tooltip("Clear the look and inspection view. Swap brings them back.")
   gui.text_colored(style.wants_depth() ? "Uses scene depth" : "No depth copy requested","text_dim")
   def str query=gui.input_text("fx_search","",_query,"Find an effect across both pages")
   if query!=_query { _query=query _revision= -1 _page=0 }
   if _query=="" {
      for i in range(3) {
         if i>0 { gui.same_line() }
         if gui.segment(_ids[i],_tabs[i],_filter==i,column) && _filter!=i {
            _filter=i _revision= -1 _page=0
         }
      }
   }
   _refresh()
   if _visible.len==0 {
      gui.text_colored(_query=="" ? "All controls at defaults" : "No matching effects","text_dim")
      return
   }
   if _visible.len>PAGE {
      if gui.button("fx_prev","Back",column) { _page=_page==0 ? (_visible.len-1)/PAGE : _page-1 }
      gui.same_line()
      if gui.button("fx_next","Next",column) { _page=(_page+1)*PAGE>=_visible.len ? 0 : _page+1 }
      gui.same_line()
      gui.text(to_str(_page+1)+" / "+to_str(1+(_visible.len-1)/PAGE))
   }
   mut int j=_page*PAGE
   while j<_visible.len && j<(_page+1)*PAGE { _control(int(_visible[j])) j+=1 }
}
