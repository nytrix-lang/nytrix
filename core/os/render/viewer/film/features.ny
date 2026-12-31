;; Chapter 03. Local time runs from the first wall contact through the vault.
module core.os.render.viewer.film.features(FRAMES, cues, caption, render)
use core
use core.os.render.viewer.film.codefilm as film
use core.os.render.viewer.film.presentation as a

def int FRAMES=420
def cues=[
   [0.25,4.85,"The game loop","Read input. Update the world. Draw it."],
   [5.40,9.52,"Timing","Physics and animation share a clock."],
   [10.08,13.50,"Conditions","A low ledge turns a jump into a vault."]
]

fn caption(f64 t) str {
   for cue in cues {
      def f64 u=t-float(cue[0]),left=float(cue[1])-t
      if u<0 || left<0 { continue }
      return film.lower_third(cue[2],cue[3],u,left)
   }
   ""
}

fn render(str dir) int {
   a.frames_dir(dir)
   for i in range(FRAMES) {
      _=a.write_frame(dir,i,a.frame(caption(float(i)/30.0),1440,720,"none"))
   }
   FRAMES
}

#main {
   def str dir=a.slide_dir("features")
   print("features",render(dir),dir)
}
