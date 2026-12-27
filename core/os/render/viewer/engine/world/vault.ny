;; Loot crates and the vault key. A crate opens with F (the pad's X) from
;; within 1.6 m: the lid swings back and it pays out credits, ammunition,
;; a grenade or a short power-up. The key crate holds the vault key the
;; first time; the vault door in the course hall (doors.ny, lock 1) opens
;; only for a player who carries it. Inside waits the vault crate, which
;; pays far more. Crates fill again after REFILL seconds.
module core.os.render.viewer.engine.world.vault(crates,update,open_near,block,draw,KEY)
use core
use core.os.render.viewer.engine.world.island as island
use core.math (sin,cos,abs,sqrt)
use core.math.physics.bvh (low,high)
use core.os.render.viewer.engine.world.solid as solid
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
   ;; In the training hall and the course hall: lab only.
   if !island.halls() { return [] }
   if _crates.len==0 {
      def f64 course=0.1,hall=0.1
      _crates=[[48.0,hall,14.2,0.0,KEY],[64.0,hall,-2.0,90.0,PLAIN],[90.0,course,2.0,30.0,PLAIN],
         [91.5,course,15.6,180.0,GOLD]]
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

fn _lid_top(list o,list r,list u,list f,f64 x0,f64 x1,f64 z0,f64 z1,f64 y,list paint) {
   "One flat section of the lid around its recessed handle."
   solid.quad_material(_crate_at(o,r,u,f,x0,y,z0),_crate_at(o,r,u,f,x0,y,z1),
      _crate_at(o,r,u,f,x1,y,z1),_crate_at(o,r,u,f,x1,y,z0),paint,5,0.55,
      [x0,z0],[x0,z1],[x1,z1],[x1,z0])
}

fn _lid_crown(list o,list r,list u,list f,f64 w,f64 dep,f64 bottom,
   list orange,list shadow,list metal,list recess) {
   "A broad chamfered top and one sunken handhold, as in the source OBJ."
   def f64 bw=w*0.5,bd=dep*0.5,tw=bw-0.028,td=bd-0.028
   def f64 ix=w*0.205,iz=dep*0.17,top=bottom+0.025,well=bottom+0.008
   def b0=_crate_at(o,r,u,f,-bw,bottom,-bd),b1=_crate_at(o,r,u,f,bw,bottom,-bd)
   def b2=_crate_at(o,r,u,f,bw,bottom,bd),b3=_crate_at(o,r,u,f,-bw,bottom,bd)
   def t0=_crate_at(o,r,u,f,-tw,top,-td),t1=_crate_at(o,r,u,f,tw,top,-td)
   def t2=_crate_at(o,r,u,f,tw,top,td),t3=_crate_at(o,r,u,f,-tw,top,td)
   solid.quad_material(b0,t0,t1,b1,shadow,5,0.57,[0.0,0.0],[0.0,0.025],[w,0.025],[w,0.0])
   solid.quad_material(b1,t1,t2,b2,shadow,5,0.57,[0.0,0.0],[0.0,0.025],[dep,0.025],[dep,0.0])
   solid.quad_material(b2,t2,t3,b3,shadow,5,0.57,[0.0,0.0],[0.0,0.025],[w,0.025],[w,0.0])
   solid.quad_material(b3,t3,t0,b0,shadow,5,0.57,[0.0,0.0],[0.0,0.025],[dep,0.025],[dep,0.0])
   _lid_top(o,r,u,f,-tw,-ix,-td,td,top,orange)
   _lid_top(o,r,u,f,ix,tw,-td,td,top,orange)
   _lid_top(o,r,u,f,-ix,ix,-td,-iz,top,orange)
   _lid_top(o,r,u,f,-ix,ix,iz,td,top,orange)
   ;; Four pocket walls and a dark metal floor give the handle real depth.
   def a0=_crate_at(o,r,u,f,-ix,top,-iz),a1=_crate_at(o,r,u,f,ix,top,-iz)
   def a2=_crate_at(o,r,u,f,ix,top,iz),a3=_crate_at(o,r,u,f,-ix,top,iz)
   def d0=_crate_at(o,r,u,f,-ix,well,-iz),d1=_crate_at(o,r,u,f,ix,well,-iz)
   def d2=_crate_at(o,r,u,f,ix,well,iz),d3=_crate_at(o,r,u,f,-ix,well,iz)
   solid.quad_material(a0,a1,d1,d0,shadow,5,0.62,[0.0,0.0],[w,0.0],[w,0.025],[0.0,0.025])
   solid.quad_material(a1,a2,d2,d1,shadow,5,0.62,[0.0,0.0],[dep,0.0],[dep,0.025],[0.0,0.025])
   solid.quad_material(a2,a3,d3,d2,shadow,5,0.62,[0.0,0.0],[w,0.0],[w,0.025],[0.0,0.025])
   solid.quad_material(a3,a0,d0,d3,shadow,5,0.62,[0.0,0.0],[dep,0.0],[dep,0.025],[0.0,0.025])
   solid.quad_material(d0,d3,d2,d1,recess,6,0.72,[0.0,0.0],[0.0,dep],[w,dep],[w,0.0])
   ;; Only two short catches in the pocket, rather than a top grille.
   for side in [-1.0,1.0] {
      solid.box_material(_crate_at(o,r,u,f,side*ix*0.68,well+0.008,0.0),
         r,u,f,0.028,0.012,iz*0.55,metal,6,0.38)
   }
}

fn _face_diamond(list o,list r,list u,list f,f64 y,f64 face,
   f64 half_w,f64 half_h,list paint,list recess) {
   "The source crate has one low-poly diamond insert per broad face."
   def a=_crate_at(o,r,u,f,-half_w,y,face)
   def b=_crate_at(o,r,u,f,0.0,y-half_h,face)
   def c=_crate_at(o,r,u,f,half_w,y,face)
   def d=_crate_at(o,r,u,f,0.0,y+half_h,face)
   solid.quad_material(a,b,c,d,paint,5,0.61,
      [0.0,half_h],[half_w,0.0],[2.0*half_w,half_h],[half_w,2.0*half_h])
   def f64 w=half_w*0.57,h=half_h*0.57
   solid.quad_material(_crate_at(o,r,u,f,-w,y,face+0.003),
      _crate_at(o,r,u,f,0.0,y-h,face+0.003),
      _crate_at(o,r,u,f,w,y,face+0.003),
      _crate_at(o,r,u,f,0.0,y+h,face+0.003),recess,6,0.73,
      [0.0,h],[w,0.0],[2.0*w,h],[w,2.0*h])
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
   "Compact two-tone supply crates, following the closed/open OBJ silhouette."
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
         def int started=solid.mark()
         ;; All four crates use the same near-square OBJ proportions. Key and
         ;; vault types are distinguished by a restrained palette, not extra parts.
         mut list body=[0.21,0.38,0.55,1.0]
         mut list body_trim=[0.33,0.50,0.65,1.0]
         mut list orange=[0.83,0.38,0.14,1.0]
         mut list edge=[0.67,0.27,0.09,1.0]
         if kind==GOLD {
            body=[0.24,0.27,0.32,1.0]
            body_trim=[0.38,0.40,0.45,1.0]
         }
         if bright {
            orange=[0.83,0.64,0.28,1.0]
            edge=[0.64,0.44,0.12,1.0]
         }
         def list steel=[0.49,0.54,0.58,1.0]
         def list dark=[0.08,0.10,0.14,1.0]
         def list lining=[0.12,0.15,0.19,1.0]
         ;; Flat plinth and broad blue box. Four walls leave a real open well,
         ;; with a single quiet seam where they meet the solid lower half.
         solid.box_material(_crate_at(o,right,up,ahead,0.0,0.023,0.0),
            right,up,ahead,w+0.024,0.046,dep+0.024,dark,6,0.69)
         solid.box_material(_crate_at(o,right,up,ahead,0.0,(0.046+deck)*0.5,0.0),
            right,up,ahead,w,deck-0.046,dep,body,5,0.64)
         for side in [-1.0,1.0] {
            solid.box_material(_crate_at(o,right,up,ahead,0.0,(deck+h)*0.5,side*(dep*0.5-0.035)),
               right,up,ahead,w,h-deck,0.070,body,5,0.64)
            solid.box_material(_crate_at(o,right,up,ahead,side*(w*0.5-0.035),(deck+h)*0.5,0.0),
               right,up,ahead,0.070,h-deck,dep-0.14,body,5,0.64)
         }
         solid.box_material(_crate_at(o,right,up,ahead,0.0,deck+0.002,0.0),
            right,up,ahead,w-0.15,0.006,dep-0.15,lining,7,0.96)
         ;; Narrow safety stripe around the plinth. The open lid keeps
         ;; its colour until the shell resets for the next pickup.
         solid.box_material(_crate_at(o,right,up,ahead,0.0,0.068,0.0),
            right,up,ahead,w+0.012,0.023,dep+0.012,orange,5,0.53)
         ;; Thin black seal atop the rim; the closed lid sits directly on it.
         for side in [-1.0,1.0] {
            solid.box_material(_crate_at(o,right,up,ahead,0.0,h+0.004,side*(dep*0.5-0.029)),
               right,up,ahead,w-0.06,0.010,0.045,dark,7,0.97)
            solid.box_material(_crate_at(o,right,up,ahead,side*(w*0.5-0.029),h+0.004,0.0),
               right,up,ahead,0.045,0.010,dep-0.12,dark,7,0.97)
         }
         ;; One recessed, faceted inset on each broad face replaces the noisy
         ;; double vents and their repeated slats/bolts.
         for side in [-1.0,1.0] {
            solid.box_material(_crate_at(o,right,up,ahead,0.0,0.247,side*(dep*0.5+0.004)),
               right,up,ahead,w*0.43,0.205,0.009,dark,6,0.72)
            def list face_r=[float(right[0])*side,0.0,float(right[2])*side]
            def list face_f=[float(ahead[0])*side,0.0,float(ahead[2])*side]
            _face_diamond(o,face_r,up,face_f,0.247,dep*0.5+0.010,
               w*0.13,0.080,body_trim,dark)
            ;; Short ends have a small single inset and a central metal accent.
            solid.box_material(_crate_at(o,right,up,ahead,side*(w*0.5+0.004),0.252,0.0),
               right,up,ahead,0.009,0.175,dep*0.34,dark,6,0.73)
            solid.box_material(_crate_at(o,right,up,ahead,side*(w*0.5+0.010),0.252,0.0),
               right,up,ahead,0.009,0.105,dep*0.16,body_trim,5,0.60)
         }
         ;; Two modest vertical grab bars on the front, as on the closed OBJ.
         for side in [-1.0,1.0] {
            solid.box_material(_crate_at(o,right,up,ahead,side*w*0.35,0.265,dep*0.5+0.017),
               right,up,ahead,0.022,0.195,0.024,steel,6,0.37)
            for sy in [0.166,0.363] {
               solid.box_material(_crate_at(o,right,up,ahead,side*w*0.35,sy,dep*0.5+0.014),
                  right,up,ahead,0.036,0.026,0.027,dark,6,0.63)
            }
         }
         ;; Compact back hinges and one latch, with no external corner armour.
         for side in [-1.0,1.0] {
            solid.box_material(_crate_at(o,right,up,ahead,side*w*0.31,h+0.012,-dep*0.5-0.030),
               right,up,ahead,0.095,0.052,0.065,steel,6,0.42)
         }
         solid.box_material(_crate_at(o,right,up,ahead,0.0,h-0.024,dep*0.5+0.027),
            right,up,ahead,0.102,0.094,0.032,steel,6,0.43)
         ;; A lid pivots about the back edge at a fixed point: no floating gap
         ;; between the hinge blocks and the moving shell at high tilt.
         def list frame=_lid_frame(o,ahead,h,dep,lt,share*1.72)
         def list lo=frame[0],lid_up=frame[1],lid_ahead=frame[2]
         solid.box_material(lo,right,lid_up,lid_ahead,w+0.035,lt,dep+0.035,orange,5,0.56)
         _lid_crown(lo,right,lid_up,lid_ahead,w+0.01,dep+0.01,lt*0.5+0.002,
            orange,edge,steel,dark)
         ;; One moving latch tongue. Its lower edge touches the fixed housing.
         solid.box_material(_crate_at(lo,right,lid_up,lid_ahead,0.0,-lt*0.27,dep*0.5+0.031),
            right,lid_up,lid_ahead,0.068,lt*0.55,0.035,steel,6,0.39)
         ;; Matte inner panel with two structural strips, rather than a large
         ;; luminous lattice. Both face the player when the lid swings open.
         solid.box_material(_crate_at(lo,right,lid_up,lid_ahead,0.0,-lt*0.5-0.006,0.0),
            right,lid_up,lid_ahead,w*0.78,0.009,dep*0.72,dark,7,0.96)
         for side in [-1.0,1.0] {
            solid.box_material(_crate_at(lo,right,lid_up,lid_ahead,0.0,-lt*0.5-0.012,side*dep*0.23),
               right,lid_up,lid_ahead,w*0.61,0.009,0.018,edge,5,0.63)
         }
         ;; Lightweight exterior lid stays retain a believable connection.
         if share>0.08 {
            for side in [-1.0,1.0] {
               def list foot=_crate_at(o,right,up,ahead,side*(w*0.5+0.021),h-0.105,-dep*0.30)
               def list tip=_crate_at(lo,right,lid_up,lid_ahead,side*(w*0.5+0.021),-lt*0.15,0.02)
               solid.line_material(foot,tip,steel,0.015,6,0.36)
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
         solid.box(_crate_at(o,right,up,ahead,0.0,h-0.009,dep*0.5+0.046),
            right,up,ahead,0.017,0.017,0.005,signal)
      }
   }
}
