use core
use core.math.physics.trace as cast
use core.math.physics.vehicle as car
use core.os.render.viewer.play.museum.smash as props
use core.math.physics.character as mover
use core.os.render.viewer.play.museum.track as course

fn main() int {
   course.prepare(false)
   def ptr t=course.tree(),q=cast.query()
   mut int stuck=0,all=0
   for y0 in [0.188001,0.18,0.12,0.04,-0.07] {
      for x0 in [98.0,112.0,118.0,155.0,194.0,215.0] {
         mut f64 x=float(x0)
         mut f64 y=float(y0)
         def body={"x":x,"y":y,"z":2.0,"vy":0.0}
         _=course.restore_street(body,q)
         y=float(body["y"])
         for i in range(500) {
            _=mover.move(q,t,x,y,2.0,0.08,-0.002,0.0,0.18,1.42,0.26)
            x=cast.position(q,0) y=cast.position(q,1)
         }
         assert(x>float(x0)+39.99 && y>0.18,"street walk from a recessed bed")
      }
   }
   for j in range(4) {
      for i in range(5) {
         for k in range(19) {
            def f64 x=136.0+36.0*float(i)+float(k-9)
            def f64 z0= -69.0+36.0*float(j)
            mut f64 z=z0,y=0.188001
            for h in range(71) {
               _=mover.move(q,t,x,y,z,0.0,-0.002,0.08,0.18,1.42,0.26)
               z=cast.position(q,2) y=cast.position(q,1)
            }
            all+=1
            if z<z0+5.67 || y<0.319 {if stuck<8 {print("curb",x,z0,z,y)} stuck+=1}
         }
      }
   }
   assert(stuck==0 && all==380,"walk the city kerbs")
   def ptr v=car.create()
   car.place(v,90.0,0.6,2.0,0.0)
   props.prepare([["block",119.0,0.358,2.0],["block",119.0,0.358,3.41]],false)
   ;; A gentle hit on the long axis must reach the next block before
   ;; the two centres are one sphere diameter apart.
   props.strike({"slot":0},[119.0,0.358,2.0],[0.0,0.0,1.0],32.0)
   for i in range(30) { _=props.step(v,q,t,1.0/60.0) }
   print("blocks",props.spot(0,2),props.spot(1,2))
   assert(props.spot(1,2)>3.44 && props.spot(1,2)-props.spot(0,2)>1.38,"long block contact")
   props.reset([["barrel",119.0,0.448,2.0],["barrel",119.0,1.329,2.0]])
   props.strike({"slot":props.SLOT},[119.0,1.329,2.0],[0.0,-1.0,0.0],4.0)
   for i in range(120) { _=props.step(v,q,t,1.0/60.0) }
   print("drums",props.spot(0,1),props.spot(1,1))
   assert(props.spot(1,1)-props.spot(0,1)>0.87,"barrels rest on their lids")
   props.release()
   car.destroy(v)
   free(q)
   course.release()
   print("ROAD-CONTACTS-OK")
   0
}
