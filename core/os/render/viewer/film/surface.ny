;; The capture and its overlay share one index range. frame.ny also checks
;; each range against the Vulkan backend after submission.
module core.os.render.viewer.film.surface(FRAMES,RINGS,SIDES,strips,view,render)
use core
use core.os.render.viewer.film.presentation as a

def int FRAMES=450,RINGS=384,SIDES=48
def face="ProFontWindows, Inter, sans-serif"
def ink="#b6a0ff"

fn strips(int i) int { 1+int(float(RINGS-1)*a.ease("smooth",float(i)/125.0)) }

fn view(int i) int { i>=150 && i<300 ? 1 : 0 }

fn shot(int i) str {
   def int phase=i/150
   def f64 t=float(i%150)/30.0
   def f64 enter=a.ease("out",t*2.7),leave=a.ease("smooth",(5.0-t)*3.2)
   def int count=strips(i),tris=count*SIDES*2
   def titles=["A surface","Direction","Light"]
   def captions=["Join rings along the curve.","Colour shows which way it faces.","Draw the knot in one call."]
   mut list rows=[["Rings drawn",to_str(count)+" / "+to_str(RINGS)],["Samples per ring",to_str(SIDES)],["Triangles",to_str(tris)]]
   if phase==1 { rows=[["View","Normals"],["Space","World"],["Channels","X   Y   Z"]] }
   if phase==2 { rows=[["Vertices",to_str(RINGS*SIDES)],["Indices",to_str(tris*3)],["Draw calls","1"]] }
   def tag=a.label("NYTRIX   /   0"+to_str(phase+2),0,0,23,ink,600,face)
   def title=a.label(titles[phase],-2,70,48,"#fafafa",700,face)
   def line=a.label(captions[phase],0,119,25,"#c9c7d6",450,face)
   def rule=a.trace([[0,161],[400,161]],enter,"#43404d",1.5)+a.trace([[0,161],[400,161]],float(count)/float(RINGS),ink,2.4)
   mut str dump=""
   mut int y=213
   for pair in rows {
      dump+=a.label(pair[0],0,y,26,"#acaebd",500,face)+a.label(pair[1],276,y,26,"#efeff6",500,face)
      y+=44
   }
   def f64 show=a.ease("smooth",(t-0.18)*2.5)
   def content=a.group(tag+title+line+rule,0,10.0*(1.0-enter),1.0,0.0,enter)+a.group(dump,0,12.0*(1.0-show),1.0,0.0,show)
   a.frame(a.group(content,104,210,1,0,leave),1440,720,"none")
}

fn render(str dir) int {
   a.frames_dir(dir)
   for i in range(FRAMES) { _=a.write_frame(dir,i,shot(i)) }
   FRAMES
}
