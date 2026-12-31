;; Metres, seconds, degrees. Position tracks the lower capsule centre.
;; Camera offsets never feed back into the player's swept displacement.
module core.math.physics.controller(crawl_stride,spawn,advance,view,head_eye,swim_frame,kick,rejoin,glide_up)
use core
use core.math (sin,cos,sqrt,abs,exp,atan2)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.math.physics.character as mover
use core.math.physics.glider as glider
use core.math.physics.tether as tether
use core.math.physics.parkour as parkour
use core.common as cmn

def f64 crawl_stride=0.64
def f64 rad=0.017453292519943295
mut bool _glide_trace=false
mut bool _glide_trace_read=false

;; Longest run on one wall, in seconds. A push-off spends all of it.
def f64 WALL_RUN=1.55

;; Longest scramble straight up a face, in seconds.
def f64 SCRAMBLE=0.42

;; Cap-centre distance while rolling: a 0.76 m tall capsule (radius 0.18),
;; so a roll passes under a bar 0.78 m up that a crouch (1.08 m) cannot.
def f64 ROLL_H=0.40

;; Seconds under water on one breath.
def f64 BREATH=24.0

fn spawn(f64 x,f64 y,f64 z,f64 yaw) dict {
   {"x":x,"y":y,"z":z,"vx":0.0,"vy":0.0,"vz":0.0,"yaw":yaw,"feet":yaw,
      "pitch":0.0,"reach":0.48,"ground":false,"held":false,"grace":0.0,"jump":0.0,"land":0.0,
      "clock":0.0,"air":0.0,"landing":1.0,"launched":false,"prone":0.0,"low":false,
      "crouch":0.0,"duck":false,"roll":0.0,"roll_wait":0.0,"wall":0.0,"wall_time":0.0,"bank":0.0,"slide":0.0,"mantle":0.0,"phase":0.0,"stride":0.0,"aim":0.0,"lean":0.0,"kick":0.0,"sway":0.0,"heave":0.0,"dash":0.0,"near":0.0,"twist":0.0,"steps":0,"air_jumps":0}
}

fn rejoin(dict b,dict previous,ptr q,ptr tree) {
   "Leave noclip where the camera is: in open air the body drops from there. Inside a wall it lands on the floor below, and otherwise goes back to where it was left."
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   ;; The whole capsule must be clear, with a hand's breadth to spare.
   if !cast.sphere(q,tree,x,y+0.18,z,0.0,1.42,0.0,0.24) && !cast.sphere(q,tree,x,y+1.60,z,0.0,-1.42,0.0,0.24) { return }
   if mover.stick(q,tree,x,y+1.42,z,0.18,0.0,65.0) {
      def f64 foot=cast.position(q,1)
      if !cast.sphere(q,tree,x,foot+0.001,z,0.0,1.42,0.0,0.18) {
         b["y"]=foot
         return
      }
   }
   ;; Blocked where the body lies: stand up in the nearest clear spot
   ;; around it before going back to where the fall began.
   for ring in [0.35,0.7,1.1] {
      for k in range(8) {
         def f64 t=float(k)*0.7853981633974483
         def f64 cx=x+ring*cos(t),cz=z+ring*sin(t)
         if cast.sphere(q,tree,x,y+0.5,z,cx-x,0.0,cz-z,0.16) { continue }
         if !mover.stick(q,tree,cx,y+1.42,cz,0.18,0.0,3.0) { continue }
         def f64 foot=cast.position(q,1)
         if cast.sphere(q,tree,cx,foot+0.001,cz,0.0,1.42,0.0,0.2) { continue }
         b["x"]=cx b["y"]=foot b["z"]=cz
         return
      }
   }
   for field in ["x","y","z","low","prone"] { b[field]=previous[field] }
}

mut int _crouch_mode=-1

fn _crouch_snap() bool {
   if _crouch_mode<0 { _crouch_mode=cmn.env_truthy("NY_CROUCH_SNAP") ? 1 : 0 }
   _crouch_mode==1
}

fn _approach(f64 x,f64 target,f64 rate,f64 dt) f64 {
   x+(target-x)*(rate*dt)/(1.0+rate*dt)
}

;; Critically damped spring toward `goal`, exact for any step: [place, speed].
fn _settle(f64 x,f64 v,f64 goal,f64 omega,f64 dt) list {
   def f64 off=x-goal,k=exp(-omega*dt),lin=v+omega*off
   [goal+(off+lin*dt)*k,(v-omega*lin*dt)*k]
}

fn _turn_delta(f64 delta) f64 {
   def f64 d=delta-360.0*float(int(delta/360.0))
   d>180.0 ? d-360.0 : (d< -180.0 ? d+360.0 : d)
}

fn kick(dict body,f64 strength=1.0) {
   body["kick"]=low(1.0,high(0.0,float(body["kick"])+strength))
}

fn _ledge(dict b,ptr q,ptr tree,f64 approach_x,f64 approach_z) bool {
   ;; Probe a vertical face and its walkable top. Check the entire up-and-over
   ;; path with the same capsule used for locomotion before committing.
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   if !cast.sphere(q,tree,x,y+0.12,z,approach_x*0.72,0.0,approach_z*0.72,0.04) || abs(cast.normal(q,1))>0.3 { return false }
   ;; Resolve the warp in the face frame. A glancing approach should slide.
   def f64 nx=cast.normal(q,0),nz=cast.normal(q,2),scale=sqrt(nx*nx+nz*nz)
   if scale<0.8 { return false }
   def f64 dx= -nx/scale,dz= -nz/scale
   def f64 alignment=dx*approach_x+dz*approach_z
   def bool swim=b.get("swimming",false)
   if alignment<(swim ? 0.45 : 0.58) { return false }
   ;; The probe centre stops one probe radius short of the wall.
   ;; Land halfway across a 30 cm coping, with the palms still on it.
   def f64 reach=0.72*cast.fraction(q)*alignment+(swim ? 0.19 : 0.29)
   def f64 u=dx*reach,v=dz*reach
   ;; Falling hands can take a lip above the head. From the ground the
   ;; climb stays below the shoulders.
   def bool falling=!b["ground"] && float(b["vy"])<0.0
   ;; A swimmer's lower cap is about 1.1 m below the surface. Measure
   ;; hand reach from the waterline even while rising with jump held.
   def f64 above=swim ? low(1.86,float(b["water_level"])-y+0.58) : (falling ? 1.72 : 1.3)
   if !cast.sphere(q,tree,x+u,y+above,z+v,0.0,0.02-above,0.0,0.04) || cast.normal(q,1)<0.85 { return false }
   def f64 rise=above+0.14-(above-0.02)*cast.fraction(q)
   if rise<0.32 || rise>above+0.04 { return false }
   ;; Both palms must find the same lip before taking over the root.
   def f64 palm=reach-(swim ? 0.06 : 0.18)
   for side in [-0.18,0.18] {
      def f64 px=x+dx*palm+dz*side,pz=z+dz*palm-dx*side
      if !cast.sphere(q,tree,px,y+rise,pz,0.0,-0.26,0.0,0.04) ||
      cast.normal(q,1)<0.80 || abs(0.26*cast.fraction(q)-0.14)>0.085 { return false }
   }
   def f64 lift=rise+0.045
   if cast.capsule(q,tree,x,y,z,0.0,lift,0.0,0.18,1.42) ||
   cast.capsule(q,tree,x,y+lift,z,u,0.0,v,0.18,1.42) ||
   !mover.stick(q,tree,x+u,y+lift,z+v,0.18,1.42,0.055) { return false }
   ;; Retain a speed vault's approach, but a falling catch must first
   ;; absorb the descent and establish both hand contacts on the lip.
   def f64 forward=high(0.0,float(b["vx"])*dx+float(b["vz"])*dz)
   def bool catch_air=!swim && !b["ground"] && float(b["vy"])<0.0
   def bool vault=!swim && !catch_air && rise<0.78 && forward>2.0
   b["vault"]=vault b["catching"]=catch_air
   b["hang"]=catch_air ? 0.14+0.12*high(0.0,low(1.0,(rise-1.1)*2.0)) : 0.0
   b["climb_time"]=vault ? 0.35 : 0.40+rise*0.17
   ;; Preserve upward momentum only on a continuous scramble. A falling
   ;; catch settles onto the palms first, with no inherited downward speed.
   def bool rising=!catch_air && !b["ground"] && float(b.get("scramble",0.0))>0.08
   b["entry_lift"]=rising ? high(0.0,low(4.7,float(b["vy"]))) : 0.0
   b["exit_speed"]=vault ? low(4.6,forward*0.84) : (rising ? 1.65 : 0.0)
   b["contact"]=0.0 b["wall_grace"]=0.0
   b["wall"]=0.0 b["lean"]=0.0
   b["hook"]=false
   b["ledge"]=[x,y,z,u,lift,v]
   b["mantle"]=0.00001
   b["ladder_exit"]=false
   true
}

;; The tallest riser walked up without breaking stride. The curb climb takes
;; over right above it: a gap between the two stopped the walker dead at
;; 0.22 m steps with 0.40 m treads, too tall for one and too shallow for
;; the other.
def f64 STEP_H=0.26

;; The tallest block taken in one long step, no jump needed.
def f64 CURB_H=0.68

fn _curb(dict b,ptr q,ptr tree,f64 ax,f64 az) bool {
   ;; A walked-into curb too tall for the step and too low for a mantle
   ;; (STEP_H to CURB_H) is stepped up with the legs. The face must be
   ;; at the shins within 0.3 m and the top must be a flat landing at least
   ;; 0.44 m deep, so a flight of stairs keeps its own smooth step-up. The
   ;; body y is the bottom sphere centre, 0.18 m above the soles.
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   if !cast.sphere(q,tree,x,y-0.06,z,ax*0.5,0.0,az*0.5,0.04) || abs(cast.normal(q,1))>0.3 { return false }
   def f64 nx=cast.normal(q,0),nz=cast.normal(q,2),scale=sqrt(nx*nx+nz*nz)
   if scale<0.8 { return false }
   def f64 dx= -nx/scale,dz= -nz/scale
   if dx*ax+dz*az<0.7 { return false }
   def f64 dist=0.5*cast.fraction(q)
   if dist>0.30 { return false }
   def f64 reach=dist+0.30
   if !cast.sphere(q,tree,x+dx*reach,y+0.80,z+dz*reach,0.0,-0.78,0.0,0.04) || cast.normal(q,1)<0.85 { return false }
   def f64 rise=0.94-0.78*cast.fraction(q)
   if rise<(b.get("voxel_ground",false) ? 0.52 : STEP_H) || rise>CURB_H { return false }
   if !cast.sphere(q,tree,x+dx*(reach+0.18),y+0.80,z+dz*(reach+0.18),0.0,-0.78,0.0,0.04) || cast.normal(q,1)<0.85 ||
   abs(0.94-0.78*cast.fraction(q)-rise)>0.06 { return false }
   def f64 lift=rise+0.03
   def f64 u=dx*reach,v=dz*reach
   if cast.capsule(q,tree,x,y,z,0.0,lift,0.0,0.18,1.42) ||
   cast.capsule(q,tree,x,y+lift,z,u,0.0,v,0.18,1.42) ||
   !mover.stick(q,tree,x+u,y+lift,z+v,0.18,1.42,0.06) { return false }
   ;; Checked with 3 cm of clearance, but end 1 cm over the top so the
   ;; body does not drop onto it afterwards.
   b["curb"]=[x,y,z,u,rise+0.01,v,rise,dist]
   ;; A run carries on over it: quicker up, and out at most of the pace.
   def f64 pace=high(0.0,float(b["vx"])*dx+float(b["vz"])*dz)
   b["step_time"]=(0.24+0.40*rise)/(1.0+0.13*low(7.0,pace))
   b["step_exit"]=low(5.5,high(2.0,0.86*pace))
   b["step_up"]=0.00001
   b["wall"]=0.0 b["lean"]=0.0 b["hook"]=false
   if _step_trace { print("[curb] up",rise,"at",x,z,"reach",reach) }
   true
}

fn _step_up(dict b,f64 dt) {
   ;; Lift first, then move in over the lip, keeping a walking pace so the
   ;; stride carries on. The rig places the feet (locomotion.traverse).
   def path=b["curb"]
   def f64 duration=float(b.get("step_time",0.35))
   def f64 t=low(1.0,float(b["step_up"])+dt/duration)
   def f64 lift=_ease01(t/0.55)
   def f64 across=_ease01((t-0.50)/0.50)
   def f64 ox=float(b["x"]),oz=float(b["z"])
   b["x"]=float(path[0])+across*float(path[3])
   b["z"]=float(path[2])+across*float(path[5])
   b["y"]=float(path[1])+lift*float(path[4])
   def f64 dx=float(path[3]),dz=float(path[5]),reach=high(0.01,sqrt(dx*dx+dz*dz))
   if t>=1.0 {
      def f64 out=float(b.get("step_exit",2.0))
      b["vx"]=dx/reach*out b["vz"]=dz/reach*out
   } elif dt>0.0 {
      b["vx"]=(float(b["x"])-ox)/dt b["vz"]=(float(b["z"])-oz)/dt
   }
   b["vy"]=0.0 b["jump"]=0.0 b["ground"]=true b["air"]=0.0 b["launched"]=false b["air_jumps"]=0 b["space_fresh"]=false
   b["step_up"]=t>=1.0 ? 0.0 : t
}

fn _ease01(f64 x) f64 {
   def f64 t=x<0.0 ? 0.0 : (x>1.0 ? 1.0 : x)
   t*t*(3.0-2.0*t)
}

;; Poles ride the ladder climb: each one joins the frame's ladder list as
;; [x, z, bottom, top, nx, nz, 1], its normal the side the body holds
;; (pole_nx, pole_nz), which A/D turn round the pole.
fn _with_poles(dict b,list ladders,list poles) list {
   if poles.len==0 { return ladders }
   mut list all=[]
   for l in ladders { all=all.append(l) }
   def f64 nx=float(b.get("pole_nx",1.0)),nz=float(b.get("pole_nz",0.0))
   for p in poles { all=all.append([float(p[0]),float(p[1]),float(p[2]),float(p[3]),nx,nz,1.0]) }
   all
}

fn _pole_grab(dict b,int i,list l,f64 wx,f64 wz) bool {
   ;; Walk into a pole or jump at it: the hands close on it from whichever
   ;; side the body is on.
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   def f64 dx=x-float(l[0]),dz=z-float(l[1])
   def f64 far=sqrt(dx*dx+dz*dz)
   def f64 bottom=float(l[2]),top=float(l[3])
   if far>0.62 || far<0.01 || y-0.18<bottom-0.3 || y+1.0>top { return false }
   ;; Off the floor any touch grabs: the mover can call the box edge of a
   ;; thin post ground, so "airborne" is not a safe test there.
   def bool air=!b.get("ground",false) || y-0.18>bottom+0.3
   def f64 into= -(wx*dx+wz*dz)/far
   if !(into>0.5 || air) { return false }
   def f64 nx=dx/far,nz=dz/far
   b["pole_nx"]=nx b["pole_nz"]=nz
   b["ladder_list"]=_with_poles(b,_bare(b["ladder_list"]),b.get("pole_src",[]))
   b["on_ladder"]=true b["ladder_index"]=i b["ladder_phase"]=0.0
   b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0 b["air_jumps"]=0
   true
}

fn _bare(list all) list {
   mut list out=[]
   for l in all { if l.len<7 { out=out.append(l) } }
   out
}

fn _ladder_grab(dict b,f64 wx,f64 wz) {
   ;; Walk into a ladder (wish toward its face) to take it.
   def list all=b.get("ladder_list",[])
   if all.len==0 || b.get("hook",false) || b.get("gliding",false) || b.get("swimming",false) || float(b.get("ladder_wait",0.0))>0.0 { return }
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   mut int i=0
   while i<all.len {
      def l=all[i]
      if l.len>6 {
         if _pole_grab(b,i,l,wx,wz) { return }
         i+=1
         continue
      }
      def f64 nx=float(l[4]),nz=float(l[5])
      def f64 sx=float(l[0])+nx*0.36,sz=float(l[1])+nz*0.36
      def f64 dx=x-sx,dz=z-sz
      def f64 into= -(wx*nx+wz*nz)
      def f64 bottom=float(l[2]),top=float(l[3])
      if dx*dx+dz*dz<0.16 && into>0.5 && y-0.18>bottom-0.3 && y-0.18<top-0.6 {
         b["on_ladder"]=true b["ladder_index"]=i b["ladder_phase"]=0.0
         b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0 b["air_jumps"]=0
         return
      }
      ;; From the top: standing on the deck behind the ladder and walking
      ;; toward the drop swings the body round onto its face, feet 0.9 m
      ;; down, ready to climb down (a hatch, the lookout).
      def f64 ex=x-(float(l[0])-nx*0.25),ez=z-(float(l[1])-nz*0.25)
      if ex*ex+ez*ez<0.30 && -into>0.5 && abs(y-0.18-top)<0.35 && b.get("ground",false) {
         b["on_ladder"]=true b["ladder_index"]=i b["ladder_phase"]=0.0
         b["x"]=sx b["z"]=sz b["y"]=top-0.9+0.18
         b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0 b["air_jumps"]=0
         ;; The W that walked here does not climb straight back out.
         b["ladder_fresh"]=true
         return
      }
      ;; Falling past the face catches the rungs.
      if dx*dx+dz*dz<0.16 && float(b.get("vy",0.0))< -1.0 && !b.get("ground",false) && y-0.18>bottom+0.4 && y-0.18<top-0.6 {
         b["on_ladder"]=true b["ladder_index"]=i b["ladder_phase"]=0.0
         b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0 b["air_jumps"]=0
         return
      }
      i+=1
   }
}

;; On a ladder: the body is held on the face, W/S (or the stick) climbs at
;; 1.6 m/s up and 2.2 down, the top hands over to a mantle onto the deck,
;; the floor lets go, and Space kicks off backward.
fn _ladder(dict b,f64 dt) {
   def list all=b.get("ladder_list",[])
   def int i=int(b.get("ladder_index",-1))
   if i<0 || i>=all.len { b["on_ladder"]=false return }
   def l=all[i]
   def bool pole=l.len>6
   mut f64 nx=float(l[4]),nz=float(l[5])
   def f64 bottom=float(l[2]),top=float(l[3])
   if pole {
      ;; A/D carry the body round the pole, 110 degrees a second; D goes
      ;; to the climber's right.
      def f64 o=float(b.get("orbit_in",0.0))
      if o>0.2 || o< -0.2 {
         def f64 a=o*110.0*rad*dt
         def f64 c=cos(a),sn=sin(a)
         def f64 mx=nx*c+nz*sn,mz=nz*c-nx*sn
         nx=mx nz=mz
         b["pole_nx"]=nx b["pole_nz"]=nz
         b["ladder_list"]=_with_poles(b,_bare(all),b.get("pole_src",[]))
         b["ladder_phase"]=float(b.get("ladder_phase",0.0))+abs(a)*0.36
      }
   }
   mut f64 climb=float(b.get("climb_in",0.0))
   b["stride"]=_approach(b["stride"],0.0,14.0,dt)
   b["aim"]=_approach(b["aim"],0.0,16.0,dt)
   b["feet"]=atan2(-nx,nz)/rad
   def f64 sx=float(l[0])+nx*0.36,sz=float(l[1])+nz*0.36
   ;; Slide onto the rung line over about a tenth of a second: set at
   ;; once, the grab jumped the whole body sideways in one frame (pose
   ;; matrix 19-ladder: every bone POP at the grab).
   b["x"]=_approach(float(b["x"]),sx,18.0,dt) b["z"]=_approach(float(b["z"]),sz,18.0,dt)
   b["vx"]=0.0 b["vz"]=0.0 b["ground"]=false b["launched"]=false b["jump"]=0.0 b["grace"]=0.0 b["air_jumps"]=0
   if b.get("space_fresh",false) {
      b["on_ladder"]=false b["ladder_wait"]=0.4 b["space_fresh"]=false b["jump"]=0.0 b["air_jumps"]=0
      b["vx"]=nx*3.0 b["vz"]=nz*3.0 b["vy"]=3.5 b["launched"]=true
      ;; Off a pole the kick is a jump to the next one, facing away.
      ;; It goes where the player looks when that points away from the
      ;; pole, else straight out from it.
      if pole {
         def f64 a=float(b["yaw"])*rad
         mut f64 kx=sin(a),kz= -cos(a)
         if kx*nx+kz*nz<0.3 { kx=nx kz=nz }
         b["vx"]=kx*4.2 b["vz"]=kz*4.2 b["vy"]=4.4 b["feet"]=atan2(kx,-kz)/rad
      }
      return
   }
   mut f64 rate=0.0
   if b.get("ladder_fresh",false) {
      if climb>0.2 { climb=0.0 } else { b["ladder_fresh"]=false }
   }
   if climb>0.2 { rate=1.6*climb }
   if climb< -0.2 { rate=2.2*climb }
   def f64 was=float(b["y"])
   mut f64 y=was+rate*dt
   b["vy"]=rate
   if y-0.18<=bottom+0.001 && rate<=0.0 {
      ;; Back on the floor: step off.
      b["y"]=bottom+0.18 b["on_ladder"]=false b["ladder_wait"]=0.5 b["ground"]=true b["vy"]=0.0
      return
   }
   if pole && y>top-1.95 && y>was {
      ;; The hands stop at the top of a pole.
      y=high(was,top-1.95) b["vy"]=0.0
   }
   if !pole && y-0.18>=top-0.15 && rate>0.0 {
      ;; Over the top: the mantle path carries the body onto the deck, as a
      ;; step off the rungs with the hands on the rail tops (`ladder_exit`),
      ;; not a pull-up from a lip that is at the knees by now.
      b["on_ladder"]=false b["ladder_wait"]=0.5 b["ladder_exit"]=true
      b["ledge"]=[sx,y,sz,-nx*0.75,top+0.19-y,-nz*0.75]
      b["hang"]=0.0 b["catching"]=false b["vault"]=false b["climb_time"]=0.5 b["entry_lift"]=1.6 b["exit_speed"]=0.0
      b["mantle"]=0.001
      b["y"]=y
      return
   }
   b["y"]=y
   b["ladder_phase"]=float(b.get("ladder_phase",0.0))+y-was
}

fn _climb(dict b,f64 dt) {
   if float(b.get("swim",0.0))>0.0 { b["swim"]=_approach(b["swim"],0.0,12.0,dt) }
   b["aim"]=_approach(b["aim"],0.0,16.0,dt)
   b["stride"]=_approach(b["stride"],0.0,14.0,dt)
   b["bank"]=_approach(b["bank"],0.0,12.0,dt)
   ;; A mantle takes over from the wall scramble. A leftover grace
   ;; substep would start the scramble again on clearing the lip.
   b["scramble_hold"]=0.0
   b["scramble"]=_approach(float(b.get("scramble",0.0)),0.0,20.0,dt)
   def path=b["ledge"]
   ;; Square the hips to the wall. A diagonal approach otherwise puts one
   ;; hand past the lip.
   def f64 face=atan2(float(path[3]),-float(path[5]))/rad
   b["feet"]=float(b["feet"])+_turn_delta(face-float(b["feet"]))*(14.0*dt)/(1.0+14.0*dt)
   def f64 hold=float(b.get("hang",0.0))
   def f64 progress=float(b["mantle"])
   def bool hanging=hold>0.0 && progress>=0.16
   if hanging { b["hang"]=high(0.0,hold-dt) }
   def f64 duration=float(b.get("climb_time",0.55))
   def f64 t=hanging ? progress : low(hold>0.0 ? 0.16 : 1.0,progress+dt/duration)
   def f64 split=b.get("vault",false) ? 0.44 : 0.55
   def f64 u=low(1.0,t/split),v=high(0.0,(t-split)/(1.0-split))
   ;; Hermite endpoint slopes match the incoming lift and outgoing run.
   ;; Keep the two swept clearance legs separate and monotonic.
   def f64 dx=float(path[3]),dz=float(path[5]),reach=high(0.01,sqrt(dx*dx+dz*dz))
   def f64 end=low(2.0,float(b.get("exit_speed",0.0))*duration*(1.0-split)/reach)
   def f64 across=v*v*(3.0-2.0*v-end*(1.0-v))
   def f64 start=low(2.0,float(b.get("entry_lift",0.0))*duration*split/float(path[4]))
   mut f64 lift=u*u*(3.0-2.0*u)+start*u*(1.0-u)*(1.0-u)
   if float(b.get("hang",0.0))>0.0 || b.get("catching",false) {
      ;; Ease to a full stop at the catch, then pull from rest.
      def f64 k=t<=0.16 ? t/0.16 : low(1.0,(t-0.16)/(split-0.16))
      lift=(t<=0.16 ? 0.0 : 0.09)+(t<=0.16 ? 0.09 : 0.91)*k*k*(3.0-2.0*k)
   }
   b["x"]=float(path[0])+across*float(path[3])
   b["z"]=float(path[2])+across*float(path[5])
   b["y"]=float(path[1])+lift*float(path[4])
   b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0
   b["jump"]=0.0 b["grace"]=0.0 b["ground"]=false b["launched"]=false b["air_jumps"]=0 b["space_fresh"]=false
   if t>=1.0 {
      def f64 gain=end/(duration*(1.0-split))
      b["vx"]=dx*gain b["vz"]=dz*gain b["vault"]=false
   }
   b["mantle"]=t>=1.0 ? 0.0 : t
   if t>=1.0 { b["ladder_exit"]=false }
}

fn _wall(dict b,ptr q,ptr tree,f64 ux,f64 uz) f64 {
   ;; Look beside and diagonally ahead of the travel, so a run starts from an
   ;; angled jump and keeps to a curved or faceted wall. Both hip and
   ;; shoulder must find the same near-vertical face.
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   for ahead in [0.0,0.8] {
      for side in [-1.0,1.0] {
         def f64 scale=0.48/sqrt(1.0+float(ahead)*float(ahead))
         def f64 dx=(ux*float(ahead)-uz*float(side))*scale,dz=(uz*float(ahead)+ux*float(side))*scale
         if !cast.sphere(q,tree,x,y+0.22,z,dx,0.0,dz,0.05) || abs(cast.normal(q,1))>0.13 { continue }
         def f64 nx=cast.normal(q,0),nz=cast.normal(q,2)
         ;; Head on is a scramble, not a run.
         if ux*nx+uz*nz< -0.82 || ux*nx+uz*nz>0.45 { continue }
         if cast.sphere(q,tree,x,y+0.93,z,dx,0.0,dz,0.05) && abs(cast.normal(q,1))<0.13 &&
         cast.normal(q,0)*nx+cast.normal(q,2)*nz>0.9 {
            ;; Project the shoulder cast onto the plane. Keep a contact
            ;; distance for the palms instead of assuming a flush capsule.
            b["wall_gap"]=low(0.52,high(0.18,0.05-cast.fraction(q)*(dx*nx+dz*nz)))
            b["wall_x"]=nx b["wall_z"]=nz
            return float(side)
         }
      }
   }
   0.0
}

;; Wall bounce: a face square enough to the look at chest and head height
;; (a ledge below the head is left to the mantle). Stores its normal.
fn _bounce_face(dict b,ptr q,ptr tree,f64 fx,f64 fz) bool {
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   mut f64 nx=0.0,nz=0.0
   for h in [0.95,1.5] {
      if !cast.sphere(q,tree,x,y+float(h),z,fx*0.9,0.0,fz*0.9,0.08) || abs(cast.normal(q,1))>0.35 { return false }
      nx=cast.normal(q,0) nz=cast.normal(q,2)
      if fx*nx+fz*nz> -0.5 { return false }
   }
   def f64 len=sqrt(nx*nx+nz*nz)
   if len<0.0001 { return false }
   b["bounce_x"]=nx/len b["bounce_z"]=nz/len
   true
}

;; Two or three steps straight up a face the player runs into, long enough to
;; bring a high ledge within reach of the hands.
fn _wall_close(dict b,ptr q,ptr tree,f64 dx,f64 dz,f64 reach,f64 facing) bool {
   ;; A near-vertical face within `reach` along (dx,dz) at hip or chest
   ;; height, met at least as square as `facing` (cosine against travel).
   def f64 len=sqrt(dx*dx+dz*dz)
   if len<0.0001 { return false }
   def f64 ux=dx/len,uz=dz/len,x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   for h in [0.25,0.95] {
      if cast.sphere(q,tree,x,y+float(h),z,ux*reach,0.0,uz*reach,0.08) && abs(cast.normal(q,1))<0.35 &&
      ux*cast.normal(q,0)+uz*cast.normal(q,2)< -facing { return true }
   }
   false
}

;; Wings stay shut next to a wall: Space there means a wall run, a wall
;; jump or a ledge, not a takeoff.
fn _wings_blocked(dict b,ptr q,ptr tree) bool {
   ;; Yaw is in degrees, as everywhere else in the controller.
   def f64 a=float(b["yaw"])*0.01745329252,fx=sin(a),fz=-cos(a)
   def f64 vx=float(b["vx"]),vz=float(b["vz"])
   _wall_close(b,q,tree,fx,fz,1.1,0.35) || _wall_close(b,q,tree,vx,vz,1.1,0.35) ||
   _wall_close(b,q,tree,-fz,fx,0.75,0.6) || _wall_close(b,q,tree,fz,-fx,0.75,0.6)
}

;; Hanging ropes, [x, top, z, bottom] each. In the air with Space held, a
;; body that reaches a rope takes it: the grapple line physics then swing it
;; under the top at a fixed length. Letting go of Space throws it off along
;; the view. True while a rope is held (the grapple is not sampled then).
;; On a rope E climbs hand over hand (1.2 m/s) and Q slides down (2.6 m/s)
;; by changing the line length; the hands stay 0.25 m under the top and
;; above the tail. rope_climb is the signed rate for the arms and
;; rope_phase the distance climbed, which times each hand-over-hand pull.
fn _rope_climb(dict b,list r,f64 climb,f64 dt) {
   def f64 rate=climb>0.0 ? -1.2 : (climb<0.0 ? 2.6 : 0.0)
   def f64 shortest=1.26,longest=high(shortest,float(r[1])-float(r[3])+0.9)
   def f64 was=float(b.get("hang",2.0))
   def f64 now=low(longest,high(shortest,was+rate*dt))
   b["hang"]=now b["rope"]=low(float(b.get("rope",now)),now)
   if climb<0.0 { b["rope"]=now }
   b["rope_climb"]=(now-was)/high(dt,1e-6)
   b["rope_phase"]=float(b.get("rope_phase",0.0))+abs(now-was)
   if b.get("glide_trace",false) && climb!=0.0 { print("[rope] climb",climb,"hang",was,"->",now) }
}

;; How steeply the ground falls away along the horizontal motion: the
;; horizontal part of the ground normal dotted with the unit velocity
;; (0 when level, uphill or below about 5 degrees).
fn _downhill(dict b) f64 {
   def gn=b.get("ground_normal",[0.0,1.0,0.0])
   def f64 gx=float(gn[0]),gz=float(gn[2])
   if gx*gx+gz*gz<0.0076 { return 0.0 }
   def f64 vx=float(b["vx"]),vz=float(b["vz"])
   def f64 v=sqrt(vx*vx+vz*vz)
   if v<0.5 { return 0.0 }
   high(0.0,(gx*vx+gz*vz)/v)
}

;; On stairs each horizontal tread reports an up normal, even when the
;; flight as a whole descends. Sample the next tread along the current slide
;; instead of treating every riser as a flat patch that brakes the player.
fn _stair_descent(dict b,ptr q,ptr tree) f64 {
   def f64 vx=float(b["vx"]),vz=float(b["vz"]),speed=sqrt(vx*vx+vz*vz)
   if speed<2.0 { return 0.0 }
   def f64 dx=vx/speed,dz=vz/speed,x=float(b["x"])+dx*.68,z=float(b["z"])+dz*.68
   def f64 y=float(b["y"])
   if !cast.ray(q,tree,x,y+.40,z,0.0,-1.18,0.0) || cast.normal(q,1)<.72 { return 0.0 }
   ;; b.y is the capsule's foot-cap centre (18 cm above the surface).
   ;; Subtract that offset or an ordinary flat floor looks downhill.
   def f64 drop=y-.18-cast.position(q,1)
   if drop<.07 || drop>.43 { return 0.0 }
   low(.55,drop/.68)
}

fn _ropes(dict b,list ropes,bool space,f64 climb,f64 dt) bool {
   b["rope_wait"]=high(0.0,float(b.get("rope_wait",0.0))-dt)
   if b.get("on_rope",false) {
      if space && !b["ground"] && !b.get("swimming",false) {
         def int i=int(b.get("rope_index",-1))
         if i>=0 && i<ropes.len { _rope_climb(b,ropes[i],climb,dt) }
         return true
      }
      b["on_rope"]=false b["hook"]=false b["rope_wait"]=0.45 b["rope_climb"]=0.0 b["air_jumps"]=0
      if !b["ground"] {
         def f64 a=float(b["yaw"])*0.0174532925
         b["vx"]=float(b["vx"])+2.2*sin(a) b["vz"]=float(b["vz"])-2.2*cos(a)
         b["vy"]=float(b["vy"])+3.2
         b["launched"]=true
      }
      return false
   }
   if ropes.len==0 || !space || b["ground"] || b.get("hook",false) || b.get("gliding",false) ||
   b.get("swimming",false) || float(b["mantle"])>0.0 || float(b.get("rope_wait",0.0))>0.0 { return false }
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   for i in range(ropes.len) {
      def r=ropes[i]
      def f64 dx=float(r[0])-x,dz=float(r[2])-z
      ;; Hands at about y+1.9: they must meet the rope between its ends.
      if dx*dx+dz*dz<0.55*0.55 && y+1.9<float(r[1])-0.3 && y+1.9>float(r[3]) {
         b["anchor"]=[float(r[0]),float(r[1]),float(r[2])]
         def f64 ay=float(r[1])-y-0.94
         def f64 length=sqrt(dx*dx+ay*ay+dz*dz)
         b["rope"]=length b["hang"]=length
         b["hook"]=true b["hook_time"]=1.0 b["hook_item"]=0 b["hook_aim"]=[]
         b["on_rope"]=true b["rope_index"]=i b["air_jumps"]=0
         return true
      }
   }
   false
}

fn _scramble(dict b,ptr q,ptr tree,f64 wx,f64 wz) bool {
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   if !cast.sphere(q,tree,x,y+0.25,z,wx*0.40,0.0,wz*0.40,0.06) || abs(cast.normal(q,1))>0.2 { return false }
   def f64 nx=cast.normal(q,0),nz=cast.normal(q,2)
   if wx*nx+wz*nz> -0.74 { return false }
   if !cast.sphere(q,tree,x,y+1.0,z,wx*0.40,0.0,wz*0.40,0.06) { return false }
   if abs(cast.normal(q,1))>0.20 || nx*cast.normal(q,0)+nz*cast.normal(q,2)<0.90 { return false }
   b["wall_gap"]=low(0.46,high(0.18,0.06-0.40*cast.fraction(q)*(wx*nx+wz*nz)))
   b["wall_x"]=nx b["wall_z"]=nz
   true
}

;; Nothing to stand on one stride ahead: a free runner jumps from here.
fn _brink(dict b,ptr q,ptr tree,f64 wx,f64 wz) bool {
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   !cast.sphere(q,tree,x,y+0.3,z,wx*0.62,0.0,wz*0.62,0.10) &&
   !cast.sphere(q,tree,x+wx*0.62,y+0.3,z+wz*0.62,0.0,-1.15,0.0,0.10)
}

fn _support(dict b,ptr q,ptr tree,f64 dt) {
   ;; Look along the fall for a floor, so the legs can reach for it.
   mut f64 near=0.0
   if !b["ground"] && float(b["vy"])< -1.2 {
      def f64 drop=0.18+high(0.35,-0.19*float(b["vy"]))
      if cast.sphere(q,tree,b["x"],b["y"],b["z"],float(b["vx"])*0.12,-drop,float(b["vz"])*0.12,0.08) && cast.normal(q,1)>0.72 {
         near=low(1.0,1.25*(1.0-cast.fraction(q)))
      }
   }
   b["near"]=_approach(float(b.get("near",0.0)),near,20.0,dt)
   def f64 a=float(b["feet"])*rad
   if cast.sphere(q,tree,b["x"],float(b["y"])+0.12,b["z"],0.0,-0.46,0.0,0.08) {
      b["surface_id"]=cast.owner(q)
      b["ground_normal"]=[cast.normal(q,0),cast.normal(q,1),cast.normal(q,2)]
   } else { b["surface_id"]= -1 b["ground_normal"]=[0.0,1.0,0.0] }
   def f64 offset=b.get("eye_pose",b.get("first_person",false)) ? -0.22 : 0.0
   ;; A Quarry tread spans half a metre. Probe from above its top face
   ;; through the tread below, keeping the ankle within the leg's reach.
   def bool blocks=b.get("voxel_ground",false)
   def f64 span=blocks ? 0.57 : 0.23
   def f64 ankle_limit=blocks ? 0.31 : 0.19
   for leg in ["left","right"] {
      def f64 side=leg=="left" ? -0.116 : 0.116
      ;; Last posed ankle, in world space. Discard stale contacts on
      ;; teleports or when the renderer hasn't sampled this actor lately.
      def probe=b.get(leg+"_probe",[])
      mut f64 x=float(b["x"])+side*cos(a)+offset*sin(a)
      mut f64 z=float(b["z"])+side*sin(a)-offset*cos(a)
      if probe.len==3 && abs(float(b["clock"])-float(probe[2]))<0.10 {
         def f64 dx=float(probe[0])-x,dz=float(probe[1])-z
         if dx*dx+dz*dz<0.49 { x=float(probe[0]) z=float(probe[1]) }
      }
      mut f64 h=0.0,slope=0.0,crossfall=0.0
      if b["ground"] && !b["low"] && cast.sphere(q,tree,x,float(b["y"])+span-0.135,z,0.0,-2.0*span,0.0,0.045) &&
      cast.normal(q,1)>0.72 {
         h=low(ankle_limit,high(-ankle_limit,span*(1.0-2.0*cast.fraction(q))))
         def f64 forward=cast.normal(q,0)*sin(a)-cast.normal(q,2)*cos(a)
         def f64 side_normal=cast.normal(q,0)*cos(a)+cast.normal(q,2)*sin(a)
         slope=low(0.49,high(-0.49,atan2(forward,cast.normal(q,1))))
         crossfall=low(0.31,high(-0.31,atan2(side_normal,cast.normal(q,1))))
      }
      ;; Two real poles (12 Hz, damping ratio 2). The exact response
      ;; carries sole velocity across treads even at irregular frame rates.
      def str channel=leg+"_floor_velocity"
      def f64 error=float(b.get(leg,0.0))-h
      def f64 slow=20.203,fast=281.39
      def f64 initial=(float(b.get(channel,0.0))+fast*error)/(fast-slow)
      def f64 a0=initial*exp(-slow*dt),a1=(error-initial)*exp(-fast*dt)
      b[leg]=h+a0+a1
      b[channel]= -slow*a0-fast*a1
      ;; Unfiltered heights for the rig: under the ankle (a foot touches down
      ;; on its own tread) and 10 cm ahead of it (a swinging toe crosses a
      ;; riser before the ankle). Without them a foot planted 0.3 m over its
      ;; step, or cut into the next riser.
      b[leg+"_raw"]=h
      mut f64 ahead=h
      def f64 pace=float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"])
      ;; The probe uses last frame's ankle: reach past a swinging foot's
      ;; travel in one frame too (about 1.5 times the body's speed).
      def f64 lead=0.10+1.5*sqrt(pace)*low(dt,0.05)
      if b["ground"] && !b["low"] && pace>0.25 &&
      cast.sphere(q,tree,x+lead*sin(a),float(b["y"])+span-0.135,z-lead*cos(a),0.0,-2.0*span,0.0,0.045) && cast.normal(q,1)>0.72 {
         ahead=low(ankle_limit,high(-ankle_limit,span*(1.0-2.0*cast.fraction(q))))
      }
      b[leg+"_ahead"]=ahead
      b[leg+"_bank"]=_approach(float(b.get(leg+"_bank",0.0)),crossfall,22.0,dt)
      b[leg+"_tilt"]=_approach(float(b.get(leg+"_tilt",0.0)),slope,22.0,dt)
   }
}

fn bound_depth(dict b) f64 {
   def f64 depth=high(0.0,float(b["water_level"])-float(b["y"])+0.18)
   b["water_depth"]=depth
   b["swimming"]=depth>=(b.get("swimming",false) ? 1.04 : 1.14)
   low(1.0,depth/1.20)
}

fn glide_up(dict b) list { glider.up_of(b) }

fn wall_live(dict b) bool { float(b.get("wall",0.0))!=0.0 }

;; Ziplines: jump at a cable with empty hands and the hands take it on
;; their own (Space held or not) when they pass within ZIP_REACH of it, or
;; up to ZIP_PULL under it while still rising: the hands reach the handle
;; first and the body is pulled in under it over ZIP_SETTLE seconds, so the
;; camera never snaps. Riding, gravity along the cable pulls against the
;; trolley's rolling drag and air drag, with a push-off at the grab; W leans
;; into the ride, S brakes. A fresh Space press jumps off with the ride's
;; speed, Ctrl drops; the end of the cable brakes and lets go with a hop.
def f64 ZIP_REACH=0.80
def f64 ZIP_PULL=1.05
def f64 ZIP_SETTLE=0.22
def f64 ZIP_MAX=16.0
def f64 ZIP_EXIT=4.5
def f64 ZIP_BRAKE=6.5

;; Gravity along the cable is scaled up a little for the game: a real
;; 10 degree line is a slow ride over the 25 m the lab has room for.
def f64 ZIP_PULL_G=1.4

;; Cable to feet while riding: the arms hang nearly straight to the bar.
def f64 ZIP_HANG=2.02

fn _zip_grab(dict b) {
   def list all=b.get("zip_list",[])
   if all.len==0 || b["ground"] || b.get("armed",false) || b.get("hook",false) || b.get("gliding",false) ||
   b.get("swimming",false) || float(b["mantle"])>0.0 || float(b.get("zip_wait",0.0))>0.0 { return }
   ;; Only a jump or a real fall reaches for it: a frame off the floor (a
   ;; step, a spawn) under a low cable must not hang the player on it.
   if !b.get("zip_hold",false) && float(b["vy"])<0.5 && float(b.get("air",0.0))<0.15 { return }
   def f64 hx=float(b["x"]),hy=float(b["y"])+1.9,hz=float(b["z"])
   def bool rising=float(b["vy"])> -1.0
   mut int best= -1
   mut f64 best_d=1.0e9,best_t=0.0
   for i in range(all.len) {
      def c=all[i]
      def f64 dx=float(c[3])-float(c[0]),dy=float(c[4])-float(c[1]),dz=float(c[5])-float(c[2])
      def f64 len2=dx*dx+dy*dy+dz*dz
      if len2<0.01 { continue }
      def f64 t=((hx-float(c[0]))*dx+(hy-float(c[1]))*dy+(hz-float(c[2]))*dz)/len2
      if t<0.0 || t>0.92 { continue }
      def f64 px=float(c[0])+dx*t-hx,py=float(c[1])+dy*t-hy,pz=float(c[2])+dz*t-hz
      ;; Across the cable the reach is ZIP_REACH; above the hands it is
      ;; ZIP_PULL on the way up (a jump from under it), less when falling.
      def f64 up=rising ? ZIP_PULL : ZIP_REACH*0.75
      def f64 side2=px*px+pz*pz
      if side2>ZIP_REACH*ZIP_REACH || py>up || py< -0.45 { continue }
      def f64 d=side2+py*py
      if d<best_d { best=i best_d=d best_t=t }
   }
   if best<0 { return }
   def c=all[best]
   def f64 dx=float(c[3])-float(c[0]),dy=float(c[4])-float(c[1]),dz=float(c[5])-float(c[2])
   def f64 len=sqrt(dx*dx+dy*dy+dz*dz)
   b["on_zip"]=true b["zip_index"]=best b["zip_t"]=best_t b["air_jumps"]=0
   ;; Where the body is against where it will hang: eased away in `_zip`.
   b["zip_off"]=[float(b["x"])-(float(c[0])+dx*best_t),float(b["y"])-(float(c[1])+dy*best_t-ZIP_HANG),float(b["z"])-(float(c[2])+dz*best_t)]
   b["zip_time"]=0.0
   b["zip_swing"]=0.0 b["zip_swing_v"]=0.0
   ;; A held Space at the grab is the jump that took it: it has to come up
   ;; before a press can jump off again.
   b["zip_free"]=!b.get("zip_hold",false)
   ;; The run along the cable carries over, never under 3 m/s: the push-off
   ;; in `_zip` does the rest, so the start eases in instead of a jolt.
   b["zip_v"]=low(ZIP_MAX,high(3.0,(float(b["vx"])*dx+float(b["vy"])*dy+float(b["vz"])*dz)/len))
   if _step_trace { print("[zip] grab",best,"t",best_t,"v",b["zip_v"]) }
}

fn _zip_off(dict b,f64 hop,str why) {
   b["on_zip"]=false b["zip_wait"]=0.6 b["launched"]=true
   b["air_jumps"]=0 b["jump"]=0.0 b["space_fresh"]=false
   b["vy"]=float(b["vy"])+hop
   b["zip_off"]=[]
   if _step_trace { print("[zip] off t",b["zip_t"],"v",b["zip_v"],why) }
}

fn _zip(dict b,f64 dt,f64 wx,f64 wz,bool duck) {
   def list all=b.get("zip_list",[])
   def int i=int(b.get("zip_index",-1))
   if i<0 || i>=all.len { b["on_zip"]=false return }
   def c=all[i]
   def f64 dx=float(c[3])-float(c[0]),dy=float(c[4])-float(c[1]),dz=float(c[5])-float(c[2])
   def f64 len=sqrt(dx*dx+dy*dy+dz*dz)
   def f64 ux=dx/len,uy=dy/len,uz=dz/len
   def f64 ride=float(b.get("zip_time",0.0))+dt
   b["zip_time"]=ride
   ;; Gravity along the cable (ZIP_PULL_G), a little trolley friction and
   ;; air drag: a 10 degree cable would run on to about 22 m/s, held at
   ;; ZIP_MAX. The push-off adds 7.5 m/s^2 that fades over the first 0.7 s;
   ;; leaning in (W) adds a little, S brakes.
   def f64 v0=float(b.get("zip_v",0.0))
   def f64 hx=ux/high(0.001,sqrt(ux*ux+uz*uz)),hz=uz/high(0.001,sqrt(ux*ux+uz*uz))
   def f64 lean=low(1.0,high(-1.0,wx*hx+wz*hz))
   def f64 push=7.5*high(0.0,1.0-ride/0.7)
   mut f64 acc= -9.81*ZIP_PULL_G*uy-0.06-0.005*v0*v0+push+(lean>0.0 ? 1.4*lean : 4.0*lean)
   mut f64 v=low(ZIP_MAX,high(0.0,v0+acc*dt))
   ;; The brake: over the last ZIP_BRAKE metres, exactly the deceleration
   ;; that brings the rider to ZIP_EXIT where the hands let go, 0.9 m short
   ;; of the post.
   def f64 left=(1.0-float(b.get("zip_t",0.0)))*len
   if left<ZIP_BRAKE && v>ZIP_EXIT { v=high(ZIP_EXIT,v-(v*v-ZIP_EXIT*ZIP_EXIT)/(2.0*high(left-0.9,0.2))*dt) }
   acc=(v-v0)/high(dt,0.0001)
   def f64 t=low(1.0,float(b.get("zip_t",0.0))+v*dt/len)
   ;; The body eases in under the handle from where the hands took it.
   mut f64 ox=0.0,oy=0.0,oz=0.0
   def list off=b.get("zip_off",[])
   if off.len==3 {
      def f64 k=high(0.0,1.0-ride/ZIP_SETTLE),e=k*k*(3.0-2.0*k)
      ox=float(off[0])*e oy=float(off[1])*e oz=float(off[2])*e
      if k<=0.0 { b["zip_off"]=[] }
   }
   def f64 was_x=float(b["x"]),was_y=float(b["y"]),was_z=float(b["z"])
   b["x"]=float(c[0])+dx*t+ox b["y"]=float(c[1])+dy*t-ZIP_HANG+oy b["z"]=float(c[2])+dz*t+oz
   ;; Velocity is the real motion, so a let-go mid-settle carries it too.
   b["vx"]=(float(b["x"])-was_x)/high(dt,0.0001) b["vy"]=(float(b["y"])-was_y)/high(dt,0.0001) b["vz"]=(float(b["z"])-was_z)/high(dt,0.0001)
   if off.len!=3 { b["vx"]=ux*v b["vy"]=uy*v b["vz"]=uz*v }
   b["zip_v"]=v b["zip_t"]=t
   ;; The body hangs 1.2 m under the hands as a pendulum: speeding up
   ;; swings the legs back, braking forward (radians, + is forward).
   def f64 sw=float(b.get("zip_swing",0.0)),sv=float(b.get("zip_swing_v",0.0))
   def f64 sa= -8.2*sin(sw)-acc*cos(sw)/1.2-3.2*sv
   b["zip_swing_v"]=sv+sa*dt
   b["zip_swing"]=low(0.9,high(-0.9,sw+(sv+sa*dt)*dt))
   b["feet"]=float(b["feet"])+_turn_delta(atan2(ux,-uz)/rad-float(b["feet"]))*(16.0*dt)/(1.0+16.0*dt)
   b["ground"]=false b["launched"]=false b["jump"]=0.0 b["grace"]=0.0 b["air_jumps"]=0
   b["stride"]=_approach(b["stride"],0.0,14.0,dt)
   b["aim"]=_approach(b["aim"],0.0,16.0,dt)
   if !b.get("zip_hold",false) { b["zip_free"]=true }
   def bool end=(1.0-t)*len<0.9
   if b.get("zip_free",false) && b.get("zip_hold",false) && ride>0.15 {
      ;; Jump off: the ride's speed and a real jump on top of it.
      _zip_off(b,4.2,"jump")
   } elif duck && ride>0.3 { _zip_off(b,0.0,"drop") }
   elif end { _zip_off(b,1.0,"end") }
   elif v<0.05 && t>0.5 { _zip_off(b,0.0,"stall") }
}

fn _step(dict b,ptr q,ptr tree,f64 dt,f64 wx,f64 wz,bool sprint,bool aim,f64 lean,bool crawl,bool duck) {
   b["clock"]=float(b["clock"])+dt
   if float(b["mantle"])>0.0 { b["pivot"]=false _climb(b,dt) return }
   if float(b.get("step_up",0.0))>0.0 { b["pivot"]=false _step_up(b,dt) return }
   if (b.get("on_bar",false) || b.get("has_bars",false)) && parkour.bar(b,b["bars"],q,tree,dt,wz,duck) { b["air_jumps"]=0 b["space_fresh"]=false return }
   if !b.get("on_ladder",false) { _ladder_grab(b,wx,wz) }
   if b.get("on_ladder",false) { b["pivot"]=false _ladder(b,dt) return }
   if !b.get("on_zip",false) { _zip_grab(b) }
   if b.get("on_zip",false) { b["pivot"]=false _zip(b,dt,wx,wz,duck) return }
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   def bool floor=b["ground"] || (b["vy"]==0.0 && mover.stick(q,tree,x,y,z,0.18,0.18,0.004))
   ;; Sweep the upper cap before standing. The foot anchor stays fixed.
   def f64 speed2=float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"])
   b["roll_wait"]=high(0.0,float(b["roll_wait"])-dt)
   ;; Keep a short tap through jump takeoff, including Space + Z on one frame.
   def bool free_turn=float(b.get("flip",0.0))==0.0 && float(b["roll"])==0.0
   def f64 queued=b.get("roll_press",false) && free_turn ? 0.16 : high(0.0,float(b.get("roll_queue",0.0))-dt)
   b["roll_queue"]=queued
   if queued>0.0 && floor && float(b["jump"])<=0.0 && !crawl && !b["low"] && float(b["roll_wait"])<=0.0 {
      b["roll_queue"]=0.0
      b["roll"]=0.0001 b["roll_wait"]=0.94
      def bool directed=wx*wx+wz*wz>0.5
      b["roll_x"]=directed ? wx : sin(float(b["yaw"])*rad)
      b["roll_z"]=directed ? wz : -cos(float(b["yaw"])*rad)
   }
   if queued>0.0 && !floor && free_turn && float(b["mantle"])==0.0 &&
   !b.get("swimming",false) && float(b.get("air",0.0))>0.035 {
      b["roll_queue"]=0.0
      b["flip"]=0.0001
      def f64 kind=float(b.get("flip_want",0.0))
      b["flip_kind"]=kind
      ;; The impulse, pelvis and landing all use the same world direction.
      def f64 a=float(b["yaw"])*rad+(kind==1.0 ? 180.0 : (kind==2.0 ? -90.0 : (kind==3.0 ? 90.0 : 0.0)))*rad
      def f64 dx=sin(a),dz= -cos(a),boost=kind==0.0 ? 0.0 : (kind==1.0 ? 1.4 : 1.8)
      b["flip_x"]=dx b["flip_z"]=dz
      b["vy"]=float(b["vy"])+2.2
      b["vx"]=float(b["vx"])+boost*dx b["vz"]=float(b["vz"])+boost*dz
   }
   if float(b.get("flip",0.0))>0.0 {
      def f64 t=float(b["flip"])+dt/0.52
      b["flip"]=t>=1.0 || floor ? 0.0 : t
      ;; Enter the ground turn at the matching angle. Late touches open
      ;; straight into the landing instead of triggering a second roll.
      if floor && t<0.72 {
         b["roll"]=t*0.86 b["roll_wait"]=0.94
         b["roll_x"]=b["flip_x"] b["roll_z"]=b["flip_z"]
      }
   }
   b["roll_press"]=false
   if float(b["roll"])>0.0 {
      def f64 t=float(b["roll"])+dt/0.64
      b["roll"]=t>=1.0 ? 0.0 : t
   }
   def bool rolling=float(b["roll"])>0.0
   ;; A roll tucks the capsule to ROLL_H. Ending one under something lower
   ;; than a crouch (no room to grow back to 0.72) lies down instead of
   ;; standing up into it. A thin probe up the axis: a capsule only
   ;; brushing an edge stays tucked and backs out instead.
   def f64 tucked=float(b.get("height",1.42))
   def bool cramped=!rolling && floor && !b["low"] && tucked<0.6 &&
   cast.sphere(q,tree,x,y+tucked,z,0.0,0.87-tucked,0.0,0.05)
   def bool prone=(crawl && floor && !rolling) || cramped || (b["low"] && cast.sphere(q,tree,x,y+0.18,z,0.0,0.54,0.0,0.18))
   def bool short=!prone && ((duck && !b.get("swimming",false)) || rolling || ((b["duck"] || b["low"]) && cast.sphere(q,tree,x,y+0.72,z,0.0,0.7,0.0,0.18)))
   ;; Enter a slide from running speed, even just after releasing Shift.
   def bool start_slide=floor && !rolling && !aim && speed2>17.0 &&
   b["ctrl"] && !b["duck"] && !b["low"] && !prone && !b.get("swimming",false)
   def bool continue_slide=floor && !rolling && !aim && b["ctrl"] && !prone && !b.get("swimming",false) && speed2>3.0
   def f64 stairs=continue_slide && float(b["slide"])>0.0 ? _stair_descent(b,q,tree) : 0.0
   if start_slide {
      ;; Dropping into a slide at speed gives a short shove along the run.
      def f64 kick=(1.0+0.6*float(b.get("flow",0.0)))/sqrt(speed2)
      b["vx"]=float(b["vx"])*(1.0+kick) b["vz"]=float(b["vz"])*(1.0+kick)
   }
   b["slide"]=start_slide ? 0.55 : (continue_slide ? high(0.0,float(b["slide"])-dt) : 0.0)
   ;; Downhill a slide lasts while the ground falls away along the motion.
   ;; Coming off a slope fast, it runs on while above 6.5 m/s, easing off.
   if continue_slide && float(b["slide"])>0.0 && high(_downhill(b),stairs)>0.0 { b["slide"]=high(float(b["slide"]),0.2) }
   elif continue_slide && float(b["slide"])>0.0 && speed2>42.25 { b["slide"]=high(float(b["slide"]),0.1) }
   def bool sliding=float(b["slide"])>0.0
   ;; On the same spring as the crouch: a first-order chase dropped the hips
   ;; 12 cm in one frame, and both hands with them.
   def slid=_settle(float(b.get("slide_pose",0.0)),float(b.get("slide_v",0.0)),sliding && !prone ? 1.0 : 0.0,20.0,dt)
   b["slide_pose"]=low(1.0,high(0.0,slid[0])) b["slide_v"]=slid[1]
   b["low"]=prone b["duck"]=short
   b["prone"]=_approach(b["prone"],prone ? 1.0 : 0.0,prone ? 13.0 : 9.0,dt)
   ;; Crouch on a critically damped spring (omega 20, exact step): the eye
   ;; starts down at rest and settles in about 0.24 s. The first-order
   ;; chase it replaces dropped 14 cm in the first frame. NY_CROUCH_SNAP=1
   ;; keeps the old chase for comparison.
   if _crouch_snap() { b["crouch"]=_approach(b["crouch"],short ? 1.0 : 0.0,17.0,dt) }
   else {
      def down=_settle(float(b["crouch"]),float(b.get("crouch_v",0.0)),short ? 1.0 : 0.0,20.0,dt)
      b["crouch"]=low(1.0,high(0.0,down[0])) b["crouch_v"]=down[1]
   }
   ;; Height is the distance between cap centres. Keep the lower one
   ;; fixed and sweep only newly occupied space while expanding.
   def f64 target_h=prone ? 0.18 : (rolling ? ROLL_H : (short ? 0.72 : 1.42))
   def f64 old_h=float(b.get("height",1.42))
   ;; Tuck fast: the capsule is down within 0.08 s of the roll starting.
   mut f64 height=low(old_h+6.6*dt,high(old_h-(rolling ? 14.0 : 9.0)*dt,target_h))
   if height>old_h && cast.sphere(q,tree,x,y+old_h,z,0.0,height-old_h,0.0,0.18) {
      height=old_h+high(0.0,(height-old_h)*cast.fraction(q)-0.001)
   }
   b["height"]=height
   ;; Keep the eye inside the capsule while it is tucked by a roll or
   ;; still growing back from one, so the view never pokes into a bar
   ;; the body is passing under. Drop at once, recover over 0.1 s.
   def f64 eye_free=float(b.get("eye_height",1.42))-1.2*float(b["prone"])-0.62*float(b["crouch"])
   def f64 tuck_was=float(b.get("roll_dip",0.0))
   def f64 tuck_goal=rolling || (tuck_was>0.0 && height<0.70) ? high(0.0,eye_free-(height+0.06)) : 0.0
   b["roll_dip"]=tuck_goal>tuck_was ? tuck_goal : high(tuck_goal,tuck_was-3.2*dt)
   if prone || short { b["jump"]=0.0 }
   def f64 grace=floor ? 0.095 : high(0.0,float(b["grace"])-dt)
   ;; Sprint with the jump key held is a free run: low obstacles are vaulted
   ;; and gaps are jumped without another press.
   def bool free=floor && sprint && b["held"] && !aim && !prone && !short && !rolling && speed2>9.0 && wx*wx+wz*wz>0.8
   if free {
      if _ledge(b,q,tree,wx,wz) { _climb(b,dt) return }
      if _brink(b,q,tree,wx,wz) { b["jump"]=0.12 }
   }
   ;; Held jump on touching down at speed hops again at once, so a bunny
   ;; hop chain only needs the button kept down.
   if floor && b["held"] && float(b.get("floor_t",0.0))==0.0 && float(b.get("flight",0.0))>0.25 &&
   speed2>16.0 && !aim && !prone && !short && !rolling { b["jump"]=0.1 }
   def bool launch=grace>0.0 && float(b["jump"])>0.0
   def bool catch_edge=!floor && !prone && !short && b["held"] && float(b["air"])>0.22 && float(b["vy"])<0.0 && float(b["vy"])> -4.8
   ;; A tap at the edge uses the facing direction even if the player
   ;; has released movement. Held ascent remains available from depth.
   def bool swimming=b.get("swimming",false)
   def bool haul=swimming && !duck && float(b["water_depth"])<=1.50 &&
   (b["held"] || float(b["clock"])-float(b.get("press_at",-9.0))<0.20)
   if haul {
      def bool moving=wx*wx+wz*wz>0.04
      def f64 inv=moving ? 1.0/sqrt(wx*wx+wz*wz) : 0.0
      def f64 yaw=float(b["yaw"])*rad
      if _ledge(b,q,tree,moving ? wx*inv : sin(yaw),moving ? wz*inv : -cos(yaw)) { _climb(b,dt) return }
   }
   def bool crest=!floor && !prone && !short && b["held"] && float(b.get("scramble",0.0))>0.08 &&
   float(b["vy"])>0.0 && wx*float(b.get("wall_x",0.0))+wz*float(b.get("wall_z",0.0))< -0.74
   if !swimming && ((launch && floor) || catch_edge || crest) && wx*wx+wz*wz>0.8 && _ledge(b,q,tree,wx,wz) { _climb(b,dt) return }
   if floor && !launch && !prone && !short && !rolling && !sliding && !b.get("swimming",false) && !b.get("hook",false) &&
   wx*wx+wz*wz>0.8 && _curb(b,q,tree,wx,wz) { _step_up(b,dt) return }
   ;; Each takeoff leads with the other leg: the pose splits into a long
   ;; bound, landing on the lead foot and pushing off it the next time.
   if launch { b["launched"]=true b["lead"]=1-int(b.get("lead",0)) b["air_jumps"]=0 b["space_fresh"]=false b["jump_at"]=float(b["clock"]) }
   ;; Bunny hop: a jump within 0.14 s of touching down after real airtime
   ;; skips ground friction (the launch path below) and adds 5% speed, up to
   ;; 9.5 m/s or the flow sprint pace, so timed hops chain and build.
   def f64 floor_t=floor ? float(b.get("floor_t",0.0))+dt : 0.0
   def f64 flight=floor ? float(b.get("flight",0.0)) : float(b.get("flight",0.0))+dt
   if floor && float(b.get("flight",0.0))>0.0 { b["flight_last"]=b["flight"] }
   if launch && floor && floor_t<0.14 && float(b.get("flight_last",0.0))>0.25 && speed2>9.0 && !aim {
      def f64 pace0=sqrt(speed2),cap=high(9.5,5.4+2.0*float(b.get("flow",0.0)))
      def f64 gain=pace0<cap ? low(cap,pace0*1.05)/pace0 : 1.0
      b["vx"]=float(b["vx"])*gain b["vz"]=float(b["vz"])*gain
      b["hops"]=int(b.get("hops",0))+1
      if _glide_trace { print("[hop]",b["hops"],"speed",pace0*gain,"floor_t",floor_t) }
   } elif launch { b["hops"]=0 }
   b["flight"]=floor ? 0.0 : flight
   b["floor_t"]=floor_t
   if floor && floor_t>0.4 { b["hops"]=0 }
   b["grace"]=launch ? 0.0 : grace
   b["jump"]=launch ? 0.0 : high(0.0,float(b["jump"])-dt)
   def f64 water=bound_depth(b)
   def bool afloat=b["swimming"] && !prone
   if afloat { b["air_jumps"]=0 }
   ;; Flow: an unbroken sprint keeps building pace for two seconds, and
   ;; jumps, slides and wall runs carry it. Stopping, aiming, crouching or
   ;; running into something spends it.
   def f64 pace=sqrt(speed2)
   def bool flowing=sprint && !aim && !prone && !afloat && wx*wx+wz*wz>0.8 && pace>4.6 &&
   (float(b["vx"])*wx+float(b["vz"])*wz)>0.8*pace && (!short || sliding || rolling)
   mut f64 flow=float(b.get("flow",0.0))
   flow=flowing ? (floor || wall_live(b) ? low(1.0,flow+dt/2.2) : flow) : high(0.0,flow-dt*(pace<3.0 ? 3.0 : 0.9))
   b["flow"]=flow
   def f64 speed=afloat ? (sprint ? 3.1 : 1.9)*float(b["swim_speed"]) : (prone ? 0.86 : short ? 1.46 : aim ? 1.65 : (sprint ? 5.4+2.0*flow : 2.85))*(1.0-0.60*water)*float(b.get("pace_scale",1.0))*
   (1.0-(sprint ? 0.28 : 0.24)*high(0.0,float(b.get("treads",0.0)))-(sprint ? 0.10 : 0.40)*high(0.0,-float(b.get("treads",0.0))))
   def f64 traction=low(1.5,high(0.07,float(b.get("traction",1.0))))
   if floor { b["wall_time"]=0.0 b["scramble_time"]=0.0 b["wall_last"]=[] b["air_jumps"]=0 }
   b["wall_grace"]=floor ? 0.0 : high(0.0,float(b.get("wall_grace",0.0))-dt)
   def bool push=!floor && float(b["wall_grace"])>0.0 && float(b["jump"])>0.0
   def f64 wall_limit=float(b.get("wall_limit",WALL_RUN))
   if push { b["wall_grace"]=0.0 b["jump"]=0.0 b["wall_time"]=wall_limit b["leaps"]=int(b.get("leaps",0))+1 b["air_jumps"]=0 b["space_fresh"]=false }
   def f64 pace_now=sqrt(speed2)
   def f64 ux=pace_now>0.1 ? float(b["vx"])/pace_now : wx,uz=pace_now>0.1 ? float(b["vz"])/pace_now : wz
   def bool along=!push && !floor && !afloat && sprint && !aim && !short && !prone && speed2>9.0 && float(b["air"])>0.10 &&
   wx*wx+wz*wz>0.8 && wx*ux+wz*uz>0.1 && float(b["vy"])> -5.0
   mut f64 wall=along ? _wall(b,q,tree,ux,uz) : 0.0
   if wall!=0.0 {
      ;; Every new face starts a new run, so walls can be chained.
      def last=b.get("wall_last",[])
      if last.len!=2 || float(last[0])*float(b["wall_x"])+float(last[1])*float(b["wall_z"])<0.6 {
         b["wall_time"]=0.0
         b["scramble_time"]=0.0
         b["wall_last"]=[float(b["wall_x"]),float(b["wall_z"])]
      }
      if float(b["wall_time"])>=wall_limit { wall=0.0 }
   }
   ;; Head on with the jump held: run up the face instead.
   def bool up=wall==0.0 && !floor && !afloat && !push && !short && !prone && b["held"] && float(b["air"])>0.04 &&
   float(b.get("scramble_time",0.0))<SCRAMBLE && float(b["vy"])> -2.0 && wx*wx+wz*wz>0.8 && _scramble(b,q,tree,wx,wz)
   if up { b["scramble_time"]=float(b.get("scramble_time",0.0))+dt b["wall_grace"]=0.095 b["air_jumps"]=0 }
   ;; Wall bounce: a fresh Space in the air while facing a wall, neither
   ;; running along it nor pressing in to climb, kicks off it along the look
   ;; reflected by the face. Another bounce needs a different face; landing
   ;; clears that.
   if floor { b["bounce_last"]=[] }
   mut bool bounce=false
   if !floor && !push && !up && wall==0.0 && !afloat && float(b["mantle"])==0.0 && float(b["air"])>0.15 &&
   float(b["jump"])>0.0 && float(b["clock"])-float(b.get("press_at",-9.0))<0.1 {
      def f64 a=float(b["yaw"])*0.01745329252
      if _bounce_face(b,q,tree,sin(a),-cos(a)) {
         def last=b.get("bounce_last",[])
         bounce=last.len!=2 || float(last[0])*float(b["bounce_x"])+float(last[1])*float(b["bounce_z"])<0.6
      }
   }
   if bounce {
      b["jump"]=0.0 b["bounce_last"]=[float(b["bounce_x"]),float(b["bounce_z"])]
      b["leaps"]=int(b.get("leaps",0))+1 b["air_jumps"]=0 b["space_fresh"]=false
   }
   ;; The wall probes can miss for a frame mid-climb: hold the pose 0.15 s
   ;; past the last hit so the limbs do not snap back and forth.
   b["scramble_hold"]=up ? 0.15 : (floor ? 0.0 : high(0.0,float(b.get("scramble_hold",0.0))-dt))
   def bool climbing=up || float(b["scramble_hold"])>0.0
   b["scramble"]=_approach(float(b.get("scramble",0.0)),climbing ? 1.0 : 0.0,climbing ? 22.0 : 9.0,dt)
   ;; Bridge seams in panelled walls without restarting the run budget.
   if wall!=0.0 {
      b["contact"]=0.075
      b["wall_grace"]=0.095
      b["air_jumps"]=0
   }
   elif along && !up && float(b["wall_time"])<wall_limit && float(b.get("contact",0.0))>0.0 {
      b["contact"]=float(b["contact"])-dt
      wall=float(b["wall"])
   } else { b["contact"]=0.0 }
   def f64 was_wall=float(b["wall"])
   def bool fresh=wall!=0.0 && float(b["wall"])==0.0 && float(b["wall_time"])<0.02
   b["wall"]=wall
   b["bank"]=_approach(b["bank"],wall,12.0,dt)
   ;; Second jump tap in air: a responsive mid-air jump that does not open
   ;; the wings; a third jump tap initiates flight when wings are equipped.
   def bool air_jump=!floor && !launch && !push && !up && !bounce && !afloat && !rolling && !prone && !short &&
   wall==0.0 && !b.get("on_rope",false) && b.get("space_fresh",false) && float(b["jump"])>0.0 &&
   int(b.get("air_jumps",0))==0
   if air_jump {
      b["air_jumps"]=1 b["jump"]=0.0 b["launched"]=true b["lead"]=1-int(b.get("lead",0))
      b["air_jump_at"]=float(b["clock"])
   }
   b["space_fresh"]=false
   if wall!=0.0 {
      b["wall_time"]=float(b["wall_time"])+dt
      ;; Advance by tangential travel. A planted foot covers half a
      ;; stride and recovers during the other half.
      def f64 tangential=abs(float(b["vx"])*float(b["wall_z"])-float(b["vz"])*float(b["wall_x"]))
      b["wall_cycle"]=float(b.get("wall_cycle",0.0))+low(3.65,high(1.65,tangential/1.76))*dt
   }
   ;; Mass: build speed over a stride and brake harder than you start.
   def bool driven=wx*wx+wz*wz>0.01
   ;; A reversal is one event, separate from the periodic foot cycle.
   ;; Wait for braking to finish before accepting another pivot.
   def f64 progress=float(b["vx"])*wx+float(b["vz"])*wz
   def f64 brake=high(0.0,float(b.get("brake",0.0))-dt)
   def bool reversing=floor && driven && !rolling && !sliding && !short && !prone && progress< -2.0
   if reversing && brake<=0.0 {
      b["pivot_side"]=float(b["phase"])<0.5 ? 1.0 : -1.0
      b["brake"]=0.28
   } else { b["brake"]=brake }
   ;; Landing faster than a run keeps most of the speed for a moment, so
   ;; hops and slides chain instead of braking on every touch down.
   def f64 coast=floor ? high(0.0,float(b.get("coast",0.0))-dt) : 0.20
   b["coast"]=coast
   def bool keeping=floor && coast>0.0 && driven && !reversing && !aim && progress>0.0 && speed2>speed*speed
   def f64 accel=(b.get("hook",false) && !reversing ? 2.6 : reversing ? 17.0 : sliding ? 1.65 : !floor ? 3.2 : keeping ? 2.2 : !driven ? 15.0 : aim ? 19.0 : 14.0)*traction
   ;; Make small steering errors recoverable. A deliberate strafe can
   ;; still leave the beam, and a jump keeps its takeoff momentum.
   def bool beam=floor && b.get("on_beam",false) && !rolling && !sliding
   def f64 pace_cap=beam ? low(speed,sprint ? 2.8 : 1.65) : speed
   def f64 across=beam && abs(wx)<0.36 ? wx*0.26+5.0*(float(b["beam_x"])-x) : wx*pace_cap
   mut f64 vx=_approach(b["vx"],across,accel,dt)
   mut f64 vz=_approach(b["vz"],wz*pace_cap,accel,dt)
   ;; A slide down a slope keeps its momentum and gathers more: gravity
   ;; along the ground (g sin cos, horizontal part) less light friction,
   ;; with the wish only turning the motion, up to 13 m/s.
   def f64 fall=sliding && floor ? high(_downhill(b),stairs) : 0.0
   if fall>0.0 {
      def gn=b["ground_normal"]
      def f64 gx=float(gn[0]),gy=float(gn[1]),gz=float(gn[2])
      def f64 ox=float(b["vx"]),oz=float(b["vz"])
      def f64 was=sqrt(ox*ox+oz*oz)
      def f64 keep=low(13.0,high(speed,was))
      def f64 dx=wx*keep-ox,dz=wz*keep-oz
      def f64 steer=driven ? low(1.0,3.5*dt/high(0.0001,sqrt(dx*dx+dz*dz))) : 0.0
      ;; The tread normal has no horizontal component. Use the measured
      ;; descent to carry momentum down the flight without a riser brake.
      def f64 stair_g=15.0*stairs*dt/high(was,.0001)
      vx=ox+dx*steer+15.0*gx*gy*dt+ox*stair_g
      vz=oz+dz*steer+15.0*gz*gy*dt+oz*stair_g
      def f64 now=sqrt(vx*vx+vz*vz)
      def f64 drag=high(0.0,now-0.9*dt)/high(now,0.0001)
      def f64 cap=now>13.0 ? 13.0/now : 1.0
      vx*=drag*cap vz*=drag*cap
   }
   ;; Preserve takeoff momentum. Air control supplies a bounded change
   ;; in velocity instead of applying ground friction to the entire jump.
   if afloat {
      vx=_approach(b["vx"],wx*speed+low(5.0,high(-5.0,float(b.get("current_x",0.0)))),2.6,dt)
      vz=_approach(b["vz"],wz*speed+low(5.0,high(-5.0,float(b.get("current_z",0.0)))),2.6,dt)
   } elif (!floor || launch) && !rolling && wall==0.0 {
      ;; Steer the momentum, never shrink it: above run speed the wish
      ;; only turns the vector, so air strafing keeps a slide's or kick's pace.
      ;; A swing or its release may be faster still (tether.ny keeps `fling`).
      def f64 keep=low(high(13.0,float(b.get("fling",0.0))),high(speed,sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"]))))
      def f64 dx=wx*keep-float(b["vx"]),dz=wz*keep-float(b["vz"])
      def f64 steer=driven ? low(1.0,8.5*dt/high(0.0001,sqrt(dx*dx+dz*dz))) : 0.0
      vx=float(b["vx"])+dx*steer
      vz=float(b["vz"])+dz*steer
   }
   def f64 jump_scale=float(b.get("jump_scale",1.0))
   def f64 vertical=launch ? 5.25*jump_scale : (air_jump ? high(float(b["vy"]),5.0*jump_scale) : float(b["vy"]))
   def f64 gravity=vertical<0.0 ? 18.0 : b["launched"] && !b["held"] && vertical>0.0 ? 30.0 : 15.0
   mut f64 vy=high(-25.0,vertical-gravity*dt)
   if afloat {
      ;; Float with the eyes above the surface. Swimming with the view turned
      ;; down dives, and turned up rises; at depth the body hangs almost still.
      def f64 depth=float(b["water_depth"]),slope=float(b["pitch"])*rad
      def bool deep=depth>1.62
      def f64 ahead=wx*sin(float(b["yaw"])*rad)-wz*cos(float(b["yaw"])*rad)
      ;; A body at depth drifts up (air in the lungs): 0.22 m/s left a
      ;; swimmer six seconds on the floor of a 2.2 m pool. Swimming level at
      ;; depth keeps a slight rise; looking down still dives.
      mut f64 rate=deep ? 0.6 : low(1.5,high(-1.5,(depth-1.28)*5.0))
      if ahead>0.3 && (slope< -0.42 || deep) { rate=speed*sin(slope)*ahead+(deep && slope> -0.42 ? 0.35 : 0.0) }
      if b["held"] { rate=2.2 } elif duck { rate= -1.7 }
      if float(b.get("breath",1.0))<=0.0 { rate=2.4 }
      if rate>0.0 && depth<1.30 { rate=low(rate,high(0.0,(depth-1.22)*8.0)) }
      ;; Buoyancy controls absolute vertical velocity. Applying gravity
      ;; again here made even a stationary swimmer sink continuously.
      ;; Water stops a fast entry within about a metre: the drag grows
      ;; with the sinking speed (a 6 m/s plunge took 3 m at a flat 6).
      vy=_approach(float(b["vy"]),rate,6.0+5.0*high(0.0,-float(b["vy"])),dt)
   }
   if rolling {
      def f64 roll_speed=2.1+3.45*sin(float(b["roll"])*3.14159265)
      vx=float(b["roll_x"])*roll_speed
      vz=float(b["roll_z"])*roll_speed
   }
   ;; Dash: a 0.2 s burst that eases from 12.5 m/s back into the run. In
   ;; the air it also holds the fall, so an air dash crosses a gap level.
   if float(b.get("burst",0.0))>0.0 {
      def f64 t=float(b["burst"])
      def f64 left=high(0.0,t-dt)
      b["burst"]=left
      def f64 pace=6.0+6.5*low(1.0,left/0.12)
      vx=float(b["burst_x"])*pace
      vz=float(b["burst_z"])*pace
      if !floor && vy<0.0 { vy=vy*0.2 }
   }
   if wall!=0.0 {
      def f64 into=vx*float(b["wall_x"])+vz*float(b["wall_z"])
      vx-=into*float(b["wall_x"])
      vz-=into*float(b["wall_z"])
      ;; Rise over the first third, level out, then sag as the grip fades.
      ;; Lean on the face, so a bend in the wall is followed.
      def f64 worn=float(b["wall_time"])/wall_limit,flat=sqrt(vx*vx+vz*vz)
      if flat>0.5 {
         def f64 keep=_approach(flat,high(flat,5.9+1.5*float(b.get("flow",0.0))),5.0,dt)/flat
         def f64 pressure=low(1.9,high(0.12,(float(b.get("wall_gap",0.18))-0.19)*10.0))
         vx=vx*keep-pressure*float(b["wall_x"])
         vz=vz*keep-pressure*float(b["wall_z"])
      }
      vy=high(-1.2,low(2.7,(fresh ? high(2.3,float(b["vy"])) : float(b["vy"]))-(1.5+4.0*worn)*dt))
   }
   ;; Leaving the face without a kick, drop the push into it: the grip
   ;; pressure otherwise carried on as sideways drift past the wall's end
   ;; (off the narrow landing deck on the long run).
   if wall==0.0 && was_wall!=0.0 && !push {
      def f64 nx=float(b.get("wall_x",0.0)),nz=float(b.get("wall_z",0.0))
      def f64 into=vx*nx+vz*nz
      if into<0.0 { vx-=into*nx vz-=into*nz }
   }
   if up {
      def f64 worn=float(b["scramble_time"])/SCRAMBLE
      ;; Bleed tangential speed progressively when turning into a face.
      def f64 nx=float(b["wall_x"]),nz=float(b["wall_z"])
      def f64 tangent=(vx*nz-vz*nx)/(1.0+12.0*dt)
      def f64 press=low(1.6,high(0.15,(float(b["wall_gap"])-0.18)*9.0))
      vx=tangent*nz-press*nx vz= -tangent*nx-press*nz
      vy=high(vy,4.7-2.6*worn)
   }
   if bounce {
      def f64 a=float(b["yaw"])*0.01745329252,fx=sin(a),fz= -cos(a)
      def f64 nx=float(b["bounce_x"]),nz=float(b["bounce_z"])
      def f64 d=fx*nx+fz*nz
      mut f64 rx=fx-2.0*d*nx,rz=fz-2.0*d*nz
      def f64 rl=sqrt(rx*rx+rz*rz)
      if rl>0.0001 { rx=rx/rl rz=rz/rl } else { rx=nx rz=nz }
      vx=6.2*rx vz=6.2*rz vy=5.0
      b["launched"]=true
      if _step_trace { print("[bounce] off",nx,nz,"to",vx,vz,"at",float(b["x"]),float(b["z"])) }
   }
   if push {
      ;; Leave along the look: off the wall, keeping the run's speed.
      vx+=4.3*float(b["wall_x"])+1.1*wx+0.9*ux
      vz+=4.3*float(b["wall_z"])+1.1*wz+0.9*uz
      vy=5.3
      b["launched"]=true
   }
   ;; A line on a loose body drags the body (training owns that), not you.
   if b.get("hook",false) && int(b.get("hook_item",0))==0 && !afloat && !rolling && !prone {
      ;; The tether projects the full movement input onto the swing plane.
      def impulse=tether.pull(b,vx,vy,vz,dt,wx,wz)
      vx=float(impulse[0]) vy=float(impulse[1]) vz=float(impulse[2])
   }
   ;; Add external acceleration in world units once per physics substep.
   vx+=float(b.get("force_x",0.0))*dt
   vy+=float(b.get("force_y",0.0))*dt
   vz+=float(b.get("force_z",0.0))*dt
   if floor && !b.get("hook",false) { b["fling"]=0.0 }
   ;; Let the swept capsule climb a single block without interrupting
   ;; the stride. Jumping, sliding and prone movement retain their limits.
   def bool block_stride=b.get("voxel_ground",false) && floor && !prone && !short && !rolling && !sliding && !afloat && !launch && !b.get("hook",false) && vy<=0.0
   def f64 riser=block_stride ? 0.52 : STEP_H
   mut bool landed=mover.move(q,tree,x,y,z,vx*dt,vy*dt,vz*dt,0.18,height,prone ? 0.055 : riser,block_stride ? riser : 0.21)
   def f64 nx=cast.position(q,0),ny=cast.position(q,1),nz=cast.position(q,2)
   ;; Walking down steps: the rounded foot rolls over each edge, the snap
   ;; refuses the tilted contact and the body fell 0.17 s per riser, playing
   ;; a fall and a landing on every step. A body that was on the floor, is
   ;; not rising and has ground within 0.26 m under its soles stays on the
   ;; floor and is sent down firmly onto the next tread.
   mut bool stepping=false
   if !landed && floor && vy<=0.05 && !afloat && !b.get("hook",false) && !b.get("launched",false) &&
   cast.ray(q,tree,nx,ny,nz,0.0,-0.44,0.0) {
      landed=true stepping=true
   }
   b["x"]=nx b["y"]=ny b["z"]=nz
   ;; The capsule clears the riser immediately. The lens keeps its old
   ;; height (the offset takes the whole rise) and catches up on a
   ;; critically damped spring (omega 15, settled in about 0.3 s), so a run
   ;; of steps reads as one smooth climb instead of a hop per riser. The
   ;; offset was once added with the wrong sign, which doubled each step.
   def f64 rise=ny-y
   def f64 stair=landed && floor && abs(rise)>0.025 && abs(rise)<riser+0.03 ? rise : 0.0
   ;; On a flight the lens takes the whole height change, in every frame:
   ;; going down, the body is let onto each tread over a few frames and the
   ;; view used to nod with it. Off the stairs the share fades with `treads`.
   def f64 flight=abs(float(b.get("treads",0.0)))
   def f64 moved=stair!=0.0 ? stair : (landed && floor && (stepping || flight>0.0) && abs(rise)<riser+0.03 ? rise*(stepping ? 1.0 : flight) : 0.0)
   def f64 limit_step=block_stride ? 0.56 : 0.45
   mut f64 lag=low(limit_step,high(-limit_step,float(b.get("stair",0.0))+moved))
   mut f64 lag_v=float(b.get("stair_v",0.0))
   if dt>0.0 {
      ;; Softer over a flight than over one odd kerb.
      ;; A fast climb tightens it: the lag of 2v/w must stay under its limit,
      ;; and the treads then come too quickly to be told apart anyway.
      def f64 w=high(15.0-4.5*flight,4.4*flight*sqrt(vx*vx+vz*vz))
      lag_v+=(-w*w*lag-2.0*w*lag_v)*dt
      lag+=lag_v*dt
   }
   b["stair"]=lag b["stair_v"]=lag_v
   ;; On a flight: +1 climbing, -1 descending, set by each riser and fading
   ;; over 0.6 s after the last one (a riser comes every 0.15-0.3 s on a
   ;; walk). Stairs take a shorter, slower step than flat ground. Going
   ;; down, the body is sent onto each tread (`stepping`) a little at a time,
   ;; so no single frame drops a riser: without counting those frames a
   ;; descent kept the flat stride, three treads a step in a lunge (pose
   ;; matrix 33-stairs-descend).
   def f64 treads_was=float(b.get("treads",0.0))
   b["treads"]=stair>0.0 ? 1.0 : (stair<0.0 || stepping) ? -1.0 : treads_was>0.0 ? high(0.0,treads_was-1.7*dt) : low(0.0,treads_was+1.7*dt)
   ;; Preserve sliding along a wall, but discard blocked velocity.
   ;; Never turn a depenetration or step correction into acceleration.
   if landed && !rolling && !sliding && dt>0.0 {
      def f64 ax=(nx-x)/dt,az=(nz-z)/dt
      if abs(ax)<abs(vx) { vx=ax*vx>0.0 ? ax : 0.0 }
      if abs(az)<abs(vz) { vz=az*vz>0.0 ? az : 0.0 }
   }
   b["vx"]=vx b["vz"]=vz
   b["vy"]=stepping ? low(vy,-(1.2+0.7*sqrt(vx*vx+vz*vz))) : (landed || (vy>0.0 && ny<y+vy*dt-0.0001) ? 0.0 : vy)
   if landed && !floor { b["impact_speed"]=high(0.0,-vy) b["touchdown"]=high(0.0,-vy) }
   b["land"]=landed && !floor ? low(1.0,-vy*0.13) : _approach(b["land"],0.0,12.0,dt)
   ;; The view dips after the blow, not with it: added straight to the eye
   ;; `land` cut the camera 5 cm down in the frame of the landing.
   def dip=_settle(float(b.get("dip",0.0)),float(b.get("dip_v",0.0)),float(b["land"]),25.0,dt)
   b["dip"]=dip[0] b["dip_v"]=dip[1]
   if landed && !floor && float(b["air"])>0.10 { b["landing"]=0.0 }
   else { b["landing"]=low(1.0,float(b["landing"])+dt) }
   if landed { b["launched"]=false b["air_jumps"]=0 }
   b["air"]=landed ? 0.0 : float(b["air"])+dt
   if _step_trace { print("[step] y",ny,"landed",landed,"air",float(b["air"]),"vy",float(b["vy"]),"speed",sqrt(vx*vx+vz*vz),"slide",float(b["slide"]),"x",nx) }
   b["ground"]=landed
   def f64 travel=sqrt((nx-x)*(nx-x)+(nz-z)*(nz-z))
   def f64 phase=float(b["phase"])
   ;; One crouched stride at 1.46 m/s takes about 53 frames at 60 Hz.
   def f64 pace=low(1.0,high(0.0,(travel/high(dt,0.0001)-2.4)/3.3))
   ;; A crawl cycle is one pull per arm; each planted hand covers a quarter
   ;; of it (locomotion crawl, 0.16 m either side of its mark), so the
   ;; hands and knees grip the floor instead of skating over it.
   mut f64 stride_length=prone ? crawl_stride : short ? 1.30 : 1.88+1.72*pace*pace*(3.0-2.0*pace)
   ;; Two treads a step walking, three running (0.30 m treads): the flat
   ;; stride put each foot three or six treads on, a lunge per step.
   ;; Going down a walk takes one tread a step: two treads dropped the
   ;; front foot two risers and the hips sank 16 cm into a lunge on every
   ;; step (pose matrix 33-stairs-descend).
   def f64 flight=abs(float(b.get("treads",0.0))),down=high(0.0,-float(b.get("treads",0.0)))
   if !prone { stride_length+=(1.24+0.56*pace-0.62*(1.0-pace)*down-stride_length)*flight }
   ;; Reverse the stroke when backing up. Near a pure strafe, tiny
   ;; changes in heading must not keep reversing the entire cycle.
   mut bool aft=false
   if prone && landed && travel>0.000001 {
      def f64 fa=float(b["feet"])*rad
      def f64 forward=((nx-x)*sin(fa)-(nz-z)*cos(fa))/travel
      def f64 across=((nx-x)*cos(fa)+(nz-z)*sin(fa))/travel
      aft=forward<(b.get("crawl_back",false) ? 0.18 : -0.18)
      def f64 sign=aft ? -1.0 : 1.0
      b["crawl_forward"]=_approach(float(b.get("crawl_forward",forward*sign)),forward*sign,28.0,dt)
      b["crawl_side"]=_approach(float(b.get("crawl_side",across*sign)),across*sign,28.0,dt)
   }
   if prone || float(b.get("crawl_push",0.0))>0.001 {
      b["crawl_push"]=_approach(float(b.get("crawl_push",0.0)),aft ? 1.0 : 0.0,12.0,dt)
   }
   b["crawl_back"]=aft
   mut f64 cycle=phase+(landed && !rolling && !sliding ? (aft ? -travel : travel)/stride_length : 0.0)
   if cycle<0.0 { cycle+=1.0+float(int(-cycle)) }
   if !sliding && int(phase*2.0)!=int(cycle*2.0) { b["steps"]=int(b["steps"])+1 }
   b["phase"]=cycle-float(int(cycle))
   ;; Strokes follow the speed through the water, with a slow scull at rest.
   def f64 sunk=high(0.0,float(b["water_level"])-ny+0.18)
   b["water_depth"]=sunk
   b["swim"]=_approach(float(b.get("swim",0.0)),afloat ? 1.0 : 0.0,7.0,dt)
   if afloat {
      def f64 rate=0.42+0.24*sqrt(vx*vx+vz*vz+0.5*vy*vy),last=float(b.get("stroke",0.0)),next=last+rate*dt
      if int(last*2.0)!=int(next*2.0) { b["strokes"]=int(b.get("strokes",0))+1 }
      b["stroke"]=next-float(int(next))
      b["crest"]=_approach(float(b.get("crest",0.0)),low(1.0,sqrt(vx*vx+vz*vz)/1.7),5.0,dt)
   }
   ;; Measure submersion from the same reference as the view and HUD.
   b["breath"]=float(head_eye(b)[1])<float(b["water_level"])-0.04 ? high(0.0,float(b.get("breath",1.0))-dt/BREATH) : low(1.0,float(b.get("breath",1.0))+dt/2.5)
   b["stride"]=_approach(b["stride"],landed && !sliding ? low(1.2,travel/(dt*1.65)) : 0.0,18.0,dt)
   b["aim"]=_approach(b["aim"],aim && !rolling ? 1.0 : 0.0,14.0,dt)
   ;; Sweep at shoulder height before exposing the sight or torso.
   def f64 requested=rolling || sliding || prone || wall!=0.0 ? 0.0 : lean
   ;; A light spring, damping ratio 0.62: the body swings out, overshoots
   ;; by about 8% and settles, rather than easing in on a straight curve.
   mut f64 lean_v=float(b.get("lean_v",0.0))
   lean_v+=((requested-float(b["lean"]))*190.0-17.1*lean_v)*dt
   mut f64 peek=float(b["lean"])+lean_v*dt
   if abs(peek-requested)<0.002 && abs(lean_v)<0.02 { peek=requested lean_v=0.0 }
   b["lean_v"]=lean_v
   def f64 heading=float(b["yaw"])*rad
   if abs(peek)>0.001 && cast.sphere(q,tree,nx,ny+1.36-0.62*float(b["crouch"]),nz,0.38*peek*cos(heading),0.0,0.38*peek*sin(heading),0.14) {
      peek*=high(0.0,cast.fraction(q)-0.015)
   }
   b["lean"]=peek
   b["kick"]=_approach(b["kick"],0.0,10.0,dt)
   b["sway"]=_approach(b["sway"],0.0,13.0,dt)
   b["heave"]=_approach(b["heave"],0.0,13.0,dt)
   ;; Breathing cycle: about 15 breaths a minute at rest, up to 38 winded.
   def f64 breathe=float(b.get("breathe",0.0))+dt*(0.25+0.38*float(b.get("puff",0.0)))
   b["breathe"]=breathe>=1.0 ? breathe-1.0 : breathe
   ;; Steer the hips along the path of travel and leave the chest on the
   ;; view. Past a right angle the legs backpedal instead of crossing.
   def bool moving=travel>0.0001 && landed && !rolling && !prone && vx*vx+vz*vz>0.3
   mut f64 twist=0.0
   if moving {
      def f64 path=_turn_delta(atan2(vx,-vz)/rad-float(b["yaw"]))
      def bool back=abs(path)>(b.get("back",false) ? 86.0 : 100.0)
      b["back"]=back
      def f64 most=aim || b.get("armed",false) ? 50.0 : 66.0
      twist=low(most,high(-most,back ? _turn_delta(path+180.0) : path))
   }
   b["twist"]=_approach(b["twist"],twist,11.0,dt)
   ;; ALS sprint envelope. A reversal starts at the current amount.
   def bool fast_run=moving && sprint && !aim && !short && travel>dt*3.4 && !b.get("back",false)
   if fast_run!=b.get("sprinting",false) {
      b["sprinting"]=fast_run b["dash_start"]=b["dash"] b["dash_time"]=0.0
   }
   def f64 t=low(1.0,float(b.get("dash_time",1.0))+dt/(fast_run ? 0.20 : 0.30))
   b["dash_time"]=t
   def f64 start=float(b.get("dash_start",0.0))
   b["dash"]=start+((fast_run ? 1.0 : 0.0)-start)*t*t*(3.0-2.0*t)
   def f64 feet=float(b["feet"]),gap=_turn_delta(float(b["yaw"])-feet)
   def bool fixed=landed && !moving && !rolling && !sliding && !prone && vx*vx+vz*vz<0.05
   if !fixed {
      b["pivot"]=false
      def f64 path=_turn_delta(gap+float(b["twist"]))
      b["feet"]=feet+low(440.0*dt,high(-440.0*dt,path-_approach(path,0.0,14.0,dt)))
   } else {
      ;; Commit a signed turn once. Looking back during a step must not
      ;; reverse the weight transfer or move its landing target.
      if !b.get("pivot",false) && abs(gap)>=60.0 {
         def f64 arc=abs(gap)>=150.0 ? 180.0 : (abs(gap)>=75.0 ? 90.0 : 45.0)
         b["turn_arc"]=gap<0.0 ? -arc : arc
         b["turn_start"]=feet
         b["turn_time"]=0.0
         b["pivot"]=true
      }
      if b.get("pivot",false) {
         def f64 arc=float(b["turn_arc"])
         def f64 duration=abs(arc)>90.0 ? 0.84 : (abs(arc)>45.0 ? 0.50 : 0.39)
         def f64 t=low(1.0,float(b["turn_time"])+dt/duration)
         b["turn_time"]=t
         b["feet"]=float(b["turn_start"])+arc*t*t*(3.0-2.0*t)
         b["pivot"]=t<1.0
      }
   }
   b["root_yaw_offset"]=_turn_delta(float(b["feet"])-float(b["yaw"]))
}

mut bool _step_trace=false
mut bool _step_trace_read=false

;; Capture aid: NY_SIDE_CAM=1 swings the front view's boom to the right
;; side, for checking leg and arm timing from the side. Default off.
;; NY_SIDE_CAM_DIST (m, default 2.6) brings it close for hands and grips;
;; NY_SIDE_CAM_ANGLE (degrees, default 0) orbits it from the right side
;; toward the front (90) or the back (-90).
mut bool _side_cam=false
mut f64 _side_dist=2.6
mut f64 _side_angle=0.0

fn _env_f(str name,f64 fallback) f64 {
   def str v=cmn.env_trim(name)
   v.len>0 ? v.atof() : fallback
}

fn advance(dict b,ptr q,ptr tree,dict input,f64 elapsed) {
   if !_step_trace_read { _step_trace_read=true _step_trace=cmn.env_truthy("NY_STEP_TRACE") _side_cam=cmn.env_truthy("NY_SIDE_CAM")
      _side_dist=_env_f("NY_SIDE_CAM_DIST",2.6) _side_angle=_env_f("NY_SIDE_CAM_ANGLE",0.0)*rad }
   if !q || !tree { return }
   ;; A gallery camera may be positioned slightly above normal eye height.
   ;; Resolve its floor before sampling the first pose, even on a paused frame.
   if !b.get("placed",false) {
      b["placed"]=true
      if mover.stick(q,tree,b["x"],b["y"],b["z"],0.18,1.42,0.65) {
         b["y"]=cast.position(q,1)
         b["ground"]=true
      }
   }
   b["impact_speed"]=0.0
   if !_glide_trace_read { _glide_trace_read=true _glide_trace=cmn.env_truthy("NY_GLIDE_TRACE") }
   if elapsed<=0.0 { return }
   def f64 yaw=float(input.get("yaw",b["yaw"]))
   b["sway"]=low(1.0,high(-1.0,float(b["sway"])+_turn_delta(yaw-float(b["yaw"]))*0.036))
   b["yaw"]=yaw
   def f64 pitch=low(85.0,high(-85.0,float(input.get("pitch",0.0))))
   b["heave"]=low(1.0,high(-1.0,float(b["heave"])+(pitch-float(b["pitch"]))*0.036))
   b["pitch"]=pitch
   ;; Sample water before jump/flight decisions. A water entry or a portal
   ;; crossing must not use the preceding frame's swimming state.
   b["water_level"]=float(input.get("water_level",-100000.0))
   if !b.get("gliding",false) { _=bound_depth(b) }
   if b.get("swimming",false) { b["air_jumps"]=0 }
   def f64 hook_reach=low(150.0,high(5.0,float(input.get("hook_range",24.0))))
   ;; A fresh grapple press in flight folds the wings and hooks at once.
   if b.get("gliding",false) && input.get("grapple",false) && !b.get("hook_down",false) { glider.land(b) }
   mut f64 climb=0.0
   if input.get("key_w",false) { climb+=1.0 }
   if input.get("key_s",false) { climb-=1.0 }
   ;; The stick climbs too: move_y is positive when it is pushed forward, as
   ;; for walking.
   def f64 stick_y=float(input.get("move_y",0.0))
   if stick_y< -0.3 || stick_y>0.3 { climb+=stick_y }
   if climb>1.0 { climb=1.0 }
   if climb< -1.0 { climb= -1.0 }
   b["pole_src"]=input.get("poles",[])
   b["ladder_list"]=_with_poles(b,input.get("ladders",[]),input.get("poles",[]))
   mut f64 orbit=0.0
   if input.get("key_d",false) { orbit+=1.0 }
   if input.get("key_a",false) { orbit-=1.0 }
   def f64 stick_x=float(input.get("move_x",0.0))
   if stick_x< -0.3 || stick_x>0.3 { orbit+=stick_x }
   b["orbit_in"]=orbit>1.0 ? 1.0 : (orbit< -1.0 ? -1.0 : orbit)
   b["climb_in"]=climb
   b["space_fresh"]=input.get("key_space",false) && !b["held"]
   b["ladder_wait"]=high(0.0,float(b.get("ladder_wait",0.0))-elapsed)
   b["bars"]=input.get("bars",[])
   b["has_bars"]=b["bars"].len>0
   def beams=input.get("beams",[])
   if beams.len>0 || float(b.get("balance",0.0))>0.0 { parkour.balance(b,beams,low(0.1,elapsed)) }
   b["zip_list"]=input.get("zips",[])
   b["zip_hold"]=input.get("key_space",false)
   b["zip_wait"]=high(0.0,float(b.get("zip_wait",0.0))-elapsed)
   ;; E/Q are the signed lean axis on foot. Keep ladder input independent.
   def f64 rope_axis=float(input.get("lean",0.0))
   if !b.get("on_bar",false) && !_ropes(b,input.get("ropes",[]),input.get("key_space",false),rope_axis,elapsed) { tether.sample(b,q,tree,input.get("grapple",false),hook_reach,input.get("hook_latch",false),input.get("reel",false)) }
   ;; With the hook in hand, show where a press would land. Recast every
   ;; third step: 25 long casts each frame is more than a marker is worth.
   if input.get("hook_ready",false) && !b.get("hook",false) && !b.get("gliding",false) && !b.get("swimming",false) {
      def int tick=int(float(b.get("aim_tick",0.0)))
      b["aim_tick"]=float((tick+1)%3)
      if tick==0 { b["hook_aim"]=tether.aim(b,q,tree,hook_reach) }
   } else { b["hook_aim"]=[] }
   def bool jump=input.get("key_space",false)
   def bool fresh_jump=jump && !b["held"]
   if jump && !b["held"] { b["jump"]=0.16 b["press_at"]=float(b["clock"]) }
   if fresh_jump && b["ground"] { b["jump_at"]=float(b["clock"]) }
   b["held"]=jump
   b["glide_trace"]=_glide_trace
   if fresh_jump && _glide_trace { print("[glide] jump wings",b.get("wings",false),"ground",b["ground"],"air",float(b.get("air",0.0)),"air_jumps",int(b.get("air_jumps",0)),"wall",float(b.get("wall",0.0)),"gliding",b.get("gliding",false),"y",float(b["y"])) }
   ;; Two separate presses at the surface open the wings. A held ascent
   ;; cannot count twice, and underwater taps never carry a launch to land.
   def bool surface=b.get("swimming",false) && float(b.get("water_depth",9.0))<=1.42 && !b["ground"] &&
   b.get("wings",false) && !input.get("key_ctrl",false) && !input.get("key_c",false) &&
   !b.get("hook",false) && !b.get("on_ladder",false) && !b.get("on_zip",false) &&
   float(b["mantle"])==0.0 && float(b.get("wall",0.0))==0.0
   mut bool water_launch=false
   if !surface || b.get("gliding",false) { b["surface_jump_at"]= -9.0 }
   elif fresh_jump {
      def f64 since=float(b["clock"])-float(b.get("surface_jump_at",-9.0))
      water_launch=since>=0.0 && since<=0.40
      b["surface_jump_at"]=water_launch ? -9.0 : float(b["clock"])
      b["jump"]=0.0
   }
   ;; Wings: a third jump tap in the air (after the air double-jump), or a double tap at the waterline.
   if !b.get("gliding",false) && float(b.get("fly_w",0.0))>0.0 { b["fly_w"]=high(0.0,float(b["fly_w"])-elapsed*5.0) }
   if b.get("gliding",false) {
      ;; In flight Space fires a rocket; a crouch key folds the wings.
      def bool fold=input.get("key_ctrl",false) || input.get("key_c",false)
      ;; Flying into a wall folds the wings so the hands can take a ledge
      ;; or start a run along it, instead of grinding the glider on it.
      def bool into=float(b.get("fly_w",0.0))>0.9 && _wall_close(b,q,tree,float(b["vx"]),float(b["vz"]),0.75,0.55)
      if fold || into || !b.get("wings",false) { glider.land(b) b["jump"]=0.0 b["space_fresh"]=false b["air_jumps"]=0 }
      else {
         if fresh_jump { glider.rocket(b) b["jump"]=0.0 }
         ;; Holding Space keeps the burn lit: it is topped up while held
         ;; and tails off a fifth of a second after release.
         elif jump && float(b.get("rocket",0.0))<0.2 && float(b.get("water_exit",0.0))<=0.0 { b["rocket"]=0.2 b["jump"]=0.0 }
         def bool zkey=input.get("key_z",false)
         if zkey && !b.get("roll_held",false) { glider.stunt(b,input) }
         b["roll_held"]=zkey
         glider.fly(b,q,tree,input,elapsed)
         return
      }
   } elif !b.get("on_bar",false) && !b.get("on_ladder",false) && !b.get("on_zip",false) && !b.get("on_rope",false) &&
   b.get("wings",false) && fresh_jump && !b["ground"] &&
   !input.get("key_ctrl",false) && !input.get("key_c",false) &&
   (water_launch || (!b.get("swimming",false) && int(b.get("air_jumps",0))>=1 &&
         float(b.get("grace",0.0))<=0.0 && float(b.get("wall_grace",0.0))<=0.0)) &&
   float(b["mantle"])==0.0 && float(b.get("wall",0.0))==0.0 && !_wings_blocked(b,q,tree) {
      b["hook"]=false
      b["air_jumps"]=0
      b["space_fresh"]=false
      b["flip"]=0.0 b["roll_queue"]=0.0
      glider.takeoff(b,water_launch)
      glider.latch_keys(b,input)
      b["jump"]=0.0
      glider.fly(b,q,tree,input,elapsed)
      return
   }
   def bool roll=input.get("key_z",false)
   b["roll_press"]=roll && !b.get("roll_held",false)
   b["roll_held"]=roll
   ;; Ctrl is held. Only prone has a tap latch. A scripted stoop never
   ;; counts as a crouch press and cannot start a slide.
   def bool crawl_key=input.get("key_c",false),ctrl=input.get("key_ctrl",false)
   b["ctrl"]=ctrl
   if crawl_key && !b.get("crawl_down",false) {
      b["crawl_time"]=0.0 b["crawl_was"]=b.get("crawl_latch",false) b["crawl_latch"]=false
   }
   if crawl_key { b["crawl_time"]=float(b.get("crawl_time",0.0))+low(1.0,elapsed) }
   elif b.get("crawl_down",false) && float(b["crawl_time"])<0.22 && !b.get("crawl_was",false) { b["crawl_latch"]=true }
   b["crawl_down"]=crawl_key
   if float(b["jump"])>0.0 || roll || ctrl || (input.get("key_shift",false) && !crawl_key) {
      if b.get("crawl_latch",false) && !roll { b["jump"]=0.0 }
      b["crawl_latch"]=false
   }
   def bool crawl=crawl_key || b.get("crawl_latch",false)
   def bool duck=ctrl || b.get("stoop",false)
   mut f64 side=0.0,forward=0.0
   if input.get("key_d",false) { side+=1.0 }
   if input.get("key_a",false) { side-=1.0 }
   if input.get("key_w",false) { forward+=1.0 }
   if input.get("key_s",false) { forward-=1.0 }
   if side==0.0 && forward==0.0 {
      def f64 sx=float(input.get("move_x",0.0)),sy=float(input.get("move_y",0.0))
      def f64 magnitude=sqrt(sx*sx+sy*sy)
      if magnitude>0.14 {
         def f64 gain=low(1.0,(magnitude-0.14)/0.86)/magnitude
         side=sx*gain forward=sy*gain
      }
   }
   if b["roll_press"] {
      b["flip_want"]=forward< -0.25 ? 1.0 : (abs(side)>0.25 && abs(side)>forward ? (side<0.0 ? 2.0 : 3.0) : 0.0)
   }
   def f64 norm=1.0/high(1.0,sqrt(side*side+forward*forward))
   def f64 sx=sin(yaw*rad)*norm,cz=cos(yaw*rad)*norm
   def f64 duration=low(0.1,elapsed)
   ;; Acceleration sources stack before substepping. Platform transport
   ;; is swept separately so it never advances the player's stride phase.
   mut f64 fx=float(input.get("force_x",0.0)),fy=float(input.get("force_y",0.0)),fz=float(input.get("force_z",0.0))
   for force in input.get("accelerations",[]) {
      if is_list(force) && force.len==3 {
         fx+=float(force[0]) fy+=float(force[1]) fz+=float(force[2])
      }
   }
   b["force_x"]=fx b["force_y"]=fy b["force_z"]=fz
   def carrier=input.get("support_velocity",[])
   if b["ground"] && float(b["mantle"])==0.0 && is_list(carrier) && carrier.len==3 {
      def f64 vx=float(carrier[0]),vy=float(carrier[1]),vz=float(carrier[2])
      cast.slide(q,tree,b["x"],b["y"],b["z"],vx*duration,vy*duration,vz*duration,0.18,float(b.get("height",1.42)))
      b["x"]=cast.position(q,0) b["y"]=cast.position(q,1) b["z"]=cast.position(q,2)
      if float(b["jump"])>0.0 && !b["low"] && !b["duck"] {
         b["vx"]=float(b["vx"])+vx
         b["vz"]=float(b["vz"])+vz
      }
   }
   b["swim_speed"]=low(2.0,high(0.5,float(input.get("swim_speed",1.0))))
   b["wall_limit"]=low(3.0,high(0.5,float(input.get("wall_limit",WALL_RUN))))
   b["traction"]=input.get("traction",1.0)
   def int n=1+int(duration*120.0-0.000001)
   def f64 lean=b.get("on_rope",false) ? 0.0 : low(1.0,high(-1.0,rope_axis))
   ;; With no keys held, a pickup may steer the walk toward what it reaches for.
   mut f64 wish_x=forward*sx+side*cz,wish_z=side*sx-forward*cz
   def list steer=b.get("approach",[])
   if steer.len==3 && wish_x*wish_x+wish_z*wish_z<0.01 {
      wish_x=float(steer[0])*float(steer[2]) wish_z=float(steer[1])*float(steer[2])
   }
   if !b.get("on_bar",false) && !b.get("on_beam",false) { _dash(b,input,sx,cz,norm,forward,side) }
   for i in range(n) {
      _step(b,q,tree,duration/float(n),wish_x,wish_z,
         input.get("key_shift",false),input.get("aim",false),lean,crawl,duck)
   }
   b["hook_weight"]=_approach(float(b.get("hook_weight",0.0)),b.get("hook",false) ? 1.0 : 0.0,18.0,duration)
   _support(b,q,tree,duration)
}

;; Double-tap W, A, S or D: dash that way. Once per jump in the air, 0.7 s
;; between dashes, never while prone, rolling, climbing, swimming or flying.
fn _dash(dict b,dict input,f64 sx,f64 cz,f64 norm,f64 wish_fwd=0.0,f64 wish_side=0.0) {
   def f64 now=float(b["clock"])
   mut f64 fwd=0.0,side=0.0
   ;; The pad's "dash" (a double click of L3) goes where the stick points,
   ;; straight ahead with the stick at rest.
   def bool pad=input.get("dash",false)
   if pad && !b.get("dash_held_pad",false) {
      def f64 m=sqrt(wish_fwd*wish_fwd+wish_side*wish_side)
      if m>0.2 { fwd=wish_fwd/m side=wish_side/m } else { fwd=1.0 }
   }
   b["dash_held_pad"]=pad
   for k in [["key_w",1.0,0.0],["key_s",-1.0,0.0],["key_d",0.0,1.0],["key_a",0.0,-1.0]] {
      def str key=to_str(k[0])
      def bool down=input.get(key,false)
      def str held="dash_held_"+key,at="dash_tap_"+key
      if down && !b.get(held,false) {
         if now-float(b.get(at,-9.0))<0.26 { fwd=float(k[1]) side=float(k[2]) b[at]= -9.0 }
         else { b[at]=now }
      }
      b[held]=down
   }
   if fwd==0.0 && side==0.0 { return }
   if b["ground"] { b["air_dash"]=false }
   if now<float(b.get("dash_ready",0.0)) || float(b["roll"])>0.0 || float(b["prone"])>0.5 || b["low"] ||
   b.get("on_ladder",false) || b.get("swimming",false) || b.get("wings",false) || float(b["mantle"])>0.0 ||
   float(b.get("wall",0.0))!=0.0 || (!b["ground"] && b.get("air_dash",false)) { return }
   ;; sx, cz carry the input normaliser; undo it for a unit direction.
   def f64 s=sx/norm,c=cz/norm
   b["burst_x"]=fwd*s+side*c b["burst_z"]=side*s-fwd*c
   b["burst"]=0.20 b["dash_ready"]=now+0.7
   if !b["ground"] { b["air_dash"]=true }
   b["dashes"]=int(b.get("dashes",0))+1
   if _step_trace { print("[dash]",pad ? "pad" : "keys","fwd",fwd,"side",side,"at",b["x"],b["z"]) }
}

;; The pose and camera use the same swimming posture. It follows eased
;; speed and depth, never an animation sample or the previous rendered pose.
fn swim_frame(dict b) list {
   def f64 w=low(1.0,high(0.0,float(b.get("swim",0.0))))
   def f64 going=low(1.0,high(0.0,float(b.get("crest",0.0))))
   def f64 deep=low(1.0,high(0.0,(float(b.get("water_depth",0.0))-1.42)/0.35))
   def f64 under=deep*deep*(3.0-2.0*deep)
   def f64 climb=low(30.0,high(-30.0,float(b["vy"])*12.0))*under
   [(10.0+66.0*going-climb*going)*w,
      5.0*sin(float(b.get("stroke",0.0))*6.28318530718)*going*(1.0-under)*w,
      0.25*going*(1.0-under)*w]
}

;; The character's own eye: where the first-person camera sits, with no
;; boom, sweep or side effects. Both views hang the weapon from it, so the
;; body pose is the same whichever camera is live.
fn head_eye(dict b) list {
   def f64 drop=1.2*float(b["prone"])+0.62*float(b["crouch"])+float(b.get("roll_dip",0.0))
   def f64 aim=float(b["aim"]),yaw=float(b["yaw"])*rad
   def f64 side=0.38*float(b["lean"])-0.025*float(b["sway"])
   def f64 bob_scale=1.0-0.50*float(b["crouch"])-0.75*float(b["prone"])
   def f64 swim=float(b.get("swim",0.0))
   def f64 bob=0.006*swim*sin(float(b.get("stroke",0.0))*12.566370614)+0.016*bob_scale*sin(float(b["phase"])*12.566370614)*(1.0-aim)*float(b["stride"])*(1.0-swim)
   def f64 height=float(b.get("eye_height",1.42)),hips=float(b.get("hip_height",0.69))
   def frame=swim_frame(b)
   def f64 swimming_drop=(height-hips)*(1.0-cos(float(frame[0])*rad))-float(frame[2])
   mut f64 dy=bob-0.06*abs(float(b["lean"]))-float(b.get("stair",0.0))-0.20*float(b.get("dip",0.0))+0.045*float(b["kick"])
   def f64 breath=float(b.get("breath_amp",0.0))
   if breath>0.0 { dy+=breath*(1.0+1.5*float(b.get("puff",0.0)))*high(0.0,1.0-2.0*float(b["stride"]))*(1.0-0.6*aim)*sin(float(b.get("breathe",0.0))*6.283185307) }
   [float(b["x"])+side*cos(yaw),float(b["y"])+height-drop+dy-swimming_drop,float(b["z"])+side*sin(yaw)]
}

fn view(dict b,ptr q,ptr tree,int shoulder) list {
   def f64 drop=1.2*float(b["prone"])+0.62*float(b["crouch"])+float(b.get("roll_dip",0.0))
   def f64 x=float(b["x"]),y=float(b["y"])+float(b.get("eye_height",1.42))-drop,z=float(b["z"])
   def f64 aim=float(b["aim"]),yaw=float(b["yaw"])*rad,pitch=float(b["pitch"])*rad
   ;; Use a short independent sweep for the hands. A wall behind the camera
   ;; may shorten the boom without pulling the arms back from a clear target.
   mut f64 reach=0.48
   def f64 cp=cos(pitch)
   if (aim>0.001 || b.get("armed",false)) && cast.sphere(q,tree,x,y-0.18,z,0.64*sin(yaw)*cp,0.64*sin(pitch),-0.64*cos(yaw)*cp,0.13) {
      reach=low(0.48,high(0.16,0.64*cast.fraction(q)-0.055))
   }
   ;; Retract immediately. Ease back out when the sweep clears an edge.
   def f64 now=float(b["clock"])
   def f64 dt=now-float(b.get("reach_time",now))
   if b.get("armed",false) && dt>=0.0 && dt<0.25 {
      def f64 last=float(b.get("reach",reach))
      reach=reach-high(0.0,reach-last)*exp(-21.0*dt)
   }
   b["reach_time"]=now
   b["reach"]=reach
   ;; Shoulder 2 is the front view: the boom points ahead of the face.
   def f64 distance=shoulder==0 ? 0.0 : (shoulder==2 ? -2.3 : 2.85-1.42*aim)
   def f64 side=shoulder==2 ? 0.0 : float(shoulder)*(0.48-0.12*aim)
   def eye=head_eye(b)
   mut f64 dx=(shoulder==2 ? 0.0 : float(eye[0])-x)+side*cos(yaw)-distance*sin(yaw)*cos(pitch)
   mut f64 dy=float(eye[1])-y+distance*(0.09-sin(pitch))
   mut f64 dz=(shoulder==2 ? 0.0 : float(eye[2])-z)+side*sin(yaw)+distance*cos(yaw)*cos(pitch)
   if _side_cam && shoulder==2 {
      ;; Right (cos yaw, sin yaw) turned toward the front (sin yaw, -cos yaw).
      dx=_side_dist*(cos(yaw)*cos(_side_angle)+sin(yaw)*sin(_side_angle))
      dz=_side_dist*(sin(yaw)*cos(_side_angle)-cos(yaw)*sin(_side_angle))
   }
   if _step_trace { print("[view] breathe",float(b.get("breathe",0.0)),"puff",float(b.get("puff",0.0)),"eye dy",dy) }
   ;; Flying from behind: pull back, centre and rise over the back along
   ;; the glider's own up, so the way ahead fills the screen.
   def f64 fw=shoulder==1 ? float(b.get("fly_w",0.0)) : 0.0
   if fw>0.0 {
      def up=glider.up_of(b)
      def f64 far=1.5*fw,lift=0.6*fw
      dx=dx*(1.0-fw)-(distance+far)*sin(yaw)*cos(pitch)*fw+float(up[0])*lift
      dy=dy*(1.0-fw)+(distance+far)*(-sin(pitch))*fw+float(up[1])*lift
      dz=dz*(1.0-fw)+(distance+far)*cos(yaw)*cos(pitch)*fw+float(up[2])*lift
   }
   mut f64 t=1.0
   if cast.sphere(q,tree,x,y,z,dx,dy,dz,0.115) { t=high(0.0,cast.fraction(q)-0.01) }
   ;; A shortening boom must respond immediately to obstruction. Smooth
   ;; only the outward travel so a sweep can never put the lens past a wall.
   if shoulder!=0 && dt>0.0 && dt<0.25 && float(b.get("boom",0.0))*distance>0.0 {
      def f64 last=float(b["boom"])/distance
      t-=high(0.0,t-last)*exp(-12.0*dt)
   }
   b["boom"]=distance*t
   [x+dx*t,y+dy*t,z+dz*t]
}
