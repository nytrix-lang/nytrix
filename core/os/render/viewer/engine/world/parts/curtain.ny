;; A breakaway sheet between two climbing poles. Each vertex is shared
;; by its neighbouring panels. Never draw across a broken edge.
module core.os.render.viewer.engine.world.parts.curtain(create,advance,draw)
use core
use core.math (sin)
use core.math.physics.soft as xp
use core.os.render.viewer.engine.world.parts.solid as solid

def int W=15
def int H=12
def int V=(W-1)*H
def int D=V+W*(H-1)

fn create(f64 x,f64 z) ptr {
   def ptr p=xp.create(W*H,D+(W-1)*(H-1))
   if !p { return 0 }
   for i in range(W*H) {
      def int a=i%W,b=i/W
      _=xp.node(p,i,x+0.20*float(a),2.48-0.20*float(b),z,b==0 && (a==0 || a==W-1) ? 0.0 : 1.0)
   }
   for i in range(W*H) {
      if i%W!=W-1 { _=xp.link(p,i,i+1,0.000006,i<W ? 0.0 : 1.65) }
   }
   for i in range(W*(H-1)) { _=xp.link(p,i,i+W,0.000006,1.65) }
   for i in range(W*(H-1)) {
      if i%W!=W-1 { _=xp.link(p,i,i+W+1,0.00002,1.50) }
   }
   p
}

fn advance(ptr p,f64 x,f64 y,f64 z,f64 clock) {
   _=xp.step(p,1.0/90.0,6,0.0,-9.81,0.8*sin(clock*2.7),0.11,x,y+1.15,z,0.48)
}

fn _vertex(ptr p,int i,int ink) {
   solid.vertex(xp.position(p,i,0),xp.position(p,i,1),xp.position(p,i,2),ink)
}

fn draw(ptr p) {
   if !p { return }
   mut int j=0
   while j<(W-1)*(H-1) {
      def int row=j/(W-1),i=j+row
      if xp.intact(p,D+j) {
         def int ink=(row+j%(W-1))%2==0 ? 0xff3983eb : 0xffc7e9ef
         if xp.intact(p,j) && xp.intact(p,V+i+1) {
            _vertex(p,i,ink) _vertex(p,i+1,ink) _vertex(p,i+W+1,ink)
            _vertex(p,i,ink) _vertex(p,i+W+1,ink) _vertex(p,i+1,ink)
         }
         if xp.intact(p,V+i) && xp.intact(p,j+W-1) {
            _vertex(p,i,ink) _vertex(p,i+W+1,ink) _vertex(p,i+W,ink)
            _vertex(p,i,ink) _vertex(p,i+W,ink) _vertex(p,i+W+1,ink)
         }
      }
      j+=1
   }
}
