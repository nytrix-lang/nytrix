#!/usr/bin/env ny

;; Keywords: platform probe ui app example term renderer png font
;; Standalone terminal emulator / shell runner.
use core
use core.os (exit)
use core.os.args as args
use core.os.render.viewer.term.runtime as term

#main {
   exit(term.run(args.args()))
}
