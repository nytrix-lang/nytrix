;; Real GPU double-layer extraction + front-over-back alpha composition.
;; Run with NYTRIX_VK_DEPTH_PEEL=1 NY_HIZ_COMPOSITE_ALPHA=0|half|1,
;; and NYTRIX_VK_REVERSE_Z=0|1; GPU framebuffer hashes must match for both
;; hardware depth conventions at each opacity. No glTF BLEND semantics.
use core
use core.common as common
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.graphics.geometry.matrix as matrices

assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
   gfx.init_window(160,128,"Depth peel composite",0,false,false,1),"real Vulkan initialized")
assert(gfx.vk_available(),"hardware Vulkan")
def ident=matrices.mat4_identity()
def vp=matrices.mat4_perspective(1.04719755,160.0/128.0,0.1,20.0)
def ptr v=zalloc(8*64)
def ptr idx=zalloc(12*2)
def red=gfx.color_pack(1.0,0.0,0.0,1.0)
def green=gfx.color_pack(0.0,1.0,0.0,1.0)
for i in range(2) {
   def f64 z=i==0 ? -2.0 : -5.0
   def f64 r=i==0 ? 0.9 : 3.0
   def f64 s=i==0 ? 0.8 : 2.8
   def f64 offset=i==0 ? 0.0 : 1.4
   def int col=i==0 ? red : green
   def base=ptr_add(v,i*4*64)
   gfx.push_vertex(base,offset-r,-s,z,0.0,0.0,col)
   gfx.push_vertex(ptr_add(base,64),offset+r,-s,z,1.0,0.0,col)
   gfx.push_vertex(ptr_add(base,128),offset+r,s,z,1.0,1.0,col)
   gfx.push_vertex(ptr_add(base,192),offset-r,s,z,0.0,1.0,col)
   def int j=i*6, b=i*4
   store16(idx,b,j*2) store16(idx,b+1,(j+1)*2) store16(idx,b+2,(j+2)*2)
   store16(idx,b,(j+3)*2) store16(idx,b+2,(j+4)*2) store16(idx,b+3,(j+5)*2)
}

def opts=dict(3)
opts["no_cull"]=true
opts["unlit"]=true
def m=gfx.mesh_create_indexed(v,8,idx,12,opts)
assert(is_dict(m) && m.get("gpu_draw_slab",0),"static two-layer surface")
m["vc_mode"]=1
def raw=common.env_trim("NY_HIZ_COMPOSITE_ALPHA")
def f64 opacity=raw=="0" ? 0.0 : (raw=="1" ? 1.0 : 0.5)
def blue_background=common.env_truthy("NY_HIZ_COMPOSITE_BLUE_BG")
def background=blue_background ? [0.0,0.0,1.0,1.0] : gfx.BLACK
mut int reference=0
for frame in range(2) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin GPU composite")
   assert(postfx.render_peel_composite({},ident,vp,background,m,opacity),
      "two depth layers composited in the same command buffer")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit combined front/back")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"hardware frame captured")
   def ptr p=fb.get("data")
   assert(p,"RGBA pixels mapped")
   def int k=4*(64*160+80)
   def int o=4*(64*160+136)
   def int f=4*(64*160+40)
   def int b=4*(2*160+2)
   def int R=load8(p,k),G=load8(p,k+1),B=load8(p,k+2)
   def int or=load8(p,o),og=load8(p,o+1),ob=load8(p,o+2)
   def int fr=load8(p,f),fg=load8(p,f+1),fb=load8(p,f+2)
   if opacity==0.0 {
      assert(G>R+80 && G>B+80,"fully transparent front shows green back")
   } elif opacity==1.0 {
      assert(R>G+80 && R>B+80,"fully opaque front shows red front")
   } else {
      assert(R>75 && G>75 && B<R/2 && B<G/2,
         "semiopaque front composites both red and green material layers")
   }
   assert(og>or+80 && og>ob+80,"outside front coverage back layer remains untinted")
   assert(fr>fg+80 && fr>fb+80,"front-only coverage retains original opaque material")
   assert(load8(p,o+3)>240 && load8(p,f+3)>240,
      "both exclusive surfaces retain opaque coverage in composed alpha")
   assert(load8(p,b)<10 && load8(p,b+1)<10 &&
      (blue_background ? load8(p,b+2)>240 : load8(p,b+2)<10) && load8(p,b+3)>240,
      "background outside both layers is filled exactly once with opaque alpha")
   mut int hash=2166136261
   for i in range(160*128*4) { hash=(hash^int(load8(p,i)))*16777619 }
   free(p)
   if frame==0 { reference=hash }
   else { assert(hash==reference,"all GPU color layers deterministic across frames") }
}

vk.wait_idle()
assert(gfx.mesh_destroy(m),"mesh released")
free(idx) free(v)
gfx.shutdown()
print("VULKAN-DEPTH-PEEL-COMPOSITE-OK opacity="+to_str(opacity)+" blue_bg="+to_str(blue_background)+" hash="+to_str(reference))
