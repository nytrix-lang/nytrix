;; Run on a Vulkan device supporting VK_EXT_mesh_shader:
;; NY_UI_MESH_TASKS=1 NY_UI_MESH_TASK_MATERIALS=1 NY_UI_CLUSTER_DAG=1 NY_UI_MESH_SKIN=1
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_GLTF_AUTO_FIT=0 NY_TEX_MIPS=0
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.geometry.tasks as tasks
use core.math.parse.3d.meshopt as dag

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"glTF PBR task variants",0,false,false,1),"native Vulkan")
assert(tasks.available(),"VK_EXT_mesh_shader negotiated")
def vp=gfx.mat4_identity()

@effects(all)
fn capture(dict group,bool cull,int expected_dag,int expected_skin) ptr {
   def int before=tasks.dispatches()
   def int d=tasks.dag_dispatches()
   def int s=tasks.skin_dispatches()
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_view_proj(vp,cull)
   gfx.set_model_matrix(vp)
   gfx.set_cam_pos(0.0,0.0,3.0)
   gfx.set_env_tex(-1)
   gfx.set_env_spec_tex(-1)
   assert(scene.scene_fast_draw(group,vp),"production scene draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   print("DISPATCH",tasks.dispatches()-before,tasks.dag_dispatches()-d,tasks.skin_dispatches()-s)
   assert(tasks.dag_dispatches()==d+expected_dag && tasks.skin_dispatches()==s+expected_skin,"real variant dispatch")
   assert(tasks.dispatches()==before+expected_dag+expected_skin,"ineligible parts remain indexed")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   __ffi_untag_ptr(fb.get("data"))
}

fn compare(ptr a,ptr b,str label) {
   mut int colored=0
   mut int differences=0
   mut int worst=0
   for i in range(320*240) {
      if (load32(a,i*4)&0xffffff)!=0 { colored+=1 }
      if load32(a,i*4)!=load32(b,i*4) { differences+=1 }
      for c in range(4) { worst=max(worst,abs(int(load8(a,i*4+c))-int(load8(b,i*4+c)))) }
   }
   print(label,colored,differences,worst)
   assert(colored>1000,"nonempty PBR framebuffer")
   assert(memcmp(a,b,320*240*4)==0,label+" framebuffer parity")
}

def dict mixed=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/mesh-task-dag-pbr-mixed.gltf")
assert(is_dict(mixed) && int(mixed.get("gpu_parts_count",-1))==0,"mixed scene uses resident per-part route")
def list parts=mixed.get("parts",[])
assert(parts.len==2,"opaque and alpha-mask parts")
mut dict opaque={}
for p in parts {
   if (int(p.get("alpha_u32",0))&3)==0 { opaque=p }
}

def dict mesh=opaque.get("mesh",{})
def ptr graph=mesh.get("mesh_dag_data",0)
assert(graph && mesh.get("mesh_dag_task_data",0) && mesh.get("mesh_dag_material_safe",false),"certified loaded PBR DAG")
assert(dag.node_count(graph)>dag.root_count(graph),"real hierarchy")
mesh["mesh_dag_pixels"]=1000.0
def ptr base=__ffi_untag_ptr(capture(mixed,false,0,0))
def ptr root=__ffi_untag_ptr(capture(mixed,true,1,0))
compare(base,root,"PBR-DAG-ROOT")
assert(dag.cut_count(graph)==0,"GPU selected cut without CPU traversal")
mesh["mesh_dag_pixels"]=0.0
def ptr leaf=__ffi_untag_ptr(capture(mixed,true,1,0))
compare(base,leaf,"PBR-DAG-LEAVES")
free(base,root,leaf)
vk.wait_idle()
assert(scene.destroy_scene(mixed),"destroy mixed")
def dict skin=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/mesh-task-skin-pbr.gltf")
assert(is_dict(skin) && int(skin.get("skin_count",0))==1 && int(skin.get("anim_count",0))==1,"animated glTF")
def dict sp=skin.get("parts",[]).get(0,{})
assert(sp.get("mesh",{}).get("mesh_skin_task_data",0) && !sp.get("unlit",false),"loaded lit skin task resource")
assert(int(sp.get("normal_uv_set",-1))==1 && int(sp.get("emissive_uv_set",-1))==1,"loaded UV1 textures")
skin["anim_time_override"]=true
def dict bind_scene=scene.apply_gltf_animation(skin,0,0.0)
def ptr bind_cpu=__ffi_untag_ptr(capture(bind_scene,false,0,0))
def ptr bind_gpu=__ffi_untag_ptr(capture(bind_scene,true,0,1))
compare(bind_cpu,bind_gpu,"PBR-SKIN-BIND")
def dict moved_scene=scene.apply_gltf_animation(bind_scene,0,1.0)
def ptr moved_cpu=__ffi_untag_ptr(capture(moved_scene,false,0,0))
def ptr moved_gpu=__ffi_untag_ptr(capture(moved_scene,true,0,1))
compare(moved_cpu,moved_gpu,"PBR-SKIN-ANIMATED")
assert(memcmp(bind_cpu,moved_cpu,320*240*4)!=0,"animation changes pixels")
free(bind_cpu,bind_gpu,moved_cpu,moved_gpu)
vk.wait_idle()
assert(scene.destroy_scene(moved_scene),"destroy skin")

;; A single loaded scene must mix rigid LOD, the opaque skinned path and
;; an indexed alpha mask, with stable resource/descriptor state between them.
def dict combined=scene.load_scene_path("etc/labs/tests/code/probes/ui/fixtures/mesh-task-mixed-animated.gltf")
assert(combined.get("parts",[]).len==3 && int(combined.get("skin_count",0))==1 &&
   int(combined.get("anim_count",0))==1,"combined rigid, masked and skinned scene")
mut int dag_parts=0
mut int skin_parts=0
mut int mask_parts=0
for part in combined.get("parts",[]) {
   def dict m=part.get("mesh",{})
   if int(part.get("skin_idx",-1))>=0 {
      assert(m.get("mesh_skin_task_data",0),"combined animated part retained skin resource")
      skin_parts+=1
   } elif (int(part.get("alpha_u32",0))&3)==0 {
      assert(m.get("mesh_dag_task_data",0) && m.get("mesh_dag_material_safe",false),"combined rigid part retained DAG resource")
      m["mesh_dag_pixels"]=1000.0
      dag_parts+=1
   } else { mask_parts+=1 }
}

assert(dag_parts==1 && skin_parts==1 && mask_parts==1,"three separate routing classes")
combined["anim_time_override"]=true
def dict combined_bind=scene.apply_gltf_animation(combined,0,0.0)
def ptr combined_bind_cpu=__ffi_untag_ptr(capture(combined_bind,false,0,0))
def ptr combined_bind_gpu=__ffi_untag_ptr(capture(combined_bind,true,1,1))
compare(combined_bind_cpu,combined_bind_gpu,"PBR-MIXED-BIND")
def dict combined_moved=scene.apply_gltf_animation(combined_bind,0,1.0)
def ptr combined_moved_cpu=__ffi_untag_ptr(capture(combined_moved,false,0,0))
def ptr combined_moved_gpu=__ffi_untag_ptr(capture(combined_moved,true,1,1))
compare(combined_moved_cpu,combined_moved_gpu,"PBR-MIXED-ANIMATED")
assert(memcmp(combined_bind_cpu,combined_moved_cpu,320*240*4)!=0,"combined skin animation changes pixels")
free(combined_bind_cpu,combined_bind_gpu,combined_moved_cpu,combined_moved_gpu)
vk.wait_idle()
assert(scene.destroy_scene(combined_moved),"destroy combined scene")
gfx.shutdown()
print("VULKAN-GLTF-MESH-MATERIAL-VARIANTS-OK")
