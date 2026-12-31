;; Wireframe mesh and Studio feature artwork for the presentation film.
module core.os.render.viewer.film.mesh(FRAMES, TOUR_FRAMES, shot, render)
use core
use core.common as cm
use core.math (sin,cos)
use core.os.render.viewer.film.presentation as a
use core.os.render.viewer.film.codefilm as source
use core.math.parse.3d.gltf.loft as loft
use core.str (join)

def int FRAMES=120
def int TOUR_FRAMES=240
def cyan="#b6a0ff",ice="#f5f5f6",violet="#8ccfff"
def mono="ProFontWindows, JetBrainsMono Nerd Font, monospace"
mut dict timeline_cache={}

fn _timeline() dict {
   if timeline_cache.len>0 { return timeline_cache["timeline"] }
   def scene=a.scene()
   a.play(scene,[["rings",2.0],["turn",4.0,"linear"],["code",0.6,"out"]])
   a.play(scene,[["studio",4.0,"linear"],["studioLabel",0.65,"out"]])
   timeline_cache["timeline"]=scene
   scene
}

mut dict mesh_cache={}

fn _mesh() dict {
   if mesh_cache.len>0 { return mesh_cache["mesh"] }
   def prepared=source.prepare("def mesh = loft.shell(\n    sections, [], 24\n)")
   mesh_cache["mesh"]=prepared
   prepared
}

fn caption(str index,str title,str detail,f64 u) str {
   def str bar="<path d='M0 -10H31L21 6H-10Z M37 -10H47L37 6H27Z' fill='"+cyan+"'/>"
   a.group(bar+a.label(index,60,4,15,cyan,600,mono)+
      a.label(title,0,60,38,ice,700)+a.label(detail,0,98,19,"#d6d3e6",400),
      64.0,500.0+25.0*(1.0-u),1.0,0.0,u)
}

fn fade() str {
   "<defs><linearGradient id='shade' x2='0' y2='1'><stop offset='0' stop-color='#000000' stop-opacity='0'/><stop offset='0.7' stop-color='#000000' stop-opacity='0.8'/><stop offset='1' stop-color='#000000' stop-opacity='0.98'/></linearGradient><linearGradient id='scrim' x2='1' y2='0'><stop offset='0' stop-color='#000000' stop-opacity='0.96'/><stop offset='0.5' stop-color='#000000' stop-opacity='0.78'/><stop offset='1' stop-color='#000000' stop-opacity='0'/></linearGradient></defs><rect y='310' width='1280' height='410' fill='url(#shade)'/><rect y='360' width='1280' height='360' fill='url(#scrim)'/>"
}

fn wire(f64 draw,f64 rotation) str {
   ;; Project actual generated vertices. Change the profile as the camera turns.
   mut list sections=[]
   for j in range(19) {
      def f64 z=float(j-9)*22.0,r=121.0+43.0*cos(z*0.024+rotation)
      sections=sections.append([z,r,r,26.0*sin(z*0.02+rotation),0.0])
   }
   def mesh=loft.shell(sections,[],24)
   def p=mesh["positions"]
   mut list lines=[],rows=[]
   for j in range(19) {
      mut list row=[]
      for i in range(25) {
         def int k=3*(j*25+i)
         def f64 x=float(p[k]),y=float(p[k+1]),z=float(p[k+2])
         row=row.append([x,-z,y])
      }
      row=a.project(row,rotation,0.48+0.18*sin(rotation),1000.0,1100.0)
      rows=rows.append(row)
      lines=lines.append(a.trace(row,draw*2.0-float(j)/19.0,j%3==0 ? cyan : "#594a88",j%3==0 ? 2.8 : 1.5))
   }
   for i in range(24) {
      mut list col=[]
      for row in rows { col=col.append(row[i]) }
      lines=lines.append(a.trace(col,draw,violet,1.25))
   }
   def f64 active=18.0*a.ease("smooth",(rotation-0.8)/3.2)
   def int band=int(active)
   def row_a=rows[band],row_b=rows[min(18,band+1)]
   mut list slice=[]
   for k in range(row_a.len) {
      slice=slice.append([a.mix(row_a[k][0],row_b[k][0],active-float(band)),a.mix(row_a[k][1],row_b[k][1],active-float(band))])
   }
   def str highlight=a.trace(slice,draw,"#f5f5f6",3.4)
   a.group(join(lines,"")+highlight,918.0,351.0,1.0,-18.0+4.0*sin(rotation))
}

fn tools(int tick) str {
   def timeline=_timeline()
   def f64 t=float(tick)/30.0
   if tick<120 {
      def f64 turn=a.progress(timeline,"turn",t)
      def f64 reveal=a.progress(timeline,"code",t)
      def f64 focus=a.keyframes([[0,0],[0.68,0],[1.04,1],[2.50,1],[2.92,2],[3.6,2]],t)
      def str code=a.group(source.draw(_mesh(),focus,reveal,25,458.0),83.0,333.0)+
      a.label("19 sections   ×   24 sides",66,603,21,violet,500,mono)
      def geometry=wire(a.progress(timeline,"rings",t),turn*4.0)
      return source.study("01","Wireframe","Loft a shell through a set of rings.",code,geometry,reveal)
   }
   def str shot=a.picture("editor.png",0,0,1280,720)
   shot+fade()+caption("02 / STUDIO","Portal ring",
      "Effects Hall / Scene hierarchy and material inspector",a.progress(timeline,"studioLabel",t))
}

fn shot(int tick) str { a.frame(tools(tick),1280,720,"#000000") }

fn render(str dir,bool tour=false) int {
   def int frames=tour ? TOUR_FRAMES : FRAMES
   a.frames_dir(dir)
   for i in range(frames) { _=a.write_frame(dir,i,shot(i)) }
   frames
}

#main {
   def str dir=a.slide_dir("mesh")
   def bool tour=cm.env_trim("NY_TOUR")=="1"
   print("mesh",render(dir,tour),dir)
}
