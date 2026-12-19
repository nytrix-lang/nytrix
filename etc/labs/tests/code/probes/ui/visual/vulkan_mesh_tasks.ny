;; Run on a Vulkan 1.2+ device supporting VK_EXT_mesh_shader with
;; NY_UI_MESH_TASKS=1 NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1.
use core
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.geometry.tasks as tasks

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"Mesh task shaders",0,false,false,1),"Vulkan window")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK) && tasks.available(),"real task/mesh device negotiated")

def vp=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def outside=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,10.0,0.0,0.0,1.0]
def ptr rgba=zalloc(16)
store32(rgba,0xff0000ff,0) store32(rgba,0xff00ff00,4)
store32(rgba,0xffff0000,8) store32(rgba,0xffffffff,12)
def int tex=gfx.texture_create_rgba(2,2,rgba,37,0)
free(rgba)
assert(tex>0,"texture for indexed fallback")

fn make_mesh(bool wide,bool mesh_tasks_enabled,int texture,bool nocull) dict {
   def int es=wide ? 4 : 2
   def ptr v=zalloc(9*64)
   def ptr idx=zalloc(1152*es)
   for c in range(3) {
      def int base=int(c)*192
      def f64 x=c==0 ? -0.5 : (c==1 ? 5.0 : 0.5)
      gfx.push_vertex(ptr_add(v,base),x-0.3,-0.5,0.5,0.0,0.0,gfx.WHITE)
      gfx.push_vertex(ptr_add(v,base+64),x+0.3,-0.5,0.5,1.0,0.0,gfx.WHITE)
      gfx.push_vertex(ptr_add(v,base+128),x,0.5,0.5,0.5,1.0,gfx.WHITE)
      for i in range(384) {
         if wide { store32(idx,c*3+i%3,(c*384+i)*es) }
         else { store16(idx,c*3+i%3,(c*384+i)*es) }
      }
   }
   def m=gfx.mesh_create_indexed(v,9,idx,1152,{"clustered":true,"mesh_tasks":mesh_tasks_enabled,"unlit":true,"no_cull":nocull,"index_type_u32":wide})
   assert(is_dict(m),"static geometry")
   m["tex_id"]=texture
   assert(bool(m.get("mesh_task_data",0))==mesh_tasks_enabled,"GPU resource selection")
   m
}

@effects(all)
fn capture(dict m,bool use_cull,list model,bool overlay=true) ptr {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin GPU frame")
   gfx.set_view_proj(vp,use_cull)
   gfx.set_model_matrix(model)
   assert(gfx.draw_mesh(m),"draw mesh")
   if overlay {
      ;; The subsequent ordinary 2D batch checks that the original
      ;; descriptor and push constant state is restored after mesh tasks.
      gfx.set_ortho_2d(0.0,320.0,240.0,0.0)
      gfx.draw_rect(2.0,2.0,16.0,16.0,gfx.WHITE)
   }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   def ptr pixels=__ffi_untag_ptr(fb.get("data"))
   pixels
}

@effects(all)
fn exercise(bool wide,bool nocull) {
   def reference=make_mesh(wide,false,-1,nocull)
   def task_mesh=make_mesh(wide,true,-1,nocull)
   def int before=tasks.dispatches()
   def ptr normal=__ffi_untag_ptr(capture(reference,false,vp))
   assert(normal && tasks.dispatches()==before,"indexed baseline")
   def ptr hardware=__ffi_untag_ptr(capture(task_mesh,true,vp))
   assert(hardware && tasks.dispatches()==before+1,"one hardware task draw")
   if memcmp(normal,hardware,320*240*4)!=0 {
      print("MESH-PARITY",wide,nocull)
      mut int differences=0
      mut int shown=0
      for i in range(320*240) {
         def a=load32(normal,i*4)
         def b=load32(hardware,i*4)
         if a!=b {
            differences+=1
            if shown<10 { print("DIFF",i%320,int(i/320),a,b) shown+=1 }
         }
      }
      print("DIFFERENCES",differences,"LEFT",load32(normal,4*(120*320+80)),load32(hardware,4*(120*320+80)),"RIGHT",load32(normal,4*(120*320+240)),load32(hardware,4*(120*320+240)),"OVERLAY",load32(normal,4*(10*320+10)),load32(hardware,4*(10*320+10)))
   }
   assert(memcmp(normal,hardware,320*240*4)==0,"untextured mesh and following UI batch match indexed draw")
   if nocull { assert(load32(hardware,4*(120*320+80))==0xffffffff,"visible meshlet rasterized") }
   free(hardware) free(normal)
   def ptr empty_reference=__ffi_untag_ptr(capture(reference,false,outside,false))
   def ptr empty_hardware=__ffi_untag_ptr(capture(task_mesh,true,outside,false))
   assert(empty_reference && empty_hardware && tasks.dispatches()==before+2,"fully outside still executes task stage")
   assert(memcmp(empty_reference,empty_hardware,320*240*4)==0,"all-outside result matches")
   free(empty_reference) free(empty_hardware)
   ;; Alpha uses the established indexed pipeline.
   task_mesh["alpha_u32"]=2
   def ptr alpha=__ffi_untag_ptr(capture(task_mesh,true,vp))
   assert(alpha && tasks.dispatches()==before+2,"transparent material falls back")
   free(alpha)
   task_mesh["alpha_u32"]=0
   task_mesh["tex_id"]=tex
   def ptr textured=__ffi_untag_ptr(capture(task_mesh,true,vp))
   assert(textured && tasks.dispatches()==before+2,"textured material falls back")
   free(textured)
   vk.wait_idle()
   assert(gfx.mesh_destroy(task_mesh) && !task_mesh.get("mesh_task_data",0),"release task mesh")
   assert(gfx.mesh_destroy(reference),"release reference")
}

exercise(false,true)
exercise(true,true)
exercise(true,false)
gfx.texture_destroy(tex)
gfx.shutdown()
print("VULKAN-MESH-TASKS-OK")
