;; Drive the real Engine layer update loop; export the same live job that
;; the Bucket Inspector displays. Set NY_LIVE_PREVIEW_EXPORT_PREFIX to a
;; fresh writable filename prefix and load light-prepass.gltf or a skinned model.
use core
use core.common as common
use core.os (file_read)
use core.os.render as gfx
use core.os.render.window as win
use core.os.render.viewer.engine.runtime as engine
use core.os.render.viewer.engine.editor.preview as preview
use core.os.render.viewer.graphics.scene.identity as scenes
use core.math.parse.img.png as png
use core.math.parse.img.exr as exr

def str PREFIX=common.env_trim("NY_LIVE_PREVIEW_EXPORT_PREFIX")
def bool ANIM=common.env_truthy("NY_LIVE_PREVIEW_ANIMATION")
assert(PREFIX.len>0,"fresh export prefix")
mut int stage=0
mut int updates=0
mut str edited=""

fn contents(str path) str {
   def result=file_read(path)
   assert(is_ok(result),"export exists")
   unwrap(result)
}

fn snapshot(str name) {
   def base=PREFIX+"-"+name
   assert(preview.snapshot_ready(),"completed live snapshot")
   assert(preview.save_snapshot(base+".png",false),"live PNG export")
   assert(preview.save_snapshot(base+".exr",true),"live EXR export")
   assert(!preview.save_snapshot(base+".png",false),"no overwrite")
   def p=png.decode(contents(base+".png")),e=exr.decode(contents(base+".exr"))
   assert(is_dict(p) && is_dict(e) && p.get("width")==160 && e.get("width")==160 && p.get("height")==e.get("height"),"decoded PNG and linear EXR extents")
   print("ENGINE-LIVE-SNAPSHOT",name,p.get("width"),p.get("height"))
}

@effects(all)
fn drive(any dt) {
   updates+=1
   assert(updates<12000,"live viewport failed to converge")
   if stage==0 {
      assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"native Vulkan")
      if !is_dict(scenes.active_scene) || !preview.has_live_parts(scenes.active_scene) { return }
      if ANIM { engine.exec_cmd("anim 0") engine.exec_cmd("anim seek 0") }
      engine.exec_cmd("livegi on")
      assert(preview.is_live() && !preview.snapshot_ready(),"live switch starts new history")
      stage=1
   } elif stage==1 && preview.snapshot_ready() {
      snapshot("initial")
      engine.exec_cmd("fov 52")
      stage=2
   } elif stage==2 && !preview.snapshot_ready() {
      assert(!preview.snapshot_ready(),"camera move invalidates completed history")
      assert(!preview.save_snapshot(PREFIX+"-stale.png",false),"cannot export partial camera history")
      stage=3
   } elif stage==3 && preview.snapshot_ready() {
      snapshot("camera")
      assert(contents(PREFIX+"-initial.png")!=contents(PREFIX+"-camera.png"),"camera changes image")
      if ANIM {
         engine.exec_cmd("anim seek 0.6")
         edited="pose"
      } else {
         ;; A visible-part edit exercises the same production snapshot and
         ;; invalidation hook used for editor geometry changes.
         def parts=scenes.active_scene.get("parts",[])
         assert(parts.len>=2,"two visible source parts")
         parts[0]["visible"]=false
         preview.invalidate_geometry()
         edited="geometry"
      }
      stage=4
   } elif stage==4 {
      assert(!preview.snapshot_ready(),"geometry or animation rejects history")
      stage=5
   } elif stage==5 && preview.snapshot_ready() {
      snapshot(edited)
      assert(contents(PREFIX+"-camera.png")!=contents(PREFIX+"-"+edited+".png"),"edited target changes image")
      engine.exec_cmd("livegi")
      assert(!preview.is_live() && !preview.snapshot_ready(),"live switch clears output")
      engine.exec_cmd("livegi on")
      assert(preview.is_live() && !preview.snapshot_ready(),"re-enabled history starts empty")
      stage=6
   } elif stage==6 && preview.snapshot_ready() {
      snapshot("fresh")
      assert(contents(PREFIX+"-fresh.png")==contents(PREFIX+"-"+edited+".png"),"restarted live PNG exactly equals retargeted history")
      assert(contents(PREFIX+"-fresh.exr")==contents(PREFIX+"-"+edited+".exr"),"restarted live EXR exactly equals retargeted history")
      engine.exec_cmd("livegi")
      print("ENGINE-LIVE-PREVIEW-OK",edited,"updates",updates)
      stage=7
      _=win.set_should_close(gfx.get_active_window(),true)
   }
}

def cfg=engine.from_env()
cfg["collection"]="etc/assets/models"
cfg["layers"]=[{"name":"LivePreviewOracle","on_update":drive}]
def app=engine.create(cfg)
engine.startup(app)
_=engine.maybe_run(app)
engine.run(app)
assert(stage==7,"Engine reached completed history gate")
