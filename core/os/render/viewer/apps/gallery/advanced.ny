;; Native advanced controls. Each example owns its model, and the gallery
;; submits only the selected example. The usage lines refer to the real APIs.
module core.os.render.viewer.apps.gallery.advanced(entries,draw,release,prepare,route_event,deactivate)
use core
use core.os.render.viewer.interface.toolkit.calendar as calendar
use core.os.render.viewer.interface.toolkit.curve as curve
use core.os.render.viewer.interface.toolkit.dials as dials
use core.os.render.viewer.interface.toolkit.gizmo as gizmo
use core.os.render.viewer.interface.toolkit.hotbox as hotbox
use core.os.render.viewer.interface.toolkit.midi as midi
use core.os.render.viewer.interface.toolkit.neural as neural
use core.os.render.viewer.interface.toolkit.plot as plot
use core.os.render.viewer.interface.toolkit.plot3d as plot3d
use core.os.render.viewer.interface.toolkit.sequencer as sequencer
use core.os.render.viewer.interface.toolkit.spinner as spinner
use core.os.render.viewer.interface.toolkit.textselect as textselect
use core.os.render.viewer.interface.toolkit.texture as texture
use core.os.render.viewer.interface.toolkit.vector as vector
use core.os.render.viewer.interface.toolkit.viewgizmo as viewgizmo

fn _entry(str id,str category,str section,str title,str description,str usage,str icon,str keywords) dict {
   {"id":id,"category":category,"section":section,"title":title,"description":description,"advanced":true,
      "snippet":"use core.os.render.viewer.interface.toolkit."+id+" as "+id+"\n"+usage,
      "icon":icon,"keywords":keywords}
}

fn entries() list {
   [
      _entry("hotbox","Controls","Inputs & actions","Pie menus & hotbox",
         "A context-sensitive command registry with radial marking gestures, nested choices, search and recent actions.",
         "hotbox.draw_demo(state)","more","radial pie marking command menu gestures imgui-hotbox"),
      _entry("textselect","Controls","Inputs & actions","Selectable text",
         "Select and copy read-only UTF-8 text with the mouse or keyboard. The adjacent editable field retains its own focus.",
         "def selected=textselect.select(\"report\",\"Report\",text)","text_file","TextSelect readonly clipboard text selection"),
      _entry("dials","Controls","Inputs & actions","Dials, wheels & progress",
         "Continuous and stepped rotary controls, linear wheels, arc progress and motion-aware activity indicators.",
         "state[\"gain\"]=dials.knob(\"gain\",\"Gain\",float(state[\"gain\"]),0.0,1.0,0.5)\ndials.arc_progress(\"progress\",\"Progress\",float(state[\"gain\"]))","sliders","knob wheel rotary arc progress spinner imspinner"),
      _entry("spinner","Controls","Inputs & actions","Motion & spinners",
         "Curated native procedural loading indicators, with opt-in reference catalog, speed, size, freeze and phase controls. Every animation is evaluated from geometry and time.",
         "_=spinner.draw(\"loading\",\"SpinnerAng\",{\"radius\":18.0,\"thickness\":2.5})","refresh","imspinner spinner loading progress activity indicator procedural rings bars dots shapes text reduced motion"),
      _entry("vector","Controls","Inputs & actions","XY & XYZ sliders",
         "Edit a two-dimensional pad or three-dimensional vector. The individual axis sliders provide precise values.",
         "state[\"xy\"]=vector.slider2d(\"xy\",\"Position\",state[\"xy\"])\nstate[\"xyz\"]=vector.slider3d(\"xyz\",\"Position\",state[\"xyz\"])","tool_move","2D 3D vector slider scalar axes XY XYZ"),
      _entry("calendar","Controls","Inputs & actions","Date picker",
         "A Gregorian calendar with bounded date selection, month and year navigation, leap days and optional clearing.",
         "state[\"date\"]=calendar.picker(\"date\",\"Date\",state[\"date\"],state[\"view\"])","calendar","date picker calendar leap year civil date"),
      _entry("plot","Graphics","Plots & graphs","Interactive 2D plots",
         "Pan, zoom and fit caller-supplied series, inspect individual data samples, and display lines, scatter, bars and heatmaps.",
         "_=plot.draw(\"data\",state,series,{\"title\":\"Measurements\"})","waveform","implot axes logarithmic scatter heatmap bars cursor"),
      _entry("plot3d","Graphics","Plots & graphs","Interactive 3D plots",
         "Orbit and pan real three-dimensional data, fit the axes, and inspect points, line series and surfaces.",
         "_=plot3d.draw(\"surface\",state,series)","file_3d","implot3d orthographic orbit surface scientific data"),
      _entry("curve","Graphics","Plots & graphs","Bézier & curve editor",
         "Edit time-ordered keys and cubic tangents, add and delete keys, and sample the authored curve.",
         "_=curve.draw(state,\"envelope\")","wave_sine","imcurve cubic bezier keyframes tangents easing envelope automation"),
      _entry("sequencer","Graphics","Canvas & motion","Range sequencer",
         "Move and resize ranges on multiple rows, change the zoom and scrub the current time.",
         "_=sequencer.draw(state,\"timeline\")","play","im-neo-sequencer timeline range clip keyframe scrub"),
      _entry("viewgizmo","Graphics","Canvas & motion","View orientation gizmo",
         "Orient a camera using axis targets and drag gestures. Inspect the resulting caller-owned camera pose.",
         "viewgizmo.draw_demo(state)","file_3d","ImViewGuizmo orientation orbit camera"),
      _entry("gizmo","Graphics","Canvas & motion","Transform gizmo",
         "Translate, rotate and scale a 3D transform with projected handles, local and world coordinate modes and optional snapping.",
         "gizmo.draw_demo(state)","tool_move","ImGuizmo transform translate rotate scale snap matrix"),
      _entry("texture","Graphics","Canvas & motion","Texture inspector",
         "Inspect real RGBA pixels with cursor-centered zoom, pan, channel views, selection and a pixel grid.",
         "texture.draw(\"texture\",state,source)","image","imgInspect imgui_tex_inspect zoomable image texel rgba sampling"),
      _entry("neural","Graphics","Plots & graphs","Neural graph & tensors",
         "Inspect a bounded caller-supplied neural graph and actual tensor data. The example uses a small evaluated model.",
         "def prepared=neural.prepare(model)\nneural.draw(\"network\",state,prepared)","node","nnview neural network tensor weights activation graph heatmap")
   ]
}

@effects(all)
fn draw(str id,dict state,bool tour=false) {
   if id=="calendar" { calendar.draw_demo(state) }
   elif id=="curve" { curve.draw_demo(state) }
   elif id=="dials" { dials.draw_demo(state) }
   elif id=="gizmo" { gizmo.draw_demo(state) }
   elif id=="hotbox" { hotbox.draw_demo(state) }
   elif id=="midi" { midi.draw_demo(state) }
   elif id=="neural" { neural.draw_demo(state) }
   elif id=="plot" { plot.draw_demo(state,tour ? 290.0 : 0.0) }
   elif id=="plot3d" { plot3d.draw_demo(state,tour ? 320.0 : 0.0) }
   elif id=="sequencer" { sequencer.draw_demo(state) }
   elif id=="spinner" { spinner.draw_demo(state,tour) }
   elif id=="textselect" { textselect.draw_demo(state) }
   elif id=="texture" { texture.draw_demo(state,tour ? 240.0 : 0.0) }
   elif id=="vector" { vector.draw_demo(state) }
   elif id=="viewgizmo" { viewgizmo.draw_demo(state) }
}

fn prepare(str id,dict state) {
   if id=="texture" { _=texture.prepare_demo(state) }
}

fn release(str id,dict state) {
   if id=="texture" { texture.cleanup_demo(state) }
}

fn route_event(str id,dict state,int typ,dict data) bool {
   if id=="hotbox" { return hotbox.demo_event(state,typ,data) }
   false
}

fn deactivate(str id,dict state) {
   if id=="hotbox" && is_dict(state.get("hotbox",nil)) {
      hotbox.cancel(state["hotbox"])
      state["hotbox_was_down"]=false state["hotbox_skip_char"]=false state["hotbox_scope"]=[]
   }
}
