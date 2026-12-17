;; Vertical tracker and shared step tools. Editing never requires a live driver.
module core.os.ui.render.viewer.daw.tracker(draw,tools,shortcut,enter,style,pitch_name,velocity)
use core
use core.math (min,max)
use core.os.sound.daw.engine as engine
use core.os.sound.daw.patterns as patterns
use core.os.sound.daw.timeline as tl
use core.os.ui.render.viewer.daw.session as session
use core.os.ui.render.viewer.gui as gui
use core.os.ui.window.consts as key

def list names=["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
fn pitch_name(int note) str { names.get(note%12,"?")+to_str(int(note/12)-1) }

fn style(str role,str ink) dict {
   def bg=gui.theme_color(role)
   {"active":{"background":bg,"border":bg,"text":gui.theme_color(ink)},
      "hovered":{"background":gui.theme_color("surface_active"),"text":gui.theme_color("text")}}
}

fn _row(dict s,int count) int { min(count,max(1,int(s.get("cursor",1))))-1 }

fn enter(dict s,int note) bool {
   if note<1 || note>127 || s.get("playing",false) || !s.get("write",true) { return false }
   def song=s["doc"]
   def bar=song["bars"][int(s["bar"])]
   def int count=int(bar[2])*16/int(bar[3])
   def int row=_row(s,count)
   song["tracks"][int(s["track"])]["patterns"][int(bar[0])][row]=note
   s["note"]=note
   s["width"]=1
   s["cursor"]=1+(row+int(s.get("advance",1)))%count
   session.edit(s)
   true
}

fn _action(dict s,str op,int amount=0) {
   def song=s["doc"]
   def bar=song["bars"][int(s["bar"])]
   def int count=int(bar[2])*16/int(bar[3])
   def int clip=int(bar[0])
   def int first=_row(s,count)
   def int width=min(count-first,max(1,int(s.get("width",1))))
   def t=song["tracks"][int(s["track"])]
   if op=="copy" || op=="cut" {
      s["block"]=tl.block(t,clip,first,width)
      if op=="copy" { return }
   }
   if op=="paste" || op=="duplicate" {
      def data=op=="paste" ? s.get("block",[]) : tl.block(t,clip,first,width)
      def int dest=op=="paste" ? first : first+width
      if data.len!=2 || dest+data[0].len>count || !tl.paste(t,clip,dest,data) {
         s["message"]="Choose a block that fits in this bar"
         return
      }
      s["cursor"]=dest+1 s["width"]=data[0].len
   } elif !patterns.transform(t,clip,first,width,op=="cut" ? "clear" : op,amount) {
      s["message"]="Transpose would exceed the MIDI range"
      return
   }
   session.edit(s)
}

fn shortcut(dict s,int k,bool ctrl,bool shift) bool {
   def bar=s["doc"]["bars"][int(s["bar"])]
   def int count=int(bar[2])*16/int(bar[3])
   def int row=_row(s,count)
   if ctrl {
      if k==key.KEY_C { _action(s,"copy") }
      elif k==key.KEY_X { _action(s,"cut") }
      elif k==key.KEY_V { _action(s,"paste") }
      elif k==key.KEY_D { _action(s,"duplicate") }
      elif k==key.KEY_A { s["cursor"]=1 s["width"]=count }
      else { return false }
      return true
   }
   if k==key.KEY_DELETE || k==key.KEY_BACKSPACE { _action(s,"clear") }
   elif k==key.KEY_LEFT || k==key.KEY_RIGHT { s["track"]=(int(s["track"])+tl.TRACKS+(k==key.KEY_LEFT ? -1 : 1))%tl.TRACKS }
   elif k==key.KEY_HOME || k==key.KEY_END { s["cursor"]=k==key.KEY_HOME ? 1 : count s["width"]=1 }
   elif k==key.KEY_UP || k==key.KEY_DOWN || k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN {
      def int jump=k==key.KEY_UP || k==key.KEY_DOWN ? 1 : 4
      def int delta=k==key.KEY_UP || k==key.KEY_PAGE_UP ? -jump : jump
      if shift { s["width"]=max(1,min(count-row,int(s.get("width",1))+delta)) }
      else { s["cursor"]=1+max(0,min(count-1,row+delta)) s["width"]=1 }
   } elif k==key.KEY_MINUS || k==key.KEY_EQUAL {
      _action(s,"transpose",(shift ? 12 : 1)*(k==key.KEY_MINUS ? -1 : 1))
   } else { return false }
   true
}

fn _command(int cmd) str {
   if cmd==0 { return "" }
   def int val=cmd&255
   if cmd<512 { return "V"+to_str(val) }
   if cmd<768 { return "G"+to_str(val) }
   (val>=48 ? "T+" : "T")+to_str(val-48)
}

fn draw(dict s,f64 scale) {
   def song=s["doc"]
   def bar=song["bars"][int(s["bar"])]
   def int count=int(bar[2])*16/int(bar[3])
   def int clip=int(bar[0])
   def int cursor=_row(s,count)
   def int width=min(count-cursor,int(s.get("width",1)))
   def int first=(cursor/16)*16
   def int rows=min(count-first,16)
   def tracks=song["tracks"]
   s["write"]=gui.toggle("write","Step input",s.get("write",true))
   gui.same_line()
   s["advance"]=gui.drag_int("advance","Advance",int(s.get("advance",1)),0.2,0,8,115.0*scale)
   gui.same_line()
   s["octave"]=gui.drag_int("octave","Octave",int(s["octave"]),0.2,0,8,105.0*scale)
   if count>16 {
      gui.same_line()
      if gui.button("otherPage",first==0 ? "17–"+to_str(count) : "1–16",72.0*scale) { s["cursor"]=first==0 ? 17 : 1 }
   }
   def ptr e=s.get("engine",0)
   def int play=e ? engine.play_cell(e) : -1
   def gutter=42.0*scale
   def stride=(gui.remaining_w()-gutter)/float(tracks.len)
   def row_h=24.0*scale
   def gap=max(1.0,2.0*scale)
   gui.spacer_px(row_h*float(rows+1))
   def box=gui.last_item_rect()
   def x,y=float(box[0]),float(box[1])
   def active=style("accent","window")
   def selected=style("surface_active","accent")
   def beat=style("surface_active","text")
   def plain=style("surface","text")
   def live=style("ok","window")
   def dim=style("surface","text_faint")
   mut lanes=[]
   for r in range(rows) {
      def int step=first+r
      def top=y+float(r+1)*row_h
      def str label=(step<9 ? "0" : "")+to_str(step+1)
      if gui.button_at("row"+to_str(step),label,[x,top,gutter-gap,row_h-gap],step==cursor ? selected : dim) { s["cursor"]=step+1 }
   }
   for lane in range(tracks.len) {
      def t=tracks.get(lane)
      def left=x+gutter+float(lane)*stride
      def id="track"+to_str(lane)
      def focus=lane==s["track"]
      if gui.button_at(id,t["name"],[left,y,stride-gap,row_h-gap],focus ? active : beat) { s["track"]=lane }
      lanes=lanes.append([left,y,left+stride,y+float(rows+1)*row_h,lane])
      def int override=engine.clip_state(e,lane)&255
      def int playing=override>0 ? override-1 : play>>5
      for r in range(rows) {
         def int step=first+r
         def int note=int(t["patterns"][clip][step])
         def str fx=_command(int(t["commands"][clip*tl.STEPS+step]))
         def str text=note==0 ? "·" : pitch_name(note)
         def sel=focus && step>=cursor && step<cursor+width
         def cur=focus && step==cursor
         def sounding=play>=0 && playing==clip && (play&31)==step
         def bg=cur ? active : (sounding ? live : (sel ? selected : (step%4==0 ? beat : (note==0 ? dim : plain))))
         def top=y+float(r+1)*row_h
         def str label=fx=="" || stride<92.0*scale ? text : text+"  "+fx
         if gui.button_at(id+"."+to_str(step),label,[left,top,stride-gap,row_h-gap],bg) {
            s["track"]=lane s["cursor"]=step+1 s["width"]=1
            if note>0 { s["note"]=note }
         }
         if fx!="" && gui.item_hovered() { _=gui.tooltip(text+"   "+fx) }
      }
   }
   s["lanes"]=lanes
   tools(s,tracks.get(int(s["track"])),clip,count,scale,true)
   gui.text_colored("Shift + Up / Down   Select     Ctrl D   Repeat     − / +   Transpose","text_dim")
}

fn velocity(dict s,dict track,int clip,int first,int number,f64 gutter,f64 unit,f64 scale) {
   def gap=max(1.0,3.0*scale)
   def height=72.0*scale
   gui.spacer_px(height)
   def box=gui.last_item_rect()
   def x,y=float(box[0]),float(box[1])
   def bg=style("surface","text_dim")
   def mouse=gui.mouse_xy()
   gui.paint_text(x+4.0*scale,y+6.0*scale,"Velocity",gui.theme_color("text_dim"),true)
   for col in range(number) {
      def int i=first+col
      def int at=clip*tl.STEPS+i
      def int cmd=int(track["commands"][at])
      def left=x+gutter+unit*float(col)
      def hit=gui.button_at("velocity"+to_str(i),"",[left,y,unit-gap,height],bg)
      if track["patterns"][clip][i]==0 { continue }
      if cmd>=512 {
         gui.paint_text(left+2.0*scale,y+5.0*scale,_command(cmd),gui.theme_color("warn"),true)
         if gui.item_hovered() { _=gui.tooltip("Clear the gate or transpose command to draw velocity") }
         continue
      }
      mut int value=cmd==0 ? 100 : cmd-256
      if gui.item_hovered() && gui.mouse_down() {
         value=int(max(0.0,min(100.0,(y+height-float(mouse[1]))*100.0/height+0.5)))
         if cmd!=256+value { track["commands"][at]=256+value session.edit(s) }
         s["cursor"]=i+1
      } elif hit { s["cursor"]=i+1 }
      def h=max(2.0,(height-6.0*scale)*float(value)*0.01)
      gui.paint_rect(left+3.0*scale,y+height-h-3.0*scale,unit-gap-6.0*scale,h,gui.theme_color(i+1==s.get("cursor",1) ? "ok" : "accent"))
      if gui.item_hovered() { _=gui.tooltip("Velocity   "+to_str(value)+"%") }
   }
}

fn tools(dict s,dict track,int clip,int count,f64 scale,bool expanded=false) {
   if !expanded && !gui.collapsing_header("tracker","Step commands   /   "+track["name"],false) { return }
   def int first=gui.drag_int("blockFirst","Step",min(count,int(s.get("cursor",1))),0.25,1,count,80.0*scale)-1
   s["cursor"]=first+1
   gui.same_line()
   def requested=gui.drag_int("blockWidth","Length",min(count-first,int(s.get("width",1))),0.25,1,count-first,84.0*scale)
   def int width=count-first==1 ? 1 : requested
   s["width"]=width
   def commands=track["commands"]
   def int pos=clip*tl.STEPS+first
   def cmd=int(commands[pos])
   def int prev=cmd>>8
   if gui.remaining_w()>290.0*scale { gui.same_line() }
   def op=gui.combo_box("operation","Command",["None","Velocity","Gate","Transpose"],prev,148.0*scale)
   def initial=op==prev ? cmd%256-(op==3 ? 48 : 0) : (op==3 ? 0 : 100)
   mut value=0
   if op!=0 {
      gui.same_line()
      value=gui.drag_int("argument",op==3 ? "Semitones" : "Percent",initial,0.5,op==3 ? -48 : (op==2 ? 1 : 0),op==3 ? 48 : (op==2 ? 200 : 100),110.0*scale)
   }
   def code=tl.command(op,value)
   if code>=0 && code!=cmd { commands[int(pos)]=int(code) session.edit(s) }

   def compact=gui.remaining_w()<605.0*scale
   if gui.button("copyNotes","Copy",68.0*scale) { _action(s,"copy") }
   gui.same_line()
   def data=s.get("block",[])
   gui.begin_disabled(data.len!=2 || data[0].len>count-first)
   if gui.button("pasteNotes","Paste",68.0*scale) { _action(s,"paste") }
   gui.end_disabled()
   gui.same_line()
   gui.begin_disabled(first+width*2>count)
   if gui.button("repeatNotes","Repeat",76.0*scale) { _action(s,"duplicate") }
   gui.end_disabled()
   gui.same_line()
   if gui.button("clearNotes","Clear",66.0*scale) { _action(s,"clear") }
   if !compact { gui.same_line() }
   gui.begin_disabled(width<2)
   if gui.button("reverseNotes","Reverse",80.0*scale) { _action(s,"reverse") }
   gui.same_line()
   if gui.button("earlier","Shift −",78.0*scale) { _action(s,"rotate",-1) }
   gui.same_line()
   if gui.button("later","Shift +",78.0*scale) { _action(s,"rotate",1) }
   gui.end_disabled()
}
