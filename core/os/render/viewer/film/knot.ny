;; Torus knot presentation artwork. The source on screen is read from the
;; function that actually draws the knot.
module core.os.render.viewer.film.knot(FRAMES, knot, shot, render)
use core
use core.str (join)
use core.math (sin,cos)
use core.os.render.viewer.film.presentation as anim
use core.os.render.viewer.film.codefilm as code

def int FRAMES=180

;; begin sample
fn knot(f64 t, f64 k) list {
   def r = 2.0 + k * cos(3.0*t)
   def x = r * cos(2.0*t)
   def y = r * sin(2.0*t)
   def z = k * sin(3.0*t)
   [x, y, z]
}

;; end sample
def TAU=6.283185307179586
def mono="ProFontWindows, JetBrainsMono Nerd Font, monospace"
def white="#f5f5f6",gold="#8ccfff"
def colors=["#44366f","#5a438d","#6853ae","#8068ca","#9981e9","#b6a0ff","#c8b9ff","#c4ceff","#b5deff","#ebf6ff"]
mut dict beats_cache={}

fn _beats() dict {
   if beats_cache.len>0 { return beats_cache["scene"] }
   def scene=anim.scene()
   anim.stagger(scene,[["title",0.58,"out"],["code",1.3],["circle",1.45,"in-out-cubic"]],0.18)
   anim.play(scene,[["twist",2.4,"smooth"],["orbit",4.15,"linear"]])
   beats_cache["scene"]=scene
   scene
}

def str SAMPLE="fn knot(f64 t, f64 k) list {\n   def r = 2.0 + k * cos(3.0*t)\n   def x = r * cos(2.0*t)\n   def y = r * sin(2.0*t)\n   def z = k * sin(3.0*t)\n   [x, y, z]\n}"
mut dict sample_cache={}

fn _sample() dict {
   if sample_cache.len>0 { return sample_cache["sample"] }
   def prepared=code.prepare(SAMPLE,"knot.ny")
   sample_cache["sample"]=prepared
   prepared
}

fn guides() str {
   mut list marks=[]
   for i in range(-5,6) {
      def f64 x=48.0*float(i)
      marks=marks.append(anim.trace([[x,-240],[x,240]],1.0,"#211d2b",1.0))
      marks=marks.append(anim.trace([[-240,x],[240,x]],1.0,"#211d2b",1.0))
   }
   for r in [96,192,240] {
      marks=marks.append("<circle r='"+to_str(r)+"' fill='none' stroke='#353143' stroke-width='1' stroke-dasharray='3 6'/>")
   }
   join(marks,"")
}

fn sculpture(dict beats,f64 t,f64 k) str {
   def f64 reveal=anim.progress(beats,"circle",t)
   def f64 turn=anim.progress(beats,"orbit",t)
   def int count=300
   mut list pts=[]
   for i in range(count+1) { pts=pts.append(knot(TAU*float(i)/float(count),k)) }
   def screen=anim.project(pts,0.12+turn*3.6,0.23+0.56*sin(turn*TAU),10.0,757.0)
   def tube=anim.ribbon(screen,colors,6.8,13.2,11.0,reveal,"#08070d")
   def path=anim.measure(screen)
   def f64 head=reveal>=1.0 ? turn*1.98 : float(path["lengths"][int(reveal*float(count))])/float(path["length"])
   def f64 u=head>1.0 ? head-1.0 : head
   def p=anim.point(path,u)
   def tracer=anim.trace(anim.segment(path,u-0.032,u),1.0,gold,5.0)+anim.dot(p,11.0,"#101831")+anim.dot(p,7.0,gold)
   guides()+tube+anim.group(tracer,0,0,1,0,reveal*10.0)
}

fn shot(f64 t) str {
   def dict beats=_beats()
   def dict sample=_sample()
   def f64 k=anim.progress(beats,"twist",t)
   def f64 title=anim.progress(beats,"title",t)
   def f64 line=anim.keyframes([[0.0,0],[1.1,1],[1.66,2],[2.2,3],[2.95,4],[4.3,4],[4.72,5]],t)
   def f64 z=anim.keyframes([[0,0.86],[1.5,1.0],[3.6,1.04],[5.95,1.0]],t)
   def str text=code.draw(sample,line,anim.progress(beats,"code",t),22,468.0)
   def str readout=anim.label("k",66,603,22,gold,600,mono)+anim.label(f"{k:.2f}",102,603,22,white,400,mono)+
   anim.trace([[196,596],[551,596]],1.0,"#292832",4.0)+anim.trace([[196,596],[551,596]],k,gold,4.0)+anim.dot([196.0+k*355.0,596.0],6.0,gold)
   def str body=anim.group(text,82.0,274.0)+readout
   def str art=code.study("01","A curve in space","Each call returns a point in space.",body,anim.group(sculpture(beats,t,k),918.0,351.0,z),title)
   anim.frame(anim.group(art,80,0),1440,720,"#000000")
}

fn render(str dir) int {
   anim.frames_dir(dir)
   for i in range(FRAMES) { _=anim.write_frame(dir,i,shot(float(i)/30.0)) }
   FRAMES
}

#main {
   def str dir=anim.slide_dir("knot")
   print("knot",render(dir),dir)
}
