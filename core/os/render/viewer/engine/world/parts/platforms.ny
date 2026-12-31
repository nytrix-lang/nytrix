;; Moving platforms and spring pads. They live in the scene as invisible
;; boxes, so every sweep, foot probe and ledge search meets them; this module
;; moves those triangles, carries whoever stands on them and draws the slabs.
module core.os.render.viewer.engine.world.parts.platforms(THICK,movers,springs,sink,where,update,after,draw,release)
use core
use core.os.render.viewer.engine.world.ground.island as island
use core.math (sin,cos,abs)
use core.os.render as gfx
use core.os (ticks)
use core.math.physics.bvh as tri
use core.math.physics.bvh (low,high)
use core.common as cmn
use core.math.physics.trace as cast
use core.math.physics.storage as st
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.3d.gltf.compose as compose
use core.math.parse.3d.gltf.primitives as shapes
use core.math.parse.3d.gltf.source as source
use core.os.render.viewer.graphics.scene as scene_load
use core.os.render.viewer.base.shared.utils as render_utils
use core.os.render.viewer.graphics.geometry.matrix as matrix

;; [name, width, depth, stops, seconds a round trip, phase]
;; Laid out over the beach, then moved into the course hall (island.ny
;; COURSE_DX, COURSE_DZ) by sink() below. The hall is in the debug lab only,
;; on the lab floor (island.halls).
mut list movers=[
   ["Motion / Ferry",2.6,2.6,[[6.0,0.45,63.5],[13.5,0.95,63.5]],8.0,0.0],
   ["Motion / Lift",2.6,2.6,[[14.0,1.05,74.0],[14.0,4.55,74.0]],9.0,0.25],
   ["Motion / Tern",2.4,2.4,[[14.0,4.35,99.0],[14.0,3.05,110.5]],10.0,0.1],
   ["Motion / Tide",2.6,2.6,[[9.0,2.3,118.0],[1.5,0.75,111.0],[1.5,0.35,98.0]],14.0,0.5]
]

def f64 THICK=0.24

;; [name, x, top, z, launch speed]
mut list springs=[["Spring / Terrace",6.0,0.32,58.6,8.6],["Spring / Beach",1.5,0.16,90.0,10.5]]
mut bool _sunk=false

fn sink() {
   "Move the movers and springs into the course hall, once."
   if _sunk { return }
   _sunk=true
   for m in movers { for p in m[3] { p[0]=float(p[0])+island.COURSE_DX p[2]=float(p[2])+island.COURSE_DZ } }
   for sp in springs { sp[1]=float(sp[1])+island.COURSE_DX sp[3]=float(sp[3])+island.COURSE_DZ }
}

fn where(int i,f64 clock) list {
   "Centre of the top of a mover at a time: smooth travel, a rest at each stop."
   sink()
   def m=movers[i],stops=m[3]
   def f64 legs=float(stops.len-1),x=clock/float(m[4])+float(m[5]),u=x-float(int(x))
   def f64 way=(u<0.5 ? 2.0*u : 2.0-2.0*u)*legs
   mut int leg=int(way)
   if leg>stops.len-2 { leg=stops.len-2 }
   def f64 r=(way-float(leg)-0.14)/0.72
   def f64 t=r<0.0 ? 0.0 : (r>1.0 ? 1.0 : r),s=t*t*(3.0-2.0*t)
   def a=stops[leg],b=stops[leg+1]
   mut list p=[]
   for k in range(3) { p=p.append(float(a[k])+(float(b[k])-float(a[k]))*s) }
   p
}

fn _bind(dict state,list nodes) {
   sink()
   mut dict owners=dict(8)
   for i in range(nodes.len) { owners[to_str(nodes[i].get("name",""))]=i }
   mut list all=[]
   for m in movers {
      def int owner=int(owners.get(m[0],-1))
      if owner<0 { state["lifts"]=[] return }
      def rest=m[3][0]
      all=all.append({"faces":tri.owned(state["tree"],owner),"owner":owner,"pos":[float(rest[0]),float(rest[1]),float(rest[2])],"vel":[0.0,0.0,0.0]})
   }
   for lift in all { lift["nodes"]=tri.above(state["tree"],lift["faces"]) }
   state["lifts"]=all
   state["lift_clock"]=0.0
}

fn update(dict state,dict b,list nodes,ptr q,f64 dt) {
   "Advance the platforms and carry the player. Call before the controller."
   if !island.halls() { state["riding"]= -1 return }
   sink()
   def ptr tree=state["tree"]
   if !state.contains("lifts") { _bind(state,nodes) }
   def lifts=state["lifts"]
   state["riding"]= -1
   if lifts.len==0 || dt<=0.0 { return }
   def f64 step=dt>0.1 ? 0.1 : dt,clock=float(state["lift_clock"])+step
   state["lift_clock"]=clock
   for i in range(lifts.len) {
      def lift=lifts[i],p=lift["pos"]
      def m=movers[i]
      def bool rides=b.contains("x") && float(b.get("mantle",0.0))<=0.0 && abs(float(b["x"])-float(p[0]))<float(m[1])*0.5+0.12 &&
      abs(float(b["z"])-float(p[2]))<float(m[2])*0.5+0.12 && b["ground"] && abs(float(b["y"])-0.18-float(p[1]))<0.07
      def n=_elevator(m) ? _call(i,lift,b,rides,step) : where(i,clock)
      def f64 dx=float(n[0])-float(p[0]),dy=float(n[1])-float(p[1]),dz=float(n[2])-float(p[2])
      if rides {
         state["riding"]=i
         ;; Sideways motion is swept so a wall still stops the passenger.
         cast.slide(q,tree,b["x"],b["y"],b["z"],dx,dy>0.0 ? dy : 0.0,dz,0.18,float(b.get("height",1.42)))
         b["x"]=cast.position(q,0) b["y"]=cast.position(q,1)+(dy<0.0 ? dy : 0.0) b["z"]=cast.position(q,2)
      }
      ;; Parked lifts retain their collision bounds until departure.
      if dx!=0.0 || dy!=0.0 || dz!=0.0 { tri.move(tree,lift["faces"],lift["nodes"],dx,dy,dz) }
      lift["pos"]=n
      lift["vel"]=[dx/step,dy/step,dz/step]
   }
}

;; The Lift is an elevator: it rests at a stop, leaves 0.6 s after someone
;; steps on, waits 2 s at the far end, and comes when called from a stop it
;; is not at (standing within 3 m of where it would arrive, 2.5 m up or down).
fn _elevator(list m) bool { to_str(m[0])=="Motion / Lift" }

fn _call(int i,dict lift,dict b,bool rides,f64 dt) list {
   ;; Floats only: stop indices taken from a list literal and kept in typed
   ;; int locals compared unequal while both printed 0.
   def stops=movers[i][3]
   def f64 last=float(stops.len)-1.0
   mut f64 way=float(lift.get("way",0.0))
   def f64 had=float(lift.get("goal",0.0))
   mut f64 goal=had
   def bool parked=abs(way-goal)<0.0001
   mut f64 dwell=parked ? float(lift.get("dwell",0.0))+dt : 0.0
   ;; One trip per boarding: stepping off arms it again.
   mut bool armed=lift.get("armed",true)
   if !rides { armed=true }
   if parked && rides && armed && dwell>0.6 {
      if goal<0.5 { goal=last } else { goal=0.0 }
      dwell=0.0 armed=false
   }
   lift["armed"]=armed
   if parked && !rides && b.contains("x") && dwell>2.0 {
      ;; Called from the stop it is not at.
      def f64 other=goal<0.5 ? last : 0.0
      def st=stops[int(other)]
      def f64 dx=float(b["x"])-float(st[0]),dz=float(b["z"])-float(st[2]),dy=float(b["y"])-0.18-float(st[1])
      if dx*dx+dz*dz<9.0 && abs(dy)<2.5 { goal=other dwell=0.0 }
   }
   ;; 3 s a trip along the shaft, eased at both ends by the smoothstep below.
   def f64 rate=dt*last/3.0
   def f64 was=way
   if way<goal { way=low(goal,way+rate) } else { way=high(goal,way-rate) }
   if cmn.env_truthy("NY_LIFT_TRACE") {
      if abs(was-goal)>=0.0001 && abs(way-goal)<0.0001 { print("[lift] arrived",goal) }
      if abs(goal-had)>0.5 { print("[lift] leaving for",goal,"riding",rides) }
   }
   lift["way"]=way lift["goal"]=goal lift["dwell"]=dwell
   mut f64 base=float(int(way))
   if base>last-1.0 { base=last-1.0 }
   def f64 t=way-base,e=t*t*(3.0-2.0*t)
   def a=stops[int(base)],c=stops[int(base)+1]
   mut list out=[]
   for k in range(3) { out=out.append(float(a[k])+(float(c[k])-float(a[k]))*e) }
   out
}

fn after(dict state,dict b) {
   "Leave a platform with its speed, and answer the spring pads."
   if !island.halls() { return }
   sink()
   def int i=int(state.get("riding",-1))
   if i>=0 && b["launched"] && !b["ground"] {
      def v=state["lifts"][i]["vel"]
      b["vx"]=float(b["vx"])+float(v[0]) b["vz"]=float(b["vz"])+float(v[2])
      if float(v[1])>0.0 { b["vy"]=float(b["vy"])+float(v[1]) }
   }
   if !b["ground"] || float(b.get("mantle",0.0))>0.0 { return }
   for pad in springs {
      if abs(float(b["x"])-float(pad[1]))<0.75 && abs(float(b["z"])-float(pad[3]))<0.75 && abs(float(b["y"])-0.18-float(pad[2]))<0.10 {
         ;; Released like a held jump, so the arc does not depend on the key.
         b["vy"]=float(pad[4]) b["ground"]=false b["launched"]=false b["air"]=0.01 b["grace"]=0.0
         state["sprung"]=int(state.get("sprung",0))+1
         return
      }
   }
}

mut list _pf_parts=[]
mut bool _pf_tried=false

fn _slab(f64 w,f64 h,f64 d,f64 bevel) dict {
   def f64 x=w*0.5,z=d*0.5,c=0.22
   shapes.extrude([[0.0-x+c,0.0-z],[x-c,0.0-z],[x,0.0-z+c],[x,z-c],[x-c,z],[0.0-x+c,z],[0.0-x,z-c],[0.0-x,0.0-z+c]],h,bevel)
}

fn _prepare() {
   _pf_tried=true
   def dict ctx=gb.document("Nytrix platforms")
   def dict doc=gb.json_doc(ctx)
   doc["materials"]=[{"name":"Deck","pbrMetallicRoughness":{"baseColorFactor":[0.80,0.78,0.71,1.0],"metallicFactor":0.0,"roughnessFactor":0.72}},
      {"name":"Keel","pbrMetallicRoughness":{"baseColorFactor":[0.045,0.10,0.13,1.0],"metallicFactor":0.35,"roughnessFactor":0.38}},
      {"name":"Glow","pbrMetallicRoughness":{"baseColorFactor":[0.95,0.42,0.12,1.0],"metallicFactor":0.0,"roughnessFactor":0.4},"emissiveFactor":[1.0,0.36,0.08]}]
   doc["scenes"]=[{"nodes":[0,1,2]}]
   def list set=[_slab(1.0,0.10,1.0,0.012),_slab(0.94,0.16,0.94,0.10),_slab(1.012,0.030,1.012,0.0)]
   for i in range(3) {
      def prim=gb.primitive(ctx,set[i])
      if prim.len==0 { return }
      prim["material"]=i
      _=gb.push(doc,"meshes",{"primitives":[prim]})
      _=gb.push(doc,"nodes",{"mesh":i,"translation":[0.0,[-0.05,-0.17,-0.112][i],0.0]})
   }
   def str file=source.register_memory("platforms.glb",compose.encode_model(gb.model(ctx)))
   if file=="" { return }
   def data=gltf.load_gltf_file(file)
   _=source.forget_memory(file)
   if !is_dict(data) || !data.contains("gltf") { return }
   def records=scene_load.build_material_records(gltf.gltf_material_infos(data),"",false)
   def group=gltf.gltf_to_mesh_group_indexed(data,0,records)
   gltf.gltf_free_data(data)
   if !is_dict(group) { return }
   for part in group.get("parts",[]) {
      def pair=gfx.mesh_create_cpu_part_from_raw(part)
      def mesh=pair[1]
      if !is_dict(mesh) { continue }
      mesh["tex_id"]=int(part.get("tex_id",-1))
      mesh["vc_mode"]=int(part.get("vc_mode",0))
      def slab=render_utils.pack_material_slab(part)
      if slab { mesh["material_slab"]=slab part["material_slab"]=slab }
      mesh["base_color_u32"]=part["base_color_u32"]
      mesh["material_u32"]=part["material_u32"]
      def local=matrix.mat4_identity(),node=part.get("model",0)
      if is_list(node) && node.len>=16 { def int k=node.len==18 ? 2 : 0 for j in range(16) { local[2+j]=float(node[k+j]) } }
      part["mesh"]=mesh part["local"]=local
      _pf_parts=_pf_parts.append(part)
   }
}

;; The part matrices of each platform and spring from its last draw: most
;; stand still, so they are rebuilt only when it moved.
mut list _placed=[]

fn _draw(int slot,list world,f64 x,f64 y,f64 z,f64 w,f64 h,f64 d) {
   while _placed.len<=slot { _placed=_placed.append([0.0,0.0,0.0,[],[]]) }
   def list kept=_placed[slot]
   if kept[3].len!=_pf_parts.len || float(kept[0])!=x || float(kept[1])!=y || float(kept[2])!=z || kept[4]!=world {
      def m=matrix.mat4_identity()
      m[2]=w m[7]=h m[12]=d m[14]=x m[15]=y m[16]=z
      def placed=matrix.mat4_mul(world,m)
      mut list mats=[]
      for part in _pf_parts { mats=mats.append(matrix.mat4_mul(placed,part["local"])) }
      kept[0]=x kept[1]=y kept[2]=z kept[3]=mats kept[4]=clone(world)
   }
   def list mats=kept[3]
   for i in range(_pf_parts.len) {
      gfx.set_model_matrix(mats[i])
      _=gfx.draw_mesh(_pf_parts[i]["mesh"])
   }
}

fn draw(dict state,list world) {
   if !island.halls() { return }
   sink()
   if !_pf_tried { _prepare() }
   def lifts=state.get("lifts",[])
   gfx.set_unlit(false)
   for i in range(movers.len) {
      def m=movers[i],p=i<lifts.len ? lifts[i]["pos"] : m[3][0]
      _draw(i,world,float(p[0]),float(p[1]),float(p[2]),float(m[1]),1.0,float(m[2]))
   }
   for i in range(springs.len) {
      def pad=springs[i]
      _draw(movers.len+i,world,float(pad[1]),float(pad[2]),float(pad[3]),1.4,0.8,1.4)
   }
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
}

fn release() {
   if _pf_parts.len>0 { gfx.mesh_group_destroy({"parts":_pf_parts}) }
   _pf_parts=[] _placed=[]
   _pf_tried=false
}
