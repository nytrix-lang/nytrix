;; Keep search and the destination visible while scrolling the catalog.
module core.os.render.viewer.apps.daw.browser(draw)
use core
use core.math (max)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.effects as effects
use core.os.render.viewer.apps.daw.chains as chains
use core.os.render.viewer.apps.daw.modular as modular
use core.os.render.viewer.apps.daw.drops as drops
use core.os.render.viewer.apps.daw.design as design
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.rack as rack

fn _item(str id,str label,str tip,f64 z,int lane,bool selected=false) bool {
   ;; Preserve the whole row as the keyboard and drag target.
   def list row=gui._layout_rect(gui.remaining_w(),23.0*z)
   def bool hit=gui.button_at(id,"",row,design.track_style(lane,selected,false),false,selected,false,label)
   def f64 x=float(row[0]),y=float(row[1]),h=float(row[3])
   gui.push_clip_rect(row)
   if selected { gui.paint_rect(x,y,3.0*z,h,design.track_color(lane)) }
   gui.paint_text(x+9.0*z,y+max(0.0,(h-gui.text_line_height())*0.5),label,gui.theme_color("text"))
   gui.pop_clip_rect()
   gui.tooltip(tip)
   hit && !drops.active()
}

fn _chain_name(int index) str {
   mut str flow=""
   for k in effects.recipe_kinds(index) {
      flow=flow+(flow=="" ? "" : " → ")+rack.kinds[int(k)]
   }
   flow
}

fn _reveal(dict s,int slot) {
   s["front_scope"]=0 s["device_slot"]=slot s["device_add"]=false
   if !s.get("devices",false) {
      s["detail_open"]=true s["detail_mode"]=1
      _=gui.reset_window_scroll("detail")
   }
}

fn _sounds(dict s,int lane,str name,str query,f64 z) int {
   def int current=int(s["doc"]["tracks"][lane]["patch"])
   mut int count=0
   for i in range(tl.patches.len) {
      def str label=to_str(tl.patches[i])
      if query!="" && !str.str_contains(str.lower(label),query) { continue }
      if _item("browsePatch"+to_str(i),label,"Drag to a track or click to use "+label+" on "+name,z,lane,i==current) {
         if session.set_patch(s,lane,i) { s["message"]=name+" now plays "+label }
      }
      _=gui.drag_source("daw_patch",{"patch":i},label)
      count+=1
   }
   count
}

fn _processors(dict s,int lane,str name,str query,f64 z) int {
   ;; Category, parameter and description searches match the Devices picker.
   def cache=s.get("browser_fx_cache",{})
   mut list items=cache.get("items",[])
   if cache.get("query",nil)!=query {
      items=[]
      for k in range(rack.kinds.len) { if effects.matches(k,query) { items=items.append(k) } }
      s["browser_fx_cache"]={"query":query,"items":items}
   }
   for k in items {
      def label=rack.kinds[k]
      if _item("browseFx"+to_str(k),label,effects.description(k)+" · Drag to a slot or click to add to "+name,z,lane) {
         if modular.add_slot(s,lane,0,k) { _reveal(s,chains.chain(s,lane,0).len-1) }
         else { gui.toast("Track full · Remove an effect or drag to another track",false) }
      }
      _=gui.drag_source("daw_device",{"kind":k,"strip":0},label)
   }
   items.len
}

fn _presets(dict s,int lane,str name,str query,f64 z) int {
   mut int count=0
   for bank in range(effects.banks.len) {
      mut bool header=false
      for i in range(effects.recipes.len) {
         def preset=effects.recipes[i]
         if int(preset.get(2,0))!=bank { continue }
         def label=to_str(preset[0])
         def flow=_chain_name(i)
         if query!="" && !str.str_contains(str.lower(label+" "+effects.banks[bank]+" "+flow),query) { continue }
         if !header { gui.text_colored(to_str(effects.banks[bank]),"accent") header=true }
         if _item("browseChain"+to_str(i),label,flow+" · Drag to an empty track or click to load on "+name,z,lane) {
            if chains.chain(s,lane,0).len>0 { gui.toast("Choose an empty strip or drag a single effect",false) }
            elif chains.set_chain(s,lane,0,effects.recipe(i,false)) { _reveal(s,0) }
         }
         _=gui.drag_source("daw_device",{"recipe":i,"strip":0},label)
         count+=1
      }
   }
   count
}

fn draw(dict s,f64 scale) {
   def f64 z=max(0.5,scale)
   def int lane=int(s["track"])
   def str name=to_str(s["doc"]["tracks"][lane]["name"])
   def int old=int(s.get("browser_page",0))
   def int page=gui.tab_strip("browserPage",["Sounds","Effects","Chains"],old,0.0,26.0*z)
   s["browser_page"]=page
   def previous=to_str(s.get("browser_query",""))
   if previous!="" { gui.layout_row([0.0,48.0*z],3.0*z) }
   mut str query=gui.input_text("browserQuery","",previous,"Search")
   if previous!="" && gui.button("clear","Clear") { query="" }
   gui.finish_layout_row()
   s["browser_query"]=query
   def str filter=str.lower(str.strip(query))
   def str target="Track "+to_str(lane+1)+" · "+name
   gui.text_colored(target,design.track_color(lane))
   def f64 height=max(32.0*z,gui.remaining_h())
   if page!=old || previous!=query { _=gui.scroll_area_ensure_visible("catalog",0.0,1.0,height) }
   gui.begin_scroll_area("catalog",0.0,height)
   mut int count=0
   if page==0 { count=_sounds(s,lane,name,filter,z) }
   elif page==1 { count=_processors(s,lane,name,filter,z) }
   else { count=_presets(s,lane,name,filter,z) }
   if count==0 { gui.text_colored("No matches","text_dim") }
   gui.end_scroll_area()
}
