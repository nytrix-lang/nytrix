;; Native Vulkan oracle for the actual Engine preview snapshot, retarget,
;; compositing and export code. NY_LIVE_PREVIEW_EXPORT_PREFIX must be fresh.
use core
use core.common as common
use core.os (file_read)
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.engine.editor.preview as preview
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.math.physics.bvh as tri
use core.math.parse.img.png as png
use core.math.parse.img.exr as exr

def int W=320,H=180
def str PREFIX=common.env_trim("NY_LIVE_PREVIEW_EXPORT_PREFIX")
def bool ANIM=common.env_truthy("NY_LIVE_PREVIEW_ANIMATION")
assert(PREFIX.len>0,"fresh export prefix")
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Live preview native",0,false,false,1),"real Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"native backend")
def str path=ANIM ? "etc/labs/tests/code/probes/ui/fixtures/mesh-task-mixed-animated.gltf" : "etc/labs/tests/code/probes/ui/fixtures/light-prepass.gltf"
mut dict sc=scene.load_scene_path(path,"Live preview",0,0,0,0,0)
assert(is_dict(sc) && preview.has_live_parts(sc),"loaded traceable scene")

if ANIM { sc=scene.apply_gltf_animation(sc,0,0.0) }
def ptr bounds=preview.posed(sc,true)
assert(bounds,"posed source")
def int root=tri.BVH_ROOT
def f64 cx=(tri.read_f(bounds,root)+tri.read_f(bounds,root+3))*0.5
def f64 cy=(tri.read_f(bounds,root+1)+tri.read_f(bounds,root+4))*0.5
def f64 cz=(tri.read_f(bounds,root+2)+tri.read_f(bounds,root+5))*0.5
def f64 extent=max(tri.read_f(bounds,root+3)-tri.read_f(bounds,root),max(tri.read_f(bounds,root+4)-tri.read_f(bounds,root+1),tri.read_f(bounds,root+5)-tri.read_f(bounds,root+2)))
tri.destroy(bounds)
assert(extent>0.0,"nonempty bounds")
def f64 aspect=float(W)/float(H)
def list view=mat.mat4_look_at_xyz(cx,cy,cz+2.0*extent,cx,cy,cz,0.0,1.0,0.0)
def list initial=mat.mat4_mul(mat.mat4_perspective(0.65,aspect,extent*0.01,extent*10.0),view)
def list moved=mat.mat4_mul(mat.mat4_perspective(0.85,aspect,extent*0.01,extent*10.0),view)

fn contents(str path) str {
   def result=file_read(path)
   assert(is_ok(result),"export exists")
   unwrap(result)
}

@effects(all)
fn converge(dict target,list vp) {
   mut int n=0
   while !preview.snapshot_ready() && n<10000 {
      _=preview.advance(target,vp,aspect,false)
      n+=1
   }
   assert(preview.snapshot_ready(),"completed live snapshot")
}

@effects(all)
fn snapshot(str name) {
   def base=PREFIX+"-"+name
   assert(preview.save_snapshot(base+".png",false),"live PNG export")
   assert(preview.save_snapshot(base+".exr",true),"live EXR export")
   assert(!preview.save_snapshot(base+".png",false),"no overwrite")
   def p=png.decode(contents(base+".png")),e=exr.decode(contents(base+".exr"))
   assert(is_dict(p) && is_dict(e) && int(p.get("width"))==160 && int(e.get("width"))==160 && int(p.get("height"))==int(e.get("height")),"decoded PNG and linear EXR extents")
   print("ENGINE-LIVE-SNAPSHOT",name,p.get("width"),p.get("height"))
}

@effects(all)
fn capture(bool enabled) ptr {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin live composite")
   gfx.set_ortho_2d(0.0,float(W),float(H),0.0)
   gfx.set_unlit(true)
   def bool shown=preview.draw_live(0.0,0.0,float(W),float(H))
   assert(shown==enabled,"actual viewport switch")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit live composite")
   def fb=gfx.read_framebuffer()
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p,"actual RGBA readback")
   p
}

preview.set_live(true)
assert(preview.is_live() && !preview.snapshot_ready(),"live switch starts new history")
converge(sc,initial)
snapshot("initial")
def ptr first=capture(true)
_=preview.advance(sc,moved,aspect,false)
assert(!preview.snapshot_ready(),"camera move invalidates completed history")
assert(!preview.save_snapshot(PREFIX+"-stale.png",false),"cannot export partial camera history")
converge(sc,moved)
snapshot("camera")
assert(contents(PREFIX+"-initial.png")!=contents(PREFIX+"-camera.png"),"camera changes image")
mut str edited="geometry"

if ANIM {
   def int before=int(sc.get("geometry_revision",0))
   sc=scene.apply_gltf_animation(sc,0,0.6)
   assert(int(sc.get("geometry_revision",0))>before,"production animation publishes new geometry")
   edited="pose"
} else {
   def list parts=sc.get("parts",[])
   assert(parts.len>=2,"two visible source parts")
   def dict part=parts[0]
   part["visible"]=false
   preview.invalidate_geometry()
}

_=preview.advance(sc,moved,aspect,false)
assert(!preview.snapshot_ready(),"geometry or animation rejects history")
converge(sc,moved)
snapshot(edited)
assert(contents(PREFIX+"-camera.png")!=contents(PREFIX+"-"+edited+".png"),"edited target changes image")
def ptr changed=capture(true)
assert(memcmp(first,changed,W*H*4)!=0,"changed viewport pixels")
preview.set_live(false)
print("ENGINE-LIVE-SWITCH-OFF",preview.is_live(),preview.snapshot_ready())
assert(!preview.is_live(),"live switch disables viewport")
assert(!preview.snapshot_ready(),"live switch clears output")
def ptr disabled=capture(false)
assert(memcmp(disabled,changed,W*H*4)!=0,"live composite removed")
preview.set_live(true)
assert(preview.is_live() && !preview.snapshot_ready(),"re-enabled history starts empty")
converge(sc,moved)
snapshot("fresh")
assert(contents(PREFIX+"-fresh.png")==contents(PREFIX+"-"+edited+".png"),"restarted live PNG exactly equals retargeted history")
assert(contents(PREFIX+"-fresh.exr")==contents(PREFIX+"-"+edited+".exr"),"restarted live EXR exactly equals retargeted history")
def ptr fresh=capture(true)
assert(memcmp(fresh,changed,W*H*4)==0,"fresh and retargeted viewport pixels equal")
free(first,changed,disabled,fresh)
preview.release()
assert(scene.destroy_scene(sc),"scene release")
gfx.shutdown()
print("ENGINE-LIVE-PREVIEW-OK",edited)
