;; Real framebuffer probe. The first shadow frame has no bounds yet.
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.graphics.effects.postfx as postfx

def int W=65, H=49
def list ID=mat.mat4_identity()
def list VP=mat.mat4_ortho(-1.0,1.0,-1.0,1.0,0.1,10.0)
def int WHITE=0xffffffff
assert(gfx.set_backend_type(gfx.BACKEND_VK),"select Vulkan")
assert(gfx.init_window(W,H,"Inspection modes",0,false,false,1),"native GPU")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"Vulkan backend")
def ptr vertices=zalloc(6*64)
def list corners=[[-2.0,-2.0],[2.0,-2.0],[2.0,2.0],[-2.0,-2.0],[2.0,2.0],[-2.0,2.0]]
for i in range(6) {
   def p=corners[i]
   gfx.push_vertex(vertices+i*64,float(p[0]),float(p[1]),-2.0,0.0,0.0,WHITE,0,0.0,0.0,1.0)
}

def mesh=gfx.mesh_create_cpu(vertices,6,false,{"unlit":false,"no_cull":true,"vc_mode":1})
assert(is_dict(mesh),"real mesh")
def owner={"parts":[{"mesh":mesh,"visible":true}],"parts_count":1}
for mode in ["culling","refraction","shadow","shadow","gi","ao","normals","lit"] {
   assert(lighting.set_view(mode),"view selection")
   assert(gfx.begin_frame_clear(0xff000000),"begin")
   gfx.set_view_proj(VP,true)
   gfx.set_model_matrix(ID)
   gfx.set_cam_pos(0.0,0.0,0.0)
   _=postfx.prepare_scene(owner,ID,VP,0xff000000,mesh)
   gfx.set_view_proj(VP,true)
   gfx.set_model_matrix(ID)
   assert(gfx.draw_mesh(mesh),"draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def pixels=gfx.read_framebuffer()
   assert(is_dict(pixels) && pixels.get("width")==W,"capture")
   def ptr px=gfx._snapshot_data_ptr(pixels.get("data",0))
   assert(px,"pixels")
   def int o=(W*(H/2)+W/2)*4
   def int r=load8(px,o),g=load8(px,o+1),b=load8(px,o+2)
   free(px)
   if mode=="culling" { assert(r<55 && g>190 && b>150,"front-facing teal") }
   if mode=="refraction" { assert(r<16 && g<16 && b<16,"opaque material excluded") }
   if mode=="shadow" {
      assert(r>235 && g>235 && b>235,"unoccluded receiver")
      owner["min"]=[-2.0,-2.0,-2.0]
      owner["max"]=[2.0,2.0,-2.0]
   }
   if mode=="normals" { assert(abs(r-128)<4 && abs(g-128)<4 && b>250,"normal view restored") }
   if mode=="lit" { assert(r>35 && g>35 && b>35,"lit view restored") }
}

assert(gfx.mesh_group_destroy(owner),"mesh cleanup")
assert(gfx.shutdown(),"shutdown")
print("VULKAN-INSPECTION-OK")
