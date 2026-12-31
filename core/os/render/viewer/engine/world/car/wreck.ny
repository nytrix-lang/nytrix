;; Keywords: car damage wreck bullet glass tyre panel fire explosion
;; What happens to one car that is hit, by a wall, a round or a blast. Panels
;; bend, take holes, work loose and come off; glass stars and bursts; lamps go
;; dark; tyres go flat and wheels come off. An engine or a tank shot through
;; smokes, burns and at last blows up, which leaves a charred shell. bind says
;; which car is meant; carview must hold the same one.
module core.os.render.viewer.engine.world.car.wreck(contact,fresh,bind,whole,harm,burnt,burning,dead,crash,blow,bullet,glass,shock,step,quiet,tail_lamps,TANK,ENGINE)
use core
use core.str as str
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qrotate,qinverse)
use core.math (sqrt,abs,exp,sin,cos)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh (low,high,read_f,write_f)
use core.math.physics.trace as cast
use core.os.render.viewer.engine.world.car.carview as view
use core.os.render.viewer.engine.world.car.carfx as carfx
use core.os.render.viewer.graphics.geometry.car as shape

def f64 FUSE=5.5
def int LOOSE=18
def list LAMPS=["lamp_head_l","lamp_head_r","lamp_tail_l","lamp_tail_r","lamp_fog_l","lamp_fog_r","signal_l","signal_r","reverse_l","reverse_r","roof_light_l","roof_light_r","wing_stop_l","wing_stop_r"]

fn fresh(int preset,int shell) dict {
   "The record of an undamaged car. lot.ny adds the car itself to it."
   {"preset":preset,"shell":shell,"toll":{},"dead":{},"pieces":[],"harm":0.0,"fume":0.0,"fuse":0.0,"burnt":0.0,"boom":[],"seed":17*preset+3}
}

mut dict _wk={}

fn bind(dict record) { _wk=record }

fn harm() f64 { float(_wk["harm"]) }

fn burnt() bool { float(_wk["burnt"])>0.0 }

fn burning() bool { float(_wk["fuse"])>0.0 }

fn dead(str name) bool { _wk["dead"].contains(name) }

fn quiet() bool {
   "Nothing about the car moves or burns any more."
   if burning() || (burnt() && float(_wk["burnt"])<34.0) { return false }
   for p in _wk["pieces"] { if float(p[6])<=0.6 { return false } }
   true
}

fn ENGINE() list { if _wk["shell"]==8 { return [0.0,0.0,0.0] } return shape.cage(int(_wk["shell"])) ? [0.0,0.10,-1.20] : [0.0,0.16,1.35] }

fn TANK() list { if _wk["shell"]==8 { return [0.0,0.31,0.2] } return shape.cage(int(_wk["shell"])) ? [0.0,0.02,-0.55] : [0.0,0.02,-1.45] }

fn whole(ptr v) {
   "Good as new."
   car.repair(v) view.mend()
   _wk["toll"]={} _wk["dead"]={} _wk["pieces"]=[] _wk["harm"]=0.0 _wk["fume"]=0.0 _wk["fuse"]=0.0 _wk["burnt"]=0.0 _wk["boom"]=[]
}

fn _luck() f64 {
   def int s=(int(_wk["seed"])*1103515245+12345)&0x7fffffff
   _wk["seed"]=s
   float((s>>8)&65535)/65536.0
}

fn _world(ptr v,f64 x,f64 y,f64 z) list { return [car.world_point(v,x,y,z,0),car.world_point(v,x,y,z,1),car.world_point(v,x,y,z,2)] }

fn _turned(ptr v,f64 x,f64 y,f64 z) list {
   ;; A direction on the car, in the world.
   mut list n=[]
   for k in range(3) { n=n.append(x*car.axis_x(v,k)+y*car.axis_y(v,k)+z*car.axis_z(v,k)) }
   n
}

fn _pose(ptr v) list { return [read_f(v,car.SHOW+3),read_f(v,car.SHOW+4),read_f(v,car.SHOW+5),read_f(v,car.SHOW+6)] }

fn _place(str name,list at) {
   if str.startswith(name,"wheel_") {
      view.wheel_fly(int(load8(name,6))-48,at)
   } else { view.fly(name,at) }
}

fn _piece(str name,list at,list turn,list vel,list spin,f64 ball,list half,list scale=[]) {
   mut list all=_wk["pieces"]
   if all.len>=LOOSE { _place(to_str(all[0][0]),[]) all=all[1:all.len] }
   _wk["pieces"]=all.append([name,at,turn,vel,spin,ball,0.0,half,scale])
}

fn _throw(ptr v,str name,list n,f64 j) {
   if dead(name) || view.hidden(name) { return }
   ;; A detached door cannot leave its mirror suspended at the hinge.
   if name=="door_l" { _throw(v,"mirror_l",n,j) }
   elif name=="door_r" { _throw(v,"mirror_r",n,j) }
   def c=view.centre(name),h=view.half(name),at=view.point_out(float(c[0]),float(c[1]),float(c[2]))
   def f64 side=float(c[0])>0.05 ? 1.0 : (float(c[0])< -0.05 ? -1.0 : 0.0)
   mut list vel=[]
   for k in range(3) { vel=vel.append(0.72*car.point_speed(v,float(at[0]),float(at[1]),float(at[2]),k)+car.axis_x(v,k)*side*(1.4+0.06*j)+car.axis_y(v,k)*(1.6+0.05*j)+float(n[k])*0.12*j) }
   _wk["dead"][name]=true
   view.gone(name,true)
   view.detach_lamps(name)
   def f64 thin=low(float(h[0]),low(float(h[1]),float(h[2])))
   _piece(name,at,_pose(v),vel,[2.0*side+float(n[2])*3.0,1.1*side,-3.5*side+float(n[0])*3.0],high(0.07,0.5*thin+0.04),h)
}

fn _drop_wheel(ptr v,int i,f64 out,f64 up) {
   def int w=car.wheel(i)
   if read_f(v,w+26)>0.5 { return }
   def f64 side=i%2==0 ? 1.0 : -1.0,r=read_f(v,spec.WHEEL_R),wide=read_f(v,spec.WHEEL_W)
   def bool bike=read_f(v,spec.MOTORCYCLE)>0.5
   def f64 x=bike ? 0.0 : side*(read_f(v,i<2 ? spec.TRACK_F : spec.TRACK_R)+0.10),y=car.mount(v)-read_f(v,w+27),z=read_f(v,i<2 ? spec.BASE_F : spec.BASE_R)
   def at=view.point_out(x,y+0.05,z)
   mut list vel=[]
   for k in range(3) { vel=vel.append(car.point_speed(v,float(at[0]),float(at[1]),float(at[2]),k)+car.axis_x(v,k)*side*out+car.axis_y(v,k)*up+car.axis_z(v,k)*(2.0*_luck()-1.0)*out*0.5) }
   if bike { write_f(v,car.wheel(i^1)+26,1.0) }
   write_f(v,w+26,1.0) car.wake(v)
   _piece("wheel_"+to_str(i),at,_pose(v),vel,_turned(v,5.0+4.0*_luck(),1.5*side,side*(1.2+out*0.6)),0.5*wide+0.04,[0.5*wide,r,r],[wide/0.274,r/0.345])
}

fn tail_lamps() list {
   mut list out=[]
   for g in ["lamp_tail_l","lamp_tail_r"] { if !dead(g) && !view.hidden(g) { out=out.append(view.centre(g)) } }
   out
}

;; Trace the walker's capsule through the piece's local box. Sample the
;; relative motion so a flying wheel and a sprinting player cannot cross
;; between updates. The earliest approaching contact wakes even a cold part.
fn contact(dict body,f64 dt) bool {
   def list pieces=_wk["pieces"]
   if body.len==0 || pieces.len==0 || dt<=0.0 { _wk["walker"]=[] return false }
   def here=[body["x"],body["y"],body["z"]]
   def previous=_wk.get("walker",[])
   _wk["walker"]=here
   def velocity=[body["vx"],body["vy"],body["vz"]]
   def f64 height=high(0.47,1.75-0.62*float(body.get("crouch",0.0))-1.3*float(body.get("prone",0.0)))
   def f64 step=low(dt,0.05)
   mut list travel=previous.len==3 ? vec.vsub(here,previous) : [0.0,0.0,0.0]
   def f64 limit=0.65+dt*(2.0+sqrt(vec.vdot(velocity,velocity)))
   if vec.vdot(travel,travel)>limit*limit { travel=[0.0,0.0,0.0] }
   mut bool touched=false
   for piece in pieces {
      def p=piece[1],q=piece[2],v=piece[3],w=piece[4],h=piece[7]
      def delta=vec.vsub(here,p)
      def f64 range_m=height+sqrt(vec.vdot(h,h))+sqrt(vec.vdot(travel,travel))+step*sqrt(vec.vdot(v,v))
      if vec.vdot(delta,delta)>range_m*range_m { continue }
      def inv=qinverse(q)
      def start=qrotate(inv,vec.vsub(delta,travel))
      def path=qrotate(inv,vec.vmad(travel,v,-step))
      def up=qrotate(inv,[0.0,1.0,0.0])
      def int samples=1+int(low(64.0,sqrt(vec.vdot(path,path))/0.14))
      def int rings=1+int((height-0.46)/0.20)
      mut bool hit=false
      for i in range(samples+1) {
         if hit { break }
         def base=vec.vmad(start,path,float(i)/float(samples))
         for j in range(rings+1) {
            def center=vec.vmad(base,up,0.05+(height-0.46)*float(j)/float(rings))
            def point=[0.0,0.0,0.0]
            for k in range(3) { point[k]=high(-float(h[k]),low(float(h[k]),float(center[k]))) }
            def gap=vec.vsub(point,center)
            def f64 d2=vec.vdot(gap,gap)
            if d2>0.26*0.26 { continue }
            def arm=qrotate(q,point)
            def relative=vec.vsub(vec.vsub(velocity,v),vec.vcross(w,arm))
            def f64 speed=sqrt(vec.vdot(relative,relative))
            if speed<0.08 { continue }
            def n=d2>1e-8 ? qrotate(q,vec.vscale(gap,1.0/sqrt(d2))) : vec.vscale(relative,1.0/speed)
            def f64 closing=vec.vdot(relative,n)
            if closing<=0.04 { continue }
            ;; Wheels carry more momentum than a thin panel. Cap the
            ;; recoil on the controller and let a glancing blow spin it.
            def f64 mass=piece[8].len==2 ? 19.0 : low(17.0,3.0+12.0*vec.vdot(h,h))
            def f64 kick=low(18.0,1.12*closing*76.0/(76.0+mass))
            def spin=vec.vcross(arm,n)
            def f64 gain=low(24.0,1.8*kick/high(0.04,vec.vdot(h,h)))
            for k in range(3) {
               v[k]=float(v[k])+float(n[k])*kick
               w[k]=float(w[k])+float(spin[k])*gain
               velocity[k]=float(velocity[k])-float(n[k])*low(2.2,kick*mass/76.0)
            }
            piece[6]=0.0 hit=true touched=true
            break
         }
      }
   }
   if touched { body["vx"]=velocity[0] body["vy"]=velocity[1] body["vz"]=velocity[2] }
   touched
}

fn _fall(ptr q,ptr tree,f64 dt) {
   ;; Loose parts: a ball of their thickness for the ground, spin for the eye.
   for p in _wk["pieces"] {
      def str name=to_str(p[0])
      if float(p[6])>0.6 { continue }
      def at=p[1],vel=p[3],spin=p[4],turn=p[2],h=p[7],scale=p[8]
      vel[1]=float(vel[1])-9.81*dt
      def f64 dx=float(vel[0])*dt,dy=float(vel[1])*dt,dz=float(vel[2])*dt,r=float(p[5])
      if cast.recover(q,tree,float(at[0]),float(at[1]),float(at[2]),r) {
         def f64 deep= -cast.fraction(q)
         for k in range(3) { at[k]=float(at[k])+cast.normal(q,k)*high(0.0,deep) }
      }
      if cast.sphere(q,tree,float(at[0]),float(at[1]),float(at[2]),dx,dy,dz,r) {
         def f64 t=high(0.0,cast.fraction(q)-0.01),nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
         at[0]=float(at[0])+t*dx at[1]=float(at[1])+t*dy at[2]=float(at[2])+t*dz
         def f64 into=low(0.0,float(vel[0])*nx+float(vel[1])*ny+float(vel[2])*nz),back=into< -1.2 ? 1.32 : 1.0
         def n=[nx,ny,nz]
         ;; Metal on asphalt: scrape to a stop and settle flat.
         for k in range(3) { vel[k]=(float(vel[k])-back*into*float(n[k]))*exp(-3.2*dt) spin[k]=float(spin[k])*exp(-5.0*dt) }
         if into< -2.5 { spin[0]=float(spin[0])-1.2*into*nz-0.4*into spin[2]=float(spin[2])+1.2*into*nx if scale.len==0 { carfx.burst(at,n,3,0) } }
      } else { at[0]=float(at[0])+dx at[1]=float(at[1])+dy at[2]=float(at[2])+dz }
      def f64 a=0.5*dt*float(spin[0]),b=0.5*dt*float(spin[1]),c=0.5*dt*float(spin[2])
      def f64 x=float(turn[0]),y=float(turn[1]),z=float(turn[2]),w=float(turn[3])
      def f64 nx=x+a*w+b*z-c*y,ny=y+b*w+c*x-a*z,nz=z+c*w+a*y-b*x,nw=w-a*x-b*y-c*z
      def f64 l=1.0/sqrt(nx*nx+ny*ny+nz*nz+nw*nw)
      turn[0]=nx*l turn[1]=ny*l turn[2]=nz*l turn[3]=nw*l
      def f64 going=float(vel[0])*float(vel[0])+float(vel[1])*float(vel[1])+float(vel[2])*float(vel[2])
      ;; The sweep handles fast motion. Project the turned part's half extents
      ;; onto world up so a long door cannot sink on edge.
      def up=[2.0*(nx*ny+nz*nw)*l*l,1.0-2.0*(nx*nx+nz*nz)*l*l,2.0*(ny*nz-nx*nw)*l*l]
      def f64 height=abs(float(up[0]))*float(h[0])+abs(float(up[1]))*float(h[1])+abs(float(up[2]))*float(h[2])
      def f64 reach=high(r,height)+0.035
      def bool floor=cast.ray(q,tree,float(at[0]),float(at[1]),float(at[2]),0.0,-reach,0.0) && cast.normal(q,1)>0.75
      if floor {
         def f64 depth=height-reach*cast.fraction(q)
         if depth>0.0 {
            at[1]=float(at[1])+depth
            if float(vel[1])<0.0 { vel[1]=float(vel[1])< -2.0 ? -0.24*float(vel[1]) : 0.0 }
            def f64 drag=exp(-4.0*dt)
            vel[0]=float(vel[0])*drag vel[2]=float(vel[2])*drag
            ;; Topple onto the broad side: turn the thin axis upright.
            mut int k=0
            for i in range(1,3) { if float(h[i])<float(h[k]) { k=i } }
            def f64 ax=k==0 ? 1.0-2.0*(ny*ny+nz*nz)*l*l : (k==1 ? 2.0*(nx*ny-nz*nw)*l*l : 2.0*(nx*nz+ny*nw)*l*l)
            def f64 az=k==0 ? 2.0*(nx*nz-ny*nw)*l*l : (k==1 ? 2.0*(ny*nz+nx*nw)*l*l : 1.0-2.0*(nx*nx+ny*ny)*l*l)
            def f64 s=float(up[k])<0.0 ? -1.0 : 1.0,ease=low(1.0,7.0*dt)
            spin[0]=float(spin[0])*(1.0-ease)-s*az*6.0*ease
            spin[2]=float(spin[2])*(1.0-ease)+s*ax*6.0*ease
            spin[1]=float(spin[1])*drag
         }
      }
      def f64 rolling=abs(float(spin[0]))+abs(float(spin[1]))+abs(float(spin[2]))
      p[6]=floor && going<0.03 && rolling<0.18 ? float(p[6])+dt : 0.0
      _place(name,scale.len==2 ? [at,turn,scale[0],scale[1]] : [at,turn])
   }
}

fn _pane_out(ptr v,str g) {
   def c=view.centre(g),at=view.point_out(float(c[0]),float(c[1]),float(c[2]))
   mut list push=[]
   for k in range(3) { push=push.append(car.point_speed(v,float(at[0]),float(at[1]),float(at[2]),k)) }
   for p in view.shatter(g,push,car.world_point(v,0.0,0.0,0.0,1)-read_f(v,spec.HEIGHT)) { carfx.burst(p,[0.0,0.6,0.0],2,1) }
}

fn _break_glass(ptr v,f64 x,f64 y,f64 z,f64 j,int seed) {
   ;; The pane nearest the blow, and with a hard one the rest as well.
   for g in view.PANES() {
      if view.hidden(g) || view.pane_state(g)>=2.0 { continue }
      def c=view.centre(g),h=view.half(g)
      def f64 dx=high(0.0,abs(x-float(c[0]))-float(h[0])),dy=high(0.0,abs(y-float(c[1]))-float(h[1])),dz=high(0.0,abs(z-float(c[2]))-float(h[2]))
      def f64 far=sqrt(dx*dx+dy*dy+dz*dz)
      if far>1.5 && j<17.0 { continue }
      if view.crack(g,x,y,z,low(1.0,j*0.055/(0.5+far)),seed) { _pane_out(v,g) }
   }
}

fn _wear(ptr v,str name,f64 much,list n,f64 j) {
   ;; A panel hangs on until it has taken enough.
   if !view.PANELS().contains(name) { return }
   def f64 worn=float(_wk["toll"].get(name,0.0))+much
   _wk["toll"][name]=worn
   if worn>0.42 { _throw(v,name,n,j) }
}

fn _lamp_out(str g,list n) {
   if dead(g) || view.hidden(g) { return }
   def c=view.centre(g)
   _wk["dead"][g]=true
   carfx.burst(view.point_out(float(c[0]),float(c[1]),float(c[2])),n,4,1)
}

fn blow(ptr v,f64 x,f64 y,f64 z,f64 lx,f64 ly,f64 lz,f64 j,int seed) {
   "A blunt blow at a point of the car, along the direction l on the car. j: change of speed it gave, m/s."
   if j<1.3 { return }
   def n=_turned(v,lx,ly,lz)
   carfx.burst(_world(v,x,y,z),n,int(low(26.0,2.0*j)),0)
   ;; Driving into things smokes the engine; only gunfire and blasts light it.
   def f64 was=harm()
   _wk["harm"]=high(was,low(0.95,was+0.018*high(0.0,j-2.5)))
   def parts=view.dent(x,y,z,lx,ly,lz,low(0.40,0.022*j),low(1.25,0.38+0.055*j))
   if j>4.5 { _break_glass(v,x,y,z,j,seed) }
   for hit in parts { _wear(v,to_str(hit[0]),float(hit[1])*(0.5+0.07*j),n,j) }
   if j<=4.0 { return }
   for g in LAMPS {
      if dead(g) || view.hidden(g) { continue }
      def c=view.centre(g)
      def f64 dx=x-float(c[0]),dy=y-float(c[1]),dz=z-float(c[2])
      if dx*dx+dy*dy+dz*dz<0.22+0.012*j { _lamp_out(g,n) }
   }
   for w in range(4) {
      def int o=car.wheel(w)
      def f64 s=w%2==0 ? 1.0 : -1.0
      def f64 dx=x-s*read_f(v,w<2 ? spec.TRACK_F : spec.TRACK_R),dz=z-read_f(v,w<2 ? spec.BASE_F : spec.BASE_R)
      if dx*dx+dz*dz>0.95 { continue }
      def f64 bend=0.0035*(j-4.0)
      write_f(v,o+18,low(0.14,high(-0.14,read_f(v,o+18)+(dz>0.0 ? -s : s)*bend)))
      write_f(v,o+19,low(0.16,high(-0.16,read_f(v,o+19)+s*bend)))
      if j>19.0 { _=car.deflate(v,w) }
   }
}

fn crash(ptr v,int seed) f64 {
   "Every blow the solver recorded since the last call. Returns the hardest."
   mut f64 impact=0.0
   for i in range(car.hit_count(v)) {
      def int a=car.hit(i)
      def f64 j=read_f(v,a+6)/read_f(v,spec.MASS)
      impact=high(impact,j)
      blow(v,read_f(v,a),read_f(v,a+1),read_f(v,a+2),read_f(v,a+3),read_f(v,a+4),read_f(v,a+5),j,a+seed)
   }
   car.clear_hits(v)
   impact
}

fn _near(list a,f64 x,f64 y,f64 z,f64 r) bool {
   def f64 dx=x-float(a[0]),dy=y-float(a[1]),dz=z-float(a[2])
   dx*dx+dy*dy+dz*dz<r*r
}

fn _hurt(f64 much) {
   if burnt() { return }
   def f64 now=harm()+much
   _wk["harm"]=now
   if now<1.0 { return }
   ;; Alight. More of the same brings the end nearer.
   _wk["fuse"]=burning() ? high(0.05,float(_wk["fuse"])-9.0*much) : FUSE
}

fn bullet(ptr v,list hit,list at,list dir,f64 power) {
   "A round striking the car. hit: [distance, piece or wheel number, normal or radius struck]; at and dir on the car; power as on a sentry."
   def f64 x=float(at[0]),y=float(at[1]),z=float(at[2])
   def list go=_turned(v,float(dir[0]),float(dir[1]),float(dir[2])),p=_world(v,x,y,z)
   def f64 kick=3.2*power
   car.push(v,float(p[0]),float(p[1]),float(p[2]),kick*float(go[0]),kick*float(go[1]),kick*float(go[2]))
   if !is_str(hit[1]) {
      def int i=int(hit[1])
      def str key="wheel_"+to_str(i)
      def bool rubber=float(hit[2])>0.60*read_f(v,spec.WHEEL_R)
      if rubber && car.deflate(v,i) { for k in range(5) { carfx.smoke(p,0.0) } }
      if !rubber { carfx.burst(p,[-float(go[0]),-float(go[1]),-float(go[2])],5,0) }
      def f64 worn=float(_wk["toll"].get(key,0.0))+power*(rubber ? 0.0022 : 0.0040)
      _wk["toll"][key]=worn
      if worn>0.62 { _drop_wheel(v,i,1.6,1.0) }
      return
   }
   def str g=hit[1]
   def list n=hit[2]
   def list out=_turned(v,float(n[0]),float(n[1]),float(n[2]))
   carfx.burst(p,out,4,0)
   view.puncture(g,x,y,z,float(n[0]),float(n[1]),float(n[2]))
   if LAMPS.contains(g) { _lamp_out(g,out) }
   ;; Thin steel gives a little with every few rounds.
   def f64 before=float(_wk["toll"].get(g,0.0))
   def f64 much=power*0.0013
   if view.PANELS().contains(g) {
      if int(before*16.0)!=int((before+much)*16.0) { _=view.dent(x,y,z,float(dir[0]),float(dir[1]),float(dir[2]),0.040,0.17) }
      _wear(v,g,much,out,2.0)
   }
   def f64 deep=0.35
   def f64 ix=x+deep*float(dir[0]),iy=y+deep*float(dir[1]),iz=z+deep*float(dir[2])
   _hurt(power*(_near(TANK(),ix,iy,iz,0.62) ? 0.0030 : (_near(ENGINE(),ix,iy,iz,0.72) ? 0.0021 : 0.0006)))
}

fn glass(ptr v,str g,f64 x,f64 y,f64 z,list n,f64 power) bool {
   "A round through a pane. False when the piece is not glass."
   if !view.PANES().contains(g) { return false }
   if view.crack(g,x,y,z,low(0.34,0.0055*power),int(_luck()*9000.0)) { _pane_out(v,g) }
   else { view.puncture(g,x,y,z,float(n[0]),float(n[1]),float(n[2])) }
   true
}

fn shock(ptr v,list centre,f64 reach) {
   "A blast in the world: it shoves, dents, breaks glass and may set the car alight."
   def f64 hx=read_f(v,spec.TRACK_F)+0.08,h=read_f(v,spec.HEIGHT)
   def f64 lx=car.local_point(v,float(centre[0]),float(centre[1]),float(centre[2]),0),ly=car.local_point(v,float(centre[0]),float(centre[1]),float(centre[2]),1),lz=car.local_point(v,float(centre[0]),float(centre[1]),float(centre[2]),2)
   def f64 x=low(hx,high(-hx,lx)),y=low(0.55,high(-0.6*h,ly)),z=low(2.0,high(-2.0,lz))
   def f64 dx=x-lx,dy=y-ly,dz=z-lz,far=sqrt(dx*dx+dy*dy+dz*dz)
   if far>=reach { return }
   def f64 near=1.0-far/reach,force=near*near
   ;; Straight at the middle when the blast sits on the car itself.
   def f64 ax=far>0.12 ? dx/far : -x*0.4,ay=far>0.12 ? dy/far : 0.35-y*0.4,az=far>0.12 ? dz/far : -z*0.25
   def f64 l=1.0/sqrt(ax*ax+ay*ay+az*az+1e-9)
   def go=_turned(v,ax*l,ay*l,az*l),p=_world(v,x,y*0.5,z*0.8)
   def f64 kick=read_f(v,spec.MASS)*force*4.2
   car.push(v,float(p[0]),float(p[1]),float(p[2]),kick*float(go[0]),kick*(high(0.0,float(go[1]))+0.55),kick*float(go[2]))
   if burnt() { return }
   blow(v,x,y,z,ax*l,ay*l,az*l,18.0*force,int(_luck()*9000.0))
   if force>0.5 { for i in range(4) { if _luck()<force*0.5 { _=car.deflate(v,i) } } }
   _hurt(1.9*force)
   ;; A direct hit does not wait for the fire.
   if burning() && force>0.55 { _wk["fuse"]=low(float(_wk["fuse"]),0.10+0.35*_luck()) }
}

fn _burst(ptr v) {
   ;; The tank goes: glass, doors and wheels fly and a black shell is left.
   _wk["fuse"]=0.0 _wk["harm"]=1.0 _wk["burnt"]=0.001
   for g in view.PANES() { if !view.hidden(g) && view.pane_state(g)<2.0 { _pane_out(v,g) } }
   for g in LAMPS { _lamp_out(g,[0.0,1.0,0.0]) }
   _=view.dent(0.0,0.72,-0.25,0.0,1.0,0.0,0.30,1.05)
   _=view.dent(0.70,0.05,-0.30,1.0,0.1,0.0,0.24,1.0)
   _=view.dent(-0.70,0.05,-0.30,-1.0,0.1,0.0,0.24,1.0)
   def t=TANK()
   _=view.dent(float(t[0]),float(t[1])+0.2,float(t[2]),0.0,0.7,-0.7,0.34,1.1)
   for g in view.PANELS() { if _luck()<0.82 { _throw(v,g,[2.0*_luck()-1.0,1.5+1.5*_luck(),2.0*_luck()-1.0],14.0+14.0*_luck()) } }
   def int keep=int(_luck()*3.99)
   for i in range(4) { if i!=keep && (_luck()<0.62 || i==(keep+2)%4) { _drop_wheel(v,i,3.0+3.5*_luck(),3.0+3.0*_luck()) } else { _=car.deflate(v,i) } }
   view.char(1.0)
   def f64 m=read_f(v,spec.MASS),side=_luck()<0.5 ? -1.0 : 1.0
   def p=_world(v,side*(0.18+0.35*_luck()),0.0,float(t[2])*0.4)
   car.push(v,float(p[0]),float(p[1]),float(p[2]),m*(_luck()-0.5),m*(4.6+1.4*_luck()),m*(_luck()-0.5))
   _wk["boom"]=_world(v,0.0,0.35,float(t[2])*0.6)
}

fn step(ptr v,ptr q,ptr tree,f64 dt) list {
   "Loose parts, glass, smoke and fire. Returns where the car blew up this step, or []."
   _fall(q,tree,low(0.05,dt))
   view.glass_step(low(0.05,dt))
   if burning() {
      def f64 left=float(_wk["fuse"])-dt
      _wk["fuse"]=high(0.001,left)
      if left<=0.0 { _burst(v) }
   }
   def f64 since=float(_wk["burnt"])
   if since>0.0 { _wk["burnt"]=since+dt }
   def f64 fire=burning() ? 0.45+0.55*(1.0-float(_wk["fuse"])/FUSE) : (since>0.0 ? low(1.0,high(0.0,(26.0-since)/14.0)) : 0.0)
   def f64 smoke=since>0.0 ? low(1.0,high(0.0,(34.0-since)/10.0)) : high(0.0,harm()-0.45)
   if smoke<=0.0 { return [] }
   _wk["fume"]=low(8.0,float(_wk["fume"])+dt*(since>0.0 ? 26.0*smoke : low(26.0,9.0+14.0*smoke)))
   def e=ENGINE()
   while float(_wk["fume"])>=1.0 {
      _wk["fume"]=float(_wk["fume"])-1.0
      def f64 z=since>0.0 ? 2.6*_luck()-1.3 : float(e[2]),x=since>0.0 ? 1.1*_luck()-0.55 : 0.0
      def at=view.point_out(x,0.42,z)
      carfx.smoke(at,since>0.0 ? 0.9 : low(1.0,1.2*smoke))
      if fire>0.0 { for k in range(3) { carfx.flame(view.point_out(x+0.5*(_luck()-0.5),0.22+0.2*_luck(),z+0.5*(_luck()-0.5)),0.45+0.75*fire) } }
   }
   def boom=_wk["boom"]
   _wk["boom"]=[]
   boom
}
