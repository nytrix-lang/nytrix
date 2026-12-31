;; Native spinner toolkit. Procedural animation only; no external image,
;; animated texture, video, CSS runtime, or Dear ImGui dependency.
;; Adapted from https://github.com/dalerank/imspinner
;; Revision 8a4e32433f4bfde358db761aec345823c342121c.
;; Original formulas and keyframes are adapted to Ny command geometry,
;; bounded parameters, the native font and ordered GUI renderer. Caller-owned
;; optional state replaces upstream ImGui globals and pointer parameters.
;; The primary UI intentionally curates clean designs; the rest are opt-in.
;; The MIT License (MIT)
;;
;; Copyright (c) 2021-2022 Dalerank
;;
;; Permission is hereby granted, free of charge, to any person obtaining a copy
;; of this software and associated documentation files (the "Software"), to deal
;; in the Software without restriction, including without limitation the rights
;; to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
;; copies of the Software, and to permit persons to whom the Software is
;; furnished to do so, subject to the following conditions:
;;
;; The above copyright notice and this permission notice shall be included in all
;; copies or substantial portions of the Software.
;;
;; THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
;; IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
;; FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
;; AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
;; LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
;; OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
;; SOFTWARE.
module core.os.render.viewer.interface.toolkit.spinner(catalog,featured,groups,sample,draw,draw_demo)
use core
use core.math (min,max,clamp,round,abs)
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.spinners.catalog as styles
use core.os.render.viewer.interface.toolkit.spinners.model as model
use core.os.render.viewer.interface.toolkit.spinners.paint as sp
use core.os.render.viewer.interface.toolkit.spinners.painter as painter

fn catalog() list { "Implemented upstream names, groups, labels and parameter signatures." styles.entries() }

fn featured() list { "Curated set for ordinary application loading states." styles.featured() }

fn groups() list { styles.groups() }

fn sample(str name,f64 seconds,dict options=dict(0)) dict { model.sample(name,seconds,options) }

fn _copy(dict source) dict {
   def dict out=dict(source.len+8)
   for k in source.keys() { out[k]=source[k] }
   out
}

;; Use the already-owned CPU font atlas (no GPU readback, file IO, new
;; texture, or borrowed pointer stored in the spinner model). This is only
;; needed for the opt-in ASCII-points animation. Bound the number of dots
;; for high-DPI raster fonts; coverage is sampled from the actual glyph.
fn _glyph_pixels(dict font,str ch) list {
   def dict glyphs=font.get("glyphs",dict(0))
   def any glyph=glyphs.get(str.ord(ch),nil)
   if !is_dict(glyph) { return [] }
   def any bitmap=glyph.get("bitmap",nil)
   if !is_dict(bitmap) { return [] }
   def int w=int(bitmap.get("width",0)),h=int(bitmap.get("height",0))
   if w<=0 || h<=0 || w>4096 || h>4096 { return [] }
   def any atlas=bitmap.get("atlas",font.get("atlas",nil))
   if !is_dict(atlas) { return [] }
   def list uv=bitmap.get("uv",[])
   def ptr pixels=__ffi_untag_ptr(atlas.get("cpu_buf",0))
   def int aw=int(atlas.get("width",0)),ah=int(atlas.get("height",0))
   if uv.len<4 || !pixels || aw<=0 || ah<=0 { return [] }
   def int x=int(round(float(uv[0])*float(aw))),y=int(round(float(uv[1])*float(ah)))
   if x<0 || y<0 || x+w>aw || y+h>ah { return [] }
   def int cols=min(32,w),rows=min(32,h)
   mut list result=[]
   for j in range(rows) {
      mut list scan=[]
      def int py=y+min(h-1,int((float(j)+0.5)*float(h)/float(rows)))
      for i in range(cols) {
         def int px=x+min(w-1,int((float(i)+0.5)*float(w)/float(cols)))
         def f64 a=float(load8(pixels,(py*aw+px)*4+3)&255)/255.0
         scan=scan.append(a)
      }
      result=result.append(scan)
   }
   result
}

fn _font_options(dict o,list row,int font,f64 z,f64 seconds) {
   if int(row[2])!=7 && row[0]!="SpinnerAsciiSymbolPoints" && row[0]!="SpinnerSevenSegments" { return }
   if !o.contains("text") { o["text"]=row[0]=="SpinnerSevenSegments" ? "0123456789" : "Loading..." }
   def any raw=gfx._font_get(font)
   if !is_dict(raw) { return }
   def dict f=raw
   def f64 base=max(1.0,float(f.get("size",13.0*z)))
   o["font_size"]=sp.num(o,"font_size",base/z)
   o["line_ratio"]=max(0.25,gfx.font_line_height(font)/base)
   def str value=to_str(o["text"])
   if int(row[2])==7 {
      mut str metric_text=value
      if row[0]!="SpinnerTextTyping" && row[0]!="SpinnerTextReveal" && row[0]!="SpinnerTextWave" { metric_text=value+"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ#%?@*+-" }
      def list chars=sp.chars(metric_text)
      def dict metrics=dict(128)
      for raw_ch in chars {
         def str ch=to_str(raw_ch)
         if !metrics.contains(ch) {
            def list m=gui._measure_text_ui(font,ch)
            metrics[ch]=float(m.get(0,base*0.6))/base
         }
      }
      o["metrics"]=metrics
   } elif row[0]=="SpinnerAsciiSymbolPoints" && !o.contains("glyph_pixels") {
      def list chars=sp.chars(value)
      def dict coverage=dict(1)
      if chars.len>0 {
         def str ch=to_str(chars[int(sp.mod(seconds*sp.num(o,"speed",2.8),float(chars.len)))])
         _=gfx.font_prepare(font,ch)
         def list pixels=_glyph_pixels(f,ch)
         if pixels.len>0 { coverage[ch]=pixels }
      }
      o["glyph_pixels"]=coverage
   }
}

;; Monocraft has a 120-unit design grid in a 1440-unit vertical span.
;; Rasterize at multiples of 12 physical pixels and sample the atlas with
;; nearest-neighbor filtering; never rescale the ordinary body font to
;; approximate pixel lettering. The renderer owns the bounded size cache.
fn _pixel_text_font(f64 requested,f64 limit) int {
   def f64 capped=max(12.0,min(96.0,limit))
   def int largest=max(1,int(capped/12.0))
   def int steps=int(clamp(round(requested/12.0),1.0,float(largest)))
   gfx.font_load_first(["etc/assets/fonts/monocraft.ttf"],steps*12,gfx.FONT_FILTER_NEAREST,"Loading...ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789#%?@*+-")
}

@effects(all)
fn _draw_row(any id,list row,dict options,str label,f64 width,f64 height,bool card) bool {
   if row.len<6 { return false }
   def f64 z=gui.scale()
   def f64 radius=clamp(sp.num(options,"radius",18.0),2.0,128.0)
   def bool motion=sp.flag(options,"motion",true)
   def bool caption=sp.flag(options,"caption",label!="" || card)
   def str title=label!="" ? label : to_str(row[3])
   def f64 cap=caption ? gui.text_line_height()+6.0*z : 0.0
   def f64 wanted=radius*3.0*z+12.0*z
   def f64 w=width>0.0 ? width : wanted,h=height>0.0 ? height : wanted+cap
   def list box=gui.status_rect(id,"status",title,"Busy",w,h,{"busy":true,"spinner":to_str(row[0])})
   ;; Layout is still reserved when offscreen; do not sample or request a
   ;; frame if the visible clip rejected the indicator.
   if box.len<4 { return true }
   def f64 x=float(box[0]),y=float(box[1]),bw=float(box[2]),bh=float(box[3])
   if card {
      gui.paint_rounded_rect(x,y,bw,bh,7.0*z,gui.theme_color("border"))
      gui.paint_rounded_rect(x+1.0,y+1.0,bw-2.0,bh-2.0,6.0*z,gui.theme_color("surface"))
   }
   def f64 pad=card ? 8.0*z : 3.0*z
   def list bounds=[x+pad,y+pad,max(1.0,bw-2.0*pad),max(1.0,bh-cap-2.0*pad)]
   if caption {
      gui.paint_centered_text([x+3.0*z,y+bh-cap-2.0*z,max(1.0,bw-6.0*z),cap],title,gui.theme_color("text"),true)
   }
   if float(bounds[2])<2.0 || float(bounds[3])<2.0 { return true }
   def f64 speed_scale=clamp(sp.num(options,"speed_scale",1.0),-8.0,8.0)
   def bool moving=motion && !options.contains("time") && abs(speed_scale)>0.000001 && abs(sp.num(options,"speed",1.0))>0.000001
   def f64 clock=gui.motion_clock(moving)
   ;; A fixed representative phase avoids an invisible reduced-motion
   ;; indicator at the zero boundary of fade-in/typing animations.
   def f64 seconds=options.contains("time") ? sp.num(options,"time",0.37) : (clock>0.0 ? clock*speed_scale : 0.37)
   def dict o=_copy(options)
   o["radius"]=radius
   o["color"]=sp.ink(o,"color",gui.theme_color_u32("accent"))
   o["bg"]=sp.ink(o,"bg",sp.fade(int(o["color"]),0.20))
   o["alt"]=sp.ink(o,"alt",gui.theme_color_u32("text_dim"))
   mut int font=gui._font_body()
   ;; Stable fit, independent of phase: no jumping as the path grows.
   def f64 extent=max(radius,max(abs(sp.num(o,"radius1",radius)),abs(sp.num(o,"rmax",radius))))
   mut f64 fitted=min(z,min(float(bounds[2]),float(bounds[3]))/(2.8*extent))
   if int(row[2])==7 {
      ;; The word is wide but shallow. First fit its logical envelope to the
      ;; cell, then select an actual native pixel-grid font size. Keep the
      ;; model's nominal size and the atlas raster size consistent.
      fitted=min(z,float(bounds[2])/(2.15*extent))
      def f64 safe_scale=max(0.001,fitted)
      def str value=to_str(o.get("text","Loading..."))
      def int count=max(1,sp.chars(value).len)
      def f64 max_px=min(float(bounds[3])/2.5,4.0*radius*safe_scale/float(count))
      def f64 desired=min(max_px,sp.num(o,"font_size",24.0)*safe_scale)
      def int pixel_font=_pixel_text_font(desired,max_px)
      if pixel_font>0 {
         font=pixel_font
         def any face=gfx._font_get(font)
         def f64 native_size=float(face.get("size",12))
         o["font_size"]=min(native_size,max_px)/safe_scale
      } else {
         o["font_size"]=max(1.0,desired)/safe_scale
      }
   }
   _font_options(o,row,font,z,seconds)
   def dict c=model.sample_row(row,seconds,o)
   c["scale"]=fitted
   if !bool(c.get("ok",false)) { return false }
   painter.paint(c,bounds,font)
}

fn draw(any id,str variant="SpinnerAng",dict options=dict(0),str label="",f64 width=0.0,f64 height=0.0) bool {
   "Native loading indicator. `radius` and `thickness` are logical pixels; `speed`, `speed_scale`, `motion`, and explicit `time` control animation. Unknown names return false."
   _draw_row(id,styles.lookup(variant),options,label,width,height,false)
}

fn _matches(list rows,str query,int group) list {
   def str needle=str.lower(str.strip(query))
   def list labels=styles.groups()
   mut list result=[]
   for raw in rows {
      def list row=raw
      if group>0 && group<labels.len && row[1]!=labels[group] { continue }
      if needle!="" && str.find(str.lower(to_str(row[0])+" "+to_str(row[3])+" "+to_str(row[1])),needle)<0 { continue }
      result=result.append(row)
   }
   result
}

@noinline
@effects(all)
fn _preview(list row,dict state,f64 cell_w,f64 cell_h) {
   def bool textual=int(row[2])==7
   def f64 size=float(state["size"])
   def f64 radius=size*(textual ? 2.5 : 1.0)
   def dict options={"radius":radius,"thickness":max(1.6,size*0.13),"speed_scale":float(state["speed"]),"motion":bool(state["motion"]),"caption":true}
   if textual { options["text"]="Loading" options["font_size"]=24.0 }
   if row[0]=="SpinnerAsciiSymbolPoints" || row[0]=="SpinnerSevenSegments" { options["text"]="NYTRIX" }
   if !bool(state["motion"]) { options["time"]=float(state.get("time",0.37))*float(state["speed"]) }
   _=_draw_row("preview."+to_str(row[0]),row,options,"",cell_w,cell_h,true)
   gui.tooltip(to_str(row[0]))
}

;; Keep row construction separate from the outer iteration. Explicit fixed
;; width lists also avoid a mutable list being reused between native rows.
@noinline
@effects(all)
fn _preview_row(list matches,dict state,int first,int last,int columns,f64 cell_w,f64 cell_h,f64 gap) {
   if columns==4 { gui.layout_row([0.0,0.0,0.0,0.0],gap) }
   elif columns==3 { gui.layout_row([0.0,0.0,0.0],gap) }
   elif columns==2 { gui.layout_row([0.0,0.0],gap) }
   _preview(matches[first],state,cell_w,cell_h)
   if columns>=2 && first+1<last { _preview(matches[first+1],state,cell_w,cell_h) }
   if columns>=3 && first+2<last { _preview(matches[first+2],state,cell_w,cell_h) }
   if columns>=4 && first+3<last { _preview(matches[first+3],state,cell_w,cell_h) }
   gui.finish_layout_row()
   gui.spacer_px(gap*0.5)
}

@noinline
@effects(all)
fn draw_demo(dict state,bool embedded=false) {
   def f64 z=gui.scale(),width=gui.remaining_w()
   gui.text_colored("Live native geometry / no animation assets","text_dim")
   def int mode=gui.tab_strip("spinner_mode",["Featured","Reference"],int(state.get("mode",0)))
   mut str query=""
   mut int group=0
   if mode!=0 {
      query=gui.input_text("spinner_search","",state.get("query",""),"Find a spinner...")
      group=gui.combo_box("spinner_family","Style",styles.groups(),int(state.get("group",0)))
   }
   def bool changed=mode!=int(state.get("mode",0)) || query!=state.get("query","") || group!=int(state.get("group",0))
   if changed || !state.contains("matches") {
      def list all=mode==0 ? styles.featured() : styles.entries()
      state["matches"]=_matches(all,query,group)
      state["page"]=0
   }
   state["mode"]=mode state["query"]=query state["group"]=group
   if width>=350.0*z { gui.layout_row([0.0,0.0],8.0*z) }
   state["speed"]=gui.slider_float("spinner_speed","Speed",float(state.get("speed",1.0)),0.25,3.0)
   state["size"]=gui.slider_float("spinner_size","Size",float(state.get("size",24.0)),12.0,32.0)
   gui.finish_layout_row()
   state["motion"]=gui.checkbox("spinner_motion","Animate previews",bool(state.get("motion",true)))
   if !bool(state["motion"]) { state["time"]=gui.slider_float("spinner_time","Preview time",float(state.get("time",0.37)),0.0,4.0) }
   def list matches=state["matches"]
   def int columns=width>=580.0*z ? 4 : (width>=330.0*z ? 3 : (width>=192.0*z ? 2 : 1))
   ;; The featured collection is a single scrollable grid. Only the reference
   ;; browser and embedded tour need paging to bound their layout/work.
   mut int capacity=max(1,matches.len)
   if embedded || mode!=0 { capacity=columns*(embedded ? 2 : 3) }
   def int pages=max(1,int((matches.len+capacity-1)/capacity))
   mut int page=int(clamp(float(state.get("page",0)),0.0,float(pages-1)))
   if pages>1 {
      if width>=210.0*z { gui.layout_row([0.0,0.0,0.0],6.0*z) }
      gui.begin_disabled(page<=0)
      if gui.button("spinner_prev","Previous") { page-=1 }
      gui.end_disabled()
      gui.text_colored(to_str(page+1)+" / "+to_str(pages),"text_dim")
      gui.begin_disabled(page>=pages-1)
      if gui.button("spinner_next","Next") { page+=1 }
      gui.end_disabled()
      gui.finish_layout_row()
   }
   state["page"]=page
   gui.spacer_px(4.0*z)
   gui.text_colored(to_str(matches.len)+" designs / "+(mode==0 ? "curated selection" : "reference catalog"),"accent")
   if matches.len==0 { gui.text_colored("No matching designs","text_dim") return }
   def f64 gap=8.0*z,cell_h=112.0*z,cell_w=max(1.0,(width-float(columns-1)*gap)/float(columns))
   def int first=page*capacity,last=min(matches.len,first+capacity)
   mut int start=first
   while start<last {
      _preview_row(matches,state,start,last,columns,cell_w,cell_h,gap)
      start+=columns
   }
}
