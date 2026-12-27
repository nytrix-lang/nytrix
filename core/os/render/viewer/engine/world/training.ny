module core.os.render.viewer.engine.world.training(background,model_index,model_mesh,KATANA_SLOT,BARREL_R,BARREL_H,board_hit,update,mine_input,mine_context,parents,setup,resolve_shot,nose,muzzle,scope_origin,objective,port,punch)
use core
use core.os.render.viewer.engine.world.plan as plan
use core.os.render.viewer.player.trigger as finger
use core.os.render.viewer.engine.world.island as island
use core.os.render.viewer.engine.world.sandbox as lab
use core.os.render.viewer.engine.world.attachments as attach
use core.common as cmn
use core.os (ticks)
use core.os.render.viewer.engine.world.drill as drill
use core.os.render.viewer.engine.world.pickups as pickups
use core.os.render.viewer.engine.world.turrets as turrets
use core.os.render.viewer.engine.world.capture as capture
use core.os.render.viewer.engine.world.controls as controls
use core.os.render.viewer.engine.world.gallery as gallery
use core.os.render.viewer.engine.world.portals as portals
use core.os.render.viewer.engine.world.aperture as aperture
use core.os.render.viewer.engine.world.progress as progress
use core.os.render.viewer.engine.world.savegame as savegame
use core.os.render.viewer.engine.world.vault as vault
use core.os.render.viewer.engine.world.doors as doors
use core.os.render.viewer.engine.world.glass as glass
use core.os.render.viewer.engine.world.blocks as blocks
use core.str (atoi,atof,str_contains)
use core.os.render.viewer.engine.world.practice as practice
use core.math (sin,cos,sqrt,abs,exp,atan2)
use core.math.physics.bvh (low,high,read_f,write_f)
use core.math.physics.trace as cast
use core.math.physics.controller as controller
use core.os.render.viewer.geometry.vector as vec
use core.os.render.viewer.geometry.quaternion (qbetween,qrotate,qslerp,qinverse)
use core.os.render.viewer.engine.world.loose as loose
use core.os.render.viewer.engine.world.service as service
use core.os.render.viewer.player.rig.carry as carry
use core.os.render.viewer.engine.world.vitals as vitals

mut list parents=[-1,0,1,1,3,1,5,0,7,0,9]

;; A target on a rail slides back and forth along (dx, dz) at speed m/s,
;; turning round every `leg` seconds. It stops while down.
fn _rail(dict t,f64 dx,f64 dz,f64 speed,f64 leg) dict {
   t["rail"]=[dx,dz,speed,leg] t["rail_at"]=0.0 t["base"]=[float(t["home"][0]),float(t["home"][1])]
   t
}

fn _ride(dict target,f64 dt) {
   def rail=target.get("rail",[])
   if rail.len!=4 || target.get("down",false) || abs(float(target.get("tilt",0.0)))>0.3 { return }
   def f64 leg=float(rail[3]),speed=float(rail[2])
   def f64 t=float(target.get("rail_at",0.0))+dt
   target["rail_at"]=t-float(int(t/(2.0*leg)))*2.0*leg
   ;; A triangle wave with eased turns, centred on the base.
   def f64 u=float(target["rail_at"])/leg
   def f64 tri=u<1.0 ? u : 2.0-u
   def f64 e=tri*tri*(3.0-2.0*tri)
   def f64 off=(e-0.5)*speed*leg
   def f64 nx=float(target["base"][0])+float(rail[0])*off,nz=float(target["base"][1])+float(rail[1])*off
   def f64 mx=nx-float(target["home"][0]),mz=nz-float(target["home"][1])
   if abs(mx)<1e-7 && abs(mz)<1e-7 { return }
   target["home"]=[nx,nz]
   mut list moved=[]
   for pt in target["rest_points"] { moved=moved.append([float(pt[0])+mx,float(pt[1]),float(pt[2])+mz]) }
   target["rest_points"]=moved
   target["rest_matrix"]=[]
   if abs(float(target.get("tilt",0.0)))<0.0005 { target["points"]=moved }
}

fn _target(f64 x,f64 z,f64 y=0.0) dict {
   def points=[[x,y+1.01,z],[x,y+1.48,z],[x,y+1.78,z],[x,y+1.37,z-0.31],[x,y+1.04,z-0.38],
      [x,y+1.37,z+0.31],[x,y+1.04,z+0.38],[x,y+0.61,z-0.15],[x,y+0.2,z-0.18],[x,y+0.61,z+0.15],[x,y+0.2,z+0.18]]
   {"points":points,"rest_points":points,"arena":0,"time":0.0,"home":[x,z],"ground":y}
}

;; Floor under a target's foot: every height test is taken from here.
fn _ground(dict target) f64 { float(target.get("ground",0.0)) }

;; Separate inventory identity from the imported receiver and its reload rig.
fn model_index(int slot) int { slot==attach.SMG ? 1 : slot<0 || slot>4 ? -1 : slot==KATANA_SLOT ? 1 : slot==3 ? 2 : slot }

;; The range's model for a slot (rangeview `_models`). The katana holds
;; like a rifle (model_index 1) but draws its own mesh.
fn model_mesh(int slot) int { slot==attach.SMG ? 20 : slot==KATANA_SLOT ? 18 : model_index(slot) }

fn _tool(str name,f64 z,int capacity,f64 delay,list color) dict {
   {"name":name,"kind":"weapon","owned":true,"pos":[21.8,0.164,z],"capacity":capacity,"rounds":capacity,"delay":delay,"color":color}
}

;; Capture aid: NY_FIT="slot:Mount:Name[,slot:Mount:Name...]" fits parts at
;; start, e.g. NY_FIT=1:Muzzle:Gravity. Unset, nothing changes.
fn _env_fit(dict d) dict {
   def str spec=cmn.env_trim("NY_FIT")
   if spec=="" { return d }
   for item in spec.split(",") {
      def parts=to_str(item).split(":")
      if parts.len==3 { _=attach.fit(d,atoi(to_str(parts[0])),to_str(parts[1]),to_str(parts[2])) }
   }
   d
}

fn setup() dict {
   def d=_env_fit(_setup())
   ;; Capture aid: NY_HELD=slot starts with that belt slot in hand.
   def int held=cmn.env_int_clamped("NY_HELD",-1,-1,attach.SMG)
   if held>=0 {
      d["held"]=held
      ;; Rehearse a tactical or empty reload without first firing a shot.
      if attach.is_gun(held) {
         def gun=d["tools"][held]
         def int capacity=int(gun["capacity"])
         gun["rounds"]=cmn.env_int_clamped("NY_HELD_ROUNDS",capacity,0,capacity)
      }
   }
   d
}

fn _setup() dict {
   {"tools":[_tool("Pulse",32.0,12,0.23,[0.25,0.92,0.84,1]),_tool("Relay",33.55,24,0.095,[1,0.54,0.19,1]),
         _tool("Fan",30.45,5,0.66,[0.68,0.65,1,1]),
         _tool("Ridge",35.1,6,0.88,[0.95,0.78,0.39,1]),
         _tool("Katana",36.65,1,0.62,[0.93,0.82,0.55,1]),
         _tool("AK-12",38.2,30,0.086,[0.21,0.79,0.71,1])],"held":-1,"near":-1,"flash":0.0,"reload":0.0,"wait":0.0,
      "targets":_range_targets(),"score":0}
}

;; The firing range lanes (design._firing): the
;; line is at x = 74 and lanes run west at z = 19.5, 23.5, 27.5 and 31.5.
fn _range_targets() list {
   ;; The range is in the training wing, on the lab floor: lab only.
   if !island.halls() { return [] }
   def f64 d=0.0
   ;; Precision: 10, 20 and 30 m, nudged off the centre line so the near
   ;; ones never hide the far ones. The museum promenade keeps no targets.
   mut list out=[_target(62.0,19.0,d)]
   out=out.append(_target(52.0,20.0,d)).append(_target(42.0,19.5,d))
   ;; Steel row: three across at 15 m.
   out=out.append(_target(57.0,22.5,d)).append(_target(57.0,23.5,d)).append(_target(57.0,24.5,d))
   ;; Movers: a slow walker at 13 m and a fast one at 27 m.
   out=out.append(_rail(_target(59.0,27.5,d),0.0,1.0,1.2,2.4)).append(_rail(_target(45.0,27.5,d),0.0,1.0,1.9,1.5))
   ;; Close quarters: behind the door wall, behind the window wall, and
   ;; one at the end of the lane.
   out=out.append(_target(64.4,30.3,d)).append(_target(58.2,32.6,d)).append(_target(48.0,31.5,d))
   out
}

def f64 BOARD=0.94

fn _board(dict target) list {
   "Centre of a standing target."
   [float(target["home"][0]),_ground(target)+BOARD+0.012,float(target["home"][1])]
}

;; A target is a steel board on a post, pinned to a hinge at its foot. A
;; hit spins it about the hinge, harder the higher it lands. The weighted
;; foot rights a light knock (a wobble); past about 19 degrees gravity wins
;; and it slaps flat, bouncing once. After the reset delay a spring lifts
;; it back up, waiting while the player stands on its footprint.
;; Damage numbers rise from where the hit landed and fade in 0.9 s; the
;; newest eight are kept.
fn _pop(dict d,list at,f64 damage,bool head,bool kill) {
   mut list pops=[]
   for p in d.get("pops",[]) { if float(p["t"])>0.0 { pops=pops.append(p) } }
   if pops.len>=8 { pops=pops.slice(pops.len-7,pops.len) }
   def f64 jitter=float(pops.len%3-1)*0.06
   d["pops"]=pops.append({"at":[float(at[0])+jitter,float(at[1]),float(at[2])],"n":damage,"head":head,"kill":kill,"t":0.9})
}

;; One line per takedown, newest at the top, each for 5 s; four at most.
fn _feed(dict d,int i,bool head) {
   def int held=int(d.get("held",-1))
   def str by=d.get("blame","")!="" ? to_str(d["blame"]) : (held>=0 && held<d["tools"].len ? to_str(d["tools"][held]["name"]) : "Fists")
   progress.award(d,head ? 15 : 10,head ? "Headshot" : "Takedown")
   mut list lines=[{"by":by,"what":"Target "+to_str(i+1),"head":head,"t":5.0}]
   for line in d.get("feed",[]) { if float(line["t"])>0.0 && lines.len<4 { lines=lines.append(line) } }
   d["feed"]=lines
}

fn _fall(dict d,int i,list dir,list at,f64 force) {
   def target=d["targets"][i]
   def f64 nx=float(dir[0]),nz=float(dir[2])
   def f64 n=sqrt(nx*nx+nz*nz)
   if n<1e-6 { return }
   def f64 tx=nx/n,tz=nz/n
   mut f64 a=float(target.get("tilt",0.0))
   if abs(a)<0.02 && abs(float(target.get("spin",0.0)))<0.05 {
      ;; At rest: the push direction picks the hinge axis, tipping away.
      target["axis"]=[tz,0.0,-tx]
      target["tip"]=[tx,0.0,tz]
   }
   def tip=target.get("tip",[tx,0.0,tz])
   def f64 along=tx*float(tip[0])+tz*float(tip[2])
   def f64 height=low(1.9,high(0.2,float(at[1])))
   ;; Health, as on a training dummy: damage follows the hit's force, the
   ;; head plate takes double, and only the blow that empties it drops
   ;; the board. Lighter hits make it flinch on its weighted foot.
   if target.get("down",false) {
      target["spin"]=float(target.get("spin",0.0))+0.2*along
      return
   }
   ;; A gravity punt is a shove, not an aimed shot: never a headshot.
   def bool head=float(at[1])>1.62 && str(d.get("blame",""))!="Gravity"
   def f64 damage=force*1.6*(head ? 2.0 : 1.0)
   def f64 hp=float(target.get("hp",100.0))-damage
   target["shown"]=3.0
   d["headshot"]=head ? 0.3 : 0.0
   _pop(d,at,damage,head,hp<=0.0)
   if hp<=0.0 { _feed(d,i,head) }
   if hp>0.0 {
      target["hp"]=hp
      target["spin"]=float(target.get("spin",0.0))+low(0.8,force*height*0.018)*along
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[target] hit",i,"damage",damage,"hp",hp) }
      return
   }
   target["hp"]=0.0 target["down"]=true
   target["spin"]=float(target.get("spin",0.0))+high(2.2,force*height*0.05)*along
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[target] down",i,"force",force,"height",height,"spin",float(target["spin"])) }
   target["time"]=practice.reset_delay target["rise"]=0.0
   _=drill.on_down(d,target,head)
}

fn _hinge_pose(dict target) {
   def f64 a=float(target.get("tilt",0.0))
   if abs(a)<0.0005 && abs(float(target.get("spin",0.0)))<0.001 {
      target["tilt"]=0.0 target["spin"]=0.0
      target["pose"]=[] target["points"]=target["rest_points"]
      return
   }
   def axis=target.get("axis",[0.0,0.0,1.0])
   def f64 h=0.5*a
   def q=[float(axis[0])*sin(h),0.0,float(axis[2])*sin(h),cos(h)]
   def foot=[float(target["home"][0]),_ground(target),float(target["home"][1])]
   target["pose"]=[vec.vadd(foot,qrotate(q,vec.vsub(_board(target),foot))),q]
   mut list points=[]
   for pt in target["rest_points"] { points=points.append(vec.vadd(foot,qrotate(q,vec.vsub(pt,foot)))) }
   target["points"]=points
}

;; A standing target is solid: a post up to the waist, then the steel
;; silhouette, thin along x and 0.74 m across. Push the walker out of
;; either and drop the speed that ran into it.
fn _block(dict b,dict target) {
   def f64 r=0.21
   def f64 hx=float(target["home"][0]),hz=float(target["home"][1])
   mut f64 dx=float(b["x"])-hx,dz=float(b["z"])-hz
   if abs(dx)>1.0 || abs(dz)>1.0 { return }
   def f64 foot=float(b["y"])-0.18-_ground(target),head=foot+1.75-0.62*float(b["crouch"])-1.3*float(b["prone"])
   ;; Post: a round pole of 6 cm radius.
   def f64 d2=dx*dx+dz*dz,reach=r+0.06
   if foot<1.22 && d2<reach*reach {
      def f64 d=sqrt(high(d2,1e-8))
      def f64 nx=d2>1e-8 ? dx/d : 1.0,nz=d2>1e-8 ? dz/d : 0.0
      dx=nx*reach dz=nz*reach
      def f64 into=float(b["vx"])*nx+float(b["vz"])*nz
      if into<0.0 { b["vx"]=float(b["vx"])-into*nx b["vz"]=float(b["vz"])-into*nz }
   }
   ;; Board: out along the shallower side.
   def f64 px=r+0.105-abs(dx),pz=r+0.203-abs(dz)
   if head>1.22 && foot<1.9 && px>0.0 && pz>0.0 {
      if px<pz {
         def f64 sx=dx<0.0 ? -1.0 : 1.0
         dx=sx*(r+0.105)
         if float(b["vx"])*sx<0.0 { b["vx"]=0.0 }
      } else {
         def f64 sz=dz<0.0 ? -1.0 : 1.0
         dz=sz*(r+0.203)
         if float(b["vz"])*sz<0.0 { b["vz"]=0.0 }
      }
   }
   b["x"]=hx+dx b["z"]=hz+dz
}

fn _tick(dict d,dict target,dict b,f64 dt) {
   mut f64 a=float(target.get("tilt",0.0)),w=float(target.get("spin",0.0))
   target["shown"]=high(0.0,float(target.get("shown",0.0))-dt)
   if a==0.0 && w==0.0 { return }
   def f64 dx=float(b["x"])-float(target["home"][0]),dz=float(b["z"])-float(target["home"][1])
   def bool blocked=dx*dx+dz*dz<0.49 && float(b["y"])-_ground(target)<2.1
   def f64 left=target.get("down",false) ? float(target.get("time",0.0)) : 1.0
   ;; Hold the reset while the player stands where it would rise.
   target["time"]=blocked && left<=0.0 ? 0.0 : left-dt
   def bool lifting=left<=0.0 && !blocked && abs(a)>0.02
   mut f64 rest=dt
   while rest>0.0 {
      def f64 h=low(rest,1.0/240.0)
      rest-=h
      mut f64 acc=0.0
      if lifting {
         ;; The reset spring: firm, slightly underdamped, so it settles
         ;; with one small rock instead of snapping upright.
         acc= -34.0*a-7.5*w
      } else {
         def f64 s=sin(a)
         def f64 foot=abs(a)<0.55 ? 22.0*(1.0-abs(a)/0.55) : 0.0
         acc=8.9*s-foot*s-(abs(a)<0.55 ? 1.6 : 0.35)*w
      }
      w+=acc*h
      a+=w*h
      if abs(a)>=1.5708 {
         ;; Flat on the floor: one bounce, then still.
         a=a>0.0 ? 1.5708 : -1.5708
         w=abs(w)>0.6 ? -0.28*w : 0.0
      }
   }
   if !lifting && abs(a)<0.004 && abs(w)<0.02 { a=0.0 w=0.0 }
   if lifting && abs(a)<0.01 && abs(w)<0.05 { a=0.0 w=0.0 }
   if a==0.0 && w==0.0 { target["down"]=false target["hp"]=100.0 }
   target["tilt"]=a target["spin"]=w
   _hinge_pose(target)
}

;; Slide a mark back from an edge. Returns the share of its size that fits.
fn _surface(ptr q,ptr tree,list at,list n) f64 {
   def a=vec.vunit(vec.vcross(n,abs(float(n[1]))>0.9 ? [1.0,0.0,0.0] : [0.0,1.0,0.0]))
   def b=vec.vcross(n,a)
   mut f64 room=1.0
   for pass in range(3) {
      mut list push=[0.0,0.0,0.0]
      mut int open=0
      for k in range(8) {
         def f64 t=float(k)*0.7853981633974483
         def side=vec.vadd(vec.vscale(a,cos(t)),vec.vscale(b,sin(t)))
         def from=_at(_at(at,side,0.026),n,0.012)
         if !cast.ray(q,tree,from[0],from[1],from[2],-0.024*float(n[0]),-0.024*float(n[1]),-0.024*float(n[2])) { open+=1 push=_at(push,side,-0.006) }
      }
      if open==0 { break }
      room=pass==2 ? 0.45 : 1.0
      if vec.vdot(push,push)<0.000001 { room=0.45 break }
      for k in range(3) { at[k]=float(at[k])+float(push[k]) }
   }
   room
}

;; Local bounds sampled from Steel66 at 1.88 m. Heights are relative
;; to the foot. The pedestal, stem, plate and head have different widths.
;; Boxes [bottom, top, half width, half depth] in metres from the foot:
;; base, post, body, shoulders, neck and head of the silhouette board.
mut list steel_parts=[[0.0,0.075,0.31,0.21],[0.075,0.56,0.03,0.06],
   [0.56,1.45,0.236,0.02],[1.45,1.53,0.20,0.02],[1.53,1.62,0.089,0.02],[1.62,1.90,0.123,0.02]]

fn board_hit(dict target,list start,list dir,f64 limit) f64 {
   "Nearest steel surface along the ray. Transform the ray once, even during reset."
   def pose=target.get("pose",[])
   mut list p=vec.vsub(start,_board(target)),v=dir
   if pose.len==2 {
      def inverse=qinverse(pose[1])
      p=qrotate(inverse,vec.vsub(start,pose[0]))
      v=qrotate(inverse,dir)
   }
   p[1]=float(p[1])+0.952
   mut f64 best=limit
   for part in steel_parts {
      mut f64 enter=0.0,leave=best
      for axis in range(3) {
         def f64 x=float(p[axis]),speed=float(v[axis])
         ;; The bounds were sampled in model space, where x is across the
         ;; shoulders; the board stands with that axis along world z and
         ;; faces x (see _block and the rest matrix in rangeview).
         def f64 lo=axis==1 ? float(part[0]) : -float(part[axis==2 ? 2 : 3])
         def f64 hi=axis==1 ? float(part[1]) : float(part[axis==2 ? 2 : 3])
         if abs(speed)<1e-8 {
            if x<lo || x>hi { leave= -1.0 break }
         } else {
            def f64 a=(lo-x)/speed,b=(hi-x)/speed
            enter=high(enter,low(a,b)) leave=low(leave,high(a,b))
            if enter>leave { break }
         }
      }
      if enter<=leave && enter<best { best=enter }
   }
   best
}

;; Explosive barrels on the range. The first hit sets one burning for 1.4 s,
;; a second hit while it burns sets it off at once. A blast reaches 5.5 m for
;; targets and 6 m for the player, shoves both, and lights barrels within
;; 3.2 m on short fuses, so they go off in a chain. Each comes back after 9 s.
def f64 BARREL_R=0.29
def f64 BARREL_H=0.88

;; On the range dividers, between the lanes and clear of the movers.
mut list _barrel_spots=[[50.0,21.5],[47.0,25.5],[54.0,25.5],[55.0,29.5]]

fn _barrels(dict d,ptr q,ptr tree) list {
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

;; Distance along the ray to a barrel's side, or `limit` on a miss.
fn _barrel_hit(dict barrel,list start,list dir,f64 limit) f64 {
   ;; In the drum's own frame (it may lie on its side): base at the
   ;; origin, axis along y.
   def inv=qinverse(barrel.get("q",[0.0,0.0,0.0,1.0]))
   def ls=qrotate(inv,vec.vsub(start,barrel["p"])),ld=qrotate(inv,dir)
   return _drum_hit(ls,ld,limit)
}

fn _drum_hit(list start,list dir,f64 limit) f64 {
   def p=[0.0,0.0,0.0]
   def f64 ox=float(start[0])-float(p[0]),oz=float(start[2])-float(p[2]),dx=float(dir[0]),dz=float(dir[2])
   def f64 a=dx*dx+dz*dz
   if a<1e-9 { return limit }
   def f64 bb=ox*dx+oz*dz,c=ox*ox+oz*oz-BARREL_R*BARREL_R
   def f64 disc=bb*bb-a*c
   if disc<0.0 { return limit }
   mut f64 t=(-bb-sqrt(disc))/a
   if t<0.0 { t=(-bb+sqrt(disc))/a }
   if t<0.0 || t>limit { return limit }
   def f64 y=float(start[1])+float(dir[1])*t-float(p[1])
   if y<0.0 || y>BARREL_H { return limit }
   t
}

fn _ignite(dict barrel,f64 fuse) {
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
   d["booms"]=int(d.get("booms",0))+1
   d["boom_at"]=centre
   turrets.blast(d,centre,5.5,160.0,blame)
   for k in range(d["targets"].len) {
      def target=d["targets"][k]
      def at=_board(target)
      def f64 dx=float(at[0])-float(centre[0]),dz=float(at[2])-float(centre[2])
      def f64 r=sqrt(dx*dx+dz*dz)
      if r>=5.5 || r<1e-4 { continue }
      def f64 near=1.0-r/5.5
      d["blame"]=blame
      _fall(d,k,[dx/r,0.0,dz/r],at,64.0*near*near+6.0)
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
      if ox*ox+oz*oz<3.2*3.2 { _ignite(other,0.22+0.08*float(j)) }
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

;; Remote charges (K): thrown more gently than a grenade, a charge grips
;; the first surface it strikes (its first sharp loss of speed) and stays
;; there; K again sets it off with a grenade's blast. Two carried, one out
;; at a time, one back every 15 s while none is out.
def int CHARGES=2
def f64 CHARGE_BACK=15.0

fn _grenades(dict state,dict d,dict b,dict sim,list eye,list forward,ptr q,ptr tree,f64 dt) {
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
         def start=vec.vadd(eye,vec.vadd(vec.vscale(forward,0.55),[0.0,-0.15,0.0]))
         def throw=vec.vadd(vec.vadd(vec.vscale(forward,10.5),[0.0,3.0,0.0]),[float(b["vx"]),float(b["vy"])*0.5,float(b["vz"])])
         def int id=loose.toss(set,"grenade",start,[0.0,0.0,0.0,1.0],[0.04,0.055,0.04],0.4,throw,[3.0,0.0,5.0])
         if id!=0 {
            ;; A quick tap (under 0.25 s) keeps the whole fuse.
            def f64 fuse=cook<0.25 ? FUSE : high(0.08,FUSE-cook)
            d["grenades"]=d.get("grenades",[]).append({"body":id,"fuse":fuse})
            d["swings"]=int(d.get("swings",0))+1 d["contact_sound"]=false
            if cmn.env_truthy("NY_TARGET_TRACE") { print("[grenade] thrown",id,"left",left,"fuse",fuse) }
         }
      } elif cook>=0.25 {
         d["notice"]="Cooking  "+to_str(int((FUSE-cook)*10.0)/10)+"."+to_str(int((FUSE-cook)*10.0)%10)+" s" d["notice_time"]=0.15
      }
   }
   d["nade_held"]=press
   d["nades"]=left
   mut int stuns=int(d.get("stuns",STUNS))
   if stuns<STUNS {
      d["stun_regen"]=float(d.get("stun_regen",0.0))+dt
      if float(d["stun_regen"])>=12.0 { stuns+=1 d["stun_regen"]=0.0 }
   }
   def bool flick=sim.get("key_y",false)
   if flick && !d.get("stun_held",false) && stuns>0 && !b.get("on_ladder",false) && !b.get("on_rope",false) {
      stuns-=1
      def start=vec.vadd(eye,vec.vadd(vec.vscale(forward,0.55),[0.0,-0.15,0.0]))
      def throw=vec.vadd(vec.vadd(vec.vscale(forward,10.5),[0.0,3.0,0.0]),[float(b["vx"]),float(b["vy"])*0.5,float(b["vz"])])
      def int id=loose.toss(set,"stun",start,[0.0,0.0,0.0,1.0],[0.035,0.05,0.035],0.35,throw,[3.0,0.0,5.0])
      if id!=0 {
         d["grenades"]=d.get("grenades",[]).append({"body":id,"fuse":STUN_FUSE,"kind":"stun"})
         d["swings"]=int(d.get("swings",0))+1 d["contact_sound"]=false
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[grenade] stun thrown",id,"left",stuns) }
      }
   }
   d["stun_held"]=flick
   d["stuns"]=stuns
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
         def start=vec.vadd(eye,vec.vadd(vec.vscale(forward,0.55),[0.0,-0.15,0.0]))
         def throw=vec.vadd(vec.vadd(vec.vscale(forward,8.0),[0.0,2.4,0.0]),[float(b["vx"]),float(b["vy"])*0.5,float(b["vz"])])
         def int id=loose.toss(set,"charge",start,[0.0,0.0,0.0,1.0],[0.07,0.025,0.05],0.6,throw,[1.5,0.0,1.0])
         if id!=0 {
            charges-=1
            d["charge_out"]=id d["charge_stuck"]=false d["charge_age"]=0.0 d["charge_v"]=0.0
            d["swings"]=int(d.get("swings",0))+1 d["contact_sound"]=false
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

fn _resupply(dict state,dict d,dict b,bool press,f64 dt) {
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
      d["rockets"]=ROCKETS d["rocket_regen"]=0.0
      for t in d["tools"] { t["rounds"]=t["capacity"] }
      d["post_msg"]="Resupplied, -"+to_str(RESUPPLY)+" credits"
   }
   d["post_msg_time"]=1.6
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[resupply]",to_str(d["post_msg"]),"credits",d.get("credits",0)) }
}

def f64 ROCKET_SPEED=34.0

fn _launch(dict d,dict b,list eye,list forward) {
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

fn _rockets(dict state,dict d,dict b,ptr q,ptr tree,f64 dt) {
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
         def f64 at=board_hit(d["targets"][i],p,dir,reach)
         if at<reach { reach=at struck=true }
      }
      def sentry=turrets.ray(d,p,dir,reach)
      if int(sentry[0])>=0 { reach=float(sentry[1]) struck=true }
      for barrel in _barrels(d,q,tree) {
         if float(barrel["gone"])>0.0 { continue }
         def f64 at=_barrel_hit(barrel,p,dir,reach)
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
fn _barrel_block(dict d,dict b) {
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

fn _barrels_tick(dict state,dict d,dict b,f64 dt) {
   def barrels=d.get("barrels",[])
   def set=d.get("loose",{})
   ;; Drums are loose bodies, so the gravity gun, shots and blasts move
   ;; them, as in Garry's Mod. A hard landing lights one, a very hard one
   ;; sets it off.
   if set.len>0 {
      for knock in set.get("knocks",[]) {
         if knock.len<3 || to_str(knock[0])!="barrel" { continue }
         for barrel in barrels {
            if int(barrel.get("body",0))!=int(knock[2]) { continue }
            def f64 hard=float(knock[1])
            if hard>7.5 { _ignite(barrel,0.05) if barrel["lit"] { barrel["fuse"]=low(float(barrel["fuse"]),0.05) } }
            elif hard>4.0 { _ignite(barrel,1.4) }
         }
      }
   }
   for i in range(barrels.len) {
      def barrel=barrels[i]
      if set.len>0 && float(barrel["gone"])<=0.0 {
         if int(barrel.get("body",0))==0 {
            def home=barrel["home"]
            barrel["body"]=loose.toss(set,"barrel",[float(home[0]),float(home[1])+BARREL_H*0.5+0.003,float(home[2])],[0.0,0.0,0.0,1.0],
               [BARREL_R*0.92,BARREL_H*0.5,BARREL_R*0.92],14.0,[0.0,0.0,0.0],[0.0,0.0,0.0])
         }
         def pose=loose.frame(set,int(barrel["body"]))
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

;; Damage over distance: full out to `near`, easing down to `floor` of it
;; at `far` and beyond. Pistol 15-40 m to 55%, carbine 25-55 m to 60%,
;; shotgun 6-18 m to 30%, rifle 45-90 m to 85%.
fn _falloff(int held,f64 distance) f64 {
   def list near=[15.0,25.0,6.0,45.0,0.0,22.0],far=[40.0,55.0,18.0,90.0,0.0,50.0],floor=[0.55,0.60,0.30,0.85,1.0,0.58]
   if !attach.is_gun(held) { return 1.0 }
   def f64 a=float(near[held]),b=float(far[held]),f=float(floor[held])
   if distance<=a { return 1.0 }
   if distance>=b { return f }
   def f64 t=(distance-a)/(b-a)
   1.0-(1.0-f)*t*t*(3.0-2.0*t)
}

fn _shot(dict d,ptr q,ptr tree,list start,list dir,bool probe=false,list links=[],dict peer={},f64 reach=48.0) list {
   mut f64 distance=reach
   mut list normal=[0.0,0.0,0.0]
   mut bool solid=false
   mut int owner= -1
   if cast.sphere(q,tree,start[0],start[1],start[2],reach*float(dir[0]),reach*float(dir[1]),reach*float(dir[2]),0.012) {
      distance*=cast.fraction(q)
      owner=cast.owner(q)
      normal=[cast.normal(q,0),cast.normal(q,1),cast.normal(q,2)]
      solid=true
   }
   mut int hit= -1
   def targets=d["targets"]
   for i in range(targets.len) {
      def f64 at=board_hit(targets[i],start,dir,distance)
      if at<distance { distance=at hit=i }
   }
   mut int keg= -1
   def barrels=_barrels(d,q,tree)
   for i in range(barrels.len) {
      if float(barrels[i]["gone"])>0.0 { continue }
      def f64 at=_barrel_hit(barrels[i],start,dir,distance)
      if at<distance { distance=at keg=i hit= -1 }
   }
   ;; A round that meets a control post button presses it.
   if !probe { def ctl=controls.ray(d,start,dir,distance) if int(ctl[0])>=0 { _=controls.strike(d,start,dir,distance) return vec.vadd(start,vec.vscale(dir,float(ctl[2]))) } }
   ;; Gallery figures, blade and bag take the round as an impulse.
   if !probe {
      def gal=gallery.ray(d,start,dir,distance)
      if int(gal[0])!=0 {
         def int held=int(d["held"])
         gallery.hit(d,int(gal[0]),dir,held==3 ? 70.0 : held==2 ? 22.0 : 40.0)
         def at=vec.vadd(start,vec.vscale(dir,float(gal[1])))
         d["impacts"]=d.get("impacts",[]).append({"p":at,"n":vec.vscale(dir,-1.0),"dir":dir,"steel":false,"room":0.0,"surface":"wood"})
         return at
      }
   }
   def sentry=turrets.ray(d,start,dir,distance)
   mut int guard= -1
   if int(sentry[0])>=0 { guard=int(sentry[0]) distance=float(sentry[1]) hit= -1 keg= -1 }
   ;; Door panels stop rounds too (an AP round goes through, below).
   def door=doors.ray(d,start,dir,distance)
   mut bool panel=false
   if door[1].len==3 { panel=true distance=float(door[0]) normal=door[1] solid=false hit= -1 keg= -1 guard= -1 }
   ;; Breakable walls stop rounds until they give.
   def wall=glass.wall_ray(d,start,dir,distance)
   mut int brick= -1
   if int(wall[0])>=0 { brick=int(wall[0]) distance=float(wall[1]) normal=wall[2] solid=false hit= -1 keg= -1 guard= -1 panel=false }
   ;; Loose bodies: crates break, boxes and debris are shoved.
   mut int box=0
   if d.contains("loose") {
      def ray=lab.ray(d["loose"],start,dir,distance)
      if int(ray[0])!=0 { box=int(ray[0]) distance=float(ray[1]) hit= -1 keg= -1 guard= -1 solid=false panel=false brick= -1 }
   }
   ;; Probe in the unfolded sight frame, then pass the actual projectile
   ;; through the same opening. Do not bend the muzzle toward a remote
   ;; world coordinate. One hop per shot, including penetrating rounds.
   if links.len>0 {
      def crossing=aperture.intersect(links,start,dir,low(reach,distance+(solid ? 0.045 : 0.0)))
      if crossing.len==3 && (float(crossing[1])<=distance || (hit<0 && keg<0 && guard<0)) {
         def link=crossing[0],src=link[0],dst=link[1]
         def bool local=link[2]==""
         if local || (peer.contains("drill") && peer.get("tree",0)) {
            def mapped=aperture.direction(src,dst,dir)
            def exit=vec.vmad(aperture.point(src,dst,crossing[2]),mapped,0.04)
            def world=local ? d : peer["drill"]
            def held=world.get("held",-1)
            world["held"]=d["held"]
            def end=_shot(world,q,local ? tree : peer["tree"],exit,mapped,probe,[],{},high(0.0,reach-float(crossing[1])-0.04))
            world["held"]=held
            return probe ? aperture.point(dst,src,end) : crossing[2]
         }
      }
   }
   ;; In shoulder view find the visible point without applying an impact.
   ;; Resolve the real shot from the character so nearby cover still wins.
   if probe { return vec.vadd(start,vec.vscale(dir,distance)) }
   ;; Glass does not stop a round: every pane it crosses breaks.
   def int glass_tool=int(d["held"])
   mut f64 glass_power=3.0
   if glass_tool==3 { glass_power=5.0 } elif glass_tool==2 { glass_power=2.2 }
   _=glass.pierce(d,start,dir,distance,glass_power)
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[shot] end",vec.vadd(start,vec.vscale(dir,distance)),"distance",distance,"target",hit,"falloff",_falloff(int(d["held"]),distance)) }
   if brick>=0 {
      def int held=int(d["held"])
      def at=vec.vadd(start,vec.vscale(dir,distance))
      def f64 harm=(held==3 ? 34.0 : held==2 ? 30.0 : held==attach.SMG ? 12.0 : held==1 ? 11.0 : 14.0)*attach.stat(d,held,"damage")*_round_scale(d)
      _=glass.wall_damage(d,brick,at,dir,harm)
      ;; Dust, no hole: the panel can fall.
      d["impacts"]=d.get("impacts",[]).append({"p":at,"n":normal,"dir":dir,"steel":false,"room":0.0})
      return at
   }
   if box!=0 {
      def int held=int(d["held"])
      def f64 power=(held==3 ? 9.0 : held==2 ? 2.5 : held==1 ? 4.5 : 3.5)*_falloff(held,distance)*attach.stat(d,held,"damage")*_round_scale(d)
      def at=vec.vadd(start,vec.vscale(dir,distance))
      if lab.hit(d["loose"],box,at,dir,power) { d["quake"]=high(float(d.get("quake",0.0)),0.12) }
      ;; Splinters and dust, without a hole on a moving board.
      d["impacts"]=d.get("impacts",[]).append({"p":at,"n":vec.vscale(dir,-1.0),"dir":dir,"steel":false,"room":0.0,"surface":"wood"})
   }
   if hit>=0 {
      def int held=int(d["held"])
      _fall(d,hit,dir,vec.vadd(start,vec.vscale(dir,distance)),(held==2 ? 6.0 : 26.0)*_falloff(held,distance)*attach.stat(d,held,"damage")*_round_scale(d))
      d["score"]=int(d["score"])+1
   }
   if guard>=0 {
      def int held=int(d["held"])
      def f64 harm=(held==2 ? 9.0 : held==3 ? 55.0 : held==attach.SMG ? 32.0 : 34.0)*_falloff(held,distance)*attach.stat(d,held,"damage")*_round_scale(d)
      def str by=held>=0 && held<d["tools"].len ? to_str(d["tools"][held]["name"]) : "Fists"
      def bool broke=turrets.damage(d,guard,harm,by)
      _pop(d,vec.vadd(start,vec.vscale(dir,distance)),harm,false,broke)
      d["score"]=int(d["score"])+1
   }
   if keg>=0 {
      def barrel=barrels[keg]
      if barrel["lit"] { barrel["fuse"]=0.0 } else { _ignite(barrel,1.4) }
      if int(barrel.get("body",0))!=0 { loose.strike(d["loose"],int(barrel["body"]),vec.vadd(start,vec.vscale(dir,distance)),vec.vscale(dir,int(d["held"])==3 ? 9.0 : 4.0)) }
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[barrel] hit",keg,"lit",barrel["lit"]) }
   }
   def end=vec.vadd(start,vec.vscale(dir,distance))
   ;; Effects read these: steel rings with sparks, walls get a hole.
   if guard>=0 {
      d["impacts"]=d.get("impacts",[]).append({"p":end,"n":vec.vscale(dir,-1.0),"dir":dir,"steel":true,"room":1.0})
   } elif panel {
      d["impacts"]=d.get("impacts",[]).append({"p":_at(end,normal,0.002),"n":normal,"dir":dir,"steel":false,"room":1.0})
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[shot] door at",distance) }
      if d.get("ap",false) && !d.get("piercing",false) && int(d["held"])!=2 {
         def f64 cross=abs(vec.vdot(dir,normal))
         def exit=vec.vadd(end,vec.vscale(dir,0.06/high(cross,0.2)+0.02))
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[shot] through the door") }
         d["piercing"]=true d["pierce_scale"]=0.6
         def last=_shot(d,q,tree,exit,dir)
         d["piercing"]=false d["pierce_scale"]=1.0
         d["pierced"]=int(d.get("pierced",0))+1
         return last
      }
      return end
   } elif keg>=0 {
      def bp=barrels[keg]["p"]
      def out=vec.vunit([float(end[0])-float(bp[0]),0.0,float(end[2])-float(bp[2])])
      d["impacts"]=d.get("impacts",[]).append({"p":end,"n":out,"dir":dir,"steel":true,"room":1.0})
   } elif hit>=0 || solid {
      ;; The sweep ends with a ball resting on the wall. The hole belongs on
      ;; the wall itself, and wholly on it when the shot lands near an edge.
      mut list at=hit>=0 ? end : _at(end,normal,-0.012)
      def f64 room=hit>=0 ? 1.0 : _surface(q,tree,at,normal)
      d["impacts"]=d.get("impacts",[]).append({"p":at,"n":hit>=0 ? vec.vscale(dir,-1.0) : normal,"dir":dir,"steel":hit>=0,"room":room,"owner":hit>=0 ? -1 : owner})
   }
   ;; AP rounds go through one wall up to 0.45 m thick and carry on at 60%.
   if solid && hit<0 && keg<0 && guard<0 && box==0 && d.get("ap",false) && !d.get("piercing",false) && int(d["held"])!=2 {
      def far=vec.vadd(end,vec.vscale(dir,0.45))
      if !cast.ray(q,tree,far[0],far[1],far[2],-0.45*float(dir[0]),-0.45*float(dir[1]),-0.45*float(dir[2])) || cast.start_solid(q) { return end }
      def f64 thick=0.45*(1.0-cast.fraction(q))
      def exit=vec.vadd(end,vec.vscale(dir,thick+0.02))
      d["impacts"]=d.get("impacts",[]).append({"p":vec.vadd(end,vec.vscale(dir,thick)),"n":dir,"dir":dir,"steel":false,"room":1.0})
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[shot] through",thick,"m") }
      d["piercing"]=true d["pierce_scale"]=0.6
      def last=_shot(d,q,tree,exit,dir)
      d["piercing"]=false d["pierce_scale"]=1.0
      d["pierced"]=int(d.get("pierced",0))+1
      return last
   }
   end
}

;; Round type and wall loss: AP hits 15% lighter, and a round that came
;; through a wall keeps 60%. The Power pickup makes every round 1.5x.
fn _round_scale(dict d) f64 {
   mut f64 k=float(d.get("pierce_scale",1.0))
   if d.get("ap",false) { k*=0.85 }
   if float(d.get("power",0.0))>0.0 { k*=1.5 }
   k
}

fn _at(list p,list axis,f64 length) list { vec.vadd(p,vec.vscale(axis,length)) }

fn punch(dict d,f64 dt) list {
   "View recoil since the last frame in degrees: pitch, yaw. It springs back, and part of it stays for the player to pull down."
   def f64 w=22.0,step=low(0.05,high(0.0,dt))
   def f64 e=exp(-w*step)
   mut list out=[0.0,0.0]
   for k in [0,1] {
      def str at=k==0 ? "punch_p" : "punch_y",speed=k==0 ? "punch_vp" : "punch_vy"
      def f64 x=float(d.get(at,0.0)),v=float(d.get(speed,0.0))
      if x==0.0 && v==0.0 { continue }
      ;; Exact critically damped step, so the kick is the same at any rate.
      def f64 a=v+w*x
      def f64 next=(x+a*step)*e,rate=(v-w*a*step)*e
      def bool rest=next*next<0.0000003 && rate*rate<0.0004
      ;; A fifth of the climb is kept.
      def f64 kept=k==0 && next>x ? 0.20*(next-x) : 0.0
      out[k]=(rest ? 0.0 : next)-x+kept
      d[at]=rest ? 0.0 : next
      d[speed]=rest ? 0.0 : rate
   }
   out
}

fn _recoil(dict d,int tool,f64 dt,bool shot) f64 {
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
fn _seat(list source,int tool,f64 weight) list {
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
;; most FP_DOWN_MUZZLE (radians, 40 degrees) below the horizon.
def f64 FP_DOWN_FROM=0.80
def f64 FP_DOWN_AHEAD=0.0
def f64 FP_DOWN_BELOW=0.48
def f64 FP_DOWN_MUZZLE=0.70

fn _receiver(dict d,dict b,int i,bool local,bool shoulder) list {
   mut list f=d["forward"]
   def r=d["right"]
   ;; Seen from outside, a rested weapon stops following the view 30
   ;; degrees above the horizon: looking straight up (the front camera
   ;; raised over the head) held the pistol out at arm's length pointing
   ;; at the sky, a crumpled knot of arms from above. Aiming or firing
   ;; still brings the muzzle onto the view.
   if shoulder {
      def f64 follow=high(float(b["aim"]),low(1.0,float(d.get("hot",0.0))))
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
   def f64 jolt=float(d.get("jolt",0.0)),wind=service.smooth(float(d.get("wind",0.0)))
   def f64 lower=float(b.get("lower",0.0))
   def f64 ads=float(b["aim"])
   def f64 draw=float(d.get("draw",0.0))
   def f64 ease=draw*draw*(3.0-2.0*draw)
   def f64 aim=ads*ads*(3.0-2.0*ads)*(1.0-busy)*(1.0-ease)
   def f64 kick=float(d.get("travel",0.0))*(i==0 ? 0.83 : (i==1 ? 0.45 : 1.0))*(1.0-0.55*aim)
   ;; Sprint carry: rifles drop across the chest, the pistol tucks to high
   ;; ready. Firing, aiming and reloading all bring the sights back.
   def f64 dash=float(b.get("dash",0.0))
   def f64 carry=dash*dash*(3.0-2.0*dash)*(1.0-aim)*(1.0-busy)*(1.0-low(1.0,float(d.get("hot",0.0))))
   ;; The hands trace a figure of eight against the stride.
   def f64 stride=float(b["stride"])*(1.0-aim)*(1.0+1.1*carry)
   def f64 gait=sin(float(b["phase"])*6.283185307)*stride
   def f64 bounce=cos(float(b["phase"])*12.566370614)*stride
   ;; Mass of the receiver: it trails the view and settles behind it.
   def f64 drag=1.0-aim
   def f64 trail=float(d.get("lag_yaw",0.0))*drag,rise=float(d.get("lag_pitch",0.0))*drag
   def f64 airborne=float(d.get("air_weight",0.0))*drag*(1.0-busy)*(1.0-ease)
   def f64 vertical=low(1.0,high(-1.0,float(d.get("vy_ease",float(b["vy"])))/5.25))
   ;; Breathing (controller `breathe`): standing, the weapon rises and dips
   ;; a few millimetres and its muzzle nods with it, more when winded. Not
   ;; in the sights, so aiming stays registered.
   def f64 breath=sin(float(b.get("breathe",0.0))*6.283185307)*(1.0-aim)*high(0.0,1.0-2.0*float(b["stride"]))*(1.0+1.5*float(b.get("puff",0.0)))
   ;; Quick melee: the receiver drives forward and in, cants and noses down.
   def f64 shove=_bash_push(d)
   ;; The third-person stock stays against the firing shoulder. Only
   ;; the first-person projection centers the sights on the optical axis.
   def f64 stock=shoulder ? (i==0 ? 0.010 : 0.112) : 0.0
   def f64 side=stock*aim+((i==0 ? 0.082 : 0.146)+(shoulder ? _tune(i==0 ? "NY_TUNE_PSIDE" : "NY_TUNE_RSIDE") : 0.0)-0.012*trail)*(1.0-aim)+0.008*gait-0.037*busy-(shoulder ? (i==0 ? 0.095 : 0.175) : (i==0 ? 0.052 : 0.098))*carry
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
   def f64 hot=low(1.0,float(d.get("hot",0.0)))*(1.0-low(1.0,high(0.0,float(b.get("fly_w",0.0)))))
   def f64 rest=shoulder ? (1.0-hot)*(1.0-busy) : 0.0
   def f64 low_tune=shoulder ? _tune(i==0 ? "NY_TUNE_PLOW" : "NY_TUNE_RLOW") : 0.0
   def f64 low_ready=low_tune+(shoulder ? (i==0 ? 0.179 : 0.197)+(i==0 ? 0.120 : 0.110)*rest : (i==0 ? 0.085 : 0.161))-0.055*look*look*(3.0-2.0*look)
   def f64 lift=0.42*jolt+0.10*wind-0.024*airborne-0.014*airborne*vertical-low_ready+(low_ready-sight)*aim+0.007*kick-0.17*(lower-busy)+0.052*busy-0.16*ease-0.006*bounce-0.012*rise-0.062*(1.0-aim)*float(d.get("land_ease",float(b["land"])))-(shoulder ? (i==0 ? 0.13 : 0.20) : (i==0 ? 0.070 : 0.105))*carry+0.004*breath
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
   def f64 reach= -0.17*wind+float(b["reach"])*mount-0.046*kick-0.038*busy-(shoulder ? (i==0 ? 0.02 : -0.035) : (i==0 ? 0.085 : 0.060))*carry+(i==0 ? 0.08 : 0.0)*stride
   ;; Looking at the floor in first person the hold settles under the lens
   ;; (below) and the muzzle stops FP_DOWN_MUZZLE below the horizon: pointed
   ;; straight down, a cupping support hand needed its elbow out level with
   ;; the hand, and that arm crossed the view.
   def f64 settle=shoulder ? 0.0 : service.smooth((high(0.0,-float(f[1]))-FP_DOWN_FROM)/(1.0-FP_DOWN_FROM))*(1.0-aim)
   ;; A low-ready pistol pivots in both hands. Keep the receiver
   ;; clear of the support wrist until the sights are raised.
   def f64 low_pistol=i==0 ? (1.0-aim)*(1.0-hot)*(1.0-busy) : 0.0
   ;; Seen from outside, a rested rifle stays at low ready when the view
   ;; drops to the floor. Pointed straight down it folded the firing wrist
   ;; or threw that elbow up to the shoulder.
   def f64 muzzle_up=i==0 ? high(0.0,depression-(shoulder ? 0.05 : 0.31))*low_pistol : (shoulder ? (1.0-aim)*(1.0-hot)*(1.0-busy)*high(0.0,depression-0.38) : settle*high(0.0,depression-FP_DOWN_MUZZLE))
   ;; Low ready: the stock stays in the shoulder and the muzzle drops. A
   ;; view that already looks down needs less of it.
   def f64 droop=(i==0 ? 0.24 : 0.34)*(1.0-0.75*low(1.0,high(0.0,depression/0.6)))
   def f64 pitch=1.6*jolt+0.75*wind-airborne*(0.055+0.048*vertical)+(i==0 ? 0.149 : 0.092)*kick+0.21*busy-0.35*ease-0.26*(lower-busy)-0.045*rise-droop*rest*(1.0-aim)+(i==0 ? (shoulder ? -0.30 : 0.62) : -0.40)*carry+0.018*bounce*carry+0.008*breath-0.12*shove+muzzle_up
   def f64 lean=float(b["lean"])
   ;; Crouching cants the weapon in a little, unless aiming down sights.
   def f64 cant=lean*(0.17-0.09*aim)+(shoulder ? 0.0 : 0.11*float(b["crouch"])*(1.0-aim))
   def f64 tilt=(shoulder ? 0.06 : 0.38)*low_pistol*service.smooth((depression-0.32)/0.56)+0.35*shove-cant-0.018*kick-0.52*busy-0.095*drag*float(b.get("bank",0.0))-0.05*trail+0.012*gait+(i==0 ? -0.10 : 0.30)*carry
   ;; Swing the muzzle about the view's up axis, then pitch and roll it.
   def f64 swing= -0.055*trail+0.010*gait-(i==0 ? (shoulder ? 0.34 : 0.10) : 0.72)*carry
   def level=_at(vec.vscale(f,cos(swing)),r,sin(swing))
   def across=vec.vcross(level,u)
   def ahead=_at(vec.vscale(level,cos(pitch)),u,sin(pitch))
   def right=_at(vec.vscale(across,cos(tilt)),vec.vcross(across,ahead),sin(tilt))
   def up=vec.vcross(right,ahead)
   mut list p=_at(_at(_at(d["origin"],r,side-0.05*shove),u,lift+0.02*shove),f,reach+0.17*shove)
   ;; Set the ocular at the same eye relief for every stock and reach.
   ;; Only correct the resting mount, so recoil and obstruction still move
   ;; the lens. During a reload both hands follow the lowered receiver.
   if !shoulder && kind>=2 {
      def f64 focus=service.smooth(float(b.get("optic",0.0)))*aim
      def f64 seat=attach.EYE_RELIEF-attach.OCULAR_AHEAD-attach.scope_ahead(i)
      p=practice.lens_view() ? _at(p,f,(seat-float(b["reach"])*mount)*focus) : _at(p,u,-0.07*focus)
   }
   ;; Rifles behind irons or a reflex sight come back into a cheek weld:
   ;; at the hip reach the eye sat ahead of the butt and the stock filled
   ;; the lower half of the view with the sight window a speck past it.
   if !shoulder && kind<2 && i>=1 && attach.is_gun(i) {
      p=_at(p,f,(attach.cheek(i)-float(b["reach"])*mount)*aim)
   }
   ;; Offset the receiver, not the lens, when the rail is off centre.
   if !shoulder && local { p=_at(p,right,-attach.bore_side(i)*aim) }
   ;; Counter the sight offset when canting so ADS stays registered.
   p=_at(p,r,-sight*aim*sin(cant))
   p=_at(p,u,sight*aim*(1.0-cos(cant)))
   if shoulder {
      ;; Pitch about the shoulder, not the eye. A camera-local drop
      ;; becomes a displacement into the ribs when looking at the floor.
      ;; Move the mount with the leaning chest before sweeping the barrel.
      def f64 down=high(0.0,-float(f[1])),upward=high(0.0,float(f[1]))
      def horizontal=[float(r[2]),0.0,-float(r[0])]
      ;; Keep the firing forearm outside the ribs during a steep low
      ;; ready. Ease the offset away as the stock seats for aimed fire.
      def f64 clearance=i==0 ? 0.0 : 0.065*down*down*(1.0-aim)
      p=_at(p,horizontal,down*(0.26+clearance-lift)+0.04*upward)
      p=_at(p,[0.0,1.0,0.0],-0.14*upward)
      if i==0 && down>0.0 {
         ;; Support the low-ready pistol from the shoulders. Looking
         ;; down should not pull the hands all the way to the belt.
         def relaxed=_at(_at(_at(d["origin"],r,side),horizontal,reach),[0.0,1.0,0.0],lift)
         p=_at(p,vec.vsub(relaxed,p),service.smooth(down/0.28)*low_pistol)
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
         p=_at(p,horizontal,(FP_DOWN_AHEAD-ahead_now)*settle)
         p=_at(p,[0.0,1.0,0.0],(below_now-FP_DOWN_BELOW)*settle)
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
         hold=_at(_at(_at(d["origin"],[0.0,1.0,0.0],i==0 ? -0.66 : -0.45),flat,i==0 ? 0.19 : 0.17),r,i==0 ? 0.03 : 0.12)
         nose=vec.vunit(_at(_at(vec.vscale(flat,0.22),[0.0,1.0,0.0],i==0 ? -0.95 : -0.52),r,i==0 ? -0.10 : -0.82))
         ;; A rifle lies flat across the belly, its grip hanging down. Top to
         ;; the wall, both hands were between it and the ribs.
         top=i==0 ? flat : _at([0.0,1.0,0.0],flat,0.30)
      } else {
         hold=_at(_at(_at(d["origin"],f,i==0 ? 0.20 : 0.17),u,i==0 ? -0.17 : -0.20),r,i==0 ? 0.07 : 0.12)
         nose=vec.vunit(_at(_at(vec.vscale(f,0.10),u,0.80),r,i==0 ? -0.34 : -0.60))
         top=vec.vscale(f,-1.0)
      }
      p=_at(p,vec.vsub(hold,p),w)
      def aimed=vec.vunit(_at(vec.vscale(ahead,1.0-w),nose,w))
      def crown=_at(vec.vscale(up,1.0-w),top,w)
      def raised=vec.vunit(vec.vsub(crown,vec.vscale(aimed,vec.vdot(crown,aimed))))
      return [p,vec.vunit(vec.vcross(aimed,raised)),raised,aimed]
   }
   if shoulder && d.contains("wrist") && (float(b["roll"])>0.0 || float(b["mantle"])>0.0 || !b.get("tracked",false)) {
      p=_at(_at(d["wrist"],up,0.065),ahead,i==0 ? 0.080 : 0.093)
   }
   return [p,right,up,ahead]
}

;; Interpolate orientation as a rotation: opposite axes must not cancel
;; midway through opening or folding the wings.
fn _blend_frame(list a,list b,f64 w) list {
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
fn _spine_now(dict b) list {
   def spine=b.get("spine_at",[])
   if spine.len!=2 { return [] }
   def from=b.get("spine_from",[])
   if from.len!=3 { return spine }
   def moved=[float(b["x"])-float(from[0]),float(b["y"])-float(from[1]),float(b["z"])-float(from[2])]
   [vec.vadd(spine[0],moved),vec.vadd(spine[1],moved)]
}

;; Orientation of the body along the glide, kept while the wings fold.
fn _flight_turn(dict b) list {
   if b.get("gliding",false) && b.get("glide_q",[]).len==4 { return b["glide_q"] }
   b.get("flight_pose_q",[])
}

;; The hold in flight: the level hold set on the chest, then turned with the
;; whole body. Built from the view and the world's up it swung half a metre
;; across the lens in a loop and turned over when flying upside down.
fn _flight_receiver(dict d,dict b,int i,bool local) list {
   def turn=_flight_turn(b),spine=_spine_now(b)
   if turn.len!=4 || spine.len!=2 { return [] }
   def list chest=spine[1]
   def was_origin=d["origin"],was_right=d["right"],was_forward=d["forward"],wrist=d.get("wrist",0)
   d["origin"]=[0.0,0.16,-0.42] d["right"]=[1.0,0.0,0.0] d["forward"]=[0.0,0.0,-1.0]
   if is_list(wrist) { d["wrist"]=qrotate([-float(turn[0]),-float(turn[1]),-float(turn[2]),float(turn[3])],vec.vsub(wrist,chest)) }
   def list level=_receiver(d,b,i,local,true)
   d["origin"]=was_origin d["right"]=was_right d["forward"]=was_forward
   if is_list(wrist) { d["wrist"]=wrist }
   [vec.vadd(chest,qrotate(turn,level[0])),qrotate(turn,level[1]),qrotate(turn,level[2]),qrotate(turn,level[3])]
}

;; How far a full left lean carries the mount, with the chest. At the 0.34 m
;; of a right lean the gun crossed the ribs and took both forearms along.
def f64 LEAN_LEFT=0.16
fn _weapon_origin(dict b,list eye,list right,list forward,bool shoulder) list {
   def bool eye_pose=b.get("eye_pose",false) && b.get("head_eye",[]).len==3
   def f64 x=float(b["x"]),y=float(b["y"]),z=float(b["z"])
   def f64 stand=1.42-1.2*float(b["prone"])-0.62*float(b["crouch"])
   def f64 sag=b.contains("torso") && float(b["prone"])<0.02 ? float(b["torso"])-1.045-(stand-1.42)*0.72 : 0.0
   mut list origin=!shoulder ? (b.get("first_person",false) || !eye_pose ? eye : b["head_eye"]) : _at([x,y+stand+high(-0.45,low(0.12,sag)),z],right,(float(b["lean"])>0.0 ? 0.34 : LEAN_LEFT)*float(b["lean"]))
   if shoulder && b.contains("stand_off") { origin=vec.vadd(origin,b["stand_off"]) }
   def f64 fly=low(1.0,high(0.0,float(b.get("fly_w",0.0))))
   def spine=_spine_now(b)
   if shoulder && (b.get("gliding",false) || fly>0.0) && spine.len==2 {
      def chest=spine[1]
      mut list up=controller.glide_up(b)
      if !b.get("gliding",false) && b.get("flight_pose_q",[]).len==4 { up=qrotate(b["flight_pose_q"],[0.0,1.0,0.0]) }
      ;; Ahead of the chest along the view: lying along the glide, the
      ;; view runs along the body, so a mount on the chest pointed the rifle
      ;; through the head and shoulders (pose matrix 15-flight-gun).
      def mount=_at(_at(chest,up,0.16),forward,0.42)
      ;; Eased in with the wings: taking the mount at once when the glide
      ;; began threw both hands at the takeoff (pose matrix POP).
      origin=_at(origin,vec.vsub(mount,origin),fly)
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
         origin=_at(origin,vec.vsub(mount,origin),prone)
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

fn _outside_body(list axes,list spine,int tool,list contacts=[]) list {
   if spine.len!=2 || spine[0].len!=3 || spine[1].len!=3 { return axes }
   def f64 barrel=tool==KATANA_SLOT ? 0.225 : nose(tool,true)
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
         def pt=_at(_at(_at(p,axes[1],float(o[0])),axes[2],float(o[1])),axes[3],float(o[2]))
         def f64 u=max(0.0,min(1.0,vec.vdot(vec.vsub(pt,a),ab)/len2))
         def off=vec.vsub(pt,_at(a,ab,u))
         def f64 d=sqrt(vec.vdot(off,off))
         if float(sm[1])-d>deepest {
            deepest=float(sm[1])-d
            push=d>1e-4 ? vec.vscale(off,1.0/d) : axes[1]
         }
      }
      if deepest<=0.0 { break }
      p=_at(p,push,deepest+0.004)
   }
   [p,axes[1],axes[2],axes[3]]
}

fn _weapon_hit(dict d,ptr q,ptr tree,list p,list dir,f64 reach,f64 radius) list {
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
;; Scope.glb spans -81..122 mm along the rail, and +/-31 mm across it.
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
      def start=_on(axes,[float(op[0]),0.0,back+length*float(i)/float(count)])
      def hit=_weapon_hit(d,q,tree,start,axes[2],reach,r)
      if hit[1].len==3 { push=high(push,reach-float(hit[0])+0.002) }
   }
   if push>0.0 { axes[0]=_at(axes[0],axes[2],-push) }
   axes
}

;; The camera reach test covers the hands. Extend it to the actual muzzle,
;; including yaw, cant and the offset of the receiver from the camera.
fn _clearance(dict b,ptr q,ptr tree,list eye,list axes,int tool,f64 dt,f64 tuck,dict d,dict weapon) list {
   def f64 barrel=nose(tool,true)+attach.length(d,tool)
   ;; A straight eye-to-muzzle chord can miss a jamb next to the stock.
   ;; Sweep to the receiver first, then along the physical barrel.
   ;; A folded weapon hangs below the eye. Swept down from there, the wall
   ;; ahead stopped it half way, at the ribs, muzzle down, and the hands ended
   ;; up inside the chest: sweep out level with it instead.
   def from=[eye[0],float(eye[1])+(float(axes[0][1])-float(eye[1]))*service.smooth(tuck),eye[2]]
   def arm=vec.vsub(axes[0],from)
   if cast.sphere(q,tree,from[0],from[1],from[2],arm[0],arm[1],arm[2],0.067) {
      axes[0]=_at(from,arm,high(0.0,cast.fraction(q)-0.02))
   }
   ;; Use the real rearmost vertex and the fitted stock's travel.
   def box=weapon.get("hold",{}).get("box",[])
   def str stock=attach.stock(d,tool)
   def f64 tail=box.len==6 ? high(0.0,float(box[5])) : 0.0
   def f64 rear=stock=="Fixed" ? tail : stock=="Collapsed" ? high(0.0,tail-0.06) : low(tail,0.10)
   def forward=axes[3]
   if rear>0.05 {
      def back=_weapon_hit(d,q,tree,axes[0],vec.vscale(forward,-1.0),rear,0.045)
      if back[1].len==3 { axes[0]=_at(axes[0],forward,rear-float(back[0])+0.003) }
   }
   def p=axes[0]
   def hit=_weapon_hit(d,q,tree,p,forward,barrel,tuck>0.35 ? 0.04 : 0.045)
   def f64 fraction=float(hit[0])/barrel
   def ray=vec.vscale(forward,barrel)
   if tuck>0.35 {
      ;; A folded weapon keeps its pose. Slide it straight off the surface.
      b["wall_rotation"]=0
      if hit[1].len==3 {
         def n=hit[1]
         def f64 room=high(0.0,-vec.vdot(vec.vsub(p,from),n)-0.155)
         axes[0]=_at(p,n,low(room,high(0.0,-vec.vdot(ray,n)*(1.0-fraction))+0.01))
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
      if available<0.0 { axes[0]=_at(p,n,-available) }
      if into>limit {
         mut list tangent=_at(forward,n,into)
         ;; A head-on wall needs a stable bend plane. Bias progressively
         ;; toward low ready to avoid a sudden switch near normal incidence.
         def f64 bias=low(1.0,high(0.0,(into-0.82)/0.16))
         if bias>0.0 {
            def low_ready=_at(vec.vscale(axes[2],-1.0),n,vec.vdot(axes[2],n))
            tangent=_at(tangent,low_ready,bias*bias)
            if vec.vdot(tangent,tangent)<0.000001 { tangent=low_ready }
         }
         if vec.vdot(tangent,tangent)>0.000001 {
            def clear=_at(vec.vscale(vec.vunit(tangent),sqrt(high(0.0,1.0-limit*limit))),n,-limit)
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
      def corrected=_weapon_hit(d,q,tree,axes[0],axes[3],barrel,0.04)
      if corrected[1].len==3 {
         def f64 retreat=low(0.18,barrel-float(corrected[0])+0.006)
         axes[0]=_at(axes[0],axes[3],-retreat)
      }
   } else { b["wall_rotation"]=0 }
   _clear_optic(d,q,tree,axes,tool)
}

fn _idle(dict d) {
   "Forget the magazine change."
   d["job"]={}
   d["work"]=0.0 d["handle"]=0.0 d["reload"]=0.0
}

;; Spare magazines hang on the left hip. The answer is in receiver axes.
fn _pouch(dict b,dict d) list {
   def axes=b.get("grip",[])
   if axes.len!=4 { return [-0.25,-0.42,-0.20] }
   def f64 a=float(b["yaw"])*0.01745329252
   def f64 up=0.86-0.38*float(b["crouch"])-0.72*float(b["prone"])
   def p=[float(b["x"])+sin(a)*0.13-cos(a)*0.21,float(b["y"])-0.18+up+0.05,float(b["z"])-cos(a)*0.13-sin(a)*0.21]
   def delta=vec.vsub(p,axes[0])
   [vec.vdot(delta,axes[1]),vec.vdot(delta,axes[2]),vec.vdot(delta,axes[3])]
}

fn _world(list axes,list v) list { vec.vadd(vec.vscale(axes[1],float(v[0])),vec.vadd(vec.vscale(axes[2],float(v[1])),vec.vscale(axes[3],float(v[2])))) }

;; The empty magazine leaves the well as a body of its own.
fn _spill(dict d,dict b,dict weapon,dict job) {
   def axes=b.get("grip",[]),a=weapon.get("anatomy",{})
   if axes.len!=4 || a.len==0 { return }
   def x=axes[1],y=_world(axes,a["axis"]),z=vec.vcross(x,y)
   def p=vec.vadd(axes[0],_world(axes,service.place(job["mag"],a["centre"])))
   def f64 s=float(job.get("speed",1.0))
   def v=[float(b["vx"])-float(y[0])*s,float(b["vy"])-float(y[1])*s,float(b["vz"])-float(y[2])*s]
   ;; It leaves at the size the gun drew it (rangeview._sized scales about
   ;; the well end, so the centre drops by half*(along-1) along the axis).
   def list shape=attach.mag_shape(d,int(d["held"]))
   def f64 along=float(shape[0]),across=float(shape[1])
   def list h=a["half"]
   def list half=[float(h[0])*across,float(h[1])*along,float(h[2])*across]
   def at=vec.vsub(p,vec.vscale(y,float(h[1])*(along-1.0)))
   def int id=loose.toss(d["loose"],"mag"+to_str(model_mesh(int(d["held"]))),at,loose.quat(x,y,z),half,0.22*along*across,v,vec.vscale(x,1.6),45.0)
   if id>0 && (along!=1.0 || across!=1.0) {
      for item in d["loose"]["items"] { if int(item["id"])==id { item["scale"]=[across,along,across] } }
   }
}

;; Let go of the weapon. A tap sets it down; a wind-up sends it flying.
fn _throw(dict d,dict b,dict item,int held) {
   def axes=b.get("grip",[])
   if axes.len!=4 { return }
   def f64 wind=float(d.get("wind",0.0)),force=wind*wind
   def x=axes[1],y=axes[2],z=vec.vscale(axes[3],-1.0)
   def box=item.get("hold",{}).get("box",[-0.02,-0.1,-0.2,0.02,0.06,0.2])
   mut list half=[],middle=[]
   for k in range(3) { half=half.append(0.5*(float(box[k+3])-float(box[k]))) middle=middle.append(0.5*(float(box[k+3])+float(box[k]))) }
   def q=loose.quat(x,y,z)
   item["middle"]=middle item["turn"]=q
   def f=d["forward"]
   def f64 speed=0.9+10.5*force
   def v=[float(b["vx"])+float(f[0])*speed,float(b["vy"])+float(f[1])*speed+0.5+1.7*force,float(b["vz"])+float(f[2])*speed]
   ;; Over the top, with a little wobble that grows with the effort.
   def spin=vec.vadd(vec.vscale(d["right"],-1.2-9.0*force),vec.vscale(axes[2],0.8+1.5*force))
   item["body"]=loose.toss(d["loose"],"tool",vec.vadd(axes[0],qrotate(q,middle)),q,half,held==0 ? 1.0 : 3.6,v,spin)
   item["pos"]=axes[0]
   item["owned"]=int(item["body"])==0
   d["wind"]=0.0
}

;; Seconds from the press until the hand has the weapon, then until it is up.
mut bool _trace_pickup=false
def f64 GRAB=0.46
def f64 RISE=0.40

;; Where a weapon lies, as the frame the hands hold: point, right, up, ahead.
fn _lying(dict item) list {
   if item.contains("turn") {
      return [item["pos"],qrotate(item["turn"],[1.0,0.0,0.0]),qrotate(item["turn"],[0.0,1.0,0.0]),qrotate(item["turn"],[0.0,0.0,-1.0])]
   }
   [item["pos"],[0.0,1.0,0.0],[-1.0,0.0,0.0],[0.0,0.0,-1.0]]
}

;; A weapon just taken travels from where it lay into the hands. The arms
;; follow the grip frame, so they carry it up.
fn _pickup_lift_tick(dict d,f64 dt) {
   ;; The held slot is a rendering proxy until the lift reaches the hands.
   ;; Only then is it selectable inventory. This runs for the katana too,
   ;; which uses its own hand rig instead of _rise.
   if !d.contains("pickup_pending") { return }
   def int i=int(d["pickup_pending"])
   if i<0 || i>=d["tools"].len { d.remove("pickup_pending") d.remove("lift") d.remove("lift_off") return }
   def f64 t=low(1.0,float(d.get("lift_t",0.0))+dt/RISE)
   d["lift_t"]=t
   if t<1.0 { return }
   d["tools"][i]["owned"]=true
   d["pickup"]=false
   d.remove("pickup_pending") d.remove("lift") d.remove("lift_off")
}

fn _rise(dict d,list axes,f64 dt) list {
   if !d.contains("lift") || axes.len!=4 { return axes }
   def f64 t=low(1.0,float(d["lift_t"]))
   def from=d["lift"]
   if t>=1.0 { return axes }
   def f64 k=t*t*t*(t*(t*6.0-15.0)+10.0)
   ;; The weapon rides with the hands: keep its offset from the hold as it
   ;; was when the fingers closed and let only that offset shrink, so
   ;; standing up carries it instead of leaving it behind on a world path.
   if !d.contains("lift_off") { d["lift_off"]=vec.vsub(from[0],axes[0]) }
   def p=vec.vadd(vec.vadd(axes[0],vec.vscale(d["lift_off"],1.0-k)),[0.0,0.06*sin(3.14159265*k),0.0])
   ;; Axis-wise interpolation collapses at a half turn. Interpolate
   ;; the rigid frame along its shortest arc, including upside-down drops.
   def start=loose.quat(from[1],from[2],vec.vscale(from[3],-1.0))
   def goal=loose.quat(axes[1],axes[2],vec.vscale(axes[3],-1.0))
   def turn=qslerp(start,goal,k)
   [p,qrotate(turn,[1.0,0.0,0.0]),qrotate(turn,[0.0,1.0,0.0]),qrotate(turn,[0.0,0.0,-1.0])]
}

fn _mix(list a,list b,f64 k) list {
   [float(a[0])+(float(b[0])-float(a[0]))*k,float(a[1])+(float(b[1])-float(a[1]))*k,float(a[2])+(float(b[2])-float(a[2]))*k]
}

fn background(dict d,dict b,f64 dt,bool fallen) {
   d["lab_time"]=float(d.get("lab_time",0.0))+dt
   ;; Notices expire whatever is held. Counted only by the gravity and
   ;; gate tools, one stayed on screen for good with a gun in hand.
   d["notice_time"]=high(0.0,float(d.get("notice_time",0.0))-dt)
   if !d.contains("loose") { return }
   if fallen {
      d["carry"]=0 d["cues"]=[] d["flash"]=0.0 d["queued_shot"]=false
      d["melee"]=0.0
   }
   def set=d["loose"]
   if !fallen { loose.walker(set,float(b["x"]),float(b["y"])-0.18,float(b["z"]),float(b["vx"]),float(b["vy"]),float(b["vz"]),1.75-0.62*float(b["crouch"])-1.3*float(b["prone"]))
   } else { set["walk"]=[] }
   loose.update(set,dt)
   ;; Debug: NY_CRATE_BREAK=<seconds> hits every crate once at that time,
   ;; from the side, to film the break without aiming. Default off.
   if !d.contains("crate_break") { d["crate_break"]=cmn.env_trim("NY_CRATE_BREAK") }
   if to_str(d["crate_break"]).len>0 && float(d.get("lab_time",0.0))>to_str(d["crate_break"]).atof() {
      d["crate_break"]=""
      for item in set["items"] {
         if item["kind"]!="crate" { continue }
         def pose=loose.frame(set,int(item["id"]))
         if pose.len==2 { _=lab.hit(set,int(item["id"]),vec.vadd(pose[0],[0.2,0.05,0.0]),[-1.0,0.0,0.0],9.0) }
      }
   }
   drill.update(d,b,dt)
   doors.update(d,b,dt)
   if !fallen { doors.block(d,b) vault.block(b) _barrel_block(d,b) turrets.block(d,b) controls.block(d,b) gallery.block(d,b) }
   for target in d["targets"] {
      _ride(target,dt)
      _tick(d,target,b,dt)
      if !fallen && abs(float(target.get("tilt",0.0)))<0.35 { _block(b,target) }
   }
   ;; Weapons on the ground move with their bodies.
   for item in d["tools"] {
      if int(item.get("body",0))==0 { continue }
      def at=loose.frame(set,int(item["body"]))
      if at.len!=2 { item["body"]=0 item["owned"]=true continue }
      item["turn"]=at[1]
      item["pos"]=vec.vsub(at[0],qrotate(at[1],item["middle"]))
   }
}

;; Hands: a three-hit combo. Jab with the lead hand, cross with the rear,
;; hook with the lead again. A press within 0.45 s of the last strike
;; chains to the next; a press during a strike is kept for its end. The
;; contact lands 42% of the way in, after the wind-up.
mut list _strike_time=[0.30,0.36,0.44]
mut list _strike_force=[10.0,16.0,21.0]

;; Charged melee, for fists and the katana. A press still strikes at once;
;; keep holding after that blow ends and the next one winds up over 0.9 s.
;; Letting go throws it, scaled by the share wound (a release under 15% is
;; dropped). Returns the share on the release frame, else 0. b["charge"]
;; drives the coil pose and the HUD bar.
def f64 MELEE_WIND=0.9

fn _charge(dict d,dict b,bool busy,f64 dt) f64 {
   def bool held=d.get("fire_held",false)
   mut f64 c=float(d.get("melee_charge",0.0))
   mut f64 out=0.0
   if held && !busy {
      c=low(1.0,c+dt/MELEE_WIND) d["charging"]=true
   } elif !held && d.get("charging",false) {
      if c>=0.15 { out=c }
      c=0.0 d["charging"]=false
   } elif !held { c=0.0 d["charging"]=false }
   d["melee_charge"]=c
   b["charge"]=d.get("charging",false) ? c : 0.0
   out
}

;; A heavy blow lunges: up to 5 m/s along the look on the ground.
fn _lunge(dict b,list f,f64 heavy) {
   if !b["ground"] { return }
   def f64 push=1.5+3.5*heavy
   b["vx"]=float(b["vx"])+float(f[0])*push b["vz"]=float(b["vz"])+float(f[2])*push
}

fn _melee(dict d,dict b,ptr q,ptr tree,list f,bool tap,f64 dt) {
   def f64 old=float(d.get("melee",0.0))
   if tap && old>0.0 { d["buffer"]=0.25 }
   d["buffer"]=high(0.0,float(d.get("buffer",0.0))-dt)
   d["chain"]=high(0.0,float(d.get("chain",0.0))-dt)
   def f64 heavy=_charge(d,b,old>0.0 || tap,dt)
   if heavy>0.0 && old<=0.0 {
      ;; A wound-up hook from the rear hand: longer, harder, lunging.
      d["combo"]=2.0 d["fist"]=0 d["strike_len"]=0.50 d["heavy"]=heavy d["buffer"]=0.0
      d["melee"]=0.50 b["fist"]=0 b["punch_kind"]=2.0
      _lunge(b,f,heavy)
      return
   }
   def bool start=old<=0.0 && (tap || float(d["buffer"])>0.0)
   if start {
      d["heavy"]=0.0
      def int next=float(d["chain"])>0.0 ? (int(float(d.get("combo",2.0)))+1)%3 : 0
      d["combo"]=float(next) d["buffer"]=0.0
      d["fist"]=next==1 ? 1 : 0
      d["strike_len"]=float(_strike_time[next])
   }
   def int kind=int(float(d.get("combo",0.0)))
   def f64 span=float(d.get("strike_len",0.36))
   def f64 left=start ? span : high(0.0,old-dt)
   d["melee"]=left b["fist"]=int(d.get("fist",0)) b["punch_kind"]=float(kind)
   if left<=0.0 && old>0.0 { d["chain"]=0.45 }
   ;; Guard stays up through the combo window, then drops.
   b["guard"]=low(1.0,high(0.0,float(b.get("guard",0.0))+(left>0.0 || float(d["chain"])>0.0 ? 7.0 : -3.0)*dt))
   def f64 phase=1.0-left/span
   b["jab"]=left>0.0 ? sin(3.14159265*(phase<0.42 ? phase/0.84 : 0.5+(phase-0.42)/1.16)) : 0.0
   def f64 contact=span*0.58
   if old<=contact || left>contact { return }
   def f64 heavy=float(d.get("heavy",0.0))
   b["kick"]=float(b.get("kick",0.0))+0.10+0.05*float(kind)+0.25*heavy
   _strike(d,b,q,tree,f,float(_strike_force[kind])*(1.0+2.5*heavy),(2.4+0.8*float(kind))*(1.0+2.0*heavy),1.12+0.6*heavy,24.0+8.0*heavy)
   d["hit_heavy"]=heavy
   d["heavy"]=0.0
}

;; One close blow from the chest: a loose body is shoved, a target takes
;; the force. Shared by the punches, the bash and the katana. Melee does not need
;; exact aim: when the centre line misses, a fan of lines up to `spread`
;; degrees either side (and a little up and down) looks for a target or a
;; loose body, nearest the centre first, and the blow turns onto it. A
;; target found off centre also pulls the body a step in, so the hit
;; connects instead of stopping short.
fn _strike(dict d,dict b,ptr q,ptr tree,list f,f64 force,f64 shove,f64 reach=1.12,f64 spread=24.0) {
   def origin=[b["x"],float(b["y"])+1.21-0.62*float(b["crouch"]),b["z"]]
   mut list aim=f
   mut f64 distance=reach
   mut int hit= -1,item=0
   mut f64 wall=reach
   def list fan=[[0.0,0.0],[0.35,0.0],[-0.35,0.0],[0.0,0.35],[0.0,-0.45],[0.7,0.0],[-0.7,0.0],[1.0,0.0],[-1.0,0.0],[0.5,-0.6],[-0.5,-0.6]]
   for k in range(fan.len) {
      def f64 yaw=float(fan[k][0])*spread*0.01745329252,lift=float(fan[k][1])*spread*0.01745329252
      def f64 c=cos(yaw),s=sin(yaw)
      def dir=vec.vunit([float(f[0])*c-float(f[2])*s,float(f[1])+lift,float(f[0])*s+float(f[2])*c])
      ;; Off-centre lines reach a little less, like the tip of an arc.
      def f64 span=reach*(1.0-0.12*abs(float(fan[k][0])))
      mut f64 far=span
      if cast.sphere(q,tree,origin[0],origin[1],origin[2],dir[0]*far,dir[1]*far,dir[2]*far,0.075) { far*=cast.fraction(q) }
      if k==0 { wall=far }
      mut int got= -1
      for i in range(d["targets"].len) {
         def f64 t=board_hit(d["targets"][i],origin,dir,far)
         if t<far { far=t got=i }
      }
      def int body=lab.nearest(d["loose"],q,tree,origin,dir,far)
      if body>0 || got>=0 { aim=dir distance=far hit=got item=body break }
   }
   ;; A blow that meets a gallery figure or the bag shoves it.
   def gal=gallery.ray(d,origin,f,item>0 || hit>=0 ? distance : wall)
   if int(gal[0])!=0 { gallery.hit(d,int(gal[0]),f,shove*9.0) d["contact_sound"]=true d["swings"]=int(d.get("swings",0))+1 return }
   ;; A blow along the centre line that meets a control button presses it.
   if controls.strike(d,origin,f,item>0 || hit>=0 ? distance : wall) { d["contact_sound"]=true d["swings"]=int(d.get("swings",0))+1 return }
   if item>0 {
      def at=loose.frame(d["loose"],item)
      loose.strike(d["loose"],item,at[0],vec.vscale(aim,shove))
   } elif hit>=0 {
      _fall(d,hit,aim,vec.vmad(origin,aim,distance),force)
      d["score"]=int(d["score"])+1
   }
   ;; Step into a target that was found off centre or at the far end.
   if (item>0 || hit>=0) && b["ground"] && distance>0.55 {
      def f64 step=low(2.2,(distance-0.55)*3.0)
      b["vx"]=float(b["vx"])+float(aim[0])*step b["vz"]=float(b["vz"])+float(aim[2])*step
   }
   if cmn.env_truthy("NY_MELEE_TRACE") { print("[strike] hit",hit,"item",item,"distance",distance,"dot",vec.vdot(aim,f)) }
   d["contact_sound"]=item>0 || hit>=0 || wall<reach
   d["swings"]=int(d.get("swings",0))+1
}

;; The katana (Katana.glb, guard at the origin, blade toward -Z) is held in
;; both hands through the gun grip IK: the swing moves the blade frame
;; through key poses and the wrists follow the handle. A press cuts,
;; alternating a diagonal and a flat cut; a wound-up press is an overhead
;; cut with a lunge. The edge leads each cut.
def int KATANA_SLOT=4
def f64 KATANA=0.62

;; Right hand just behind the guard, left at the pommel, both wrists under
;; the handle, fingers over the top, index toward the blade.
fn _katana_hands() list {
   [-0.035,-0.045,-0.205,0.070,0.100,0.020,
      0.035,-0.045,-0.070,-0.070,0.100,0.020,
      0.0,0.008,0.060,0.0,0.008,0.060]
}

;; [guard right, up, ahead, blade right, up, ahead] in the view frame: the
;; middle guard (key 0), then each cut's wind-up (1) and finish (2).
fn _katana_key(int kind,int k) list {
   ;; Middle guard: hands centred at the navel, blade up and forward. Higher
   ;; and to the right (0.07,-0.34) each elbow had to rise and the left
   ;; forearm ran across the chest at shoulder height (captures 2026-12-26).
   if k==0 { return [-0.01,-0.48,0.38,0.0,0.82,0.57] }
   if kind==0 { return k==1 ? [0.20,-0.02,0.26,0.35,0.80,-0.45] : [-0.16,-0.40,0.42,-0.65,-0.45,0.62] }
   if kind==1 { return k==1 ? [0.30,-0.22,0.22,0.85,0.15,-0.40] : [-0.24,-0.24,0.40,-0.80,0.05,0.60] }
   k==1 ? [0.06,0.10,0.18,0.05,0.55,-0.83] : [0.02,-0.42,0.45,0.0,-0.55,0.83]
}

;; The blade has weight. Grip and blade direction chase the keyed pose
;; through an underdamped spring kept relative to the body, so turning the
;; view drags the sword after the look and settles with a little sway, and a
;; cut carries on past its finish before it comes back. Cuts use a stiffer,
;; looser spring than the guard. Substeps keep it stable on long frames; a
;; fresh draw (or a gap over 0.3 s) starts at the keyed pose.
fn _katana_spring(dict d,list origin,list p0,list a0,f64 dt,bool cutting) list {
   def rel=vec.vsub(p0,origin)
   def f64 now=float(d.get("lab_time",0.0))
   def bool stale=!d.contains("kat_x") || now-float(d.get("kat_seen",-1.0))>0.3
   d["kat_seen"]=now
   if stale || dt<=0.0 {
      if stale { d["kat_x"]=rel d["kat_v"]=[0.0,0.0,0.0] d["kat_a"]=a0 d["kat_w"]=[0.0,0.0,0.0] d["kat_up"]=[] }
      return [vec.vadd(origin,d["kat_x"]),d["kat_a"],[0.0,0.0,0.0]]
   }
   def f64 k=cutting ? 520.0 : 150.0
   def f64 c=2.0*sqrt(k)*(cutting ? 0.50 : 0.62)
   mut list x=d["kat_x"]
   mut list v=d["kat_v"]
   mut list a=d["kat_a"]
   mut list w=d["kat_w"]
   def f64 span=low(dt,0.1)
   def int n=int(span/0.006)+1
   def f64 h=span/float(n)
   for i in range(n) {
      v=vec.vadd(v,vec.vscale(vec.vsub(vec.vscale(vec.vsub(rel,x),k),vec.vscale(v,c)),h))
      x=vec.vadd(x,vec.vscale(v,h))
      w=vec.vadd(w,vec.vscale(vec.vsub(vec.vscale(vec.vsub(a0,a),k*1.2),vec.vscale(w,c*1.1)),h))
      a=vec.vunit(vec.vadd(a,vec.vscale(w,h)))
   }
   ;; The arms only give so far: the grip trails at most 18 cm.
   def gap=vec.vsub(x,rel)
   def f64 far=sqrt(vec.vdot(gap,gap))
   if far>0.18 { x=vec.vadd(rel,vec.vscale(gap,0.18/far)) v=vec.vscale(v,0.5) }
   ;; Limit body-relative guard travel even when the lag correction fires.
   ;; Keep the spring velocity consistent with the accepted displacement.
   def step=vec.vsub(x,d["kat_x"])
   def f64 travel=sqrt(vec.vdot(step,step)),budget=3.05*span
   if travel>budget {
      v=vec.vscale(step,budget/(travel*span))
      x=vec.vmad(d["kat_x"],v,span)
   }
   d["kat_x"]=x d["kat_v"]=v d["kat_a"]=a d["kat_w"]=w
   if cmn.env_truthy("NY_MELEE_TRACE") { def lagv=vec.vsub(rel,x) print("[katana] lag",sqrt(vec.vdot(lagv,lagv)),"turn",vec.vdot(a,a0)) }
   ;; Tip velocity (blade 0.75 m), body-relative.
   [vec.vadd(origin,x),a,vec.vadd(v,vec.vscale(w,0.75))]
}

fn _katana_tip(list k,list r,list u,list f) list {
   _at(_at(_at(_at(_at(_at([0.0,0.0,0.0],r,float(k[0])),u,float(k[1])),f,float(k[2])),r,0.75*float(k[3])),u,0.75*float(k[4])),f,0.75*float(k[5]))
}

fn _smooth01(f64 t) f64 {
   def f64 x=low(1.0,high(0.0,t))
   x*x*(3.0-2.0*x)
}

;; The guard's least room in front of the chest. At 0.22 both forearms lay
;; against the belly, so they could only clear it with folded wrists.
def f64 KATANA_ROOM=0.27

;; The farthest the guard sits from the chest looking straight down in first
;; person, within both arms' reach.
def f64 KATANA_DOWN_ROOM=0.36

;; Sines of the pitch the sword frame follows: 34 degrees cutting, 12 at guard.
def f64 KATANA_CUT_PITCH=0.559
def f64 KATANA_GUARD_PITCH=0.208

fn _katana(dict d,dict b,ptr q,ptr tree,list f,bool tap,f64 dt,list tools) {
   def f64 old=float(d.get("katana",0.0))
   def f64 heavy=_charge(d,b,old>0.0 || tap,dt)
   mut bool begin=false
   if tap && old<=0.0 {
      d["katana_kind"]=(int(d.get("katana_kind",1))+1)%2
      d["katana_len"]=KATANA d["heavy"]=0.0
      begin=true
   } elif heavy>0.0 && old<=0.0 {
      d["katana_kind"]=2 d["katana_len"]=KATANA*1.3 d["heavy"]=heavy
      _lunge(b,f,heavy)
      begin=true
   }
   if begin { d["katana"]=float(d["katana_len"]) d["katana_hit"]=false d["katana_swish"]=false d["buffer"]=0.0 }
   def f64 span=float(d.get("katana_len",KATANA))
   ;; Hit-stop: the blade holds still a moment where it bites.
   def f64 stop=float(d.get("katana_stop",0.0))
   d["katana_stop"]=high(0.0,stop-dt)
   def f64 left=begin ? span : high(0.0,old-(stop>0.0 ? 0.0 : dt))
   d["katana"]=left
   def int kind=int(d.get("katana_kind",0))
   def f64 t=left>0.0 ? 1.0-left/span : 0.0
   ;; Ready to wind-up, a fast cut through, then back to the middle guard.
   mut f64 w1=0.0,w2=0.0
   if left>0.0 {
      if t<0.28 { w1=_smooth01(t/0.28) }
      elif t<0.50 { def f64 cut=(t-0.28)/0.22 w1=1.0-cut*cut w2=cut*cut }
      else { w2=1.0-_smooth01((t-0.50)/0.50) }
   }
   def a=_katana_key(kind,0),c=_katana_key(kind,1),e=_katana_key(kind,2)
   mut list g=[]
   for k in range(6) { g=g.append(float(a[k])*(1.0-w1-w2)+float(c[k])*w1+float(e[k])*w2) }
   ;; The sword frame follows the look only 34 degrees up or down during a
   ;; cut, and 12 at the guard: at a steep pitch the keyed offsets carry the
   ;; hands over the head or back into the body (looking down, the guard
   ;; at the navel swung under the ribs: katana_down TORSO 83 of 151).
   ;; Strikes still aim along the full look.
   mut list r=d["right"]
   def f64 flat=sqrt(float(f[0])*float(f[0])+float(f[2])*float(f[2]))
   def f64 cutting=low(1.0,w1+w2)
   def f64 reach=KATANA_CUT_PITCH*cutting+KATANA_GUARD_PITCH*(1.0-cutting)
   def f64 sp=low(reach,high(-reach,float(f[1])))
   def f64 cp=sqrt(1.0-sp*sp)
   mut list fk=vec.vcross([0.0,1.0,0.0],r)
   if flat>0.01 { fk=[float(f[0])/flat*cp,sp,float(f[2])/flat*cp] }
   mut list u=vec.vcross(r,fk)
   ;; In flight the sword's frame is the body's own.
   def f64 fly=low(1.0,high(0.0,float(b.get("fly_w",0.0))))
   def turn=_flight_turn(b)
   def bool flown=fly>0.0 && turn.len==4
   if flown {
      def frame=_blend_frame([[0.0,0.0,0.0],r,u,fk],[[0.0,0.0,0.0],qrotate(turn,[1.0,0.0,0.0]),qrotate(turn,[0.0,1.0,0.0]),qrotate(turn,[0.0,0.0,-1.0])],fly)
      r=frame[1] u=frame[2] fk=frame[3]
   }
   def bob=sin(float(b["phase"])*12.566370614)*float(b["stride"])*0.012
   ;; In first person the middle guard sits higher and further right, so
   ;; the hands stay in view and the blade crosses toward the centre.
   def f64 rest=1.0-low(1.0,w1+w2)
   def f64 fp=b.get("eye_pose",b.get("first_person",false)) ? rest*(1.0-low(1.0,high(0.0,float(b.get("fly_w",0.0))))) : 0.0
   mut list p0=_at(_at(_at(d["origin"],r,float(g[0])+0.121*fp),u,float(g[1])+bob+0.324*fp),fk,float(g[2])+0.077*fp)
   ;; Looking down, the pitched keys carried a cut's finish back beside the
   ;; left hip and the right forearm crossed the belly (pose matrix
   ;; katana_down TORSO 19 of 136). The hands keep the guard's room in
   ;; front of the chest, measured level along the body.
   def spine=_spine_now(b)
   if spine.len==2 && (flat>0.01 || flown) {
      def list level=flown ? fk : [float(f[0])/flat,0.0,float(f[2])/flat]
      def f64 room=vec.vdot(vec.vsub(p0,spine[1]),level)
      if room<KATANA_ROOM { p0=_at(p0,level,KATANA_ROOM-room) }
      ;; First person, looking down, the body stands back of the lens (gait
      ;; `_contacts` anchor) and the eye-hung guard ended 0.56 m out from the
      ;; chest, 10 cm past both hands (left hand open off the handle).
      def f64 down=!flown && b.get("eye_pose",b.get("first_person",false)) ? service.smooth((-float(f[1])-FP_DOWN_FROM)/(1.0-FP_DOWN_FROM)) : 0.0
      if down>0.0 && room>KATANA_DOWN_ROOM { p0=_at(p0,level,(KATANA_DOWN_ROOM-room)*down) }
   }
   ;; Clear the reticle at rest and show the flat of the blade. Keep
   ;; the same finish and reach on every cut in both camera modes.
   def ahead0=vec.vunit(_at(_at(vec.vscale(r,float(g[3])-0.27*fp),u,float(g[4])-0.14*fp),fk,float(g[5])+0.10*fp))
   def sprung=_katana_spring(d,d["origin"],p0,ahead0,dt,left>0.0)
   def p=sprung[0],ahead=sprung[1]
   ;; The spine (+Y of the model) faces up at rest and away from the cut
   ;; while it swings.
   ;; The cut's own direction: from the wind-up tip to the finish tip of
   ;; the keys (blade 0.75 m), in the world. The edge turns to it during the
   ;; wind-up and keeps it through the cut.
   def cut=vec.vsub(_katana_tip(e,r,u,fk),_katana_tip(c,r,u,fk))
   def away=vec.vdot(cut,cut)>1e-6 ? vec.vscale(vec.vunit(cut),-1.0) : u
   ;; Follow through the impact and unwind continuously. Switching back
   ;; to full roll midway through recovery kicked the rear wrist around.
   def f64 swing=left>0.0 ? _smooth01(t/0.28)*(1.0-_smooth01((t-0.50)/0.50)) : 0.0
   mut list want=_at(vec.vscale(_at(u,r,0.22*fp),1.0-swing),away,swing)
   ;; Let the tip steer a little during recovery. Turning the camera
   ;; while idle must never twist the hilt through a half turn.
   def tipv=sprung[2]
   def across=vec.vsub(tipv,vec.vscale(ahead,vec.vdot(tipv,ahead)))
   def f64 speed=sqrt(vec.vdot(across,across))
   if speed>1.0 && left>0.0 && t>0.62 {
      def f64 lead=low(0.24,(speed-1.0)*0.12)*swing
      want=_at(vec.vscale(want,1.0-lead),vec.vunit(across),-lead)
   }
   mut list up=vec.vsub(want,vec.vscale(ahead,vec.vdot(want,ahead)))
   if vec.vdot(up,up)<1e-6 {
      def fallback=abs(vec.vdot(ahead,u))<0.92 ? u : r
      up=vec.vsub(fallback,vec.vscale(ahead,vec.vdot(fallback,ahead)))
   }
   up=vec.vunit(up)
   ;; In the raised guard the left forearm approaches the hilt from
   ;; below. Roll both palms with it, then unwind as the cutting edge
   ;; takes over. The same turn at waist level would fold the other hand.
   def f64 slicing=_smooth01((t-0.31)/0.08)*(1.0-_smooth01((t-0.46)/0.11))
   def f64 roll=0.26*rest-1.67*fp-(kind==0 ? 1.24 : 0.96)*swing*(1.0-slicing)
   up=_at(vec.vscale(up,cos(roll)),vec.vcross(ahead,up),sin(roll))
   ;; Roll the blade about its own axis toward that, at most 30 rad/s, so a
   ;; reversal turns the wrist instead of snapping through the flat.
   def prev=d.get("kat_up",[])
   if prev.len==3 && dt>0.0 {
      mut list was=vec.vsub(prev,vec.vscale(ahead,vec.vdot(prev,ahead)))
      if vec.vdot(was,was)>1e-6 {
         was=vec.vunit(was)
         def f64 ang=atan2(vec.vdot(vec.vcross(was,up),ahead),vec.vdot(was,up))
         def f64 cap=30.0*low(dt,0.1)
         def f64 step=ang>cap ? cap : (ang< -cap ? -cap : ang)
         up=vec.vunit(_at(vec.vscale(was,cos(step)),vec.vcross(ahead,was),sin(step)))
      }
   }
   d["kat_up"]=up
   if cmn.env_truthy("NY_MELEE_TRACE") && speed>1.0 && left>0.0 { print("[katana] edge lead",-vec.vdot(up,vec.vunit(across)),"speed",speed,"t",t) }
   b["grip"]=[p,vec.vcross(ahead,up),up,ahead]
   ;; The katana's own solved hold (rangeview: grips.load) when it
   ;; exists; the authored contacts and the rifle's fingers otherwise.
   def own=tools[KATANA_SLOT].get("hold",{})
   b["contacts"]=own.get("contacts",[]).len>=18 ? own["contacts"] : _katana_hands()
   b["tracked"]=true
   b["support_fit"]=1.0
   b["lower"]=0.0
   def borrowed=own.contains("left") ? own : tools[1].get("hold",{})
   b["fingers"]=borrowed.contains("left") ? [borrowed["left"],borrowed["right"],1.0,1.0] : []
   b["katana_phase"]=left>0.0 ? high(0.001,t) : 0.0
   if cmn.env_truthy("NY_MELEE_TRACE") && left>0.0 { print("[katana] kind",kind,"t",t) }
   ;; The blade whistles as the cut starts (foley counts `blades`).
   if left>0.0 && t>=0.28 && !d.get("katana_swish",true) {
      d["katana_swish"]=true
      d["blades"]=int(d.get("blades",0))+1
      d["blade_heavy"]=float(d.get("heavy",0.0))
   }
   if left>0.0 && t>=0.40 && !d.get("katana_hit",true) {
      d["katana_hit"]=true
      def f64 hh=float(d.get("heavy",0.0))
      b["kick"]=float(b.get("kick",0.0))+0.10+0.25*hh
      _strike(d,b,q,tree,f,34.0*(1.0+1.2*hh),4.0*(1.0+1.5*hh),1.9+0.2*hh,kind==2 ? 30.0 : 50.0)
      if d.get("contact_sound",false) { d["katana_stop"]=0.07+0.05*hh d["blade_hits"]=int(d.get("blade_hits",0))+1 }
      d["hit_heavy"]=hh
      d["heavy"]=0.0
   }
}

;; Quick melee with a gun in hand (X; no pad button is free yet): a 0.45 s shove with
;; the receiver. It lands 40% in through _strike (fan aim, step-in) with
;; force 14 (about 22 damage) at 1.3 m, and the kill feed credits "Bash". The trigger waits
;; for it to finish; a reload or a climb refuses it.
def f64 BASH=0.45

fn _bash(dict d,dict b,ptr q,ptr tree,list f,bool press,f64 dt) {
   def f64 old=float(d.get("bash",0.0))
   mut f64 left=high(0.0,old-dt)
   if press && !d.get("bash_held",false) && old<=0.0 {
      left=BASH d["bash_hit"]=false
      if cmn.env_truthy("NY_MELEE_TRACE") { print("[bash] start held",d.get("held",-1)) }
   }
   d["bash_held"]=press
   d["bash"]=left
   if left>0.0 && 1.0-left/BASH>=0.40 && !d.get("bash_hit",true) {
      d["bash_hit"]=true
      b["kick"]=float(b.get("kick",0.0))+0.15
      d["blame"]="Bash"
      _strike(d,b,q,tree,f,14.0,4.0,1.3,24.0)
      d.remove("blame")
   }
}

fn _bash_push(dict d) f64 {
   ;; 0 at rest, 1 at the blow: out over the first 40%, back over the rest.
   def f64 left=float(d.get("bash",0.0))
   if left<=0.0 { return 0.0 }
   def f64 phase=1.0-left/BASH
   if phase<0.40 { return sin(phase/0.40*1.5707963) }
   cos((phase-0.40)/0.60*1.5707963)
}

fn _inspect_pose(list grip,f64 k0,list base,list forward,int held,f64 cursor) list {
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

fn _mine_available(dict state,dict b,dict sim) bool {
   bool(sim.get("mine_controls",false)) && bool(state.get("walk",false)) && !bool(state.get("ghost",false)) &&
   !bool(state.get("wheel",{}).get("open",false)) && !bool(state.get("inspect",{}).get("open",false)) &&
   !bool(state.get("fall",{}).get("arena",0)) && !bool(b.get("swimming",false)) && !bool(b.get("recovery",0)) &&
   !bool(b.get("gliding",false)) && !bool(b.get("hook",false)) && !bool(b.get("on_ladder",false)) &&
   !bool(b.get("on_rope",false)) && !bool(b.get("on_zip",false)) && float(b.get("wall",0.0))==0.0 &&
   float(b.get("mantle",0.0))<=0.0 && float(b.get("roll",0.0))<=0.0 && float(b.get("flip",0.0))<=0.0 &&
   float(b.get("scramble",0.0))<=0.0 && !state.get("drill",{}).contains("grab")
}

fn mine_input(dict state,dict b,dict sim,bool entered=false) int {
   "Consume contextual construction edges; both tools wait for release after an input handoff."
   def d=state.get("drill",{})
   def bool active=bool(d.get("mine_active",false))
   def bool left=bool(sim.get("mine_primary",false))
   def bool right=bool(sim.get("mine_secondary",false))
   def bool reset=bool(sim.get("mine_reset",false))
   def bool cycle=bool(sim.get("mine_cycle",false))
   def bool cycle_held=sim.contains("mine_cycle_held") ? bool(sim["mine_cycle_held"]) : cycle
   def bool old_left=bool(d.get("mine_left",false))
   def bool old_right=bool(d.get("mine_right",false))
   def bool old_reset=bool(d.get("mine_reset",false))
   def bool old_cycle=bool(d.get("mine_cycle",false))
   d["mine_left"]=left d["mine_right"]=right
   d["mine_reset"]=reset d["mine_cycle"]=cycle
   def bool blocked=entered || bool(state.get("mine_input_blocked",false)) ||
   (sim.contains("mine_controls") && !bool(sim["mine_controls"])) || (active && !_mine_available(state,b,sim))
   state["mine_input_blocked"]=false
   def bool waiting=blocked || bool(d.get("mine_release",false))
   ;; This runs before controller.advance as well as weapon logic: a held
   ;; trigger may neither edit a new target nor fire/grapple when it is lost.
   if active || waiting {
      state["trigger"]=false d["buffer"]=0.0 d["queued_shot"]=false
      sim["fire"]=false sim["secondary"]=false sim["grapple"]=false sim["reel"]=false sim["aim"]=false
   }
   if blocked {
      def bool released=!left && !right && !reset && !cycle && !cycle_held
      def bool returned=bool(sim.get("mine_controls",true)) && bool(state.get("walk",false)) &&
      !bool(state.get("wheel",{}).get("open",false)) && !bool(state.get("inspect",{}).get("open",false))
      d["mine_release"]=!(released && returned) d["mine_ready"]=false
      return 0
   }
   if waiting {
      def bool released=!left && !right && !reset && !cycle && !cycle_held
      d["mine_release"]=!released d["mine_ready"]=active && released
      return 0
   }
   d["mine_ready"]=active
   if !active { return 0 }
   ;; A frame has one edit owner. Simultaneous mouse buttons do nothing.
   if reset && !old_reset && bool(sim.get("mine_reset_allowed",true)) { return 4 }
   if cycle && !old_cycle && bool(sim.get("mine_cycle_allowed",true)) { return 8 }
   if left && !right && !old_left { return 1 }
   if right && !left && !old_right { return 2 }
   0
}

fn mine_context(dict state,dict b,dict sim,list eye,list forward,bool refresh=false) int {
   "Acquire a visible miniature without changing equipment. Refresh after movement rechecks the target."
   if !state.contains("drill") { return 0 }
   def dict d=state["drill"]
   def bool before=bool(d.get("mine_active",false))
   def bool available=_mine_available(state,b,sim)
   def dict aim=blocks.aim(state,b,available ? eye : [],available ? forward : [],6.0)
   def bool active=available && bool(aim.get("can_reset",false))
   d["mine_active"]=active d["mine_aim"]=aim
   if !active { b["mine_grip"]=[] }
   ;; Runtime samples once before movement. Only a changed context consumes
   ;; that edge again, preventing a move across its boundary from editing.
   def bool sampled=refresh && bool(sim.get("mine_sampled",false))
   def int action=sampled && before==active ? int(sim.get("mine_action",0)) : mine_input(state,b,sim,before!=active)
   sim["mine_sampled"]=true sim["mine_action"]=action
   action
}

fn _mine_material(dict d,bool cycle=false) int {
   def list palette=blocks.materials()
   if palette.len==0 {
      d["mine_name"]="No material" d["mine_color"]=[0.58,0.76,0.82,1.0]
      return 0
   }
   mut int index=int(d.get("mine_material",0))
   if index<0 || index>=palette.len { index=0 }
   if cycle { index=(index+1)%palette.len }
   d["mine_material"]=index
   def dict material=palette[index]
   d["mine_name"]=to_str(material.get("name","Block"))
   d["mine_color"]=material.get("color",[0.58,0.76,0.82,1.0])
   int(material.get("id",0))
}

fn _mine_update(dict state,dict b,list eye,list right,list forward,f64 dt,int action) {
   def d=state["drill"]
   def int material=_mine_material(d,action==8)
   ;; Construction uses its own sample block, never a receiver or a reload rig.
   b["armed"]=false b["tool"]= -1 b["grip"]=[] b["mine_grip"]=[]
   b["tracked"]=false b["contacts"]=[] b["fingers"]=[]
   b["jab"]=0.0 b["guard"]=0.0
   b["katana_phase"]=0.0
   b["service"]=0.0 b["lower"]=0.0 b["charge"]=0.0
   d["buffer"]=0.0 d["queued_shot"]=false d["flash"]=0.0 d["hot"]=0.0
   if d.get("job",{}).len>0 {
      def int held=int(d.get("held",-1))
      if held>=0 && held<d["tools"].len { service.cancel(d["tools"][held],d["job"]) }
      _idle(d)
   }
   d["reload"]=0.0 d["bash"]=0.0 d["melee"]=0.0
   d["katana"]=0.0 d["katana_stop"]=0.0 d["fire_held"]=false d["cues"]=[]
   d["charging"]=false d["melee_charge"]=0.0 d["carry"]=0 d["wind"]=0.0
   d["aim_item"]=0 d["punt_held"]=false d["punt_charge"]=0.0 d["punt_flash"]=0.0
   d["mine_pulse"]=high(0.0,float(d.get("mine_pulse",0.0))-dt*5.0)
   if !bool(d.get("mine_ready",false)) { return }
   def dict aim=d["mine_aim"]
   if action==8 {
      d["notice"]="Material: "+to_str(d["mine_name"]) d["notice_time"]=1.3
   } elif action==4 {
      def bool reset=bool(aim.get("can_reset",false)) && blocks.reset(state)
      d["notice"]=reset ? "Reset "+to_str(aim.get("name","miniature")) :
      bool(aim.get("can_reset",false)) ? to_str(aim.get("hint","Reset blocked")) : "Aim at a miniature to reset it"
      d["notice_time"]=1.6
      if reset { d["mine_aim"]=blocks.aim(state,b,eye,forward,6.0) }
   } elif action==1 || action==2 {
      def bool place=action==2
      def bool changed=material>0 && blocks.edit(state,place,material)
      if changed {
         d["mine_pulse"]=1.0 d["mine_aim"]=blocks.aim(state,b,eye,forward,6.0)
         d["mine_edits"]=int(d.get("mine_edits",0))+1 d["mine_placed"]=place
      }
      else {
         d["notice"]=to_str(aim.get("hint",place ? "Placement blocked" : "Nothing to break"))
         d["notice_time"]=1.1
      }
   }
   def bool shoulder=int(state.get("view_shoulder",state.get("shoulder",0)))!=0 && !state.get("inside",false)
   def up=vec.vunit(vec.vcross(right,forward))
   def origin=_weapon_origin(b,eye,right,forward,shoulder)
   def f64 pulse=float(d.get("mine_pulse",0.0))
   def p=_at(_at(_at(origin,right,shoulder ? 0.19 : 0.26),forward,0.48+0.025*sin(pulse*3.14159265359)),up,shoulder ? -0.19 : -0.27)
   def r=vec.vadd(vec.vscale(right,0.94),vec.vscale(forward,0.342))
   def f=vec.vsub(vec.vscale(forward,0.94),vec.vscale(right,0.342))
   b["mine_grip"]=[p,r,up,f]
}

;; Seconds the old weapon takes to go down before the next one comes up, and
;; seconds the next one takes to rise.
def f64 STOW_TIME=0.10
def f64 DRAW_TIME=0.28
;; The weapon in hand while another is asked for: the old one goes down
;; first. Dropped, thrown and lifted weapons change hands at once.
;; Up a wall or over a ledge a weapon goes to the hip or the back, so both
;; hands can climb. A vault is over too soon: it keeps the weapon in hand.
fn _climbing(dict b) bool {
   def f64 m=float(b["mantle"])
   (m>0.0 && m<0.82 && !b.get("vault",false) && !b.get("ladder_exit",false)) ||
   (float(b.get("scramble",0.0))>0.08 && !b["ground"] && m<=0.0 && !b.get("on_ladder",false) && !b.get("on_rope",false) && !b.get("hook",false))
}
def f64 SLING_TIME=0.28
def f64 UNSLING_TIME=0.30

;; Room a body needs in front of its centre to hold a weapon against a wall.
;; The capsule stops at 18 cm, which leaves 6 cm in front of the ribs.
def f64 STAND_OFF=0.37

;; Seen from outside, the body stands back from a wall it holds a weapon
;; against. Only the posed body moves, and never into a wall behind it.
fn _stand_off(dict b,ptr q,ptr tree,list forward,bool on,f64 dt) {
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

fn _stow_old(dict d,dict b,int before,int want,bool stowed,f64 dt) int {
   if want==before || before<0 || stowed || d.contains("lift") || d.contains("grab") || d.contains("pickup_pending") || !d["tools"][before]["owned"] {
      if d.contains("stow_to") { _=dict_remove(d,"stow_to") }
      ;; The next change may come while this one is still rising.
      b["hand_watch"]=float(d.get("draw",0.0))>0.8
      return want
   }
   ;; One that is still on its way up needs no putting away.
   if float(d.get("draw",0.0))<(d.contains("stow_to") ? 1.0 : 0.85) { d["stow_to"]=want b["hand_watch"]=true return before }
   if d.contains("stow_to") { _=dict_remove(d,"stow_to") }
   b["hand_watch"]=true
   want
}

fn update(dict state,dict b,list eye,ptr q,ptr tree,dict sim,f64 elapsed) {
   if !state.contains("drill") { state["drill"]=setup() }
   def d=state["drill"]
   ;; A live scene from the old equipment layout may still carry its tail
   ;; tool. Saves contain no inventory, so no persistent migration is needed.
   if d["tools"].len>7 && d["tools"][7].get("kind","")=="mine" {
      d["tools"]=d["tools"][0:7]
      if int(d.get("held",-1))>=7 { d["held"]= -1 }
      if int(d.get("last_weapon",-1))>=7 { d["last_weapon"]= -1 }
   }
   if !d.contains("time_scale") { d["time_scale"]=float(cmn.env_int_clamped("NY_TIME_SCALE_PCT",100,1,400))/100.0 }
   def f64 dt=low(0.1,high(elapsed,0.0))*float(d["time_scale"])
   if !d.contains("loose") {
      d["loose"]=loose.create(tree)
      ;; Crates thrown into the lab pool float (or sink, if heavy).
      if island.halls() {
         d["loose"]["water"]=plan.pool_bounds()
      }
      _trace_pickup=cmn.env_truthy("NY_PICKUP_TRACE")
   }
   if state.get("lab",false) && !d.get("stocked",false) { lab.stock(d["loose"]) d["stocked"]=true }
   background(d,b,dt,false)
   ;; The save: read once, then written a second after it changes. Play
   ;; always starts at the scene's entry; the saved checkpoint is kept for
   ;; the pause menu's Return to checkpoint and for respawns.
   if !d.get("save_loaded",false) {
      d["save_loaded"]=true
      _=savegame.load(d)
   }
   ;; The pause menu's Return to checkpoint and Reset progress.
   if state.get("pause_recall",false) {
      state["pause_recall"]=false
      if int(d.get("checkpoint",-1))<0 { d["checkpoint"]=0 }
      _=pickups.recall(d,b,sim)
   }
   if state.get("pause_reset",false) {
      state["pause_reset"]=false
      d["credits"]=0 d["xp"]=0 d["vault_key"]=false d["checkpoint"]= -1 d["downs"]=0 d["fit"]={} d["owned_parts"]={}
      d["post_msg"]="Progress reset" d["post_msg_time"]=1.6
   }
   pickups.update(d,b,dt)
   ;; Stop the transaction clock while a fall, traversal or construction
   ;; hides the hand lift. Resume where the animation left off.
   if !b.get("recovery",0) && float(b["mantle"])<=0.0 && float(b["roll"])<=0.0 &&
      float(b.get("flip",0.0))<=0.0 && !d.get("mine_active",false) {
      _pickup_lift_tick(d,dt)
   }
   vault.update(d,dt)
   savegame.tick(d,dt)
   ;; NY_POWER=1 starts with Power running for good (captures). Default off.
   if !d.contains("power") && cmn.env_truthy("NY_POWER") { d["power"]=1.0e9 }
   ;; NY_CREDITS=N starts with N credits (captures). Default off.
   if !d.contains("credits") && cmn.env_int_clamped("NY_CREDITS",0,0,100000)>0 { d["credits"]=cmn.env_int_clamped("NY_CREDITS",0,0,100000) }
   d["power"]=high(0.0,float(d.get("power",0.0))-dt)
   d["armour"]=high(0.0,float(d.get("armour",0.0))-dt)
   turrets.update(state,d,b,dt,q,tree)
   capture.update(d,b,dt)
   def bool back=sim.get("key_j",false)
   if back && !d.get("back_held",false) { if pickups.recall(d,b,sim) { d["sentry_grace"]=3.0 if cmn.env_truthy("NY_SENTRY_TRACE") { print("[sentry] recall grace t",d.get("lab_time",0.0)) } } }
   d["back_held"]=back
   _resupply(state,d,b,sim.get("key_u",false),dt)
   if d.contains("pickup_apply") {
      def v=vitals.of(state)
      if int(d["pickup_apply"])==0 { v["health"]=low(1.0,float(v["health"])+0.5) v["hurt"]=0.0 }
      elif int(d["pickup_apply"])==1 { v["shield"]=1.0 }
      d.remove("pickup_apply")
   }
   ;; NY_DOWN_AT=<seconds>: knock the player out at that play time (tests
   ;; the down and checkpoint return).
   if !d.contains("down_at") { d["down_at"]=float(cmn.env_int_clamped("NY_DOWN_AT",0,0,3600)) }
   if float(d["down_at"])>0.0 && float(d.get("lab_time",0.0))>=float(d["down_at"]) {
      d["down_at"]= -1.0
      def v=vitals.of(state)
      v["shield"]=0.0
      if vitals.harm(state,2.0) { b["collapse_pending"]=true }
   }
   if float(d.get("burn",0.0))>0.0 {
      ;; Shield first, and a hot floor never takes the last 5%.
      def v=vitals.of(state)
      def f64 amount=float(d["burn"]),shield=float(v.get("shield",0.0))
      def f64 soak=amount<shield ? amount : shield
      v["shield"]=shield-soak
      v["health"]=high(0.05,float(v["health"])-(amount-soak))
      v["hurt"]=high(float(v["hurt"]),0.45) v["rest"]=0.0
   }
   _hook_items(d,b,q,tree,eye,dt)
   _=_barrels(d,q,tree)
   _barrels_tick(state,d,b,dt)
   glass.tick(d,b,q,tree,dt)
   def set=d["loose"]
   def tools=d["tools"]
   mut int held=int(d["held"]),near= -1
   def f64 x=float(b["x"]),z=float(b["z"]),y=float(b["y"])
   mut f64 best=5.76
   for i in range(tools.len) {
      if i==held || tools[i]["owned"] { continue }
      ;; Look from the chest at the middle of the weapon, lifted off the
      ;; floor it lies on, so the floor itself does not hide it.
      def p=tools[i].contains("middle") && tools[i].contains("turn") ? vec.vadd(tools[i]["pos"],qrotate(tools[i]["turn"],tools[i]["middle"])) : tools[i]["pos"]
      def f64 dx=float(p[0])-x,dz=float(p[2])-z,dy=float(p[1])+0.06-y-0.9
      def f64 dist=dx*dx+dz*dz
      if dist<best && y>float(p[1])-0.9 && y<float(p[1])+0.9 && b["ground"] &&
      (!cast.sphere(q,tree,x,y+0.9,z,dx,dy,dz,0.02) || cast.fraction(q)>0.92) {
         best=dist near=i
      }
   }
   if d.contains("pickup_pending") { near= -1 }
   def f64 a=float(b["yaw"])*0.01745329252,pitch=float(b["pitch"])*0.01745329252
   def forward=[sin(a)*cos(pitch),sin(pitch),-cos(a)*cos(pitch)]
   def right=[cos(a),0.0,sin(a)]
   d["right"]=right d["forward"]=forward d["eye"]=eye
   ;; The frame the hands move in: the eye, or the body from outside.
   b["hold_was"]=b.get("hold_view",[])
   b["hold_view"]=[b.get("eye_pose",b.get("first_person",false)) ? eye : [x,y,z],right,vec.vcross(right,forward),forward]
   def int mine_action=mine_context(state,b,sim,eye,forward,true)
   sim["mine_sampled"]=false
   ;; The Light rail part throws a spot along the view while its gun is
   ;; held; the runtime hands it to the renderer (scene runtime_lights).
   def int lit_held=int(d.get("held",-1))
   if attach.is_gun(lit_held) && to_str(attach.fitted(d,lit_held,"Rail").get("name",""))=="Light" {
      ;; The beam starts 0.9 m out along the view, past the muzzle, so the
      ;; held gun sits behind its cone instead of washing out white.
      d["flashlight"]=[[float(eye[0])+right[0]*0.16+float(forward[0])*0.9,float(eye[1])-0.10+float(forward[1])*0.9,float(eye[2])+right[2]*0.16+float(forward[2])*0.9],forward]
   } elif d.contains("flashlight") { _=dict_remove(d,"flashlight") }
   _grenades(state,d,b,sim,eye,forward,q,tree,dt)
   _rockets(state,d,b,q,tree,dt)
   ;; N (or R3 while aiming on a pad) swaps FMJ and AP rounds.
   def bool swap=sim.get("key_n",false)
   if swap && !d.get("swap_held",false) && attach.is_gun(int(d["held"])) {
      d["ap"]=!d.get("ap",false)
      d["notice"]=d["ap"] ? "AP rounds: through thin walls" : "FMJ rounds"
      d["notice_time"]=1.2
   }
   d["swap_held"]=swap
   ;; Limit angular velocity as a vector. Filtering the wrapped view
   ;; delta here keeps recoil and hand registration in one camera frame.
   def f64 yaw_step=a-float(d.get("view_yaw",a))
   def f64 pitch_step=pitch-float(d.get("view_pitch",pitch))
   d["view_yaw"]=a d["view_pitch"]=pitch
   def f64 yaw_delta=yaw_step>3.14159265 ? yaw_step-6.28318531 : yaw_step< -3.14159265 ? yaw_step+6.28318531 : yaw_step
   def f64 norm=high(high(0.001,dt)*3.1,sqrt(yaw_delta*yaw_delta+pitch_step*pitch_step))
   def f64 response=1.0-exp(-16.0*dt)
   d["lag_yaw"]=float(d.get("lag_yaw",0.0))*(1.0-response)+response*yaw_delta/norm
   d["lag_pitch"]=float(d.get("lag_pitch",0.0))*(1.0-response)+response*pitch_step/norm
   def f64 blend=float(d.get("air_weight",0.0))
   def f64 recovery=0.32-0.16*low(1.0,float(b["stride"]))
   d["air_weight"]=b["ground"] || float(b["mantle"])>0.0 ? high(0.0,blend-dt/recovery) : low(1.0,blend+dt*10.0)
   ;; Jump motion: the receiver follows the landing dip and the climb or fall
   ;; through eased copies (about 40 ms), so a touch-down sinks the weapon
   ;; over a few frames instead of in one.
   def f64 settle=1.0-exp(-28.0*dt)
   d["land_ease"]=float(d.get("land_ease",0.0))+(float(b["land"])-float(d.get("land_ease",0.0)))*settle
   d["vy_ease"]=float(d.get("vy_ease",0.0))+(float(b["vy"])-float(d.get("vy_ease",0.0)))*settle
   ;; Control posts at the physics exhibits take F first.
   controls.update(state,d,b,eye,d["forward"],dt)
   gallery.update(state,d,b,eye,d["forward"],dt)
   ;; Travel only on crossing. Leave Use available to nearby objects.
   portals.update(state,b,eye,forward,elapsed)
   mut str action=state.get("action","")
   state["action"]=""
   if d.get("mine_active",false) && action=="reload" { action="" }
   ;; The weapon is in the lifting hand, but not yet part of inventory:
   ;; don't change slots, throw it, shoot or begin another pickup mid-lift.
   if d.contains("pickup_pending") { action="" }
   ;; F next to a closed loot crate opens it instead of picking up.
   if action=="use" && vault.open_near(d,b) { action="" }
   ;; At a locked keypad door Use asks the runtime for the keypad.
   if action=="use" && doors.keypad_near(d)>=0 { d["keypad_request"]=true action="" }
   def bool stowed=b.get("recovery",0) || float(b["mantle"])>0.0 || _climbing(b) || float(b["roll"])>0.0 || float(b.get("flip",0.0))>0.0
   ;; Climbing, the sling moves the weapon: ease the draw underneath it.
   d["draw"]=_climbing(b) && !b.get("recovery",0) ? low(1.0,float(d.get("draw",0.0))+dt/SLING_TIME) : stowed ? 1.0 : d.contains("stow_to") ? low(1.0,float(d.get("draw",0.0))+dt/STOW_TIME) : high(0.0,float(d.get("draw",0.0))-dt/DRAW_TIME)
   if stowed { d["pickup"]=false }
   b["holster"]=high(0.0,float(b.get("holster",0.0))-dt)
   def int before=held
   if d.contains("stow_to") { held=int(d["stow_to"]) }
   if action=="cycle" {
      def int delta=int(state.get("cycle_steps",0))
      state["cycle_steps"]=0
      def int step=delta<0 ? -1 : 1
      mut int count=0
      for item in tools { if item["owned"] { count+=1 } }
      if count>0 && delta!=0 {
         def int clicks=delta*step
         mut int left=1+(clicks-1)%count
         mut int at=held<0 && step<0 ? 0 : held
         while left>0 {
            at=(at+step+tools.len)%tools.len
            if tools[at]["owned"] { left-=1 }
         }
         held=at
      }
   } elif action=="toggle_hands" && !d.contains("grab") {
      if held>=0 { held= -1 }
      else {
         ;; Ownership can change while holstered. Never recall a loose body.
         def int last=int(d.get("last_weapon",-1))
         if last>=0 && last<tools.len && tools[last]["owned"] { held=last }
         else {
            for i in range(tools.len) {
               if tools[i]["owned"] { held=i break }
            }
         }
      }
   } elif action=="fit" {
      ;; The inspect view fits an attachment on the held gun.
      ;; Credits unlock an attachment the first time (attachments.buy).
      ;; The panel already shows what is fitted; only a refusal or a
      ;; purchase needs words.
      def str said=attach.buy(d,held,to_str(state.get("fit_mount","")),to_str(state.get("fit_name","")))
      d["fits"]=int(d.get("fits",0))+1 d["fit_ok"]=said==to_str(state.get("fit_name","")) || str_contains(said," removed") || str_contains(said,"Unlocked")
      if said!=to_str(state.get("fit_name","")) && !str_contains(said," removed") { d["notice"]=said d["notice_time"]=1.6 }
   } elif action=="select" {
      def int slot=int(state.get("slot",-1))
      if slot== -1 || (slot>=0 && slot<tools.len && tools[slot]["owned"]) { held=slot }
   } elif (action=="equip" || (action=="use" && float(d.get("wind",0.0))<0.3)) && near>=0 && !d.contains("grab") {
      ;; Crouch and reach first; the weapon stays where it lies until the
      ;; fingers close on it.
      d["grab"]={"i":near,"t":0.0}
      held= -1
   }
   if d.contains("grab") {
      def g=d["grab"]
      def int i=int(g["i"])
      def item=tools[i]
      def at=_lying(item)
      def f64 dx=float(at[0][0])-x,dz=float(at[0][2])-z
      def f64 gap=sqrt(dx*dx+dz*dz)
      ;; Walk up first: stop a forearm short, with the weapon by the right
      ;; hand, and only then bend down for it. Give up after 1.6 s of walking.
      g["walk"]=float(g.get("walk",0.0))+(gap>0.62 ? dt : 0.0)
      if stowed || item["owned"] || dx*dx+dz*dz>9.0 || float(g["walk"])>1.6 {
         d.remove("grab") b["stoop"]=false b["pickup"]=0.0 b["approach"]=[]
      } elif gap>0.62 && float(g["t"])<=0.0 {
         def f64 a=float(b["yaw"])*0.01745329252
         ;; Aim for a point left of the weapon, so it ends up by the right hand.
         def f64 tx=dx-cos(a)*0.18,tz=dz-sin(a)*0.18
         def f64 tl=max(0.001,sqrt(tx*tx+tz*tz))
         b["approach"]=[tx/tl,tz/tl,min(0.55,0.25+0.3*(gap-0.62))]
         b["pickup"]=0.0
      } else {
         b["approach"]=[]
         def f64 t=float(g["t"])+dt
         g["t"]=t
         if _trace_pickup { print("[pickup] grab",t,"crouch",float(b["crouch"]),"y",float(b["y"])) }
         b["stoop"]=true
         ;; Aim the palm at the middle of the weapon, a hand's width above it.
         def middle=item.contains("middle") ? qrotate(item["turn"],item["middle"]) : [0.0,0.0,0.0]
         b["pickup_point"]=vec.vadd(vec.vadd(at[0],middle),[0.0,0.045,0.0])
         ;; The hand closes. Rushing it or reaching too far can miss: the
         ;; fingers knock the weapon on instead of closing on it.
         mut bool missed=false
         if t>=GRAB {
            def f64 speed=sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"]))
            def f64 risk=low(1.0,high(0.0,(speed-2.0)/2.6))+low(1.0,high(0.0,(gap-0.70)/0.45))+(b["ground"] ? 0.0 : 0.5)
            d["luck"]=(int(d.get("luck",12345))*1103515245+12345)&0x7fffffff
            missed=risk>0.0 && float((int(d["luck"])>>8)&0xffff)/65535.0<risk
            if _trace_pickup { print("[pickup] close speed",speed,"gap",gap,"risk",risk,"missed",missed) }
         }
         if missed {
            if int(item.get("body",0))!=0 {
               def f64 push=1.2+0.5*sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"]))
               def f64 sl=high(0.001,sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"])))
               def f64 kx=sl>0.3 ? float(b["vx"])/sl : dx/high(0.001,gap),kz=sl>0.3 ? float(b["vz"])/sl : dz/high(0.001,gap)
               loose.strike(set,int(item["body"]),vec.vadd(at[0],middle),[kx*push,0.9,kz*push])
            }
            d.remove("grab") b["stoop"]=false
            d["missed"]=1.2
         } elif t>=GRAB {
            ;; Move the physical body into the animated hand, but transfer
            ;; ownership only when the following lift finishes.
            if int(item.get("body",0))!=0 { loose.take(set,int(item["body"])) item["body"]=0 }
            d["pickup_pending"]=i
            d["lift"]=at d["lift_t"]=0.0 d.remove("lift_off")
            d.remove("grab") b["stoop"]=false
            held=i near= -1
         }
      }
   } elif (action=="drop" || action=="use") && held>=0 {
      _throw(d,b,tools[held],held)
      near=held held= -1
   }
   held=_stow_old(d,b,before,held,stowed,dt)
   ;; Holding the key winds up for a throw.
   d["wind"]=held>=0 && !d.contains("pickup_pending") && state.get("winding",false) ? low(1.0,float(d.get("wind",0.0))+dt/0.75) : high(0.0,float(d.get("wind",0.0))-dt*6.0)
   ;; The magazine lives on the item. Everything describing a gesture
   ;; belongs to the current draw and must never leak across a swap.
   if before!=held {
      b["trigger_pressure"]= -1.0
      b["trigger_poses"]=[]
      if held>=0 { d["last_weapon"]=held }
      if before>=0 && d.get("job",{}).len>0 { service.cancel(tools[before],d["job"]) }
      _idle(d)
      b["holster"]=held<0 ? 0.45 : 0.0
      b["wall_rotation"]=0 b["service"]=0.0 b["tracked"]=false b["contacts"]=[]
      b["hand_swap"]=held>=0 && !d.contains("lift") b["hand_off"]=[]
      b["trigger_plane"]=[] b["support_plane"]=[]
      d["kat_seen"]= -1.0 d["katana"]=0.0 d["katana_stop"]=0.0
      ;; A weapon lifted from the floor is already in the hands: no draw.
      d["pickup"]=d.contains("lift")
      d["draw"]=held>=0 && !d.contains("lift") ? 1.0 : 0.0
      d["travel"]=0.0 d["recoil_phase"]=1.0
      d["wait"]=held>=0 ? 0.24 : 0.0
      d["reload"]=0.0 d["flash"]=0.0 d["ready"]=0.0 d["hot"]=0.0
   }
   d["missed"]=high(0.0,float(d.get("missed",0.0))-dt)
   d["near"]=near d["held"]=held
   b["armed"]=held>=0
   def f64 slung=before!=held || held<0 || b.get("recovery",0) ? 0.0 : float(d.get("sling",0.0))
   d["sling"]=held<0 || b.get("recovery",0) ? 0.0 : _climbing(b) ? low(1.0,slung+dt/SLING_TIME) : high(0.0,slung-dt/UNSLING_TIME)
   b["sling"]=d["sling"]
   _stand_off(b,q,tree,forward,held>=0 && !stowed && b["ground"] && float(b["prone"])<0.02 && !b.get("swimming",false) && !b.get("first_person",false),dt)
   ;; Reach over the first 80 % of the grab, then hold while it closes.
   b["pickup"]=d.contains("grab") ? low(1.0,float(d["grab"]["t"])/(0.8*GRAB)) : 0.0
   if !d.contains("grab") && b.get("approach",[]).len>0 { b["approach"]=[] }
   b["tool"]=model_index(held)
   b["slot"]=held
   d["cycle"]=0.0
   ;; One press survives a short cooldown or the end of a draw.
   d["buffer"]=before!=held || b.get("recovery",0) ? 0.0 : state.get("trigger",false) ? 0.14 : high(0.0,float(d.get("buffer",0.0))-dt)
   if d.contains("pickup_pending") { d["buffer"]=0.0 }
   def bool tap=float(d["buffer"])>0.0
   state["trigger"]=false
   def bool secondary=sim.get("secondary",false)
   def bool alt=secondary && !d.get("alt",false)
   d["alt"]=secondary
   ;; A utility muzzle (gravity, gates, grapple) takes the trigger.
   def int drive=attach.mode(d)
   d["mode"]=drive
   if d.get("mine_active",false) {
      _mine_update(state,b,eye,right,forward,dt,mine_action)
      return
   }
   if drive!=attach.GRAVITY || stowed { d["carry"]=0 }
   d["punt_flash"]=high(0.0,float(d.get("punt_flash",0.0))-dt)
   d["aim_item"]=drive==attach.GRAVITY && !stowed ? lab.aim(d,q,tree,eye,forward) : 0
   if drive==attach.LAUNCHER && !stowed && float(d["draw"])<0.30 && tap {
      _launch(d,b,eye,forward)
   }
   if drive>=attach.GRAVITY && drive!=attach.LAUNCHER && !d.contains("pickup_pending") && !stowed && float(d["draw"])<0.30 {
      lab.operate(d,b,sim,q,tree,eye,forward,tap,alt,dt)
      if tap || alt { d["buffer"]=0.0 d["hot"]=1.0 }
      if d.contains("punt") {
         def dir=d["punt"]
         d.remove("punt")
         ;; The punt fans out a little and topples the first target in its
         ;; reach: 9 m for a tap, up to 16 m and four times the force charged.
         mut int hit= -1
         mut f64 best=float(d.get("punt_reach",9.0))
         for k in [[0.0,0.0],[0.06,0.0],[-0.06,0.0],[0.0,0.06],[0.0,-0.06],[0.12,0.0],[-0.12,0.0]] {
            def ray=vec.vunit(_at(_at(dir,d["right"],float(k[0])),vec.vcross(d["right"],dir),float(k[1])))
            for i in range(d["targets"].len) {
               def f64 t=board_hit(d["targets"][i],eye,ray,best)
               if t<best { best=t hit=i }
            }
         }
         if hit>=0 {
            d["blame"]="Gravity"
            _fall(d,hit,dir,_at(eye,dir,best),64.0*float(d.get("punt_power",1.0)))
            d.remove("blame")
            d["punt_end"]=_at(eye,dir,best)
         }
         b["kick"]=float(b.get("kick",0.0))+0.15
      }
   }
   d["fire_held"]=sim.get("fire",false)
   if (held!=KATANA_SLOT && held>=0) || stowed { d["charging"]=false d["melee_charge"]=0.0 b["charge"]=0.0 }
   if held<0 && !stowed && !d.contains("grab") && !b.get("swimming",false) && !b.get("hook",false) {
      _melee(d,b,q,tree,forward,tap,dt)
   } else { b["jab"]=0.0 d["melee"]=0.0 b["guard"]=0.0 }
   if held<0 { b["lower"]=0.0 b["grip"]=[] d["hot"]=0.0 d["bash"]=0.0 return }
   ;; Hold the ready position briefly after each shot.
   d["ready"]=high(0.0,float(d.get("ready",0.0))-dt)
   ;; It comes up on a curve with no first jerk: a plain exponential threw a
   ;; hip-carried rifle 17 cm in the first frame.
   def f64 hot=float(d["ready"])>0.0 ? 1.0 : 0.0
   def raise_=carry.ease([float(d.get("hot",0.0))-hot,0.0,0.0],[float(d.get("hot_v",0.0)),0.0,0.0],hot>0.0 ? 36.0 : 11.0,dt)
   d["hot"]=low(1.0,high(0.0,hot+float(raise_[0][0]))) d["hot_v"]=raise_[1][0]
   def weapon=tools[held]
   d["flash"]=high(0.0,float(d["flash"])-dt)
   d["wait"]=high(0.0,float(d["wait"])-dt)
   _bash(d,b,q,tree,forward,held!=KATANA_SLOT && sim.get("key_x",false) && !d.contains("pickup_pending") && !stowed && float(d["reload"])<=0.0 && float(b["mantle"])==0.0 && !b.get("on_ladder",false),dt)
   def solved=weapon.get("hold",{})
   if solved.contains("anatomy") { weapon["anatomy"]=solved["anatomy"] }
   ;; A swap, a fall or a climb clears the timer and drops the job.
   if d.get("job",{}).len>0 && float(d["reload"])<=0.0 { service.cancel(weapon,d["job"]) _idle(d) }
   if d.get("job",{}).len==0 && !d.contains("pickup_pending") && (action=="reload" || int(weapon["rounds"])==0) && weapon["rounds"]!=weapon["capacity"] && !stowed && float(d["draw"])<0.25 {
      d["job"]=service.begin(weapon,model_index(held))
      d["reload"]=1.0
   }
   ;; Contacts of the resting hold, or the old hand-tuned ones for a tool
   ;; whose mesh offered no solution.
   if !weapon.contains("seated") {
      def hands=weapon.get("profile",{}).get("hands",[])
      if solved.contains("contacts") { weapon["seated"]=solved["contacts"] }
      elif hands.len>1 { weapon["seated"]=_seat(hands[0],model_index(held),1.0) }
   }
   def rest=weapon.get("seated",[])
   b["tracked"]=rest.len>=18
   b["contacts"]=rest
   b["fingers"]=solved.contains("left") ? [solved["left"],solved["right"],1.0,1.0] : []
   b["support_fit"]=1.0
   d["work"]=0.0 d["cues"]=[]
   if d.get("job",{}).len>0 && rest.len>=18 {
      def job=d["job"]
      mut list keep=[]
      for k in [0,1,2,3,4,5,12,13,14] { keep=keep.append(float(rest[k])) }
      def step=service.advance(job,weapon,keep,_pouch(b,d),dt)
      def h=step["hand"]
      mut list contacts=[]
      for k in range(rest.len) { contacts=contacts.append(k<6 ? float(h[k]) : (k>=12 && k<15 ? float(h[k-6]) : float(rest[k]))) }
      b["contacts"]=contacts
      if b["fingers"].len==4 { b["fingers"]=[step["use"]=="mag" ? solved["fingers_mag"] : solved["left"],solved["right"],step["grip"],1.0] }
      b["support_fit"]=1.0-float(step["reach"])
      d["cycle"]=step["cycle"] d["work"]=step["work"] d["cues"]=job["cues"] d["handle"]=step["draw"]
      for cue in job["cues"] {
         if cue=="spill" { _spill(d,b,weapon,job) }
         elif cue=="in" { d["jolt_v"]=float(d.get("jolt_v",0.0))+2.4 }
         elif cue=="bolt" { d["jolt_v"]=float(d.get("jolt_v",0.0))-1.3 }
      }
      if step["done"] { _idle(d) }
   } elif d.get("job",{}).len>0 { _idle(d) weapon["rounds"]=weapon["capacity"] }
   ;; The receiver sits on a spring: a seated magazine and a closing bolt
   ;; both knock it.
   mut f64 jolt=float(d.get("jolt",0.0)),jv=float(d.get("jolt_v",0.0))
   mut f64 left=low(dt,0.05)
   while left>0.0 {
      def f64 h=low(left,0.004)
      jv+=(-720.0*jolt-24.0*jv)*h
      jolt+=jv*h
      left-=h
   }
   d["jolt"]=jolt d["jolt_v"]=jv
   def f64 reload=float(d["work"])
   b["service"]=reload
   def f64 traverse=high(float(b["roll"]),float(b["mantle"]))
   b["lower"]=high(reload,sin(3.14159265359*traverse))
   ;; `shoulder` picks the weapon model, not the camera: with one pose for
   ;; both views (eye_pose) the shoulder camera hangs the weapon from the
   ;; character's own eye, exactly as first person does.
   def bool eye_pose=b.get("eye_pose",false) && b.get("head_eye",[]).len==3
   def bool shoulder=int(state.get("view_shoulder",state.get("shoulder",0)))!=0 && !state.get("inside",false) && !eye_pose
   def f64 fly=low(1.0,high(0.0,float(b.get("fly_w",0.0))))
   ;; Fade the eye mount into the same chest mount used from outside.
   ;; Keeping the blend through wing folding avoids an origin discontinuity.
   def f64 stand=1.42-1.2*float(b["prone"])-0.62*float(b["crouch"])
   mut list origin=_weapon_origin(b,eye,right,forward,shoulder)
   if !shoulder && fly>0.0 { origin=_at(origin,vec.vsub(_weapon_origin(b,eye,right,forward,true),origin),fly) }
   d["origin"]=origin
   if held==KATANA_SLOT {
      if !stowed && !b.get("swimming",false) { _katana(d,b,q,tree,forward,tap,dt,tools) }
      elif float(d["sling"])>0.0 && d.contains("sling_from") {
         ;; No swing to solve while climbing: carry on from the last hold.
         def was=d["sling_from"]
         b["grip"]=[vec.vadd(was[0],[float(b["x"]),float(b["y"]),float(b["z"])]),was[1],was[2],was[3]]
      } else { b["grip"]=[] }
      if b["grip"].len==4 { b["grip"]=_rise(d,b["grip"],dt) }
      if b["grip"].len==4 && b.contains("spine_at") { b["grip"]=_outside_body(b["grip"],_spine_now(b),held,b.get("contacts",[])) }
      ;; Down and up again on a change of weapon, like the guns.
      if b["grip"].len==4 && float(d["draw"])>0.0 { b["grip"][0]=_at(b["grip"][0],b["hold_view"][2],-0.16*service.smooth(float(d["draw"]))) }
      if !stowed && b["grip"].len==4 { d["sling_from"]=[vec.vsub(b["grip"][0],[float(b["x"]),float(b["y"]),float(b["z"])]),b["grip"][1],b["grip"][2],b["grip"][3]] }
      return
   }
   mut bool shot=false
   if attach.is_gun(held) && drive==held && !d.contains("pickup_pending") && !stowed && int(weapon["rounds"])>0 && float(d["draw"])<0.30 && float(d.get("bash",0.0))<=0.0 && (tap || ((held==1 || held==attach.SMG) && sim.get("fire",false))) && float(d["wait"])<=0.0 && float(d["reload"])<=0.0 && float(b["mantle"])==0.0 && float(b["roll"])==0.0 {
      shot=true
      ;; A third of the way up on the shot itself, the rest within 60 ms.
      d["hot"]=high(float(d.get("hot",0.0)),0.3) d["hot_v"]=high(float(d.get("hot_v",0.0)),22.0)
      d["flash"]=0.085 d["wait"]=weapon["delay"] d["ready"]=0.55
      weapon["rounds"]=int(weapon["rounds"])-1
      def f64 tame=attach.stat(d,held,"recoil")
      controller.kick(b,(held==3 ? 0.58 : held==attach.SMG ? 0.11 : held==1 ? 0.12 : (held==2 ? 0.52 : 0.30))*(1.0-0.5*float(b["aim"]))*tame)
      d["queued_shot"]=true
      ;; Push the view up and a little to one side. Aiming braces it.
      def f64 brace=1.0-0.42*float(b["aim"])-0.18*float(b["crouch"])
      def f64 climb=(held==3 ? 3.1 : held==attach.SMG ? 0.56 : held==1 ? 0.62 : (held==2 ? 2.7 : 1.25))*tame
      d["shake"]=(int(d.get("shake",17))*1103515245+12345)&0x7fffffff
      def f64 wander=float((int(d["shake"])>>10)&0xfff)/2047.5-1.0
      d["punch_vp"]=float(d.get("punch_vp",0.0))+climb*brace*59.8
      d["punch_vy"]=float(d.get("punch_vy",0.0))+climb*brace*(0.10+0.42*wander)*59.8
      d["buffer"]=0.0
   }
   _=_recoil(d,held,dt,shot)
   ;; One sweep from the chest decides how far the weapon folds away. A dead
   ;; band and a slow release keep it still while the player shuffles.
   def int rig=held
   def f64 need=nose(rig,true)+attach.length(d,held)+0.46
   mut f64 crowd=0.0
   ;; Prone, the chest is 22 cm up: a sweep 33 cm under it would run through
   ;; the floor and fold the rifle muzzle-up. Keep it above the ground.
   def f64 sweep_y=high(stand-0.33,0.16)
   if float(b["mantle"])<=0.0 && float(b["roll"])<=0.0 &&
   cast.sphere(q,tree,x,y+sweep_y,z,need*float(forward[0]),need*float(forward[1]),need*float(forward[2]),0.07) {
      crowd=low(1.0,high(0.0,(1.0-cast.fraction(q))*need/0.34))
   }
   def f64 want=float(d.get("crowd",0.0))
   if abs(crowd-want)>0.05 || crowd==0.0 || crowd==1.0 { d["crowd"]=crowd }
   def f64 fold=float(d.get("tuck",0.0)),gap=float(d["crowd"])-fold
   d["tuck"]=fold+gap*(1.0-exp(-(gap>0.0 ? 15.0 : 6.5)*dt))
   if float(d["tuck"])<0.002 { d["tuck"]=0.0 }
   b["folded"]=d["tuck"]
   mut list axes=_receiver(d,b,rig,weapon.get("imported",false),shoulder)
   if fly>0.0 {
      def flown=_flight_receiver(d,b,rig,weapon.get("imported",false))
      if flown.len==4 { axes=_blend_frame(axes,flown,fly) }
      elif !shoulder { axes=_blend_frame(axes,_receiver(d,b,rig,weapon.get("imported",false),true),fly) }
   }
   b["grip"]=_rise(d,_clearance(b,q,tree,origin,axes,held,dt,float(d["tuck"]),d,weapon),dt)
   ;; Every view: the first-person body is the same body (pose matrix
   ;; fp_relay_floor), so the weapon stays out of it there as well.
   if b.contains("spine_at") && b["grip"].len==4 { b["grip"]=_outside_body(b["grip"],_spine_now(b),held,b.get("contacts",[])) }
   if b["grip"].len==4 { b["grip"]=_along_line(d,b,b["grip"],held,dt) }
   ;; Inspect (T): ease the gun out left of the view centre, muzzle to the
   ;; left and the top tipped toward the eye, so both mounts show.
   mut dict inspecting={}
   if is_dict(state.get("inspect",nil)) { inspecting=state["inspect"] }
   def bool looking=bool(inspecting.get("open",false)) && attach.is_gun(held)
   def f64 cursor=float(inspecting.get("x",0.0))
   def f64 ins_t=float(d.get("inspect_t",0.0))
   d["inspect_t"]=ins_t+((looking ? 1.0 : 0.0)-ins_t)*(1.0-exp(-9.0*dt))
   b["trigger_poses"]=solved.get("trigger",[])
   def bool safe=stowed || looking || float(d["reload"])>0.0 || float(d["draw"])>=0.30 || float(d.get("bash",0.0))>0.0
   b["trigger_pressure"]=finger.pressure(float(b.get("trigger_pressure",-1.0)),dt,
      high(float(b["aim"]),float(d["hot"])),float(d["flash"]),(held==1 || held==attach.SMG) && drive==held && d["fire_held"],safe)
   if float(d["inspect_t"])>0.002 && b["grip"].len==4 { b["grip"]=_inspect_pose(b["grip"],float(d["inspect_t"]),origin,forward,held,cursor) }
   if _trace_pickup { print("[pickup] lift",float(d.get("lift_t",-1.0)),"held",held,"pickup",float(b["pickup"]),"crouch",float(b["crouch"])) }
   if shot && !state.get("defer_shot",false) { resolve_shot(state,b,q,tree) }
}

;; On a taut line the rope pulls the muzzle toward the anchor: the weapon
;; turns about the grip until the barrel lies along the line, as a real
;; launcher would under tension. The turn follows a damped spring, so it
;; swings into line and settles rather than snapping, and it eases off for
;; an anchor far behind the view, where a wrist could not follow.
;; The grapple also takes loose bodies (crates, dropped weapons). A press
;; that finds a body nearer than the world anchor, or finds only a body,
;; hooks the body instead: the line follows it, holding reels it in at
;; 6 m/s to 1.6 m, and a taut line drags it toward the player along the
;; floor (no lift unless the line points up). The player is not pulled.
fn _hook_items(dict d,dict b,ptr q,ptr tree,list eye,f64 dt) {
   if !d.contains("loose") { return }
   def set=d["loose"]
   def bool down=b.get("hook_down",false)
   def bool fresh=down && !d.get("hook_was",false)
   d["hook_was"]=down
   if !down || attach.mode(d)!=attach.GRAPPLE {
      ;; A latched line must not stay on where a released body was.
      if int(b.get("hook_item",0))>0 { b["hook"]=false }
      b["hook_item"]=0
      return
   }
   def f64 yaw=float(b["yaw"])*0.01745329252,pitch=float(b["pitch"])*0.01745329252
   def f=[sin(yaw)*cos(pitch),sin(pitch),-cos(yaw)*cos(pitch)]
   def chest=[float(b["x"]),float(b["y"])+1.1,float(b["z"])]
   if fresh {
      mut f64 reach=practice.hook_range
      if b.get("hook",false) && b.get("anchor",[]).len==3 { def gap=vec.vsub(b["anchor"],eye) reach=sqrt(vec.vdot(gap,gap)) }
      mut int id=lab.nearest(set,q,tree,eye,f,reach)
      if id==0 && !b.get("hook",false) { id=lab.cone(set,q,tree,eye,f,reach,6.0) }
      if id>0 {
         def pose=loose.frame(set,id)
         if pose.len==2 {
            def at=pose[0]
            b["hook_item"]=id
            b["anchor"]=at
            def gap=vec.vsub(at,chest)
            b["rope"]=sqrt(vec.vdot(gap,gap))
            b["hook"]=true b["hook_time"]=0.0 b["hook_aim"]=[]
            if b.get("glide_trace",false) { print("[hook] item",id,"rope",b["rope"]) }
         }
      }
   }
   def int id=int(b.get("hook_item",0))
   if id<=0 || !b.get("hook",false) { b["hook_item"]=0 return }
   def pose=loose.frame(set,id)
   if pose.len!=2 { b["hook_item"]=0 b["hook"]=false return }
   b["anchor"]=pose[0]
   def line=vec.vsub(pose[0],chest)
   def f64 dist=sqrt(vec.vdot(line,line))
   b["rope"]=high(1.6,float(b.get("rope",dist))-6.0*dt)
   if dist>float(b["rope"]) && dist>0.01 {
      mut goal=vec.vadd(chest,vec.vscale(line,float(b["rope"])/dist))
      ;; Drag along the floor: never lift a body the line does not lift.
      if float(goal[1])>float(pose[0][1]) && float(line[1])<0.0 { goal=[goal[0],pose[0][1],goal[2]] }
      loose.guide(set,id,goal,dt)
   }
}

mut f64 _line_turn= -1.0

fn _along_line(dict d,dict b,list grip,int held,f64 dt) list {
   mut f64 pull=float(d.get("line_pull",0.0))
   def f64 want=b.get("hook",false) && b.get("anchor",[]).len==3 ? 1.0 : 0.0
   pull+=(want-pull)*(1.0-exp(-10.0*dt))
   d["line_pull"]=pull
   if pull<0.01 { return grip }
   def origin=grip[0],ahead=grip[3]
   def tip=muzzle(grip,held,d["tools"][held].get("imported",false))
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

fn nose(int i,bool imported) f64 {
   i==attach.SMG ? 0.559 : i>=4 ? 0.200 : i==0 ? 0.145 : imported ? (i==1 ? 0.402 : 0.603) : (i==1 ? 0.245 : 0.19)
}

;; Centre of the bore at the crown, as right, up and ahead of the receiver
;; frame. Measured from the front ring of each mesh.
fn _bore(int i,bool imported) list {
   if i==attach.SMG { return [0.0,0.0065,nose(i,imported)] }
   if i>=4 { return [0.0,0.018,nose(i,imported)] }
   if !imported { return [0.0,0.0,nose(i,false)] }
   [[0.0,0.0206,0.145],[attach.bore_side(1),0.0271,0.402],[0.0,0.0103,0.603]][model_index(i)]
}

fn _on(list axes,list at) list {
   _at(_at(_at(axes[0],axes[1],float(at[0])),axes[2],float(at[1])),axes[3],float(at[2]))
}

;; World position of the muzzle and of the ejection port for a weapon frame.
fn muzzle(list axes,int i,bool imported) list { _on(axes,_bore(i,imported)) }

fn port(list axes,int i) list { _on(axes,i==attach.SMG ? [0.018,0.018,0.095] : ([[0.014,0.024,-0.012],[0.024,0.030,0.010],[0.024,0.018,0.030]][model_index(i)])) }

;; The mesh, PIP and target query share the final post-IK receiver frame.
fn scope_origin(list axes,int slot) list {
   _on(axes,[attach.bore_side(slot),attach.scope_lift(slot),attach.scope_ahead(slot)])
}

fn objective(list axes,int slot) list {
   _at(_at(scope_origin(axes,slot),axes[2],attach.SCOPE_AXIS),axes[3],attach.OBJECTIVE_AHEAD+0.004)
}

fn _sight_ray(dict d,dict b,list axes,int held) list {
   def int kind=attach.optic_kind(d,held)
   if b.get("first_person",false) && float(b.get("aim",0.0))>0.9 {
      if kind>=2 && float(b.get("optic",0.0))>=0.30 && practice.lens_view() {
         return [objective(axes,held),axes[3],axes[1]]
      }
      ;; The collimated reflex dot is the eye ray parallel to the tube.
      if kind==1 { return [d["eye"],axes[3],axes[1]] }
   }
   [d["eye"],d["forward"],d["right"]]
}

fn _converge(list tip,list point,list axis) list {
   def offset=vec.vsub(point,tip)
   vec.vdot(offset,axis)>0.025 ? vec.vunit(offset) : axis
}

fn resolve_shot(dict state,dict b,ptr q,ptr tree) {
   ;; Wait for the final grip fit. The camera only chooses a point. The
   ;; muzzle owns the hit, tracer and flash, including in shoulder view.
   def d=state["drill"]
   if !d.get("queued_shot",false) { return }
   d["queued_shot"]=false
   def int held=int(d["held"])
   def axes=b.get("grip",[])
   if held<0 || axes.len!=4 { return }
   def sight=_sight_ray(d,b,axes,held)
   def forward=sight[1],right=sight[2]
   def bool imported=d["tools"][held].get("imported",false)
   def f64 length=nose(held,imported)+attach.length(d,held)
   def tip=_at(muzzle(axes,held,imported),axes[3],attach.length(d,held))
   d["muzzle"]=tip
   d["blocked"]=false
   d["impacts"]=[] d["shots"]=int(d.get("shots",0))+1
   d["shot_noise"]=float(attach.fitted(d,held,"Muzzle").get("noise",0.0))
   ;; A thin rail can lie between the fitted receiver and the tip even
   ;; when both ends are clear. Stop at the near face in that case.
   def base=_at(tip,axes[3],-length),barrel=vec.vsub(tip,base)
   if cast.sphere(q,tree,base[0],base[1],base[2],barrel[0],barrel[1],barrel[2],0.012) {
      def contact=_at(base,barrel,cast.fraction(q))
      def normal=[cast.normal(q,0),cast.normal(q,1),cast.normal(q,2)]
      d["muzzle"]=contact
      d["blocked"]=true
      d["ends"]=[contact]
      d["impacts"]=[{"p":contact,"n":normal,"dir":axes[3],"steel":false}]
      return
   }
   ;; Each bullet first picks its point under the pattern from the eye,
   ;; then flies there from the muzzle.
   def up=vec.vcross(right,forward)
   def offsets=_pattern(d,b,held)
   mut list ends=[]
   mut list goal=[]
   def links=portals.views(state),peer=state.get("gate_peer",{})
   for o in offsets {
      def aim=vec.vunit(_at(_at(forward,right,float(o[0])),up,float(o[1])))
      def point=_shot(d,q,tree,sight[0],aim,true,links,peer)
      if goal.len==0 { goal=point }
      ;; Never reverse a projectile into the player at point-blank range.
      def direction=_converge(tip,point,axes[3])
      ends=ends.append(_shot(d,q,tree,tip,direction,false,links,peer))
   }
   d["ends"]=ends
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[shot] held",held,"burst",d.get("burst",0),"offsets",offsets,"goal",goal,"tip",tip) }
}

fn _hash(f64 n,f64 k) f64 {
   def f64 x=sin(n*12.9898+k*78.233)*43758.5453
   x-float(int(x))+(x<0.0 ? 1.0 : 0.0)
}

;; Where each bullet goes, as small angles (radians) right and up of the
;; view centre. A cone that tightens aimed, widens with speed and in the
;; air and blooms over a burst; the Relay adds a learnable drift over a
;; burst (first three tight, then up and swaying); the Fan throws eight
;; pellets in a fixed ring round a centre pellet, tighter when aimed.
fn _pattern(dict d,dict b,int held) list {
   def f64 now=float(d.get("lab_time",0.0))
   def f64 delay=float(d["tools"][held]["delay"])
   def int burst=now-float(d.get("burst_time",-9.0))<delay*2.2+0.05 ? int(d.get("burst",0))+1 : 0
   d["burst"]=burst d["burst_time"]=now
   def f64 ads=low(1.0,high(0.0,float(b.get("aim",0.0))))
   def f64 pace=sqrt(float(b["vx"])*float(b["vx"])+float(b["vz"])*float(b["vz"]))
   def bool air=!b["ground"]
   def list hip=[1.4,2.2,1.0,5.0,0.0,2.0],tight=[0.22,0.32,0.75,0.0,0.0,0.30]
   def f64 cone_deg=float(hip[held])*(1.0-ads)+float(tight[held])*ads+pace*(0.25-0.17*ads)+(air ? 2.5-1.3*ads : 0.0)+
   ((held==1 || held==attach.SMG) ? low(1.5,0.18*float(burst))*(1.0-0.66*ads) : 0.0)
   def f64 rad=0.01745329252
   def f64 n=float(int(d.get("shots",0)))
   mut list out=[]
   if held==2 {
      def f64 ring=(2.6-0.65*ads)*rad,turn=_hash(n,7.0)*6.2831853
      out=out.append([0.0,0.0])
      for k in range(7) {
         def f64 a=turn+6.2831853*float(k)/7.0
         def f64 jr=(0.5*_hash(n,float(k)+1.0))*rad,ja=_hash(n,float(k)+11.0)*6.2831853
         out=out.append([ring*cos(a)+jr*cos(ja),ring*sin(a)+jr*sin(ja)])
      }
      return out
   }
   mut f64 px=0.0,py=0.0
   if (held==1 || held==attach.SMG) && burst>2 {
      def f64 m=float(burst-2)
      px=0.55*sin(0.55*m)*rad
      py=0.14*low(6.0,m)*rad
   }
   ;; A settled first Relay round registers on the dot. Retain the
   ;; authored moving, airborne, hip and sustained burst dispersion.
   if held==1 && ads>=0.999 && !air && pace<0.05 && burst==0 { return [[0.0,0.0]] }
   ;; Uniform point in the cone.
   def f64 r=cone_deg*rad*sqrt(_hash(n,3.0)),a=_hash(n,5.0)*6.2831853
   [[px+r*cos(a),py+r*sin(a)]]
}
