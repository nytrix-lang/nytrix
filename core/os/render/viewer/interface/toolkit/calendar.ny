;; Calendar and date picker for the native immediate-mode toolkit.
;; Date values are civil [year, month, day] triples, independent of timezone.
;; Browsing a month is view state: only choosing a date commits the value.
module core.os.render.viewer.interface.toolkit.calendar(leap_year,days_in_month,valid,compare,weekday,shift_month,month_cells,format,parse,today_utc,picker,draw_demo)
use core
use core.str as str
use core.math (min,max)
use core.os.time as clock
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons

def list _months=["January","February","March","April","May","June","July","August","September","October","November","December"]
def list _weekdays=["Mo","Tu","We","Th","Fr","Sa","Su"]
mut int _today_day=-1
mut list _today=[]

fn leap_year(int y) bool { y%4==0 && (y%100!=0 || y%400==0) }

fn days_in_month(int y,int m) int {
   if y<1 || y>9999 || m<1 || m>12 { return 0 }
   if m==2 { return leap_year(y) ? 29 : 28 }
   m==4 || m==6 || m==9 || m==11 ? 30 : 31
}

fn valid(any date) bool {
   if !is_list(date) || date.len!=3 { return false }
   if !is_int(date[0]) || !is_int(date[1]) || !is_int(date[2]) { return false }
   def int y=date[0],m=date[1],d=date[2]
   d>=1 && d<=days_in_month(y,m)
}

fn compare(list a,list b) int {
   for i in range(3) {
      def int x=a[i],y=b[i]
      if x<y { return -1 }
      if x>y { return 1 }
   }
   0
}

fn weekday(list date) int {
   "Monday=0 through Sunday=6; returns -1 for invalid dates."
   if !valid(date) { return -1 }
   def int y=int(date[0])-1
   mut int n=y*365+y/4-y/100+y/400+int(date[2])-1
   for m in range(1,int(date[1])) { n+=days_in_month(int(date[0]),m) }
   n%7
}

fn shift_month(list date,int amount) list {
   if !valid(date) { return [] }
   mut int n=(int(date[0])-1)*12+int(date[1])-1+amount
   n=n<0 ? 0 : (n>9999*12-1 ? 9999*12-1 : n)
   def int y=n/12+1,m=n%12+1
   def int day=int(date[2]),last=days_in_month(y,m)
   [y,m,day<last ? day : last]
}

fn month_cells(int y,int m) list {
   "Six Monday-first weeks, with zero for empty cells."
   def int count=days_in_month(y,m)
   if count==0 { return [] }
   def int start=weekday([y,m,1])
   mut list cells=[]
   for i in range(42) {
      def int d=i-start+1
      cells=cells.append(d>=1 && d<=count ? d : 0)
   }
   cells
}

fn format(list date) str {
   if !valid(date) { return "" }
   str.pad_start(to_str(date[0]),4,"0")+"-"+str.pad_start(to_str(date[1]),2,"0")+"-"+str.pad_start(to_str(date[2]),2,"0")
}

fn parse(str value) list {
   if value.len!=10 || load8(value,4)!=45 || load8(value,7)!=45 { return [] }
   for i in range(10) {
      if i==4 || i==7 { continue }
      def int c=load8(value,i)
      if c<48 || c>57 { return [] }
   }
   def list date=[str.atoi(str._substr(value,0,4)),str.atoi(str._substr(value,5,7)),str.atoi(str._substr(value,8,10))]
   valid(date) ? date : []
}

fn today_utc() list {
   def int seconds=clock.time()
   def int day=seconds/86400
   if day!=_today_day {
      _today=parse(str._substr(clock.format_time(seconds),0,10))
      _today_day=day
   }
   clone(_today)
}

fn _within(list date,list first,list last) bool {
   if !valid(date) { return false }
   def int lower=compare(date,first)
   def int upper=compare(date,last)
   lower>=0 && upper<=0
}

fn _bounded(list date,list first,list last) list {
   if !valid(date) { return first }
   def int lower=compare(date,first)
   def int upper=compare(date,last)
   if lower<0 { return first }
   if upper>0 { return last }
   date
}

fn _action(str id,str icon,str label,str tip,f64 width=0.0,bool selected=false,any style=nil,f64 height=0.0) bool {
   def any sprite=icons.icon_sprite(icon,icons.sprite_pixels(18.0,gui.scale()))
   def bool ready=is_dict(sprite) && int(sprite.get("tex",-1))>=0
   def str caption=label!="" ? label : (ready ? "" : (id=="prev" ? "<" : ">"))
   def bool clicked=gui.icon_button(id,ready ? sprite : -1,caption,width,height>0.0 ? height : 28.0*gui.scale(),selected,style,tip)
   gui.tooltip(tip)
   clicked
}

fn _browse(dict st,list date,list first,list last) {
   def list d=_bounded(date,first,last)
   st["year"]=int(d[0]) st["month"]=int(d[1])
}

fn _field_style() dict {
   def text=gui.theme_color("text")
   def edge=gui.theme_color("border")
   {"active":{"background":gui.theme_color("surface"),"border":edge,"text":text},
      "hovered":{"background":gui.theme_color("surface_hover"),"border":gui.theme_color("accent"),"text":text},
      "pressed":{"background":gui.theme_color("surface_active"),"border":gui.theme_color("accent"),"text":text},
      "disabled":{"background":gui.theme_color("surface"),"border":edge,"text":gui.theme_color("text_faint")}}
}

fn _day_cells(f64 width,f64 gap) list {
   def f64 cell=max(1.0,(width-6.0*gap)/7.0)
   [cell,cell,cell,cell,cell,cell,cell]
}

fn _day(str id,list date,bool current,bool enabled,bool is_today,f64 width,f64 height) bool {
   def list rect=gui._layout_rect(width,height)
   def str caption=to_str(date[2])
   def str name=format(date)+(is_today ? " - today" : "")
   gui.begin_disabled(!enabled)
   ;; Use the toolkit radio hit area and focus frame, but an explicit text
   ;; tone: unselected dates are primary choices, not dim secondary text.
   def bool hit=gui.button_at(id,"",rect,nil,true,current,false,name)
   gui.end_disabled()
   def list ink=gui.theme_color(enabled ? "text" : "text_faint")
   gui.paint_centered_text(rect,caption,ink,false,true)
   if is_today && !current && enabled {
      def f64 z=gui.scale()
      def f64 mark=min(12.0*z,max(1.0,float(rect[2])-6.0*z))
      gui.paint_rounded_rect(float(rect[0])+(float(rect[2])-mark)*0.5,float(rect[1])+float(rect[3])-3.0*z,mark,2.0*z,1.0*z,gui.theme_color("accent"))
   }
   gui.tooltip(name)
   hit && enabled
}

fn _month_view(dict st,list value,list first,list last,list now,f64 width,f64 row_h) list {
   if !st.contains("year") { _browse(st,valid(value) ? value : now,first,last) }
   def f64 z=gui.scale()
   def f64 gap=3.0*z
   def int old_y=int(st["year"]),old_m=int(st["month"])
   def f64 year_w=min(90.0*z,max(45.0*z,width*0.28))
   gui.layout_row([max(1.0,width-year_w-gap),year_w],gap)
   def int m=gui.combo_box("month","",_months,old_m-1,0.0,12)+1
   def int y=gui.drag_int("year","",old_y,1.0,int(first[0]),int(last[0]))
   if y!=old_y || m!=old_m { _browse(st,[y,m,1],first,last) }
   def int yy=int(st["year"]),mm=int(st["month"])
   def list prior=shift_month([yy,mm,1],-1),next=shift_month([yy,mm,1],1)
   def bool at_first=yy==int(first[0]) && mm==int(first[1])
   def bool at_last=yy==int(last[0]) && mm==int(last[1])
   def f64 nav_w=min(42.0*z,width*0.20)
   gui.layout_row([nav_w,max(1.0,width-2.0*nav_w-2.0*gap),nav_w],gap)
   gui.begin_disabled(at_first)
   if _action("prev","back","", "Previous month",nav_w,false,nil,row_h) { _browse(st,prior,first,last) }
   gui.end_disabled()
   def title_rect=gui._layout_rect(1.0,row_h)
   def int vy=int(st["year"]),vm=int(st["month"])
   gui.paint_centered_text(title_rect,_months[vm-1]+" "+to_str(vy),gui.theme_color("text"),false)
   gui.begin_disabled(at_last)
   if _action("next","forward","","Next month",nav_w,false,nil,row_h) { _browse(st,next,first,last) }
   gui.end_disabled()
   def int shown_y=int(st["year"]),shown_m=int(st["month"])
   def list cells=month_cells(shown_y,shown_m)
   def list seven=_day_cells(width,gap)
   gui.layout_row(seven,gap)
   for i in range(7) {
      def list r=gui._layout_rect(1.0,max(14.0*z,gui.text_line_height()+2.0*z))
      gui.paint_centered_text(r,_weekdays[i],gui.theme_color("text_dim"),true)
   }
   mut list result=value
   mut bool changed=false
   for week in range(6) {
      gui.layout_row(seven,gap)
      for column in range(7) {
         def int d=cells[week*7+column]
         if d==0 { _=gui._layout_rect(1.0,row_h) continue }
         def list candidate=[shown_y,shown_m,d]
         mut bool current=false
         mut bool is_today=false
         if valid(value) {
            def int match_value=compare(candidate,value)
            current=match_value==0
         }
         if valid(now) {
            def int match_today=compare(candidate,now)
            is_today=match_today==0
         }
         if _day("day"+to_str(d),candidate,current,_within(candidate,first,last),is_today,1.0,row_h) {
            result=candidate changed=true
         }
      }
   }
   [result,changed]
}

fn picker(str id,str label,list value,dict state,list first=[1900,1,1],list last=[3000,12,31],bool clearable=false,list today=[]) list {
   "A bounded Gregorian picker. State belongs to the caller; navigation never changes value. Supply today for a local civil date, otherwise the shortcut uses UTC."
   if !valid(first) || !valid(last) { return value }
   ;; Explicit integral result: native comparison inference can otherwise
   ;; mistake compare(...) for a string-valued expression.
   def int order=compare(first,last)
   if order>0 { return value }
   def f64 z=gui.scale()
   mut list now=[]
   if valid(today) { now=today }
   else { now=today_utc() }
   def str popup=id+"_calendar"
   if !state.contains(id) { state[id]={} }
   def dict st=state[id]
   mut list result=value
   gui.push_id(id)
   if label!="" { gui.text_colored(label,"text") }
   def f64 field_w=min(gui.remaining_w(),320.0*z)
   mut str caption="Select date"
   if valid(value) { caption=format(value) }
   def bool activated=_action("open","calendar",caption,"Open calendar",field_w,gui.popup_open(popup),_field_style(),30.0*z)
   def list trigger=gui.last_item_rect()
   if float(trigger[2])>30.0*z {
      def f64 cx=float(trigger[0])+float(trigger[2])-12.0*z
      def f64 cy=float(trigger[1])+float(trigger[3])*0.5
      def list ink=gui.theme_color("text_dim")
      gui.paint_line(cx-3.0*z,cy-1.0*z,cx,cy+2.0*z,ink,1.2*z)
      gui.paint_line(cx,cy+2.0*z,cx+3.0*z,cy-1.0*z,ink,1.2*z)
   }
   if activated {
      if !gui.popup_open(popup) {
         _browse(st,valid(value) ? value : now,first,last)
         gui.open_popup(popup,float(trigger[0]),float(trigger[1])+float(trigger[3])+2.0*z)
      }
   }
   if gui.popup_open(popup) { gui._popup_anchor(gui._popup_key(popup),trigger) }
   if gui.begin_popup(popup,320.0*z) {
      def f64 width=gui.remaining_w()
      def f64 day_h=max(gui.text_line_height()+3.0*z,min(30.0*z,(gui._fb_h-100.0*z)/7.0))
      def list picked=_month_view(st,value,first,last,now,width,day_h)
      if picked[1] { result=picked[0] gui.close_popup() }
      gui.separator()
      gui.layout_row(clearable ? [0.0,0.0,0.0] : [0.0,0.0],4.0*z)
      gui.begin_disabled(!_within(now,first,last))
      if gui.button("today",valid(today) ? "Today" : "Today UTC") { result=now gui.close_popup() }
      gui.end_disabled()
      if clearable && gui.button("clear","Clear") { result=[] gui.close_popup() }
      if gui.button("cancel","Cancel") { gui.close_popup() }
      gui.end_popup()
      ;; Popup contexts restore the prefix, but callers may themselves be
      ;; scoped (gallery example, table or repeated picker).
      gui._restore_wid_scope_map()
   }
   gui.pop_id()
   result
}

fn draw_demo(dict st) {
   if !st.contains("date") { st["date"]=today_utc() st["view"]={} st["optional"]=[] }
   if !st.contains("bounded") { st["bounded"]=[2024,2,20] st["bounded_view"]={} }
   def f64 z=gui.scale()
   def bool wide=gui.remaining_w()>=650.0*z
   gui.text_colored("Popup date fields","accent")
   if wide { _=gui.begin_columns([1.0,1.0],16.0*z) }
   st["date"]=picker("date","Choose a date",st["date"],st["view"],[1900,1,1],[2100,12,31])
   gui.text("Selected: "+format(st["date"]))
   if wide { _=gui.next_column() }
   else { gui.spacing(1.0) }
   st["optional"]=picker("optional","Optional date",st["optional"],st["view"],[2020,1,1],[2040,12,31],true)
   mut str optional_text="No date selected"
   if valid(st["optional"]) { optional_text="Selected: "+format(st["optional"]) }
   gui.text_colored(optional_text,"text_dim")
   if wide { gui.end_columns() }
   gui.spacing(2.0)
   gui.separator()
   gui.text_colored("Bounded calendar / leap year","accent")
   gui.text("Available: 15 February - 7 March 2024")
   def f64 width=min(330.0*z,gui.remaining_w())
   gui.push_id("bounded")
   def list picked=_month_view(st["bounded_view"],st["bounded"],[2024,2,15],[2024,3,7],[2024,2,29],width,28.0*z)
   st["bounded"]=picked[0]
   gui.pop_id()
   gui.spacing(1.0)
   gui.text("Selected: "+format(st["bounded"]))
   gui.text_colored("Browse months without changing the selection. Choose a day to commit.","text_dim")
}
