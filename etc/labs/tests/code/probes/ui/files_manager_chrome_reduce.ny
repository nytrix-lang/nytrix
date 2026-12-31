use core
use core.str as str
use core.os.path as path
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.files.ui as files
use core.os.render.viewer.apps.files.routes as routes
use core.os.render.viewer.apps.files.system as tasks
use core.os.render.viewer.apps.files.browser.panes as panes
use core.os.render.viewer.apps.files.browser.selection as sel
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.window.consts as key

assert(gfx.set_backend_type(gfx.BACKEND_MOCK),"CPU-only backend")
def win=gfx.init_window(1000,800,"Manager chrome")
assert(win,"mock window")
gui.set_enabled(true)
gui.set_headless_input(true)
gui.set_dense(true)
def root=path.join(path.normalize("."),"etc/assets/images/icons")
def mgr=files.create(root,false)

fn frame(dict state,f64 logical=340.0,f64 zoom=0.85,int event=0,bool navigation_only=false) {
   def w=logical*zoom,h=560.0*zoom
   gui.set_scale(zoom)
   if event!=0 { _=gui.feed_event(key.EVENT_KEY_PRESSED,{"key":event}) }
   gui.prepare_input(0,w,h)
   gui.begin_frame(0,0,w,h)
   if navigation_only { files.draw_navigation(state,w) }
   else { files.draw(state,win,w,h,60,0,0) }
   gui.end_frame()
}

fn widget(str full) dict {
   def a=gui.accessibility_tree()
   for root in a.get("children",[]) {
      for node in root.get("children",[]) {
         if node.get("id","")==full { return node }
      }
   }
   for node in a.get("orphans",[]) {
      if node.get("id","")==full { return node }
   }
   return dict(0)
}

fn popup(str suffix) dict {
   def a=gui.accessibility_tree()
   for root in a.get("children",[]) {
      for node in root.get("children",[]) {
         def id=node.get("id","")
         if str.startswith(id,"~") && str.endswith(id,"::"+suffix) { return node }
      }
   }
   for node in a.get("orphans",[]) {
      def id=node.get("id","")
      if str.startswith(id,"~") && str.endswith(id,"::"+suffix) { return node }
   }
   return dict(0)
}

fn activate(str id) {
   def item=widget(id)
   assert(item.len>0,"visible control "+id)
   assert(gui.accessibility_action(id,"activate"),"activate "+id+" "+to_str(item))
}

fn choose(str suffix) {
   def item=popup(suffix)
   assert(item.len>0 && !item.get("disabled",false),"enabled popup action "+suffix)
   assert(gui.accessibility_action(item.get("id"),"activate"),"activate menu "+suffix)
}

fn bounds(str id) list {
   def n=widget(id)
   assert(n.len>0 && n.get("name","").len>0,"named visible control "+id)
   n.get("bounds")
}

fn within(str id,f64 w,f64 h) {
   def b=bounds(id)
   assert(float(b[0])>=0.0 && float(b[1])>=0.0 && float(b[2])>0.0 && float(b[3])>0.0 &&
      float(b[0])+float(b[2])<=w+1.0 && float(b[1])+float(b[3])<=h+1.0,"control within viewport "+id+" "+to_str(b))
}

for zoom in [0.85,1.0,1.25] {
   for width in [300.0,340.0,540.0,620.0,930.0,1120.0] {
      frame(mgr,width,zoom)
      frame(mgr,width,zoom)
      def w=width*zoom,h=560.0*zoom
      for id in ["lateral::viewfiles","lateral::viewprocesses","lateral::viewperformance","lateral::viewnetwork","lateral::viewstorage","lateral::managerMenu","pane0::folders#tab0","pane0::add","pane0::back","pane0::parentFolder","pane0::edit","pane0::folderMenu","pane0::filter","pane0::viewOptions","pane0::row0"] { within(id,w,h) }
   }
}

print("CHROME-REDUCE-OK")
