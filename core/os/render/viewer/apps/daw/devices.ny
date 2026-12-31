;; A compact editor for the actual track, voice and send chains. The same
;; chain operations back the large Instrument workspace and graph inspector.
module core.os.render.viewer.apps.daw.devices(draw,library,copy_chain,paste_chain)
use core
use core.os.render.viewer.apps.daw.chains as chains
use core.os.render.viewer.apps.daw.drops as drops
use core.math (min,max)
use core.str as str
use core.os.sound.daw.rack as rack
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.modular as modular
use core.os.render.viewer.apps.daw.effects as effects
use core.os.render.viewer.apps.daw.scope as scope

fn copy_chain(dict s,int lane,int strip) bool {
   def source=modular.chain(s,lane,strip)
   if source.len==0 { return false }
   s["device_clipboard"]=chains.snapshot(source)
   true
}

fn paste_chain(dict s,int lane,int strip) bool {
   def saved=s.get("device_clipboard",[])
   if saved.len==0 || modular.chain(s,lane,strip).len!=0 || !rack.valid(saved,strip==5) { return false }
   modular.set_chain(s,lane,strip,chains.snapshot(saved))
}

fn _starters(dict s,int lane,int strip,f64 z,bool compact) bool {
   def wide=gui.remaining_w()>=696.0*z
   def cols=wide ? 4 : (gui.remaining_w()>=245.0*z ? 2 : 1)
   ;; Preset banks keep the grid short; every chain stays draggable.
   def int old_bank=int(s.get("device_bank",0))
   def int bank=gui.tab_strip("bank",effects.banks,old_bank,0.0,(compact ? 22.0 : 26.0)*z)
   if bank!=old_bank { s["device_bank"]=bank }
   mut count=0
   for i in range(effects.recipes.len) {
      def preset=effects.recipes[i]
      if int(preset.get(2,0))!=bank { continue }
      def ids=effects.recipe_kinds(i)
      mut bool clocked=false
      for k in ids { if rack.time_kind(int(k)) { clocked=true } }
      if strip==5 && clocked { continue }
      if count%cols==0 && cols>1 { gui.layout_row(wide ? [0.0,0.0,0.0,0.0] : [0.0,0.0],5.0*z) }
      def hit=gui.button("chain"+to_str(i),preset[0],0.0,(compact ? 25.0 : 30.0)*z,design.track_style(lane))
      _=gui.drag_source("daw_device",{"recipe":i,"strip":strip},preset[0])
      def rect=gui.last_item_rect()
      def f64 part=(float(rect[2])-8.0*z-float(ids.len-1)*z)/float(ids.len)
      for j in range(ids.len) {
         gui.paint_rect(float(rect[0])+4.0*z+j*(part+z),float(rect[1])+float(rect[3])-3.0*z,part,1.5*z,design.track_color(effects.category(int(ids[j]))%6))
      }
      if hit && !drops.active() {
         _=modular.set_chain(s,lane,strip,effects.recipe(i,strip==5))
         s["device_slot"]=0
         return true
      }
      mut str flow=""
      for k in ids { flow=flow+(flow=="" ? "" : "  →  ")+rack.kinds[int(k)] }
      gui.tooltip(flow+" · Click to load or drag to a track")
      count+=1
   }
   gui.finish_layout_row()
   false
}

fn _search(dict s,str prefix,f64 z) str {
   def old=to_str(s.get(prefix,""))
   if old!="" { gui.layout_row([0.0,58.0*z],4.0*z) }
   mut str query=gui.input_text(prefix,"",old,"Find an effect, category or parameter")
   if old!="" && gui.button(prefix+"clear","Clear") { query="" }
   gui.finish_layout_row()
   s[prefix]=query
   str.strip(query)
}

fn _choices(dict s,int strip,str query) list {
   ;; Rebuild only on scope and search changes. Keep IDs stable across
   ;; filtering so a queued action cannot insert a different processor.
   def old=s.get("device_results",{})
   if old.get("query",nil)==query && old.get("strip",-1)==strip { return old["items"] }
   mut items=[]
   for k in range(rack.kinds.len) {
      if effects.allowed(k,strip==5) && effects.matches(k,query) { items=items.append(k) }
   }
   s["device_results"]={"query":query,"strip":strip,"items":items}
   items
}

fn _add(dict s,int lane,int strip,int k,f64 z) bool {
   def hit=gui.button("insert"+to_str(k),rack.kinds[k],gui.remaining_w(),25.0*z)
   _=gui.drag_source("daw_device",{"kind":k,"strip":strip},rack.kinds[k])
   gui.tooltip(effects.description(k)+" · Click to add or drag to a slot or track")
   if hit && !drops.active() && modular.add_slot(s,lane,strip,k) {
      s["device_slot"]=modular.chain(s,lane,strip).len-1
      s["device_add"]=false
      return true
   }
   false
}

fn _results(dict s,int lane,int strip,list items,f64 z) {
   if items.len==0 { gui.text_colored("No matching processors","text_dim") return }
   def int cols=min(5,max(1,int(gui.remaining_w()/(156.0*z))))
   for i in range(items.len) {
      if i%cols==0 {
         if cols==5 { gui.layout_row([0.0,0.0,0.0,0.0,0.0],4.0*z) }
         elif cols==4 { gui.layout_row([0.0,0.0,0.0,0.0],4.0*z) }
         elif cols==3 { gui.layout_row([0.0,0.0,0.0],4.0*z) }
         elif cols==2 { gui.layout_row([0.0,0.0],4.0*z) }
      }
      if _add(s,lane,strip,int(items[i]),z) { break }
   }
   gui.finish_layout_row()
}

fn library(dict s,int lane,int strip,f64 z) {
   def wide=gui.remaining_w()>=780.0*z
   def cols=wide ? 4 : (gui.remaining_w()>=400.0*z ? 2 : 1)
   def slots=modular.chain(s,lane,strip)
   if slots.len==rack.slots { return }
   def query=_search(s,"fxQuery",z)
   if query!="" { _results(s,lane,strip,_choices(s,strip,query),z) return }
   if slots.len==0 {
      gui.text_colored("Start with a chain","text_dim")
      if _starters(s,lane,strip,z,false) { return }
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
         scope.heading(lane,effects.categories[group],"")
         for k in range(rack.kinds.len) {
            if effects.category(k)==group && effects.allowed(k,strip==5) && _add(s,lane,strip,k,z) { added=true break }
         }
      }
      if cols>1 { gui.end_columns() }
      if added { return }
   }
}

fn _menu(dict s,int lane,int strip,list slots,int pick,f64 z) bool {
   mut op=""
   def has=slots.len>0
   if actions.menu("options","Edit","deviceOptions",gui.remaining_w(),gui._item_h(),256.0*z) {
      if gui.menu_item("copy","Copy chain","",false,has) { op="copy" }
      def saved=s.get("device_clipboard",[])
      def ok=!has && saved.len>0 && rack.valid(saved,strip==5)
      if gui.menu_item("paste","Paste into empty chain","",false,ok) { op="paste" }
      gui.menu_separator()
      if gui.menu_item("duplicate","Duplicate processor","Ctrl+drag",false,has && slots.len<rack.slots) { op="duplicate" }
      if gui.menu_item("reset","Reset parameters","",false,has) { op="reset" }
      if gui.menu_item("earlier","Move earlier","",false,pick>0) { op="earlier" }
      if gui.menu_item("later","Move later","",false,pick>=0 && pick+1<slots.len) { op="later" }
      if gui.menu_item("remove","Remove processor","",false,has) { op="remove" }
      gui.end_popup()
   }
   if op=="copy" { if copy_chain(s,lane,strip) { gui.toast("Chain copied",false) } }
   elif op=="paste" { _=paste_chain(s,lane,strip) s["device_slot"]=0 s["device_add"]=false }
   elif op=="duplicate" {
      def next=chains.place(slots,slots[pick],-1,pick+1)
      if next.len>0 && chains.set_chain(s,lane,strip,next) { s["device_slot"]=pick+1 s["device_add"]=false }
   }
   elif op=="reset" {
      def fx=slots[pick]
      def fresh=effects.create(int(fx["kind"]))
      for field in ["bypass","route","key"] { fresh[field]=fx.get(field,fresh[field]) }
      def next=clone(slots)
      next[pick]=fresh
      _=chains.set_chain(s,lane,strip,next)
      s["device_add"]=false
   }
   elif op=="remove" { _=modular.remove_slot(s,lane,strip,pick) }
   elif op!="" {
      def shift=op=="earlier" ? -1 : 1
      if modular.move_slot(s,lane,strip,pick,shift) { s["device_slot"]=pick+shift }
   }
   op!=""
}

fn _card(dict s,int lane,int strip,int i,dict fx,bool selected,f64 h,f64 z) int {
   def int k=int(fx["kind"]),group=effects.category(k)
   def str name=rack.kinds[k]
   def str detail=fx["bypass"] ? "Bypassed" : effects.categories[group]+"  ·  "+to_str(int(float(fx["mix"])*100.0+0.5))+"% wet"
   def rect=gui._layout_rect(0.0,h)
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2])
   def hit=gui.button_at("slot"+to_str(i),"",rect,design.track_style(lane,selected),false,selected,false,name+" · "+detail)
   if gui._current_clip_intersects(rect) {
      def ink=fx["bypass"] ? gui.theme_color("text_dim") : design.track_color(group%6)
      def tall=h>=45.0*z
      for j in range(3) {
         gui.paint_rect(x+6.0*z,y+h*0.5+(j-1)*4.0*z,5.0*z,1.5*z,ink)
      }
      def f64 left=x+13.0*z,room=max(1.0,w-19.0*z)
      gui.paint_centered_text([left,y,room,tall ? h*0.54 : h],(fx["bypass"] && !tall ? "Off · " : "")+name,gui.theme_color("text"))
      if tall { gui.paint_centered_text([left,y+h*0.44,room,h*0.44],detail,gui.theme_color("text_dim"),true) }
      if !fx["bypass"] { gui.paint_rect(x+3.0*z,y+h-4.0*z,(w-6.0*z)*float(fx["mix"]),2.0*z,ink) }
   }
   if drops.slot(s,lane,strip,i,name) { return 2 }
   gui.tooltip(effects.description(k)+" · Drag to reorder · Ctrl+drag to copy")
   hit && !drops.active() ? 1 : 0
}

fn draw(dict s,f64 z,bool embedded=false) {
   def lane=int(s["track"])
   def width=gui.remaining_w()
   def wide=width>=620.0*z
   def h=max(gui._item_h(),25.0*z)
   if embedded && wide { gui.layout_row([0.0,256.0*z,88.0*z,76.0*z],5.0*z) }
   elif embedded { gui.layout_row([0.0,68.0*z,68.0*z],4.0*z) }
   elif wide { gui.layout_row([0.0,256.0*z,88.0*z,76.0*z,62.0*z],5.0*z) }
   else { gui.layout_row([0.0,68.0*z,68.0*z,56.0*z],4.0*z) }
   mut names=[]
   for i in range(s["doc"]["tracks"].len) { names=names.append(to_str(i+1)+"   "+s["doc"]["tracks"][i]["name"]) }
   def next=gui.combo_box("track","",names,lane)
   if next!=lane { s["device_track"]=next }
   def previous=int(s.get("front_scope",0))
   mut int scope_id=previous
   if wide { scope_id=gui.tab_strip("scope",["Track","Voice","Send"],previous,0.0,h) drops.scopes(s,lane) }
   def graph=gui.button("graph","Graph",0.0,h)
   gui.tooltip("Open this strip and processor in the instrument graph")
   def strip=chains.scope_strip(scope_id)
   def slots=modular.chain(s,lane,strip)
   mut int pick=min(slots.len-1,max(0,int(s.get("device_slot",0))))
   def changed=_menu(s,lane,strip,slots,pick,z)
   if !embedded {
      if gui.button("close","Hide",0.0,h) { s["devices"]=false }
      gui.tooltip("Hide devices · Ctrl J")
   }
   gui.finish_layout_row()
   if !wide { scope_id=gui.tab_strip("scope",["Track","Voice","Send"],previous,0.0,h) drops.scopes(s,lane) }
   if scope_id!=previous {
      s["front_scope"]=scope_id s["device_slot"]=0 s["device_add"]=false
      return
   }
   if graph { s["device_graph"]=true s["synth_strip"]=strip s["synth_node"]=pick>=0 ? "slot"+to_str(pick) : "" }
   if changed { return }
   if slots.len==rack.slots { s["device_add"]=false }
   def adding=s.get("device_add",false)
   if slots.len==0 {
      gui.layout_row([0.0,0.0],4.0*z)
      if gui.segment("starters","Starter chains",!adding,0.0,h,true) { s["device_add"]=false }
      if gui.segment("add","Add effect",adding,0.0,h,true) { s["device_add"]=true }
      gui.finish_layout_row()
      if drops.device_target(s,lane,strip) { return }
      if !s.get("device_add",false) { _=_starters(s,lane,strip,z,true) return }
   } else {
      def cols=wide ? 4 : 2
      def f64 tile=adding ? h : (wide ? 60.0 : (gui.remaining_h()>=285.0*z ? 54.0 : 38.0))*z
      for i in range(slots.len) {
         if i%cols==0 { gui.layout_row(wide ? [0.0,0.0,0.0,0.0] : [0.0,0.0],4.0*z) }
         def result=_card(s,lane,strip,i,slots[i],!adding && i==pick,tile,z)
         if result==2 { gui.finish_layout_row() return }
         if result==1 { pick=i s["device_add"]=false }
      }
      if slots.len<rack.slots {
         if slots.len%cols==0 { gui.layout_row([0.0,0.0],4.0*z) }
         if gui.segment("add","+ Effect",adding,0.0,tile,true) { s["device_add"]=true }
         if drops.device_target(s,lane,strip) { gui.finish_layout_row() return }
         gui.tooltip("Search or drag an effect here to append it")
      }
      gui.finish_layout_row()
      s["device_slot"]=pick
   }
   if s.get("device_add",false) {
      def query=_search(s,"deviceQuery",z)
      def items=_choices(s,strip,query)
      gui.begin_scroll_area("matches",0.0,max(34.0*z,gui.remaining_h()))
      _results(s,lane,strip,items,z)
      gui.end_scroll_area()
      return
   }
   if pick<0 { return }
   def fx=slots[pick]
   def k=int(fx["kind"])
   if wide { gui.layout_row([0.0,110.0*z],4.0*z) }
   gui.text_cell(effects.description(k))
   session.update(s,fx,"bypass",gui.checkbox("bypass","Bypass",fx["bypass"]))
   gui.finish_layout_row()
   gui.push_id("slot"+to_str(pick))
   gui.begin_disabled(fx["bypass"])
   def inline_controls=wide && k!=22 && k!=23 && k!=53 && k!=54
   if inline_controls {
      def count=1+(effects.amount_label(k)!="" ? 1 : 0)+(effects.rate_label(k)!="" ? 1 : 0)
      if count>1 { gui.layout_row(count==3 ? [0.0,0.0,0.0] : [0.0,0.0],12.0*z) }
   }
   effects.edit_parameters(s,"",fx)
   gui.finish_layout_row()
   gui.end_disabled()
   gui.pop_id()
}
