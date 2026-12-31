;; The trace owns a CPU snapshot. Live jobs sample the same posed parts as the rasterizer.
module core.os.render.viewer.engine.editor.preview(request,release,advance,panel,busy,authored,invalidate_geometry,
   set_live,set_gpu,using_gpu,is_live,draw_live,wants_update,has_live_parts,posed,snapshot_ready,save_snapshot)
use core
use core.str as str
use core.math (min,max)
use core.math.parse.3d.gltf as gltf
use core.math.parse.3d.gltf.vertices as vertices
use core.math.physics.bvh as tri
use core.math.physics.collider as collider
use core.os.fs as fs
use core.os.render as gfx
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.graphics.trace.buckets as bucket
use core.os.render.viewer.graphics.trace.gpu as gpu
use core.os.render.viewer.graphics.lighting.sampling as lights
use core.os.render.viewer.graphics.trace.output as output
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.base.diagnostics.dump as profile

mut ptr job=0
mut ptr device_job=0
mut bool prefer_gpu=false
mut dict device_features={}

fn using_gpu() bool { device_job!=0 }

fn _drop_device() {
   if device_job { gpu.release(device_job) device_job=0 }
}

fn set_gpu(bool enabled) {
   if prefer_gpu==enabled { return }
   prefer_gpu=enabled
   if live { live_changed=true texture_current=false }
}

mut ptr tree=0
mut int texture= -1
mut int width=320
mut int height=180
mut int order=0
mut int pass_id=0
mut int samples=2
mut int bounces=1
mut bool denoise=false
mut bool screen_cache=false
mut int size_index=1
mut int size=16
mut int resolution=1
mut bool pending=false
mut bool paused=false
mut bool discard=false
mut bool follow=false
mut bool live=false
mut int live_width=160
mut int live_samples=16
mut int live_bounces=2
mut int sun_size=1
mut int key_index=0
def list _key_labels=["Daylight","Warm side","Cool rim","Overhead","No sun"]
def list _keys=[[],[-0.84,0.31,0.44,1.35,0.73,0.39],[0.46,0.48,-0.75,0.58,0.82,1.4],
   [0.0,1.0,0.0,1.0,1.0,1.0],[0.0,0.0,0.0,0.0,0.0,0.0]]
def list _sun_labels=["Point","Sun (0.53 deg)","Soft (2 deg)","Studio (6 deg)"]
def list _diameters=[0.0,0.53,2.0,6.0]
mut bool live_denoise=false
mut bool live_changed=false
mut bool geometry_invalid=false
mut list last_view=[]
mut bool moving_job=false
mut bool camera_moving_job=false
mut bool texture_current=false
mut bool view_invalid=false
mut int pose_revision=-1
mut int snapshot_time=0
mut bool _trace_wait_printed=false
def int max_live_triangles=100000
def int pose_interval_ns=60000000
mut str status=""
mut str destination="Render"
def list sizes=["8 px","16 px","32 px","64 px"]
def list widths=["160 px","320 px","640 px","1280 px"]
def list edge=[0.46,0.83,0.78,1.0]

fn _drop_texture() {
   if texture>=0 { _ = gfx.texture_destroy(texture) texture= -1 }
   texture_current=false
}

fn _reset_trace() {
   _drop_device()
   _drop_texture()
   if job { bucket.release(job) job=0 }
   if tree { tri.destroy(tree) tree=0 }
   live_changed=false
   pending=false paused=false discard=false geometry_invalid=false status="" last_view=[]
   pose_revision=-1 snapshot_time=0 moving_job=false camera_moving_job=false view_invalid=false
   _trace_wait_printed=false
}

fn release() {
   _reset_trace()
   live=false
}

fn request() { pending=true }

fn is_live() bool { live }

fn set_live(bool enabled) {
   if enabled==live { return }
   release()
   ;; Explicit Boolean constants keep the exported mode flag and the
   ;; internal pending state canonical on both native and boxed callers.
   if enabled { live=true pending=true }
}

fn busy() bool { pending || discard || geometry_invalid || (job && !paused && !bucket.finished(job)) }

fn wants_update() bool { busy() || ((follow || live) && job && !paused) }

fn invalidate_geometry() {
   if (follow || live) && job {
      geometry_invalid=true
      if live { texture_current=false }
   } elif live {
      pending=true
   }
}

fn _emission(dict scene) list {
   ;; Use the authored linear glTF emissive factor and strength, which are
   ;; also updated by the Material Inspector. Textured emission is not
   ;; evaluated by this diffuse CPU snapshot.
   mut emitters=[]
   for material in scene.get("gltf_data",{}).get("gltf",{}).get("materials",[]) {
      def rgb=material.get("emissiveFactor",[0.0,0.0,0.0])
      def extensions=material.get("extensions",{})
      def ext=is_dict(extensions) ? extensions.get("KHR_materials_emissive_strength",{}) : {}
      def strength=is_dict(ext) ? max(0.0,float(ext.get("emissiveStrength",1.0))) : 1.0
      emitters=emitters.append([max(0.0,float(rgb.get(0,0.0)))*strength,
            max(0.0,float(rgb.get(1,0.0)))*strength,max(0.0,float(rgb.get(2,0.0)))*strength])
   }
   emitters
}

fn _trace_owner(dict part,dict source) int {
   def color=int(part.get("base_color_u32",source.get("base_color_u32",0xffffff)))
   mut material=int(part.get("mat_idx",part.get("material_idx",-1)))
   if material<0 { material=int(source.get("mat_idx",source.get("material_idx",-1))) }
   lights.owner(color,material)
}

fn authored(dict scene,bool trace_materials=false) ptr {
   if !scene.contains("physics_source") {
      def group=gltf.gltf_to_mesh_group_indexed(scene.get("gltf_data"),0,0)
      if !is_dict(group) { return 0 }
      scene["physics_source"]=group.get("parts",[])
   }
   mut parts=[]
   for part in scene.get("physics_source",[]) {
      def entry=dict_clone(part)
      entry["node_idx"]=trace_materials ? _trace_owner(part,part) : int(part.get("base_color_u32",0xffffff))&0xffffff
      parts=parts.append(entry)
   }
   collider.from_parts(parts,64,false,false)
}

fn _has_cpu_parts(any scene) bool {
   if !is_dict(scene) { return false }
   for part in scene.get("parts",[]) {
      if is_dict(part) && part.get("vptr",0) { return true }
   }
   false
}

fn has_live_parts(any scene) bool {
   if !is_dict(scene) { return false }
   if !is_list(scene.get("parts")) || scene.get("parts").len <= 0 { return false }
   if _has_cpu_parts(scene) { return true }
   is_list(scene.get("physics_source")) || is_list(scene.get("collision_parts")) || scene.contains("gltf_data")
}

fn _live_source_parts(dict scene) list {
   if is_list(scene.get("physics_source")) && scene.get("physics_source").len > 0 {
      return scene.get("physics_source")
   }
   if is_list(scene.get("collision_parts")) && scene.get("collision_parts").len > 0 {
      return scene.get("collision_parts")
   }
   if !scene.contains("gltf_data") { return [] }
   def group=gltf.gltf_to_mesh_group_indexed(scene.get("gltf_data"),0,0)
   if !is_dict(group) { return [] }
   def parts=group.get("parts",[])
   if is_list(parts) { scene["physics_source"]=parts }
   is_list(parts) ? parts : []
}

fn _pick_source_part(list candidates,dict display) any {
   if candidates.len == 0 { return 0 }
   if candidates.len == 1 { return candidates[0] }
   for m in ["mat_idx","material_idx"] {
      if !display.contains(m) { continue }
      def want=display.get(m)
      if int(want)<0 { continue }
      for candidate in candidates {
         if is_dict(candidate) && candidate.contains(m) && candidate.get(m)==want { return candidate }
      }
   }
   ;; Grouped GPU render parts may drop the authored material index. Their
   ;; packed material fields still identify the source primitive.
   for candidate in candidates {
      if !is_dict(candidate) { continue }
      if int(candidate.get("base_color_u32",-1))==int(display.get("base_color_u32",-2)) &&
      int(candidate.get("emissive_u32",0))==int(display.get("emissive_u32",0)) &&
      int(candidate.get("material_u32",0))==int(display.get("material_u32",0)) { return candidate }
   }
   candidates[0]
}

fn _draft_matches(dict edit,dict part) bool {
   ;; The mesh editor indexes the authored accessor. Only substitute a
   ;; packed part when both the vertex and corner streams prove the mapping.
   if int(part.get("draft_node",-1))!=int(edit.get("node",-2)) ||
   int(part.get("vcnt",0))!=int(edit.get("count",-1)) ||
   int(part.get("primitive_mode",4))!=4 { return false }
   def int count=int(edit.get("count",0)), corners=int(edit.get("corners",0))
   def ptr vp=part.get("vptr",0),ip=part.get("iptr",0)
   if !vp || (ip ? int(part.get("icnt",0)) : count)!=corners { return false }
   def bool wide=part.get("index_type_u32",false) ? true : false
   for i in range(corners) {
      def int source=ip ? (wide ? int(load32(ip,4*i)) : int(load16(ip,2*i))) : i
      if source!=vertices.index_at(edit,i) { return false }
   }
   for i in range(count) {
      def list xyz=vertices.original(edit,i)
      if xyz.len!=3 || abs(float(xyz[0])-float(load32_f32(vp,64*i)))>0.000001 ||
      abs(float(xyz[1])-float(load32_f32(vp,64*i+4)))>0.000001 ||
      abs(float(xyz[2])-float(load32_f32(vp,64*i+8)))>0.000001 { return false }
   }
   true
}

fn _trace_drafts(dict scene,list parts) ptr {
   ;; A live trace previews committed mesh drafts without changing the saved
   ;; asset or borrowing mutable editor buffers. Ambiguous packed mappings
   ;; are rejected rather than tracing the wrong primitive.
   def dict sessions=scene.get("vertex_sessions",{})
   mut list buffers=[]
   defer { for p in buffers { free(p) } }
   mut list used=[]
   for key in sessions.keys() {
      def dict edit=sessions.get(key,{})
      def dict changes=edit.get("changes",{})
      if changes.len==0 { continue }
      mut int match_at=-1
      for i in range(parts.len) {
         if !_draft_matches(edit,parts[i]) { continue }
         if match_at>=0 { match_at=-2 break }
         match_at=i
      }
      if match_at<0 || used.contains(match_at) {
         if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] live GI mesh draft mapping unavailable",key,match_at) }
         return 0
      }
      def dict part=parts[match_at]
      def int bytes=64*int(part.get("vcnt",0))
      def ptr copy=malloc(bytes)
      if !copy { return 0 }
      buffers=buffers.append(copy)
      memcpy(copy,part.get("vptr"),bytes)
      for id in changes.keys() {
         def int vertex=str.atoi(to_str(id))
         def list xyz=vertices.position(edit,vertex)
         if vertex<0 || vertex>=int(part.get("vcnt",0)) || xyz.len!=3 { return 0 }
         for a in range(3) { store32_f32(copy,float(xyz[a]),64*vertex+4*a) }
      }
      part["vptr"]=copy
      used=used.append(match_at)
      if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] live GI mesh draft",key,"changed vertices",changes.len) }
   }
   collider.from_parts(parts,64,false,false,false)
}

fn _posed_from_display(dict scene,bool trace_materials=false) ptr {
   def list display=scene.get("parts",[])
   def list source=_live_source_parts(scene)
   if source.len == 0 { return 0 }
   mut dict by_node=dict(max(8,source.len*2))
   for source_part in source {
      if !is_dict(source_part) { continue }
      def int node=int(source_part.get("node_idx",-1))
      if node < 0 { continue }
      mut existing=by_node.get(node,0)
      if is_list(existing) { existing=existing.append(source_part) }
      else { existing=[source_part] }
      by_node[node]=existing
   }
   mut list parts=[]
   mut int faces=0
   for display_part in display {
      if !is_dict(display_part) { continue }
      def bool visible=display_part.get("visible",true) ? true : false
      if !visible { continue }
      def int node=int(display_part.get("node_idx",-1))
      mut candidates=by_node.get(node,0)
      if !is_list(candidates) {
         def instance_source=display_part.get("instance_source",0)
         if is_dict(instance_source) {
            def int source_node=int(instance_source.get("node_idx",-1))
            candidates=by_node.get(source_node,0)
         }
      }
      if !is_list(candidates) { continue }
      def source_part=_pick_source_part(candidates,display_part)
      if !is_dict(source_part) || !source_part.get("vptr",0) { continue }
      def int n=int(source_part.get("iptr",0) ? source_part.get("icnt",0) : source_part.get("vcnt",0))
      if n < 3 { continue }
      faces+=n/3
      if faces>max_live_triangles {
         if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] live GI triangle budget", faces, max_live_triangles, "parts", parts.len) }
         return 0
      }
      def dict entry={
         "vptr": source_part.get("vptr",0),
         "vcnt": int(source_part.get("vcnt",0)),
         "iptr": source_part.get("iptr",0),
         "icnt": int(source_part.get("icnt",0)),
         "index_type_u32": source_part.get("index_type_u32",false) ? true : false,
         "primitive_mode": int(source_part.get("primitive_mode",4)),
         "draft_node": int(source_part.get("node_idx",-1)),
         "node_idx": trace_materials ? _trace_owner(display_part,source_part) : (node >= 0 ? node : int(source_part.get("node_idx",-1))),
         "base_color_u32": int(display_part.get("base_color_u32",source_part.get("base_color_u32",0xffffff))),
         "model": display_part.get("model",source_part.get("model",0)),
         "visible": true
      }
      parts=parts.append(entry)
   }
   if parts.len == 0 {
      if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] live GI no traceable display parts", display.len, "source", source.len) }
      return 0
   }
   trace_materials ? _trace_drafts(scene,parts) : collider.from_parts(parts,64,false,false,true)
}

fn posed(dict scene,bool trace_materials=false) ptr {
   "Copies visible indexed CPU parts after animation, skinning, or simulation has published its pose."
   def list parts=scene.get("parts",[])
   if !_has_cpu_parts(scene) { return _posed_from_display(scene,trace_materials) }
   mut int faces=0
   for part in parts {
      if !is_dict(part) || !part.get("visible",true) || !part.get("vptr",0) { continue }
      faces+=int(part.get("iptr",0) ? part.get("icnt",0) : part.get("vcnt",0))/3
      if faces>max_live_triangles {
         if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] live GI triangle budget", faces, max_live_triangles) }
         return 0
      }
   }
   if !trace_materials { return collider.from_parts(parts,64,false,false,true) }
   mut trace_parts=[]
   for part in parts {
      if !is_dict(part) { continue }
      def entry=dict_clone(part)
      entry["draft_node"]=int(part.get("node_idx",-1))
      entry["node_idx"]=_trace_owner(part,part)
      trace_parts=trace_parts.append(entry)
   }
   _trace_drafts(scene,trace_parts)
}

fn _trace_height(int w,f64 aspect) int {
   int(max(1.0,min(4096.0,float(w)/max(0.1,aspect)+0.5)))
}

fn _start_job(dict scene,list source_to_clip,f64 aspect,bool moving,bool camera_moving) bool {
   ;; A camera or resolution change only invalidates the accumulator. The
   ;; owned triangle tree is independent of the camera and can be reused.
   def next_width=live ? (moving ? 96 : live_width) : 160<<resolution
   live_changed=false
   def next_height=_trace_height(next_width,aspect)
   if width!=next_width || height!=next_height { _drop_texture() }
   texture_current=false
   _drop_device()
   if job { bucket.release(job) job=0 }
   width=next_width
   height=next_height
   size=live ? 8 : 8<<size_index
   def inverse=mat.mat4_inverse(source_to_clip)
   def emitters=_emission(scene)
   def f64 sun=moving && live ? 0.0 : float(_diameters[sun_size])
   def bool attempt=prefer_gpu && gfx.vk_available()
   job=live ? bucket.create(tree,inverse,width,height,size,1,moving ? 1 : live_samples,0,live_bounces,live_denoise && !moving,emitters,!moving && !attempt,false,!profile.env_truthy_cached("NY_UI_DISABLE_RAY_SORT"),!moving && profile.env_truthy_cached("NY_UI_SDF_PROXY"),sun,_keys[key_index]) :
   bucket.create(tree,inverse,width,height,size,order,samples,pass_id,bounces,denoise,emitters,false,screen_cache,true,false,sun,_keys[key_index])
   if !job { _reset_trace() status="Choose a smaller output." return false }
   status=""
   if attempt && !bucket.emissive_count(job) && !bucket.radiance_enabled(job) {
      device_job=gpu.create(tree,width,height)
      if device_job && device_features.len==0 { device_features=own(gpu.features()) }
   }
   if prefer_gpu && !device_job { status="CPU fallback for this device, scene or pass." }
   if !live && screen_cache && denoise && bounces==1 && (pass_id==5 || pass_id==7) && !bucket.radiance_enabled(job) {
      status="Radiance cache unavailable at this extent; using the ordinary filter."
   }
   moving_job=moving
   camera_moving_job=camera_moving
   if follow || live { last_view=own(slice(source_to_clip,0,source_to_clip.len)) }
   true
}

fn _begin(any scene,list source_to_clip,f64 aspect,bool moving,bool camera_moving) {
   _reset_trace()
   if !is_dict(scene) || (!live && !scene.contains("gltf_data")) {
      status=live ? "Load a scene with traceable geometry first." : "Load a glTF model first."
      return
   }
   if live {
      if has_live_parts(scene) { tree=posed(scene,true) }
   } else { tree=authored(scene,true) }
   if !tree { status="No traceable triangles. Live GI supports up to 100,000 visible triangles." return }
   pose_revision=int(scene.get("geometry_revision",0))
   snapshot_time=ticks()
   if _start_job(scene,source_to_clip,aspect,moving,camera_moving) && live && profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      print("[studio] live GI snapshot",pose_revision,"triangles",tri.face_count(tree),"emissive",bucket.emissive_count(job),"moving",moving)
   }
}

fn advance(any scene,list source_to_clip,f64 aspect,bool moving=false,bool camera_moving=false) bool {
   if discard { release() return true }
   if geometry_invalid && !live {
      release()
      status="Geometry changed. Start a new preview of the authored mesh."
      return true
   }
   if source_to_clip.len!=18 || !(aspect>0.0) {
      def changed=live && !view_invalid
      view_invalid=true
      if live { texture_current=false }
      return changed
   }
   def recovering_view=view_invalid
   view_invalid=false
   def starting=pending
   if pending {
      _begin(scene,source_to_clip,aspect,moving || (live && camera_moving),live && camera_moving)
   }
   if !job || paused { return starting }
   if !is_dict(scene) {
      _reset_trace()
      status="Load a scene with traceable geometry first."
      return true
   }
   def revision=int(scene.get("geometry_revision",0))
   def camera_changed=(follow || live) && source_to_clip!=last_view
   ;; Also detect wheel, saved-view and scripted camera changes even when
   ;; there is no held input. On the next stable frame resume accumulation.
   def navigating=live && (camera_moving || camera_changed)
   def trace_moving=moving || navigating
   def reconfigure=(follow || live) && (height!=_trace_height(width,aspect) || (live && (live_changed || trace_moving!=moving_job)))
   def needs_pose=live && (geometry_invalid || revision!=pose_revision)
   if needs_pose && moving && !bucket.finished(job) && profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      if !_trace_wait_printed {
         _trace_wait_printed=true
         print("[studio] live GI waiting revision", revision, "pose", pose_revision, "done", bucket.completed(job), "/", bucket.tiles(job))
      }
   } else { _trace_wait_printed=false }
   ;; A continuously moving camera must not force repeated BVH construction
   ;; for animated geometry. Keep the existing snapshot until the next pose
   ;; interval, or rebuild immediately once geometry itself has settled.
   def refresh_pose=needs_pose && (!moving || (bucket.finished(job) && ticks()-snapshot_time>=pose_interval_ns))
   mut bool changed=starting || recovering_view
   if refresh_pose {
      def next=posed(scene,true)
      if !next {
         if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] live GI rebuild failed") }
         _reset_trace()
         status="Live GI could not rebuild the visible mesh."
         return true
      }
      ;; The old job borrows the old tree. Retarget it before destroying
      ;; that tree, or discard the old accumulator on a format change.
      if reconfigure {
         bucket.release(job)
         job=0
      } else {
         _=bucket.retarget(job,next,mat.mat4_inverse(source_to_clip),true,_emission(scene))
         if device_job && !gpu.upload(device_job,next) {
            _drop_device()
            device_job=gpu.create(next,width,height)
         }
         if device_job && bucket.emissive_count(job)>0 { _drop_device() }
         if prefer_gpu && !device_job { status="Tracing this pose on CPU." }
      }
      tri.destroy(tree)
      tree=next
      texture_current=false
      geometry_invalid=false
      pose_revision=revision
      snapshot_time=ticks()
      changed=true
      if job && profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] live GI reset pose",revision,"samples",bucket.completed(job),"filter ready",bucket.filter_ready(job)) }
   }
   if reconfigure {
      if !_start_job(scene,source_to_clip,aspect,trace_moving,navigating) { return true }
      changed=true
   } elif camera_changed && tree && !refresh_pose {
      if bucket.retarget(job,tree,mat.mat4_inverse(source_to_clip)) {
         texture_current=false
         changed=true
      }
      if live && profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] live GI reset camera","samples",bucket.completed(job),"filter ready",bucket.filter_ready(job)) }
   }
   if camera_changed && !reconfigure {
      last_view=own(slice(source_to_clip,0,source_to_clip.len))
   }
   camera_moving_job=navigating
   if !bucket.finished(job) {
      def start=ticks()
      if device_job && !bucket.filtering(job) {
         if !gpu.advance(device_job,job) {
            _drop_device()
            status="GPU unavailable. Continuing on CPU."
         }
      }
      if !device_job || bucket.filtering(job) {
         while bucket.next(job) {
            if ticks()-start>=3000000 { break }
         }
      }
      changed=true
      if live && bucket.finished(job) && profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
         print("[studio] live GI converged",width,height,"tile work",bucket.completed(job),"/",bucket.work(job),"adaptive",!trace_moving,"radial depth probes",bucket.depth_probes(job),"guided cells",bucket.guided_cells(job),"sorted rays",bucket.sorted_rays(job),"ray waves",bucket.ray_waves(job),"SDF tested",bucket.proxy_tested(job),"rejected",bucket.proxy_rejected(job),"marched",bucket.proxy_marched(job))
      }
   }
   if trace_moving && !bucket.finished(job) { return changed }
   if changed && (!live || !geometry_invalid) {
      if texture<0 {
         texture=gfx.texture_create_rgba(width,height,bucket.pixels(job))
         texture_current=texture>=0
      } elif gfx.texture_update_rgba(texture,width,height,bucket.pixels(job)) {
         texture_current=true
      } else {
         _drop_texture()
         status="Preview update failed. Export is still available."
      }
   }
   if tree && bucket.finished(job) && !follow && !live { tri.destroy(tree) tree=0 }
   changed
}

fn draw_live(f64 x,f64 y,f64 w,f64 h) bool {
   if !live || pending || discard || !texture_current || geometry_invalid || view_invalid || texture<0 || w<=0.0 || h<=0.0 { return false }
   gfx.draw_sprite(texture,x,y,w,h)
}

fn snapshot_ready() bool {
   "A completed, exportable snapshot of the current trace target."
   job && !live_changed && !pending && !discard && !geometry_invalid && !view_invalid && !camera_moving_job && bucket.finished(job)
}

fn save_snapshot(str path,bool hdr) bool {
   "Save the selected completed PNG or linear EXR view, including live GI."
   if !snapshot_ready() { status="Wait for the current snapshot to finish." return false }
   if path.len==0 { status="Choose a writable path." return false }
   if fs.is_file(path) { status="File exists. Choose a new name." return false }
   def saved=output.save(job,path,hdr)
   status=saved ? "Saved "+path : "Choose a writable path."
   saved
}

fn _save(bool hdr) {
   _=save_snapshot(destination+(hdr ? ".exr" : ".png"),hdr)
}

fn _image() {
   if texture<0 || !texture_current { return }
   def w=gui.remaining_w()
   def h=w*float(height)/float(width)
   def rect=gui.image("bucket_image",texture,w,h)
   if device_job || bucket.finished(job) || bucket.filtering(job) { return }
   def id=bucket.next_tile(job)
   def cols=int((width+size-1)/size)
   def scale=w/float(width)
   def x0=(id%cols)*size
   def y0=int(id/cols)*size
   def x=float(rect[0])+float(x0)*scale
   def y=float(rect[1])+float(y0)*scale
   def dx=float(min(size,width-x0))*scale
   def dy=float(min(size,height-y0))*scale
   _ = gui.paint_rect(x,y,dx,1.0,edge)
   _ = gui.paint_rect(x,y+dy-1.0,dx,1.0,edge)
   _ = gui.paint_rect(x,y,1.0,dy,edge)
   _ = gui.paint_rect(x+dx-1.0,y,1.0,dy,edge)
}

fn panel() {
   if !gui.collapsing_header("bucket_tools","Ray tracing",true) { return }
   if !job || live {
      set_gpu(gui.checkbox("bucket_gpu","Use Vulkan compute",prefer_gpu))
      _=gui.tooltip("Trace one sample per pixel per update. Emissive sampling and screen radiance use the CPU.")
   }
   if device_job {
      gui.text_colored("Vulkan · progressive BVH tracing","accent")
      if device_features.get("ray_query",false) && device_features.get("acceleration_structure",false) {
         _=gui.tooltip("This GPU also supports hardware ray queries. The preview traverses the Studio BVH in compute.")
      }
   } elif job { gui.text_colored("CPU · tiled tracing","text_dim") }
   if gui.checkbox("bucket_live","Path trace viewport",live)!=live { set_live(!live) }
   if live || !job {
      def int key=gui.combo_box("trace_key","Key light",_key_labels,key_index,gui.remaining_w(),5)
      if key!=key_index { key_index=key live_changed=true texture_current=false }
      def int source=gui.combo_box("trace_source","Sun diameter",_sun_labels,sun_size,gui.remaining_w(),4)
      if source!=sun_size { sun_size=source live_changed=true texture_current=false }
      _=gui.tooltip("Larger sources soften distant shadows. Accumulate more samples to reduce grain.")
   }
   if live {
      ;; Changes invalidate samples, never the triangle tree. While navigating
      ;; the 96 px single-sample job keeps camera feedback inexpensive.
      def pixels=gui.slider_int("live_width","Still width (px)",live_width,96,480)
      def spp=gui.slider_int("live_samples","Samples per pixel",live_samples,1,64)
      def depth=gui.slider_int("live_bounces","Diffuse bounces",live_bounces,0,8)
      def filter=gui.checkbox("live_filter","Denoise",live_denoise)
      if pixels!=live_width || spp!=live_samples || depth!=live_bounces || filter!=live_denoise {
         live_width=pixels live_samples=spp live_bounces=depth live_denoise=filter
         live_changed=true texture_current=false
      }
      if job { gui.text_colored(camera_moving_job ? "Tracing moving view" : (moving_job ? "Tracing moving geometry" : (bucket.finished(job) ? "Live GI converged" : "Accumulating samples")), "text_dim") }
      if !job && !pending && gui.button("bucket_retry","Retry preview",132.0) { request() }
      if snapshot_ready() {
         destination=gui.input_text("bucket_dest","Snapshot name",destination,"Path without extension",0.0)
         if gui.button("bucket_png","Save PNG",98.0) { _save(false) }
         gui.same_line()
         if gui.button("bucket_exr","Save EXR",98.0) { _save(true) }
      }
      if status.len>0 { gui.text_colored(status,"text_dim") }
      return
   }
   if job {
      _image()
      def cached=bucket.radiance_enabled(job)
      if bucket.filtering(job) { gui.text_colored(cached ? "Building adaptive radiance cache" : "Filtering the accumulated image","text_dim") }
      elif device_job { gui.text_colored(bucket.passes[pass_id]+"    "+to_str(int(bucket.completed(job)/bucket.tiles(job)))+" / "+to_str(samples)+" samples","text_dim") }
      else { gui.text_colored(bucket.passes[pass_id]+"    "+to_str(bucket.completed(job))+" / "+to_str(bucket.tiles(job)*samples)+" tiles","text_dim") }
      if cached {
         gui.text_colored(to_str(bucket.radiance_probes(job))+" probes / "+to_str(bucket.radiance_rays(job))+" rays","text_dim")
      }
      if !bucket.finished(job) {
         if gui.button("bucket_pause",paused ? "Resume" : "Pause",92.0) { paused=!paused }
         gui.same_line()
         if gui.button("bucket_cancel","Cancel",86.0) { discard=true }
      } else {
         if bucket.filter_ready(job) {
            def show=gui.checkbox("bucket_filtered",cached ? "Show cached radiance" : "Show denoised image",bucket.filtered(job))
            if bucket.show_filtered(job,show) && texture>=0 {
               _=gfx.texture_update_rgba(texture,width,height,bucket.pixels(job))
            }
         }
         destination=gui.input_text("bucket_dest","Output name",destination,"Path without extension",0.0)
         if gui.button("bucket_png","Save PNG",98.0) { _save(false) }
         gui.same_line()
         if gui.button("bucket_exr","Save EXR",98.0) { _save(true) }
         gui.same_line()
         if gui.button("bucket_new","New render",104.0) { discard=true }
      }
   } else {
      def half=(gui.remaining_w()-6.0)*0.5
      pass_id=gui.combo_box("bucket_aov","Pass",bucket.passes,pass_id,half,8)
      gui.same_line(6.0)
      resolution=gui.combo_box("bucket_resolution","Width",widths,resolution,half,4)
      order=gui.combo_box("bucket_order","Tile order",bucket.orders,order,half,3)
      gui.same_line(6.0)
      size_index=gui.combo_box("bucket_size","Tile size",sizes,size_index,half,4)
      samples=gui.slider_int("bucket_samples","Samples per pixel",samples,1,128)
      bounces=gui.slider_int("bucket_bounces","Diffuse bounces",bounces,1,8)
      follow=gui.checkbox("bucket_follow","Follow camera",follow)
      _=gui.tooltip("Restart samples when the view changes. Renders authored geometry.")
      if pass_id==0 || pass_id>=4 {
         denoise=gui.checkbox("bucket_denoise","Denoise",denoise)
         _=gui.tooltip("Filter the accumulated image using surface depth, normals and material")
      }
      if denoise && bounces==1 && (pass_id==5 || pass_id==7) {
         screen_cache=gui.checkbox("bucket_radiance","Adaptive screen radiance",screen_cache)
         _=gui.tooltip("Share one-bounce radiance in 16, 8 or 4 pixel cells. Raw samples remain available. Up to 262144 pixels.")
      }
      if gui.button("bucket_run","Render view",132.0) { request() }
   }
   if status.len>0 { gui.text_colored(status,"text_dim") }
}
