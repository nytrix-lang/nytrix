;; Keywords: car vehicle suspension tyre drift turbo gearbox ray cast wheel
;; A front, rear or all-wheel drive car on the collision tree. One rigid body rides on four
;; swept wheels; each has a spring, a damper, a share of an anti-roll bar and
;; a tyre whose grip along and across share one friction circle. An engine
;; with a turbocharger drives all four through a clutch and a gearbox.
;;
;;   def car=vehicle.create()
;;   vehicle.place(car,0.0,1.0,0.0,90.0)
;;   vehicle.drive(car,steer,throttle,brake,hand,boost)      ; every frame
;;   vehicle.advance(car,q,tree,dt)                          ; fixed 240 Hz steps
;;
;; The state is one flat f64 buffer, so a step allocates nothing. Local axes:
;; x points left, y up and z forward; the origin is the configured centre of mass,
;; above the ground at rest. Metres, kilograms, seconds, radians. Steering and
;; yaw rates are positive to the left inside; `drive` takes steer right
;; positive, as a stick reads.
module core.math.physics.vehicle(rider,bank,stand,collide,create,destroy,place,drive,advance,shift,automatic,repair,push,wake,asleep,deflate,
   local_point,world_point,axis_x,axis_y,axis_z,point_speed,speed,forward_speed,slip,grounded,airborne,rpm,gear,boost_level,
   drift,nitro,bottle,wheel,wheels_down,hit_count,hit,clear_hits,upright,right_up,copy_pose,radius,mount,
   attitude,SIZE,environment,ENV,assists,STEP,AIR_CONTROL,support,clear_supports,
   POS,VEL,TURN,SPIN,AXES,SHOW,IN,WHEELS,WHEEL,STAT,TUNE,SETUP,RECOVERY,
   CONTACT,NITRO,BURN,SLIDE,ENG_GEAR,ENG_OMEGA,ENG_BOOST,ENG_THROTTLE,ENG_BLOW,ENG_POP,ENG_SHIFT,ENG_SHIFTS,ENG_STEER,ENG_NEXT)
use core
use core.math (sin,cos,sqrt,abs,atan2,atan,exp)
use core.tbuf (f64buf_new)
use core.math.physics.bvh (read_f,write_f,low,high,attachment)
use core.math.physics.trace as cast
use core.math.physics.vehicle_spec as spec

def f64 GRAVITY=9.81
def f64 STEP=0.004166666666666667
def f64 AIR_CONTROL=0.82
def f64 LIFT=0.30

;; Layout, in f64 slots. POS, VEL and SPIN are world vectors, TURN is the
;; quaternion, AXES the columns left, up and forward. SHOW is the pose between
;; the last two steps. IN holds steer, throttle, brake, hand, boost.
;; TUNE holds grip scale, power scale, steering help, automatic gearbox, ride
;; (metres the body sits lower), drift help, steering speed, air control.
;; SETUP holds
;; turbo pressure and spool scales, spring scale, brake scale.
;; STAT holds clock, still time, asleep, wheels down, air time, slip angle,
;; landing speed, launch pedal, blows recorded, slide held.
def int POS=0
def int VEL=3
def int TURN=6
def int SPIN=10
def int AXES=13
def int SHOW=22
def int WAS=29
def int IN=36

;; Rider weight transfer, seated fraction, filtered bank and wheelie assist.
def int LEAN=41
def int SEATED=42
def int BANK=43
def int LIFT_HELP=58
def int ENG_OMEGA=44
def int ENG_GEAR=45
def int ENG_SHIFT=46
def int ENG_BOOST=47
def int ENG_THROTTLE=48
def int ENG_BLOW=49
def int ENG_POP=50
def int RECOVERY=51
def int ENG_NEXT=52
def int ENG_LAST=53
def int ENG_CUT=54
def int ENG_STEER=55
def int ENG_SHIFTS=56
def int ENG_ARM=57

;; Nitro left in the bottle (0 to 1), how hard it burns now, and a slide the
;; driver asked for: 1 while the stability aids stand back.
def int NITRO=60
def int BURN=61
def int SLIDE=62

;; Share of the throttle traction control lets through.
def int HELD=63
def int TUNE=64
def int SETUP=84
def int STAT=72

;; Seconds since the driver released the airborne controls.
def int AIR_RELEASE=STAT+10
def int WHEELS=96
def int WHEEL=52

;; Per wheel: 0 strut length, 1 load, 2 spin, 3 rolled angle, 4 steer angle,
;; 5 slip along, 6 slip across, 7 total slip (1 = peak), 8 down (0/1),
;; 9..11 contact, 12..14 normal, 15 force along, 16 force across,
;; 17 surface grip set by the caller, 18 toe bent by damage, 19 camber bent,
;; 20 sliding speed, 21 compression speed, 22 owner of the face,
;; 23..25 rolling direction, 26 lost (1), 27 strut length drawn, 28 flat (1),
;; 29 material, 30..32 hit velocity, 33 grip limit, 34 locked length,
;; 35 prior shaft speed, 36 ABS timer, 37 wetness, 38 immersion,
;; 39..41 prior length/spin angle/steer, 42..43 drawn spin angle/steer.
def int HITS=304
def int HIT=8
def int MAX_HITS=16
def int SCRATCH=432

;; Ambient velocity, air density, waterline, scrape power, splash speed,
;; accumulated brake heat and specific acceleration are sampled by consumers.
def int ENV=438
def int SIZE=1024
def int SUPPORTS=800
def int CONTACT=980
def int LEAF_BUF=1024
def int LEAF_CAP=1024

;; Up to 16 tagged supports, sampled at the current simulation tick.
;; Entries store material, linear velocity, angular velocity and rotation centre.
fn clear_supports(ptr v,int material=0) {
   write_f(v,SUPPORTS,0.0) write_f(v,SUPPORTS+1,float(material))
}

fn support(ptr v,int owner,int material,f64 vx=0.0,f64 vy=0.0,f64 vz=0.0,
   f64 wx=0.0,f64 wy=0.0,f64 wz=0.0,f64 x=0.0,f64 y=0.0,f64 z=0.0) bool {
   def int n=int(read_f(v,SUPPORTS))
   if n>=16 { return false }
   def int a=SUPPORTS+2+n*11
   write_f(v,a,float(owner)) write_f(v,a+1,float(material))
   write_f(v,a+2,vx) write_f(v,a+3,vy) write_f(v,a+4,vz)
   write_f(v,a+5,wx) write_f(v,a+6,wy) write_f(v,a+7,wz)
   write_f(v,a+8,x) write_f(v,a+9,y) write_f(v,a+10,z)
   write_f(v,SUPPORTS,float(n+1))
   true
}

fn _surface(ptr v,int w,int owner) {
   write_f(v,w+22,float(owner)) write_f(v,w+29,read_f(v,SUPPORTS+1))
   write_f(v,w+30,0.0) write_f(v,w+31,0.0) write_f(v,w+32,0.0)
   mut int i=0
   while i<int(read_f(v,SUPPORTS)) {
      def int a=SUPPORTS+2+i*11
      if int(read_f(v,a))==owner {
         def f64 x=read_f(v,w+9)-read_f(v,a+8),y=read_f(v,w+10)-read_f(v,a+9),z=read_f(v,w+11)-read_f(v,a+10)
         def f64 wx=read_f(v,a+5),wy=read_f(v,a+6),wz=read_f(v,a+7)
         write_f(v,w+29,read_f(v,a+1))
         write_f(v,w+30,read_f(v,a+2)+wy*z-wz*y)
         write_f(v,w+31,read_f(v,a+3)+wz*x-wx*z)
         write_f(v,w+32,read_f(v,a+4)+wx*y-wy*x)
         return
      }
      i+=1
   }
}

fn create(dict data={}) ptr {
   "One owned rigid body, including a rounded compound collision shell."
   def ptr v=f64buf_new(SIZE+1)
   if !v { return 0 }
   mut int i=0
   while i<SIZE { write_f(v,i,0.0) i+=1 }
   store64(v,0,8*LEAF_BUF)
   if !spec.apply(v,data.len>0 ? data : spec.load("etc/assets/models/vehicles/rally.json")) { free(v) return 0 }
   write_f(v,TUNE,1.0) write_f(v,TUNE+1,1.0) write_f(v,TUNE+2,1.0) write_f(v,TUNE+3,1.0)
   write_f(v,TUNE+4,0.0) write_f(v,TUNE+5,1.0) write_f(v,TUNE+6,1.0) write_f(v,TUNE+7,AIR_CONTROL) write_f(v,NITRO,1.0)
   i=0
   while i<4 { write_f(v,SETUP+i,1.0) i+=1 }
   i=0
   while i<4 { write_f(v,WHEELS+i*WHEEL+17,1.0) i+=1 }
   environment(v)
   place(v,0.0,read_f(v,spec.HEIGHT),0.0,180.0)
   store64(v,malloc(LEAF_CAP*12),8*LEAF_BUF)
   v
}

fn destroy(ptr v) {
   if v {
      def ptr lb=load64(v,8*LEAF_BUF)
      if lb { free(lb) }
      free(v)
   }
}

fn _axes(ptr v) {
   def f64 x=read_f(v,TURN),y=read_f(v,TURN+1),z=read_f(v,TURN+2),w=read_f(v,TURN+3)
   write_f(v,AXES,1.0-2.0*(y*y+z*z)) write_f(v,AXES+1,2.0*(x*y+z*w)) write_f(v,AXES+2,2.0*(x*z-y*w))
   write_f(v,AXES+3,2.0*(x*y-z*w)) write_f(v,AXES+4,1.0-2.0*(x*x+z*z)) write_f(v,AXES+5,2.0*(y*z+x*w))
   write_f(v,AXES+6,2.0*(x*z+y*w)) write_f(v,AXES+7,2.0*(y*z-x*w)) write_f(v,AXES+8,1.0-2.0*(x*x+y*y))
}

fn place(ptr v,f64 x,f64 y,f64 z,f64 yaw) {
   "Stand the car at rest with its centre of mass at (x,y,z), nose along the game's yaw in degrees (0 looks along -z)."
   def f64 a=(180.0-yaw)*0.008726646259971648
   write_f(v,POS,x) write_f(v,POS+1,y) write_f(v,POS+2,z)
   write_f(v,TURN,0.0) write_f(v,TURN+1,sin(a)) write_f(v,TURN+2,0.0) write_f(v,TURN+3,cos(a))
   mut int i=0
   while i<3 { write_f(v,VEL+i,0.0) write_f(v,SPIN+i,0.0) i+=1 }
   i=0
   while i<4 {
      def int w=WHEELS+i*WHEEL
      for j in [3,4,5,6,7,15,16,20,21,33,34] { write_f(v,w+j,0.0) }
      write_f(v,w+39,read_f(v,spec.REST_LEN))
      for j in range(35,39) { write_f(v,w+j,0.0) }
      for j in range(40,44) { write_f(v,w+j,0.0) }
      write_f(v,w,read_f(v,spec.REST_LEN)) write_f(v,w+27,read_f(v,spec.REST_LEN)) write_f(v,w+2,0.0) write_f(v,w+8,0.0)
      i+=1
   }
   write_f(v,STAT,0.0) wake(v)
   clear_hits(v)
   write_f(v,STAT+3,0.0) write_f(v,STAT+5,0.0)
   for j in range(8) { write_f(v,IN+j,0.0) }
   write_f(v,STAT+4,0.0) write_f(v,STAT+7,0.0) write_f(v,AIR_RELEASE,0.20)
   for j in range(44,64) { write_f(v,j,0.0) }
   write_f(v,ENG_GEAR,1.0) write_f(v,ENG_NEXT,1.0) write_f(v,ENG_SHIFT,0.0) write_f(v,ENG_BOOST,0.0) write_f(v,ENG_OMEGA,read_f(v,spec.IDLE))
   _axes(v)
   memcpy(v+8*WAS,v+8*POS,24) memcpy(v+8*(WAS+3),v+8*TURN,32)
   memcpy(v+8*SHOW,v+8*WAS,56)
   write_f(v,NITRO,1.0)
}

fn attitude(ptr v,f64 x,f64 y,f64 z,f64 w) {
   def f64 d=sqrt(x*x+y*y+z*z+w*w)
   if d<1e-10 { return }
   write_f(v,TURN,x/d) write_f(v,TURN+1,y/d) write_f(v,TURN+2,z/d) write_f(v,TURN+3,w/d)
   _axes(v) wake(v)
   memcpy(v+8*(WAS+3),v+8*TURN,32) memcpy(v+8*(SHOW+3),v+8*TURN,32)
}

fn copy_pose(ptr v,ptr out) { "The drawn pose as xyz and a quaternion, seven slots." memcpy(out,v+8*SHOW,56) }

fn _unit(f64 x,f64 least) f64 { x<least ? least : (x>1.0 ? 1.0 : x) }

fn drive(ptr v,f64 steer,f64 throttle,f64 brake,f64 hand,f64 boost) {
   "Set the controls: steer -1 (left) to 1, the others 0 to 1. Brake backs up once the car stands."
   write_f(v,IN,_unit(steer,-1.0)) write_f(v,IN+1,_unit(throttle,0.0)) write_f(v,IN+2,_unit(brake,0.0))
   write_f(v,IN+3,_unit(hand,0.0)) write_f(v,IN+4,_unit(boost,0.0))
   if throttle>0.02 || boost>0.05 || (brake>0.02 && hand<0.5) { wake(v) }
}

fn rider(ptr v,f64 pull,f64 seat) {
   "Signed weight transfer. Pull back to raise the front, push forward to tuck."
   write_f(v,LEAN,_unit(pull,-1.0)) write_f(v,SEATED,_unit(seat,0.0))
}

fn stand(ptr v) f64 {
   "Side stand deployment. Only an upright, nearly stationary bike can rest on it."
   if read_f(v,spec.MOTORCYCLE)<0.5 || upright(v)<0.75 || airborne(v)>0.12 { return 0.0 }
   (1.0-_unit(read_f(v,SEATED)*2.0,0.0))*_unit(1.0-speed(v)*1.5,0.0)
}

fn bank(ptr v) f64 { "Visible lean about the tyre contact line, in radians." read_f(v,BANK)-0.165*stand(v) }

fn shift(ptr v,int way) {
   "Ask for one gear up (1) or down (-1). An automatic gearbox keeps it for three seconds, then takes over again."
   if read_f(v,TUNE+3)>=0.5 { write_f(v,TUNE+3,4.0) }
   _take(v,int(read_f(v,ENG_GEAR))+way)
}

fn automatic(ptr v,bool on) { "Choose the automatic gearbox." write_f(v,TUNE+3,on ? 1.0 : 0.0) }

fn repair(ptr v) {
   "Straighten the wheels, pump up the tyres and repair the running gear."
   mut int i=0
   while i<4 { def int w=WHEELS+i*WHEEL write_f(v,w+18,0.0) write_f(v,w+19,0.0) write_f(v,w+26,0.0) write_f(v,w+28,0.0) i+=1 }
   wake(v)
}

fn deflate(ptr v,int i) bool {
   "Let the air out of a tyre. False when it was flat already."
   def int w=WHEELS+i*WHEEL
   if read_f(v,w+28)>0.0 { return false }
   write_f(v,w+28,1.0)
   ;; The two contact samples share one tyre on the motorcycle.
   if read_f(v,spec.MOTORCYCLE)>0.5 { write_f(v,wheel(i^1)+28,1.0) }
   wake(v)
   true
}

fn radius(ptr v,int i) f64 { "Rolling radius of a wheel, smaller once its tyre is flat." read_f(v,spec.WHEEL_R)-0.055*read_f(v,WHEELS+i*WHEEL+28) }

fn wake(ptr v) { write_f(v,STAT+1,0.0) write_f(v,STAT+2,0.0) }

fn mount(ptr v) f64 { "Height of a hub on the car with its strut at length zero. The ride setting moves it." read_f(v,spec.REST_LEN)+read_f(v,spec.WHEEL_R)-read_f(v,spec.HEIGHT)+read_f(v,TUNE+4) }

fn asleep(ptr v) bool { read_f(v,STAT+2)>0.0 }

fn axis_x(ptr v,int k) f64 { "Left in the world." read_f(v,AXES+k) }

fn axis_y(ptr v,int k) f64 { "Up." read_f(v,AXES+3+k) }

fn axis_z(ptr v,int k) f64 { "Forward." read_f(v,AXES+6+k) }

@inline
fn world_point(ptr v,f64 x,f64 y,f64 z,int k) f64 {
   "Component k of a local point in the world."
   read_f(v,POS+k)+read_f(v,AXES+k)*x+read_f(v,AXES+3+k)*y+read_f(v,AXES+6+k)*z
}

fn local_point(ptr v,f64 x,f64 y,f64 z,int k) f64 {
   "Component k of a world point on the car."
   def f64 a=x-read_f(v,POS),b=y-read_f(v,POS+1),c=z-read_f(v,POS+2)
   read_f(v,AXES+3*k)*a+read_f(v,AXES+3*k+1)*b+read_f(v,AXES+3*k+2)*c
}

fn point_speed(ptr v,f64 x,f64 y,f64 z,int k) f64 {
   "Component k of the velocity of a world point carried by the car."
   def f64 a=x-read_f(v,POS),b=y-read_f(v,POS+1),c=z-read_f(v,POS+2)
   def f64 p=read_f(v,SPIN),q=read_f(v,SPIN+1),r=read_f(v,SPIN+2)
   if k==0 { return read_f(v,VEL)+q*c-r*b }
   if k==1 { return read_f(v,VEL+1)+r*a-p*c }
   read_f(v,VEL+2)+p*b-q*a
}

fn speed(ptr v) f64 {
   def f64 a=read_f(v,VEL),b=read_f(v,VEL+1),c=read_f(v,VEL+2)
   sqrt(a*a+b*b+c*c)
}

fn forward_speed(ptr v) f64 { read_f(v,VEL)*read_f(v,AXES+6)+read_f(v,VEL+1)*read_f(v,AXES+7)+read_f(v,VEL+2)*read_f(v,AXES+8) }

fn slip(ptr v) f64 { "Angle between the nose and the way the car travels, left positive." read_f(v,STAT+5) }

fn wheels_down(ptr v) int { int(read_f(v,STAT+3)) }

fn grounded(ptr v) bool { read_f(v,STAT+3)>0.0 }

fn airborne(ptr v) f64 { "Seconds since a wheel last touched." read_f(v,STAT+4) }

fn rpm(ptr v) f64 { read_f(v,ENG_OMEGA)*spec.RPM }

fn gear(ptr v) int { "-1 reverse, 1 to 6 forward." int(read_f(v,ENG_GEAR)) }

fn boost_level(ptr v) f64 { "Turbo pressure in Pa." read_f(v,ENG_BOOST) }

fn wheel(int i) int { "First slot of a wheel: 0 front left, 1 front right, 2 rear left, 3 rear right." WHEELS+i*WHEEL }

fn upright(ptr v) f64 { "1 on its wheels, -1 on its roof." read_f(v,AXES+4) }

fn hit_count(ptr v) int { int(read_f(v,STAT+8)) }

fn hit(int i) int { "First slot of a recorded blow: local point, local normal, impulse, speed." HITS+i*HIT }

fn clear_hits(ptr v) { write_f(v,STAT+8,0.0) }

fn right_up(ptr v) {
   "Turn the car back on its wheels where it lies, a little above the ground."
   def f64 fx=read_f(v,AXES+6),fz=read_f(v,AXES+8)
   mut f64 yaw=atan2(fx,-fz)*57.29577951308232
   if fx*fx+fz*fz<0.04 { yaw=0.0 }
   place(v,read_f(v,POS),read_f(v,POS+1)+0.75,read_f(v,POS+2),yaw)
}

fn push(ptr v,f64 x,f64 y,f64 z,f64 jx,f64 jy,f64 jz) {
   "Apply an impulse in the world at a world point."
   write_f(v,VEL,read_f(v,VEL)+jx/read_f(v,spec.MASS)) write_f(v,VEL+1,read_f(v,VEL+1)+jy/read_f(v,spec.MASS)) write_f(v,VEL+2,read_f(v,VEL+2)+jz/read_f(v,spec.MASS))
   def f64 a=x-read_f(v,POS),b=y-read_f(v,POS+1),c=z-read_f(v,POS+2)
   _twist(v,b*jz-c*jy,c*jx-a*jz,a*jy-b*jx)
   wake(v)
}

;; Change the spin by a world angular impulse.
fn _twist(ptr v,f64 x,f64 y,f64 z) {
   def f64 a=(read_f(v,AXES)*x+read_f(v,AXES+1)*y+read_f(v,AXES+2)*z)/read_f(v,spec.IX)
   def f64 b=(read_f(v,AXES+3)*x+read_f(v,AXES+4)*y+read_f(v,AXES+5)*z)/read_f(v,spec.IY)
   def f64 c=(read_f(v,AXES+6)*x+read_f(v,AXES+7)*y+read_f(v,AXES+8)*z)/read_f(v,spec.IZ)
   mut int k=0
   while k<3 {
      write_f(v,SPIN+k,read_f(v,SPIN+k)+read_f(v,AXES+k)*a+read_f(v,AXES+3+k)*b+read_f(v,AXES+6+k)*c)
      k+=1
   }
}

;; How far the body gives way along n at an arm from the centre.
fn _give(ptr v,f64 a,f64 b,f64 c,f64 nx,f64 ny,f64 nz) f64 {
   def f64 x=b*nz-c*ny,y=c*nx-a*nz,z=a*ny-b*nx
   def f64 p=read_f(v,AXES)*x+read_f(v,AXES+1)*y+read_f(v,AXES+2)*z
   def f64 q=read_f(v,AXES+3)*x+read_f(v,AXES+4)*y+read_f(v,AXES+5)*z
   def f64 r=read_f(v,AXES+6)*x+read_f(v,AXES+7)*y+read_f(v,AXES+8)*z
   1.0/read_f(v,spec.MASS)+p*p/read_f(v,spec.IX)+q*q/read_f(v,spec.IY)+r*r/read_f(v,spec.IZ)
}

;; ---- Engine and gearbox ------------------------------------------------------
fn assists(ptr v,bool abs_on,bool tcs,bool esc,bool counter) {
   write_f(v,spec.ABS_ON,abs_on ? 1.0 : 0.0)
   write_f(v,spec.TCS_ON,tcs ? 1.0 : 0.0)
   write_f(v,spec.ESC_ON,esc ? 1.0 : 0.0)
   write_f(v,TUNE+2,counter ? 1.0 : 0.0)
}

fn _ratio(ptr v,int g) f64 {
   if g<0 { return -read_f(v,spec.REVERSE) }
   if g==0 || g>int(read_f(v,spec.GEARS)) { return 0.0 }
   read_f(v,spec.GEARS+g)
}

fn _take(ptr v,int g) {
   if g< -1 || g>int(read_f(v,spec.GEARS)) || read_f(v,ENG_SHIFT)>0.0 || g==int(read_f(v,ENG_GEAR)) { return }
   mut int to=g
   if g==0 { to=int(read_f(v,ENG_GEAR))>0 ? -1 : 1 }
   write_f(v,ENG_NEXT,float(to)) write_f(v,ENG_SHIFT,read_f(v,spec.SHIFT_TIME)) write_f(v,ENG_SHIFTS,read_f(v,ENG_SHIFTS)+1.0)
}

fn _curve(ptr v,f64 omega) f64 {
   mut int k=spec.CURVE+1
   def int end=k+2*(int(read_f(v,spec.CURVE))-1)
   while k<end && omega>read_f(v,k+2) { k+=2 }
   if k==end || omega<=read_f(v,k) { return read_f(v,k+1) }
   read_f(v,k+1)+(read_f(v,k+3)-read_f(v,k+1))*(omega-read_f(v,k))/(read_f(v,k+2)-read_f(v,k))
}

fn _gearbox(ptr v,f64 ahead,f64 h) {
   write_f(v,ENG_LAST,read_f(v,ENG_LAST)+h)
   def f64 left=read_f(v,ENG_SHIFT)
   if left>0.0 {
      write_f(v,ENG_SHIFT,left-h)
      if left-h<=0.0 { write_f(v,ENG_GEAR,read_f(v,ENG_NEXT)) write_f(v,ENG_SHIFT,0.0) write_f(v,ENG_LAST,0.0) }
      return
   }
   def int g=int(read_f(v,ENG_GEAR))
   def f64 brake=read_f(v,IN+2),throttle=read_f(v,IN+1)
   def f64 auto=read_f(v,TUNE+3)
   if auto<0.5 { return }
   if auto>1.0 { write_f(v,TUNE+3,high(1.0,auto-h)) }
   def bool request=g>0 ? brake>0.1 && throttle<0.05 : throttle>0.1
   def f64 held=request && abs(ahead)<0.5 && grounded(v) ? read_f(v,59)+h : 0.0
   write_f(v,59,held)
   if held>0.35 { _take(v,g>0 ? -1 : 1) write_f(v,59,0.0) return }
   if g<0 { return }
   ;; Wheels spinning at the limiter gain nothing in this gear: take the next.
   if g<int(read_f(v,spec.GEARS)) && throttle>0.3 && abs(ahead)>4.0 && read_f(v,ENG_OMEGA)>0.965*read_f(v,spec.REDLINE) && read_f(v,ENG_LAST)>0.55 { _take(v,g+1) return }
   ;; Shift on road speed, not on a spinning wheel; hold a gear in the air.
   if read_f(v,STAT+3)<2.0 || read_f(v,ENG_LAST)<0.30 { return }
   ;; A gear just picked by hand stays, unless the engine would overrev or stall.
   if auto>1.0 && read_f(v,ENG_OMEGA)<0.97*read_f(v,spec.REDLINE) && (g==1 || read_f(v,ENG_OMEGA)>0.24*read_f(v,spec.REDLINE)) { return }
   def f64 road=abs(ahead)/read_f(v,spec.WHEEL_R)*read_f(v,spec.FINAL_DRIVE)
   def f64 load=high(throttle,read_f(v,IN+4))
   def f64 up=read_f(v,spec.REDLINE)*(0.59+0.33*load)
   ;; A slide spins the wheels past the road: change up on the engine then, never down.
   def bool sliding=abs(read_f(v,STAT+5))>0.25 && ahead>4.0
   def f64 now=sliding ? high(road*_ratio(v,g),read_f(v,ENG_OMEGA)-0.03*read_f(v,spec.REDLINE)) : road*_ratio(v,g)
   if g<int(read_f(v,spec.GEARS)) && now>up { _take(v,g+1) return }
   ;; Never straight back down into the gear just left.
   if throttle>0.5 && read_f(v,ENG_LAST)<1.3 && read_f(v,ENG_OMEGA)>0.22*read_f(v,spec.REDLINE) { return }
   if g>1 && !sliding && road*_ratio(v,g-1)<up-0.11*read_f(v,spec.REDLINE) && now<read_f(v,spec.REDLINE)*(0.32+0.29*load) { _take(v,g-1) }
}

fn _turbo(ptr v,f64 throttle,f64 h) {
   def f64 r=read_f(v,ENG_OMEGA),b=read_f(v,ENG_BOOST)
   def f64 flow=_unit((r/read_f(v,spec.REDLINE)-0.28)/0.34,0.0)
   def f64 goal=throttle*flow*read_f(v,spec.BOOST_PA)*read_f(v,SETUP)
   def f64 rate=read_f(v,spec.SPOOL)*(goal>b ? 0.27+0.73*flow : 1.25)*read_f(v,SETUP+1)
   write_f(v,ENG_BOOST,b+(goal-b)*(1.0-exp(-rate*h)))
   ;; Shut the throttle on a spinning turbine and the valve sighs.
   if throttle>0.6 && b>55000.0 { write_f(v,ENG_ARM,1.0) }
   elif throttle<0.25 && read_f(v,ENG_ARM)>0.0 {
      write_f(v,ENG_ARM,0.0) write_f(v,ENG_BLOW,read_f(v,ENG_BLOW)+1.0)
      if r>0.52*read_f(v,spec.REDLINE) { write_f(v,ENG_POP,read_f(v,ENG_POP)+1.0) }
   }
}

;; ---- One step ------------------------------------------------------------------
fn _struts(ptr v,ptr q,ptr tree,ptr leaves=0,int leaf_n=-1) int {
   ;; Sweep each wheel down its strut. The ball rides inboard of the tyre so a
   ;; rail beside the wheel is not taken for road; the plane it finds gives the
   ;; strut its length under the hub itself.
   def f64 px0=read_f(v,POS),py0=read_f(v,POS+1),pz0=read_f(v,POS+2)
   def f64 lx=read_f(v,AXES),ly=read_f(v,AXES+1),lz=read_f(v,AXES+2)
   def f64 ux=read_f(v,AXES+3),uy=read_f(v,AXES+4),uz=read_f(v,AXES+5)
   def f64 fx=read_f(v,AXES+6),fy=read_f(v,AXES+7),fz=read_f(v,AXES+8)
   def f64 travel=read_f(v,spec.TRAVEL),half_w=read_f(v,spec.WHEEL_W)*0.5
   def f64 tf=read_f(v,spec.TRACK_F),tr=read_f(v,spec.TRACK_R)
   def f64 bf=read_f(v,spec.BASE_F),br=read_f(v,spec.BASE_R)
   def f64 reach=LIFT+travel,my=mount(v),myl=my+LIFT
   def f64 dx=-ux*reach,dy=-uy*reach,dz=-uz*reach
   def bool use_leaves=leaves && leaf_n>=0
   mut int down=0,i=0
   while i<4 {
      def int w=WHEELS+i*WHEEL
      def f64 side=i%2==0 ? 1.0 : -1.0
      def f64 mx=side*(i<2 ? tf : tr),mz=i<2 ? bf : br
      def f64 size=radius(v,i),cx=mx-side*high(0.0,size-half_w)
      write_f(v,w+8,0.0)
      if read_f(v,w+26)>0.5 { write_f(v,w+1,0.0) write_f(v,w,travel) i+=1 continue }
      mut f64 len=travel
      def f64 sx=px0+lx*cx+ux*myl+fx*mz,sy=py0+ly*cx+uy*myl+fy*mz,sz=pz0+lz*cx+uz*myl+fz*mz
      def bool hit=use_leaves ? cast.sphere_in(q,tree,leaves,leaf_n,sx,sy,sz,dx,dy,dz,size) : cast.sphere(q,tree,sx,sy,sz,dx,dy,dz,size)
      if hit {
         def f64 nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
         def f64 lean=nx*ux+ny*uy+nz*uz
         if lean>0.35 {
            def f64 t=cast.fraction(q)*reach,at=myl-t
            ;; A point of the contact plane, then the hub height that touches it.
            def f64 px=px0+lx*cx+ux*at+fx*mz-nx*size,py=py0+ly*cx+uy*at+fy*mz-ny*size,pz=pz0+lz*cx+uz*at+fz*mz-nz*size
            def f64 hx=px0+lx*mx+ux*my+fx*mz,hy=py0+ly*mx+uy*my+fy*mz,hz=pz0+lz*mx+uz*my+fz*mz
            len=((hx-px)*nx+(hy-py)*ny+(hz-pz)*nz-size)/lean
            if len<t-LIFT-0.10 { len=t-LIFT-0.10 }
            if len<travel {
               if len< -0.05 { len= -0.05 }
               write_f(v,w+8,1.0) down+=1
               write_f(v,w+9,hx-ux*len-nx*size) write_f(v,w+10,hy-uy*len-ny*size) write_f(v,w+11,hz-uz*len-nz*size)
               write_f(v,w+12,nx) write_f(v,w+13,ny) write_f(v,w+14,nz)
               _surface(v,w,cast.owner(q))
            } else { len=travel }
         }
      }
      write_f(v,w,len)
      i+=1
   }
   down
}

;; Keep steering over brief bumps. During a jump the same input banks
;; the chassis, so unwind the front tyres before the suspension reloads.
fn _air_weight(ptr v) f64 {
   def f64 ramp=_unit((airborne(v)-0.026)*17.0,0.0)
   ramp*ramp*(3.0-2.0*ramp)
}

fn _steer(ptr v,f64 ahead,f64 h) {
   def f64 pace=abs(ahead)
   ;; Full lock when slow; at speed no more than the front tyres can use.
   def f64 lock=read_f(v,spec.STEER_LOCK)*(0.13+0.87/(1.0+read_f(v,spec.STEER_FALLOFF)*pace*pace))
   def f64 beta=read_f(v,STAT+5)
   ;; Preserve parking lock, full stick and deliberate countersteer.
   def f64 stick=read_f(v,IN)
   def f64 soften=0.16*_unit((pace-20.0)/18.0,0.0)*(1.0-read_f(v,SLIDE))*(1.0-_unit(abs(beta)/0.07,0.0))
   mut f64 goal= -stick*lock*(1.0-soften*(1.0-stick*stick))
   if ahead>4.0 && read_f(v,STAT+3)>1.0 {
      ;; Countersteer help: in a slide the wheels fall back toward the way the
      ;; car travels, and the driver steers about that.
      def f64 in_slide=low(1.0,high(0.0,(abs(beta)-0.07)/0.12))*low(1.0,(ahead-4.0)/6.0)
      ;; Fade assistance as the driver takes full lock.
      def f64 help=in_slide*read_f(v,spec.COUNTER)*beta*read_f(v,TUNE+2)
      goal+=low(lock,high(-lock,help))*(1.0-0.8*abs(read_f(v,IN)))
   }
   goal*=1.0-_air_weight(v)
   goal=low(read_f(v,spec.STEER_LOCK),high(-read_f(v,spec.STEER_LOCK),goal))
   def f64 now=read_f(v,ENG_STEER)
   def f64 returning=abs(goal)<abs(now) || goal*now<0.0 ? 1.35 : 1.0
   def f64 quick=read_f(v,TUNE+6),rate=quick*returning*read_f(v,spec.STEER_RATE)*(1.0-0.36*low(1.0,pace/45.0))*h
   ;; Ease into small corrections without sacrificing lock-to-lock rate.
   ;; Release and countersteer catch up faster than turn-in.
   def f64 err=goal-now
   def f64 step=abs(err)<0.0001 ? err : err*(1.0-exp(-h*quick*returning*(26.0-8.0*low(1.0,pace/42.0))))
   write_f(v,ENG_STEER,now+low(rate,high(-rate,step)))
}

fn _loads(ptr v) {
   def f64 ux=read_f(v,AXES+3),uy=read_f(v,AXES+4),uz=read_f(v,AXES+5)
   def f64 sag=read_f(v,spec.TRAVEL)-read_f(v,spec.REST_LEN),stop=read_f(v,spec.TRAVEL)*read_f(v,spec.RUBBER)
   mut int i=0
   while i<4 {
      def int w=WHEELS+i*WHEEL
      mut f64 load=0.0
      if read_f(v,w+8)>0.0 {
         def f64 nx=read_f(v,w+12),ny=read_f(v,w+13),nz=read_f(v,w+14)
         def f64 px=read_f(v,w+9),py=read_f(v,w+10),pz=read_f(v,w+11)
         def f64 closing= -((point_speed(v,px,py,pz,0)-read_f(v,w+30))*nx+(point_speed(v,px,py,pz,1)-read_f(v,w+31))*ny+(point_speed(v,px,py,pz,2)-read_f(v,w+32))*nz)/high(0.35,nx*ux+ny*uy+nz*uz)
         def f64 squeeze=read_f(v,spec.TRAVEL)-read_f(v,w)
         write_f(v,w+21,closing)
         ;; Static preload distributes weight according to axle distance.
         ;; the front takes the share its distance from the centre gives it.
         def f64 share=i<2 ? -read_f(v,spec.BASE_R)/(read_f(v,spec.BASE_F)-read_f(v,spec.BASE_R)) : read_f(v,spec.BASE_F)/(read_f(v,spec.BASE_F)-read_f(v,spec.BASE_R))
         def f64 rest=share*0.5*GRAVITY*read_f(v,spec.MASS)
         load=squeeze<sag ? rest*squeeze/sag : rest+read_f(v,spec.SPRING)*read_f(v,SETUP+2)*(squeeze-sag)
         ;; A digressive damper has a high-speed blow-off valve. In the
         ;; bump zone solve rubber compression in series with tyre deflection.
         def f64 ratio=closing/read_f(v,spec.BUMP_KNEE)
         ;; Let the wheel follow the back side of a sharp crest.
         ;; Rebound retains its low-speed control and opens later than bump.
         def f64 piston=closing/sqrt(1.0+ratio*ratio*(closing>0.0 ? 1.0 : 0.49))
         load+=piston*read_f(v,spec.surface(v,w)+3)*(closing>0.0 ? read_f(v,spec.DAMP_IN) : read_f(v,spec.DAMP_OUT))*sqrt(read_f(v,SETUP+2))
         if squeeze>stop {
            ;; The bump rubber takes a landing and gives little of it back.
            def f64 excess=squeeze-stop
            def f64 d=2.0*excess/(1.0+sqrt(1.0+4.0*excess*read_f(v,spec.STOP_RATE)/read_f(v,spec.VERTICAL_RATE)))
            load+=read_f(v,spec.STOP_RATE)*d*d
         }
         load=high(0.0,load)
      }
      write_f(v,w+1,load)
      i+=1
   }
   ;; An anti-roll bar transfers load across the axle. Apply the same
   ;; transfer to both contacts, limited by what the light side can give.
   ;; At full droop there is no second ground reaction to push against.
   mut int axle=0
   while axle<2 {
      def int a=WHEELS+2*axle*WHEEL,b=a+WHEEL
      def f64 left=read_f(v,a+1),right=read_f(v,b+1)
      if read_f(v,a+8)>0.0 && read_f(v,b+8)>0.0 {
         def f64 spring=read_f(v,axle==0 ? spec.ROLL_F : spec.ROLL_R)
         def f64 transfer=low(right,high(-left,(read_f(v,b)-read_f(v,a))*spring))
         write_f(v,a+1,left+transfer) write_f(v,b+1,right-transfer)
      }
      axle+=1
   }
}

;; front_share 0 = rear drive, 1 = front drive. Release the rear drive
;; clutch under handbrake. The same weights reflect speed to the input shaft.
fn _share(ptr v,int i,bool hand) f64 {
   def f64 front=read_f(v,spec.FRONT_SHARE)
   if hand { return i<2 && front>0.0 ? 0.5 : 0.0 }
   0.5*(i<2 ? front : 1.0-front)
}

fn _traction(ptr v,f64 request,f64 h) f64 {
   if read_f(v,spec.TCS_ON)<0.5 { return request }
   mut f64 worst=0.0
   mut int i=0
   while i<4 {
      def int w=wheel(i)
      if _share(v,i,false)>0.0 && read_f(v,w+8)>0.0 {
         worst=high(worst,abs(read_f(v,w+5))/read_f(v,spec.surface(v,w)+1))
      }
      i+=1
   }
   ;; Eased in and out, or the engine saws between nothing and everything.
   def f64 goal=_unit(1.0-1.1*high(0.0,worst-read_f(v,spec.TCS_SLIP)),0.45)
   def f64 kept=read_f(v,HELD)>0.0 ? read_f(v,HELD) : 1.0
   def f64 now=kept+(goal-kept)*(1.0-exp(-h*(goal<kept ? 16.0 : 5.0)))
   write_f(v,HELD,now)
   request*now
}

;; Engine, clutch and gears for one step. Returns the torque at the axles.
fn _engine(ptr v,f64 ahead,f64 throttle,f64 h) f64 {
   def f64 ratio=_ratio(v,int(read_f(v,ENG_GEAR)))*read_f(v,spec.FINAL_DRIVE)
   def bool shifting=read_f(v,ENG_SHIFT)>0.0,hand=read_f(v,IN+3)>0.5
   mut f64 turning=0.0
   mut f64 heavy=0.0
   mut int i=0
   while i<4 {
      def int w=WHEELS+i*WHEEL
      turning+=read_f(v,w+2)*_share(v,i,hand)
      write_f(v,w+35,read_f(v,w+2))
      ;; Wheel inertia plus how hard the road holds it, so stiff tyres stay stable.
      heavy+=read_f(v,spec.WHEEL_I)+(read_f(v,w+8)>0.0 ? 0.6*read_f(v,spec.GRIP)*read_f(v,w+1)*read_f(v,spec.WHEEL_R)*read_f(v,spec.WHEEL_R)*2.73/read_f(v,spec.PEAK_LONG)/high(4.0,abs(ahead))*h : 0.0)
      i+=1
   }
   def f64 spun=turning*ratio
   mut f64 omega=read_f(v,ENG_OMEGA)
   mut f64 engine=throttle*_curve(v,omega)*(1.0+read_f(v,ENG_BOOST)/100000.0)*read_f(v,TUNE+1)
   if omega>read_f(v,spec.IDLE) { engine-=(1.0-throttle)*(read_f(v,spec.ENGINE_DRAG)+read_f(v,spec.ENGINE_VISCOUS)*omega) }
   if omega<read_f(v,spec.IDLE) { engine+=(read_f(v,spec.IDLE)-omega)*3.5 }
   mut f64 axle=0.0
   if !shifting && ratio!=0.0 {
      ;; The clutch slips while the car is slower than the engine wants.
      ;; A hard start holds the revs up in the torque and lets the tyres hook up.
      def f64 hold=read_f(v,spec.IDLE)*1.25+0.36*read_f(v,spec.REDLINE)*throttle
      def f64 engagement=_unit(read_f(v,ENG_LAST)/read_f(v,spec.SHIFT_TIME),0.0)
      def f64 bite=engagement*(abs(spun)>hold ? 1.0 : _unit((omega-hold)/(1.5*read_f(v,spec.IDLE))+0.05,0.0))
      if bite>0.0 {
         def f64 gain=18.0
         def f64 most=bite*read_f(v,spec.CLUTCH)*(throttle>0.1 ? 1.0 : 0.32)
         def f64 pull=low(most,high(-most,gain*(omega-spun)/(1.0+gain*h*(1.0/read_f(v,spec.ENGINE_I)+ratio*ratio/heavy))))
         axle=pull*ratio*read_f(v,spec.EFFICIENCY)
         engine-=pull
      }
   }
   omega=high(0.6*read_f(v,spec.IDLE),omega+engine/read_f(v,spec.ENGINE_I)*h)
   if shifting {
      ;; Match the next gear while the clutch is out.
      def f64 want=high(read_f(v,spec.IDLE),abs(turning*_ratio(v,int(read_f(v,ENG_NEXT)))*read_f(v,spec.FINAL_DRIVE)))
      omega+=(want-omega)*(1.0-exp(-16.0*h))
   }
   write_f(v,ENG_OMEGA,omega)
   axle
}

fn environment(ptr v,f64 wind_x=0.0,f64 wind_y=0.0,f64 wind_z=0.0,f64 water_y= -1e8,f64 density=1.225) {
   write_f(v,ENV,wind_x) write_f(v,ENV+1,wind_y) write_f(v,ENV+2,wind_z)
   write_f(v,ENV+3,high(0.0,density)) write_f(v,ENV+4,water_y)
}

fn _ambient(ptr v,f64 h) {
   def f64 vx=read_f(v,VEL),vy=read_f(v,VEL+1),vz=read_f(v,VEL+2)
   def f64 x=vx-read_f(v,ENV),y=vy-read_f(v,ENV+1),z=vz-read_f(v,ENV+2)
   def f64 area=0.5*read_f(v,ENV+3)*read_f(v,spec.AREA)
   def f64 drag=area*read_f(v,spec.CD)*sqrt(x*x+y*y+z*z)
   def f64 speed_z=x*axis_z(v,0)+y*axis_z(v,1)+z*axis_z(v,2)
   def f64 press=area*read_f(v,spec.DOWNFORCE)*speed_z*speed_z
   def f64 split=read_f(v,spec.AERO_FRONT)
   def f64 zcp=split*read_f(v,spec.BASE_F)+(1.0-split)*read_f(v,spec.BASE_R)
   def f64 level=read_f(v,ENV+4),height=read_f(v,spec.HEIGHT)
   def f64 wet=_unit((level-read_f(v,POS+1)+0.4*height)/(2.5*height),0.0)
   def f64 fluid=wet*read_f(v,spec.WATER_DRAG)*speed(v)
   def f64 lift=GRAVITY*(1000.0*wet*read_f(v,spec.DISPLACEMENT)-read_f(v,spec.MASS))
   _add(v,-drag*x-fluid*vx-axis_y(v,0)*press,lift-drag*y-fluid*vy-axis_y(v,1)*press,-drag*z-fluid*vz-axis_y(v,2)*press,0.0,0.0,0.0)
   ;; In free flight, flow across the tail also loads the wing. Use the
   ;; velocity at the rear axle, so pitching into the flow damps the turn.
   mut f64 pitch=zcp*press
   if wheels_down(v)==0 {
      def f64 rear=read_f(v,spec.BASE_R)
      def f64 normal=x*axis_y(v,0)+y*axis_y(v,1)+z*axis_y(v,2)-rear*_spin_about(v,0)
      pitch+=rear*area*read_f(v,spec.DOWNFORCE)*(1.0-split)*abs(speed_z)*normal
   }
   _add_local(v,pitch,0.0,0.0)
   write_f(v,ENV+5,0.0) write_f(v,ENV+6,0.0)
   mut int i=0
   while i<4 {
      def int w=wheel(i)
      def f64 ground=read_f(v,w+8)>0.0 ? read_f(v,w+10) : read_f(v,POS+1)-height
      def f64 immersion=_unit((level-ground)/(2.0*radius(v,i)),0.0)
      write_f(v,w+37,immersion>0.0 ? 1.0 : high(0.0,read_f(v,w+37)-h/read_f(v,spec.DRY_TIME)))
      write_f(v,w+38,immersion)
      if immersion>0.0 {
         write_f(v,ENV+6,high(read_f(v,ENV+6),immersion*speed(v)))
         def f64 d=immersion*read_f(v,spec.WHEEL_W)*radius(v,i)*speed(v)*1000.0
         _add(v,-vx*d,-vy*d,-vz*d,0.0,0.0,0.0)
      }
      i+=1
   }
}

;; Side grip the rear gives up under power in a slide on purpose.
def f64 LOOSE=0.20

fn _friction(ptr v,int w) f64 {
   def f64 relative=4.0*read_f(v,w+1)/(read_f(v,spec.MASS)*GRAVITY)
   def f64 scale=1.0+read_f(v,spec.SENSITIVITY)*(relative-1.0)
   def f64 wet=read_f(v,w+29)==0.0 ? 1.0-read_f(v,w+37)*(1.0-read_f(v,spec.SURFACE+5)) : 1.0
   wet*read_f(v,spec.GRIP)*read_f(v,TUNE)*read_f(v,w+17)*read_f(v,spec.surface(v,w))*(1.0-0.45*read_f(v,w+28))/sqrt(high(0.1,scale))
}

;; Slip, grip and spin of every wheel; adds their forces to the sums at SCRATCH.
fn _tyres(ptr v,f64 axle,f64 stop,f64 h) {
   def int S=SCRATCH
   def f64 lx=read_f(v,AXES),ly=read_f(v,AXES+1),lz=read_f(v,AXES+2)
   def f64 ux=read_f(v,AXES+3),uy=read_f(v,AXES+4),uz=read_f(v,AXES+5)
   def f64 fx=read_f(v,AXES+6),fy=read_f(v,AXES+7),fz=read_f(v,AXES+8)
   ;; Handbrake becomes yaw in the air. Let the rear wheels freewheel.
   def f64 hand=read_f(v,IN+3)*(1.0-_air_weight(v)),angle=read_f(v,ENG_STEER)
   def f64 mean=0.25*(read_f(v,WHEELS+2)+read_f(v,WHEELS+WHEEL+2)+read_f(v,WHEELS+2*WHEEL+2)+read_f(v,WHEELS+3*WHEEL+2))
   def f64 span=read_f(v,spec.BASE_F)-read_f(v,spec.BASE_R)
   def f64 sine=sin(angle),cosine=cos(angle),forward=forward_speed(v)
   def bool stability=read_f(v,spec.ESC_ON)>0.5 && hand<0.5 && read_f(v,SLIDE)<0.3 && forward>4.0
   def f64 error=stability ? forward*sine/(span*cosine)-_spin_about(v,1) : 0.0
   def f64 bias=read_f(v,spec.BIAS),brakes=read_f(v,SETUP+3)*read_f(v,spec.BRAKES)
   mut int i=0
   while i<4 {
      def int w=WHEELS+i*WHEEL
      def bool front=i<2
      def f64 side=i%2==0 ? 1.0 : -1.0,flat=read_f(v,w+28),size=radius(v,i)
      def f64 delta=(front ? atan2(span*sine,span*cosine-side*read_f(v,spec.TRACK_F)*sine) : 0.0)+read_f(v,w+18)
      write_f(v,w+4,delta)
      mut f64 spin=read_f(v,w+2)
      def f64 part=_share(v,i,hand>0.5)
      mut f64 drive_t=axle*part
      if part>0.0 && read_f(v,spec.DIFF)>0.5 {
         def f64 mate=read_f(v,wheel(i%2==0 ? i+1 : i-1)+35)
         if read_f(v,spec.DIFF)<1.5 { drive_t+=(mate-spin)*read_f(v,spec.VISCOSITY) }
         if part<0.5 { drive_t+=(mean-spin)*read_f(v,spec.CENTER) }
      }
      mut f64 pressure=stop
      if stability && error*side>read_f(v,spec.ESC_YAW) && front==(angle*error<0.0) {
         pressure=high(pressure,low(0.55,0.35*abs(error)))
      }
      def f64 service=pressure*brakes*(front ? bias : 1.0-bias)
      mut f64 grab=service+(front ? 0.0 : hand*read_f(v,spec.HANDBRAKE))
      if read_f(v,w+8)>0.0 {
         def f64 nx=read_f(v,w+12),ny=read_f(v,w+13),nz=read_f(v,w+14)
         def f64 px=read_f(v,w+9),py=read_f(v,w+10),pz=read_f(v,w+11),load=read_f(v,w+1)
         def f64 c=cos(delta),s=sin(delta)
         ;; Axle direction, then rolling direction in the road plane.
         def f64 ax=lx*c-fx*s,ay=ly*c-fy*s,az=lz*c-fz*s
         mut f64 dx=ay*nz-az*ny,dy=az*nx-ax*nz,dz=ax*ny-ay*nx
         def f64 dl=sqrt(dx*dx+dy*dy+dz*dz)+1e-12
         dx/=dl dy/=dl dz/=dl
         def f64 sx=ny*dz-nz*dy,sy=nz*dx-nx*dz,sz=nx*dy-ny*dx
         def f64 gx=point_speed(v,px,py,pz,0)-read_f(v,w+30),gy=point_speed(v,px,py,pz,1)-read_f(v,w+31),gz=point_speed(v,px,py,pz,2)-read_f(v,w+32)
         def f64 along=gx*dx+gy*dy+gz*dz,cross=gx*sx+gy*sy+gz*sz
         ;; Sense lock in the steered wheel's contact frame. The chassis
         ;; velocity can point the other way on moving ground or in a slide.
         mut f64 release=0.0
         if pressure>0.0 && abs(along)>2.0 && read_f(v,spec.ABS_ON)>0.5 {
            def f64 slip=read_f(v,w+5)*(along<0.0 ? -1.0 : 1.0)
            release=slip< -read_f(v,spec.ABS_SLIP) ? 0.025 : high(0.0,read_f(v,w+36)-h)
            if release>0.0 { grab-=0.85*service }
         }
         write_f(v,w+36,release)
         def int mat=spec.surface(v,w)
         def f64 width=read_f(v,mat+1),peak=width*read_f(v,spec.PEAK_LONG)
         def f64 lateral=read_f(v,spec.LATERAL)*(front ? 1.0 : 1.0-LOOSE*read_f(v,SLIDE)*read_f(v,IN+1)),mu=_friction(v,w)
         grab+=load*size*(read_f(v,mat+2)+read_f(v,mat+4)/size*low(1.0,load/(GRAVITY*read_f(v,spec.MASS)*0.25)))
         ;; A regularized contact speed and implicit relaxation over tread travel.
         ;; At parking speeds the patch responds immediately to brake torque.
         def f64 base=sqrt(along*along+4.0)
         def f64 blend=low(1.0,abs(along)*0.25)
         def f64 gain=1.0-blend*read_f(v,spec.RELAXATION)/(read_f(v,spec.RELAXATION)+h*base)
         def f64 kappa=read_f(v,w+5)*(1.0-gain)+gain*(spin*size-along)/base
         def f64 tilt=read_f(v,w+6)*(1.0-gain)+gain*atan2(cross,base)
         def f64 a=kappa/peak,b=tilt/(width*read_f(v,spec.PEAK_SIDE))
         def f64 rho=sqrt(a*a+b*b)+1e-9
         def f64 whole=mu*load*sin(read_f(v,spec.SHAPE_C)*atan(read_f(v,spec.SHAPE_B)*rho))
         mut f64 pull=whole*a/rho,shove= -whole*b*lateral/rho
         ;; Slope of the pull with the wheel's speed: solve the spin with it.
         def f64 slope=gain*whole/rho/peak/base*size
         def f64 mass=read_f(v,spec.WHEEL_I)+h*slope*size
         mut f64 next=spin+h*(drive_t-pull*size)/mass
         def f64 bite=h*grab/mass
         next=next>bite ? next-bite : (next< -bite ? next+bite : 0.0)
         pull+=slope*(next-spin)
         def f64 cap=mu*load,force=sqrt(pull*pull+shove*shove/(lateral*lateral))
         if force>cap && force>0.0 { pull*=cap/force shove*=cap/force }
         write_f(v,w+33,cap)
         spin=next
         def f64 skid=spin*size-along
         write_f(v,w+5,kappa) write_f(v,w+6,tilt) write_f(v,w+7,rho) write_f(v,w+15,pull) write_f(v,w+16,shove)
         write_f(v,w+20,sqrt(skid*skid+cross*cross))
         write_f(v,w+23,dx) write_f(v,w+24,dy) write_f(v,w+25,dz)
         def f64 qx=nx*load+dx*pull+sx*shove,qy=ny*load+dy*pull+sy*shove,qz=nz*load+dz*pull+sz*shove
         ;; Side forces act a little above the road, as roll centres do.
         def f64 rise=read_f(v,spec.RISE)
         def f64 a1=px+ux*rise-read_f(v,POS),b1=py+uy*rise-read_f(v,POS+1),c1=pz+uz*rise-read_f(v,POS+2)
         _add(v,qx,qy,qz,b1*qz-c1*qy,c1*qx-a1*qz,a1*qy-b1*qx)
      } else {
         write_f(v,w+36,0.0)
         spin+=h*drive_t/read_f(v,spec.WHEEL_I)
         def f64 bite=h*grab/read_f(v,spec.WHEEL_I)
         spin=spin>bite ? spin-bite : (spin< -bite ? spin+bite : 0.0)
         write_f(v,w+33,0.0) write_f(v,w+5,0.0) write_f(v,w+6,0.0) write_f(v,w+7,0.0) write_f(v,w+15,0.0) write_f(v,w+16,0.0) write_f(v,w+20,0.0)
      }
      write_f(v,w+2,spin)
      if i%2==1 && part>0.0 && read_f(v,spec.DIFF)>1.5 {
         spin=0.5*(spin+read_f(v,w-WHEEL+2))
         write_f(v,w-WHEEL+2,spin) write_f(v,w+2,spin)
      }
      def f64 rolled=read_f(v,w+3)+spin*h
      write_f(v,w+3,rolled>6.283185307179586 ? rolled-6.283185307179586 : (rolled< -6.283185307179586 ? rolled+6.283185307179586 : rolled))
      i+=1
   }
}

fn _add(ptr v,f64 x,f64 y,f64 z,f64 a,f64 b,f64 c) {
   def int S=SCRATCH
   write_f(v,S,read_f(v,S)+x) write_f(v,S+1,read_f(v,S+1)+y) write_f(v,S+2,read_f(v,S+2)+z)
   write_f(v,S+3,read_f(v,S+3)+a) write_f(v,S+4,read_f(v,S+4)+b) write_f(v,S+5,read_f(v,S+5)+c)
}

;; A torque about the local axes.
fn _add_local(ptr v,f64 a,f64 b,f64 c) {
   _add(v,0.0,0.0,0.0,read_f(v,AXES)*a+read_f(v,AXES+3)*b+read_f(v,AXES+6)*c,
      read_f(v,AXES+1)*a+read_f(v,AXES+4)*b+read_f(v,AXES+7)*c,read_f(v,AXES+2)*a+read_f(v,AXES+5)*b+read_f(v,AXES+8)*c)
}

fn _spin_about(ptr v,int axis) f64 {
   def int k=AXES+3*axis
   read_f(v,SPIN)*read_f(v,k)+read_f(v,SPIN+1)*read_f(v,k+1)+read_f(v,SPIN+2)*read_f(v,k+2)
}

fn nitro(ptr v) f64 { "How hard the nitro burns, 0 to 1." high(0.0,read_f(v,BURN)) }

fn bottle(ptr v) f64 { "Nitro left, 0 to 1." read_f(v,NITRO) }

;; A bottle lasts three seconds. It refills slowly, and four times as fast
;; in a held slide.
fn _nitro(ptr v,f64 ahead,int down,f64 h) {
   def f64 left=read_f(v,NITRO),ask=read_f(v,IN+4)
   def f64 burn=read_f(v,BURN)
   ;; An emptied bottle waits for the button to be let go, or it would sputter.
   def bool on=ask>0.05 && burn>=0.0 && left>(burn>0.0 ? 0.0 : 0.10) && int(read_f(v,ENG_GEAR))>0 && ahead> -1.0
   ;; Meter a partial trigger as a fraction of full flow. Releasing it
   ;; closes the valve immediately, even during the initial ramp.
   def f64 flow=on ? high(burn-12.0*h,low(ask,burn+7.0*h)) : 0.0
   write_f(v,BURN,on ? flow : (ask>0.05 && (burn<0.0 || left<=0.0) ? -1.0 : 0.0))
   if on {
      write_f(v,NITRO,high(0.0,left-ask*h/3.0))
      ;; The push fades toward 90 m/s and is weaker with the wheels in the air.
      def f64 push=read_f(v,BURN)*read_f(v,spec.MASS)*6.2*high(0.0,1.0-ahead*ahead/8100.0)*(down>1 ? 1.0 : 0.45)
      _add(v,axis_z(v,0)*push,axis_z(v,1)*push,axis_z(v,2)*push,0.0,0.0,0.0)
   } else { write_f(v,NITRO,low(1.0,left+h*(0.055+0.20*read_f(v,STAT+9)))) }
}

;; The handbrake at speed starts a slide on purpose. It lasts while the car
;; is still sideways or the driver still asks for it.
fn _slide(ptr v,f64 ahead,f64 pedal,f64 h) {
   def f64 beta=abs(read_f(v,STAT+5)),now=read_f(v,SLIDE)
   if grounded(v) && read_f(v,IN+3)>0.5 && ahead>5.5 { write_f(v,SLIDE,1.0) }
   elif now>0.0 && (ahead<3.5 || beta<0.08 || pedal<0.05 || abs(read_f(v,IN))<0.08) { write_f(v,SLIDE,high(0.0,now-1.8*h)) }
   ;; In a slide on purpose the wheel asks for an angle, not a turn: more lock
   ;; hangs the tail out further, the other way swings it across, and letting
   ;; go brings the nose back. How much of this is done for the driver is a
   ;; setting; 0 leaves it all to the tyres.
   def f64 help=read_f(v,TUNE+5)*now
   if help>0.0 && read_f(v,STAT+3)>1.0 && ahead>3.0 {
      def f64 angle=read_f(v,STAT+5),goal=read_f(v,IN)*(0.52+0.16*read_f(v,IN+3)),opening=read_f(v,ENV+8)/high(5.0,speed(v))-_spin_about(v,1)
      def f64 ask=help*low(1.0,(ahead-3.0)/4.0)*(10.0*(angle-goal)+5.6*opening)
      ;; A driver holding the slide on the throttle with a little less lock
      ;; wants it shallower, not over.
      def f64 firm=pedal>0.3 && abs(read_f(v,IN))>0.08 && ask*angle>0.0 && abs(angle)<0.60 ? 0.35 : 1.0
      _add_local(v,0.0,read_f(v,spec.IY)*firm*low(5.5,high(-5.5,ask)),0.0)
   }
   ;; Past about 35 degrees a slide on purpose turns into a spin. Hold the
   ;; tail there: ease the nose back and damp a yaw that opens the angle.
   ;; A slide nobody asked for is caught much sooner, the sooner the faster
   ;; the car goes, so a held key at speed is a wide line and not a spin.
   def f64 quick=_unit((ahead-11.0)/17.0,0.0),caught=read_f(v,spec.ESC_ON)>0.5 ? 0.42-0.32*quick : 0.55
   def f64 edge=caught+(0.55-caught)*now,hold=high(now,read_f(v,spec.ESC_ON)*high(0.35,quick))
   if hold>0.0 && read_f(v,STAT+3)>1.0 && ahead>1.0 && speed(v)>4.0 && beta>edge {
      def f64 way=read_f(v,STAT+5)>0.0 ? 1.0 : -1.0,rate=_spin_about(v,1)*way
      def f64 ease=low(1.0,(beta-edge)*5.0)*hold
      _add_local(v,0.0,way*read_f(v,spec.IY)*ease*(low(6.0,11.0*(beta-edge))+(rate<0.0 ? -rate*4.5 : 0.0)),0.0)
   }
}

;; Balance around a loaded rear contact. The crawler only lifts under
;; hard launch power. Let the front settle before a fast steering input.
fn _balance(ptr v,f64 h,int down,f64 ahead,bool bike) {
   def f64 rate=_spin_about(v,0),pitch=atan2(axis_z(v,1),axis_y(v,1))
   def f64 speed_w=_unit((ahead-1.0)/5.0,0.0)
   def f64 lean=bike && down>0 ? -0.78*atan(read_f(v,ENV+8)/GRAVITY)*speed_w : 0.0
   write_f(v,BANK,read_f(v,BANK)+(lean-read_f(v,BANK))*(1.0-exp(-8.0*h)))
   if down==0 { write_f(v,LIFT_HELP,0.0) return }
   def f64 lift=bike ? high(0.0,read_f(v,LEAN)) :
   _unit((nitro(v)-0.58)/0.42,0.0)*_unit((22.0-ahead)/7.0,0.0)*_unit(1.0-abs(read_f(v,IN))*2.0,0.0)
   def bool rear=read_f(v,wheel(2)+8)>0.5 || read_f(v,wheel(3)+8)>0.5
   def f64 weight=rear && upright(v)>0.48 ? speed_w*lift*read_f(v,IN+1)*(1.0-read_f(v,IN+2)) : 0.0
   def f64 assist=read_f(v,LIFT_HELP)+(weight-read_f(v,LIFT_HELP))*(1.0-exp(-9.0*h))
   write_f(v,LIFT_HELP,assist)
   if assist<0.005 || !rear { return }
   ;; Balance around the rear patch. Remove the restoring moment
   ;; progressively as the rider takes the load from the fork.
   def f64 moment=read_f(v,SCRATCH+3)*axis_x(v,0)+read_f(v,SCRATCH+4)*axis_x(v,1)+read_f(v,SCRATCH+5)*axis_x(v,2)
   def f64 servo=read_f(v,spec.IX)*(49.0*(pitch-(bike ? 0.64 : 0.46)*assist)-12.0*rate)
   def f64 limit=read_f(v,spec.MASS)*GRAVITY*(bike ? 1.22 : 2.45)
   _add_local(v,assist*high(-limit,low(limit,servo-moment)),0.0,0.0)
}

fn _air_input(f64 axis) f64 {
   ;; Apply the dead zone independently so trigger noise cannot spoil a roll.
   def f64 u=axis>0.06 ? (axis-0.06)/0.94 : (axis< -0.06 ? (axis+0.06)/0.94 : 0.0)
   ;; Fine adjustment around centre, full authority at the stops.
   u*(0.66+0.34*abs(u))
}

fn _flight(ptr v,ptr q,ptr tree,f64 h) {
   ;; The same local axes work above and below the horizon. Keep the
   ;; assists out of the way while the driver commands a flip or roll.
   def f64 say=read_f(v,TUNE+7)*_air_weight(v)
   if say<=0.0 || read_f(v,RECOVERY)!=0.0 { return }
   ;; Wheel contact alone cannot distinguish a grounded roof from flight.
   ;; Keep the recovery gesture available without cutting control at the apex.
   ;; With both brakes held, an overturned car can slide faster than
   ;; walking pace on a slope. Do not feed pitch torque back into the road.
   def bool parked=read_f(v,IN+2)>0.8 && read_f(v,IN+3)>0.8
   if upright(v)<0.25 && (speed(v)<2.8 || parked) &&
   cast.sphere(q,tree,read_f(v,POS),read_f(v,POS+1),read_f(v,POS+2),0.0,
      -high(parked ? 2.6 : 1.65,read_f(v,spec.TRACK_F)),0.0,0.08) { return }
   def f64 pull=read_f(v,SEATED)>0.85 ? read_f(v,LEAN) : 0.0
   def bool tuck=abs(pull)>0.08
   ;; Preserve the ramp throttle as neutral. Pressing further allows pitch
   ;; immediately. Limit amplification near full travel to keep noise out.
   def f64 pedal=read_f(v,IN+1)-read_f(v,IN+2),launch=read_f(v,STAT+7)
   def f64 extra=high(0.0,abs(pedal)-abs(launch))/high(0.25,1.0-abs(launch))
   def f64 tip=_air_input(tuck ? -pull : (pedal<0.0 ? -extra : extra))
   def f64 steer=_air_input(read_f(v,IN)),hand=read_f(v,IN+3)
   def bool active=tip!=0.0 || steer!=0.0
   def f64 rate_x=_spin_about(v,0),rate_z=_spin_about(v,2)
   mut f64 pitch=0.0,roll=0.0,yaw=0.0
   ;; Let go to brake rotation first. Blend the upright assist in after
   ;; the coast so crossing stick centre never commands a counter-flip.
   def f64 released=active ? 0.0 : low(0.20,read_f(v,AIR_RELEASE)+h)
   write_f(v,AIR_RELEASE,released)
   def f64 u=_unit((released-0.045)/0.155,0.0)
   def f64 recover=u*u*(3.0-2.0*u)
   if active {
      ;; Share one input budget across all three axes. The handbrake
      ;; rotates steering from roll into yaw without losing authority at
      ;; half travel or adding an extra full yaw on a diagonal command.
      def f64 span=high(1.0,sqrt(tip*tip+steer*steer))
      def f64 bank=1.0-hand
      def f64 turn=steer/(span*sqrt(bank*bank+hand*hand))
      def f64 rate=tuck ? 6.4 : 5.1
      pitch=tip*rate/span
      roll=turn*bank*rate
      yaw= -turn*hand*3.8
   } else {
      ;; Rotate the roof toward world up about ONE shortest axis. Two
      ;; independent Euler catches both command half-turns when inverted.
      def f64 left=axis_x(v,1),nose=axis_z(v,1),up=axis_y(v,1)
      def f64 tilt=sqrt(left*left+nose*nose)
      if tilt>0.001 {
         def f64 catch_rate=low(4.8,4.2*atan2(tilt,up))/tilt
         pitch=nose*catch_rate roll= -left*catch_rate
      } elif up<0.0 { roll=rate_z<0.0 ? -4.8 : 4.8 }
   }
   if !active { pitch*=recover roll*=recover }
   def f64 gain=active ? 21.0 : 10.0+10.0*recover
   def f64 yaw_accel=(yaw-_spin_about(v,1))*(16.0+4.0*hand)
   _add_local(v,read_f(v,spec.IX)*say*low(91.0,high(-91.0,(pitch-rate_x)*gain)),
      read_f(v,spec.IY)*say*low(91.0,high(-91.0,yaw_accel)),
      read_f(v,spec.IZ)*say*low(91.0,high(-91.0,(roll-rate_z)*gain)))
}

fn drift(ptr v) f64 { "0 with the tyres gripping, 1 in a held slide." read_f(v,STAT+9) }

fn _filter_box(ptr tree,ptr src,int src_n,ptr dst,f64 minx,f64 miny,f64 minz,f64 maxx,f64 maxy,f64 maxz) int {
   mut int out_n=0,i=0
   while i<src_n {
      def int node=load32(src,i*4)
      if minx<=read_f(tree,node+3) && maxx>=read_f(tree,node) &&
      miny<=read_f(tree,node+4) && maxy>=read_f(tree,node+1) &&
      minz<=read_f(tree,node+5) && maxz>=read_f(tree,node+2) {
         store32(dst,node,out_n*4)
         out_n+=1
      }
      i+=1
   }
   out_n
}

fn _filter_obb(ptr v,ptr tree,ptr src,int src_n,ptr dst,f64 cy,f64 hx,f64 hy,f64 hz,f64 margin) int {
   if !src || src_n<=0 || !dst { return src_n }
   def f64 px=read_f(v,POS)+read_f(v,AXES+3)*cy
   def f64 py=read_f(v,POS+1)+read_f(v,AXES+4)*cy
   def f64 pz=read_f(v,POS+2)+read_f(v,AXES+5)*cy
   def f64 ex=abs(read_f(v,AXES))*hx+abs(read_f(v,AXES+3))*hy+abs(read_f(v,AXES+6))*hz+margin
   def f64 ey=abs(read_f(v,AXES+1))*hx+abs(read_f(v,AXES+4))*hy+abs(read_f(v,AXES+7))*hz+margin
   def f64 ez=abs(read_f(v,AXES+2))*hx+abs(read_f(v,AXES+5))*hy+abs(read_f(v,AXES+8))*hz+margin
   _filter_box(tree,src,src_n,dst,px-ex,py-ey,pz-ez,px+ex,py+ey,pz+ez)
}

fn _filter_leaves(ptr v,ptr tree,ptr src,int src_n,ptr dst,f64 reach) int {
   if !src || src_n<=0 || !dst { return src_n }
   def f64 vx=read_f(v,VEL),vy=read_f(v,VEL+1),vz=read_f(v,VEL+2)
   def f64 sp=abs(read_f(v,SPIN))+abs(read_f(v,SPIN+1))+abs(read_f(v,SPIN+2))
   def f64 sweep=(sqrt(vx*vx+vy*vy+vz*vz)+sp*reach)*STEP+0.35
   def f64 max_b=high(abs(read_f(v,spec.BASE_F)),abs(read_f(v,spec.BASE_R)))
   def f64 max_t=high(read_f(v,spec.TRACK_F),read_f(v,spec.TRACK_R))
   def f64 my=mount(v),travel=read_f(v,spec.TRAVEL),wr=read_f(v,spec.WHEEL_R),hw=0.5*read_f(v,spec.WHEEL_W)
   def f64 rr=sqrt(wr*wr+hw*hw)
   mut f64 lx_min=-max_t-rr,lx_max=max_t+rr
   mut f64 ly_min=my-travel-rr,ly_max=my+LIFT+rr
   mut f64 lz_min=-max_b-rr,lz_max=max_b+rr
   mut int bi=0
   while bi<spec.BALLS {
      def int ba=spec.BODY+4*bi
      def f64 bx=read_f(v,ba),by=read_f(v,ba+1),bz=read_f(v,ba+2),br=read_f(v,ba+3)
      if bx-br<lx_min { lx_min=bx-br } if bx+br>lx_max { lx_max=bx+br }
      if by-br<ly_min { ly_min=by-br } if by+br>ly_max { ly_max=by+br }
      if bz-br<lz_min { lz_min=bz-br } if bz+br>lz_max { lz_max=bz+br }
      bi+=1
   }
   def f64 cy=0.5*(ly_min+ly_max)
   def f64 hx=high(abs(lx_min),abs(lx_max))
   def f64 hy=0.5*(ly_max-ly_min)
   def f64 hz=high(abs(lz_min),abs(lz_max))
   _filter_obb(v,tree,src,src_n,dst,cy,hx,hy,hz,sweep)
}

fn _recover_roll(ptr v,ptr q,ptr tree,f64 h,f64 pace,f64 up) {
   ;; Hold steering on a resting roof or side. Latch the direction for a
   ;; single roll, then brake it as the tyres approach the ground.
   mut f64 held=read_f(v,RECOVERY)
   def f64 steer=read_f(v,IN),rate=_spin_about(v,2)
   if abs(held)<0.18 {
      if up>0.24 || abs(steer)<0.52 || pace>2.8 || abs(rate)>1.3 || abs(axis_z(v,1))>0.62 ||
      !cast.sphere(q,tree,read_f(v,POS),read_f(v,POS+1),read_f(v,POS+2),0.0,-high(1.65,read_f(v,spec.TRACK_F)+read_f(v,spec.WHEEL_W)*0.6),0.0,0.08) {
         write_f(v,RECOVERY,0.0) return
      }
      if held*steer<0.0 { held=0.0 }
      held+=steer<0.0 ? -h : h
      if abs(held)>=0.18 {
         ;; From a side, take the short way round. On the roof the stick chooses.
         def f64 side=axis_x(v,1)
         held=(abs(side)>0.42 ? side<0.0 : steer>0.0) ? 0.18 : -0.18
         write_f(v,VEL+1,high(read_f(v,VEL+1),2.65))
      }
   } else {
      ;; Wide tyres can wedge the chassis against the ground mid-roll.
      if abs(held)>1.55 && up<0.93 && pace<2.8 && wheels_down(v)<=2 &&
      cast.sphere(q,tree,read_f(v,POS),read_f(v,POS+1),read_f(v,POS+2),0.0,-2.2,0.0,0.08) {
         right_up(v) return
      }
      if abs(held)>1.65 || (up>0.96 && abs(rate)<0.65) { write_f(v,RECOVERY,0.0) return }
      def f64 dir=held>0.0 ? 1.0 : -1.0
      def f64 goal=up<0.65 ? 4.65*dir : -5.8*axis_x(v,1)
      def f64 change=low(33.0*h,high(-33.0*h,(goal-rate)*(1.0-exp(-15.0*h))))
      for k in range(3) { write_f(v,SPIN+k,read_f(v,SPIN+k)+change*axis_z(v,k)) }
      held+=dir*h
   }
   write_f(v,RECOVERY,held)
}

fn _step(ptr v,ptr q,ptr tree,f64 h,ptr leaves=0,int leaf_n=-1,f64 reach=0.0) {
   def int S=SCRATCH
   def f64 ahead=forward_speed(v),pace=speed(v)
   def f64 ux=read_f(v,AXES+3),uy=read_f(v,AXES+4),uz=read_f(v,AXES+5)
   def f64 across=read_f(v,VEL)*read_f(v,AXES)+read_f(v,VEL+1)*read_f(v,AXES+1)+read_f(v,VEL+2)*read_f(v,AXES+2)
   write_f(v,STAT+5,pace>2.0 ? atan2(across,abs(ahead)) : 0.0)
   mut int wi=0
   while wi<4 {
      def int w=wheel(wi)
      write_f(v,w+39,read_f(v,w)) write_f(v,w+40,read_f(v,w+3)) write_f(v,w+41,read_f(v,w+4))
      wi+=1
   }
   mut ptr step_leaves=leaves
   mut int step_leaf_n=leaf_n
   if leaves && leaf_n>12 && reach>0.0 {
      step_leaves=leaves+LEAF_CAP*4
      step_leaf_n=_filter_leaves(v,tree,leaves,leaf_n,step_leaves,reach)
   }
   def int before=int(read_f(v,STAT+3))
   def int down=_struts(v,q,tree,step_leaves,step_leaf_n)
   write_f(v,STAT+3,float(down))
   if down>0 {
      if before==0 && read_f(v,STAT+4)>0.20 { write_f(v,STAT+6,high(0.0,-(read_f(v,VEL)*ux+read_f(v,VEL+1)*uy+read_f(v,VEL+2)*uz))) }
      write_f(v,STAT+4,0.0)
   } else { write_f(v,STAT+4,read_f(v,STAT+4)+h) }
   _steer(v,ahead,h)
   _gearbox(v,ahead,h)
   def bool backing=int(read_f(v,ENG_GEAR))<0
   def f64 pedal=read_f(v,backing ? IN+2 : IN+1),stop=read_f(v,backing ? IN+1 : IN+2)
   def bool shifting=read_f(v,ENG_SHIFT)>0.0
   mut f64 throttle=shifting ? 0.0 : _traction(v,pedal,h)*_unit((read_f(v,spec.REDLINE)-read_f(v,ENG_OMEGA))/(0.045*read_f(v,spec.REDLINE)),0.0)
   if read_f(v,ENG_OMEGA)>read_f(v,spec.REDLINE) { write_f(v,ENG_CUT,0.035) }
   def f64 cut=read_f(v,ENG_CUT)
   if cut>0.0 { throttle=0.0 write_f(v,ENG_CUT,cut-h) }
   write_f(v,ENG_THROTTLE,throttle)
   _turbo(v,pedal,h)
   mut int k=0
   while k<6 { write_f(v,S+k,0.0) k+=1 }
   _ambient(v,h)
   _loads(v)
   def bool ridden=read_f(v,spec.MOTORCYCLE)>0.5 && read_f(v,SEATED)>0.85
   ;; A throttle already held on the ramp is not a request for a flip.
   def f64 pedal=read_f(v,IN+1)-read_f(v,IN+2)
   if down>0 {
      write_f(v,AIR_RELEASE,0.20)
      write_f(v,STAT+7,abs(pedal)>0.06 ? pedal : 0.0)
   } else {
      ;; Backing off a trigger establishes a new neutral even if it
      ;; never reaches zero. Reapplying it now works on a full-gas jump.
      def f64 launch=read_f(v,STAT+7)
      if abs(pedal)<=0.06 || pedal*launch<0.0 { write_f(v,STAT+7,0.0) }
      elif abs(pedal)<abs(launch) { write_f(v,STAT+7,pedal) }
      _flight(v,q,tree,h)
   }
   _slide(v,ahead,pedal,h) _nitro(v,ahead,down,h)
   write_f(v,STAT+9,down>=2 ? _unit((abs(read_f(v,STAT+5))-0.09)*3.0,0.0) : 0.0)
   if _park(v) {
      write_f(v,ENG_OMEGA,read_f(v,ENG_OMEGA)+(read_f(v,spec.IDLE)-read_f(v,ENG_OMEGA))*(1.0-exp(-3.0*h)))
      return
   }
   if asleep(v) { wake(v) }
   def f64 axle=_engine(v,ahead,throttle,h)
   _tyres(v,axle,stop,h)
   if ridden || read_f(v,spec.CRAWLER)>0.5 { _balance(v,h,down,ahead,ridden) } else { write_f(v,BANK,0.0) write_f(v,LIFT_HELP,0.0) }
   write_f(v,ENV+7,_unit(read_f(v,ENV+7)+h*(stop*pace/100.0-0.045),0.0))
   write_f(v,ENV+8,(read_f(v,S)*axis_x(v,0)+read_f(v,S+1)*axis_x(v,1)+read_f(v,S+2)*axis_x(v,2))/read_f(v,spec.MASS))
   write_f(v,ENV+9,(read_f(v,S)*axis_z(v,0)+read_f(v,S+1)*axis_z(v,1)+read_f(v,S+2)*axis_z(v,2))/read_f(v,spec.MASS))
   k=0
   while k<3 { write_f(v,VEL+k,read_f(v,VEL+k)+read_f(v,S+k)*h/read_f(v,spec.MASS)) k+=1 }
   _twist(v,read_f(v,S+3)*h,read_f(v,S+4)*h,read_f(v,S+5)*h)
   _body(v,q,tree,step_leaves,step_leaf_n,leaves)
   if (uy<0.25 || read_f(v,RECOVERY)!=0.0) && read_f(v,spec.MOTORCYCLE)<0.5 {
      _recover_roll(v,q,tree,h,pace,uy)
   }
   _move(v,h)
}

fn _move(ptr v,f64 h) {
   memcpy(v+8*WAS,v+8*POS,24) memcpy(v+8*(WAS+3),v+8*TURN,32)
   mut int k=0
   while k<3 { write_f(v,POS+k,read_f(v,POS+k)+read_f(v,VEL+k)*h) k+=1 }
   def f64 a=0.5*h*read_f(v,SPIN),b=0.5*h*read_f(v,SPIN+1),c=0.5*h*read_f(v,SPIN+2)
   def f64 x=read_f(v,TURN),y=read_f(v,TURN+1),z=read_f(v,TURN+2),w=read_f(v,TURN+3)
   def f64 nx=x+a*w+b*z-c*y,ny=y+b*w+c*x-a*z,nz=z+c*w+a*y-b*x,nw=w-a*x-b*y-c*z
   def f64 n=1.0/sqrt(nx*nx+ny*ny+nz*nz+nw*nw)
   write_f(v,TURN,nx*n) write_f(v,TURN+1,ny*n) write_f(v,TURN+2,nz*n) write_f(v,TURN+3,nw*n)
   _axes(v)
}

;; Each ball sweeps when its point speed could cross a significant
;; fraction of the contact radius in one step. Include rotation at the
;; witness point. Slow resting contacts only need the overlap pass.
fn _contact(ptr v,ptr q,ptr tree,f64 bx,f64 by,f64 bz,f64 r,bool tyre,ptr leaves=0,int leaf_n=-1) {
   def f64 px0=read_f(v,POS),py0=read_f(v,POS+1),pz0=read_f(v,POS+2)
   def f64 x=px0+read_f(v,AXES)*bx+read_f(v,AXES+3)*by+read_f(v,AXES+6)*bz
   def f64 y=py0+read_f(v,AXES+1)*bx+read_f(v,AXES+4)*by+read_f(v,AXES+7)*bz
   def f64 z=pz0+read_f(v,AXES+2)*bx+read_f(v,AXES+5)*by+read_f(v,AXES+8)*bz
   def bool use_leaves=leaves && leaf_n>=0
   mut f64 deep=0.0
   def bool hit_rec=use_leaves ? cast.recover_in(q,tree,leaves,leaf_n,x,y,z,r) : cast.recover(q,tree,x,y,z,r)
   if hit_rec { deep= -cast.fraction(q) }
   else {
      def f64 dx=STEP*point_speed(v,x,y,z,0),dy=STEP*point_speed(v,x,y,z,1),dz=STEP*point_speed(v,x,y,z,2)
      if dx*dx+dy*dy+dz*dz<0.16*r*r { return }
      def bool hit_sph=use_leaves ? cast.sphere_in(q,tree,leaves,leaf_n,x,y,z,dx,dy,dz,r) : cast.sphere(q,tree,x,y,z,dx,dy,dz,r)
      if !hit_sph { return }
   }
   def f64 nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
   ;; The suspension already carries what it can reach (_struts takes a lean
   ;; above 0.35), and an upright car rides up kerbs on it. Tilted, anything
   ;; steeper is the tyre's own business: with a gap between the two limits a
   ;; truck on its side sank through the floor.
   if tyre && nx*read_f(v,AXES+3)+ny*read_f(v,AXES+4)+nz*read_f(v,AXES+5)>(read_f(v,AXES+4)<0.88 ? 0.35 : 0.16) { return }
   def f64 px=x-nx*(r-deep),py=y-ny*(r-deep),pz=z-nz*(r-deep)
   write_f(v,CONTACT+9,px) write_f(v,CONTACT+10,py) write_f(v,CONTACT+11,pz)
   _surface(v,CONTACT,cast.owner(q))
   def f64 a=px-px0,b=py-py0,c=pz-pz0
   def f64 vx0=read_f(v,VEL),vy0=read_f(v,VEL+1),vz0=read_f(v,VEL+2)
   def f64 sx0=read_f(v,SPIN),sy0=read_f(v,SPIN+1),sz0=read_f(v,SPIN+2)
   def f64 gx=vx0+sy0*c-sz0*b-read_f(v,CONTACT+30),gy=vy0+sz0*a-sx0*c-read_f(v,CONTACT+31),gz=vz0+sx0*b-sy0*a-read_f(v,CONTACT+32)
   def f64 closing=gx*nx+gy*ny+gz*nz
   if deep>0.004 {
      def f64 out=low(r*0.25,(deep-0.004)*0.35)
      write_f(v,POS,px0+nx*out) write_f(v,POS+1,py0+ny*out) write_f(v,POS+2,pz0+nz*out)
   }
   if closing<0.0 {
      def f64 mass=read_f(v,spec.MASS)
      def f64 j=low(mass*read_f(v,spec.IMPACT_LIMIT),-(closing*(closing< -2.0 ? 1.12 : 1.0))/_give(v,a,b,c,nx,ny,nz))
      ;; Friction against the sliding direction, inside the cone.
      def f64 sx=gx-closing*nx,sy=gy-closing*ny,sz=gz-closing*nz
      def f64 sl=sqrt(sx*sx+sy*sy+sz*sz)
      def f64 d=sl>1e-5 ? low((tyre ? 0.75 : read_f(v,spec.METAL))*j,sl/_give(v,a,b,c,sx/sl,sy/sl,sz/sl))/sl : 0.0
      write_f(v,ENV+5,read_f(v,ENV+5)+d*sl*sl/STEP)
      def f64 calm=read_f(v,STAT+1)
      push(v,px,py,pz,nx*j-sx*d,ny*j-sy*d,nz*j-sz*d)
      write_f(v,STAT+1,calm)
      if !tyre && j>0.5*mass { _record(v,bx,by,bz,r,nx,ny,nz,j,-closing) }
   }
}

fn _shoulder(ptr v,ptr q,ptr tree,int i,f64 cx,f64 cy,f64 cz,ptr leaves=0,int leaf_n=-1) {
   ;; Rolled over, a wide tyre stands on the edge of its tread. Find the
   ;; nearest surface about the whole wheel and touch it with the point of
   ;; the cylinder that reaches furthest that way.
   def f64 size=radius(v,i),half=0.5*read_f(v,spec.WHEEL_W),r=0.10
   def f64 wx=world_point(v,cx,cy,cz,0),wy=world_point(v,cx,cy,cz,1),wz=world_point(v,cx,cy,cz,2)
   def f64 rr=sqrt(size*size+half*half)
   def bool hit=leaves && leaf_n>=0 ? cast.recover_in(q,tree,leaves,leaf_n,wx,wy,wz,rr) : cast.recover(q,tree,wx,wy,wz,rr)
   if !hit { return }
   def f64 nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
   def f64 a=nx*read_f(v,AXES)+ny*read_f(v,AXES+1)+nz*read_f(v,AXES+2)
   def f64 b=nx*read_f(v,AXES+3)+ny*read_f(v,AXES+4)+nz*read_f(v,AXES+5)
   def f64 c=nx*read_f(v,AXES+6)+ny*read_f(v,AXES+7)+nz*read_f(v,AXES+8)
   if b>0.35 { return }
   def f64 round=sqrt(b*b+c*c),k=round>0.02 ? (size-r)/round : 0.0
   _contact(v,q,tree,cx-(a>0.02 ? half-r : (a< -0.02 ? r-half : 0.0)),cy-b*k,cz-c*k,r,true,leaves,leaf_n)
}

fn _body(ptr v,ptr q,ptr tree,ptr leaves=0,int leaf_n=-1,ptr root_buf=0) {
   mut ptr body_leaves=leaves
   mut int body_leaf_n=leaf_n
   if leaves && leaf_n>0 && root_buf {
      ;; Filter step leaves once against the tight chassis-body OBB so the 14
      ;; body balls skip road/ramp leaves far below the undercarriage.
      mut f64 lx_min=1e30,lx_max=-1e30,ly_min=1e30,ly_max=-1e30,lz_min=1e30,lz_max=-1e30
      mut int bi=0
      while bi<spec.BALLS {
         def int ba=spec.BODY+4*bi
         def f64 bx=read_f(v,ba),by=read_f(v,ba+1),bz=read_f(v,ba+2),br=read_f(v,ba+3)
         if bx-br<lx_min { lx_min=bx-br } if bx+br>lx_max { lx_max=bx+br }
         if by-br<ly_min { ly_min=by-br } if by+br>ly_max { ly_max=by+br }
         if bz-br<lz_min { lz_min=bz-br } if bz+br>lz_max { lz_max=bz+br }
         bi+=1
      }
      def f64 vx=read_f(v,VEL),vy=read_f(v,VEL+1),vz=read_f(v,VEL+2)
      def f64 sp=abs(read_f(v,SPIN))+abs(read_f(v,SPIN+1))+abs(read_f(v,SPIN+2))
      def f64 bx_h=high(abs(lx_min),abs(lx_max)),bz_h=high(abs(lz_min),abs(lz_max))
      def f64 by_c=0.5*(ly_min+ly_max),by_h=0.5*(ly_max-ly_min)
      def f64 b_rad=sqrt(bx_h*bx_h+high(abs(ly_min),abs(ly_max))*high(abs(ly_min),abs(ly_max))+bz_h*bz_h)
      def f64 margin=(sqrt(vx*vx+vy*vy+vz*vz)+sp*b_rad)*STEP+0.25
      body_leaves=root_buf+LEAF_CAP*8
      body_leaf_n=_filter_obb(v,tree,leaves,leaf_n,body_leaves,by_c,bx_h,by_h,bz_h,margin)
   }
   def bool has_att=attachment(tree)!=0
   if !leaves || body_leaf_n>0 || has_att {
      mut int i=0
      while i<spec.BALLS {
         def int a=spec.BODY+4*i
         _contact(v,q,tree,read_f(v,a),read_f(v,a+1),read_f(v,a+2),read_f(v,a+3),false,body_leaves,body_leaf_n)
         i+=1
      }
   }
   ;; The wheel barrel protrudes past a narrow cage. Follow the actual
   ;; steered tread at both shoulders and the hub, even with no ground.
   if leaves && leaf_n==0 && !has_att { return }
   def f64 tf=read_f(v,spec.TRACK_F),tr=read_f(v,spec.TRACK_R)
   def f64 bf=read_f(v,spec.BASE_F),br=read_f(v,spec.BASE_R)
   def f64 my=mount(v),half_w=read_f(v,spec.WHEEL_W)*0.5,up_y=read_f(v,AXES+4)
   def f64 px0=read_f(v,POS),py0=read_f(v,POS+1),pz0=read_f(v,POS+2)
   def f64 ax0=read_f(v,AXES),ax1=read_f(v,AXES+1),ax2=read_f(v,AXES+2)
   def f64 ay0=read_f(v,AXES+3),ay1=read_f(v,AXES+4),ay2=read_f(v,AXES+5)
   def f64 az0=read_f(v,AXES+6),az1=read_f(v,AXES+7),az2=read_f(v,AXES+8)
   def f64 vx0=read_f(v,VEL),vy0=read_f(v,VEL+1),vz0=read_f(v,VEL+2)
   def f64 sp0=abs(read_f(v,SPIN))+abs(read_f(v,SPIN+1))+abs(read_f(v,SPIN+2))
   def f64 spd0=sqrt(vx0*vx0+vy0*vy0+vz0*vz0)
   mut int i=0
   while i<4 {
      def int w=wheel(i)
      if read_f(v,w+26)<0.5 {
         def f64 side=i%2==0 ? 1.0 : -1.0
         def f64 cx=side*(i<2 ? tf : tr),cy=my-read_f(v,w),cz=i<2 ? bf : br
         def f64 rad=radius(v,i),r=low(rad,half_w),edge=rad-r
         def f64 st=read_f(v,w+4),sx=edge*sin(st),sz=edge*cos(st)
         mut ptr wl=leaves
         mut int wn=leaf_n
         if leaves && leaf_n>10 && root_buf {
            def f64 wx=px0+ax0*cx+ay0*cy+az0*cz
            def f64 wy=py0+ax1*cx+ay1*cy+az1*cz
            def f64 wz=pz0+ax2*cx+ay2*cy+az2*cz
            def f64 wrad=sqrt(rad*rad+half_w*half_w)+(spd0+sp0*(abs(cx)+abs(cy)+abs(cz)))*STEP+0.35
            wl=root_buf+LEAF_CAP*8
            wn=_filter_box(tree,leaves,leaf_n,wl,wx-wrad,wy-wrad,wz-wrad,wx+wrad,wy+wrad,wz+wrad)
         }
         if !leaves || wn>0 || has_att {
            _contact(v,q,tree,cx,cy,cz,r,true,wl,wn)
            _contact(v,q,tree,cx+sx,cy,cz+sz,r,true,wl,wn)
            _contact(v,q,tree,cx-sx,cy,cz-sz,r,true,wl,wn)
            if up_y<0.88 { _shoulder(v,q,tree,i,cx,cy,cz,wl,wn) }
         }
      }
      i+=1
   }
}

fn _record(ptr v,f64 x,f64 y,f64 z,f64 r,f64 nx,f64 ny,f64 nz,f64 j,f64 pace) {
   def f64 a=nx*read_f(v,AXES)+ny*read_f(v,AXES+1)+nz*read_f(v,AXES+2)
   def f64 b=nx*read_f(v,AXES+3)+ny*read_f(v,AXES+4)+nz*read_f(v,AXES+5)
   def f64 c=nx*read_f(v,AXES+6)+ny*read_f(v,AXES+7)+nz*read_f(v,AXES+8)
   def f64 px=x-a*r,py=y-b*r,pz=z-c*r
   def int n=int(read_f(v,STAT+8))
   mut int i=0
   ;; Blows close together in one frame are one dent.
   while i<n {
      def int k=HITS+i*HIT
      def f64 dx=read_f(v,k)-px,dy=read_f(v,k+1)-py,dz=read_f(v,k+2)-pz
      if dx*dx+dy*dy+dz*dz<0.09 { write_f(v,k+6,read_f(v,k+6)+j) write_f(v,k+7,high(read_f(v,k+7),pace)) return }
      i+=1
   }
   if n>=MAX_HITS { return }
   def int k=HITS+n*HIT
   write_f(v,k,px) write_f(v,k+1,py) write_f(v,k+2,pz)
   write_f(v,k+3,a) write_f(v,k+4,b) write_f(v,k+5,c) write_f(v,k+6,j) write_f(v,k+7,pace)
   write_f(v,STAT+8,float(n+1))
}

;; Sweep the two compound shells over their relative translation. A broad
;; reject keeps the 14 x 14 narrow phase off the usual separated path.
;; Call once for each moving pair after both have advanced by dt.
fn collide(ptr a,ptr b,f64 dt) f64 {
   if !a || !b || a==b || !(dt>=0.0 && dt<=0.1) { return 0.0 }
   def f64 dx=(read_f(a,VEL)-read_f(b,VEL))*dt,dy=(read_f(a,VEL+1)-read_f(b,VEL+1))*dt,dz=(read_f(a,VEL+2)-read_f(b,VEL+2))*dt
   if abs(read_f(a,0)-read_f(b,0))>8.0+abs(dx) || abs(read_f(a,1)-read_f(b,1))>8.0+abs(dy) || abs(read_f(a,2)-read_f(b,2))>8.0+abs(dz) { return 0.0 }
   def f64 travel=dx*dx+dy*dy+dz*dz
   mut f64 best=2.0,depth=0.0,nx=0.0,ny=0.0,nz=0.0,x=0.0,y=0.0,z=0.0
   for i in range(spec.BALLS) {
      def int u=spec.BODY+4*i
      def f64 ux=read_f(a,u),uy=read_f(a,u+1),uz=read_f(a,u+2),r=read_f(a,u+3)
      def f64 ax=world_point(a,ux,uy,uz,0),ay=world_point(a,ux,uy,uz,1),az=world_point(a,ux,uy,uz,2)
      for j in range(spec.BALLS) {
         def int w=spec.BODY+4*j
         def f64 bx=read_f(b,w),by=read_f(b,w+1),bz=read_f(b,w+2),size=r+read_f(b,w+3)
         def f64 rx=ax-world_point(b,bx,by,bz,0)-dx,ry=ay-world_point(b,bx,by,bz,1)-dy,rz=az-world_point(b,bx,by,bz,2)-dz
         def f64 c=rx*rx+ry*ry+rz*rz-size*size
         mut f64 t=0.0
         if c>0.0 {
            def f64 along=rx*dx+ry*dy+rz*dz,disc=along*along-travel*c
            if travel<1e-12 || along>=0.0 || disc<0.0 { continue }
            t=c/(sqrt(disc)-along)
            if t>1.0 || t>best { continue }
         }
         def f64 sx=rx+dx*t,sy=ry+dy*t,sz=rz+dz*t,len=sqrt(sx*sx+sy*sy+sz*sz)
         if len<1e-7 { continue }
         def f64 overlap=size-len-(1.0-t)*(sx*dx+sy*dy+sz*dz)/len
         if overlap<=0.0 || (t==best && overlap<=depth) { continue }
         best=t depth=overlap nx=sx/len ny=sy/len nz=sz/len
         x=ax-r*nx y=ay-r*ny z=az-r*nz
      }
   }
   if best>1.0 { return 0.0 }
   ;; Project along the entry normal, preserving the pair's centre of mass.
   def f64 ma=read_f(a,spec.MASS),mb=read_f(b,spec.MASS)
   def f64 out=high(0.0,depth-0.002),da=out*mb/(ma+mb),db=out-da
   write_f(a,0,read_f(a,0)+da*nx) write_f(a,1,read_f(a,1)+da*ny) write_f(a,2,read_f(a,2)+da*nz)
   write_f(b,0,read_f(b,0)-db*nx) write_f(b,1,read_f(b,1)-db*ny) write_f(b,2,read_f(b,2)-db*nz)
   ;; The renderer interpolates two poses. Carry the correction through
   ;; both, so a resolved impact never displays the two cars interleaved.
   for offset in [WAS,SHOW] {
      write_f(a,offset,read_f(a,offset)+da*nx) write_f(a,offset+1,read_f(a,offset+1)+da*ny) write_f(a,offset+2,read_f(a,offset+2)+da*nz)
      write_f(b,offset,read_f(b,offset)-db*nx) write_f(b,offset+1,read_f(b,offset+1)-db*ny) write_f(b,offset+2,read_f(b,offset+2)-db*nz)
   }
   x+=da*nx y+=da*ny z+=da*nz
   def f64 vx=point_speed(a,x,y,z,0)-point_speed(b,x,y,z,0),vy=point_speed(a,x,y,z,1)-point_speed(b,x,y,z,1),vz=point_speed(a,x,y,z,2)-point_speed(b,x,y,z,2)
   def f64 closing= -(vx*nx+vy*ny+vz*nz)
   if closing<=0.0 { return 0.0 }
   def f64 ax=x-read_f(a,0),ay=y-read_f(a,1),az=z-read_f(a,2)
   def f64 bx=x-read_f(b,0),by=y-read_f(b,1),bz=z-read_f(b,2)
   def f64 inv=_give(a,ax,ay,az,nx,ny,nz)+_give(b,bx,by,bz,nx,ny,nz)
   def f64 j=closing*(closing>2.0 ? 1.10 : 1.0)/inv
   def f64 tx=vx+closing*nx,ty=vy+closing*ny,tz=vz+closing*nz,sl=sqrt(tx*tx+ty*ty+tz*tz)
   mut f64 drag=0.0
   if sl>0.0001 {
      def f64 limit=low(read_f(a,spec.METAL),read_f(b,spec.METAL))*j
      drag=low(limit/sl,1.0/(_give(a,ax,ay,az,tx/sl,ty/sl,tz/sl)+_give(b,bx,by,bz,tx/sl,ty/sl,tz/sl)))
   }
   def f64 jx=j*nx-drag*tx,jy=j*ny-drag*ty,jz=j*nz-drag*tz
   push(a,x,y,z,jx,jy,jz) push(b,x,y,z,-jx,-jy,-jz)
   if j>0.5*ma { _record(a,local_point(a,x,y,z,0),local_point(a,x,y,z,1),local_point(a,x,y,z,2),0.0,nx,ny,nz,j,closing) }
   if j>0.5*mb { _record(b,local_point(b,x,y,z,0),local_point(b,x,y,z,1),local_point(b,x,y,z,2),0.0,-nx,-ny,-nz,j,closing) }
   j
}

;; A static constraint is available only while the locked rear axle can
;; carry the tangential demand. Re-sweep every tick, including while parked.
fn _park(ptr v) bool {
   if read_f(v,IN+3)<0.5 || read_f(v,IN+1)>0.01 || read_f(v,STAT+3)<4.0 || speed(v)>0.14 { return false }
   def f64 a=read_f(v,SPIN),b=read_f(v,SPIN+1),c=read_f(v,SPIN+2)
   if a*a+b*b+c*c>0.0001 { return false }
   mut f64 capacity=0.0,ny=0.0,total=0.0
   mut int i=0
   while i<4 {
      def int w=wheel(i)
      if read_f(v,w+1)<=0.0 || abs(read_f(v,w+30))+abs(read_f(v,w+31))+abs(read_f(v,w+32))>1e-6 { return false }
      if asleep(v) && abs(read_f(v,w)-read_f(v,w+34))>0.00001 { return false }
      if i>=2 { capacity+=low(_friction(v,w)*read_f(v,w+1),read_f(v,spec.HANDBRAKE)*read_f(v,IN+3)/radius(v,i)) }
      ny+=0.25*read_f(v,w+13)
      total+=read_f(v,w+1)
      i+=1
   }
   def f64 weight= -read_f(v,SCRATCH+1)
   if weight<=0.0 { return false }
   def f64 wind=sqrt(read_f(v,SCRATCH)*read_f(v,SCRATCH)+read_f(v,SCRATCH+2)*read_f(v,SCRATCH+2))
   if ny<=0.0 || weight*sqrt(high(0.0,1.0-ny*ny))+wind>capacity || abs(total-weight*ny)>0.025*weight { return false }
   write_f(v,STAT+2,1.0)
   ;; A parked step skips tyre forces and acceleration sampling.
   write_f(v,ENV+8,0.0) write_f(v,ENV+9,0.0)
   i=0
   while i<4 {
      def int w=wheel(i)
      write_f(v,w+34,read_f(v,w))
      write_f(v,w+15,0.0) write_f(v,w+16,0.0) write_f(v,w+36,0.0)
      write_f(v,w+2,0.0) write_f(v,w+20,0.0) write_f(v,w+5,0.0) write_f(v,w+6,0.0) write_f(v,w+7,0.0)
      if i<3 { write_f(v,VEL+i,0.0) write_f(v,SPIN+i,0.0) }
      i+=1
   }
   true
}

fn advance(ptr v,ptr q,ptr tree,f64 dt) int {
   "Run the fixed steps a frame needs and place the drawn pose between the last two. Returns the steps taken."
   if !v || !tree || !(dt>0.0) { return 0 }
   def f64 span=low(0.10,dt)
   mut f64 clock=read_f(v,STAT)+span
   mut int n=0
   if clock+1e-12>=STEP {
      def ptr lb=load64(v,8*LEAF_BUF)
      mut int leaf_n=-1
      mut f64 reach=0.0
      if lb {
         def f64 vx=read_f(v,VEL),vy=read_f(v,VEL+1),vz=read_f(v,VEL+2)
         def f64 sp=abs(read_f(v,SPIN))+abs(read_f(v,SPIN+1))+abs(read_f(v,SPIN+2))
         def f64 max_b=high(abs(read_f(v,spec.BASE_F)),abs(read_f(v,spec.BASE_R)))
         def f64 max_t=high(read_f(v,spec.TRACK_F),read_f(v,spec.TRACK_R))
         def f64 my=mount(v),travel=read_f(v,spec.TRAVEL),wr=read_f(v,spec.WHEEL_R),hw=0.5*read_f(v,spec.WHEEL_W)
         def f64 max_y=high(abs(my+LIFT),abs(my-travel))
         reach=sqrt(max_t*max_t+max_y*max_y+max_b*max_b)+sqrt(wr*wr+hw*hw)
         mut int bi=0
         while bi<spec.BALLS {
            def int ba=spec.BODY+4*bi
            def f64 bx=read_f(v,ba),by=read_f(v,ba+1),bz=read_f(v,ba+2),br=read_f(v,ba+3)
            reach=high(reach,sqrt(bx*bx+by*by+bz*bz)+br)
            bi+=1
         }
         def f64 pad=reach+(sqrt(vx*vx+vy*vy+vz*vz)+sp*reach)*span+1.0
         leaf_n=cast.gather(q,tree,read_f(v,POS),read_f(v,POS+1),read_f(v,POS+2),vx*span,vy*span,vz*span,pad,lb,LEAF_CAP)
      }
      while clock+1e-12>=STEP {
         _step(v,q,tree,STEP,lb,leaf_n,reach)
         clock=high(0.0,clock-STEP) n+=1
      }
   }
   write_f(v,STAT,clock)
   def f64 t=asleep(v) ? 1.0 : clock/STEP
   mut int k=0
   while k<3 { write_f(v,SHOW+k,read_f(v,WAS+k)+(read_f(v,POS+k)-read_f(v,WAS+k))*t) k+=1 }
   mut f64 dot=0.0
   k=3
   while k<7 { dot+=read_f(v,WAS+k)*read_f(v,TURN+k-3) k+=1 }
   def f64 sign=dot<0.0 ? -1.0 : 1.0
   mut f64 size=0.0
   k=3
   while k<7 {
      def f64 x=read_f(v,WAS+k)+(sign*read_f(v,TURN+k-3)-read_f(v,WAS+k))*t
      write_f(v,SHOW+k,x) size+=x*x
      k+=1
   }
   size=1.0/sqrt(size)
   k=3
   while k<7 { write_f(v,SHOW+k,read_f(v,SHOW+k)*size) k+=1 }
   ;; Pose, strut, steering pivot and spin sample the same two ticks.
   k=0
   while k<4 {
      def int w=wheel(k)
      def f64 old=read_f(v,w+40),diff=read_f(v,w+3)-old
      def f64 turn=diff>3.14159265 ? diff-6.28318530718 : (diff< -3.14159265 ? diff+6.28318530718 : diff)
      write_f(v,w+27,read_f(v,w+39)+t*(read_f(v,w)-read_f(v,w+39)))
      write_f(v,w+42,old+t*turn)
      write_f(v,w+43,read_f(v,w+41)+t*(read_f(v,w+4)-read_f(v,w+41)))
      k+=1
   }
   n
}
