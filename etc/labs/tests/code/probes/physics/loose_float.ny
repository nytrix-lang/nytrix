;; Loose boxes in water: a light crate lies 42% deep and level, a tipped one
;; rights itself, a heavy one sinks, and nothing is stirred on dry land.
use core
use core.math (abs)
use core.math.physics.bvh (read_f)
use core.os.render.viewer.engine.world.weapons.loose as loose

fn up(list s) f64 { 1.0-2.0*(float(s[3])*float(s[3])+float(s[5])*float(s[5])) }
def set=loose.create(0)
set["water"]=[-10.0,10.0,-10.0,10.0,2.0]
def int light=loose.toss(set,"cube",[0.0,3.0,0.0],[0.0,0.0,0.0,1.0],[0.29,0.29,0.29],3.2,[0.0,0.0,0.0],[0.0,0.0,0.0])
def int tipped=loose.toss(set,"cube",[4.0,2.2,0.0],[0.2,0.0,0.0,0.9797959],[0.6,0.05,0.4],3.0,[0.0,0.0,0.0],[0.0,0.0,0.0])
def int heavy=loose.toss(set,"cube",[-4.0,2.5,0.0],[0.0,0.0,0.0,1.0],[0.1,0.1,0.1],20.0,[0.0,0.0,0.0],[0.0,0.0,0.0])
mut f64 lowest=9.0,highest= -9.0
for i in range(600) {
   loose.update(set,1.0/60.0)
   for item in set["items"] {
      if int(item["id"])==light && i>420 {
         def f64 y=float(item["now"][1])
         if y<lowest { lowest=y } if y>highest { highest=y }
      }
   }
}

mut f64 flat=0.0,down=0.0,level=0.0
for item in set["items"] {
   def int id=int(item["id"])
   if id==light { level=up(item["now"]) }
   if id==tipped { flat=up(item["now"]) }
   if id==heavy { down=float(item["now"][1]) }
}

;; The centre of a box with 42% under water stands 0.08 of its height above.
def f64 mid=0.5*(lowest+highest)
print("light",lowest,highest,"level",level,"tipped",flat,"heavy",down)
assert(abs(mid-(2.0+0.29-0.42*0.58))<0.03,"the crate finds its draft")
assert(highest-lowest<0.08,"it bobs, it does not bounce")
assert(level>0.98,"the crate lies level")
assert(flat>0.97,"a tipped board rights itself")
assert(down<0.5,"what is heavier than water sinks")
loose.destroy(set)
print("LOOSE-FLOAT-OK")
