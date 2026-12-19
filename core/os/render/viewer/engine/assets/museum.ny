;; Stable scene requests, independent of the generated storage and old Prism.
module core.os.render.viewer.engine.assets.museum(park, mannequin, servo, embedded_scene, available, is_scene, title, startup_scene)
use core
use core.os.path as path
use core.os.fs as fs
use core.str as str
use core.os.render.viewer.museum.design as design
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

fn is_scene(str name) bool {
   name==park || name==mannequin || name==servo
}

fn title(str name) str {
   if name==mannequin { return "Motion Lab" }
   if name==servo { return "Servo Lab" }
   "Museum"
}

fn startup_scene(str requested,bool allow_demo=true) str {
   if requested!="" || !allow_demo { return requested }
   park
}
