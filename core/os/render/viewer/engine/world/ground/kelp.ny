;; Drowned Garden. Static dune strips and coral fans follow the sculpted
;; bed. Animated ribbons grow from the same world-space root every frame.
module core.os.render.viewer.engine.world.ground.kelp(draw,trail,shark)
use core
use core.math (sin,cos,sqrt,floor,min,max)
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.game as game
use core.os.render.viewer.engine.world.parts.solid as s
use core.os.render.viewer.engine.world.parts.effects as fx
use core.os.render.viewer.graphics.geometry.relief as relief
use core.os.render.viewer.graphics.effects.liquid as liquid_fx
use core.os.render.viewer.graphics.environment.liquid as water
use core.os.render.viewer.graphics.environment.weather as weather

#if comptime { os()=="web" } {
   extern "" {
      fn _web_liquid(f64 level,f64 t,f64 density,f64 caustics) bool as "ny_web_3d_liquid"
   }
}

fn trail(list p,list dir,f64 speed) {
   "One wake stroke or a submerged bubble trail, in scene metres."
   if speed<=0.0 { return }
   if float(p[1])<island.sea-0.18 { fx.bubbles(p,island.sea,3,0.12) }
   elif float(p[1])<island.sea+0.18 { fx.wake(p,dir,min(speed,1.0)) }
}

fn _random(int i) f64 {
   def int h=(i*1664525+1013904223)&0xffffffff
   float(((h^(h>>13))*2246822519)&65535)/65536.0
}

fn _ink(int rgb,f64 light) int {
   def int r=int(float(rgb>>16)*light),g=int(float((rgb>>8)&255)*light),b=int(float(rgb&255)*light)
   0xff000000|(r>255 ? 255 : r)|((g>255 ? 255 : g)<<8)|((b>255 ? 255 : b)<<16)
}

fn _bed(f64 x,f64 z) f64 {
   def f64 r=max(abs(x+80.0),abs(z+95.0))
   island.ground(x,z)+0.085+0.072*sin(x*1.1+z*0.42)+0.04*sin(z*1.73)-max(0.0,r-17.0)*0.4
}

fn _sand(f64 x,f64 z) {
   def f64 p=6.9*z+2.3*sin(1.16*x+0.5*z)+1.4*sin(x*2.7+0.42*z)
   def f64 bank=sin(x*1.15+z*0.42)
   def f64 shade=0.93+0.078*bank+0.103*sin(p)+0.046*sin(p*2.0)+0.035*sin(z*2.1-x*0.55)
   s.vertex(x,_bed(x,z),z,_ink(0xf5d697,shade))
}

fn _dunes() {
   for tile in range(9) {
      def int id= -87001-tile
      def list key=[relief.revision]
      if s.replay(id,key) { continue }
      s.reserve(9600)
      def int first=s.mark()
      for iz in range(40) {
         def f64 z= -113.0+float(iz+40*(tile/3))*0.30
         for ix in range(40) {
            def f64 x= -98.0+float(ix+40*(tile%3))*0.30
            _sand(x,z) _sand(x+0.3,z) _sand(x,z+0.3)
            _sand(x+0.3,z) _sand(x+0.3,z+0.3) _sand(x,z+0.3)
         }
      }
      s.keep(id,key,first)
   }
}

fn _stone(f64 x,f64 y,f64 z,f64 r,f64 h,int seed) {
   def int color=seed%2==0 ? 0x426673 : 0x537a78
   for i in range(7) {
      def f64 a=float(i)*0.8975979+float(seed),b=a+0.8975979
      def f64 u=r*cos(a),v=r*sin(a)*0.85,w=r*cos(b),q=r*sin(b)*0.85
      def f64 top=y+h*(0.78+0.13*sin(3.0*a)),end=y+h*(0.78+0.13*sin(3.0*b))
      def int face=_ink(color,0.64+0.28*cos(a-0.7)),lip=_ink(color,1.17+0.23*cos(b))
      s.vertex(x+u,y-0.24,z+v,face) s.vertex(x+w,y-0.24,z+q,face) s.vertex(x+0.64*u,top,z+0.64*v,lip)
      s.vertex(x+w,y-0.24,z+q,face) s.vertex(x+0.64*w,end,z+0.64*q,lip) s.vertex(x+0.64*u,top,z+0.64*v,lip)
      s.vertex(x+0.64*u,top,z+0.64*v,lip) s.vertex(x+0.64*w,end,z+0.64*q,lip) s.vertex(x,y+h,z,_ink(0x9ca486,1.0))
   }
}

fn _coral(f64 x,f64 y,f64 z,f64 len,f64 a,f64 u,f64 v,int level,int seed) {
   def f64 dx=len*sin(a),ex=x+dx*u,ey=y+len*cos(a),ez=z+dx*v,r=len*0.16
   def int base=_ink(0xfb2654,1.0-0.07*float(level)),tip=_ink(level==0 ? 0xffc694 : 0xff6473,1.0-0.03*float(level))
   for i in range(3) {
      def f64 h=float(i)*2.0943951
      def f64 ax=r*cos(h),az=r*sin(h),bx=r*cos(h+2.0943951),bz=r*sin(h+2.0943951)
      s.vertex(x+ax,y-r,z+az,base) s.vertex(x+bx,y-r,z+bz,base) s.vertex(ex+ax*0.65,ey,ez+az*0.65,tip)
      s.vertex(x+bx,y-r,z+bz,base) s.vertex(ex+bx*0.65,ey,ez+bz*0.65,tip) s.vertex(ex+ax*0.65,ey,ez+az*0.65,tip)
      if level==0 {
         s.vertex(ex+ax*0.65,ey,ez+az*0.65,tip) s.vertex(ex+bx*0.65,ey,ez+bz*0.65,tip) s.vertex(ex,ey+r,ez,tip)
      }
   }
   if level>0 {
      _coral(ex,ey,ez,len*0.81,a*0.62-0.32-0.5*_random(seed),u,v,level-1,seed*2)
      _coral(ex,ey,ez,len*0.74,a*0.72+0.39+0.48*_random(seed+3),u,v,level-1,seed*2+1)
   }
}

fn _fan(f64 x,f64 y,f64 z,int seed,bool rose,f64 t) {
   for j in range(14) {
      def f64 a=float(j)*2.4,r=_random(seed+13*j),h=0.22+0.51*r
      def f64 u=cos(a),v=sin(a),dx=0.056*v,dz= -0.056*u
      def f64 tx=x+0.58*h*u+0.085*sin(t*1.7+x+z+h),tz=z+0.58*h*v
      def int base=_ink(rose ? 0xde2350 : 0x117662,0.66+r*0.38)
      def int tip=_ink(rose ? 0xff829d : 0x89ffb0,0.65+0.44*r)
      s.vertex(x+dx+0.11*u,y-0.12,z+dz+0.11*v,base)
      s.vertex(x-dx+0.11*u,y-0.12,z-dz+0.11*v,base)
      s.vertex(tx,y+h,tz,tip)
   }
}

fn _column(f64 x,f64 y,f64 z,int seed,f64 t,f64 px,f64 py,f64 pz) {
   def f64 h=(island.sea-y-0.36)*(0.55+0.44*_random(seed)),phase=t*0.72+x*0.6+z*0.41
   mut f64 ax=x,ay=y-0.11,az=z
   for k in range(17) {
      def f64 f=float(k+1)/17.0,angle=float(k)*2.4+float(seed)
      def f64 sy=y+h*f,sx=x+f*(0.35+0.54*sin(phase+f*4.0)),sz=z+0.37*f*cos(phase*0.8+3.1*f)
      def f64 dx=sx-px,dy=sy-py,dz=sz-pz,d2=dx*dx+dy*dy+dz*dz
      def f64 push=0.8*max(0.0,1.0-d2*0.36)/sqrt(0.04+d2)
      def f64 bx=sx+dx*push,by=sy,bz=sz+dz*push
      def f64 u=cos(angle),v=sin(angle),width=0.08+0.094*sin(f*3.14)
      def f64 len=(0.45+0.52*_random(seed*11+k))*(1.0-0.66*f*f)
      def f64 mx=bx+u*len*0.55,my=by+0.12,mz=bz+v*len*0.55
      def f64 tx=bx+u*len+0.19*sin(phase+f*4.0),ty=by+len*(0.39+0.23*sin(phase+angle)),tz=bz+v*len
      def int stem=_ink(0x236148,0.68+0.44*f),base=_ink(0x118369,0.43+0.54*f)
      def int light=_ink(seed%3==0 ? 0x8ad65d : 0x43dea2,0.49+0.43*f+0.17*u)
      def int rim=_ink(0xb9f979,0.58+0.39*f)
      for axis in range(2) {
         def f64 rx=axis==0 ? 0.035 : 0.0,rz=axis==1 ? 0.035 : 0.0
         s.vertex(ax-rx,ay,az-rz,stem) s.vertex(ax+rx,ay,az+rz,stem) s.vertex(bx+rx,by,bz+rz,stem)
         s.vertex(ax-rx,ay,az-rz,stem) s.vertex(bx+rx,by,bz+rz,stem) s.vertex(bx-rx,by,bz-rz,stem)
         def f64 side=axis==0 ? width : -width
         def int face=axis==0 ? base : light
         s.vertex(bx,by,bz,base) s.vertex(mx+v*side,my+side*0.63,mz-u*side,face) s.vertex(mx,my+0.085,mz,light)
         s.vertex(mx,my+0.085,mz,light) s.vertex(mx+v*side,my+side*0.63,mz-u*side,face) s.vertex(tx,ty,tz,rim)
      }
      ax=bx ay=by az=bz
   }
}

fn _vent(f64 x,f64 z,f64 t) {
   def f64 y=_bed(x,z)
   _stone(x,y,z,0.52,0.7,8)
   for i in range(24) {
      def f64 phase=t*0.19+_random(i),f=phase-floor(phase),r=0.013+0.043*_random(i+21)
      def f64 bx=x+0.17*sin(float(i)*9.1+t*1.32)+f*0.34,by=y+0.5+(island.sea-y-0.6)*f,bz=z+0.16*cos(float(i)+f*17.0)
      for j in range(7) {
         def f64 a=float(j)*0.8975979,b=a+0.8975979
         def int c=j==2 ? 0xffffffff : 0xffcfb456
         s.vertex(bx+r*cos(a),by+r*sin(a),bz,c) s.vertex(bx+r*cos(b),by+r*sin(b),bz,c) s.vertex(bx,by,bz+r,0xff90802c)
      }
   }
}

fn draw(f64 t,f64 x,f64 y,f64 z) {
   ;; On the island the later water pass supplies the exact wave clock.
   ;; Static landscapes still get a volume when no meadow is dispatched.
   #if comptime { os()=="web" } {
      if water.mode>0 { _=_web_liquid(island.sea,t,water.density,water.caustics) }
   } else {
      if !game.in_subview() { liquid_fx.region([water.sea(island.sea)],island.sea,t,weather.coverage(),weather.speed(),weather.coverage()) }
   }
   _dunes()
   for i in range(78) {
      def f64 px= -80.0+(i%2==0 ? -1.0 : 1.0)*(2.6+11.0*_random(i+6)),pz= -83.4-25.0*_random(i+99)
      def f64 py=_bed(px,pz),r=_random(i+26)
      if i%2==0 || i%5==1 { _column(px,py,pz,i,t,x,y,z) }
      if i%3==0 { _stone(px,py,pz,0.47+1.77*r,0.35+1.68*r,i) }
   }
   for i in range(38) {
      def f64 px= -80.0+(i%2==0 ? -1.0 : 1.0)*(1.55+7.6*_random(i+35)),pz= -86.1-15.0*_random(i+132)
      def f64 py=_bed(px,pz),a=2.8*_random(i+12)
      if i%3!=1 { _coral(px,py-0.06,pz,0.34+0.36*_random(i),0.0,cos(a),sin(a),3,i) }
      for j in range(10) {
         def f64 u=px+1.35*sin(float(j)*2.4)*_random(i+j),v=pz+1.35*cos(float(j)*2.4)*_random(i+j+7)
         _fan(u,_bed(u,v),v,i*11+j,i%4==1,t)
      }
   }
   _vent(-77.6,-90.0,t) _vent(-83.1,-94.5,t)
   s.flush()
}

;; Body stations run nose to tail. The last three flex in the same frame
;; as the tail fork. Solid axes are restored for the rest of the school.
def list _stations=[[1.66,0.01,0.00],[1.30,0.19,0.02],[0.68,0.32,0.00],[0.04,0.35,0.00],[-0.74,0.24,0.0],[-1.42,0.075,0.04],[-1.7,0.028,0.08]]

fn shark(f64 x,f64 y,f64 z,f64 u,f64 v,f64 t) {
   s.axes([x,y,z],[u,0.0,v],[0.0,1.0,0.0],[-v,0.0,u])
   def f64 flex=0.28*sin(t*4.8)
   def int slate=0xff80512b,fin=0xff684426,pearl=0xffd8e9da
   for j in range(6) {
      def list a=_stations[j],b=_stations[j+1]
      def f64 ax=float(a[0]),ar=float(a[1]),ay=float(a[2]),az=flex*max(0.0,-ax-0.65)
      def f64 bx=float(b[0]),br=float(b[1]),by=float(b[2]),bz=flex*max(0.0,-bx-0.65)
      for k in range(8) {
         def f64 angle=float(k)*0.78539816+0.39269908,c=cos(angle),d=sin(angle),e=cos(angle+0.78539816),f=sin(angle+0.78539816)
         def int face=c+e< -0.5 ? pearl : (c+e<0.7 ? 0xffae8760 : slate)
         s.quad3(ax,ay+c*ar,az+d*ar*0.91,bx,by+c*br,bz+d*br*0.91,bx,by+e*br,bz+f*br*0.91,ax,ay+e*ar,az+f*ar*0.91,0.0,c+e,d+f,face,0,0.45)
      }
   }
   for side in [-1.0,1.0] {
      def f64 h=float(side)
      s.tri3(0.33,0.29,0.0,-0.27,0.87,0.0,-0.34,0.25,0.0,0.0,0.0,h,fin,0,0.45)
      s.tri3(0.56,-0.05,0.24*h,-0.49,-0.28,1.03*h,-0.06,-0.09,0.24*h,0.0,h,0.0,slate,0,0.5)
      s.tri3(-1.36,0.04,flex*0.71,-2.14,0.76,flex*1.48,-1.7,0.04,flex*1.05,0.0,0.0,h,fin,0,0.5)
      s.tri3(-1.36,0.04,flex*0.71,-1.7,0.04,flex*1.05,-1.98,-0.40,flex*1.36,0.0,0.0,h,slate,0,0.5)
      s.quad3(1.0,0.05,h*0.236,1.06,0.10,h*0.227,1.12,0.055,h*0.222,1.06,0.0,h*0.227,0.0,0.0,h,0xff21150c,0,0.2)
      for slit in range(4) {
         def f64 a=0.72-0.068*float(slit)
         s.tri3(a,0.12,h*0.289,a-0.026,0.0,h*0.303,a+0.014,-0.095,h*0.29,0.0,0.0,h,fin,0,0.8)
      }
   }
   s.axes([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0])
}
