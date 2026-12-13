;; Explicit opt-in for static assets. Bake once on the update path. Every
;; pass, including depth and shadows, uses the same representation this frame.
module core.os.ui.render.viewer.engine.editor.distance(request,apply,panel,select_mesh,release,changed)
use core
use core.math (sqrt)
use core.math.physics.bvh as tri
use core.os.ui.render.framework.voxels as volume
use core.os.ui.render.framework.geometry as geo
use core.os.ui.render.viewer.engine.editor.preview as preview
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render as gfx

mut any cells=0
mut any horizon=0
mut int mode=0
mut int resolution=32
mut f64 far=24.0
mut f64 very_far=80.0
mut str status=""
mut bool changed=false
mut bool pending=false
def list choices=["Original","Automatic","Voxels","Merged proxy"]

fn request(int kind) {
   if kind<0 || kind>=choices.len { return }
   changed=true
   mode=kind
   pending=mode>0 && !is_dict(cells)
}

fn release() {
   if is_dict(cells) { _ = gfx.mesh_destroy(cells) }
   if is_dict(horizon) { _ = gfx.mesh_destroy(horizon) }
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
   def coarse=volume.bake(source,int(resolution/2))
   tri.destroy(source)
   if !grid { volume.release(coarse) status="Cannot fit the surface. Reduce the resolution." return }
   cells=_upload(volume.surface(grid,false))
   volume.release(grid)
   ;; The second grid spans twice the distance per cell and joins faces.
   if coarse { horizon=_upload(volume.surface(coarse,true)) volume.release(coarse) }
   if !is_dict(cells) || !is_dict(horizon) {
      release() status="Choose a lower resolution and try again." return
   }
   mode=selected
   status=to_str(int(cells.get("count")/3))+" voxel triangles    "+to_str(int(horizon.get("count")/3))+" proxy triangles"
}

fn select_mesh(dict scene,f64 x,f64 y,f64 z) any {
   if !mode || !is_dict(cells) { return 0 }
   if mode==2 { return cells }
   if mode==3 { return horizon }
   def lo=scene.get("fit_world_min",scene.get("min"))
   def hi=scene.get("fit_world_max",scene.get("max"))
   if !is_list(lo) || !is_list(hi) { return 0 }
   def dx=x-(float(lo[0])+float(hi[0]))*0.5-float(scene.get("edit_tx",0.0))
   def dy=y-(float(lo[1])+float(hi[1]))*0.5-float(scene.get("edit_ty",0.0))
   def dz=z-(float(lo[2])+float(hi[2]))*0.5-float(scene.get("edit_tz",0.0))
   def level=geo.tier(sqrt(dx*dx+dy*dy+dz*dz),0.0,far,very_far)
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
      def b=gui.drag_float("distance_horizon","Proxy distance",very_far,1.0,a+1.0,5000.0,2)
      if a!=far || b!=very_far { far=a very_far=b changed=true }
   }
   resolution=gui.slider_int("distance_res","Cells along longest axis",resolution,8,96)
   if gui.button("distance_bake","Rebuild surfaces",156.0) {
      if !mode { mode=2 }
      pending=true changed=true
   }
   if status.len>0 { gui.text_colored(status,"text_dim") }
}
