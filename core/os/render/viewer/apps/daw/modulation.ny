module core.os.render.viewer.apps.daw.modulation(matrix,assign,preview_values,draw_preview)
use core
use core.math (sin,min,max)
use core.os.sound.daw.modulation as dsp
use core.os.sound.daw.curves as curves
use core.os.render.viewer.apps.daw.graph as paint
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.interface.toolkit.gui as gui

;; Offline one-second route contribution, before target-specific scaling or
;; clipping. Live velocity/follower signals deliberately have no fabricated
;; trace. Sample and hold uses reference note seed zero.
fn preview_values(dict song,dict track,dict route,int index=0) list {
   def int source=int(route["source"])
   if source<0 || source>=dsp.sources.len || source==5 || source==6 || source==19 || source==20 { return [] }
   def int op=int(route["math"])
   def int target=int(route["target"])
   def int polarity=int(route.get("polarity",0))
   def f64 rate=float(route["rate"]),depth=float(route["depth"])
   def ptr curve=source==4 ? malloc(curves.words*8) : 0
   if source==4 && !curve { return [] }
   if curve && !curves.compile(curve,0,track["envelope"],false) { free(curve) return [] }
   mut list values=[]
   for i in range(193) {
      def f64 cycles=float(i)*rate/192.0
      def int whole=int(cycles)
      def f64 phase=cycles-float(whole)
      mut f64 value=0.0
      if source==0 { value=sin(6.283185307179586*phase) }
      elif source==1 { value=phase<0.5 ? 4.0*phase-1.0 : 3.0-4.0*phase }
      elif source==2 {
         def int seed=((whole+index)*1103515245+12345)&2147483647
         value=float((seed*1664525+1013904223)&2147483647)/1073741824.0-1.0
      } elif source==3 { value=float(track["mod_steps"][whole&7]) }
      elif source==4 { value=curves.evaluate(curve,0,dsp.unit_range(cycles)) }
      elif source==15 { value=2.0*phase-1.0 }
      elif source==16 { value=1.0-2.0*phase }
      elif source==17 { value=phase<0.5 ? 1.0 : -1.0 }
      elif source==18 {
         def int seed=((whole+index)*1103515245+12345)&2147483647
         def int next=(((whole+1)+index)*1103515245+12345)&2147483647
         def f64 a=float((seed*1664525+1013904223)&2147483647)/1073741824.0-1.0
         def f64 b=float((next*1664525+1013904223)&2147483647)/1073741824.0-1.0
         value=a+(b-a)*phase*phase*(3.0-2.0*phase)
      } else { value=float(song["macros"][source-7]) }
      def bool bipolar=source<=3 || (source>=15 && source<=19)
      if polarity==1 && bipolar { value=(value+1.0)*0.5 }
      elif polarity==2 && !bipolar { value=2.0*value-1.0 }
      if op==1 { value=abs(value) }
      elif op==2 { value*=value }
      elif op==3 { value= -value }
      if source==4 && target==2 && polarity==0 { value-=1.0 }
      values=values.append(value*depth)
   }
   if curve { free(curve) }
   values
}

fn draw_preview(dict s,dict track,dict route,int index=0) {
   def int source=int(route["source"])
   def list values=preview_values(s["doc"],track,route,index)
   if values.len==0 {
      gui.text_colored(source==5 ? "Follower reads the selected track's live level." : "This source depends on live note or controller input.","text_dim")
      return
   }
   def f64 z=gui.scale()
   def str title=source==2 || source==18 ? "1 s · reference note" : "1 s · route contribution"
   def list rect=gui.grid_canvas("routePreview",title,0.0,86.0*z,24.0*z,4)
   def f64 x=float(rect[0])+8.0*z,y=float(rect[1])+23.0*z
   def f64 w=max(1.0,float(rect[2])-16.0*z),h=max(1.0,float(rect[3])-31.0*z)
   ;; Inverted amplitude-envelope shaping can produce up to two units of
   ;; negative contribution; expand the graph instead of clipping it.
   mut f64 extent=1.0
   for value in values { extent=max(extent,abs(float(value))) }
   def f64 mid=y+h*0.5
   mut list points=[]
   for i in range(values.len) {
      def f64 px=x+w*float(i)/float(values.len-1)
      def f64 py=mid-h*0.5*float(values[i])/extent
      if i>0 && (source==2 || source==3 || source==17) { points=points.append([px,mid-h*0.5*float(values[i-1])/extent]) }
      points=points.append([px,py])
   }
   paint.begin_clip(rect)
   _=paint.line(x,mid,x+w,mid,gui.theme_color("text_faint"),1.0*z)
   _=paint.stroke(points,gui.theme_color("accent"),2.0*z)
   paint.end_clip()
}

fn _route(int source,int target,f64 depth=0.0) dict {
   {"source":source,"target":target,"math":0,"lane":0,"rate":2.0,"depth":depth}
}

fn _assign_source(dict s,dict track,int source,int target) {
   def routes=track["routes"]
   for route in routes {
      if route["source"]==source && route["target"]==target { return }
   }
   if routes.len>=dsp.limit {
      gui.toast("Remove a route before assigning another",true)
      return
   }
   track["routes"]=routes.append(_route(source,target,0.25))
   session.edit(s)
}

fn assign(dict s,dict track,int target) {
   if is_nil(gui.drop_target("daw_macro",nil,true)) || gui.mouse_down() { return }
   def int source=int(s.get("pickedMacro",-1))
   if source<7 || source>14 { return }
   gui.cancel_drag()
   _assign_source(s,track,source,target)
}

fn matrix(dict s,dict track) {
   def routes=track["routes"]
   def song=s["doc"]
   if gui.collapsing_header("macros","Project macros",false) {
      def macros=song["macros"]
      for i in range(8) {
         def name="Macro "+to_str(i+1)
         def hit=gui.button("dragMacro"+to_str(i),name,84.0*gui.scale())
         def dragging=gui.drag_source("daw_macro","macro",name)
         if hit || dragging { s["pickedMacro"]=7+i }
         _=gui.tooltip("Drag to a supported voice modulation target")
         gui.same_line()
         def f64 old=float(macros[i])
         def f64 value=gui.slider_float("macro"+to_str(i),"Value",old,0.0,1.0)
         if value!=old { macros[i]=value session.edit(s) }
      }
      def int picked=int(s.get("pickedMacro",-1))
      if picked>=7 && picked<=14 {
         for target in range(dsp.targets.len) {
            if gui.button("macroTarget"+to_str(target),"Assign to "+dsp.targets.get(target)) {
               _assign_source(s,track,picked,target)
            }
            assign(s,track,target)
         }
      }
   }
   if !gui.collapsing_header("matrix","Modulation matrix",false) { return }
   if routes.len==0 { gui.text_colored("Add a route to modulate this instrument","text_dim") }
   if routes.len<dsp.limit && gui.button("addRoute","Add route") {
      track["routes"]=routes.append(_route(0,0))
      session.edit(s)
   }
   mut show_steps=false
   for i in range(routes.len) {
      def id="route"+to_str(i)
      def r=routes[i]
      if r["source"]==3 { show_steps=true }
      if !gui.collapsing_header(id,"Route "+to_str(i+1)+"   /   "+dsp.targets.get(r["target"]),true) { continue }
      def int source=gui.combo_box(id+"source","Source",dsp.sources,r["source"])
      session.update(s,r,"source",source)
      if source==4 && track["envelope"].len==0 {
         session.update(s,track,"envelope",[[0.0,0.0,0.0,0.0],[0.2,1.0,1.0,1.0],[1.0,0.0,0.0,0.0]])
      }
      session.update(s,r,"target",gui.combo_box(id+"target","Target",dsp.targets,r["target"]))
      session.update(s,r,"math",gui.combo_box(id+"math","Shape",dsp.operations,r["math"]))
      def int prior=int(r.get("polarity",0))
      def int polarity=gui.combo_box(id+"polarity","Polarity",dsp.polarities,prior)
      if polarity!=prior { session.update(s,r,"polarity",polarity) }
      def f64 depth=float(r["depth"])
      session.update(s,r,"depth",gui.knob(id+"depth","Depth",depth,-1.0,1.0,depth<0.0 ? -depth : depth))
      if source<=5 || (source>=15 && source<=18) {
         def label=source==4 ? "Envelope speed" : (source==5 ? "Response" : "Rate (Hz)")
         session.update(s,r,"rate",gui.slider_float(id+"rate",label,r["rate"],0.05,32.0))
      }
      if source==5 {
         mut lanes=[]
         for t in song["tracks"] { lanes=lanes.append(t["name"]) }
         session.update(s,r,"lane",gui.combo_box(id+"lane","Follow",lanes,r["lane"]))
      }
      draw_preview(s,track,r,i)
      if gui.button(id+"remove","Remove route") {
         track["routes"]=slice(routes,0,i)+slice(routes,i+1,routes.len)
         session.edit(s)
         break
      }
   }
   if show_steps && gui.collapsing_header("modSteps","Step modulation",true) {
      def steps=track["mod_steps"]
      for i in range(8) {
         def f64 old=float(steps[i])
         def f64 value=gui.slider_float("mstep"+to_str(i),"Step "+to_str(i+1),old,-1.0,1.0)
         if value!=old { steps[i]=value session.edit(s) }
      }
   }
}
