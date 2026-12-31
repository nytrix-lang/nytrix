;; Pure pursuit driver for the banked Museum road, including vertical loops.
module core.os.render.viewer.play.museum.pilot(drive)
use core
use core.math (abs)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh (low,high,read_f)
use core.math.nav.steer as nav
use core.os.render.viewer.play.museum.track as course

fn drive(ptr v,ptr out) bool {
   if !out { return false }
   def f64 share=course.along(read_f(v,0),read_f(v,1),read_f(v,2))
   if share<0.0 { return false }
   def f64 speed=car.speed(v)
   ;; Keep the high-clearance truck on the centre line at the loop entry.
   def bool tall=read_f(v,spec.HEIGHT)>1.1
   def int kind=course.target(out,share,(tall ? 0.7 : 1.0)*(5.5+0.28*speed))
   if kind<0 { return false }
   def f64 x=read_f(out,0),y=read_f(out,1),z=read_f(out,2)
   def f64 side= -car.local_point(v,x,y,z,0),ahead=car.local_point(v,x,y,z,2)
   def f64 lock=read_f(v,spec.STEER_LOCK)*(0.13+0.87/(1.0+read_f(v,spec.STEER_FALLOFF)*speed*speed))
   def f64 steer=nav.pursuit(side,ahead,read_f(v,spec.BASE_F)-read_f(v,spec.BASE_R),lock)
   def int next=course.target(out,share,32.0)
   def f64 alignment=car.axis_z(v,0)*read_f(out,3)+car.axis_z(v,2)*read_f(out,5)
   def bool loop=kind==1 || next==1
   def bool jump=kind==2 || next==2 || course.target(out,share,46.0)==2 || course.target(out,share,20.0)==2
   ;; Road steering and braking become roll and pitch in flight. Release
   ;; them once clear of the lip so the suspension lands wheels first.
   ;; Keep driving through the banked loops even if a wheel loses contact.
   if !loop && car.airborne(v)>0.035 {
      car.drive(v,0.0,0.0,0.0,0.0,0.0)
      return true
   }
   def bool mud=int(read_f(v,car.wheel(0)+29))==4
   def f64 target=loop ? (tall ? 24.0 : 36.0) : jump ? 28.0 : (mud ? 0.92 : 1.0)*low(22.0,11.0+11.0*high(0.0,alignment*alignment*alignment)-9.0*abs(steer))
   car.drive(v,steer,low(1.0,high(0.0,(target-speed)*0.45)),low(0.75,high(0.0,(speed-target)*0.2)),0.0,loop || jump ? 1.0 : 0.0)
   true
}
