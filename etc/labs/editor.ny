#!/usr/bin/env ny
;; Code, Files, Input, Sound player, Studio and Scene share a window. Scripted scene sessions
;; keep the engine's renderer and capture options. See --engine --help.
use core.os.args as args
use core.os.render.viewer.apps.editor.launch as launch
use core.os.render.viewer.apps.editor.runtime as editor
use core
use core.common as common
use core.os (exit)
use core.os.render.viewer.engine.standalone as standalone
use core.os.render.viewer.apps.editor.daw_link as daw_link
;; The Museum is this editor's default game; etc/labs/demo/game.ny is the
;; same game as a standalone file.
use core.os.render.viewer.play.museum.game as museum_game

#main {
   museum_game.register()
   ;; Keep --daw as the standalone launcher. --studio uses the editor window.
   def argv=args.args()
   if argv.contains("--daw") {
      mut forwarded=[]
      for i in range(1,argv.len) {
         def arg=to_str(argv[i])
         if arg!="--" && arg!="--daw" { forwarded=forwarded.append(arg) }
      }
      exit(daw_link.run(forwarded))
   }
   if !args.flag("--engine") { exit(editor.run()) }
   def scene=launch.scene_request(args.args())
   ;; A headless recipe still needs the engine's requested raster backend.
   ;; The hosted editor uses the mock window for UI replay.
   def bool headless_recipe=to_str(scene.get("recipe",""))!="" && common.env_truthy("NY_UI_HEADLESS") &&
      !common.env_truthy("NYTRIX_UI_REPLAY")
   if scene.len>0 && !headless_recipe { exit(editor.run(scene)) }
   ;; Scripted scene runs own their surface and capture settings.
   exit(standalone.run())
}
