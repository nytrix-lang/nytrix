;; Interactive data plots. Original Nytrix implementation; API ideas from
;; ImPlot (MIT, https://github.com/epezent/implot), no upstream code vendored.
;; Points are [x,y]; all limits and reported cursor values are in data units.
module core.os.render.viewer.interface.toolkit.plot(draw,draw_demo,fit,tick_values,project,unproject,transform,inverse,valid_number,palette,format_value,format_tick,zoom_bounds,legend)
use core
use core.math (min,max,abs,clamp,pow,log10,floor,ceil,round,sin,cos)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key

fn valid_number(any value) bool {
   if !is_int(value) && !is_float(value) { return false }
   def f64 v=float(value)
   v==v && abs(v)<1e100
}

fn transform(f64 v,str scale="linear") f64 { scale=="log" ? log10(max(1e-100,v)) : v }

fn inverse(f64 v,str scale="linear") f64 { scale=="log" ? float(pow(10.0,clamp(v,-99.0,99.0))) : v }

fn _valid(any v,str scale) bool { valid_number(v) && (scale!="log" || float(v)>0.0) }

fn palette(int i) int {
   def list colors=[[0.32,0.68,0.99],[0.98,0.62,0.28],[0.36,0.81,0.63],[0.75,0.60,0.98],[0.97,0.42,0.52],[0.91,0.82,0.40]]
   def list c=colors[i%colors.len]
   gui.pack_rgba(float(c[0]),float(c[1]),float(c[2]),1.0)
}

fn _rounded(f64 v,int digits) str {
   ;; Round in integer decimal units, then format the digits; the shared
   ;; truncating formatter would label a -0.2 tick as -0.199.
   def int places=max(0,min(9,digits))
   def int scale=int(pow(10.0,float(places)))
   def int total=int(floor(abs(v)*float(scale)+0.5))
   def int whole=int(total/scale),rem=total%scale
   def str sign=v<0.0 && total!=0 ? "-" : ""
   if rem==0 { return sign+to_str(whole) }
   mut str tail=to_str(rem)
   while tail.len<places { tail="0"+tail }
   while str.endswith(tail,"0") { tail=str._substr(tail,0,tail.len-1) }
   sign+to_str(whole)+"."+tail
}

fn format_tick(f64 v,f64 spacing=0.0) str {
   if !valid_number(v) { return "—" }
   def f64 a=abs(v)
   if a==0.0 || (spacing>0.0 && a<spacing*1e-9) { return "0" }
   if a>=10000.0 || a<0.001 {
      def int exponent=floor(log10(a))
      def f64 unit=float(pow(10.0,float(exponent)))
      def int digits=spacing>0.0 ? int(clamp(float(ceil(-log10(spacing/unit)))+2.0,2.0,9.0)) : 3
      return _rounded(v/unit,digits)+"e"+to_str(exponent)
   }
   def int digits=spacing>0.0 ? int(clamp(float(ceil(-log10(spacing)))+2.0,0.0,9.0)) : 3
   _rounded(v,digits)
}

fn format_value(f64 v) str { format_tick(v) }

fn _range(f64 lo,f64 hi,str scale) list<f64> {
   if !_valid(lo,scale) || !_valid(hi,scale) || hi<lo { return scale=="log" ? [1.0,10.0] : [0.0,1.0] }
   def f64 a=transform(lo,scale),b=transform(hi,scale)
   def f64 pad=b>a ? (b-a)*0.05 : (scale=="log" ? 0.5 : max(0.5,abs(a)*0.05))
   [inverse(a-pad,scale),inverse(b+pad,scale)]
}

fn fit(list series,dict options={}) list<f64> {
   "Visible series data extent, padded in the corresponding transformed axis."
   def str xs=to_str(options.get("xscale","linear")),ys=to_str(options.get("yscale","linear"))
   mut f64 xmin=1e100,xmax= -1e100,ymin=1e100,ymax= -1e100
   for item in series {
      if !is_dict(item) || !bool(item.get("visible",true)) { continue }
      def str kind=to_str(item.get("kind","line"))
      if kind=="heatmap" {
         def list box=item.get("bounds",[])
         if box.len==4 && _valid(box[0],xs) && _valid(box[1],xs) && _valid(box[2],ys) && _valid(box[3],ys) {
            xmin=min(xmin,float(box[0])) xmax=max(xmax,float(box[1]))
            ymin=min(ymin,float(box[2])) ymax=max(ymax,float(box[3]))
         }
         continue
      }
      def list points=item.get("points",[])
      def f64 half=kind=="bar" ? max(0.0,float(item.get("width",0.8)))*0.5 : 0.0
      for p in points {
         if !is_list(p) || p.len<2 || !_valid(p[0],xs) || !_valid(p[1],ys) { continue }
         def f64 x=float(p[0]),y=float(p[1])
         xmin=min(xmin,_valid(x-half,xs) ? x-half : x)
         xmax=max(xmax,x+half)
         ymin=min(ymin,y) ymax=max(ymax,y)
         if kind=="bar" {
            def f64 baseline=float(item.get("baseline",0.0))
            if _valid(baseline,ys) { ymin=min(ymin,baseline) ymax=max(ymax,baseline) }
         }
      }
   }
   def list a=_range(xmin,xmax,xs),b=_range(ymin,ymax,ys)
   [float(a[0]),float(a[1]),float(b[0]),float(b[1])]
}

fn tick_values(f64 lo,f64 hi,int count=6,str scale="linear") list<f64> {
   "Bounded 1/2/5 tick locator. Wide log ranges use whole decades."
   mut list<f64> out=[]
   if !_valid(lo,scale) || !_valid(hi,scale) || hi<=lo { return out }
   def f64 a=transform(lo,scale),b=transform(hi,scale)
   def f64 raw=(b-a)/float(max(2,min(12,count))-1)
   if raw<=0.0 { return out }
   def f64 magnitude=float(pow(10.0,float(floor(log10(raw)))))
   def f64 n=raw/magnitude
   ;; A short symmetric range must show more than its zero tick.
   mut f64 step=(n<1.5 ? 1.0 : (n<3.0 ? 2.0 : (n<7.0 ? 5.0 : 10.0)))*magnitude
   if scale=="log" && b-a>=2.0 { step=max(1.0,float(ceil(step))) }
   def f64 start=float(ceil(a/step-0.000000001))*step
   for i in range(32) {
      def f64 t=start+float(i)*step
      if t>b+step*0.00000001 { break }
      if t>=a-step*0.00000001 { out=out.append(inverse(t,scale)) }
   }
   out
}

fn project(list b,list r,f64 x,f64 y,str xs="linear",str ys="linear") list<f64> {
   def f64 a=transform(float(b[0]),xs),c=transform(float(b[2]),ys)
   [float(r[0])+float(r[2])*(transform(x,xs)-a)/max(1e-100,transform(float(b[1]),xs)-a),
      float(r[1])+float(r[3])*(1.0-(transform(y,ys)-c)/max(1e-100,transform(float(b[3]),ys)-c))]
}

fn unproject(list b,list r,f64 x,f64 y,str xs="linear",str ys="linear") list<f64> {
   def f64 u=(x-float(r[0]))/max(1.0,float(r[2])),v=1.0-(y-float(r[1]))/max(1.0,float(r[3]))
   def f64 a=transform(float(b[0]),xs),c=transform(float(b[2]),ys)
   [inverse(a+u*(transform(float(b[1]),xs)-a),xs),inverse(c+v*(transform(float(b[3]),ys)-c),ys)]
}

fn _adjust(f64 lo,f64 hi,f64 anchor,f64 factor,f64 shift,str scale) list<f64> {
   def f64 a=transform(lo,scale),b=transform(hi,scale),span=b-a
   def f64 f=clamp(factor,max(1e-12,abs(a)*1e-13)/max(1e-100,span),1e90/max(1e-100,span))
   def f64 pivot=a+span*anchor
   [inverse(pivot+(a-pivot)*f+shift*span,scale),inverse(pivot+(b-pivot)*f+shift*span,scale)]
}

fn zoom_bounds(list b,f64 x,f64 y,f64 factor,str xs="linear",str ys="linear",f64 dx=0.0,f64 dy=0.0) list<f64> {
   def list a=_adjust(float(b[0]),float(b[1]),x,factor,dx,xs)
   def list c=_adjust(float(b[2]),float(b[3]),y,factor,dy,ys)
   [float(a[0]),float(a[1]),float(c[0]),float(c[1])]
}

fn _valid_bounds(list b,str xs,str ys) bool {
   b.len==4 && _valid(b[0],xs) && _valid(b[1],xs) && _valid(b[2],ys) && _valid(b[3],ys) && float(b[1])>float(b[0]) && float(b[3])>float(b[2])
}

fn _inside(list r,f64 x,f64 y) bool {
   x>=float(r[0]) && y>=float(r[1]) && x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3])
}

fn _clip_line(list r,f64 ax,f64 ay,f64 bx,f64 by,int ink,f64 weight) list {
   ;; Parametric segment clipping keeps outlying values from emitting huge
   ;; GPU triangles. A rejected segment never joins across invalid samples.
   def f64 dx=bx-ax,dy=by-ay
   mut f64 lo=0.0,hi=1.0
   for i in range(4) {
      def f64 p=i==0 ? -dx : (i==1 ? dx : (i==2 ? -dy : dy))
      def f64 q=i==0 ? ax-float(r[0]) : (i==1 ? float(r[0])+float(r[2])-ax : (i==2 ? ay-float(r[1]) : float(r[1])+float(r[3])-ay))
      if abs(p)<1e-30 { if q<0.0 { return [] } }
      else {
         def f64 u=q/p
         if p<0.0 { lo=max(lo,u) } else { hi=min(hi,u) }
         if lo>hi { return [] }
      }
   }
   [ax+lo*dx,ay+lo*dy,ax+hi*dx,ay+hi*dy,ink,weight]
}

fn _rect(list r,f64 x0,f64 y0,f64 x1,f64 y1,int ink) list {
   ;; Snap both edges, not origin and width independently. Neighboring
   ;; heatmap cells then share an exact pixel boundary at fractional DPI.
   def f64 a=float(round(max(float(r[0]),min(x0,x1)))),b=float(round(min(float(r[0])+float(r[2]),max(x0,x1))))
   def f64 c=float(round(max(float(r[1]),min(y0,y1)))),d=float(round(min(float(r[1])+float(r[3]),max(y0,y1))))
   b>a && d>c ? [a,c,b-a,d-c,ink] : []
}

fn _heat_color(f64 v) int {
   def f64 t=clamp(v,0.0,1.0)
   gui.pack_rgba(0.11+0.85*t,0.20+0.56*(1.0-abs(2.0*t-1.0)),0.50+0.42*(1.0-t),1.0)
}

fn _heat_geometry(dict item,list b,list r,str xs,str ys) dict {
   def list box=item.get("bounds",[]),values=item.get("values",[])
   def int rows=int(item.get("rows",0)),cols=int(item.get("cols",0))
   if rows<1 || cols<1 || rows>values.len || cols>values.len/rows || !_valid_bounds(box,xs,ys) { return {} }
   def f64 xmin=float(box[0]),xmax=float(box[1]),ymin=float(box[2]),ymax=float(box[3])
   mut f64 low=1e100,high= -1e100
   for i in range(rows*cols) {
      def any v=values[i]
      if valid_number(v) { low=min(low,float(v)) high=max(high,float(v)) }
   }
   if high<low { return {} }
   low=float(item.get("min",low)) high=float(item.get("max",high))
   def f64 dx=(xmax-xmin)/float(cols),dy=(ymax-ymin)/float(rows)
   def int first_row=max(0,min(rows,floor((float(b[2])-ymin)/dy)))
   def int end_row=max(0,min(rows,ceil((float(b[3])-ymin)/dy)))
   def int first_col=max(0,min(cols,floor((float(b[0])-xmin)/dx)))
   def int end_col=max(0,min(cols,ceil((float(b[1])-xmin)/dx)))
   mut list rects=[]
   for row in range(first_row,end_row) {
      def f64 ya=ymin+float(row)*dy,yb=ya+dy
      for col in range(first_col,end_col) {
         def int index=row*cols+col
         def any value=values[index]
         if !valid_number(value) { continue }
         def f64 xa=xmin+float(col)*dx,xb=xa+dx
         def list p=project(b,r,xa,ya,xs,ys),q=project(b,r,xb,yb,xs,ys)
         def f64 t=high>low ? (float(value)-low)/(high-low) : 0.5
         def list cell=_rect(r,float(p[0]),float(p[1]),float(q[0]),float(q[1]),_heat_color(t))
         if cell.len>0 { rects=rects.append(cell) }
      }
   }
   {"kind":"heatmap","rects":rects,"min":low,"max":high,"box":box,"rows":rows,"cols":cols}
}

fn _point_geometry(dict item,int color,list b,list r,str xs,str ys,f64 z) dict {
   def list points=item.get("points",[])
   def str kind=to_str(item.get("kind","line"))
   def f64 weight=clamp(float(item.get("weight",1.5))*z,1.0,4096.0)
   def f64 radius=clamp(float(item.get("radius",3.0))*z,1.0,64.0*z)
   def f64 half=max(0.0,float(item.get("width",0.8)))*0.5
   ;; Precompute the affine transform in axis space, no temporary projection
   ;; list per point. Geometry is rebuilt only on view/data revision changes.
   def f64 x0=transform(float(b[0]),xs),y0=transform(float(b[2]),ys)
   def f64 sx=float(r[2])/(transform(float(b[1]),xs)-x0),sy=float(r[3])/(transform(float(b[3]),ys)-y0)
   def f64 left=float(r[0]),bottom=float(r[1])+float(r[3])
   def f64 baseline=float(item.get("baseline",0.0))
   def f64 by=bottom-(transform(_valid(baseline,ys) ? baseline : float(b[2]),ys)-y0)*sy
   mut f64 ax=0.0,ay=0.0
   mut bool previous=false
   mut list lines=[],rects=[],marks=[],hits=[]
   for i in range(points.len) {
      def any p=points[i]
      if !is_list(p) || p.len<2 || !_valid(p[0],xs) || !_valid(p[1],ys) { previous=false continue }
      def f64 vx=float(p[0]),vy=float(p[1])
      def f64 x=left+(transform(vx,xs)-x0)*sx,y=bottom-(transform(vy,ys)-y0)*sy
      if kind=="line" && previous {
         def list stroke=_clip_line(r,ax,ay,x,y,color,weight)
         if stroke.len>0 { lines=lines.append(stroke) }
      } elif kind=="bar" {
         def f64 a=left+(transform(xs=="log" ? max(float(b[0]),vx-half) : vx-half,xs)-x0)*sx
         def f64 c=left+(transform(vx+half,xs)-x0)*sx
         def list rect=_rect(r,a,by,c,y,color)
         if rect.len>0 { rects=rects.append(rect) }
      }
      if _inside(r,x,y) {
         if kind=="scatter" { marks=marks.append([x,y]) }
         hits=hits.append([x,y,i])
      }
      ax=x ay=y previous=true
   }
   {"kind":kind,"lines":lines,"rects":rects,"marks":marks,"hits":hits,"color":color,"radius":radius}
}

fn _build_geometry(list series,dict hidden,list b,list r,str xs,str ys,f64 z) list {
   mut list out=[]
   for i in range(series.len) {
      def dict item=series[i]
      if bool(hidden.get(to_str(i),false)) || !bool(item.get("visible",true)) { out=out.append({}) continue }
      def dict geom=item.get("kind","line")=="heatmap" ? _heat_geometry(item,b,r,xs,ys) : _point_geometry(item,int(item.get("color",palette(i))),b,r,xs,ys,z)
      out=out.append(geom)
   }
   out
}

fn _paint_data(list geometry) {
   ;; Heatmaps lie beneath point data; all other items use caller order.
   for layer in range(2) {
      for geom in geometry {
         if geom.len==0 || ((layer==0)!=(geom.get("kind","")=="heatmap")) { continue }
         for rect in geom.get("rects",[]) { _=gui.paint_rect(float(rect[0]),float(rect[1]),float(rect[2]),float(rect[3]),int(rect[4])) }
         def list lines=geom.get("lines",[])
         if lines.len>0 { _=gui.paint_lines(lines) }
         def f64 radius=float(geom.get("radius",3.0))
         for p in geom.get("marks",[]) {
            _=gui.paint_rounded_rect(float(p[0])-radius,float(p[1])-radius,radius*2.0,radius*2.0,radius,int(geom["color"]))
         }
      }
   }
}

fn _pick(list geometry,list series,list cursor,f64 mx,f64 my,f64 z) dict {
   mut dict nearest={},heat={}
   mut f64 best=1e100
   for i in range(geometry.len) {
      def dict geom=geometry[i],item=series[i]
      if geom.len==0 { continue }
      if geom.get("kind","")=="heatmap" {
         def list box=geom["box"]
         def f64 x=float(cursor[0]),y=float(cursor[1])
         if x>=float(box[0]) && x<float(box[1]) && y>=float(box[2]) && y<float(box[3]) {
            def int rows=int(geom["rows"]),cols=int(geom["cols"])
            def int col=min(cols-1,int((x-float(box[0]))/(float(box[1])-float(box[0]))*float(cols)))
            def int row=min(rows-1,int((y-float(box[2]))/(float(box[3])-float(box[2]))*float(rows)))
            def int index=row*cols+col
            def any v=item["values"][index]
            if valid_number(v) { heat={"name":item.get("name","Heatmap"),"index":index,"x":x,"y":y,"value":float(v),"distance":0.0} }
         }
      } else {
         for p in geom.get("hits",[]) {
            def f64 x=float(p[0]),y=float(p[1])
            def f64 d=(x-mx)*(x-mx)+(y-my)*(y-my)
            if d<best {
               def int index=int(p[2])
               def list value=item["points"][index]
               best=d nearest={"name":item.get("name","Series"),"index":index,"x":float(value[0]),"y":float(value[1]),"px":x,"py":y,"distance":d}
            }
         }
      }
   }
   heat.len>0 && best>144.0*z*z ? heat : nearest
}

fn legend(list series,dict hidden,f64 z) {
   if series.len<=1 { return }
   def int columns=gui.remaining_w()>=600.0*z ? 3 : (gui.remaining_w()>=340.0*z ? 2 : 1)
   for i in range(series.len) {
      if i%columns==0 {
         def int count=min(columns,series.len-i)
         if count==2 { gui.layout_row([0.0,0.0],6.0*z) }
         elif count==3 { gui.layout_row([0.0,0.0,0.0],6.0*z) }
      }
      def dict item=series[i]
      def str index=to_str(i)
      if !bool(item.get("visible",true)) { gui.begin_disabled() }
      def str label=to_str(item.get("name","Series "+to_str(i+1)))
      def bool show=gui.checkbox("series"+index,label,!bool(hidden.get(index,false)) && bool(item.get("visible",true)))
      if !bool(item.get("visible",true)) { gui.end_disabled() }
      else { hidden[index]=!show }
      def list r=gui.last_item_rect()
      def list size=gui.measure_flex_text(label,{})
      def f64 swatch=float(r[0])+min(max(0.0,float(r[2])-10.0*z),32.0*z+float(size[0]))
      _=gui.paint_rect(swatch,float(r[1])+float(r[3])*0.5-3.0*z,6.0*z,6.0*z,int(item.get("color",palette(i))))
   }
}

fn _visible_series(list series,dict hidden) list {
   mut list out=[]
   for i in range(series.len) {
      def dict item=series[i]
      if bool(item.get("visible",true)) && !bool(hidden.get(to_str(i),false)) { out=out.append(item) }
   }
   out
}

fn draw(str id,dict state,list series,dict options={},f64 height=260.0) dict {
   "Render a caller-owned plot. Options: title, xlabel, ylabel, xscale/yscale (linear/log), bounds, revision (increment on data/style changes to cache geometry). Fit/reset and navigation have accessible controls."
   gui.push_id(id)
   def f64 z=gui.scale()
   def str xs=to_str(options.get("xscale","linear")),ys=to_str(options.get("yscale","linear"))
   def dict hidden=state.get("hidden",{})
   state["hidden"]=hidden
   def list active=_visible_series(series,hidden)
   mut list b=state.get("bounds",[])
   def bool changed=state.get("xscale","")!=xs || state.get("yscale","")!=ys
   if changed || !_valid_bounds(b,xs,ys) {
      def list initial=options.get("bounds",[])
      b=_valid_bounds(initial,xs,ys) ? initial : fit(active,options)
   }
   state["xscale"]=xs state["yscale"]=ys
   if to_str(options.get("title",""))!="" { gui.text(to_str(options["title"])) }
   ;; Keyboard/a11y access for navigation without relying on pointer gestures.
   gui.layout_row([0.0,0.0,0.0,0.0],4.0*z)
   if gui.button("fit","Fit") { b=fit(active,options) }
   if gui.button("reset","Reset") {
      def list initial=options.get("bounds",[])
      b=_valid_bounds(initial,xs,ys) ? initial : fit(active,options)
   }
   if gui.button("zoomIn","+") { b=zoom_bounds(b,0.5,0.5,0.8,xs,ys) }
   if gui.button("zoomOut","-") { b=zoom_bounds(b,0.5,0.5,1.25,xs,ys) }
   legend(series,hidden,z)
   gui.spacer_px(max(136.0,height)*z)
   def list box=gui.last_item_rect()
   def f64 x=float(box[0]),y=float(box[1]),w=float(box[2]),h=float(box[3])
   def f64 margin=min(64.0*z,w*0.24),bottom=34.0*z
   def list r=[x+margin,y+8.0*z,max(1.0,w-margin-12.0*z),max(1.0,h-bottom-8.0*z)]
   state["rect"]=r
   _=gui.register_wheel_region(r)
   def bool hover=gui.item_hovered()
   ;; Canvas button owns primary press and is a focusable accessible region.
   ;; Its background is immediately replaced by the plot painter.
   _=gui.button_at("canvas","",r,nil,false,false,false,"Plot canvas: drag to pan, wheel to zoom, arrows to pan")
   def str focus=gui.last_item_id()
   def list mouse=gui.mouse_xy(),press=gui.mouse_press_xy()
   def f64 mx=float(mouse[0]),my=float(mouse[1])
   def bool over=hover && _inside(r,mx,my) && !gui.any_popup_open()
   def int seq=gui.mouse_press_seq()
   if seq!=int(state.get("press",-1)) {
      state["press"]=seq
      state["drag"]=over && gui.mouse_down() && _inside(r,float(press[0]),float(press[1]))
      state["last"]=press
   }
   if !gui.mouse_down() { state["drag"]=false }
   if bool(state.get("drag",false)) {
      def list last=state.get("last",mouse)
      b=zoom_bounds(b,0.5,0.5,1.0,xs,ys,(float(last[0])-mx)/float(r[2]),(my-float(last[1]))/float(r[3]))
      state["last"]=mouse
   }
   if over {
      def list scroll=gui.mouse_scroll_delta()
      def f64 wheel=float(scroll[1])
      if wheel!=0.0 { b=zoom_bounds(b,(mx-float(r[0]))/float(r[2]),1.0-(my-float(r[1]))/float(r[3]),float(pow(0.8,clamp(wheel,-8.0,8.0))),xs,ys) }
   }
   if gui.focused_id()==focus {
      def f64 dx=(gui.key_pressed(key.KEY_RIGHT) ? 0.1 : 0.0)-(gui.key_pressed(key.KEY_LEFT) ? 0.1 : 0.0)
      def f64 dy=(gui.key_pressed(key.KEY_UP) ? 0.1 : 0.0)-(gui.key_pressed(key.KEY_DOWN) ? 0.1 : 0.0)
      if dx!=0.0 || dy!=0.0 { b=zoom_bounds(b,0.5,0.5,1.0,xs,ys,dx,dy) }
   }
   if !_valid_bounds(b,xs,ys) { b=fit(active,options) }
   state["bounds"]=b
   gui.push_clip_rect(box)
   _=gui.paint_rect(x,y,w,h,gui.theme_color_u32("window"))
   def int grid=gui.theme_color_u32("border"),ink=gui.theme_color_u32("text_dim")
   def list xt=tick_values(float(b[0]),float(b[1]),int(max(2.0,float(r[2])/(76.0*z))),xs)
   def list yt=tick_values(float(b[2]),float(b[3]),int(max(2.0,float(r[3])/(36.0*z))),ys)
   def f64 dx=xs=="linear" && xt.len>1 ? float(xt[1])-float(xt[0]) : 0.0
   def f64 dy=ys=="linear" && yt.len>1 ? float(yt[1])-float(yt[0]) : 0.0
   for t in xt {
      def list p=project(b,r,float(t),float(b[2]),xs,ys)
      def f64 px=float(p[0])
      _=gui.paint_line(px,float(r[1]),px,float(r[1])+float(r[3]),grid,1.0)
      def str label=format_tick(float(t),dx)
      gui.paint_text(clamp(px-float(label.len)*3.1*z,x,x+w-float(label.len)*6.2*z),float(r[1])+float(r[3])+3.0*z,label,ink,true)
   }
   for t in yt {
      def list p=project(b,r,float(b[0]),float(t),xs,ys)
      def f64 py=float(p[1])
      _=gui.paint_line(float(r[0]),py,float(r[0])+float(r[2]),py,grid,1.0)
      gui.paint_text(x+3.0*z,py-7.0*z,format_tick(float(t),dy),ink,true)
   }
   gui.paint_text(x+3.0*z,y,to_str(options.get("ylabel","Y"))+(ys=="log" ? " log" : ""),ink,true)
   gui.paint_text(x+margin,y+h-14.0*z,to_str(options.get("xlabel","X"))+(xs=="log" ? " log" : ""),ink,true)
   gui.push_clip_rect(r)
   def list signature=[options.get("revision",nil),b,r,xs,ys,clone(hidden),z]
   mut list geometry=state.get("geometry",[])
   if !options.contains("revision") || state.get("geometry_key",[])!=signature || geometry.len!=series.len {
      geometry=_build_geometry(series,hidden,b,r,xs,ys,z)
      if options.contains("revision") { state["geometry"]=geometry state["geometry_key"]=signature }
   }
   _paint_data(geometry)
   def list cursor=over ? unproject(b,r,mx,my,xs,ys) : []
   def dict nearest=over ? _pick(geometry,series,cursor,mx,my,z) : {}
   def f64 best=float(nearest.get("distance",1e100))
   if over {
      _=gui.paint_line(mx,float(r[1]),mx,float(r[1])+float(r[3]),ink,1.0)
      _=gui.paint_line(float(r[0]),my,float(r[0])+float(r[2]),my,ink,1.0)
      if nearest.contains("px") && best<=144.0*z*z {
         _=gui.paint_rounded_rect(float(nearest["px"])-4.0*z,float(nearest["py"])-4.0*z,8.0*z,8.0*z,4.0*z,gui.theme_color_u32("text"))
      }
   }
   gui.pop_clip_rect()
   if gui.focused_id()==focus {
      def int edge=gui.theme_color_u32("accent")
      def f64 lx=float(r[0]),ly=float(r[1]),rx=lx+float(r[2]),ry=ly+float(r[3])
      _=gui.paint_line(lx,ly,rx,ly,edge,2.0*z) _=gui.paint_line(rx,ly,rx,ry,edge,2.0*z)
      _=gui.paint_line(rx,ry,lx,ry,edge,2.0*z) _=gui.paint_line(lx,ry,lx,ly,edge,2.0*z)
   }
   gui.pop_clip_rect()
   state["cursor"]=cursor
   state["nearest"]=nearest
   if nearest.len>0 {
      gui.text_colored(to_str(nearest["name"])+"  x "+format_value(float(nearest["x"]))+"  y "+format_value(float(nearest["y"]))+(nearest.contains("value") ? "  value "+format_value(float(nearest["value"])) : ""),"text_dim")
   } elif over {
      gui.text_colored("Cursor: "+format_value(float(cursor[0]))+", "+format_value(float(cursor[1])),"text_dim")
   } else { gui.text_colored("Drag to pan · Wheel to zoom · Fit to data","text_dim") }
   for i in range(geometry.len) {
      def dict geom=geometry[i]
      if geom.get("kind","")!="heatmap" { continue }
      gui.text_colored(to_str(series[i].get("name","Heatmap"))+" · "+format_value(float(geom["min"]))+" to "+format_value(float(geom["max"])),"text_dim")
      gui.spacer_px(8.0*z)
      def list bar=gui.last_item_rect()
      def f64 step=float(bar[2])/48.0
      for j in range(48) {
         _=gui.paint_rect(float(bar[0])+step*float(j),float(bar[1]),step+0.5,float(bar[3]),_heat_color(float(j)/47.0))
      }
   }
   gui.pop_id()
   state
}

fn draw_demo(dict state,f64 preferred_height=0.0) {
   if !state.contains("plot_demo_data") {
      mut list a=[],b=[],samples=[],bars=[],heat=[],response=[]
      for i in range(129) {
         def f64 x=float(i)/16.0
         a=a.append([x,sin(x*2.0)])
         b=b.append([x,0.55*cos(x*3.0)])
         if i%16==0 { samples=samples.append([x,sin(x*2.0)]) bars=bars.append([x,abs(sin(x))]) }
      }
      for row in range(24) {
         for col in range(32) { heat=heat.append(sin(float(col)*0.23)*cos(float(row)*0.31)) }
      }
      for i in range(129) {
         def f64 hz=float(pow(10.0,1.0+3.0*float(i)/128.0))
         response=response.append([hz,-10.0*log10(1.0+(hz/1000.0)*(hz/1000.0))])
      }
      state["plot_demo_data"]=[[{"name":"Sine","kind":"line","points":a},{"name":"Cosine","kind":"line","points":b},{"name":"Samples","kind":"scatter","points":samples}],[{"name":"Magnitude","kind":"bar","points":bars,"width":0.65}],[{"name":"sin(x) cos(y)","kind":"heatmap","rows":24,"cols":32,"bounds":[0.0,8.0,0.0,6.0],"values":heat}],[{"name":"1 kHz low-pass","kind":"line","points":response}]]
      state["plot_demo_view"]=[dict(16),dict(16),dict(16),dict(16)]
   }
   def int mode=gui.combo_box("plotDemoKind","Data",["Line + scatter","Bars","Heatmap","Log response"],int(state.get("plot_demo_kind",0)))
   state["plot_demo_kind"]=mode
   def list data=state["plot_demo_data"],views=state["plot_demo_view"]
   gui.text_colored("Computed sample functions · inspect the actual values","text_dim")
   ;; Reserve controls, legend, readout and gallery usage link, while making
   ;; useful use of the larger desktop canvas. Short windows remain scrollable.
   def f64 z=gui.scale()
   def f64 room=gui.remaining_h((mode==2 ? 174.0 : 140.0)*z)
   def f64 height=preferred_height>0.0 ? clamp(min(gui.remaining_w()*0.56/z,preferred_height),180.0,430.0) : clamp(min(gui.remaining_w()*0.56,room)/z,180.0,430.0)
   _=draw("plotDemo",views[mode],data[mode],{"xlabel":mode==3 ? "Hz" : "X","ylabel":mode==3 ? "dB" : "Y","xscale":mode==3 ? "log" : "linear","revision":1},height)
}
