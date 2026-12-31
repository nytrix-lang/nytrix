;; Four uses of the standard library, each tied to its Nytrix source.
module core.os.render.viewer.film.stack(FRAMES, layers, shot, render)
use core
use core.os (file_exists)
use core.str (join)
use core.math (cos,sin)
use core.os.render.viewer.film.presentation as a

def int FRAMES=240
def list layers=[
   ["Text processing","str.ny","#b6a0ff","#181426"],
   ["Data analysis","math/stat.ny","#b6a0ff","#201933"],
   ["File handling","os/fs.ny","#b6a0ff","#251d42"],
   ["2D and 3D graphics","os/render/mod.ny","#b6a0ff","#30264a"]
]

def mono="ProFontWindows, JetBrainsMono Nerd Font, monospace",ui="ProFontWindows, Inter, sans-serif"
def square=[[-1,0,-1],[1,0,-1],[1,0,1],[-1,0,1],[-1,0,-1]]

fn polygon(list pts,str ink,str fill) str {
   mut list coords=[]
   for p in pts { coords=coords.append(f"{p[0]:.2f},{p[1]:.2f}") }
   "<polygon points='"+join(coords," ")+"' stroke-width='1.5' stroke='"+ink+"' fill='"+fill+"'/>"
}

fn layer(int i,f64 t) str {
   def row=layers[i]
   def str ink=row[2],fill=row[3]
   def f64 u=t-0.42-0.81*float(i)
   def f64 enter=a.ease("out",u/0.8),lift=a.ease("smooth",u/0.93)
   def f64 yaw=0.52+0.058*t+0.12*(1.0-enter)
   def f64 height=527.0-float(i)*88.0-46.0*(1.0-enter)
   def face=a.project(square,yaw,0.44,12,1570)
   mut str walls=""
   for j in [2,3] {
      def p=face[j],q=face[j+1]
      walls+=polygon([p,q,[q[0],float(q[1])+15.0],[p[0],float(p[1])+15.0]],fill,"#0a0a13")
   }
   mut str grid=""
   for n in range(-3,4) {
      def f64 x=float(n)*0.25
      grid+=a.trace(a.project([[x,0,-1],[x,0,1]],yaw,0.44,12,1570),1.0,ink,1.0)
      grid+=a.trace(a.project([[-1,0,x],[1,0,x]],yaw,0.44,12,1570),1.0,ink,1.0)
   }
   def str plate=walls+polygon(face,ink,fill)+a.group(grid,0,0,1,0,0.20)+a.trace(face,enter,ink,2.1)
   def tip=face[2]
   def f64 x=342.0+float(tip[0]),y=height+float(tip[1])
   def str line=a.trace([[x,y],[610,y],[641,height],[696,height]],lift,ink,1.6)+a.dot([x,y],4.8,ink)
   def str title=a.label(row[0],0,0,36,ink,650,ui)+a.label("core/"+row[1],1,35,25,"#c6c6d1",500,mono)
   a.group(plate,342,height,1,0,enter)+a.group(line,0,0,1,0,enter)+a.group(title,722.0+22.0*(1.0-lift),height,1,0,lift)
}

fn shot(f64 t) str {
   def f64 u=a.ease("out",t*1.6)
   def str heading=a.label("A rich standard library",64,87,49,"#f5f5f6",700,ui)
   def str sub=a.label("The core libraries are written in Nytrix.",66,135,28,"#d6d3e6",500,ui)
   def f64 reveal=a.ease("smooth",(t-0.44)/0.55)
   mut str art=a.group(heading,0,16.0*(1.0-u),1,0,u)+
   a.group(sub,0,10.0*(1.0-reveal),1,0,reveal)
   for i in range(4) { art+=layer(i,t) }
   a.frame(a.group(art,80,0,1,0,a.ease("smooth",(8.0-t)*2.65)),1440,720,"#000000")
}

fn render(str dir) int {
   a.frames_dir(dir)
   for row in layers {
      def result=file_exists("core/"+row[1])
      assert(result,"missing source core/"+row[1])
   }
   for i in range(FRAMES) { _=a.write_frame(dir,i,shot(float(i)/30.0)) }
   FRAMES
}

#main {
   def str dir=a.slide_dir("stack")
   print("stack",render(dir),dir)
}
