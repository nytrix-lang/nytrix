;; Terrain study. Studio opens 6.9 seconds into the aerial take.
module core.os.render.viewer.film.titles(FRAMES, beats, shot, render)
use core
use core.os.render.viewer.film.codefilm as film
use core.os.render.viewer.film.presentation as a

def int FRAMES=300
def beats=[
   [0.28,3.32,"Modular systems","Combine modules to fit the task."]
]

fn shot(f64 t) str {
   mut str content=""
   for beat in beats {
      def f64 u=t-float(beat[0]),left=float(beat[1])-t
      if u>=0.0 && left>=0.0 { content=film.lower_third(beat[2],beat[3],u,left) }
   }
   a.frame(content,1440,720,"none")
}

fn render(str dir) int {
   a.frames_dir(dir)
   for i in range(FRAMES) { _=a.write_frame(dir,i,shot(float(i)/30.0)) }
   FRAMES
}

#main { print("titles",render(a.slide_dir("titles"))) }
