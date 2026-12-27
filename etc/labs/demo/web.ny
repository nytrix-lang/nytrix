#!/usr/bin/env ny
;; Keywords: game engine museum web browser
;; The Museum for the browser and headless hosts: the same hook table as
;; etc/labs/demo/game.ny, run by the engine directly. It leaves out the
;; editor shell and Vulkan-only effects so `./make web` stays small; desktop
;; builds keep game.ny (editor, F4, depth of field).
;;
;;   ./make web etc/labs/demo/web.ny --out build/web/museum --assets etc/assets/models
use core
use core.os (exit)
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.engine.game as game
use core.os.render.viewer.engine.runtime as engine
use core.os.render.viewer.museum.game as museum

#main {
   def dict hooks=museum.hooks()
   hooks["play"]=true
   game.register(hooks)
   def options=engine.from_env()
   options["collection"]="etc/assets/models"
   options["background"]=gui.theme_color("bg_canvas")
   options["accent"]=gui.accent()
   def app=engine.create(options)
   engine.startup(app)
   engine.maybe_run(app)
   engine.run(app)
   exit(0)
}
