;; A non-destructive layer of local rotation offsets on top of sampled glTF TRS.
module core.os.render.viewer.graphics.geometry.pose(open_skin, apply, angles, set_angles, history, select_joint, reset, rotate)
use core
use core.math (sin, cos, clamp)
use core.math.physics.ragdoll as rig

fn open_skin(dict mesh, int requested= -1) dict {
   def data = mesh.get("gltf_data", {})
   def g = data.get("gltf", {})
   def nodes = g.get("nodes", [])
   def skins = g.get("skins", [])
   def preferred = rig.preferred_skin(data)
   mut ids = []
   mut names = []
   for part in mesh.get("parts", []) {
      def id = int(part.get("node_idx", -1))
      if id < 0 { continue }
      def skin = int(nodes.get(id, {}).get("skin", -1))
      if skin < 0 || skin >= skins.len || ids.contains(skin) { continue }
      ids = ids.append(skin)
      names = names.append(to_str(skins.get(skin).get("name", "Skin")) + "  /  " + to_str(skin))
   }
   if ids.len == 0 { return {} }
   def want = requested < 0 ? preferred : requested
   def skin = ids.contains(want) ? want : int(ids[0])
   def list joints = skins[skin].get("joints", [])
   if joints.len == 0 { return {} }
   mut labels = []
   mut parents = {}
   mut selected = int(joints[0])
   for joint in joints {
      def node = nodes.get(joint, {})
      def name = to_str(node.get("name", "Joint " + to_str(joint)))
      if name == "Pelvis" || name == "Hips" { selected = int(joint) }
      labels = labels.append(name)
      for child in node.get("children", []) {
         if joints.contains(int(child)) { parents[child] = joint }
      }
   }
   mut p = {"skin":skin, "skins":ids, "names":names, "ids":joints, "labels":labels, "parents":parents,
      "selected":selected, "offsets":{}, "undo":[], "redo":[], "axis":2, "visible":true}
   mesh["pose_layer"] = p
   mesh["anim_last_idx"] = -100
   p
}

fn select_joint(dict p, int id) bool {
   def list ids = p.get("ids", [])
   if !ids.contains(id) { return false }
   p["selected"] = id
   true
}

fn angles(dict p) list {
   def dict offsets = p.get("offsets", {})
   def id = int(p.get("selected", -1))
   offsets.get(id, [0.0, 0.0, 0.0])
}

fn _push(dict p, str key) {
   def history = p.get(key, [])
   mut a = history.slice(history.len >= 64 ? 1 : 0, history.len)
   p[key] = a.append([p.get("selected"), p.get("offsets")])
}

fn history(dict p, bool redo) bool {
   def key = redo ? "redo" : "undo"
   def list a = p.get(key, [])
   if a.len == 0 { return false }
   _push(p, redo ? "undo" : "redo")
   def list rec = a.get(a.len - 1)
   p["selected"] = rec[0]
   p["offsets"] = rec[1]
   p[key] = a.slice(0, a.len - 1)
   true
}

fn reset(dict p) {
   _push(p, "undo")
   p["redo"] = []
   p["offsets"] = {}
}

fn set_angles(dict p, list xyz, bool begin=true) bool {
   def id = int(p.get("selected", -1))
   if id < 0 || xyz.len != 3 { return false }
   def old = angles(p)
   if old[0] == xyz[0] && old[1] == xyz[1] && old[2] == xyz[2] { return false }
   if begin {
      _push(p, "undo")
      p["redo"] = []
   }
   mut offsets = {}
   def before = p.get("offsets")
   for k in p.get("ids") {
      if k != id && before.contains(k) { offsets[k] = before.get(k) }
   }
   if xyz[0] != 0.0 || xyz[1] != 0.0 || xyz[2] != 0.0 {
      offsets[id] = [clamp(float(xyz[0]), -180.0, 180.0), clamp(float(xyz[1]), -180.0, 180.0), clamp(float(xyz[2]), -180.0, 180.0)]
   }
   p["offsets"] = offsets
   true
}

fn rotate(list q, list angles_deg) list {
   "Postmultiply the sampled orientation by local XYZ Euler offsets."
   mut x, y, z, w = float(q[0]), float(q[1]), float(q[2]), float(q[3])
   mut i = 2
   while i >= 0 {
      def half = float(angles_deg[i]) * 0.008726646259971648
      def a, b = sin(half), cos(half)
      def u = i == 0 ? a : 0.0
      def v = i == 1 ? a : 0.0
      def t = i == 2 ? a : 0.0
      def xx = w*u + x*b + y*t - z*v
      def yy = w*v + y*b + z*u - x*t
      def zz = w*t + z*b + x*v - y*u
      w = w*b - x*u - y*v - z*t
      x = xx
      y = yy
      z = zz
      i -= 1
   }
   [x,y,z,w]
}

fn apply(dict p, list nodes, dict overrides) dict {
   def offsets = p.get("offsets", {})
   if offsets.len == 0 { return overrides }
   ;; Avoid writing into the sampler's reusable fast array or its records.
   mut layer = overrides.clone()
   def fast = overrides.get("__fast_node_overrides", [])
   layer.remove("__fast_node_overrides")
   layer.remove("__nodes")
   for id in p.get("ids") {
      if !offsets.contains(id) { continue }
      def node = nodes.get(id, {})
      def src = overrides.get(id, overrides.get(to_str(id), fast.get(id, {})))
      mut rec = {"node":id}
      if is_dict(src) { for k in src.keys() { rec[k] = src.get(k) } }
      rec["R"] = rotate(rec.get("R", node.get("rotation", [0.0,0.0,0.0,1.0])), offsets.get(id))
      layer[id] = rec
      layer[to_str(id)] = rec
   }
   layer
}
