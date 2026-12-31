;; A single asset view backed by the same preview controller as Manager.
;; The docked Engine hosts it in the scene viewport, not a second inspector.
;; It never replaces, loads or owns the active engine scene.
module core.os.render.viewer.engine.editor.preview.assets(request,follow,current_file,result,texture_id,active,prepare,draw,dismiss,busy,close)
use core
use core.os (ticks)
use core.os.render.viewer.apps.files.preview.thumbnails as thumbnails
use core.math (min,max,clamp)
use core.os.path as path
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.files.preview.panel as panel

mut dict _host={}
mut bool _raise=false
mut bool _open=false
def ID="studio_asset_preview"

fn active() bool {
   _open
}

fn busy() bool { _host.len>0 && panel.busy(_host) }

fn current_file() str {
   if !_open || !bool(_host.get("preview",{}).get("active",false)) { return "" }
   to_str(_host.get("preview").get("file",""))
}

fn result() dict {
   if !_open { return {} }
   def dict p=_host.get("preview",{})
   def dict item=p.get("result",{})
   item
}

fn texture_id() int {
   def dict p=_host.get("preview",{})
   int(p.get("texture",-1))
}

fn request(str file,any win) bool {
   if file=="" { return false }
   if _host.len==0 { _host=panel.create() }
   _host["win"]=win
   if current_file()!=file { panel.request(_host,file) }
   _open=true
   _raise=true
   _=gui.window_closed(ID)
   gui.show_window(ID,true)
   true
}

fn follow(str file,any win) bool {
   "While previewing, follow the browser selection without restarting an unchanged decode."
   if !active() { return false }
   if file=="" {
      if current_file()=="" { return false }
      panel.cancel(_host)
      return true
   }
   if current_file()==file { return false }
   _host["win"]=win
   panel.request(_host,file)
   ;; Keep keyboard focus on the browser while its selection is traversed.
   true
}

fn dismiss() bool {
   if !active() { return false }
   panel.cancel(_host)
   _open=false
   _raise=false
   gui.show_window(ID,false)
   true
}

fn prepare(bool shell,bool visible=true) {
   if _host.len==0 { return }
   if !shell { _=dismiss() }
   def showing=shell && visible && active()
   panel.prepare(_host,showing)
   if showing && current_file()!="" && ticks()>=int(_host.get("check",0)) {
      _host["check"]=ticks()+1000000000
      def p=_host.get("preview")
      if !p.get("thread",0) && thumbnails.changed(p.get("watched",{})) {
         panel.request(_host,current_file(),bool(p.get("raw",false)),int(p.get("offset",0)))
      }
   }
}

fn draw(f64 sw,f64 sh,list viewport,int font,bool embedded=false) bool {
   if !active() { return false }
   if !gui.window_visible(ID) || gui.window_closed(ID) { _=dismiss() return false }
   def z=gui.scale()
   def margin=8.0*z
   def area=viewport.len==4 ? viewport : [0.0,0.0,sw,sh]
   def docked=embedded && float(area[2])>=80.0*z && float(area[3])>=72.0*z
   def width=docked ? float(area[2]) : max(1.0,min(600.0*z,sw-2.0*margin))
   def height=docked ? float(area[3]) : max(1.0,min(520.0*z,sh-2.0*margin))
   def x=docked ? float(area[0]) : clamp(float(area[0])+(float(area[2])-width)*0.5,margin,max(margin,sw-width-margin))
   def y=docked ? float(area[1]) : clamp(float(area[1])+(float(area[3])-height)*0.5,margin,max(margin,sh-height-margin))
   def opts={"pinned":docked,"titlebar":!docked,"closable":!docked,"movable":!docked,
      "resizable":!docked,"scrollable":false,"collapsible":false}
   ;; Pinned geometry is authoritative. When switching layouts, the floating
   ;; fallback is freshly fitted instead of reusing a viewport-sized window.
   if docked || bool(_host.get("embedded",false))!=docked {
      gui.apply_window_rect(ID,[x,y,width,height])
   } elif gui.window_rect(ID)[2]>sw || gui.window_rect(ID)[3]>sh {
      gui.apply_window_rect(ID,[x,y,width,height])
   }
   _host["embedded"]=docked
   _host["body"]=font
   mut bool back=false
   if gui.begin_window(ID,"Asset preview",x,y,width,height,opts) {
      if _raise { _=gui.focus_window(ID) _raise=false }
      def file=current_file()
      def name=file=="" ? "Asset preview" : path.basename(file)
      def item=result()
      def kind=to_str(item.get("kind",""))
      def summary=kind=="Image" && int(item.get("width",0))>0 ?
      to_str(int(item.get("width",0)))+"×"+to_str(int(item.get("height",0))) : kind
      def label=summary!="" ? name+"  ·  "+summary : name
      def back_w=max(112.0*z,gui.menu_label_width("Back to scene")+8.0*z)
      def avail=gui.remaining_w()
      def hint_w=gui.menu_label_width("Esc")+10.0*z
      def three_col=avail>=back_w+180.0*z+hint_w
      def two_col=avail>=back_w+96.0*z
      if three_col { gui.layout_row([back_w,0.0,hint_w],6.0*z) }
      elif two_col { gui.layout_row([back_w,0.0],6.0*z) }
      back=gui.button("return_scene",two_col || three_col ? "Back to scene" : "Back",two_col || three_col ? back_w : 0.0,24.0*z)
      gui.tooltip("Return to the unchanged scene (Esc)")
      if !two_col && !three_col && gui.remaining_w()>=120.0*z { gui.same_line(8.0*z) }
      gui.text_colored(two_col || three_col ? label : name,"text")
      gui.tooltip(file)
      if three_col { gui.text_colored("Esc","text_dim") }
      gui.separator()
      if !back {
         if file=="" {
            gui.spacing(4.0*z)
            gui.text_colored("No asset selected","text")
            gui.spacing(1.0*z)
            gui.text_colored("Choose a file in Assets to preview it here.","text_dim")
         } else { panel.draw(_host,"asset") }
      }
   }
   gui.end_window()
   if back { _=dismiss() return false }
   if gui.window_closed(ID) || !gui.window_visible(ID) { _=dismiss() return false }
   true
}

fn close() {
   if _host.len>0 { panel.close(_host) }
   _host={}
   _raise=false
   _open=false
   gui.show_window(ID,false)
}
