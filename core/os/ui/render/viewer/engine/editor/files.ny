;; Keep the directory model alive while switching between the catalog,
;; tree, inspector and viewport. Only visible rows submit widgets.
module core.os.ui.render.viewer.engine.editor.files(draw,open,close,active,shortcut,focus_filter)
use core
use core.str as str
use core.math (min,max)
use core.os.path as path
use core.os.ui.window as win
use core.os.ui.window.input as key
use core.os.ui.assets.catalog as assets
use core.os.ui.render.viewer.finder as finder
use core.os.ui.render.viewer.icons as icons
use core.os.ui.render.viewer.gui as gui

mut dict _folder_model={}
mut bool active=false
mut str queue=""
mut int clicked=0
def list order=["A–Z","Z–A"]
def list kinds=["All","3D"]
mut bool focus_pending=false

fn focus_filter() { focus_pending=true }

fn close() { active=false focus_pending=false }

fn open(str root) {
   active=true
   if !_folder_model.len { _folder_model=finder.create(root.len ? root : ".") }
}

fn _enter(list item) {
   if item.len==0 { return }
   if item[3] { _ = finder.visit(_folder_model,item[1]) }
   elif item[4] { queue=item[1] }
   else { _folder_model["message"]="Select a GLB or glTF file to load it." }
}

fn _edit(str action,str value) {
   _folder_model["editing"]=action _folder_model["name"]=value _folder_model["message"]=""
   gui.request_focus("editor_main::file_name")
}

fn shortcut(int k,bool ctrl,bool alt) bool {
   if !active || !_folder_model.len { return false }
   if ctrl && k==key.KEY_L { gui.request_focus("editor_main::file_address") return true }
   if ctrl && k==key.KEY_F { gui.request_focus("editor_main::file_filter") return true }
   if alt && (k==key.KEY_LEFT || k==key.KEY_RIGHT) {
      _ = finder.travel(_folder_model,k==key.KEY_LEFT ? -1 : 1)
      return true
   }
   if alt && k==key.KEY_UP { _ = finder.visit(_folder_model,path.dirname(_folder_model.get("dir"))) return true }
   if ctrl && k==key.KEY_H {
      _folder_model["hidden"]=!_folder_model.get("hidden")
      _folder_model["dirty"]=true
      return true
   }
   def focus=gui.focused_id()
   if focus!="editor_main::file_filter" && !str.startswith(focus,"editor_main::file_row_") { return false }
   if k==key.KEY_ENTER {
      if _folder_model.get("selected")=="" { _ = finder.select_row(_folder_model,0) }
      _enter(finder.selected(_folder_model))
      return true
   }
   if k==key.KEY_UP || k==key.KEY_DOWN {
      def idx=_folder_model.get("selected","")=="" ? 0 : int(_folder_model.get("index"))+(k==key.KEY_UP ? -1 : 1)
      if finder.select_row(_folder_model,idx) { _folder_model["reveal"]=true }
      return true
   }
   false
}

fn _nav(str id,str icon,str hint,bool enabled) bool {
   gui.begin_disabled(!enabled)
   def result=gui.icon_button("file_"+id,icons.icon_sprite(icon),"",30.0,28.0)
   gui.end_disabled()
   gui.tooltip(hint)
   enabled && result
}

fn _navigate() {
   def pos=int(_folder_model.get("cursor"))
   if _nav("back","back","Back    Alt+Left",pos>0) { _ = finder.travel(_folder_model,-1) }
   gui.same_line(3.0)
   if _nav("forward","forward","Forward    Alt+Right",pos+1<_folder_model.get("history").len) { _ = finder.travel(_folder_model,1) }
   gui.same_line(3.0)
   if gui.button("file_up","Up",44.0) { _ = finder.visit(_folder_model,path.dirname(_folder_model.get("dir"))) }
   gui.same_line(3.0)
   if _nav("reload","asset_refresh","Refresh folder",true) { _ = finder.refresh(_folder_model) }
   gui.same_line(5.0)
   def pins=_folder_model.get("pins")
   if gui.button("file_pin",pins.contains(_folder_model.get("dir")) ? "Unpin" : "Pin",62.0) { finder.pin(_folder_model) }
   if pins.len>0 {
      def options=["Pinned folders"]
      mut labels=options
      for folder in pins { labels=labels.append(folder) }
      def target=gui.combo_box("file_pins","",labels,0,0.0,6)
      if target>0 { _ = finder.visit(_folder_model,pins[target-1]) }
   }
   def width=gui.remaining_w()
   _folder_model["address"]=gui.input_text("file_address","",_folder_model.get("address"),"Folder path    Ctrl+L",max(48.0,width-54.0))
   def enter=gui.focused_id()=="editor_main::file_address" && gui.key_pressed(key.KEY_ENTER)
   gui.same_line(5.0)
   if gui.button("file_go","Go",48.0) || enter {
      if finder.visit(_folder_model,str.strip(_folder_model.get("address"))) { gui.request_focus("editor_main::file_filter") }
   }
   gui.tooltip(_folder_model.get("dir"))
}

fn _list(list rows,f64 h) {
   def id="file_entries"
   def step=26.0*gui.scale()+2.0
   gui.set_scroll_area_content_hint(id,float(rows.len)*step+4.0)
   if _folder_model.get("reveal",false) {
      def y=_folder_model.get("selected","")=="" ? 0.0 : float(_folder_model.get("index"))*step
      gui.scroll_area_ensure_visible(id,y,y+step,h-8.0)
      _folder_model["reveal"]=false
   }
   gui.begin_scroll_area(id,0.0,h)
   def range=assets.virtual_row_range(rows.len,step,gui.scroll_area_visible_h(),gui.scroll_area_scroll_y(),2)
   mut i=int(range[0])
   def end=min(rows.len,int(range[1]))
   if i>0 { gui.spacer_px(float(i)*step) }
   if !rows.len { gui.text_colored(_folder_model.get("query")=="" ? "No files to show." : "No matches. Try a shorter name.","text_dim") }
   while i<end {
      def row=rows[i]
      def selected=_folder_model.get("selected")==row[1]
      def icon=icons.icon_sprite(row[3] ? "folder" : row[4] ? "file_3d" : "file")
      if gui.selectable_file("file_row_"+to_str(i),row[0],selected,0.0,step-2.0,icon) {
         def now=ticks()
         _ = finder.select_row(_folder_model,i)
         if selected && now-clicked<440000000 { _enter(row) }
         clicked=now
      }
      gui.tooltip(row[1])
      i+=1
   }
   if end<rows.len { gui.spacer_px(float(rows.len-end)*step) }
   gui.end_scroll_area()
}

fn _actions(any window) {
   def item=finder.selected(_folder_model)
   def action=_folder_model.get("editing","")
   def unit=gui.scale()
   if action!="" {
      _folder_model["name"]=gui.input_text("file_name","",_folder_model.get("name",""),"Name",0.0)
      if gui.button("file_apply",action=="folder" ? "Create folder" : "Rename",118.0*unit) || (gui.focused_id()=="editor_main::file_name" && gui.key_pressed(key.KEY_ENTER)) {
         _ = finder.change(_folder_model,action,_folder_model.get("name"))
      }
      gui.same_line()
      if gui.button("file_cancel","Cancel",78.0*unit) { _folder_model["editing"]="" _folder_model["message"]="" }
   } else {
      def available=gui.remaining_w()-8.0
      gui.begin_disabled(item.len==0 || (!item[3] && !item[4]))
      if gui.button("file_open","Open",available*0.23) { _enter(item) }
      gui.end_disabled()
      gui.same_line(4.0)
      if gui.button("file_copy","Copy path",available*0.37) {
         win.set_clipboard(window,item.len>0 ? item[1] : _folder_model.get("dir"))
         _folder_model["message"]="Path copied"
      }
      gui.same_line(4.0)
      if gui.button("file_mkdir","New folder",available*0.40) { _edit("folder","") }
      if item.len>0 {
         if gui.button("file_rename","Rename",82.0) { _edit("rename",item[0]) }
         gui.same_line(8.0)
         gui.text_colored(item[3] ? "Folder" : item[4] ? "3D model" : item[5],"text_dim")
      }
   }
   if _folder_model.get("message","")!="" { gui.text_colored(_folder_model.get("message"),"text_dim") }
}

fn draw(any window) str {
   _navigate()
   def width=gui.remaining_w()
   if focus_pending {
      gui.request_focus("editor_main::file_filter")
      focus_pending=false
   }
   def q=gui.input_text("file_filter","",_folder_model.get("query",""),"Filter by name    Ctrl+F",0.0)
   def cell=max(56.0,(width-12.0-94.0*gui.scale())*0.5)
   def m=gui.combo_box("file_kind","",kinds,_folder_model.get("models") ? 1 : 0,cell,2)
   gui.tooltip("File type    All files or glTF models")
   gui.same_line(5.0)
   def d=gui.combo_box("file_sort","",order,_folder_model.get("descending") ? 1 : 0,cell,2)
   gui.same_line(5.0)
   mut hidden=_folder_model.get("hidden")
   if gui.button("file_hidden",hidden ? "Hide dotfiles" : "Show hidden",94.0*gui.scale()) { hidden=!hidden }
   def rows=finder.visible(_folder_model,q,m==1,hidden,d==1)
   gui.tooltip("Toggle hidden files    Ctrl+H")
   _list(rows,max(72.0,gui.remaining_h(122.0*gui.scale())))
   gui.text_colored(to_str(rows.len)+(rows.len==1 ? " item" : " items"),"text_dim")
   _actions(window)
   def chosen=queue
   queue=""
   chosen
}
