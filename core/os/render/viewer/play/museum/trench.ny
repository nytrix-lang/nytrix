;; Expedition in the deep water north of the island. Gameplay owns the
;; animals and survey tags. The landscape owns the water and vegetation.
module core.os.render.viewer.play.museum.trench(update,draw,hud,release,animals,deflection,target)
use core
use core.math (sin,cos,sqrt)
use core.math.physics.bvh (read_f,low,high)
use core.math.nav.shoal as sea
use core.os.render as gfx
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.ground.kelp as garden
use core.os.render.viewer.engine.world.parts.effects as fx
use core.os.render.viewer.engine.world.parts.solid as solid

def f64 X= -80.0
def f64 Z= -94.0
mut ptr _school=0
mut f64 _left=0.0
mut f64 _clock=0.0
mut f64 _x=0.0
mut f64 _y=0.0
mut f64 _z=0.0
mut bool _near=false
mut int _collected=0
mut int _next=0
mut f64 _distance=0.0
mut int _marks=0
mut f64 _pulse=0.0
mut list _labels=[]

fn target(int i,int axis) f64 {
   if axis==0 { return X+(i==0 ? 0.0 : (i==1 ? -5.0 : 6.0)) }
   if axis==2 { return Z+(i==0 ? 6.0 : (i==1 ? -2.0 : -5.0)) }
   island.sea-(i==0 ? 2.3 : (i==1 ? 4.1 : 5.2))
}

fn animals() ptr { _near ? _school : 0 }

fn deflection(f64 x,f64 y,f64 z,int axis) f64 {
   "Horizontal displacement at a kelp tip from the diver, in metres."
   if !_near { return 0.0 }
   def f64 dx=x-_x,dy=y-_y,dz=z-_z,r=dx*dx+dy*dy+dz*dz
   if r>=2.25 { return 0.0 }
   (axis==0 ? dx : dz)*0.78*(1.0-r/2.25)/sqrt(0.06+r)
}

fn update(dict state,dict b,f64 dt) {
   _x=float(b["x"]) _y=float(b["y"])+0.65 _z=float(b["z"])
   def f64 x=_x-X,z=_z-Z,y=_y-island.sea
   _near=x*x+z*z<900.0 && y<3.0
   if !_near || dt<=0.0 { return }
   if !_school {
      _school=sea.create(817)
      _labels=["Kelp Trench   0/3","Kelp Trench   1/3","Kelp Trench   2/3","Kelp Trench   Survey complete"]
   }
   if !_school { return }
   _left+=low(dt,0.1)
   while _left>=1.0/30.0 {
      sea.step(_school,x,y,z)
      _left-=1.0/30.0 _clock+=1.0/30.0
   }
   _pulse-=dt _distance=1000.0 _next= -1
   mut int i=0
   while i<3 {
      if (_marks&(1<<i))==0 {
         def f64 dx=target(i,0)-_x,dy=target(i,1)-_y,dz=target(i,2)-_z
         def f64 d=sqrt(dx*dx+dy*dy+dz*dz)
         if d<1.10 && y< -0.5 {
            _marks=_marks|(1<<i) _collected+=1
            state["trench_tags"]=_marks
            fx.bubbles([target(i,0),target(i,1),target(i,2)],island.sea,16,0.25)
         } elif d<_distance { _distance=d _next=i }
      }
      i+=1
   }
   if _next>=0 && _pulse<=0.0 {
      fx.bubbles([target(_next,0),target(_next,1),target(_next,2)],island.sea,3,0.08)
      _pulse=1.2
   }
}

;; Faceted bodies with a flexing caudal fin. A single batch also carries
;; the three survey tags. No per-animal lists or graphics handles.
fn _fish(int i) {
   def int a=sea.row(i)
   def f64 x=X+read_f(_school,a),y=island.sea+read_f(_school,a+1),z=Z+read_f(_school,a+2)
   def f64 vx=read_f(_school,a+3),vz=read_f(_school,a+5),s=high(0.001,sqrt(vx*vx+vz*vz))
   if i==0 { garden.shark(x,y,z,vx/s,vz/s,_clock) return }
   def f64 l=0.22+0.021*float(i%4),u=l*vx/s,v=l*vz/s
   def f64 tail=0.2*sin(_clock*12.0+float(i))
   def f64 tx=x-u+tail*v,tz=z-v-tail*u
   def int top=i%2==0 ? 0xffdcdf38 : 0xff429cff,belly=0xffd7f0db
   mut f64 side= -1.0
   while side<=1.0 {
      def f64 ox=side*v,oz= -side*u,mx=x+0.18*ox,mz=z+0.18*oz
      solid.tri3(x+u,y,z+v,x,y+0.23*l,z,mx,y,mz,ox,0.0,oz,top,0,0.4)
      solid.tri3(x+u,y,z+v,mx,y,mz,x,y-0.18*l,z,ox,0.0,oz,belly,0,0.4)
      solid.tri3(tx,y,tz,mx,y,mz,x,y+0.23*l,z,ox,0.0,oz,top,0,0.4)
      solid.tri3(tx,y,tz,x,y-0.18*l,z,mx,y,mz,ox,0.0,oz,belly,0,0.4)
      solid.tri3(x-0.78*u,y,z-0.78*v,tx-0.25*u,y+0.33*l,tz-0.25*v,tx-0.2*u,y-0.24*l,tz-0.2*v,ox,0.0,oz,top,0,0.5)
      side+=2.0
   }
}

fn draw(list world) {
   if !_near || !_school { return }
   gfx.set_model_matrix(world)
   garden.draw(_clock,_x,_y,_z)
   solid.axes([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0])
   gfx.set_unlit(false)
   mut int i=0
   while i<sea.population(_school) {
      if _distance<16.0 || i%3==0 || _collected==3 { _fish(i) }
      i+=1
   }
   solid.flush()
   gfx.set_unlit(true)
   i=0
   while i<3 {
      if (_marks&(1<<i))==0 {
         def f64 x=target(i,0),y=target(i,1),z=target(i,2)
         def int ink=i==_next ? 0xff95faff : 0xffd9cf78
         mut int j=0
         while j<4 {
            def f64 a=_clock+float(j)*1.570796327
            def f64 u=0.16*sin(a),v=0.16*cos(a)
            solid.vertex(x+u,y,z+v,ink) solid.vertex(x+v,y,z-u,ink) solid.vertex(x,y+0.26,z,ink)
            solid.vertex(x+v,y,z-u,ink) solid.vertex(x+u,y,z+v,ink) solid.vertex(x,y-0.26,z,ink)
            j+=1
         }
      }
      i+=1
   }
   solid.flush()
}

fn hud(int font) {
   if !_near || !_school { return }
   _=gfx.draw_text(font,_labels[_collected],18.0,92.0,0xffd0ffd0)
}

fn release() {
   sea.release(_school) _school=0 _near=false _marks=0 _collected=0 _clock=0.0 _left=0.0 _pulse=0.0
}
