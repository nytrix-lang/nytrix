;; Native Vulkan real glTF baseline vs optimized. Run with
;; NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_GLTF_AUTO_FIT=0 NY_TEX_MIPS=0 NY_GLTF_PREDECODE_BATCH=1
use core
use core.math (abs)
use core.os
use core.os.fs as fs
use core.os.ffi as ffi
use core.os.subprocess (run_capture)
use core.str as str
use core.math.parse.data.json (json_encode)
use core.math.parse.img as image
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.texture as tx
use core.os.render.viewer.graphics.texture.channels as channels
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.texture as vt
use core.os.render.backend.vk.vulkan as vulkan
use core.os.render.backend.vk.renderer as vr
use core.common as common

fn png(str dir, str name, int kind) {
   def int w=64
   def data=bytes(w*w*4)
   for y in range(w) {
      for x in range(w) {
         mut int word=0xffffffff
         if kind==1 { word=x<32 ? 0xff635500 : 0xffc6aa00 }
         elif kind==2 { word=x<32 ? 0xff000042 : 0xff0000c6 }
         elif kind==3 { word=0xffc64184 }
         elif kind==4 { word=0xffffff00 }
         elif kind==5 { word=x%2==0 ? 0xff000000 : 0xff0000ff }
         elif kind==6 { word=y%2==0 ? 0xff000000 : 0xffffff00 }
         elif kind==7 { word=x<32 ? 0xff635542 : 0xffc6aac6 }
         store32(data,word,(y*w+x)*4)
      }
   }
   assert(is_ok(image.save({"width":w,"height":w,"channels":4,"data":data},dir+"/"+name+".png")),"real PNG fixture")
}

fn material(int mr, int ao, int base, bool transform=false) dict {
   mut mrslot={"index":mr}
   mut aoslot={"index":ao,"strength":0.75}
   if transform {
      mrslot["extensions"]={"KHR_texture_transform":{"offset":[0.125,0.0],"scale":[0.75,1.0]}}
      aoslot["texCoord"]=1
      aoslot["extensions"]={"KHR_texture_transform":{"offset":[0.125,0.0],"scale":[0.75,1.0],"texCoord":1}}
   }
   {"doubleSided":true,"pbrMetallicRoughness":{"baseColorTexture":{"index":base},"baseColorFactor":[0.8,0.6,0.45,1.0],"metallicRoughnessTexture":mrslot,"metallicFactor":0.65,"roughnessFactor":0.8},"occlusionTexture":aoslot}
}

fn fixture(str dir) {
   for i in range(8) { png(dir,"source"+to_str(i),i) }
   def data=bytes(124)
   def positions=[[-0.45,-0.45,0.5],[0.45,-0.45,0.5],[0.45,0.45,0.5],[-0.45,0.45,0.5]]
   def uvs=[[0.0,0.0],[1.0,0.0],[1.0,1.0],[0.0,1.0]]
   for i in range(4) {
      for c in range(3) { store32_f32(data,positions[i][c],i*12+c*4) }
      store32_f32(data,uvs[i][0],48+i*8) store32_f32(data,uvs[i][1],52+i*8)
      store32_f32(data,1.0-float(uvs[i][0]),80+i*8) store32_f32(data,uvs[i][1],84+i*8)
   }
   def indices=[0,1,2,0,2,3]
   for i in range(6) { store16(data,indices[i],112+i*2) }
   assert(is_ok(file_write(dir+"/quad.bin",data)),"real geometry")
   mut images=[]
   mut textures=[]
   for i in range(8) {
      images=images.append({"uri":"source"+to_str(i)+".png"})
      textures=textures.append({"source":i,"sampler":0})
   }
   ;; Same physical AO source, but incompatible wrapping.
   textures=textures.append({"source":2,"sampler":1})
   def materials=[material(1,2,0,true),material(4,0,3),material(1,8,0),material(6,5,0)]
   mut meshes=[]
   mut nodes=[]
   for i in range(4) {
      meshes=meshes.append({"primitives":[{"attributes":{"POSITION":0,"TEXCOORD_0":1,"TEXCOORD_1":2},"indices":3,"material":i}]})
      nodes=nodes.append({"mesh":i,"translation":[i%2==0 ? -0.5 : 0.5,i<2 ? -0.5 : 0.5,0.0]})
   }
   def gltf={"asset":{"version":"2.0"},"extensionsUsed":["KHR_texture_transform"],"buffers":[{"uri":"quad.bin","byteLength":124}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":48,"target":34962},{"buffer":0,"byteOffset":48,"byteLength":32,"target":34962},{"buffer":0,"byteOffset":80,"byteLength":32,"target":34962},{"buffer":0,"byteOffset":112,"byteLength":12,"target":34963}],"accessors":[{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","min":[-0.45,-0.45,0.5],"max":[0.45,0.45,0.5]},{"bufferView":1,"componentType":5126,"count":4,"type":"VEC2"},{"bufferView":2,"componentType":5126,"count":4,"type":"VEC2"},{"bufferView":3,"componentType":5123,"count":6,"type":"SCALAR"}],"images":images,"textures":textures,"samplers":[{"magFilter":9728,"minFilter":9728,"wrapS":33071,"wrapT":33071},{"magFilter":9728,"minFilter":9728,"wrapS":10497,"wrapT":33071}],"materials":materials,"meshes":meshes,"nodes":nodes,"scenes":[{"nodes":[0,1,2,3]}],"scene":0}
   assert(is_ok(file_write(dir+"/quad.gltf",json_encode(gltf))),"real glTF fixture")
   assert(is_ok(file_write(dir+"/quad-packed.gltf",json_encode(gltf))),"second scene identity")
   def uniform=material(3,3,3)
   uniform["emissiveTexture"]={"index":3}
   uniform["emissiveFactor"]=[0.5,0.25,0.125]
   gltf["materials"]=[materials[0],uniform,materials[2],materials[3]]
   assert(is_ok(file_write(dir+"/uniform.gltf",json_encode(gltf))),"uniform slots fixture")
   assert(is_ok(file_write(dir+"/uniform-packed.gltf",json_encode(gltf))),"uniform packed identity")
}

fn measure(list records) dict {
   mut ids=[]
   mut int payload=0
   mut int allocated=0
   def ptr req=zalloc(24)
   for rec in records {
      for slot in ["base","normal","metallic_roughness","occlusion","emissive"] {
         def int id=int(rec.get(slot,-1))
         if id<0 { continue }
         mut bool seen=false
         for prior in ids { if int(prior)==id { seen=true break } }
         if seen { continue }
         ids=ids.append(id)
         def sz=vk.texture_size(id)
         def int w=int(sz[0]), h=int(sz[1])
         def int fmt=vk.texture_format(id)
         def int levels=common.env_toggle("NY_TEX_MIPS",false) ? tx.rgba_mip_level_count(w,h) : 1
         def int block=tx.bc_mip_bytes(w,h,fmt,levels)
         payload+=block>0 ? block : w*h*4
         vulkan.get_image_memory_requirements(vk._get_device(),vt._texture_meta(id,"image",0),req)
         allocated+=int(load64_h(req,0))
      }
   }
   free(req)
   {"textures":ids.len,"payload":payload,"allocated":allocated}
}

@effects(all)
fn capture(dict group) any {
   def vp=mat.mat4_identity()
   assert(gfx.begin_frame_clear(gfx.BLACK),"native frame")
   gfx.set_view_proj(vp)
   gfx.set_model_matrix(vp)
   gfx.set_cam_pos(0.0,0.0,3.0)
   gfx.set_scene_lights([{"type":"directional","direction":[0.0,0.0,-1.0],"color":[1.0,0.8,0.7],"intensity":1.0}])
   gfx.set_env_tex(-1) gfx.set_env_spec_tex(-1)
   assert(vr.configure_lighting(vp,false,false,0.0,0.0,-1.0,0,0,0.0,0.0,1.0,-1.0,1.0,1.0,1.0,false,false),"lighting")
   assert(scene.scene_fast_draw(group,vp),"draw actual glTF materials")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"frame submit")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width"))==128 && int(fb.get("height"))==128,"native capture")
   def ptr px=gfx._snapshot_data_ptr(fb.get("data"))
   def data=bytes(128*128*4)
   memcpy(__ffi_untag_ptr(data),px,data.len)
   free(px)
   {"pixels":data,"draws":int(vk.frame_stats().get("draws",0))}
}

fn compare(any a, any b, bool check_distinct=true) {
   ;; Prevent a false parity pass if the first material were accidentally
   ;; reused on the remaining quads by the packed renderer.
   def int colored=(96*128+96)*4
   def int other=(96*128+32)*4
   if check_distinct { assert(load8(a,colored+1)+30<load8(a,other+1),"distinct material outputs") }
   mut int worst=0
   mut int total=0
   mut int count=0
   mut int bright=0
   for y in range(4,124) {
      for x in range(4,124) {
         def int off=(y*128+x)*4
         if load8(a,off)+load8(a,off+1)+load8(a,off+2)>15 { bright+=1 }
         for c in range(3) {
            def int d=int(abs(load8(a,off+c)-load8(b,off+c)))
            worst=max(worst,d) total+=d count+=1
         }
      }
   }
   print(["GPU pixel error max/mean",worst,float(total)/float(count),"lit pixels",bright])
   assert(bright>4000 && worst<=8 && float(total)/float(count)<1.5,"actual material pixel parity")
}

def dir=str.strip(run_capture("mktemp",["-d"],nil,false).get("stdout",""))
assert(fs.is_dir(dir),"fixture directory")
defer { for name in fs.list_dir(dir) { _=file_remove(dir+"/"+to_str(name)) } _=fs.remove_dir(dir) }
fixture(dir)
def quality=channels.pack_orm(image.load(dir+"/source2.png"),image.load(dir+"/source1.png"))
def int err=channels.bc1_max_error(quality,true,255)
print(["ORM BC1 full-mip max channel error",err])
assert(err>=0 && err<=8,"all-mip bounded error")
def bad=channels.pack_orm(image.load(dir+"/source5.png"),image.load(dir+"/source6.png"))
def int bad_error=channels.bc1_max_error(bad,true,255)
print(["uncorrelated ORM full-mip max channel error",bad_error])
assert(bad_error>8,"unsafe channel pack rejected")
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(128,128,"glTF material channels",0,false,false,1),"native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"not fallback")
defer { gfx.shutdown() }
def lib=ffi.dlopen("libc.so.6",2)
def setter=ffi.tag_native(ffi.dlsym(lib,"setenv"))
assert(setter,"setenv test toggle")
_=ffi.any3(setter,"NY_GLTF_CHANNEL_PACKING","0",1)
assert(!common.env_toggle("NY_GLTF_CHANNEL_PACKING",true),"baseline toggle")
def baseline=scene.load_scene_mesh(dir+"/quad.gltf","Original materials")
assert(is_dict(baseline),"baseline actual glTF")
def base_records=baseline.get("mat_records")
assert(base_records.len==4 && int(base_records[0].get("metallic_roughness"))!=int(base_records[0].get("occlusion")),"baseline independent texture IDs")
def base_stats=measure(base_records)
def base_capture=capture(baseline)
print(["baseline",base_stats,"draws",base_capture.get("draws")])
vk.wait_idle()
scene.destroy_scene(baseline)
_=ffi.any3(setter,"NY_GLTF_CHANNEL_PACKING","1",1)
assert(common.env_toggle("NY_GLTF_CHANNEL_PACKING",false),"optimized toggle")
def optimized=scene.load_scene_mesh(dir+"/quad-packed.gltf","Packed materials")
assert(is_dict(optimized),"optimized actual glTF")
def records=optimized.get("mat_records")
def r=records[0]
print(["optimized records",r.get("base"),r.get("metallic_roughness"),r.get("occlusion"),records[1].get("base"),records[1].get("metallic_roughness"),records[1].get("occlusion")])
assert(int(r.get("base"))==-1 && int(r.get("metallic_roughness"))>0 && int(r.get("metallic_roughness"))==int(r.get("occlusion")),"real linear ORM and neutral base removal")
assert(vk.texture_format(int(r.get("metallic_roughness")))==131,"native linear BC1 ORM")
assert(int(records[1].get("metallic_roughness"))==-1 && int(records[1].get("occlusion"))==-1,"neutral MR/AO removed")
assert(int(records[1].get("base"))==-1 && int(records[1].get("base_uv_xf1"))==0x80000000 && int(records[1].get("base_uv_xf0"))==0xffc64184,"nonneutral sRGB constant, no texture allocation")
assert(int(records[2].get("metallic_roughness"))!=int(records[2].get("occlusion")),"mismatched sampler stays separate")
assert(int(records[3].get("metallic_roughness"))!=int(records[3].get("occlusion")),"uncorrelated map channels reject BC1 packing")
for i in range(4) {
   for key in ["base_color_u32","alpha_u32","metallic_roughness_uv_set","occlusion_uv_set","base_uv_xf0","base_uv_xf1","mr_uv_xf0","mr_uv_xf1","occlusion_uv_xf0","occlusion_uv_xf1"] {
      if i==1 && (key=="base_uv_xf0" || key=="base_uv_xf1") { continue }
      assert(records[i].get(key)==base_records[i].get(key),"authored factors and independent UV transforms retained: "+key)
   }
   assert((int(records[i].get("material_u32"))&65535)==(int(base_records[i].get("material_u32"))&65535),"original metallic and roughness factors")
}

assert(int(r.get("occlusion_uv_set"))==1 && int(r.get("metallic_roughness_uv_set"))==0,"distinct authored UV sets")
def opt_stats=measure(records)
def opt_capture=capture(optimized)
print(["optimized",opt_stats,"draws",opt_capture.get("draws")])
assert(int(opt_stats.get("payload"))<int(base_stats.get("payload")) && int(opt_stats.get("allocated"))<int(base_stats.get("allocated")),"measured native texture byte reduction")
assert(int(opt_capture.get("draws"))>0 && int(opt_capture.get("draws"))<=int(base_capture.get("draws")),"no draw regression")
compare(base_capture.get("pixels"),opt_capture.get("pixels"))
vk.wait_idle()
scene.destroy_scene(optimized)
_=ffi.any3(setter,"NY_GLTF_CHANNEL_PACKING","0",1)
def uniform_base=scene.load_scene_mesh(dir+"/uniform.gltf","Uniform maps")
def uniform_base_records=uniform_base.get("mat_records")
def uniform_base_stats=measure(uniform_base_records)
def uniform_base_capture=capture(uniform_base)
vk.wait_idle()
scene.destroy_scene(uniform_base)
_=ffi.any3(setter,"NY_GLTF_CHANNEL_PACKING","1",1)
def uniform_packed=scene.load_scene_mesh(dir+"/uniform-packed.gltf","Uniform constants")
def uniform_records=uniform_packed.get("mat_records")
def uniform_rec=uniform_records[1]
for slot in ["base","metallic_roughness","occlusion","emissive"] {
   assert(int(uniform_base_records[1].get(slot,-1))>0 && int(uniform_rec.get(slot,-1))==-1,"real uniform texture replaced: "+slot)
}

for item in [["base",0xffc64184],["mr",0xffc64100],["occlusion",0xff000084],["emissive",0xffc64184]] {
   assert(int(uniform_rec.get(item[0]+"_uv_xf1"))==0x80000000 && int(uniform_rec.get(item[0]+"_uv_xf0"))==int(item[1]),"literal slot word: "+item[0])
}

def uniform_stats=measure(uniform_records)
def uniform_capture=capture(uniform_packed)
print(["uniform scalar/vector",uniform_base_stats,uniform_stats])
assert(int(uniform_stats.get("allocated"))<int(uniform_base_stats.get("allocated")),"uniform slot allocation reduction")
compare(uniform_base_capture.get("pixels"),uniform_capture.get("pixels"),false)
vk.wait_idle()
scene.destroy_scene(uniform_packed)
print("MATERIAL-CHANNELS-GPU-OK")
