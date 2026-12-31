;; Manager's non-destructive image and reference scene effects.
module core.os.render.viewer.apps.files.preview.effects(init_effects, effect_key, backdrop, controls, panel_visible, toggle_panel, header_layout, header_button, zoom_toolbar, zoom_factor, zoom_readout, view_geometry)
use core
use core.common as common
use core.math (sin, cos, max, min)
use core.os.render.window.consts as keyc
use core.os.render as gfx
use core.os.render.viewer.graphics.effects.postfx as fx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.math.float (is_nan,is_inf)

mut bool _scene = false
mut bool _panel = true

fn scene(f64 w, f64 h, f64 t) any {
   ;; Sky, sun, hills, a row of saturated swatches, and a grey ramp: enough
   ;; color and contrast to judge every effect.
   gfx.draw_rect_gradient_v(0, 0, int(w), int(h * 0.62), [0.16, 0.36, 0.72, 1.0], [0.95, 0.62, 0.42, 1.0])
   gfx.draw_rect_gradient_v(0, int(h * 0.62), int(w), int(h * 0.38) + 1, [0.18, 0.42, 0.22, 1.0], [0.06, 0.16, 0.08, 1.0])
   def f64 sx = w * 0.70 + cos(t * 0.3) * w * 0.05
   def f64 sy = h * 0.34 + sin(t * 0.3) * h * 0.03
   gfx.draw_circle(sx, sy, h * 0.11, [1.0, 0.93, 0.62, 1.0])
   gfx.draw_circle(sx, sy, h * 0.15, [1.0, 0.86, 0.50, 0.25])
   mut int i = 0
   while i < 7 {
      def f64 fi = float(i)
      def f64 x = w * 0.06 + fi * w * 0.075
      def list cols = [[0.95, 0.20, 0.25, 1.0], [0.98, 0.58, 0.12, 1.0], [0.98, 0.88, 0.18, 1.0], [0.25, 0.80, 0.35, 1.0],
         [0.18, 0.62, 0.95, 1.0], [0.48, 0.32, 0.90, 1.0], [0.92, 0.38, 0.72, 1.0]]
      gfx.draw_rect(x, h * 0.70, w * 0.06, h * 0.10, cols.get(i, [1.0, 1.0, 1.0, 1.0]))
      i += 1
   }
   i = 0
   while i < 16 {
      def f64 g = float(i) / 15.0
      gfx.draw_rect(w * 0.06 + float(i) * w * 0.033, h * 0.84, w * 0.033, h * 0.06, [g, g, g, 1.0])
      i += 1
   }
   0
}

fn init_effects(bool demo=false,bool show_panel=true) {
   _scene = demo
   _panel = demo || show_panel
   fx.set_mask(common.env_int_clamped("NY_POSTFX_MASK", demo ? 64 : 0, 0, 255))
}

fn panel_visible() bool { _panel }

fn toggle_panel() { _panel = !_panel }

fn header_layout(f64 w,f64 y,f64 z,f64 pad,int modes=0,int extras=0) dict {
   "Solve the effects header once in physical pixels for chrome and backdrop."
   def f64 available=max(1.0,w-pad*2.0)
   def f64 gap=4.0*z
   def f64 row=28.0*z
   def f64 step=row+gap
   def f64 top=float(int(y+0.5))
   def f64 button=min(row,max(1.0,(available-gap)*0.5))
   mut f64 cy=top+pad
   mut f64 used=button*2.0+gap
   def list close_rect=[pad,cy,button,row]
   def list fx_rect=[pad+button+gap,cy,button,row]
   mut list mode_rect=[]
   if modes>0 {
      def f64 wanted=min(available,180.0*z)
      if available-used-gap<min(wanted,126.0*z) {
         cy+=step
         used=0.0
      } else { used+=gap }
      def f64 mw=min(wanted,available-used)
      mode_rect=[pad+used,cy,mw,row]
      used+=mw
   }
   mut list extra_rects=[]
   def f64 extra_w=min(available,available>=600.0*z ? 112.0*z : row)
   mut int n=0
   while n<extras {
      if used>0.0 && used+gap+extra_w>available {
         cy+=step
         used=0.0
      }
      if used>0.0 { used+=gap }
      extra_rects=extra_rects.append([pad+used,cy,extra_w,row])
      used+=extra_w
      n+=1
   }
   ;; Fit / minus / relative scale / plus form one fixed group. On extremely
   ;; narrow surfaces only Fit wraps; the stepper remains together.
   cy+=step
   def bool wide=available>=240.0*z
   def bool split=available<184.0*z
   def f64 zgap=3.0*z
   def f64 fw=min(available,wide || split ? 72.0*z : 48.0*z)
   def list fit_rect=[pad,cy,fw,row]
   if split { cy+=step }
   def f64 zx=split ? 0.0 : fw+zgap
   def f64 zw=min(wide ? 28.0*z : 26.0*z,max(1.0,(available-zx-zgap*2.0)*0.26))
   def f64 sw=min(wide ? 104.0*z : 78.0*z,max(1.0,available-zx-zw*2.0-zgap*2.0))
   def list out_rect=[pad+zx,cy,zw,row]
   def list status=[pad+zx+zw+zgap,cy,sw,row]
   def list in_rect=[pad+zx+zw+sw+zgap*2.0,cy,zw,row]
   used=zx+zw*2.0+sw+zgap*2.0
   ;; A readable filename/status cell sits beside the group on desktop, or
   ;; gets its own short row rather than squeezing/clipping the controls.
   mut f64 title_x=pad+used+10.0*z
   mut f64 title_w=available-used-10.0*z
   mut f64 title_h=row
   if title_w<160.0*z {
      cy+=step
      title_x=pad
      title_w=available
      title_h=20.0*z
   }
   def list caption=[title_x,cy,title_w,title_h]
   def f64 bottom=float(int(cy+title_h+pad+0.999))
   {"close":close_rect,"effects":fx_rect,"format":mode_rect,"extras":extra_rects,
      "fit":fit_rect,"out":out_rect,"status":status,"in":in_rect,"caption":caption,
      "top":top,"bottom":bottom,"height":bottom-top}
}

fn header_button(str id,str icon,str label,str fallback,str tip,list rect,bool selected=false,bool enabled=true) bool {
   "SVG-backed control with a visible text fallback and a stable accessible name."
   def sprite=icon=="" ? -1 : icons.icon_sprite(icon,32)
   gui.begin_disabled(!enabled)
   mut bool hit=false
   if is_dict(sprite) && int(sprite.get("tex",-1))>0 {
      hit=gui.icon_button_at(id,sprite,label,rect,selected,{},tip)
   } else { hit=gui.button_at(id,fallback,rect,nil,selected,selected,false,tip) }
   gui.end_disabled()
   gui.tooltip(tip)
   enabled && hit
}

fn zoom_factor(dict p) f64 {
   def f64 zoom=float(p.get("zoom",1.0))
   if is_nan(zoom) || is_inf(zoom) { return 1.0 }
   min(4.0,max(0.125,zoom))
}

fn zoom_readout(dict p) str {
   to_str(int(zoom_factor(p)*100.0+0.5))+"% of fit"
}

fn zoom_toolbar(dict p,dict header) {
   def f64 before=zoom_factor(p)
   def list fit_rect=header["fit"]
   def bool icon_fit=float(fit_rect[2])>=68.0*gui.scale()
   if header_button("fit",icon_fit ? "asset_fit" : "","Fit","Fit","Fit image to available preview",fit_rect,before==1.0) {
      p["zoom"]=1.0
   }
   if header_button("smaller","zoom_out","","−","Zoom out (relative to fit)",header["out"],false,before>0.125) {
      p["zoom"]=max(0.125,before*0.75)
   }
   if header_button("larger","zoom_in","","+","Zoom in (relative to fit)",header["in"],false,before<4.0) {
      p["zoom"]=min(4.0,before/0.75)
   }
   def list r=header["status"]
   gui.paint_rounded_rect(float(r[0]),float(r[1]),float(r[2]),float(r[3]),4.0*gui.scale(),gui.theme_color("panel"))
   gui.paint_centered_text(r,zoom_readout(p),gui.theme_color("text"),true)
}

fn _layout(f64 w,f64 y,f64 h) dict {
   def z=gui.scale()
   def f64 width=max(0.0,gui._snap(w))
   def f64 top=gui._snap(y)
   def f64 height=max(0.0,gui._snap(y+h)-top)
   if !_panel { return {"room":width,"height":height,"panel":[]} }
   if width>=620.0*z {
      def f64 pw=min(width,gui._snap(304.0*z))
      return {"room":width-pw,"height":height,"panel":[width-pw,top,pw,height]}
   }
   ;; A narrow image inspector docks below the preview rather than covering
   ;; the image with a floating right-hand panel.
   def f64 ph=gui._snap(min(300.0*z,height*0.43))
   {"room":width,"height":height-ph,"panel":[0.0,top+height-ph,width,ph]}
}

fn view_geometry(dict p,f64 w,f64 bottom,f64 top) dict {
   "The image and effects panel share the exact same available viewport."
   def area=_layout(w,top,max(0.0,bottom-top))
   def room=float(area.get("room",w))
   def available=float(area.get("height",bottom-top))
   if available<1.0 || room<1.0 { return {} }
   def dict item=p.get("result",{})
   def f64 iw=_scene ? room : float(item.get("width",0))
   def f64 ih=_scene ? available : float(item.get("height",0))
   if iw<=0.0 || ih<=0.0 || is_nan(iw) || is_nan(ih) || is_inf(iw) || is_inf(ih) { return {} }
   def f64 fit=min(room/iw,available/ih)
   def f64 zoom=zoom_factor(p)*fit
   def f64 rw=max(1.0,float(int(iw*zoom+0.5)))
   def f64 rh=max(1.0,float(int(ih*zoom+0.5)))
   def x = float(int((room - rw) * 0.5))
   def y = float(int(top + (available - rh) * 0.5))
   {"rect":[x,y,rw,rh],"clip":[max(x,0.0),max(y,top),min(rw,room),min(rh,available)],
      "viewport":[0.0,top,room,available],"panel":area.get("panel",[]),"fit":fit,"pixel_scale":zoom}
}

fn backdrop(dict p, f64 w, f64 h, f64 top,f64 bottom=-1.0) {
   def t = gfx.get_time()
   def tex = int(p.get("texture", -1))
   def dict geo=view_geometry(p,w,bottom<0.0 ? h : bottom,top)
   if geo.len==0 { return }
   def list r=geo["rect"]
   def list clip=geo["clip"]
   def f64 x=float(r[0]),y=float(r[1]),rw=float(r[2]),rh=float(r[3])
   if !gfx.scissor_push(float(clip[0]),float(clip[1]),float(clip[2]),float(clip[3])) { return }
   gfx.set_ortho_2d(-x, w - x, h - y, -y)
   if _scene { scene(rw, rh, t) }
   elif tex > 0 { gfx.draw_rect_tex(0.0, 0.0, rw, rh, tex, 1.0, 1.0, 1.0, 1.0) }
   if !p.get("original", false) { fx.apply(rw, rh, t) }
   gfx.scissor_pop()
   gfx.set_ortho_2d(0.0, w, h, 0.0)
}

fn controls(dict p, f64 y, f64 w, f64 h) any {
   if !_panel { return 0 }
   def scale=gui.scale()
   def rect=_layout(w,y,h).get("panel",[])
   if rect.len!=4 || float(rect[3])<=1.0 { return 0 }
   if !gui.window_visible("fx_panel") { gui.show_window("fx_panel", true) }
   gui.apply_window_rect("fx_panel", rect)
   if !gui.begin_window("fx_panel", "", float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]), {"pinned":true, "titlebar":false, "movable":false, "resizable":false, "closable":false}) { return 0 }
   gui.text("Image effects")
   gui.text_colored("1–8 toggle   0 off   Tab hide", "text_dim")
   gui.layout_row([0.0, 0.0])
   if gui.button("off", "Turn off all") { fx.disable_all() p["original"] = false }
   if gui.button("compare", p.get("original", false) ? "Show edits" : "Original") {
      p["original"] = !p.get("original", false)
   }
   gui.tooltip("Compare with the unmodified image without losing the settings")
   gui.separator()
   ;; Bound to a typed local: `.len` read straight off the imported list
   ;; global is wrong on --native-only (etc/docs/learn/quirks.md, open representation defects).
   def list effects = fx.EFFECTS
   def titles = ["Tint", "Glow", "Invert", "Fade", "Grain", "Scanlines", "Vignette", "Letterbox"]
   gui.begin_scroll_area("effect_list", 0.0, max(50.0, gui.remaining_h() - 34.0 * scale))
   mut int i = 0
   while i < effects.len {
      def str name = to_str(effects.get(i, ""))
      gui.push_id("e" + to_str(i))
      def bool was = fx.enabled(name)
      gui.spacer_px(6.0 * scale)
      gui.layout_row([0.0])
      def bool on = gui.toggle("on", to_str(i + 1) + "   " + titles[i], was)
      if on != was { fx.enable(name, on) p["original"] = false }
      if on {
         mut f64 lo = 0.0
         mut f64 hi = 1.0
         if name == "letterbox" {
            lo = 1.2
            hi = 3.0
         }
         def f64 cur = fx.amount(name)
         def f64 next = gui.slider_float("amt", "amount", cur, lo, hi, 0.0)
         if next != cur { fx.set_amount(name, next) p["original"] = false }
         if name == "tint" || name == "glow" || name == "fade" {
            def c = fx.effect_color(name)
            def r = gui.slider_float("r", "Red", c[0], 0.0, 1.0)
            def g = gui.slider_float("g", "Green", c[1], 0.0, 1.0)
            def b = gui.slider_float("b", "Blue", c[2], 0.0, 1.0)
            if r != c[0] || g != c[1] || b != c[2] {
               fx.set_effect_color(name, r, g, b)
               p["original"] = false
            }
         }
      }
      gui.pop_id()
      i += 1
   }
   gui.end_scroll_area()
   gui.separator()
   gui.text_colored(p.get("original", false) ? "Original image" : to_str(fx.last_passes()) + (fx.last_passes() == 1 ? " pass" : " passes") + "   /   " + gfx.get_active_backend_name(), "text_dim")
   gui.end_window()
   0
}

fn effect_key(int k) any {
   def list effects = fx.EFFECTS
   if k >= keyc.KEY_1 && k <= keyc.KEY_8 { fx.toggle(to_str(effects.get(k - keyc.KEY_1, ""))) }
   if k == keyc.KEY_0 { fx.disable_all() }
   if k == keyc.KEY_TAB { _panel = !_panel }
   0
}
