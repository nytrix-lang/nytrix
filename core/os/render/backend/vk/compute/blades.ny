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
module core.os.render.backend.vk.compute.blades(ready,record,record_sky_only,address,probes,buffer,push_meadow,release,tree_templates,voxel_trees_active,gi_buffer,inst_offset,vox_far_cmd_offset,vox_merged_cmd_offset)
use core
use core.os.render.viewer.graphics.geometry.relief as relief
use core.os.render.backend.vk.vulkan
use core.os.render.backend.vk.state (_device,_bda_enabled,_current_frame,MAX_FRAMES_IN_FLIGHT)
use core.os.render.backend.vk.buffers (create_gpu_storage_buffer,_destroy_bound_buffer,mapped_commands,buffer_device_address)
use core.os.render.backend.vk.pipeline (create_shader_module_from_source,_shader_ui_source_text)
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.backend.vk.compute.tree_lod as tree_lod
use core.os.render.backend.vk.compute.queues as async_compute

;; Capacities match the shader's NEAR_CAP and the mid band's 616 x 616 cells.
def int NEAR_CAP=62500
def int MID_CAP=379456
def int CULL_INST_OFF=32+(NEAR_CAP+MID_CAP)*64
def int TREE_CAP=2180
def int ROCK_CAP=2484
def int VOX_TREE_CAP=2180
def int VOX_ROCK_CAP=2484
def int INST_BYTES=64+TREE_CAP*48+ROCK_CAP*32+VOX_TREE_CAP*32+VOX_ROCK_CAP*32
def int BYTES=CULL_INST_OFF+INST_BYTES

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

;; Six vec4s at the tail hold per-frame sky/sun/light constants (meadow.glsl FRAME_SKY).
;; Followed by Chlorophyll-style voxel tree templates (15 x 36 vec4), far individual
;; voxel instances (2048 x 2 vec4), horizon crowns (16384 x 2 vec4),
;; and unified GI voxel tree records (884 x 2 vec4).
def int VOX_VEC4=640 ;; meadow.glsl VOX_W*VOX_H*VOX_W/64 (32 x 40 x 32 voxels)
def int VOX_FAR_CAP=2048
def int VOX_MERGED_CAP=16384
def int VOX_FLAG_VEC4=GI_PROBES*4+884*2+CELL_RECORDS*2+1+32+32*1024*2+98304*3+TPL_CAPTURE*3+6
def int VOX_FAR_CMDS_VEC4=VOX_FLAG_VEC4+1+15*VOX_VEC4
def int VOX_MERGED_CMDS_VEC4=VOX_FAR_CMDS_VEC4+1
def int GI_BYTES=(VOX_MERGED_CMDS_VEC4+1+VOX_FAR_CAP*2+VOX_MERGED_CAP*2+884*2)*16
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
mut bool _sky_live=false
mut bool _gi_proxies_built=false
mut bool _vox_baked=false
mut bool _bl_voxel_on=false
mut int _gi_warm=0
mut int _gi_slice=0
mut bool _cell_valid=false
mut f64 _cell_ex=0.0
mut f64 _cell_ey=0.0
mut f64 _cell_ez=0.0
mut f64 _cell_fx=0.0
mut f64 _cell_fy=0.0
mut f64 _cell_fz=0.0
mut int _cell_tpl= -1
mut f64 _gi_ex=0.0
mut f64 _gi_ey=0.0
mut f64 _gi_ez=0.0
mut f64 _gi_sx=0.0
mut f64 _gi_sy=0.0
mut f64 _gi_sz=0.0
mut bool _gi_pos_valid=false

;; Slices traced since the light last changed, and the storm they were lit by.
mut int _gi_still=0
mut f64 _gi_sweeps=0.0
mut f64 _gi_storm=0.0
mut ?ptr _bl_sun=0
mut int _bl_frame=0
mut int _bl_rebuild_cells=1
mut ?ptr _bl_scratch=0
mut ?ptr _bl_push_buf=0

;; Far-tree templates: 0 not started, 1 captured this frame, 2 ready, 3 failed.
mut int _tpl_state=0

fn tree_templates() bool { _gi_live && _tpl_state==2 && !profile.env_truthy_cached("NY_TREE_STANDINS") }

fn voxel_trees_active() bool { _gi_live && _vox_baked && _bl_voxel_on }

fn vox_far_cmd_offset() int { VOX_FAR_CMDS_VEC4*16 }

fn vox_merged_cmd_offset() int { VOX_MERGED_CMDS_VEC4*16 }

fn gi_buffer() ?handle { _gi_buf }

fn address() int { _bl_addr }

fn probes() int { (_gi_live || _sky_live) ? _gi_addr : 0 }

fn buffer() ?handle { _bl_buf }

fn inst_offset() int { CULL_INST_OFF }

fn _shader() str {
   def text=_shader_ui_source_text("meadow.glsl")
   if text.len==0 { return "" }
   replace(text,"#version 450","#version 450\n#define NY_VERTEX 1\n#define NY_BLADES 1")
}

fn ready() bool {
   "Create the compute pipeline and record buffer once. False when unavailable."
   if _bl_failed || !_device || !_bda_enabled { return false }
   if _bl_pipe { return true }
   if profile.env_present_cached("NY_MEADOW_BLADE_CULL") && !profile.env_truthy_cached("NY_MEADOW_BLADE_CULL") { return false }
   ;; Any failure below disables the cull for the session; the bands keep
   ;; their direct per-vertex path.
   ;; A partial pipeline must never become ready on the next frame:
   ;; reset mode writes through BOTH device addresses, even with GI off.
   if _create() { return true }
   release()
   _bl_failed=true
   false
}

fn _create() bool {
   def ptr p=zalloc(512)
   if !p { return false }
   defer { free(p) }
   ;; One compute push-constant range covering the shader's 256-byte block.
   store32(p,32,0) store32(p,0,4) store32(p,256,8)
   def li=VkPipelineLayoutCreateInfo(0,0,1,p)
   if !li { return false }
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
   if !stage { destroy_shader_module(_device,shader,0) return false }
   store32(p,29,0) memcpy(p+24,stage,48)
   free(stage)
   store64_h(p,_bl_layout,72) store32(p,-1,88)
   def prc=create_compute_pipelines(_device,0,1,p,0,p+136)
   destroy_shader_module(_device,shader,0)
   if prc!=0 { return false }
   _bl_pipe=load64_h(p,136)
   def buf=create_gpu_storage_buffer(0,BYTES,0x100)
   if !is_dict(buf) { return false }
   _bl_buf=buf.get("handle",0) _bl_mem=buf.get("memory",0)
   _bl_addr=int(buf.get("address",0))
   if !_bl_buf || _bl_addr==0 { return false }
   _bl_scratch=zalloc(320)
   if !_bl_scratch { return false }
   ;; Probes start invalid (zero), so the first frames fall back to the
   ;; painted fill until each probe has been traced once.
   def ptr zero=zalloc(GI_BYTES)
   if !zero { return false }
   ;; Indirect source for the voxel/template draws; transfer source for tree_lod's readback.
   ;; Share with the async compute family when available so steady-state GI (mode 98)
   ;; overlaps with graphics passes instead of stalling the graphics queue.
   def int share_fam=async_compute.available() ? async_compute.queue_family() : -1
   def gi=create_gpu_storage_buffer(zero,GI_BYTES,0x100|0x1,share_fam)
   free(zero)
   if !is_dict(gi) { return false }
   _gi_buf=gi.get("handle",0) _gi_mem=gi.get("memory",0)
   _gi_addr=int(gi.get("address",0))
   if !_gi_buf || _gi_addr==0 { return false }
   true
}

fn _barrier(any cb,int src,int dst,int a,int b) {
   def ptr p=_bl_scratch+256
   memset(p,0,24) store32(p,46,0) store32(p,a,16) store32(p,b,20)
   cmd_pipeline_barrier(cb,src,dst,0,1,p,0,0,0,0)
}

;; Each frame slot has its own coherent copy. The slot fence has
;; completed before recording, so an edit cannot race a previous draw.
mut ptr _relief_map=0
mut int _relief_addr=0
mut list _versions=[-1,-1,-1,-1]

fn _relief_buffer() int {
   if !_bda_enabled { return 0 }
   if !_relief_map {
      _relief_map=mapped_commands(MAX_FRAMES_IN_FLIGHT*relief.bytes,0x20000)
      if !_relief_map { return 0 }
      _relief_addr=buffer_device_address(load64_h(_relief_map,0))
      relief.enable(_relief_addr!=0)
   }
   if !_relief_addr || !relief.data() { return 0 }
   def int frame=int(_current_frame)
   if frame<0 || frame>=MAX_FRAMES_IN_FLIGHT { return 0 }
   def int off=frame*relief.bytes
   if int(_versions[frame])!=relief.revision {
      memcpy(load64(_relief_map,16)+off,relief.data(),relief.bytes)
      _versions[frame]=relief.revision
      _cell_valid=false _gi_warm=0 _gi_proxies_built=false
   }
   _relief_addr+off
}

fn _stage(ptr pc) {
   memcpy(_bl_scratch,pc,256)
   memcpy(_bl_scratch+224,_bl_sun,16)
   store32(_bl_scratch,_bl_frame,128)
   store32(_bl_scratch,_bl_rebuild_cells,132)
   store32(_bl_scratch,4,136)
   store32(_bl_scratch,_bl_voxel_on ? 1 : 0,140)
   store64(_bl_scratch,_relief_buffer(),144)
   store64(_bl_scratch,_bl_addr,240)
   store64(_bl_scratch,_gi_addr,248)
}

fn push_meadow(any cb,?handle pipe_layout,ptr lights) bool {
   "Push the meadow draw's sun key and record/probe addresses (bytes 224..255)."
   if !cb || !pipe_layout || !lights { return false }
   if !_bl_push_buf { _bl_push_buf=zalloc(40) }
   if !_bl_push_buf { return false }
   def ptr p=_bl_push_buf
   memcpy(p,lights+480,16)
   store64(p,_bl_addr,16)
   store64(p,probes(),24)
   store64(p,_relief_buffer(),32)
   cmd_push_constants(cb,pipe_layout,1|16,144,8,p+32)
   cmd_push_constants(cb,pipe_layout,1|16,224,32,p)
   true
}

fn record(any cb,ptr near,ptr mid,ptr sun,int frame) bool {
   "Cull both bands and update the probe GI outside a render pass. near/mid hold each band's 256-byte push constants; sun is scene.sun."
   if !cb || !near || !mid || !sun || !ready() { return false }
   if !_bl_sun { _bl_sun=zalloc(16) }
   if !_bl_sun { return false }
   memcpy(_bl_sun,sun,16)
   _bl_frame=frame
   def int cells_near=int(load32_f32(near,92))&1023
   def int cells_mid=int(load32_f32(mid,92))&1023
   if cells_near==0 || cells_mid==0 || cells_near*cells_near>NEAR_CAP || cells_mid*cells_mid>MID_CAP { return false }
   _=_relief_buffer()
   ;; Determine whether CELL_RECS/TPL_DRAWS and GI need updating this frame.
   def f64 ex=load32_f32(near,64),ey=load32_f32(near,68),ez=load32_f32(near,72)
   def f64 fx=load32_f32(near,96),fy=load32_f32(near,100),fz=load32_f32(near,104)
   def f64 sx=load32_f32(sun,0),sy=load32_f32(sun,4),sz=load32_f32(sun,8)
   def f64 cdx=ex-_cell_ex,cdy=ey-_cell_ey,cdz=ez-_cell_ez
   def f64 fdot=fx*_cell_fx+fy*_cell_fy+fz*_cell_fz
   def bool vox_en=!profile.env_present_cached("NY_VOXEL_TREES") || profile.env_truthy_cached("NY_VOXEL_TREES")
   _bl_voxel_on=vox_en
   mut bool rebuild_cells=true
   if _cell_valid && !profile.env_truthy_cached("NY_NO_CELL_CACHE") &&
   _tpl_state==_cell_tpl && cdx*cdx+cdy*cdy+cdz*cdz<4.0 && fdot>0.998 {
      rebuild_cells=false
   }
   if vox_en && !_vox_baked { rebuild_cells=true }
   _bl_rebuild_cells=rebuild_cells ? 1 : 0
   mut bool run_gi=true
   mut int gi_stride=4
   def f64 gdx=ex-_gi_ex,gdy=ey-_gi_ey,gdz=ez-_gi_ez
   def f64 dsx=sx-_gi_sx,dsy=sy-_gi_sy,dsz=sz-_gi_sz
   def f64 gdist2=gdx*gdx+gdy*gdy+gdz*gdz
   def f64 sdist2=dsx*dsx+dsy*dsy+dsz*dsz
   if _gi_pos_valid && gdist2>64.0 { _gi_warm=0 }
   ;; Each trace keeps 0.82 of the old light, so 24 full rounds settle it
   ;; (<1% residual). Once steady (camera, sun and storm unchanged), trace at
   ;; stride 16 every 32nd frame on async compute; when fully converged, stop
   ;; until something moves.
   def f64 storm=load32_f32(near,108),dst=storm-_gi_storm
   if gdist2>=0.01 || sdist2>=0.0000001 || dst*dst>=0.000001 || _gi_warm<8 || !_gi_proxies_built {
      _gi_still=0
      _gi_sweeps=0.0
   }
   if _gi_sweeps>=24.0 && !profile.env_truthy_cached("NY_GI_ALWAYS") {
      gi_stride=16
      run_gi=false
   } elif _gi_warm>=8 && !profile.env_truthy_cached("NY_GI_ALWAYS") &&
   gdist2<1.0 && sdist2<0.000004 {
      gi_stride=16
      run_gi=(frame&31)==0
   }
   def bool gi_on=!profile.env_present_cached("NY_MEADOW_GI") || profile.env_truthy_cached("NY_MEADOW_GI")
   ;; The previous frame's draws read the records, the indirect commands
   ;; and (in fragments) the probes.
   _barrier(cb,0x2|0x8|0x80|0x800,0x800,0x1|0x20|0x40,0x20|0x40)
   cmd_bind_pipeline(cb,1,_bl_pipe)
   ;; Mode 99: reset both draw commands (and TPL_DRAWS only when rebuilding cells).
   _stage(near)
   store32_f32(_bl_scratch,99.0,84)
   cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
   cmd_dispatch(cb,1,1,1)
   _barrier(cb,0x800,0x800,0x40,0x20|0x40)
   _sky_live=true
   ;; Bake voxel tree templates (mode 92) and tree envelopes/voxel records (mode 97)
   ;; BEFORE blade cull (modes 1/2) so frame 0 reads initialized VOX_FLAG/GI_VOX_TREES
   ;; with no WAR/WAW race against mode 92/97.
   if gi_on {
      ;; Mode 92: bake 15 x 32x40x32 2-bit voxel tree templates once on GPU.
      if vox_en && !_vox_baked {
         _stage(near)
         store32_f32(_bl_scratch,92.0,84)
         cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
         cmd_dispatch(cb,(15*VOX_VEC4+63)/64,1,1)
         _barrier(cb,0x800,0x800,0x40,0x20|0x40)
         _vox_baked=true
         _gi_proxies_built=false
      }
      ;; Mode 97: tree envelopes + voxel tree records (static, wind ignored) — build once.
      if !_gi_proxies_built {
         _stage(near)
         store32_f32(_bl_scratch,97.0,84)
         cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
         cmd_dispatch(cb,(884+63)/64,1,1)
         _barrier(cb,0x800,0x800,0x40,0x20|0x40)
         _gi_proxies_built=true
      }
   }
   _stage(near)
   cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
   cmd_dispatch(cb,(cells_near*cells_near+63)/64,1,1)
   _stage(mid)
   cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
   cmd_dispatch(cb,(cells_mid*cells_mid+63)/64,1,1)
   if gi_on {
      ;; Far-tree templates: captured once (mode 95), read back and
      ;; simplified on the next frame, before this frame's placement.
      if !vox_en && _tpl_state==1 {
         _tpl_state=tree_lod.build(_gi_buf) ? 2 : 3
         rebuild_cells=true
         _bl_rebuild_cells=1
         ;; The upload's transfer writes feed placement, draws and indirect reads.
         _barrier(cb,0x1000,0x800|0x8|0x2,0x1000,0x20|0x1)
      }
      if !vox_en && _tpl_state==0 && !profile.env_truthy_cached("NY_TREE_STANDINS") {
         _stage(near)
         store32_f32(_bl_scratch,95.0,84)
         cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
         cmd_dispatch(cb,(TPL_CAPTURE+63)/64,1,1)
         ;; Make the capture visible to next frame's readback copy.
         _barrier(cb,0x800,0x1000,0x40,0x800)
         _tpl_state=1
      }
      ;; Mode 96: the open world's placement records (cached while camera steady).
      ;; Mode 91: merged hillside voxel forest clusters (cached with mode 96).
      if rebuild_cells {
         _stage(near)
         store32_f32(_bl_scratch,96.0,84)
         cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
         cmd_dispatch(cb,(CELL_RECORDS+63)/64,1,1)
         if vox_en && _vox_baked {
            _stage(near)
            store32_f32(_bl_scratch,91.0,84)
            cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
            cmd_dispatch(cb,(72*72*2+63)/64,1,1)
         }
         _cell_ex=ex _cell_ey=ey _cell_ez=ez
         _cell_fx=fx _cell_fy=fy _cell_fz=fz
         _cell_tpl=_tpl_state _cell_valid=true
      }
      ;; Mode 98 reads GI_TREES (built once above) and probes, not CELL_RECS.
      if run_gi {
         _stage(near)
         store32(_bl_scratch,_gi_slice,128)
         store32(_bl_scratch,gi_stride,136)
         store32_f32(_bl_scratch,98.0,84)
         def int gi_groups=(GI_PROBES/gi_stride+63)/64
         mut bool sent_async=false
         if _gi_warm>=8 && async_compute.available() && relief.revision==0 && !profile.env_truthy_cached("NY_VK_NO_ASYNC_GI") {
            def int slot=int(_current_frame)
            def ?handle acb=async_compute.begin(slot)
            if acb {
               store64(_bl_scratch,0,144)
               cmd_bind_pipeline(acb,1,_bl_pipe)
               cmd_push_constants(acb,_bl_layout,32,0,256,_bl_scratch)
               cmd_dispatch(acb,gi_groups,1,1)
               sent_async=async_compute.submit(slot,false)
            }
         }
         if !sent_async {
            cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
            cmd_dispatch(cb,gi_groups,1,1)
         }
         _gi_slice+=1
         _gi_warm+=1
         _gi_still+=1
         _gi_sweeps+=1.0/float(gi_stride)
         _gi_storm=storm
         _gi_ex=ex _gi_ey=ey _gi_ez=ez
         _gi_sx=sx _gi_sy=sy _gi_sz=sz
         _gi_pos_valid=true
      }
      _gi_live=true
   }
   ;; Wait for CELL_RECS (mode 96) before culling trees (94) and boulders (93).
   if rebuild_cells { _barrier(cb,0x800,0x800,0x40,0x20|0x40) }
   _stage(near)
   store32_f32(_bl_scratch,94.0,84)
   cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
   cmd_dispatch(cb,(TREE_CAP+63)/64,1,1)
   store32_f32(_bl_scratch,93.0,84)
   cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
   cmd_dispatch(cb,(ROCK_CAP+63)/64,1,1)
   ;; Records feed the vertex shader; counts feed the indirect draws; the
   ;; probes feed the meadow fragments.
   _barrier(cb,0x800,0x2|0x8|0x80,0x40,0x1|0x20)
   true
}

fn ready_sky() bool {
   "Create the compute pipeline and probe buffer for per-frame FRAME_SKY hoisting."
   if _bl_failed || !_device || !_bda_enabled { return false }
   if _bl_pipe { return true }
   if _create() { return true }
   release()
   _bl_failed=true
   false
}

fn record_sky_only(any cb,ptr near,ptr sun,int frame) bool {
   "Compute only the 6 frame-constant sky/sun/light vec4s (FRAME_SKY) once per frame."
   if !cb || !near || !sun || !ready_sky() { return false }
   if !_bl_sun { _bl_sun=zalloc(16) }
   if !_bl_sun { return false }
   memcpy(_bl_sun,sun,16)
   _bl_frame=frame
   _bl_rebuild_cells=0
   _bl_voxel_on=false
   _barrier(cb,0x2|0x8|0x80|0x800,0x800,0x1|0x20|0x40,0x20|0x40)
   cmd_bind_pipeline(cb,1,_bl_pipe)
   _stage(near)
   store32(_bl_scratch,0,136)
   store32_f32(_bl_scratch,99.0,84)
   cmd_push_constants(cb,_bl_layout,32,0,256,_bl_scratch)
   cmd_dispatch(cb,1,1,1)
   _barrier(cb,0x800,0x2|0x8|0x80,0x40,0x1|0x20)
   _sky_live=true
   true
}

fn release() {
   if async_compute.available() {
      for i in range(MAX_FRAMES_IN_FLIGHT) { _=async_compute.wait(i) }
   }
   relief.enable(false)
   if _relief_map {
      unmap_memory(_device,load64_h(_relief_map,8))
      _=_destroy_bound_buffer(load64_h(_relief_map,0),load64_h(_relief_map,8))
      free(_relief_map) _relief_map=0 _relief_addr=0 _versions=[-1,-1,-1,-1]
   }
   if _bl_pipe { destroy_pipeline(_device,_bl_pipe,0) _bl_pipe=0 }
   if _bl_layout { destroy_pipeline_layout(_device,_bl_layout,0) _bl_layout=0 }
   if _bl_buf { _destroy_bound_buffer(_bl_buf,_bl_mem) _bl_buf=0 _bl_mem=0 }
   if _gi_buf { _destroy_bound_buffer(_gi_buf,_gi_mem) _gi_buf=0 _gi_mem=0 }
   if _bl_scratch { free(_bl_scratch) _bl_scratch=0 }
   if _bl_push_buf { free(_bl_push_buf) _bl_push_buf=0 }
   if _bl_sun { free(_bl_sun) _bl_sun=0 }
   _gi_addr=0 _gi_live=false _sky_live=false _gi_proxies_built=false _vox_baked=false _bl_voxel_on=false _tpl_state=0
   _gi_warm=0 _gi_slice=0 _gi_pos_valid=false _cell_valid=false _cell_tpl= -1 _gi_still=0 _gi_sweeps=0.0
   _bl_addr=0 _bl_failed=false
}
