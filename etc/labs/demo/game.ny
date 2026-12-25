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
;; them into the hook table registered here. etc/labs/demo/beacons.ny is a
;; second, self-contained game on the same boundary.
;;
;;   ny etc/labs/demo/game.ny            walk into the Museum (F4: editor)
;;   NY_MUSEUM_SCENE=lab ny etc/labs/demo/game.ny     the Debug Lab
;;   ny etc/labs/demo/game.ny --edit     open the editor first
use core
use core.os (exit)
use core.os.args as args
use core.os.render.viewer.engine.game as engine
use core.os.render.viewer.editor.runtime as editor
use core.os.render.viewer.museum.game as museum
use core.os.render.viewer.diagnostics.dump as profile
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
