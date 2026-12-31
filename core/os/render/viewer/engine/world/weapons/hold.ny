;; How a gun is held: carry, aim, recoil, the way it clears walls and the body,
;; and the poses for flying, climbing and inspecting it.
module core.os.render.viewer.engine.world.weapons.hold(recoil_kick, stock_seat, FP_DOWN_FROM, chase, carry_motion, receiver, blend_frame, spine_now, flight_turn, flight_receiver, weapon_origin, outside_body, weapon_hit, clear_walls, idle, pouch, BASH, inspect_pose, climbing, stand_off, along_line, face_point)
use core
use core.os.render.viewer.engine.world.exhibits.sandbox as lab
use core.os.render.viewer.engine.world.weapons.attachments as attach
use core.common as cmn
use core.os.render.viewer.engine.world.parts.doors as doors
use core.os.render.viewer.engine.world.player.practice as practice
use core.math (sin,cos,sqrt,abs,exp,atan2)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.math.physics.controller as controller
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qbetween,qrotate,qslerp)
use core.os.render.viewer.engine.world.weapons.loose as loose
use core.os.render.viewer.engine.world.weapons.service as service
use core.os.render.viewer.play.player.rig.carry as carry
use core.os.render.viewer.engine.world.weapons.muzzle as muzzle

fn recoil_kick(dict d,int tool,f64 dt,bool shot) f64 {
   def f64 duration=tool==attach.SMG ? 0.155 : tool==3 ? 0.54 : tool==0 ? 0.32 : (tool==1 ? 0.165 : 0.36)
   def f64 t=shot ? 0.0 : low(1.0,float(d.get("recoil_phase",1.0))+dt/duration)
   if shot { d["residual"]=float(d.get("travel",0.0)) }
   d["recoil_phase"]=t
   if t>=1.0 { d["travel"]=0.0 return 0.0 }
   ;; A sprung mass struck at t=0. It peaks at `rise` seconds, passes the
   ;; rest point by four percent and is still before the next shot.
   def f64 rise=tool==attach.SMG ? 0.016 : tool==3 ? 0.042 : tool==0 ? 0.034 : (tool==1 ? 0.017 : 0.030)
   def f64 beat=0.767/rise,age=t*duration
   def f64 sampled=3.20*exp(-1.0375*beat*age)*sin(beat*age)
   def f64 recoil=low(1.16,sampled+float(d.get("residual",0.0))*high(0.0,1.0-4.0*t))
   d["travel"]=recoil
   recoil
}

;; Convert the source glove contacts to the rigid player palm. Keep the
;; authored magazine path during service. Cache the neutral grip per tool.
fn stock_seat(list source,int tool,f64 weight) list {
   if source.len<18 || weight<=0.0 { return source }
   mut list hand=[]
   for value in source { hand=hand.append(value) }
   def bool pistol=tool==0
   hand[0]=float(hand[0])+(pistol ? -0.009 : 0.012)*weight
   hand[1]=float(hand[1])-(pistol ? 0.001 : 0.040)*weight
   hand[2]=float(hand[2])+(pistol ? 0.019 : (tool==1 ? -0.026 : -0.086))*weight
   hand[3]=float(hand[3])+(pistol ? 0.045 : 0.009)*weight
   hand[4]=float(hand[4])+(pistol ? 0.031 : 0.018)*weight
   ;; The forefinger pad sits ahead of the wrist. Seat the palm behind
   ;; the trigger guard and cant the fingers inward around the grip.
   hand[6]=float(hand[6])+(pistol ? 0.017 : 0.009)*weight
   hand[7]=float(hand[7])-(pistol ? 0.004 : 0.008)*weight
   hand[8]=float(hand[8])-(pistol ? 0.014 : 0.023)*weight
   hand[9]=float(hand[9])-(pistol ? 0.042 : 0.034)*weight
   ;; A rigid hand cannot wrap a handguard from the side. Carry it from
   ;; below: wrist under the barrel in line with the forearm, palm up.
   if !pistol {
      def f64 ahead=tool==1 ? 0.075 : 0.105
      def list under=[-0.020,-0.092,ahead,0.020,0.036,0.076]
      def list across=[-0.044,0.026,0.004]
      for i in range(6) { hand[i]=float(hand[i])+(float(under[i])-float(hand[i]))*weight }
      for i in range(3) { hand[12+i]=float(hand[12+i])+(float(across[i])-float(hand[12+i]))*weight }
   }
   hand
}

;; One receiver frame drives the mesh, the grip targets and the muzzle.
;; The view ray stays level when the receiver rolls during a reload.
mut any _tunes=0

fn _tune(str k) f64 {
   if !is_dict(_tunes) { _tunes=dict(8) }
   if !_tunes.contains(k) { _tunes[k]=float(cmn.env_int_clamped(k,0,-400,400))/1000.0 }
   float(_tunes[k])
}

;; First-person hold looking at the floor: it starts to settle at
;; FP_DOWN_FROM (sine of the look-down angle, about 53 degrees) and ends
;; FP_DOWN_BELOW under the lens and FP_DOWN_AHEAD in front of it, in view
;; and within reach of a body that stands back of the lens to keep the
;; chest out of view (gait `_contacts`, FP_BACK_ARMED). The muzzle points at
;; most FP_DOWN_MUZZLE (radians, 72 degrees) below the horizon; face_point
;; turns it the rest of the way, onto the point under the crosshair.
def f64 FP_DOWN_FROM=0.80
def f64 FP_DOWN_AHEAD=0.0
def f64 FP_DOWN_BELOW=0.48
def f64 FP_DOWN_MUZZLE=1.25

;; Exact critical damping for a constant target over one frame. Keep the
;; velocity as well as the position so reversing a turn never snaps the rig.
fn chase(dict d,str key,str speed,f64 target,f64 rate,f64 dt) f64 {
   def f64 x=float(d.get(key,target))-target
   def f64 v=float(d.get(speed,0.0))
   def f64 t=low(0.25,high(0.0,dt)),e=exp(-rate*t),c=v+rate*x
   d[speed]=(v-rate*c*t)*e
   def f64 result=target+(x+c*t)*e
   d[key]=result
   result
}

fn carry_motion(dict d,dict b,f64 dt) {
   def f64 phase=float(b["phase"])*6.283185307
   def f64 stride=low(1.0,high(0.0,float(b["stride"])))
   ;; Filter the periodic signals, not the wrapped phase. Both hands, the
   ;; sights and the mesh read the same frame before clearance and arm IK.
   _=chase(d,"step_side","step_side_v",stride*sin(phase),43.0,dt)
   _=chase(d,"step_up","step_up_v",stride*cos(2.0*phase),54.0,dt)
   _=chase(d,"carry_dash","carry_dash_v",float(b.get("dash",0.0)),36.0,dt)
   _=chase(d,"carry_hot","carry_hot_v",float(d.get("hot",0.0)),42.0,dt)
}

fn receiver(dict d,dict b,int i,bool local,bool shoulder) list {
   def f64 ready=low(1.0,high(0.0,float(d.get("carry_hot",d.get("hot",0.0)))))
   mut list f=d["forward"]
   def r=d["right"]
   ;; Seen from outside, a rested weapon stops following the view 30
   ;; degrees above the horizon: looking straight up (the front camera
   ;; raised over the head) held the pistol out at arm's length pointing
   ;; at the sky, a crumpled knot of arms from above. Aiming or firing
   ;; still brings the muzzle onto the view.
   if shoulder {
      def f64 follow=high(float(b["aim"]),ready)
      def f64 cap=0.5+0.5*follow*follow*(3.0-2.0*follow)
      def f64 fy=float(f[1])
      def f64 flat=sqrt(float(f[0])*float(f[0])+float(f[2])*float(f[2]))
      if fy>cap && flat>0.0001 {
         def f64 k=sqrt(1.0-cap*cap)/flat
         f=[float(f[0])*k,cap,float(f[2])*k]
      }
   }
   def u=vec.vcross(r,f)
   ;; `busy` brings the weapon into the workspace for a magazine change.
   def f64 busy=float(d.get("work",0.0))
   def f64 drop_kick=float(d.get("reload_drop",0.0))
   def f64 rechamber=float(d.get("rechamber",0.0))
   def f64 rack=float(d.get("handle",0.0))
   def f64 jolt=float(d.get("jolt",0.0)),wind=service.smooth(float(d.get("wind",0.0)))
   def f64 lower=float(b.get("lower",0.0))
   def f64 ads=float(b["aim"])
   def f64 draw=float(d.get("draw",0.0))
   def f64 ease=draw*draw*(3.0-2.0*draw)
   def f64 aim=ads*ads*(3.0-2.0*ads)*(1.0-busy)*(1.0-ease)
   ;; Bracing both elbows absorbs stock travel. Keep some recoil while
   ;; crawling and ease the support away as the player rises.
   def f64 brace=service.smooth(float(b.get("prone",0.0)))*(1.0-0.60*low(1.0,float(b["stride"])))
   def f64 wall=abs(float(b.get("bank",0.0)))*(1.0-aim)*(1.0-busy)
   def f64 beat=6.283185307*float(b.get("wall_cycle",0.0))
   def f64 kick=(1.0-0.36*brace)*float(d.get("travel",0.0))*(i==0 ? 0.83 : (i==1 ? 0.45 : 1.0))*(1.0-0.55*aim)
   ;; Sprint carry: rifles drop across the chest, the pistol tucks to high
   ;; ready. Firing, aiming and reloading all bring the sights back.
   def f64 dash=low(1.0,high(0.0,float(d.get("carry_dash",b.get("dash",0.0)))))
   def f64 carry=dash*dash*(3.0-2.0*dash)*(1.0-aim)*(1.0-busy)*(1.0-ready)
   ;; The hands trace a figure of eight against the stride.
   def f64 stride=float(b["stride"])*(1.0-aim)*(1.0+1.1*carry)
   def f64 weight=(1.0-0.66*brace)*(1.0-aim)*(1.0+1.1*carry)*(1.0-0.7*busy)
   def f64 gait=float(d.get("step_side",sin(float(b["phase"])*6.283185307)*float(b["stride"])))*weight
   def f64 bounce=float(d.get("step_up",cos(float(b["phase"])*12.566370614)*float(b["stride"])))*weight
   ;; Mass of the receiver: it trails the view and settles behind it.
   def f64 drag=(1.0-aim)*(1.0-0.52*brace)
   def f64 trail=float(d.get("lag_yaw",0.0))*drag,rise=float(d.get("lag_pitch",0.0))*drag
   def f64 airborne=float(d.get("air_weight",0.0))*drag*(1.0-busy)*(1.0-ease)
   def f64 vertical=low(1.0,high(-1.0,float(d.get("vy_ease",float(b["vy"])))/5.25))
   ;; Breathing (controller `breathe`): standing, the weapon rises and dips
   ;; a few millimetres and its muzzle nods with it, more when winded. Not
   ;; in the sights, so aiming stays registered.
   def f64 breath=(1.0-0.6*brace)*sin(float(b.get("breathe",0.0))*6.283185307)*(1.0-aim)*high(0.0,1.0-2.0*float(b["stride"]))*(1.0+1.5*float(b.get("puff",0.0)))
   ;; Quick melee: the receiver drives forward and in, cants and noses down.
   def f64 shove=_bash_push(d)
   ;; The third-person stock stays against the firing shoulder. Only
   ;; the first-person projection centers the sights on the optical axis.
   def f64 stock=shoulder ? (i==0 ? 0.010 : 0.112) : 0.0
   def f64 side= -0.038*wall*float(b.get("bank",0.0))+0.009*wall*sin(beat)+stock*aim+((i==0 ? 0.082 : 0.146)+(shoulder ? _tune(i==0 ? "NY_TUNE_PSIDE" : "NY_TUNE_RSIDE") : 0.0)-0.012*trail)*(1.0-aim)+0.008*gait-0.037*busy-(shoulder ? (i==0 ? 0.095 : 0.175) : (i==0 ? 0.052 : 0.098))*carry
   ;; The fitted optic sets the first-person aiming axis (attachments.ny).
   def int kind=attach.optic_kind(d,i)
   def f64 sight=kind>=2 ? attach.sight_height(d,i) : shoulder ? (i==0 ? 0.074 : 0.102) : local ? attach.sight_height(d,i) : 0.044
   ;; Ease the receiver toward eye level before it crosses the sternum.
   ;; Keep the ADS axis fixed and use the same frame for mesh and both wrists.
   def f64 look=shoulder ? 0.0 : low(1.0,high(0.0,(-float(b["pitch"])-28.0)/50.0))
   ;; Seen from outside, a rested weapon hangs at the lower ribs with the
   ;; elbows down. Firing lifts it to the shoulder.
   ;; In flight the body lies under the view, so lifting to the shoulder
   ;; drove the rifle up into the chest on every shot (pose matrix
   ;; 15-flight-gun: TORSO and POP at the shot): it stays at rest there.
   def f64 hot=ready*(1.0-low(1.0,high(0.0,float(b.get("fly_w",0.0)))))
   def f64 rest=shoulder ? (1.0-hot)*(1.0-busy) : 0.0
   ;; Let the elbows settle at rest. Fade the extra drop before the
   ;; muzzle nears the floor or the hands take a sprint or flight pose.
   def f64 relax=rest*(1.0-carry)*(1.0-service.smooth(float(b.get("prone",0.0))))*
   (1.0-low(1.0,float(b.get("fly_w",0.0))))*(1.0-service.smooth(abs(float(f[1]))))
   def f64 low_tune=shoulder ? _tune(i==0 ? "NY_TUNE_PLOW" : "NY_TUNE_RLOW") : 0.0
   def f64 low_ready=low_tune+(i==0 ? 0.030 : 0.035)*relax+(shoulder ? (i==0 ? 0.179 : 0.197)+(i==0 ? 0.120 : 0.110)*rest : (i==0 ? 0.085 : 0.161))-0.055*look*look*(3.0-2.0*look)
   def f64 lift=0.055*brace*(1.0-aim)+wall*(0.024-0.009*cos(beat*2.0))+0.42*jolt+0.10*wind-0.024*airborne-0.014*airborne*vertical-low_ready+(low_ready-sight)*aim+0.007*kick-0.17*(lower-busy)+0.052*busy-0.16*ease-0.006*bounce-0.012*rise-0.062*(1.0-aim)*float(d.get("land_ease",float(b["land"])))-(shoulder ? (i==0 ? 0.13 : 0.20) : (i==0 ? 0.070 : 0.105))*carry+0.004*breath
   ;; The pistol is pushed out to almost straight arms when aimed (an
   ;; isosceles hold, 0.53 m), so the hands frame the sights instead of
   ;; filling the view.
   ;; Seen from outside an aimed rifle draws back until the stock meets the
   ;; firing shoulder (it hung about 8 cm in front of it).
   ;; A rested one keeps that contact too.
   def f64 flat_look=sqrt(float(f[0])*float(f[0])+float(f[2])*float(f[2]))
   def f64 depression=atan2(-float(f[1]),flat_look)
   def f64 mount=(shoulder && i!=0 ? (i==1 ? 0.677 : 0.698)-0.15*high(aim,rest) : (i==0 ? 1.02+0.09*aim-(shoulder ? 0.24*rest*(1.0-aim) : 0.0) : (i==1 ? 0.84 : 0.805)))+(shoulder ? _tune(i==0 ? "NY_TUNE_PMOUNT" : "NY_TUNE_RMOUNT")*(1.0-aim) : 0.0)
   ;; Walking, the trunk counter-rotates against the stride and swept the
   ;; pistol's support forearm across the chest (pose matrix
   ;; 32-pistol-walk: TORSO 70 of 206 frames): the pistol rides further out.
   def f64 reach= -0.17*wind+float(b["reach"])*mount-0.046*kick-0.038*busy-0.020*rack-(shoulder ? (i==0 ? 0.02 : -0.035) : (i==0 ? 0.085 : 0.060))*carry+(i==0 ? 0.08 : 0.0)*stride
   ;; Looking at the floor in first person the hold settles under the lens
   ;; (below) and the muzzle stops FP_DOWN_MUZZLE below the horizon, where
   ;; face_point takes over. Stopped at 40 degrees it lay across the view
   ;; and pointed metres past the crosshair.
   def f64 settle=shoulder ? 0.0 : service.smooth((high(0.0,-float(f[1]))-FP_DOWN_FROM)/(1.0-FP_DOWN_FROM))*(1.0-aim)
   ;; A low-ready pistol pivots in both hands. Keep the receiver
   ;; clear of the support wrist until the sights are raised.
   def f64 low_pistol=i==0 ? (1.0-aim)*(1.0-hot)*(1.0-busy) : 0.0
   ;; Seen from outside, a rested rifle stays at low ready when the view
   ;; drops to the floor. Pointed straight down it folded the firing wrist
   ;; or threw that elbow up to the shoulder.
   def f64 muzzle_up=i==0 ? high(0.0,depression-(shoulder ? 0.05 : 0.31+0.94*settle))*low_pistol : (shoulder ? (1.0-aim)*(1.0-hot)*(1.0-busy)*high(0.0,depression-0.38) : settle*high(0.0,depression-FP_DOWN_MUZZLE))
   ;; Low ready: the stock stays in the shoulder and the muzzle drops. A
   ;; view that already looks down needs less of it.
   def f64 droop=(i==0 ? 0.24 : 0.34)*(1.0-0.75*low(1.0,high(0.0,depression/0.6)))
   def f64 pitch=1.6*jolt+0.75*wind-airborne*(0.055+0.048*vertical)+(i==0 ? 0.149 : 0.092)*kick+0.21*busy+0.045*drop_kick+0.065*rack-0.35*ease-0.26*(lower-busy)-0.045*rise-(droop*rest+0.035*relax)*(1.0-aim)+(i==0 ? (shoulder ? -0.30 : 0.62) : -0.40)*carry+0.018*bounce*carry+0.008*breath-0.12*shove+muzzle_up
   def f64 lean=float(b["lean"])
   ;; Crouching cants the weapon in a little, unless aiming down sights.
   ;; In the sights it leans with the head: the reticle stays upright in view.
   def f64 cant=lean*(0.17-0.083*aim)+(shoulder ? 0.0 : 0.11*float(b["crouch"])*(1.0-aim))
   def f64 tilt=(shoulder ? 0.06 : 0.38)*low_pistol*service.smooth((depression-0.32)/0.56)+0.35*shove-cant-0.018*kick-0.52*busy-0.085*drop_kick+0.14*rechamber+0.10*rack-0.095*drag*float(b.get("bank",0.0))-0.05*trail+0.012*gait+(i==0 ? -0.10 : 0.30)*carry
   ;; Swing the muzzle about the view's up axis, then pitch and roll it.
   def f64 swing= -0.055*trail+0.010*gait-(i==0 ? (shoulder ? 0.34 : 0.10) : 0.72)*carry
   def level=muzzle.along(vec.vscale(f,cos(swing)),r,sin(swing))
   def across=vec.vcross(level,u)
   def ahead=muzzle.along(vec.vscale(level,cos(pitch)),u,sin(pitch))
   def right=muzzle.along(vec.vscale(across,cos(tilt)),vec.vcross(across,ahead),sin(tilt))
   def up=vec.vcross(right,ahead)
   mut list p=muzzle.along(muzzle.along(muzzle.along(d["origin"],r,side-0.05*shove),u,lift+0.02*shove),f,reach+0.17*shove)
   ;; Set the ocular at the same eye relief for every stock and reach.
   ;; Only correct the resting mount, so recoil and obstruction still move
   ;; the lens. During a reload both hands follow the lowered receiver.
   if !shoulder && kind>=2 {
      def f64 focus=service.smooth(float(b.get("optic",0.0)))*aim
      def f64 seat=attach.EYE_RELIEF-attach.OCULAR_AHEAD-attach.scope_ahead(i)
      p=practice.lens_view() ? muzzle.along(p,f,(seat-float(b["reach"])*mount)*focus) : muzzle.along(p,u,-0.07*focus)
   }
   ;; Rifles behind irons or a reflex sight come back into a cheek weld:
   ;; at the hip reach the eye sat ahead of the butt and the stock filled
   ;; the lower half of the view with the sight window a speck past it.
   if !shoulder && kind<2 && i>=1 && attach.is_gun(i) {
      p=muzzle.along(p,f,(attach.cheek(i)-float(b["reach"])*mount)*aim)
   }
   ;; Offset the receiver, not the lens, when the rail is off centre.
   if !shoulder && local { p=muzzle.along(p,right,-attach.bore_side(i)*aim) }
   ;; Counter the sight offset when canting so ADS stays registered.
   p=muzzle.along(p,r,-sight*aim*sin(cant))
   p=muzzle.along(p,u,sight*aim*(1.0-cos(cant)))
   if shoulder {
      ;; Pitch about the shoulder, not the eye. A camera-local drop
      ;; becomes a displacement into the ribs when looking at the floor.
      ;; Move the mount with the leaning chest before sweeping the barrel.
      def f64 down=high(0.0,-float(f[1])),upward=high(0.0,float(f[1]))
      def horizontal=[float(r[2]),0.0,-float(r[0])]
      ;; Keep the firing forearm outside the ribs during a steep low
      ;; ready. Ease the offset away as the stock seats for aimed fire.
      def f64 clearance=i==0 ? 0.0 : 0.065*down*down*(1.0-aim)
      p=muzzle.along(p,horizontal,down*(0.26+clearance-lift)+0.04*upward)
      p=muzzle.along(p,[0.0,1.0,0.0],-0.14*upward)
      if i==0 && down>0.0 {
         ;; Support the low-ready pistol from the shoulders. Looking
         ;; down should not pull the hands all the way to the belt.
         def relaxed=muzzle.along(muzzle.along(muzzle.along(d["origin"],r,side),horizontal,reach),[0.0,1.0,0.0],lift)
         p=muzzle.along(p,vec.vsub(relaxed,p),service.smooth(down/0.28)*low_pistol)
      }
   } else {
      ;; First person hangs the weapon from the eye along the view. Looking
      ;; at the floor the view's up axis turns horizontal, so the low-ready
      ;; drop pulled the weapon back under the eye; clearing the chest then
      ;; lifted it to eye height, where the forearms filled the lens as open
      ;; tubes and the hands could not wrap the grip. Past FP_DOWN_FROM the
      ;; hold settles on a fixed point under the lens instead (`settle`).
      if settle>0.0 {
         def o=d["origin"]
         def horizontal=[float(r[2]),0.0,-float(r[0])]
         def f64 ahead_now=(float(p[0])-float(o[0]))*float(horizontal[0])+(float(p[2])-float(o[2]))*float(horizontal[2])
         def f64 below_now=float(o[1])-float(p[1])
         p=muzzle.along(p,horizontal,(FP_DOWN_AHEAD-ahead_now)*settle)
         p=muzzle.along(p,[0.0,1.0,0.0],(below_now-FP_DOWN_BELOW)*settle)
      }
   }
   def f64 tuck=float(d.get("tuck",0.0))
   if tuck>0.001 {
      ;; Too close to a wall to point at it. Fold the weapon against the
      ;; chest: muzzle low across the body, or high beside the view.
      def flat=[float(r[2]),0.0,-float(r[0])]
      def f64 w=tuck*tuck*(3.0-2.0*tuck)
      mut list hold=[],nose=[],top=[]
      if shoulder {
         hold=muzzle.along(muzzle.along(muzzle.along(d["origin"],[0.0,1.0,0.0],i==0 ? -0.66 : -0.45),flat,i==0 ? 0.19 : 0.17),r,i==0 ? 0.03 : 0.12)
         nose=vec.vunit(muzzle.along(muzzle.along(vec.vscale(flat,0.22),[0.0,1.0,0.0],i==0 ? -0.95 : -0.52),r,i==0 ? -0.10 : -0.82))
         ;; A rifle lies flat across the belly, its grip hanging down. Top to
         ;; the wall, both hands were between it and the ribs.
         top=i==0 ? flat : muzzle.along([0.0,1.0,0.0],flat,0.30)
      } else {
         hold=muzzle.along(muzzle.along(muzzle.along(d["origin"],f,i==0 ? 0.20 : 0.17),u,i==0 ? -0.17 : -0.20),r,i==0 ? 0.07 : 0.12)
         nose=vec.vunit(muzzle.along(muzzle.along(vec.vscale(f,0.10),u,0.80),r,i==0 ? -0.34 : -0.60))
         top=vec.vscale(f,-1.0)
      }
      p=muzzle.along(p,vec.vsub(hold,p),w)
      def aimed=vec.vunit(muzzle.along(vec.vscale(ahead,1.0-w),nose,w))
      def crown=muzzle.along(vec.vscale(up,1.0-w),top,w)
      def raised=vec.vunit(vec.vsub(crown,vec.vscale(aimed,vec.vdot(crown,aimed))))
      return [p,vec.vunit(vec.vcross(aimed,raised)),raised,aimed]
   }
   if shoulder && d.contains("wrist") && (float(b["roll"])>0.0 || float(b["mantle"])>0.0 || !b.get("tracked",false)) {
      p=muzzle.along(muzzle.along(d["wrist"],up,0.065),ahead,i==0 ? 0.080 : 0.093)
   }
   return [p,right,up,ahead]
}

;; Interpolate orientation as a rotation: opposite axes must not cancel
;; midway through opening or folding the wings.
fn blend_frame(list a,list b,f64 w) list {
   if w<=0.0 { return a }
   if w>=1.0 { return b }
   def p=vec.vmad(a[0],vec.vsub(b[0],a[0]),w)
   def qa=loose.quat(a[1],a[2],vec.vscale(a[3],-1.0))
   def qb=loose.quat(b[1],b[2],vec.vscale(b[3],-1.0))
   def q=qslerp(qa,qb,w)
   [p,qrotate(q,[1.0,0.0,0.0]),qrotate(q,[0.0,1.0,0.0]),qrotate(q,[0.0,0.0,-1.0])]
}

;; Pelvis and chest as the last pose left them (gait `_contacts`), moved by
;; the body's travel since. Read raw, they lag the body by a frame: at
;; flight speed (30 m/s) an uneven frame threw the rifle and both hands
;; 30 cm back for one frame (pose matrix 15-flight-gun POP).
fn spine_now(dict b) list {
   def spine=b.get("spine_at",[])
   if spine.len!=2 { return [] }
   def from=b.get("spine_from",[])
   if from.len!=3 { return spine }
   def moved=[float(b["x"])-float(from[0]),float(b["y"])-float(from[1]),float(b["z"])-float(from[2])]
   [vec.vadd(spine[0],moved),vec.vadd(spine[1],moved)]
}

;; Orientation of the body along the glide, kept while the wings fold.
fn flight_turn(dict b) list {
   if b.get("gliding",false) && b.get("glide_q",[]).len==4 { return b["glide_q"] }
   b.get("flight_pose_q",[])
}

;; The hold in flight: the level hold set on the chest, then turned with the
;; whole body. Built from the view and the world's up it swung half a metre
;; across the lens in a loop and turned over when flying upside down.
fn flight_receiver(dict d,dict b,int i,bool local) list {
   def turn=flight_turn(b),spine=spine_now(b)
   if turn.len!=4 || spine.len!=2 { return [] }
   def list chest=spine[1]
   def was_origin=d["origin"],was_right=d["right"],was_forward=d["forward"],wrist=d.get("wrist",0)
   ;; Raise the resting weapon into the lower third, slightly inboard,
   ;; in the glider frame. Preserve the sight line and both grip sockets.
   def f64 ready=(1.0-service.smooth(float(b["aim"])))*(1.0-float(d.get("work",0.0)))
   d["origin"]=[-0.024*ready,0.16+0.078*ready,-0.42+0.045*ready] d["right"]=[1.0,0.0,0.0] d["forward"]=[0.0,0.0,-1.0]
   if is_list(wrist) { d["wrist"]=qrotate([-float(turn[0]),-float(turn[1]),-float(turn[2]),float(turn[3])],vec.vsub(wrist,chest)) }
   def list level=receiver(d,b,i,local,true)
   d["origin"]=was_origin d["right"]=was_right d["forward"]=was_forward
   if is_list(wrist) { d["wrist"]=wrist }
   [vec.vadd(chest,qrotate(turn,level[0])),qrotate(turn,level[1]),qrotate(turn,level[2]),qrotate(turn,level[3])]
}

;; How far a full left lean carries the mount, with the chest. At the 0.34 m
;; of a right lean the gun crossed the ribs and took both forearms along.
def f64 LEAN_LEFT=0.16

fn weapon_origin(dict b,list eye,list right,list forward,bool shoulder) list {
   def bool eye_pose=b.get("eye_pose",false) && b.get("head_eye",[]).len==3
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   def f64 stand=1.42-1.2*float(b["prone"])-0.62*float(b["crouch"])
   def f64 sag=b.contains("torso") && float(b["prone"])<0.02 ? float(b["torso"])-1.045-(stand-1.42)*0.72 : 0.0
   mut list origin=!shoulder ? (b.get("first_person",false) || !eye_pose ? eye : b["head_eye"]) : muzzle.along([x,y+stand+high(-0.45,low(0.12,sag)),z],right,(float(b["lean"])>0.0 ? 0.34 : LEAN_LEFT)*float(b["lean"]))
   if shoulder && b.contains("stand_off") { origin=vec.vadd(origin,b["stand_off"]) }
   def f64 fly=low(1.0,high(0.0,float(b.get("fly_w",0.0))))
   def spine=spine_now(b)
   if shoulder && (b.get("gliding",false) || fly>0.0) && spine.len==2 {
      def chest=spine[1]
      mut list up=controller.glide_up(b)
      if !b.get("gliding",false) && b.get("flight_pose_q",[]).len==4 { up=qrotate(b["flight_pose_q"],[0.0,1.0,0.0]) }
      ;; Ahead of the chest along the view: lying along the glide, the
      ;; view runs along the body, so a mount on the chest pointed the rifle
      ;; through the head and shoulders (pose matrix 15-flight-gun).
      def mount=muzzle.along(muzzle.along(chest,up,0.16),forward,0.42)
      ;; Eased in with the wings: taking the mount at once when the glide
      ;; began threw both hands at the takeoff (pose matrix POP).
      origin=muzzle.along(origin,vec.vsub(mount,origin),fly)
   }
   def f64 prone=float(b["prone"])
   if shoulder && prone>0.0 && !b.get("gliding",false) {
      def f64 fx=float(forward[0]),fz=float(forward[2])
      def f64 fl=sqrt(fx*fx+fz*fz)
      if fl>0.05 { origin=[float(origin[0])+fx/fl*0.34*prone,float(origin[1]),float(origin[2])+fz/fl*0.34*prone] }
      ;; The lying chest, not a fixed height over the feet: the mount rises
      ;; above it onto the elbows and ahead of it, so an aimed rifle lies
      ;; along the shoulder instead of through the ribs (pose matrix
      ;; 31-prone-rifle: WEAPON/TORSO 56 of 343 frames before).
      if fl>0.05 && spine.len==2 {
         def chest=spine[1]
         def mount=[float(chest[0])+fx/fl*0.30,float(chest[1])+0.20,float(chest[2])+fz/fl*0.30]
         origin=muzzle.along(origin,vec.vsub(mount,origin),prone)
      }
   }
   origin
}

;; Keep a held tool and the hands on it out of the torso: treat the spine
;; from pelvis to chest as a capsule and slide the whole tool out along the
;; deepest overlap. Samples run along the barrel (or blade) from the grip,
;; whose stock end is left alone since it belongs against the shoulder,
;; plus both hand contacts (receiver space, `_grip_arm`): the elbow swivel
;; keeps the hands where the tool puts them, so a hand inside the chest
;; stays there (katana_down wrists 2-8 cm in, pose matrix 2026-12-25).
def f64 BODY_RADIUS=0.155
def f64 HAND_RADIUS=0.035

fn outside_body(list axes,list spine,int tool,list contacts=[]) list {
   if spine.len!=2 || spine[0].len!=3 || spine[1].len!=3 { return axes }
   def f64 barrel=tool==muzzle.KATANA_SLOT ? 0.225 : muzzle.nose(tool,true)
   def a=spine[0],b=spine[1]
   def ab=vec.vsub(b,a)
   def f64 len2=max(1e-6,vec.vdot(ab,ab))
   ;; [offset from the grip point in receiver axes, clearance]
   mut list samples=[]
   for i in range(7) { samples=samples.append([[0.0,0.0,-0.06+(barrel+0.06)*float(i)/6.0],BODY_RADIUS]) }
   if contacts.len>=9 { for k in [0,6] { samples=samples.append([[float(contacts[k]),float(contacts[k+1]),float(contacts[k+2])],BODY_RADIUS+HAND_RADIUS]) } }
   mut list p=axes[0]
   for pass_i in range(2) {
      mut f64 deepest=0.0
      mut list push=[0.0,0.0,0.0]
      for sm in samples {
         def o=sm[0]
         def pt=muzzle.along(muzzle.along(muzzle.along(p,axes[1],float(o[0])),axes[2],float(o[1])),axes[3],float(o[2]))
         def f64 u=max(0.0,min(1.0,vec.vdot(vec.vsub(pt,a),ab)/len2))
         def off=vec.vsub(pt,muzzle.along(a,ab,u))
         def f64 d=sqrt(vec.vdot(off,off))
         if float(sm[1])-d>deepest {
            deepest=float(sm[1])-d
            push=d>1e-4 ? vec.vscale(off,1.0/d) : axes[1]
         }
      }
      if deepest<=0.0 { break }
      p=muzzle.along(p,push,deepest+0.004)
   }
   [p,axes[1],axes[2],axes[3]]
}

fn weapon_hit(dict d,ptr q,ptr tree,list p,list dir,f64 reach,f64 radius) list {
   mut f64 best=reach
   mut list normal=[]
   if cast.sphere(q,tree,p[0],p[1],p[2],dir[0]*reach,dir[1]*reach,dir[2]*reach,radius) {
      best=reach*cast.fraction(q)
      normal=[cast.normal(q,0),cast.normal(q,1),cast.normal(q,2)]
   }
   if d.contains("door_open") {
      def panel=doors.ray(d,p,dir,best,radius)
      if float(panel[0])<best { best=float(panel[0]) normal=panel[1] }
   }
   if d.contains("loose") {
      def prop=lab.clearance(d["loose"],p,dir,best,radius)
      if float(prop[0])<best { return prop }
   }
   [best,normal]
}

;; Sweep overlapping columns from the receiver to the top of the optic.
;; The scope spans -81..122 mm along the rail, and +/-31 mm across it.
;; The overlap covers its corners even halfway between samples. Starting
;; below the housing also catches a low ceiling parallel to the barrel.
fn _clear_optic(dict d,ptr q,ptr tree,list axes,int tool) list {
   def int kind=attach.optic_kind(d,tool)
   if kind==0 { return axes }
   def op=attach.optic_point(tool)
   def bool scope=kind>=2
   def f64 r=scope ? 0.039 : 0.031
   def f64 length=scope ? 0.203 : 0.10
   def f64 back=scope ? attach.scope_ahead(tool)-0.081 : float(op[2])-0.05
   def f64 top=scope ? attach.scope_lift(tool)+0.107 : float(op[1])+0.061
   def int count=scope ? 5 : 3
   def f64 reach=top-0.017
   mut f64 push=0.0
   for i in range(count+1) {
      def start=muzzle.place(axes,[float(op[0]),0.0,back+length*float(i)/float(count)])
      def hit=weapon_hit(d,q,tree,start,axes[2],reach,r)
      if hit[1].len==3 { push=high(push,reach-float(hit[0])+0.002) }
   }
   if push>0.0 { axes[0]=muzzle.along(axes[0],axes[2],-push) }
   axes
}

;; The camera reach test covers the hands. Extend it to the actual muzzle,
;; including yaw, cant and the offset of the receiver from the camera.
fn clear_walls(dict b,ptr q,ptr tree,list eye,list axes,int tool,f64 dt,f64 tuck,dict d,dict weapon) list {
   def f64 barrel=muzzle.nose(tool,true)+attach.length(d,tool)
   ;; A straight eye-to-muzzle chord can miss a jamb next to the stock.
   ;; Sweep to the receiver first, then along the physical barrel.
   ;; A folded weapon hangs below the eye. Swept down from there, the wall
   ;; ahead stopped it half way, at the ribs, muzzle down, and the hands ended
   ;; up inside the chest: sweep out level with it instead.
   def from=[eye[0],float(eye[1])+(float(axes[0][1])-float(eye[1]))*service.smooth(tuck),eye[2]]
   def arm=vec.vsub(axes[0],from)
   if cast.sphere(q,tree,from[0],from[1],from[2],arm[0],arm[1],arm[2],0.067) {
      axes[0]=muzzle.along(from,arm,high(0.0,cast.fraction(q)-0.02))
   }
   ;; Use the real rearmost vertex and the fitted stock's travel.
   def box=weapon.get("hold",{}).get("box",[])
   def str stock=attach.stock(d,tool)
   def f64 tail=box.len==6 ? high(0.0,float(box[5])) : 0.0
   def f64 rear=stock=="Fixed" ? tail : stock=="Collapsed" ? high(0.0,tail-0.06) : low(tail,0.10)
   def forward=axes[3]
   if rear>0.05 {
      def back=weapon_hit(d,q,tree,axes[0],vec.vscale(forward,-1.0),rear,0.045)
      if back[1].len==3 { axes[0]=muzzle.along(axes[0],forward,rear-float(back[0])+0.003) }
   }
   def p=axes[0]
   def hit=weapon_hit(d,q,tree,p,forward,barrel,tuck>0.35 ? 0.04 : 0.045)
   def f64 fraction=float(hit[0])/barrel
   def ray=vec.vscale(forward,barrel)
   if tuck>0.35 {
      ;; A folded weapon keeps its pose. Slide it straight off the surface.
      b["wall_rotation"]=0
      if hit[1].len==3 {
         def n=hit[1]
         def f64 room=high(0.0,-vec.vdot(vec.vsub(p,from),n)-0.155)
         axes[0]=muzzle.along(p,n,low(room,high(0.0,-vec.vdot(ray,n)*(1.0-fraction))+0.01))
      }
      return _clear_optic(d,q,tree,axes,tool)
   }
   mut list rotation=[]
   if hit[1].len==3 {
      def n=hit[1]
      def f64 available= -vec.vdot(ray,n)*fraction-0.015
      ;; Keep the pivot outside the wall. Rotate the barrel onto the clear
      ;; side of the contact plane, maintaining its length and wrist roll.
      def f64 limit=low(1.0,high(0.0,available/barrel))
      def f64 into= -vec.vdot(forward,n)
      if available<0.0 { axes[0]=muzzle.along(p,n,-available) }
      if into>limit {
         mut list tangent=muzzle.along(forward,n,into)
         ;; A head-on wall needs a stable bend plane. Bias progressively
         ;; toward low ready to avoid a sudden switch near normal incidence.
         def f64 bias=low(1.0,high(0.0,(into-0.82)/0.16))
         if bias>0.0 {
            def low_ready=muzzle.along(vec.vscale(axes[2],-1.0),n,vec.vdot(axes[2],n))
            tangent=muzzle.along(tangent,low_ready,bias*bias)
            if vec.vdot(tangent,tangent)<0.000001 { tangent=low_ready }
         }
         if vec.vdot(tangent,tangent)>0.000001 {
            def clear=muzzle.along(vec.vscale(vec.vunit(tangent),sqrt(high(0.0,1.0-limit*limit))),n,-limit)
            ;; A ledge too low for the chest sweep gives no warning: the barrel
            ;; that met it swung both arms 37 cm in one frame. Ease that one.
            def last=b.get("wall_rotation",0)
            def f64 quick=float(d.get("crowd",0.0))>0.0 ? 1.0 : 1.0-exp(-24.0*dt)
            rotation=qslerp(is_list(last) ? last : [0.0,0.0,0.0,1.0],qbetween(forward,clear),quick)
         }
      }
   } elif b.get("wall_rotation",0) {
      rotation=qslerp(b["wall_rotation"],[0.0,0.0,0.0,1.0],1.0-exp(-19.0*dt))
      if abs(float(rotation[3]))>0.99999 { rotation=[] }
   }
   if rotation.len==4 {
      for j in range(1,4) { axes[j]=qrotate(rotation,axes[j]) }
      b["wall_rotation"]=rotation
      ;; Check the rotated muzzle against a second face (door recesses,
      ;; stair edges). Retract along the corrected axis without scaling.
      def corrected=weapon_hit(d,q,tree,axes[0],axes[3],barrel,0.04)
      if corrected[1].len==3 {
         def f64 retreat=low(0.18,barrel-float(corrected[0])+0.006)
         axes[0]=muzzle.along(axes[0],axes[3],-retreat)
      }
   } else { b["wall_rotation"]=0 }
   _clear_optic(d,q,tree,axes,tool)
}

fn idle(dict d) {
   "Forget the magazine change."
   d["job"]={}
   d["work"]=0.0 d["handle"]=0.0 d["reload"]=0.0 d["reload_drop"]=0.0 d["rechamber"]=0.0
}

;; Spare magazines hang on the left hip. The answer is in receiver axes.
fn pouch(dict b,dict d) list {
   def axes=b.get("grip",[])
   if axes.len!=4 { return [-0.25,-0.42,-0.20] }
   def f64 a=float(b["yaw"])*0.01745329252
   def f64 up=0.86-0.38*float(b["crouch"])-0.72*float(b["prone"])
   def p=[float(b["x"])+sin(a)*0.13-cos(a)*0.21,float(b["y"])-0.18+up+0.05,float(b["z"])-cos(a)*0.13-sin(a)*0.21]
   def delta=vec.vsub(p,axes[0])
   [vec.vdot(delta,axes[1]),vec.vdot(delta,axes[2]),vec.vdot(delta,axes[3])]
}

;; Quick melee with a gun in hand (X; no pad button is free yet): a 0.45 s shove with
;; the receiver. It lands 40% in through _strike (fan aim, step-in) with
;; force 14 (about 22 damage) at 1.3 m, and the kill feed credits "Bash". The trigger waits
;; for it to finish; a reload or a climb refuses it.
def f64 BASH=0.45

fn _bash_push(dict d) f64 {
   ;; 0 at rest, 1 at the blow: out over the first 40%, back over the rest.
   def f64 left=float(d.get("bash",0.0))
   if left<=0.0 { return 0.0 }
   def f64 phase=1.0-left/BASH
   if phase<0.40 { return sin(phase/0.40*1.5707963) }
   cos((phase-0.40)/0.60*1.5707963)
}

fn inspect_pose(list grip,f64 k0,list base,list forward,int held,f64 cursor) list {
   ;; Smoothstep blend from the carry frame to a presented frame in front
   ;; of `base`.
   def f64 k=k0*k0*(3.0-2.0*k0)
   def F=vec.vunit(forward)
   def R=vec.vunit(vec.vcross(F,[0.0,1.0,0.0]))
   def U=vec.vcross(R,F)
   def f64 yaw= -(held==0 ? 1.05 : 1.10),c=cos(yaw),sn=sin(yaw)
   def f1=vec.vadd(vec.vscale(F,c),vec.vscale(R,sn))
   def r1=vec.vadd(vec.vscale(R,c),vec.vscale(F,-sn))
   def f64 tip=0.38
   ;; Muzzle left shows the left side: tip the top toward the eye about
   ;; the bore, the other way round from a muzzle-right hold.
   def u2=vec.vadd(vec.vscale(U,cos(tip)),vec.vscale(r1,-sin(tip)))
   ;; Long guns sit a little further out so the whole length fits.
   ;; The stock trails the grip by 0.3-0.4 m, so a rifle goes further out
   ;; and aside or its butt fills the view.
   def f64 reach=held==0 ? 0.42 : held==attach.SMG ? 0.58 : held==1 ? 0.60 : 0.64
   def f64 aside=held==0 ? -0.19 : -0.16
   def p2=vec.vadd(vec.vadd(vec.vadd(vec.vadd(base,vec.vscale(F,reach)),vec.vscale(U,held==0 ? -0.03 : -0.06)),vec.vscale(R,aside)),vec.vscale(f1,held==0 ? -0.02 : 0.20))
   def p=vec.vadd(vec.vscale(grip[0],1.0-k),vec.vscale(p2,k))
   def f=vec.vunit(vec.vadd(vec.vscale(grip[3],1.0-k),vec.vscale(f1,k)))
   def u0=vec.vadd(vec.vscale(grip[2],1.0-k),vec.vscale(u2,k))
   def r=vec.vunit(vec.vcross(f,u0))
   [p,r,vec.vcross(r,f),f]
}

;; The weapon in hand while another is asked for: the old one goes down
;; first. Dropped, thrown and lifted weapons change hands at once.
;; Up a wall or over a ledge a weapon goes to the hip or the back, so both
;; hands can climb. A vault is over too soon: it keeps the weapon in hand.
fn climbing(dict b) bool {
   def f64 m=float(b["mantle"])
   b.get("on_ladder",false) || b.get("on_bar",false) || b.get("on_beam",false) ||
   (m>0.0 && m<0.82 && !b.get("vault",false)) ||
   (float(b.get("scramble",0.0))>0.08 && !b["ground"] && m<=0.0 && !b.get("on_ladder",false) && !b.get("on_rope",false) && !b.get("hook",false))
}

;; Room a body needs in front of its centre to hold a weapon against a wall.
;; The capsule stops at 18 cm, which leaves 6 cm in front of the ribs.
def f64 STAND_OFF=0.37

;; Seen from outside, the body stands back from a wall it holds a weapon
;; against. Only the posed body moves, and never into a wall behind it.
fn stand_off(dict b,ptr q,ptr tree,list forward,bool on,f64 dt) {
   mut list want=[0.0,0.0,0.0]
   def f64 flat=sqrt(float(forward[0])*float(forward[0])+float(forward[2])*float(forward[2]))
   if on && flat>0.05 {
      def f64 x=float(b["x"]),y=float(b["y"])+0.85-0.35*float(b["crouch"]),z=float(b["z"])
      def f64 reach=STAND_OFF+0.10
      if cast.sphere(q,tree,x,y,z,reach*float(forward[0])/flat,0.0,reach*float(forward[2])/flat,0.07) && abs(cast.normal(q,1))<0.5 {
         def f64 nx=cast.normal(q,0),nz=cast.normal(q,2)
         def f64 gap=0.07-reach*cast.fraction(q)*(float(forward[0])*nx+float(forward[2])*nz)/flat
         mut f64 back=high(0.0,STAND_OFF-gap)
         if back>0.0 && cast.sphere(q,tree,x,y,z,nx*0.40,0.0,nz*0.40,0.12) { back=low(back,high(0.0,0.40*cast.fraction(q)-0.06)) }
         want=[nx*back,0.0,nz*back]
      }
   }
   def last=b.get("stand_off",[0.0,0.0,0.0])
   ;; Critically damped, like a small step back.
   def next=carry.ease(vec.vsub(last,want),b.get("stand_off_v",[0.0,0.0,0.0]),14.0,dt)
   b["stand_off"]=vec.vadd(want,next[0]) b["stand_off_v"]=next[1]
}

mut f64 _line_turn= -1.0

;; The most a held gun turns off the view to meet a near target.
def f64 FACE_TURN=0.56

fn face_point(dict d,dict b,list grip,list point,int held,f64 dt) list {
   "Turn the gun until its bore runs through the point under the crosshair. Far off this is nothing; at arm's length the arms swing in and the muzzle meets what is looked at."
   def f64 busy=float(d.get("work",0.0)),aim=float(b["aim"]),hot=low(1.0,high(0.0,float(d.get("hot",0.0))))
   def f64 dash=low(1.0,high(0.0,float(d.get("carry_dash",b.get("dash",0.0)))))*(1.0-aim)*(1.0-hot)
   ;; Down the sights in first person the sight line rules. Seen from
   ;; outside, a rested gun hangs low and only turns a little.
   def bool inside=b.get("first_person",false)
   def f64 want=(inside ? 1.0-aim : 0.25+0.75*high(aim,hot))*(1.0-busy)*(1.0-service.smooth(dash))*(1.0-service.smooth(float(d.get("tuck",0.0))))*(1.0-low(1.0,high(0.0,float(b.get("fly_w",0.0)))))*(1.0-service.smooth(float(d.get("draw",0.0))))
   mut list aimed=[0.0,0.0,0.0,1.0]
   def f64 most=FACE_TURN*(1.0-0.36*float(b["prone"]))+(inside ? 0.40*service.smooth((-float(d["forward"][1])-0.45)/0.45) : 0.0)
   ;; A rifle swings about its butt in the shoulder, a pistol about the wrists.
   def pivot=muzzle.along(grip[0],grip[3],held==0 ? -0.04 : -0.24)
   if want>0.01 && point.len==3 && !b.get("wall_rotation",0) {
      def bool imported=d["tools"][held].get("imported",false)
      mut list now=grip
      mut f64 w=want
      for pass_i in range(3) {
         def tip=muzzle.muzzle(now,held,imported),ahead=vec.vsub(point,tip)
         ;; Along the view as well: at the player's own feet the target lies
         ;; below a muzzle that still points ahead.
         def f64 away=high(vec.vdot(ahead,grip[3]),inside ? vec.vdot(ahead,d["forward"]) : -1.0)
         if pass_i==0 { w*=service.smooth(low(1.0,high(0.0,(away-0.04)/0.30))) }
         ;; From the bore beside the pivot, which the turn hardly moves. Taken
         ;; from the muzzle, a target nearer than the barrel is long threw
         ;; the answer from one side to the other.
         def line=vec.vsub(point,muzzle.along(tip,now[3],-vec.vdot(vec.vsub(tip,pivot),now[3])))
         if w<=0.01 || vec.vdot(line,line)<0.0004 { break }
         aimed=qmul(qbetween(now[3],vec.vunit(line)),aimed)
         now=[vec.vadd(pivot,qrotate(aimed,vec.vsub(grip[0],pivot))),qrotate(aimed,grip[1]),qrotate(aimed,grip[2]),qrotate(aimed,grip[3])]
      }
      def f64 angle=2.0*atan2(sqrt(float(aimed[0])*float(aimed[0])+float(aimed[1])*float(aimed[1])+float(aimed[2])*float(aimed[2])),abs(float(aimed[3])))
      aimed=qslerp([0.0,0.0,0.0,1.0],aimed,w*(angle>most ? most/angle : 1.0))
   }
   ;; The arms take a moment: a target edge crossing the view must not flick them.
   def last=d.get("face_q",[])
   def turn=last.len==4 && dt<0.25 ? qslerp(last,aimed,1.0-exp(-13.0*dt)) : aimed
   d["face_q"]=turn
   if abs(float(turn[3]))>0.999999 { return grip }
   [vec.vadd(pivot,qrotate(turn,vec.vsub(grip[0],pivot))),qrotate(turn,grip[1]),qrotate(turn,grip[2]),qrotate(turn,grip[3])]
}

fn along_line(dict d,dict b,list grip,int held,f64 dt) list {
   mut f64 pull=float(d.get("line_pull",0.0))
   def f64 want=b.get("hook",false) && b.get("anchor",[]).len==3 ? 1.0 : 0.0
   pull+=(want-pull)*(1.0-exp(-10.0*dt))
   d["line_pull"]=pull
   if pull<0.01 { return grip }
   def origin=grip[0],ahead=grip[3]
   def tip=muzzle.muzzle(grip,held,d["tools"][held].get("imported",false))
   def anchor=b["anchor"]
   def line=vec.vsub(anchor,tip)
   if vec.vdot(line,line)<0.04 { return grip }
   def to=vec.vunit(line)
   ;; Turn toward the anchor wherever it is, at most 80 degrees off the
   ;; view: behind the player the gun stays pinned toward the line's side
   ;; instead of springing back to the crosshair. Straight behind, swing
   ;; it over the top so the turn axis is defined.
   def f64 facing=low(1.0,high(-1.0,vec.vdot(to,ahead)))
   mut list aim=to
   if facing< -0.995 { aim=vec.vunit(vec.vadd(to,vec.vscale(grip[2],0.2))) }
   def cr=vec.vcross(aim,ahead)
   def f64 angle=atan2(sqrt(vec.vdot(cr,cr)),vec.vdot(aim,ahead))
   ;; At most 43 degrees (NY_LINE_TURN_DEG, 10..80): the hands are pinned
   ;; to the gun, and turned 80 degrees up the line the forearm could not
   ;; follow (grapple Hand.R WRIST on 84 of 121 frames). The cable still
   ;; runs from the muzzle to the anchor.
   if _line_turn<0.0 { _line_turn=float(cmn.env_int_clamped("NY_LINE_TURN_DEG",43,10,80))*0.017453292519943295 }
   def f64 reach=angle>_line_turn ? _line_turn/angle : 1.0
   def turn=qslerp([0.0,0.0,0.0,1.0],qbetween(ahead,aim),pull*reach)
   def out=[origin,qrotate(turn,grip[1]),qrotate(turn,grip[2]),qrotate(turn,ahead)]
   out
}
