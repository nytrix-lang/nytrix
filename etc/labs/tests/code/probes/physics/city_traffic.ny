use core
use core.os.render.viewer.play.museum.traffic as traffic

def a=traffic.create(17),b=traffic.create(17),c=traffic.create(18)
assert(a["units"][0][0]!=c["units"][0][0],"distinct seeds")
for i in range(250) {
   traffic.advance(a,175.0,0.0,2.0,0.1)
   traffic.advance(b,175.0,0.0,2.0,0.05)
   traffic.advance(b,175.0,0.0,2.0,0.05)
}

for i in range(5) {
   for j in range(6) { assert(a["units"][i][j]==b["units"][i][j],"fixed-rate traffic") }
}

def u=a["units"][2]
u[0]=152.0 u[2]=1.0 u[3]=7.0 u[5]=1.9
for i in range(60) { traffic.advance(a,160.0,3.0,3.9,0.05) }
assert(u[0]<160.0 && u[3]==0.0,"yield to player")
traffic.advance(a,160.0,3.0,10.0,0.05)
assert(u[3]>0.0,"resume when clear")
print("TRAFFIC-OK")
