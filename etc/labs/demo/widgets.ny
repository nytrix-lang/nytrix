#!/usr/bin/env ny

;; Keywords: ui gui toolkit widgets gallery example menus tables tree popup
;; Interactive toolkit showcase. Search and select examples; open View >
;; Classic gallery to explore the original docking, controls and asset demos.
;; The unified, expanded catalog lists every widget by category. Overview
;; shows compact live previews in one seamless scroll; full demos stay separate.
;; View > Internal tools opens MIDI/OSC and development diagnostics separately.
;;
;;   NY_WIDGETS_THEME=light|dark|NAME    gallery palette (F2 toggles at run time)
;;   NY_WIDGETS_THEME_FILE=path     load and watch a version 1 palette
;;   NY_WIDGETS_SCALE=1.5           UI scale (default .85; F3 / F4 step it)
;;   NY_WIDGETS_SCRIPT="3:move:60:20;4:down;5:up;9:key:258"
;;       frame:op[:a[:b]] steps fed to the GUI as synthetic input, so a
;;       capture can show a chosen state. Ops: move x y, down, up, rdown,
;;       key code, char code, rup, scroll x y.
;;   NY_WIDGETS_SIZE=700x900       initial window size
;;   NY_WIDGETS_MODE=showcase|classic  select the gallery (default showcase)
;;   NY_WIDGETS_EXAMPLE=everything|spinner|hotbox|plot3d|...  initial showcase example
;;   Legacy tab, layout, panel-state, picker and scripted captures select
;;   Classic unless NY_WIDGETS_MODE explicitly requests Showcase.
;;   NY_WIDGETS_TAB=0|1|2|3         Basics / Numbers / State / Color
;;   NY_WIDGETS_PICKER_MODE=triangle|square  initial live picker mode
;;   NY_WIDGETS_LAYOUT_MODE=browse|split    default dock preset (View menu)
;;   NY_WIDGETS_PANEL_STATE=empty|loading|error   state shown in the Assets panel
;;   NY_WIDGETS_LAYOUT=path         load the dock layout from this file at start
;;                                  and save it there on exit
;;   NY_WIDGETS_TILE=1              fixed tiled panels instead of the dockspace
;;   NY_WIDGETS_FRAMES=N            exit after N frames (0 = run until closed)
;;   NY_WIDGETS_SNAPSHOT=path.png   write the framebuffer on the last frame
;;   NY_WIDGETS_DUMP_DIR=directory  capture baseline showcase/classic pages
;;   NY_WIDGETS_DUMP_PAGES=inputs,motion,elm,colors-square,classic-scene
;;                                  optionally capture selected page IDs; all includes variants
;;   NY_WIDGETS_DUMP_FRAMES=N      minimum frames to settle each page (default 5)
;;                                  interactive variants may require more
;;   NY_WIDGETS_A11Y_TRACE=1         log widget identities and pixel bounds

use core
use core.common as common
use core.os (exit, file_read, file_write, msleep)
use core.os.fs as fs
use core.os.path as path
use core.str as str
use core.math (max, min)
use core.math.parse.data.json as json
use core.os.render.window.consts
use core.os.render as render
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.base.host.app as app
use core.os.render.viewer.apps.gallery as gallery
use core.os.render.window

mut START_W = 1120
mut START_H = 720
def env_size = str.split(common.env_trim("NY_WIDGETS_SIZE"), "x")
if env_size.len == 2 {
   def ew, eh = int(str.atof(to_str(env_size.get(0, "0")))), int(str.atof(to_str(env_size.get(1, "0"))))
   if ew >= 320 && eh >= 240 {
      START_W = ew
      START_H = eh
   }
}
render.apply_backend_env()
render.apply_backend_argv()
def win = render.init_window(START_W, START_H, "Nytrix Widgets", consts.WINDOW_CENTER | consts.WINDOW_FOCUS_ON_SHOW, false, true, 1)
if !win { panic("window init failed") }
window.set_exit_key(win, consts.KEY_NULL)

gui.reset_state()
gui.set_enabled(true)
gui.set_dense(true)
_=gui.set_theme(gallery.preferred_theme())
def tiled = common.env_trim("NY_WIDGETS_TILE") == "1"
def layout_path = common.env_trim("NY_WIDGETS_LAYOUT")
def initial_tab=int(str.atof(common.env_trim("NY_WIDGETS_TAB")))
def requested_mode=common.env_trim("NY_WIDGETS_MODE")
def classic_override=tiled || layout_path.len>0 || common.env_trim("NY_WIDGETS_TAB").len>0 ||
   common.env_trim("NY_WIDGETS_LAYOUT_MODE").len>0 || common.env_trim("NY_WIDGETS_PICKER_MODE").len>0 ||
   common.env_trim("NY_WIDGETS_PANEL_STATE").len>0 || common.env_trim("NY_WIDGETS_SCRIPT").len>0
def mode=requested_mode=="classic" || (requested_mode!="showcase" && classic_override) ? "classic" : "showcase"
def state=gallery.create(tiled,initial_tab,common.env_trim("NY_WIDGETS_PANEL_STATE"),
   common.env_trim("NY_WIDGETS_LAYOUT_MODE"),common.env_trim("NY_WIDGETS_PICKER_MODE"),mode,common.env_trim("NY_WIDGETS_EXAMPLE"))
state["theme_path"]=common.env_trim("NY_WIDGETS_THEME_FILE")
if state.get("theme_path","").len>0 && !gui.load_theme_file(state.get("theme_path")) { panic("Could not load gallery theme file") }
if !tiled && layout_path.len>0 {
   def saved=file_read(layout_path)
   if is_ok(saved) && gui.dock_layout_load("main",str.strip(to_str(unwrap(saved)))) {
      state["layout_ready"]=true
      state["auto_layout"]=false
   }
}
def frame_limit = common.env_int_clamped("NY_WIDGETS_FRAMES",0,0,1000000)
def snapshot_path = common.env_trim("NY_WIDGETS_SNAPSHOT")
def a11y_trace=common.env_trim("NY_WIDGETS_A11Y_TRACE")=="1"
def dump_dir=common.env_trim("NY_WIDGETS_DUMP_DIR")
fn _dump_selection(str directory) list {
   if directory=="" { return [] }
   def available=gallery.capture_pages()
   def requested=common.env_trim("NY_WIDGETS_DUMP_PAGES")
   if requested=="" { return gallery.capture_pages(false) }
   if requested=="all" { return available }
   mut selected=[]
   for token in str.split(requested,",") {
      def id=str.strip(to_str(token))
      if id=="" { continue }
      if !available.contains(id) { panic("Unknown Widgets capture page: "+id) }
      if !selected.contains(id) { selected=selected.append(id) }
   }
   if selected.len==0 { panic("Choose at least one Widgets capture page") }
   selected
}
def dump_pages=_dump_selection(dump_dir)
def dump_frames=common.env_int_clamped("NY_WIDGETS_DUMP_FRAMES",5,2,120)
mut dump_page=0
mut dump_tick=0
if dump_pages.len>0 {
   if layout_path!="" || tiled { panic("Page dump requires the normal gallery, without a saved layout or fixed tiles") }
   if !fs.is_dir(dump_dir) && !is_ok(fs.make_dir(dump_dir)) { panic("Cannot create gallery dump directory") }
   assert(gallery.select_capture_page(state,to_str(dump_pages[0])),"select first gallery page")
}

;; Script input shares the same shortcut routing as window events.
def script = str.split(common.env_trim("NY_WIDGETS_SCRIPT"), ";")
mut script_x, script_y = 0.0, 0.0
mut script_has_pos = false
fn deliver(dict st,int typ,dict data) {
   if gallery.route_event(st,typ,data) { return }
   _=gui.feed_event(typ,data)
   gallery.event(st,typ,data)
}

fn run_script(dict st,int frame) {
   for step in script {
      def parts=str.split(to_str(step),":")
      if parts.len<2 || int(str.atof(to_str(parts[0])))!=frame { continue }
      def op=to_str(parts[1])
      def a=float(str.atof(to_str(parts.get(2,"0"))))
      def b=float(str.atof(to_str(parts.get(3,"0"))))
      if op=="move" {
         script_x,script_y=a,b
         script_has_pos=true
         deliver(st,EVENT_MOUSE_POS_CHANGED,{"x":a,"y":b})
      } elif op=="down" || op=="rdown" {
         deliver(st,EVENT_MOUSE_BUTTON_PRESSED,{"button":op=="down" ? 0 : 1,"x":script_x,"y":script_y})
      } elif op=="up" || op=="rup" {
         deliver(st,EVENT_MOUSE_BUTTON_RELEASED,{"button":op=="up" ? 0 : 1,"x":script_x,"y":script_y})
      } elif op=="key" {
         if !gallery.key_event(st,int(a)) { deliver(st,EVENT_KEY_PRESSED,{"key":int(a),"mod":0}) }
      } elif op=="char" { deliver(st,EVENT_KEY_CHAR,{"char":int(a)}) }
      elif op=="scroll" { deliver(st,EVENT_MOUSE_SCROLL,{"dx":a,"dy":b,"x":script_x,"y":script_y}) }
   }
   ;; Maintain the replay pointer without counting a new movement event.
   if script_has_pos { _=gui.feed_event(EVENT_MOUSE_POS_CHANGED,{"x":script_x,"y":script_y}) }
}

mut frame=0
mut failures=0
mut failed=false
mut completed=false
while !render.window_should_close(win) {
   if completed {
      gallery.frame(state,render.get_frame_time())
      completed=false
   }
   mut e=window.check_event(win)
   while !is_nil(e) && !(is_int(e) && int(e)==0) {
      def typ=window.event_type(e)
      def data=window.event_data(e)
      if typ==EVENT_KEY_PRESSED && gallery.key_event(state,int(data.get("key",0))) { }
      elif !script_has_pos || (typ!=EVENT_MOUSE_POS_CHANGED && typ!=EVENT_MOUSE_BUTTON_PRESSED && typ!=EVENT_MOUSE_BUTTON_RELEASED) {
         deliver(state,typ,data)
      }
      e=window.check_event(win)
   }
   run_script(state,frame)
   def fb=render.framebuffer_size_f64(START_W,START_H)
   def sw=max(1.0,float(fb.get(0,START_W)))
   def sh=max(1.0,float(fb.get(1,START_H)))
   gui.set_headless_input(script_has_pos)
   def dpi=app.app_dpi_scale_from_env_or_metrics(window.get_window_content_scale(win).get(0,1.0),sh)
   def draw_scale=app.app_effective_scale(dpi,float(state.get("zoom",0.85)))
   def body=gallery.configure_fonts(state,draw_scale)
   if script_has_pos { gui.prepare_input(0,sw,sh) }
   else { gui.prepare_input(win,sw,sh) }
   if !render.begin_frame_clear(gui.theme_color("bg_canvas")) {
      failures+=1
      if failures>=180 { failed=true break }
      msleep(32)
      continue
   }
   render.set_ortho_2d(0.0,sw,sh,0.0)
   gui.begin_frame(0,body,sw,sh)
   gallery.draw(state,win,sw,sh)
   gui.end_frame()
   def dumping=dump_pages.len>0
   def ready=dumping && gallery.capture_ready(state)
   def dump_now=ready && dump_tick+1>=dump_frames
   def last=dumping ? dump_now && dump_page+1>=dump_pages.len : frame_limit>0 && frame+1>=frame_limit
   def capture_path=dump_now ? path.join(dump_dir,to_str(dump_pages[dump_page])+".png") : !dumping && last ? snapshot_path : ""
   ;; Native Vulkan readback is produced by presenting the requested frame.
   ;; Reading before end_frame silently failed in the old gallery.
   if capture_path.len>0 { _=render.request_frame_capture() }
   if render.end_frame() {
      completed=true
      failures=0
      if capture_path.len>0 {
         if !render.snapshot(capture_path) { failed=true }
         else {
            if dumping {
               print("WIDGETS_CAPTURE "+to_str(dump_pages[dump_page])+" "+capture_path)
               _=file_write(path.join(dump_dir,to_str(dump_pages[dump_page])+".json"),json.json_encode(gui.accessibility_tree()))
            }
         }
      }
   }
   else {
      failures+=1
      if capture_path.len>0 { failed=true }
      if failures>=180 { failed=true break }
      msleep(32)
   }
   if frame%10==0 || last {
      if common.env_truthy("NY_WIDGETS_FRAME_STATS") {
         def fs=render.renderer_frame_stats()
         print("WIDGETS_RENDER frame="+to_str(frame)+" draws="+to_str(fs.get("draws",0))+" dynamic="+to_str(fs.get("dynamic_draws",0))+" flushes="+to_str(fs.get("flushes",0))+" pipe_binds="+to_str(fs.get("pipeline_binds",0))+" flush_ms="+to_str(fs.get("flush_ms",0.0))+" syncpc_ms="+to_str(fs.get("syncpc_ms",0.0))+" verts="+to_str(fs.get("submitted_vertices",0))+" text_calls="+to_str(fs.get("prim_text_calls",0))+" text_glyphs="+to_str(fs.get("prim_text_glyphs",0))+" rect_quads="+to_str(fs.get("prim_rect_quads",0)))
      }
      print("WIDGETS_DOCK "+gallery.layout_snapshot(state))
      print("WIDGETS_STATE frame="+to_str(frame)+" popup="+to_str(gui.any_popup_open())+" hot="+gui.hovered_id()+" focus="+gui.focused_id()+" theme="+gui.theme()+" size="+to_str(int(sw))+"x"+to_str(int(sh))+" scale="+to_str(gui.scale())+" mode="+to_str(state.get("mode")))
      if to_str(state.get("mode"))=="showcase" { print("WIDGETS_EXAMPLE "+to_str(state.get("showcase",{}).get("selected",""))) }
      if a11y_trace { print("WIDGETS_A11Y "+json.json_encode(gui.accessibility_tree())) }
   }
   frame+=1
   if last { break }
   if dumping {
      dump_tick+=1
      if dump_now {
         dump_page+=1
         dump_tick=0
         assert(gallery.select_capture_page(state,to_str(dump_pages[dump_page])),"select next gallery page")
      }
   }
}
if !tiled && layout_path.len>0 {
   def saved=gallery.layout_snapshot(state)
   if saved.len>0 { _=file_write(layout_path,saved+"\n") }
}
_=gallery.release_fonts(state)
render.close_window()
exit(failed ? 1 : 0)
