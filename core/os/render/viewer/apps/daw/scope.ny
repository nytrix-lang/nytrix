;; Shared visual language for voice, transfer-function and modulation plots.
module core.os.render.viewer.apps.daw.scope(ink,frame,caption,trace,shade,heading)
use core
use core.math (min,max)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.graph as paint

fn ink(str stage,int lane) list {
   def base=stage=="osc" ? [0.26,0.84,0.87,1.0] : (stage=="env" ? [1.0,0.69,0.36,1.0] :
      (stage=="cutoff" ? [0.53,0.87,0.57,1.0] : (stage=="mod" ? [0.76,0.59,1.0,1.0] : design.track_color(lane))))
   ;; Keep the trace distinct from bright paper themes as well.
   def bg=gui.theme_color("window")
   float(bg[1])>0.6 ? design.blend(base,gui.theme_color("text"),0.45) : base
}

fn heading(int lane,str name,str detail,str stage="") {
   def z=gui.scale()
   def r=gui._layout_rect(gui.remaining_w(),30.0*z)
   def x=float(r[0]),y=float(r[1]),w=float(r[2])
   def color=ink(stage,lane)
   gui.push_clip_rect(r)
   gui.paint_rect(x,y+5.0*z,2.0*z,19.0*z,color)
   gui.paint_text(x+9.0*z,y+6.0*z,name,color)
   if w>=(160.0+float(str.utf8_len(detail))*7.0)*z {
      gui.paint_text(x+150.0*z,y+7.0*z,detail,gui.theme_color("text_dim"),true)
   }
   gui.pop_clip_rect()
}

fn frame(str label,f64 height,int lane,bool bipolar=false,str stage="") list {
   def z=gui.scale()
   gui.spacer_px(height*z)
   def r=gui.last_item_rect()
   def x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def color=ink(stage,lane)
   def base=design.blend(gui.theme_color("window"),color,0.035)
   def edge=design.blend(gui.theme_color("border"),color,0.18)
   _=paint.rounded(r,6.0*z,edge)
   _=paint.rounded([x+1.0,y+1.0,max(1.0,w-2.0),max(1.0,h-2.0)],5.0*z,base)
   def left=x+10.0*z,top=y+24.0*z
   def pw=max(1.0,w-20.0*z),ph=max(1.0,h-45.0*z)
   gui.push_clip_rect(r)
   gui.paint_text(left,y+4.0*z,label,gui.theme_color("text_dim"),true)
   _=paint.grid([left,top,pw,ph],pw>=280.0*z ? 8 : 4,4,gui.theme_color_u32("text_dim",0.08),4,gui.theme_color_u32("text_dim",0.16))
   if bipolar { gui.paint_rect(left,top+ph*0.5,pw,1.0,gui.theme_color_u32("text_dim",0.3)) }
   gui.pop_clip_rect()
   [left,top,pw,ph]
}

fn caption(list r,str first,str last) {
   def x=float(r[0]),y=float(r[1])+float(r[3])+3.0,w=float(r[2]),z=gui.scale()
   gui.paint_text(x,y,first,gui.theme_color("text_dim"),true)
   gui.paint_text(max(x,w+x-float(str.utf8_len(last))*7.5*z),y,last,gui.theme_color("text_dim"),true)
}

fn shade(list points,f64 base,list color) {
   _=paint.area(points,base,[color[0],color[1],color[2],0.27])
}

fn trace(list r,list<f64> values,int lane,bool bipolar=false,bool muted=false,str stage="osc") {
   if values.len<2 { return }
   def x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def z=gui.scale()
   def color=muted ? gui.theme_color("text_dim") : ink(stage,lane)
   mut points=[]
   for i in range(values.len) {
      def v=bipolar ? (values[i]+1.0)*0.5 : values[i]
      points=points.append([x+w*float(i)/float(values.len-1),y+h*(1.0-max(0.0,min(1.0,v)))])
   }
   paint.begin_clip(r)
   if !muted {
      shade(points,y+h*(bipolar ? 0.5 : 1.0),color)
      _=paint.stroke(points,[color[0],color[1],color[2],0.13],5.0*z)
   }
   _=paint.stroke(points,color,1.8*z)
   paint.end_clip()
}
