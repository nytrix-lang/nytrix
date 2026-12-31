;; Verify the public scene name formatter from an importing client. Running
;; scene/mod.ny as a root can misresolve a same-module exported wrapper call.
;; Run: NYTRIX_STD_CACHE=0 build/release/ny-full --run=jit --no-progress <file>
use core
use core.os.render.viewer.graphics.scene as scene
use core.os.render.viewer.graphics.assets.catalog as catalog

fn check(list items, str expected) {
   def str result=scene.format_name_list(items)
   def str catalog_result=catalog.format_name_list(items)
   assert(result == expected, "public scene formatter value")
   assert(result == catalog_result, "scene and catalog formatter agree")
}

check(["Fox", "", "Cube"], "Fox, Cube")
check(["", "", ""], "")
check([], "")
check(["Fox"], "Fox")
check(["", "Fox", "", "Cube", ""], "Fox, Cube")
print("SCENE-NAME-LIST-OK")
