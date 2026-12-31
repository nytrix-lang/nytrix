use core
use core.os.args as args
use core.os.render.viewer.play.museum.author as author

;; Produce the same merged entry scene for a browser asset pack. Running
;; the full procedural authoring pipeline inside Wasm exhausts its heap.
#main {
   def str output=args.value("--export-lab","")
   assert(output!="" && author.write(output,"",{"lab":true,"live_ground":false,"merge":true}),"Could not export the Lab")
}
