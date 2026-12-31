;; Breakable glass in the range's window openings. A round, a blast or a
;; body through the opening fractures a pane radially from the point of
;; impact: spokes with jittered rings cut it into polygon shards, clipped to
;; the pane, that fly with the round (hard near the hit, barely at the
;; rim), tumble, fall and lie flat on the floor. Rounds carry on through.
;; A broken pane is glazed again after GLAZE seconds; its shards fade out
;; over the last two. NY_GLASS_TRACE prints breaks and the shard count.
module core.os.render.viewer.engine.world.parts.glass(WALL_DEPTH,panes,pierce,blast,tick,draw,release,GLAZE,walls,wall_ray,wall_damage,draw_walls,REBUILD)
use core
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.common as cmn
use core.reflect as recycle
use core.math (sin,cos,sqrt,abs,exp)
use core.math.physics.bvh (low,high,read_f,write_f)
use core.math.physics.trace as cast
use core.os.render as gfx
use core.os.render.viewer.base.shared (store_vertex64_typed)
use core.os.render.viewer.graphics.geometry.vector as vec
use core.os.render.viewer.graphics.geometry.quaternion (qbetween,qrotate,qmul,qnorm,qslerp)
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.parts.effects as effects

def f64 GLAZE=15.0
def f64 GRAVITY=9.8

;; Openings in museum/design.ny: [x, z, width, sill, head, normal along x].
;; The range window and the vault lane in Basics (design._moves).
mut list _openings=[[60.0,31.5,1.4,0.9,2.5,true],
   [61.0,-41.0,1.4,0.9,2.9,true],[68.0,-41.0,1.4,0.9,2.9,true]]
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
      ;; Pressure reaches the nearest point of the finite panel first.
      ;; A blast next to a jamb should open the jamb, not the midpoint.
      def wall=all[i],rel=vec.vsub(centre,wall["c"])
      def f64 hw=0.5*float(wall["w"]),hh=0.5*float(wall["h"])
      def f64 s=low(hw,high(-hw,vec.vdot(rel,wall["r"]))),t=low(hh,high(-hh,vec.vdot(rel,wall["u"])))
      def at=vec.vmad(vec.vmad(wall["c"],wall["r"],s),wall["u"],t)
      def off=vec.vsub(at,centre)
      def f64 dist=sqrt(vec.vdot(off,off))
      if dist>=radius*0.6 { continue }
      def f64 pressure=1.0-dist/(radius*0.6)
      def dir=dist>0.001 ? vec.vscale(off,1.0/dist) : wall["n"]
      _=wall_damage(d,i,at,dir,260.0*pressure*(2.0-pressure))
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

fn _shatter(dict pane,list at,list dir,f64 power) {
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
   mut list ring=[0.0,0.05,0.14,0.30,0.55,3.0]
   ;; Cover the far corner even at the widest possible spoke separation.
   def f64 far_s=hw+abs(s0),far_t=hh+abs(t0)
   ring[ring.len-1]=high(3.0,1.15*sqrt(far_s*far_s+far_t*far_t))
   mut list radius=[]
   for i in range(ring.len) {
      mut list row=[]
      for k in range(spokes) {
         mut f64 r1=float(ring[i])
         if i>0 && i<ring.len-1 { r1=high(float(radius[i-1][k])+0.012,r1*(0.7+0.6*_rand())) }
         row=row.append(r1)
      }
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
         ;; Rotate about the centre of mass of the clipped polygon.
         mut f64 ms=0.0,mt=0.0,twice=0.0
         for j in range(cut.len) {
            def a=cut[j],b=cut[(j+1)%cut.len]
            def f64 cross=float(a[0])*float(b[1])-float(a[1])*float(b[0])
            twice+=cross
            ms+=(float(a[0])+float(b[0]))*cross
            mt+=(float(a[1])+float(b[1]))*cross
         }
         if twice<0.000008 { continue }
         ms/=3.0*twice mt/=3.0*twice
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
         vel=vec.vadd(vel,vec.vscale(vec.vsub(dir,vec.vscale(n,vec.vdot(dir,n))),0.4*kick))
         vel=vec.vadd(vel,[0.2*(_rand()-0.5),0.3*_rand()*kick,0.2*(_rand()-0.5)])
         def axis=vec.vunit([_rand()-0.5,_rand()-0.5,_rand()-0.5])
         shards=shards.append({"p":vec.vadd(c,vec.vadd(vec.vscale(r,ms),vec.vscale(u,mt))),"v":vel,
               "q":[0.0,0.0,0.0,1.0],"axis":axis,"spin":(2.0+10.0*kick)*(0.5+_rand())/(1.0+2.5*size),"local":local,"size":size,"rest":false})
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
   if _land { free(_land) _land=0 }
   if _buffer { free(_buffer) }
   _buffer=0 _used=0
}

;; Breakable walls: a plaster skin on both faces of an aggregate core with
;; steel in it. They stop rounds and bodies while they stand. The first hit
;; fixes the cells the panel will come apart into, small around the hit and
;; larger away from it (_cells). All of the damage is geometry: a round
;; cuts a crater, cracks are grooves between cells, a harder hit throws the
;; skin off a cell and bares the core, and one hit hard enough falls out
;; and leaves an opening rounds pass through. At zero health the rest comes
;; down. A wall is rebuilt after REBUILD seconds once the player is clear.
def f64 REBUILD=20.0
def f64 WALL_HP=100.0

;; What one cell takes before it falls out of a standing wall.
def f64 CELL_HP=40.0

;; What throws the plaster off it, and how thick the plaster is.
def f64 SKIN_HP=17.0
def f64 SKIN=0.016

;; [x, z, width, height, normal along x]: one across the end of the
;; close-quarters lane, in front of its last target (design._firing).
def f64 WALL_DEPTH=0.16
mut list _wall_spots=[[52.5,31.5,3.9,2.3,true],[66.2,-5.8,3.4,2.3,false]]

fn walls(dict d,ptr q,ptr tree) list {
   "The breakable walls, created on first use."
   if d.contains("walls") { return d["walls"] }
   ;; In the training wing: lab only.
   if !island.halls() { d["walls"]=[] return [] }
   mut list out=[]
   ;; Film the range encounter at the foot of the climbing lane. Use the
   ;; ordinary fracture, collision and rebuild path, isolated to this take.
   def bool course=cmn.env_truthy("NY_TAS_COURSE") && cmn.env_trim("NY_TAS").len>0
   def list spots=course ? _wall_spots+[[0.0,plan.DRILL_Z-61.0,4.6,2.3,false]] : _wall_spots
   for i in range(spots.len) {
      def list o=spots[i]
      def f64 x=float(o[0]),z=float(o[1]),h=float(o[3])
      mut f64 floor=0.0
      def f64 top=3.0
      if tree && cast.sphere(q,tree,x,top,z,0.0,-6.0,0.0,0.05) { floor=top-6.0*cast.fraction(q)-0.05 }
      def normal=bool(o[4]) ? [1.0,0.0,0.0] : [0.0,0.0,1.0]
      def right=bool(o[4]) ? [0.0,0.0,1.0] : [1.0,0.0,0.0]
      out=out.append({"c":[x,floor+h*0.5,z],"r":right,"u":[0.0,1.0,0.0],"n":normal,"w":float(o[2]),"h":h,
            "t":WALL_DEPTH,"floor":floor,"pool":[],"hp":WALL_HP,"broken":0.0,"hits":[],"shards":[],"cells":[],"rev":0,"born":0.0})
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
      def f64 s0=vec.vdot(at,wall["r"]),t0=vec.vdot(at,wall["u"])
      if abs(s0)>float(wall["w"])*0.5 || abs(t0)>float(wall["h"])*0.5 { continue }
      def int cell=_cell_at(wall,s0,t0)
      if cell>=0 && wall["cells"][cell]["out"] { continue }
      best=i reach=t normal=vec.vscale(n,side)
   }
   [best,reach,normal]
}

fn _cell_at(dict wall,f64 s0,f64 t0) int {
   "The cell of a cracked wall under a point: the one whose seed is nearest. -1 while the wall is whole."
   def list cells=wall["cells"]
   mut int best= -1
   mut f64 near=1.0e9
   for i in range(cells.len) {
      def q=cells[i]["seed"]
      def f64 ds=float(q[0])-s0,dt=float(q[1])-t0
      if ds*ds+dt*dt<near { near=ds*ds+dt*dt best=i }
   }
   best
}

fn _halve(list poly,f64 px,f64 py,f64 nx,f64 ny) list {
   "The part of a convex polygon behind the line through p with normal n."
   mut list out=[]
   for i in range(poly.len) {
      def a=poly[i],b=poly[(i+1)%poly.len]
      def f64 da=(float(a[0])-px)*nx+(float(a[1])-py)*ny,db=(float(b[0])-px)*nx+(float(b[1])-py)*ny
      if da<=0.0 { out=out.append(a) }
      if (da<=0.0)!=(db<=0.0) {
         def f64 k=da/(da-db)
         out=out.append([float(a[0])+(float(b[0])-float(a[0]))*k,float(a[1])+(float(b[1])-float(a[1]))*k])
      }
   }
   out
}

fn _cells(f64 hw,f64 hh,f64 s0,f64 t0) list {
   "Cuts a panel into the cells nearest to scattered seeds, dense around (s0, t0): what concrete breaks into, with no spokes or rings."
   mut list seeds=[]
   for ring in [[0.075,4],[0.20,6],[0.38,8]] {
      def f64 turn=_rand()*6.283185307,r=float(ring[0])
      def int n=int(ring[1])
      for k in range(n) {
         def f64 a=turn+6.283185307*(float(k)+0.5*(_rand()-0.5))/float(n),d=r*(0.78+0.44*_rand())
         def f64 s=s0+d*cos(a),t=t0+d*sin(a)
         if abs(s)<hw-0.02 && abs(t)<hh-0.02 { seeds=seeds.append([s,t]) }
      }
   }
   def int cols=int(high(1.0,2.0*hw/0.40)),rows=int(high(1.0,2.0*hh/0.34))
   for j in range(rows) {
      for i in range(cols) {
         ;; Staggered like courses, then thrown about.
         def f64 shift=j%2==0 ? 0.25 : -0.25
         def f64 s=((float(i)+0.5+shift+0.62*(_rand()-0.5))/float(cols)*2.0-1.0)*hw
         def f64 t=((float(j)+0.5+0.62*(_rand()-0.5))/float(rows)*2.0-1.0)*hh
         if abs(s)>=hw-0.01 { continue }
         def f64 ds=s-s0,dt=t-t0
         if ds*ds+dt*dt>0.52*0.52 { seeds=seeds.append([s,t]) }
      }
   }
   mut list out=[]
   for i in range(seeds.len) {
      def p=seeds[i]
      mut list poly=[[-hw,-hh],[hw,-hh],[hw,hh],[-hw,hh]]
      mut f64 far2=1e9
      for j in range(seeds.len) {
         if i==j || poly.len<3 { continue }
         def o=seeds[j]
         def f64 nx=float(o[0])-float(p[0]),ny=float(o[1])-float(p[1])
         ;; Too far to cut what is left of the cell.
         if nx*nx+ny*ny>4.0*far2 { continue }
         poly=_halve(poly,(float(p[0])+float(o[0]))*0.5,(float(p[1])+float(o[1]))*0.5,nx,ny)
         far2=0.0
         for q in poly { def f64 qx=float(q[0])-float(p[0]),qy=float(q[1])-float(p[1]) far2=high(far2,qx*qx+qy*qy) }
      }
      if poly.len<3 { continue }
      ;; Break every inner edge a third and two thirds along, by the same
      ;; amount from both of its cells: no straight cuts.
      ;; Two Voronoi cells share a load-bearing edge when the edge
      ;; midpoint is equidistant from their seeds. A corner is not a bond.
      mut list rough=[],bonds=[],rim=[]
      mut bool foot=false
      for k in range(poly.len) {
         def a=poly[k],b=poly[(k+1)%poly.len]
         rough=rough.append(a)
         def f64 ds=float(b[0])-float(a[0]),dt=float(b[1])-float(a[1]),ms=(float(a[0])+float(b[0]))*0.5,mt=(float(a[1])+float(b[1]))*0.5
         if mt<=0.00001-hh { foot=true }
         ;; Remember the actual perimeter segments before subdividing the
         ;; internal cracks. A first hit replaces the entire solid box.
         if abs(ms)>=hw-0.00001 || abs(mt)>=hh-0.00001 { rim=rim.append(rough.len-1) }
         if ds*ds+dt*dt>0.000001 && abs(ms)<hw-0.00001 && abs(mt)<hh-0.00001 {
            def f64 ax=ms-float(p[0]),ay=mt-float(p[1])
            for j in range(seeds.len) {
               if j==i { continue }
               def f64 bx=ms-float(seeds[j][0]),by=mt-float(seeds[j][1])
               if abs(ax*ax+ay*ay-bx*bx-by*by)<0.0000001 { bonds=bonds.append(j) break }
            }
         }
         if ds*ds+dt*dt<0.0025 || abs(ms)>hw-0.001 || abs(mt)>hh-0.001 { continue }
         def f64 way=ds+0.37*dt>=0.0 ? 1.0 : -1.0,near=0.13*sin(ms*91.0+mt*57.0),far=0.13*sin(ms*47.0-mt*83.0)
         ;; `near` belongs to the end the edge starts from when way is 1.
         def f64 first=way*(way>0.0 ? near : far),second=way*(way>0.0 ? far : near)
         rough=rough.append([float(a[0])+ds*0.34-dt*first,float(a[1])+dt*0.34+ds*first]).append([float(a[0])+ds*0.66-dt*second,float(a[1])+dt*0.66+ds*second])
      }
      mut f64 cs=0.0,ct=0.0
      for q in rough { cs+=float(q[0]) ct+=float(q[1]) }
      cs/=float(rough.len) ct/=float(rough.len)
      out=out.append({"seed":p,"rim":rim,"site":i,"bonds":bonds,"foot":foot,"poly":rough,"mid":[cs,ct],"harm":0.0,"out":false,"skin":[true,true],"hole":[[],[]],"gap":0.0,"gaps":[],"push":0.0,"id":out.len,"rev":0})
   }
   out
}

;; How far the hits have opened each corner of each cell. The width comes
;; from the corner's place in the wall, so the cells that share a corner
;; agree on it, and it falls to nothing here and there: cracks taper, fork
;; and stop instead of drawing every cell's outline.
fn _crack(dict wall) {
   def f64 weak=1.0-high(0.0,float(wall["hp"]))/WALL_HP
   for cell in wall["cells"] {
      if cell["out"] { continue }
      mut list gaps=[]
      mut f64 total=0.0,wide=0.0
      for q in cell["poly"] {
         def f64 s=float(q[0]),t=float(q[1])
         mut f64 open=0.0
         for h in wall["hits"] {
            def f64 ds=s-float(h[0]),dt=t-float(h[1]),reach=0.30+0.007*float(h[2])+0.9*weak*weak
            open=high(open,1.0-sqrt(ds*ds+dt*dt)/reach)
         }
         def f64 grip=0.5+0.28*sin(s*17.0+t*11.0+1.3)+0.22*sin(s*31.0-t*27.0)
         mut f64 g=0.0115*(1.15*open-0.78*grip)
         if g<0.0010 { g=0.0 }
         g=low(g,0.0085)
         gaps=gaps.append(g) total+=g wide=high(wide,open)
      }
      if abs(total-float(cell["gap"]))<0.0008 { continue }
      cell["gap"]=total cell["gaps"]=gaps
      cell["push"]=wide>0.72 ? 0.006*sin(float(cell["id"])*2.3) : 0.0
      cell["rev"]=int(cell["rev"])+1
   }
}

;; ---- one cell as a solid: x and y in the wall's plane from (cs, ct), z
;; through it. `side` 0 is the face along the wall's normal.
fn _grain(int id,int k) f64 {
   "0..1, fixed for a cell and an index."
   def f64 q=sin(float(id)*12.9898+float(k)*78.233)*43758.5453
   abs(q-float(int(q)))
}

fn _face(dict cell,int side,f64 cs,f64 ct,f64 ht) {
   def list poly=cell["poly"],mid=cell["mid"],hole=cell["hole"][side]
   def list gaps=cell["gaps"]
   def int n=poly.len,id=int(cell["id"])*7+side
   def f64 f=side==0 ? 1.0 : -1.0,lift=float(cell["push"])
   def f64 mx=float(mid[0])-cs,my=float(mid[1])-ct,top=f*(ht-abs(lift)),base=f*(ht-SKIN)
   def bool skin=cell["skin"][side]
   def int plaster=solid.pack([0.80,0.77,0.71,1.0]),edge=solid.pack([0.74,0.71,0.65,1.0])
   ;; The hub: a crater when a round went in, else the middle.
   def bool cut=hole.len>0
   def f64 hx=cut ? float(hole[0])-cs : mx,hy=cut ? float(hole[1])-ct : my,rad=cut ? float(hole[2]) : 0.0
   for k in range(n) {
      def a=poly[k],b=poly[(k+1)%n]
      def f64 ax=float(a[0])-cs,ay=float(a[1])-ct,bx=float(b[0])-cs,by=float(b[1])-ct
      def f64 la=high(0.001,sqrt((ax-mx)*(ax-mx)+(ay-my)*(ay-my))),lb=high(0.001,sqrt((bx-mx)*(bx-mx)+(by-my)*(by-my)))
      def f64 wa=gaps.len>0 ? float(gaps[k]) : 0.0,wb=gaps.len>0 ? float(gaps[(k+1)%n]) : 0.0
      def f64 ga=high(0.5,1.0-wa/la),gb=high(0.5,1.0-wb/lb)
      def f64 px=mx+(ax-mx)*ga,py=my+(ay-my)*ga,qx=mx+(bx-mx)*gb,qy=my+(by-my)*gb
      if !skin {
         ;; Bare core: a broken, faceted surface that dips to the middle.
         def f64 da=base-f*(0.004+0.014*_grain(id,k)),db=base-f*(0.004+0.014*_grain(id,(k+1)%n))
         def f64 ux=hx+(ax-hx)*0.52,uy=hy+(ay-hy)*0.52,vx=hx+(bx-hx)*0.52,vy=hy+(by-hy)*0.52
         def f64 du=base-f*(0.006+0.026*_grain(id,k+31)),dv=base-f*(0.006+0.026*_grain(id,(k+1)%n+31))
         def f64 t0=0.84+0.26*_grain(id,k+60),t1=0.76+0.26*_grain(id,k+90)
         solid.quad3(ax,ay,da,bx,by,db,vx,vy,dv,ux,uy,du,0.0,0.0,f,solid.pack([0.50*t0,0.475*t0,0.44*t0,1.0]),5,0.97)
         if !cut { solid.tri3(ux,uy,du,vx,vy,dv,hx,hy,base-f*0.020,0.0,0.0,f,solid.pack([0.50*t1,0.475*t1,0.44*t1,1.0]),5,0.97) continue }
         ;; A round went in here: the core funnels into its bore.
         def f64 pu=high(0.001,sqrt((ux-hx)*(ux-hx)+(uy-hy)*(uy-hy))),pv=high(0.001,sqrt((vx-hx)*(vx-hx)+(vy-hy)*(vy-hy)))
         def f64 bu=low(0.6,0.013/pu),bv=low(0.6,0.013/pv)
         def f64 sx=hx+(ux-hx)*bu,sy=hy+(uy-hy)*bu,tx=hx+(vx-hx)*bv,ty=hy+(vy-hy)*bv
         solid.quad3(ux,uy,du,vx,vy,dv,tx,ty,base-f*0.040,sx,sy,base-f*0.040,0.0,0.0,f,solid.pack([0.44*t1,0.41*t1,0.375*t1,1.0]),5,0.97)
         solid.tri3(sx,sy,base-f*0.040,tx,ty,base-f*0.040,hx,hy,base-f*0.075,0.0,0.0,f,solid.pack([0.06,0.055,0.05,1.0]),7,0.98)
         continue
      }
      if gaps.len>0 {
         ;; The skin's edge, down into the crack, and the dark at its foot.
         solid.quad3(px,py,top,qx,qy,top,mx+(bx-mx)*(0.5+0.5*gb),my+(by-my)*(0.5+0.5*gb),base,mx+(ax-mx)*(0.5+0.5*ga),my+(ay-my)*(0.5+0.5*ga),base,
            (ax+bx)*0.5-mx,(ay+by)*0.5-my,f*0.3,solid.pack([0.42,0.40,0.37,1.0]),5,0.95)
         if wa+wb>0.0 { solid.quad3(ax,ay,base-f*0.004,bx,by,base-f*0.004,mx+(bx-mx)*(gb*0.98),my+(by-my)*(gb*0.98),base-f*0.004,mx+(ax-mx)*(ga*0.98),my+(ay-my)*(ga*0.98),base-f*0.004,
               0.0,0.0,f,solid.pack([0.13,0.12,0.115,1.0]),7,0.98) }
      }
      if !cut { solid.tri3(hx,hy,top,px,py,top,qx,qy,top,0.0,0.0,f,plaster,5,0.90) continue }
      ;; Crater: the plaster up to a torn rim, its broken thickness, a cone
      ;; into the core and the bore. Corners follow the outline's own.
      def f64 ea=high(0.001,sqrt((px-hx)*(px-hx)+(py-hy)*(py-hy))),eb=high(0.001,sqrt((qx-hx)*(qx-hx)+(qy-hy)*(qy-hy)))
      for step in range(2) {
         def f64 s0=0.5*float(step),s1=s0+0.5
         def f64 sx=px+(qx-px)*s0,sy=py+(qy-py)*s0,tx=px+(qx-px)*s1,ty=py+(qy-py)*s1
         def f64 ls=high(0.001,sqrt((sx-hx)*(sx-hx)+(sy-hy)*(sy-hy))),lt=high(0.001,sqrt((tx-hx)*(tx-hx)+(ty-hy)*(ty-hy)))
         def int i0=2*k+step,i1=(2*k+step+1)%(2*n)
         def f64 ra=low(ls*0.80,rad*(0.72+0.62*_grain(id,i0+7))),rb=low(lt*0.80,rad*(0.72+0.62*_grain(id,i1+7)))
         def f64 cx=(sx-hx)/ls,cy=(sy-hy)/ls,ex=(tx-hx)/lt,ey=(ty-hy)/lt
         solid.quad3(sx,sy,top,tx,ty,top,hx+ex*rb,hy+ey*rb,top,hx+cx*ra,hy+cy*ra,top,0.0,0.0,f,plaster,5,0.90)
         solid.quad3(hx+cx*ra,hy+cy*ra,top,hx+ex*rb,hy+ey*rb,top,hx+ex*rb*0.72,hy+ey*rb*0.72,base,hx+cx*ra*0.72,hy+cy*ra*0.72,base,
            -(cx+ex),-(cy+ey),f*0.6,edge,5,0.92)
         def f64 tone=0.80+0.35*_grain(id,i0+40),br=rad*0.24
         solid.quad3(hx+cx*ra*0.72,hy+cy*ra*0.72,base,hx+ex*rb*0.72,hy+ey*rb*0.72,base,hx+ex*br,hy+ey*br,base-f*0.018,hx+cx*br,hy+cy*br,base-f*0.018,
            -(cx+ex),-(cy+ey),f,solid.pack([0.46*tone,0.43*tone,0.40*tone,1.0]),5,0.96)
         solid.quad3(hx+cx*br,hy+cy*br,base-f*0.018,hx+ex*br,hy+ey*br,base-f*0.018,hx+ex*br*0.8,hy+ey*br*0.8,base-f*0.055,hx+cx*br*0.8,hy+cy*br*0.8,base-f*0.055,
            -(cx+ex),-(cy+ey),f*0.2,solid.pack([0.08,0.075,0.07,1.0]),7,0.98)
         solid.tri3(hx,hy,base-f*0.055,hx+cx*br*0.8,hy+cy*br*0.8,base-f*0.055,hx+ex*br*0.8,hy+ey*br*0.8,base-f*0.055,0.0,0.0,f,solid.pack([0.03,0.03,0.03,1.0]),7,0.98)
      }
   }
}

;; The broken edge of a cell: plaster at both faces, and between them the
;; core, torn in and out so no edge is a clean cut.
fn _break(dict cell,f64 cs,f64 ct,f64 ht) {
   def list poly=cell["poly"],mid=cell["mid"]
   def int n=poly.len,id=int(cell["id"])
   def f64 mx=float(mid[0])-cs,my=float(mid[1])-ct,inner=ht-SKIN
   def int skin=solid.pack([0.74,0.71,0.65,1.0])
   for k in range(n) {
      def int k1=(k+1)%n
      def a=poly[k],b=poly[k1]
      def f64 ax=float(a[0])-cs,ay=float(a[1])-ct,bx=float(b[0])-cs,by=float(b[1])-ct,ox=(ax+bx)*0.5-mx,oy=(ay+by)*0.5-my
      ;; Two rings inside the core, each corner drawn in by its own amount.
      def f64 a1=0.985-0.13*_grain(id,k+11),a2=0.985-0.13*_grain(id,k+23),b1=0.985-0.13*_grain(id,k1+11),b2=0.985-0.13*_grain(id,k1+23),z=inner*0.36
      def f64 t0=0.84+0.30*_grain(id,k+71),t1=0.78+0.30*_grain(id,k+83),t2=0.84+0.30*_grain(id,k+97)
      for q in range(2) {
         def f64 f=q==0 ? 1.0 : -1.0
         if cell["skin"][q] { solid.quad3(ax,ay,f*ht,bx,by,f*ht,bx,by,f*inner,ax,ay,f*inner,ox,oy,0.0,skin,5,0.92) }
      }
      solid.quad3(ax,ay,inner,bx,by,inner,mx+(bx-mx)*b1,my+(by-my)*b1,z,mx+(ax-mx)*a1,my+(ay-my)*a1,z,ox,oy,0.0,solid.pack([0.49*t0,0.465*t0,0.43*t0,1.0]),5,0.97)
      solid.quad3(mx+(ax-mx)*a1,my+(ay-my)*a1,z,mx+(bx-mx)*b1,my+(by-my)*b1,z,mx+(bx-mx)*b2,my+(by-my)*b2,-z,mx+(ax-mx)*a2,my+(ay-my)*a2,-z,ox,oy,0.0,solid.pack([0.49*t1,0.465*t1,0.43*t1,1.0]),5,0.97)
      solid.quad3(mx+(ax-mx)*a2,my+(ay-my)*a2,-z,mx+(bx-mx)*b2,my+(by-my)*b2,-z,bx,by,-inner,ax,ay,-inner,ox,oy,0.0,solid.pack([0.49*t2,0.465*t2,0.43*t2,1.0]),5,0.97)
   }
}

;; Plaster thrown off a cell: a thin plate that falls like the chunks do.
fn _shed(dict wall,dict cell,int side,list at,f64 power) {
   if !cell["skin"][side] { return }
   cell["skin"][side]=false
   cell["rev"]=int(cell["rev"])+1
   def f64 f=side==0 ? 1.0 : -1.0
   def n=wall["n"],mid=cell["mid"]
   def face=vec.vmad(vec.vadd(wall["c"],vec.vadd(vec.vscale(wall["r"],float(mid[0])),vec.vscale(wall["u"],float(mid[1])))),n,f*(float(wall["t"])*0.5+0.02))
   _puff(face,vec.vscale(n,f),5,7)
   ;; Flakes about the middle, off towards the shooter; the rest is dust.
   for k in range(3) {
      if _rand()<0.4 { continue }
      def list poly=cell["poly"]
      def int m=poly.len,k0=k*m/3,k1=(k+1)*m/3
      mut list part=[[float(mid[0]),float(mid[1])]]
      for q in k0..k1 { part=part.append(poly[q%m]) }
      _loosen(wall,part,face,vec.vscale(n,f*power*(0.6+0.5*_rand())),SKIN*0.5,-1,{})
   }
}

fn _puff(list p,list n,int dust,int chips) {
   _=effects.burst("dust",p,n,dust,[0.74,0.71,0.66,0.40],1.1,1.1,0.055,1.0,4.0)
   _=effects.burst("chip",p,n,chips,[0.58,0.55,0.51,1.0],2.6,1.5,0.009,1.1)
}

fn _drop(dict wall,dict cell,list at,list dir,f64 power) {
   "Turns a cell into a falling chunk, thrown by the hit in proportion to how near it was."
   if cell["out"] { return }
   cell["out"]=true
   def f64 ht=float(wall["t"])*0.5
   def f64 along=vec.vdot(dir,wall["n"])>=0.0 ? 1.0 : -1.0
   def mid=cell["mid"]
   def p=vec.vadd(wall["c"],vec.vadd(vec.vscale(wall["r"],float(mid[0])),vec.vscale(wall["u"],float(mid[1]))))
   def out=vec.vsub(p,at)
   def f64 dist=sqrt(vec.vdot(out,out)),kick=power*exp(-dist*3.0)
   mut list vel=vec.vscale(wall["n"],along*(0.18+kick)*(0.7+0.6*_rand()))
   if dist>0.001 { vel=vec.vadd(vel,vec.vscale(out,(0.30*kick+0.10*_rand())/dist)) }
   _split(wall,cell,at,vel,ht,0)
   if dist<0.7 { _puff(vec.vmad(p,wall["n"],-along*ht),vec.vscale(wall["n"],-along),3,5) }
}

fn _split(dict wall,dict cell,list at,list vel,f64 ht,int depth) {
   "Breaks a falling cell across until its pieces are a hand or two wide; some lose their plaster on the way."
   def list poly=cell["poly"],mid=cell["mid"]
   mut f64 size=0.0
   for q in poly { size=high(size,sqrt((float(q[0])-float(mid[0]))*(float(q[0])-float(mid[0]))+(float(q[1])-float(mid[1]))*(float(q[1])-float(mid[1])))) }
   if depth<2 && size>0.17+0.13*_rand() {
      def f64 a=6.283185307*_rand(),nx=cos(a),ny=sin(a),off=0.35*size*(_rand()-0.5)
      def f64 px=float(mid[0])+nx*off,py=float(mid[1])+ny*off
      def list one=_halve(poly,px,py,nx,ny),two=_halve(poly,px,py,-nx,-ny)
      if one.len>=3 && two.len>=3 {
         for part in [one,two] {
            mut f64 cs=0.0,ct=0.0
            for q in part { cs+=float(q[0]) ct+=float(q[1]) }
            def dict piece={"poly":part,"mid":[cs/float(part.len),ct/float(part.len)],"skin":[cell["skin"][0],cell["skin"][1]],"hole":[[],[]],"gap":0.0,"gaps":[],"push":0.0,"id":int(cell["id"])+37*depth+int(900.0*_rand())}
            _split(wall,piece,at,vec.vadd(vel,[0.25*(_rand()-0.5),0.12*_rand(),0.25*(_rand()-0.5)]),ht,depth+1)
         }
         return
      }
   }
   for side in range(2) { if _rand()<0.38 { cell["skin"][side]=false cell["hole"][side]=[] } }
   _loosen(wall,poly,at,vel,ht,int(cell["id"]),cell)
}

fn _loosen(dict wall,list poly,list at,list vel,f64 ht,int id,dict cell) {
   "Adds a falling piece with this outline; `cell` carries its craters and bared core along."
   def n=wall["n"],r=wall["r"],u=wall["u"]
   mut f64 ms=0.0,mt=0.0,twice=0.0
   for j in range(poly.len) {
      def a=poly[j],b=poly[(j+1)%poly.len]
      def f64 cross=float(a[0])*float(b[1])-float(a[1])*float(b[0])
      twice+=cross ms+=(float(a[0])+float(b[0]))*cross mt+=(float(a[1])+float(b[1]))*cross
   }
   if twice<0.000008 { return }
   ms/=3.0*twice mt/=3.0*twice
   mut list local=[]
   mut f64 size=0.0
   for q in poly {
      def f64 ls=float(q[0])-ms,lt=float(q[1])-mt
      size=high(size,sqrt(ls*ls+lt*lt)) local=local.append([ls,lt])
   }
   mut list p=vec.vadd(wall["c"],vec.vadd(vec.vscale(r,ms),vec.vscale(u,mt)))
   if id<0 { p=vec.vmad(p,n,vec.vdot(vec.vsub(at,p),n)) }
   def f64 pace=sqrt(vec.vdot(vel,vel))
   def axis=vec.vunit([_rand()-0.5,_rand()-0.5,_rand()-0.5])
   wall["moving"]=true wall["steps"]=int(wall.get("steps",0))+1
   def list pool=wall["pool"]
   def chunk=pool.len>0 ? pool[pool.len-1] : {"at":[0.0,0.0],"q":[0.0,0.0,0.0,1.0],"v":[0.0,0.0,0.0]}
   if pool.len>0 { _=recycle.pop(pool) }
   chunk["p"]=p chunk["axis"]=axis
   def velocity=chunk["v"],rotation=chunk["q"],centre=chunk["at"]
   velocity[0]=float(vel[0])+0.16*(_rand()-0.5) velocity[1]=vel[1] velocity[2]=float(vel[2])+0.16*(_rand()-0.5)
   rotation[0]=0.0 rotation[1]=0.0 rotation[2]=0.0 rotation[3]=1.0
   centre[0]=ms centre[1]=mt
   chunk["spin"]=(1.0+3.0*pace)*(0.5+_rand())/(1.0+2.5*size)
   chunk["local"]=local chunk["size"]=size chunk["rest"]=false chunk["ht"]=ht chunk["cell"]=cell chunk["made"]=false
   wall["shards"]=wall["shards"].append(chunk)
}

fn _collapse(dict wall,list at,list dir) bool {
   ;; Flood from the sill once per damaging shot. Site numbers survive
   ;; degenerate polygons omitted during clipping.
   def cells=wall["cells"]
   mut queue=[]
   def sites={}
   for cell in cells {
      if cell["out"] { continue }
      sites[cell["site"]]=cell
      cell["supported"]=cell["foot"]
      if cell["foot"] { queue=queue.append(cell) }
   }
   mut int head=0
   while head<queue.len {
      for site in queue[head]["bonds"] {
         ;; A bond may still point to a missing or detached cell.
         def next=sites.get(site,0)
         if !is_dict(next) { continue }
         if !next["supported"] { next["supported"]=true queue=queue.append(next) }
      }
      head+=1
   }
   for cell in cells {
      if !cell["out"] && !cell["supported"] { _drop(wall,cell,at,dir,0.5) }
   }
   queue.len==0
}

fn wall_damage(dict d,int i,list at,list dir,f64 harm) bool {
   "Damages wall `i` at `at`; returns true when it breaks."
   def list all=d.get("walls",[])
   if i<0 || i>=all.len || harm<=0.0 { return false }
   def wall=all[i]
   if float(wall["broken"])>0.0 { return false }
   def rel=vec.vsub(at,wall["c"])
   def f64 hw=float(wall["w"])*0.5,hh=float(wall["h"])*0.5
   def f64 s0=low(hw,high(-hw,vec.vdot(rel,wall["r"]))),t0=low(hh,high(-hh,vec.vdot(rel,wall["u"])))
   if wall["cells"].len==0 { wall["cells"]=_cells(hw,hh,s0,t0) wall["born"]=_rand() }
   def int side=vec.vdot(dir,wall["n"])<=0.0 ? 0 : 1
   if wall["hits"].len<24 { wall["hits"]=wall["hits"].append([s0,t0,harm]) }
   wall["hp"]=float(wall["hp"])-harm
   wall["rev"]=int(wall["rev"])+1
   if cmn.env_truthy("NY_GLASS_TRACE") { print("[wall] hit",i,"harm",harm,"hp",wall["hp"]) }
   def bool down=float(wall["hp"])<=0.0
   def int struck=_cell_at(wall,s0,t0)
   for k in range(wall["cells"].len) {
      def cell=wall["cells"][k]
      if cell["out"] { continue }
      if k==struck { cell["harm"]=float(cell["harm"])+harm }
      ;; Small neighbours loosen with it.
      else {
         def f64 ds=float(cell["seed"][0])-s0,dt=float(cell["seed"][1])-t0,near=1.0-sqrt(ds*ds+dt*dt)/0.26
         if near>0.0 { cell["harm"]=float(cell["harm"])+harm*0.8*near }
      }
      if down || float(cell["harm"])>=CELL_HP { _drop(wall,cell,at,dir,down ? 2.0+0.016*harm : 1.6) continue }
      if k==struck && cell["hole"][side].len==0 { cell["hole"][side]=[s0,t0,0.040+0.0018*harm] cell["rev"]=int(cell["rev"])+1 }
      ;; The plaster round a hit comes away in one ragged patch.
      def f64 ms=float(cell["mid"][0])-s0,mt=float(cell["mid"][1])-t0,bare=0.055+0.0030*harm
      if float(cell["harm"])>=SKIN_HP || ms*ms+mt*mt<bare*bare { _shed(wall,cell,side,at,0.9) }
   }
   if !down && !_collapse(wall,at,dir) { _crack(wall) return false }
   ;; A low curtain of powder marks the collapse along the sill.
   for j in range(7) {
      def f64 offset=(float(j)-3.0)*hw/3.5
      def foot=vec.vmad(vec.vmad(wall["c"],wall["r"],offset),wall["u"],0.09-hh)
      _=effects.burst("dust",foot,[0.0,1.0,0.0],3,[0.70,0.67,0.61,0.34],0.65+0.55*_rand(),1.35,0.085,1.35,4.2)
   }
   wall["broken"]=REBUILD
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
         elif left<=0.0 {
            ;; Keep the small mutable records. Discard polygon and settlement
            ;; references so the pool never retains an old fracture graph.
            for chunk in wall["shards"] {
               if wall["pool"].len>=256 { break }
               if chunk.contains("settle") { chunk.remove("settle") }
               chunk.remove("local") chunk.remove("cell")
               wall["pool"]=wall["pool"].append(chunk)
            }
            wall["broken"]=0.0 wall["hp"]=WALL_HP wall["hits"]=[] wall["shards"]=[] wall["cells"]=[] wall["rev"]=int(wall["rev"])+1
         }
         else { wall["broken"]=left }
         _fall(wall,b,q,tree,dt)
         continue
      }
      if wall["shards"].len>0 { _fall(wall,b,q,tree,dt) }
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
   def f64 ht=float(s["ht"])
   def f64 thick=abs(float(nn[1]))*ht
   mut f64 low_y=0.0
   for l in s["local"] {
      def f64 y=float(rr[1])*float(l[0])+float(uu[1])*float(l[1])-thick
      if y<low_y { low_y=y }
   }
   low_y
}

;; What lies on the floor of the wall being ticked, as x, z, top, size.
;; Plain floats: with a couple of hundred pieces in the air every one of them
;; asks what is under it, each step.
def int LANDED=512
mut ptr _land=0
mut int _landed=0
mut f64 _land_top=0.0

fn _lay(f64 x,f64 z,f64 top,f64 size) {
   if !_land { _land=malloc(LANDED*4*8) }
   if !_land || _landed>=LANDED { return }
   def int o=_landed*4
   write_f(_land,o,x) write_f(_land,o+1,z) write_f(_land,o+2,top) write_f(_land,o+3,size)
   _landed+=1
   _land_top=high(_land_top,top)
}

fn _support(f64 floor,f64 size,f64 x,f64 z) f64 {
   "What a chunk of this size at x, z lands on: the floor, or the top of a chunk lying (or about to lie) under it."
   mut f64 top=floor
   for i in range(_landed) {
      def int o=i*4
      def f64 dx=x-read_f(_land,o),dz=z-read_f(_land,o+1),reach=0.38*(size+read_f(_land,o+3))
      if dx*dx+dz*dz<reach*reach { top=high(top,read_f(_land,o+2)) }
   }
   top
}

fn _fall(dict pane,dict b,ptr q,ptr tree,f64 dt) {
   def f64 bx=float(b.get("x",0.0)),bz=float(b.get("z",0.0)),feet=float(b.get("y",0.0))-0.18
   def f64 bvx=float(b.get("vx",0.0)),bvz=float(b.get("vz",0.0))
   def f64 floor=float(pane["floor"]),speed=sqrt(bvx*bvx+bvz*bvz)
   ;; Chunks still toppling count where they will lie.
   _landed=0 _land_top=floor
   for o in pane["shards"] {
      if o.contains("settle") { def set=o["settle"] _lay(float(set[5][0]),float(set[5][1]),float(set[4])+float(o["ht"]),float(o["size"])) }
      elif o["rest"] { _lay(float(o["p"][0]),float(o["p"][2]),float(o["p"][1])+float(o["ht"]),float(o["size"])) }
   }
   if _landed==pane["shards"].len && speed<=0.6 && !bool(pane.get("moving",true)) { return }
   mut bool moving=false
   for s in pane["shards"] {
      def f64 ht=float(s["ht"])
      if !s["rest"] { moving=true }
      if s["rest"] {
         if speed<=0.6 { continue }
         ;; Kicked: a walker moving through a chunk low enough to trip on.
         def p=s["p"]
         def f64 dx=float(p[0])-bx,dz=float(p[2])-bz
         def f64 reach=float(s["size"])*0.6+0.2
         def f64 sp=speed
         if dx*dx+dz*dz<reach*reach && float(p[1])<feet+0.35 && float(p[1])>feet-0.3 {
            def f64 dl=high(sqrt(dx*dx+dz*dz),0.05)
            s["v"]=[dx/dl*0.5*sp+bvx*0.3,0.6+0.25*sp,dz/dl*0.5*sp+bvz*0.3]
            s["spin"]=2.0+2.0*sp
            s["axis"]=vec.vunit([_rand()-0.5,_rand()-0.5,_rand()-0.5])
            s["rest"]=false moving=true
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
      def f64 size=float(s["size"])
      ;; Well above everything that lies there: only fall.
      if float(p[1])-size-ht>_land_top { s["v"]=vel s["p"]=p continue }
      def f64 ground=_support(floor,size,float(p[0]),float(p[2]))
      def f64 bottom=float(p[1])+_low(pane,s)
      if bottom<ground {
         ;; Lift the corner out of what it hit.
         p=[float(p[0]),float(p[1])+(ground-bottom),float(p[2])]
         if abs(float(vel[1]))>1.5 {
            vel=[float(vel[0])*0.3,abs(float(vel[1]))*0.15,float(vel[2])*0.3]
            s["spin"]=float(s["spin"])*0.3
         } else {
            def facing=qrotate(s["q"],pane["n"])
            ;; Rubble lies at an angle, small pieces more than slabs.
            def f64 lean=0.075/high(0.12,float(s["size"]))
            def flat=vec.vunit([lean*(_rand()-0.5),float(facing[1])>=0.0 ? 1.0 : -1.0,lean*(_rand()-0.5)])
            ;; On another chunk it slides off towards the lowest spot within
            ;; 0.45 m, so the rubble spreads instead of stacking into a tower.
            mut f64 tx=float(p[0]),tz=float(p[2]),best=ground
            if ground>float(pane["floor"])+0.01 {
               def f64 turn=_rand()*6.283185307
               for step in range(3) {
                  def f64 ring=0.15*float(step+1)
                  for k in range(8) {
                     def f64 a=turn+0.785398163*float(k)
                     def f64 cx=float(p[0])+ring*cos(a),cz=float(p[2])+ring*sin(a)
                     def f64 g=_support(floor,size,cx,cz)
                     if g>=best-0.01 { continue }
                     if tree && cast.ray(q,tree,float(p[0]),float(p[1]),float(p[2]),cx-float(p[0]),0.0,cz-float(p[2])) { continue }
                     best=g tx=cx tz=cz
                  }
               }
            }
            s["settle"]=[0.0,s["q"],qnorm(qmul(qbetween(facing,flat),s["q"])),p,best+ht,[tx,tz]]
            _lay(tx,tz,best+2.0*ht,size)
            vel=[0.0,0.0,0.0]
         }
      }
      s["v"]=vel
      s["p"]=p
   }
   pane["moving"]=moving
   if moving { pane["steps"]=int(pane.get("steps",0))+1 }
}

fn _piece(dict cell,f64 cs,f64 ct,f64 ht,bool broken) {
   _face(cell,0,cs,ct,ht)
   _face(cell,1,cs,ct,ht)
   if broken { _break(cell,cs,ct,ht) return }
   ;; Close the four outside edges even before the first cell falls out.
   ;; Only surviving cells own caps, so a breach stays open.
   def list poly=cell["poly"]
   for k in cell.get("rim",[]) {
      def a=poly[k],b=poly[(int(k)+1)%poly.len]
      def f64 x=float(a[0]),y=float(a[1]),u=float(b[0]),v=float(b[1])
      def f64 nx=abs(x-u)<0.00001 ? x : 0.0,ny=abs(y-v)<0.00001 ? y : 0.0
      def f64 front=cell["skin"][0] ? ht : ht-SKIN,back=cell["skin"][1] ? -ht : SKIN-ht
      solid.quad3(x,y,front,u,v,front,u,v,back,x,y,back,nx,ny,0.0,solid.pack([0.74,0.71,0.65,1.0]),5,0.92)
   }
}

fn _flake(list local,f64 ht) {
   "A plate of plaster: pale on its face, core dust on its back."
   def int face=solid.pack([0.82,0.79,0.73,1.0]),back=solid.pack([0.60,0.57,0.53,1.0]),edge=solid.pack([0.92,0.90,0.86,1.0])
   for k in range(local.len) {
      def a=local[k],b=local[(k+1)%local.len]
      def f64 ax=float(a[0]),ay=float(a[1]),bx=float(b[0]),by=float(b[1])
      solid.tri3(0.0,0.0,ht,ax,ay,ht,bx,by,ht,0.0,0.0,1.0,face,5,0.90)
      solid.tri3(0.0,0.0,-ht,ax,ay,-ht,bx,by,-ht,0.0,0.0,-1.0,back,5,0.96)
      solid.quad3(ax,ay,ht,bx,by,ht,bx,by,-ht,ax,ay,-ht,ax+bx,ay+by,0.0,edge,5,0.93)
   }
}

;; Steel through the core: seen where cells are gone, and as bent stubs in
;; the floor once the wall is down.
fn _steel(dict wall,bool down) {
   def c=wall["c"],r=wall["r"],u=wall["u"],rust=[0.36,0.24,0.17,1.0]
   def f64 hw=float(wall["w"])*0.5,hh=float(wall["h"])*0.5
   def int bars=int(2.0*hw/0.32)
   for i in range(bars) {
      def f64 s=(float(i)+0.5)/float(bars)*2.0*hw-hw
      def foot=vec.vadd(c,vec.vadd(vec.vscale(r,s),vec.vscale(u,-hh)))
      if !down { solid.line_material(foot,vec.vmad(foot,u,2.0*hh-0.03),rust,0.012,6,0.62) continue }
      def f64 tall=0.07+0.20*_grain(i,3),lean=0.16*(_grain(i,5)-0.5)
      def knee=vec.vmad(foot,u,tall*0.6)
      solid.line_material(foot,knee,rust,0.012,6,0.62)
      solid.line_material(knee,vec.vadd(vec.vmad(knee,u,tall*0.4),vec.vadd(vec.vscale(r,lean),vec.vscale(wall["n"],0.18*(_grain(i,9)-0.3)))),rust,0.012,6,0.62)
   }
   if down { return }
   def int rows=int(2.0*hh/0.42)
   for i in range(rows) {
      def at=vec.vmad(c,u,(float(i)+0.5)/float(rows)*2.0*hh-hh)
      solid.line_material(vec.vmad(at,r,0.03-hw),vec.vmad(at,r,hw-0.03),rust,0.010,6,0.62)
   }
}

fn _model(int i,int k,dict s) {
   "Models a piece as it breaks off; after that it is only moved."
   if s["made"] { return }
   s["made"]=true
   solid.reserve(2600)
   def int started=solid.mark()
   solid.axes([0.0,0.0,0.0],[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0])
   if s["cell"].len>0 { s["cell"]["gaps"]=[] s["cell"]["push"]=0.0 _piece(s["cell"],float(s["at"][0]),float(s["at"][1]),float(s["ht"]),true) }
   else { _flake(s["local"],float(s["ht"])) }
   solid.store("rubble"+to_str(i)+"."+to_str(k),started)
}

fn draw_walls(dict d) {
   "Draws standing walls with their damage, or the fallen pieces, through `solid`."
   def list all=d.get("walls",[])
   for i in range(all.len) {
      def wall=all[i],c=wall["c"],r=wall["r"],u=wall["u"],n=wall["n"]
      def f64 ht=float(wall["t"])*0.5
      def list cells=wall["cells"]
      def bool down=float(wall["broken"])>0.0
      if cells.len==0 { solid.box_material(c,r,u,n,float(wall["w"]),float(wall["h"]),float(wall["t"]),[0.80,0.77,0.71,1.0],5,0.90) }
      mut bool open=false
      for cell in cells { if cell["out"] { open=true } }
      if open { _steel(wall,down) }
      if !down {
         for cell in cells {
            if cell["out"] { continue }
            ;; The broken edge matters only beside an opening.
            mut bool bare=false
            if open {
               for o in cells {
                  if !o["out"] { continue }
                  def f64 ds=float(o["mid"][0])-float(cell["mid"][0]),dt=float(o["mid"][1])-float(cell["mid"][1])
                  if ds*ds+dt*dt<0.55 { bare=true break }
               }
            }
            ;; Floats: in a list the integers 2 and 5 compare equal (raw 5
            ;; is the tagged spelling of 2, rt_any_eq).
            def list key=[float(cell["rev"]),bare ? 1.5 : 0.5,float(wall["born"])]
            def str run="wall"+to_str(i)+"."+to_str(cell["id"])
            if solid.replay(run,key) { continue }
            solid.reserve(2600)
            def int started=solid.mark()
            solid.axes(c,r,u,n)
            _piece(cell,0.0,0.0,ht,bare)
            solid.keep(run,key,started)
         }
      }
      ;; Rubble in groups: one that lies still is only copied.
      def list shards=wall["shards"]
      def int groups=(shards.len+23)/24
      for g in range(groups) {
         def int last=g*24+24<shards.len ? g*24+24 : shards.len
         def list key=[float(wall["born"]),float(int(wall.get("steps",0)))+0.5,float(last)+0.5]
         def str run="rubble"+to_str(i)+"-"+to_str(g)
         if solid.replay(run,key) { continue }
         for k in range(g*24,last) { _model(i,k,shards[k]) }
         solid.reserve(11000)
         def int started=solid.mark()
         for k in range(g*24,last) {
            def s=shards[k],qq=s["q"]
            solid.place("rubble"+to_str(i)+"."+to_str(k),s["p"],qrotate(qq,r),qrotate(qq,u),qrotate(qq,n))
         }
         if !bool(wall.get("moving",true)) { solid.keep(run,key,started) }
      }
   }
}
