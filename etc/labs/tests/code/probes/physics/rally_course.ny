use core
use core.math (abs)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh (read_f,write_f)
use core.math.physics.trace as cast
use core.os.render.viewer.play.museum.track as course
use core.os.render.viewer.engine.world.car.carview as view
use core.os.render.viewer.engine.world.car.carfx as fx
use core.os (ticks)

fn surface(ptr q,f64 x,f64 z) f64 {
   assert(cast.ray(q,course.tree(),x,1.0,z,0.0,-2.0,0.0) && cast.owner(q)==course.ROAD,"paved drive")
   1.0-2.0*cast.fraction(q)
}

fn seams(ptr q) {
   assert(float(abs(surface(q,-68.6,-180.0)-0.024))<0.0001,"sky approach apron")
   for lane in [0,1,2,3,4,5,7,8] {
      def f64 z=float(course.lane_spot(lane)[1])
      for x in [-246.0,-298.0] {
         assert(float(abs(surface(q,float(x)-0.001,z)-surface(q,float(x)+0.001,z)))<0.0001,"flush proving lane")
      }
   }
   def f64 z=course.jump_z(0)
   assert(float(abs(surface(q,-112.001,z)-surface(q,-111.999,z)))<0.0001,"flush launch")
}

fn wheel_pose(ptr v) {
   view.frame(v)
   for i in range(4) {
      def int w=car.wheel(i)
      if read_f(v,w+8)<0.5 { continue }
      def f64 x=(i%2==0 ? 1.0 : -1.0)*read_f(v,i<2 ? spec.TRACK_F : spec.TRACK_R)
      def hub=view.point_out(x,car.mount(v)-read_f(v,w+27),read_f(v,i<2 ? spec.BASE_F : spec.BASE_R))
      mut f64 gap= -car.radius(v,i)
      for k in range(3) { gap+=(float(hub[k])-read_f(v,w+9+k))*read_f(v,w+12+k) }
      assert(float(abs(gap))<0.001,"displayed tread follows the contact plane")
   }
}

fn stunt(ptr v,ptr q,int lane) {
   def bool sky=lane==6
   if sky {
      def at=course.sky_spot()
      car.place(v,float(at[0]),read_f(v,spec.HEIGHT)+0.02,float(at[1]),float(at[2]))
   } else { car.place(v,-41.0,read_f(v,spec.HEIGHT)+0.008,course.jump_z(lane),270.0) }
   mut f64 top=0.0,flight=0.0
   for i in range(4800) {
      def f64 gas=sky && car.speed(v)>19.0 ? 0.0 : 1.0
      car.drive(v,0.0,gas,0.0,0.0,0.0)
      _=car.advance(v,q,course.tree(),car.STEP)
      if lane==0 && flight==0.0 { wheel_pose(v) }
      if read_f(v,1)>top { top=read_f(v,1) }
      if car.airborne(v)>flight { flight=car.airborne(v) }
      if sky && read_f(v,2)< -322.0 { break }
      if !sky && flight>0.4 && car.grounded(v) { break }
   }
   if sky {
      assert(flight<0.02 && read_f(v,2)< -322.0 && car.grounded(v) && read_f(v,1)>course.altitude(),"ramp joins sky deck")
   } else {
      assert(flight>2.0 && top>12.0 && car.grounded(v) && read_f(v,1)>0.0,"clear lip and land")
   }
   print("lane",lane,"height",top,"flight",flight,"xyz",read_f(v,0),read_f(v,1),read_f(v,2),"up",car.upright(v))
}

fn sky_deck(ptr q) {
   def ptr t=course.tree()
   def f64 x=float(course.sky_spot()[0]),h=course.altitude()
   ;; Along the approach, through the fork, and beyond the start line.
   for i in range(84) {
      def f64 z= -260.25-float(i)
      assert(cast.ray(q,t,x,h+1.0,z,0.0,-2.0,0.0) && cast.owner(q)==course.ROAD && float(abs(cast.fraction(q)-0.5))<0.001,"continuous road across sky merge")
      assert(cast.ray(q,t,x+2.0,h-2.0,z,0.0,2.0,0.0) && cast.owner(q)!=course.ROAD && cast.normal(q,1)< -0.99 && cast.fraction(q)<0.80,"solid underside")
   }
   ;; Probe the elevated hairpin, well beyond the straight. Its crest
   ;; stands six metres above the start, between two pier stations.
   def f64 r=39.0+float((course.variant()*11)%24),run=132.0+float((course.variant()*17)%47)
   def f64 turn_x=x-r,turn_z= -300.0-run-r
   assert(cast.ray(q,t,turn_x,h+7.0,turn_z,0.0,-2.0,0.0) && cast.owner(q)==course.ROAD,"hairpin driving surface")
   assert(cast.ray(q,t,turn_x,h+4.0,turn_z,0.0,2.0,0.0) && cast.owner(q)!=course.ROAD && cast.normal(q,1)< -0.99,"hairpin underside")
   assert(cast.ray(q,t,x,h+0.4,-279.5,8.0,0.0,0.0),"outside rail continues through merge")
   assert(!cast.ray(q,t,x,h+0.4,-279.5,-7.0,0.0,0.0),"clear return lane")
   assert(cast.ray(q,t,x,h+0.4,-260.25,-7.0,0.0,0.0),"inside rail before merge")
}

#main {
   course.prepare(false)
   def ptr v=car.create(),q=cast.query()
   seams(q)
   sky_deck(q)
   def at=course.SPAWN()
   assert(v && course.length()>900.0,"course built")
   car.place(v,float(at[0]),read_f(v,spec.HEIGHT)+0.04,float(at[1]),float(at[2]))
   car.drive(v,0.0,1.0,0.0,0.0,0.0)
   def start=ticks()
   for i in range(900) { _=car.advance(v,q,course.tree(),car.STEP) }
   print("course_m",course.length(),"pit_run",read_f(v,0),read_f(v,1),read_f(v,2),"mps",car.speed(v),"wheels",car.wheels_down(v),"step_us",float(ticks()-start)/900000.0)
   assert(read_f(v,2)<float(at[1])-40.0 && car.wheels_down(v)==4,"course")
   for i in range(7) { stunt(v,q,i) }
   def ptr truck=car.create(spec.load("etc/assets/models/vehicles/monster.json"))
   assert(truck,"truck preset")
   assert(fx.limiter(truck)==0.0,"no limiter at idle")
   write_f(truck,car.ENG_OMEGA,read_f(truck,spec.REDLINE))
   assert(fx.limiter(truck)>0.99,"limiter at rated redline")
   for lane in range(7) { stunt(truck,q,lane) }
   assert(course.button_near(-32.5,0.18,-53.0) && !course.button_near(-29.0,0.18,-50.0),"button reach")
   def old=course.length()
   course.regenerate(false)
   sky_deck(q)
   assert(old!=course.length() && course.variant()==1,"new course")
   print("regenerated",course.length())
   stunt(v,q,6)
   stunt(truck,q,6)
   car.destroy(truck) car.destroy(v) free(q) course.release()
}
