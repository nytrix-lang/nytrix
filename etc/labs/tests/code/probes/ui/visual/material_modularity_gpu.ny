;; Native Vulkan authored atlas + trim + tileable materials, with independent
;; material-instance tints and metallic/roughness factors in one master draw.
;; NY_TEST_MATERIAL_GPU=1 adds the Studio shader graph pass (wgpu and glslc).
;; Run with NY_TEX_MIPS=0 and NY_GLTF_AUTO_FIT=0 for the authored atlas fixture.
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
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.viewer.engine.editor.material_gpu as preview
use core.os.render.viewer.engine.editor.materials as graph
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.texture.channels as channels
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.renderer as vr

fn png(str dir,int kind,int w,int h) {
   def data=bytes(w*h*4)
   def colors=[0xff0000ff,0xff00ff00,0xffff0000,0xff00ffff,0xffff00ff,0xffffff00]
   for y in range(h) {
      for x in range(w) {
         ;; Uniform BC1 blocks, nonuniform tile; the trim's two halves have
         ;; visibly different colors, and the repeated tile has four bands.
         def int k=(kind*2+(x/8)%2+(y/8)%2+(kind==2 && x>=w/2 ? 2 : 0))%colors.len
         store32(data,int(colors[k]),(y*w+x)*4)
      }
   }
   assert(is_ok(image.save({"width":w,"height":h,"channels":4,"data":data},dir+"/tile"+to_str(kind)+".png")),"authored PNG")
}

fn fixture(str dir) {
   png(dir,0,64,64) png(dir,1,64,64) png(dir,2,128,64) png(dir,3,32,32)
   def data=bytes(124)
   def pos=[[-0.45,-0.45,0.5],[0.45,-0.45,0.5],[0.45,0.45,0.5],[-0.45,0.45,0.5]]
   def uv=[[0.0,0.0],[1.0,0.0],[1.0,1.0],[0.0,1.0]]
   for i in range(4) {
      for c in range(3) { store32_f32(data,pos[i][c],i*12+c*4) }
      store32_f32(data,uv[i][0],48+i*8) store32_f32(data,uv[i][1],52+i*8)
      store32_f32(data,1.0-float(uv[i][0]),80+i*8) store32_f32(data,uv[i][1],84+i*8)
   }
   def inds=[0,1,2,0,2,3]
   for i in range(6) { store16(data,inds[i],112+i*2) }
   assert(is_ok(file_write(dir+"/quad.bin",data)),"authored geometry")
   mut images=[], textures=[], materials=[], meshes=[], nodes=[]
   for i in range(4) {
      images=images.append({"uri":"tile"+to_str(i)+".png"})
      textures=textures.append({"source":i,"sampler":i==3 ? 1 : 0})
      mut slot={"index":i}
      if i==2 { slot["extensions"]={"KHR_texture_transform":{"offset":[0.5,0.0],"scale":[0.5,1.0],"texCoord":1}} }
      if i==3 { slot["extensions"]={"KHR_texture_transform":{"scale":[2.0,2.0]}} }
      def tint=[0.6+float(i)*0.1,0.8-float(i)*0.1,0.45+float(i)*0.15,1.0]
      materials=materials.append({"doubleSided":true,"pbrMetallicRoughness":{"baseColorTexture":slot,"baseColorFactor":tint,"metallicFactor":0.15+float(i)*0.2,"roughnessFactor":0.3+float(i)*0.15}})
      meshes=meshes.append({"primitives":[{"attributes":{"POSITION":0,"TEXCOORD_0":1,"TEXCOORD_1":2},"indices":3,"material":i}]})
      nodes=nodes.append({"mesh":i,"translation":[i%2==0 ? -0.5 : 0.5,i<2 ? -0.5 : 0.5,0.0]})
   }
   def gltf={"asset":{"version":"2.0"},"extensionsUsed":["KHR_texture_transform"],"buffers":[{"uri":"quad.bin","byteLength":124}],"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":48,"target":34962},{"buffer":0,"byteOffset":48,"byteLength":32,"target":34962},{"buffer":0,"byteOffset":80,"byteLength":32,"target":34962},{"buffer":0,"byteOffset":112,"byteLength":12,"target":34963}],"accessors":[{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","min":[-0.45,-0.45,0.5],"max":[0.45,0.45,0.5]},{"bufferView":1,"componentType":5126,"count":4,"type":"VEC2"},{"bufferView":2,"componentType":5126,"count":4,"type":"VEC2"},{"bufferView":3,"componentType":5123,"count":6,"type":"SCALAR"}],"images":images,"textures":textures,"samplers":[{"magFilter":9728,"minFilter":9728,"wrapS":33071,"wrapT":33071},{"magFilter":9728,"minFilter":9728,"wrapS":10497,"wrapT":10497}],"materials":materials,"meshes":meshes,"nodes":nodes,"scenes":[{"nodes":[0,1,2,3]}],"scene":0}
   for name in ["base","atlas","master","reject"] { assert(is_ok(file_write(dir+"/"+name+".gltf",json_encode(gltf))),"real glTF fixture") }
}

@effects(all)
fn capture(dict group) dict {
   def vp=mat.mat4_identity()
   assert(gfx.begin_frame_clear(gfx.BLACK),"native frame")
   gfx.set_view_proj(vp) gfx.set_model_matrix(vp) gfx.set_cam_pos(0.0,0.0,3.0)
   gfx.set_scene_lights([{"type":"directional","direction":[0.0,0.0,-1.0],"color":[1.0,0.8,0.7],"intensity":1.0}])
   gfx.set_env_tex(-1) gfx.set_env_spec_tex(-1)
   assert(vr.configure_lighting(vp,false,false,0.0,0.0,-1.0,0,0,0.0,0.0,1.0,-1.0,1.0,1.0,1.0,false,false),"lighting")
   assert(scene.scene_fast_draw(group,vp),"draw actual materials")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"frame submit")
   def fb=gfx.read_framebuffer()
   def ptr p=gfx._snapshot_data_ptr(fb.get("data"))
   assert(p && int(fb.get("width"))==128 && int(fb.get("height"))==128,"native capture")
   def data=bytes(128*128*4)
   memcpy(__ffi_untag_ptr(data),p,data.len) free(p)
   {"pixels":data,"draws":int(vk.frame_stats().get("draws",0))}
}

fn compare(dict a,dict b,str label) {
   def p=a.get("pixels"), q=b.get("pixels")
   mut int worst=0, total=0, bright=0
   for i in range(128*128) {
      if load8(p,i*4)+load8(p,i*4+1)+load8(p,i*4+2)>15 { bright+=1 }
      for c in range(3) {
         def int error=int(abs(load8(p,i*4+c)-load8(q,i*4+c)))
         worst=max(worst,error) total+=error
      }
   }
   print([label,"draws",a.get("draws"),b.get("draws"),"RGB max/mean",worst,float(total)/(128.0*128.0*3.0),"lit",bright])
   assert(bright>10000 && worst<=2 && float(total)<128.0*128.0*0.03,"native material parity: "+label)
}

def dir=str.strip(run_capture("mktemp",["-d"],nil,false).get("stdout",""))
assert(fs.is_dir(dir),"fixture directory")
defer { for name in fs.list_dir(dir) { _=file_remove(dir+"/"+to_str(name)) } _=fs.remove_dir(dir) }
fixture(dir)
_=profile.set_bool("NY_TEX_MIPS",false)
assert(gfx.set_backend_type(gfx.BACKEND_VK) && gfx.init_window(128,128,"material master",0,false,false,1),"real native Vulkan")
assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"not fallback")
defer { gfx.shutdown() }
def lib=ffi.dlopen("libc.so.6",2)
def setter=ffi.tag_native(ffi.dlsym(lib,"setenv"))
assert(setter,"setenv")
_=ffi.any3(setter,"NY_GLTF_AUTO_FIT","0",1)
_=ffi.any3(setter,"NY_GLTF_CHANNEL_PACKING","1",1)
_=profile.set_bool("NY_GLTF_MATERIAL_ATLAS",false)
_=ffi.any3(setter,"NY_UI_VERTEX_MATERIAL_BATCH","0",1)
def base=scene.load_scene_mesh(dir+"/base.gltf","Baseline materials")
assert(is_dict(base) && int(base.get("gpu_parts_count"))==4,"baseline four parts")
def reference=capture(base)
assert(int(reference.get("draws"))==4,"baseline four Vulkan draws")

if __env_get("NY_TEST_MATERIAL_GPU")=="1" {
   def checker=graph.compile([["RGB",1.0,0.0,0.0],["RGB",0.0,1.0,0.0],["Check",0,1,1.0]])
   mut dict first={}
   for fmt in ["WGSL","GLSL","SPIR-V"] {
      def tile=preview.render_tile(checker,fmt)
      assert(tile["error"]=="",fmt+" "+tile["error"])
      def pixels=tile["pixels"]
      for y in range(64) {
         for x in range(64) {
            def int channel=((x>>3)+(y>>3))%2
            def int off=(64*y+x)*4
            assert(load8(pixels,off+channel)==255 && load8(pixels,off+1-channel)==0,fmt+" checker")
         }
      }
      vk.wait_idle()
      assert(scene.scene_material_preview(base,1,pixels),"bind "+fmt)
      def frame=capture(base)
      if first.len==0 { first=frame } else { compare(first,frame,fmt) }
   }
   def int tex=base["preview_texture"]
   def bad=preview.render_tile({"wgsl":"@fragment fn incomplete("},"WGSL")
   assert(bad["error"]!="","malformed shader rejected")
   compare(first,capture(base),"last good material")
   def edited_tile=preview.render_tile(graph.compile(graph.preset(2)),"WGSL")
   vk.wait_idle()
   assert(scene.scene_material_preview(base,1,edited_tile["pixels"]) && tex==base["preview_texture"],"in-place reload")
   def after=capture(base)
   mut int delta=0
   for i in range(128*128) {
      if load32(first["pixels"],4*i)!=load32(after["pixels"],4*i) { delta+=1 }
   }
   assert(delta>100 && delta<5000,"only selected material changes")
   vk.wait_idle()
   assert(scene.scene_material_preview(base,-1),"clear override")
   compare(reference,capture(base),"preview restore")
   preview.close()
   print("MATERIAL-GRAPH-GPU-OK")
}

vk.wait_idle() scene.destroy_scene(base)
_=profile.set_bool("NY_GLTF_MATERIAL_ATLAS",true)
def atlas=scene.load_scene_mesh(dir+"/atlas.gltf","Atlas materials")
def records=atlas.get("mat_records")
def int page=int(records[0].get("base"))
def rect0=channels.atlas_rect(int(records[0].get("base_uv_xf0")),int(records[0].get("base_uv_xf1")))
def rect1=channels.atlas_rect(int(records[1].get("base_uv_xf0")),int(records[1].get("base_uv_xf1")))
assert(page>0 && page==int(records[1].get("base")) && vk.texture_format(page)==132,"one BC1 atlas for two clamp sources")
assert(rect0.len==4 && rect1.len==4 && rect0!=rect1 && int(rect0[2])==64 && int(rect1[3])==64,"distinct 64x64 atlas rects")
assert(int(records[2].get("base"))!=page && int(records[3].get("base"))!=page,"trim and repeat retain own source and sampler")
print(["atlas page",page,vk.texture_size(page),rect0,rect1])
def atlas_capture=capture(atlas)
compare(reference,atlas_capture,"atlas")
vk.wait_idle() scene.destroy_scene(atlas)
_=ffi.any3(setter,"NY_UI_VERTEX_MATERIAL_BATCH","1",1)
_=ffi.any3(setter,"NY_GLTF_TEXEL_DENSITY","71",1)
_=ffi.any3(setter,"NY_GLTF_TEXEL_DENSITY_TOLERANCE","5",1)
def master=scene.load_scene_mesh(dir+"/master.gltf","Master instances")
print(["master parts",master.get("gpu_parts_count"),"density",master.get("master_density",[])])
assert(master.get("vertex_material_batch",false) && int(master.get("gpu_parts_count"))==1,"one real master draw")
def ds=master.get("master_density")
assert(ds.len==4,"measured every instance")
for d in ds {
   def s=d.get("density")
   assert(int(s.get("triangles"))==2 && float(s.get("min"))>=67.45 && float(s.get("max"))<=74.55,"world-space texel density enforced")
}

def batched=capture(master)
assert(int(batched.get("draws"))==1,"Vulkan draw reduction")
compare(reference,batched,"master")
vk.wait_idle()
def edited=scene.scene_apply_material_tweak(master,1,[0.25,0.5,0.75,1.0],0.35,0.6)
assert(!edited.get("vertex_material_batch",false) && int(edited.get("gpu_parts_count"))==4 && int(edited.get("material_tweak_revision"))==1,"material edit restores independent draws")
def edited_capture=capture(edited)
def before=batched.get("pixels"), after=edited_capture.get("pixels")
mut int changed=0
for i in range(128*128*4) { if load8(before,i)!=load8(after,i) { changed+=1 } }
assert(changed>100,"edited instance actually changes native pixels")
vk.wait_idle() scene.destroy_scene(edited)
_=ffi.any3(setter,"NY_GLTF_TEXEL_DENSITY","150",1)
def rejected=scene.load_scene_mesh(dir+"/reject.gltf","Density rejection")
assert(!rejected.get("vertex_material_batch",false) && int(rejected.get("gpu_parts_count"))==4,"density mismatch falls back to original draws")
compare(reference,capture(rejected),"density rejection")
vk.wait_idle()
def edited_ref=scene.scene_apply_material_tweak(rejected,1,[0.25,0.5,0.75,1.0],0.35,0.6)
compare(capture(edited_ref),edited_capture,"material edit after master demotion")
vk.wait_idle() scene.destroy_scene(edited_ref)
print("MATERIAL-MODULARITY-GPU-OK")
