;; Keywords: ui window event input keyboard mouse gamepad render vulkan camera scene assets texture mesh font terminal profiling dump selection os
;; UI facade for windowing, events, input, rendering support, cameras, scene assets, profiling, and probes.
;; References:
;; - core.os
module core.os.render.viewer.ui(window, event, consts, shader_mod, gamepad, viewer, batch, asset_batch, bootstrap, loop, idle, reuse, camera, scene, assets, dump, selection, profile, app, elm, diag)
use core.os.render.window as window
use core.os.render.window.event as event
use core.os.render.window.consts as consts
use core.os.render.viewer.gpu.shader as shader_mod
use core.os.render.viewer.scene.camera as camera
use core.os.render.viewer.scene as scene
use core.os.render.viewer.assets as assets
use core.os.render.viewer.diagnostics.dump as dump
use core.os.render.viewer.engine.ui.selection as selection
use core.os.render.viewer.diagnostics.dump as profile
use core.os.render.viewer.diagnostics.probe as diag
use core.os.render.viewer.host.elm as elm
use core.os.render.viewer.host.app as app
use core.os.render.window.input.gamepad as gamepad
use core.os.render.viewer as viewer
use core.os.render.viewer.host.batch as batch
use core.os.render.viewer.assets.batch as asset_batch
use core.os.render.viewer.host.bootstrap as bootstrap
use core.os.render.viewer.host.loop as loop
use core.os.render.viewer.host.idle as idle
use core.os.render.viewer.host.reuse as reuse
