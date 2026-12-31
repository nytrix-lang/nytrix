;; Independent, editable glTF importer probes. Geometry, scene graphs and
;; animation tracks are assembled from source; only codec seeds are encoded.
module core.os.render.viewer.base.diagnostics.gltf.probes(build,ensure,names,manifest,make_case)
use core
use core.os (file_exists,file_write,file_remove,file_rename,pid)
use core.os.fs as fs
use core.os.path as path
use core.math.parse.data.json as json
use core.math.parse.3d.gltf.builder as builder
use core.math.encoding.base as base
use core.encoding as encoding
use core.math (pow)

def _tile_file="tile Δ.bin"
def _tile_uri="tile%20%CE%94.bin"
def _unlit="KHR_materials_unlit"
def _lights="KHR_lights_punctual"
def _visibility="KHR_node_visibility"
def _pointer="KHR_animation_pointer"

fn _case(str file,str expected,list extensions=[]) dict {
   {"file":file,"expected":expected,"extensions":extensions}
}

fn manifest() list {
   "The ordered catalog of the 31 standalone diagnostic models."
   [
      _case("meshopt-ext.glb","Decode one upright triangle with a two-unit base. An importer without this required codec should report it.",["EXT_meshopt_compression"]),
      _case("meshopt-khr.glb","Decode one upright triangle with a two-unit base. An importer without this required codec should report it.",["KHR_meshopt_compression"]),
      _case("draco.glb","Decode the same triangle as the Meshopt probes.",["KHR_draco_mesh_compression"]),
      _case("quantized-position.glb","Signed normalized SHORT positions should produce the same two-unit triangle.",["KHR_mesh_quantization"]),
      _case("ktx2-required.glb","Checkerboard with decoder support. Report a missing required decoder if unsupported.",["KHR_texture_basisu"]),
      _case("ktx2-optional.glb","Checkerboard with decoder support. Solid green is the authored fallback.",["KHR_texture_basisu"]),
      _case("webp-required.glb","Checkerboard with decoder support. Report a missing required decoder if unsupported.",["EXT_texture_webp"]),
      _case("webp-optional.glb","Checkerboard with decoder support. Solid green is the authored fallback.",["EXT_texture_webp"]),
      _case("instances-4096.glb","A 64 by 64 field of 4,096 triangles. Compare frame time and draw calls with the repeated-node file at the same camera.",["EXT_mesh_gpu_instancing"]),
      _case("nodes-4096.glb","The same 4,096 triangles, with one shared mesh and 4,096 ordinary nodes."),
      _case("visibility-inheritance.glb","One triangle on the left. A second triangle on the right identifies a renderer ignoring inherited node visibility.",[_visibility]),
      _case("legacy-specular-glossiness.glb","Green for the legacy specular-glossiness material. Red is its core metallic-roughness fallback.",["KHR_materials_pbrSpecularGlossiness"]),
      _case("khr_xmp_json_ld.glb","The asset points to the metadata packet titled Prism test tile.",["KHR_xmp_json_ld"]),
      _case("khr_xmp.glb","The asset points to the metadata packet titled Prism test tile.",["KHR_xmp"]),
      _case("scene-environment.glb","The metallic tile reflects one of six colored cube faces. Rotate the model under the authored scene light.",["EXT_lights_image_based"]),
      _case("scenes-and-cameras.glb","One triangle in the default perspective scene. Select scene two for two mirrored triangles through the orthographic camera."),
      _case("relative-uri.gltf","Exactly one upright triangle. The external and data-URI encodings must agree."),
      _case("data-uri.gltf","Exactly one upright triangle. The external and data-URI encodings must agree."),
      _case("nested-skin-instances.glb","Two triangles keep their separation. Only the top vertex moves during the two-second joint animation."),
      _case("morph-targets-12.glb","A different shape activates each second. Shapes 9 through 12 must still move vertices on implementations supporting all targets."),
      _case("linear-filter-midpoint.glb","Left samples black and white halfway between texel centers. Right uses linear 0.5. The triangles must match under identical tone mapping.",[_unlit]),
      _case("gamma-ancillary.glb","Left samples black and white halfway between texel centers. Right uses linear 0.5. The triangles must match under identical tone mapping.",[_unlit]),
      _case("photometric-distance.glb","With auto lighting and auto exposure off, compare the center pixel. Scenes 1–3 give 16 lux at the origin. Scene 4 gives 4 lux. Scene 5 adds a visible spot cone. Scene 6 gives 16 lux directionally.",[_lights]),
      _case("morph-multiple-primitives.glb","Both triangle tips rise together even though one mesh contains two primitives."),
      _case("vertex-times-texture-npot.glb","Both colors match. The left multiplies a linear factor, normalized vertex color and a decoded 3 by 5 base-color texture.",[_unlit]),
      _case("pointer-color-and-visibility.glb","Scrub through seconds 0, 1, 2 and 3. The light turns off, the tile hides, then both return. Inspect the base-color change separately.",[_pointer,_visibility,_lights]),
      _case("Δ-❤♻.glb","Preserve the UTF-8 filenames and node, material and mesh names. The geometry is one triangle."),
      _case("material-variants.glb","Switch Copper and Cobalt. Color and reflectance change on the same triangle. Clearing the selection restores the default material.",["KHR_materials_variants"]),
      _case("alpha-opaque.glb","All four triangles cover the background. Source alpha is 0, 127, 128 and 255 out of 255.",[_unlit]),
      _case("alpha-mask.glb","Only the two rightmost triangles are visible. Source alpha is 0, 127, 128 and 255 out of 255.",[_unlit]),
      _case("alpha-blend.glb","The first triangle is transparent, the middle two have about half coverage, and the last is solid. Source alpha is 0, 127, 128 and 255 out of 255.",[_unlit])
   ]
}

fn names() list {
   mut list out=[]
   for c in manifest() { out=out.append(c.get("file")) }
   out
}

fn _triangle() list { [-1,-1,0,1,-1,0,0,1,0] }

fn _uv() list { [0,1,1,1,0.5,0] }

fn _normals() list { [0,0,1,0,0,1,0,0,1] }

fn _identity() list { [1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1] }

fn _u8s(list values) str {
   def int n=values.len
   def ptr p=bytes_new_raw(n+1)
   for i in range(n) { store8(p,int(values[i]),i) }
   store8(p,0,n)
   init_str(p,n)
}

fn _u16s(list values) str {
   def int n=values.len*2
   def ptr p=bytes_new_raw(n+1)
   for i in range(values.len) {
      def int v=int(values[i])
      store8(p,v&255,2*i)
      store8(p,(v>>8)&255,2*i+1)
   }
   store8(p,0,n)
   init_str(p,n)
}

fn _mesh(int pos=0,int material=0) dict {
   {"primitives":[{"attributes":{"POSITION":pos},"material":material}]}
}

fn _document(bool position=true) dict {
   def dict s=builder.document("Prism diagnostic laboratory")
   def dict d=builder.json_doc(s)
   d["scenes"]=[{"nodes":[0]}]
   d["nodes"]=[{"mesh":0}]
   d["meshes"]=[_mesh()]
   d["materials"]=[{"doubleSided":true,"pbrMetallicRoughness":{"baseColorFactor":[0.76,0.49,0.25,1],"metallicFactor":0}}]
   if position {
      builder.add_accessor(s,builder.pack_f32(_triangle()),5126,"VEC3",3,
         {"min":[-1,-1,0],"max":[1,1,0]},{"target":34962})
      def dict v=d.get("bufferViews")[0]
      v.delete("byteOffset")
   }
   s
}

fn _add(dict d,str key,any val) int {
   builder.push(d,key,val)
}

fn _ext_entry(str key,any val) dict {
   def dict out={}
   out[key]=val
   out
}

fn _scene(dict d) dict { d.get("scenes")[0] }

fn _node(dict d) dict { d.get("nodes")[0] }

fn _primitive(dict d) dict { d.get("meshes")[0].get("primitives")[0] }

fn _pbr(dict d) dict { d.get("materials")[0].get("pbrMetallicRoughness") }

fn _attr(dict d,str name,int accessor) int {
   def dict a=_primitive(d).get("attributes")
   a[name]=accessor
   accessor
}

fn _extend(dict d,str key,bool required=false) any {
   builder.extension(d,key,required)
}

fn _accessor(dict s,any data,int component,str shape,int count,dict extra={}) int {
   builder.add_accessor(s,data,component,shape,count,extra)
}

fn _floats(dict s,list values,str shape,int count,dict extra={}) int {
   _accessor(s,builder.pack_f32(values),5126,shape,count,extra)
}

fn _image(dict s,str data,str mime="image/png") int {
   _add(builder.json_doc(s),"images",{"mimeType":mime,"bufferView":builder.append_buffer(s,data)})
}

fn _codec(str name) str {
   ;; These are only encoded codec seeds: two meshopt streams and one Draco
   ;; triangle, plus 16x16 checkerboards (KTX2/Basis and lossless WebP).
   if name=="meshopt-ext" { return base.decode64("oAAAAQwAAAD/ATwAAAD/fQAAAAEMAAAA/wAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgL8AAIC/AAAAAA==") }
   if name=="meshopt-khr" { return base.decode64("ofrqqgAA/wD/fQAA/wAAAAAAAAAAAAAAgL8AAIC/AAAAAAAAAA==") }
   if name=="draco" { return base.decode64("RFJBQ08CAgEBAAAAAwEAAQAAAQf/AREB/wAAAQAJAwAAAgEBAQANA1UVJ60qAwRwgen/AACA/xcAAAAAAAAA/w8AAAAAgL8AAIC/AAAAAAAAAEAM") }
   if name=="ktx2" { return base.decode64("q0tUWCAyMLsNChoKAAAAAAEAAAAQAAAAEAAAAAAAAAAAAAAAAQAAAAUAAAACAAAAyAAAACwAAAD0AAAAJAAAAAAAAAAAAAAAAAAAAAAAAACDAQAAAAAAADAAAAAAAAAAAAEAAAAAAABjAQAAAAAAACAAAAAAAAAAQAAAAAAAAABKAQAAAAAAABkAAAAAAAAAEAAAAAAAAAAxAQAAAAAAABkAAAAAAAAAEAAAAAAAAAAYAQAAAAAAABkAAAAAAAAAEAAAAAAAAAAsAAAAAAAAAAIAKACmAQIAAwMAAAAAAAAAAAAAAAB/AAAAAAAAAAAA/////x8AAABLVFh3cml0ZXIAQmFzaXMgVW5pdmVyc2FsIDEuMTUAACi1L/0gEIEAAJdT7eofTKYAAAAAAAAAAAAotS/9IBCBAACXU+3qH0ymAAAAAAAAAAAAKLUv/SAQgQAA9Sagj/aL7svJPMM8AwAAACi1L/0gQL0AAIAbNk0rSpq6H13uVe7uVe5VAQCaaC4BKLUv/WAAADUBAIgXpgntfyyJAQAXGhDov7aMAAmgkPP0kDMPXVFkUcim0TD26rIU") }
   if name=="webp" { return base.decode64("UklGRiwAAABXRUJQVlA4TB8AAAAvD8ADAA/wmabDgB4Ne/4jDQKBBGF/yyVyiOh/TkwAAA==") }
   ""
}

;; Tiny RGB PNG encoder for the source colors of these probes. It uses a single
;; stored DEFLATE block (all images here are smaller than 64 KiB), so no codec
;; or image library is needed to generate the uncompressed pixel samples.
fn _be(int v) str { _u8s([(v>>24)&255,(v>>16)&255,(v>>8)&255,v&255]) }

fn _crc(str data) int {
   mut int crc=0xffffffff
   for i in range(data.len) {
      crc=crc^load8(data,i)
      for bit in range(8) { crc=(crc>>1)^((crc&1)!=0 ? 0xedb88320 : 0) }
   }
   crc^0xffffffff
}

fn _chunk(str kind,str body) str {
   def str content=kind+body
   _be(body.len)+content+_be(_crc(content))
}

fn _png(int w,int h,list colors,int gamma=0) str {
   ;; colors is either one solid RGB triple or one RGB triple per pixel.
   mut list raw=[]
   mut int a=1
   mut int b=0
   for y in range(h) {
      raw=raw.append(0)
      for x in range(w) {
         def list rgb=colors[colors.len==1 ? 0 : y*w+x]
         for c in rgb { raw=raw.append(c) }
      }
   }
   for c in raw {
      a=(a+int(c))%65521
      b=(b+a)%65521
   }
   def int size=raw.len
   def str z=_u8s([0x78,0x01,0x01])+_u16s([size,0xffff^size])+_u8s(raw)+_be((b<<16)|a)
   def str header=_be(w)+_be(h)+_u8s([8,2,0,0,0])
   def str g=gamma>0 ? _chunk("gAMA",_be(gamma)) : ""
   _u8s([137,80,78,71,13,10,26,10])+_chunk("IHDR",header)+g+_chunk("IDAT",z)+_chunk("IEND","")
}

fn _meshopt(dict s,str name,str key) any {
   def dict d=builder.json_doc(s)
   def str data=_codec(name)
   _extend(d,key,true)
   builder.append_buffer(s,data)
   _add(d,"buffers",{"byteLength":36,"extensions":_ext_entry(key,{"fallback":true})})
   def dict v=d.get("bufferViews")[0]
   v["buffer"]=1
   v.delete("byteOffset")
   v["byteLength"]=36
   v["target"]=34962
   v["byteStride"]=12
   v["extensions"]=_ext_entry(key,{"buffer":0,"byteOffset":0,"byteLength":data.len,"byteStride":12,"count":3,"mode":"ATTRIBUTES"})
   _add(d,"accessors",{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[-1,-1,0],"max":[1,1,0]})
}

fn _draco(dict s) any {
   def dict d=builder.json_doc(s)
   def str key="KHR_draco_mesh_compression"
   _extend(d,key,true)
   def str data=_codec("draco")
   builder.append_buffer(s,data)
   def dict v=d.get("bufferViews")[0]
   v.delete("byteOffset")
   _add(d,"accessors",{"componentType":5126,"count":3,"type":"VEC3","min":[-1,-1,0],"max":[1,1,0]})
   _add(d,"accessors",{"componentType":5123,"type":"SCALAR","count":3})
   def dict p=_primitive(d)
   p["indices"]=1
   p["extensions"]=_ext_entry(key,{"bufferView":0,"attributes":{"POSITION":0}})
}

fn _quantized(dict s) any {
   def dict d=builder.json_doc(s)
   _extend(d,"KHR_mesh_quantization",true)
   mut list vals=[]
   for xy in [[-1,-1],[1,-1],[0,1]] {
      vals=vals.extend([xy[0]*32767,xy[1]*32767,0,0])
   }
   builder.add_accessor(s,builder.pack_uint(vals,2),5122,"VEC3",3,
      {"normalized":true,"min":[-32767,-32767,0],"max":[32767,32767,0]},{"target":34962,"byteStride":8})
   def dict v=d.get("bufferViews")[0]
   v.delete("byteOffset")
}

fn _texture(dict s,str codec,str key,str mime,bool fallback) any {
   def dict d=builder.json_doc(s)
   _extend(d,key,!fallback)
   _image(s,_codec(codec),mime)
   def dict texture={"extensions":_ext_entry(key,{"source":0})}
   if fallback {
      texture["source"]=_image(s,_png(4,4,[[30,155,102]]))
   }
   d["textures"]=[texture]
   _attr(d,"TEXCOORD_0",_floats(s,_uv(),"VEC2",3))
   def dict pbr=_pbr(d)
   pbr["baseColorFactor"]=[1,1,1,1]
   pbr["baseColorTexture"]={"index":0}
}

fn _grid(dict s,bool instanced,int width=64,int height=64,f64 spacing=2.1) any {
   def dict d=builder.json_doc(s)
   mut list offsets=[]
   mut list nodes=[]
   mut list roots=[]
   for y in range(height) {
      for x in range(width) {
         def list v=[float(x)*spacing,float(y)*spacing,0]
         if instanced { offsets=offsets.extend(v) }
         else {
            roots=roots.append(nodes.len)
            nodes=nodes.append({"mesh":0,"translation":v})
         }
      }
   }
   if instanced {
      def str key="EXT_mesh_gpu_instancing"
      _extend(d,key,true)
      def int a=_floats(s,offsets,"VEC3",width*height)
      def dict n=_node(d)
      n["extensions"]=_ext_entry(key,{"attributes":{"TRANSLATION":a}})
   } else {
      d["nodes"]=nodes
      def dict scene=_scene(d)
      scene["nodes"]=roots
   }
}

fn _inheritance(dict d) any {
   _extend(d,_visibility)
   d["nodes"]=[{"mesh":0,"translation":[-1.2,0,0]},
      {"children":[2],"extensions":_ext_entry(_visibility,{"visible":false})},
      {"mesh":0,"translation":[1.2,0,0]}]
   def dict sc=_scene(d)
   sc["nodes"]=[0,1]
}

fn _legacy(dict d) any {
   def str key="KHR_materials_pbrSpecularGlossiness"
   _extend(d,key)
   def dict pbr=_pbr(d)
   pbr["baseColorFactor"]=[0.7,0.16,0.1,1]
   def dict mat=d.get("materials")[0]
   mat["extensions"]=_ext_entry(key,{"diffuseFactor":[0.1,0.55,0.3,1],"specularFactor":[0.04,0.04,0.04],"glossinessFactor":0.45})
}

fn _xmp(dict d,bool json_ld) any {
   def str key=json_ld ? "KHR_xmp_json_ld" : "KHR_xmp"
   _extend(d,key)
   def dict context={"dc":"http://purl.org/dc/elements/1.1/"}
   def dict packet={"dc:title":"Prism test tile","dc:creator":["Prism"]}
   if json_ld { packet["@context"]=context }
   def dict ext={"packets":[packet]}
   if !json_ld { ext["@context"]=context }
   d["extensions"]=_ext_entry(key,ext)
   def dict asset=d.get("asset")
   asset["extensions"]=_ext_entry(key,{"packet":0})
}

fn _environment(dict s) any {
   def dict d=builder.json_doc(s)
   def str key="EXT_lights_image_based"
   _extend(d,key)
   for rgb in [[255,80,40],[60,110,220],[220,220,220],[45,45,45],[160,205,115],[215,145,86]] {
      _image(s,_png(16,16,[rgb]))
   }
   mut list irradiance=[[1.2,0.9,0.7]]
   for i in range(8) { irradiance=irradiance.append([0,0,0]) }
   d["extensions"]=_ext_entry(key,{"lights":[{"intensity":1,"specularImageSize":16,"specularImages":[[0,1,2,3,4,5]],"irradianceCoefficients":irradiance}]})
   def dict sc=_scene(d)
   sc["extensions"]=_ext_entry(key,{"light":0})
   def dict pbr=_pbr(d)
   pbr["metallicFactor"]=1
   pbr["roughnessFactor"]=0.06
}

fn _cameras(dict d) any {
   _add(d,"scenes",{"name":"Mirrored pair","nodes":[1,2,4]})
   d["nodes"]=[{"mesh":0},{"mesh":0,"scale":[-1,1,1],"translation":[-1.2,0,0]},
      {"mesh":0,"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,1.2,0,0,1]},
      {"camera":0,"translation":[0,0,4]},{"camera":1,"translation":[0,0,4]}]
   d["cameras"]=[{"name":"Infinite perspective","type":"perspective","perspective":{"yfov":0.72,"znear":0.05}},
      {"name":"Orthographic","type":"orthographic","orthographic":{"xmag":2,"ymag":1.5,"znear":0.05,"zfar":50}}]
   def dict sc=_scene(d)
   sc["nodes"]=[0,3]
}

fn _animation(dict d,int tin,int tout,str target,list nodes,str interpolation="") int {
   def dict sampler={"input":tin,"output":tout}
   if interpolation!="" { sampler["interpolation"]=interpolation }
   mut list channels=[]
   for n in nodes {
      channels=channels.append({"sampler":0,"target":{"node":n,"path":target}})
   }
   _add(d,"animations",{"samplers":[sampler],"channels":channels})
}

fn _skin(dict s) any {
   def dict d=builder.json_doc(s)
   d["nodes"]=[
      {"children":[1,4],"translation":[-1.2,0,0]},{"children":[2]},{"children":[3]},
      {},{"mesh":0,"skin":0},
      {"children":[6,9],"translation":[1.2,0,0]},{"children":[7]},{"children":[8]},
      {},{"mesh":0,"skin":1}]
   def dict sc=_scene(d)
   sc["nodes"]=[0,5]
   _attr(d,"JOINTS_0",_accessor(s,builder.pack_uint([0,0,0,0,0,0,0,0,2,0,0,0],1),5121,"VEC4",3))
   _attr(d,"WEIGHTS_0",_accessor(s,builder.pack_uint([255,0,0,0,255,0,0,0,255,0,0,0],1),
         5121,"VEC4",3,{"normalized":true}))
   mut list matrices=[]
   for i in range(3) { matrices=matrices.extend(_identity()) }
   def int ibm=_floats(s,matrices,"MAT4",3)
   d["skins"]=[{"joints":[1,2,3],"skeleton":1,"inverseBindMatrices":ibm},
      {"joints":[6,7,8],"skeleton":6,"inverseBindMatrices":ibm}]
   def int tin=_floats(s,[0,1,2],"SCALAR",3,{"min":[0],"max":[2]})
   def int tout=_floats(s,[0,0,0,0.4,0.4,0,0,0,0],"VEC3",3)
   _animation(d,tin,tout,"translation",[3,8])
}

fn _morph_targets(dict s,int count=12) any {
   def dict d=builder.json_doc(s)
   def dict p=_primitive(d)
   mut list targets=[]
   mut list weights=[]
   for i in range(count) {
      mut list delta=[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0]
      def int axis=(i/3)%2
      def f64 value=0.04*float(1+i)
      delta[(i%3)*3+axis]=value
      def list hi=[0.0,0.0,0.0]
      hi[axis]=value
      def int a=_floats(s,delta,"VEC3",3,{"min":[0,0,0],"max":hi})
      targets=targets.append({"POSITION":a})
      weights=weights.append(0.0)
   }
   p["targets"]=targets
   def dict m=d.get("meshes")[0]
   m["weights"]=weights
   mut list times=[]
   mut list samples=[]
   for i in range(count+1) {
      times=times.append(i)
      for j in range(count) { samples=samples.append(i%count==j ? 1.0 : 0.0) }
   }
   def int tin=_floats(s,times,"SCALAR",count+1,{"min":[0],"max":[count]})
   def int tout=_floats(s,samples,"SCALAR",count*(count+1))
   _animation(d,tin,tout,"weights",[0],"STEP")
}

fn _unlit_material(list color=[],bool texture=false) dict {
   def dict pbr={}
   if color.len>0 { pbr["baseColorFactor"]=color }
   if texture { pbr["baseColorTexture"]={"index":0} }
   {"extensions":_ext_entry(_unlit,{}),"pbrMetallicRoughness":pbr}
}

fn _pair(dict d) any {
   _add(d,"meshes",_mesh(0,1))
   d["nodes"]=[{"mesh":0,"translation":[-1.1,0,0]},{"mesh":1,"translation":[1.1,0,0]}]
   def dict sc=_scene(d)
   sc["nodes"]=[0,1]
}

fn _midpoint(dict s,bool gamma) any {
   def dict d=builder.json_doc(s)
   _extend(d,_unlit)
   d["materials"]=[_unlit_material([],true),_unlit_material([0.5,0.5,0.5,1])]
   _image(s,_png(2,1,[[0,0,0],[255,255,255]],gamma ? 100000 : 0))
   d["textures"]=[{"sampler":0,"source":0}]
   d["samplers"]=[{"magFilter":9729,"minFilter":9729,"wrapS":33071,"wrapT":33071}]
   _attr(d,"TEXCOORD_0",_floats(s,[0.5,0.5,0.5,0.5,0.5,0.5],"VEC2",3))
   _pair(d)
}

fn _photometric(dict s) any {
   def dict d=builder.json_doc(s)
   _extend(d,_lights)
   def dict pbr=_pbr(d)
   pbr["baseColorFactor"]=[0.5,0.5,0.5,1]
   pbr["roughnessFactor"]=1
   _attr(d,"NORMAL",_floats(s,_normals(),"VEC3",3))
   d["cameras"]=[{"type":"orthographic","orthographic":{"xmag":1.2,"ymag":1.2,"znear":0.01,"zfar":10}}]
   _add(d,"nodes",{"camera":0,"translation":[0,0,5]})
   d["scenes"]=[]
   mut list lights=[]
   for setup in [[1,16,"point"],[2,64,"point"],[4,256,"point"],[2,16,"point"],[2,64,"spot"],[2,16,"directional"]] {
      def int distance=setup[0]
      def int power=setup[1]
      def str kind=setup[2]
      def dict light={"type":kind,"intensity":power}
      if kind=="spot" { light["spot"]={"innerConeAngle":0.16,"outerConeAngle":0.4} }
      def int node=_add(d,"nodes",{"translation":[0,0,distance],"extensions":_ext_entry(_lights,{"light":lights.len})})
      lights=lights.append(light)
      _add(d,"scenes",{"name":kind+" "+to_str(distance)+" m / "+to_str(power),"nodes":[0,1,node]})
   }
   d["extensions"]=_ext_entry(_lights,{"lights":lights})
}

fn _morph_parts(dict s,f64 offset=1.1,f64 rise=0.7) any {
   def dict d=builder.json_doc(s)
   def dict m=d.get("meshes")[0]
   m["weights"]=[0.0]
   mut list parts=[]
   for j in range(2) {
      def f64 shift=j==0 ? -offset : offset
      def list vs=_triangle()
      for i in [0,3,6] { vs[i]=float(vs[i])+shift }
      def int pos=_floats(s,vs,"VEC3",3,{"min":[shift-1.0,-1,0],"max":[shift+1.0,1,0]})
      def int delta=_floats(s,[0,0,0,0,0,0,0,rise,0],"VEC3",3,{"min":[0,0,0],"max":[0,rise,0]})
      parts=parts.append({"attributes":{"POSITION":pos},"targets":[{"POSITION":delta}],"material":0})
   }
   m["primitives"]=parts
   def int tin=_floats(s,[0,1,2],"SCALAR",3,{"min":[0],"max":[2]})
   def int tout=_floats(s,[0,1,0],"SCALAR",3)
   _animation(d,tin,tout,"weights",[0])
}

fn _npot(dict s) any {
   def dict d=builder.json_doc(s)
   _attr(d,"NORMAL",_floats(s,_normals(),"VEC3",3))
   def list vertex=[255,80,40,255]
   mut list colors=[]
   for i in range(3) { colors=colors.extend(vertex) }
   _attr(d,"COLOR_0",_accessor(s,builder.pack_uint(colors,1),5121,"VEC4",3,{"normalized":true}))
   _attr(d,"TEXCOORD_0",_floats(s,_uv(),"VEC2",3))
   def list source=[170,220,140]
   _image(s,_png(3,5,[source]))
   d["textures"]=[{"source":0}]
   def list factor=[0.7,0.58,0.4,1]
   mut list expected=[]
   for i in range(3) {
      def f64 linear=pow((float(source[i])/255.0+0.055)/1.055,2.4)
      expected=expected.append(float(factor[i])*(float(vertex[i])/255.0)*linear)
   }
   expected=expected.append(1)
   d["materials"]=[_unlit_material(factor,true),_unlit_material(expected)]
   _extend(d,_unlit)
   _pair(d)
}

fn _pointer_animation(dict s) any {
   def dict d=builder.json_doc(s)
   for key in [_pointer,_visibility,_lights] { _extend(d,key) }
   def dict n=_node(d)
   n["extensions"]=_ext_entry(_visibility,{"visible":true})
   d["extensions"]=_ext_entry(_lights,{"lights":[{"type":"point","intensity":100}]})
   def dict ext=_ext_entry(_lights,{"light":0})
   ext[_visibility]={"visible":true}
   _add(d,"nodes",{"translation":[0,0,2],"extensions":ext})
   def dict sc=_scene(d)
   sc["nodes"]=[0,1]
   def int tin=_floats(s,[0,1,2,3],"SCALAR",4,{"min":[0],"max":[3]})
   mut list samplers=[]
   mut list channels=[]
   for track in [
      ["/nodes/0/extensions/KHR_node_visibility/visible",[1,1,0,1],"SCALAR"],
      ["/nodes/1/extensions/KHR_node_visibility/visible",[1,0,1,1],"SCALAR"],
      ["/materials/0/pbrMetallicRoughness/baseColorFactor",[1,0.3,0.2,1,0.2,0.4,1,1,0.2,0.4,1,1,1,0.3,0.2,1],"VEC4"]] {
      def int tout=_floats(s,track[1],track[2],4)
      channels=channels.append({"sampler":samplers.len,"target":{"path":"pointer","extensions":_ext_entry(_pointer,{"pointer":track[0]})}})
      samplers=samplers.append({"input":tin,"output":tout,"interpolation":"STEP"})
   }
   d["animations"]=[{"samplers":samplers,"channels":channels}]
}

fn _utf8_names(dict d) any {
   def dict n=_node(d)
   def dict mesh=d.get("meshes")[0]
   def dict mat=d.get("materials")[0]
   n["name"]="Éprouvette Δ ❤♻"
   mesh["name"]="三角形"
   mat["name"]="Cuivre ☀"
}

fn _variants(dict d) any {
   def str key="KHR_materials_variants"
   _extend(d,key)
   d["extensions"]=_ext_entry(key,{"variants":[{"name":"Copper"},{"name":"Cobalt"}]})
   _add(d,"materials",{"name":"Copper","doubleSided":true,"pbrMetallicRoughness":{
            "baseColorFactor":[0.84,0.32,0.13,1],"metallicFactor":0.85,"roughnessFactor":0.28}})
   _add(d,"materials",{"name":"Cobalt","doubleSided":true,"pbrMetallicRoughness":{
            "baseColorFactor":[0.09,0.21,0.76,1],"metallicFactor":0.05,"roughnessFactor":0.4}})
   def dict p=_primitive(d)
   p["extensions"]=_ext_entry(key,{"mappings":[{"material":1,"variants":[0]},{"material":2,"variants":[1]}]})
}

fn _alpha(dict d,str mode) any {
   _extend(d,_unlit)
   d["materials"]=[]
   d["meshes"]=[]
   d["nodes"]=[]
   def list levels=[0,127,128,255]
   for i in range(levels.len) {
      def dict m=_unlit_material([0.85,0.29,0.12,float(levels[i])/255.0])
      m["alphaMode"]=mode
      if mode=="MASK" { m["alphaCutoff"]=0.5 }
      _add(d,"materials",m)
      _add(d,"meshes",_mesh(0,i))
      _add(d,"nodes",{"mesh":i,"translation":[(float(i)-1.5)*2.12,0,0]})
   }
   def dict sc=_scene(d)
   sc["nodes"]=[0,1,2,3]
}

fn _recipe(str file) dict {
   def str name=path.splitext(file)[0]
   def bool normal=name!="meshopt-ext" && name!="meshopt-khr" && name!="draco" && name!="quantized-position"
   def dict s=_document(normal)
   def dict d=builder.json_doc(s)
   match name {
      "meshopt-ext" -> { _meshopt(s,name,"EXT_meshopt_compression") }
      "meshopt-khr" -> { _meshopt(s,name,"KHR_meshopt_compression") }
      "draco" -> { _draco(s) }
      "quantized-position" -> { _quantized(s) }
      "ktx2-required" -> { _texture(s,"ktx2","KHR_texture_basisu","image/ktx2",false) }
      "ktx2-optional" -> { _texture(s,"ktx2","KHR_texture_basisu","image/ktx2",true) }
      "webp-required" -> { _texture(s,"webp","EXT_texture_webp","image/webp",false) }
      "webp-optional" -> { _texture(s,"webp","EXT_texture_webp","image/webp",true) }
      "instances-4096" -> { _grid(s,true) }
      "nodes-4096" -> { _grid(s,false) }
      "visibility-inheritance" -> { _inheritance(d) }
      "legacy-specular-glossiness" -> { _legacy(d) }
      "khr_xmp_json_ld" -> { _xmp(d,true) }
      "khr_xmp" -> { _xmp(d,false) }
      "scene-environment" -> { _environment(s) }
      "scenes-and-cameras" -> { _cameras(d) }
      "relative-uri" -> { def dict buffer=d.get("buffers")[0] buffer["uri"]=_tile_uri }
      "data-uri" -> {
         def bytes data=builder.binary(s)
         def dict buffer=d.get("buffers")[0]
         buffer["uri"]="data:application/octet-stream;base64,"+encoding.base64_encode(ptr_add(data,0),data.len)
      }
      "nested-skin-instances" -> { _skin(s) }
      "morph-targets-12" -> { _morph_targets(s) }
      "linear-filter-midpoint" -> { _midpoint(s,false) }
      "gamma-ancillary" -> { _midpoint(s,true) }
      "photometric-distance" -> { _photometric(s) }
      "morph-multiple-primitives" -> { _morph_parts(s) }
      "vertex-times-texture-npot" -> { _npot(s) }
      "pointer-color-and-visibility" -> { _pointer_animation(s) }
      "Δ-❤♻" -> { _utf8_names(d) }
      "material-variants" -> { _variants(d) }
      "alpha-opaque" -> { _alpha(d,"OPAQUE") }
      "alpha-mask" -> { _alpha(d,"MASK") }
      "alpha-blend" -> { _alpha(d,"BLEND") }
      _ -> { return {} }
   }
   s
}

fn _mkdirs(str dir,int depth=0) bool {
   if dir=="" || depth>32 { return false }
   if fs.is_dir(dir) { return true }
   if file_exists(dir) { return false }
   def str parent=path.dirname(dir)
   if parent==dir || !_mkdirs(parent,depth+1) { return false }
   _=fs.make_dir(dir)
   fs.is_dir(dir)
}

fn _write_new(str dest,any content) bool {
   if file_exists(dest) { return fs.is_file(dest) }
   def str temp=dest+".tmp-"+to_str(pid())
   if file_exists(temp) { return false }
   if !is_ok(file_write(temp,content)) { _=file_remove(temp) return false }
   if file_exists(dest) { _=file_remove(temp) return fs.is_file(dest) }
   if !is_ok(file_rename(temp,dest)) { _=file_remove(temp) return false }
   true
}

fn make_case(int index) dict {
   "Build a self-contained probe for an in-memory Engine preview. URI cases stay in the file suite."
   def cases=manifest()
   if index<0 || index>=cases.len { return {} }
   def c=cases[index]
   def str file=c["file"]
   if path.extname(file)!=".glb" { return {} }
   def ctx=_recipe(file)
   if ctx.len==0 { return {} }
   def doc=builder.json_doc(ctx)
   _scene(doc)["name"]=path.splitext(file)[0]
   doc["asset"]["extras"]={"expected":c["expected"]}
   ctx
}

fn _save(str dir,dict c) bool {
   def str file=c.get("file")
   def str dest=path.join(dir,file)
   if file_exists(dest) { return fs.is_file(dest) }
   def dict s=_recipe(file)
   if s.len==0 { return false }
   def dict d=builder.json_doc(s)
   if path.extname(file)==".gltf" { return _write_new(dest,json.json_encode(d)) }
   def dict sc=_scene(d)
   sc["name"]=path.splitext(file)[0]
   def dict asset=d.get("asset")
   asset["extras"]={"expected":c.get("expected")}
   builder.write_glb(s,dest)
}

fn ensure(str dir) bool {
   "Create only missing probe files and the relative-URI binary dependency. Existing user files are preserved."
   if !_mkdirs(dir) { return false }
   def str tile=path.join(dir,_tile_file)
   if !file_exists(tile) && !_write_new(tile,builder.pack_f32(_triangle())) { return false }
   if !fs.is_file(tile) { return false }
   def list cases=manifest()
   for c in cases { if !_save(dir,c) { return false } }
   _write_new(path.join(dir,"cases.json"),json.json_encode(cases)+"\n")
}

fn build(str dir) bool {
   "Materialize all 31 independent cases; like ensure, leave existing files intact."
   ensure(dir)
}
