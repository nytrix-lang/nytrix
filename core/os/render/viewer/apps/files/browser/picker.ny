;; Virtualized directory panel for model assets, audio and file previews. Each caller
;; owns its navigation history, filter, focus namespace and pending result.
module core.os.render.viewer.apps.files.browser.picker(create,create_project,draw,shortcut,take_preview,travel_history,select_file,selected_file)
use core
use core.str as str
use core.math (min,max)
use core.os.path as path
use core.os.fs as fs
use core.os (getcwd)
use core.os.render.window as win
use core.os.render.window.input as key
use core.os.render.viewer.graphics.assets.catalog as assets
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.viewer.apps.files.browser.tree as tree
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.interface.toolkit.gui as gui

fn create(str root,str window,bool audio=false) dict {
   def model=finder.create(root.len ? root : ".")
   model["audio"]=audio
   model["prefix"]=window+"::"
   if audio { model["models"]=true }
   if !model.get("groups",[]).len { model["address"]=root }
   model
}

fn _absolute(str folder) str {
   path.normalize(path.is_abs(folder) ? folder : path.join(getcwd(),folder))
}

fn _inside(str folder,str root) bool {
   folder==root || str.startswith(folder,root+(str.endswith(root,"/") ? "" : "/"))
}

fn create_project(str initial,str window,str root,list roots=[],bool preview_files=false) dict {
   "One file browser with a project tree and ordinary finder navigation."
   def project=_absolute(root)
   def start=_absolute(initial.len>0 ? initial : root)
   def model=create(fs.is_dir(start) ? start : project,window)
   model["project"]=true
   model["previewFiles"]=preview_files
   model["projectRoot"]=project
   mut list places=[project]
   for folder in roots {
      def absolute=_absolute(to_str(folder))
      if fs.is_dir(absolute) && !_inside(absolute,project) && !places.contains(absolute) {
         places=places.append(absolute)
      }
   }
   model["places"]=places
   model["tree"]=tree.create(project)
   model["treeDir"]=""
   model["showTree"]=true
   model["treeOnly"]=false
   model["addressEdit"]=false
   model
}

fn _tree_sync(dict model) {
   def dir=to_str(model.get("dir"))
   if model.get("treeDir","")==dir { return }
   def t=model.get("tree")
   mut root=""
   for folder in model.get("places",[]) {
      if _inside(dir,folder) && folder.len>root.len { root=folder }
   }
   ;; Files outside project roots remain browsable, including drops.
   if root=="" {
      def previous=to_str(t.get("root"))
      root=_inside(dir,previous) ? previous : dir
   }
   if t.get("root")!=root { tree.reset(t,root) }
   def expanded=t.get("open")
   mut ancestor=dir
   while ancestor!=root && _inside(ancestor,root) {
      def parent=path.dirname(ancestor)
      if parent==ancestor { break }
      expanded[parent]=true
      ancestor=parent
   }
   t["dirty"]=true
   model["treeDir"]=dir
   model["treeReveal"]=true
}

fn _accept(dict model,list item) bool {
   if model.get("soundfonts",false) {
      def ext=path.extname(item[2])
      return ext==".sf2" || ext==".sf3"
   }
   model["audio"] ? finder.audio_file(item[2]) : item[4]
}

fn _can_preview(dict model,list item) bool {
   model.get("previewFiles",false) && item.len>0 && !item[3]
}

fn _can_enter(dict model,list item) bool {
   item.len>0 && (item[3] || _accept(model,item) || _can_preview(model,item))
}

fn _open_label(dict model,list item) str {
   if item.len>0 && item[3] { return "Open folder" }
   if _can_preview(model,item) && !_accept(model,item) { return "Preview" }
   model.get("soundfonts",false) ? "Import SoundFont" : (model.get("audio",false) ? "Open / import" : "Open model")
}

fn take_preview(dict model) str {
   "Consume a preview request separately from the scene or audio load result."
   def file=to_str(model.get("preview", ""))
   if file.len>0 { model["preview"]="" }
   file
}

fn _project_disarm(dict model) {
   model["clickPath"]=""
   model["clickSeq"]=-1
   model["pressPath"]=""
}

fn _project_visit(dict model,str folder) bool {
   _project_disarm(model)
   if !finder.visit(model,folder) { return false }
   model["query"]=""
   model["treeOnly"]=false
   true
}

fn _project_travel(dict model,int delta) bool {
   _project_disarm(model)
   if !finder.travel(model,delta) { return false }
   model["treeOnly"]=false
   true
}

fn travel_history(dict model,int delta) bool {
   "Navigate through the same history used by the toolbar and keyboard."
   model.get("project",false) ? _project_travel(model,delta) : finder.travel(model,delta)
}

fn _project_refresh(dict model) {
   def selected=model.get("selected","")
   def editing=model.get("editing","")
   _project_disarm(model)
   if finder.refresh(model) {
      ;; Reconcile this exact path after rebuilding the visible rows.
      model["selected"]=selected
      model["editing"]=editing
      tree.invalidate(model.get("tree"),model.get("dir"))
      model["treeReveal"]=true
   }
}

fn _project_visible(dict model,str query) list {
   def dir=model.get("dir")
   def same_dir=model.get("rowsDir","")==dir
   def rebuild=!same_dir || model.get("dirty",true) || query!=model.get("query","")
   if !rebuild {
      return finder.visible(model,query,model.get("models",false),model.get("hidden",false),model.get("descending",false))
   }
   _project_disarm(model)
   def selected=same_dir ? model.get("selected","") : ""
   def edit=same_dir ? model.get("editing","") : ""
   def prefix=model.get("prefix")+"file_row_"
   def focus=gui.focused_id()
   def row_focus=str.startswith(focus,prefix)
   def old_rows=model.get("filtered",[])
   def prior=row_focus && same_dir ? old_rows.get(int(str.str_slice(focus,prefix.len,focus.len)),[]) : []
   def focus_path=prior.len>0 ? prior[1] : ""
   def rows=finder.visible(model,query,model.get("models",false),model.get("hidden",false),model.get("descending",false))
   model["rowsDir"]=dir
   mut int focus_idx=-1
   mut int selected_idx=-1
   if selected!="" || focus_path!="" {
      mut int i=0
      for row in rows {
         if row[1]==selected { selected_idx=i }
         if row[1]==focus_path { focus_idx=i }
         if (selected=="" || selected_idx>=0) && (focus_path=="" || focus_idx>=0) { break }
         i+=1
      }
   }
   if selected_idx>=0 {
      model["selected"]=selected
      model["index"]=selected_idx
      model["reveal"]=true
   }
   if edit=="folder" || (edit=="rename" && selected_idx>=0) { model["editing"]=edit }
   if row_focus {
      ;; An index identifies a slot, not a file. Never leave keyboard
      ;; focus on a different file after navigation or a sort/filter.
      if focus_idx>=0 {
         gui.request_focus(prefix+to_str(focus_idx))
         model["revealIndex"]=focus_idx
         model["reveal"]=true
      } else {
         gui.request_focus(model.get("prefix")+"file_filter")
      }
   }
   rows
}

fn selected_file(dict model) str {
   "The actual selected file, never a virtual row index or a folder."
   if model.len==0 || model.get("treeOnly",false) { return "" }
   def item=finder.selected(model)
   item.len>4 && !item[3] ? to_str(item[1]) : ""
}

fn select_file(dict model,str file) bool {
   "Reveal and select an existing local file using the same browser state."
   if !model.get("project",false) || !model.get("previewFiles",false) { return false }
   def absolute=_absolute(file)
   if !fs.is_file(absolute) { return false }
   def parent=path.dirname(absolute)
   if parent!=model.get("dir","") && !_project_visit(model,parent) { return false }
   if parent==model.get("dir","") { _project_refresh(model) }
   _project_disarm(model)
   model["treeOnly"]=false
   model["query"]=""
   model["addressEdit"]=false
   model["models"]=false
   if str.startswith(path.basename(absolute),".") { model["hidden"]=true }
   model["dirty"]=true
   def rows=_project_visible(model,"")
   mut int i=0
   while i<rows.len {
      if rows[i][1]==absolute {
         _=finder.select_row(model,i)
         model["reveal"]=true
         return true
      }
      i+=1
   }
   false
}

fn _preview(dict model,list item) {
   if !_can_preview(model,item) { return }
   _project_disarm(model)
   model["chosen"]=""
   model["preview"]=item[1]
   model["message"]=""
}

fn _enter(dict model,list item) {
   if item.len==0 { return }
   if model.get("project",false) {
      _project_disarm(model)
      if item[3] { _=_project_visit(model,item[1]) return }
   }
   if item[3] { _ = finder.visit(model,item[1]) }
   elif _accept(model,item) { model["preview"]="" model["chosen"]=item[1] }
   elif _can_preview(model,item) { _preview(model,item) }
   else { model["message"]=model.get("soundfonts",false) ? "Select an SF2 or SF3 SoundFont." : (model["audio"] ? "Select audio, a SoundFont or a .nydaw project." : "Select a GLB or glTF file to load it.") }
}

fn _edit(dict model,str action,str value) {
   model["editing"]=action model["name"]=value model["message"]=""
   if model.get("project",false) { _project_disarm(model) model["focus"]=false }
   gui.request_focus(model.get("prefix") + "file_name")
}

fn _project_shortcut(dict model,int k,bool ctrl,bool alt) bool {
   def prefix=model.get("prefix")
   def focus=gui.focused_id()
   def row_prefix=prefix+"file_row_"
   def search_focus=focus==prefix+"file_filter"
   if k==key.KEY_ESCAPE {
      if model.get("editing","")!="" {
         model["editing"]="" model["message"]=""
      } elif model.get("addressEdit",false) {
         model["addressEdit"]=false model["address"]=model.get("dir") model["message"]=""
      } elif model.get("treeOnly",false) {
         model["treeOnly"]=false
      } elif search_focus && model.get("query","")!="" {
         model["query"]="" model["dirty"]=true model["message"]=""
      } elif model.get("selected","")!="" {
         model["selected"]="" model["message"]=""
      } else { return false }
      _project_disarm(model)
      model["focus"]=true
      return true
   }
   if ctrl && k==key.KEY_L {
      _project_disarm(model)
      model["addressEdit"]=true
      model["address"]=model.get("dir")
      model["message"]=""
      model["focus"]=false
      gui.request_focus(prefix+"file_address")
      return true
   }
   if ctrl && k==key.KEY_F {
      _project_disarm(model)
      model["treeOnly"]=false
      model["addressEdit"]=false
      model["address"]=model.get("dir")
      model["focus"]=false
      gui.request_focus(prefix+"file_filter")
      return true
   }
   if alt && (k==key.KEY_LEFT || k==key.KEY_RIGHT) {
      _=_project_travel(model,k==key.KEY_LEFT ? -1 : 1)
      return true
   }
   if alt && k==key.KEY_UP { _=_project_visit(model,path.dirname(model.get("dir"))) return true }
   if k==key.KEY_F5 && !ctrl && !alt { _project_refresh(model) return true }
   if ctrl && k==key.KEY_H {
      _project_disarm(model)
      model["hidden"]=!model.get("hidden")
      model["dirty"]=true
      return true
   }
   if ctrl || alt || model.get("editing","")!="" || model.get("addressEdit",false) { return false }
   if !search_focus && !str.startswith(focus,row_prefix) { return false }
   if search_focus && model.get("treeOnly",false) &&
   (k==key.KEY_ENTER || k==key.KEY_UP || k==key.KEY_DOWN || k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN) {
      ;; The hidden list must be visible before it can load a model.
      _project_disarm(model)
      model["treeOnly"]=false
      return true
   }
   ;; Resolve any pending filter or order change before using a row index.
   def rows=_project_visible(model,model.get("query",""))
   def resolved_focus=gui.focused_id()
   def row=str.startswith(resolved_focus,row_prefix)
   def int at=row ? int(str.str_slice(resolved_focus,row_prefix.len,resolved_focus.len)) :
   int(model.get("selected","")=="" ? -1 : model.get("index"))
   if k==key.KEY_F2 && at>=0 && finder.select_row(model,at) {
      _edit(model,"rename",rows[at][0])
      return true
   }
   if k==key.KEY_ENTER {
      _project_disarm(model)
      if at>=0 {
         if finder.select_row(model,at) { _enter(model,finder.selected(model)) }
      } elif rows.len==1 && str.strip(model.get("query",""))!="" && _can_enter(model,rows[0]) {
         _=finder.select_row(model,0)
         _enter(model,finder.selected(model))
      } elif finder.select_row(model,0) {
         ;; A broad/empty search must not replace the scene merely
         ;; because Enter was pressed. Select first; a second Enter opens.
         model["reveal"]=true
         gui.request_focus(row_prefix+"0")
      }
      return true
   }
   if row && k==key.KEY_SPACE {
      _project_disarm(model)
      _=finder.select_row(model,at)
      return true
   }
   ;; Home/End edit the search caret while the text box has focus.
   if k==key.KEY_UP || k==key.KEY_DOWN || k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN ||
   (row && (k==key.KEY_HOME || k==key.KEY_END)) {
      _project_disarm(model)
      def int stride=(k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN) ? int(model.get("pageRows",1)) : 1
      mut int idx=at<0 ? 0 : at+((k==key.KEY_UP || k==key.KEY_PAGE_UP) ? -stride : stride)
      if k==key.KEY_HOME { idx=0 }
      if k==key.KEY_END { idx=rows.len-1 }
      idx=max(0,min(rows.len-1,idx))
      if finder.select_row(model,idx) {
         model["reveal"]=true
         if row { gui.request_focus(row_prefix+to_str(idx)) }
      }
      return true
   }
   false
}

fn shortcut(dict model,int k,bool ctrl,bool alt) bool {
   if !model.len || gui.any_popup_open() { return false }
   if model.get("project",false) { return _project_shortcut(model,k,ctrl,alt) }
   if k==key.KEY_ESCAPE && model.get("editing","")!="" {
      model["editing"]="" model["message"]="" model["focus"]=true
      return true
   }
   if ctrl && k==key.KEY_L {
      gui.request_focus(model.get("prefix") + "file_address")
      return true
   }
   if ctrl && k==key.KEY_F {
      gui.request_focus(model.get("prefix") + "file_filter")
      return true
   }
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
   def sprite=icons.icon_sprite(icon)
   gui.begin_disabled(!enabled)
   def result=gui.icon_button("file_"+id,sprite,"",30.0*unit,28.0*unit,selected,nil,hint)
   gui.end_disabled()
   if !is_dict(sprite) || int(sprite.get("tex",-1))<0 {
      def fallback=to_str({"back":"<","forward":">","up":"^","reload":"R","pin":"P","copy":"C","mkdir":"+","rename":"E","hidden":"H"}.get(id,""))
      def r=gui.last_item_rect()
      if gui._rect_intersects(r,gui._current_clip()) {
         gui._draw_centered_text(fallback,float(r[0]),float(r[1]),float(r[2]),float(r[3]),
            gui.theme_color_u32(enabled ? "text" : "text_faint"))
      }
   }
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
   if _nav("pin",pinned ? "pin_off" : "pin",pinned ? "Unpin folder" : "Pin folder",true,pinned) { finder.pin(model) }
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

fn _project_row_event(dict model,list row,int i,bool clicked) {
   if !clicked && !gui.mouse_down() { return }
   def full=model.get("prefix")+"file_row_"+to_str(i)
   def int seq=gui.mouse_press_seq()
   def pointer=gui.active_id()==full
   ;; Capture the path at press, not at release. A slot may be recycled
   ;; by a filter or sort while the primary button is held down.
   if pointer && gui.mouse_down() && seq!=int(model.get("pressSeq",-1)) {
      model["pressPath"]=row[1]
      model["pressSeq"]=seq
   }
   if !clicked { return }
   if pointer && !gui.mouse_down() && gui.item_hovered() {
      if model.get("pressPath","")!=row[1] || int(model.get("pressSeq",-1))!=seq {
         _project_disarm(model)
         return
      }
      def int now=ticks()
      def int elapsed=now-int(model.get("clickTime",0))
      def double=model.get("selected","")==row[1] && model.get("clickPath","")==row[1] &&
      int(model.get("clickSeq",-1))+1==seq && elapsed>=0 && elapsed<440000000
      _=finder.select_row(model,i)
      if double { _enter(model,row) }
      else {
         model["clickPath"]=row[1]
         model["clickSeq"]=seq
         model["clickTime"]=now
         model["pressPath"]=""
      }
      return
   }
   ;; Accessibility activation and Space select a row. They do not form
   ;; part of a double click. Explicit keyboard Enter still opens it.
   _project_disarm(model)
   _=finder.select_row(model,i)
   if gui.focused_id()==full && gui.key_pressed(key.KEY_ENTER) { _enter(model,row) }
}

fn _project_row_menu(dict model,list row,int i) {
   if !model.get("previewFiles",false) { return }
   ;; Use the path rather than the virtualized row slot as popup identity.
   ;; A filter or sort can recycle an index while a menu is open.
   if !gui.begin_context_menu("file_context_"+row[1]) { return }
   _project_disarm(model)
   if model.get("selected","")!=row[1] { _=finder.select_row(model,i) }
   if row[3] || _accept(model,row) {
      if gui.menu_item("file_open",_open_label(model,row),"Enter") { _enter(model,row) }
   }
   if !row[3] && gui.menu_item("file_preview","Preview",_accept(model,row) ? "" : "Enter",false,true,nil,icons.icon_sprite("preview")) { _preview(model,row) }
   gui.end_menu()
}

fn _list(dict model,list rows,f64 h,f64 row_height=26.0,bool lean=false) {
   def id="file_entries"
   def f64 row_h=float(int(row_height*gui.scale()+0.5))
   def step=row_h+float(int(gui.layout_gap()+0.5))
   gui.set_scroll_area_content_hint(id,float(rows.len)*step+4.0)
   if model.get("reveal",false) {
      def int reveal_idx=lean ? int(model.get("revealIndex",-1)) : -1
      def y=reveal_idx>=0 ? float(reveal_idx)*step : model.get("selected","")=="" ? 0.0 : float(model.get("index"))*step
      gui.scroll_area_ensure_visible(id,y,y+step,h-8.0)
      model["reveal"]=false
      if lean { model["revealIndex"]=-1 }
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
         if gui.button("file_retry","Retry") && (lean ? _project_visit(model,model.get("address",model.get("dir"))) : finder.visit(model,model.get("address",model.get("dir")))) {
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
      ;; The compact asset rail spends its narrow file column on the name.
      ;; Keep the normal picker icon treatment and use icons in wider rails.
      def icon_min=gui.dense() ? 136.0 : (row[3] ? 130.0 : 185.0)
      def show_icon=!lean || gui.remaining_w()>=icon_min*gui.scale()
      def info=finder.file_kind(row)
      def icon=show_icon ? icons.icon_sprite(model["audio"] && _accept(model,row) && !row[3] ? "sound" : to_str(info[0])) : -1
      def clicked=gui.selectable_file("file_row_"+to_str(i),row[0],selected,0.0,row_h,icon)
      if lean {
         _project_row_event(model,row,i,clicked)
         _project_row_menu(model,row,i)
      }
      elif clicked {
         def now=ticks()
         _ = finder.select_row(model,i)
         if selected && model.get("lastPath","")==row[1] && now-int(model.get("lastClick",0))<440000000 { _enter(model,row) }
         model["lastPath"]=row[1] model["lastClick"]=now
      }
      ;; The clipped label keeps its full accessible name. In the compact
      ;; rail show the filename itself on hover, without a long parent path
      ;; consuming the tooltip's width. More > Copy path still gives the path.
      gui.tooltip(lean ? row[0] : row[1])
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
         if finder.change(model,action,model.get("name")) && model.get("project",false) {
            tree.invalidate(model.get("tree"),model.get("dir"))
         }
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

fn _project_flat(str surface="window",bool emphasis=false) dict {
   ;; Idle controls are ink on the rail; hover and focus still show a target.
   ;; Use the actual rail color: some software targets do not blend a
   ;; transparent rounded field the same way as the native renderer.
   def clear=gui.theme_color(surface)
   def hover=gui.theme_color("surface_hover")
   def press=gui.theme_color("surface_active")
   {"active":{"background":clear,"border":clear,"text":gui.theme_color(emphasis ? "text" : "text_dim")},
      "disabled":{"background":clear,"border":clear,"text":gui.theme_color("text_faint")},
      "hovered":{"background":hover,"border":hover},
      "pressed":{"background":press,"border":press}}
}

fn _project_icon_button(str id,str icon,str fallback,str hint,f64 w,f64 h,bool enabled=true) bool {
   def sprite=icons.icon_sprite(icon)
   gui.begin_disabled(!enabled)
   def clicked=gui.icon_button(id,sprite,"",w,h,false,_project_flat(),hint)
   gui.end_disabled()
   ;; A software renderer or an unavailable icon atlas must not leave
   ;; navigation and disclosure controls visually blank.
   if !is_dict(sprite) || int(sprite.get("tex",-1))<0 {
      def r=gui.last_item_rect()
      def z=gui.scale()
      gui.paint_text(float(r[0])+max(0.0,(float(r[2])-10.0*z)*0.5),
         float(r[1])+max(0.0,(float(r[3])-16.0*z)*0.5),fallback,
         gui.theme_color(enabled ? "text_dim" : "text_faint"),true)
   }
   enabled && clicked
}

fn _project_nav_button(str id,str icon,str hint,bool enabled) bool {
   def z=gui.scale()
   mut str fallback="E"
   if icon=="back" { fallback="<" }
   elif icon=="forward" { fallback=">" }
   elif icon=="folder_up" { fallback="^" }
   elif icon=="asset_refresh" { fallback="R" }
   elif icon=="close" { fallback="x" }
   def clicked=_project_icon_button("file_"+id,icon,fallback,hint,20.0*z,20.0*z,enabled)
   gui.tooltip(hint)
   clicked
}

fn _project_menu(dict model,any window,bool side_by_side) {
   def z=gui.scale()
   if !gui.begin_popup("file_options",min(224.0*z,gui.remaining_w())) { return }
   def item=!side_by_side && model.get("treeOnly",false) ? [] : finder.selected(model)
   def places=model.get("places",[])
   if gui.menu_item("file_project","Project root","",model.get("dir")==model.get("projectRoot")) {
      _=_project_visit(model,model.get("projectRoot"))
   }
   if places.len>1 && gui.begin_menu("file_roots","Locations") {
      ;; Keep all configured locations reachable without making the popup
      ;; taller than the dock. The row carries the full path and is scrollable.
      def line=24.0*z
      def content=float(places.len)*(line+gui.layout_gap())
      def h=min(156.0*z,content+16.0*z)
      gui.set_scroll_area_content_hint("file_root_list",content)
      gui.begin_scroll_area("file_root_list",0.0,h)
      mut i=0
      for folder in places {
         def leaf=path.basename(folder)
         def label=leaf.len>0 ? leaf+"  ·  "+path.dirname(folder) : folder
         if gui.selectable_file("file_root_"+to_str(i),label,folder==model.get("dir"),0.0,line) {
            _=_project_visit(model,folder)
            gui.close_all_popups()
         }
         gui.tooltip(folder)
         i+=1
      }
      gui.end_scroll_area()
      gui.end_menu()
   }
   if gui.begin_menu("file_view","View",true,nil,"sliders") {
      if gui.menu_item("file_tree",side_by_side ? "Folder tree" : (model.get("treeOnly",false) ? "Show files" : "Browse folders"),"",side_by_side ? model.get("showTree",true) : model.get("treeOnly",false),true,nil,icons.icon_sprite("tree")) {
         _project_disarm(model)
         if side_by_side { model["showTree"]=!model.get("showTree",true) }
         else { model["treeOnly"]=!model.get("treeOnly",false) }
         model["treeReveal"]=true
      }
      if gui.menu_item("file_hidden","Show hidden files","Ctrl+H",model.get("hidden",false),true,nil,icons.icon_sprite("eye")) {
         model["hidden"]=!model.get("hidden",false) model["dirty"]=true
      }
      if gui.menu_item("file_kind","3D models only","",model.get("models",false),true,nil,icons.icon_sprite("filter")) {
         model["models"]=!model.get("models",false) model["dirty"]=true
      }
      if gui.menu_item("file_sort","Name descending","",model.get("descending",false),true,nil,icons.icon_sprite("sort_desc")) {
         model["descending"]=!model.get("descending",false) model["dirty"]=true
      }
      gui.end_menu()
   }
   gui.menu_separator()
   if gui.menu_item("file_open",_open_label(model,item),"Enter",false,_can_enter(model,item)) {
      _enter(model,item)
   }
   if _can_preview(model,item) && _accept(model,item) && gui.menu_item("file_preview","Preview","",false,true,nil,icons.icon_sprite("preview")) { _preview(model,item) }
   if gui.menu_item("file_mkdir","New folder") { _edit(model,"folder","") }
   if gui.menu_item("file_rename","Rename","F2",false,item.len>0) { _edit(model,"rename",item[0]) }
   if gui.menu_item("file_copy","Copy path") {
      win.set_clipboard(window,item.len>0 ? item[1] : model.get("dir"))
      model["message"]="Path copied"
   }
   gui.end_popup()
}

fn _project_nav(dict model,any window,bool side_by_side) {
   def z=gui.scale()
   gui.layout_row([20.0*z,20.0*z,20.0*z,20.0*z,0.0,20.0*z],2.0*z)
   if _project_nav_button("back","back","Back    Alt+Left",int(model.get("cursor"))>0) { _=_project_travel(model,-1) }
   def start=gui.last_item_rect()
   model["bodyBounds"]=[float(start[0]),float(start[1]),gui.remaining_w(),float(start[3])+gui.remaining_h()]
   if _project_nav_button("forward","forward","Forward    Alt+Right",int(model.get("cursor"))+1<model.get("history").len) { _=_project_travel(model,1) }
   def parent=path.dirname(model.get("dir"))
   if _project_nav_button("up","folder_up","Parent folder    Alt+Up",parent!=model.get("dir")) { _=_project_visit(model,parent) }
   if _project_nav_button("reload","asset_refresh","Refresh folder    F5",true) { _project_refresh(model) }
   gui.text_colored("","text_dim")
   def more_sprite=icons.icon_sprite("more")
   def more=gui.icon_button("file_menu",more_sprite,"",20.0*z,20.0*z,false,_project_flat(),"More file actions")
   def r=gui.last_item_rect()
   def cx=float(r[0])+float(r[2])*0.5
   ;; Keep the vector dots when native texture publication is unavailable.
   if !is_dict(more_sprite) || int(more_sprite.get("tex",-1))<0 {
      def dot=max(1.0,2.0*z)
      def cy=float(r[1])+float(r[3])*0.5
      for i in range(3) { gui.paint_rect(cx-5.0*z+float(i)*4.0*z,cy-dot*0.5,dot,dot,gui.theme_color("text_dim")) }
   }
   if more { gui.open_popup("file_options",max(0.0,cx-204.0*z),float(r[1])+float(r[3])) }
   gui.tooltip("Locations, view and file actions")
   _project_menu(model,window,side_by_side)
}

fn _project_location(dict model) {
   def z=gui.scale()
   if model.get("addressEdit",false) {
      def enter=gui.focused_id()==model.get("prefix")+"file_address" && gui.key_pressed(key.KEY_ENTER)
      gui.layout_row([0.0,34.0*z,20.0*z],2.0*z)
      model["address"]=gui.input_text("file_address","",model.get("address"),"Folder path",0.0)
      if gui.button("file_go","Go",34.0*z,22.0*z,_project_flat()) || enter {
         def spec=str.strip(model.get("address"))
         if spec=="" {
            model["message"]="Enter a folder path."
            gui.request_focus(model.get("prefix")+"file_address")
         } elif _project_visit(model,spec) {
            model["addressEdit"]=false
            model["focus"]=true
         } else { gui.request_focus(model.get("prefix")+"file_address") }
      }
      if _project_nav_button("cancel_address","close","Cancel address",true) {
         model["addressEdit"]=false
         model["address"]=model.get("dir")
         model["message"]=""
         model["focus"]=true
      }
      return
   }
   def dir=to_str(model.get("dir"))
   def root=to_str(model.get("tree").get("root"))
   mut list crumbs=[dir]
   mut cursor=dir
   ;; Fit recent, clickable ancestors in the rail. Up and Project always
   ;; reach the earlier levels on narrow layouts.
   def f64 available=max(1.0,gui.remaining_w()-24.0*z-1.0)
   def leaf=path.basename(dir)
   mut f64 used=min(available,gui.menu_label_width(leaf.len>0 ? leaf : dir))
   while crumbs.len<3 && cursor!=root {
      def parent=path.dirname(cursor)
      if parent==cursor { break }
      def label=path.basename(parent)
      def f64 width=gui.menu_label_width(label.len>0 ? label : parent)
      if used+width+15.0*z>available { break }
      crumbs=crumbs.append(parent)
      used+=width+15.0*z
      cursor=parent
   }
   ;; Measured widths keep short names complete instead of allocating
   ;; identical narrow cells and truncating all three at once.
   mut list widths=[]
   for i in range(crumbs.len) {
      def folder=crumbs[crumbs.len-1-i]
      def label=path.basename(folder)
      def f64 width=min(available,gui.menu_label_width(label.len>0 ? label : folder))
      if i>0 { widths=widths.append(11.0*z) }
      widths=widths.append(width)
   }
   widths=widths.append(0.0).append(20.0*z)
   gui.layout_row(widths,2.0*z)
   mut i=crumbs.len-1
   while i>=0 {
      def folder=crumbs[i]
      def label=path.basename(folder)
      if gui.icon_button("file_crumb_"+to_str(i),-1,label.len>0 ? label : folder,0.0,18.0*z,false,_project_flat("window",i==0),folder) {
         if folder!=dir { _=_project_visit(model,folder) }
      }
      gui.tooltip(folder)
      if i>0 { gui.text_colored(">","text_dim") }
      i-=1
   }
   gui.text_colored("","text_dim")
   if _project_nav_button("address","rename","Edit folder path    Ctrl+L",true) {
      _project_disarm(model)
      model["address"]=model.get("dir")
      model["message"]=""
      model["addressEdit"]=true
      gui.request_focus(model.get("prefix")+"file_address")
   }
}

fn _project_tree(dict model,f64 h,bool files_visible=false) {
   def t=model.get("tree")
   def nodes=tree.rows(t,model.get("hidden",false))
   def z=gui.scale()
   def line=float(int(18.0*z+0.5))
   def step=line+float(int(gui.layout_gap()+0.5))
   gui.set_scroll_area_content_hint("file_branches",float(nodes.len)*step+4.0)
   if model.get("treeReveal",false) {
      mut idx=0
      for node in nodes {
         if node[0]==model.get("dir") {
            gui.scroll_area_ensure_visible("file_branches",float(idx)*step,float(idx+1)*step,h-12.0*z)
            break
         }
         idx+=1
      }
      model["treeReveal"]=false
   }
   gui.begin_scroll_area("file_branches",0.0,h)
   def folder_icons=gui.remaining_w()>=(gui.dense() ? 90.0 : 145.0)*z
   def has_file=files_visible && finder.selected(model).len>0
   ;; When a file is selected, keep the current folder as quiet navigation
   ;; context rather than a second blue selection. Returning to the tree
   ;; clears the file selection through the existing finder navigation.
   def context_style={"active":{"background":gui.theme_color("surface")}}
   def span=assets.virtual_row_range(nodes.len,step,gui.scroll_area_visible_h(),gui.scroll_area_scroll_y(),2)
   mut i=int(span[0])
   def end=min(nodes.len,int(span[1]))
   if i>0 { gui.spacer_px(float(i)*step) }
   while i<end {
      def node=nodes[i]
      def folder=node[0]
      def indent=float(min(3,int(node[2])))*2.0*z
      if indent>0.0 { gui.indent(indent) }
      gui.layout_row([14.0*z,0.0],1.0*z)
      if _project_icon_button("file_expand_"+folder,node[3] ? "collapse" : "chevron",node[3] ? "-" : "+",(node[3] ? "Collapse " : "Expand ")+folder,14.0*z,line) {
         tree.toggle(t,folder)
      }
      def current=folder==model.get("dir")
      if gui.selectable_file("file_branch_"+folder,node[1].len>0 ? node[1] : folder,current && !has_file,0.0,line,folder_icons ? icons.icon_sprite("folder") : -1,current && has_file ? context_style : nil) {
         _=_project_visit(model,folder)
      }
      gui.tooltip(folder)
      if indent>0.0 { gui.unindent() }
      i+=1
   }
   if end<nodes.len { gui.spacer_px(float(nodes.len-end)*step) }
   gui.end_scroll_area()
}

fn _project_edit(dict model) {
   def z=gui.scale()
   def action=model.get("editing","")
   def enter=gui.focused_id()==model.get("prefix")+"file_name" && gui.key_pressed(key.KEY_ENTER)
   gui.layout_row([0.0,68.0*z,56.0*z],3.0*z)
   model["name"]=gui.input_text("file_name","",model.get("name",""),action=="folder" ? "Folder name" : "New name",0.0)
   if gui.button("file_apply",action=="folder" ? "Create" : "Rename",68.0*z,26.0*z) || enter {
      if finder.change(model,action,model.get("name")) {
         _project_disarm(model)
         model["selected"]=path.join(model.get("dir"),model.get("name"))
         tree.invalidate(model.get("tree"),model.get("dir"))
         model["focus"]=true
      }
   }
   if gui.button("file_cancel","Cancel",56.0*z,26.0*z) {
      model["editing"]="" model["message"]="" model["focus"]=true
   }
}

fn _draw_project(dict model,any window) str {
   def z=gui.scale()
   def side_by_side=gui.remaining_w()>=216.0*z
   if side_by_side && model.get("treeOnly",false) {
      model["treeOnly"]=false
      model["showTree"]=true
      model["treeReveal"]=true
   }
   ;; Menus and keyboard commands see the current filtered selection.
   _=_project_visible(model,model.get("query",""))
   _project_nav(model,window,side_by_side)
   _tree_sync(model)
   _project_location(model)
   _tree_sync(model)
   if model.get("focus",false) {
      gui.request_focus(model.get("prefix")+"file_filter")
      model["focus"]=false
   }
   def split=side_by_side && model.get("showTree",true)
   ;; Search belongs to the whole asset browser, not the folder tree.
   ;; Restricted legacy pickers retain their existing one-row geometry.
   def preview_enabled=bool(model.get("previewFiles",false))
   def tree_share=min(0.46,max(0.33,102.0*z/max(1.0,gui.remaining_w()-3.0*z)))
   if split && !preview_enabled { gui.layout_row([tree_share,1.0-tree_share],3.0*z) }
   def header=gui.theme_color("header")
   def search_style={"active":{"background":header,"border":header},
      "hovered":{"background":gui.theme_color("surface_hover"),"border":gui.theme_color("border")}}
   def q=gui.input_text("file_filter","",model.get("query",""),"Search",0.0,search_style)
   def search_rect=gui.last_item_rect()
   mut list left_heading=search_rect
   gui.tooltip("Search this folder    Ctrl+F; Esc clears search")
   if q!=model.get("query","") { model["treeOnly"]=false }
   if split {
      if preview_enabled {
         gui.layout_row([tree_share,1.0-tree_share],3.0*z)
         gui.text_colored("Folders","text_dim")
         left_heading=gui.last_item_rect()
      }
      def descending=model.get("descending",false)
      def hint=descending ? "Name descending. Sort ascending" : "Name ascending. Sort descending"
      def sprite=icons.icon_sprite(descending ? "sort_desc" : "sort_asc")
      def title=preview_enabled ? "Files" : "Name"
      def label=is_dict(sprite) && int(sprite.get("tex",-1))>=0 ? title : title+(descending ? " v" : " ^")
      if gui.icon_button("file_name_header",sprite,label,0.0,float(search_rect[3]),false,_project_flat("header"),hint) {
         model["descending"]=!model.get("descending",false)
         model["dirty"]=true
      }
      gui.tooltip(hint)
   } elif preview_enabled {
      gui.text_colored(!side_by_side && model.get("treeOnly",false) ? "Folders" : "Files","text_dim")
      left_heading=gui.last_item_rect()
   }
   def heading=gui.last_item_rect()
   def rows=_project_visible(model,q)
   def editing=model.get("editing","")!=""
   ;; Spend the whole idle body on rows; reserve a caption only for an
   ;; actual message/selection. The next frame can reveal a new selection.
   def files_visible=side_by_side || !model.get("treeOnly",false)
   def caption=model.get("message","")!="" || (files_visible && finder.selected(model).len>0)
   ;; Row menus own open/preview actions. Keep the body free for files.
   def reserve=(editing ? 34.0*z : 0.0)+(caption ? gui.text_line_height()+gui.layout_gap() : 0.0)
   def h=max(1.0,gui.remaining_h(reserve))
   if gui.dense() {
      def rule=gui.theme_color_u32("divider")
      def bottom=float(heading[1])+float(heading[3])
      def right=preview_enabled && !split ? float(search_rect[0])+float(search_rect[2]) : float(heading[0])+float(heading[2])
      gui.paint_rect(float(left_heading[0]),bottom,right-float(left_heading[0]),1.0,rule)
      if split {
         def seam=(float(left_heading[0])+float(left_heading[2])+float(heading[0]))*0.5
         gui.paint_rect(seam,float(heading[1]),1.0,float(heading[3])+gui.layout_gap()+h,rule)
      }
   }
   if split {
      gui.begin_columns([tree_share,1.0-tree_share],3.0*z)
      _project_tree(model,h,true)
      gui.next_column()
      ;; A tree click may change directory in this very frame.
      _list(model,_project_visible(model,model.get("query","")),h,18.0,true)
      gui.end_columns()
   } elif !side_by_side && model.get("treeOnly",false) {
      _project_tree(model,h)
   } else { _list(model,rows,h,18.0,true) }
   def status=to_str(model.get("message",""))
   def item=files_visible ? finder.selected(model) : []
   if caption && (status.len>0 || item.len>0) {
      def summary=status.len>0 ? status : model.get("previewFiles",false) ? to_str(item[0])+" · "+to_str(finder.file_kind(item)[1]) : item[0]
      gui.text_colored(summary,status.len>0 && status!="Path copied" ? "warn" : "text_dim")
      gui.tooltip(summary)
   }
   if model.get("editing","")!="" { _project_edit(model) }
   def chosen=to_str(model.get("chosen",""))
   model["chosen"]=""
   chosen
}

fn draw(dict model,any window) str {
   if model.get("project",false) { return _draw_project(model,window) }
   _navigate(model)
   def width=gui.remaining_w()
   if model.get("focus",false) {
      gui.request_focus(model.get("prefix") + "file_filter")
      model["focus"]=false
   }
   def q=gui.input_text("file_filter","",model.get("query",""),"Filter by name    Ctrl+F",0.0)
   def unit=gui.scale()
   def cell=max(58.0*unit,width-98.0*unit)
   def bool sf=model.get("soundfonts",false)
   def m=gui.combo_box("file_kind","",sf ? ["All","SoundFonts"] : (model["audio"] ? ["All","Audio & songs"] : ["All","3D"]),model.get("models") ? 1 : 0,cell,2)
   gui.tooltip(sf ? "SF2 and SF3 instrument banks" : (model["audio"] ? "Audio samples, SoundFonts and .nydaw songs" : "All files or glTF models"))
   gui.same_line(4.0*unit)
   mut desc=model.get("descending")
   if gui.button("file_sort",desc ? "Z–A" : "A–Z",58.0*gui.scale()) { desc=!desc }
   gui.tooltip(desc ? "Sort ascending" : "Sort descending")
   gui.same_line(4.0*unit)
   mut hidden=model.get("hidden")
   if _nav("hidden",hidden ? "eye" : "eye_off",hidden ? "Hide dotfiles    Ctrl+H" : "Show hidden files    Ctrl+H",true,hidden) { hidden=!hidden }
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
