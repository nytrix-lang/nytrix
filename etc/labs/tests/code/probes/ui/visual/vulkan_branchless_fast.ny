;; Native branchless fast-PBR oracle. Run with NY_GLTF_AUTO_FIT=0,
;; NY_SCENE_FAST_CORE_PBR=1 and NY_VK_BRANCHLESS_OFF=0/1; compare hashes.
use core
use core.os as os
use core.os.prim as prim
use core.math.parse.data.json as json
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk.lighting.clusters as fp

def str path="build/branchless-fast-"+to_str(prim.pid())+".gltf"
def raw=os.file_read("etc/labs/tests/code/probes/ui/fixtures/forward-plus.gltf")
assert(is_ok(raw),"imported light fixture")
mut dict source=json.json_decode(unwrap(raw))
mut list materials=source.get("materials",[])
mut dict material=materials[0]
material["pbrMetallicRoughness"]={"baseColorFactor":[1,1,1,1],"metallicFactor":0,"roughnessFactor":1}
materials[0]=material source["materials"]=materials
assert(is_ok(os.file_write(path,json.json_encode(source))),"neutral fast-PBR fixture")
def int W=256,H=128
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(W,H,"Branchless fast PBR",0,false,false,1),"real Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"native renderer")
def dict group=scene.load_scene_path(path,"Fast BRDF",0,0,0,0,0)
_=os.file_remove(path)
assert(int(group.get("scene_lights_count",0))==67,"all imported lights")
def ptr slab=gfx._snapshot_data_ptr(group.get("gpu_parts_slab",0))
def int fast_pipe=int(gfx.renderer_mesh_pipeline(false,false,false,true,false,false,true,false))
assert(slab && fast_pipe && int(load64(slab,8))==fast_pipe,"actual packed fast punctual pipeline")
def list vp=[0.23,0.0,0.0,0.0,0.0,0.52,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.5,1.0]
def list ident=[1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0]

@effects(all)
fn capture(dict group,int flags,f64 camera_z) ptr {
   fp.set_flags(flags)
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   gfx.set_cam_pos(0.0,0.0,camera_z)
   gfx.set_view_proj(vp,true) gfx.set_model_matrix(ident)
   assert(gfx.draw_mesh_group(group),"imported fast material draw")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"framebuffer")
   gfx._snapshot_data_ptr(fb.get("data",0))
}

for z in [5.0,-5.0] {
   def ptr a=capture(group,0,float(z)), b=capture(group,3,float(z))
   assert(a && b && memcmp(a,b,W*H*4)==0,"clustered/full lighting exact parity")
   mut int h=2166136261
   mut int lit=0
   for i in range(W*H) {
      def int rgb=load32(a,4*i)&0xffffff
      if rgb { lit+=1 }
      h=((h^rgb)*16777619)&0xffffffff
   }
   assert(lit>1000,"visible fast material")
   print("BRANCHLESS-FAST-PIXELS",z,lit,h)
   free(a,b)
}

fp.set_flags(-1)
assert(scene.destroy_scene(group),"scene cleanup")
gfx.shutdown()
print("VULKAN-BRANCHLESS-FAST-OK")
