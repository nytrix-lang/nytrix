;; Breakable glass in the range's window openings. A round, a blast or a
;; body through the opening fractures a pane radially from the point of
;; impact: spokes with jittered rings cut it into polygon shards, clipped to
;; the pane, that fly with the round (hard near the hit, barely at the
;; rim), tumble, fall and lie flat on the floor. Rounds carry on through.
;; A broken pane is glazed again after GLAZE seconds; its shards fade out
;; over the last two. NY_GLASS_TRACE prints breaks and the shard count.
module core.os.render.viewer.engine.world.glass(panes,pierce,blast,tick,draw,release,GLAZE,walls,wall_ray,wall_damage,draw_walls,REBUILD)
use core
use core.common as cmn
use core.math (sin,cos,sqrt,abs,exp)
use core.math.physics.bvh (low,high)
use core.math.physics.trace as cast
use core.os.render as gfx
use core.os.render.viewer.shared (store_vertex64_typed)
use core.os.render.viewer.geometry.vector as vec
use core.os.render.viewer.geometry.quaternion (qbetween,qrotate,qmul,qnorm,qslerp)
use core.os.render.viewer.engine.world.island as island
use core.os.render.viewer.engine.world.solid as solid

def f64 GLAZE=15.0
def f64 GRAVITY=9.8

;; Openings in museum/design.ny: [x, z, width, sill, head, normal along x].
;; The range window and the proving ground vault lane (design._kit_wall).
mut list _openings=[[60.0,31.5,1.4,0.9,2.5,true],
   [44.5,2.0,1.4,0.9,2.9,true],[51.5,2.0,1.4,0.9,2.9,true]]
mut ptr _buffer=0
mut int _used=0
def int LIMIT=6144
mut int _seed=12345

fn _rand() f64 {
   "Uniform 0..1 from a small LCG, so breaks differ but runs repeat."
   _seed=(_seed*1103515245+12345)%2147483648
   float(_seed)/2147483648.0
}

fn panes(dict d,ptr q,ptr tree) list {
   "The panes, created on first use: centre, right and up axes, normal, size, floor."
   if d.contains("glass") { return d["glass"] }
   ;; The range and vault lane are lab only.
   if !island.halls() { d["glass"]=[] return [] }
   mut list out=[]
   for o in _openings {
      def f64 x=float(o[0]),z=float(o[1])
      mut f64 floor=0.0
      def f64 top=3.0
      ;; The floor beside the wall, not the sill under the opening.
      def f64 fx=bool(o[5]) ? x+0.6 : x
      def f64 fz=bool(o[5]) ? z : z+0.6
      if tree && cast.sphere(q,tree,fx,top,fz,0.0,-6.0,0.0,0.05) { floor=top-6.0*cast.fraction(q)-0.05 }
      def f64 sill=float(o[3]),head=float(o[4])
      ;; The probe already returns the top of the pad. Adding its 10 cm
      ;; height twice left a gap at the sill and pushed glass into the lintel.
      def f64 base=tree ? floor : 0.1
      def normal=bool(o[5]) ? [1.0,0.0,0.0] : [0.0,0.0,1.0]
      def right=bool(o[5]) ? [0.0,0.0,1.0] : [1.0,0.0,0.0]
      out=out.append({"c":[x,base+(sill+head)*0.5,z],"r":right,"u":[0.0,1.0,0.0],"n":normal,
            "w":float(o[2])-0.04,"h":head-sill-0.04,"floor":base,"broken":0.0,"shards":[]})
   }
   d["glass"]=out
   out
}

fn _hit(dict pane,list start,list dir,f64 limit) f64 {
   "Distance along the ray to an intact pane, or `limit`."
   if float(pane["broken"])>0.0 { return limit }
   def n=pane["n"]
   def f64 den=vec.vdot(dir,n)
   if abs(den)<1e-6 { return limit }
   def f64 t=vec.vdot(vec.vsub(pane["c"],start),n)/den
   if t<0.0 || t>limit { return limit }
   def at=vec.vsub(vec.vadd(start,vec.vscale(dir,t)),pane["c"])
   if abs(vec.vdot(at,pane["r"]))>float(pane["w"])*0.5 || abs(vec.vdot(at,pane["u"]))>float(pane["h"])*0.5 { return limit }
   t
}

fn pierce(dict d,list start,list dir,f64 limit,f64 power) int {
   "Breaks every intact pane a round crosses before `limit`; returns how many."
   mut int count=0
   for pane in d.get("glass",[]) {
      def f64 t=_hit(pane,start,dir,limit)
      if t<limit {
         _shatter(pane,vec.vadd(start,vec.vscale(dir,t)),dir,power)
         count+=1
      }
   }
   count
}

fn blast(dict d,list centre,f64 radius) {
   "A blast breaks panes within `radius`, blowing the shards away from it."
   def list all=d.get("walls",[])
   for i in range(all.len) {
      def off=vec.vsub(all[i]["c"],centre)
      def f64 dist=high(0.0,sqrt(vec.vdot(off,off))-float(all[i]["w"])*0.3)
      if dist<radius*0.6 { _=wall_damage(d,i,all[i]["c"],vec.vunit(vec.vadd(off,[0.0,0.001,0.0])),60.0+200.0*(1.0-dist/(radius*0.6))) }
   }
   for pane in d.get("glass",[]) {
      if float(pane["broken"])>0.0 { continue }
      def off=vec.vsub(pane["c"],centre)
      def f64 dist=sqrt(vec.vdot(off,off))
      if dist>radius { continue }
      def f64 side=vec.vdot(off,pane["n"])>=0.0 ? 1.0 : -1.0
      _shatter(pane,pane["c"],vec.vscale(pane["n"],side),6.0*(1.0-dist/radius)+2.0)
   }
}

;; Clip a convex polygon (pane-plane [s,t] pairs) to |s|<=hw, |t|<=hh.
fn _clip(list poly,f64 hw,f64 hh) list {
   mut list cur=poly
   for edge in range(4) {
      if cur.len==0 { return cur }
      mut list next=[]
      for i in range(cur.len) {
         def a=cur[i],b=cur[(i+1)%cur.len]
         def f64 da=_side(a,edge,hw,hh),db=_side(b,edge,hw,hh)
         if da>=0.0 { next=next.append(a) }
         if (da>=0.0)!=(db>=0.0) {
            def f64 k=da/(da-db)
            next=next.append([float(a[0])+(float(b[0])-float(a[0]))*k,float(a[1])+(float(b[1])-float(a[1]))*k])
         }
      }
      cur=next
   }
   cur
}

fn _side(list p,int edge,f64 hw,f64 hh) f64 {
   "Signed distance inside one edge of the pane rectangle."
   if edge==0 { return hw-float(p[0]) }
   if edge==1 { return float(p[0])+hw }
   if edge==2 { return hh-float(p[1]) }
   float(p[1])+hh
}

fn _shatter(dict pane,list at,list dir,f64 power,bool chunky=false) {
   def f64 hw=float(pane["w"])*0.5,hh=float(pane["h"])*0.5
   def c=pane["c"],r=pane["r"],u=pane["u"],n=pane["n"]
   def rel=vec.vsub(at,c)
   def f64 s0=low(hw,high(-hw,vec.vdot(rel,r))),t0=low(hh,high(-hh,vec.vdot(rel,u)))
   ;; Spokes at jittered angles, rings that widen outwards and wander per
   ;; spoke: small splinters at the hit, long blades towards the frame.
   def int spokes=9+int(_rand()*5.0)
   mut list angle=[]
   def f64 base=_rand()*6.283185307
   for k in range(spokes) { angle=angle.append(base+6.283185307*(float(k)+0.35*(_rand()-0.5))/float(spokes)) }
   ;; Walls cut finer towards the frame: one 3 m outer ring left slabs over
   ;; a metre long that read as sheets, not rubble.
   mut list ring=[0.0,0.05,0.14,0.30,0.55,3.0]
   if chunky { ring=[0.0,0.06,0.16,0.32,0.55,0.85,1.25,3.0] }
   mut list radius=[]
   for i in range(ring.len) {
      mut list row=[]
      for k in range(spokes) { row=row.append(i==0 || i==ring.len-1 ? float(ring[i]) : float(ring[i])*(0.7+0.6*_rand())) }
      radius=radius.append(row)
   }
   ;; The round's push along its path, plus a little outward spray.
   def f64 along=vec.vdot(dir,n)>=0.0 ? 1.0 : -1.0
   mut list shards=[]
   for i in range(ring.len-1) {
      for k in range(spokes) {
         def int k1=(k+1)%spokes
         def f64 a0=float(angle[k]),a1=float(angle[k1])+(k1==0 ? 6.283185307 : 0.0)
         def f64 r00=float(radius[i][k]),r01=float(radius[i][k1]),r10=float(radius[i+1][k]),r11=float(radius[i+1][k1])
         mut list poly=[[s0+r10*cos(a0),t0+r10*sin(a0)],[s0+r11*cos(a1),t0+r11*sin(a1)]]
         if i==0 { poly=poly.append([s0,t0]) }
         else { poly=poly.append([s0+r01*cos(a1),t0+r01*sin(a1)]).append([s0+r00*cos(a0),t0+r00*sin(a0)]) }
         def cut=_clip(poly,hw,hh)
         if cut.len<3 { continue }
         mut f64 ms=0.0,mt=0.0
         for p in cut { ms=ms+float(p[0]) mt=mt+float(p[1]) }
         ms=ms/float(cut.len) mt=mt/float(cut.len)
         mut list local=[]
         mut f64 size=0.0
         for p in cut {
            def f64 ls=float(p[0])-ms,lt=float(p[1])-mt
            size=high(size,sqrt(ls*ls+lt*lt))
            local=local.append([ls,lt])
         }
         if size<0.004 { continue }
         def f64 ds=ms-s0,dt=mt-t0
         def f64 dist=sqrt(ds*ds+dt*dt)
         def f64 kick=power*exp(-dist*4.0)
         def out=dist>1e-6 ? vec.vadd(vec.vscale(r,ds/dist),vec.vscale(u,dt/dist)) : [0.0,0.0,0.0]
         mut list vel=vec.vadd(vec.vscale(n,along*(0.25+kick)*(0.7+0.6*_rand())),vec.vscale(out,0.35*kick+0.15*_rand()))
         vel=vec.vadd(vel,[0.2*(_rand()-0.5),0.3*_rand()*kick,0.2*(_rand()-0.5)])
         def axis=vec.vunit([_rand()-0.5,_rand()-0.5,_rand()-0.5])
         shards=shards.append({"p":vec.vadd(c,vec.vadd(vec.vscale(r,ms),vec.vscale(u,mt))),"v":vel,
               "q":[0.0,0.0,0.0,1.0],"axis":axis,"spin":(2.0+10.0*kick)*(0.5+_rand()),"local":local,"size":size,"rest":false})
      }
   }
   pane["shards"]=shards
   pane["broken"]=GLAZE
   pane["breaks"]=int(pane.get("breaks",0))+1
   if cmn.env_truthy("NY_GLASS_TRACE") { print("[glass] break at",at,"shards",shards.len,"power",power) }
}

fn _axis_angle(list axis,f64 rad) list {
   def f64 h=0.5*rad,s=sin(h)
   [float(axis[0])*s,float(axis[1])*s,float(axis[2])*s,cos(h)]
}

fn tick(dict d,dict b,ptr q,ptr tree,f64 dt) {
   "Moves shards, glazes panes again, and breaks a pane a body passes through."
   _=walls(d,q,tree)
   _wall_tick(d,b,q,tree,dt)
   def list all=panes(d,q,tree)
   def f64 px=float(b.get("x",0.0)),py=float(b.get("y",0.0))+0.9,pz=float(b.get("z",0.0))
   for pane in all {
      if float(pane["broken"])<=0.0 {
         ;; A body through the opening: the side it stands on flips.
         def f64 side=vec.vdot(vec.vsub([px,py,pz],pane["c"]),pane["n"])
         def rel=vec.vsub([px,py,pz],pane["c"])
         def bool inside=abs(vec.vdot(rel,pane["r"]))<float(pane["w"])*0.5+0.3 && abs(vec.vdot(rel,pane["u"]))<float(pane["h"])*0.5+0.6
         def f64 last=float(pane.get("side",side))
         pane["side"]=side
         if inside && abs(side)<0.6 && (side>=0.0)!=(last>=0.0) {
            def f64 speed=sqrt(float(b.get("vx",0.0))*float(b.get("vx",0.0))+float(b.get("vz",0.0))*float(b.get("vz",0.0)))
            _shatter(pane,[px,py,pz],vec.vscale(pane["n"],side>=0.0 ? 1.0 : -1.0),1.0+0.4*speed)
         }
         continue
      }
      pane["broken"]=high(0.0,float(pane["broken"])-dt)
      if float(pane["broken"])<=0.0 { pane["shards"]=[] pane.remove("side") continue }
      def f64 floor=float(pane["floor"])
      for s in pane["shards"] {
         if s["rest"] { continue }
         def vel=vec.vadd(s["v"],[0.0,-GRAVITY*dt,0.0])
         mut list p=vec.vadd(s["p"],vec.vscale(vel,dt))
         s["q"]=qnorm(qmul(_axis_angle(s["axis"],float(s["spin"])*dt),s["q"]))
         if float(p[1])<floor+0.004 {
            ;; Land: a light shard skids a little, then lies flat.
            p=[float(p[0]),floor+0.004,float(p[2])]
            if abs(float(vel[1]))>1.2 {
               s["v"]=[float(vel[0])*0.35,abs(float(vel[1]))*0.18,float(vel[2])*0.35]
               s["spin"]=float(s["spin"])*0.4
            } else {
               def facing=qrotate(s["q"],pane["n"])
               def flat=float(facing[1])>=0.0 ? [0.0,1.0,0.0] : [0.0,-1.0,0.0]
               s["q"]=qnorm(qmul(qbetween(facing,flat),s["q"]))
               s["v"]=[0.0,0.0,0.0]
               s["rest"]=true
            }
         } else {
            s["v"]=vel
         }
         s["p"]=p
      }
   }
}

fn _pack(f64 r,f64 g,f64 b,f64 a) int {
   def int ri=int(low(1.0,high(0.0,r))*255.0+0.5),gi=int(low(1.0,high(0.0,g))*255.0+0.5)
   def int bi=int(low(1.0,high(0.0,b))*255.0+0.5),ai=int(low(1.0,high(0.0,a))*255.0+0.5)
   ri|(gi<<8)|(bi<<16)|(ai<<24)
}

fn _tri(list a,list b,list c,int color) {
   if _used+3>LIMIT { _flush() }
   store_vertex64_typed(_buffer,_used,a[0],a[1],a[2],0.0,0.0,color)
   store_vertex64_typed(_buffer,_used+1,b[0],b[1],b[2],0.0,0.0,color)
   store_vertex64_typed(_buffer,_used+2,c[0],c[1],c[2],0.0,0.0,color)
   _used+=3
}

fn _flush() {
   if _used>0 { gfx.draw_effect_vertices(_buffer,_used,false) }
   _used=0
}

fn draw(dict d) {
   "Draws intact panes and flying shards, translucent, after the opaque world."
   def list all=d.get("glass",[])
   if all.len==0 { return }
   if !_buffer { _buffer=malloc(LIMIT*gfx.VERTEX_STRIDE) }
   if !_buffer { return }
   def int pane_tint=_pack(0.72,0.86,0.90,0.22)
   for pane in all {
      def c=pane["c"],r=pane["r"],u=pane["u"]
      def f64 hw=float(pane["w"])*0.5,hh=float(pane["h"])*0.5
      if float(pane["broken"])<=0.0 {
         def a=vec.vadd(c,vec.vadd(vec.vscale(r,-hw),vec.vscale(u,-hh)))
         def b=vec.vadd(c,vec.vadd(vec.vscale(r,hw),vec.vscale(u,-hh)))
         def e=vec.vadd(c,vec.vadd(vec.vscale(r,hw),vec.vscale(u,hh)))
         def f=vec.vadd(c,vec.vadd(vec.vscale(r,-hw),vec.vscale(u,hh)))
         _tri(a,b,e,pane_tint)
         _tri(a,e,f,pane_tint)
         continue
      }
      ;; Shards fade over the last two seconds before the pane is glazed.
      def f64 fade=low(1.0,float(pane["broken"])/2.0)
      def int tint=_pack(0.78,0.90,0.94,0.34*fade)
      for s in pane["shards"] {
         def p=s["p"],qq=s["q"]
         def rr=qrotate(qq,r),uu=qrotate(qq,u)
         def list local=s["local"]
         mut list pts=[]
         for l in local { pts=pts.append(vec.vadd(p,vec.vadd(vec.vscale(rr,float(l[0])),vec.vscale(uu,float(l[1]))))) }
         for k in range(1,pts.len-1) { _tri(pts[0],pts[k],pts[k+1],tint) }
      }
   }
   _flush()
}

fn release() {
   if _buffer { free(_buffer) }
   _buffer=0 _used=0
}

;; Breakable walls: plaster panels that stop rounds and bodies while they
;; stand. Each hit cracks them further from where it landed; at zero health
;; the same radial cut breaks them into thick chunks that fall and pile up.
;; A wall is rebuilt after REBUILD seconds once the player is clear of it.
def f64 REBUILD=20.0
def f64 WALL_HP=100.0

;; [x, z, width, height, normal along x]: one across the end of the
;; close-quarters lane, in front of its last target (design._firing).
mut list _wall_spots=[[52.5,31.5,3.9,2.3,true]]

fn walls(dict d,ptr q,ptr tree) list {
   "The breakable walls, created on first use."
   if d.contains("walls") { return d["walls"] }
   ;; In the training wing: lab only.
   if !island.halls() { d["walls"]=[] return [] }
   mut list out=[]
   for o in _wall_spots {
      def f64 x=float(o[0]),z=float(o[1]),h=float(o[3])
      mut f64 floor=0.0
      def f64 top=3.0
      if tree && cast.sphere(q,tree,x,top,z,0.0,-6.0,0.0,0.05) { floor=top-6.0*cast.fraction(q)-0.05 }
      def normal=bool(o[4]) ? [1.0,0.0,0.0] : [0.0,0.0,1.0]
      def right=bool(o[4]) ? [0.0,0.0,1.0] : [1.0,0.0,0.0]
      out=out.append({"c":[x,floor+h*0.5,z],"r":right,"u":[0.0,1.0,0.0],"n":normal,"w":float(o[2]),"h":h,
            "t":0.16,"floor":floor,"hp":WALL_HP,"broken":0.0,"hits":[],"shards":[]})
   }
   d["walls"]=out
   out
}

fn wall_ray(dict d,list start,list dir,f64 limit) list {
   "[wall index, distance, normal] for the nearest standing wall before `limit`, or [-1, limit, []]."
   mut int best= -1
   mut f64 reach=limit
   mut list normal=[]
   def list all=d.get("walls",[])
   for i in range(all.len) {
      def wall=all[i]
      if float(wall["broken"])>0.0 { continue }
      def n=wall["n"]
      def f64 den=vec.vdot(dir,n)
      if abs(den)<1e-6 { continue }
      ;; The face towards the shooter.
      def f64 side=den<0.0 ? 1.0 : -1.0
      def face=vec.vadd(wall["c"],vec.vscale(n,side*float(wall["t"])*0.5))
      def f64 t=vec.vdot(vec.vsub(face,start),n)/den
      if t<0.0 || t>=reach { continue }
      def at=vec.vsub(vec.vadd(start,vec.vscale(dir,t)),wall["c"])
      if abs(vec.vdot(at,wall["r"]))>float(wall["w"])*0.5 || abs(vec.vdot(at,wall["u"]))>float(wall["h"])*0.5 { continue }
      best=i reach=t normal=vec.vscale(n,side)
   }
   [best,reach,normal]
}

fn wall_damage(dict d,int i,list at,list dir,f64 harm) bool {
   "Damages wall `i` at `at`; returns true when it breaks."
   def list all=d.get("walls",[])
   if i<0 || i>=all.len { return false }
   def wall=all[i]
   if float(wall["broken"])>0.0 { return false }
   def rel=vec.vsub(at,wall["c"])
   def f64 hw=float(wall["w"])*0.5,hh=float(wall["h"])*0.5
   def f64 s0=low(hw,high(-hw,vec.vdot(rel,wall["r"]))),t0=low(hh,high(-hh,vec.vdot(rel,wall["u"])))
   mut list hits=wall["hits"]
   if hits.len<10 { hits=hits.append([s0,t0,_rand()*6.283185307,harm]) wall["hits"]=hits }
   wall["hp"]=float(wall["hp"])-harm
   if cmn.env_truthy("NY_GLASS_TRACE") { print("[wall] hit",i,"harm",harm,"hp",wall["hp"]) }
   if float(wall["hp"])>0.0 { return false }
   _shatter(wall,at,dir,2.5+0.02*harm,true)
   wall["broken"]=REBUILD
   for sh in wall["shards"] { sh["v"]=vec.vscale(sh["v"],0.8) sh["spin"]=float(sh["spin"])*0.5 }
   if cmn.env_truthy("NY_GLASS_TRACE") { print("[wall] broken",i,"chunks",wall["shards"].len) }
   true
}

fn _wall_tick(dict d,dict b,ptr q,ptr tree,f64 dt) {
   def f64 px=float(b.get("x",0.0)),pz=float(b.get("z",0.0)),py=float(b.get("y",0.0))
   for wall in d.get("walls",[]) {
      def n=wall["n"],c=wall["c"]
      def rel=vec.vsub([px,py,pz],c)
      def f64 along=vec.vdot(rel,wall["r"]),across=vec.vdot(rel,n)
      def f64 reach=float(wall["t"])*0.5+0.3
      def bool beside=abs(along)<float(wall["w"])*0.5+0.25 && py<float(c[1])+float(wall["h"])*0.5
      if float(wall["broken"])>0.0 {
         ;; Wait for the player to step clear before building it again.
         def f64 left=float(wall["broken"])-dt
         if left<=0.0 && beside && abs(across)<reach { wall["broken"]=0.5 }
         elif left<=0.0 { wall["broken"]=0.0 wall["hp"]=WALL_HP wall["hits"]=[] wall["shards"]=[] }
         else { wall["broken"]=left }
         _fall(wall,b,q,tree,dt)
         continue
      }
      ;; Standing, it is solid to the walker: push out to the near face.
      if beside && abs(across)<reach {
         def f64 sign=across>=0.0 ? 1.0 : -1.0
         def f64 push=sign*reach-across
         b["x"]=px+float(n[0])*push b["z"]=pz+float(n[2])*push
         def f64 into=float(b.get("vx",0.0))*float(n[0])+float(b.get("vz",0.0))*float(n[2])
         if into*sign<0.0 { b["vx"]=float(b.get("vx",0.0))-into*float(n[0]) b["vz"]=float(b.get("vz",0.0))-into*float(n[2]) }
      }
   }
}

fn _low(dict pane,dict s) f64 {
   "Height of a chunk's lowest corner below its centre (negative), from its outline and thickness."
   def qq=s["q"]
   def rr=qrotate(qq,pane["r"]),uu=qrotate(qq,pane["u"]),nn=qrotate(qq,pane["n"])
   def f64 ht=float(pane["t"])*0.5
   def f64 thick=abs(float(nn[1]))*ht
   mut f64 low_y=0.0
   for l in s["local"] {
      def f64 y=float(rr[1])*float(l[0])+float(uu[1])*float(l[1])-thick
      if y<low_y { low_y=y }
   }
   low_y
}

fn _support(dict pane,dict s,f64 x,f64 z) f64 {
   "What a chunk at x, z lands on: the floor, or the top of a resting chunk under it."
   def f64 ht=float(pane["t"])*0.5
   mut f64 top=float(pane["floor"])
   for o in pane["shards"] {
      ;; Chunks still toppling count where they will lie.
      if o.contains("settle") {
         def set=o["settle"]
         def to=set[5]
         def f64 sx=x-float(to[0]),sz=z-float(to[1])
         def f64 sr=0.38*(float(s["size"])+float(o["size"]))
         if sx*sx+sz*sz<sr*sr { top=high(top,float(set[4])+ht) }
         continue
      }
      if !o["rest"] { continue }
      def op=o["p"]
      def f64 dx=x-float(op[0]),dz=z-float(op[2])
      def f64 reach=0.38*(float(s["size"])+float(o["size"]))
      if dx*dx+dz*dz<reach*reach { top=high(top,float(op[1])+ht) }
   }
   top
}

;; Chunks: rays against the level so they bounce off walls; they land when
;; their lowest corner meets the floor or a chunk already lying there, then
;; topple flat over 0.2 s on top of it, so a broken wall piles up instead of
;; every chunk lying in one plane through the others. A walker kicks
;; resting chunks aside.
fn _fall(dict pane,dict b,ptr q,ptr tree,f64 dt) {
   def f64 ht=float(pane["t"])*0.5
   def f64 bx=float(b.get("x",0.0)),bz=float(b.get("z",0.0)),feet=float(b.get("y",0.0))-0.18
   def f64 bvx=float(b.get("vx",0.0)),bvz=float(b.get("vz",0.0))
   for s in pane["shards"] {
      if s["rest"] {
         ;; Kicked: a walker moving through a chunk low enough to trip on.
         def p=s["p"]
         def f64 dx=float(p[0])-bx,dz=float(p[2])-bz
         def f64 reach=float(s["size"])*0.6+0.2
         def f64 sp=sqrt(bvx*bvx+bvz*bvz)
         if sp>0.6 && dx*dx+dz*dz<reach*reach && float(p[1])<feet+0.35 && float(p[1])>feet-0.3 {
            def f64 dl=high(sqrt(dx*dx+dz*dz),0.05)
            s["v"]=[dx/dl*0.5*sp+bvx*0.3,0.6+0.25*sp,dz/dl*0.5*sp+bvz*0.3]
            s["spin"]=2.0+2.0*sp
            s["axis"]=vec.vunit([_rand()-0.5,_rand()-0.5,_rand()-0.5])
            s["rest"]=false
            _=dict_remove(s,"settle")
         }
         continue
      }
      ;; Toppling flat onto what it hit.
      if s.contains("settle") {
         def set=s["settle"]
         def f64 k=low(1.0,float(set[0])+dt/0.2)
         def f64 e=k*k*(3.0-2.0*k)
         s["q"]=qnorm(qslerp(set[1],set[2],e))
         def from=set[3]
         ;; Turning about its centre would dip a corner into what it lies on.
         def f64 y=high(float(from[1])+(float(set[4])-float(from[1]))*e,float(set[4])-ht-_low(pane,s))
         def to=set[5]
         s["p"]=[float(from[0])+(float(to[0])-float(from[0]))*e,y,float(from[2])+(float(to[1])-float(from[2]))*e]
         s["settle"]=[k,set[1],set[2],set[3],set[4],set[5]]
         if k>=1.0 { s["rest"]=true _=dict_remove(s,"settle") }
         continue
      }
      mut list vel=vec.vadd(s["v"],[0.0,-GRAVITY*dt,0.0])
      def p0=s["p"]
      mut list p=vec.vadd(p0,vec.vscale(vel,dt))
      ;; Walls and the level: stop at the surface and bounce off it.
      if tree {
         def f64 mx=float(p[0])-float(p0[0]),my=float(p[1])-float(p0[1]),mz=float(p[2])-float(p0[2])
         if cast.sphere(q,tree,float(p0[0]),float(p0[1]),float(p0[2]),mx,my,mz,low(0.12,float(s["size"])*0.5)) && cast.fraction(q)<1.0 && !cast.start_solid(q) {
            def f64 f=cast.fraction(q)
            def f64 nx=cast.normal(q,0),ny=cast.normal(q,1),nz=cast.normal(q,2)
            p=[float(p0[0])+mx*f,float(p0[1])+my*f,float(p0[2])+mz*f]
            def f64 into=float(vel[0])*nx+float(vel[1])*ny+float(vel[2])*nz
            if into<0.0 {
               vel=[(float(vel[0])-1.35*into*nx)*0.6,(float(vel[1])-1.35*into*ny)*0.6,(float(vel[2])-1.35*into*nz)*0.6]
               s["spin"]=float(s["spin"])*0.6
            }
         }
      }
      s["q"]=qnorm(qmul(_axis_angle(s["axis"],float(s["spin"])*dt),s["q"]))
      def f64 ground=_support(pane,s,float(p[0]),float(p[2]))
      def f64 bottom=float(p[1])+_low(pane,s)
      if bottom<ground {
         ;; Lift the corner out of what it hit.
         p=[float(p[0]),float(p[1])+(ground-bottom),float(p[2])]
         if abs(float(vel[1]))>1.5 {
            vel=[float(vel[0])*0.3,abs(float(vel[1]))*0.15,float(vel[2])*0.3]
            s["spin"]=float(s["spin"])*0.3
         } else {
            def facing=qrotate(s["q"],pane["n"])
            def flat=float(facing[1])>=0.0 ? [0.0,1.0,0.0] : [0.0,-1.0,0.0]
            ;; On another chunk it slides off towards the lowest spot within
            ;; 0.45 m, so the rubble spreads instead of stacking into a tower.
            mut f64 tx=float(p[0]),tz=float(p[2]),best=ground
            if ground>float(pane["floor"])+0.01 {
               def f64 turn=_rand()*6.283185307
               for ring in [0.15,0.3,0.45] {
                  for k in range(8) {
                     def f64 a=turn+0.785398163*float(k)
                     def f64 cx=float(p[0])+float(ring)*cos(a),cz=float(p[2])+float(ring)*sin(a)
                     if tree && cast.ray(q,tree,float(p[0]),float(p[1]),float(p[2]),cx-float(p[0]),0.0,cz-float(p[2])) { continue }
                     def f64 g=_support(pane,s,cx,cz)
                     if g<best-0.01 { best=g tx=cx tz=cz }
                  }
               }
            }
            s["settle"]=[0.0,s["q"],qnorm(qmul(qbetween(facing,flat),s["q"])),p,best+ht,[tx,tz]]
            vel=[0.0,0.0,0.0]
         }
      }
      s["v"]=vel
      s["p"]=p
   }
}

fn draw_walls(dict d) {
   "Draws standing walls with their cracks, or the fallen chunks, through `solid`."
   def plaster=[0.80,0.77,0.71,1.0],crack=[0.20,0.19,0.18,1.0]
   for wall in d.get("walls",[]) {
      def c=wall["c"],r=wall["r"],u=wall["u"],n=wall["n"]
      def f64 hw=float(wall["w"])*0.5,hh=float(wall["h"])*0.5,ht=float(wall["t"])*0.5
      if float(wall["broken"])<=0.0 {
         solid.box(c,r,u,n,float(wall["w"]),float(wall["h"]),float(wall["t"]),plaster)
         ;; Cracks on both faces: spokes from each hit, longer as it weakens.
         def f64 weak=1.0-float(wall["hp"])/WALL_HP
         for side in [-1.0,1.0] {
            def face=vec.vadd(c,vec.vscale(n,side*(ht+0.002)))
            for h in wall["hits"] {
               def f64 s0=float(h[0]),t0=float(h[1]),a0=float(h[2])
               def f64 len=0.08+0.004*float(h[3])+0.9*weak
               for k in range(6) {
                  def f64 a=a0+1.047197551*float(k)+0.4*sin(a0*7.0+float(k)*3.1)
                  def f64 l=len*(0.55+0.45*abs(sin(a0*5.0+float(k)*1.7)))
                  def f64 s1=low(hw,high(-hw,s0+l*cos(a))),t1=low(hh,high(-hh,t0+l*sin(a)))
                  def p0=vec.vadd(face,vec.vadd(vec.vscale(r,s0),vec.vscale(u,t0)))
                  def p1=vec.vadd(face,vec.vadd(vec.vscale(r,s1),vec.vscale(u,t1)))
                  solid.line(p0,p1,crack,0.006)
               }
            }
         }
         continue
      }
      for s in wall["shards"] {
         def p=s["p"],qq=s["q"]
         def rr=qrotate(qq,r),uu=qrotate(qq,u),nn=qrotate(qq,n)
         def list local=s["local"]
         mut list front=[]
         mut list back=[]
         for l in local {
            def at=vec.vadd(p,vec.vadd(vec.vscale(rr,float(l[0])),vec.vscale(uu,float(l[1]))))
            front=front.append(vec.vadd(at,vec.vscale(nn,ht)))
            back=back.append(vec.vsub(at,vec.vscale(nn,ht)))
         }
         mut list tris=[]
         for k in range(1,front.len-1) { tris=tris.append(front[0]).append(front[k]).append(front[k+1]) }
         solid.triangles(tris,plaster)
         tris=[]
         for k in range(1,back.len-1) { tris=tris.append(back[0]).append(back[k+1]).append(back[k]) }
         solid.triangles(tris,[0.70,0.67,0.62,1.0])
         ;; The broken edges show the darker core.
         for k in range(front.len) {
            def int k1=(k+1)%front.len
            solid.quad(front[k],front[k1],back[k1],back[k],[0.58,0.55,0.50,1.0])
         }
      }
   }
}
