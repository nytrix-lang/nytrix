#!/usr/bin/env ny

;; Keywords: ui render shader fractal mandelbrot julia complex math gpu
;; Interactive complex-plane explorer with quadratic, cubic, Burning Ship and
;; Tricorn parameter/Julia sets, adaptive FP32/FP64/double-double shading and PNG export.
;; Keys: M/J switch planes, 1..6 presets, scroll zoom, drag pan, R reset,
;; right-click a parameter to explore its Julia set, Space animate Julia,
;; Tab/F1 toggle controls, Enter export, Esc quit.

use core
use core.common as common
use core.math (abs, exp, cos, sin, max, clamp)
use core.str (atof)
use core.os.render.backend.vk as vk
use core.os.render.backend.vk.vulkan as vulkan
use core.os.render.backend.vk.state as vks
use core.os.render.backend.vk.pipeline as vkp
use core.os as os
use core.os.fs as fs
use core.os.render as gfx
use core.os.render.window as win
use core.os.render.window.consts as k
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render.viewer.graphics.sets as fractal
use core.os.render.viewer.graphics.sets.precision as dd
use core.os.render.viewer.graphics.sets.deep_shader as deep
use core.os.render.viewer.graphics.sets.image as sets_export

mut int mode = 0
mut int formula = 0
mut int preset_index = -1
mut f64 jr = -0.348827
mut f64 ji = 0.607167
mut f64 jr_lo = 0.0
mut f64 ji_lo = 0.0
mut bool julia_deep = false
mut bool animate = false
mut f64 phase = 0.0
mut f64 speed = 0.5
mut any pipe = 0
mut any pipe64 = 0
mut any pipe_deep = 0
mut ptr pc = 0
mut bool auto_iterations = true
mut bool precision_limit = false
mut list zoom_goal = [-0.5,0.0,3.0,0.0,0.0]
mut list quality_state = []
mut bool wide_now = false
mut bool deep_now = false
mut f64 cx = -0.5
mut f64 cy = 0.0
mut f64 cx_lo = 0.0
mut f64 cy_lo = 0.0
mut f64 span = 3.0
mut int iterations = 256
mut int palette = 0
mut bool panel = true
mut bool dragging = false
mut bool save_pending = false
mut f64 last_change = 0.0
mut f64 mx = 0.0
mut f64 my = 0.0
mut f64 vw = 640.0
mut f64 vh = 480.0
mut str status = ""

fn invalidate() any { last_change = gfx.get_time() }
fn current_view() list { [cx,cy,span,cx_lo,cy_lo] }
fn set_view(list v) any {
   def list n=dd.view(v)
   cx=float(n[0]) cy=float(n[1]) span=float(n[2])
   cx_lo=float(n[3]) cy_lo=float(n[4])
}
fn cancel_zoom() any { zoom_goal=current_view() }
fn cancel_navigation() any { dragging=false cancel_zoom() }
fn zoom_active() bool {
   cx!=float(zoom_goal[0]) || cy!=float(zoom_goal[1]) || span!=float(zoom_goal[2]) ||
      cx_lo!=float(zoom_goal.get(3,0.0)) || cy_lo!=float(zoom_goal.get(4,0.0))
}
fn reset() any {
   set_view(fractal.reset_view(formula,mode))
   cancel_navigation()
   preset_index=-1
   precision_limit=false
   quality_state=[]
   invalidate()
}
fn switch_set(int m) any {
   if mode != m { mode=m animate=false reset() }
}
fn switch_formula(int f) any {
   if formula!=f {
      formula=f
      animate=false
      def list p=fractal.presets(formula,1)[0]
      jr=float(p[0]) ji=float(p[1]) jr_lo=0.0 ji_lo=0.0 julia_deep=false
      reset()
   }
}
fn preset(int i) any {
   def values=fractal.presets(formula,mode)
   if i<0 || i>=values.len { return 0 }
   animate=false
   cancel_navigation()
   def list v=values[i]
   if mode==0 { set_view(v) }
   else {
      jr=float(v[0]) ji=float(v[1]) jr_lo=0.0 ji_lo=0.0 julia_deep=false
      set_view(fractal.reset_view(formula,mode))
   }
   cancel_zoom()
   preset_index=i
   quality_state=[]
   invalidate()
   enforce_precision()
}
fn use_fp64() bool { wide_now }
fn enforce_precision() any {
   def v=dd.clamp_view(current_view(),vh,bool(pipe64),bool(pipe_deep))
   if span!=float(v[2]) { set_view(v) }
   zoom_goal=dd.clamp_view(zoom_goal,vh,bool(pipe64),bool(pipe_deep))
   precision_limit=span<=dd.precision_floor(current_view(),vh,bool(pipe64),bool(pipe_deep))*1.00000001
}
fn effective_limit() int { int(quality_state.get(0,fractal.quality_target(iterations,auto_iterations,span))) }
fn live_limit() int { int(quality_state.get(1,effective_limit())) }
fn update_quality() any {
   deep_now=dd.choose_deep(current_view(),vh,deep_now,bool(pipe64),bool(pipe_deep))
   ;; A Julia parameter picked at deep zoom must retain its low word even
   ;; after resetting the Julia viewport to a wider span.
   if mode==1 && pipe_deep && julia_deep { deep_now=true }
   wide_now=fractal.choose_wide(current_view(),vh,wide_now,bool(pipe),bool(pipe64))
   def moving=dragging || animate || zoom_active() || gfx.get_time()-last_change<0.12
   quality_state=fractal.quality(quality_state,iterations,auto_iterations,span,moving,gfx.get_frame_time())
}
fn fp64_supported() bool {
   if !vks._physical_device { return false }
   def ptr f = malloc_raw(256)
   if !f { return false }
   memset(f,0,256)
   store32(f,1000059000,0)
   vulkan.get_physical_device_features2(vks._physical_device,f)
   def bool ok = load32(f,172) != 0
   free_raw(f)
   ok
}
fn build_pipeline(any v, str source) any {
   def f = gfx.compile_shader(source,"frag")
   if !f { return 0 }
   def result = gfx.create_pipeline(v,f,3,0,0,0)
   vulkan.destroy_shader_module(vk._get_device(),f,0)
   result
}
fn init_shader() bool {
   if !gfx.vk_available() || vkp.shader_pc_bytes() < 128 { return false }
   def v = gfx.compile_shader(fractal.shader_vertex,"vert")
   if !v { return false }
   pipe = build_pipeline(v,fractal.shader_fragment(false))
   if fp64_supported() {
      pipe64 = build_pipeline(v,fractal.shader_fragment(true))
      pipe_deep = build_pipeline(v,deep.fragment)
   }
   vulkan.destroy_shader_module(vk._get_device(),v,0)
   if !pipe && !pipe64 && !pipe_deep { return false }
   pc = malloc_raw(128)
   bool(pc)
}
fn draw_gpu(f64 w, bool full=false) bool {
   if deep_now {
      deep.write_params(pc,current_view(),[jr,ji,jr_lo,ji_lo],vw,vh,formula,mode,full ? effective_limit() : live_limit(),palette,vw/w)
      return gfx.draw_shader_rect(0.0,0.0,vw,vh,pipe_deep,pc,128,0)
   }
   def bool wide = use_fp64()
   memset(pc,0,64)
   if wide {
      store64_f64(pc,cx,0) store64_f64(pc,cy,8) store64_f64(pc,span,16)
      store64_f64(pc,jr,24) store64_f64(pc,ji,32)
   } else {
      store32_f32(pc,cx,0) store32_f32(pc,cy,8) store32_f32(pc,span,16)
      store32_f32(pc,jr,24) store32_f32(pc,ji,32)
   }
   store32_f32(pc,vw,40) store32_f32(pc,vh,44)
   store32(pc,formula*2+mode,48) store32(pc,full ? effective_limit() : live_limit(),52)
   store32(pc,palette,56) store32_f32(pc,vw/w,60)
   gfx.draw_shader_rect(0.0,0.0,vw,vh,wide ? pipe64 : pipe,pc,64,64)
}
fn move_center(f64 dx,f64 dy) any {
   ;; Keyboard movement is immediate. Do not retain an old wheel target.
   cancel_zoom()
   set_view(dd.shift(current_view(),dx,dy))
   cancel_zoom()
   preset_index=-1
   invalidate()
}
fn pan_by(f64 dx,f64 dy) any {
   set_view(dd.pan(current_view(),vh,dx,dy))
   cancel_zoom()
   preset_index=-1
   invalidate()
}
fn zoom(f64 factor,f64 x,f64 y) any {
   if factor<=0.0 { return 0 }
   zoom_goal=dd.zoom_target(zoom_goal,factor,vw,vh,x,y,bool(pipe64),bool(pipe_deep))
   if dragging { set_view(zoom_goal) }
   preset_index=-1
   invalidate()
}
fn tick_zoom() any {
   if !zoom_active() { return 0 }
   set_view(dd.advance_view(current_view(),zoom_goal,vh,gfx.get_frame_time()))
   invalidate()
}
fn julia_at(f64 x,f64 y) any {
   def p=dd.point(current_view(),vw,vh,x,y)
   jr=float(p[0]) ji=float(p[1]) jr_lo=float(p[2]) ji_lo=float(p[3])
   julia_deep=deep_now && (jr_lo!=0.0 || ji_lo!=0.0)
   switch_set(1)
}
fn save_image() any {
   animate=false
   cancel_navigation()
   save_pending=true
   status="Export queued"
}
fn export_frame(int width, int height, str path="") bool {
   def fb = gfx.read_framebuffer()
   if !is_dict(fb) { status = "Framebuffer capture failed" return false }
   def ptr src = fb.get("data",0)
   def int w = int(fb.get("width",0))
   def int h = int(fb.get("height",0))
   if !src { status = "Framebuffer capture failed" return false }
   if width <= 0 || height <= 0 || width > w || height != h {
      free(src)
      status = "Framebuffer resized; retry export"
      return false
   }
   if width>32768 || height>32768 || width*height>16777216 {
      free(src)
      status="PNG size limit exceeded"
      return false
   }
   def data=sets_export.encode_png(src,w,h,width,height)
   free(src)
   if !data { status="PNG export failed" return false }
   mut str target = path
   if target.len == 0 {
      if !os.is_dir("sets") && !is_ok(fs.make_dir("sets")) { status = "Cannot create sets directory" return false }
      target = "sets/set-"+to_str(os.now_ms())+".png"
   }
   def result=os.file_write(target,data)
   def bool ok=is_ok(result) && unwrap(result)==data.len
   status = ok ? "PNG saved" : "PNG export failed"
   print(ok ? "Saved "+target : status)
   ok
}
fn release_shader() any {
   if pipe || pipe64 || pipe_deep { gfx.renderer_wait_idle() }
   if pipe { vulkan.destroy_pipeline(vk._get_device(),pipe,0) pipe = 0 }
   if pipe64 { vulkan.destroy_pipeline(vk._get_device(),pipe64,0) pipe64 = 0 }
   if pipe_deep { vulkan.destroy_pipeline(vk._get_device(),pipe_deep,0) pipe_deep = 0 }
   if bool(pc) { free_raw(pc) pc = 0 }
}

fn controls(f64 w, f64 h) any {
   if !panel { return 0 }
   if gui.begin_window("sets", "Sets", vw, 0.0, w-vw, h, {"titlebar":false,"pinned":true,"closable":false,"movable":false,"resizable":false,"collapsible":false}) {
      gui.text("Sets")
      gui.text_colored("Complex plane explorer","text_dim")
      gui.spacing(2.0)
      switch_formula(gui.combo_box("formula","",fractal.formula_names,formula))
      def int m = gui.combo_box("mode","",[formula==0 ? "Mandelbrot" : "Parameter plane","Julia"],mode)
      switch_set(m)
      def chosen=gui.combo_box("preset","",extend(["Custom view"],fractal.preset_names(formula,mode)),preset_index+1)
      if chosen>0 && chosen!=preset_index+1 { preset(chosen-1) }
      gui.separator()
      gui.text("Zoom  "+format_spec(3.0/span,span<0.0003 ? ".2e" : ".1f")+"x")
      def third=max(1.0,(gui.remaining_w()-8.0)/3.0)
      if gui.button("zout","-",third) { zoom(1.25,vw*0.5,vh*0.5) }
      gui.same_line(4.0)
      if gui.button("zin","+",third) { zoom(0.8,vw*0.5,vh*0.5) }
      gui.same_line(4.0)
      if gui.button("reset","Reset",third) { reset() }
      gui.text_colored(deep_now ? "Double-double  /  GPU" : (use_fp64() ? "FP64  /  GPU" : "FP32  /  GPU"),"text_dim")
      if precision_limit { gui.text_colored("Precision limit reached","warn") }
      if !pipe_deep && !pipe64 { gui.text_colored("FP32 only on this device","text_dim") }
      elif !pipe_deep { gui.text_colored("Deep precision unavailable","text_dim") }
      gui.separator()
      def int p = gui.combo_box("palette","Palette",["Spectrum","Ember","Grayscale","Ocean"],palette)
      if p != palette { palette = p invalidate() }
      gui.text_colored("Iterations  "+to_str(live_limit())+(live_limit()==effective_limit() ? "" : " / "+to_str(effective_limit())),"text_dim")
      if gui.collapsing_header("quality","Detail",false) {
         def bool adaptive=gui.checkbox("adaptive","Adaptive iterations",auto_iterations)
         if adaptive!=auto_iterations { auto_iterations=adaptive quality_state=[] invalidate() }
         def int n=gui.slider_int("iterations","Base iterations",iterations,64,2048)
         if n!=iterations { iterations=n quality_state=[] invalidate() }
      }
      if mode==1 {
         gui.separator()
         gui.text_colored("Julia parameter","text_dim")
         ;; A picked parameter may lie outside the original slider range.
         ;; Opening its controls must not silently change the constant.
         def bound=max(1.5,max(abs(jr),abs(ji)))
         def f64 x = gui.slider_float("jr","Real",jr,-bound,bound)
         def f64 y = gui.slider_float("ji","Imaginary",ji,-bound,bound)
         if x != jr || y != ji {
            if x!=jr { jr_lo=0.0 }
            if y!=ji { ji_lo=0.0 }
            jr=x ji=y julia_deep=julia_deep && (jr_lo!=0.0 || ji_lo!=0.0)
            animate=false preset_index=-1 invalidate()
         }
         animate = gui.checkbox("animate","Animate",animate)
         if animate { speed = gui.slider_float("speed","Speed",speed,0.05,2.0) }
      } else {
         gui.text_colored("Right-click for Julia", "text_dim")
      }
      gui.separator()
      if gui.button("save","Export PNG",gui.remaining_w()) { save_image() }
      if status!="" { gui.text_colored(status,"text_dim") }
      gui.spacing(2.0)
      if gui.collapsing_header("coordinates","Coordinates",false) {
         gui.text("X  "+format_spec(cx,float(abs(cx))<1e-4 ? ".16e" : ".16f"))
         if cx_lo!=0.0 { gui.text_colored("lo  "+format_spec(cx_lo,".16e"),"text_dim") }
         gui.text("Y  "+format_spec(cy,float(abs(cy))<1e-4 ? ".16e" : ".16f"))
         if cy_lo!=0.0 { gui.text_colored("lo  "+format_spec(cy_lo,".16e"),"text_dim") }
         gui.text("Span  "+format_spec(span,".5e"))
      }
      if gui.collapsing_header("keys","Shortcuts",false) {
         gui.text_colored("Wheel / Z X: zoom","text_dim")
         gui.text_colored("Drag / arrows: pan","text_dim")
         gui.text_colored("M / J: plane   1-6: presets","text_dim")
         gui.text_colored("R: reset   Enter: export","text_dim")
         gui.text_colored("Tab / F1: panel   Esc: quit","text_dim")
      }
      gui.text_colored("Tab  Hide panel","text_dim")
   }
   gui.end_window()
}

fn refresh_layout(f64 w,f64 h) any {
   def next=panel && w>=540.0 ? w-242.0 : w
   if next!=vw || h!=vh {
      vw=next vh=h
      cancel_navigation()
      enforce_precision()
      invalidate()
   }
   gui.set_enabled(vw<w)
   if vw<w { gui.apply_window_rect("sets",[vw,0.0,w-vw,h]) }
}

fn input(any window, f64 w, f64 h) any {
   def list sz = win.size(window)
   def f64 sx = w/float(max(1.0,float(sz.get(0,w))))
   def f64 sy = h/float(max(1.0,float(sz.get(1,h))))
   mut int count = 0
   mut any e = win.check_event(window)
   while count < 128 && !is_nil(e) && !(is_int(e) && int(e) == 0) {
      def int typ = win.event_type(e)
      def any d = win.event_data(e)
      def int key=typ==k.EVENT_KEY_PRESSED ? int(d.get("key",0)) : 0
      def int mods=int(d.get("mods",d.get("mod",0)))
      def bool toggle=mods==0 && (key==k.KEY_F1 || (key==k.KEY_TAB && !gui.editing_text() && !gui.any_popup_open()))
      def bool claimed=toggle ? false : gui.feed_event(typ,d)
      if typ == k.EVENT_KEY_PRESSED {
         if toggle { panel=!panel refresh_layout(w,h) }
         elif !claimed && !gui.editing_text() && !gui.any_popup_open() && (mods & (k.MOD_CONTROL | k.MOD_ALT | k.MOD_SUPER | k.MOD_META))==0 {
            if key == k.KEY_ESCAPE { win.set_should_close(window,true) }
            elif key == k.KEY_X || key == k.KEY_EQUAL || key==k.KEY_KP_ADD { zoom(0.8,vw*0.5,vh*0.5) }
            elif key == k.KEY_Z || key == k.KEY_MINUS || key==k.KEY_KP_SUBTRACT { zoom(1.25,vw*0.5,vh*0.5) }
            elif key == k.KEY_R { reset() }
            elif key == k.KEY_M { switch_set(0) }
            elif key == k.KEY_J { switch_set(1) }
            elif key >= k.KEY_1 && key <= k.KEY_6 { preset(key-k.KEY_1) }
            elif key == k.KEY_SPACE && mode == 1 { animate = !animate }
            elif key == k.KEY_ENTER { save_image() }
            elif key == k.KEY_LEFT { move_center(-span*0.08,0.0) }
            elif key == k.KEY_RIGHT { move_center(span*0.08,0.0) }
            elif key == k.KEY_UP { move_center(0.0,-span*0.08) }
            elif key == k.KEY_DOWN { move_center(0.0,span*0.08) }
         }
      }
      if typ == k.EVENT_MOUSE_SCROLL || typ == k.EVENT_MOUSE_POS_CHANGED || typ == k.EVENT_MOUSE_BUTTON_PRESSED || typ == k.EVENT_MOUSE_BUTTON_RELEASED {
         def list pos=d.contains("x") && d.contains("y") ? [float(d.get("x",0.0)),float(d.get("y",0.0))] : win.cursor_pos(window)
         def f64 x=float(pos.get(0,0.0))*sx,y=float(pos.get(1,0.0))*sy
         def bool inside=x>=0.0 && x<vw && y>=0.0 && y<vh
         def int button=int(d.get("button",-1))
         def action=fractal.pointer_action(typ,button,inside,claimed,gui.any_popup_open(),dragging,mode)
         if action=="zoom" {
            def f64 dy=float(clamp(float(d.get("dy",0.0)),-8.0,8.0))
            if dy!=0.0 { zoom(exp(-dy*0.22),x,y) }
         } elif action=="begin" {
            cancel_zoom()
            dragging=true
            mx=x my=y
         } elif action=="julia" {
            julia_at(x,y)
         } elif action=="pan" || action=="release" {
            if !d.get("touch_cancel",false) && !d.get("relative",false) && (x!=mx || y!=my) { pan_by(x-mx,y-my) mx=x my=y }
            if action=="release" { dragging=false }
         }
      }
      if typ==k.EVENT_FOCUS_OUT { cancel_navigation() }
      count += 1
      if count >= 128 { break }
      e = win.check_event(window)
   }
}

fn main() int {
   gfx.set_backend_type(gfx.BACKEND_VK)
   def window = gfx.init_window(1000,700,"Sets | Fractal Explorer",0,false,false,1)
   if !window { eprint("sets: "+gfx.window_error()) return 1 }
   if gfx.get_active_backend() != int(gfx.BACKEND_VK) || !init_shader() {
      eprint("sets: Vulkan fractal shader unavailable")
      release_shader()
      gfx.close_window()
      return 1
   }
   win.set_cursor_mode(window,win.CURSOR_NORMAL)
   print(pipe_deep ? "sets: Vulkan double-double available" : (pipe64 ? "sets: Vulkan FP64 fallback" : "sets: Vulkan FP32 fallback"))
   switch_formula(fractal.formula_id(common.env_trim("NY_SETS_FORMULA")))
   if common.env_truthy("NY_SETS_JULIA") { switch_set(1) }
   if common.env_truthy("NY_SETS_DEEP") && mode==0 && formula==0 {
      ;; The diagnostic deep start can also exercise the extended range;
      ;; the usual NY_SETS_DEEP view remains unchanged.
      def f64 requested=atof(common.env_trim("NY_SETS_DEEP_SPAN"))
      set_view([-0.743643887037151,0.131825904205330,requested>0.0 && requested<=3.0 ? requested : 1e-9])
      cancel_zoom()
      invalidate()
   }
   def start_preset=common.env_int_clamped("NY_SETS_PRESET",0,0,9)
   if start_preset>0 { preset(start_preset-1) }
   mut str export_path=common.env_trim("NY_SETS_EXPORT")
   ;; Explicit diagnostic capture includes the panel; normal PNG exports
   ;; retain their existing complex-plane-only dimensions.
   mut str screenshot_path=common.env_trim("NY_SETS_SCREENSHOT")
   if export_path.len>0 { save_image() }
   gui.set_enabled(true)
   gui.set_dense(false)
   def list fonts = extend(["/usr/share/fonts/TTF/Inter-Regular.ttf","/usr/share/fonts/truetype/lato/Lato-Regular.ttf","/usr/share/fonts/TTF/DejaVuSans.ttf","/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"],assets.UI_FONT_CANDIDATES)
   def int font = gfx.font_load_first(fonts,14)
   gui.set_fonts(font,font,font)
   mut int frames = 0
   def int max_frames = common.env_int_clamped("NY_SETS_FRAMES",0,0,10000)
   mut int failed = 0
   while !gfx.window_should_close(window) {
      def list fb = gfx.framebuffer_size_f64(1000.0,700.0)
      def f64 w = float(fb.get(0,1000.0))
      def f64 h = float(fb.get(1,700.0))
      if w < 1.0 || h < 1.0 { os.msleep(16) continue }
      refresh_layout(w,h)
      input(window,w,h)
      enforce_precision()
      tick_zoom()
      enforce_precision()
      if animate && mode == 1 {
         phase += float(clamp(gfx.get_frame_time(),0.0,0.1))*speed
         jr = -0.65+0.22*cos(phase) ji = 0.38+0.20*sin(phase)
         jr_lo=0.0 ji_lo=0.0 julia_deep=false
         preset_index=-1
         invalidate()
      }
      update_quality()
      if !gfx.begin_frame_clear([0.035,0.045,0.075,1.0]) {
         failed += 1
         if failed >= 120 { eprint("sets: surface unavailable") break }
         os.msleep(16)
         continue
      }
      failed = 0
      gfx.set_ortho_2d(0.0,w,h,0.0)
      def bool screenshot = !save_pending && screenshot_path.len>0
      def bool capture = save_pending || screenshot
      if !draw_gpu(w,capture) {
         eprint("sets: Vulkan shader draw failed")
         gfx.end_frame()
         failed = 120
         break
      }
      if capture { gfx.request_frame_capture() }
      gui.prepare_input(window,w,h)
      gui.begin_frame(0,font,w,h)
      if vw < w { controls(w,h) }
      gui.end_frame()
      if !gfx.end_frame() { eprint("sets: presentation failed") failed = 120 break }
      if screenshot {
         if !export_frame(int(w),int(h),screenshot_path) { failed=120 break }
         screenshot_path=""
      } elif capture {
         save_pending=false
         def ok=export_frame(int(vw),int(vh),export_path)
         if export_path.len>0 && !ok { failed=120 break }
         export_path=""
      }
      frames += 1
      if max_frames > 0 && frames >= max_frames { break }
      os.msleep(8)
   }
   release_shader()
   if font > 0 { gfx.font_destroy(font) }
   gfx.close_window()
   if failed >= 120 { return 1 }
   0
}
