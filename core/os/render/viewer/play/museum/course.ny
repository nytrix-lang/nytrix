;; The fixed half of the climbing course: from the south terrace over the
;; dunes, along a wall run and out to a ring of stones in the sea. The moving
;; half is engine/world/parts/platforms.ny.
module core.os.render.viewer.play.museum.course(pieces)
use core
use core.os.render.viewer.engine.world.parts.platforms as platforms
use core.os.render.viewer.engine.world.ground.island as island

fn _pillar(str name,f64 x,f64 top,f64 z,f64 w,f64 d,f64 foot) list {
   ;; A slab on a slimmer stem that reaches into the ground.
   [[name+" / Slab","box","stone",[x,top-0.14,z],[w,0.28,d],true],
      [name+" / Band","box","copper",[x,top-0.31,z],[w-0.10,0.05,d-0.10],false],
      [name+" / Stem","box","concrete",[x,(top-0.33+foot)*0.5,z],[w*0.55,top-0.33-foot,d*0.55],true]]
}

fn pieces() list {
   "Placements as [name, shape, finish, position, size, solid], in the course hall."
   platforms.sink()
   mut list all=[]
   all=all.extend(_pillar("Course / Step",14.0,1.2,68.5,2.6,2.2,-2.0))
   all=all.extend(_pillar("Course / Lookout",14.0,4.6,79.5,4.0,3.6,-2.0))
   ;; Panels to run along, then the drop to the outer stones.
   all=all.append(["Course / Wall run","box","concrete",[16.0,6.0,87.4],[0.35,3.6,9.4],true])
   all=all.append(["Course / Wall rail","box","copper",[15.80,5.05,87.4],[0.05,0.07,9.4],false])
   for z in [83.4,91.4] { all=all.append(["Course / Wall post","box","dark",[16.0,1.1,float(z)],[0.26,6.4,0.26],true]) }
   all=all.extend(_pillar("Course / Perch",14.0,4.4,95.0,2.8,2.4,-3.2))
   all=all.extend(_pillar("Course / Outer stone",14.0,3.1,114.0,3.0,2.6,-7.0))
   all=all.extend(_pillar("Course / Bell stone",11.6,2.4,119.5,2.2,2.2,-7.0))
   all=all.extend(_pillar("Course / Landing",1.5,0.4,94.2,2.6,2.6,-3.0))
   ;; Vault blocks on the way home, rising and falling.
   for i in range(4) {
      def f64 k=float(i)
      all=all.append(["Course / Block","box",i%2==0 ? "stone" : "mineral",[1.5,0.05+0.25*(i%2==0 ? 0.0 : 1.0),84.0-5.4*k],[2.4,1.3+0.5*(i%2==0 ? 0.0 : 1.0),0.9],true])
   }
   ;; Laid out over the beach, moved into the course hall (lab floor).
   for piece in all {
      def p=piece[3]
      piece[3]=[float(p[0])+island.COURSE_DX,float(p[1]),float(p[2])+island.COURSE_DZ]
   }
   for pad in platforms.springs {
      all=all.append([pad[0],"box","ghost",[float(pad[1]),float(pad[2])-0.6,float(pad[3])],[1.4,1.2,1.4],true])
   }
   for m in platforms.movers {
      def p=m[3][0]
      all=all.append([m[0],"box","ghost",[float(p[0]),float(p[1])-platforms.THICK*0.5,float(p[2])],[float(m[1]),platforms.THICK,float(m[2])],true])
   }
   all
}
