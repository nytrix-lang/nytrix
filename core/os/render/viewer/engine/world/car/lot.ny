;; Keywords: car parking row fleet shoot blast wreck collision
;; Every car in the Lab. The parking row is still copies, each a handful of
;; meshes, until something strikes one: then it turns into a real car that
;; rocks, bends, burns and can be driven off, damage and all. One car is live
;; (the driver's); the rest stand where they were left. A wreck goes back to
;; its bay as new after a while, and so does a damaged car nobody is near.
module core.os.render.viewer.engine.world.car.lot(open,start,worn,choose,choosable,nearest,name,link,unlink,row,step,tend,ram,
   ray,strike,pierce,blast,booms,draw,lights,release,awake,wake,record,burnt)
use core
use core.math (sqrt,abs,sin)
use core.math.physics.vehicle as car
use core.math.physics.vehicle_spec as spec
use core.math.physics.bvh as tri
use core.math.physics.bvh (low,high,read_f,write_f)
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as matrix
use core.os.render.viewer.engine.world.car.carview as view
use core.os.render.viewer.engine.world.car.wreck as wreck

;; A row entry: still meshes, matrix, half sizes, name, settings, shell, wheels.
mut list _lt_bays=[]
mut list _lt_spots=[]
mut ptr _lt_tree=0
mut int _lt_mask= -1
mut bool _lt_moved=true
mut dict _lt_live={}
mut list _lt_others=[]
mut dict _lt_bound={}
mut int _lt_next=1
mut list _lt_booms=[]

;; Blasts still to reach a parked car: [distance^2, bay, centre, reach].
mut list _lt_due=[]
mut f64 _lt_clock=0.0
def f64 HOME_YAW=270.0
def list IDLE=[0.0,0.0,0.0,0.0,0.0,0.0,false]

fn open(list presets,list bays) {
   "Bake the parking row. presets: [settings, shell, wheels, name]."
   _lt_spots=bays
   for i in range(presets.len) {
      def p=presets[i]
      def ptr v=car.create(p[0])
      if !v { _lt_bays=_lt_bays.append([]) continue }
      _home(v,i)
      view.frame(v)
      def at=view.pose()
      _lt_bays=_lt_bays.append([view.bake(v,int(p[1]),int(p[2]),i),at,_size(v),p[3],p[0],int(p[1]),int(p[2])])
      car.destroy(v)
   }
}

fn _size(ptr v) list {
   def f64 r=read_f(v,spec.WHEEL_R)
   [read_f(v,spec.HEIGHT),read_f(v,spec.BASE_F)+r,read_f(v,spec.BASE_R)-r,high(read_f(v,spec.TRACK_F),read_f(v,spec.TRACK_R))+0.5*read_f(v,spec.WHEEL_W),r]
}

fn _home(ptr v,int i) {
   def bay=_lt_spots[i]
   car.place(v,float(bay[0]),read_f(v,spec.HEIGHT)+0.036,float(bay[1]),HOME_YAW)
}

fn name(int i) str { to_str(_lt_bays[i][3]) }

fn row() ptr { _lt_tree }

fn awake() int { "Cars that are real now, besides the live one." _lt_others.len }

fn record() dict { "The live car's damage record." _lt_live }

fn burnt() bool { "The live car is a wreck." _lt_live.len>0 && float(_lt_live["burnt"])>0.0 }

fn _on(dict one) {
   ;; Make a car the one carview and wreck speak of.
   if _lt_bound.len>0 && int(_lt_bound["id"])==int(one["id"]) { return }
   if _lt_bound.len>0 { _lt_bound["view"]=view.take() }
   view.give(one["view"])
   one["view"]=[]
   _lt_bound=one
   wreck.bind(one)
}

fn _record(ptr v,int preset,int shell) dict {
   def dict one=wreck.fresh(preset,shell)
   one["id"]=_lt_next one["v"]=v one["view"]=[] one["rest"]=false one["still"]=0.0 one["idle"]=0.0
   _lt_next+=1
   one
}

fn start(ptr v,int preset,int shell) {
   "The driver's first car, which carview already holds."
   _lt_live=_record(v,preset,shell)
   _lt_bound=_lt_live
   wreck.bind(_lt_live)
   _lt_moved=true
}

fn _find(int preset) dict {
   for one in _lt_others { if int(one["preset"])==preset { return one } }
   {}
}

fn _drop(dict one) {
   _on(one)
   view.release()
   _lt_bound={}
   _on(_lt_live)
   car.destroy(one["v"])
   one["v"]=0
   mut list keep=[]
   for other in _lt_others { if int(other["id"])!=int(one["id"]) { keep=keep.append(other) } }
   _lt_others=keep _lt_moved=true
}

fn worn(int preset,int shell) {
   "The live car may have been turned into another preset or been given other bodywork."
   if int(_lt_live["preset"])==preset && int(_lt_live["shell"])==shell { return }
   _lt_live["preset"]=preset _lt_live["shell"]=shell
   wreck.whole(_lt_live["v"])
   def twin=_find(preset)
   if twin.len>0 { _drop(twin) }
   _lt_moved=true
}

fn _filled(int i) bool {
   ;; Whether the still copy stands in bay i.
   if _lt_bays[i].len==0 || int(_lt_live["preset"])==i || _find(i).len>0 { return false }
   ;; Not while the live car is standing there.
   def ptr v=_lt_live["v"]
   def f64 dx=read_f(v,0)-float(_lt_spots[i][0]),dz=read_f(v,2)-float(_lt_spots[i][1])
   abs(dx)>5.6 || abs(dz)>3.0
}

fn wake(int i) dict {
   "The car of a bay as a real one."
   def there=_find(i)
   if there.len>0 { return there }
   def b=_lt_bays[i]
   if b.len==0 { return {} }
   def ptr v=car.create(b[4])
   if !v { return {} }
   _home(v,i)
   car.drive(v,0.0,0.0,0.0,1.0,0.0)
   def one=_record(v,i,int(b[5]))
   if _lt_bound.len>0 { _lt_bound["view"]=view.take() }
   view.style(int(b[6])) view.prepare(int(b[5])) view.frame(v)
   _lt_bound=one
   wreck.bind(one)
   _lt_others=_lt_others.append(one)
   _lt_moved=true
   _on(_lt_live)
   one
}

fn choose(int i) ptr {
   "Take the car of preset i as it stands. The last one stays where it is. Returns the new live car."
   def one=wake(i)
   if one.len==0 { return 0 }
   car.rider(_lt_live["v"],0.0,0.0)
   mut list keep=[_lt_live]
   for other in _lt_others { if int(other["id"])!=int(one["id"]) { keep=keep.append(other) } }
   _lt_live["rest"]=false _lt_live["still"]=0.0 _lt_live["idle"]=0.0
   _lt_others=keep _lt_live=one
   _on(one)
   _lt_moved=true
   one["v"]
}

;; ---- Collision ---------------------------------------------------------------------
fn _box(ptr v,f64 y0,f64 y1,f64 z0,f64 z1,f64 w) {
   ;; A closed box on the car, faces outward.
   mut list c=[]
   for p in [[-w,y0,z0],[w,y0,z0],[w,y1,z0],[-w,y1,z0],[-w,y0,z1],[w,y0,z1],[w,y1,z1],[-w,y1,z1]] {
      def f64 x=float(p[0]),y=float(p[1]),z=float(p[2])
      c=c.append([car.world_point(v,x,y,z,0),car.world_point(v,x,y,z,1),car.world_point(v,x,y,z,2)])
   }
   for f in [[0,3,2,1],[4,5,6,7],[0,4,7,3],[1,2,6,5],[3,7,6,2],[0,1,5,4]] {
      for t in [[0,1,2],[0,2,3]] {
         def a=c[int(f[int(t[0])])],b=c[int(f[int(t[1])])],d=c[int(f[int(t[2])])]
         _=tri.add(_lt_tree,float(a[0]),float(a[1]),float(a[2]),float(b[0]),float(b[1]),float(b[2]),float(d[0]),float(d[1]),float(d[2]),71003)
      }
   }
}

fn _stand(ptr v,list s) {
   def f64 h=float(s[0]),w=float(s[3]),r=float(s[4])
   if w<0.45 {
      _box(v,-h+0.07,0.42,float(s[2]),float(s[1]),0.19)
      _box(v,0.42,0.65,0.22,0.49,0.35)
      return
   }
   _box(v,0.35*r-h,0.45,float(s[2])-0.42,float(s[1])+0.42,w)
   _box(v,0.45,0.93,-1.20,0.72,0.60)
}

fn _fence() {
   ;; Whatever stands still is solid. Rebuilt only when that changes.
   mut int mask=0
   for i in range(_lt_bays.len) { if _filled(i) { mask=mask|(1<<i) } }
   if mask==_lt_mask && !_lt_moved { return }
   _lt_mask=mask _lt_moved=false
   if _lt_tree { tri.destroy(_lt_tree) }
   _lt_tree=tri.create(24*(_lt_bays.len+_lt_others.len)+8)
   def ptr v=car.create()
   for i in range(_lt_bays.len) {
      if (mask&(1<<i))==0 { continue }
      def s=_lt_bays[i][2],bay=_lt_spots[i]
      car.place(v,float(bay[0]),float(s[0])+0.036,float(bay[1]),HOME_YAW)
      _stand(v,s)
   }
   car.destroy(v)
   for one in _lt_others { if one["rest"] { _stand(one["v"],_size(one["v"])) } }
   _=tri.build(_lt_tree,false)
}

fn link(ptr road,ptr tree) {
   ;; Road, the standing cars, then the world.
   _fence()
   _=tri.attach(road,_lt_tree ? _lt_tree : tree)
   if _lt_tree { _=tri.attach(_lt_tree,tree) }
}

fn unlink(ptr road) {
   if _lt_tree { _=tri.attach(_lt_tree,0) }
   if road { _=tri.attach(road,0) }
}

fn _apart(ptr v,list s,f64 x,f64 z) f64 {
   ;; Level distance from the outline of a car.
   def f64 y=read_f(v,1),lx=car.local_point(v,x,y,z,0),lz=car.local_point(v,x,y,z,2)
   def f64 dx=high(0.0,abs(lx)-float(s[3])),dz=high(0.0,high(lz-float(s[1])-0.4,float(s[2])-0.4-lz))
   sqrt(dx*dx+dz*dz)
}

fn nearest(dict body) int {
   "The car besides the live one that the player could get into, or -1."
   def f64 x=float(body["x"]),y=float(body["y"]),z=float(body["z"])
   mut int best= -1
   mut f64 least=1.4
   for i in range(_lt_bays.len) {
      if y>2.0 || y< -1.0 || !_filled(i) { continue }
      def bay=_lt_spots[i],s=_lt_bays[i][2]
      def f64 dx=high(0.0,abs(x-float(bay[0]))-float(s[1])-0.4),dz=high(0.0,abs(z-float(bay[1]))-float(s[3])),d=sqrt(dx*dx+dz*dz)
      if d<least { least=d best=i }
   }
   for one in _lt_others {
      def ptr v=one["v"]
      if float(one["burnt"])>0.0 || float(one["fuse"])>0.0 || abs(read_f(v,1)-y)>2.0 || car.upright(v)<0.5 { continue }
      def f64 d=_apart(v,_size(v),x,z)
      if d<least { least=d best=int(one["preset"]) }
   }
   best
}

fn choosable(int i) bool { "The car stands in its bay untouched." _filled(i) }

;; ---- Time -----------------------------------------------------------------------------
fn _renew(dict one,f64 px,f64 py,f64 pz,f64 dt) bool {
   ;; Whether it is time for a wreck, or a car left behind, to be new again.
   def ptr v=one["v"]
   def f64 dx=read_f(v,0)-px,dy=read_f(v,1)-py,dz=read_f(v,2)-pz,far=sqrt(dx*dx+dy*dy+dz*dz)
   if float(one["burnt"])>0.0 { return float(one["burnt"])>(far>9.0 ? 42.0 : 75.0) }
   one["idle"]=far>45.0 ? float(one["idle"])+dt : 0.0
   float(one["idle"])>20.0 || read_f(v,1)< -30.0
}

fn step(ptr q,ptr road,dict body,f64 dt,bool driving=false) {
   "Advance every real car but the live one. Call it with the trees linked."
   _lt_clock+=dt
   _answer()
   if _lt_others.len==0 { return }
   def f64 px=float(body["x"]),py=float(body["y"]),pz=float(body["z"])
   mut list old=[]
   for one in _lt_others {
      def ptr v=one["v"]
      _on(one)
      if !one["rest"] {
         car.drive(v,0.0,0.0,0.0,1.0,0.0)
         car.clear_supports(v,0) car.environment(v)
         _=car.advance(v,q,road,dt)
         view.frame(v)
         _=wreck.crash(v,int(_lt_clock*60.0))
         def f64 spin=abs(read_f(v,car.SPIN))+abs(read_f(v,car.SPIN+1))+abs(read_f(v,car.SPIN+2))
         one["still"]=car.speed(v)<0.07 && spin<0.09 ? float(one["still"])+dt : 0.0
         if float(one["still"])>0.6 {
            one["rest"]=true _lt_moved=true
            for k in range(3) { write_f(v,car.VEL+k,0.0) write_f(v,car.SPIN+k,0.0) }
         }
      }
      _=wreck.contact(driving ? {} : body,dt)
      if !one["rest"] || !wreck.quiet() || float(one["harm"])>0.45 {
         def boom=wreck.step(v,q,road,dt)
         if boom.len==3 { _lt_booms=_lt_booms.append(boom) one["rest"]=false one["still"]=0.0 _lt_moved=true }
      } else { view.glass_step(low(0.05,dt)) }
      if _renew(one,px,py,pz,dt) { old=old.append(one) }
   }
   ;; Sleeping cars are already in the triangle fence. Only awake pairs
   ;; need a second, two-body solve. Consume their damage before rebinding.
   for i in range(_lt_others.len) {
      def one=_lt_others[i]
      if one["rest"] { continue }
      def ptr v=one["v"]
      _=car.collide(v,_lt_live["v"],dt)
      for j in range(i+1,_lt_others.len) {
         def other=_lt_others[j]
         if !other["rest"] { _=car.collide(v,other["v"],dt) }
      }
      if car.hit_count(v)>0 {
         _on(one) view.frame(v)
         _=wreck.crash(v,int(_lt_clock*60.0))
         one["still"]=0.0
      }
   }
   _on(_lt_live)
   for one in old { _drop(one) }
}

fn tend(ptr q,ptr road,dict body,bool driving,f64 dt) bool {
   "The live car's fire, glass and loose parts. True when it blew up this step."
   def ptr v=_lt_live["v"]
   _=wreck.contact(driving ? {} : body,dt)
   def boom=wreck.step(v,q,road,dt)
   if boom.len==3 { _lt_booms=_lt_booms.append(boom) }
   if !driving && float(_lt_live["burnt"])>0.0 && _renew(_lt_live,float(body["x"]),float(body["y"]),float(body["z"]),dt) {
      wreck.whole(v) _home(v,int(_lt_live["preset"])) view.frame(v)
      _lt_moved=true
   }
   boom.len==3
}

fn ram(ptr v) {
   "Pass the live car's blows on to whatever car it drove into."
   for i in range(car.hit_count(v)) {
      def int a=car.hit(i)
      def f64 j=read_f(v,a+6)/read_f(v,spec.MASS)
      if j<2.0 { continue }
      def f64 x=car.world_point(v,read_f(v,a),read_f(v,a+1),read_f(v,a+2),0),y=car.world_point(v,read_f(v,a),read_f(v,a+1),read_f(v,a+2),1),z=car.world_point(v,read_f(v,a),read_f(v,a+1),read_f(v,a+2),2)
      mut dict other={}
      for one in _lt_others { if one["rest"] && abs(read_f(one["v"],1)-y)<1.8 && _apart(one["v"],_size(one["v"]),x,z)<0.12 { other=one } }
      if other.len==0 && y<2.2 {
         for b in range(_lt_bays.len) {
            if !_filled(b) { continue }
            def s=_lt_bays[b][2],bay=_lt_spots[b]
            if abs(x-float(bay[0]))<float(s[1])+0.6 && abs(z-float(bay[1]))<float(s[3])+0.15 { other=wake(b) break }
         }
      }
      if other.len==0 { continue }
      def ptr o=other["v"]
      mut list n=[]
      for k in range(3) { n=n.append(read_f(v,a+3)*car.axis_x(v,k)+read_f(v,a+4)*car.axis_y(v,k)+read_f(v,a+5)*car.axis_z(v,k)) }
      def f64 force=0.8*j*read_f(v,spec.MASS)
      _on(other)
      car.push(o,x,y,z,-force*float(n[0]),high(0.0,-force*float(n[1])),-force*float(n[2]))
      wreck.blow(o,car.local_point(o,x,y,z,0),car.local_point(o,x,y,z,1),car.local_point(o,x,y,z,2),
         -(float(n[0])*car.axis_x(o,0)+float(n[1])*car.axis_x(o,1)+float(n[2])*car.axis_x(o,2)),
         -(float(n[0])*car.axis_y(o,0)+float(n[1])*car.axis_y(o,1)+float(n[2])*car.axis_y(o,2)),
         -(float(n[0])*car.axis_z(o,0)+float(n[1])*car.axis_z(o,1)+float(n[2])*car.axis_z(o,2)),j*0.8,i*31+int(_lt_clock*60.0))
      other["rest"]=false other["still"]=0.0 _lt_moved=true
      _on(_lt_live)
      return
   }
}

;; ---- Rounds and blasts --------------------------------------------------------------------
fn _all() list { [_lt_live].extend(_lt_others) }

fn _along(ptr v,list p,bool place) list {
   ;; A world point or direction on the car.
   def f64 x=float(p[0]),y=float(p[1]),z=float(p[2])
   if place { return [car.local_point(v,x,y,z,0),car.local_point(v,x,y,z,1),car.local_point(v,x,y,z,2)] }
   [car.axis_x(v,0)*x+car.axis_x(v,1)*y+car.axis_x(v,2)*z,car.axis_y(v,0)*x+car.axis_y(v,1)*y+car.axis_y(v,2)*z,car.axis_z(v,0)*x+car.axis_z(v,1)*y+car.axis_z(v,2)*z]
}

fn _close(f64 x,f64 y,f64 z,list start,list dir,f64 limit) bool {
   ;; The line passes within reach of a car standing at a point.
   def f64 dx=x-float(start[0]),dy=y-float(start[1]),dz=z-float(start[2])
   def f64 t=low(limit,high(0.0,dx*float(dir[0])+dy*float(dir[1])+dz*float(dir[2])))
   def f64 a=dx-t*float(dir[0]),b=dy-t*float(dir[1]),c=dz-t*float(dir[2])
   a*a+b*b+c*c<9.0
}

fn _rouse(list start,list dir,f64 limit) {
   ;; Turn the row's copies into real cars where the line crosses their box.
   for i in range(_lt_bays.len) {
      if _lt_bays[i].len==0 || !_close(float(_lt_spots[i][0]),0.7,float(_lt_spots[i][1]),start,dir,limit) || !_filled(i) { continue }
      def s=_lt_bays[i][2],bay=_lt_spots[i]
      def lo=[float(bay[0])-float(s[1])-0.5,0.0,float(bay[1])-float(s[3])-0.1],hi=[float(bay[0])-float(s[2])+0.5,float(s[0])+0.95,float(bay[1])+float(s[3])+0.1]
      mut f64 t0=0.0,t1=limit
      for k in range(3) {
         def f64 a=float(lo[k])-float(start[k]),b=float(hi[k])-float(start[k]),go=float(dir[k])
         if abs(go)<1e-9 { if a>0.0 || b<0.0 { t1= -1.0 } continue }
         t0=high(t0,low(a/go,b/go)) t1=low(t1,high(a/go,b/go))
      }
      if t0<=t1 { _=wake(i) }
   }
}

fn ray(list start,list dir,f64 limit) dict {
   "The nearest car a line meets, glass aside: {car, t, hit, at, dir, n}, or {}."
   if _lt_live.len==0 { return {} }
   _rouse(start,dir,limit)
   mut dict best={}
   mut f64 near=limit
   for one in _all() {
      def ptr v=one["v"]
      if !_close(read_f(v,0),read_f(v,1),read_f(v,2),start,dir,near) { continue }
      _on(one)
      def o=_along(v,start,true),d=_along(v,dir,false)
      for hit in [view.ray(v,o,d,near),view.local_ray(o,d,near,false)] {
         if hit.len!=3 || float(hit[0])>=near { continue }
         near=float(hit[0])
         def at=[float(o[0])+near*float(d[0]),float(o[1])+near*float(d[1]),float(o[2])+near*float(d[2])]
         mut list n=[-float(dir[0]),-float(dir[1]),-float(dir[2])]
         if is_str(hit[1]) { n=[] for k in range(3) { n=n.append(float(hit[2][0])*car.axis_x(v,k)+float(hit[2][1])*car.axis_y(v,k)+float(hit[2][2])*car.axis_z(v,k)) } }
         best={"car":one,"t":near,"hit":hit,"at":at,"dir":d,"n":n}
      }
   }
   _on(_lt_live)
   best
}

fn strike(dict h,f64 power) bool {
   "Let a round found by ray do its work. True when that set the car alight."
   def dict one=h["car"]
   _on(one)
   def bool before=float(one["fuse"])>0.0 || float(one["burnt"])>0.0
   wreck.bullet(one["v"],h["hit"],h["at"],h["dir"],power)
   one["rest"]=false one["still"]=0.0 _lt_moved=true
   def bool lit=!before && float(one["fuse"])>0.0
   _on(_lt_live)
   lit
}

fn pierce(list start,list dir,f64 reach,f64 power) {
   "Glass does not stop a round. Star or break every pane of a car it crosses."
   if _lt_live.len==0 { return }
   for one in _all() {
      def ptr v=one["v"]
      if !_close(read_f(v,0),read_f(v,1),read_f(v,2),start,dir,reach) { continue }
      _on(one)
      def o=_along(v,start,true),d=_along(v,dir,false)
      mut f64 t=0.0
      for k in range(6) {
         def from=[float(o[0])+t*float(d[0]),float(o[1])+t*float(d[1]),float(o[2])+t*float(d[2])]
         def hit=view.local_ray(from,d,reach-t,true)
         if hit.len!=3 || !wreck.glass(v,to_str(hit[1]),float(from[0])+float(hit[0])*float(d[0]),float(from[1])+float(hit[0])*float(d[1]),float(from[2])+float(hit[0])*float(d[2]),hit[2],power) { break }
         t+=float(hit[0])+0.012
      }
   }
   _on(_lt_live)
}

fn blast(list centre,f64 reach) {
   if _lt_live.len==0 { return }
   for i in range(_lt_bays.len) {
      if _lt_bays[i].len==0 || !_filled(i) { continue }
      def s=_lt_bays[i][2],bay=_lt_spots[i]
      def f64 dx=high(0.0,abs(float(centre[0])-float(bay[0]))-float(s[1])),dy=high(0.0,float(centre[1])-1.6),dz=high(0.0,abs(float(centre[2])-float(bay[1]))-float(s[3]))
      if dx*dx+dy*dy+dz*dz>=reach*reach || _find(i).len>0 { continue }
      ;; Building a car takes a while: they answer one a frame, nearest
      ;; first, like the pressure reaching them in turn.
      _lt_due=_lt_due.append([dx*dx+dy*dy+dz*dz,i,centre,reach])
   }
   for one in _all() {
      def ptr v=one["v"]
      def f64 dx=read_f(v,0)-float(centre[0]),dy=read_f(v,1)-float(centre[1]),dz=read_f(v,2)-float(centre[2]),r=reach+2.6
      if dx*dx+dy*dy+dz*dz>r*r { continue }
      _hit(one,centre,reach)
   }
   _on(_lt_live)
}

fn _hit(dict one,list centre,f64 reach) {
   _on(one)
   wreck.shock(one["v"],centre,reach)
   one["rest"]=false one["still"]=0.0 _lt_moved=true
}

fn _answer() {
   if _lt_due.len==0 { return }
   mut int first=0
   for k in range(1,_lt_due.len) { if float(_lt_due[k][0])<float(_lt_due[first][0]) { first=k } }
   def r=_lt_due[first]
   def int bay=int(r[1])
   mut list left=[]
   for k in range(_lt_due.len) { if k!=first { left=left.append(_lt_due[k]) } }
   _lt_due=left
   def one=wake(bay)
   if one.len>0 { _hit(one,r[2],float(r[3])) _on(_lt_live) }
}

fn booms() list {
   "Where cars blew up since the last call."
   def out=_lt_booms
   if out.len>0 { _lt_booms=[] }
   out
}

;; ---- Drawing -------------------------------------------------------------------------------
fn lights() list {
   "Flickering light of the cars that burn, nearest first come."
   mut list out=[]
   if _lt_live.len==0 { return out }
   for one in _all() {
      def f64 since=float(one["burnt"])
      def f64 fire=float(one["fuse"])>0.0 ? 0.7 : (since>0.0 ? high(0.0,1.0-since/26.0) : 0.0)
      if fire<=0.02 || out.len>=3 { continue }
      def ptr v=one["v"]
      def f64 beat=0.80+0.12*sin(_lt_clock*23.0+float(int(one["id"])))+0.08*sin(_lt_clock*51.0)
      out=out.append({"name":"Car fire","type":"point","color":[1.0,0.50,0.17],"intensity":46.0*fire*beat,"range":13.0,"position":[read_f(v,0),read_f(v,1)+1.1,read_f(v,2)],"direction":[0.0,-1.0,0.0]})
   }
   out
}

fn draw(list world,list eye,bool shadow) {
   "The row and every real car but the live one."
   for i in range(_lt_bays.len) {
      if _lt_bays[i].len==0 || (_lt_mask>=0 && (_lt_mask&(1<<i))==0) { continue }
      def bay=_lt_spots[i]
      def f64 far=abs(float(eye[0])-float(bay[0]))+abs(float(eye[2])-float(bay[1]))
      ;; The view test works in the space of the current matrix, and the last
      ;; car left its own behind.
      gfx.set_model_matrix(world)
      if (!shadow || far<70.0) && gfx.world_box_visible(float(bay[0]),1.0,float(bay[1]),3.2,2.0,3.2,true) { view.draw_baked(_lt_bays[i][0],matrix.mat4_mul(world,_lt_bays[i][1]),shadow) }
   }
   for one in _lt_others {
      def ptr v=one["v"]
      def f64 far=abs(float(eye[0])-read_f(v,0))+abs(float(eye[2])-read_f(v,2))
      if far>(shadow ? 45.0 : 260.0) { continue }
      gfx.set_model_matrix(world)
      if !gfx.world_box_visible(read_f(v,0),read_f(v,1)+0.4,read_f(v,2),12.0,5.0,12.0,true) { continue }
      _on(one)
      view.draw(v,world,IDLE,shadow)
      if !shadow { view.draw_glass(world,eye) }
   }
   if _lt_others.len>0 { _on(_lt_live) gfx.set_model_matrix(world) }
}

fn release() {
   "Everything but the live car itself, which carview and rally still own."
   if _lt_live.len>0 { for one in _lt_others { _drop(one) } }
   for b in _lt_bays { if b.len>0 { view.release_baked(b[0]) } }
   if _lt_tree { tri.destroy(_lt_tree) }
   _lt_tree=0 _lt_bays=[] _lt_spots=[] _lt_mask= -1 _lt_moved=true _lt_live={} _lt_others=[] _lt_bound={} _lt_booms=[] _lt_due=[] _lt_clock=0.0
}
