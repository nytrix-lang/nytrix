;; The pause menu of the practice game: Esc (or the pad's Start) in play.
;; Play holds still while it is open, as with the controls guide. Up and
;; Down choose, Left and Right change a setting, Enter or Space runs an
;; item, Esc resumes. Options opens a tabbed page (Display, Graphics,
;; Controls, Audio, Gameplay; Q/E, Page Up/Down, Tab or LB/RB switch tabs)
;; whose rows change live settings through engine/ui/options. This module
;; lays out the pages, turns keys into actions and keeps the options file
;; (<config>/nytrix/museum-options.txt; NY_SAVE=0 or NY_OPTIONS_FILE as for
;; the save game). Items carry an id, so actions never depend on row
;; numbers. Opening fades the card in and resuming fades it out
;; (Menu animation option, NY_UI_MOTION=0); the footer names pad buttons
;; once the pad drives the menu.
module core.os.render.viewer.engine.ui.pausemenu(is_open,open,close,press,pointer,cancel_pointer,menu_layout,capturing,pad_waiting,press_pad,draw,load,parse_options,store,ITEMS,
   fading,animating,use_pad,item_id,set_quit,page_id,option_id,current_tab,set_tab)
use core
use core.common as cmn
use core.os (file_read)
use core.os.render.viewer.shared.sessionfile as sessionfile
use core.os.path as path
use core.str as str
use core.os.render as gfx
use core.os.render.viewer.toolkit.gui as gui
use core.os.render.window.consts as key
use core.os.render.viewer.engine.ui.bindings as bindings
use core.os.render.viewer.engine.ui.options as options

mut bool visible=false
mut int pick=0

;; Pages: 0 the main list, 1 key bindings (`waiting` takes the next key
;; for one), 2 a confirmation, 3 options.
mut int page=0
mut int bpick=0
mut bool waiting=false
mut int first=0
mut int capacity=1
mut int armed= -1
mut int direction=0
mut int confirmation=0
mut int previous_page=0
mut int bindings_back=0
mut int tab=0
mut int opick=0
mut int armed_tab= -1
;; What the confirmation page asks: "reset", "unbind", "quit" or "defaults".
mut str asking=""
mut bool pad_hints=false
mut bool quittable=false
mut int opened_ns=0
mut int closed_ns=0
def int _FADE_IN_NS=140000000
def int _FADE_OUT_NS=100000000

fn _motion() bool { options.ui_motion() }

fn _page(int next) {
   page=next first=0 waiting=false armed= -1 armed_tab= -1
}

fn _confirm(str what) {
   previous_page=page
   confirmation=0
   asking=what
   _page(2)
}

fn _hide(bool fade=true) {
   if !visible { _page(0) return }
   if fade && _motion() { closed_ns=ticks() } else { closed_ns=0 }
   visible=false
   _page(0)
}

fn fading() bool {
   "The card is still fading out after a resume."
   !visible && closed_ns>0 && ticks()-closed_ns<_FADE_OUT_NS
}

fn animating() bool {
   "True while the open or close fade runs (keep presenting frames)."
   if !_motion() { return false }
   visible ? ticks()-opened_ns<_FADE_IN_NS : fading()
}

fn _fade() f64 {
   if !_motion() { return visible ? 1.0 : 0.0 }
   if visible {
      def f64 t=float(ticks()-opened_ns)/float(_FADE_IN_NS)
      if t>=1.0 { return 1.0 }
      def f64 u=1.0-(t<0.0 ? 0.0 : t)
      return 1.0-u*u*u
   }
   if closed_ns<=0 { return 0.0 }
   def f64 t=float(ticks()-closed_ns)/float(_FADE_OUT_NS)
   t>=1.0 ? 0.0 : 1.0-t
}

fn use_pad(bool on) {
   "The pad (true) or keys and mouse (false) drove the menu last; the footer follows."
   pad_hints=on
}

fn set_quit(bool on) {
   "Offer \"Quit to desktop\" (standalone play; hosted play returns to code)."
   if quittable!=on { quittable=on ITEMS=[] }
}

fn capturing() bool { visible && page==1 && waiting }

fn page_id() int { "0 main, 1 key bindings, 2 confirmation, 3 options." page }

fn current_tab() int { tab }

fn set_tab(int t) {
   "Show an options tab (wraps)."
   def int n=options.TABS.len
   tab=(t%n+n)%n opick=0 first=0 armed= -1
}

;; Options rows: the tab's settings, then Reset to defaults and Back.
fn _opt_rows() list { options.tab_rows(tab).append("defaults").append("back") }

fn option_id(int i) str {
   "The id of row i on the options page (\"\" out of range)."
   def list rows=_opt_rows()
   i>=0 && i<rows.len ? to_str(rows[i]) : ""
}

fn _rows() int {
   if page==2 { return 2 }
   if page==1 { return bindings.action_count()+bindings.pad_count()+2 }
   if page==3 { return _opt_rows().len }
   _items().len
}

fn _selected() int { page==2 ? confirmation : (page==1 ? bpick : (page==3 ? opick : pick)) }

fn _select(int i) {
   if page==2 { confirmation=i }
   elif page==1 { bpick=i }
   elif page==3 { opick=i }
   else { pick=i }
}

fn _reveal(int rows) {
   def int i=_selected()
   if i<first { first=i }
   if i>=first+capacity { first=i-capacity+1 }
   if first+capacity>rows { first=rows-capacity }
   if first<0 { first=0 }
}

;; [label, kind, id, group, shortcut]: every main row runs; a divider
;; separates groups.
mut list ITEMS=[]
mut bool hosted=false

fn _items() list {
   if ITEMS.len==0 {
      ITEMS=[["Resume","run","resume",0,"Esc"],["Return to checkpoint","run","checkpoint",0,""],["Travel (lab / terrain)","run","travel",0,""],
         ["Options","run","options",1,""],["Controls","run","controls",1,""],
         ["Scene tools","run","studio",3,"F1"]]
      if hosted { ITEMS=ITEMS.append(["Return to code","run","code",3,"Ctrl+Shift+G"]) }
      ITEMS=ITEMS.append(["Reset progress","run","reset",4,""])
      if quittable && !hosted { ITEMS=ITEMS.append(["Quit to desktop","run","quit",4,""]) }
   }
   ITEMS
}

fn item_id(int i) str {
   "The id of row i on the main page (\"\" out of range)."
   def list items=_items()
   i>=0 && i<items.len ? to_str(items[i][2]) : ""
}

fn _row_of(str id) int {
   def list items=_items()
   for i in range(items.len) { if to_str(items[i][2])==id { return i } }
   0
}

fn _danger(int i) bool {
   if page==2 { return i==1 }
   page==0 && (item_id(i)=="reset" || item_id(i)=="quit")
}

fn _divider(int i) bool {
   "A group starts at row i (main page), at the bindings' pad and footer rows, or at the options' footer."
   if i<=0 { return false }
   if page==0 { def list items=_items() return int(items[i][3])!=int(items[i-1][3]) }
   if page==1 { return i==bindings.action_count() || i==bindings.action_count()+bindings.pad_count() }
   if page==3 { return i==_opt_rows().len-2 }
   false
}

fn is_open() bool { visible }

fn open(bool in_editor=false) {
   if hosted!=in_editor { hosted=in_editor ITEMS=[] }
   if !visible { opened_ns=fading() ? ticks()-int(_fade()*float(_FADE_IN_NS)) : ticks() }
   closed_ns=0
   visible=true pick=0 bpick=0 opick=0 _page(0)
}

fn close(bool fade=false) { _hide(fade) }

fn _nothing() list { ["","",0.0] }

fn press(int code) list {
   "A key while open: [action, option id, step]. Actions: resume, checkpoint, travel, controls, studio, code, reset, quit, bind, padbind, unbind, option (a setting changed), or empty."
   if !visible { return _nothing() }
   armed= -1
   if waiting { return _press_bindings(code) }
   if page==3 {
      ;; Tabs before row paging: Q/E, Page Up/Down (LB/RB on a pad), Tab.
      if code==key.KEY_Q || code==key.KEY_PAGE_UP { set_tab(tab-1) return _nothing() }
      if code==key.KEY_E || code==key.KEY_PAGE_DOWN || code==key.KEY_TAB { set_tab(tab+1) return _nothing() }
   }
   def int rows=_rows()
   def int pos=_selected()
   mut int next= -1
   if code==key.KEY_HOME { next=0 }
   elif code==key.KEY_END { next=rows-1 }
   elif code==key.KEY_PAGE_UP { next=pos>capacity ? pos-capacity : 0 }
   elif code==key.KEY_PAGE_DOWN { next=pos+capacity<rows ? pos+capacity : rows-1 }
   elif code==key.KEY_UP || code==key.KEY_W { next=(pos+rows-1)%rows }
   elif code==key.KEY_DOWN || code==key.KEY_S || code==key.KEY_TAB { next=(pos+1)%rows }
   if next>=0 { _select(next) _reveal(rows) return _nothing() }
   if page==2 {
      if code==key.KEY_ESCAPE || code==key.KEY_BACKSPACE { _page(previous_page) }
      elif code==key.KEY_ENTER || code==key.KEY_SPACE || code==key.KEY_KP_ENTER {
         _page(previous_page)
         if confirmation==1 {
            if asking=="unbind" { return ["unbind","",0.0] }
            if asking=="defaults" { _=options.reset_tab(tab) return ["option","defaults",0.0] }
            if asking=="quit" { _hide(false) return ["quit","",0.0] }
            _hide()
            return ["reset","",0.0]
         }
      }
      return _nothing()
   }
   if page==1 { return _press_bindings(code) }
   if page==3 { return _press_options(code) }
   if code==key.KEY_ESCAPE { _hide() return ["resume","",0.0] }
   def str id=item_id(pick)
   if code==key.KEY_ENTER || code==key.KEY_SPACE || code==key.KEY_KP_ENTER {
      if id=="resume" || id=="checkpoint" || id=="travel" { _hide() return [id,"",0.0] }
      if id=="options" { _page(3) opick=0 return _nothing() }
      if id=="controls" || id=="studio" || id=="code" { return [id,"",0.0] }
      if id=="reset" || id=="quit" { _confirm(id) }
   }
   _nothing()
}

fn _press_options(int code) list {
   def str id=option_id(opick)
   if code==key.KEY_ESCAPE || code==key.KEY_BACKSPACE { _page(0) pick=_row_of("options") return _nothing() }
   def str k=id=="defaults" || id=="back" ? "run" : options.kind(id)
   if code==key.KEY_LEFT || code==key.KEY_A || code==key.KEY_RIGHT || code==key.KEY_D {
      if k=="run" { return _nothing() }
      def int dir=code==key.KEY_LEFT || code==key.KEY_A ? -1 : 1
      return options.step(id,dir) ? ["option",id,float(dir)] : _nothing()
   }
   if code==key.KEY_ENTER || code==key.KEY_SPACE || code==key.KEY_KP_ENTER {
      if id=="back" { _page(0) pick=_row_of("options") return _nothing() }
      if id=="defaults" { _confirm("defaults") return _nothing() }
      if id=="bindings" { bindings_back=3 _page(1) bpick=0 return _nothing() }
      if id=="guide" { return ["controls","",0.0] }
      ;; Enter flips a toggle and cycles a choice; a range keeps its value.
      if k=="toggle" || k=="choice" { return options.step(id,1) ? ["option",id,1.0] : _nothing() }
   }
   _nothing()
}

;; Bindings rows: every key action, the pad's play buttons, then "Reset to
;; defaults" and "Back". A pad row waits for a pad button (press_pad); a
;; key there does nothing but Esc, which cancels.
fn _pad_row(int i) bool { i>=bindings.action_count() && i<bindings.action_count()+bindings.pad_count() }

fn pad_waiting() bool { visible && page==1 && waiting && _pad_row(bpick) }

fn press_pad(int button) list {
   "A pad button while a pad row waits: [\"padbind\", pad action, button]."
   if !pad_waiting() { return _nothing() }
   if !bindings.pad_remappable(button) { return _nothing() }
   waiting=false
   ["padbind",to_str(bpick-bindings.action_count()),float(button)]
}

fn _leave_bindings() {
   def int back=bindings_back
   bindings_back=0
   _page(back)
}

fn _press_bindings(int code) list {
   def int keys=bindings.action_count(),pads=bindings.pad_count()
   if waiting {
      if _pad_row(bpick) {
         if code==key.KEY_ESCAPE { waiting=false }
         return _nothing()
      }
      waiting=false
      if code==key.KEY_ESCAPE { return _nothing() }
      return ["bind",to_str(bpick),float(code)]
   }
   if code==key.KEY_ESCAPE || code==key.KEY_BACKSPACE { _leave_bindings() return _nothing() }
   if code==key.KEY_ENTER || code==key.KEY_KP_ENTER || code==key.KEY_SPACE {
      if bpick<keys+pads { waiting=true return _nothing() }
      if bpick==keys+pads { _confirm("unbind") return _nothing() }
      _leave_bindings()
   }
   _nothing()
}

;; One geometry calculation for painting and hit testing. Keep full-height
;; rows on small displays and scroll the selection into view. The options
;; page is wider, adds a tab strip under the title and a description above
;; the footer. [x, y, w, h, rows top, row height, first, capacity,
;; selected, tab strip y, tab strip height].
fn menu_layout(f64 width,f64 height,f64 text) list {
   def f64 u=text>0.0 ? text/18.0 : 1.0
   def bool opts=page==3
   def f64 w=low((opts ? 660.0 : 484.0)*u,width-24.0)
   def f64 row=32.0*u
   def f64 title=low((opts ? 60.0 : 72.0)*u,height*0.20)
   def f64 strip=opts ? low(36.0*u,height*0.10) : 0.0
   def f64 head=title+strip+(opts ? 6.0*u : 0.0)
   def f64 foot=low(44.0*u,height*0.20)+(opts ? low(2.0*text+14.0*u,height*0.16) : 0.0)
   def int total=_rows()
   capacity=int((height-head-foot-24.0)/row)
   if capacity<1 { capacity=1 }
   if capacity>total { capacity=total }
   _reveal(total)
   def f64 h=head+foot+row*float(capacity)
   def f64 y=(height-h)*0.5
   [(width-w)*0.5,y,w,h,y+head,row,first,capacity,_selected(),y+title,strip]
}

fn cancel_pointer() { armed= -1 armed_tab= -1 }

fn _control_width(f64 w,f64 row) f64 { low((page==3 ? 6.2 : 5.2)*row,0.44*w) }

fn _row_kind(int i) str {
   if page==3 {
      def str id=option_id(i)
      return id=="defaults" || id=="back" ? "run" : options.kind(id)
   }
   "run"
}

fn _step(int i,f64 x,f64 w,f64 row,f64 px) int {
   "Which arrow a click at px hits: -1, +1, or 0 (the label)."
   if i<0 || i>=_rows() { return 0 }
   def str k=_row_kind(i)
   if k=="run" { return 0 }
   def f64 right=x+w-low(0.75*row,w*0.10)
   def f64 size=_control_width(w,row)
   if px<right-size { return k=="range" ? 0 : 1 }
   if k=="toggle" { return 1 }
   px<right-size*0.5 ? -1 : 1
}

fn _tab_at(list l,f64 px,f64 py) int {
   if page!=3 { return -1 }
   def f64 x=float(l[0]),w=float(l[2]),ty=float(l[9]),th=float(l[10])
   def f64 pad=low(24.0*(float(l[5])/32.0),w*0.10)
   if py<ty || py>=ty+th || px<x+pad || px>=x+w-pad { return -1 }
   int((px-x-pad)/((w-2.0*pad)/float(options.TABS.len)))
}

fn pointer(f64 width,f64 height,f64 text,f64 px,f64 py,int event,int button=0,f64 wheel=0.0) list {
   "A click activates only on release over the original row (or tab)."
   if !visible || waiting || width<160.0 || height<140.0 { return _nothing() }
   def l=menu_layout(width,height,text)
   def f64 x=float(l[0]),w=float(l[2]),top=float(l[4]),row=float(l[5])
   if event==key.EVENT_MOUSE_SCROLL {
      if wheel!=0.0 && page!=2 {
         def int i=_selected()+(wheel>0.0 ? -1 : 1)
         if i>=0 && i<_rows() { _select(i) _reveal(_rows()) }
         armed= -1
      }
      return _nothing()
   }
   def int on_tab=_tab_at(l,px,py)
   def bool inside=px>=x+10.0 && px<x+w-10.0 && py>=top && py<top+float(capacity)*row
   def int hit=inside ? first+int((py-top)/row) : -1
   if event==key.EVENT_MOUSE_POS_CHANGED {
      if hit>=0 && armed<0 && armed_tab<0 { _select(hit) }
   } elif button==0 && event==key.EVENT_MOUSE_BUTTON_PRESSED {
      armed_tab=on_tab
      armed=hit
      direction=_step(hit,x,w,row,px)
      if hit>=0 { _select(hit) }
   } elif button==0 && event==key.EVENT_MOUSE_BUTTON_RELEASED {
      def int started=armed,started_tab=armed_tab
      armed= -1 armed_tab= -1
      if on_tab>=0 && started_tab==on_tab { set_tab(on_tab) return _nothing() }
      if hit>=0 && started==hit {
         _select(hit)
         if _row_kind(hit)!="run" {
            if direction==0 || direction!=_step(hit,x,w,row,px) { return _nothing() }
            return press(direction<0 ? key.KEY_LEFT : key.KEY_RIGHT)
         }
         return press(key.KEY_ENTER)
      }
   }
   _nothing()
}

fn _row(int i) list {
   if page==2 {
      if i==0 { return ["Cancel",""] }
      if asking=="defaults" { return ["Reset "+to_str(options.TABS[tab])+" settings",""] }
      return [asking=="unbind" ? "Restore default bindings" : (asking=="quit" ? "Quit to desktop" : "Reset progress"),""]
   }
   if page==0 {
      def item=_items()[i]
      return [item[0],item[4]]
   }
   if page==3 {
      def str id=option_id(i)
      if id=="defaults" { return ["Reset to defaults",""] }
      if id=="back" { return ["Back",""] }
      return [options.label(id),options.shown(id)]
   }
   def int keys=bindings.action_count()
   if i<keys {
      return [bindings.action_label(i),i==bpick && waiting ? "Press a key" : bindings.key_label(bindings.physical(int(bindings.ACTIONS[i][1])))]
   }
   if _pad_row(i) {
      return [bindings.PAD_ACTIONS[i-keys][0],i==bpick && waiting ? "Press pad button" : bindings.pad_label(bindings.pad_physical(bindings.pad_button(i-keys)))]
   }
   [i==keys+bindings.pad_count() ? "Reset to defaults" : "Back",""]
}

fn _measure(int font,str label) f64 { float(gfx.measure_text_plain(font,label)) }

fn _fit(int font,str label,f64 room) str {
   if _measure(font,label)<=room { return label }
   mut int end=label.len
   while end>0 {
      end-=1
      def str shorter=str.str_slice(label,0,end)+"..."
      if _measure(font,shorter)<=room { return shorter }
   }
   ""
}

fn _wrap(int font,str text,f64 room,int lines) list {
   "Split text into at most `lines` lines that fit `room` (the last one ellipsized)."
   mut list out=[]
   mut str line=""
   def list words=str.split(text," ")
   for i in range(words.len) {
      def str word=to_str(words[i])
      def str next=line.len>0 ? line+" "+word : word
      if _measure(font,next)<=room || line.len==0 { line=next continue }
      if out.len+1>=lines {
         mut str rest=line
         for j in range(i,words.len) { rest=rest+" "+to_str(words[j]) }
         return out.append(_fit(font,rest,room))
      }
      out=out.append(line)
      line=word
   }
   if line.len>0 { out=out.append(_fit(font,line,room)) }
   out
}

mut f64 _alpha=1.0

fn _c(str name,f64 a=1.0) int {
   "A theme color faded with the card."
   def list c=gui.theme_color(name)
   gfx.color_pack(float(c[0]),float(c[1]),float(c[2]),float(c[3])*a*_alpha)
}

fn _hint() str {
   if waiting { return pad_waiting() ? "Press a pad button    Start Cancel" : "Press a key    Esc Cancel" }
   if pad_hints {
      if page==2 { return "A Confirm    B Cancel" }
      if page==1 { return "A Rebind    B Back" }
      if page==3 { return "A Change   </> Adjust   LB/RB Tab   B Back" }
      return "A Select   B Resume"
   }
   if page==2 { return "Enter Confirm    Esc Cancel" }
   if page==1 { return "Enter Rebind    Esc Back" }
   if page==3 { return "Enter Change   </> Adjust   Q/E Tab   Esc Back" }
   "Enter Select   Esc Resume"
}

fn _heading() str {
   if page==1 { return "Key bindings" }
   if page==3 { return "Options" }
   if page==2 {
      if asking=="unbind" { return "Restore bindings?" }
      if asking=="defaults" { return "Reset "+to_str(options.TABS[tab])+"?" }
      if asking=="quit" { return "Quit the game?" }
      return "Reset progress?"
   }
   "Paused"
}

fn _describe() str {
   def str id=option_id(opick)
   if id=="defaults" { return "Restore every "+str.lower(to_str(options.TABS[tab]))+" setting to its default." }
   if id=="back" { return "Return to the pause menu. Changes are already applied and saved." }
   options.describe(id)
}

fn _tabs(int face,list l,f64 u,f64 left,f64 right,f64 rise) list {
   ;; The tab strip: equal cells, the active one in the accent with an
   ;; underline, a hairline under the whole strip.
   mut list runs=[]
   def f64 ty=float(l[9])+rise,th=float(l[10])
   if th<=0.0 { return runs }
   def int n=options.TABS.len
   def f64 cell=(right-left)/float(n)
   def f64 text=gfx.font_line_height(face)
   gfx.draw_rect(left,ty+th-1.0,right-left,1.0,_c("border",0.7))
   for i in range(n) {
      def str name=_fit(face,to_str(options.TABS[i]),cell-8.0*u)
      def f64 cx=left+cell*(float(i)+0.5)
      def bool active=i==tab
      if active {
         gfx.draw_rect_rounded_sdf(left+cell*float(i)+3.0*u,ty+2.0*u,cell-6.0*u,th-5.0*u,6.0*u,_c("surface_active"))
         gfx.draw_rect_rounded_sdf(cx-cell*0.30,ty+th-3.0*u,cell*0.60,2.5*u,1.25*u,_c("accent"))
      }
      runs=runs.append(name).append(cx-_measure(face,name)*0.5).append(ty+(th-text)*0.5-1.0*u).append(active ? _c("accent") : _c("text_dim"))
   }
   runs
}

fn _switch(f64 cx,f64 py,f64 row,f64 u,bool on,bool active) {
   ;; A pill switch for toggles; the knob sits right when on.
   def f64 sw=row*1.30,sh=row*0.56
   def f64 sx=cx-sw*0.5,sy=py+(row-sh)*0.5
   gfx.draw_rect_rounded_sdf(sx,sy,sw,sh,sh*0.5,on ? _c("accent",active ? 1.0 : 0.85) : _c("border",active ? 1.0 : 0.8))
   def f64 k=sh-4.0*u
   gfx.draw_rect_rounded_sdf(on ? sx+sw-k-2.0*u : sx+2.0*u,sy+2.0*u,k,k,k*0.5,_c("text",on ? 1.0 : 0.85))
}

fn draw(any font,any title,f64 width,f64 height,dict values={}) {
   if (!visible && !fading()) || width<160.0 || height<140.0 { return }
   _alpha=_fade()
   if _alpha<=0.0 { return }
   def int face=int(font)
   def f64 line=gfx.font_line_height(face)
   def f64 text=line>0.0 ? line : 18.0,u=text/18.0
   def l=menu_layout(width,height,text)
   ;; The card rises a few pixels as it fades in; hit testing keeps the
   ;; resting layout, so a click during the fade lands where it will be.
   def f64 rise=(1.0-_alpha)*10.0*u
   def f64 x=float(l[0]),y=float(l[1])+rise,w=float(l[2]),h=float(l[3]),top=float(l[4])+rise,row=float(l[5])
   def int ink=_c("text"),dim=_c("text_dim"),faint=_c("text_faint"),accent=_c("accent"),danger=_c("danger")
   def int edge=_c("border")
   def f64 pad=low(24.0*u,w*0.10)
   def f64 left=x+pad,right=x+w-pad,bottom=top+float(capacity)*row
   gfx.draw_rect(0.0,0.0,width,height,gui.theme_color_u32("bg_canvas",0.62*_alpha))
   gfx.draw_rect_rounded_sdf(x-1.0,y+2.0*u,w+2.0,h+2.0,13.0*u,gfx.color_pack(0.0,0.0,0.0,0.28*_alpha))
   gfx.draw_rect_rounded_sdf(x-1.0,y-1.0,w+2.0,h+2.0,12.0*u,edge)
   gfx.draw_rect_rounded_sdf(x,y,w,h,12.0*u,_c("popup"))
   def str heading=_heading()
   def f64 title_bottom=page==3 ? float(l[9])+rise : top
   def int head=title_bottom-y<gfx.font_line_height(int(title))+12.0 || w<360.0*u ? face : int(title)
   mut str count=page==2 ? "" : to_str(_selected()+1)+" / "+to_str(_rows())
   if page==3 && tab==1 { count=options.PRESETS[options.preset_index()]+" quality" }
   def f64 count_w=_measure(face,count)
   def f64 mid=(y+title_bottom)*0.5
   _=gfx.draw_text_runs_flat_colors(head,[_fit(head,heading,right-left-count_w-8.0),left,mid-gfx.font_line_height(head)*0.5,page==2 ? danger : ink])
   if page!=3 { gfx.draw_rect(left,top-4.0,right-left,1.0,edge) }
   mut list runs=[count,right-count_w,mid-text*0.5,faint]
   if page==3 { for r in _tabs(face,l,u,left,right,rise) { runs=runs.append(r) } }
   for k in range(capacity) {
      def int i=first+k
      def bool active=i==_selected()
      def bool hot=_danger(i)
      def f64 py=top+float(k)*row,ty=py+(row-text)*0.5
      if k>0 && _divider(i) { gfx.draw_rect(left,py,right-left,1.0,_c("border",0.55)) }
      if active {
         gfx.draw_rect_rounded_sdf(x+10.0,py+1.0,w-20.0,row-2.0,6.0*u,hot ? _c("danger",0.16) : _c("surface_active"))
         gfx.draw_rect_rounded_sdf(x+10.0,py+5.0,3.0*u,row-10.0,1.5*u,hot ? danger : accent)
      }
      def r=_row(i)
      mut str v=to_str(r[1])
      if pad_hints && v=="Esc" { v="B" }
      if pad_hints && v=="F1" { v="" }
      def str kind=_row_kind(i)
      def bool control=kind!="run"
      def f64 size=_control_width(w,row)
      def f64 cx=right-size*0.5
      def str id=page==3 ? option_id(i) : ""
      def bool changed=control && options.defaults_ready() && abs(options.value(id)-options.default_of(id))>0.0005
      if kind=="toggle" {
         _switch(cx,py,row,u,options.value(id)>0.5,active)
         v=""
      }
      def bool arrows=(kind=="choice" || kind=="range") && size>=3.7*row
      def bool locked=id=="aa" && !options.aa_available()
      if arrows && !locked {
         def f64 shift=size*0.5-row*0.42
         for sign in [-1,1] {
            def f64 mx=cx+float(sign)*shift
            def str symbol=sign<0 ? "<" : ">"
            if active {
               gfx.draw_rect_rounded_sdf(mx-row*0.37,py+row*0.13,row*0.74,row*0.74,row*0.18,_c("popup"))
            }
            runs=runs.append(symbol).append(mx-_measure(face,symbol)*0.5).append(ty).append(active ? accent : faint)
         }
      }
      if kind=="range" {
         ;; A thin track under the value shows where it sits in its range.
         def f64 f=options.fraction(id)
         def f64 tw=size-(arrows ? 2.1*row : 0.4*row),tx=cx-tw*0.5,tyy=py+row-6.0*u
         gfx.draw_rect_rounded_sdf(tx,tyy,tw,2.0*u,1.0*u,_c("border",0.9))
         gfx.draw_rect_rounded_sdf(tx,tyy,tw*(f<0.0 ? 0.0 : (f>1.0 ? 1.0 : f)),2.0*u,1.0*u,active ? accent : _c("text_dim",0.8))
      }
      def str value=_fit(face,v,control ? size-(arrows ? 1.7*row : 0.0) : (right-left)*0.52)
      def f64 vx=control ? cx-_measure(face,value)*0.5 : right-_measure(face,value)
      def f64 vy=kind=="range" ? ty-2.0*u : ty
      def str label=_fit(face,to_str(r[0]),(control ? right-size : vx)-left-(value.len>0 ? 8.0 : 0.0)-(changed ? 12.0*u : 0.0))
      def int tone=active ? (hot ? danger : accent) : ink
      def f64 lx=left+(active ? 4.0*u : 0.0)
      runs=runs.append(label).append(lx).append(ty).append(tone)
      ;; A dot after the label marks a setting moved from its default.
      if changed { gfx.draw_rect_rounded_sdf(lx+_measure(face,label)+6.0*u,py+row*0.5-2.0*u,4.0*u,4.0*u,2.0*u,_c("accent",0.8)) }
      if value.len>0 { runs=runs.append(value).append(vx).append(vy).append(locked ? faint : (active && control ? accent : (control ? ink : faint))) }
   }
   if capacity<_rows() {
      def f64 step=(bottom-top)/float(_rows())
      gfx.draw_rect_rounded_sdf(x+w-6.0,top,2.0,bottom-top,1.0,_c("border",0.5))
      gfx.draw_rect_rounded_sdf(x+w-6.0,top+float(first)*step,2.0,float(capacity)*step,1.0,accent)
   }
   mut f64 foot_top=bottom
   if page==3 {
      ;; The selected setting's description, two lines at most.
      gfx.draw_rect(left,bottom+3.0,right-left,1.0,edge)
      def f64 room=right-left
      mut f64 dy=bottom+9.0*u
      for d in _wrap(face,_describe(),room,2) {
         if dy+text<=y+h-text-8.0*u { runs=runs.append(to_str(d)).append(left).append(dy).append(dim) }
         dy+=text+2.0*u
      }
      foot_top=bottom+low(2.0*text+14.0*u,height*0.16)
   }
   def str full=_hint()
   def str brief=waiting ? (pad_waiting() ? "Start Cancel" : "Esc Cancel") : (pad_hints ? (page==0 ? "B Resume" : "B Back") : (page==0 ? "Esc Resume" : "Esc Back"))
   def str hint=_measure(face,full)>right-left ? brief : full
   if y+h-foot_top>=text+4.0 {
      gfx.draw_rect(left,foot_top+3.0,right-left,1.0,edge)
      runs=runs.append(_fit(face,hint,right-left)).append(left).append((foot_top+y+h-text)*0.5+1.0).append(faint)
   }
   _=gfx.draw_text_runs_flat_colors(face,runs)
}

fn low(f64 a,f64 b) f64 { a<b ? a : b }

fn _file() str {
   if cmn.env_trim("NY_SAVE")=="0" { return "" }
   def str forced=cmn.env_trim("NY_OPTIONS_FILE")
   if forced!="" { return forced }
   path.config_dir()+"/nytrix/museum-options.txt"
}

fn load() dict {
   "Apply the saved options; returns the legacy entries as a dict (empty when none)."
   mut dict out={}
   def str at=_file()
   if at=="" { return out }
   mut str text=""
   match file_read(at) {
      ok(data) -> { text=to_str(data) }
      err(_) -> { return out }
   }
   parse_options(text)
}

fn _decimal(str value) bool {
   ;; Saved sliders use short, unsigned decimal values. Avoid accepting
   ;; prefixes of broken lines or passing unbounded exponents to atof.
   if value.len==0 || value.len>24 { return false }
   mut bool dot=false
   for i in range(value.len) {
      def int c=str.byte_at(value,i)
      if c==46 && !dot && i+1<value.len { dot=true }
      elif c<48 || c>57 { return false }
   }
   true
}

fn parse_options(str text) dict {
   "Apply `opt.<id>` settings and bindings; ignore damaged entries individually. The older keys (look, fov, volume, rumble, invert, fps) apply too and come back as a dict."
   mut dict out={}
   options.capture_defaults()
   for line in str.split(text,"\n") {
      def str l=str.strip(to_str(line))
      def int eq=str.find(l,"=")
      if eq<=0 { continue }
      def str k=str.strip(l[0:eq]),v=str.strip(l[eq+1:l.len])
      if k=="bind" { bindings.option_line(v) }
      elif k=="padbind" { bindings.pad_option_line(v) }
      elif str.startswith(k,"opt.") { _=options.parse_line(k,v) }
      elif k=="invert" || k=="fps" {
         if v=="1" || v=="0" { out[k]=v=="1" _=options.change(k,v=="1" ? 1.0 : 0.0) }
      } elif (k=="look" || k=="fov" || k=="volume" || k=="rumble") && _decimal(v) {
         def f64 n=str.atof(v)
         if (k=="look" && n>=0.2 && n<=3.0) || (k=="fov" && n>=50.0 && n<=110.0) ||
         (k=="volume" && n<=1.0) || (k=="rumble" && n<=2.0) { out[k]=n _=options.change(k,n) }
      }
   }
   out
}

fn store(dict values={}) bool {
   "Write the options (only those away from their defaults) and the bindings."
   def str at=_file()
   if at=="" { return false }
   sessionfile.write_text(at,options.lines()+bindings.option_lines())
}
