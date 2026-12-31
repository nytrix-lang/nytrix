#!/usr/bin/env ny

;; Minimal engine host for `ny-test ui-replay --apps engine`: the scene viewer
;; without the editor shell or the Museum game, so the native, JIT and VM
;; routes stay small. etc/labs/editor.ny --engine is the full launcher.
use core
use core.common as common
use core.os (exit)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.runtime as engine

#main {
   if common.env_truthy("NY_UI_HEADLESS") && !common.env_truthy("NY_UI_HEADLESS_GUI") && !common.env_truthy("NYTRIX_UI_REPLAY") { exit(0) }
   def options = engine.from_env()
   options["collection"] = "etc/assets/models"
   options["background"] = gui.theme_color("bg_canvas")
   options["accent"] = gui.accent()
   def app = engine.create(options)
   engine.startup(app)
   engine.maybe_run(app)
   engine.run(app)
   exit(0)
}
