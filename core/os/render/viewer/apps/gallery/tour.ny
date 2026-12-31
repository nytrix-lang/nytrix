;; The Overview is one parent scrolling surface. Only compact, in-flow
;; previews are submitted here; full workspaces live on their own routes.
module core.os.render.viewer.apps.gallery.tour(draw)
use core
use core.math (max,min)
use core.str as str
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.base.diagnostics.dump as profile

fn _setup(dict st,list catalog) {
   mut list groups=[],rows=[]
   ;; The list owns a nested scroll area; the other workspaces consume the
   ;; wheel for zoom. Keep all five in the sidebar, not in this surface.
   def list dedicated=["lists","plot","plot3d","texture","neural"]
   for category in ["Controls","Data & interaction","Graphics","Application design"] {
      mut list group=[]
      for item in catalog {
         if item.get("category","")==category && !dedicated.contains(item["id"]) {
            group=group.append(item)
            rows=rows.append(item)
         }
      }
      if group.len>0 { groups=groups.append([category,group]) }
   }
   st["groups"]=groups st["rows"]=rows
   st["parts"]={} st["heights"]={} st["positions"]={} st["submitted"]=[]
}

fn _estimate(str id,f64 z,f64 width) f64 {
   ;; Estimate only until the preview has been measured at this width.
   mut f64 h=78.0
   if id=="controls" || id=="inputs" || id=="table" { h=130.0 }
   elif id=="hotbox" || id=="nodes" || id=="curve" || id=="gizmo" || id=="vector" { h=245.0 }
   elif id=="plots" || id=="drawing" || id=="sequencer" || id=="viewgizmo" || id=="layout" { h=160.0 }
   elif id=="spinner" || id=="dials" { h=120.0 }
   elif id=="disabled" || id=="textselect" || id=="elm" { h=100.0 }
   h*z*(width<260.0*z ? 1.35 : 1.0)
}

@effects(all)
fn draw(dict st,list catalog,fnptr draw_example,any win) {
   if !st.contains("groups") { _setup(st,catalog) }
   def dict parts=st["parts"],positions=st["positions"]
   def f64 z=gui.scale(),width=gui.remaining_w()
   if int(st.get("layout_width",-1))!=int(width) || float(st.get("layout_scale",0.0))!=z {
      st["heights"]={}
      st["layout_width"]=int(width) st["layout_scale"]=z
   }
   def dict heights=st["heights"]
   def list clip=gui._current_clip()
   def f64 clip_top=float(clip[1]),clip_bottom=clip_top+float(clip[3])
   def f64 origin=gui._current_body_y_cache
   mut list submitted=[]
   def bool prof=profile.enabled()
   def list groups=st["groups"]
   for raw in groups {
      def list group=raw
      gui.spacer_px(8.0*z)
      gui.text_colored(to_str(group[0]),"accent")
      gui.separator()
      gui.spacer_px(4.0*z)
      def list items=group[1]
      for raw_item in items {
         def dict item=raw_item
         def str id=item["id"],scope_id="tour."+id
         def f64 y=gui._current_cursor_y_cache
         positions[id]=max(0.0,y-origin)
         def f64 estimate=float(heights.get(id,_estimate(id,z,width)))
         ;; Keep captured drags alive even if the pointer leaves the viewport.
         def str scope=gui._wid(scope_id+"/")
         def bool capture=gui.mouse_down() && str.startswith(gui.active_id(),scope)
         if (y<clip_bottom && y+estimate>clip_top) || capture {
            if !parts.contains(id) { parts[id]={} }
            def int t=prof ? profile.now() : 0
            gui.text_colored(to_str(item["title"]),"text")
            gui.push_id(scope_id)
            draw_example(id,parts[id],win)
            gui.finish_layout_row()
            gui.pop_id()
            gui.spacer_px(12.0*z)
            heights[id]=max(1.0,gui._current_cursor_y_cache-y)
            submitted=submitted.append(id)
            if prof { profile.mark("overview."+id,t) }
         } else { gui.spacer_px(estimate) }
      }
   }
   st["submitted"]=submitted
}
