;; The lanes' targets: steel boards and mannequins, how they ride their rails,
;; take a hit, fall and stand up again.
module core.os.render.viewer.engine.world.range.targets(ride, range_targets, board, mark_hit, fall, block, tick, surface, board_hit)
use core
use core.os.render.viewer.engine.world.ground.island as island
use core.common as cmn
use core.os.render.viewer.engine.world.range.drill as drill
use core.os.render.viewer.engine.world.player.progress as progress
use core.os.render.viewer.engine.world.player.practice as practice
use core.math (sin,cos,sqrt,abs)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qrotate,qinverse)
use core.os.render.viewer.engine.world.weapons.muzzle as muzzle

;; A target on a rail slides back and forth along (dx, dz) at speed m/s,
;; turning round every `leg` seconds. It stops while down.
fn _rail(dict t,f64 dx,f64 dz,f64 speed,f64 leg) dict {
   t["rail"]=[dx,dz,speed,leg] t["rail_at"]=0.0 t["base"]=[float(t["home"][0]),float(t["home"][1])]
   t
}

fn ride(dict target,f64 dt) {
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

;; The firing range lanes (design._firing): the
;; line is at x = 74 and lanes run west at z = 19.5, 23.5, 27.5 and 31.5.
fn range_targets() list {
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

fn board(dict target) list {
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
fn mark_hit(dict d,list at,f64 damage,bool head,bool kill) {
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

fn fall(dict d,int i,list dir,list at,f64 force) {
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
   mark_hit(d,at,damage,head,hp<=0.0)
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
   target["pose"]=[vec.vadd(foot,qrotate(q,vec.vsub(board(target),foot))),q]
   mut list points=[]
   for pt in target["rest_points"] { points=points.append(vec.vadd(foot,qrotate(q,vec.vsub(pt,foot)))) }
   target["points"]=points
}

;; A standing target is solid: a post up to the waist, then the steel
;; silhouette, thin along x and 0.74 m across. Push the walker out of
;; either and drop the speed that ran into it.
fn block(dict b,dict target) {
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

fn tick(dict d,dict target,dict b,f64 dt) {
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
fn surface(ptr q,ptr tree,list at,list n) f64 {
   def a=vec.vunit(vec.vcross(n,abs(float(n[1]))>0.9 ? [1.0,0.0,0.0] : [0.0,1.0,0.0]))
   def b=vec.vcross(n,a)
   mut f64 room=1.0
   for pass in range(3) {
      mut list push=[0.0,0.0,0.0]
      mut int open=0
      for k in range(8) {
         def f64 t=float(k)*0.7853981633974483
         def side=vec.vadd(vec.vscale(a,cos(t)),vec.vscale(b,sin(t)))
         def from=muzzle.along(muzzle.along(at,side,0.026),n,0.012)
         if !cast.ray(q,tree,from[0],from[1],from[2],-0.024*float(n[0]),-0.024*float(n[1]),-0.024*float(n[2])) { open+=1 push=muzzle.along(push,side,-0.006) }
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
   mut list p=vec.vsub(start,board(target)),v=dir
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
