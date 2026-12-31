;; Signal-flow layout, cable routing and hit targets for all instrument graphs.
module core.os.render.viewer.apps.daw.flow(draw,selected_index,legend)
use core
use core.os.render.viewer.apps.daw.drops as drops
use core.math (min,max,pow)
use core.str as str
use core.os.sound.daw.modulation as mod
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.graph as paint
use core.os.render.viewer.apps.daw.scope as scope
use core.os.render.viewer.apps.daw.response as response

fn _wire_role(str role) str {
   role=="control" ? "info" : (role=="modulation" ? "accent" : (role=="plugin" ? "warn" : (role=="inactive" ? "text_faint" : "ok")))
}

fn _rect(dict n,f64 x,f64 y,f64 width,f64 height,f64 gap,list tops) list {
   [x+float(n["col"])*(width+gap),y+float(tops[n["row"]]),width,height]
}

;; Wires join the actual entry/exit edge of each card. Control and inactive
;; links are also dashed so the graph does not depend on color alone.
fn _segment(f64 x,f64 y,f64 length,bool horizontal,str kind,f64 z) {
   if length<=0.0 { return }
   def c=gui.theme_color(_wire_role(kind))
   def f64 t=max(1.0,1.8*z)
   if kind=="control" || kind=="inactive" {
      mut f64 at=0.0
      mut list dashes=[]
      while at<length {
         def f64 dash=min(3.5*z,length-at)
         if horizontal { dashes=dashes.append([x+at,y,x+at+dash,y]) }
         else { dashes=dashes.append([x,y+at,x,y+at+dash]) }
         at+=7.0*z
      }
      _=paint.segments(dashes,c,t)
   } elif horizontal { _=paint.line(x,y,x+length,y,c,t) }
   else { _=paint.line(x,y,x,y+length,c,t) }
}

fn _terminal(f64 x,f64 y,str kind,f64 z) {
   ;; A colored ring surrounds a recessed socket. The inner core is the
   ;; actual cable color, distinct from the card and the focus outline.
   def list ink=gui.theme_color(_wire_role(kind))
   _=paint.handle(x,y,5.0*z,gui.theme_color("window"),ink)
   _=paint.rounded([x-1.6*z,y-1.6*z,3.2*z,3.2*z],1.6*z,ink)
}

fn _arrow(f64 x,f64 y,int dx,int dy,str kind,f64 z) {
   def c=gui.theme_color(_wire_role(kind))
   def f64 back=4.5*z
   def f64 side=3.0*z
   if dx!=0 { _=paint.stroke([[x-float(dx)*back,y-side],[x,y],[x-float(dx)*back,y+side]],c,1.7*z) }
   else { _=paint.stroke([[x-side,y-float(dy)*back],[x,y],[x+side,y-float(dy)*back]],c,1.7*z) }
}

;; Route long patch cords through the gutters so intermediate modules
;; never cover the middle of a connection. The two inputs have separate jacks.
fn _patch_wire(list a,list b,str kind,f64 z,f64 gap,bool pins) {
   def bool second=kind=="modulation"
   def f64 x=float(a[0])+float(a[2])*0.5
   def f64 y=float(a[1])+float(a[3])
   def f64 u=float(b[0])+float(b[2])*(second ? 0.65 : 0.35)
   def f64 v=float(b[1])
   def f64 lane=second ? 14.0*z : 7.0*z
   def f64 gutter=float(a[0])+float(a[2])+gap*(second ? 0.72 : 0.30)
   if pins {
      _terminal(x,y,kind,z)
      _terminal(u,v,kind,z)
      return
   }
   def list ink=gui.theme_color(_wire_role(kind))
   if v>y && v-y<25.0*z {
      _=paint.curve(x,y,x,y+lane,u,v-lane,u,v,ink,1.9*z)
   } else {
      def f64 start=y+lane,finish=v-lane
      _=paint.stroke([[x,y],[x,start],[gutter,start],[gutter,finish],[u,finish],[u,v]],ink,1.8*z)
   }
}

fn _wire(list a,list b,str kind,f64 z) {
   def f64 ax=float(a[0])+float(a[2])*0.5
   def f64 ay=float(a[1])+float(a[3])*0.5
   def f64 bx=float(b[0])+float(b[2])*0.5
   def f64 by=float(b[1])+float(b[3])*0.5
   if ay==by {
      def f64 from=ax<bx ? float(a[0])+float(a[2]) : float(a[0])
      def f64 to=ax<bx ? float(b[0]) : float(b[0])+float(b[2])
      def int dx=ax<bx ? 1 : -1
      if kind=="control" || kind=="inactive" {
         _segment(min(from,to),ay,abs(to-from),true,kind,z)
      } else {
         def f64 d=abs(to-from)*0.42
         def f64 bend=4.0*z
         _=paint.curve(from,ay,from+float(dx)*d,ay+bend,to-float(dx)*d,ay+bend,to,ay,gui.theme_color("window"),4.5*z)
         _=paint.curve(from,ay,from+float(dx)*d,ay+bend,to-float(dx)*d,ay+bend,to,ay,gui.theme_color(_wire_role(kind)),2.3*z)
      }
      _arrow((from+to)*0.5+float(dx)*2.0*z,ay+(kind=="control" || kind=="inactive" ? 0.0 : 3.0*z),dx,0,kind,z)
   } else {
      def f64 from=float(a[1])+float(a[3])
      def f64 to=float(b[1])
      def f64 mid=(from+to)*0.5
      _segment(ax,from,mid-from,false,kind,z)
      if ax!=bx { _segment(min(ax,bx),mid,abs(bx-ax),true,kind,z) }
      _segment(bx,mid,to-mid,false,kind,z)
      _arrow(bx,(mid+to)*0.5+2.0*z,0,1,kind,z)
   }
}

fn _ports(list a,list b,str kind,f64 z) {
   def f64 ax=float(a[0])+float(a[2])*0.5,ay=float(a[1])+float(a[3])*0.5
   def f64 bx=float(b[0])+float(b[2])*0.5,by=float(b[1])+float(b[3])*0.5
   if ay==by {
      _terminal(ax<bx ? float(a[0])+float(a[2]) : float(a[0]),ay,kind,z)
      _terminal(ax<bx ? float(b[0]) : float(b[0])+float(b[2]),by,kind,z)
   } else {
      _terminal(ax,float(a[1])+float(a[3]),kind,z)
      _terminal(bx,float(b[1]),kind,z)
   }
}

fn selected_index(dict s,dict g) int {
   def list nodes=g["nodes"]
   if nodes.len==0 { return -1 }
   def str previous=to_str(s.get("synth_node",""))
   def str prior=previous=="" ? (int(s.get("synth_graph",0))==0 ? "osc" : (int(s.get("synth_graph",0))==3 ? "slot0" : "")) : previous
   for i in range(nodes.len) { if nodes[i]["select"]==prior || nodes[i]["id"]==prior { return i } }
   if g.get("patch",false) { return nodes.len-1 }
   if int(s.get("synth_graph",0))==0 {
      for i in range(nodes.len) { if nodes[i]["select"]=="native" || nodes[i]["select"]=="soundfont" { return i } }
   }
   0
}

fn _node_style() dict {
   def hidden=[0.0,0.0,0.0,0.0]
   def transparent={"background":hidden,"border":hidden,"text":hidden}
   {"active":transparent,"hovered":transparent,"pressed":transparent}
}

fn _paint_card(list rect,bool active,bool hover,bool focus,list ink,f64 z) {
   def surface=gui.theme_color("surface")
   def border=focus ? gui.theme_color("text") : (active || hover ? ink : gui.theme_color("border"))
   def fill=design.blend(surface,ink,active ? (hover ? 0.23 : 0.15) : (hover ? 0.10 : 0.04))
   def f64 inset=focus ? 2.0*z : max(1.0,z)
   _=paint.panel(rect,border,6.0*z)
   _=paint.panel([float(rect[0])+inset,float(rect[1])+inset,max(1.0,float(rect[2])-2.0*inset),max(1.0,float(rect[3])-2.0*inset)],fill,5.0*z)
}

;; Original small line glyphs identify stage types without requiring an
;; asset lookup or a font with particular symbol coverage.
fn _stage_icon(dict n,f64 x,f64 y,f64 z,list ink) {
   def str id=n["id"]
   def str role=n["role"]
   if n.contains("processor") {
      _=paint.stroke([[x,y+3.0*z],[x+10.0*z,y+3.0*z]],ink,z)
      _=paint.stroke([[x,y+8.0*z],[x+10.0*z,y+8.0*z]],ink,z)
      _=paint.handle(x+3.0*z,y+3.0*z,1.8*z,ink,ink)
      _=paint.handle(x+7.0*z,y+8.0*z,1.8*z,ink,ink)
   } elif id=="notes" {
      _=paint.stroke([[x,y+10.0*z],[x,y+1.0*z],[x+10.0*z,y+1.0*z],[x+10.0*z,y+10.0*z],[x,y+10.0*z]],ink,z)
      _=paint.line(x+3.0*z,y+1.0*z,x+3.0*z,y+6.0*z,ink,z)
      _=paint.line(x+7.0*z,y+1.0*z,x+7.0*z,y+6.0*z,ink,z)
   } elif id=="env" || n.contains("source") {
      _=paint.stroke([[x,y+9.0*z],[x+3.0*z,y+1.0*z],[x+7.0*z,y+6.0*z],[x+10.0*z,y+6.0*z]],ink,1.4*z)
   } elif id=="cutoff" {
      _=paint.stroke([[x,y+2.0*z],[x+4.0*z,y+2.0*z],[x+7.0*z,y+5.0*z],[x+10.0*z,y+10.0*z]],ink,1.4*z)
   } elif id=="osc" || id=="soundfont" {
      _=paint.stroke([[x,y+5.0*z],[x+2.0*z,y+1.0*z],[x+5.0*z,y+9.0*z],[x+8.0*z,y+1.0*z],[x+10.0*z,y+5.0*z]],ink,1.4*z)
   } elif n.contains("target") || role=="plugin" {
      _=paint.handle(x+5.0*z,y+5.0*z,4.0*z,gui.theme_color("surface"),ink)
      _=paint.handle(x+5.0*z,y+5.0*z,1.2*z,ink,ink)
   } else {
      _=paint.stroke([[x,y+5.0*z],[x+10.0*z,y+5.0*z]],ink,1.4*z)
      _=paint.stroke([[x+6.0*z,y+1.0*z],[x+10.0*z,y+5.0*z],[x+6.0*z,y+9.0*z]],ink,1.4*z)
   }
}

fn _stage_ink(dict node,int lane) list {
   def id=node["id"]
   if id=="osc" || id=="env" || id=="cutoff" { return scope.ink(id,lane) }
   if node["role"]=="modulation" { return scope.ink("mod",lane) }
   gui.theme_color(_wire_role(node["role"]))
}

fn _miniature(dict node,dict track,list r,list color,f64 z) bool {
   def id=node["id"]
   if id!="osc" && id!="env" && id!="cutoff" { return false }
   def x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   mut points=[]
   mut baseline=y+h
   if id=="env" {
      def a=float(track["attack"]),d=float(track["decay"]),s=float(track["sustain"]),rel=float(track["release"])
      def factor=w/(a+d+0.16+rel)
      points=[[x,y+h],[x+a*factor,y],[x+(a+d)*factor,y+h*(1.0-s)],[x+(a+d+0.16)*factor,y+h*(1.0-s)],[x+w,y+h]]
   } elif id=="osc" {
      def patch=int(track["patch"])
      if patch<1 || patch>7 { return false }
      baseline=y+0.5*h
      def wave=int(track.get("osc_wave",0))
      def sub=float(track.get("sub",0.0))
      def warp=float(track["warp"]),pulse=float(track.get("pulse_width",0.5))
      for i in range(97) {
         def u=float(i)/96.0
         def sample=response.source_preview(patch,u*(patch==7 || sub>0.0 ? 2.0 : 1.0),warp,wave,pulse,sub)
         points=points.append([x+w*u,baseline-h*0.49*sample])
      }
   } else {
      def patch=int(track["patch"])
      def res=patch>=1 && patch<=7 ? float(track.get("filter_resonance",0.0)) : 0.0
      def env=patch==4 ? float(track["sustain"]) : 1.0
      for i in range(33) {
         def u=float(i)/32.0
         def db=response.filter_db(float(track["tone"]),20.0*pow(1200.0,u),env,48000.0,res)
         points=points.append([x+w*u,y+h*min(1.0,max(0.0,(6.0-db)/36.0))])
      }
   }
   scope.shade(points,baseline,color)
   _=paint.stroke(points,color,1.55*z)
   true
}

fn draw(dict s,dict g,f64 scale,bool compact=false) str {
   def list nodes=g["nodes"]
   if nodes.len==0 { s["synth_node"]="" return "" }
   ;; Keep the same graph topology and hit targets, but spend less width on
   ;; gutters when a dock leaves the flow pane particularly narrow.
   def int lane=int(s.get("synth_lane",0))
   def track=s["doc"]["tracks"][lane]
   def tight=gui.remaining_h()<300.0*scale
   def bool narrow=gui.remaining_w()<440.0*scale
   def f64 gap=(narrow || tight ? 16.0 : 24.0)*scale
   def bool patch=g.get("patch",false)
   def f64 margin=(patch ? 20.0 : (narrow ? 6.0 : 10.0))*scale
   def f64 vertical=(tight ? 12.0 : 20.0)*scale
   def int cols=g["columns"]
   def int rows=int(g["rows"])
   def sections=g["sections"]
   def f64 heading=tight ? 0.0 : 24.0*scale
   def f64 available=max(1.0,gui.remaining_h()-margin*2.0-heading*float(sections.len)-vertical*float(max(0,rows-1))-6.0*scale)
   def f64 h=min(98.0*scale,max((tight ? 37.0 : 58.0)*scale,available/float(max(1,rows))))
   def f64 w=max(1.0,(gui.remaining_w()-float(cols-1)*gap-2.0*margin)/float(cols))
   def f64 row_h=h+vertical
   mut list tops=[]
   mut f64 total=margin
   for row in range(rows) {
      if sections.contains(to_str(row)) { total+=heading }
      tops=tops.append(total)
      total+=row_h
   }
   total+=margin-vertical
   gui.spacer_px(total)
   def bounds=gui.last_item_rect()
   def f64 x=float(bounds[0])+margin
   def f64 y=float(bounds[1])
   def bg=design.blend(gui.theme_color("window"),gui.theme_color("surface"),0.34)
   _=paint.panel(bounds,gui.theme_color("border"),8.0*scale)
   _=paint.panel([float(bounds[0])+scale,y+scale,max(1.0,float(bounds[2])-2.0*scale),max(1.0,total-2.0*scale)],bg,7.0*scale)
   def grid_rect=[x,y+margin,max(1.0,float(bounds[2])-2.0*margin),max(1.0,total-2.0*margin)]
   _=paint.grid(grid_rect,max(1,int(float(grid_rect[2])/(32.0*scale))),max(1,int(float(grid_rect[3])/(32.0*scale))),gui.theme_color_u32("text_dim",0.035),4,gui.theme_color_u32("text_dim",0.06))
   def rects={}
   for row in range(tops.len) {
      if !tight && sections.contains(to_str(row)) {
         gui.paint_text(x,y+float(tops[row])-22.0*scale,sections[to_str(row)],gui.theme_color("text_dim"),true)
      }
   }
   for n in nodes { rects[n["id"]]=_rect(n,x,y,w,h,gap,tops) }
   for edge in g["edges"] {
      if patch { _patch_wire(rects[edge["from"]],rects[edge["to"]],edge["kind"],scale,gap,false) }
      else { _wire(rects[edge["from"]],rects[edge["to"]],edge["kind"],scale) }
   }
   mut int selected=selected_index(s,g)
   def hit_style=_node_style()
   for i in range(nodes.len) {
      def dict n=nodes[i]
      def rect=rects[n["id"]]
      def color=_stage_ink(n,lane)
      def bool active=n["select"]==nodes[selected]["select"]
      if gui.button_at("node_"+n["id"],"",rect,hit_style,false,active,false,n["label"]+" · "+n["detail"]) && !drops.active() {
         selected=i
         if compact { s["synth_edit"]=true s["synth_scroll_reset"]=true }
      }
      if n.contains("port") { _=gui.drag_source("gridAudio",{"port":n["port"],"lane":int(s.get("synth_lane",0))},n["label"]) }
      if n.contains("source") && n["role"]!="inactive" {
         def int source=int(n["source"])
         if gui.drag_source("daw_mod_source",{"source":source},"Patch "+mod.sources[source]) { s["synth_patch_source"]=source }
      }
      _paint_card(rect,n["select"]==nodes[selected]["select"],gui.item_hovered(),gui.focused_id()==gui.last_item_id(),color,scale)
      if g.contains("strip") && n.contains("order") {
         if drops.slot(s,lane,int(g["strip"]),int(n["order"])-1,n["label"]) { selected=i }
         _=gui.tooltip(n["detail"]+" · Drag to reorder or copy to another track")
      } elif g.contains("strip") && n["id"]=="rackOut" {
         _=drops.device_target(s,lane,int(g["strip"]))
         _=gui.tooltip("Drop an effect here to place it last")
      } else { _=gui.tooltip(n["detail"]) }
      def pad=(w<156.0*scale ? 7.0 : 12.0)*scale
      def tx=float(rect[0])+pad,ty=float(rect[1])+(h<52.0*scale ? 4.0 : 8.0)*scale
      def tw=max(1.0,w-pad*2.0)
      gui.push_clip_rect([tx,float(rect[1])+scale,tw,h-2.0*scale])
      _stage_icon(n,tx,ty+3.0*scale,scale,color)
      def title=to_str(n["label"])
      gui.paint_text(tx+16.0*scale,ty,title,active ? color : gui.theme_color(n["role"]=="inactive" ? "text_dim" : "text"),tw<145.0*scale)
      if h>=42.0*scale {
         def detail=to_str(n["detail"])
         if float(str.utf8_len(detail))*7.5*scale<=tw { gui.paint_text(tx,ty+18.0*scale,detail,gui.theme_color("text_dim"),true) }
      }
      def f64 metric=float(n.get("metric",-1.0))
      def bottom=float(rect[1])+h-8.0*scale
      def mini=h>=69.0*scale && _miniature(n,track,[tx,ty+39.0*scale,tw,max(8.0*scale,bottom-ty-39.0*scale)],color,scale)
      if !mini && metric>=0.0 && h>=51.0*scale {
         _=paint.rounded([tx,bottom,tw,2.0*scale],scale,gui.theme_color("border"))
         if metric>0.0 { _=paint.rounded([tx,bottom,tw*min(1.0,metric),2.0*scale],scale,color) }
      }
      gui.pop_clip_rect()
   }
   for edge in g["edges"] {
      if patch { _patch_wire(rects[edge["from"]],rects[edge["to"]],edge["kind"],scale,gap,true) }
      else { _ports(rects[edge["from"]],rects[edge["to"]],edge["kind"],scale) }
   }
   def dict picked_node=nodes[selected]
   def str picked=to_str(picked_node["select"])
   s["synth_node"]=picked
   picked
}

fn legend(int view) {
   ;; Text rows consume the entire toolkit width. Paint one compact strip
   ;; instead, using the exact same wire samples as the actual graph.
   def f64 z=gui.scale()
   def list labels=view==1 ? ["Modulation","Off"] : (view==0 ? ["Audio","Notes","Off"] : ["Audio",view==3 ? "Bypass" : "Off"])
   def list kinds=view==1 ? ["modulation","inactive"] : (view==0 ? ["audio","control","inactive"] : ["audio","inactive"])
   def f64 step=(view==1 ? 104.0 : 78.0)*z
   def f64 title_w=(view==1 ? 124.0 : 100.0)*z
   gui.spacer_px(23.0*z)
   def rect=gui.last_item_rect()
   def f64 left=float(rect[0])+3.0*z
   def f64 y=float(rect[1])+3.0*z
   def f64 available=max(1.0,float(rect[2])-6.0*z)
   mut f64 x=left
   if available>=title_w+step*float(labels.len) {
      gui.paint_text(x,y,view==1 ? "Source → target" : "Signal flow",gui.theme_color("text_dim"),true)
      x+=title_w
   }
   def f64 cell=min(step,max(1.0,(left+available-x)/float(labels.len)))
   for i in range(labels.len) {
      def f64 at=x+float(i)*cell
      _segment(at,y+7.0*z,14.0*z,true,kinds[i],z)
      gui.push_clip_rect([at+19.0*z,y,max(1.0,cell-22.0*z),17.0*z])
      gui.paint_text(at+19.0*z,y,labels[i],gui.theme_color("text_dim"),true)
      gui.pop_clip_rect()
   }
}
