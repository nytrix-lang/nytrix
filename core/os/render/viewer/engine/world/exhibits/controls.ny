;; Physical controls on the physics exhibits. Each exhibit carries a
;; small sloped console on its own base, stop or counter, facing where the
;; visitor stands: one flush button per property it drives, a level bar
;; beside each showing the setting, and a red reset. A button is pressed by
;; hand (F while looking at it), by a punch or melee swing that lands on
;; it, or by a shot; the cap sinks and springs back, and the change acts at
;; once on the live bodies of the exhibit (found by their start positions
;; in the play world). Looking at a button names it and its next value.
;;
;;   Contact pair (convex and concave): gravity scale, wind.
;;   Friction incline: friction, mass.
;;   Rebound gauges: restitution, time scale (the whole hall slows; it
;;   comes back to 1x once the player walks away).
;;
;; Reset puts the exhibit's bodies back where they started, at rest.
;; NY_CONTROLS_TRACE=1 logs the bodies each console found and their
;; positions; NY_CONTROLS_PRESS="post:button,..." presses buttons at tick
;; 300 for captures.
module core.os.render.viewer.engine.world.exhibits.controls(posts,update,ray,press,strike,parts,bodies,block,hint,button,grip,lever)
use core
use core.math (sin,cos,sqrt,abs)
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.storage as st
use core.math.physics.bvh as tri
use core.math.physics.sdf as sdf
use core.common as cmn
use core.os.render.viewer.play.player.motion_graph as motion
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.parts.interact as interact
use core.str (atoi)
use core.os.render as gfx
use core.os.render.viewer.base.shared (store_vertex64_typed)
use core.os.render.viewer.engine.world.ground.island as island

;; Body record offsets (storage.ny): xyz 0, velocity 3, inverse mass 6,
;; friction 12, bounce 13, sleep 14-15, last step xyz 17, spin 20, rotation 23,
;; inverse inertia 27, start xyz 42 (world.attach).
def f64 PULL=9.81
def f64 CAP=0.071

;; Console: panel tilt toward the visitor, button pitch across it.
def f64 TILT=0.62
def f64 PITCH=0.148
def f64 REACH=2.2

;; Console: "p" the point on the support it sits on (x, top, z), "rise"
;; the panel's height above that, "yaw" the way it faces (degrees, 90 faces
;; +x); the exhibit's centre and radius find its bodies.
fn _spec() list {
   ;; The consoles stand in the museum hall: lab only.
   if !island.halls() { return [] }
   def f64 y=0.1
   ;; Convex base's east edge (top 0.28 m), facing the aisle.
   [{"name":"Contact pair","p":[-17.86,y+0.28,-8.75],"rise":0.62,"yaw":90.0,"centre":[-19.0,-8.1],"radius":2.4,"tones":[[0.80,0.80,0.78,1.0]],
         "props":[{"key":"gravity","name":"Gravity","values":[1.0,0.5,0.2,0.0,2.0],"labels":["1x","0.5x","0.2x","off","2x"]},
            {"key":"wind","name":"Wind","values":[0.0,0.6,1.6,-0.6,-1.6],"labels":["calm","light east","strong east","light west","strong west"]}]},
      ;; On the first incline's end stop (1.12 m), where the sliders arrive.
      {"name":"Friction incline","p":[-11.74,y+1.12,-8.05],"rise":0.05,"yaw":90.0,"centre":[-15.3,-7.0],"radius":1.9,"tones":[[0.78,0.45,0.25,1.0],[0.62,0.61,0.58,1.0]],
         "props":[{"key":"friction","name":"Friction","values":[-1.0,0.0,0.15,0.4,1.0],"labels":["as built","ice","low","medium","rubber"]},
            {"key":"mass","name":"Mass","values":[1.0,0.25,4.0],"labels":["1x","0.25x","4x"]}]},
      ;; The counter's front edge (0.82 m) beside the three balls.
      {"name":"Rebound gauges","p":[-16.15,y+0.82,15.95],"rise":0.05,"yaw":180.0,"centre":[-16.9,15.3],"radius":1.4,"tones":[[0.40,0.42,0.55,1.0],[0.82,0.30,0.22,1.0],[0.86,0.88,0.90,1.0]],
         "props":[{"key":"bounce","name":"Restitution","values":[-1.0,0.0,0.5,0.8,0.97],"labels":["as built","dead","0.5","0.8","0.97"]},
            {"key":"time","name":"Time","values":[1.0,0.5,0.25],"labels":["1x","0.5x","0.25x"]}]},
      ;; The workshop's contact bay: on its own stand at the bay's open west
      ;; corner, facing the aisle. Its red button drops everything again.
      {"name":"Contacts","p":[13.25,y,-9.45],"rise":0.95,"yaw":180.0,"centre":[16.6,-11.7],"radius":3.1,
         "paint":"contacts","reset":"Drop","reset_hint":"Drop  rings onto the peg, balls into the vessel, the stack rebuilt",
         "tones":[[0.86,0.86,0.84,1.0],[0.72,0.50,0.26,1.0],[0.84,0.84,0.82,1.0],[0.78,0.42,0.24,1.0]],
         "props":[{"key":"gravity","name":"Gravity","values":[1.0,0.5,0.2,2.0],"labels":["1x","0.5x","0.2x","2x"]}]}]
}

fn posts(dict d) list {
   "The posts with their live state (setting index per property, press timers)."
   if !d.contains("controls") {
      mut list all=[]
      for s in _spec() {
         mut list at=[]
         for p in s["props"] { at=at.append(0) }
         s["at"]=at
         s["press"]=[0.0,0.0,0.0]
         s["bodies"]=[]
         s["world"]=0
         all=all.append(s)
      }
      d["controls"]=all
   }
   d["controls"]
}

;; The console frame: right (as the visitor sees it), the panel normal
;; (tilted toward the visitor), the way up the slope, the panel centre.
fn _frame(dict s) list {
   def f64 a=float(s["yaw"])*0.01745329252
   def f=[sin(a),0.0,-cos(a)]
   def r=[-cos(a),0.0,-sin(a)]
   def n=[float(f[0])*sin(TILT),cos(TILT),float(f[2])*sin(TILT)]
   def up=[-float(f[0])*cos(TILT),sin(TILT),-float(f[2])*cos(TILT)]
   def p=s["p"]
   def c=[float(p[0]),float(p[1])+float(s["rise"])+0.06,float(p[2])]
   [r,n,up,c]
}

fn _on(list fr,f64 across,f64 lift,f64 along) list {
   def r=fr[0],n=fr[1],up=fr[2],c=fr[3]
   [float(c[0])+float(r[0])*across+float(n[0])*lift+float(up[0])*along,
      float(c[1])+float(r[1])*across+float(n[1])*lift+float(up[1])*along,
      float(c[2])+float(r[2])*across+float(n[2])*lift+float(up[2])*along]
}

fn _across(dict s,int k) f64 { (float(k)-float(s["props"].len)*0.5)*PITCH }

;; Button k (0.. props, then reset) in world space: in a row up the
;; panel, proud of it, sunk while pressed.
fn _button(dict s,int k) list {
   _on(_frame(s),_across(s,k),float(s["press"][k])>0.0 ? 0.012 : 0.024,0.03)
}

;; Every dynamic body that started inside the exhibit, with what it was
;; built with: [row, friction, bounce, inverse mass, rotation].
fn _bodies(dict s,ptr w) list {
   if s["world"]!=w {
      def c=s["centre"]
      def f64 cx=float(c[0]),cz=float(c[1]),rr=float(s["radius"])
      mut list out=[]
      mut list fixed=[]
      mut int a=st.body(1)
      while a<=st.body(st.body_count(w)) {
         if read_f(w,a+41)>=0.0 {
            def f64 dx=read_f(w,a+42)-cx,dz=read_f(w,a+44)-cz
            if dx*dx+dz*dz<rr*rr {
               if read_f(w,a+6)>0.0 {
                  out=out.append([a,read_f(w,a+12),read_f(w,a+13),read_f(w,a+6),
                        [read_f(w,a+23),read_f(w,a+24),read_f(w,a+25),read_f(w,a+26)],
                        [read_f(w,a+27),read_f(w,a+28),read_f(w,a+29)]])
               } elif read_f(w,a+11)==2.0 {
                  ;; A kinematic body (the contact bay's vessel): not in the
                  ;; static tree the walker meets, so the walker meets it here.
                  fixed=fixed.append(a)
               }
            }
         }
         a+=st.BODY
      }
      s["bodies"]=out
      s["fixed"]=fixed
      s["world"]=w
      if cmn.env_truthy("NY_CONTROLS_TRACE") {
         mut list at=[]
         for bb in out { def int a=int(bb[0]) at=at.append([read_f(w,a),read_f(w,a+1),read_f(w,a+2),"half",read_f(w,a+7),read_f(w,a+8),read_f(w,a+9),"kind",read_f(w,a+10)]) }
         print("[controls]",s["name"],"bodies",out.len,at)
      }
      ;; A new world starts as built: settings back to their first value.
      mut list at=[]
      for p in s["props"] { at=at.append(0) }
      s["at"]=at
      s["frame"]= -1
      _refresh_forces(s)
   }
   s["bodies"]
}

fn _value(dict s,str key) f64 {
   mut int i=0
   for p in s["props"] {
      if to_str(p["key"])==key { return float(p["values"][int(s["at"][i])]) }
      i+=1
   }
   key=="gravity" || key=="mass" || key=="time" ? 1.0 : (key=="wind" ? 0.0 : -1.0)
}

;; Resolve named settings when the post changes. The update loop only
;; needs the three numeric values, including defaults for absent buttons.
fn _refresh_forces(dict s) {
   s["forces"]=[_value(s,"gravity"),_value(s,"wind"),_value(s,"time")]
}

;; Write the current settings onto the bodies (friction, bounce, mass).
fn _apply(dict s,ptr w) {
   def f64 fr=_value(s,"friction"),bo=_value(s,"bounce"),ma=_value(s,"mass")
   for b in _bodies(s,w) {
      def int a=int(b[0])
      write_f(w,a+12,fr<0.0 ? float(b[1]) : fr)
      write_f(w,a+13,bo<0.0 ? float(b[2]) : bo)
      def f64 k=1.0/high(ma,0.01)
      write_f(w,a+6,float(b[3])*k)
      for j in range(3) { write_f(w,a+27+j,float(b[5][j])*k) }
      st.wake(w,a)
   }
}

;; One body back at its start, at rest.
fn _place(ptr w,list b) {
   def int a=int(b[0])
   for j in range(3) {
      write_f(w,a+j,read_f(w,a+42+j))
      write_f(w,a+17+j,read_f(w,a+42+j))
      write_f(w,a+3+j,0.0)
      write_f(w,a+20+j,0.0)
   }
   for j in range(4) { write_f(w,a+23+j,float(b[4][j])) }
   write_f(w,a+14,0.0) write_f(w,a+15,0.0)
   st.wake(w,a)
}

fn _reset(dict s,ptr w) {
   for b in _bodies(s,w) { _place(w,b) }
}

fn press(dict d,dict state,int post,int k) {
   "Press button k of a post: the next setting of its property, or reset (the last button)."
   def all=posts(d)
   if post<0 || post>=all.len { return }
   def s=all[post]
   if k<0 || k>s["props"].len || float(s["press"][k])>0.0 { return }
   s["press"][k]=0.25
   def ptr w=state.get("world",0)
   if w { _=_bodies(s,w) }
   if k<s["props"].len {
      def p=s["props"][k]
      s["at"][k]=(int(s["at"][k])+1)%p["values"].len
      _refresh_forces(s)
      d["notice"]=to_str(p["name"])+"  "+to_str(p["labels"][int(s["at"][k])]) d["notice_time"]=1.4
      if w { _apply(s,w) }
      if to_str(p["key"])=="time" { state["time_scale"]=_value(s,"time") }
   } else {
      d["notice"]=s.contains("reset") ? to_str(s["name"])+"  "+to_str(s["reset"]) : to_str(s["name"])+" reset" d["notice_time"]=1.2
      if w { _reset(s,w) }
   }
   d["control_clicks"]=int(d.get("control_clicks",0))+1
}

fn strike(dict d,list start,list dir,f64 limit) bool {
   "A shot or a blow along a ray presses the button it meets first (applied on the next update)."
   def hit=ray(d,start,dir,limit)
   if int(hit[0])<0 { return false }
   d["control_queue"]=d.get("control_queue",[]).append([int(hit[0]),int(hit[1])])
   true
}

fn ray(dict d,list start,list dir,f64 limit) list {
   "The nearest button along a ray: [post, button, distance], or [-1, -1, limit]."
   mut int hp= -1,hk= -1
   mut f64 best=limit
   mut int i=0
   for s in posts(d) {
      ;; Only a post within reach can be hit (its panel is under 2 m across).
      def p=s["p"]
      def f64 px=float(p[0])-float(start[0]),py=float(p[1])+float(s["rise"])-float(start[1]),pz=float(p[2])-float(start[2])
      if px*px+py*py+pz*pz>(limit+2.0)*(limit+2.0) { i+=1 continue }
      for k in range(s["props"].len+1) {
         def c=_button(s,k)
         def f64 ox=float(start[0])-float(c[0]),oy=float(start[1])-float(c[1]),oz=float(start[2])-float(c[2])
         def f64 bb=ox*float(dir[0])+oy*float(dir[1])+oz*float(dir[2])
         def f64 cc=ox*ox+oy*oy+oz*oz-CAP*CAP
         def f64 disc=bb*bb-cc
         if disc>=0.0 {
            def f64 at= -bb-sqrt(disc)
            if at>0.0 && at<best { best=at hp=i hk=k }
         }
      }
      i+=1
   }
   [hp,hk,best]
}

fn hint(dict d,list eye,list forward) str {
   "What the button under the view is and does, when one is in reach."
   def hit=ray(d,eye,forward,REACH)
   d["focused_post"]=hit[0] d["focused_key"]=hit[1]
   if int(hit[0])<0 { return "" }
   def s=posts(d)[int(hit[0])]
   def int k=int(hit[1])
   if k>=s["props"].len { return s.contains("reset_hint") ? to_str(s["reset_hint"]) : "Reset "+to_str(s["name"]) }
   def p=s["props"][k]
   def int now=int(s["at"][k])
   to_str(s["name"])+"   /   "+to_str(p["name"])+" "+to_str(p["labels"][now])+"  ->  "+to_str(p["labels"][(now+1)%p["values"].len])
}

;; The walker against the exhibits' bodies. The character controller only
;; meets the static collision tree, so a ball, a block, a ring or the
;; contact bay's vessel (kinematic) would let the player walk through it.
;; Here the walker is a 75 kg upright capsule (0.31 m, feet to 1.75 m)
;; against each body's own shape: a ball's disc, a block's turned box, and
;; a field body's distance field (a ring hanging edge-on is 15 cm thick,
;; not a 0.84 m disc; the open vessel is round, its rim and wall where
;; they are). Where they overlap the walker gives way; with a moving body
;; the closing speed along the contact normal is exchanged by mass (a
;; little bounce). The body moves only through that speed: written straight
;; into its position it was shoved where no contact could follow (a ring
;; through its peg or mount, or into the next ring). A ball is kicked
;; ahead, a stack block shoved, while a heavy body stops the walker almost
;; as a wall would, and the vessel as a wall does. The body is woken.
def f64 WALKER_KG=75.0
def f64 WALKER_R=0.31

;; Rotation of body a as matrix rows into q[3..11]: local = R^T (world - centre).
fn _basis(ptr w,int a,ptr q) {
   def f64 qx=read_f(w,a+23),qy=read_f(w,a+24),qz=read_f(w,a+25),qs=read_f(w,a+26)
   write_f(q,3,1.0-2.0*(qy*qy+qz*qz)) write_f(q,4,2.0*(qx*qy-qs*qz)) write_f(q,5,2.0*(qx*qz+qs*qy))
   write_f(q,6,2.0*(qx*qy+qs*qz)) write_f(q,7,1.0-2.0*(qx*qx+qz*qz)) write_f(q,8,2.0*(qy*qz-qs*qx))
   write_f(q,9,2.0*(qx*qz-qs*qy)) write_f(q,10,2.0*(qy*qz+qs*qx)) write_f(q,11,1.0-2.0*(qx*qx+qy*qy))
}

;; Horizontal push out of body a for a walker on (px, pz), feet at foot:
;; the overlap into q[12] (<= 0: none) and the unit direction into
;; q[13] (x) and q[14] (z). q[0..11] is scratch.
fn _contact(ptr w,int a,ptr q,f64 px,f64 pz,f64 foot,f64 head) {
   write_f(q,12,0.0)
   def f64 x=read_f(w,a),y=read_f(w,a+1),z=read_f(w,a+2)
   def int shape=int(read_f(w,a+10))
   def f64 hx=read_f(w,a+7),hy=read_f(w,a+8),hz=read_f(w,a+9)
   mut f64 dx,dz,pen=px-x,pz-z,0.0
   ;; Reject distant props before building their rotation or sampling SDFs.
   def f64 bound=WALKER_R+hx+hy+hz
   if dx*dx+dz*dz>=bound*bound { return }
   if shape==st.SPHERE {
      if y+hx<foot+0.02 || y-hx>head { return }
      def f64 dy=high(0.0,y-head+0.18),r=hx+0.18
      pen=WALKER_R-0.18+sqrt(high(0.0,r*r-dy*dy))-sqrt(dx*dx+dz*dz)
   } else {
      _basis(w,a,q)
      def f64 tall=abs(read_f(q,6))*hx+abs(read_f(q,7))*hy+abs(read_f(q,8))*hz
      if y+tall<foot+0.02 || y-tall>head { return }
      def ptr grid=shape==st.FIELD ? st.shape(w,a) : 0
      ;; The walker's axis at five heights within the body's span.
      def f64 lo=high(foot,y-tall),hi=low(head,y+tall)
      mut f64 least=1e9
      mut f64 bx,by,bz=0.0,0.0,0.0
      for k in range(5) {
         def f64 wy=lo+(hi-lo)*float(k)/4.0-y
         def f64 ux=read_f(q,3)*dx+read_f(q,6)*wy+read_f(q,9)*dz
         def f64 uy=read_f(q,4)*dx+read_f(q,7)*wy+read_f(q,10)*dz
         def f64 uz=read_f(q,5)*dx+read_f(q,8)*wy+read_f(q,11)*dz
         mut f64 dist=0.0
         if grid { dist=sdf.sample(grid,ux,uy,uz) }
         else {
            ;; Distance to the box, negative inside.
            def f64 ex=abs(ux)-hx,ey=abs(uy)-hy,ez=abs(uz)-hz
            def f64 ox,oy,oz=high(ex,0.0),high(ey,0.0),high(ez,0.0)
            dist=sqrt(ox*ox+oy*oy+oz*oz)+low(0.0,high(ex,high(ey,ez)))
         }
         if dist<least { least=dist bx=ux by=uy bz=uz }
      }
      pen=WALKER_R-least
      if pen<=0.0 { return }
      ;; Out along the shape's outward normal there, flattened.
      mut f64 gx,gy,gz=0.0,0.0,0.0
      if grid {
         if sdf.gradient(grid,q,bx,by,bz) { gx=read_f(q,0) gy=read_f(q,1) gz=read_f(q,2) }
         _basis(w,a,q)
      } else {
         def f64 ex=abs(bx)-hx,ey=abs(by)-hy,ez=abs(bz)-hz
         if ex>0.0 || ey>0.0 || ez>0.0 {
            gx=high(ex,0.0)*(bx<0.0 ? -1.0 : 1.0) gy=high(ey,0.0)*(by<0.0 ? -1.0 : 1.0) gz=high(ez,0.0)*(bz<0.0 ? -1.0 : 1.0)
         } elif ex>=ey && ex>=ez { gx=bx<0.0 ? -1.0 : 1.0 }
         elif ez>=ey { gz=bz<0.0 ? -1.0 : 1.0 }
         else { gy=by<0.0 ? -1.0 : 1.0 }
      }
      dx=read_f(q,3)*gx+read_f(q,4)*gy+read_f(q,5)*gz
      dz=read_f(q,9)*gx+read_f(q,10)*gy+read_f(q,11)*gz
      ;; Straight above or below: out the way from the centre.
      if dx*dx+dz*dz<1e-6 { dx=px-x dz=pz-z }
   }
   if pen<=0.0 { return }
   def f64 d2=dx*dx+dz*dz
   def f64 n=sqrt(high(d2,1e-16))
   write_f(q,12,pen)
   write_f(q,13,d2>1e-16 ? dx/n : 1.0) write_f(q,14,d2>1e-16 ? dz/n : 0.0)
}

mut ptr _near=0

fn _touch(list all,ptr w,dict b) {
   def f64 foot=float(b["y"])-0.18
   def f64 head=foot+float(b.get("height",1.42))+0.36
   if !_near { _near=malloc(16*8) }
   mut f64 px=float(b["x"]),pz=float(b["z"])
   for s in all {
      def bodies=_bodies(s,w)
      if !_near { continue }
      for bb in bodies {
         def int a=int(bb[0])
         def f64 im=read_f(w,a+6)
         if im<=0.0 { continue }
         _contact(w,a,_near,px,pz,foot,head)
         def f64 pen=read_f(_near,12)
         if pen<=0.0 { continue }
         def f64 nx=read_f(_near,13),nz=read_f(_near,14)
         def f64 mb=1.0/im
         px+=nx*pen pz+=nz*pen
         b["x"]=px b["z"]=pz
         ;; Exchange the closing speed along the normal.
         def f64 vx=float(b.get("vx",0.0)),vz=float(b.get("vz",0.0))
         def f64 bvx=read_f(w,a+3),bvz=read_f(w,a+5)
         def f64 closing=(bvx-vx)*nx+(bvz-vz)*nz
         ;; Catch a chest-high prop with the free palm. Preserve the
         ;; weapon, traversal and console contacts when they own the hand.
         if closing>0.4 && b.contains("clock") && !b.contains("hand_contact") &&
         !b.get("armed",false) && !b.get("recovery",0) && b.get("ground",false) &&
         float(b.get("prone",0.0))<0.1 && float(b.get("mantle",0.0))<=0.0 {
            def f64 a0=float(b.get("feet",0.0))*0.01745329252
            def f64 side=nx*cos(a0)+nz*sin(a0),level=read_f(w,a+1)
            def f64 extent=read_f(w,a+8),palm=low(level+extent,high(level-extent,head-0.54))
            if nz*cos(a0)-nx*sin(a0)>0.42 && palm>foot+0.74 && palm<head-0.14 {
               def f64 sign=side>0.0 ? -1.0 : 1.0
               def target=[px-nx*WALKER_R,palm,pz-nz*WALKER_R]
               _=motion.touch(b,sign<0.0 ? 5 : 9,target,[sign*cos(a0),-0.68,sign*sin(a0)],0.26)
            }
         }
         if closing>0.0 {
            def f64 j=low(6.0*mb,closing*1.2*(mb*WALKER_KG)/(mb+WALKER_KG))
            def f64 kick=j*im
            if int(read_f(w,a+10))==st.SPHERE {
               ;; A low kick starts the ball rolling in its travel direction.
               def f64 spin=low(18.0,0.40*kick/high(0.02,read_f(w,a+7)))
               write_f(w,a+20,read_f(w,a+20)-nz*spin)
               write_f(w,a+22,read_f(w,a+22)+nx*spin)
            }
            write_f(w,a+3,bvx-nx*kick) write_f(w,a+5,bvz-nz*kick)
            b["vx"]=vx+nx*j/WALKER_KG b["vz"]=vz+nz*j/WALKER_KG
         }
         write_f(w,a+14,0.0) write_f(w,a+15,0.0)
         st.wake(w,a)
      }
      ;; Kinematic bodies stand as walls: the walker gives way and loses
      ;; the speed into them.
      for f in s["fixed"] {
         def int a=int(f)
         _contact(w,a,_near,px,pz,foot,head)
         def f64 pen=read_f(_near,12)
         if pen<=0.0 { continue }
         def f64 nx=read_f(_near,13),nz=read_f(_near,14)
         px+=nx*pen pz+=nz*pen
         b["x"]=px b["z"]=pz
         def f64 vx=float(b.get("vx",0.0)),vz=float(b.get("vz",0.0))
         def f64 into=vx*nx+vz*nz
         if into<0.0 { b["vx"]=vx-nx*into b["vz"]=vz-nz*into }
      }
   }
}

fn update(dict state,dict d,dict b,list eye,list forward,f64 dt) {
   "Hand presses, the ongoing forces (gravity scale, wind) and the time scale's way back to 1x."
   def all=posts(d)
   def ptr w=state.get("world",0)
   if w { _touch(all,w,b) }
   ;; F pressed while looking at a button is that button, not a pickup.
   if to_str(state.get("action",""))=="use" {
      def hit=ray(d,eye,forward,REACH)
      if int(hit[0])>=0 {
         press(d,state,int(hit[0]),int(hit[1])) state["action"]=""
         if b.contains("clock") && !b.get("recovery",0) {
            def bool support=bool(b.get("armed",false))
            def f64 a=float(b.get("feet",0.0))*0.01745329252,side=support ? -1.0 : 1.0
            def point=button(d,int(hit[0]),int(hit[1]))
            _=motion.touch(b,support ? 5 : 9,point,[side*cos(a),-0.65,side*sin(a)])
         }
      }
   }
   ;; Arbitrary world prop grips and levers share this reach after the fixed
   ;; exhibit buttons: the same F press reaches them when no button is aimed at.
   if to_str(state.get("action",""))=="use" {
      if interact.prop_activate(d,b,eye,forward,REACH) { state["action"]="" }
   }
   _=interact.prop_update(d,b,eye,forward,dt)
   ;; Capture aid: NY_CONTROLS_PRESS="post:button,..." presses those
   ;; buttons in order on the 300th update. Default off.
   def int ticks_before=int(d.get("control_ticks",0))
   if ticks_before==300 {
      def str aid=cmn.env_trim("NY_CONTROLS_PRESS")
      if aid.len>0 {
         for item in aid.split(",") {
            def pair=to_str(item).split(":")
            if pair.len==2 {
               def int pi=atoi(pair[0]),ki=atoi(pair[1])
               if pi>=0 && pi<all.len && ki>=0 && ki<=all[pi]["props"].len { all[pi]["press"][ki]=0.0 press(d,state,pi,ki) }
            }
         }
      }
   }
   def queue=d.get("control_queue",0)
   if is_list(queue) && queue.len>0 {
      for k in queue { press(d,state,int(k[0]),int(k[1])) }
      d["control_queue"]=[]
   }
   d["control_hint"]=hint(d,eye,forward)
   if to_str(d["control_hint"]).len==0 { d["control_hint"]=interact.prop_hint(d,eye,forward,REACH) }
   d["control_ticks"]=ticks_before+1
   def int frame=w ? int(read_f(w,3)) : 0
   def bool trace=(ticks_before+1)%240==0 && cmn.env_truthy("NY_CONTROLS_TRACE")
   for s in all {
      def list timers=s["press"]
      for k in range(timers.len) {
         def f64 left=float(timers[k])
         if left>0.0 { timers[k]=high(0.0,left-dt) }
      }
      if !w { continue }
      ;; _touch has already bound each post to this world.
      def bodies=s["bodies"]
      def int prev=int(s["frame"])
      def int steps=prev<0 || frame<prev ? 0 : frame-prev
      s["frame"]=frame
      if trace {
         mut list at=[]
         for bb in bodies { def int a=int(bb[0]) at=at.append([read_f(w,a),read_f(w,a+1),read_f(w,a+2),read_f(w,a+14)]) }
         print("[controls] t",d.get("control_ticks",0),s["name"],at)
      }
      def list forces=s["forces"]
      def f64 scale=float(forces[0]),wind=float(forces[1])
      if scale!=1.0 || wind!=0.0 {
         ;; The world pulls with 9.81; add the difference, and the wind as
         ;; an acceleration along x.
         ;; Per physics step taken since the last update (the world's own
         ;; step counter and step), not per drawn frame: the pull cancels.
         ;; Over K substeps of length h (the world's steps times its
         ;; substeps) the missing acceleration left the velocity short by
         ;; a*h*K and, semi-implicit Euler, the position by a*h*h*K*(K+1)/2:
         ;; put both back so nothing drifts.
         def f64 sub=high(1.0,read_f(w,5))
         def f64 h=read_f(w,4)/sub
         def f64 k=float(steps)*sub
         def f64 ay=PULL*(1.0-scale)
         def f64 dv=h*k
         def f64 dp=h*h*k*(k+1.0)*0.5
         for bb in bodies {
            def int a=int(bb[0])
            if read_f(w,a+14)>0.0 { st.wake(w,a) }
            def f64 vy=read_f(w,a+4)
            def f64 vx=read_f(w,a+3)
            def f64 py=read_f(w,a+1)
            def f64 px=read_f(w,a)
            write_f(w,a+4,vy+ay*dv)
            write_f(w,a+3,vx+wind*dv)
            write_f(w,a+1,py+ay*dp)
            write_f(w,a,px+wind*dp)
         }
      }
      ;; A body blown or knocked well out of its exhibit comes back to its
      ;; start, so the hall does not fill with strays.
      def c=s["centre"]
      def f64 fence=float(s["radius"])+2.5
      for bb in bodies {
         def int a=int(bb[0])
         def f64 ox=read_f(w,a)-float(c[0]),oz=read_f(w,a+2)-float(c[1])
         if ox*ox+oz*oz>fence*fence || read_f(w,a+1)<-2.0 { _place(w,bb) }
      }
      ;; Slow time is for this exhibit: walking away puts it back.
      if float(forces[2])!=1.0 {
         def p=s["p"]
         def f64 dx=float(b["x"])-float(p[0]),dz=float(b["z"])-float(p[2])
         if dx*dx+dz*dz>14.0*14.0 {
            mut int i=0
            for pr in s["props"] { if to_str(pr["key"])=="time" { s["at"][i]=0 } i+=1 }
            _refresh_forces(s)
            state["time_scale"]=1.0
            d["notice"]="Time 1x" d["notice_time"]=1.0
         }
      }
   }
}

fn parts(dict d,bool visible_only=false) list {
   "Boxes to draw: [centre, right, up, ahead, width, height, depth, colour]."
   mut list out=[]
   def body=[0.17,0.18,0.20,1.0]
   def face=[0.115,0.185,0.21,1.0]
   def lit=[0.45,0.95,0.70,1.0]
   def well=[0.035,0.055,0.068,1.0]
   mut int post= -1
   for s in posts(d) {
      post+=1
      def p=s["p"]
      if visible_only && !gfx.world_box_visible(float(p[0]),float(p[1])+0.5,float(p[2]),0.5,0.8,0.5,true) { continue }
      ;; The same post may be visited by the colour pass and each
      ;; shadow cascade. Rebuild only on a visible control change.
      def int focused=post==int(d.get("focused_post",-1)) ? int(d.get("focused_key",-1)) : -1
      def at=s["at"],timers=s["press"]
      def stamp=[focused,at.get(0,-1),at.get(1,-1),float(timers[0])>0.0,float(timers[1])>0.0,float(timers[2])>0.0]
      if s.get("part_stamp",nil)==stamp { out=out.extend(s["part_boxes"]) continue }
      mut list boxes=[]
      def fr=_frame(s)
      def r=fr[0],n=fr[1],up=fr[2],c=fr[3]
      def int count=s["props"].len+1
      def f64 wide=PITCH*float(count)+0.04
      ;; Stem from the support up to the panel, when there is a gap.
      def f64 rise=float(s["rise"])
      ;; A lectern: on the floor it stands on a plate with the gallery's
      ;; amber edge toward the visitor; a stepped column, a collar under
      ;; the panel. On a base it rises straight from the base's edge.
      if rise>0.1 {
         def f64 px=float(p[0]),py=float(p[1]),pz=float(p[2])
         def fl=vec_flat(up)
         def f64 bx= -float(fl[0]),bz= -float(fl[2])
         def bool floor=py<0.2
         def f64 foot=floor ? 0.03 : 0.0
         if floor {
            boxes=boxes.append([[px,py+0.015,pz],r,[0.0,1.0,0.0],fl,wide+0.12,0.03,0.30,body])
            boxes=boxes.append([[px+bx*0.15,py+0.031,pz+bz*0.15],r,[0.0,1.0,0.0],fl,wide+0.12,0.004,0.025,[1.0,0.66,0.22,1.0]])
            boxes=boxes.append([[px,py+foot+0.04,pz],r,[0.0,1.0,0.0],fl,0.16,0.08,0.12,body])
         }
         boxes=boxes.append([[px,py+foot+(rise-foot)*0.5,pz],r,[0.0,1.0,0.0],fl,0.10,rise-foot,0.07,body])
         boxes=boxes.append([[px,py+rise-0.02,pz],r,[0.0,1.0,0.0],fl,0.14,0.04,0.10,face])
      }
      ;; The console: a wedge read as a dark block under a tilted face.
      boxes=boxes.append([[float(c[0]),float(c[1])-0.04,float(c[2])],r,[0.0,1.0,0.0],vec_flat(up),wide,0.06,0.18,body])
      boxes=boxes.append([c,r,n,up,wide,0.03,0.2,face])
      for k in range(count) {
         def bool reset=k==count-1
         def f64 a=_across(s,k)
         def bool focus=focused==k
         def bool down=float(s["press"][k])>0.0
         def keycap=reset ? [0.94,0.23,0.15,1.0] : (k==0 ? [0.19,0.80,0.75,1.0] : [0.98,0.70,0.20,1.0])
         boxes=boxes.append([_on(fr,a,0.016,0.03),r,n,up,0.118,0.008,0.104,focus ? [0.96,1.0,0.95,1.0] : well])
         boxes=boxes.append([_on(fr,a,down ? 0.012 : 0.024,0.03),r,n,up,0.096,0.022,0.082,down ? lit : keycap])
         ;; Raised legends distinguish the two settings and reset by
         ;; shape even when the key colours look alike.
         def f64 cap=down ? 0.024 : 0.036
         if reset {
            boxes=boxes.append([_on(fr,a,cap,0.03),r,n,up,0.033,0.003,0.033,well])
         } else {
            for j in range(k+1) {
               boxes=boxes.append([_on(fr,a+0.022*(float(j)-0.5*float(k)),cap,0.03),r,n,up,0.009,0.003,0.038,well])
            }
         }
         ;; Level bar below the button (toward the visitor): its lit share
         ;; is the setting's place in its list.
         if !reset {
            def pr=s["props"][k]
            def f64 frac=float(int(s["at"][k])+1)/float(pr["values"].len)
            boxes=boxes.append([_on(fr,a,0.018,-0.06),r,n,up,0.096,0.006,0.018,well])
            boxes=boxes.append([_on(fr,a-0.048+0.048*frac,0.022,-0.06),r,n,up,0.096*frac,0.006,0.018,lit])
         }
      }
      s["part_boxes"]=boxes
      s["part_stamp"]=stamp
      out=out.extend(boxes)
   }
   out
}

fn button(dict d,int post,int k) list {
   "Where button k of a console is, in world space."
   _button(posts(d)[post],k)
}

fn grip(dict d,str name,list at,list pole,dict opts={}) int {
   "Register an arbitrary prop grip usable through the console reach/F."
   interact.register_grip(d,name,at,pole,opts)
}

fn lever(dict d,str name,list pivot,list axis,list arm,list pole,dict opts={}) int {
   "Register an arbitrary prop lever usable through the console reach/F."
   interact.register_lever(d,name,pivot,axis,arm,pole,opts)
}

fn vec_flat(list v) list {
   def f64 x=float(v[0]),z=float(v[2])
   def f64 l=sqrt(high(1e-9,x*x+z*z))
   [x/l,0.0,z/l]
}

fn block(dict d,dict b) {
   "The consoles sit on their exhibits; only a stem on the floor side blocks the walker."
   def f64 reach=0.31+0.05
   for s in posts(d) {
      if float(s["rise"])<0.1 { continue }
      def p=s["p"]
      def f64 foot=float(b["y"])-0.18
      if foot>float(p[1])+float(s["rise"]) || foot+1.6<float(p[1]) { continue }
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

fn _ball(f64 x,f64 y,f64 z,f64 r,list tint,int kind,f64 rough) {
   ;; Keep both sides of the seam. The authored angle stops just shy of tau.
   def int rings=10,segs=18
   def ptr dst=solid.grid_buffer((rings+1)*(segs+1))
   if !dst { return }
   def int c=solid.pack(tint)
   def f64 mat=float(kind)*8.0
   for i in range(rings+1) {
      def f64 a=3.14159265*float(i)/float(rings)
      def f64 s=sin(a),ny=cos(a)
      for j in range(segs+1) {
         def f64 b=6.2831853*float(j)/float(segs)
         def f64 nx=s*cos(b),nz=s*sin(b)
         store_vertex64_typed(dst,i*(segs+1)+j,x+nx*r,y+ny*r,z+nz*r,mat,rough,c,0,nx,ny,nz)
      }
   }
   solid.emit_grid(rings+1,segs+1,-1,false)
}

fn _ring(f64 x,f64 y,f64 z,list q,f64 R,f64 rr,list tint,int kind,f64 rough) {
   def int around=36,tube=10
   def ptr dst=solid.grid_buffer((around+1)*(tube+1))
   if !dst { return }
   def int c=solid.pack(tint)
   def f64 mat=float(kind)*8.0
   def f64 qx=float(q[0]),qy=float(q[1]),qz=float(q[2]),qw=float(q[3])
   def f64 m00=1.0-2.0*(qy*qy+qz*qz),m01=2.0*(qx*qy-qw*qz),m02=2.0*(qx*qz+qw*qy)
   def f64 m10=2.0*(qx*qy+qw*qz),m11=1.0-2.0*(qx*qx+qz*qz),m12=2.0*(qy*qz-qw*qx)
   def f64 m20=2.0*(qx*qz-qw*qy),m21=2.0*(qy*qz+qw*qx),m22=1.0-2.0*(qx*qx+qy*qy)
   for i in range(around+1) {
      def f64 u=6.2831853*float(i)/float(around)
      def f64 kx=cos(u),ky=sin(u)
      def f64 cx=m00*kx+m01*ky,cy=m10*kx+m11*ky,cz=m20*kx+m21*ky
      for j in range(tube+1) {
         def f64 v=6.2831853*float(j)/float(tube)
         def f64 lx=cos(v)*kx,ly=cos(v)*ky,lz=sin(v)
         def f64 nx=m00*lx+m01*ly+m02*lz,ny=m10*lx+m11*ly+m12*lz,nz=m20*lx+m21*ly+m22*lz
         store_vertex64_typed(dst,i*(tube+1)+j,x+cx*R+nx*rr,y+cy*R+ny*rr,z+cz*R+nz*rr,mat,rough,c,0,nx,ny,nz)
      }
   }
   solid.emit_grid(around+1,tube+1,-1,false)
}

;; A hull body: its own centred triangles, turned by the body's rotation.
fn _hull(ptr w,int a,f64 x,f64 y,f64 z,list q,list tint) {
   def ptr h=load64(w,(a+33)*8)
   if !h { return }
   def f64 qx=float(q[0]),qy=float(q[1]),qz=float(q[2]),qw=float(q[3])
   def f64 m00=1.0-2.0*(qy*qy+qz*qz),m01=2.0*(qx*qy-qw*qz),m02=2.0*(qx*qz+qw*qy)
   def f64 m10=2.0*(qx*qy+qw*qz),m11=1.0-2.0*(qx*qx+qz*qz),m12=2.0*(qy*qz-qw*qx)
   def f64 m20=2.0*(qx*qz-qw*qy),m21=2.0*(qy*qz+qw*qx),m22=1.0-2.0*(qx*qx+qy*qy)
   mut int i=tri.face(h,0)
   def int end=tri.face(h,tri.face_count(h))
   while i<end {
      def f64 u0=read_f(h,i),v0=read_f(h,i+1),t0=read_f(h,i+2)
      def f64 u1=read_f(h,i+3),v1=read_f(h,i+4),t1=read_f(h,i+5)
      def f64 u2=read_f(h,i+6),v2=read_f(h,i+7),t2=read_f(h,i+8)
      def f64 ax=x+m00*u0+m01*v0+m02*t0,ay=y+m10*u0+m11*v0+m12*t0,az=z+m20*u0+m21*v0+m22*t0
      def f64 bx=x+m00*u1+m01*v1+m02*t1,by=y+m10*u1+m11*v1+m12*t1,bz=z+m20*u1+m21*v1+m22*t1
      def f64 cx=x+m00*u2+m01*v2+m02*t2,cy=y+m10*u2+m11*v2+m12*t2,cz=z+m20*u2+m21*v2+m22*t2
      def f64 ex=bx-ax,ey=by-ay,ez=bz-az
      def f64 fx=cx-ax,fy=cy-ay,fz=cz-az
      def f64 nx=ey*fz-ez*fy,ny=ez*fx-ex*fz,nz=ex*fy-ey*fx
      def f64 n=sqrt(high(1e-12,nx*nx+ny*ny+nz*nz))
      def f64 lit=0.62+0.38*high(-1.0,low(1.0,(nx*0.36+ny*0.86+nz*0.36)/n))
      def int c=solid.pack([float(tint[0])*lit,float(tint[1])*lit,float(tint[2])*lit,1.0])
      solid.vertex(ax,ay,az,c) solid.vertex(bx,by,bz,c) solid.vertex(cx,cy,cz,c)
      i+=tri.triangle
   }
}

fn bodies(dict d,dict state) {
   "Draw physics-only bodies. The live gallery publishes its glTF nodes itself."
   def ptr w=state.get("world",0)
   if !w { return }
   ;; update_player_skin publishes the rigid transforms from dynamics.pose.
   ;; A second, differently tessellated copy intersects that surface, leaving
   ;; rings of diamonds on the balls and flickering patches on the sliders.
   def bound=state.get("ids",0)
   def bool gallery=state.get("museum_live",false) && is_dict(bound)
   for s in posts(d) {
      def tones=s["tones"]
      mut int i=0
      for bb in _bodies(s,w) {
         def int a=int(bb[0])
         ;; The contact bay's own nodes are unseen ones (museum/bay.ny), so
         ;; its rings, balls and stack are only ever drawn here.
         if gallery && !s.contains("paint") && bound.contains(int(read_f(w,a+41))) { i+=1 continue }
         def f64 x=read_f(w,a),y=read_f(w,a+1),z=read_f(w,a+2)
         def int shape=int(read_f(w,a+10))
         ;; Bound the live pose, never the body's original exhibit.
         def f64 r=shape==st.FIELD ? 0.423 : read_f(w,a+7)+read_f(w,a+8)+read_f(w,a+9)
         if shape!=st.HULL && !gfx.world_box_visible(x,y,z,r,r,r,true) { i+=1 continue }
         mut list look=[tones[i%tones.len],5,0.6]
         if s.contains("paint") { look=_contact_paint(w,a) }
         i+=1
         def list tint=look[0]
         def int kind=int(look[1])
         def f64 rough=float(look[2])
         def list q=[read_f(w,a+23),read_f(w,a+24),read_f(w,a+25),read_f(w,a+26)]
         ;; A resting body writes the same vertices as last frame: replay them.
         def list key=[shape,x,y,z,q,read_f(w,a+7),read_f(w,a+8),read_f(w,a+9),tint,kind,rough,load64(w,(a+33)*8)]
         def int run=-1-a
         if solid.replay(run,key) { continue }
         ;; Reserve once so a batch boundary cannot defeat the retained
         ;; geometry cache on every shadow cascade and subsequent colour pass.
         if shape==st.FIELD { solid.reserve(36*10*6) }
         def int started=solid.mark()
         if shape==st.SPHERE { _ball(x,y,z,read_f(w,a+7),tint,kind,rough) }
         elif shape==st.HULL { _hull(w,a,x,y,z,q,tint) }
         ;; The contact bay's rings are field bodies: a torus, bore along z.
         elif shape==st.FIELD { _ring(x,y,z,q,0.348,0.074,tint,kind,rough) }
         else {
            def f64 qx=float(q[0]),qy=float(q[1]),qz=float(q[2]),qw=float(q[3])
            def r=[1.0-2.0*(qy*qy+qz*qz),2.0*(qx*qy+qw*qz),2.0*(qx*qz-qw*qy)]
            def u=[2.0*(qx*qy-qw*qz),1.0-2.0*(qx*qx+qz*qz),2.0*(qy*qz+qw*qx)]
            def f=[2.0*(qx*qz+qw*qy),2.0*(qy*qz-qw*qx),1.0-2.0*(qx*qx+qy*qy)]
            solid.box_material([x,y,z],r,u,f,2.0*read_f(w,a+7),2.0*read_f(w,a+8),2.0*read_f(w,a+9),tint,kind,rough)
         }
         solid.keep(run,key,started)
      }
   }
}

;; The contact bay's finishes (museum/bay.ny, design.ny surfaces),
;; told apart by where each body started: [tint, material kind, roughness]
;; with kind 5 paint, 6 metal.
fn _finish(str name) list {
   if name=="bronze" { return [[0.47,0.21,0.092,1.0],6,0.32] }
   if name=="copper" { return [[0.75,0.25,0.11,1.0],6,0.26] }
   if name=="white" { return [[0.79,0.82,0.81,1.0],5,0.62] }
   if name=="cobalt" { return [[0.035,0.13,0.54,1.0],5,0.24] }
   if name=="ochre" { return [[0.83,0.43,0.16,1.0],5,0.82] }
   [[0.26,0.49,0.40,1.0],5,0.82]
}

fn _contact_paint(ptr w,int a) list {
   def int shape=int(read_f(w,a+10))
   def f64 sx=read_f(w,a+42),sy=read_f(w,a+43),sz=read_f(w,a+44)
   ;; Drop balls 0, 1, 2 start 1.32, 1.58 and 1.96 m up: bronze, white, copper.
   if shape==st.SPHERE { return _finish(sy<1.45 ? "bronze" : (sy<1.8 ? "white" : "copper")) }
   ;; Rings from the wall out: cobalt, bronze, white.
   if shape==st.FIELD { return _finish(sz< -12.1 ? "cobalt" : (sz< -11.6 ? "bronze" : "white")) }
   ;; The stack: rows of 0.46 m from 0.33 m up, columns 0.487 m apart from
   ;; x 17.17, shifted half a block a row; columns 0 and 2 ochre, 1 and 3 sage.
   def int row=int((sy-0.33)/0.46+0.5)
   def int col=int((sx-17.17-0.2435*float(row))/0.487+0.5)
   _finish(col%2==0 ? "ochre" : "sage")
}
