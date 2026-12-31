use core
use core.math (abs,sqrt)
use core.os.render.viewer.engine.space as space
use core.os.render.viewer.engine.pipeline as pipe
use core.os.render.viewer.graphics.geometry.matrix as m

def identity=m.mat4_identity()
def a=[[1.0,0.0,0.0],[0.0,0.0,1.0],[1.0,0.0,0.0]]
def b=[[0.0,3.0,5.0],[1.0,0.0,0.0],[0.0,0.0,-1.0]]
def roundtrip=space.through([[a,b],[b,a]])
assert(roundtrip==identity,"inverse gates")
assert(space.through([[a,[]]]).len==0,"reject malformed frames")
def staircase=m.mat4_translate(0.0,1.0,-2.0)
def rooms=space.repeat_frames(identity,[staircase,m.mat4_scale(0.5,0.5,0.5)],16,15)
assert(rooms.len==15 && rooms[3][15]==2.0,"bounded recursive placements")
def forced=space.apparent_size([1,0,0],[3,0,-4],3.0)
assert(forced[14]==7.0 && forced[16]== -12.0 && forced[2]==3.0,"perspective alignment")
def p=[0.1,0.3,-0.5,0.4]
for i in range(4) {
   for j in range(i+1,4) {
      def restored=space.rotate4(space.rotate4(p,i,j,1.23),i,j,-1.23)
      for k in range(4) { assert(abs(restored[k]-p[k])<1e-6,"4D inverse") }
   }
}

assert(space.project4([1,2,3,1],2.0)==[2.0,4.0,6.0] && space.project4([1,2,3,3]).len==0,"4D clip")
def start=[0.18,-0.25,0.21]
def back=space.ball_shift(space.ball_shift(start,[0.25,0.0,0.0]),[-0.25,0.0,0.0])
for i in range(3) { assert(abs(back[i]-start[i])<1e-6,"hyperbolic inverse") }
def box=space.box4([1.0,1.0,1.0,1.0])
assert(box[0].len==16 && box[1].len==48,"4D box")

;; A straight cut through the middle of a tesseract is a cube of side 2.
fn area(list faces) f64 {
   mut f64 sum=0.0
   for f in faces {
      for i in range(1,f.len-1) {
         def a=f[0],b=f[i],c=f[i+1]
         def f64 ux=b[0]-a[0],uy=b[1]-a[1],uz=b[2]-a[2],vx=c[0]-a[0],vy=c[1]-a[1],vz=c[2]-a[2]
         def f64 x=uy*vz-uz*vy,y=uz*vx-ux*vz,z=ux*vy-uy*vx
         sum+=0.5*sqrt(x*x+y*y+z*z)
      }
   }
   sum
}

assert(abs(area(space.slice4(box[0],box[1],0.2))-24.0)<1e-6,"cube cross-section")
assert(space.slice4(box[0],box[1],1.5).len==0,"clear of the solid")
mut turned=[]
for q in box[0] { turned=turned.append(space.rotate4(q,0,3,0.7853981633974483)) }

;; Turned by 45 degrees the same cut is a box 2 sqrt 2 long.
assert(abs(area(space.slice4(turned,box[1],0.0))-(8.0+8.0*2.0*1.4142135623730951))<1e-6,"turned cross-section")
mut here=[0.0,0.0,0.0]
for k in range(40) { here=space.ball_walk(here,[1.0,0.0,0.0]) }
assert(here.len==3 && here[0]<1.0 && here[0]>0.999,"forty steps stay inside the ball")
assert(space.ball_walk(here,[-3.0,0.0,0.0])[0]<here[0],"the way back stays open")
def there=space.ball_walk(space.ball_walk(start,[0.4,0.0,0.3]),[-0.4,0.0,-0.3])
assert(space.ball_walk(start,[0.0,0.0,0.0])==start && there.len==3,"walk")
def spread=space.anamorph([0,0,0],[[1,2,-4],[2,0,-4]],[0.5,3.0])
assert(spread==[[0.5,1.0,-2.0],[6.0,0.0,-12.0]] && space.anamorph([0,0,0],[[1,2,3]],[0.0]).len==0,"sight lines")

fn shift(any frame) any { frame["projection"][10]=0.1 return 0 }

fn stretch(any frame) any { frame["projection"][10]*=2.0 return 0 }

fn invalid(any frame) any { frame["projection"]=[] return 0 }
assert(pipe.attach("projection","a",shift) && pipe.attach("projection","b",stretch),"ordered stages")
assert(!pipe.attach("projection","a",shift) && pipe.project(identity)[10]==0.2 && identity[10]==0.0,"copy and order")
def hooks=pipe.inspect()
assert(hooks.len==2 && hooks[0][1]=="a" && hooks[0][3]>=0,"callback inspector")
hooks[0][2]=false
assert(bool(pipe.inspect()[0][2]),"inspector snapshot")
assert(pipe.enable("projection","b",false) && pipe.project(identity)[10]==0.1,"disable")
assert(pipe.enable("projection","b",true) && pipe.project(identity)[10]==0.2,"resume in place")
assert(pipe.detach("projection","a") && pipe.attach("projection","c",invalid) && pipe.project(identity)==identity,"bad lens fallback")
pipe.clear()
assert(!pipe.active("projection"),"clear")

fn guard(any frame) any {
   assert(!pipe.detach("portal","guard") && !pipe.enable("portal","guard",false),"reject edits while drawing")
   frame["calls"]=int(frame["calls"])+1
   pipe.dispatch("portal",frame)
   return 0
}

def test={"calls":0}
assert(pipe.attach("portal","guard",guard),"install portal callback")
pipe.dispatch("portal",test)
assert(test["calls"]==1 && pipe.detach("portal","guard"),"no recursive dispatch")
pipe.clear()
print("SPACES-OK")
