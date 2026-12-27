;; Turn the editable Museum description into a self-contained glTF scene.
;; Exhibit sources and the shared player are read; generated geometry shares
;; one accessor set per primitive and one mesh per material/primitive pair.
module core.os.render.viewer.museum.author(create,encode,write,model_root,available)
use core
use core.str as str
use core.math (max,min,abs,sin,cos)
use core.os.path as path
use core.os.fs as fs
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.compose as compose
use core.math.parse.3d.gltf.primitives as primitives
use core.os.render.viewer.museum.design as design
use core.os.render.viewer.museum.labs as labs
use core.os.render.viewer.museum.kinetics as kinetics
use core.os.render.viewer.museum.studies as studies
use core.os.render.viewer.museum.prototype as prototype
use core.os.render.viewer.player.rig as rig

fn model_root() str {
   def str first=path.resolve_repo_asset("etc/assets/models/Player.glb")
   first.len>0 ? path.dirname(first) : ""
}

fn available(str root="") bool {
   def str dir=root.len>0 ? root : model_root()
   if dir=="" || !fs.is_file(path.join(dir,"Player.glb")) { return false }
   def list names=design.model_names()
   for name in names {
      if !fs.is_file(design.model_path(dir,to_str(name))) { return false }
   }
   true
}

fn _error(str message) dict { {"ok":false,"error":message} }

fn _root(dict doc,int id) {
   def list scenes=doc.get("scenes",[])
   def dict scene=scenes[0]
   def list roots=scene.get("nodes",[])
   _=dict_set(scene,"nodes",roots.append(id))
}

fn _architecture(dict ctx,dict recipe) str {
   def dict doc=gb.json_doc(ctx)
   if !recipe.get("prepared",false) { prototype.prepare(recipe) }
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
   def dict geometry=recipe.get("geometry",{})
   def dict shapes={}
   def dict variants={}
   def list objects=recipe.get("objects",[])
   def named={}
   def parents=recipe.get("parents",{})
   for obj in objects {
      for dim in obj["scale"] {
         if !(float(dim)>0.0 && float(dim)<1000.0) { return "Invalid dimensions for "+obj["name"] }
      }
      def str kind=to_str(obj.get("primitive",""))
      def str finish=to_str(obj.get("material",""))
      if !material_ids.contains(finish) { return "Missing finish "+finish }
      def str key=kind+"/"+finish
      mut int mesh_id=int(variants.get(key,-1))
      if kind!="group" && mesh_id<0 {
         if !shapes.contains(kind) {
            def dict geo=geometry.contains(kind) ? geometry[kind] : primitives.geometry(kind)
            def dict shape=gb.primitive(ctx,geo)
            if shape.len==0 { return "Invalid geometry "+kind }
            _=dict_set(shapes,kind,shape)
         }
         def dict base=shapes.get(kind,{})
         def dict prim=dict_clone(base)
         _=dict_set(prim,"material",int(material_ids.get(finish,-1)))
         mesh_id=gb.push(doc,"meshes",{"name":key,"primitives":[prim]})
         _=dict_set(variants,key,mesh_id)
      }
      def dict node={"name":obj["name"],
         "translation":obj["translation"],"scale":obj["scale"]}
      if mesh_id>=0 { node["mesh"]=mesh_id }
      if obj.contains("rotation") { node["rotation"]=obj["rotation"] }
      def dict extras=obj.get("extras",{})
      if extras.len>0 {
         ;; Static geometry uses the engine's actual physics metadata.
         if extras.get("physics","")=="static" {
            _=dict_set(node,"extras",{"physics":{"mode":0,"shape":extras.get("shape","box")}})
         } else { _=dict_set(node,"extras",extras) }
      }
      def int id=gb.push(doc,"nodes",node)
      def str name=obj["name"]
      named[name]=id
      if parents.contains(name) {
         def parent=parents[name]
         if !named.contains(parent) { return "Missing parent "+parent }
         _=gb.push(doc["nodes"][named[parent]],"children",id)
      } else { _root(doc,id) }
   }
   if !prototype.bind(ctx,material_ids) { return "Could not read the prototype grids" }
   if recipe.get("bare",false) || recipe.get("terrain",false) { return "" }
   if !labs.finish(ctx,material_ids,recipe,named) { return "Failed to encode gallery studies" }
   studies.finish(ctx,material_ids)
   if !labs.bury(ctx,material_ids) { return "Failed to finish the buried halls" }
   ""
}

fn _lighting(dict doc,list lights) {
   mut list definitions=[]
   for light in lights {
      def dict definition={"name":light["name"],"type":light["type"],
         "color":light["color"],"intensity":light["intensity"]}
      if light.contains("spot") { definition["spot"]=light["spot"] }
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

fn _exhibit(str root,dict exhibit) dict {
   def str name=to_str(exhibit.get("name",""))
   def str source=design.model_path(root,name)
   if source=="" { return _error("Disallowed Museum model: "+name) }
   def dict imported=compose.open_model(source)
   if !bool(imported.get("ok",false)) { return imported }
   def dict bounds=compose.bounds(imported,-1,true)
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
   {"ok":true,"model":imported,"options":{"scene":0,"name":name+" / Exhibit",
         "prefix":name+" / ","exclude_cameras":true,
         "translation":[x,y,z],"scale":[scale,scale,scale],
         "rotation":[0.0,sin(yaw*0.5),0.0,cos(yaw*0.5)]}}
}

fn create(str root="",dict options={}) dict {
   "Generate an editable {doc,bin,ok} model, without writing any files. options.recipe takes a game's own recipe (design.ny's shape, with bare set: no gallery finishes) in place of the Museum's."
   def str dir=root.len>0 ? root : model_root()
   def bool own=is_dict(options.get("recipe",0))
   if !own && options.get("lab",false) && !available(dir) { return _error("Missing one or more of the Museum GLBs: "+dir) }
   def dict recipe=own ? options["recipe"] : design.create(options)
   def dict ctx=gb.document("Nytrix native Museum")
   def dict doc=gb.json_doc(ctx)
   _=dict_set(doc,"scenes",[{"name":"Museum","nodes":[],
            "extras":{"defaultCamera":recipe["cameras"][0]["name"],"metersPerUnit":1}}])
   def str error=_architecture(ctx,recipe)
   if error!="" { return _error(error) }
   _lighting(doc,recipe.get("lights",[]))
   def dict model=gb.model(ctx)
   _=dict_set(model,"ok",true)
   def list exhibits=recipe.get("exhibits",[])
   mut list imports=[]
   for exhibit in exhibits {
      def item=_exhibit(dir,exhibit)
      if !item.get("ok",false) { return item }
      imports=imports.append(item)
   }
   ;; A skin remains a scene root. Translate the armature only, keeping
   ;; inverse bind matrices and all local joint animation channels intact.
   for station in recipe["rigs"] {
      def str variant=station["variant"]
      def rig_ctx=rig.create(variant,dir)
      if rig_ctx.len==0 { return _error("Unable to load player rig from "+dir) }
      def body=gb.model(rig_ctx)
      def doc=body["doc"]
      def armature=doc["scenes"][0]["nodes"][0]
      doc["nodes"][armature]["translation"]=station["position"]
      ;; The motion study and the walker share a skeleton. Only the
      ;; walker owns the controls and the playable motion clips.
      def bool exhibit=station.get("exhibit",false)
      if exhibit {
         doc["nodes"][armature]["extras"]["playerRig"]=false
         ;; The exhibit stays selectable in the editor. Do not upload
         ;; its unchanged skin or bake a bind pose collider on each walk.
         for node in doc["nodes"] {
            if node.get("extras",{}).get("playerSkin",false) {
               node["extras"]["playerSkin"]=false
               node["extras"]["collide"]=false
            }
         }
      }
      def str prefix=exhibit ? "Study" : variant
      for clip in doc["animations"] { clip["name"]=prefix+" / "+clip["name"] }
      imports=imports.append({"model":body,"options":{"scene":0,"exclude_cameras":true}})
   }
   def bool gallery=!recipe.get("bare",false) && !recipe.get("terrain",false)
   if gallery {
      doc["scenes"][0]["extras"]["motionSkin"]=0
      for item in recipe["objects"] {
         if item["name"]=="Elastic / Socket" {
            def pos=item["translation"]
            def model=kinetics.column([pos[0],float(pos[1])+0.07,pos[2]])
            imports=imports.append({"model":model,"options":{"scene":0}})
         }
      }
      imports=studies.details(imports,float(recipe.get("depth",0.0)))
   }
   def int own_materials=model["doc"]["materials"].len
   def bool buried=recipe.get("buried",false)
   ;; Reuse the occlusion map labs.bury already wrote: the buffer is sealed
   ;; by now, so encoding another image here breaks the BIN length.
   mut int dim=-1
   if buried {
      for m in model["doc"]["materials"] {
         def occ=m.get("occlusionTexture",nil)
         if is_dict(occ) && str.endswith(to_str(m.get("name",""))," / under") { dim=int(occ["index"]) break }
      }
   }
   def batch=compose.append_batch(model,imports)
   if !batch.get("ok",false) { return batch }
   ;; Imported exhibits, rigs and details stand in the buried halls too: no
   ;; skylight for them either, unless they bring their own occlusion map.
   if dim>=0 {
      def list mats=model["doc"]["materials"]
      for i in range(own_materials,mats.len) {
         def dict m=mats[i]
         if !m.contains("occlusionTexture") { m["occlusionTexture"]={"index":dim,"strength":0.9} }
      }
   }
   for i in range(exhibits.len) {
      if batch["results"][i].get("roots",[]).len!=1 { return _error("Missing exhibit root") }
   }
   if gallery {
      ;; Resolve by name so camera reordering never breaks clip navigation.
      def views={"Kinetics / Eight second tide":"Skin and morph study",
         "Kinetics / Pendulum wave":"Pendulum Wave / Length & Period",
         "Orrery / Nested transforms":"Orrery","Dynamics / Slide, rebound and cascade":"Cascade",
         "Morph trace / Dense and sparse":"Morph storage","UV / Independent texture transforms":"Independent UVs",
         "Motion / Pointer radiance and fill":"Pointer / UV & Material Factors",
         "Motion / Three-bone armature":"Skin and morph study","Detail / morph-targets-12":"Morph / Twelve targets",
         "Detail / morph-multiple-primitives":"Morph / Two primitives","Detail / nested-skin-instances":"Skin / Nested instances",
         "Detail / pointer-color-and-visibility":"Pointer / Visibility"}
      for clip in model["doc"]["animations"] {
         def name=clip["name"]
         if views.contains(name) { clip["extras"]={"camera":views[name]} }
         elif str.startswith(name,"Study / ") { clip["extras"]["camera"]="Motion Lab" }
         elif str.startswith(name,"motion / ") { clip["extras"]["camera"]="Lab Entry" }
      }
   }
   def list cameras=recipe.get("cameras",[])
   for cam in cameras {
      def int index=model["doc"]["nodes"].len
      if !compose.add_camera(model,0,to_str(cam["name"]),cam["eye"],cam["target"],float(cam["fov"]),cam["name"]=="Museum Overlook" ? 1.13 : 1.50) {
         return _error("Unable to author camera "+to_str(cam["name"]))
      }
      def int lens=model["doc"]["nodes"][index]["camera"]
      def dict camera=model["doc"]["cameras"][lens]
      if cam.contains("ortho") {
         def f64 height=float(cam["ortho"])
         model["doc"]["cameras"][lens]={"name":cam["name"],"type":"orthographic",
            "orthographic":{"xmag":1.5*height,"ymag":height,"znear":0.01,"zfar":100.0}}
      } elif cam.get("infinite",false) {
         camera["perspective"]=camera["perspective"].delete("zfar")
      }
      if cam.contains("expected") { model["doc"]["nodes"][index]["extras"]["expected"]=cam["expected"] }
      if cam.contains("pavilion") { model["doc"]["nodes"][index]["extras"]["pavilion"]=cam["pavilion"] }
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
