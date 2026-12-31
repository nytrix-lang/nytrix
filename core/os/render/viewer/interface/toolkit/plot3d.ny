;; Interactive orthographic 3D data plots. API inspiration: ImPlot3D
;; (MIT, https://github.com/brenocq/implot3d); independently implemented.
;; Geometry is projected in data coordinates and submitted far-to-near
;; through the ordered GUI painter. No scene renderer or imported meshes.
module core.os.render.viewer.interface.toolkit.plot3d(draw,draw_demo,fit,project,depth_order)
use core
use core.math (min,max,abs,clamp,sin,cos,pow)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.plot as plot
use core.os.render.window.consts as key

def f64 PI=3.141592653589793

fn _valid(any p,list scales) bool {
   if !is_list(p) || p.len<3 { return false }
   for i in range(3) {
      if !plot.valid_number(p[i]) || (scales[i]=="log" && float(p[i])<=0.0) { return false }
   }
   true
}

fn _scales(dict options) list<str> {
   [to_str(options.get("xscale","linear")),to_str(options.get("yscale","linear")),to_str(options.get("zscale","linear"))]
}

fn fit(list series,dict options={}) list<f64> {
   "Padded bounds [xmin,xmax,ymin,ymax,zmin,zmax] in real data units."
   def list scales=_scales(options)
   mut list<f64> lo=[1e100,1e100,1e100]
   mut list<f64> hi=[-1e100,-1e100,-1e100]
   for item in series {
      if !is_dict(item) || !bool(item.get("visible",true)) { continue }
      for p in item.get("points",[]) {
         if !_valid(p,scales) { continue }
         for j in range(3) {
            def f64 v=float(p[j])
            lo[j]=min(lo[j],v) hi[j]=max(hi[j],v)
         }
      }
   }
   mut list<f64> b=[]
   for i in range(3) {
      def str sc=scales[i]
      if hi[i]<lo[i] {
         b=b.append(sc=="log" ? 1.0 : -1.0).append(sc=="log" ? 10.0 : 1.0)
      } else {
         def f64 a=plot.transform(lo[i],sc),c=plot.transform(hi[i],sc)
         def f64 pad=c>a ? 0.05*(c-a) : (sc=="log" ? 0.5 : max(0.5,0.05*abs(a)))
         b=b.append(plot.inverse(a-pad,sc)).append(plot.inverse(c+pad,sc))
      }
   }
   b
}

fn _bounds_ok(list b,list scales) bool {
   if b.len!=6 { return false }
   for i in range(3) {
      def any lo=b[i*2],hi=b[i*2+1]
      if !plot.valid_number(lo) || !plot.valid_number(hi) || float(hi)<=float(lo) || (scales[i]=="log" && float(lo)<=0.0) { return false }
   }
   true
}

fn _camera(list b,list r,list scales,f64 azimuth,f64 elevation,f64 zoom,f64 panx,f64 pany,bool equal=false) list<f64> {
   ;; A unit cube in normalized axis space. Equal units opt-in preserves
   ;; ratios of the transformed axis spans rather than stretching each axis.
   mut list<f64> spans=[]
   mut f64 largest=0.0
   for i in range(3) {
      def str sc=scales[i]
      def f64 span=plot.transform(float(b[i*2+1]),sc)-plot.transform(float(b[i*2]),sc)
      spans=spans.append(span)
      largest=max(largest,span)
   }
   def f64 ca=cos(azimuth),sa=sin(azimuth),ce=cos(elevation),se=sin(elevation)
   def f64 ax=equal ? spans[0]/largest : 1.0,ay=equal ? spans[1]/largest : 1.0,az=equal ? spans[2]/largest : 1.0
   def f64 extent_x=max(0.001,abs(ca)*ax+abs(sa)*ay)
   def f64 extent_y=max(0.001,abs(se*sa)*ax+abs(se*ca)*ay+abs(ce)*az)
   def f64 s=0.88*min(float(r[2])/(2.0*extent_x),float(r[3])/(2.0*extent_y))*zoom
   [float(r[0])+float(r[2])*(0.5+panx),float(r[1])+float(r[3])*(0.5+pany),s,ca,sa,ce,se,ax,ay,az]
}

fn _project(list p,list b,list scales,list cam) list<f64> {
   def f64 lx=plot.transform(float(b[0]),scales[0]),ly=plot.transform(float(b[2]),scales[1]),lz=plot.transform(float(b[4]),scales[2])
   def f64 x=(2.0*(plot.transform(float(p[0]),scales[0])-lx)/(plot.transform(float(b[1]),scales[0])-lx)-1.0)*float(cam[7])
   def f64 y=(2.0*(plot.transform(float(p[1]),scales[1])-ly)/(plot.transform(float(b[3]),scales[1])-ly)-1.0)*float(cam[8])
   def f64 z=(2.0*(plot.transform(float(p[2]),scales[2])-lz)/(plot.transform(float(b[5]),scales[2])-lz)-1.0)*float(cam[9])
   def f64 side=float(cam[3])*x-float(cam[4])*y
   def f64 forward=float(cam[4])*x+float(cam[3])*y
   ;; Positive depth is closer to the viewer. Camera up remains world +Z
   ;; at zero elevation. Orthographic projection keeps measured axes linear.
   def f64 up=float(cam[5])*z-float(cam[6])*forward
   def f64 depth=float(cam[5])*forward+float(cam[6])*z
   [float(cam[0])+float(cam[2])*side,float(cam[1])-float(cam[2])*up,depth]
}

fn project(list point,list bounds,list rect,f64 azimuth=0.65,f64 elevation=0.5,f64 zoom=1.0,dict options={}) list<f64> {
   "Return [screen x,screen y,camera depth] from a data-space point."
   def list scales=_scales(options)
   if !_valid(point,scales) || !_bounds_ok(bounds,scales) { return [] }
   _project(point,bounds,scales,_camera(bounds,rect,scales,azimuth,elevation,zoom,0.0,0.0,bool(options.get("equal_units",false))))
}

fn depth_order(list depths) list<int> {
   "Stable far-to-near ordering. Iterative merge sort compares real depths."
   mut list<int> src=[]
   mut list<int> dst=[]
   def int n=depths.len
   for i in range(n) { src=src.append(i) dst=dst.append(i) }
   mut int width=1
   while width<n {
      mut int begin=0
      while begin<n {
         def int middle=min(n,begin+width),end=min(n,begin+2*width)
         mut int a=begin,c=middle,out=begin
         while out<end {
            if a<middle && (c>=end || float(depths[src[a]])<=float(depths[src[c]])) {
               dst[out]=src[a] a+=1
            } else { dst[out]=src[c] c+=1 }
            out+=1
         }
         begin=end
      }
      def list<int> temp=src
      src=dst dst=temp width*=2
   }
   src
}

fn _surface_color(f64 t) int {
   def f64 u=clamp(t,0.0,1.0)
   gui.pack_rgba(0.10+0.74*u,0.36+0.39*(1.0-abs(2.0*u-1.0)),0.80-0.44*u,1.0)
}

fn _visible(any p,list b,list scales) bool {
   if !_valid(p,scales) { return false }
   ;; Coordinates outside explicit limits do not contribute primitive vertices.
   for i in range(3) { if float(p[i])<float(b[i*2]) || float(p[i])>float(b[i*2+1]) { return false } }
   true
}

fn _triangle(list projected,list colors,int a,int b,int c) list {
   def list p=projected[a],q=projected[b],r=projected[c]
   if p.len==0 || q.len==0 || r.len==0 { return [] }
   mut list out=[]
   out=out.append(0).append((float(p[2])+float(q[2])+float(r[2]))/3.0)
   out=out.append(float(p[0])).append(float(p[1])).append(int(colors[a]))
   out=out.append(float(q[0])).append(float(q[1])).append(int(colors[b]))
   out.append(float(r[0])).append(float(r[1])).append(int(colors[c]))
}

fn _geometry(list series,list b,list scales,list cam,dict hidden,f64 z) dict {
   mut list faces=[],depths=[],hits=[]
   for si in range(series.len) {
      def dict item=series[si]
      if bool(hidden.get(to_str(si),false)) || !bool(item.get("visible",true)) { continue }
      def str kind=to_str(item.get("kind","line"))
      def list points=item.get("points",[])
      def int color=int(item.get("color",plot.palette(si)))
      mut list projected=[]
      mut list<int> colors=[]
      def f64 z0=plot.transform(float(b[4]),scales[2]),zspan=plot.transform(float(b[5]),scales[2])-z0
      for i in range(points.len) {
         def any p=points[i]
         if !_visible(p,b,scales) { projected=projected.append([]) colors=colors.append(color) continue }
         def list q=_project(p,b,scales,cam)
         projected=projected.append(q)
         colors=colors.append(kind=="surface" && !item.contains("color") ? _surface_color((plot.transform(float(p[2]),scales[2])-z0)/zspan) : color)
         ;; A point reference is retained for picking; never interpolated or
         ;; synthesized when the user asks for an actual source sample.
         hits=hits.append([float(q[0]),float(q[1]),float(q[2]),si,i])
      }
      if kind=="surface" {
         def int rows=int(item.get("rows",0)),cols=int(item.get("cols",0))
         if rows<2 || cols<2 || rows>points.len || cols>points.len/rows { continue }
         for row in range(rows-1) {
            for col in range(cols-1) {
               def int a=row*cols+col,c=a+cols
               def list t=_triangle(projected,colors,a,a+1,c+1)
               if t.len>0 { faces=faces.append(t) depths=depths.append(float(t[1])) }
               def list u=_triangle(projected,colors,a,c+1,c)
               if u.len>0 { faces=faces.append(u) depths=depths.append(float(u[1])) }
            }
         }
      } elif kind=="scatter" {
         def f64 radius=clamp(float(item.get("radius",3.0))*z,1.0,64.0*z)
         for q in projected {
            if q.len==0 { continue }
            faces=faces.append([2,float(q[2]),float(q[0]),float(q[1]),color,radius])
            depths=depths.append(float(q[2]))
         }
      } else {
         def f64 weight=clamp(float(item.get("weight",1.6))*z,1.0,4096.0)
         for i in range(1,projected.len) {
            def list p=projected[i-1],q=projected[i]
            if p.len==0 || q.len==0 { continue }
            def f64 depth=(float(p[2])+float(q[2]))*0.5
            faces=faces.append([1,depth,float(p[0]),float(p[1]),float(q[0]),float(q[1]),color,weight])
            depths=depths.append(depth)
         }
      }
   }
   def list<int> order=depth_order(depths)
   {"faces":faces,"order":order,"hits":hits,"batches":_batches(faces,order)}
}

fn _inside(list r,f64 x,f64 y) bool {
   x>=float(r[0]) && y>=float(r[1]) && x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3])
}

fn _back_grid(list b,list scales,list cam,f64 z) {
   def int grid=gui.theme_color_u32("border"),edge=gui.theme_color_u32("text_dim",0.6)
   ;; Pick the far endpoint on each axis using camera depth. The three
   ;; rear planes and their grid lines are drawn before data primitives.
   mut list<f64> back=[]
   def list center=[plot.inverse((plot.transform(float(b[0]),scales[0])+plot.transform(float(b[1]),scales[0]))*0.5,scales[0]),
      plot.inverse((plot.transform(float(b[2]),scales[1])+plot.transform(float(b[3]),scales[1]))*0.5,scales[1]),
      plot.inverse((plot.transform(float(b[4]),scales[2])+plot.transform(float(b[5]),scales[2]))*0.5,scales[2])]
   for i in range(3) {
      def list a=clone(center),c=clone(center)
      a[i]=float(b[i*2]) c[i]=float(b[i*2+1])
      def list p=_project(a,b,scales,cam),q=_project(c,b,scales,cam)
      back=back.append(float(p[2])<float(q[2]) ? float(a[i]) : float(c[i]))
   }
   for plane in range(3) {
      def int j=(plane+1)%3,k=(plane+2)%3
      for axis in [j,k] {
         def int ai=int(axis),other=ai==j ? k : j
         def list tick=plot.tick_values(float(b[ai*2]),float(b[ai*2+1]),5,scales[ai])
         for t in tick {
            def list a=clone(back),c=clone(back)
            a[ai]=float(t) c[ai]=float(t)
            a[other]=float(b[other*2]) c[other]=float(b[other*2+1])
            def list p=_project(a,b,scales,cam),q=_project(c,b,scales,cam)
            _=gui.paint_line(float(p[0]),float(p[1]),float(q[0]),float(q[1]),grid,1.0)
         }
      }
   }
   ;; Box outline, with the three labelled axes at the near-facing corners.
   for i in range(8) {
      for j in range(3) {
         def int bit=1<<j
         if (i&bit)!=0 { continue }
         def int k=i|bit
         def list a=[float(b[(i&1)!=0 ? 1 : 0]),float(b[(i&2)!=0 ? 3 : 2]),float(b[(i&4)!=0 ? 5 : 4])]
         def list c=[float(b[(k&1)!=0 ? 1 : 0]),float(b[(k&2)!=0 ? 3 : 2]),float(b[(k&4)!=0 ? 5 : 4])]
         def list p=_project(a,b,scales,cam),q=_project(c,b,scales,cam)
         _=gui.paint_line(float(p[0]),float(p[1]),float(q[0]),float(q[1]),edge,max(1.0,z))
      }
   }
}

fn _labels(list b,list scales,list cam,list r,dict options,f64 z) {
   def int ink=gui.theme_color_u32("text_dim")
   def list names=[to_str(options.get("xlabel","X")),to_str(options.get("ylabel","Y")),to_str(options.get("zlabel","Z"))]
   ;; For each axis choose the projected edge whose midpoint is furthest
   ;; from the plot center; outward tick labels avoid the data interior.
   for axis in range(3) {
      def int j=(axis+1)%3,k=(axis+2)%3
      mut list origin=[]
      mut f64 best= -1.0
      for jside in range(2) {
         for kside in range(2) {
            mut list a=[float(b[0]),float(b[2]),float(b[4])]
            a[j]=float(b[j*2+jside]) a[k]=float(b[k*2+kside])
            def list c=clone(a)
            c[axis]=float(b[axis*2+1])
            def list p=_project(a,b,scales,cam),q=_project(c,b,scales,cam)
            def f64 dx=(float(p[0])+float(q[0]))*0.5-float(cam[0]),dy=(float(p[1])+float(q[1]))*0.5-float(cam[1])
            def f64 d=dx*dx+dy*dy
            if d>best { best=d origin=a }
         }
      }
      def list end=clone(origin)
      end[axis]=float(b[axis*2+1])
      def list a=_project(origin,b,scales,cam),c=_project(end,b,scales,cam)
      def f64 mx=(float(a[0])+float(c[0]))*0.5,my=(float(a[1])+float(c[1]))*0.5
      def f64 dx=mx-float(cam[0]),dy=my-float(cam[1])
      def f64 length=max(1.0,float(__flt_sqrt(dx*dx+dy*dy)))
      def f64 nx=dx/length,ny=dy/length
      def list ts=plot.tick_values(float(b[axis*2]),float(b[axis*2+1]),5,scales[axis])
      def f64 spacing=scales[axis]=="linear" && ts.len>1 ? float(ts[1])-float(ts[0]) : 0.0
      for t in ts {
         def list p=clone(origin)
         p[axis]=float(t)
         def list q=_project(p,b,scales,cam)
         def f64 x=float(q[0]),y=float(q[1])
         _=gui.paint_line(x,y,x+nx*4.0*z,y+ny*4.0*z,ink,1.0)
         def str caption=plot.format_tick(float(t),spacing)
         gui.paint_text(x+nx*11.0*z-float(caption.len)*3.0*z,y+ny*11.0*z-6.0*z,caption,ink,true)
      }
      def str label=names[axis]+(scales[axis]=="log" ? " log" : "")
      gui.paint_text(mx+nx*26.0*z-float(label.len)*3.0*z,my+ny*26.0*z-6.0*z,label,gui.theme_color_u32("text"),true)
   }
}

fn _batches(list faces,list order) list {
   mut list batches=[],vertices=[],lines=[]
   ;; Immutable cached batches. Split triangle payloads below the backend's
   ;; 8192-vertex limit and preserve painter order across primitive kinds.
   for index in order {
      def list p=faces[int(index)]
      def int kind=int(p[0])
      if vertices.len>0 && (kind!=0 || vertices.len>=24300) { batches=batches.append([0,vertices]) vertices=[] }
      if lines.len>0 && (kind!=1 || lines.len>=16384) { batches=batches.append([1,lines]) lines=[] }
      if kind==0 {
         for i in range(3) {
            def int pos=2+i*3
            vertices=vertices.append(float(p[pos])).append(float(p[pos+1])).append(int(p[pos+2]))
         }
      } elif kind==1 {
         lines=lines.append([float(p[2]),float(p[3]),float(p[4]),float(p[5]),int(p[6]),float(p[7])])
      } else {
         batches=batches.append([2,p])
      }
   }
   if vertices.len>0 { batches=batches.append([0,vertices]) }
   if lines.len>0 { batches=batches.append([1,lines]) }
   batches
}

fn _paint_geometry(dict geom) {
   for batch in geom["batches"] {
      def int kind=int(batch[0])
      def list p=batch[1]
      if kind==0 { _=gui.paint_triangles(p) }
      elif kind==1 { _=gui.paint_lines(p) }
      else {
         def f64 radius=float(p[5])
         _=gui.paint_rounded_rect(float(p[2])-radius,float(p[3])-radius,2.0*radius,2.0*radius,radius,int(p[4]))
      }
   }
}

fn _active(list series,dict hidden) list {
   mut list out=[]
   for i in range(series.len) {
      def dict item=series[i]
      if bool(item.get("visible",true)) && !bool(hidden.get(to_str(i),false)) { out=out.append(item) }
   }
   out
}

fn draw(str id,dict state,list series,dict options={},f64 height=300.0) dict {
   "Plot [x,y,z] points, line/scatter/surface series. Surfaces are row-major points with rows/cols. Caller may set options.revision to cache immutable input geometry; increment it when data/styles change."
   gui.push_id(id)
   def f64 z=gui.scale()
   def list scales=_scales(options)
   def dict hidden=state.get("hidden",{})
   state["hidden"]=hidden
   mut list b=state.get("bounds",[])
   def list initial=options.get("bounds",[])
   if state.get("scales",[])!=scales || !_bounds_ok(b,scales) {
      b=_bounds_ok(initial,scales) ? initial : fit(_active(series,hidden),options)
   }
   state["scales"]=scales
   mut f64 az=float(state.get("azimuth",0.65)),el=float(state.get("elevation",0.5)),zoom=float(state.get("zoom",1.0))
   mut f64 panx=float(state.get("panx",0.0)),pany=float(state.get("pany",0.0))
   if to_str(options.get("title",""))!="" { gui.text(to_str(options["title"])) }
   gui.layout_row([0.0,0.0,0.0,0.0],4.0*z)
   if gui.button("fit","Fit") { b=fit(_active(series,hidden),options) zoom=1.0 panx=0.0 pany=0.0 }
   if gui.button("reset","Reset") {
      b=_bounds_ok(initial,scales) ? initial : fit(_active(series,hidden),options)
      az=0.65 el=0.5 zoom=1.0 panx=0.0 pany=0.0
   }
   if gui.button("zoomIn","+") { zoom=min(8.0,zoom*1.25) }
   if gui.button("zoomOut","-") { zoom=max(0.25,zoom*0.8) }
   def bool pan=gui.checkbox("panMode","Pan (drag)",bool(state.get("panMode",false)))
   state["panMode"]=pan
   plot.legend(series,hidden,z)
   gui.spacer_px(max(180.0,height)*z)
   def list box=gui.last_item_rect()
   def list r=[float(box[0])+30.0*z,float(box[1])+30.0*z,max(1.0,float(box[2])-60.0*z),max(1.0,float(box[3])-60.0*z)]
   state["rect"]=r
   _=gui.register_wheel_region(box)
   def bool hover=gui.item_hovered()
   _=gui.button_at("canvas","",box,nil,false,false,false,"3D plot: drag to orbit or pan, wheel to zoom, arrows to rotate")
   def str focus=gui.last_item_id()
   def list mouse=gui.mouse_xy(),press=gui.mouse_press_xy()
   def f64 mx=float(mouse[0]),my=float(mouse[1])
   def bool over=hover && _inside(box,mx,my) && !gui.any_popup_open()
   def int seq=gui.mouse_press_seq()
   if seq!=int(state.get("press",-1)) {
      state["press"]=seq
      state["drag"]=over && gui.mouse_down() && _inside(box,float(press[0]),float(press[1]))
      state["last"]=press
   }
   if !gui.mouse_down() { state["drag"]=false }
   if bool(state.get("drag",false)) {
      def list last=state.get("last",mouse)
      def f64 dx=mx-float(last[0]),dy=my-float(last[1])
      if pan { panx+=dx/float(r[2]) pany+=dy/float(r[3]) }
      else { az+=dx*0.008/z el=clamp(el+dy*0.008/z,-1.52,1.52) }
      state["last"]=mouse
   }
   if over {
      def list wheel=gui.mouse_scroll_delta()
      if float(wheel[1])!=0.0 { zoom=clamp(zoom*float(pow(1.2,clamp(float(wheel[1]),-8.0,8.0))),0.25,8.0) }
   }
   if gui.focused_id()==focus {
      def f64 dx=(gui.key_pressed(key.KEY_RIGHT) ? 1.0 : 0.0)-(gui.key_pressed(key.KEY_LEFT) ? 1.0 : 0.0)
      def f64 dy=(gui.key_pressed(key.KEY_DOWN) ? 1.0 : 0.0)-(gui.key_pressed(key.KEY_UP) ? 1.0 : 0.0)
      if pan { panx+=dx*0.05 pany+=dy*0.05 }
      else { az+=dx*0.15 el=clamp(el+dy*0.15,-1.52,1.52) }
   }
   state["bounds"]=b state["azimuth"]=az state["elevation"]=el state["zoom"]=zoom state["panx"]=panx state["pany"]=pany
   def list cam=_camera(b,r,scales,az,el,zoom,panx,pany,bool(options.get("equal_units",false)))
   ;; Explicit revision allows a stable producer to avoid rebuilding or
   ;; sorting geometry every frame. Camera/visibility/layout invalidate it.
   def list signature=[options.get("revision",nil),b,scales,cam,clone(hidden),z]
   mut dict geom=state.get("geometry",{})
   if !options.contains("revision") || state.get("geometry_key",[])!=signature || geom.len==0 {
      geom=_geometry(series,b,scales,cam,hidden,z)
      if options.contains("revision") { state["geometry"]=geom state["geometry_key"]=signature }
   }
   gui.push_clip_rect(box)
   _=gui.paint_rect(float(box[0]),float(box[1]),float(box[2]),float(box[3]),gui.theme_color_u32("window"))
   _back_grid(b,scales,cam,z)
   _paint_geometry(geom)
   _labels(b,scales,cam,r,options,z)
   mut dict nearest={}
   if over {
      mut f64 best=1e100,near_depth= -1e100
      for hit in geom["hits"] {
         def f64 x=float(hit[0]),y=float(hit[1]),depth=float(hit[2])
         if !_inside(box,x,y) { continue }
         def f64 d=(x-mx)*(x-mx)+(y-my)*(y-my)
         if d<best-0.01 || (abs(d-best)<=0.01 && depth>near_depth) {
            def int si=int(hit[3]),i=int(hit[4])
            def list p=series[si]["points"][i]
            best=d near_depth=depth
            nearest={"name":series[si].get("name","Series"),"index":i,"x":float(p[0]),"y":float(p[1]),"z":float(p[2]),"px":x,"py":y,"distance":d}
         }
      }
      if nearest.len>0 && best<=144.0*z*z {
         _=gui.paint_rounded_rect(float(nearest["px"])-4.0*z,float(nearest["py"])-4.0*z,8.0*z,8.0*z,4.0*z,gui.theme_color_u32("text"))
      }
   }
   if gui.focused_id()==focus {
      def int edge=gui.theme_color_u32("accent")
      def f64 lx=float(box[0])+1.0,ly=float(box[1])+1.0,rx=lx+float(box[2])-2.0,ry=ly+float(box[3])-2.0
      _=gui.paint_line(lx,ly,rx,ly,edge,2.0*z) _=gui.paint_line(rx,ly,rx,ry,edge,2.0*z)
      _=gui.paint_line(rx,ry,lx,ry,edge,2.0*z) _=gui.paint_line(lx,ry,lx,ly,edge,2.0*z)
   }
   gui.pop_clip_rect()
   state["nearest"]=nearest
   if nearest.len>0 { gui.text_colored(to_str(nearest["name"])+"  x "+plot.format_value(float(nearest["x"]))+"  y "+plot.format_value(float(nearest["y"]))+"  z "+plot.format_value(float(nearest["z"])),"text_dim") }
   else { gui.text_colored("Drag to orbit · Wheel to zoom · Pan mode to translate","text_dim") }
   gui.pop_id()
   state
}

fn draw_demo(dict state,f64 preferred_height=0.0) {
   if !state.contains("plot3d_demo_data") {
      mut list surface=[],helix=[],samples=[]
      for row in range(25) {
         def f64 y=-3.0+float(row)*0.25
         for col in range(25) {
            def f64 x=-3.0+float(col)*0.25
            def f64 v=sin(x)*cos(y)
            surface=surface.append([x,y,v])
            if row%6==0 && col%6==0 { samples=samples.append([x,y,v]) }
         }
      }
      for i in range(161) {
         def f64 t=float(i)/160.0
         helix=helix.append([2.0*cos(t*PI*4.0),2.0*sin(t*PI*4.0),-1.0+3.0*t])
      }
      state["plot3d_demo_data"]=[{"name":"sin(x) cos(y)","kind":"surface","rows":25,"cols":25,"points":surface},
         {"name":"Helix","kind":"line","points":helix,"color":plot.palette(1)},
         {"name":"Surface samples","kind":"scatter","points":samples,"color":plot.palette(2)}]
      state["plot3d_demo_view"]=dict(32)
   }
   gui.text_colored("Computed surface and helix · inspect original points","text_dim")
   def f64 z=gui.scale()
   def f64 room=gui.remaining_h((gui.remaining_w()<600.0*z ? 174.0 : 148.0)*z)
   def f64 height=preferred_height>0.0 ? clamp(min(gui.remaining_w()*0.82/z,preferred_height),210.0,480.0) : clamp(min(gui.remaining_w()*0.82,room)/z,210.0,480.0)
   _=draw("plot3dDemo",state["plot3d_demo_view"],state["plot3d_demo_data"],{"revision":1},height)
}
