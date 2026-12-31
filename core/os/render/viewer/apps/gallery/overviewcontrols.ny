;; Small caller-owned, native examples. No persistent child scroll areas:
;; stock menus/calendars/dialogs exist only when explicitly opened.
module core.os.render.viewer.apps.gallery.overviewcontrols(draw,after)
use core
use core.math (min,max,clamp)
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.calendar as calendar
use core.os.render.viewer.interface.toolkit.textselect as textselect
use core.os.render.viewer.interface.toolkit.hotbox as hotbox

def list _assets=[["Lantern",48],["Stone",8],["Sky",256]]
def list _names=["Move","Rotate","Scale"]

fn _width(f64 preferred) f64 { min(gui.remaining_w(),preferred*gui.scale()) }

fn _row(int n,f64 minimum,f64 cell) {
   def z=gui.scale()
   if gui.remaining_w()>=minimum*z {
      def w=min(cell*z,(gui.remaining_w()-float(n-1)*6.0*z)/float(n))
      mut list widths=[]
      for i in range(n) { widths=widths.append(w) }
      gui.layout_row(widths,6.0*z)
   }
}

fn _buttons(dict st) {
   _row(2,240.0,170.0)
   if gui.button("demo_button","Count: "+to_str(st.get("clicks",0)),_width(170.0)) { st["clicks"]=int(st.get("clicks",0))+1 }
   if gui.button("clear_count","Clear",_width(170.0)) { st["clicks"]=0 }
   gui.finish_layout_row()
   _row(2,240.0,170.0)
   st["grid"]=gui.checkbox("demo_checkbox","Show grid",bool(st.get("grid",true)))
   st["shadows"]=gui.toggle("demo_toggle","Shadows",bool(st.get("shadows",false)))
   gui.finish_layout_row()
   _row(3,260.0,116.0)
   for i in range(3) {
      if gui.radio_button("mode_"+to_str(i),_names[i],int(st.get("radio",0))==i) { st["radio"]=i }
   }
   gui.finish_layout_row()
}

fn _inputs(dict st) {
   st["name"]=gui.input_text("demo_name","Name",to_str(st.get("name","Lantern")),"Type a name",_width(380.0))
   st["exposure"]=gui.slider_float("demo_slider","Exposure",float(st.get("exposure",0.45)),0.0,1.0,_width(380.0))
   st["gain"]=gui.drag_float("demo_drag","Gain",float(st.get("gain",1.0)),0.01,0.0,2.0,2,_width(380.0))
   gui.progress_bar("demo_progress",float(st["exposure"]),"Exposure",_width(380.0))
}

fn _disabled(dict st) {
   st["locked"]=gui.checkbox("demo_lock","Lock action",bool(st.get("locked",true)))
   gui.begin_disabled(bool(st["locked"]))
   if gui.button("demo_disabled_button","Apply",_width(170.0)) { st["locked_count"]=int(st.get("locked_count",0))+1 }
   gui.end_disabled()
   gui.text_colored("Applied "+to_str(st.get("locked_count",0))+" times","text_dim")
}

fn _table(dict st) {
   if gui.begin_table("demo_table",["Asset","KB"],[2.0,1.0]) {
      def col=gui.table_sort_column("demo_table"),desc=gui.table_sort_descending("demo_table")
      mut list order=[0,1,2]
      ;; Three known rows: the actual header controls choose the ordering.
      if col==1 { order=desc ? [2,0,1] : [1,0,2] }
      elif col==0 { order=desc ? [1,2,0] : [0,2,1] }
      for raw in order {
         def i=int(raw)
         if gui.table_next_row(int(st.get("selected",-1))==i) {
            if gui.table_row_clicked() { st["selected"]=i }
            gui.table_next_column()
            if gui.selectable("asset_"+to_str(i),_assets[i][0],int(st.get("selected",-1))==i,0.0,gui._small_item_h()) { st["selected"]=i }
            gui.table_text(to_str(_assets[i][1]),"text_dim")
         }
      }
      gui.end_table()
   }
}

fn _drag(dict st) {
   _row(2,260.0,190.0)
   _=gui.button("demo_drag_source","Drag Lantern",_width(190.0))
   gui.drag_source("overview_mesh","Lantern","Mesh: Lantern")
   def label=to_str(st.get("mesh_slot",""))
   _=gui.button("demo_drop_target",label=="" ? "Drop mesh here" : "Mesh: "+label,_width(190.0))
   def payload=gui.drop_target("overview_mesh")
   if is_str(payload) { st["mesh_slot"]=payload }
   gui.finish_layout_row()
}

fn _popup(dict st) {
   if gui.button("demo_popup","Open actions",_width(190.0)) {
      def r=gui.last_item_rect()
      gui.open_popup("actions",float(r[0]),float(r[1])+float(r[3]),true)
   }
   if gui.begin_popup("actions",190.0*gui.scale()) {
      if gui.menu_item("rename","Rename") { st["status"]="Rename" }
      if gui.menu_item("duplicate","Duplicate") { st["status"]="Duplicate" }
      if gui.menu_item("remove","Remove") { st["status"]="Remove" }
      gui.end_popup()
   }
   gui.text_colored(to_str(st.get("status","Choose an action")),"text_dim")
}

fn _hotbox_action(dict st,str id) {
   if id=="" { return }
   st["hotbox_last"]=id
   st["hotbox_count"]=int(st.get("hotbox_count",0))+1
   if id=="larger" { st["hotbox_size"]=min(2.0,float(st.get("hotbox_size",1.0))+0.2) }
   elif id=="smaller" { st["hotbox_size"]=max(0.45,float(st.get("hotbox_size",1.0))-0.2) }
   elif id=="color" { st["hotbox_color"]=!st.get("hotbox_color",false) }
   elif id=="reset" { st["hotbox_size"]=1.0 st["hotbox_color"]=false }
}

fn _pie(dict st) {
   if !st.contains("hotbox") {
      def h=hotbox.create()
      _=hotbox.register_command(h,"larger","Grow")
      _=hotbox.register_command(h,"color","Color")
      _=hotbox.register_command(h,"smaller","Shrink")
      _=hotbox.register_command(h,"reset","Reset")
      _=hotbox.register_menu(h,"model",["larger","","color","","smaller","","reset",""])
      _=hotbox.bind_context(h,"Model","model")
      st["hotbox"]=h
   }
   def h=st["hotbox"],z=gui.scale()
   def launch=gui.button("hotbox.open","Open pie",_width(170.0))
   def clip_state=gui.grid_canvas_begin("hotbox.preview","",_width(380.0),180.0*z,24.0*z)
   def r=clip_state.get(0)
   def cx=float(r[0])+float(r[2])*0.5,cy=float(r[1])+float(r[3])*0.5
   def radius=max(24.0*z,min(80.0*z,min(float(r[2]),float(r[3]))*0.44))
   st["hotbox_scope"]=r
   st["hotbox_owner"]=gui.top_window_at(cx,cy)
   def xy=gui.mouse_xy(),down=gui.mouse_down(),was=bool(st.get("hotbox_was_down",false))
   st["hotbox_was_down"]=down
   if launch {
      gui.clear_focus()
      _=hotbox.open(h,"model",cx,cy,false,z)
   } elif gui.editing_text() || gui.any_popup_open() {
      hotbox.cancel(h)
   } elif hotbox.is_open(h) {
      ;; The menu follows its in-flow preview while the outer page scrolls.
      h["cx"]=cx h["cy"]=cy
      def phase=down && !was ? "press" : !down && was ? "release" : "move"
      _hotbox_action(st,hotbox.pointer(h,phase,float(xy[0]),float(xy[1]),clamp(gfx.get_delta_time(),0.001,0.1),radius))
   }
   def size=18.0*z*float(st.get("hotbox_size",1.0))
   if hotbox.is_open(h) { _=hotbox.paint(h,radius) }
   else {
      gui.paint_rounded_rect(cx-size,cy-size,2.0*size,2.0*size,4.0*z,gui.theme_color_u32(st.get("hotbox_color",false) ? "ok" : "accent"))
      gui.paint_text(float(r[0])+8.0*z,float(r[1])+6.0*z,"Choose a radial action",gui.theme_color_u32("text_dim"),true)
   }
   _=gui.grid_canvas_end(clip_state)
}

@effects(all)
fn draw(str id,dict st) {
   if id=="dropdowns" {
      st["dd_quality"]=gui.combo_box("dd_quality","Quality",["Draft","Balanced","High quality"],int(st.get("dd_quality",1)),_width(380.0),3)
   } elif id=="controls" { _buttons(st) }
   elif id=="inputs" { _inputs(st) }
   elif id=="disabled" { _disabled(st) }
   elif id=="colors" {
      st["picked"]=gui.color_edit4("swatch","Tint",st.get("picked",[0.71,0.63,1.0,1.0]))
   } elif id=="table" { _table(st) }
   elif id=="drag" { _drag(st) }
   elif id=="overlays" { _popup(st) }
   elif id=="dialogs" {
      if gui.button("demo_message","Open message",_width(190.0)) { gui.dialog_open("overview_msg") }
      gui.text_colored(to_str(st.get("status","No response yet")),"text_dim")
   } elif id=="feedback" {
      _row(2,240.0,170.0)
      if gui.button("demo_toast","Show toast",_width(170.0)) { gui.toast("Action completed") }
      if gui.button("demo_error_toast","Error toast",_width(170.0)) { gui.toast("Example error",true) }
      gui.finish_layout_row()
   } elif id=="hotbox" { _pie(st) }
   elif id=="textselect" {
      st["selected"]=textselect.select("report","","Select this read-only text.\nNytrix native widgets.",_width(380.0))
   } elif id=="calendar" {
      if !st.contains("view") { st["view"]={} }
      st["date"]=calendar.picker("date","",st.get("date",[2026,1,1]),st["view"],[1900,1,1],[3000,12,31],true)
   }
}

fn after(dict st) {
   if gui.dialog_is_open("overview_msg") {
      def result=gui.message_dialog("overview_msg","Confirm","Apply changes?",["Apply","Cancel"])
      if result>=0 { st["status"]=result==0 ? "Applied" : "Cancelled" }
   }
}
