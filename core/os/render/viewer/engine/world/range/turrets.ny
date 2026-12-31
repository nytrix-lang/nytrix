;; Sentries in the drill yard. Every sentry is the same gun head: a faceted
;; armour shell with a dark visor and one eye, cheek plates, a gun under the
;; chin and a power pack behind. Eye and light strips are teal on watch, red
;; once it sees the player, blue and flickering while stunned. Posts hold the
;; head on a mast and only turn; walkers carry it on three legs (one ahead,
;; two behind), solve
;; each leg with two-bone IK, step one leg at a time and follow the player
;; within a leash of their post. All of them turn toward a player in clear
;; sight, wind up and fire short bursts; a moving or distant player is
;; missed more often. Shots, the grenade and barrel blasts break them; they
;; come back after 12 s.
module core.os.render.viewer.engine.world.range.turrets(spots,update,ray,damage,blast,stun,draw,legs,shots,block,wreck_pose)
use core
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.range.smoke as smoke
use core.math (sin,cos,sqrt,abs,atan2)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.os.render.viewer.engine.world.player.vitals as vitals
use core.os.render.viewer.engine.world.player.practice as tuning
use core.os.render.viewer.engine.world.exhibits.sandbox as lab
use core.os.render.viewer.engine.world.player.progress as progress
use core.common as cmn
use core.os.render as gfx
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.parts.boxes as boxes

def f64 RANGE=22.0
def f64 TURN=110.0
def f64 PITCH_TURN=70.0
def f64 WIND=0.7
def f64 GAP=0.42
def f64 BURST=4.0
def f64 REST=1.3
def f64 HARM=0.05

;; At most this many sentries shoot at the player at once; the rest track
;; and wait for a burst to end. With all four firing, a player standing in
;; the capture ring (16 s to fill under fire) lost about 26% a second
;; (four bursts of four every 2.6 s, 85% hits at 5%), health and shield
;; gone in under 8 s; two halve that, so the ring is taken by breaking
;; sentries or using cover, not by outlasting them.
def int SHOOTERS=2
def f64 HP=100.0
def f64 RESPAWN=12.0
def f64 SIZE=0.36

;; Walkers: pod centre over the leg plate, plate height over the ground,
;; thigh and shin lengths, pace, leash and the distance they keep.
def f64 POD_UP=0.34
def f64 PLATE=0.50
def f64 THIGH=0.38
def f64 SHIN=0.32
def f64 PACE=1.5
def f64 LEASH=8.0
def f64 KEEP=6.5
def f64 STEP=0.24
def f64 STRIDE=0.17

fn spots() list {
   "Every sentry as [x, floor y, z, resting yaw in degrees, kind, pole height]. Kind 0 is a post, 1 a walker."
   ;; All in the yard (training wing): lab only.
   if !island.halls() { return [] }
   [[72.5,0.1,-6.0,270.0,0,2.2],
      [50.5,0.1,-10.0,0.0,0,2.2],
      [61.5,0.1,-4.0,180.0,1,0.0],
      [67.0,0.1,-4.5,270.0,1,0.0]]
}

fn _wrap(f64 a) f64 {
   mut f64 r=a
   while r>180.0 { r-=360.0 }
   while r< -180.0 { r+=360.0 }
   r
}

fn _turn(f64 now,f64 goal,f64 rate) f64 {
   def f64 e=_wrap(goal-now)
   now+(abs(e)<=rate ? e : (e>0.0 ? rate : -rate))
}

fn _hash(f64 n) f64 {
   def f64 x=sin(n*12.9898+4.1414)*43758.5453
   x-float(int(x))+(x<0.0 ? 1.0 : 0.0)
}

;; Leg i: heading offset in degrees and resting foot radius. The front leg
;; reaches further, as on the model.
fn _leg_deg(int i) f64 { i==0 ? 0.0 : (i==1 ? 152.0 : -152.0) }

fn _leg_reach(int i) f64 { i==0 ? 0.60 : 0.52 }

fn _flat(f64 deg,f64 r) list {
   def f64 a=deg*0.01745329252
   [sin(a)*r,-cos(a)*r]
}

fn _walker(dict t) bool { int(t.get("kind",0))==1 }

fn _ground(ptr q,ptr tree,f64 x,f64 y,f64 z) f64 {
   "Floor height under x, z, searched from 0.6 m above y to 1.2 m below; y when nothing is there."
   if !tree { return y }
   if cast.ray(q,tree,x,y+0.6,z,0.0,-1.8,0.0) { return y+0.6-1.8*cast.fraction(q) }
   y
}

fn _rest_feet(dict t) list {
   def p=t["p"]
   mut list out=[]
   for i in range(3) {
      def o=_flat(float(t["walk"])+_leg_deg(i),_leg_reach(i))
      out=out.append([float(p[0])+float(o[0]),float(p[1]),float(p[2])+float(o[1])])
   }
   out
}

fn _make(list s) dict {
   def int kind=int(s[4])
   def f64 pole=float(s[5])
   def dict t={"p":[float(s[0]),float(s[1]),float(s[2])],"home":float(s[3]),"yaw":float(s[3]),"pitch":0.0,
      "hp":HP,"dead":0.0,"aware":0.0,"cool":0.0,"left":BURST,"flash":0.0,"seen":false,
      "kind":kind,"pole":pole,"base":[float(s[0]),float(s[1]),float(s[2])],
      "walk":float(s[3]),"vx":0.0,"vz":0.0,"swing":-1,"st":0.0,"chase":0.0,"bob":0.0,"last":[0.0,0.0,0.0]}
   t["mount"]=kind==1 ? PLATE+POD_UP : pole+0.30
   if kind==1 {
      t["feet"]=_rest_feet(t)
      t["sfrom"]=[0.0,0.0,0.0]
      t["sto"]=[0.0,0.0,0.0]
   }
   t
}

fn _list(dict d) list {
   if !d.contains("turrets") {
      mut list all=[]
      for s in spots() { all=all.append(_make(s)) }
      ;; The course drill starts on the first burst. Keep the two walkers
      ;; on watch during the outbound pass, before the runner climbs back.
      if island.halls() && cmn.env_truthy("NY_TAS_COURSE") && cmn.env_trim("NY_TAS").len>0 {
         for spot in [[-2.0,0.1,plan.DRILL_Z-64.0,180.0,1,0.0],[2.0,0.1,plan.DRILL_Z-64.0,180.0,1,0.0],[0.0,0.1,plan.DRILL_Z-66.0,180.0,0,1.05]] {
            def guard=_make(spot)
            guard["course"]=true
            all=all.append(guard)
         }
      }
      d["turrets"]=all
      d["sentry_shots"]=[]
      if cmn.env_truthy("NY_SENTRY_TRACE") { print("[sentry] placed",all.len) }
   }
   d["turrets"]
}

fn _eye(dict t) list {
   def p=t["p"]
   [float(p[0]),float(p[1])+float(t["mount"]),float(p[2])]
}

fn _aim(dict t) list {
   def f64 a=float(t["yaw"])*0.01745329252,e=float(t["pitch"])*0.01745329252
   [sin(a)*cos(e),sin(e),-cos(a)*cos(e)]
}

fn _shooters(dict d) int {
   mut int n=0
   for t in _list(d) { if t.get("token",false) { n+=1 } }
   n
}

fn _sense(dict state,dict d,dict b,dict t,int k,bool on,f64 now,list chest,f64 pace,f64 dt,ptr q,ptr tree) {
   ;; Only a sentry that sees the player and is firing keeps a turn.
   if float(t["dead"])>0.0 || float(t.get("stun",0.0))>0.0 { t["token"]=false }
   "Turn, wind up and fire at the player."
   t["flash"]=high(0.0,float(t["flash"])-dt)
   if float(t["dead"])>0.0 {
      t["dead"]=float(t["dead"])-dt
      if float(t["dead"])<=0.0 {
         t["dead"]=0.0 t["hp"]=HP t["aware"]=0.0 t["yaw"]=t["home"] t["pitch"]=0.0
         if _walker(t) {
            def base=t["base"]
            t["p"]=[float(base[0]),float(base[1]),float(base[2])]
            t["walk"]=t["home"] t["vx"]=0.0 t["vz"]=0.0 t["swing"]= -1 t["chase"]=0.0
            t["feet"]=_rest_feet(t)
         }
         if cmn.env_truthy("NY_SENTRY_TRACE") { print("[sentry]",k-1,"back") }
      }
      return
   }
   ;; Stunned: blind for a few seconds, the head wobbling and drooping.
   if float(t.get("stun",0.0))>0.0 {
      t["stun"]=high(0.0,float(t["stun"])-dt)
      t["yaw"]=float(t["yaw"])+70.0*dt*sin(now*9.0+float(k))
      t["pitch"]=_turn(float(t["pitch"]),-22.0,PITCH_TURN*dt)
      t["aware"]=0.0 t["seen"]=false t["left"]=BURST t["cool"]=0.0
      return
   }
   def eye=_eye(t)
   def f64 dx=float(chest[0])-float(eye[0]),dy=float(chest[1])-float(eye[1]),dz=float(chest[2])-float(eye[2])
   def f64 far=sqrt(dx*dx+dy*dy+dz*dz)
   mut bool seen=on && far<RANGE && far>0.5
   if seen && tree {
      if cast.ray(q,tree,eye[0],eye[1],eye[2],dx,dy,dz) && cast.fraction(q)*far<far-0.4 { seen=false }
   }
   if seen && smoke.standing()>0 {
      if smoke.hides(eye,chest) { seen=false }
   }
   ;; Crates and other loose bodies are cover too.
   if seen && d.contains("loose") {
      def hid=lab.ray(d["loose"],eye,[dx/far,dy/far,dz/far],far-0.4)
      if int(hid[0])!=0 { seen=false }
   }
   t["seen"]=seen
   if seen {
      t["last"]=[float(chest[0]),float(chest[1]),float(chest[2])]
      t["chase"]=4.0
   } else { t["chase"]=high(0.0,float(t["chase"])-dt) }
   if !seen {
      t["aware"]=high(0.0,float(t["aware"])-dt*0.5)
      ;; Idle: a slow sweep either side of the heading (a walker's heading
      ;; is the way it walks).
      def f64 centre=_walker(t) ? float(t["walk"]) : float(t["home"])
      def f64 sweep=centre+38.0*sin(now*0.45+float(k)*1.7)
      t["yaw"]=_turn(float(t["yaw"]),sweep,TURN*0.35*dt)
      t["pitch"]=_turn(float(t["pitch"]),0.0,PITCH_TURN*dt)
      t["left"]=BURST t["cool"]=0.0 t["token"]=false
      return
   }
   def f64 want=atan2(dx,-dz)*57.29578,rise=atan2(dy,sqrt(dx*dx+dz*dz))*57.29578
   t["yaw"]=_turn(float(t["yaw"]),want,TURN*dt)
   t["pitch"]=_turn(float(t["pitch"]),rise,PITCH_TURN*dt)
   t["aware"]=low(WIND,float(t["aware"])+dt)
   if float(t["aware"])<WIND || abs(_wrap(want-float(t["yaw"])))>6.0 { return }
   t["cool"]=float(t["cool"])-dt
   if float(t["cool"])>0.0 { return }
   ;; A burst starts only with a free turn (SHOOTERS).
   if !t.get("token",false) {
      if _shooters(d)>=SHOOTERS { t["cool"]=0.2 return }
      t["token"]=true
   }
   ;; Fire: a burst of four 0.42 s apart, then a 1.3 s rest; the turn is
   ;; handed on after each burst.
   t["left"]=float(t["left"])-1.0
   t["cool"]=float(t["left"])<=0.0 ? REST : GAP
   if float(t["left"])<=0.0 { t["left"]=BURST t["token"]=false }
   t["flash"]=0.06
   def f64 n=float(d.get("sentry_fired",0))+1.0
   d["sentry_fired"]=int(n)
   def f64 chance=low(0.85,high(0.15,0.85-pace*0.05-far*0.012))
   def bool struck=_hash(n)<chance
   def muzzle=_muzzle(t)
   d["sentry_at"]=muzzle
   mut list end=chest
   if !struck {
      ;; A miss passes beside the player and on, to the floor or a wall.
      def f64 side=_hash(n+7.0)<0.5 ? -1.0 : 1.0,lift=_hash(n+3.0)*0.8-0.3
      def f64 hx=dz/high(far,0.01),hz= -dx/high(far,0.01)
      def f64 ex=float(chest[0])+hx*0.7*side-float(muzzle[0]),ey=float(chest[1])+lift-float(muzzle[1]),ez=float(chest[2])+hz*0.7*side-float(muzzle[2])
      def f64 run=sqrt(ex*ex+ey*ey+ez*ez)
      def f64 go=high(1.0,RANGE*1.3/high(run,0.01))
      end=[float(muzzle[0])+ex*go,float(muzzle[1])+ey*go,float(muzzle[2])+ez*go]
      if tree && cast.ray(q,tree,muzzle[0],muzzle[1],muzzle[2],ex*go,ey*go,ez*go) {
         def f64 f=cast.fraction(q)*go
         end=[float(muzzle[0])+ex*f,float(muzzle[1])+ey*f,float(muzzle[2])+ez*f]
      }
   } else {
      d["sentry_hits"]=int(d.get("sentry_hits",0))+1
      if vitals.harm(state,HARM) { b["collapse_pending"]=true }
   }
   d["sentry_shots"]=d["sentry_shots"].append({"from":muzzle,"to":end,"t":0.0})
   if cmn.env_truthy("NY_SENTRY_TRACE") { print("[sentry]",k-1,"t",now,"fire hit",struck,"distance",far,"chance",chance,"health",vitals.of(state)["health"],"shield",vitals.of(state)["shield"],"aim y",chest[1],"crouch",b.get("crouch",0.0)) }
}

fn _clear(dict d,ptr q,ptr tree,list p,f64 dx,f64 dz) bool {
   "True when a walker at p can move by dx, dz: no wall or loose crate at knee or pod height, no drop or step it cannot take."
   def f64 len=sqrt(dx*dx+dz*dz)
   if len<1e-6 { return true }
   def f64 ux=dx/len,uz=dz/len,reach=len+0.62
   def f64 x=float(p[0]),y=float(p[1]),z=float(p[2])
   if d.contains("loose") {
      for h in [0.25,0.6] {
         def hid=lab.ray(d["loose"],[x,y+float(h),z],[ux,0.0,uz],reach)
         if int(hid[0])!=0 { return false }
      }
   }
   if !tree { return true }
   for h in [0.25,PLATE+POD_UP] {
      if cast.ray(q,tree,x,y+float(h),z,ux*reach,0.0,uz*reach) { return false }
   }
   def f64 g=_ground(q,tree,x+ux*reach,y,z+uz*reach)
   abs(g-y)<0.3
}

fn _move(dict d,dict t,int k,f64 now,f64 dt,ptr q,ptr tree) {
   "Walker AI: close in to KEEP metres of the player in sight, chase the last place it saw them for 4 s, else walk home; stay within LEASH of the post."
   if !_walker(t) || float(t["dead"])>0.0 { return }
   def p=t["p"]
   def base=t["base"]
   def f64 x=float(p[0]),z=float(p[2])
   mut f64 gx=float(base[0]),gz=float(base[2])
   mut f64 stop=0.3
   def bool alive=float(t["dead"])<=0.0 && float(t.get("stun",0.0))<=0.0
   if alive && float(t["chase"])>0.0 {
      def last=t["last"]
      gx=float(last[0]) gz=float(last[2])
      stop=t["seen"] ? KEEP : 1.5
   }
   ;; Keep the goal on the leash.
   def f64 lx=gx-float(base[0]),lz=gz-float(base[2])
   def f64 ll=sqrt(lx*lx+lz*lz)
   if ll>LEASH {
      ;; Out of reach: walk to the end of the leash, then hold there.
      gx=float(base[0])+lx*LEASH/ll gz=float(base[2])+lz*LEASH/ll
      stop=0.3
   }
   def f64 ex=gx-x,ez=gz-z
   def f64 far=sqrt(ex*ex+ez*ez)
   mut f64 wx=0.0,wz=0.0
   if alive && far>stop+0.25 { wx=ex/far*PACE wz=ez/far*PACE }
   ;; Backs off from a player too close, and keeps apart from the others.
   if alive && t["seen"] {
      def last=t["last"]
      def f64 px=float(last[0])-x,pz=float(last[2])-z
      def f64 pd=sqrt(px*px+pz*pz)
      if pd<KEEP-2.0 { wx= -px/high(pd,0.01)*PACE*0.6 wz= -pz/high(pd,0.01)*PACE*0.6 }
   }
   mut int j=0
   for o in _list(d) {
      j+=1
      if j==k || !_walker(o) { continue }
      def op=o["p"]
      def f64 ox=x-float(op[0]),oz=z-float(op[2])
      def f64 od=sqrt(ox*ox+oz*oz)
      if od<1.8 && od>0.01 { wx+=ox/od*(1.8-od)*2.0 wz+=oz/od*(1.8-od)*2.0 }
   }
   ;; Ease the velocity, about 0.25 s to full pace.
   def f64 ease=low(1.0,dt*4.0)
   t["vx"]=float(t["vx"])+(wx-float(t["vx"]))*ease
   t["vz"]=float(t["vz"])+(wz-float(t["vz"]))*ease
   mut f64 mx=float(t["vx"])*dt,mz=float(t["vz"])*dt
   if !_clear(d,q,tree,p,mx,mz) {
      ;; Slide along the obstacle: try either side of the way.
      mut bool moved=false
      for side in [0.9,-0.9] {
         if !moved {
            def f64 c=cos(float(side)),s=sin(float(side))
            def f64 rx=mx*c-mz*s,rz=mx*s+mz*c
            if _clear(d,q,tree,p,rx,rz) { mx=rx mz=rz moved=true }
         }
      }
      if !moved { mx=0.0 mz=0.0 t["vx"]=0.0 t["vz"]=0.0 }
   }
   def f64 nx=x+mx,nz=z+mz
   def f64 ny=_ground(q,tree,nx,float(p[1]),nz)
   t["p"]=[nx,ny,nz]
   ;; Heading follows the walk; standing, it faces the player it sees.
   def f64 speed=sqrt(float(t["vx"])*float(t["vx"])+float(t["vz"])*float(t["vz"]))
   if speed>0.2 { t["walk"]=_turn(float(t["walk"]),atan2(float(t["vx"]),-float(t["vz"]))*57.29578,150.0*dt) }
   elif alive && t["seen"] { t["walk"]=_turn(float(t["walk"]),float(t["yaw"]),60.0*dt) }
   _gait(t,dt,q,tree)
}

fn _gait(dict t,f64 dt,ptr q,ptr tree) {
   "One leg in the air at a time: the leg furthest from its rest spot steps once it is STRIDE off (or a little off while standing), landing ahead of the walk."
   def rest=_rest_feet(t)
   def feet=t["feet"]
   mut int landed= -1
   def done=t["sto"]
   def f64 vx=float(t["vx"]),vz=float(t["vz"])
   def p=t["p"]
   mut int swing=int(t["swing"])
   if swing>=0 {
      t["st"]=float(t["st"])+dt/STEP
      if float(t["st"])>=1.0 { landed=swing swing= -1 t["swing"]= -1 }
   }
   if swing<0 {
      mut f64 worst=0.0
      mut int pick= -1
      def f64 speed=sqrt(vx*vx+vz*vz)
      def f64 need=speed>0.1 ? STRIDE : 0.05
      for i in range(3) {
         def f=feet[i]
         def r=rest[i]
         def f64 ex=float(f[0])-float(r[0]),ez=float(f[2])-float(r[2])
         def f64 e=sqrt(ex*ex+ez*ez)
         if e>need && e>worst { worst=e pick=i }
      }
      if pick>=0 {
         def r=rest[pick]
         def f64 tx=float(r[0])+vx*STEP*0.9,tz=float(r[2])+vz*STEP*0.9
         def f=feet[pick]
         t["sfrom"]=[float(f[0]),float(f[1]),float(f[2])]
         t["sto"]=[tx,_ground(q,tree,tx,float(p[1]),tz),tz]
         t["swing"]=pick t["st"]=0.0
         swing=pick
      }
   }
   mut list out=[]
   for i in range(3) {
      if i==swing {
         def a=t["sfrom"]
         def c=t["sto"]
         def f64 s=low(1.0,float(t["st"]))
         def f64 e=s*s*(3.0-2.0*s)
         def f64 lift=0.11*sin(s*3.14159265)
         out=out.append([float(a[0])+(float(c[0])-float(a[0]))*e,float(a[1])+(float(c[1])-float(a[1]))*e+lift,float(a[2])+(float(c[2])-float(a[2]))*e])
      } elif i==landed {
         ;; Landed this frame: plant it exactly where it was going.
         out=out.append([float(done[0]),float(done[1]),float(done[2])])
      } else { out=out.append(feet[i]) }
   }
   t["feet"]=out
   ;; The plate dips a little while a leg is in the air.
   t["bob"]=swing>=0 ? -0.025*sin(low(1.0,float(t["st"]))*3.14159265) : 0.0
   t["mount"]=PLATE+POD_UP+float(t["bob"])
}

fn update(dict state,dict d,dict b,f64 dt,ptr q,ptr tree) {
   "Turn, wind up and fire at the player; walkers follow; count down broken sentries."
   def all=_list(d)
   mut list live=[]
   for s in d.get("sentry_shots",[]) {
      s["t"]=float(s["t"])+dt
      if float(s["t"])<0.75 { live=live.append(s) }
   }
   d["sentry_shots"]=live
   ;; A recall to a checkpoint gets 3 s before they open fire.
   def f64 grace=float(d.get("sentry_grace",0.0))
   if grace>0.0 { d["sentry_grace"]=high(0.0,grace-dt) }
   def bool on=tuning.sentries && grace<=0.0 && !state.get("fall",{}).get("arena",0)
   def f64 now=float(d.get("lab_time",0.0))
   ;; Aim at the chest, lower when crouched or prone, so cover works.
   def f64 lift=high(0.3,1.05-0.42*float(b.get("crouch",0.0))-0.7*float(b.get("prone",0.0)))
   def chest=[float(b["x"]),float(b["y"])+lift,float(b["z"])]
   def f64 pace=sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"]))
   mut int k=0
   for t in all {
      k+=1
      if t.get("course",false) {
         if !b.get("tas",{}).get("engaged",false) { continue }
         def panels=d.get("walls",[])
         if panels.len>0 && float(panels[panels.len-1]["broken"])<=0.0 { continue }
      }
      _sense(state,d,b,t,k,on,now,chest,pace,dt,q,tree)
      _move(d,t,k,now,dt,q,tree)
   }
}

fn ray(dict d,list start,list dir,f64 limit) list {
   "The nearest standing sentry pod along a ray: [index, distance], or [-1, limit]."
   mut int hit= -1
   mut f64 best=limit
   mut int i=0
   for t in _list(d) {
      if float(t["dead"])<=0.0 {
         def c=_eye(t)
         def f64 ox=float(start[0])-float(c[0]),oy=float(start[1])-float(c[1]),oz=float(start[2])-float(c[2])
         def f64 bb=ox*float(dir[0])+oy*float(dir[1])+oz*float(dir[2])
         def f64 cc=ox*ox+oy*oy+oz*oz-SIZE*SIZE
         def f64 disc=bb*bb-cc
         if disc>=0.0 {
            def f64 at= -bb-sqrt(disc)
            if at>0.0 && at<best { best=at hit=i }
         }
      }
      i+=1
   }
   [hit,best]
}

fn damage(dict d,int i,f64 amount,str by,list direction=[]) bool {
   "Take hit points from a sentry. True when this breaks it."
   def all=_list(d)
   if i<0 || i>=all.len { return false }
   def t=all[i]
   if float(t["dead"])>0.0 { return false }
   t["hp"]=float(t["hp"])-amount
   ;; Being shot wakes it: it turns toward the shooter next frame.
   t["aware"]=high(float(t["aware"]),WIND*0.5)
   if cmn.env_truthy("NY_SENTRY_TRACE") { print("[sentry]",i,"damage",amount,"hp",t["hp"]) }
   if float(t["hp"])>0.0 { return false }
   def f64 dx=float(direction.get(0,0.0)),dz=float(direction.get(2,0.0))
   def f64 mag=sqrt(dx*dx+dz*dz)
   t["push"]=mag>0.0001 ? [dx/mag,dz/mag] : _flat(float(t["yaw"]),-1.0)
   t["kick"]=low(1.28,0.88+amount*0.003)
   t["hp"]=0.0 t["dead"]=RESPAWN
   t["token"]=false t["seen"]=false t["flash"]=0.0
   d["shorts"]=d.get("shorts",[]).append(_eye(t))
   mut list lines=[{"by":by,"what":"Sentry "+to_str(i+1),"head":false,"t":5.0}]
   for line in d.get("feed",[]) { if float(line["t"])>0.0 && lines.len<4 { lines=lines.append(line) } }
   d["feed"]=lines
   d["sentries_down"]=int(d.get("sentries_down",0))+1
   progress.award(d,25,"Sentry")
   true
}

fn blast(dict d,list centre,f64 radius,f64 power,str by) {
   "A grenade or barrel going off: damage falls with distance."
   mut int i=0
   for t in _list(d) {
      def c=_eye(t)
      def f64 dx=float(c[0])-float(centre[0]),dy=float(c[1])-float(centre[1]),dz=float(c[2])-float(centre[2])
      def f64 far=sqrt(dx*dx+dy*dy+dz*dz)
      if far<radius { damage(d,i,power*(1.0-far/radius),by,[dx,dy,dz]) }
      i+=1
   }
}

fn stun(dict d,list centre,f64 radius,ptr q,ptr tree) int {
   "A stun grenade: every standing sentry within `radius` with a clear line to it is blind for up to 4 s. Returns how many."
   mut int n=0
   mut int i=0
   for t in _list(d) {
      if float(t["dead"])<=0.0 {
         def c=_eye(t)
         def f64 dx=float(centre[0])-float(c[0]),dy=float(centre[1])-float(c[1]),dz=float(centre[2])-float(c[2])
         def f64 far=sqrt(dx*dx+dy*dy+dz*dz)
         mut bool clear=far<radius
         if clear && tree && far>0.3 {
            if cast.ray(q,tree,c[0],c[1],c[2],dx,dy,dz) && cast.fraction(q)<0.95 { clear=false }
         }
         if clear {
            t["stun"]=4.0*(1.0-0.5*far/radius)
            n+=1
            if cmn.env_truthy("NY_SENTRY_TRACE") { print("[sentry]",i,"stunned",t["stun"],"at",far) }
         }
      }
      i+=1
   }
   n
}

;; ------------------------------------------------------------ drawing
fn _cross(list a,list b) list {
   [float(a[1])*float(b[2])-float(a[2])*float(b[1]),float(a[2])*float(b[0])-float(a[0])*float(b[2]),float(a[0])*float(b[1])-float(a[1])*float(b[0])]
}

fn _at(list c,list r,list u,list f,f64 dr,f64 du,f64 df) list {
   [float(c[0])+float(r[0])*dr+float(u[0])*du+float(f[0])*df,
      float(c[1])+float(r[1])*dr+float(u[1])*du+float(f[1])*df,
      float(c[2])+float(r[2])*dr+float(u[2])*du+float(f[2])*df]
}

fn _knee(list hip,list foot,list out) list {
   "Two-bone IK: the knee between hip and foot, bent up and outward (along `out`)."
   def f64 dx=float(foot[0])-float(hip[0]),dy=float(foot[1])-float(hip[1]),dz=float(foot[2])-float(hip[2])
   def f64 raw=high(sqrt(dx*dx+dy*dy+dz*dz),1e-4)
   def f64 dist=low(raw,THIGH+SHIN-0.005)
   def v=[dx/raw,dy/raw,dz/raw]
   ;; Bend direction: outward and up, made square to the hip-foot line.
   def f64 bx=float(out[0]),by=0.8,bz=float(out[1])
   def f64 dot=bx*float(v[0])+by*float(v[1])+bz*float(v[2])
   mut f64 px=bx-float(v[0])*dot,py=by-float(v[1])*dot,pz=bz-float(v[2])*dot
   def f64 pl=high(sqrt(px*px+py*py+pz*pz),1e-4)
   px=px/pl py=py/pl pz=pz/pl
   def f64 a=(THIGH*THIGH-SHIN*SHIN+dist*dist)/(2.0*dist)
   def f64 h=sqrt(high(THIGH*THIGH-a*a,0.0))
   [float(hip[0])+float(v[0])*a+px*h,float(hip[1])+float(v[1])*a+py*h,float(hip[2])+float(v[2])*a+pz*h]
}

fn _muzzle(dict t) list {
   def c=_eye(t)
   def f64 a=float(t["yaw"])*0.01745329252
   def r=[cos(a),0.0,sin(a)]
   def f=_aim(t)
   _at(c,r,_cross(r,f),f,0.0,-0.04,0.6)
}

fn legs(dict t,f64 plate_y,f64 fold=0.0) list {
   "The three legs as [hip, knee, foot]: hips on the hull's rim, knees by IK."
   def p=t["p"],feet=t["feet"]
   mut list out=[]
   for i in range(3) {
      def dir=_flat(float(t["walk"])+_leg_deg(i),1.0)
      def hip=[float(p[0])+float(dir[0])*0.222,plate_y+0.024,float(p[2])+float(dir[1])*0.222]
      mut list foot=feet[i]
      if fold>0.0 {
         def f64 slide=(0.11+0.025*float(i))*fold
         foot=[float(foot[0])+float(dir[0])*slide,
            float(foot[1])+(float(p[1])-float(foot[1]))*fold,float(foot[2])+float(dir[1])*slide]
      }
      out=out.append([hip,_knee(hip,foot,dir),foot])
   }
   out
}

;; The models: each is built once in a frame of its own and then placed.
;; `wear` 0 to 2 darkens the armour as the sentry takes damage.
def list O=[0.0,0.0,0.0]
def list X=[1.0,0.0,0.0]
def list Y=[0.0,1.0,0.0]
def list Z=[0.0,0.0,1.0]
def list SUIT=[0.085,0.095,0.110,1.0]
def list GUN=[0.27,0.29,0.32,1.0]
def list STEEL=[0.62,0.65,0.69,1.0]

fn _armour(int wear) list {
   def f64 k=1.0-0.24*float(wear)
   [0.70*k,0.73*k,0.77*k,1.0]
}

fn _along(f64 x,f64 y,f64 z) {
   "Sweeps that follow run forward (local z) from here, their outline across x and y."
   solid.axes([x,y,z],[-1.0,0.0,0.0],Z,Y)
}

fn _head_model(int wear) {
   def list shell=_armour(wear)
   ;; Skull: a faceted shell, a step to the dark visor sunk into its front.
   _along(0.0,0.095,0.0)
   boxes.shell(0.128,0.105,0.050,[[-0.205,0.050,SUIT,7,0.80],[-0.185,0.020,shell,5,0.40],[-0.120,0.0,shell,5,0.40],[0.020,0.0,SUIT,6,0.55],[0.024,0.006,SUIT,6,0.55],[0.036,0.006,shell,5,0.40],
         [0.040,0.0,shell,5,0.40],[0.120,0.004,shell,5,0.40],[0.185,0.030,shell,5,0.44],[0.190,0.038,SUIT,6,0.22],[0.168,0.046,SUIT,6,0.20]])
   ;; Brow over the visor and a chin below it.
   solid.bevel_material([0.0,0.198,0.135],X,Y,Z,0.150,0.022,0.150,0.008,shell,5,0.40)
   solid.bevel_material([0.0,0.000,0.150],X,Y,Z,0.110,0.030,0.090,0.010,GUN,6,0.40)
   for side in [-1.0,1.0] {
      def f64 q=float(side)
      ;; Cheek plate on a dark hinge, cut back at its foot.
      solid.bevel_material([q*0.134,0.080,-0.030],X,Y,Z,0.026,0.090,0.110,0.008,SUIT,7,0.80)
      solid.bevel_material([q*0.156,0.090,-0.015],X,Y,Z,0.026,0.150,0.225,0.012,shell,5,0.40)
      solid.bevel_material([q*0.150,-0.010,-0.045],X,Y,Z,0.022,0.066,0.130,0.010,GUN,6,0.42)
      solid.bevel_material([q*0.052,0.020,-0.215],X,Y,Z,0.030,0.090,0.040,0.010,STEEL,6,0.30)
   }
   ;; Power pack with its cooling fins.
   solid.bevel_material([0.0,0.095,-0.225],X,Y,Z,0.150,0.150,0.060,0.014,GUN,6,0.46)
   for i in range(4) { solid.bevel_material([0.0,0.050+0.030*float(i),-0.262],X,Y,Z,0.110,0.012,0.024,0.004,SUIT,7,0.80) }
   ;; The gun: receiver under the chin, barrel, vented shroud and brake.
   _along(0.0,-0.040,0.0)
   boxes.shell(0.052,0.040,0.016,[[-0.150,0.010,SUIT,6,0.50],[-0.140,0.0,GUN,6,0.38],[0.200,0.0,GUN,6,0.38],[0.235,0.016,SUIT,6,0.50],[0.250,0.020,SUIT,6,0.50]])
   boxes.shell(0.022,0.022,0.012,[[0.240,0.0,GUN,6,0.30],[0.520,0.0,GUN,6,0.30]])
   for i in range(4) {
      def f64 z=0.262+0.036*float(i)
      boxes.shell(0.034,0.034,0.018,[[z,0.004,SUIT,6,0.45],[z+0.004,0.0,SUIT,6,0.45],[z+0.018,0.0,SUIT,6,0.45],[z+0.022,0.004,SUIT,6,0.45]])
   }
   boxes.shell(0.034,0.034,0.018,[[0.490,0.006,STEEL,6,0.28],[0.496,0.0,STEEL,6,0.28],[0.560,0.0,STEEL,6,0.28],[0.570,0.008,SUIT,7,0.90],[0.545,0.018,SUIT,7,0.95]])
   ;; A blade aerial and a low sensor puck.
   solid.bevel_material([-0.074,0.270,-0.120],X,[0.0,0.955,-0.296],[0.0,0.296,0.955],0.012,0.170,0.046,0.004,SUIT,6,0.50)
   solid.axes([0.062,0.195,-0.070],X,Y,Z)
   boxes.shell(0.036,0.036,0.021,[[0.0,0.0,SUIT,6,0.45],[0.020,0.0,SUIT,6,0.45],[0.030,0.010,STEEL,6,0.30],[0.034,0.016,STEEL,6,0.30]])
}

fn _neck_model() {
   "From the head's underside down to the mount, 0.30 m."
   solid.axes(O,X,Y,Z)
   boxes.shell(0.070,0.070,0.041,[[-0.300,0.0,SUIT,6,0.50],[-0.262,0.0,SUIT,6,0.50],[-0.250,0.014,GUN,6,0.36],[-0.196,0.022,SUIT,7,0.85],[-0.184,0.030,STEEL,6,0.28],[-0.110,0.030,STEEL,6,0.28]])
   for side in [-1.0,1.0] {
      solid.bevel_material([float(side)*0.076,-0.125,-0.020],X,Y,Z,0.020,0.190,0.080,0.007,GUN,6,0.42)
   }
   solid.bevel_material([0.0,-0.215,-0.020],X,Y,Z,0.170,0.026,0.080,0.008,GUN,6,0.42)
}

fn _hull_model() {
   "The walker's hull, its centre on the plate height."
   def list shell=_armour(0)
   solid.axes(O,X,Y,Z)
   boxes.shell(0.185,0.185,0.108,[[-0.075,0.085,SUIT,6,0.50],[-0.060,0.050,GUN,6,0.42],[-0.030,0.026,SUIT,6,0.55],[-0.018,0.012,shell,5,0.40],[0.0,0.0,shell,5,0.40],[0.022,0.0,shell,5,0.40],[0.050,0.050,SUIT,6,0.45],[0.056,0.090,SUIT,6,0.45]])
}

fn _thigh_model() {
   "Hip at the origin, knee THIGH along z, armour on the upper side."
   def list shell=_armour(0)
   solid.axes([-0.052,0.0,0.0],Y,X,[0.0,0.0,-1.0])
   boxes.shell(0.046,0.046,0.027,[[0.0,0.010,STEEL,6,0.30],[0.008,0.0,GUN,6,0.36],[0.096,0.0,GUN,6,0.36],[0.104,0.010,STEEL,6,0.30]])
   _along(0.0,0.0,0.0)
   boxes.shell(0.026,0.030,0.012,[[0.020,0.0,SUIT,6,0.50],[THIGH-0.020,0.004,SUIT,6,0.50]])
   _along(0.0,0.022,0.0)
   boxes.shell(0.045,0.030,0.016,[[0.048,0.014,shell,5,0.40],[0.075,0.0,shell,5,0.40],[0.225,0.004,shell,5,0.40],[THIGH-0.065,0.017,shell,5,0.40]])
   ;; A ram along the underside.
   solid.bevel_material([0.0,-0.040,0.150],X,Y,Z,0.018,0.018,0.170,0.006,STEEL,6,0.26)
}

fn _shin_model() {
   "Knee at the origin, foot SHIN along z."
   def list shell=_armour(0)
   solid.axes([-0.042,0.0,0.0],Y,X,[0.0,0.0,-1.0])
   boxes.shell(0.036,0.036,0.021,[[0.0,0.008,STEEL,6,0.30],[0.006,0.0,GUN,6,0.36],[0.078,0.0,GUN,6,0.36],[0.084,0.008,STEEL,6,0.30]])
   _along(0.0,0.0,0.0)
   boxes.shell(0.030,0.028,0.012,[[0.026,0.006,shell,5,0.40],[0.050,0.0,shell,5,0.40],[0.170,0.008,SUIT,6,0.50],[0.182,0.012,SUIT,6,0.50],[SHIN-0.012,0.017,SUIT,6,0.50]])
}

fn _foot_model() {
   solid.axes(O,X,Y,Z)
   boxes.shell(0.052,0.052,0.030,[[0.0,0.006,SUIT,7,0.90],[0.006,0.0,SUIT,7,0.90],[0.018,0.0,GUN,6,0.40],[0.038,0.026,GUN,6,0.40]])
}

fn _mast_model(f64 pole) {
   "A post sentry's stand, foot to `pole`."
   def list shell=_armour(0)
   solid.axes(O,X,Y,Z)
   boxes.shell(0.260,0.260,0.152,[[0.0,0.0,SUIT,7,0.85],[0.024,0.0,shell,5,0.42],[0.050,0.026,shell,5,0.42],[0.066,0.110,SUIT,6,0.50],[0.074,0.150,SUIT,6,0.50]])
   boxes.shell(0.066,0.066,0.038,[[0.060,0.0,GUN,6,0.40],[0.300,0.0,GUN,6,0.40],[0.330,0.018,SUIT,6,0.48],[pole-0.190,0.018,SUIT,6,0.48],[pole-0.165,0.0,shell,5,0.40],[pole-0.050,0.0,shell,5,0.40],[pole-0.030,0.012,GUN,6,0.40],[pole+0.006,0.012,GUN,6,0.40]])
   ;; Cable trunk up the back.
   solid.bevel_material([0.0,pole*0.5,-0.058],X,Y,Z,0.030,pole-0.60,0.024,0.008,SUIT,7,0.85)
}

fn _part(str id,int which,int wear,f64 pole) {
   if solid.stored(id) { return }
   solid.reserve(5000)
   def int from=solid.mark()
   if which==0 { _head_model(wear) } elif which==1 { _neck_model() } elif which==2 { _hull_model() } elif which==3 { _thigh_model() }
   elif which==4 { _shin_model() } elif which==5 { _foot_model() } else { _mast_model(pole) }
   solid.store(id,from)
}

fn _bone(str id,list a,list b,list out) {
   "Places a limb from a towards b with its armour turned up and outward."
   def f64 dx=float(b[0])-float(a[0]),dy=float(b[1])-float(a[1]),dz=float(b[2])-float(a[2])
   def f64 len=high(sqrt(dx*dx+dy*dy+dz*dz),1e-4)
   def f=[dx/len,dy/len,dz/len]
   ;; Across the leg's own plane, which holds `out` and the vertical.
   def r=[float(out[1]),0.0,-float(out[0])]
   solid.place(id,a,r,_cross(f,r),f)
}

fn _glow(dict t,f64 now) list {
   "The colour of the eye and the light strips."
   if float(t["dead"])>0.0 { return [0.05,0.06,0.07,1.0] }
   if float(t.get("stun",0.0))>0.0 { def f64 k=sin(now*31.0)>0.2 ? 1.0 : 0.25 return [0.35*k,0.55*k,1.0*k,1.0] }
   if t["seen"] { def f64 k=float(t["aware"])>=WIND ? 1.0 : 0.65+0.35*sin(now*22.0) return [1.0*k,0.17*k,0.10*k,1.0] }
   def f64 k=0.80+0.12*sin(now*2.2+float(t["home"]))
   [0.16*k,0.95*k,0.86*k,1.0]
}

fn _head(dict t,f64 now) {
   def c=_eye(t)
   def f64 a=float(t["yaw"])*0.01745329252
   def r=[cos(a),0.0,sin(a)],f=_aim(t)
   def u=_cross(r,f)
   def int wear=int(low(2.0,high(0.0,2.99*(1.0-float(t["hp"])/HP))))
   def str id="sentry head "+to_str(wear)
   _part(id,0,wear,0.0)
   _part("sentry neck",1,0,0.0)
   solid.place("sentry neck",c,r,[0.0,1.0,0.0],[sin(a),0.0,-cos(a)])
   solid.place(id,c,r,u,f)
   ;; The eye: a lens in the visor with a slit either side, a status bar on
   ;; each cheek and a light over the pack.
   def tint=_glow(t,now)
   def dim=[float(tint[0])*0.45,float(tint[1])*0.45,float(tint[2])*0.45,1.0]
   solid.box(_at(c,r,u,f,0.0,0.095,0.170),r,u,f,0.140,0.012,0.008,dim)
   solid.box(_at(c,r,u,f,0.0,0.095,0.172),r,u,f,0.046,0.032,0.012,tint)
   solid.box(_at(c,r,u,f,0.0,0.095,0.172),r,u,f,0.032,0.046,0.012,tint)
   def core=[0.45+0.55*float(tint[0]),0.45+0.55*float(tint[1]),0.45+0.55*float(tint[2]),1.0]
   solid.box(_at(c,r,u,f,0.0,0.095,0.176),r,u,f,0.018,0.018,0.012,core)
   for side in [-1.0,1.0] { solid.box(_at(c,r,u,f,float(side)*0.169,0.120,-0.015),r,u,f,0.003,0.010,0.130,dim) }
   solid.box(_at(c,r,u,f,0.0,0.164,-0.256),r,u,f,0.040,0.008,0.004,tint)
   if float(t["flash"])>0.0 {
      solid.box(_at(c,r,u,f,0.0,-0.04,0.64),r,u,f,0.05,0.05,0.18,[1.0,0.92,0.62,1.0])
      solid.box(_at(c,r,u,f,0.0,-0.04,0.61),r,u,f,0.17,0.035,0.05,[1.0,0.72,0.30,1.0])
      solid.box(_at(c,r,u,f,0.0,-0.04,0.61),r,u,f,0.035,0.17,0.05,[1.0,0.72,0.30,1.0])
   }
}

;; Sample from the respawn clock so pause and replay never integrate twice.
;; The pod leaves the mount on the incoming ray, lands on its side, then
;; makes one smaller bounce while the chassis folds underneath it.
fn wreck_pose(dict t) dict {
   def f64 age=high(0.0,RESPAWN-float(t["dead"]))
   def f64 height=float(t["mount"]),k=float(t.get("kick",1.0))
   def f64 lift=1.72*k
   def f64 land=(lift+sqrt(lift*lift+19.62*(height-0.18)))/9.81
   def f64 flight=low(land,age),after=high(0.0,age-land)
   def f64 bounce=high(0.0,after*(1.12*k-4.905*after))
   def f64 dy=high(0.18,height+flight*(lift-4.905*flight))+bounce
   def f64 travel=1.75*k*(flight+0.38*low(0.32,after))
   def p=t["p"],dir=t.get("push",[1.0,0.0])
   def centre=[float(p[0])+travel*float(dir[0]),float(p[1])+dy,float(p[2])+travel*float(dir[1])]
   def f64 u=flight/land,turn=u*(2.0-u)
   def f64 yaw=float(t["yaw"])*0.01745329252+turn*1.95*k
   def f64 tilt=float(t["pitch"])*0.01745329252*(1.0-u)+0.29*sin(6.2831853*u)
   def f64 roll=7.85398163*turn+bounce*2.7
   def f=[sin(yaw)*cos(tilt),sin(tilt),-cos(yaw)*cos(tilt)]
   def r=[cos(yaw)*cos(roll)-sin(yaw)*sin(tilt)*sin(roll),cos(tilt)*sin(roll),sin(yaw)*cos(roll)+cos(yaw)*sin(tilt)*sin(roll)]
   def f64 drop=low(1.0,age/0.32),recoil=high(0.0,age-0.32)
   def f64 plate=PLATE+float(t["bob"])
   def f64 y=plate+(0.14-plate)*drop*drop+high(0.0,recoil*(0.78-4.9*recoil))
   {"pod":centre,"r":r,"u":_cross(r,f),"f":f,"age":age,"plate":float(p[1])+y,"fold":drop*drop}
}

fn _wreck(dict t,dict pose) {
   _part("sentry head 2",0,2,0.0)
   solid.place("sentry head 2",pose["pod"],pose["r"],pose["u"],pose["f"])
   def f64 age=float(pose["age"])
   if age>1.3 { return }
   def c=_eye(t),p=t["p"]
   ;; Bright chips arc away from the darker pod. Stagger lifetimes and
   ;; stop drawing at floor contact rather than reflecting through the floor.
   for i in range(13) {
      def f64 seed=float(i)+float(t["home"]),speed=1.4+_hash(seed)*2.3
      def f64 a=seed*2.39996,dx=cos(a),dz=sin(a)
      def f64 y=float(c[1])+age*(speed-5.8*age)
      if y<float(p[1])+0.025 { continue }
      def f64 size=0.024*(1.0-age/1.3)
      def f64 angle=age*(11.0+speed*3.0)
      def centre=[float(c[0])+dx*age*speed*0.68,y,float(c[2])+dz*age*speed*0.68]
      def r=[dz,0.0,-dx],f=[dx*cos(angle),sin(angle),dz*cos(angle)]
      def color=i%3==0 ? STEEL : [1.0,0.28+0.6*high(0.0,1.0-age*2.0),0.065,1.0]
      solid.box(centre,r,_cross(r,f),f,size*1.4,size,4.0*size,color)
   }
}

fn draw(dict d) {
   "Draws the sentries through `solid`; a broken one leaves its mast, or its hull sunk on splayed legs."
   def f64 now=float(d.get("lab_time",0.0))
   for t in _list(d) {
      def p=t["p"]
      def f64 x=float(p[0]),y=float(p[1]),z=float(p[2])
      def bool dead=float(t["dead"])>0.0
      def f64 reach=dead ? 3.4 : 1.5
      if !gfx.world_box_visible(x,y+1.4,z,reach,1.9,reach) { continue }
      mut f64 level=PLATE+float(t["bob"]),fold=0.0
      if dead {
         def pose=wreck_pose(t)
         _wreck(t,pose)
         level=float(pose["plate"])-y fold=float(pose["fold"])
      }
      if _walker(t) {
         def f64 plate=y+level,w=float(t["walk"])*0.01745329252
         def r=[cos(w),0.0,sin(w)],f=[sin(w),0.0,-cos(w)],up=[0.0,1.0,0.0]
         _part("sentry hull",2,0,0.0) _part("sentry thigh",3,0,0.0) _part("sentry shin",4,0,0.0) _part("sentry foot",5,0,0.0)
         solid.place("sentry hull",[x,plate,z],r,up,f)
         def all=legs(t,plate,fold)
         for i in range(3) {
            def leg=all[i],dir=_flat(float(t["walk"])+_leg_deg(i),1.0)
            _bone("sentry thigh",leg[0],leg[1],dir)
            _bone("sentry shin",leg[1],leg[2],dir)
            solid.place("sentry foot",leg[2],[float(dir[1]),0.0,-float(dir[0])],up,[float(dir[0]),0.0,float(dir[1])])
         }
         if !dead { _head(t,now) }
         continue
      }
      def f64 pole=float(t["pole"])
      def str mast="sentry mast "+to_str(pole)
      _part(mast,6,0,pole)
      solid.place(mast,p,[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0])
      if !dead { _head(t,now) }
   }
}

fn block(dict d,dict b) {
   "Sentries are solid to the walker, a broken one's base too: push it out to 0.5 m from the post."
   def f64 foot=float(b["y"])-0.18,reach=0.31+0.19
   for t in _list(d) {
      def p=t["p"]
      def f64 top=float(t["dead"])>0.0 ? 0.28 : float(t["mount"])+0.3
      if foot>float(p[1])+top-0.2 || foot+1.6<float(p[1]) { continue }
      def f64 dx=float(b["x"])-float(p[0]),dz=float(b["z"])-float(p[2])
      def f64 d2=dx*dx+dz*dz
      if d2>=reach*reach { continue }
      def f64 dist=sqrt(high(d2,1e-8))
      def f64 nx=d2>1e-8 ? dx/dist : 1.0,nz=d2>1e-8 ? dz/dist : 0.0
      b["x"]=float(p[0])+nx*reach b["z"]=float(p[2])+nz*reach
      def f64 into=float(b["vx"])*nx+float(b["vz"])*nz
      if into<0.0 { b["vx"]=float(b["vx"])-into*nx b["vz"]=float(b["vz"])-into*nz }
   }
}

fn shots(dict d) list {
   "Sentry rounds in flight: {from, to, t}."
   d.get("sentry_shots",[])
}
