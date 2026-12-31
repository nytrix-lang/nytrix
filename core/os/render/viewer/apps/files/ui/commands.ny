;; Contextual Manager command discovery, using the editor's palette model.
;; Commands describe the active workspace, not a second copy of editor text.
module core.os.render.viewer.apps.files.ui.commands(rows, open, close, visible, event, draw, take, buffer_rows, context_name)
use core
use core.str as str
use core.math (min,max)
use core.os.render.window.consts as key
use core.os.render.window as window
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.apps.editor.ui.palette as pal
use core.os.render.viewer.apps.editor.input.keychord as chord
use core.os.render.viewer.apps.editor.buffer.documents as docs
use core.os.render.viewer.apps.files.routes as routes
use core.os.render.viewer.apps.files.ops as ops

fn context_name(dict s) str {
   def page=int(s.get("page",0))
   if page==routes.SYSTEM { return "System" }
   if s.get("storage",false) { return "Storage" }
   def p=s.get("preview",{})
   if p.get("active",false) && !p.get("inline",false) { return "Quick Look" }
   "Files"
}

;; Rows share [title, action, displayed key, description, category] with M-x.
;; The two suffix fields define the clickable leader hierarchy. Direct keys
;; stay local to the workspace; e.g. F3 never means a debugger in Files.
fn rows(dict s) list {
   def where=context_name(s)
   mut out=[
      ["Return to editor","return-editor","C-Shift-m","Resume the active editor buffer","workspace","w","e"],
      ["Switch buffer","buffers","C-SPC x b","Find an open document by name or path","buffer","x","b"],
      ["Reveal current document","reveal-buffer","C-SPC x j","Select its on-disk source in Files","buffer","x","j"],
      ["Project files","project","C-SPC x f","Browse the editor project root","buffer","x","f"],
      ["Files workspace","files","C-SPC w f","Return to folder browsing","workspace","w","f"],
      ["System workspace","system","C-SPC w s","Processes, performance and network diagnostics","workspace","w","s"],
      ["Search commands","commands","M-x / C-Shift-p","Search the commands in this workspace","help","h","x"],
      ["Describe bindings","bindings","C-SPC h b","Read every current shortcut without running it","help","h","b"]
   ]
   if s.get("sidebar",false) {
      out=out.append(["File Manager (standalone)","file-manager","C-SPC w m","Show the same folder browser across the window","workspace","w","m"])
      out=out.append(["Input settings","workspace-input","","Open the editor input monitor for keyboard, pointer and gamepads","workspace","w","i"])
   }
   if s.get("embedded",false) && (where=="Files" || where=="Quick Look") {
      out=out.append(["Scene viewport","workspace-scene","C-Shift-g","Open the selected glTF model or resume Scene","workspace","w","v"])
   }
   out=out.append(["System processes","system-processes","C-SPC w P","Inspect running processes","workspace","w","P"])
   out=out.append(["System performance","system-performance","C-SPC w S","Inspect CPU, memory and hardware","workspace","w","S"])
   out=out.append(["System network","system-network","C-SPC w N","Inspect network activity","workspace","w","N"])
   if ops.supported() { out=out.append(["Disk usage and devices","storage","C-SPC w u","Analyze a folder and inspect mounted storage","workspace","w","u"]) }
   if where=="Files" {
      for row in [
         ["Open selection","open","RET","Open folder or editable file","files","f","o"],
         ["Open in default application","open-default","","Use the desktop MIME association for the selected file","files","f","E"],
         ["Quick Look","quick","SPC","Preview selected file without editing","files","f","v"],
         ["Open in editor","edit","C-RET","Return to existing editable or image buffer","files","f","e"],
         ["Keep file as buffer","keep","C-SPC f k","Keep a safe read-only asset or binary buffer","files","f","k"],
         ["Go to location","location","C-l","Edit the current folder path","files","f","l"],
         ["Filter files","filter","C-f","Search the displayed folder","files","f","f"],
         ["Parent folder","parent","Alt+Up / Backspace","Navigate up one directory","files","f","p"],
         ["Back in history","back","Alt+Left","Return to the previous folder","files","f","b"],
         ["Forward in history","forward","Alt+Right","Return to the next folder","files","f","n"],
         ["Refresh folder","refresh","C-r / F5 (single pane)","Rescan directory contents","files","f","r"],
         ["New folder tab","new-tab","C-t","Open another independent folder tab","files","f","t"],
         ["Close folder tab","close-tab","C-w","Close the active folder tab","files","f","q"],
         ["Open folder in new tab","open-tab","C-RET","Open the selected directory in a separate tab","files","f","T"],
         ["Reopen closed tab","reopen-tab","C-Shift-t","Restore the most recently closed folder tab","files","f","Q"],
         ["Close other tabs","close-others","","Keep only the active folder tab","files","f","O"],
         ["Home folder","home","M-HOME","Navigate to your home directory","files","f","H"],
         ["Connect to server","connect-server","","Browse SMB, SFTP, FTP or WebDAV using GIO/GVfs","files","f","U"],
         ["Mounted network folders","network-folders","","Browse mounted network shares","files","f","N"],
         ["Import GTK bookmarks","import-bookmarks","","Add local desktop bookmarks to Manager","files","f","B"],
         ["Bookmark folder","pin-folder","C-d","Pin or unpin the current folder","files","f","D"],
         ["Toggle sidebar sections","sidebar","C-b","Collapse or expand places and tree","workspace","w","b"],
         ["Icons view","view-grid","Alt+1 / C-1","Show folder contents as tiles","view","w","g"],
         ["Detailed list","view-details","Alt+2 / C-2","Show file names and types","view","w","l"],
         ["Compact list","view-compact","Alt+3 / C-3","Show dense file rows","view","w","c"],
         ["Split folders","split","F3","Toggle a second folder pane","workspace","w","2"],
         ["Preview pane","peek","F4","Toggle inline preview beside the folder","workspace","w","3"],
         ["Toggle hidden files","hidden","C-h","Include dotfiles in the folder listing","files","f","h"],
         ["Select all entries","select-all","C-a","Select all visible file rows","files","f","a"],
         ["Invert selection","invert-selection","C-i","Select all previously unselected entries","files","f","I"],
         ["Copy files","copy-files","C-c","Copy selected files to the clipboard","files","f","y"],
         ["Copy selected paths","copy-paths","C-Shift-c","Copy the paths as text","files","f","Y"],
         ["Copy folder location","copy-location","","Copy the active directory path","files","f","L"],
         ["Create folder","mkdir","C-Shift-n / C-n","Create a folder in the current directory","files","f","c"],
         ["Rename selection","rename","F2","Rename one file or review a batch rename","files","f","m"]
      ] { out=out.append(row) }
      #linux { out=out.append(["Create empty file","new-file","","Create a new file without overwriting an existing path","files","f","C"]) } #endif
      if ops.supported() {
         for row in [
            ["Duplicate here","duplicate-files","","Copy selection to unique names in this folder","files","f","J"],
            ["Cut files","cut-files","C-x","Prepare selected files for a move","files","f","X"],
            ["Paste files","paste-files","C-v","Transfer clipboard files into the current folder","files","f","P"],
            ["Move selection to Trash","trash","DEL","Move selected files to Trash using the safe operation queue","files","f","d"],
            ["Restore from Trash","restore","C-r (Trash)","Restore selected trashed files","files","f","S"],
            ["Analyze folder usage","analyze","F9","Inspect selected folder or current directory","files","f","u"],
            ["Copy to other pane","copy","F5","Review and copy selected entries to the other folder","files","f","5"],
            ["Move to other pane","move","F6","Review and move selected entries to the other folder","files","f","6"],
            ["Open folder terminal","terminal","F7","Open a terminal in the active folder","files","f","7"],
            ["File properties","properties","M-RET","Inspect file metadata","files","f","i"],
            ["Undo file operation","undo","C-z","Undo a reversible file operation","files","f","z"],
            ["Redo file operation","redo","C-y","Redo the reverted file operation","files","f","R"]
         ] { out=out.append(row) }
      }
   } elif where=="Quick Look" {
      out=out.append(["Close Quick Look","dismiss","ESC","Return to the same folder and selection","preview","f","q"])
      out=out.append(["Open in editor","edit","C-RET","Open editable source or an existing buffer","preview","f","e"])
      out=out.append(["Keep preview as buffer","keep","C-SPC f k","Keep the asset in the editor's document list","preview","f","k"])
      out=out.append(["Reveal preview source","reveal-preview","C-SPC f j","Locate this preview on disk","preview","f","j"])
      out=out.append(["Live editor preview","live","C-SPC f v","Open Markdown or fragment source in the live editor","preview","f","v"])
      out=out.append(["Inspect bytes","hex","C-SPC f h","Open a bounded hex view of the selected file","preview","f","h"])
      out=out.append(["Previous asset","previous-asset","M-LEFT","Previous matching asset in the current folder","preview","f","["])
      out=out.append(["Next asset","next-asset","M-RIGHT","Next matching asset in the current folder","preview","f","]"])
      if s.get("preview",{}).get("result",{}).get("kind")=="Image" {
         if s.get("preview",{}).get("result",{}).get("animation",{}).get("frames",[]).len>1 {
            out=out.append(["Play or pause animation","play-animation","SPC","Toggle animated image playback","preview","f","a"])
         }
         if !s.get("sidebar",false) {
            out=out.append(["Image effects","effects","C-SPC f x","Switch between the normal viewer and non-destructive effects","preview","f","x"])
         }
      }
   } elif where=="Storage" {
      out=out.append(["Return to folders","dismiss-storage","ESC / F9","Restore the previous browser state","storage","f","q"])
      out=out.append(["Refresh mounted devices","storage-refresh","F5","Refresh storage samples and mount information","storage","f","r"])
   } elif where=="System" {
      for row in [
         ["Processes","processes","F1","Inspect and manage processes","system","f","p"],
         ["Performance","performance","F2","CPU, memory and hardware metrics","system","f","f"],
         ["Network","network","F4","Network traffic and connections","system","f","n"],
         ["Host information in Performance","info","F10","Expand hardware and operating system details in Performance","system","f","i"],
         ["Refresh sample","system-refresh","F5","Refresh the current system sample","system","f","r"],
         ["Pause or resume sampling","system-pause","F8","Toggle live metric collection","system","f","s"]
      ] { out=out.append(row) }
   }
   if s.get("sidebar",false) {
      mut filtered=[]
      for row in out {
         if !["new-tab","close-tab","open-tab","reopen-tab","close-others","split","copy","move"].contains(row[1]) { filtered=filtered.append(row) }
      }
      return filtered
   }
   out
}

fn buffer_rows(dict s) list { docs.picker_rows(s.get("editorDocuments",{}),int(s.get("editorActive",0))) }

fn _root_rows(dict s) list {
   [["File and preview actions","group:f","f",context_name(s)+" commands","prefix"],
      ["Buffers and project","group:x","x","Switch, reveal or browse documents","prefix"],
      ["Open buffers","buffers","b","Search the real editor session","buffer"],
      ["Workspaces and panes","group:w","w","Navigate Files, System sections and editor","prefix"],
      ["Help and keys","group:h","h","Explore current commands and shortcuts","prefix"],
      ["All commands","commands","SPC","Fuzzy-search the current workspace","help"]]
}

fn visible(dict s) bool { pal.is_open(s.get("commandCenter",{})) }

fn _dismiss_center(dict s) {
   s["commandCenter"]=pal.dismiss(s.get("commandCenter",{}))
   s["commandSkipChar"]=0
   if gui.window_visible("managerCommands") { gui.show_window("managerCommands",false) }
   gui.clear_focus(true)
}

fn close(dict s) { _dismiss_center(s) }

fn open(dict s,str mode="commands") {
   def old=s.get("commandCenter",pal.state())
   mut list source=[]
   if mode=="leader" { source=_root_rows(s) }
   elif mode=="buffers" { source=buffer_rows(s) }
   elif str.startswith(mode,"group:") {
      def group=str.str_slice(mode,6,mode.len)
      for r in rows(s) {
         if r.get(5,"")==group {
            source=source.append([r[0],r[1],r[6],to_str(r[2])+" · "+to_str(r[3]),r[4]])
         }
      }
   } else { source=rows(s) }
   s["commandCenter"]=pal.open_items(old,source,mode)
   gui.clear_focus(true)
}

fn _choose(dict s,list row) {
   if row.len<2 { return }
   def mode=pal.items_mode(s.get("commandCenter",{}))
   if mode=="bindings" { return }
   def id=to_str(row.get(1,""))
   if id=="commands" || id=="buffers" || id=="bindings" || str.startswith(id,"group:") { open(s,id) return }
   _dismiss_center(s)
   s["commandAction"]=id
}

fn take(dict s) str {
   def id=to_str(s.get("commandAction",""))
   s["commandAction"]=""
   id
}

fn event(dict s,int typ,any data) bool {
   def is_key=typ==key.EVENT_KEY_PRESSED
   def is_char=typ==key.EVENT_KEY_CHAR || typ==key.EVENT_KEY_CHAR_MODS
   if !visible(s) { return false }
   def ps=s.get("commandCenter",{})
   def mode=pal.items_mode(ps)
   if is_key {
      def pressed=int(data.get("key",0))
      if pressed>=key.KEY_LEFT_SHIFT && pressed<=key.KEY_RIGHT_SUPER { return true }
      def ch=chord.event_chord(data)
      s["commandSkipChar"]=0
      if window.event_key_is(data,key.KEY_ESCAPE) || ch=="C-M-g" { _dismiss_center(s) return true }
      if ch=="M-x" || ch=="C-Shift-p" { open(s,"commands") s["commandSkipChar"]=int(data.get("key",0)) return true }
      if ch=="C-SPC" { open(s,"leader") s["commandSkipChar"]=32 return true }
      if mode=="leader" || str.startswith(mode,"group:") {
         mut suffix=ch
         if str.startswith(ch,"Shift-") && ch.len==7 { suffix=str.upper(str.str_slice(ch,6,7)) }
         for row in pal.state_matches(ps) {
            if row.get(2,"")==suffix {
               s["commandSkipChar"]=int(data.get("key",0))
               _choose(s,row)
               return true
            }
         }
      }
      def next=pal.handle_key(ps,data)
      s["commandCenter"]=next
      if pal.wants_choose(next) { _choose(s,pal.selected(next)) }
      return true
   }
   if is_char {
      def skip=int(s.get("commandSkipChar",0))
      s["commandSkipChar"]=0
      def cp=int(data.get("char",0))
      if cp==27 { _dismiss_center(s) return true }
      if skip>0 && (cp==skip || cp==skip+32) { return true }
      if mode!="leader" && !str.startswith(mode,"group:") { s["commandCenter"]=pal.handle_char(ps,data) }
      return true
   }
   if typ==key.EVENT_MOUSE_SCROLL {
      def dy=float(data.get("y",data.get("dy",0.0)))
      s["commandCenter"]=pal.scroll_by(ps,dy>0.0 ? -3 : 3)
      return true
   }
   false
}

fn draw(dict s,f64 sw,f64 sh) {
   if !visible(s) { if gui.window_visible("managerCommands") { gui.show_window("managerCommands",false) } return }
   def z=gui.scale()
   def ps=s.get("commandCenter",{})
   def mode=pal.items_mode(ps)
   def matches=pal.state_matches(ps)
   def w=max(1.0,min(680.0*z,sw-16.0*z))
   def rh=34.0*z
   def available=max(1.0,sh-116.0*z)
   def int count=int(min(12,min(matches.len,max(1,int(available/rh)))))
   def h=min(sh-8.0*z,100.0*z+float(max(1,count))*rh)
   def x=(sw-w)*0.5,y=min(64.0*z,max(4.0*z,(sh-h)*0.5))
   if !gui.window_visible("managerCommands") { gui.show_window("managerCommands",true) }
   gui.apply_window_rect("managerCommands",[x,y,w,h])
   if !gui.begin_window("managerCommands","",x,y,w,h,{"pinned":true,"titlebar":false,"movable":false,"resizable":false,"closable":false,"scrollable":false}) { return }
   def title=mode=="buffers" ? "Open buffers" : (mode=="bindings" ? "Keybindings" : (mode=="leader" ? "C-SPC  Which key" : (str.startswith(mode,"group:") ? "C-SPC "+str.str_slice(mode,6,mode.len) : "Command palette")))
   gui.layout_row([0.0,28.0*z],4.0*z)
   gui.text(title+" · "+context_name(s))
   if gui.icon_button("close",icons.icon_sprite("close"),"",28.0*z,24.0*z) { _dismiss_center(s) gui.end_window() return }
   def q=pal.query(ps)
   gui.text_colored(q!="" ? "> "+q : (mode=="leader" || str.startswith(mode,"group:") ? "Press a key or click a command" : "> Search name, key, path or description"),q!="" ? "text" : "text_dim")
   gui.separator()
   def next=pal.set_visible(ps,count)
   s["commandCenter"]=next
   def start=pal.scroll(next)
   mut chosen=-1
   for i in range(count) {
      def at=start+i
      if at>=matches.len { break }
      def row=matches.get(at,[])
      if gui.selectable("action"+to_str(at),row.get(0,""),at==pal.index(next),0.0,rh-3.0*z,row.get(2,""),-1,false) { chosen=at }
      gui.tooltip(row.get(3,""))
   }
   if matches.len==0 { gui.text_colored("No matching commands or buffers", "text_dim") }
   def selected=pal.selected(next)
   gui.separator()
   if selected.len>0 { gui.text_colored(selected.get(3,""),"accent") }
   gui.text_colored((mode=="bindings" ? "Read-only help" : "Enter / click select")+" · ↑↓ / Ctrl+N/P · Esc close · "+to_str(matches.len),"text_dim")
   gui.end_window()
   if chosen>=0 {
      s["commandCenter"]=pal.set_index(next,chosen)
      _choose(s,matches.get(chosen,[]))
   }
}
