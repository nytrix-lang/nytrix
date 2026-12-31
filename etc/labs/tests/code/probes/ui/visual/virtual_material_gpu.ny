;; Native Vulkan:
;; NY_UI_VIRTUAL_TEXTURES=1 NY_GLTF_AUTO_FIT=0 NYTRIX_VK_ALLOW_HEADLESS=1 NY_UI_BACKEND=none NY_UI_HEADLESS=1 build/release/ny-full --run=jit --no-progress etc/labs/tests/code/probes/ui/visual/virtual_material_gpu.ny
use core
use core.math (abs)
use core.os (temp_dir,pid,ticks,file_remove,file_write)
use core.os.fs as fs
use core.os.subprocess (run_capture)
use core.str as str
use core.math.parse.img as image
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.texture as tex
use core.os.render.viewer.graphics.texture.virtual as vt
use core.os.render.viewer.graphics.texture.virtual.registry as registry
use core.os.render.viewer.graphics.scene as scene

fn fixture(str dir) {
   def size = 2048
   def bytes_count = tex.rgba_mip_total_bytes(size,size)
   def ptr source = malloc(bytes_count)
   assert(source,"authored material source")
   defer { free(source) }
   for y in range(size) {
      for x in range(size) {
         def c = x < 128 ? 0xff0000ff : (x < 256 ? 0xff00ff00 : (x < 384 ? 0xffff0000 : 0xff808080))
         store32(source,c,(y*size+x)*4)
      }
   }
   def png = bytes(size*size*4)
   memcpy(png,source,png.len)
   def dict im = {"width":size,"height":size,"channels":4,"data":png}
   assert(is_ok(image.save(im,dir+"/color.png")),"real 2K PNG")
   ;; Deliberately distinct authored mip values prove which native material
   ;; lookup ran; ordinary glTF still refers to the PNG.
   mut off = size*size*4
   mut dim = size/2
   while dim >= 1 {
      def c = dim > 128 ? 0xff785028 : 0xff302010
      for i in range(dim*dim) { store32(source,c,off+i*4) }
      off += dim*dim*4
      dim = dim >> 1
   }
   assert(vt.pack(dir+"/color.png.nvt",size,43,source,bytes_count),"authored virtual material sidecar")
   def bin = bytes(92)
   def positions = [[0.0,0.0,0.5],[2048.0,0.0,0.5],[2048.0,2048.0,0.5],[0.0,2048.0,0.5]]
   def uvs = [[0.0,0.0],[1.0,0.0],[1.0,1.0],[0.0,1.0]]
   for i in range(4) {
      for c in range(3) { store32_f32(bin,positions[i][c],i*12+c*4) }
      for c in range(2) { store32_f32(bin,uvs[i][c],48+i*8+c*4) }
   }
   def indices = [0,1,2,0,2,3]
   for i in range(6) { store16(bin,indices[i],80+i*2) }
   assert(is_ok(file_write(dir+"/quad.bin",bin)),"quad geometry")
   def gltf = "{\"asset\":{\"version\":\"2.0\"},\"extensionsUsed\":[\"KHR_materials_unlit\"],\"buffers\":[{\"uri\":\"quad.bin\",\"byteLength\":92}],\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":48,\"target\":34962},{\"buffer\":0,\"byteOffset\":48,\"byteLength\":32,\"target\":34962},{\"buffer\":0,\"byteOffset\":80,\"byteLength\":12,\"target\":34963}],\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":4,\"type\":\"VEC3\",\"min\":[0,0,0.5],\"max\":[2048,2048,0.5]},{\"bufferView\":1,\"componentType\":5126,\"count\":4,\"type\":\"VEC2\"},{\"bufferView\":2,\"componentType\":5123,\"count\":6,\"type\":\"SCALAR\"}],\"images\":[{\"uri\":\"color.png\"}],\"samplers\":[{\"magFilter\":9729,\"minFilter\":9987,\"wrapS\":33071,\"wrapT\":33071}],\"textures\":[{\"source\":0,\"sampler\":0}],\"materials\":[{\"doubleSided\":true,\"extensions\":{\"KHR_materials_unlit\":{}},\"pbrMetallicRoughness\":{\"baseColorTexture\":{\"index\":0},\"metallicFactor\":0,\"roughnessFactor\":1}}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0,\"TEXCOORD_0\":1},\"indices\":2,\"material\":0}]}],\"nodes\":[{\"mesh\":0}],\"scenes\":[{\"nodes\":[0]}],\"scene\":0}"
   assert(is_ok(file_write(dir+"/quad.gltf",gltf)),"actual glTF scene")
}

fn view(f64 x, f64 extent=128.0) list {
   def m = mat.mat4_identity()
   m[2] = 2.0/extent
   m[7] = 2.0/extent
   m[14] = -1.0-x*2.0/extent
   m[15] = -1.0
   m
}

fn pixel(dict group,list vp,int r,int g,int b,str label,int x=64) {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin native material frame")
   gfx.set_view_proj(vp)
   gfx.set_model_matrix(mat.mat4_identity())
   assert(scene.scene_fast_draw(group,mat.mat4_identity()),"draw actual glTF scene")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit material frame")
   def fb = gfx.read_framebuffer()
   assert(is_dict(fb),"capture")
   def ptr pixels = gfx._snapshot_data_ptr(fb.get("data"))
   def width = int(fb.get("width"))
   def height = int(fb.get("height"))
   assert(pixels && width==128 && height==128,"native framebuffer")
   def off = (64*width+x)*4
   def ar,ag,ab = load8(pixels,off),load8(pixels,off+1),load8(pixels,off+2)
   print([label,ar,ag,ab])
   free(pixels)
   assert(int(abs(ar-r))<=5 && int(abs(ag-g))<=5 && int(abs(ab-b))<=5,label)
}

fn exercise() {
   def dir = str.strip(run_capture("mktemp",["-d"],nil,false).get("stdout",""))
   assert(dir.len>1 && fs.is_dir(dir),"fixture directory")
   defer {
      for name in fs.list_dir(dir) { _ = file_remove(dir+"/"+to_str(name)) }
      _ = fs.remove_dir(dir)
   }
   fixture(dir)
   assert(is_ok(file_write(dir+"/color.png.rvt","{\"version\":1,\"size\":3}")),"malformed RVT recipe")
   assert(gfx.set_backend_type(gfx.BACKEND_VK) &&
      gfx.init_window(128,128,"Virtual glTF material",0,false,false,1),"native GPU")
   assert(gfx.get_active_backend()==int(gfx.BACKEND_VK),"not mock")
   defer { gfx.shutdown() }
   def group = scene.load_scene_mesh(dir+"/quad.gltf","Virtual material")
   assert(is_dict(group),"loaded glTF")
   mut released = false
   defer { if !released { _ = scene.destroy_scene(group) } }
   def plan = group.get("virtual_textures",{})
   assert(plan.get("states",[]).len==1 && int(plan.get("triangles",0))==2,"virtual material and actual source triangles")
   def dict state = plan.get("states")[0]
   assert(!vt.stats(state).get("runtime"),"invalid RVT falls through to authored NVT")
   def list records = group.get("mat_records")
   def tail = int(records[0].get("base"))
   assert(tail==int(state.get("tail")) && registry.table_for(tail)==int(state.get("indirection")),
      "ordinary material record owns virtual tail identity")
   assert(int(vt.stats(state).get("resident"))==0 && int(vt.stats(state).get("gpu_bytes"))<1200000,"bounded GPU texture footprint")
   def v1 = view(128.0)
   pixel(group,v1,16,32,48,"missing scene material page samples tail")
   assert(scene.prepare_virtual_textures(group,v1,128.0,128.0,1),"first visible request")
   pixel(group,v1,40,80,120,"visible parent fallback through actual material")
   assert(scene.prepare_virtual_textures(group,v1,128.0,128.0,1),"second visible request")
   pixel(group,v1,0,255,0,"partially visible 2K material samples fine green page")
   assert(vt.resident_slot(state,0,1,0)>=0 && vt.resident_slot(state,0,8,8)<0 &&
      int(vt.stats(state).get("resident"))==2,"offscreen pages not loaded")
   assert(!scene.prepare_virtual_textures(group,v1,128.0,128.0),"unchanged view does not churn")
   def v2 = view(256.0)
   assert(scene.prepare_virtual_textures(group,v2,128.0,128.0,4),"pan streams next page")
   pixel(group,v2,0,0,255,"panned glTF material samples fine blue page")
   assert(vt.resident_slot(state,0,2,0)>=0 && int(vt.stats(state).get("resident"))<=4,"bounded visible subset")
   assert(scene.destroy_scene(group),"scene unload")
   released = true
   assert(registry.table_for(tail)<0,"registry cleared before descriptor reuse")
   assert(!state.get("slab") && !plan.get("slab"),"virtual owners released")
   _ = file_remove(dir+"/color.png.nvt")
   def ordinary = scene.load_scene_mesh(dir+"/quad.gltf","Conventional material")
   assert(is_dict(ordinary) && !ordinary.contains("virtual_textures"),"missing sidecar preserves conventional material path")
   defer { _ = scene.destroy_scene(ordinary) }
   def list ordinary_records = ordinary.get("mat_records")
   def ordinary_id = int(ordinary_records[0].get("base",-1))
   assert(ordinary_id>0 && int(gfx.texture_size(ordinary_id)[0])==2048 && registry.table_for(ordinary_id)==-1,"ordinary full-resolution source")
   pixel(ordinary,v1,0,255,0,"original 2K PNG samples normally without sidecar")
   ;; A runtime recipe replaces the ordinary source only when explicitly
   ;; authored. A one-texel stripe mask resolves to its exact average in
   ;; the parent/tail and to two distinct colors at the finest mip.
   def recipe = "{\"version\":1,\"size\":2048,\"base\":[0,0,0,255],\"layer\":[255,255,255,255],\"opacity\":128,\"cells\":2048,\"pattern\":\"stripes_x\"}"
   assert(is_ok(file_write(dir+"/color.png.rvt",recipe)),"runtime layer recipe")
   def runtime = scene.load_scene_mesh(dir+"/quad.gltf","Runtime virtual material")
   assert(is_dict(runtime),"loaded runtime glTF")
   defer { _ = scene.destroy_scene(runtime) }
   def dict runtime_plan = runtime.get("virtual_textures",{})
   def list states = runtime_plan.get("states",[])
   assert(states.len==1 && int(runtime_plan.get("triangles",0))==2,"runtime scene geometry")
   def dict rvt = states[0]
   def stats0 = vt.stats(rvt)
   assert(stats0.get("runtime") && int(stats0.get("baked"))==0 && int(stats0.get("resident"))==0 &&
      int(stats0.get("gpu_bytes"))<1200000,"procedural source uses bounded cache, no full bake")
   pixel(runtime,v1,137,137,137,"RVT filtered mip tail before any tile bake")
   assert(scene.prepare_virtual_textures(runtime,v1,128.0,128.0,1),"RVT parent bake")
   pixel(runtime,v1,137,137,137,"RVT filtered parent")
   assert(scene.prepare_virtual_textures(runtime,v1,128.0,128.0,1),"RVT fine bake")
   pixel(runtime,v1,188,188,188,"RVT native linear-light half-opacity blend")
   pixel(runtime,v1,0,0,0,"RVT adjacent unblended texel",65)
   assert(vt.resident_slot(rvt,0,1,0)>=0 && vt.resident_slot(rvt,0,8,8)<0 &&
      int(vt.stats(rvt).get("baked"))==2,"only requested procedural pages baked")
   def far = view(0.0,2048.0)
   assert(!scene.prepare_virtual_textures(runtime,far,128.0,128.0),"distant scene needs resident tail only")
   pixel(runtime,far,137,137,137,"distance selects analytically filtered RVT tail")
   assert(!scene.prepare_virtual_textures(runtime,v1,128.0,128.0),"return to near view retains useful resident pages")
   pixel(runtime,v1,188,188,188,"return to near view reuses procedural fine page")
   assert(scene.prepare_virtual_textures(runtime,v2,128.0,128.0,4),"pan streams next procedural region")
   pixel(runtime,v2,188,188,188,"panned runtime material samples baked blend")
   assert(int(vt.stats(rvt).get("baked"))<=4 && int(vt.stats(rvt).get("selected"))<=int(rvt.get("slots")) &&
      !scene.prepare_virtual_textures(runtime,v2,128.0,128.0),"bounded updates and unchanged-view stability")
}

exercise()
print("VIRTUAL-MATERIAL-GPU-OK")
