;; Sliding doors. A panel covers a doorway in the map and slides aside
;; while the player is within OPEN_AT metres, then closes after them.
;; Closed or part open, the panel blocks the walker (training calls block
;; once a frame, as for targets). The map builds the wall and its gap
;; (design._firing); this module owns the panels and draws them.
module core.os.render.viewer.engine.world.parts.doors(all,update,block,panels,ray,keypad_near,try_code,CODE)
use core
use core.os.render.viewer.engine.world.ground.island as island
use core.math (abs)
use core.math.physics.bvh (low,high)

def f64 OPEN_AT=2.4
def f64 SPEED=1.8

;; [face, centre, width, floor, height, slide sign, along x, lock]. A wall
;; along z has its face at x and the panel slides along z; with along x set
;; (1.0) the face is at z and it slides along x. Lock 1.0 opens only for a
;; player carrying the vault key (vault.ny); lock 2.0 has a keypad that
;; takes CODE (ui/keypad.ny), written on the vault's back wall.
def str CODE="4172"
mut list _doors=[]

fn all() list {
   "Every door as [face, centre, width, floor y, height, slide sign, along x, lock]."
   ;; Range keypad, vault and unlocked range exit. Lab only.
   if !island.halls() { return [] }
   if _doors.len==0 {
      _doors=[[66.17,31.5,1.12,0.1,2.2,1.0,0.0,2.0],
         [5.83,44.05,1.12,0.1,2.2,1.0,1.0,1.0],
         [43.67,31.5,1.12,0.1,2.2,1.0,0.0,0.0]]
   }
   _doors
}

fn update(dict d,dict b,f64 dt) {
   "Open each door toward a nearby player and close it once they leave."
   def list doors=all()
   if !d.contains("door_open") { mut list o=[] for x in doors { o=o.append(0.0) } d["door_open"]=o }
   ;; One "told" flag per door: with a shared flag the far door cleared it
   ;; every frame, so the near one re-announced (and rattled) each frame.
   if !is_list(d.get("door_told",0)) { mut list t=[] for x in doors { t=t.append(false) } d["door_told"]=t }
   mut list open=d["door_open"]
   mut list told=d["door_told"]
   while open.len<doors.len { open=open.append(0.0) }
   while told.len<doors.len { told=told.append(false) }
   d["door_open"]=open d["door_told"]=told
   def f64 bx=float(b["x"]),bz=float(b["z"])
   d["keypad_near"]= -1
   mut int i=0
   while i<doors.len {
      def c=doors[i]
      def bool ax=float(c[6])>0.5
      def f64 dx=ax ? bx-float(c[1]) : bx-float(c[0]),dz=ax ? bz-float(c[0]) : bz-float(c[1])
      mut bool near=dx*dx+dz*dz<OPEN_AT*OPEN_AT && abs(float(b["y"])-0.18-float(c[3]))<2.0
      if near && float(c[7])>0.5 && float(c[7])<1.5 && !d.get("vault_key",false) {
         near=false
         ;; Say it once per approach, not every frame.
         if !told[i] {
            d["post_msg"]="Locked. The vault key is in the gold-lidded crate by the climb lane"
            d["post_msg_time"]=2.2
            told[i]=true
            d["door_rattles"]=int(d.get("door_rattles",0))+1
         }
      } elif near && float(c[7])>1.5 && !d.get("door_code",false) {
         near=false
         d["keypad_near"]=i
         if !told[i] {
            d["post_msg"]="Keypad. Press F (pad: X) to enter the code"
            d["post_msg_time"]=2.2
            told[i]=true
            d["door_rattles"]=int(d.get("door_rattles",0))+1
         }
      } elif dx*dx+dz*dz>(OPEN_AT+1.0)*(OPEN_AT+1.0) && float(c[7])>0.5 { told[i]=false }
      def f64 now=float(open[i])
      open[i]=near ? low(1.0,now+SPEED*dt) : high(0.0,now-SPEED*dt)
      i+=1
   }
}

;; Centre and size of each panel: [x, y, z, size along x, height, size along z].
fn panels(dict d) list {
   "Panel boxes where the doors are now."
   def list doors=all()
   def list open=d.get("door_open",[])
   mut list out=[]
   mut int i=0
   while i<doors.len {
      def c=doors[i]
      def f64 share=open.len>i ? float(open[i]) : 0.0
      def f64 ease=share*share*(3.0-2.0*share)
      def f64 w=float(c[2]),slide=float(c[5])*w*0.96*ease
      if float(c[6])>0.5 { out=out.append([float(c[1])+slide,float(c[3])+float(c[4])*0.5,float(c[0]),w,float(c[4]),0.06]) }
      else { out=out.append([float(c[0]),float(c[3])+float(c[4])*0.5,float(c[1])+slide,0.06,float(c[4]),w]) }
      i+=1
   }
   out
}

fn block(dict d,dict b) {
   "Keep the walker out of the panels."
   def f64 r=0.21
   for p in panels(d) {
      def f64 px=float(p[0]),pz=float(p[2]),half_t=float(p[3])*0.5,half_w=float(p[5])*0.5
      def f64 dx=float(b["x"])-px,dz=float(b["z"])-pz
      def f64 foot=float(b["y"])-0.18
      if foot>float(p[1])+float(p[4])*0.5 || foot<float(p[1])-float(p[4])*0.5-1.0 { continue }
      def f64 ox=r+half_t-abs(dx),oz=r+half_w-abs(dz)
      if ox<=0.0 || oz<=0.0 { continue }
      if ox<oz {
         def f64 sx=dx<0.0 ? -1.0 : 1.0
         b["x"]=px+sx*(r+half_t)
         if float(b["vx"])*sx<0.0 { b["vx"]=0.0 }
      } else {
         def f64 sz=dz<0.0 ? -1.0 : 1.0
         b["z"]=pz+sz*(r+half_w)
         if float(b["vz"])*sz<0.0 { b["vz"]=0.0 }
      }
   }
}

fn ray(dict d,list start,list dir,f64 limit,f64 radius=0.0) list {
   "The nearest panel face along a ray before `limit`: [distance, outward normal], or [limit, []]."
   mut f64 best=limit
   mut list normal=[]
   for p in panels(d) {
      def list half=[float(p[3])*0.5,float(p[4])*0.5,float(p[5])*0.5]
      def list c=[float(p[0]),float(p[1]),float(p[2])]
      mut f64 near= -1.0e9,far=1.0e9
      mut int face= -1
      mut f64 side=1.0
      mut bool miss=false
      for k in range(3) {
         def f64 o=float(start[k])-float(c[k]),v=float(dir[k]),h=float(half[k])+radius
         if abs(v)<1e-9 {
            if abs(o)>h { miss=true }
         } else {
            def f64 a=(-h-o)/v,b=(h-o)/v
            def f64 lo=low(a,b),hi=high(a,b)
            if lo>near { near=lo face=k side=v>0.0 ? -1.0 : 1.0 }
            if hi<far { far=hi }
         }
      }
      if miss || near>far || near<0.0 || near>=best || face<0 { continue }
      best=near
      normal=[face==0 ? side : 0.0,face==1 ? side : 0.0,face==2 ? side : 0.0]
   }
   [best,normal]
}

fn keypad_near(dict d) int {
   "The keypad door the player stands at, still locked, or -1."
   int(d.get("keypad_near",-1))
}

fn try_code(dict d,str code) bool {
   "Unlock the keypad doors when the code is right."
   if code!=CODE { return false }
   d["door_code"]=true
   d["post_msg"]="Code accepted"
   d["post_msg_time"]=1.6
   true
}
