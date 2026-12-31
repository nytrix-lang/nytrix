;; Museum owns one local vehicle. The solver receives normalized input and
;; borrowed collision geometry, never window events, render or sound handles.
module core.os.render.viewer.play.museum.rally(update,draw,hud,release)
use core
use core.common as cmn
use core.math (sin,cos,sqrt,atan2,abs,exp)
use core.math.physics.vehicle as car
use core.os.render.viewer.engine.world.car.drivepad as drivepad
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qaxis)
use core.math.physics.trial as trial
use core.os.render.viewer.play.museum.pilot as pilot
use core.os.render.viewer.play.museum.traffic as traffic
use core.os.render.viewer.engine.world.parts.solid as solid
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh as tri
use core.math.physics.bvh (low,high,read_f,write_f)
use core.math.physics.trace as cast
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.matrix as matrix
use core.os.render.window.input as key
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.world.car.carview as view
use core.os.render.viewer.engine.world.car.lot as lot
use core.os.render.viewer.engine.world.car.wreck as wreck
use core.os.render.viewer.engine.world.player.hud as prompts
use core.os.render.viewer.engine.world.player.pad as buttons
use core.os.render.viewer.engine.ui.bindings as bindings
use core.os.render.viewer.engine.world.car.carfx as carfx
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.os.render.viewer.play.museum.track as course
use core.os.render.viewer.play.museum.dashboard as dash
use core.os.render.viewer.play.museum.cartune as tune
use core.os.render.viewer.play.museum.smash as smash
use core.os.render.viewer.graphics.geometry.car as shape

mut ptr _vehicle=0
mut ptr _lap=0
mut ptr _sample=0
mut int _road_kind=0
mut bool _pilot=false
mut list _corners=[]
mut list _edges=[]

fn _restart() {
   trial.release(_lap)
   _lap=trial.create()
}

fn _ghost(list world) {
   if !trial.ghost(_lap,_sample) { return }
   if _corners.len==0 {
      for i in range(8) { _corners=_corners.append([0.0,0.0,0.0]) }
      _edges=[[0,1],[1,3],[3,2],[2,0],[4,5],[5,7],[7,6],[6,4],[0,4],[1,5],[2,6],[3,7]]
   }
   mut int i=0
   while i<8 {
      def f64 side=((i&1)==0 ? -1.0 : 1.0)*(i<4 ? 0.88 : 0.68)
      def f64 along=((i&2)==0 ? -1.0 : 1.0)*(i<4 ? 1.96 : 0.95),up=i<4 ? -0.18 : 0.65
      def pt=_corners[i]
      mut int k=0
      while k<3 {
         def int u=(k+1)%3,t=(k+2)%3
         def f64 normal=read_f(_sample,6+u)*read_f(_sample,3+t)-read_f(_sample,6+t)*read_f(_sample,3+u)
         pt[k]=read_f(_sample,k)+side*read_f(_sample,3+k)+along*read_f(_sample,6+k)+up*normal
         k+=1
      }
      i+=1
   }
   gfx.set_model_matrix(world)
   def ink=[0.1,0.93,0.91,1.0]
   for edge in _edges { solid.line(_corners[int(edge[0])],_corners[int(edge[1])],ink,0.034) }
   solid.flush()
}

mut int _choice= -1

;; The side the driver uses: 1 left, -1 right. Stand clear of the swing.
mut f64 _way=1.0

fn _stand_z() f64 { dash.shell()==8 ? -0.18 : -0.92 }

fn _reach(ptr v) f64 { dash.shell()==8 ? 0.78 : high(1.66,read_f(v,spec.TRACK_F)+read_f(v,spec.WHEEL_W)*0.5+0.40) }
mut int _lane= -1
mut str _note=""
mut f64 _until=0.0

fn _notice(str text) {
   _note=text _until=_time+3.0
}

;; How high the car got on the vertical wall, this run and best.
mut f64 _peak=0.0
mut f64 _best=0.0

fn _altimeter(ptr v) {
   def w=course.wall()
   def f64 x=read_f(v,0),y=read_f(v,1)
   if abs(read_f(v,2)-float(w[1]))>30.0 || x>float(w[0])+60.0 || x<float(w[0])-float(w[2])-60.0 { return }
   if y>4.0 {
      _peak=high(_peak,y) _best=high(_best,_peak)
      _notice("Height  "+to_str(int(_peak))+" m     Best  "+to_str(int(_best))+" m")
   } elif y<2.5 && _peak>0.0 { _peak=0.0 _until=_time+6.0 }
}

fn _station(ptr v) {
   _lane=(_lane+1)%(11+course.lanes().len)
   wreck.whole(v)
   def f64 height=read_f(v,spec.HEIGHT)
   if _lane<6 {
      car.place(v,-41.0,height+0.008,course.jump_z(_lane),270.0)
      _notice("Launch   /   "+to_str(course.jumps()[_lane][0])+" degrees     W  Run-up     J  Next")
   } elif _lane==6 {
      def at=course.sky_spot()
      car.place(v,float(at[0]),height+0.02,float(at[1]),float(at[2]))
      _notice("Sky circuit   /   "+to_str(int(course.altitude()))+" m     J  Next")
   } elif _lane==7 {
      car.place(v,-109.0,height+0.024,-138.0,270.0)
      _notice("Slalom   /   Rollers, axle test and figure eight to the right")
   } elif _lane==8 {
      car.place(v,18.0,height+0.05,-140.0,90.0)
      _notice("Drift pad   /   Space  Handbrake")
   } elif _lane==10 {
      car.place(v,-112.0,height+0.008,course.jump_z(6),270.0)
      _peak=0.0
      _notice("Vertical wall   /   Flat out, nitro near the foot     J  Next")
   } elif _lane>10 {
      def at=course.lane_spot(_lane-11)
      car.place(v,float(at[0]),height+0.03,float(at[1]),float(at[2]))
      _notice("Suspension   /   "+to_str(course.lanes()[_lane-11])+"     W  Drive     J  Next")
   } else {
      car.place(v,-10.0,height+0.05,-112.0,90.0)
      _notice("Circuit   /   "+to_str(int(course.length()))+" m")
   }
   _reset_view=true
}

mut list _eye=[]
mut f64 _entry_pitch=0.0
mut list _outside=[]
mut f64 _facing=0.0
mut int _boarding=0
mut bool _bail=false
mut f64 _seat=1.0
mut list _controls=[]
mut int _mode=0
mut f64 _distance=1.0,_zoom=1.0
mut bool _trace=false
mut bool _lamps=true
mut f64 _gate=0.0
mut int _hinge_shell= -1
mut list _hinge_left=[],_hinge_right=[]
mut bool _open=false
mut int _blink=0
mut f64 _time=0.0
mut dict _orbit={}
mut f64 _heading=0.0
mut f64 _yaw_rate=0.0
mut f64 _vertical=0.0
mut f64 _vertical_rate=0.0
mut bool _reset_view=true
mut f64 _rush=0.0

;; How far the lens has been knocked down and how fast it comes back.
mut f64 _knock=0.0
mut f64 _knock_rate=0.0
mut f64 _rattle=0.0
def f64 DEG=57.29577951308232

fn _pit(ptr v) {
   smash.reset(course.props())
   def at=course.SPAWN()
   wreck.whole(v)
   car.place(v,float(at[0]),read_f(v,spec.HEIGHT)+0.04,float(at[1]),float(at[2]))
   _reset_view=true
}

mut f64 _surge=0.0
mut f64 _jolt=0.0
mut f64 _sway=0.0
mut bool _flew=false
mut f64 _air_view=0.0
mut bool _air_reverse=false
mut bool _on_arc=false
mut f64 _travel_heading=0.0

fn _shaken(ptr v,f64 dt) f64 {
   ;; A landing drops the lens on a spring; rough ground and blows rattle it.
   def bool up=car.wheels_down(v)==0 && car.airborne(v)>0.18
   if _flew && !up && car.wheels_down(v)>0 { _knock_rate-=0.34*low(9.0,read_f(v,car.STAT+6)) }
   _flew=up || (_flew && car.wheels_down(v)==0)
   mut f64 rough=0.0
   for i in range(4) { def int w=car.wheel(i) if read_f(v,w+8)>0.5 { rough=high(rough,abs(read_f(v,w+21))) } }
   _rattle+=(low(1.0,high(0.0,rough-0.7)*0.35)-_rattle)*(1.0-exp(-14.0*dt))
   _jolt*=exp(-5.5*dt)
   def f64 w=17.0,push=(_knock_rate+w*_knock)*dt
   _knock=(_knock+push)*exp(-w*dt)
   _knock_rate=(_knock_rate-w*push)*exp(-w*dt)
   tune.feel(4)*(high(-0.30,low(0.12,_knock))+0.022*_rattle*sin(_time*61.0)+0.045*_jolt*sin(_time*83.0)+0.004*low(1.0,car.speed(v)/60.0)*sin(_time*37.0))
}

fn _camera(ptr v,dict sim,ptr q,ptr tree,f64 dt,bool shop) {
   def f64 x=read_f(v,car.SHOW),y=read_f(v,car.SHOW+1),z=read_f(v,car.SHOW+2)
   def f64 speed=car.speed(v),pace=low(1.0,speed/54.0)
   def f64 yaw=atan2(car.axis_z(v,0),-car.axis_z(v,2))
   def f64 follow=car.forward_speed(v)>2.0 ? car.slip(v)*0.45 : 0.0
   ;; Follow travel through a flip. The nose reverses twice over the
   ;; jump and would otherwise haul the chase camera around the rider.
   def bool jumping=car.airborne(v)>0.04
   def f64 horizontal=read_f(v,car.VEL)*read_f(v,car.VEL)+read_f(v,car.VEL+2)*read_f(v,car.VEL+2)
   if _reset_view { _air_view=0.0 _on_arc=false }
   if jumping && !_on_arc {
      ;; Pick the chase side once. A reverse launch stays in reverse view
      ;; even when the nose passes through vertical in the middle of a flip.
      _air_reverse=car.forward_speed(v)<0.0
      _travel_heading=_reset_view ? yaw : _heading
   }
   _on_arc=jumping
   if jumping && horizontal>9.0 {
      def f64 side=_air_reverse ? -1.0 : 1.0
      _travel_heading=atan2(side*read_f(v,car.VEL),-side*read_f(v,car.VEL+2))
   }
   _air_view+=((jumping ? 1.0 : 0.0)-_air_view)*(1.0-exp(-(jumping ? 12.0 : 6.0)*dt))
   ;; Return to the chassis on the short arc as the suspension settles.
   def f64 ground=yaw-follow-0.09*read_f(v,car.SPIN+1)
   def f64 turn=atan2(sin(ground-_travel_heading),cos(ground-_travel_heading))
   def f64 goal=jumping ? _travel_heading : ground-turn*_air_view
   _surge+=(read_f(v,car.ENV+9)-_surge)*(1.0-exp(-5.0*dt))
   carfx.levels(tune.feel(5),tune.feel(6),tune.feel(7))
   if _reset_view { _orbit={} _heading=goal _yaw_rate=0.0 _vertical=y _vertical_rate=0.0 _reset_view=false }
   def f64 error=atan2(sin(goal-_heading),cos(goal-_heading))
   def f64 delta=high(-0.49,low(0.49,error))
   ;; Closed form critically damped springs, independent of display rate.
   def f64 swift=10.0*tune.feel(2)
   def f64 a=(_yaw_rate-swift*delta)*dt,b=(_vertical_rate+13.0*(_vertical-y))*dt
   _heading+=delta+(a-delta)*exp(-swift*dt)
   _yaw_rate=(_yaw_rate-swift*a)*exp(-swift*dt)
   _vertical=y+(_vertical-y+b)*exp(-13.0*dt)
   _vertical_rate=(_vertical_rate-13.0*b)*exp(-13.0*dt)
   mut f64 look=yaw,pitch=atan2(car.axis_z(v,1),sqrt(high(0.0,1.0-car.axis_z(v,1)*car.axis_z(v,1))))
   if shop || _boarding!=0 { _orbit={"yaw":0.0,"pitch":0.0} }
   else { drivepad.gaze(_orbit,sim,_mode,dt,speed) }
   def f64 pan=float(_orbit["yaw"]),tilt=float(_orbit["pitch"])
   if shop {
      _eye=view.point_out(-5.48,1.53,4.3)
      def focus=view.point_out(-0.88,0.13,-0.95)
      def diff=vec.vsub(focus,_eye)
      def f64 sx=float(diff[0]),sy=float(diff[1]),sz=float(diff[2])
      look=atan2(sx,-sz) pitch=atan2(sy,sqrt(sx*sx+sz*sz))
   } elif _mode==1 { _eye=!shape.cage(dash.shell()) ? view.point_out(0.0,0.76,0.66) : view.point_out(0.0,0.625,0.72) pitch+=tilt-0.125 look+=pan }
   elif _mode==2 {
      def p=dash.shell()==8 ? [0.0,1.04,0.08] : shape.SEAT_EYE()
      _eye=view.point_out(float(p[0]),float(p[1]),float(p[2]))
      pitch+=tilt-0.205 look+=pan
   } else {
      look=_mode==3 ? pan : _heading+pan
      def f64 road= -0.249*tune.feel(1)+low(0.12,high(-0.15,pitch*0.42))
      pitch=_mode==3 ? tilt : tilt+road+(-0.19-road)*_air_view
      _zoom+=(_distance-_zoom)*(1.0-exp(-13.0*dt))
      def f64 reach=high(dash.shell()==8 ? 1.94 : 3.12,((dash.shell()==8 ? 3.55 : 6.25)+1.15*pace+low(0.45,high(-0.40,_surge*0.030)))*tune.feel(0)*_zoom)
      ;; Keep the full boom at low angles. A ray into the ground would
      ;; otherwise retract the lens through the axle and rear bumper.
      pitch=high(-1.48,low(pitch,atan2(high(0.0,_vertical-y+0.74),reach)))
      def f64 dx= -sin(look)*reach*cos(pitch),dy=_vertical-y-sin(pitch)*reach,dz=cos(look)*reach*cos(pitch)
      def f64 k=cast.sphere(q,tree,x,y+0.74,z,dx,dy,dz,0.19) ? high(0.0,cast.fraction(q)-0.02) : 1.0
      _eye=[x+k*dx,y+0.74+k*dy,z+k*dz]
   }
   if _boarding!=0 {
      ;; Ease the lens to the open side while the player climbs over the rail.
      def f64 u=low(1.0,(1.0-_seat)*2.36),mix=u*u*u*(10.0+u*(6.0*u-15.0))
      def f64 slide=_seat*_seat*(3.0-2.0*_seat)
      def side=view.point_out((3.47+0.60*slide)*_way,0.98+0.22*slide,-1.26-0.88*slide)
      def focus=view.point_out((1.12-0.75*slide)*_way,0.39-0.12*slide,-0.46+0.31*slide)
      ;; Shorten the side shot when parked beside scenery.
      def arm=vec.vsub(side,focus)
      if cast.sphere(q,tree,focus[0],focus[1],focus[2],arm[0],arm[1],arm[2],0.13) {
         def f64 f=high(0.0,cast.fraction(q)-0.025)
         for i in range(3) { side[i]=float(focus[i])+f*float(arm[i]) }
      }
      _eye=vec.vmad(_eye,vec.vsub(side,_eye),mix)
      def f64 sx=float(focus[0])-float(side[0]),sy=float(focus[1])-float(side[1]),sz=float(focus[2])-float(side[2])
      def f64 change=atan2(sx,-sz)-look
      look+=mix*atan2(sin(change),cos(change))
      pitch+=mix*(atan2(sy,sqrt(sx*sx+sz*sz))-pitch)
      def f64 f=high(0.0,1.0-_seat/0.31),walk=f*f*(3.0-2.0*f)
      def f64 facing=_facing/DEG-look
      _eye=vec.vmad(_eye,vec.vsub(vec.vadd(_outside,[0.0,0.73,0.0]),_eye),walk)
      look+=walk*atan2(sin(facing),cos(facing))
      pitch+=walk*(_entry_pitch-pitch)
   }
   sim["yaw"]=look*DEG sim["target_yaw"]=look*DEG sim["pitch"]=pitch*DEG sim["target_pitch"]=pitch*DEG
   ;; Nitro opens the lens and rattles it a little.
   _rush+=(car.nitro(v)-_rush)*(1.0-exp(-(car.nitro(v)>0.0 ? 5.0 : 2.6)*dt))
   if _rush>0.02 && !shop && _boarding==0 {
      _eye[1]=float(_eye[1])+0.004*_rush*sin(_time*33.0) _eye[0]=float(_eye[0])+0.003*_rush*sin(_time*26.0)
   }
   if !shop && _boarding==0 { _eye[1]=float(_eye[1])+_shaken(v,dt)*(_mode==0 ? 1.0 : 0.30) }
   sim["fov_add"]=(dash.shell()==8 && _mode==0 && !shop ? -8.0*_seat : 0.0)+(pace*11.0+8.0*_rush*_rush*(3.0-2.0*_rush))*tune.feel(3)
}

fn _light(str g,bool on) { view.lit(g,on && !wreck.dead(g) && !view.hidden(g)) }

fn _beam(dict state,ptr v,bool on) {
   ;; Each working projector follows its mounting point. Toe the beams
   ;; out slightly and follow a fraction of the front wheel angle.
   if !on || !_lamps || (!view.is_lit("lamp_head_l") && !view.is_lit("lamp_head_r")) {
      if state.contains("drive_lights") { _=dict_remove(state,"drive_lights") }
      return
   }
   mut list beams=[]
   for g in ["lamp_head_l","lamp_head_r"] {
      if !view.is_lit(g) || view.hidden(g) { continue }
      def at=view.centre(g)
      def f64 x=float(at[0]),y=float(at[1]),z=float(at[2])+0.16
      def f64 side=(g=="lamp_head_l" ? 0.036 : -0.036)+0.24*read_f(v,car.ENG_STEER)
      def f64 scale=1.0/sqrt(1.0+side*side+0.075*0.075)
      def pos=[car.world_point(v,x,y,z,0),car.world_point(v,x,y,z,1),car.world_point(v,x,y,z,2)]
      mut list dir=[]
      for k in range(3) {
         dir=dir.append((car.axis_z(v,k)+side*car.axis_x(v,k)-0.075*car.axis_y(v,k))*scale)
      }
      beams=beams.append({"name":g,"type":"spot","color":[1.0,0.965,0.90],"intensity":98.0,"range":42.0,
            "outer_cone_cos":0.963,"position":pos,"direction":dir})
   }
   state["drive_lights"]=beams
}

fn _rig(ptr v,bool driving) {
   def f64 throttle=read_f(v,car.ENG_THROTTLE),brake=read_f(v,car.IN+2)
   def f64 shift=sin(3.14159265*read_f(v,car.ENG_SHIFT)/read_f(v,spec.SHIFT_TIME))
   def int gear=car.gear(v)
   ;; Clockwise for the driver is positive about the column; ENG_STEER is
   ;; positive to the left.
   _controls=[-3.2*read_f(v,car.ENG_STEER),(gear%2==1 ? 0.19 : -0.19)*(1.0-shift),float(1-int((gear-1)/2))*0.12,throttle,brake,shift,driving]
   view.lit("rotor",read_f(v,car.ENV+7)>0.42)
   for suffix in ["_l","_r"] {
      _light("roof_light"+suffix,_lamps)
      _light("lamp_head"+suffix,_lamps) _light("lamp_fog"+suffix,_lamps)
      _light("lamp_tail"+suffix,(gear<0 ? read_f(v,car.IN+1) : brake)>0.01 || read_f(v,car.IN+3)>0.5)
      _light("wing_stop"+suffix,(gear<0 ? read_f(v,car.IN+1) : brake)>0.01 || read_f(v,car.IN+3)>0.5)
      view.dim("lamp_tail"+suffix,_lamps && !wreck.dead("lamp_tail"+suffix) && !view.hidden("lamp_tail"+suffix))
      _light("reverse"+suffix,gear<0)
      _light("signal"+suffix,_blink==(suffix=="_l" ? -1 : 1) && int(_time*2.7)%2==0)
   }
   ;; Colours are blue, green, red from the top byte down.
   mut list shine=[]
   for q in [["roof_light",0xe2f2ff,2.1,0.17],["wing_stop",0x0c12ff,1.45,0.37],["lamp_head",0xe2f2ff,3.6,0.55],["lamp_fog",0xc8ecff,2.6,0.30],["lamp_tail",0x0c12ff,2.2,0.80],["reverse",0xf0f4ff,2.0,0.45],["signal",0x0070ff,2.4,0.75]] {
      for suffix in ["_l","_r"] {
         def str g=q[0]+suffix
         if view.hidden(g) || !view.is_lit(g) { continue }
         def f64 k=float(q[3])*(view.full(g) ? 1.0 : 0.28)
         for c in view.lenses(g) { shine=shine.append([c[0],c[1],c[2],c[3],c[4],c[5],q[1],high(0.05,float(c[6]))*float(q[2]),k]) }
      }
   }
   carfx.shine(shine)
}

;; Checkpoints never own the vehicle, parked cars, scene meshes or the
;; circuit. A change of car or course starts a new recording.
fn _checkpoint(any saved) any {
   if !_vehicle { return {} }
   def record=lot.record()
   def keys=["harm","fume","fuse","burnt","seed","toll","dead","pieces","boom"]
   if saved.len==0 {
      def bytes data=bytes(8*car.SIZE)
      memcpy(data,_vehicle,8*car.SIZE)
      def shot={"data":data,"view":view.checkpoint(),"eye":_eye,"controls":_controls,"time":_time,
         "mode":_mode,"distance":_distance,"seat":_seat,"boarding":_boarding,"outside":_outside,"way":_way,"gate":_gate,
         "bail":_bail,"open":_open,"facing":_facing,"lamps":_lamps,"lane":_lane}
      for key in keys { shot[key]=record.get(key,nil) }
      return shot
   }
   memcpy(_vehicle,saved["data"],8*car.SIZE)
   for key in keys { record[key]=saved.get(key,nil) }
   _eye=saved["eye"] _controls=saved["controls"] _time=float(saved["time"])
   _distance=float(saved.get("distance",1.0)) _zoom=_distance
   _mode=int(saved["mode"]) _seat=float(saved["seat"]) _boarding=int(saved["boarding"])
   _outside=saved["outside"] _way=float(saved["way"]) _gate=float(saved["gate"])
   _bail=saved["bail"] _open=saved["open"] _facing=float(saved["facing"]) _lamps=saved["lamps"] _lane=int(saved["lane"])
   _reset_view=true _jolt=0.0 _knock_rate=0.0 _knock=0.0 _until=0.0
   ;; Rewinding cannot set a course record.
   trial.cancel(_lap)
   view.restore(saved["view"]) view.frame(_vehicle)
   carfx.release()
   {}
}

fn update(dict state,dict body,dict sim,ptr q,ptr tree,f64 dt) bool {
   if !_vehicle {
      ;; The single-threaded web host shares its heap with Lab loading.
      ;; Start the circuit on approach to the pit, driving grounds or city.
      ;; Direct station jumps and automatic drives must still work.
      if comptime { os()=="web" } {
         def f64 px=float(body["x"]),pz=float(body["z"])
         def bool court=plan.in_court(px,pz)
         if (court || (px> -10.0 && px<96.0 && pz> -98.0)) && !cmn.env_truthy("NY_RALLY") && !cmn.env_truthy("NY_RALLY_PILOT") { return false }
      }
      _trace=cmn.env_truthy("NY_RALLY_TRACE")
      _vehicle=car.create(dash.initial())
      if !_vehicle { return false }
      dash.fetched(_vehicle)
      _sample=malloc(72)
      _restart()
      _road_kind=cmn.env_int_clamped("NY_RALLY_SURFACE",0,0,8)
      _pilot=cmn.env_truthy("NY_RALLY_PILOT")
      course.prepare() lot.open(dash.presets(),course.BAYS()) smash.prepare(course.props())
      view.prepare(dash.shell()) lot.start(_vehicle,dash.preset(),dash.shell()) _pit(_vehicle)
      state["driving"]=cmn.env_truthy("NY_RALLY") || _pilot
      if _pilot { _lane=8 _station(_vehicle) }
      _distance=1.0 _zoom=1.0
      _mode=cmn.env_int_clamped("NY_RALLY_CAMERA",0,0,3)
   }
   mut ptr v=_vehicle
   lot.unlink(course.tree())
   def f64 x=read_f(v,0),y=read_f(v,1),z=read_f(v,2)
   def f64 dx=float(body["x"])-x,dy=float(body["y"])-y,dz=float(body["z"])-z
   def bool close=dx*dx+dy*dy+dz*dz<9.0
   _choice=state.get("driving",false) || (close && !lot.burnt()) ? -1 : lot.nearest(body)
   def bool near=(close && !lot.burnt()) || _choice>=0
   def bool button=course.button_near(float(body["x"]),float(body["y"]),float(body["z"]))
   state["rally_near"]=near || button
   state["rally_button"]=button
   def int action=int(state.get("rally_action",0))
   def int k=_boarding==0 || (_boarding==1 && action==key.KEY_F) ? action : 0
   state["rally_action"]=0
   mut bool driving=state.get("driving",false)
   if !driving && button && k==key.KEY_F && !body.get("recovery",0) {
      course.regenerate() _restart()
      carfx.release()
      _pit(v) _lane= -1
      _notice("New course  "+to_str(course.variant()+1)+"     "+to_str(int(course.length()))+" m   /   Sky "+to_str(int(course.altitude()))+" m")
      if _trace { print("[rally] rebuilt",course.variant(),course.length(),course.altitude()) }
   } elif k==key.KEY_F && !body.get("recovery",0) && (driving || _choice>=0 || (near && car.speed(v)<2.5)) {
      if !driving {
         if _choice>=0 {
            ;; The chosen copy becomes the live car, right where it stands.
            def int n=_choice
            if lot.choosable(n) && float(lot.record()["harm"])<0.02 && dash.choose(v,n) {
               ;; Untouched for untouched: the last one is back in its bay.
               def bay=course.BAYS()[n]
               lot.worn(dash.preset(),dash.shell())
               wreck.whole(v)
               car.place(v,float(bay[0]),read_f(v,spec.HEIGHT)+0.04,float(bay[1]),270.0)
            } else {
               def ptr next=lot.choose(n)
               if next { _vehicle=next v=next dash.adopt(v,n) }
            }
            car.clear_hits(v) view.frame(v) _gate=0.0 _lane= -1
            _open=false
            _notice(lot.name(n))
            _choice= -1
         }
         _way=car.local_point(v,float(body["x"]),float(body["y"])+0.6,float(body["z"]),0)<0.0 ? -1.0 : 1.0
         _outside=[float(body["x"]),float(body["y"])+0.69,float(body["z"])]
         _facing=float(sim.get("yaw",body["feet"]))
         _entry_pitch=float(sim.get("pitch",0.0))/DEG
         _seat=0.0 _boarding=1 _bail=false
         driving=true state["driving"]=true state["trigger"]=false state["action"]=""
      } else {
         state["garage"]=false state["rally_debug"]=false
         _entry_pitch=0.0
         _boarding= -1
         _bail=car.speed(v)>0.8 || !car.grounded(v) || car.upright(v)<0.55
      }
      _reset_view=true
   }
   if _boarding!=0 {
      if _boarding<0 {
         ;; Follow the moving chassis until separation. Try the other side
         ;; when the driver side faces a wall. Lack of support is free fall.
         def ptr deck=course.tree()
         lot.link(course.tree(),tree)
         def f64 reach=_reach(v)
         def f64 yaw=atan2(car.axis_z(v,0),-car.axis_z(v,2))
         mut f64 sx= -cos(yaw)*reach,sz= -sin(yaw)*reach
         ;; Choose a clear side at the start of the exit and keep it for
         ;; the entire step. A moving car can pass a post mid-animation.
         if _seat>=1.0 {
            _way=cast.sphere(q,deck,x,y+0.36,z,sx,0.0,sz,0.25) ? -1.0 : 1.0
         }
         sx*=_way sz*=_way
         ;; Land behind the open door rather than under it.
         def f64 ax=x+sx+sin(yaw)*_stand_z(),az=z+sz-cos(yaw)*_stand_z(),depth=read_f(v,spec.HEIGHT)+1.55
         mut f64 foot=y-0.60
         if cast.sphere(q,deck,ax,y+0.74,az,0.0,-depth,0.0,0.18) && cast.normal(q,1)>0.55 {
            def f64 floor=y+0.74-depth*cast.fraction(q)
            foot=_bail ? high(foot,floor) : floor
         } else { _bail=true }
         _outside=[ax,foot+0.69,az]
         _facing=_bail ? yaw*DEG : atan2(-sx,sz)*DEG
         lot.unlink(course.tree())
      }
      _seat=low(1.0,high(0.0,_seat+float(_boarding)*dt/(_bail ? 0.32 : (_way<0.0 ? 1.62 : (_boarding<0 ? 1.22 : 1.40)))))
      if _seat>=1.0 { _boarding=0 }
      if _seat<=0.0 {
         _boarding=0 driving=false state["driving"]=false
         ;; Release seated pose and foot locks before the first walking step.
         state["player_pose"]={} state["player_key"]=[]
         for field in ["stride","crouch","prone","lean","aim","roll","slide","mantle","wall","jump","air","grace","heave","twist","bank","kick","sway"] { body[field]=0.0 }
         body["placed"]=false body["landing"]=1.0 body["low"]=false body["duck"]=false
         body["yaw"]=_facing body["feet"]=body["yaw"]
         sim["yaw"]=body["yaw"] sim["target_yaw"]=body["yaw"] sim["pitch"]=0.0 sim["target_pitch"]=0.0
         if state.contains("binding") { state["binding"]["previous"]={} }
         body["x"]=_outside[0] body["y"]=float(_outside[1])-0.69 body["z"]=_outside[2]
         body["ground"]=false sim["fov_add"]=0.0
         body["vx"]=0.0 body["vy"]=0.0 body["vz"]=0.0
         if _bail {
            body["placed"]=true body["launched"]=true
            def velocity=["vx","vy","vz"]
            for i in range(3) {
               body[velocity[i]]=car.point_speed(v,float(_outside[0]),float(_outside[1]),float(_outside[2]),i)
            }
         }
         if _trace { print("[rally] exit",_bail,_outside,body["vx"],body["vy"],body["vz"]) }
         _bail=false
         if state.contains("binding") { state["binding"]["reset_contacts"]=true }
      }
   }
   def int was=dash.preset()
   def str change=dash.update(v,state,driving ? k : 0,dt)
   lot.worn(dash.preset(),dash.shell())
   if change!="" { _notice(change) }
   if driving && _boarding==0 && !state.get("garage",false) {
      if state.get("pilot_request",false) {
         state["pilot_request"]=false
         _pilot=!_pilot
         if _pilot { _lane=8 _station(v) trial.cancel(_lap) }
      }
      if k==key.KEY_J { _station(v) }
      if k==key.KEY_R { car.right_up(v) _reset_view=true }
      if k==key.KEY_T { _pit(v) _lane= -1 }
      if k==key.KEY_C { _mode=(_mode+1)%4 _distance=1.0 _reset_view=true }
      if k==key.KEY_L { _lamps=!_lamps }
      if k==key.KEY_Q { _blink=_blink== -1 ? 0 : -1 }
      if k==key.KEY_E { _blink=_blink==1 ? 0 : 1 }
      if k==key.KEY_M { car.automatic(v,read_f(v,car.TUNE+3)<0.5) _notice(read_f(v,car.TUNE+3)>0.5 ? "Automatic gearbox" : "Manual gearbox   /   Z  Down     X  Up") }
      if k==key.KEY_Z || k==key.KEY_X { car.shift(v,k==key.KEY_X ? 1 : -1) }
      mut f64 steer=float(sim.get("drive_steer",0.0))
      if steer==0.0 {
         if sim.get("key_a",false) { steer-=1.0 }
         if sim.get("key_d",false) { steer+=1.0 }
         if steer==0.0 { steer=float(sim.get("move_x",0.0)) }
      }
      def f64 gas=sim.get("key_w",false) ? 1.0 : high(float(sim.get("drive_gas",0.0)),float(sim.get("move_y",0.0)))
      def f64 brake=sim.get("key_s",false) ? 1.0 : high(float(sim.get("drive_brake",0.0)),-float(sim.get("move_y",0.0)))
      def f64 burn=sim.get("key_shift",false) ? 1.0 : float(sim.get("drive_nitro",0.0))
      if _pilot && (gas>0.0 || brake>0.0 || steer!=0.0 || k==key.KEY_T || k==key.KEY_J) { _pilot=false }
      state["pilot_on"]=_pilot
      if !_pilot || !pilot.drive(v,_sample) {
         if lot.burnt() { car.drive(v,steer,0.0,0.0,1.0,0.0) } else { car.drive(v,steer,burn>0.0 ? high(gas,burn*(1.0-brake)) : gas,brake,sim.get("key_space",false) ? 1.0 : 0.0,burn) }
      }
      state["trigger"]=false state["action"]=""
   } else { car.drive(v,0.0,0.0,0.0,_bail ? 0.0 : 1.0,0.0) }
   ;; The vertical stick controls pitch in every vehicle. Grounded
   ;; weight transfer is still specific to the motorcycle.
   def bool pitch_control=driving && _boarding==0 && !state.get("garage",false) && !lot.burnt() && !_pilot
   def f64 pitch_stick=sim.get("key_ctrl",false) ? (sim.get("key_s",false) ? -1.0 : 1.0) : float(sim.get("drive_lean",0.0))
   car.rider(v,pitch_control ? pitch_stick : 0.0,driving ? _seat : 0.0)
   ;; The lab is paved; out in the worlds the ground is turf.
   car.clear_supports(v,state.get("lab_scene",false) ? 0 : 7)
   _=car.support(v,course.ROAD,_road_kind)
   for lift in state.get("lifts",[]) {
      def vel=lift["vel"]
      _=car.support(v,int(lift["owner"]),0,float(vel[0]),float(vel[1]),float(vel[2]))
   }
   car.environment(v,float(state.get("wind_x",0.0)),0.0,float(state.get("wind_z",0.0)),plan.pool_level(x,z))
   def ptr road=course.tree()
   lot.link(course.tree(),tree)
   def int steps=car.advance(v,q,road,dt)
   if !driving || _boarding!=0 || k==key.KEY_J || k==key.KEY_T || k==key.KEY_R || was!=dash.preset() {
      trial.cancel(_lap)
   } elif steps>0 {
      def f64 share=course.along(read_f(v,0),read_f(v,1),read_f(v,2))
      def int finish=trial.advance(_lap,v,share,steps)
      if finish>0 { _notice("Lap  "+to_str(int(float(finish)*1000.0*car.STEP))+" ms     Best  "+to_str(int(float(trial.best(_lap))*1000.0*car.STEP))+" ms") }
   }
   state["race_ticks"]=trial.elapsed(_lap) state["race_sector"]=trial.sector(_lap)
   state["race_best"]=trial.best(_lap) state["race_track"]=course.variant()
   if !driving && !body.get("recovery",0) {
      _=course.restore_street(body,q)
      _=smash.contact(body)
   }
   _=smash.step(v,q,road,float(steps)*car.STEP)
   lot.ram(v)
   lot.step(q,road,body,low(0.1,dt),driving)
   if _trace && (k!=0 || int((_time+dt)*10.0)!=int(_time*10.0)) {
      print("[rally]",k,driving,"steer",read_f(v,car.IN),read_f(v,car.ENG_STEER),"front",read_f(v,car.WHEELS+4),"xz",x,z,"yaw",car.axis_z(v,0),"speed",car.speed(v))
   }
   _time+=dt
   view.frame(v) _rig(v,driving)
   if k==key.KEY_O && (near || driving) { _open=!_open }
   if car.speed(v)>2.5 || _boarding!=0 { _open=false }
   def bool opening=_open || (_boarding>0 && _seat>0.065 && _seat<0.84) || (_boarding<0 && (_bail || _seat>0.16))
   _gate=low(1.0,high(0.0,_gate+(opening ? (_bail ? 16.0 : 4.25) : -3.25)*dt))
   def f64 swung=1.34*_gate*_gate*_gate*(10.0+_gate*(6.0*_gate-15.0))
   if _hinge_shell!=dash.shell() {
      _hinge_shell=dash.shell()
      _hinge_left=shape.hinge(_hinge_shell)
      _hinge_right=[-float(_hinge_left[0]),_hinge_left[1],_hinge_left[2]]
   }
   def f64 left_angle=_way>0.0 ? -swung : 0.0,right_angle=_way<0.0 ? swung : 0.0
   view.swing("door_l",1,left_angle,_hinge_left)
   view.swing("door_r",1,right_angle,_hinge_right)
   view.swing("mirror_l",1,left_angle,_hinge_left)
   view.swing("mirror_r",1,right_angle,_hinge_right)
   def f64 impact=wreck.crash(v,int(_time*60.0))
   ;; A crash is felt in the lens: a scrape hardly, a wall at speed for half
   ;; a second.
   if driving && impact>1.2 { _jolt=high(_jolt,low(1.0,(impact-1.2)/11.0)) _knock_rate-=0.16*low(9.0,impact) }
   if lot.tend(q,road,body,driving,low(0.1,dt)) && driving && _boarding>=0 {
      ;; Thrown clear as it goes.
      state["garage"]=false state["rally_debug"]=false
      _entry_pitch=0.0 _boarding= -1 _bail=true _reset_view=true
   }
   _altimeter(v)
   _beam(state,v,driving)
   def fires=lot.lights()
   if fires.len>0 { state["drive_lights"]=state.get("drive_lights",[]).extend(fires) }
   carfx.update(v,low(0.1,dt),impact,driving,view.pipes(),wreck.tail_lamps(),_lamps,dash.preset())
   if driving {
      mut f64 bump=0.0,slide=0.0
      mut bool pulse=false
      for i in range(4) {
         def int w=car.wheel(i)
         if read_f(v,w+8)<0.5 { continue }
         bump=high(bump,read_f(v,w+21))
         slide=high(slide,read_f(v,w+20))
         if read_f(v,w+36)>0.0 { pulse=true }
      }
      state["drive_feedback"]={"shifts":int(read_f(v,car.ENG_SHIFTS)),"bump":low(1.0,bump/6.0),
         "impact":low(1.0,impact/11.0),"ground":car.wheels_down(v),"nitro":car.nitro(v),"sliding":slide>4.0,"abs":pulse}
      def f64 scroll=float(state.get("camera_scroll",0.0))
      state["camera_scroll"]=0.0
      if scroll!=0.0 && _boarding==0 && !state.get("garage",false) {
         def next=drivepad.zoom(_mode,_distance,scroll)
         _distance=float(next[1])
         if _mode!=int(next[0]) { _mode=int(next[0]) _zoom=_distance _reset_view=true }
      }
      _camera(v,sim,q,road,low(0.1,dt),state.get("garage",false))
      ;; The chase view leans a little with the load in a bend, 2.5 degrees at
      ;; most; inside, the car's own roll already does that.
      def f64 pull=_mode==0 && _boarding==0 && !state.get("garage",false) && car.wheels_down(v)>1 ? high(-1.0,low(1.0,read_f(v,car.ENV+8)/11.0))*low(1.0,car.speed(v)/14.0) : 0.0
      _sway+=(pull-_sway)*(1.0-exp(-3.6*low(0.1,dt)))
      state["glide_roll"]=0.044*_sway*tune.feel(4)+0.020*_jolt*tune.feel(4)*sin(_time*57.0)
      state["rally_eye"]=_eye
      state["vehicle_clip"]=_boarding!=0 ? 0.06 : _mode==2 ? 0.04 : (_mode==1 ? (!shape.cage(dash.shell()) ? 0.09 : 0.12) : 0.075)
      if _outside.len==0 { _outside=view.point_out(1.5,0.0,0.0) }
      def int a=car.SHOW
      def bool bike=dash.shell()==8
      def rotation=[read_f(v,a+3),read_f(v,a+4),read_f(v,a+5),read_f(v,a+6)]
      state["driver"]={"origin":bike ? view.point_out(0.0,0.0,0.0) : [read_f(v,a),read_f(v,a+1),read_f(v,a+2)],
         "rotation":bike ? qmul(rotation,qaxis(2,car.bank(v)*DEG)) : rotation,
         "weight":bike ? read_f(v,car.IN+5) : 0.0,"foot_down":bike && car.grounded(v) ? high(0.0,1.0-car.speed(v)/1.8) : 0.0,
         "lean":low(1.0,high(-1.0,read_f(v,car.ENV+8)/9.81)),"dive":low(1.0,high(-1.0,-read_f(v,car.ENV+9)/9.81)),
         "moto":dash.shell()==8,"bar":read_f(v,car.wheel(0)+43),
         "controls":_controls,"seat":_seat,"outside":_outside,"stand":[car.world_point(v,_way*_reach(v),0.0,_stand_z(),0),_outside[1],car.world_point(v,_way*_reach(v),0.0,_stand_z(),2)],"way":_way,"covered":!shape.cage(dash.shell()),"yaw":_facing,"cockpit":_mode==2 && _seat>0.89 && !state.get("garage",false)}
      state["race_yaw"]=atan2(car.axis_z(v,0),-car.axis_z(v,2))*57.295779513
      body["x"]=read_f(v,0) body["y"]=read_f(v,1) body["z"]=read_f(v,2)
      body["vx"]=read_f(v,car.VEL) body["vy"]=read_f(v,car.VEL+1) body["vz"]=read_f(v,car.VEL+2)
      body["ground"]=car.grounded(v)
   } else { _eye=[float(body["x"]),float(body["y"])+1.42,float(body["z"])] }
   lot.unlink(course.tree())
   if state.get("traffic_enabled",true) && float(_eye[0])>=74.0 {
      def int seed=state.get("traffic_seed",17)
      if !state.contains("traffic") || seed!=int(state.get("traffic_started",-1)) {
         state["traffic"]=traffic.create(seed) state["traffic_started"]=seed
      }
      traffic.advance(state["traffic"],float(body["x"]),float(body["y"]),float(body["z"]),dt)
   }
   state["time_vehicle"]=_checkpoint
   state["time_car_id"]=int(lot.record()["id"])*65536+dash.preset()*256+dash.shell()*16+course.variant()
   if read_f(v,1)< -30.0 { _pit(v) }
   if !driving {
      ;; On foot the parked row and the course follow the world's own tree.
      if lot.row() { _=tri.attach(lot.row(),road) }
      state["walk_geometry"]=lot.row() ? lot.row() : road
   }
   driving
}

fn draw(dict state,list world,bool shadow) {
   if !_vehicle || _controls.len<6 { return }
   if shadow { course.cast_track(world,float(_eye[0]),float(_eye[2])) }
   else { course.draw(world,_eye) }
   lot.draw(world,_eye,shadow)
   if !shadow && state.get("driving",false) { _ghost(world) }
   smash.draw(world,_eye,shadow)
   if !shadow && state.get("traffic_enabled",true) && state.contains("traffic") {
      gfx.set_model_matrix(world) traffic.draw(state["traffic"],_eye)
   }
   ;; The whole car with doors and hood open; its own parts are not tested again.
   gfx.set_model_matrix(world)
   if state.get("driving",false) || gfx.world_box_visible(read_f(_vehicle,0),read_f(_vehicle,1)+0.4,read_f(_vehicle,2),4.0,3.0,4.0,true) { view.draw(_vehicle,world,_controls,shadow) }
   if !shadow && state.get("driving",false) && state.get("rally_debug",false) { dash.vectors(_vehicle,world) }
   if !shadow { carfx.draw(_vehicle,world,course.toward(world,_eye,0.0016),_eye,view.pipes()) view.draw_glass(world,_eye) }
}

fn hud(dict state,int font,f64 w,f64 h) bool {
   if !_vehicle { return false }
   def bool pad=state.get("drive_pad",false)
   if _time<_until && !state.get("garage",false) {
      gfx.draw_rect_sharp(w*0.5-226.0,h*0.17-18.0,452.0,36.0,gui.theme_color_alpha("popup",0.94),6.0)
      gfx.draw_text_centered(font,_note,w*0.5,h*0.17,gui.theme_color("text"))
   }
   if !state.get("driving",false) {
      if state.get("rally_near",false) {
         def bool circuit=state.get("rally_button",false)
         def str label=circuit ? "New circuit" : (_choice>=0 ? "Drive   "+lot.name(_choice) : (dash.shell()==8 ? "Mount" : (pad ? "Drive" : "Drive     O  Door")))
         def f64 u=gfx.font_line_height(font)/18.0
         prompts.prompt(font,bindings.play_hint(key.KEY_F,buttons.Y,pad),label,w*0.5,h*0.72-16.0*u,u)
      }
      return false
   }
   def ptr v=_vehicle
   if _boarding!=0 { return true }
   dash.hud(v,state,font,w,h)
   if state.get("garage",false) { return true }
   if trial.sector(_lap)>0 {
      def int tenths=trial.elapsed(_lap)/24
      _=gfx.draw_text(font,(_pilot ? "Pilot   " : "Trial   ")+to_str(trial.sector(_lap))+"/12    "+to_str(tenths/10)+"."+to_str(tenths%10)+" s",18.0,86.0,gui.accent())
   }
   def bool help=car.speed(v)<1.0
   def f64 left=help ? w-335.0 : w-215.0
   gfx.draw_rect_sharp(left,h-(help ? 123.0 : 74.0),help ? 315.0 : 195.0,help ? 103.0 : 54.0,gui.theme_color_alpha("popup",0.94),4.0)
   def ground=plan.PROVING()
   if read_f(v,0)>float(ground[0]) && read_f(v,0)<float(ground[1]) && read_f(v,2)>float(ground[2]) && read_f(v,2)<float(ground[3]) {
      ;; Mark the preset's rest length on each suspension travel bar.
      gfx.draw_rect_sharp(left-186.0,h-123.0,174.0,103.0,gui.theme_color_alpha("popup",0.94),4.0)
      for i in range(4) {
         def int w=car.wheel(i)
         def f64 x=left-168.0+40.0*float(i),up=low(1.0,high(0.0,1.0-read_f(v,w)/read_f(v,spec.TRAVEL)))
         gfx.draw_rect(x,h-110.0,14.0,58.0,gui.theme_color_alpha("text_dim",0.22))
         gfx.draw_rect(x,h-52.0-58.0*up,14.0,58.0*up,read_f(v,w+8)<0.5 ? gui.theme_color_alpha("text_dim",0.6) : (up>0.92 ? 0xffff7a50 : gui.accent()))
         gfx.draw_rect(x-2.0,h-110.0+58.0*read_f(v,spec.REST_LEN)/read_f(v,spec.TRAVEL),18.0,1.0,gui.theme_color("text"))
         gfx.draw_text(font,["FL","FR","RL","RR"][i],x-1.0,h-44.0,gui.theme_color("text_dim"))
      }
   }
   ;; Speed first, the gear beside it. Keys are listed only at a standstill.
   def str gear=car.gear(v)<0 ? "R" : (read_f(v,car.TUNE+3)<0.5 ? "M" : "D")+to_str(car.gear(v))
   gfx.draw_text(font,to_str(int(car.speed(v)*3.6))+" km/h",left+14.0,h-(help ? 110.0 : 61.0),gui.theme_color("text"))
   gfx.draw_text(font,gear,left+(help ? 276.0 : 156.0),h-(help ? 110.0 : 61.0),gui.accent())
   def f64 long=help ? 286.0 : 166.0,base=help ? 84.0 : 38.0,rev=low(1.0,read_f(v,car.ENG_OMEGA)/read_f(v,spec.REDLINE))
   gfx.draw_rect(left+14.0,h-base,long,4.0,gui.theme_color_alpha("text_dim",0.25))
   gfx.draw_rect(left+14.0,h-base,long*rev,4.0,rev>0.93 ? 0xff5a5aff : gui.accent())
   ;; The nitro bottle, under the revs.
   gfx.draw_rect(left+14.0,h-base+7.0,long,3.0,gui.theme_color_alpha("text_dim",0.25))
   gfx.draw_rect(left+14.0,h-base+7.0,long*car.bottle(v),3.0,car.nitro(v)>0.0 ? 0xffffb070 : 0xffe08a3c)
   if help && pad {
      def f64 next=prompts.legend(font,buttons.BACK,"Garage",left+14.0,h-67.0,1.0)
      _=prompts.legend(font,buttons.RIGHT,"Vehicle",next,h-67.0,1.0)
      mut f64 at=prompts.legend(font,buttons.B,"Nitro",left+14.0,h-44.0,0.7)
      at=prompts.legend(font,buttons.A,"Drift",at,h-44.0,0.7)
      at=prompts.legend(font,buttons.R3,"View",at,h-44.0,0.7)
      _=prompts.legend(font,buttons.Y,"Exit",at,h-44.0,0.7)
   } elif help {
      _=dash.keys(font,dash.shell()==8 ? ["P","Vehicle","U","Garage","Ctrl","Wheelie"] : ["P","Vehicle","U","Garage","H","Handling"],left+14.0,h-67.0,0.8)
      _=dash.keys(font,["Shift","Nitro","Space","Drift","C","View","F","Exit"],left+14.0,h-44.0,0.6)
   }
   true
}

fn release() {
   tune.save()
   trial.release(_lap) _lap=0
   if _sample { free(_sample) _sample=0 }
   if !_vehicle { return }
   lot.unlink(course.tree())
   lot.release()
   _choice= -1 _way=1.0 _rush=0.0
   car.destroy(_vehicle) _vehicle=0
   dash.reset() _lane= -1 _until=0.0
   carfx.release() smash.release() course.release() view.release()
   _orbit={} _bail=false _open=false _gate=0.0 _outside=[] _boarding=0 _seat=1.0
   _eye=[] _controls=[] _blink=0 _time=0.0
}
