;; Stable scene requests, independent of the generated storage and old Prism.
module core.os.render.viewer.engine.assets.museum(park, chamber, mannequin, servo, embedded_scene, available, preview, previews, is_scene, title, startup_scene)
use core
use core.os.path as path
use core.os.fs as fs
use core.str as str
use core.os.render.viewer.museum.design as design
use core.os.render.viewer.museum.probes as probes
use core.os.render.viewer.museum.stress as stress

def str chamber = "museum:chamber"
def str park = "museum:park"
def str mannequin = "museum:motion"
def str servo = "museum:servo"
def int embedded_scene = 0

fn available() bool {
   def list names=design.model_names()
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
   name==park || name==chamber || name==mannequin || name==servo || preview(name).len>0
}

fn title(str name) str {
   if name==chamber { return "Physics Chamber" }
   if name==mannequin { return "Motion Lab" }
   if name==servo { return "Servo Lab" }
   if name==park { return "Museum" }
   preview(name).get("title","Museum")
}

fn startup_scene(str requested,bool allow_demo=true) str {
   if requested!="" || !allow_demo { return requested }
   park
}
