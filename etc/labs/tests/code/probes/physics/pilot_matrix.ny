use core
use core.math.physics.vehicle as car
use core.math.physics.trial as trial
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh (read_f)
use core.math.physics.trace as cast
use core.os.render.viewer.play.museum.track as course
use core.os.render.viewer.play.museum.pilot as pilot

fn run(str name,int surface) {
   def ptr v=car.create(spec.load("etc/assets/models/vehicles/"+name+".json")),q=cast.query(),p=trial.create(),out=malloc(72)
   car.place(v,-10.0,read_f(v,spec.HEIGHT)+0.05,-112.0,90.0)
   _=car.support(v,course.ROAD,surface)
   for i in range(9000) {
      if !pilot.drive(v,out) { break }
      def int steps=car.advance(v,q,course.tree(),1.0/60.0)
      def f64 share=course.along(read_f(v,0),read_f(v,1),read_f(v,2))
      if trial.advance(p,v,share,steps)>0 { break }
   }
   assert(trial.best(p)>0,name+" surface "+to_str(surface)+" circuit "+to_str(course.variant()))
   free(out) car.destroy(v) free(q) trial.release(p)
}

course.prepare(false)
for i in range(3) {
   for name in ["rally","coupe","raid","sports","monster","utility","sprint","hatch"] { run(name,0) }
   for surface in [2,3,4] { run("rally",surface) }
   course.regenerate(false)
}

course.release()
print("PILOT-MATRIX-OK")
