;; Wing-suit glide: dive to gain speed, pull up to trade it for height. The
;; glider keeps its own full orientation, so it can roll, bank and loop; the
;; mouse turns it about its own axes, W/S pitch the nose, Shift thrusts,
;; A/D roll and banking turns it. Let go and it settles level again,
;; upright or on its back, whichever is nearer, with its turns damped,
;; also with the nose straight up or down. Held thrust
;; keeps building speed, more of it the higher it flies. Control authority
;; grows with airspeed. Metres, seconds; the body's yaw and pitch follow the
;; nose so the rest of the game sees where it points.
module core.math.physics.glider(top_speed,takeoff,land,fly,roll_of,rocket,stunt,up_of,latch_keys)
use core
use core.math (sin,cos,sqrt,abs,exp,atan2,asin)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.math.physics.character as mover

def f64 rad=0.017453292519943295

;; The original behaviour runs per 1/20 s tick in blocks; one block is 1 m.
def f64 TICK=20.0

fn _qmul(list a,list b) list {
   def f64 ax=float(a[0]),ay=float(a[1]),az=float(a[2]),aw=float(a[3])
   def f64 bx=float(b[0]),by=float(b[1]),bz=float(b[2]),bw=float(b[3])
   [aw*bx+ax*bw+ay*bz-az*by, aw*by-ax*bz+ay*bw+az*bx, aw*bz+ax*by-ay*bx+az*bw, aw*bw-ax*bx-ay*by-az*bz]
}

fn _axis(f64 x,f64 y,f64 z,f64 angle) list {
   def f64 s=sin(angle*0.5)
   [x*s,y*s,z*s,cos(angle*0.5)]
}

fn _rotate(list q,f64 x,f64 y,f64 z) list {
   def f64 qx=float(q[0]),qy=float(q[1]),qz=float(q[2]),qw=float(q[3])
   def f64 tx=2.0*(qy*z-qz*y),ty=2.0*(qz*x-qx*z),tz=2.0*(qx*y-qy*x)
   [x+qw*tx+qy*tz-qz*ty, y+qw*ty+qz*tx-qx*tz, z+qw*tz+qx*ty-qy*tx]
}

fn _normal(list q) list {
   def f64 n=sqrt(float(q[0])*float(q[0])+float(q[1])*float(q[1])+float(q[2])*float(q[2])+float(q[3])*float(q[3]))
   if n<1e-9 { return [0.0,0.0,0.0,1.0] }
   [float(q[0])/n,float(q[1])/n,float(q[2])/n,float(q[3])/n]
}

;; Local axes: forward is -z, up is +y, right is +x.
fn _forward(list q) list { _rotate(q,0.0,0.0,-1.0) }

fn _up(list q) list { _rotate(q,0.0,1.0,0.0) }

fn _from_angles(f64 yaw,f64 pitch) list {
   ;; Yaw turns right about world up (negative about +y), pitch lifts the nose.
   _normal(_qmul(_axis(0.0,1.0,0.0,-yaw*rad),_axis(1.0,0.0,0.0,pitch*rad)))
}

fn up_of(dict b) list {
   "The glider's up direction in the world, or world up when not flying."
   if !b.get("gliding",false) || b.get("glide_q",[]).len!=4 { return [0.0,1.0,0.0] }
   _up(b["glide_q"])
}

fn roll_of(dict b) f64 {
   "Roll in radians, measured against the yaw and pitch of the nose."
   if !b.get("gliding",false) || b.get("glide_q",[]).len!=4 { return 0.0 }
   def q=b["glide_q"],f=_forward(b["glide_q"]),u=_up(b["glide_q"])
   def f64 y=atan2(float(f[0]),-float(f[2])),p=asin(low(1.0,high(-1.0,float(f[1]))))
   def f64 rx=cos(y),rz=sin(y)
   def f64 ux=-sin(y)*sin(p),uy=cos(p),uz=cos(y)*sin(p)
   atan2(float(u[0])*rx+float(u[2])*rz,float(u[0])*ux+float(u[1])*uy+float(u[2])*uz)
}

fn _smooth(f64 a,f64 b,f64 x) f64 {
   def f64 t=x<=a ? 0.0 : (x>=b ? 1.0 : (x-a)/(b-a))
   t*t*(3.0-2.0*t)
}

fn _lean(list g,list heading) f64 {
   ;; How far the wings are rolled from level, in radians. The horizon gives
   ;; no answer straight up or down, so there the last heading does: diving,
   ;; the top of the view points ahead, climbing, it points back.
   def f=_forward(g),u=_up(g)
   def f64 fx=float(f[0]),fy=float(f[1]),fz=float(f[2])
   ;; The heading has a say only within some ten degrees of the vertical.
   def f64 k= -0.35*fy*(1.0-_smooth(0.10,0.24,sqrt(fx*fx+fz*fz)))
   mut f64 tx= -fy*fx+k*float(heading[0]),ty=1.0-fy*fy,tz= -fy*fz+k*float(heading[1])
   def f64 along=tx*fx+ty*fy+tz*fz
   tx-=along*fx ty-=along*fy tz-=along*fz
   if tx*tx+ty*ty+tz*tz<1e-6 { return 0.0 }
   def f64 ux=float(u[0]),uy=float(u[1]),uz=float(u[2])
   ;; Positive with the right wing down, like roll_of.
   def f64 cx=ty*uz-tz*uy,cy=tz*ux-tx*uz,cz=tx*uy-ty*ux
   atan2(cx*fx+cy*fy+cz*fz,tx*ux+ty*uy+tz*uz)
}

fn top_speed(f64 y) f64 {
   "What thrust can reach at a height, in m/s: a brisk glide near the ground, hundreds above the clouds."
   def f64 up=high(0.0,y)
   low(950.0,55.0+up*0.9)
}

fn takeoff(dict b,bool surface=false) {
   "Open the wings in the air: start from the current view and keep the jump's speed, plus a small push."
   def q=_from_angles(float(b["yaw"]),float(b["pitch"]))
   def f=_forward(q)
   b["glide_q"]=q
   b["gliding"]=true
   b["glide_seen"]=[float(b["yaw"]),float(b["pitch"])]
   ;; Easy take-off: the wings open with a beat that lifts clear of the
   ;; ground, so a jump from flat ground is enough.
   b["vx"]=float(b["vx"])+3.0*float(f[0])
   b["vz"]=float(b["vz"])+3.0*float(f[2])
   b["vy"]=high(float(b["vy"]),6.5)
   b["glide_time"]=0.0
   b["glide_mouse"]=[0.0,0.0]
   b["glide_pitch_rate"]=0.0
   b["glide_roll_rate"]=0.0
   b["glide_boost"]=0.0
   b["rocket"]=0.0 b["rocket_speed"]=0.0 b["rocket_at"]= -1.0
   b["glide_heading"]=[sin(float(b["yaw"])*rad),-cos(float(b["yaw"])*rad)]
   b["surface_jump_at"]= -9.0
   b["air_jumps"]=0
   b["water_exit"]=surface ? 0.42 : 0.0
   b["swimming"]=false
}

fn latch_keys(dict b,dict input) {
   "W, S or a tilted stick still held from the run-up is not a flight input: each counts again once released."
   def f64 sy=float(input.get("move_y",0.0))
   b["fly_hold_w"]=input.get("key_w",false)
   b["fly_hold_s"]=input.get("key_s",false)
   b["fly_hold_y"]=sy>0.15 || sy< -0.15
}

;; Clears a latch once its input is let go; true while it still holds.
fn _held(dict b,str key,bool down) bool {
   if !b.get(key,false) { return false }
   if !down { b[key]=false return false }
   true
}

fn rocket(dict b) {
   "Chain distinct taps within 380 ms. Holding sustains the last target."
   def f64 now=float(b["clock"]),gap=now-float(b.get("rocket_at",-1.0))
   def f64 vx=float(b["vx"]),vy=float(b["vy"]),vz=float(b["vz"])
   def f64 pace=sqrt(vx*vx+vy*vy+vz*vz)
   def f64 previous=high(32.0,high(pace,float(b.get("rocket_speed",0.0))))
   def f64 target=gap<0.38 ? previous*(1.22+0.58*(1.0-gap/0.38)) : high(32.0,pace)
   b["rocket_speed"]=low(top_speed(float(b["y"])),target)
   b["rocket_at"]=now
   b["rocket"]=1.1
}

fn stunt(dict b,dict input) {
   "Z in flight: a barrel roll toward A or D (right by default), or with S
   a full loop over the top."
   if float(b.get("barrel",0.0))>0.0 || float(b.get("loop",0.0))>0.0 { return }
   ;; A stick pulled back or pushed left counts as S or A.
   def f64 sx=float(input.get("move_x",0.0)),sy=float(input.get("move_y",0.0))
   if input.get("key_s",false) || sy>0.5 { b["loop"]=1.25 b["loop_dir"]=1.0 return }
   b["barrel"]=0.62
   mut f64 side=1.0
   if input.get("key_a",false) || sx< -0.3 { side= -1.0 }
   b["barrel_dir"]=side
}

fn _qconj(list q) list { [-float(q[0]),-float(q[1]),-float(q[2]),float(q[3])] }

fn land(dict b) {
   "Fold the wings. The body keeps its velocity; the walker takes over."
   b["gliding"]=false
   ;; A walking view stops short of straight up and down.
   b["pitch"]=low(85.0,high(-85.0,float(b["pitch"])))
   b["glide_q"]=[]
   b["glide_roll"]=0.0
   b["barrel"]=0.0
   b["loop"]=0.0
   b["glide_mouse"]=[0.0,0.0]
   b["glide_pitch_rate"]=0.0
   b["glide_roll_rate"]=0.0
   b["glide_boost"]=0.0
   b["rocket"]=0.0 b["rocket_speed"]=0.0 b["rocket_at"]= -1.0
   b["water_exit"]=0.0
   b["air_jumps"]=0
}

fn _publish(dict b) {
   def f=_forward(b["glide_q"])
   def f64 yaw=atan2(float(f[0]),-float(f[2]))/rad
   def f64 pitch=asin(low(1.0,high(-1.0,float(f[1]))))/rad
   ;; The view takes the exact nose, so it stays with the wings over the top
   ;; of a loop. The next frame's mouse motion is measured from here.
   b["yaw"]=yaw b["pitch"]=pitch
   b["glide_seen"]=[yaw,pitch]
   b["glide_roll"]=roll_of(b)
}

fn _wrap(f64 a) f64 {
   mut f64 d=a
   while d>180.0 { d-=360.0 }
   while d< -180.0 { d+=360.0 }
   d
}

fn fly(dict b,ptr q,ptr tree,dict input,f64 elapsed) {
   "One frame of flight. Ends on the ground or in water; crouch folds the wings."
   if elapsed<=0.0 || b.get("glide_q",[]).len!=4 { return }
   def f64 dt=low(0.1,elapsed)
   def f64 speed=sqrt(float(b["vx"])*float(b["vx"])+float(b["vy"])*float(b["vy"])+float(b["vz"])*float(b["vz"]))
   ;; Control surfaces bite harder with airflow.
   def f64 authority=low(1.0,high(0.35,speed/16.0))
   ;; The mouse turns the glider about its own axes. The view handed back
   ;; last frame is the zero, so only this frame's motion counts.
   def seen=b.get("glide_seen",[float(b["yaw"]),float(b["pitch"])])
   def f64 dyaw=_wrap(float(input.get("yaw",seen[0]))-float(seen[0]))
   def f64 dpitch=float(input.get("pitch",seen[1]))-float(seen[1])
   ;; Mouse motion is eased in rather than snapped: what is not used this
   ;; frame waits for the next one. Yaw eases slower than pitch so turns
   ;; flow while the nose stays crisp (do-a-barrel-roll's 2.5 : 1 split).
   def held=b.get("glide_mouse",[0.0,0.0])
   def f64 wy=float(held[0])+dyaw,wp=float(held[1])+dpitch
   def f64 take_y=1.0-exp(-14.0*dt),take_p=1.0-exp(-22.0*dt)
   def f64 use_y=wy*take_y,use_p=wp*take_p
   b["glide_mouse"]=[wy-use_y,wp-use_p]
   mut list g=b["glide_q"]
   ;; Level, either way up, the mouse turns round the horizon at any pitch;
   ;; on its side the glider turns round its own axis.
   mut list heading=b.get("glide_heading",[])
   if heading.len!=2 { heading=[sin(float(b["yaw"])*rad),-cos(float(b["yaw"])*rad)] }
   def f64 over=cos(_lean(g,heading)),upright=_smooth(0.25,0.85,abs(over)),turn= -use_y*rad*authority
   if upright>0.0 {
      def f64 a=over<0.0 ? -turn*upright : turn*upright,hx=float(heading[0]),hz=float(heading[1])
      g=_qmul(_axis(0.0,1.0,0.0,a),g)
      heading=[hx*cos(a)+hz*sin(a),hz*cos(a)-hx*sin(a)]
   }
   if upright<1.0 { g=_qmul(g,_axis(0.0,1.0,0.0,turn*(1.0-upright))) }
   g=_qmul(g,_axis(1.0,0.0,0.0,use_p*rad*authority))
   ;; W pushes the nose down, S pulls it up; the stick does the same in
   ;; proportion (move_y is negative forward). The rate eases in and out and
   ;; scales with airflow. A held key carries on over the top.
   ;; Keys held through take-off wait for a release (latch_keys).
   mut f64 pitch_in=0.0
   def bool kw=input.get("key_w",false),ks=input.get("key_s",false)
   if kw && !_held(b,"fly_hold_w",kw) { pitch_in-=1.0 }
   if !kw { _=_held(b,"fly_hold_w",false) }
   if ks && !_held(b,"fly_hold_s",ks) { pitch_in+=1.0 }
   if !ks { _=_held(b,"fly_hold_s",false) }
   def f64 stick_y=float(input.get("move_y",0.0))
   def bool tilt=stick_y>0.15 || stick_y< -0.15
   if tilt && !_held(b,"fly_hold_y",tilt) { pitch_in+=stick_y }
   if !tilt { _=_held(b,"fly_hold_y",false) }
   if float(b.get("loop",0.0))>0.0 { pitch_in=0.0 }
   if pitch_in>1.0 { pitch_in=1.0 }
   if pitch_in< -1.0 { pitch_in= -1.0 }
   def f64 want=pitch_in*1.6*high(0.55,authority)
   def f64 rate=float(b.get("glide_pitch_rate",0.0))
   def f64 eased=rate+(want-rate)*(1.0-exp(-(want==0.0 ? 9.0 : 6.0)*dt))
   b["glide_pitch_rate"]=eased
   if eased>0.0005 || eased< -0.0005 { g=_qmul(g,_axis(1.0,0.0,0.0,eased*dt)) }
   ;; A/D roll; let go, and the wings come level, upright or inverted.
   mut f64 roll_in=0.0
   if input.get("key_d",false) { roll_in+=1.0 }
   if input.get("key_a",false) { roll_in-=1.0 }
   ;; The left stick rolls in proportion to its tilt.
   def f64 stick_x=float(input.get("move_x",0.0))
   if stick_x>0.15 || stick_x< -0.15 { roll_in+=stick_x }
   if roll_in>1.0 { roll_in=1.0 }
   if roll_in< -1.0 { roll_in= -1.0 }
   b["glide_roll"]=roll_of(b)
   def f64 roll=float(b["glide_roll"])
   ;; Stunts run at full rate whatever the airspeed: one turn each.
   def f64 barrel=float(b.get("barrel",0.0)),loop=float(b.get("loop",0.0))
   mut list turned=[0.0,0.0,0.0,1.0]
   if barrel>0.0 {
      def f64 used=low(dt,barrel)
      g=_qmul(g,_axis(0.0,0.0,-1.0,float(b.get("barrel_dir",1.0))*6.28318530718/0.62*used))
      b["barrel"]=barrel-used
   }
   if loop>0.0 {
      def f64 used=low(dt,loop)
      def before=g
      g=_normal(_qmul(g,_axis(1.0,0.0,0.0,float(b.get("loop_dir",1.0))*6.28318530718/1.25*used)))
      turned=_qmul(g,_qconj(before))
      b["loop"]=loop-used
   }
   ;; Remember where it was heading while the nose is near the horizon.
   def ahead=_forward(g)
   def f64 flat=sqrt(float(ahead[0])*float(ahead[0])+float(ahead[2])*float(ahead[2]))
   if flat>0.12 {
      def f64 take=1.0-exp(-14.0*dt*_smooth(0.12,0.30,flat))
      def f64 hx=float(heading[0])+(float(ahead[0])/flat-float(heading[0]))*take
      def f64 hz=float(heading[1])+(float(ahead[2])/flat-float(heading[1]))*take
      def f64 n=sqrt(hx*hx+hz*hz)
      if n>0.01 { heading=[hx/n,hz/n] }
   }
   ;; The roll has a rate of its own that eases in and out. Without a hand
   ;; on it, it aims for level: quick from afar, gentle at the end.
   mut f64 roll_rate=float(b.get("glide_roll_rate",0.0))
   if barrel<=0.0 && loop<=0.0 {
      mut f64 aim=roll_in*2.6*authority
      if roll_in==0.0 {
         ;; Level is level either way up: on its back the glider steadies
         ;; there, head to the ground, and only a roll brings it round.
         mut f64 lean=_lean(g,heading)
         if lean>1.5707963267948966 { lean-=3.141592653589793 }
         elif lean< -1.5707963267948966 { lean+=3.141592653589793 }
         aim= -2.8*lean
         aim=low(2.4,high(-2.4,aim))
      }
      roll_rate+=(aim-roll_rate)*(1.0-exp(-(roll_in==0.0 ? 8.0 : 11.0)*dt))
      g=_qmul(g,_axis(0.0,0.0,-1.0,roll_rate*dt))
   } else { roll_rate=0.0 }
   b["glide_roll_rate"]=roll_rate
   ;; Banking: a lowered wing turns the glider toward it about world up.
   def f=_forward(g)
   def f64 level=sqrt(float(f[0])*float(f[0])+float(f[2])*float(f[2]))
   if barrel<=0.0 {
      def f64 a= -sin(roll)*level*0.9*authority*dt,hx=float(heading[0]),hz=float(heading[1])
      g=_qmul(_axis(0.0,1.0,0.0,a),g)
      heading=[hx*cos(a)+hz*sin(a),hz*cos(a)-hx*sin(a)]
   }
   b["glide_heading"]=heading
   g=_normal(g)
   b["glide_q"]=g
   ;; A loop carries the velocity round with the nose.
   if loop>0.0 {
      def v=_rotate(turned,float(b["vx"]),float(b["vy"]),float(b["vz"]))
      b["vx"]=float(v[0]) b["vy"]=float(v[1]) b["vz"]=float(v[2])
   }
   ;; Flight model, integrated in ticks of the original behaviour.
   def look=_forward(g)
   def f64 lx=float(look[0]),ly=float(look[1]),lz=float(look[2])
   def f64 k=dt*TICK
   mut f64 vx=float(b["vx"])/TICK,vy=float(b["vy"])/TICK,vz=float(b["vz"])/TICK
   def f64 dive=asin(low(1.0,high(-1.0,ly)))
   def f64 hl=sqrt(lx*lx+lz*lz),hv=sqrt(vx*vx+vz*vz)
   def f64 c2=cos(dive)*cos(dive)
   vy+=(-0.08+c2*0.06)*k
   if vy<0.0 && hl>0.0 {
      def f64 lift=vy*-0.1*c2*k
      vy+=lift vx+=lx*lift/hl vz+=lz*lift/hl
   }
   if dive>0.0 && hl>0.0 {
      ;; The bonus for pulling up belongs to a glide: past 40 m/s it stops
      ;; growing, or a fast climb would bend straight up.
      def f64 climb=low(hv,40.0/TICK)*sin(dive)*0.04*k
      vy+=climb*3.2 vx-=lx*climb/hl vz-=lz*climb/hl
   }
   if hl>0.0 {
      vx+=(lx/hl*hv-vx)*0.1*k
      vz+=(lz/hl*hv-vz)*0.1*k
   }
   ;; Under held thrust the climb drags no more than level flight does.
   def bool pushing=input.get("key_shift",false)
   def f64 keep=exp(k*-0.01005),keep_y=exp(k*(pushing ? -0.01005 : -0.0202))
   vx*=keep vy*=keep_y vz*=keep
   ;; Velocity here is in metres per tick. Holding extends the burn
   ;; without synthesizing taps or braking a faster dive.
   def f64 burn=float(b.get("rocket",0.0))
   if burn>0.0 {
      def f64 pull=1.0-exp(k*-0.693147)
      def f64 target=high(speed,low(top_speed(float(b["y"])),float(b.get("rocket_speed",32.0))))/TICK
      vx+=(lx*target-vx)*pull
      vy+=(ly*target-vy)*pull
      vz+=(lz*target-vz)*pull
      if !input.get("key_space",false) { b["rocket"]=high(0.0,burn-dt) }
   }
   ;; Gentle thrust on Shift (sprint), along the nose; W/S steer the pitch.
   ;; Held, it builds: six seconds to full push, gone in one when released.
   def f64 boost=low(1.0,high(0.0,float(b.get("glide_boost",0.0))+(pushing ? dt/6.0 : -dt)))
   b["glide_boost"]=boost
   def f64 most=top_speed(float(b["y"]))
   if pushing && speed<most {
      def f64 thrust=5.5+boost*boost*(0.25*most)
      def f64 push=thrust*low(1.0,(most-speed)/12.0)*dt/TICK
      vx+=lx*push vy+=ly*push vz+=lz*push
   }
   ;; Under full thrust the path swings round onto the nose.
   if boost>0.0 {
      def f64 pace=sqrt(vx*vx+vy*vy+vz*vz),swing=1.0-exp(-3.0*boost*dt)
      vx+=(lx*pace-vx)*swing vy+=(ly*pace-vy)*swing vz+=(lz*pace-vz)*swing
   }
   vx*=TICK vy*=TICK vz*=TICK
   ;; Move with the walker's capsule; anything that stops it is an impact.
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"]),h=float(b.get("height",1.42))
   cast.slide(q,tree,x,y,z,vx*dt,vy*dt,vz*dt,0.18,h)
   def f64 nx=cast.position(q,0),ny=cast.position(q,1),nz=cast.position(q,2)
   def f64 mx=(nx-x)/dt,my=(ny-y)/dt,mz=(nz-z)/dt
   def f64 before=sqrt(vx*vx+vy*vy+vz*vz),after=sqrt(mx*mx+my*my+mz*mz)
   b["x"]=nx b["y"]=ny b["z"]=nz
   b["vx"]=mx b["vy"]=my b["vz"]=mz
   b["clock"]=float(b["clock"])+dt
   b["air"]=float(b.get("air",0.0))+dt
   b["fly_w"]=low(1.0,float(b.get("fly_w",0.0))+dt*4.0)
   b["swim"]=high(0.0,float(b.get("swim",0.0))-dt*5.0)
   b["ground"]=false
   _publish(b)
   if b.get("glide_trace",false) {
      b["glide_print"]=float(b.get("glide_print",0.0))+dt
      if float(b["glide_print"])>=0.2 {
         b["glide_print"]=0.0
         print("[glide] fly y",ny,"speed",after,"pitch",float(b["pitch"]),"roll",float(b["glide_roll"]),"rocket",float(b.get("rocket",0.0)))
      }
   }
   ;; Losing a lot of speed at once is a crash; the landing rules apply.
   if before-after>8.0 && after<0.6*before && float(b["glide_time"])>0.35 { b["impact_speed"]=before-after }
   b["glide_time"]=float(b.get("glide_time",0.0))+dt
   def bool floor=my<=0.5 && float(b["glide_time"])>0.35 && mover.stick(q,tree,nx,ny,nz,0.18,h,0.06)
   ;; A surface takeoff must carry the lower cap out of the water before
   ;; ordinary water entry can fold the wings. The allowance ends as soon
   ;; as it clears, stops rising (including a ceiling hit), or times out.
   def f64 surface=float(input.get("water_level",-100000.0))+0.2
   def f64 exit_left=high(0.0,float(b.get("water_exit",0.0))-dt)
   def bool leaving=exit_left>0.0 && ny<surface && my>0.5
   b["water_exit"]=leaving ? exit_left : 0.0
   b["water_depth"]=high(0.0,surface-0.02-ny)
   def bool wet=ny<surface && !leaving
   if floor || wet {
      ;; Water stops a dive within a body length: keep a little glide.
      if wet { b["vx"]=float(b["vx"])*0.3 b["vy"]=high(float(b["vy"])*0.2,-2.0) b["vz"]=float(b["vz"])*0.3 }
      if floor { b["y"]=cast.position(q,1) b["ground"]=true b["impact_speed"]=high(float(b["impact_speed"]),-my) }
      land(b)
   }
}
