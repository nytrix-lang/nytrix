;; Compact, in-flow previews for the gallery Overview. Each section owns
;; its model in the supplied dictionary; the dedicated demos keep their
;; own independent models. No child windows, scrolling areas or wheel
;; regions are created here.
module core.os.render.viewer.apps.gallery.overviewgraphics(draw)
use core
use core.math (min,max,clamp,sin,abs,round)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.graph as graph
use core.os.render.viewer.interface.toolkit.anim as anim
use core.os.render.viewer.interface.toolkit.curve as curve
use core.os.render.viewer.interface.toolkit.sequencer as seq
use core.os.render.viewer.interface.toolkit.viewgizmo as viewgizmo
use core.os.render.viewer.interface.toolkit.gizmo as gizmo
use core.os.render.viewer.interface.toolkit.vector as vector
use core.os.render.viewer.interface.toolkit.dials as dials
use core.os.render.viewer.interface.toolkit.spinner as spinner
use core.os.render.viewer.graphics.geometry.matrix as mat
use core.os.render.window.consts as key

def f64 TAU=6.283185307179586

fn _plots(dict st) {
   def f64 z=gui.scale()
   def f64 amp=gui.slider_float("amplitude","Amplitude",float(st.get("amplitude",0.75)),0.0,1.0)
   st["amplitude"]=amp
   if !st.contains("samples") || amp!=float(st.get("sample_amp",-1.0)) {
      mut list samples=[]
      for i in range(64) {
         def f64 a=TAU*3.0*float(i)/64.0
         samples=samples.append(amp*(0.78*sin(a)+0.22*sin(3.0*a)))
      }
      mut list bins=[]
      for i in range(16) {
         bins=bins.append(i==3 ? amp*0.78 : i==9 ? amp*0.22 : 0.0)
      }
      st["samples"]=samples st["bins"]=bins st["sample_amp"]=amp
   }
   if gui.remaining_w()>=320.0*z { gui.layout_row([0.0,0.0],6.0*z) }
   _=gui.plot_lines("waveform",st["samples"],"Waveform",0.0,76.0*z)
   _=gui.plot_lines("spectrum",st["bins"],"Spectrum",0.0,76.0*z,gui.theme_color("ok"),true)
   gui.finish_layout_row()
}

fn _nodes(dict st) {
   def f64 z=gui.scale(),w=gui.remaining_w()
   def bool wide=w>=326.0*z
   def f64 h=(wide ? 136.0 : 194.0)*z
   def f64 nw=wide ? min(164.0*z,(w-32.0*z)*0.5) : min(164.0*z,w)
   def f64 bx=max(0.0,w-nw-6.0*z),ax=min(6.0*z,bx)
   def f64 ay=23.0*z,by=(wide ? 44.0 : 110.0)*z
   if !st.contains("nodes") {
      st["nodes"]=[
         {"title":"Source","x":ax,"y":ay,"w":nw,"inputs":[],"outputs":["Signal"],"selected":true},
         {"title":"Output","x":bx,"y":by,"w":nw,"inputs":["Signal"],"outputs":[],"selected":false}]
   } elif w!=float(st.get("node_width",0.0)) || z!=float(st.get("node_scale",0.0)) {
      ;; Reflow only when the available width or scale changes. Keep the
      ;; drag offset relative to each node's previous responsive anchor.
      def list nodes=st["nodes"]
      def list base=st.get("node_base",[ax,ay,bx,by])
      def f64 ratio=z/max(0.001,float(st.get("node_scale",z)))
      for i in range(2) {
         def dict n=nodes[i]
         def f64 base_x=i==0 ? ax : bx,base_y=i==0 ? ay : by
         n["x"]=clamp(base_x+(float(n["x"])-float(base[i*2]))*ratio,0.0,max(0.0,w-nw))
         n["y"]=clamp(base_y+(float(n["y"])-float(base[i*2+1]))*ratio,0.0,max(0.0,h-70.0*z))
         n["w"]=nw
      }
   }
   st["node_base"]=[ax,ay,bx,by]
   st["node_width"]=w st["node_scale"]=z
   st["nodes"]=gui.node_canvas("graph",st["nodes"],[[0,0,1,0]],0.0,h,24.0*z)
}

fn _drawing(dict st) {
   def f64 z=gui.scale()
   def bool clipped=gui.checkbox("clip","Clip shapes",bool(st.get("clip",true)))
   st["clip"]=clipped
   def list r=gui.grid_canvas("paint","",0.0,100.0*z,20.0*z)
   if !gui._current_clip_intersects(r) { return }
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   if w<=4.0 || h<=4.0 { return }
   def f64 left=x+w*0.19,top=y+h*0.18,cw=w*0.62,ch=h*0.62
   gui.push_clip_rect(r)
   if clipped { gui.push_clip_rect(left,top,cw,ch) }
   _=gui.paint_rounded_rect(x+w*0.05,y+h*0.34,w*0.33,h*0.46,5.0*z,gui.theme_color("accent"))
   def f64 rad=min(w*0.17,h*0.27)
   _=gui.paint_rounded_rect(x+w*0.46-rad,y+h*0.32-rad,2.0*rad,2.0*rad,rad,gui.theme_color("ok"))
   def int ink=gui.theme_color_u32("warn")
   _=gui.paint_triangles([x+w*0.76,y+h*0.21,ink,x+w*0.56,y+h*0.91,ink,x+w*0.96,y+h*0.91,ink])
   _=gui.paint_line(x+w*0.06,y+h*0.78,x+w*0.94,y+h*0.28,gui.theme_color("text"),2.0*z)
   if clipped { gui.pop_clip_rect() }
   _=graph.segments([[left,top,left+cw,top],[left+cw,top,left+cw,top+ch],
         [left+cw,top+ch,left,top+ch],[left,top+ch,left,top]],gui.theme_color("text_dim"),1.0)
   gui.pop_clip_rect()
}

fn _motion(dict st) {
   def f64 z=gui.scale()
   mut f64 target=float(st.get("target",0.15))
   if gui.button("move","Move target") { target=target<0.5 ? 0.85 : 0.15 }
   st["target"]=target
   def list r=gui.grid_canvas("spring","",0.0,74.0*z,10000000.0)
   if !gui._current_clip_intersects(r) { return }
   def f64 value=gui.animate_value("spring_value",target,anim.spring(2.0,0.55))
   st["motion_value"]=value
   def f64 x=float(r[0])+12.0*z,y=float(r[1]),w=max(1.0,float(r[2])-24.0*z)
   def f64 margin=max(0.16,max(-value,value-1.0)+0.03),unit=w/(1.0+2.0*margin)
   def f64 begin=x+unit*margin,end=begin+unit,track=y+43.0*z
   gui.push_clip_rect(r)
   gui.paint_text(x,y+7.0*z,"Spring",gui.theme_color("text_dim"),true)
   _=gui.paint_line(begin,track,end,track,gui.theme_color("border"),3.0*z)
   _=gui.paint_line(begin+target*unit,track-13.0*z,begin+target*unit,track+13.0*z,gui.theme_color("warn"),1.3*z)
   _=graph.handle(begin+value*unit,track,6.0*z,gui.theme_color("accent"),gui.theme_color("text"))
   gui.pop_clip_rect()
}

;; The toolkit's full curve and sequencer editors append inspector fields.
;; These smaller surfaces use their public model operations and the same
;; GUI capture mechanism, leaving those fields on the dedicated pages.
fn _capture(str id,list r) str {
   def str full=gui._wid(id)
   _=gui._register_focusable(full)
   _=gui._begin_interact_widget(full,float(r[0]),float(r[1]),float(r[2]),float(r[3]),true)
   full
}

fn _curve(dict st) {
   def f64 z=gui.scale()
   if !st.contains("keys") {
      st["keys"]=[curve.key(0.0,0.18),curve.key(0.35,0.82),curve.key(0.68,0.26),curve.key(1.0,0.70)]
      st["selected"]=1 st["cursor"]=0.5 st["drag_key"]=-1
   }
   def list keys=st["keys"]
   def list r=gui.grid_canvas("curve_canvas","",0.0,132.0*z,10000000.0)
   def f64 x=float(r[0])+12.0*z,y=float(r[1])+12.0*z
   def f64 w=max(1.0,float(r[2])-24.0*z),h=max(1.0,float(r[3])-24.0*z)
   def list plot=[x,y,w,h]
   def str full=_capture("edit_curve",plot)
   def bool held=gui._iw_held,released=gui._iw_released
   if (held || released) && int(st.get("press_seq",-1))!=gui.mouse_press_seq() {
      st["press_seq"]=gui.mouse_press_seq()
      def list press=gui.mouse_press_xy()
      mut int hit=-1
      mut f64 best=14.0*z*14.0*z
      for i in range(keys.len) {
         def dict k=keys[i]
         def f64 dx=float(press[0])-x-w*float(k["time"]),dy=float(press[1])-y-h*(1.0-float(k["value"]))
         def f64 dist=dx*dx+dy*dy
         if dist<best { best=dist hit=i }
      }
      st["selected"]=hit st["drag_key"]=hit
      if hit>=0 {
         def dict k=keys[hit]
         st["drag_time"]=float(k["time"]) st["drag_value"]=float(k["value"])
      }
   }
   if held || released {
      def list p=gui.mouse_xy()
      def f64 t=clamp((float(p[0])-x)/w,0.0,1.0)
      def int drag=int(st.get("drag_key",-1))
      if drag>=0 && drag<keys.len {
         def list press=gui.mouse_press_xy()
         def f64 nt=float(st["drag_time"])+(float(p[0])-float(press[0]))/w
         def f64 nv=float(st["drag_value"])-(float(p[1])-float(press[1]))/h
         _=curve.move_key(keys,drag,nt,nv)
         def dict k=keys[drag]
         st["cursor"]=float(k["time"])
      } else { st["cursor"]=t }
   }
   if !held { st["drag_key"]=-1 }
   def int selected=int(st.get("selected",-1))
   if gui.focused_id()==full && !held && selected>=0 && selected<keys.len && gui._disabled_on==0 {
      def dict k=keys[selected]
      mut f64 t=float(k["time"]),v=float(k["value"])
      if gui.key_pressed(key.KEY_LEFT) { t-=0.02 }
      if gui.key_pressed(key.KEY_RIGHT) { t+=0.02 }
      if gui.key_pressed(key.KEY_UP) { v+=0.04 }
      if gui.key_pressed(key.KEY_DOWN) { v-=0.04 }
      _=curve.move_key(keys,selected,t,v)
   }
   if !gui._iw_visible { return }
   gui.push_clip_rect(r)
   _=graph.grid(plot,8,4,gui.theme_color_u32("text_dim",0.12),2,gui.theme_color_u32("text_dim",0.24))
   def f64 cursor=float(st["cursor"])
   _=graph.line(x+w*cursor,y,x+w*cursor,y+h,gui.theme_color_u32("text_dim",0.65),1.0)
   _=graph.stroke(curve.screen_points(keys,plot),gui.theme_color("accent"),2.0*z)
   _=graph.handle(x+w*cursor,y+h*(1.0-curve.sample(keys,cursor)),3.0*z,gui.theme_color("window"),gui.theme_color("text_dim"))
   for i in range(keys.len) {
      def dict k=keys[i]
      _=graph.handle(x+w*float(k["time"]),y+h*(1.0-float(k["value"])),(i==selected ? 5.5 : 4.0)*z,
         gui.theme_color(i==selected ? "accent" : "window"),gui.theme_color(i==selected ? "text" : "accent"))
   }
   gui.pop_clip_rect()
   gui._accessibility_record(full,"group","Curve preview; drag a key or click to sample; arrows adjust selected key",cursor,plot,false,false,false,false,{"actions":["focus"]})
}

fn _sequencer(dict st) {
   def f64 z=gui.scale()
   if !st.contains("rows") {
      st["rows"]=[seq.row("Move",[seq.span("move","Travel",8,44)]),seq.row("Fade",[seq.span("fade","Fade",34,76)])]
      st["cursor"]=24 st["selected_row"]=0 st["drag_lane"]=-1 st["drag_kind"]=0
   }
   def list rows=st["rows"]
   def list r=gui.grid_canvas("timeline","",0.0,112.0*z,10000000.0)
   def f64 left=float(r[0]),top=float(r[1]),total=float(r[2])
   def f64 name_w=min(64.0*z,total*0.28),x=left+name_w,w=max(1.0,total-name_w-8.0*z)
   def f64 head=26.0*z,rh=38.0*z
   def list plot=[x,top,w,head+2.0*rh]
   def str full=_capture("edit_timeline",plot)
   def bool held=gui._iw_held,released=gui._iw_released
   if (held || released) && int(st.get("press_seq",-1))!=gui.mouse_press_seq() {
      st["press_seq"]=gui.mouse_press_seq()
      def list press=gui.mouse_press_xy()
      def f64 px=float(press[0]),py=float(press[1])
      st["drag_lane"]=-1 st["drag_kind"]=0
      if py>=top+head {
         def int lane=int(clamp((py-top-head)/rh,0.0,1.0))
         def dict row=rows[lane]
         def list ranges=row["ranges"]
         def dict item=ranges[0]
         def int a=int(item["start"]),b=int(item["end"])
         def f64 ax=x+w*float(a)/96.0,bx=x+w*float(b)/96.0
         st["selected_row"]=lane
         if px>=ax-3.0*z && px<=bx+3.0*z {
            st["drag_lane"]=lane
            def int kind=bx-ax>=22.0*z ? (abs(px-ax)<6.0*z ? 2 : (abs(px-bx)<6.0*z ? 3 : 1)) : 1
            st["drag_kind"]=kind
            st["drag_frame"]=kind==3 ? b : a
         }
      }
   }
   if held || released {
      def list p=gui.mouse_xy()
      def int frame=int(clamp(round((float(p[0])-x)*96.0/w),0.0,96.0))
      def int lane=int(st["drag_lane"]),kind=int(st["drag_kind"])
      if lane>=0 && lane<rows.len {
         def dict row=rows[lane]
         def list ranges=row["ranges"]
         def dict item=ranges[0]
         def str id=to_str(item["id"])
         def list press=gui.mouse_press_xy()
         def int next=int(st["drag_frame"])+int(round((float(p[0])-float(press[0]))*96.0/w))
         if kind==1 { _=seq.move_range(rows,lane,id,next,0,96) }
         elif kind==2 || kind==3 { _=seq.resize_range(rows,lane,id,kind==2,next,0,96) }
      } else { st["cursor"]=frame }
   }
   if !held { st["drag_lane"]=-1 st["drag_kind"]=0 }
   if gui.focused_id()==full && !held && gui._disabled_on==0 {
      def int delta=gui.key_pressed(key.KEY_LEFT) ? -1 : (gui.key_pressed(key.KEY_RIGHT) ? 1 : 0)
      st["cursor"]=int(clamp(float(int(st["cursor"])+delta),0.0,96.0))
      if gui.key_pressed(key.KEY_HOME) { st["cursor"]=0 }
      if gui.key_pressed(key.KEY_END) { st["cursor"]=96 }
   }
   if !gui._iw_visible { return }
   gui.push_clip_rect(r)
   _=gui.paint_rect(left,top,name_w,float(r[3]),gui.theme_color("surface"))
   for i in range(5) {
      def f64 px=x+w*float(i)/4.0
      _=graph.line(px,top+head-5.0*z,px,top+head+2.0*rh,gui.theme_color("border"),1.0)
      if i<4 { gui.paint_text(px+3.0*z,top+4.0*z,to_str(i*24),gui.theme_color("text_dim"),true) }
   }
   for lane in range(rows.len) {
      def dict row=rows[lane]
      def list ranges=row["ranges"]
      def dict item=ranges[0]
      def f64 y=top+head+float(lane)*rh
      def bool selected=lane==int(st["selected_row"])
      _=gui.paint_rect(x,y,w,rh,gui.theme_color_u32(selected ? "accent" : "surface",0.10))
      _=graph.line(left,y,left+total,y,gui.theme_color("border"),1.0)
      gui.paint_centered_text([left,y,name_w,rh],to_str(row["label"]),gui.theme_color("text_dim"),true)
      def f64 ax=x+w*float(item["start"])/96.0,bx=x+w*float(item["end"])/96.0
      def list rr=[ax,y+5.0*z,max(1.0,bx-ax),rh-10.0*z]
      _=graph.rounded(rr,3.0*z,gui.theme_color_u32(lane==0 ? "accent" : "ok",selected ? 0.85 : 0.55))
      if bx-ax>38.0*z {
         gui.paint_centered_text(rr,to_str(item["label"]),gui.theme_color("text"),true)
         _=gui.paint_line(ax+4.0*z,y+12.0*z,ax+4.0*z,y+rh-12.0*z,gui.theme_color("text_dim"),1.0)
         _=gui.paint_line(bx-4.0*z,y+12.0*z,bx-4.0*z,y+rh-12.0*z,gui.theme_color("text_dim"),1.0)
      }
   }
   def f64 px=x+w*float(st["cursor"])/96.0
   _=graph.line(px,top+head-8.0*z,px,top+head+rh*2.0,gui.theme_color("warn"),1.7*z)
   gui.pop_clip_rect()
   gui._accessibility_record(full,"group","Timeline preview; drag range bodies or edges, click ruler to seek",st["cursor"],plot,false,false,false,false,{"actions":["focus"]})
}

fn _view_commit(dict st,dict result) {
   if !bool(result.get("changed",false)) { return }
   def list p=result["pose"]
   st["camera"]=[float(p[0]),float(p[1]),float(p[2]),0.0,0.0,0.0,float(p[3]),float(p[4])]
   st["roll"]=float(result["roll"])
}

fn _viewgizmo(dict st) {
   def f64 z=gui.scale()
   if !st.contains("camera") {
      st["camera"]=[0.0,0.0,4.0,0.0,0.0,0.0,0.0,0.0]
      st["roll"]=0.0 st["capture"]={}
      _view_commit(st,viewgizmo.reset(st["camera"],4.0))
   }
   def list r=gui.grid_canvas("view_canvas","",0.0,112.0*z,10000000.0)
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def f64 size=min(min(w,h),106.0*z)
   def bool wide=w>=270.0*z
   def list disc=[wide ? x+8.0*z : x+(w-size)*0.5,y+(h-size)*0.5,size,size]
   def str full=_capture("orientation",disc)
   def bool held=gui._iw_held,released=gui._iw_released,hovered=gui._iw_hovered
   def dict drag=st["capture"]
   def list pointer=gui.mouse_xy()
   def f64 mx=float(pointer[0]),my=float(pointer[1])
   if (held || released) && int(st.get("press_seq",-1))!=gui.mouse_press_seq() {
      st["press_seq"]=gui.mouse_press_seq()
      def list p=gui.mouse_press_xy()
      _=viewgizmo.begin_drag(drag,st["camera"],4.0,disc,float(p[0]),float(p[1]),float(st["roll"]))
   }
   if held { _view_commit(st,viewgizmo.update_drag(drag,mx,my)) }
   elif released { _view_commit(st,viewgizmo.end_drag(drag,mx,my)) }
   elif bool(drag.get("active",false)) { _view_commit(st,viewgizmo.cancel_drag(drag)) }
   if gui.focused_id()==full && gui._disabled_on==0 {
      if gui.key_pressed(key.KEY_ESCAPE) { _view_commit(st,viewgizmo.cancel_drag(drag)) }
      if gui.key_pressed(key.KEY_HOME) { _view_commit(st,viewgizmo.reset(st["camera"],4.0)) }
   }
   if !gui._iw_visible { return }
   gui.push_clip_rect(r)
   def int hover=hovered ? viewgizmo.pick(st["camera"],disc,mx,my,float(st["roll"])) : -1
   _=viewgizmo.draw(st["camera"],disc,hover,float(st["roll"]))
   if wide {
      def list camera=st["camera"]
      def f64 tx=x+size+20.0*z
      gui.paint_text(tx,y+19.0*z,"Drag to orbit",gui.theme_color("text"),true)
      gui.paint_text(tx,y+39.0*z,"Click an axis to snap",gui.theme_color("text_dim"),true)
      gui.paint_text(tx,y+61.0*z,"Yaw "+to_str(int(round(float(camera[6])))),gui.theme_color("text_dim"),true)
      gui.paint_text(tx,y+81.0*z,"Pitch "+to_str(int(round(float(camera[7])))),gui.theme_color("text_dim"),true)
   }
   gui.pop_clip_rect()
   gui._accessibility_record(full,"group","View orientation; drag to orbit, click axis, Home resets",st["camera"],disc,false,false,false,false,{"actions":["focus"]})
}

fn _transform_commit(dict st,dict result) {
   if bool(result.get("changed",false)) { st["matrix"]=result["matrix"] }
}

fn _cube(list model,list vp,list r) {
   mut list points=[]
   for i in range(8) {
      def int n=int(i)
      def list p=mat.mat4_mul_vec4(model,[(n&1)!=0 ? 0.65 : -0.65,(n&2)!=0 ? 0.65 : -0.65,(n&4)!=0 ? 0.65 : -0.65,1.0])
      def any q=gizmo.project_point(vp,float(r[2]),float(r[3]),float(p[0]),float(p[1]),float(p[2]))
      points=points.append(is_list(q) ? [float(r[0])+float(q[0]),float(r[1])+float(q[1])] : [])
   }
   mut list edges=[]
   for i in range(8) {
      for axis in range(3) {
         def int j=int(i)^(1<<int(axis))
         if j>i {
            def list a=points[i],b=points[j]
            if a.len==2 && b.len==2 { edges=edges.append([float(a[0]),float(a[1]),float(b[0]),float(b[1])]) }
         }
      }
   }
   _=graph.segments(edges,gui.theme_color_u32("text_dim",0.75),1.3*gui.scale())
}

fn _gizmo(dict st) {
   if !st.contains("matrix") { st["matrix"]=mat.mat4_identity() st["capture"]={} st["mode"]=0 }
   def f64 z=gui.scale()
   def int mode=gui.tab_strip("mode",["Move","Rotate","Scale"],int(st["mode"]))
   def dict drag=st["capture"]
   if mode!=int(st["mode"]) && bool(drag.get("active",false)) { _transform_commit(st,gizmo.transform_cancel(drag)) }
   st["mode"]=mode
   def list r=gui.grid_canvas("transform_canvas","",0.0,142.0*z,10000000.0)
   def f64 w=float(r[2]),h=float(r[3])
   if w<24.0 || h<24.0 { return }
   def list vp=mat.mat4_mul(mat.mat4_perspective(0.9,w/h,0.1,100.0),mat.mat4_look_at_xyz(4.0,3.0,5.0,0.0,0.0,0.0,0.0,1.0,0.0))
   mut dict geo=gizmo.transform_geometry(st["matrix"],vp,r,mode,mode==2 ? "local" : "world")
   def str full=_capture("transform",r)
   def bool held=gui._iw_held,released=gui._iw_released,hovered=gui._iw_hovered
   def list pointer=gui.mouse_xy()
   def f64 mx=float(pointer[0]),my=float(pointer[1])
   if (held || released) && int(st.get("press_seq",-1))!=gui.mouse_press_seq() {
      st["press_seq"]=gui.mouse_press_seq()
      def list p=gui.mouse_press_xy()
      _=gizmo.transform_begin(drag,geo,float(p[0]),float(p[1]))
   }
   if held { _transform_commit(st,gizmo.transform_update(drag,mx,my)) }
   elif released { _transform_commit(st,gizmo.transform_end(drag,mx,my)) }
   elif bool(drag.get("active",false)) { _transform_commit(st,gizmo.transform_cancel(drag)) }
   if gui.focused_id()==full && gui._disabled_on==0 {
      if gui.key_pressed(key.KEY_ESCAPE) { _transform_commit(st,gizmo.transform_cancel(drag)) }
      if gui.key_pressed(key.KEY_HOME) { st["matrix"]=mat.mat4_identity() }
   }
   if !gui._iw_visible { return }
   geo=gizmo.transform_geometry(st["matrix"],vp,r,mode,mode==2 ? "local" : "world")
   gui.push_clip_rect(r)
   _cube(st["matrix"],vp,r)
   def int hover=hovered ? int(gizmo.transform_pick(geo,mx,my).get("axis",-1)) : -1
   def int active=bool(drag.get("active",false)) ? int(drag["axis"]) : -1
   _=gizmo.draw_transform(geo,hover,active)
   gui.pop_clip_rect()
   gui._accessibility_record(full,"group","Transform preview; drag a handle, Escape cancels, Home resets",mode,r,false,false,false,false,{"actions":["focus"]})
}

fn _vector(dict st) {
   def list xy=st.get("xy",[0.25,0.65])
   st["xy"]=vector.slider2d("xy","Position",xy,[-1.0,-1.0],[1.0,1.0],96.0)
}

fn _dials(dict st) {
   def f64 z=gui.scale(),w=gui.remaining_w()
   def f64 size=clamp((w-12.0*z)/3.0,36.0*z,64.0*z)
   gui.layout_row([0.0,0.0,0.0],6.0*z)
   st["gain"]=dials.knob("gain","Gain",float(st.get("gain",0.62)),0.0,1.0,0.5,0,"arc",size)
   st["pan"]=dials.wheel("pan","Pan",float(st.get("pan",0.0)),-1.0,1.0,0.0,0,true,size)
   dials.arc_progress("level","Level",float(st["gain"]),size)
   gui.finish_layout_row()
}

fn _spin_sample(str id,str name,str label,f64 radius,f64 width,f64 height,bool moving,f64 frozen) {
   def dict o={"radius":radius,"thickness":2.2,"motion":moving}
   if !moving { o["time"]=frozen }
   if id=="text" { o["text"]="Busy" o["font_size"]=16.0 }
   _=spinner.draw(id,name,o,label,width,height)
}

fn _spinners(dict st) {
   def f64 z=gui.scale(),w=gui.remaining_w()
   def bool prior=bool(st.get("motion",true))
   def bool moving=gui.checkbox("motion","Animate",prior)
   st["motion"]=moving
   if !moving && prior { st["phase"]=gui.motion_clock(false) }
   def f64 frozen=float(st.get("phase",0.37))
   def bool wide=w>=350.0*z
   def int n=wide ? 4 : 2
   def f64 width=max(1.0,(w-6.0*z*float(n-1))/float(n)),height=72.0*z
   if wide { gui.layout_row([0.0,0.0,0.0,0.0],6.0*z) }
   else { gui.layout_row([0.0,0.0],6.0*z) }
   _spin_sample("orbit","SpinnerAng","Orbit",15.0,width,height,moving,frozen)
   _spin_sample("dots","SpinnerDotsOrbit","Dots",15.0,width,height,moving,frozen)
   if !wide { gui.layout_row([0.0,0.0],6.0*z) }
   _spin_sample("bars","SpinnerBarsSeqPulse","Bars",15.0,width,height,moving,frozen)
   _spin_sample("text","SpinnerTextWave","Text",30.0,width,height,moving,frozen)
   gui.finish_layout_row()
}

@effects(all)
fn draw(str id,dict st) {
   "Small Overview body for the requested graphics example."
   if id=="plots" { _plots(st) }
   elif id=="nodes" { _nodes(st) }
   elif id=="drawing" { _drawing(st) }
   elif id=="motion" { _motion(st) }
   elif id=="curve" { _curve(st) }
   elif id=="sequencer" { _sequencer(st) }
   elif id=="viewgizmo" { _viewgizmo(st) }
   elif id=="gizmo" { _gizmo(st) }
   elif id=="vector" { _vector(st) }
   elif id=="dials" { _dials(st) }
   elif id=="spinner" { _spinners(st) }
}
