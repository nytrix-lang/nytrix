;; Keep animation IDs in source order. The park stores unrelated clips for
;; multiple scenes, so present only clips targeting the selected hierarchy.
module core.os.render.viewer.engine.editor.timeline(catalog, step, seek)
use core
use core.math (max, clamp, floor)
use core.os.render.viewer.graphics.scene as scene

fn catalog(any data) dict {
   if !is_dict(data) { return {"names": [], "ids": []} }
   def g = data.get("gltf", {})
   def animations = g.get("animations", [])
   def nodes = g.get("nodes", [])
   def scenes = g.get("scenes", [])
   def idx = int(data.get("scene_index", g.get("scene", 0)))
   def root = scenes.get(idx, {})
   mut reachable = dict(nodes.len)
   mut pending = []
   for id in root.get("nodes", []) { pending = pending.append(id) }
   mut int i = 0
   while i < pending.len {
      def id = int(pending.get(i))
      i += 1
      if id < 0 || id >= nodes.len || reachable.contains(id) { continue }
      reachable[id] = true
      for child in nodes.get(id).get("children", []) { pending = pending.append(child) }
   }
   mut names = []
   mut ids = []
   i = 0
   for anim in animations {
      mut visible = scenes.len <= 1
      for chan in anim.get("channels", []) {
         def target = chan.get("target", {})
         if visible || !target.contains("node") || reachable.contains(target.get("node")) {
            visible = true
            break
         }
      }
      if visible {
         names = names.append(to_str(anim.get("name", "Clip " + to_str(i + 1))))
         ids = ids.append(i)
      }
      i += 1
   }
   if animations.len > 1 && ids.len > 0 {
      names = names.append("All clips")
      ids = ids.append(-1)
   }
   {"names": names, "ids": ids}
}

fn step(f64 time, int direction, f64 duration) f64 {
   "Move to the next or previous 30 Hz review boundary without wrapping."
   def frame = direction > 0 ? floor(time * 30.0 + 0.000001) + 1.0 : -floor(-time * 30.0 + 0.000001) - 1.0
   clamp(frame / 30.0, 0.0, max(0.0, duration))
}

fn seek(dict mesh, int clip, f64 time, f64 duration) dict {
   "Sample once and keep the result paused, even at time zero."
   mesh["anim_duration"] = duration
   mesh["anim_time_override"] = true
   mesh["anim_playing"] = false
   ;; Loop sampling maps exactly duration to frame zero.
   def t = clamp(time, 0.0, max(0.0, duration - 0.0000001))
   mut posed = scene.apply_gltf_animation(mesh, clip, t)
   posed["anim_playing"] = false
   scene.scene_fast_reset(posed)
   posed
}
