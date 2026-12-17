;; Explicit opt-in for static assets. Bake once on the update path. Every
;; pass, including depth and shadows, uses the same representation this frame.
module core.os.ui.render.viewer.engine.editor.distance(request,apply,panel,select_mesh,release,changed,has_surfaces,bind_irradiance,uses_irradiance,invalidate_irradiance)
use core
use core.common as common
use core.math (sqrt,max,min)
use core.math.physics.bvh as tri
use core.os.ui.render.framework.voxels as volume
use core.os.ui.render.framework.geometry as geo
use core.os.ui.render.viewer.engine.editor.preview as preview
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render as gfx
use core.os.ui.render.lighting as lighting
use core.os.ui.render.matrix as mat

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
mut bool reflections=common.env_truthy("NY_UI_VOXEL_REFLECTIONS")
mut ptr atlas=0
def list world_to_cell=mat.mat4_identity()
def list no_matrix=[]
mut f64 far=24.0
mut f64 very_far=80.0
mut str status=""
mut bool changed=false
mut bool pending=false
def list choices=["Original","Automatic","Voxels","Merged horizon","Voxel radiance","Baked indirect on materials"]

fn request(int kind) {
   if kind<0 || kind>=choices.len { return }
   changed=true
   _last_detail=0
   mode=kind
   if mode==5 { pending=atlas_texture<0 }
   else { pending=mode>0 && (!is_dict(cells) || baked_light!=(mode==4)) }
}

fn has_surfaces() bool { mode>0 && mode<5 && !pending && is_dict(cells) && (mode==4 ? baked_light : !baked_light && is_dict(horizon)) }

fn uses_irradiance() bool { mode==5 && !pending && atlas_texture>=0 }

fn bind_irradiance(list model,bool allowed) {
   if !uses_irradiance() || !allowed {
      gfx.renderer_set_voxel_irradiance(-1,0,0,no_matrix)
      return
   }
   world_to_cell[17]=0.0
   _=mat.mat4_inverse_into(model,world_to_cell)
   if float(world_to_cell.get(17,0))==0.0 {
      gfx.renderer_set_voxel_irradiance(-1,0,0,no_matrix)
      return
   }
   def f64 scale=1.0/load64_f64(atlas,16)
   for j in range(3) {
      for k in range(4) {
         def int i=2+j+4*k
         def f64 offset=k==3 ? load64_f64(atlas,24+j*8) : 0.0
         _=world_to_cell.set(i,(float(world_to_cell.get(i,0))-offset)*scale)
      }
   }
   gfx.renderer_set_voxel_irradiance(atlas_texture,load32(atlas,8),load32(atlas,12),world_to_cell,
      reflections ? reflection_texture : -1)
}

fn _release_atlas() {
   if atlas_texture>=0 {
      gfx.renderer_set_voxel_irradiance(-1,0,0,no_matrix)
      _=gfx.texture_destroy(atlas_texture)
      atlas_texture=-1
   }
   if reflection_texture>=0 { _=gfx.texture_destroy(reflection_texture) reflection_texture=-1 }
   if atlas { free(atlas) atlas=0 }
}

fn _upload_atlas(ptr image) int {
   if !image { return -1 }
   def int w=load32(image,0)
   def int h=load32(image,4)
   if w<=0 || w>512 || h<=0 || h>512 { return -1 }
   gfx.texture_create_rgba(w,h,ptr_add(image,48))
}

fn invalidate_irradiance() {
   if atlas_texture<0 { return }
   _release_atlas()
   if mode==5 { status="Bake lighting again after editing the mesh." changed=true }
}

fn release() {
   _release_atlas()
   if _detail_box { free(_detail_box) _detail_box=0 }
   _detail_bounds=[]
   if is_dict(cells) { _ = gfx.mesh_destroy(cells) }
   if is_dict(horizon) { _ = gfx.mesh_destroy(horizon) }
   _last_detail=0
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
   if !pending { return }
   def selected=mode
   release()
   if !is_dict(scene) || !scene.contains("gltf_data") { status="Load a glTF model first." return }
   if selected==5 {
      if !gfx.vk_available() { status="Baked indirect lighting requires Vulkan." return }
      def asset=scene.get("gltf_data",{}).get("gltf",{})
      if asset.get("animations",[]).len>0 || asset.get("skins",[]).len>0 {
         status="Baked indirect lighting requires a static asset."
         return
      }
   }
   if selected>=4 && !_preview_size_ok(scene) {
      status="Voxel radiance preview supports assets up to 100,000 triangles."
      return
   }
   def source=preview.authored(scene)
   if !source { status="No triangles found." return }
   def int bake_res=selected>=4 ? min(64,resolution) : resolution
   def grid=volume.bake(source,bake_res)
   if !grid { tri.destroy(source) status="Cannot fit the surface. Reduce the resolution." return }
   if selected==5 {
      tri.destroy(source)
      atlas=volume.irradiance_atlas(grid,light_bounces)
      atlas_texture=_upload_atlas(atlas)
      if reflections && atlas_texture>=0 {
         def radiance=volume.irradiance_atlas(grid,light_bounces,false)
         reflection_texture=_upload_atlas(radiance)
         if radiance { free(radiance) }
         if reflection_texture>=0 { _=lighting.set_reflections(true) }
      }
      volume.release(grid)
      if atlas_texture<0 { status="Could not upload the light bake." return }
      mode=selected
      status=to_str(light_bounces)+" diffuse bounces on authored materials"
      if reflections && reflection_texture<0 { status="Voxel reflections unavailable. Using screen-space reflections." }
      return
   }
   def root=tri.BVH_ROOT
   _detail_bounds=[[tri.read_f(source,root),tri.read_f(source,root+1),tri.read_f(source,root+2)],
      [tri.read_f(source,root+3),tri.read_f(source,root+4),tri.read_f(source,root+5)]]
   tri.destroy(source)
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
   if level==geo.Voxel { return cells }
   level==geo.Proxy ? horizon : 0
}

fn panel() {
   if !gui.collapsing_header("distance_tools","Distance geometry",false) { return }
   gui.text_colored("Uses the authored pose and base colors.","text_dim")
   def next=gui.combo_box("distance_mode","Geometry",choices,mode,0.0,6)
   if next!=mode { request(next) }
   if mode==1 {
      def a=gui.drag_float("distance_far","Voxel distance",far,0.25,1.0,very_far-1.0,2)
      def b=gui.drag_float("distance_horizon","Horizon distance",very_far,1.0,a+1.0,5000.0,2)
      if a!=far || b!=very_far { far=a very_far=b changed=true }
   }
   if mode>=4 {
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
   }
   resolution=gui.slider_int("distance_res","Cells along longest axis",min(mode>=4 ? 64 : 96,resolution),8,mode>=4 ? 64 : 96)
   if gui.button("distance_bake",mode>=4 ? "Bake lighting" : "Rebuild surfaces",156.0*gui.scale()) {
      if !mode { mode=2 }
      pending=true changed=true
   }
   if status.len>0 { gui.text_colored(status,"text_dim") }
}
