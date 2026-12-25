;; The pause menu of the practice game: Esc (or the pad's Start) in play.
;; Play holds still while it is open, as with the controls guide. Up and
;; Down choose, Left and Right change a setting, Enter or Space runs an
;; item, Esc resumes. The runtime owns the values; this module lays out the
;; list, turns keys into actions and keeps the options file
;; (<config>/nytrix/museum-options.txt; NY_SAVE=0 or NY_OPTIONS_FILE as for
;; the save game).
module core.os.render.viewer.engine.ui.pausemenu(is_open,open,close,press,pad_waiting,press_pad,draw,load,store,ITEMS)
use core
use core.common as cmn
use core.os (file_read,file_write)
use core.os.fs as fs
use core.os.path as path
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.window.consts as key
use core.os.render.viewer.engine.ui.bindings as bindings

mut bool visible=false
mut int pick=0

;; Page 1 lists the key bindings; `waiting` takes the next key for one.
mut int page=0
mut int bpick=0
mut bool waiting=false

;; [label, kind] where kind is "run" or the option key.
mut list ITEMS=[]

fn _items() list {
   if ITEMS.len==0 {
      ITEMS=[["Resume","run"],["Return to checkpoint","run"],["Controls","run"],["Key bindings","run"],
         ["Look speed","look"],["Field of view","fov"],["Volume","volume"],["Rumble","rumble"],
         ["Invert pad look","invert"],["Frame-rate counter","fps"],["Reset progress","run"]]
   }
   ITEMS
}

fn is_open() bool { visible }

fn open() { visible=true pick=0 page=0 waiting=false }

fn close() { visible=false page=0 waiting=false }

fn press(int code) list {
   "A key while open: [action, option key, step]. Actions: resume, checkpoint, controls, reset, adjust, or empty."
   def list items=_items()
   if page==1 { return _press_bindings(code) }
   if code==key.KEY_ESCAPE { visible=false return ["resume","",0.0] }
   if code==key.KEY_UP || code==key.KEY_W { pick=(pick+items.len-1)%items.len return ["","",0.0] }
   if code==key.KEY_DOWN || code==key.KEY_S || code==key.KEY_TAB { pick=(pick+1)%items.len return ["","",0.0] }
   def str kind=to_str(items[pick][1])
   if code==key.KEY_LEFT || code==key.KEY_A { if kind!="run" { return ["adjust",kind,-1.0] } return ["","",0.0] }
   if code==key.KEY_RIGHT || code==key.KEY_D { if kind!="run" { return ["adjust",kind,1.0] } return ["","",0.0] }
   if code==key.KEY_ENTER || code==key.KEY_SPACE || code==key.KEY_KP_ENTER {
      if kind!="run" { return ["adjust",kind,1.0] }
      if pick==0 { visible=false return ["resume","",0.0] }
      if pick==1 { visible=false return ["checkpoint","",0.0] }
      if pick==2 { visible=false return ["controls","",0.0] }
      if pick==3 { page=1 bpick=0 waiting=false return ["","",0.0] }
      return ["reset","",0.0]
   }
   ["","",0.0]
}

;; Rows: every key action, the pad's play buttons, then "Reset to
;; defaults" and "Back". A pad row waits for a pad button (press_pad); a
;; key there does nothing but Esc, which cancels.
fn _pad_row(int i) bool { i>=bindings.action_count() && i<bindings.action_count()+bindings.pad_count() }

fn pad_waiting() bool { visible && page==1 && waiting && _pad_row(bpick) }

fn press_pad(int button) list {
   "A pad button while a pad row waits: [\"padbind\", pad action, button]."
   if !pad_waiting() { return ["","",0.0] }
   if !bindings.pad_remappable(button) { return ["","",0.0] }
   waiting=false
   ["padbind",to_str(bpick-bindings.action_count()),float(button)]
}

fn _press_bindings(int code) list {
   def int keys=bindings.action_count(),pads=bindings.pad_count()
   def int rows=keys+pads+2
   if waiting {
      if _pad_row(bpick) {
         if code==key.KEY_ESCAPE { waiting=false }
         return ["","",0.0]
      }
      waiting=false
      if code==key.KEY_ESCAPE { return ["","",0.0] }
      return ["bind",to_str(bpick),float(code)]
   }
   if code==key.KEY_ESCAPE || code==key.KEY_BACKSPACE { page=0 return ["","",0.0] }
   if code==key.KEY_UP { bpick=(bpick+rows-1)%rows return ["","",0.0] }
   if code==key.KEY_DOWN || code==key.KEY_TAB { bpick=(bpick+1)%rows return ["","",0.0] }
   if code==key.KEY_ENTER || code==key.KEY_KP_ENTER || code==key.KEY_SPACE {
      if bpick<keys+pads { waiting=true return ["","",0.0] }
      if bpick==keys+pads { return ["unbind","",0.0] }
      page=0
   }
   ["","",0.0]
}

fn _draw_bindings(any font,any title,f64 width,f64 height) {
   def int ink=gui.theme_color_u32("text"),dim=gui.theme_color_u32("text_dim"),accent=gui.theme_color_u32("accent")
   def int keys=bindings.action_count(),pads=bindings.pad_count()
   def int rows=keys+pads+2
   def f64 text=gfx.font_line_height(int(font)),u=text/18.0
   def f64 row=low(text+10.0,(height-130.0*u)/float(rows))
   def f64 w=low(460.0*u,width-32.0),h=low(96.0*u+row*float(rows)+40.0*u,height-24.0)
   def f64 x=(width-w)*0.5,y=(height-h)*0.5
   gfx.draw_rect(0.0,0.0,width,height,gui.theme_color_u32("bg_canvas",0.62))
   gfx.draw_rect_rounded_sdf(x-1.0,y-1.0,w+2.0,h+2.0,10.0*u,gui.theme_color_u32("border"))
   gfx.draw_rect_rounded_sdf(x,y,w,h,10.0*u,gui.theme_color_u32("popup",1.0))
   _=gfx.draw_text_runs_flat_colors(int(title),["Key bindings",x+20.0*u,y+13.0*u,ink])
   mut list runs=[]
   for i in range(rows) {
      def f64 py=y+64.0*u+float(i)*row
      if i==bpick { gfx.draw_rect_rounded_sdf(x+12.0*u,py-3.0,w-24.0*u,row-2.0,6.0*u,gui.theme_color_u32("surface_active")) }
      mut str l=i==keys+pads ? "Reset to defaults" : "Back"
      if i<keys { l=bindings.action_label(i) } elif i<keys+pads { l=to_str(bindings.PAD_ACTIONS[i-keys][0]) }
      runs=runs.append(l).append(x+24.0*u).append(py+2.0).append(i==bpick ? accent : ink)
      if i<keys+pads {
         mut str v=""
         if i<keys { v=i==bpick && waiting ? "Press a key" : bindings.key_label(bindings.physical(int(bindings.ACTIONS[i][1]))) }
         else { v=i==bpick && waiting ? "Press a pad button" : bindings.pad_label(bindings.pad_physical(bindings.pad_button(i-keys))) }
         runs=runs.append(v).append(x+w-24.0*u-float(gfx.measure_text_fast(font,v)[0])).append(py+2.0).append(i==bpick ? accent : dim)
      }
   }
   def str foot=waiting ? "Esc  cancel" : "Enter  rebind    Esc  back"
   runs=runs.append(foot).append(x+20.0*u).append(y+h-30.0*u).append(dim)
   _=gfx.draw_text_runs_flat_colors(int(font),runs)
}

fn _shown(str kind,dict values) str {
   if kind=="look" { return to_str(int(float(values.get("look",1.0))*100.0+0.5))+"%" }
   if kind=="fov" { return to_str(int(float(values.get("fov",75.0))+0.5))+" deg" }
   if kind=="volume" { return to_str(int(float(values.get("volume",0.65))*100.0+0.5))+"%" }
   if kind=="rumble" { return to_str(int(float(values.get("rumble",1.0))*100.0+0.5))+"%" }
   if kind=="invert" || kind=="fps" { return values.get(kind,false) ? "On" : "Off" }
   ""
}

fn draw(any font,any title,f64 width,f64 height,dict values) {
   "The dimmed screen and the menu card, the chosen row lit."
   if !visible || width<160.0 || height<140.0 { return }
   if page==1 { _draw_bindings(font,title,width,height) return }
   def list items=_items()
   def int ink=gui.theme_color_u32("text"),dim=gui.theme_color_u32("text_dim"),accent=gui.theme_color_u32("accent")
   def f64 text=gfx.font_line_height(int(font)),row=text+14.0,u=text/18.0
   def f64 w=low(460.0*u,width-32.0),h=low(96.0*u+row*float(items.len)+40.0*u,height-24.0)
   def f64 x=(width-w)*0.5,y=(height-h)*0.5
   gfx.draw_rect(0.0,0.0,width,height,gui.theme_color_u32("bg_canvas",0.62))
   gfx.draw_rect_rounded_sdf(x-1.0,y-1.0,w+2.0,h+2.0,10.0*u,gui.theme_color_u32("border"))
   gfx.draw_rect_rounded_sdf(x,y,w,h,10.0*u,gui.theme_color_u32("popup",1.0))
   _=gfx.draw_text_runs_flat_colors(int(title),["Paused",x+20.0*u,y+13.0*u,ink])
   mut list runs=[]
   for i in range(items.len) {
      def f64 py=y+64.0*u+float(i)*row
      if i==pick { gfx.draw_rect_rounded_sdf(x+12.0*u,py-3.0,w-24.0*u,row-2.0,6.0*u,gui.theme_color_u32("surface_active")) }
      def str kind=to_str(items[i][1])
      runs=runs.append(to_str(items[i][0])).append(x+24.0*u).append(py+4.0).append(i==pick ? accent : ink)
      if kind!="run" {
         def str v=_shown(kind,values)
         def str shown=i==pick ? "<  "+v+"  >" : v
         runs=runs.append(shown).append(x+w-24.0*u-float(gfx.measure_text_fast(font,shown)[0])).append(py+4.0).append(i==pick ? accent : dim)
      }
   }
   runs=runs.append(w>420.0*u ? "Up / Down  choose    Left / Right  change    Esc  resume" : "Esc  resume").append(x+20.0*u).append(y+h-30.0*u).append(dim)
   _=gfx.draw_text_runs_flat_colors(int(font),runs)
}

fn low(f64 a,f64 b) f64 { a<b ? a : b }

fn _file() str {
   if cmn.env_trim("NY_SAVE")=="0" { return "" }
   def str forced=cmn.env_trim("NY_OPTIONS_FILE")
   if forced!="" { return forced }
   path.config_dir()+"/nytrix/museum-options.txt"
}

fn load() dict {
   "Saved options as a dict (empty when none)."
   mut dict out={}
   def str at=_file()
   if at=="" { return out }
   mut str text=""
   match file_read(at) {
      ok(data) -> { text=to_str(data) }
      err(_) -> { return out }
   }
   for line in str.split(text,"\n") {
      def str l=str.strip(to_str(line))
      def int eq=str.find(l,"=")
      if eq<=0 { continue }
      def str k=l[0:eq],v=l[eq+1:l.len]
      if k=="bind" { bindings.option_line(v) }
      if k=="padbind" { bindings.pad_option_line(v) }
      elif k=="invert" || k=="fps" { out[k]=v=="1" } else { out[k]=str.atof(v) }
   }
   out
}

fn _ensure_dir(str dir) bool {
   if fs.is_dir(dir) { return true }
   def parent=path.dirname(dir)
   if parent==dir || !_ensure_dir(parent) { return false }
   _=fs.make_dir(dir)
   fs.is_dir(dir)
}

fn store(dict values) bool {
   "Write the options."
   def str at=_file()
   if at=="" || !_ensure_dir(path.dirname(at)) { return false }
   mut str t=""
   for k in ["look","fov","volume","rumble"] { t=t+to_str(k)+"="+to_str(float(values.get(to_str(k),0.0)))+"\n" }
   for k in ["invert","fps"] { t=t+to_str(k)+"="+(values.get(to_str(k),false) ? "1" : "0")+"\n" }
   t=t+bindings.option_lines()
   match file_write(at,t) {
      ok(_) -> true
      err(_) -> false
   }
}
