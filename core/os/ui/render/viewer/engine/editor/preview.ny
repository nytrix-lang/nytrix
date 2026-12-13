;; UI owns the job lifetime. Geometry is frozen once from authored glTF
;; primitives, independent of temporary GPU handles and physics worlds.
module core.os.ui.render.viewer.engine.editor.preview(request,release,advance,panel,busy,authored)
use core
use core.math (min,max)
use core.math.parse.3d.gltf as gltf
use core.math.physics.bvh as tri
use core.math.physics.collider as collider
use core.os.fs as fs
use core.os.ui.render as gfx
use core.os.ui.render.matrix as mat
use core.os.ui.render.framework.buckets as bucket
use core.os.ui.render.framework.output as output
use core.os.ui.render.viewer.gui as gui

mut ptr job=0
mut ptr tree=0
mut int texture= -1
mut int width=320
mut int height=180
mut int order=0
mut int pass_id=0
mut int samples=2
mut int bounces=1
mut int size_index=1
mut int size=16
mut int resolution=1
mut bool pending=false
mut bool paused=false
mut bool discard=false
mut str status=""
mut str destination="Render"
def list sizes=["8 px","16 px","32 px","64 px"]
def list widths=["160 px","320 px","640 px","1280 px"]
def list edge=[0.46,0.83,0.78,1.0]

fn release() {
   if texture>=0 { _ = gfx.texture_destroy(texture) texture= -1 }
   if job { bucket.release(job) job=0 }
   if tree { tri.destroy(tree) tree=0 }
   pending=false paused=false discard=false status=""
}

fn request() { pending=true }

fn busy() bool { pending || discard || (job && !paused && !bucket.finished(job)) }

fn authored(dict scene) ptr {
   if !scene.contains("physics_source") {
      def group=gltf.gltf_to_mesh_group_indexed(scene.get("gltf_data"),0,0)
      if !is_dict(group) { return 0 }
      scene["physics_source"]=group.get("parts",[])
   }
   mut parts=[]
   for part in scene.get("physics_source",[]) {
      def entry=dict_clone(part)
      entry["node_idx"]=int(part.get("base_color_u32",0xffffff))&0xffffff
      parts=parts.append(entry)
   }
   collider.from_parts(parts,64,false,false)
}

fn _begin(dict scene,list vp,f64 aspect) {
   release()
   if !scene.contains("gltf_data") { status="Load a glTF model first." return }
   tree=authored(scene)
   if !tree { status="No visible triangles to render." return }
   width=160<<resolution
   height=int(max(1.0,min(4096.0,float(width)/max(0.1,aspect)+0.5)))
   size=8<<size_index
   def scale=float(scene.get("fit_scale",1.0))
   def fit=mat.mat4_identity()
   fit[2]=scale fit[7]=scale fit[12]=scale
   fit[14]=float(scene.get("fit_tx",0.0))
   fit[15]=float(scene.get("fit_ty",0.0))
   fit[16]=float(scene.get("fit_tz",0.0))
   def inverse=mat.mat4_inverse(mat.mat4_mul(vp,fit))
   job=bucket.create(tree,inverse,width,height,size,order,samples,pass_id,bounces)
   if !job { release() status="Choose a smaller output." }
}

fn advance(any scene,list vp,f64 aspect) {
   if discard { release() return }
   if pending {
      if !is_dict(scene) { release() return }
      _begin(scene,vp,aspect)
   }
   if !job || paused || bucket.finished(job) { return }
   def start=ticks()
   while bucket.next(job) {
      if ticks()-start>=3000000 { break }
   }
   if texture<0 { texture=gfx.texture_create_rgba(width,height,bucket.pixels(job)) }
   elif !gfx.texture_update_rgba(texture,width,height,bucket.pixels(job)) {
      status="Preview update failed. Export is still available."
   }
   if bucket.finished(job) { tri.destroy(tree) tree=0 }
}

fn _save(bool hdr) {
   def path=destination+(hdr ? ".exr" : ".png")
   if fs.is_file(path) { status="File exists. Choose a new name." return }
   status=output.save(job,path,hdr) ? "Saved "+path : "Choose a writable path."
}

fn _image() {
   if texture<0 { return }
   def w=gui.remaining_w()
   def h=w*float(height)/float(width)
   def rect=gui.image("bucket_image",texture,w,h)
   if bucket.finished(job) { return }
   def id=bucket.tile(job,bucket.completed(job)%bucket.tiles(job))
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
   if !gui.collapsing_header("bucket_tools","Bucket render",true) { return }
   gui.text_colored("CPU preview of authored geometry and base colors.","text_dim")
   if job {
      _image()
      gui.text_colored(bucket.passes[pass_id]+"    "+to_str(bucket.completed(job))+" / "+to_str(bucket.tiles(job)*samples)+" tiles","text_dim")
      if !bucket.finished(job) {
         if gui.button("bucket_pause",paused ? "Resume" : "Pause",92.0) { paused=!paused }
         gui.same_line()
         if gui.button("bucket_cancel","Cancel",86.0) { discard=true }
      } else {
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
      if gui.button("bucket_run","Render view",132.0) { request() }
   }
   if status.len>0 { gui.text_colored(status,"text_dim") }
}
