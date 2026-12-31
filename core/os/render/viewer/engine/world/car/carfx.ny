;; What the car leaves in the world: tyre marks, smoke, dust, gravel, spray,
;; exhaust flame, nitro and light trails. Marks are a bounded ribbon with soft
;; edges whose strength follows the slip. Puffs are soft discs turned to the
;; eye, kept in one flat ring, and every rate is per second, so the look does
;; not change with the frame rate.
module core.os.render.viewer.engine.world.car.carfx(tread,update,draw,burst,smoke,flame,levels,limiter,release)
use core
use core.math (abs,sqrt,sin,cos,exp)
use core.tbuf (f64buf_new)
use core.os.render.viewer.engine.world.car.carview as view
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh (low,high,read_f,write_f)
use core.os.render as gfx
use core.os.render.viewer.base.shared (store_vertex64_typed,OFF_X,OFF_Y,OFF_Z,OFF_U,OFF_V,OFF_C)
use core.os.render.viewer.engine.world.player.practice as tuning
use core.os.sound.game.motor as motor

;; Marks: two triangles a step. The shader draws the ribs, the grain and the
;; soft torn edge (band 13 of effectColor in lit.frag.glsl).
def int STEP=6
def int LIMIT=21600

;; Puffs, sixteen slots each: position 3, velocity 3, age, span, size at
;; birth and death, colour, strength, fall, drag, kind (0 puff, 1 chip,
;; 2 streak, 3 fire, 4 glowing gas).
def int PUFFS=1400
def int SLOT=16
def int DISC=9
def int DRAWN=60000

;; Light trails: past places of two tail lamps.
def int TAIL=34
mut bool _bike=false
mut ptr _marks=0
mut ptr _air=0
mut ptr _verts=0

;; Puffs by distance, for painting far to near.
def int BANDS=128
mut ptr _band=0
mut ptr _link=0
mut int _at=0
mut int _used=0
mut int _next=0
mut int _live_count=0
mut int _count=0
mut list _last=[]
mut list _due=[]
mut list _trail=[]
mut dict _motor_signals={}
mut f64 _glow=0.0
mut f64 _blow=0.0
mut f64 _pop=0.0
mut f64 _shifts=0.0
mut f64 _clock=0.0
mut int _seed=7919

fn levels(f64 engine,f64 tyres,f64 wind) { "How loud the driver wants each part of the car." motor.levels(engine,tyres,wind) }

fn _rand() f64 {
   _seed=(_seed*1103515245+12345)&0x7fffffff
   float((_seed>>8)&65535)/65536.0
}

fn _spread() f64 { 2.0*_rand()-1.0 }

fn _tint(int color,f64 a) int { (color&0xffffff)|(int(255.0*low(1.0,high(0.0,a)))<<24) }

;; ---- Marks ---------------------------------------------------------------------
fn _put(list p,int side,int color,f64 along) {
   ;; Band 13 of effectColor: rubber laid down across -1..1, metres along.
   store_vertex64_typed(_marks,_at,float(p[0]),float(p[1]),float(p[2]),104.0+float(side),along,color)
   _at+=1
}

fn _wear() {
   ;; The oldest marks thin out ahead of the writer instead of vanishing.
   if _used<LIMIT { return }
   for k in range(1,9) {
      def int from=(_at+k*24*STEP)%LIMIT
      for i in range(STEP) {
         def ptr o=_marks+(from+i)*gfx.VERTEX_STRIDE
         def int c=load32(o,OFF_C),a=(c>>24)&255
         store32(o,(c&0xffffff)|(((a*3)/4)<<24),OFF_C)
      }
   }
}

fn tread(ptr v,int i,int axis) f64 {
   "World coordinate of the visible tread. The bike has one tyre per axle."
   def int w=car.wheel(i)
   def f64 p=read_f(v,w+9+axis)
   if read_f(v,spec.MOTORCYCLE)<0.5 { return p }
   def int other=car.wheel(i^1)
   if read_f(v,other+8)>0.5 { return 0.5*(p+read_f(v,other+9+axis)) }
   ;; A virtual support can leave the surface at a kerb.
   def f64 track=read_f(v,i<2 ? spec.TRACK_F : spec.TRACK_R)
   p+(i%2==0 ? -track : track)*car.axis_x(v,axis)
}

fn _mark(ptr v,int w,int i,int color,f64 want) {
   ;; The ribbon lies across the way the patch travels, so a sideways car
   ;; draws a wide smear and a braking one two narrow lines.
   def f64 nx=read_f(v,w+12),ny=read_f(v,w+13),nz=read_f(v,w+14)
   def f64 x=tread(v,i,0)+nx*0.012,y=tread(v,i,1)+ny*0.012,z=tread(v,i,2)+nz*0.012
   mut f64 dx=read_f(v,w+23),dy=read_f(v,w+24),dz=read_f(v,w+25)
   mut f64 ax=dy*nz-dz*ny,ay=dz*nx-dx*nz,az=dx*ny-dy*nx
   def prev=_last[i]
   mut f64 half=_bike ? (i<2 ? 0.039 : 0.056) : read_f(v,spec.WHEEL_W)*0.5,along=0.0,strength=0.0
   if prev.len==7 {
      def f64 gx=x-float(prev[2][0]),gy=y-float(prev[2][1]),gz=z-float(prev[2][2]),gap=sqrt(gx*gx+gy*gy+gz*gz)
      def f64 tx=gx/high(gap,0.0001),ty=gy/high(gap,0.0001),tz=gz/high(gap,0.0001)
      ;; Short steps in a bend, long ones on the straight.
      def f64 bend=1.0-abs(tx*float(prev[6][0])+ty*float(prev[6][1])+tz*float(prev[6][2]))
      if gap<(bend<0.0006 && want>0.0 ? 0.55 : 0.20) { return }
      if gap>4.0 { _last[i]=[] return }
      def f64 turned=abs(tx*ax+ty*ay+tz*az)
      ax=ty*nz-tz*ny ay=tz*nx-tx*nz az=tx*ny-ty*nx
      half=float(prev[5])+(half*(1.0+0.75*turned)-float(prev[5]))*(1.0-exp(-gap/0.35))
      along=float(prev[4])+gap
      strength=float(prev[3])+(want-float(prev[3]))*(1.0-exp(-gap/(want>float(prev[3]) ? 0.45 : 0.8)))
      if want<=0.0 { strength=0.0 }
      dx=tx dy=ty dz=tz
   }
   def f64 b=1.10*half
   def row=[[x+ax*b,y+ay*b,z+az*b],[x-ax*b,y-ay*b,z-az*b],[x,y,z],strength,along>4096.0 ? along-4096.0 : along,half,[dx,dy,dz]]
   if prev.len==7 {
      if _at+STEP>LIMIT { _at=0 }
      _wear()
      def int near=_tint(color,strength),far=_tint(color,float(prev[3]))
      def f64 was=along-high(0.0001,along-float(prev[4]))
      _put(prev[0],-1,far,was) _put(prev[1],1,far,was) _put(row[0],-1,near,along)
      _put(row[0],-1,near,along) _put(prev[1],1,far,was) _put(row[1],1,near,along)
      if _used<_at { _used=_at }
   }
   _last[i]=row
}

;; ---- Puffs ----------------------------------------------------------------------
fn _puff(f64 x,f64 y,f64 z,f64 vx,f64 vy,f64 vz,f64 span,f64 from,f64 to,int color,f64 strength,f64 fall,f64 drag,int kind) {
   def int o=SLOT*_next
   _next=(_next+1)%PUFFS
   if read_f(_air,o+6)>=read_f(_air,o+7) { _live_count+=1 }
   write_f(_air,o,x) write_f(_air,o+1,y) write_f(_air,o+2,z) write_f(_air,o+3,vx) write_f(_air,o+4,vy) write_f(_air,o+5,vz)
   write_f(_air,o+6,0.0) write_f(_air,o+7,span) write_f(_air,o+8,from) write_f(_air,o+9,to) write_f(_air,o+10,float(color&0xffffff))
   write_f(_air,o+11,strength) write_f(_air,o+12,fall) write_f(_air,o+13,drag) write_f(_air,o+14,float(kind))
}

@inline
fn _write_vp(ptr off,f64 x,f64 y,f64 z,f64 u,f64 v,int color) {
   store32_f32(off,x,OFF_X)
   store32_f32(off,y,OFF_Y)
   store32_f32(off,z,OFF_Z)
   store32_f32(off,u,OFF_U)
   store32_f32(off,v,OFF_V)
   store32(off,color,OFF_C)
}

@inline
fn _write_v(ptr buf,int idx,f64 x,f64 y,f64 z,f64 u,f64 v,int color) {
   _write_vp(buf+idx*gfx.VERTEX_STRIDE,x,y,z,u,v,color)
}

@inline
fn _corner(f64 x,f64 y,f64 z,int color) {
   _write_v(_verts,_count,x,y,z,0.0,0.0,color)
   _count+=1
}

@inline
fn _card(f64 x,f64 y,f64 z,f64 r,int color,f64 a,int band,int seed,f64 rx,f64 rz,f64 ux,f64 uy,f64 uz) {
   ;; One quad to the eye. Band 1 is the shader's lit, noise-eaten puff and
   ;; band 3 its soft glow.
   if _count+6>DRAWN || a<0.004 { return }
   ;; Backends without the procedural particle shader need the radial
   ;; alpha in the geometry. A raw textured quad would be a solid square.
   if !gfx.vk_available() {
      _disc(x,y,z,r,color,a*0.72,rx,0.0,rz,ux,uy,uz,float(seed)*0.43,band==1 ? 0.65 : 0.0)
      return
   }
   def int c=_tint(color,a)
   def f64 u=8.0*float(band),w=4.0*float(seed)
   def f64 ax=rx*r,az=rz*r,bx=ux*r,by=uy*r,bz=uz*r
   def f64 u0=u-1.0,u1=u+1.0,w0=w-1.0,w1=w+1.0
   def f64 x0=x-ax-bx,y0=y-by,z0=z-az-bz
   def f64 x1=x+ax-bx,z1=z+az-bz
   def f64 x2=x+ax+bx,y2=y+by,z2=z+az+bz
   def f64 x3=x-ax+bx,z3=z-az+bz
   def ptr p=_verts+_count*gfx.VERTEX_STRIDE
   def int S=gfx.VERTEX_STRIDE
   _write_vp(p,x0,y0,z0,u0,w0,c)
   _write_vp(p+S,x1,y0,z1,u1,w0,c)
   _write_vp(p+2*S,x2,y2,z2,u1,w1,c)
   _write_vp(p+3*S,x0,y0,z0,u0,w0,c)
   _write_vp(p+4*S,x2,y2,z2,u1,w1,c)
   _write_vp(p+5*S,x3,y2,z3,u0,w1,c)
   _count+=6
}

@inline
fn _spot(f64 x,f64 y,f64 z,int color,f64 u,f64 w) {
   _write_v(_verts,_count,x,y,z,u,w,color)
   _count+=1
}

fn _shade(int color,f64 k) int {
   def int r=int(low(255.0,float(color&255)*k)),g=int(low(255.0,float((color>>8)&255)*k)),b=int(low(255.0,float((color>>16)&255)*k))
   r|(g<<8)|(b<<16)
}

fn _disc(f64 x,f64 y,f64 z,f64 r,int color,f64 a,f64 rx,f64 ry,f64 rz,f64 ux,f64 uy,f64 uz,f64 turn=0.0,f64 volume=0.0) {
   ;; A soft disc. With `volume` it is lit from above, dark underneath and
   ;; not quite round, so a cloud of them has shape.
   if _count+9*DISC>DRAWN || a<0.004 { return }
   def int mid=_tint(color,a)
   def f64 dc=0.766044443118978,ds=0.6427876096865394
   def f64 c0=cos(turn),s0=sin(turn)
   mut f64 c=c0,s=s0
   mut f64 c2p=1.0,s2p=0.0,c3p=1.0,s3p=0.0
   if volume>0.0 {
      def f64 a2=turn*5.0,a3=-turn*3.0
      c2p=cos(a2) s2p=sin(a2) c3p=cos(a3) s3p=sin(a3)
   }
   mut f64 px=0.0,py=0.0,pz=0.0
   mut int was=0
   for i in range(DISC+1) {
      if i==DISC { c=c0 s=s0 }
      mut f64 q=r
      if volume>0.0 {
         def f64 s2b=2.0*s*c,c2b=c*c-s*s
         def f64 s3b=s*(3.0-4.0*s*s),c3b=c*(4.0*c*c-3.0)
         q=r*(1.0+0.24*volume*(s2b*c2p+c2b*s2p)+0.13*volume*(s3b*c3p+c3b*s3p))
      }
      def f64 nx=x+rx*c*q+ux*s*q,ny=y+ry*c*q+uy*s*q,nz=z+rz*c*q+uz*s*q
      def int rim=volume>0.0 ? _shade(color,1.0+volume*(s>0.0 ? 0.30*s : 0.55*s)) : color&0xffffff
      if i>0 {
         if volume>0.0 {
            ;; A bend half way out: thick in the middle, then a long soft edge.
            def int in0=_tint(was,a*0.46),in1=_tint(rim,a*0.46)
            def f64 ax=x+0.48*(px-x),ay=y+0.48*(py-y),az=z+0.48*(pz-z),bx=x+0.48*(nx-x),by=y+0.48*(ny-y),bz=z+0.48*(nz-z)
            _corner(x,y,z,mid) _corner(ax,ay,az,in0) _corner(bx,by,bz,in1)
            _corner(ax,ay,az,in0) _corner(px,py,pz,was) _corner(nx,ny,nz,rim)
            _corner(ax,ay,az,in0) _corner(nx,ny,nz,rim) _corner(bx,by,bz,in1)
         } else { _corner(x,y,z,mid) _corner(px,py,pz,was) _corner(nx,ny,nz,rim) }
      }
      px=nx py=ny pz=nz was=rim
      def f64 nc=c*dc-s*ds,ns=s*dc+c*ds
      c=nc s=ns
   }
}

@inline
fn _streak(f64 x,f64 y,f64 z,f64 ax,f64 ay,f64 az,f64 bx,f64 by,f64 bz,int color,f64 a) {
   ;; A blade from x along a, b wide at the root, clear at the tip.
   if _count+3>DRAWN { return }
   def int c=_tint(color,a)
   def ptr p=_verts+_count*gfx.VERTEX_STRIDE
   def int S=gfx.VERTEX_STRIDE
   _write_vp(p,x-bx,y-by,z-bz,0.0,0.0,c)
   _write_vp(p+S,x+bx,y+by,z+bz,0.0,0.0,c)
   _write_vp(p+2*S,x+ax,y+ay,z+az,0.0,0.0,color&0xffffff)
   _count+=3
}

fn _wheel(ptr v,int i,f64 dt) f64 {
   def int w=car.wheel(i),mat=int(read_f(v,w+29))
   if read_f(v,w+8)<0.5 { _last[i]=[] return 0.0 }
   def f64 pace=car.speed(v),fx=read_f(v,w+15),fy=read_f(v,w+16),load=read_f(v,w+1)
   def f64 share=sqrt(fx*fx+fy*fy)/high(400.0,load)
   ;; Sliding speed times how hard the patch is working.
   def f64 slip=low(1.0,high(0.0,read_f(v,w+20)*low(1.2,share)-0.8)/5.5)
   def bool dirt=mat>=2 && mat!=6,water=read_f(v,w+38)>0.0
   if dirt && pace>0.6 { _mark(v,w,i,mat==5 ? 0xb8b0a8 : (mat==4 ? 0x18283a : 0x2e4054),0.34+0.50*slip) }
   elif slip>(_last[i].len>0 ? 0.015 : 0.05) && !water { _mark(v,w,i,0x101012,low(0.92,0.14+1.05*slip)) }
   else {
      ;; Runs out to nothing instead of ending in a square edge.
      if _last[i].len>0 && !water { _mark(v,w,i,0x101012,0.0) }
      _last[i]=[]
   }
   def f64 rate=water ? 70.0*low(1.0,pace/9.0) : (dirt ? 46.0*low(1.0,pace/14.0)+34.0*slip : 34.0*high(0.0,slip-0.06)*(1.15-0.3*low(1.0,pace/30.0)))
   _due[i]=low(5.0,float(_due[i])+rate*dt)
   if rate<=0.0 { _due[i]=0.0 }
   ;; Thrown back along the tread, and out of the slide.
   def f64 spin=(read_f(v,w+2)*car.radius(v,i)-car.forward_speed(v))*0.16
   def f64 dx=read_f(v,w+23),dz=read_f(v,w+25),carry=dirt ? 0.20 : 0.26
   while float(_due[i])>=1.0 {
      _due[i]=float(_due[i])-1.0
      def f64 x=tread(v,i,0)+0.12*_spread(),y=tread(v,i,1)+0.06,z=tread(v,i,2)+0.12*_spread()
      def f64 vx=read_f(v,car.VEL)*carry-dx*spin+0.55*_spread(),vz=read_f(v,car.VEL+2)*carry-dz*spin+0.55*_spread()
      if water {
         _puff(x,y,z,vx*1.6,2.4+2.2*_rand(),vz*1.6,0.55,0.06,0.42,0xf4ead8,0.42,9.0,0.6,0)
      } elif dirt {
         def int ink=mat==5 ? 0xf6f2ee : (mat==4 ? 0x2c4258 : (mat==2 ? 0x98a2aa : (mat==7 ? 0x5a8088 : 0x7ea2c4)))
         _puff(x,y,z,vx,0.7+0.9*_rand(),vz,1.5+1.3*_rand(),0.24,1.45+1.1*_rand(),ink,(mat==4 ? 0.22 : 0.32)+0.14*slip,0.02,1.5,0)
         if _rand()<0.35+0.45*slip { _puff(x,y,z,vx*2.0-dx*pace*0.10,1.6+2.8*_rand(),vz*2.0-dz*pace*0.10,0.7,0.018+0.026*_rand(),0.018,mat==5 ? 0xffffff : 0x32465a,0.95,9.81,0.1,1) }
      } else {
         ;; Burnt rubber: thick and low at the tread, then a tall slow cloud
         ;; that hangs over the bend after the car has gone.
         def f64 lag=dt*_rand(),px=x-read_f(v,car.VEL)*lag,pz=z-read_f(v,car.VEL+2)*lag
         _puff(px,y+0.02,pz,vx,0.35+0.75*_rand(),vz,1.1+1.9*slip+0.8*_rand(),0.17+0.05*_rand(),0.75+1.35*slip+0.5*_rand(),0xf0ece8,0.16+0.26*slip,-0.30,1.5,0)
         if _rand()<slip { _puff(px,y,pz,vx*0.55,0.22,vz*0.55,0.34+0.20*_rand(),0.12,0.42,0xf6f4f2,0.42,-0.2,2.6,0) }
      }
   }
   slip
}

fn burst(list at,list n,int count,int kind) {
   "Sparks (0) or crumbs of glass (1) thrown from a place about the direction n."
   if !_air { return }
   for i in range(count) {
      def f64 go=kind==0 ? 2.5+6.5*_rand() : 0.8+2.2*_rand(),wide=kind==0 ? 0.9 : 0.8
      def f64 vx=float(n[0])*go*0.5+go*wide*_spread(),vy=float(n[1])*go*0.5+go*(0.25+0.6*_rand()),vz=float(n[2])*go*0.5+go*wide*_spread()
      if kind==0 { _puff(float(at[0]),float(at[1]),float(at[2]),vx,vy,vz,0.22+0.35*_rand(),0.011,0.0,_rand()<0.4 ? 0xa0f0ff : 0x40a8ff,1.0,9.81,0.6,2) }
      else { _puff(float(at[0])+0.1*_spread(),float(at[1])+0.06*_spread(),float(at[2])+0.1*_spread(),vx,vy,vz,0.8+0.4*_rand(),0.012+0.014*_rand(),0.01,0xe8dcc8,0.8,9.81,0.2,1) }
   }
}

fn smoke(list at,f64 dark) {
   if !_air { return }
   def int g=int(150.0-118.0*dark)
   _puff(float(at[0])+0.12*_spread(),float(at[1]),float(at[2])+0.12*_spread(),0.3*_spread(),1.1+0.6*_rand(),0.3*_spread(),1.7+0.8*_rand(),0.16,0.95+0.5*_rand(),g|(g<<8)|(g<<16),0.22+0.22*dark,-0.45,0.8,0)
}

fn flame(list at,f64 size) {
   "One lick of fire: white and yellow at the root, orange and then dark red as it climbs and thins."
   if !_air { return }
   def f64 x=float(at[0]),y=float(at[1]),z=float(at[2]),k=_rand()
   _puff(x,y,z,0.5*_spread(),1.6+1.5*_rand(),0.5*_spread(),0.34+0.34*_rand(),0.30*size,0.05,k<0.30 ? 0x9ae8ff : (k<0.72 ? 0x30a0ff : 0x1c50f0),0.62,-1.6,0.7,3)
   if k<0.22 { _puff(x,y,z,0.9*_spread(),2.6+2.4*_rand(),0.9*_spread(),0.7+0.7*_rand(),0.010,0.0,0x50b8ff,1.0,-0.8,0.5,2) }
}

fn _mount(ptr v,f64 x,f64 y,f64 z) list {
   ;; Only the bike has an additional visual bank. Car effects also run
   ;; in headless simulations where no render frame has been prepared.
   if _bike && view.ready() { return view.point_out(x,y,z) }
   [car.world_point(v,x,y,z,0),car.world_point(v,x,y,z,1),car.world_point(v,x,y,z,2)]
}

fn _jet(ptr v) list {
   ;; The bike nozzle rises 14 mm over its last 40 mm. Follow the
   ;; displayed frame, including the lean around the tyre contact line.
   if !_bike || !view.ready() { return [-car.axis_z(v,0),-car.axis_z(v,1),-car.axis_z(v,2)] }
   def m=view.pose()
   mut list dir=[]
   for k in range(3) { dir=dir.append((0.35*float(m[6+k])-float(m[10+k]))/sqrt(1.1225)) }
   dir
}

fn _exhaust(ptr v,list pipes,bool pop,f64 nitro,f64 dt) {
   def f64 vx=read_f(v,car.VEL),vy=read_f(v,car.VEL+1),vz=read_f(v,car.VEL+2)
   if !pop && nitro<=0.0 { _due[4]=0.0 return }
   def jet=_jet(v)
   def f64 bx=float(jet[0]),by=float(jet[1]),bz=float(jet[2])
   ;; Fractional emission time belongs to the engine. Sharing a running
   ;; remainder between pipes starved one outlet at high frame rates.
   def f64 due=nitro>0.0 ? float(_due[4])+64.0*dt : 0.0
   def int count=int(due)
   _due[4]=due-float(count)
   for p in pipes {
      def origin=_mount(v,float(p[0]),float(p[1]),float(p[2]))
      def f64 x=float(origin[0]),y=float(origin[1]),z=float(origin[2])
      if pop {
         for k in range(5) {
            def f64 out=1.5+4.0*_rand()
            _puff(x,y,z,vx+bx*out+0.4*_spread(),vy+by*out+0.4*_spread(),vz+bz*out+0.4*_spread(),0.10+0.09*_rand(),0.17,0.07,k<2 ? 0xc8f4ff : 0x2a8cff,0.9,0.0,0.5,4)
         }
         _puff(x,y,z,vx*0.6+bx,vy+0.3,vz*0.6+bz,0.7,0.10,0.55,0x9a9a9c,0.18,-0.3,1.4,0)
      }
      for k in range(count) {
         def f64 out=5.0+4.5*_rand(),lag=_rand()*dt,offset=_bike ? 0.12 : 0.5
         _puff(x-vx*lag+bx*offset,y-vy*lag+by*offset,z-vz*lag+bz*offset,vx+bx*out,vy+by*out,vz+bz*out,0.09+0.06*_rand(),0.13,0.04,_rand()<0.4 ? 0xffefd2 : 0xff844a,0.30*nitro,0.0,0.3,4)
      }
   }
}

fn _tails(ptr v,list lamps,bool on,f64 dt) {
   ;; The lamps smear into two lines while the car is really moving.
   _glow+=((on ? low(1.0,high(0.0,car.speed(v)-9.0)/14.0) : 0.0)-_glow)*(1.0-exp(-(on ? 7.0 : 4.0)*dt))
   if _glow<0.01 { _trail=[] return }
   mut list spot=[]
   for p in lamps {
      def f64 half=_bike ? 0.017 : 0.075
      for h in [half,-half] {
         spot=spot.extend(_mount(v,float(p[0]),float(p[1])+float(h),float(p[2])-(_bike ? 0.030 : 0.0)))
      }
   }
   ;; Losing a lamp changes both the count and the order of the emitters.
   ;; Never join the surviving right lamp to the old left-hand ribbon.
   if _trail.len>0 && _trail[_trail.len-1].len!=spot.len { _trail=[] }
   if spot.len>0 { _trail=_trail.append(spot) }
   if _trail.len>TAIL { _trail=_trail[_trail.len-TAIL:_trail.len] }
}

fn limiter(ptr v) f64 {
   "Strength of the cut over the final 2.5 percent of the rev range."
   def f64 rev=read_f(v,car.ENG_OMEGA)/high(1.0,read_f(v,spec.REDLINE))
   low(1.0,high(0.0,(rev-0.975)/0.025))
}

fn update(ptr v,f64 dt,f64 impact,bool driving,list pipes,list lamps,bool lit,int engine=0) {
   if !_marks {
      _marks=malloc(LIMIT*gfx.VERTEX_STRIDE) _verts=malloc(DRAWN*gfx.VERTEX_STRIDE) _air=f64buf_new(PUFFS*SLOT) _band=malloc(4*BANDS) _link=malloc(4*PUFFS)
      for i in range(DRAWN) { store_vertex64_typed(_verts,i,0.0,0.0,0.0,0.0,0.0,0) }
      for i in range(PUFFS*SLOT) { write_f(_air,i,0.0) }
      _last=[[],[],[],[]] _due=[0.0,0.0,0.0,0.0,0.0]
   }
   def bool bike=read_f(v,spec.MOTORCYCLE)>0.5
   if bike!=_bike { _last=[[],[],[],[]] _due=[0.0,0.0,0.0,0.0,0.0] _bike=bike }
   _clock+=dt
   mut f64 energy=0.0,bump=0.0
   mut bool loose=false
   for i in range(4) {
      def int w=car.wheel(i),mat=int(read_f(v,w+29))
      ;; One ribbon, at the rear patch. A stopped or briefly lifted
      ;; support must end its stroke instead of bridging across a jump.
      if bike && (i<2 || (i==3 && read_f(v,car.wheel(2)+8)>0.5)) {
         if _last[i].len>0 { _last[i]=[] }
         _due[i]=0.0
      } else { energy=high(energy,_wheel(v,i,dt)) }
      if read_f(v,w+8)<0.5 { continue }
      loose=loose || (mat>=2 && mat!=6)
      if read_f(v,w)<read_f(v,spec.TRAVEL)*(1.0-read_f(v,spec.RUBBER)) { bump=high(bump,low(1.0,read_f(v,w+21)/3.0)) }
   }
   ;; Bodywork dragged along the ground throws sparks.
   def f64 scrape=low(1.0,read_f(v,car.ENV+5)/16000.0)
   if scrape>0.08 && car.speed(v)>2.5 { for w in range(int(1.0+3.0*scrape)) { burst([read_f(v,car.CONTACT+9),read_f(v,car.CONTACT+10)+0.03,read_f(v,car.CONTACT+11)],[-0.1*read_f(v,car.VEL),0.4,-0.1*read_f(v,car.VEL+2)],1,0) } }
   def bool fire=read_f(v,car.ENG_POP)>_pop,change=read_f(v,car.ENG_SHIFTS)>_shifts
   def f64 nitro=car.nitro(v),kick=fire ? 1.0 : 0.0
   _exhaust(v,pipes,fire || (change && read_f(v,car.IN+1)>0.7),nitro,dt)
   _tails(v,lamps,driving && (nitro>0.0 || (lit && car.drift(v)>0.35)),dt)
   _shifts=read_f(v,car.ENG_SHIFTS)
   def bool flutter=read_f(v,car.ENG_BLOW)>_blow
   _pop=read_f(v,car.ENG_POP) _blow=read_f(v,car.ENG_BLOW)
   if _live_count>0 {
      mut int left=_live_count
      mut f64 last_drag=-1.0,last_slow=1.0
      mut int i=0
      while i<PUFFS {
         if left<=0 { break }
         def int o=SLOT*i
         def f64 age=read_f(_air,o+6),span=read_f(_air,o+7)
         if age>=span { i+=1 continue }
         left-=1
         def f64 drag=read_f(_air,o+13)
         if drag!=last_drag { last_drag=drag last_slow=exp(-drag*dt) }
         def f64 slow=last_slow
         def f64 next_age=age+dt
         write_f(_air,o+6,next_age)
         if next_age>=span { _live_count-=1 }
         def f64 vy=read_f(_air,o+4)-read_f(_air,o+12)*dt
         mut f64 nvx=read_f(_air,o+3)*slow,nvz=read_f(_air,o+5)*slow
         def f64 nvy=vy*slow
         def f64 px=read_f(_air,o),py=read_f(_air,o+1),pz=read_f(_air,o+2)
         if read_f(_air,o+14)<0.5 {
            ;; Smoke curls: slow eddies a few metres wide, and a light wind.
            def f64 soft=dt*low(1.0,next_age*2.0)
            nvx+=soft*(0.55+1.1*sin(1.7*pz+1.3*py+0.9*_clock)) nvz+=soft*(0.20+1.1*sin(1.9*px-1.1*py-0.7*_clock))
         }
         write_f(_air,o+3,nvx) write_f(_air,o+4,nvy) write_f(_air,o+5,nvz)
         write_f(_air,o,px+nvx*dt)
         write_f(_air,o+1,py+nvy*dt)
         write_f(_air,o+2,pz+nvz*dt)
         i+=1
      }
   }
   if driving {
      def dict sig=_motor_signals
      sig["engine"]=engine
      sig["rpm"]=car.rpm(v)
      sig["load"]=high(nitro,read_f(v,car.ENG_THROTTLE))
      sig["boost"]=high(nitro,low(1.0,car.boost_level(v)/high(1.0,read_f(v,spec.BOOST_PA))))
      sig["flutter"]=flutter ? 1.0 : 0.0
      sig["limiter"]=limiter(v)
      sig["shift"]=change ? 1.0 : 0.0
      sig["contact"]=float(car.wheels_down(v))*0.25
      sig["bump"]=bump
      sig["kick"]=kick
      sig["loose"]=loose
      sig["slip"]=energy
      sig["speed"]=low(1.0,car.speed(v)/60.0)
      sig["impact"]=low(1.0,impact/10.0)
      sig["scrape"]=low(1.0,read_f(v,car.ENV+5)/18000.0)
      motor.update(sig,tuning.mix_gain*tuning.effects_gain,dt)
   } else { motor.close() }
}

fn _flames(ptr v,list pipes,f64 rx,f64 ry,f64 rz,f64 ux,f64 uy,f64 uz) {
   def f64 nitro=car.nitro(v)
   if nitro<=0.0 { return }
   def f64 ax0=car.axis_x(v,0),ax1=car.axis_x(v,1),ax2=car.axis_x(v,2)
   def f64 ay0=car.axis_y(v,0),ay1=car.axis_y(v,1),ay2=car.axis_y(v,2)
   def jet=_jet(v)
   def f64 bx=float(jet[0]),by=float(jet[1]),bz=float(jet[2])
   def f64 plume=_bike ? 0.030 : 0.046,core_width=plume*0.52
   ;; One pressure pulse for both pipes, with a small phase offset at each
   ;; tip. Keep the low-frequency envelope readable at 30 and 60 fps.
   def f64 surge=0.075*sin(_clock*32.0)+0.038*sin(_clock*51.0)
   def f64 power=nitro*nitro*(3.0-2.0*nitro)
   for p in pipes {
      def f64 p0=float(p[0]),p1=float(p[1]),p2=float(p[2])
      def origin=_mount(v,p0,p1,p2)
      def f64 x=float(origin[0]),y=float(origin[1]),z=float(origin[2])
      def f64 len=(0.88+0.047*sin(_clock*47.0+p0*9.0)+surge)*power
      def f64 lx=bx*len,ly=by*len,lz=bz*len
      def f64 hx=lx*0.55,hy=ly*0.55,hz=lz*0.55
      ;; Blades about the jet: 4 angles (0, 45, 90, 135 deg) without per-frame trig.
      def f64 d=0.7071067811865475
      _streak(x,y,z,lx,ly,lz,ax0*plume,ax1*plume,ax2*plume,0xff753d,0.38*power)
      _streak(x,y,z,hx,hy,hz,ax0*core_width,ax1*core_width,ax2*core_width,0xfff6d8,0.78*power)
      def f64 q1x=d*(ax0+ay0),q1y=d*(ax1+ay1),q1z=d*(ax2+ay2)
      _streak(x,y,z,lx,ly,lz,q1x*plume,q1y*plume,q1z*plume,0xff753d,0.38*power)
      _streak(x,y,z,hx,hy,hz,q1x*core_width,q1y*core_width,q1z*core_width,0xfff6d8,0.78*power)
      _streak(x,y,z,lx,ly,lz,ay0*plume,ay1*plume,ay2*plume,0xff753d,0.38*power)
      _streak(x,y,z,hx,hy,hz,ay0*core_width,ay1*core_width,ay2*core_width,0xfff6d8,0.78*power)
      def f64 q3x=d*(ay0-ax0),q3y=d*(ay1-ax1),q3z=d*(ay2-ax2)
      _streak(x,y,z,lx,ly,lz,q3x*plume,q3y*plume,q3z*plume,0xff753d,0.38*power)
      _streak(x,y,z,hx,hy,hz,q3x*core_width,q3y*core_width,q3z*core_width,0xfff6d8,0.78*power)
      ;; The bright throat stays attached to the pipe at oblique views.
      _disc(x+bx*0.026,y+by*0.026,z+bz*0.026,plume*1.17,0xfffbe0,0.89*power,rx,ry,rz,ux,uy,uz)
      _disc(x+bx*0.06,y+by*0.06,z+bz*0.06,plume*2.83,0xff9958,0.32*power,rx,ry,rz,ux,uy,uz)
   }
}

mut list _shine=[]

fn shine(list lamps) { "Lit lamps for the next frame: [x,y,z in the car, the way it faces, colour, size, strength]." _shine=lamps }

fn _halos(ptr v,list eye,f64 rx,f64 ry,f64 rz,f64 ux,f64 uy,f64 uz) {
   ;; Bloom about a lit lamp, strongest seen head on, gone from behind.
   for p in _shine {
      def f64 nx=float(p[3]),ny=float(p[4]),nz=float(p[5]),a=float(p[0])+0.03*nx,b=float(p[1])+0.03*ny,c=float(p[2])+0.03*nz
      def origin=_mount(v,a,b,c)
      def f64 x=float(origin[0]),y=float(origin[1]),z=float(origin[2])
      def f64 ex=float(eye[0])-x,ey=float(eye[1])-y,ez=float(eye[2])-z,far=sqrt(ex*ex+ey*ey+ez*ez+1e-9)
      def f64 lx=ex*car.axis_x(v,0)+ey*car.axis_x(v,1)+ez*car.axis_x(v,2),ly=ex*car.axis_y(v,0)+ey*car.axis_y(v,1)+ez*car.axis_y(v,2),lz=ex*car.axis_z(v,0)+ey*car.axis_z(v,1)+ez*car.axis_z(v,2)
      def f64 face=(lx*nx+ly*ny+lz*nz)/far
      if face<0.05 { continue }
      def f64 k=float(p[8])*face*face,size=float(p[7])*(1.0+0.020*far)
      def f64 q=0.06/far
      _disc(x+ex*q,y+ey*q,z+ez*q,size,int(p[6]),0.42*k,rx,ry,rz,ux,uy,uz)
      _disc(x+ex*q,y+ey*q,z+ez*q,size*0.36,_shade(int(p[6]),1.5),0.60*k,rx,ry,rz,ux,uy,uz)
   }
}

fn _contacts(ptr v) {
   ;; A small soft footprint on the actual road plane, including banks.
   for i in range(4) {
      def int w=car.wheel(i)
      if read_f(v,w+8)<0.5 || read_f(v,w+1)<=0.0 || read_f(v,w+26)>0.5 { continue }
      if _bike && i%2==1 && read_f(v,car.wheel(i-1)+8)>0.5 { continue }
      def f64 nx=read_f(v,w+12),ny=read_f(v,w+13),nz=read_f(v,w+14)
      def f64 dx=read_f(v,w+23),dy=read_f(v,w+24),dz=read_f(v,w+25)
      def f64 a=0.55*car.radius(v,i),b=0.68*read_f(v,spec.WHEEL_W)
      def f64 load=low(1.0,read_f(v,w+1)/(2.45*read_f(v,spec.MASS)))
      _disc(tread(v,i,0)+0.006*nx,tread(v,i,1)+0.006*ny,tread(v,i,2)+0.006*nz,1.0,0x100d0b,0.52*load,
         a*dx,a*dy,a*dz,b*(ny*dz-nz*dy),b*(nz*dx-nx*dz),b*(nx*dy-ny*dx))
   }
}

fn draw(ptr v,list world,list flat_world,list eye,list pipes) {
   if !_marks { return }
   ;; Marks lie on the road: drawn in a frame a hair nearer the eye.
   gfx.set_model_matrix(flat_world)
   if _used>0 { gfx.draw_effect_vertices(_marks,_used,false) }
   _count=0
   _contacts(v)
   if _count>0 { gfx.draw_effect_vertices(_verts,_count,false) }
   gfx.set_model_matrix(world)
   def f64 eye_x=float(eye[0]),eye_y=float(eye[1]),eye_z=float(eye[2])
   ;; Turn every disc to the eye about the middle of the car.
   mut f64 fx=read_f(v,car.SHOW)-eye_x,fy=read_f(v,car.SHOW+1)-eye_y,fz=read_f(v,car.SHOW+2)-eye_z
   def f64 far=1.0/sqrt(fx*fx+fy*fy+fz*fz+1e-9)
   fx*=far fy*=far fz*=far
   def f64 flat=1.0/sqrt(fx*fx+fz*fz+1e-9)
   def f64 rx=-fz*flat,ry=0.0,rz=fx*flat
   def f64 ux=-rz*fy,uy=rz*fx-rx*fz,uz=rx*fy
   _count=0
   if _live_count>0 {
      mut int left=_live_count
      memset(_band,255,4*BANDS)
      mut int bi=0
      while bi<PUFFS {
         if left<=0 { break }
         def int o=SLOT*bi
         if read_f(_air,o+6)>=read_f(_air,o+7) { bi+=1 continue }
         left-=1
         def f64 dx=read_f(_air,o)-eye_x,dy=read_f(_air,o+1)-eye_y,dz=read_f(_air,o+2)-eye_z,away=sqrt(dx*dx+dy*dy+dz*dz)
         write_f(_air,o+15,away)
         def int k=int(low(float(BANDS-1),away<16.0 ? away*5.0 : 80.0+(away-16.0)*0.6))
         store32(_link,load32(_band,4*k),4*bi)
         store32(_band,bi,4*k)
         bi+=1
      }
      mut int at=BANDS-1,i= -1
      while true {
         while i<0 && at>=0 { i=load32(_band,4*at) if i>=PUFFS { i= -1 } at-=1 }
         if i<0 { break }
         def int me=i,o=SLOT*me
         i=load32(_link,4*me)
         if i>=PUFFS { i= -1 }
         def f64 age=read_f(_air,o+6),span=read_f(_air,o+7)
         def f64 t=age/span,x=read_f(_air,o),y=read_f(_air,o+1),z=read_f(_air,o+2)
         def int color=int(read_f(_air,o+10)),kind=int(read_f(_air,o+14))
         ;; Turned to the eye on its own: another car may be burning far off to
         ;; the side. Reuse the distance computed in the bucket pass.
         def f64 away=read_f(_air,o+15)
         def f64 dx=x-eye_x,dy=y-eye_y,dz=z-eye_z
         def f64 inv_d=1.0/(away+1e-9)
         def f64 h=sqrt(dx*dx+dz*dz+1e-9)
         def f64 inv_h=1.0/h
         def f64 prx=-dz*inv_h,prz=dx*inv_h
         def f64 ey=dy*inv_d
         def f64 pux=-prz*ey,puy=h*inv_d,puz=prx*ey
         if kind==1 {
            def f64 r=read_f(_air,o+8),turn=age*17.0+float(me)
            def f64 a=r*cos(turn),b=r*sin(turn)
            def f64 tx=prx*b+pux*a,ty=puy*a,tz=prz*b+puz*a
            def int c=_tint(color,0.95)
            if _count+3<=DRAWN {
               def f64 bx=prx*r,by=r*0.4,bz=prz*r
               def int n=_count
               _write_v(_verts,n,x-bx,y-by,z-bz,0.0,0.0,c)
               _write_v(_verts,n+1,x+bx,y+by,z+bz,0.0,0.0,c)
               _write_v(_verts,n+2,x+tx,y+ty,z+tz,0.0,0.0,c)
               _count=n+3
            }
         } elif kind==2 {
            ;; A spark drawn along its own flight.
            def f64 vx=read_f(_air,o+3),vy=read_f(_air,o+4),vz=read_f(_air,o+5),r=read_f(_air,o+8)
            _streak(x,y,z,-vx*0.035,-vy*0.035,-vz*0.035,prx*r+pux*r,puy*r,prz*r+puz*r,color,1.0-t)
         } else {
            ;; Swell fast at first, fade in quickly and out slowly.
            def f64 grow=1.0-(1.0-t)*(1.0-t),shade=low(1.0,t*9.0+0.15)*(1.0-t)*(1.0-0.35*t)
            def f64 size=read_f(_air,o+8)+(read_f(_air,o+9)-read_f(_air,o+8))*grow
            ;; Stands on the ground it came from instead of cutting into it.
            ;; Fire has no dark underside and does not swell first.
            if kind==3 { _card(x,y,z,1.7*read_f(_air,o+8)*(1.0-t*t)+0.05,color,low(1.0,1.5*read_f(_air,o+11)*(1.0-t)),3,0,prx,prz,pux,puy,puz) continue }
            if kind==4 { _card(x,y,z,1.4*(read_f(_air,o+8)*(1.0-t)+read_f(_air,o+9)*t),color,read_f(_air,o+11)*(1.0-t),3,0,prx,prz,pux,puy,puz) continue }
            _card(x,y+0.55*size,z,size*1.2,color,low(0.96,1.9*read_f(_air,o+11)*shade)*low(1.0,high(0.0,(away-0.8)/3.4)),1,me&63,prx,prz,pux,puy,puz)
         }
      }
   }
   for i in range(_trail.len-1) {
      def a=_trail[i],b=_trail[i+1]
      def f64 f0=_glow*float(i)/float(_trail.len),f1=_glow*float(i+1)/float(_trail.len)
      ;; A white-hot thread inside a red halo (band 4), thinning to nothing.
      def f64 l0=f0*0.92,l1=f1*0.92
      def int c0=_tint(0x1830ff,_glow),c1=c0
      for k in range(int(min(a.len,b.len)/6)) {
         def int o=6*k
         if _count+6>DRAWN { break }
         _spot(float(a[o]),float(a[o+1]),float(a[o+2]),c0,31.0,l0) _spot(float(a[o+3]),float(a[o+4]),float(a[o+5]),c0,33.0,l0) _spot(float(b[o]),float(b[o+1]),float(b[o+2]),c1,31.0,l1)
         _spot(float(b[o]),float(b[o+1]),float(b[o+2]),c1,31.0,l1) _spot(float(a[o+3]),float(a[o+4]),float(a[o+5]),c0,33.0,l0) _spot(float(b[o+3]),float(b[o+4]),float(b[o+5]),c1,33.0,l1)
      }
   }
   _halos(v,eye,rx,ry,rz,ux,uy,uz)
   _flames(v,pipes,rx,ry,rz,ux,uy,uz)
   if _count>0 { gfx.draw_effect_vertices(_verts,_count,false) }
}

fn release() {
   motor.close()
   if _marks { free(_marks) free(_verts) free(_air) free(_band) free(_link) }
   _shine=[]
   _marks=0 _verts=0 _air=0 _band=0 _link=0 _at=0 _used=0 _count=0 _next=0 _live_count=0 _last=[] _due=[] _trail=[]
   _glow=0.0 _shifts=0.0 _pop=0.0 _blow=0.0 _clock=0.0
}
