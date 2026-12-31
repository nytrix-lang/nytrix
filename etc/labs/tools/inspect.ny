;; Launch the same module used by Studio without compiling its core source
;; twice when the distribution already supplies a prebuilt core.
use core
use core.os.args as args
use core.os (exit)
use core.comp.tools.inspect as tool

exit(tool.inspect(args.argv(1),args.argv(2),args.argv(3)))
