;; Screen-space light prepass: two independently owned raster captures, a
;; compute-only lighting buffer, and a sampled RGBA32F atlas. No CPU readback.
;; The private uniform snapshot is per frame in flight, so subsequent
;; material/overlay draws cannot change the compute lighting inputs.
module core.os.render.backend.vk.lighting.prepass(requested, set_mode, diagnostic, prepare, target, atlas_slot, record, matches_lights, stage_uniform, dispatches, release)
use core
use core.common as common
use core.os (file_read)
use core.os.path as path
use core.os.fs as fs
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.viewer.graphics.geometry.matrix as matrices
use core.os.render.viewer.base.shared as shared
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.texture as tex
use core.os.render.backend.vk.pipeline as pipeline

def int UBO_SIZE=14896
def int UBO_STRIDE=15104
mut int _lp_mode=-1

fn set_mode(int mode) { _lp_mode=mode<0 ? -1 : (mode&3) }

fn requested() bool { _lp_mode>=0 ? (_lp_mode&1)!=0 : profile.env_truthy_cached("NY_UI_LIGHT_PREPASS") }

fn diagnostic() bool { _lp_mode>=0 ? (_lp_mode&2)!=0 : profile.env_truthy_cached("NY_UI_LIGHT_PREPASS_DEBUG") }
mut ?handle _lp_owner_device=0
mut int _lp_w=0
mut int _lp_h=0
mut int _lp_format=0
mut int _lp_normal=-1
mut int _lp_depth=-1
mut int _lp_atlas=-1
mut ?handle _lp_normal_image=0
mut ?handle _lp_depth_image=0
mut ?handle _lp_atlas_image=0
mut ?handle _lp_out_buffer=0
mut ?handle _lp_out_memory=0
mut ?handle _lp_ubo_buffer=0
mut ?handle _lp_ubo_memory=0
mut ptr _lp_ubo_mapped=0
mut ?handle _lp_dsl=0
mut ?handle _lp_layout=0
mut ?handle _lp_pipe=0
mut ?handle _lp_pool=0
mut ?handle _lp_set=0
mut ptr _lp_scratch=0
mut bool _lp_attempted=false
mut bool _lp_ready=false
mut int _lp_dispatches=0

fn target(int mode) int { mode==5 ? _lp_normal : mode==6 ? _lp_depth : -1 }

fn atlas_slot() int { _lp_ready ? _lp_atlas : -1 }

fn dispatches() int { _lp_dispatches }

fn _source(str name) str {
   def env=common.env_trim("NY_UI_SHADER_DIR")
   def root=env.len>0 && fs.is_dir(env) ? env : path.resolve_repo_asset("etc/assets/shaders")
   match file_read(path.join(root,name)) {
      ok(s) -> { return to_str(s) }
      err(code) -> { return "" }
   }
   ""
}

fn _shader() str {
   def src=_source("prepass.comp.glsl")
   def header=_source("display.glsl")
   if src.len==0 || header.len==0 { return "" }
   replace(src,"#include \"display.glsl\"",header)
}

fn release() {
   if _lp_owner_device && _lp_owner_device==vks._device {
      _=device_wait_idle(_lp_owner_device)
      if _lp_pipe { destroy_pipeline(_lp_owner_device,_lp_pipe,0) }
      if _lp_pool { destroy_descriptor_pool(_lp_owner_device,_lp_pool,0) }
      if _lp_layout { destroy_pipeline_layout(_lp_owner_device,_lp_layout,0) }
      if _lp_dsl { destroy_descriptor_set_layout(_lp_owner_device,_lp_dsl,0) }
      if _lp_ubo_mapped { unmap_memory(_lp_owner_device,_lp_ubo_memory) }
      if _lp_ubo_buffer { destroy_buffer(_lp_owner_device,_lp_ubo_buffer,0) }
      if _lp_ubo_memory { free_memory(_lp_owner_device,_lp_ubo_memory,0) }
      if _lp_out_buffer { destroy_buffer(_lp_owner_device,_lp_out_buffer,0) }
      if _lp_out_memory { free_memory(_lp_owner_device,_lp_out_memory,0) }
      if _lp_normal>=0 { tex.set_texture_protected(_lp_normal,false) tex.destroy_texture(_lp_normal) }
      if _lp_depth>=0 { tex.set_texture_protected(_lp_depth,false) tex.destroy_texture(_lp_depth) }
      if _lp_atlas>=0 { tex.set_texture_protected(_lp_atlas,false) tex.destroy_texture(_lp_atlas) }
   }
   if _lp_scratch { free(_lp_scratch) }
   _lp_owner_device=0 _lp_w=0 _lp_h=0 _lp_format=0 _lp_normal=-1 _lp_depth=-1 _lp_atlas=-1
   _lp_normal_image=0 _lp_depth_image=0 _lp_atlas_image=0
   _lp_out_buffer=0 _lp_out_memory=0 _lp_ubo_buffer=0 _lp_ubo_memory=0 _lp_ubo_mapped=0
   _lp_dsl=0 _lp_layout=0 _lp_pipe=0 _lp_pool=0 _lp_set=0 _lp_scratch=0
   _lp_attempted=false _lp_ready=false
}

fn _init_pipeline(dict normal,dict depth,int bytes) bool {
   def ptr p=zalloc(512)
   if !p { return false }
   defer { free(p) }
   def a=VkDescriptorSetLayoutBinding(0,1,1,32,0)
   def b=VkDescriptorSetLayoutBinding(1,1,1,32,0)
   def c=VkDescriptorSetLayoutBinding(2,7,1,32,0)
   def d=VkDescriptorSetLayoutBinding(3,8,1,32,0)
   memcpy(p,a,24) memcpy(p+24,b,24) memcpy(p+48,c,24) memcpy(p+72,d,24)
   free(a,b,c,d)
   def ci=VkDescriptorSetLayoutCreateInfo(4,p)
   def rc=create_descriptor_set_layout(_lp_owner_device,ci,0,p+96)
   free(ci)
   if rc!=0 { return false }
   _lp_dsl=load64_h(p,96)
   store64_h(p,_lp_dsl,0)
   store32(p,32,8) store32(p,0,12) store32(p,96,16)
   def li=VkPipelineLayoutCreateInfo(1,p,1,p+8)
   def lrc=create_pipeline_layout(_lp_owner_device,li,0,p+48)
   free(li)
   if lrc!=0 { return false }
   _lp_layout=load64_h(p,48)
   def source=_shader()
   if source.len==0 { return false }
   def shader=pipeline.create_shader_module_from_source(source,"comp")
   if !shader { return false }
   memset(p,0,256)
   strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0) memcpy(p+24,stage,48)
   free(stage)
   store64_h(p,_lp_layout,72) store32(p,-1,88)
   def prc=create_compute_pipelines(_lp_owner_device,0,1,p,0,p+136)
   destroy_shader_module(_lp_owner_device,shader,0)
   if prc!=0 { return false }
   _lp_pipe=load64_h(p,136)
   memset(p,0,256)
   store32(p,33,0) store32(p,1,20) store32(p,3,24)
   store64_h(p,p+40,32)
   store32(p,1,40) store32(p,2,44)
   store32(p,7,48) store32(p,1,52)
   store32(p,8,56) store32(p,1,60)
   if create_descriptor_pool(_lp_owner_device,p,0,p+64)!=0 { return false }
   _lp_pool=load64_h(p,64)
   memset(p,0,256)
   store32(p,34,0) store64_h(p,_lp_pool,16) store32(p,1,24)
   store64_h(p,p+40,32) store64_h(p,_lp_dsl,40)
   if allocate_descriptor_sets(_lp_owner_device,p,p+48)!=0 { return false }
   _lp_set=load64_h(p,48)
   memset(p,0,512)
   ;; VkWriteDescriptorSet (64 bytes) plus image/buffer infos (24 bytes).
   store32(p,35,0) store64_h(p,_lp_set,16) store32(p,1,32)
   store32(p,1,36) store64_h(p,p+256,40)
   store64_h(p,normal.get("sampler",0),256) store64_h(p,normal.get("view",0),264) store32(p,5,272)
   store32(p,35,64) store64_h(p,_lp_set,80) store32(p,1,88)
   store32(p,1,96) store32(p,1,100) store64_h(p,p+280,104)
   store64_h(p,depth.get("sampler",0),280) store64_h(p,depth.get("view",0),288) store32(p,5,296)
   store32(p,35,128) store64_h(p,_lp_set,144) store32(p,2,152)
   store32(p,1,160) store32(p,7,164) store64_h(p,p+304,176)
   store64_h(p,_lp_out_buffer,304) store64_h(p,bytes,320)
   store32(p,35,192) store64_h(p,_lp_set,208) store32(p,3,216)
   store32(p,1,224) store32(p,8,228) store64_h(p,p+328,240)
   store64_h(p,_lp_ubo_buffer,328) store64_h(p,UBO_SIZE,344)
   update_descriptor_sets(_lp_owner_device,4,p,0,0)
   true
}

fn _make_target(int w,int h,int format) int {
   def slot=tex.create_texture_ex(w,h,0,format,0,33071,33071,false)
   if slot<0 { return -1 }
   if slot>=1024 || !tex.bindless_sync_texture_slot(slot) {
      tex.destroy_texture(slot)
      return -1
   }
   tex.set_texture_protected(slot,true)
   slot
}

fn prepare(int w,int h,int format) bool {
   if !vks._device || w<1 || h<1 || (format!=37 && format!=44 && format!=97) { return false }
   ;; Three RGBA32F planes, capped at the Vulkan minimum storage-buffer range
   ;; and the renderer's staging capacity. Oversized views fail open.
   def int bytes=48*w*h
   if bytes>134217728 || bytes>int(vks._staging_capacity) || w>8192 || 3*h>8192 { return false }
   if _lp_owner_device!=vks._device || _lp_w!=w || _lp_h!=h || _lp_format!=format {
      release()
      _lp_owner_device=vks._device _lp_w=w _lp_h=h _lp_format=format
   }
   if _lp_attempted { return _lp_ready }
   _lp_attempted=true
   def props=zalloc(1024)
   if !props { return false }
   get_physical_device_properties(vks._physical_device,props)
   def dim=load32(props,300)
   get_physical_device_format_properties(vks._physical_device,109,props)
   def supported=(load32(props,4)&0x8001)==0x8001
   free(props)
   if !supported || w>dim || 3*h>dim { return false }
   _lp_normal=_make_target(w,h,format)
   _lp_depth=_make_target(w,h,format)
   _lp_atlas=_make_target(w,3*h,109)
   if _lp_normal<0 || _lp_depth<0 || _lp_atlas<0 { return false }
   def dict normal=vks._textures.get(_lp_normal,{})
   def dict depth=vks._textures.get(_lp_depth,{})
   _lp_normal_image=normal.get("image",0) _lp_depth_image=depth.get("image",0)
   _lp_atlas_image=tex._texture_meta(_lp_atlas,"image",0)
   if !_lp_normal_image || !_lp_depth_image || !_lp_atlas_image { return false }
   def output=buffers.create_gpu_storage_buffer(0,bytes,1)
   if !is_dict(output) { return false }
   _lp_out_buffer=output.get("handle",0) _lp_out_memory=output.get("memory",0)
   def uniform=buffers.mapped_commands(4*UBO_STRIDE,16)
   if !uniform { return false }
   _lp_ubo_buffer=load64_h(uniform,0) _lp_ubo_memory=load64_h(uniform,8) _lp_ubo_mapped=load64(uniform,16)
   free(uniform)
   _lp_scratch=zalloc(320)
   if !_lp_scratch || !_lp_ubo_mapped { return false }
   _lp_ready=_init_pipeline(normal,depth,bytes)
   _lp_ready
}

fn record(any cb,ptr vp,ptr scene_ubo,int frame,f64 cx,f64 cy,f64 cz,bool reversed) bool {
   if !_lp_ready || !cb || !vp || !scene_ubo || frame<0 || frame>=4 { return false }
   def ptr p=_lp_scratch
   def ptr pc=p+160
   def list projection=matrices.mat4_identity()
   for i in range(16) { projection[i+2]=float(load32_f32(vp,4*i)) }
   def inv=matrices.mat4_inverse(projection)
   if !shared.store_mat4_cm_raw(pc,inv) { return false }
   store32_f32(pc,cx,64) store32_f32(pc,cy,68) store32_f32(pc,cz,72)
   store32(pc,reversed ? 1 : 0,80)
   def bool perspective=load32_f32(vp,12)!=0.0 || load32_f32(vp,28)!=0.0 || load32_f32(vp,44)!=0.0
   store32(pc,perspective ? 1 : 0,84)
   memcpy(p+256,vp,64)
   def offset=frame*UBO_STRIDE
   memcpy(_lp_ubo_mapped+offset,scene_ubo,UBO_SIZE)
   ;; Both raster captures have completed their transfer-to-sampled layout
   ;; transition; extend the dependency to the compute consumer.
   VkImageMemoryBarrierColor(p,_lp_normal_image,0x1000,0x20,5,5)
   cmd_pipeline_barrier(cb,0x1000,0x800,0,0,0,0,0,1,p)
   VkImageMemoryBarrierColor(p,_lp_depth_image,0x1000,0x20,5,5)
   cmd_pipeline_barrier(cb,0x1000,0x800,0,0,0,0,0,1,p)
   def ptr mb=p+72
   memset(mb,0,24)
   store32(mb,46,0) store32(mb,0x800,16) store32(mb,0x40,20)
   cmd_pipeline_barrier(cb,0x1000,0x800,0,1,mb,0,0,0,0)
   cmd_bind_pipeline(cb,1,_lp_pipe)
   store64_h(p,_lp_set,0) store32(p,offset,8)
   cmd_bind_descriptor_sets(cb,1,_lp_layout,0,1,p,1,p+8)
   cmd_push_constants(cb,_lp_layout,32,0,96,pc)
   cmd_dispatch(cb,(_lp_w+7)/8,(_lp_h+7)/8,1)
   store32(mb,0x40,16) store32(mb,0x800,20)
   cmd_pipeline_barrier(cb,0x800,0x1000,0,1,mb,0,0,0,0)
   ;; The prior frame's material sampling must finish before this rewrite.
   VkImageMemoryBarrierColor(p,_lp_atlas_image,0x20,0x1000,5,7)
   cmd_pipeline_barrier(cb,0x80,0x1000,0,0,0,0,0,1,p)
   def ptr region=p+96
   memset(region,0,56)
   store32(region,1,16) store32(region,1,28)
   store32(region,_lp_w,44) store32(region,3*_lp_h,48) store32(region,1,52)
   cmd_copy_buffer_to_image(cb,_lp_out_buffer,_lp_atlas_image,7,1,region)
   VkImageMemoryBarrierColor(p,_lp_atlas_image,0x1000,0x20,7,5)
   cmd_pipeline_barrier(cb,0x1000,0x80,0,0,0,0,0,1,p)
   _lp_dispatches+=1
   if profile.env_truthy_cached("NY_UI_LIGHT_PREPASS_TRACE") {
      print("[vk:light-prepass] dispatch",_lp_dispatches,"extent",_lp_w,_lp_h,"atlas",_lp_atlas)
   }
   true
}

fn stage_uniform(ptr dst) {
   ;; Called only for a completed current-frame pass with the same light
   ;; slab. The material shader also checks the camera and projection.
   if !_lp_ready || !dst { return }
   store32(dst,_lp_atlas+1,0)
   store32(dst,_lp_normal+1,4)
   store32(dst,_lp_depth+1,8)
   store32(dst,diagnostic() ? 1 : 0,12)
   memcpy(dst+16,_lp_scratch+224,16)
   memcpy(dst+32,_lp_scratch+256,64)
}

fn matches_lights(ptr scene_ubo,int frame) bool {
   if !_lp_ready || !scene_ubo || frame<0 || frame>=4 { return false }
   def ptr snapshot=_lp_ubo_mapped+frame*UBO_STRIDE
   memcmp(snapshot,scene_ubo,384)==0 &&
   memcmp(snapshot+784,scene_ubo+784,14800-784)==0
}
