;; Files, Quick Look and the code editor share one document inventory. This
;; strip is a navigation view of the editor session, not a second buffer store.
module core.os.render.viewer.apps.files.ui.documents(items, document_items, active, lookup, height, draw, menu, request_buffer, detail, project_root)
use core
use core.math (min,max)
use core.os.path as path
use core.os.fs as fs
use core.os.render.viewer.apps.editor.buffer.documents as documents
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons

;; Avoid the core reflection items(any) function in unqualified calls.
fn document_items(dict s) list {
   def dict snapshot=s.get("editorDocuments",{})
   def list result=snapshot.get("items",[])
   return result
}

fn items(dict s) list { document_items(s) }

fn active(dict s) dict {
   def idx=int(s.get("editorActive",-1))
   def list docs=document_items(s)
   idx>=0 && idx<docs.len ? docs.get(idx,{}) : {}
}

fn lookup(dict s,str file) dict {
   def dict snapshot=s.get("editorDocuments",{})
   def idx=documents.index_for(snapshot,file)
   def list docs=document_items(s)
   idx>=0 && idx<docs.len ? docs.get(idx,{}) : {}
}

fn project_root(dict s) str { to_str(s.get("editorProject","")) }

fn request_buffer(dict s,int idx,str mode="") {
   def list docs=document_items(s)
   if idx<0 || idx>=docs.len { return }
   s["editorBufferRequest"]=idx
   s["editorViewRequest"]=mode
}

fn detail(dict doc) str {
   def file=to_str(doc.get("path",""))
   (file!="" ? file : to_str(doc.get("name","buffer")))+
   (doc.get("dirty",false) ? " · Unsaved changes" : (doc.get("readonly",false) ? " · Read-only" : ""))
}

fn height(dict s,f64 width) f64 {
   def z=gui.scale()
   def list docs=document_items(s)
   bool(s.get("embedded",false)) && docs.len>0 && width>=620.0*z ? max(34.0*z,24.0*z+2.0*float(gui._pad())) : 0.0
}

fn draw(dict s,f64 y,f64 width,str preview_file="") {
   def h=height(s,width)
   if h<=0.0 { if gui.window_visible("documents") { gui.show_window("documents",false) } return }
   def z=gui.scale()
   def list docs=document_items(s)
   def current=int(s.get("editorActive",0))
   if !gui.window_visible("documents") { gui.show_window("documents",true) }
   gui.apply_window_rect("documents",[0.0,y,width,h])
   def opts={"pinned":true,"titlebar":false,"movable":false,"resizable":false,"collapsible":false,"closable":false,"scrollable":false}
   if !gui.begin_window("documents","",0.0,y,width,h,opts) { return }
   def gap=4.0*z
   def preview_w=preview_file!="" ? min(240.0*z,gui.remaining_w()*0.32) : 0.0
   def room=max(1.0,gui.remaining_w()-preview_w-(preview_w>0.0 ? gap : 0.0))
   def int count=docs.len
   mut int slots=int(room/(116.0*z))
   if slots<1 { slots=1 }
   if slots>count { slots=count }
   if slots<=0 { gui.end_window() return }
   mut int first=current-slots/2
   if first>count-slots { first=count-slots }
   if first<0 { first=0 }
   def cell=min(210.0*z,max(1.0,(room-float(slots-1)*gap)/float(slots)))
   mut int j=0
   while j<slots && first+j<count {
      def i=first+j
      def d=docs.get(i,{})
      if !is_dict(d) || !d.contains("name") { break }
      if j>0 { gui.same_line(gap) }
      if gui.selectable("buffer"+to_str(i),d.get("label","buffer"),preview_file=="" && i==current,
         cell,24.0*z,"",icons.icon_sprite(to_str(d.get("icon","file")))) { request_buffer(s,i) }
      gui.tooltip("Return to "+detail(d))
      j+=1
   }
   if preview_w>0.0 {
      gui.same_line(gap)
      _=gui.selectable("preview","Quick Look: "+path.basename(preview_file),true,preview_w,24.0*z,"",icons.icon_sprite("preview"))
      gui.tooltip("Read-only disk preview · "+preview_file)
   }
   gui.end_window()
}

fn menu(dict s,f64 width) str {
   if !gui.begin_popup("editorBufferMenu",min(330.0*gui.scale(),width)) { return "" }
   def list docs=document_items(s)
   def current=int(s.get("editorActive",0))
   mut action=""
   for i in range(docs.len) {
      def d=docs.get(i,{})
      if gui.menu_item("buffer"+to_str(i),d.get("label","buffer"),"",i==current,true,nil,icons.icon_sprite(to_str(d.get("icon","file")))) { request_buffer(s,i) }
      gui.tooltip(detail(d))
   }
   def file=to_str(active(s).get("path",""))
   def root=project_root(s)
   if docs.len>0 && (file!="" || root!="") { gui.menu_separator() }
   if file!="" && gui.menu_item("revealBuffer","Reveal current document","",false,fs.is_file(file),nil,icons.icon_sprite("folder")) { action="reveal" }
   if root!="" && gui.menu_item("projectFiles","Project files","",false,fs.is_dir(root),nil,icons.icon_sprite("view_files")) { action="project" }
   gui.end_popup()
   action
}
