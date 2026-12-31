module core.os.render.viewer.engine.world.range.rangeview(prepare,draw,veils,draw_held,cast_player,release,subview,subview_done,draw_block,crisp)
use core
use core.os.render.viewer.engine.world.ground.island as island
use core.os.render.viewer.engine.world.exhibits.plan as plan
use core.common as cmn
use core.os.render.viewer.engine.world.parts.window as aperture
use core.os.render.viewer.engine.world.parts.aperture as plane
use core.os.render.viewer.engine.world.parts.solid as solid
use core.os.render.viewer.engine.world.parts.boxes as boxes
use core.os.render.viewer.engine.world.player.practice as tuning
use core.os.render.viewer.engine.world.parts.ropes as ropes
use core.os.render.viewer.engine.world.player.pickups as pickups
use core.os.render.viewer.engine.world.range.vault as vault
use core.os.render.viewer.engine.world.parts.doors as doors
use core.os.render.viewer.engine.world.parts.glass as glass
use core.os.render.viewer.engine.world.range.turrets as turrets
use core.os.render.viewer.engine.world.exhibits.controls as controls
use core.os.render.viewer.engine.world.exhibits.gallery as gallery
use core.os.render.viewer.engine.world.parts.mannequin as mannequin
use core.os.render.viewer.engine.world.range.capture as capture
use core.os.render.viewer.engine.world.range.smoke as smoke
use core.math (sin,cos,sqrt)
use core.math.physics.bvh (low,high)
use core.tbuf (i32buf_load)
use core.str (startswith,atoi,join)
use core.math.parse.3d.gltf.geometry as geometry
use core.os.render.viewer.graphics.geometry.quaternion (qrotate)
use core.os.render.viewer.play.player.locomotion as limbs
use core.os.render.viewer.base.shared (VERTEX_STRIDE,OFF_X,OFF_Y,OFF_Z,store_vertex64_typed)
use core.os.render.viewer.engine.world.weapons.loose as loose
use core.os.render.viewer.engine.world.weapons.service as service
use core.os.render as gfx
use core.os.render.backend.vk.renderer as vk_pass
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.engine.world.range.training as training
use core.os.render.viewer.engine.world.weapons.muzzle as muzzle_mod
use core.os.render.viewer.engine.world.range.blasts as blasts
use core.os.render.viewer.graphics.geometry.vector as v
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.builder as gb
use core.math.parse.data.json (json_encode)
use core.os.render.viewer.graphics.geometry.mannequin as figure
use core.os.render.viewer.play.props as props
use core.os.render.viewer.graphics.geometry.matrix as matrix
use core.os.render.viewer.graphics.scene as scene_load
use core.os.render.viewer.base.shared.utils as render_utils
use core.os.render.viewer.engine.world.parts.effects as effects
use core.os.render.viewer.engine.world.pieces as pieces
use core.os.render.viewer.engine.world.player.slipstream as slipstream
use core.os.render.viewer.engine.world.parts.surfaces as surfaces
use core.os.render.viewer.engine.world.exhibits.sandbox as lab
use core.os.render.viewer.engine.world.weapons.grips as grips
use core.os.render.viewer.engine.world.weapons.attachments as attach
use core.os.render.viewer.engine.world.parts.blocks as blocks
use core.os.render.viewer.engine.game as engine_game
use core.os.render.viewer.graphics.visibility.rooms as rooms

;; Local demo exports are optional. Keep the procedural set usable in a
;; clean checkout and keep GPU resources scoped to the renderer lifetime.
mut list _models=[]
mut list _training_rig=[]
mut int _shots_seen=0

fn release() {
   aperture.release()
   effects.release()
   pieces.release()
   solid.release()
   _shots_seen=0
   for group in _models {
      for mesh in group.get("spare",[]) { _=gfx.mesh_destroy(mesh) }
      if group.contains("clip") { gltf.gltf_free_data(group["clip"]) }
      gfx.mesh_group_destroy(group)
   }
   _models=[]
   _training_rig=[]
   mannequin.release()
   if _glassbuf { free(_glassbuf) _glassbuf=0 }
   if _ov { free(_ov) _ov=0 }
   _glassn=0 _ovn=0 _pip={}
}

fn _load(int i) dict {
   def name=["Mk23","Mk18","FAL","Target","Scope","Barrel","Suppressor","SuppressorShort","Brake","FlashHider","Laser","Light","OpticDot","OpticMini","OpticBox","Medkit","FragGranade","FlashGrenade","Katana","Mannequin","Ak12"][i]
   mut dict data={}
   if name=="Mannequin" {
      ;; Reuse the normal indexed upload path with the generator's own
      ;; buffer. It lives through the upload and has no external URIs.
      def model=gb.model(figure.create())
      def bytes raw=model["bin"]
      def ptr buffer=raw
      data=gltf.parse_gltf_str(json_encode(model["doc"]),"",{"ptr":buffer,"len":raw.len,"kind":"borrowed","owner":raw})
   } else { data=props.load(name) }
   if !is_dict(data) || !data.contains("gltf") { return {} }
   ;; Material records carry the base colour, metal/roughness factors and
   ;; any embedded texture; without them every part draws white.
   def records=scene_load.build_material_records(gltf.gltf_material_infos(data),"",false)
   def group=gltf.gltf_to_mesh_group_indexed(data,0,records)
   if !is_dict(group) { gltf.gltf_free_data(data) return {} }
   ;; The reflex sights' glass is drawn on its own, see-through.
   if i==13 || i==14 { group["lens"]=_cut_lens(group,data["gltf"].get("materials",[])) }
   for part in group.get("parts",[]) {
      if part.get("cut",false) { continue }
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
         if i<3 || i==20 {
            def int mi=int(part.get("mat_idx",part.get("material_idx",-1)))
            def list mats=data["gltf"].get("materials",[])
            def str label=mi>=0 && mi<mats.len ? to_str(mats[mi].get("name","")) : ""
            part["paintable"]=label=="finish" || label=="finish_slide" || label=="finish.001" ||
            label=="finish_lower" || (i==1 && label=="polymer")
         }
         mesh["tex_id"]=int(part.get("tex_id",-1))
         mesh["vc_mode"]=int(part.get("vc_mode",0))
         def slab=render_utils.pack_material_slab(part)
         if slab { mesh["material_slab"]=slab part["material_slab"]=slab }
         mesh["base_color_u32"]=part["base_color_u32"]
         mesh["material_u32"]=part["material_u32"]
      }
   }
   if i<3 || i==20 || gltf.gltf_animation_count(data)>0 {
      group["clip"]=data
      group["profile"]=data["gltf"].get("extras",{}).get("nyGrip",{})
      if i<3 || i==20 {
         group["hold"]=grips.load(name,data,_pivot(i),1.0)
         ;; Older on-disk grip caches predated linked/travel/crown anatomy fields.
         def a0=group["hold"].get("anatomy",{})
         if !is_dict(a0) || !a0.contains("linked") || !a0.contains("travel") || !a0.contains("crown") {
            def s0=geometry.soup(data)
            def fresh=service.anatomy(data,s0)
            geometry.release(s0)
            if fresh.len>0 { group["hold"]["anatomy"]=fresh }
         }
      }
      ;; Every node of the charging handle moves with it.
      def nodes=data["gltf"]["nodes"]
      def int latch=(i<3 || i==20) ? int(group["hold"].get("anatomy",{}).get("latch",-1)) : -1
      mut list handle=[]
      if latch>=0 { handle=[latch] for child in nodes[latch].get("children",[]) { handle=handle.append(int(child)) } }
      group["handle"]=handle
   } else {
      ;; A tool without animation (the katana) holds from its spec only:
      ;; a mesh no spec names is not read for a trigger guard.
      if name=="Katana" { group["hold"]=grips.load(name,data,[0.0,0.0,0.0],1.0) }
      gltf.gltf_free_data(data)
   }
   group
}

;; Take the reflex sights' panes out of the drawn parts and return them as
;; model-space corners, three per triangle.
fn _cut_lens(dict group,list materials) list {
   mut list out=[]
   for part in group.get("parts",[]) {
      def int m=int(part.get("mat_idx",-1))
      if m<0 || m>=materials.len || to_str(materials[m].get("name",""))!=props.LENS { continue }
      def ptr vp=part.get("vptr",0)
      def ptr ip=part.get("iptr",0)
      if !vp || !ip { continue }
      def bool wide=bool(part.get("idx_u32",false))
      for k in range(int(part.get("icnt",0))) {
         def int at=(wide ? int(load32(ip,k*4)) : int(load16(ip,k*2)))*VERTEX_STRIDE
         out=out.append([float(load32_f32(vp,at+OFF_X)),float(load32_f32(vp,at+OFF_Y)),float(load32_f32(vp,at+OFF_Z))])
      }
      part["cut"]=true
   }
   out
}

;; Every weapon GLB has its receiver at the origin, muzzle toward -Z.
fn _pivot(int i) list { return [0.0,0.0,0.0] }

fn _model(int i,list p,list r,list u,list f,list world,list paint=[]) bool {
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
      def mesh=part.get("mesh",0)
      if !is_dict(mesh) { continue }
      if paint.len==4 && part.get("paintable",false) {
         ;; FAN and RIDGE share a mesh. Scope the override to this draw.
         def int saved=int(mesh["base_color_u32"]),rgba=render_utils.pack_rgba_u32(paint)
         def ptr slab=mesh.get("material_slab",0)
         mesh["base_color_u32"]=rgba
         if slab { store32(slab,rgba,0) }
         if gfx.draw_mesh(mesh) { shown=true }
         if slab { store32(slab,saved,0) }
         mesh["base_color_u32"]=saved
      } elif gfx.draw_mesh(mesh) { shown=true }
   }
   gfx.set_unlit(true)
   gfx.set_model_matrix(world)
   shown
}

;; Health pickups as the first-aid case (0.36 m wide, base at the origin),
;; turning where the gem floats and lowered by half its height to centre there.
fn _medkits(dict d,f64 now,list world) {
   def all=pickups.spots()
   mut int i=0
   while i<all.len {
      if int(all[i][0])==pickups.HEALTH {
         def at=pickups.pose(d,i,now)
         if at.len==5 && gfx.world_box_visible(float(at[0]),float(at[1]),float(at[2]),0.5,0.5,0.5) {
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

;; The silhouette target (its base at the origin) follows the hinge pose: its up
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

;; Prop boxes, [centre, right, up, ahead, width, height, depth, colour]
;; each: when the list matches last frame's, its vertices replay.
fn _boxes(str id,list parts) {
   def list key=[parts]
   if solid.replay(id,key) { return }
   def int started=solid.mark()
   for p in parts { _box(p[0],p[1],p[2],p[3],float(p[4]),float(p[5]),float(p[6]),p[7]) }
   solid.keep(id,key,started)
}

fn _mine_block(dict d,dict b) {
   def list frame=b.get("mine_grip",[])
   if frame.len!=4 || !bool(d.get("mine_ready",false)) { return }
   def list tone=d.get("mine_color",[0.58,0.76,0.82,1.0])
   _box(frame[0],frame[1],frame[2],frame[3],0.24,0.24,0.24,
      [float(tone[0]),float(tone[1]),float(tone[2]),1.0])
}

fn _scope(list p,list r,list u,list f,list world) {
   _=_model(4,p,r,u,f,world)
}

fn _still(dict group) {
   ;; Anatomy, finger contacts and the dropped magazine all use the bind pose.
   ;; Never sample an imported reload clip to establish the receiver frame.
   group["still"]=gltf.gltf_rebuild_animated_mats(group["clip"],{})
}

;; Pose the moving parts. Slide, bolt, handle and magazine come from the
;; service motion; nothing here plays a clip.
fn _animate(dict group,dict item,int i,dict d,bool held,int slot= -1,list palm=[]) {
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
   def bool linked=a.contains("linked") ? bool(a["linked"]) : a.get("bolt_ids",[]).contains(a.get("latch",-1))
   def bool open_=!linked && (int(item.get("rounds",1))==0 || (job.len>0 && !job["closed"]))
   if open_ && (flash<=0.0 || beat>=0.26) { stroke=1.0 }
   ;; Close over a few frames instead of in one.
   def f64 last=float(item.get("stroke",0.0))
   def f64 dt_step=gfx.get_frame_time()>0.0 ? gfx.get_frame_time() : float(d.get("frame_dt",0.0))
   if !linked && !open_ && flash<=0.0 && last>0.0 { stroke=high(0.0,last-dt_step/0.045) }
   item["stroke"]=stroke
   def f64 handle=job.len>0 ? float(d.get("handle",0.0)) : 0.0
   if linked { stroke=high(stroke,handle) }
   def f64 travel=float(a.get("travel",0.085))
   ;; A bigger magazine attachment shows: Extended is longer, the Drum fat.
   def list shape=attach.mag_shape(d,slot)
   def f64 along=float(shape[0]),across=float(shape[1])
   _stock(group,i,slot>=0 ? attach.stock(d,slot) : "Fixed")
   def list mag=_sized(service.magazine_pose(job,item.get("hold",{}),palm),a,along,across)
   def bool shown=job.len>0 ? job["shown"] : !item.get("bare",false)
   def key=[stroke,handle,mag,shown ? 1.0 : 0.0,along,across,group.get("stock_on","Fixed")]
   if group.get("key",[])==key { return }
   group["key"]=key
   def list drawn=a.get("pull",false) ? group["handle"] : []
   def mats=service.parts(group["still"],a,_pivot(i),1.0,mag,shown,stroke*(linked ? travel : (i==0 ? 0.0547 : 0.09)),handle*travel,drawn)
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
      ;; The live skin has already collapsed the old magazine into the
      ;; empty well by the first spill. Its bind vertices remain intact.
      def ptr from=part.get("skin_bind_vptr",0) ? part["skin_bind_vptr"] : part["vptr"]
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
         if !is_dict(mesh) { free(to) } else {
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
      def int i=int(atoi(kind[3:kind.len]))
      if i<0 || (i>2 && i!=20) { continue }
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
   gfx.smoke_warm()
   if _models.len==0 {
      mut list all=[]
      for i in range(21) { all=all.append(_load(i)) }
      _training_rig=mannequin.meshes(all[19])
      _models=all
   }
}

mut f64 _burn_seen=0.0

;; ---- Optics ---------------------------------------------------------------
;; The variable scope in its own frame (metres; ahead is along the bore):
;; the tube axis height, the ocular and objective glass and the ocular's
;; clear radius. The 24 mm objective sets the exit pupil (24 / power mm).
def f64 OCULAR_R=0.01557864
def f64 OBJECTIVE_MM=24.0

;; Aim focus from which the eye is close enough for the lens view; below
;; it the scope is only the model (the shadow closes the lens before).
def f64 SCOPE_LENS=0.30

;; Eye relief the hold puts the eye at, full aim (rangeview measures it:
;; NY_SCOPE_TRACE prints the live value) and how far either way the
;; picture stays whole.
def f64 RELIEF_BOX=0.035

fn lens_enabled() bool { tuning.lens_view() }

;; The real scope: the world is drawn a second time from the objective
;; along the tube, at the scope's power, into the ocular's place on screen
;; (engine game.subview). The request is built while the held rifle is
;; drawn and taken by the engine after the world pass.
mut dict _pip={}

;; Tangent of the scope pass's half field (with margin), for _seen.
mut f64 _pip_cone=0.0
mut bool _pip_last=false

fn crisp(int step) bool {
   "Particles drawn after the antialiasing; a scope's picture would end up under them, so not while one is up."
   pieces.crisp(step==1 && _pip_last ? 0 : step)
}

fn subview(dict state) dict {
   def dict req=_pip
   _pip={} _pip_last=req.len>0
   req
}

fn _pip_request(int kind,dict d,dict b,list p,list r,list u,list f,list world) {
   if !lens_enabled() || !d.contains("eye") || !d.contains("forward") || !d.contains("right") { return }
   def f64 focus=float(b.get("optic",0.0))
   if focus<SCOPE_LENS { return }
   def eye=d["eye"],fc=d["forward"],rc=d["right"]
   def axis=_at(p,u,attach.SCOPE_AXIS)
   def ocular=_at(axis,f,attach.OCULAR_AHEAD)
   if v.vdot(v.vsub(ocular,eye),fc)<0.01 { return }
   gfx.set_model_matrix(world)
   def c=gfx.project_px(float(ocular[0]),float(ocular[1]),float(ocular[2]))
   ;; The glass is an octagon. Project its actual corners through the
   ;; weapon transform, including cant and perspective during the raise.
   if c.len!=3 { return }
   mut list aperture=[]
   mut f64 rad=0.0
   for i in range(8) {
      def f64 angle=float(i)*0.7853981633974483
      def corner=_at(_at(ocular,r,OCULAR_R*cos(angle)),u,OCULAR_R*sin(angle))
      def pixel=gfx.project_px(float(corner[0]),float(corner[1]),float(corner[2]))
      if pixel.len!=3 { return }
      def f64 dx=float(pixel[0])-float(c[0]),dy=float(pixel[1])-float(c[1])
      rad=high(rad,sqrt(dx*dx+dy*dy))
      aperture=aperture.append(pixel)
   }
   def a=aperture[0],e=aperture[2]
   ;; The axis at infinity: where the image centre and the reticle sit.
   def far=_at(eye,f,500.0)
   def inf=gfx.project_px(float(far[0]),float(far[1]),float(far[2]))
   def fb=gfx.framebuffer_size_f64(960.0,540.0)
   def f64 vw=float(fb[0]),vh=float(fb[1])
   if inf.len!=3 || vw<1.0 || vh<1.0 { return }
   def f64 cx=float(c[0]),cy=float(c[1])
   def f64 ax=float(a[0])-cx,ay=float(a[1])-cy,bx=float(e[0])-cx,by=float(e[1])-cy
   if rad<2.0 { return }
   def f64 x0=high(0.0,cx-rad-2.0),y0=high(0.0,cy-rad-2.0)
   def f64 x1=low(vw,cx+rad+2.0),y1=low(vh,cy+rad+2.0)
   if x1-x0<2.0 || y1-y0<2.0 { return }
   def f64 la=high(1e-6,sqrt(ax*ax+ay*ay)),lb=high(1e-6,sqrt(bx*bx+by*by))
   ;; Where the eye is against the exit pupil, in the scope's own frame.
   def rel=v.vsub(eye,ocular)
   def f64 power=(kind==3 ? tuning.ridge_zoom : tuning.scope_zoom)/high(1.0,float(b.get("zoom",1.0)))
   _pip_cone=1.5*OCULAR_R/high(0.02,-v.vdot(rel,f))/power+0.02
   def f64 rolled=float(b.get("view_roll",0.0))
   _pip={"from":muzzle_mod.objective(b["grip"],int(d["held"])),"dir":f,"up":_at(v.vscale(v.vcross(rc,fc),cos(rolled)),rc,sin(rolled)),"power":power,
      "rect":[int(x0),int(y0),int(x1-x0+0.999),int(y1-y0+0.999)],"lens":[cx,cy,rad],"aperture":aperture,
      "axis_px":[float(inf[0]),float(inf[1])],"right_px":[ax/la,ay/la],"up_px":[bx/lb,by/lb],
      "eye":[v.vdot(rel,r),v.vdot(rel,u),-v.vdot(rel,f)],"kind":kind,"focus":focus}
   if cmn.env_truthy("NY_SCOPE_TRACE") {
      print("[scope] lens",cx,cy,"radius",rad,"power",power,"eye offset",v.vdot(rel,r),v.vdot(rel,u),"relief",-v.vdot(rel,f),"focus",focus,
         "axis px",inf[0],inf[1],"eye",eye,"from",muzzle_mod.objective(b["grip"],int(d["held"])),"dir",f,"view",fc)
   }
}

;; 2D overlay batch for the lens: [x, y, u, v, colour] triangles.
mut ptr _ov=0
mut int _ovn=0
def int OV_LIMIT=6144

fn _ov_vertex(f64 x,f64 y,f64 s,f64 t,any color) {
   if !_ov { _ov=zalloc(OV_LIMIT*64) }
   if !_ov || _ovn>=OV_LIMIT { return }
   gfx.push_vertex(ptr_add(_ov,_ovn*64),x,y,0.0,s,t,color)
   _ovn+=1
}

fn _ov_flush(int tex) {
   if _ovn>0 && _ov {
      if tex>0 { for i in range(_ovn) { store32(_ov,tex,i*64+60) } }
      _=gfx.draw_vertices(_ov,_ovn,tex>0 ? tex : -1)
   }
   _ovn=0
}

fn _ov_quad(list a,list b,list c,list d,any ca,any cb,any cc,any cd) {
   _ov_vertex(float(a[0]),float(a[1]),0.0,0.0,ca) _ov_vertex(float(b[0]),float(b[1]),0.0,0.0,cb) _ov_vertex(float(c[0]),float(c[1]),0.0,0.0,cc)
   _ov_vertex(float(a[0]),float(a[1]),0.0,0.0,ca) _ov_vertex(float(c[0]),float(c[1]),0.0,0.0,cc) _ov_vertex(float(d[0]),float(d[1]),0.0,0.0,cd)
}

;; A screen line of `width` pixels from a to b.
fn _ov_line(f64 ax,f64 ay,f64 bx,f64 by,f64 width,any color) {
   def f64 dx=bx-ax,dy=by-ay
   def f64 l=sqrt(dx*dx+dy*dy)
   if l<1e-6 { return }
   def f64 nx= -dy/l*width*0.5,ny=dx/l*width*0.5
   _ov_quad([ax+nx,ay+ny],[bx+nx,by+ny],[bx-nx,by-ny],[ax-nx,ay-ny],color,color,color,color)
}

;; Draw the reticle and pupil shading first. Restore the main view
;; outside the projected glass last, keeping both off the metal housing.
fn subview_done(dict state,dict req) {
   def int tex=int(req.get("tex",vk_pass.scene_color_capture_texture_id()))
   def fb=gfx.framebuffer_size_f64(960.0,540.0)
   def f64 vw=float(fb[0]),vh=float(fb[1])
   def list lens=req.get("lens",[])
   def aperture=req.get("aperture",[])
   if lens.len!=3 || aperture.len!=8 || vw<1.0 || vh<1.0 { return }
   def f64 cx=float(lens[0]),cy=float(lens[1]),rad=float(lens[2])
   gfx.set_ortho_2d(0.0,vw,vh,0.0)
   _=gfx.set_blend_mode(0)
   def int sides=96
   def white=gfx.color_pack(1.0,1.0,1.0,1.0)
   ;; Reticle (second focal plane): on the axis, turned with the scope.
   def ax=req["axis_px"],rp=req["right_px"],up=req["up_px"]
   def f64 ix=float(ax[0]),iy=float(ax[1])
   def f64 rx=float(rp[0]),ry=float(rp[1]),ux=float(up[0]),uy=float(up[1])
   def black=gfx.color_pack(0.01,0.012,0.012,1.0)
   def f64 fine=high(1.0,rad*0.006),post=high(2.5,rad*0.028)
   for side in [-1.0,1.0] {
      for dir in [[rx,ry],[ux,uy]] {
         def f64 dx=float(dir[0])*side,dy=float(dir[1])*side
         ;; Heavy posts from the edge in to 45%, a fine cross inside, and
         ;; mil dots on each arm (the top post stops short of the edge).
         _ov_line(ix+dx*rad*0.45,iy+dy*rad*0.45,ix+dx*rad*1.3,iy+dy*rad*1.3,post,black)
         _ov_line(ix+dx*rad*0.012,iy+dy*rad*0.012,ix+dx*rad*0.45,iy+dy*rad*0.45,fine,black)
         for k in range(1,5) {
            def f64 m=rad*0.09*float(k)
            _ov_line(ix+dx*m-float(dir[1])*fine*1.4,iy+dy*m+float(dir[0])*fine*1.4,ix+dx*m+float(dir[1])*fine*1.4,iy+dy*m-float(dir[0])*fine*1.4,fine*1.8,black)
         }
      }
   }
   ;; Lit centre dot.
   def lit=gfx.color_pack(1.0,0.16,0.05,1.0)
   def f64 dot=high(1.2,rad*0.012)
   for j in range(12) {
      def f64 t0=6.283185307*float(j)/12.0,t1=6.283185307*float(j+1)/12.0
      _ov_vertex(ix,iy,0.0,0.0,lit) _ov_vertex(ix+dot*cos(t0),iy+dot*sin(t0),0.0,0.0,lit) _ov_vertex(ix+dot*cos(t1),iy+dot*sin(t1),0.0,0.0,lit)
   }
   _ov_flush(-1)
   ;; Eye box. The clear disc slides away from the side the eye has moved
   ;; to and shrinks with the relief error; past the pupil it is gone.
   def list eye=req.get("eye",[0.0,0.0,attach.EYE_RELIEF])
   def f64 power=high(1.0,float(req.get("power",1.0)))
   def f64 pupil=0.5*OBJECTIVE_MM/1000.0/power+0.0025
   def f64 ex=float(eye[0])/pupil,ey=float(eye[1])/pupil
   def f64 miss=high(0.0,abs(float(eye[2])-attach.EYE_RELIEF)-0.25*RELIEF_BOX)/RELIEF_BOX
   def f64 clear_r=rad*high(0.0,1.0-0.55*miss)*(1.0-0.12*low(1.0,sqrt(ex*ex+ey*ey)))
   ;; Screen y runs down; the scope's up is up_px.
   def f64 ox=cx-(ex*rx+ey*ux)*rad*0.85,oy=cy-(ex*ry+ey*uy)*rad*0.85
   def shade=gfx.color_pack(0.0,0.0,0.0,1.0),fade=gfx.color_pack(0.0,0.0,0.0,0.0)
   def f64 soft=high(2.0,rad*0.10)
   for j in range(sides) {
      def f64 t0=6.283185307*float(j)/float(sides),t1=6.283185307*float(j+1)/float(sides)
      def o0=[cx+rad*cos(t0),cy+rad*sin(t0)],o1=[cx+rad*cos(t1),cy+rad*sin(t1)]
      def h0=_in_lens([ox+clear_r*cos(t0),oy+clear_r*sin(t0)],cx,cy,rad),h1=_in_lens([ox+clear_r*cos(t1),oy+clear_r*sin(t1)],cx,cy,rad)
      def s0=_in_lens([ox+high(0.0,clear_r-soft)*cos(t0),oy+high(0.0,clear_r-soft)*sin(t0)],cx,cy,rad)
      def s1=_in_lens([ox+high(0.0,clear_r-soft)*cos(t1),oy+high(0.0,clear_r-soft)*sin(t1)],cx,cy,rad)
      _ov_quad(o0,o1,h1,h0,shade,shade,shade,shade)
      _ov_quad(h0,h1,s1,s0,shade,shade,fade,fade)
      ;; Exit-pupil falloff: the edge of the field dims a little.
      def v0=[cx+rad*0.86*cos(t0),cy+rad*0.86*sin(t0)],v1=[cx+rad*0.86*cos(t1),cy+rad*0.86*sin(t1)]
      def edge=gfx.color_pack(0.0,0.0,0.0,0.45)
      _ov_quad(o0,o1,v1,v0,edge,edge,fade,fade)
   }
   _ov_flush(-1)
   if tex>0 {
      ;; The outside ring must cover the corners of the scissored
      ;; rectangle and the ends of the posts during an off-axis raise.
      ;; An OpenGL capture has its first row at the bottom.
      def f64 v0=req.get("flip",false) ? 1.0 : 0.0,vs=req.get("flip",false) ? -1.0 : 1.0
      for j in range(8) {
         def a=aperture[j],b=aperture[(j+1)%8]
         def f64 ax=float(a[0]),ay=float(a[1]),bx=float(b[0]),by=float(b[1])
         def f64 qx=cx+3.0*(ax-cx),qy=cy+3.0*(ay-cy)
         def f64 px=cx+3.0*(bx-cx),py=cy+3.0*(by-cy)
         _ov_vertex(ax,ay,ax/vw,v0+vs*ay/vh,white) _ov_vertex(qx,qy,qx/vw,v0+vs*qy/vh,white) _ov_vertex(px,py,px/vw,v0+vs*py/vh,white)
         _ov_vertex(ax,ay,ax/vw,v0+vs*ay/vh,white) _ov_vertex(px,py,px/vw,v0+vs*py/vh,white) _ov_vertex(bx,by,bx/vw,v0+vs*by/vh,white)
      }
      _ov_flush(tex)
   }
}

;; A point pulled back inside the lens circle.
fn _in_lens(list p,f64 cx,f64 cy,f64 rad) list {
   def f64 dx=float(p[0])-cx,dy=float(p[1])-cy
   def f64 l=sqrt(dx*dx+dy*dy)
   l<=rad ? p : [cx+dx*rad/l,cy+dy*rad/l]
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
   def f64 rr=blasts.BARREL_R,hh=blasts.BARREL_H
   ;; Drawn in the drum's own frame: it can roll and lie on its side.
   def q=barrel.get("q",[0.0,0.0,0.0,1.0])
   def r=qrotate(q,[1.0,0.0,0.0]),u=qrotate(q,[0.0,0.0,1.0]),up=qrotate(q,[0.0,1.0,0.0])
   def bool lit=barrel["lit"]
   def f64 glow=lit ? 0.18+0.12*sin(time*31.0)+0.08*sin(time*17.0) : 0.0
   def red=[0.66+glow,0.13+glow*0.5,0.09,1.0]
   ;; The oil drum (base at the origin, up +Y) replaces the drawn cylinder; a lit drum adds a flickering hazard band on top.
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
   if !attach.is_gun(slot) { return }
   def crown=muzzle_mod.muzzle([p,r,u,f],slot,imported)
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
   ;; The FAL has no rail of its own: a short Picatinny strip on its dust
   ;; cover carries whichever optic is fitted.
   if (slot==2 || slot==3) && attach.optic_kind(d,slot)>=1 { _fal_rail(p,r,u,f) }
   ;; A reflex sight on the slide or receiver top, its window over the bore.
   def int ko=_part(attach.optic_file(d,slot))
   if ko>=0 && _models.len>ko {
      def op=attach.optic_point(slot)
      def at=_at(_at(_at(p,r,float(op[0])+attach.optic_side(d,slot)),u,float(op[1])),f,float(op[2]))
      _=_model(ko,at,r,u,f,world)
      _reflex(d,ko,at,r,u,f,float(attach.fitted(d,slot,"Optic").get("dot",0.022)),world)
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

;; Outline of a pane: the triangle edges no other triangle shares (corners
;; matched to a tenth of a millimetre), as [[a, b], ...].
fn _outline(list tris) list {
   mut dict seen={}
   mut list edges=[]
   mut int k=0
   while k+2<tris.len {
      for c in range(3) {
         def a=tris[k+c],b=tris[k+(c+1)%3]
         def str ka=to_str(int(float(a[0])*10000.0))+","+to_str(int(float(a[1])*10000.0))+","+to_str(int(float(a[2])*10000.0))
         def str kb=to_str(int(float(b[0])*10000.0))+","+to_str(int(float(b[1])*10000.0))+","+to_str(int(float(b[2])*10000.0))
         def str key=ka+"|"+kb
         seen[key]=int(seen.get(key,0))+1
         edges=edges.append([key,kb+"|"+ka,a,b])
      }
      k+=3
   }
   mut list out=[]
   for e in edges { if int(seen.get(e[0],0))+int(seen.get(e[1],0))==1 { out=out.append([e[2],e[3]]) } }
   out
}

;; Picatinny strip on the FAL dust cover (top 0.041): 0.165 m from just in
;; front of the rear sight, a base and cross slots, top at 0.049.
fn _fal_rail(list p,list r,list u,list f) {
   def steel=[0.075,0.08,0.085,1.0],edge=[0.11,0.12,0.13,1.0]
   _box(_at(_at(p,u,0.0435),f,0.0675),r,u,f,0.020,0.005,0.165,steel)
   for k in range(16) { _box(_at(_at(p,u,0.0475),f,-0.0115+float(k)*0.0105),r,u,f,0.021,0.003,0.0053,edge) }
}

;; Translucent triangles for optics glass (scene depth tested, no depth write).
mut ptr _glassbuf=0
mut int _glassn=0
def int GLASS_LIMIT=768

fn _glass_vertex(list p,f64 cr,f64 cg,f64 cb,f64 ca) {
   if !_glassbuf { _glassbuf=zalloc(GLASS_LIMIT*VERTEX_STRIDE) }
   if !_glassbuf { return }
   if _glassn>=GLASS_LIMIT { _glass_flush() }
   def int color=int(low(1.0,high(0.0,cr))*255.0)|(int(low(1.0,high(0.0,cg))*255.0)<<8)|(int(low(1.0,high(0.0,cb))*255.0)<<16)|(int(low(1.0,high(0.0,ca))*255.0)<<24)
   _=store_vertex64_typed(_glassbuf,_glassn,float(p[0]),float(p[1]),float(p[2]),0.0,0.0,color)
   _glassn+=1
}

fn _glass_flush() {
   solid.flush()
   if _glassn>0 && _glassbuf { _=gfx.draw_effect_vertices(_glassbuf,_glassn,false) }
   _glassn=0
}

;; A reflex optic, after its body: the lens as faintly tinted glass with a
;; brighter edge (the coated rim catching light), and the lit reticle. The
;; reticle is collimated: it hangs where the eye's ray parallel to the
;; optic's axis crosses the window, so it shows only while the eye looks
;; through (aimed), and stays on the point of aim as the head moves.
fn _reflex(dict d,int ko,list at,list r,list u,list f,f64 dot,list world) {
   def list tris=_models[ko].get("lens",[])
   gfx.set_model_matrix(world)
   ;; Window centre and half size in the optic's frame (OpticDot: its tube).
   mut f64 lx=0.0
   mut f64 ly=dot
   mut f64 lz=0.0
   mut f64 half=0.009
   if tris.len>=3 {
      mut f64 x0=1e9
      mut f64 x1= -1e9
      mut f64 y0=1e9
      mut f64 y1= -1e9
      mut f64 zs=0.0
      for q in tris {
         x0=low(x0,float(q[0])) x1=high(x1,float(q[0])) y0=low(y0,float(q[1])) y1=high(y1,float(q[1])) zs+=float(q[2])
      }
      lx=0.5*(x0+x1) ly=0.5*(y0+y1) lz=zs/float(tris.len)
      half=0.5*low(x1-x0,y1-y0)
      ;; Glass: a faint blue-green tint, the rim pane edges brighter.
      mut int k=0
      while k+2<tris.len {
         for c in range(3) {
            def q=tris[k+c]
            _glass_vertex(_at(_at(_at(at,r,float(q[0])),u,float(q[1])),f,-float(q[2])),0.55,0.78,0.86,0.10)
         }
         k+=3
      }
      ;; Edge sheen along the pane outlines (edges of one triangle only),
      ;; bright at the rim and clear 18% in toward the window centre.
      if !_models[ko].contains("lens_edges") { _models[ko]["lens_edges"]=_outline(tris) }
      for e in _models[ko]["lens_edges"] {
         def q=e[0],q2=e[1]
         def wa0=_at(_at(_at(at,r,float(q[0])),u,float(q[1])),f,-float(q[2]))
         def wa1=_at(_at(_at(at,r,float(q2[0])),u,float(q2[1])),f,-float(q2[2]))
         def wi0=_at(_at(_at(at,r,lx+(float(q[0])-lx)*0.82),u,ly+(float(q[1])-ly)*0.82),f,-float(q[2]))
         def wi1=_at(_at(_at(at,r,lx+(float(q2[0])-lx)*0.82),u,ly+(float(q2[1])-ly)*0.82),f,-float(q2[2]))
         _glass_vertex(wa0,0.85,0.95,1.0,0.24) _glass_vertex(wa1,0.85,0.95,1.0,0.24) _glass_vertex(wi1,0.85,0.95,1.0,0.0)
         _glass_vertex(wa0,0.85,0.95,1.0,0.24) _glass_vertex(wi1,0.85,0.95,1.0,0.0) _glass_vertex(wi0,0.85,0.95,1.0,0.0)
      }
   }
   def eye=d.get("eye",0)
   if is_list(eye) && eye.len==3 {
      def centre=_at(_at(_at(at,r,lx),u,ly),f,-lz)
      def f64 t=v.vdot(v.vsub(centre,eye),f)
      if t>0.02 {
         ;; Where the eye's ray along the axis crosses the window plane.
         def hit=_at(eye,f,t)
         def off=v.vsub(hit,centre)
         def f64 ox=v.vdot(off,r),oy=v.vdot(off,u)
         if ox*ox+oy*oy<half*half*0.81 {
            def spot=_at(hit,f,-0.0005)
            ;; A 2 MOA dot (0.3 mrad radius), its glow, and the Holo's
            ;; 65 MOA ring.
            _glass_disc(spot,r,u,t*0.0006,1.0,0.10,0.05,0.95)
            _glass_disc(spot,r,u,t*0.0016,1.0,0.12,0.05,0.25)
            if ko==14 { _glass_ring(spot,r,u,t*0.0094,t*0.0006,1.0,0.12,0.05,0.85) }
         }
      }
   }
   _glass_flush()
}

fn _glass_disc(list c,list r,list u,f64 rad,f64 cr,f64 cg,f64 cb,f64 ca) {
   for j in range(14) {
      def f64 t0=6.283185307*float(j)/14.0,t1=6.283185307*float(j+1)/14.0
      _glass_vertex(c,cr,cg,cb,ca)
      _glass_vertex(_at(_at(c,r,rad*cos(t0)),u,rad*sin(t0)),cr,cg,cb,ca*0.6)
      _glass_vertex(_at(_at(c,r,rad*cos(t1)),u,rad*sin(t1)),cr,cg,cb,ca*0.6)
   }
}

fn _glass_ring(list c,list r,list u,f64 rad,f64 width,f64 cr,f64 cg,f64 cb,f64 ca) {
   for j in range(40) {
      def f64 t0=6.283185307*float(j)/40.0,t1=6.283185307*float(j+1)/40.0
      def a0=_at(_at(c,r,(rad-width)*cos(t0)),u,(rad-width)*sin(t0)),a1=_at(_at(c,r,(rad-width)*cos(t1)),u,(rad-width)*sin(t1))
      def b0=_at(_at(c,r,(rad+width)*cos(t0)),u,(rad+width)*sin(t0)),b1=_at(_at(c,r,(rad+width)*cos(t1)),u,(rad+width)*sin(t1))
      _glass_vertex(a0,cr,cg,cb,ca) _glass_vertex(b0,cr,cg,cb,ca) _glass_vertex(b1,cr,cg,cb,ca)
      _glass_vertex(a0,cr,cg,cb,ca) _glass_vertex(b1,cr,cg,cb,ca) _glass_vertex(a1,cr,cg,cb,ca)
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
   ;; The scope's own pass sees a narrow cone down the tube.
   def bool pip=_pip_cone>0.0 && engine_game.in_subview()
   if along<(pip ? -r : -6.0-r) { return 0 }
   def f64 d2=dx*dx+dy*dy+dz*dz
   def f64 side2=d2-along*along
   def f64 cone=pip ? high(0.0,along)*_pip_cone+r+0.3 : high(0.0,along)*1.9+6.0+r
   if side2>cone*cone { return 0 }
   if d2>90.0*90.0 || !rooms.shows(float(p[0]),float(p[1]),float(p[2]),r,r,r) { return 0 }
   d2>22.0*22.0 ? 2 : 1
}

fn _lab(dict d,list up,ptr tree,list world) {
   def gates=d.get("gates",[]),eye=d.get("eye",[])
   def bool paired=is_list(gates) && gates.len==2 && plane.valid(gates[0]) && plane.valid(gates[1])
   def bool fallback=paired && !gfx.vk_available()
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
         def f64 reach=float(h[0])+float(h[1])+float(h[2])+0.08
         if !gfx.world_box_visible(float(at[0][0]),float(at[0][1]),float(at[0][2]),reach,reach,reach) { continue }
         ;; A crate at rest draws what it drew last frame.
         def list key=[at,h,seen,kind,up]
         def int run=-100000-int(item["id"])
         if solid.replay(run,key) { continue }
         solid.reserve(3600)
         def int started=solid.mark()
         def x=qrotate(at[1],[1.0,0.0,0.0]),y=qrotate(at[1],up),z=qrotate(at[1],[0.0,0.0,1.0])
         if kind=="crate" { boxes.crate(at[0],x,y,z,h,seen==1) }
         else { boxes.board(at[0],x,y,z,h,int(item["id"])) }
         solid.keep(run,key,started)
         continue
      }
      if kind=="grenade" || kind=="stun" || kind=="smoke" {
         def at=loose.frame(set,int(item["id"]))
         if at.len!=2 { continue }
         if _seen(d,at[0],1.0)==0 { continue }
         def x=qrotate(at[1],[1.0,0.0,0.0]),y=qrotate(at[1],up),z=qrotate(at[1],[0.0,0.0,1.0])
         ;; True size, centred on the body; boxes when the models are absent.
         def bool stun=kind!="grenade"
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
      if fallback {
         mut list corners=[]
         for side in [-hz,hz] {
            def center=_at(at[0],z,side)
            for pair in [[-hx,-hy],[hx,-hy],[hx,hy],[-hx,hy]] {
               corners=corners.append(_at(_at(center,x,pair[0]),y,pair[1]))
            }
         }
         crates=crates.append(corners)
      }
      def int seen=_seen(d,at[0],1.0)
      def list key=[at,hh,seen,up]
      def int run=-100000-int(item["id"])
      if solid.replay(run,key) { continue }
      solid.reserve(3600)
      def int started=solid.mark()
      boxes.hard_case(at[0],x,y,z,hh,seen==1)
      solid.keep(run,key,started)
   }
   if !is_list(gates) || gates.len>2 { return }
   for i in range(gates.len) {
      def gate=gates[i]
      if !plane.valid(gate) { continue }
      if eye.len!=3 { continue }
      def delta=v.vsub(gate[0],eye),forward=d.get("forward",[0.0,0.0,0.0])
      def f64 facing=v.vdot(delta,forward)+1.2
      if v.vdot(delta,gate[1])>=0.0 || facing<0.0 || facing*facing<0.22*v.vdot(delta,delta) { continue }
      ;; Every paired ring shows the view through it: the window projects
      ;; onto the ring's own plane, wall, floor or ceiling.
      def bool walls=paired
      if fallback { aperture.draw(i,tree,eye,forward,gate,gates[1-i],crates) }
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
   if eye.len==3 && tuning.fx_scale>0.0 && float(eye[1])<6.0 && island.halls() && !engine_game.in_subview() {
      def f64 scale=tuning.fx_scale*float(d.get("show_rate",1.0))
      if scale<=0.0 { return }
      if t>=float(d.get("fx_next",0.0)) {
         def f64 x=plan.JET_X+plan.JET_STEP,dx=float(eye[0])-x,dz=float(eye[2])-plan.JET_Z
         if dx*dx+dz*dz<900.0 && _seen(d,[x,1.6,plan.JET_Z],3.0)>0 { effects.showcase(t) }
         d["fx_next"]=t+0.12/scale
      }
      if t>=float(d.get("pool_next",0.0)) {
         def f64 dx=float(eye[0])-plan.LAB_POOL_X,dz=float(eye[2])-plan.LAB_POOL_Z+2.6
         def f64 dist2=dx*dx+dz*dz
         if dist2<1024.0 && _seen(d,[plan.LAB_POOL_X,1.4,plan.LAB_POOL_Z-2.6],5.0)>0 {
            effects.fountain(t,float(d.get("pool_pressure",0.85)))
         }
         d["pool_next"]=t+(dist2<225.0 ? 0.035 : 0.085)/scale
      }
      if t>=float(d.get("forms_next",0.0)) {
         def f64 dx=float(eye[0])-plan.FORMS_X,dz=float(eye[2])-plan.FORMS_Z,dist2=dx*dx+dz*dz
         def bool close=dist2<144.0
         if dist2<900.0 && _seen(d,[plan.FORMS_X,1.9,plan.FORMS_Z],3.0)>0 { effects.forms(t,close) }
         d["forms_next"]=t+(close ? 0.065 : 0.14)/scale
      }
   }
}

;; Grapple aim: a slowly turning wire icosahedron round the point, grown with
;; distance so it reads the same at 3 m and at 24 m.
fn _hook_mark(dict b,list spot) {
   def f64 px=float(spot[0]),py=float(spot[1]),pz=float(spot[2])
   def f64 dx=px-float(b["x"]),dy=py-float(b["y"])-1.42,dz=pz-float(b["z"])
   def f64 dist=sqrt(dx*dx+dy*dy+dz*dz)
   if dist<0.5 { return }
   ;; Its centre sits just clear of the surface, so the near half is always
   ;; whole and the far half sinks into what the hook will bite.
   def f64 r=high(0.055,0.021*dist),back=low(0.6,0.45*r/dist)
   effects.gizmo([float(b["x"]),float(b["y"])+1.42,float(b["z"])],[px-dx*back,py-dy*back,pz-dz*back],r,0.00165*dist,float(b.get("clock",0.0)))
}

fn cast_player(dict scene,dict state,list world) {
   ;; These props are streamed after the level. Replay their cached
   ;; vertices into the near and middle sun maps, never into camera depth.
   if island.halls() && state.contains("drill") && state.contains("player") {
      gfx.set_model_matrix(world)
      def drill=state["drill"]
      vault.draw(drill,0.0,[0.0,1.0,0.0],state["player"])
      if !state.get("driving",false) {
         _boxes("control_shadows",controls.parts(drill,true))
         controls.bodies(drill,state)
      }
      solid.flush()
      gfx.set_unlit(false)
   }
   ;; The camera skin collapses the neck so the lens can sit inside
   ;; the helmet. Only the sun sees this rigid replacement. Follow the
   ;; unscaled bones, including the lean, crawl and look rotations.
   if _models.len==0 || state.get("fall",{}).get("arena",0) { return }
   def b=state.get("player",{}),binding=state.get("binding",{})
   def pose=state.get("player_pose",{})
   def bool headless=state.get("driving",false) ? state.get("driver",{}).get("cockpit",false) : b.get("first_person",false)
   if headless && binding.contains("clips") && pose.len>0 && scene.contains("gltf_data") {
      def chain=limbs.bone_chain(pose,scene["gltf_data"]["gltf"]["nodes"],binding["ids"],binding["arm"],[1,2,3,12,13])
      def neck=chain[0][3],head=chain[0][4]
      def axis=v.vsub(head,neck)
      def facing=qrotate(chain[1][4],[0.0,0.0,1.0])
      if cmn.env_truthy("NY_UI_SHADOW_TRACE") { print("[shadow:player]",neck,head,"parts",_training_rig.len,"unit",world[2]) }
      mannequin.draw_head(_training_rig,world,v.vmad(neck,axis,-0.32),axis,facing,0.95)
   }
   if state.get("driving",false) { return }
   ;; The held mesh is drawn outside the scene batch in the colour pass.
   def int i=muzzle_mod.model_mesh(int(b.get("slot",-1)))
   def grip=b.get("grip",[])
   if i>=0 && i<_models.len && grip.len==4 && !b.get("recovery",0) {
      _=_model(i,grip[0],grip[1],grip[2],grip[3],world)
   }
}

fn draw_held(dict state,list world) {
   "The weapon in the player's hands on its own, as last posed: the engine cuts it at a world gate."
   def d=state.get("drill",{}),b=state.get("player",{})
   def int slot=int(d.get("held",-1))
   if slot<0 || _models.len==0 || state.get("fall",{}).get("arena",0) || b.get("recovery",0) { return }
   def int i=muzzle_mod.model_mesh(slot)
   def axes=b.get("grip",[])
   if i<0 || axes.len!=4 || bool(d.get("mine_active",false)) { return }
   def item=d["tools"][slot]
   if !item.contains("profile") { return }
   def bool imported=_model(i,axes[0],axes[1],axes[2],axes[3],world,attach.fitted(d,slot,"Finish").get("paint",[]))
   _fitted(d,slot,axes[0],axes[1],axes[2],axes[3],imported,true,item["color"],world)
   if attach.optic_kind(d,slot)>=2 { _scope(muzzle_mod.scope_origin(axes,slot),axes[1],axes[2],axes[3],world) }
   gfx.set_model_matrix(world)
   solid.flush()
}

fn draw_block(dict state) {
   "The block in hand while building, for worlds that skip the park's pieces."
   def dict d=state["drill"]
   if bool(d.get("mine_active",false)) { _mine_block(d,state["player"]) solid.flush() }
}

fn draw(dict state,list world) {
   if _models.len==0 { prepare() }
   def d=state["drill"],b=state["player"]
   def right=[0.0,0.0,-1.0],up=[0.0,1.0,0.0],ahead=[-1.0,0.0,0.0]
   ;; Only the lab has halls; the terrain scene is the bare island, so
   ;; skip their immediate-mode geometry there (held tools, tracers and
   ;; crosshair effects still draw).
   def bool buried_hidden=!island.halls()
   if state.get("lab",false) { _lab(d,up,state.get("tree",0),world) ropes.draw(b) }
   if state.get("lab",false) && !buried_hidden { pieces.solid(d) }
   if !buried_hidden { blocks.draw(state,world) }
   def bool medkit=_models.len>15 && _models[15].get("parts",[]).len>0
   if !buried_hidden {
      pickups.draw(d,float(d.get("lab_time",0.0)),medkit)
      if medkit { _medkits(d,float(d.get("lab_time",0.0)),world) }
      capture.draw(d,float(d.get("lab_time",0.0)))
   }
   ;; The scope's own pass (engine subview) draws the world, not the hands
   ;; or the rifle it looks out of.
   def bool pip=engine_game.in_subview()
   if !pip { _hand_debug(d,b) }
   if !buried_hidden {
      def list door_key=[doors.panels(d)]
      def bool doors_kept=solid.replay("doors",door_key)
      def int doors_from=solid.mark()
      def list door_parts=doors_kept ? [] : door_key[0]
      for p in door_parts {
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
      if !doors_kept { solid.keep("doors",door_key,doors_from) }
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
   if !buried_hidden { turrets.draw(d) }
   if !buried_hidden {
      _boxes("controls",controls.parts(d,true))
      controls.bodies(d,state)
      _boxes("gallery",gallery.parts(d))
      gallery.draw(d,_training_rig,world)
   }
   if d.contains("eye") { for s in turrets.shots(d) { effects.tracer(d["eye"],s["from"],s["to"],float(s["t"])) } }
   if b.get("hook",false) && !b.get("on_rope",false) && !state.get("fall",{}).get("arena",0) {
      def cable=b["anchor"],grip=b.get("grip",[])
      def start=grip.len==4 && int(d["held"])>=0 ? muzzle_mod.muzzle(grip,int(d["held"]),d["tools"][int(d["held"])].get("imported",false)) :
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
         if barrel["lit"] { effects.burn(_at(barrel["p"],qrotate(barrel.get("q",[0.0,0.0,0.0,1.0]),[0.0,1.0,0.0]),blasts.BARREL_H),high(0.0,now-_burn_seen)) }
      }
   }
   _burn_seen=now
   for at in d.get("blasts",[]) { effects.blast(at,smoke.marches()) }
   d["blasts"]=[]
   ;; A power pack vents in a quick flash. Leave the pod visible in flight.
   for at in d.get("shorts",[]) {
      def up=[0.0,1.0,0.0]
      _=effects.burst("streak",at,up,18,[0.58,0.86,1.0,1.0],8.0,0.19,0.026,4.0)
      _=effects.burst("streak",at,up,12,[1.0,0.72,0.30,1.0],5.4,0.33,0.014,2.4)
      _=effects.burst("dust",at,up,7,[0.30,0.36,0.44,0.38],1.5,0.78,0.065,1.15,1.7)
   }
   d["shorts"]=[]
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
      def int i=muzzle_mod.model_mesh(slot)
      if i<0 || (building && slot==int(d["held"])) { continue }
      def item=d["tools"][slot]
      if !item.contains("profile") {
         item["imported"]=_models[i].get("parts",[]).len>0
         item["profile"]=_models[i].get("profile",{})
         item["hold"]=_models[i].get("hold",{})
      }
      if slot!=d["held"] && item["owned"] { continue }
      if pip && slot==int(d["held"]) { continue }
      if slot!=int(d["held"]) {
         def pos=item["pos"]
         if !gfx.world_box_visible(float(pos[0]),float(pos[1]),float(pos[2]),2.0,2.0,2.0) { continue }
      }
      _animate(_models[i],item,i,d,slot==int(d["held"]),slot,b.get("service_hand",[]))
      def list paint=attach.fitted(d,slot,"Finish").get("paint",[])
      if slot!=d["held"] {
         mut list r=up,u=ahead,f=right
         if item.contains("turn") {
            r=qrotate(item["turn"],[1.0,0.0,0.0]) u=qrotate(item["turn"],[0.0,1.0,0.0]) f=qrotate(item["turn"],[0.0,0.0,-1.0])
         }
         _=_model(i,item["pos"],r,u,f,world,paint)
         _fitted(d,slot,item["pos"],r,u,f,item.get("imported",false),false,item["color"],world)
         if attach.optic_kind(d,slot)>=2 { _scope(muzzle_mod.scope_origin([item["pos"],r,u,f],slot),r,u,f,world) }
      } elif !state.get("fall",{}).get("arena",0) && !b.get("recovery",0) {
         def axes=b.get("grip",[])
         if axes.len!=4 { continue }
         def p=axes[0],r=axes[1],u=axes[2],f=axes[3]
         def int kind=attach.optic_kind(d,slot)
         def bool apart=engine_game.held_apart()
         def bool imported=apart ? item.get("imported",false) : _model(i,p,r,u,f,world,paint)
         if !apart { _fitted(d,slot,p,r,u,f,imported,true,item["color"],world) }
         if int(d.get("mode",-1))==attach.GRAVITY && d.contains("eye") {
            ;; The beam is see-through: steady while it holds a body, and a
            ;; bright flash to the struck point for each punt.
            def tip=_at(muzzle_mod.muzzle(axes,slot,imported),f,attach.length(d,slot))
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
         ;; Both scopes are the Scope model, seated on this gun's rail. In
         ;; first person its ocular shows the world at the scope's power.
         if kind>=2 {
            def ps=muzzle_mod.scope_origin(axes,slot)
            if !apart { _scope(ps,r,u,f,world) }
            if b.get("first_person",false) { _pip_request(kind,d,b,ps,r,u,f,world) }
         }
         ;; The barrel recoils and the view turns while the flash burns, so
         ;; follow the live bore. A muzzle against a wall burns at the wall.
         ;; A muzzle device moves the crown forward and shapes the flash.
         def muzzle=d.get("blocked",false) ? d["muzzle"] : _at(muzzle_mod.muzzle(axes,slot,imported),f,attach.length(d,slot))
         def f64 power=(i==0 ? 0.4 : (i==1 ? 0.75 : 1.0))*high(0.08,attach.stat(d,slot,"flash"))
         if int(d.get("shots",0))!=_shots_seen {
            _shots_seen=int(d.get("shots",0))
            effects.muzzle(muzzle,muzzle_mod.port(axes,slot),f,slot==attach.SMG ? v.vscale(r,-1.0) : r,u,power)
            for hit in d.get("impacts",[]) {
               ;; Pieces in the Effects hall have no colliders: ask by the line of fire.
               if d.contains("eye") && island.halls() { _=pieces.struck(d,hit["p"]) }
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
   _litter(d,world)
   gfx.set_model_matrix(world)
   if d.contains("eye") { effects.solids(d["eye"]) }
   if !buried_hidden { glass.draw_walls(d) }
   solid.flush()
   def ptr tree=state.get("tree",0)
   effects.ground(tree)
   if !buried_hidden { glass.draw(d) }
   if d.contains("eye") && !buried_hidden { pieces.far(d) pieces.sheer(d) }
}

fn veils(dict state,list world) {
   "Air streaks, smoke and sparks: after everything solid of every scene, or it shows through them."
   def d=state.get("drill",{})
   if !d.contains("eye") { return }
   gfx.set_model_matrix(world)
   if island.halls() && _seen(d,[plan.LAB_POOL_X,plan.LAB_POOL_LEVEL,plan.LAB_POOL_Z],6.5)>0 { effects.basin(float(d.get("lab_time",0.0)),d["eye"],tuning.fx_scale>0.0 ? float(d.get("pool_pressure",0.85)) : 0.0) }
   slipstream.draw(state,d["eye"])
   smoke.draw(d["eye"],world,engine_game.in_subview())
   gfx.set_model_matrix(world)
   effects.draw(d["eye"])
}
