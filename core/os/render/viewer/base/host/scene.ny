;; Inspectable, window-free driver for the normal Elm and flex callbacks.
module core.os.render.viewer.base.host.scene(new, draw, model, focus, activate,
   pointer, key, after, advance, control)
use core
use core.os.render.viewer.base.host.elm as elm
use core.os.render.viewer.interface.toolkit.flex as flex
use core.os.services as services

fn new(any initial, f64 width, f64 height) dict {
   "Creates a scene using monospace metrics and a private manual clock."
   def clock = services.manual()
   {"app":elm.new(initial),"width":width,"height":height,"clock":clock,
      "timers":services.timers(clock),"focus":"","order":[],"controls":{},
      "tree":nil,"layout":{}}
}

fn model(dict scene) any { elm.model(scene["app"]) }

fn _collect(dict node, dict controls, list ids) list {
   def id = to_str(node.get("id",""))
   mut order = ids
   if node.contains("msg") {
      assert(id != "" && !controls.contains(id),"missing or duplicate control id")
      controls[id] = node
      if !node.get("disabled",false) { order = order.append(id) }
   }
   for child in node.get("children",[]) {
      order = _collect(child,controls,order)
   }
   order
}

fn control(dict scene, str id) any {
   "Returns the reconciled control, including its role, label and current state."
   scene["controls"].get(id,nil)
}

fn focus(dict scene, str id) bool {
   "Focuses an enabled control by its stable key."
   def node = control(scene,id)
   if !is_dict(node) || node.get("disabled",false) { return false }
   scene["focus"] = id
   true
}

@effects(e, alloc)
fn draw(dict scene, fnptr view_fn) dict {
   "Rebuilds from the actual application model and returns the keyed changes."
   def change = flex.reconcile(scene["tree"],elm.view(scene["app"],view_fn))
   def tree = change["tree"]
   def controls = {}
   scene["order"] = _collect(tree,controls,[])
   scene["controls"] = controls
   scene["tree"] = tree
   scene["layout"] = flex.solve(tree,scene["width"],scene["height"])
   if !focus(scene,scene["focus"]) { scene["focus"] = "" }
   change
}

@effects(e, alloc)
fn activate(dict scene, str id, fnptr update_fn) bool {
   "Dispatches the same message for accessibility, keyboard and pointer activation."
   if !focus(scene,id) { return false }
   _ = elm.dispatch(scene["app"],control(scene,id)["msg"],update_fn)
   true
}

@effects(e, alloc)
fn pointer(dict scene, f64 x, f64 y, fnptr update_fn) bool {
   "Activates the topmost control under the pointer respecting layout clips."
   def hits = flex.boxes_at(scene["layout"],x,y)
   mut i = hits.len
   while i > 0 {
      i -= 1
      if is_dict(control(scene,hits[i])) { return activate(scene,hits[i],update_fn) }
   }
   false
}

@effects(e, alloc)
fn key(dict scene, str name, fnptr update_fn) bool {
   "Tab and Shift+Tab traverse enabled nodes. Enter and Space activate."
   def current = scene["focus"]
   if name == "Enter" || name == "Space" { return activate(scene,current,update_fn) }
   if name != "Tab" && name != "Shift+Tab" { return false }
   def order = scene["order"]
   def int n = order.len
   if n == 0 { return false }
   mut i = 0
   while i < n && order[i] != current { i += 1 }
   if name == "Shift+Tab" { i = (i+n-1) % n }
   else { i = i == n ? 0 : (i+1) % n }
   focus(scene,order[i])
}

fn after(dict scene, int ms, any message) int {
   "Queues a delayed message on the scene clock."
   services.after(scene["timers"],ms,message)
}

@effects(e, alloc)
fn advance(dict scene, int ms, fnptr update_fn) int {
   "Delivers the ready batch in deterministic order without a real sleep."
   if !services.advance(scene["clock"],ms) { return -1 }
   def ready = services.due(scene["timers"])
   _ = elm.dispatch_many(scene["app"],ready,update_fn)
   ready.len
}
