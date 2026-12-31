;; A disabled sentry loses its pod once, then folds without skating.
use core
use core.math (abs)
use core.os.render.viewer.engine.world.range.turrets as bots
use core.os.render.viewer.engine.world.ground.island as island

island.set_halls(true)
def dict d={"sentry_grace":20.0}
def dict state={}
def dict b={"x":0.0,"y":1.0,"z":0.0,"vx":0.0,"vz":0.0}
bots.update(state,d,b,0.0,0,0)
def t=d["turrets"][2],p=t["p"]
assert(!bots.damage(d,2,22.0,"test"),"armour")
assert(bots.damage(d,2,90.0,"test",[1.0,0.0,0.0]),"pod released")
assert(!bots.damage(d,2,90.0,"test") && d["shorts"].len==1,"one explosion")
def start=bots.wreck_pose(t)
assert(abs(float(start["pod"][1])-float(p[1])-float(t["mount"]))<0.00001,"no jump")
mut f64 floor=0.0
mut f64 minimum=10.0
mut bool rebound=false
for frame in range(120) {
   bots.update(state,d,b,1.0/60.0,0,0)
   def pose=bots.wreck_pose(t)
   def c=pose["pod"],right=pose["r"],front=pose["f"]
   def f64 h=float(c[1])-float(p[1])
   assert(h>=0.17999 && float(c[0])>float(p[0]) && abs(float(c[2])-float(p[2]))<0.0001,"directed flight")
   mut f64 dot=0.0
   for i in range(3) { dot+=float(right[i])*float(front[i]) }
   assert(abs(dot)<0.00001,"orthogonal pod axes")
   if h<minimum { minimum=h }
   if minimum<0.21 && h>minimum+0.04 { rebound=true }
   floor=float(pose["plate"])-float(p[1])
}

assert(minimum<0.181 && rebound && abs(floor-0.14)<0.0001,"bounce and settle")
assert(bots.damage(d,0,200.0,"test"),"post destroyed")
def mast=d["turrets"][0]
assert(float(bots.wreck_pose(mast)["pod"][1])>2.0,"mast height")
for frame in range(730) { bots.update(state,d,b,1.0/60.0,0,0) }
assert(t["hp"]==100.0 && mast["hp"]==100.0 && t["dead"]==0.0,"respawn")
print("SENTRY-WRECK-OK")
