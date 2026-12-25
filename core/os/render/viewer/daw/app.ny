#!/usr/bin/env ny

;; WIP Native digital audio workstation; the runtime also owns offline commands.
module core.os.render.viewer.daw.app(main)
use core
use core.os (exit)
use core.os.args as args
use core.os.render.viewer.daw.runtime as daw

fn main() int { daw.run(args.args()) }

#main { exit(main()) }
