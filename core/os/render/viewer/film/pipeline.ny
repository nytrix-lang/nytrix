;; A compile-time table drives the film and the displayed example.
module core.os.render.viewer.film.pipeline(FRAMES, shot, render)
use core
use core.os (file_read)
use core.str (str_slice,find,strip)
use core.os.render.viewer.film.presentation as a
use core.os.render.viewer.film.codefilm as source
use core.os.render.viewer.film.signals (sample, curve)

def int FRAMES=540
def white="#f5f5f6",violet="#b6a0ff",sky="#8ccfff",quiet="#b7b3cd"
def mono="ProFontWindows, JetBrainsMono Nerd Font, monospace"
def beats=[
   [0.0,"Two waves","One function samples two sine waves."],
   [3.6,"Static typing","Catch type errors before your program runs."],
   [6.8,"From waves to points","Pair the two signals to get a position."],
   [10.0,"One rule, 512 points","Apply the function to a range with map."],
   [14.1,"Compute at build time","The program starts with the curve already in memory."]
]

fn ease(f64 t) f64 { a.ease("smooth",t) }

fn text(str s,f64 x,f64 y,int size,str ink=white) str {
   a.label(s,x,y,size,ink,600,mono)
}

fn heading(f64 t) str {
   for i in range(beats.len) {
      def row=beats[i]
      def f64 start=float(row[0]),end=i+1<beats.len ? float(beats[i+1][0]) : 18.0
      if t<start || t>=end { continue }
      def f64 u=a.ease("out",(t-start)*2.65),v=ease((end-t)*3.2)
      def title=a.label(row[1],0,0,45,white,700,mono)
      def line=a.label(row[2],1,46,25,"#d4d3df",450,mono)
      return a.group(title+line,103,127.0+12.0*(1.0-u),1,0,u*v)
   }
   ""
}

mut dict example={}

fn prepare() {
   if example.len>0 { return }
   def str raw=unwrap(file_read("core/os/render/viewer/film/signals.ny"))
   def int start=find(raw,"use core.math")
   assert(start>=0,"missing signal example")
   def str section=strip(str_slice(raw,start,raw.len))
   example=source.prepare(section,"signals.ny")
   assert(curve.len==512,"curve size")
   for i in range(512) {
      def pt=curve[i],actual=sample(i)
      assert(pt[0]==actual[0] && pt[1]==actual[1],"signal mismatch")
   }
}

;; Follow two sampled traces into one parametric curve. Time is virtual,
;; so the moving marker and the graph also agree after a backwards seek.
fn signals(f64 t) str {
   def f64 fold=ease((t-5.8)/2.65)
   def f64 draw=a.ease("out",t/2.5)
   def f64 line=ease((t-9.85)/3.45)
   def f64 clock=t/4.5
   def int head=int(clock*512.0)%512
   def f64 left=804.0,right=1324.0,cx=1064.0,cy=385.0
   mut list xs=[],ys=[],points=[]
   mut str dots=""
   for i in range(513) {
      def pt=curve[i%512]
      def f64 x=float(pt[0]),y=float(pt[1]),s=float(i)/512.0
      def f64 px=cx+235.0*x,py=cy-214.0*y
      def f64 tx=a.mix(left,right,s)
      if fold<1.0 {
         xs=xs.append([a.mix(tx,px,fold),a.mix(270.0-75.0*x,py,fold)])
         ys=ys.append([a.mix(tx,px,fold),a.mix(500.0-75.0*y,py,fold)])
      }
      points=points.append([px,py])
      if fold>0.0 && i<512 {
         dots+=f"M{px:.2f} {py:.2f}h0.1"
      }
   }
   mut str grid=""
   for j in range(-4,5) {
      def f64 gx=cx+float(j)*65.0,gy=cy+float(j)*56.0
      def str color=j==0 ? "#333042" : "#161522"
      grid+=a.trace([[gx,161],[gx,609]],1.0,color,1.0)
      grid+=a.trace([[left,gy],[right,gy]],1.0,color,1.0)
   }
   mut str body=a.group(grid,0,0,1,0,0.68*draw)
   if fold<1.0 {
      def f64 fade=1.0-fold
      def f64 xx=float(xs[head][0]),yy=float(xs[head][1]),yx=float(ys[head][0]),zy=float(ys[head][1])
      body+=a.group(a.trace(xs,draw,violet,4.0)+a.trace(ys,draw,sky,4.0),0,0,1,0,1.0-ease((fold-0.8)*5.0))
      body+=a.group(a.trace([[xx,yy],[yx,zy]],1.0,quiet,1.4)+a.dot(xs[head],7.0,white)+a.dot(ys[head],7.0,white),0,0,1,0,fade*draw)
      body+=a.group(text("x   /   2 cycles",left,638,22,violet)+text("y   /   3 cycles",1107,638,22,sky),0,0,1,0,1.0-ease(fold*2.5))
   }
   if fold>0.0 {
      def str marks="<path d='"+dots+"' stroke-linecap='round' stroke-width='4' stroke='"+violet+"'/>"
      body+=a.group(marks,0,0,1,0,ease((fold-0.6)/0.4)*(1.0-line))
      body+=a.trace(points,line,violet,4.5)
      def f64 light=ease((fold-0.7)/0.3)
      mut str tail=""
      for j in range(12) {
         def int end=(head+512-4*j)%512
         def int start=(end+508)%512
         def list strip=start<end ? slice(points,start,end+1) : slice(points,start,512)+slice(points,0,end+1)
         tail+=a.group(a.trace(strip,1.0,sky,5.0),0,0,1,0,1.0-float(j)/12.0)
      }
      body+=a.group(tail+a.dot(points[head],11.0,"#231a3a")+a.dot(points[head],7.0,white),0,0,1,0,light)
      def p=curve[head]
      def f64 vx=float(p[0]),vy=float(p[1])
      body+=a.group(text(f"x  {vx:.3f}",left,638,22,violet)+text(f"y  {vy:.3f}",left+201,638,22,sky)+text("512 pts",1222,638,22,quiet),0,0,1,0,ease((fold-0.58)/0.42))
   }
   body
}

fn shot(f64 t) str {
   prepare()
   def focus=a.keyframes([[0,0],[1.2,4],[3.5,4],[4.0,2],[6.68,2],[7.12,4],[9.9,4],[10.4,8],[14.0,8],[14.5,7]],t)
   def str code=source.draw(example,focus,t/1.35,27,614.0,true)
   def str art=heading(t)+a.group(code,102,220)+signals(t)
   a.frame(a.group(art,0,0,1,0,ease(t*3.0)*ease((18.0-t)*3.0)),1440,720,"#000000")
}

fn render(str dir) int {
   a.frames_dir(dir)
   for i in range(FRAMES) { _=a.write_frame(dir,i,shot(float(i)/30.0)) }
   FRAMES
}

#main {
   def str dir=a.slide_dir("pipeline")
   print("pipeline",render(dir),dir)
}
