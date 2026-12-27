;; Granular station on the GPU: the position-based grain sim of
;; core.math.physics.granular in etc/assets/shaders/grains.comp.glsl. One
;; storage buffer holds X/V/P0/P1 (4n vec4), one the hashed cell heads and
;; next links, one the six billboard vertices per grain that the static
;; draw path consumes. Every pass is a bounds-checked dispatch; each cell
;; walk is capped, so no invocation loops unbounded.
;;
;; create() may run inside a frame: the initial state waits in a coherent
;; staging buffer and record() copies it in ahead of the first substep.
module core.os.render.backend.vk.compute.grains(available,create,live,record,vertex_buffer,vertex_count,reset,release)
use core
use core.os.path as ospath
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device,_physical_device,_graphics_family_index)
use core.os.render.backend.vk.buffers (create_gpu_storage_buffer,mapped_commands,_destroy_bound_buffer)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source)
use core.math.physics.granular as gr

mut bool _failed=false
mut int _n=0
mut int _table=0
mut ?handle _dsl=0
mut ?handle _layout=0
mut ?handle _pipe=0
mut ?handle _pool=0
mut ?handle _set=0
mut ?handle _state=0
mut ?handle _state_mem=0
mut ?handle _grid=0
mut ?handle _grid_mem=0
mut ?handle _verts=0
mut ?handle _verts_mem=0
mut ?ptr _staging=0
mut bool _pending=false
mut bool _drawn=false
mut ?ptr _scratch=0

fn available() bool {
   "True when the graphics queue family also runs compute."
   if !_device || !_physical_device || _failed { return false }
   def ptr p=zalloc(8)
   if !p { return false }
   defer { free(p) }
   get_physical_device_queue_family_properties(_physical_device,p,0)
   def int n=load32(p,0)
   if n<1 || n>4096 || _graphics_family_index<0 || _graphics_family_index>=n { return false }
   def ptr props=zalloc(n*24)
   if !props { return false }
   get_physical_device_queue_family_properties(_physical_device,p,props)
   def bool ok=(load32(props,24*_graphics_family_index)&2)!=0
   free(props)
   ok
}

fn live() bool { _pipe && _set && _n>0 }

fn vertex_buffer() ?handle { _drawn ? _verts : 0 }

fn vertex_count() int { _drawn ? 6*_n : 0 }

fn release() {
   if !_device { return }
   ;; Frames in flight may still read the buffers.
   if _pipe || _state || _verts { _=device_wait_idle(_device) }
   if _pool { destroy_descriptor_pool(_device,_pool,0) _pool=0 }
   if _pipe { destroy_pipeline(_device,_pipe,0) _pipe=0 }
   if _layout { destroy_pipeline_layout(_device,_layout,0) _layout=0 }
   if _dsl { destroy_descriptor_set_layout(_device,_dsl,0) _dsl=0 }
   if _state { _destroy_bound_buffer(_state,_state_mem) _state=0 _state_mem=0 }
   if _grid { _destroy_bound_buffer(_grid,_grid_mem) _grid=0 _grid_mem=0 }
   if _verts { _destroy_bound_buffer(_verts,_verts_mem) _verts=0 _verts_mem=0 }
   if _staging {
      unmap_memory(_device,load64_h(_staging,8))
      _destroy_bound_buffer(load64_h(_staging,0),load64_h(_staging,8))
      free(_staging) _staging=0
   }
   if _scratch { free(_scratch) _scratch=0 }
   _set=0 _n=0 _pending=false _drawn=false
}

fn reset(ptr initial) bool {
   "Queue a new initial X/V state (n*32 bytes) for the next record()."
   if !live() || !_staging || !initial { return false }
   memcpy(load64(_staging,16),initial,_n*32)
   _pending=true
   true
}

fn _pipeline() bool {
   def ptr p=zalloc(256)
   if !p { return false }
   defer { free(p) }
   for i in range(3) {
      def b=VkDescriptorSetLayoutBinding(i,7,1,32,0)
      memcpy(p+24*i,b,24) free(b)
   }
   def di=VkDescriptorSetLayoutCreateInfo(3,p)
   def dr=create_descriptor_set_layout(_device,di,0,p+128) free(di)
   if dr!=0 { return false }
   _dsl=load64_h(p,128)
   store32(p,32,0) store32(p,0,4) store32(p,gr.PARAM_BYTES,8)
   def li=VkPipelineLayoutCreateInfo(1,p+128,1,p)
   def lr=create_pipeline_layout(_device,li,0,p+136) free(li)
   if lr!=0 { return false }
   _layout=load64_h(p,136)
   def source=file_read(ospath.resolve_repo_asset("etc/assets/shaders/grains.comp.glsl"))
   if !is_ok(source) || !is_str(unwrap(source)) { return false }
   def shader=create_shader_module_from_source(unwrap(source),"comp")
   if !shader { return false }
   memset(p,0,256) strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0) memcpy(p+24,stage,48) free(stage)
   store64_h(p,_layout,72) store32(p,-1,88)
   def cr=create_compute_pipelines(_device,0,1,p,0,p+160)
   destroy_shader_module(_device,shader,0)
   if cr!=0 { return false }
   _pipe=load64_h(p,160)
   memset(p,0,256)
   store32(p,33,0) store32(p,1,20) store32(p,1,24)
   store64_h(p,p+40,32) store32(p,7,40) store32(p,3,44)
   if create_descriptor_pool(_device,p,0,p+64)!=0 { return false }
   _pool=load64_h(p,64)
   memset(p,0,256)
   store32(p,34,0) store64_h(p,_pool,16) store32(p,1,24) store64_h(p,p+64,32)
   store64_h(p,_dsl,64)
   if allocate_descriptor_sets(_device,p,p+72)!=0 { return false }
   _set=load64_h(p,72)
   def ptr w=zalloc(3*64+3*24)
   if !w { return false }
   defer { free(w) }
   def list bufs=[_state,_grid,_verts]
   def list sizes=[_n*gr.STATE_STRIDE,(_table+_n)*4,_n*384]
   for i in range(3) {
      def ptr write=w+i*64, info=w+192+i*24
      store32(write,35,0) store64_h(write,_set,16)
      store32(write,i,24) store32(write,1,32) store32(write,7,36) store64_h(write,info,48)
      store64_h(info,bufs[i],0) store64_h(info,int(sizes[i]),16)
   }
   update_descriptor_sets(_device,3,w,0,0)
   true
}

fn create(ptr initial,int n) bool {
   "Allocate the station for n grains from n*32 bytes of initial X/V. False leaves it off."
   if live() && _n==n { return reset(initial) }
   release()
   if !initial || n<1 || n>262144 || !available() { return false }
   _failed=true
   _n=n _table=gr.table_size(n)
   def st=create_gpu_storage_buffer(0,n*gr.STATE_STRIDE,2)
   def gd=create_gpu_storage_buffer(0,(_table+n)*4,0)
   def vt=create_gpu_storage_buffer(0,n*384,128)
   if is_dict(st) { _state=st.get("handle",0) _state_mem=st.get("memory",0) }
   if is_dict(gd) { _grid=gd.get("handle",0) _grid_mem=gd.get("memory",0) }
   if is_dict(vt) { _verts=vt.get("handle",0) _verts_mem=vt.get("memory",0) }
   _staging=mapped_commands(n*32,1)
   _scratch=zalloc(256)
   if !_state || !_grid || !_verts || !_staging || !_scratch || !_pipeline() { release() return false }
   memcpy(load64(_staging,16),initial,n*32)
   _pending=true
   _failed=false
   true
}

fn _barrier(any cb,int src,int dst,int a,int b) {
   def ptr p=_scratch+200
   memset(p,0,24) store32(p,46,0) store32(p,a,16) store32(p,b,20)
   cmd_pipeline_barrier(cb,src,dst,0,1,p,0,0,0,0)
}

fn _pass(any cb,int mode,int src,int dst,int emit,int groups) {
   store32(_scratch,mode,0) store32(_scratch,src,16) store32(_scratch,dst,20) store32(_scratch,emit,24)
   cmd_push_constants(cb,_layout,32,0,gr.PARAM_BYTES,_scratch)
   cmd_dispatch(cb,groups,1,1)
   _barrier(cb,2048,2048,64,32|64)
}

fn record(any cb,ptr params,int frame,int substeps) bool {
   "Record one frame of substeps outside a render pass; params is the granular parameter block."
   if !cb || !params || !live() || substeps<1 || substeps>16 { return false }
   memcpy(_scratch,params,gr.PARAM_BYTES)
   store32(_scratch,_n,4) store32(_scratch,_table-1,8) store32(_scratch,frame,12)
   ;; Last frame's vertex fetch and compute writes come before this frame's writes.
   _barrier(cb,2048|4,2048|4096,64|4,32|64|4096)
   if _pending {
      def ptr region=_scratch+160
      memset(region,0,24) store64(region,_n*32,16)
      cmd_copy_buffer(cb,load64_h(_staging,0),_state,1,region)
      _barrier(cb,4096,2048,4096,32|64)
      _pending=false
   }
   cmd_bind_pipeline(cb,1,_pipe)
   ;; cmd_bind_descriptor_sets reads the set handle through a pointer.
   store64_h(_scratch,_set,192)
   cmd_bind_descriptor_sets(cb,1,_layout,0,1,_scratch+192,0,0)
   def int g=(_n+63)/64
   for s in range(substeps) {
      _pass(cb,0,0,0,0,(_table+63)/64)
      _pass(cb,1,0,0,0,g)
      _pass(cb,2,2*_n,3*_n,0,g)
      _pass(cb,3,3*_n,0,s==substeps-1 ? 1 : 0,g)
   }
   ;; The vertices feed this frame's draw.
   _barrier(cb,2048,4,64,4)
   _drawn=true
   true
}
