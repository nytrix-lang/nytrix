;; Virtualized directory panel for model assets and audio. Each caller
;; owns its navigation history, filter, focus namespace and pending result.
module core.os.ui.render.viewer.files.picker(create,draw,shortcut)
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

fn create(str root,str window,bool audio=false) dict {
   def model=finder.create(root.len ? root : ".")
   model["audio"]=audio
   model["prefix"]=window+"::"
   if audio { model["models"]=true }
   if !model.get("groups",[]).len { model["address"]=root }
   model
}

fn _accept(dict model,list item) bool {
   model["audio"] ? finder.audio_file(item[2]) : item[4]
}

fn _enter(dict model,list item) {
   if item.len==0 { return }
   if item[3] { _ = finder.visit(model,item[1]) }
   elif _accept(model,item) { model["chosen"]=item[1] }
   else { model["message"]=model["audio"] ? "Select an audio file or a .nydaw project." : "Select a GLB or glTF file to load it." }
}

fn _edit(dict model,str action,str value) {
   model["editing"]=action model["name"]=value model["message"]=""
   gui.request_focus(model.get("prefix") + "file_name")
}

fn shortcut(dict model,int k,bool ctrl,bool alt) bool {
   if !model.len || gui.any_popup_open() { return false }
   if k==key.KEY_ESCAPE && model.get("editing","")!="" {
      model["editing"]="" model["message"]="" model["focus"]=true
      return true
   }
   if ctrl && k==key.KEY_L { gui.request_focus(model.get("prefix") + "file_address") return true }
   if ctrl && k==key.KEY_F { gui.request_focus(model.get("prefix") + "file_filter") return true }
   if alt && (k==key.KEY_LEFT || k==key.KEY_RIGHT) {
      _ = finder.travel(model,k==key.KEY_LEFT ? -1 : 1)
      return true
   }
   if alt && k==key.KEY_UP { _ = finder.visit(model,path.dirname(model.get("dir"))) return true }
   if ctrl && k==key.KEY_H {
      model["hidden"]=!model.get("hidden")
      model["dirty"]=true
      return true
   }
   def focus=gui.focused_id()
   def prefix=model.get("prefix")+"file_row_"
   def row=str.startswith(focus,prefix)
   if !row && focus!=model.get("prefix")+"file_filter" { return false }
   def rows=model.get("filtered",[])
   ;; Tab moves focus independently of selection. Enter must operate on
   ;; the focused row, even when the previous selection is off screen.
   def int at=row ? int(str.str_slice(focus,prefix.len,focus.len)) : int(model.get("selected","")=="" ? -1 : model.get("index"))
   if !model["audio"] && k==key.KEY_F2 && at>=0 && finder.select_row(model,at) {
      _edit(model,"rename",rows[at][0])
      return true
   }
   if k==key.KEY_ENTER {
      if finder.select_row(model,max(0,at)) { _enter(model,finder.selected(model)) }
      return true
   }
   if k==key.KEY_UP || k==key.KEY_DOWN || k==key.KEY_HOME || k==key.KEY_END || k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN {
      def int stride=(k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN) ? int(model.get("pageRows",1)) : 1
      mut int idx=at<0 ? 0 : at+((k==key.KEY_UP || k==key.KEY_PAGE_UP) ? -stride : stride)
      if k==key.KEY_HOME { idx=0 }
      if k==key.KEY_END { idx=rows.len-1 }
      idx=max(0,min(rows.len-1,idx))
      if finder.select_row(model,idx) {
         model["reveal"]=true
         if row { gui.request_focus(prefix+to_str(idx)) }
      }
      return true
   }
   false
}

fn _nav(str id,str icon,str hint,bool enabled,bool selected=false) bool {
   def unit=gui.scale()
   gui.begin_disabled(!enabled)
   def result=gui.icon_button("file_"+id,icons.icon_sprite(icon),"",30.0*unit,28.0*unit,selected,nil,hint)
   gui.end_disabled()
   gui.tooltip(hint)
   enabled && result
}

fn _navigate(dict model) {
   def unit=gui.scale()
   def gap=4.0*unit
   def pos=int(model.get("cursor"))
   if _nav("back","back","Back    Alt+Left",pos>0) { _ = finder.travel(model,-1) }
   gui.same_line(gap)
   if _nav("forward","forward","Forward    Alt+Right",pos+1<model.get("history").len) { _ = finder.travel(model,1) }
   gui.same_line(gap)
   def parent=path.dirname(model.get("dir"))
   if _nav("up","folder_up","Parent folder    Alt+Up",parent!=model.get("dir")) { _ = finder.visit(model,parent) }
   gui.same_line(gap)
   if _nav("reload","asset_refresh","Refresh folder",true) { _ = finder.refresh(model) }
   gui.same_line(gap)
   def pins=model.get("pins")
   def pinned=pins.contains(model.get("dir"))
   if _nav("pin","pin",pinned ? "Unpin folder" : "Pin folder",true,pinned) { finder.pin(model) }
   if pins.len>0 {
      def options=["Pinned folders"]
      mut labels=options
      for folder in pins { labels=labels.append(folder) }
      def target=gui.combo_box("file_pins","",labels,0,0.0,6)
      if target>0 { _ = finder.visit(model,pins[target-1]) }
   }
   def width=gui.remaining_w()
   def enter=gui.focused_id()==model.get("prefix") + "file_address" && gui.key_pressed(key.KEY_ENTER)
   model["address"]=gui.input_text("file_address","",model.get("address"),"Folder path    Ctrl+L",max(48.0*unit,width-53.0*unit))
   gui.same_line(gap)
   if gui.button("file_go","Go",48.0*unit) || enter {
      def address=str.strip(model.get("address"))
      if address=="" { model["message"]="Enter a folder path." }
      elif finder.visit(model,address) { gui.request_focus(model.get("prefix") + "file_filter") }
      if model.get("message","")!="" { gui.request_focus(model.get("prefix")+"file_address") }
   }
   gui.tooltip(model.get("dir"))
}

fn _only_hidden(list groups) bool {
   for rows in groups {
      for row in rows {
         if !str.startswith(row[0],".") { return false }
      }
   }
   true
}

fn _list(dict model,list rows,f64 h) {
   def id="file_entries"
   def row_h=float(int(26.0*gui.scale()+0.5))
   def step=row_h+float(int(gui.layout_gap()+0.5))
   gui.set_scroll_area_content_hint(id,float(rows.len)*step+4.0)
   if model.get("reveal",false) {
      def y=model.get("selected","")=="" ? 0.0 : float(model.get("index"))*step
      gui.scroll_area_ensure_visible(id,y,y+step,h-8.0)
      model["reveal"]=false
   }
   gui.begin_scroll_area(id,0.0,h)
   model["pageRows"]=max(1,int(gui.scroll_area_visible_h()/step))
   def range=assets.virtual_row_range(rows.len,step,gui.scroll_area_visible_h(),gui.scroll_area_scroll_y(),2)
   mut i=int(range[0])
   def end=min(rows.len,int(range[1]))
   if i>0 { gui.spacer_px(float(i)*step) }
   if !rows.len {
      def groups=model.get("groups",[])
      if groups.len!=2 {
         gui.text_colored("Folder unavailable","warn")
         if gui.button("file_retry","Retry") && finder.visit(model,model.get("address",model.get("dir"))) {
            model["focus"]=true
         }
      } elif groups[0].len==0 && groups[1].len==0 {
         gui.text_colored("Folder is empty","text_dim")
      } elif model.get("query")!="" {
         gui.text_colored("No matching files","text_dim")
         if gui.button("file_clear","Clear filter") {
            model["query"]="" model["dirty"]=true model["focus"]=true
         }
      } elif !model.get("hidden",false) && _only_hidden(groups) {
         gui.text_colored("This folder contains hidden items","text_dim")
         if gui.button("file_reveal_hidden","Show hidden files") {
            model["hidden"]=true model["dirty"]=true model["focus"]=true
         }
      } elif model.get("models") {
         gui.text_colored(model["audio"] ? "No audio or projects" : "No 3D models","text_dim")
         if gui.button("file_all","Show all files") {
            model["models"]=false model["dirty"]=true model["focus"]=true
         }
      }
   }
   while i<end {
      def row=rows[i]
      def selected=model.get("selected")==row[1]
      def icon=icons.icon_sprite(row[3] ? "folder" : row[4] ? "file_3d" : model["audio"] && _accept(model,row) ? "sound" : "file")
      if gui.selectable_file("file_row_"+to_str(i),row[0],selected,0.0,row_h,icon) {
         def now=ticks()
         _ = finder.select_row(model,i)
         if selected && model.get("lastPath","")==row[1] && now-int(model.get("lastClick",0))<440000000 { _enter(model,row) }
         model["lastPath"]=row[1] model["lastClick"]=now
      }
      gui.tooltip(row[1])
      i+=1
   }
   if end<rows.len { gui.spacer_px(float(rows.len-end)*step) }
   gui.end_scroll_area()
}

fn _actions(dict model,any window) {
   def item=finder.selected(model)
   if model["audio"] {
      gui.begin_disabled(item.len==0 || (!item[3] && !_accept(model,item)))
      if gui.button("file_open",item.len>0 && item[3] ? "Open folder" : "Load selected") { _enter(model,item) }
      gui.end_disabled()
      return
   }
   def action=model.get("editing","")
   def unit=gui.scale()
   if action!="" {
      def enter=gui.focused_id()==model.get("prefix") + "file_name" && gui.key_pressed(key.KEY_ENTER)
      model["name"]=gui.input_text("file_name","",model.get("name",""),"Name",0.0)
      if gui.button("file_apply",action=="folder" ? "Create folder" : "Rename",118.0*unit) || enter {
         _ = finder.change(model,action,model.get("name"))
      }
      gui.same_line()
      if gui.button("file_cancel","Cancel",78.0*unit) { model["editing"]="" model["message"]="" }
   } else {
      def gap=4.0*unit
      def width=gui.remaining_w()
      def compact=width<342.0*unit
      def available=width-3.0*gap-30.0*unit
      def open_w=compact ? max(58.0*unit,available-61.0*unit) : available*0.25
      gui.begin_disabled(item.len==0 || (!item[3] && !_accept(model,item)))
      if gui.button("file_open","Open",open_w,28.0*unit) { _enter(model,item) }
      gui.end_disabled()
      gui.same_line(gap)
      if compact ? _nav("copy","copy","Copy path",true) : gui.button("file_copy","Copy path",available*0.35,28.0*unit) {
         win.set_clipboard(window,item.len>0 ? item[1] : model.get("dir"))
         model["message"]="Path copied"
      }
      gui.same_line(gap)
      if compact ? _nav("mkdir","folder_add","New folder",true) : gui.button("file_mkdir","New folder",available*0.39,28.0*unit) { _edit(model,"folder","") }
      gui.same_line(gap)
      if _nav("rename","rename","Rename    F2",item.len>0) { _edit(model,"rename",item[0]) }
   }
}

fn draw(dict model,any window) str {
   _navigate(model)
   def width=gui.remaining_w()
   if model.get("focus",false) {
      gui.request_focus(model.get("prefix") + "file_filter")
      model["focus"]=false
   }
   def q=gui.input_text("file_filter","",model.get("query",""),"Filter by name    Ctrl+F",0.0)
   def unit=gui.scale()
   def cell=max(58.0*unit,width-98.0*unit)
   def m=gui.combo_box("file_kind","",model["audio"] ? ["All","Audio & songs"] : ["All","3D"],model.get("models") ? 1 : 0,cell,2)
   gui.tooltip(model["audio"] ? "Audio samples and .nydaw songs" : "All files or glTF models")
   gui.same_line(4.0*unit)
   mut desc=model.get("descending")
   if gui.button("file_sort",desc ? "Z–A" : "A–Z",58.0*gui.scale()) { desc=!desc }
   gui.tooltip(desc ? "Sort ascending" : "Sort descending")
   gui.same_line(4.0*unit)
   mut hidden=model.get("hidden")
   if _nav("hidden","show_hidden",hidden ? "Hide dotfiles    Ctrl+H" : "Show hidden files    Ctrl+H",true,hidden) { hidden=!hidden }
   def rows=finder.visible(model,q,m==1,hidden,desc)
   def editing=model.get("editing","")!=""
   def status=model.get("message","")
   def reserve=(editing ? 88.0 : 57.0)*unit
   _list(model,rows,max(72.0*unit,gui.remaining_h(reserve)))
   if status=="" {
      def item=finder.selected(model)
      def info=item.len==0 ? "" : item[3] ? "   ·   Folder" : item[4] ? "   ·   3D model" : "   ·   "+path.extname(item[0])
      gui.text_colored(to_str(rows.len)+(rows.len==1 ? " item" : " items")+info,"text_dim")
   } else {
      gui.text_colored(status,status=="Path copied" ? "text_dim" : "warn")
      gui.tooltip(status)
   }
   _actions(model,window)
   def chosen=model.get("chosen","")
   model["chosen"]=""
   chosen
}
