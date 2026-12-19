;; Reference walking shared by append and compaction. Only known extensions
;; are accepted; never silently preserve an unrecognized index namespace.
module core.math.parse.3d.gltf.compose_refs(tables, sizes, check_extensions, rewrite, context, copy_doc, present)
use core
use core.str as str

fn tables() list {
   ["scenes","nodes","meshes","materials","accessors","bufferViews","images","textures","samplers","skins","cameras","animations","lights","variants"]
}

;; The native dictionary contains intrinsic uses a raw boolean ABI; explicit
;; lookup also handles dynamically selected string keys consistently.
fn present(dict owner,any key) bool {
   !is_nil(dict_get(owner,key,nil))
}

fn copy_doc(any value) any {
   if is_dict(value) {
      mut out={}
      for key in dict_keys(value) { _=dict_set(out,key,copy_doc(dict_get(value,key,0))) }
      return out
   }
   if is_list(value) {
      mut out=[]
      for i in range(len(value)) { out=out.append(copy_doc(value.get(i))) }
      return out
   }
   value
}

fn _supported(str name) bool {
   ["KHR_lights_punctual","KHR_materials_variants","KHR_animation_pointer",
      "EXT_mesh_gpu_instancing","KHR_texture_transform","KHR_mesh_quantization",
      "KHR_node_visibility","KHR_materials_unlit","KHR_materials_pbrSpecularGlossiness",
      "KHR_materials_clearcoat","KHR_materials_transmission","KHR_materials_volume",
      "KHR_materials_ior","KHR_materials_specular","KHR_materials_sheen",
      "KHR_materials_iridescence","KHR_materials_anisotropy","KHR_materials_dispersion",
      "KHR_materials_emissive_strength","KHR_materials_diffuse_transmission",
      "KHR_materials_scatter","KHR_materials_volume_scatter",
      "KHR_materials_specular_glossiness","KHR_texture_basisu","EXT_texture_webp",
      "MSFT_texture_dds"].contains(name)
}

fn check_extensions(any value) str {
   if is_list(value) {
      for item in value {
         def error=check_extensions(item)
         if error.len>0 { return error }
      }
   } else if is_dict(value) {
      for key in dict_keys(value) {
         if key=="extras" { continue }
         def item=dict_get(value,key,0)
         if key=="extensions" {
            if !is_dict(item) { return "Invalid extensions object" }
            for name in dict_keys(item) {
               if !_supported(name) { return "Unsupported glTF extension: "+name }
            }
         }
         if key=="extensionsUsed" || key=="extensionsRequired" {
            if !is_list(item) { return "Invalid extension declaration" }
            for name in item {
               if !is_str(name) || !_supported(name) { return "Unsupported glTF extension: "+to_str(name) }
            }
         }
         def error=check_extensions(item)
         if error.len>0 { return error }
      }
   }
   ""
}

fn sizes(dict doc) dict {
   mut out={}
   def ext=doc.get("extensions",{})
   for table in tables() {
      if table=="lights" {
         _=dict_set(out,table,ext.get("KHR_lights_punctual",{}).get("lights",[]).len)
      } else if table=="variants" {
         _=dict_set(out,table,ext.get("KHR_materials_variants",{}).get("variants",[]).len)
      } else {
         _=dict_set(out,table,doc.get(table,[]).len)
      }
   }
   out
}

fn context(dict lengths, dict offsets={}, dict mappings={}, str collect="") dict {
   {"lengths":lengths,"offsets":offsets,"mappings":mappings,"collect":collect,"seen":{},"error":""}
}

fn _fail(dict ctx,str error) {
   if ctx.get("error","")=="" { _=dict_set(ctx,"error",error) }
}

fn _index(dict ctx, str table, any value) any {
   if !is_int(value) || value<0 || value>=ctx.get("lengths",{}).get(table,0) {
      _fail(ctx,"Invalid "+table+" reference: "+to_str(value))
      return value
   }
   def int idx=int(value)
   if ctx.get("collect","")==table {
      def dict seen=ctx.get("seen",{})
      _=dict_set(seen,to_str(idx),true)
   }
   def dict maps=ctx.get("mappings",{})
   if present(maps,table) {
      def dict remap=maps.get(table,{})
      if !present(remap,to_str(idx)) {
         _fail(ctx,"Missing "+table+" mapping: "+to_str(idx))
         return idx
      }
      return remap.get(to_str(idx))
   }
   idx+ctx.get("offsets",{}).get(table,0)
}

fn _field(dict ctx,dict owner,str field,str table) {
   if present(owner,field) { _=dict_set(owner,field,_index(ctx,table,dict_get(owner,field,0))) }
}

fn _array(dict ctx,dict owner,str field,str table) {
   if !present(owner,field) { return }
   def old=dict_get(owner,field,0)
   if !is_list(old) {
      _fail(ctx,"Invalid "+field+" array")
      return
   }
   mut out=[]
   for i in range(len(old)) { out=out.append(_index(ctx,table,old.get(i))) }
   _=dict_set(owner,field,out)
}

fn _attrs(dict ctx,dict attrs) {
   for key in dict_keys(attrs) { _=dict_set(attrs,key,_index(ctx,"accessors",dict_get(attrs,key,0))) }
}

fn _textures(dict ctx,any obj) {
   if !is_dict(obj) { return }
   for key in dict_keys(obj) {
      if key=="extras" { continue }
      def value=dict_get(obj,key,0)
      if is_dict(value) {
         if str.endswith(key,"Texture") && present(value,"index") {
            _field(ctx,value,"index","textures")
         }
         _textures(ctx,value)
      }
   }
}

fn _decimal(str value) int {
   if value.len==0 || value.len>10 { return -1 }
   if value.len>1 && load8(value,0)==48 { return -1 }
   mut int result=0
   for i in range(value.len) {
      def c=load8(value,i)
      if c<48 || c>57 { return -1 }
      result=result*10+c-48
   }
   result
}

fn _pointer(dict ctx,dict ptr) {
   def value=ptr.get("pointer","")
   if !is_str(value) {
      _fail(ctx,"Invalid animation pointer")
      return
   }
   mut parts=str.split(value,"/")
   if parts.len<4 || parts[0]!="" {
      _fail(ctx,"Unsupported animation pointer: "+value)
      return
   }
   mut table=parts[1]
   mut slot=2
   if table=="extensions" {
      if parts.len>=6 && parts[2]=="KHR_lights_punctual" && parts[3]=="lights" {
         table="lights"
         slot=4
      } else {
         _fail(ctx,"Unsupported animation pointer: "+value)
         return
      }
   } else if !["nodes","materials","cameras","meshes","textures","samplers","accessors","bufferViews","images","skins","animations","scenes"].contains(table) {
      _fail(ctx,"Unsupported animation pointer: "+value)
      return
   }
   def int old_index=_decimal(parts.get(slot))
   if old_index<0 {
      _fail(ctx,"Invalid animation pointer index: "+value)
      return
   }
   def new_index=_index(ctx,table,old_index)
   mut list rebased=[]
   for i in range(parts.len) {
      if i==slot { rebased=rebased.append(to_str(new_index)) }
      else { rebased=rebased.append(parts.get(i)) }
   }
   _=dict_set(ptr,"pointer",str.join(rebased,"/"))
}

fn rewrite(dict doc, dict ctx) str {
   for scene in doc.get("scenes",[]) { _array(ctx,scene,"nodes","nodes") }
   for node in doc.get("nodes",[]) {
      _field(ctx,node,"mesh","meshes")
      _field(ctx,node,"skin","skins")
      _field(ctx,node,"camera","cameras")
      _array(ctx,node,"children","nodes")
      def ext=node.get("extensions",{})
      _field(ctx,ext.get("KHR_lights_punctual",{}),"light","lights")
      def inst=ext.get("EXT_mesh_gpu_instancing",{})
      if present(inst,"attributes") { _attrs(ctx,inst.get("attributes",{})) }
   }
   for mesh in doc.get("meshes",[]) {
      for prim in mesh.get("primitives",[]) {
         _field(ctx,prim,"indices","accessors")
         _field(ctx,prim,"material","materials")
         _attrs(ctx,prim.get("attributes",{}))
         for target in prim.get("targets",[]) { _attrs(ctx,target) }
         for mapping in prim.get("extensions",{}).get("KHR_materials_variants",{}).get("mappings",[]) {
            _field(ctx,mapping,"material","materials")
            _array(ctx,mapping,"variants","variants")
         }
      }
   }
   for material in doc.get("materials",[]) { _textures(ctx,material) }
   for texture in doc.get("textures",[]) {
      _field(ctx,texture,"source","images")
      _field(ctx,texture,"sampler","samplers")
      def ext=texture.get("extensions",{})
      for name in ["KHR_texture_basisu","EXT_texture_webp","MSFT_texture_dds"] {
         _field(ctx,ext.get(name,{}),"source","images")
      }
   }
   for image in doc.get("images",[]) { _field(ctx,image,"bufferView","bufferViews") }
   for accessor in doc.get("accessors",[]) {
      _field(ctx,accessor,"bufferView","bufferViews")
      def sparse=accessor.get("sparse",{})
      _field(ctx,sparse.get("indices",{}),"bufferView","bufferViews")
      _field(ctx,sparse.get("values",{}),"bufferView","bufferViews")
   }
   for skin in doc.get("skins",[]) {
      _field(ctx,skin,"inverseBindMatrices","accessors")
      _field(ctx,skin,"skeleton","nodes")
      _array(ctx,skin,"joints","nodes")
   }
   for clip in doc.get("animations",[]) {
      for sampler in clip.get("samplers",[]) {
         _field(ctx,sampler,"input","accessors")
         _field(ctx,sampler,"output","accessors")
      }
      for channel in clip.get("channels",[]) {
         def target=channel.get("target",{})
         _field(ctx,target,"node","nodes")
         def ext=target.get("extensions",{})
         if present(ext,"KHR_animation_pointer") { _pointer(ctx,ext.get("KHR_animation_pointer",{})) }
      }
   }
   ctx.get("error","")
}
