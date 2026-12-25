;; What the floor or wall under a foot or a bullet is made of, read once per
;; scene from node names, material names and explicit metalness.
module core.os.render.viewer.engine.world.surfaces(of,kind)
use core
use core.str (str_contains,lower)

mut list _kinds=[]
mut int _kinds_of=0

fn _word(str name,list words) bool {
   for w in words { if str_contains(name,to_str(w)) { return true } }
   false
}

fn _classify(dict g) list {
   "Node index to metal, wood or stone, from node and material names and metalness."
   def list nodes=g.get("nodes",[]),meshes=g.get("meshes",[]),mats=g.get("materials",[])
   mut list out=[]
   for n in nodes {
      def str own=lower(to_str(n.get("name","")))
      mut str name=own
      mut f64 metal=0.0
      if n.contains("mesh") && int(n["mesh"])<meshes.len {
         def list prims=meshes[int(n["mesh"])].get("primitives",[])
         if prims.len>0 && prims[0].contains("material") && int(prims[0]["material"])<mats.len {
            def dict mat=mats[int(prims[0]["material"])]
            name=name+" "+lower(to_str(mat.get("name","")))
            if mat.contains("pbrMetallicRoughness") {
               def dict pbr=mat["pbrMetallicRoughness"]
               metal=float(pbr.get("metallicFactor",0.0))
            }
         }
      }
      mut str kind="stone"
      if str_contains(own,"landscape") { kind="soil" }
      elif _word(name,["wood","oak","plank","timber","walnut","deck","board"]) { kind="wood" }
      elif metal>0.5 || str_contains(own,"motion /") || _word(name,["bronze","steel","metal","iron","brass","copper","grate","ladder","rung","plate"]) { kind="metal" }
      out=out.append(kind)
   }
   out
}

fn of(dict g,int owner) str {
   "What the scene node `owner` is made of: metal, wood, soil (the landscape) or stone."
   def list nodes=g.get("nodes",[])
   if _kinds_of!=nodes.len { _kinds=_classify(g) _kinds_of=nodes.len }
   kind(owner)
}

fn kind(int owner) str {
   "The same, from the table the last `of` call built."
   if owner<0 || owner>=_kinds.len { return "stone" }
   to_str(_kinds[owner])
}
