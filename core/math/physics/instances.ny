;; Non-destructive overrides for rigid glTF nodes. Additional instances
;; reuse the source primitive buffers, retaining stable indices on removal.
module core.math.physics.instances(expand,matrices,visible,base_mode)
use core
use core.math.physics.trig (angle_sin,angle_cos)
use core.math.parse.3d.gltf.math as affine

fn base_mode(dict node) int {
   def extras=node.get("extras",{})
   if !is_dict(extras) { return 0 }
   def physics=extras.get("physics",0)
   if is_dict(physics) { return int(physics.get("mode",0)) }
   def test=to_str(extras.get("test",""))
   test=="ring" || test=="stack" || test=="drop" ? 1 : test=="vessel" ? 2 : 0
}

fn _transform(list m,dict config) list {
   mut list out=clone(m)
   if out.len<16 { return out }
   def rad=0.017453292519943295
   def pitch=float(config.get("pitch",0.0))*rad
   def yaw=float(config.get("yaw",0.0))*rad
   def roll=float(config.get("roll",0.0))*rad
   def sx,cx=angle_sin(pitch),angle_cos(pitch)
   def sy,cy=angle_sin(yaw),angle_cos(yaw)
   def sz,cz=angle_sin(roll),angle_cos(roll)
   def scale=float(config.get("scale",1.0))
   def x,y,z=float(config.get("x",0.0)),float(config.get("y",0.0)),float(config.get("z",0.0))
   ;; Y-X-Z Euler rotation around the selected node's origin. In local
   ;; space the node's authored basis also transforms the translation.
   def delta=[
      (cy*cz+sy*sx*sz)*scale,cx*sz*scale,(cy*sx*sz-sy*cz)*scale,0.0,
      (sy*sx*cz-cy*sz)*scale,cx*cz*scale,(sy*sz+cy*sx*cz)*scale,0.0,
      sy*cx*scale,-sx*scale,cy*cx*scale,0.0,
      x,y,z,1.0]
   if config.get("local",false) { return affine.mat4_mul(m,delta) }
   out[12]=0.0 out[13]=0.0 out[14]=0.0
   def result=affine.mat4_mul(delta,out)
   result[12]=float(m.get(12))+x
   result[13]=float(m.get(13))+y
   result[14]=float(m.get(14))+z
   result
}

fn expand(list original,dict edits,list copies,bool draw) list {
   "Build a list in node order once on edit. Physics skips hidden geometry."
   mut parts=[]
   for part in original {
      def id=int(part.get("node_idx",-1))
      def config=edits.get(id,{})
      if draw || !config.get("hidden",false) {
         if !draw && is_dict(edits.get(id,0)) {
            def edited=dict_clone(part)
            edited["model"]=_transform(part.get("model",[]),config)
            parts=parts.append(edited)
         } else { parts=parts.append(part) }
      }
   }
   for copy in copies {
      def id=int(copy.get("id"))
      def config=edits.get(id,{})
      if config.get("hidden",false) { continue }
      for part in original {
         if int(part.get("node_idx",-1))!=int(copy.get("source")) { continue }
         def instance=dict_clone(part)
         instance["node_idx"]=id
         if draw { instance["instance_source"]=part }
         else { instance["model"]=_transform(part.get("model",[]),config) }
         parts=parts.append(instance)
      }
   }
   parts
}

fn matrices(dict mats,dict edits,list copies) {
   for copy in copies {
      def id=int(copy.get("id"))
      def original=mats.get(int(copy.get("source")),0)
      if is_list(original) { mats[id]=_transform(original,edits.get(id,{})) }
   }
   def values=mats.get("__world_list",[])
   for id in edits.keys() {
      if int(id)>=values.len { continue }
      def m=mats.get(id,0)
      if is_list(m) {
         def updated=_transform(m,edits.get(id))
         mats[id]=updated values[id]=updated
      }
   }
}

fn visible(list parts,dict edits) {
   for part in parts {
      def config=edits.get(int(part.get("node_idx",-1)),0)
      if is_dict(config) { part["visible"]=!config.get("hidden",false) }
   }
}
