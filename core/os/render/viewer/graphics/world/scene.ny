;; Select a bounded reflection/irradiance snapshot from the current Engine
;; scene, never the entire glTF document. The cache owns the BVH; all source
;; buffers in this short-lived selection remain owned by the scene.
module core.os.render.viewer.graphics.world.scene(classify,select)
use core
use core.str as str
use core.math (max)
use core.math.parse.3d.gltf as gltf

fn _descendants(list nodes,list roots) dict {
   mut dict result={}
   mut list queue=[]
   for root in roots { queue=queue.append(root) }
   mut int at=0
   while at<queue.len {
      def int n=int(queue[at])
      at+=1
      def str key=to_str(n)
      if n<0 || n>=nodes.len || result.contains(key) { continue }
      result[key]=true
      for child in nodes[n].get("children",[]) { queue=queue.append(int(child)) }
   }
   result
}

fn classify(dict scene) dict {
   def data=scene.get("gltf_data",{})
   def doc=data.get("gltf",{})
   def list nodes=doc.get("nodes",[]),meshes=doc.get("meshes",[]),scenes=doc.get("scenes",[])
   def int selected=int(data.get("scene_index",doc.get("scene",0)))
   def bool scoped=scenes.len>0
   def list roots=selected>=0 && selected<scenes.len ? scenes[selected].get("nodes",[]) : []
   def dict active=_descendants(nodes,roots)
   mut list animated=[]
   mut dict materials={}
   for animation in doc.get("animations",[]) {
      for channel in animation.get("channels",[]) {
         def target=channel.get("target",{})
         def int n=int(target.get("node",-1))
         if n>=0 { animated=animated.append(n) }
         def pointer=target.get("extensions",{}).get("KHR_animation_pointer",{}).get("pointer","")
         if is_str(pointer) && pointer.len>0 {
            def segments=str.split(pointer,"/")
            if segments.len>=3 {
               def int index=int(str.atoi(segments[2]))
               if segments[1]=="nodes" { animated=animated.append(index) }
               elif segments[1]=="materials" { materials[to_str(index)]=true }
            }
         }
      }
   }
   for i in range(nodes.len) {
      def node=nodes[i]
      if node.contains("skin") || node.contains("weights") { animated=animated.append(i) continue }
      def int mesh=int(node.get("mesh",-1))
      if mesh<0 || mesh>=meshes.len { continue }
      def m=meshes[mesh]
      if m.contains("weights") { animated=animated.append(i) continue }
      for prim in m.get("primitives",[]) {
         if prim.get("targets",[]).len>0 { animated=animated.append(i) break }
      }
   }
   {"active":active,"scoped":scoped,"scene_index":selected,
      "dynamic":_descendants(nodes,animated),"dynamic_materials":materials}
}

fn _raw_source(dict scene) list {
   def collision=scene.get("collision_parts",[])
   if is_list(collision) && collision.len>0 { return collision }
   def physics=scene.get("physics_source",[])
   if is_list(physics) && physics.len>0 { return physics }
   ;; Non-Engine callers may provide only a parsed, selected glTF. Retain the
   ;; packed parts with that caller's scene so repeated checks borrow them.
   def group=gltf.gltf_to_mesh_group_indexed(scene.get("gltf_data",{}),0,0)
   if !is_dict(group) { return [] }
   def parts=group.get("parts",[])
   scene["physics_source"]=parts
   parts
}

fn _model(dict part,dict scene,bool fitted) list {
   def m=part.get("model",[])
   if !is_list(m) || m.len<16 { return [1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0,0.0,0.0,0.0,0.0,1.0] }
   def int k=m.len==18 && !is_str(m.get(16)) ? 2 : 0
   if !fitted {
      return [float(m[k]),float(m[k+1]),float(m[k+2]),float(m[k+3]),
         float(m[k+4]),float(m[k+5]),float(m[k+6]),float(m[k+7]),
         float(m[k+8]),float(m[k+9]),float(m[k+10]),float(m[k+11]),
         float(m[k+12]),float(m[k+13]),float(m[k+14]),float(m[k+15])]
   }
   ;; Render-part models can include the load-time fit. The distance
   ;; renderer's worldToVoxel matrix already removes that fit.
   def f64 s=1.0/max(1e-12,float(scene.get("fit_scale",1.0)))
   def f64 x=float(scene.get("fit_tx",0.0)),y=float(scene.get("fit_ty",0.0)),z=float(scene.get("fit_tz",0.0))
   [float(m[k])*s,float(m[k+1])*s,float(m[k+2])*s,float(m[k+3]),
      float(m[k+4])*s,float(m[k+5])*s,float(m[k+6])*s,float(m[k+7]),
      float(m[k+8])*s,float(m[k+9])*s,float(m[k+10])*s,float(m[k+11]),
      (float(m[k+12])-x)*s,(float(m[k+13])-y)*s,(float(m[k+14])-z)*s,float(m[k+15])]
}

fn _faces(dict part) int {
   if int(part.get("primitive_mode",4))!=4 || part.get("is_lines",false) || part.get("is_points",false) { return 0 }
   int(int(part.get("iptr",0) ? part.get("icnt",0) : part.get("vcnt",0))/3)
}

fn select(dict scene,dict classes,bool capture=true,int limit=100000) dict {
   ;; A cached authored-source field cannot represent independent editor
   ;; visibility without rebuilding its whole spatial representation.
   ;; Fail closed so callers retain ordinary visibility-aware raster draws.
   if int(scene.get("editor_hidden_count",0))>0 {
      return {"error":"Restore hidden parts to build the whole-scene spatial field.","parts":[]}
   }
   def list display=scene.get("parts",[])
   mut bool live=display.len>0
   for p in display {
      if !is_dict(p) { continue }
      if p.get("visible",true) && !p.get("is_lines",false) && !p.get("is_points",false) && !p.get("vptr",0) {
         live=false break
      }
   }
   ;; A GPU-only static group has retained raw collision parts. If it has
   ;; since become posed, visibility-edited or simulated, there is no safe
   ;; one-to-one CPU mapping: use SSR rather than stale bind-pose geometry.
   if !live && (int(scene.get("geometry_revision",0))>0 || scene.contains("physics_edits") || scene.get("physics",false)) {
      return {"error":"No current CPU geometry for the edited scene.","parts":[]}
   }
   def list source=live ? display : _raw_source(scene)
   def bool fitted=live && bool(scene.get("parts_model_baked",false))
   def doc=scene.get("gltf_data",{}).get("gltf",{})
   def list mats=doc.get("materials",[])
   def list records=scene.get("mat_records",[])
   def active=classes.get("active",{})
   def dynamic=classes.get("dynamic",{})
   def animated_materials=classes.get("dynamic_materials",{})
   mut list parts=[]
   mut list signature=[]
   mut int included=0,total=0,dynamic_faces=0,material_faces=0,hidden_faces=0,unmatched_faces=0,outside_faces=0
   mut bool mixed=false
   for p in source {
      if !is_dict(p) { continue }
      def int n=_faces(p)
      if n<=0 { continue }
      def int node=int(p.get("node_idx",-1)),material=int(p.get("mat_idx",p.get("material_idx",-1)))
      if classes.get("scoped",false) && !active.contains(to_str(node)) {
         outside_faces+=n
         continue
      }
      total+=n
      def bool posed=dynamic.contains(to_str(node)) || animated_materials.contains(to_str(material)) ||
      int(p.get("skin_idx",-1))>=0 || p.get("morphable",false) ||
      p.get("dynamic_vertices",false) || p.get("is_skinned",false)
      def m=material>=0 && material<mats.len ? mats[material] : {}
      def rec=!live && material>=0 && material<records.len ? records[material] : p
      def int alpha=int(rec.get("alpha_u32",p.get("alpha_u32",0)))
      def int bsdf=int(rec.get("bsdf0_u32",p.get("bsdf0_u32",0)))
      ;; The voxel cache stores diffuse radiance from opaque surfaces, not
      ;; alpha cutouts, transmission, texture samples, or environmental
      ;; backdrop geometry. Those retain the raster/SSR path.
      def bool unsupported=(alpha&3)!=0 || ((bsdf>>16)&255)!=0 || p.get("is_backdrop",false) ||
      p.get("unlit",false) || m.get("alphaMode","OPAQUE")!="OPAQUE" ||
      m.get("pbrMetallicRoughness",{}).contains("baseColorTexture") || m.contains("emissiveTexture")
      ;; Mixed is stable across dynamic visibility animation: a currently
      ;; hidden unsupported surface may become visible on the next pose.
      if posed || unsupported || !p.get("vptr",0) { mixed=true }
      if !p.get("visible",true) { hidden_faces+=n continue }
      if posed { dynamic_faces+=n continue }
      if unsupported { material_faces+=n continue }
      if !p.get("vptr",0) { unmatched_faces+=n continue }
      included+=n
      if included>limit {
         return {"error":"Selected opaque static subset exceeds 100,000 triangles.","parts":[],
            "triangles":included,"active_triangles":total}
      }
      def list model=_model(p,scene,fitted)
      def int color=int(rec.get("base_color_u32",p.get("base_color_u32",0xffffff)))
      ;; Capture values, not mutable model aliases. Geometry edits use the
      ;; Engine's explicit invalidate hook; rigid pose changes are detected
      ;; by the copied transform and visibility here.
      signature=signature.append([node,material,int(p.get("vptr",0)),int(p.get("iptr",0)),n,
            int(p.get("vcnt",0)),color,alpha,bsdf,int(rec.get("material_u32",0)),
            int(rec.get("emissive_u32",0)),model])
      if capture {
         parts=parts.append({"vptr":p.get("vptr"),"vcnt":p.get("vcnt",0),"iptr":p.get("iptr",0),
               "icnt":p.get("icnt",0),"index_type_u32":p.get("index_type_u32",false),
               "primitive_mode":4,"visible":true,"node_idx":node,"base_color_u32":color,"model":model})
      }
   }
   {"parts":parts,"signature":signature,"triangles":included,"active_triangles":total,
      "dynamic_triangles":dynamic_faces,"material_triangles":material_faces,"hidden_triangles":hidden_faces,
      "unmatched_triangles":unmatched_faces,"outside_triangles":outside_faces,"mixed":mixed,
      "scene_index":classes.get("scene_index",0),"live":live}
}
