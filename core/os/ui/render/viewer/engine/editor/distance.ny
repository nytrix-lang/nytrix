;; Explicit opt-in for static assets. Bake once on the update path. Every
;; pass, including depth and shadows, uses the same representation this frame.
module core.os.ui.render.viewer.engine.editor.distance(request,apply,panel,select_mesh,release,changed,has_surfaces)
use core
use core.math (sqrt,max)
use core.math.physics.bvh as tri
use core.os.ui.render.framework.voxels as volume
use core.os.ui.render.framework.geometry as geo
use core.os.ui.render.viewer.engine.editor.preview as preview
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render as gfx

mut list _detail_bounds=[]
mut ptr _detail_box=0
mut any cells=0
mut any horizon=0
mut int mode=0
mut int _last_detail=0
mut int resolution=32
mut f64 far=24.0
mut f64 very_far=80.0
mut str status=""
mut bool changed=false
mut bool pending=false
def list choices=["Original","Automatic","Voxels","Merged horizon"]

fn request(int kind) {
   if kind<0 || kind>=choices.len { return }
   changed=true
   _last_detail=0
   mode=kind
   pending=mode>0 && !is_dict(cells)
}

fn has_surfaces() bool { mode>0 && is_dict(cells) && is_dict(horizon) }

fn release() {
   if _detail_box { free(_detail_box) _detail_box=0 }
   _detail_bounds=[]
   if is_dict(cells) { _ = gfx.mesh_destroy(cells) }
   if is_dict(horizon) { _ = gfx.mesh_destroy(horizon) }
   _last_detail=0
   cells=0 horizon=0 pending=false changed=false mode=0 status=""
}

fn _upload(ptr tree) any {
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
   def mesh=gfx.mesh_create_static(raw,count,false,{"vc_mode":true})
   if !is_dict(mesh) { free(raw) return 0 }
   mesh
}

fn apply(any scene) {
   changed=false
   if !pending { return }
   def selected=mode
   release()
   if !is_dict(scene) || !scene.contains("gltf_data") { status="Load a glTF model first." return }
   def source=preview.authored(scene)
   if !source { status="No triangles found." return }
   def grid=volume.bake(source,resolution)
   if !grid { tri.destroy(source) status="Cannot fit the surface. Reduce the resolution." return }
   def root=tri.BVH_ROOT
   _detail_bounds=[[tri.read_f(source,root),tri.read_f(source,root+1),tri.read_f(source,root+2)],
      [tri.read_f(source,root+3),tri.read_f(source,root+4),tri.read_f(source,root+5)]]
   tri.destroy(source)
   _detail_box=malloc(48)
   if !_detail_box { volume.release(grid) release() status="Cannot allocate distance bounds." return }
   cells=_upload(volume.surface(grid,false))
   ;; Identical cells in both tiers preserve silhouettes, colors and depth.
   if is_dict(cells) { horizon=_upload(volume.surface(grid,true)) }
   volume.release(grid)
   if !is_dict(cells) || !is_dict(horizon) {
      release() status="Choose a lower resolution and try again." return
   }
   mode=selected
   status=to_str(int(cells.get("count")/3))+" voxel triangles    "+to_str(int(horizon.get("count")/3))+" horizon triangles"
}

fn select_mesh(list source_to_world,f64 x,f64 y,f64 z) any {
   if !has_surfaces() { return 0 }
   if mode==2 { return cells }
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
   def next=gui.combo_box("distance_mode","Geometry",choices,mode,0.0,4)
   if next!=mode { request(next) }
   if mode==1 {
      def a=gui.drag_float("distance_far","Voxel distance",far,0.25,1.0,very_far-1.0,2)
      def b=gui.drag_float("distance_horizon","Horizon distance",very_far,1.0,a+1.0,5000.0,2)
      if a!=far || b!=very_far { far=a very_far=b changed=true }
   }
   resolution=gui.slider_int("distance_res","Cells along longest axis",resolution,8,96)
   if gui.button("distance_bake","Rebuild surfaces",156.0*gui.scale()) {
      if !mode { mode=2 }
      pending=true changed=true
   }
   if status.len>0 { gui.text_colored(status,"text_dim") }
}
