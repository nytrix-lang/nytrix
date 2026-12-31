;; The animation selector already tracks descendants of all animated
;; nodes. A skin depends on inverse(mesh world) and every joint world.
module core.os.render.viewer.graphics.scene.skin(needs_update)
use core

fn needs_update(dict part,any skins,any reached) bool {
   "Conservatively retain uncertain or mutable skins in the per-frame list."
   def int skin=int(part.get("skin_idx",-1)),node=int(part.get("node_idx",-1))
   if skin<0 { return false }
   if !is_list(reached) || !is_list(skins) || skin>=skins.len || !is_dict(skins[skin]) ||
   node<0 || node>=reached.len || bool(reached[node]) || part.get("skin_force_static_copy",false) ||
   part.get("morphable",false) || int(part.get("morph_target_count",0))>0 ||
   !part.get("skin_static_attrs_ready",false) { return true }
   def joints=skins[skin].get("joints",0)
   if !is_list(joints) || joints.len==0 { return true }
   for joint in joints {
      if !is_int(joint) || joint<0 || joint>=reached.len || bool(reached[joint]) { return true }
   }
   false
}
