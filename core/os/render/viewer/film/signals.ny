module core.os.render.viewer.film.signals(sample, curve)
use core
use core.math (TAU, sin)

fn sample(int i) list {
   def t = TAU * float(i) / 512.0
   [sin(2.0*t), sin(3.0*t)]
}

def curve = comptime{
   range(512).map(sample)
}
