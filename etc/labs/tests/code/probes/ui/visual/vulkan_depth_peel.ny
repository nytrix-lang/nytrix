;; Native Vulkan second-layer extraction, not alpha compositing. Run twice:
;; NYTRIX_VK_DEPTH_PEEL=0/1 NYTRIX_VK_ALLOW_HEADLESS=1
;; NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_UI_RENDER_FALLBACK=0.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.geometry.matrix as matrices

assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(160,128,"Second depth layer",0,false,false,1),"real Vulkan initialized")
assert(gfx.vk_available(),"native Vulkan")
def ident=matrices.mat4_identity()
def vp=matrices.mat4_perspective(1.04719755,160.0/128.0,0.1,20.0)
def ptr v=zalloc(8*64)
def ptr idx=zalloc(12*2)
def red=gfx.color_pack(1.0,0.0,0.0,1.0)
def green=gfx.color_pack(0.0,1.0,0.0,1.0)
for i in range(2) {
   def f64 z=i==0 ? -2.0 : -5.0
   def f64 r=i==0 ? 0.9 : 2.25
   def f64 s=i==0 ? 0.8 : 2.0
   def int col=i==0 ? red : green
   def base=ptr_add(v,i*4*64)
   gfx.push_vertex(base,-r,-s,z,0.0,0.0,col)
   gfx.push_vertex(ptr_add(base,64),r,-s,z,1.0,0.0,col)
   gfx.push_vertex(ptr_add(base,128),r,s,z,1.0,1.0,col)
   gfx.push_vertex(ptr_add(base,192),-r,s,z,0.0,1.0,col)
   def int j=i*6, b=i*4
   store16(idx,b,j*2) store16(idx,b+1,(j+1)*2) store16(idx,b+2,(j+2)*2)
   store16(idx,b,(j+3)*2) store16(idx,b+2,(j+4)*2) store16(idx,b+3,(j+5)*2)
}

def opts=dict(4)
opts["no_cull"]=true
opts["unlit"]=true
opts["clustered"]=false
opts["vc_mode"]=1
def m=gfx.mesh_create_indexed(v,8,idx,12,opts)
assert(is_dict(m) && m.get("gpu_draw_slab",0),"static two-layer surface")
m["vc_mode"]=1
def bool peel=common.env_truthy("NYTRIX_VK_DEPTH_PEEL")
def bool skip_next=common.env_truthy("NYTRIX_VK_DEPTH_PEEL_SKIP_NEXT")
mut int reference=0
for frame in range(2) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin actual Vulkan frame")
   def bool peel_now=peel && !(skip_next && frame==1)
   if peel_now {
      assert(postfx.prepare_scene({},ident,vp,gfx.BLACK,m),"first depth layer captured")
   }
   gfx.set_view_proj(vp,true)
   gfx.set_model_matrix(ident)
   assert(gfx.draw_mesh(m),"second material draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit depth layer")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"RGBA snapshot")
   def ptr p=fb.get("data")
   assert(p,"capture GPU pixels")
   def k=4*(64*160+80)
   def int R=load8(p,k),G=load8(p,k+1),B=load8(p,k+2)
   assert(peel_now ? G>R+80 && G>B+80 : R>G+80 && R>B+80,
      "depth peel displays back green layer; default displays front red layer")
   mut int hash=2166136261
   for i in range(160*128*4) { hash=(hash^int(load8(p,i)))*16777619 }
   free(p)
   if frame==0 { reference=hash }
   else {
      assert(skip_next && peel ? hash!=reference : hash==reference,
         "same-frame peel stable, skipped following prepass does not retain prior marker")
   }
}

vk.wait_idle()
assert(gfx.mesh_destroy(m),"release mesh")
free(idx) free(v)
gfx.shutdown()
print("VULKAN-DEPTH-PEEL-OK active="+to_str(peel)+" skipped="+to_str(skip_next)+" first_hash="+to_str(reference))
