;; Standalone scene host shared by scripted editor sessions and the
;; Museum-only build. The caller registers game hooks before entering.
module core.os.render.viewer.engine.standalone(run)
use core
use core.common as common
use core.os.render.viewer.engine.cli as cli
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.toolkit.theme as appearance
use core.os.render.viewer.engine.runtime as engine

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

fn run() int {
   if cli.has_help_arg() { cli.print_help() return 0 }
   if common.env_truthy("NY_UI_HEADLESS") && !common.env_truthy("NY_UI_HEADLESS_GUI") && !common.env_truthy("NYTRIX_UI_REPLAY") { return 0 }
   def app = engine.create(scene_options())
   engine.startup(app)
   engine.maybe_run(app)
   engine.run(app)
   0
}
