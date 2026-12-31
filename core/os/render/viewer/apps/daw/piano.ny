;; Studio and Session piano roll with backward-compatible legacy embedding.
module core.os.render.viewer.apps.daw.piano(draw,event,cancel,hit)
use core
use core.math (min,max)
use core.os.sound.daw.engine as engine
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.tracker as tracker
use core.os.render.viewer.apps.daw.poly as poly
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.graph as graph
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.apps.daw.clips as clips
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key

;; The note editor also lives in the Arrangement's docked editor. There it
;; owns the keyboard only after a click inside it (clips get it back on a
;; clip click); pointer events are routed by its own hit rectangle.
fn _docked(dict s) bool {
   s.get("studio",false) && int(s.get("tab",0))==4 && !s.get("session_mode",false) &&
   s.get("detail_open",true) && int(s.get("detail_mode",0))==0 && s.get("piano_rect",[]).len==8
}

fn _editing(dict s,int typ,any data) bool {
   if int(s.get("tab",0))==1 { return true }
   if !_docked(s) { return false }
   if typ==key.EVENT_KEY_PRESSED || typ==key.EVENT_KEY_RELEASED { return s.get("notes_focus",false) }
   if typ==key.EVENT_MOUSE_BUTTON_PRESSED && is_dict(data) {
      def list r=s["piano_rect"],k=s.get("piano_keys_rect",[])
      def f64 x=float(data.get("x",-1)),y=float(data.get("y",-1))
      def f64 left=k.len==4 ? float(k[0]) : float(r[0])
      s["notes_focus"]=x>=left && y>=float(r[1])-30.0 && x<float(r[0])+float(r[2]) && y<float(r[1])+float(r[3])+90.0
   }
   true
}

fn _poly_mode(dict s) bool { s.get("studio",false) || s.get("session_mode",false) }

fn _context(dict s) list {
   [int(s["track"]),session.active_clip(s),session.step_count(s),s.get("session_mode",false) ? -1 : int(s["bar"])]
}

fn _same_context(list a,list b) bool {
   a.len==4 && b.len==4 && a[0]==b[0] && a[1]==b[1] && a[2]==b[2] && a[3]==b[3]
}

fn cancel(dict s) {
   s["piano_drag"]=[]
   s["piano_target"]=[]
   s["piano_rect"]=[]
   s["piano_context"]=[]
   s["piano_keys_rect"]=[]
   poly.cancel(s)
}

fn hit(dict s,f64 x,f64 y) list {
   def r=s.get("piano_rect",[])
   if r.len!=8 || !_same_context(s.get("piano_context",[]),_context(s)) { return [-1,-1] }
   if float(r[5])<=0.0 || float(r[7])<=0.0 || x<float(r[0]) || y<float(r[1]) ||
   x>=float(r[0])+float(r[2]) || y>=float(r[1])+float(r[3]) { return [-1,-1] }
   def int step=int(r[4])+int((x-float(r[0]))/float(r[5]))
   def int pitch=int(r[6])-int((y-float(r[1]))/float(r[7]))
   if step<0 || step>=session.step_count(s) || pitch<1 || pitch>127 { return [-1,-1] }
   [step,pitch]
}

fn _select(dict s,int step,int note) {
   s["cursor"]=step+1
   s["width"]=1
   if note>0 { s["note"]=note }
}

fn _move(dict s,dict track,int clip,int src,int dst,int pitch) bool {
   def cells=track["patterns"][clip]
   def commands=track["commands"]
   def a=clip*tl.STEPS+src,b=clip*tl.STEPS+dst
   if src!=dst && (int(cells[dst])!=0 || int(commands[b])!=0) {
      s["message"]="Destination step is occupied"
      return false
   }
   if src==dst && int(cells[src])==pitch { return false }
   if src!=dst {
      def cmd=int(commands[a])
      if !session.set_step(s,int(s["track"]),clip,src,0) { return false }
      commands[a]=0
      commands[b]=cmd
   }
   if !session.set_step(s,int(s["track"]),clip,dst,pitch) { return false }
   _select(s,dst,pitch)
   true
}

fn _erase(dict s,dict track,int clip,int step) {
   if session.set_step(s,int(s["track"]),clip,step,0) {
      track["commands"][clip*tl.STEPS+step]=0
      _select(s,step,0)
   }
}

fn _key(dict s,dict data) bool {
   def k=int(data.get("key",0))
   def mods=int(data.get("mods",data.get("mod",0)))
   def bool ctrl=(mods&key.MOD_CONTROL)!=0,shift=(mods&key.MOD_SHIFT)!=0,alt=(mods&key.MOD_ALT)!=0
   if s.get("piano_drag",[]).len>0 {
      if k==key.KEY_ESCAPE { s["piano_drag"]=[] s["piano_target"]=[] return true }
      return false
   }
   def ctx=_context(s)
   def int lane=ctx[0],clip=ctx[1],count=ctx[2]
   def t=s["doc"]["tracks"][lane]
   def cells=t["patterns"][clip]
   def step=max(0,min(count-1,int(s.get("cursor",1))-1))
   if ctrl { return tracker.shortcut(s,k,true,shift) }
   if k==key.KEY_DELETE || k==key.KEY_BACKSPACE { return tracker.shortcut(s,k,false,shift) }
   if k==key.KEY_LEFT || k==key.KEY_RIGHT {
      def dst=max(0,min(count-1,step+(k==key.KEY_LEFT ? -1 : 1)))
      if alt && int(cells[step])>0 { _=_move(s,t,clip,step,dst,int(cells[step])) }
      elif shift { s["width"]=max(1,min(count-step,int(s.get("width",1))+(k==key.KEY_LEFT ? -1 : 1))) }
      else { _select(s,dst,int(cells[dst])) }
   } elif k==key.KEY_UP || k==key.KEY_DOWN || k==key.KEY_MINUS || k==key.KEY_EQUAL {
      def int delta=(k==key.KEY_UP || k==key.KEY_EQUAL ? 1 : -1)*(shift ? 12 : 1)
      if int(cells[step])>0 {
         if tracker.shortcut(s,delta>0 ? key.KEY_EQUAL : key.KEY_MINUS,false,shift) {
            s["note"]=int(cells[step])
         }
      } else { s["note"]=max(1,min(127,int(s.get("note",60))+delta)) }
      s["piano_reveal"]=true
   } elif k==key.KEY_HOME || k==key.KEY_END {
      def dst=k==key.KEY_HOME ? 0 : count-1
      _select(s,dst,int(cells[dst]))
   } elif k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN {
      s["piano_high"]=max(1,min(127,int(s.get("piano_high",71))+(k==key.KEY_PAGE_UP ? 12 : -12)))
      s["piano_reveal"]=false
      return true
   } elif k==key.KEY_ENTER {
      def pitch=int(s.get("note",60))
      if int(cells[step])!=pitch && session.set_step(s,lane,clip,step,pitch) { _select(s,step,pitch) }
   } else { return false }
   s["piano_reveal"]=true
   true
}

fn event(dict s,int typ,any data) bool {
   if typ==key.EVENT_FOCUS_OUT || typ==key.EVENT_WINDOW_RESIZED || typ==key.EVENT_SCALE_UPDATED { cancel(s) return false }
   if s.get("browse",false) || !_editing(s,typ,data) {
      if int(s.get("tab",0))!=1 && !_docked(s) { cancel(s) }
      return false
   }
   if !is_dict(data) { return false }
   if _poly_mode(s) {
      def list ctx=_context(s)
      def int count=int(ctx[2])
      def list at=hit(s,float(data.get("x",-1)),float(data.get("y",-1)))
      if typ==key.EVENT_MOUSE_SCROLL && int(at[0])>=0 && !gui.any_popup_open() {
         if s.get("poly_drag",[]).len>0 { return true }
         def f64 dy=float(data.get("dy",0.0))
         if dy==0.0 { return false }
         def int direction=dy>0.0 ? 1 : -1
         if (int(data.get("mods",data.get("mod",0)))&key.MOD_SHIFT)!=0 {
            def list r=s["piano_rect"]
            def int span=_span(float(r[2]),gui.scale(),s.get("piano_detail",false),count)
            if span<count {
               def int dst=int(r[4])-direction*span
               poly.navigate(s,ctx,dst<0 ? 0 : (dst>=count ? count-1 : dst))
            }
         } else {
            def int high=int(s.get("piano_high",71))+direction*3
            s["piano_high"]=high<1 ? 1 : (high>127 ? 127 : high)
            s["piano_fit"]=false s["piano_reveal"]=false
         }
         return true
      }
      return poly.event(s,typ,data,ctx,at)
   }
   if typ==key.EVENT_KEY_PRESSED { return _key(s,data) }
   if typ!=key.EVENT_MOUSE_BUTTON_PRESSED && typ!=key.EVENT_MOUSE_BUTTON_RELEASED && typ!=key.EVENT_MOUSE_POS_CHANGED { return false }
   def drag=s.get("piano_drag",[])
   def at=hit(s,float(data.get("x",-1)),float(data.get("y",-1)))
   if typ==key.EVENT_MOUSE_POS_CHANGED {
      if drag.len==0 { return false }
      s["piano_target"]=at
      return true
   }
   def int button=int(data.get("button",-1))
   def ctx=_context(s)
   def int lane=ctx[0],clip=ctx[1]
   def t=s["doc"]["tracks"][lane]
   def cells=t["patterns"][clip]
   if typ==key.EVENT_MOUSE_BUTTON_PRESSED {
      if gui.any_popup_open() || int(at[0])<0 || (button!=0 && button!=1) { return false }
      def int step=at[0],pitch=at[1]
      gui.clear_focus()
      if button==1 {
         if int(cells[step])==pitch { _erase(s,t,clip,step) }
         return true
      }
      def int old=int(cells[step])
      _select(s,step,old>0 ? old : pitch)
      s["piano_drag"]=[ctx,step,pitch,old,int(t["commands"][clip*tl.STEPS+step])]
      s["piano_target"]=at
      return true
   }
   if button!=0 || drag.len!=5 { return false }
   s["piano_drag"]=[]
   s["piano_target"]=[]
   if !_same_context(drag[0],ctx) || int(at[0])<0 { return true }
   def int src=drag[1],pitch=drag[2],old=drag[3]
   def int dst=at[0],target=at[1]
   if int(cells[src])!=old || int(t["commands"][clip*tl.STEPS+src])!=int(drag[4]) { return true }
   if src==dst && pitch==target {
      if old!=pitch { _=session.set_step(s,lane,clip,src,pitch) }
      _select(s,src,pitch)
   } elif old>0 && old==pitch { _=_move(s,t,clip,src,dst,target) }
   return true
}

fn _inline(f64 need) { if gui.inline_space()>=need { gui.same_line() } }

fn _span(f64 grid_w,f64 scale,bool detail,int count) int {
   def int capacity=int(grid_w/((detail ? 38.0 : 17.0)*scale))
   if capacity>=count { return count }
   capacity>=16 ? 16 : (capacity>=8 ? 8 : (capacity>=4 ? 4 : (capacity>=2 ? 2 : 1)))
}

fn _nav(dict s,list ctx,f64 scale,int span,int first,int high) int {
   def f64 w=gui.remaining_w(),h=26.0*scale,gap=3.0*scale
   def bool detail=s.get("piano_detail",false)
   def int count=int(ctx[2])
   def int buttons=span<count ? 6 : 4
   def f64 bw=min((w>=560.0*scale ? 100.0 : 54.0)*scale,(w-gap*float(buttons-1))/float(buttons))
   def bool label=bw>=96.0*scale && w>=560.0*scale
   def bool context=w-float(buttons)*(bw+gap)>=165.0*scale
   mut list widths=[]
   for i in range(buttons) { widths=widths.append(bw) }
   if context { widths=widths.append(0.0) }
   gui.layout_row(widths,gap)
   mut int pitch=high
   def bool down=label ? actions.button("piano_oct_down","arrow_down","Octave","Lower visible octave (Page Down or scroll)",bw,h) : actions.icon("piano_oct_down","arrow_down","Lower octave","Lower visible octave (Page Down or scroll)",bw,h)
   if down { pitch-=12 s["piano_fit"]=false s["piano_reveal"]=false gui.clear_focus() }
   def bool up=label ? actions.button("piano_oct_up","arrow_up","Octave","Raise visible octave (Page Up or scroll)",bw,h) : actions.icon("piano_oct_up","arrow_up","Raise octave","Raise visible octave (Page Up or scroll)",bw,h)
   if up { pitch+=12 s["piano_fit"]=false s["piano_reveal"]=false gui.clear_focus() }
   def bool fit=label ? actions.button("piano_fit","frame_selection","Fit","Fit occupied pitch range",bw,h) : actions.icon("piano_fit","frame_selection","Fit pitches","Fit occupied pitch range",bw,h)
   if fit { s["piano_fit"]=true gui.clear_focus() }
   def bool zoom=label ? actions.button("piano_zoom",detail ? "zoom_out" : "zoom_in",detail ? "Fit time" : "Detail",detail ? "Show as much of the loop as fits" : "Zoom into fewer steps",bw,h,detail) : actions.icon("piano_zoom",detail ? "zoom_out" : "zoom_in",detail ? "Fit time" : "Detail",detail ? "Show as much of the loop as fits" : "Zoom into fewer steps",bw,h,detail)
   if zoom { s["piano_detail"]=!detail gui.clear_focus() }
   if span<count {
      gui.begin_disabled(first==0)
      if actions.icon("piano_prev","back","Previous beats","Previous beats",bw,h) {
         poly.navigate(s,ctx,first<span ? 0 : first-span) gui.clear_focus()
      }
      gui.end_disabled()
      gui.begin_disabled(first+span>=count)
      if actions.icon("piano_next","forward","Next beats","Next beats",bw,h) {
         poly.navigate(s,ctx,first+span) gui.clear_focus()
      }
      gui.end_disabled()
   }
   if context { gui.text_cell(to_str(int(min(span,count-first)))+" steps · 1/16 grid") }
   pitch
}

;; The time ruler and pitch rows share the arrangement's quiet neutral
;; surfaces. Beat/bar divisions carry hierarchy; track ink marks the cursor.
fn _paint_grid(int lane,int pitch_focus,int cursor,int width,f64 x,f64 y,f64 key_w,f64 head,list r,int rows,int number,int beat_steps,int bar_steps,f64 scale) {
   def f64 gx=float(r[0]),gy=float(r[1]),grid_w=float(r[2]),grid_h=float(r[3]),unit=float(r[5]),rh=float(r[7])
   def int first=int(r[4]),high=int(r[6])
   def list color=design.track_color(lane),text=gui.theme_color("text"),dim=gui.theme_color("text_dim"),surface=gui.theme_color("surface"),window=gui.theme_color("window"),border=gui.theme_color("border")
   ;; Keep the keyboard's light/dark distinction in either theme. Its
   ;; neutrals still take a little of the surrounding surface color.
   def list key_light=design.blend(surface,[0.92,0.93,0.94,1.0],0.70),key_dark=design.blend(window,[0.09,0.10,0.12,1.0],0.80)
   def list key_ink=[0.10,0.11,0.13,1.0],key_pale=[0.89,0.91,0.93,1.0]
   def list line=design.blend(surface,border,0.50)
   gui.paint_rect(x,y,key_w+grid_w,head,window)
   if key_w>=40.0*scale { gui.paint_text(x+5.0*scale,y+4.0*scale,"Pitch",dim,true) }
   for row in range(rows) {
      def int pitch=high-row
      def bool black=[1,3,6,8,10].contains(pitch%12),focus=pitch==pitch_focus,octave=pitch%12==0
      def f64 top=gy+float(row)*rh
      gui.paint_rect(x,top,key_w,rh,key_light)
      if black { gui.paint_rect(x,top,key_w*0.78,rh,key_dark) }
      if focus { gui.paint_rect(x,top,key_w,rh,design.tint(lane,0.30)) gui.paint_rect(x,top,3.0*scale,rh,color) }
      gui.paint_rect(x,top+rh-1.0,key_w,1.0,window)
      if octave && !focus { gui.paint_rect(x,top,2.0*scale,rh,color) }
      if key_w>=30.0*scale && rh>=12.0*scale {
         gui.push_clip_rect(x,top,key_w-2.0,rh)
         gui.paint_text(x+5.0*scale,top+max(0.0,(rh-13.0*scale)*0.5),tracker.pitch_name(pitch),focus ? text : (black ? key_pale : key_ink),true)
         gui.pop_clip_rect()
      }
      def list bg=focus ? design.tint(lane,0.13) : (black ? window : surface)
      gui.paint_rect(gx,top,grid_w,rh,bg)
      gui.paint_rect(gx,top,grid_w,1.0,octave ? border : line)
   }
   for col in range(number) {
      def int step=first+col
      def f64 left=gx+float(col)*unit
      def bool beat=step%beat_steps==0,bar=step%bar_steps==0
      def bool selected=step>=cursor && step<cursor+width
      ;; Keep subdivision marks quiet and give each beat a full label span.
      if (step/beat_steps)%2==1 { gui.paint_rect(left,gy,unit,grid_h,gui.theme_color_alpha("text",0.025)) }
      if selected {
         gui.paint_rect(left,y,unit,head,design.tint(lane,0.26))
         gui.paint_rect(left,gy,unit,grid_h,gui.theme_color_alpha("accent",0.075))
         gui.paint_rect(left,y+head-2.0*scale,unit,2.0*scale,color)
      }
      gui.paint_rect(left,gy,bar ? max(1.0,1.5*scale) : 1.0,grid_h,bar || beat ? border : line)
      def f64 tick=bar ? 9.0*scale : (beat ? 6.0*scale : 3.0*scale)
      gui.paint_rect(left,y+head-tick,1.0,tick,beat ? border : line)
      if beat && unit*float(beat_steps)>=20.0*scale {
         gui.push_clip_rect(left,y,min(unit*float(beat_steps),gx+grid_w-left),head)
         gui.paint_text(left+4.0*scale,y+3.0*scale,to_str(1+step/beat_steps),bar ? text : dim,true)
         gui.pop_clip_rect()
      }
   }
   gui.paint_rect(gx,y,1.0,head+grid_h,border)
   gui.paint_rect(gx,y+head-1.0,grid_w,1.0,border)
   gui.paint_rect(gx,gy+grid_h-1.0,grid_w,1.0,border)
}

fn _draw_poly(dict s,f64 scale) {
   def list ctx=_context(s)
   def int lane=int(ctx[0]),clip=int(ctx[1]),count=int(ctx[2])
   def f64 w=gui.remaining_w(),key_w=min(68.0*scale,w*0.24),grid_w=w-key_w
   if w<100.0*scale || gui.remaining_h()<180.0*scale {
      cancel(s)
      gui.text_colored("Expand the editor to show the piano roll.","text_dim")
      return
   }
   def bool fresh=!_same_context(s.get("piano_context",[]),ctx)
   def list notes=poly.prepare(s,ctx)
   if fresh && notes.len>0 {
      s["piano_fit"]=true
      ;; In a generated clip, the old input pitch can be far from the
      ;; occupied register. Fit the material itself on entry.
      if s.get("studio",false) && s.get("poly_selected",[]).len==0 {
         def list bounds=poly.pitch_bounds(notes,int(s.get("note",60)))
         def int pitch=int(s.get("note",60))
         if pitch<int(bounds[0]) || pitch>int(bounds[1]) { s["note"]=int(notes[0][2]) }
      }
   }
   ;; In a dock, give the keys more room by keeping editing and navigation
   ;; in a single band. Their columns still own separate focusable actions.
   def bool dock=int(s.get("tab",1))==4
   def bool joined=w>=780.0*scale
   if joined {
      def f64 controls=(w>=1280.0*scale ? 408.0 : 216.0)*scale
      gui.begin_columns([w-controls-8.0*scale,controls],8.0*scale)
   }
   poly.tools(s,ctx,scale)
   if joined { gui.next_column() }
   mut int span=_span(grid_w,scale,s.get("piano_detail",false),count)
   mut int cursor=int(max(0,min(count-1,int(s.get("cursor",1))-1)))
   mut int first=(cursor/span)*span
   mut int high=int(s.get("piano_high",71))
   high=_nav(s,ctx,scale,span,first,high)
   if joined { gui.end_columns() }
   poly.note_fields(s,ctx,scale)
   span=_span(grid_w,scale,s.get("piano_detail",false),count)
   cursor=int(max(0,min(count-1,int(s.get("cursor",1))-1)))
   first=(cursor/span)*span
   def int number=int(min(span,count-first))
   def f64 head=(dock ? 20.0 : 24.0)*scale,h=gui.remaining_h()
   def f64 velocity_h=(dock ? 36.0 : (h>=300.0*scale ? 66.0 : 52.0))*scale
   def f64 grid_h=h-head-velocity_h-(dock ? gui._gap() : 25.0*scale)
   def int rows=int(max(0,min(40,int(grid_h/(18.0*scale)))))
   if rows<1 || grid_w<2.0 || number<1 {
      cancel(s)
      gui.text_colored("Expand the editor to show the note grid.","text_dim")
      return
   }
   if s.get("piano_fit",false) {
      def int note=int(s.get("note",60))
      def list bounds=poly.pitch_bounds(notes,note)
      def int low=int(bounds[0]),upper=int(bounds[1])
      ;; Center the occupied pitch span when it fits. Otherwise center the
      ;; selected pitch, leaving octave/scroll navigation available.
      if upper-low+1<=rows {
         high=upper+(rows-(upper-low+1))/2
         if note>high || note<=high-rows { high=note+rows/2 }
      } else { high=note+rows/2 }
      s["piano_fit"]=false s["piano_reveal"]=false
   }
   if s.get("piano_reveal",false) {
      def int pitch=int(s.get("note",60))
      if pitch>high || pitch<=high-rows { high=pitch+rows/2 }
      s["piano_reveal"]=false
   }
   high=int(max(rows,min(127,high)))
   s["piano_high"]=high
   def f64 rh=grid_h/float(rows),unit=grid_w/float(number)
   gui.spacer_px(head+grid_h)
   def box=gui.last_item_rect()
   def f64 x=float(box[0]),y=float(box[1]),gx=x+key_w,gy=y+head
   s["piano_rect"]=[gx,gy,grid_w,grid_h,first,unit,high,rh]
   s["piano_keys_rect"]=[x,gy,key_w,grid_h]
   s["piano_context"]=ctx
   def ptr audio=s.get("engine",0)
   def int play=audio ? engine.play_cell(audio) : -1
   def bool mode=s.get("session_mode",false)
   mut int sounding=tracker.play_step(s,lane,clip,play)
   mut f64 phase= -1.0
   mut int play_count=count
   if mode { phase=clips.session_phase(s) }
   elif audio && s.get("playing",false) && play>=0 {
      ;; Engine cells identify the pattern bank, not the arrangement bar.
      ;; Use the timeline position to disambiguate repeated banks.
      def int rate=int(s.get("driver",{}).get("rate",48000))
      def int bpm=s.get("clock",false) ? int(s.get("clockBpm",0)) : 0
      def list position=clips.timeline_position(s["doc"]["bars"],engine.position(audio),rate,bpm)
      if int(position[0])==int(ctx[3]) {
         def list bar=s["doc"]["bars"][int(ctx[3])]
         play_count=int(bar[2])*16/int(bar[3])
         phase=float(position[1])
      } else { sounding= -1 }
   } else { sounding= -1 }
   _paint_grid(lane,int(s.get("note",60)),cursor,1,x,y,key_w,head,s["piano_rect"],rows,number,tracker.beat_steps(s),mode ? 16 : count,scale)
   poly.draw_notes(s,ctx,scale)
   if sounding>=first && sounding<first+number && sounding<play_count {
      def f64 swing=float(s["doc"]["swing"])
      def int a=tl.step_tick(sounding,swing),b=tl.step_tick(sounding+1,swing)
      def f64 fraction=phase>=0.0 ? max(0.0,min(1.0,(phase*float(play_count*240)-float(a))/float(max(1,b-a)))) : 0.0
      def f64 px=min(gx+grid_w-1.0,gx+(float(sounding-first)+fraction)*unit)
      _=graph.line(px,y,px,gy+grid_h,gui.theme_color("ok"),max(1.0,1.5*scale))
      gui.paint_rect(max(gx,px-2.0*scale),y,min(4.0*scale,gx+grid_w-max(gx,px-2.0*scale)),3.0*scale,gui.theme_color("ok"))
   }
   poly.draw_velocity(s,ctx,key_w,scale,velocity_h)
   if dock { return }
   def str range_text=to_str(first+1)+"–"+to_str(first+number)+" / "+to_str(count)+" steps"
   def list bounds=poly.pitch_bounds(notes,int(s.get("note",60)))
   def str outside=(int(bounds[1])>high ? " ↑" : "")+(int(bounds[0])<high-rows+1 ? " ↓" : "")
   def int tool=int(s.get("poly_tool",0))
   def str hint=tool==1 ? "Drag to select · Shift/Ctrl adds · Ctrl+drag copies" : (tool==2 ? "Click to erase" : "Drag to move · Drag end to resize · Ctrl+drag copies")
   if w>=660.0*scale { gui.text_colored(range_text+"  ·  "+hint+"  ·  Scroll pitches"+(outside!="" ? " ("+outside+" hidden)" : "")+" · Right-click erases","text_dim") }
   elif w>=380.0*scale { gui.text_colored(range_text+"  ·  "+hint+outside,"text_dim") }
   else { gui.text_colored(range_text+outside,"text_dim") }
}

fn draw(dict s,f64 scale) {
   if _poly_mode(s) { _draw_poly(s,scale) return }
   def ctx=_context(s)
   def int lane=ctx[0],clip=ctx[1],count=ctx[2]
   def t=s["doc"]["tracks"][lane]
   def cells=t["patterns"][clip]
   def int beat_steps=tracker.beat_steps(s)
   def w=gui.remaining_w()
   def key_w=min(62.0*scale,w*0.28)
   def grid_w=w-key_w
   def capacity=int(grid_w/max(1.0,28.0*scale))
   def int span=int(min(count,capacity>=32 ? 32 : (capacity>=16 ? 16 : (capacity>=8 ? 8 : (capacity>=4 ? 4 : max(1,capacity))))))
   mut int cursor=int(max(0,min(count-1,int(s.get("cursor",1))-1)))
   mut int first=int(cursor/span)*span
   mut int number=int(min(span,count-first))
   mut int high=int(s.get("piano_high",71))
   if !_same_context(s.get("piano_context",[]),ctx) {
      s["piano_drag"]=[]
      s["piano_target"]=[]
      s["piano_reveal"]=true
      if int(cells[cursor])>0 { s["note"]=int(cells[cursor]) }
   }
   if actions.button("piano_oct_down","arrow_down","Octave","Lower the visible octave",92.0*scale) { high-=12 s["piano_reveal"]=false }
   if gui.item_hovered() { _=gui.tooltip("Lower the visible octave (Page Down)") }
   _inline(98.0*scale)
   if actions.button("piano_oct_up","arrow_up","Octave","Raise the visible octave",92.0*scale) { high+=12 s["piano_reveal"]=false }
   if gui.item_hovered() { _=gui.tooltip("Raise the visible octave (Page Up)") }
   _inline(140.0*scale)
   def pitch_label=tracker.pitch_name(int(s.get("note",60)))
   gui.text_colored(int(cells[cursor])>0 ? tracker.pitch_name(int(cells[cursor]))+" · Step "+to_str(cursor+1) : pitch_label+" · Input pitch","accent")
   if count>span {
      if actions.icon("piano_prev","back","Previous steps","Previous steps",28.0*scale) {
         cursor=int(max(0,first-span))
         _select(s,cursor,int(cells[cursor]))
         s["piano_reveal"]=true
      }
      if gui.item_hovered() { _=gui.tooltip("Previous steps") }
      _inline(34.0*scale)
      if actions.icon("piano_next","forward","Next steps","Next steps",28.0*scale) {
         cursor=int(min(count-1,first+span))
         _select(s,cursor,int(cells[cursor]))
         s["piano_reveal"]=true
      }
      if gui.item_hovered() { _=gui.tooltip("Next steps") }
      first=int(cursor/span)*span
      number=int(min(span,count-first))
      _inline(100.0*scale)
      gui.text_colored(to_str(first+1)+"–"+to_str(first+number)+" / "+to_str(count),"text_dim")
   }
   def rh=max(1.0,18.0*scale),head=22.0*scale
   def h=gui.remaining_h()
   def rows=int(max(0,min(24,int((h-112.0*scale-head)/rh))))
   if rows<1 || grid_w<2.0 || number<1 {
      cancel(s)
      gui.text_colored("Expand the editor to show the note grid.","text_dim")
      return
   }
   if s.get("piano_reveal",false) {
      def note=int(cells[cursor])>0 ? int(cells[cursor]) : int(s.get("note",60))
      if note>high || note<=high-rows { high=note+int(rows/2) }
      s["piano_reveal"]=false
   }
   high=int(max(rows,min(127,high)))
   s["piano_high"]=high
   def unit=grid_w/float(number)
   gui.spacer_px(head+float(rows)*rh)
   def box=gui.last_item_rect()
   def x=float(box[0]),y=float(box[1]),gx=x+key_w,gy=y+head
   s["piano_rect"]=[gx,gy,grid_w,float(rows)*rh,first,unit,high,rh]
   s["piano_context"]=ctx
   def ptr audio=s.get("engine",0)
   def int play=audio ? engine.play_cell(audio) : -1
   def int sounding_step=tracker.play_step(s,lane,clip,play)
   def color=design.track_color(lane)
   _paint_grid(lane,int(s.get("note",60)),cursor,int(max(1,int(s.get("width",1)))),x,y,key_w,head,s["piano_rect"],rows,number,beat_steps,count,scale)
   for col in range(number) {
      def int step=first+col
      def f64 left=gx+float(col)*unit
      def bool selected=step>=cursor && step<cursor+max(1,int(s.get("width",1)))
      def int pitch=int(cells[step])
      def row=high-pitch
      if pitch>0 && row>=0 && row<rows {
         def cmd=int(t["commands"][clip*tl.STEPS+step])
         def gate=cmd>=513 && cmd<=712 ? float(cmd-512)*0.01 : 0.9
         ;; The engine triggers at each step. Gate can extend across the
         ;; next step, but this editor's hit area is always one step wide.
         def nw=min(unit-2.0,max(2.0,unit*gate-3.0))
         def top=gy+float(row)*rh
         _=gui.paint_rounded_rect(left+1.0,top+2.0,nw,rh-4.0,min(3.0*scale,nw*0.25),color)
         if selected { gui.paint_rect(left+2.0,top+3.0,max(1.0,nw-2.0),1.5,gui.theme_color("text")) }
         if nw>=33.0*scale { gui.paint_text(left+3.0*scale,top+1.0*scale,tracker.pitch_name(pitch),[0.08,0.07,0.10,1.0],true) }
      } elif pitch>0 && unit>=13.0*scale {
         ;; Indicate offscreen notes in the ruler, without claiming they are rests.
         gui.paint_text(left+3.0*scale,y+head-12.0*scale,pitch>high ? "↑" : "↓",gui.theme_color("accent"),true)
      }
      if sounding_step==step { _=graph.line(left,gy,left,gy+float(rows)*rh,gui.theme_color("ok"),1.5) }
   }
   def drag=s.get("piano_drag",[])
   def target=s.get("piano_target",[])
   if drag.len==5 && target.len==2 && _same_context(drag[0],ctx) {
      def col=int(target[0])-first,row=high-int(target[1])
      if col>=0 && col<number && row>=0 && row<rows {
         def left=gx+float(col)*unit,top=gy+float(row)*rh
         def blocked=int(target[0])!=int(drag[1]) && (int(cells[int(target[0])])!=0 || int(t["commands"][clip*tl.STEPS+int(target[0])])!=0)
         gui.paint_rect(left+1.0,top+1.0,unit-2.0,2.0,gui.theme_color(blocked ? "warn" : "ok"))
         gui.paint_rect(left+1.0,top+rh-3.0,unit-2.0,2.0,gui.theme_color(blocked ? "warn" : "ok"))
      }
   }
   tracker.velocity(s,t,clip,first,number,key_w,unit,scale)
   if w>=440.0*scale {
      gui.text_colored("Click to place · Drag note · Right click to erase","text_dim")
      gui.text_colored("←/→ step · ↑/↓ pitch · Alt ←/→ move · Enter place","text_dim")
   } else {
      gui.text_colored("Click place · Drag move · RMB erase","text_dim")
   }
   tracker.tools(s,t,clip,count,scale)
}
