;; Render the same function printed on the preceding source plate.
;; The surface is indexed once. Grow the submitted range, inspect the
;; normal buffer and return to the lit shader without resetting the camera.
use core
use core.os (run,file_write)
use core.common as cm
use core.math (sin,cos)
use core.os.render as gfx
use core.os.render.backend.vk.renderer as vk
use core.os.render.viewer.graphics.geometry.matrix as m
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.base.shared (store_vertex64_typed)
use core.os.render.viewer.base.shared.utils as materials
use core.os.render.viewer.film.knot as curve
use core.os.render.viewer.film.surface as surface

def int rings=surface.RINGS,sides=surface.SIDES,n=rings*sides
def f64 tau=6.283185307179586
def bool proof=cm.env_truthy("NY_FRAME_PROOF")
def dir=proof ? "/dev/shm/ny30-proof" : "/dev/shm/ny30-frame"
assert(run("mkdir",[dir])==0,"need a fresh directory: "+dir)
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(2160,1080,"Frame",0,false,false,4),"device")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"Vulkan is required")
def ptr vertices=malloc(n*64),indices=malloc(n*24)
for i in range(rings) {
   def f64 t=tau*float(i)/float(rings)
   def p=curve.knot(t,1.0)
   def tangent=vec.vunit(vec.vsub(curve.knot(t+0.001,1.0),curve.knot(t-0.001,1.0)))
   def right=vec.vunit(vec.vcross(tangent,[0.0,0.0,1.0]))
   def up=vec.vcross(tangent,right)
   for j in range(sides) {
      def f64 u=tau*float(j)/float(sides)
      def normal=vec.vadd(vec.vscale(right,cos(u)),vec.vscale(up,sin(u)))
      def v=vec.vadd(p,vec.vscale(normal,0.442))
      def int k=i*sides+j,b=i*sides+(j+1)%sides,c=(k+sides)%n,d=(b+sides)%n
      def f64 mix=0.5+0.5*cos(3.0*t+u)
      def tint=gfx.color_pack(0.39+0.27*mix,0.24+0.42*mix,0.93)
      store_vertex64_typed(vertices,k,v[0],v[1],v[2],0.0,0.0,tint,-1,normal[0],normal[1],normal[2])
      mut int off=k*24
      for ix in [k,b,c,b,d,c] { store32(indices,ix,off) off+=4 }
   }
}

def mesh=gfx.mesh_create_indexed(vertices,n,indices,n*6,{"storage":"static","index_type_u32":true,"vc_mode":1})
assert(is_dict(mesh),"upload")
free(indices) free(vertices)
mesh["ptr"]=0 mesh["idx_ptr"]=0
def ptr slab=materials.pack_material_slab({"base_color_u32":0xffffffff,"material_u32":0x00006838,"tex_id":-1})
mesh["tex_id"]= -1 mesh["vc_mode"]=1 mesh["base_color_u32"]=0xffffffff mesh["material_u32"]=0x00006838 mesh["material_slab"]=slab

;; The uploaded draw slab describes the whole mesh. Keep its ownership
;; with mesh and use the explicit range on this non-owning view.
def draw=dict_merge(mesh,{"gpu_draw_slab":0,"gpu_draw":0})
def proj=m.mat4_perspective(0.8,2.0,0.025,40.0)
proj[10]= -0.32
def pixels=bytes(9331200)
mut int count=0
for i in range(surface.FRAMES) {
   if proof && i%30!=15 { continue }
   def f64 t=float(i)/450.0
   def f64 angle=0.92*sin(t*tau-0.24)
   def f64 r=10.4-0.6*sin(t*3.14159265)
   def cam=m.mat4_look_at_into_xyz(r*sin(angle),r*0.25*cos(t*tau),r*cos(angle),0.0,0.0,0.0,0.0,1.0,0.0,m.mat4_identity())
   def vp=m.mat4_mul(proj,cam)
   def int display=surface.view(i)
   def int strips=surface.strips(i)
   draw["draw_index_count"]=strips*sides*6
   assert(gfx.begin_frame_clear(0xff000000),"begin")
   assert(gfx.set_view_proj(vp),"view")
   _=vk.configure_lighting(vp,false,false,0.0,0.0,0.0,0,display,-0.43,0.74,0.52,2.8,1.0,1.0,1.0,false,false)
   gfx.set_model_matrix(m.mat4_identity())
   gfx.set_unlit(false)
   assert(gfx.draw_mesh(draw),"submit")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"draw")
   def fb=gfx.read_framebuffer()
   def ptr data=__ffi_untag_ptr(fb.get("data",0))
   assert(data && int(fb["width"])==2160 && int(fb["height"])==1080,"native readback")
   memcpy(pixels,data,9331200)
   free(data)
   assert(is_ok(file_write(dir+"/frame-"+to_str(count)+".rgba",pixels)),"write")
   def stats=gfx.renderer_frame_stats()
   if i%30==15 {
      print("[frame]",i,"view",display,"rings",strips,"indices",draw["draw_index_count"],"draws",stats.get("draws",0),"submitted",stats.get("submitted_vertices",0))
   }
   assert(int(stats.get("draws",0))==1,"unexpected draw count")
   assert(int(stats.get("submitted_vertices",0))==int(draw["draw_index_count"]),"range mismatch")
   count+=1
}

assert(gfx.renderer_wait_idle(),"idle")
_=gfx.mesh_destroy(mesh)
free(slab)
gfx.shutdown()
print("FRAME-OK",count)
