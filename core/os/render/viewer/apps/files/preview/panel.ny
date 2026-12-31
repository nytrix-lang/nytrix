;; Shared render-thread asset preview controller. Each host owns its decoder,
;; model turntable, playback job and GPU texture. Call prepare before the
;; renderer begins a frame, draw inside an existing GUI window, close before
;; shutting down the renderer. Previewing a file never runs it.
module core.os.render.viewer.apps.files.preview.panel(create, init, request, cancel, prepare, draw, draw_content, close, busy, stop_fragment, picture,
   picture_state, picture_layout, picture_zoom, picture_zoom_at, picture_pan, preview_modes,
   animation_toggle, animation_step, animation_active, animation_delay)
use core
use core.math (min, max, clamp, ceil, floor, round, abs, pow)
use core.os (ticks)
use core.str as str
use core.os.path as path
use core.os.render.window
use core.os.render as gfx
use core.os.render.viewer.graphics.gpu.shader as shader
use core.os.render.viewer.apps.editor.preview.shader as shader_view
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.apps.files.preview as preview
use core.os.render.viewer.apps.files.preview.turntable as orbit
use core.os.render.viewer.apps.files.preview.audio as audio
use core.os.render.viewer.apps.files.ops as file_ops
use core.os.render.viewer.apps.files.preview.animation as animation
use core.os.render.viewer.engine.editor.inspect.finishes as finishes
use core.os.render.viewer.apps.files.preview.hexview as hexview
use core.os.render.viewer.apps.files.preview.ascii as terminal

mut _next = 0

fn preview_modes(str kind) list {
   if kind == "Image" { return ["Image", "ASCII", "Hex"] }
   if kind == "Archive" { return ["Contents", "Hex"] }
   if kind == "Font" { return ["Specimen", "Hex"] }
   if kind == "Model" { return ["Model", "Hex"] }
   if kind == "Audio" { return ["Audio", "Hex"] }
   ["Text", "Hex"]
}

fn picture_state() dict {
   ;; Independent of Manager's full-screen effects zoom.
   {"fit":true,"scale":1.0,"panX":0.0,"panY":0.0,"alpha":false,
      "hold":false,"press":-1,"alphaTexture":-1,"alphaAttempted":false}
}

fn picture_layout(dict view, f64 iw, f64 ih, list viewport) dict {
   "Absolute image scale, centered or panned; clamp to the viewport so the image cannot be lost."
   def x=float(viewport[0]),y=float(viewport[1])
   def w=max(0.0,float(viewport[2])),h=max(0.0,float(viewport[3]))
   if iw<=0.0 || ih<=0.0 || w<=0.0 || h<=0.0 {
      return {"fit":1.0,"scale":1.0,"rect":[x,y,0.0,0.0],"visible":[x,y,0.0,0.0],"uv":[0.0,0.0,0.0,0.0],"panX":0.0,"panY":0.0}
   }
   def fit=min(w/iw,h/ih)
   def z=bool(view.get("fit",true)) ? fit : clamp(float(view.get("scale",1.0)),min(0.0625,fit*0.25),max(16.0,fit*4.0))
   def rw=iw*z,rh=ih*z
   def mx=max(0.0,(rw-w)*0.5),my=max(0.0,(rh-h)*0.5)
   def px=clamp(float(view.get("panX",0.0)),-mx,mx),py=clamp(float(view.get("panY",0.0)),-my,my)
   mut f64 rx=x+(w-rw)*0.5+px,ry=y+(h-rh)*0.5+py
   ;; A 1:1 or whole-number magnification must not sample halfway between
   ;; source pixels just because the viewport has odd physical dimensions.
   ;; Keep the logical pan continuous; snap only the submitted image origin.
   if z>=1.0 && abs(z-float(round(z)))<0.00001 {
      rx=float(round(rx))
      ry=float(round(ry))
      if rw>w && ceil(x+w-rw)<=floor(x) { rx=clamp(rx,float(ceil(x+w-rw)),float(floor(x))) }
      if rh>h && ceil(y+h-rh)<=floor(y) { ry=clamp(ry,float(ceil(y+h-rh)),float(floor(y))) }
   }
   def left=max(x,rx),top=max(y,ry),right=min(x+w,rx+rw),bottom=min(y+h,ry+rh)
   {"fit":fit,"scale":z,"rect":[rx,ry,rw,rh],"visible":[left,top,max(0.0,right-left),max(0.0,bottom-top)],
      "uv":[clamp((left-rx)/rw,0.0,1.0),clamp((top-ry)/rh,0.0,1.0),
         clamp((right-rx)/rw,0.0,1.0),clamp((bottom-ry)/rh,0.0,1.0)],"panX":px,"panY":py}
}

fn _apply_pan(dict view, dict slots) {
   view["panX"]=slots["panX"]
   view["panY"]=slots["panY"]
}

fn picture_zoom(dict view, f64 iw, f64 ih, list viewport, str action) {
   "Fit follows resize; 1:1 is a physical pixel; zoom buttons keep the image center under the same point."
   def old=picture_layout(view,iw,ih,viewport)
   if action=="fit" || action=="actual" {
      view["fit"]=action=="fit"
      view["scale"]=1.0
      view["panX"]=0.0
      view["panY"]=0.0
   } elif action=="in" || action=="out" {
      def z=float(old["scale"]),fit=float(old["fit"])
      def next=clamp(z*(action=="in" ? 1.25 : 0.8),min(0.0625,fit*0.25),max(16.0,fit*4.0))
      view["fit"]=false
      view["scale"]=next
      view["panX"]=float(old["panX"])*next/z
      view["panY"]=float(old["panY"])*next/z
   }
   _apply_pan(view,picture_layout(view,iw,ih,viewport))
}

fn picture_pan(dict view, f64 iw, f64 ih, list viewport, f64 dx, f64 dy) {
   def old=picture_layout(view,iw,ih,viewport)
   view["panX"]=float(old["panX"])+dx
   view["panY"]=float(old["panY"])+dy
   _apply_pan(view,picture_layout(view,iw,ih,viewport))
}

fn picture_zoom_at(dict view,f64 iw,f64 ih,list viewport,f64 wheel,f64 x,f64 y) {
   "Keep the source point under the pointer fixed, subject to the usual pan limits."
   if abs(wheel)<0.0001 || iw<=0.0 || ih<=0.0 || float(viewport[2])<=0.0 || float(viewport[3])<=0.0 { return }
   def old=picture_layout(view,iw,ih,viewport)
   def z=float(old["scale"]),fit=float(old["fit"])
   def next=clamp(z*float(pow(1.25,clamp(wheel,-8.0,8.0))),min(0.0625,fit*0.25),max(16.0,fit*4.0))
   def cx=float(viewport[0])+float(viewport[2])*0.5,cy=float(viewport[1])+float(viewport[3])*0.5
   view["fit"]=false
   view["scale"]=next
   view["panX"]=(float(old["panX"])+cx-x)*next/z+x-cx
   view["panY"]=(float(old["panY"])+cy-y)*next/z+y-cy
   _apply_pan(view,picture_layout(view,iw,ih,viewport))
}

fn init(dict s, str cache_root="") {
   if is_dict(s.get("preview")) { close(s) }
   _next += 1
   s["preview"] = preview.create(cache_root)
   def p = s.get("preview")
   p["texture"] = -1
   p["textureKey"] = "asset-preview:" + to_str(_next)
   p["pictureView"] = picture_state()
   p["animationState"] = {}
   s["orbit"] = {"yaw":0.55, "tilt":0.22, "magnify":1.0}
   s["playing"] = {}
}

fn create(str cache_root="") dict {
   def s = {}
   init(s, cache_root)
   s
}

fn request(dict s, str file, bool raw=false, int offset=0, bool properties=false, bool checksum=false) {
   def p = s.get("preview")
   if file == "" { cancel(s) return }
   audio.stop(s.get("playing", {}))
   _ = orbit.poll(s.get("orbit"), true)
   p["new"] = true
   p["demo"] = false
   p["animationState"] = {}
   p["animationSoftware"] = false
   preview.request(p, file, raw, offset, properties, checksum)
}

fn cancel(dict s) {
   def p = s.get("preview")
   preview.cancel(p)
   p["new"] = false
   p["animationState"] = {}
   p["animationSoftware"] = false
   def view=p.get("pictureView",{})
   view["hold"]=false
   audio.stop(s.get("playing", {}))
   _ = orbit.poll(s.get("orbit"), true)
}

fn _release_texture(dict p) {
   def tex = int(p.get("texture", -1))
   if tex > 0 { _ = gfx.texture_destroy(tex) }
   p["texture"] = -1
   def view=p.get("pictureView",{})
   def alpha=int(view.get("alphaTexture",-1))
   if alpha>0 { _=gfx.texture_destroy(alpha) }
   p["pictureView"]=picture_state()
}

fn close(dict s) {
   stop_fragment(s)
   cancel(s)
   orbit.close(s.get("orbit"))
   audio.close(s.get("playing", {}))
   _=audio.poll_export(s.get("audioExport",{}),true)
   s["playing"] = {}
   s["previewVisible"] = false
   def rotation = s.get("orbit")
   rotation["dirty"] = false
   rotation["hold"] = false
   def p = s.get("preview")
   p["new"] = false
   preview.close(s.get("preview"))
   _release_texture(s.get("preview"))
}

fn busy(dict s) bool {
   def p = s.get("preview")
   def rotation = s.get("orbit")
   def item = p.get("result", {})
   def kind = item.get("kind", "")
   def model = kind == "Model"
   def pixels = kind == "Image" || kind == "Font" || model
   def live = s.get("previewVisible", false) && p.get("active") &&
   int(item.get("mode", 0)) == 0 && !item.contains("renderError")
   def upload = live && pixels && !p.get("demo") && !p.get("animationSoftware",false) && int(p.get("texture", -1)) <= 0
   def view=p.get("pictureView",{})
   def alpha=live && kind=="Image" && bool(view.get("alpha",false)) &&
   !bool(view.get("alphaAttempted",false)) && int(p.get("texture",-1))>0
   bool(p.contains("fragment") || p.get("thread", 0) || p.get("new", false) || upload ||
      alpha || animation_active(s) ||
      (!p.get("active") && (int(p.get("texture", -1)) > 0 || int(view.get("alphaTexture",-1))>0)) ||
      rotation.get("rotation", 0) || (live && model && rotation.get("dirty", false)) ||
      s.get("playing", {}).get("thread", 0) || s.get("audioExport",{}).get("thread",0))
}

fn _animation(dict p) dict {
   def item=p.get("result",{})
   if !bool(p.get("active",false)) || bool(p.get("demo",false)) || item.get("kind")!="Image" || int(item.get("mode",0))!=0 { return {} }
   def anim=item.get("animation",{})
   anim.get("frames",[]).len>1 ? anim : {}
}

fn _animation_state(dict p,dict anim) dict {
   if p.get("animationState",{}).len==0 {
      p["animationState"]=animation.create(anim)
      p["animationState"]["shown"]=0
   }
   p["animationState"]
}

fn animation_toggle(dict s) bool {
   "Toggle a loaded image animation (for example Space); returns whether consumed."
   def p=s.get("preview",{}),anim=_animation(p)
   if anim.len==0 { return false }
   animation.toggle(anim,_animation_state(p,anim))
   true
}

fn animation_step(dict s,int delta) bool {
   "Pause and step by delta frames. The render owner applies the new pixels in prepare."
   def p=s.get("preview",{}),anim=_animation(p)
   if anim.len==0 { return false }
   def state=_animation_state(p,anim)
   animation.seek(anim,state,int(state.get("index",0))+delta)
   true
}

fn animation_delay(dict s,int now_ns=-1) int {
   "Nanoseconds until the next visible animation frame. -1 means no wakeup; 0 means due."
   if !bool(s.get("previewVisible",false)) { return -1 }
   def p=s.get("preview",{}),anim=_animation(p)
   if anim.len==0 { return -1 }
   def state=p.get("animationState",{})
   if state.len==0 || int(state.get("shown",-1))!=int(state.get("index",0)) { return 0 }
   animation.delay_ns(anim,state,now_ns<0 ? ticks() : now_ns)
}

fn animation_active(dict s) bool { animation_delay(s)>=0 }

fn _tool(str id, str icon, str tip) bool {
   def edge = 28.0 * gui.scale()
   def hit = gui.icon_button(id, icons.icon_sprite(icon), "", edge, edge)
   gui.tooltip(tip)
   hit
}

fn picture(dict item) bool {
   item.get("kind", "") == "Image" && int(item.get("mode", 0)) == 0 && !item.contains("renderError")
}

fn _valid_picture(dict item) bool {
   def im=item.get("image",{})
   def w=int(item.get("width",0)),h=int(item.get("height",0))
   w>0 && h>0 && w<=32768 && h<=32768 && w<=16777216/h &&
   int(im.get("width",0))==w && int(im.get("height",0))==h &&
   int(im.get("channels",0))==4 && (is_str(im.get("data")) || is_bytes(im.get("data"))) &&
   im.get("data").len==w*h*4
}

fn _texture_matches(int tex,int w,int h) bool {
   if tex<=0 { return false }
   def size=gfx.texture_size(tex)
   int(size[0])==w && int(size[1])==h
}

fn _picture_upload(dict p,dict item) int {
   if !_valid_picture(item) { return -1 }
   def im=item.get("image"),w=int(item.get("width")),h=int(item.get("height"))
   if item.get("animation",{}).len>0 {
      ;; Each panel owns a mutable, uncompressed texture; never reuse an
      ;; immutable image-cache slot shared by another preview.
      def tex=gfx.texture_create_rgba(w,h,im.get("data"),37,1,33071,33071,false)
      return _texture_matches(tex,w,h) ? tex : -1
   }
   ;; Inspect the original RGBA bytes, not a lossy BC7 conversion. The
   ;; independent raw path also bypasses stale live-cache entries.
   def tex=gfx.texture_upload_image_ex(im,p.get("file",""),37,false,false,1,33071,33071,p.get("textureKey"),false,"")
   if _texture_matches(tex,w,h) { return tex }
   def raw=gfx.texture_create_rgba(w,h,im.get("data"),37,1,33071,33071,false)
   _texture_matches(raw,w,h) ? raw : -1
}

fn _alpha_upload(dict item,int existing=-1) int {
   if !_valid_picture(item) { return -1 }
   def int w=int(item.get("width")),h=int(item.get("height")),count=w*h
   ;; Avoid another 64 MiB image on the UI thread for large pictures. The
   ;; bounded visible-pixel fallback below still shows their alpha channel.
   if count>4194304 { return -1 }
   def ptr pixels=malloc(count*4)
   if !pixels { return -1 }
   defer { free(pixels) }
   def data=item.get("image").get("data")
   mut int i=0
   while i<count {
      def a=int(load8(data,i*4+3))
      store32(pixels,0xff000000 | (a*0x010101),i*4)
      i+=1
   }
   if existing>0 {
      return gfx.texture_update_rgba(existing,w,h,pixels) ? existing : -1
   }
   def tex=gfx.texture_create_rgba(w,h,pixels,37,1,33071,33071,false)
   _texture_matches(tex,w,h) ? tex : -1
}

fn _prepare_animation(dict p,dict item,bool visible,int now_ns) {
   def anim=item.get("animation",{})
   if anim.get("frames",[]).len<=1 { return }
   def state=_animation_state(p,anim)
   def index=animation.advance(anim,state,now_ns,visible)
   if !visible || int(state.get("shown",-1))==index { return }
   def data=anim["frames"][index]["data"]
   item["image"]["data"]=data
   if item.contains("ascii") { item["asciiFrame"]=-1 }
   state["shown"]=index
   def w=int(item["width"]),h=int(item["height"]),tex=int(p.get("texture",-1))
   if tex>0 && !gfx.texture_update_rgba(tex,w,h,data) {
      _=gfx.texture_destroy(tex)
      p["texture"]=-1
      p["animationSoftware"]=true
   }
   def view=p.get("pictureView",{})
   def alpha=int(view.get("alphaTexture",-1))
   if alpha>0 {
      ;; Update the alpha texture too, or discard the stale inspection
      ;; image while hidden. The next visible alpha view uploads on demand.
      if !bool(view.get("alpha",false)) || _alpha_upload(item,alpha)<=0 {
         _=gfx.texture_destroy(alpha)
         view["alphaTexture"]=-1
         view["alphaAttempted"]=false
      }
   }
}

;; The asset panes share the editor's renderer. A selection alone never runs GLSL.
fn stop_fragment(dict s) {
   def p=s.get("preview")
   if !p.contains("fragment") { return }
   shader_view.release()
   p.remove("fragment")
}

fn _prepare_fragment(dict s,dict p,dict item,bool visible) {
   if !p.contains("fragment") { return }
   def live=p["fragment"]
   if !visible || !p.get("active") || live.get("stop",false) || p.get("file")!=live.get("file") ||
   item.get("kind")!="Text" || int(item.get("mode",0))!=0 {
      stop_fragment(s)
      return
   }
   if shader_view.completed() {
      def result=shader_view.poll(0)
      if result.len>0 { live["error"]=result[0] }
   }
   if !shader_view.pending() && !shader_view.valid() && live.get("error","")=="" {
      live["error"]=shader_view.start(str.join(item.get("lines",[]),"\n"),0)
   }
}

fn _fragment_controls(dict p,dict item,f64 scale) {
   if !item.contains("canPreview") {
      item["canPreview"]=!item.get("limited",false) && shader.stage_for_path(p.get("file",""))=="frag" &&
      str.str_contains(str.join(item.get("lines",[]),"\n"),"mainImage")
   }
   if !item["canPreview"] { return }
   if !p.contains("fragment") {
      if gui.button("runFragment","Run fragment preview") { p["fragment"]={"file":p["file"]} }
      gui.tooltip("Run this trusted mainImage function on the GPU")
      return
   }
   def live=p["fragment"]
   def w=gui.remaining_w()
   if w>=420.0*scale { gui.layout_row([0.0,0.0,0.0],8.0*scale) }
   if gui.button("stopFragment","Stop preview") { live["stop"]=true }
   live["x"]=gui.slider_float("shaderX",shader_view.control_label(0),float(live.get("x",0.5)),0.0,1.0)
   live["y"]=gui.slider_float("shaderY",shader_view.control_label(1),float(live.get("y",0.5)),0.0,1.0)
   if live.get("error","")!="" {
      gui.text_colored(str.split(live["error"],"\n")[0],"warn")
      gui.tooltip(live["error"])
      return
   }
   if shader_view.pending() { gui.text_colored("Compiling…","text_dim") }
   if !shader_view.valid() { return }
   def h=min(w*0.65,gui.remaining_h()*0.65)
   if h<32.0*scale { return }
   gui.spacer_px(h)
   def rect=gui.last_item_rect()
   _=shader_view.queue(float(rect[0]),float(rect[1]),w,h,gfx.get_time(),float(live["x"]),float(live["y"]),0,false)
}

fn prepare(dict s, bool visible=true, int now_ns=-1) {
   s["previewVisible"] = visible
   def p = s.get("preview")
   def rotation = s.get("orbit")
   def changed = p.get("new", false) || !p.get("active")
   def skip_orbit = !visible || int(p.get("result", {}).get("mode", 0)) != 0
   if skip_orbit && !changed && rotation.get("rotation", 0) { rotation["dirty"] = true }
   def ready = orbit.poll(rotation, changed || skip_orbit)
   if changed {
      rotation["dirty"] = false
      rotation["hold"] = false
      rotation["renderLimited"] = false
      rotation["yaw"] = 0.55
      rotation["tilt"] = 0.22
      rotation["magnify"] = 1.0
      rotation["stretch"]=1.0
      rotation["finish"]=0
      if p.get("new",false) || int(p.get("texture",-1))>0 || int(p.get("pictureView",{}).get("alphaTexture",-1))>0 {
         _release_texture(p)
      }
      if p.get("new", false) { p["texture"] = -1 p["new"] = false p["reset"] = true }
   }
   def playing = s.get("playing", {})
   if playing.len > 0 {
      if changed || !p.get("active") || !visible || p.get("result").get("mode", 0) != 0 {
         audio.stop(playing)
      }
      def status = audio.poll(playing)
      if status != 0 {
         if status < 0 { playing.get("job").get("item")["audioError"] = true }
         s["playing"] = {}
      }
   }
   def exported=audio.poll_export(s.get("audioExport",{}))
   if exported.len>0 {
      s["audioExport"]={}
      def file=to_str(exported[0])
      gui.toast(file!="" ? "Saved "+path.basename(file) : "Could not export the WAV clip.",file=="")
   }
   def item = preview.poll(p)
   ;; Publish toolbar sprites on the render owner before begin_frame. A
   ;; missing atlas still leaves every control usable via its text fallback.
   if visible && item.get("kind", "")=="Image" && int(item.get("mode",0))==0 && gfx.get_active_backend()!=gfx.BACKEND_MOCK {
      _=icons.warm_sprites(["asset_fit","zoom_out","zoom_in","play","pause","shot_prev","shot_next","loop"],32)
   }
   _prepare_fragment(s,p,item,visible && !changed)
   def view=p.get("pictureView",{})
   if !visible || int(item.get("mode",0))!=0 { view["hold"]=false }
   def model = item.get("kind") == "Model"
   def pixels = item.get("kind") == "Image" || item.get("kind") == "Font" || model
   def animation_visible=visible && bool(p.get("active",false)) && int(item.get("mode",0))==0 && !bool(p.get("demo",false))
   _prepare_animation(p,item,animation_visible,now_ns<0 ? ticks() : now_ns)
   if !visible || !p.get("active") || !pixels || int(item.get("mode", 0)) != 0 || item.contains("renderError") {
      if !visible || int(item.get("mode", 0)) != 0 { rotation["hold"] = false }
      return
   }
   if !p.get("demo") && !p.get("animationSoftware",false) && int(p.get("texture", -1)) == -1 {
      def file = p.get("file")
      ;; CPU bytes stay available for ASCII, alpha inspection and cache reuse.
      def tex = picture(item) ? _picture_upload(p,item) :
      gfx.texture_upload_image_ex(item.get("image"), file, 37, false, false, 1, 33071, 33071, p.get("textureKey"), false, "")
      if tex <= 0 {
         if item.get("animation",{}).len>0 { p["animationSoftware"]=true }
         else {
            item["renderError"] = "The renderer could not upload this image."
            return
         }
      } else {
         p["texture"] = tex
      }
      if model { rotation["renderLimited"] = item.get("renderLimited", false) }
   }
   if picture(item) && !p.get("demo") && bool(view.get("alpha",false)) && !bool(view.get("alphaAttempted",false)) {
      view["alphaAttempted"]=true
      view["alphaTexture"]=_alpha_upload(item)
   }
   if model {
      if ready && !gfx.texture_update_rgba(int(p.get("texture")), orbit.edge, orbit.edge, rotation.get("orbitPixels")) {
         item["renderError"] = "Could not update the model preview."
      }
      if rotation.get("dirty", false) && !rotation.get("rotation", 0) {
         rotation["dirty"] = false
         if !orbit.launch(rotation, item.get("points")) { item["renderError"] = "Could not start the turntable." }
      }
   }
}

fn _line_view(list lines, f64 pitch, list runs=[], int font=0) {
   if lines.len == 0 { return }
   def skip = int(gui.scroll_area_scroll_y() / pitch)
   def end = min(lines.len, skip + int(gui.scroll_area_visible_h() / pitch) + 2)
   gui.spacer_px(pitch * float(lines.len))
   def r = gui.last_item_rect()
   def width = gui.remaining_w()
   gui.push_clip_rect(float(r[0]), float(r[1]) + gui.scroll_area_scroll_y(), width, gui.scroll_area_visible_h())
   mut i = skip
   while i < end {
      def y = float(r[1]) + float(i) * pitch
      mut x = float(r[0])
      if i < runs.len && font > 0 {
         def right = x + width
         for run in runs[i] {
            if x >= right { break }
            gui.paint_text(x, y, run[0], gui.theme_color(run[1]))
            x += float(gfx.measure_text_fast(font, run[0])[0])
         }
      } else { gui.paint_text(x, y, lines[i]) }
      i += 1
   }
   gui.pop_clip_rect()
}

fn _ascii_view(dict s,dict item, f64 scale) {
   def cols=gui.slider_int("columns","Columns",int(item.get("asciiCols",80)),16,160)
   if !item.contains("ascii") || cols!=int(item.get("asciiCols",80)) || int(item.get("asciiFrame",0))<0 {
      item["asciiCols"]=cols
      item["ascii"]=terminal.ascii_preview(item.get("image"),cols,80)
      item["asciiFrame"]=0
   }
   if s.get("embedded",false) && gui.button("asciiEdit","Edit ASCII copy") {
      s["asciiRequest"]=str.join(item.get("ascii",[]),"\n")
      s["editorRequest"]=true
   }
   _line_view(item.get("ascii", []), 16.0 * scale)
}

fn _hex_view(dict item, f64 width, f64 scale) {
   def cols = width >= 688.0 * scale ? 16 : (width >= 408.0 * scale ? 8 : 4)
   if item.get("kind") == "Hex" && cols == 16 {
      _line_view(item.get("lines"), 20.0 * scale)
      return
   }
   if item.get("columns", 0) != cols {
      def rows = hexview.hex_lines(item.get("bytes"), cols, int(item.get("offset", 0)))
      item["hexRows"] = rows
      item["columns"] = cols
   }
   _line_view(item.get("hexRows", []), 20.0 * scale)
}

fn _property_view(dict s, dict item, f64 scale) {
   def p = s.get("preview")
   def file = p.get("file")
   gui.text_colored("Properties", "text")
   gui.property_row("type", "Type", item.get("type"))
   gui.property_row("location", "Location", path.dirname(file))
   gui.tooltip(file)
   if item.get("regular") { gui.property_row("size", "Size", to_str(item.get("size")) + " bytes") }
   gui.property_row("modified", "Modified", item.get("modified"))
   gui.property_row("access", "Permissions", item.get("permissions"))
   gui.property_row("owner", "User / Group", to_str(item.get("uid")) + " / " + to_str(item.get("gid")))
   gui.separator()
   if s.get("win", 0) && gui.button("copyPath", "Copy path", 116.0 * scale) { window.set_clipboard(s.get("win"), file) }
   if !item.get("regular") { return }
   if gui.remaining_w() >= 326.0 * scale { gui.same_line(8.0 * scale) }
   def hash = item.get("digest", "")
   if hash == "" {
      if gui.button("compute", "Calculate SHA-256", 176.0 * scale) { request(s, file, false, 0, true, true) }
      if item.contains("digest") { gui.text_colored("File changed or could not be read. Try again.", "warn") }
   } else {
      if s.get("win", 0) && gui.button("copyHash", "Copy SHA-256", 152.0 * scale) {
         window.set_clipboard(s.get("win"), hash)
         item["copied"] = true
      }
      gui.text_colored(item.get("copied", false) ? "SHA-256 copied" : "SHA-256", "text_dim")
      def columns = gui.remaining_w() >= 680.0 * scale ? 64 : (gui.remaining_w() >= 348.0 * scale ? 32 : 16)
      mut start = 0
      while start < hash.len {
         gui.text(str.str_slice(hash, start, start + columns))
         start += columns
      }
   }
}

fn _model_view(dict s, dict item, f64 scale) {
   def state = s.get("orbit")
   def available = max(1.0, gui.remaining_w() - 6.0 * scale)
   def edge = min(available, max(120.0 * scale, gui.scroll_area_visible_h() - 150.0 * scale))
   def pad = (available - edge) * 0.5
   if pad > 0.0 { gui.indent(pad) }
   def texture = s.get("preview").get("texture")
   def bounds = gui.image("turntable", texture, edge, edge)
   def mouse = gui.mouse_xy()
   def x = float(mouse[0])
   def y = float(mouse[1])
   def press = gui.mouse_press_seq()
   if gui.mouse_down() && press != state.get("press", -1) {
      state["press"] = press
      def at = gui.mouse_press_xy()
      state["hold"] = gui.item_hovered() && at[0] >= bounds[0] && at[1] >= bounds[1] &&
      at[0] < bounds[0] + edge && at[1] < bounds[1] + edge
      state["x"] = x
      state["y"] = y
   }
   if !gui.mouse_down() { state["hold"] = false }
   if state.get("hold", false) && (x != state.get("x") || y != state.get("y")) {
      state["yaw"] = float(state.get("yaw")) + (x - float(state.get("x"))) * 5.0 / edge
      state["tilt"] = max(-1.55, min(1.55, float(state.get("tilt")) + (y - float(state.get("y"))) * 4.0 / edge))
      state["x"] = x
      state["y"] = y
      state["dirty"] = true
   }
   if pad>0.0 { gui.unindent() }
   def button_pad=max(0.0,(available-232.0*scale)*0.5)
   if available>=250.0*scale { gui.indent(button_pad) }
   gui.spacer_px(4.0 * scale)
   if gui.button("left", "Left", 56.0 * scale) { state["yaw"] = float(state.get("yaw")) - 0.4 state["dirty"] = true }
   gui.same_line(4.0 * scale)
   if gui.button("right", "Right", 60.0 * scale) { state["yaw"] = float(state.get("yaw")) + 0.4 state["dirty"] = true }
   if available >= 250.0 * scale { gui.same_line(8.0 * scale) }
   if _tool("out", "zoom_out", "Zoom out") { state["magnify"] = max(0.35, float(state.get("magnify")) * 0.8) state["dirty"] = true }
   gui.same_line(4.0 * scale)
   if gui.button("reset", "Fit", 40.0 * scale) {
      state["yaw"] = 0.55
      state["tilt"] = 0.22
      state["magnify"] = 1.0
      state["dirty"] = true
   }
   gui.same_line(4.0 * scale)
   if _tool("in", "zoom_in", "Zoom in") { state["magnify"] = min(2.5, float(state.get("magnify")) * 1.25) state["dirty"] = true }
   if available>=250.0*scale { gui.unindent() }
   if pad>0.0 { gui.indent(pad) }
   if edge>=264.0*scale { gui.layout_row([(edge-12.0*scale)*0.5,(edge-12.0*scale)*0.5],12.0*scale) }
   def stretch=gui.slider_float("height","Height",float(state.get("stretch",1.0)),0.5,1.5)
   def finish=gui.combo_box("finish","Preview finish",finishes.names,int(state.get("finish",0)))
   def selected=finish==finishes.names.len-1 ? 0 : finish
   if stretch!=state.get("stretch",1.0) || selected!=state.get("finish",0) {
      state["stretch"]=stretch
      state["finish"]=selected
      state["dirty"]=true
   }
   def note = item.get("limited", false) ? "First " : ""
   gui.text_colored(note + to_str(item.get("triangles")) + " triangles · drag to rotate", "text_dim")
   if pad>0.0 { gui.unindent() }
   if state.get("renderLimited", false) { gui.text_colored("Turntable raster budget reached; preview may be partial.", "text_dim") }
}

fn _audio_view(dict s, dict item, f64 scale) {
   def playing = s.get("playing", {})
   def active = playing.len > 0
   def frames = int(item.get("frames"))
   def rate = int(item.get("rate"))
   if rate <= 0 || frames <= 0 || item.get("peaks", []).len == 0 { gui.text_colored("No waveform available.", "text_dim") return }
   def first=int(item.get("audioStart",0))
   def last=int(item.get("audioEnd",frames))
   def elapsed = float(playing.get("cursor", first)) / float(rate)
   def seconds = float(frames) / float(rate)
   def channels = item.get("channels") == 1 ? "Mono" : "Stereo"
   gui.text_colored(channels + "    " + to_str(rate) + " Hz", "text_dim")
   gui.spacer_px(8.0 * scale)
   def w = max(1.0, gui.remaining_w() - 6.0 * scale)
   def h = min(210.0 * scale, max(96.0 * scale, w * 0.32))
   gui.spacer_px(h)
   def rect = gui.last_item_rect()
   def x = float(rect[0])
   def mid = float(rect[1]) + h * 0.5
   def peaks = item.get("peaks")
   def step = w / float(peaks.len)
   def accent = gui.theme_color("accent")
   def passed = gui.theme_color("text")
   def axis = gui.theme_color("border")
   gui.paint_rect(x, mid, w, 1.0, axis)
   def split = int(float(peaks.len) * elapsed / seconds)
   def left=int(float(peaks.len)*float(first)/float(frames))
   def right=int(ceil(float(peaks.len)*float(last)/float(frames)))
   mut i = 0
   while i < peaks.len {
      def amplitude = max(1.0, float(peaks[i]) * h * 0.48)
      gui.paint_rect(x + step * float(i), mid - amplitude, max(1.0, step - 1.0), amplitude * 2.0, i<left || i>=right ? axis : (i < split ? passed : accent))
      i += 1
   }
   gui.spacer_px(8.0 * scale)
   gui.begin_disabled(active)
   if w>=300.0*scale { gui.layout_row([0.0,0.0,0.0],14.0*scale) }
   item["audioStart"]=min(last-1,int(gui.slider_float("in","In (s)",float(first)/float(rate),0.0,float(last)/float(rate))*float(rate)+0.5))
   item["audioEnd"]=max(first+1,int(gui.slider_float("out","Out (s)",float(last)/float(rate),float(first)/float(rate),seconds)*float(rate)+0.5))
   item["audioGain"]=gui.slider_float("gain","Gain",float(item.get("audioGain",0.25)),0.0,1.0)
   gui.end_disabled()
   gui.spacer_px(4.0*scale)
   if gui.button("play", active ? "Stop" : "Play", 86.0 * scale) {
      if active { audio.stop(playing) }
      else {
         s["playing"] = audio.play(item,first,last,float(item.get("audioGain",0.25)))
         item["audioError"] = s.get("playing").len == 0
      }
   }
   if file_ops.supported() {
      if w>=235.0*scale { gui.same_line(8.0*scale) }
      def exporting=s.get("audioExport",{}).get("thread",0)!=0
      gui.begin_disabled(exporting)
      if gui.button("exportClip",exporting ? "Exporting…" : "Export WAV",118.0*scale) {
         s["audioExport"]=audio.export_clip(s.get("preview").get("file",""),item,
            int(item["audioStart"]),int(item["audioEnd"]),float(item["audioGain"]))
         if s["audioExport"].len==0 { gui.toast("Could not start WAV export.",true) }
      }
      gui.end_disabled()
      gui.tooltip("Save the selected range with gain and edge fades beside the source")
   }
   if w>=330.0*scale { gui.same_line(10.0 * scale) }
   gui.text(str.to_fixed(elapsed, 1) + " / " + str.to_fixed(seconds, 1) + " s")
   if item.get("limited", false) { gui.text_colored("Start of track only", "text_dim") }
   if item.get("audioError", false) { gui.text_colored("Cannot open the audio output.", "warn") }
}

fn _font_view(dict p, dict item, f64 scale) {
   def w = min(gui.remaining_w() - 8.0 * scale, 1200.0)
   if w < 1.0 { return }
   gui.text_colored(to_str(item.get("glyphs")) + " glyphs", "text_dim")
   gui.spacer_px(8.0 * scale)
   gui.image("specimen", p.get("texture"), w, w * 0.75, gui.theme_color("text"))
}

fn _metadata(dict item) {
   def format = item.get("format", "")
   def size = int(item.get("size", -1))
   if format != "" || size >= 0 {
      gui.text_colored(format + (size >= 0 ? " · " + to_str(size) + " bytes" : ""), "text_dim")
   }
   if item.get("reason", "") != "" { gui.text_colored(item.get("reason"), "text_dim") }
   elif item.get("limited", false) && item.get("kind") == "Text" { gui.text_colored("Showing the first 16 KiB / 512 lines.", "text_dim") }
}

fn _picture_metadata(dict item) {
   def format=to_str(item.get("format","Image"))
   def size=int(item.get("size",-1))
   def name=str.endswith(format," image") ? str.str_slice(format,0,format.len-6) : format
   def pretty=size<1024 ? to_str(size)+" B" : size<1048576 ?
   str.to_fixed(float(size)/1024.0,1)+" KiB" : str.to_fixed(float(size)/1048576.0,1)+" MiB"
   gui.text_colored(name+(size>=0 ? " · "+pretty : ""),"text_dim")
   gui.tooltip(format+(size>=0 ? " · "+to_str(size)+" bytes" : ""))
   def reason=to_str(item.get("reason",""))
   if reason!="" {
      gui.text_colored(reason,"text_dim")
      gui.tooltip(reason)
   }
}

fn _image_tool(str id,str label,str icon,str tip,list rect,bool selected=false,bool choice=false,bool toggle=false,bool show_label=false) bool {
   def any sprite=icon=="" || gfx.get_active_backend()==gfx.BACKEND_MOCK || !gui._current_clip_intersects(rect) ? -1 : icons.icon_sprite(icon,32)
   mut bool hit=false
   if is_dict(sprite) && int(sprite.get("tex",-1))>0 {
      ;; An explicit style keeps the same bordered hit target as the text
      ;; controls in dense and non-dense hosts; selection remains theme-owned.
      hit=gui.icon_button_at(id,sprite,show_label ? label : "",rect,selected,{},tip,toggle)
   } else { hit=gui.button_at(id,label,rect,nil,choice,selected,toggle,tip) }
   gui.tooltip(tip)
   hit
}

fn _picture_tools(dict view,f64 scale) dict {
   ;; Preserve the visual zoom group (minus / scale / plus) and keep Fit,
   ;; actual pixels and alpha as mode controls. Narrow panes wrap whole
   ;; groups before individual cells, never leave a button outside the pane.
   def f64 available=max(1.0,gui.remaining_w())
   def f64 gap=3.0*scale,h=28.0*scale
   def bool wide=available>=312.0*scale
   def list rows=wide ? [["fit","actual","out","zoom","in","alpha"]] :
   (available>=174.0*scale ? [["fit","out","zoom","in"],["actual","alpha"]] : [["fit","actual"],["out","zoom","in"],["alpha"]])
   def dict tools={"fit":["Fit","asset_fit","Fit to viewport",wide ? 66.0 : 48.0],
      "actual":["1:1","","Actual pixels (100%)",42.0],"out":["−","zoom_out","Zoom out",28.0],
      "zoom":["","","",56.0],"in":["+","zoom_in","Zoom in",28.0],"alpha":["Alpha","","Toggle alpha channel",58.0]}
   mut str action=""
   mut list status=[]
   for raw in rows {
      def list group=raw
      mut int i=0
      while i<group.len {
         gui.spacer_px(h+gap)
         def list bounds=gui.last_item_rect()
         mut f64 used=0.0
         while i<group.len {
            def str id=group[i]
            def list tool=tools[id]
            def f64 w=min(available,float(tool[3])*scale)
            def f64 extra=wide && used>0.0 && (id=="out" || id=="alpha") ? 5.0*scale : 0.0
            if used>0.0 && used+extra+w>available { break }
            used+=extra
            def list rect=[float(bounds[0])+used,float(bounds[1]),w,h]
            if id=="zoom" { status=rect }
            else {
               def bool toggle=id=="alpha",choice=id=="fit" || id=="actual" || toggle
               def bool selected=id=="fit" ? bool(view.get("fit",true)) : (id=="actual" ? !bool(view.get("fit",true)) && abs(float(view.get("scale",1.0))-1.0)<0.001 : toggle && bool(view.get("alpha",false)))
               def str icon=id=="fit" && !wide ? "" : to_str(tool[1])
               if _image_tool("picture_"+id,to_str(tool[0]),icon,to_str(tool[2]),rect,selected,choice,toggle,id=="fit") { action=id }
            }
            used+=w+gap
            i+=1
         }
      }
   }
   {"action":action,"status":status}
}

fn _zoom_percent(f64 scale) str {
   def f64 zoom=scale*100.0
   (zoom<1.0 ? str.to_fixed(zoom,2) : zoom<10.0 ? str.to_fixed(zoom,1) : to_str(int(zoom+0.5)))+"%"
}

fn _picture_zoom_readout(dict view,list rect,str percent) {
   view["zoom_readout"]=percent
   if rect.len!=4 || !gui._current_clip_intersects(rect) { return }
   gui.push_clip_rect(rect)
   gui.paint_rounded_rect(float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),4.0*gui.scale(),gui.theme_color("panel"))
   gui.paint_centered_text(rect,percent,gui.theme_color("text"),true,true)
   gui.pop_clip_rect()
   ;; Noninteractive status; record the final value without changing the
   ;; viewport's hit test or the current layout cursor.
   _=gui._a11y_store([gui._wid("picture_zoom"),gui._current_window_id_cache,"status","Image zoom",percent,rect,0,nil])
}

fn _animation_tools(dict p,dict item,f64 scale) {
   def anim=item.get("animation",{})
   def count=anim.get("frames",[]).len
   if count<=1 { return }
   def state=_animation_state(p,anim)
   def playing=bool(state.get("playing",false))
   def available=max(1.0,gui.remaining_w())
   def gap=3.0*scale,h=28.0*scale
   def labels=[["prev","<","shot_prev","Previous frame",28.0],
      ["play",playing ? "Pause" : "Play",playing ? "pause" : "play",playing ? "Pause animation (Space)" : "Play animation (Space)",68.0],
      ["next",">","shot_next","Next frame",28.0],
      ["loop","Loop","loop","Repeat indefinitely; otherwise use the file's finite play count",64.0]]
   mut int i=0
   while i<labels.len {
      gui.spacer_px(h+gap)
      def bounds=gui.last_item_rect()
      mut f64 used=0.0
      while i<labels.len {
         def row=labels[i],id=to_str(row[0]),w=min(available,float(row[4])*scale)
         if used>0.0 && used+w>available { break }
         def loop=id=="loop"
         if _image_tool("animation_"+id,to_str(row[1]),to_str(row[2]),to_str(row[3]),[float(bounds[0])+used,float(bounds[1]),w,h],
            loop && bool(state.get("repeat",false)),loop,loop,id=="play" || loop) {
            if id=="play" { animation.toggle(anim,state) }
            elif id=="loop" { animation.loop_toggle(state) }
            else { animation.seek(anim,state,int(state.get("index",0))+(id=="prev" ? -1 : 1)) }
         }
         used+=w+gap
         i+=1
      }
   }
   def index=int(state.get("index",0))
   def target=gui.slider_int("animation_frame","Frame "+to_str(index+1)+"/"+to_str(count),index+1,1,count)
   if target!=index+1 { animation.seek(anim,state,target-1) }
   def ends=anim.get("ends",[])
   def from=index==0 ? 0 : int(ends[index-1])
   def delay_ns=int(ends[index])-from
   def delay=delay_ns%1000000==0 ? to_str(delay_ns/1000000) : str.to_fixed(float(delay_ns)/1000000.0,2)
   def duration=float(anim.get("duration_ns",0))/1000000000.0
   def loops=int(anim.get("loop_count",1))
   gui.text_colored(delay+" ms · "+str.to_fixed(duration,2)+" s · "+
      (state.get("repeat",false) ? "Loop" : to_str(max(1,loops))+" play(s)"),"text_dim")
}

fn _checker_color(int row,int col) int {
   (row+col)%2==0 ? 0xff575757 : 0xff383838
}

fn _checker(list r,f64 edge) {
   def x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   if w<=0.0 || h<=0.0 { return }
   gui.paint_rect(x,y,w,h,_checker_color(0,0))
   def int cols=int(ceil(w/edge)),rows=int(ceil(h/edge))
   mut int row=0
   while row<rows {
      mut int col=0
      while col<cols {
         if (row+col)%2==1 {
            def dx=float(col)*edge,dy=float(row)*edge
            gui.paint_rect(x+dx,y+dy,min(edge,w-dx),min(edge,h-dy),_checker_color(row,col))
         }
         col+=1
      }
      row+=1
   }
}

fn _sample_color(any data,int offset,bool alpha,int checker) int {
   def a=int(load8(data,offset+3))
   if alpha { return 0xff000000 | (a*0x010101) }
   def bg=checker & 255
   def r=(int(load8(data,offset))*a+bg*(255-a)+127)/255
   def g=(int(load8(data,offset+1))*a+bg*(255-a)+127)/255
   def b=(int(load8(data,offset+2))*a+bg*(255-a)+127)/255
   0xff000000 | int(r) | (int(g)<<8) | (int(b)<<16)
}

fn _sample_picture(dict item,dict slots,bool alpha,f64 cell,int checker_cells) {
   ;; No GPU upload is required for this bounded real-pixel fallback. It
   ;; samples only the visible UV range, so zoom/pan work on CPU and when a
   ;; texture allocation fails. Precompose onto the checker; the mock
   ;; backend's rectangle path does not blend straight alpha.
   def r=slots["visible"],uv=slots["uv"]
   def w=float(r[2]),h=float(r[3]),x=float(r[0]),y=float(r[1])
   if w<=0.0 || h<=0.0 { return }
   def iw=int(item["width"]),ih=int(item["height"]),data=item["image"]["data"]
   def int cols=int(ceil(w/cell)),rows=int(ceil(h/cell))
   def du=float(uv[2])-float(uv[0]),dv=float(uv[3])-float(uv[1])
   mut int row=0
   while row<rows {
      def dy=float(row)*cell,ch=min(cell,h-dy)
      def sy=min(ih-1,max(0,int((float(uv[1])+(dy+ch*0.5)/h*dv)*float(ih))))
      mut int run=0,color=-1,col=0
      while col<cols {
         def dx=float(col)*cell,cw=min(cell,w-dx)
         def sx=min(iw-1,max(0,int((float(uv[0])+(dx+cw*0.5)/w*du)*float(iw))))
         def c=_sample_color(data,(sy*iw+sx)*4,alpha,_checker_color(int(row/checker_cells),int(col/checker_cells)))
         if c!=color {
            if col>run { gui.paint_rect(x+float(run)*cell,y+dy,float(col-run)*cell,ch,color) }
            run=col
            color=c
         }
         col+=1
      }
      if cols>run { gui.paint_rect(x+float(run)*cell,y+dy,w-float(run)*cell,ch,color) }
      row+=1
   }
}

fn _image_view(dict p, dict item, f64 scale) {
   if !_valid_picture(item) {
      gui.text_colored("No decoded picture pixels available. Try Hex.", "warn")
      return
   }
   if !is_dict(p.get("pictureView")) { p["pictureView"]=picture_state() }
   def view=p.get("pictureView"),iw=float(item["width"]),ih=float(item["height"])
   def dict toolbar=_picture_tools(view,scale)
   def str action=toolbar["action"]
   if action=="alpha" { view["alpha"]=!bool(view.get("alpha",false)) }
   _animation_tools(p,item,scale)
   def alpha=bool(view.get("alpha",false))
   def tex=alpha ? int(view.get("alphaTexture",-1)) : int(p.get("texture",-1))
   def software=tex<=0
   def avail=max(1.0,gui.remaining_w())
   def bool compact=avail<315.0*scale
   ;; Leave a compact footer for source dimensions, absolute zoom and the
   ;; software-fallback indicator; use the remaining body as the viewport.
   def footer=(gui.text_line_height()+gui.layout_gap())*(compact ? 2.0 : 1.0)+3.0*scale
   def height=gui.remaining_h(footer)
   if height<12.0*scale {
      picture_zoom(view,iw,ih,view.get("viewport",[0.0,0.0,avail,1.0]),action)
      _picture_zoom_readout(view,toolbar["status"],bool(view.get("fit",true)) ? "Fit" : _zoom_percent(float(view.get("scale",1.0))))
      gui.text_colored("Enlarge panel to view image", "text_dim")
      view["hold"]=false
      return
   }
   gui.spacer_px(height)
   def viewport=gui.last_item_rect()
   _=gui.register_wheel_region(viewport)
   picture_zoom(view,iw,ih,viewport,action)
   def mouse=gui.mouse_xy(),press=gui.mouse_press_seq()
   if gui.item_hovered() && !gui.any_popup_open() {
      def wheel=float(gui.mouse_scroll_delta().get(1,0.0))
      picture_zoom_at(view,iw,ih,viewport,wheel,float(mouse[0]),float(mouse[1]))
   }
   if gui.mouse_down() && press!=int(view.get("press",-1)) {
      view["press"]=press
      def at=gui.mouse_press_xy()
      view["hold"]=gui.item_hovered() && float(at[0])>=float(viewport[0]) && float(at[1])>=float(viewport[1]) &&
      float(at[0])<float(viewport[0])+float(viewport[2]) && float(at[1])<float(viewport[1])+float(viewport[3])
      view["mouseX"]=mouse[0]
      view["mouseY"]=mouse[1]
   }
   if !gui.mouse_down() { view["hold"]=false }
   if view.get("hold",false) {
      picture_pan(view,iw,ih,viewport,float(mouse[0])-float(view.get("mouseX",mouse[0])),float(mouse[1])-float(view.get("mouseY",mouse[1])))
      view["mouseX"]=mouse[0]
      view["mouseY"]=mouse[1]
   }
   def slots=picture_layout(view,iw,ih,viewport)
   _apply_pan(view,slots)
   view["viewport"]=viewport
   view["slots"]=slots
   gui.tooltip("Wheel to zoom · Drag to pan · Fit or 1:1 to reset")
   gui.push_clip_rect(viewport)
   gui.paint_rect(float(viewport[0]),float(viewport[1]),float(viewport[2]),float(viewport[3]),gui.theme_color("panel"))
   def r=slots["visible"]
   def longest=max(float(r[2]),float(r[3]))
   ;; Cap both grids at about 80x80 tiles, independent of source dimensions.
   def cell=max(1.0,float(ceil(longest/80.0)))
   def checker_cells=max(1,int(ceil(12.0*scale/cell)))
   if !alpha { _checker(r,cell*float(checker_cells)) }
   if software {
      _sample_picture(item,slots,alpha,cell,checker_cells)
   } elif float(r[2])>0.0 && float(r[3])>0.0 {
      ;; The public GUI command path preserves draw order even when this
      ;; host is rendered into a dock/layer. Crop UVs rather than rescale a
      ;; layout widget, which would otherwise squash zoomed images.
      _=gui.draw_flex_commands([{"type":"image","rect":r,"data":{"image":{"tex":tex,"uv":slots["uv"]},"tint":[255,255,255,255]}}],0.0,0.0)
   }
   gui.pop_clip_rect()
   def str percent=_zoom_percent(float(slots["scale"]))
   _picture_zoom_readout(view,toolbar["status"],percent)
   def dims=to_str(item["width"])+"×"+to_str(item["height"])
   def detail=dims+" · "+percent+(alpha ? " · Alpha" : " · RGBA8")+(software ? " · CPU sample" : "")
   if compact {
      gui.text_colored(dims+" · "+percent,"text_dim")
      gui.tooltip(detail)
      gui.text_colored((alpha ? "Alpha" : "RGBA8")+(software ? " · CPU" : ""),"text_dim")
   } else { gui.text_colored(detail,"text_dim") }
   gui.tooltip(detail+(software ? " · Reduced-resolution fallback; original pixels retained" : " · Drag to pan"))
}

fn draw_content(dict s, dict item, str area, int mode=0) {
   def p = s.get("preview")
   def scale = gui.scale()
   def kind = item.get("kind", "")
   if !p.get("active") { gui.text_colored("Select one item to preview", "text_dim") return }
   if item.len == 0 {
      gui.text_colored(p.get("checksum", false) ? "Calculating SHA-256…" : "Loading preview…", "text_dim")
      return
   }
   if item.contains("error") { gui.text_colored(item.get("error"), "warn") return }
   if kind == "Image" && mode == 0 { _picture_metadata(item) _image_view(p, item, scale) return }
   if kind != "Properties" { _metadata(item) }
   ;; Embedded Files offers the editor preview, including its unsaved text.
   if kind=="Text" && mode==0 && !s.get("embedded",false) { _fragment_controls(p,item,scale) }
   if mode == 0 && item.contains("renderError") { gui.text_colored(item.get("renderError"), "warn") return }
   def hex = kind == "Hex" || (kind == "Image" ? mode == 2 : mode == 1)
   if p.get("reset", false) {
      gui.scroll_area_ensure_visible(area, 0.0, 1.0, gui.remaining_h())
      p["reset"] = false
   }
   gui.begin_scroll_area(area, 0.0, max(1.0, gui.remaining_h()))
   if hex { _hex_view(item, gui.remaining_w(), scale) }
   elif kind == "Model" { _model_view(s, item, scale) }
   elif kind == "Audio" { _audio_view(s, item, scale) }
   elif kind == "Font" { _font_view(p, item, scale) }
   elif kind == "Image" { _ascii_view(s,item, scale) }
   elif kind == "Properties" { _property_view(s, item, scale) }
   else { _line_view(item.get("lines", []), 20.0 * scale, item.get("runs", []), int(s.get("body", 0))) }
   gui.end_scroll_area()
}

fn draw(dict s, str id="assetPreview") {
   gui.push_id(id)
   defer { gui.pop_id() }
   def p = s.get("preview")
   def item = p.get("result", {})
   def kind = item.get("kind", "")
   def scale = gui.scale()
   if p.get("active") && item.contains("bytes") {
      if kind == "Hex" {
         def offset = int(item.get("offset", 0))
         if offset > 0 && gui.button("prev", "Previous", 82.0 * scale) {
            request(s, p.get("file"), true, max(0, offset - 4096))
            return
         }
         if offset > 0 && item.get("limited", false) { gui.same_line(5.0 * scale) }
         if item.get("limited", false) && gui.button("next", "Next", 62.0 * scale) {
            request(s, p.get("file"), true, offset + 4096)
            return
         }
         if p.get("raw") && gui.remaining_w() >= 92.0 * scale { gui.same_line(5.0 * scale) }
         if p.get("raw") && gui.button("normal", "Normal preview") {
            request(s, p.get("file"))
            return
         }
         gui.text_colored("Hex · 0x" + str.to_hex(offset, 8) + " · " + to_str(item.get("bytes").len) + " bytes", "text_dim")
      } else {
         def modes = preview_modes(str(kind))
         def before = int(item.get("mode", 0))
         def available = max(1.0, gui.remaining_w())
         def tab_w = min(216.0 * scale, available)
         def page_w = min(96.0 * scale, available)
         def choice = gui.tab_strip("format", modes, before, tab_w, 28.0 * scale)
         item["mode"] = choice
         if choice != before { p["reset"] = true }
         if choice == (kind == "Image" ? 2 : 1) {
            if available >= tab_w + 6.0 * scale + page_w {
               gui.same_line(6.0 * scale)
               if gui.button("page", "All bytes", page_w, 28.0 * scale) {
                  request(s, p.get("file"), true)
                  return
               }
            } elif gui.button("page", "Browse all bytes") {
               request(s, p.get("file"), true)
               return
            }
         }
      }
   }
   draw_content(s, item, "content" + to_str(item.get("mode", 0)), int(item.get("mode", 0)))
}
