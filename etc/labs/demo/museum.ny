#!/usr/bin/env ny
;; Build just the Museum and its scene host for play, captures and profiling.
;; Use editor.ny for the multi-document workspace.
use core.os (exit)
use core.os.render.viewer.engine.standalone as standalone
use core.os.render.viewer.museum.game as museum

#main {
   museum.register()
   exit(standalone.run())
}
