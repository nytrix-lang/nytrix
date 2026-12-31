use core
use core.test
use core.os.render.viewer.base.host.scene as scene
use core.os.render.viewer.interface.toolkit.flex as flex
use core.os.render.viewer.engine.ui.selection as selection

fn toolbar(any mode) any {
   mut buttons = []
   for label in ["move","rotate","scale"] {
      buttons = buttons.append(flex.node({"id":label,"w":80,"h":32,"role":"button",
               "label":label,"msg":label,"disabled":label == "rotate" && mode == 2}))
   }
   flex.node({"id":"tools","dir":"row","w":240,"h":32},buttons)
}

fn update(any mode, any msg) any { selection.selection_gizmo_mode(msg,mode) }
test "selection toolbar keyboard focus" tag "headless" {
   def ui = scene.new(0,240.0,32.0)
   _ = scene.draw(ui,toolbar)
   assert(scene.key(ui,"Tab",update))
   assert_eq(ui["focus"],"move")
   assert(scene.key(ui,"Shift+Tab",update))
   assert_eq(ui["focus"],"scale")
   assert(scene.key(ui,"Enter",update))
   assert_eq(scene.model(ui),2)
   _ = scene.draw(ui,toolbar)
   assert_eq(ui["focus"],"scale")
   assert(!scene.activate(ui,"rotate",update))
   assert(scene.key(ui,"Shift+Tab",update))
   assert_eq(ui["focus"],"move")
   assert_eq(scene.control(ui,"move")["role"],"button")
}

test "selection overlay pointer and queued messages" tag "headless" {
   def ui = scene.new(0,240.0,32.0)
   _ = scene.draw(ui,toolbar)
   def result = ui["layout"]
   def tool = flex.rect_of(result,"tools")
   def hit = selection.selection_overlay_hit_test(110.0,10.0,[],tool,
      flex.rect_of(result,"move"),flex.rect_of(result,"rotate"),flex.rect_of(result,"scale"))
   assert_eq(hit,2)
   assert(scene.pointer(ui,110.0,10.0,update))
   assert_eq(scene.model(ui),1)
   assert(!scene.pointer(ui,260.0,10.0,update))
   assert(scene.after(ui,10,"scale") > 0)
   assert_eq(scene.advance(ui,9,update),0)
   assert_eq(scene.advance(ui,1,update),1)
   assert_eq(scene.model(ui),2)
   _ = scene.draw(ui,toolbar)
   assert_eq(ui["focus"],"")
}
