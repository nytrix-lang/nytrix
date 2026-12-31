;; Secondary motion for hanging cloth and attached gear. Points are Verlet
;; particles in world space with a soft spring toward their rest place on a
;; moving anchor, so translation and turn leave a damped trail behind the body.
;; Cloth uses a pinned top row and structural/shear/bend links; gear is a short
;; rigid chain whose orientation lags through a damped angular spring.
;; Deterministic for a fixed frame sequence and safe to sample at render rates.
module core.os.render.viewer.play.player.rig.secondary(create,cloth,gear,advance,point,pose,count,size,lag,release,step_body)
use core
use core.math (sin,cos,sqrt,abs,exp,atan2,ceil)
use core.math.physics.bvh (low,high)

fn _qmul(list a,list b) list {
   def f64 x=float(a[0]),y=float(a[1]),z=float(a[2]),w=float(a[3])
   def f64 p=float(b[0]),q=float(b[1]),r=float(b[2]),s=float(b[3])
   [w*p+x*s+y*r-z*q,w*q-x*r+y*s+z*p,w*r+x*q-y*p+z*s,w*s-x*p-y*q-z*r]
}

fn _qnorm(list q) list {
   def f64 n=sqrt(float(q[0])*float(q[0])+float(q[1])*float(q[1])+float(q[2])*float(q[2])+float(q[3])*float(q[3]))
   n<0.000001 ? [0.0,0.0,0.0,1.0] : [float(q[0])/n,float(q[1])/n,float(q[2])/n,float(q[3])/n]
}

fn _qconj(list q) list { [-float(q[0]),-float(q[1]),-float(q[2]),float(q[3])] }

fn _qrotate(list q,list p) list {
   def f64 x=float(q[0]),y=float(q[1]),z=float(q[2]),w=float(q[3])
   def f64 px=float(p[0]),py=float(p[1]),pz=float(p[2])
   def f64 tx=2.0*(y*pz-z*py),ty=2.0*(z*px-x*pz),tz=2.0*(x*py-y*px)
   [px+w*tx+y*tz-z*ty,py+w*ty+z*tx-x*tz,pz+w*tz+x*ty-y*tx]
}

fn _rotvec(list q) list {
   def f64 s=float(q[3])<0.0 ? -1.0 : 1.0
   def f64 x=s*float(q[0]),y=s*float(q[1]),z=s*float(q[2])
   def f64 n=sqrt(x*x+y*y+z*z)
   def f64 k=n<0.0000001 ? 2.0 : 2.0*atan2(n,s*float(q[3]))/n
   [x*k,y*k,z*k]
}

fn _qaxis(list axis,f64 radians) list {
   def f64 l=sqrt(float(axis[0])*float(axis[0])+float(axis[1])*float(axis[1])+float(axis[2])*float(axis[2]))
   if l<0.0000001 { return [0.0,0.0,0.0,1.0] }
   def f64 h=0.5*radians,s=sin(h)
   [float(axis[0])/l*s,float(axis[1])/l*s,float(axis[2])/l*s,cos(h)]
}

fn _copy(list p) list { [float(p[0]),float(p[1]),float(p[2])] }

fn _unit(dict tune,str key,f64 fallback) f64 {
   tune.contains(key) ? float(tune[key]) : fallback
}

fn _vec(dict tune,str key,list fallback) list {
   def v=tune.get(key,fallback)
   v.len==3 ? [float(v[0]),float(v[1]),float(v[2])] : fallback
}

fn create(list points,list links,list pinned,dict tune={}) dict {
   "Build secondary state from local rest points, link pairs and pinned indices."
   if points.len<1 || points.len>4096 { return {} }
   mut list rest=[],pos=[],old=[],pins=[]
   for p in points {
      if !is_list(p) || p.len!=3 { return {} }
      rest=rest.append(_copy(p)) pos=pos.append(_copy(p)) old=old.append(_copy(p)) pins=pins.append(false)
   }
   for k in pinned {
      if is_int(k) && k>=0 && k<points.len { pins[k]=true }
   }
   mut list rows=[],lengths=[]
   for link in links {
      if !is_list(link) || link.len<2 || !is_int(link[0]) || !is_int(link[1]) { continue }
      def int a=int(link[0]),b=int(link[1])
      if a<0 || b<0 || a>=points.len || b>=points.len || a==b { continue }
      def pa=rest[a],pb=rest[b]
      def f64 dx=float(pa[0])-float(pb[0]),dy=float(pa[1])-float(pb[1]),dz=float(pa[2])-float(pb[2])
      rows=rows.append([a,b,link.len>2 ? float(link[2]) : 1.0])
      lengths=lengths.append(sqrt(dx*dx+dy*dy+dz*dz))
   }
   {"rest":rest,"pos":pos,"old":old,"pinned":pins,"links":rows,"lengths":lengths,"ready":false,
      "stiffness":_unit(tune,"stiffness",150.0),"damping":_unit(tune,"damping",4.0),
      "drag":_unit(tune,"drag",0.15),"gravity":_vec(tune,"gravity",[0.0,-9.81,0.0]),
      "wind":_vec(tune,"wind",[0.0,0.0,0.0]),"turn_stiff":_unit(tune,"turn_stiff",90.0),
      "turn_damp":_unit(tune,"turn_damp",16.0),"max_turn":_unit(tune,"max_turn",1.4),
      "turn":[0.0,0.0,0.0,1.0],"turn_v":[0.0,0.0,0.0],"clock":0.0,"steps":0,"substeps":4,
      "iterations":int(_unit(tune,"iterations",4.0)),"velocity":[0.0,0.0,0.0]}
}

;; A rectangular hanging cloth. Row 0 is pinned; local +X spans width and -Y
;; hangs height. Structural edges are stiff, shear and bend links resist folding.
fn cloth(int cols,int rows,f64 width,f64 height,dict tune={}) dict {
   if cols<2 || rows<2 || cols>128 || rows>128 || !(width>0.0 && height>0.0) { return {} }
   mut list points=[],links=[],pins=[]
   for r in range(rows) {
      for c in range(cols) {
         def f64 x=(float(c)/float(cols-1)-0.5)*width
         def f64 y= -(float(r)/float(rows-1))*height
         points=points.append([x,y,0.0])
         if r==0 { pins=pins.append(r*cols+c) }
      }
   }
   for r in range(rows) {
      for c in range(cols) {
         def int i=r*cols+c
         if c+1<cols { links=links.append([i,i+1,1.0]) }
         if r+1<rows { links=links.append([i,i+cols,1.0]) }
         if c+1<cols && r+1<rows {
            links=links.append([i,i+cols+1,0.55])
            links=links.append([i+1,i+cols,0.55])
         }
         if c+2<cols { links=links.append([i,i+2,0.22]) }
         if r+2<rows { links=links.append([i,i+2*cols,0.22]) }
      }
   }
   create(points,links,pins,tune)
}

;; Attached gear: a damped point cluster. The first point is the mount unless
;; `free_anchor` is set; links keep the item's rest shape while inertia trails it.
fn gear(list points,dict tune={}) dict {
   if points.len<1 || points.len>64 { return {} }
   mut list links=[],pins=[]
   for i in range(1,points.len) {
      links=links.append([i-1,i,1.0])
      for j in range(i) {
         if i-j>1 { links=links.append([j,i,0.75]) }
      }
   }
   if !bool(tune.get("free_anchor",false)) && points.len>1 { pins=[0] }
   mut dict opts=clone(tune)
   opts["stiffness"]=float(tune.get("stiffness",420.0))
   opts["damping"]=float(tune.get("damping",7.0))
   opts["drag"]=float(tune.get("drag",0.35))
   opts["turn_stiff"]=float(tune.get("turn_stiff",110.0))
   opts["turn_damp"]=float(tune.get("turn_damp",15.0))
   create(points,links,pins,opts)
}

fn _count(dict state) int {
   if state.len==0 { return 0 }
   def list pos=state["pos"]
   pos.len
}

fn count(dict state) int { _count(state) }

fn size(dict state) int { _count(state) }

fn point(dict state,int i) list {
   if state.len==0 || i<0 || i>=state["pos"].len { return [] }
   _copy(state["pos"][i])
}

fn pose(dict state) list {
   "Current world positions of every secondary point."
   if state.len==0 { return [] }
   mut list out=[]
   for p in state["pos"] { out=out.append(_copy(p)) }
   out
}

fn lag(dict state) list {
   "Current angular lag of the secondary frame as an axis-times-angle vector."
   state.len==0 ? [0.0,0.0,0.0] : _copy(state.get("lag",[0.0,0.0,0.0]))
}

fn release(dict state) { if state.len>0 { state["pos"]=[] state["old"]=[] state["links"]=[] state["ready"]=false } }

fn _step_turn(dict state,list quat,list velocity,f64 h) {
   def want=_qnorm(quat)
   def err=_rotvec(_qmul(_qconj(state["turn"]),want))
   def f64 mag=sqrt(float(err[0])*float(err[0])+float(err[1])*float(err[1])+float(err[2])*float(err[2]))
   if mag>state["max_turn"] {
      def f64 k=float(state["max_turn"])/mag
      err=[float(err[0])*k,float(err[1])*k,float(err[2])*k]
      want=_qmul(_qnorm(_qaxis(err,mag*float(state["max_turn"])/mag)),state["turn"])
   }
   def v=state["turn_v"]
   def f64 stiff=float(state["turn_stiff"]),damp=float(state["turn_damp"])
   for k in range(3) {
      def f64 a=stiff*float(err[k])-damp*float(v[k])
      v[k]=float(v[k])+a*h
   }
   def f64 vmag=sqrt(float(v[0])*float(v[0])+float(v[1])*float(v[1])+float(v[2])*float(v[2]))
   if vmag<0.0000001 { return }
   if vmag>18.0 {
      def f64 k=18.0/vmag
      v[0]=float(v[0])*k v[1]=float(v[1])*k v[2]=float(v[2])*k
      vmag=18.0
   }
   state["turn"]=_qnorm(_qmul(_qaxis(v,vmag*h),state["turn"]))
}

fn _advance(dict state,list anchor,list quat,list velocity,f64 dt,list wind=[]) f64 {
   "Step secondary state by `dt` attached at `anchor` with orientation `quat`. Returns the largest point lag from rest."
   if state.len==0 || state["pos"].len==0 || anchor.len!=3 || quat.len!=4 || !(dt>0.0) { return 0.0 }
   def f64 span=low(dt,0.12)
   def int n=int(ceil(span/0.016666666666666666))
   def int steps=n<1 ? 1 : (n>8 ? 8 : n)
   def f64 h=span/float(steps)
   def rest=state["rest"],pos=state["pos"],old=state["old"],pinned=state["pinned"]
   def f64 e=exp(-float(state["damping"])*h)
   def f64 k=float(state["stiffness"])
   def g=state["gravity"]
   def w=wind.len==3 ? [float(wind[0]),float(wind[1]),float(wind[2])] : state["wind"]
   def vel=velocity.len==3 ? [float(velocity[0]),float(velocity[1]),float(velocity[2])] : [0.0,0.0,0.0]
   def f64 drag=float(state["drag"])
   ;; Catch a teleport or a freshly attached state rather than whipping the cloth.
   mut bool reset=!bool(state["ready"])
   if !reset {
      def p0=pos[0]
      def dx=float(p0[0])-float(anchor[0]),dy=float(p0[1])-float(anchor[1]),dz=float(p0[2])-float(anchor[2])
      if dx*dx+dy*dy+dz*dz>9.0 || float(abs(float(quat[0])+float(quat[1])+float(quat[2])+float(quat[3])))<0.0001 { reset=true }
   }
   if reset {
      state["turn"]=_qnorm(quat) state["turn_v"]=[0.0,0.0,0.0]
      for i in range(pos.len) {
         def local=_qrotate(state["turn"],rest[i])
         def p=[float(anchor[0])+float(local[0]),float(anchor[1])+float(local[1]),float(anchor[2])+float(local[2])]
         pos[i]=_copy(p) old[i]=_copy(p)
      }
      state["ready"]=true
   }
   def int iterations=int(state["iterations"])
   mut int pass=0
   while pass<steps {
      _step_turn(state,quat,vel,h)
      def turn=state["turn"]
      ;; World rest target for each point on the smoothed body frame.
      def list target=[]
      for i in range(pos.len) {
         def local=_qrotate(turn,rest[i])
         target=target.append([float(anchor[0])+float(local[0]),float(anchor[1])+float(local[1]),float(anchor[2])+float(local[2])])
      }
      for i in range(pos.len) {
         def p=pos[i],q=old[i],t=target[i]
         if bool(pinned[i]) {
            old[i]=_copy(t) pos[i]=_copy(t)
            continue
         }
         def f64 px=float(p[0]),py=float(p[1]),pz=float(p[2])
         def f64 vx=(px-float(q[0])),vy=(py-float(q[1])),vz=(pz-float(q[2]))
         def f64 ax=float(g[0])+float(w[0])-k*(px-float(t[0]))-drag*(vx/h-float(vel[0]))
         def f64 ay=float(g[1])+float(w[1])-k*(py-float(t[1]))-drag*(vy/h-float(vel[1]))
         def f64 az=float(g[2])+float(w[2])-k*(pz-float(t[2]))-drag*(vz/h-float(vel[2]))
         old[i]=_copy(p)
         pos[i]=[px+vx*e+ax*h*h,py+vy*e+ay*h*h,pz+vz*e+az*h*h]
      }
      ;; Distance links, clipped so a long frame cannot explode the sheet.
      for it in range(iterations) {
         def links=state["links"],lengths=state["lengths"]
         for li in range(links.len) {
            def link=links[li]
            def int a=int(link[0]),b=int(link[1])
            def pa=pos[a],pb=pos[b]
            def f64 dx=float(pb[0])-float(pa[0]),dy=float(pb[1])-float(pa[1]),dz=float(pb[2])-float(pa[2])
            def f64 d=sqrt(dx*dx+dy*dy+dz*dz)
            if d<0.0000001 { continue }
            def f64 want=float(lengths[li]),stiff=float(link[2])
            def f64 diff=low(0.25,high(-0.25,(d-want)/d*stiff))
            def bool ia=bool(pinned[a]),ib=bool(pinned[b])
            if ia && ib { continue }
            if ia {
               pb[0]=float(pb[0])-dx*diff pb[1]=float(pb[1])-dy*diff pb[2]=float(pb[2])-dz*diff
            } elif ib {
               pa[0]=float(pa[0])+dx*diff pa[1]=float(pa[1])+dy*diff pa[2]=float(pa[2])+dz*diff
            } else {
               pa[0]=float(pa[0])+dx*diff*0.5 pa[1]=float(pa[1])+dy*diff*0.5 pa[2]=float(pa[2])+dz*diff*0.5
               pb[0]=float(pb[0])-dx*diff*0.5 pb[1]=float(pb[1])-dy*diff*0.5 pb[2]=float(pb[2])-dz*diff*0.5
            }
         }
      }
      pass+=1
   }
   state["velocity"]=vel
   state["substeps"]=steps
   state["clock"]=float(state.get("clock",0.0))+span
   state["steps"]=int(state.get("steps",0))+1
   ;; Current angular lag relative to the anchor frame, for drivers and tests.
   state["lag"]=_rotvec(_qmul(_qconj(_qnorm(quat)),state["turn"]))
   mut f64 far=0.0
   for i in range(pos.len) {
      def p=pos[i],local=_qrotate(state["turn"],rest[i])
      def tx=float(anchor[0])+float(local[0]),ty=float(anchor[1])+float(local[1]),tz=float(anchor[2])+float(local[2])
      def f64 dx=float(p[0])-tx,dy=float(p[1])-ty,dz=float(p[2])-tz
      def f64 d=sqrt(dx*dx+dy*dy+dz*dz)
      if d>far { far=d }
   }
   far
}

fn advance(dict state,list anchor,list quat,list velocity,f64 dt,list wind=[]) f64 {
   _advance(state,anchor,quat,velocity,dt,wind)
}

;; Step every attachment stored under body["secondary"] (a dict of named states)
;; with one anchor and orientation. Useful when cloth and gear share the chest.
fn step_body(dict body,list anchor,list quat,list velocity,f64 dt,list wind=[]) list {
   def any raw=body.get("secondary",0)
   if !is_dict(raw) { return [0.0,0.0] }
   def dict all=raw
   mut f64 cloth_far=0.0,gear_far=0.0
   for key in all.keys() {
      def state=all[key]
      if !is_dict(state) || state.len==0 { continue }
      def f64 lag_now=_advance(state,anchor,quat,velocity,dt,wind)
      if to_str(key).contains("cloth") { if lag_now>cloth_far { cloth_far=lag_now } }
      else { if lag_now>gear_far { gear_far=lag_now } }
   }
   [cloth_far,gear_far]
}
