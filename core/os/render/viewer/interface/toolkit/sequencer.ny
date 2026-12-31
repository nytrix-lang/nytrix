;; Native integer-frame timeline. Rows and range dictionaries belong to the
;; caller. A range is [start,end), with a stable string ID unique within its
;; row. The UI never schedules or plays anything: cursor/selection are data
;; the caller can use to seek or inspect its own model.
module core.os.render.viewer.interface.toolkit.sequencer(span,row,valid,move_range,resize_range,zoom,draw,draw_demo)
use core
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.graph as graph

fn _min(int a,int b) int { a<b ? a : b }

fn _max(int a,int b) int { a>b ? a : b }

fn _clamp(int a,int lo,int hi) int { a<lo ? lo : (a>hi ? hi : a) }

fn _round(f64 x) int { x>=0.0 ? int(x+0.5) : int(x-0.5) }

fn span(str id,str label,int start,int end) dict { {"id":id,"label":label,"start":start,"end":end} }

fn row(str label,list ranges=[]) dict { {"label":label,"ranges":ranges} }

fn valid(list rows,int first,int last) bool {
   if first>=last || first< -100000000 || last>100000000 { return false }
   for r in rows {
      if !is_dict(r) || !is_str(r.get("label")) || !is_list(r.get("ranges")) { return false }
      def list items=r["ranges"]
      for i in range(items.len) {
         def any item=items[i]
         if !is_dict(item) || !is_str(item.get("id")) || item["id"]=="" || !is_str(item.get("label")) || !is_int(item.get("start")) || !is_int(item.get("end")) { return false }
         def int a=int(item["start"]),b=int(item["end"])
         if a<first || b>last || a>=b { return false }
         for j in range(i) { if items[j]["id"]==item["id"] { return false } }
      }
   }
   true
}

fn _find(list rows,int lane,str id) dict {
   if lane<0 || lane>=rows.len { return {} }
   for item in rows[lane]["ranges"] { if item["id"]==id { return item } }
   {}
}

fn move_range(list rows,int lane,str id,int start,int first,int last) bool {
   def dict item=_find(rows,lane,id)
   if item.len==0 { return false }
   def int old=int(item["start"]),length=int(item["end"])-old
   if last-first<length || length<1 { return false }
   def int a=_clamp(start,first,last-length)
   if a==old { return false }
   item["start"]=a item["end"]=a+length
   true
}

fn resize_range(list rows,int lane,str id,bool leading,int frame,int first,int last) bool {
   def dict item=_find(rows,lane,id)
   if item.len==0 { return false }
   def int a=int(item["start"]),b=int(item["end"])
   if a<first || b>last || a>=b { return false }
   if leading {
      def int next=_clamp(frame,first,b-1)
      if next==a { return false }
      item["start"]=next
   } else {
      def int next=_clamp(frame,a+1,last)
      if next==b { return false }
      item["end"]=next
   }
   true
}

fn _view(dict state,int first,int last) {
   def int a=_clamp(int(state.get("view_start",first)),first,last-1)
   def int b=_clamp(int(state.get("view_end",last)),a+1,last)
   state["view_start"]=a state["view_end"]=b
   state["cursor"]=_clamp(int(state.get("cursor",first)),first,last)
}

fn zoom(dict state,int first,int last,f64 factor,int anchor) bool {
   if first>=last || !(factor>0.0 && factor<=1000.0) { return false }
   _view(state,first,last)
   def int a=int(state["view_start"]),b=int(state["view_end"])
   def int focus=_clamp(anchor,a,b)
   def int span=_clamp(_round(float(b-a)*factor),1,last-first)
   def f64 fraction=float(focus-a)/float(b-a)
   def int next=_clamp(focus-_round(fraction*float(span)),first,last-span)
   state["view_start"]=next state["view_end"]=next+span
   next!=a || span!=b-a
}

fn _hit_style() dict {
   def list clear=[0.0,0.0,0.0,0.0]
   def dict st={"background":clear,"border":clear,"text":clear}
   {"active":st,"hovered":st,"pressed":st}
}

fn _px(f64 x,f64 w,int a,int b,int frame) f64 { x+w*float(frame-a)/float(b-a) }

fn _frame(f64 x,f64 w,int a,int b,f64 px) int { _round(float(a)+(px-x)*float(b-a)/w) }

fn _select(dict state,int lane,str id) {
   state["selected_row"]=lane state["selected_id"]=id
}

;; Use the toolkit's button capture and stable identity. One origin is
;; recorded per press; updates are absolute and cannot accumulate drift.
fn _drag(dict state,list rows,int lane,dict item,str id,int kind,list bounds,dict style,int a,int b,int first,int last,f64 w) bool {
   def str key=id+(kind==0 ? "_move" : (kind==1 ? "_start" : "_end"))
   def str label=item["label"]+(kind==0 ? " · select / move" : (kind==1 ? " · resize start" : " · resize end"))
   def bool chosen=int(state.get("selected_row",-1))==lane && state.get("selected_id","")==item["id"]
   if gui.button_at(key,"",bounds,style,false,chosen,false,label) { _select(state,lane,item["id"]) }
   if !gui.mouse_down() || gui.active_id()!=gui.last_item_id() { return false }
   _select(state,lane,item["id"])
   def int seq=gui.mouse_press_seq()
   if int(state.get("drag_seq",-1))!=seq || state.get("drag_id","")!=key {
      state["drag_seq"]=seq state["drag_id"]=key
      state["drag_frame"]=kind==2 ? int(item["end"]) : int(item["start"])
   }
   def list press=gui.mouse_press_xy(),mouse=gui.mouse_xy()
   def int delta=_round((float(mouse[0])-float(press[0]))*float(b-a)/w)
   def int next=int(state["drag_frame"])+delta
   if kind==0 { return move_range(rows,lane,item["id"],next,first,last) }
   resize_range(rows,lane,item["id"],kind==1,next,first,last)
}

fn _range(dict state,list rows,int lane,dict item,f64 x,f64 y,f64 w,f64 h,int a,int b,int first,int last,f64 z,dict style) bool {
   def int start=int(item["start"]),end=int(item["end"])
   if end<=a || start>=b { return false }
   def f64 left=_px(x,w,a,b,_max(a,start)),right=_px(x,w,a,b,_min(b,end))
   def f64 width=right-left
   def str id="r"+to_str(lane)+"/"+item["id"]
   mut bool changed=false
   mut bool hovered=false
   def f64 edge=width>=22.0*z ? 7.0*z : 0.0
   def f64 inset_l=start>=a ? edge : 0.0,inset_r=end<=b ? edge : 0.0
   if edge>0.0 && start>=a {
      if _drag(state,rows,lane,item,id,1,[left,y,edge,h],style,a,b,first,last,w) { changed=true }
      if gui.item_hovered() || gui.active_id()==gui.last_item_id() { hovered=true }
   }
   if edge>0.0 && end<=b {
      if _drag(state,rows,lane,item,id,2,[right-edge,y,edge,h],style,a,b,first,last,w) { changed=true }
      if gui.item_hovered() || gui.active_id()==gui.last_item_id() { hovered=true }
   }
   if _drag(state,rows,lane,item,id,0,[left+inset_l,y,width-inset_l-inset_r,h],style,a,b,first,last,w) { changed=true }
   if gui.item_hovered() || gui.active_id()==gui.last_item_id() { hovered=true }
   ;; Use the edited positions immediately. Clip labels to the visible span;
   ;; no part of an offscreen range can steal the row-header pointer.
   def int next_start=int(item["start"]),next_end=int(item["end"])
   if next_end<=a || next_start>=b { return changed }
   def f64 lx=_px(x,w,a,b,_max(a,next_start)),rx=_px(x,w,a,b,_min(b,next_end))
   def bool chosen=int(state.get("selected_row",-1))==lane && state.get("selected_id","")==item["id"]
   def list ink=gui.theme_color(chosen || hovered ? "accent" : "text_faint")
   def f64 visible=rx-lx
   ;; Keep a subpixel range visible as a 1px marker, without changing its
   ;; true frame span or expanding the pointer hit box beyond the range.
   if visible<1.0 {
      _=graph.line(lx,y+3.0*z,lx,y+h-3.0*z,ink,1.0)
      return changed
   }
   ;; Draw beyond the viewport at clipped edges so only real range ends
   ;; have rounded corners. The caller clips the timeline to its body.
   def f64 shape_l=next_start<a ? lx-5.0*z : lx
   def f64 shape_r=next_end>b ? rx+5.0*z : rx
   def f64 border=chosen ? 1.5*z : 1.0
   _=graph.rounded([shape_l,y,shape_r-shape_l,h],5.0*z,ink)
   if visible>3.0*z {
      _=graph.rounded([shape_l+border,y+border,shape_r-shape_l-2.0*border,h-2.0*border],4.0*z,gui.theme_color(chosen ? "surface_active" : (hovered ? "surface_hover" : "surface")))
   }
   if visible>=22.0*z {
      ;; Rounded, short edge grips match the actual resize hit areas.
      ;; Do not imply a trim handle at an offscreen edge.
      def f64 grip_top=y+h*0.28,grip_bottom=y+h*0.72
      def f64 thick=chosen || hovered ? 1.5*z : 1.0
      if next_start>=a { _=graph.line(lx+4.0*z,grip_top,lx+4.0*z,grip_bottom,ink,thick) }
      if next_end<=b { _=graph.line(rx-4.0*z,grip_top,rx-4.0*z,grip_bottom,ink,thick) }
      gui.push_clip_rect([lx+10.0*z,y,rx-lx-20.0*z,h])
      def f64 label_top=(h-12.0*z)*0.5
      gui.paint_text(lx+11.0*z,y+(label_top>2.0*z ? label_top : 2.0*z),item["label"],gui.theme_color("text"),true)
      gui.pop_clip_rect()
   }
   changed
}

fn _step(int span,f64 w,f64 z) int {
   ;; A 1/2/5 decade tick sequence keeps labels readable across zooms.
   def f64 wanted=float(span)*58.0*z/w
   mut int unit=1
   while float(unit)*5.0<wanted && unit<100000000 { unit*=10 }
   if float(unit)>=wanted { return unit }
   if float(unit)*2.0>=wanted { return unit*2 }
   unit*5
}

fn draw(dict state,str id="timeline",f64 width=0.0,f64 row_height=34.0) bool {
   if !state.contains("rows") { state["rows"]=[] }
   def list rows=state["rows"]
   def int first=int(state.get("first",0)),last=int(state.get("last",120))
   if !valid(rows,first,last) { gui.text_colored("Invalid timeline data","error") return false }
   _view(state,first,last)
   def f64 z=gui.scale()
   gui.push_id(id)
   defer { gui.pop_id() }
   mut bool changed=false
   gui.layout_row([0.0,0.0,0.0],5.0*z)
   if gui.button("zoomIn","Zoom in",0.0) { _=zoom(state,first,last,0.5,int(state["cursor"])) }
   if gui.button("zoomOut","Zoom out",0.0) { _=zoom(state,first,last,2.0,int(state["cursor"])) }
   if gui.button("fit","Fit all",0.0) { state["view_start"]=first state["view_end"]=last }
   def int a=int(state["view_start"]),b=int(state["view_end"])
   def f64 rh=row_height<24.0 ? 24.0*z : row_height*z
   def f64 head=28.0*z
   def f64 height=head+rh*float(_max(1,rows.len))+2.0*z
   ;; Allocate the canvas using the existing toolkit, then draw frame
   ;; ticks rather than a generic pixel grid under the actual ruler.
   def list rect=gui.grid_canvas("canvas","",width,height,10000000.0,4)
   def f64 left=float(rect[0]),top=float(rect[1]),total=float(rect[2])
   def f64 name_w=total>=360.0*z ? 116.0*z : total*0.28
   def f64 x=left+name_w,w=total-name_w-2.0*z
   if w<=2.0 { return false }
   def dict style=_hit_style()
   gui.push_clip_rect(rect)
   _=graph.panel(rect,gui.theme_color("window"),5.0*z)
   _=gui.paint_rect(left,top,name_w,height,gui.theme_color("surface"))
   _=gui.paint_rect(x,top,w,head,gui.theme_color("surface"))
   if name_w>16.0*z {
      gui.push_clip_rect([left+8.0*z,top,name_w-12.0*z,head])
      gui.paint_text(left+8.0*z,top+6.0*z,"TRACK",gui.theme_color("text_dim"),true)
      gui.pop_clip_rect()
   }
   for lane in range(rows.len) {
      def f64 y=top+head+float(lane)*rh
      def bool selected=int(state.get("selected_row",-1))==lane
      _=gui.paint_rect(x,y,w,rh,gui.theme_color_u32(selected ? "accent" : (lane%2==0 ? "surface" : "window"),selected ? 0.075 : 0.52))
      _=graph.line(left,y+rh,left+total,y+rh,gui.theme_color("border"),1.0)
      if gui.button_at("row"+to_str(lane),"",[left,y,name_w,rh],style,false,selected,false,rows[lane]["label"]) { _select(state,lane,"") }
      if selected {
         _=gui.paint_rect(left,y,name_w,rh,gui.theme_color("surface_active"))
         _=graph.rounded([left+3.0*z,y+5.0*z,3.0*z,rh-10.0*z],1.5*z,gui.theme_color("accent"))
      }
      if name_w>16.0*z {
         gui.push_clip_rect([left+8.0*z,y,name_w-12.0*z,rh])
         gui.paint_text(left+8.0*z,y+8.0*z,rows[lane]["label"],gui.theme_color(selected ? "text" : "text_dim"))
         gui.pop_clip_rect()
      }
   }
   _=graph.line(x,top,x,top+height,gui.theme_color("border"),1.0)
   _=graph.line(x,top+head,x+w,top+head,gui.theme_color("border"),1.0)
   def int tick_step=_step(b-a,w,z)
   def int minor_step=tick_step%5==0 ? tick_step/5 : (tick_step%2==0 ? tick_step/2 : tick_step)
   if minor_step<tick_step && w*float(minor_step)/float(b-a)>=7.0*z {
      mut int minor=a/minor_step*minor_step
      if minor<a { minor+=minor_step }
      while minor<=b {
         if minor%tick_step!=0 {
            def f64 px=_px(x,w,a,b,minor)
            _=graph.line(px,top+head-4.0*z,px,top+head,gui.theme_color("text_faint"),1.0)
         }
         minor+=minor_step
      }
   }
   mut int tick=a/tick_step*tick_step
   if tick<a { tick+=tick_step }
   while tick<=b {
      def f64 px=_px(x,w,a,b,tick)
      _=graph.line(px,top+head-7.0*z,px,top+height,gui.theme_color_u32("text_dim",0.18),1.0)
      ;; Avoid right-edge labels being clipped into stray glyphs.
      def str tick_label=to_str(tick)
      if px+3.0*z+float(tick_label.len)*7.0*z<=x+w { gui.paint_text(px+3.0*z,top+4.0*z,tick_label,gui.theme_color("text_dim"),true) }
      tick+=tick_step
   }
   def bool ruler=gui.button_at("ruler","",[x,top,w,head],style,false,false,false,"Scrub current frame")
   if (gui.mouse_down() && gui.active_id()==gui.last_item_id()) || (ruler && gui.item_hovered()) {
      def list pointer=gui.mouse_xy()
      state["cursor"]=_clamp(_frame(x,w,a,b,float(pointer[0])),a,b)
   }
   gui.push_clip_rect([x,top+head,w,height-head])
   for lane in range(rows.len) {
      def list items=rows[lane]["ranges"]
      def f64 y=top+head+float(lane)*rh+4.0*z
      for item in items { if _range(state,rows,lane,item,x,y,w,rh-8.0*z,a,b,first,last,z,style) { changed=true } }
   }
   gui.pop_clip_rect()
   def int cursor=int(state["cursor"])
   if cursor>=a && cursor<=b {
      def f64 px=_px(x,w,a,b,cursor)
      ;; The playhead has its own gold semantic color, distinct from
      ;; selected range accents. A continuous stroke connects the cap.
      def list ink=gui.theme_color("warn")
      _=graph.line(px,top+head-7.0*z,px,top+height,ink,1.6*z)
      _=graph.rounded([px-5.0*z,top+head-13.0*z,10.0*z,9.0*z],3.0*z,ink)
   }
   gui.pop_clip_rect()
   state["cursor"]=gui.slider_int("cursor","Current frame",cursor,first,last)
   if b-a<last-first {
      def int next=gui.slider_int("pan","View start",a,first,last-(b-a))
      state["view_start"]=next state["view_end"]=next+(b-a)
   }
   def int lane=int(state.get("selected_row",-1))
   def str selected=to_str(state.get("selected_id",""))
   def dict item=_find(rows,lane,selected)
   if item.len>0 {
      gui.property_row("selection","Selected range",item["label"])
      def int start=int(item["start"]),end=int(item["end"])
      def int moved=gui.slider_int("move","Move start",start,first,last-(end-start))
      if move_range(rows,lane,selected,moved,first,last) { changed=true }
      def int next_start=gui.slider_int("start","Trim start",int(item["start"]),first,int(item["end"])-1)
      if resize_range(rows,lane,selected,true,next_start,first,last) { changed=true }
      def int next_end=gui.slider_int("end","Trim end",int(item["end"]),int(item["start"])+1,last)
      if resize_range(rows,lane,selected,false,next_end,first,last) { changed=true }
   }
   changed
}

fn draw_demo(dict state) {
   if !state.contains("sequencer_demo") {
      def list rows=[row("Position",[span("intro","Travel",0,32),span("hold","Hold",48,84)]),row("Rotation",[span("turn","Turn",16,56),span("settle","Settle",72,112)]),row("Opacity",[span("fadeIn","Fade in",0,20),span("fadeOut","Fade out",92,120)])]
      state["sequencer_demo"]={"rows":rows,"first":0,"last":120,"cursor":24,"selected_row":0,"selected_id":"intro"}
   }
   gui.text_colored("Sequencer · animation ranges","text")
   gui.text_colored("Drag the body to move; drag either end to trim. Scrub the ruler and zoom around the playhead.","text_dim")
   _=draw(state["sequencer_demo"],"sequencerDemo")
}
