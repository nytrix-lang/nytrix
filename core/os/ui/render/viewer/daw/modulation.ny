module core.os.ui.render.viewer.daw.modulation(matrix,assign)
use core
use core.os.sound.daw.modulation as dsp
use core.os.ui.render.viewer.daw.session as session
use core.os.ui.render.viewer.gui as gui

fn _route(int source,int target,f64 depth=0.0) dict {
   {"source":source,"target":target,"math":0,"lane":0,"rate":2.0,"depth":depth}
}

fn _assign_source(dict s,dict track,int source,int target) {
   def routes=track["routes"]
   for route in routes {
      if route["source"]==source && route["target"]==target { return }
   }
   if routes.len>=4 {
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
         _=gui.tooltip("Drag to Cutoff, Drive or Stereo width")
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
   if routes.len<4 && gui.button("addRoute","Add route") {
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
      def f64 depth=float(r["depth"])
      session.update(s,r,"depth",gui.knob(id+"depth","Depth",depth,-1.0,1.0,depth<0.0 ? -depth : depth))
      if source<=5 {
         def label=source==4 ? "Envelope speed" : (source==5 ? "Response" : "Rate (Hz)")
         session.update(s,r,"rate",gui.slider_float(id+"rate",label,r["rate"],0.05,32.0))
      }
      if source==5 {
         mut lanes=[]
         for t in song["tracks"] { lanes=lanes.append(t["name"]) }
         session.update(s,r,"lane",gui.combo_box(id+"lane","Follow",lanes,r["lane"]))
      }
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
