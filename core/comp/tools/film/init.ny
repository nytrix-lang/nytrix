;; Regenerate the SVG sequences for the overview film from one command.
;; Defaults to build/presentation; NY_SLIDES overrides the output root.
use core
use core.common as cm
use core.os (run)
use core.os.render.viewer.film.mark as mark
use core.os.render.viewer.film.knot as knot
use core.os.render.viewer.film.pipeline as pipeline
use core.os.render.viewer.film.stack as stack
use core.os.render.viewer.film.titles as titles
use core.os.render.viewer.film.surface as surface

mut str root=cm.env_trim("NY_SLIDES")

if root.len==0 { root="build/presentation" }
assert(run("mkdir",["-p",root])==0,"create "+root)
def int mark_frames=mark.render(root+"/mark")
def int knot_frames=knot.render(root+"/knot")
def int pipeline_frames=pipeline.render(root+"/pipeline")
def int stack_frames=stack.render(root+"/stack")
def int titles_frames=titles.render(root+"/titles")
def int surface_frames=surface.render(root+"/surface")
print("PRESENTATION-OK",root,mark_frames,knot_frames,pipeline_frames,stack_frames,titles_frames,surface_frames)
