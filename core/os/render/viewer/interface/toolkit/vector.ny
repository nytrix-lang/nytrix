;; Native XY and XYZ controls. The joint pointer surface and the scalar
;; fields share the exact same caller-owned vector, with no hidden model.
module core.os.render.viewer.interface.toolkit.vector(valid_range,normalized,denormalized,project,unproject,slider2d,slider3d,draw_demo)
use core
use core.math (clamp,min,max)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key

fn _number(any x) bool {
   (is_float(x) || is_int(x)) && !__flt_is_nan(float(x)) && !__flt_is_inf(float(x))
}

fn valid_range(list lo,list hi,int n) bool {
   if n<2 || n>3 || lo.len!=n || hi.len!=n { return false }
   for i in range(n) {
      if !_number(lo[i]) || !_number(hi[i]) || float(hi[i])<=float(lo[i]) { return false }
      if !_number(float(hi[i])-float(lo[i])) { return false }
   }
   true
}

fn normalized(list value,list lo,list hi) list {
   if !valid_range(lo,hi,value.len) { return [] }
   mut list out=[]
   for i in range(value.len) {
      if !_number(value[i]) { return [] }
      out=out.append(clamp((float(value[i])-float(lo[i]))/(float(hi[i])-float(lo[i])),0.0,1.0))
   }
   out
}

fn denormalized(list value,list lo,list hi) list {
   if !valid_range(lo,hi,value.len) { return [] }
   mut list out=[]
   for i in range(value.len) {
      if !_number(value[i]) { return [] }
      out=out.append(float(lo[i])+clamp(float(value[i]),0.0,1.0)*(float(hi[i])-float(lo[i])))
   }
   out
}

fn _valid_plane(list plane,list point,f64 depth,f64 skew) bool {
   if plane.len!=4 || point.len<2 || !_number(depth) || !_number(skew) { return false }
   for i in range(4) { if !_number(plane[i]) { return false } }
   _number(point[0]) && _number(point[1]) && float(plane[2])>0.0 && float(plane[3])>0.0
}

fn project(list plane,list uv,f64 depth=0.0,f64 skew=0.0) list {
   if !_valid_plane(plane,uv,depth,skew) { return [] }
   def f64 x=float(plane[0])+float(uv[0])*float(plane[2])+depth*skew
   def f64 y=float(plane[1])+(1.0-float(uv[1]))*float(plane[3])-depth*skew
   if !_number(x) || !_number(y) { return [] }
   [x,y]
}

fn unproject(list plane,list xy,f64 depth=0.0,f64 skew=0.0) list {
   if !_valid_plane(plane,xy,depth,skew) { return [] }
   [clamp((float(xy[0])-float(plane[0])-depth*skew)/float(plane[2]),0.0,1.0),
      clamp(1.0-(float(xy[1])-float(plane[1])+depth*skew)/float(plane[3]),0.0,1.0)]
}

fn _line(list a,list b,any color,f64 w=1.0) {
   if a.len<2 || b.len<2 { return }
   gui.paint_line(float(a[0]),float(a[1]),float(b[0]),float(b[1]),color,w)
}

fn _outline(list plane,f64 depth,f64 skew,any color,f64 width=1.0) {
   def list a=project(plane,[0.0,0.0],depth,skew),b=project(plane,[1.0,0.0],depth,skew)
   def list c=project(plane,[1.0,1.0],depth,skew),d=project(plane,[0.0,1.0],depth,skew)
   _line(a,b,color,width) _line(b,c,color,width) _line(c,d,color,width) _line(d,a,color,width)
}

fn _pad(str id,str label,list plane,list uv,f64 depth,f64 skew,list lo,list hi) list {
   def f64 x=float(plane[0])+depth*skew,y=float(plane[1])-depth*skew
   def f64 w=float(plane[2]),h=float(plane[3]),z=gui.scale()
   def list rect=[x,y,w,h]
   def str full=gui._wid(id)
   gui._register_focusable(full)
   gui._begin_interact_widget(full,x,y,w,h,true)
   mut f64 u=float(uv[0]),v=float(uv[1])
   if gui._disabled_on==0 {
      if gui._iw_held || gui._iw_released {
         def list p=unproject(plane,gui.mouse_xy(),depth,skew)
         if p.len==2 { u=float(p[0]) v=float(p[1]) }
      }
      if gui.focused_id()==full {
         if gui.key_pressed(key.KEY_LEFT) { u-=0.01 }
         if gui.key_pressed(key.KEY_RIGHT) { u+=0.01 }
         if gui.key_pressed(key.KEY_DOWN) { v-=0.01 }
         if gui.key_pressed(key.KEY_UP) { v+=0.01 }
         if gui.key_pressed(key.KEY_HOME) { u=0.5 v=0.5 }
      }
   }
   u=clamp(u,0.0,1.0) v=clamp(v,0.0,1.0)
   if gui._iw_visible {
      gui.paint_rounded_rect(x,y,w,h,4.0*z,gui.theme_color("surface"))
      def list grid=gui.theme_color("border"),accent=gui.theme_color("accent")
      def list x_ink=gui.theme_axis(0,0.92),y_ink=gui.theme_axis(1,0.92)
      for i in range(1,4) {
         def f64 t=float(i)*0.25
         _line([x+w*t,y],[x+w*t,y+h],grid)
         _line([x,y+h*t],[x+w,y+h*t],grid)
      }
      _outline(plane,depth,skew,gui.focused_id()==full ? accent : grid,gui.focused_id()==full ? 2.0*z : 1.0*z)
      def list p=project(plane,[u,v],depth,skew)
      def f64 px=float(p[0]),py=float(p[1])
      gui.paint_line(x,py,px,py,y_ink,1.2*z)
      gui.paint_line(px,py,px,y+h,x_ink,1.2*z)
      gui.paint_rounded_rect(px-6.0*z,py-6.0*z,12.0*z,12.0*z,6.0*z,gui.theme_color("window"))
      gui.paint_rounded_rect(px-4.0*z,py-4.0*z,8.0*z,8.0*z,4.0*z,accent)
      gui.paint_text(x+5.0*z,y+3.0*z,"Y",y_ink,true)
      gui.paint_text(x+w-16.0*z,y+h-18.0*z,"X",x_ink,true)
      def f64 vx=float(lo[0])+u*(float(hi[0])-float(lo[0]))
      def f64 vy=float(lo[1])+v*(float(hi[1])-float(lo[1]))
      gui._accessibility_record(full,"group",label+" / XY plane. Arrow keys move; Home centers.",
         [vx,vy],rect,false,false,false,false,{"actions":["focus"]})
   }
   [u,v]
}

fn _draw(str id,str label,list value,list lo,list hi,int n,f64 height) list {
   if value.len!=n || !valid_range(lo,hi,n) { return value }
   def list uv=normalized(value,lo,hi)
   if uv.len!=n { return value }
   def f64 z=gui.scale()
   gui.push_id(id)
   gui.text_colored(label,"text")
   def list rect=gui._layout_rect(gui.remaining_w(),max(96.0*z,height*z))
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   ;; Keep the projected box and pointer inside the layout cell at narrow
   ;; widths; the outer cell includes the marker's radius at every edge.
   def f64 padding=min(10.0*z,min(w,h)*0.12)
   def f64 available=max(0.0,min(w,h)-2.0*padding-1.0)
   def f64 skew=n==3 ? min(available,min(w*0.17,h*0.22)) : 0.0
   def f64 ww=max(1.0,w-skew-2.0*padding),hh=max(1.0,h-skew-2.0*padding)
   def list plane=[x+padding,y+padding+skew,ww,hh]
   def f64 depth=n==3 ? float(uv[2]) : 0.0
   if w>=24.0*z && h>=24.0*z && gui._current_clip_intersects(rect) {
      gui.push_clip_rect(rect)
      if n==3 {
         def list edge=gui.theme_color("border")
         _outline(plane,0.0,skew,edge) _outline(plane,1.0,skew,edge)
         for a in [[0.0,0.0],[1.0,0.0],[1.0,1.0],[0.0,1.0]] {
            _line(project(plane,a,0.0,skew),project(plane,a,1.0,skew),edge)
         }
      }
      def list picked=_pad("xy",label,plane,uv,depth,skew,lo,hi)
      uv[0]=picked[0] uv[1]=picked[1]
      if n==3 {
         def list p=project(plane,[float(uv[0]),float(uv[1])],0.0,skew)
         _line(p,project(plane,uv,depth,skew),gui.theme_axis(2,0.92),1.5*z)
      }
      gui.pop_clip_rect()
   }
   def list out=denormalized(uv,lo,hi)
   def bool wide=gui.remaining_w()>=310.0*z
   if wide { gui.layout_row(n==2 ? [0.0,0.0] : [0.0,0.0,0.0],6.0*z) }
   def list names=["X","Y","Z"]
   for i in range(n) {
      out[i]=gui.slider_float(names[i],names[i],float(out[i]),float(lo[i]),float(hi[i]))
   }
   gui.pop_id()
   out
}

fn slider2d(str id,str label,list value,list lo=[0.0,0.0],list hi=[1.0,1.0],f64 height=160.0) list {
   _draw(id,label,value,lo,hi,2,height)
}

fn slider3d(str id,str label,list value,list lo=[0.0,0.0,0.0],list hi=[1.0,1.0,1.0],f64 height=190.0) list {
   _draw(id,label,value,lo,hi,3,height)
}

fn draw_demo(dict st) {
   if !st.contains("xy") { st["xy"]=[0.25,0.7] st["xyz"]=[0.4,0.25,0.65] }
   def f64 z=gui.scale()
   def bool wide=gui.remaining_w()>=650.0*z
   gui.text_colored("Drag a plane or adjust an axis. The depth slider moves the XYZ plane.","text_dim")
   if wide { _=gui.begin_columns([1.0,1.0],16.0*z) }
   st["xy"]=slider2d("xy","Two-axis control",st["xy"],[-1.0,-1.0],[1.0,1.0],250.0)
   if wide { _=gui.next_column() }
   else { gui.spacing(1.0) }
   st["xyz"]=slider3d("xyz","Three-axis control",st["xyz"],[0.0,0.0,0.0],[1.0,1.0,1.0],250.0)
   if wide { gui.end_columns() }
   gui.spacing(1.0)
   if gui.button("reset_vectors","Reset vectors") { st["xy"]=[0.0,0.0] st["xyz"]=[0.5,0.5,0.5] }
}
