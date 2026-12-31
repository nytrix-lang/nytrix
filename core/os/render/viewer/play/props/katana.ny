;; Guard at the origin. The edge faces -Y, the blade runs along -Z.
module core.os.render.viewer.play.props.katana(create)
use core
use core.os.render.viewer.graphics.geometry.kit as kit
use core.os.render.viewer.play.props.draft as draft
use core.math (cos,sin)

;; Cross sections in the guard plane, ordered from spine to cutting edge.
;; The ridge, bevel and edge meet at the same vertices on both faces.
fn _section(f64 distance,f64 back,f64 width,f64 thick) list {
   def f64 z= -distance
   [[0,back,z],[thick,back-0.18*width,z],[0.68*thick,back-0.71*width,z],
      [0,back-width,z],[-0.68*thick,back-0.71*width,z],[-thick,back-0.18*width,z]]
}

fn _blade(dict k) {
   mut list a=_section(24.0,16.0,33.0,4.0)
   for i in range(1,21) {
      def f64 t=float(i)/20.0
      def b=_section(24.0+698.0*t,16.0+52.0*t*t,33.0-9.0*t,4.0-1.3*t)
      for j in range(6) {
         def int n=(j+1)%6
         draft.face(k,[1,2,3,3,2,1][j],[a[j],a[n],b[n],b[j]])
      }
      a=b
   }
   for j in range(6) { draft.face(k,j==0 || j==5 ? 2 : 3,[a[j],a[(j+1)%6],[0,75,-768]]) }
}

fn _oval(f64 x,f64 y) list {
   mut list points=[]
   for i in range(24) {
      def f64 t=float(i)*0.261799387799
      points=points.append([y*cos(t),x*sin(t)])
   }
   points
}

fn create() dict {
   def ctx=draft.begin("Katana",[draft.paint("Silk",27,35,51,0.05,0.68),draft.paint("Blue steel",66,80,99,0.8,0.32),
         draft.paint("Polish",167,191,211,0.76,0.26),draft.paint("Edge",240,248,255,0.63,0.18),draft.paint("Brass",232,158,62,0.74,0.31)])
   def k=kit.create(5,1800,3900),fr=draft.along()
   _blade(k)
   draft.loft(k,4,[draft.place(fr,draft.oct(0,0,20,8,4),4.0),draft.place(fr,draft.oct(0,0,17,5,3),28.0)])
   draft.prism(k,4,fr,_oval(33.0,44.0),-3.0,3.0)
   draft.prism(k,1,fr,_oval(30.0,41.0),-4.0,4.0)
   draft.prism(k,4,fr,_oval(16.0,21.0),-14.0,-4.0)
   draft.prism(k,0,fr,_oval(14.5,19.5),-255.0,-14.0)
   ;; The open diamonds between the silk wraps show the inlaid grip.
   for s in [-1.0,1.0] {
      def side=draft.frame([14.6*s,0,0],[0,1,0],[0,0,s])
      for i in range(12) {
         def f64 h=s*(25.0+20.0*float(i))
         draft.face(k,4,draft.place(side,[[0,h-7.5],[5,h],[0,h+7.5],[-5,h]]))
      }
   }
   draft.prism(k,4,fr,_oval(15.5,20.5),-261.0,-255.0)
   draft.loft(k,1,[draft.place(fr,_oval(12.0,17.0),-272.0),draft.place(fr,_oval(15.5,20.5),-261.0)])
   _=kit.still(k,ctx,"Katana")
   ctx
}
