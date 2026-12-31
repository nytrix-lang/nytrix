;; The showcase registry is the adapter between the navigator and the real
;; example modules. Examples own their mutable data; this module owns metadata.
module core.os.render.viewer.apps.gallery.registry(entries,tools,is_tool,draw,after,frame,event,close_dialogs,prepare,release,route_event)
use core
use core.os.render.viewer.apps.gallery.controls as controls
use core.os.render.viewer.apps.gallery.canvases as canvases
use core.os.render.viewer.apps.gallery.layouts as layouts
use core.os.render.viewer.apps.gallery.diagnostics as diagnostics
use core.os.render.viewer.apps.gallery.advanced as advanced
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.gallery.tour as tour
use core.os.render.viewer.apps.gallery.overviewcontrols as preview_controls
use core.os.render.viewer.apps.gallery.overviewgraphics as preview_graphics
use core.os.render.viewer.apps.gallery.overviewapp as preview_app

fn _entry(str id,str category,str section,str title,str description,str snippet,str icon,str keywords="") dict {
   {"id":id,"category":category,"section":section,"title":title,"description":description,
      "snippet":snippet,"icon":icon,"keywords":keywords}
}

fn entries() list {
   mut list result=[
      _entry("everything","Start here","Start here","Overview",
         "Try simple live widgets here. Open any full example from the sidebar.",
         "if gui.button(\"run\",\"Run\") { st[\"clicks\"]+=1 }\nst[\"quality\"]=gui.combo_box(\"quality\",\"Quality\",[\"Draft\",\"Final\"],int(st[\"quality\"]))\nst[\"exposure\"]=gui.slider_float(\"exposure\",\"Exposure\",float(st[\"exposure\"]),0.0,1.0)","layout_grid","all complete overview advanced single page gallery tour widgets controls dropdowns"),
      _entry("dropdowns","Controls","Inputs & actions","All dropdowns",
         "Compare standard, compact-width, long scrolling and disabled combo boxes side by side, with live selections shown below.",
         "st[\"quality\"]=gui.combo_box(\"quality\",\"Quality\",[\"Draft\",\"Final\"],int(st[\"quality\"]))\ngui.begin_disabled(true)\nst[\"locked\"]=gui.combo_box(\"locked\",\"Locked\",[\"One\",\"Two\"],0)","more","combo_box dropdown combobox select options scrolling disabled compact long list choice"),
      _entry("controls","Controls","Inputs & actions","Buttons & choices",
         "Count button presses, toggle an icon button, choose a quality setting and switch between radio options. Try keyboard focus and activation.",
         "if gui.button(\"count\",\"Count\") { st[\"count\"]+=1 }\nst[\"grid\"]=gui.checkbox(\"grid\",\"Show grid\",st[\"grid\"])\nst[\"quality\"]=gui.combo_box(\"quality\",\"Quality\",[\"Draft\",\"Final\"],int(st[\"quality\"]))","sliders","radio_button combo_box toggle icon_button"),
      _entry("inputs","Controls","Inputs & actions","Text & numeric inputs",
         "Edit text, sliders, drag fields, a knob and a fader. Invalid text displays a warning; the progress bar follows exposure.",
         "st[\"name\"]=gui.input_text(\"name\",\"Name\",st[\"name\"],\"Type a name\")\nst[\"exposure\"]=gui.slider_float(\"exposure\",\"Exposure\",float(st[\"exposure\"]),0.0,1.0)\ngui.progress_bar(\"progress\",float(st[\"exposure\"]),\"Exposure\")","sliders","input_text slider_int drag_float drag_int knob fader progress_bar"),
      _entry("disabled","Controls","State & color","Disabled controls",
         "Lock or unlock a button and slider. Disabled inputs retain their values and cannot activate.",
         "gui.begin_disabled(bool(st[\"locked\"]))\nif gui.button(\"apply\",\"Apply\") { st[\"count\"]+=1 }\ngui.end_disabled()","lock","disabled state accessibility"),
      _entry("colors","Controls","State & color","Color pickers",
         "Change a shared RGBA color with the triangle or square picker, or use the compact swatch. The picker mode is selectable in the live widget.",
         "st[\"rgba\"]=gui.color_picker4(\"picker\",\"Tint\",st[\"rgba\"],{\"picker_mode\":\"triangle\"})\nst[\"rgba\"]=gui.color_edit4(\"swatch\",\"Tint\",st[\"rgba\"])","color_triangle","HSV RGBA triangle square swatch"),
      _entry("lists","Data & interaction","Collections","Virtualized list",
         "Filter a 10,000-row list, jump to the first or last item, and select rows without submitting every item each frame.",
         "st[\"selected\"]=gui.list_view(\"assets\",st[\"rows\"],0.0,176.0,int(st[\"selected\"]))","layout_list","list_view virtualized filter selection scroll"),
      _entry("table","Data & interaction","Collections","Sortable table",
         "Sort and resize table columns, and select an asset while maintaining the data ID independently of row order.",
         "if gui.begin_table(\"assets\",[\"Name\",\"KB\"],[2.0,1.0]) {\n   if gui.table_next_row(false) {\n      gui.table_text(\"Lantern\")\n      gui.table_text(\"48\")\n   }\n   gui.end_table()\n}","layout_grid","table sortable resizable columns"),
      _entry("drag","Data & interaction","Collections","Typed drag & drop",
         "Drag a mesh or material into its matching slot. Incompatible payload types are rejected.",
         "_=gui.button(\"source\",\"Lantern\")\ngui.drag_source(\"mesh\",\"Lantern\",\"Mesh: Lantern\")\n_=gui.button(\"target\",\"Mesh slot\")\ndef payload=gui.drop_target(\"mesh\")","move","drag_source drop_target payload"),
      _entry("overlays","Data & interaction","Feedback","Popups & menus",
         "Open nested popup menus, choose a quality setting and right-click the context target for actions.",
         "if gui.button(\"actions\",\"Open actions\") { gui.open_popup(\"popup\") }\nif gui.begin_popup(\"popup\",220.0) {\n   if gui.menu_item(\"info\",\"Show info\") { gui.toast(\"Info\") }\n   gui.end_popup()\n}","more","popup menu_item begin_context_menu"),
      _entry("dialogs","Data & interaction","Feedback","Stock dialogs",
         "Open message, text input and file dialogs. The file example selects a path without changing files.",
         "if gui.button(\"message\",\"Message\") { gui.dialog_open(\"confirm\") }\ndef result=gui.message_dialog(\"confirm\",\"Confirm\",\"Apply changes?\",[\"Apply\",\"Cancel\"])\nif result==0 { gui.toast(\"Applied\") }","info","message_dialog file_dialog text_input_dialog"),
      _entry("feedback","Data & interaction","Feedback","Notifications & clipboard",
         "Try success and error toasts, edit clipboard text and copy or paste using a native window.",
         "if gui.button(\"notice\",\"Notify\") { gui.toast(\"Action completed\") }\nif gui.button(\"error\",\"Error\") { gui.toast(\"Example error\",true) }","alert","toast clipboard item_status"),
      _entry("plots","Graphics","Plots & graphs","Waveform & spectrum",
         "Adjust an analytic signal generator and inspect the waveform and harmonic amplitudes. All samples are generated locally.",
         "_=gui.plot_lines(\"waveform\",st[\"samples\"],\"Waveform\",0.0,120.0*gui.scale())\n_=gui.plot_lines(\"spectrum\",st[\"bins\"],\"Spectrum\",0.0,120.0*gui.scale(),gui.theme_color(\"ok\"),true)","waveform","plot_lines spectrum signal graph"),
      _entry("nodes","Graphics","Plots & graphs","Node graph",
         "Select and move nodes in a responsive signal graph. The example uses fixed links between real node ports.",
         "st[\"nodes\"]=gui.node_canvas(\"graph\",st[\"nodes\"],[[0,0,2,0],[1,0,2,1],[2,0,3,0]],0.0,280.0*gui.scale())","node","node_canvas graph links ports"),
      _entry("drawing","Graphics","Canvas & motion","Grid & paint",
         "Change geometry, stroke and grid spacing and toggle a nested scissor region to see the toolkit's drawing and clipping behavior.",
         "def r=gui.grid_canvas(\"canvas\",\"Paint\",0.0,220.0*gui.scale())\ngui.push_clip_rect(r)\n_=gui.paint_rect(float(r[0])+8.0,float(r[1])+8.0,40.0,24.0,gui.theme_color(\"accent\"))\ngui.pop_clip_rect()","layout_grid","grid_canvas paint_rect paint_text push_clip_rect"),
      _entry("motion","Graphics","Canvas & motion","Spring & easing",
         "Move a spring target and scrub linear and cubic tweens. Frequency and damping affect the live spring response.",
         "use core.os.render.viewer.interface.toolkit.anim as anim\ndef value=gui.animate_value(\"spring\",float(st[\"target\"]),anim.spring(2.0,0.65))\ndef eased=anim.tween(0.0,1.0,0.45,1.0,\"cubic\")","play","animate_value spring tween easing animation"),
      _entry("layout","Application design","Layouts","Flex, XML & grid",
         "Adjust row and column layout, spacing and justification, then interact with declarative form widgets and a responsive grid.",
         "use core.os.render.viewer.interface.toolkit.flex as flex\ndef tree=flex.from_xml(\"<row w='grow'><button id='apply' action='apply'>Apply</button></row>\")\ndef solved=flex.solve(tree,gui.remaining_w(),120.0,{\"styled\":gui.measure_flex_text})\ndef actions=gui.draw_flex_commands(flex.render_commands(solved),x,y,values)","layout_grid","flex XML grid components utility classes"),
      _entry("elm","Application design","Layouts","Elm model & view",
         "Change a counter through messages and inspect the resulting model and revision. The view and update function are separate.",
         "use core.os.render.viewer.base.host.elm as elm\ndef snapshot=elm.snapshot(app,elm_view)\nfor action in actions { elm.dispatch(app,action,elm_update) }","code","Elm model view update dispatch"),
      _entry("style","Application design","Appearance","Scoped styles",
         "Generate a semantic palette and apply it to local controls without changing the showcase theme.",
         "def palette=gui.generate_palette(st[\"background\"],st[\"surface\"],st[\"accent\"])\ndef style={\"active\":{\"background\":palette[\"surface\"],\"text\":palette[\"text\"]}}\n_=gui.button(\"preview\",\"Preview\",0.0,0.0,style)","color_square","palette style theme button slider"),
      _entry("icons","Application design","Appearance","SVG icon browser",
         "Search the available SVG names, page through them, change raster size and preview a selected sprite.",
         "use core.os.render.viewer.interface.toolkit.icons as icons\n_=icons.warm_sprites(visible,pixels)\ndef sprite=icons.icon_sprite(name,pixels)\n_=gui.icon_button(\"icon\",sprite,name)","asset_grid","SVG sprite icon_sprite warm_sprites raster")
   ]
   for row in advanced.entries() { result=result.append(row) }
   result
}

fn tools() list {
   "Internal development tooling, deliberately excluded from widget navigation and the public Overview."
   [
      _entry("midi","Audio & MIDI","MIDI & OSC","MIDI monitor & OSC",
         "Observe supplied MIDI events and preview encoded OSC messages. The interactive example is simulated and never opens a device or sends network traffic.",
         "use core.os.render.viewer.interface.toolkit.midi as midi\nmidi.draw_demo(state)","file_audio","midi2osc MIDI1 note CC pitch bend OSC controller monitor"),
      _entry("input","Diagnostics","Input & accessibility","Input & accessibility",
         "Inspect focus, pointer capture and the previous frame's accessibility tree. Try actions on the demo controls and observe redacted input events.",
         ";; Before gui.begin_frame()\ndef tree=gui.accessibility_tree()\ndef focused=gui.focused_id()\ndef hot=gui.hovered_id()\ndef active=gui.active_id()\n;; After submitting an enabled demo control\n_=gui.accessibility_action(gui.last_item_id(),\"focus\")","info","input focus keyboard touch events accessibility_tree accessibility_action disabled inspector"),
      _entry("metrics","Diagnostics","Renderer","Frame & backend metrics",
         "Inspect frame deltas, backend capabilities and available renderer counters. Timing history uses measured frame data; unsupported counters stay unavailable.",
         "use core.os.render as gfx\n;; Before beginning the next frame\ndef dt=gfx.get_frame_time()\ndef stats=gfx.renderer_frame_stats()\ndef caps=gfx.backend_capabilities()","history","metrics frame delta FPS backend renderer_frame_stats backend_capabilities GPU CPU timing")
   ]
}

fn is_tool(str id) bool { id=="midi" || id=="input" || id=="metrics" }

fn _initialize(dict model,dict defaults) {
   for k in defaults.keys() { model[k]=defaults[k] }
}

fn _draw_single(str id,dict model,any win,bool embedded=false) {
   if id=="colors" {
      if model.len==0 { _initialize(model,{"picked":[0.71,0.63,1.0,1.0],"picker_mode":"triangle","show_swatch":true}) }
      controls.draw_colors(model)
   } elif id=="dropdowns" {
      if model.len==0 { _initialize(model,controls.create()) }
      controls.draw(model,"dropdowns")
   } elif ["controls","inputs","disabled","lists","table","drag","overlays","dialogs","feedback"].contains(id) {
      if model.len==0 { _initialize(model,controls.create()) }
      controls.draw(model,id=="controls" ? "actions" : id=="lists" ? "virtual" : id=="overlays" ? "menus" : id)
   } elif id=="plots" || id=="nodes" || id=="drawing" || id=="motion" {
      if model.len==0 { _initialize(model,canvases.create()) }
      canvases.draw(model,id)
   } elif id=="layout" || id=="elm" || id=="style" || id=="icons" {
      if model.len==0 { _initialize(model,layouts.create()) }
      layouts.draw(model,id)
   } elif id=="input" || id=="metrics" {
      if model.len==0 { _initialize(model,diagnostics.create()) }
      diagnostics.draw(model,id)
   } else { advanced.draw(id,model,embedded) }
}

@effects(all)
fn _draw_tour_example(str id,dict model,any win) {
   if ["layout","elm","style","icons"].contains(id) { preview_app.draw(id,model) }
   elif ["plots","nodes","drawing","motion","curve","sequencer","viewgizmo","gizmo","vector","dials","spinner"].contains(id) { preview_graphics.draw(id,model) }
   else { preview_controls.draw(id,model) }
}

@effects(all)
fn draw(str id,dict model,any win) {
   if id=="everything" {
      if !model.contains("catalog") { model["catalog"]=entries() }
      tour.draw(model,model["catalog"],_draw_tour_example,win)
      def dict parts=model["parts"]
      if parts.contains("hotbox") && !model["submitted"].contains("hotbox") { advanced.deactivate("hotbox",parts["hotbox"]) }
   } else { _draw_single(id,model,win) }
}

fn prepare(str id,dict model) {
   if id!="everything" { advanced.prepare(id,model) }
}

fn release(str id,dict model) {
   if id=="everything" {
      def dict parts=model.get("parts",{})
      if parts.contains("hotbox") { advanced.deactivate("hotbox",parts["hotbox"]) }
      if gui.dialog_is_open("overview_msg") { gui.dialog_close("overview_msg") }
   } else { advanced.release(id,model) }
}

fn route_event(str id,dict model,int typ,dict data) bool {
   if id=="everything" {
      def dict parts=model.get("parts",{})
      if parts.contains("hotbox") && model.get("submitted",[]).contains("hotbox") { return advanced.route_event("hotbox",parts["hotbox"],typ,data) }
      return false
   }
   advanced.route_event(id,model,typ,data)
}

fn after(str id,dict model,any win) {
   if id=="dialogs" && model.len>0 { controls.draw_dialogs(model) }
   elif id=="everything" && model.len>0 {
      def dict parts=model.get("parts",{})
      if parts.contains("dialogs") { preview_controls.after(parts["dialogs"]) }
   }
}

fn frame(str id,dict model,f64 dt=-1.0) {
   if (id=="input" || id=="metrics") && model.len>0 { diagnostics.frame(model,dt) }
}

fn event(str id,dict model,int typ,dict data) {
   if (id=="input" || id=="metrics") && model.len>0 { diagnostics.event(model,typ,data) }
}

fn close_dialogs() {
   for id in ["demo_msg","demo_text","demo_file","overview_msg"] {
      if gui.dialog_is_open(id) { gui.dialog_close(id) }
   }
}
