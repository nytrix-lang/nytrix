;; Loot crates and the vault key. A crate opens with F (the pad's X) from
;; within 1.6 m: the lid swings back and it pays out credits, ammunition,
;; a grenade or a short power-up. The key crate holds the vault key the
;; first time; the vault door in the course hall (doors.ny, lock 1) opens
;; only for a player who carries it. Inside waits the vault crate, which
;; pays far more. Crates fill again after REFILL seconds.
module core.os.render.viewer.engine.world.range.vault(crates,update,open_near,block,draw,KEY)
use core
use core.os.render.viewer.engine.world.ground.island as island
use core.math (sin,cos,abs,sqrt)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.parts.boxes as boxes
use core.common as cmn

def f64 REFILL=90.0
def f64 REACH=1.6
def f64 WIDTH=0.82
def f64 DEPTH=0.70
def f64 HEIGHT=0.49
def f64 LID=0.11

;; Crate kinds: an ordinary crate, the one with the key, the vault crate.
def f64 PLAIN=0.0
def f64 KEY=1.0
def f64 GOLD=2.0

;; [x, floor y, z, yaw degrees, kind], all floats. Filled on first use (a
;; module list literal can read back empty on the AOT route).
mut list _crates=[]

fn crates() list {
   "Every crate as [x, floor y, z, yaw, kind]."
   ;; In Training and on the climbing course: lab only.
   if !island.halls() { return [] }
   if _crates.len==0 {
      def f64 course=0.1,hall=0.1
      _crates=[[48.0,hall,14.2,0.0,KEY],[52.0,hall,9.0,90.0,PLAIN],[44.5,course,-47.0,30.0,PLAIN],
         [44.0,hall,9.6,180.0,GOLD]]
   }
   _crates
}

fn _state(dict d) list {
   ;; Per crate: seconds until it is full again (0 = closed and full).
   if !d.contains("crate_wait") {
      mut list t=[]
      for c in crates() { t=t.append(0.0) }
      d["crate_wait"]=t
   }
   d["crate_wait"]
}

fn update(dict d,f64 dt) {
   "Run the refill timers."
   ;; NY_VAULT_KEY=1 starts with the key (for testing the vault).
   if !d.contains("vault_key") { d["vault_key"]=cmn.env_truthy("NY_VAULT_KEY") }
   def list wait=_state(d)
   for i in range(wait.len) { if float(wait[i])>0.0 { wait[i]=high(0.0,float(wait[i])-dt) } }
}

fn _near(dict d,dict b) int {
   def all=crates()
   def list wait=_state(d)
   mut int best= -1
   mut f64 dist=REACH*REACH
   for i in range(all.len) {
      def c=all[i]
      def f64 dx=float(b["x"])-float(c[0]),dz=float(b["z"])-float(c[2]),dy=float(b["y"])-0.18-float(c[1])
      def f64 r=dx*dx+dz*dz
      if r<dist && abs(dy)<1.0 && float(wait[i])<=0.0 { dist=r best=i }
   }
   best
}

fn _say(dict d,str text) {
   d["post_msg"]=text
   d["post_msg_time"]=2.2
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[crate]",text) }
}

fn open_near(dict d,dict b) bool {
   "Open the crate in reach, if any, and pay it out. True when one opened (the F press is used up)."
   def int i=_near(d,b)
   if i<0 { return false }
   def c=crates()[i]
   def f64 kind=float(c[4])
   def list wait=_state(d)
   wait[i]=REFILL
   d["crates_opened"]=int(d.get("crates_opened",0))+1
   ;; Each lid retains its own payout until refill, even if a second crate opens.
   if !d.contains("crate_rewards") {
      mut list fresh=[]
      for crate in crates() { fresh=fresh.append(-1) }
      d["crate_rewards"]=fresh
   }
   def list rewards=d["crate_rewards"]
   ;; The key comes once; after that its crate is an ordinary one.
   if kind==KEY && !d.get("vault_key",false) {
      rewards[i]=5
      d["vault_key"]=true
      _say(d,"Vault key. The vault is in the course hall")
      return true
   }
   ;; A roll from the crate count and the clock: no two in a row alike.
   def int roll=(int(d.get("crates_opened",0))*7+int(float(d.get("lab_time",0.0))*13.0))%5
   def bool gold=kind==GOLD
   rewards[i]=gold ? 6 : roll
   if roll==0 || gold {
      def int gain=gold ? 120 : 25+roll*5+int(float(d.get("lab_time",0.0)))%20
      d["credits"]=int(d.get("credits",0))+gain
      if !gold { _say(d,"+"+to_str(gain)+" credits") return true }
   }
   if roll==1 || gold {
      for t in d.get("tools",[]) { t["rounds"]=t["capacity"] }
      if !gold { _say(d,"Magazines filled") return true }
   }
   if roll==2 || gold {
      d["nades"]=int(d.get("nades",0))+1
      if !gold { _say(d,"+1 frag grenade") return true }
   }
   if roll==3 || gold {
      d["power"]=10.0
      if !gold { _say(d,"Power: rounds hit harder for 10 s") return true }
   }
   if gold {
      d["armour"]=15.0
      _say(d,"Vault crate: +120 credits, full magazines, a grenade, power and armour")
      return true
   }
   d["armour"]=15.0
   _say(d,"Armour: harm halved for 15 s")
   true
}

fn block(dict b) {
   "Resolve the walker against the rotated shell, including its lid overhang."
   def f64 hx=(WIDTH+0.035)*0.5,hz=(DEPTH+0.035)*0.5,radius=0.21
   for c in crates() {
      def f64 dx=float(b["x"])-float(c[0]),dz=float(b["z"])-float(c[2]),dy=float(b["y"])-0.18-float(c[1])
      if dy>HEIGHT+LID+0.013 || dy< -0.5 || abs(dx)>0.8 || abs(dz)>0.8 { continue }
      def f64 a=float(c[3])*0.017453292519943295,co=cos(a),si=sin(a)
      def f64 x=co*dx+si*dz,z=co*dz-si*dx
      mut f64 u=x-low(hx,high(-hx,x)),v=z-low(hz,high(-hz,z))
      def f64 r2=u*u+v*v
      if r2>=radius*radius { continue }
      mut f64 push=radius
      if r2>1e-12 {
         def f64 r=sqrt(r2)
         u/=r v/=r push-=r
      } elif hx-abs(x)<hz-abs(z) {
         ;; A spawn inside the shell exits through the nearest face.
         u=x<0.0 ? -1.0 : 1.0 v=0.0 push+=hx-abs(x)
      } else {
         u=0.0 v=z<0.0 ? -1.0 : 1.0 push+=hz-abs(z)
      }
      def f64 nx=co*u-si*v,nz=si*u+co*v
      b["x"]=float(b["x"])+push*nx b["z"]=float(b["z"])+push*nz
      def f64 into=float(b["vx"])*nx+float(b["vz"])*nz
      if into<0.0 { b["vx"]=float(b["vx"])-into*nx b["vz"]=float(b["vz"])-into*nz }
   }
}

fn _crate_at(list o,list r,list u,list f,f64 x,f64 y,f64 z) list {
   "A point x along r, y along u and z along f from o."
   [float(o[0])+float(r[0])*x+float(u[0])*y+float(f[0])*z,
      float(o[1])+float(r[1])*x+float(u[1])*y+float(f[1])*z,
      float(o[2])+float(r[2])*x+float(u[2])*y+float(f[2])*z]
}

fn _lid_frame(list o,list ahead,f64 h,f64 dep,f64 lt,f64 tilt) list {
   "Centre, up and ahead for a lid rotating about its rear-bottom hinge."
   def f64 back=dep*0.5,s=sin(tilt),c=cos(tilt)
   def f64 cy=float(o[1])+h+0.013+c*lt*0.5+s*back
   def f64 off=-back+c*back-s*lt*0.5
   def list lo=[float(o[0])+float(ahead[0])*off,cy,float(o[2])+float(ahead[2])*off]
   def list lid_up=[-float(ahead[0])*s,c,-float(ahead[2])*s]
   def list lid_ahead=[float(ahead[0])*c,s,float(ahead[2])*c]
   [lo,lid_up,lid_ahead]
}

;; Rising pickup in the well. Use the actual award decided at open time,
;; even if another frame has advanced the clock or changed the balance.
fn _reward(int kind,f64 age,list o,list r,list u,list f) {
   if age<0.24 || age>=1.55 { return }
   def f64 t=low(1.0,(age-0.24)/0.55),fade=low(1.0,(1.55-age)/0.27)
   def f64 k=fade*fade*(3.0-2.0*fade)
   def f64 y=0.402+0.32*t*t*(3.0-2.0*t)+0.085*(1.0-k)
   def list gold=[1.0,0.72,0.20,1.0],ink=[0.12,0.18,0.24,1.0]
   if kind==5 {
      ;; Vault key with a hollow bow, stem and two teeth.
      for side in [-1.0,1.0] {
         solid.box_material(_crate_at(o,r,u,f,-0.09*k,y,side*0.058*k),r,u,f,0.14*k,0.035*k,0.024*k,gold,5,0.34)
         solid.box_material(_crate_at(o,r,u,f,(-0.09+side*0.058)*k,y,0.0),r,u,f,0.024*k,0.035*k,0.10*k,gold,5,0.34)
         solid.box_material(_crate_at(o,r,u,f,(0.103+side*0.025)*k,y,0.027*k),r,u,f,0.024*k,0.035*k,0.054*k,gold,5,0.34)
      }
      solid.box_material(_crate_at(o,r,u,f,0.06*k,y,0.0),r,u,f,0.17*k,0.035*k,0.035*k,gold,5,0.34)
   } elif kind==0 || kind==6 {
      for i in range(kind==6 ? 4 : 2) {
         solid.box_material(_crate_at(o,r,u,f,float(i%2)*0.012*k,y+float(i)*0.027*k,0.0),r,u,f,0.20*k,0.023*k,0.10*k,gold,5,0.34)
      }
   } else {
      def list band=[[0.0,0.0,0.0,1.0],gold,[0.58,0.76,0.28,1.0],[1.0,0.36,0.14,1.0],[0.22,0.77,0.94,1.0]]
      solid.box_material(_crate_at(o,r,u,f,0.0,y,0.0),r,u,f,0.22*k,0.08*k,0.13*k,ink,5,0.6)
      solid.box_material(_crate_at(o,r,u,f,0.0,y,0.0),r,u,f,0.053*k,0.085*k,0.135*k,band[kind],5,0.48)
   }
}

fn draw(dict d,f64 now,list up,dict shadow_eye={}) {
   "The loot cases, closed or with the lid swung back."
   def all=crates()
   def list wait=_state(d)
   for i in range(all.len) {
      def c=all[i]
      if shadow_eye.len>0 {
         def f64 dx=float(c[0])-float(shadow_eye.get("x",0.0)),dz=float(c[2])-float(shadow_eye.get("z",0.0))
         if dx*dx+dz*dz>28.0*28.0 { continue }
      }
      def f64 a=float(c[3])*0.017453292519943295
      def list right=[cos(a),0.0,sin(a)],ahead=[-sin(a),0.0,cos(a)]
      def f64 x=float(c[0]),y=float(c[1]),z=float(c[2]),kind=float(c[4])
      def list o=[x,y,z]
      def f64 left=float(wait[i])
      def f64 travel=left<=0.0 ? 0.0 : low(1.0,low(left/0.55,(REFILL-left)/0.45))
      def f64 share=travel*travel*(3.0-2.0*travel)
      def f64 w=WIDTH,dep=DEPTH,h=HEIGHT,lt=LID,deck=h-0.15
      def int payout=left>0.0 && d.contains("crate_rewards") ? int(d["crate_rewards"][i]) : -1
      def bool bright=kind==GOLD || (kind==KEY && (!d.get("vault_key",false) || payout==5))
      ;; The crate rebuilds only when its lid moves or its colours change.
      def list key=[x,y,z,a,kind,bright,share,up]
      def str run="vault"+to_str(i)
      if !solid.replay(run,key) {
         solid.reserve(9000)
         def int started=solid.mark()
         ;; The same hard case as the loose boxes, with its lid free. Gold
         ;; trim marks the key and vault chests.
         def list frame=_lid_frame(o,ahead,h,dep,lt,share*1.72)
         def list lo=frame[0],lid_up=frame[1],lid_ahead=frame[2]
         def str base=bright ? "chest gold" : "chest",lid=base+" lid"
         if !solid.stored(base) {
            def int from=solid.mark()
            boxes.case_base(w*0.5,dep*0.5,h,0.56,deck,bright)
            solid.store(base,from)
         }
         if !solid.stored(lid) {
            def int from=solid.mark()
            boxes.case_lid(w*0.5,dep*0.5,-lt*0.5-0.010,lt*0.5,0.56,bright)
            solid.store(lid,from)
         }
         solid.place(base,o,right,up,ahead)
         solid.place(lid,lo,right,lid_up,lid_ahead)
         for side in [-1.0,1.0] {
            solid.bevel_material(_crate_at(o,right,up,ahead,float(side)*w*0.30,h+0.002,-dep*0.5),right,up,ahead,0.110,0.036,0.030,0.008,boxes.RUBBER,6,0.50)
         }
         ;; Lightweight exterior lid stays retain a believable connection.
         if share>0.08 {
            for side in [-1.0,1.0] {
               def list foot=_crate_at(o,right,up,ahead,side*(w*0.5-0.045),h-0.030,-dep*0.24)
               def list tip=_crate_at(lo,right,lid_up,lid_ahead,side*(w*0.5-0.045),-lt*0.40,0.02)
               solid.line_material(foot,tip,boxes.STEEL,0.012,6,0.36)
            }
         }
         solid.keep(run,key,started)
      }
      if shadow_eye.len>0 { continue }
      if payout>=0 {
         _reward(payout,REFILL-left,o,right,up,ahead)
      }
      ;; A single small status indicator remains flush with the front latch.
      if left<=0.0 {
         def f64 pulse=0.87+0.13*sin(now*2.7+float(i))
         def list signal=kind==GOLD || (kind==KEY && !d.get("vault_key",false)) ?
         [pulse,pulse*0.68,0.20,1.0] : [0.27,pulse*0.72,pulse,1.0]
         solid.box(_crate_at(o,right,up,ahead,0.0,h-0.019,dep*0.5-0.026),
            right,up,ahead,0.110,0.012,0.006,signal)
      }
   }
}
