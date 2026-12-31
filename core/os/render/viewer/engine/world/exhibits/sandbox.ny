;; Museum tools. Anchors are stored in scene metres. Portal poses are a
;; surface point, outward normal and horizontal tangent. Only vertical
;; walls with a walkable floor and a clear capsule can take a gate.
module core.os.render.viewer.engine.world.exhibits.sandbox(place,cross,operate,stock,nearest,cone,aim,extent,ray,clearance,hit,punt_share)
use core
use core.str as str
use core.os.render.viewer.engine.world.parts.aperture as aperture
use core.os.render.viewer.engine.world.ground.island as island
use core.math (sqrt,abs,atan2,sin,cos)
use core.math.physics.trace as cast
use core.math.physics.bvh (high,low)
use core.os.render.viewer.graphics.geometry.vector as v
use core.os.render.viewer.graphics.geometry.quaternion (qrotate,qinverse,qmul,qnorm,qbetween)
use core.os.render.viewer.engine.world.weapons.loose as loose
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.engine.world.weapons.attachments as attach
use core.common as cmn

fn stock(dict set) {
   ;; Everything here is in the training wing (Field Lab, yard): lab only,
   ;; on the lab floor.
   if !island.halls() { return }
   _crates(set)
   for i in range(4) {
      _=loose.toss(set,"cube",[27.8+island.LAB_DX+float(i%2)*1.6,0.44,17.0+island.LAB_DZ+float(i/2)*2.1],
         [0.0,0.0,0.0,1.0],[0.29,0.29,0.29],3.2,[0.0,0.0,0.0],[0.0,0.0,0.0])
   }
   ;; Afloat in the lab pool: two crates, a small box and a plank to push about.
   for spot in [[-1.6,1.2,0.29,0.29,0.29,0.3],[1.4,-1.8,0.29,0.29,0.29,-0.5],[0.3,2.6,0.17,0.17,0.17,0.9],[-0.6,-1.0,0.80,0.05,0.16,0.2]] {
      def f64 hx=float(spot[2]),hy=float(spot[3]),hz=float(spot[4]),yaw=0.5*float(spot[5])
      _=loose.toss(set,"cube",[plan.LAB_POOL_X+float(spot[0]),plan.LAB_POOL_LEVEL+0.16*hy,plan.LAB_POOL_Z+float(spot[1])],
         [0.0,sin(yaw),0.0,cos(yaw)],[hx,hy,hz],high(0.6,3.2*hx*hy*hz/(0.29*0.29*0.29)),[0.0,0.0,0.0],[0.0,0.0,0.0])
   }
   ;; More to throw around: small boxes, a tall crate, a plank and a
   ;; stack. Mass follows volume at the crate's density.
   for spot in [[30.6,0.15,16.4,0.15,0.15,0.15],[30.95,0.15,16.95,0.13,0.11,0.16],[30.45,0.15,17.5,0.17,0.12,0.12],
      [31.2,0.15,19.0,0.22,0.40,0.22],[29.4,0.15,20.6,0.60,0.05,0.12],[29.6,0.15,15.3,0.20,0.20,0.20],[29.6,0.56,15.3,0.20,0.20,0.20]] {
      def f64 hx=float(spot[3]),hy=float(spot[4]),hz=float(spot[5])
      _=loose.toss(set,"cube",[float(spot[0])+island.LAB_DX,float(spot[1])+hy+0.002,float(spot[2])+island.LAB_DZ],[0.0,0.0,0.0,1.0],[hx,hy,hz],
         high(0.6,3.2*hx*hy*hz/(0.29*0.29*0.29)),[0.0,0.0,0.0],[0.0,0.0,0.0])
   }
}

;; Breakable crates: wooden boxes that take a few shots, then come apart.
def f64 CRATE=0.24
def int CRATE_HP=3

fn _crates(dict set) {
   ;; Plaza group, then cover round the yard point (engine/world/range/capture.ny)
   ;; against the floor sentry: a waist-high wall of three tall crates and
   ;; a low row of three.
   def f64 d=0.0
   mut int k=-1
   mut list spots=[[31.7,16.3,0.0,0.1+d],[31.7,17.0,0.3,0.1+d],[31.7,17.7,-0.2,0.1+d],[33.35,16.65,0.1,0.1+d],
      [31.72,16.32,0.35,0.1+d+2.0*CRATE+0.003],
      [58.0,-1.6,0.0,0.1,0.48],[58.52,-1.6,0.0,0.1,0.48],[59.04,-1.6,0.0,0.1,0.48],
      [61.3,-0.9,1.5708,0.1],[61.3,-0.38,1.5708,0.1],[61.3,-1.42,1.5708,0.1]]
   ;; Optional live targets for the uninterrupted entrance run. Use the
   ;; yard's wood, health and debris physics. Leave normal visits unchanged.
   if cmn.env_truthy("NY_TAS_HALL_TARGETS") && cmn.env_trim("NY_TAS").len>0 {
      spots=spots+[[-30.64,29.8,0.0,0.1,0.48],[-30.12,29.8,0.0,0.1,0.48],[-29.60,29.8,0.0,0.1,0.48]]
   }
   for spot in spots {
      k+=1
      ;; [x, z, yaw, floor y, half height]: the park floor is 0.1 up. The
      ;; fifth stands on the first, turned a little.
      def f64 floor=spot.len>3 ? float(spot[3]) : 0.0,tall=spot.len>4 ? float(spot[4]) : CRATE
      ;; The first five stand in the Field Lab, which moved into the training hall.
      def f64 sx=k<5 ? island.LAB_DX : 0.0,sz=k<5 ? island.LAB_DZ : 0.0
      def f64 y=floor+tall+0.003
      def f64 a=float(spot[2])
      def int id=loose.toss(set,"crate",[float(spot[0])+sx,y,float(spot[1])+sz],[0.0,sin(a*0.5),0.0,cos(a*0.5)],[CRATE,tall,CRATE],
         2.4*tall/CRATE,[0.0,0.0,0.0],[0.0,0.0,0.0])
      for item in set["items"] { if int(item["id"])==id { item["hp"]=tall>CRATE ? CRATE_HP+2 : CRATE_HP } }
      loose.settle(set,id)
   }
}

fn ray(dict set,list eye,list f,f64 reach) list {
   "The first loose body a shot meets before `reach`: [id, distance], id 0 for none. Barrels answer to their own hit test."
   _box_ray(set,eye,f,reach,0.0,false)
}

;; Weapon clearance uses the same oriented bounds and interpolated poses
;; as projectiles. Exclude spent magazines and small debris from the hold.
fn clearance(dict set,list eye,list f,f64 reach,f64 radius) list {
   _box_ray(set,eye,f,reach,radius,true)
}

fn _box_ray(dict set,list eye,list f,f64 reach,f64 radius,bool weapon) list {
   mut list normal=[]
   mut f64 best=reach
   mut int result=0
   for item in set["items"] {
      if weapon {
         ;; Use the physics proxy for every substantial moving mesh,
         ;; including unlabelled props, cubes, planks and dropped tools.
         def str kind=to_str(item["kind"])
         if kind=="shard" || kind=="grenade" || kind=="charge" || kind=="stun" || kind=="smoke" || str.startswith(kind,"mag") { continue }
         def now=item["now"],last=item["last"],h=item["half"]
         ;; A sphere enclosing either orientation swept over the last tick.
         def f64 extent=best+radius+float(h[0])+float(h[1])+float(h[2])
         if (float(eye[0])>high(now[0],last[0])+extent || float(eye[0])<low(now[0],last[0])-extent ||
            float(eye[2])>high(now[2],last[2])+extent || float(eye[2])<low(now[2],last[2])-extent) { continue }
      } elif item["kind"]=="barrel" { continue }
      def id=int(item["id"]),pose=loose.frame(set,id)
      if pose.len!=2 { continue }
      def inv=qinverse(pose[1])
      def start=qrotate(inv,v.vsub(eye,pose[0])),dir=qrotate(inv,f)
      mut int face= -1
      mut f64 near= -1.0e9,far=best
      for axis in range(3) {
         def f64 h=float(item["half"][axis])+radius,x=float(start[axis]),d=float(dir[axis])
         if abs(d)<1e-6 {
            if abs(x)>h { far= -1.0 break }
         } else {
            def f64 a=(-h-x)/d,b=(h-x)/d
            if low(a,b)>near { near=low(a,b) face=axis }
            far=low(far,high(a,b))
         }
      }
      if far<0.0 || near>far || near>=best || face<0 { continue }
      result=id best=high(0.0,near)
      if weapon {
         def f64 side=float(dir[face])>0.0 ? -1.0 : 1.0
         normal=qrotate(pose[1],[face==0 ? side : 0.0,face==1 ? side : 0.0,face==2 ? side : 0.0])
      }
   }
   weapon ? [best,normal] : [result,best]
}

fn _rand(int k) f64 { float(((k*1103515245+12345)>>8)&65535)/65535.0 }

;; A crate comes apart into what it was built from: two boards off each of
;; its four sides, split at uneven heights, and two of the corner beams.
;; Each starts where it stood, a little smaller so none overlap, and flies
;; out from the hit with the shot's push and a tumble. They settle as loose
;; bodies and are gone after seven seconds.
fn _shatter(dict set,int id,list at,list dir,f64 push) {
   def pose=loose.frame(set,id)
   if pose.len!=2 { return }
   mut list half=[CRATE,CRATE,CRATE]
   for item in set["items"] { if int(item["id"])==id { half=item["half"] } }
   loose.take(set,id)
   def c=pose[0],q=pose[1]
   def int seed=id*97+int(float(at[0])*131.0)+int(float(at[2])*71.0)
   def f64 hx=float(half[0]),hy=float(half[1]),hz=float(half[2]),thick=0.018,beam=0.026
   mut list pieces=[]
   for side in range(4) {
      def f64 f=(side&1)==0 ? 1.0 : -1.0
      def bool front=side<2
      def f64 wide=(front ? hx : hz)-2.0*beam
      for half_side in [-1.0,1.0] {
         def f64 h=hy*(0.62+0.34*_rand(seed+side*5+(half_side>0.0 ? 1 : 0)))
         def f64 y=(half_side>0.0 ? 1.0 : -1.0)*(hy-h)*0.9,s=float(half_side)*wide*0.5
         def f64 w=wide*0.46
         pieces=pieces.append(front ? [[s,y,f*(hz-thick)],[w,h,thick]] : [[f*(hx-thick),y,s],[thick,h,w]])
      }
   }
   for f in [-1.0,1.0] { pieces=pieces.append([[float(f)*(hx-beam),0.0,float(f)*(hz-beam)],[beam,hy*0.92,beam]]) }
   mut f64 volume=0.0
   for piece in pieces { def z=piece[1] volume+=float(z[0])*float(z[1])*float(z[2]) }
   def f64 mass=2.4*hy/CRATE
   for k in range(pieces.len) {
      def mid=pieces[k][0],size=pieces[k][1]
      def p=v.vadd(c,qrotate(q,mid))
      def out=v.vsub(p,at)
      def f64 len=sqrt(v.vdot(out,out))
      def away=len>1e-4 ? v.vscale(out,1.0/len) : [0.0,1.0,0.0]
      def f64 kick=1.4+2.2*_rand(seed+k*13+1)
      def vel=v.vadd(v.vadd(v.vscale(away,kick),v.vscale(dir,push*(0.25+0.25*_rand(seed+k*13+2)))),[0.0,1.1,0.0])
      def spin=[(_rand(seed+k*13+3)-0.5)*14.0,(_rand(seed+k*13+4)-0.5)*14.0,(_rand(seed+k*13+5)-0.5)*14.0]
      def f64 share=float(size[0])*float(size[1])*float(size[2])/volume
      _=loose.toss(set,"shard",p,q,size,high(0.06,mass*share),vel,spin,7.0)
   }
}

fn hit(dict set,int id,list at,list dir,f64 power) bool {
   "A shot meets a loose body: a crate loses health and breaks at zero, anything else is shoved. True when a crate broke."
   for item in set["items"] {
      if int(item["id"])!=id { continue }
      if item["kind"]=="crate" {
         def int hp=int(item.get("hp",CRATE_HP))-(power>=8.0 ? 3 : 1)
         item["hp"]=hp
         if cmn.env_truthy("NY_TARGET_TRACE") { print("[crate] hit",id,"hp",hp,"at",at) }
         if hp<=0 { _shatter(set,id,at,dir,power) return true }
         loose.strike(set,id,at,v.vscale(dir,power*0.5))
         return false
      }
      loose.strike(set,id,at,v.vscale(dir,item["kind"]=="shard" ? power*0.15 : power))
      return false
   }
   false
}

fn aim(dict d,ptr q,ptr tree,list eye,list f) int {
   "The loose body the gravity gun would take now: the one carried, else the nearest along the view, else the best in a 9 degree cone."
   def int held=int(d.get("carry",0))
   if held!=0 { return held }
   def set=d["loose"]
   mut int id=nearest(set,q,tree,eye,f,11.0)
   if id==0 { id=cone(set,q,tree,eye,f,11.0,9.0) }
   id
}

fn extent(dict set,int id) list {
   "Centre, rotation and half extents of a loose body, or [] when gone."
   def pose=loose.frame(set,id)
   if pose.len!=2 { return [] }
   for item in set["items"] { if int(item["id"])==id { return [pose[0],pose[1],item["half"]] } }
   []
}

fn nearest(dict set,ptr q,ptr tree,list eye,list f,f64 reach) int {
   mut f64 best=reach
   if cast.sphere(q,tree,eye[0],eye[1],eye[2],f[0]*reach,f[1]*reach,f[2]*reach,0.024) { best*=cast.fraction(q) }
   mut int result=0
   for item in set["items"] {
      def id=int(item["id"]),pose=loose.frame(set,id)
      if pose.len!=2 { continue }
      def inv=qinverse(pose[1])
      def start=qrotate(inv,v.vsub(eye,pose[0])),dir=qrotate(inv,f)
      mut f64 near=0.0,far=best
      for axis in range(3) {
         def f64 h=float(item["half"][axis])+0.045,x=float(start[axis]),d=float(dir[axis])
         if abs(d)<1e-6 {
            if abs(x)>h { far= -1.0 break }
         } else {
            def f64 a=(-h-x)/d,b=(h-x)/d
            near=high(near,low(a,b)) far=low(far,high(a,b))
         }
      }
      if near<=far && near<best { result=id best=near }
   }
   result
}

;; The gravity gun does not need exact aim: the loose body whose centre is
;; nearest the view line within `deg` degrees and `reach` metres, in clear
;; sight.
fn cone(dict set,ptr q,ptr tree,list eye,list f,f64 reach,f64 deg) int {
   def f64 limit=cos(deg*0.01745329252)
   mut f64 best=limit
   mut int result=0
   for item in set["items"] {
      def id=int(item["id"]),pose=loose.frame(set,id)
      if pose.len!=2 { continue }
      def ray=v.vsub(pose[0],eye)
      def f64 dist=sqrt(v.vdot(ray,ray))
      if dist<0.3 || dist>reach { continue }
      def f64 c=v.vdot(ray,f)/dist
      if c<=best { continue }
      if cast.sphere(q,tree,eye[0],eye[1],eye[2],ray[0]*0.97,ray[1]*0.97,ray[2]*0.97,0.02) { continue }
      best=c result=id
   }
   result
}

fn _clear(ptr q,ptr tree,list p,list n) bool {
   ;; Sweep the full upright height, leaving clearance at the floor.
   !cast.sphere(q,tree,float(p[0])+0.38*float(n[0]),float(p[1])-0.85,float(p[2])+0.38*float(n[2]),0.0,1.44,0.0,0.18)
}

fn _fit(ptr q,ptr tree,list aim,list n,list side,f64 shift) list {
   "The ring centre for an aim point moved `shift` along the wall, or []."
   def p=v.vmad(aim,side,shift)
   def base=v.vmad(p,n,0.38)
   if !cast.sphere(q,tree,base[0],float(base[1])+0.1,base[2],0.0,-2.36,0.0,0.06) || cast.normal(q,1)<0.88 { return [] }
   p[1]=float(base[1])+0.1-2.36*cast.fraction(q)-0.06+1.06
   if !_clear(q,tree,p,n) { return [] }
   ;; Reject thin posts and edges, including any gap at the centre.
   for x in [-0.51,0.0,0.51] {
      def a=v.vmad(v.vmad(p,side,x),n,0.18)
      for y in [-0.92,0.0,0.92] {
         if !cast.sphere(q,tree,a[0],float(a[1])+y,a[2],-0.31*float(n[0]),0.0,-0.31*float(n[2]),0.02) ||
         abs(cast.fraction(q)*0.31-0.184)>0.035 || cast.normal(q,0)*float(n[0])+cast.normal(q,2)*float(n[2])<0.98 { return [] }
      }
   }
   p
}

fn _flat(ptr q,ptr tree,list aim,bool floor,list dir) list {
   ;; A ring on a floor or a ceiling lies along the view: its long axis
   ;; points the way the player looked. The surface must be flat under the
   ;; whole ring and leave a body's height clear on the open side.
   def f64 h=sqrt(float(dir[0])*float(dir[0])+float(dir[2])*float(dir[2]))
   if h<0.05 { return [] }
   def f64 fx=float(dir[0])/h,fz=float(dir[2])/h
   def n=floor ? [0.0,1.0,0.0] : [0.0,-1.0,0.0]
   def side=floor ? [-fz,0.0,fx] : [fz,0.0,-fx]
   def up=[fx,0.0,fz]
   for shift in [0.0,0.15,-0.15,0.3,-0.3,0.45,-0.45] {
      def p=v.vmad(aim,up,shift)
      mut bool ok=!cast.sphere(q,tree,p[0],p[1],p[2],0.0,(floor ? 1.7 : -1.7),0.0,0.3)
      for x in [-0.45,0.0,0.45] {
         for y in [-0.85,0.0,0.85] {
            if !ok { break }
            def a=v.vmad(v.vmad(v.vmad(p,side,x),up,y),n,0.18)
            ok=cast.sphere(q,tree,a[0],a[1],a[2],0.0,-0.31*float(n[1]),0.0,0.02) &&
            abs(cast.fraction(q)*0.31-0.184)<=0.035 && cast.normal(q,1)*float(n[1])>=0.98
         }
      }
      if ok { return [p,n,side] }
   }
   []
}

fn _upof(list g) list {
   "The ring's long axis: world up on a wall, the look direction on a floor."
   v.vcross(g[1],g[2])
}

fn _map(list src,list dst,list a) list {
   "Into src becomes out of dst; side flips, the long axis carries over."
   aperture.direction(src,dst,a)
}

fn _wallring(list g) bool { abs(float(g[1][1]))<0.5 }

fn _cross_any(dict d,dict b,dict sim,ptr q,ptr tree,int i) bool {
   ;; A pair with a floor or ceiling ring. A floor ring takes the soles (a
   ;; body standing or landing on it drops through); a ceiling ring takes
   ;; the head moving up; a wall ring the hips, as in the wall pair.
   def gates=d["gates"]
   def src=gates[i],dst=gates[1-i]
   def f64 sy=float(src[1][1])
   def f64 lift=sy>0.5 ? -0.18 : (sy< -0.5 ? 1.60 : 0.88)
   def delta=v.vsub([b["x"],float(b["y"])+lift,b["z"]],src[0])
   def f64 gap=v.vdot(delta,src[1]),side=v.vdot(delta,src[2]),along=v.vdot(delta,_upof(src))
   def vel=[b["vx"],b["vy"],b["vz"]]
   mut f64 incoming= -v.vdot(vel,src[1])
   if sy>0.5 { incoming=high(incoming,2.0) }
   elif sy>= -0.5 {
      def f64 pushed=_push(sim,src[1])
      incoming=high(incoming,pushed>0.3 ? 1.6*pushed : 0.0)
   }
   def f64 reach=sy>=-0.5 && sy<=0.5 ? 0.23 : 0.80
   if gap< -0.05 || gap>(sy>0.5 ? 0.30 : 0.39) || abs(side)>0.42 || abs(along)>reach || incoming<0.05 { return false }
   def f64 dy=float(dst[1][1])
   def f64 c=0.38+0.72*high(0.0,dy)+0.42*high(0.0,-dy)
   def f64 kept=_wallring(src) ? 0.0 : along
   def centre=v.vadd(v.vadd(v.vmad(dst[0],dst[1],c),v.vscale(dst[2],-side)),v.vscale(_upof(dst),_wallring(dst) ? 0.0 : kept))
   if cast.capsule(q,tree,centre[0],float(centre[1])-0.88,centre[2],0.0,0.001,0.0,0.18,1.42) { return false }
   mut list speed=_map(src,dst,vel)
   def f64 out=v.vdot(speed,dst[1])
   ;; Leave at least as fast as the way in, and step clear of a floor ring
   ;; so the fall back does not land in it again.
   if out<incoming { speed=v.vmad(speed,dst[1],incoming-out) }
   if dy>0.5 { speed=v.vmad(speed,_upof(dst),1.6) }
   def f64 yr=float(b["yaw"])*0.017453292519943
   def f64 pitch=float(b.get("pitch",0.0))*0.017453292519943
   def look=_map(src,dst,[sin(yr)*cos(pitch),sin(pitch),-cos(yr)*cos(pitch)])
   def f64 horizontal=sqrt(float(look[0])*look[0]+float(look[2])*look[2])
   def f64 tilt=low(88.0,high(-88.0,atan2(float(look[1]),horizontal)*57.295779513))
   mut f64 yaw=float(b["yaw"])
   if horizontal>0.0001 { yaw=atan2(float(look[0]),-float(look[2]))*57.295779513 }
   else {
      ;; The look went vertical: face out of a wall ring, or along a floor
      ;; or ceiling ring's long axis.
      def lead=_wallring(dst) ? dst[1] : _upof(dst)
      yaw=atan2(float(lead[0]),-float(lead[2]))*57.295779513
   }
   def f64 turn=yaw-float(b["yaw"])
   b["x"]=centre[0] b["y"]=float(centre[1])-0.88 b["z"]=centre[2]
   b["vx"]=speed[0] b["vy"]=speed[1] b["vz"]=speed[2]
   b["feet"]=float(b["feet"])+turn
   b["yaw"]=yaw sim["yaw"]=yaw sim["target_yaw"]=yaw
   b["pitch"]=tilt sim["pitch"]=tilt sim["target_pitch"]=tilt
   b["ground"]=false b["hook"]=false b["wall"]=0.0 b["stair"]=0.0 b["stair_v"]=0.0
   d["carry"]=0 d["lock"]=0.38 d["warp"]=int(d.get("warp",0))+1
   if _gtrace() { print(f"[gate] warp {i}->{1-i} out={centre} v={speed} yaw={yaw}") }
   true
}

fn place(ptr q,ptr tree,list eye,list dir) list {
   if !cast.sphere(q,tree,eye[0],eye[1],eye[2],dir[0]*36.0,dir[1]*36.0,dir[2]*36.0,0.024) { return [] }
   def f64 ny=cast.normal(q,1)
   if abs(ny)>0.9 { return _flat(q,tree,v.vmad(eye,dir,36.0*cast.fraction(q)),ny>0.0,dir) }
   if abs(ny)>0.045 { return [] }
   def n=v.vunit([cast.normal(q,0),0.0,cast.normal(q,2)])
   def side=[n[2],0.0,-float(n[0])]
   def aim=v.vmad(eye,dir,36.0*cast.fraction(q))
   ;; Aimed near the end of a panel or beside a post, the ring slides along
   ;; the wall (up to 0.75 m, nearest first) until it fits.
   for shift in [0.0,0.15,-0.15,0.3,-0.3,0.45,-0.45,0.6,-0.6,0.75,-0.75] {
      def p=_fit(q,tree,aim,n,side,shift)
      if p.len==3 { return [p,n,side] }
   }
   []
}

fn _push(dict sim,list n) f64 {
   "How hard the move input pushes against a wall with outward normal n, 0..1."
   mut f64 side=0.0,forward=0.0
   if sim.get("key_d",false) { side+=1.0 }
   if sim.get("key_a",false) { side-=1.0 }
   if sim.get("key_w",false) { forward+=1.0 }
   if sim.get("key_s",false) { forward-=1.0 }
   if side==0.0 && forward==0.0 {
      def f64 sx=float(sim.get("move_x",0.0)),sy=float(sim.get("move_y",0.0))
      if sx*sx+sy*sy>0.09 { side=sx forward=sy }
   }
   def f64 m=sqrt(side*side+forward*forward)
   if m<0.01 { return 0.0 }
   def f64 yaw=float(sim.get("yaw",0.0))*0.017453292519943
   def f64 fx=sin(yaw),fz=cos(yaw)
   def f64 wx=(forward*fx+side*fz)/m,wz=(side*fx-forward*fz)/m
   high(0.0,-(wx*float(n[0])+wz*float(n[2])))
}

mut bool _gate_trace=false
mut bool _gate_trace_read=false

fn _gtrace() bool {
   if !_gate_trace_read { _gate_trace_read=true _gate_trace=cmn.env_truthy("NY_GATE_TRACE") }
   _gate_trace
}

fn _pair_turn(list src,list dst) list {
   "The rotation of a crossing as a quaternion: (in, side, long) of src onto (out, -side, long) of dst."
   def s0=v.vscale(src[1],-1.0),s1=src[2],s2=_upof(src)
   def d0=dst[1],d1=v.vscale(dst[2],-1.0),d2=_upof(dst)
   mut list m=[]
   for i in range(3) {
      for j in range(3) {
         m=m.append(float(d0[i])*float(s0[j])+float(d1[i])*float(s1[j])+float(d2[i])*float(s2[j]))
      }
   }
   def f64 m00=float(m[0]),m01=float(m[1]),m02=float(m[2]),m10=float(m[3]),m11=float(m[4]),m12=float(m[5]),m20=float(m[6]),m21=float(m[7]),m22=float(m[8])
   def f64 tr=m00+m11+m22
   if tr>0.0 {
      def f64 k=0.5/sqrt(tr+1.0)
      return qnorm([(m21-m12)*k,(m02-m20)*k,(m10-m01)*k,0.25/k])
   }
   if m00>m11 && m00>m22 {
      def f64 k=2.0*sqrt(1.0+m00-m11-m22)
      return qnorm([0.25*k,(m01+m10)/k,(m02+m20)/k,(m21-m12)/k])
   }
   if m11>m22 {
      def f64 k=2.0*sqrt(1.0+m11-m00-m22)
      return qnorm([(m01+m10)/k,0.25*k,(m12+m21)/k,(m02-m20)/k])
   }
   def f64 k=2.0*sqrt(1.0+m22-m00-m11)
   qnorm([(m02+m20)/k,(m12+m21)/k,0.25*k,(m10-m01)/k])
}

fn _ferry(dict d,ptr q,ptr tree,f64 dt) {
   ;; Loose boxes (crates, cubes, dropped guns) go through too: one that
   ;; reaches a ring's plane moving in comes out of the other with its
   ;; speed, spin and orientation turned by the pair's rotation (any mix
   ;; of wall, floor and ceiling rings). A box resting or sliding on a
   ;; floor ring drops in.
   if !d.contains("loose") { return }
   def set=d["loose"],gates=d["gates"]
   for item in set.get("items",[]) {
      def f64 hold=float(item.get("gate_lock",0.0))
      if hold>0.0 { item["gate_lock"]=high(0.0,hold-dt) continue }
      def h=item["half"]
      def f64 size=high(float(h[0]),high(float(h[1]),float(h[2])))
      if size>0.5 { continue }
      def int id=int(item["id"])
      if id==int(d.get("carry",0)) { continue }
      def m=loose.motion(set,id)
      if m.len!=4 { continue }
      for i in range(2) {
         def src=gates[i],dst=gates[1-i]
         def delta=v.vsub(m[0],src[0])
         def f64 gap=v.vdot(delta,src[1]),side=v.vdot(delta,src[2]),along=v.vdot(delta,_upof(src))
         mut f64 incoming= -v.vdot(m[1],src[1])
         if float(src[1][1])>0.5 && gap<size+0.06 { incoming=high(incoming,1.0) }
         if gap>size+0.12+1.5*high(0.0,incoming)*dt || gap< -0.05 || abs(side)>0.56-size*0.5 || abs(along)>1.02-size*0.6 || incoming<0.3 { continue }
         def p=v.vadd(v.vadd(v.vmad(dst[0],dst[1],size+0.08),v.vscale(dst[2],-side)),v.vscale(_upof(dst),along))
         if cast.sphere(q,tree,p[0],p[1],p[2],0.0,0.001,0.0,size) { continue }
         mut list speed=_map(src,dst,m[1])
         def f64 out=v.vdot(speed,dst[1])
         if out<incoming { speed=v.vmad(speed,dst[1],incoming-out) }
         loose.relocate(set,id,p,speed,qnorm(qmul(_pair_turn(src,dst),m[2])),_map(src,dst,m[3]))
         item["gate_lock"]=0.3
         if _gtrace() { print(f"[gate] ferry {id} {i}->{1-i} in={incoming} out={p}") }
         break
      }
   }
}

fn cross(dict d,dict b,dict sim,ptr q,ptr tree,f64 dt) bool {
   if !d.contains("gates") { return false }
   d["lock"]=high(0.0,float(d.get("lock",0.0))-dt)
   def gates=d["gates"]
   if !is_list(gates) || gates.len!=2 || !aperture.valid(gates[0]) || !aperture.valid(gates[1]) { return false }
   _ferry(d,q,tree,dt)
   if float(d["lock"])>0.0 || float(b["mantle"])>0.0 ||
   b.get("gliding",false) || b.get("swimming",false) || b.get("recovery",0) { return false }
   if !_wallring(gates[0]) || !_wallring(gates[1]) {
      for i in range(2) { if _cross_any(d,b,sim,q,tree,i) { return true } }
      return false
   }
   for i in range(2) {
      def src=gates[i],dst=gates[1-i]
      def delta=v.vsub([b["x"],float(b["y"])+0.88,b["z"]],src[0])
      def f64 gap=v.vdot(delta,src[1]),side=v.vdot(delta,src[2])
      def vel=[b["vx"],b["vy"],b["vz"]]
      ;; Pressed against the wall the contact has already cancelled the
      ;; inward velocity, so a move key or stick pushing into the ring
      ;; also counts, at a walking pace.
      def f64 pushed=_push(sim,src[1])
      def f64 incoming=high(-v.vdot(vel,src[1]),pushed>0.3 ? 1.6*pushed : 0.0)
      if _gtrace() && gap>-0.2 && gap<0.9 && abs(side)<0.7 {
         def f64 tvx=float(b["vx"]),tvz=float(b["vz"]),tdy=float(delta[1])
         print(f"[gate] near {i} gap={gap} side={side} dy={tdy} in={incoming} v={tvx},{tvz}")
      }
      if gap<0.0 || gap>0.39 || abs(side)>0.42 || abs(float(delta[1]))>0.23 || incoming<0.05 { continue }
      def p=v.vmad(v.vmad(dst[0],dst[2],-side),_upof(dst),float(delta[1]))
      if !_clear(q,tree,p,dst[1]) { continue }
      def out=v.vmad(p,dst[1],0.38)
      def speed=v.vmad(_map(src,dst,vel),dst[1],incoming+v.vdot(vel,src[1]))
      def f64 turn=atan2(float(src[1][0]),-float(src[1][2]))-atan2(-float(dst[1][0]),float(dst[1][2]))
      def f64 yaw=float(b["yaw"])-turn*57.295779513
      b["x"]=out[0] b["y"]=float(out[1])-0.88 b["z"]=out[2]
      b["vx"]=speed[0] b["vz"]=speed[2] b["vy"]=speed[1]
      b["feet"]=float(b["feet"])-turn*57.295779513
      b["yaw"]=yaw sim["yaw"]=yaw sim["target_yaw"]=yaw
      b["hook"]=false b["wall"]=0.0 b["stair"]=0.0 b["stair_v"]=0.0
      d["carry"]=0 d["lock"]=0.38 d["warp"]=int(d.get("warp",0))+1
      if _gtrace() { print(f"[gate] warp {i}->{1-i} out={out} v={speed} yaw={yaw}") }
      return true
   }
   false
}

fn _turn(list orientation,list axis,f64 radians) list {
   def f64 half=0.5*low(1.0,high(-1.0,radians))
   def xyz=v.vscale(axis,sin(half))
   qmul([xyz[0],xyz[1],xyz[2],cos(half)],orientation)
}

def f64 PUNT_FULL=1.2

fn punt_share(f64 charge) f64 {
   "Share of a full punt charge, eased; holds under 0.12 s count as a tap."
   def f64 t=low(1.0,high(0.0,(charge-0.12)/(PUNT_FULL-0.12)))
   t*t*(3.0-2.0*t)
}

fn operate(dict d,dict b,dict sim,ptr q,ptr tree,list eye,list f,bool tap,bool secondary,f64 dt) {
   def int slot=attach.mode(d)
   def set=d["loose"]
   if slot!=attach.GRAVITY { d["carry"]=0 }
   ;; Capture aid: NY_GATE_AIM="x,y,z,dx,dy,dz;x,y,z,dx,dy,dz" places the
   ;; blue and amber rings once, as if fired from those eyes along those
   ;; directions (the real `place`). Unset, nothing changes.
   if !d.contains("gate_aid") {
      d["gate_aid"]=true
      def str spec=cmn.env_trim("NY_GATE_AIM")
      if spec.len>0 {
         if !d.contains("gates") { d["gates"]=[[],[]] }
         def shots=spec.split(";")
         def int count=shots.len<2 ? shots.len : 2
         for k in range(count) {
            def n=to_str(shots[k]).split(",")
            if n.len!=6 { continue }
            mut list at=[]
            for c in n { at=at.append(to_str(c).atof()) }
            def gate=place(q,tree,[at[0],at[1],at[2]],v.vunit([at[3],at[4],at[5]]))
            if gate.len>0 { d["gates"][k]=gate }
            if _gtrace() { print(f"[gate] aid {k} placed={gate.len>0}") }
         }
      }
   }
   if slot==attach.GATES && (tap || secondary) {
      if !d.contains("gates") { d["gates"]=[[],[]] }
      def gate=place(q,tree,eye,f)
      def int k=secondary ? 1 : 0
      def other=d["gates"][1-k]
      def bool valid=gate.len>0 && (other.len==0 || v.vdot(v.vsub(gate[0],other[0]),v.vsub(gate[0],other[0]))>1.69)
      if valid { d["gates"][k]=gate }
      if _gtrace() { def tat=gate.len>0 ? gate[0] : []
         print(f"[gate] place {k} valid={valid} at={tat}") }
      d["notice"]=valid ? (secondary ? "Amber gate" : "Blue gate") : "Aim at a clear wall"
      d["notice_time"]=1.0
   }
   if slot!=attach.GRAVITY { d["punt_held"]=false d["punt_charge"]=0.0 return }
   ;; The punt charges while the trigger is held and goes on release: a tap
   ;; is the plain shove, a full 1.2 s charge hits four times as hard and
   ;; reaches 16 m instead of 9. A press without a held state (a pad tap)
   ;; punts at once.
   mut bool punt=false
   mut f64 charge=float(d.get("punt_charge",0.0))
   if sim.get("fire",false) {
      charge=low(PUNT_FULL,charge+dt) d["punt_charge"]=charge d["punt_held"]=true
   } elif d.get("punt_held",false) {
      punt=true d["punt_held"]=false d["punt_charge"]=0.0
   } elif tap { punt=true charge=0.0 }
   def f64 e=punt_share(charge)
   def f64 power=1.0+3.0*e,reach=9.0+7.0*e
   if punt { d["punt_power"]=power d["punt_reach"]=reach d["punts"]=int(d.get("punts",0))+1 }
   def int old=int(d.get("carry",0))
   def bool grab=sim.get("secondary",false)
   mut int id=old
   if id==0 && (punt || grab) { id=nearest(set,q,tree,eye,f,punt ? high(11.0,reach) : 11.0) }
   if id==0 && (punt || grab) { id=cone(set,q,tree,eye,f,punt ? reach : 11.0,9.0) }
   if id==0 {
      ;; Nothing loose to push: the punt still goes out and knocks over a
      ;; target in front (training resolves it from `punt`).
      if punt { d["punt"]=f d["punt_flash"]=0.16+0.12*e d["punt_end"]=v.vmad(eye,f,reach) }
      return
   }
   def pose=loose.frame(set,id)
   if pose.len!=2 { d["carry"]=0 return }
   def ray=v.vsub(pose[0],eye)
   def f64 far=punt ? high(12.0,reach+1.0) : 12.0
   if v.vdot(ray,ray)>far*far || cast.sphere(q,tree,eye[0],eye[1],eye[2],ray[0],ray[1],ray[2],0.018) {
      d["carry"]=0 return
   }
   if punt {
      ;; A Garry's Mod punt: hard along the view with a little lift, and
      ;; harder still for what the beam is already holding. Momentum in
      ;; kg m/s: a 3.2 kg crate leaves at about 19 m/s (22 when held), and
      ;; at about 75 m/s on a full charge.
      def f64 kick=(old!=0 ? 70.0 : 60.0)*power
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[punt] id",id,"charge",charge,"power",power,"kick",kick,"from",pose[0]) }
      loose.strike(set,id,pose[0],v.vadd(v.vscale(f,kick),[0.0,5.0+3.0*e,0.0]))
      d["carry"]=0 d["punt_flash"]=0.16+0.12*e d["punt_end"]=pose[0]
   } elif grab {
      if old!=id || !d.contains("orientation") {
         d["orientation"]=pose[1] d["reach_goal"]=2.35 d["reach_now"]=2.35
      }
      def f64 h=low(0.05,high(0.0,dt))
      def f64 now=float(d["reach_now"]),goal=low(6.5,high(1.1,float(d["reach_goal"])))
      d["reach_now"]=now+(goal-now)*h*16.0/(1.0+h*16.0)
      mut f64 dist=float(d["reach_now"])
      def spin=sim.get("prop_spin",[])
      if spin.len==3 {
         def right=d.get("right",[1.0,0.0,0.0])
         def yaw=_turn(d["orientation"],v.vcross(right,f),float(spin[0])*0.006)
         def pitch=_turn(yaw,right,float(spin[1])*0.006)
         d["orientation"]=qnorm(_turn(pitch,f,float(spin[2])*h*2.35))
      }
      ;; Third person: the eye is the camera boom metres behind the body,
      ;; so the hold point hangs off the chest, not the camera.
      def bool body_view=!b.get("first_person",true)
      def base=body_view ? [b["x"],float(b["y"])+1.35,b["z"]] : eye
      if cast.sphere(q,tree,base[0],base[1],base[2],f[0]*dist,f[1]*dist,f[2]*dist,0.51) { dist*=cast.fraction(q) }
      if dist<(body_view ? 0.6 : 0.8) { d["carry"]=0 return }
      loose.guide(set,id,v.vmad(base,f,dist),dt,d["orientation"])
      d["carry"]=id
   } else { d["carry"]=0 }
}
