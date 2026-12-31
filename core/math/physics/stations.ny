;; Lab stations: small named scenarios that each isolate one behaviour of
;; the stage solver, on a flat floor, with a pass/fail verdict. The lab
;; scene has a station of the same name to walk up to; here they run
;; headless as takes (a recorded tape replayed exactly, its final state
;; checked against a stored fingerprint) and as a per-station bench.
;;
;;   stack     a 4-3-2-1 box pyramid stands and sleeps
;;   slide     boxes sliding to a stop travel v^2/(2 mu_k g)
;;   roll      a ball rolls on without hopping
;;   tumble    a spun box lands and lies flat on a face
;;   drop      balls of three restitutions bounce in order
;;   ccd       a fast pellet stops at a thin wall
;;   pendulum  a 1 m pendulum swings with period 2 pi sqrt(L/g)
;;   rope      a ten-link rope swings down without stretching
;;   ragdoll   a ten-box figure falls, holds together and settles
;;   float     a light crate floats half under, a heavy one sinks
;;   domino    a nudged first tile topples a row of ten
;;   seesaw    2 kg at 1 m balances 1 kg at 2 m on a pivot joint
;;   motor     a joint motor swings a door to 90 degrees and holds it
;;
;; Run this file to use them from the command line:
;;   ny core/math/physics/stations.ny list
;;   ny core/math/physics/stations.ny take [name ...] [--record]
;;   ny core/math/physics/stations.ny bench [name ...]
;;
;; take: records each station as a tape, judges its physical measure,
;; replays the tape tick for tick, then compares the final state's
;; fingerprint with etc/assets/dict/takes/<name>.take (--record writes it).
;; A take passes when the measure holds, the replay matches and the
;; fingerprint is unchanged. bench: solver ms per step and contacts.
module core.math.physics.stations(names,pending,build,release,tick,verdict,take,bench,STEPS)
use core
use core.math (abs,sqrt,sin,cos,atan2)
use core.math.physics.storage as st
use core.math.physics.solver as solver
use core.math.physics.joints as joints
use core.math.physics.replay as replay
use core.math.physics.buoyancy as water
use core.math.physics.bvh (read_f,write_f,low,high)
use core.os (file_read,file_write,file_exists,args)

;; Ten seconds at the solver's 60 Hz.
def int STEPS=600
def f64 H=0.016666666666666666

fn names() list { ["stack","slide","roll","tumble","drop","ccd","pendulum","rope","ragdoll","float","seesaw","motor","domino"] }

;; Built but not yet listed (none at the moment).
fn pending() list { [] }

;; ---------------------------------------------------------------- build
;; A station: {"name", "w", "bodies": handles, "pivots": [...], plus what
;; its verdict needs}. Every station stands on a kinematic floor slab
;; (friction 1, so a body's own friction sets the pair: sqrt(mu*1)).
fn _floor(ptr w) int { st.add_body(w,st.KINEMATIC,st.BOX,0.0,-0.5,0.0,60.0,0.5,60.0,1.0,1.0) }

fn _box(ptr w,f64 x,f64 y,f64 z,f64 hx,f64 hy,f64 hz,f64 mass=1.0,f64 mu=0.65,f64 bounce=0.0) int {
   st.add_body(w,st.DYNAMIC,st.BOX,x,y,z,hx,hy,hz,mass,mu,bounce)
}

fn _ball(ptr w,f64 x,f64 y,f64 z,f64 r,f64 mass=1.0,f64 mu=0.65,f64 bounce=0.0) int {
   st.add_body(w,st.DYNAMIC,st.SPHERE,x,y,z,r,r,r,mass,mu,bounce)
}

fn _row(ptr w,int h) int { st.resolve(w,h) }

fn _x(ptr w,int h) f64 { read_f(w,_row(w,h)) }

fn _y(ptr w,int h) f64 { read_f(w,_row(w,h)+1) }

fn _z(ptr w,int h) f64 { read_f(w,_row(w,h)+2) }

fn _speed(ptr w,int h) f64 {
   def int a=_row(w,h)
   def f64 vx=read_f(w,a+3),vy=read_f(w,a+4),vz=read_f(w,a+5)
   sqrt(vx*vx+vy*vy+vz*vz)
}

fn _gap(ptr w,int a,int b) f64 {
   def int p=_row(w,a),q=_row(w,b)
   def f64 dx=read_f(w,q)-read_f(w,p),dy=read_f(w,q+1)-read_f(w,p+1),dz=read_f(w,q+2)-read_f(w,p+2)
   sqrt(dx*dx+dy*dy+dz*dz)
}

fn build(str name) dict {
   "A fresh station world, or {} for an unknown name."
   def ptr w=st.create(32)
   if !w { return {} }
   _=_floor(w)
   mut dict s={"name":name,"w":w,"bodies":[],"tick":0}
   if name=="stack" {
      ;; Half-metre crates, rows of 4, 3, 2 and 1, each row on the joints below.
      mut list b=[]
      for row in range(4) {
         def int n=4-row
         for i in range(n) {
            def f64 x=(float(i)-float(n-1)*0.5)*0.51
            b=b.append(_box(w,x,0.25+0.5*float(row)+0.001*float(row),0.0,0.25,0.25,0.25,4.0,0.7))
         }
      }
      s["bodies"]=b
   } elif name=="slide" {
      ;; Pair friction sqrt(mu_box*1): 0.3 and 0.6 from 0.09 and 0.36.
      def int a=_box(w,0.0,0.25,-1.0,0.25,0.25,0.25,2.0,0.09)
      def int b=_box(w,0.0,0.25,1.0,0.25,0.25,0.25,2.0,0.36)
      s["bodies"]=[a,b] s["mu"]=[0.3,0.6] s["v"]=4.0 s["start"]=[0.0,0.0]
   } elif name=="roll" {
      def int a=_ball(w,0.0,0.3,0.0,0.3,3.0,0.8)
      s["bodies"]=[a]
   } elif name=="tumble" {
      def int a=_box(w,0.0,2.0,0.0,0.3,0.2,0.15,2.0,0.7)
      s["bodies"]=[a]
   } elif name=="drop" {
      s["bodies"]=[_ball(w,-1.0,2.0,0.0,0.2,1.0,0.6,0.0),_ball(w,0.0,2.0,0.0,0.2,1.0,0.6,0.5),_ball(w,1.0,2.0,0.0,0.2,1.0,0.6,0.9)]
      s["peak"]=[0.0,0.0,0.0] s["landed"]=[false,false,false]
   } elif name=="ccd" {
      def int wall=st.add_body(w,st.KINEMATIC,st.BOX,3.0,1.0,0.0,0.025,1.0,1.0,1.0,0.6)
      def int a=_ball(w,0.0,1.0,0.0,0.05,0.05,0.6)
      s["bodies"]=[a] s["wall"]=wall
   } elif name=="pendulum" {
      def int pin=st.add_body(w,st.KINEMATIC,st.SPHERE,0.0,3.0,0.0,0.02,0.02,0.02,1.0,0.0)
      ;; Released 10 degrees out, so the small-angle period holds to 0.2%.
      def f64 t=0.17453292519943295
      def int bob=_ball(w,sin(t),3.0-cos(t),0.0,0.05,1.0,0.0)
      _=joints.attach(w,pin,bob,joints.DISTANCE)
      s["bodies"]=[bob] s["pivots"]=[pin] s["crossings"]=[] s["side"]=1.0
   } elif name=="rope" {
      def int pin=st.add_body(w,st.KINEMATIC,st.SPHERE,0.0,6.0,0.0,0.02,0.02,0.02,1.0,0.0)
      mut list b=[]
      mut int prev=pin
      for i in range(10) {
         def int k=_ball(w,0.3*float(i+1),6.0,0.0,0.06,0.2,0.3)
         _=joints.attach(w,prev,k,joints.DISTANCE)
         b=b.append(k)
         prev=k
      }
      s["bodies"]=b s["pivots"]=[pin] s["stretch"]=0.0
   } elif name=="ragdoll" {
      ;; Pelvis, chest, head; thighs and shins; upper and lower arms.
      def f64 y=1.6
      def int pelvis=_box(w,0.0,y,0.0,0.16,0.10,0.10,8.0)
      def int chest=_box(w,0.0,y+0.32,0.0,0.18,0.16,0.11,12.0)
      def int head=_ball(w,0.0,y+0.62,0.0,0.11,4.0)
      mut list b=[pelvis,chest,head]
      mut list links=[[pelvis,chest],[chest,head]]
      for side in [-1.0,1.0] {
         def int thigh=_box(w,0.09*side,y-0.30,0.0,0.07,0.20,0.07,5.0)
         def int shin=_box(w,0.09*side,y-0.72,0.0,0.06,0.20,0.06,3.5)
         def int upper=_box(w,0.30*side,y+0.36,0.0,0.12,0.05,0.05,2.0)
         def int lower=_box(w,0.56*side,y+0.36,0.0,0.12,0.045,0.045,1.5)
         b=b.extend([thigh,shin,upper,lower])
         links=links.extend([[pelvis,thigh],[thigh,shin],[chest,upper],[upper,lower]])
      }
      for l in links { _=joints.attach(w,int(l[0]),int(l[1]),joints.BALL) }
      ;; Limbs pass through each other, as in the game's ragdoll
      ;; (ragdoll.ny: group 2, mask without group 2); the floor still holds.
      for h in b {
         def int a=_row(w,int(h))
         write_f(w,a+34,2.0) write_f(w,a+35,65533.0)
      }
      ;; A shove so it falls over instead of folding straight down.
      _=st.velocity(w,chest,1.2,0.0,0.4)
      mut list rest=[]
      for l in links { rest=rest.append(_gap(w,int(l[0]),int(l[1]))) }
      s["bodies"]=b s["links"]=links s["rest"]=rest s["stretch"]=0.0
   } elif name=="float" {
      ;; 0.5 m crates: 62.5 kg (density 500) and 250 kg (2000); water 1 m.
      s["bodies"]=[_box(w,-1.0,1.6,0.0,0.25,0.25,0.25,62.5,0.6),_box(w,1.0,1.6,0.0,0.25,0.25,0.25,250.0,0.6)]
      s["level"]=1.0
   } elif name=="domino" {
      ;; 0.1 x 0.8 x 0.4 m tiles, 0.45 m apart (a bit over half their height).
      mut list b=[]
      for i in range(10) { b=b.append(_box(w,0.45*float(i),0.4,0.0,0.05,0.4,0.2,1.0,0.6)) }
      s["bodies"]=b
   } elif name=="seesaw" {
      ;; A 4 m plank on a pivot joint; the loads are welded on.
      def int pin=st.add_body(w,st.KINEMATIC,st.SPHERE,0.0,1.0,0.0,0.05,0.05,0.05,1.0,0.0)
      def int plank=_box(w,0.0,1.0,0.0,2.0,0.03,0.2,2.0,0.6)
      def int heavy=_box(w,-1.0,1.13,0.0,0.1,0.1,0.1,2.0,0.6)
      def int light=_box(w,2.0-0.1,1.13,0.0,0.1,0.1,0.1,1.0,0.6)
      _=joints.attach(w,pin,plank,joints.REVOLUTE,0,0.0,0.0,1.0)
      _=joints.attach(w,plank,heavy,joints.WELD)
      _=joints.attach(w,plank,light,joints.WELD)
      ;; The light box sits 0.1 m in from the end: put its centre at 1.9 m
      ;; and the heavy one at 0.95 m so the lever still balances (2*0.95=1.9).
      def int a=_row(w,heavy)
      write_f(w,a,-0.95)
      ;; The pin is the joint's pivot, not a collider: it overlaps the
      ;; plank, so keep it in the plank's non-colliding group as well.
      for h in [pin,plank,heavy,light] {
         def int r=_row(w,int(h))
         write_f(w,r+34,2.0) write_f(w,r+35,65533.0)
      }
      s["bodies"]=[plank,heavy,light] s["tilt"]=0.0
   } elif name=="motor" {
      ;; A 1 m door hung on a post; the hinge motor drives it to 90 degrees.
      def int post=st.add_body(w,st.KINEMATIC,st.BOX,0.0,1.0,0.0,0.03,1.0,0.03,1.0,0.0)
      def int door=_box(w,0.55,1.0,0.0,0.5,0.9,0.03,10.0,0.3)
      def int j=joints.attach(w,post,door,joints.REVOLUTE,0,0.0,1.0,0.0)
      _=joints.motor(w,j,1.5707963267948966,2.0,1.0,4.0)
      def int r=_row(w,door)
      write_f(w,r+34,2.0) write_f(w,r+35,65533.0)
      def int q=_row(w,post)
      write_f(w,q+34,2.0) write_f(w,q+35,65533.0)
      s["bodies"]=[door]
   } else {
      st.destroy(w)
      return {}
   }
   if name=="slide" {
      def list b=s["bodies"]
      for h in b { _=st.velocity(w,int(h),float(s["v"]),0.0,0.0) }
      s["start"]=[_x(w,int(b[0])),_x(w,int(b[1]))]
   }
   if name=="roll" {
      ;; Rolling already: v = omega r, spin about -z for travel along +x.
      def int a=_row(w,int(s["bodies"][0]))
      write_f(w,a+3,3.0) write_f(w,a+22,-10.0)
   }
   if name=="tumble" {
      def int a=_row(w,int(s["bodies"][0]))
      write_f(w,a+3,0.8) write_f(w,a+20,4.0) write_f(w,a+21,2.0) write_f(w,a+22,6.0)
   }
   if name=="ccd" { _=st.velocity(w,int(s["bodies"][0]),60.0,0.0,0.0) }
   if name=="domino" {
      ;; Tip the first tile toward the row.
      ;; Lean the first tile 12 degrees onto its +x edge, past its
      ;; 7 degree tipping point (atan(0.05/0.4)), at rest.
      def int h0=int(s["bodies"][0])
      def int a=_row(w,h0)
      def f64 t=0.20943951023931956
      write_f(w,a,0.05-0.05*cos(t)+0.4*sin(t))
      write_f(w,a+1,0.05*sin(t)+0.4*cos(t)+0.001)
      write_f(w,a+25,0.0-sin(t*0.5)) write_f(w,a+26,cos(t*0.5))
   }
   s
}

fn _yaw(ptr w,int h) f64 {
   def int a=_row(w,h)
   2.0*atan2(read_f(w,a+24),read_f(w,a+26))
}

fn _roll(ptr w,int h) f64 {
   def int a=_row(w,h)
   2.0*atan2(read_f(w,a+25),read_f(w,a+26))
}

fn release(dict s) {
   def ptr w=s.get("w",0)
   if w { st.destroy(w) }
   s["w"]=0
}

;; ---------------------------------------------------------------- run
;; Inputs this tick, as replay commands: [op, handle, x, y, z]. Only the
;; float station has any (the water's lift and drag).
fn _inputs(dict s) list {
   if to_str(s["name"])!="float" { return [] }
   mut list out=[]
   for j in water.impulses(s["w"],float(s["level"]),H) { out=out.append([replay.Impulse,int(j[0]),float(j[1]),float(j[2]),float(j[3])]) }
   out
}

;; What the verdicts watch, measured after each tick.
fn _watch(dict s) {
   def ptr w=s["w"]
   def str name=to_str(s["name"])
   def list b=s["bodies"]
   if name=="drop" {
      def list peak=s["peak"]
      def list landed=s["landed"]
      for i in range(3) {
         def int h=int(b[i])
         def f64 y=_y(w,h)
         if !bool(landed[i]) && y<0.21 { landed[i]=true }
         ;; The first rebound's top.
         if bool(landed[i]) && y>float(peak[i]) { peak[i]=y }
      }
   } elif name=="pendulum" {
      def f64 x=_x(w,int(b[0]))
      def f64 side=x>=0.0 ? 1.0 : -1.0
      if side!=float(s["side"]) {
         def list c=s["crossings"]
         s["crossings"]=c.append(float(int(s["tick"]))*H)
         s["side"]=side
      }
   } elif name=="rope" {
      mut int prev=int(s["pivots"][0])
      for h in b {
         s["stretch"]=high(float(s["stretch"]),abs(_gap(w,prev,int(h))-0.3)/0.3)
         prev=int(h)
      }
   } elif name=="seesaw" {
      s["tilt"]=high(float(s["tilt"]),abs(_roll(w,int(b[0]))))
   } elif name=="ragdoll" {
      def list links=s["links"]
      def list rest=s["rest"]
      for i in range(links.len) {
         def f64 d=_gap(w,int(links[i][0]),int(links[i][1]))
         s["stretch"]=high(float(s["stretch"]),abs(d-float(rest[i]))/float(rest[i]))
      }
   }
}

fn tick(dict s,ptr tape=0) bool {
   "One 60 Hz step, through the tape when recording."
   def ptr w=s["w"]
   for c in _inputs(s) {
      if tape {
         if !replay.input(w,tape,int(c[0]),int(c[1]),float(c[2]),float(c[3]),float(c[4])) { return false }
      } else { _=solver.impulse(w,int(c[1]),float(c[2]),float(c[3]),float(c[4])) }
   }
   def bool ok=tape ? replay.record(tape) : solver.step(w)
   s["tick"]=int(s["tick"])+1
   _watch(s)
   ok
}

;; ---------------------------------------------------------------- verdict
fn _resting(ptr w,list b,f64 most) bool {
   for h in b { if _speed(w,int(h))>most { return false } }
   true
}

fn _up_face(ptr w,int h) f64 {
   ;; How square the box sits: the largest |world-up component| of its axes.
   def int a=_row(w,h)
   def f64 qx=read_f(w,a+23),qy=read_f(w,a+24),qz=read_f(w,a+25),qw=read_f(w,a+26)
   def f64 ux=2.0*(qx*qy-qw*qz),uy=1.0-2.0*(qx*qx+qz*qz),uz=2.0*(qy*qz+qw*qx)
   def f64 xy=2.0*(qx*qy+qw*qz),zy=2.0*(qy*qz-qw*qx)
   high(abs(uy),high(abs(xy),abs(zy)))+0.0*(ux+uz)
}

fn verdict(dict s) list {
   "[pass, number, note]: the station's measure after its run."
   def ptr w=s["w"]
   def str name=to_str(s["name"])
   def list b=s["bodies"]
   if name=="stack" {
      def f64 top=_y(w,int(b[b.len-1]))
      def bool ok=abs(top-1.753)<0.03 && _resting(w,b,0.05)
      return [ok,top,"top crate y (1.75 standing)"]
   }
   if name=="slide" {
      def list mu=s["mu"]
      def list start=s["start"]
      mut f64 worst=0.0
      for i in range(2) {
         def f64 d=_x(w,int(b[i]))-float(start[i])
         ;; Sliding friction is 80% of the static pair limit (contacts.ny).
         def f64 expect=float(s["v"])*float(s["v"])/(2.0*0.8*float(mu[i])*9.81)
         worst=high(worst,abs(d-expect)/expect)
      }
      return [worst<0.25 && _resting(w,b,0.05),worst,"worst stopping distance error vs v^2/(2 mu_k g)"]
   }
   if name=="roll" {
      def f64 x=_x(w,int(b[0])),y=_y(w,int(b[0]))
      return [x>12.0 && abs(y-0.3)<0.02,x,"distance rolled in 10 s, no hop"]
   }
   if name=="tumble" {
      def f64 sq=_up_face(w,int(b[0]))
      def f64 y=_y(w,int(b[0]))
      def bool flat=sq>0.995 && (abs(y-0.3)<0.02 || abs(y-0.2)<0.02 || abs(y-0.15)<0.02)
      return [flat && _resting(w,b,0.05),sq,"face-down squareness (1 flat)"]
   }
   if name=="drop" {
      def list p=s["peak"]
      def bool ok=float(p[0])<0.30 && float(p[1])<float(p[2]) && float(p[0])<float(p[1]) && float(p[2])>1.0
      return [ok,float(p[2]),"first rebound top of the e=0.9 ball (0, 0.5, 0.9 in order)"]
   }
   if name=="ccd" {
      def f64 x=_x(w,int(b[0]))
      return [x<2.975 && x>-1.0,x,"pellet x after hitting the wall at 2.975"]
   }
   if name=="pendulum" {
      def list c=s["crossings"]
      if c.len<5 { return [false,0.0,"too few swings"] }
      ;; Two crossings make a period; average over the run.
      def f64 period=2.0*(float(c[c.len-1])-float(c[0]))/float(c.len-1)
      def f64 expect=6.283185307179586*sqrt(1.0/9.81)
      return [abs(period-expect)/expect<0.03,period,"period s (2.006 for 1 m)"]
   }
   if name=="rope" {
      def f64 y=_y(w,int(b[b.len-1]))
      return [float(s["stretch"])<0.06 && y<6.0-1.5,float(s["stretch"]),"worst link stretch"]
   }
   if name=="ragdoll" {
      mut f64 low_y=100.0
      for h in b {
         def int a=_row(w,int(h))
         ;; A limb may lie on its side: its centre stands at least its
         ;; thinnest half extent above the floor.
         low_y=low(low_y,read_f(w,a+1)-low(read_f(w,a+7),low(read_f(w,a+8),read_f(w,a+9))))
      }
      def bool ok=float(s["stretch"])<0.08 && low_y> -0.03 && _resting(w,b,0.1)
      return [ok,float(s["stretch"]),"worst joint stretch; settled, nothing through the floor"]
   }
   if name=="float" {
      def f64 light=_y(w,int(b[0])),heavy=_y(w,int(b[1]))
      ;; Density 500 floats half under: centre at the water line.
      def bool ok=abs(light-1.0)<0.06 && abs(heavy-0.25)<0.03
      return [ok,light,"light crate centre (1.0 = half under); heavy on the floor"]
   }
   if name=="domino" {
      mut int down=0
      for h in b { if _y(w,int(h))<0.36 { down+=1 } }
      def f64 last=_y(w,int(b[b.len-1]))
      return [down==b.len && last<0.25 && _resting(w,b,0.05),float(down),"tiles down of 10 (last lying)"]
   }
   if name=="seesaw" {
      def f64 deg=float(s["tilt"])*57.29577951308232
      return [deg<2.0,deg,"largest plank tilt in degrees (lever balanced)"]
   }
   if name=="motor" {
      def f64 deg=abs(_yaw(w,int(b[0])))*57.29577951308232
      return [abs(deg-90.0)<3.0 && _resting(w,b,0.05),deg,"door angle in degrees (motor target 90)"]
   }
   [false,0.0,"unknown station"]
}

;; ---------------------------------------------------------------- take
fn take(str name,int steps=STEPS) dict {
   "Record the station as a tape, judge it, replay the tape and check it matches tick for tick: {pass, value, note, hash, replay}."
   def dict s=build(name)
   if s.len==0 { return {"pass":false,"note":"unknown station "+name} }
   def ptr w=s["w"]
   ;; The tape's command budget is about one per tick; the water applies
   ;; two a tick, so size it for four.
   def ptr tape=replay.begin(w,steps*4)
   if !tape { release(s) return {"pass":false,"note":"no tape"} }
   mut bool ok=true
   for i in range(steps) { if !tick(s,tape) { ok=false break } }
   def list v=verdict(s)
   def int hash=solver.checksum(w)
   ;; play() rewinds to the recorded start and re-runs every input.
   def int diverged=ok ? replay.play(tape) : -3
   def bool same=diverged==0 && solver.checksum(w)==hash
   replay.release(tape)
   release(s)
   {"pass":ok && bool(v[0]) && same,"value":float(v[1]),"note":to_str(v[2]),"hash":hash,"replay":diverged,"verdict":bool(v[0])}
}

;; ---------------------------------------------------------------- bench
fn bench(str name,int steps=STEPS) dict {
   "Run the station and time the solver: {ms, worst, contacts, peak, bodies}."
   def dict s=build(name)
   if s.len==0 { return {} }
   def ptr w=s["w"]
   mut f64 total,worst=0.0,0.0
   mut int contacts,peak=0,0
   for i in range(steps) {
      def int t=ticks()
      _=tick(s)
      def f64 ms=float(ticks()-t)*0.000001
      total+=ms
      worst=high(worst,ms)
      def int c=st.contact_count(w)
      contacts+=c
      peak=c>peak ? c : peak
   }
   def int n=st.body_count(w)
   release(s)
   {"ms":total/float(steps),"worst":worst,"contacts":float(contacts)/float(steps),"peak":peak,"bodies":n}
}

fn _pick(list rest) list {
   mut list chosen=[]
   for r in rest {
      def str name=to_str(r)
      if name.len>0 && !name.startswith("-") { chosen=chosen.append(name) }
   }
   chosen.len>0 ? chosen : names()
}

fn _pad(str s,int n) str {
   mut str out=s
   while out.len<n { out=out+" " }
   out
}

fn _command() bool {
   "Run one command line. Returns whether every station passed."
   def str dir="etc/assets/dict/takes/"
   mut list given=[]
   mut bool seen=false
   ;; Everything after this file's own path.
   for x in args() {
      def str v=to_str(x)
      if seen { given=given.append(v) }
      elif v.endswith("stations.ny") { seen=true }
   }
   def str cmd=given.len>0 ? to_str(given[0]) : "take"
   mut list rest=[]
   for i in range(given.len) { if i>0 { rest=rest.append(given[i]) } }
   def bool record=rest.contains("--record")
   mut int failed=0
   if cmd=="list" {
      for n in names() { print(n) }
   } elif cmd=="bench" {
      print(_pad("station",10),_pad("bodies",7),_pad("ms/step",9),_pad("worst ms",9),_pad("contacts",9),"peak")
      for n in _pick(rest) {
         def r=bench(n)
         if r.len==0 { print(n,"unknown") failed+=1 continue }
         print(_pad(n,10),_pad(to_str(r["bodies"]),7),_pad(to_str(float(int(float(r["ms"])*1000.0))/1000.0),9),
            _pad(to_str(float(int(float(r["worst"])*1000.0))/1000.0),9),_pad(to_str(float(int(float(r["contacts"])*10.0))/10.0),9),r["peak"])
      }
   } elif cmd=="take" {
      for n in _pick(rest) {
         def r=take(n)
         def str file=dir+to_str(n)+".take"
         def int code=int(r.get("hash",0))
         def str hash=to_str(code)
         mut str mark="missing "+file
         def bool passed=bool(r.get("pass",false))
         if record {
            mark="skipped"
            if passed {
               mark=is_ok(file_write(file,hash+"\n")) ? "recorded" : "cannot write "+file
            }
         } elif file_exists(file) {
            mut str want=""
            match file_read(file) { ok(text) -> { want=to_str(text).strip() } err(e) -> { _=e } }
            mark=want==hash ? "match" : "CHANGED "+want+" -> "+hash
         }
         def bool ok=passed && (mark=="recorded" || mark=="match")
         if !ok { failed+=1 }
         print("[take]",_pad(n,9),ok ? "PASS" : "FAIL",_pad(to_str(r.get("value",0.0)),12),"replay",r.get("replay",-9),mark,"·",r.get("note",""))
      }
   } else {
      print("usage: ny core/math/physics/stations.ny list | take [name ...] [--record] | bench [name ...]")
      failed=1
   }
   failed==0
}

#main { if !_command() { exit(1) } }
