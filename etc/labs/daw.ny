#!/usr/bin/env ny

;; Native digital audio workstation; the runtime also owns offline commands.
use core
use core.os (exit)
use core.os.args as args
use core.os.render.viewer.daw.runtime as daw

#main {
   exit(daw.run(args.args()))
}
