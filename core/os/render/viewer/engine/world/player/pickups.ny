;; Pickups on the practice grounds: health, shield and a speed burst.
;; Each floats and turns over a small base; walking through one takes it
;; and it comes back after RESPAWN seconds. Drawn as faceted solids, so
;; no model file is needed; the base pads are part of the map.
module core.os.render.viewer.engine.world.player.pickups(spots,update,draw,hazards,checkpoints,recall,pose,HEALTH)
use core
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render as gfx
use core.math (sqrt,sin,cos,abs)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.parts.pennant as pennant
use core.common as cmn

def int HEALTH=0
def int SHIELD=1
def int SPEED=2

;; Power: guns hit 1.5 times as hard for POWER seconds (training._round_scale).
def int POWER=3
def f64 POWER_TIME=10.0

;; Jump: take-offs 30% faster (about 1.7 times the height) for JUMP_TIME
;; seconds, through the controller's jump_scale.
def int JUMP=4
def f64 JUMP_TIME=12.0

;; Armour: every harm is halved for ARMOUR_TIME seconds (vitals.harm).
def int ARMOUR=5
def f64 ARMOUR_TIME=15.0
def f64 RESPAWN=20.0
def f64 BOOST=8.0

;; [kind, x, floor y, z]. Filled on first use (a module list literal can
;; read back empty on the AOT route).
mut list _spots=[]

fn spots() list {
   "Every pickup as [kind, x, floor y, z]."
   _fresh()
   if _spots.len==0 && island.halls() {
      ;; In the halls: the training wing, two beside the pool, and four on
      ;; the decks of the climbing course (the lookouts, the run deck, the
      ;; bell stone). Each height is the top of what it stands on. The
      ;; terrain scene has none.
      _spots=[[HEALTH,76.4,0.1,16.4],[SHIELD,76.4,0.1,34.6],
         [HEALTH,10.0,4.6,-74.0],[SPEED,-2.0,1.7,-78.5],[SHIELD,51.5,4.6,-59.5],
         [SPEED,66.0,0.1,-10.5],[HEALTH,49.1,2.4,-19.5],[POWER,77.0,0.1,21.5],[JUMP,62.0,0.1,-10.5],[ARMOUR,64.0,0.1,-10.5],
         [HEALTH,-4.0,0.1,30.0],[SHIELD,-4.0,0.1,34.0]]
   }
   _spots
}

;; Checkpoints as [x, floor y, z, yaw]: walking within a metre of one
;; makes it current; J (or holding Y on a pad) returns there.
mut list _flags=[]

;; island.halls() when the lists were built: a scene change rebuilds them.
mut bool _built_halls=false

fn _fresh() {
   if _built_halls!=island.halls() { _built_halls=island.halls() _spots=[] _flags=[] }
}

fn checkpoints() list {
   "Every checkpoint as [x, floor y, z, yaw]."
   _fresh()
   if _flags.len==0 {
      ;; The terrain's at its start; the lab's at the range and the yard.
      _flags=island.halls() ? [[77.2,0.1,25.5,-90.0],[74.5,0.1,-8.5,-90.0]] : [[-7.8,-0.85,-20.0,180.0]]
   }
   _flags
}

fn recall(dict d,dict b,dict sim) bool {
   "Put the player back at the current checkpoint, standing still and facing its way."
   mut int at=int(d.get("checkpoint",-1))
   if at<0 { return false }
   ;; A save from a build with more checkpoints falls back to the first.
   if at>=checkpoints().len { at=0 d["checkpoint"]=0 }
   def c=checkpoints()[at]
   b["x"]=float(c[0]) b["y"]=float(c[1])+0.19 b["z"]=float(c[2])
   b["vx"]=0.0 b["vy"]=0.0 b["vz"]=0.0
   b["hook"]=false b["on_rope"]=false b["gliding"]=false b["wall"]=0.0 b["slide"]=0.0
   b["yaw"]=float(c[3]) b["feet"]=float(c[3]) sim["yaw"]=float(c[3]) sim["target_yaw"]=float(c[3])
   d["warp"]=int(d.get("warp",0))+1
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[checkpoint] back to",at) }
   true
}

;; Hazard floors as [x0, x1, z0, z1, top y, rate per second, kind].
;; BURN harms while stood on. SHOCK harms only while live (SHOCK_ON of
;; every SHOCK_CYCLE seconds), so a timed crossing takes nothing. TAR
;; harms nothing but halves the pace and cuts the take-off to 60%.
def int BURN=0
def int SHOCK=1
def int TAR=2
def f64 SHOCK_CYCLE=2.5
def f64 SHOCK_ON=1.0
mut list _hot=[]

fn hazards() list {
   "Floor areas that burn while stood on."
   ;; All in the drill yard (Training): lab only.
   if !island.halls() { return [] }
   if _hot.len==0 {
      _hot=[[39.0,50.0,-5.7,-3.3,0.11,0.30,BURN],
         [53.5,56.5,-7.3,-5.3,0.11,0.50,SHOCK],
         [57.0,59.6,-7.3,-5.3,0.11,0.0,TAR]]
   }
   _hot
}

fn _shock_live(f64 t) bool {
   ;; On for SHOCK_ON seconds out of every SHOCK_CYCLE.
   def f64 phase=t-SHOCK_CYCLE*float(int(t/SHOCK_CYCLE))
   phase<SHOCK_ON
}

fn _tint(int kind) list {
   if kind==HEALTH { return [0.35,0.95,0.55,1.0] }
   if kind==SHIELD { return [0.40,0.70,1.00,1.0] }
   if kind==POWER { return [0.78,0.42,1.00,1.0] }
   if kind==JUMP { return [0.45,1.00,0.85,1.0] }
   if kind==ARMOUR { return [0.92,0.92,0.98,1.0] }
   [1.00,0.70,0.25,1.0]
}

fn update(dict d,dict b,f64 dt) {
   "Take what the player walks through and run the timers."
   def all=spots()
   if !d.contains("pickups") { mut list t=[] for s in all { t=t.append(0.0) } d["pickups"]=t }
   def list wait=d["pickups"]
   def v=d.get("vitals_ref",{})
   def f64 bx=float(b["x"]),by=float(b["y"])-0.18,bz=float(b["z"])
   mut int i=0
   while i<all.len {
      def s=all[i]
      if float(wait[i])>0.0 { wait[i]=high(0.0,float(wait[i])-dt) i+=1 continue }
      def f64 dx=bx-float(s[1]),dz=bz-float(s[3]),dy=by-float(s[2])
      if dx*dx+dz*dz<0.81 && dy> -0.4 && dy<1.6 {
         def int kind=int(s[0])
         wait[i]=RESPAWN
         d["picked"]=int(d.get("picked",0))+1
         d["picked_kind"]=kind
         if kind==SPEED { b["boost"]=BOOST }
         if kind==POWER { d["power"]=POWER_TIME }
         if kind==JUMP { b["leap"]=JUMP_TIME }
         if kind==ARMOUR { d["armour"]=ARMOUR_TIME }
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[pickup] kind",kind,"at",i) }
         d["pickup_apply"]=kind
      }
      i+=1
   }
   ;; Checkpoints: the nearest one within reach becomes current.
   def flags=checkpoints()
   mut int k=0
   while k<flags.len {
      def c=flags[k]
      def f64 fx=bx-float(c[0]),fz=bz-float(c[2])
      if fx*fx+fz*fz<1.0 && abs(by-float(c[1]))<1.0 && int(d.get("checkpoint",-1))!=k {
         d["checkpoint"]=k
         d["picked"]=int(d.get("picked",0))+1
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[checkpoint] set",k) }
      }
      k+=1
   }
   ;; Standing on a hot floor: the training update turns this into harm.
   mut f64 burn=0.0
   mut f64 drag=1.0
   mut bool shocked=false
   def bool live=_shock_live(float(d.get("lab_time",0.0)))
   for h in hazards() {
      if bx>float(h[0]) && bx<float(h[1]) && bz>float(h[2]) && bz<float(h[3]) && by<float(h[4])+0.25 && b.get("ground",false) {
         def int kind=int(h[6])
         if kind==TAR { drag=0.5 }
         elif kind==SHOCK { if live { burn+=float(h[5])*dt shocked=true } }
         else { burn+=float(h[5])*dt }
      }
   }
   d["burn"]=burn
   d["shocked"]=shocked
   if drag<1.0 && !d.get("in_tar",false) && cmn.env_truthy("NY_TARGET_TRACE") { print("[hazard] tar at",bx,bz) }
   if shocked && !d.get("was_shocked",false) && cmn.env_truthy("NY_TARGET_TRACE") { print("[hazard] shock at",bx,bz,"t",d.get("lab_time",0.0)) }
   d["in_tar"]=drag<1.0
   d["was_shocked"]=shocked
   ;; A speed burst eases out over its last second.
   def f64 boost=high(0.0,float(b.get("boost",0.0))-dt)
   b["boost"]=boost
   b["pace_scale"]=(1.0+0.35*low(1.0,boost))*drag
   def f64 leap=high(0.0,float(b.get("leap",0.0))-dt)
   b["leap"]=leap
   mut f64 rise=1.0
   if leap>0.0 { rise=1.3 }
   if drag<1.0 { rise=rise*0.6 }
   b["jump_scale"]=rise
}

;; An octahedron: four upper and four lower faces, lit by hand so it reads
;; as a solid with the unlit batch (top faces bright, lower faces darker).
fn _gem(f64 x,f64 y,f64 z,f64 r,f64 turn,list tint) {
   ;; Written straight into the solid batch, no point lists per face.
   def f64 h=r*1.3
   mut int k=0
   while k<4 {
      def f64 a=turn+1.5707963*float(k),b=a+1.5707963
      def f64 px=x+r*cos(a),pz=z+r*sin(a),qx=x+r*cos(b),qz=z+r*sin(b)
      def f64 lit=0.75+0.25*float(k%2)
      def int up=solid.pack([float(tint[0])*lit,float(tint[1])*lit,float(tint[2])*lit,1.0])
      def int down=solid.pack([float(tint[0])*lit*0.55,float(tint[1])*lit*0.55,float(tint[2])*lit*0.55,1.0])
      solid.vertex(x,y+h,z,up) solid.vertex(px,y,pz,up) solid.vertex(qx,y,qz,up)
      solid.vertex(x,y-h,z,down) solid.vertex(qx,y,qz,down) solid.vertex(px,y,pz,down)
      k+=1
   }
}

fn _floor(f64 x0,f64 x1,f64 z0,f64 z1,f64 y,list tone) {
   ;; Both windings, so the patch reads from either side.
   def int c=solid.pack(tone)
   solid.vertex(x0,y,z0,c) solid.vertex(x1,y,z0,c) solid.vertex(x1,y,z1,c)
   solid.vertex(x0,y,z0,c) solid.vertex(x1,y,z1,c) solid.vertex(x0,y,z1,c)
   solid.vertex(x0,y,z1,c) solid.vertex(x1,y,z1,c) solid.vertex(x1,y,z0,c)
   solid.vertex(x0,y,z1,c) solid.vertex(x1,y,z0,c) solid.vertex(x0,y,z0,c)
}

fn _hazard_floors(f64 now) {
   ;; The shock plate: steel with cross bars that glow blue while live and
   ;; flash white for the first tenth of a second. Tar: a dark brown sheet
   ;; with slow lighter blisters.
   def bool live=_shock_live(now)
   for h in hazards() {
      def int kind=int(h[6])
      if kind==BURN { continue }
      def f64 x0=float(h[0]),x1=float(h[1]),z0=float(h[2]),z1=float(h[3]),y=float(h[4])+0.004
      if !gfx.world_box_visible((x0+x1)*0.5,y,(z0+z1)*0.5,(x1-x0)*0.5+0.15,0.02,(z1-z0)*0.5+0.15) { continue }
      if kind==SHOCK {
         _floor(x0,x1,z0,z1,y,[0.20,0.22,0.26,1.0])
         def f64 phase=now-SHOCK_CYCLE*float(int(now/SHOCK_CYCLE))
         mut list glow=[0.12,0.16,0.22,1.0]
         if live { glow=[0.35,0.70,1.00,1.0] }
         if live && phase<0.1 { glow=[0.90,0.96,1.00,1.0] }
         if !live && phase>SHOCK_CYCLE-0.4 { glow=[0.22,0.34,0.50,1.0] }
         mut f64 x=x0+0.25
         while x<x1 { _floor(x-0.04,x+0.04,z0+0.1,z1-0.1,y+0.002,glow) x+=0.5 }
         _floor(x0,x1,z0,z0+0.08,y+0.003,[0.95,0.72,0.18,1.0])
         _floor(x0,x1,z1-0.08,z1,y+0.003,[0.95,0.72,0.18,1.0])
      } else {
         _floor(x0,x1,z0,z1,y,[0.10,0.07,0.05,1.0])
         mut int k=0
         while k<7 {
            def f64 fx=x0+(x1-x0)*(0.12+0.76*float((k*37)%100)/100.0),fz=z0+(z1-z0)*(0.15+0.7*float((k*61)%100)/100.0)
            def f64 r=0.06+0.05*(0.5+0.5*sin(now*0.9+float(k)*1.7))
            _floor(fx-r,fx+r,fz-r,fz+r,y+0.002,[0.20,0.15,0.10,1.0])
            k+=1
         }
      }
   }
}

fn pose(dict d,int i,f64 now) list {
   "Pickup i as [x, y, z, scale, turn] while it shows (scale grows over the last second of its respawn), empty while it is away."
   def all=spots()
   if i<0 || i>=all.len { return [] }
   def wait=d.get("pickups",[])
   def f64 left=wait.len>i ? float(wait[i]) : 0.0
   def f64 grow=left<=0.0 ? 1.0 : (left<1.0 ? 1.0-left : 0.0)
   if grow<=0.0 { return [] }
   def s=all[i]
   def f64 bob=0.08*sin(now*2.2+float(i))
   [float(s[1]),float(s[2])+0.85+bob,float(s[3]),grow,now*1.6+float(i)]
}

fn draw(dict d,f64 now,bool model_health=false) {
   "Floating gems for the pickups that are up; a growing one as each returns. With model_health the caller draws health as a model instead. Checkpoint posts, the current one with a raised bronze flag. The shock plate and tar floors."
   _hazard_floors(now)
   def flags=checkpoints()
   mut int k=0
   while k<flags.len {
      def c=flags[k]
      ;; The post stands 1.6 m to the right of the stand spot, so the
      ;; first checkpoint (the spawn) does not put a pole in the player.
      def f64 yaw=float(c[3])*0.017453292519943295
      def f64 x=float(c[0])+cos(yaw)*1.6,y=float(c[1]),z=float(c[2])+sin(yaw)*1.6
      if !gfx.world_box_visible(x,y+1.0,z,1.0,1.5,1.0) { k+=1 continue }
      def bool on=int(d.get("checkpoint",-1))==k
      solid.line([x,y,z],[x,y+2.1,z],[0.16,0.17,0.19,1.0],0.05)
      mut f64 top=y+1.15
      if on { top=y+2.08 }
      mut list tone=[0.55,0.57,0.60,1.0]
      if on { tone=[0.95,0.66,0.26,1.0] }
      pennant.draw(k,x,top,z,0.40,0.70,now,tone,d.get("eye",0))
      k+=1
   }
   def all=spots()
   mut int i=0
   while i<all.len {
      def int kind=int(all[i][0])
      if model_health && kind==HEALTH { i+=1 continue }
      def at=pose(d,i,now)
      if at.len==5 && gfx.world_box_visible(float(at[0]),float(at[1]),float(at[2]),0.4,0.4,0.4) {
         _gem(float(at[0]),float(at[1]),float(at[2]),0.16*float(at[3]),float(at[4]),_tint(kind))
      }
      i+=1
   }
}
