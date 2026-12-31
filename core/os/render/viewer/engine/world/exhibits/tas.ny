;; Input-driven walking routes. Keep screenshot teleportation in tour.ny.
module core.os.render.viewer.engine.world.exhibits.tas(route,step,drive,lens)
use core
use core.common as cmn
use core.str as str
use core.math (sqrt,atan2,sin,cos,abs,exp)
use core.math.nav.grid as grid
use core.math.physics.trace as cast
use core.math.physics.bvh (low,high)
use core.math.physics.controller as controller
use core.math.parse.data.json (json_decode)
use core.math.parse.3d.gltf as gltf
use core.os.render.viewer.engine.world.exhibits.plan as plan

fn _point(str name,list cameras) list {
   for camera in cameras {
      if camera.get("name","")==name {
         def m=camera.get("world_matrix",[])
         if m.len>=16 { return [float(m[12]),float(m[14]),atan2(-float(m[8]),float(m[10]))*57.2957795] }
      }
   }
   def station=plan.station(name)
   if station.len==5 { return [station[0],station[2],station[3]] }
   def p=json_decode("["+name+"]")
   if !is_list(p) || p.len!=2 { return [] }
   for v in p { if !is_int(v) && !is_float(v) { return [] } }
   [float(p[0]),float(p[1])]
}

fn route(str spec,list cameras=[]) dict {
   "Resolve each destination once per map load. A cue belongs to the leg approaching it."
   mut list legs=[]
   for item in spec.split(";") {
      def fields=str.strip(item).split(":")
      def name=str.strip(fields[0])
      def action=fields.len==2 ? str.strip(fields[1]) : "run"
      def p=_point(name,cameras)
      if p.len<2 || fields.len>2 || (action=="look" && p.len<3) || !(action=="run" || action=="climb" || action=="kick" || action=="fly" || action=="look" || action=="front" || action=="back" || action=="jump" || action=="dash" || action=="roll" || action=="burst") {
         print("[tas] invalid destination or action",item)
         return {}
      }
      legs=legs.append([p[0],p[1],action,name,p.get(2,0.0)])
   }
   {"legs":legs,"index":0,"elapsed":0.0,"ticks":0}
}

;; Only build a local grid on obstruction. Its forward axis points along
;; the requested leg, so the search has equal clearance on either side.
fn _detour(ptr q,ptr tree,f64 x,f64 y,f64 z,f64 fx,f64 fz,f64 distance) list {
   def int mid=12,last=int(low(16.0,distance*2.0+0.5))
   def ptr g=grid.grid_new(25,21)
   if !g { return [] }
   for j in range(21) {
      for i in range(25) {
         def f64 a=float(i-mid)*0.5,b=float(j-4)*0.5
         def f64 px=x+fx*b-fz*a,pz=z+fz*b+fx*a
         ;; Crossing sweeps see thin vertical walls even when a vertical
         ;; probe would run parallel to them.
         if cast.capsule(q,tree,px-0.42,y+0.25,pz,0.84,0.0,0.0,0.33,0.98) ||
         cast.capsule(q,tree,px,y+0.25,pz-0.42,0.0,0.0,0.84,0.33,0.98) ||
         !cast.ray(q,tree,px,y+0.3,pz,0.0,-1.15,0.0) {
            grid.grid_set(g,i,j,0)
         }
      }
   }
   grid.grid_set(g,mid,4,1)
   def path=grid.smooth(g,grid.astar(g,mid,4,mid,4+last))
   grid.grid_free(g)
   mut list points=[]
   for k in range(1,path.len) {
      def int cell=int(path[k])
      def f64 a=float(cell%25-mid)*0.5,b=float(cell/25-4)*0.5
      points=points.append([x+fx*b-fz*a,z+fz*b+fx*a])
   }
   points
}

fn _turn(dict run,f64 delta,f64 limit,f64 dt) f64 {
   ;; Accelerate into the turn, then brake as the camera lines up.
   ;; Movement below stays in world space while the view catches up.
   def f64 target=low(limit,high(-limit,delta*8.0))
   def f64 old=float(run.get("turn_rate",0.0))
   def f64 change=limit*6.0*dt
   mut f64 rate=old+low(change,high(-change,target-old))
   if rate*delta<0.0 { rate=0.0 }
   run["turn_rate"]=rate
   low(abs(delta),high(-abs(delta),rate*dt))
}

fn step(dict run,dict body,dict sim,ptr q,ptr tree,f64 dt) bool {
   "Produce one controller input. Never write the player's transform."
   def legs=run.get("legs",[])
   mut int i=int(run.get("index",0))
   run["trigger"]=false
   if i>=legs.len { return false }
   for key in ["key_w","key_s","key_a","key_d","key_space","key_z","key_shift","dash"] { sim[key]=false }
   sim["move_x"]=0.0 sim["move_y"]=0.0
   def f64 x=float(body["x"]),z=float(body["z"]),y=float(body["y"])
   mut list leg=legs[i]
   mut f64 dx=float(leg[0])-x,dz=float(leg[1])-z
   mut f64 dist=sqrt(dx*dx+dz*dz)
   ;; A burst faces a map point without walking to it. Let the regular
   ;; weapon controller own recoil, ammunition, hits and the reload pose.
   if leg[2]=="burst" {
      run["engaged"]=true
      def f64 time=float(run["elapsed"])
      def f64 yaw=float(body["yaw"]),angle=atan2(dx,-dz)-yaw*0.01745329252
      def f64 error=atan2(sin(angle),cos(angle))*57.2957795
      sim["yaw"]=yaw+_turn(run,error,165.0,dt)
      sim["target_yaw"]=sim["yaw"]
      ;; Ease onto the centre of the plaster, then sight down to the pods.
      if run.get("course",false) {
         def f64 goal=abs(float(leg[0]))<0.5 ? -3.0 : -17.0
         sim["pitch"]=float(body["pitch"])+(goal-float(body["pitch"]))*(1.0-exp(-9.0*dt))
      }
      def f64 dir_sign=(i%2)==0 ? 1.0 : -1.0
      if run.get("strafe",false) {
         sim["move_x"]=dir_sign*0.44*sin(time*1.95+0.4)
         sim["move_y"]=time<0.65 ? 0.30 : 0.0
      }
      sim["aim"]=time>=0.12 && time<2.05
      sim["fire"]=abs(error)<3.5 && ((time>=0.36 && time<1.12) || (time>=1.34 && time<1.98))
      run["trigger"]=sim["fire"] && !run.get("firing",false)
      run["firing"]=sim["fire"]
      def f64 hold_t=i==1 ? 3.25 : 2.55
      if time<hold_t {
         run["elapsed"]=time+dt run["ticks"]=int(run["ticks"])+1
         return true
      }
      dist=0.0
   }
   if leg[2]=="look" && (dist<0.50 || run.get("viewing",false)) {
      def f64 hold=float(run.get("hold",0.0)),limit=float(run.get("hold_ms",3100.0))/1000.0
      if hold<limit {
         if hold==0.0 {
            run["viewing"]=true
            print("[tas] view",leg[3],run["ticks"])
         }
         def f64 yaw=float(body["yaw"]),angle=(float(leg[4])-yaw)*0.01745329252
         def f64 delta=atan2(sin(angle),cos(angle))*57.2957795
         sim["yaw"]=yaw+_turn(run,delta,97.0,dt)
         sim["target_yaw"]=sim["yaw"]
         run["hold"]=hold+dt run["ticks"]=int(run["ticks"])+1
         return true
      }
      run["hold"]=0.0 run["viewing"]=false dist=0.0
   }
   ;; A flight cue points the initial run and measures the shot from lift-off.
   ;; Triple tap to launch. Space on the fourth press sustains the boot jets.
   if leg[2]=="fly" && run.contains("air_time") {
      def f64 t=float(run["air_time"])
      ;; The court take ends at 960 frames. Keep driving the jets at 60 Hz
      ;; through the fade, then report completion on its final step.
      def bool finish=run.get("course",false) && int(run.get("finish_tick",0))>0
      if finish ? int(run["ticks"])<int(run["finish_tick"])-1 : t<4.2 {
         sim["key_space"]=t>=0.35
         sim["key_shift"]=true
         sim["yaw"]=body["yaw"]
         sim["pitch"]=body["pitch"]
         sim["move_x"]=t>1.3 && t<1.6 ? 0.26 : 0.0
         run["air_time"]=t+dt run["ticks"]=int(run["ticks"])+1
         return true
      }
      run.remove("air_time")
      dist=0.0
   }
   if dist<0.50 {
      i+=1
      run["index"]=i run["elapsed"]=0.0 run["cue"]=0 run["path"]=[] run["next"]=0
      if i>=legs.len {
         print("[tas] complete",i,"legs",run["ticks"],"ticks")
         return true
      }
      leg=legs[i]
      dx=float(leg[0])-x dz=float(leg[1])-z dist=sqrt(dx*dx+dz*dz)
      if dist<0.01 || leg[2]=="burst" {
         ;; A stationary transition still feeds one fixed step to the
         ;; controller. Keep that step on the capture clock.
         run["ticks"]=int(run["ticks"])+1
         return true
      }
   }
   def f64 age=float(run["elapsed"])
   run["ticks"]=int(run["ticks"])+1 run["elapsed"]=age+dt
   if age>high(10.0,float(run.get("limit",10.0))) {
      print("[tas] blocked",leg[3],"at",x,z)
      run["index"]=legs.len run["blocked"]=true
      return true
   }
   if age==0.0 { run["limit"]=8.0+dist/2.0 run["check"]=0.0 }
   mut list path=run.get("path",[])
   mut int next=int(run.get("next",0))
   def bool grounded=body.get("ground",false)
   ;; On a jump leg with a low hurdle, defer the jump until the hands
   ;; can reach the lip. The controller owns the vault and clearance tests.
   def hurdle=leg[2]=="jump" && grounded && int(run["cue"])==0 &&
   cast.sphere(q,tree,x,y+0.12,z,dx/dist*low(dist,5.5),0.0,dz/dist*low(dist,5.5),0.04) &&
   !cast.sphere(q,tree,x,y+0.92,z,dx/dist*low(dist,5.5),0.0,dz/dist*low(dist,5.5),0.04)
   if hurdle || leg[2]=="climb" {
      path=[] next=0 run["path"]=[] run["next"]=0
   } elif grounded && age>=float(run["check"]) {
      run["check"]=age+0.2
      def f64 reach=low(5.5,dist)/dist
      if !cast.capsule(q,tree,x,y+0.2,z,dx*reach,0.0,dz*reach,0.31,1.0) {
         path=[] next=0
      } elif next>=path.len || cast.capsule(q,tree,x,y+0.2,z,float(path[next][0])-x,0.0,float(path[next][1])-z,0.30,1.0) {
         path=_detour(q,tree,x,y,z,dx/dist,dz/dist,dist)
         next=0
         if path.len==0 { run["check"]=age+0.65 }
      }
      run["path"]=path run["next"]=next
   }
   while next<path.len {
      def f64 wx=float(path[next][0])-x,wz=float(path[next][1])-z
      if wx*wx+wz*wz>0.16 { dx=wx dz=wz break }
      next+=1 run["next"]=next
   }
   def f64 rad=0.017453292519943295
   def f64 desired=atan2(dx,-dz)/rad,old=float(body["yaw"])
   def f64 diff=desired-old
   def f64 delta=atan2(sin(diff*rad),cos(diff*rad))/rad
   def bool viewing=leg[2]=="look"
   ;; Let the feet steer independently of the view as the runner
   ;; leaves the wall. Turning the full boom into the panel at this
   ;; point collapses the lens against the runner for several frames.
   def bool leaving=leg[2]=="kick" && age<0.30
   def bool approach=i+1<legs.len && legs[i+1][2]=="kick" && dist<4.2
   def f64 rate=leaving || approach ? 10.0 : (viewing ? 96.0 : 320.0)
   def f64 yaw=old+_turn(run,delta,rate,dt)
   sim["yaw"]=yaw sim["target_yaw"]=yaw
   def f64 speed=viewing ? low(0.94,dist*0.68) : (next<path.len ? 0.72 : low(1.0,dist*0.9))
   sim["move_x"]=sin((desired-yaw)*rad)*speed
   sim["move_y"]=cos((desired-yaw)*rad)*speed
   sim["key_shift"]=!viewing && next>=path.len && dist>1.3
   def str action=leg[2]
   def int cue=int(run.get("cue",0))
   ;; Lift the sight line from the broken boards to the Hall doors.
   if action=="front" && i>0 && legs[i-1][2]=="burst" {
      sim["pitch"]=low(-6.0,float(body["pitch"])+dt*12.0)
   }
   if action=="kick" {
      ;; Release the wall with a fresh jump press before the next deck.
      if cue==0 && controller.wall_live(body) { sim["key_space"]=true run["cue"]=1 }
      return true
   }
   if action=="climb" {
      ;; Run straight at the panel and hold jump through the scramble.
      if dist<4.7 && abs(delta)<22.0 { sim["key_space"]=true }
      return true
   }
   if action=="fly" {
      if body.get("gliding",false) { run["air_time"]=0.0 return true }
      sim["pitch"]=low(13.0,float(body["pitch"])+dt*38.0)
      if age>=0.20 && grounded && cue==0 {
         run["launch"]=age run["cue"]=1 sim["key_space"]=true
      } elif cue==1 {
         def f64 since=age-float(run["launch"])
         sim["key_space"]=(since>=0.24 && since<0.31) || (since>=0.48 && since<0.55)
      }
      return true
   }
   if hurdle && !cast.sphere(q,tree,x,y+0.12,z,dx/dist*0.68,0.0,dz/dist*0.68,0.04) { return true }
   if cue==0 && !viewing && action!="run" && grounded && age>=0.18 && abs(delta)<20.0 && next>=path.len && dist>2.2 {
      sim["dash"]=action=="dash"
      sim["key_z"]=action=="roll"
      sim["key_space"]=action=="jump" || action=="front" || action=="back"
      run["cue"]=1 run["launch"]=age
   } elif cue==1 && !grounded && (action=="front" || action=="back") && age-float(run["launch"])>=0.065 {
      sim["key_z"]=true sim["move_y"]=action=="back" ? -1.0 : 1.0
      run["cue"]=2
   }
   true
}

fn drive(dict state,dict data,dict sim,ptr q,ptr tree,f64 dt) {
   "Opt-in TAS preview, fixed 60 Hz player simulation with bounded fast forward."
   def body=state["player"]
   if !body.contains("tas") {
      def spec=cmn.env_trim("NY_TAS")
      body["tas"]=spec.len>0 && cmn.env_trim("NY_TOUR").len==0 ? route(spec,gltf.gltf_camera_instances(data)) : {}
      if body["tas"].len>0 {
         def int requested=cmn.env_int_clamped("NY_TAS_STEPS",1,0,600)
         body["tas"]["steps"]=requested==0 ? 600 : requested
         body["tas"]["hold_ms"]=float(cmn.env_int_clamped("NY_TAS_HOLD_MS",3100,100,10000))
         body["tas"]["camera"]=float(cmn.env_int_clamped("NY_TAS_BOOM_CM",0,0,800))*0.01
         body["tas"]["course"]=cmn.env_truthy("NY_TAS_COURSE")
         body["tas"]["finish_tick"]=cmn.env_int_clamped("NY_TAS_FINISH_TICK",0,0,216000)
         body["tas"]["strafe"]=cmn.env_truthy("NY_TAS_STRAFE")
         body["tas"]["audit"]=cmn.env_int_clamped("NY_TAS_AUDIT",0,0,1)
         print("[tas] begin",body["x"],body["z"],body["tas"]["audit"])
         state["shoulder"]=1
      }
   }
   def run=body["tas"]
   if run.len==0 || int(run["index"])>=run["legs"].len {
      controller.advance(body,q,tree,sim,dt)
      return
   }
   if dt<=0.0 { return }
   for tick in range(int(run["steps"])) {
      if !step(run,body,sim,q,tree,1.0/60.0) { break }
      if int(run["index"])<run["legs"].len && run["legs"][int(run["index"])][2]=="fly" {
         state["wings"]=true body["wings"]=true
      }
      if run.get("trigger",false) { state["trigger"]=true }
      controller.advance(body,q,tree,sim,1.0/60.0)
      if int(run["audit"])==1 {
         if int(run["ticks"])%6==0 {
            print("[tas] sample",run["ticks"],body["x"],body["z"],body["wall"],body.get("vault",false),body["roll"],body.get("flip",0.0),body.get("flip_kind",0.0),body.get("dashes",0),body["y"],body.get("scramble",0.0),body["mantle"],body.get("gliding",false),body.get("rocket",0.0))
         }
      }
   }
}

fn lens(dict b,ptr q,ptr tree,list eye,f64 dt) list {
   "Optional full-body capture camera. Never move the gameplay eye or firing ray."
   def run=b.get("tas",{})
   def f64 boom=float(run.get("camera",0.0))
   if boom<1.0 { return eye }
   ;; Move closer as the wings open, easing with the actual pose weight.
   def f64 fly=low(1.0,high(0.0,float(b.get("fly_w",0.0))))
   ;; Let the launch read from behind, then arc to a three-quarter view.
   ;; Only the capture lens rotates. Glider steering keeps its own heading.
   def f64 u=low(1.0,float(run.get("orbit",0.0))+high(0.0,dt)*0.46)
   run["orbit"]=fly>0.0 ? u : 0.0
   def f64 arc=u*u*(3.0-2.0*u)*fly
   ;; Start broadside to the run wall. Let the lens follow the kick back
   ;; into chase position before the first roll, without steering the body.
   def f64 exit=run.get("course",false) ? low(1.0,high(0.0,(float(run["ticks"])-84.0)/113.0)) : 1.0
   def f64 side=1.0-exit*exit*(3.0-2.0*exit)
   ;; The city is north of the launch vector. Turn the lens inwards
   ;; to follow the rooftops while leaving the flight controls untouched.
   def bool court=run.get("course",false)
   ;; Follow the city as it moves from ahead of the runner to the side.
   ;; The second arc is deliberately slow to keep the horizon readable.
   def f64 coast=low(1.0,high(0.0,(float(run["ticks"])-1668.0)/250.0))
   def f64 bank=coast*coast*(3.0-2.0*coast)
   run["lens_yaw"]=arc*(court ? -47.0-32.0*bank : 48.0)-61.0*side
   run["lens_pitch"]=arc*(court ? -20.0-6.0*bank : -17.0)+3.0*side
   def f64 focus=float(run.get("focus",0.0))
   def f64 target=run.get("course",false) ? float(b.get("aim",0.0)) : 0.0
   def f64 push=focus+(target-focus)*(1.0-exp(-5.0*high(dt,0.0)))
   run["focus"]=push
   def f64 distance=boom*(1.0-0.40*fly-(court ? 0.48 : 0.55)*push)
   def f64 shoulder=0.61-0.31*fly+0.38*push-0.43*side
   def f64 yaw=(float(b["yaw"])+float(run["lens_yaw"]))*0.01745329252,pitch=(float(b["pitch"])+float(run["lens_pitch"]))*0.01745329252
   def f64 x=float(b["x"]),y=float(b["y"])+0.87,z=float(b["z"])
   def f64 dx=shoulder*cos(yaw)-distance*sin(yaw)*cos(pitch)
   def f64 dy= -distance*sin(pitch)
   def f64 dz=shoulder*sin(yaw)+distance*cos(yaw)*cos(pitch)
   mut f64 reach=1.0
   if q && tree && cast.sphere(q,tree,x,y,z,dx,dy,dz,0.13) { reach=high(0.0,cast.fraction(q)-0.015) }
   def f64 prev=float(run.get("reach",reach))
   if reach>prev { reach=reach-(reach-prev)*exp(-9.0*high(dt,0.0)) }
   run["reach"]=reach
   [x+dx*reach,y+dy*reach,z+dz*reach]
}
