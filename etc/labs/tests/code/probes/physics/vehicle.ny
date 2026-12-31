;; Headless SI vehicle acceptance. Run from the repository root.
use core
use core.os (ticks,exit)
use core.math (sqrt,abs,sin,cos)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh as tri
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.trace as cast

fn magnitude(f64 value) f64 { float(abs(value)) }

fn plane(f64 slope=0.0) ptr {
   def ptr t=tri.create(16)
   def f64 d=500.0,h=d*slope
   _=tri.add(t,-d,-h,-d,-d,h,d,d,h,d,7)
   _=tri.add(t,-d,-h,-d,d,h,d,d,-h,-d,7)
   assert(tri.build(t),"test surface")
   t
}

fn drop(dict data,ptr q,ptr t) {
   def ptr v=car.create(data)
   assert(v,"valid preset")
   def f64 ride=read_f(v,spec.HEIGHT)
   car.place(v,0.0,ride+1.0,0.0,0.0)
   mut f64 bottom=ride+1.0,peak=0.0
   mut int swings=0,sign= -1
   for i in range(960) {
      _=car.advance(v,q,t,car.STEP)
      def f64 y=read_f(v,1),vy=read_f(v,car.VEL+1)
      bottom=low(bottom,y)
      if vy>0.01 && sign<0 { swings+=1 sign=1 }
      if vy< -0.01 { sign= -1 }
      if i>=720 { peak=high(peak,magnitude(y-ride)) }
   }
   print("drop min_m",bottom,"rebounds",swings,"final_error_m",peak)
   assert(bottom>0.0 && peak<0.005 && swings<=3 && swings>0,"drop and settle")
   car.place(v,0.0,ride,0.0,0.0)
   _=car.support(v,7,2,0.0,0.0,1.0)
   _=car.advance(v,q,t,car.STEP)
   mut f64 load=0.0
   for i in range(4) {
      def int w=car.wheel(i)
      assert(read_f(v,w+29)==2.0 && read_f(v,w+32)==1.0,"support material and velocity")
      load+=read_f(v,w+1)
   }
   print("support_N",load)
   assert(magnitude(load-read_f(v,spec.MASS)*9.81)<1.0,"static load")
   ;; Articulation cannot manufacture a ground reaction at a lifted tyre.
   def int left=car.wheel(0),right=car.wheel(1)
   write_f(v,left,0.0)
   write_f(v,right+8,0.0)
   def f64 bar=read_f(v,spec.ROLL_F)
   write_f(v,spec.ROLL_F,0.0)
   car._loads(v)
   def f64 single=read_f(v,left+1)
   write_f(v,spec.ROLL_F,bar)
   car._loads(v)
   assert(read_f(v,left+1)==single && read_f(v,right+1)==0.0,"no lift-off impulse")
   write_f(v,right+8,1.0)
   write_f(v,right,read_f(v,spec.TRAVEL)*0.98)
   write_f(v,spec.ROLL_F,0.0)
   car._loads(v)
   def f64 total=read_f(v,left+1)+read_f(v,right+1)
   write_f(v,spec.ROLL_F,bar)
   car._loads(v)
   assert(read_f(v,right+1)>=0.0 && magnitude(read_f(v,left+1)+read_f(v,right+1)-total)<0.001,"bar conserves axle load")
   car.destroy(v)
}

fn soak(dict data,ptr q,f64 angle) {
   def ptr v=car.create(data),t=plane(sin(angle)/cos(angle))
   car.place(v,0.0,read_f(v,spec.HEIGHT)/cos(angle),0.0,180.0)
   car.attitude(v,-sin(angle*0.5),0.0,0.0,cos(angle*0.5))
   car.drive(v,0.0,0.0,0.0,1.0,0.0)
   for i in range(720) { _=car.advance(v,q,t,car.STEP) }
   def f64 x=read_f(v,0),y=read_f(v,1),z=read_f(v,2)
   mut f64 drift=0.0,jitter=0.0
   for i in range(7200) {
      _=car.advance(v,q,t,car.STEP)
      def f64 a=read_f(v,0)-x,b=read_f(v,1)-y,c=read_f(v,2)-z
      drift=high(drift,sqrt(a*a+b*b+c*c)) jitter=high(jitter,car.speed(v))
   }
   print("park_rad",angle,"drift_m",drift,"peak_mps",jitter)
   assert(drift<0.001 && jitter==0.0 && car.asleep(v),"static hold")
   def int w=car.wheel(0)
   write_f(v,w+15,1800.0) write_f(v,w+16,-500.0) write_f(v,car.ENV+8,2.0)
   _=car.advance(v,q,t,car.STEP)
   assert(read_f(v,w+15)==0.0 && read_f(v,w+16)==0.0 && read_f(v,car.ENV+8)==0.0,"no stale parked telemetry")
   if angle>0.0 {
      car.clear_supports(v,6)
      for i in range(120) { _=car.advance(v,q,t,car.STEP) }
      assert(car.speed(v)>0.1,"ice exceeds static budget")
   }
   tri.destroy(t) car.destroy(v)
}

fn transmission(dict data,ptr q,ptr t) {
   def ptr v=car.create(data)
   car.assists(v,false,false,false,false)
   car.drive(v,-1.0,0.0,0.0,0.0,0.0)
   for i in range(80) { _=car.advance(v,q,t,car.STEP) }
   assert(read_f(v,car.wheel(0)+4)>read_f(v,car.wheel(1)+4),"Ackermann")
   car.shift(v,1)
   assert(car.gear(v)==1,"finite shift")
   for i in range(int(read_f(v,spec.SHIFT_TIME)/car.STEP)+2) { _=car.advance(v,q,t,car.STEP) }
   assert(car.gear(v)==2,"manual shift")
   car.place(v,0.0,read_f(v,spec.HEIGHT),0.0,0.0)
   car.automatic(v,true) car.assists(v,true,true,true,true)
   car.drive(v,0.0,1.0,0.0,0.0,0.0)
   for i in range(1440) { _=car.advance(v,q,t,car.STEP) }
   print("6s_mps",car.speed(v),"gear",car.gear(v),"rpm",car.rpm(v))
   assert(car.gear(v)>1 && car.speed(v)>20.0,"automatic acceleration")
   car.destroy(v)
}

fn weather(dict data,ptr q,ptr t) {
   def ptr v=car.create(data)
   car.environment(v,20.0)
   _=car.advance(v,q,t,car.STEP)
   assert(read_f(v,car.VEL)>0.0,"crosswind")
   car.environment(v,0.0,0.0,0.0,2.0)
   write_f(v,car.VEL+2,10.0)
   _=car.advance(v,q,t,car.STEP)
   print("submerged_mps",read_f(v,car.VEL+2),"vertical",read_f(v,car.VEL+1))
   assert(read_f(v,car.VEL+2)<10.0 && read_f(v,car.VEL+1)>0.0 && read_f(v,car.ENV+6)>0.0,"fluid response")
   car.environment(v)
   _=car.advance(v,q,t,car.STEP)
   assert(read_f(v,car.wheel(0)+37)>0.9 && read_f(v,car.wheel(0)+37)<1.0,"drying")
   car.attitude(v,1.0,0.0,0.0,0.0) car.right_up(v)
   assert(car.upright(v)>0.999,"flip recovery")
   car.destroy(v)
}

fn rolling(ptr v,f64 speed) {
   car.place(v,0.0,read_f(v,spec.HEIGHT),0.0,0.0)
   write_f(v,car.VEL+2,-speed)
   mut int gear=1
   def f64 shaft=speed*read_f(v,spec.FINAL_DRIVE)/car.radius(v,0)
   while gear<int(read_f(v,spec.GEARS)) && shaft*read_f(v,spec.GEARS+gear)>0.68*read_f(v,spec.REDLINE) { gear+=1 }
   write_f(v,car.ENG_GEAR,float(gear)) write_f(v,car.ENG_NEXT,float(gear))
   write_f(v,car.ENG_OMEGA,high(read_f(v,spec.IDLE),shaft*read_f(v,spec.GEARS+gear)))
   for i in range(4) { write_f(v,car.wheel(i)+2,speed/car.radius(v,i)) }
}

fn benchmark(dict data,ptr q,ptr t) {
   def ptr v=car.create(data)
   def f64 target=100.0/3.6
   car.drive(v,0.0,1.0,0.0,0.0,0.0)
   mut int n=0
   while car.forward_speed(v)<target && n<6000 {
      _=car.advance(v,q,t,car.STEP)
      n+=1
   }
   assert(n<6000,"reached 100")
   def f64 accel=float(n)*car.STEP
   rolling(v,target)
   car.drive(v,0.0,0.0,1.0,0.0,0.0)
   n=0
   while magnitude(car.forward_speed(v))>0.01 && n<2000 { _=car.advance(v,q,t,car.STEP) n+=1 }
   def f64 distance= -read_f(v,2)
   print("0-100_s",accel,"100-0_m",distance,"residual_mps",car.forward_speed(v))
   assert(n<2000 && distance>15.0 && distance<80.0,"braking")
   mut f64 peak=0.0
   ;; Constant-speed skidpad. Sweep steering and retain only steady
   ;; one-second windows after four seconds at the requested speed.
   for input in [0.20,0.30,0.40,0.50,0.60,0.70,0.80,0.90,1.0] {
      rolling(v,17.0)
      mut f64 sum=0.0,small=100.0,large=0.0
      for i in range(1200) {
         def f64 gas=low(1.0,high(0.0,0.17+0.65*(17.0-car.speed(v))))
         car.drive(v,float(input),gas,0.0,0.0,0.0)
         _=car.advance(v,q,t,car.STEP)
         if i>=960 {
            def f64 g=magnitude(read_f(v,car.ENV+8))/9.81
            sum+=g small=low(small,g) large=high(large,g)
         }
      }
      if large-small<0.12 && magnitude(car.speed(v)-17.0)<1.5 && magnitude(car.slip(v))<0.30 { peak=high(peak,sum/240.0) }
   }
   print("skidpad_g",peak)
   assert(peak>0.35 && peak<2.0,"sustained corner")
   car.destroy(v)
}

fn curb(dict data,ptr q,f64 height,f64 kmh) {
   def ptr v=car.create(data),t=tri.create(10)
   def f64 h=height
   _=tri.add(t,-10.0,0.0,10.0,10.0,0.0,10.0,10.0,0.0,-5.0)
   _=tri.add(t,-10.0,0.0,10.0,10.0,0.0,-5.0,-10.0,0.0,-5.0)
   _=tri.add(t,-10.0,0.0,-5.0,10.0,0.0,-5.0,10.0,h,-5.0)
   _=tri.add(t,-10.0,0.0,-5.0,10.0,h,-5.0,-10.0,h,-5.0)
   _=tri.add(t,-10.0,h,-5.0,10.0,h,-5.0,10.0,h,-100.0)
   _=tri.add(t,-10.0,h,-5.0,10.0,h,-100.0,-10.0,h,-100.0)
   assert(tri.build(t),"ledge")
   rolling(v,kmh/3.6)
   write_f(v,2,-3.0)
   mut f64 rise=0.0,air=0.0,entry=car.speed(v)*3.6,lowest=1.0
   for i in range(1200) {
      def f64 gas=low(1.0,high(0.0,0.06+0.91*(kmh/3.6-car.speed(v))))
      car.drive(v,0.0,gas,0.0,0.0,0.0)
      _=car.advance(v,q,t,car.STEP)
      rise=high(rise,read_f(v,1)-read_f(v,spec.HEIGHT))
      lowest=low(lowest,car.upright(v))
      air=high(air,car.airborne(v))
      if read_f(v,2)< -11.0 { break }
   }
   print("curb_m",height,"entry_kmh",entry,"rise_m",rise,"air_s",air,"up",lowest,"end",read_f(v,2))
   assert(read_f(v,2)< -10.0 && rise<height+0.3 && air<0.35 && lowest>0.90,"ledge clearance")
   car.destroy(v) tri.destroy(t)
}

fn replay(dict data,ptr q,ptr t) {
   def ptr v=car.create(data),b=car.create(data)
   car.drive(v,0.07,0.78,0.0,0.0,0.0) car.drive(b,0.07,0.78,0.0,0.0,0.0)
   for i in range(150) { _=car.advance(v,q,t,1.0/30.0) }
   for i in range(720) { _=car.advance(b,q,t,1.0/144.0) }
   for i in range(car.SIZE) {
      if i>=car.SHOW && i<car.IN || i==car.STAT { continue }
      if i>=car.WHEELS && i<304 {
         def int slot=(i-car.WHEELS)%car.WHEEL
         if slot==27 || slot==42 || slot==43 { continue }
      }
      assert(read_f(v,i)==read_f(b,i),"30 vs 144 Hz state divergence")
   }
   print("replay_equal",1200)
   car.destroy(v) car.destroy(b)
}

fn fleet(dict data,ptr q,ptr t) {
   def cars=[car.create(data),car.create(data),car.create(data),car.create(data)]
   for v in cars { car.drive(v,0.15,0.80,0.0,0.0,0.0) }
   mut list samples=[]
   mut f64 total=0.0
   for frame in range(400) {
      def start=ticks()
      for v in cars { _=car.advance(v,q,t,1.0/60.0) }
      def f64 elapsed=float(ticks()-start)/1000000.0
      total+=elapsed
      samples=samples.append(elapsed)
   }
   mut f64 p95=0.0
   for x in samples {
      mut int n=0
      for y in samples { if float(x)<float(y) { n+=1 } }
      if n<=20 && (p95==0.0 || float(x)<p95) { p95=float(x) }
   }
   print("4car_p95_ms",p95,"step_ms",total/6400.0)
   for v in cars { car.destroy(v) }
}

fn checks(dict data,ptr q,ptr t) {
   def ptr v=car.create(data)
   def f64 old=read_f(v,spec.MASS)
   def invalid=clone(data)
   invalid["wheel_i"]=0.0
   assert(!spec.apply(v,invalid) && read_f(v,spec.MASS)==old,"atomic preset validation")
   assert(!spec.apply(v,spec.parse("{")),"reject incomplete file")
   for front in [0.0,0.5,1.0] {
      for mode in [0,1,2] {
         def config=clone(data)
         config["front_share"]=front config["diff"]=mode
         assert(spec.apply(v,config),"drivetrain configuration")
         car.place(v,0.0,20.0,0.0,0.0)
         car.drive(v,0.0,1.0,0.0,0.0,0.0)
         for i in range(225) { _=car.advance(v,q,t,car.STEP) }
         assert((read_f(v,car.wheel(0)+2)>0.0)==(float(front)>0.0),"front driveline")
         assert((read_f(v,car.wheel(2)+2)>0.0)==(float(front)<1.0),"rear driveline")
      }
   }
   assert(spec.apply(v,data),"restore preset")
   for direction in [-1.0,1.0] {
      rolling(v,11.0)
      car.drive(v,float(direction),0.38,0.0,0.0,0.0)
      for i in range(240) {
         _=car.advance(v,q,t,car.STEP)
         for j in range(4) {
            def int w=car.wheel(j)
            def f64 x=read_f(v,w+15),y=read_f(v,w+16)/read_f(v,spec.LATERAL),cap=read_f(v,w+33)
            assert(x*x+y*y<=cap*cap+0.001,"combined slip budget")
         }
      }
      assert(float(direction)*read_f(v,0)>1.0,"steering under power")
   }
   rolling(v,0.0)
   car.drive(v,0.0,0.0,0.8,0.0,0.0)
   for i in range(480) { _=car.advance(v,q,t,car.STEP) }
   assert(car.gear(v)== -1 && car.forward_speed(v)< -0.5,"reverse")
   car.destroy(v)
}

fn impact(dict data,ptr q) {
   def ptr v=car.create(data),t=tri.create(8)
   _=tri.add(t,-20.0,0.0,20.0,20.0,0.0,20.0,20.0,0.0,-20.0,7)
   _=tri.add(t,-20.0,0.0,20.0,20.0,0.0,-20.0,-20.0,0.0,-20.0,7)
   _=tri.add(t,-10.0,-5.0,-5.0,10.0,-5.0,-5.0,10.0,8.0,-5.0,9)
   _=tri.add(t,-10.0,-5.0,-5.0,10.0,8.0,-5.0,-10.0,8.0,-5.0,9)
   assert(tri.build(t),"thin barrier")
   rolling(v,82.0)
   mut f64 closest=0.0
   for i in range(120) {
      _=car.advance(v,q,t,car.STEP)
      closest=low(closest,read_f(v,2))
   }
   print("wall_82mps",closest,"exit_mps",car.speed(v))
   assert(closest> -5.0 && car.speed(v)<82.0,"thin wall stops chassis")
   ;; Slide a tyre side into the same wall, before the cage reaches it.
   car.place(v,0.0,read_f(v,spec.HEIGHT),0.0,90.0)
   write_f(v,car.VEL+2,-12.0)
   closest=0.0
   for i in range(115) {
      _=car.advance(v,q,t,car.STEP)
      closest=low(closest,read_f(v,2))
   }
   def f64 limit=read_f(v,spec.TRACK_F)+0.5*read_f(v,spec.WHEEL_W)
   print("side_clearance",5.0+closest,"width",limit,"up",car.upright(v))
   assert(5.0+closest>limit-0.09,"outer sidewall catches barrier")
   car.destroy(v) tri.destroy(t)
}

fn overturned(dict data,ptr q,ptr t) {
   ;; On its side or roof the car must rest on its tyres, not under the floor.
   mut f64 deep=0.0
   for k in range(12) {
      def ptr v=car.create(data)
      def f64 a=6.283185307*float(k)/12.0
      car.place(v,0.0,3.2,0.0,0.0) car.attitude(v,0.0,0.0,sin(0.5*a),cos(0.5*a))
      write_f(v,car.VEL,3.0) write_f(v,car.VEL+2,-7.0)
      car.drive(v,0.0,0.0,0.0,1.0,0.0)
      for i in range(1440) { _=car.advance(v,q,t,car.STEP) }
      for i in range(4) {
         def f64 s=i%2==0 ? 1.0 : -1.0,lean=car.axis_x(v,1)
         def f64 hub=car.world_point(v,s*read_f(v,i<2 ? spec.TRACK_F : spec.TRACK_R),car.mount(v)-read_f(v,car.wheel(i)),read_f(v,i<2 ? spec.BASE_F : spec.BASE_R),1)
         deep=high(deep,magnitude(lean)*0.5*read_f(v,spec.WHEEL_W)+sqrt(high(0.0,1.0-lean*lean))*car.radius(v,i)-hub)
      }
      car.destroy(v)
   }
   print("overturned_sink_m",deep)
   assert(deep<0.08,"rolled car rests on the floor")
}

fn power_launch(dict data,ptr q,ptr t) {
   for boost in [0.0,1.0] {
      def ptr v=car.create(data)
      car.place(v,0.0,read_f(v,spec.HEIGHT),0.0,0.0)
      mut f64 pitch=0.0
      mut int lifted=0
      for i in range(960) {
         car.drive(v,0.0,1.0,0.0,0.0,i<480 ? float(boost) : 0.0)
         _=car.advance(v,q,t,car.STEP)
         pitch=high(pitch,car.axis_z(v,1))
         if car.wheels_down(v)==2 && car.axis_z(v,1)>0.25 { lifted+=1 }
      }
      print("crawler launch",boost,pitch,lifted,car.upright(v),car.wheels_down(v))
      assert(boost==0.0 ? lifted==0 : lifted>50 && pitch<0.7,"power-dependent rear-wheel balance")
      assert(car.upright(v)>0.98 && car.wheels_down(v)==4,"controlled truck touchdown")
      car.destroy(v)
   }
}

fn launch_controls(dict data,ptr q,ptr t) {
   def ptr v=car.create(data)
   rolling(v,16.0)
   car.drive(v,0.0,0.25,0.0,0.0,0.0)
   for i in range(60) { _=car.advance(v,q,t,car.STEP) }
   assert(car.grounded(v),"rolling takeoff")
   write_f(v,car.VEL+1,8.0)
   for i in range(144) { _=car.advance(v,q,t,car.STEP) }
   assert(car.airborne(v)>0.5 && car.upright(v)>0.99,"held quarter throttle must not pitch on launch")
   car.drive(v,0.0,0.79,0.0,0.0,0.0)
   for i in range(36) { _=car.advance(v,q,t,car.STEP) }
   assert(magnitude(car.axis_z(v,1))>0.17,"press through launch throttle for pitch")
   car.drive(v,0.35,0.02,0.0,1.0,0.0)
   for i in range(24) { _=car.advance(v,q,t,car.STEP) }
   assert(read_f(v,car.SLIDE)==0.0 && magnitude(read_f(v,car.wheel(2)+2))>1.0,"air yaw keeps the rear wheels free")
   car.drive(v,0.65,0.02,0.0,0.0,0.0)
   for i in range(48) { _=car.advance(v,q,t,car.STEP) }
   assert(magnitude(read_f(v,car.ENG_STEER))<0.001 && magnitude(car.axis_x(v,1))>0.25,"bank without winding up steering")
   car.drive(v,0.0,0.0,0.0,0.0,0.0)
   for i in range(360) { _=car.advance(v,q,t,car.STEP) }
   assert(car.grounded(v) && car.upright(v)>0.99 && magnitude(car.slip(v))<0.05,"straight touchdown after releasing bank")
   car.destroy(v)
}

fn turn_rate(ptr v,int mode) f64 {
   ;; Project onto the moving chassis axes even when the car is inverted.
   mut f64 rate=0.0
   for j in range(3) {
      def f64 axis=mode==0 ? car.axis_x(v,j) : mode==1 ? car.axis_z(v,j) : -car.axis_y(v,j)
      rate+=axis*read_f(v,car.SPIN+j)
   }
   rate
}

fn mixed_flight(dict data,ptr q,ptr t) {
   ;; Compare a second of combined input at four display
   ;; rates. All local axes share a single unit of stick authority.
   def ptr v=car.create(data)
   for hand in [0.0,0.5,1.0] {
      mut f64 first=0.0
      for hz in [30,60,75,120] {
         car.place(v,0.0,150.0,0.0,0.0)
         if read_f(v,spec.MOTORCYCLE)>0.5 { car.rider(v,0.0,1.0) }
         car.drive(v,1.0,1.0,0.0,float(hand),0.0)
         mut int steps=0
         for i in range(hz) { steps+=car.advance(v,q,t,1.0/float(hz)) }
         def f64 pitch=turn_rate(v,0)/5.1,roll=turn_rate(v,1)/5.1,yaw=turn_rate(v,2)/3.8
         def f64 power=pitch*pitch+roll*roll+yaw*yaw
         assert(steps==240 && pitch>0.68 && power>0.96 && power<1.04,"bounded diagonal air control")
         if hand==0.5 { assert(roll>0.47 && yaw>0.47,"smooth roll to yaw blend") }
         if hz==30 { first=power }
         else { assert(magnitude(first-power)<1e-8,"air control independent of display rate") }
      }
   }
   car.destroy(v)
}

fn air_controls(dict data,ptr q,ptr t) {
   ;; Cross the vertical under steady input, then let the roof recover.
   ;; A rolling car must not also flip end over end at the half turn.
   def ptr v=car.create(data)
   ;; The second stick axis works with the power pedal pinned, on
   ;; every chassis. Crossing neutral must not snap the body level.
   car.place(v,0.0,150.0,0.0,0.0)
   car.rider(v,1.0,1.0)
   car.drive(v,0.0,1.0,0.0,0.0,0.0)
   for i in range(72) { _=car.advance(v,q,t,car.STEP) }
   assert(turn_rate(v,0)< -4.5,"stick pitch overrides the pedal")
   car.drive(v,0.0,0.0,0.0,0.0,0.0)
   car.rider(v,0.0,1.0)
   for i in range(9) { _=car.advance(v,q,t,car.STEP) }
   assert(turn_rate(v,0)< -2.0,"short neutral coast")
   for direction in [-1.0,1.0] {
      for mode in range(3) {
         car.place(v,0.0,150.0,0.0,0.0)
         if read_f(v,spec.MOTORCYCLE)>0.5 { car.rider(v,0.0,1.0) }
         write_f(v,car.VEL+2,-12.0)
         def f64 sign=float(direction)
         car.drive(v,mode==0 ? 0.0 : sign,mode==0 && sign>0.0 ? 1.0 : 0.0,
            mode==0 && sign<0.0 ? 1.0 : 0.0,mode==2 ? 1.0 : 0.0,0.0)
         mut f64 down=1.0,off_axis=0.0,side=0.0
         for i in range(212) {
            _=car.advance(v,q,t,car.STEP)
            down=low(down,car.upright(v))
            off_axis=high(off_axis,magnitude(mode==0 ? car.axis_x(v,1) : car.axis_z(v,1)))
            side=high(side,sign*car.axis_z(v,0))
         }
         if mode==2 { assert(side>0.8 && down>0.95,"air handbrake yaws without rolling") }
         else { assert(down< -0.85 && off_axis<0.16,"controlled flip or roll past vertical") }
         ;; A counter-input must arrest a spin without first going neutral.
         assert(sign*turn_rate(v,mode)>3.0,"hold the commanded rotation through vertical")
         car.drive(v,mode==0 ? 0.0 : -sign,mode==0 && sign<0.0 ? 1.0 : 0.0,
            mode==0 && sign>0.0 ? 1.0 : 0.0,mode==2 ? 1.0 : 0.0,0.0)
         for i in range(30) { _=car.advance(v,q,t,car.STEP) }
         assert(sign*turn_rate(v,mode)<0.0,"reverse an airborne rotation within 125 ms")
         car.drive(v,0.0,0.0,0.0,0.0,0.0)
         for i in range(72) { _=car.advance(v,q,t,car.STEP) }
         if mode==2 { assert(magnitude(read_f(v,car.SPIN+1))<0.32,"released yaw settles in 300 ms") }
         for i in range(288) { _=car.advance(v,q,t,car.STEP) }
         assert(car.upright(v)>0.97,"neutral returns roof to upright")
      }
   }
   car.destroy(v)
}

fn stunt(dict data,ptr q,ptr t) {
   ;; Nitro pushes, empties and refills; a handbrake slide is held, not spun.
   mut list pace=[]
   for burn in [0.0,1.0] {
      def ptr v=car.create(data)
      rolling(v,15.0)
      car.drive(v,0.0,1.0,0.0,0.0,float(burn))
      for i in range(480) { _=car.advance(v,q,t,car.STEP) }
      pace=pace.append(car.forward_speed(v))
      if float(burn)>0.0 {
         for i in range(480) { _=car.advance(v,q,t,car.STEP) }
         print("bottle",car.bottle(v),"burn",car.nitro(v))
         assert(car.nitro(v)==0.0 && car.bottle(v)<0.12,"empty bottle")
         car.drive(v,0.0,0.3,0.0,0.0,0.0)
         for i in range(960) { _=car.advance(v,q,t,car.STEP) }
         assert(car.bottle(v)>0.15,"refill")
      }
      car.destroy(v)
   }
   def ptr v=car.create(data)
   rolling(v,19.0)
   mut f64 held=0.0,most=0.0
   for i in range(1200) {
      def f64 b=magnitude(car.slip(v))
      if i<108 { car.drive(v,1.0,0.3,0.0,1.0,0.0) }
      else { car.drive(v,low(1.0,high(-1.0,2.2*(0.45-b))),0.85,0.0,0.0,0.0) }
      _=car.advance(v,q,t,car.STEP)
      if i>144 && b>0.17 { held+=car.STEP }
      most=high(most,b)
   }
   ;; With the wheel held over, the tail hangs at one angle; letting go of
   ;; the wheel brings the nose back without swinging past.
   rolling(v,20.0)
   mut f64 least=9.0,far=0.0,past=0.0
   for i in range(960) {
      car.drive(v,i<612 ? 1.0 : 0.0,i<132 ? 0.0 : 0.9,0.0,i<132 ? 1.0 : 0.0,0.0)
      _=car.advance(v,q,t,car.STEP)
      def f64 b=car.slip(v)
      if i>240 && i<612 { least=low(least,b) far=high(far,b) }
      if i>=612 { past=low(past,b) }
   }
   print("drift_rad",least,far,"past",past,"after",car.slip(v))
   assert(least>0.20 && far<0.95 && past> -0.10 && magnitude(car.slip(v))<0.08,"a steered drift is held and let go")
   print("nitro_mps",pace,"slide_s",held,"peak_rad",most)
   assert(float(pace[1])>float(pace[0])+4.0 && held>0.7 && most<1.15,"nitro and slide")
   car.destroy(v)
}

fn main() int {
   def ptr q=cast.query(),t=plane()
   for name in ["rally","coupe","utility","monster","sports","hatch","sprint","raid","moto"] {
      def data=spec.load("etc/assets/models/vehicles/"+name+".json")
      assert(spec.valid(data),"valid vehicle data")
      print("preset",name)
      launch_controls(data,q,t)
      air_controls(data,q,t)
      mixed_flight(data,q,t)
      if name=="monster" { power_launch(data,q,t) }
      checks(data,q,t) impact(data,q)
      weather(data,q,t) overturned(data,q,t) stunt(data,q,t)
      transmission(data,q,t)
      drop(data,q,t)
      soak(data,q,0.0) soak(data,q,0.2617993877991494)
      replay(data,q,t) benchmark(data,q,t)
      for height in [0.15,0.20,0.25] { curb(data,q,float(height),10.0) curb(data,q,float(height),60.0) }
      if name=="rally" { fleet(data,q,t) }
   }
   tri.destroy(t) free(q)
   print("VEHICLE-OK")
   0
}

#main { exit(main()) }
