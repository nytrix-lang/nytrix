;; Landing at speed while boosting can destroy either or both tail lamps.
use core
use core.os.render as gfx
use core.math.physics.vehicle as car
use core.math.physics.bvh (write_f)
use core.os.render.viewer.engine.world.car.carfx as fx
use core.os.render.viewer.graphics.geometry.matrix as mat

#linux {
   extern "" { fn setenv(ptr name,ptr value,i32 overwrite) i32 }
} #endif

#main {
   ;; Mock rendering should not require a connection to a PulseAudio server.
   #linux {
      assert(setenv(cstr("NY_AUDIO_BACKEND"),cstr("none"),1)==0,"offline crash fixture")
   } #endif
   assert(gfx.set_backend_type(gfx.BACKEND_MOCK) && gfx.init_window(640,360,"Crash"),"mock world")
   def ptr v=car.create()
   car.place(v,0.0,1.0,0.0,0.0)
   write_f(v,car.VEL+1,-45.0)
   write_f(v,car.BURN,1.0)
   def m=mat.mat4_identity(),left=[0.6,0.0,-1.8],right=[-0.6,0.0,-1.8]
   for lamps in [[left,right],[left,right],[right],[],[left,right],[],[]] {
      fx.update(v,0.016,0.0,true,[],lamps,true)
      fx.draw(v,m,m,[0.0,2.0,-5.0],[])
   }
   fx.release()
   car.destroy(v)
   gfx.close_window()
   print("WRECK-OK")
}
