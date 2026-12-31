;; True same-command-buffer D32 recheck by optional VK_EXT_mesh_shader task.
;; Run ON/OFF with NY_UI_MESH_TASKS=1 NYTRIX_VK_HIZ=1
;; NYTRIX_VK_HIZ_CURRENT=0/1 NYTRIX_VK_ALLOW_HEADLESS=1
;; NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_UI_RENDER_FALLBACK=0.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.depth as depth
use core.os.render.backend.vk.geometry.tasks as tasks
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.geometry.meshlets as meshlets
use core.os.render.viewer.graphics.visibility.hiz as hiz

assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(320,240,"Same-frame HZB",0,false,false,1),"real Vulkan initialized")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK) && tasks.available(),"VK_EXT_mesh_shader available")
def active=common.env_truthy("NYTRIX_VK_HIZ_CURRENT")
def reversed=common.env_truthy("NYTRIX_VK_REVERSE_Z")

if active { assert(depth.task_layout(),"GPU HZB storage layout available") }
def ident=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def vp=[0.00625,0.0,0.0,0.0,0.0,-0.0083333333,0.0,0.0,0.0,0.0,1.0,0.0,-1.0,1.0,0.1,1.0]
def ptr v=zalloc(15*64)
def ptr idx=zalloc(1920*2)
gfx.push_vertex(v,40.0,20.0,0.0,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,64),280.0,20.0,0.0,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,128),160.0,220.0,0.0,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,192),158.0,117.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,256),162.0,117.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,320),160.0,123.0,0.7,0.0,0.0,gfx.WHITE)

;; Third meshlet straddles the occluder's sloping left edge. Some of its
;; footprint is background depth=1, so it must NOT be culled.
gfx.push_vertex(ptr_add(v,384),96.0,117.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,448),104.0,117.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,512),100.0,124.0,0.7,0.0,0.0,gfx.WHITE)

;; Meshlet 3 has a 50x45-pixel box, so old per-pixel-only HZB necessarily
;; failed open; the new GPU MAX pyramid can prove it fully hidden.
gfx.push_vertex(ptr_add(v,576),135.0,100.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,640),185.0,100.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,704),160.0,145.0,0.7,0.0,0.0,gfx.WHITE)

;; Meshlet 4 also has broad bounds, but crosses the occluder's sloping edge
;; into clear background. Its distant (depth=1) max-mip child must survive.
gfx.push_vertex(ptr_add(v,768),90.0,110.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,832),145.0,110.0,0.7,0.0,0.0,gfx.WHITE)
gfx.push_vertex(ptr_add(v,896),120.0,150.0,0.7,0.0,0.0,gfx.WHITE)
for i in range(128) {
   for j in range(3) {
      store16(idx,j,2*(3*i+j))
      store16(idx,3+j,2*(384+3*i+j))
      store16(idx,6+j,2*(768+3*i+j))
      store16(idx,9+j,2*(1152+3*i+j))
      store16(idx,12+j,2*(1536+3*i+j))
   }
}

def m=gfx.mesh_create_indexed(v,15,idx,1920,{"clustered":true,"mesh_tasks":true,"unlit":true,"no_cull":true})
assert(is_dict(m) && meshlets.meshlet_count(m.get("meshlet_data",0))==5 &&
   m.get("mesh_task_data",0),"five GPU task meshlets")

if active {
   assert(depth.pyramid_levels()>4 && depth.pyramid_word_offset(1)>depth.pyramid_word_offset(0),
      "actual GPU max-depth reduction pipeline and mip chain present")
}

def scene={}
mut int baseline_hash=0
mut int culled=0
mut int drawn=0
for frame in range(2) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin opaque frame")
   assert(postfx.prepare_scene(scene,ident,vp,gfx.BLACK,m,true),"same-frame opaque prepass")
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(ident)
   assert(gfx.draw_mesh(m),"second material pass uses real mesh tasks")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"record same-frame draw")
   assert(tasks.dispatches()==frame+1,"actual task stage dispatch")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"hardware framebuffer capture")
   def ptr p=fb.get("data")
   assert(p && load8(p,4*(120*320+160))>100 && load8(p,0)<10 &&
      load8(p,4*(120*320+98))>100 && load8(p,4*(112*320+100))>100,
      "front and both small/large partly uncovered pixels survive")
   mut int hash=2166136261
   for i in range(320*240*4) { hash=(hash^int(load8(p,i)))*16777619 }
   free(p)
   if frame==0 { baseline_hash=hash }
   else { assert(hash==baseline_hash,"successive task frames match image") }
   vk.wait_idle() ;; Ensures the diagnostic task counter is host visible.
   if active {
      def f64 foreground=depth.pyramid_depth_at(0,160,120)
      def f64 background=depth.pyramid_depth_at(0,0,0)
      assert((reversed ? foreground>0.7 && foreground<=1.0 && background<0.01 :
            foreground>0.0 && foreground<0.3 && background>0.99),
         "D32 level-zero captures foreground and uncovered far depth")
      mut sw=320
      mut sh=240
      for level in range(1,depth.pyramid_levels()) {
         def tw=(sw+1)/2
         def th=(sh+1)/2
         for px in [0,int(tw/2),tw-1] {
            for py in [0,int(th/2),th-1] {
               mut f64 expected=reversed ? 1.0 : 0.0
               for dy in range(2) {
                  for dx in range(2) {
                     def sx=2*int(px)+dx
                     def sy=2*int(py)+dy
                     if sx<sw && sy<sh {
                        def f64 child=depth.pyramid_depth_at(level-1,sx,sy)
                        if reversed ? child<expected : child>expected { expected=child }
                     }
                  }
               }
               def f64 diff=depth.pyramid_depth_at(level,int(px),int(py))-expected
               assert(diff>-1e-6 && diff<1e-6,
                  "every GPU max-mip level matches its 2x2 child reduction")
            }
         }
         sw=tw sh=th
      }
   }
   if active { assert(depth.task_culled()==2,"small and large occluded meshlets rejected by current-frame max HZB") }
   else { assert(depth.task_culled()==0,"disabled second pass leaves the task shader unchanged") }
   culled=depth.task_culled()
}

;; On the next frame, skipping the prepass MUST force a normal task draw:
;; a resident older D32 buffer is not proof of this frame's occluder set.
assert(gfx.begin_frame_clear(gfx.BLACK),"begin uncertified frame")
assert(hiz.active_revision()==0,"no stale revision at frame boundary")
gfx.set_view_proj(vp,true)
gfx.set_model_matrix(ident)
assert(gfx.draw_mesh(m),"uncertified task material draw")
assert(gfx.end_frame(),"submit without prepass")
assert(tasks.dispatches()==3,"uncertified frame used hardware task draw")
vk.wait_idle()
assert(depth.task_culled()==0,"no current-frame D32 cull without opaque prepass")

;; A valid opaque prepass with a different second-pass camera must fail open.
def shifted_vp=[0.00625,0.0,0.0,0.0,0.0,-0.0083333333,0.0,0.0,0.0,0.0,1.0,0.0,-0.875,1.0,0.1,1.0]
assert(gfx.begin_frame_clear(gfx.BLACK),"camera-transition frame")
assert(postfx.prepare_scene(scene,ident,vp,gfx.BLACK,m,true),"record prepass before camera change")
gfx.set_view_proj(shifted_vp,true)
gfx.set_model_matrix(ident)
assert(gfx.draw_mesh(m),"camera-changed task draw")
assert(gfx.end_frame(),"submit camera-changed task")
assert(tasks.dispatches()==4,"camera-changed task still submitted")
vk.wait_idle()
assert(depth.task_culled()==0,"current GPU pyramid requires exact camera VP match")

;; A changed caller revision without a new depth prepass is also unsafe.
assert(gfx.begin_frame_clear(gfx.BLACK),"revision-transition frame")
assert(postfx.prepare_scene(scene,ident,vp,gfx.BLACK,m,true),"prepass before revision invalidation")
assert(hiz.active_revision()>0,"opaque revision available for invalidation")
hiz.set_active_revision(hiz.active_revision()+1)
gfx.set_view_proj(vp,true)
gfx.set_model_matrix(ident)
assert(gfx.draw_mesh(m),"revised scene stays drawable")
assert(gfx.end_frame(),"submit invalidated revision")
assert(tasks.dispatches()==5,"revision mismatch submits normal task draw")
vk.wait_idle()
assert(depth.task_culled()==0,"no current-frame HZB when certified revision changed")

;; Vulkan's renderer always uses a negative-height viewport. A lopsided
;; projection must query the real depth rows, not their mirrored union.
def asymmetric_vp=[0.00625,0.0,0.0,0.0,0.0,-0.0083333333,0.0,0.0,0.0,0.0,1.0,0.0,-1.0,0.55,0.1,1.0]
assert(gfx.begin_frame_clear(gfx.BLACK),"asymmetric indexed reference begin")
gfx.set_view_proj(asymmetric_vp,false)
gfx.set_model_matrix(ident)
assert(gfx.draw_mesh(m),"asymmetric indexed reference")
gfx.request_frame_capture()
assert(gfx.end_frame(),"asymmetric reference submit")
def ptr asymmetric_ref=__ffi_untag_ptr(gfx.read_framebuffer().get("data"))
vk.wait_idle()
assert(gfx.begin_frame_clear(gfx.BLACK),"asymmetric task frame")
assert(postfx.prepare_scene(scene,ident,asymmetric_vp,gfx.BLACK,m,true),"asymmetric depth capture")
gfx.set_view_proj(asymmetric_vp,true)
gfx.set_model_matrix(ident)
assert(gfx.draw_mesh(m),"asymmetric task draw")
gfx.request_frame_capture()
assert(gfx.end_frame(),"asymmetric task submit")
def ptr asymmetric_gpu=__ffi_untag_ptr(gfx.read_framebuffer().get("data"))
vk.wait_idle()
assert(tasks.dispatches()==6 && asymmetric_ref && asymmetric_gpu &&
   memcmp(asymmetric_ref,asymmetric_gpu,320*240*4)==0,"asymmetric exact framebuffer parity")
print("ASYMMETRIC-HIZ",depth.task_culled())
assert(depth.task_culled()==(active ? 2 : 0),"hidden asymmetric meshlets rejected at actual Vulkan depth rows")
free(asymmetric_ref,asymmetric_gpu)
print("VULKAN-HIZ-CURRENT-OK active="+to_str(active)+" task_culled="+to_str(culled)+" hash="+to_str(baseline_hash))
vk.wait_idle()
assert(gfx.mesh_destroy(m),"GPU task allocations released")
free(idx) free(v)
gfx.shutdown()
