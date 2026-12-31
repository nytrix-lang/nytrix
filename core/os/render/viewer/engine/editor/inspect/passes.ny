;; Read-only renderer inspection. The renderer owns every texture; an
;; inspection borrow expires at the next frame boundary.
module core.os.render.viewer.engine.editor.inspect.passes(meshlets_on,set_meshlets,catalog,catalog_for,filtered,selected_id,active,current_label,selector_open,select_target,request_target,clear_target,return_to_lit,reset_frame,capture,draw,draw_selector)
use core
use core.math (min,max,clamp)
use core.str as str
use core.os.render as gfx
use core.os.render.backend.vk.renderer as vk
use core.os.render.backend.vk.state as vks
use core.os.render.viewer.interface.toolkit.gui as gui

;; ID, full label, command, compact label, description.
def list _shading=[
   ["lit","Lit","shading lit","Lit","Standard material lighting"],
   ["normals","Normals","shading normals","Normals","Surface normal colors"],
   ["mr","Roughness / metallic","shading mr","Metal/rough","Material roughness and metalness"],
   ["ao","Ambient occlusion","shading ao","AO","Ambient occlusion view"],
   ["gi","Indirect light","shading gi","Indirect","Indirect lighting view"],
   ["wireframe","Wireframe","shading wireframe","Wireframe","Triangle edges"],
   ["meshlets","Meshlets","shading meshlets","Meshlets","Color each geometry cluster"],
   ["shadow","Sun visibility","shading shadow","Sun","White receives sunlight. Dark pixels are shadowed."],
   ["refraction","Refraction","shading refraction","Refraction","Transmitted radiance through glass and other optical surfaces"],
   ["culling","Face culling","shading culling","Culling","Visible front faces in teal and surviving back faces in coral"]
]

;; ID, full label, group, description, viewport-aligned, compact label.
def list _targets=[
   ["scene_color","Scene color","Scene output","After scene AA, before editor overlays",true,"Scene color"],
   ["view_depth","View depth / emission","Geometry inputs","Raw packed depth (RG), emission (B)",true,"View depth"],
   ["reflection_source","Reflection source","Geometry inputs","Encoded opaque radiance for reflections",true,"Reflection"],
   ["sun_depth","Sun depth","Shadow inputs","Raw packed light-space depth, last cascade",false,"Sun depth"],
   ["shadow_atlas","Shadow atlas","Shadow inputs","Depth and second moment bands in red",false,"Shadows"],
   ["screen_hiz","Screen Hi-Z","Screen-space inputs","Minimum-depth levels in red",false,"Hi-Z"]
]

mut bool _clusters=false

fn meshlets_on() bool { _clusters }

fn set_meshlets(bool enabled) { _clusters=enabled }
mut str _selected=""
mut str _search=""
mut bool _open=false
mut bool _scene_done=false
def dict _empty_capture={}
mut dict _scene_capture=_empty_capture
mut list _frame_rows=[]
mut bool _reset_scroll=false
mut bool _focus_search=false
mut str _list_focus=""

fn selected_id() str { _selected }

fn active() bool { _selected.len>0 }

fn selector_open() bool { _open && gui.any_popup_open() }

fn _shading_index(bool wire,int display) int { _clusters ? 6 : wire ? 5 : (display>=5 && display<=7 ? display+2 : int(clamp(display,0,4))) }

fn current_label(bool wire,int display) str {
   if active() {
      for entry in _targets { if entry[0]==_selected { return entry[1] } }
   }
   _shading[_shading_index(wire,display)][1]
}

fn _compact_label(bool wire,int display) str {
   if active() {
      for entry in _targets { if entry[0]==_selected { return entry[5] } }
   }
   _shading[_shading_index(wire,display)][3]
}

fn _format(int format) str {
   match format {
      37 -> { return "RGBA8" }
      43 -> { return "RGBA8 sRGB" }
      44 -> { return "BGRA8" }
      50 -> { return "BGRA8 sRGB" }
      97 -> { return "RGBA16F" }
      100 -> { return "R32F" }
      _ -> { return "" }
   }
}

fn _valid(any target) bool {
   is_dict(target) && is_int(target.get("texture")) && is_int(target.get("width")) &&
   is_int(target.get("height")) && is_int(target.get("format")) &&
   int(target.get("texture",-1))>0 && int(target.get("texture",-1))<1024 &&
   int(target.get("width",0))>0 && int(target.get("height",0))>0 && _format(int(target.get("format",0))).len>0
}

fn catalog_for(dict resources,bool capture_supported) list {
   "Catalog known targets only. Availability of scene color means it can be captured on demand."
   mut list rows=[]
   for entry in _shading {
      rows=rows.append({"id":entry[0],"label":entry[1],"short":entry[3],"group":"Shading views","action":entry[2],
            "description":entry[4],"available":true,"ready":true,"target":false})
   }
   for entry in _targets {
      def resource=resources.get(entry[0],{})
      def bool ready=_valid(resource)
      def bool available=ready || (entry[0]=="scene_color" && capture_supported)
      def format=ready ? _format(int(resource.get("format"))) : ""
      def detail=ready ? to_str(resource.get("width"))+" x "+to_str(resource.get("height"))+" | "+format :
      (available ? "Capture on select" : "Not produced this frame")
      rows=rows.append({"id":entry[0],"label":entry[1],"short":entry[5],"group":entry[2],"description":entry[3],"viewport":entry[4],
            "action":"","available":available,"ready":ready,"target":true,
            "texture":ready ? int(resource.get("texture")) : -1,
            "width":ready ? int(resource.get("width")) : 0,"height":ready ? int(resource.get("height")) : 0,
            "format":format,"detail":detail})
   }
   rows
}

fn filtered(list rows,str query) list {
   def words=str.split_words(str.lower(query))
   if words.len==0 { return rows }
   mut list out=[]
   for row in rows {
      def text=str.lower(row.get("label","")+" "+row.get("short","")+" "+row.get("group","")+" "+
         row.get("description","")+" "+row.get("id","")+" "+row.get("detail",""))
      mut bool match_all=true
      for word in words { if !str.str_contains(text,word) { match_all=false } }
      if match_all { out=out.append(row) }
   }
   out
}

fn catalog() list {
   if !_scene_done || !gfx.vk_available() || !vks.frame_open() { return catalog_for({},false) }
   if _frame_rows.len>0 { return _frame_rows }
   def resources=vk.inspection_targets()
   ;; A glass or AA capture is not necessarily the completed scene. Only
   ;; accept the adapter's own post-AA capture and never an active glass slot.
   resources["scene_color"]=_scene_capture
   _frame_rows=own(catalog_for(resources,vk.inspection_scene_supported()))
   _frame_rows
}

fn _entry(str id) dict {
   for row in catalog() { if row.get("id")==id { return row } }
   return {}
}

fn select_target(str id) bool {
   def row=_entry(id)
   if !row.get("target",false) || !row.get("available",false) { return false }
   _selected=id
   true
}

fn request_target(str id) bool {
   "Commands may select a known target outside a frame; drawing still requires current production."
   for row in _targets { if row[0]==id { _selected=id return true } }
   false
}

fn clear_target() { _selected="" _clusters=false }

fn return_to_lit() str {
   clear_target()
   "shading lit"
}

fn reset_frame() {
   _scene_done=false
   _scene_capture=_empty_capture
   if _frame_rows.len>0 { _frame_rows=[] }
}

fn capture() bool {
   "Called after scene AA, before world gizmos, preview and GUI. Normal mode does no copy."
   if _scene_done { return active() && _entry(_selected).get("ready",false) }
   _scene_done=true
   if !active() || !gfx.vk_available() || !vks.frame_open() { return false }
   if _selected=="scene_color" && vk.inspection_scene_supported() {
      if gfx.renderer_capture_scene_color_resume_pass() {
         _scene_capture=vk.inspection_targets().get("scene_color",{})
      }
      ;; Do not leave the transmission flag active during subsequent UI draws.
      _=gfx.renderer_clear_scene_color_capture()
   }
   _entry(_selected).get("ready",false)
}

fn draw(f64 x,f64 y,f64 w,f64 h) bool {
   "Present the selected current-frame image using the caller's UI projection. No readback or texture ownership."
   if !active() || !_scene_done || w<=0.0 || h<=0.0 || !gfx.vk_available() || !vks.frame_open() { return false }
   def row=_entry(_selected)
   if !row.get("ready",false) { return false }
   def int tex=int(row.get("texture",-1)),tw=int(row.get("width",0)),th=int(row.get("height",0))
   def size=gfx.texture_size(tex)
   if tex<=0 || tw<=0 || th<=0 || size.len!=2 || int(size[0])!=tw || int(size[1])!=th { return false }
   if row.get("viewport",false) {
      ;; The source is the whole framebuffer, so use the same normalized
      ;; sub-rectangle as the editor viewport. The caller uses framebuffer pixels.
      def u0=clamp(x/float(tw),0.0,1.0),v0=clamp(y/float(th),0.0,1.0)
      def u1=clamp((x+w)/float(tw),0.0,1.0),v1=clamp((y+h)/float(th),0.0,1.0)
      if u1<=u0 || v1<=v0 { return false }
      return gfx.draw_sprite(tex,x,y,w,h,u0,v0,u1,v1)
   }
   def fit=min(w/float(tw),h/float(th))
   def dw=float(tw)*fit,dh=float(th)*fit
   ;; Atlases and light-space captures use their actual aspect ratio.
   _=gfx.draw_rect(x,y,w,h,[0.035,0.035,0.035,1.0])
   gfx.draw_sprite(tex,x+(w-dw)*0.5,y+(h-dh)*0.5,dw,dh)
}

fn _chevron(list r,f64 z,bool open) {
   ;; Draw an actual disclosure chevron independent of the installed font.
   if r.len!=4 || float(r[2])<36.0*z { return }
   def cx=float(r[0])+float(r[2])-10.0*z
   def cy=float(r[1])+float(r[3])*0.5
   def step=max(1.0,z)
   def color=gui.theme_color_u32(open ? "text" : "text_dim")
   for i in range(5) {
      def dy=(open ? -1.0 : 1.0)*(float(i)-2.0)*step
      _=gui.paint_rect(cx-4.0*step+float(i)*step,cy+dy,step,2.0*step,color)
      _=gui.paint_rect(cx+4.0*step-float(i)*step,cy+dy,step,2.0*step,color)
   }
}

fn _wrapped(str text,f64 width,f64 z) {
   ;; Use a conservative body-text width; keep metadata and the explanation
   ;; in separate lines rather than squeezing them into competing columns.
   def limit=int(max(8.0,width/(8.0*z)))
   mut str line=""
   for word in str.split_words(text) {
      if line.len>0 && line.len+word.len+1>limit {
         gui.text_colored(line,"text_dim")
         line=""
      }
      line=line.len>0 ? line+" "+word : word
   }
   if line.len>0 { gui.text_colored(line,"text_dim") }
}

fn _row_height(dict row,f64 z) f64 {
   row.get("target",false) ? max(38.0*z,2.0*gui.text_line_height()+10.0*z) : 24.0*z
}

fn _rows_height(list rows,f64 z) f64 {
   mut f64 h=4.0*z
   mut str group=""
   def gap=gui.layout_gap()
   for row in rows {
      if row.get("group")!=group {
         group=row.get("group")
         h+=gui.text_line_height()+gap
      }
      h+=_row_height(row,z)+gap
   }
   h
}

fn _reveal_focus(list rows,str focus,f64 height,f64 z) {
   mut f64 top=2.0*z
   mut str group=""
   def gap=gui.layout_gap()
   for row in rows {
      if row.get("group")!=group {
         group=row.get("group")
         top+=gui.text_line_height()+gap
      }
      def h=_row_height(row,z)
      if str.endswith(focus,"::pass_"+row.get("id")) {
         _=gui.scroll_area_ensure_visible("pass_rows",top,top+h,max(1.0,height-8.0*z))
         return
      }
      top+=h+gap
   }
}

fn draw_selector(bool wire,int display,f64 width=0.0) str {
   "Compact selector; the searchable catalog is built only while its popup is open."
   def current=current_label(wire,display)
   def z=gui.scale()
   def button_width=width>0.0 ? width : min(112.0*z,gui.remaining_w())
   mut str short=_compact_label(wire,display)
   if button_width<96.0*z {
      if short=="Metal/rough" { short="MR" }
      elif short=="Scene color" { short="Color" }
      elif short=="View depth" { short="Depth" }
      elif short=="Reflection" { short="Reflect." }
   }
   if gui.button("studio_shading",short,button_width,24.0*z) {
      if gui.popup_open("pass_popup") { gui.close_popup() }
      else {
         _search=""
         _reset_scroll=true
         _focus_search=true
         _list_focus=""
         def rect=gui.last_item_rect()
         gui.open_popup("pass_popup",rect[0],float(rect[1])+float(rect[3]))
      }
   }
   _open=gui.popup_open("pass_popup")
   _chevron(gui.last_item_rect(),z,_open)
   if gui.item_hovered() && !_open { _=gui.tooltip(current+" - render views and passes") }
   mut str action=""
   if !_open { return action }
   def fb=gfx.framebuffer_size_f64()
   def popup_width=max(1.0,min(326.0*z,float(fb[0])-8.0*z))
   if gui.begin_popup("pass_popup",popup_width) {
      def top=float(gui.last_item_rect()[1])
      def all=catalog()
      def full_width=gui.remaining_w()
      gui.text_colored("Current: "+(full_width<240.0*z ? short : current),"text")
      if active() {
         for row in all {
            if row.get("id")!=_selected { continue }
            if row.get("ready",false) {
               gui.text_colored("Ready this frame","text_dim")
               gui.text(row.get("detail"))
            } else {
               gui.text_colored(row.get("available",false) ? "Not captured this frame" : "Not produced this frame","text_dim")
            }
            _wrapped(row.get("description"),full_width,z)
         }
      }
      if active() || wire || display!=0 {
         if gui.button("pass_return_lit","Return to Lit",full_width,24.0*z) {
            action=return_to_lit()
         }
      }
      def before_search=_search
      _search=gui.input_text("pass_search","",_search,"Search passes",0.0)
      if _focus_search {
         _=gui.request_focus(gui.last_item_id())
         _focus_search=false
      }
      def rows=filtered(all,_search)
      ;; Measure the actual header extent, then give the list the remaining
      ;; space. The popup may shift above the anchor in a short framebuffer.
      def r=gui.last_item_rect()
      def header_h=float(r[1])+float(r[3])-top+gui.layout_gap()
      def budget=max(34.0*z,min(760.0*z,float(fb[1])-header_h-24.0*z))
      def natural=_rows_height(rows,z)
      def scrolling=rows.len>0 && natural>budget
      def focus=gui.focused_id()
      if scrolling {
         _=gui.set_scroll_area_content_hint("pass_rows",natural)
         if _reset_scroll || before_search!=_search {
            _=gui.scroll_area_ensure_visible("pass_rows",0.0,1.0,budget)
         } elif focus!=_list_focus {
            _reveal_focus(rows,focus,budget,z)
         }
         _=gui.begin_scroll_area("pass_rows",0.0,budget)
      }
      _reset_scroll=false
      _list_focus=focus
      mut str group=""
      mut bool close=false
      for row in rows {
         if row.get("group")!=group {
            group=row.get("group")
            gui.indent(6.0*z)
            gui.text_colored(group,"text_dim")
            gui.unindent()
         }
         def id=row.get("id")
         def bool target=row.get("target")
         def bool available=row.get("available")
         def bool chosen=target ? _selected==id : (!active() && id==_shading[_shading_index(wire,display)][0])
         def label=gui.remaining_w()<185.0*z ? row.get("short") : row.get("label")
         gui.begin_disabled(!available)
         def clicked=gui.selectable("pass_"+id,label,chosen,0.0,_row_height(row,z),row.get("detail",""))
         gui.end_disabled()
         if gui.item_hovered() { _=gui.tooltip(row.get("label")+" - "+row.get("description")+(target ? ". "+row.get("detail","") : "")) }
         if clicked && available && action.len==0 && !close {
            if target {
               if select_target(id) { close=true }
            } else {
               clear_target()
               action=row.get("action")
            }
         }
      }
      if scrolling { gui.end_scroll_area() }
      if rows.len==0 {
         gui.text_colored("No matching passes","text_dim")
         if gui.button("pass_clear_search","Clear search",full_width,24.0*z) {
            _search="" _reset_scroll=true _focus_search=true
         }
      }
      gui.end_popup()
      ;; End the popup before closing it. The GUI stores its window state
      ;; during end_popup; closing first can resurrect its pointer bounds.
      if close || action.len>0 { gui.close_popup() _open=false }
   }
   action
}
