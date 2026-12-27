;; Shared between the game and the standalone WebGL renderer fixture.
module core.os.render.viewer.engine.world.gateview(create,window,COUNT,RADIUS,SPRING)
use core
use core.math (sin,cos)
use core.os.render.viewer.shared (VERTEX_STRIDE,store_vertex64_typed)

def f64 RADIUS=1.05
def f64 SPRING=2.0
def int SEGMENTS=32
def int COUNT=(SEGMENTS+3)*3

fn create(int destination) ptr {
   "One two-sided triangle fan. The caller owns the returned vertex storage."
   if destination<0 || destination>1 { return 0 }
   def ptr buffer=zalloc(COUNT*VERTEX_STRIDE)
   if !buffer { return 0 }
   ;; Bands 8 and 9 of the effect shader carry local metre coordinates.
   ;; Tuck the edge under the irregular stone to avoid daylight cracks.
   def f64 r=RADIUS+0.066,band=64.0+8.0*float(destination)
   def int tint=destination==0 ? 0xff465509 : 0xff0e3759
   mut f64 x=r,y= -0.12
   for i in range(SEGMENTS+3) {
      def f64 angle=3.14159265358979*float(i)/float(SEGMENTS)
      def f64 u=i>SEGMENTS ? (i==SEGMENTS+1 ? -r : r) : cos(angle)*r
      def f64 v=i>SEGMENTS ? -0.12 : SPRING+sin(angle)*r
      store_vertex64_typed(buffer,3*i,0.0,1.5,0.0,band,1.5,tint)
      store_vertex64_typed(buffer,3*i+1,x,y,0.0,band+x,y,tint)
      store_vertex64_typed(buffer,3*i+2,u,v,0.0,band+u,v,tint)
      x=u y=v
   }
   buffer
}

;; Band ten addresses a captured destination. Use a constant texture index
;; over the fan. Fragment coordinates supply perspective-correct screen UV.
fn window(bool arch,int tex) ptr {
   if tex<0 || tex>=1024 { return 0 }
   def ptr buffer=zalloc(COUNT*VERTEX_STRIDE)
   if !buffer { return 0 }
   def f64 r=arch ? RADIUS : 0.565
   mut f64 x=r,y=0.0
   for i in range(COUNT/3) {
      def f64 a=arch ? 3.14159265358979*float(i)/float(SEGMENTS) : 6.28318530717959*float(i+1)/float(COUNT/3)
      def f64 u=arch && i>SEGMENTS ? (i==SEGMENTS+1 ? -r : r) : cos(a)*r
      def f64 v=arch ? (i>SEGMENTS ? 0.0 : SPRING+sin(a)*r) : sin(a)*1.025
      def f64 z=arch ? 0.0 : 0.009
      store_vertex64_typed(buffer,3*i,0.0,arch ? 1.5 : 0.0,z,80.0,float(tex),0xffffffff)
      store_vertex64_typed(buffer,3*i+1,x,y,z,80.0,float(tex),0xffffffff)
      store_vertex64_typed(buffer,3*i+2,u,v,z,80.0,float(tex),0xffffffff)
      x=u y=v
   }
   buffer
}
