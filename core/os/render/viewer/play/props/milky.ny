;; A spotted calf in glazed porcelain. All dimensions in millimetres.
module core.os.render.viewer.play.props.milky(create)
use core
use core.math (cos,sin)
use core.os.render.viewer.graphics.geometry.kit as kit
use core.os.render.viewer.graphics.geometry.vector as v
use core.os.render.viewer.play.props.draft as draft

;; Smooth ovals with normals corrected for the axis lengths.
fn _oval(dict k,int f,list centre,list radius,int steps=16) {
   def f64 x=radius[0],y=radius[1],z=radius[2]
   mut int first=0
   for j in range(steps/2+1) {
      def f64 a=6.28318530718*float(j)/float(steps)
      for i in range(steps) {
         def f64 b=6.28318530718*float(i)/float(steps)
         def f64 u=sin(a)*cos(b),w=sin(a)*sin(b),h=cos(a)
         def int id=kit.point(k,f,v.vadd(centre,[x*u,y*h,z*w]),v.vunit([u/x,h/y,w/z]))
         if i==0 && j==0 { first=id }
      }
   }
   for j in range(steps/2) {
      for i in range(steps) {
         def int p=first+j*steps+i,q=first+j*steps+(i+1)%steps
         if j>0 { kit.triangle(k,f,p,q,p+steps) }
         if j+1<steps/2 { kit.triangle(k,f,q,q+steps,p+steps) }
      }
   }
}

fn create() dict {
   def ctx=draft.begin("Milky",[draft.paint("Porcelain",251,241,218,0.02,0.30),draft.paint("Ink",44,42,52,0.04,0.29),
         draft.paint("Blush",231,133,126),draft.paint("Horn",237,184,102),draft.paint("Bell",245,162,43,0.65,0.25)])
   def k=kit.create(5,6500,31000)
   _oval(k,0,[0,690,-70],[380,445,585],32)
   _oval(k,1,[-35,759,-365],[334,365,301],24)
   _oval(k,1,[293,733,-47],[105,174,183])
   _oval(k,1,[-297,662,-182],[104,135,138])
   kit.cable(k,1,[0,802,-585],[166,68,-164],[230,442,-704],18.0)
   _oval(k,1,[230,408,-704],[44,85,42])
   kit.rod(k,2,[0,892,325],[0,960,325],249.0,28)
   kit.turn(k,4,[0,802,558],[0,1,0],[[0,0],[69,0],[49,47],[42,78],[0,89]],20)
   _oval(k,0,[0,1110,407],[367,335,329],32)
   _oval(k,1,[-156,1198,580],[166,187,131],24)
   _oval(k,2,[0,981,659],[277,148,142],24)
   for right in [false,true] {
      kit.mirror(k,right)
      for z in [-385.0,242.0] {
         _oval(k,0,[217,318,z],[107,264,120])
         kit.turn(k,1,[217,0,z],[0,1,0],[[0,0],[103,0],[110,18],[95,128],[0,128]],20)
      }
      _oval(k,1,[353,1250,396],[165,81,91])
      _oval(k,2,[383,1246,450],[103,52,42])
      kit.turn(k,3,[205,1345,376],[0.36,1,0],[[0,0],[67,0],[53,88],[21,158],[0,172]],16)
      _oval(k,1,[150,1156,706],[39,55,33])
      _oval(k,0,[160,1175,734],[11,14,9],12)
      _oval(k,1,[103,1002,791],[31,22,10],12)
   }
   _=kit.still(k,ctx,"Milky")
   ctx
}
