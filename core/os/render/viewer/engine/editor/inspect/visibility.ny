;; Editor-local visibility. Only independently addressable display records
;; are editable. Authored source geometry, glTF and exports remain intact.
module core.os.render.viewer.engine.editor.inspect.visibility(visible,can_toggle,set_visible,node_visible,node_state,set_node_visible,show_all,hidden_count,revision,isolate_part,isolate_node)
use core
use core.os.render.viewer.scene as renderer

fn _part(dict scene,int i) dict {
   def parts=scene.get("parts",[])
   if !is_list(parts) || i<0 || i>=parts.len || !is_dict(parts[i]) { return {} }
   parts[i]
}

fn hidden_count(dict scene) int { int(scene.get("editor_hidden_count",0)) }
fn revision(dict scene) int { int(scene.get("editor_visibility_revision",0)) }

fn visible(dict scene,int i) bool {
   def p=_part(scene,i)
   p.len>0 && bool(p.get("visible",true)) && !p.get("editor_hidden",false)
}

fn _model_off(any m) int {
   if !is_list(m) { return -1 }
   if m.len==18 && is_str(m.get(16,0)) { return 0 }
   if m.len>=18 && int(m.get(0,0))==4 && int(m.get(1,0))==4 { return 2 }
   m.len>=16 ? 0 : -1
}

fn _same_model(any a,any b) bool {
   def ao=_model_off(a),bo=_model_off(b)
   if ao<0 || bo<0 { return ao==bo }
   for i in range(16) {
      if abs(float(a[ao+i])-float(b[bo+i]))>1e-6*max(1.0,abs(float(b[bo+i]))) { return false }
   }
   true
}

fn _same_gpu(dict p,any rec) bool {
   if !is_list(rec) || rec.len<41 { return false }
   def mesh=p.get("mesh",0),rm=rec.get(40,0)
   ;; A shared mesh allocation is not sufficient for an instance; compare
   ;; its node and actual display transform as well.
   if !is_dict(mesh) || !is_dict(rm) { return false }
   ;; Dictionaries may be copied by the render view or material update.
   ;; Identify the underlying allocation and its draw range, not a dict
   ;; address. Distinct instance transforms are still compared below.
   if to_int(mesh)!=to_int(rm) {
      def handle=mesh.get("sbuf_handle",0)
      def ptr=mesh.get("ptr",0)
      if handle {
         if handle!=rm.get("sbuf_handle",0) { return false }
      } elif !ptr || ptr!=rm.get("ptr",0) { return false }
      for key in ["sbuf_offset","ibuf","ibuf_offset","idx_ptr","count","index_count"] {
         if mesh.get(key,0)!=rm.get(key,0) { return false }
      }
   }
   int(p.get("node_idx",-1))==int(rec[11]) &&
      int(p.get("mat_idx",p.get("material_idx",-1)))==int(rec.get(47,rm.get("mat_idx",-1))) &&
      _same_model(p.get("model",0),rec[10])
}

fn _gpu_records(dict scene) int {
   def state=scene.get("gpu_draw_state",[])
   if is_list(state) && state.len>=2 && state[0] { return int(state[1]) }
   scene.get("gpu_parts_slab",0) ? int(scene.get("gpu_parts_count",0)) : 0
}

fn _gpu_index(dict scene,dict p) int {
   ;; -1: ordinary CPU draw. -2: no reliable one-to-one GPU record.
   def count=_gpu_records(scene)
   if count<=0 { return -1 }
   def records=scene.get("gpu_parts",[])
   if !is_list(records) || records.len!=count { return -2 }
   def slot=int(p.get("editor_gpu_index",-1))
   if slot>=0 && slot<count && _same_gpu(p,records[slot]) { return slot }
   mut found=-2
   for i in range(count) {
      if !_same_gpu(p,records[i]) { continue }
      if found>=0 { return -2 }
      found=i
   }
   found
}

fn _supported(dict scene) bool {
   ;; Dynamic/LOD representations can replace draw records or their
   ;; visibility each frame. Do not promise persistent independent hides.
   !scene.get("vertex_material_batch",false) &&
      !scene.get("editor_visibility_blocked",false) &&
      scene.get("procedural_kind","")!="terrain" &&
      int(scene.get("anim_count",0))==0 && int(scene.get("skin_count",0))==0 &&
      int(scene.get("morph_target_count",0))==0 && !scene.get("anim_playing",false) &&
      !scene.get("anim_time_override",false) && !scene.get("physics",{}).get("world",0) &&
      !scene.get("physics_edits",false)
}

fn can_toggle(dict scene,int i) bool {
   def p=_part(scene,i)
   if p.len==0 || (!_supported(scene) && !p.get("editor_hidden",false)) { return false }
   ;; Preserve authored-hidden primitives; Show All restores only the
   ;; visibility overrides made by this editor session.
   if !p.get("visible",true) && !p.get("editor_hidden",false) { return false }
   if !is_dict(p.get("mesh",0)) { return false }
   _gpu_index(scene,p)!=-2
}

fn _commit(dict scene,list changes) bool {
   if changes.len==0 { return false }
   mut list plan=[]
   mut dict slots={}
   for row in changes {
      def i=int(row[0]),show=bool(row[1])
      if visible(scene,i)==show { continue }
      if !can_toggle(scene,i) { return false }
      def slot=_gpu_index(scene,_part(scene,i))
      if slot>=0 {
         def key=to_str(slot)
         if slots.contains(key) { return false }
         slots[key]=true
      }
      plan=plan.append([i,show,slot])
   }
   if plan.len==0 { return false }
   ;; Validate the native slab and every requested draw slot before any
   ;; changes. Renderer owns its lifetime and writes the actual vis word.
   if !renderer.scene_set_part_visibility(scene,plan) { return false }
   true
}

fn set_visible(dict scene,int i,bool show) bool {
   _commit(scene,[[i,show]])
}

fn _descendants(dict scene,int node) dict {
   mut found={}
   if node<0 { return found }
   def gd=scene.get("gltf_data",{})
   def doc=is_dict(gd) ? gd.get("gltf",{}) : {}
   def nodes=is_dict(doc) ? doc.get("nodes",[]) : []
   mut queue=[node]
   mut cursor=0
   while cursor<queue.len {
      def n=int(queue[cursor])
      cursor+=1
      if n<0 || found.contains(to_str(n)) { continue }
      found[to_str(n)]=true
      if is_list(nodes) && n<nodes.len && is_dict(nodes[n]) {
         for child in nodes[n].get("children",[]) { queue=queue.append(int(child)) }
      }
   }
   found
}

fn _scope(dict scene,int node) list {
   def nodes=_descendants(scene,node)
   mut ids=[]
   def parts=scene.get("parts",[])
   if !is_list(parts) { return ids }
   for i in range(parts.len) {
      def p=parts[i]
      if !is_dict(p) { continue }
      if node<0 || nodes.contains(to_str(int(p.get("node_idx",-1)))) { ids=ids.append(i) }
   }
   ids
}

fn node_state(dict scene,int node) int {
   mut n=0
   mut shown=0
   for i in _scope(scene,node) {
      if !can_toggle(scene,i) {
         ;; A group toggle is atomic: don't advertise a control that
         ;; cannot hide all currently drawn members of its scope.
         if visible(scene,i) { return -1 }
         continue
      }
      n+=1
      if visible(scene,i) { shown+=1 }
   }
   n==0 ? -1 : shown==0 ? 0 : shown==n ? 1 : 2
}

fn node_visible(dict scene,int node) bool {
   for i in _scope(scene,node) { if visible(scene,i) { return true } }
   false
}

fn set_node_visible(dict scene,int node,bool show) bool {
   mut changes=[]
   for i in _scope(scene,node) {
      if visible(scene,i)==show { continue }
      def p=_part(scene,i)
      if show && !p.get("editor_hidden",false) { continue }
      if !can_toggle(scene,i) { return false }
      changes=changes.append([i,show])
   }
   _commit(scene,changes)
}

fn show_all(dict scene) bool { set_node_visible(scene,-1,true) }

fn _isolate(dict scene,list ids) bool {
   if ids.len==0 { return false }
   mut wanted={}
   mut have=false
   for i in ids {
      if can_toggle(scene,i) { have=true wanted[to_str(i)]=true }
   }
   if !have { return false }
   mut changes=[]
   for i in _scope(scene,-1) {
      def show=wanted.contains(to_str(i))
      if visible(scene,i)==show { continue }
      if !can_toggle(scene,i) { return false }
      changes=changes.append([i,show])
   }
   _commit(scene,changes)
}

fn isolate_part(dict scene,int i) bool {
   can_toggle(scene,i) && _isolate(scene,[i])
}

fn isolate_node(dict scene,int node) bool { _isolate(scene,_scope(scene,node)) }
