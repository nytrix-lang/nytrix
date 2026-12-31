;; Interactive examples of the toolkit's canvas widgets. All samples and
;; graph data are generated locally; no hardware or telemetry is used.
module core.os.render.viewer.apps.gallery.canvases(create, draw)
use core
use core.math (min,max,clamp,sin,sqrt,abs)
use core.os.render.viewer.interface.toolkit.anim as anim
use core.os.render.viewer.interface.toolkit.gui as gui

def SAMPLE_COUNT=128
def TAU=6.283185307179586
def DEFAULT_AMPLITUDE=0.85
def DEFAULT_CYCLES=3
def DEFAULT_HARMONIC=0.35
def DEFAULT_TARGET=0.15

fn create() dict {
   {"amplitude":DEFAULT_AMPLITUDE,"cycles":DEFAULT_CYCLES,"harmonic":DEFAULT_HARMONIC,
      "samples":[],"bins":[],"peak":0.0,"rms":0.0,"sample_key":[],
      "nodes":[],"node_width":0.0,"node_scale":0.0,"node_height":0.0,"node_grid":24,
      "shape_size":1.0,"stroke":3.0,"draw_grid":24,"clip":true,
      "target":DEFAULT_TARGET,"frequency":2.0,"damping":0.65,"tween_progress":0.45,
      "motion_value":DEFAULT_TARGET}
}

fn _pair(f64 width=420.0) {
   def z=gui.scale()
   if gui.remaining_w()>=width*z { gui.layout_row([0.0,0.0],12.0*z) }
}

fn _reset_row() {
   def z=gui.scale()
   if gui.remaining_w()>=420.0*z { gui.layout_row([0.0,144.0*z],12.0*z) }
}

fn _generate(dict st) {
   def amp=float(st["amplitude"])
   def cycles=int(st["cycles"])
   def blend=float(st["harmonic"])
   def key=[amp,cycles,blend]
   if key==st.get("sample_key",[]) { return }
   def fundamental=amp/(1.0+blend)
   def third=fundamental*blend
   mut samples=[]
   mut peak,squares=0.0,0.0
   mut i=0
   while i<SAMPLE_COUNT {
      def phase=TAU*float(cycles*i)/float(SAMPLE_COUNT)
      def v=fundamental*sin(phase)+third*sin(phase*3.0)
      samples=samples.append(v)
      peak=max(peak,abs(v))
      squares+=v*v
      i+=1
   }
   ;; Integer cycles across 128 samples give exact, coherent DFT bins.
   ;; The component amplitudes are known from the signal generator.
   mut bins=[]
   i=0
   while i<SAMPLE_COUNT/2 {
      bins=bins.append(i==cycles ? fundamental : i==3*cycles ? third : 0.0)
      i+=1
   }
   st["samples"]=samples
   st["bins"]=bins
   st["peak"]=peak
   st["rms"]=sqrt(squares/float(SAMPLE_COUNT))
   st["sample_key"]=key
}

fn _plots(dict st) {
   gui.text("Generated signal")
   gui.text_colored("Amplitude bounds the signal.","text_dim")
   _pair()
   st["amplitude"]=gui.slider_float("amplitude","Amplitude limit",float(st["amplitude"]),0.0,1.0)
   st["cycles"]=gui.slider_int("cycles","Cycles / window",int(st["cycles"]),1,8)
   _reset_row()
   st["harmonic"]=gui.slider_float("harmonic","3rd / 1st harmonic",float(st["harmonic"]),0.0,1.0)
   if gui.button("reset","Reset signal") {
      st["amplitude"]=DEFAULT_AMPLITUDE
      st["cycles"]=DEFAULT_CYCLES
      st["harmonic"]=DEFAULT_HARMONIC
   }
   _generate(st)
   def z=gui.scale()
   gui.spacing(1.0)
   _pair()
   def peak=float(st["peak"]),rms=float(st["rms"])
   def fundamental=int(st["cycles"]),third=3*fundamental
   def first_amp=float(st["bins"][fundamental]),third_amp=float(st["bins"][third])
   if !st.contains("plot_peak_str") || float(st.get("plot_k_peak",-1.0))!=peak || float(st.get("plot_k_rms",-1.0))!=rms || int(st.get("plot_k_fund",-1))!=fundamental || float(st.get("plot_k_a1",-1.0))!=first_amp || float(st.get("plot_k_a3",-1.0))!=third_amp {
      st["plot_k_peak"]=peak
      st["plot_k_rms"]=rms
      st["plot_k_fund"]=fundamental
      st["plot_k_a1"]=first_amp
      st["plot_k_a3"]=third_amp
      st["plot_peak_str"]=f"{peak:.3f}"
      st["plot_rms_str"]=f"{rms:.3f}"
      st["plot_bin1_str"]=f"Bin {fundamental}: {first_amp:.3f} (fundamental)"
      st["plot_bin3_str"]=f"Bin {third}: {third_amp:.3f} (third harmonic)"
   }
   _=gui.stat_card("peak","Peak",st["plot_peak_str"],"Max |sample|",0.0,84.0*z,gui.theme_color_u32("accent"))
   _=gui.stat_card("rms","RMS",st["plot_rms_str"],"Root mean square",0.0,84.0*z,gui.theme_color_u32("ok"))
   gui.spacing(1.0)
   def plot_h=clamp(gui.remaining_w()*0.22,112.0*z,164.0*z)
   _=gui.plot_lines("waveform",st["samples"],"Waveform (-1..1)",0.0,plot_h)
   gui.text_colored("128 generated samples","text_dim")
   _=gui.plot_lines("spectrum",st["bins"],"Spectrum (0..1)",0.0,plot_h,gui.theme_color_u32("ok"),true)
   _pair(440.0)
   gui.text_colored(st["plot_bin1_str"],"text_dim")
   gui.text_colored(st["plot_bin3_str"],"text_dim")
}

fn _graph_height(f64 w,f64 z) f64 {
   if w>=500.0*z { return 300.0*z }
   if w>=352.0*z { return 360.0*z }
   524.0*z
}

fn _default_nodes(f64 w,f64 z) list {
   mut nw=min(184.0*z,max(144.0*z,w-48.0*z))
   mut x0,x1,x2=12.0*z,0.0,0.0
   mut x_env=x0
   mut y0,y1,y2,y3=42.0*z,166.0*z,94.0*z,94.0*z
   if w>=500.0*z {
      nw=clamp((w-64.0*z)/3.0,144.0*z,184.0*z)
      x1=(w-nw)*0.5
      x2=w-nw-12.0*z
   } elif w>=352.0*z {
      nw=min(184.0*z,(w-64.0*z)*0.5)
      x1=w-nw-24.0*z
      x2=x1
      y3=260.0*z
   } else {
      x0=(w-nw)*0.5
      x_env=x0-min(16.0*z,max(0.0,x0-12.0*z))
      x1=x0
      x2=x0
      y0=34.0*z
      ;; Leave a clear horizontal routing gap before each destination.
      y1=130.0*z
      y2=292.0*z
      y3=438.0*z
   }
   [
      {"title":"Oscillator","x":x0,"y":y0,"w":nw,"inputs":[],"outputs":["Signal"],"selected":true},
      {"title":"Envelope","x":x_env,"y":y1,"w":nw,"inputs":[],"outputs":["Gain"],"selected":false},
      {"title":"Amplifier","x":x1,"y":y2,"w":nw,"inputs":["Signal","Gain"],"outputs":["Audio"],"selected":false},
      {"title":"Output","x":x2,"y":y3,"w":nw,"inputs":["Audio"],"outputs":[],"selected":false}
   ]
}

fn _layout_nodes(dict st,f64 w,f64 h,f64 z,bool reset) {
   def old=st.get("nodes",[])
   def old_w=float(st.get("node_width",0.0))
   def old_h=float(st.get("node_height",0.0))
   def old_z=float(st.get("node_scale",0.0))
   if !reset && old.len==4 && w==old_w && h==old_h && z==old_z { return }
   mut nodes=_default_nodes(w,z)
   ;; Keep the user's drag offsets relative to the responsive default layout.
   if !reset && old.len==4 && old_z>0.0 {
      def before=_default_nodes(old_w,old_z)
      mut i=0
      while i<nodes.len {
         def n=nodes[i]
         def prev=old[i]
         def base=before[i]
         def nh=(i==2 ? 86.0 : 70.0)*z
         n["x"]=clamp(float(n["x"])+(float(prev["x"])-float(base["x"]))*z/old_z,0.0,max(0.0,w-float(n["w"])))
         n["y"]=clamp(float(n["y"])+(float(prev["y"])-float(base["y"]))*z/old_z,0.0,max(0.0,h-nh))
         n["selected"]=prev.get("selected",false)
         nodes[i]=n
         i+=1
      }
   }
   st["nodes"]=nodes
   st["node_width"]=w
   st["node_height"]=h
   st["node_scale"]=z
}

fn _nodes(dict st) {
   gui.text("Signal graph")
   gui.text_colored("Drag headers to move nodes.","text_dim")
   gui.text_colored("Click a node to select it.","text_dim")
   _reset_row()
   st["node_grid"]=gui.slider_int("grid","Grid spacing",int(st["node_grid"]),12,64)
   def reset=gui.button("reset","Reset graph")
   if reset { st["node_grid"]=24 }
   def w=gui.remaining_w()
   def z=gui.scale()
   if w<184.0*z {
      if reset { st["nodes"]=[] }
      gui.text_colored("Widen the panel to fit the graph.","text_dim")
      return
   }
   def h=_graph_height(w,z)
   _layout_nodes(st,w,h,z,reset)
   ;; Port indices: oscillator signal -> amplifier signal, envelope gain
   ;; -> amplifier gain, amplifier audio -> output audio.
   st["nodes"]=gui.node_canvas("graph",st["nodes"],[[0,0,2,0],[1,0,2,1],[2,0,3,0]],0.0,h,float(st["node_grid"])*z)
   mut selected="None"
   for n in st["nodes"] {
      if bool(n.get("selected",false)) { selected=to_str(n["title"]) }
   }
   if w>=420.0*z {
      gui.text_colored("Selected: "+selected+"  /  4 nodes, 3 fixed links","text_dim")
   } else {
      gui.text_colored("Selected: "+selected,"text_dim")
      gui.text_colored("4 nodes / 3 fixed links","text_dim")
   }
}

mut int _guide_rev = -1
mut dict _guide_cache = dict(16)

fn _guide_color(f64 strength) int {
   ;; Blend the semantic foreground into the actual canvas. Opaque colors
   ;; keep the guide hierarchy consistent on the mock and GPU backends, even
   ;; where lines cross. Light themes naturally get darker guide colors.
   def rev=gui.theme_revision()
   if _guide_rev != rev {
      _guide_rev = rev
      _guide_cache = dict(16)
   }
   def k = int(strength * 1000.0 + 0.5)
   def hit = _guide_cache.get(k, -1)
   if is_int(hit) && int(hit) != -1 { return int(hit) }
   def bg=gui.theme_color("bg_canvas")
   def fg=gui.theme_color("text")
   def inv=1.0-strength
   def c=gui.pack_rgba(float(bg[0])*inv+float(fg[0])*strength,
      float(bg[1])*inv+float(fg[1])*strength,
      float(bg[2])*inv+float(fg[2])*strength,1.0)
   _guide_cache[k]=c
   c
}

fn _outline(f64 x,f64 y,f64 w,f64 h,any color) {
   if w<2.0 || h<2.0 { return }
   _=gui.paint_rect(x,y,w,1.0,color)
   _=gui.paint_rect(x,y+h-1.0,w,1.0,color)
   _=gui.paint_rect(x,y,1.0,h,color)
   _=gui.paint_rect(x+w-1.0,y,1.0,h,color)
}

;; Scanlines use the public paint_rect path, so every shape participates in
;; the window's recorded layer and nested scissor. Direct renderer calls
;; would bypass that order when the GUI records overlapping windows.
fn _disk(f64 cx,f64 cy,f64 radius,any color) {
   mut row=-radius
   while row<radius {
      def dx=sqrt(max(0.0,radius*radius-row*row))
      _=gui.paint_rect(cx-dx,cy+row,dx*2.0,1.0,color)
      row+=1.0
   }
}

fn _triangle(f64 cx,f64 top,f64 half,f64 height,any color) {
   mut row=0.0
   while row<height {
      def dx=half*(row+1.0)/height
      _=gui.paint_rect(cx-dx,top+row,2.0*dx,1.0,color)
      row+=1.0
   }
}

fn _line(f64 ax,f64 ay,f64 bx,f64 by,f64 stroke,any color) {
   def dx=bx-ax
   def dy=by-ay
   def steps=max(1,int(max(abs(dx),abs(dy))))
   def fsteps=float(steps)
   def sx=dx/fsteps
   def sy=dy/fsteps
   mut x=ax-stroke*0.5
   mut y=ay-stroke*0.5
   mut i=0
   while i<=steps {
      _=gui.paint_rect(x,y,stroke,stroke,color)
      x+=sx
      y+=sy
      i+=1
   }
}

fn _drawing(dict st) {
   gui.text("Custom geometry")
   gui.text_colored("Adjust shape size and stroke.","text_dim")
   _pair()
   st["shape_size"]=gui.slider_float("size","Shape size",float(st["shape_size"]),0.5,1.5)
   st["stroke"]=gui.slider_float("stroke","Stroke width",float(st["stroke"]),1.0,8.0)
   _reset_row()
   st["draw_grid"]=gui.slider_int("grid","Grid spacing",int(st["draw_grid"]),12,64)
   if gui.button("reset","Reset drawing") {
      st["shape_size"]=1.0
      st["stroke"]=3.0
      st["draw_grid"]=24
      st["clip"]=true
   }
   st["clip"]=gui.checkbox("clip","Clip to inset",bool(st["clip"]))
   gui.text_colored("Uncheck to see full shapes.","text_dim")
   def z=gui.scale()
   def canvas_h=clamp(gui.remaining_w()*0.52,208.0*z,320.0*z)
   def r=gui.grid_canvas("grid_canvas",bool(st["clip"]) ? "Inset clip active" : "Clip disabled",0.0,canvas_h,float(st["draw_grid"])*z,4)
   ;; Keep the grid caption and border clear even with large, unclipped shapes.
   def x,y,w,h=float(r[0])+1.0,float(r[1])+26.0*z,float(r[2])-2.0,float(r[3])-34.0*z
   if w<8.0 || h<8.0 { return }
   def left=x+w*0.18
   def top=y+h*0.22
   def cw=w*0.64
   def ch=h*0.58
   def size=float(st["shape_size"])
   def rad=min(w*0.16,h*0.21)*size
   gui.push_clip_rect(x,y,w,h)
   if bool(st["clip"]) { gui.push_clip_rect(left,top,cw,ch) }
   _=gui.paint_rect(x+w*0.05,y+h*0.34,w*0.28*size,h*0.32*size,gui.theme_color_u32("accent"))
   _disk(x+w*0.45,y+h*0.32,rad,gui.theme_color_u32("ok"))
   _triangle(x+w*0.77,y+h*0.44,w*0.15*size,h*0.43*size,gui.theme_color_u32("warn"))
   _line(x+w*0.06,y+h*0.77,x+w*0.94,y+h*0.26,float(st["stroke"])*z,_guide_color(0.85))
   if bool(st["clip"]) { gui.pop_clip_rect() }
   ;; The active clip edge is useful information, but should not compete with
   ;; the shapes. The disabled edge is just a reference to the previous clip.
   _outline(left,top,cw,ch,_guide_color(bool(st["clip"]) ? 0.55 : 0.32))
   gui.pop_clip_rect()
}

fn _motion_track(list r,f64 y,f64 value,f64 target,f64 margin,str label,any ink) {
   def z=gui.scale()
   def x=float(r[0])+12.0*z
   def w=max(1.0,float(r[2])-24.0*z)
   ;; All lanes share the same scale, including space for spring overshoot.
   def unit=w/(1.0+2.0*margin)
   def start=x+unit*margin,end=start+unit
   def pos=start+unit*value,goal=start+unit*target
   ;; Tracks and reference ticks are information, unlike the decorative grid.
   ;; Keep them neutral and subordinate to the colored position marker.
   def track=_guide_color(0.43)
   def endpoints=_guide_color(0.53)
   def reference=_guide_color(0.68)
   gui.paint_text(x,y-27.0*z,label+f"  {value:.3f}",gui.theme_color("text"),true)
   _=gui.paint_rect(start,y,end-start,max(1.0,2.0*z),track)
   _=gui.paint_rect(start,y-3.0*z,max(1.0,z),8.0*z,endpoints)
   _=gui.paint_rect(end,y-3.0*z,max(1.0,z),8.0*z,endpoints)
   _=gui.paint_rect(goal-0.5*z,y-10.0*z,max(1.0,z),23.0*z,reference)
   _=gui.paint_rect(pos-5.0*z,y-6.0*z,10.0*z,15.0*z,ink)
}

fn _motion(dict st) {
   gui.text("Spring and easing")
   gui.text_colored("Move target to animate.","text_dim")
   _pair()
   if gui.button("move","Move target") { st["target"]=float(st["target"])<0.5 ? 0.9 : 0.1 }
   if gui.button("reset","Reset motion") {
      st["target"]=DEFAULT_TARGET
      st["frequency"]=2.0
      st["damping"]=0.65
      st["tween_progress"]=0.45
   }
   st["target"]=gui.slider_float("target","Target position",float(st["target"]),0.0,1.0)
   _pair()
   st["frequency"]=gui.slider_float("frequency","Frequency (Hz)",float(st["frequency"]),0.5,5.0)
   st["damping"]=gui.slider_float("damping","Damping ratio",float(st["damping"]),0.25,1.5)
   def value=gui.animate_value("spring",float(st["target"]),anim.spring(float(st["frequency"]),float(st["damping"])))
   st["motion_value"]=value
   def target=float(st["target"])
   if !st.contains("target_label") || float(st.get("target_label_val",-1.0))!=target {
      st["target_label"]=f"Target: {target:.3f}"
      st["target_label_val"]=target
   }
   gui.text_colored(st["target_label"],"text_dim")
   gui.spacing(1.0)
   st["tween_progress"]=gui.slider_float("progress","Tween progress",float(st["tween_progress"]),0.0,1.0)
   def t=float(st["tween_progress"])
   def z=gui.scale()
   ;; The grid is a backdrop here, not a second set of position axes.
   def r=gui.grid_canvas("motion_canvas","Position comparison",0.0,212.0*z,48.0*z,4)
   def y=float(r[1])
   def margin=max(0.25,max(-value,value-1.0)+0.06)
   _motion_track(r,y+53.0*z,value,target,margin,"Spring",gui.theme_color_u32("accent"))
   _motion_track(r,y+105.0*z,anim.tween(0.0,1.0,t,1.0,"linear"),t,margin,"Linear",gui.theme_color_u32("ok"))
   _motion_track(r,y+157.0*z,anim.tween(0.0,1.0,t,1.0,"cubic"),t,margin,"Cubic ease-out",gui.theme_color_u32("warn"))
   def unit=max(1.0,float(r[2])-24.0*z)/(1.0+2.0*margin)
   def start=float(r[0])+12.0*z+unit*margin
   def dim=gui.theme_color("text_dim")
   gui.paint_text(start,y+183.0*z,"0",dim,true)
   gui.paint_text(start+unit-6.0*z,y+183.0*z,"1",dim,true)
   gui.text_colored("Tick = target / progress.","text_dim")
}

fn draw(dict st,str page) {
   gui.push_id("canvases")
   gui.push_id(page)
   if page=="plots" { _plots(st) }
   elif page=="nodes" { _nodes(st) }
   elif page=="drawing" { _drawing(st) }
   elif page=="motion" { _motion(st) }
   gui.pop_id()
   gui.pop_id()
}
