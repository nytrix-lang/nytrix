;; Keep the directory model alive while switching between the catalog,
;; tree, inspector and viewport. Only visible rows submit widgets.
module core.os.ui.render.viewer.engine.editor.files(draw,open,visit_folder,close,active,shortcut,focus_filter,focus_pending)
use core
use core.os.ui.render.viewer.finder as finder
use core.os.ui.render.viewer.files.picker as picker

mut dict model={}
mut bool active=false
mut bool focus_pending=false

fn focus_filter() { focus_pending=true }

fn close() { active=false focus_pending=false }

fn open(str root) {
   active=true
   if !model.len { model=picker.create(root,"editor_main") }
}

fn visit_folder(str folder) bool {
   if !model.len { open(".") }
   if !finder.visit(model,folder) { return false }
   model["query"]=""
   focus_filter()
   true
}

fn shortcut(int k,bool ctrl,bool alt) bool {
   active && picker.shortcut(model,k,ctrl,alt)
}

fn draw(any window) str {
   if !model.len { open(".") }
   if focus_pending { model["focus"]=true focus_pending=false }
   picker.draw(model,window)
}
