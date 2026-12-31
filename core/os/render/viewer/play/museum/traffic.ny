;; Small courier fleet for the five east-west avenues of the city.
;; The two lanes on each street run in opposite directions, above road traffic.
module core.os.render.viewer.play.museum.traffic(create,advance,draw)
use core
use core.math (abs)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.parts.solid as solid

fn create(int seed) dict {
   mut list units=[]
   for i in range(5) {
      seed=(seed*1664525+1013904223)&0x7fffffff
      def f64 dir=(seed&1)==0 ? 1.0 : -1.0
      units=units.append([120.0+float(seed%172),-70.0+36.0*float(i),dir,0.0,6.0+float((seed>>9)%40)*0.1,1.9*dir])
   }
   {"units":units,"carry":0.0}
}

fn advance(dict fleet,f64 x,f64 y,f64 z,f64 dt) {
   if dt<=0.0 || x<74.0 || x>342.0 || abs(z)>120.0 { return }
   mut f64 carry=float(fleet["carry"])+low(0.15,dt)
   while carry>=0.05 {
      carry-=0.05
      for u in fleet["units"] {
         def f64 dir=u[2],speed=u[3],pos=u[0]
         def f64 ahead=(x-pos)*dir,remaining=dir>0.0 ? 298.0-pos : pos-118.0
         ;; Slow to turn around at the end of the street, or yield to
         ;; anyone crossing the lane within braking distance.
         u[5]=float(u[5])+low(0.14,high(-0.14,1.9*dir-float(u[5])))
         def bool yield_now=abs(y-3.0)<2.4 && abs(z-float(u[1])-float(u[5]))<2.5 && ahead>=0.0 && ahead<4.0+speed*speed/14.0
         def f64 want=yield_now ? 0.0 : low(float(u[4]),high(0.6,remaining*0.9))
         def f64 next=speed+low(0.18,high(-0.45,want-speed))
         u[3]=next u[0]=pos+dir*next*0.05
         if remaining<=0.05 { u[2]= -dir u[3]=0.0 }
      }
   }
   fleet["carry"]=carry
}

fn draw(dict fleet,list eye) {
   if fleet.len==0 { return }
   def up=[0.0,1.0,0.0]
   mut bool visible=false
   for u in fleet["units"] {
      def f64 x=u[0],dir=u[2],z=float(u[1])+float(u[5])
      if abs(float(eye[0])-x)>75.0 || abs(float(eye[2])-z)>75.0 { continue }
      def right=[0.0,0.0,-dir],front=[dir,0.0,0.0]
      solid.box([x,3.8,z],right,up,front,1.15,0.38,1.9,[0.90,0.62,0.19,1.0])
      solid.box([x,4.30,z],right,up,front,0.89,0.045,1.39,[0.90,0.62,0.19,1.0])
      solid.box([x-dir*0.14,4.07,z],right,up,front,0.68,0.17,0.16,[0.11,0.124,0.14,1.0])
      for dx in [-0.65,0.65] {
         for dz in [-0.4,0.4] {
            solid.box([x+float(dx),4.134,z+float(dz)],right,up,front,0.045,0.292,0.045,[0.13,0.15,0.16,1.0])
         }
      }
      solid.box([x+dir*0.96,3.84,z],right,up,front,0.94,0.08,0.04,[0.64,1.0,1.0,1.0])
      solid.box([x-dir*0.96,3.84,z],right,up,front,0.94,0.08,0.04,[1.0,0.2,0.06,1.0])
      visible=true
   }
   if !visible { return }
   solid.flush()
   ;; Four panes per courier, after all opaque cabins. The fleet has five
   ;; units, so the transparent batch fits in one 120-vertex submission.
   for u in fleet["units"] {
      def f64 x=u[0],z=float(u[1])+float(u[5])
      if abs(float(eye[0])-x)>75.0 || abs(float(eye[2])-z)>75.0 { continue }
      def corners=[[x-0.65,z-0.40],[x+0.65,z-0.40],[x+0.65,z+0.40],[x-0.65,z+0.40]]
      for i in range(4) {
         def a=corners[i],b=corners[(i+1)%4]
         for j in [0,1,2,0,2,3] {
            def edge=j==1 || j==2 ? b : a
            solid.vertex(edge[0],j<2 ? 3.99 : 4.28,edge[1],j<2 ? 0x20968063 : 0x33e1cfa6)
         }
      }
   }
   solid.flush(false)
}
