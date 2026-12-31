;; Everything on the range that explodes: fuel barrels, grenades, stuns, sticky
;; charges and rockets, and the one blast they all share.
module core.os.render.viewer.engine.world.range.blasts(BARREL_R, BARREL_H, fuel, barrel_hit, barrel_shot, ignite, grenades, resupply, launch, rockets, barrel_block, barrels_tick)
use core
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.exhibits.sandbox as lab
use core.common as cmn
use core.os (ticks)
use core.os.render.viewer.engine.world.player.pickups as pickups
use core.os.render.viewer.engine.world.range.turrets as turrets
use core.os.render.viewer.engine.world.parts.doors as doors
use core.os.render.viewer.engine.world.parts.glass as glass
use core.os.render.viewer.engine.world.car.lot as lot
use core.os.render.viewer.engine.world.range.smoke as smoke
use core.os.render.viewer.engine.world.player.progress as progress
use core.math (sqrt,abs)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.math.physics.controller as controller
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qrotate,qinverse)
use core.os.render.viewer.engine.world.weapons.loose as loose
use core.os.render.viewer.engine.world.player.vitals as vitals
use core.os.render.viewer.engine.world.range.targets as lanes

;; Explosive barrels on the range. The first hit sets one burning for 1.4 s,
;; a second hit while it burns sets it off at once. A blast reaches 5.5 m for
;; targets and 6 m for the player, shoves both, and lights barrels within
;; 3.2 m on short fuses, so they go off in a chain. Each comes back after 9 s.
def f64 BARREL_R=0.29
def f64 BARREL_H=0.88

;; On the range dividers, between the lanes and clear of the movers.
mut list _barrel_spots=[[50.0,21.5],[47.0,25.5],[54.0,25.5],[55.0,29.5]]

fn fuel(dict d,ptr q,ptr tree) list {
   ;; The range is in the training wing, on the lab floor: lab only.
   if d.contains("barrels") { return d["barrels"] }
   mut list out=[]
   def f64 floor=0.0
   for spot in _barrel_spots {
      if !island.halls() { break }
      def f64 x=float(spot[0]),z=float(spot[1])
      def f64 top=floor+3.0
      mut f64 y=floor
      if tree && cast.sphere(q,tree,x,top,z,0.0,-6.0,0.0,0.05) { y=top-6.0*cast.fraction(q)-0.05 }
      out=out.append({"p":[x,y,z],"home":[x,y,z],"q":[0.0,0.0,0.0,1.0],"lit":false,"fuse":0.0,"gone":0.0,"body":0})
   }
   d["barrels"]=out
   out
}

;; Distance along the ray to a barrel's wall or either end cap, or `limit` on a miss.
fn barrel_hit(dict barrel,list start,list dir,f64 limit) f64 {
   ;; In the drum's own frame (it may lie on its side): base at the
   ;; origin, axis along y.
   def inv=qinverse(barrel.get("q",[0.0,0.0,0.0,1.0]))
   def ls=qrotate(inv,vec.vsub(start,barrel["p"])),ld=qrotate(inv,dir)
   return _drum_hit(ls,ld,limit)
}

fn _drum_hit(list start,list dir,f64 limit) f64 {
   def f64 ox=float(start[0]),oy=float(start[1]),oz=float(start[2])
   def f64 dx=float(dir[0]),dy=float(dir[1]),dz=float(dir[2])
   def f64 r2=BARREL_R*BARREL_R,a=dx*dx+dz*dz
   mut f64 best=limit
   if a>1e-10 {
      def f64 b=ox*dx+oz*dz,disc=b*b-a*(ox*ox+oz*oz-r2)
      if disc>=0.0 {
         def f64 root=sqrt(disc)
         for side in [-root,root] {
            def f64 t=(float(side)-b)/a,y=oy+dy*t
            if t>=0.0 && t<best && y>=0.0 && y<=BARREL_H { best=t }
         }
      }
   }
   if abs(dy)>1e-8 {
      for cap in [0.0,BARREL_H] {
         def f64 t=(float(cap)-oy)/dy,x=ox+dx*t,z=oz+dz*t
         if t>=0.0 && t<best && x*x+z*z<=r2 { best=t }
      }
   }
   best
}

;; A hit can arrive before the first physics tick or after a loose slot
;; was reclaimed. Spawn at the current tilted pose, never back at home.
fn _body(dict set,dict barrel) int {
   def int id=int(barrel.get("body",0))
   if id!=0 && loose.frame(set,id).len==2 { return id }
   def rot=barrel.get("q",[0.0,0.0,0.0,1.0])
   def centre=vec.vadd(barrel["p"],qrotate(rot,[0.0,BARREL_H*0.5+0.003,0.0]))
   def int next=loose.toss(set,"barrel",centre,rot,[BARREL_R*0.92,BARREL_H*0.5,BARREL_R*0.92],14.0,[0.0,0.0,0.0],[0.0,0.0,0.0])
   if next!=0 { loose.settle(set,next) }
   barrel["body"]=next
   next
}

fn barrel_shot(dict d,dict barrel,list at,list dir,int held) {
   if float(barrel["gone"])>0.0 { return }
   if d.contains("loose") {
      def int id=_body(d["loose"],barrel)
      def f64 kick=held==3 ? 52.0 : (held==2 ? 18.0 : 32.0)
      if id!=0 { loose.strike(d["loose"],id,at,vec.vscale(dir,kick)) }
   }
   ignite(barrel,barrel["lit"] ? 0.0 : 1.4)
}

fn ignite(dict barrel,f64 fuse) {
   if float(barrel["gone"])>0.0 { return }
   if !barrel["lit"] { barrel["lit"]=true barrel["fuse"]=fuse }
   elif float(barrel["fuse"])>fuse { barrel["fuse"]=fuse }
}

fn _explode(dict state,dict d,dict b,int i) {
   def barrels=d["barrels"]
   def barrel=barrels[i]
   barrel["lit"]=false barrel["gone"]=9.0
   def p=barrel["p"]
   def centre=vec.vadd(p,qrotate(barrel.get("q",[0.0,0.0,0.0,1.0]),[0.0,0.45,0.0]))
   if int(barrel.get("body",0))!=0 { loose.take(d["loose"],int(barrel["body"])) barrel["body"]=0 }
   _blast(state,d,b,centre,"Barrel",i)
}

;; A blast at `centre`: targets within 5.5 m fall away from it, the player
;; within 6 m is thrown and hurt, loose things fly, and barrels within
;; 3.2 m catch (all but `skip`, the barrel that went off).
fn _blast(dict state,dict d,dict b,list centre,str blame,int skip) {
   def barrels=d.get("barrels",[])
   d["blasts"]=d.get("blasts",[]).append(centre)
   glass.blast(d,centre,6.0)
   smoke.burst(centre,d["loose"]["query"],state.get("tree",0),blame=="Car" ? 1.35 : 1.0)
   lot.blast(centre,6.5)
   d["booms"]=int(d.get("booms",0))+1
   d["boom_at"]=centre
   turrets.blast(d,centre,5.5,160.0,blame)
   for k in range(d["targets"].len) {
      def target=d["targets"][k]
      def at=lanes.board(target)
      def f64 dx=float(at[0])-float(centre[0]),dz=float(at[2])-float(centre[2])
      def f64 r=sqrt(dx*dx+dz*dz)
      if r>=5.5 || r<1e-4 { continue }
      def f64 near=1.0-r/5.5
      d["blame"]=blame
      lanes.fall(d,k,[dx/r,0.0,dz/r],at,64.0*near*near+6.0)
      d["blame"]=""
   }
   def f64 px=float(b["x"])-float(centre[0]),py=float(b["y"])+0.9-float(centre[1]),pz=float(b["z"])-float(centre[2])
   def f64 r=sqrt(px*px+py*py+pz*pz)
   if r<6.0 {
      def f64 near=1.0-r/6.0
      def f64 flat=high(0.3,sqrt(px*px+pz*pz))
      b["vx"]=float(b["vx"])+px/flat*9.0*near
      b["vz"]=float(b["vz"])+pz/flat*9.0*near
      ;; A blast below the chest lifts off the ground like a spring pad; the
      ;; player's own rocket lifts twice as hard (rocket jump).
      def f64 lift=(blame=="Launcher" ? 9.0 : 4.5)*near
      if py>0.0 && lift>2.0 {
         b["vy"]=high(float(b["vy"]),lift) b["ground"]=false b["launched"]=false b["air"]=0.01 b["grace"]=0.0
      } else { b["vy"]=float(b["vy"])+4.5*near }
      b["kick"]=float(b.get("kick",0.0))+0.8*near
      ;; The player's own rocket hurts at 35%, so a rocket jump costs about
      ;; a third of the shield instead of all of it.
      if vitals.harm(state,1.1*near*near*(blame=="Launcher" ? 0.35 : 1.0)) { b["collapse_pending"]=true }
   }
   d["quake"]=high(float(d.get("quake",0.0)),low(1.0,1.4-r/12.0))
   ;; Everything loose within 6 m is thrown outward and up.
   def set=d.get("loose",{})
   if set.len>0 {
      for item in set["items"] {
         def pose=loose.frame(set,int(item["id"]))
         if pose.len!=2 { continue }
         def away=vec.vsub(pose[0],centre)
         def f64 dist=sqrt(vec.vdot(away,away))
         if dist>6.0 || dist<1e-4 { continue }
         def f64 near=1.0-dist/6.0
         def push=vec.vadd(vec.vscale(away,95.0*near/dist),[0.0,55.0*near,0.0])
         loose.strike(set,int(item["id"]),vec.vadd(pose[0],[0.0,-0.05,0.0]),push)
      }
   }
   for j in range(barrels.len) {
      if j==skip { continue }
      def other=barrels[j]
      def q=other["p"]
      def f64 ox=float(q[0])-float(centre[0]),oz=float(q[2])-float(centre[2])
      if ox*ox+oz*oz<3.2*3.2 { ignite(other,0.22+0.08*float(j)) }
   }
}

;; Grenades: V (D-pad up on a pad) throws one along the view, lobbed a
;; little high and carrying the body's speed. It is a small loose body, so
;; it bounces and rolls, and goes off after a 2.2 s fuse with a barrel's
;; blast. Three are carried; one comes back every 8 s.
def int NADES=3
def f64 FUSE=2.2

;; Stun grenades (Y): two carried, one back every 12 s, a 1.2 s fuse. No
;; damage: sentries within 9 m that see it go blind for up to 4 s, and a
;; player who sees it is whited out for up to 2.5 s, less looking away.
def int STUNS=2
def f64 STUN_FUSE=1.2
def f64 STUN_REACH=9.0

;; Smoke grenades (L, or LT and D-pad up): two carried, one back every 14 s.
;; They fill the space they land in for 15 s and hide whoever stands there.
def int SMOKES=2
def f64 SMOKE_FUSE=1.35

;; Remote charges (K): thrown more gently than a grenade, a charge grips
;; the first surface it strikes (its first sharp loss of speed) and stays
;; there; K again sets it off with a grenade's blast. Two carried, one out
;; at a time, one back every 15 s while none is out.
def int CHARGES=2
def f64 CHARGE_BACK=15.0

fn _palm(dict b,list eye,list forward) list {
   ;; Where the left hand lets go: ahead, a little left, at the brow.
   def f64 a=float(b["yaw"])*0.01745329252
   vec.vadd(vec.vadd(eye,vec.vscale(forward,0.55)),[-0.13*cos(a),-0.06,-0.13*sin(a)])
}

fn _let_go(dict b) {
   b["toss_from"]=float(b.get("toss_wind",0.0))
   b["toss_wind"]=0.0 b["toss_t"]=0.0
}

fn grenades(dict state,dict d,dict b,dict sim,list eye,list forward,ptr q,ptr tree,f64 dt) {
   def set=d.get("loose",{})
   if set.len==0 { return }
   mut int left=int(d.get("nades",NADES))
   if left<NADES {
      d["nade_regen"]=float(d.get("nade_regen",0.0))+dt
      if float(d["nade_regen"])>=8.0 { left+=1 d["nade_regen"]=0.0 }
   }
   ;; Cooking: pressing pulls the pin and the fuse runs while the key is
   ;; held; letting go throws with what is left (a tap throws a full fuse).
   ;; Held through the fuse, it goes off in the hand.
   def bool press=sim.get("key_v",false)
   def bool free=!b.get("on_ladder",false) && !b.get("on_rope",false)
   if press && !d.get("nade_held",false) && left>0 && free && !d.contains("cook") {
      left-=1
      d["cook"]=0.0
   }
   if d.contains("cook") {
      def f64 cook=float(d["cook"])+dt
      d["cook"]=cook
      if cook>=FUSE {
         _=d.remove("cook")
         d["notice"]="Held too long" d["notice_time"]=1.2
         _blast(state,d,b,vec.vadd(eye,vec.vscale(forward,0.4)),"Grenade",-1)
      } elif !press || !free {
         _=d.remove("cook")
         def start=_palm(b,eye,forward)
         def throw=vec.vadd(vec.vadd(vec.vscale(forward,10.5),[0.0,3.0,0.0]),[float(b["vx"]),float(b["vy"])*0.5,float(b["vz"])])
         def int id=loose.toss(set,"grenade",start,[0.0,0.0,0.0,1.0],[0.04,0.055,0.04],0.4,throw,[3.0,0.0,5.0])
         if id!=0 {
            ;; A quick tap (under 0.25 s) keeps the whole fuse.
            def f64 fuse=cook<0.25 ? FUSE : high(0.08,FUSE-cook)
            d["grenades"]=d.get("grenades",[]).append({"body":id,"fuse":fuse})
            d["swings"]=int(d.get("swings",0))+1 d["contact_sound"]=false _let_go(b)
            if cmn.env_truthy("NY_TARGET_TRACE") { print("[grenade] thrown",id,"left",left,"fuse",fuse) }
         }
      } elif cook>=0.25 {
         d["notice"]="Cooking  "+to_str(int((FUSE-cook)*10.0)/10)+"."+to_str(int((FUSE-cook)*10.0)%10)+" s" d["notice_time"]=0.15
      }
   }
   d["nade_held"]=press
   ;; The throwing arm: up while the fuse cooks, gone with the grenade.
   b["toss_t"]=low(9.0,float(b.get("toss_t",9.0))+dt)
   def f64 wind=float(b.get("toss_wind",0.0))
   b["toss_wind"]=d.contains("cook") ? low(1.0,wind+dt*6.5) : (float(b["toss_t"])<0.6 ? 0.0 : high(0.0,wind-dt*5.0))
   d["nades"]=left
   mut int stuns=int(d.get("stuns",STUNS))
   if stuns<STUNS {
      d["stun_regen"]=float(d.get("stun_regen",0.0))+dt
      if float(d["stun_regen"])>=12.0 { stuns+=1 d["stun_regen"]=0.0 }
   }
   def bool flick=sim.get("key_y",false)
   if flick && !d.get("stun_held",false) && stuns>0 && !b.get("on_ladder",false) && !b.get("on_rope",false) {
      stuns-=1
      def start=_palm(b,eye,forward)
      def throw=vec.vadd(vec.vadd(vec.vscale(forward,10.5),[0.0,3.0,0.0]),[float(b["vx"]),float(b["vy"])*0.5,float(b["vz"])])
      def int id=loose.toss(set,"stun",start,[0.0,0.0,0.0,1.0],[0.035,0.05,0.035],0.35,throw,[3.0,0.0,5.0])
      if id!=0 {
         d["grenades"]=d.get("grenades",[]).append({"body":id,"fuse":STUN_FUSE,"kind":"stun"})
         d["swings"]=int(d.get("swings",0))+1 d["contact_sound"]=false _let_go(b)
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[grenade] stun thrown",id,"left",stuns) }
      }
   }
   d["stun_held"]=flick
   d["stuns"]=stuns
   mut int smokes=int(d.get("smokes",SMOKES))
   if smokes<SMOKES {
      d["smoke_regen"]=float(d.get("smoke_regen",0.0))+dt
      if float(d["smoke_regen"])>=14.0 { smokes+=1 d["smoke_regen"]=0.0 }
   }
   def bool veil=sim.get("key_l",false)
   if veil && !d.get("smoke_held",false) && smokes>0 && !b.get("on_ladder",false) && !b.get("on_rope",false) {
      def start=_palm(b,eye,forward)
      def throw=vec.vadd(vec.vadd(vec.vscale(forward,10.0),[0.0,3.0,0.0]),[float(b["vx"]),float(b["vy"])*0.5,float(b["vz"])])
      def int id=loose.toss(set,"smoke",start,[0.0,0.0,0.0,1.0],[0.035,0.062,0.035],0.42,throw,[4.0,0.0,6.0])
      if id!=0 {
         smokes-=1
         d["grenades"]=d.get("grenades",[]).append({"body":id,"fuse":SMOKE_FUSE,"kind":"smoke"})
         d["swings"]=int(d.get("swings",0))+1 d["contact_sound"]=false _let_go(b)
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[grenade] smoke thrown",id,"left",smokes) }
      }
   }
   d["smoke_held"]=veil
   d["smokes"]=smokes
   smoke.update(dt)
   mut int charges=int(d.get("charges",CHARGES))
   if charges<CHARGES && int(d.get("charge_out",0))==0 {
      d["charge_regen"]=float(d.get("charge_regen",0.0))+dt
      if float(d["charge_regen"])>=CHARGE_BACK { charges+=1 d["charge_regen"]=0.0 }
   }
   def bool arm=sim.get("key_k",false)
   if arm && !d.get("charge_held",false) {
      def int out=int(d.get("charge_out",0))
      if out!=0 {
         def at=loose.frame(set,out)
         loose.take(set,out)
         d["charge_out"]=0
         if at.len==2 {
            if cmn.env_truthy("NY_TARGET_TRACE") { print("[charge] blast at",at[0]) }
            _blast(state,d,b,vec.vadd(at[0],[0.0,0.1,0.0]),"Charge",-1)
         }
      } elif charges>0 && !b.get("on_ladder",false) && !b.get("on_rope",false) {
         def start=_palm(b,eye,forward)
         def throw=vec.vadd(vec.vadd(vec.vscale(forward,8.0),[0.0,2.4,0.0]),[float(b["vx"]),float(b["vy"])*0.5,float(b["vz"])])
         def int id=loose.toss(set,"charge",start,[0.0,0.0,0.0,1.0],[0.07,0.025,0.05],0.6,throw,[1.5,0.0,1.0])
         if id!=0 {
            charges-=1
            d["charge_out"]=id d["charge_stuck"]=false d["charge_age"]=0.0 d["charge_v"]=0.0
            d["swings"]=int(d.get("swings",0))+1 d["contact_sound"]=false _let_go(b)
            if cmn.env_truthy("NY_TARGET_TRACE") { print("[charge] thrown",id,"left",charges) }
         }
      }
   }
   d["charge_held"]=arm
   d["charges"]=charges
   def int charge=int(d.get("charge_out",0))
   if charge!=0 {
      def mo=loose.motion(set,charge)
      if mo.len!=4 { d["charge_out"]=0 }
      elif d.get("charge_stuck",false) {
         loose.relocate(set,charge,d["charge_at"],[0.0,0.0,0.0],d["charge_q"],[0.0,0.0,0.0])
      } else {
         def v=mo[1]
         def f64 speed=sqrt(float(v[0])*float(v[0])+float(v[1])*float(v[1])+float(v[2])*float(v[2]))
         def f64 age=float(d.get("charge_age",0.0))+dt
         d["charge_age"]=age
         ;; A hit takes most of the speed in one step; a slow roll ends it too.
         if age>0.08 && (speed<0.55*float(d.get("charge_v",speed)) || speed<0.3) {
            d["charge_stuck"]=true d["charge_at"]=mo[0] d["charge_q"]=mo[2]
            loose.relocate(set,charge,mo[0],[0.0,0.0,0.0],mo[2],[0.0,0.0,0.0])
            if cmn.env_truthy("NY_TARGET_TRACE") { print("[charge] stuck at",mo[0],"after",age) }
         }
         d["charge_v"]=speed
      }
   }
   d["flashed"]=high(0.0,float(d.get("flashed",0.0))-dt/2.5)
   mut list live=[]
   for g in d.get("grenades",[]) {
      def f64 fuse=float(g["fuse"])-dt
      if fuse>0.0 { g["fuse"]=fuse live=live.append(g) continue }
      def at=loose.frame(set,int(g["body"]))
      loose.take(set,int(g["body"]))
      if at.len==2 {
         if g.get("kind","")=="stun" { _stun(d,b,eye,forward,q,tree,vec.vadd(at[0],[0.0,0.1,0.0])) }
         elif g.get("kind","")=="smoke" {
            smoke.puff(vec.vadd(at[0],[0.0,0.12,0.0]),q,tree)
            d["smoke_pops"]=int(d.get("smoke_pops",0))+1 d["smoke_at"]=at[0]
         }
         else {
            if cmn.env_truthy("NY_TARGET_TRACE") { print("[grenade] blast at",at[0]) }
            _blast(state,d,b,vec.vadd(at[0],[0.0,0.1,0.0]),"Grenade",-1)
         }
      }
   }
   d["grenades"]=live
}

;; Rockets from the Launcher muzzle: four carried, one back every 3 s,
;; 0.9 s between launches. A rocket flies at 34 m/s with a little drop and
;; goes off on the first thing it meets (world, target, sentry, drum,
;; loose body, door) or after 4 s, through _blast: the same splash as a
;; grenade, which also throws a player standing close (rocket jumps).
def int ROCKETS=4

fn _stun(dict d,dict b,list eye,list forward,ptr q,ptr tree,list at) {
   ;; Sentries in reach go blind; the player is whited out by distance and
   ;; by how squarely they face the burst, if nothing stands between.
   def int blind=turrets.stun(d,at,STUN_REACH,q,tree)
   def f64 dx=float(at[0])-float(eye[0]),dy=float(at[1])-float(eye[1]),dz=float(at[2])-float(eye[2])
   def f64 far=sqrt(dx*dx+dy*dy+dz*dz)
   mut f64 white=0.0
   if far<14.0 {
      def f64 face=far>0.01 ? (float(forward[0])*dx+float(forward[1])*dy+float(forward[2])*dz)/far : 1.0
      white=(1.0-far/14.0)*(0.25+0.75*high(0.0,face))
      if tree && far>0.3 && cast.ray(q,tree,eye[0],eye[1],eye[2],dx,dy,dz) && cast.fraction(q)<0.95 { white=0.0 }
   }
   d["flashed"]=high(float(d.get("flashed",0.0)),low(1.0,white*1.6))
   d["stun_fx"]=d.get("stun_fx",[]).append(at)
   d["stun_pops"]=int(d.get("stun_pops",0))+1
   d["stun_at"]=at
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[grenade] stun at",at,"sentries",blind,"flash",d["flashed"],"distance",far) }
}

;; Credits buy a resupply at any checkpoint post: U fills health, shield,
;; grenades, rockets and every magazine for RESUPPLY credits.
def int RESUPPLY=20
mut int _msg_tick=0

fn resupply(dict state,dict d,dict b,bool press,f64 dt) {
   ;; A message is for the reader, so it ages in real time: at 1% game speed a
   ;; two second hint stayed up for minutes.
   def int now=ticks()
   def f64 real=float(now-_msg_tick)*0.000000001
   _msg_tick=now
   d["post_msg_time"]=high(0.0,float(d.get("post_msg_time",0.0))-high(dt,low(0.1,real)))
   mut bool near=false
   for c in pickups.checkpoints() {
      def f64 dx=float(b["x"])-float(c[0]),dz=float(b["z"])-float(c[2])
      if dx*dx+dz*dz<2.6 && abs(float(b["y"])-float(c[1]))<1.4 { near=true }
   }
   d["at_post"]=near
   def bool edge=press && !d.get("buy_held",false)
   d["buy_held"]=press
   if !edge || !near { return }
   def int have=int(d.get("credits",0))
   if have<RESUPPLY {
      d["post_msg"]="Resupply needs "+to_str(RESUPPLY)+" credits, you have "+to_str(have)
   } else {
      d["credits"]=have-RESUPPLY
      def v=vitals.of(state)
      v["health"]=1.0 v["shield"]=1.0 v["hurt"]=0.0
      d["nades"]=NADES d["nade_regen"]=0.0
      d["stuns"]=STUNS d["stun_regen"]=0.0
      d["charges"]=CHARGES d["charge_regen"]=0.0
      d["smokes"]=SMOKES d["smoke_regen"]=0.0
      d["rockets"]=ROCKETS d["rocket_regen"]=0.0
      for t in d["tools"] { t["rounds"]=t["capacity"] }
      d["post_msg"]="Resupplied, -"+to_str(RESUPPLY)+" credits"
   }
   d["post_msg_time"]=1.6
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[resupply]",to_str(d["post_msg"]),"credits",d.get("credits",0)) }
}

def f64 ROCKET_SPEED=34.0

fn launch(dict d,dict b,list eye,list forward) {
   if float(d.get("rocket_wait",0.0))>0.0 || int(d.get("rockets",ROCKETS))<=0 { return }
   d["rockets"]=int(d.get("rockets",ROCKETS))-1
   d["rocket_wait"]=0.9
   def start=vec.vadd(eye,vec.vadd(vec.vscale(forward,0.75),[0.0,-0.1,0.0]))
   d["flying"]=d.get("flying",[]).append({"p":start,"v":vec.vscale(forward,ROCKET_SPEED),"t":0.0,"from":start})
   d["launches"]=int(d.get("launches",0))+1
   d["buffer"]=0.0 d["hot"]=1.0 d["ready"]=0.55
   controller.kick(b,0.45)
   d["punch_vp"]=float(d.get("punch_vp",0.0))+2.2*59.8
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[rocket] away",d["rockets"],"left") }
}

fn rockets(dict state,dict d,dict b,ptr q,ptr tree,f64 dt) {
   mut int left=int(d.get("rockets",ROCKETS))
   if left<ROCKETS {
      d["rocket_regen"]=float(d.get("rocket_regen",0.0))+dt
      if float(d["rocket_regen"])>=3.0 { left+=1 d["rocket_regen"]=0.0 }
   }
   d["rockets"]=left
   d["rocket_wait"]=high(0.0,float(d.get("rocket_wait",0.0))-dt)
   def flying=d.get("flying",[])
   if flying.len==0 { return }
   mut list live=[]
   for r in flying {
      def vel=vec.vadd(r["v"],[0.0,-2.0*dt,0.0])
      r["v"]=vel
      def step=vec.vscale(vel,dt)
      def f64 span=sqrt(vec.vdot(step,step))
      def p=r["p"]
      r["t"]=float(r["t"])+dt
      if span<1e-6 { live=live.append(r) continue }
      def dir=vec.vscale(step,1.0/span)
      mut f64 reach=span
      mut bool struck=false
      if tree && cast.sphere(q,tree,p[0],p[1],p[2],step[0],step[1],step[2],0.05) { reach=span*cast.fraction(q) struck=true }
      for i in range(d["targets"].len) {
         def f64 at=lanes.board_hit(d["targets"][i],p,dir,reach)
         if at<reach { reach=at struck=true }
      }
      def sentry=turrets.ray(d,p,dir,reach)
      if int(sentry[0])>=0 { reach=float(sentry[1]) struck=true }
      for barrel in fuel(d,q,tree) {
         if float(barrel["gone"])>0.0 { continue }
         def f64 at=barrel_hit(barrel,p,dir,reach)
         if at<reach { reach=at struck=true }
      }
      if d.contains("loose") {
         def hit=lab.ray(d["loose"],p,dir,reach)
         if int(hit[0])!=0 { reach=float(hit[1]) struck=true }
      }
      def door=doors.ray(d,p,dir,reach)
      if door[1].len==3 { reach=float(door[0]) struck=true }
      def wall=glass.wall_ray(d,p,dir,reach)
      if int(wall[0])>=0 { reach=float(wall[1]) struck=true }
      def metal=lot.ray(p,dir,reach)
      if metal.len>0 { reach=float(metal["t"]) struck=true }
      if struck || float(r["t"])>4.0 {
         def at=vec.vadd(p,vec.vscale(dir,high(0.0,reach-0.05)))
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[rocket] blast at",at,"after",r["t"],"s") }
         _blast(state,d,b,at,"Launcher",-1)
         continue
      }
      r["p"]=vec.vadd(p,step)
      live=live.append(r)
   }
   d["flying"]=live
}

;; Standing drums are solid to the walker: it slides round them. A shove
;; still reaches them through loose.walker, so a run into one rocks it.
fn barrel_block(dict d,dict b) {
   ;; The prop solver has already received the player's velocity. Do not
   ;; stop a dash or a flight on the barrel's previous render position.
   def f64 vx=float(b["vx"]),vz=float(b["vz"])
   if vx*vx+vz*vz>64.0 { return }
   def f64 foot=float(b["y"])-0.18,reach=BARREL_R+0.19
   for barrel in d.get("barrels",[]) {
      if float(barrel.get("gone",0.0))>0.0 { continue }
      def p=barrel["p"]
      def up=qrotate(barrel.get("q",[0.0,0.0,0.0,1.0]),[0.0,1.0,0.0])
      if float(up[1])<0.8 || foot>float(p[1])+BARREL_H-0.25 || foot+1.6<float(p[1]) { continue }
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

fn barrels_tick(dict state,dict d,dict b,f64 dt) {
   def barrels=d.get("barrels",[])
   def set=d.get("loose",{})
   ;; Cars that blew up: the same blast, which may light the next in the row.
   for at in lot.booms() {
      _blast(state,d,b,at,"Car",-1)
      progress.award(d,25,"Car destroyed")
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[car] boom",at) }
   }
   ;; Drums are loose bodies, so the gravity gun, shots and blasts move
   ;; them, as in Garry's Mod. A hard landing lights one, a very hard one
   ;; sets it off.
   if set.len>0 {
      for knock in set.get("knocks",[]) {
         if knock.len<3 || to_str(knock[0])!="barrel" { continue }
         for barrel in barrels {
            if int(barrel.get("body",0))!=int(knock[2]) { continue }
            def f64 hard=float(knock[1])
            if hard>7.5 { ignite(barrel,0.05) if barrel["lit"] { barrel["fuse"]=low(float(barrel["fuse"]),0.05) } }
            elif hard>4.0 { ignite(barrel,1.4) }
         }
      }
   }
   for i in range(barrels.len) {
      def barrel=barrels[i]
      if set.len>0 && float(barrel["gone"])<=0.0 {
         mut list pose=loose.frame(set,int(barrel.get("body",0)))
         if pose.len!=2 { pose=loose.frame(set,_body(set,barrel)) }
         if pose.len==2 {
            barrel["q"]=pose[1]
            barrel["p"]=vec.vsub(pose[0],qrotate(pose[1],[0.0,BARREL_H*0.5,0.0]))
         }
      }
      ;; Without a body yet, a standing drum blocks the player like the posts.
      if float(barrel["gone"])<=0.0 && int(barrel.get("body",0))==0 {
         def bp=barrel["p"]
         def f64 dx=float(b["x"])-float(bp[0]),dz=float(b["z"])-float(bp[2]),foot=float(b["y"])-0.18
         def f64 reach=BARREL_R+0.21,d2=dx*dx+dz*dz
         if d2<reach*reach && foot<float(bp[1])+BARREL_H-0.05 {
            def f64 dd=sqrt(high(d2,1e-8))
            def f64 nx=d2>1e-8 ? dx/dd : 1.0,nz=d2>1e-8 ? dz/dd : 0.0
            b["x"]=float(bp[0])+nx*reach b["z"]=float(bp[2])+nz*reach
            def f64 into=float(b["vx"])*nx+float(b["vz"])*nz
            if into<0.0 { b["vx"]=float(b["vx"])-into*nx b["vz"]=float(b["vz"])-into*nz }
         }
      }
      if float(barrel["gone"])>0.0 {
         barrel["gone"]=float(barrel["gone"])-dt
         if float(barrel["gone"])<=0.0 { barrel["gone"]=0.0 barrel["fuse"]=0.0 }
         continue
      }
      if !barrel["lit"] { continue }
      barrel["fuse"]=float(barrel["fuse"])-dt
      if float(barrel["fuse"])<=0.0 {
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[barrel] boom",i) }
         _explode(state,d,b,i)
      }
   }
   if float(d.get("quake",0.0))>0.0 { d["quake"]=high(0.0,float(d["quake"])-dt*2.2) d["quake_time"]=float(d.get("quake_time",0.0))+dt }
}
