;; Grass blade cull. The near and mid grass bands used to rebuild every
;; blade in each of its vertices: all nine or fifteen vertices repeated the
;; placement hash, terrain height, plots, sand, clearing and frustum tests.
;; This pass runs those tests once per blade in a compute variant of
;; meadow.glsl (NY_BLADES) and appends each surviving blade's four-vec4
;; record. The bands then draw only survivors with two indirect draws, and
;; their vertex shader only builds geometry from the record.
;;
;; Buffer layout: two VkDrawIndirectCommand (near, mid), then the near
;; band's records, then the mid band's. Addresses go through push constant
;; bytes 240..247, so no descriptor set is needed.
;;
;; The same pass break also updates the island's probe GI (meadow.glsl
;; modes 97 and 98): one crown envelope per tree cell, then a quarter of the
;; 8000 terrain-following irradiance probes. Every meadow draw reads them
;; through the address at bytes 248..255, with the sun key at 224..239.
module core.os.render.backend.vk.compute.blades(ready,record,address,probes,buffer,push_meadow,release,tree_templates,gi_buffer)
use core
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device,_bda_enabled)
use core.os.render.backend.vk.buffers (create_gpu_storage_buffer,_destroy_bound_buffer)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source,_shader_ui_source_text)
use core.os.render.viewer.diagnostics.dump as profile
use core.os.render.backend.vk.compute.tree_lod as tree_lod

;; Capacities match the shader's NEAR_CAP and the mid band's 616 x 616 cells.
def int NEAR_CAP=62500
def int MID_CAP=379456
def int BYTES=32+(NEAR_CAP+MID_CAP)*64
;; Probe grid (40 x 40 x 5 probes of four vec4), 34 x 26 tree envelopes,
;; then two vec4 placement records per cell of the open world's 112 x 112
;; window (meadow.glsl cellRecords).
def int GI_PROBES=8000
def int CELL_RECORDS=112*112
;; Then the far trees' templates (meadow.glsl TPL_*, compute/tree_lod.ny):
;; a flag, 32 draw commands, 32 x 1024 instances of two vec4, 98304
;; template vertices of three vec4, and the capture area (15 templates of
;; 4152 vertices). The buffer is also the indirect source for those draws.
def int TPL_CMDS=GI_PROBES*4+884*2+CELL_RECORDS*2+1
def int TPL_DRAWS=30
def int TPL_CAPTURE=15*4152
def int GI_BYTES=(GI_PROBES*4+884*2+CELL_RECORDS*2+1+32+32*1024*2+98304*3+TPL_CAPTURE*3)*16

mut bool _bl_failed=false
mut ?handle _bl_layout=0
mut ?handle _bl_pipe=0
mut ?handle _bl_buf=0
mut ?handle _bl_mem=0
mut int _bl_addr=0
mut ?handle _gi_buf=0
mut ?handle _gi_mem=0
mut int _gi_addr=0
mut bool _gi_live=false
mut ?ptr _bl_sun=0
mut int _bl_frame=0
mut ?ptr _bl_scratch=0
;; Far-tree templates: 0 not started, 1 captured this frame, 2 ready, 3 failed.
mut int _tpl_state=0

fn tree_templates() bool { _gi_live && _tpl_state==2 && !profile.env_truthy_cached("NY_TREE_STANDINS") }
fn gi_buffer() ?handle { _gi_buf }

fn address() int { _bl_addr }
fn probes() int { _gi_live ? _gi_addr : 0 }
fn buffer() ?handle { _bl_buf }

fn _shader() str {
   def text=_shader_ui_source_text("meadow.glsl")
   if text.len==0 { return "" }
   replace(text,"#version 450","#version 450\n#define NY_VERTEX 1\n#define NY_BLADES 1")
}

fn ready() bool {
   "Create the cull pipeline and record buffer once. False when unavailable."
   if _bl_pipe && _bl_addr!=0 { return true }
   if _bl_failed || !_device || !_bda_enabled { return false }
   if profile.env_present_cached("NY_MEADOW_BLADE_CULL") && !profile.env_truthy_cached("NY_MEADOW_BLADE_CULL") { return false }
   ;; Any failure below disables the cull for the session; the bands keep
   ;; their direct per-vertex path.
   _bl_failed=true
   def ptr p=zalloc(512)
   if !p { return false }
   defer { free(p) }
   ;; One compute push-constant range covering the shader's 256-byte block.
   store32(p,32,0) store32(p,0,4) store32(p,256,8)
   def li=VkPipelineLayoutCreateInfo(0,0,1,p)
   def lrc=create_pipeline_layout(_device,li,0,p+48)
   free(li)
   if lrc!=0 { return false }
   _bl_layout=load64_h(p,48)
   def source=_shader()
   if source.len==0 { return false }
   def shader=create_shader_module_from_source(source,"comp")
   if !shader { return false }
   memset(p,0,256)
   strcpy(p+128,"main")
   def stage=VkPipelineShaderStageCreateInfo(32,shader,p+128)
   store32(p,29,0) memcpy(p+24,stage,48)
   free(stage)
   store64_h(p,_bl_layout,72) store32(p,-1,88)
   def prc=create_compute_pipelines(_device,0,1,p,0,p+136)
   destroy_shader_module(_device,shader,0)
   if prc!=0 { return false }
   _bl_pipe=load64_h(p,136)
   def buf=create_gpu_storage_buffer(0,BYTES,0x100)
   if !is_dict(buf) || int(buf.get("address",0))==0 { return false }
   _bl_buf=buf.get("handle",0) _bl_mem=buf.get("memory",0)
   _bl_addr=int(buf.get("address",0))
   _bl_scratch=zalloc(288)
   if !_bl_scratch { return false }
   ;; Probes start invalid (zero), so the first frames fall back to the
   ;; painted fill until each probe has been traced once.
   def ptr zero=zalloc(GI_BYTES)
   if !zero { return false }
   def gi=create_gpu_storage_buffer(zero,GI_BYTES,0x100)
   free(zero)
   if !is_dict(gi) || int(gi.get("address",0))==0 { return false }
   _gi_buf=gi.get("handle",0) _gi_mem=gi.get("memory",0)
   _gi_addr=int(gi.get("address",0))
   _bl_failed=false
   true
}

fn _barrier(any cb,int src,int dst,int a,int b) {
   def ptr p=_bl_scratch+256
   memset(p,0,24) store32(p,46,0) store32(p,a,16) store32(p,b,20)
   cmd_pipeline_barrier(cb,src,dst,0,1,p,0,0,0,0)
}

fn _push(any cb,ptr pc) {
   memcpy(_bl_scratch,pc,256)
   memcpy(_bl_scratch+224,_bl_sun,16)
   store32(_bl_scratch,_bl_frame,128)
   store64(_bl_scratch,_bl_addr,240)
   store64(_bl_scratch,_gi_addr,248)
   cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
}


fn push_meadow(any cb,?handle pipe_layout,ptr sun) {
   "Push the meadow draw's sun key and record/probe addresses (bytes 224..255)."
   def ptr p=zalloc(32)
   if p {
      memcpy(p,sun,16)
      store64(p,_bl_addr,16)
      store64(p,probes(),24)
      cmd_push_constants(cb,pipe_layout,1|16,224,32,p)
      free(p)
   }
}

fn record(any cb,ptr near,ptr mid,ptr sun,int frame) bool {
   "Cull both bands and update the probe GI outside a render pass. near/mid hold each band's 256-byte push constants; sun is scene.sun."
   if !cb || !ready() { return false }
   if !_bl_sun { _bl_sun=zalloc(16) }
   if !_bl_sun { return false }
   memcpy(_bl_sun,sun,16)
   _bl_frame=frame
   def int cells_near=int(load32_f32(near,92))&1023
   def int cells_mid=int(load32_f32(mid,92))&1023
   if cells_near*cells_near>NEAR_CAP || cells_mid*cells_mid>MID_CAP { return false }
   ;; The previous frame's draws read the records, the indirect commands
   ;; and (in fragments) the probes.
   _barrier(cb,0x2|0x8|0x80,0x800,0x1|0x20,0x20|0x40)
   cmd_bind_pipeline(cb,1,_bl_pipe)
   ;; Mode 99: reset both draw commands.
   _push(cb,near)
   store32_f32(_bl_scratch,99.0,84)
   cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
   cmd_dispatch(cb,1,1,1)
   _barrier(cb,0x800,0x800,0x40,0x20|0x40)
   _push(cb,near)
   cmd_dispatch(cb,(cells_near*cells_near+63)/64,1,1)
   _push(cb,mid)
   cmd_dispatch(cb,(cells_mid*cells_mid+63)/64,1,1)
   if !profile.env_present_cached("NY_MEADOW_GI") || profile.env_truthy_cached("NY_MEADOW_GI") {
      ;; Far-tree templates: captured once (mode 95), read back and
      ;; simplified on the next frame, before this frame's placement.
      if _tpl_state==1 {
         _tpl_state=tree_lod.build(_gi_buf) ? 2 : 3
         ;; The upload's transfer writes feed placement, draws and indirect reads.
         _barrier(cb,0x1000,0x800|0x8|0x2,0x1000,0x20|0x1)
      }
      if _tpl_state==0 && !profile.env_truthy_cached("NY_TREE_STANDINS") {
         _push(cb,near)
         store32_f32(_bl_scratch,95.0,84)
         cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
         cmd_dispatch(cb,(TPL_CAPTURE+63)/64,1,1)
         ;; Make the capture visible to next frame's readback copy.
         _barrier(cb,0x800,0x1000,0x40,0x800)
         _tpl_state=1
      }
      ;; Mode 97: tree envelopes; mode 98: a quarter of the probes.
      _push(cb,near)
      store32_f32(_bl_scratch,97.0,84)
      cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
      cmd_dispatch(cb,(884+63)/64,1,1)
      ;; Mode 96: the open world's placement records, once per cell.
      store32_f32(_bl_scratch,96.0,84)
      cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
      cmd_dispatch(cb,(CELL_RECORDS+63)/64,1,1)
      _barrier(cb,0x800,0x800,0x40,0x20|0x40)
      store32_f32(_bl_scratch,98.0,84)
      cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
      cmd_dispatch(cb,(GI_PROBES/4+63)/64,1,1)
      _gi_live=true
   }
   ;; Records feed the vertex shader; counts feed the indirect draws; the
   ;; probes feed the meadow fragments.
   _barrier(cb,0x800,0x2|0x8|0x80,0x40,0x1|0x20)
   true
}

fn release() {
   if _bl_pipe { destroy_pipeline(_device,_bl_pipe,0) _bl_pipe=0 }
   if _bl_layout { destroy_pipeline_layout(_device,_bl_layout,0) _bl_layout=0 }
   if _bl_buf { _destroy_bound_buffer(_bl_buf,_bl_mem) _bl_buf=0 _bl_mem=0 }
   if _gi_buf { _destroy_bound_buffer(_gi_buf,_gi_mem) _gi_buf=0 _gi_mem=0 }
   if _bl_scratch { free(_bl_scratch) _bl_scratch=0 }
   if _bl_sun { free(_bl_sun) _bl_sun=0 }
   _gi_addr=0 _gi_live=false _tpl_state=0
   _bl_addr=0 _bl_failed=false
}
