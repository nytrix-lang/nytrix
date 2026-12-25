#!/usr/bin/env ny
;; Code, Files, Input, Sound player and Scene share a window. Scripted scene sessions
;; keep the engine's renderer and capture options. See --engine --help.
use core.os.args as args
use core.os.render.viewer.editor.launch as launch
use core.os.render.viewer.editor.runtime as editor
use core
use core.common as common
use core.os (exit)
use core.os.render.viewer.engine.cli as cli
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.toolkit.theme as appearance
use core.os.render.viewer.engine.runtime as engine
use core.os.render.viewer.editor.daw_link as daw_link
;; The Museum is this editor's default game; etc/labs/demo/game.ny is the
;; same game as a standalone file.
use core.os.render.viewer.museum.game as museum_game

fn scene_options() dict {
   _ = gui.set_theme(appearance.preferred())
   def options = engine.from_env()
   options["collection"] = "etc/assets/models"
   options["background"] = gui.theme_color("bg_canvas")
   options["accent"] = gui.accent()
   options["orbit"] = 0.24          ;; degrees per pixel
   options["pan"] = 1.0             ;; viewport-relative speed
   options["after_load"] = []       ;; e.g. ["map", "camera 3"] after scene upload
   options
}

#main {
   museum_game.register()
   ;; Compatibility for old invocations: the separate executable/source owns
   ;; all Studio dependencies, even when requested through the old switch.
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
   if scene.len>0 { exit(editor.run(scene)) }
   ;; Scripted scene runs own their surface and capture settings.
   if cli.has_help_arg() { cli.print_help() exit(0) }
   if common.env_truthy("NY_UI_HEADLESS") && !common.env_truthy("NY_UI_HEADLESS_GUI") && !common.env_truthy("NYTRIX_UI_REPLAY") { exit(0) }
   def app = engine.create(scene_options())
   engine.startup(app)
   engine.maybe_run(app)
   engine.run(app)
   exit(0)
}
