;; Context menus describe existing Studio commands; the caller owns the
;; selection, gesture routing, and command execution.
module core.os.render.viewer.engine.editor.menus(viewport_rows,hierarchy_rows,open,draw,draw_viewport,draw_hierarchy,draw_item)
use core
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.editor.viewport as tools
use core.os.render.window.consts as key

fn viewport_rows(dict st) list {
   "Pure command rows for the current viewport. Missing scene or selection state disables scene edits."
   if bool(st.get("asset_preview",false)) { return [] }
   mut list rows=tools.frame_rows(st)
   for row in tools.projection_rows(st) { rows=__append(rows, row) }
   for row in tools.direction_rows(st) { rows=__append(rows, row) }
   ;; Context transforms operate on the existing root selection. The
   ;; toolbar may explicitly select the scene root as part of its action.
   for row in tools.mode_rows(st) { rows=__append(rows, row) }
   rows=__append(rows, tools.snap_row(st,true))
   for row in tools.direct_rows(st) { rows=__append(rows, row) }
   rows=__append(rows, tools.helper_row(st,"helpers"))
   rows=__append(rows, tools.helper_row(st,"grid"))
   def leave_pass=tools.pass_exit_row(st)
   if leave_pass["enabled"] { rows=__append(rows, leave_pass) }
   rows=__append(rows, tools.property_row(1,"viewport_properties","Viewport inspector","display"))
   rows
}

fn hierarchy_rows(dict st) list {
   "Pure rows for a hierarchy context. Commands operate on the scene; no unsupported per-node edits."
   def scene=bool(st.get("has_scene",false))
   ;; Keep IDs and actions stable even as selection changes between input
   ;; and drawing. In particular a queued select must not become deselect.
   mut list rows=[
      tools.frame_rows(st,"scene")[0],
      tools.property_row(0,"scene_properties","Scene inspector","scene"),
      tools.property_row(6,"mesh_properties","Mesh inspector","scene",scene)
   ]
   for row in tools.selection_rows(st) { rows=__append(rows, row) }
   for row in tools.history_rows(st) { rows=__append(rows, row) }
   rows
}

fn open(str id,f64 x,f64 y) bool {
   "Open at framebuffer coordinates in the same stable owner scope used by draw. The caller handles click/drag disambiguation."
   gui.open_popup(id,x,y,true)
}

fn _draw_action(dict row) str {
   if tools.draw_row(row) { return to_str(row["action"]) }
   if row.get("group","")=="direct_transform" {
      gui.tooltip(row["enabled"] ? tools.direct_menu_hint() : "Select a scene root or mesh part in the normal scene view.")
   }
   ""
}

fn _submenu_group(str name) bool {
   name=="direction" || name=="direct_transform"
}

fn _draw_rows(list rows,bool grouped=true) str {
   mut str action=""
   mut str group=""
   mut bool first=true
   for row in rows {
      def str next_group=to_str(row.get("group",""))
      if grouped && _submenu_group(next_group) && next_group==group { continue }
      if !first && next_group!=group { gui.menu_separator() }
      first=false
      group=next_group
      if grouped && group=="direct_transform" {
         mut list direct=[]
         for entry in rows {
            if entry.get("group","")==group { direct=direct.append(entry) }
         }
         def chosen=tools.draw_direct_menu("direct_transform",direct)
         if action=="" && chosen!="" { action=chosen }
      } elif grouped && group=="direction" {
         if gui.begin_menu("directions","Camera direction",bool(row.get("enabled",false)),nil,"asset_camera") {
            for entry in rows {
               if entry.get("group","")!=group { continue }
               def chosen=_draw_action(entry)
               if action=="" && chosen!="" { action=chosen }
            }
            gui.end_menu()
         }
      } else {
         def chosen=_draw_action(row)
         if action=="" && chosen!="" { action=chosen }
      }
   }
   action
}

fn _row_height() f64 { gui.menu_height(1)-gui.menu_height(0) }

fn _body_height(list rows,bool grouped) f64 {
   def f64 row_h=_row_height()+1.0 ;; allow for rounded row positions
   def f64 sep_h=7.0*gui.scale()
   mut f64 h=0.0
   mut str group=""
   for row in rows {
      def next=to_str(row.get("group",""))
      if grouped && _submenu_group(next) && next==group { continue }
      if h>0.0 && next!=group { h+=sep_h }
      h+=row_h
      group=next
   }
   h
}

fn _reveal_focus(list rows,f64 visible_h) {
   ;; Only keyboard navigation reveals a row. A wheel must remain free to
   ;; scroll away from the focused item.
   if !gui.key_pressed(key.KEY_DOWN) && !gui.key_pressed(key.KEY_UP) && !gui.key_pressed(key.KEY_TAB) { return }
   def focused=gui.focused_id()
   mut f64 top=0.0
   mut str group=""
   for row in rows {
      def next=to_str(row.get("group",""))
      if top>0.0 && next!=group { top+=7.0*gui.scale() }
      if str.endswith(focused,"::"+to_str(row["id"])) {
         _=gui.scroll_area_ensure_visible("context_scroll",top,top+_row_height()+2.0,visible_h)
         return
      }
      top+=_row_height()
      group=next
   }
}

fn _draw_explicit(list rows,f64 max_height) str {
   def z=gui.scale()
   def available=max(1.0,max_height-32.0*z)
   if _body_height(rows,true)<=available && gui.menu_height(6)<=available {
      return _draw_rows(rows)
   }
   ;; A short framebuffer cannot fit the usual menu plus a submenu. Flatten
   ;; groups into one bounded scroll area, with the same stable command IDs.
   def full=_body_height(rows,false)
   def visible=min(full+8.0*z,available)
   ;; The scroll area's measured content height is authoritative. Replacing
   ;; it with an estimate every frame can shift rows between press and release
   ;; after a wheel reaches the bottom.
   _reveal_focus(rows,max(1.0,visible-8.0*z))
   def shown=gui.begin_scroll_area("context_scroll",0.0,visible)
   mut str action=""
   if shown { action=_draw_rows(rows,false) }
   gui.end_scroll_area()
   action
}

fn draw(str id,list rows,f64 width=220.0,f64 max_height=0.0) str {
   "Draw an explicitly opened popup in its owner scope. Rebuild rows each frame; return one chosen command or the empty string."
   if !gui.begin_popup(id,width*gui.scale()) { return "" }
   def h=max_height>0.0 ? max_height : float(gfx.get_framebuffer_size().get(1,720.0))
   def action=_draw_explicit(rows,h)
   gui.end_popup()
   action
}

fn draw_viewport(str id,dict st,f64 width=220.0,f64 max_height=0.0) str {
   if !gui.popup_open(id) { return "" }
   if bool(st.get("asset_preview",false)) {
      ;; A request queued before switching center modes must not dispatch
      ;; scene commands against the hidden scene.
      gui.close_all_popups()
      return ""
   }
   draw(id,viewport_rows(st),width,max_height)
}

fn draw_hierarchy(str id,dict st,f64 width=220.0,f64 max_height=0.0) str {
   if !gui.popup_open(id) { return "" }
   draw(id,hierarchy_rows(st),width,max_height)
}

fn draw_item(str id,list rows,bool keyboard_open=false) str {
   "Attach a context menu to the last submitted item. Right click or a caller-routed keyboard request on the focused item opens it. Use open/draw outside scroll areas when the caller must select a target before opening."
   def rect=gui.last_item_rect()
   def full=gui.last_item_id()
   if !gui.any_popup_open() && full!="" && gui.focused_id()==full && keyboard_open {
      _=gui.open_popup(id+"#ctx",float(rect[0]),float(rect[1])+float(rect[3]))
   }
   if !gui.begin_context_menu(id) { return "" }
   def action=_draw_rows(rows)
   gui.end_menu()
   action
}
