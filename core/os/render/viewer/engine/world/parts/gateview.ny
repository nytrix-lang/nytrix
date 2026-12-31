;; Shared between the game and the standalone WebGL renderer fixture.
module core.os.render.viewer.engine.world.parts.gateview(create,animate,window,COUNT,RADIUS,SPRING)
use core
use core.math (sin,cos,abs)
use core.os.render.viewer.base.shared (VERTEX_STRIDE,store_vertex64_typed,OFF_U2,OFF_V2)

def f64 RADIUS=1.05
def f64 SPRING=2.0
def int SEGMENTS=32
def int COUNT=(SEGMENTS+3)*3

fn _rim(int i,f64 r,f64 foot,bool square) list {
   ;; The opening's outline: a round arch, or the square around it for a
   ;; frame made of cubes. Segments 8 and 24 land on the square's corners.
   if i>SEGMENTS { return [i==SEGMENTS+1 ? -r : r,foot] }
   def f64 a=3.14159265358979*float(i)/float(SEGMENTS),c=cos(a),s=sin(a)
   def f64 k=square ? r/(abs(c)>s ? abs(c) : s) : r
   [c*k,SPRING+s*k]
}

fn animate(ptr buffer,f64 seconds,f64 fade) {
   "Give a veil its clock and how far it has dissolved, 0 to 1."
   for i in range(COUNT) {
      store32_f32(buffer,seconds,i*VERTEX_STRIDE+OFF_U2)
      store32_f32(buffer,fade,i*VERTEX_STRIDE+OFF_V2)
   }
}

fn create(int destination,bool square=false) ptr {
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
      def list at=_rim(i,r,-0.12,square)
      def f64 u=float(at[0]),v=float(at[1])
      store_vertex64_typed(buffer,3*i,0.0,1.5,0.0,band,1.5,tint)
      store_vertex64_typed(buffer,3*i+1,x,y,0.0,band+x,y,tint)
      store_vertex64_typed(buffer,3*i+2,u,v,0.0,band+u,v,tint)
      x=u y=v
   }
   buffer
}

;; Band ten addresses a captured destination. Use a constant texture index
;; over the fan. Fragment coordinates supply perspective-correct screen UV.
fn window(bool arch,int tex,bool square=false) ptr {
   if tex<0 || tex>=1024 { return 0 }
   def ptr buffer=zalloc(COUNT*VERTEX_STRIDE)
   if !buffer { return 0 }
   def f64 r=arch ? (square ? RADIUS+0.03 : RADIUS) : 0.565
   mut f64 x=r,y=0.0
   for i in range(COUNT/3) {
      def f64 a=6.28318530717959*float(i+1)/float(COUNT/3)
      def list at=arch ? _rim(i,r,0.0,square) : [cos(a)*r,sin(a)*1.025]
      def f64 u=float(at[0]),v=float(at[1])
      def f64 z=arch ? 0.0 : 0.009
      store_vertex64_typed(buffer,3*i,0.0,arch ? 1.5 : 0.0,z,80.0,float(tex),0xffffffff)
      store_vertex64_typed(buffer,3*i+1,x,y,z,80.0,float(tex),0xffffffff)
      store_vertex64_typed(buffer,3*i+2,u,v,z,80.0,float(tex),0xffffffff)
      x=u y=v
   }
   buffer
}
