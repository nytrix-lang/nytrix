;; Explicit static glTF CPU-group route; native indexed and task/mesh draws
;; use the identical loaded material slab and resident vertex/index buffers.
;; NY_UI_CLUSTER_DAG=1 NY_UI_MESH_TASKS=1
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.geometry.tasks as tasks
use core.math.parse.3d.meshopt as dag

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"glTF GPU hierarchy",0,false,false,1),"Vulkan window")
assert(tasks.available(),"task mesh device")
def dict sc=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/mesh-task-dag.gltf")
assert(is_dict(sc) && int(sc.get("gpu_parts_count",-1))==0,"opt-in resident per-part scene path")
def list parts=sc.get("parts",[])
def dict part=parts.get(0,{})
def dict mesh=part.get("mesh",{})
assert(parts.len==1 && mesh.get("mesh_dag_scene",false) && mesh.get("mesh_dag_task_data",0),"loaded primitive has GPU hierarchy")
def list identity=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]

;; The scene loader applies its fit transform to static part models. Undo
;; that scale and translation in VP to exercise the known mixed-cut budget.
def list model=part.get("model",[])
def f64 s=float(model.get(0,1.0))
assert(s>0.0 && float(model.get(5,0.0))==s && float(model.get(10,0.0))==s,"fixture fit transform")
def list vp=[1.0/s,0.0,0.0,0.0,0.0,1.0/s,0.0,0.0,0.0,0.0,1.0/s,0.0,
   -float(model.get(12,0.0))/s,-float(model.get(13,0.0))/s,-float(model.get(14,0.0))/s,1.0]

@effects(all)
fn capture(dict group,list projection,bool task) ptr {
   def int before=tasks.dag_dispatches()
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   assert(gfx.set_view_proj(projection,task),"projection")
   gfx.set_model_matrix(gfx.mat4_identity())
   assert(gfx.draw_mesh_group(group),"group draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   assert(tasks.dag_dispatches()==before+(task?1:0),"actual task or native fallback selection")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   __ffi_untag_ptr(fb.get("data"))
}

mesh["mesh_dag_pixels"]=48.0
def ptr indexed=__ffi_untag_ptr(capture(sc,vp,false))
def ptr mixed=__ffi_untag_ptr(capture(sc,vp,true))
assert(memcmp(indexed,mixed,320*240*4)==0,"loaded material and geometry parity")
assert(dag.cut_count(mesh.get("mesh_dag_data"))==0,"GPU-only selection")
free(indexed,mixed)
mesh["mesh_dag_debug"]=true
mesh["vc_mode"]=1
def ptr levels=__ffi_untag_ptr(capture(sc,vp,true))
assert(load32(levels,(120*320+130)*4)==0xff00ff00 && load32(levels,(120*320+200)*4)==0xff0000ff,"GPU mixed hierarchy colors through loaded glTF")
free(levels)
mesh["mesh_dag_pixels"]=1000.0
def ptr root=__ffi_untag_ptr(capture(sc,vp,true))
assert(load32(root,(120*320+130)*4)==0xffff0000 && load32(root,(120*320+200)*4)==0xffff0000,"GPU root through loaded glTF")
free(root)
vk.wait_idle()
assert(scene.destroy_scene(sc),"scene destruction")
gfx.shutdown()
print("VULKAN-GLTF-CLUSTER-DAG-OK")
