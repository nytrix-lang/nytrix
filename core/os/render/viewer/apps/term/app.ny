#!/usr/bin/env ny

;; Keywords: platform probe ui app example term renderer png font
;; Standalone terminal emulator / shell runner.
module core.os.render.viewer.apps.term.app(main)
use core
use core.os (exit)
use core.os.args as args
use core.os.render.viewer.apps.term.runtime as term

fn main() int { term.run(args.args()) }

#main { exit(main()) }
