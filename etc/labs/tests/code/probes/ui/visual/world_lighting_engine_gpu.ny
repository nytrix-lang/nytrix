;; Native Vulkan through the production Engine scene loader, distance editor,
;; atlas binding and grouped PBR material. Fixtures have identical geometry,
;; UV0 and material properties; only TEXCOORD_1 differs.
;; Run with NY_GLTF_AUTO_FIT=0: camera and mirror positions use authored units.
use core
use core.os (exit)
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk.renderer as vk
use core.os.render.viewer.engine.editor.inspect.distance as detail
use core.os.render.viewer.graphics.world.lightmap as imported

def int W=320,H=240
def str path="etc/labs/tests/code/probes/ui/fixtures/world-light-room"
assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(W,H,"Authored world light Engine",0,false,false,1),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real hardware")
def ident=mat.mat4_identity()
def projection=mat.mat4_perspective(0.9,float(W)/float(H),0.1,100.0)
def view=mat.mat4_look_at_into_xyz(-5.0,5.0,6.0,0.0,1.0,0.0,0.0,1.0,0.0,mat.mat4_identity())
def vp=mat.mat4_mul_into(projection,view,mat.mat4_identity())

fn frame(dict asset,bool enabled=true) ptr {
   assert(gfx.begin_frame_clear(0xff171b24),"begin frame")
   gfx.set_view_proj(vp)
   gfx.set_model_matrix(ident)
   gfx.set_cam_pos(-5.0,5.0,6.0)
   gfx.set_env_tex(-1)
   gfx.set_env_spec_tex(-1)
   assert(vk.configure_lighting(vp,false,false,0.0,0.0,-1.0,0,0,0.0,0.0,1.0,-1.0,1.0,1.0,1.0,false,false,0.0,false),"isolated reflections")
   detail.bind_irradiance(ident,enabled)
   def bool fast=scene.scene_fast_draw(asset,ident)
   if !fast { assert(gfx.draw_mesh_group(asset),"Engine grouped material draw") }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width"))==W && int(fb.get("height"))==H,"real GPU readback")
   gfx._snapshot_data_ptr(fb.get("data"))
}

fn changed(ptr a,ptr b) int {
   assert(a && b,"readback pointers")
   mut int n=0
   for i in range(W*H) {
      if (load32(a,4*i)&0xffffff)!=(load32(b,4*i)&0xffffff) { n+=1 }
   }
   n
}

fn activate(dict asset,str mode) {
   assert(detail.set_world_light(mode),"select "+mode)
   detail.apply(asset)
   print("ENGINE-WORLD-MODE",mode,detail.world_light_status(),detail.status)
   assert(detail.uses_irradiance(),"bound Engine atlas "+mode)
}

def dict asset=scene.load_scene_path(path+".gltf")
assert(is_dict(asset) && asset.get("gltf_data",0),"real imported glTF")
assert(!asset.get("fit_applied",false),"set NY_GLTF_AUTO_FIT=0 for the authored-unit camera")
def authored=imported.load(asset.get("gltf_data",{}))
assert(authored.get("present",false) && authored.get("error","")=="" &&
   int(authored.get("primitive_count",0))==4 && int(authored.get("format",0))==43,
   "authored UV2 sRGB image and accessors imported")
def ptr unlit=frame(asset,false)
activate(asset,"lightmap")
def ptr lightmap=frame(asset)
assert(changed(unlit,lightmap)>200,"UV2 image illuminates actual PBR material")
detail.release()
assert(scene.destroy_scene(asset),"release first scene")
def dict flipped=scene.load_scene_path(path+"-uv2-flipped.gltf")
assert(is_dict(flipped) && flipped.get("gltf_data",0),"flipped UV2 asset")
print("ENGINE-WORLD-FIT",flipped.get("fit_scale",0.0),flipped.get("fit_world_min",[]),flipped.get("fit_world_max",[]),
   flipped.get("fit_applied",false),flipped.get("parts_model_baked",false),flipped.get("gpu_model_baked",false))
def ptr flipped_off=frame(flipped,false)
assert(changed(unlit,flipped_off)==0,"UV2 alone has no effect with lightmap disabled")
activate(flipped,"lightmap")
def ptr flipped_on=frame(flipped)
def int uv_changed=changed(lightmap,flipped_on)
assert(uv_changed>200,"only changing authored UV2 changes PBR lightmap pixels")
print("ENGINE-WORLD-UV2-PIXELS",uv_changed)
free(unlit,lightmap,flipped_off,flipped_on)
activate(flipped,"probes")
_=detail.refresh_irradiance(flipped,-2.0,3.0,2.0,25.0,H,ident)
def ptr probe_a=frame(flipped)
def ptr probe_off=frame(flipped,false)
print("ENGINE-WORLD-PROBE-OFF-DIFF",changed(probe_a,probe_off))
free(probe_off)
assert(detail.refresh_irradiance(flipped,2.0,3.0,2.0,25.0,H,ident),"live camera scroll")
def ptr probe_b=frame(flipped)
assert(detail.refresh_irradiance(flipped,-2.0,3.0,2.0,25.0,H,ident),"live camera return")
def ptr probe_return=frame(flipped)
def int scroll_changed=changed(probe_a,probe_b)
def int scroll_restore=changed(probe_a,probe_return)
print("ENGINE-WORLD-CLIPMAP-PIXELS",scroll_changed,"restored mismatch",scroll_restore)
assert(scroll_changed>0 && scroll_restore==0,"camera scroll changes and restores exact pixels")
free(probe_a,probe_b,probe_return)
activate(flipped,"off")
_=detail.refresh_irradiance(flipped,-5.0,5.0,6.0,55.0,H,ident)
def ptr base=frame(flipped)
activate(flipped,"planar")
assert(detail.refresh_irradiance(flipped,-5.0,5.0,6.0,55.0,H,ident),"live reflected camera capture")
def ptr planar=frame(flipped)
def int planar_changed=changed(base,planar)
assert(planar_changed>100,"captured planar reflection reaches PBR pixels")
assert(detail.refresh_irradiance(flipped,5.0,5.0,6.0,55.0,H,ident),"mirror recapture on camera movement")
def ptr planar_moved=frame(flipped)
assert(changed(planar,planar_moved)>100,"mirror camera changes reflected radiance")
assert(detail.refresh_irradiance(flipped,-5.0,5.0,6.0,55.0,H,ident),"return mirror camera")
def ptr planar_restored=frame(flipped)
assert(changed(planar,planar_restored)==0,"mirror camera restores exact pixels")
print("ENGINE-WORLD-PLANAR-PIXELS",planar_changed,changed(planar,planar_moved))
activate(flipped,"specular")
_=detail.refresh_irradiance(flipped,-5.0,5.0,6.0,55.0,H,ident)
def ptr probes=frame(flipped)
def int specular_changed=changed(base,probes)
assert(specular_changed>100 && changed(planar,probes)>100,"captured specular probe radiance reaches PBR pixels")
print("ENGINE-WORLD-SPECULAR-PIXELS",specular_changed)
free(base,planar,planar_moved,planar_restored,probes)

;; A material edit must disable the old static cache before the next draw,
;; then rebuild from the currently published material record.
def edited=scene.scene_apply_material_tweak(flipped,0,[0.3,0.2,0.8,1.0],0.93,0.13)
assert(detail.sync_scene(edited) && !detail.uses_irradiance(),"material revision disables stale cache")
detail.apply(edited)
assert(detail.uses_irradiance() && !detail.sync_scene(edited),"material rebake commits current snapshot")
print("ENGINE-WORLD-MATERIAL-INVALIDATION-OK")
detail.release()
assert(scene.destroy_scene(edited),"release final scene")
gfx.shutdown()
print("ENGINE-WORLD-ALL-GPU-OK")
exit(0)
