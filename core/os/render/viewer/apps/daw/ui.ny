;; Studio-style transport, pattern grid, arrangement and instrument inspector.
module core.os.render.viewer.apps.daw.ui(draw,event)
use core
use core.os.time (ticks)
use core.os.sound.daw.take as recorder
use core.os.render.viewer.apps.daw.drops as drops
use core.os.render.viewer.apps.daw.modulation as mod_ui
use core.os.sound.daw.patterns as patterns
use core.os.render.viewer.apps.daw.tracker as tracker
use core.os.render.viewer.apps.daw.noteblocks as note_blocks
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.piano as piano
use core.os.render.viewer.apps.daw.waveforms as waveforms
use core.os.render.viewer.apps.daw.clips as clips
use core.os.render.viewer.apps.daw.selection as selection
use core.os.render.viewer.apps.daw.browser as browser
use core.os.sound.daw.curves as curves
use core.str as str
use core.os.render.viewer.apps.daw.workspace as workspace
use core.os.render.viewer.apps.daw.guide as guide
use core.os.render.viewer.apps.daw.devices as devices
use core.os.render.viewer.apps.daw.mixer as mixer
use core.math (max,min,sqrt)
use core.os.path as path
use core.os.render.viewer.apps.files.browser.picker as picker
use core.os.sound.daw.engine as engine
use core.os.sound.daw.rack as rack
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.performance as performance
use core.os.render.viewer.apps.daw.synth as synth
use core.os.render.viewer.apps.daw.soundfont as sfui
use core.os.render.viewer.apps.daw.graph as graph
use core.os.render.viewer.apps.daw.effects as effect_ui
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.apps.daw.generate as generate
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key
use core.os.render.window.platform.api (ACTION_REPEAT)

def fixed={"pinned":true,"titlebar":false,"movable":false,"resizable":false,"closable":false,"collapsible":false}
def fixed_chrome={"pinned":true,"titlebar":false,"movable":false,"resizable":false,"closable":false,"collapsible":false,"scrollable":false}
def list piano_keys=[key.KEY_A,key.KEY_W,key.KEY_S,key.KEY_E,key.KEY_D,key.KEY_F,key.KEY_T,key.KEY_G,key.KEY_Y,key.KEY_H,key.KEY_U,key.KEY_J,key.KEY_K,key.KEY_O,key.KEY_L,key.KEY_P,key.KEY_SEMICOLON]

fn _window(str id,f64 x,f64 y,f64 w,f64 h) bool {
   if !gui.window_visible(id) { gui.show_window(id,true) }
   gui.apply_window_rect(id,[x,y,w,h])
   gui.begin_window(id,"",x,y,w,h,(id=="transport" || id=="studioNav" || id=="studioStatus") ? fixed_chrome : fixed)
}

fn _transport(dict s) {
   _=session.playback(s,s["playing"] ? engine.PAUSE : engine.PLAY)
}

fn _browse(dict s,bool soundfonts=false) {
   def open=!s.get("browse",false)
   s["browse"]=open
   s["add_zone"]=false
   s["browse_soundfont"]=open && soundfonts
   gui.clear_focus()
   if !open { return }
   piano.cancel(s)
   synth.release_workspace(s)
   session.release_keys(s)
   if !is_dict(s.get("browser")) { s["browser"]=picker.create(path.dirname(s["file"]),"library",true) }
   def browser_state=s["browser"]
   if browser_state.get("soundfonts",false)!=soundfonts {
      browser_state["soundfonts"]=soundfonts
      browser_state["models"]=true
      browser_state["dirty"]=true
      browser_state["query"]=""
      browser_state["message"]=""
   }
   s["browser"]["focus"]=true
}

fn _soundfont_imported(dict s) {
   s["synth_graph"]=0 s["synth_node"]="soundfont" s["synth_edit"]=true
   s["synth_scroll_reset"]=true s["synth_presets"]=false
   workspace.select_view(s,7)
}

fn _soundfont_file(str file) bool {
   def ext=str.lower(path.extname(file))
   ext==".sf2" || ext==".sf3"
}

fn _session_main_tab(int tab) int {
   if tab>=0 && tab<=2 { return 1 }
   if tab==7 { return 2 }
   if tab==5 { return 3 }
   if tab==6 { return 4 }
   0
}

fn _select_session_page(dict s,int choice) {
   if choice==0 { workspace.select_view(s,3) }
   elif choice==1 { workspace.select_view(s,int(s.get("note_workspace",1))) }
   elif choice==2 { workspace.select_view(s,7) }
   elif choice==3 { workspace.select_view(s,5) }
   elif choice==4 { workspace.select_view(s,6) }
}

fn _studio_index(int tab) int {
   if tab==4 { return 0 }
   if tab==3 { return 1 }
   if tab>=0 && tab<=2 { return 2 }
   if tab==7 { return 3 }
   if tab==5 { return 4 }
   if tab==8 { return 2 }
   -1
}

;; The Studio tab strip: Session lives inside the Arrangement page (its
;; launcher and Live button), so the strip has four destinations. The
;; F-keys keep the old five-way mapping in _studio_select.
def list _NAV_FROM=[0,-1,1,2,3]
def list _NAV_TO=[0,2,3,4]

fn _nav_index(int tab) int {
   def int old=_studio_index(tab)
   old<0 ? -1 : int(_NAV_FROM[old])
}

fn _studio_select(dict s,int choice) {
   if choice==0 { workspace.select_view(s,4) }
   elif choice==1 { workspace.select_view(s,3) }
   elif choice==2 { workspace.select_view(s,int(s.get("note_workspace",1))) }
   elif choice==3 { workspace.select_view(s,7) }
   elif choice==4 { workspace.select_view(s,5) }
   elif choice==5 { workspace.select_view(s,8) }
}

fn _focus_track(dict s,int lane) {
   if lane==int(s["track"]) { return }
   piano.cancel(s)
   synth.release_workspace(s)
   s["synth_pointer_capture"]=false
   _=session.select_track(s,lane)
}

fn _track_switcher(dict s,f64 z,bool named=false) {
   def int selected=int(s["track"])
   for i in range(tl.TRACKS) {
      def str name=to_str(s["doc"]["tracks"][i]["name"])
      def str caption=named ? to_str(i+1)+" "+(str.utf8_len(name)>7 ? str.utf8_slice(name,0,6)+"…" : name) : to_str(i+1)
      if gui.button("trackFocus"+to_str(i),caption,0.0,25.0*z,design.track_style(i,i==selected)) {
         _focus_track(s,i)
      }
      drops.track_target(s,i)
      gui.tooltip(name+"   Alt+"+to_str(i+1))
      def list cell=gui.last_item_rect()
      gui.paint_rect(float(cell[0])+2.0*z,float(cell[1])+3.0*z,(i==selected ? 3.0 : 2.0)*z,float(cell[3])-6.0*z,design.track_color(i))
   }
}

fn _toggle_devices(dict s) {
   if guide.active(s) { guide.close(s) }
   if s.get("browse",false) { _browse(s) }
   s["devices"]=!s.get("devices",false)
   if s["devices"] && int(s["tab"])==6 { workspace.select_view(s,int(s.get("last_workspace",4))) }
   gui.clear_focus()
}

fn _layout_menu(dict s,f64 scale) {
   def bool focused=s.contains("saved_docks")
   def bool arrange=int(s["tab"])==4 && !s.get("session_mode",false) && !s.get("browse",false)
   def bool hit=gui.segment("layout",focused ? "Restore" : "Layout",focused || gui.popup_open("studioLayout"),0.0,25.0*scale,true)
   def rect=gui.last_item_rect()
   gui.tooltip(focused ? "Restore panels · Ctrl Shift I" : "Workspace panels and focus mode")
   if focused && hit { workspace.focus_layout(s) return }
   mut str action=""
   mut int dock= -1
   if actions.popup_at("studioLayout",rect,hit,276.0*scale) {
      if gui.menu_item("focusLayout","Focus mode","Ctrl Shift I") { action="focus" }
      if gui.menu_item("showInspector","Inspector","Ctrl I",_panel_open(s) || int(s["tab"])==6) { action="inspect" }
      if arrange {
         gui.menu_separator()
         if gui.menu_item("browserDock","Sound browser","",s.get("browser_open",true) && s.get("browser_room",false),s.get("browser_room",false)) { action="browser" }
         def bool room=s.get("detail_room",false)
         def bool visible=room && s.get("detail_open",true)
         if gui.menu_item("editorDock","Lower editor","",visible,room) { action="detail" }
         if room {
            gui.menu_separator()
            def modes=["Clip notes","Track devices","Pattern generator","Channel mixer"]
            for i in range(modes.len) {
               if gui.menu_item("dockMode"+to_str(i),modes[i],"",visible && int(s.get("detail_mode",0))==i) { dock=i }
            }
         }
      }
      gui.end_popup()
   }
   if action=="focus" { workspace.focus_layout(s) }
   elif action=="inspect" { _panel_toggle_key(s) }
   elif action=="browser" { s["browser_open"]=!s.get("browser_open",true) }
   elif action=="detail" || dock>=0 {
      if int(s.get("detail_mode",0))==0 { piano.cancel(s) }
      s["detail_open"]=dock>=0 || !s.get("detail_open",true)
      if dock>=0 { s["detail_mode"]=dock }
   }
}

fn _studio_nav(dict s,f64 width,f64 scale) {
   def int tab=int(s["tab"])
   def int selected=_nav_index(tab)
   if tab>=0 && tab<=2 { s["note_workspace"]=tab }
   ;; Make destinations available even when the persistent number row
   ;; would crowd out the workspace tabs. Keep the nav height unchanged.
   if width<865.0*scale && (gui.drag_active("daw_device") || gui.drag_active("daw_patch")) {
      gui.layout_row([0.0,0.0,0.0,0.0,0.0,0.0],3.0*scale)
      _track_switcher(s,scale)
      gui.finish_layout_row()
      return
   }
   ;; Full words at ordinary desktop sizes, two short rows at narrow widths.
   if width<292.0*scale {
      def int a=gui.tab_strip("studioViewTop",["Arrange","Notes"],selected<2 ? selected : -1,0.0,25.0*scale)
      def int b=gui.tab_strip("studioViewBottom",["Instrument","Mixer"],selected>=2 && a<0 ? selected-2 : -1,0.0,25.0*scale)
      def int choice=b>=0 ? b+2 : a
      if choice>=0 && choice!=selected { _studio_select(s,int(_NAV_TO[choice])) }
   } else {
      def list labels=width<640.0*scale ? ["Song","Notes","Synth","Mix"] : ["Arrangement","Notes","Instrument","Mixer"]
      def bool switcher=width>=865.0*scale
      def bool named=width>=1180.0*scale
      def f64 edge=(named ? 90.0 : 32.0)*scale
      def f64 help_w=(width>=665.0*scale ? 82.0 : 28.0)*scale
      def f64 device_w=(width>=665.0*scale ? 86.0 : 38.0)*scale
      def bool show_layout=width>=740.0*scale
      mut list cells=switcher ? [0.0,edge,edge,edge,edge,edge,edge,device_w] : [0.0,device_w]
      if show_layout { cells=cells.append(78.0*scale) }
      gui.layout_row(cells.append(help_w),4.0*scale)
      def int choice=gui.tab_strip("studioView",labels,selected,0.0,25.0*scale)
      if switcher { _track_switcher(s,scale,named) }
      if gui.segment("devices",width>=665.0*scale ? "FX strip" : "FX",s.get("devices",false),0.0,25.0*scale,true) { _toggle_devices(s) }
      gui.tooltip("Edit effects without leaving this workspace · Ctrl J")
      if show_layout { _layout_menu(s,scale) }
      def find=width>=665.0*scale ? actions.button("find","search","Guide","Find tasks, shortcuts and visible controls · Ctrl K",0.0,25.0*scale,guide.active(s)) :
      actions.icon("find","search","Guide","Find tasks and shortcuts · Ctrl K",0.0,25.0*scale,guide.active(s))
      if find {
         if guide.active(s) { guide.close(s) } else { s["guide_pending"]=true }
      }
      gui.finish_layout_row()
      if choice>=0 && choice!=selected { _studio_select(s,int(_NAV_TO[choice])) }
   }
}

fn _studio_nav_height(f64 width,f64 scale) f64 {
   def f64 inner=max(1.0,width-2.0*gui._pad())
   def f64 rows=inner<292.0*scale ? 50.0*scale+gui._gap() : 25.0*scale
   rows+2.0*gui._pad()+gui._gap()
}

;; All workspace changes, including clip and graph shortcuts in other modules,
;; share the same scroll/focus boundary. Internal instrument scroll areas
;; retain their own state, but an unrelated editor never inherits a scroll.
fn _workspace_scroll(dict s) {
   def int view=int(s["tab"])
   if int(s.get("drawn_workspace",-1))!=view {
      _=gui.reset_window_scroll("sequencer")
      s["drawn_workspace"]=view
   }
   if view>=0 && view<=2 { s["note_workspace"]=view }
   if view!=6 && view!=8 { s["last_workspace"]=view }
}

fn event(dict s,int typ,any data) bool {
   if typ==key.EVENT_FOCUS_OUT {
      if drops.active() { gui.cancel_drag() }
      piano.cancel(s)
      synth.release_workspace(s)
      s["synth_pointer_capture"]=false
      session.release_keys(s)
      return false
   }
   if !is_dict(data) { return false }
   if drops.active() && typ==key.EVENT_KEY_PRESSED {
      if int(data.get("key",0))==key.KEY_ESCAPE { gui.cancel_drag() }
      return true
   }
   if typ==key.EVENT_KEY_PRESSED && s.get("studio",false) && int(data.get("key",0))==key.KEY_K && (int(data.get("mods",data.get("mod",0)))&key.MOD_CONTROL)!=0 {
      if int(data.get("action",0))!=ACTION_REPEAT {
         if guide.active(s) { guide.close(s) } else { guide.open(s) }
      }
      return true
   }
   if guide.active(s) { return gui.any_popup_open() ? false : guide.event(s,typ,data) }
   def full=s.get("device_full",false)
   if !full && typ!=key.EVENT_KEY_PRESSED && typ!=key.EVENT_KEY_RELEASED && piano.event(s,typ,data) { return true }
   if typ==key.EVENT_DATA_DROP {
      mut track=int(s["track"])
      def y=float(data.get("y",-1))
      def x=float(data.get("x",-1))
      for row in s.get("lanes",[]) {
         if x>=row[0] && x<row[2] && y>=row[1] && y<row[3] { track=int(row[4]) }
      }
      if session.drop(s,data,track) {
         def files=data.get("paths",[])
         if files.len==1 && _soundfont_file(to_str(files[0])) { _soundfont_imported(s) }
      }
      return true
   }
   if typ!=key.EVENT_KEY_PRESSED && typ!=key.EVENT_KEY_RELEASED { return false }
   def down=typ==key.EVENT_KEY_PRESSED
   def k=int(data.get("key",0))
   def mods=int(data.get("mods",data.get("mod",0)))
   def ctrl=(mods & key.MOD_CONTROL)!=0
   if down && ctrl && k==key.KEY_O { _browse(s) return true }
   if down && s.get("browse",false) {
      if k==key.KEY_ESCAPE && !gui.any_popup_open() { _browse(s) return true }
      return picker.shortcut(s["browser"],k,ctrl,(mods & key.MOD_ALT)!=0)
   }
   if down && gui.any_popup_open() { return false }
   if down && s.get("studio",false) && ctrl && k==key.KEY_J {
      if int(data.get("action",0))!=ACTION_REPEAT { _toggle_devices(s) }
      return true
   }
   if down && gui.editing_text() { return false }
   if down && s.get("studio",false) && ctrl && (mods & key.MOD_SHIFT)!=0 && k==key.KEY_I {
      if int(data.get("action",0))!=ACTION_REPEAT { workspace.focus_layout(s) }
      return true
   }
   if down && full && (k==key.KEY_ESCAPE || (k>=key.KEY_F1 && k<=key.KEY_F8) || (ctrl && (k==key.KEY_I || k==key.KEY_P || k==key.KEY_G || k==key.KEY_TAB))) {
      s["devices"]=false
      if k==key.KEY_ESCAPE { gui.clear_focus() return true }
   }
   if down && s.get("studio",false) && mods==key.MOD_ALT && k>=key.KEY_1 && k<=key.KEY_6 {
      _focus_track(s,k-key.KEY_1)
      return true
   }
   if down && k>=key.KEY_F1 && k<=key.KEY_F6 {
      if s.get("studio",false) {
         if k==key.KEY_F6 { workspace.select_view(s,2) }
         else { _studio_select(s,k-key.KEY_F1) }
      } elif s.get("session_mode",false) {
         if k==key.KEY_F5 { workspace.select_view(s,0) }
         elif k==key.KEY_F6 { workspace.select_view(s,2) }
         else { _select_session_page(s,k-key.KEY_F1) }
      } else { workspace.select_view(s,k-key.KEY_F1) }
      return true
   }
   if down && k==key.KEY_F7 {
      s["inspector_page"]=0
      s["inspector_open"]=true
      if !s.get("can_dock",false) { workspace.select_view(s,6) }
      else { if int(s["tab"])==6 { workspace.select_view(s,int(s.get("last_workspace",s.get("session_mode",false) ? 3 : 4))) } _=gui.focus_window("instrument") }
      return true
   }
   if down && k==key.KEY_F8 { workspace.select_view(s,7) return true }
   def focused=gui.focused_id()
   ;; Every workspace tab strip keeps its own keyboard navigation, including
   ;; nested instrument/creative-tool pages. Do not steal Space or arrows.
   def tab_focused=(str.startswith(focused,"studioNav::") || str.startswith(focused,"sequencer::") || str.startswith(focused,"instrument::") || str.startswith(focused,"deviceStrip::")) && str.str_contains(focused,"#tab")
   if down && tab_focused && (k==key.KEY_LEFT || k==key.KEY_RIGHT || k==key.KEY_HOME || k==key.KEY_END || k==key.KEY_SPACE) { return false }
   if !full && piano.event(s,typ,data) { return true }
   if !full && down && s["tab"]==2 && tracker.shortcut(s,k,ctrl,(mods&key.MOD_SHIFT)!=0) { return true }
   if down && ctrl {
      if k==key.KEY_S { _save(s) return true }
      if k==key.KEY_Z || k==key.KEY_Y { _=session.history(s,k==key.KEY_Y || (mods&key.MOD_SHIFT)!=0) return true }
      if k==key.KEY_E { _=session.export_mix(s) return true }
      if k==key.KEY_I { _panel_toggle_key(s) return true }
      if k==key.KEY_P { workspace.select_view(s,7) s["synth_presets"]=!s.get("synth_presets",false) return true }
      if s.get("studio",false) && k==key.KEY_G { workspace.select_view(s,int(s["tab"])==8 ? int(s.get("last_workspace",4)) : 8) return true }
      if s.get("studio",false) && k==key.KEY_TAB { workspace.select_view(s,s.get("session_mode",false) ? 4 : 3) return true }
      if full { return false }
      if int(s["tab"])==4 {
         if k==key.KEY_LEFT || k==key.KEY_RIGHT {
            session.select_bar(s,max(0,min(s["doc"]["bars"].len-1,int(s["bar"])+(k==key.KEY_LEFT ? -1 : 1))))
            return true
         }
         if k==key.KEY_UP || k==key.KEY_DOWN {
            _=session.select_track(s,max(0,min(tl.TRACKS-1,int(s["track"])+(k==key.KEY_UP ? -1 : 1))))
            return true
         }
      }
      if int(s["tab"])==3 || int(s["tab"])==4 {
         if k==key.KEY_C { _=selection.copy_cells(s) return true }
         if k==key.KEY_X { _=selection.cut_cells(s) return true }
         if k==key.KEY_V { _=selection.paste_cells(s) return true }
      }
      if _clip_grid(s) {
         if k==key.KEY_D { _=selection.duplicate_cells(s) return true }
         if k==key.KEY_A { selection.select_all(s) return true }
         if int(s["tab"])==4 && (k==key.KEY_DELETE || k==key.KEY_BACKSPACE) { _=session.bar_action(s,int(s["bar"]),"delete") return true }
      }
      return false
   }
   if !full && down && _clip_grid(s) {
      if k==key.KEY_DELETE || k==key.KEY_BACKSPACE { _=selection.clear_cells(s) return true }
      if k==key.KEY_ESCAPE && selection.total(s)>1 { selection.collapse(s) return true }
      if k==key.KEY_LEFT || k==key.KEY_RIGHT || k==key.KEY_UP || k==key.KEY_DOWN {
         def int h=k==key.KEY_LEFT ? -1 : (k==key.KEY_RIGHT ? 1 : 0)
         def int v=k==key.KEY_UP ? -1 : (k==key.KEY_DOWN ? 1 : 0)
         ;; Session: columns are tracks, rows are slots. Arrangement: rows are tracks, columns are bars.
         def bool live=s.get("session_mode",false)
         def int dl=live ? h : v,ds=live ? v : h
         if (mods&key.MOD_ALT)!=0 { _=selection.nudge(s,dl,ds) }
         elif (mods&key.MOD_SHIFT)!=0 { selection.extend(s,dl,ds) }
         else { selection.step(s,dl,ds) }
         return true
      }
   }
   if !full && down && int(s["tab"])==3 && (k==key.KEY_DELETE || k==key.KEY_BACKSPACE) {
      _=session.clip_action(s,int(s["track"]),session.active_clip(s),"clear")
      return true
   }
   if down && k==key.KEY_SPACE { _transport(s) return true }
   if down && k==key.KEY_ESCAPE { _=session.playback(s,engine.STOP) return true }
   if down && k==key.KEY_Z { synth.release_workspace(s) s["octave"]=max(0,int(s["octave"])-1) return true }
   if down && k==key.KEY_X { synth.release_workspace(s) s["octave"]=min(8,int(s["octave"])+1) return true }
   for i in range(piano_keys.len) {
      if piano_keys[i]!=k { continue }
      if !full && down && s["tab"]==2 && !is_list(s["held"].get(to_str(i))) && int(data.get("action",0))!=ACTION_REPEAT {
         _=tracker.enter(s,(int(s["octave"])+1)*12+i)
      }
      return session.key_note(s,i,down)
   }
   false
}

;; Views whose cells use the shared clip selection (Session grid, Arrangement).
fn _clip_grid(dict s) bool {
   def int tab=int(s["tab"])
   (tab==3 && s.get("session_mode",false)) || (tab==4 && !s.get("session_mode",false))
}

fn _detail_shown(dict s,f64 body,f64 scale) bool {
   s.get("studio",false) && int(s["tab"])==4 && !s.get("session_mode",false) && s.get("detail_open",true) && body>=500.0*scale
}

fn _devices(dict s,f64 scale,bool embedded) {
   devices.draw(s,scale,embedded)
   if int(s.get("device_track",-1))>=0 {
      _focus_track(s,int(s["device_track"]))
      s["device_track"]=-1
   }
   if s.get("device_graph",false) {
      s["device_graph"]=false s["devices"]=false
      workspace.select_view(s,7)
      s["synth_workspace_lane"]=int(s["track"]) s["synth_lane"]=int(s["track"])
      s["synth_sf_library"]=0
      s["synth_front"]=false s["synth_presets"]=false
      s["synth_graph"]=3 s["synth_edit"]=s["synth_node"]!=""
      s["synth_scroll_reset"]=true
   }
}

fn _detail(dict s,f64 scale) {
   def list modes=["Notes","Devices","Generate","Mixer"]
   def int mode=max(0,min(3,int(s.get("detail_mode",0))))
   gui.layout_row([0.0,96.0*scale],4.0*scale)
   def int choice=gui.tab_strip("detailMode",modes,mode,0.0,25.0*scale)
   if actions.button("detailHide","arrow_down","Hide","Hide the editor (more room for the timeline)",96.0*scale,25.0*scale) {
      s["detail_open"]=false
      piano.cancel(s)
   }
   gui.finish_layout_row()
   if choice>=0 && choice!=mode {
      if mode==0 { piano.cancel(s) }
      s["detail_mode"]=choice
   }
   def int now=max(0,min(3,int(s.get("detail_mode",0))))
   if now==0 { piano.draw(s,scale) }
   elif now==1 { _devices(s,scale,true) }
   elif now==2 { generate.draw(s,scale,true) }
   else { mixer.draw(s,scale) }
}

fn _save(dict s) {
   def ok=session.save(s)
   gui.toast(ok ? "Saved "+path.basename(s["file"]) : s["message"],!ok)
}

fn _icon(str id,str name,str tip,f64 scale,bool on=false) bool {
   ;; Text labels remain legible on software framebuffers, in high contrast
   ;; themes and when the optional icon atlas has not loaded.
   def str label={"rewind":"Start","play":"Play","pause":"Pause","stop":"Stop",
      "undo":"Undo","redo":"Redo","folder":"Open","save":"Save","export_wav":"Export",
      "shot_prev":"Prev","shot_next":"Next","remove":"Remove","add":"Add insert"}.get(name,name)
   def f64 width=(label=="Add insert" ? 94.0 : (label=="Export" || label=="Remove" ? 80.0 : (label=="Pause" ? 72.0 : 64.0)))*scale
   actions.button(id,name,label,tip,width+22.0*scale,27.0*scale,on)
}

fn _transport_button(str id,str label,str tip,f64 scale,bool on=false,f64 height=0.0) bool {
   def str name=id=="play" ? (on ? "pause" : "play") : (id=="restart" ? "rewind" : (id=="library" ? "folder" : (id=="export" ? "export_wav" : id)))
   def f64 h=height>0.0 ? height : 28.0*scale
   ;; Use visible captions whenever the allocated cell can actually fit
   ;; them. The icon-only variant retains the same accessible name.
   if gui.remaining_w()>=820.0*scale { return actions.button(id,name,label,tip,0.0,h,on) }
   actions.icon(id,name,label,tip,0.0,h,on)
}

fn _panel_open(dict s) bool { s.get("inspector_open",!s.get("studio",false)) }

;; The shell has one project/action row and one transport row on desktop.
;; At narrow sizes the very same controls wrap into intentional groups.
fn _transport_mode(f64 width,f64 scale) int {
   def f64 inner=width-2.0*gui._pad()
   if inner>=820.0*scale { return 0 }
   if inner>=600.0*scale { return 1 }
   if inner>=420.0*scale { return 2 }
   3
}

fn _legacy_transport_height(f64 width,f64 scale) f64 {
   def int mode=_transport_mode(width,scale)
   def f64 line=max(34.0*scale,gui._item_h())
   def f64 field=max(line,gui._labelled_h("BPM"))
   def f64 gap=gui._gap()
   def f64 outer=2.0*gui._pad()+gap
   if mode<=1 { return line+field+gap+outer }
   if mode==2 { return line*2.0+field+2.0*gap+outer }
   line*3.0+field+3.0*gap+outer
}

fn _project_title(dict s,f64 width,f64 height,f64 scale) {
   def list rect=gui._layout_rect(width,height)
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def bool dirty=session.changed(s)
   def str file=path.basename(to_str(s.get("file","Untitled.nydaw")))
   def str status=dirty ? "Unsaved changes" : (s.get("loaded",false) ? "Saved project" : (s.get("example",false) ? "Example project" : "New project"))
   def str label=(w>=250.0*scale ? "STUDIO  /  " : "")+file
   gui.push_clip_rect(x,y,w,h)
   gui.paint_rect(x,y+3.0*scale,3.0*scale,max(1.0,h-6.0*scale),gui.theme_color(dirty ? "warn" : "accent"))
   gui.paint_text(x+10.0*scale,y+1.0*scale,label,gui.theme_color("text"))
   gui.paint_text(x+10.0*scale,y+max(14.0*scale,h-14.0*scale),status,gui.theme_color(dirty ? "warn" : "text_dim"),true)
   gui.pop_clip_rect()
   _=gui.tooltip(to_str(s["file"])+" · "+status)
}

fn _transport_readout(dict s,int pos,f64 height,f64 scale) {
   def int hz=int(s["driver"].get("rate",48000))
   def int rate=hz>0 ? hz : 48000
   def bool live=s.get("session_mode",false)
   def list r=gui._layout_rect(gui.remaining_w(),height)
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   gui.paint_rounded_rect(x,y,w,h,4.0*scale,gui.theme_color("surface"))
   gui.push_clip_rect(x,y,w,h)
   mut str counter="SESSION"
   if !live {
      def list bars=s["doc"]["bars"]
      def list cursor=s.get("playing",false) ? clips.timeline_position(bars,pos,rate,int(s.get("clockBpm",0))) : [-1,0.0]
      def int index=int(cursor[0])>=0 ? int(cursor[0]) : int(s["bar"])
      def list bar=bars[index]
      def int beats=int(bar[2]),beat=design.beat(float(cursor[1]),beats)
      counter="Bar "+to_str(index+1)+"."+to_str(beat)
      if w>=125.0*scale { counter+=" · "+to_str(beats)+"/"+to_str(bar[3]) }
      if h>=34.0*scale && beats>0 && w>=float(beats*4+14)*scale {
         def f64 step=(w-14.0*scale)/float(beats)
         for i in range(beats) {
            def tone=i+1==beat ? "accent" : (i<beat ? "text_dim" : "border")
            gui.paint_rounded_rect(x+7.0*scale+float(i)*step,y+h-3.0*scale,step-1.5*scale,2.0*scale,0.7*scale,gui.theme_color_u32(tone))
         }
      }
   }
   gui.paint_text(x+7.0*scale,y+3.0*scale,counter,gui.theme_color("text_dim"),true)
   gui.paint_text(x+7.0*scale,y+max(16.0*scale,h-18.0*scale),design.clock(pos,rate),gui.theme_color("text"))
   gui.pop_clip_rect()
   _=gui.tooltip(live ? "Session playback position" : "Bar.beat · time signature · elapsed time")
}

fn _panel_toggle_key(dict s) {
   if s.get("device_full",false) { s["devices"]=false }
   if !s.get("can_dock",false) {
      workspace.select_view(s,int(s.get("tab",0))==6 ? int(s.get("last_workspace",s.get("session_mode",false) ? 3 : 4)) : 6)
      return
   }
   s["inspector_open"]=!_panel_open(s)
   if int(s.get("tab",0))==6 { workspace.select_view(s,int(s.get("last_workspace",s.get("session_mode",false) ? 3 : 4))) }
}

fn _panel_toggle(dict s,f64 scale,f64 height=0.0) {
   def open=s.get("can_dock",false) ? _panel_open(s) : int(s.get("tab",0))==6
   if s.get("studio",false) {
      if actions.button("inspector","inspector","Panel","Show or hide the contextual inspector · Ctrl I",0.0,height,open) { _panel_toggle_key(s) }
   } elif _transport_button("inspector","Panel","Show or hide the contextual inspector · Ctrl I",scale,open,height) { _panel_toggle_key(s) }
}

fn _transport_actions(dict s,f64 scale,f64 height=0.0) {
   if _transport_button("undo","Undo","Undo · Ctrl Z",scale,false,height) { _=session.history(s,false) }
   if _transport_button("redo","Redo","Redo · Ctrl Y",scale,false,height) { _=session.history(s,true) }
   if _transport_button("library","Open","Open a project or import audio / SoundFonts · Ctrl O",scale,s.get("browse",false),height) { _browse(s) }
   if _transport_button("save","Save","Save project · Ctrl S",scale,false,height) { _save(s) }
   if _transport_button("export","Export","Export audio · Ctrl E",scale,false,height) { _=session.export_mix(s) }
   _panel_toggle(s,scale,height)
}

fn _legacy_bar(dict s,f64 width,f64 scale) {
   def int mode=_transport_mode(width,scale)
   def f64 line=max(34.0*scale,gui._item_h())
   def f64 field=max(line,gui._labelled_h("BPM"))
   def ptr e=s.get("engine",0)
   def int pos=e ? engine.position(e) : 0
   def bool live_session=s.get("session_mode",false)
   ;; Keep file actions together, separated from playback by the next row.
   if mode==0 {
      gui.layout_row([0.0,82.0*scale,82.0*scale,86.0*scale,86.0*scale,92.0*scale,86.0*scale],4.0*scale)
      _project_title(s,width,line,scale)
      _transport_actions(s,scale,line)
   } elif mode==1 {
      gui.layout_row([0.0,36.0*scale,36.0*scale,42.0*scale,42.0*scale,42.0*scale,42.0*scale],4.0*scale)
      _project_title(s,width,line,scale)
      _transport_actions(s,scale,line)
   } else {
      _project_title(s,width,line,scale)
      gui.layout_row([0.0,0.0,0.0,0.0,0.0,0.0],3.0*scale)
      _transport_actions(s,scale,line)
   }
   def dict song=s["doc"]
   def list bars=song["bars"]
   def list b=bars[int(s["bar"])]
   if mode==0 {
      gui.layout_row([76.0*scale,94.0*scale,76.0*scale,172.0*scale,112.0*scale,112.0*scale,0.0],5.0*scale)
   } elif mode==1 {
      gui.layout_row([42.0*scale,52.0*scale,42.0*scale,146.0*scale,94.0*scale,94.0*scale,0.0],4.0*scale)
   } elif mode==2 {
      gui.layout_row([40.0*scale,46.0*scale,40.0*scale,118.0*scale,0.0,0.0],3.0*scale)
   } else {
      gui.layout_row([40.0*scale,46.0*scale,40.0*scale,0.0],3.0*scale)
   }
   def f64 button_h=mode==3 ? line : field
   if _transport_button("restart","Start","Play from the beginning",scale,false,button_h) { _=session.playback(s,engine.RESTART) }
   if _transport_button("play",s["playing"] ? "Pause" : "Play","Play / pause · Space",scale,s["playing"],button_h) { _transport(s) }
   if _transport_button("stop","Stop","Stop and rewind · Escape",scale,false,button_h) { _=session.playback(s,engine.STOP) }
   _transport_readout(s,pos,button_h,scale)
   if mode==3 { gui.layout_row([0.0,0.0],5.0*scale) }
   _tempo_fields(s,song,b,live_session)
   if mode<=1 {
      def int cell=e ? engine.play_cell(e) : -1
      def int step=cell>=0 ? cell&31 : 0
      def str context=live_session ? ("Beat "+to_str(step/4+1)+"."+to_str(step%4+1)) :
      ("Bar "+to_str(int(s["bar"])+1)+" / "+to_str(bars.len))
      gui.text_cell(context)
      _=gui.tooltip(context+" · Ctrl Tab switches playback clocks")
   }
   gui.finish_layout_row()
}

fn _tempo_fields(dict s,dict song,list b,bool live_session) {
   def f64 bpm=live_session ? session.session_bpm(s) : float(b[1])
   def int tempo=gui.drag_int("tempo","BPM",int(bpm),0.5,40,260,0.0,{"axis":false})
   if tempo!=int(bpm) {
      if live_session { _=session.set_session_bpm(s,float(tempo)) }
      else { b[1]=tempo session.edit(s) }
   }
   _=gui.tooltip(live_session ? "Session tempo · does not change saved song bars" : "Tempo of the selected arrangement bar")
   def int percent=int(float(song["swing"])*100.0+0.5)
   def int swing=gui.drag_int("swing","Swing %",percent,0.25,0,48,0.0,{"axis":false})
   if swing!=percent { session.update(s,song,"swing",float(swing)*0.01) }
   _=gui.tooltip("Timing swing · percentage")
}

fn _studio_transport_mode(f64 width,f64 scale) int {
   def f64 inner=max(1.0,width-2.0*gui._pad())
   if inner>=780.0*scale { return 0 }
   if inner>=370.0*scale { return 1 }
   2
}

fn _transport_height(dict s,f64 width,f64 scale) f64 {
   if !s.get("studio",false) { return _legacy_transport_height(width,scale) }
   def int mode=_studio_transport_mode(width,scale)
   def f64 line=max(34.0*scale,gui._item_h())
   def f64 field=max(line,gui._labelled_h("BPM"))
   def f64 outer=2.0*gui._pad()+gui._gap()
   if s.get("short_transport",false) { return line+outer }
   if mode==0 { return field+outer }
   if mode==1 { return line+field+gui._gap()+outer }
   line*2.0+field+2.0*gui._gap()+outer
}

;; Project commands do not change the workspace or song unless explicitly
;; requested. Settings use the existing inspector, not a second set of forms.
fn _project_settings(dict s,str section) {
   s["devices"]=false
   s["project_section"]=section
   if section=="save" { s["save_path"]=s["file"] }
   if s.get("browse",false) { _browse(s) }
   workspace.inspect(s,3)
}

fn _project_menu(dict s,f64 height,f64 scale) {
   def list rect=gui._layout_rect(gui.remaining_w(),height)
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def bool dirty=session.changed(s)
   def str file=path.basename(to_str(s.get("file","Untitled.nydaw")))
   def str status=dirty ? "Unsaved changes" : (s.get("loaded",false) ? "Saved project" : (s.get("example",false) ? "Example project" : "New project"))
   def bool hit=gui.button_at("projectMenu","",rect,nil,false,gui.popup_open("projectCommands"),false,"Project menu · "+file+" · "+status)
   gui.push_clip_rect(x+1.0,y+1.0,max(1.0,w-23.0*scale),max(1.0,h-2.0))
   gui.paint_rect(x+2.0*scale,y+4.0*scale,2.0*scale,max(1.0,h-8.0*scale),gui.theme_color(dirty ? "warn" : "accent"))
   gui.paint_text(x+9.0*scale,y+2.0*scale,file,gui.theme_color("text"))
   def str summary=w<158.0*scale ? (dirty ? "Unsaved" : (s.get("loaded",false) ? "Saved" : (s.get("example",false) ? "Demo" : "New"))) : status
   gui.paint_text(x+9.0*scale,y+max(16.0*scale,h-15.0*scale),summary,gui.theme_color(dirty ? "warn" : "text_dim"),true)
   gui.pop_clip_rect()
   gui.paint_line(x+w-15.0*scale,y+h*0.5-2.0*scale,x+w-11.0*scale,y+h*0.5+2.0*scale,gui.theme_color("text_dim"),1.2*scale)
   gui.paint_line(x+w-11.0*scale,y+h*0.5+2.0*scale,x+w-7.0*scale,y+h*0.5-2.0*scale,gui.theme_color("text_dim"),1.2*scale)
   _=gui.tooltip("Project menu · "+to_str(s["file"])+" · "+status)
   mut str command=""
   if actions.popup_at("projectCommands",rect,hit,308.0*scale) {
      if gui.menu_item("library","Open / import","Ctrl O") { command="open" }
      if gui.menu_item("save","Save","Ctrl S") { command="save" }
      if gui.menu_item("saveAs","Save as…") { command="saveAs" }
      if gui.menu_item("export","Export audio","Ctrl E") { command="export" }
      if gui.menu_item("exportSettings","Export settings…") { command="exportSettings" }
      gui.menu_separator()
      if gui.menu_item("undo","Undo","Ctrl Z",false,s.get("undo",[]).len>0 || s.get("dirty",false)) { command="undo" }
      if gui.menu_item("redo","Redo","Ctrl Y",false,s.get("redo",[]).len>0 && !s.get("dirty",false)) { command="redo" }
      gui.menu_separator()
      if gui.menu_item("settings","Project settings…") { command="settings" }
      if gui.menu_item("midi","MIDI devices…") { command="midi" }
      if gui.menu_item("find","Find a task…","Ctrl K") { command="find" }
      if gui.menu_item("guide","Keyboard shortcuts") { command="guide" }
      gui.end_popup()
   }
   ;; Dispatch only after unwinding the popup, so a newly opened inspector
   ;; or browser cannot inherit the transient menu's layout/focus state.
   if command!="" && guide.active(s) { guide.close(s) }
   if command=="find" { s["guide_pending"]=true }
   elif command=="open" { if !s.get("browse",false) { _browse(s) } }
   elif command=="save" { _save(s) }
   elif command=="saveAs" { _project_settings(s,"save") }
   elif command=="export" { _=session.export_mix(s) }
   elif command=="exportSettings" { _project_settings(s,"export") }
   elif command=="undo" || command=="redo" { _=session.history(s,command=="redo") }
   elif command=="settings" { _project_settings(s,"") }
   elif command=="midi" { _project_settings(s,"midi") }
   elif command=="guide" || s.get("show_shortcuts",false) {
      s["show_shortcuts"]=false
      _=gui.open_popup("studioGuide",x,y+h)
   }
   _=gui._popup_anchor(gui._popup_key("studioGuide"),rect)
   _guide(s,scale)
}

fn _studio_playback(dict s,int mode,f64 height,f64 scale) {
   if actions.icon("restart","rewind","Start","Play from beginning",0.0,height) { _=session.playback(s,engine.RESTART) }
   def bool playing=s["playing"]
   def str label=playing ? "Pause" : "Play"
   def str icon=playing ? "pause" : "play"
   mut bool play=false,stop=false
   if mode==0 {
      play=actions.button("play",icon,label,"Play / pause · Space",0.0,height,playing)
      stop=actions.button("stop","stop","Stop","Stop and rewind · Escape",0.0,height)
   } else {
      play=actions.icon("play",icon,label,"Play / pause · Space",0.0,height,playing)
      stop=actions.icon("stop","stop","Stop","Stop and rewind · Escape",0.0,height)
   }
   if play { _transport(s) }
   if stop { _=session.playback(s,engine.STOP) }
   def ptr e=s.get("engine",0)
   if mode!=3 { _transport_readout(s,e ? engine.position(e) : 0,height,scale) }
}

fn _short_bar(dict s,f64 line,f64 z) {
   ;; One toolbar on shallow docks. Keep playback one tap away while
   ;; tempo, swing and position share an anchored timing popover.
   gui.layout_row([0.0,31.0*z,35.0*z,31.0*z,82.0*z,34.0*z],3.0*z)
   _project_menu(s,line,z)
   _studio_playback(s,3,line,z)
   def song=s["doc"]
   def b=song["bars"][int(s["bar"])]
   def live=s.get("session_mode",false)
   def bpm=live ? int(session.session_bpm(s)) : int(b[1])
   def hit=gui.button("timing",to_str(bpm)+" BPM",gui.remaining_w(),line)
   def rect=gui.last_item_rect()
   gui.tooltip("Tempo, swing and playback position")
   def requested=s.get("open_timing",false)
   s["open_timing"]=false
   if actions.popup_at("studioTiming",rect,hit || requested,245.0*z,false) {
      def ptr e=s.get("engine",0)
      _transport_readout(s,e ? engine.position(e) : 0,line,z)
      _tempo_fields(s,song,b,live)
      gui.end_popup()
   }
   if actions.icon("inspector","inspector","Panel","Track and project settings",0.0,line,_panel_open(s)) { _panel_toggle_key(s) }
   gui.finish_layout_row()
}

fn _bar(dict s,f64 width,f64 scale) {
   if !s.get("studio",false) { _legacy_bar(s,width,scale) return }
   def int mode=_studio_transport_mode(width,scale)
   def f64 line=max(34.0*scale,gui._item_h())
   if s.get("short_transport",false) { _short_bar(s,line,scale) return }
   def f64 field=max(line,gui._labelled_h("BPM"))
   ;; At normal widths the whole transport is a single row. File history,
   ;; export and settings are intentionally not permanent toolbar buttons.
   def bool overview=mode==0 && width>=1040.0*scale
   if overview { gui.layout_row([212.0*scale,0.0,38.0*scale,80.0*scale,74.0*scale,132.0*scale,88.0*scale,88.0*scale,78.0*scale],4.0*scale) }
   elif mode==0 { gui.layout_row([0.0,38.0*scale,80.0*scale,74.0*scale,132.0*scale,88.0*scale,88.0*scale,78.0*scale],4.0*scale) }
   else { gui.layout_row([0.0,78.0*scale],4.0*scale) }
   _project_menu(s,mode==0 ? field : line,scale)
   if overview { clips.song_map(s,field,scale) }
   if mode!=0 {
      _panel_toggle(s,scale,line)
      if mode==1 && width<480.0*scale { gui.layout_row([32.0*scale,34.0*scale,32.0*scale,0.0,59.0*scale,66.0*scale],3.0*scale) }
      elif mode==1 { gui.layout_row([38.0*scale,46.0*scale,38.0*scale,0.0,76.0*scale,76.0*scale],4.0*scale) }
      else { gui.layout_row([38.0*scale,46.0*scale,38.0*scale,0.0],4.0*scale) }
   }
   _studio_playback(s,mode,mode==2 ? line : field,scale)
   if mode==2 { gui.layout_row([0.0,0.0],4.0*scale) }
   ;; Commands such as Undo may replace the document, so resolve it only
   ;; after the menu has dispatched.
   def dict song=s["doc"]
   def list b=song["bars"][int(s["bar"])]
   _tempo_fields(s,song,b,s.get("session_mode",false))
   if mode==0 { _panel_toggle(s,scale,field) }
   gui.finish_layout_row()
}

fn _editor_context(dict s,f64 scale) {
   def song=s["doc"]
   mut tracks=[]
   for t in song["tracks"] { tracks=tracks.append(t["name"]) }
   def bool live=s.get("session_mode",false)
   def bool modes=live || s.get("studio",false)
   ;; Keep the selectors and the editor tabs on one line when both fit.
   def bool inline=modes && gui.remaining_w()>=(live ? 740.0 : 900.0)*scale
   if inline { gui.begin_columns(live ? [4.0,6.0] : [5.0,5.0],8.0*scale) }
   gui.layout_row(live ? [0.62,0.0] : [0.0,0.0,0.0],3.0*scale)
   def int lane=gui.combo_box("editorTrack","Track",tracks,int(s["track"]))
   if lane!=int(s["track"]) { piano.cancel(s) _=session.select_track(s,lane) }
   gui.tooltip("Select the instrument track")
   if live {
      def int bank=session.active_clip(s)
      def int next=gui.combo_box("editorClip","Clip",["Clip A","Clip B","Clip C","Clip D"],bank)
      if next!=bank { piano.cancel(s) _=session.select_clip(s,int(s["track"]),next) }
      def int track=int(s["track"])
      def int active=session.playing_clip(s,track)
      def int pending=session.queued_clip(s,track)
      def str context=(pending>=0 ? "Queued "+["A","B","C","D"][pending] :
         (pending== -1 ? "Stop queued" : (s.get("playing",false) && active>=0 ? "Playing "+["A","B","C","D"][active] : "Not playing")))
      _=gui.tooltip("Select the clip to edit · "+context+" · playback is independent")
   } else {
      mut bars=[]
      for i in range(song["bars"].len) {
         def marker=song["markers"][i]
         bars=bars.append("Bar "+to_str(i+1)+(marker!="" ? " · "+marker : ""))
      }
      def bar=gui.combo_box("editorBar","Bar",bars,int(s["bar"]))
      if bar!=int(s["bar"]) { session.select_bar(s,bar) piano.cancel(s) }
      gui.tooltip("Choose an arrangement bar")
      def bank=session.active_clip(s)
      def selected=int(s.get("clip",-1))+1
      def bank_index=gui.combo_box("editorClip","Pattern",["Follow bar · "+["A","B","C","D"][bank],"Pattern A","Pattern B","Pattern C","Pattern D"],selected)
      if bank_index!=selected { _=session.select_clip(s,int(s["track"]),bank_index-1) piano.cancel(s) }
      gui.tooltip("Edit a pattern directly, or follow the arrangement")
   }
   if !modes { return }
   if inline { gui.next_column() }
   def int current=int(s["tab"])==1 ? 0 : (int(s["tab"])==0 ? 1 : 2)
   def int mode=gui.tab_strip("noteMode",["Piano","Steps","Tracker","Generate"],current,0.0,inline ? gui._labelled_h("Track") : gui._item_h())
   if inline { gui.end_columns() }
   if mode>=0 && mode!=current { workspace.select_view(s,int([1,0,2,8][mode])) }
}

fn _grid(dict s,f64 scale,bool piano) {
   def song=s["doc"]
   def bool mode=s.get("session_mode",false)
   def int count=session.step_count(s)
   def list tracks=song["tracks"]
   def int selected=int(s["track"])
   def int clip=session.active_clip(s)
   def int rows=piano ? 12 : tl.TRACKS
   def available=gui.remaining_w()
   def int span=mode && available>=1360.0*scale ? 32 : (available<680.0*scale ? 8 : 16)
   def pages=int((count+span-1)/span)
   if int(s["page"])>=pages { s["page"]=0 }
   def row_h=(piano ? 27.0 : (mode ? min(56.0,max(44.0,(gui.remaining_h()/scale-228.0)/float(rows))) : 44.0))*scale
   def gutter=(piano ? 54.0 : min(148.0,max(84.0,available/scale*0.20)))*scale
   def gap=max(1.0,2.0*scale)
   def pitch=gui.drag_int("pitch","Pitch "+tracker.pitch_name(int(s["note"])),s["note"],0.5,1,127,110.0*scale)
   s["note"]=pitch
   if pages>1 {
      gui.same_line()
      if gui.button("previous","Prev",48.0*scale,26.0*scale) { s["page"]=(int(s["page"])+pages-1)%pages }
      gui.same_line()
      if gui.button("next","Next",48.0*scale,26.0*scale) { s["page"]=(int(s["page"])+1)%pages }
      if gui.inline_space()>=92.0*scale {
         gui.same_line()
         gui.text_cell(to_str(int(s["page"])*span+1)+"–"+to_str(int(min(count,(int(s["page"])+1)*span)))+" / "+to_str(count))
      }
   }
   def int first=int(s["page"])*span
   def int number=int(min(span,count-first))
   def f64 unit=(available-gutter)/float(number)
   if mode && !piano {
      def int choice=gui.tab_strip("stepAction",["Toggle note","Layer pitch","Select step"],int(s.get("step_action",0)))
      if choice>=0 && choice<=2 { s["step_action"]=choice }
   }
   if !s.get("session_mode",false) && song["bars"].len==1 && available>=360.0*scale {
      gui.same_line(12.0*scale)
      gui.text_colored("Bar "+to_str(int(s["bar"])+1)+" · Pattern "+["A","B","C","D"][clip],"text_dim")
   }
   gui.spacer_px(row_h*float(rows)+25.0*scale)
   def box=gui.last_item_rect()
   def x,y=float(box[0]),float(box[1])
   def on=tracker.style("accent","window")
   def off=tracker.style("surface","text_dim")
   def beat=tracker.style("surface_hover","text")
   def focus=tracker.style("surface_active","accent")
   def live=tracker.style("ok","window")
   def ptr audio=s.get("engine",0)
   def int play=audio ? engine.play_cell(audio) : -1
   gui.paint_text(x+5.0*scale,y+6.0*scale,piano ? "Pitch" : "Track",gui.theme_color("text_dim"),true)
   for step in range(number) {
      def left=x+gutter+unit*float(step)
      gui.paint_text(left+4.0*scale,y+6.0*scale,to_str(first+step+1),gui.theme_color(step%4==0 ? "text" : "text_dim"),true)
      if s.get("session_mode",false) ? (s["playing"] && play>=0 && (play&31)==first+step) : play==clip*32+first+step {
         gui.paint_rect(left,y+24.0*scale,unit-gap,2.0*scale,gui.theme_color("ok"))
      }
   }
   mut lanes=[]
   for row in range(rows) {
      def int lane=piano ? selected : int(row)
      def dict track=tracks.get(lane)
      def int row_clip=s.get("session_mode",false) ? session.selected_clip(s,lane) : clip
      def cells=track.get("patterns").get(row_clip)
      def list onsets=mode ? note_blocks.onsets(track,row_clip) : []
      def top=y+25.0*scale+row_h*float(row)
      def note=12*(int(s["octave"])+1)+11-row
      if !piano { lanes=lanes.append([x,top,x+available,top+row_h,lane]) }
      def str label=piano ? tracker.pitch_name(note) : track["name"]
      if mode && !piano { label=["A","B","C","D"][row_clip]+" · "+label }
      def active=piano ? note==pitch : lane==selected
      if gui.button_at("lane"+to_str(row),label,[x,top,gutter-2.0*gap,piano ? row_h-gap : 22.0*scale],piano ? (active ? focus : off) : design.track_style(lane,active)) {
         if piano { s["note"]=note }
         else {
            _=session.select_track(s,lane)
            if mode { s["page"]=first/span s["cursor"]=first+1 }
         }
      }
      if !piano {
         ;; A single lane header owns selection, mute, solo and meter.
         ;; Keep the existing quick action IDs, without a second track row.
         def f64 tw=(gutter-3.0*gap)*0.5
         def f64 ty=top+row_h-22.0*scale
         def id="quick"+to_str(lane)
         if gui.button_at(id+"mute","Mute",[x,ty,tw,20.0*scale],track["mute"] ? tracker.style("warn","window") : off,false,track["mute"],true) {
            session.update(s,track,"mute",!track["mute"])
         }
         _=gui.tooltip("Mute "+track["name"])
         if gui.button_at(id+"solo","Solo",[x+tw+gap,ty,tw,20.0*scale],track["solo"] ? live : off,false,track["solo"],true) {
            session.update(s,track,"solo",!track["solo"])
         }
         _=gui.tooltip("Solo "+track["name"])
         def int peak=audio ? engine.track_peak(audio,lane) : 0
         gui.paint_rect(x,top+row_h-2.0*scale,gutter-2.0*gap,2.0*scale,gui.theme_color("border"))
         if peak>0 { waveforms.meter([x,top+row_h-2.0*scale,gutter-2.0*gap,2.0*scale],peak,false) }
      }
      for col in range(number) {
         def i=first+int(col)
         def n=int(cells.get(i,0))
         def list pitches=mode ? onsets.get(i,[]) : (n>0 ? [n] : [])
         def enabled=piano ? pitches.contains(note) : pitches.len>0
         def bool sounding=s["playing"] && (s.get("session_mode",false) ? (play>=0 && (play&31)==i && session.playing_clip(s,lane)==row_clip) : play==row_clip*32+i)
         def bool cursor=lane==int(s["track"]) && i+1==int(s.get("cursor",1))
         def bg=enabled ? (sounding ? live : design.track_style(lane,true)) : ((i/4)%2==0 ? beat : off)
         def rect=[x+gutter+float(col)*unit,top,unit-gap,row_h-gap]
         mut str label_note=""
         if enabled && !piano {
            if unit>=30.0*scale { label_note=tracker.pitch_name(int(pitches[0])) }
            if pitches.len>1 { label_note=unit>=60.0*scale ? label_note+" +"+to_str(pitches.len-1) : to_str(pitches.len)+"n" }
         }
         mut str names=""
         for p in pitches { names+=(names=="" ? "" : " / ")+tracker.pitch_name(int(p)) }
         def str caption=track["name"]+" · Step "+to_str(i+1)+" · "+(names=="" ? "Rest" : names)
         if gui.button_at("step"+to_str(row*32+i),label_note,rect,bg,false,false,false,caption) {
            _=session.select_track(s,lane)
            s["cursor"]=i+1 s["width"]=1
            if mode {
               s["page"]=first/span
               def int action=int(s.get("step_action",0))
               if action==2 {
                  if pitches.len>0 { s["note"]=int(pitches[0]) }
               } elif action==1 {
                  _=note_blocks.toggle(s,lane,row_clip,i,pitch)
               } else {
                  def int target=piano ? note : (pitches.len>0 ? int(pitches[0]) : (track["patch"]==0 ? 36 : pitch))
                  _=note_blocks.toggle(s,lane,row_clip,i,target)
               }
            } else { _=session.cell(s,lane,i,piano ? note : (n>0 ? n : (track["patch"]==0 ? 36 : pitch))) }
         }
         if cursor {
            gui.paint_rect(float(rect[0]),top+row_h-gap-2.0*scale,float(rect[2]),2.0*scale,gui.theme_color("accent"))
         }
         if enabled && track["commands"][row_clip*tl.STEPS+i]!=0 {
            gui.paint_rect(float(rect[0])+4.0*scale,top+3.0*scale,unit-gap-8.0*scale,2.0*scale,gui.theme_color("window"))
         }
         if gui.item_hovered() {
            _=gui.tooltip(caption+(mode ?
                  (int(s.get("step_action",0))==2 ? " · Select without editing" :
                     (int(s.get("step_action",0))==1 ? " · Toggle chosen pitch" : " · Toggle first pitch")) : ""))
         }
      }
   }
   s["lanes"]=lanes
   def dict selected_track=tracks.get(int(s["track"]))
   def int edit_clip=session.active_clip(s)
   if mode && !piano {
      def int at=int(s.get("cursor",1))-1
      def list onsets=note_blocks.onsets(selected_track,edit_clip)
      def list notes=onsets.get(at,[])
      mut str names=""
      for p in notes { names+=(names=="" ? "" : " / ")+tracker.pitch_name(int(p)) }
      gui.text_colored(selected_track["name"]+" · "+["A","B","C","D"][edit_clip]+" · Step "+to_str(at+1)+"  /  "+(names=="" ? "Rest" : names),design.track_color(int(s["track"])))
      gui.layout_row([0.0,0.0,0.0],4.0*scale)
      if actions.button("stepPitch","piano","Toggle pitch","Toggle the selected pitch at this step",0.0,25.0*scale) { _=note_blocks.toggle(s,int(s["track"]),edit_clip,at,int(s["note"])) }
      if actions.button("stepClear","remove","Clear onset","Remove notes starting at the selected step",0.0,25.0*scale) { _=note_blocks.transform(s,int(s["track"]),edit_clip,at,1,"clear") }
      if actions.button("stepPiano","piano_roll","Piano roll","Open the selected clip in the piano roll",0.0,25.0*scale) { workspace.select_view(s,1) return }
   }
   if !piano { tracker.velocity(s,selected_track,edit_clip,first,number,gutter,unit,scale) }
   tracker.tools(s,selected_track,edit_clip,count,scale)
}

fn _native_slot_label(dict s,dict entry,int index) str {
   def int target=int(entry.get("effect_track",entry.get("track",-1)))
   def str destination=target>=0 ? s["doc"]["tracks"][target]["name"] : "Master"
   to_str(index+1)+"  "+path.basename(entry.get("file",""))+"  ·  "+destination
}

fn _plugin_automation(dict s) {
   def list slots=session.insert_slots(s)
   if slots.len==0 || !gui.collapsing_header("plugin_automation","Plug-in automation",false) { return }
   mut list labels=[]
   for i in range(slots.len) {
      labels=labels.append(_native_slot_label(s,slots[i],i))
   }
   def int prev=int(s.get("curve_slot",-1))
   def int slot=gui.combo_box("curve_slot","Slot",labels,max(0,int(s.get("insert_slot",0))))
   def dict entry=slots.get(slot,{})
   if entry.len==0 || int(entry.get("track",-1))>=0 {
      gui.text_colored("Choose an effect slot to automate.","text_dim")
      return
   }
   s["insert_slot"]=slot s["curve_slot"]=slot
   def dict lane=entry.get("automation",{})
   if slot!=prev {
      def list points=lane.get("points",[])
      s["curve_id"]=lane.len>0 ? to_str(lane["id"]) : ""
      s["curve_time"]="0" s["curve_value"]=points.len>0 ? to_str(points[0][1]) : ""
   }
   def bool wide=gui.remaining_w()>=480.0*gui.scale()
   if wide { gui.begin_columns(3,8.0*gui.scale()) }
   def str param=gui.input_text("curve_id","Parameter ID",s.get("curve_id",""),"Numeric ID")
   if wide { gui.next_column() }
   def str time=gui.input_text("curve_time","Time · seconds",s.get("curve_time","0"),"0")
   if wide { gui.next_column() }
   def str value=gui.input_text("curve_value","Value",s.get("curve_value",""),"Parameter value")
   if wide { gui.end_columns() }
   s["curve_id"]=param s["curve_time"]=time s["curve_value"]=value
   if gui.button("curve_write","Set point") {
      _=session.edit_insert_automation(s,param,time,value)
      return
   }
   def list points=lane.get("points",[])
   if points.len==0 { return }
   gui.same_line()
   if gui.button("curve_clear","Clear lane") {
      _=session.edit_insert_automation(s,param,"","",2)
      return
   }
   for i in range(points.len) {
      def list point=points[i]
      def str at=to_str(point[0])
      def str id="curve_point"+to_str(i)
      if gui.button(id,at+" s   ·   "+to_str(point[1])) {
         s["curve_time"]=at s["curve_value"]=to_str(point[1])
      }
      if i>0 {
         gui.same_line()
         if _icon(id+"remove","remove","Delete automation point",gui.scale()) {
            _=session.edit_insert_automation(s,param,at,"",1)
            return
         }
      }
   }
}

fn _arrange(dict s,f64 scale) {
   if s.get("studio",false) && !s.get("detail_open",true) && s.get("detail_room",true) {
      if actions.button("detailOpen","piano_roll","Show editor","Show the notes, devices and generator below the timeline",0.0,24.0*scale) {
         s["detail_open"]=true
      }
   }
   clips.arrangement(s,scale)
   def song=s["doc"]
   def bars=song["bars"]
   def markers=song["markers"]
   def current=int(s["bar"])
   def b=bars[current]
   if s.get("studio",false) {
      def int lane=int(s["track"])
      def dict track=song["tracks"][lane]
      def str context=track["name"]+"  /  Bar "+to_str(current+1)+"  /  Pattern "+["A","B","C","D"][int(b[0])]
      gui.layout_row([0.0,98.0*scale],4.0*scale)
      def str caption=gui.remaining_w()>=540.0*scale ? context+" · Properties" : track["name"]+" · "+to_str(current+1)+"/"+["A","B","C","D"][int(b[0])]+" · Details"
      def bool expanded=gui.collapsing_header("arrBarProperties",caption,false,nil,s.get("show_properties",false))
      s["show_properties"]=false
      _=gui.tooltip(context+" · Marker, meter, linked pattern and automation")
      s["arr_properties_open"]=expanded
      if clips.arrangement_actions(s,scale) { return }
      if !expanded { clips.step_editor(s,scale) return }
   } else { design.section("Bar "+to_str(current+1)+"  /  "+to_str(bars.len),"Linked pattern · edit the selected bar or make an independent variation.") }
   def wide=gui.remaining_w()>=470.0*scale
   if wide { gui.layout_row([0.0,130.0*scale],4.0*scale) }
   def marker=gui.input_text("marker_name","Marker",markers[current],"Section name")
   if marker!=markers[current] && marker.len<=80 { markers[current]=marker session.edit(s) }
   def clip=gui.combo_box("bar"+to_str(current)+"clip","Pattern",["Pattern A","Pattern B","Pattern C","Pattern D"],b[0])
   gui.layout_row([0.0,0.0,0.0],4.0*scale)
   def axis={"axis":!s.get("studio",false)}
   def tempo=gui.drag_int("bar"+to_str(current)+"tempo","BPM",int(b[1]),0.5,40,260,0.0,axis)
   def beats=gui.drag_int("bar"+to_str(current)+"meter","Beats",int(b[2]),0.1,1,8,0.0,axis)
   def unit=gui.button("bar"+to_str(current)+"unit","Meter / "+to_str(b[3]),0.0,26.0*scale) ? (b[3]==4 ? 8 : 4) : b[3]
   if clip!=b[0] || tempo!=b[1] || beats!=b[2] || unit!=b[3] {
      bars[current]=[clip,tempo,beats,unit] session.edit(s)
   }
   if !s.get("studio",false) {
      gui.layout_row([0.0,0.0],4.0*scale)
      if gui.button("variation","Make independent",0.0,27.0*scale) { _=session.bar_action(s,current,"variation") }
      gui.tooltip("Copy this bar to an unused pattern bank")
      if gui.button("bar"+to_str(current)+"jump","Play from bar",0.0,27.0*scale) { _=session.jump(s,current) }
      gui.layout_row([0.0,0.0,0.0],4.0*scale)
      gui.begin_disabled(bars.len>=tl.BARS)
      if gui.button("add","Add bar",0.0,27.0*scale) { _=session.bar_action(s,current,"append") }
      gui.end_disabled()
      gui.begin_disabled(bars.len>=tl.BARS)
      if gui.button("duplicate_bar","Duplicate",0.0,27.0*scale) { _=session.bar_action(s,current,"duplicate") }
      gui.end_disabled()
      gui.begin_disabled(bars.len<=1)
      if gui.button("remove","Remove bar",0.0,27.0*scale) { _=session.bar_action(s,current,"delete") }
      gui.end_disabled()
   }
   if !s.get("studio",false) || gui.collapsing_header("arrAutomation","Plug-in automation",false,nil,s.get("show_automation",false)) { _plugin_automation(s) }
   s["show_automation"]=false
}

fn _ports(dict s) {
   if gui.button("scan","Scan MIDI devices") { performance.scan(s) }
   def input=gui.combo_box("input","Input",s.get("sources",["Off"]),s.get("inputIndex",0))
   def output=gui.combo_box("output","Output",s.get("targets",["Off"]),s.get("outputIndex",0))
   if input!=s.get("inputIndex",0) { _=performance.connect(s,true,input) }
   if output!=s.get("outputIndex",0) { _=performance.connect(s,false,output) }
   def config=s["doc"]["midi"]
   def int old_zone=int(config.get("mpe_zone",0))
   def int old_members=int(config.get("mpe_members",15))
   def int old_range=int(config.get("mpe_range",48))
   def int zone=gui.combo_box("mpe","MPE zone",["Off","Lower","Upper"],old_zone)
   mut int members=old_members
   mut int bend=old_range
   if zone>0 {
      members=gui.drag_int("mpe_members","Member channels",old_members,0.2,1,15)
      bend=gui.drag_int("mpe_range","Bend range (semitones)",old_range,0.2,1,96)
   }
   if zone!=old_zone || members!=old_members || bend!=old_range {
      session.release_keys(s)
      _=engine.mpe_reset(s.get("engine",0))
      s["mpePending"]={}
      config["mpe_zone"]=zone config["mpe_members"]=members config["mpe_range"]=bend
      session.edit(s)
   }
   def follow=gui.checkbox("clock","Follow MIDI clock",s["clock"])
   if follow!=s["clock"] {
      s["clock"]=follow s["beatTime"]=0 s["clockBpm"]=0 s["sync"]=true
   }
   if follow { gui.text_colored(to_str(s["clockBpm"])+" BPM","accent") }
   s["parameter"]=gui.combo_box("parameter","Assign",["Volume","Pan","Cutoff","Drive","Delay send","Width","Attack","Release"],s["parameter"])
   s["learn"]=gui.toggle("learn",s["learn"] ? "Move a MIDI control…" : "Learn CC",s["learn"])
   if gui.button("clear","Clear mappings") { s["bindings"]={} s["learn"]=false }
}

fn _export(dict s) {
   s["format"]=gui.combo_box("format","Format",["WAV","FLAC","Ogg Vorbis"],s["format"])
   s["rate"]=gui.combo_box("rate","Rate",["44.1 kHz","48 kHz","96 kHz"],s["rate"])
   s["tail"]=gui.drag_int("tail","Tail (ms)",s["tail"],10.0,0,10000)
   s["normalize"]=gui.checkbox("normalize","Normalize peak",s["normalize"])
   s["dither"]=gui.checkbox("dither","TPDF dither",s["dither"])
   s["stems"]=gui.checkbox("stems","Separate track stems",s["stems"])
   if s.get("session_mode",false) { gui.text_colored("One session loop · active clips; native inserts excluded","text_dim") }
   if gui.button("bounce","Export audio") { _=session.export_mix(s) }
}

fn _rack(dict s,dict t) {
   def strip=gui.combo_box("strip","Insert on",rack.labels,s.get("strip",0))
   s["strip"]=strip
   def buses=s["doc"]["buses"]
   def field=strip==5 ? "voice_rack" : (strip==6 ? "send_rack" : "rack")
   def track_fx=strip==0 || strip>=5
   def list chain=track_fx ? t[field] : buses[strip-1]
   def bool voice=strip==5
   mut int selected=min(max(0,chain.len-1),max(0,int(s.get("rack_slot",0))))
   gui.text_colored(to_str(chain.len)+" / "+to_str(rack.slots)+" inserts   ·   "+rack.labels[strip],"text_dim")
   for i in range(chain.len) {
      def fx=chain[i]
      def str label=to_str(i+1)+"  "+rack.kinds[int(fx["kind"])]+(fx["bypass"] ? "  ·  bypass" : "")
      if gui.selectable("rackSlot"+to_str(i),label,selected==i) { selected=i }
   }
   if chain.len==0 { gui.text_colored("No inserts. Audio passes through.","text_dim") }
   mut remove=-1
   mut move=-1
   mut int shift=0
   for i in range(chain.len) {
      if i!=selected { continue }
      def fx=chain[i]
      def id="strip"+to_str(strip)+"slot"+to_str(i)
      gui.separator()
      def int picked=effect_ui.choose(s,id+"kind",int(fx["kind"]),voice)
      _=effect_ui.change_kind(s,fx,picked,voice)
      gui.text_colored(effect_ui.description(int(fx["kind"])),"text_dim")
      session.update(s,fx,"bypass",gui.checkbox(id+"off","Bypass",fx["bypass"]))
      if !fx["bypass"] {
         def k=fx["kind"]
         if k==20 || rack.time_kind(k) {
            gui.text_colored("Serial processing","text_dim")
            session.update(s,fx,"route",0)
         }
         else {
            def route=int(fx.get("route",0))
            def choice=gui.combo_box(id+"route","Processing",rack.routes,route)
            if choice!=route { session.update(s,fx,"route",choice) }
         }
         if k==13 || k==14 {
            mut keys=["Self"]
            for lane in s["doc"]["tracks"] { keys=keys.append(lane["name"]) }
            def detector=int(fx.get("key",0))
            def picked=gui.combo_box(id+"key","Sidechain",keys,detector)
            if picked!=detector { session.update(s,fx,"key",picked) }
         }
         effect_ui.edit_parameters(s,id,fx)
      }
      gui.layout_row([0.0,0.0,0.0],3.0*gui.scale())
      gui.begin_disabled(i==0)
      if actions.icon(id+"earlier","arrow_up","Earlier","Move insert earlier") { move=i shift=-1 }
      gui.end_disabled()
      gui.begin_disabled(i+1>=chain.len)
      if actions.icon(id+"later","arrow_down","Later","Move insert later") { move=i shift=1 }
      gui.end_disabled()
      if actions.icon(id+"remove","remove","Remove","Remove insert") { remove=i }
   }
   if move>=0 && shift!=0 {
      def temp=chain[move]
      chain[move]=chain[move+shift] chain[move+shift]=temp
      selected=move+shift
      session.edit(s)
   }
   mut int add_kind=-1
   if chain.len<rack.slots {
      if actions.button("insert","add","Add processor","Browse processors for this strip",gui.remaining_w(),27.0*gui.scale(),s.get("rack_add_open",false)) {
         s["rack_add_open"]=!s.get("rack_add_open",false)
      }
      if s.get("rack_add_open",false) {
         add_kind=effect_ui.choose(s,"rackInsert",-1,voice)
      }
   } else { gui.text_colored("Rack full · remove an insert to add another","text_dim") }
   def bool add=effect_ui.allowed(add_kind,voice)
   if remove>=0 || add {
      mut list next=[]
      for i in range(chain.len) { if i!=remove { next=next.append(chain[i]) } }
      if add { next=next.append(effect_ui.create(add_kind)) s["rack_add_open"]=false }
      if rack.valid(next,voice) {
         if track_fx { t[field]=next } else { buses[strip-1]=next }
         selected=add ? next.len-1 : max(0,min(selected,next.len-1))
         session.edit(s)
      }
   }
   s["rack_slot"]=selected
}

fn _point_value(dict s,str id,list point,int column,str label,f64 lo=0.0,f64 hi=1.0) {
   def old=float(point[column])
   if hi<=lo || old<lo || old>hi { return }
   def value=gui.slider_float(id+to_str(column),label,old,lo,hi)
   if value!=old {
      point[column]=value
      session.edit(s)
   }
}

fn _curve_graph(str id,list points,list values,int selected,bool warp,bool envelope,f64 scale) int {
   gui.text_colored(envelope ? "Envelope · normalized voice time" : (warp ? "Warp · source position" : "Gain · song position"),"text_dim")
   gui.spacer_px(132.0*scale)
   def list rect=gui.last_item_rect()
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w<68.0*scale || values.len<2 { return selected }
   graph.panel(rect,gui.theme_color("surface"),5.0*scale)
   def f64 px=x+27.0*scale,py=y+9.0*scale,pw=max(1.0,w-38.0*scale),ph=h-32.0*scale
   def int dim=gui.theme_color_u32("text_dim")
   def int ink=gui.theme_color_u32("accent")
   def int grid=gui.theme_color_u32("text_dim",0.17)
   def int shade=gui.theme_color_u32("accent",0.24)
   def int clear=shade&0xffffff
   def list plot=[px,py,pw,ph]
   graph.grid(plot,4,4,grid,2,gui.theme_color_u32("text_dim",0.3))
   gui.paint_text(x+3.0*scale,y+1.0,"100",dim,true)
   gui.paint_text(x+3.0*scale,py+ph*0.5-6.0*scale,"50",dim,true)
   gui.paint_text(x+3.0*scale,py+ph-8.0*scale,"0",dim,true)
   gui.paint_text(px,py+ph+5.0*scale,"0%",dim,true)
   if pw>=112.0*scale { gui.paint_text(px+pw*0.5-10.0*scale,py+ph+5.0*scale,"50%",dim,true) }
   gui.paint_text(px+pw-28.0*scale,py+ph+5.0*scale,"100%",dim,true)
   mut list coords=[],tri=[]
   for i in range(values.len) {
      def f64 xx=px+pw*float(i)/float(values.len-1)
      def f64 yy=py+ph*(1.0-max(0.0,min(1.0,(float(values[i])+1.0)*0.5)))
      if i>0 {
         def list a=coords[i-1]
         def f64 ax=float(a[0]),ay=float(a[1]),base=py+ph
         tri=tri.append(ax).append(base).append(clear).append(ax).append(ay).append(shade).append(xx).append(yy).append(shade)
         tri=tri.append(ax).append(base).append(clear).append(xx).append(yy).append(shade).append(xx).append(base).append(clear)
      }
      coords=coords.append([xx,yy])
   }
   graph.begin_clip(plot)
   _=gui.paint_triangles(tri)
   graph.stroke(coords,ink,1.8*scale)
   graph.end_clip()
   mut int result=selected
   ;; The visible point handles are real select targets; the existing
   ;; numeric controls below edit the same model points and preserve undo.
   def transparent=[0.0,0.0,0.0,0.0]
   def style={"active":{"background":transparent,"border":transparent,"text":transparent},
      "hovered":{"background":transparent,"border":transparent,"text":transparent},
      "pressed":{"background":transparent,"border":transparent,"text":transparent}}
   for i in range(points.len) {
      def list p=points[i]
      def f64 xx=px+pw*float(p[0]),yy=py+ph*(1.0-float(p[1]))
      def f64 radius=5.0*scale
      if gui.button_at(id+"_handle"+to_str(i),"",[xx-radius*1.5,yy-radius*1.5,3.0*radius,3.0*radius],style,false,i==selected,false,
         "Point "+to_str(i+1)+" at "+str.to_fixed(100.0*float(p[0]),1)+" percent") { result=i }
      graph.handle(xx,yy,radius,i==result ? ink : gui.theme_color_u32("surface"),ink)
      _=gui.tooltip("Select point "+to_str(i+1)+" · "+str.to_fixed(100.0*float(p[1]),1)+"%")
   }
   result
}

fn _curve(dict s,dict track,bool warp,bool envelope=false) {
   def str id=envelope ? "envelope" : (warp ? "warp_markers" : "gain_curve")
   def str title=envelope ? "Voice envelope" : (warp ? "Warp markers" : "Gain automation")
   if !gui.collapsing_header(id,title,false) { return }
   def points=track.get(id,[])
   def selection=id+"_point"
   if points.len==0 {
      if gui.button(id+"_enable",envelope ? "Add envelope" : (warp ? "Add warp markers" : "Add gain curve")) {
         track[id]=warp ? [[0.0,0.0],[0.5,0.5],[1.0,1.0]] : [[0.0,1.0,1.0,1.0],[1.0,1.0,1.0,1.0]]
         s[selection]=warp ? 1 : 0
         session.edit(s)
      }
      return
   }
   def last=points.len-1
   def scale=gui.scale()
   def cache=id+"_preview"
   def key=to_str(points)
   if s.get(cache+"_key","")!=key {
      s[cache]=curves.preview(points,warp)
      s[cache+"_key"]=key
   }
   def int selected=int(min(last,max(0,int(s.get(selection,0)))))
   s[selection]=_curve_graph(id,points,s[cache],selected,warp,envelope,scale)
   mut names=[]
   for i in range(points.len) {
      names=names.append("Point "+to_str(i+1)+"   ·   "+str.to_fixed(float(points[i][0])*100.0,1)+"%")
   }
   def index=gui.combo_box(id+"_select","",names,int(s[selection]))
   s[selection]=index
   def point=points[index]
   def inside=index>0 && index<last
   if inside {
      _point_value(s,id,point,0,envelope ? "Voice time" : (warp ? "Playback position" : "Song position"),float(points[index-1][0])+0.001,float(points[index+1][0])-0.001)
   }
   if warp {
      if inside { _point_value(s,id,point,1,"Source position",float(points[index-1][1])+0.001,float(points[index+1][1])-0.001) }
      else { gui.text_colored("Start and end are fixed","text_dim") }
   } else {
      _point_value(s,id,point,1,"Gain")
      if index>0 { _point_value(s,id,point,2,"Incoming handle") }
      if index<last { _point_value(s,id,point,3,"Outgoing handle") }
   }
   if !warp {
      gui.begin_columns(2,3.0*scale)
      if gui.button(id+"_linear","Linear") { track[id]=curves.shape(points,false) session.edit(s) }
      _=gui.tooltip("Connect all points with straight segments")
      gui.next_column()
      if gui.button(id+"_smooth","Smooth") { track[id]=curves.shape(points,true) session.edit(s) }
      _=gui.tooltip("Match slopes at each point without overshooting peaks")
      gui.end_columns()
   }
   gui.begin_columns(warp ? 1 : 3,3.0*scale)
   if gui.button(id+"_reverse","Reverse") {
      track[id]=curves.reverse_time(points,warp)
      s[selection]=last-index
      session.edit(s)
   }
   _=gui.tooltip("Mirror this curve in time")
   if !warp {
      for name in ["Swell","Pluck"] {
         gui.next_column()
         if gui.button(id+"_preset"+name,name) {
            track[id]=curves.preset(name=="Swell")
            s[selection]=1
            session.edit(s)
         }
         _=gui.tooltip("Replace this curve · Ctrl Z to undo")
      }
   }
   gui.end_columns()
   def left=index<last ? index : index-1
   def a=points[left]
   def b=points[left+1]
   def can_split=points.len<curves.limit && float(b[0])-float(a[0])>=0.002 && (!warp || float(b[1])-float(a[1])>=0.002)
   gui.begin_columns(3,3.0*scale)
   gui.begin_disabled(!can_split)
   if gui.button(id+"_split","Split") {
      track[id]=curves.split(points,left,warp)
      s[selection]=left+1
      session.edit(s)
   }
   gui.end_disabled()
   _=gui.tooltip("Insert a midpoint without changing the curve")
   gui.next_column()
   gui.begin_disabled(!inside)
   if gui.button(id+"_remove","Remove") {
      mut next=[]
      for i in range(points.len) { if i!=index { next=next.append(points[i]) } }
      track[id]=next
      s[selection]=index-1
      session.edit(s)
   }
   gui.end_disabled()
   gui.next_column()
   mut can_clear=true
   if envelope {
      for route in track["routes"] { if route["source"]==4 { can_clear=false break } }
   }
   gui.begin_disabled(!can_clear)
   if gui.button(id+"_clear","Clear") {
      track[id]=[]
      session.edit(s)
   }
   gui.end_disabled()
   gui.end_columns()
}

fn _zones(dict s,dict t) {
   mixer.slider(s,t,"","Stretch","stretch",0.25,4.0)
   _curve(s,t,true)
   if !gui.collapsing_header("keyzones","Key zones",false) { return }
   gui.text_colored("Nearest root plays","text_dim")
   def zones=t["zones"]
   mut keys=[t["root"]]
   for item in zones { keys=keys.append(item["root"]) }
   mut remove=-1
   for i in range(keys.len) {
      def item=i==0 ? t : zones[i-1]
      def id="zone"+to_str(i)
      gui.text_colored(path.basename(item["sample"]),"text_dim")
      def root=gui.drag_int(id,"Root   "+tracker.pitch_name(keys[i]),keys[i],0.25,1,127,170.0*gui.scale())
      if root!=keys[i] {
         if keys.contains(root) { s["message"]="That MIDI root is already in use" }
         else { session.update(s,item,"root",root) }
      }
      if i>0 {
         gui.same_line()
         if _icon(id+"remove","remove","Remove zone",gui.scale()) { remove=i-1 }
      }
   }
   if remove>=0 {
      mut next=[]
      for i in range(zones.len) { if i!=remove { next=next.append(zones[i]) } }
      t["zones"]=next session.edit(s)
   }
   if zones.len<4 && gui.button("zone_add","Add sample zone") { _browse(s) s["add_zone"]=true }
}

fn _sound(dict s) {
   def song=s["doc"]
   def t=song["tracks"][int(s["track"])]
   def int lane=int(s["track"])
   #linux {
      if !s.contains("take") {
         if gui.button("mic_take","Record microphone sample",gui.remaining_w(),26.0*gui.scale()) {
            if !session.begin_take(s) { gui.toast(s["message"],true) }
         }
         _=gui.tooltip("Capture up to 30 seconds in mono at 48 kHz. Keep writes a WAV beside the project and assigns it to this track.")
      }
   } #endif
   def int requested=gui.combo_box("patch","Instrument",tl.patches,t["patch"])
   if requested==11 && t["sample"]=="" { s["message"]="Drop an audio file to use the sampler." }
   elif requested!=t["patch"] {
      if requested==13 && to_str(t.get("soundfont",""))=="" { sfui.request_import(s,lane) }
      elif session.set_patch(s,lane,requested) && requested!=13 {
         session.update(s,t,"unison",requested==3 ? 5 : (requested==2 ? 2 : 1))
      }
   }
   def int patch=int(t["patch"])
   if int(t["patch"])==13 {
      sfui.draw(s,lane)
      mixer.slider(s,t,"","Volume","gain")
      _curve(s,t,false)
      mixer.slider(s,t,"","Pan","pan",-1.0,1.0)
      return
   }
   if t["sample"]!="" && (patch==11 || patch==8 || patch==12) {
      gui.text_colored(path.basename(t["sample"]),"text_dim")
      gui.spacer_px(78.0*gui.scale())
      _=waveforms.inspector(s,t,gui.last_item_rect(),design.track_color(int(s["track"])))
      session.update(s,t,"reverse",gui.toggle("reverse","Reverse",t["reverse"]))
      mixer.slider(s,t,"","Start","start",0.0,float(t["end"])-0.001)
      mixer.slider(s,t,"","End","end",float(t["start"])+0.001,1.0)
      if patch==11 {
         session.update(s,t,"one_shot",gui.toggle("shot","One shot",t.get("one_shot",false)))
         _=gui.tooltip("Play the slice through on key release. Choke groups still cut it short.")
         _zones(s,t)
      }
   }
   if patch==11 || patch==8 || patch==12 {
      if gui.button("import_sample","Import sample",gui.remaining_w(),26.0*gui.scale()) { _browse(s) }
      gui.tooltip("Choose an audio file for the selected track")
   }
   mixer.slider(s,t,"","Volume","gain")
   _curve(s,t,false)
   mixer.slider(s,t,"","Pan","pan",-1.0,1.0)
   mixer.slider(s,t,"","Cutoff","tone")
   mod_ui.assign(s,t,0)
   if gui.collapsing_header("amplitude","Amplitude",true) {
      mixer.slider(s,t,"","Attack","attack")
      mixer.slider(s,t,"","Decay","decay")
      mixer.slider(s,t,"","Sustain","sustain")
      mixer.slider(s,t,"","Release","release")
   }
   if patch!=0 && patch!=9 && patch!=10 && patch!=11 && gui.collapsing_header("voices","Unison",false) {
      session.update(s,t,"unison",gui.slider_int("count","Voices",t["unison"],1,8))
      mixer.slider(s,t,"","Detune","detune",0.0,0.05)
      mixer.slider(s,t,"","Stereo width","width")
      mod_ui.assign(s,t,3)
   }
   if patch!=0 && patch!=9 && patch!=10 && patch!=11 && gui.collapsing_header("modulation","Oscillator",false) {
      session.update(s,t,"modulation",gui.combo_box("modType","Mode",["Off","FM","PM","Ring","AM"],t["modulation"]))
      if t["modulation"]>0 {
         mixer.slider(s,t,"","Depth","depth")
         mixer.slider(s,t,"","Ratio","ratio",0.25,8.0)
      }
      mixer.slider(s,t,"","Phase warp","warp")
   }
   _curve(s,t,false,true)
   mod_ui.matrix(s,t)
   if gui.collapsing_header("fx","Voice drive",false) {
      mixer.slider(s,t,"","Drive","drive")
      mod_ui.assign(s,t,1)
   }
}

fn _project_file_controls(dict s) {
   s["save_path"]=gui.input_text("audio_save_path","Project file",to_str(s.get("save_path",s["file"])),"New .nydaw path")
   if gui.button("audio_save_as","Save as") {
      def ok=session.save_as(s,to_str(s["save_path"]))
      gui.toast(ok ? "Saved "+path.basename(s["file"]) : to_str(s["message"]),!ok)
   }
   gui.spacing(2.0)
   mixer.slider(s,s["doc"],"","Master","master")
}

fn _project_controls(dict s) {
   if !s.get("studio",false) {
      gui.text_colored("Project","accent")
      _project_file_controls(s)
      if gui.collapsing_header("midi","MIDI devices and mapping",false) { _ports(s) }
      if gui.collapsing_header("bounceOptions","Export",false) { _export(s) }
      return
   }
   def str requested=s.get("project_section","")
   s["project_section"]=""
   mut int page=int(s.get("project_page",0))
   if requested=="save" { page=0 }
   elif requested=="export" { page=1 }
   elif requested=="midi" { page=2 }
   page=gui.tab_strip("projectView",["File","Export","MIDI"],max(0,min(2,page)))
   s["project_page"]=page
   if page==1 { _export(s) }
   elif page==2 { _ports(s) }
   else { _project_file_controls(s) }
}

fn _inspector(dict s) {
   def song=s["doc"]
   def t=song["tracks"][int(s["track"])]
   def bool studio=s.get("studio",false)
   def list pages=studio ? ["Track","Effects","Plug-ins","Project"] : ["Sound","Rack","Plug-in","Project"]
   def int page=gui.tab_strip("inspectorPage",pages,min(3,max(0,int(s.get("inspector_page",0)))))
   s["inspector_page"]=page
   if page<2 {
      gui.text_colored("Track "+to_str(int(s["track"])+1)+"  /  "+t["name"],design.track_color(int(s["track"])))
      if gui.collapsing_header("trackIdentity","Track identity",false,nil,s.get("show_identity",false)) {
         s["show_identity"]=false
         mut names=[]
         for lane in song["tracks"] { names=names.append(lane["name"]) }
         def selected=gui.combo_box("inspectorTrack","Track",names,int(s["track"]))
         if selected!=int(s["track"]) { _=session.select_track(s,selected) return }
         def name=gui.input_text("trackName","Name",t["name"],"Track name")
         if name!="" && name.len<=80 { session.update(s,t,"name",name) }
      }
   }
   if page==0 {
      if studio {
         def z=gui.scale()
         gui.text_colored(tl.patches.get(int(t["patch"]),"Instrument"),"text_dim")
         if actions.button("track_device","oscillator","Open instrument","Edit the selected track's device and modulation",0.0,28.0*z) {
            workspace.select_view(s,7)
            s["inspector_open"]=false
         }
         if actions.button("track_notes","piano_roll","Edit clip","Open the selected clip in the note editor",0.0,27.0*z) { workspace.select_view(s,1) }
         _mix_switches(s,t,"trackQuick",int(s["track"]),z)
         if gui.collapsing_header("track_sound","Sound and automation",false,nil,s.get("show_sample",false)) { s["show_sample"]=false _sound(s) }
         else {
            mixer.slider(s,t,"trackQuick","Volume","gain")
            mixer.slider(s,t,"trackQuick","Pan","pan",-1.0,1.0)
         }
      } else { _sound(s) }
   }
   elif page==1 {
      _rack(s,t)
      gui.separator()
      mixer.routing(s,t)
   } elif page==2 { _native_insert(s) }
   else { _project_controls(s) }
}

fn _native_insert(dict s) {
   def list slots=session.insert_slots(s)
   def list saved=session.saved_slots(s)
   gui.text_colored(slots.len==0 ? "Native insert rack" : to_str(slots.len)+" native slots","accent")
   if slots.len==0 || gui.collapsing_header("native_insert","Load rack file",false) {
      s["rack_path"]=gui.input_text("rack_path","Rack JSON",s.get("rack_path",""),"Path to a rack JSON file")
      if gui.button("rack_load","Load rack") && session.load_rack(s,s["rack_path"]) { return }
   }
   if slots.len==0 {
      if saved.len==0 {
         gui.text_colored("Load a rack JSON or start with","text_dim")
         gui.text_colored("--plugin / --instrument.","text_dim")
         return
      }
      gui.text_colored(to_str(saved.len)+" saved plug-in slots","accent")
      if gui.button("insert_restore","Enable saved rack") { _=session.enable_saved_insert(s) }
      if gui.button("insert_forget","Remove from project") { session.forget_insert(s) }
      return
   }
   mut labels=[]
   for i in range(slots.len) { labels=labels.append(_native_slot_label(s,slots[i],i)) }
   def int prior=int(s.get("insert_slot",0))
   def int slot=gui.combo_box("native_slot","Slot",labels,prior)
   if slot!=prior {
      s["insert_slot"]=slot s["insert_param_id"]="" s["insert_param_value"]="" s["insert_last_param"]=nil s["insert_last_event"]=nil
      s["insert_parameters"]=[] s["insert_parameter_index"]=-1
   }
   def dict entry=slots.get(slot,{})
   def str file=entry.get("file","")
   gui.text_colored(s.get("engine",0) ? "Session engine connected" : "Configured · audio not connected","text_dim")
   gui.text_colored(str.endswith(file,".vst3") ? "VST3" : "CLAP","text_dim")
   if int(entry.get("parallel",0))>0 {
      gui.text_colored("Parallel group "+to_str(entry["parallel"]),"text_dim")
   }
   if int(entry.get("track",-1))<0 {
      gui.text_colored("Wet mix "+to_str(int(float(entry.get("wet",1.0))*100.0+0.5))+"%","text_dim")
   }
   if str.endswith(file,".clap") && int(entry.get("track",-1))<0 {
      mut list destinations=["Master"]
      for lane in s["doc"]["tracks"] { destinations=destinations.append(lane["name"]) }
      def int prior_bus=int(entry.get("effect_track",-1))+1
      def int bus=gui.combo_box("insert_bus","Insert on",destinations,prior_bus)
      if bus!=prior_bus {
         _=session.set_effect_track(s,slot,bus-1)
         return
      }
   }
   if entry.get("automation",{}).len>0 {
      gui.text_colored("Automation · "+to_str(entry["automation"]["points"].len)+" points","text_dim")
   }
   if str.endswith(file,".vst3") && gui.button("insert_editor","Open editor") { _=session.open_insert_editor(s) }
   if gui.button("insert_parameters","Read parameters") {
      s["insert_parameters"]=session.read_insert_parameters(s) s["insert_parameter_index"]=-1
   }
   def list parameters=s.get("insert_parameters",[])
   if parameters.len>0 {
      mut names=[]
      for parameter in parameters { names=names.append(parameter.get("name",to_str(parameter["id"]))) }
      def int prior_parameter=int(s.get("insert_parameter_index",-1))
      def int selected=gui.combo_box("insert_param_choice","Parameter",names,prior_parameter)
      if selected>=0 && selected<parameters.len && selected!=prior_parameter {
         def dict item=parameters[selected]
         s["insert_parameter_index"]=selected
         s["insert_param_id"]=to_str(item["id"]) s["insert_param_value"]=to_str(item.get("value",item["default"]))
      }
   }
   gui.separator()
   s["insert_param_id"]=gui.input_text("insert_param_id","Parameter ID",s.get("insert_param_id",""),"Numeric ID")
   def str label=str.endswith(file,".vst3") ? "Normalized value" : "Value"
   s["insert_param_value"]=gui.input_text("insert_param_value",label,s.get("insert_param_value",""),"Numeric value")
   def last=s.get("insert_last_param")
   if is_dict(last) { gui.text_colored("Parameter output  "+to_str(last["id"])+"  "+to_str(last["value"]),"text_dim") }
   def output=s.get("insert_last_event")
   if is_dict(output) { gui.text_colored("Event  "+to_str(output["type"])+"  ·  Sample "+to_str(output["sample"]),"text_dim") }
   if gui.button("insert_param_apply","Apply parameter") {
      _=session.set_insert_parameter(s,s["insert_param_id"],s["insert_param_value"])
   }
   if (str.endswith(file,".clap") || str.endswith(file,".vst3")) && gui.collapsing_header("plugin_state","Plug-in state",false) {
      s["insert_save_path"]=gui.input_text("insert_save_path","State file",s.get("insert_save_path",""),"New file path")
      if gui.button("insert_save","Save state") { _=session.save_insert(s,s["insert_save_path"]) }
   }
   if s.get("session_mode",false) { _plugin_automation(s) }
   if gui.button("insert_remember","Save settings to project") { _=session.remember_insert(s) }
   if saved.len>0 && gui.button("insert_forget","Remove from project") { session.forget_insert(s) }
}

fn _open_topic(dict s,str task) {
   guide.close(s)
   if task=="back" || task=="focus" { return }
   if task=="layout" { workspace.focus_layout(s) return }
   if task=="shortcuts" { s["show_shortcuts"]=true return }
   if s.get("browse",false) { _browse(s) }
   if task=="devices" { s["devices"]=false _toggle_devices(s) return }
   s["devices"]=false
   if task=="browser" {
      workspace.select_view(s,4)
      s["browser_open"]=true s["inspector_open"]=false
      return
   }
   if task=="import" { _browse(s) return }
   if task=="timing" {
      if s.get("short_transport",false) { s["open_timing"]=true }
      else { s["guide_target"]="transport::tempo" }
      return
   }
   if task=="mpe" { _project_settings(s,"midi") return }
   if task=="bar" || task=="automation" {
      workspace.select_view(s,4)
      s["show_properties"]=true s["show_automation"]=task=="automation"
      return
   }
   if task=="save" || task=="export" || task=="midi" { _project_settings(s,task) return }
   if task=="track" || task=="plugins" || task=="sample" || task=="identity" {
      s["show_identity"]=task=="identity" s["show_sample"]=task=="sample"
      workspace.inspect(s,task=="plugins" ? 2 : 0)
      return
   }
   if task=="arp" || task=="generate" {
      if !is_dict(s.get("generate_state")) { s["generate_state"]={} }
      s["generate_state"]["tool"]=task=="arp" ? 1 : 0
      workspace.select_view(s,8)
      return
   }
   if task=="mix" || task=="analyze" {
      s["mix_panel"]=task=="analyze" ? 1 : 0
      workspace.select_view(s,5)
      return
   }
   def pages={"song":4,"session":3,"piano":1,"steps":0,"tracker":2,"independent":4}
   if pages.contains(task) { workspace.select_view(s,int(pages[task])) return }
   workspace.select_view(s,7)
   def graph_pages={"signal":0,"mod":1,"routing":2,"rack":3,"grid":4}
   s["synth_presets"]=task=="preset"
   s["synth_front"]=!graph_pages.contains(task)
   if s.get("synth_piano_only",false) { s["synth_keys"]=false }
   if !s["synth_front"] {
      s["synth_node"]="" s["synth_graph"]=graph_pages[task]
      s["synth_edit"]=false s["synth_scroll_reset"]=true
   } else {
      s["synth_front_page"]=int({"envelope":1,"motion":2,"filter":4,"fx":3}.get(task,0))
      if task=="record" { s["synth_keys"]=true }
      s["synth_front_reset"]=true
   }
}

fn _guide(dict s,f64 scale) {
   if gui.begin_popup("studioGuide",300.0*scale) {
      gui.text_colored("STUDIO · Quick guide","accent")
      gui.separator()
      gui.text("Space  Play / pause")
      gui.text("Esc  Stop / close")
      if s.get("studio",false) {
         gui.text("F1 Arrangement · F2 Session")
         gui.text("F3 Notes · F4 Instrument · F5 Mixer")
         gui.text("F6 Tracker · F7 Panel · F8 Instrument")
         gui.text("Ctrl G  Generate · Ctrl Tab  Switch clock")
         gui.text("Ctrl + arrows  Select track or bar")
         gui.text("Ctrl C / X / V  Copy, cut or paste bank")
         gui.text_colored("Clock switching stops playback.","text_dim")
      } elif s.get("session_mode",false) {
         gui.text("F1 Session · F2 Notes")
         gui.text("F3 Instrument · F4 Mixer")
         gui.text("F5 Steps · F6 Tracker · F7 Panel")
      } else { gui.text("F1-F8  Workspaces") }
      gui.text("Ctrl I  Context panel")
      gui.text("Ctrl P  Instrument presets")
      gui.text("Ctrl O  Open / import")
      gui.text("Ctrl S  Save   Ctrl E  Export")
      gui.text("Ctrl Z / Y  Undo / redo")
      gui.text("A-S-D-F...  Play notes")
      gui.text("Z / X  Shift octave")
      gui.separator()
      gui.text_colored("Drag audio or SF2 / SF3 banks onto a track.","text_dim")
      gui.text_colored("Select a clip before editing.","text_dim")
      gui.text_colored(s.get("session_mode",false) ? "Launches quantize to the next 8-beat loop." : "Scenes launch on the next bar.","text_dim")
      if gui.button("guideDone","Done",0.0,26.0*scale) { gui.close_popup() }
      gui.end_popup()
   }
}

fn _status(dict s,f64 x,f64 y,f64 w,f64 h,f64 scale) {
   if !_window("studioStatus",x,y,w,h) { return }
   def ptr e=s.get("engine",0)
   def peak=e ? engine.peak(e) : 0
   def wide=gui.remaining_w()>=580.0*scale
   def medium=gui.remaining_w()>=300.0*scale
   def bool studio=s.get("studio",false)
   if studio { gui.layout_row(wide ? [84.0*scale,0.0,106.0*scale,116.0*scale] : (medium ? [78.0*scale,0.0] : [0.0]),3.0*scale) }
   else { gui.layout_row(wide ? [84.0*scale,0.0,106.0*scale,116.0*scale,52.0*scale] : (medium ? [78.0*scale,0.0,52.0*scale] : [0.0,44.0*scale]),3.0*scale) }
   if medium {
      def state=s["playing"] ? "Playing" : (s.get("startup_audio_pending",false) ? "Connecting" : (e ? "Ready" : "Offline"))
      def tone=s["playing"] ? "ok" : (s.get("startup_audio_pending",false) ? "warn" : (e ? "accent" : "text_dim"))
      def rect=gui._layout_rect(gui.remaining_w(),gui._item_h())
      def f64 dot=6.0*scale
      gui.paint_rounded_rect(float(rect[0])+2.0*scale,float(rect[1])+(float(rect[3])-dot)*0.5,dot,dot,3.0*scale,gui.theme_color_u32(tone))
      gui.paint_centered_text([float(rect[0])+9.0*scale,rect[1],max(1.0,float(rect[2])-9.0*scale),rect[3]],state,gui.theme_color(tone),true)
   }
   def str hint=gui.hover_hint()
   def str message=studio ? (hint!="" ? hint : workspace.status_hint(s)) : to_str(s.get("message","Ready"))
   gui.text_cell(message)
   _=gui.tooltip(message)
   if wide {
      def level=gui._layout_rect(gui.remaining_w(),gui._item_h())
      def int held=design.hold_peak(s,peak,ticks())
      gui.paint_centered_text(level,held>32767 ? "CLIP" : design.level_text(held),gui.theme_color(held>32767 ? "warn" : "text"),true)
      def rect=gui._layout_rect(gui.remaining_w(),gui._item_h())
      def f64 meter_h=6.0*scale
      waveforms.meter([rect[0],float(rect[1])+(float(rect[3])-meter_h)*0.5,rect[2],meter_h],peak)
      gui.tooltip("Master peak · −60 to 0 dBFS · number holds for 0.9 s")
   }
   if !studio {
      if gui.button("guide","Keys",0.0,23.0*scale) { gui.open_popup("studioGuide") }
      _guide(s,scale)
   }
   gui.end_window()
}

fn draw(dict s,f64 w,f64 h,f64 ox=0.0,f64 oy=0.0) {
   def scale=gui.scale()
   drops.begin_frame()
   if s.contains("take") {
      def take=s["take"]
      recorder.pump(take)
      def bool compact=w<470.0*scale
      def f64 strip=(compact ? 70.0 : 42.0)*scale
      if _window("micCapture",ox,oy,w,strip) {
         def int frames=int(take["frames"]),limit=int(take["limit"]),peak=int(take["peak"])
         def bool live=bool(take["input"])
         def str status=live ? "Recording" : (take["error"] ? "Input stopped" : "Stopped")
         def str info=status+" · Track "+to_str(int(take["lane"])+1)+" · "+to_str(frames/48000)+" / "+to_str(limit/48000)+" s"
         def f64 button_w=compact ? gui.remaining_w()*0.5-4.0*scale : 108.0*scale
         gui.begin_disabled(frames<2)
         def bool keep=gui.button("mic_save",live ? "Stop and keep" : "Keep WAV",button_w,24.0*scale)
         gui.end_disabled()
         _=gui.tooltip("Save a WAV beside the project and load it into the sampler")
         gui.same_line()
         def bool discard=gui.button("mic_drop","Discard",compact ? button_w : 72.0*scale,24.0*scale)
         if !compact { gui.same_line() }
         def int clips=int(take["clips"])
         def str alert=clips>0 ? " · CLIP" : ""
         def int rms=frames>0 ? int(sqrt(float(take["power"])/float(frames))) : 0
         gui.text_colored((w<356.0*scale ? status+" · "+to_str(frames/48000)+" s" : info)+alert,take["error"] || clips>0 ? "warn" : "text")
         _=gui.tooltip("Take peak "+design.level_text(int(take["max_peak"]))+" · RMS "+design.level_text(rms)+" · "+to_str(clips)+" full-scale samples")
         gui.same_line()
         def f64 space=gui.remaining_w()
         if space>=22.0*scale {
            def rect=gui._layout_rect(space,gui._item_h())
            waveforms.meter([rect[0],float(rect[1])+float(rect[3])*0.3,rect[2],float(rect[3])*0.4],peak)
            _=gui.tooltip("Input peak · "+design.level_text(peak))
         }
         if keep && frames>=2 {
            if !session.finish_take(s,true) { gui.toast(s["message"],true) }
         } elif discard { _=session.finish_take(s,false) }
         gui.end_window()
      }
      oy+=strip h-=strip
   }
   if s.get("synth_browse_soundfont",false) {
      s["synth_browse_soundfont"]=false
      if !s.get("browse",false) { _browse(s,true) }
   }
   performance.poll(s)
   s["short_transport"]=s.get("studio",false) && h<490.0*scale && _studio_transport_mode(w,scale)!=0
   def f64 bar=_transport_height(s,w,scale)
   def f64 gap=(s.get("studio",false) ? 2.0 : 4.0)*scale
   def f64 nav=s.get("studio",false) ? _studio_nav_height(w,scale) : 0.0
   def f64 top=bar+gap+(nav>0.0 ? nav+gap : 0.0)
   def f64 status_min=s.get("studio",false) ? 465.0 : 320.0
   def f64 footer=h>=status_min*scale ? max(23.0*scale,gui._item_h())+2.0*gui._pad()+gui._gap() : 0.0
   mut f64 body=max(1.0,h-top-footer-(footer>0.0 ? gap : 0.0))
   def can_dock=w>=980.0*scale
   s["can_dock"]=can_dock
   if s.get("studio",false) || s.get("session_mode",false) {
      if !s.get("studio",false) && int(s["tab"])==4 { workspace.select_view(s,3) }
      if can_dock && int(s["tab"])==6 {
         s["inspector_open"]=true
         workspace.select_view(s,int(s.get("last_workspace",s.get("studio",false) ? 4 : 3)))
      }
   }
   s["lanes"]=[]
   if _window("transport",ox,oy,w,bar) {
      _bar(s,w,scale)
      gui.end_window()
   }
   if nav>0.0 {
      if _window("studioNav",ox,oy+bar+gap,w,nav) {
         ;; Tabs remain available during library browsing and when the
         ;; current page has scrolled. Clicking a different tab closes the
         ;; browser rather than leaving a hidden selection behind it.
         def int previous=int(s["tab"])
         _studio_nav(s,gui.remaining_w(),scale)
         if previous!=int(s["tab"]) && s.get("device_full",false) { s["devices"]=false }
         if previous!=int(s["tab"]) && guide.active(s) { guide.close(s) }
         if previous!=int(s["tab"]) && s.get("browse",false) { _browse(s) }
         gui.end_window()
      }
   } elif gui.window_visible("studioNav") { gui.show_window("studioNav",false) }
   _workspace_scroll(s)
   if guide.active(s) {
      for id in ["sequencer","library","instrument","studioStatus","deviceStrip","browser","detail"] {
         if gui.window_visible(id) { gui.show_window(id,false) }
      }
      mut str task=""
      if _window("studioFind",ox,oy+top,w,max(1.0,h-top)) {
         task=guide.draw(s,scale)
         gui.end_window()
      }
      if task!="" { _open_topic(s,task) }
      session.flush(s,gui.mouse_down())
      return
   }
   if gui.window_visible("studioFind") { gui.show_window("studioFind",false) }
   def show_devices=s.get("studio",false) && s.get("devices",false) && !s.get("browse",false) && int(s["tab"])!=6
   def f64 dock_h=(w>=660.0*scale ? 168.0 : 228.0)*scale
   def f64 min_body=(w<660.0*scale ? 402.0 : (int(s["tab"])==1 ? 330.0 : 268.0))*scale
   def bool full=show_devices && body<dock_h+min_body
   if full && !s.get("device_full",false) {
      piano.cancel(s)
      synth.release_workspace(s)
      s["synth_pointer_capture"]=false
      session.release_keys(s)
   }
   s["device_full"]=full
   if show_devices {
      def f64 dh=full ? body : dock_h
      if _window("deviceStrip",ox,oy+top+body-dh,w,dh) {
         _devices(s,scale,false)
         gui.end_window()
      }
      body=max(1.0,body-dh-gap)
   } elif gui.window_visible("deviceStrip") { gui.show_window("deviceStrip",false) }
   def side=!full && can_dock && _panel_open(s) && !s.get("browse",false) ? min(310.0*scale,w*0.27) : 0.0
   def main=max(1.0,w-side-(side>0.0 ? gap : 0.0))
   s["narrow"]=side<=0.0
   if full || s.get("browse",false) {
      for id in ["browser","detail"] { if gui.window_visible(id) { gui.show_window(id,false) } }
   }
   if full {
      if gui.window_visible("sequencer") { gui.show_window("sequencer",false) }
      if gui.window_visible("library") { gui.show_window("library",false) }
   } elif s.get("browse",false) {
      if gui.window_visible("sequencer") { gui.show_window("sequencer",false) }
      if _window("library",ox,oy+top,main,body) {
         gui.layout_row([72.0*scale,0.0],4.0*scale)
         if gui.button("back","Back",0.0,26.0*scale) { _browse(s) }
         gui.text_cell((s.get("browse_soundfont",false) ? "SoundFont for " : (s.get("add_zone",false) ? "Add zone to " : "Open project / import into "))+s["doc"]["tracks"][int(s["track"])]["name"])
         if s.get("browse",false) {
            def browser_state=s["browser"]
            def file=picker.draw(browser_state,0)
            if file!="" {
               if session.drop(s,{"paths":[file]},s["track"],s.get("add_zone",false)) {
                  _browse(s)
                  if _soundfont_file(file) { _soundfont_imported(s) }
               }
               else { browser_state["message"]=s["message"] }
            }
         }
         gui.end_window()
      }
   } else {
      if gui.window_visible("library") { gui.show_window("library",false) }
      ;; One page: the Arrangement keeps a docked editor for the selected
      ;; clip (notes), the track's devices, or the pattern generator.
      def bool detail=_detail_shown(s,body,scale) && !show_devices
      ;; Reserve enough space for the piano controls, a pitch row and velocity.
      ;; In shallow windows the Notes tab opens the full editor instead.
      def f64 min_detail=(int(s.get("detail_mode",0))==0 ? 276.0 : 210.0)*scale
      ;; Allow all six track headers above the dock at normal laptop sizes.
      def f64 target=int(s.get("detail_mode",0))==0 ? min(body*0.50,body-318.0*scale) : body*0.42
      def f64 detail_h=detail ? max(min_detail,min(target,420.0*scale)) : 0.0
      s["detail_room"]=body>=500.0*scale && !show_devices
      ;; Left browser: instruments, effects and chains to drag onto tracks.
      def bool room=s.get("studio",false) && int(s["tab"])==4 && !s.get("session_mode",false) && main>=900.0*scale
      s["browser_room"]=room
      def f64 lw=room && s.get("browser_open",true) ? min(194.0*scale,main*0.21) : 0.0
      if lw>0.0 {
         if _window("browser",ox,oy+top,lw,body) {
            browser.draw(s,scale)
            gui.end_window()
         }
      } elif gui.window_visible("browser") { gui.show_window("browser",false) }
      def f64 mx=ox+(lw>0.0 ? lw+gap : 0.0),mw=max(1.0,main-(lw>0.0 ? lw+gap : 0.0))
      if detail {
         if _window("detail",mx,oy+top+body-detail_h,mw,detail_h) {
            _detail(s,scale)
            gui.end_window()
         }
      } elif gui.window_visible("detail") { gui.show_window("detail",false) }
      if _window("sequencer",mx,oy+top,mw,body-(detail ? detail_h+gap : 0.0)) {
         if s.get("studio",false) {
            if int(s["tab"])==6 && gui.button("panelBack","Back to workspace",0.0,26.0*scale) {
               workspace.select_view(s,int(s.get("last_workspace",4)))
            }
         } elif s.get("session_mode",false) {
            def int tab=int(s["tab"])
            def int selected=_session_main_tab(tab)
            if selected==1 { s["note_workspace"]=tab }
            def list pages=can_dock ? ["Session","Notes","Instrument","Mixer"] : ["Session","Notes","Instrument","Mixer","Panel"]
            ;; At very narrow widths keep the four main views on one row.
            if main<390.0*scale && !can_dock {
               def int choice=gui.tab_strip("view",slice(pages,0,4),selected==4 ? -1 : selected)
               if choice>=0 && choice!=selected { _select_session_page(s,choice) }
               if int(s["tab"])==6 && gui.button("panelBack","Back to workspace") { workspace.select_view(s,int(s.get("last_workspace",3))) }
            } else {
               def int choice=gui.tab_strip("view",pages,selected)
               if choice>=0 && choice!=selected { _select_session_page(s,choice) }
            }
         } else {
            def pages=side>0.0 ? ["Steps","Piano","Tracker","Clips","Arrange","Mixer","Synth"] : ["Steps","Piano","Tracker","Clips","Arrange","Mixer","Sound","Synth"]
            def int tab=max(0,min(7,int(s["tab"])))
            def int main_tab=tab==6 && side>0.0 ? int(s.get("last_workspace",7)) : tab
            def int selected=side>0.0 ? (main_tab==7 ? 6 : min(5,main_tab)) : min(pages.len-1,tab)
            mut int choice=selected
            if main<432.0*scale {
               def int upper=gui.tab_strip("viewTop",slice(pages,0,4),selected<4 ? selected : -1)
               def int lower=gui.tab_strip("viewBottom",slice(pages,4,pages.len),selected>=4 && upper<0 ? selected-4 : -1)
               choice=lower>=0 ? lower+4 : (upper>=0 ? upper : selected)
            } else { choice=gui.tab_strip("view",pages,selected) }
            workspace.select_view(s,side>0.0 && choice==6 ? 7 : choice)
         }
         gui.spacing(1.0)
         if int(s["tab"])<=2 { _editor_context(s,scale) }
         if s["tab"]==2 { tracker.draw(s,scale) }
         elif s["tab"]==3 {
            if s.get("session_mode",false) { clips.session_view(s,scale) }
            else { clips.matrix(s,scale) }
         }
         elif s["tab"]==4 { _arrange(s,scale) }
         elif s["tab"]==5 { mixer.draw(s,scale) }
         elif s["tab"]==6 { _inspector(s) }
         elif s["tab"]==7 { synth.draw_workspace(s) }
         elif s["tab"]==8 {
            if actions.button("generateBack","back","Back","Return to previous workspace",96.0*scale,24.0*scale) {
               workspace.select_view(s,int(s.get("last_workspace",4)))
            } else { generate.draw(s,scale) }
         }
         elif s["tab"]==1 { piano.draw(s,scale) }
         else { _grid(s,scale,false) }
         gui.end_window()
      }
   }
   if side>0.0 {
      if _window("instrument",ox+w-side,oy+top,side,body) {
         _inspector(s)
         gui.end_window()
      }
   } elif gui.window_visible("instrument") { gui.show_window("instrument",false) }
   if footer>0.0 { _status(s,ox,oy+h-footer,w,footer,scale) }
   elif gui.window_visible("studioStatus") { gui.show_window("studioStatus",false) }
   if s["tab"]!=7 || s.get("browse",false) {
      synth.release_workspace(s)
      s["synth_pointer_capture"]=false
   }
   guide.restore(s)
   if s.get("guide_pending",false) {
      s["guide_pending"]=false
      guide.open(s)
   }
   session.flush(s,gui.mouse_down())
}
