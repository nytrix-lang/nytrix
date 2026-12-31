;; Reusable RGBA8/texture inspector. No file decoding or renderer readback.
;; Inspired by the interaction features of imgInspect, imgui_tex_inspect and
;; imgui_zoomable_image; the geometry and raster implementation are native.
;;
;; Source: {width:int,height:int,tex:int,pixels:bytes|str|ptr,stride:int,
;;          byte_count:int}. tex and pixels are optional, caller-owned.
;; CPU pixels are top-left, straight RGBA8; stride defaults to width*4.
;; A raw pointer requires its actual byte_count and must remain valid during
;; draw/sample. GPU texture and CPU bytes must describe the same image;
;; callers should use nearest filtering for pixel inspection.
;; A GPU-only source displays the texture and coordinates, but no RGBA or
;; channel filters: there is no portable arbitrary-texture readback here.
;; CPU-only / single-channel previews use a bounded nearest-sampled raster.
;; No source pointer is retained by draw; the caller owns its lifetime.
;; Use a distinct state for each inspector; reset it when changing images.
module core.os.render.viewer.interface.toolkit.texture(create,geometry,fit,actual,zoom_at,pan,texel,sample,has_pixels,draw,prepare_demo,draw_demo,cleanup_demo)
use core
use core.math (min,max,clamp,abs,pow,ceil)
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons

fn create() dict {
   {"fit":true,"scale":1.0,"pan_x":0.0,"pan_y":0.0,"grid":true,"channel":0,"zoom_readout":"—",
      "selected":[],"hover":[],"rgba":[],"selected_rgba":[],"press":-1,"hold":false,"dragged":false}
}

fn _dimensions(int iw,int ih) bool { iw>0 && ih>0 && iw<=32768 && ih<=32768 }

fn _valid_geometry(int iw,int ih,list viewport) bool {
   _dimensions(iw,ih) && viewport.len>=4 && float(viewport[2])>0.0 && float(viewport[3])>0.0
}

fn _limit(f64 v,f64 fitted) f64 {
   clamp(v,min(0.0625,fitted*0.25),max(64.0,fitted*4.0))
}

fn geometry(dict state,int iw,int ih,list viewport) dict {
   "Map source pixels to screen; visible and UV rectangles use half-open edges."
   if !_valid_geometry(iw,ih,viewport) {
      return {"fit":1.0,"scale":1.0,"rect":[0.0,0.0,0.0,0.0],"visible":[0.0,0.0,0.0,0.0],
         "uv":[0.0,0.0,0.0,0.0],"pan_x":0.0,"pan_y":0.0}
   }
   def f64 x=float(viewport[0]),y=float(viewport[1]),w=float(viewport[2]),h=float(viewport[3])
   def f64 fitted=min(w/float(iw),h/float(ih))
   def f64 z=bool(state.get("fit",true)) ? fitted : _limit(float(state.get("scale",1.0)),fitted)
   def f64 rw=float(iw)*z,rh=float(ih)*z
   def f64 dx=max(0.0,(rw-w)*0.5),dy=max(0.0,(rh-h)*0.5)
   def f64 px=clamp(float(state.get("pan_x",0.0)),-dx,dx)
   def f64 py=clamp(float(state.get("pan_y",0.0)),-dy,dy)
   def f64 rx=x+(w-rw)*0.5+px,ry=y+(h-rh)*0.5+py
   def f64 l=max(x,rx),t=max(y,ry),r=min(x+w,rx+rw),b=min(y+h,ry+rh)
   {"fit":fitted,"scale":z,"rect":[rx,ry,rw,rh],"visible":[l,t,max(0.0,r-l),max(0.0,b-t)],
      "uv":[clamp((l-rx)/rw,0.0,1.0),clamp((t-ry)/rh,0.0,1.0),clamp((r-rx)/rw,0.0,1.0),clamp((b-ry)/rh,0.0,1.0)],
      "pan_x":px,"pan_y":py}
}

fn _settle(dict state,dict geo) {
   state["pan_x"]=geo["pan_x"]
   state["pan_y"]=geo["pan_y"]
}

fn fit(dict state) {
   state["fit"]=true
   state["scale"]=1.0
   state["pan_x"]=0.0
   state["pan_y"]=0.0
}

fn actual(dict state) {
   fit(state)
   state["fit"]=false
}

fn zoom_at(dict state,int iw,int ih,list viewport,f64 factor,f64 x,f64 y) {
   "Scale by a positive factor around a screen point, except where pan is clamped."
   if !_valid_geometry(iw,ih,viewport) || !(factor>0.0) { return }
   def dict old=geometry(state,iw,ih,viewport)
   def f64 z=float(old["scale"])
   def f64 next=_limit(z*clamp(factor,0.0625,16.0),float(old["fit"]))
   def f64 cx=float(viewport[0])+float(viewport[2])*0.5
   def f64 cy=float(viewport[1])+float(viewport[3])*0.5
   state["fit"]=false
   state["scale"]=next
   state["pan_x"]=(float(old["pan_x"])+cx-x)*next/z+x-cx
   state["pan_y"]=(float(old["pan_y"])+cy-y)*next/z+y-cy
   _settle(state,geometry(state,iw,ih,viewport))
}

fn pan(dict state,int iw,int ih,list viewport,f64 dx,f64 dy) {
   def dict old=geometry(state,iw,ih,viewport)
   state["pan_x"]=float(old["pan_x"])+dx
   state["pan_y"]=float(old["pan_y"])+dy
   _settle(state,geometry(state,iw,ih,viewport))
}

fn _inside(list rect,f64 x,f64 y) bool {
   rect.len>=4 && x>=float(rect[0]) && y>=float(rect[1]) &&
   x<float(rect[0])+float(rect[2]) && y<float(rect[1])+float(rect[3])
}

fn texel(dict geo,int iw,int ih,f64 x,f64 y) list {
   "Return [column,row] in the visible image or [] for the letterbox/outside."
   if !_dimensions(iw,ih) || !_inside(geo["visible"],x,y) { return [] }
   def list rect=geo["rect"]
   def f64 z=float(geo["scale"])
   def int col=min(iw-1,max(0,int((x-float(rect[0]))/z)))
   def int row=min(ih-1,max(0,int((y-float(rect[1]))/z)))
   [col,row]
}

fn _stride(dict source) int { int(source.get("stride",int(source.get("width",0))*4)) }

fn has_pixels(dict source) bool {
   def int w=int(source.get("width",0)),h=int(source.get("height",0))
   if !_dimensions(w,h) { return false }
   def int stride=_stride(source)
   if stride<w*4 || stride>1073741824 { return false }
   def int required=(h-1)*stride+w*4
   def any data=source.get("pixels",0)
   if is_bytes(data) || is_str(data) { return int(data.len)>=required }
   ;; The caller must guarantee this raw pointer's actual allocation size.
   is_ptr(data) && !is_dict(data) && !is_list(data) && int(source.get("byte_count",0))>=required
}

fn _word(ptr data,int stride,int x,int y) int {
   ;; load8 works for an unaligned padded stride too.
   def int off=y*stride+x*4
   int(load8(data,off)) | (int(load8(data,off+1))<<8) | (int(load8(data,off+2))<<16) | (int(load8(data,off+3))<<24)
}

fn sample(dict source,int x,int y) list {
   "Exact source RGBA8 bytes; [] means unavailable or outside bounds."
   if x<0 || y<0 || x>=int(source.get("width",0)) || y>=int(source.get("height",0)) || !has_pixels(source) { return [] }
   def ptr data=__ffi_untag_ptr(source["pixels"])
   if !data { return [] }
   def int c=_word(data,_stride(source),x,y)
   [c&255,(c>>8)&255,(c>>16)&255,(c>>24)&255]
}

fn _background(f64 x,f64 y) int {
   (int(x/12.0)+int(y/12.0))%2==0 ? 74 : 47
}

fn _gray(int v) int { 0xff000000|(v*0x010101) }

fn _checker(list rect) {
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def f64 edge=max(12.0,max(w,h)/96.0)
   mut f64 dy=0.0
   mut int row=0
   while dy<h {
      mut f64 dx=0.0
      mut int col=0
      while dx<w {
         gui.paint_rect(x+dx,y+dy,min(edge,w-dx),min(edge,h-dy),_gray((row+col)%2==0 ? 74 : 47))
         dx+=edge col+=1
      }
      dy+=edge row+=1
   }
}

fn _display_word(int c,int channel,int bg) int {
   def int a=(c>>24)&255
   if channel==1 { return c|0xff000000 }
   if channel>=2 && channel<=5 { return _gray((c>>((channel-2)*8))&255) }
   ;; Straight alpha over a checker, explicit for the mock backend.
   def int r=((c&255)*a+bg*(255-a)+127)/255
   def int g=(((c>>8)&255)*a+bg*(255-a)+127)/255
   def int b=(((c>>16)&255)*a+bg*(255-a)+127)/255
   0xff000000 | r | (g<<8) | (b<<16)
}

fn _paint_samples(dict source,dict geo,int channel) int {
   ;; Traverse visible source cells, aligned to the source pixel grid. At
   ;; extreme zoom-out cap the work to ~128 cells per axis. The status shows
   ;; when this approximation is used; hover remains an exact source sample.
   def ptr data=__ffi_untag_ptr(source["pixels"])
   if !data { return 0 }
   def int iw=int(source["width"]),ih=int(source["height"]),stride=_stride(source)
   def list vis=geo["visible"],rect=geo["rect"]
   def f64 z=float(geo["scale"]),rx=float(rect[0]),ry=float(rect[1])
   def f64 left=float(vis[0]),top=float(vis[1]),right=left+float(vis[2]),bottom=top+float(vis[3])
   def int x0=max(0,int((left-rx)/z)),y0=max(0,int((top-ry)/z))
   def int x1=min(iw,int(ceil((right-rx)/z))),y1=min(ih,int(ceil((bottom-ry)/z)))
   def int step=max(1,int(ceil(float(max(x1-x0,y1-y0))/128.0)))
   mut int sy=y0
   while sy<y1 {
      def int ey=min(y1,sy+step)
      def f64 py=max(top,ry+float(sy)*z),qy=min(bottom,ry+float(ey)*z)
      mut int sx=x0
      while sx<x1 {
         def int ex=min(x1,sx+step)
         def f64 px=max(left,rx+float(sx)*z),qx=min(right,rx+float(ex)*z)
         def int color=_display_word(_word(data,stride,sx+(ex-sx-1)/2,sy+(ey-sy-1)/2),channel,_background(px-left,py-top))
         gui.paint_rect(px,py,qx-px,qy-py,color)
         sx=ex
      }
      sy=ey
   }
   step
}

fn _grid(dict geo,int iw,int ih) {
   def f64 z=float(geo["scale"])
   if z<10.0 { return }
   def list rect=geo["rect"],vis=geo["visible"]
   def f64 x=float(rect[0]),y=float(rect[1])
   def f64 l=float(vis[0]),t=float(vis[1]),w=float(vis[2]),h=float(vis[3])
   def int first_x=max(1,int(ceil((l-x)/z))),first_y=max(1,int(ceil((t-y)/z)))
   mut int i=first_x
   while i<iw && x+float(i)*z<l+w && i-first_x<512 {
      gui.paint_rect(x+float(i)*z,t,1.0,h,0x90404040)
      i+=1
   }
   i=first_y
   while i<ih && y+float(i)*z<t+h && i-first_y<512 {
      gui.paint_rect(l,y+float(i)*z,w,1.0,0x90404040)
      i+=1
   }
}

fn _mark(dict geo,list xy,int ink) {
   if xy.len!=2 { return }
   def list rect=geo["rect"]
   def f64 z=float(geo["scale"])
   def f64 x=float(rect[0])+float(xy[0])*z,y=float(rect[1])+float(xy[1])*z
   ;; A subpixel sample still gets a visible selection indicator.
   def f64 edge=max(3.0,z)
   gui.paint_rect(x,y,edge,1.0,ink)
   gui.paint_rect(x,y+edge-1.0,edge,1.0,ink)
   gui.paint_rect(x,y,1.0,edge,ink)
   gui.paint_rect(x+edge-1.0,y,1.0,edge,ink)
}

fn _rgba_text(list values) str {
   if values.len!=4 { return "RGBA unavailable" }
   "R "+to_str(values[0])+"   G "+to_str(values[1])+"   B "+to_str(values[2])+"   A "+to_str(values[3])
}

fn _coord_text(list xy) str {
   xy.len==2 ? "("+to_str(xy[0])+", "+to_str(xy[1])+")" : "—"
}

fn _pixel_info(dict source,list xy) list {
   if xy.len!=2 { return [] }
   sample(source,int(xy[0]),int(xy[1]))
}

fn _control(str id,str glyph,str label,str fallback,str name,list rect,bool selected=false,bool toggle=false) bool {
   ;; Use the toolkit's native focus, hover, press and accessibility path for
   ;; every button, including the text-only 1:1 control and CPU fallback.
   def int edge=icons.sprite_pixels(18.0,gui.scale())
   def any sprite=glyph!="" && gui._current_clip_intersects(rect) ? icons.icon_sprite(glyph,edge) : -1
   def bool has_icon=gui._tex_ref_id(sprite)>=0
   def bool clicked=gui.icon_button_at(id,sprite,has_icon ? label : "",rect,selected,nil,name,toggle)
   if !has_icon && gui._current_clip_intersects(rect) {
      gui.paint_centered_text(rect,fallback,gui.theme_color_u32(selected ? "text" : "text_dim"),true)
   }
   _=gui.tooltip(name)
   clicked
}

fn _group(list rect) {
   if gui._current_clip_intersects(rect) {
      gui.paint_rounded_rect(float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),4.0*gui.scale(),gui.theme_color("surface"))
   }
}

fn _zoom_group(f64 width,f64 h,f64 target,f64 gap) dict {
   def list r=gui._layout_rect(width,h)
   _group(r)
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),hh=float(r[3])
   def f64 button=min(target,max(1.0,(w-gap*2.0)*0.27))
   def list value=[x+button+gap,y,max(1.0,w-button*2.0-gap*2.0),hh]
   mut str action=""
   if _control("out","zoom_out","","−","Zoom out",[x,y,button,hh]) { action="out" }
   if _control("in","zoom_in","","+","Zoom in",[x+w-button,y,button,hh]) { action="in" }
   {"action":action,"value":value}
}

fn _view_group(dict state,f64 width,f64 h,f64 fit_w,f64 actual_w,f64 grid_w,f64 gap,bool fit_label,bool grid_label) str {
   def list r=gui._layout_rect(width,h)
   _group(r)
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),hh=float(r[3])
   ;; A narrow host shrinks the labels first, keeping the three controls
   ;; adjacent and within the group's solved rectangle.
   def f64 ratio=min(1.0,max(1.0,w-gap*2.0)/(fit_w+actual_w+grid_w))
   def f64 fw=max(1.0,fit_w*ratio)
   def f64 aw=max(1.0,actual_w*ratio)
   def f64 gw=max(1.0,w-fw-aw-gap*2.0)
   def bool fitted=bool(state.get("fit",true))
   def bool actual_size=!fitted && abs(float(state.get("scale",1.0))-1.0)<0.001
   mut str action=""
   if _control("fit","frame_selection",fit_label ? "Fit" : "","Fit","Fit image",[x,y,fw,hh],fitted) { action="fit" }
   if _control("actual","","","1:1","Actual size (1:1)",[x+fw+gap,y,aw,hh],actual_size) { action="actual" }
   if _control("grid","layout_grid",grid_label ? "Grid" : "",grid_label ? "Grid" : "#","Pixel grid (visible at 10× zoom)",[x+fw+aw+gap*2.0,y,gw,hh],bool(state.get("grid",true)),true) { action="grid" }
   action
}

fn _channel_group(dict state,bool readable,f64 width,f64 h,bool compact) {
   if !readable {
      state["channel"]=0
      gui.begin_disabled()
   }
   if compact {
      def list r=gui._layout_rect(width,h)
      state["channel"]=gui._combo_box_at("channel_compact","",["RGBA","RGB","Red","Green","Blue","Alpha"],int(state.get("channel",0)),r,6,nil)
      _=gui.tooltip(readable ? "Channel view" : "Channel views require source pixels")
   } else {
      state["channel"]=gui.tab_strip("channel",["RGBA","RGB","R","G","B","A"],int(state.get("channel",0)),width,h)
   }
   if !readable { gui.end_disabled() state["channel"]=0 }
}

fn _toolbar(dict state,bool readable) dict {
   def f64 available=max(1.0,gui.remaining_w())
   def f64 unit=gui.scale(),h=float(int(30.0*unit+0.5)),gap=max(1.0,float(int(2.0*unit+0.5)))
   if available<64.0*unit {
      gui.text_colored("Enlarge panel","text_dim")
      return {"action":"","value":[]}
   }
   def f64 group_gap=8.0*unit,target=32.0*unit
   def f64 zoom_w=min(available,target*2.0+84.0*unit+gap*2.0)
   def int font=gui._font_small_id()
   def f64 caption_pad=18.0*unit+gui._item_pad_x()*2.0+gui._tiny_gap()+4.0*unit
   def f64 fit_w=max(62.0*unit,gui._text_fit_width(font,"Fit")+caption_pad)
   def f64 grid_w=max(70.0*unit,gui._text_fit_width(font,"Grid")+caption_pad)
   def f64 actual_w=max(42.0*unit,gui._text_fit_width(font,"1:1")+12.0*unit)
   def f64 base_view=target*2.0+actual_w+gap*2.0
   ;; Keep zoom and view controls together whenever their compact targets
   ;; fit. Restore the Fit caption first, then Grid, without reflowing a
   ;; whole group just to show one extra word.
   def bool share=zoom_w+group_gap+base_view<=available
   def f64 budget=share ? available-zoom_w-group_gap : available
   def bool fit_label=base_view+fit_w-target<=budget
   def f64 fw=fit_label ? fit_w : target
   def bool grid_label=fw+actual_w+grid_w+gap*2.0<=budget
   def f64 gw=grid_label ? grid_w : target
   def f64 view_w=min(budget,fw+actual_w+gw+gap*2.0)
   def bool compact=available<260.0*unit
   def f64 left=available-zoom_w-view_w-group_gap*2.0
   def bool inline_channels=share && !compact && left>=260.0*unit
   def f64 channel_w=min(360.0*unit,inline_channels ? left : available)
   if inline_channels { _=gui.layout_row([zoom_w,view_w,channel_w],group_gap) }
   elif share { _=gui.layout_row([zoom_w,view_w],group_gap) }
   def dict zoom=_zoom_group(zoom_w,h,target,gap)
   def str view=_view_group(state,view_w,h,fw,actual_w,gw,gap,fit_label,grid_label)
   _channel_group(state,readable,channel_w,h,compact)
   gui.finish_layout_row()
   {"action":view!="" ? view : zoom["action"],"value":zoom["value"]}
}

fn _zoom_readout(dict state,list rect,f64 scale,bool valid) {
   ;; The final viewport is known only after layout and input. Paint and
   ;; expose its *actual* scale now, so Fit, wheel, +/- and resize have no
   ;; one-frame lag or cached magnification masquerading as pixel scale.
   def f64 pct=scale*100.0
   def int decimals=pct<0.1 ? 3 : pct<10.0 ? 2 : pct<100.0 ? 1 : 0
   def str label=valid ? str.to_fixed(pct,decimals)+"%" : "—"
   state["zoom_readout"]=label
   if rect.len<4 || !gui._current_clip_intersects(rect) { return }
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def f64 inset=min(2.0*gui.scale(),min(w,h)*0.25)
   gui.paint_rounded_rect(x,y+inset,w,h-inset*2.0,3.0*gui.scale(),gui.theme_color("bg_canvas"))
   gui.paint_centered_text(rect,label,gui.theme_color_u32("text"),true,true)
   ;; Status is noninteractive, with an explicit name/value for screen
   ;; readers; preserve the canvas's pointer handling by recording it last.
   _=gui._a11y_store([gui._wid("zoom_readout"),gui._current_window_id_cache,"status","Zoom",label,rect,0,nil])
}

fn _input(dict state,dict source,list viewport,int iw,int ih,str action) {
   if action=="fit" { fit(state) }
   elif action=="actual" { actual(state) }
   elif action=="grid" { state["grid"]=!bool(state.get("grid",true)) }
   elif action=="in" || action=="out" {
      zoom_at(state,iw,ih,viewport,action=="in" ? 1.25 : 0.8,float(viewport[0])+float(viewport[2])*0.5,float(viewport[1])+float(viewport[3])*0.5)
   }
   def list mouse=gui.mouse_xy()
   def f64 mx=float(mouse[0]),my=float(mouse[1])
   def bool hovered=gui.item_hovered() && !gui.any_popup_open()
   def int press=gui.mouse_press_seq()
   if hovered && !bool(state.get("hold",false)) {
      def f64 wheel=float(gui.mouse_scroll_delta().get(1,0.0))
      if abs(wheel)>0.0001 { zoom_at(state,iw,ih,viewport,pow(1.25,clamp(wheel,-8.0,8.0)),mx,my) }
   }
   if gui.mouse_down() && press!=int(state.get("press",-1)) {
      state["press"]=press
      def list at=gui.mouse_press_xy()
      state["hold"]=hovered && _inside(viewport,float(at[0]),float(at[1])) && gui.active_id()==""
      state["dragged"]=false
      state["start_x"]=float(at[0]) state["start_y"]=float(at[1])
      state["mouse_x"]=float(at[0]) state["mouse_y"]=float(at[1])
   }
   if bool(state.get("hold",false)) {
      if gui.mouse_down() {
         def f64 ox=float(state.get("mouse_x",mx)),oy=float(state.get("mouse_y",my))
         if bool(state.get("dragged",false)) || abs(mx-float(state["start_x"]))+abs(my-float(state["start_y"]))>=4.0*gui.scale() {
            state["dragged"]=true
            pan(state,iw,ih,viewport,mx-ox,my-oy)
            state["mouse_x"]=mx state["mouse_y"]=my
         }
      } else {
         if hovered && !bool(state.get("dragged",false)) && abs(mx-float(state["start_x"]))+abs(my-float(state["start_y"]))<4.0*gui.scale() {
            state["selected"]=texel(geometry(state,iw,ih,viewport),iw,ih,mx,my)
         }
         state["hold"]=false
      }
   }
   def dict geo=geometry(state,iw,ih,viewport)
   _settle(state,geo)
   state["viewport"]=viewport
   state["geometry"]=geo
   state["hover"]=hovered ? texel(geo,iw,ih,mx,my) : []
   state["rgba"]=_pixel_info(source,state["hover"])
   state["selected_rgba"]=_pixel_info(source,state.get("selected",[]))
}

fn _clear_canvas(dict state) {
   state["hover"]=[] state["rgba"]=[] state["hold"]=false
   state["viewport"]=[] state["geometry"]={}
   state["texture_drawn"]=false state["sample_step"]=0
   state["zoom_readout"]="—"
}

fn _status_lines(f64 width,int iw,int ih) int {
   ;; Use the longest possible sample labels for this image, not the
   ;; current hover value: wrapping must never move the zoomed viewport.
   def int font=gui._font_body()
   def str rgba="R 255   G 255   B 255   A 255"
   def str coord="Selected ("+to_str(iw-1)+", "+to_str(ih-1)+")    "
   def str detail=to_str(iw)+" x "+to_str(ih)+"   •   Sampled CPU"
   if gui._text_fit_width(font,rgba)>width || width<245.0*gui.scale() { return 8 }
   if gui._text_fit_width(font,coord+rgba)>width || gui._text_fit_width(font,detail)>width || width<365.0*gui.scale() { return 6 }
   3
}

fn _status_pixel(str name,list xy,list rgba,int lines) {
   def str label=name+" "+_coord_text(xy)
   if lines==3 { gui.text(label+"    "+_rgba_text(rgba)) }
   elif lines==6 { gui.text(label) gui.text_colored(_rgba_text(rgba),"text_dim") }
   else {
      gui.text(label)
      if rgba.len==4 {
         gui.text_colored("R "+to_str(rgba[0])+"   G "+to_str(rgba[1]),"text_dim")
         gui.text_colored("B "+to_str(rgba[2])+"   A "+to_str(rgba[3]),"text_dim")
      } else {
         gui.text_colored("RGBA unavailable","text_dim")
         gui.spacer_px(gui.text_line_height()+gui.layout_gap())
      }
   }
}

fn draw(any id,dict state,dict source,f64 height=0.0,f64 min_height=0.0,f64 tail=0.0) {
   "Draw within an existing GUI window. Height=0 fills available body. A positive min_height permits overflow in a scrollable host; tail reserves space for following controls. Borrowed source valid for this frame; no GPU readback."
   gui.push_id(id)
   defer { gui.pop_id() }
   def int iw=int(source.get("width",0)),ih=int(source.get("height",0))
   if !_dimensions(iw,ih) {
      _clear_canvas(state)
      state["selected"]=[] state["selected_rgba"]=[]
      gui.text_colored("No valid image source","text_dim")
      return
   }
   if int(state.get("width",0))!=iw || int(state.get("height",0))!=ih {
      state["width"]=iw state["height"]=ih
      fit(state)
      state["selected"]=[] state["hold"]=false
   }
   def bool readable=has_pixels(source)
   def dict toolbar=_toolbar(state,readable)
   def int lines=_status_lines(gui.remaining_w(),iw,ih)
   def f64 reserve=(gui.text_line_height()+gui.layout_gap())*float(lines)+6.0*gui.scale()+max(0.0,tail)
   def f64 room=gui.remaining_h(reserve)
   def f64 h=max(min_height,height>0.0 ? min(height,room) : room)
   if h<16.0 || gui.remaining_w()<16.0 {
      _clear_canvas(state)
      _zoom_readout(state,toolbar["value"],1.0,false)
      gui.text_colored("Enlarge panel to inspect","text_dim")
      return
   }
   gui.spacer_px(h)
   def list viewport=gui.last_item_rect()
   _=gui.register_wheel_region(viewport)
   _input(state,source,viewport,iw,ih,to_str(toolbar["action"]))
   def dict geo=state["geometry"]
   _zoom_readout(state,toolbar["value"],float(geo["scale"]),true)
   def list vis=geo["visible"]
   def int tex=int(source.get("tex",-1)),channel=int(state.get("channel",0))
   def list size=gfx.texture_size(tex)
   ;; Mock textures can have valid-looking IDs and dimensions while their
   ;; handles contain no rasterized GPU pixels. Prefer an authored CPU sample
   ;; when that backend is active, including for externally supplied sources.
   def bool textured=gfx.get_active_backend()!=gfx.BACKEND_MOCK &&
   tex>0 && int(size[0])==iw && int(size[1])==ih && channel==0
   mut int sampled=0
   def bool visible=gui._current_clip_intersects(viewport)
   if visible {
      gui.push_clip_rect(viewport)
      gui.paint_rect(float(viewport[0]),float(viewport[1]),float(viewport[2]),float(viewport[3]),gui.theme_color("bg_canvas"))
      if textured {
         _checker(vis)
         _=gui.draw_flex_commands([{"type":"image","rect":vis,"data":{"image":{"tex":tex,"uv":geo["uv"]},"tint":[255,255,255,255]}}],0.0,0.0)
      } elif readable { sampled=_paint_samples(source,geo,channel) }
      else { gui.paint_text(float(viewport[0])+10.0,float(viewport[1])+10.0,"Texture unavailable",gui.theme_color("text_dim")) }
      if textured || readable {
         gui.push_clip_rect(vis)
         if bool(state.get("grid",true)) { _grid(geo,iw,ih) }
         _mark(geo,state.get("hover",[]),0xffffffff)
         _mark(geo,state.get("selected",[]),gui.theme_color_u32("accent"))
         gui.pop_clip_rect()
      }
      gui.pop_clip_rect()
   }
   state["texture_drawn"]=textured && visible
   state["sample_step"]=sampled
   def str dims=to_str(iw)+" x "+to_str(ih)
   def str route=textured ? "Texture" : sampled>1 ? "Sampled CPU" : sampled==1 ? "CPU pixels" : "Unavailable"
   if lines>3 { gui.text_colored(dims,"text_dim") gui.text_colored(route,"text_dim") }
   else { gui.text_colored(dims+"   •   "+route,"text_dim") }
   _status_pixel("Hover",state["hover"],state["rgba"],lines)
   _status_pixel("Selected",state.get("selected",[]),state["selected_rgba"],lines)
}

fn _demo_pixels(dict state) bool {
   if state.contains("demo_source") { return true }
   def int w=32,h=24
   def any pixels=bytes(w*h*4)
   def ptr data=__ffi_untag_ptr(pixels)
   if !data { return false }
   for y in range(h) {
      for x in range(w) {
         ;; Color ramps, a checker of alpha values and a crisp contrasting
         ;; center stripe make channels, pixel selection and zoom testable.
         def int r=x*255/(w-1),g=y*255/(h-1)
         def int b=((x/4+y/4)%2)==0 ? 224 : 36
         def int a=y<12 ? 255 : (x<16 ? 112 : 32+x*223/(w-1))
         def int c=(x==15 || x==16) ? (0xff000000|0x00e3e3e3) : (r|(g<<8)|(b<<16)|(a<<24))
         store32(data,c,(y*w+x)*4)
      }
   }
   state["demo_source"]={"width":w,"height":h,"pixels":pixels,"tex":-1}
   state["demo_upload_attempted"]=false
   true
}

fn prepare_demo(dict state) bool {
   "Prepare generated pixels and upload once on the render thread before begin_frame; mock and failed upload retain the real CPU source."
   if !_demo_pixels(state) { return false }
   if !bool(state.get("demo_upload_attempted",false)) {
      def dict source=state["demo_source"]
      state["demo_upload_attempted"]=true
      ;; The mock backend can return a positive texture ID without uploading
      ;; drawable pixels. Keep the CPU source for deterministic inspection;
      ;; otherwise draw() treats that ID as a real texture and skips sampling.
      if gfx.get_active_backend()!=gfx.BACKEND_MOCK {
         source["tex"]=gfx.texture_create_rgba(int(source["width"]),int(source["height"]),source["pixels"],37,0,33071,33071,false)
      }
   }
   true
}

fn draw_demo(dict state,f64 preferred_height=0.0) {
   "Draw generated pixels; call prepare_demo before begin_frame for a GPU texture. An unprepared first frame uses CPU pixels, never uploads during drawing. Release with cleanup_demo after submitting the last frame."
   if !_demo_pixels(state) { gui.text_colored("Unable to allocate sample pixels","warn") return }
   def int font=gui._font_body()
   def f64 width=gui.remaining_w()
   mut str line=""
   for raw in ["Wheel zoom","Drag pan","Click to select"] {
      def str part=to_str(raw)
      def str next=line=="" ? part : line+" · "+part
      if line!="" && gui._text_fit_width(font,next)>width {
         gui.text_colored(line,"text_dim")
         line=part
      } else { line=next }
   }
   if line!="" { gui.text_colored(line,"text_dim") }
   ;; A short, scrollable gallery still gets a real canvas and readable
   ;; controls; reserve the host's following Usage disclosure.
   def dict host=gui._current_window_state()
   def bool scrollable=bool(host.get("scrollable",false))
   def f64 fixed=preferred_height*gui.scale()
   draw("image_inspector",state,state["demo_source"],fixed,fixed>0.0 ? fixed : (scrollable ? 112.0*gui.scale() : 0.0),scrollable ? 38.0*gui.scale() : 0.0)
}

fn cleanup_demo(dict state) {
   "Idempotent. Call on render thread after end_frame and before renderer shutdown/backend change. Only demo resources are owned."
   if !state.contains("demo_source") { return }
   def dict source=state["demo_source"]
   def int tex=int(source.get("tex",-1))
   if tex>0 { _=gfx.texture_destroy(tex) }
   source["tex"]=-1
   state.remove("demo_source")
   state.remove("demo_upload_attempted")
   _clear_canvas(state)
   def dict fresh=create()
   for key in fresh.keys() { state[key]=fresh[key] }
   state["width"]=0 state["height"]=0
}
