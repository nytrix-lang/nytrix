;; Keywords: widgets dial knob wheel progress spinner
;; Native, theme-driven drawing and GUI-owned interaction.
;; Design references (MIT; independently implemented here):
;; https://github.com/altschuler/imgui-knobs
;; https://github.com/Engineer162/imgui-wheels
;; https://github.com/AnClark/ImGui_Arc_ProgressBar
;; https://github.com/dalerank/imspinner
module core.os.render.viewer.interface.toolkit.dials(knob,wheel,arc_progress,spinner,draw_demo)
use core
use core.math (sin,cos,ceil,floor,abs,min,max,clamp,PI)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.base.host.batch as gui_batch
use core.os.render.viewer.interface.toolkit.anim as anim

fn _pack(list c) int {
   gui.pack_rgba(float(c[0]),float(c[1]),float(c[2]),float(c[3]))
}

@jit
fn _arc(f64 cx,f64 cy,f64 radius,f64 width,f64 a,f64 b,int ink) {
   ;; A continuous annulus, with inner/outer coverage fringes. Angles start
   ;; at twelve o'clock and increase clockwise. All triangles stay ordered.
   if radius<=0.0 || width<=0.0 || b<=a { return }
   def count=int(max(2.0,min(128.0,ceil((b-a)*radius/3.0))))
   def half=min(radius,width*0.5)
   def fringe=min(0.7,half*0.45)
   def inner=max(0.0,radius-half)
   def outer=radius+half
   def f64 r0_0=inner,r1_0=inner+fringe
   def f64 r0_1=inner+fringe,r1_1=outer-fringe
   def f64 r0_2=outer-fringe,r1_2=outer
   def int transparent=ink&0xffffff
   def f64 step=(b-a)/float(count)
   if gui._ov_depth<=0 {
      gui._flush_text_runs()
      def ptr buf=gui_batch.tri_begin(count*18)
      if buf {
         def f64 dco=cos(step),dsi=sin(step)
         mut f64 sx=sin(a),sy=-cos(a)
         mut int off=0
         mut int i=0
         while i<count {
            def f64 ex=sx*dco-sy*dsi
            def f64 ey=sy*dco+sx*dsi
            gui_batch.tri_put(buf,off,cx+r0_0*sx,cy+r0_0*sy,transparent)
            gui_batch.tri_put(buf,off+1,cx+r1_0*sx,cy+r1_0*sy,ink)
            gui_batch.tri_put(buf,off+2,cx+r1_0*ex,cy+r1_0*ey,ink)
            gui_batch.tri_put(buf,off+3,cx+r0_0*sx,cy+r0_0*sy,transparent)
            gui_batch.tri_put(buf,off+4,cx+r1_0*ex,cy+r1_0*ey,ink)
            gui_batch.tri_put(buf,off+5,cx+r0_0*ex,cy+r0_0*ey,transparent)
            gui_batch.tri_put(buf,off+6,cx+r0_1*sx,cy+r0_1*sy,ink)
            gui_batch.tri_put(buf,off+7,cx+r1_1*sx,cy+r1_1*sy,ink)
            gui_batch.tri_put(buf,off+8,cx+r1_1*ex,cy+r1_1*ey,ink)
            gui_batch.tri_put(buf,off+9,cx+r0_1*sx,cy+r0_1*sy,ink)
            gui_batch.tri_put(buf,off+10,cx+r1_1*ex,cy+r1_1*ey,ink)
            gui_batch.tri_put(buf,off+11,cx+r0_1*ex,cy+r0_1*ey,ink)
            gui_batch.tri_put(buf,off+12,cx+r0_2*sx,cy+r0_2*sy,ink)
            gui_batch.tri_put(buf,off+13,cx+r1_2*sx,cy+r1_2*sy,transparent)
            gui_batch.tri_put(buf,off+14,cx+r1_2*ex,cy+r1_2*ey,transparent)
            gui_batch.tri_put(buf,off+15,cx+r0_2*sx,cy+r0_2*sy,ink)
            gui_batch.tri_put(buf,off+16,cx+r1_2*ex,cy+r1_2*ey,transparent)
            gui_batch.tri_put(buf,off+17,cx+r0_2*ex,cy+r0_2*ey,ink)
            off+=18
            sx=ex
            sy=ey
            i+=1
         }
         gui_batch.tri_commit(off)
         return
      }
      mut f64 sx=sin(a),sy=-cos(a)
      def f64 dco=cos(step),dsi=sin(step)
      mut int i=0
      while i<count {
         def f64 ex=sx*dco-sy*dsi
         def f64 ey=sy*dco+sx*dsi
         _=gui_batch.queue_color_quad_raw(
            cx+r0_0*sx,cy+r0_0*sy,transparent,
            cx+r1_0*sx,cy+r1_0*sy,ink,
            cx+r1_0*ex,cy+r1_0*ey,ink,
            cx+r0_0*ex,cy+r0_0*ey,transparent
         )
         _=gui_batch.queue_color_quad_raw(
            cx+r0_1*sx,cy+r0_1*sy,ink,
            cx+r1_1*sx,cy+r1_1*sy,ink,
            cx+r1_1*ex,cy+r1_1*ey,ink,
            cx+r0_1*ex,cy+r0_1*ey,ink
         )
         _=gui_batch.queue_color_quad_raw(
            cx+r0_2*sx,cy+r0_2*sy,ink,
            cx+r1_2*sx,cy+r1_2*sy,transparent,
            cx+r1_2*ex,cy+r1_2*ey,transparent,
            cx+r0_2*ex,cy+r0_2*ey,ink
         )
         sx=ex
         sy=ey
         i+=1
      }
      return
   }
   mut list mesh=[]
   for i in range(count) {
      def from=a+step*float(i)
      def to=a+step*float(i+1)
      def f64 sx=sin(from),sy=-cos(from),ex=sin(to),ey=-cos(to)
      for band in range(3) {
         def f64 r0=band==0 ? r0_0 : band==1 ? r0_1 : r0_2
         def f64 r1=band==0 ? r1_0 : band==1 ? r1_1 : r1_2
         def int c0=band==0 ? transparent : ink
         def int c1=band==2 ? transparent : ink
         def f64 x0=cx+r0*sx,y0=cy+r0*sy,x1=cx+r1*sx,y1=cy+r1*sy
         def f64 x2=cx+r0*ex,y2=cy+r0*ey,x3=cx+r1*ex,y3=cy+r1*ey
         for v in [x0,y0,c0,x1,y1,c1,x3,y3,c1,x0,y0,c0,x3,y3,c1,x2,y2,c0] { mesh=mesh.append(v) }
      }
   }
   _=gui._ov_push(9,mesh,0,0,0,0)
}

fn _color(bool disabled,bool active=false) list {
   gui.theme_color(disabled ? "text_faint" : active ? "accent" : "text_dim")
}

fn _norm(f64 value,f64 lo,f64 hi) f64 {
   def low=min(lo,hi),high=max(lo,hi)
   high>low ? clamp((value-low)/(high-low),0.0,1.0) : 0.0
}

fn _title(list r,str label,f64 cap,bool disabled) {
   gui.paint_centered_text([r[0],r[1],r[2],cap],label,_color(disabled),true)
}

fn _readout(list r,dict input,f64 height) {
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   def f64 fy=y+h-height
   def bool focus=input.get("focused",false)
   def bool edit=input.get("editing",false)
   def bool invalid=input.get("invalid",false)
   def bool disabled=input.get("disabled",false)
   def f64 pad=gui.scale()*3.0
   def f64 width=min(w,100.0*gui.scale())
   def f64 left=x+(w-width)*0.5
   if focus || edit {
      gui.paint_rounded_rect(left+pad,fy,width-2.0*pad,height,4.0*gui.scale(),gui.theme_color(invalid ? "danger" : "accent"))
      gui.paint_rounded_rect(left+pad+1.0,fy+1.0,width-2.0*pad-2.0,height-2.0,3.0*gui.scale(),gui.theme_color("window"))
   }
   def str shown=to_str(input.get("readout",""))
   gui.paint_centered_text([left+pad,fy,width-2.0*pad,height],shown,gui.theme_color(disabled ? "text_faint" : "text"),false,true)
}

fn knob(any id,str label,f64 value,f64 lo=0.0,f64 hi=1.0,f64 default_value=0.0,int steps=0,str variant="arc",f64 size=0.0) f64 {
   "Knob with continuous or stepped value positions (including endpoints), vertical drag, Shift fine control, Home/double-click reset and Enter numeric entry. Variants: arc, tick, dot, stepped."
   def z=gui.scale()
   def edge=size>0.0 ? max(36.0*z,size) : 86.0*z
   def cap=gui.text_line_height()+2.0*z
   def num=gui.text_line_height()+6.0*z
   def input=gui.dial_input(id,label,value,lo,hi,default_value,steps,edge,edge+cap+num,false,steps>=2 && abs(hi-lo)==float(steps-1) ? 0 : 2)
   def f64 out=float(input["value"])
   if !input.get("visible",false) { return out }
   def r=input["rect"]
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2])
   def bool disabled=input.get("disabled",false)
   def f64 cy=y+cap+edge*0.5,cx=x+w*0.5
   def f64 radius=min(w,edge)*0.5-6.0*z
   _title(r,label,cap,disabled)
   if radius>8.0*z {
      def t=_norm(out,lo,hi)
      def start=-PI*0.75
      def end=PI*0.75
      def a=start+(end-start)*t
      def ink=_pack(_color(disabled,true))
      def track=_pack(gui.theme_color("surface_active"))
      def f64 ring=max(2.0*z,radius*0.11)
      _arc(cx,cy,radius,ring,start,end,track)
      if variant!="tick" && variant!="dot" { _arc(cx,cy,radius,ring,start,a,ink) }
      def rr=radius-ring*1.35
      gui.paint_rounded_rect(cx-rr,cy-rr,rr*2.0,rr*2.0,rr,gui.theme_color(input.get("hovered",false) && !disabled ? "surface_active" : "surface"))
      def f64 px=sin(a),py=-cos(a)
      if variant=="dot" {
         def dot=3.0*z
         gui.paint_rounded_rect(cx+px*rr*0.69-dot,cy+py*rr*0.69-dot,2.0*dot,2.0*dot,dot,ink)
      } else {
         gui.paint_line(cx+px*rr*0.24,cy+py*rr*0.24,cx+px*rr*0.76,cy+py*rr*0.76,ink,2.2*z)
      }
      if steps>=2 || variant=="stepped" || variant=="tick" {
         def n=int(max(2,min(24,steps>=2 ? steps : 11)))
         mut list ticks=[]
         for i in range(n) {
            def f64 norm=float(i)/float(n-1)
            def angle=start+(end-start)*norm
            def f64 dx=sin(angle),dy=-cos(angle)
            def int col=norm<=t+0.001 ? ink : _pack(_color(disabled))
            ticks=ticks.append([cx+dx*(radius+2.0*z),cy+dy*(radius+2.0*z),cx+dx*(radius+5.0*z),cy+dy*(radius+5.0*z),col,1.5*z])
         }
         _=gui.paint_lines(ticks)
      }
   }
   _readout(r,input,num)
   _=gui.tooltip(label+" · Drag, Shift fine, Home reset, Enter value")
   out
}

fn wheel(any id,str label,f64 value,f64 lo=0.0,f64 hi=1.0,f64 default_value=0.0,int steps=0,bool horizontal=false,f64 size=0.0) f64 {
   "Barrel wheel with projected moving ribs. Vertical (up increases) or horizontal (right increases) drag, the same numeric and keyboard access as knob."
   def z=gui.scale()
   def edge=size>0.0 ? max(40.0*z,size) : 86.0*z
   def cap=gui.text_line_height()+2.0*z
   def num=gui.text_line_height()+6.0*z
   def input=gui.dial_input(id,label,value,lo,hi,default_value,steps,edge,edge+cap+num,horizontal,steps>=2 && abs(hi-lo)==float(steps-1) ? 0 : 2)
   def f64 out=float(input["value"])
   if !input.get("visible",false) { return out }
   def r=input["rect"]
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2])
   def bool disabled=input.get("disabled",false)
   _title(r,label,cap,disabled)
   def f64 bw=max(1.0,min(w-10.0*z,horizontal ? edge*1.35 : edge*0.68))
   def f64 bh=max(1.0,horizontal ? edge*0.60 : edge-10.0*z)
   def f64 bx=x+(w-bw)*0.5,by=y+cap+(edge-bh)*0.5
   def f64 cross=horizontal ? bh : bw
   def f64 travel=horizontal ? bw : bh
   def tint=gui.theme_color("surface")
   def dark=gui.theme_color("window")
   def light=gui.theme_color("surface_active")
   gui.paint_rounded_rect(bx,by,bw,bh,7.0*z,gui.theme_color("border"))
   gui.paint_rounded_rect(bx+1.0,by+1.0,bw-2.0,bh-2.0,6.0*z,dark)
   ;; Light across the barrel and dark edges give the ribs depth in both
   ;; light and dark themes. Project ribs by sine, compressing near the rim.
   def t=_norm(out,lo,hi)
   for i in range(14) {
      def f64 v=(float(i)+0.5)/14.0
      def f64 shade=sin(v*PI)
      def color=anim.mix_color(tint,light,shade*0.65)
      def f64 pos=2.0*z+(travel-4.0*z)*float(i)/14.0
      def f64 len=(travel-4.0*z)/14.0+0.5
      if horizontal { gui.paint_rect(bx+pos,by+3.0*z,len,bh-6.0*z,color) }
      else { gui.paint_rect(bx+3.0*z,by+pos,bw-6.0*z,len,color) }
   }
   mut list ribs=[]
   def f64 turns=t*(steps>=2 ? float(steps-1)*0.4 : 7.0)
   def f64 phase=turns-floor(turns)
   for i in range(11) {
      def f64 q=(float(i)-5.0-phase)/5.5
      if abs(q)>0.94 { continue }
      def f64 at=travel*0.5+sin(q*PI*0.5)*(travel*0.5-4.0*z)
      def f64 margin=4.0*z+abs(q)*2.0*z
      def int ink=_pack(anim.mix_color(dark,_color(disabled),0.38+0.30*cos(q*PI*0.5)))
      if horizontal {
         ribs=ribs.append([bx+at,by+margin,bx+at,by+cross-margin,ink,1.7*z])
      } else {
         ribs=ribs.append([bx+margin,by+at,bx+cross-margin,by+at,ink,1.7*z])
      }
   }
   _=gui.paint_lines(ribs)
   def int center=_pack(_color(disabled,true))
   if horizontal { gui.paint_line(bx+bw*0.5,by+3.0*z,bx+bw*0.5,by+bh-3.0*z,center,2.0*z) }
   else { gui.paint_line(bx+3.0*z,by+bh*0.5,bx+bw-3.0*z,by+bh*0.5,center,2.0*z) }
   _readout(r,input,num)
   _=gui.tooltip(label+" · Drag, Shift fine, Home reset, Enter value")
   out
}

fn arc_progress(any id,str label,f64 value,f64 size=0.0,f64 sweep=270.0) {
   "Determinate circular progress, clamped to 0..1; sweep in degrees."
   def z=gui.scale()
   def edge=size>0.0 ? max(36.0*z,size) : 84.0*z
   def cap=gui.text_line_height()+2.0*z
   def t=clamp(value,0.0,1.0)
   def r=gui.status_rect(id,"progressbar",label,t,edge,edge+cap,{"min":0.0,"max":1.0})
   if r.len<4 { return }
   def cx=float(r[0])+float(r[2])*0.5,cy=float(r[1])+cap+edge*0.5
   def radius=min(edge,float(r[2]))*0.5-6.0*z
   _title(r,label,cap,false)
   if radius<=5.0*z { return }
   def angle=clamp(sweep,30.0,360.0)*PI/180.0
   def start=angle>=2.0*PI-0.01 ? 0.0 : -angle*0.5
   def width=max(3.0*z,radius*0.15)
   _arc(cx,cy,radius,width,start,start+angle,_pack(gui.theme_color("surface_active")))
   _arc(cx,cy,radius,width,start,start+angle*t,_pack(gui.theme_color("accent")))
   gui.paint_centered_text([cx-radius,cy-10.0*z,radius*2.0,20.0*z],to_str(int(t*100.0+0.5))+"%",gui.theme_color("text"),false,true)
}

fn spinner(any id,str label,str variant="arc",f64 size=0.0,f64 speed=1.0,bool motion=true) {
   "Indeterminate status, variants arc, dots and bars. Uses GUI frame time, requests redraw only while moving, and supports reduced motion."
   def z=gui.scale()
   def edge=size>0.0 ? max(30.0*z,size) : 64.0*z
   def cap=gui.text_line_height()+2.0*z
   def r=gui.status_rect(id,"status",label,"Busy",edge,edge+cap,{"busy":true})
   if r.len<4 { return }
   def cx=float(r[0])+float(r[2])*0.5,cy=float(r[1])+cap+edge*0.5
   def radius=min(edge,float(r[2]))*0.5-7.0*z
   _title(r,label,cap,false)
   if radius<=4.0*z { return }
   def time=gui.motion_clock(motion && speed>0.0)*max(0.0,speed)
   def phase=time-floor(time)
   def accent=gui.theme_color("accent")
   def track=gui.theme_color("surface_active")
   if variant=="dots" {
      def dot=max(2.0*z,radius*0.16)
      for i in range(8) {
         def a=float(i)*PI/4.0
         def f64 shade=(1.0+cos((float(i)/8.0-phase)*PI*2.0))*0.5
         def x=cx+sin(a)*radius*0.72,y=cy-cos(a)*radius*0.72
         gui.paint_rounded_rect(x-dot,y-dot,dot*2.0,dot*2.0,dot,anim.mix_color(track,accent,0.18+shade*0.82))
      }
   } elif variant=="bars" {
      def bar=max(2.0*z,radius*0.25)
      for i in range(5) {
         def f64 shade=(1.0+sin((phase-float(i)*0.14)*PI*2.0))*0.5
         def h=radius*(0.5+shade*0.9)
         gui.paint_rounded_rect(cx+(float(i)-2.5)*bar*1.5,cy-h*0.5,bar,h,bar*0.4,anim.mix_color(track,accent,0.35+shade*0.65))
      }
   } else {
      def width=max(2.0*z,radius*0.16)
      _arc(cx,cy,radius,width,0.0,PI*2.0,_pack(track))
      def a=phase*PI*2.0
      _arc(cx,cy,radius,width,a,a+PI*(0.65+0.32*sin(time*PI*2.0)),_pack(accent))
   }
}

fn draw_demo(dict state) {
   "Interactive gallery content. Caller owns the persistent state."
   def z=gui.scale()
   gui.text_colored("Dials · drag, Shift for fine control, Home to reset, Enter to type","text_dim")
   gui.layout_row([0.0,0.0,0.0,0.0],6.0*z)
   state["dial_gain"]=knob("dial_gain","Gain",float(state.get("dial_gain",0.48)),0.0,1.0,0.5)
   state["dial_pan"]=knob("dial_pan","Pan",float(state.get("dial_pan",-0.25)),-1.0,1.0,0.0,0,"dot")
   state["dial_steps"]=knob("dial_steps","Voices",float(state.get("dial_steps",5.0)),1.0,8.0,4.0,8,"stepped")
   state["dial_tick"]=knob("dial_tick","Tone",float(state.get("dial_tick",0.65)),0.0,1.0,0.5,0,"tick")
   gui.layout_row([0.0,0.0,0.0],6.0*z)
   state["wheel_vertical"]=wheel("wheel_vertical","Vertical",float(state.get("wheel_vertical",0.6)),0.0,1.0,0.5)
   state["wheel_horizontal"]=wheel("wheel_horizontal","Horizontal",float(state.get("wheel_horizontal",3.0)),0.0,10.0,5.0,11,true)
   arc_progress("dial_progress","Progress",float(state.get("dial_gain",0.48)))
   gui.layout_row([0.0,0.0,0.0,0.0],6.0*z)
   def motion=state.get("dial_motion",true)
   spinner("spinner_arc","Arc","arc",0.0,1.0,motion)
   spinner("spinner_dots","Dots","dots",0.0,1.0,motion)
   spinner("spinner_bars","Bars","bars",0.0,1.0,motion)
   spinner("spinner_static","Reduced motion","arc",0.0,1.0,false)
}
