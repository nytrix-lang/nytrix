;; Spaces' flying docents and visitors. All coordinates local to the pad.
;; Body 0 is the visitor's exclusion disc, 1 escorts them, 2..6 tour the exhibits.
module core.os.render.viewer.play.museum.tour(start,stop,advance,draw,goal,position)
use core
use core.math (sin,cos,sqrt)
use core.math.nav.steer as nav
use core.os.render.viewer.engine.world.parts.solid as solid

mut ptr _crowd=0
mut int _goal= -1
mut f64 _left=0.0
mut int _tick=0
mut int _seed=0

fn stop() {
   nav.crowd_free(_crowd)
   _crowd=0 _left=0.0 _tick=0 _goal= -1
}

fn start(int seed) {
   stop()
   _seed=seed&65535
   _crowd=nav.crowd_new(7)
   if !_crowd { return }
   _=nav.crowd_add(_crowd,0.0,7.0,0.46,0.0)
   _=nav.crowd_add(_crowd,0.0,4.0,0.29,2.4)
   for i in range(5) {
      def f64 a=1.256637*float(i)+float(_seed)*0.01
      _=nav.crowd_add(_crowd,2.8*cos(a),2.8*sin(a),0.23,1.1+0.12*float(i))
   }
}

fn goal() int { _goal }

fn position(int i,int axis) f64 {
   if !_crowd || i<0 || i>=7 { return 0.0 }
   axis==0 ? nav.crowd_x(_crowd,i) : nav.crowd_z(_crowd,i)
}

fn _choose(list paths,int solved,f64 x,f64 z) int {
   mut int best= -1,i=0
   mut f64 distance=1e8
   while i<3 {
      if (solved&(1<<i))==0 {
         def path=paths[i],end=path[path.len-1]
         def f64 dx=x-float(end[0]),dz=z-float(end[1])
         ;; Keep the last destination until another is clearly closer.
         def f64 cost=dx*dx+dz*dz-(i==_goal ? 9.0 : 0.0)
         if cost<distance { best=i distance=cost }
      }
      i+=1
   }
   best
}

fn _step(list paths,int solved,f64 x,f64 z) {
   nav.crowd_place(_crowd,0,x,z)
   if _tick%4==0 {
      _goal=_choose(paths,solved,x,z)
      if _goal<0 { nav.crowd_target(_crowd,1,0.0,1.0) }
      else {
         def path=paths[_goal],end=path[path.len-1]
         def f64 dx=float(end[0])-x,dz=float(end[1])-z,r=sqrt(dx*dx+dz*dz)
         ;; Stay in sight and stop just off the trail at the exhibit.
         def f64 k=r>2.6 ? 2.6/r : 1.0
         nav.crowd_target(_crowd,1,x+dx*k,z+dz*k+0.62)
      }
      mut int i=2
      while i<7 {
         def int stamp=_tick+(_seed+53*i)%260
         def path=paths[(stamp/180+i)%3]
         def at=path[stamp%180<90 ? 0 : path.len-1]
         nav.crowd_target(_crowd,i,float(at[0])+0.75*cos(float(i)),float(at[1])+0.75*sin(float(i)))
         i+=1
      }
   }
   nav.crowd_step(_crowd,0.05,0,1.0)
   _tick+=1
}

fn advance(list paths,int solved,f64 x,f64 z,f64 dt) {
   if !_crowd || dt<=0.0 { return }
   _left+=dt>0.15 ? 0.15 : dt
   while _left>=0.05 { _step(paths,solved,x,z) _left-=0.05 }
}

fn draw(f64 origin,f64 floor) {
   if !_crowd { return }
   mut int i=1
   while i<7 {
      def f64 x=origin+nav.crowd_x(_crowd,i),z=nav.crowd_z(_crowd,i)
      def f64 y=floor+(i==1 ? 1.55 : 1.0)+0.08*sin(float(_tick)*0.13+float(i))
      def f64 r=i==1 ? 0.22 : 0.14
      def int light=i==1 ? 0xff63edff : 0xffdbab70
      mut int j=0
      while j<6 {
         def f64 a=float(j)*1.04719755+0.04*float(_tick)
         def f64 u=x+r*cos(a),v=z+r*sin(a),s=x+r*cos(a+1.04719755),t=z+r*sin(a+1.04719755)
         def int ink=j%2==0 ? 0xff674835 : 0xff906855
         solid.vertex(u,y,v,ink) solid.vertex(x,y+r,z,ink) solid.vertex(s,y,t,ink)
         solid.vertex(u,y,v,light) solid.vertex(s,y,t,light) solid.vertex(x,y-r,z,light)
         j+=1
      }
      i+=1
   }
}
