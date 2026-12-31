;; Native Vulkan PBR receiver comparison: dense legacy reflection atlas
;; vs packed palette hierarchy, using the ordinary grouped lit draw.
;; Run: NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/vulkan_voxel_palette.ny
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.backend.vk.renderer as vk
use core.os.render.viewer.base.shared.utils as ru
use core.os.render.viewer.graphics.voxel.rays as ray

def int W=160,H=128,R=16,T=4
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Voxel reflection palette",0,false,false,1),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"real hardware path")
def ptr v=malloc(6*64)
def pts=[[4.0,2.0,4.0],[4.0,2.0,12.0],[12.0,2.0,12.0],[4.0,2.0,4.0],[12.0,2.0,12.0],[12.0,2.0,4.0]]
for i in range(6) {
   def p=pts[i]
   gfx.push_vertex(v+64*i,float(p[0]),float(p[1]),float(p[2]),0.0,0.0,0xffffffff,0,0.0,1.0,0.0)
}

def dict opts={"vc_mode":1,"unlit":false,"no_cull":true}
mut mesh=gfx.mesh_create_cpu(v,6,false,opts)
mesh["material_slab"]=ru.pack_material_slab({"base_color_u32":0xffffffff,"material_u32":0x14ff,"double_sided":true})
def dict part={"mesh":mesh,"visible":true}
def dict owner={"parts":[part],"parts_count":1}
def ident=mat.mat4_identity()
def projection=mat.mat4_perspective(0.7,float(W)/float(H),0.1,100.0)
def view=mat.mat4_look_at_into_xyz(8.0,14.0,8.1,8.0,2.0,8.0,0.0,0.0,-1.0,mat.mat4_identity())
def vp=mat.mat4_mul_into(projection,view,mat.mat4_identity())
def ptr dense=zalloc(48+4*T*R*T*R)
store32(dense,T*R,0) store32(dense,T*R,4)
store32(dense,R,8) store32(dense,T,12)
store64_f64(dense,1.0,16)
def empty=gfx.texture_create_rgba(T*R,T*R,dense+48,37,0)

;; Empty space between the mirror and a red/blue radiance wall exercises
;; the large-block skip before the first occupied fine cell.
for z in range(R) {
   for x in range(R) {
      def c=x<8 ? 0xff0000ff : 0xffff0000
      store32(dense+48,c,4*(x+(z%T)*R+T*R*(10+int(z/T)*R)))
      store32(dense+48,c,4*(x+(z%T)*R+T*R*int(z/T)*R))
   }
}

def packed=ray.pack_atlas(dense)
assert(packed,"packed atlas")
def legacy=gfx.texture_create_rgba(T*R,T*R,dense+48,37,0)
def compact=gfx.texture_create_rgba(load32(packed,0),load32(packed,4),packed+48,37,0)
assert(empty>=0 && legacy>=0 && compact>=0,"native atlas textures")

fn capture(int reflection) ptr {
   assert(gfx.begin_frame_clear(0xff171b24),"native frame")
   gfx.set_view_proj(vp)
   gfx.set_model_matrix(ident)
   gfx.set_cam_pos(8.0,14.0,8.1)
   gfx.set_env_tex(-1) gfx.set_env_spec_tex(-1)
   assert(vk.configure_lighting(vp,false,false,0.0,0.0,-1.0,0,0,0.0,0.0,1.0,-1.0,1.0,1.0,1.0,false,false,0.0,false),"isolated reflections")
   gfx.renderer_set_voxel_irradiance(empty,R,T,ident,reflection)
   assert(gfx.draw_mesh_group(owner),"ordinary grouped PBR material")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width"))==W && int(fb.get("height"))==H,"readback")
   gfx._snapshot_data_ptr(fb.get("data"))
}

def base=capture(-1)
def reference=capture(legacy)
def actual=capture(compact)
assert(base && reference && actual,"real framebuffer")
mut changed=0
mut mismatch=0
mut max_error=0
for i in range(W*H) {
   mut different=false
   mut unequal=false
   for c in range(3) {
      def at=4*i+c
      def d=int(abs(load8(reference,at)-load8(actual,at)))
      if load8(reference,at)!=load8(base,at) { different=true }
      if d>0 { unequal=true }
      if d>max_error { max_error=d }
   }
   if different { changed+=1 }
   if unequal { mismatch+=1 }
}

print("VOXEL-PALETTE-GPU changed="+to_str(changed)+" mismatch="+to_str(mismatch)+" max_error="+to_str(max_error))
assert(changed>1000 && mismatch==0,"packed reflection matches legacy on actual lit pixels")
gfx.renderer_set_voxel_irradiance(-1,0,0,[])
_=gfx.texture_destroy(empty) _=gfx.texture_destroy(legacy) _=gfx.texture_destroy(compact)
_=gfx.mesh_group_destroy(owner)
free(base) free(reference) free(actual) free(dense) free(packed)
assert(gfx.shutdown(),"release Vulkan palette resources")
print("VULKAN-VOXEL-PALETTE-OK")
