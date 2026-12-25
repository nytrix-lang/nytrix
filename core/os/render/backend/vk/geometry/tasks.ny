;; Optional Vulkan task/mesh graphics path for immutable triangle meshes.
;; All upload data and descriptor sets are owned by the mesh; no frame-time
;; allocation or CPU meshlet traversal is required.
module core.os.render.backend.vk.geometry.tasks(probe,enable,available,generation,upload,upload_dag,upload_skin,release,shutdown,record,record_variant,dispatches,dag_dispatches,skin_dispatches,prepass_worthwhile,depth_release_idle,depth_rebuild_idle,general,skin_wanted)
use core
use core.common as common
use core.str as text
use core.os.path as ospath
use core.os.ffi (cstr)
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state
use core.os.render.backend.vk.pipeline (create_shader_module_from_source)
use core.os.render.backend.vk.buffers (mapped_commands)
use core.os.render.viewer.geometry.meshlets as meshlets
use core.os.render.viewer.visibility.hiz as hiz
use core.os.render.backend.vk.depth as current_depth
use core.math.parse.3d.meshopt as dag

def int _task_mesh=192
def int _shader_stages=208
def int _task_batch=32
mut int _limit=0
mut int _generation=0
mut int _dispatches=0
mut any _draw_proc=0
mut ?handle _dsl=0
mut ?handle _layout=0
mut ?handle _pipe=0
mut ?handle _pipe_nocull=0

;; Optional same-command-buffer HZB task variant. The original task/mesh
;; pipeline is retained as a strict fallback whenever depth cannot be reused.
mut ?handle _hiz_layout=0
mut ?handle _hiz_pipe=0
mut ?handle _hiz_pipe_nocull=0

;; Generation doubles as an attempt guard, even when shader/layout creation
;; failed. The resize owner retires the old generation at device idle.
mut int _hiz_depth_generation= -1
mut bool _hiz_requested=false
mut int _hiz_access_generation=-1
mut int _hiz_access_frame=-1
mut ptr _scratch=0
mut ptr _resources=0
mut bool _attempted=false

;; Variant draw data is snapshotted per command in a bounded coherent ring.
;; Dynamic storage offsets keep each pose and pixel budget immutable until
;; that frame slot's fence is waited at the next reuse.
;; 16-byte header, up to 256 mat4 joints, and 256-byte alignment.
def int _variant_stride=16640
def int _variant_slots=64
mut ?handle _variant_dsl=0
mut ?handle _variant_layout=0
mut ?handle _variant_pool=0
mut ?handle _variant_set=0
mut ptr _variant_ring=0
mut ?handle _dag_pipe=0
mut ?handle _dag_pipe_nocull=0
mut ?handle _dag_hiz_layout=0
mut ?handle _dag_hiz_pipe=0
mut ?handle _dag_hiz_pipe_nocull=0
mut int _dag_hiz_depth_generation=-1
mut bool _dag_hiz_requested=false
mut ?handle _skin_pipe=0
mut ?handle _skin_pipe_nocull=0
mut int _variant_serial=-1
mut int _variant_used=0
mut bool _variant_attempted=false
mut bool _dag_attempted=false
mut bool _skin_attempted=false
mut int _dag_dispatches=0
mut int _skin_dispatches=0
mut bool _profile_draw=false
mut int _profile_samples=0
mut int _profile_setup_ns=0
mut int _profile_bind_ns=0
mut int _profile_push_ns=0
mut int _profile_dispatch_ns=0

fn _note_draw_profile(int t0,int t1,int t2,int t3) {
   def int t4=ticks()
   _profile_samples+=1
   _profile_setup_ns+=t1-t0
   _profile_bind_ns+=t2-t1
   _profile_push_ns+=t3-t2
   _profile_dispatch_ns+=t4-t3
   if _profile_samples==32 {
      print("[mesh-task:cpu] samples",_profile_samples,"setup_ns",_profile_setup_ns,"bind_ns",_profile_bind_ns,"push_ns",_profile_push_ns,"dispatch_ns",_profile_dispatch_ns)
      _profile_samples=0 _profile_setup_ns=0 _profile_bind_ns=0 _profile_push_ns=0 _profile_dispatch_ns=0
   }
}

fn _bind_task_pipeline(any cb,?handle pipe) {
   ;; The renderer's ordinary binding cache tracks the actual graphics
   ;; pipeline. It is reset at every command buffer/render-pass boundary.
   if _last_bound_pipe!=pipe {
      cmd_bind_pipeline(cb,0,pipe)
      _last_bound_pipe=pipe
      _pipeline_bind_count+=1
   }
}

fn probe(any pd,int instance_api) int {
   "Check extension advertisement, Vulkan 1.2, both feature bits and output/workgroup limits before adding the device feature chain."
   ;; Skinned meshes use the task path by default (NY_UI_MESH_SKIN=0 opts
   ;; out); the general static-mesh task draws stay behind NY_UI_MESH_TASKS.
   if !pd || instance_api<0x00402000 || !(common.env_truthy("NY_UI_MESH_TASKS") || skin_wanted()) { return 0 }
   def ptr tmp=zalloc(1280)
   if !tmp { return 0 }
   defer { free(tmp) }
   if enumerate_device_extension_properties(pd,tmp,0)!=0 { return 0 }
   def int n=load32(tmp,0)
   if n<1 || n>4096 { return 0 }
   def ptr ext=zalloc(n*260)
   if !ext { return 0 }
   defer { free(ext) }
   if enumerate_device_extension_properties(pd,tmp,ext)!=0 { return 0 }
   def ptr name=cstr("VK_EXT_mesh_shader")
   mut bool found=false
   for i in range(int(load32(tmp,0))) {
      if memcmp(ptr_add(ext,i*260),name,19)==0 { found=true break }
   }
   if !found { return 0 }
   get_physical_device_properties(pd,tmp)
   if load32(tmp,0)<0x00402000 { return 0 }
   memset(tmp,0,1280)
   def ptr p=ptr_add(tmp,896)
   store32(tmp,1000059001,0) ;; VkPhysicalDeviceProperties2
   store64_h(tmp,p,8)
   store32(p,1000328001,0) ;; VkPhysicalDeviceMeshShaderPropertiesEXT
   get_physical_device_properties2(pd,tmp)
   if load32(p,32)<_task_batch || load32(p,36)<_task_batch || load32(p,48)<128 ||
   load32(p,52)<132 || load32(p,56)<260 ||
   load32(p,60)<_task_batch || load32(p,64)<_task_batch || load32(p,76)<64 || load32(p,80)<64 ||
   load32(p,96)<128 || load32(p,100)<32768 || load32(p,104)<32896 || load32(p,108)<23 ||
   load32(p,112)<256 || load32(p,116)<128 { return 0 }
   def int limit=min(int(load32(p,16)),int(load32(p,20)))
   memset(tmp,0,1280)
   store32(tmp,1000059000,0) ;; VkPhysicalDeviceFeatures2
   store64_h(tmp,p,8)
   store32(p,1000328000,0)
   get_physical_device_features2(pd,tmp)
   if load32(p,16)==0 || load32(p,20)==0 { return 0 }
   min(limit,65535)
}

fn enable(int limit) {
   _limit=0
   _draw_proc=0
   if limit>0 && _device {
      _draw_proc=device_proc_addr(_device,"vkCmdDrawMeshTasksEXT")
      if _draw_proc { _limit=limit }
   }
   _generation+=1
   _dispatches=0
   _profile_draw=common.env_truthy("NY_UI_MESH_TASK_PROFILE")
   _profile_samples=0 _profile_setup_ns=0 _profile_bind_ns=0 _profile_push_ns=0 _profile_dispatch_ns=0
}

fn available() bool { _limit>0 && bool(_draw_proc) && bool(_device) }

fn skin_wanted() bool { common.env_toggle("NY_UI_MESH_SKIN",true) }

;; Task draws for ordinary static meshes: only when asked for explicitly.
fn general() bool { available() && common.env_truthy("NY_UI_MESH_TASKS") }

fn generation() int { _generation }

fn dispatches() int { _dispatches }

fn dag_dispatches() int { _dag_dispatches }

fn skin_dispatches() int { _skin_dispatches }

fn prepass_worthwhile(ptr p,int gen) bool {
   ;; Only the already opt-in static task path can bypass a CPU meshlet scan.
   ;; A conservative large-mesh threshold avoids extra task dispatch on small
   ;; depth prepasses when no prior pyramid is reusable.
   p && gen==_generation && load32(p,40)==0 && load32(p,32)>=128
}

fn _source(str name) str {
   def dir=common.env_trim("NY_UI_SHADER_DIR")
   def path=dir.len>0 ? ospath.join(dir,name) : ospath.resolve_repo_asset("etc/assets/shaders/"+name)
   def res=file_read(path)
   if is_ok(res) && is_str(unwrap(res)) { return unwrap(res) }
   ""
}

fn _make_pipeline(?handle task,?handle mesh,bool nocull,?handle layout_override=0) ?handle {
   def ptr slab=zalloc(176)
   if !slab { return 0 }
   defer { free(slab) }
   strcpy(slab,"main")
   def a=VkPipelineShaderStageCreateInfo(64,task,slab)
   def b=VkPipelineShaderStageCreateInfo(128,mesh,slab)
   def c=VkPipelineShaderStageCreateInfo(16,_frag_module,slab)
   memcpy(slab+16,a,48) memcpy(slab+64,b,48) memcpy(slab+112,c,48)
   free(a,b,c)
   def vp=VkPipelineViewportStateCreateInfo(1,0,1,0)
   def rs=VkPipelineRasterizationStateCreateInfo(0,0,0,nocull ? 0 : 2,0,0,0.0,0.0,0.0,1.0)
   def ms=VkPipelineMultisampleStateCreateInfo(_cfg_msaa,0,0.0,0,0,0)
   def compare=common.env_truthy("NYTRIX_VK_REVERSE_Z") ? 6 : 3
   def dss=VkPipelineDepthStencilStateCreateInfo(1,1,compare,0,0,0,0,0.0,1.0)
   def cba=VkPipelineColorBlendAttachmentState(0,1,7,0,1,7,0,15)
   def blend=VkPipelineColorBlendStateCreateInfo(0,0,1,cba,0)
   store32(slab,0,0) store32(slab,1,4) store32(slab,2,8)
   ;; Stage names must remain intact until create returns.
   strcpy(slab+160,"main")
   store64_h(slab,slab+160,16+32)
   store64_h(slab,slab+160,64+32)
   store64_h(slab,slab+160,112+32)
   def ds=VkPipelineDynamicStateCreateInfo(3,slab)
   ;; Mesh pipelines must omit vertex input and input assembly.
   def ci=VkGraphicsPipelineCreateInfo(3,slab+16,0,0,0,vp,rs,ms,dss,blend,ds,
      layout_override ? layout_override : _layout,_render_pass,0,0,-1)
   def result=create_graphics_pipelines(_device,0,1,ci,0,slab+168)
   def out=result==0 ? load64_h(slab,168) : 0
   free(ci,ds,blend,cba,dss,ms,rs,vp)
   out
}

fn depth_release_idle() {
   "Retire only depth-dependent pipelines at the renderer's device-idle resize or shutdown boundary. Keep uploaded mesh resources and base task pipelines."
   current_depth.set_task_access(false)
   if _dag_hiz_pipe { destroy_pipeline(_device,_dag_hiz_pipe,0) _dag_hiz_pipe=0 }
   if _dag_hiz_pipe_nocull { destroy_pipeline(_device,_dag_hiz_pipe_nocull,0) _dag_hiz_pipe_nocull=0 }
   if _dag_hiz_layout { destroy_pipeline_layout(_device,_dag_hiz_layout,0) _dag_hiz_layout=0 }
   if _hiz_pipe { destroy_pipeline(_device,_hiz_pipe,0) _hiz_pipe=0 }
   if _hiz_pipe_nocull { destroy_pipeline(_device,_hiz_pipe_nocull,0) _hiz_pipe_nocull=0 }
   if _hiz_layout { destroy_pipeline_layout(_device,_hiz_layout,0) _hiz_layout=0 }
   _hiz_depth_generation=-1 _dag_hiz_depth_generation=-1
   _hiz_access_generation=-1 _hiz_access_frame=-1
}

fn _hiz_request_pending(bool hierarchy) bool {
   hierarchy ? _dag_hiz_requested : _hiz_requested
}

fn depth_rebuild_idle() {
   "Restore previously requested depth variants before the first capture of a resized framebuffer."
   if _hiz_request_pending(false) { _=_ensure_hiz_pipeline() }
   if _hiz_request_pending(true) { _=_ensure_dag_hiz_pipeline() }
}

fn _release_variant() {
   if _dag_pipe { destroy_pipeline(_device,_dag_pipe,0) _dag_pipe=0 }
   if _dag_pipe_nocull { destroy_pipeline(_device,_dag_pipe_nocull,0) _dag_pipe_nocull=0 }
   if _skin_pipe { destroy_pipeline(_device,_skin_pipe,0) _skin_pipe=0 }
   if _skin_pipe_nocull { destroy_pipeline(_device,_skin_pipe_nocull,0) _skin_pipe_nocull=0 }
   if _variant_pool { destroy_descriptor_pool(_device,_variant_pool,0) _variant_pool=0 }
   _variant_set=0
   if _variant_ring {
      def mem=load64_h(_variant_ring,8)
      unmap_memory(_device,mem)
      destroy_buffer(_device,load64_h(_variant_ring,0),0)
      free_memory(_device,mem,0)
      free(_variant_ring)
      _variant_ring=0
   }
   if _variant_layout { destroy_pipeline_layout(_device,_variant_layout,0) _variant_layout=0 }
   if _variant_dsl { destroy_descriptor_set_layout(_device,_variant_dsl,0) _variant_dsl=0 }
   _variant_serial=-1 _variant_used=0
   _variant_attempted=false _dag_attempted=false _skin_attempted=false
   _dag_dispatches=0 _skin_dispatches=0
}

fn _release_pipeline() {
   depth_release_idle()
   _hiz_requested=false _dag_hiz_requested=false
   _release_variant()
   if _pipe { destroy_pipeline(_device,_pipe,0) _pipe=0 }
   if _pipe_nocull { destroy_pipeline(_device,_pipe_nocull,0) _pipe_nocull=0 }
   if _layout { destroy_pipeline_layout(_device,_layout,0) _layout=0 }
   if _dsl { destroy_descriptor_set_layout(_device,_dsl,0) _dsl=0 }
   if _scratch { free(_scratch) _scratch=0 }
}

fn _init_layout(?handle task,?handle mesh) bool {
   def ptr tmp=zalloc(64)
   if !tmp { return false }
   defer { free(tmp) }
   def ptr binding=zalloc(48)
   if !binding { return false }
   for i in range(2) {
      store32(binding,i,i*24) store32(binding,7,i*24+4)
      store32(binding,1,i*24+8) store32(binding,_task_mesh,i*24+12)
   }
   def di=VkDescriptorSetLayoutCreateInfo(2,binding)
   def result=create_descriptor_set_layout(_device,di,0,tmp+48)
   free(di,binding)
   if result!=0 { return false }
   _dsl=load64_h(tmp,48)
   store64_h(tmp,_descriptor_set_layout,0)
   store64_h(tmp,_descriptor_set_layout_ubo,8)
   store64_h(tmp,_dsl,16)
   store32(tmp,_shader_stages,24) store32(tmp,0,28) store32(tmp,256,32)
   def ci=VkPipelineLayoutCreateInfo(3,tmp,1,tmp+24)
   def layout_result=create_pipeline_layout(_device,ci,0,tmp+48)
   free(ci)
   if layout_result!=0 { _release_pipeline() return false }
   _layout=load64_h(tmp,48)
   _pipe=_make_pipeline(task,mesh,false)
   _pipe_nocull=_make_pipeline(task,mesh,true)
   _scratch=zalloc(48)
   if !_pipe || !_pipe_nocull || !_scratch { _release_pipeline() return false }
   true
}

fn _ensure_pipeline() bool {
   if _pipe && _pipe_nocull { return true }
   if _attempted || !available() || !_descriptor_set_layout || !_descriptor_set_layout_ubo || !_frag_module || !_render_pass { return false }
   _attempted=true
   def ts=_source("meshlet.task.glsl")
   def ms=_source("meshlet.mesh.glsl")
   if ts.len==0 || ms.len==0 { return false }
   def task=create_shader_module_from_source(ts,"task")
   if !task { return false }
   def mesh=create_shader_module_from_source(ms,"mesh")
   if !mesh { destroy_shader_module(_device,task,0) return false }
   def ok=_init_layout(task,mesh)
   destroy_shader_module(_device,mesh,0)
   destroy_shader_module(_device,task,0)
   ok
}

fn _hiz_shader_defines(str source,bool cone=false) str {
   mut str flags="#extension GL_EXT_mesh_shader : require"
   if common.env_truthy("NYTRIX_VK_REVERSE_Z") { flags+="\n#define NY_VK_REVERSE_Z 1" }
   if common.env_truthy("NYTRIX_VK_SUBPIXEL_CULL") { flags+="\n#define HIZ_SAMPLE_FREE 1" }
   if common.env_truthy("NYTRIX_VK_HIZ_STATS") { flags+="\n#define HIZ_STATS 1" }
   if cone { flags+="\n#define HIZ_CONE_BACKFACE 1" }
   source.replace("#extension GL_EXT_mesh_shader : require",flags)
}

fn _hiz_can_claim(int generation,int attempted,bool resident) bool {
   generation>=0 && attempted!=generation && !resident
}

fn _hiz_attempt_pending(int generation,bool hierarchy) bool {
   if hierarchy {
      return _hiz_can_claim(generation,_dag_hiz_depth_generation,
         bool(_dag_hiz_layout || _dag_hiz_pipe || _dag_hiz_pipe_nocull))
   }
   _hiz_can_claim(generation,_hiz_depth_generation,bool(_hiz_layout || _hiz_pipe || _hiz_pipe_nocull))
}

fn _claim_hiz_attempt(int generation,bool hierarchy) bool {
   ;; A failure costs at most one attempt per depth generation. If an old
   ;; pipeline is still resident, never destroy it from an upload/draw;
   ;; wait for the renderer's explicit idle retirement instead.
   if !_hiz_attempt_pending(generation,hierarchy) { return false }
   if hierarchy {
      _dag_hiz_requested=true
      _dag_hiz_depth_generation=generation
   } else {
      _hiz_requested=true
      _hiz_depth_generation=generation
   }
   true
}

fn _enable_hiz_access(int generation) {
   if _hiz_access_generation==generation { return }
   _hiz_access_generation=generation
   ;; Lazy upload may occur after a depth capture was recorded without
   ;; the task-read barrier. Do not consume any depth in that frame.
   _hiz_access_frame=frame_open() ? int(_total_frames) : -1
   current_depth.set_task_access(true)
}

fn _hiz_access_ready(int generation,int frame) bool {
   _hiz_access_generation==generation && _hiz_access_frame!=frame
}

fn _ensure_hiz_pipeline() bool {
   "Build a separate task-stage D32 visibility variant, never altering the
   original indexed or task pipelines. Retry after idle depth recreation."
   def int gen=current_depth.task_generation()
   if _hiz_layout && _hiz_pipe && _hiz_pipe_nocull {
      return _hiz_depth_generation==gen
   }
   if !_hiz_attempt_pending(gen,false) || !available() || !_layout || !_dsl || !_scratch || _cfg_msaa!=1 ||
   !common.env_truthy("NYTRIX_VK_HIZ_CURRENT") { return false }
   if !_claim_hiz_attempt(gen,false) { return false }
   def ?handle depth_layout=current_depth.task_layout()
   if !depth_layout { return false }
   def raw_task_source=_source("meshlet.hiz.task.glsl")
   def task_source=_hiz_shader_defines(raw_task_source)
   def mesh_source=_source("meshlet.mesh.glsl")
   if task_source.len==0 || mesh_source.len==0 { return false }
   def task=create_shader_module_from_source(task_source,"task")
   if !task { return false }
   ;; Single-sided HZB alone may use the more expensive certified normal-cone
   ;; variant. Keep double-sided draws on the original task shader so no
   ;; face can be discarded on an incorrectly inferred material state.
   def cone_source=_hiz_shader_defines(raw_task_source,true)
   def cone_task=common.env_truthy("NYTRIX_VK_HIZ_CONE") ?
   create_shader_module_from_source(cone_source,"task") : 0
   def mesh=create_shader_module_from_source(mesh_source,"mesh")
   if !mesh {
      if cone_task { destroy_shader_module(_device,cone_task,0) }
      destroy_shader_module(_device,task,0)
      return false
   }
   def ptr tmp=zalloc(96)
   if tmp {
      store64_h(tmp,_descriptor_set_layout,0)
      store64_h(tmp,_descriptor_set_layout_ubo,8)
      store64_h(tmp,_dsl,16)
      store64_h(tmp,depth_layout,24)
      store32(tmp,_shader_stages,32)
      store32(tmp,0,36)
      store32(tmp,256,40)
      def ci=VkPipelineLayoutCreateInfo(4,tmp,1,tmp+32)
      if create_pipeline_layout(_device,ci,0,tmp+48)==0 {
         _hiz_layout=load64_h(tmp,48)
         _hiz_pipe=_make_pipeline(cone_task ? cone_task : task,mesh,false,_hiz_layout)
         _hiz_pipe_nocull=_make_pipeline(task,mesh,true,_hiz_layout)
      }
      free(ci)
      free(tmp)
   }
   destroy_shader_module(_device,mesh,0)
   if cone_task { destroy_shader_module(_device,cone_task,0) }
   destroy_shader_module(_device,task,0)
   if !_hiz_layout || !_hiz_pipe || !_hiz_pipe_nocull {
      if _hiz_pipe { destroy_pipeline(_device,_hiz_pipe,0) _hiz_pipe=0 }
      if _hiz_pipe_nocull { destroy_pipeline(_device,_hiz_pipe_nocull,0) _hiz_pipe_nocull=0 }
      if _hiz_layout { destroy_pipeline_layout(_device,_hiz_layout,0) _hiz_layout=0 }
      return false
   }
   _enable_hiz_access(gen)
   true
}

;; Resource layout: buffer, memory, descriptor pool, set, meshlet count,
;; index count, generation, next, prev. An intrusive list handles shutdown
;; even if a mesh outlives the renderer.
fn _destroy_resource(ptr p) {
   def pool=load64_h(p,16)
   if pool { destroy_descriptor_pool(_device,pool,0) }
   def buffer=load64_h(p,0)
   if buffer { destroy_buffer(_device,buffer,0) }
   def memory=load64_h(p,8)
   if memory { free_memory(_device,memory,0) }
   free(p)
}

fn release(ptr p,int gen) {
   if !p || gen!=_generation || !_device { return }
   def ptr next=load64(p,48)
   def ptr prev=load64(p,56)
   if prev { store64(prev,next,48) } else { _resources=next }
   if next { store64(next,prev,56) }
   _destroy_resource(p)
}

fn shutdown() {
   while _resources {
      def ptr p=_resources
      _resources=load64(p,48)
      _destroy_resource(p)
   }
   _release_pipeline()
   _generation+=1
   _limit=0 _draw_proc=0 _attempted=false _dispatches=0
}

fn _descriptor(ptr p,int size,int vertex_buffer=0,int vertex_bytes=0) bool {
   def ptr tmp=zalloc(176)
   if !tmp { return false }
   defer { free(tmp) }
   store32(tmp,33,0) store32(tmp,1,20) store32(tmp,1,24)
   store64_h(tmp,tmp+40,32) store32(tmp,7,40) store32(tmp,2,44)
   if create_descriptor_pool(_device,tmp,0,p+16)!=0 { return false }
   memset(tmp,0,176)
   store32(tmp,34,0) store64_h(tmp,load64_h(p,16),16)
   store32(tmp,1,24) store64_h(tmp,tmp+40,32) store64_h(tmp,_dsl,40)
   if allocate_descriptor_sets(_device,tmp,p+24)!=0 { return false }
   memset(tmp,0,176)
   store32(tmp,35,0) store64_h(tmp,load64_h(p,24),16)
   store32(tmp,1,32) store32(tmp,7,36) store64_h(tmp,tmp+128,48)
   store64_h(tmp,load64_h(p,0),128) store64_h(tmp,size,144)
   ;; Binding 0 is topology/metadata. Binding 1 points to the immutable
   ;; indexed VBO when available, otherwise to our private upload stream.
   store32(tmp,35,64) store64_h(tmp,load64_h(p,24),80)
   store32(tmp,1,88) store32(tmp,1,96) store32(tmp,7,100)
   store64_h(tmp,tmp+152,112)
   mut int vb=load64_h(p,0)
   mut int byte_range=size
   if vertex_buffer { vb=vertex_buffer byte_range=vertex_bytes }
   store64_h(tmp,vb,152) store64_h(tmp,byte_range,168)
   update_descriptor_sets(_device,2,tmp,0,0)
   true
}

fn _variant_init() bool {
   if _variant_layout && _variant_ring && _variant_set { return true }
   if _variant_attempted || !_ensure_pipeline() { return false }
   _variant_attempted=true
   def ptr tmp=zalloc(128)
   if !tmp { return false }
   defer { free(tmp) }
   def binding=VkDescriptorSetLayoutBinding(0,9,1,_task_mesh,0) ;; dynamic SSBO
   def di=VkDescriptorSetLayoutCreateInfo(1,binding)
   def result=create_descriptor_set_layout(_device,di,0,tmp+48)
   free(di,binding)
   if result!=0 { return false }
   _variant_dsl=load64_h(tmp,48)
   store64_h(tmp,_descriptor_set_layout,0) store64_h(tmp,_descriptor_set_layout_ubo,8)
   store64_h(tmp,_dsl,16) store64_h(tmp,_variant_dsl,24)
   store32(tmp,_shader_stages,32) store32(tmp,0,36) store32(tmp,256,40)
   def ci=VkPipelineLayoutCreateInfo(4,tmp,1,tmp+32)
   def lr=create_pipeline_layout(_device,ci,0,tmp+48)
   free(ci)
   if lr!=0 { return false }
   _variant_layout=load64_h(tmp,48)
   _variant_ring=mapped_commands(_variant_stride*_variant_slots*MAX_FRAMES_IN_FLIGHT)
   if !_variant_ring { return false }
   memset(tmp,0,128)
   store32(tmp,33,0) store32(tmp,1,20) store32(tmp,1,24)
   store64_h(tmp,tmp+40,32) store32(tmp,9,40) store32(tmp,1,44)
   if create_descriptor_pool(_device,tmp,0,tmp+48)!=0 { return false }
   _variant_pool=load64_h(tmp,48)
   memset(tmp,0,128)
   store32(tmp,34,0) store64_h(tmp,_variant_pool,16)
   store32(tmp,1,24) store64_h(tmp,tmp+40,32) store64_h(tmp,_variant_dsl,40)
   if allocate_descriptor_sets(_device,tmp,tmp+48)!=0 { return false }
   _variant_set=load64_h(tmp,48)
   memset(tmp,0,128)
   store32(tmp,35,0) store64_h(tmp,_variant_set,16)
   store32(tmp,1,32) store32(tmp,9,36) store64_h(tmp,tmp+64,48)
   store64_h(tmp,load64_h(_variant_ring,0),64) store64_h(tmp,_variant_stride,80)
   update_descriptor_sets(_device,1,tmp,0,0)
   true
}

fn _ensure_variant(int kind) bool {
   if kind==1 && _dag_pipe && _dag_pipe_nocull { return true }
   if kind==2 && _skin_pipe && _skin_pipe_nocull { return true }
   if (kind==1 && _dag_attempted) || (kind==2 && _skin_attempted) || !_variant_init() { return false }
   if kind==1 { _dag_attempted=true } else { _skin_attempted=true }
   def stem=kind==1 ? "meshlet.dag" : "meshlet.skin"
   def ts=_source(stem+".task.glsl")
   def ms=_source(stem+".mesh.glsl")
   if ts.len==0 || ms.len==0 { return false }
   def task=create_shader_module_from_source(ts,"task")
   if !task { return false }
   def mesh=create_shader_module_from_source(ms,"mesh")
   if !mesh { destroy_shader_module(_device,task,0) return false }
   def p=_make_pipeline(task,mesh,false,_variant_layout)
   def q=_make_pipeline(task,mesh,true,_variant_layout)
   destroy_shader_module(_device,mesh,0)
   destroy_shader_module(_device,task,0)
   if !p || !q {
      if p { destroy_pipeline(_device,p,0) }
      if q { destroy_pipeline(_device,q,0) }
      return false
   }
   if kind==1 { _dag_pipe=p _dag_pipe_nocull=q } else { _skin_pipe=p _skin_pipe_nocull=q }
   true
}

fn _ensure_dag_hiz_pipeline() bool {
   def int gen=current_depth.task_generation()
   if _dag_hiz_layout && _dag_hiz_pipe && _dag_hiz_pipe_nocull {
      return _dag_hiz_depth_generation==gen
   }
   if !_hiz_attempt_pending(gen,true) || !available() || _cfg_msaa!=1 || !common.env_truthy("NYTRIX_VK_HIZ_CURRENT") ||
   !_ensure_variant(1) || !_claim_hiz_attempt(gen,true) { return false }
   def ?handle depth_layout=current_depth.task_layout()
   if !depth_layout { return false }
   ;; Share the exact bounds test with lossless meshlets. The hierarchy
   ;; shader retains its own cut selection, and calls visible only for
   ;; the highest acceptable replacement group.
   def list head=text.split(_source("meshlet.hiz.task.glsl"),"// HIZ_VISIBILITY_BEGIN")
   if head.len!=2 { return false }
   def list tail=text.split(head[1],"// HIZ_VISIBILITY_END")
   if tail.len!=2 { return false }
   def str dag_source=_source("meshlet.dag.task.glsl").replace(
      "#extension GL_EXT_mesh_shader : require",
      "#extension GL_EXT_mesh_shader : require\n#define HIZ_DAG_DEPTH 1")+"\n"+to_str(tail[0])
   def str mesh_source=_source("meshlet.dag.mesh.glsl")
   if dag_source.len==0 || mesh_source.len==0 { return false }
   def task=create_shader_module_from_source(_hiz_shader_defines(dag_source),"task")
   if !task { return false }
   def cone=common.env_truthy("NYTRIX_VK_HIZ_CONE") ?
   create_shader_module_from_source(_hiz_shader_defines(dag_source,true),"task") : 0
   def mesh=create_shader_module_from_source(mesh_source,"mesh")
   if !mesh {
      if cone { destroy_shader_module(_device,cone,0) }
      destroy_shader_module(_device,task,0)
      return false
   }
   def ptr tmp=zalloc(96)
   if tmp {
      store64_h(tmp,_descriptor_set_layout,0)
      store64_h(tmp,_descriptor_set_layout_ubo,8)
      store64_h(tmp,_dsl,16)
      store64_h(tmp,_variant_dsl,24)
      store64_h(tmp,depth_layout,32)
      store32(tmp,_shader_stages,40) store32(tmp,0,44) store32(tmp,256,48)
      def ci=VkPipelineLayoutCreateInfo(5,tmp,1,tmp+40)
      if create_pipeline_layout(_device,ci,0,tmp+56)==0 {
         _dag_hiz_layout=load64_h(tmp,56)
         _dag_hiz_pipe=_make_pipeline(cone ? cone : task,mesh,false,_dag_hiz_layout)
         _dag_hiz_pipe_nocull=_make_pipeline(task,mesh,true,_dag_hiz_layout)
      }
      free(ci,tmp)
   }
   if cone { destroy_shader_module(_device,cone,0) }
   destroy_shader_module(_device,task,0)
   destroy_shader_module(_device,mesh,0)
   if !_dag_hiz_layout || !_dag_hiz_pipe || !_dag_hiz_pipe_nocull {
      if _dag_hiz_pipe { destroy_pipeline(_device,_dag_hiz_pipe,0) _dag_hiz_pipe=0 }
      if _dag_hiz_pipe_nocull { destroy_pipeline(_device,_dag_hiz_pipe_nocull,0) _dag_hiz_pipe_nocull=0 }
      if _dag_hiz_layout { destroy_pipeline_layout(_device,_dag_hiz_layout,0) _dag_hiz_layout=0 }
      return false
   }
   _enable_hiz_access(gen)
   true
}

fn _upload_variant(ptr packed,ptr vertex_data,int vcnt,int kind,ptr graph,ptr joints,ptr weights,int joint_count,int shared_vertex=0) ptr {
   if !available() || !packed || !vertex_data || vcnt<1 || vcnt>2097152 { return 0 }
   def int n=meshlets.meshlet_count(packed)
   def int icnt=meshlets.source_index_count(packed)
   if n<1 || n>_limit || icnt<3 || !_ensure_variant(kind) { return 0 }
   def ptr records=meshlets.records(packed)
   def ptr last=ptr_add(records,48*(n-1))
   def int vrefs=int(load32(last,0))+int(load32(last,8))
   def int tris=int(load32(last,4))+int(load32(last,12))
   if tris*3!=icnt || vrefs<1 || vrefs>icnt { return 0 }
   def int nodes=kind==1 ? dag.node_count(graph) : 0
   if kind==1 && nodes<=0 { return 0 }
   if kind==2 && (!joints || !weights || joint_count<1 || joint_count>256) { return 0 }
   def int vo=32+n*48
   def int to=vo+vrefs*4
   def int pos=to+tris*4
   ;; Skin owns its immutable bind pose. Rigid DAGs may share the VBO.
   def bool borrowed=kind==1 && shared_vertex!=0 && vcnt*64<=134217728
   def int meta=pos+(borrowed ? 0 : vcnt*64)
   def int size=meta+(kind==1 ? nodes*48 : vcnt*32)
   if size>134217728 { return 0 }
   def ptr p=zalloc(64)
   if !p { return 0 }
   def storage=mapped_commands(size)
   if !storage { free(p) return 0 }
   memcpy(p,storage,16)
   def ptr map=load64(storage,16)
   free(storage)
   store32(map,8,0) store32(map,vo/4,4) store32(map,to/4,8) store32(map,borrowed ? 0 : pos/4,12)
   store32(map,meta/4,16) store32(map,kind==1 ? nodes : joint_count,20)
   memcpy(ptr_add(map,32),records,n*48)
   memcpy(ptr_add(map,vo),meshlets.vertices(packed),vrefs*4)
   memcpy(ptr_add(map,to),meshlets.triangles(packed),tris*4)
   if !borrowed { memcpy(ptr_add(map,pos),vertex_data,vcnt*64) }
   if kind==1 {
      mut int i=0
      while i<nodes {
         if !dag.gpu_node(graph,i,ptr_add(map,meta+i*48)) {
            unmap_memory(_device,load64_h(p,8))
            _destroy_resource(p)
            return 0
         }
         i+=1
      }
   } else {
      memcpy(ptr_add(map,meta),joints,vcnt*16)
      memcpy(ptr_add(map,meta+vcnt*16),weights,vcnt*16)
      store32(map,(meta+vcnt*16)/4,24)
   }
   unmap_memory(_device,load64_h(p,8))
   if !_descriptor(p,size,borrowed ? shared_vertex : 0,vcnt*64) { _destroy_resource(p) return 0 }
   store32(p,n,32)
   store32(p,kind==1 ? dag.source_count(graph) : icnt,36)
   store32(p,kind,40) store32(p,joint_count,44)
   store64(p,_resources,48)
   if _resources { store64(_resources,p,56) }
   _resources=p
   p
}

fn upload_dag(ptr graph,ptr vertex_data,int vcnt,int shared_vertex=0) ptr {
   if !graph || !available() { return 0 }
   def ptr packed=meshlets.build_dag(graph,vertex_data,vcnt,64)
   if !packed { return 0 }
   def ptr out=_upload_variant(packed,vertex_data,vcnt,1,graph,0,0,0,shared_vertex)
   meshlets.release(packed)
   if out { _=_ensure_dag_hiz_pipeline() }
   out
}

fn upload_skin(ptr packed,ptr vertex_data,int vcnt,ptr joints,ptr weights,int joint_count) ptr {
   _upload_variant(packed,vertex_data,vcnt,2,0,joints,weights,joint_count)
}

fn record_variant(ptr p,int gen,any cb,bool nocull,int icnt,int kind,f64 budget=0.0,bool debug=false,ptr pose=0,int joint_count=0) bool {
   "One real task dispatch for all DAG candidates or skinned clusters. Every draw has its own immutable parameter snapshot."
   def int t0=_profile_draw ? ticks() : 0
   if !available() || !p || gen!=_generation || !cb || !_variant_layout || !_variant_set || !_variant_ring ||
   !_bindless_ds || !_current_frame_ubo_ds || !_pc_buffer || bool(_use_custom_pc) || _is_wireframe ||
   int(load32(p,36))!=icnt || int(load32(p,40))!=kind { return false }
   def int n=load32(p,32)
   if n<1 || n>_limit { return false }
   def int revision=hiz.draw_revision()
   def int depth_gen=current_depth.task_generation()
   def ?handle depth_set=kind==1 && revision>0 && revision==hiz.group_revision() &&
   _dag_hiz_layout && _dag_hiz_depth_generation==depth_gen &&
   _hiz_access_ready(depth_gen,int(_total_frames)) ?
   current_depth.current_set(_current_mvp,revision) : 0
   def bool hiz_ready=bool(depth_set) && bool(_dag_hiz_pipe) && bool(_dag_hiz_pipe_nocull)
   def ?handle draw_layout=hiz_ready ? _dag_hiz_layout : _variant_layout
   def ?handle pipe=hiz_ready ? (nocull ? _dag_hiz_pipe_nocull : _dag_hiz_pipe) :
   (kind==1 ? (nocull ? _dag_pipe_nocull : _dag_pipe) : (nocull ? _skin_pipe_nocull : _skin_pipe))
   if !pipe { return false }
   def int fw=int(_swapchain_extent_w)
   def int fh=int(_swapchain_extent_h)
   if kind==1 && (fw<1 || fh<1 || !(budget>=0.0 && budget<1e30)) { return false }
   if kind==2 && (!pose || joint_count!=int(load32(p,44)) || joint_count<1 || joint_count>256) { return false }
   def int slot=int(_current_frame)
   def int serial=int(_total_frames)
   if slot<0 || slot>=MAX_FRAMES_IN_FLIGHT { return false }
   if serial!=_variant_serial { _variant_serial=serial _variant_used=0 }
   if _variant_used>=_variant_slots { return false }
   def int offset=(slot*_variant_slots+_variant_used)*_variant_stride
   _variant_used+=1
   def ptr params=ptr_add(load64(_variant_ring,16),offset)
   store32_f32(params,float(fw),0) store32_f32(params,float(fh),4)
   store32_f32(params,budget,8) store32(params,debug ? 1 : 0,12)
   if kind==2 { memcpy(ptr_add(params,16),pose,joint_count*64) }
   def int t1=_profile_draw ? ticks() : 0
   _bind_task_pipeline(cb,pipe)
   store64_h(_scratch,_bindless_ds,0)
   store64_h(_scratch,_current_frame_ubo_ds,8)
   store64_h(_scratch,load64_h(p,24),16)
   store64_h(_scratch,_variant_set,24)
   if hiz_ready { store64_h(_scratch,depth_set,32) }
   ;; Vulkan copies the dynamic offset immediately. Keep it in CPU scratch
   ;; instead of touching an extra cache line of the mapped pose ring.
   store32(_scratch,offset,40)
   cmd_bind_descriptor_sets(cb,0,draw_layout,0,hiz_ready ? 5 : 4,_scratch,1,_scratch+40)
   def int t2=_profile_draw ? ticks() : 0
   cmd_push_constants(cb,draw_layout,_shader_stages,0,256,_pc_buffer)
   def int t3=_profile_draw ? ticks() : 0
   if !cmd_draw_mesh_tasks(_draw_proc,cb,int((n+_task_batch-1)/_task_batch)) { return false }
   if _profile_draw { _note_draw_profile(t0,t1,t2,t3) }
   _dispatches+=1
   if kind==1 { _dag_dispatches+=1 } else { _skin_dispatches+=1 }
   true
}

fn upload(ptr packed,ptr vertex_data,int vcnt,int shared_vertex=0) ptr {
   "Upload a compact uint32 stream for task/mesh reads. Coherent immutable storage avoids transfer/graphics synchronization hazards."
   if !available() || !packed || !vertex_data || vcnt<1 || vcnt>2097152 { return 0 }
   def int n=meshlets.meshlet_count(packed)
   if n<1 || n>_limit { return 0 }
   def int icnt=meshlets.source_index_count(packed)
   def ptr records=meshlets.records(packed)
   def ptr last=ptr_add(records,48*(n-1))
   def int vrefs=int(load32(last,0))+int(load32(last,8))
   def int tris=int(load32(last,4))+int(load32(last,12))
   if tris*3!=icnt || vrefs<1 || vrefs>icnt { return 0 }
   def int vo=16+n*48
   def int to=vo+vrefs*4
   def int pos=to+tris*4
   def bool borrowed=shared_vertex!=0 && vcnt*64<=134217728
   def int size=pos+(borrowed ? 0 : vcnt*64)
   ;; Vulkan guarantees at least 128 MiB maxStorageBufferRange.
   if size>134217728 || !_ensure_pipeline() { return 0 }
   ;; Pipeline creation is upload-time only. Current-frame depth is optional;
   ;; a failure must never prevent an ordinary task or indexed draw.
   _=_ensure_hiz_pipeline()
   def ptr p=zalloc(64)
   if !p { return 0 }
   def storage=mapped_commands(size)
   if !storage { free(p) return 0 }
   memcpy(p,storage,16)
   def ptr map=load64(storage,16)
   free(storage)
   store32(map,4,0) store32(map,vo/4,4) store32(map,to/4,8) store32(map,borrowed ? 0 : pos/4,12)
   memcpy(map+16,records,n*48)
   memcpy(map+vo,meshlets.vertices(packed),vrefs*4)
   memcpy(map+to,meshlets.triangles(packed),tris*4)
   if !borrowed { memcpy(map+pos,vertex_data,vcnt*64) }
   unmap_memory(_device,load64_h(p,8))
   if !_descriptor(p,size,borrowed ? shared_vertex : 0,vcnt*64) { _destroy_resource(p) return 0 }
   store32(p,n,32) store32(p,icnt,36)
   store64(p,_resources,48)
   if _resources { store64(_resources,p,56) }
   _resources=p
   p
}

fn record(ptr p,int gen,any cb,bool nocull,int icnt,bool previous=false,bool allow_unoccluded=false) bool {
   "Record one actual vkCmdDrawMeshTasksEXT. Caller has flushed and synced ordinary material push constants. Invalid resources fall back to indexed."
   def int t0=_profile_draw ? ticks() : 0
   if !available() || !p || gen!=_generation || !cb || !_pipe || !_pipe_nocull ||
   !_bindless_ds || !_current_frame_ubo_ds || !_pc_buffer || _use_custom_pc!=0 || _is_wireframe ||
   int(load32(p,36))!=icnt { return false }
   def int n=load32(p,32)
   if n<1 || n>_limit { return false }
   def int revision=previous ? hiz.previous_draw_revision() : hiz.draw_revision()
   def int depth_gen=current_depth.task_generation()
   def ?handle depth_set=revision>0 && _hiz_layout &&
   _hiz_depth_generation==depth_gen && _hiz_access_ready(depth_gen,int(_total_frames)) ?
   (previous ? current_depth.previous_set(_current_mvp,revision) : current_depth.current_set(_current_mvp,revision)) : 0
   def bool hiz_ready=bool(depth_set) && bool(_hiz_pipe) && bool(_hiz_pipe_nocull)
   if previous && !hiz_ready && !allow_unoccluded { return false }
   def ?handle draw_layout=hiz_ready ? _hiz_layout : _layout
   def int t1=_profile_draw ? ticks() : 0
   def ?handle pipe=hiz_ready ? (nocull ? _hiz_pipe_nocull : _hiz_pipe) :
   (nocull ? _pipe_nocull : _pipe)
   _bind_task_pipeline(cb,pipe)
   store64_h(_scratch,_bindless_ds,0)
   store64_h(_scratch,_current_frame_ubo_ds,8)
   store64_h(_scratch,load64_h(p,24),16)
   if hiz_ready { store64_h(_scratch,depth_set,24) }
   cmd_bind_descriptor_sets(cb,0,draw_layout,0,hiz_ready ? 4 : 3,_scratch,0,0)
   def int t2=_profile_draw ? ticks() : 0
   cmd_push_constants(cb,draw_layout,_shader_stages,0,256,_pc_buffer)
   def int t3=_profile_draw ? ticks() : 0
   if !cmd_draw_mesh_tasks(_draw_proc,cb,int((n+_task_batch-1)/_task_batch)) { return false }
   if _profile_draw { _note_draw_profile(t0,t1,t2,t3) }
   _dispatches+=1
   true
}
