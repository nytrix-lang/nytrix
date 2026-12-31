#!/usr/bin/env ny
;; Keywords: game engine editor museum demo
;; The Museum as a game on the engine.
;;
;; A game is this one file: it registers its hooks with the engine
;; (engine/game.ny) and hands the window to the editor, which hosts the
;; engine's scene view. The engine imports nothing of the game.
;;
;; The Museum's pieces stay in their modules (museum/ for the scene recipe,
;; engine/world/ for training, the range and the HUD); museum/game.ny turns
;; them into the hook table registered here. Run that module directly for the
;; Museum without the editor, or to build it for the browser.
;;
;;   ny etc/labs/demo/game.ny            walk into the Museum
;;   NY_MUSEUM_SCENE=lab ny etc/labs/demo/game.ny     the Debug Lab
;;   ny etc/labs/demo/game.ny --edit     open the editor first
use core
use core.os (exit)
use core.os.args as args
use core.os.render.viewer.engine.game as engine
use core.os.render.viewer.apps.editor.runtime as editor
use core.os.render.viewer.play.museum.game as museum
use core.os.render.viewer.base.diagnostics.dump as profile
use core.os.render.backend.vk.effects.dof as dof

#main {
   def dict hooks=museum.hooks()
   ;; Walk straight in unless the editor was asked for.
   hooks["play"]=!args.flag("--edit")
   engine.register(hooks)
   ;; Depth of field with autofocus is on in the walk; NY_UI_DOF=0 turns it off.
   if !profile.env_present_cached("NY_UI_DOF") { _=dof.set_enabled(true) }
   exit(editor.run({},true))
}
