;; World links are resolved in scene metres. The same rigid mapping drives
;; the destination camera and the swept player crossing. NY_PORTAL_GO is
;; the headless round-trip drive (one named link every 120 updates).
module core.os.render.viewer.engine.world.portals(ferry,use_scene,gates,views,view_link,straddle,update,draw,cast,release,request)
use core
use core.math (sin,cos,sqrt,abs,atan2)
use core.math.physics.bvh (high)
use core.common as cmn
use core.os.render.viewer.engine.world.loose as loose
use core.os.render.viewer.engine.world.sandbox as sandbox
use core.os.render.viewer.geometry.quaternion (qmul)
use core.os.render as gfx
use core.os.render.viewer.engine.world.gateview as gateview
use core.os.render.viewer.engine.world.aperture as aperture
use core.os.render.viewer.shared (store_vertex64_typed)
use core.os.render.viewer.shared.utils as render_utils
use core.os.render.viewer.geometry.matrix as matrix
use core.os.render.viewer.engine.assets.museum as route
use core.os.render.viewer.engine.world.plan as plan
use core.os.render.viewer.engine.world.island as island
use core.os.render.viewer.engine.world.savegame as savegame

;; Opening inside the frame.
def f64 OPEN_W=gateview.RADIUS*2.0
def f64 OPEN_H=gateview.SPRING+gateview.RADIUS
;; The body changes worlds this far past the plane, and comes back only as
;; far past it on the other side, so standing in a gate stays put.
def f64 HOLD=0.12
;; A body this close can reach through (an extended arm and rifle).
def f64 REACH=1.35
;; Arrivals stand this far out of a gate, facing away from it.
def f64 OUT=3.2

mut str _scene=""
;; The lab gate the player last left through, for the way back.
mut str _from=""

fn use_scene(str spec) {
   ;; Keep the constant: a caller may free the name it passed.
   _scene=spec==route.lab ? route.lab : (spec==route.park ? route.park : spec)
}

fn _lab_gates() list {
   ;; [label, note, destination, x, z, yaw (90 faces +x), tint]. The row
   ;; stands west of the spawn grid on the open floor, facing east.
   def f64 x=plan.WORLDS_X,z=plan.WORLDS_Z
   [["Terrain","The island: meadow, shore and sea",route.park,x,z,90.0,0]]
}

fn _gates(str spec) list {
   "Gates of the current scene: [label, note, destination, x, z, yaw, tint]."
   if spec==route.lab { return _lab_gates() }
   ;; Terrain: beside the entry path, facing the spawn (Terrain Entry
   ;; stands at -3, -20 looking south, +z).
   if spec==route.park { return [["Lab","Back to the lab",route.lab,3.5,-12.0,320.0,1]] }
   []
}

fn gates() list { _gates(_scene) }

fn _ring(list g,str spec) list {
   def f64 x=g[3],z=g[4],a=float(g[5])*0.017453292519943295
   [[x,spec==route.park ? island.ground(x,z) : 0.0,z],[sin(a),0.0,-cos(a)],[-cos(a),0.0,-sin(a)]]
}

fn views(dict state) list {
   ;; Cache only immutable links. Tool frames can change on either press.
   if state.get("gate_scene","")!=_scene {
      state["gate_scene"]=_scene
      mut list links=[]
      for g in gates() {
         def str spec=to_str(g[2])
         for other in _gates(spec) {
            if other[2]==_scene { links=links.append([_ring(g,_scene),_ring(other,spec),spec]) break }
         }
      }
      state["gate_links"]=links
   }
   def list links=state.get("gate_links",[])
   def pair=state.get("drill",{}).get("gates",[])
   if !is_list(pair) || pair.len!=2 || !aperture.valid(pair[0]) || !aperture.valid(pair[1]) { return links }
   def list out=links.clone()
   out.append([pair[0],pair[1],""]).append([pair[1],pair[0],""])
}

;; The side of link k's gate the body belongs to: the one it entered from
;; while it stands in the opening, else the one it is on.
fn _side(dict state,int k,f64 depth) f64 {
   def held=state.get("gate_in",[])
   if held.len==2 && int(held[0])==k { return float(held[1]) }
   depth<0.0 ? -1.0 : 1.0
}

fn view_link(dict state,list eye) list {
   "The world link the eye is beyond while the body is still before it, or empty. That view belongs to the paired world."
   def b=state.get("player",{})
   if !b.contains("x") || eye.len!=3 || state.get("gate_scene","")!=_scene { return [] }
   def links=state.get("gate_links",[])
   for k in range(links.len) {
      def g=links[k][0]
      def f64 bx=float(b["x"])-g[0][0],by=float(b["y"])+1.25-g[0][1],bz=float(b["z"])-g[0][2]
      def f64 near=bx*g[1][0]+bz*g[1][2]
      if abs(near)>7.0 { continue }
      def f64 side=_side(state,k,near)
      def f64 ex=float(eye[0])-g[0][0],ey=float(eye[1])-g[0][1],ez=float(eye[2])-g[0][2]
      def f64 far=side*(ex*g[1][0]+ez*g[1][2])
      if far>=0.0 { continue }
      ;; Where the line from the body to the eye goes through the plane.
      def f64 from=high(0.02,side*near),t=from/(from-far)
      def f64 a=bx*g[2][0]+bz*g[2][2],c=ex*g[2][0]+ez*g[2][2]
      if _inside(a+(c-a)*t,by+(ey-by)*t,0.0) { return links[k] }
   }
   []
}

fn straddle(dict state) list {
   "[link, side] while the body can reach through a gate, or empty: the part past the plane belongs to the paired world."
   def b=state.get("player",{})
   if !b.contains("x") || state.get("gate_scene","")!=_scene { return [] }
   def links=state.get("gate_links",[])
   for k in range(links.len) {
      def g=links[k][0]
      def f64 x=float(b["x"])-g[0][0],y=float(b["y"])-g[0][1],z=float(b["z"])-g[0][2]
      def f64 depth=x*g[1][0]+z*g[1][2]
      if abs(depth)<REACH && abs(x*g[2][0]+z*g[2][2])<OPEN_W*0.5+0.1 && y> -1.0 && y<OPEN_H { return [links[k],_side(state,k,depth)] }
   }
   []
}

fn _base(f64 x,f64 z) f64 {
   if _scene==route.park { return island.ground(x,z) }
   0.0
}

fn _arrive_at(list g,f64 lateral,f64 turn) str {
   ;; In front of gate g, facing out, at its floor height plus a step.
   def f64 a=float(g[5])*0.017453292519943295
   def f64 x=float(g[3])+sin(a)*OUT+cos(a)*lateral,z=float(g[4])-cos(a)*OUT+sin(a)*lateral
   to_str(x)+","+to_str(_base(x,z)+0.3)+","+to_str(z)+","+to_str(float(g[5])+turn)
}

fn _arrival(str dest,f64 lateral,f64 turn) str {
   "Where a trip to dest lands: the destination's own gate, or the lab gate left from."
   def str keep=_scene
   _scene=dest
   def list there=gates()
   mut str at=""
   if there.len>0 {
      mut list pick=there[0]
      if dest==route.lab {
         for g in there { if to_str(g[0])==_from { pick=g } }
      }
      at=_arrive_at(pick,lateral,turn)
   }
   _scene=keep
   at
}

fn request(dict state,str dest,str gate="",f64 lateral=0.0,f64 turn=0.0) bool {
   "Request the paired world. Explicit Use lands clear of the arch."
   if dest==_scene || state.contains("travel") { return false }
   ;; Resolve only edges of the current scene. Derive the return gate even
   ;; when a menu caller has supplied just the destination.
   mut str label=""
   for g in gates() {
      if g[2]==dest && (gate=="" || gate==g[0]) { label=to_str(g[0]) break }
   }
   if label=="" { return false }
   if _scene==route.lab { _from=label }
   if state.contains("drill") { savegame.flush(state["drill"]) }
   state["travel"]={"spec":dest,"arrive":_arrival(dest,lateral,turn),"title":route.title(dest)}
   if cmn.env_truthy("NY_PORTAL_TRACE") { print("[portal] go",_scene,"->",dest,"gate",label,"arrive",state["travel"]["arrive"]) }
   true
}

fn _local(list g,f64 x,f64 z) list {
   ;; [depth along the gate's facing, offset across it] of a floor point.
   def f64 a=float(g[5])*0.017453292519943295
   def f64 dx=x-float(g[3]),dz=z-float(g[4])
   [dx*sin(a)-dz*cos(a),dx*cos(a)+dz*sin(a)]
}

fn _inside(f64 across,f64 height,f64 margin) bool {
   ;; Leave room for shoulders and carried props at the curved lintel.
   def f64 r=OPEN_W*0.5-margin,rise=high(0.0,height-(OPEN_H-OPEN_W*0.5))
   height>=0.0 && across*across+rise*rise<r*r
}

;; Transfer free bodies only. The two solvers own separate handle spaces.
;; Allocate at the exit before relinquishing the source handle.
fn ferry(dict state,dict peer) {
   def d=state.get("drill",{}),other=peer.get("drill",{})
   if !d.contains("loose") || !other.contains("loose") { return }
   def src=d["loose"],dst=other["loose"]
   for link in state.get("gate_links",[]) {
      def a=link[0],b=link[1]
      for item in src.get("items",[]) {
         def kind=item["kind"]
         if kind!="cube" && kind!="crate" && kind!="plank" && kind!="shard" { continue }
         def now=item["now"]
         def f64 x=float(now[0])-a[0][0],z=float(now[2])-a[0][2]
         if x*x+z*z>9.0 { continue }
         def f64 depth=x*a[1][0]+z*a[1][2]
         def f64 old=float(item.get("arch_depth",depth))
         item["arch_depth"]=depth
         if old==0.0 || old*depth>0.0 || int(item["id"])==int(d.get("carry",0)) { continue }
         def half=item["half"]
         def f64 margin=high(float(half[0]),float(half[2]))
         if !_inside(x*a[2][0]+z*a[2][2],float(now[1])-a[0][1]+half[1],margin) { continue }
         def motion=loose.motion(src,int(item["id"]))
         if motion.len!=4 { continue }
         def f64 remaining=float(item["keep"])<0.0 ? -1.0 : high(0.0,float(item["keep"])-float(item["age"]))
         def int id=loose.toss(dst,kind,aperture.point(a,b,motion[0]),qmul(sandbox._pair_turn(a,b),motion[2]),
            half,float(item["mass"]),aperture.direction(a,b,motion[1]),aperture.direction(a,b,motion[3]),remaining)
         if id>0 { loose.take(src,int(item["id"])) }
      }
   }
}

fn _through(dict state,dict b,list gate,list forward) {
   def str spec=to_str(gate[2])
   def list other=_gates(spec)
   if other.len==0 || !request(state,spec,to_str(gate[0])) { return }
   def src=_ring(gate,_scene),dst=_ring(other[0],spec)
   def p=aperture.point(src,dst,[b["x"],b["y"],b["z"]])
   def v=aperture.direction(src,dst,[b.get("vx",0.0),b.get("vy",0.0),b.get("vz",0.0)])
   def f=aperture.direction(src,dst,forward)
   def f64 yaw=atan2(float(f[0]),-float(f[2]))*57.29577951308232
   def trip=state["travel"]
   trip["position"]=p trip["velocity"]=v trip["yaw"]=yaw trip["pitch"]=b.get("pitch",0.0)
   trip["arrive"]=to_str(p[0])+","+to_str(p[1])+","+to_str(p[2])+","+to_str(yaw)
}

fn update(dict state,dict body,list eye,list forward,f64 dt) {
   if !body.contains("x") || state.contains("travel") { return }
   if state.contains("gate_peer") { ferry(state,state["gate_peer"]) }
   ;; The pause menu's Travel: from the lab to the terrain, elsewhere home.
   if bool(state.get("pause_travel",false)) {
      state["pause_travel"]=false
      def bool home=_scene==route.lab
      _=request(state,home ? route.park : route.lab,home ? "Terrain" : "")
      return
   }
   def list all=gates()
   if all.len==0 { return }
   def f64 bx=float(body["x"]),by=float(body["y"]),bz=float(body["z"])
   ;; Capture aid: NY_PORTAL_GO=<label> takes that gate once.
   def int n=int(state.get("portal_ticks",0))+1
   state["portal_ticks"]=n
   if n==120 {
      def list aid=cmn.env_trim("NY_PORTAL_GO").split(",")
      for g in all { if aid.contains(to_str(g[0])) { _=request(state,to_str(g[2]),to_str(g[0])) return } }
   }
   def f64 px=float(state.get("gate_x",bx)),py=float(state.get("gate_y",by)),pz=float(state.get("gate_z",bz))
   state["gate_x"]=bx state["gate_y"]=by state["gate_z"]=bz
   def bool jump=(px-bx)*(px-bx)+(py-by)*(py-by)+(pz-bz)*(pz-bz)>=36.0
   for k in range(all.len) {
      def g=all[k]
      def list l=_local(g,bx,bz)
      def f64 depth=float(l[0]),across=float(l[1])
      def f64 base=_base(float(g[3]),float(g[4]))
      def list prev=_local(g,px,pz)
      def f64 old=float(prev[0])
      def held=state.get("gate_in",[])
      if held.len==2 && int(held[0])==k {
         ;; In the opening: past the plane but not yet over the threshold.
         def f64 reach=float(held[1])*depth
         if !jump && reach< -HOLD { _through(state,body,g,forward) return }
         if jump || reach>0.0 || abs(across)>OPEN_W*0.5 { _=state.remove("gate_in") }
         continue
      }
      ;; Sweep the centre between simulation steps. Ignore discontinuities
      ;; from respawns and explicit moves across the level.
      if old!=0.0 && old*depth<=0.0 && !jump {
         def f64 t=old/(old-depth)
         def f64 hit=float(prev[1])*(1.0-t)+t*across,feet=py+(by-py)*t-base
         if feet> -0.8 && _inside(hit,feet+1.25,0.12) {
            ;; Kept through the frame of the trip: it is still drawn from here.
            state["gate_in"]=[k,old<0.0 ? -1.0 : 1.0]
            if abs(depth)>HOLD { _through(state,body,g,forward) return }
         }
      }
   }
}

;; ---- Draw -----------------------------------------------------------------
;; The two destinations share one frame. Only the frame casts shadows.
mut list _meshes=[]

mut bool _tried=false

;; The arch has two legs of four stacked blocks and a
;; ring of nine voussoirs with a proud keystone, every corner nudged by a
;; seeded hash so the stones read as hand cut, two stone tones, flat
;; shaded. Inner half width LEG_A, leg height LEG_H, wall T, depth D.
def f64 LEG_A=gateview.RADIUS
def f64 LEG_H=gateview.SPRING
def f64 WALL=0.5
def f64 DEEP=0.46

fn _hash(int k) f64 { float(((k*1103515245+12345)>>8)&65535)/65535.0 }

fn _jit(int k,f64 amp) f64 { (_hash(k*7919+13)*2.0-1.0)*amp }

;; Stream directly into the renderer layout. Each bevelled block has
;; fourteen quads. Each stone colour owns at most nine of the blocks.
fn _geo(int capacity) dict {
   {"data":zalloc(capacity*gfx.VERTEX_STRIDE),"used":0,"capacity":capacity}
}

fn _tri(dict g,list a,list b,list c) {
   def f64 ux=float(b[0])-float(a[0]),uy=float(b[1])-float(a[1]),uz=float(b[2])-float(a[2])
   def f64 vx=float(c[0])-float(a[0]),vy=float(c[1])-float(a[1]),vz=float(c[2])-float(a[2])
   mut f64 nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx
   def f64 l=sqrt(nx*nx+ny*ny+nz*nz)
   if l<1e-9 { return }
   nx=nx/l ny=ny/l nz=nz/l
   def ptr buffer=g["data"]
   def int j=int(g["used"])
   if !buffer || j+3>int(g["capacity"]) { return }
   store_vertex64_typed(buffer,j,float(a[0]),float(a[1]),float(a[2]),0.0,0.0,0xffffffff,0,nx,ny,nz)
   store_vertex64_typed(buffer,j+1,float(b[0]),float(b[1]),float(b[2]),0.0,0.0,0xffffffff,0,nx,ny,nz)
   store_vertex64_typed(buffer,j+2,float(c[0]),float(c[1]),float(c[2]),0.0,0.0,0xffffffff,0,nx,ny,nz)
   g["used"]=j+3
}

fn _quad(dict g,list a,list b,list c,list d,list centre) {
   ;; Wound to face away from centre.
   def f64 ux=float(b[0])-float(a[0]),uy=float(b[1])-float(a[1]),uz=float(b[2])-float(a[2])
   def f64 vx=float(c[0])-float(a[0]),vy=float(c[1])-float(a[1]),vz=float(c[2])-float(a[2])
   def f64 nx=uy*vz-uz*vy,ny=uz*vx-ux*vz,nz=ux*vy-uy*vx
   def f64 fx=(float(a[0])+float(c[0]))*0.5-float(centre[0]),fy=(float(a[1])+float(c[1]))*0.5-float(centre[1]),fz=(float(a[2])+float(c[2]))*0.5-float(centre[2])
   if nx*fx+ny*fy+nz*fz>=0.0 { _tri(g,a,b,c) _tri(g,a,c,d) }
   else { _tri(g,a,c,b) _tri(g,a,d,c) }
}

fn _block(dict g,list c) {
   ;; Cut a small bevel around both exposed faces. Their normals catch
   ;; grazing light, even when the broad face points away from the sun.
   mut f64 mx=0.0,my=0.0,mz=0.0
   for q in c { mx+=float(q[0]) my+=float(q[1]) mz+=float(q[2]) }
   def list m=[mx/8.0,my/8.0,mz/8.0]
   mut list edges=[]
   for start in [0,4] {
      mut list face=[]
      for i in range(4) {
         def list v=c[start+i]
         def f64 x=float(v[0]),y=float(v[1]),z=float(v[2])
         face=face.append([x+(float(m[0])-x)*0.084,y+(float(m[1])-y)*0.084,z])
         edges=edges.append([x,y,z+(float(m[2])-z)*0.052])
      }
      _quad(g,face[0],face[1],face[2],face[3],m)
      for i in range(4) {
         def int k=(i+1)%4
         _quad(g,face[i],face[k],edges[start+k],edges[start+i],m)
      }
   }
   for i in range(4) {
      def int k=(i+1)%4
      _quad(g,edges[i],edges[k],edges[k+4],edges[i+4],m)
   }
}

fn _rough(list q,int seed,f64 amp) list {
   [float(q[0])+_jit(seed,amp),float(q[1])+_jit(seed+1,amp*0.6),float(q[2])+_jit(seed+2,amp)]
}

fn _stones() list {
   "[tone A, tone B]: the arch's blocks split by tone, one geometry each."
   def list tones=[_geo(9*14*6),_geo(8*14*6)]
   def f64 a=LEG_A,t=WALL
   mut int seed=11
   ;; Legs: four courses each, the lowest the widest.
   for side in [-1.0,1.0] {
      def f64 s=float(side)
      for i in range(4) {
         def f64 y0=LEG_H*float(i)/4.0+(i==0 ? -0.18 : 0.006),y1=LEG_H*float(i+1)/4.0-0.006
         def f64 grow=i==0 ? 0.12 : (i==3 ? 0.06 : 0.0)
         def f64 x0=s*(a+_jit(seed,0.03)),x1=s*(a+t+grow+_jit(seed+3,0.05))
         def f64 d=DEEP+grow*0.6+_jit(seed+5,0.05),dz=_jit(seed+7,0.035)
         def list box=[[x0,y0,dz-d],[x1,y0,dz-d],[x1,y1,dz-d],[x0,y1,dz-d],[x0,y0,dz+d],[x1,y0,dz+d],[x1,y1,dz+d],[x0,y1,dz+d]]
         mut list c=[]
         for q in range(8) { c=c.append(_rough(box[q],seed*17+q*3,0.014)) }
         _block(tones[(i+(s>0.0 ? 1 : 0))%2],c)
         seed+=9
      }
   }
   ;; The arch: nine voussoirs on a half circle from the right leg's top.
   def int n=9
   for k in range(n) {
      def f64 gap=0.005
      def f64 t0=3.14159265358979*float(k)/float(n)+gap,t1=3.14159265358979*float(k+1)/float(n)-gap
      def bool key=k==int(n/2)
      def f64 ri=a+_jit(seed,0.02),ro=a+t+(key ? 0.20 : 0.0)+_jit(seed+3,0.05)
      def f64 d=DEEP+(key ? 0.10 : 0.0)+_jit(seed+5,0.05),dz=_jit(seed+7,0.03)
      def list ring=[[cos(t0)*ri,LEG_H+sin(t0)*ri],[cos(t0)*ro,LEG_H+sin(t0)*ro],[cos(t1)*ro,LEG_H+sin(t1)*ro],[cos(t1)*ri,LEG_H+sin(t1)*ri]]
      mut list c=[]
      for zz in [0.0-d,d] {
         for q in range(4) { c=c.append(_rough([float(ring[q][0]),float(ring[q][1]),dz+float(zz)],seed*17+q*3+(float(zz)>0.0 ? 40 : 0),0.015)) }
      }
      _block(tones[k%2],c)
      seed+=9
   }
   tones
}

fn _reveal() dict {
   ;; Recessed bronze jamb, continuous around the opening on both sides.
   ;; The bottom course is a real sill, obscuring the lower edge of the view.
   def dict g=_geo(35*3*6)
   def f64 r=LEG_A-0.058,outer=LEG_A+0.073,d=0.135
   mut f64 x=r,y=0.042,u=outer,v= -0.15
   for i in range(35) {
      def f64 a=3.14159265358979*float(i)/32.0
      def f64 c=i<=32 ? cos(a) : (i==33 ? -1.0 : 1.0)
      def f64 xx=c*r,yy=i<=32 ? LEG_H+sin(a)*r : 0.042
      def f64 uu=c*outer,vv=i<=32 ? LEG_H+sin(a)*outer : -0.15
      def list m=[(x+xx+u+uu)*0.25,(y+yy+v+vv)*0.25,0.0]
      _quad(g,[x,y,-d],[xx,yy,-d],[xx,yy,d],[x,y,d],m)
      for z in [0.0-d,d] {
         _quad(g,[x,y,z],[xx,yy,z],[uu,vv,z],[u,v,z],m)
      }
      x=xx y=yy u=uu v=vv
   }
   g
}

fn _part(dict geometry,int color,int material) {
   def ptr data=geometry["data"]
   if !data { return }
   def mesh=gfx.mesh_create_cpu(data,int(geometry["used"]),false,{"vc_mode":0})
   if !is_dict(mesh) { free(data) return }
   mesh["base_color_u32"]=color
   mesh["material_u32"]=material
   mesh["material_slab"]=render_utils.pack_material_slab(mesh)
   _meshes=_meshes.append(mesh)
}

fn _prepare() {
   _tried=true
   def list tones=_stones()
   _part(tones[0],gfx.color_pack(0.34,0.31,0.27,1.0),0xc700)
   _part(tones[1],gfx.color_pack(0.21,0.22,0.23,1.0),0xd600)
   _part(_reveal(),gfx.color_pack(0.44,0.25,0.11,1.0),0x66cc)
}

fn _placed(list world,list gate) list {
   def f64 x=float(gate[3]),z=float(gate[4]),a=float(gate[5])*0.017453292519943295
   def f64 c=cos(a),n=sin(a)
   def m=matrix.mat4_identity()
   m[2]=c m[4]=n m[10]=0.0-n m[12]=c
   m[14]=x m[15]=_base(x,z) m[16]=z
   matrix.mat4_mul(world,m)
}

fn _frame(list placed) {
   gfx.set_model_matrix(placed)
   for mesh in _meshes { _=gfx.draw_mesh(mesh) }
}

fn cast(list world) {
   def list all=gates()
   if all.len==0 { return }
   if !_tried { _prepare() }
   gfx.set_unlit(false)
   for g in all { _frame(_placed(world,g)) }
   gfx.set_model_matrix(world)
}

fn draw(dict state,list world) {
   def list all=gates()
   if all.len==0 { return }
   if !_tried { _prepare() }
   for g in all {
      def list placed=_placed(world,g)
      gfx.set_unlit(false)
      _frame(placed)
   }
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
}

fn release() {
   "Free the gate meshes (the renderer must be idle)."
   for mesh in _meshes {
      def ptr slab=mesh.get("material_slab",0)
      if slab { free(slab) mesh["material_slab"]=0 }
      gfx.mesh_destroy(mesh)
   }
   _meshes=[]
   _tried=false
}
