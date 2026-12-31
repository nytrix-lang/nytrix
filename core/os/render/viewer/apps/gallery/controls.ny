;; Interactive toolkit examples. The caller owns the containing window and
;; scroll, and submits the stock dialogs after ending that window.
module core.os.render.viewer.apps.gallery.controls(create,draw,draw_dialogs,draw_colors)
use core
use core.str as str
use core.os.fs as fs
use core.os.path as path
use core.os.render as gfx
use core.os.render.window as win
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons

def int row_count=10000
def list kinds=["Mesh","Material","Texture","Audio"]
def list choices=["Draft","Balanced","High quality"]

;; An independent small, sortable table. Its selection is a data ID, not
;; the current sort position.
def list assets=[
   ["Lantern",48,"Mesh"],["Stone",8,"Material"],["Sky",256,"Texture"],
   ["Rain",96,"Audio"],["Bridge",128,"Mesh"],["Clay",4,"Material"]
]

def list dialog_ids=["demo_msg","demo_text","demo_file"]
def list _DD_TONEMAP=["Linear","Reinhard","ACES","AgX","Filmic"]
def list _DD_COLOR=["sRGB","Display P3","Rec.2020","Linear"]
def list _DD_FILTER=["Nearest","Bilinear","Trilinear","Aniso 4×","Aniso 8×","Aniso 16×"]
def list _DD_SHADING=["Lit","Unlit","Wireframe","Normals","Roughness"]
def list _DD_DISABLED=["Locked option","Other option"]
def list _DD_ENVS=["Auto","Studio","Neutral","Skybox","Dawn","Dusk","Overcast","Night","Interior","Warehouse","Courtyard","Forest","Snow","Desert","Coast","City","Cathedral","Cave","Studio soft","Studio hard","Noon","Sunset","Moonlight","Off"]
def list _RADIO_IDS=["demo_radio_0","demo_radio_1","demo_radio_2"]
def list _RADIO_LABELS=["Move","Rotate","Scale"]
def list _ASSET_HEADERS=["Name","KB","Kind"]
def list _ASSET_WEIGHTS=[2.0,0.8,1.4]
mut list _row_widths=[]
mut int _icon_action_style_rev=-1
mut any _icon_action_style_cache=0

fn create() dict {
   {
      "clicks":0,"preview":false,"choice":1,"grid":true,"shadows":false,"radio":0,
      "name":"Lantern","exposure":0.45,"samples":16,"gain":1.0,"steps":4,
      "knob":0.65,"fader":0.4,"locked":true,"locked_count":0,"locked_value":0.35,
      "all_rows":[],"rows":[],"row_ids":[],"query":"","filter_applied":false,
      "selected_id":-1,"selected_index":-1,"row_label":"",
      "table_selected":-1,"table_sort":-1,"table_desc":false,"table_order":[],
      "mesh_slot":"","material_slot":"","drops":0,
      "dialog":"","dialog_pending":false,"dialog_name":"Lantern",
      "file_path":"","message_choice":-1,"status":"Ready","clipboard_text":"Nytrix gallery",
      "dd_quality":1,"dd_shading":0,"dd_tonemap":2,"dd_color":0,"dd_filter":2,
      "dd_env":3,"dd_view":1,"dd_disabled":1,"dd_many":0
   }
}

fn _width(f64 preferred) f64 { min(gui.remaining_w(),preferred*gui.scale()) }

fn _row(int count,f64 min_width,f64 max_cell) {
   def z=gui.scale(),gap=12.0*z,rem=gui.remaining_w()
   if rem<min_width*z { return }
   def cell=min(max_cell*z,(rem-float(count-1)*gap)/float(count))
   clear(_row_widths)
   mut int i=0
   while i<count {
      _row_widths=__append(_row_widths, cell)
      i+=1
   }
   gui.layout_row(_row_widths,gap)
}

fn _pair(f64 min_width=250.0,f64 max_cell=260.0) {
   _row(2,min_width,max_cell)
}

mut _hint_line_cache = 0

fn _hint(str message,str tone="text_dim") {
   ;; Wrap at word boundaries so help remains readable in the narrow pane.
   ;; Most hints are static; cache the wrapped lines per width to avoid
   ;; splitting and shaping the same text every frame.
   def room=max(1.0,gui.remaining_w()-4.0*gui.scale())
   if !is_dict(_hint_line_cache) { _hint_line_cache = dict(64) }
   def int room_i=int(room)
   def any cached=_hint_line_cache.get(message,nil)
   if is_list(cached) && cached.len>=2 && int(cached[0])==room_i {
      def any cl=cached[1]
      if is_list(cl) {
         for line in cl { gui.text_colored(line,tone) }
         return
      }
   }
   mut list lines=[]
   mut str line=""
   for raw in str.split(message," ") {
      def word=to_str(raw)
      def next=line=="" ? word : line+" "+word
      if line!="" && gui._text_fit_width(gui._font_body(),next)>room {
         lines=__append(lines, line)
         line=word
      } else { line=next }
   }
   if line!="" { lines=__append(lines, line) }
   if _hint_line_cache.len<512 { _hint_line_cache[message]=[room_i,lines] }
   for line in lines { gui.text_colored(line,tone) }
}

fn _icon_action_style() dict {
   ;; These are named actions, not a toolbar. Keep their idle hit areas and
   ;; labels visible, including the text-only fallback in the mock backend.
   def int rev=gui.theme_revision()
   if _icon_action_style_rev!=rev || !is_dict(_icon_action_style_cache) {
      _icon_action_style_rev=rev
      _icon_action_style_cache={"active":{"background":gui.theme_color("surface_hover"),"text":gui.theme_color("text")}}
   }
   _icon_action_style_cache
}

fn _icon_button(str id,str icon,str label,str hint) bool {
   def z=gui.scale()
   def sprite=icons.icon_sprite(icon,icons.sprite_pixels(18.0,z))
   ;; Keep the action discoverable even when the sprite is available.
   def hit=gui.icon_button(id,sprite,label,_width(136.0),30.0*z,false,_icon_action_style(),hint)
   gui.tooltip(hint)
   hit
}

fn _control_actions(dict st) {
   if gui.collapsing_header("demo_actions","Buttons & choices",true) {
      def z=gui.scale()
      gui.text("Actions")
      _row(3,300.0,136.0)
      if gui.button("demo_button","Count",_width(136.0),30.0*z) { st["clicks"]=int(st["clicks"])+1 }
      gui.tooltip("Increment the demonstration counter")
      if _icon_button("demo_icon_button","refresh","Reset","Reset counter") { st["clicks"]=0 }
      if gui.icon_button("demo_labeled_icon",icons.icon_sprite("preview",icons.sprite_pixels(18.0,z)),"Preview",_width(136.0),30.0*z,bool(st["preview"]),_icon_action_style(),"Preview") {
         st["preview"]=!st["preview"]
      }
      gui.tooltip("Toggle the example preview state")
      def clicks_v=int(st["clicks"]),prev_v=bool(st["preview"])
      if int(st.get("act_hint_clicks",-1))!=clicks_v || bool(st.get("act_hint_prev",false))!=prev_v || !st.contains("act_hint_text") {
         st["act_hint_clicks"]=clicks_v
         st["act_hint_prev"]=prev_v
         st["act_hint_text"]="Count: "+to_str(clicks_v)+"  |  Preview "+(prev_v ? "on" : "off")
      }
      _hint(to_str(st["act_hint_text"]),"accent")
      gui.spacing(2.0)
      gui.text("Display options")
      st["choice"]=gui.combo_box("demo_choice","Quality",choices,int(st["choice"]),_width(300.0))
      _pair(250.0,144.0)
      st["grid"]=gui.checkbox("demo_checkbox","Show grid",st["grid"])
      st["shadows"]=gui.toggle("demo_toggle","Shadows",st["shadows"])
      gui.spacing()
      gui.text("Transform mode")
      _row(3,280.0,116.0)
      for i in range(3) {
         if gui.radio_button(_RADIO_IDS[i],_RADIO_LABELS[i],int(st["radio"])==i) { st["radio"]=i }
      }
      def radio_v=int(st["radio"]),choice_v=int(st["choice"])
      if int(st.get("mode_hint_radio",-1))!=radio_v || int(st.get("mode_hint_choice",-1))!=choice_v || !st.contains("mode_hint_text") {
         st["mode_hint_radio"]=radio_v
         st["mode_hint_choice"]=choice_v
         st["mode_hint_text"]="Mode: "+to_str(_RADIO_LABELS[radio_v])+"  |  "+to_str(choices[choice_v])
      }
      _hint(to_str(st["mode_hint_text"]),"text_dim")
   }
}

fn _control_values(dict st) {
   if gui.collapsing_header("demo_values","Text & numeric inputs",true) {
      st["name"]=gui.input_text("demo_name","Asset name",st["name"],"Type a name",_width(532.0))
      if str.strip(to_str(st["name"]))=="" {
         gui.item_status("warn","Enter a name")
         gui.text_colored("A name is required.","warn")
      }
      gui.spacing()
      _pair(300.0)
      st["exposure"]=gui.slider_float("demo_slider","Exposure",float(st["exposure"]),0.0,1.0)
      st["samples"]=gui.slider_int("demo_slider_int","Samples",int(st["samples"]),1,64)
      gui.spacing()
      _pair(300.0)
      st["gain"]=gui.drag_float("demo_drag","Gain",float(st["gain"]),0.01,0.0,2.0,2)
      gui.tooltip("Drag or use arrows. Enter to type a value.")
      st["steps"]=gui.drag_int("demo_drag_int","Steps",int(st["steps"]),1.0,0,20)
      gui.tooltip("Drag or use arrows. Enter to edit; Enter commits.")
      gui.spacing()
      gui.progress_bar("demo_progress",float(st["exposure"]),"Exposure preview",_width(532.0))
      _hint("Tab moves focus; arrows adjust. Enter edits drag fields.")
   }
   if gui.collapsing_header("demo_mixer","Knob & fader",true) {
      _hint("Drag vertically, or use arrows and Enter.")
      _pair(200.0,150.0)
      st["knob"]=gui.knob("demo_knob","Mix",float(st["knob"]),0.0,1.0,0.12)
      gui.tooltip("Mix: drag vertically or use arrows / Enter. Outer arc: modulation range of +/-0.12.")
      st["fader"]=gui.fader("demo_fader","Level",float(st["fader"]),0.0,1.0,82.0)
      gui.tooltip("Drag vertically, or use arrows / Enter")
      _hint("Mix: inner arc = value, outer arc = modulation range (±0.12).")
   }
}

fn _dropdown_gallery(dict st) {
   if gui.collapsing_header("demo_dropdowns","All dropdowns",true) {
      _hint("Every combo box variant in one compact place: standard, compact, scrolling long lists and disabled.")
      gui.spacing(2.0)
      _pair(250.0,300.0)
      st["dd_quality"]=gui.combo_box("dd_quality","Quality",choices,int(st["dd_quality"]),_width(300.0),3)
      st["dd_shading"]=gui.combo_box("dd_shading","Shading",_DD_SHADING,int(st["dd_shading"]),_width(300.0),5)
      _pair(250.0,300.0)
      st["dd_tonemap"]=gui.combo_box("dd_tonemap","Tone map",_DD_TONEMAP,int(st["dd_tonemap"]),_width(300.0),5)
      st["dd_color"]=gui.combo_box("dd_color","Color space",_DD_COLOR,int(st["dd_color"]),_width(300.0),4)
      _pair(250.0,300.0)
      st["dd_filter"]=gui.combo_box("dd_filter","Texture filter",_DD_FILTER,int(st["dd_filter"]),_width(300.0),6)
      st["dd_view"]=gui.combo_box("dd_view","Compact width",["Overview","Viewport","Inspector","Console"],int(st["dd_view"]),_width(136.0),4)
      gui.spacing(2.0)
      gui.text("Long scrolling list")
      st["dd_env"]=gui.combo_box("dd_env","Environment",_DD_ENVS,int(st["dd_env"]),_width(300.0),4)
      gui.begin_disabled(true)
      st["dd_disabled"]=gui.combo_box("dd_disabled","Disabled",_DD_DISABLED,int(st["dd_disabled"]),_width(300.0),3)
      gui.end_disabled()
      _hint("Quality: "+to_str(choices[int(st["dd_quality"])])+" · Tone: "+to_str(_DD_TONEMAP[int(st["dd_tonemap"])]),"accent")
      _hint("Environment: "+to_str(_DD_ENVS[int(st["dd_env"])])+" · Filter: "+to_str(_DD_FILTER[int(st["dd_filter"])]))
   }
}

fn _control_disabled(dict st) {
   if gui.collapsing_header("demo_disabled_group","Disabled state",true) {
      st["locked"]=gui.checkbox("demo_lock","Lock the following controls",st["locked"])
      _hint(st["locked"] ? "Locked — the values are preserved." : "Unlocked — the controls can be edited.",st["locked"] ? "text_dim" : "ok")
      gui.spacing()
      gui.begin_disabled(bool(st["locked"]))
      if gui.button("demo_disabled_button","Apply",_width(136.0),30.0*gui.scale()) && !st["locked"] { st["locked_count"]=int(st["locked_count"])+1 }
      def value=gui.slider_float("demo_disabled_slider","Amount",float(st["locked_value"]),0.0,1.0,_width(320.0))
      if !st["locked"] { st["locked_value"]=value }
      gui.end_disabled()
      gui.text_colored("Applied "+to_str(st["locked_count"])+" times","accent")
   }
}

fn _controls(dict st) {
   _control_actions(st)
   _control_values(st)
   _control_disabled(st)
}

fn _ensure_rows(dict st) {
   if st["all_rows"].len==row_count { return }
   mut list rows=[]
   for i in range(row_count) {
      rows=rows.append("Asset "+to_str(i+1)+"  ·  "+to_str(kinds[i%kinds.len]))
   }
   st["all_rows"]=rows
   st["filter_applied"]=false
}

fn _row_id(dict st,int index) int {
   if index<0 || index>=st["rows"].len { return -1 }
   if st["row_ids"].len==0 { return index }
   int(st["row_ids"][index])
}

fn _filter_rows(dict st,str query) bool {
   _ensure_rows(st)
   def clean=str.lower(str.strip(query))
   if st["filter_applied"] && clean==st.get("applied_query","") { return false }
   def old_id=int(st["selected_id"])
   def all=st["all_rows"]
   mut list ids=[]
   mut list rows=[]
   mut int selected=-1
   if clean=="" {
      rows=all
      selected=old_id>=0 && old_id<rows.len ? old_id : -1
   } else {
      for i in range(all.len) {
         if str.find(str.lower(to_str(all[i])),clean)<0 { continue }
         if i==old_id { selected=rows.len }
         rows=rows.append(all[i])
         ids=ids.append(i)
      }
   }
   st["rows"]=rows
   st["row_ids"]=ids
   st["selected_index"]=selected
   st["selected_id"]=_row_id(st,selected)
   st["row_label"]=selected>=0 ? to_str(rows[selected]) : ""
   st["applied_query"]=clean
   st["filter_applied"]=true
   true
}

fn _list_focus(dict st,int index,f64 height) {
   def count=st["rows"].len
   if index<0 || index>=count { return }
   def step=gui._small_item_h()+gui.layout_gap()
   gui.set_scroll_area_content_hint("demo_rows#scroll",float(count)*step)
   gui.scroll_area_ensure_visible("demo_rows#scroll",float(index)*step,float(index+1)*step,max(1.0,height-8.0*gui.scale()))
   st["selected_index"]=index
}

fn _large_list(dict st) {
   if !gui.collapsing_header("demo_list_group","Virtual list · 10,000 rows",true) { return }
   def q=gui.input_text("demo_filter","Filter assets",st["query"],"Try Texture or Asset 9999",_width(532.0))
   st["query"]=q
   def changed=_filter_rows(st,q)
   def count=st["rows"].len
   def height=240.0*gui.scale()
   if changed {
      ;; Keep the selected data ID if it still matches, otherwise return to
      ;; the top. Filtering is cached; scrolling does not rebuild the data.
      if count>0 {
         def selected=int(st["selected_index"])
         if selected>=0 { _list_focus(st,selected,height) }
         else {
            gui.scroll_area_ensure_visible("demo_rows#scroll",0.0,1.0,height)
         }
      }
   }
   gui.text_colored(to_str(count)+" matching / "+to_str(row_count)+" total","text_dim")
   _pair(180.0,136.0)
   gui.begin_disabled(count==0)
   if gui.button("demo_first","First",_width(136.0)) { _list_focus(st,0,height) }
   if gui.button("demo_last","Last",_width(136.0)) { _list_focus(st,count-1,height) }
   gui.end_disabled()
   ;; Stock list_view virtualizes the row submissions. It uses the single
   ;; toolkit scroll area, so this page belongs in a normal window body.
   if !gui._scroll_area_active {
      def previous=int(st["selected_index"])
      def index=gui.list_view("demo_rows",st["rows"],_width(532.0),height,previous)
      ;; begin_scroll_area also establishes a child layout when its rectangle
      ;; is clipped away. Older list_view exits early in that case.
      if gui._scroll_area_active { gui.end_scroll_area() }
      ;; Keyboard navigation can advance past the last visible row. Bring
      ;; that row into view on the next submission, preserving keyboard focus.
      if index!=previous { _list_focus(st,index,height) }
      st["selected_index"]=index
      st["selected_id"]=_row_id(st,index)
      st["row_label"]=index>=0 && index<count ? to_str(st["rows"][index]) : ""
   } else {
      gui.text_colored("List needs its own scroll area.","warn")
   }
   if count==0 { _hint("No matching assets. Try another filter.") }
   _hint(st["selected_id"]<0 ? "No selection" : "Selected: "+to_str(st["row_label"]),"accent")
}

fn _less(int a,int b,int col,bool desc) bool {
   def x=assets[a],y=assets[b]
   if col==1 {
      if int(x[1])==int(y[1]) { return a<b }
      return desc ? int(x[1])>int(y[1]) : int(x[1])<int(y[1])
   }
   def sx=to_str(x[col]),sy=to_str(y[col])
   if sx==sy { return a<b }
   desc ? sx>sy : sx<sy
}

fn _table_order(int column,bool desc) list {
   mut list order=[0,1,2,3,4,5]
   if column<0 || column>2 { return order }
   for i in range(order.len) {
      mut best=i
      for j in range(i+1,order.len) {
         if _less(int(order[j]),int(order[best]),column,desc) { best=j }
      }
      if best!=i {
         def prev=order[i],next=order[best]
         order=order.set(i,next).set(best,prev)
      }
   }
   order
}

fn _asset_table(dict st) {
   if !gui.collapsing_header("demo_table_group","Sortable & resizable table",true) { return }
   _hint("Click a heading to sort. Drag its edge to resize.")
   _row(1,1.0,532.0)
   if gui.begin_table("demo_table",_ASSET_HEADERS,_ASSET_WEIGHTS) {
      def col=gui.table_sort_column("demo_table"),desc=gui.table_sort_descending("demo_table")
      mut any order=st.get("table_order",nil)
      if !is_list(order) || order.len==0 || !is_list(st.get("table_rows",nil)) || int(st.get("table_sort",-2))!=col || bool(st.get("table_desc",false))!=desc {
         order=_table_order(col,desc)
         mut rows=[]
         for raw in order {
            def i=int(raw),row=assets[i]
            rows=rows.append([i,"demo_table_row_"+to_str(i),row[0],to_str(row[1]),row[2]])
         }
         st["table_sort"]=col
         st["table_desc"]=desc
         st["table_order"]=order
         st["table_rows"]=rows
      }
      def item_h=gui._small_item_h()
      mut selected=int(st["table_selected"])
      for entry in st["table_rows"] {
         def i=int(entry[0])
         if gui.table_next_row(selected==i) {
            if gui.table_row_clicked() { selected=i st["table_selected"]=i }
            gui.table_next_column()
            if gui.selectable(entry[1],entry[2],selected==i,0.0,item_h) {
               selected=i
               st["table_selected"]=i
            }
            gui.table_text(entry[3],"text_dim")
            gui.table_text(entry[4],"text_dim")
         }
      }
      gui.end_table()
   }
   def selected=int(st["table_selected"])
   if int(st.get("table_hint_sel",-999))!=selected || !st.contains("table_hint_text") {
      st["table_hint_sel"]=selected
      st["table_hint_text"]=selected<0 ? "No selected asset" : "Selected: "+to_str(assets[selected][0])+" · "+to_str(assets[selected][1])+" KB · "+to_str(assets[selected][2])
   }
   _hint(to_str(st["table_hint_text"]),"accent")
}

fn _drop(dict st,str slot,str kind,str id,str label) {
   def current=to_str(st[slot])
   _=gui.button(id,label+": "+(current=="" ? "Empty" : current),_width(260.0),34.0*gui.scale())
   gui.tooltip("Accepts only "+kind+" payloads")
   def payload=gui.drop_target("gallery_"+kind)
   if is_str(payload) {
      st[slot]=payload
      st["drops"]=int(st["drops"])+1
   }
}

fn _typed_drag(dict st) {
   if !gui.collapsing_header("demo_drag_group","Typed drag & drop",true) { return }
   _hint("Drag each asset to its matching slot.")
   gui.text("Sources")
   _pair(280.0)
   _=gui.button("demo_drag_source","Mesh · Lantern",_width(260.0),34.0*gui.scale())
   gui.drag_source("gallery_mesh","Lantern","Mesh: Lantern")
   _=gui.button("demo_material_source","Material · Stone",_width(260.0),34.0*gui.scale())
   gui.drag_source("gallery_material","Stone","Material: Stone")
   gui.spacing(2.0)
   gui.text("Drop targets")
   _pair(280.0)
   _drop(st,"mesh_slot","mesh","demo_drop_target","Mesh")
   _drop(st,"material_slot","material","demo_material_target","Material")
   gui.spacing()
   gui.begin_disabled(int(st["drops"])==0)
   if gui.button("demo_clear_slots","Clear slots",_width(136.0)) { st["mesh_slot"]="" st["material_slot"]="" st["drops"]=0 }
   gui.end_disabled()
   gui.text_colored("Accepted drops: "+to_str(st["drops"]),"accent")
}

fn _lists(dict st) {
   _large_list(st)
   _asset_table(st)
   _typed_drag(st)
}

fn _say(dict st,str message) { st["status"]=message }

fn _last_action(dict st) {
   gui.spacing()
   _hint("Last action: "+to_str(st["status"]),"accent")
}

fn _menus(dict st) {
   if !gui.collapsing_header("demo_menu_group","Popups & context menus",true) { return }
   _hint("Open the action menu to change the display options.")
   if gui.button("demo_popup","Open actions",_width(220.0),30.0*gui.scale()) {
      def r=gui.last_item_rect()
      gui.open_popup("demo_actions_popup",float(r[0]),float(r[1])+float(r[3]),true)
   }
   if gui.begin_popup("demo_actions_popup",220.0*gui.scale()) {
      if gui.menu_item("demo_popup_info","Show info") { _say(st,"Popup: Show info") }
      if gui.begin_menu("demo_nested","Display",true,nil,"sliders") {
         if gui.menu_item("demo_menu_grid","Show grid","",bool(st["grid"])) {
            st["grid"]=!st["grid"]
            _say(st,st["grid"] ? "Grid enabled" : "Grid hidden")
         }
         if gui.begin_menu("demo_nested_quality","Quality") {
            for i in range(choices.len) {
               if gui.menu_item("demo_menu_quality_"+to_str(i),choices[i],"",int(st["choice"])==i) {
                  st["choice"]=i
                  _say(st,"Quality: "+to_str(choices[i]))
               }
            }
            gui.end_menu()
         }
         gui.end_menu()
      }
      gui.menu_separator()
      _=gui.menu_item("demo_menu_disabled","Unavailable action","",false,false)
      gui.end_popup()
   }
   gui.spacing()
   _hint("Right-click the target, or focus it and press Menu.")
   _=gui.button("demo_context_target","Context target",_width(220.0),30.0*gui.scale())
   gui.tooltip("Right-click, or focus and press the Menu key")
   if gui.begin_context_menu("demo_context") {
      if gui.menu_item("demo_context_reset","Reset display options") {
         st["grid"]=true
         st["choice"]=1
         _say(st,"Context: Display options reset")
      }
      if gui.menu_item("demo_context_toast","Show notification") {
         gui.toast("Context action")
         _say(st,"Context: Show notification")
      }
      gui.end_menu()
   }
   gui.spacing(2.0)
   gui.text("Current display options")
   _hint("Quality: "+to_str(choices[int(st["choice"])]))
   _hint(st["grid"] ? "Grid: visible" : "Grid: hidden")
   _last_action(st)
}

fn _request_dialog(dict st,str id) {
   if st["dialog"]=="" {
      st["dialog"]=id
      st["dialog_pending"]=true
   }
}

fn _dialog_buttons(dict st) {
   if !gui.collapsing_header("demo_dialog_group","Stock dialogs",true) { return }
   gui.begin_disabled(st["dialog"]!="")
   _row(3,400.0,170.0)
   if gui.button("demo_message","Message",_width(170.0),30.0*gui.scale()) { _request_dialog(st,"demo_msg") }
   if gui.button("demo_text_dialog","Edit name",_width(170.0),30.0*gui.scale()) { _request_dialog(st,"demo_text") }
   if gui.button("demo_file_dialog","Choose file…",_width(170.0),30.0*gui.scale()) { _request_dialog(st,"demo_file") }
   gui.end_disabled()
   gui.spacing(2.0)
   gui.text("Dialog results")
   _hint(st["message_choice"]<0 ? "Message: No response yet" : (int(st["message_choice"])==0 ? "Message: Applied" : "Message: Cancelled"))
   _hint("Name: "+to_str(st["dialog_name"]))
   _hint(st["file_path"]=="" ? "File: None selected" : "File: "+path.basename(to_str(st["file_path"])))
   if st["file_path"]!="" { gui.tooltip(st["file_path"]) }
   _hint("The file browser selects a path without opening or modifying files.")
   _last_action(st)
}

fn _feedback(dict st) {
   if !gui.collapsing_header("demo_feedback_group","Notifications & clipboard",true) { return }
   gui.text("Notifications")
   _pair(280.0,170.0)
   if gui.button("demo_toast","Show toast",_width(170.0),30.0*gui.scale()) { gui.toast("Demo action completed") _say(st,"Toast requested") }
   if gui.button("demo_error_toast","Error toast",_width(170.0),30.0*gui.scale()) { gui.toast("Example error notification",true) _say(st,"Error toast requested") }
   gui.spacing(2.0)
   gui.text("System clipboard")
   st["clipboard_text"]=gui.input_text("demo_clipboard_text","Clipboard text",st["clipboard_text"],"Text to copy",_width(532.0))
   def empty=str.strip(to_str(st["clipboard_text"]))==""
   if empty {
      gui.item_status("warn","Nothing to copy")
      gui.text_colored("Clipboard text is empty.","warn")
   }
   def window=win.get_win(gfx.get_active_window())
   def available=is_dict(window) && int(window.get("handle",0))!=0
   _pair(220.0,170.0)
   gui.begin_disabled(!available || empty)
   if gui.button("demo_copy","Copy text",_width(170.0)) && available && !empty {
      win.set_clipboard(window,to_str(st["clipboard_text"]))
      _say(st,"Copy requested")
   }
   gui.end_disabled()
   gui.begin_disabled(!available)
   if gui.button("demo_paste","Paste text",_width(170.0)) && available {
      st["clipboard_text"]=win.get_clipboard(window)
      _say(st,"Pasted clipboard text")
   }
   gui.end_disabled()
   if !available { _hint("System clipboard needs a native window.") }
   _last_action(st)
}

fn _overlays(dict st) {
   _menus(st)
   _dialog_buttons(st)
   _feedback(st)
}

fn draw(dict st,str page) {
   "Submit one page inside the current gallery window. The caller owns window layout."
   if page=="controls" { _controls(st) }
   elif page=="lists" { _lists(st) }
   elif page=="overlays" { _overlays(st) }
   ;; Focused routes let the showcase expose each genuine example without
   ;; submitting all its siblings. The combined pages remain available.
   elif page=="actions" { _control_actions(st) }
   elif page=="inputs" { _control_values(st) }
   elif page=="disabled" { _control_disabled(st) }
   elif page=="virtual" { _large_list(st) }
   elif page=="table" { _asset_table(st) }
   elif page=="drag" { _typed_drag(st) }
   elif page=="menus" { _menus(st) }
   elif page=="dialogs" { _dialog_buttons(st) }
   elif page=="feedback" { _feedback(st) }
   elif page=="dropdowns" { _dropdown_gallery(st) }
}

fn draw_dialogs(dict st) {
   "Submit stock dialogs after the containing window is ended. Call on every gallery frame."
   def id=to_str(st["dialog"])
   ;; Fresh gallery model or a switched instance must not inherit a stale
   ;; dialog from an earlier gallery session in the same toolkit context.
   for other in dialog_ids {
      if other!=id && gui.dialog_is_open(other) { gui.dialog_close(other) }
   }
   if id=="" { return }
   if st["dialog_pending"] {
      if gui.dialog_is_open(id) { gui.dialog_close(id) }
      gui.dialog_open(id)
      st["dialog_pending"]=false
   }
   if id=="demo_msg" {
      def result=gui.message_dialog(id,"Gallery message","Apply the example action?",["Apply","Cancel"])
      if result>=0 {
         st["message_choice"]=result
         _say(st,result==0 ? "Message: Applied" : "Message: Cancelled")
      } elif !gui.dialog_is_open(id) { _say(st,"Message: Dismissed") }
   } elif id=="demo_text" {
      def result=gui.text_input_dialog(id,"Edit demo name","Name",st["dialog_name"],["Save","Cancel"])
      if result.get("done",false) {
         if result.get("ok",false) {
            st["dialog_name"]=to_str(result.get("text",""))
            _say(st,"Name saved")
         } else { _say(st,"Name edit cancelled") }
      }
   } elif id=="demo_file" {
      def start=fs.is_dir("etc/assets") ? "etc/assets" : "."
      def result=gui.file_dialog(id,start)
      if result.get("done",false) {
         if result.get("ok",false) {
            st["file_path"]=to_str(result.get("path",""))
            _say(st,"File path selected")
         } else { _say(st,"File selection cancelled") }
      }
   }
   if !gui.dialog_is_open(id) { st["dialog"]="" }
}

fn draw_colors(dict st) {
   def z=gui.scale()
   if gui.collapsing_header("picker","Live color picker",true) {
      ;; One live picker, with the toolkit's real square/triangle mode strip.
      ;; The color is shared with the transactional swatch in Numbers.
      gui.indent(6.0*z)
      st["picked"]=gui.color_picker4("picker_live","Tint",st.get("picked"),{"picker_mode":st.get("picker_mode","triangle")})
      gui.unindent()
   }
   if gui.collapsing_header("color_swatch","Compact swatch",bool(st.get("show_swatch",false))) {
      gui.indent(6.0*z)
      st["picked"]=gui.color_edit4("col","Tint",st.get("picked"))
      gui.unindent()
   }
}
