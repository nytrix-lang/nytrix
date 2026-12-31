;; Compare the real Engine voxel foliage scene group, including perspective
;; interpolation, visible bark/leaf colors and hardware/compute routing.
;; Run with NY_UI_SMALL_TRIANGLES=1 NY_UI_HEADLESS=1 NY_UI_BACKEND=none
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_VK_VALIDATION=1 VK_LAYER_VALIDATE_SYNC=1.
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk.renderer as vr
use core.os.render.viewer.engine.world.ground.foliage as foliage

def int W=320
def int H=240
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Hybrid voxel foliage",0,false,false,1),"real native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"native renderer")
def proj=mat.mat4_perspective(0.85,float(W)/float(H),0.1,120.0)
def view=mat.mat4_look_at_into_xyz(22.0,21.0,29.0,0.0,10.0,0.0,0.0,1.0,0.0,mat.mat4_identity())
def vp=mat.mat4_mul_into(proj,view,mat.mat4_identity())
def ident=mat.mat4_identity()
mut dict owner=foliage.create_scene(42)
assert(int(owner.get("procedural_faces",0))>0,"real opaque mesh group")

@effects(all)
fn capture(bool compute) ptr {
   mut list parts=owner.get("parts",[])
   mut dict part=parts[0]
   mut dict mesh=part.get("mesh")
   mesh["small_triangles"]=compute
   part["mesh"]=mesh
   parts[0]=part
   owner["parts"]=parts
   def int before=vr.small_triangle_dispatches()
   assert(gfx.begin_frame_clear(0xff171b24),"begin native scene frame")
   assert(gfx.set_view_proj(vp),"Engine perspective camera")
   gfx.set_model_matrix(ident)
   assert(gfx.draw_mesh_group(owner),"draw through real Engine scene group")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit opaque geometry")
   def int dispatch=vr.small_triangle_dispatches()-before
   print("HYBRID-FOLIAGE dispatch",dispatch,"triangles",int(owner.get("procedural_faces",0))*2)
   assert(dispatch==(compute ? 1 : 0),"one opaque foliage run, no duplicate blend pass")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"native framebuffer readback")
   __ffi_untag_ptr(fb.get("data",0))
}

def ptr ref=capture(false), actual=capture(true)
mut int mismatch=0, maxdelta=0, over1=0, greens=0, browns=0, coverage=0
def int background=load32(ref,0)
assert(background==load32(actual,0),"matching untouched clear color")
for i in range(W*H) {
   if (load32(ref,i*4)==background)!=(load32(actual,i*4)==background) { coverage+=1 }
   if load32(ref,i*4)!=load32(actual,i*4) { mismatch+=1 }
   mut int delta=0
   for c in range(4) {
      delta=int(max(delta,abs(int(load8(ref,i*4+c))-int(load8(actual,i*4+c)))))
   }
   maxdelta=max(maxdelta,delta)
   if delta>1 {
      over1+=1
      print("HYBRID-FOLIAGE delta",i%W,int(i/W),delta,"hardware",load32(ref,i*4),"compute",load32(actual,i*4))
   }
   def int r=int(load8(actual,i*4)), g=int(load8(actual,i*4+1)), b=int(load8(actual,i*4+2))
   if g>r+15 && g>b+8 && g>50 { greens+=1 }
   if r>g+15 && g>b+5 && r>50 { browns+=1 }
}

print("HYBRID-FOLIAGE pixels",W*H,"mismatch",mismatch,"max delta",maxdelta,"over 1",over1,"coverage mismatch",coverage,"greens",greens,"browns",browns)

;; Hardware and compute interpolation can round a lit UNORM8 channel on
;; opposite sides of a code boundary. Never relax geometry coverage or allow
;; more than one code of shading error in any channel.
assert(greens>150 && browns>10 && coverage==0 && over1==0,"exact coverage and one-code lit foliage framebuffer parity")
free(ref,actual)
assert(scene.destroy_scene(owner),"release real scene group")
gfx.shutdown()
print("VULKAN-HYBRID-FOLIAGE-OK")
