;; Explicit opt-in for static geometry in the selected scene. Bake on the update path. Every
;; pass, including depth and shadows, uses the same representation this frame.
module core.os.render.viewer.engine.editor.inspect.distance(request,apply,panel,select_mesh,release,changed,has_surfaces,bind_irradiance,uses_irradiance,invalidate_irradiance,refresh_irradiance,sync_scene,set_world_light,set_world_sun,world_light_status,enabled)
use core
use core.common as common
use core.math (sqrt,max,min)
use core.math.physics.bvh as tri
use core.os.render.viewer.graphics.voxel.surface as volume
use core.os.render.viewer.graphics.voxel.rays as voxel_rays
use core.os.render.viewer.graphics.lighting.irradiance as irradiance_cache
use core.os.render.viewer.graphics.world.lighting as world_light
use core.os.render.viewer.graphics.world.lightmap as authored_lightmap
use core.os.render.viewer.graphics.world.reflection as world_reflection
use core.os.render.viewer.graphics.world.scene as world_scene
use core.math.physics.collider as collider
use core.os.render.backend.vk.lighting.irradiance as irradiance_gpu
use core.os.render.viewer.graphics.geometry.clusters as geo
use core.os.render.viewer.graphics.geometry.impostor as impostor_bake
use core.os.render.viewer.engine.editor.preview as preview
use core.os.render.viewer.engine.editor.inspect.impostor as impostor
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render as gfx
use core.os.render.window as ui_window
use core.os.render.backend.vk.renderer as vk_renderer
use core.os.render.viewer.graphics.lighting as lighting
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.viewer.base.diagnostics.dump as profile

mut list _detail_bounds=[]
mut ptr _detail_box=0
mut any cells=0
mut any horizon=0
mut int mode=0
mut int _last_detail=0
mut int resolution=32
mut int light_bounces=2
mut bool baked_light=false
mut int atlas_texture=-1
mut int reflection_texture=-1
mut bool reflections=false
mut bool compute_reflections=false
mut ptr atlas=0

;; The dense authored light signal survives screen-size LOD changes. Only the
;; tiny compact octree and its GPU material atlas are regenerated per camera;
;; transport, visibility, source materials and reflections are not rebaked.
mut ptr _dense_atlas=0
mut ptr _gpu_cache_ctx=0
mut int _last_cache_budget= -1
mut int _last_cache_depth= -1
mut int _last_cache_nodes=0
mut bool _cache_gpu_active=false

;; Optional static PBR fallback representations. Only the current asset's
;; authored transport is owned here; material/glTF bindless maps stay intact.
mut str _world_light_mode="off"
mut bool _world_light_overridden=false
mut dict _world_light_cache={}
mut ptr _world_light_raw=0
mut list _world_sun=[0.35,0.85,0.4]
mut bool _world_light_dirty=false
mut dict _authored_lightmap_stats={}
mut dict _world_reflection_stats={}
mut ptr _world_reflection_tree=0
mut ptr _world_reflection_raw=0
mut list _planar_eye=[]
mut int _planar_axis=1
mut f64 _planar_coordinate=0.0
mut int _last_probe_pixels=-1
mut dict _scene_classes={}
mut list _scene_signature=[]
mut int _scene_geometry_revision=-1
mut int _scene_material_revision=-1
mut bool _mixed_world=false
def list _probe_eye_inverse=mat.mat4_identity()
def list no_matrix=[]
mut f64 far=24.0
mut f64 very_far=80.0
mut f64 impostor_distance=6.0
mut bool _auto_billboard_active=false
mut str status=""
mut bool changed=false
mut bool pending=false
def list choices=["Original","Automatic","Voxels","Merged horizon","Voxel radiance","Baked indirect on materials","Directional impostor"]

fn request(int kind,bool voxel_rays=reflections,bool compute=compute_reflections) {
   if kind<0 || kind>=choices.len { return }
   compute_reflections=compute
   reflections=voxel_rays || compute
   changed=true
   _last_detail=0
   _auto_billboard_active=false
   def prior=mode
   if prior==1 && kind!=1 && kind!=6 { impostor.release() }
   mode=kind
   if mode==1 && prior!=1 { pending=true }
   elif mode==5 { pending=atlas_texture<0 }
   elif mode==6 { pending=!impostor.ready() }
   else { pending=mode>0 && (!is_dict(cells) || baked_light!=(mode==4)) }
}

fn has_surfaces() bool {
   if mode==6 { return impostor.ready() }
   mode>0 && mode<5 && !pending && is_dict(cells) && (mode==4 ? baked_light : !baked_light && is_dict(horizon))
}

fn uses_irradiance() bool { mode==5 && !pending && atlas_texture>=0 }

fn enabled() bool { pending || has_surfaces() || uses_irradiance() || ((mode==6 || mode==1) && impostor.busy()) }

fn _current_world_mode() str {
   ;; Resolve environment at BAKE TIME. Module-global environment reads can
   ;; run during VM/bootstrap and capture the wrong process's empty value.
   def str requested=_world_light_overridden ? _world_light_mode :
   common.env_trim("NY_UI_WORLD_LIGHT_MODE")
   world_light.mode_valid(requested) ? requested : "off"
}

fn world_light_status() str {
   def str variant=_current_world_mode()
   variant+" | "+(uses_irradiance() ? "bound" : "not baked")+
   " | "+to_str(_authored_lightmap_stats.len>0 ? _authored_lightmap_stats : _world_reflection_stats.len>0 ? _world_reflection_stats : world_light.stats(_world_light_cache))
}

fn set_world_light(str variant) bool {
   "Select real static/PBR fallbacks by Engine command; all share the
   existing lit material atlas ABI and remain independent of dynamic voxels."
   if !world_light.mode_valid(variant) { return false }
   if _current_world_mode()==variant && (uses_irradiance() || (variant=="off" && mode!=5)) { return true }
   _world_light_mode=variant
   _world_light_overridden=true
   ;; A user who selects `worldlight photons` from the default Beauty view
   ;; expects the fallback to ACTIVATE, not merely change an inert preference.
   ;; `off` restores the ordinary mode-5 lighting bake when already active.
   if variant!="off" || mode==5 {
      request(5,reflections,compute_reflections)
      ;; The normal request() only sets pending when no atlas exists; a
      ;; technique switch MUST replace an already-baked atlas as well.
      pending=true
      changed=true
   }
   true
}

fn set_world_sun(f64 x,f64 y,f64 z) bool {
   "Relight cached PRT SH coefficients without a new BVH visibility bake."
   if x*x+y*y+z*z<0.0001 || abs(x)>100.0 || abs(y)>100.0 || abs(z)>100.0 { return false }
   _world_sun[0]=x
   _world_sun[1]=y
   _world_sun[2]=z
   _world_light_dirty=true
   if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      print("[studio] worldlight sun set",_world_sun)
   }
   true
}

fn bind_irradiance(list model,bool allowed) {
   if !uses_irradiance() || !allowed {
      gfx.renderer_set_voxel_irradiance(-1,0,0,no_matrix)
      return
   }
   if _authored_lightmap_stats.len>0 {
      gfx.renderer_set_voxel_irradiance(atlas_texture,0,0,no_matrix)
      return
   }
   def list inv=mat.mat4_inverse(model)
   if float(inv.get(17,0))==0.0 {
      if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] world bind singular",model) }
      gfx.renderer_set_voxel_irradiance(-1,0,0,no_matrix)
      return
   }
   def f64 scale=1.0/load64_f64(atlas,16)
   ;; Construct an independent homogeneous cell transform: multiply the
   ;; inverse model by the voxel scale and translation, with no mutation of
   ;; a shared global scratch matrix.
   def f64 ox=load64_f64(atlas,24),oy=load64_f64(atlas,32),oz=load64_f64(atlas,40)
   def list world_to_cell=[4,4,
      float(inv[2])*scale,float(inv[3])*scale,float(inv[4])*scale,float(inv[5]),
      float(inv[6])*scale,float(inv[7])*scale,float(inv[8])*scale,float(inv[9]),
      float(inv[10])*scale,float(inv[11])*scale,float(inv[12])*scale,float(inv[13]),
      (float(inv[14])-ox)*scale,(float(inv[15])-oy)*scale,(float(inv[16])-oz)*scale,float(inv[17])]
   ;; A negative tile count marks a mixed static/raster source. The shader
   ;; retains SSR for visible posed, cutout and optical geometry, with the
   ;; alternate atlas supplying offscreen/missed rays.
   def int tiles=int(load32(atlas,12))
   gfx.renderer_set_voxel_irradiance(atlas_texture,load32(atlas,8),_mixed_world ? -tiles : tiles,world_to_cell,
      reflections || _world_reflection_stats.len>0 ? reflection_texture : -1)
   if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      print("[studio] world bind",atlas_texture,"res",load32(atlas,8),"tiles",load32(atlas,12),
         "cell",load64_f64(atlas,16),"origin",[load64_f64(atlas,24),load64_f64(atlas,32),load64_f64(atlas,40)],
         "matrix",world_to_cell,"scale",scale,"reflection",reflection_texture)
   }
}

fn _release_atlas() {
   if atlas_texture>=0 {
      gfx.renderer_set_voxel_irradiance(-1,0,0,no_matrix)
      _=gfx.texture_destroy(atlas_texture)
      atlas_texture=-1
   }
   if reflection_texture>=0 { _=gfx.texture_destroy(reflection_texture) reflection_texture=-1 }
   if _gpu_cache_ctx { irradiance_gpu.release(_gpu_cache_ctx) _gpu_cache_ctx=0 }
   world_light.release(_world_light_cache)
   _world_light_cache={}
   if atlas && atlas!=_dense_atlas { free(atlas) }
   if _dense_atlas { free(_dense_atlas) }
   if _world_light_raw && _world_light_raw!=_dense_atlas { free(_world_light_raw) }
   atlas=0 _dense_atlas=0
   _world_light_raw=0 _world_light_dirty=false
   _authored_lightmap_stats={}
   _world_reflection_stats={}
   if _world_reflection_tree { tri.destroy(_world_reflection_tree) }
   if _world_reflection_raw { free(_world_reflection_raw) }
   _world_reflection_tree=0 _world_reflection_raw=0 _planar_eye=[]
   _last_probe_pixels=-1
   _last_cache_budget= -1 _last_cache_depth= -1 _last_cache_nodes=0
   _cache_gpu_active=false
   _scene_classes={} _scene_signature=[] _scene_geometry_revision=-1 _scene_material_revision=-1 _mixed_world=false
}

fn sync_scene(any scene) bool {
   ;; Animating only excluded parts does not invalidate the static cache.
   ;; Changes to included geometry/visibility/materials disable the old
   ;; atlas immediately and schedule a new bake outside the render pass.
   if !uses_irradiance() || _scene_signature.len==0 || !is_dict(scene) { return false }
   def int geometry=int(scene.get("geometry_revision",0)),material=int(scene.get("material_tweak_revision",0))
   if geometry==_scene_geometry_revision && material==_scene_material_revision { return false }
   def current=world_scene.select(scene,_scene_classes,false)
   _scene_geometry_revision=geometry
   _scene_material_revision=material
   if !current.contains("error") && eq(current.get("signature",[]),_scene_signature) &&
   bool(current.get("mixed",false))==_mixed_world {
      if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
         print("[studio] world subset retained",geometry,material)
      }
      return false
   }
   pending=true changed=true
   status="Selected geometry or material changed. Rebuilding the static cache; screen-space reflections remain available."
   if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      print("[studio] world subset invalidated",geometry,material,current.get("error",""))
   }
   true
}

fn _cached_atlas(ptr source,int budget,int pixels) list {
   "Reconstruct an owned shader atlas from a GPU-allocated or CPU fallback tree.
   Returns [atlas, live nodes, GPU dispatch confirmed], never owns the source."
   if !source { return [0,0,false] }
   def bool timing=profile.env_truthy_cached("NY_UI_BAKE_PROFILE")
   def int started=timing ? ticks() : 0
   mut built=_gpu_cache_ctx ? irradiance_gpu.run(_gpu_cache_ctx,source,budget,pixels) : {}
   mut bool gpu_used=is_dict(built) && bool(built.get("gpu_backend",false)) &&
   int(built.get("gpu_stage_mask",0))==7 && int(built.get("gpu_dispatches",0))==3
   if !gpu_used {
      built=irradiance_cache.build(source,budget,pixels)
   }
   if !is_dict(built) || !built.get("nodes",0) { return [0,0,false] }
   def int planned=timing ? ticks() : 0
   def compact=irradiance_cache.atlas(built)
   if timing { print("[bake:cache] plan",float(planned-started)/1e6,"atlas",float(ticks()-planned)/1e6,"gpu",gpu_used) }
   def int nodes=int(built.get("committed_nodes",0))
   irradiance_cache.release(built)
   [compact,compact ? nodes : 0,compact ? gpu_used : false]
}

fn _upload_world_reflection(dict capture) bool {
   def ptr pixels=capture.get("pixels",0)
   if !pixels { return false }
   def int w=int(capture.get("width",0)),h=int(capture.get("height",0))
   mut bool uploaded=false
   if reflection_texture>=0 {
      uploaded=gfx.texture_update_rgba(reflection_texture,w,h,pixels)
   } else {
      reflection_texture=gfx.texture_create_rgba(w,h,pixels)
      uploaded=reflection_texture>=0
   }
   free(pixels)
   _=capture.set("pixels",0)
   if uploaded {
      _world_reflection_stats=capture
      if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
         print("[studio] world reflection capture",capture)
      }
   }
   uploaded
}

fn _refresh_planar(list eye) bool {
   if !_world_reflection_tree || !_world_reflection_raw { return false }
   def f64 threshold=load64_f64(_world_reflection_raw,16)*0.025
   if _planar_eye.len==3 && abs(float(eye[0])-float(_planar_eye[0]))<threshold &&
   abs(float(eye[1])-float(_planar_eye[1]))<threshold && abs(float(eye[2])-float(_planar_eye[2]))<threshold { return false }
   def capture=world_reflection.planar(_world_reflection_raw,_world_reflection_tree,_planar_axis,_planar_coordinate,eye)
   if !_upload_world_reflection(capture) { return false }
   _planar_eye=[eye[0],eye[1],eye[2]]
   true
}

fn refresh_irradiance(any scene,f64 eye_x,f64 eye_y,f64 eye_z,f64 fov,int viewport_h,list source_model=[]) bool {
   "Dynamically rebudget the EXISTING static irradiance signal after camera or
   viewport changes. Quantized screen-size nodes prevent per-frame churn ;
   the reused GPU context dispatches outside the render pass."
   if !uses_irradiance() || !_dense_atlas || !is_dict(scene) ||
   !gfx.vk_available() || viewport_h<1 { return false }
   def int pixels=irradiance_cache.projected_pixels_live(scene,viewport_h,eye_x,eye_y,eye_z,fov)
   def int budget=irradiance_cache.budget_for_pixels(pixels)
   def int depth=irradiance_cache.lod_depth(int(load32(_dense_atlas,8)),pixels)
   def bool wants_clip=to_str(_world_light_cache.get("mode",""))=="probes"
   def bool wants_prt=to_str(_world_light_cache.get("mode",""))=="prt" && _world_light_dirty
   mut bool planar_updated=false
   if (wants_clip || _world_reflection_tree!=0) && source_model.len==18 {
      _probe_eye_inverse[17]=0.0
      _=mat.mat4_inverse_into(source_model,_probe_eye_inverse)
      if float(_probe_eye_inverse.get(17,0.0))!=0.0 {
         def eye=mat.mat4_mul_vec4(_probe_eye_inverse,[eye_x,eye_y,eye_z,1.0])
         if wants_clip && world_light.scroll(_world_light_cache,float(eye[0]),float(eye[1]),float(eye[2])) {
            _world_light_dirty=true
         }
         if _world_reflection_tree { planar_updated=_refresh_planar(eye) }
      }
   }
   ;; Quantize the blue-noise transition to one screen-pixel bucket, even
   ;; when the octree budget itself stays constant. A scroll within the
   ;; same projected footprint must still rebuild the material atlas.
   def int probe_pixels=clamp(pixels,128,320)
   def bool wants_probe_bake=wants_clip && (_world_light_dirty || probe_pixels!=_last_probe_pixels)
   if budget==_last_cache_budget && depth==_last_cache_depth && !wants_prt && !wants_probe_bake { return planar_updated }
   ;; PRT changes only the environment vector. Probe scrolls update entering
   ;; SH coefficients, with resident overlapping cells reused.
   mut ptr new_world=0
   def ptr previous_world=_dense_atlas
   def ptr previous_ctx=_gpu_cache_ctx
   if (wants_probe_bake || wants_prt) && _world_light_cache.get("data",0) {
      new_world=world_light.bake(_world_light_cache,pixels,_world_sun)
      if new_world {
         if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
            print("[studio] world rebake",_world_light_cache.get("mode",""),
               "sun",_world_sun,"atlas_hash",_world_atlas_fingerprint(new_world))
         }
         _dense_atlas=new_world
         _gpu_cache_ctx=irradiance_gpu.create(new_world)
      } else { return planar_updated }
   }
   def result=_cached_atlas(_dense_atlas,budget,pixels)
   def ptr next=result.get(0,0)
   if !next {
      if new_world {
         if _gpu_cache_ctx { irradiance_gpu.release(_gpu_cache_ctx) }
         _gpu_cache_ctx=previous_ctx
         _dense_atlas=previous_world
         free(new_world)
      }
      return planar_updated
   }
   def int w=int(load32(next,0)),h=int(load32(next,4))
   if !gfx.texture_update_rgba(atlas_texture,w,h,next+48) {
      free(next)
      if new_world {
         if _gpu_cache_ctx { irradiance_gpu.release(_gpu_cache_ctx) }
         _gpu_cache_ctx=previous_ctx
         _dense_atlas=previous_world
         free(new_world)
      }
      return planar_updated
   }
   if new_world {
      if previous_ctx { irradiance_gpu.release(previous_ctx) }
      if previous_world && previous_world!=atlas && previous_world!=_world_light_raw { free(previous_world) }
   }
   if atlas && atlas!=_dense_atlas { free(atlas) }
   atlas=next
   _last_cache_budget=budget _last_cache_depth=depth
   _last_cache_nodes=int(result.get(1,0))
   _cache_gpu_active=bool(result.get(2,false))
   _world_light_dirty=false
   if wants_clip { _last_probe_pixels=probe_pixels }
   if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
      print("[studio] irradiance screen refresh",pixels,"budget",budget,
         "nodes",_last_cache_nodes,"depth",depth,"gpu",_cache_gpu_active)
      if wants_clip { print("[studio] world clipmap",world_light.stats(_world_light_cache),"compact_hash",_world_atlas_fingerprint(atlas)) }
   }
   true
}

fn _upload_atlas(ptr image) int {
   if !image { return -1 }
   def int w=load32(image,0)
   def int h=load32(image,4)
   if w<=0 || w>512 || h<=0 || h>512 { return -1 }
   gfx.texture_create_rgba(w,h,ptr_add(image,48))
}

fn _world_atlas_fingerprint(ptr image) int {
   "Trace-only hash of actual per-texel RGBA, to distinguish a changed SH
   sky bake from PBR presentation differences caused by unrelated effects."
   if !image { return 0 }
   def int w=int(load32(image,0)),h=int(load32(image,4))
   if w<=0 || h<=0 || w*h>262144 { return 0 }
   mut int hash=2166136261
   for i in range(w*h) {
      hash=((hash^int(load32(image+48,4*i)))*16777619)&0xffffffff
   }
   hash
}

fn _reflection_atlas(ptr image) list {
   if !image { return [-1,false,false] }
   if compute_reflections {
      def int w=load32(image,0), h=load32(image,4)
      def ptr tiles=vk_renderer.bake_reflection_atlas(image+48,w,h,load32(image,8),load32(image,12))
      if tiles {
         def texture=gfx.texture_create_rgba(w*3,h*3,tiles,37,0)
         free(tiles)
         if texture>=0 { return [texture,true,false] }
      }
   }
   def packed=voxel_rays.pack_atlas(image)
   if packed {
      def texture=gfx.texture_create_rgba(load32(packed,0),load32(packed,4),packed+48,37,0)
      free(packed)
      if texture>=0 { return [texture,false,true] }
   }
   [_upload_atlas(image),false,false]
}

fn invalidate_irradiance() {
   if mode==1 {
      release()
      status="Geometry changed. Rebuild distance geometry from the saved mesh."
      changed=true
   } elif mode==6 && (impostor.ready() || impostor.busy()) {
      impostor.release()
      status="Geometry changed. Rebuild the impostor from the saved mesh."
      changed=true
   }
   if atlas_texture<0 { return }
   _release_atlas()
   if mode==5 { status="Bake lighting again after editing the mesh." changed=true }
}

fn release() {
   impostor.release()
   _release_atlas()
   if _detail_box { free(_detail_box) _detail_box=0 }
   _detail_bounds=[]
   if is_dict(cells) { _ = gfx.mesh_destroy(cells) }
   if is_dict(horizon) { _ = gfx.mesh_destroy(horizon) }
   _last_detail=0
   _auto_billboard_active=false
   cells=0 horizon=0 pending=false changed=false mode=0 status="" baked_light=false
}

fn _upload(ptr tree,bool unlit=false) any {
   if !tree { return 0 }
   def count=3*tri.face_count(tree)
   def raw=malloc(64*count)
   if !raw { tri.destroy(tree) return 0 }
   memset(raw,0,64*count)
   mut i=0
   while i<count {
      def t=tri.face(tree,int(i/3))
      def v=t+3*(i%3)
      def p=raw+i*64
      store32(p,int(tri.read_f(tree,t+12))|0xff000000,20)
      mut a=0
      while a<3 {
         store32_f32(p,tri.read_f(tree,v+a),a*4)
         store32_f32(p,tri.read_f(tree,t+9+a),24+a*4)
         a+=1
      }
      i+=1
   }
   tri.destroy(tree)
   def mesh=gfx.mesh_create_static(raw,count,false,{"vc_mode":1,"unlit":unlit})
   if !is_dict(mesh) { free(raw) return 0 }
   mesh
}

fn _preview_size_ok(dict scene) bool {
   ;; Estimate the authored triangle count before packing geometry on the
   ;; UI thread. Large scenes can still use the authored draw path.
   def gltf=scene.get("gltf_data",{}).get("gltf",{})
   def meshes=gltf.get("meshes",[])
   def accessors=gltf.get("accessors",[])
   mut int faces=0
   for node in gltf.get("nodes",[]) {
      def int mesh=int(node.get("mesh",-1))
      if mesh<0 || mesh>=meshes.len { continue }
      for primitive in meshes[mesh].get("primitives",[]) {
         def int mode=int(primitive.get("mode",4))
         if mode<4 || mode>6 { continue }
         def int index=int(primitive.get("indices",primitive.get("attributes",{}).get("POSITION",-1)))
         if index<0 || index>=accessors.len { continue }
         def int count=int(accessors[index].get("count",0))
         faces+=mode==4 ? count/3 : max(0,count-2)
         if faces>100000 { return false }
      }
   }
   true
}

fn apply(any scene) {
   changed=false
   if !pending {
      if (mode==6 || mode==1) && impostor.busy() {
         changed=!impostor.advance()
         if !changed {
            status=impostor.ready() ? (mode==1 ? "Automatic geometry: authored, voxels, horizon, billboard" : to_str(impostor_bake.view_count)+" views ready") : "Could not finish the impostor bake."
         }
      }
      return
   }
   def selected=mode
   def bool bake_profile=profile.env_truthy_cached("NY_UI_BAKE_PROFILE")
   mut int bake_tick=bake_profile ? ticks() : 0
   release()
   if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] geometry apply",selected,"world mode",_current_world_mode()) }
   if !is_dict(scene) || !scene.contains("gltf_data") { status="Load a glTF model first." return }
   if selected>=5 {
      if !gfx.vk_available() { status="This geometry mode requires Vulkan." return }
      if selected==5 && (reflections || _current_world_mode()=="planar" || _current_world_mode()=="specular") {
         ;; A rejected or unavailable alternate capture still leaves an
         ;; actual screen-space reflection path, even outside Studio mode.
         _=lighting.set_reflections(true)
      }
      def asset=scene.get("gltf_data",{}).get("gltf",{})
      if selected==6 && (asset.get("animations",[]).len>0 || asset.get("skins",[]).len>0) {
         status="This geometry mode requires a static asset."
         return
      }
   }
   ;; An imported lightmap needs no BVH, voxelization or transport bake.
   ;; Reject malformed explicit metadata; only assets without it use the
   ;; legacy projected lightmap representation.
   if selected==5 && _current_world_mode()=="lightmap" {
      def imported=authored_lightmap.load(scene.get("gltf_data",{}))
      if imported.get("present",false) {
         def str error=to_str(imported.get("error",""))
         if error!="" {
            status=error
            if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] world lightmap error",error) }
            return
         }
         def int w=int(imported.get("width",0)),h=int(imported.get("height",0))
         atlas_texture=gfx.texture_create_rgba(w,h,imported.get("pixels",0),int(imported.get("format",37)),1,33071,33071)
         if atlas_texture<0 { status="Could not upload the authored UV2 lightmap." return }
         mode=selected
         _authored_lightmap_stats={"mode":"lightmap","authored_uv2":true,"width":w,"height":h,
            "primitive_count":int(imported.get("primitive_count",0))}
         status="Authored UV2 lightmap ("+to_str(w)+" × "+to_str(h)+")"
         if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] world lightmap import",_authored_lightmap_stats) }
         return
      }
   }
   if selected>=4 && selected!=5 && !_preview_size_ok(scene) {
      status="This bake supports assets up to 100,000 triangles."
      return
   }
   mut ptr source=0
   if selected==5 {
      def classes=world_scene.classify(scene)
      def selected_parts=world_scene.select(scene,classes)
      if selected_parts.contains("error") {
         status=to_str(selected_parts.get("error"))+" Using screen-space reflections."
         if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") { print("[studio] world subset rejected",status) }
         return
      }
      def list parts=selected_parts.get("parts",[])
      if parts.len==0 { status="No eligible opaque static geometry. Using screen-space reflections." return }
      if bake_profile { print("[bake:phase] classify-select",float(ticks()-bake_tick)/1e6) bake_tick=ticks() }
      source=collider.from_parts(parts,64,false,false,true)
      if bake_profile { print("[bake:phase] collider",float(ticks()-bake_tick)/1e6) bake_tick=ticks() }
      if source {
         _scene_classes=classes
         _scene_signature=selected_parts.get("signature",[])
         _scene_geometry_revision=int(scene.get("geometry_revision",0))
         _scene_material_revision=int(scene.get("material_tweak_revision",0))
         _mixed_world=bool(selected_parts.get("mixed",false))
         if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
            print("[studio] world selected subset","scene",selected_parts.get("scene_index",-1),
               "active",selected_parts.get("active_triangles",0),"baked",tri.face_count(source),
               "posed",selected_parts.get("dynamic_triangles",0),"materials",selected_parts.get("material_triangles",0),
               "hidden",selected_parts.get("hidden_triangles",0),"unmatched",selected_parts.get("unmatched_triangles",0),
               "out_of_scene",selected_parts.get("outside_triangles",0),
               "mixed",_mixed_world,"live_parts",selected_parts.get("live",false))
         }
      }
   } else { source=preview.authored(scene) }
   if !source { status="No triangles found." return }
   if selected==6 {
      mode=selected
      changed=impostor.start(source)
      status=changed ? "Baking directional views…" : "Could not start the impostor bake."
      return
   }
   def int bake_res=selected>=4 ? min(64,resolution) : resolution
   def grid=volume.bake(source,bake_res)
   if bake_profile { print("[bake:phase] voxels",float(ticks()-bake_tick)/1e6) bake_tick=ticks() }
   if !grid { tri.destroy(source) status="Cannot fit the surface. Reduce the resolution." return }
   if selected==5 {
      ;; Keep the authored light transport alive for dynamic screen-size
      ;; rebudgeting. The octree metrics, quotas and topology are GPU-built
      ;; with three dispatched compute passes (CPU fallback only on failure).
      def dense=volume.irradiance_atlas(grid,light_bounces)
      if bake_profile { print("[bake:phase] irradiance",float(ticks()-bake_tick)/1e6) bake_tick=ticks() }
      mut ptr source_atlas=dense
      def str selected_world=_current_world_mode()
      def bool custom_reflection=selected_world=="planar" || selected_world=="specular"
      if dense && selected_world!="off" && !custom_reflection {
         def world_cache=world_light.create(dense,source,selected_world)
         if is_dict(world_cache) && world_cache.get("data",0) {
            def projected=ui_window.get_framebuffer_size(gfx.get_active_window())
            def int projected_h=is_list(projected) ? int(projected.get(1,720)) : 720
            def int world_pixels=irradiance_cache.projected_pixels(scene,projected_h)
            def world_atlas=world_light.bake(world_cache,world_pixels,_world_sun)
            if world_atlas {
               if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
                  print("[studio] world bake",selected_world,"sun",_world_sun,
                     "atlas_hash",_world_atlas_fingerprint(world_atlas))
               }
               _world_light_raw=dense
               _world_light_cache=world_cache
               _last_probe_pixels=clamp(world_pixels,128,320)
               source_atlas=world_atlas
            } else { world_light.release(world_cache) }
         }
      }
      _dense_atlas=source_atlas
      atlas=source_atlas
      mut int cache_nodes=0
      if source_atlas {
         def viewport=ui_window.get_framebuffer_size(gfx.get_active_window())
         def int screen_h=is_list(viewport) ? int(viewport.get(1,720)) : 720
         def int footprint=irradiance_cache.projected_pixels(scene,screen_h)
         def int budget=irradiance_cache.budget_for_pixels(footprint)
         if bake_profile { print("[bake:phase] world-cache",float(ticks()-bake_tick)/1e6) bake_tick=ticks() }
         _gpu_cache_ctx=irradiance_gpu.create(source_atlas)
         if bake_profile { print("[bake:phase] gpu-context",float(ticks()-bake_tick)/1e6) bake_tick=ticks() }
         def compressed=_cached_atlas(source_atlas,budget,footprint)
         def ptr compact=compressed.get(0,0)
         if compact {
            atlas=compact
            cache_nodes=int(compressed.get(1,0))
            _last_cache_budget=budget
            _last_cache_depth=irradiance_cache.lod_depth(int(load32(source_atlas,8)),footprint)
            _last_cache_nodes=cache_nodes
            _cache_gpu_active=bool(compressed.get(2,false))
         }
      }
      if bake_profile { print("[bake:phase] reconstruct",float(ticks()-bake_tick)/1e6) bake_tick=ticks() }
      atlas_texture=_upload_atlas(atlas)
      if bake_profile { print("[bake:phase] atlas-upload",float(ticks()-bake_tick)/1e6) bake_tick=ticks() }
      mut bool compute_baked=false
      mut bool packed_reflection=false
      if custom_reflection && atlas_texture>=0 {
         def radiance=volume.irradiance_atlas(grid,light_bounces,false)
         if selected_world=="specular" {
            if radiance { _=_upload_world_reflection(world_reflection.specular(radiance,source)) free(radiance) }
         } elif radiance {
            def plane=world_reflection.plane(scene.get("gltf_data",{}).get("gltf",{}),source)
            if plane.len>0 {
               _planar_axis=int(plane.get("axis",1))
               _planar_coordinate=float(plane.get("coordinate",0.0))
               _world_reflection_raw=radiance
               _world_reflection_tree=source
               ;; Capture the actual live eye on the first update, before
               ;; drawing. No invented camera is baked into the plane image.
            } else { free(radiance) }
         }
      } elif reflections && atlas_texture>=0 {
         def radiance=volume.irradiance_atlas(grid,light_bounces,false)
         def result=_reflection_atlas(radiance)
         reflection_texture=int(result[0])
         compute_baked=bool(result[1])
         packed_reflection=bool(result[2])
         if radiance { free(radiance) }
         if reflection_texture>=0 { _=lighting.set_reflections(true) }
      }
      if source!=_world_reflection_tree { tri.destroy(source) }
      volume.release(grid)
      if atlas_texture<0 { status="Could not upload the light bake." return }
      mode=selected
      status=to_str(light_bounces)+" diffuse bounces on authored materials"+
      (cache_nodes>0 ? " ("+to_str(cache_nodes)+" hierarchical irradiance nodes)" : "")
      if custom_reflection {
         status+=selected_world=="planar" && _world_reflection_tree ? " with planar mirror capture" :
         reflection_texture>=0 ? " with captured specular probes" : " (reflection capture unavailable)"
      } elif reflections {
         if reflection_texture<0 { status="Voxel reflections unavailable. Using screen-space reflections." }
         else { status+=compute_baked ? " with Vulkan compute reflections" : packed_reflection ? " with palette-hierarchical voxel reflections" : " with voxel reflections" }
      }
      if _mixed_world {
         status+="; posed/optical surfaces use raster + screen-space reflections"
      }
      if profile.env_truthy_cached("NY_UI_STUDIO_TRACE") {
         print("[studio] voxel light",atlas_texture,"reflection",reflection_texture,
            "resolution",bake_res,"irradiance_octree_nodes",cache_nodes,
            "irradiance_gpu",_cache_gpu_active,"world_fallback",selected_world,
            "world_cache",world_light.stats(_world_light_cache))
      }
      return
   }
   def root=tri.BVH_ROOT
   _detail_bounds=[[tri.read_f(source,root),tri.read_f(source,root+1),tri.read_f(source,root+2)],
      [tri.read_f(source,root+3),tri.read_f(source,root+4),tri.read_f(source,root+5)]]
   ;; Automatic LOD keeps its existing near/voxel/horizon choices while the
   ;; bounded static directional atlas bakes incrementally on later updates.
   def bool auto_billboard=selected==1 && gfx.vk_available() &&
   int(scene.get("anim_count",0))==0 && int(scene.get("skin_count",0))==0 &&
   int(scene.get("morph_target_count",0))==0 && tri.face_count(source)<=100000
   if auto_billboard { changed=impostor.start(source) }
   else { tri.destroy(source) }
   _detail_box=malloc(48)
   if !_detail_box { volume.release(grid) release() status="Cannot allocate distance bounds." return }
   if selected==4 {
      cells=_upload(volume.radiance_surface(grid,light_bounces),true)
      baked_light=is_dict(cells)
   } else {
      cells=_upload(volume.surface(grid,false))
      ;; Use the same authored colors in both distance tiers.
      if is_dict(cells) { horizon=_upload(volume.surface(grid,true)) }
   }
   volume.release(grid)
   if !is_dict(cells) || (selected!=4 && !is_dict(horizon)) {
      release() status="Choose a lower resolution and try again." return
   }
   mode=selected
   if selected==4 { status=to_str(light_bounces)+" diffuse bounces at "+to_str(bake_res)+" cells" }
   else { status=to_str(int(cells.get("count")/3))+" voxel triangles    "+to_str(int(horizon.get("count")/3))+" horizon triangles" }
}

fn select_mesh(list source_to_world,f64 x,f64 y,f64 z) any {
   if !has_surfaces() { return 0 }
   if mode==6 { return impostor.select(source_to_world,x,y,z,impostor_distance) }
   if mode==2 || mode==4 { return cells }
   if mode==3 { return horizon }
   ;; Measure distance to the transformed surface bounds. Fit, rotations
   ;; and nonuniform editor scale must match the draw and shadow passes.
   if !geo.world_box(_detail_bounds,source_to_world,_detail_box) { return 0 }
   def ex=max(0.0,abs(x-tri.read_f(_detail_box,0))-tri.read_f(_detail_box,3))
   def ey=max(0.0,abs(y-tri.read_f(_detail_box,1))-tri.read_f(_detail_box,4))
   def ez=max(0.0,abs(z-tri.read_f(_detail_box,2))-tri.read_f(_detail_box,5))
   def d=sqrt(ex*ex+ey*ey+ez*ez)
   def level=geo.tier(d,0.0,_last_detail>=geo.Voxel ? far*0.94 : far,_last_detail==geo.Proxy ? very_far*0.94 : very_far)
   _last_detail=level
   if level!=geo.Proxy { _auto_billboard_active=false }
   if level==geo.Voxel { return cells }
   if level==geo.Proxy {
      ;; A separate world threshold preserves a real merged horizon tier;
      ;; the existing object-radius cutoff also guards large assets.
      if impostor.ready() && d>=very_far*(_auto_billboard_active ? 1.8 : 2.0) {
         def billboard=impostor.select(source_to_world,x,y,z,impostor_distance)
         if is_dict(billboard) { _auto_billboard_active=true return billboard }
      }
      _auto_billboard_active=false
      return horizon
   }
   0
}

fn panel() {
   if !gui.collapsing_header("distance_tools","Distance geometry",false) { return }
   gui.text_colored("Uses the authored pose and base colors.","text_dim")
   def next=gui.combo_box("distance_mode","Geometry",choices,mode,0.0,7)
   if next!=mode { request(next) }
   if mode==1 {
      def a=gui.drag_float("distance_far","Voxel distance",far,0.25,1.0,very_far-1.0,2)
      def b=gui.drag_float("distance_horizon","Horizon distance",very_far,1.0,a+1.0,5000.0,2)
      if a!=far || b!=very_far { far=a very_far=b changed=true }
   }
   if mode==6 || mode==1 {
      impostor_distance=gui.drag_float("impostor_distance","Switch distance (object radii)",impostor_distance,0.1,2.0,64.0,1)
   } elif mode>=4 {
      light_bounces=gui.slider_int("distance_bounces","Diffuse bounces",light_bounces,0,4)
      gui.text_colored("Static diffuse lighting preview. Rebuild to apply bake settings.","text_dim")
   }
   if mode==5 {
      def requested=gui.checkbox("distance_reflections","Voxel ray reflections",reflections)
      if requested!=reflections {
         reflections=requested
         changed=true
         if reflections && reflection_texture<0 { pending=true }
         elif reflections { _=lighting.set_reflections(true) }
      }
      _=gui.tooltip("Trace reflected rays through the static light bake. Misses use screen-space reflections and the environment.")
      if reflections {
         def compute=gui.checkbox("distance_compute_reflections","Vulkan compute cache",compute_reflections)
         if compute!=compute_reflections { compute_reflections=compute pending=true changed=true }
      }
   }
   if mode!=6 { resolution=gui.slider_int("distance_res","Cells along longest axis",min(mode>=4 ? 64 : 96,resolution),8,mode>=4 ? 64 : 96) }
   def action=mode==6 ? "Bake impostor" : (mode>=4 ? "Bake lighting" : "Rebuild surfaces")
   if gui.button("distance_bake",action,156.0*gui.scale()) {
      if !mode { mode=2 }
      pending=true changed=true
   }
   if status.len>0 { gui.text_colored(status,"text_dim") }
}
