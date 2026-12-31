;; Weapon service: how hands change a magazine.
;; Nothing here is a clip. The magazine, its well and the bolt are read from
;; the mesh, one hand path is laid through them, and the magazine moves
;; rigidly with the hand that holds it. A new weapon needs no animation.
module core.os.render.viewer.engine.world.weapons.service(anatomy,begin,advance,cancel,place,seated,parts,smooth,magazine_pose)
use core
use core.math (sqrt,abs,exp)
use core.tbuf (f64buf_load,i32buf_load)
use core.math.physics.bvh (low,high)
use core.math.parse.3d.gltf.geometry as geometry
use core.str (str_contains,lower)
use core.os.render.viewer.graphics.geometry.vector as g
use core.os.render.viewer.graphics.geometry.quaternion (qrotate,qslerp)
use core.os.render.viewer.engine.world.weapons.loose (quat)

;; Beats of a change in seconds, before the weapon's own pace.
def f64 RELEASE=0.10
def f64 POUCH=0.42
def f64 TAKEN=0.52
def f64 UNDER=0.84
def f64 SEATED=0.98

fn smooth(f64 t) f64 { def f64 x=low(1.0,high(0.0,t)) return x*x*(3.0-2.0*x) }

fn _named(list nodes,list words) int {
   for word in words { for i in range(nodes.len) {
         if str_contains(lower(to_str(nodes[i].get("name",""))),to_str(word)) && !nodes[i].contains("mesh") { return i }
      } }
   -1
}

fn _below(list nodes,int node) list {
   mut list out=[node]
   mut int i=0
   while i<out.len {
      for child in nodes[int(out[i])].get("children",[]) { out=out.append(int(child)) }
      i+=1
   }
   out
}

;; Centre of the faces that follow `ids`, in receiver axes.
fn _middle(dict data,dict s,list ids) list {
   def pick=geometry.part(data,s,ids)
   def ptr ix=pick[0]
   def ptr p=s["points"]
   def int n=int(pick[1])
   mut f64 x=0.0,y=0.0,z=0.0
   for i in range(n*3) { def int v=i32buf_load(ix,i)*3 x+=f64buf_load(p,v) y+=f64buf_load(p,v+1) z+=f64buf_load(p,v+2) }
   free(ix)
   if n==0 { return [] }
   def f64 k=1.0/float(n*3)
   [x*k,y*k,-z*k]
}

;; The foremost two millimetres give the crown even when the mesh has
;; multiple material patches. Use its envelope, not a vertex-density mean.
fn _crown(dict s) list {
   def ptr p=s["points"]
   def int n=int(s["count"])
   mut f64 z=1.0e9
   for i in range(n) { z=low(z,f64buf_load(p,i*3+2)) }
   mut f64 x0=1.0e9,x1= -1.0e9,y0=1.0e9,y1= -1.0e9
   for i in range(n) {
      if f64buf_load(p,i*3+2)>z+0.002 { continue }
      def f64 x=f64buf_load(p,i*3),y=f64buf_load(p,i*3+1)
      x0=low(x0,x) x1=high(x1,x) y0=low(y0,y) y1=high(y1,y)
   }
   [(x0+x1)*0.5,(y0+y1)*0.5,0.0-z]
}

;; Soup points are already in tool axes: right, up, back. The answer uses
;; receiver axes: right, up, ahead.
fn anatomy(dict data,dict s) dict {
   def nodes=data["gltf"]["nodes"]
   def int mag=_named(nodes,["magazine","mag","clip"])
   if mag<0 { return {} }
   def ids=_below(nodes,mag)
   def pick=geometry.part(data,s,ids)
   def ptr ix=pick[0]
   def int n=int(pick[1])
   def ptr p=s["points"]
   if n<4 { free(ix) return {} }
   def c=_middle(data,s,ids)
   ;; The long axis of the box, by power iteration on its spread.
   mut f64 yy=0.0,yz=0.0,zz=0.0
   for i in range(n*3) {
      def int v=i32buf_load(ix,i)*3
      def f64 dy=f64buf_load(p,v+1)-float(c[1]),dz= -f64buf_load(p,v+2)-float(c[2])
      yy+=dy*dy yz+=dy*dz zz+=dz*dz
   }
   mut f64 ay=1.0,az=0.0
   for i in range(24) {
      def f64 by=yy*ay+yz*az,bz=yz*ay+zz*az,k=1.0/sqrt(by*by+bz*bz+1.0e-30)
      ay=by*k az=bz*k
   }
   if ay<0.0 { ay= -ay az= -az }
   ;; Extents along right, the long axis and across it.
   mut list box=[1.0e9,1.0e9,1.0e9,-1.0e9,-1.0e9,-1.0e9]
   for i in range(n*3) {
      def int v=i32buf_load(ix,i)*3
      def f64 dx=f64buf_load(p,v)-float(c[0]),dy=f64buf_load(p,v+1)-float(c[1]),dz= -f64buf_load(p,v+2)-float(c[2])
      def list q=[dx,dy*ay+dz*az,dz*ay-dy*az]
      for k in range(3) { if float(q[k])<float(box[k]) { box[k]=q[k] } if float(q[k])>float(box[k+3]) { box[k+3]=q[k] } }
   }
   free(ix)
   def list axis=[0.0,ay,az],across=[0.0,-az,ay]
   def f64 my=0.5*(float(box[1])+float(box[4])),mx=0.5*(float(box[0])+float(box[3])),mz=0.5*(float(box[2])+float(box[5]))
   def list centre=g.vadd(g.vadd(c,[mx,0.0,0.0]),g.vadd(g.vscale(axis,my),g.vscale(across,mz)))
   def int bolt=_named(nodes,["slide","bolt"]),latch=_named(nodes,["release","charg","cocking","operating handle"])
   def middle=latch<0 ? [] : _middle(data,s,_below(nodes,latch))
   def crown=_crown(s)
   def riders=bolt<0 ? [] : _below(nodes,bolt)
   ;; Stroke follows the usable run behind the handle along the barrel.
   def f64 run=middle.len==3 ? float(middle[2])+0.025 : 0.09
   def f64 travel=low(0.095,high(0.045,low(0.32*float(crown[2]),run)))
   {"crown":crown,"travel":travel,"linked":riders.contains(latch),"mag":ids,"centre":centre,"axis":axis,"across":across,
      "half":[0.5*(float(box[3])-float(box[0])),0.5*(float(box[4])-float(box[1])),0.5*(float(box[5])-float(box[2]))],
      "bolt":bolt,"bolt_ids":riders,"latch":latch,"latch_at":middle,
      "pull":latch>=0 && middle.len==3 && !str_contains(lower(to_str(nodes[latch].get("name",""))),"release")}
}

;; Rotation (three rows) and position of a hand from its nine numbers.
fn _frame(list h) list {
   def a=g.vunit([h[3],h[4],h[5]]),w=[float(h[6]),float(h[7]),float(h[8])]
   def b=g.vunit(g.vsub(w,g.vscale(a,g.vdot(a,w)))),c=g.vcross(a,b)
   [a,b,c,[float(h[0]),float(h[1]),float(h[2])]]
}

;; Rigid motion that carries hand pose `a` to `b`: columns and offset.
fn _carry(list a,list b) list {
   def p=_frame(a),q=_frame(b)
   mut list cols=[]
   for k in range(3) {
      cols=cols.append(g.vadd(g.vscale(q[0],p[0][k]),g.vadd(g.vscale(q[1],p[1][k]),g.vscale(q[2],p[2][k]))))
   }
   def moved=place([cols[0],cols[1],cols[2],[0.0,0.0,0.0]],p[3])
   [cols[0],cols[1],cols[2],g.vsub(q[3],moved)]
}

fn place(list m,list p) list {
   g.vadd(m[3],g.vadd(g.vscale(m[0],float(p[0])),g.vadd(g.vscale(m[1],float(p[1])),g.vscale(m[2],float(p[2])))))
}

fn seated() list { [[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],[0.0,0.0,0.0]] }

;; At the belt the arm can reach its limit. Follow the actual posed
;; palm until the well takes over as the guide for the last straight push.
fn magazine_pose(dict job,dict hold,list palm) list {
   if job.len==0 { return seated() }
   def grab=hold.get("mag",[])
   def f64 t=float(job.get("t",0.0))
   if palm.len!=9 || grab.len!=9 || t<TAKEN-0.05 || t>=UNDER || !job.get("shown",false) { return job["mag"] }
   def carried=_carry(grab,palm)
   if t<=UNDER-0.115 { return carried }
   def guide=job["mag"]
   def f64 k=smooth((t-UNDER+0.115)/0.115)
   def q=qslerp(quat(carried[0],carried[1],carried[2]),quat(guide[0],guide[1],guide[2]),k)
   def move=g.vmad(carried[3],g.vsub(guide[3],carried[3]),k)
   [qrotate(q,[1.0,0.0,0.0]),qrotate(q,[0.0,1.0,0.0]),qrotate(q,[0.0,0.0,1.0]),move]
}

fn _shift(list h,list by) list {
   mut list out=[]
   for i in range(9) { out=out.append(i<3 ? float(h[i])+float(by[i]) : float(h[i])) }
   out
}

;; The hand turned a quarter about the receiver's ahead axis (palm right
;; to palm down) around `pivot`, with the pivot carried to `to`.
fn _over(list h,list pivot,list to) list {
   def f64 x=float(h[0])-float(pivot[0]),y=float(h[1])-float(pivot[1])
   mut list out=[float(to[0])+y,float(to[1])-x,float(to[2])+float(h[2])-float(pivot[2])]
   for k in [3,6] { out=out.append(float(h[k+1])).append(-float(h[k])).append(float(h[k+2])) }
   out
}

fn _moved(list h,list to) list {
   mut list out=[]
   for i in range(9) { out=out.append(i<3 ? float(to[i]) : float(h[i])) }
   out
}

;; Turn the hand about the receiver's right axis.
fn _dip(list h,f64 s,f64 c) list {
   mut list out=[float(h[0]),float(h[1]),float(h[2])]
   def f64 scale=1.0/sqrt(s*s+c*c)
   for k in [3,6] {
      def f64 y=float(h[k+1]),z=float(h[k+2])
      out=out.append(float(h[k])).append((c*y-s*z)*scale).append((s*y+c*z)*scale)
   }
   out
}

;; Hermite path through [time, pose, kind]. Kind 0 rests, 1 passes through,
;; 2 strikes: it arrives fast and stops dead.
fn _path(list keys,f64 t) list {
   mut int i=0
   while i<keys.len-2 && t>=float(keys[i+1][0]) { i+=1 }
   def a=keys[i],b=keys[i+1]
   def f64 t0=float(a[0]),t1=float(b[0]),h=high(0.001,t1-t0),x=low(1.0,high(0.0,(t-t0)/h))
   def pa=a[1],pb=b[1]
   def f64 x2=x*x,x3=x2*x
   mut list out=[]
   for k in range(3) {
      def f64 u=float(pa[k]),v=float(pb[k])
      mut f64 leave=0.0,arrive=0.0
      if int(a[2])==1 && i>0 { leave=h*(v-float(keys[i-1][1][k]))/(t1-float(keys[i-1][0])) }
      if int(b[2])==1 && i+2<keys.len { arrive=h*(float(keys[i+2][1][k])-u)/(float(keys[i+2][0])-t0) }
      if int(b[2])==2 { arrive=2.2*(v-u) }
      out=out.append((2.0*x3-3.0*x2+1.0)*u+(x3-2.0*x2+x)*leave+(3.0*x2-2.0*x3)*v+(x3-x2)*arrive)
   }
   ;; Keep the hand rigid. Interpolating two nearly opposite palm and
   ;; knuckle vectors independently can flip the wrist between keyframes.
   def rotation=_carry(pa,pb)
   def turn=qslerp([0.0,0.0,0.0,1.0],quat(rotation[0],rotation[1],rotation[2]),smooth(x))
   out.extend(qrotate(turn,[pa[3],pa[4],pa[5]])).extend(qrotate(turn,[pa[6],pa[7],pa[8]]))
}

;; Use the travel of the magazine and the distance between the normal
;; support grip and the well. Preserve a usable cadence on partial assets.
fn _pace(dict a,dict hold) f64 {
   if !a.contains("half") { return 1.30 }
   def hands=hold.get("contacts",[]),grab=hold.get("mag",[])
   def f64 reach=hands.len>=3 && grab.len==9 ? abs(float(hands[2])-float(grab[2])) : 0.14
   return low(1.46,high(1.18,0.96+float(a["half"][1])*2.4+2.25*reach))
}

fn begin(dict weapon,int tool) dict {
   def a=weapon.get("anatomy",{})
   def bool dry=int(weapon["rounds"])==0
   def bool work=dry && int(a.get("latch",-1))>=0 && a.get("latch_at",[]).len==3
   def f64 latch=work ? (a.get("pull",false) ? 1.42 : 1.26) : SEATED+0.09
   def f64 done=work ? latch+0.36 : SEATED+0.42
   ;; An interrupted change left the well empty. Start at the pouch.
   def bool bare=weapon.get("bare",false)
   {"t":bare ? 0.16 : 0.0,"from":bare ? 0.16 : 0.0,"pace":_pace(a,weapon.get("hold",{})),"dry":dry,"work":work,"latch":latch,"done":done,"dropped":bare,"in":false,"closed":!dry,"mag":seated(),"shown":!bare,"cues":[]}
}

fn cancel(dict weapon,dict s) { if s.get("dropped",false) && !s.get("in",false) { weapon["bare"]=true weapon["rounds"]=0 } }

;; One frame of the change. `rest` is the support hold and `pouch` where the
;; spare magazine hangs, both in receiver axes. Returns the support hand.
fn advance(dict s,dict weapon,list rest,list pouch,f64 dt) dict {
   def a=weapon.get("anatomy",{}),hold=weapon.get("hold",{})
   def grab=hold.get("mag",[])
   def f64 start=float(s["from"]),before=float(s["t"])
   def f64 t=low(float(s["done"]),before+high(dt,0.0)/float(s["pace"]))
   s["t"]=t s["cues"]=[]
   def bool full=a.len>0 && grab.len==9
   def axis=a.get("axis",[0.0,1.0,0.0])
   def f64 length=a.contains("half") ? 2.0*float(a["half"][1]) : 0.12
   mut list hand=rest
   mut f64 grip=1.0-smooth((t-start)/0.10),reach=0.0
   mut str use_="rest"
   if t>=RELEASE && !s["dropped"] {
      ;; The catch lets go and the old magazine slides out under its weight.
      ;; Solve the exit time once, even if a long frame spans the catch,
      ;; the fall and the hand reaching the replacement at the pouch.
      def f64 exit=(sqrt(0.55*0.55+19.6*(length+0.006))-0.55)/9.8
      def f64 gone=low(exit,(t-RELEASE)*float(s["pace"]))
      def f64 slide=0.55*gone+4.9*gone*gone
      s["mag"]=[[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],g.vscale(axis,-slide)]
      if before<RELEASE { s["cues"]=s["cues"].append("out") }
      if gone>=exit || t>=TAKEN-0.06 {
         s["dropped"]=true s["shown"]=false s["cues"]=s["cues"].append("spill")
         s["speed"]=0.55+9.8*gone s["release_pose"]=s["mag"]
      }
   }
   if full {
      def f64 clearance=low(0.062,high(0.022,float(a["half"][2])))
      def well=g.vscale(axis,-(length+clearance))
      ;; Come in from slightly behind and outside the well.
      def under=_shift(grab,g.vadd(well,[-0.012,0.0,-0.018]))
      def belt=_dip(_moved(grab,pouch),-0.90,0.43)
      ;; Peel the support hand off the fore-end before sweeping back.
      ;; The thumb clears the well on the way up. Arrive on the magazine
      ;; axis first, then drive it straight in and hold through the catch.
      def clear=_shift(rest,[-0.035-clearance,-0.044-clearance,-0.018])
      def guide=_dip(_shift(grab,g.vadd(well,[-0.066,-0.083,-0.054])),-0.280,0.960)
      mut list keys=[[start,rest,0],[start+0.09,clear,1],[POUCH,belt,0],[TAKEN,belt,0],
         [UNDER-0.115,guide,1],[UNDER-0.05,under,1],[UNDER,_shift(grab,well),0],
         [SEATED,grab,2],[SEATED+0.065,grab,0]]
      if s["work"] {
         ;; Slap the release, or draw the handle and let it fly.
         def f64 hit=float(s["latch"])
         def pivot=hold.get("mag_at",a["centre"])
         ;; A handle on the right is taken over the top of the
         ;; receiver: the magazine hold turned palm-down with its fingers
         ;; hooked on the knob, instead of reaching through the gun.
         def bool right=float(a["latch_at"][0])>0.005
         def touch=right ? _over(grab,pivot,g.vadd(a["latch_at"],[-0.004,0.012,0.0])) : _shift(grab,g.vadd(g.vsub(a["latch_at"],pivot),[-0.030,0.0,0.0]))
         ;; Route around the barrel on the latch side. The wrist stays
         ;; outside the fore-end until the fingers take the knob.
         def bore=a.get("crown",[0.0,0.0,0.3])
         def f64 rail=high(float(bore[1]),float(a["latch_at"][1]))
         def f64 travel=float(a.get("travel",0.085))
         if right { keys=keys.append([high(SEATED+0.09,hit-0.30),_shift(touch,[-0.035,0.065,0.0]),1]) }
         if a["pull"] {
            if !right { keys=keys.append([hit-0.29,_shift(touch,[-0.055,-0.052,0.012]),1]) }
            def back=_shift(touch,[0.0,0.0,0.0-travel])
            keys=keys.append([hit-0.20,touch,0]).append([hit-0.15,touch,0]).append([hit,back,0])
            def f64 side=low(float(bore[0])-0.085,float(back[0])-0.035)
            def f64 away=right ? rail+0.095 : rail-0.045
            keys=keys.append([hit+0.105,_moved(back,[side,away,float(back[2])-0.012]),1])
         }
         else {
            keys=keys.append([hit-0.07,_shift(touch,[-0.045,0.0,0.0]),1]).append([hit,touch,2])
            keys=keys.append([hit+0.045,_shift(touch,[-0.024,-0.010,0.0]),1])
         }
      }
      ;; Arc back outside the receiver, then settle the palm before
      ;; curling the fingers around the fore-end.
      def f64 finish=float(s["done"])
      keys=keys.append([finish-0.105,_shift(rest,[-0.038,-0.046,-0.028]),1]).append([finish,rest,0])
      hand=_path(keys,t)
      reach=smooth((t-start-0.075)/0.16)*(1.0-smooth((t-TAKEN-0.08)/0.20))
      if t>=TAKEN-0.05 && t<SEATED { s["mag"]=_carry(grab,hand) s["shown"]=true }
      if t>0.28 && t<SEATED+0.10 { use_="mag" grip=smooth((t-0.36)/0.12)*(1.0-smooth((t-SEATED-0.02)/0.06)) }
      elif t>=SEATED+0.10 {
         grip=smooth((t-float(s["done"])+0.12)/0.10)
         if s["work"] && a.get("pull",false) {
            def f64 phase=t-float(s["latch"])
            grip=high(grip,0.74*smooth((phase+0.20)/0.05)*(1.0-smooth(phase/0.045)))
         }
      }
   } else {
      grip=high(1.0-smooth((t-start)/0.15),smooth((t-float(s["done"])+0.15)/0.15))
      if t>=SEATED { s["shown"]=true }
   }
   if t>=SEATED && !s["in"] {
      s["in"]=true s["shown"]=true s["mag"]=seated()
      weapon["rounds"]=weapon["capacity"] weapon["bare"]=false
      s["cues"]=s["cues"].append("in")
   }
   ;; The fingers take the handle: a light knock before it is drawn.
   if s["work"] && a.get("pull",false) && before<float(s["latch"])-0.15 && t>=float(s["latch"])-0.15 { s["cues"]=s["cues"].append("grab") }
   if t>=float(s["latch"]) && !s["closed"] { s["closed"]=true s["cues"]=s["cues"].append("bolt") }
   def f64 done=float(s["done"])
   def f64 drop_kick=smooth((t-RELEASE+0.03)/0.05)*(1.0-smooth((t-RELEASE-0.08)/0.14))
   def f64 rechamber=s["work"] ? smooth((t-SEATED-0.03)/0.12)*(1.0-smooth((t-float(s["latch"])-0.05)/0.18)) : 0.0
   {"hand":hand,"grip":grip,"use":use_,"reach":reach,"done":t>=done-0.000001,"cycle":t/done,
      "work":smooth((t-start)/0.17)*(1.0-smooth((t-done+0.30)/0.30)),
      "drop":drop_kick,"rechamber":rechamber,
      "draw":a.get("pull",false) && s["work"] ? smooth((t-float(s["latch"])+0.15)/0.15)*(1.0-smooth((t-float(s["latch"]))/0.055)) : 0.0}
}

;; Rigid motion in receiver axes, applied to a node matrix in mesh axes.
fn _apply(list m,list move,list pivot,f64 sign) list {
   def list flip=[sign,1.0,-sign]
   mut list out=[]
   for c in range(4) {
      mut list v=[]
      for k in range(3) { v=v.append((float(m[c*4+k])-(c==3 ? float(pivot[k]) : 0.0))*float(flip[k])) }
      def f64 on=c==3 ? 1.0 : 0.0
      def r=g.vadd(g.vscale(move[3],on),g.vadd(g.vscale(move[0],float(v[0])),g.vadd(g.vscale(move[1],float(v[1])),g.vscale(move[2],float(v[2])))))
      for k in range(3) { out=out.append(float(r[k])*float(flip[k])+(c==3 ? float(pivot[k]) : 0.0)) }
      out=out.append(on)
   }
   out
}

mut int _parts_rev=0

fn _set_node(dict out,any world,int id,list m) {
   out[id]=m
   if is_list(world) && id>=0 && id<world.len { world[id]=m }
}

;; Node matrices with the magazine at `mag` and the bolt and handle drawn
;; back by the given lengths. `rest` holds the closed weapon.
fn parts(dict rest,dict a,list pivot,f64 sign,list mag,bool shown,f64 bolt,f64 handle,list handle_ids) dict {
   def out=rest.clone()
   mut any world=0
   def raw=rest.get("__world_list",0)
   if is_list(raw) {
      mut list copy=[]
      for item in raw { copy=copy.append(item) }
      out["__world_list"]=copy
      world=copy
   }
   _parts_rev+=1
   out["__revision"]=_parts_rev
   for id_ in a.get("mag",[]) {
      def int id=int(id_)
      if !rest.contains(id) { continue }
      if shown { _set_node(out,world,id,_apply(rest.get(id),mag,pivot,sign)) }
      else {
         ;; No magazine: collapse it to a point inside the well.
         def at=g.vadd(a["centre"],g.vscale(a["axis"],float(a["half"][1])*0.6))
         _set_node(out,world,id,_apply(rest.get(id),[[0.0,0.0,0.0],[0.0,0.0,0.0],[0.0,0.0,0.0],at],pivot,sign))
      }
   }
   ;; Parts below the bolt ride with it (the AK-12's charging handle).
   def int slide=int(a.get("bolt",-1))
   if slide>=0 && bolt>0.0 {
      for id_ in a.get("bolt_ids",[slide]) {
         def int id=int(id_)
         if rest.contains(id) { _set_node(out,world,id,_apply(rest.get(id),[[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],[0.0,0.0,-bolt]],pivot,sign)) }
      }
   }
   if handle>0.0 { for id_ in handle_ids { def int id=int(id_) if rest.contains(id) { _set_node(out,world,id,_apply(rest.get(id),[[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0],[0.0,0.0,-handle]],pivot,sign)) } } }
   out
}
