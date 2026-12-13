;; Motion Lab is also distributed as a self-contained, single-scene GLB.
module core.os.ui.render.viewer.engine.museum(park, chamber, embedded_scene, motion_path, motion_index)
use core
use core.os (file_exists)

def str park = "etc/assets/models/test/Museum.glb"
def str chamber = "etc/assets/models/test/Motion.glb"
def int embedded_scene = 23

fn motion_path() str { file_exists(park) ? park : chamber }
fn motion_index(str path) int { path == park ? embedded_scene : 0 }
