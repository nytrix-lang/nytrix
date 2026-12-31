;; Developer lens. Resolve widget IDs against local editor source only.
module core.os.render.viewer.engine.editor.inspect.sourceview(active,toggle,draw,locate,commit,target,take_open)
use core
use core.math (min,max)
use core.str as str
use core.os (file_read)
use core.os.hot as hot
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.base.shared.sessionfile as files

def str folder="core/os/render/viewer/engine/"
def list sources=["ui/inspector.ny","runtime.ny","editor/commands.ny","editor/inspect/passes.ny","editor/inspect/mesh.ny","ui/hierarchy.ny","editor/viewport.ny","ui/options.ny",
   "ui/environs.ny","ui/debugviews.ny","ui/tweak.ny","ui/performance.ny","ui/traceview.ny","ui/relaunch.ny","ui/panels.ny","editor/files.ny","editor/preview/assets.ny","editor/menus.ny","editor/timeline.ny","editor/materials.ny","editor/motion.ny","../apps/expo/mod.ny","../apps/editor/project/packaging.ny",
   "editor/scope.ny","editor/wayfinding.ny","editor/chrome.ny","editor/preview/mod.ny",
   "editor/inspect/distance.ny","assets/browser.ny","assets/catalog.ny","ui/looks.ny","tools.ny"]
mut bool _open=false
mut bool _pinned=false
mut str _widget=""
mut str _path=""
mut str _text=""
mut list _lines=[]
mut int _line=0
mut str _edit=""
mut str _note=""
mut str _owner=""
mut int _revision= -1
mut bool _asked=false

fn active() bool { _open }

fn toggle() {
   _open=!_open
   if _open && !_pinned { _widget="" }
}

fn _read(str path) str {
   match file_read(path) {
      ok(text) -> { return text }
      err(_) -> {}
   }
   ""
}

fn _id(str full) str {
   def split=str.find(full,"::")
   if split<=0 { return "" }
   def win=str.str_slice(full,0,split)
   ;; Every studio window has source to show except this one.
   if win=="code_peek" { return "" }
   def name=str.str_slice(full,split+2,full.len)
   def stop=str.find(name,"#")
   stop>=0 ? str.str_slice(name,0,stop) : name
}

fn locate(str full) dict {
   def id=_id(full)
   if id.len<3 || id.len>512 || str.find(id,"\"")>=0 { return {} }
   ;; Prefer the complete ID, then its most specific generated stem.
   ;; Only fixed, repository-owned paths can be opened.
   mut list keys=[id]
   if id=="pinA" || id=="pinB" || id=="recallA" || id=="recallB" {
      keys=keys.append(str.str_slice(id,0,id.len-1))
   }
   if str.find(id,"_mdl_")>=0 { keys=keys.append("_mdl_") }
   def model=str.find(id,"_model_")
   if model>0 { keys=keys.append(str.str_slice(id,model,id.len)) }
   mut str stem=id
   while stem.len>=4 && keys.len<24 {
      def cut=str.find_last(stem,"_")
      if cut<=2 { break }
      keys=keys.append(str.str_slice(stem,0,cut+1))
      stem=str.str_slice(stem,0,cut)
      keys=keys.append(stem)
   }
   mut int rank=keys.len,pos= -1
   mut str file="",text=""
   for name in sources {
      def source=_read(folder+name)
      for i in range(rank) {
         def at=str.find(source,"\""+keys[i]+"\"")
         if at>=0 {
            pos=at rank=i file=name text=source
            break
         }
      }
      if rank==0 { break }
   }
   if pos>=0 {
      def path=folder+file
      def rows=str.split(text,"\n")
      mut int i=0,bytes=0
      mut str owner=""
      while i<rows.len {
         def row=rows[i]
         if str.startswith(row,"fn ") { owner=str.split(row,"(")[0] }
         if bytes+row.len>=pos { return {"path":path,"file":file,"text":text,"rows":rows,"line":i,"owner":owner} }
         bytes+=row.len+1 i+=1
      }
   }
   {}
}

fn commit(str path,str original,int line,str replacement) str {
   if original=="" || _read(path)!=original { return "Source changed on disk · reopen this line" }
   def rows=str.split(original,"\n")
   if line<0 || line>=rows.len || str.find(replacement,"\n")>=0 { return "Choose one line" }
   rows[line]=replacement
   if !files.write_text(path,str.join(rows,"\n")) { return "Write failed" }
   ""
}

fn target() dict {
   "The file and line on show, or those of the control under the pointer while the view is shut."
   if _open && _lines.len>0 { return {"file":_path,"line":_line} }
   def hit=locate(gui.hovered_id())
   if hit.len==0 { return {} }
   {"file":hit["path"],"line":hit["line"]}
}

fn take_open() bool {
   "True once after the Open button is pressed."
   def was=_asked
   _asked=false
   was
}

fn _follow(str full) {
   if _pinned || full==_widget || _id(full)=="" { return }
   _widget=full
   def hit=locate(full)
   if hit.len==0 { return }
   _path=hit["path"] _lines=hit["rows"] _text=hit["text"]
   _owner=hit["owner"] _line=hit["line"] _note=""
}

fn _panel() {
   def z=gui.scale()
   def live=hot.active()
   gui.layout_row([0.0,104.0*z,64.0*z,54.0*z],4.0*z)
   gui.text_colored(_path=="" ? "Source" : str.str_slice(_path,folder.len,_path.len)+":"+to_str(_line+1),"accent")
   gui.begin_disabled(_lines.len==0)
   if gui.button("code_open","Open file") { _asked=true }
   gui.tooltip("Open this file in the code editor at this line   F12")
   gui.end_disabled()
   if gui.button("code_pin",_pinned ? "Follow" : "Pin") && _lines.len>0 {
      _pinned=!_pinned _edit=_lines[_line] _note=""
   }
   if gui.button("code_close","Close") { toggle() }
   if _lines.len==0 {
      gui.text_colored("Hover an inspector field or toolbar button.","text_dim")
      return
   }
   gui.text_colored(_owner+"   ·   "+(live ? hot.status() : "Run with --hot for live reload"),"text_dim")
   def int start=_line>3 ? _line-3 : 0
   for i in range(start,start+7) {
      if i>=_lines.len { break }
      def row=to_str(i+1)+"   "+_lines[i]
      if gui.selectable("src_"+to_str(i),row,i==_line,gui.remaining_w(),21.0*z) {
         _line=i _edit=_lines[i] _pinned=true _note=""
      }
      gui.tooltip(_lines[i])
   }
   if !_pinned { gui.text_colored("Click a line to edit it here, or press F12 to open the file.","text_dim") return }
   _edit=gui.input_text("source_line_"+to_str(_line),"",_edit,"",gui.remaining_w())
   gui.layout_row([0.0,0.0],4.0*z)
   if gui.button("source_reset","Discard") { _edit=_lines[_line] _note="" }
   gui.begin_disabled(_edit==_lines[_line])
   if gui.button("source_write",live ? "Save and reload" : "Save source") {
      _note=commit(_path,_text,_line,_edit)
      if _note=="" {
         _lines[_line]=_edit _text=str.join(_lines,"\n")
         _note=live ? "Saved · "+hot.status() : "Saved · rebuild to apply"
         if live { _=hot.request() }
      }
   }
   gui.end_disabled()
   if _note!="" { gui.text_colored(_note,"text_dim") }
}

fn draw(f64 right,f64 screen_w,f64 screen_h) {
   if !_open { return }
   if !_pinned && _revision!=hot.reloads() { _revision=hot.reloads() _widget="" }
   if _lines.len==0 && _widget=="" { _follow("inspector::inspect_obj_t_x") }
   if !gui.any_popup_open() { _follow(gui.hovered_id()) }
   def z=gui.scale()
   def f64 w=min(screen_w-16.0,600.0*z)
   def f64 h=min(screen_h-48.0*z,(_pinned ? 328.0 : 254.0)*z)
   if w<=0.0 || h<=0.0 { return }
   def x=max(8.0,right-w-8.0),y=screen_h-h-12.0
   gui.apply_window_rect("code_peek",[x,y,w,h])
   if gui.begin_window("code_peek","Code View",x,y,w,h,{"pinned":true,"titlebar":false,"movable":false,"resizable":false,"scrollable":true}) { _panel() }
   gui.end_window()
}
