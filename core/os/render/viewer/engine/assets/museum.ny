;; Stable scene requests, independent of the generated storage and old Prism.
module core.os.render.viewer.engine.assets.museum(park, pieces, lab, mannequin, servo, embedded_scene, available, preview, previews, is_scene, title, startup_scene)
use core
use core.os.path as path
use core.os.fs as fs
use core.str as str
use core.common as cmn
use core.os.render.viewer.museum.design as design
use core.os.render.viewer.diagnostics.gltf.probes as probes
use core.os.render.viewer.diagnostics.gltf.stress as stress

def str park = "museum:park"

;; The same Museum with its architecture unmerged: every wall, beam, panel
;; and sign its own node, for picking and editing one piece in the editor
;; (design._merge bakes them into one mesh per finish and cell for play).
def str pieces = "museum:pieces"

;; The lab: every test in one scene on a flat floor (rendering and physics
;; exhibits, training wing, move course, pool). Start here by default.
;; museum:park is the terrain scene, the island alone
;; (NY_MUSEUM_SCENE=terrain).
def str lab = "museum:lab"
def str mannequin = "museum:motion"
def str servo = "museum:servo"
def int embedded_scene = 0

fn available() bool {
   def list names=design.model_names().append("Player")
   for name in names {
      def str file=path.resolve_repo_asset("etc/assets/models/"+to_str(name)+".glb")
      if file=="" || !fs.is_file(file) { return false }
   }
   true
}

fn previews() list {
   "Stable scene names. The file suite owns relative and data URI fixtures."
   mut list items=[]
   for group in ["probe","stress"] {
      def names=group=="probe" ? probes.names() : stress.case_names()
      for i in range(names.len) {
         def str file=names[i]
         if !str.endswith(file,".glb") { continue }
         def str title=path.splitext(file)[0]
         items=items.append({"spec":"museum:"+group+"/"+title,"title":title,"kind":group,"index":i})
      }
   }
   items
}

fn preview(str name) dict {
   if !str.startswith(name,"museum:probe/") && !str.startswith(name,"museum:stress/") { return {} }
   for item in previews() { if item["spec"]==name { return item } }
   {}
}

fn is_scene(str name) bool {
   name==park || name==pieces || name==lab || name==mannequin || name==servo || preview(name).len>0
}

fn title(str name) str {
   if name==lab { return "Lab" }
   if name==mannequin { return "Motion Lab" }
   if name==servo { return "Servo Lab" }
   if name==park { return "Terrain" }
   if name==pieces { return "Lab pieces" }
   preview(name).get("title","Museum")
}

fn startup_scene(str requested,bool allow_demo=true) str {
   if requested!="" || !allow_demo { return requested }
   def str pick=cmn.env_trim("NY_MUSEUM_SCENE")
   ;; "terrain" names the island scene (museum:park).
   if pick=="terrain" { return park }
   if pick.len>0 && is_scene("museum:"+pick) { return "museum:"+pick }
   lab
}
