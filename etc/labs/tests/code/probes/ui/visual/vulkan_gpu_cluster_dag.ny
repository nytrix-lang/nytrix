;; Run on a real Vulkan device (including Radeon headless).
use core
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.math.parse.3d.meshopt as dag
use core.os.render.backend.vk.geometry.tasks as tasks

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"Cluster DAG",0,false,false,1),"Vulkan window")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real Vulkan backend")
def int w=17
def int h=9
def int source_indices=768
def list identity=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def list small=[0.1,0.0,0.0,0.0,0.0,0.1,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]
def list perspective=[1.0,0.0,0.0,0.25,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]

fn make_mesh(bool use_dag,bool wide) dict {
   def int es=wide ? 4 : 2
   def ptr v=zalloc(w*h*64)
   def ptr ix=zalloc(source_indices*es)
   for y in range(h) {
      for x in range(w) {
         def int k=y*w+x
         def f64 px=x<=8 ? -0.3+float(x)*0.025 : -0.1+float(x-8)*0.12
         gfx.push_vertex(ptr_add(v,k*64),px,-0.4+float(y)*0.1,0.5,0.0,0.0,gfx.WHITE)
      }
   }
   mut int i=0
   for side in range(2) {
      for y in range(h-1) {
         for x in range(8) {
            def int k=y*w+x+side*8
            def list tri=[k,k+1,k+w,k+1,k+w+1,k+w]
            for id in tri {
               if wide { store32(ix,int(id),i*es) } else { store16(ix,int(id),i*es) }
               i+=1
            }
         }
      }
   }
   assert(i==source_indices,"fixture source triangle count")
   def dict opts={"unlit":true,"no_cull":true,"clustered":false,"mesh_tasks":use_dag,
      "cluster_dag":use_dag,"cluster_lod_pixels":48.0,"index_type_u32":wide}
   def m=gfx.mesh_create_indexed(v,w*h,ix,i,opts)
   assert(is_dict(m) && bool(m.get("mesh_dag_data",0))==use_dag,"DAG allocation and upload")
   assert(bool(m.get("mesh_dag_task_data",0))==use_dag,"GPU DAG resource")
   m
}

@effects(all)
fn capture(dict m,list model,bool cull,int expected,list vp=identity) ptr {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_view_proj(vp,cull)
   gfx.set_model_matrix(model)
   assert(gfx.draw_mesh(m),"draw mesh")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def dict stats=vk.frame_stats()
   assert(int(stats.get("triangles",-1))==expected,"actual indexed triangle count: "+to_str(stats.get("triangles"))+" expected "+to_str(expected))
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   def ptr px=__ffi_untag_ptr(fb.get("data"))
   px
}

@effects(all)
fn exercise(bool wide) {
   def reference=make_mesh(false,wide)
   def reduced=make_mesh(true,wide)
   def int before=tasks.dag_dispatches()
   def ptr normal=__ffi_untag_ptr(capture(reference,identity,false,256))
   def ptr mixed=__ffi_untag_ptr(capture(reduced,identity,true,256))
   assert(tasks.dag_dispatches()==before+1 && dag.cut_count(reduced.get("mesh_dag_data"))==0,"GPU-only cut recorded")
   assert(memcmp(normal,mixed,320*240*4)==0,"mixed GPU coverage")
   free(normal,mixed)
   reduced["mesh_dag_debug"]=true
   reduced["vc_mode"]=1
   def ptr diagnostic=__ffi_untag_ptr(capture(reduced,identity,true,256))
   print("colors",load32(diagnostic,(120*320+130)*4),load32(diagnostic,(120*320+200)*4))
   assert(load32(diagnostic,(120*320+130)*4)==0xff00ff00 && load32(diagnostic,(120*320+200)*4)==0xff0000ff,"GPU task shader selects mixed green parent/red leaves")
   free(diagnostic)
   reduced["mesh_dag_pixels"]=1000.0
   def ptr root=__ffi_untag_ptr(capture(reduced,identity,true,256))
   assert(load32(root,(120*320+130)*4)==0xffff0000 && load32(root,(120*320+200)*4)==0xffff0000,"GPU root blue")
   free(root)
   reduced["mesh_dag_pixels"]=0.0
   def ptr leaf=__ffi_untag_ptr(capture(reduced,identity,true,256))
   assert(load32(leaf,(120*320+130)*4)==0xff0000ff && load32(leaf,(120*320+200)*4)==0xff0000ff,"GPU leaves red")
   free(leaf)
   assert(tasks.dag_dispatches()==before+4,"four real hierarchy task draws")
   vk.wait_idle()
   assert(gfx.mesh_destroy(reduced) && !reduced.get("mesh_dag_task_data",0),"GPU DAG resource release")
   gfx.mesh_destroy(reference)
}

exercise(false)
exercise(true)
gfx.shutdown()
print("VULKAN-GPU-CLUSTER-DAG-OK")
