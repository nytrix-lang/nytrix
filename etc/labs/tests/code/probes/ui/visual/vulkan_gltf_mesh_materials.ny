;; Native Vulkan: NY_UI_MESH_TASKS=1 NY_UI_MESH_TASK_MATERIALS=1
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1
;; NY_GLTF_AUTO_FIT=0 NY_TEX_MIPS=0
use core
use core.os.fs as fs
use core.os.subprocess (run_capture)
use core.str as str
use core.math.parse.data.json (json_encode)
use core.math.parse.img as image
use core.os.render as gfx
use core.os.render.viewer.graphics.scene as scene
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.geometry.tasks as tasks

fn png(str dir,int kind) {
   def data=bytes(8*8*4)
   for y in range(8) {
      for x in range(8) {
         def bool left=x<4
         def bool top=y<4
         mut int pixel=0xffffffff
         if kind==0 { pixel=left ? 0xff2070f0 : 0xffe0b020 }
         elif kind==1 { pixel=top ? 0xffe880d8 : 0xffe8d880 }
         elif kind==2 { pixel=top ? 0xff30b0ff : 0xffb040ff }
         elif kind==3 { pixel=left ? 0xff303030 : 0xffe0e0e0 }
         elif kind==4 { pixel=top ? 0xff103040 : 0xff401010 }
         store32(data,pixel,(y*8+x)*4)
      }
   }
   assert(is_ok(image.save({"width":8,"height":8,"channels":4,"data":data},dir+"/tex"+to_str(kind)+".png")),"write texture")
}

fn fixture(str dir) {
   ;; Non-overlapping indexed grid, enough source triangles and vertices for
   ;; several independent meshlets. UV1 deliberately differs from UV0.
   def int quads=144
   def int vertices=quads*4
   def int indices=quads*6
   def int normal=vertices*12
   def int tangent=normal+vertices*12
   def int uv0=tangent+vertices*16
   def int uv1=uv0+vertices*8
   def int ix=uv1+vertices*8
   def data=bytes(ix+indices*2)
   def corners=[[0.0,0.0],[1.0,0.0],[1.0,1.0],[0.0,1.0]]
   for q in range(quads) {
      def int col=q%12
      def int row=int(q/12)
      for j in range(4) {
         def int i=q*4+j
         def f64 u=(float(col)+float(corners[j][0]))/12.0
         def f64 v=(float(row)+float(corners[j][1]))/12.0
         store32_f32(data,-0.8+1.6*u,i*12)
         store32_f32(data,-0.8+1.6*v,i*12+4)
         store32_f32(data,0.5,i*12+8)
         store32_f32(data,col<6 ? 0.0 : 0.6,normal+i*12+4)
         store32_f32(data,col<6 ? 1.0 : 0.8,normal+i*12+8)
         store32_f32(data,1.0,tangent+i*16)
         store32_f32(data,1.0,tangent+i*16+12)
         store32_f32(data,u,uv0+i*8)
         store32_f32(data,v,uv0+i*8+4)
         store32_f32(data,1.0-v,uv1+i*8)
         store32_f32(data,u,uv1+i*8+4)
      }
      def order=[0,1,2,0,2,3]
      for j in range(6) { store16(data,q*4+int(order[j]),ix+(q*6+j)*2) }
   }
   assert(is_ok(file_write(dir+"/grid.bin",data)),"write indexed geometry")
   mut images=[]
   mut textures=[]
   for i in range(5) {
      png(dir,i)
      images=images.append({"uri":"tex"+to_str(i)+".png"})
      textures=textures.append({"source":i,"sampler":0})
   }
   def material={"doubleSided":true,"pbrMetallicRoughness":{"baseColorTexture":{"index":0},"baseColorFactor":[0.85,0.75,0.9,1.0],"metallicRoughnessTexture":{"index":2,"texCoord":1},"metallicFactor":0.65,"roughnessFactor":0.8},
      "normalTexture":{"index":1,"texCoord":1,"scale":0.75},
      "occlusionTexture":{"index":3,"texCoord":0,"strength":0.6},
      "emissiveTexture":{"index":4,"texCoord":1},"emissiveFactor":[0.18,0.12,0.08]}
   def gltf={"asset":{"version":"2.0"},"buffers":[{"uri":"grid.bin","byteLength":data.len}],
      "bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":normal,"target":34962},
         {"buffer":0,"byteOffset":normal,"byteLength":vertices*12,"target":34962},
         {"buffer":0,"byteOffset":tangent,"byteLength":vertices*16,"target":34962},
         {"buffer":0,"byteOffset":uv0,"byteLength":vertices*8,"target":34962},
         {"buffer":0,"byteOffset":uv1,"byteLength":vertices*8,"target":34962},
         {"buffer":0,"byteOffset":ix,"byteLength":indices*2,"target":34963}],
      "accessors":[{"bufferView":0,"componentType":5126,"count":vertices,"type":"VEC3","min":[-0.8,-0.8,0.5],"max":[0.8,0.8,0.5]},
         {"bufferView":1,"componentType":5126,"count":vertices,"type":"VEC3"},
         {"bufferView":2,"componentType":5126,"count":vertices,"type":"VEC4"},
         {"bufferView":3,"componentType":5126,"count":vertices,"type":"VEC2"},
         {"bufferView":4,"componentType":5126,"count":vertices,"type":"VEC2"},
         {"bufferView":5,"componentType":5123,"count":indices,"type":"SCALAR"}],
      "images":images,"textures":textures,"samplers":[{"magFilter":9728,"minFilter":9728,"wrapS":33071,"wrapT":33071}],
      "materials":[material],"meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1,"TANGENT":2,"TEXCOORD_0":3,"TEXCOORD_1":4},"indices":5,"material":0}]}],
      "nodes":[{"mesh":0,"scale":[1.0,0.85,1.2]}],"scenes":[{"nodes":[0]}],"scene":0}
   assert(is_ok(file_write(dir+"/grid.gltf",json_encode(gltf))),"write glTF")
}

def dir=str.strip(run_capture("mktemp",["-d"],nil,false).get("stdout",""))
assert(fs.is_dir(dir),"fixture directory")
defer { for name in fs.list_dir(dir) { _=file_remove(dir+"/"+to_str(name)) } _=fs.remove_dir(dir) }
fixture(dir)
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(320,240,"glTF mesh task material",0,false,false,1),"Vulkan window")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK) && tasks.available(),"real task/mesh device negotiated")
def dict sc=scene.load_scene_path(dir+"/grid.gltf")
assert(is_dict(sc) && int(sc.get("gpu_parts_count",-1))==0,"resident per-part route")
def list parts=sc.get("parts",[])
def dict part=parts.get(0,{})
def dict mesh=part.get("mesh",{})
assert(parts.len==1 && mesh.get("mesh_task_data",0) && mesh.get("material_slab",0),"loaded resident mesh and material")
assert(!part.get("unlit",false) && int(part.get("tex_id",-1))>=0 && int(part.get("normal_tex_id",-1))>=0,"loaded lit base and normal texture")
assert(int(part.get("normal_uv_set",-1))==1 && int(part.get("emissive_uv_set",-1))==1,"UV1 material slots")
def dict mat_record=sc.get("mat_records",[]).get(0,{})
for slot in ["base","normal","metallic_roughness","occlusion","emissive"] {
   assert(int(mat_record.get(slot,-1))>=0,"loaded texture "+slot)
}

assert(int(mat_record.get("metallic_roughness_uv_set",-1))==1 && int(mat_record.get("occlusion_uv_set",-1))==0,"separate MR and AO UV sets")
def vp=gfx.mat4_identity()

@effects(all)
fn capture(dict group,bool task,bool cull,bool overlay=true) ptr {
   def int before=tasks.dispatches()
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin")
   assert(gfx.set_view_proj(vp,cull),"projection")
   gfx.set_model_matrix(vp)
   gfx.set_cam_pos(0.0,0.0,3.0)
   gfx.set_env_tex(-1)
   gfx.set_env_spec_tex(-1)
   assert(scene.scene_fast_draw(group,vp),"loaded glTF group draw")
   if overlay {
      gfx.set_ortho_2d(0.0,320.0,240.0,0.0)
      gfx.draw_rect(2.0,2.0,16.0,16.0,gfx.WHITE)
   }
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit")
   assert(tasks.dispatches()==before+(task?1:0),"hardware task vs indexed draw")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   __ffi_untag_ptr(fb.get("data"))
}

def ptr indexed=__ffi_untag_ptr(capture(sc,false,false))
def ptr task=__ffi_untag_ptr(capture(sc,true,true))
mut int lit_pixels=0
mut int changed=0
mut int max_error=0
for i in range(320*240) {
   def int a=load32(indexed,i*4)
   def int b=load32(task,i*4)
   if (a&0xffffff)!=0 { lit_pixels+=1 }
   if a!=b { changed+=1 }
   for c in range(4) { max_error=max(max_error,abs(int(load8(indexed,i*4+c))-int(load8(task,i*4+c)))) }
}

print("GLTF-MESH-MATERIAL",lit_pixels,changed,max_error)
assert(lit_pixels>8000 && load32(indexed,(100*320+100)*4)!=load32(indexed,(100*320+220)*4),"nonuniform lit material actually rasterized")
assert(memcmp(indexed,task,320*240*4)==0,"loaded textured PBR and next UI draw match indexed")
free(indexed,task)

;; A live alpha-mode edit must still use the indexed path with culling
;; enabled, despite resident task data on the mesh.
def ptr slab=__ffi_untag_ptr(mesh.get("material_slab",0))
def int prior_alpha=load32(slab,24)
store32(slab,(prior_alpha&~3)|1,24)
def ptr masked_indexed=__ffi_untag_ptr(capture(sc,false,false))
def ptr masked_culled=__ffi_untag_ptr(capture(sc,false,true))
assert(memcmp(masked_indexed,masked_culled,320*240*4)==0,"alpha-mask edit remains indexed")
free(masked_indexed,masked_culled)
store32(slab,prior_alpha,24)
vk.wait_idle()
assert(scene.destroy_scene(sc),"scene destruction")
gfx.shutdown()
print("VULKAN-GLTF-MESH-MATERIALS-OK")
