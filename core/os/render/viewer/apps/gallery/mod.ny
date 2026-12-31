;; The widget gallery is a real toolkit client. Its state and responsive
;; dock presets are separate from the window and capture loop.
module core.os.render.viewer.apps.gallery(create, default_zoom, preferred_theme, configure_fonts, release_fonts, key_event, frame, event, route_event, layout_snapshot, draw, capture_pages, select_capture_page, capture_ready)
use core
use core.common as common
use core.math (min,max,clamp)
use core.str as str
use core.os.render.viewer.interface.toolkit.theme as appearance
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.theme.menu as theme_menu
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.apps.gallery.shell as shell
use core.os.render.viewer.apps.gallery.registry as registry
use core.os.render.viewer.apps.gallery.controls as gallery_controls
use core.os.render.viewer.base.host.runtime as runtime
use core.os.render.window.consts as key
use core.os.render.window

def font_paths=["etc/assets/fonts/jetbrains.ttf","etc/assets/fonts/maplemono.ttf","etc/assets/fonts/monocraft.ttf"]
def panel_options={"closable":false,"collapsible":false,"scrollable":true}
def tile_options={"pinned":true,"movable":false,"resizable":false,"closable":false,"collapsible":false,"scrollable":true}
def toolbar_options={"pinned":true,"titlebar":false,"movable":false,"resizable":false,"closable":false,"collapsible":false,"scrollable":false}
def asset_names=["sponza.glb","helmet.glb","sky_4k.exr","noise.png","ui.ttf","bricks_n.png"]
def asset_sizes=[48211,3770,21504,256,148,4096]
def asset_kinds=["scene","scene","environment","texture","font","texture"]
def slot_names=["Albedo","Normal","Roughness"]

fn default_zoom() f64 {
   def local=common.env_trim("NY_WIDGETS_SCALE")
   def shared=common.env_trim("NY_UI_SCALE")
   def zoom=local.len>0 ? float(str.atof(local)) : shared.len>0 ? float(str.atof(shared)) : 0.85
   zoom>=0.5 ? min(3.0,zoom) : 0.85
}

fn preferred_theme() str {
   def local=common.env_trim("NY_WIDGETS_THEME")
   appearance.index(local)>=0 ? local : appearance.preferred()
}

fn create(bool tiled=false,int initial_tab=0,str panel_state="",str layout_mode="browse",str picker_mode="triangle",str mode="classic",str initial_example="") dict {
   {"tiled":tiled,"tab":max(0,min(3,initial_tab)),"panel_demo":panel_state,
      "check_a":true,"check_b":false,"toggle_a":true,"radio":1,"combo":2,
      "slider":0.35,"count":12,"gain":0.5,"ratio":42,"name":"cube.glb","bad_name":"no such file",
      "picked":[0.71,0.63,1.0,1.0],"log_line":"Ready","selected_row":1,"tree_sel":"mesh",
      "slot_map":["","",""],"clicks":0,"zoom":default_zoom(),"font_scale":0.0,"fonts":[],
      "layout_ready":false,"auto_layout":true,"theme_path":"","show_theme_editor":false,
      "layout_mode":layout_mode=="split" ? "split" : "browse",
      "picker_mode":picker_mode=="square" ? "square" : "triangle",
      "mode":mode=="showcase" ? "showcase" : "classic","active_mode":"","next_mode":"",
      "initial_example":initial_example,"collection":"widgets","next_collection":"","showcase":{},"classic_open":{},"classic_layout":""}
}

fn configure_fonts(dict st,f64 scale) int {
   def previous=st.get("fonts",[])
   if float(st.get("font_scale",0.0))!=scale {
      mut candidates=clone(font_paths)
      for path in assets.MONO_FONT_CANDIDATES { candidates=candidates.append(path) }
      def pair=runtime.studio_fonts(candidates,scale)
      if pair.len==2 {
         def title=runtime.font_from_candidates(int(18.0*scale+0.5),candidates)
         def roles=pair.append(title>0 ? title : int(pair[0]))
         st["fonts"]=roles
         st["font_scale"]=scale
         gui.set_scale(scale)
         gui.set_fonts(int(pair[0]),int(roles[2]),int(pair[1]))
         _=runtime.retire_fonts(previous,roles)
      } elif previous.len==0 {
         gui.set_scale(scale)
         gui.set_fonts(0,0,0)
      }
   }
   int(st.get("fonts",[]).get(0,0))
}

fn release_fonts(dict st) int {
   def dict showcase=st.get("showcase",{})
   _release_retired(showcase)
   def dict examples=showcase.get("examples",{})
   for id in examples.keys() {
      registry.release(to_str(id),examples[id])
   }
   gui.set_fonts(0,0,0)
   def retired=runtime.retire_fonts(st.get("fonts",[]),[])
   st["fonts"]=[]
   st["font_scale"]=0.0
   retired
}

fn _say(dict st,str message) {
   st["log_line"]=message
   print("WIDGETS_EVENT "+message)
}

fn _light() bool { appearance.light_canvas(gui.theme_color("bg_canvas")) }

fn _toggle_theme() { _=gui.set_theme(_light() ? appearance.default_name() : "light") }

fn key_event(dict st,int code) bool {
   if code==key.KEY_F2 { _toggle_theme() return true }
   if code==key.KEY_F3 || code==key.KEY_F4 {
      st["zoom"]=clamp(float(st.get("zoom",0.85))+(code==key.KEY_F3 ? -0.25 : 0.25),0.5,3.0)
      return true
   }
   false
}

fn _release_retired(dict showcase) {
   if showcase.len==0 { return }
   def list retired=shell.take_retired(showcase)
   for raw in retired {
      def list item=raw
      def dict model=item[1]
      registry.release(to_str(item[0]),model)
   }
}

fn frame(dict st,f64 dt=-1.0) {
   "Sample the previously displayed example before input preparation and gui.begin_frame()."
   def dict model=st.get("showcase",{})
   _release_retired(model)
   if st.get("active_mode")!="showcase" { return }
   def str selected=to_str(model.get("selected",""))
   def dict examples=model.get("examples",{})
   if selected=="texture" || selected=="everything" {
      if !examples.contains(selected) { examples[selected]={} }
      registry.prepare(selected,examples[selected])
   }
   def id=shell.visible_example(model)
   if id=="input" || id=="metrics" { registry.frame(id,model["examples"][id],dt) }
}

fn route_event(dict st,int typ,dict data) bool {
   if st.get("active_mode")!="showcase" || st.get("mode")!="showcase" { return false }
   def dict model=st.get("showcase",{})
   def str id=shell.visible_example(model)
   if id=="" || id!=model.get("selected","") { return false }
   def dict examples=model.get("examples",{})
   if !examples.contains(id) { return false }
   registry.route_event(id,examples[id],typ,data)
}

fn event(dict st,int typ,dict data) {
   "Observe already delivered events only while a diagnostics example is displayed."
   if st.get("active_mode")!="showcase" { return }
   def model=st.get("showcase",{})
   def id=shell.visible_example(model)
   if id=="input" || id=="metrics" { registry.event(id,model["examples"][id],typ,data) }
}

fn _group(str id,str caption,bool initial=true) bool {
   gui.collapsing_header(id,caption,initial)
}

fn _file_menu(dict st,any win) {
   if gui.menu_item("new","New Scene","Ctrl+N") { _say(st,"file.new") }
   if gui.menu_item("open","Open...","Ctrl+O") { _say(st,"file.open") }
   if gui.begin_menu("recent","Open Recent") {
      if gui.menu_item("r0","sponza.glb") { _say(st,"recent.sponza") }
      if gui.menu_item("r1","helmet.glb") { _say(st,"recent.helmet") }
      gui.end_menu()
   }
   gui.menu_separator()
   _=gui.menu_item("save","Save","Ctrl+S",false,false)
   if gui.menu_item("quit","Quit","Ctrl+Q") { window.set_should_close(win,true) }
}

fn _reset_layout(dict st) {
   st["reset_layout"]=true
   _say(st,"layout.reset")
}

fn _layout_mode(dict st,str mode) {
   if st.get("layout_mode")!=mode || !st.get("auto_layout",false) {
      st["layout_mode"]=mode
      st["reset_layout"]=true
      _say(st,"layout."+mode)
   }
}

fn _request_mode(dict st,str mode) {
   if st.get("mode")!=mode {
      st["next_mode"]=mode
      _say(st,"gallery."+mode)
   }
}

fn _select_collection(dict st,str collection,str example="") bool {
   def bool internal=collection=="tools"
   def str scope=internal ? "tools" : "widgets"
   def list entries=internal ? registry.tools() : registry.entries()
   def dict model=st.get("showcase",{})
   def str previous=to_str(st.get("collection","widgets"))
   mut str target=example
   if target=="" {
      if model.len>0 && previous==scope { target=to_str(model.get("selected","")) }
      else { target=to_str(st.get(scope+"_selection",internal ? "midi" : "everything")) }
   }
   if model.len==0 {
      st["showcase"]=shell.create(entries,target)
      st["catalog"]=entries
      st["collection"]=scope
      st["showcase"]["collection"]=scope
      return true
   }
   if previous!=scope {
      st[previous+"_selection"]=to_str(model.get("selected",""))
      ;; Close transient controls on the previous surface and suppress its
      ;; frame/event hooks until the new selection has actually been drawn.
      registry.close_dialogs()
      gui.close_all_popups()
      gui.clear_focus(true)
      model["query"]=""
      model["visible_example"]=""
      model["reveal"]=true
      model["collection"]=scope
      model["nav_query_cache"]=nil
      st["catalog"]=entries
      st["collection"]=scope
      _=gui.reset_window_scroll("showcase_detail")
   }
   shell.select(model,entries,target)
}

fn _request_collection(dict st,str collection) {
   st["next_collection"]=collection
   _request_mode(st,"showcase")
}

fn layout_snapshot(dict st) str {
   "Retain the classic dock layout when the showcase is active."
   if st.get("active_mode")=="showcase" { return to_str(st.get("classic_layout","")) }
   gui.dock_layout_save("main")
}

fn _activate_mode(dict st,str mode) {
   if st.get("active_mode")==mode { return }
   gui.close_all_popups()
   def previous=to_str(st.get("active_mode",""))
   if mode=="showcase" {
      def open={}
      if previous=="classic" || st.get("layout_ready",false) || st.get("tile_ready",false) {
         st["classic_layout"]=gui.dock_layout_save("main")
         for id in ["controls","scene","assets","notes"] { open[id]=gui.window_visible(id) }
      }
      st["classic_open"]=open
      for id in ["controls","scene","assets","notes"] { gui.show_window(id,false) }
   } elif previous=="showcase" {
      registry.close_dialogs()
      shell.hide(st["showcase"])
      def open=st.get("classic_open",{})
      for id in ["controls","scene","assets","notes"] { gui.show_window(id,bool(open.get(id,true))) }
   }
   st["mode"]=mode
   st["active_mode"]=mode
}

fn _capture_variants() list {
   ;; Each entry describes a reachable state of the existing gallery. Keep
   ;; the original page IDs stable and append these independently selectable
   ;; variants rather than introducing screenshot-specific demo widgets.
   [
      {"id":"classic-basics-expanded","page":"classic-basics","actions":["transform#header","fields#header"]},
      {"id":"classic-numbers-expanded","page":"classic-numbers","actions":["drags#header"]},
      {"id":"classic-state-expanded","page":"classic-state","actions":["validation#header","messages#header"]},
      {"id":"classic-color-square","page":"classic-color","actions":["picker_live.mode#tab1","color_swatch#header"]},
      {"id":"classic-scene","page":"classic-basics","focus":"scene","actions":["lights#tree","slots#header"]},
      {"id":"classic-assets","page":"classic-basics","focus":"assets","actions":["session#header"]},
      {"id":"classic-assets-empty","page":"classic-basics","focus":"assets","actions":["st1"]},
      {"id":"classic-assets-loading","page":"classic-basics","focus":"assets","actions":["st2"]},
      {"id":"classic-assets-error","page":"classic-basics","focus":"assets","actions":["st3"]},
      {"id":"classic-notes","page":"classic-basics","focus":"notes"},
      {"id":"classic-split","page":"classic-basics","layout":"split","actions":["slots#header"]},
      {"id":"classic-more","page":"classic-basics","actions":["more"]},
      {"id":"classic-swatch-popup","page":"classic-numbers","actions":["col#color"]},
      {"id":"colors-square","page":"colors","actions":["picker_live.mode#tab1"]},
      {"id":"input-accessibility","page":"input","actions":["diag_tabs#tab1"]},
      {"id":"input-events","page":"input","actions":["diag_target_button","diag_tabs#tab2"]},
      {"id":"overlays-actions","page":"overlays","actions":["demo_popup"]},
      {"id":"overlays-nested","page":"overlays","actions":["demo_popup","demo_nested#menu","demo_nested_quality#menu"]},
      {"id":"overlays-context","page":"overlays","actions":[{"target":"demo_context_target","action":"focus"},{"key":key.KEY_MENU}]},
      {"id":"dialogs-message","page":"dialogs","actions":["demo_message"]},
      {"id":"dialogs-text","page":"dialogs","actions":["demo_text_dialog"]},
      {"id":"dialogs-file","page":"dialogs","actions":["demo_file_dialog"]},
      {"id":"elm-add","page":"elm","actions":[{"target":"elm_step","action":"set_value","value":3},"elm_plus"]},
      {"id":"style-light","page":"style","actions":["style_light"]},
      {"id":"style-disabled","page":"style","actions":["style_disabled"]},
      {"id":"lists-empty","page":"lists","actions":[{"target":"demo_filter","action":"set_value","value":"No such asset"}]},
      {"id":"icons-empty","page":"icons","actions":[{"target":"icons_query","action":"set_value","value":"No such icon"}]},
      {"id":"drawing-unclipped","page":"drawing","actions":["clip"]},
      {"id":"hotbox-pie","page":"hotbox","actions":["hotbox.open"]},
      {"id":"hotbox-search","page":"hotbox","actions":["hotbox.search"]},
      {"id":"calendar-popup","page":"calendar","actions":["date/open"]},
      {"id":"plot-bars","page":"plot","actions":[{"target":"plotDemoKind","action":"focus"},{"key":key.KEY_DOWN}]},
      {"id":"plot-heatmap","page":"plot","actions":[{"target":"plotDemoKind","action":"focus"},{"key":key.KEY_DOWN},{"key":key.KEY_DOWN}]},
      {"id":"plot-log","page":"plot","actions":[{"target":"plotDemoKind","action":"focus"},{"key":key.KEY_DOWN},{"key":key.KEY_DOWN},{"key":key.KEY_DOWN}]},
      {"id":"gizmo-rotate","page":"gizmo","actions":["transform_mode#tab1"]},
      {"id":"gizmo-scale","page":"gizmo","actions":["transform_mode#tab2"]},
      {"id":"texture-pixels","page":"texture","actions":["actual"]},
      {"id":"midi-note","page":"midi","actions":["noteOn"]}
   ]
}

fn capture_pages(bool extended=true) list {
   "Top-level examples, classic controls tabs and distinct reachable gallery states."
   mut list pages=[]
   for row in registry.entries() { pages=pages.append(to_str(row.get("id",""))) }
   for id in ["classic-basics","classic-numbers","classic-state","classic-color"] { pages=pages.append(id) }
   if extended {
      for row in registry.tools() { pages=pages.append(to_str(row["id"])) }
      for variant in _capture_variants() { pages=pages.append(variant["id"]) }
   }
   pages
}

fn _capture_spec(str id) dict {
   if id=="advanced" { return {"id":id,"page":"everything"} }
   for variant in _capture_variants() { if variant["id"]==id { return variant } }
   for row in registry.entries() { if row["id"]==id { return {"id":id,"page":id} } }
   for row in registry.tools() { if row["id"]==id { return {"id":id,"page":id} } }
   if id=="classic-color" { return {"id":id,"page":id,"actions":["picker_live.mode#tab0"]} }
   if ["classic-basics","classic-numbers","classic-state","classic-color"].contains(id) { return {"id":id,"page":id} }
   dict(0)
}

fn _capture_classic(dict st,dict route,int tab) {
   st["mode"]="classic"
   st["tab"]=tab
   st["panel_demo"]=""
   st["layout_mode"]=route.get("layout","browse")
   st["picker_mode"]="triangle"
   st["reset_layout"]=true
   st["capture_focus"]=route.get("focus","controls")
   ;; Restore the normal disclosure defaults on every selection, including
   ;; when a caller requests a baseline page after an expanded variant.
   for id in ["actions","choices","sliders","feedback","disabled","picker"] {
      gui._state_set_bool("controls::"+id+"#header",true)
   }
   for id in ["transform","fields","drags","validation","messages","color_swatch"] {
      gui._state_set_bool("controls::"+id+"#header",false)
   }
   for id in ["scene::hierarchy#header","scene::root#tree","scene::mesh#tree","assets::catalog#header","assets::details#header"] {
      gui._state_set_bool(id,true)
   }
   for id in ["scene::lights#tree","scene::slots#header","assets::session#header"] {
      gui._state_set_bool(id,false)
   }
   for id in ["controls","scene","assets","notes"] { _=gui.reset_window_scroll(id) }
}

fn select_capture_page(dict st,str id) bool {
   ;; Use the real gallery selection and mode-switch paths. A fresh
   ;; screenshot run does not mutate saved user layouts or preferences.
   def route=_capture_spec(id)
   if route.len==0 { return false }
   def page=to_str(route.get("page"))
   gui.close_all_popups()
   registry.close_dialogs()
   gui.clear_focus(true)
   st["capture_id"]=id
   st["capture_actions"]=route.get("actions",[])
   st["capture_action_index"]=0
   st["capture_wait"]=0
   st["capture_attempts"]=0
   st["capture_focus"]=""
   st["next_mode"]=""
   st["next_collection"]=""
   def tabs=["classic-basics","classic-numbers","classic-state","classic-color"]
   for i in range(tabs.len) {
      if page==tabs[i] {
         _capture_classic(st,route,i)
         return true
      }
   }
   if !_select_collection(st,registry.is_tool(page) ? "tools" : "widgets",page) { return false }
   def model=st["showcase"]
   ;; Match the shell's Reset behavior. A fresh generation of this
   ;; example restores its own model and local widget state.
   shell.retire_example(model,page)
   def revisions=model["revisions"]
   revisions[page]=int(revisions.get(page,0))+1
   _=gui.reset_window_scroll("showcase_detail")
   st["mode"]="showcase"
   true
}

fn _capture_node(list nodes,str suffix) dict {
   for node in nodes {
      def id=to_str(node.get("id",""))
      if str.endswith(id,"::"+suffix) || str.endswith(id,"/"+suffix) { return node }
   }
   dict(0)
}

fn capture_ready(dict st) bool {
   "After each completed GUI draw, queue the next real widget action, if any. Return true only once the resulting frame has settled."
   def actions=st.get("capture_actions",[])
   def index=int(st.get("capture_action_index",0))
   if index>=actions.len {
      if int(st.get("capture_wait",0))>0 {
         st["capture_wait"]=int(st.get("capture_wait"))-1
         return false
      }
      return true
   }
   def step=actions[index]
   if is_dict(step) && step.contains("key") {
      _=gui.feed_event(key.EVENT_KEY_PRESSED,{"key":int(step["key"]),"mod":0})
      st["capture_action_index"]=index+1
      st["capture_attempts"]=0
      st["capture_wait"]=1
      return false
   }
   def suffix=is_dict(step) ? to_str(step.get("target")) : to_str(step)
   def action=is_dict(step) ? to_str(step.get("action","activate")) : "activate"
   def value=is_dict(step) ? step.get("value",nil) : nil
   def tree=gui.accessibility_tree()
   mut node=_capture_node(tree.get("orphans",[]),suffix)
   if node.len==0 {
      for root in tree.get("children",[]) {
         node=_capture_node(root.get("children",[]),suffix)
         if node.len>0 { break }
      }
   }
   if node.len>0 && gui.accessibility_action(node["id"],action,value) {
      st["capture_action_index"]=index+1
      st["capture_attempts"]=0
      st["capture_wait"]=1
   } else {
      st["capture_attempts"]=int(st.get("capture_attempts",0))+1
      if int(st["capture_attempts"])>=12 { panic("Cannot reach capture action "+suffix+" for "+to_str(st.get("capture_id"))) }
   }
   false
}

fn _icon(str name) any { icons.icon_sprite(name,icons.sprite_pixels(18.0,gui.scale())) }

fn _action_button(str id,str label,str icon) bool {
   ;; Keep the real text button demo and its original accessible identity.
   ;; The overflow action additionally demonstrates a labelled SVG icon button.
   def sprite=_icon(icon)
   def h=max(gui._item_h(),26.0*gui.scale())
   if gui._tex_ref_id(sprite)<0 { return gui.button(id,label,0.0,h) }
   gui.icon_button(id,sprite,label,0.0,h,false,nil,label)
}

fn _view_menu(dict st) {
   if gui.menu_item("showcase","Widget collection","",st.get("mode")=="showcase" && st.get("collection")!="tools",true,nil,_icon("layout_list")) { _request_collection(st,"widgets") }
   if gui.menu_item("internal_tools","Internal tools","",st.get("mode")=="showcase" && st.get("collection")=="tools",true,nil,_icon("sliders")) { _request_collection(st,"tools") }
   if gui.menu_item("classic","Classic gallery","",st.get("mode")=="classic",true,nil,_icon("layout_grid")) { _request_mode(st,"classic") }
   gui.menu_separator()
   if gui.menu_item("light","Light Theme","F2",_light()) { _toggle_theme() }
   if gui.menu_item("grid","Show Grid","",st.get("check_a",true)) { st["check_a"]=!st.get("check_a") }
   gui.menu_separator()
   if gui.menu_item("zoom_out","Smaller UI","F3") { _=key_event(st,key.KEY_F3) }
   if gui.menu_item("zoom_in","Larger UI","F4") { _=key_event(st,key.KEY_F4) }
   if gui.menu_item("zoom_reset","Reset UI scale") { st["zoom"]=default_zoom() }
   if st.get("mode")=="classic" && !st.get("tiled",false) {
      gui.menu_separator()
      if gui.menu_item("browse_layout","Browse layout","",st.get("layout_mode")=="browse",true,nil,_icon("layout_list")) { _layout_mode(st,"browse") }
      if gui.menu_item("split_layout","Split panels","",st.get("layout_mode")=="split",true,nil,_icon("split_view")) { _layout_mode(st,"split") }
      gui.menu_separator()
      if gui.menu_item("controls","Controls") { gui.show_window("controls",true) _=gui.focus_window("controls") }
      if gui.menu_item("scene","Scene") { gui.show_window("scene",true) _=gui.focus_window("scene") }
      if gui.menu_item("assets","Assets") { gui.show_window("assets",true) _=gui.focus_window("assets") }
      if gui.menu_item("notes","Notes") { gui.show_window("notes",true) _=gui.focus_window("notes") }
      if gui.menu_item("float_notes","Float notes", "",false,gui.window_docked("notes")) {
         _=gui.undock_window("notes")
         gui.show_window("notes",true)
         _=gui.focus_window("notes")
         st["auto_layout"]=false
      }
      if gui.menu_item("reset_layout","Reset layout") { _reset_layout(st) }
   }
}

fn _theme_menu(dict st) {
   def chosen=theme_menu.choose()
   if chosen!="" && gui.set_theme(chosen) {
      if appearance.remember(chosen) { _say(st,"theme.saved."+chosen) }
      else { _say(st,"theme.save_failed") }
   }
   gui.menu_separator()
   if gui.menu_item("reset_theme","Reset theme") {
      def name=appearance.default_name()
      if gui.set_theme(name) {
         if appearance.remember(name) { _say(st,"theme.reset") }
         else { _say(st,"theme.save_failed") }
      }
   }
   if gui.menu_item("theme_editor","Theme Editor...") {
      st["show_theme_editor"]=true
      gui.show_window("theme-editor",true)
   }
}

fn _help_menu(dict st) {
   if gui.menu_item("about","About") { gui.open_popup("about") }
}

fn _menus(dict st,any win) {
   if gui.begin_menu("file","File") { _file_menu(st,win) gui.end_menu() }
   if gui.begin_menu("view","View") { _view_menu(st) gui.end_menu() }
   if gui.begin_menu("theme","Theme") { _theme_menu(st) gui.end_menu() }
   if gui.begin_menu("help","Help") { _help_menu(st) gui.end_menu() }
}

fn _bar_height() f64 { max(34.0*gui.scale(),gui._small_item_h()+2.0*gui._pad()+4.0*gui.scale()) }

fn _toolbar(dict st,any win,f64 sw,bool tile_tabs=false) {
   def z=gui.scale()
   if gui.begin_window("gallery","",0.0,0.0,sw,_bar_height()+(tile_tabs ? 26.0*z : 0.0),toolbar_options) {
      if gui.begin_menu_bar() {
         if gui.remaining_w()>=245.0*z { _menus(st,win) }
         elif gui.begin_menu("all","Menu",true,nil,"more","Gallery menu") { _menus(st,win) gui.end_menu() }
         gui.end_menu_bar()
      }
      ;; Context that does not consume any more of the content viewport.
      def rem_w=gui.remaining_w()
      if rem_w>=480.0*z {
         def rect=gui.last_item_rect()
         def caption=st.get("mode")=="showcase" ? (st.get("collection")=="tools" ? "Nytrix / Internal tools" : "Widgets / Showcase") : st.get("tiled") ? "Widgets / Tiles" : st.get("layout_mode")=="split" ? "Widgets / Split" : "Widgets / Browse"
         def font_id=gui._font_small_id()
         if st.get("toolbar_cap_text",nil)!=caption || st.get("toolbar_cap_font",nil)!=font_id || float(st.get("toolbar_cap_scale",-1.0))!=z {
            st["toolbar_cap_text"]=caption
            st["toolbar_cap_font"]=font_id
            st["toolbar_cap_scale"]=z
            st["toolbar_cap_w"]=gui._text_fit_width(font_id,caption)
         }
         def room=rem_w-228.0*z
         def tw=min(room,max(210.0*z,float(st["toolbar_cap_w"])+24.0*z))
         def x=float(rect[0])+float(rect[2])-tw-4.0*z
         gui._draw_text_ui_small_clipped(caption,x,gui._text_center_y_for(font_id,float(rect[1]),float(rect[3])),
            gui.theme_color_u32("text_dim"),max(1.0,tw),[x,float(rect[1]),tw,float(rect[3])])
      }
      if gui.begin_popup("about",min(280.0*z,sw)) {
         gui.text("Nytrix toolkit gallery")
         gui.text_colored("Interactive widget and docking examples.","text_dim")
         gui.text_colored("Escape or click outside to dismiss.","text_dim")
         gui.end_popup()
      }
      if tile_tabs {
         st["tile_panel"]=gui.tab_strip("panels",["Controls","Scene","Assets"],int(st.get("tile_panel",0)),0.0,24.0*z,
            {"icons":["sliders","split_view","layout_grid"],"compact":gui.remaining_w()<310.0*z})
      }
   }
   gui.end_window()
}

fn _basics(dict st) {
   def z=gui.scale()
   if _group("actions","Actions") {
      gui.indent(6.0*z)
      def room=gui.remaining_w()
      if room>=280.0*z { gui.layout_row([82.0*z,82.0*z,106.0*z],3.0*z) }
      elif room>=245.0*z { gui.layout_row([0.0,0.0,0.0],3.0*z) }
      else { gui.layout_row([0.0,0.0],3.0*z) }
      if gui.button("run","Run") {
         st["clicks"]=int(st.get("clicks",0))+1
         _say(st,"button.run")
      }
      gui.tooltip("Runs the selected scene")
      if gui.button("stop","Stop") { _say(st,"button.stop") }
      if gui.begin_context_menu("stop_ctx") {
         if gui.menu_item("force","Force Stop") { _say(st,"ctx.force") }
         if gui.menu_item("restart","Restart") { _say(st,"ctx.restart") }
         gui.end_menu()
      }
      if _action_button("more","More...","more") {
         def r=gui.last_item_rect()
         gui.open_popup("more",float(r[0]),float(r[1])+float(r[3]))
      }
      if gui.begin_popup("more",220.0*z) {
         gui.text("Popup controls")
         st["gain"]=gui.slider_float("pg","Gain",float(st.get("gain")),0.0,1.0)
         if gui.button("close","Close") { gui.close_popup() }
         gui.end_popup()
      }
      gui.unindent()
   }
   if _group("choices","Choices") {
      gui.indent(6.0*z)
      gui.text_colored("Display","text_dim")
      def room=gui.remaining_w()
      if room>=420.0*z { gui.layout_row([122.0*z,130.0*z,148.0*z],8.0*z) }
      elif room>=260.0*z { gui.layout_row([0.0,0.0],4.0*z) }
      st["check_a"]=gui.checkbox("ca","Show grid",st.get("check_a"))
      st["check_b"]=gui.checkbox("cb","Wireframe",st.get("check_b"))
      ;; The toolkit's natural toggle width can round the label down at
      ;; fractional zoom. Reserve a compact labelled cell, not a full pane.
      if room<420.0*z { gui.layout_row([min(gui.remaining_w(),148.0*z)]) }
      st["toggle_a"]=gui.toggle("ta","Shadows",st.get("toggle_a"))
      if _group("transform","Transform",false) {
         gui.indent(6.0*z)
         if gui.remaining_w()>=290.0*z { gui.layout_row([0.0,0.0,0.0],3.0*z) }
         if gui.radio_button("r0","Translate",st.get("radio")==0) { st["radio"]=0 }
         if gui.radio_button("r1","Rotate",st.get("radio")==1) { st["radio"]=1 }
         if gui.radio_button("r2","Scale",st.get("radio")==2) { st["radio"]=2 }
         gui.unindent()
      }
      gui.unindent()
   }
   if _group("fields","Inputs",false) {
      gui.indent(6.0*z)
      st["combo"]=gui.combo_box("cmb","Tonemap",["Linear","Reinhard","ACES","AgX"],int(st.get("combo")))
      st["name"]=gui.input_text("name","Asset",st.get("name"),"file name")
      gui.unindent()
   }
}

fn _numbers(dict st) {
   def z=gui.scale()
   if _group("sliders","Sliders") {
      gui.indent(6.0*z)
      st["slider"]=gui.slider_float("sl","Exposure",float(st.get("slider")),0.0,1.0)
      st["count"]=gui.slider_int("si","Samples",int(st.get("count")),1,64)
      gui.unindent()
   }
   if _group("drags","Drag fields",false) {
      gui.indent(6.0*z)
      st["gain"]=gui.drag_float("dg","Gain",float(st.get("gain")),0.005,0.0,2.0,3)
      gui.tooltip("Drag to adjust; double-click to type an exact value")
      st["ratio"]=gui.drag_int("dr","Ratio",int(st.get("ratio")),0.25,0,100)
      gui.unindent()
   }
   if _group("feedback","Feedback & swatch") {
      gui.indent(6.0*z)
      gui.progress_bar("pb",float(st.get("slider")),"Bake")
      st["picked"]=gui.color_edit4("col","Tint",st.get("picked"))
      gui.unindent()
   }
}

fn _states(dict st) {
   def z=gui.scale()
   if _group("disabled","Disabled controls") {
      gui.indent(6.0*z)
      gui.begin_disabled(true)
      _=gui.button("dis_b","Disabled button")
      _=gui.checkbox("dis_c","Disabled choice",true)
      _=gui.slider_float("dis_s","Disabled slider",0.4,0.0,1.0)
      gui.end_disabled()
      gui.unindent()
   }
   if _group("validation","Validation",false) {
      gui.indent(6.0*z)
      st["bad_name"]=gui.input_text("bad","Texture",st.get("bad_name"),"")
      gui.item_status("error","File not found")
      gui.text_colored("File not found","danger")
      _=gui.button("warned","Rebuild lighting")
      gui.item_status("warn","Lighting is stale")
      gui.text_colored("Lighting is stale","warn")
      gui.unindent()
   }
   if _group("messages","Status messages",false) {
      gui.indent(6.0*z)
      gui.text_colored("3 assets loaded","ok")
      gui.text_colored("1 asset missing","danger")
      gui.text_colored("Shader cache is cold","warn")
      gui.unindent()
   }
}

fn _colors(dict st) { gallery_controls.draw_colors(st) }

fn _showcase_example(str id,dict model,any win) { registry.draw(id,model,win) }

fn _controls(dict st,list rect) {
   if gui.begin_window("controls","Controls",float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),
      st.get("tiled") ? tile_options : panel_options) {
      def z=gui.scale()
      def compact=gui.remaining_w()<270.0*z
      st["tab"]=gui.tab_strip("tabs",compact ? ["Basics","Value","State","Color"] : ["Basics","Numbers","State","Color"],int(st.get("tab")),0.0,26.0*z,
         {"icons":["layout_list","sliders","info","color_triangle"],"compact":gui.remaining_w()<370.0*z})
      if st.get("tab")==0 { _basics(st) }
      elif st.get("tab")==1 { _numbers(st) }
      elif st.get("tab")==2 { _states(st) }
      else { _colors(st) }
   }
   gui.end_window()
}

fn _tree_leaf(dict st,str id,str caption,str selected) {
   _=gui.tree_node(id,caption,false,true,st.get("tree_sel")==selected)
   ;; tree_node's leaf has no disclosure action. Use its actual native
   ;; row hit/focus to select it without adding a second competing target.
   def full=gui._wid(id)+"#tree"
   if gui._iw_clicked || gui._widget_key_activate(full) || gui._accessibility_take(full,"activate").get("found",false) {
      st["tree_sel"]=selected
   }
}

fn _scene(dict st,list rect) {
   if gui.begin_window("scene","Scene",float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),
      st.get("tiled") ? tile_options : panel_options) {
      if _group("hierarchy","Hierarchy") {
         if gui.tree_node("root","World",true) {
            _tree_leaf(st,"cam","Camera","cam")
            if gui.tree_node("mesh","Meshes",true,false,st.get("tree_sel")=="mesh") {
               for i in range(3) {
                  gui.push_id(i)
                  def part="mesh_"+to_str(i)
                  _tree_leaf(st,"m",part,part)
                  gui.drag_source("mesh",part,part)
                  gui.pop_id()
               }
               gui.tree_pop()
            }
            if gui.tree_node("lights","Lights",false,false,st.get("tree_sel")=="lights") {
               _tree_leaf(st,"sun","Sun","sun")
               gui.tree_pop()
            }
            gui.tree_pop()
         }
      }
      if _group("slots","Material slots",false) {
         gui.text_colored("Drag a mesh onto a slot.","text_dim")
         for i in range(slot_names.len) {
            gui.push_id("slot"+to_str(i))
            def label=to_str(slot_names[i])
            def value=to_str(st.get("slot_map")[i])
            _=gui.button("b",label+"  ·  "+(value.len>0 ? value : "Empty"),gui.remaining_w(),24.0*gui.scale())
            gui.tooltip(label+": "+(value.len>0 ? value : "Drop a mesh here"))
            def got=gui.drop_target("mesh")
            if is_str(got) {
               st["slot_map"]=st.get("slot_map").set(i,got)
               _say(st,"drop."+label+"="+to_str(got))
            }
            gui.pop_id()
         }
      }
   }
   gui.end_window()
}

fn _asset_order(int column,bool desc) list {
   mut order=[0,1,2,3,4,5]
   if column<0 { return order }
   for a in range(order.len) {
      mut best=a
      for b in range(a+1,order.len) {
         def i=int(order[b]),j=int(order[best])
         def less=column==1 ? int(asset_sizes[i])<int(asset_sizes[j]) :
         column==2 ? to_str(asset_kinds[i])<to_str(asset_kinds[j]) : to_str(asset_names[i])<to_str(asset_names[j])
         if desc ? !less : less { best=b }
      }
      if best!=a {
         def first=order[a],second=order[best]
         order=order.set(a,second).set(best,first)
      }
   }
   order
}

fn _asset_table(dict st) {
   if gui.begin_table("tbl",["Name","KB","Kind",""],[3.0,1.2,1.55,1.15]) {
      def order=_asset_order(gui.table_sort_column("tbl"),gui.table_sort_descending("tbl"))
      for raw in order {
         def idx=int(raw),name=to_str(asset_names[idx]),kind=to_str(asset_kinds[idx])
         gui.table_next_row(idx==int(st.get("selected_row")))
         if gui.table_row_clicked() { st["selected_row"]=idx }
         gui.table_next_column()
         if gui.selectable("asset"+to_str(idx),name,idx==int(st.get("selected_row")),0.0,gui._small_item_h()) {
            st["selected_row"]=idx
         }
         gui.tooltip(name)
         gui.table_text(to_str(asset_sizes[idx]),"text_dim")
         gui.table_text(kind,kind=="scene" ? "accent" : "text_dim")
         gui.tooltip(kind)
         gui.table_next_column()
         gui.push_id(idx)
         if gui.small_button("open","Open") { _say(st,"open."+name) }
         gui.tooltip("Open "+name)
         gui.pop_id()
      }
      gui.end_table()
   }
}

fn _asset_panel(dict st,list rect) {
   if gui.begin_window("assets","Assets",float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),
      st.get("tiled") ? tile_options : panel_options) {
      def z=gui.scale()
      if _group("catalog","Asset catalog") {
         def modes=["Ready","Empty","Loading","Error"]
         def values=["","empty","loading","error"]
         def wide=gui.remaining_w()>=248.0*z
         if wide { gui.layout_row([0.0,0.0,0.0,0.0],3.0*z) }
         for i in range(modes.len) {
            if !wide && i%2==0 { gui.layout_row([0.0,0.0],3.0*z) }
            if gui.segment("st"+to_str(i),modes[i],values[i]==st.get("panel_demo"),gui.remaining_w(),23.0*z) {
               st["panel_demo"]=values[i]
            }
         }
         def mode=to_str(st.get("panel_demo"))
         if mode=="empty" { gui.panel_state("empty","No assets match","Return to Ready to see all six.",84.0*z) }
         elif mode=="loading" { gui.panel_state("loading","Loading sponza.glb","48 MB, decoding textures",84.0*z) }
         elif mode=="error" { gui.panel_state("error","Could not load helmet.glb","File not found: models/helmet.glb",84.0*z) }
         else { _asset_table(st) }
      }
      if _group("details",st.get("panel_demo","")=="" ? "Selected asset" : "Last selected asset",true) {
         def idx=int(st.get("selected_row",1))
         gui.property_row("p0","Name",asset_names[idx])
         gui.property_row("p1","Kind",asset_kinds[idx])
         gui.property_row("p_size","Size",to_str(asset_sizes[idx])+" KB")
      }
      if _group("session","Session",false) {
         gui.property_row("p2","Run clicks",to_str(st.get("clicks",0)))
         gui.property_row("p3","Theme",gui.theme())
         gui.property_row("scale","UI scale",f"{gui.scale():.2f}")
         gui.text_colored(st.get("log_line","Ready"),"text_dim")
         gui.tooltip(st.get("log_line","Ready"))
      }
   }
   gui.end_window()
}

fn _notes(dict st,list rect) {
   if gui.begin_window("notes","Notes",float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),{"collapsible":false}) {
      gui.text("Docking")
      gui.text_colored(gui.window_docked("notes") ? "Drag the tab to undock." : "Drag the title to dock.","text_dim")
      gui.text_colored("Drag splitters to resize.","text_dim")
      if gui.button("reset","Reset layout") { _reset_layout(st) }
   }
   gui.end_window()
}

fn _band(f64 width,f64 scale) int { width>=1000.0*scale ? 2 : width>=610.0*scale ? 1 : 0 }

fn _tree_shape(any node) str {
   if !is_list(node) { return "" }
   if node.get(0)=="L" { return "L"+to_str(node.get(2)) }
   if node.get(0)=="S" {
      return "S"+to_str(node.get(1))+":"+to_str(node.get(2))+"("+_tree_shape(node.get(3))+","+_tree_shape(node.get(4))+")"
   }
   ""
}

fn _dock_shape() str { _tree_shape(gui._dock_space("main").get("tree",0)) }

fn _place_notes(f64 sw,f64 sh,f64 top) {
   def z=gui.scale()
   def nw=min(268.0*z,sw*0.25-8.0*z)
   def nh=min(134.0*z,max(90.0*z,(sh-top)*0.27))
   gui.apply_window_rect("notes",[sw*0.34+5.0*z,max(top,sh-nh-6.0*z),nw,nh])
}

fn _default_layout(dict st,int band,f64 sw,f64 sh,f64 top,bool float_notes) {
   def z=gui.scale()
   for id in ["controls","scene","assets","notes"] {
      _=gui.undock_window(id)
      gui.show_window(id,true)
   }
   _=gui.dock_window("main","controls")
   if band==2 && st.get("layout_mode")=="split" {
      _=gui.dock_window("main","assets","controls","right",0.34)
      _=gui.dock_window("main","scene","assets","left",0.39)
      if float_notes {
         _place_notes(sw,sh,top)
      } else {
         _=gui.dock_window("main","notes","scene","center")
         _=gui.focus_window("scene")
      }
   } elif band>=1 {
      ;; Browse the examples without opening every panel simultaneously.
      ;; Scene, Assets and Notes share a real dock leaf; all three can still
      ;; be undocked or rearranged with the original toolkit interactions.
      _=gui.dock_window("main","scene","controls","right",0.45)
      _=gui.dock_window("main","assets","scene","center")
      _=gui.dock_window("main","notes","scene","center")
      _=gui.focus_window("assets")
   } else {
      _=gui.dock_window("main","scene","controls","center")
      _=gui.dock_window("main","assets","controls","center")
      _=gui.dock_window("main","notes","controls","center")
   }
   _=gui.focus_window("controls")
   st["auto_shape"]=_dock_shape()
   st["float_notes"]=float_notes
   st["auto_extent"]=[sw,sh,z]
   st["band"]=band
   st["layout_ready"]=true
   st["auto_layout"]=true
   st["reset_layout"]=false
}

fn draw(dict st,any win,f64 sw,f64 sh) {
   def pending=to_str(st.get("next_mode",""))
   if pending.len>0 {
      st["mode"]=pending
      st["next_mode"]=""
   }
   def str requested_collection=to_str(st.get("next_collection",""))
   if requested_collection!="" {
      st["next_collection"]=""
      _=_select_collection(st,requested_collection)
   }
   _activate_mode(st,to_str(st.get("mode","classic")))
   def showcase=st.get("mode")=="showcase"
   def z=gui.scale()
   def band=_band(sw,z)
   def base=_bar_height()+2.0*z
   ;; A narrow/short tiled capture has one fixed panel at a time; all
   ;; three remain reachable through an actual accessible tab strip.
   def tile_tabs=!showcase && st.get("tiled",false) &&
   ((band==0 && sh-base<760.0*z) || (band==1 && sh-base<420.0*z))
   def top=base+(tile_tabs ? 26.0*z : 0.0)
   def content=max(1.0,sh-top)
   def float_notes=st.get("layout_mode")=="split" && band==2 && content>=440.0*z
   _toolbar(st,win,sw,tile_tabs)
   if showcase {
      if st.get("showcase",{}).len==0 {
         def str initial=to_str(st.get("initial_example",""))
         _=_select_collection(st,registry.is_tool(initial) ? "tools" : "widgets",initial)
      }
      shell.draw(st["showcase"],st["catalog"],_showcase_example,registry.after,win,sw,sh,top)
   } elif st.get("tiled") {
      ;; A gallery recreated in the same toolkit context must not inherit
      ;; dock rectangles: tiled mode owns its panel geometry directly.
      if !st.get("tile_ready",false) {
         for id in ["controls","scene","assets","notes"] { _=gui.undock_window(id) }
         gui.show_window("notes",false)
         st["tile_ready"]=true
      }
      def pad=4.0*z
      def body=[pad,top, max(1.0,sw-pad*2.0),max(1.0,content-pad)]
      if tile_tabs {
         def chosen=int(st.get("tile_panel",0))
         gui.show_window("controls",chosen==0)
         gui.show_window("scene",chosen==1)
         gui.show_window("assets",chosen==2)
         gui.apply_window_rect(["controls","scene","assets"][chosen],body)
         if chosen==0 { _controls(st,body) }
         elif chosen==1 { _scene(st,body) }
         else { _asset_panel(st,body) }
      } else {
         for id in ["controls","scene","assets"] { gui.show_window(id,true) }
         mut rects=[]
         if band==2 { rects=gui.split_cols(body,[1.15,0.87,1.35],pad) }
         elif band==1 {
            def cols=gui.split_cols(body,[0.44,0.56],pad)
            def right=gui.split_rows(cols[1],[0.44,0.56],pad)
            rects=[cols[0],right[0],right[1]]
         } else { rects=gui.split_rows(body,[1.3,0.9,1.0],pad) }
         gui.apply_window_rect("controls",rects[0])
         gui.apply_window_rect("scene",rects[1])
         gui.apply_window_rect("assets",rects[2])
         _controls(st,rects[0])
         _scene(st,rects[1])
         _asset_panel(st,rects[2])
      }
   } else {
      if st.get("layout_ready",false) && st.get("auto_layout",false) {
         if _dock_shape()!=st.get("auto_shape","") ||
         (st.get("float_notes",false) && (gui._active_window_move=="notes" || gui._active_window_resize=="notes" || !gui.window_visible("notes"))) {
            st["auto_layout"]=false
         }
      }
      if !st.get("layout_ready",false) || st.get("reset_layout",false) ||
      (st.get("auto_layout",false) && (int(st.get("band",-1))!=band || st.get("float_notes",false)!=float_notes)) {
         _default_layout(st,band,sw,sh,top,float_notes)
      } elif st.get("auto_layout",false) && float_notes {
         def previous=st.get("auto_extent",[])
         if previous.len!=3 || float(previous[0])!=sw || float(previous[1])!=sh || float(previous[2])!=z {
            _place_notes(sw,sh,top)
            st["auto_extent"]=[sw,sh,z]
         }
      }
      def capture_focus=to_str(st.get("capture_focus",""))
      if capture_focus!="" {
         _=gui.focus_window(capture_focus)
         st["capture_focus"]=""
      }
      gui.dockspace("main",0.0,top,sw,content)
      _controls(st,[8.0*z,top,340.0*z,content])
      _scene(st,[352.0*z,top,250.0*z,content])
      _asset_panel(st,[608.0*z,top,390.0*z,content])
      _notes(st,[max(0.0,sw-270.0*z),max(top,sh-140.0*z),264.0*z,134.0*z])
   }
   if st.get("show_theme_editor",false) {
      def result=gui.theme_editor("theme-editor",st.get("theme_path",""))
      st["theme_path"]=to_str(result.get("path",st.get("theme_path","")))
      st["show_theme_editor"]=gui.window_visible("theme-editor")
   }
}
