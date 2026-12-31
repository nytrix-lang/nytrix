;; Actual row cache and texture lifecycle on the native renderer.
;; Run with an isolated XDG_CACHE_HOME and TMPDIR; headless Vulkan supports
;; NY_UI_BACKEND=none NY_UI_HEADLESS=1 NY_UI_HEADLESS_GUI=1
;; NY_UI_OFFSCREEN_CAPTURE=1 NYTRIX_VK_ALLOW_HEADLESS=1.
use core
use core.os (ticks,msleep,file_write,file_read,file_remove,env)
use core.os.fs as fs
use core.os.sys as sys
use core.os.subprocess (run_capture)
use core.str as str
use core.math.parse.img.png as png
use core.math.parse.img.ops as img
use core.os.render as gfx
use core.os.render.viewer.apps.files.ops as ops
use core.os.render.viewer.apps.files.ops.staging as stage
use core.os.render.viewer.apps.files.preview.cache as disk
use core.os.render.viewer.apps.files.preview.thumbnail as thumb
use core.os.render.viewer.apps.files.preview.thumbnails as rows

fn write_png(str file,int w,int h,list color) {
   def encoded=png.encode(img.create(w,h,color))
   assert(is_str(encoded) && is_ok(file_write(file,encoded)),"actual PNG source")
}

fn settle(dict s,str file) dict {
   def deadline=ticks()+20000000000
   while ticks()<deadline {
      _=rows.sprite(s,file)
      rows.prepare(s)
      def entry=s.get("entries").get(file,{})
      if entry.len>0 && !entry.get("stale",false) && s.get("file")=="" { return entry }
      msleep(2)
   }
   panic("row thumbnail timeout "+file)
}

fn positive(dict s,str file,int w,int h,bool shared) dict {
   def entry=settle(s,file)
   def sprite=rows.sprite(s,file)
   assert(is_dict(sprite) && sprite.get("thumbnail") && sprite.get("desktop"),"actual row sprite "+file)
   assert(int(sprite.get("width"))==w && int(sprite.get("height"))==h,"aspect-preserving row dimensions")
   assert(entry.get("shared")==shared,"expected shared thumbnail route "+file)
   assert(int(sprite.get("tex"))>0 && gfx.texture_size(int(sprite.get("tex")))==[w,h],"live GPU texture")
   assert(s.get("decoder").get("cache",[]).len==0 && s.get("decoder").get("result",{}).len==0,
      "row worker retains neither source bytes nor full-size result")
   sprite
}

fn capture(int tex) ptr {
   assert(gfx.begin_frame_clear(gfx.BLACK),"begin thumbnail draw")
   gfx.set_ortho_2d(0.0,128.0,128.0,0.0)
   assert(gfx.draw_rect_tex(0.0,0.0,128.0,128.0,tex,1.0,1.0,1.0,1.0),"draw actual row texture")
   gfx.request_frame_capture()
   assert(gfx.end_frame(),"submit thumbnail draw")
   def fb=gfx.read_framebuffer()
   assert(is_dict(fb) && int(fb.get("width"))==128 && int(fb.get("height"))==128,"GPU framebuffer")
   def ptr p=gfx._snapshot_data_ptr(fb.get("data",0))
   assert(p,"framebuffer pixels")
   p
}

fn pixel(int tex,int x,int y) int {
   def ptr p=capture(tex)
   defer { free(p) }
   load32(p,(y*128+x)*4)&0xffffff
}

fn colored_pixels(int tex) int {
   def ptr p=capture(tex)
   defer { free(p) }
   mut int count=0
   for i in range(128*128) {
      if (load32(p,i*4)&0xffffff)!=0 { count+=1 }
   }
   count
}

fn exercise(str root,str cache) {
   def picture=root+"/source.PNG"
   def vector=root+"/vector.svg"
   def model=root+"/triangle.obj"
   write_png(picture,320,160,[200,30,70,255])
   assert(is_ok(file_write(vector,"<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"200\" height=\"100\" viewBox=\"0 0 200 100\"><rect width=\"200\" height=\"100\" fill=\"#0ab42d\"/></svg>")),"actual SVG source")
   assert(is_ok(file_write(model,"v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n")),"actual model source")
   ;; Seed an external thumbnail with intentionally different pixels. The
   ;; first real row must consume it through thumbnail_only, not full decode.
   def fd=__open_raw(picture,stage.read_flags(),0)
   assert(fd>=0,"source descriptor")
   thumb.publish(cache,fd,disk.source_info(fd),{"kind":"Image","image":img.create(128,64,[20,90,210,255])},0)
   sys.sys_close_quiet(fd)
   def s=rows.create(cache)
   defer { rows.close(s) }
   assert(s.get("decoder").get("thumbnail_only"),"row-specific decoder")
   assert(rows.eligible(picture) && rows.eligible(vector) && rows.eligible(model) && !rows.eligible(root+"/notes.txt"),"eligible formats")
   assert(rows.raster({"kind":"Image","image":{"width":128,"height":64,"channels":4,"data":"short"}}).len==0,"reject truncated RGBA")
   assert(rows.raster({"kind":"Image","image":img.create(20,10,[1,2,3,255])}).get("width")==20,"never upscale a small source")
   assert(rows.sprite(s,picture)==-1 && rows.sprite(s,vector)==-1 && s.get("next")==picture,"single pending visible candidate")
   rows.prepare(s,false)
   assert(s.get("next")=="" && s.get("file")=="" && !s.get("decoder").get("thread",0),"hidden cache does not launch")
   def p=positive(s,picture,96,48,true)
   assert(pixel(int(p.get("tex")),64,64)==0xd25a14,"external PNG reaches GPU unchanged")
   def v=positive(s,vector,96,48,false)
   assert(pixel(int(v.get("tex")),64,64)==0x2db40a,"SVG reaches GPU with authored color")
   def m=positive(s,model,96,96,false)
   def model_color=pixel(int(m.get("tex")),64,64)
   assert(model_color!=0,"model rendered visible pixels")
   assert(rows.sprite(s,picture).get("tex")==p.get("tex"),"stable row sprite reused")
   ;; Cold rows can subsequently consume both newly published image/model
   ;; PNGs. Their old texture IDs are not retained after close.
   def warm=rows.create(cache)
   defer { rows.close(warm) }
   def warm_v=positive(warm,vector,96,48,true)
   def warm_m=positive(warm,model,96,96,true)
   def warm_svg_color=pixel(int(warm_v.get("tex")),64,64)
   def warm_model_color=pixel(int(warm_m.get("tex")),64,64)
   ;; A cached model goes through a 128px intermediate image, so edge
   ;; samples may differ slightly from a direct 448 -> 96 reduction.
   assert(warm_svg_color==0x2db40a && warm_model_color!=0,"warm SVG/model textures remain visible")
   rows.close(warm)
   assert(gfx.texture_size(int(warm_v.get("tex")))==[0,0] &&
      gfx.texture_size(int(warm_m.get("tex")))==[0,0],"close releases actual textures")
   ;; Preserve the old mtime seconds (and subsecond value), so the desktop
   ;; cache's weak identity still matches. The known row must bypass it.
   def ref=root+"/time-ref"
   assert(is_ok(file_write(ref,"reference")) && run_capture("touch",["-r",picture,ref],nil,false).get("ok"),"capture source mtime")
   write_png(picture,320,160,[200,30,70,255])
   assert(run_capture("touch",["-r",ref,picture],nil,false).get("ok"),"restore source mtime")
   s.get("entries").get(picture)["check"]=0
   assert(rows.sprite(s,picture)==-1 && gfx.texture_size(int(p.get("tex")))==[96,48],"stale row hidden immediately, texture retained through draw")
   rows.prepare(s)
   assert(gfx.texture_size(int(p.get("tex")))==[0,0],"stale texture freed at prepare boundary")
   def changed=positive(s,picture,96,48,false)
   assert(pixel(int(changed.get("tex")),64,64)==0x461ec8,"refresh decoded source instead of same-mtime external thumbnail")
   def race=root+"/race.png"
   write_png(race,320,160,[200,30,70,255])
   def race_fd=__open_raw(race,stage.read_flags(),0)
   assert(race_fd>=0,"race source descriptor")
   thumb.publish(cache,race_fd,disk.source_info(race_fd),{"kind":"Image","image":img.create(128,64,[20,90,210,255])},0)
   sys.sys_close_quiet(race_fd)
   assert(run_capture("touch",["-r",race,ref],nil,false).get("ok"),"capture race mtime")
   _=rows.sprite(s,race)
   rows.prepare(s)
   assert(s.get("file")==race,"cold row worker started")
   write_png(race,320,160,[200,30,70,255])
   assert(run_capture("touch",["-r",ref,race],nil,false).get("ok"),"change cold source during worker lifetime")
   def raced=positive(s,race,96,48,false)
   assert(pixel(int(raced.get("tex")),64,64)==0x461ec8,"observed mid-job change forces strong cache retry")
   print("ROW-PIXEL-AND-STALE-OK")
   ;; A .gltf descriptor can keep the same inode and mtime while its
   ;; external vertex data changes. Its visible row periodically retries
   ;; the dependency-aware path rather than trusting a standard thumbnail.
   def gltf=root+"/external.gltf", vertices=root+"/vertices.bin"
   def document="{\"asset\":{\"version\":\"2.0\"},\"buffers\":[{\"byteLength\":36,\"uri\":\"vertices.bin\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":36}],\"accessors\":[{\"bufferView\":0,\"count\":3,\"componentType\":5126,\"type\":\"VEC3\"}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0}}]}],\"nodes\":[{\"mesh\":0}]}"
   def bytes=bytes_new_raw(37)
   memset(bytes,0,37)
   store32_f32(bytes,1.0,12)
   store32_f32(bytes,1.0,28)
   assert(is_ok(file_write(gltf,document)) && is_ok(file_write(vertices,init_str(bytes,36))),"external glTF fixture")
   def original=positive(s,gltf,96,96,false)
   def coverage=colored_pixels(int(original.get("tex")))
   store32_f32(bytes,4.0,28)
   assert(is_ok(file_write(vertices,init_str(bytes,36))),"rewrite external vertex data only")
   s.get("entries").get(gltf)["retry"]=0
   assert(rows.sprite(s,gltf)==-1,"dependency-aware periodic retry")
   def updated=positive(s,gltf,96,96,false)
   assert(coverage>0 && colored_pixels(int(updated.get("tex")))!=coverage,"changed sibling geometry reaches real row texture")
   print("ROW-EXTERNAL-MODEL-OK")
   ;; A corrupt source initially falls back to the file icon. It is not
   ;; permanently blacklisted, even before a directory refresh.
   def bad=root+"/bad.png"
   assert(is_ok(file_write(bad,"bad PNG")),"corrupt file")
   def failure=settle(s,bad)
   assert(int(failure.get("tex"))<0 && rows.sprite(s,bad)==-1 && s.get("next")=="","negative result has backoff")
   failure["retry"]=0
   assert(rows.sprite(s,bad)==-1 && s.get("next")==bad,"negative entry becomes retryable")
   rows.prepare(s,false)
   write_png(bad,48,24,[220,100,10,255])
   def fixed=positive(s,bad,48,24,false)
   assert(pixel(int(fixed.get("tex")),64,64)==0x0a64dc,"failed row repaired")
   print("ROW-NEGATIVE-RETRY-OK")
   ;; Directories, symlinks and FIFOs with image suffixes do not launch
   ;; a blocking stream or turn into textures.
   def link=root+"/link.png", fifo=root+"/pipe.png", dir=root+"/dir.png"
   assert(run_capture("ln",["-s","--",picture,link],nil,false).get("ok") &&
      run_capture("mkfifo",["--",fifo],nil,false).get("ok") && is_ok(fs.make_dir(dir)),"nonregular fixtures")
   for file in [link,fifo,dir] {
      assert(int(settle(s,file).get("tex"))<0 && s.get("file")=="" &&
         !s.get("decoder").get("thread",0),"nonregular row remains fallback icon")
   }
   print("ROW-NONREGULAR-OK")
   ;; Invalidation while a row job is active discards the old generation;
   ;; no worker result may publish a texture after the view is hidden.
   def pending=root+"/pending.png"
   write_png(pending,300,150,[1,2,3,255])
   _=rows.sprite(s,pending)
   rows.prepare(s)
   assert(s.get("file")==pending,"one active worker")
   rows.invalidate(s)
   def deadline=ticks()+20000000000
   while s.get("file")!="" && ticks()<deadline { rows.prepare(s,false) msleep(2) }
   assert(s.get("file")=="" && !s.get("entries").contains(pending),"invalidated/hidden worker discarded")
   assert(gfx.texture_size(int(v.get("tex")))==[0,0] && gfx.texture_size(int(m.get("tex")))==[0,0],
      "invalidation retires old GPU resources")
   print("ROW-CANCELLATION-OK")
   ;; Exercise the production eviction scheduler with an actual image
   ;; texture and 95 negative entries. A viewport at capacity stays stable;
   ;; after scrolling, an offscreen texture is retired to admit the new row.
   def bounded=rows.create(cache)
   defer { rows.close(bounded) }
   def first=positive(bounded,picture,96,48,true)
   mut names=[picture]
   for i in range(95) {
      def missing=root+"/missing-"+to_str(i)+".png"
      assert(int(settle(bounded,missing).get("tex"))<0,"bounded negative slot")
      names=names.append(missing)
   }
   assert(bounded.get("entries").len==96,"96 entry cap")
   for name in names { _=rows.sprite(bounded,name) }
   def extra=root+"/new-visible.png"
   _=rows.sprite(bounded,extra)
   rows.prepare(bounded)
   assert(bounded.get("entries").len==96 && !bounded.get("entries").contains(extra) &&
      gfx.texture_size(int(first.get("tex")))==[96,48],"full visible viewport does not churn")
   ;; Next frame the picture is offscreen, while all negative rows stay.
   for i in range(1,names.len) { _=rows.sprite(bounded,names[i]) }
   _=rows.sprite(bounded,extra)
   rows.prepare(bounded)
   assert(bounded.get("entries").len==96 && bounded.get("entries").contains(extra) &&
      !bounded.get("entries").contains(picture) && gfx.texture_size(int(first.get("tex")))==[0,0],
      "offscreen texture evicted and new negative entry admitted")
}

assert(ops.supported(),"Linux regular-file source identity")
def root=str.strip(run_capture("mktemp",["-d"],nil,false).get("stdout",""))
assert(root!="" && fs.is_dir(root),"isolated test root")
defer { _=run_capture("rm",["-rf","--",root],nil,false) }
def cache=root+"/cache"
assert(is_ok(fs.make_dir(cache)),"private cache root")
def backend=to_str(env("NY_ROW_BACKEND"))=="gl" ? gfx.BACKEND_GL : gfx.BACKEND_VK
assert(gfx.set_backend_type(backend) && gfx.init_window(128,128,"Manager row thumbnails",0,false,false,1),"native renderer")
assert(gfx.get_active_backend()==backend,"actual backend, no mock fallback")
defer { gfx.shutdown() }
exercise(root,cache)
print("FILES-ROW-THUMBNAILS-OK")
