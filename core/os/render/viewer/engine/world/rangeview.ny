module core.os.render.viewer.engine.world.rangeview(prepare,draw,release)
use core
use core.os.render.viewer.engine.world.island as island
use core.common as cmn
use core.os.render.viewer.engine.world.window as aperture
use core.os.render.viewer.engine.world.solid as solid
use core.os.render.viewer.engine.world.practice as tuning
use core.os.render.viewer.engine.world.ropes as ropes
use core.os.render.viewer.engine.world.pickups as pickups
use core.os.render.viewer.engine.world.vault as vault
use core.os.render.viewer.engine.world.doors as doors
use core.os.render.viewer.engine.world.glass as glass
use core.os.render.viewer.engine.world.turrets as turrets
use core.os.render.viewer.engine.world.controls as controls
use core.os.render.viewer.engine.world.gallery as gallery
use core.os.render.viewer.engine.world.capture as capture
use core.math (sin,cos,sqrt)
use core.math.physics.bvh (low,high)
use core.tbuf (i32buf_load)
use core.str (startswith,atoi,join)
use core.math.parse.3d.gltf.geometry as geometry
use core.os.render.viewer.geometry.quaternion (qrotate)
use core.os.render.viewer.shared (VERTEX_STRIDE,OFF_X,OFF_Y,OFF_Z)
use core.os.render.viewer.engine.world.loose as loose
use core.os.render.viewer.engine.world.service as service
use core.os.render as gfx
use core.os.render.backend.vk.renderer as vk_pass
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.viewer.engine.world.training as training
use core.os.render.viewer.geometry.vector as v
use core.os.fs as fs
use core.os.path as path
use core.math.parse.3d.gltf as gltf
use core.os.render.viewer.geometry.matrix as matrix
use core.os.render.viewer.scene as scene_load
use core.os.render.viewer.shared.utils as render_utils
use core.os.render.viewer.engine.world.effects as effects
use core.os.render.viewer.engine.world.surfaces as surfaces
use core.os.render.viewer.engine.world.sandbox as lab
use core.os.render.viewer.engine.world.grips as grips
use core.os.render.viewer.engine.world.attachments as attach
use core.os.render.viewer.engine.world.blocks as blocks

;; Local demo exports are optional. Keep the procedural set usable in a
;; clean checkout and keep GPU resources scoped to the renderer lifetime.
mut list _models=[]
mut int _shots_seen=0

fn release() {
   effects.release()
   solid.release()
   _shots_seen=0
   for group in _models {
      if group.contains("clip") { gltf.gltf_free_data(group["clip"]) }
      gfx.mesh_group_destroy(group)
   }
   _models=[]
}

fn _load(int i) dict {
   def name=["Mk23","Mk18","FAL","Target","Scope","Barrel","Suppressor","SuppressorShort","Brake","FlashHider","Laser","Light","OpticDot","OpticMini","OpticBox","Medkit","FragGranade","FlashGrenade","Katana"][i]
   def file=path.resolve_repo_asset("etc/assets/models/"+name+".glb")
   if !fs.is_file(file) { return {} }
   def data=gltf.load_gltf_file(file)
   if !is_dict(data) || !data.contains("gltf") { return {} }
   ;; Material records carry the base colour, metal/roughness factors and
   ;; the target's embedded texture; without them every part draws white.
   def records=scene_load.build_material_records(gltf.gltf_material_infos(data),path.dirname(file),false)
   def group=gltf.gltf_to_mesh_group_indexed(data,0,records)
   if !is_dict(group) { gltf.gltf_free_data(data) return {} }
   for part in group.get("parts",[]) {
      def pair=gfx.mesh_create_cpu_part_from_raw(part)
      def mesh=pair[1]
      if is_dict(mesh) {
         ;; Draws read colour, metal/roughness and texture from the packed
         ;; material slab, as the scene loader builds it.
         if i==3 {
            def transform=matrix.mat4_identity()
            def node=part.get("model",0)
            if is_list(node) && node.len==16 { for k in range(16) { transform[2+k]=float(node[k]) } }
            part["target_local"]=transform
         }
         mesh["tex_id"]=int(part.get("tex_id",-1))
         mesh["vc_mode"]=int(part.get("vc_mode",0))
         def slab=render_utils.pack_material_slab(part)
         if slab { mesh["material_slab"]=slab part["material_slab"]=slab }
         mesh["base_color_u32"]=part["base_color_u32"]
         mesh["material_u32"]=part["material_u32"]
      }
   }
   if gltf.gltf_animation_count(data)>0 {
      group["clip"]=data
      group["profile"]=data["gltf"].get("extras",{}).get("nyGrip",{})
      if i<3 { group["hold"]=grips.load(file,path.resolve_repo_asset("etc/assets/models/Player.glb"),data,_pivot(i),1.0) }
      ;; Every node of the charging handle moves with it.
      def nodes=data["gltf"]["nodes"]
      def int latch=i<3 ? int(group["hold"].get("anatomy",{}).get("latch",-1)) : -1
      mut list handle=[]
      if latch>=0 { handle=[latch] for child in nodes[latch].get("children",[]) { handle=handle.append(int(child)) } }
      group["handle"]=handle
      group["duration"]=gltf.gltf_animation_info(data,0)["duration"]
   } else {
      ;; The katana has no trigger guard: grips.hold_specs closes both hands
      ;; on its handle.
      def str rig=path.resolve_repo_asset("etc/assets/models/Player.glb")
      def specs=grips.hold_specs(path.basename(file))
      if specs.len>0 { group["hold"]=grips.load_holds(file,rig,data,specs) }
      gltf.gltf_free_data(data)
   }
   group
}

;; Every weapon GLB has its receiver at the origin, muzzle toward -Z.
fn _pivot(int i) list { return [0.0,0.0,0.0] }

fn _model(int i,list p,list r,list u,list f,list world) bool {
   def parts=_models[i].get("parts",[])
   if parts.len==0 { return false }
   ;; Anchor the imported bind pose at the receiver. The FAL faces -Z.
   def pivot=i==4 ? [0.0,0.0,0.0] : _pivot(i)
   def f64 sign=i==3 ? 1.0 : -1.0
   def m=matrix.mat4_identity()
   for k in range(3) {
      m[2+k]= -sign*float(r[k])
      m[6+k]=float(u[k])
      m[10+k]=sign*float(f[k])
      m[14+k]=float(p[k])-float(m[2+k])*float(pivot[0])-float(m[6+k])*float(pivot[1])-float(m[10+k])*float(pivot[2])
   }
   gfx.set_model_matrix(matrix.mat4_mul(world,m))
   gfx.set_unlit(false)
   mut bool shown=false
   for part in parts {
      if is_dict(part.get("mesh",0)) && gfx.draw_mesh(part["mesh"]) { shown=true }
   }
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
   shown
}

;; Health pickups as the first-aid case from Medkit.glb (a local
;; placeholder: 0.36 m wide, base at the origin), turning where the gem
;; floats; the case is lowered by half its height so it centres there.
fn _medkits(dict d,f64 now,list world) {
   def all=pickups.spots()
   mut int i=0
   while i<all.len {
      if int(all[i][0])==pickups.HEALTH {
         def at=pickups.pose(d,i,now)
         if at.len==5 {
            def f64 s=float(at[3]),a=float(at[4])
            def r=[cos(a)*s,0.0,sin(a)*s],u=[0.0,s,0.0],f=[-sin(a)*s,0.0,cos(a)*s]
            _=_model(15,[float(at[0]),float(at[1])-0.11*s,float(at[2])],r,u,f,world)
         }
      }
      i+=1
   }
}

;; NY_HAND_DEBUG=1 overlay (riggait records b["hand_debug"]): per hand a
;; cross at the wrist target (cyan support, magenta trigger), a line from
;; the posed wrist to it coloured by the miss (green < 1 cm, amber < 3 cm,
;; red beyond), and the palm direction (white, 7 cm). The grip frame shows
;; as right/up/ahead axes (red/green/blue). Twice a second the console gets
;; `[handdbg] tool support_mm trigger_mm`.
mut f64 _hand_debug_said=0.0

fn _hand_debug(dict d,dict b) {
   def rec=b.get("hand_debug",{})
   if !rec.get("armed",false) { return }
   def grip=b.get("grip",[])
   if grip.len==4 {
      def p=grip[0]
      solid.line(p,_at(p,grip[1],0.08),[1.0,0.15,0.1,1.0],0.004)
      solid.line(p,_at(p,grip[2],0.08),[0.2,1.0,0.25,1.0],0.004)
      solid.line(p,_at(p,grip[3],0.16),[0.2,0.45,1.0,1.0],0.004)
   }
   mut list miss=[]
   mut list flags_seen=[]
   for side in ["support","trigger"] {
      if !rec.contains(side+"_t") || !rec.contains(side+"_at") { miss=miss.append(-1.0) continue }
      def t=rec[side+"_t"],palm=rec[side+"_palm"],at=rec[side+"_at"]
      mut list tint=[1.0,0.2,0.9,1.0]
      if side=="support" { tint=[0.1,0.95,1.0,1.0] }
      for axis in [[1.0,0.0,0.0],[0.0,1.0,0.0],[0.0,0.0,1.0]] { solid.line(_at(t,axis,-0.02),_at(t,axis,0.02),tint,0.003) }
      def gap=v.vsub(t,at)
      def f64 far=sqrt(v.vdot(gap,gap))
      mut list colour=[1.0,0.1,0.1,1.0]
      if far<0.01 { colour=[0.2,1.0,0.3,1.0] } elif far<0.03 { colour=[1.0,0.75,0.1,1.0] }
      solid.line(at,t,colour,far<0.01 ? 0.002 : 0.004)
      if v.vdot(palm,palm)>1e-8 { solid.line(t,_at(t,v.vunit(palm),0.07),[1.0,1.0,1.0,1.0],0.002) }
      miss=miss.append(far*1000.0)
      ;; Pose check: the arm drawn shoulder-elbow-hand, red when flagged.
      if rec.contains(side+"_elbow") {
         mut list flags=rec.get(side+"_flags",[])
         def arm=flags.len>0 ? [1.0,0.1,0.1,1.0] : [0.85,0.85,0.85,1.0]
         solid.line(rec[side+"_shoulder"],rec[side+"_elbow"],arm,0.003)
         solid.line(rec[side+"_elbow"],at,arm,0.003)
         if far>=0.03 { flags=flags.append("off contact "+to_str(int(far*1000.0))+" mm") }
         flags_seen=flags_seen.append(side+": "+(flags.len>0 ? join(flags,", ") : "ok"))
      }
   }
   def f64 now=float(d.get("lab_time",0.0))
   if now-_hand_debug_said>0.5 || now<_hand_debug_said {
      _hand_debug_said=now
      print("[handdbg] tool",d.get("held",-1),"support_mm",miss[0],"trigger_mm",miss[1])
      if flags_seen.len>0 { print("[posecheck] tool",d.get("held",-1),join(flags_seen,"; "),"swing",int(float(rec.get("support_swing",0.0))),int(float(rec.get("trigger_swing",0.0)))) }
   }
}

fn _at(list p,list axis,f64 length) list { v.vadd(p,v.vscale(axis,length)) }

;; The silhouette target from Target.glb (a local placeholder, built at
;; world scale with its base at the origin) follows the hinge pose: its up
;; axis runs foot to head, its width shoulder to shoulder.
fn _same16(any a,list b) bool {
   if !is_list(a) || a.len!=b.len { return false }
   for k in range(a.len) { if float(a[k])!=float(b[k]) { return false } }
   true
}

fn _mannequin(dict target,list world) bool {
   def points=target["points"]
   if _models.len<4 { return false }
   def parts=_models[3].get("parts",[])
   if parts.len==0 { return false }
   ;; Idle targets only change when the simulation takes ownership.
   ;; Cache in model space so the scene transform stays independent.
   mut list m=target.get("rest_matrix",[])
   def pose=target.get("pose",[])
   def bool down=pose.len==2
   if down {
      ;; One rigid board, so its frame is always sound.
      def q=pose[1]
      def r=qrotate(q,[0.0,0.0,1.0]),u=qrotate(q,[0.0,1.0,0.0])
      def f=v.vcross(r,u)
      def f64 s=1.0
      def base=_at(pose[0],u,-0.952)
      m=matrix.mat4_identity()
      for k in range(3) {
         m[2+k]=float(r[k])*s
         m[6+k]=float(u[k])*s
         m[10+k]=float(f[k])*s
         m[14+k]=float(base[k])
      }
   } elif m.len==0 {
      def spine=v.vsub(points[2],points[0])
      if v.vdot(spine,spine)<0.0001 { return false }
      def u=v.vunit(spine)
      def side=v.vsub(points[5],points[3])
      def flat=v.vsub(side,v.vscale(u,v.vdot(side,u)))
      if v.vdot(flat,flat)<0.0001 { return false }
      def r=v.vunit(flat)
      def f=v.vcross(r,u)
      def f64 s=1.0
      def base=_at(points[0],u,-1.01)
      m=matrix.mat4_identity()
      for k in range(3) {
         m[2+k]=float(r[k])*s
         m[6+k]=float(u[k])*s
         m[10+k]=float(f[k])*s
         m[14+k]=float(base[k])
      }
      target["rest_matrix"]=m
   }
   def placed=matrix.mat4_mul(world,m)
   gfx.set_unlit(false)
   mut bool shown=false
   ;; The part matrices only change with the target's pose or the scene
   ;; transform: keep them on the target instead of two multiplies a part.
   mut list mats=target.get("part_mats",[])
   if mats.len!=parts.len || !_same16(target.get("part_mats_of",[]),placed) {
      mats=[]
      for part in parts { mats=mats.append(is_dict(part.get("mesh",0)) ? matrix.mat4_mul(placed,part["target_local"]) : []) }
      target["part_mats"]=mats
      target["part_mats_of"]=placed
   }
   mut int pi=0
   for part in parts {
      def pm=mats[pi]
      pi+=1
      if !is_dict(part.get("mesh",0)) { continue }
      ;; Vertices are in the file's centimetres; the part's node matrix
      ;; (0.01 scale and the Z-up turn) brings them to the 1.38 m pose.
      gfx.set_model_matrix(pm)
      if gfx.draw_mesh(part["mesh"]) { shown=true }
   }
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
   shown
}

fn _box(list p,list right,list up,list ahead,f64 w,f64 h,f64 depth,list color) {
   ;; Written straight into the solid batch: the list version built about
   ;; 30 small lists a box, the largest share of the frame's garbage.
   solid.box(p,right,up,ahead,w,h,depth,color)
}

fn _mine_block(dict d,dict b) {
   def list frame=b.get("mine_grip",[])
   if frame.len!=4 || !bool(d.get("mine_ready",false)) { return }
   def list tone=d.get("mine_color",[0.58,0.76,0.82,1.0])
   _box(frame[0],frame[1],frame[2],frame[3],0.24,0.24,0.24,
      [float(tone[0]),float(tone[1]),float(tone[2]),1.0])
}

;; Local origin is the centre of the receiver. Keep the rear sight open
;; and the front post just below the camera ray at full aim.
;; Use the same receiver frame for the shouldered and loose optic.
fn _scope(list p,list r,list u,list f,list world) {
   _=_model(4,p,r,u,f,world)
}

fn _still(dict group) {
   "Matrices of the closed weapon, taken once from the end of its clip or from the bind pose."
   def data=group["clip"]
   def sample=gltf.gltf_animation_count(data)>0 ? gltf.gltf_sample_animation(data,0,float(group["duration"])-0.00001) : {}
   group["still"]=gltf.gltf_rebuild_animated_mats(data,sample)
}

;; Pose the moving parts. Slide, bolt, handle and magazine come from the
;; service motion; nothing here plays a clip.
fn _animate(dict group,dict item,int i,dict d,bool held,int slot= -1) {
   if !group.contains("clip") { return }
   if !group.contains("still") { _still(group) }
   def a=item.get("hold",{}).get("anatomy",{})
   def f64 flash=held ? float(d["flash"]) : 0.0
   ;; The bolt slams back in the first quarter of the cycle and the spring
   ;; carries it home, slowing as it chambers. It stays back on empty.
   def f64 beat=1.0-flash/0.085
   def f64 home=(beat-0.26)/0.74
   mut f64 stroke=flash>0.0 ? (beat<0.26 ? sin(6.04152433*beat) : (1.0-home*home*(3.0-2.0*home))) : 0.0
   def job=held ? d.get("job",{}) : {}
   def bool open_=int(item.get("rounds",1))==0 || (job.len>0 && !job["closed"])
   if open_ && (flash<=0.0 || beat>=0.26) { stroke=1.0 }
   ;; Close over a few frames instead of in one.
   def f64 last=float(item.get("stroke",0.0))
   if !open_ && flash<=0.0 && last>0.0 { stroke=high(0.0,last-gfx.get_frame_time()/0.045) }
   item["stroke"]=stroke
   def f64 handle=held ? float(d.get("handle",0.0)) : 0.0
   ;; A bigger magazine attachment shows: Extended is longer, the Drum fat.
   def list shape=attach.mag_shape(d,slot)
   def f64 along=float(shape[0]),across=float(shape[1])
   _stock(group,i,slot>=0 ? attach.stock(d,slot) : "Fixed")
   def list mag=_sized(job.len>0 ? job["mag"] : service.seated(),a,along,across)
   def bool shown=job.len>0 ? job["shown"] : !item.get("bare",false)
   def key=[stroke,handle,mag[3][0],mag[3][1],mag[3][2],mag[0][0],mag[1][1],mag[2][2],shown ? 1.0 : 0.0,along,across,group.get("stock_on","Fixed")]
   if group.get("key",[])==key { return }
   group["key"]=key
   def list drawn=a.get("pull",false) ? group["handle"] : []
   def mats=service.parts(group["still"],a,_pivot(i),1.0,mag,shown,stroke*(i==0 ? 0.0547 : 0.09),handle*0.085,drawn)
   def cache=dict(4)
   for part in group["parts"] { _=gltf.gltf_apply_skinning(part,group["clip"],mats,cache) }
   gltf.gltf_free_skin_mats_cache(cache)
}

;; Stock swaps on the rifle meshes. Each stock is the part of the skinned
;; mesh behind the pistol grip (mesh +z is rearward on the Mk18 and FAL;
;; the cuts are read off their side views). The skin rebuilds from its bind
;; copy every pose, so a swap rewrites those bind positions once, from a
;; kept original: Collapsed slides the Mk18 stock 6 cm up its tube (the
;; first 10 cm behind the cut close up to 4), Folded turns the FAL's Para
;; stock half a turn about its hinge so it lies along the right of the
;; receiver, Stockless gathers every stock vertex into one point inside the
;; receiver's rear. The pistol grip's heel reaches past the cut and stays.
fn _stock_cut(int i) f64 { i==1 ? 0.10 : (i==2 ? 0.095 : 1e9) }

fn _in_stock(int i,f64 y,f64 z) bool {
   def f64 cut=_stock_cut(i)
   z>cut && !(y< -0.035 && z<cut+0.035)
}

fn _stock(dict group,int i,str option) {
   if i<1 || i>2 || !group.contains("parts") { return }
   if to_str(group.get("stock_on","Fixed"))==option { return }
   def f64 cut=_stock_cut(i)
   for part in group["parts"] {
      def ptr bind=part.get("skin_bind_vptr",0)
      def int n=int(part.get("skin_vcnt",part.get("vcnt",0)))
      if !bind || n<=0 { continue }
      if !part.contains("stock_keep") {
         def ptr keep=malloc(n*VERTEX_STRIDE)
         if !keep { continue }
         __copy_mem(keep,bind,n*VERTEX_STRIDE)
         part["stock_keep"]=keep
      }
      def ptr keep=part["stock_keep"]
      __copy_mem(bind,keep,n*VERTEX_STRIDE)
      if option=="Fixed" { continue }
      for k in range(n) {
         def ptr q=bind+k*VERTEX_STRIDE
         def f64 z=load32_f32(q,OFF_Z)
         if !_in_stock(i,load32_f32(q,OFF_Y),z) { continue }
         if option=="Folded" {
            ;; Half a turn about the vertical hinge axis at (x 0.03, z cut).
            store32_f32(q,0.06-load32_f32(q,OFF_X),OFF_X)
            store32_f32(q,2.0*cut-z,OFF_Z)
            for o in [24,36] {
               store32_f32(q,0.0-load32_f32(q,o),o)
               store32_f32(q,0.0-load32_f32(q,o+8),o+8)
            }
         } elif option=="Collapsed" {
            def f64 t=z-cut
            store32_f32(q,t<0.10 ? cut+t*0.4 : z-0.06,OFF_Z)
         } else {
            store32_f32(q,0.0,OFF_X)
            store32_f32(q,0.02,OFF_Y)
            store32_f32(q,cut-0.02,OFF_Z)
         }
      }
   }
   group["stock_on"]=option
}

;; A magazine pose scaled about the magazine's top, where it meets the
;; well: `along` its long axis, `across` the other two. The anatomy's
;; centre, axis and half size live in the same frame as the pose.
fn _sized(list mag,dict a,f64 along,f64 across) list {
   if (along==1.0 && across==1.0) || !a.contains("axis") { return mag }
   def f64 ax=float(a["axis"][0]),ay=float(a["axis"][1]),az=float(a["axis"][2])
   def f64 half=float(a["half"][1])
   def list top=[float(a["centre"][0])+ax*half,float(a["centre"][1])+ay*half,float(a["centre"][2])+az*half]
   def list axis=[ax,ay,az]
   def f64 lift=(along-across)*(ax*float(top[0])+ay*float(top[1])+az*float(top[2]))
   ;; S = across*I + (along-across)*axis axis^T; the pose runs after S.
   mut list rows=[]
   for j in range(3) {
      mut list r=[0.0,0.0,0.0]
      for k in range(3) {
         def f64 skj=(k==j ? across : 0.0)+(along-across)*float(axis[k])*float(axis[j])
         for c in range(3) { r[c]=float(r[c])+float(mag[k][c])*skj }
      }
      rows=rows.append(r)
   }
   mut list t=[float(mag[3][0]),float(mag[3][1]),float(mag[3][2])]
   for k in range(3) {
      def f64 dk=float(top[k])-across*float(top[k])-lift*float(axis[k])
      for c in range(3) { t[c]=float(t[c])+float(mag[k][c])*dk }
   }
   rows.append(t)
}

;; The magazine on its own, for the ones that fall. Vertices move to its
;; own axes: right, long axis, and their cross product, about its centre.
fn _spare(dict group,int i) list {
   def a=group["hold"].get("anatomy",{})
   mut list out=[]
   if a.len==0 { return out }
   def data=group["clip"],s=geometry.soup(group["clip"])
   def pick=geometry.part(data,s,a["mag"])
   def ptr ix=pick[0]
   def int faces=int(pick[1])
   def c=a["centre"],pivot=_pivot(i)
   def f64 sign=1.0
   def y=[float(a["axis"][0]),float(a["axis"][1]),-float(a["axis"][2])],z=v.vcross([1.0,0.0,0.0],[float(a["axis"][0]),float(a["axis"][1]),-float(a["axis"][2])])
   mut int first=0
   for part in group["parts"] {
      def int count=int(part.get("vcnt",0))
      def ptr from=part["vptr"]
      mut int n=0
      for f in range(faces) { def int k=i32buf_load(ix,f*3) if k>=first && k<first+count { n+=1 } }
      if n>0 {
         def int bytes=n*3*VERTEX_STRIDE
         def ptr to=malloc(bytes)
         mut int at=0
         for f in range(faces) {
            def int k=i32buf_load(ix,f*3)
            if k<first || k>=first+count { continue }
            for j in range(3) {
               def int v=i32buf_load(ix,f*3+j)-first
               if v<0 || v>=count { continue }
               def ptr q=to+at*VERTEX_STRIDE
               def ptr p=from+v*VERTEX_STRIDE
               __copy_mem(q,p,VERTEX_STRIDE)
               def f64 px=sign*(load32_f32(p,OFF_X)-float(pivot[0]))-float(c[0]),py=load32_f32(p,OFF_Y)-float(pivot[1])-float(c[1]),pz=sign*(load32_f32(p,OFF_Z)-float(pivot[2]))+float(c[2])
               store32_f32(q,px,OFF_X)
               store32_f32(q,py*float(y[1])+pz*float(y[2]),OFF_Y)
               store32_f32(q,py*float(z[1])+pz*float(z[2]),OFF_Z)
               for turn in range(2) {
                  def int o=turn==0 ? 24 : 36
                  def f64 nx=sign*load32_f32(p,o),ny=load32_f32(p,o+4),nz=sign*load32_f32(p,o+8)
                  store32_f32(q,nx,o)
                  store32_f32(q,ny*float(y[1])+nz*float(y[2]),o+4)
                  store32_f32(q,ny*float(z[1])+nz*float(z[2]),o+8)
               }
               at+=1
            }
         }
         def mesh=gfx.mesh_create_cpu(to,at,false,{})
         if is_dict(mesh) {
            mesh["tex_id"]=int(part.get("tex_id",-1))
            mesh["vc_mode"]=int(part.get("vc_mode",0))
            if part.contains("material_slab") { mesh["material_slab"]=part.get("material_slab") }
            mesh["base_color_u32"]=part["base_color_u32"]
            mesh["material_u32"]=part["material_u32"]
            out=out.append(mesh)
         }
      }
      first+=count
   }
   free(ix)
   geometry.release(s)
   out
}

fn _placed(list p,list q,list world,list scale=[1.0,1.0,1.0]) {
   def x=qrotate(q,[1.0,0.0,0.0]),y=qrotate(q,[0.0,1.0,0.0]),z=qrotate(q,[0.0,0.0,1.0])
   def m=matrix.mat4_identity()
   def f64 sx=float(scale[0]),sy=float(scale[1]),sz=float(scale[2])
   for k in range(3) { m[2+k]=float(x[k])*sx m[6+k]=float(y[k])*sy m[10+k]=float(z[k])*sz m[14+k]=float(p[k]) }
   gfx.set_model_matrix(matrix.mat4_mul(world,m))
}

fn _litter(dict d,list world) {
   if !d.contains("loose") { return }
   def set=d["loose"]
   gfx.set_unlit(false)
   for item in set["items"] {
      def str kind=to_str(item["kind"])
      if !startswith(kind,"mag") { continue }
      def int i=int(atoi(kind[3]))
      if i<0 || i>2 { continue }
      def group=_models[i]
      if !group.contains("clip") { continue }
      ;; Spare magazines only exist once one is dropped; build the mesh lazily.
      if !group.contains("spare") { group["spare"]=_spare(group,i) }
      def at=loose.frame(set,int(item["id"]))
      if at.len!=2 { continue }
      ;; An Extended or Drum magazine falls at the size it was drawn in the gun.
      _placed(at[0],at[1],world,item.get("scale",[1.0,1.0,1.0]))
      for mesh in group["spare"] { _=gfx.draw_mesh(mesh) }
   }
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
}

fn prepare() {
   "Upload practice assets once on the render thread, before taking input."
   if _models.len==0 {
      mut list all=[]
      for i in range(19) { all=all.append(_load(i)) }
      _models=all
   }
}

mut f64 _burn_seen=0.0

;; As the scope comes up, the eyepiece settles onto the camera axis, so the
;; tube, the reticle and the view centre are concentric at full power. A
;; real eye finds the exit pupil the same way; the weapon still recoils and
;; sways underneath, and the tube follows it again as the aim is let go.
fn _eyepiece(int slot,dict d,dict b,list p,list r,list u,list f,list world) {
   def f64 o=float(b.get("optic",0.0))
   def f64 w0=low(1.0,high(0.0,(o-0.25)/0.6))
   def f64 w=w0*w0*(3.0-2.0*w0)
   if w<=0.0 || !d.contains("eye") {
      _scope(p,r,u,f,world)
      return
   }
   def eye=d["eye"],fc=d["forward"],rc=d["right"]
   def uc=v.vcross(rc,fc)
   def f64 h=0.118
   def axis=_at(p,u,h)
   def f64 depth=v.vdot(v.vsub(axis,eye),fc)
   def aligned=_at(_at(eye,fc,depth),uc,-h)
   def pp=_at(p,v.vsub(aligned,p),w)
   def ff=v.vunit(_at(f,v.vsub(fc,f),w)),rr0=_at(r,v.vsub(rc,r),w)
   def uu=v.vunit(v.vcross(rr0,ff)),rr=v.vunit(v.vcross(ff,uu))
   ;; Ridge keeps its real scope while it rises to the eye, its tube axis
   ;; (0.072 m above the receiver) brought onto the view axis; the lens view
   ;; takes over only for the last of the aim.
   if o<SCOPE_LENS {
      _scope(_at(pp,uu,(h-0.072)*w),rr,uu,ff,world)
      return
   }
   if lens_enabled() {
      ;; The lens magnifies a copy of the finished frame, so the tube is
      ;; drawn at the end of `draw`, after everything it may show.
      _lens_req=[slot,pp,rr,uu,ff,w,float(b.get("zoom",1.0))]
      return
   }
   _glass(slot,pp,rr,uu,ff,w)
}

def f64 SCOPE_LENS=0.88

;; Physical scope: the world keeps a mild zoom (the square root of the
;; scope's power) and the lens shows the rest, magnifying a copy of the
;; frame about its own centre. NY_SCOPE_LENS=0 zooms the whole view instead.
mut list _lens_req=[]

fn lens_enabled() bool { tuning.lens_view() && gfx.vk_available() }

fn _lens(list req,list world) {
   def int slot=int(req[0])
   def list p=req[1],r=req[2],u=req[3],f=req[4]
   def f64 w=float(req[5]),zoom=high(1.0,float(req[6]))
   def f64 power=slot==3 ? tuning.ridge_zoom : tuning.scope_zoom
   def f64 mag=high(1.0,power/zoom)
   def axis=_at(p,u,0.118)
   def front=_at(axis,f,-0.043)
   def f64 radius=0.033*(slot==2 ? high(1.0,tuning.ridge_zoom/high(1.0,tuning.scope_zoom)) : 1.0)
   gfx.set_model_matrix(world)
   def c=gfx.project_px(float(front[0]),float(front[1]),float(front[2]))
   def er=_at(front,r,radius),eu=_at(front,u,radius)
   def a=gfx.project_px(float(er[0]),float(er[1]),float(er[2]))
   def e=gfx.project_px(float(eu[0]),float(eu[1]),float(eu[2]))
   def vp=gfx.line_view_proj()
   def fb=gfx.framebuffer_size_f64(960.0,540.0)
   def f64 vw=float(fb[0]),vh=float(fb[1])
   if c.len==3 && a.len==3 && e.len==3 && vw>=1.0 && vh>=1.0 && gfx.renderer_capture_scene_color_resume_pass() {
      def int tex=vk_pass.scene_color_capture_texture_id()
      def f64 cx=float(c[0]),cy=float(c[1])
      def f64 ra=sqrt((float(a[0])-cx)*(float(a[0])-cx)+(float(a[1])-cy)*(float(a[1])-cy))
      def f64 re=sqrt((float(e[0])-cx)*(float(e[0])-cx)+(float(e[1])-cy)*(float(e[1])-cy))
      def f64 rad=high(ra,re)
      def int sides=64
      def ptr fan=tex>0 && rad>1.0 ? zalloc(sides*3*64) : 0
      if fan {
         defer { free(fan) }
         def white=gfx.color_pack(1.0,1.0,1.0,1.0)
         def f64 shrink=1.0/mag
         for j in range(sides) {
            def f64 t0=6.283185307*float(j)/float(sides),t1=6.283185307*float(j+1)/float(sides)
            def ptr q=ptr_add(fan,j*192)
            gfx.push_vertex(q,cx,cy,0.0,cx/vw,cy/vh,white)
            gfx.push_vertex(ptr_add(q,64),cx+rad*cos(t0),cy+rad*sin(t0),0.0,(cx+rad*shrink*cos(t0))/vw,(cy+rad*shrink*sin(t0))/vh,white)
            gfx.push_vertex(ptr_add(q,128),cx+rad*cos(t1),cy+rad*sin(t1),0.0,(cx+rad*shrink*cos(t1))/vw,(cy+rad*shrink*sin(t1))/vh,white)
         }
         for i in range(sides*3) { store32(fan,tex,i*64+60) }
         gfx.set_ortho_2d(0.0,vw,vh,0.0)
         _=gfx.set_blend_mode(0)
         _=gfx.draw_vertices(fan,sides*3,tex)
         if cmn.env_truthy("NY_SCOPE_TRACE") { print("[scope] lens at",cx,cy,"radius",rad,"mag",mag,"world zoom",zoom) }
      }
      _=gfx.renderer_clear_scene_color_capture()
      if vp { gfx.set_view_proj(vp,true) }
      gfx.set_model_matrix(world)
      gfx.set_unlit(true)
   }
   _glass(slot,p,r,u,f,w)
   solid.flush()
}

;; The lens view at full aim, in receiver space: the tube, the ocular rim
;; and an etched duplex reticle with mil dots and a lit centre. Until then
;; the Scope model is drawn. `w` is how settled the eye is:
;; the mount below the tube is only drawn while the scope is down.
fn _glass(int slot,list p,list r,list u,list f,f64 w) {
   def bool long=true
   def axis=_at(p,u,long ? 0.118 : 0.092)
   def rear=_at(axis,f,long ? -0.183 : -0.092)
   def front=_at(axis,f,long ? -0.043 : -0.033)
   ;; The 2.8x scope widens its exit pupil so the lens fills as much of the
   ;; view as the 5x one does at its higher power.
   def f64 radius=0.033*(slot==2 ? high(1.0,tuning.ridge_zoom/high(1.0,tuning.scope_zoom)) : 1.0)
   def metal=[0.078,0.094,0.10,1.0],black=[0.014,0.022,0.024,1.0],rim=[0.16,0.18,0.19,1.0]
   if w<0.5 { _box(_at(_at(axis,f,long ? -0.09 : -0.06),u,-0.05),r,u,f,0.034,0.048,0.068,metal) }
   mut list prev=r
   def int sides=48
   for j in range(sides) {
      def f64 a=6.283185307*float(j+1)/float(sides)
      def dir=_at(v.vscale(r,cos(a)),u,sin(a))
      def a0=_at(rear,prev,radius),a1=_at(rear,dir,radius)
      def b0=_at(front,prev,radius),b1=_at(front,dir,radius)
      def c0=_at(rear,prev,radius+0.009),c1=_at(rear,dir,radius+0.009)
      solid.quad(a0,a1,b1,b0,black)
      solid.quad(c0,c1,a1,a0,metal)
      ;; A thin lit bevel on the ocular so the rim reads as machined.
      solid.quad(_at(rear,prev,radius+0.0012),_at(rear,dir,radius+0.0012),a1,a0,rim)
      solid.quad(c1,c0,_at(front,prev,radius+0.009),_at(front,dir,radius+0.009),metal)
      prev=dir
   }
   def lit=[1.0,0.22,0.05,1]
   def f64 thin=long ? 0.00020 : 0.00016
   if long {
      ;; Duplex: heavy posts from the edge to 40% in, a fine cross inside.
      for side in [-1.0,1.0] {
         for dir in [r,u] {
            solid.line(_at(front,dir,side*radius*0.40),_at(front,dir,side*radius),black,0.0011)
            solid.line(_at(front,dir,side*0.0006),_at(front,dir,side*radius*0.40),black,thin)
            ;; Mil dots on both arms.
            for k in range(1,5) {
               def dot=_at(front,dir,side*float(k)*0.0034)
               solid.line(_at(dot,dir,-0.00035),_at(dot,dir,0.00035),black,0.0007)
            }
         }
      }
      solid.line(_at(front,r,-0.00028),_at(front,r,0.00028),lit,0.00056)
   }
}

fn _sleeve(list p,list r,list u,list f,f64 radius,f64 length,list tint) {
   mut list last=_at(p,r,radius)
   for i in range(12) {
      def f64 a=6.283185307*float(i+1)/12.0
      def at=_at(_at(p,r,radius*cos(a)),u,radius*sin(a))
      solid.quad(last,at,_at(at,f,length),_at(last,f,length),v.vscale(tint,0.77+0.22*sin(a)))
      solid.triangles([p,last,at],v.vscale(tint,0.70))
      last=at
   }
}

;; An oil drum: red steel, two rolled hoops, a yellow hazard band and a dark
;; lid. It flickers warm while it burns.
fn _barrel(dict barrel,f64 time,list world) {
   def p=barrel["p"]
   def f64 rr=training.BARREL_R,hh=training.BARREL_H
   ;; Drawn in the drum's own frame: it can roll and lie on its side.
   def q=barrel.get("q",[0.0,0.0,0.0,1.0])
   def r=qrotate(q,[1.0,0.0,0.0]),u=qrotate(q,[0.0,0.0,1.0]),up=qrotate(q,[0.0,1.0,0.0])
   def bool lit=barrel["lit"]
   def f64 glow=lit ? 0.18+0.12*sin(time*31.0)+0.08*sin(time*17.0) : 0.0
   def red=[0.66+glow,0.13+glow*0.5,0.09,1.0]
   ;; Barrel.glb (a local placeholder, base at the origin, up +Y) replaces
   ;; the drawn drum; a lit drum adds a flickering hazard band on top.
   if _models.len>5 && _model(5,p,r,up,v.vscale(u,-1.0),world) {
      if lit { _sleeve(_at(p,up,hh*0.46),r,u,up,rr+0.012,0.07,[0.95+glow,0.55+glow,0.12,1.0]) }
      return
   }
   _sleeve(p,r,u,up,rr,hh,red)
   for k in [0.22,0.74] { _sleeve(_at(p,up,hh*k),r,u,up,rr+0.010,0.035,[0.30+glow,0.08,0.06,1.0]) }
   _sleeve(_at(p,up,hh*0.46),r,u,up,rr+0.004,0.085,[0.92+glow*0.4,0.74,0.16,1.0])
   _sleeve(_at(p,up,hh),r,u,v.vscale(up,-1.0),rr,0.012,[0.22,0.20,0.19,1.0])
}

;; Model index of an attachment file stem, or -1.
fn _part(str file) int {
   def names=["Suppressor","SuppressorShort","Brake","FlashHider","Laser","Light","OpticDot","OpticMini","OpticBox"]
   for k in range(names.len) { if names[k]==file { return 6+k } }
   -1
}

;; The attachments fitted to a gun, on its own frame: the muzzle device on
;; the bore crown and the rail piece under the slide or handguard. A laser
;; also draws its beam while the gun is held.
fn _fitted(dict d,int slot,list p,list r,list u,list f,bool imported,bool held,list tint,list world) {
   if slot<0 || slot>3 { return }
   def crown=training.muzzle([p,r,u,f],slot,imported)
   ;; The held gun's mount points, for the labels of the inspect view.
   if held {
      def op=attach.optic_point(slot),mp=attach.mount_point(slot)
      mut list marks=[["Muzzle",crown],["Optic",_at(_at(_at(p,r,float(op[0])),u,float(op[1])),f,float(op[2]))],
         ["Rail",_at(_at(_at(p,r,float(mp[0])),u,float(mp[1])),f,float(mp[2]))]]
      ;; The stock, 0.2 m behind the grip on the rifles.
      if slot>0 { marks=marks.append(["Stock",_at(_at(p,u,0.0),f,-0.22)]) }
      d["mount_marks"]=marks
   }
   def muzzle=attach.fitted(d,slot,"Muzzle")
   def int tool=int(muzzle.get("tool",0))
   if tool>0 { _attachment(tool,crown,r,u,f,tint) }
   else {
      def int k=_part(to_str(muzzle.get("file","")))
      if k>=0 && _models.len>k { _=_model(k,crown,r,u,f,world) }
   }
   ;; A reflex sight on the slide or receiver top.
   def int ko=_part(attach.optic_file(d,slot))
   if ko>=0 && _models.len>ko {
      def op=attach.optic_point(slot)
      _=_model(ko,_at(_at(_at(p,r,float(op[0])),u,float(op[1])),f,float(op[2])),r,u,f,world)
   }
   def rail=attach.fitted(d,slot,"Rail")
   def int k=_part(to_str(rail.get("file","")))
   if k>=0 && _models.len>k {
      def mp=attach.mount_point(slot)
      def at=_at(_at(_at(p,r,float(mp[0])),u,float(mp[1])),f,float(mp[2]))
      _=_model(k,at,r,u,f,world)
      if held && to_str(rail["name"])=="Laser" {
         def eye=_at(_at(at,u,-0.016),f,0.072)
         solid.line(eye,_at(eye,f,30.0),[1.0,0.08,0.05,0.85],0.0018)
      }
   }
}

fn _attachment(int tool,list tip,list r,list u,list f,list tint) {
   ;; A utility device on the bore crown, so the tool still reads as the
   ;; gun: a barrel extension, a ring and a head in the tool's own colour
   ;; (Gravity cyan, Gates violet, Grapple amber), long enough to clear the
   ;; handguard in first person.
   def black=[0.045,0.05,0.055,1],steel=[0.30,0.33,0.36,1]
   def list glow=tool==attach.GRAVITY ? [0.30,0.78,1.0,1] : (tool==attach.GATES ? [0.70,0.42,1.0,1] : (tool==attach.GRAPPLE ? [1.0,0.66,0.16,1] : tint))
   _sleeve(tip,r,u,f,0.0125,0.060,black)
   _sleeve(_at(tip,f,0.034),r,u,f,0.0136,0.006,glow)
   def head=_at(tip,f,0.060)
   if tool==attach.GRAPPLE {
      ;; Grapple: a spear with three claws folded back along it.
      _sleeve(head,r,u,f,0.0095,0.028,steel)
      def point=_at(head,f,0.050)
      solid.line(_at(head,f,0.026),point,steel,0.012)
      solid.line(_at(point,f,-0.006),point,glow,0.006)
      for i in range(3) {
         def f64 a=6.2831853*float(i)/3.0+0.5236
         def axis=_at(v.vscale(r,cos(a)),u,sin(a))
         def root=_at(head,f,0.026)
         def bend=_at(_at(root,axis,0.017),f,-0.006)
         solid.line(root,bend,black,0.007)
         solid.line(bend,_at(_at(bend,axis,0.005),f,-0.018),black,0.006)
      }
   } elif tool==attach.LAUNCHER {
      ;; Launcher: a fat olive tube over the crown with a dark mouth.
      def olive=[0.36,0.40,0.24,1]
      _sleeve(_at(tip,f,-0.04),r,u,f,0.030,0.15,olive)
      _sleeve(_at(tip,f,0.10),r,u,f,0.032,0.012,black)
      _sleeve(_at(tip,f,-0.02),r,u,f,0.031,0.006,tint)
   } elif tool==attach.GATES {
      ;; Gates: a lit ring held out by three emitter prongs.
      _sleeve(head,r,u,f,0.0150,0.008,steel)
      for i in range(3) {
         def f64 a=6.2831853*float(i)/3.0-1.570796
         def axis=_at(v.vscale(r,cos(a)),u,sin(a))
         solid.line(_at(head,axis,0.012),_at(_at(head,axis,0.019),f,0.030),steel,0.006)
      }
      _sleeve(_at(head,f,0.030),r,u,f,0.021,0.004,glow)
   } else {
      ;; Gravity: a flared emitter bell with a lit throat.
      _sleeve(head,r,u,f,0.016,0.010,steel)
      _sleeve(_at(head,f,0.010),r,u,f,0.021,0.010,steel)
      _sleeve(_at(head,f,0.020),r,u,f,0.026,0.006,steel)
      _sleeve(_at(head,f,0.022),r,u,f,0.019,0.003,glow)
   }
}

;; Rough view cone for immediate-mode props: behind the eye by more than a
;; third-person camera's 6 m, or outside a wide cone, is not drawn. Returns
;; 0 hidden, 1 near (full detail), 2 far (plain shape).
fn _seen(dict d,list p,f64 r) int {
   ;; No list defaults: a literal default is a fresh list on every call.
   def eye=d.get("eye",0),f=d.get("forward",0)
   if !is_list(eye) || !is_list(f) || eye.len!=3 || f.len!=3 { return 1 }
   def f64 dx=float(p[0])-float(eye[0]),dy=float(p[1])-float(eye[1]),dz=float(p[2])-float(eye[2])
   def f64 along=dx*float(f[0])+dy*float(f[1])+dz*float(f[2])
   if along< -6.0-r { return 0 }
   def f64 d2=dx*dx+dy*dy+dz*dz
   def f64 side2=d2-along*along
   def f64 cone=high(0.0,along)*1.9+6.0+r
   if side2>cone*cone { return 0 }
   if d2>90.0*90.0 { return 0 }
   d2>22.0*22.0 ? 2 : 1
}

fn _lab(dict d,list up,ptr tree,list world) {
   def gates=d.get("gates",[]),eye=d.get("eye",[])
   def bool paired=gates.len==2 && gates[0].len==3 && gates[1].len==3
   mut list crates=[]
   def set=d.get("loose",{})
   for item in set.get("items",[]) {
      def str kind=to_str(item["kind"])
      if kind=="crate" || kind=="shard" {
         def at=loose.frame(set,int(item["id"]))
         if at.len!=2 { continue }
         def h=item["half"]
         def int seen=_seen(d,at[0],2.0*float(h[0])+2.0*float(h[1])+2.0*float(h[2]))
         if seen==0 { continue }
         def x=qrotate(at[1],[1.0,0.0,0.0]),y=qrotate(at[1],up),z=qrotate(at[1],[0.0,0.0,1.0])
         def f64 hx=float(h[0])*2.0,hy=float(h[1])*2.0,hz=float(h[2])*2.0
         ;; Shards vary a little in tone, like split boards.
         def f64 tone=kind=="shard" ? 0.88+0.12*float(int(item["id"])%5)/4.0 : 1.0
         _box(at[0],x,y,z,hx,hy,hz,[0.66*tone,0.47*tone,0.27*tone,1])
         if kind=="crate" && seen==1 {
            ;; Dark frame boards along the edges of each face, and a cross brace.
            def list frame=[0.38,0.25,0.13,1]
            for sy in [-1.0,1.0] { for sz in [-1.0,1.0] { _box(_at(_at(at[0],y,sy*(hy*0.5-0.022)),z,sz*(hz*0.5-0.022)),x,y,z,hx+0.006,0.048,0.048,frame) } }
            for sx in [-1.0,1.0] { for sz in [-1.0,1.0] { _box(_at(_at(at[0],x,sx*(hx*0.5-0.022)),z,sz*(hz*0.5-0.022)),x,y,z,0.048,hy+0.006,0.048,frame) } }
            for sx in [-1.0,1.0] { for sy in [-1.0,1.0] { _box(_at(_at(at[0],x,sx*(hx*0.5-0.022)),y,sy*(hy*0.5-0.022)),x,y,z,0.048,0.048,hz+0.006,frame) } }
         }
         continue
      }
      if kind=="grenade" || kind=="stun" {
         def at=loose.frame(set,int(item["id"]))
         if at.len!=2 { continue }
         if _seen(d,at[0],1.0)==0 { continue }
         def x=qrotate(at[1],[1.0,0.0,0.0]),y=qrotate(at[1],up),z=qrotate(at[1],[0.0,0.0,1.0])
         ;; FragGranade.glb and FlashGrenade.glb: local placeholders baked to
         ;; true size and centred (tmp/scratch/glb/bake_nade.py); boxes when absent.
         def bool stun=kind=="stun"
         def int slot=stun ? 17 : 16
         def f64 s=1.0,lift=0.0
         def list mr=[float(x[0])*s,float(x[1])*s,float(x[2])*s],mu=[float(y[0])*s,float(y[1])*s,float(y[2])*s]
         def list mf=[-float(z[0])*s,-float(z[1])*s,-float(z[2])*s]
         if _models.len>slot && _model(slot,_at(at[0],y,-lift*s),mr,mu,mf,world) { continue }
         _box(at[0],x,y,z,0.08,0.11,0.08,stun ? [0.80,0.82,0.86,1] : [0.24,0.30,0.18,1])
         _box(_at(at[0],y,0.06),x,y,z,0.035,0.03,0.035,[0.55,0.56,0.58,1])
         continue
      }
      if kind=="charge" {
         ;; A flat olive brick with a grey detonator and a red light.
         def at=loose.frame(set,int(item["id"]))
         if at.len!=2 { continue }
         if _seen(d,at[0],1.0)==0 { continue }
         def x=qrotate(at[1],[1.0,0.0,0.0]),y=qrotate(at[1],up),z=qrotate(at[1],[0.0,0.0,1.0])
         _box(at[0],x,y,z,0.14,0.05,0.10,[0.36,0.36,0.22,1])
         _box(_at(at[0],y,0.032),x,y,z,0.05,0.016,0.04,[0.30,0.31,0.33,1])
         _box(_at(_at(at[0],y,0.044),x,0.012),x,y,z,0.012,0.010,0.012,[1.0,0.12,0.08,1])
         continue
      }
      if kind!="cube" { continue }
      def at=loose.frame(set,int(item["id"]))
      if at.len!=2 { continue }
      ;; A cube near a gate pair also shows through the other gate.
      if !paired && _seen(d,at[0],1.0)==0 { continue }
      def x=qrotate(at[1],[1.0,0.0,0.0]),y=qrotate(at[1],up),z=qrotate(at[1],[0.0,0.0,1.0])
      ;; Each box draws at its own size (a plank, the tall crate, the stack).
      def hh=item["half"]
      def f64 hx=float(hh[0]),hy=float(hh[1]),hz=float(hh[2])
      if paired {
         mut list corners=[]
         for side in [-hz,hz] {
            def center=_at(at[0],z,side)
            for pair in [[-hx,-hy],[hx,-hy],[hx,hy],[-hx,hy]] {
               corners=corners.append(_at(_at(center,x,pair[0]),y,pair[1]))
            }
         }
         crates=crates.append(corners)
      }
      _box(at[0],x,y,z,hx*2.0,hy*2.0,hz*2.0,[0.16,0.24,0.28,1])
      def f64 band=low(0.048,hy*0.30)
      for sign in [-1.0,1.0] {
         _box(_at(at[0],y,sign*hy*0.655),x,y,z,hx*2.0+0.01,band,hz*2.0+0.01,[0.34,0.87,0.75,1])
      }
   }
   for i in range(gates.len) {
      def gate=gates[i]
      if gate.len==0 { continue }
      if eye.len!=3 { continue }
      def delta=v.vsub(gate[0],eye),forward=d.get("forward",[0.0,0.0,0.0])
      def f64 facing=v.vdot(delta,forward)+1.2
      if v.vdot(delta,gate[1])>=0.0 || facing<0.0 || facing*facing<0.22*v.vdot(delta,delta) { continue }
      ;; Every paired ring shows the view through it: the window projects
      ;; onto the ring's own plane, wall, floor or ceiling.
      def bool walls=paired
      if walls { aperture.draw(i,tree,eye,forward,gate,gates[1-i],crates) }
      def tint=i==0 ? [0.19,0.68,1.0,1] : [1.0,0.54,0.12,1]
      def center=_at(gate[0],gate[1],0.017)
      def n=gate[1],sd=gate[2]
      def long=[float(n[1])*float(sd[2])-float(n[2])*float(sd[1]),float(n[2])*float(sd[0])-float(n[0])*float(sd[2]),float(n[0])*float(sd[1])-float(n[1])*float(sd[0])]
      def deep=paired ? [float(tint[0])*0.22,float(tint[1])*0.22,float(tint[2])*0.22,1] : []
      mut list last=_at(center,gate[2],0.56),rim=_at(center,gate[2],0.605)
      for j in range(48) {
         def f64 a=6.2831853*float(j+1)/48.0
         def point=_at(_at(center,gate[2],0.56*cos(a)),long,1.02*sin(a))
         def outer=_at(_at(center,gate[2],0.605*cos(a)),long,1.065*sin(a))
         solid.quad(last,point,outer,rim,tint)
         if !walls && paired { solid.quad(center,center,point,last,deep) }
         last=point rim=outer
      }
   }
   def f64 t=float(d.get("lab_time",0.0))
   if eye.len==3 && tuning.fx_scale>0.0 && t>=float(d.get("fx_next",0.0)) {
      def f64 dx=float(eye[0])-32.8-island.LAB_DX,dz=float(eye[2])-18.0-island.LAB_DZ
      if dx*dx+dz*dz<900.0 && float(eye[1])<island.DEPTH+6.0 { effects.showcase(t) }
      d["fx_next"]=t+0.12/tuning.fx_scale
   }
}

;; Grapple aim: a diamond facing the player, grown with distance so it
;; reads the same at 3 m and at 24 m.
fn _hook_mark(dict b,list spot) {
   def f64 px=float(spot[0]),py=float(spot[1]),pz=float(spot[2])
   def f64 dx=px-float(b["x"]),dy=py-float(b["y"])-1.42,dz=pz-float(b["z"])
   def f64 dist=sqrt(dx*dx+dy*dy+dz*dz)
   if dist<0.5 { return }
   def f64 flat=sqrt(dx*dx+dz*dz)
   def f64 rx=flat>0.001 ? -dz/flat : 1.0,rz=flat>0.001 ? dx/flat : 0.0
   ;; Pull the mark a hand toward the eye so it never sinks into the rock.
   def f64 back=0.12/dist
   def f64 cx=px-dx*back,cy=py-dy*back,cz=pz-dz*back
   def f64 r=0.022*dist,w=0.0022*dist
   def top=[cx,cy+r,cz],bottom=[cx,cy-r,cz],left=[cx-rx*r,cy,cz-rz*r],right=[cx+rx*r,cy,cz+rz*r]
   def tone=[0.95,0.70,0.29,0.95]
   solid.line(top,right,tone,w) solid.line(right,bottom,tone,w)
   solid.line(bottom,left,tone,w) solid.line(left,top,tone,w)
   def f64 dot=0.25*r
   solid.line([cx,cy-dot,cz],[cx,cy+dot,cz],tone,w*1.6)
}

fn draw(dict state,list world) {
   if _models.len==0 { prepare() }
   def d=state["drill"],b=state["player"]
   def right=[0.0,0.0,-1.0],up=[0.0,1.0,0.0],ahead=[-1.0,0.0,0.0]
   ;; The training range, vault and supplies live under the island in the
   ;; park. Skip their immediate-mode geometry when the eye is on the
   ;; surface; held tools, tracers and crosshair effects still draw.
   def eye_surf=d.get("eye",0)
   mut bool in_halls=false
   if is_list(eye_surf) && eye_surf.len==3 {
      def f64 ex=float(eye_surf[0]),ey=float(eye_surf[1]),ez=float(eye_surf[2])
      in_halls=ey< -3.0 && (island.bunker(ex,ez)<0.5 || (ex+3.0)*(ex+3.0)+(ez+10.1)*(ez+10.1)<=9.0)
   }
   def bool buried_hidden=is_list(eye_surf) && eye_surf.len==3 && !in_halls
   if state.get("lab",false) { _lab(d,up,state.get("tree",0),world) ropes.draw(b) }
   if !buried_hidden { blocks.draw(state,world) }
   def bool medkit=_models.len>15 && _models[15].get("parts",[]).len>0
   if !buried_hidden {
      pickups.draw(d,float(d.get("lab_time",0.0)),medkit)
      if medkit { _medkits(d,float(d.get("lab_time",0.0)),world) }
      capture.draw(d,float(d.get("lab_time",0.0)))
   }
   _hand_debug(d,b)
   if !buried_hidden {
      for p in doors.panels(d) {
         _box([p[0],p[1],p[2]],[1.0,0.0,0.0],up,[0.0,0.0,1.0],float(p[3]),float(p[4]),float(p[5]),[0.42,0.45,0.50,1])
         ;; A handle bar and a bronze edge strip on the leading side.
         if float(p[3])>float(p[5]) {
            _box([float(p[0])-float(p[3])*0.38,float(p[1])-0.05,float(p[2])-0.05],[1.0,0.0,0.0],up,[0.0,0.0,1.0],0.03,0.30,0.03,[0.75,0.62,0.38,1])
            _box([float(p[0])-float(p[3])*0.5+0.02,p[1],p[2]],[1.0,0.0,0.0],up,[0.0,0.0,1.0],0.04,float(p[4]),0.065,[0.66,0.50,0.27,1])
         } else {
            _box([float(p[0])+0.05,float(p[1])-0.05,float(p[2])-float(p[5])*0.38],[1.0,0.0,0.0],up,[0.0,0.0,1.0],0.03,0.30,0.03,[0.75,0.62,0.38,1])
            _box([p[0],p[1],float(p[2])-float(p[5])*0.5+0.02],[1.0,0.0,0.0],up,[0.0,0.0,1.0],0.065,float(p[4]),0.04,[0.66,0.50,0.27,1])
         }
      }
      vault.draw(d,float(d.get("lab_time",0.0)),up)
   }
   ;; Rockets in flight: an olive body along the flight, a hot nozzle and a
   ;; grey smoke line back toward the launch point.
   for rk in d.get("flying",[]) {
      def p=rk["p"],vel=rk["v"]
      def f64 sp=sqrt(float(vel[0])*float(vel[0])+float(vel[1])*float(vel[1])+float(vel[2])*float(vel[2]))
      if sp<1e-6 { continue }
      def f=[float(vel[0])/sp,float(vel[1])/sp,float(vel[2])/sp]
      mut list side=v.vcross(f,up)
      def f64 sl=sqrt(v.vdot(side,side))
      side=sl>1e-4 ? v.vscale(side,1.0/sl) : [1.0,0.0,0.0]
      def top=v.vcross(side,f)
      ;; A flickering motor flame at the tail.
      def f64 age=float(rk.get("t",0.0))
      _box(p,side,top,f,0.07,0.07,0.30,[0.36,0.40,0.24,1])
      _box(_at(p,f,0.17),side,top,f,0.05,0.05,0.05,[0.20,0.20,0.20,1])
      def f64 flick=0.85+0.15*sin(age*91.0)
      _box(_at(p,f,-0.42),side,top,f,0.05*flick,0.05*flick,0.08*flick,[1.0,0.80,0.40,1])
      _box(_at(p,f,-0.50),side,top,f,0.07*flick,0.07*flick,0.10*flick,[1.0,0.48,0.12,1])
      def back=rk["from"]
      def bx=v.vsub(p,back)
      def f64 bl=sqrt(v.vdot(bx,bx))
      solid.line(bl>3.0 ? _at(p,f,-3.0) : back,_at(p,f,-0.55),[0.70,0.70,0.72,1.0],0.035)
   }
   if !buried_hidden { for p in turrets.parts(d) { _box(p[0],p[1],p[2],p[3],float(p[4]),float(p[5]),float(p[6]),p[7]) } }
   if !buried_hidden {
      for p in controls.parts(d) { _box(p[0],p[1],p[2],p[3],float(p[4]),float(p[5]),float(p[6]),p[7]) }
      controls.bodies(d,state)
      for p in gallery.parts(d) { _box(p[0],p[1],p[2],p[3],float(p[4]),float(p[5]),float(p[6]),p[7]) }
      gallery.draw(d)
   }
   if d.contains("eye") { for s in turrets.shots(d) { effects.tracer(d["eye"],s["from"],s["to"],float(s["t"])) } }
   if b.get("hook",false) && !b.get("on_rope",false) && !state.get("fall",{}).get("arena",0) {
      def cable=b["anchor"],grip=b.get("grip",[])
      def start=grip.len==4 && int(d["held"])>=0 ? training.muzzle(grip,int(d["held"]),d["tools"][int(d["held"])].get("imported",false)) :
      b.get("line_start",[float(b["x"]),float(b["y"])+1.06,float(b["z"])])
      solid.line(start,cable,[0.03,0.03,0.035,1.0],0.011)
   }
   def spot=b.get("hook_aim",[])
   if spot.len==3 && !b.get("hook",false) && !state.get("fall",{}).get("arena",0) { _hook_mark(b,spot) }
   ;; Barrels, their fire and the blasts they leave behind.
   def f64 now=float(d.get("lab_time",0.0))
   if !buried_hidden {
      for barrel in d.get("barrels",[]) {
         if float(barrel["gone"])>0.0 { continue }
         _barrel(barrel,now,world)
         if barrel["lit"] { effects.burn(_at(barrel["p"],qrotate(barrel.get("q",[0.0,0.0,0.0,1.0]),[0.0,1.0,0.0]),training.BARREL_H),high(0.0,now-_burn_seen)) }
      }
   }
   _burn_seen=now
   for at in d.get("blasts",[]) { effects.blast(at) }
   d["blasts"]=[]
   for at in d.get("stun_fx",[]) { effects.stun(at) }
   d["stun_fx"]=[]
   mut list targets=d["targets"]
   if buried_hidden { targets=[] }
   for target in targets {
      def points=target["points"]
      if points.len>0 && _seen(d,points[0],2.0)==0 { continue }
      ;; The stand-in shapes are only for a checkout without the model.
      if _mannequin(target,world) || (_models.len>3 && _models[3].get("parts",[]).len>0) { continue }
      for i in range(1,points.len) {
         def p=points[i],base=points[training.parents[i]]
         solid.line(base,p,[0.17,0.205,0.22,1.0],i==1 ? 0.19 : 0.085)
      }
      _box(points[1],right,up,ahead,0.44,0.36,0.23,[0.86,0.85,0.79,1])
      _box(points[2],right,up,ahead,0.21,0.22,0.2,[0.19,0.21,0.22,1])
      _box(_at(points[1],ahead,-0.119),right,up,ahead,0.19,0.19,0.016,[1.0,0.37,0.13,1])
   }
   def bool building=bool(d.get("mine_active",false))
   if building && !state.get("fall",{}).get("arena",0) && !b.get("recovery",0) { _mine_block(d,b) }
   for slot in range(d["tools"].len) {
      if buried_hidden && slot!=int(d["held"]) { continue }
      def int i=training.model_mesh(slot)
      if i<0 || (building && slot==int(d["held"])) { continue }
      def item=d["tools"][slot]
      if !item.contains("profile") {
         item["imported"]=_models[i].get("parts",[]).len>0
         item["profile"]=_models[i].get("profile",{})
         item["hold"]=_models[i].get("hold",{})
      }
      if slot!=d["held"] && item["owned"] { continue }
      _animate(_models[i],item,i,d,slot==int(d["held"]),slot)
      if slot!=d["held"] {
         mut list r=up,u=ahead,f=right
         if item.contains("turn") {
            r=qrotate(item["turn"],[1.0,0.0,0.0]) u=qrotate(item["turn"],[0.0,1.0,0.0]) f=qrotate(item["turn"],[0.0,0.0,-1.0])
         }
         _=_model(i,item["pos"],r,u,f,world)
         _fitted(d,slot,item["pos"],r,u,f,item.get("imported",false),false,item["color"],world)
         if attach.optic_kind(d,slot)>=2 { _scope(_at(item["pos"],u,attach.scope_lift(slot)),r,u,f,world) }
      } elif !state.get("fall",{}).get("arena",0) && !b.get("recovery",0) {
         def axes=b.get("grip",[])
         if axes.len!=4 { continue }
         def p=axes[0],r=axes[1],u=axes[2],f=axes[3]
         ;; Looking through a scope the eye sees only the eyepiece: the
         ;; receiver, front sight and mount would sit inside the lens.
         def int kind=attach.optic_kind(d,slot)
         def bool scoped=kind>=2 && b.get("first_person",false) && float(b.get("optic",0.0))>SCOPE_LENS
         def bool imported=scoped ? _models[i].get("parts",[]).len>0 : _model(i,p,r,u,f,world)
         _fitted(d,slot,p,r,u,f,imported,true,item["color"],world)
         if int(d.get("mode",-1))==attach.GRAVITY && d.contains("eye") {
            ;; The beam is see-through: steady while it holds a body, and a
            ;; bright flash to the struck point for each punt.
            def tip=_at(training.muzzle(axes,slot,imported),f,attach.length(d,slot))
            if int(d.get("carry",0))>0 {
               def frame=loose.frame(d["loose"],int(d["carry"]))
               if frame.len==2 { effects.beam(d["eye"],tip,frame[0],item["color"],0.8+0.2*sin(float(d.get("lab_time",0.0))*23.0)) }
            }
            ;; Outline what the beam will take (or holds), so the player
            ;; knows what moves before pressing.
            def int aim=int(d.get("aim_item",0))
            if aim>0 {
               def box=lab.extent(d["loose"],aim)
               def bool holding=int(d.get("carry",0))==aim
               if box.len==3 { effects.outline(d["eye"],box[0],box[1],box[2],item["color"],0.75+0.25*sin(float(d.get("lab_time",0.0))*(holding ? 9.0 : 5.0)),holding) }
            }
            def f64 flash=float(d.get("punt_flash",0.0))
            if flash>0.0 && d.contains("punt_end") { effects.beam(d["eye"],tip,d["punt_end"],item["color"],2.2*flash/0.16) }
         }
         ;; Ridge shows its real scope until the aim is half settled, then
         ;; the eyepiece takes over for the lens view.
         ;; Both scopes are the Scope model, seated on this gun's rail.
         if kind>=2 {
            def ps=_at(p,u,attach.scope_lift(slot))
            if b.get("first_person",false) { _eyepiece(kind,d,b,ps,r,u,f,world) } else { _scope(ps,r,u,f,world) }
         }
         ;; The barrel recoils and the view turns while the flash burns, so
         ;; follow the live bore. A muzzle against a wall burns at the wall.
         ;; A muzzle device moves the crown forward and shapes the flash.
         def muzzle=d.get("blocked",false) ? d["muzzle"] : _at(training.muzzle(axes,i,imported),f,attach.length(d,slot))
         def f64 power=(i==0 ? 0.4 : (i==1 ? 0.75 : 1.0))*high(0.08,attach.stat(d,slot,"flash"))
         if int(d.get("shots",0))!=_shots_seen {
            _shots_seen=int(d.get("shots",0))
            effects.muzzle(muzzle,training.port(axes,i),f,r,u,power)
            for hit in d.get("impacts",[]) {
               def str surface=hit.contains("surface") ? to_str(hit["surface"]) : surfaces.kind(int(hit.get("owner",-1)))
               if cmn.env_truthy("NY_TARGET_TRACE") { print("[impact] surface",surface,"owner",hit.get("owner",-1),"steel",hit["steel"]) }
               effects.impact(hit["p"],hit["n"],hit["dir"],hit["steel"],float(hit.get("room",1.0)),surface)
            }
         }
         if float(d["flash"])>0.0 {
            def f64 beat=1.0-float(d["flash"])/0.085
            if d.contains("eye") {
               effects.flash(d["eye"],muzzle,f,r,u,power,beat,_shots_seen)
               for end in d["ends"] { effects.tracer(d["eye"],muzzle,end,beat) }
            }
         }
      }
   }
   if !buried_hidden { _litter(d,world) }
   gfx.set_model_matrix(world)
   if !buried_hidden { glass.draw_walls(d) }
   solid.flush()
   def ptr tree=state.get("tree",0)
   effects.ground(tree)
   if !buried_hidden { glass.draw(d) }
   if d.contains("eye") { effects.draw(d["eye"]) }
   if _lens_req.len==7 {
      def list req=_lens_req
      _lens_req=[]
      _lens(req,world)
   }
}
