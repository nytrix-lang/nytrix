;; CPU-only layout: NY_UPLOAD_CPU_ONLY=1 ny --run=jit this-file.ny
;; Real GPU: NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; NYTRIX_VK_STAGING_MB=16 NYTRIX_VK_PAIRED_UPLOADS=1 (repeat with 0)
;; Use VK_LAYER_KHRONOS_validation with synchronization validation separately
;; from timing. The staging-capacity setting bounds the large fallback case.
use core
use core.common as common
use core.os (exit,ticks,file_write)
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.buffers as buffers
use core.os.render.backend.vk.vulkan

fn _layout() {
   assert(buffers._paired_staging_offset(192,6,198)==192,"odd u16 count at exact capacity")
   assert(buffers._paired_staging_offset(192,12,204)==192,"u32 at exact capacity")
   assert(buffers._paired_staging_offset(193,6,202)==196,"aligned second range")
   assert(buffers._paired_staging_offset(193,6,201)== -1,"padding consumes capacity")
   assert(buffers._paired_staging_offset(192,6,197)== -1,"one byte over capacity")
   assert(buffers._paired_staging_offset(193,6,192)== -1,"vertex too large")
   assert(buffers._paired_staging_offset(0,6,200)== -1 &&
      buffers._paired_staging_offset(192,0,200)== -1 &&
      buffers._paired_staging_offset(192,6,-1)== -1,"invalid sizes")
   assert(buffers._paired_staging_offset(2305843009213693950,2,2305843009213693951)== -1,"alignment overflow")
}

fn _vertices(ptr data,int count) {
   ;; Nonzero sentinel bytes beyond the triangle, including the final vertex.
   memset(data,0x6d,count*64)
   memset(data,0,192)
   gfx.push_vertex(data,40.0,20.0,0.0,0.0,0.0,gfx.WHITE)
   gfx.push_vertex(data+64,280.0,20.0,0.0,0.0,0.0,gfx.WHITE)
   gfx.push_vertex(data+128,160.0,220.0,0.0,0.0,0.0,gfx.WHITE)
}

fn _readback(any buf,ptr expected,int size) {
   def ptr rb=buffers.mapped_readback(size)
   assert(rb,"coherent transfer destination")
   def ptr data=load64(rb,16)
   memset(data,0x9b,size)
   assert(buffers._copy_buffer(buf,load64_h(rb,0),size,true),"copy actual device bytes")
   assert(memcmp(data,expected,size)==0,"exact device bytes including destination offset zero")
   unmap_memory(vks._device,load64_h(rb,8))
   destroy_buffer(vks._device,load64_h(rb,0),0)
   free_memory(vks._device,load64_h(rb,8),0)
   free(rb)
}

fn _create(ptr vertices,int count,ptr indices,bool u32,int expected_submissions) dict {
   def int before=buffers.upload_submissions()
   def b=vk.create_static_indexed_buffer(vertices,count,indices,3,{"index_type_u32":u32,"transfer_src":true})
   assert(is_dict(b) && b.get("handle",0) && b.get("ibuf",0),"resident indexed pair")
   assert(int(b.get("offset",0))==0 && int(b.get("ioffset",0))==0 &&
      int(b.get("count",0))==count && int(b.get("index_count",0))==3 &&
      bool(b.get("index_type_u32",false))==u32,"descriptor destination offsets and index width")
   assert(buffers.upload_submissions()-before==expected_submissions,"actual upload submission count")
   b
}

fn _capture(dict b) ptr {
   assert(gfx.begin_frame_clear(gfx.BLACK),"start indexed frame")
   gfx.set_ortho_2d(0.0,320.0,240.0,0.0)
   gfx.set_unlit(true)
   vk.bind_default_texture()
   vk.set_vertex_color_mode(1)
   ;; Raw GPU draw deliberately bypasses the static descriptor's CPU copies.
   assert(vk.draw_static_buffer_indexed_raw(int(b["handle"]),0,int(b["ibuf"]),0,3,false,1.0,0,
         b.get("index_type_u32",false) ? 1 : 0),"real indexed GPU draw")
   assert(gfx.request_frame_capture() && gfx.end_frame(),"submit and capture")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width",0))==320 && int(fb.get("height",0))==240,"framebuffer size")
   def ptr pixels=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(pixels && load8(pixels,4*(120*320+160))>100 && load8(pixels,0)<10,"visible triangle and background")
   pixels
}

fn _large(int count,ptr indices,ptr reference,int submissions) {
   def ptr vertices=malloc(count*64)
   assert(vertices,"bounded large source")
   _vertices(vertices,count)
   def b=_create(vertices,count,indices,false,submissions)
   ;; Draw before any diagnostic transfer dependency can mask a missing
   ;; upload-to-draw visibility dependency.
   def ptr pixels=_capture(b)
   assert(memcmp(pixels,reference,320*240*4)==0,"oversized fallback draw parity")
   assert(vk.wait_idle(),"retire large draw")
   _readback(b["handle"],vertices,count*64)
   _readback(b["ibuf"],indices,6)
   vk.destroy_static_buffer(b)
   free(pixels) free(vertices)
}

_layout()

if common.env_truthy("NY_UPLOAD_CPU_ONLY") {
   print("PAIRED-UPLOAD-LAYOUT-OK")
   exit(0)
}

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"Paired upload",0,false,false,1),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan backend")
def int cap=int(vks._staging_capacity)
assert(cap==16*1024*1024,"set NYTRIX_VK_STAGING_MB=16 for bounded fallback")
def int expected=!common.env_present("NYTRIX_VK_PAIRED_UPLOADS") || common.env_truthy("NYTRIX_VK_PAIRED_UPLOADS") ? 1 : 2
def ptr v=malloc(256), v2=malloc(256), i16=malloc(6), i32=malloc(12)
assert(v && v2 && i16 && i32,"small sources")
_vertices(v,4)
_vertices(v2,4)

;; Different unused fourth vertices make a stale staging read observable
;; without changing the triangle that both indexed draws produce.
memset(v2+192,0xa7,64)
store16(i16,0,0) store16(i16,1,2) store16(i16,2,4)
store32(i32,0,0) store32(i32,1,4) store32(i32,2,8)
def b16=_create(v,4,i16,false,expected)
def b32=_create(v2,4,i32,true,expected)

;; Draw before readback barriers, then compare actual uploaded bytes after
;; the second upload has overwritten the first pair's staging ranges.
def ptr ref=_capture(b16), other=_capture(b32)
assert(memcmp(ref,other,320*240*4)==0,"u16/u32 framebuffer parity")
print("PAIRED-UPLOAD",expected,"submissions per small mesh",gfx._snapshot_hash_line(ref,320,240))
def str frame_path=common.env_trim("NY_UPLOAD_FRAME_PATH")

if frame_path!="" {
   def pixels=bytes(320*240*4)
   memcpy(pixels,ref,320*240*4)
   match file_write(frame_path,pixels) {
      ok(n) -> { assert(n==320*240*4,"write exact RGBA frame for cross-mode cmp") }
      err(code) -> { panic("frame write failed: "+to_str(code)) }
   }
}

free(other)
assert(vk.wait_idle(),"retire small draws")
_readback(b16["handle"],v,256) _readback(b16["ibuf"],i16,6)
_readback(b32["handle"],v2,256) _readback(b32["ibuf"],i32,12)
vk.destroy_static_buffer(b16) vk.destroy_static_buffer(b32)

;; Both allocations fit separately but not together, then a chunked vertex.
_large(cap/64,i16,ref,2)
_large(cap/64+1,i16,ref,3)
free(ref)

;; Time a controlled upload-only workload after warmup. Allocations, CPU
;; shadows, and actual bytes are identical in both runs. No draws/readbacks
;; inside timing. Report time separately from the counted submit reduction.
def int n=common.env_int_clamped("NY_UPLOAD_ITERATIONS",906,1,4096)
mut list meshes=[]
def int base=buffers.upload_submissions(), start=ticks()
for i in range(n) {
   def b=vk.create_static_indexed_buffer(v,3,i16,3)
   assert(is_dict(b),"benchmark resident mesh")
   meshes=meshes.append(b)
}

def int elapsed=ticks()-start
assert(buffers.upload_submissions()-base==n*expected,"actual benchmark submission count")
print("PAIRED-UPLOAD-BENCH meshes",n,"submissions",buffers.upload_submissions()-base,"elapsed_us",elapsed/1000)
for b in meshes { vk.destroy_static_buffer(b) }
free(v) free(v2) free(i16) free(i32)
gfx.shutdown()
print("VULKAN-PAIRED-UPLOAD-OK")
