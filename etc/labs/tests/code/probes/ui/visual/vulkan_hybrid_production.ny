;; Compare the actual mesh facade against hardware in the same Vulkan session.
;; NY_UI_SMALL_TRIANGLES=1 NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
use core
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.renderer as vr

assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(64,64,"Hybrid production parity",0,false,false,1),"real Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"native renderer")
def list vp=gfx.mat4_identity()

fn quad_into(ptr p,int x,int y,int size,f64 z,int color) {
   def list corners=[[0,0],[1,0],[0,1],[1,0],[1,1],[0,1]]
   for i in range(6) {
      def list c=corners[i]
      gfx.push_vertex(p+i*64,float(x+int(c[0])*size)/32.0-1.0,1.0-float(y+int(c[1])*size)/32.0,z,0.0,0.0,color)
   }
}

fn quad(int x,int y,int size,f64 z,int color) dict {
   def ptr p=zalloc(6*64)
   quad_into(p,x,y,size,z,color)
   gfx.mesh_create_cpu(p,6,false,{"unlit":true,"no_cull":true,"vc_mode":1})
}

mut dict back=quad(4,4,36,0.8,0xff0000ff)
def ptr mixed=zalloc(18*64)
quad_into(mixed,12,12,16,0.4,0xff00ff00)

;; Hardware-sized, same-depth primitive lies between two compute runs.
quad_into(mixed+6*64,18,18,24,0.4,0xffcc8800)
quad_into(mixed+12*64,20,20,12,0.4,0xffff00ff)
mut dict target=gfx.mesh_create_cpu(mixed,18,false,{"unlit":true,"no_cull":true,"vc_mode":1})
mut dict extra=quad(34,8,16,0.3,0xff886622)
mut dict near=quad(14,14,4,0.2,0xffff0000)
mut dict far=quad(16,16,24,0.6,0xff00ffff)
back["small_triangles"]=false near["small_triangles"]=false far["small_triangles"]=false

@effects(all)
fn capture(bool compute,list projection) ptr {
   target["small_triangles"]=compute
   extra["small_triangles"]=compute
   def int before=vr.small_triangle_dispatches()
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin frame")
   gfx.set_view_proj(projection,true) gfx.set_model_matrix(vp)
   assert(gfx.draw_mesh(back) && gfx.draw_mesh(target) && gfx.draw_mesh(extra) && gfx.draw_mesh(near) && gfx.draw_mesh(far),"production draw order")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def int dispatch=vr.small_triangle_dispatches()-before
   print("HYBRID-PRODUCTION dispatch",dispatch)
   assert(dispatch==(compute ? 3 : 0),"two mixed runs plus another mesh in the same frame")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width"))==64 && int(fb.get("height"))==64,"capture")
   __ffi_untag_ptr(fb.get("data"))
}

def ptr ref=capture(false,vp)
def ptr result=capture(true,vp)
mut int colored=0
mut int mismatch=0
for i in range(4096) {
   if (load32(ref,i*4)&0xffffff)!=0 { colored+=1 }
   if load32(ref,i*4)!=load32(result,i*4) { mismatch+=1 }
}

print("HYBRID-PRODUCTION pixels",colored,"mismatch",mismatch)
assert(colored>1000 && mismatch==0,"hardware/compute color and depth-interaction parity")
free(ref,result)

;; Positive clip W varies with X; the same projected plane now has varying
;; window Z. Both mixed runs remain below 32px, the intervening run above.
def list perspective=[1.0,0.0,0.0,0.25, 0.0,1.0,0.0,0.0, 0.0,0.0,1.0,0.0, 0.0,0.0,0.0,1.0]
def ptr pref=capture(false,perspective), presult=capture(true,perspective)
mut int pmismatch=0
for i in range(4096) { if load32(pref,i*4)!=load32(presult,i*4) { pmismatch+=1 } }
print("HYBRID-PERSPECTIVE mismatch",pmismatch)
assert(pmismatch==0,"perspective color and depth-interaction parity")
free(pref,presult)

;; Exercise the same <32px / hardware-sized / <32px sequence with smoothly
;; varying vertex colors and normals, not merely a flat unlit material.
def ptr lit_mixed=zalloc(18*64), lit_extra=zalloc(6*64)
memcpy(lit_mixed,mixed,18*64)
memcpy(lit_extra,extra.get("ptr",0),6*64)
for i in range(18) {
   store32(lit_mixed,0xff007030+((i%3)*0x00182020),i*64+20)
   store32_f32(lit_mixed,float(i%3)*0.15,i*64+24)
   store32_f32(lit_mixed,float(i%2)*0.2,i*64+28)
}

vk.wait_idle()
assert(gfx.mesh_destroy(target) && gfx.mesh_destroy(extra),"replace flat meshes")
target=gfx.mesh_create_cpu(lit_mixed,18,false,{"unlit":false,"no_cull":true,"vc_mode":1})
extra=gfx.mesh_create_cpu(lit_extra,6,false,{"unlit":false,"no_cull":true,"vc_mode":1})
def ptr lref=capture(false,perspective), lresult=capture(true,perspective)
mut int ldiff=0, lmax=0, lover1=0
for i in range(4096) {
   if load32(lref,i*4)!=load32(lresult,i*4) { ldiff+=1 }
   mut int delta=0
   for c in range(4) { delta=int(max(delta,abs(int(load8(lref,i*4+c))-int(load8(lresult,i*4+c))))) }
   lmax=int(max(lmax,delta))
   if delta>1 { lover1+=1 print("HYBRID-LIT delta",i%64,int(i/64),delta) }
}

print("HYBRID-LIT-PERSPECTIVE mismatch",ldiff,"max delta",lmax,"over 1",lover1)
assert(lover1==0,"lit perspective coverage, depth interaction and one-code shader precision parity")
free(lref,lresult)
vk.wait_idle()
for m in [back,target,extra,near,far] { assert(gfx.mesh_destroy(m),"mesh cleanup") }
gfx.shutdown()
print("VULKAN-HYBRID-PRODUCTION-OK")
