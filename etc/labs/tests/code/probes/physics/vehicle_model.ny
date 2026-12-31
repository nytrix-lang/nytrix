;; Run with NY_VEHICLE_GENERATED=1 as well to exercise the local-model fallback.
use core
use core.math (abs)
use core.os.render as gfx
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh (read_f)
use core.os.render.viewer.graphics.geometry.car as shape
use core.os.render.viewer.engine.world.car.carview as view

fn check_body(int shell) {
   def parts=shape.build(shell)
   def groups={},surrounds={}
   for piece in parts {
      def dict part=piece
      def int n=int(part["n"]),t=int(part["tris"])
      def ptr idx=part["idx"],pos=part["pos"],nor=part["nor"]
      groups[part["group"]]=true
      if shell==1 && shape.imported() {
         def str g=part["group"]
         if g=="glass" || view.PANES().contains(g) {
            assert(int(part["finish"])==shape.GLASS,"opaque backing on "+g)
         }
         if g=="door_l" || g=="door_r" {
            for j in range(n) {
               if read_f(pos,j*3+1)>0.80 { surrounds[g]=true }
            }
         }
      }
      assert(n>0 && t>0,"empty vehicle part")
      for k in range(t*3) {
         def int j=int(load32(idx,k*4))
         assert(j>=0 && j<n,"vertex index")
      }
      for k in range(n*3) {
         def f64 x=read_f(pos,k),r=read_f(nor,k)
         assert(x>= -3.0 && x<=3.0 && r>= -1.001 && r<=1.001,"finite geometry")
      }
   }
   def required=shell==8 ? ["moto_f","moto_r","fork","shell","stand","lamp_tail_l"] : ["link","shock","tyre","rim","drive","diff","hub","lamp_head_l","lamp_tail_r","steer","pedal_2"]
   for g in required {
      assert(groups.contains(g),"missing "+g)
   }
   if shell==1 && shape.imported() {
      for pane in view.PANES() { assert(groups.contains(pane),"missing pane "+pane) }
      assert(surrounds.contains("door_l") && surrounds.contains("door_r"),"front window surrounds follow doors")
   }
   if shell>=4 && shell!=8 {
      for g in ["bonnet","door_l","door_r","fender_l","fender_r","mirror_l","mirror_r"] {
         assert(groups.contains(g),"missing removable panel "+g)
      }
      assert(groups.contains(shell==6 || shell==5 ? "wing" : "boot"),"model-specific equipment")
      assert(shape.hinge(shell)==shape.hinge(0),"tube chassis hinge")
   }
   for entry in shape.spots() {
      def list spot=entry
      assert(groups.contains(spot[0]) && groups.contains(spot[8]),"lamp or mounting absent")
   }
   def pipes=shape.PIPES(shell)
   assert(pipes.len>0,"exhaust outlet")
   for point in pipes {
      def list p=point
      assert(float(p[2])<(shell==8 ? -0.8 : -1.7),"exhaust faces rear")
   }
   print("shell",shell,"imported",shape.imported(),"parts",parts.len)
   shape.release(parts)
}

fn check_width(str name) {
   def ptr v=car.create(spec.load("etc/assets/models/vehicles/"+name+".json"))
   assert(v,"preset")
   def f64 x=read_f(v,spec.TRACK_F),z=read_f(v,spec.BASE_F),y=car.mount(v)-read_f(v,car.wheel(0)+27)
   def hit=view.ray(v,[x+1.0,y,z],[-1.0,0.0,0.0],2.0)
   assert(hit.len==3 && int(hit[1])==0 && float(abs(1.0-float(hit[0])-0.5*read_f(v,spec.WHEEL_W)))<0.002,"wheel hit follows preset")
   _=car.deflate(v,0)
   def flat=view.ray(v,[x+1.0,y,z],[-1.0,0.0,0.0],2.0)
   assert(flat.len==3 && float(flat[0])<float(hit[0]),"flat sidewall bulges")
   car.destroy(v)
}

fn check_damage() {
   assert(gfx.set_backend_type(gfx.BACKEND_MOCK) && gfx.init_window(640,360,"Damage"),"mock vehicle")
   def utility=car.create(spec.load("etc/assets/models/vehicles/utility.json"))
   def parked=view.bake(utility,4,6)
   mut bool clear=false
   for mesh in parked {
      if mesh.contains("window_vertices") {
         def int alpha=(load32(mesh["window_vertices"],20)>>24)&255
         clear=alpha>0 && alpha<64
      }
   }
   assert(clear,"parked windows are translucent")
   view.release_baked(parked)
   car.destroy(utility)
   view.prepare(1)
   def g=view.groups()
   def clean=view.checkpoint()
   assert(g.contains("wing") && g.contains("bumper_f"),"separate aero panels")
   def p=g["wing"]["parts"][0]["pos"]
   def f64 x=read_f(p,0),y=read_f(p,1),z=read_f(p,2)
   assert(view.dent(x,y,z,0.0,0.0,1.0,0.1,0.0).len==0,"zero radius is inert")
   for i in range(5) { _=view.dent(x,y,z,0.0,0.0,1.0,0.20,0.75) }
   assert(read_f(p,2)>z+0.1 && read_f(p,2)<=z+0.380001,"wing buckles within limit")
   view.gone("wing",true)
   def damaged=view.checkpoint()
   view.restore(clean)
   assert(!view.hidden("wing") && read_f(p,2)==z,"rewind intact wing")
   view.restore(damaged)
   assert(view.hidden("wing") && read_f(p,2)>z+0.1,"restore damaged wing")
   view.mend()
   assert(!view.hidden("wing") && read_f(p,2)==z,"repair restores wing geometry")
   view.release()
   view.prepare(8)
   def lens=view.lenses("lamp_tail_l")[0],tail=view.centre("lamp_tail_l")
   assert(abs(float(lens[0]))<0.001 && abs(float(lens[2])-float(tail[2])+0.029)<0.002,"bike light on rear face")
   def bike=car.create(spec.load("etc/assets/models/vehicles/moto.json"))
   car.place(bike,0.0,0.52,0.0,0.0)
   view.frame(bike)
   def parked=view.point_out(0.17,0.315,-0.87)
   car.rider(bike,0.0,0.25)
   assert(abs(car.stand(bike)-0.5)<0.001,"stand folds during mounting")
   car.rider(bike,0.0,1.0)
   view.frame(bike)
   def seated=view.point_out(0.17,0.315,-0.87)
   assert(car.stand(bike)==0.0 && abs(float(seated[0])-float(parked[0]))>0.1,"pipe follows bank")
   car.destroy(bike)
   view.release()
   gfx.close_window()
}

#main {
   for i in range(shape.SHELLS().len) { check_body(i) }
   check_width("coupe") check_width("monster")
   check_damage()
   print("VEHICLE-MODEL-OK")
}
