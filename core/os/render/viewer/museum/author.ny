;; Turn the editable Museum description into a self-contained glTF scene.
;; Only the eight canonical model sources are read; generated geometry shares
;; one accessor set per primitive and one mesh per material/primitive pair.
module core.os.render.viewer.museum.author(create,encode,write,model_root,available)
use core
use core.math (max,min,abs,sin,cos)
use core.os.path as path
use core.os.fs as fs
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.compose as compose
use core.math.parse.3d.gltf.primitives as primitives
use core.os.render.viewer.museum.design as design

fn model_root() str {
   def str first=path.resolve_repo_asset("etc/assets/models/Avocado.glb")
   first.len>0 ? path.dirname(first) : ""
}

fn available(str root="") bool {
   def str dir=root.len>0 ? root : model_root()
   if dir=="" { return false }
   def list names=design.model_names()
   for name in names {
      if !fs.is_file(design.model_path(dir,to_str(name))) { return false }
   }
   true
}

fn _error(str message) dict { {"ok":false,"error":message} }

fn _primitive(dict ctx,str kind) dict {
   def dict geo=primitives.geometry(kind)
   if geo.len==0 { return {} }
   def list pos=geo.get("positions",[])
   def list norm=geo.get("normals",[])
   def list ix=geo.get("indices",[])
   def int pa=gb.add_accessor(ctx,gb.pack_f32(pos),5126,"VEC3",pos.len/3,
      {"min":geo["min"],"max":geo["max"]},{"target":34962})
   def int na=gb.add_accessor(ctx,gb.pack_f32(norm),5126,"VEC3",norm.len/3,{},{"target":34962})
   def int ia=gb.add_accessor(ctx,gb.pack_uint(ix,2),5123,"SCALAR",ix.len,{},{"target":34963})
   if pa<0 || na<0 || ia<0 { return {} }
   {"attributes":{"POSITION":pa,"NORMAL":na},"indices":ia}
}

fn _root(dict doc,int id) {
   def list scenes=doc.get("scenes",[])
   def dict scene=scenes[0]
   def list roots=scene.get("nodes",[])
   _=dict_set(scene,"nodes",roots.append(id))
}

fn _architecture(dict ctx,dict recipe) bool {
   def dict doc=gb.json_doc(ctx)
   def dict material_ids={}
   def dict materials=recipe.get("materials",{})
   def list keys=materials.keys()
   for key in keys {
      def dict material=materials.get(key,{})
      def dict extensions=material.get("extensions",{})
      def list ext_names=extensions.keys()
      for ext in ext_names { _=gb.extension(doc,to_str(ext)) }
      _=dict_set(material_ids,key,gb.push(doc,"materials",material))
   }
   def dict shapes={}
   def dict variants={}
   def list objects=recipe.get("objects",[])
   for obj in objects {
      def str kind=to_str(obj.get("primitive",""))
      def str finish=to_str(obj.get("material",""))
      if !material_ids.contains(finish) { return false }
      def str key=kind+"/"+finish
      mut int mesh_id=int(variants.get(key,-1))
      if mesh_id<0 {
         if !shapes.contains(kind) {
            def dict shape=_primitive(ctx,kind)
            if shape.len==0 { return false }
            _=dict_set(shapes,kind,shape)
         }
         def dict base=shapes.get(kind,{})
         def dict prim=dict_clone(base)
         _=dict_set(prim,"material",int(material_ids.get(finish,-1)))
         mesh_id=gb.push(doc,"meshes",{"name":key,"primitives":[prim]})
         _=dict_set(variants,key,mesh_id)
      }
      def dict node={"name":obj["name"],"mesh":mesh_id,
         "translation":obj["translation"],"scale":obj["scale"]}
      def dict extras=obj.get("extras",{})
      if extras.len>0 {
         ;; Static geometry uses the engine's actual physics metadata.
         if extras.get("physics","")=="static" {
            _=dict_set(node,"extras",{"physics":{"mode":0,"shape":extras.get("shape","box")}})
         } else { _=dict_set(node,"extras",extras) }
      }
      _root(doc,gb.push(doc,"nodes",node))
   }
   true
}

fn _lighting(dict doc,list lights) {
   mut list definitions=[]
   for light in lights {
      def dict definition={"name":light["name"],"type":light["type"],
         "color":light["color"],"intensity":light["intensity"]}
      if light.contains("range") { _=dict_set(definition,"range",light["range"]) }
      def dict node={"name":light["name"],"extensions":{"KHR_lights_punctual":{"light":definitions.len}}}
      if light.contains("translation") { _=dict_set(node,"translation",light["translation"]) }
      if light.contains("rotation") { _=dict_set(node,"rotation",light["rotation"]) }
      definitions=definitions.append(definition)
      _root(doc,gb.push(doc,"nodes",node))
   }
   if definitions.len>0 {
      _=gb.extension(doc,"KHR_lights_punctual")
      _=dict_set(doc,"extensions",{"KHR_lights_punctual":{"lights":definitions}})
   }
}

fn _exhibit(dict model,str root,dict exhibit) dict {
   def str name=to_str(exhibit.get("name",""))
   def str source=design.model_path(root,name)
   if source=="" { return _error("Disallowed Museum model: "+name) }
   def dict imported=compose.open_model(source)
   if !bool(imported.get("ok",false)) { return imported }
   def dict bounds=compose.bounds(imported)
   if !bool(bounds.get("ok",false)) { return _error(name+": "+to_str(bounds.get("error","invalid bounds"))) }
   def list low=bounds["min"]
   def list size=bounds["size"]
   def list center=bounds["center"]
   def f64 extent=max(float(size[0]),max(float(size[1]),float(size[2])))
   if !(extent>0.000001) { return _error(name+": empty geometry") }
   def f64 scale=float(exhibit["size"])/extent
   def f64 yaw=float(exhibit["yaw"])
   def f64 c=cos(yaw)
   def f64 s=sin(yaw)
   def list p=exhibit["position"]
   ;; Rotate the source center about Y, uniformly scale and ground-align.
   ;; Source hierarchy TRS and embedded material/texture bytes stay intact.
   def f64 x=float(p[0])-scale*(c*float(center[0])+s*float(center[2]))
   def f64 y=float(p[1])-scale*float(low[1])
   def f64 z=float(p[2])-scale*(-s*float(center[0])+c*float(center[2]))
   compose.append_model(model,imported,{"scene":0,"name":name+" / Exhibit",
      "prefix":name+" / ","exclude_cameras":true,
      "translation":[x,y,z],"scale":[scale,scale,scale],
      "rotation":[0.0,sin(yaw*0.5),0.0,cos(yaw*0.5)]})
}

fn create(str root="",dict options={}) dict {
   "Generate an editable {doc,bin,ok} model, without writing any files."
   def str dir=root.len>0 ? root : model_root()
   if !available(dir) { return _error("Missing one or more of the eight Museum GLBs: "+dir) }
   def dict recipe=design.create(options)
   def dict ctx=gb.document("Nytrix native Museum")
   def dict doc=gb.json_doc(ctx)
   _=dict_set(doc,"scenes",[{"name":"Museum","nodes":[],
      "extras":{"defaultCamera":"Museum Overlook","metersPerUnit":1}}])
   if !_architecture(ctx,recipe) { return _error("Unable to author Museum architecture") }
   _lighting(doc,recipe.get("lights",[]))
   def dict model=gb.model(ctx)
   _=dict_set(model,"ok",true)
   def list exhibits=recipe.get("exhibits",[])
   for exhibit in exhibits {
      def dict appended=_exhibit(model,dir,exhibit)
      if !bool(appended.get("ok",false)) {
         return _error(to_str(exhibit["name"])+": "+to_str(appended.get("error","composition failed")))
      }
      if appended.get("roots",[]).len!=1 { return _error("Missing exhibit root: "+to_str(exhibit["name"])) }
   }
   def list cameras=recipe.get("cameras",[])
   for cam in cameras {
      if !compose.add_camera(model,0,to_str(cam["name"]),cam["eye"],cam["target"],float(cam["fov"])) {
         return _error("Unable to author camera "+to_str(cam["name"]))
      }
   }
   model
}

fn encode(str root="",dict options={}) bytes {
   def dict model=create(root,options)
   if !bool(model.get("ok",false)) { return bytes(0) }
   compose.encode_model(model)
}

fn write(str output,str root="",dict options={}) bool {
   def dict model=create(root,options)
   bool(model.get("ok",false)) && compose.write_model(model,output)
}
