;; Native Vulkan: actual authored voxel geometry and moving orthographic shadows.
use core
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.graphics.effects.postfx as postfx
use core.os.render.viewer.engine.editor.voxel as editor
use core.math.parse.3d.gltf as gltf
use core.str as str

def int W=256
def int H=192
def int BLACK=gfx.color_pack(0.0,0.0,0.0,1.0)
def list ID=mat.mat4_identity()
def list V=mat.mat4_look_at_xyz(11.0,12.0,16.0,3.0,0.5,2.0,0.0,1.0,0.0)
def list VP=mat.mat4_mul(mat.mat4_ortho(-9.0,9.0,-6.75,6.75,0.1,50.0),V)

fn frame(dict asset,bool cast) ptr {
   lighting.studio(cast)
   _=lighting.set_sun(true,50.0,45.0,2.0,1.0,1.0,1.0)
   assert(gfx.begin_frame_clear(BLACK),"native voxel frame")
   gfx.set_view_proj(VP)
   gfx.set_model_matrix(ID)
   gfx.set_cam_pos(11.0,12.0,16.0)
   gfx.set_env_tex(-1)
   gfx.set_env_spec_tex(-1)
   gfx.set_scene_lights([])
   def ready=postfx.prepare_voxel_shadow(asset,ID,ID,VP,BLACK)
   assert(ready==cast,"actual shadow capture toggle")
   gfx.set_view_proj(VP)
   gfx.set_model_matrix(ID)
   assert(editor.draw(ready),"actual live voxel draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit voxel frame")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb)&&int(fb.get("width",0))==W&&int(fb.get("height",0))==H,"native framebuffer")
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p,"voxel pixel snapshot")
   p
}

fn verify(ptr a,ptr b) int {
   mut int n=0,light=0
   for i in range(W*H) {
      def off=i*4
      def v=int(load8(a,off))+int(load8(a,off+1))+int(load8(a,off+2))
      def u=int(load8(b,off))+int(load8(b,off+1))+int(load8(b,off+2))
      if v-u>12 { n+=1 }
      if u-v>12 { light+=1 }
   }
   print(["VOXEL shadow pixels",n,light])
   assert(n>20&&light==0,"actual shadow attenuation only")
   n
}

gfx.set_backend_type(gfx.BACKEND_VK)
assert(gfx.init_window(W,H,"Dynamic voxel sun map",0,false,false,1),"native Vulkan")
assert(gfx.vk_available(),"no mock fallback")
def data=gltf.load_gltf_file("etc/labs/tests/code/probes/ui/fixtures/voxel-bridge.gltf")
def asset=own({"gltf_data":data})
assert(str.startswith(editor.command(asset,["voxel","build","8","4","1"]),"Voxel asset: 15 authored cells"),"build authored cells")
_=editor.command(asset,["voxel","focus","1","1","0","4"])
def old_bounds=editor.shadow_bounds(ID)
assert(old_bounds.len==2,"live transformed bounds")
def ptr clear0=frame(asset,false)
def ptr shadow0=frame(asset,true)
_=verify(clear0,shadow0)
assert(str.startswith(editor.command(asset,["voxel","blast","2","1","0"]),"Voxel cell removed; 2 fragments."),"actual destruction")
_=editor.command(asset,["voxel","step","12"])
def ptr clear1=frame(asset,false)
def ptr shadow1=frame(asset,true)
_=verify(clear1,shadow1)
mut int changed=0
for i in range(W*H) {
   def o=i*4
   def a=int(load8(clear0,o))-int(load8(shadow0,o))
   def b=int(load8(clear1,o))-int(load8(shadow1,o))
   if abs(a-b)>8 { changed+=1 }
}

print(["VOXEL moving shadow mask pixels",changed,old_bounds,editor.shadow_bounds(ID)])
assert(changed>20,"live shadow footprint changes after destruction and solver movement")
free(clear0,shadow0,clear1,shadow1)
editor.release()
gltf.gltf_free_data(data)
gfx.shutdown()
print("VULKAN-VOXEL-SHADOW-PIXELS-OK")
