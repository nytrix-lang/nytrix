;; Wing-suit glide: dive to gain speed, pull up to trade it for height. The
;; glider keeps its own full orientation, so it can roll, bank and loop; the
;; mouse turns it about its own axes, W/S pitch the nose, Shift thrusts,
;; A/D roll, banking turns it, and the
;; wings level themselves when the roll keys are let go. Control authority
;; grows with airspeed. Metres, seconds; the body's yaw and pitch follow the
;; nose so the rest of the game sees where it points.
module core.math.physics.glider(takeoff,land,fly,roll_of,rocket,stunt,up_of,latch_keys)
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
   b["surface_jump_at"]= -9.0
   b["water_exit"]=surface ? 0.42 : 0.0
   b["swimming"]=false
   if surface { b["rocket"]=0.0 }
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
   "Fire a rocket: 1.1 s of hard push along the nose."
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
   b["glide_q"]=[]
   b["glide_roll"]=0.0
   b["barrel"]=0.0
   b["loop"]=0.0
   b["glide_mouse"]=[0.0,0.0]
   b["glide_pitch_rate"]=0.0
   b["water_exit"]=0.0
}

fn _publish(dict b) {
   def f=_forward(b["glide_q"])
   def f64 yaw=atan2(float(f[0]),-float(f[2]))/rad
   def f64 pitch=asin(low(1.0,high(-1.0,float(f[1]))))/rad
   ;; The view clamps its pitch at 85 degrees. Hand back the clamped value,
   ;; so the next frame's mouse motion is measured from what the view holds.
   def f64 held=low(85.0,high(-85.0,pitch))
   b["yaw"]=yaw b["pitch"]=held
   b["glide_seen"]=[yaw,held]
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
   g=_qmul(g,_axis(0.0,1.0,0.0,-use_y*rad*authority))
   g=_qmul(g,_axis(1.0,0.0,0.0,use_p*rad*authority))
   ;; W pushes the nose down, S pulls it up; the stick does the same in
   ;; proportion (move_y is negative forward). The rate eases in and out,
   ;; scales with airflow, and fades near the vertical so a held key dives
   ;; or climbs steeply without flipping over (a loop is Z with S).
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
   def f64 nose=asin(low(1.0,high(-1.0,float(_forward(g)[1]))))
   mut f64 room=1.0
   if pitch_in<0.0 { room=low(1.0,high(0.0,(nose+1.45)/0.5)) }
   if pitch_in>0.0 { room=low(1.0,high(0.0,(1.45-nose)/0.5)) }
   def f64 want=pitch_in*room*1.6*high(0.55,authority)
   def f64 rate=float(b.get("glide_pitch_rate",0.0))
   def f64 eased=rate+(want-rate)*(1.0-exp(-(want==0.0 ? 9.0 : 6.0)*dt))
   b["glide_pitch_rate"]=eased
   if eased>0.0005 || eased< -0.0005 { g=_qmul(g,_axis(1.0,0.0,0.0,eased*dt)) }
   ;; A/D roll; with neither held the wings level themselves.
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
   if barrel>0.0 || loop>0.0 {}
   elif roll_in!=0.0 { g=_qmul(g,_axis(0.0,0.0,-1.0,roll_in*2.6*authority*dt)) }
   else {
      ;; Level out from any bank; past a quarter turn the wings come round
      ;; at a steady rate instead of easing.
      def f64 step=abs(roll)<1.2 ? roll*(1.0-exp(-1.8*dt)) : (roll>0.0 ? 1.0 : -1.0)*2.2*dt
      g=_qmul(g,_axis(0.0,0.0,-1.0,-step))
   }
   ;; Banking: a lowered wing turns the glider toward it about world up.
   def f=_forward(g)
   def f64 level=sqrt(float(f[0])*float(f[0])+float(f[2])*float(f[2]))
   if barrel<=0.0 { g=_qmul(_axis(0.0,1.0,0.0,-sin(roll)*level*0.9*authority*dt),g) }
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
      def f64 climb=hv*sin(dive)*0.04*k
      vy+=climb*3.2 vx-=lx*climb/hl vz-=lz*climb/hl
   }
   if hl>0.0 {
      vx+=(lx/hl*hv-vx)*0.1*k
      vz+=(lz/hl*hv-vz)*0.1*k
   }
   def f64 keep=exp(k*-0.01005),keep_y=exp(k*-0.0202)
   vx*=keep vy*=keep_y vz*=keep
   ;; A rocket pulls the speed toward 30 m/s along the nose, as fast as it
   ;; can: half the difference every tick, plus a small kick.
   def f64 burn=float(b.get("rocket",0.0))
   if burn>0.0 {
      def f64 pull=1.0-exp(k*-0.693147)
      vx+=lx*0.1*k+(lx*1.5-vx)*pull
      vy+=ly*0.1*k+(ly*1.5-vy)*pull
      vz+=lz*0.1*k+(lz*1.5-vz)*pull
      b["rocket"]=high(0.0,burn-dt)
   }
   ;; Gentle thrust on Shift (sprint), along the nose; W/S steer the pitch.
   mut f64 thrust=input.get("key_shift",false) ? 5.5 : 0.0
   if thrust>0.0 && speed<26.0 {
      def f64 push=thrust*dt/TICK
      vx+=lx*push vy+=ly*push vz+=lz*push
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
