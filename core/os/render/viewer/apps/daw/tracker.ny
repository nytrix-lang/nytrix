;; Vertical tracker and shared step tools. Editing never requires a live driver.
module core.os.render.viewer.apps.daw.tracker(draw,tools,shortcut,enter,style,pitch_name,velocity,beat_steps,play_step)
use core
use core.math (min,max)
use core.os.sound.daw.engine as engine
use core.os.sound.daw.patterns as patterns
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.noteblocks as note_blocks
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key

def list names=["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]

fn pitch_name(int note) str { names.get(note%12,"?")+to_str(int(note/12)-1) }

fn beat_steps(dict s) int {
   "Session clips use a fixed sixteenth-note grid, independent of the saved meter."
   if s.get("session_mode",false) { return 4 }
   def bar=s["doc"]["bars"][int(s["bar"])]
   int(max(1,16/int(bar[3])))
}

fn play_step(dict s,int lane,int clip,int play) int {
   "The sounding step of this lane and bank, or -1 when it is not sounding."
   if play<0 { return -1 }
   if s.get("session_mode",false) {
      if !s.get("playing",false) || session.playing_clip(s,lane)!=clip { return -1 }
      return play&31
   }
   def ptr e=s.get("engine",0)
   def int override=e ? engine.clip_state(e,lane)&255 : 0
   def int playing=override>0 ? override-1 : play>>5
   playing==clip ? play&31 : -1
}

fn style(str role,str ink) dict {
   def bg=gui.theme_color(role)
   {"active":{"background":bg,"border":bg,"text":gui.theme_color(ink)},
      "hovered":{"background":gui.theme_color("surface_active"),"text":gui.theme_color("text")}}
}

fn _row(dict s,int count) int { min(count,max(1,int(s.get("cursor",1))))-1 }

fn _focus_pitch(dict s,dict track,int clip,int step) {
   def int legacy=int(track["patterns"][clip][step])
   if legacy>0 { s["note"]=legacy return }
   if !s.get("session_mode",false) { return }
   def list notes=tl.note_events(track,clip)
   for row in notes {
      if int(row[0])==step { s["note"]=int(row[1]) return }
   }
}

fn _select(dict s,int lane,int step) {
   _=session.select_track(s,lane)
   s["cursor"]=step+1 s["width"]=1
   _focus_pitch(s,s["doc"]["tracks"][lane],session.active_clip(s),step)
}

fn _inline(f64 need) { if gui.inline_space()>=need { gui.same_line() } }

fn _fit(f64 width) f64 { min(gui.remaining_w(),width) }

fn enter(dict s,int note) bool {
   if note<1 || note>127 || s.get("playing",false) || !s.get("write",true) { return false }
   def int count=session.step_count(s)
   def int row=_row(s,count)
   if s.get("session_mode",false) {
      if !note_blocks.write(s,int(s["track"]),session.active_clip(s),row,note) { return false }
   } elif !session.set_step(s,int(s["track"]),session.active_clip(s),row,note) { return false }
   s["note"]=note
   s["width"]=1
   def int requested=int(s.get("advance",1))
   def int advance=requested<0 ? 0 : (requested>8 ? 8 : requested)
   s["cursor"]=1+(row+advance)%count
   true
}

fn _action(dict s,str op,int amount=0) {
   def song=s["doc"]
   def int count=session.step_count(s)
   def int clip=session.active_clip(s)
   def int first=_row(s,count)
   def int width=min(count-first,max(1,int(s.get("width",1))))
   def t=song["tracks"][int(s["track"])]
   if s.get("session_mode",false) {
      def int lane=int(s["track"])
      if op=="copy" || op=="cut" {
         s["poly_step_board"]=note_blocks.copy(t,clip,first,width)
         if op=="copy" { return }
      }
      if op=="paste" || op=="duplicate" {
         def list data=op=="paste" ? s.get("poly_step_board",[]) : note_blocks.copy(t,clip,first,width)
         def int dest=op=="paste" ? first : first+width
         if data.len!=3 || dest+data[0].len>count || !note_blocks.paste(s,lane,clip,dest,data) {
            s["message"]="Block must fit, including note lengths and onset limits"
            return
         }
         s["cursor"]=dest+1 s["width"]=data[0].len
      } elif !note_blocks.transform(s,lane,clip,first,width,op=="cut" ? "clear" : op,amount) {
         s["message"]="Cannot move notes beyond clip or pitch bounds"
         return
      }
      _focus_pitch(s,t,clip,_row(s,count))
      return
   }
   if op=="copy" || op=="cut" {
      s["block"]=tl.block(t,clip,first,width)
      if op=="copy" { return }
   }
   if op=="paste" || op=="duplicate" {
      def data=op=="paste" ? s.get("block",[]) : tl.block(t,clip,first,width)
      def int dest=op=="paste" ? first : first+width
      if data.len!=2 || dest+data[0].len>count || !tl.paste(t,clip,dest,data) {
         s["message"]="Choose a block that fits in this pattern"
         return
      }
      s["cursor"]=dest+1 s["width"]=data[0].len
   } elif !patterns.transform(t,clip,first,width,op=="cut" ? "clear" : op,amount) {
      s["message"]="Transpose would exceed the MIDI range"
      return
   }
   def int note=int(t["patterns"][clip][_row(s,count)])
   if note>0 { s["note"]=note }
   session.edit(s)
}

fn shortcut(dict s,int k,bool ctrl,bool shift) bool {
   def int count=session.step_count(s)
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
   elif k==key.KEY_LEFT || k==key.KEY_RIGHT { _select(s,(int(s["track"])+tl.TRACKS+(k==key.KEY_LEFT ? -1 : 1))%tl.TRACKS,row) }
   elif k==key.KEY_HOME || k==key.KEY_END { _select(s,int(s["track"]),k==key.KEY_HOME ? 0 : count-1) }
   elif k==key.KEY_UP || k==key.KEY_DOWN || k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN {
      def int jump=k==key.KEY_UP || k==key.KEY_DOWN ? 1 : 4
      def int delta=k==key.KEY_UP || k==key.KEY_PAGE_UP ? -jump : jump
      if shift { s["width"]=max(1,min(count-row,int(s.get("width",1))+delta)) }
      else { _select(s,int(s["track"]),max(0,min(count-1,row+delta))) }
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

fn _pitch_text(list pitches,int limit) str {
   if pitches.len==0 { return "·" }
   mut str out=""
   for i in range(pitches.len) {
      def str next=(out=="" ? "" : " ")+pitch_name(int(pitches[i]))
      def int extra=pitches.len-i-1
      def str suffix=extra>0 ? " +"+to_str(extra) : ""
      if i>0 && out.len+next.len+suffix.len>limit {
         return out+" +"+to_str(pitches.len-i)
      }
      out+=next
   }
   out
}

fn _add_chord(dict s,int kind) {
   def int lane=int(s["track"]),clip=session.active_clip(s),step=_row(s,tl.STEPS),root=int(s.get("note",60))
   def list intervals=kind==0 ? [0] : (kind==1 ? [0,4,7] : [0,3,7])
   if root<1 || root+int(intervals[intervals.len-1])>127 {
      s["message"]="Chord exceeds the MIDI pitch range"
      return
   }
   def dict track=s["doc"]["tracks"][lane]
   def list existing=tl.note_events(track,clip)
   mut list next=[]
   for row in existing { next=next.append(row) }
   def list pitches=note_blocks.onsets(track,clip)[step]
   for interval in intervals {
      def int pitch=root+int(interval)
      mut bool present=false
      for p in pitches { if int(p)==pitch { present=true break } }
      if !present { next=next.append([step,pitch,1,100]) }
   }
   if session.set_notes(s,lane,clip,next) { s["message"]=(kind==0 ? "Added note " : (kind==1 ? "Added major chord " : "Added minor chord "))+pitch_name(root) }
}

fn _action_columns(f64 w,f64 scale) int {
   int(max(2,min(13,int(w/(48.0*scale)))))
}

fn _session_actions(dict s,int first,int width,int count,f64 scale) {
   def list labels=["Add note","Major","Minor","Copy","Cut","Paste","Repeat","Clear","Reverse","Shift −","Shift +","Pitch −","Pitch +"]
   def list icons=["add","piano","piano","copy","cut","paste","duplicate","trash","reverse","back","forward","arrow_down","arrow_up"]
   def list ids=["addNote","addMajor","addMinor","copyNotes","cutNotes","pasteNotes","repeatNotes","clearNotes","reverseNotes","earlier","later","pitchDown","pitchUp"]
   def list ops=["","","","copy","cut","paste","duplicate","clear","reverse","rotate","rotate","transpose","transpose"]
   def list hints=["Add the input pitch at this step","Add a major triad at the input pitch","Add a minor triad at the input pitch","Copy the selected step range (Ctrl C)","Cut the selected step range (Ctrl X)","Replace the destination range (Ctrl V)","Repeat the selected range (Ctrl D)","Clear the selected range (Delete)","Reverse the order of steps in the range","Rotate selected steps one earlier","Rotate selected steps one later","Transpose selection down one semitone","Transpose selection up one semitone"]
   def f64 w=gui.remaining_w(),h=26.0*scale,gap=3.0*scale
   def int columns=_action_columns(w,scale)
   mut int start=0
   while start<labels.len {
      def int n=int(min(columns,labels.len-start))
      def f64 bw=min(112.0*scale,(w-gap*float(n-1))/float(n))
      mut list widths=[]
      for i in range(n) { widths=widths.append(bw) }
      gui.layout_row(widths,gap)
      for i in range(n) {
         def int k=start+i
         def list data=s.get("poly_step_board",[])
         def bool disabled=(k==5 && (data.len!=3 || data[0].len>count-first)) ||
         (k==6 && first+width*2>count) || ((k==8 || k==9 || k==10) && width<2)
         gui.begin_disabled(disabled)
         ;; Major/minor must retain their text distinction. Other commands
         ;; can use the existing vector artwork when the toolbar is compact.
         def bool pressed=k==1 || k==2 ? gui.button(ids[k],labels[k],bw,h) :
         (bw>=104.0*scale ? actions.button(ids[k],icons[k],labels[k],hints[k],bw,h) : actions.icon(ids[k],icons[k],labels[k],hints[k],bw,h))
         if pressed {
            if k<3 { _add_chord(s,k) }
            else { _action(s,ops[k],k==9 || k==11 ? -1 : (k==10 || k==12 ? 1 : 0)) }
            gui.clear_focus()
         }
         if (k==1 || k==2) && gui.item_hovered() { _=gui.tooltip(hints[k]) }
         gui.end_disabled()
      }
      start+=n
   }
}

fn _session_tools(dict s,int count,f64 scale) {
   def int lane=int(s["track"]),clip=session.active_clip(s)
   def dict track=s["doc"]["tracks"][lane]
   def int before=_row(s,count)
   def f64 w=gui.remaining_w(),field=min(126.0*scale,(w-14.0*scale)/4.0)
   def int first=gui.drag_int("blockFirst","Step",before+1,0.25,1,count,field)-1
   s["cursor"]=first+1
   if first!=before { _focus_pitch(s,track,clip,first) }
   _inline(field+4.0*scale)
   def int width=gui.drag_int("blockWidth","Range",int(min(count-first,max(1,int(s.get("width",1))))),0.25,1,count-first,field)
   s["width"]=width
   def int pos=clip*tl.STEPS+first
   def int cmd=int(track["commands"][pos]),prev=cmd>>8
   _inline(field+4.0*scale)
   def bool legacy=int(track["patterns"][clip][first])>0 || cmd!=0
   gui.begin_disabled(!legacy)
   def int op=gui.combo_box("operation","Legacy FX",["None","Velocity","Gate","Transpose"],prev,field)
   def int initial=op==prev ? cmd%256-(op==3 ? 48 : 0) : (op==3 ? 0 : 100)
   mut int value=0
   if op!=0 {
      _inline(field+4.0*scale)
      value=gui.drag_int("argument",op==3 ? "Semitones" : "Percent",initial,0.5,op==3 ? -48 : (op==2 ? 1 : 0),op==3 ? 48 : (op==2 ? 200 : 100),field)
   }
   if gui.item_hovered() { _=gui.tooltip("Legacy step commands affect only the old step note. Piano edits individual note length and velocity.") }
   gui.end_disabled()
   def int code=tl.command(op,value)
   if legacy && code>=0 && code!=cmd { track["commands"][pos]=code session.edit(s) }
   def list pitches=note_blocks.onsets(track,clip)[first]
   def str range_text=width==1 ? "Step "+to_str(first+1) : "Steps "+to_str(first+1)+"–"+to_str(first+width)
   def str bank=["A","B","C","D"][clip]
   def str context=track["name"]+" · Clip "+bank+"  /  "+range_text+"  ·  "+(pitches.len==0 ? "Rest" : _pitch_text(pitches,w>=620.0*scale ? 40 : 14))
   gui.text_colored(context,design.track_color(lane))
   _session_actions(s,first,width,count,scale)
}

fn _page_start(int cursor,int size,int count) int {
   def int page=(cursor/size)*size
   page>count-size ? count-size : page
}

fn _session_draw(dict s,f64 scale) {
   def list tracks=s["doc"]["tracks"]
   def int count=tl.STEPS
   def f64 w=gui.remaining_w()
   if w<110.0*scale || gui.remaining_h()<180.0*scale {
      s["lanes"]=[]
      gui.text_colored("Expand the editor to show the tracker.","text_dim")
      return
   }
   s["write"]=gui.toggle("write","Key input",s.get("write",true))
   _inline(90.0*scale)
   s["advance"]=gui.drag_int("advance","Advance",int(s.get("advance",1)),0.2,0,8,_fit(86.0*scale))
   _inline(90.0*scale)
   s["octave"]=gui.drag_int("octave","Octave",int(s["octave"]),0.2,0,8,_fit(86.0*scale))
   _inline(110.0*scale)
   s["note"]=gui.drag_int("tracker_pitch","Input pitch",int(s.get("note",60)),0.3,1,127,_fit(106.0*scale))
   if gui.item_hovered() { _=gui.tooltip("Input pitch: "+pitch_name(int(s["note"]))+" · Advance 0 layers pitches") }
   if gui.inline_space()>=90.0*scale {
      gui.same_line()
      gui.text_colored(pitch_name(int(s["note"])),design.track_color(int(s["track"])))
   }
   def f64 gutter=min(54.0*scale,w*0.23)
   def int visible=int(max(1,min(tracks.len,int((w-gutter)/(138.0*scale)))))
   def int columns=_action_columns(w,scale)
   def int action_rows=(13+columns-1)/columns
   ;; Reserve a deterministic footer and navigation row; use the remaining
   ;; height for the grid, with complete beats rather than odd-sized pages.
   def bool separate_tracks=visible<tracks.len && w<252.0*scale
   def f64 nav_h=(separate_tracks ? 56.0 : 28.0)*scale,header=48.0*scale
   def f64 reserve=(66.0+float(action_rows)*30.0)*scale
   def f64 grid_h=gui.remaining_h()-nav_h-header-reserve-6.0*scale
   def int capacity=int(grid_h/(19.0*scale))
   if capacity<1 || w-gutter<8.0 {
      s["lanes"]=[]
      gui.text_colored("Expand the editor to show tracker rows.","text_dim")
      return
   }
   def int page_size=int(min(count,capacity>=4 ? (capacity/4)*4 : capacity))
   mut int cursor=_row(s,count)
   mut int first=_page_start(cursor,page_size,count)
   gui.spacer_px(nav_h)
   def nav=gui.last_item_rect()
   def f64 nx=float(nav[0]),ny=float(nav[1]),bw=min(30.0*scale,w*0.22),gap=3.0*scale
   gui.begin_disabled(first==0)
   if gui.button_at("prevRows","‹",[nx,ny,bw,25.0*scale],nil,false,false,false,"Previous beat page") {
      cursor=first>0 ? first-1 : 0 _select(s,int(s["track"]),cursor) gui.clear_focus()
   }
   gui.end_disabled()
   gui.begin_disabled(first+page_size>=count)
   if gui.button_at("nextRows","›",[nx+bw+gap,ny,bw,25.0*scale],nil,false,false,false,"Next beat page") {
      cursor=first+page_size<count ? first+page_size : count-1 _select(s,int(s["track"]),cursor) gui.clear_focus()
   }
   gui.end_disabled()
   first=_page_start(cursor,page_size,count)
   def f64 label_x=nx+2.0*(bw+gap)+4.0*scale
   def f64 label_w=nx+w-label_x-((visible<tracks.len && !separate_tracks) ? 2.0*(bw+gap)+(w>=500.0*scale ? 130.0*scale : 0.0) : 0.0)
   if label_w>1.0 {
      gui.push_clip_rect(label_x,ny,label_w,25.0*scale)
      gui.paint_text(label_x,ny+5.0*scale,(label_w>=126.0*scale ? "Steps " : "")+to_str(first+1)+"–"+to_str(first+page_size)+" / 32",gui.theme_color("text"),true)
      gui.pop_clip_rect()
   }
   if visible<tracks.len {
      def f64 tx=separate_tracks ? nx : nx+w-2.0*(bw+gap)
      def f64 ty=separate_tracks ? ny+28.0*scale : ny
      gui.begin_disabled(int(s["track"])==0)
      if gui.button_at("prevTrack","‹",[tx,ty,bw,25.0*scale],nil,false,false,false,"Previous track") {
         _select(s,int(max(0,int(s["track"])-1)),cursor) gui.clear_focus()
      }
      gui.end_disabled()
      gui.begin_disabled(int(s["track"])==tracks.len-1)
      if gui.button_at("nextTrack","›",[tx+bw+gap,ty,bw,25.0*scale],nil,false,false,false,"Next track") {
         _select(s,int(min(tracks.len-1,int(s["track"])+1)),cursor) gui.clear_focus()
      }
      gui.end_disabled()
      if w>=500.0*scale || separate_tracks {
         def int lo=int(min(tracks.len-visible,(int(s["track"])/visible)*visible))
         def f64 lx=separate_tracks ? tx+2.0*(bw+gap)+4.0*scale : tx-130.0*scale
         def f64 lw=separate_tracks ? nx+w-lx : 126.0*scale
         if lw>1.0 {
            gui.push_clip_rect(lx,ty,lw,25.0*scale)
            gui.paint_text(lx,ty+5.0*scale,"Tracks "+to_str(lo+1)+"–"+to_str(lo+visible)+" / "+to_str(tracks.len),gui.theme_color("text_dim"),true)
            gui.pop_clip_rect()
         }
      }
   }
   def int lane_first=int(min(tracks.len-visible,(int(s["track"])/visible)*visible))
   def int width=int(min(count-cursor,max(1,int(s.get("width",1)))))
   def f64 row_h=grid_h/float(page_size),stride=(w-gutter)/float(visible)
   gui.spacer_px(header+grid_h)
   def rect=gui.last_item_rect()
   def f64 x=float(rect[0]),y=float(rect[1])
   def selected=style("surface_active","accent"),beat_bg=style("surface_hover","text"),plain=style("surface","text"),live=style("surface","text"),dim=style("window","text_faint")
   gui.paint_rect(x,y,w,header,gui.theme_color("window"))
   gui.paint_text(x+4.0*scale,y+5.0*scale,"Step",gui.theme_color("text"),true)
   gui.paint_text(x+4.0*scale,y+29.0*scale,"Clip",gui.theme_color("text_dim"),true)
   for r in range(page_size) {
      def int step=first+r
      def f64 top=y+header+float(r)*row_h
      def str label=(step<9 ? "0" : "")+to_str(step+1)
      if step%4==0 && gutter>=52.0*scale { label=to_str(step/4+1)+":"+label }
      if gui.button_at("row"+to_str(step),label,[x,top,gutter-2.0*scale,row_h-1.0],step==cursor ? selected : (step%4==0 ? beat_bg : dim)) { _select(s,int(s["track"]),step) }
      if step%4==0 { gui.paint_rect(x,top,2.0*scale,row_h-1.0,gui.theme_color(step==cursor ? "accent" : "border")) }
   }
   def ptr e=s.get("engine",0)
   def int play=e ? engine.play_cell(e) : -1
   mut list lanes=[]
   for col in range(visible) {
      def int lane=lane_first+col
      def dict track=tracks[lane]
      mut int clip=session.selected_clip(s,lane)
      def f64 left=x+gutter+float(col)*stride
      def str id="track"+to_str(lane)
      def bool focus=lane==int(s["track"])
      def str bank=["A","B","C","D"][clip]
      if gui.button_at(id,track["name"],[left,y,stride-2.0*scale,24.0*scale],design.track_style(lane,focus),false,focus,false,bank+" · "+track["name"]) { _select(s,lane,cursor) }
      def f64 bank_w=(stride-5.0*scale)/4.0
      def int active=s.get("playing",false) ? session.playing_clip(s,lane) : -1
      def int pending=session.queued_clip(s,lane)
      for b in range(4) {
         def bool chosen=b==clip
         def style_b=chosen ? design.track_style(lane,true) : (b==active ? live : plain)
         def f64 bx=left+float(b)*(bank_w+1.0*scale)
         def str state=(b==active ? ", playing" : "")+(b==pending ? ", queued" : "")
         if gui.button_at(id+".bank"+to_str(b),["A","B","C","D"][b],[bx,y+25.0*scale,bank_w,21.0*scale],style_b,true,chosen,false,track["name"]+" · Edit clip "+["A","B","C","D"][b]+state) {
            if session.select_clip(s,lane,b) { clip=b _focus_pitch(s,track,clip,_row(s,count)) }
            gui.clear_focus()
         }
         if b==active || b==pending {
            gui.paint_rect(bx+2.0*scale,y+43.0*scale,max(1.0,bank_w-4.0*scale),2.0*scale,gui.theme_color(b==pending ? "warn" : "ok"))
         }
         if gui.item_hovered() { _=gui.tooltip("Edit clip "+["A","B","C","D"][b]+" without launching it") }
      }
      lanes=lanes.append([left,y,left+stride,y+header+grid_h,lane])
      def int sounding=play_step(s,lane,clip,play)
      def list onsets=note_blocks.onsets(track,clip)
      for r in range(page_size) {
         def int step=first+r
         def list pitches=onsets[step]
         def str fx=_command(int(track["commands"][clip*tl.STEPS+step]))
         def int limit=int(max(4,(stride-12.0*scale)/(7.5*scale)))
         def str short=_pitch_text(pitches,limit)
         def str label=fx!="" && short.len+fx.len+2<=limit ? short+"  "+fx : short
         def bool sel=focus && step>=cursor && step<cursor+width
         def bool cur=focus && step==cursor
         def bg=cur ? design.track_style(lane,true) : (sel ? selected : (step%4==0 ? beat_bg : (pitches.len==0 ? dim : plain)))
         def f64 top=y+header+float(r)*row_h
         def str full=pitches.len>1 ? _pitch_text(pitches,256)+(fx!="" ? "  "+fx : "") : label
         if gui.button_at(id+"."+to_str(step),"",[left,top,stride-2.0*scale,row_h-1.0],bg,false,false,false,full) {
            _select(s,lane,step)
         }
         gui.push_clip_rect(left+3.0*scale,top+1.0,max(1.0,stride-8.0*scale),max(1.0,row_h-3.0))
         def f64 ty=top+max(2.0,(row_h-15.0*scale)*0.5)
         def bool show_fx=fx!="" && short.len+fx.len+2<=limit
         gui.paint_text(left+8.0*scale,ty,short,pitches.len==0 ? gui.theme_color("text_faint") : (cur ? gui.theme_color("text") : design.track_color(lane)),true)
         if show_fx { gui.paint_text(left+stride-(float(fx.len)*7.0+9.0)*scale,ty,fx,gui.theme_color("text_dim"),true) }
         gui.pop_clip_rect()
         if step%4==0 { gui.paint_rect(left,top,stride-2.0*scale,1.0,gui.theme_color("border")) }
         if cur || pitches.len>1 { gui.paint_rect(left+2.0*scale,top+3.0*scale,2.0*scale,max(1.0,row_h-7.0*scale),design.track_color(lane)) }
         if sounding==step { gui.paint_rect(left,top+row_h-3.0,max(1.0,stride-2.0*scale),2.0,gui.theme_color("ok")) }
         if gui.item_hovered() { _=gui.tooltip(track["name"]+" · Clip "+["A","B","C","D"][clip]+" · Step "+to_str(step+1)+" · "+(pitches.len==0 ? "Rest" : full)) }
      }
   }
   s["lanes"]=lanes
   _session_tools(s,count,scale)
}

fn draw(dict s,f64 scale) {
   if s.get("session_mode",false) { _session_draw(s,scale) return }
   def song=s["doc"]
   def int count=session.step_count(s)
   def int beat=beat_steps(s)
   mut int cursor=_row(s,count)
   def tracks=song["tracks"]
   def w=gui.remaining_w()
   s["write"]=gui.toggle("write","Input",s.get("write",true))
   _inline(106.0*scale)
   s["advance"]=gui.drag_int("advance","Advance",int(s.get("advance",1)),0.2,0,8,_fit(100.0*scale))
   _inline(100.0*scale)
   s["octave"]=gui.drag_int("octave","Octave",int(s["octave"]),0.2,0,8,_fit(94.0*scale))
   ;; A full 16-step bar should fit above the command controls on a laptop.
   def row_h=max(gui._item_h(),22.0*scale)
   def bool expanded=w>=650.0*scale && gui.remaining_h()>340.0*scale
   def reserve=(expanded ? 124.0 : 80.0)*scale
   def gutter=min(44.0*scale,w*0.26)
   def int visible=int(max(1,min(tracks.len,int((w-gutter)/(80.0*scale)))))
   def int page_size=int(max(1,min(16,int((gui.remaining_h()-reserve-(visible<tracks.len ? 64.0 : 32.0)*scale)/row_h)-1)))
   mut int first=int(cursor/page_size)*page_size
   if page_size<count {
      if actions.icon("prevRows","back","Previous steps","Previous steps",30.0*scale) { cursor=int(max(0,first-page_size)) _select(s,int(s["track"]),cursor) }
      if gui.item_hovered() { _=gui.tooltip("Previous steps") }
      _inline(36.0*scale)
      if actions.icon("nextRows","forward","Next steps","Next steps",30.0*scale) { cursor=int(min(count-1,first+page_size)) _select(s,int(s["track"]),cursor) }
      if gui.item_hovered() { _=gui.tooltip("Next steps") }
      first=int(cursor/page_size)*page_size
      _inline(100.0*scale)
      gui.text_colored(to_str(first+1)+"–"+to_str(min(count,first+page_size))+" / "+to_str(count),"text_dim")
   }
   def int rows=int(min(count-first,page_size))
   def int width=int(min(count-cursor,max(1,int(s.get("width",1)))))
   if visible<tracks.len {
      if actions.button("prevTrack","back","Track","Previous track",78.0*scale) { _select(s,max(0,int(s["track"])-1),cursor) }
      _inline(84.0*scale)
      if actions.button("nextTrack","forward","Track","Next track",78.0*scale) { _select(s,min(tracks.len-1,int(s["track"])+1),cursor) }
   }
   def int lane_first=int(min(tracks.len-visible,int(int(s["track"])/visible)*visible))
   if gui.remaining_h()<row_h*2.0 || w-gutter<8.0 {
      s["lanes"]=[]
      gui.text_colored("Expand the editor to show the tracker.","text_dim")
      return
   }
   def ptr e=s.get("engine",0)
   def int play=e ? engine.play_cell(e) : -1
   def stride=(w-gutter)/float(visible)
   def gap=max(1.0,2.0*scale)
   gui.spacer_px(row_h*float(rows+1))
   def box=gui.last_item_rect()
   def x,y=float(box[0]),float(box[1])
   def selected=style("surface_active","accent")
   def beat_bg=style("surface_active","text")
   def plain=style("surface","text")
   def live=style("ok","window")
   def dim=style("surface","text_faint")
   mut lanes=[]
   gui.paint_text(x+3.0*scale,y+4.0*scale,"Step",gui.theme_color("text_dim"),true)
   for r in range(rows) {
      def int step=first+r
      def top=y+float(r+1)*row_h
      def str label=(step<9 ? "0" : "")+to_str(step+1)
      if gui.button_at("row"+to_str(step),label,[x,top,gutter-gap,row_h-gap],step==cursor ? selected : (step%beat==0 ? beat_bg : dim)) { _select(s,int(s["track"]),step) }
   }
   for col in range(visible) {
      def int lane=lane_first+col
      def t=tracks.get(lane)
      def int clip=session.selected_clip(s,lane)
      def left=x+gutter+float(col)*stride
      def id="track"+to_str(lane)
      def focus=lane==s["track"]
      def active=design.track_style(lane,true)
      if gui.button_at(id,t["name"],[left,y,stride-gap,row_h-gap],design.track_style(lane,focus)) { _select(s,lane,cursor) }
      gui.paint_rect(left+2.0*scale,y+3.0*scale,2.0*scale,row_h-8.0*scale,design.track_color(lane))
      lanes=lanes.append([left,y,left+stride,y+float(rows+1)*row_h,lane])
      def int sounding_step=play_step(s,lane,clip,play)
      for r in range(rows) {
         def int step=first+r
         def int note=int(t["patterns"][clip][step])
         def str fx=_command(int(t["commands"][clip*tl.STEPS+step]))
         def str text=note>0 ? pitch_name(note) : "·"
         def sel=focus && step>=cursor && step<cursor+width
         def cur=focus && step==cursor
         def sounding=sounding_step==step
         def bg=cur ? active : (sounding ? live : (sel ? selected : (step%beat==0 ? beat_bg : (note==0 ? dim : plain))))
         def top=y+float(r+1)*row_h
         def str label=fx=="" || stride<92.0*scale ? text : text+"  "+fx
         if gui.button_at(id+"."+to_str(step),label,[left,top,stride-gap,row_h-gap],bg) {
            _select(s,lane,step)
         }
         if gui.item_hovered() { _=gui.tooltip(t["name"]+" · Step "+to_str(step+1)+" · "+(note==0 ? "Rest" : text)+(fx!="" ? " · "+fx : "")) }
      }
   }
   s["lanes"]=lanes
   ;; A cell can change the focused lane while this frame is drawn.
   ;; Resolve its selected bank again before editing the command controls.
   tools(s,tracks.get(int(s["track"])),session.active_clip(s),count,scale,expanded)
   gui.text_colored(w>=530.0*scale ? "Shift ↑/↓ Select · Ctrl D Repeat · −/+ Transpose" : "Shift ↑/↓ Select · −/+ Pitch","text_dim")
}

fn velocity(dict s,dict track,int clip,int first,int number,f64 gutter,f64 unit,f64 scale) {
   if number<1 || unit<=1.0 { return }
   def gap=min(unit*0.18,max(1.0,3.0*scale))
   def height=64.0*scale
   gui.spacer_px(height)
   def box=gui.last_item_rect()
   def x,y=float(box[0]),float(box[1])
   def bg=style("surface","text_dim")
   def mouse=gui.mouse_xy()
   def origin=gui.mouse_press_xy()
   ;; A note, slider, or header drag must not paint velocity when it crosses
   ;; this lane. Only a press that began in this velocity lane owns painting.
   def painting=gui.mouse_down() && float(origin[0])>=x+gutter &&
   float(origin[0])<x+gutter+unit*float(number) && float(origin[1])>=y && float(origin[1])<y+height
   def color=design.track_color(int(s["track"]))
   def int beat=beat_steps(s)
   def list surface=gui.theme_color("surface"),border=gui.theme_color("border")
   gui.paint_rect(x,y,gutter+unit*float(number),height,gui.theme_color("window"))
   gui.paint_rect(x,y,gutter,height,surface)
   def bool mode=s.get("session_mode",false)
   def list extra=mode ? tl.note_events(track,clip) : []
   if gutter>=30.0*scale {
      gui.paint_text(x+4.0*scale,y+4.0*scale,gui.menu_label_width("Velocity")<=gutter-8.0*scale ? "Velocity" : "Vel",gui.theme_color("text_dim"),true)
      gui.paint_text(x+4.0*scale,y+20.0*scale,"100%",gui.theme_color("text_faint"),true)
      gui.paint_text(x+4.0*scale,y+height-16.0*scale,"0%",gui.theme_color("text_faint"),true)
   }
   for col in range(number) {
      def int i=first+col
      def int at=clip*tl.STEPS+i
      def int cmd=int(track["commands"][at])
      def left=x+gutter+unit*float(col)
      def hit=gui.button_at("velocity"+to_str(i),"",[left,y,unit-gap,height],i+1==int(s.get("cursor",1)) ? design.track_style(int(s["track"]),true) : bg)
      gui.paint_rect(left,y,i%beat==0 ? max(1.0,1.5*scale) : 1.0,height,i%beat==0 ? border : design.blend(surface,border,0.5))
      gui.paint_rect(left,y+height*0.5,unit-gap,1.0,design.blend(surface,border,0.5))
      mut int voices=0
      mut int total=0
      for row in extra {
         if int(row[0])==i { voices+=1 total+=int(row[3]) }
      }
      def bool legacy=int(track["patterns"][clip][i])>0
      if !legacy && voices==0 { continue }
      if voices==0 && cmd>=512 {
         if unit>=30.0*scale { gui.paint_text(left+2.0*scale,y+5.0*scale,_command(cmd),gui.theme_color("warn"),true) }
         if hit { s["cursor"]=i+1 s["width"]=1 _focus_pitch(s,track,clip,i) }
         if gui.item_hovered() { _=gui.tooltip("Clear the gate or transpose command to draw velocity") }
         continue
      }
      mut int value=cmd==0 || cmd>=512 ? 100 : cmd-256
      if voices>0 {
         if legacy { total+=int(float(value)*1.27+0.5) voices+=1 }
         value=int(float(total)*100.0/(127.0*float(voices))+0.5)
      }
      if gui.item_hovered() && painting {
         value=int(max(0.0,min(100.0,(y+height-float(mouse[1]))*100.0/height+0.5)))
         if mode {
            def int midi=int(float(value)*1.27+0.5)
            _=note_blocks.velocity(s,int(s["track"]),clip,i,midi<1 ? 1 : midi)
         } elif cmd!=256+value && (cmd!=0 || value!=100) { track["commands"][at]=256+value session.edit(s) }
         s["cursor"]=i+1 s["width"]=1 _focus_pitch(s,track,clip,i)
      } elif hit { s["cursor"]=i+1 s["width"]=1 _focus_pitch(s,track,clip,i) }
      def inset=min(unit*0.12,3.0*scale)
      def h=max(1.0,(height-6.0*scale)*float(value)*0.01)
      _=gui.paint_rounded_rect(left+inset,y+height-h-3.0*scale,unit-gap-2.0*inset,h,min(2.0*scale,unit*0.1),i+1==int(s.get("cursor",1)) ? color : design.blend(color,surface,0.16))
      if i+1==s.get("cursor",1) { gui.paint_rect(left+inset,y+height-h-3.0*scale,unit-gap-2.0*inset,1.0,gui.theme_color("text")) }
      if gui.item_hovered() { _=gui.tooltip((mode ? "Step note velocities · " : "Velocity   ")+to_str(value)+"%") }
   }
}

fn tools(dict s,dict track,int clip,int count,f64 scale,bool expanded=false) {
   def bool mode=s.get("session_mode",false)
   if !expanded && !gui.collapsing_header("tracker",(mode ? "Step range & commands  /  " : "Step commands   /   ")+track["name"],false) { return }
   def int first=gui.drag_int("blockFirst","Step",_row(s,count)+1,0.25,1,count,_fit(80.0*scale))-1
   s["cursor"]=first+1
   _inline(90.0*scale)
   def requested=gui.drag_int("blockWidth","Length",min(count-first,max(1,int(s.get("width",1)))),0.25,1,count-first,_fit(84.0*scale))
   def int width=count-first==1 ? 1 : requested
   s["width"]=width
   def commands=track["commands"]
   def int pos=clip*tl.STEPS+first
   def cmd=int(commands[pos])
   def int prev=cmd>>8
   _inline(154.0*scale)
   def op=gui.combo_box("operation","Command",["None","Velocity","Gate","Transpose"],prev,_fit(148.0*scale))
   def initial=op==prev ? cmd%256-(op==3 ? 48 : 0) : (op==3 ? 0 : 100)
   mut value=0
   if op!=0 {
      _inline(116.0*scale)
      value=gui.drag_int("argument",op==3 ? "Semitones" : "Percent",initial,0.5,op==3 ? -48 : (op==2 ? 1 : 0),op==3 ? 48 : (op==2 ? 200 : 100),_fit(110.0*scale))
   }
   if mode && op!=0 { _=gui.tooltip("Commands affect legacy step notes only; use Piano for individual note properties.") }
   def code=tl.command(op,value)
   if code>=0 && code!=cmd { commands[int(pos)]=int(code) session.edit(s) }
   if actions.button("copyNotes","copy","Copy","Copy step range",_fit(76.0*scale)) { _action(s,"copy") }
   _inline(74.0*scale)
   def list data=mode ? s.get("poly_step_board",[]) : s.get("block",[])
   def int fields=mode ? 3 : 2
   gui.begin_disabled(data.len!=fields || data[0].len>count-first)
   if actions.button("pasteNotes","paste","Paste","Paste step range",_fit(78.0*scale)) { _action(s,"paste") }
   gui.end_disabled()
   _inline(82.0*scale)
   gui.begin_disabled(first+width*2>count)
   if actions.button("repeatNotes","duplicate","Repeat","Repeat step range",_fit(88.0*scale)) { _action(s,"duplicate") }
   gui.end_disabled()
   _inline(72.0*scale)
   if actions.button("clearNotes","trash","Clear","Clear step range",_fit(76.0*scale)) { _action(s,"clear") }
   _inline(86.0*scale)
   gui.begin_disabled(width<2)
   if actions.button("reverseNotes","reverse","Reverse","Reverse step range",_fit(92.0*scale)) { _action(s,"reverse") }
   _inline(84.0*scale)
   if actions.button("earlier","back","Shift","Rotate selected steps earlier",_fit(78.0*scale)) { _action(s,"rotate",-1) }
   _inline(84.0*scale)
   if actions.button("later","forward","Shift","Rotate selected steps later",_fit(78.0*scale)) { _action(s,"rotate",1) }
   gui.end_disabled()
}
