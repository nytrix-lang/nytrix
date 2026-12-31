;; Keywords: procedural animation walk run idle jump land clips hinge IK
;; The player's movement, worked out instead of recorded. Each clip describes
;; where the feet, hips and hands should be; leg and arm angles follow from
;; the skeleton's own lengths. Knees and elbows only fold about the axles
;; drawn on the model; rig/hinge.ny holds every later pose to the same rule.
module core.os.render.viewer.play.player.rig.motion(bake,frame,CLIPS)
use core
use core.math (sin,cos,sqrt)
use core.math.parse.3d.gltf.builder as gb
use core.os.render.viewer.graphics.geometry.vector as v
use core.os.render.viewer.graphics.geometry.quaternion (qmul,qrotate,qinverse,qnorm,qaxis,qaxes,bound)

;; Name, seconds, loops.
def list CLIPS=[["Idle",4.8,true],["Walk",0.967,true],["Run",0.667,true],["Backpedal",0.633,true],["Takeoff",0.40,false],
   ["Airborne",2.60,true],["Land",0.633,false],["Walk land",0.533,false],["Run land",0.667,false]]
def f64 TAU=6.28318530718
def f64 FPS=30.0

fn _wave(f64 t,f64 peak,f64 beats=1.0) f64 { cos(TAU*beats*(t-peak)) }

fn _wrap(f64 t) f64 { def f64 u=t-float(int(t)) u<0.0 ? u+1.0 : u }

;; Smooth curve through [time,values...] rows; `loop` closes it at time 1.
fn _curve(list rows,f64 t,bool loop) list {
   def int n=rows.len
   mut int i=0
   while i<n-1 && float(rows[i+1][0])<=t { i+=1 }
   if !loop && i>=n-1 { return rows[n-1] }
   def int next=(i+1)%n,before=i>0 ? i-1 : (loop ? n-1 : 0),after=loop ? (i+2)%n : (i+2<n ? i+2 : n-1)
   def f64 a=rows[i][0],b=float(rows[next][0])+(i==n-1 ? 1.0 : 0.0)
   def f64 z=float(rows[before][0])-(loop && i==0 ? 1.0 : 0.0),y=float(rows[after][0])+(loop && i+2>=n ? 1.0 : 0.0)
   def f64 h=b-a,u=bound((t-a)/h,0.0,1.0)
   mut list out=[t]
   for k in range(1,rows[i].len) {
      def f64 p=rows[i][k],q=rows[next][k]
      def f64 m=b>z ? (q-float(rows[before][k]))/(b-z)*h : 0.0,w=y>a ? (float(rows[after][k])-p)/(y-a)*h : 0.0
      def f64 uu=u*u,uuu=uu*u
      out=out.append((2.0*uuu-3.0*uu+1.0)*p+(uuu-2.0*uu+u)*m+(3.0*uu-2.0*uuu)*q+(uuu-uu)*w)
   }
   out
}

;; Foot paths over one cycle from touchdown: [time,ball of foot z,lift,pitch].
;; Positive pitch points the toes down. The first rows are the stance.
def list WALK_FOOT=[[0.0,0.375,0.0,-17.0],[0.08,0.270,0.0,0.0],[0.30,-0.020,0.0,1.0],[0.45,-0.215,0.0,10.0],[0.60,-0.400,0.0,42.0],
   [0.70,-0.330,0.085,54.0],[0.80,-0.020,0.095,26.0],[0.90,0.290,0.060,-6.0],[0.96,0.385,0.024,-17.0]]
def list RUN_FOOT=[[0.0,0.270,0.0,-5.0],[0.08,0.120,0.0,0.0],[0.18,-0.110,0.0,10.0],[0.30,-0.380,0.0,46.0],[0.41,-0.520,0.170,74.0],
   [0.55,-0.400,0.390,82.0],[0.68,-0.010,0.350,44.0],[0.80,0.300,0.210,8.0],[0.92,0.350,0.060,-7.0]]
def list BACK_FOOT=[[0.0,-0.250,0.0,24.0],[0.10,-0.140,0.0,6.0],[0.28,0.080,0.0,0.0],[0.44,0.260,0.0,-7.0],[0.54,0.300,0.050,-10.0],
   [0.66,0.180,0.130,8.0],[0.80,-0.120,0.150,28.0],[0.92,-0.270,0.055,32.0]]

;; Held poses for one-shot clips: time, hip height, hip z, pelvis pitch, back
;; pitch, head pitch, then each arm (swing, spread, twist, elbow) and each
;; foot (ball z, lift, pitch), left first.
def list TAKEOFF=[[0.0,0.700,-0.05,16.0,26.0,-22.0,-34.0,16.0,14.0,34.0,-30.0,16.0,14.0,38.0,0.140,0.0,0.0,0.060,0.0,10.0],
   [0.14,0.880,0.00,8.0,12.0,-10.0,24.0,18.0,18.0,48.0,30.0,18.0,18.0,52.0,0.120,0.0,16.0,0.010,0.0,30.0],
   [0.26,0.965,0.02,2.0,2.0,2.0,58.0,24.0,22.0,50.0,46.0,26.0,20.0,46.0,0.090,0.055,30.0,-0.070,0.030,46.0],
   [0.40,0.985,0.02,3.0,3.0,2.0,44.0,34.0,20.0,46.0,28.0,38.0,16.0,42.0,0.140,0.200,16.0,-0.120,0.120,44.0]]
def list LAND=[[0.0,0.945,-0.02,4.0,6.0,-2.0,26.0,34.0,12.0,40.0,20.0,36.0,12.0,38.0,0.150,0.0,6.0,0.040,0.0,10.0],
   [0.13,0.660,-0.08,18.0,24.0,-18.0,14.0,28.0,14.0,46.0,8.0,30.0,14.0,46.0,0.150,0.0,0.0,0.040,0.0,0.0],
   [0.28,0.700,-0.07,16.0,22.0,-18.0,2.0,22.0,14.0,40.0,-2.0,24.0,14.0,40.0,0.150,0.0,0.0,0.040,0.0,0.0],
   [0.46,0.860,-0.02,6.0,10.0,-8.0,2.0,14.0,12.0,26.0,2.0,14.0,12.0,26.0,0.150,0.0,0.0,0.040,0.0,0.0],
   [0.633,0.930,0.0,1.0,3.0,-2.0,3.0,10.0,12.0,18.0,3.0,10.0,12.0,18.0,0.150,0.0,0.0,0.040,0.0,0.0]]
def list WALK_LAND=[[0.0,0.880,0.0,5.0,8.0,-4.0,-6.0,24.0,14.0,34.0,26.0,24.0,14.0,40.0,0.300,0.0,-6.0,-0.140,0.0,14.0],
   [0.14,0.700,-0.02,14.0,20.0,-14.0,-14.0,20.0,14.0,40.0,30.0,20.0,16.0,48.0,0.180,0.0,0.0,-0.240,0.0,34.0],
   [0.30,0.760,0.0,12.0,16.0,-12.0,2.0,16.0,14.0,36.0,12.0,16.0,14.0,38.0,-0.040,0.0,0.0,-0.100,0.090,34.0],
   [0.44,0.870,0.0,5.0,8.0,-6.0,20.0,12.0,14.0,28.0,-12.0,12.0,12.0,22.0,-0.230,0.0,10.0,0.210,0.060,2.0],
   [0.533,0.900,0.0,3.0,5.0,-3.0,24.0,10.0,14.0,26.0,-18.0,10.0,12.0,18.0,-0.320,0.0,26.0,0.340,0.0,-12.0]]
def list RUN_LAND=[[0.0,0.860,0.0,10.0,12.0,-8.0,-30.0,20.0,14.0,70.0,34.0,20.0,18.0,82.0,0.270,0.0,-4.0,-0.330,0.210,60.0],
   [0.14,0.740,-0.02,16.0,20.0,-16.0,-22.0,18.0,14.0,66.0,30.0,18.0,18.0,80.0,0.000,0.0,2.0,-0.300,0.300,70.0],
   [0.30,0.820,0.0,13.0,15.0,-13.0,8.0,14.0,16.0,74.0,2.0,14.0,16.0,74.0,-0.350,0.0,40.0,0.020,0.270,40.0],
   [0.46,0.900,0.0,10.0,11.0,-10.0,36.0,12.0,18.0,82.0,-28.0,12.0,14.0,68.0,-0.480,0.200,74.0,0.330,0.090,-4.0],
   [0.667,0.880,0.0,10.0,11.0,-10.0,20.0,12.0,18.0,78.0,-14.0,12.0,14.0,72.0,-0.200,0.360,66.0,0.020,0.0,2.0]]

fn _gait(str name,f64 t) dict {
   def bool run=name=="Run",back=name=="Backpedal"
   def list path=run ? RUN_FOOT : (back ? BACK_FOOT : WALK_FOOT)
   ;; Left touchdown. The right foot follows half a cycle later.
   def f64 down=run ? 0.30 : (back ? 0.45 : 0.27)
   def l=_curve(path,_wrap(t-down),true),r=_curve(path,_wrap(t-down-0.5),true)
   def f64 step=_wave(t,down+(back ? 0.5 : 0.0)),track=run ? 0.070 : 0.088
   ;; The hips ride over the straight leg in a walk and between steps in a run.
   def f64 high=run ? 0.918+0.034*_wave(t,0.20,2.0) : (back ? 0.905+0.018*_wave(t,0.20,2.0) : 0.936+0.016*_wave(t,0.03,2.0))
   def f64 carry=_wave(t,down+(run ? 0.15 : 0.28))
   def f64 swing=run ? 40.0 : (back ? 20.0 : 25.0),rest=run ? -2.0 : 1.0
   ;; Arms trail their own leg by a touch; the elbow opens behind the body.
   def f64 la=-_wave(t,down+0.03)*(back ? -1.0 : 1.0),ra=-la
   def f64 bend=run ? 80.0 : (back ? 46.0 : 22.0),give=run ? 14.0 : 12.0
   {"hips":[(run ? 0.012 : 0.017)*carry,high,-0.005],"pelvis":[run ? 7.0 : (back ? 1.0 : 2.0),-6.5*step*(run ? 1.2 : 1.0),(run ? -3.0 : -3.5)*carry],
      "back":[run ? 9.0 : (back ? 3.0 : 3.0),12.0*step*(run ? 1.3 : 0.9),(run ? 3.0 : 3.0)*carry],"head":[run ? -11.0 : -2.0,-5.0*step,0.5*carry],
      "arms":[[rest+swing*la,run ? 13.0 : 9.0,run ? 20.0 : 10.0,bend+give*la],[rest+swing*ra,run ? 13.0 : 9.0,run ? 20.0 : 10.0,bend+give*ra]],
      "feet":[[track,l[1],l[2],l[3],5.0],[-track,r[1],r[2],r[3],-5.0]]}
}

fn _held(list rows,f64 t) dict {
   def r=_curve(rows,t,false)
   {"hips":[0.0,r[1],r[2]],"pelvis":[r[3],0.0,0.0],"back":[r[4],0.0,0.0],"head":[r[5],0.0,0.0],
      "arms":[[r[6],r[7],r[8],r[9]],[r[10],r[11],r[12],r[13]]],"feet":[[0.120,r[14],r[15],r[16],8.0],[-0.120,r[17],r[18],r[19],-8.0]]}
}

fn _still(str name,f64 t) dict {
   if name=="Airborne" {
      ;; Loose and nearly round, with the limbs drifting out of step.
      def f64 a=_wave(t,0.1),b=_wave(t,0.35)
      return {"hips":[0.0,1.000+0.010*b,0.01],"pelvis":[4.0+1.5*a,0.0,1.0*b],"back":[4.0-2.0*a,1.5*b,0.0],"head":[1.0+a,0.0,0.0],
         "arms":[[24.0+7.0*a,40.0+4.0*b,16.0,44.0-6.0*a],[14.0-7.0*b,43.0-4.0*a,16.0,42.0+6.0*b]],
         "feet":[[0.105,0.170+0.020*b,0.250+0.020*a,14.0+4.0*a,6.0],[-0.105,-0.110-0.020*a,0.150+0.015*b,42.0+4.0*b,-6.0]]}
   }
   ;; Standing: a slow breath, and the weight drifting between the feet.
   def f64 breath=_wave(t,0.25,2.0),drift=_wave(t,0.4)
   {"hips":[0.012*drift,0.970-0.002*breath,-0.010],"pelvis":[0.0,-1.5,-0.8*drift],"back":[-2.4-0.9*breath,-3.0,0.8*drift],"head":[2.6+0.6*breath,3.5+1.5*drift,0.0],
      "arms":[[2.0+0.8*breath,9.0+0.7*breath,10.0,15.0],[-1.0+0.8*breath,9.0+0.7*breath,10.0,17.0]],
      "feet":[[0.125,0.165,0.0,0.0,9.0],[-0.125,0.020,0.0,0.0,-13.0]]}
}

fn _plan(str name,f64 seconds,f64 length) dict {
   if name=="Walk" || name=="Run" || name=="Backpedal" { return _gait(name,seconds/length) }
   if name=="Takeoff" { return _held(TAKEOFF,seconds) }
   if name=="Land" { return _held(LAND,seconds) }
   if name=="Walk land" { return _held(WALK_LAND,seconds) }
   if name=="Run land" { return _held(RUN_LAND,seconds) }
   _still(name,seconds/length)
}

fn _turn(list a) list { qmul(qaxis(1,float(a[1])),qmul(qaxis(0,float(a[0])),qaxis(2,float(a[2])))) }

;; Rotation of a limb segment from the T-pose: `along` is where it now
;; points and `hinge` the axle it folds about.
fn _leg_frame(list along,list hinge) list {
   def y=v.vscale(along,-1.0),x=v.vunit(v.vmad(hinge,y,-v.vdot(hinge,y)))
   qaxes(x,y,v.vcross(x,y))
}

fn _arm_frame(list along,list hinge,f64 side) list {
   def x=v.vscale(along,side)
   def z=v.vunit(v.vmad(v.vscale(hinge,side),x,-side*v.vdot(hinge,x)))
   qaxes(x,v.vcross(z,x),z)
}

fn _metres(dict j) list { v.vscale(j["at"],0.001) }

fn frame(list joint,str name,f64 seconds,f64 length) dict {
   "One moment of a clip: {hips, turns}, the hip position in metres and the local rotation of joints 1 to 21."
   def plan=_plan(name,seconds,length)
   mut list world=[]
   for i in range(22) { world=world.append([0.0,0.0,0.0,1.0]) }
   def pelvis=_turn(plan["pelvis"]),hips=plan["hips"]
   world[1]=pelvis
   def back=plan["back"]
   world[2]=qmul(pelvis,_turn(v.vscale(back,0.45)))
   world[3]=qmul(world[2],_turn(v.vscale(back,0.55)))
   world[12]=qmul(world[3],_turn(v.vscale(plan["head"],0.4)))
   world[13]=qmul(world[12],_turn(v.vscale(plan["head"],0.6)))
   for s in range(2) {
      def f64 side=s==0 ? 1.0 : -1.0
      def int c=s==0 ? 4 : 8,t=s==0 ? 14 : 18
      ;; Arm: hang from the chest, swing, spread, then fold at the elbow.
      def arm=plan["arms"][s]
      def f64 spread=float(arm[1])*0.01745329252,twist=float(arm[2])*0.01745329252,fold=float(arm[3])*0.01745329252
      def swing=qmul(world[3],qaxis(0,-float(arm[0])))
      def upper=qrotate(swing,[side*sin(spread),-cos(spread),0.0])
      def ahead=qrotate(swing,[-side*sin(twist)*cos(spread),-sin(twist)*sin(spread),cos(twist)])
      def fore=v.vmad(v.vscale(upper,cos(fold)),ahead,sin(fold))
      def axle=v.vunit(v.vcross(upper,ahead))
      world[c]=qmul(world[3],qaxis(2,side*0.03*float(arm[1])))
      world[c+1]=_arm_frame(upper,axle,side)
      world[c+2]=_arm_frame(fore,axle,side)
      ;; Hand: fingers carry on from the forearm, thumb leads, palm inwards.
      def thumb=v.vunit(v.vmad(v.vscale(upper,-sin(fold)),ahead,cos(fold)))
      def x=v.vscale(fore,side)
      world[c+3]=qmul(qaxes(x,v.vcross(thumb,x),thumb),joint[c+3]["q"])
      ;; Leg: place the foot on its ball or heel, then solve the knee.
      def f=plan["feet"][s]
      def f64 pitch=f[3]
      def heading=qaxis(1,f[4]),sole=qmul(heading,qaxis(0,pitch))
      def ankle_at=_metres(joint[t+2]),toe_at=_metres(joint[t+3])
      def ball=[f[0],float(toe_at[1])+float(f[2]),f[1]]
      mut list ankle=v.vadd(ball,qrotate(sole,v.vsub(ankle_at,toe_at)))
      if pitch<0.0 {
         def heel=[0.0,-0.094,-0.070]
         def flat=v.vadd(ball,qrotate(heading,v.vsub(ankle_at,toe_at)))
         ankle=v.vsub(v.vadd(flat,qrotate(heading,heel)),qrotate(sole,heel))
      }
      def hip=v.vadd(hips,qrotate(pelvis,v.vsub(_metres(joint[t]),_metres(joint[1]))))
      def f64 thigh=float(_metres(joint[t])[1])-float(_metres(joint[t+1])[1]),shin=float(_metres(joint[t+1])[1])-float(ankle_at[1])
      def reach=v.vsub(ankle,hip)
      def f64 far=sqrt(v.vdot(reach,reach)),d=bound(far,0.2,(thigh+shin)*0.9985)
      def line=v.vscale(reach,1.0/far)
      def aim=qrotate(qmul(pelvis,qaxis(1,0.6*float(f[4]))),[0.0,0.0,1.0])
      def knee=v.vunit(v.vmad(aim,line,-v.vdot(aim,line)))
      def f64 k=bound((thigh*thigh+d*d-shin*shin)/(2.0*thigh*d),-1.0,1.0)
      def down=v.vmad(v.vscale(line,k),knee,sqrt(1.0-k*k))
      def lower=v.vunit(v.vsub(v.vscale(line,d),v.vscale(down,thigh)))
      def pin=v.vunit(v.vcross(knee,line))
      world[t]=_leg_frame(down,pin)
      world[t+1]=_leg_frame(lower,pin)
      world[t+2]=sole
      ;; Toes stay flat on the floor until the foot leaves it.
      def f64 air=bound(float(f[2])/0.06,0.0,1.0)
      world[t+3]=pitch>0.0 ? qmul(heading,qaxis(0,pitch*0.75*air)) : sole
   }
   mut list turns=[]
   for i in range(1,22) { turns=turns.append(qnorm(qmul(qinverse(world[int(joint[i]["parent"])]),world[i]))) }
   {"hips":hips,"turns":turns}
}

fn _floats(dict ctx,list values,str shape,int count,dict extra={}) int { gb.add_accessor(ctx,gb.pack_f32(values),5126,shape,count,extra) }

fn bake(dict ctx,list joint) {
   "Add every clip in CLIPS to the document. Joint i must be node i."
   for clip in CLIPS {
      def str name=clip[0]
      def f64 length=clip[1]
      def int count=int(length*FPS+0.5)+1
      mut list times=[],hips=[],tracks=[]
      for i in range(21) { tracks=tracks.append([]) }
      mut list last=[]
      for n in range(count) {
         def f64 t=length*float(n)/float(count-1)
         ;; A loop ends exactly where it starts.
         def f=frame(joint,name,clip[2] && n==count-1 ? 0.0 : t,length)
         append(times,t)
         for a in f["hips"] { append(hips,float(a)) }
         for i in range(21) {
            mut list q=f["turns"][i]
            if last.len>0 {
               def p=last[i]
               if float(p[0])*float(q[0])+float(p[1])*float(q[1])+float(p[2])*float(q[2])+float(p[3])*float(q[3])<0.0 { q=[-float(q[0]),-float(q[1]),-float(q[2]),-float(q[3])] }
            }
            f["turns"][i]=q
            def list track=tracks[i]
            for a in q { append(track,float(a)) }
         }
         last=f["turns"]
      }
      def int time=_floats(ctx,times,"SCALAR",count,{"min":[0.0],"max":[length]})
      def anim={"name":name,"samplers":[],"channels":[],"extras":{"source":"rig/motion.ny","loop":clip[2]}}
      append(anim["samplers"],{"input":time,"output":_floats(ctx,hips,"VEC3",count),"interpolation":"LINEAR"})
      append(anim["channels"],{"sampler":0,"target":{"node":1,"path":"translation"}})
      for i in range(21) {
         append(anim["samplers"],{"input":time,"output":_floats(ctx,tracks[i],"VEC4",count),"interpolation":"LINEAR"})
         append(anim["channels"],{"sampler":i+1,"target":{"node":i+1,"path":"rotation"}})
      }
      gb.push(ctx["doc"],"animations",anim)
   }
}
