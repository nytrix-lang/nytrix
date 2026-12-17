#!/usr/bin/env ny
;; Standalone DAW plug-in catalog.
use core
use core.os (exit)
use core.os.args as cli
use core.os.sound.daw.plugin.cli as plugins

def argv=cli.args()
def int base=to_str(argv.get(1,""))=="--" ? 2 : 1
exit(plugins.run(argv,base))
