;; A rope. It only pulls when taut, so the body swings under the anchor as a
;; pendulum; holding the button reels it in, which turns the swing into a
;; rising arc. The controller retains ownership of all displacement.
;; Latched (the play input): a press fires and the line stays on until the
;; next press; it keeps its length, so the body swings, and only the reel
;; input (right button) winches it in, up to the anchor.
module core.math.physics.tether(sample,pull,aim)
use core
use core.math (sin,cos,sqrt,exp)
use core.math.physics.trace as cast
use core.math.physics.bvh (low,high)
use core.common as cmn

;; Capture aid: NY_HOOK="x,y,z" makes every grapple press hook that point,
;; so a swing can be filmed without aiming. Unset, nothing changes.
;; Fastest swing, and the most speed that is kept after letting go.
def f64 FLING=30.0
mut list _forced=[]
mut bool _forced_read=false

fn _forced_spot() list {
   if !_forced_read {
      _forced_read=true
      def str spec=cmn.env_trim("NY_HOOK")
      if spec.len>0 {
         def parts=spec.split(",")
         if parts.len==3 { _forced=[to_str(parts[0]).atof(),to_str(parts[1]).atof(),to_str(parts[2]).atof()] }
      }
   }
   _forced
}

fn sample(dict b,ptr q,ptr tree,bool button,f64 reach,bool latch=false,bool reel=false) {
   def bool pressed=button && !b.get("hook_down",false)
   b["hook_down"]=button
   b["hook_latch"]=latch
   b["reel"]=latch && reel
   ;; Latched, a press while hooked lets go; otherwise the line holds.
   mut bool down=button
   if latch { down=b.get("hook",false) ? !pressed : pressed }
   if !down || b.get("swimming",false) || b.get("gliding",false) || b.get("recovery",0) ||
   float(b["mantle"])>0.0 || float(b["roll"])>0.0 || float(b["prone"])>0.2 {
      ;; Letting go in the air throws the body on along its arc: more the
      ;; faster it goes, with a lift that is largest on the way up.
      if b.get("hook",false) && !down && !b.get("ground",false) {
         def f64 vx=float(b.get("vx",0.0)),vy=float(b["vy"]),vz=float(b.get("vz",0.0))
         if latch {
            def f64 s=sqrt(vx*vx+vy*vy+vz*vz),k=s>3.0 ? 1.0+low(4.0,0.20*s)/s : 1.0
            b["vx"]=vx*k b["vz"]=vz*k
            if vy> -6.0 { b["vy"]=vy*(vy>0.0 ? k : 1.0)+1.8+1.4*low(1.0,high(0.0,s/14.0)) }
            b["fling"]=low(FLING,s*k)
         } elif vy> -4.0 { b["vy"]=vy+1.6 }
      }
      b["hook"]=false
      return
   }
   if !pressed && !b.get("hook",false) { return }
   def f64 x=float(b["x"]),y=float(b["y"])+1.42-0.62*float(b["crouch"]),z=float(b["z"])
   if pressed {
      def spot=aim(b,q,tree,reach)
      if spot.len<3 { return }
      b["anchor"]=[float(spot[0]),float(spot[1]),float(spot[2])]
      def f64 ax=float(spot[0])-x,ay=float(spot[1])-y+0.48,az=float(spot[2])-z
      b["rope"]=sqrt(ax*ax+ay*ay+az*az)
      ;; A near anchor is reeled all the way in (a ledge to climb to); a far
      ;; one leaves the body hanging 5.5 m below it to swing.
      b["hang"]=high(1.8,low(5.5,float(b["rope"])-8.0))
      b["hook_time"]=0.0
      b["hook"]=true
      b["hook_aim"]=[]
      if b.get("glide_trace",false) { print("[hook] attach",float(spot[0]),float(spot[1]),float(spot[2]),"ground",b.get("ground",false),"y",float(b["y"])) }
   }
   ;; A blocked line detaches. Re-grabbing requires a new press.
   def at=b["anchor"]
   def f64 dx=float(at[0])-x,dy=float(at[1])-y,dz=float(at[2])-z
   def f64 d=sqrt(dx*dx+dy*dy+dz*dz)
   ;; The line may wrap what it is hooked to (a rock swung past) without
   ;; snapping. It is cut only by something held within 1.2 m of the
   ;; player for 0.3 s, such as a wall walked into with the line behind it.
   def bool near=cast.sphere(q,tree,x,y,z,dx,dy,dz,0.02) && d*cast.fraction(q)<1.2 && d*(1.0-cast.fraction(q))>1.5
   b["hook_block"]=near ? float(b.get("hook_block",0.0))+1.0/60.0 : 0.0
   def bool blocked=float(b["hook_block"])>0.3
   ;; Latched, reaching the anchor hangs there; only a press lets go.
   if (d<1.35 && !latch) || d>reach+2.0 || blocked {
      if b.get("glide_trace",false) { print("[hook] drop d",d,"blocked",blocked) }
      b["hook"]=false
   }
}

;; Aim assist: the crosshair ray first, then four rings of rays out to
;; about 15 degrees. The nearest ring with a usable surface wins, and
;; inside a ring the highest point, so a small rock beside the crosshair
;; is caught before the ground under it. In the air an anchor may sit a
;; little below the eye; on foot it may not, so the floor is never hooked.
fn aim(dict b,ptr q,ptr tree,f64 reach) list {
   if _forced_spot().len==3 { return _forced }
   def f64 x=float(b["x"]),y=float(b["y"])+1.42-0.62*float(b["crouch"]),z=float(b["z"])
   def f64 yaw=float(b["yaw"])*0.01745329252,pitch=float(b["pitch"])*0.01745329252
   def f64 fx=sin(yaw)*cos(pitch),fy=sin(pitch),fz= -cos(yaw)*cos(pitch)
   def f64 rx=cos(yaw),rz=sin(yaw)
   def f64 ux= -rz*fy,uy=rz*fx-rx*fz,uz=rx*fy
   def f64 floor_drop=b.get("ground",false) ? -0.5 : -2.5
   def rings=[0.0,0.055,0.11,0.18,0.27]
   mut ring=0
   while ring<5 {
      def f64 spread=float(rings[ring])
      mut best=[]
      mut f64 top= -1.0e9
      def int count=ring==0 ? 1 : 8
      mut k=0
      while k<count {
         def f64 a=6.283185307*float(k)/float(count)+(ring==2 ? 0.3927 : 0.0)
         mut f64 dx=fx+spread*(cos(a)*rx+sin(a)*ux)
         mut f64 dy=fy+spread*sin(a)*uy
         mut f64 dz=fz+spread*(cos(a)*rz+sin(a)*uz)
         def f64 n=reach/high(0.0001,sqrt(dx*dx+dy*dy+dz*dz))
         dx=dx*n dy=dy*n dz=dz*n
         if cast.sphere(q,tree,x,y,z,dx,dy,dz,0.045) {
            def f64 t=cast.fraction(q)
            if t*reach>=1.6 && t*dy>=floor_drop && y+t*dy>top {
               top=y+t*dy
               best=[x+t*dx,y+t*dy,z+t*dz]
            }
         }
         k+=1
      }
      if best.len==3 { return best }
      ring+=1
   }
   []
}

fn pull(dict b,f64 vx,f64 vy,f64 vz,f64 dt,f64 wx=0.0,f64 wz=0.0) list {
   def at=b["anchor"]
   def f64 x=float(at[0])-float(b["x"]),y=float(at[1])-float(b["y"])-0.94,z=float(at[2])-float(b["z"])
   def f64 d=high(0.001,sqrt(x*x+y*y+z*z))
   def f64 nx=x/d,ny=y/d,nz=z/d
   def f64 held=float(b.get("hook_time",0.0))+dt
   b["hook_time"]=held
   ;; Reel in, a little faster off the ground and in the first 0.25 s so a
   ;; press bites at once; never shorter than 1.8 m.
   ;; A long line reels fast, a short one slowly, so a far anchor is reached
   ;; in an arc and a near one swings: 12.5 m/s at 19 m, 6 m/s at 4.5 m.
   def bool swing=b.get("hook_latch",false) && !b.get("on_rope",false)
   def f64 reel=(swing ? 6.5+0.62*d : 4.0+0.45*d)*(b.get("ground",false) || held<0.25 ? 1.15 : 1.0)
   ;; Never more than 0.35 m shorter than the body is far: a body held back
   ;; by the ground would otherwise bank slack and be flung when it lets go.
   ;; Reeling stops at the hang length, so close in the body swings under
   ;; the anchor instead of being winched into it.
   ;; Once hanging the length is fixed: taking in slack on every inward swing
   ;; would spin the body up into loops over the anchor.
   def f64 was=float(b.get("rope",d)),hang=float(b.get("hang",5.5))
   def bool latch=b.get("hook_latch",false)
   def bool winch=latch && b.get("reel",false)
   mut f64 rope=was<=hang ? was : high(hang,high(d-0.35,low(was,d+0.5)-reel*dt))
   ;; Latched, the length holds until the reel winches it, then all the way
   ;; in to 1.8 m below the anchor, so the body is carried up to it.
   if latch { rope=winch ? high(1.8,high(d-0.35,low(was,d+0.5)-reel*dt)) : was }
   b["rope"]=rope
   if b.get("glide_trace",false) { print("[rope] d",d,"rope",rope,"pos",float(b["x"]),float(b["y"]),float(b["z"]),"v",vx,vy,vz) }
   mut f64 ux=vx,uy=vy,uz=vz
   def f64 came=sqrt(vx*vx+vy*vy+vz*vz)
   ;; Off the ground the first pull is a hop toward the line, not a yank.
   if b.get("ground",false) && ny>0.2 && !latch { uy=high(uy,5.5*ny) }
   ;; A winch is a launch: off the ground at once, then along the line
   ;; rather than sagging under it, so a long low line does not drag the
   ;; body over the floor.
   if winch {
      if b.get("ground",false) && ny> -0.3 { uy=high(uy,4.0+3.0*high(0.0,ny)) }
      def f64 on=ux*nx+uy*ny+uz*nz
      def f64 sx=ux-nx*on,sy=uy-ny*on,sz=uz-nz*on
      if sy<0.0 { def f64 k=1.0-exp(-6.0*dt) ux-=sx*k uy-=sy*k uz-=sz*k }
   }
   if d>rope {
      ;; Taut: the body must close on the anchor at least as fast as the
      ;; slack asks. A floor, not a push, so a blocked body never banks speed.
      def f64 inward=ux*nx+uy*ny+uz*nz
      mut bool reeling=was>hang
      if latch { reeling=winch }
      mut f64 want=low(3.0,(d-rope)*9.0)
      if reeling { want+=reel }
      if inward<want { def f64 add=want-inward ux+=nx*add uy+=ny*add uz+=nz*add }
      if swing {
         ;; The line turns the motion, it does not eat it: what it takes out
         ;; of the fall comes back along the arc. Winching in a turning body
         ;; also spins it up, as pulling the arms in does.
         def f64 on=ux*nx+uy*ny+uz*nz,ax=ux-nx*on,ay=uy-ny*on,az=uz-nz*on,s=sqrt(ax*ax+ay*ay+az*az)
         if s>1.0 {
            def f64 spin=winch ? low(1.03,1.0+0.55*(was-rope)/rope) : 1.0,full=came*came*0.995-on*on
            mut f64 k=full>s*s ? low(1.35,sqrt(full)/s) : 1.0
            k*=spin
            ;; Going down it gathers a little more than gravity gives, up to
            ;; a good running swing, so a few passes build real speed.
            if ay<0.0 && s<17.0 && wx*wx+wz*wz>0.01 { k*=1.0+0.34*dt }
            ux=nx*on+ax*k uy=ny*on+ay*k uz=nz*on+az*k
         }
      }
   }
   ;; Steering pumps the swing: the wish direction pushes across the rope.
   def f64 along=wx*nx+wz*nz
   def f64 tx=wx-nx*along,ty=-ny*along,tz=wz-nz*along
   def f64 pump=swing ? 11.0 : 7.5
   ux+=tx*pump*dt uy+=ty*pump*dt uz+=tz*pump*dt
   ;; A zip to a near anchor eases in over its last 1.5 m, like catching a
   ;; ledge, instead of flinging the body past it when the line lets go.
   mut f64 near=hang
   mut f64 ease=1.5
   mut bool zip=hang<3.0
   if latch { near=1.8 ease=swing ? 3.0 : 8.0 zip=winch }
   if zip && d<near+ease {
      def f64 sp=sqrt(ux*ux+uy*uy+uz*uz)
      def f64 cap=swing ? 8.0+7.0*(d-near) : 5.0+3.0*(d-near)
      if sp>cap { def f64 k=cap/sp ux*=k uy*=k uz*=k }
   }
   ;; Air drag settles a hanging swing over a few passes.
   mut bool settle=rope<=hang && hang>3.0
   mut f64 drag=0.4
   if latch { settle=!winch drag=0.2 }
   ;; A line in use loses next to nothing; only a body left to hang comes to rest.
   if swing { drag=came>5.0 || wx*wx+wz*wz>0.01 ? 0.03 : 0.35 }
   if settle { def f64 k=exp(-drag*dt) ux*=k uy*=k uz*=k }
   ;; Keep the swing fast but bounded; a long winch may go faster.
   def f64 speed=sqrt(ux*ux+uy*uy+uz*uz)
   mut f64 top=20.0
   if winch { top=30.0 }
   if swing { top=winch ? 34.0 : FLING }
   if speed>top { def f64 k=top/speed ux*=k uy*=k uz*=k }
   if swing { b["fling"]=low(FLING,speed) }
   [ux,uy,uz]
}
