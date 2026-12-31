;; Inspector edits are transient until explicitly saved. A layout belongs to
;; the source, not to the generated GLB's process-specific memory address.
module core.os.render.viewer.engine.editor.placements(load,save,target,values,apply,apply_group,reset_group,rebuild,restore,path_for,dirty)
use core
use core.os (file_read,file_exists)
use core.math.hash as hashing
use core.math.float (is_nan,is_inf)
use core.math.parse.data.json as json
use core.math.parse.3d.gltf.source as source
use core.os.render.viewer.base.shared.sessionfile as files
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.engine.editor.selection as selection
use core.os.render.viewer.graphics.scene as scene_api

def list fields=["edit_tx","edit_ty","edit_tz","edit_rx","edit_ry","edit_rz","edit_sx","edit_sy","edit_sz"]

fn _copy(dict original) dict {
   def result={}
   for key in dict_keys(original) { result[key]=original[key] }
   result
}

fn path_for(dict scene) str {
   def src=to_str(scene.get("gltf_path",""))
   if src!="" && !source.is_memory(src) && !scene.contains("procedural_spec") { return src+".layout.json" }
   def name=to_str(scene.get("procedural_spec",scene.get("scene_name","")))
   name=="" ? "" : "etc/assets/layouts/"+to_str(hashing.fnv1a(name))+".json"
}

fn target(dict scene,int i) int {
   def parts=scene.get("parts",[])
   if !is_list(parts) || i<0 || i>=parts.len || !is_dict(parts[i]) { return -1 }
   is_dict(parts[i].get("mesh",0)) ? i : -1
}

fn _key(dict scene,int i) str {
   if i<0 { return "root" }
   def p=scene["parts"][i]
   def node=int(p.get("node_idx",-1))
   def data=scene.get("gltf_data",{})
   def doc=is_dict(data) ? data.get("gltf",{}) : {}
   def nodes=is_dict(doc) ? doc.get("nodes",[]) : []
   def name=node>=0 && node<nodes.len ? to_str(nodes[node].get("name","")) : ""
   to_str(i)+"/"+to_str(node)+"/"+to_str(p.get("mat_idx",-1))+"/"+name
}

fn values(dict scene,int i) dict {
   if i<0 { return scene }
   scene.get("placements",{}).get(_key(scene,i),{})
}

fn _record(dict src) dict {
   mut out={}
   for k in range(9) {
      def v=src.get(fields[k],k<6 ? 0.0 : 1.0)
      if (!is_int(v) && !is_float(v)) || is_nan(float(v)) || is_inf(float(v)) ||
      (k>=6 && (float(v)<0.02 || float(v)>50.0)) { return {} }
      out[fields[k]]=float(v)
   }
   out
}

fn _set_root(dict scene,dict rec) {
   for field in fields { scene[field]=rec[field] }
   scene["edit_scale"]=(float(rec["edit_sx"])+float(rec["edit_sy"])+float(rec["edit_sz"]))/3.0
}

fn _bind(dict scene,int i,dict rec) {
   def p=scene["parts"][i]
   p["editor_transform"]=0
   p["__draw_epoch"]= -1
   if rec.len==0 || !scene_api.scene_has_edit_transform(rec) { return }
   def opts=_copy(rec)
   def b=selection.selected_bounds(scene,mat.mat4_identity(),i)
   if b.len==6 {
      opts["edit_pivot_x"]=(float(b[0])+float(b[3]))*0.5
      opts["edit_pivot_y"]=(float(b[1])+float(b[4]))*0.5
      opts["edit_pivot_z"]=(float(b[2])+float(b[5]))*0.5
   }
   p["editor_transform"]=scene_api.scene_edit_transform_matrix_into(opts,mat.mat4_identity(),mat.mat4_identity(),mat.mat4_identity(),mat.mat4_identity(),mat.mat4_identity())
}

fn rebuild(dict scene) {
   def parts=scene.get("parts",[])
   def rows=scene.get("placements",{})
   mut bool moved=false
   for i in range(parts.len) {
      if target(scene,i)<0 { continue }
      def rec=rows.len>0 ? values(scene,i) : {}
      if rec.len>0 || parts[i].get("editor_transform",0) { _bind(scene,i,rec) }
      if parts[i].get("editor_transform",0) { moved=true }
   }
   scene["parts_moved"]=moved
}

fn apply(dict scene,int i,dict src) bool {
   if target(scene,i)!=i { return false }
   def rec=_record(src)
   if rec.len==0 { return false }
   if i<0 { _set_root(scene,rec) }
   else {
      def next=_copy(scene.get("placements",{}))
      next[_key(scene,i)]=rec
      scene["placements"]=next
      _bind(scene,i,rec)
      if scene["parts"][i].get("editor_transform",0) { scene["parts_moved"]=true }
      else { rebuild(scene) }
   }
   true
}

fn _commit_group(dict scene,list ids,list rows) bool {
   ;; Publish only after every member validates. The old map is immutable
   ;; history and must never be changed by later drag samples.
   def next=_copy(scene.get("placements",{}))
   for n in range(ids.len) {
      def int i=int(ids[n])
      if i<0 || target(scene,i)!=i || rows[n].len==0 { return false }
      next[_key(scene,i)]=rows[n]
   }
   scene["placements"]=next
   for n in range(ids.len) { _bind(scene,int(ids[n]),rows[n]) }
   scene["parts_moved"]=true
   for i in ids { if !scene["parts"][i].get("editor_transform",0) { rebuild(scene) break } }
   true
}

fn apply_group(dict scene,int primary,dict src,list ids,any start=0) bool {
   "Move and rotate by the active part's delta. Scale around each object's own pivot."
   if primary<0 || ids.len<2 { return apply(scene,primary,src) }
   if !ids.contains(primary) || target(scene,primary)<0 { return false }
   def before=is_dict(start) ? start : scene.get("placements",{})
   def base=_record(before.get(_key(scene,primary),{}))
   def goal=_record(src)
   if base.len==0 || goal.len==0 { return false }
   mut list rows=[]
   for i in ids {
      if i<0 || target(scene,i)<0 { return false }
      if i==primary { rows=rows.append(goal) continue }
      def rec=_record(before.get(_key(scene,i),{}))
      if rec.len==0 { return false }
      for n in range(9) {
         def k=fields[n]
         if goal[k]==base[k] { continue }
         if n<6 { rec[k]=float(rec[k])+(float(goal[k])-float(base[k])) }
         else { rec[k]=float(rec[k])*(float(goal[k])/float(base[k])) }
      }
      rows=rows.append(_record(rec))
   }
   _commit_group(scene,ids,rows)
}

fn reset_group(dict scene,int primary,list ids,bool saved) bool {
   if primary<0 || ids.len<2 { return saved ? restore(scene,primary) : apply(scene,primary,{}) }
   if !ids.contains(primary) { return false }
   mut list rows=[]
   for i in ids {
      if i<0 || target(scene,i)<0 { return false }
      rows=rows.append(_record(saved ? scene.get("layout_saved",{}).get(_key(scene,i),{}) : {}))
   }
   _commit_group(scene,ids,rows)
}

fn dirty(dict scene,int i) bool {
   def saved=scene.get("layout_saved",{}).get(_key(scene,i),{})
   def current=values(scene,i)
   for k in range(9) {
      def v=k<6 ? 0.0 : 1.0
      if float(current.get(fields[k],v))!=float(saved.get(fields[k],v)) { return true }
   }
   false
}

fn restore(dict scene,int i) bool {
   apply(scene,i,scene.get("layout_saved",{}).get(_key(scene,i),{}))
}

fn load(dict scene) {
   if scene.contains("layout_saved") { return }
   def at=path_for(scene)
   def rows={"root":_record(scene)}
   scene["layout_saved"]=rows
   if at=="" || !file_exists(at) { return }
   scene["layout_invalid"]=true
   match file_read(at) {
      ok(text) -> {
         def data=json.json_decode(text)
         if !is_dict(data) || data.get("format",0)!=1 || !is_dict(data.get("objects")) { return }
         def dict objects=data.get("objects",{})
         for key in dict_keys(objects) {
            def raw=objects.get(key,{})
            if !is_dict(raw) { return }
            def rec=_record(raw)
            if rec.len==0 { return }
            rows[key]=rec
         }
         scene["layout_invalid"]=false
         _set_root(scene,rows["root"])
         scene["placements"]=_copy(rows)
         rebuild(scene)
      }
      err(_) -> {}
   }
}

fn save(dict scene,int i,list ids=[]) bool {
   def at=path_for(scene)
   if at=="" || scene.get("layout_invalid",false) || target(scene,i)!=i { return false }
   ;; Commit only this selection. Other staged offsets stay temporary.
   def rows=_copy(scene.get("layout_saved",{}))
   if i>=0 && ids.len>1 && !ids.contains(i) { return false }
   for idx in(i<0 || ids.len<2 ? [i] : ids) {
      if (idx<0 && i>=0) || target(scene,idx)!=idx { return false }
      def rec=_record(values(scene,idx))
      if rec.len==0 { return false }
      rows[_key(scene,idx)]=rec
   }
   if !files.write_text(at,json.json_encode({"format":1,"objects":rows})+"\n") { return false }
   scene["layout_saved"]=rows
   true
}
