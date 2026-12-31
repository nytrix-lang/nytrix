;; Offline, from a source checkout. Share the game's NYTRIX_CACHE_DIR.
;; No playback, mixer thread or window. Default to the indoor Lab bank.
use core
use core.common as cmn
use core.os (ticks,exit)
use core.os.path as path
use core.os.args as args
use core.os.sound.game.ambience as ambience
use core.os.sound.game.foley as foley
use core.os.sound.game.footfalls as feet

#main {
   if cmn.env_falsey("NY_SYNTH_CACHE") || path.resolve_repo_asset("core/os/sound/game/synth.ny")=="" {
      print("Enable the synth cache and run from the source checkout.")
      exit(1)
   }
   def bool island=args.flag("--island")
   def t=ticks()
   foley.prepare()
   foley.close()
   feet.prepare()
   feet.close()
   if island || args.flag("--quarry") {
      ambience.prepare(island)
      ambience.close()
   }
   print("Offline sound preparation in ms",float(ticks()-t)*1e-6)
}
