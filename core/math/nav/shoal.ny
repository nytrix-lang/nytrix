;; Reef-local metres. Each tick reads the same snapshot, computes steering
;; for every animal, then moves the whole school. Slot zero is the shark.
module core.math.nav.shoal(create,release,step,population,row)
use core
use core.math (sin,cos,sqrt)
use core.math.physics.bvh (read_f,write_f,low,high)

fn row(int i) int { 2+10*i }

fn population(ptr p) int { p ? int(read_f(p,0)) : 0 }

fn create(int seed,int fish=18) ptr {
   if fish<1 || fish>48 { return 0 }
   def int bytes=row(fish+1)*8
   def ptr p=malloc(bytes)
   if !p { return 0 }
   memset(p,0,bytes)
   write_f(p,0,float(fish+1))
   mut int random=seed&0x7fffffff
   for i in range(fish+1) {
      random=(random*1103515245+12345)&0x7fffffff
      def f64 a=6.283185307*float(random&65535)/65536.0,r=i==0 ? 9.0 : 1.0+float((random>>16)&255)*0.024
      def int o=row(i)
      write_f(p,o,r*cos(a)) write_f(p,o+1,-2.0-float((random>>24)&127)*0.021) write_f(p,o+2,r*sin(a))
      write_f(p,o+3,-sin(a)) write_f(p,o+5,cos(a))
   }
   p
}

fn release(ptr p) { if p { free(p) } }

fn step(ptr p,f64 px,f64 py,f64 pz) {
   "One fixed 30 Hz tick. The last slot per animal reports 0 cruise, 1 flee, 2 hunt, 3 investigate."
   if !p { return }
   def int stop=row(population(p))
   def f64 time=read_f(p,1)+1.0/30.0
   write_f(p,1,time)
   mut int a=2
   while a<stop {
      def f64 x=read_f(p,a),y=read_f(p,a+1),z=read_f(p,a+2)
      def f64 dx=px-x,dy=py-y,dz=pz-z,d=dx*dx+dy*dy+dz*dz
      def f64 r=sqrt(x*x+z*z)
      def bool shark=a==2
      mut f64 u= -z*0.25-x*0.11,v= -3.2-y+0.9*sin(time*0.73+float(a)),w=x*0.25-z*0.11
      mut f64 speed=shark ? 2.5 : 1.35,mode=0.0,least=36.0
      mut int b=2
      while b<stop {
         if b!=a {
            def f64 ex=read_f(p,b)-x,ey=read_f(p,b+1)-y,ez=read_f(p,b+2)-z
            def f64 gap=ex*ex+ey*ey+ez*ez
            if shark && gap<least {
               least=gap u=ex v=ey w=ez speed=3.0 mode=2.0
            } elif !shark && b==2 && gap<14.0 {
               u= -ex*3.0 v= -ey*2.0 w= -ez*3.0 speed=3.8 mode=1.0
            } elif !shark && b>2 && gap<6.25 {
               def f64 k=gap<0.7 ? -1.5/(0.08+gap) : 0.12
               u+=ex*k+read_f(p,b+3)*0.12 v+=ey*k w+=ez*k+read_f(p,b+5)*0.12
            }
         }
         b+=10
      }
      if d<(shark ? 3.0 : 10.0) {
         u= -dx v= -dy w= -dz speed=shark ? 2.6 : 4.0 mode=1.0
      } elif shark && d<81.0 && py< -0.5 {
         u=dx-dz*0.6 v=dy w=dz+dx*0.6 speed=2.9 mode=3.0
      }
      if r>8.5 { u= -x-z*0.5 w= -z+x*0.5 }
      if y> -1.5 { v= -2.0 } elif y< -4.7 { v=2.0 }
      def f64 s=speed/high(0.01,sqrt(u*u+v*v+w*w)),gain=shark ? 0.055 : 0.17
      write_f(p,a+6,(1.0-gain)*read_f(p,a+3)+gain*u*s)
      write_f(p,a+7,(1.0-gain)*read_f(p,a+4)+gain*v*s)
      write_f(p,a+8,(1.0-gain)*read_f(p,a+5)+gain*w*s)
      write_f(p,a+9,mode)
      a+=10
   }
   a=2
   while a<stop {
      mut int k=0
      while k<3 {
         def f64 speed=read_f(p,a+6+k)
         write_f(p,a+3+k,speed)
         write_f(p,a+k,read_f(p,a+k)+speed/30.0)
         k+=1
      }
      write_f(p,a+1,high(-5.4,low(-0.75,read_f(p,a+1))))
      a+=10
   }
}
