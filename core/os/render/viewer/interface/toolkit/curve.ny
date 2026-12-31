;; Native normalized curve editor. Caller owns the list and selection state;
;; no global widget state, persistence or dependency on DAW project state.
;; Keys: {time,value,mode,in_dx,in_dy,out_dx,out_dy}; time and value in [0,1].
;; mode 0=hold, 1=linear, 2=cubic Bezier to the next key. Handle offsets
;; are time/value units; handle x is restricted to half its adjacent span,
;; so the inverse time coordinate is single-valued even after editing.
module core.os.render.viewer.interface.toolkit.curve(key,valid,sample,insert_key,remove_key,move_key,move_tangent,screen_points,draw,draw_demo)
use core
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.graph as graph

fn _clamp(f64 v,f64 lo,f64 hi) f64 { v<lo ? lo : (v>hi ? hi : v) }

fn _min(f64 a,f64 b) f64 { a<b ? a : b }

fn _max(f64 a,f64 b) f64 { a>b ? a : b }

fn key(f64 time,f64 value,int mode=2) dict {
   {"time":time,"value":value,"mode":mode,"in_dx":0.12,"in_dy":0.0,"out_dx":0.12,"out_dy":0.0}
}

fn valid(list keys) bool {
   mut f64 prior=-1.0
   for k in keys {
      if !is_dict(k) { return false }
      for field in ["time","value","in_dx","out_dx"] {
         def any v=k.get(field)
         if !k.contains(field) || !(is_float(v) || is_int(v)) || !(float(v)>=0.0 && float(v)<=1.0) { return false }
      }
      for field in ["in_dy","out_dy"] {
         def any v=k.get(field)
         if !k.contains(field) || !(is_float(v) || is_int(v)) || !(float(v)>=-1.0 && float(v)<=1.0) { return false }
      }
      def int mode=int(k.get("mode",-1))
      if mode<0 || mode>2 || !k.contains("mode") || !is_int(k.get("mode")) || float(k["time"])-prior<0.00000999 { return false }
      prior=float(k["time"])
   }
   true
}

fn _cubic(f64 a,f64 b,f64 c,f64 d,f64 u) f64 {
   def f64 v=1.0-u
   v*v*v*a+3.0*v*v*u*b+3.0*v*u*u*c+u*u*u*d
}

fn _out_x(dict a,dict b) f64 { float(a["time"])+_min(float(a["out_dx"]),(float(b["time"])-float(a["time"]))*0.5) }

fn _in_x(dict a,dict b) f64 { float(b["time"])-_min(float(b["in_dx"]),(float(b["time"])-float(a["time"]))*0.5) }

fn _out_y(dict a) f64 { _clamp(float(a["value"])+float(a["out_dy"]),0.0,1.0) }

fn _in_y(dict b) f64 { _clamp(float(b["value"])+float(b["in_dy"]),0.0,1.0) }

fn _segment(dict a,dict b,f64 t) f64 {
   def f64 x0=float(a["time"]),x3=float(b["time"])
   def f64 y0=float(a["value"]),y3=float(b["value"])
   if int(a["mode"])==0 { return t<x3 ? y0 : y3 }
   if int(a["mode"])==1 { return y0+(y3-y0)*_clamp((t-x0)/(x3-x0),0.0,1.0) }
   ;; Solve Bezier x(t)=time. The control abscissae are ordered, so a
   ;; bounded bisection has deterministic accuracy without Newton overshoot.
   def f64 x1=_out_x(a,b),x2=_in_x(a,b)
   mut f64 lo=0.0,hi=1.0
   for i in range(24) {
      def f64 u=(lo+hi)*0.5
      if _cubic(x0,x1,x2,x3,u)<t { lo=u } else { hi=u }
   }
   _cubic(y0,_out_y(a),_in_y(b),y3,(lo+hi)*0.5)
}

fn sample(list keys,f64 time) f64 {
   if keys.len==0 { return 0.0 }
   if time<=float(keys[0]["time"]) { return float(keys[0]["value"]) }
   if time>=float(keys[keys.len-1]["time"]) { return float(keys[keys.len-1]["value"]) }
   mut int lo=0,hi=keys.len-1
   while hi-lo>1 {
      def int mid=(hi+lo)/2
      if float(keys[mid]["time"])<=time { lo=mid } else { hi=mid }
   }
   _segment(keys[lo],keys[hi],time)
}

fn insert_key(list keys,dict next) list {
   if !valid([next]) { return keys }
   def f64 time=float(next["time"])
   mut int index=0
   while index<keys.len && float(keys[index]["time"])<time { index+=1 }
   if (index>0 && time-float(keys[index-1]["time"])<0.00001) || (index<keys.len && float(keys[index]["time"])-time<0.00001) { return keys }
   slice(keys,0,index)+[next]+slice(keys,index,keys.len)
}

fn remove_key(list keys,int index) list {
   if index<0 || index>=keys.len { return keys }
   slice(keys,0,index)+slice(keys,index+1,keys.len)
}

fn move_key(list keys,int index,f64 time,f64 value) bool {
   if index<0 || index>=keys.len { return false }
   def dict k=keys[index]
   def f64 lo=index>0 ? float(keys[index-1]["time"])+0.00001 : 0.0
   def f64 hi=index+1<keys.len ? float(keys[index+1]["time"])-0.00001 : 1.0
   if lo>hi || !(time>=-1000000000.0 && time<=1000000000.0 && value>=-1000000000.0 && value<=1000000000.0) { return false }
   def f64 t=_clamp(time,lo,hi),v=_clamp(value,0.0,1.0)
   if t==float(k["time"]) && v==float(k["value"]) { return false }
   k["time"]=t k["value"]=v
   true
}

fn move_tangent(list keys,int index,bool incoming,f64 time,f64 value) bool {
   if index<0 || index>=keys.len || (incoming && index==0) || (!incoming && index+1>=keys.len) { return false }
   if !(time>=-1000000000.0 && time<=1000000000.0 && value>=-1000000000.0 && value<=1000000000.0) { return false }
   def dict k=keys[index]
   def f64 t=float(k["time"]),v=float(k["value"])
   def f64 span=incoming ? t-float(keys[index-1]["time"]) : float(keys[index+1]["time"])-t
   def f64 dx=_clamp(incoming ? t-time : time-t,0.0,span*0.5)
   def f64 dy=_clamp(value,0.0,1.0)-v
   def str fx=incoming ? "in_dx" : "out_dx",fy=incoming ? "in_dy" : "out_dy"
   if dx==float(k[fx]) && dy==float(k[fy]) { return false }
   k[fx]=dx k[fy]=dy
   true
}

fn _hit_style() dict {
   def list clear=[0.0,0.0,0.0,0.0]
   def dict st={"background":clear,"border":clear,"text":clear}
   {"active":st,"hovered":st,"pressed":st}
}

fn _px(list plot,f64 t) f64 { float(plot[0])+float(plot[2])*t }

fn _py(list plot,f64 v) f64 { float(plot[1])+float(plot[3])*(1.0-v) }

fn _t(list plot,f64 x) f64 { (x-float(plot[0]))/float(plot[2]) }

fn _v(list plot,f64 y) f64 { 1.0-(y-float(plot[1]))/float(plot[3]) }

fn _screen_points(list keys,list plot) list {
   if keys.len==0 { return [] }
   def dict first=keys[0]
   def f64 x0=float(plot[0]),x1=x0+float(plot[2])
   def f64 first_x=_px(plot,float(first["time"])),first_y=_py(plot,float(first["value"]))
   mut list points=[[x0,first_y]]
   if first_x>x0 { points=points.append([first_x,first_y]) }
   for i in range(keys.len-1) {
      def dict a=keys[i],b=keys[i+1]
      def f64 ax=_px(plot,float(a["time"])),ay=_py(plot,float(a["value"]))
      def f64 bx=_px(plot,float(b["time"])),by=_py(plot,float(b["value"]))
      def int mode=int(a["mode"])
      if mode==0 {
         ;; A held segment has a real right-angle transition, not a
         ;; steep interpolated ramp whose width depends on tessellation.
         if ay!=by { points=points.append([bx,ay]) }
         points=points.append([bx,by])
      } elif mode==1 { points=points.append([bx,by]) }
      else {
         ;; Tessellate the same cubic used by sample(), in framebuffer
         ;; coordinates. No per-vertex inverse-time search is necessary:
         ;; monotonic control x makes the parametric path exactly y(time).
         def list part=graph.curve_points(ax,ay,_px(plot,_out_x(a,b)),_py(plot,_out_y(a)),_px(plot,_in_x(a,b)),_py(plot,_in_y(b)),bx,by)
         if part.len==0 { return [] }
         for j in range(1,part.len) { points=points.append(part[j]) }
      }
   }
   def dict last=keys[keys.len-1]
   if _px(plot,float(last["time"]))<x1 { points=points.append([x1,_py(plot,float(last["value"]))]) }
   points
}

fn screen_points(list keys,list plot) list {
   "Connected, adaptive curve path in physical pixels; plot is [x,y,w,h]."
   if plot.len!=4 || graph.snap_rect(plot).len!=4 || float(plot[2])<=0.0 || float(plot[3])<=0.0 || !valid(keys) { return [] }
   _screen_points(keys,plot)
}

;; Capture belongs to GUI's actual active button. Drag deltas are relative
;; to the press (not accumulated per frame), so holding still never drifts.
fn _point_input(dict state,list keys,list plot,int index,int kind,f64 t,f64 v,f64 z,dict style) bool {
   def str id=(kind==0 ? "key" : (kind==1 ? "in" : "out"))+to_str(index)
   def f64 x=_px(plot,t),y=_py(plot,v),r=7.5*z
   def list bounds=[x-r,y-r,2.0*r,2.0*r]
   def bool clicked=gui.button_at(id,"",bounds,style,false,int(state.get("selected",-1))==index,false,kind==0 ? "Curve key "+to_str(index+1) : (kind==1 ? "Incoming tangent" : "Outgoing tangent"))
   if gui.item_hovered() || gui.active_id()==gui.last_item_id() { state["hover_point"]=id }
   if clicked { state["selected"]=index }
   if !gui.mouse_down() || gui.active_id()!=gui.last_item_id() { return false }
   state["selected"]=index
   def int seq=gui.mouse_press_seq()
   if int(state.get("drag_seq",-1))!=seq || state.get("drag_id","")!=id {
      state["drag_seq"]=seq state["drag_id"]=id
      state["drag_time"]=t state["drag_value"]=v
   }
   def list press=gui.mouse_press_xy(),mouse=gui.mouse_xy()
   def f64 nt=float(state["drag_time"])+(float(mouse[0])-float(press[0]))/float(plot[2])
   def f64 nv=float(state["drag_value"])-(float(mouse[1])-float(press[1]))/float(plot[3])
   if kind==0 { return move_key(keys,index,nt,nv) }
   move_tangent(keys,index,kind==1,nt,nv)
}

fn _handle(list plot,dict a,dict b,bool incoming,f64 z,bool hover) {
   def dict k=incoming ? b : a
   def f64 t=incoming ? _in_x(a,b) : _out_x(a,b)
   def f64 v=incoming ? _in_y(b) : _out_y(a)
   def list ink=gui.theme_color("warn")
   def f64 x=_px(plot,t),y=_py(plot,v)
   _=graph.line(_px(plot,float(k["time"])),_py(plot,float(k["value"])),x,y,ink,1.3*z)
   _=graph.handle(x,y,(hover ? 5.5 : 4.5)*z,hover ? ink : gui.theme_color("window"),ink)
}

fn _add(dict state,list keys,f64 time) bool {
   def f64 t=_clamp(time,0.0,1.0)
   def list next=insert_key(keys,key(t,sample(keys,t)))
   if next.len==keys.len { return false }
   state["keys"]=next
   for i in range(next.len) { if float(next[i]["time"])==t { state["selected"]=i } }
   true
}

fn draw(dict state,str id="curve",f64 width=0.0,f64 height=240.0) bool {
   ;; Return true only for curve mutations; navigation and selection are UI
   ;; state. Use an independent state dictionary for each editor instance.
   if !state.contains("keys") { state["keys"]=[] }
   def list keys=state["keys"]
   if !valid(keys) { gui.text_colored("Invalid curve keys","error") return false }
   def f64 z=gui.scale()
   gui.push_id(id)
   defer { gui.pop_id() }
   mut bool changed=false
   ;; Use the toolkit's canvas allocation, but draw a meaningful grid in
   ;; curve coordinates rather than the generic fixed pixel subdivisions.
   def list rect=gui.grid_canvas("canvas","",width,height*z,10000000.0,4)
   def f64 x=float(rect[0])+12.0*z,y=float(rect[1])+12.0*z
   def f64 w=_max(1.0,float(rect[2])-24.0*z),h=_max(1.0,float(rect[3])-24.0*z)
   def list plot=[x,y,w,h]
   def dict style=_hit_style()
   gui.push_clip_rect(rect)
   _=graph.panel(rect,gui.theme_color("window"),5.0*z)
   _=graph.grid(plot,8,4,gui.theme_color_u32("text_dim",0.10),2,gui.theme_color_u32("text_dim",0.20))
   _=graph.segments([[x,y,x+w,y],[x,y+h,x+w,y+h],[x,y,x,y+h],[x+w,y,x+w,y+h]],gui.theme_color("border"),1.0)
   state["hover_point"]=""
   def int selected=int(state.get("selected",-1))
   ;; The canvas receives the press first. Key/tangent buttons are layered
   ;; afterwards so the most specific hit region owns GUI pointer capture.
   if gui.button_at("seek","",plot,style,false,false,false,"Curve sample position") && gui.item_hovered() {
      def list m=gui.mouse_xy()
      state["cursor"]=_clamp(_t(plot,float(m[0])),0.0,1.0)
      if state.get("adding",false) {
         if _add(state,keys,float(state["cursor"])) { changed=true }
         state["adding"]=false
      }
   }
   if selected>=0 && selected<keys.len {
      if selected>0 && int(keys[selected-1]["mode"])==2 {
         if _point_input(state,keys,plot,selected,1,_in_x(keys[selected-1],keys[selected]),_in_y(keys[selected]),z,style) { changed=true }
      }
      if selected+1<keys.len && int(keys[selected]["mode"])==2 {
         if _point_input(state,keys,plot,selected,2,_out_x(keys[selected],keys[selected+1]),_out_y(keys[selected]),z,style) { changed=true }
      }
   }
   for i in range(keys.len) {
      def dict k=keys[i]
      if _point_input(state,keys,plot,i,0,float(k["time"]),float(k["value"]),z,style) { changed=true }
   }
   def f64 cursor=_clamp(float(state.get("cursor",0.5)),0.0,1.0)
   def list ink=gui.theme_color("accent")
   def list drawn=state["keys"]
   _=graph.line(_px(plot,cursor),y,_px(plot,cursor),y+h,gui.theme_color_u32("text_dim",0.65),1.0)
   ;; One connected AA path, with exact hold corners and shared joins.
   ;; The same generated geometry drives both GL mesh and Vulkan strokes.
   _=graph.stroke(_screen_points(drawn,plot),ink,2.4*z)
   if drawn.len>0 {
      _=graph.handle(_px(plot,cursor),_py(plot,sample(drawn,cursor)),3.2*z,gui.theme_color("window"),gui.theme_color("text_dim"))
   }
   def int current=int(state.get("selected",-1))
   def str hover=to_str(state["hover_point"])
   if current>=0 && current<drawn.len {
      if current>0 && int(drawn[current-1]["mode"])==2 { _handle(plot,drawn[current-1],drawn[current],true,z,hover=="in"+to_str(current)) }
      if current+1<drawn.len && int(drawn[current]["mode"])==2 { _handle(plot,drawn[current],drawn[current+1],false,z,hover=="out"+to_str(current)) }
   }
   for i in range(drawn.len) {
      def dict k=drawn[i]
      def f64 px=_px(plot,float(k["time"])),py=_py(plot,float(k["value"]))
      def bool selected_key=current==i
      def bool hot=hover=="key"+to_str(i)
      if selected_key { _=graph.handle(px,py,8.0*z,gui.theme_color_u32("accent",0.22)) }
      _=graph.handle(px,py,(selected_key ? 6.0 : (hot ? 5.5 : 4.5))*z,selected_key || hot ? ink : gui.theme_color("window"),selected_key ? gui.theme_color("text") : ink)
   }
   gui.pop_clip_rect()
   gui.layout_row([0.0,0.0,0.0],5.0*z)
   if gui.button("add","Add at cursor",0.0) { if _add(state,state["keys"],cursor) { changed=true } }
   if gui.segment("place","Place key",state.get("adding",false),0.0) { state["adding"]=!state.get("adding",false) }
   gui.begin_disabled(current<0 || current>=drawn.len)
   if gui.button("delete","Delete key",0.0) && current>=0 && current<drawn.len {
      state["keys"]=remove_key(drawn,current) state["selected"]=-1 changed=true
   }
   gui.end_disabled()
   state["cursor"]=gui.slider_float("cursor","Sample time",cursor,0.0,1.0)
   gui.property_row("sample","Sampled value",to_str(sample(state["keys"],float(state["cursor"]))))
   def list updated=state["keys"]
   def int sel=int(state.get("selected",-1))
   if sel>=0 && sel<updated.len {
      def dict k=updated[sel]
      def f64 t=gui.slider_float("time","Key time",float(k["time"]),0.0,1.0)
      def f64 v=gui.slider_float("value","Key value",float(k["value"]),0.0,1.0)
      if move_key(updated,sel,t,v) { changed=true }
      if sel+1<updated.len {
         def int mode=gui.combo_box("mode","Interpolation",["Hold","Linear","Bezier"],int(k["mode"]))
         if mode!=int(k["mode"]) { k["mode"]=mode changed=true }
      }
   }
   changed
}

fn draw_demo(dict state) {
   if !state.contains("curve_editor_demo") {
      def list keys=[key(0.0,0.12),key(0.22,0.85),key(0.58,0.28),key(1.0,0.76)]
      keys[0]["out_dy"]=0.42 keys[1]["in_dy"]=-0.08
      state["curve_editor_demo"]={"keys":keys,"selected":1,"cursor":0.4}
   }
   gui.text_colored("Curve editor · normalized time / value","text")
   gui.text_colored("Drag keys and gold Bezier tangents. Place or delete keys; sample at any time.","text_dim")
   _=draw(state["curve_editor_demo"],"curveDemo",0.0,240.0)
}
