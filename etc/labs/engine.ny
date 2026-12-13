#!/usr/bin/env ny
;; Engine lab. Customize the workspace here or pass CLI options for one launch.
use core
use core.common as common
use core.os (exit)
use core.os.ui.render.viewer.engine.cli as cli
use core.os.ui.render.viewer.engine.runtime as engine

fn workspace() dict {
   def options = engine.from_env()
   options["collection"] = "etc/assets/models/test"
   options["collection_title"] = "Museum suite"
   options["studio_theme"] = true
   options["background"] = [0.055, 0.070, 0.095, 1.0]
   options["accent"] = [0.467, 0.831, 0.780, 1.0]
   options["blender_keys"] = false  ;; --blender enables G/R/S and middle-button navigation
   options["orbit"] = 0.24          ;; degrees per pixel
   options["pan"] = 1.0             ;; viewport-relative speed
   options["after_load"] = []       ;; e.g. ["map", "camera 3"] after scene upload
   options
}

#main {
   if cli.has_help_arg() { cli.print_help() exit(0) }
   if common.env_truthy("NY_UI_HEADLESS") && !common.env_truthy("NY_UI_HEADLESS_GUI") && !common.env_truthy("NYTRIX_UI_REPLAY") { exit(0) }
   def app = engine.create(workspace())
   engine.startup(app)
   engine.maybe_run(app)
   engine.run(app)
   exit(0)
}
