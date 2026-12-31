;; Session launch and arrangement share the same real note and sample previews.
module core.os.render.viewer.apps.daw.clips(song_map,step_editor,matrix,arrangement,arrangement_actions,timeline_position,session_view,session_phase)
use core
use core.os.render.viewer.apps.daw.drops as drops
use core.os.render.viewer.apps.daw.selection as selection
use core.math (min,max)
use core.os.path as path
use core.os.sound.daw.engine as engine
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.tracker as tracker
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.apps.daw.graph as graph
use core.os.render.viewer.apps.daw.waveforms as waveforms
use core.os.render.viewer.interface.toolkit.gui as gui

def list banks=["A","B","C","D"]

fn _name(int clip) str { clip<0 ? "Song" : banks[clip] }

fn _steps(list bar) int { int(bar[2])*16/int(bar[3]) }

fn session_phase(dict s) f64 {
   ;; A Session plan is exactly one 32-step loop. Use its submitted length
   ;; (including the actual engine sample rate and tempo), not wall time.
   def ptr e=s.get("engine",0)
   def int length=int(s.get("length",0))
   if !s.get("session_mode",false) || !s.get("playing",false) || !e ||
   s.get("session_engine",0)!=e || s.get("session_plan",0)!=e ||
   length<1 || engine.play_cell(e)<0 { return -1.0 }
   max(0.0,min(1.0,float(engine.position(e)%length)/float(length)))
}

fn _clip_progress(list rect,f64 phase,bool queued,any ink,f64 scale) {
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w<=0.0 || h<=0.0 { return }
   def f64 r=min(h*0.5,2.0*scale)
   _=graph.rounded(rect,r,gui.theme_color("border"))
   if phase>=0.0 {
      def f64 filled=w*min(1.0,phase)
      if filled>0.0 { _=graph.rounded([x,y,filled,h],r,ink) }
      if queued { gui.paint_rect(x+w-1.0,y,1.0,h,gui.theme_color("warn")) }
   } elif queued {
      ;; Queue is a pending command, not estimated progress. A dashed rail
      ;; remains distinct from the filled, measured playback progress.
      def f64 dash=5.0*scale
      mut f64 at=x
      while at<x+w {
         gui.paint_rect(at,y,min(dash,x+w-at),h,gui.theme_color("warn"))
         at+=dash*2.0
      }
   }
}

fn _source(dict t,int note) dict {
   ;; Use the same nearest-root rule as the compiled sample map. Extra zones
   ;; have their own untrimmed source, independent of the primary range.
   def int patch=int(t.get("patch",0))
   if t.get("sample","")=="" || (patch!=8 && patch!=11 && patch!=12) { return {} }
   mut dict source=t
   mut int distance=abs(note-int(t.get("root",60)))
   for z in t.get("zones",[]) {
      def int d=abs(note-int(z["root"]))
      if d<distance { source=z distance=d }
   }
   source
}

;; Per-view, per-frame summaries: do not retain mutable model references or
;; borrowed waveform buffers across frames (undo, reload and sample changes).
fn _preview_cache(dict s) dict {
   def f64 swing=float(s["doc"]["swing"])
   mut list ticks=[]
   for i in range(tl.STEPS+1) { ticks=ticks.append(tl.step_tick(i,swing)) }
   {"ticks":ticks}
}

fn _preview_positions(dict cache,int count) list {
   def str key="positions/"+to_str(count)
   if cache.contains(key) { return cache[key] }
   def list ticks=cache["ticks"]
   def f64 span=float(count)*240.0
   mut list positions=[]
   for i in range(count+1) { positions=positions.append(float(ticks[i])/span) }
   cache[key]=positions
   positions
}

fn _preview_data(dict cache,dict track,int lane,int clip,int count) dict {
   def str key=to_str(lane)+"/"+to_str(clip)+"/"+to_str(count)
   if cache.contains(key) { return cache[key] }
   def list notes=track["patterns"][clip]
   def list events=tl.note_events(track,clip)
   mut int low=127,high=0,first=0,first_step=count,n=0
   for i in range(count) {
      def int note=int(notes[i])
      if note<=0 { continue }
      low=min(low,note) high=max(high,note)
      n+=1
      if i<first_step { first=note first_step=i }
   }
   for event in events {
      def int at=int(event[0])
      if at>=count { continue }
      def int note=int(event[1])
      low=min(low,note) high=max(high,note)
      n+=1
      if at<first_step { first=note first_step=at }
   }
   ;; Reuse the original note lists during this view call. In particular,
   ;; do not allocate a nested geometry list for every polyphonic event on
   ;; every redraw. Shared normalized positions cover every meter and swing.
   def dict data={"n":n,"notes":notes,"events":events,"commands":track["commands"],"base":clip*tl.STEPS,
      "positions":_preview_positions(cache,count),"low":low,"high":high,"source":first>0 ? _source(track,first) : {}}
   cache[key]=data
   data
}

fn _preview(dict s,dict data,int lane,int count,list rect,int play,int beat,f64 phase=-1.0) {
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   if w<4.0 || h<4.0 || count<1 || !gui._current_clip_intersects(rect) { return }
   def list positions=data["positions"]
   def int n=int(data["n"])
   def ink=design.track_color(lane)
   def int low=int(data["low"]),high=int(data["high"])
   ;; Beat guides correspond to the real bar meter (or four sixteenths in the
   ;; independent bank). Notes themselves follow the project's swung grid.
   if beat>0 && n>0 {
      def guide=design.blend(design.tint(lane,0.06),gui.theme_color("text_dim"),0.17)
      for i in range(beat,count,beat) {
         def f64 xx=x+w*float(positions[i])
         gui.paint_rect(xx,y,1.0,h,guide)
      }
   }
   def dict source=data["source"]
   mut bool sampled=false
   if source.len>0 && h>=10.0 {
      ;; This is the actual selected sample source, with note triggers below;
      ;; it is not a fabricated rendering of the entire mixed clip.
      sampled=waveforms.sample(s,source,[x,y,w,h-4.0],ink)
   }
   if n>0 {
      def f64 note_h=min(4.0*gui.scale(),max(2.0,h/10.0))
      def surface=gui.theme_color("surface")
      def list notes=data["notes"],commands=data["commands"]
      def int base=int(data["base"])
      for i in range(count) {
         def int pitch=int(notes[i])
         if pitch==0 { continue }
         def f64 left=x+w*float(positions[i]),right=x+w*float(positions[i+1])
         def int cmd=int(commands[base+i])
         def f64 strength=cmd>=256 && cmd<=356 ? float(cmd-256)*0.01 : 1.0
         def c=design.blend(surface,ink,0.30+0.70*strength)
         if sampled {
            gui.paint_rect(left,y+h-3.0,max(1.0,min(right-left-1.0,x+w-left)),3.0,c)
         } else {
            def f64 t=high==low ? 0.5 : float(high-pitch)/float(high-low)
            def f64 gate=cmd>=513 && cmd<=712 ? float(cmd-512)*0.01 : 1.0
            def f64 length=max(1.0,min((right-left)*gate-1.0,x+w-left))
            gui.paint_rect(left,y+t*max(0.0,h-note_h),length,note_h,c)
         }
      }
      def list events=data["events"]
      for event in events {
         def int at=int(event[0])
         if at>=count { continue }
         def int pitch=int(event[1]),end=min(count,at+int(event[2]))
         def f64 left=x+w*float(positions[at]),right=x+w*float(positions[end])
         def f64 length=max(1.0,min(right-left-1.0,x+w-left))
         def c=design.blend(surface,ink,0.30+0.70*float(event[3])/127.0)
         if sampled { gui.paint_rect(left,y+h-3.0,length,3.0,c) }
         else {
            def f64 t=high==low ? 0.5 : float(high-pitch)/float(high-low)
            gui.paint_rect(left,y+t*max(0.0,h-note_h),length,note_h,c)
         }
      }
   }
   if phase>=0.0 {
      def f64 cursor=min(x+w-1.0,x+w*phase)
      gui.paint_rect(x,y,max(0.0,cursor-x),h,gui.theme_color_alpha("ok",0.045))
      _=graph.line(cursor,y,cursor,y+h,gui.theme_color("ok"),1.15)
   } elif play>=0 && play<count {
      gui.paint_rect(x+w*float(positions[play]),y,1.0,h,gui.theme_color("ok"))
   }
}

fn _cell(dict s,dict cache,dict t,int lane,int clip,int count,str id,str name,str title,list rect,bool selected,bool active,bool pending,int play,int beat,f64 scale) bool {
   def dict data=_preview_data(cache,t,lane,clip,count)
   def int n=int(data["n"])
   def str detail=to_str(n)+" note"+(n==1 ? "" : "s")
   def str state=pending ? ", queued" : (active ? ", playing" : "")
   def style=design.track_style(lane,selected,n>0)
   def bool click=gui.button_at(id,"",rect,style,false,selected,false,name+", "+detail+state)
   def bool hover=gui.item_hovered()
   ;; Drag source and drop target read the button as the last item, before
   ;; the preview below submits its own items.
   drops.clip(s,lane,clip,"Pattern "+banks[clip])
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   gui.push_clip_rect(x+1.0,y+1.0,max(1.0,w-2.0),max(1.0,h-2.0))
   def ink=design.track_color(lane)
   gui.paint_rect(x+2.0*scale,y+3.0*scale,2.0*scale,max(1.0,h-6.0*scale),ink)
   gui.paint_text(x+7.0*scale,y+3.0*scale,title,gui.theme_color(n>0 || selected ? "text" : "text_dim"),true)
   if active && w>=85.0*scale && title.len<=1 {
      _=graph.rounded([x+20.0*scale,y+8.0*scale,5.0*scale,5.0*scale],2.5*scale,gui.theme_color("ok"))
   }
   if w>=72.0*scale && (title.len<=1 || w>=104.0*scale) {
      gui.paint_text(x+w-30.0*scale,y+3.0*scale,to_str(n),gui.theme_color("text_dim"),true)
   }
   _preview(s,data,lane,count,[x+7.0*scale,y+18.0*scale,max(1.0,w-12.0*scale),max(1.0,h-23.0*scale)],play,beat)
   if active || pending {
      gui.paint_rect(x+5.0*scale,y+h-3.0*scale,max(1.0,w-10.0*scale),2.0*scale,gui.theme_color(pending ? "warn" : "ok"))
   }
   gui.pop_clip_rect()
   if hover {
      def str file=t.get("sample","")
      _=gui.tooltip(name+" · "+detail+state+(file!="" ? " · Sample "+path.basename(file) : ""))
   }
   click
}

fn _lane(dict s,dict t,int lane,str id,list rect,f64 scale) bool {
   def str name=t["name"]
   def style=design.track_style(lane,int(s["track"])==lane,true)
   def bool click=gui.button_at(id,"",rect,style,false,int(s["track"])==lane,false,name)
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   gui.push_clip_rect(x+1.0,y+1.0,max(1.0,w-2.0),max(1.0,h-2.0))
   gui.paint_rect(x+2.0*scale,y+3.0*scale,3.0*scale,max(1.0,h-6.0*scale),design.track_color(lane))
   gui.paint_text(x+9.0*scale,y+4.0*scale,name,gui.theme_color("text"),true)
   def str patch=tl.patches[int(t["patch"])]
   if t.get("mute",false) { patch="Muted" }
   elif t.get("solo",false) { patch="Solo" }
   if h>=32.0*scale { gui.paint_text(x+9.0*scale,y+19.0*scale,patch,gui.theme_color("text_dim"),true) }
   gui.pop_clip_rect()
   if gui.item_hovered() { _=gui.tooltip(name+" · "+tl.patches[int(t["patch"])]) }
   click
}

fn _selected_tools(dict s,dict cache,f64 scale) {
   def int lane=int(s["track"])
   def int explicit=int(s.get("clip",-1))
   def int clip=session.active_clip(s)
   def t=s["doc"]["tracks"][lane]
   def str source=t.get("sample","")
   def dict data=_preview_data(cache,t,lane,clip,session.step_count(s))
   gui.text_colored(t["name"]+"  /  "+(explicit<0 ? "Song · "+banks[clip] : "Pattern "+banks[clip])+"  ·  "+to_str(data["n"])+" notes","text")
   if source!="" {
      gui.text_colored("Sample · "+path.basename(source),"text_dim")
   }
   gui.layout_row([0.0,0.0],3.0*scale)
   if actions.button("clip_launch","play",explicit<0 ? "Follow song" : "Launch "+banks[clip],"Launch selected pattern",0.0,28.0*scale) {
      _=session.launch(s,lane,explicit)
   }
   if actions.button("clip_edit","piano_roll","Edit notes","Open note editor",0.0,28.0*scale) { s["tab"]=1 }
   gui.layout_row([0.0,0.0,0.0,0.0],3.0*scale)
   if actions.button("clip_cut","cut","Cut","Cut selected clip",0.0,25.0*scale) { _=session.clip_action(s,lane,clip,"cut") }
   if actions.button("clip_copy","copy","Copy","Copy selected clip",0.0,25.0*scale) { _=session.clip_action(s,lane,clip,"copy") }
   gui.begin_disabled(s.get("clip_board",[]).len==0)
   if actions.button("clip_paste","paste","Paste","Paste into selected clip",0.0,25.0*scale) { _=session.clip_action(s,lane,clip,"paste") }
   gui.end_disabled()
   if actions.button("clip_clear","trash","Clear","Clear selected clip",0.0,25.0*scale) { _=session.clip_action(s,lane,clip,"clear") }
   _=gui.tooltip("Clear all notes and commands in this bank; undo restores them.")
   def int bar=int(s["bar"])
   def b=s["doc"]["bars"][bar]
   if explicit>=0 && int(b[0])!=clip {
      if gui.button("clip_map","Map "+banks[clip]+" to bar "+to_str(bar+1)+" · all tracks",gui.remaining_w(),26.0*scale) {
         b[0]=clip
         session.edit(s)
         s["message"]="Bar "+to_str(bar+1)+" now uses pattern "+banks[clip]+" on all tracks"
      }
      _=gui.tooltip("Changes the shared arrangement bank for all tracks, not the live launch state.")
   }
}

fn matrix(dict s,f64 scale) {
   def dict previews=_preview_cache(s)
   def ptr e=s.get("engine",0)
   def song=s["doc"]
   def tracks=song["tracks"]
   def bar=song["bars"][int(s["bar"])]
   def int play=e ? engine.play_cell(e) : -1
   def bool running=s.get("playing",false) && play>=0
   def f64 gap=3.0*scale
   def f64 available=gui.remaining_w()
   def f64 gutter=min(118.0*scale,available*0.27)
   def f64 col=(available-gutter)/5.0
   def f64 stride=44.0*scale
   def f64 header=29.0*scale
   gui.text_colored("SESSION  ·  Launch on the next bar","text_dim")
   gui.spacer_px(header+float(tracks.len)*stride)
   def box=gui.last_item_rect()
   def f64 x=float(box[0]),y=float(box[1])
   gui.paint_text(x+7.0*scale,y+6.0*scale,"SCENES",gui.theme_color("text_dim"),true)
   for i in range(5) {
      def str label=i==0 ? "Song" : "▶ "+banks[i-1]
      if gui.button_at("scene"+to_str(i),label,[x+gutter+col*float(i),y,col-gap,header-gap]) {
         _=session.scene(s,i-1)
      }
      _=gui.tooltip(i==0 ? "All tracks follow the arrangement at the next bar" : "Launch scene "+banks[i-1]+" on every track at the next bar")
   }
   mut list lanes=[]
   for lane in range(tracks.len) {
      def int state=engine.clip_state(e,lane)
      def int pending=(state>>8)-1
      def str id="launch"+to_str(lane)
      def t=tracks[lane]
      def f64 top=y+header+stride*float(lane)
      lanes=lanes.append([x,top,x+available,top+stride,lane])
      if _lane(s,t,lane,id,[x,top,gutter-gap,stride-gap],scale) { _=session.select_track(s,lane) }
      for i in range(5) {
         def int clip=i==0 ? int(bar[0]) : i-1
         def int count=i==0 ? _steps(bar) : tl.STEPS
         def bool active=running && (state&255)==i
         def bool selected=int(s["track"])==lane && int(s.get("clip",-1))==i-1
         def bool queued=pending==i
         def f64 left=x+gutter+float(i)*col
         def rect=[left,top,col-gap,stride-gap]
         def str label=_name(i-1)
         def int cursor=active && (i>0 || play>>5==clip) ? play&31 : -1
         if _cell(s,previews,t,lane,clip,count,id+"."+to_str(i),t["name"]+" · "+label,label,rect,selected,active,queued,cursor,i==0 ? 16/int(bar[3]) : 4,scale) {
            _=session.select_clip(s,lane,i-1)
         }
      }
   }
   s["lanes"]=lanes
   gui.text_colored("▶ Playing    … Queued    · Select a clip below its scene","text_dim")
   _selected_tools(s,previews,scale)
}

fn timeline_position(list bars,int frame,int rate=48000,int bpm_override=0) list {
   "Map engine frame to the actual bar, even when pattern banks repeat."
   if frame<0 || rate<1 { return [-1,0.0] }
   mut f64 start=0.0
   for i in range(bars.len) {
      def b=bars[i]
      def f64 bpm=bpm_override>0 ? float(bpm_override) : float(b[1])
      def f64 end=start+float(_steps(b))*float(rate)*15.0/bpm
      if frame<int(end+0.5) {
         def f64 lo=float(int(start+0.5)),hi=float(int(end+0.5))
         return [i,max(0.0,min(1.0,(float(frame)-lo)/max(1.0,hi-lo)))]
      }
      start=end
   }
   [-1,0.0]
}

fn _timeline_limit(dict s,f64 width,f64 scale) int {
   def int total=s["doc"]["bars"].len
   def int limit=min(total,max(1,int(width/(64.0*scale))))
   def list view=session.timeline_view(s)
   if int(view[1])>limit {
      s["timeline_span"]=limit
      def int focus=int(s["bar"])
      s["timeline_first"]=max(0,min(total-limit,focus-limit/2))
   }
   limit
}

;; Arrangement is a view of the song's shared bank assignments, not a
;; second clip store. All edits below use the existing Session operations.
fn _arr_style(list bg,list edge,list over,list down,list ink) dict {
   {"active":{"background":bg,"border":edge,"text":ink},
      "hovered":{"background":over,"border":edge,"text":ink},
      "pressed":{"background":down,"border":edge,"text":ink}}
}

fn _arr_clear_style() dict {
   def list clear=[0.0,0.0,0.0,0.0]
   _arr_style(clear,clear,gui.theme_color_alpha("text",0.07),gui.theme_color_alpha("accent",0.12),gui.theme_color("text"))
}

fn _arr_button(str id,str label,str tip,list rect) bool {
   def bool hit=gui.button_at(id,label,rect,nil,false,false,false,tip)
   _=gui.tooltip(tip)
   hit
}

;; The transport follows the editing context. The session map selects
;; lanes without launching a scene. Arrangement buttons follow real bars.
fn _map_lane(dict track,int lane,int bank,list positions,f64 x,f64 y,f64 w,f64 h) {
   def list notes=track["patterns"][bank]
   def list ink=track["mute"] ? design.tint(lane,0.28) : design.track_color(lane)
   def int count=positions.len-1
   for step in range(count) {
      if int(notes[step])<=0 { continue }
      def f64 left=w*float(positions[step])
      gui.paint_rect(x+left,y,max(1.0,w*float(positions[step+1])-left-1.0),h,ink)
   }
   for note in tl.note_events(track,bank) {
      def int step=int(note[0])
      if step>=count { continue }
      def f64 left=w*float(positions[step])
      def int end=min(count,step+int(note[2]))
      gui.paint_rect(x+left,y,max(1.0,w*float(positions[end])-left-1.0),h,ink)
   }
}

fn _play_position(dict s,list bars) list {
   def ptr e=s.get("engine",0)
   if !e || !s.get("playing",false) || engine.play_cell(e)<0 { return [-1,0.0] }
   def int bpm=s.get("clock",false) ? int(s.get("clockBpm",0)) : 0
   def int rate=int(s.get("driver",{}).get("rate",48000))
   timeline_position(bars,engine.position(e),rate,bpm)
}

fn song_map(dict s,f64 height,f64 z) {
   def list rect=gui._layout_rect(gui.remaining_w(),height)
   def list bars=s["doc"]["bars"],tracks=s["doc"]["tracks"]
   def bool live=s.get("session_mode",false)
   def int selected=live ? int(s["track"]) : int(s["bar"])
   def int total=live ? tracks.len : bars.len
   def int visible=min(total,max(1,int(float(rect[2])/(46.0*z))))
   def int first=max(0,min(total-visible,selected-visible/2))
   def f64 stride=float(rect[2])/float(visible)
   def dict cache=_preview_cache(s)
   def list play=live ? [-1,0.0] : _play_position(s,bars)
   for i in range(visible) {
      def int index=first+i
      def int lane=live ? index : int(s["track"])
      def int bank=live ? session.selected_clip(s,lane) : int(bars[index][0])
      def f64 x=float(rect[0])+stride*float(i),y=float(rect[1]),w=stride-2.0*z
      def str label=live ? tracks[lane]["name"] : "Bar "+to_str(index+1)+" · "+banks[bank]
      def list cell=[x,y,w,height]
      def bool active=index==selected && (live || int(s.get("clip",-1))<0)
      if gui.button_at("songMap"+to_str(index),"",cell,design.track_style(lane,active),false,active,false,label) {
         if live { _=session.select_track(s,lane) } else { session.select_bar(s,index) }
      }
      gui.tooltip("Select "+label)
      gui.push_clip_rect(cell)
      def str compact=live ? to_str(lane+1) : to_str(index+1)+banks[bank]
      def f64 title=height*0.49
      gui.paint_centered_text([x,y,w,title],w>=95.0*z ? label : compact,gui.theme_color(active ? "text" : "text_dim"),true)
      def int count=live ? tl.STEPS : _steps(bars[index])
      def list positions=_preview_positions(cache,count)
      def f64 span=max(1.0,w-10.0*z)
      if live {
         _map_lane(tracks[lane],lane,bank,positions,x+5.0*z,y+title+3.0*z,span,5.0*z)
      } else {
         ;; One lane per track, aligned to the same swung bar as the editor.
         def f64 row=max(1.0,(height-title-3.0*z)/float(tracks.len))
         gui.paint_rect(x+3.0*z,y+title,w-6.0*z,height-title-2.0*z,gui.theme_color("window"))
         for j in range(tracks.len) {
            _map_lane(tracks[j],j,bank,positions,x+5.0*z,y+title+float(j)*row,span,max(1.0,row-0.65*z))
         }
         if int(play[0])==index {
            gui.paint_rect(x+5.0*z+span*float(play[1]),y+title,2.0*z,height-title-2.0*z,gui.theme_color("text"))
         }
      }
      gui.pop_clip_rect()
   }
}

fn _add_pitch(list pitches,int pitch) list {
   for existing in pitches { if int(existing)==pitch { return pitches } }
   pitches.append(pitch)
}

fn _pad_pitches(dict track,int bank,int count) list {
   mut list pitches=[]
   for step in range(count) {
      def int note=int(track["patterns"][bank][step])
      if note>0 { pitches=_add_pitch(pitches,note) }
   }
   for event in tl.note_events(track,bank) {
      if int(event[0])<count { pitches=_add_pitch(pitches,int(event[1])) }
   }
   for note in(int(track["patch"])==0 ? [36,38,42] : [60,64,67]) {
      pitches=_add_pitch(pitches,int(note))
   }
   pitches
}

fn step_editor(dict s,f64 z) {
   if gui.remaining_w()<510.0*z || gui.remaining_h()<88.0*z { return }
   def int lane=int(s["track"]),bar=int(s["bar"])
   def list bars=s["doc"]["bars"]
   def int bank=int(bars[bar][0]),count=_steps(bars[bar])
   def dict track=s["doc"]["tracks"][lane]
   def list notes=track["patterns"][bank],events=tl.note_events(track,bank)
   def str key=to_str(lane)+"/"+to_str(bank)+"/"+to_str(count)
   ;; Keep a row stable when its last note is erased.
   if s.get("pad_source","")!=key || s.get("pad_track",nil)!=track {
      s["pad_source"]=key s["pad_track"]=track
      s["pad_pitches"]=_pad_pitches(track,bank,count)
   }
   def list pitches=s["pad_pitches"]
   mut int links=0
   for b in bars { if int(b[0])==bank { links+=1 } }
   gui.separator()
   gui.layout_row([0.0,96.0*z,110.0*z],6.0*z)
   gui.text_cell("Step editor   ·   "+track["name"]+(links>1 ? "   ·   Linked to "+to_str(links)+" bars" : "   ·   "+banks[bank]))
   mut list options=[]
   for pitch in pitches { options=options.append(tracker.pitch_name(int(pitch))) }
   def int page=gui.combo_box("padPage","First row",options,min(pitches.len-1,int(s.get("pad_page_"+key,0))))
   s["pad_page_"+key]=page
   def int velocity=gui.drag_int("padVelocity","Velocity",int(s.get("pad_velocity",104)),0.5,1,127,0.0,{"axis":false})
   s["pad_velocity"]=velocity
   def f64 room=gui.remaining_h()
   def f64 ruler=room>=112.0*z ? 21.0*z : 0.0
   def int rows=min(pitches.len,min(6,max(1,int((room-ruler)/(34.0*z)))))
   def f64 height=min(58.0*z,max(16.0*z,(room-ruler-3.0*z)/float(rows)))
   def list r=gui._layout_rect(gui.remaining_w(),ruler+float(rows)*height)
   def f64 gutter=88.0*z,unit=(float(r[2])-gutter)/float(count)
   def int beat=tracker.beat_steps(s)
   def ptr e=s.get("engine",0)
   def int play=e && s.get("playing",false) ? tracker.play_step(s,lane,bank,engine.play_cell(e)) : -1
   def list ink=design.track_color(lane)
   if ruler>0.0 {
      gui.paint_centered_text([float(r[0]),float(r[1]),gutter-6.0*z,ruler],"Pitch",gui.theme_color("text_dim"),true)
      for step in range(0,count,beat) {
         def f64 x=float(r[0])+gutter+unit*float(step)
         def f64 w=unit*float(min(beat,count-step))-6.0*z
         def bool playing=play>=step && play<step+beat
         gui.paint_rect(x,float(r[1]),w,ruler-3.0*z,design.tint(lane,playing ? 0.44 : 0.12))
         def str number=to_str(step/beat+1)
         gui.paint_centered_text([x,float(r[1]),w,ruler-3.0*z],w>=64.0*z ? "Beat "+number : number,playing ? gui.theme_color("text") : ink,true)
      }
   }
   for row in range(rows) {
      def int index=(page+row)%pitches.len
      def int pitch=int(pitches[index])
      def f64 y=float(r[1])+ruler+height*float(row)
      def str label=tracker.pitch_name(pitch)
      def list field=[float(r[0]),y,gutter-6.0*z,height-3.0*z]
      if gui.button_at("padKey"+to_str(row),label,field,design.track_style(lane,false),false,false,false,"Edit "+label+" in Notes") {
         s["note"]=pitch s["tab"]=1 s["note_workspace"]=1 s["last_workspace"]=1 s["piano_reveal"]=true
      }
      gui.tooltip("Open "+label+" in Notes")
      mut dict onsets={}
      for i in range(events.len) {
         if int(events[i][1])==pitch { onsets[to_str(events[i][0])]=i }
      }
      for step in range(count) {
         def bool legacy=int(notes[step])==pitch
         def int event=int(onsets.get(to_str(step),-1))
         def bool on=legacy || event>=0
         def f64 x=float(r[0])+gutter+unit*float(step)
         def f64 w=max(2.0,unit-(step%beat==beat-1 ? 6.0 : 2.0)*z)
         def list cell=[x,y,w,height-3.0*z]
         def list fill=design.tint(lane,on ? 0.63 : ((step/beat)%2==0 ? 0.12 : 0.045))
         def list edge=step==play ? gui.theme_color("text") : (on ? ink : gui.theme_color("border"))
         def str tip=(on ? "Remove " : "Add ")+label+" · Step "+to_str(step+1)
         def dict style=_arr_style(fill,edge,design.tint(lane,0.36),ink,gui.theme_color("text"))
         if gui.button_at("pad"+to_str(pitch)+"."+to_str(step),"",cell,style,false,on,false,tip) {
            s["cursor"]=step+1 s["width"]=1 s["note"]=pitch
            if legacy { _=session.delete_legacy_note(s,lane,bank,step) }
            else { _=session.edit_note(s,lane,bank,event,on ? [] : [step,pitch,1,velocity]) }
            return
         }
         if on {
            def int cmd=int(track["commands"][bank*tl.STEPS+step])
            def int level=legacy ? (cmd>=256 && cmd<=356 ? int(float(cmd-256)*1.27+0.5) : 127) : int(events[event][3])
            gui.paint_rect(x+2.0*z,y+height-8.0*z,max(1.0,(w-4.0*z)*float(level)/127.0),2.0*z,ink)
         }
         if ruler==0.0 && row==0 && step%beat==0 && w>=18.0*z {
            gui.paint_centered_text(cell,to_str(step/beat+1),gui.theme_color(on ? "text" : "text_dim"),true)
         }
         if gui.item_hovered() { gui.tooltip(tip) }
      }
   }
}

fn _arr_select(dict s,int lane,int bar) {
   session.select_bar(s,bar)
   _=session.select_track(s,lane)
}

fn _arr_edit(dict s,int lane,int bar) {
   _arr_select(s,lane,bar)
   s["tab"]=1 s["note_workspace"]=1 s["last_workspace"]=1
}

;; Marker spans continue through following bars until the next real marker.
;; Starting the viewport inside a section retains that section's name.
fn _arr_markers(list markers,list positions,int start,int count,f64 y,f64 height,f64 scale) {
   mut int section=-1
   for i in range(start+1) {
      if markers.get(i,"")!="" { section=i }
   }
   mut int i=0
   while i<count {
      def int bar=start+i
      if markers.get(bar,"")!="" { section=bar }
      mut int next=i+1
      while next<count && markers.get(start+next,"")=="" { next+=1 }
      if section>=0 {
         def list a=positions[i],b=positions[next-1]
         def f64 x=float(a[0]),right=float(b[0])+float(b[1])
         def f64 w=max(1.0,right-x-1.0)
         gui.paint_rect(x,y,w,height,gui.theme_color_alpha("accent",0.13))
         gui.paint_rect(x,y,2.0*scale,height,gui.theme_color("accent"))
         ;; A carried section has no second flag: its actual start is offscreen.
         if section==bar {
            def int ink=gui.theme_color_u32("accent")
            _=gui.paint_triangles([x+2.0*scale,y+3.0*scale,ink,x+9.0*scale,y+7.0*scale,ink,x+2.0*scale,y+11.0*scale,ink])
         }
         def f64 inset=(section==bar ? 13.0 : 6.0)*scale
         _text_at(x+inset,y+2.0*scale,w-inset-3.0*scale,height-2.0*scale,to_str(markers[section]),"text")
      }
      i=next
   }
}

fn _arr_track_toggle(str id,str name,str caption,list rect,bool enabled,str role) bool {
   def list ink=gui.theme_color(enabled ? role : "text_dim")
   def list surface=gui.theme_color("surface")
   def list bg=enabled ? design.blend(surface,ink,0.22) : surface
   def list edge=enabled ? ink : gui.theme_color("border")
   def dict style=_arr_style(bg,edge,design.blend(bg,ink,0.13),design.blend(bg,ink,0.28),ink)
   def bool hit=gui.button_at(id,caption,rect,style,false,enabled,true,name)
   _=gui.tooltip(name)
   hit
}

fn _arr_track(dict s,dict t,int lane,list rect,int peak,bool suppressed,f64 scale) {
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def bool selected=int(s["track"])==lane
   def str name=to_str(t["name"])
   def bool mute=bool(t.get("mute",false)),solo=bool(t.get("solo",false)),armed=int(s.get("arm",-1))==lane
   def list base=design.tint(lane,selected ? 0.16 : 0.025)
   gui.paint_rect(x,y,w,h-1.0,base)
   gui.paint_rect(x,y,3.0*scale,h-1.0,design.track_color(lane))
   def f64 control_h=20.0*scale
   def bool inline=w>=152.0*scale && h<56.0*scale
   def f64 control_y=inline ? y+max(2.0*scale,(h-control_h-4.0*scale)*0.5) : y+h-control_h-5.0*scale
   def f64 controls_w=inline ? 66.0*scale : w-12.0*scale
   def f64 title_w=inline ? w-controls_w-14.0*scale : w-6.0*scale
   def f64 title_h=inline ? h-5.0*scale : max(12.0*scale,control_y-y-1.0*scale)
   def list title_rect=[x+4.0*scale,y+1.0,max(1.0,title_w),title_h]
   if gui.button_at("arrTrack"+to_str(lane),"",title_rect,_arr_clear_style(),false,selected,false,
      "Select "+name+(mute ? ", muted" : "")+(solo ? ", solo" : "")+(armed ? ", armed" : "")) {
      _arr_select(s,lane,int(s["bar"]))
   }
   drops.track_target(s,lane)
   def str patch=tl.patches[int(t["patch"])]
   if gui.item_hovered() { _=gui.tooltip(name+" · "+patch+" · "+design.level_text(peak)) }
   _text_at(x+8.0*scale,y+(inline ? max(3.0*scale,(title_h-14.0*scale)*0.5) : 2.0*scale),title_w-6.0*scale,min(title_h-2.0*scale,16.0*scale),
      to_str(lane+1)+"  "+name,suppressed ? "text_dim" : "text")
   if !inline && title_h>=32.0*scale {
      _text_at(x+8.0*scale,y+18.0*scale,title_w-6.0*scale,15.0*scale,patch,"text_dim")
   }
   def f64 gap=2.0*scale,inner=max(1.0,controls_w),bw=max(1.0,(inner-2.0*gap)/3.0)
   def f64 left=inline ? x+w-inner-5.0*scale : x+7.0*scale
   if _arr_track_toggle("arr_mute"+to_str(lane),"Mute "+name,"M",[left,control_y,bw,control_h],mute,"warn") {
      session.update(s,t,"mute",!mute)
   }
   if _arr_track_toggle("arr_solo"+to_str(lane),"Solo "+name,"S",[left+bw+gap,control_y,bw,control_h],solo,"ok") {
      session.update(s,t,"solo",!solo)
   }
   if _arr_track_toggle("arr_arm"+to_str(lane),"Arm "+name+" for note recording","R",[left+2.0*(bw+gap),control_y,bw,control_h],armed,"danger") {
      session.release_keys(s)
      if !armed { _arr_select(s,lane,int(s["bar"])) }
      s["arm"]=armed ? -1 : lane
   }
   waveforms.meter([x+7.0*scale,y+h-4.0*scale,max(1.0,w-12.0*scale),2.0*scale],peak,false)
}

;; Native secondary-click (and focused Menu key) context. The clipboard
;; operates on the whole existing bank, which can be shared by other bars.
fn _arr_commands(dict s,int clip,bool full) str {
   mut str op=""
   if gui.menu_item("notes","Edit notes") { op="notes" }
   if gui.menu_item("instrument","Open instrument") { op="instrument" }
   if gui.menu_item("generate","Generate pattern") { op="generate" }
   if gui.menu_item("play","Play from bar") { op="play" }
   gui.menu_separator()
   def int n=selection.total(s)
   if gui.menu_item("cut",n>1 ? "Cut "+to_str(n)+" clips" : "Cut track bank "+banks[clip],"Ctrl X") { op="cut" }
   if gui.menu_item("copy",n>1 ? "Copy "+to_str(n)+" clips" : "Copy track bank "+banks[clip],"Ctrl C") { op="copy" }
   if gui.menu_item("paste","Paste into linked bank "+banks[clip],"Ctrl V",false,s.get("clip_board",[]).len>0) { op="paste" }
   if gui.menu_item("clear",n>1 ? "Clear "+to_str(n)+" clips" : "Clear track bank "+banks[clip],"Del") { op="clear" }
   if !full && gui.menu_item("duplicate_bars","Duplicate bars","Ctrl D",false,s["doc"]["bars"].len<tl.BARS) { op="duplicate" }
   gui.menu_separator()
   if gui.menu_item("variation","Make independent bar") { op="variation" }
   if full {
      def int bars=s["doc"]["bars"].len
      if gui.menu_item("append","Add linked bar","",false,bars<tl.BARS) { op="append" }
      if gui.menu_item("duplicate_bar","Duplicate bar","Ctrl D",false,bars<tl.BARS) { op="duplicate" }
      if gui.menu_item("select_all","Select all clips","Ctrl A") { op="select_all" }
      if gui.menu_item("remove","Remove bar","Ctrl Del",false,bars>1) { op="delete" }
   }
   op
}

fn _arr_command(dict s,int lane,int bar,int clip,str op) bool {
   if op=="" { return false }
   ;; A command on a selected cell acts on the whole selection.
   if !selection.holds(s,lane,bar) { _arr_select(s,lane,bar) }
   if op=="copy" { _=selection.copy_cells(s) return false }
   if op=="cut" || op=="clear" || op=="paste" || op=="duplicate" {
      def bool changed=op=="cut" ? selection.cut_cells(s) : (op=="clear" ? selection.clear_cells(s) : (op=="paste" ? selection.paste_cells(s) : selection.duplicate_cells(s)))
      if int(s.get("clip",-1))>=0 { session.select_bar(s,int(s["bar"])) }
      return changed
   }
   if op=="select_all" { selection.select_all(s) return false }
   _arr_select(s,lane,bar)
   if op=="notes" { _arr_edit(s,lane,bar) }
   elif op=="instrument" { s["tab"]=7 s["last_workspace"]=7 }
   elif op=="generate" { s["tab"]=8 s["last_workspace"]=4 }
   elif op=="play" { _=session.jump(s,bar) }
   else { return session.bar_action(s,bar,op) }
   false
}

fn _arr_context(dict s,int lane,int bar,int clip,str id) bool {
   if !gui.begin_context_menu(id) { return false }
   if !selection.holds(s,lane,bar) || int(s.get("clip",-1))!=-1 {
      _arr_select(s,lane,bar)
   }
   gui.text_colored("Bar "+to_str(bar+1)+" · Bank "+banks[clip],"text_dim")
   def str op=_arr_commands(s,clip,false)
   gui.end_menu()
   _arr_command(s,lane,bar,clip,op)
}

fn arrangement_actions(dict s,f64 scale) bool {
   def int lane=int(s["track"]),bar=int(s["bar"])
   def int clip=int(s["doc"]["bars"][bar][0])
   mut str op=""
   if actions.menu("arrActions","Actions","arrCommands",gui.remaining_w(),gui._item_h(),330.0*scale) {
      op=_arr_commands(s,clip,true)
      gui.end_popup()
   }
   if op=="" { return false }
   _=_arr_command(s,lane,bar,clip,op)
   true
}

fn _arr_cell(dict s,dict cache,dict t,int lane,int bar,list b,list rect,bool selected,bool sounding,bool suppressed,f64 scale) bool {
   def int clip=int(b[0]),count=_steps(b)
   def dict data=_preview_data(cache,t,lane,clip,count)
   def int n=int(data["n"])
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   def str id="clip"+to_str(lane)+"."+to_str(bar)
   def str detail=to_str(n)+" note"+(n==1 ? "" : "s")
   def str name=t["name"]+" · Bar "+to_str(bar+1)+" · Pattern "+banks[clip]+", "+detail
   def str state=(n==0 ? ", empty" : "")+(selected ? ", selected" : "")+(sounding ? ", playing" : "")+(suppressed ? ", inaudible" : "")
   def list clear=[0.0,0.0,0.0,0.0]
   def list ink=design.track_color(lane)
   def list body=n>0 ? design.tint(lane,suppressed ? 0.045 : 0.16) : (selected ? design.tint(lane,0.13) : clear)
   def list edge=selected ? gui.theme_color("accent") : (n>0 ? body : gui.theme_color_alpha("border",0.48))
   def dict style=_arr_style(body,edge,design.tint(lane,0.23),design.tint(lane,0.32),gui.theme_color("text"))
   def bool hit=gui.button_at(id,"",rect,style,false,selected,false,name+state)
   def bool hover=gui.item_hovered()
   ;; Arrangement cells copy their pattern by drag, like the launch grid.
   drops.clip(s,lane,clip,"Pattern "+banks[clip],bar)
   selection.marquee(s,lane,bar,rect,n>0)
   if hit && !drops.active() { selection.click(s,lane,bar,hover ? gui.input_mods() : 0) }
   if gui._current_clip_intersects(rect) {
      gui.push_clip_rect(x+2.0,y+2.0,max(1.0,w-4.0),max(1.0,h-4.0))
      if n>0 {
         ;; One colored title band and one preview region, with a small
         ;; seam at the actual bar boundary. Empty slots stay on the grid.
         def f64 title_h=min(19.0*scale,h*0.35)
         def list band=design.tint(lane,suppressed ? 0.13 : (selected ? 0.50 : 0.36))
         gui.paint_rect(x+2.0,y+2.0,w-4.0,title_h,band)
         gui.paint_rect(x+2.0,y+2.0,2.0*scale,title_h,ink)
         def str caption=(w>=230.0*scale ? t["name"]+"  /  " : "")+(w>=164.0*scale ? "Pattern " : "")+banks[clip]
         def f64 text_w=w-(w>=100.0*scale ? 36.0 : 10.0)*scale
         _text_at(x+7.0*scale,y+2.0*scale,text_w,title_h+2.0*scale,caption,suppressed ? "text_dim" : "text")
         if w>=100.0*scale {
            _text_at(x+w-30.0*scale,y+2.0*scale,26.0*scale,title_h+2.0*scale,to_str(n),"text_dim")
         }
         _preview(s,data,lane,count,[x+3.0*scale,y+title_h+4.0*scale,max(1.0,w-6.0*scale),max(1.0,h-title_h-8.0*scale)],-1,16/int(b[3]))
         if suppressed {
            gui.paint_rect(x+2.0,y+title_h+2.0*scale,w-4.0,max(1.0,h-title_h-4.0*scale),gui.theme_color_alpha("window",0.38))
         }
         if sounding { gui.paint_rect(x+3.0*scale,y+h-3.0*scale,max(1.0,w-6.0*scale),2.0*scale,gui.theme_color("ok")) }
      } else {
         if selected || hover {
            gui.paint_centered_text(rect,w>=200.0*scale ? "Empty  ·  Open Notes to edit" : "Empty",gui.theme_color("text_dim"),true)
         }
         if sounding { gui.paint_rect(x+3.0*scale,y+h-3.0*scale,max(1.0,w-6.0*scale),2.0*scale,gui.theme_color("ok")) }
      }
      gui.pop_clip_rect()
   }
   if hover {
      def str file=t.get("sample","")
      _=gui.tooltip(name+state+" · Drag moves, Ctrl+drag copies · Shift/Ctrl+click or drag from empty selects · Right-click for actions"+(file!="" ? " · "+path.basename(file) : ""))
   }
   _arr_context(s,lane,bar,clip,"arr_ctx"+to_str(lane)+"."+to_str(bar))
}

fn arrangement(dict s,f64 scale) {
   "Horizontal song tracks, shared bar assignments and a measured playback cursor."
   def dict song=s["doc"]
   def list bars=song["bars"],tracks=song["tracks"],markers=song["markers"]
   if bars.len==0 || tracks.len==0 { return }
   ;; Entering the song view from the independent bank grid must select
   ;; the mapped bar, so every editor action targets what is on screen.
   if int(s.get("clip",-1))>=0 { session.select_bar(s,int(s["bar"])) }
   def f64 available=gui.remaining_w()
   def f64 gutter=min(available*0.43,min(174.0*scale,max(96.0*scale,available*0.25)))
   ;; Clip launcher docked beside the timeline (one page, like Ableton's
   ;; arrangement with its session clips): launch, drag in and out.
   def bool dock=s.get("studio",false) && available>=640.0*scale
   def f64 bank_w=dock && s.get("arr_launcher",true) ? min(140.0*scale,available*0.2) : 0.0
   def f64 width=max(1.0,available-gutter-bank_w)
   def int limit=_timeline_limit(s,width,scale)
   def list view=session.timeline_view(s)
   def int first=int(view[0]),number=int(view[1])
   ;; A single navigation row; the range readout is between the paging
   ;; controls and zoom. Keep all existing accessible action IDs.
   def f64 gap=3.0*scale,nav_h=26.0*scale
   def f64 bw=min(32.0*scale,available*0.12),edit_w=min(90.0*scale,available*0.24)
   gui.spacer_px(nav_h)
   def list nav=gui.last_item_rect()
   def f64 nx=float(nav[0]),ny=float(nav[1])
   def f64 clips_w=dock ? 58.0*scale : 0.0
   def bool live=s.get("studio",false)
   def bool browse=live && s.get("browser_room",false)
   def f64 live_w=min(52.0*scale,available*0.11)
   def f64 browse_w=72.0*scale
   def f64 extra=(live ? live_w+gap : 0.0)+(browse ? browse_w+gap : 0.0)
   def f64 zx=nx+available-edit_w-2.0*(bw+gap)-gap-(dock ? clips_w+gap : 0.0)-extra
   mut f64 tx=zx+2.0*(bw+gap)
   if dock {
      if gui.button_at("arr_launcher","Clips",[tx,ny,clips_w,nav_h],nil,false,bank_w>0.0,true,bank_w>0.0 ? "Hide clip launcher" : "Show clip launcher") {
         s["arr_launcher"]=bank_w<=0.0
      }
      _=gui.tooltip("Launch a pattern at the next bar or drag it to the timeline")
      tx+=clips_w+gap
   }
   if live {
      ;; The full clip grid with its live clock (Session) is one click away.
      if gui.button_at("arr_live","Live",[tx,ny,live_w,nav_h],nil,false,false,false,"Live clip grid (Session): launch clips with their own loop clock") {
         if session.enable_session(s) { s["tab"]=3 s["last_workspace"]=3 }
      }
      _=gui.tooltip("Live clip grid: launch clips with their own loop clock · F2")
      tx+=live_w+gap
   }
   if browse {
      def bool open=s.get("browser_open",true)
      if gui.button_at("arr_browser","Browse",[tx,ny,browse_w,nav_h],nil,false,open,true,open ? "Hide browser" : "Show browser") {
         s["browser_open"]=!open
      }
      _=gui.tooltip("Instruments, effects and chains to drag onto tracks")
   }
   gui.begin_disabled(first==0)
   if _arr_button("timeline_prev","‹","Previous bars",[nx,ny,bw,nav_h]) { _=session.timeline_scroll(s,-1) }
   gui.end_disabled()
   gui.begin_disabled(first+number>=bars.len)
   if _arr_button("timeline_next","›","Next bars",[nx+bw+gap,ny,bw,nav_h]) { _=session.timeline_scroll(s,1) }
   gui.end_disabled()
   gui.begin_disabled(number>=min(limit,bars.len))
   if _arr_button("timeline_out","−","Zoom out: show more bars",[zx,ny,bw,nav_h]) {
      _=session.timeline_zoom(s,-1)
      _=_timeline_limit(s,width,scale)
   }
   gui.end_disabled()
   gui.begin_disabled(number<=1)
   if _arr_button("timeline_in","+","Zoom in: show fewer bars",[zx+bw+gap,ny,bw,nav_h]) { _=session.timeline_zoom(s,1) }
   gui.end_disabled()
   if _arr_button("timeline_edit","Notes","Open note editor for the selected bar and track",[nx+available-edit_w,ny,edit_w,nav_h]) {
      _arr_edit(s,int(s["track"]),int(s["bar"]))
   }
   def list shown=session.timeline_view(s)
   def int start=int(shown[0]),count=int(shown[1])
   def f64 info_x=nx+2.0*(bw+gap)+3.0*scale
   _text_at(info_x,ny+6.0*scale,zx-info_x-gap,17.0*scale,
      "Bars "+to_str(start+1)+"–"+to_str(start+count)+" / "+to_str(bars.len)+(available>=560.0*scale ? " · Linked banks" : ""),"text_dim")
   mut bool marked=false
   for i in range(start+count) { if markers.get(i,"")!="" { marked=true break } }
   def f64 marker_h=marked ? 15.0*scale : 0.0,header=(marked ? 44.0 : 40.0)*scale
   ;; Keep the grid compact and leave the caller room for selected-bar
   ;; fields. Track paging is contained in the ruler corner, not a new
   ;; scroll area. Very short windows still show at least one usable row.
   def f64 room=gui.remaining_h()
   def bool studio=s.get("studio",false)
   def bool pads=room>=475.0*scale && available>=510.0*scale
   def f64 reserve=studio ? ((s.get("arr_properties_open",false) ? 142.0 : (pads ? 168.0 : 29.0))*scale) : min((available>=470.0*scale ? 208.0 : 230.0)*scale,max(100.0*scale,room*0.40))
   def f64 min_stride=(gutter>=152.0*scale ? 32.0 : 42.0)*scale
   def int lanes_count=min(tracks.len,max(1,int((room-header-reserve-6.0*scale)/min_stride)))
   def f64 stride=max(min_stride,min(70.0*scale,(room-header-reserve-6.0*scale)/float(lanes_count)))
   def int selected_track=int(s["track"])
   mut int lane_first=max(0,min(tracks.len-lanes_count,int(s.get("arr_first_track",0))))
   if selected_track!=int(s.get("arr_seen_track",-1)) || lanes_count!=int(s.get("arr_visible_tracks",0)) {
      lane_first=selected_track<lane_first ? selected_track : (selected_track>=lane_first+lanes_count ? selected_track-lanes_count+1 : lane_first)
      lane_first=max(0,min(tracks.len-lanes_count,lane_first))
   }
   mut int total=0
   for i in range(count) { total+=_steps(bars[start+i]) }
   ;; A short song should not stretch its only bar over the entire screen.
   ;; The remaining ruler is unused time with a real append action, not
   ;; fictitious clips or silent bars in the saved document.
   def int guide_limit=min(tl.BARS,max(1,int(width/(64.0*scale))))
   def int guide_count=s.get("studio",false) && count==bars.len ? min(guide_limit,max(count,3)) : count
   def int future_count=max(0,guide_count-count)
   def f64 guide_w=min(142.0*scale,width/float(max(1,guide_count)))
   def f64 used=width-guide_w*float(future_count)
   ;; Readable minimum width for a short mixed-meter bar. The remaining
   ;; distance is proportional to the actual sixteenth-note duration.
   def f64 floor=min(44.0*scale,used/float(count))
   def f64 extra=max(0.0,used-floor*float(count))
   def f64 grid_h=header+stride*float(lanes_count)
   gui.spacer_px(grid_h)
   def list box=gui.last_item_rect()
   def f64 x=float(box[0]),y=float(box[1]),bottom=y+grid_h
   mut list positions=[]
   mut f64 left=x+gutter
   for i in range(count) {
      def f64 col=i==count-1 ? x+gutter+used-left : floor+extra*float(_steps(bars[start+i]))/float(max(1,total))
      positions=positions.append([left,max(1.0,col)])
      left+=col
   }
   def ptr e=s.get("engine",0)
   def list position=_play_position(s,bars)
   def int play_bar=int(position[0])
   mut bool soloing=false
   for t in tracks { if t.get("solo",false) { soloing=true } }
   ;; Paint broad lane and ruler surfaces first. Hairline divisions run
   ;; continuously through the arrangement rather than framing every cell.
   gui.paint_rect(x,y,available,grid_h,gui.theme_color("window"))
   gui.paint_rect(x,y,available,header,gui.theme_color("surface"))
   gui.paint_rect(x+gutter,y,width,marker_h,gui.theme_color("window"))
   if lanes_count<tracks.len {
      _text_at(x+6.0*scale,y+1.0*scale,gutter-10.0*scale,15.0*scale,
         "Tracks "+to_str(lane_first+1)+"–"+to_str(lane_first+lanes_count),"text")
      def f64 bw=max(1.0,(gutter-15.0*scale)*0.5)
      gui.begin_disabled(lane_first==0)
      if gui.button_at("arr_tracks_prev","‹",[x+5.0*scale,y+16.0*scale,bw,19.0*scale],nil,false,false,false,"Previous tracks") {
         lane_first=max(0,lane_first-lanes_count)
      }
      gui.end_disabled()
      gui.begin_disabled(lane_first+lanes_count>=tracks.len)
      if gui.button_at("arr_tracks_next","›",[x+8.0*scale+bw,y+16.0*scale,bw,19.0*scale],nil,false,false,false,"Next tracks") {
         lane_first=min(tracks.len-lanes_count,lane_first+lanes_count)
      }
      gui.end_disabled()
   } else {
      _text_at(x+7.0*scale,y+3.0*scale,gutter-12.0*scale,17.0*scale,"Tracks","text")
      _text_at(x+7.0*scale,y+21.0*scale,gutter-12.0*scale,16.0*scale,"Mute · Solo · Rec","text_dim")
   }
   s["arr_first_track"]=lane_first s["arr_visible_tracks"]=lanes_count
   for row in range(lanes_count) {
      def int lane=lane_first+row
      def f64 top=y+header+float(row)*stride
      gui.paint_rect(x+gutter,top,width,stride-1.0,gui.theme_color(lane==selected_track ? "surface" : (row%2==0 ? "window" : "bg_canvas")))
      gui.paint_rect(x,top+stride-1.0,available,1.0,gui.theme_color("border"))
   }
   if marked { _arr_markers(markers,positions,start,count,y,marker_h,scale) }
   for i in range(count) {
      def int bar=start+i
      def list b=bars[bar],p=positions[i]
      def f64 bx=float(p[0]),col=float(p[1])
      def bool selected=int(s["bar"])==bar
      if selected { gui.paint_rect(bx,y+marker_h,col,bottom-y-marker_h,gui.theme_color_alpha("accent",0.055)) }
      gui.paint_rect(bx,y+marker_h,1.0,bottom-y-marker_h,gui.theme_color("border"))
      def f64 beat_w=col/float(b[2])
      for beat in range(1,int(b[2])) {
         def f64 px=bx+float(beat)*beat_w
         gui.paint_rect(px,y+header-6.0*scale,1.0,bottom-y-header+6.0*scale,gui.theme_color_alpha("text_dim",0.12))
      }
      def str meter=to_str(b[2])+"/"+to_str(b[3]),marker=to_str(markers[bar])
      def str caption=to_str(bar+1)+"  "+banks[int(b[0])]+(col>=66.0*scale ? "  "+meter : "")
      def str info="Bar "+to_str(bar+1)+", Pattern "+banks[int(b[0])]+", "+meter+", "+to_str(b[1])+" BPM"+(marker!="" ? ", "+marker : "")
      def list rect=[bx+1.0,y+marker_h,max(1.0,col-2.0),header-marker_h-1.0]
      if gui.button_at("timeline_bar"+to_str(bar),"",rect,_arr_clear_style(),false,selected,false,info) {
         session.select_bar(s,bar)
      }
      gui.push_clip_rect(rect)
      if selected { gui.paint_rect(bx+1.0,y+marker_h,col-2.0,2.0*scale,gui.theme_color("accent")) }
      def bool show_tempo=col>=164.0*scale
      def f64 title_y=y+marker_h+(marked ? 3.0 : 8.0)*scale
      _text_at(bx+5.0*scale,title_y,col-(show_tempo ? 76.0 : 10.0)*scale,16.0*scale,caption,selected ? "accent" : "text")
      if show_tempo {
         _text_at(bx+col-68.0*scale,title_y,63.0*scale,15.0*scale,to_str(b[1])+" BPM","text_dim")
      }
      for beat in range(int(b[2])) {
         def f64 px=bx+float(beat)*beat_w
         gui.paint_rect(px+1.0,y+header-6.0*scale,1.0,5.0*scale,gui.theme_color("text_dim"))
      }
      gui.pop_clip_rect()
      if gui.item_hovered() { _=gui.tooltip(info) }
   }
   for i in range(future_count) {
      def f64 bx=x+gutter+used+guide_w*float(i)
      gui.paint_rect(bx,y+marker_h,guide_w,bottom-y-marker_h,gui.theme_color_alpha("window",0.32))
      gui.paint_rect(bx,y+marker_h,1.0,bottom-y-marker_h,gui.theme_color("border"))
      if i==0 {
         if gui.button_at("timeline_append","+ Add bar",[bx+3.0*scale,y+marker_h+2.0*scale,max(1.0,guide_w-6.0*scale),header-marker_h-4.0*scale],_arr_clear_style(),false,false,false,"Append linked bar") {
            _=session.bar_action(s,int(s["bar"]),"append")
         }
         _=gui.tooltip("Append a bar linked to the selected pattern")
      } else {
         _text_at(bx+5.0*scale,y+marker_h+(marked ? 3.0 : 8.0)*scale,guide_w-10.0*scale,16.0*scale,to_str(start+count+i+1),"text_faint")
      }
   }
   gui.paint_rect(x,y+header-1.0,available,1.0,gui.theme_color("border"))
   mut list lanes=[]
   mut dict previews=_preview_cache(s)
   def list clip_rect=gui._current_clip()
   selection.marquee_frame(s)
   def list picked=selection.cells(s)
   for row in range(lanes_count) {
      def int lane=lane_first+row
      def dict t=tracks[lane]
      def f64 top=y+header+float(row)*stride
      def bool suppressed=bool(t.get("mute",false)) || (soloing && !bool(t.get("solo",false)))
      def int peak=e ? engine.track_peak(e,lane) : 0
      def list lane_rect=[x,top,available,stride]
      if gui._current_clip_intersects(lane_rect) {
         def f64 lx=max(x,float(clip_rect[0])),ly=max(top,float(clip_rect[1]))
         def f64 rx=min(x+available,float(clip_rect[0])+float(clip_rect[2])),ry=min(top+stride,float(clip_rect[1])+float(clip_rect[3]))
         if rx>lx && ry>ly { lanes=lanes.append([lx,ly,rx,ry,lane]) }
      }
      _arr_track(s,t,lane,[x,top,gutter-1.0,stride],peak,suppressed,scale)
      def bool song_lane=play_bar>=0 && !suppressed && (engine.clip_state(e,lane)&255)==0
      for i in range(count) {
         def int bar=start+i
         def list b=bars[bar],p=positions[i]
         def f64 bx=float(p[0]),col=float(p[1])
         def bool selected=selection.has(picked,[lane,bar])
         def bool sounding=play_bar==bar && song_lane
         if _arr_cell(s,previews,t,lane,bar,b,[bx+1.0,top+1.0,max(1.0,col-2.0),stride-3.0],selected,sounding,suppressed,scale) {
            ;; Paste and independence can alter later linked cells in this
            ;; very frame. Drop summaries immediately after such an edit.
            previews=_preview_cache(s)
         }
      }
   }
   s["lanes"]=lanes
   s["arr_seen_track"]=int(s["track"])
   if bank_w>0.0 { _launcher(s,previews,x+available-bank_w,y,bank_w,header,stride,lane_first,lanes_count,scale) }
   gui.paint_rect(x+gutter-1.0,y,1.0,grid_h,gui.theme_color("border"))
   if play_bar>=start && play_bar<start+count {
      def list p=positions[play_bar-start]
      def f64 px=min(x+available-1.0,float(p[0])+float(p[1])*float(position[1]))
      ;; One continuous measured playhead, including a ruler cap, rather
      ;; than separate progress bars that could disagree across lanes.
      _=graph.line(px,y+marker_h+2.0*scale,px,bottom,gui.theme_color("ok"),1.5*scale)
      def int ink=gui.theme_color_u32("ok")
      _=gui.paint_triangles([px-4.0*scale,y+marker_h,ink,px+4.0*scale,y+marker_h,ink,px,y+marker_h+6.0*scale,ink])
   }
   gui.spacer_px(4.0*scale)
}

fn _launcher(dict s,dict cache,f64 x,f64 y,f64 w,f64 header,f64 stride,int first,int lanes,f64 scale) {
   def ptr e=s.get("engine",0)
   def tracks=s["doc"]["tracks"]
   def f64 gap=2.0*scale,cell=(w-6.0*scale)/float(tl.PATTERNS)
   gui.paint_rect(x,y,w,header+stride*float(lanes),gui.theme_color("surface"))
   gui.paint_rect(x,y,1.0,header+stride*float(lanes),gui.theme_color("border"))
   ;; Scene row: launch a bank on every track, or return to the song.
   def f64 sx=x+4.0*scale
   for bank in range(tl.PATTERNS) {
      ;; The text button's normal padding clips the scene letters on
      ;; compact docks. Measure the symbol and letter as one small unit.
      def rect=[sx+float(bank)*cell,y+2.0*scale,cell-gap,header*0.5-3.0*scale]
      def hint="Launch scene "+banks[bank]+" at the next bar"
      if gui.button_at("arrscene"+to_str(bank),"",rect,nil,false,false,false,hint) { _=session.scene(s,bank) }
      def f64 cx=float(rect[0])+0.5*float(rect[2])-5.0*scale,cy=float(rect[1])+0.5*float(rect[3])
      def ink=gui.theme_color_u32(gui.item_hovered() ? "ok" : "text_dim")
      _=gui.paint_triangles([cx-3.0*scale,cy-4.0*scale,ink,cx+3.0*scale,cy,ink,cx-3.0*scale,cy+4.0*scale,ink])
      gui.paint_centered_text([cx+3.0*scale,rect[1],14.0*scale,rect[3]],banks[bank],gui.theme_color("text"),true)
      gui.tooltip(hint)
   }
   if gui.button_at("arrsong","Song",[sx,y+header*0.5,w-8.0*scale,header*0.5-3.0*scale],nil,false,false,false,"All tracks follow the arrangement at the next bar") {
      _=session.scene(s,-1)
   }
   for row in range(lanes) {
      def int lane=first+row
      def t=tracks[lane]
      def int state=e ? engine.clip_state(e,lane) : 0
      def int playing=(state&255)-1,queued=(state>>8)-2
      def f64 top=y+header+float(row)*stride
      for bank in range(tl.PATTERNS) {
         def bool filled=selection.occupied(t,bank)
         def bool live=s.get("playing",false) && playing==bank
         def list rect=[sx+float(bank)*cell,top+2.0*scale,cell-gap,stride-6.0*scale]
         def str name=t["name"]+" · Pattern "+banks[bank]+(filled ? "" : ", empty")+(live ? ", playing" : (queued==bank ? ", queued" : ""))
         if gui.button_at("arrbank"+to_str(lane)+"."+to_str(bank),"",rect,design.track_style(lane,live,filled),false,live,false,name) && !drops.active() {
            _=session.select_track(s,lane)
            _=session.launch(s,lane,bank)
         }
         def bool hover=gui.item_hovered()
         drops.clip(s,lane,bank,"Pattern "+banks[bank])
         def f64 rx=float(rect[0]),ry=float(rect[1]),rw=float(rect[2]),rh=float(rect[3])
         gui.push_clip_rect(rx+1.0,ry+1.0,max(1.0,rw-2.0),max(1.0,rh-2.0))
         if filled { gui.paint_text(rx+4.0*scale,ry+2.0*scale,banks[bank],gui.theme_color("text"),true) }
         else { gui.paint_centered_text(rect,banks[bank],gui.theme_color("text_dim"),true) }
         if filled && rh>=24.0*scale {
            def dict data=_preview_data(cache,t,lane,bank,tl.STEPS)
            _preview(s,data,lane,tl.STEPS,[rx+3.0*scale,ry+16.0*scale,max(1.0,rw-6.0*scale),max(1.0,rh-19.0*scale)],-1,0)
         }
         if live || queued==bank { gui.paint_rect(rx+3.0*scale,ry+rh-3.0*scale,max(1.0,rw-6.0*scale),2.0*scale,gui.theme_color(queued==bank ? "warn" : "ok")) }
         gui.pop_clip_rect()
         if hover { _=gui.tooltip(name+" · Click launches at the next bar · Drag onto the timeline to copy") }
      }
   }
}

;; Live session controls use the toolkit's independent accessible caption.
;; The short, visible label is drawn once with real theme ink.
fn _session_action(str id,str name,str caption,list rect,int lane,str role="",bool selected=false,bool toggle=false) bool {
   def list surface=gui.theme_color("surface")
   def list ink=role!="" ? gui.theme_color(role) : (selected ? design.track_color(lane) : gui.theme_color("text"))
   def list bg=design.blend(surface,ink,role!="" || selected ? 0.19 : 0.04)
   def list edge=role!="" || selected ? ink : gui.theme_color("border")
   def list over=design.blend(bg,ink,0.12),down=design.blend(bg,ink,0.25)
   def dict style={
      "active":{"background":bg,"border":edge,"text":ink},
      "hovered":{"background":over,"border":ink,"text":ink},
      "pressed":{"background":down,"border":ink,"text":ink}}
   def bool launch=startswith(caption,"▶")
   def bool stop=startswith(caption,"■")
   def bool queued=startswith(caption,"…")
   def bool vector=launch || stop || queued
   def bool click=gui.button_at(id,vector ? "" : caption,rect,style,false,selected,toggle,name)
   if vector {
      def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
      def f64 scale=gui.scale()
      mut str label=""
      for bank in banks {
         if caption=="▶ "+bank || caption=="… "+bank { label=bank }
      }
      if caption=="■ All" || caption=="… All" { label="All" }
      def f64 cx=x+w*0.5-(label!="" ? float(label.len)*3.2*scale+4.0*scale : 0.0)
      def f64 cy=y+h*0.5
      def f64 r=min(6.0*scale,min(w,h)*0.20)
      gui.push_clip_rect(rect)
      if launch {
         def int c=gui.pack_rgba(float(ink[0]),float(ink[1]),float(ink[2]),1.0)
         _=gui.paint_triangles([cx-r,cy-r,c,cx-r,cy+r,c,cx+r,cy,c])
      } elif stop {
         _=graph.rounded([cx-r*0.8,cy-r*0.8,1.6*r,1.6*r],1.2*scale,ink)
      } else {
         ;; A queued command has a clock face, not a second play icon.
         _=graph.rounded([cx-r,cy-r,r*2.0,r*2.0],r,ink)
         _=graph.rounded([cx-r+1.4*scale,cy-r+1.4*scale,max(1.0,r*2.0-2.8*scale),max(1.0,r*2.0-2.8*scale)],max(0.0,r-1.4*scale),bg)
         _=graph.stroke([[cx,cy-r*0.54],[cx,cy],[cx+r*0.5,cy+r*0.22]],ink,1.1*scale)
      }
      if label!="" { gui.paint_text(cx+r+5.0*scale,cy-7.0*scale,label,ink,true) }
      gui.pop_clip_rect()
   }
   if gui.item_hovered() { _=gui.tooltip(name) }
   click
}

fn _text_at(f64 x,f64 y,f64 w,f64 h,str text,str color) {
   if w<=0.0 || h<=0.0 { return }
   gui.push_clip_rect(x,y,w,h)
   gui.paint_text(x,y,text,gui.theme_color(color),true)
   gui.pop_clip_rect()
}

fn _session_header(dict s,dict t,int lane,list rect,int sounding,int pending,bool running,f64 scale) bool {
   def bool selected=int(s["track"])==lane
   def str name=t["name"]
   def str patch=tl.patches[int(t["patch"])]
   def str status=pending>=0 ? "Queued "+banks[pending] : (pending==-1 ? "Stop queued" : (running && sounding>=0 ? "Playing "+banks[sounding] : "Ready"))
   if t.get("mute",false) { status="Muted" }
   elif t.get("solo",false) { status="Solo · "+status }
   def bool armed=int(s.get("arm",-1))==lane
   if armed { status="Armed · "+status }
   def bool click=gui.button_at("launch"+to_str(lane),"",rect,design.track_style(lane,selected,true),false,selected,false,
      "Select "+name+", "+patch+", "+status)
   def bool hover=gui.item_hovered()
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   gui.push_clip_rect(x+1.0,y+1.0,max(1.0,w-2.0),max(1.0,h-2.0))
   gui.paint_rect(x+2.0*scale,y+3.0*scale,3.0*scale,max(1.0,h-6.0*scale),design.track_color(lane))
   def bool show_state=pending>=-1 || (running && sounding>=0)
   _text_at(x+9.0*scale,y+3.0*scale,w-(show_state ? 21.0 : 13.0)*scale,17.0*scale,to_str(lane+1)+"  "+name,"text")
   if show_state {
      _=graph.rounded([x+w-10.0*scale,y+h*0.5-2.5*scale,5.0*scale,5.0*scale],2.5*scale,gui.theme_color(pending>=-1 ? "warn" : "ok"))
   }
   gui.pop_clip_rect()
   drops.track_target(s,lane)
   if hover { _=gui.tooltip(name+" · "+patch+" · "+status) }
   click
}

fn _session_clip(dict s,dict cache,dict t,int lane,int clip,str id,list rect,bool selected,bool active,bool pending,int play,f64 scale,f64 phase) bool {
   def dict data=_preview_data(cache,t,lane,clip,tl.STEPS)
   def int n=int(data["n"])
   def str detail=to_str(n)+" note"+(n==1 ? "" : "s")
   def str state=(n==0 ? ", empty" : "")+(selected ? ", selected" : "")+(active ? ", playing" : "")+(pending ? ", queued" : "")
   def str name=t["name"]+" · Clip "+banks[clip]+", "+detail+state
   def bool click=gui.button_at(id,"",rect,design.track_style(lane,selected,n>0),false,selected,false,name)
   def bool hover=gui.item_hovered()
   def f64 x=float(rect[0]),y=float(rect[1]),w=float(rect[2]),h=float(rect[3])
   gui.push_clip_rect(x+1.0,y+1.0,max(1.0,w-2.0),max(1.0,h-2.0))
   def ink=design.track_color(lane)
   if n>0 || selected { gui.paint_rect(x+2.0*scale,y+3.0*scale,2.0*scale,h-6.0*scale,ink) }
   def bool wide=w>=116.0*scale
   def str caption=(w>=164.0*scale ? "Pattern " : "")+banks[clip]
   def str count=n==0 ? "Empty" : (wide ? detail : to_str(n))
   def f64 right_w=min(w*0.56,(wide ? 66.0 : 42.0)*scale)
   ;; Independent caption/count regions make collision impossible even on
   ;; long custom track names, large note counts and high DPI.
   _text_at(x+7.0*scale,y+3.0*scale,max(1.0,w-right_w-9.0*scale),16.0*scale,caption,n>0 || selected ? "text" : "text_dim")
   _text_at(x+w-right_w,y+3.0*scale,right_w-4.0*scale,16.0*scale,count,"text_dim")
   ;; Selection and launch status already have a border and progress rail;
   ;; don't spend a second text row on them at the expense of the preview.
   def f64 top=19.0*scale
   def f64 plot_h=max(1.0,h-top-7.0*scale)
   _preview(s,data,lane,tl.STEPS,[x+7.0*scale,y+top,max(1.0,w-13.0*scale),plot_h],play,4,active ? phase : -1.0)
   if active || pending {
      _clip_progress([x+9.0*scale,y+h-5.0*scale,max(1.0,w-17.0*scale),3.0*scale],active ? phase : -1.0,pending,gui.theme_color("ok"),scale)
   }
   gui.pop_clip_rect()
   drops.clip(s,lane,clip,"Pattern "+banks[clip],clip)
   selection.marquee(s,lane,clip,rect,n>0)
   if hover { _=gui.tooltip(name+(active && phase>=0.0 ? " · Beat "+to_str(min(8,1+int(phase*8.0)))+" of 8" : "")+" · Drag moves, Ctrl+drag copies · Shift/Ctrl+click selects · Triangle launches") }
   click && !drops.active()
}

fn _session_context(dict s,dict cache,f64 scale,f64 height,bool wide,int play,f64 phase) {
   def int lane=int(s["track"])
   def int clip=session.active_clip(s)
   def t=s["doc"]["tracks"][lane]
   def dict data=_preview_data(cache,t,lane,clip,tl.STEPS)
   def int notes=int(data["n"])
   def str source=data["source"].get("sample",t.get("sample",""))
   def int sounding=session.playing_clip(s,lane),pending=session.queued_clip(s,lane)
   def bool active=s.get("playing",false) && sounding==clip
   def str status=pending==clip && active ? "Playing / queued" : (pending==clip ? "Queued" : (active ? "Playing" : "Selected"))
   def f64 gap=4.0*scale
   gui.spacer_px(height)
   def box=gui.last_item_rect()
   def f64 x=float(box[0]),y=float(box[1]),w=float(box[2]),h=float(box[3])
   ;; One useful detail panel instead of loose labels and oversized toolbar
   ;; rows. The selected clip remains accessible even when its lane is paged
   ;; away; the preview uses the same real sample/note data as the cells.
   _=graph.panel([x,y,w,h],gui.theme_color("border"),5.0*scale)
   _=graph.panel([x+1.0,y+1.0,w-2.0,h-2.0],gui.theme_color("surface"),4.0*scale)
   gui.paint_rect(x+2.0,y+2.0,3.0*scale,h-4.0,design.track_color(lane))
   def f64 inset=11.0*scale
   def f64 inner=max(1.0,w-2.0*inset)
   def f64 preview_w=wide ? inner*0.54 : inner
   def f64 actions_x=wide ? x+inset+preview_w+12.0*scale : x+inset
   def f64 actions_w=wide ? inner-preview_w-12.0*scale : inner
   def bool studio=s.get("studio",false)
   def f64 actions_y=wide ? y+(studio ? max(8.0*scale,(h-32.0*scale)*0.5) : 10.0*scale) : y+h-(studio ? 39.0 : 72.0)*scale
   def f64 preview_bottom=wide ? y+h-7.0*scale : actions_y-5.0*scale
   _text_at(x+inset,y+5.0*scale,preview_w,17.0*scale,t["name"]+" · "+banks[clip]+" · "+(notes==0 ? "Empty" : to_str(notes)+" notes"),"text")
   def str instrument=source!="" ? path.basename(source) : tl.patches[int(t["patch"])]
   _text_at(x+inset,y+21.0*scale,preview_w,16.0*scale,
      status+(active && phase>=0.0 ? " · "+to_str(min(8,1+int(phase*8.0)))+"/8" : "")+" · "+instrument,
      pending==clip ? "warn" : (active ? "ok" : "text_dim"))
   def f64 py=y+38.0*scale,ph=max(1.0,preview_bottom-py)
   if ph>=9.0*scale {
      _=graph.panel([x+inset,py,preview_w,ph],design.tint(lane,0.06),3.0*scale)
      gui.push_clip_rect(x+inset,py,preview_w,ph)
      _preview(s,data,lane,tl.STEPS,[x+inset+3.0*scale,py+3.0*scale,max(1.0,preview_w-6.0*scale),max(1.0,ph-9.0*scale)],active && play>=0 ? play&31 : -1,4,active ? phase : -1.0)
      if active || pending==clip { _clip_progress([x+inset+3.0*scale,py+ph-5.0*scale,max(1.0,preview_w-6.0*scale),3.0*scale],active ? phase : -1.0,pending==clip,gui.theme_color("ok"),scale) }
      gui.pop_clip_rect()
   }
   def f64 half=(actions_w-gap)*0.5
   if _session_action("clip_edit","Edit notes for "+t["name"]+" clip "+banks[clip],"Edit notes",[actions_x,actions_y,half,32.0*scale],lane,"",true) {
      s["tab"]=1 s["note_workspace"]=1 s["last_workspace"]=1
   }
   if studio {
      mut str op=""
      if actions.menu_at("clipMenu","Actions","clipCommands",[actions_x+half+gap,actions_y,half,32.0*scale],284.0*scale) {
         if gui.menu_item("clip_instrument","Open instrument") { op="instrument" }
         if gui.menu_item("clip_generate","Generate pattern") { op="generate" }
         gui.menu_separator()
         def int n=selection.total(s)
         def str what=n>1 ? to_str(n)+" clips" : "clip"
         if gui.menu_item("clip_cut","Cut "+what,"Ctrl X") { op="cut" }
         if gui.menu_item("clip_copy","Copy "+what,"Ctrl C") { op="copy" }
         if gui.menu_item("clip_paste","Paste clip","Ctrl V",false,s.get("clip_board",[]).len>0) { op="paste" }
         if gui.menu_item("clip_duplicate","Duplicate "+what,"Ctrl D") { op="duplicate" }
         if gui.menu_item("clip_clear","Clear "+what,"Del") { op="clear" }
         gui.menu_separator()
         if gui.menu_item("clip_select_all","Select all clips","Ctrl A") { op="select_all" }
         gui.end_popup()
      }
      if op=="instrument" { s["tab"]=7 s["last_workspace"]=7 }
      elif op=="generate" { s["tab"]=8 s["last_workspace"]=3 }
      elif op=="cut" { _=selection.cut_cells(s) }
      elif op=="copy" { _=selection.copy_cells(s) }
      elif op=="paste" { _=selection.paste_cells(s) }
      elif op=="duplicate" { _=selection.duplicate_cells(s) }
      elif op=="clear" { _=selection.clear_cells(s) }
      elif op=="select_all" { selection.select_all(s) }
      return
   }
   if _session_action("clip_instrument","Open "+t["name"]+" instrument","Instrument",[actions_x+half+gap,actions_y,half,32.0*scale],lane) {
      s["tab"]=7 s["last_workspace"]=7
   }
   def f64 by=actions_y+36.0*scale,bw=(actions_w-3.0*gap)*0.25
   if gui.button_at("clip_cut","Cut",[actions_x,by,bw,30.0*scale]) { _=session.clip_action(s,lane,clip,"cut") }
   if gui.button_at("clip_copy","Copy",[actions_x+bw+gap,by,bw,30.0*scale]) { _=session.clip_action(s,lane,clip,"copy") }
   gui.begin_disabled(s.get("clip_board",[]).len==0)
   if gui.button_at("clip_paste","Paste",[actions_x+2.0*(bw+gap),by,bw,30.0*scale]) { _=session.clip_action(s,lane,clip,"paste") }
   gui.end_disabled()
   if gui.button_at("clip_clear","Clear",[actions_x+3.0*(bw+gap),by,bw,30.0*scale]) { _=session.clip_action(s,lane,clip,"clear") }
   _=gui.tooltip("Clear this clip's notes and commands. Undo restores them.")
}

fn _session_states(dict s,int total) list {
   ;; Read the live engine once per lane for scene aggregation and cards.
   ;; Refresh on a launch action, rather than polling every lane for each
   ;; scene row. These values never persist beyond this view call.
   mut list states=[]
   for lane in range(total) { states=states.append([session.playing_clip(s,lane),session.queued_clip(s,lane)]) }
   states
}

fn session_view(dict s,f64 scale) {
   "Live clip grid with independent track launches, a scene per row, and track-local editing."
   if !session.enable_session(s) {
      gui.text_colored("Could not switch to the live session","warn")
      return
   }
   if s.get("studio",false) {
      ;; Session is part of the one-page Studio: back to the timeline.
      if gui.button("session_back","◂ Arrangement",0.0,24.0*scale) {
         if session.enable_arrangement(s) { s["tab"]=4 s["last_workspace"]=4 }
         return
      }
      _=gui.tooltip("Return to the timeline with its docked launcher and editor · F1")
   }
   def list tracks=s["doc"]["tracks"]
   def int total=tracks.len
   if total==0 { return }
   def f64 available=gui.remaining_w()
   def f64 gap=3.0*scale
   ;; Keep a separate launch target and a useful preview while using less
   ;; width for the global scene rail and no separate pagination row.
   def f64 gutter=min(76.0*scale,available*0.21)
   def int count=min(total,max(1,int((available-gutter)/(136.0*scale))))
   def f64 col=(available-gutter)/float(count)
   def int selected_track=int(s["track"])
   mut int first=max(0,min(total-count,int(s.get("session_first_track",0))))
   if selected_track!=int(s.get("session_seen_track",-1)) || count!=int(s.get("session_visible_tracks",0)) {
      first=selected_track<first ? selected_track : (selected_track>=first+count ? selected_track-count+1 : first)
      first=max(0,min(total-count,first))
   }
   def ptr e=s.get("engine",0)
   def int play=e ? engine.play_cell(e) : -1
   def bool running=s.get("playing",false) && play>=0
   def f64 phase=session_phase(s)
   def bool wide_context=available>=620.0*scale
   def f64 context_h=(s.get("studio",false) ? (wide_context ? 70.0 : 110.0) : (wide_context ? 92.0 : 144.0))*scale
   def f64 header=46.0*scale
   def f64 mix_h=29.0*scale
   ;; Gain has an ordinary labelled numeric control. Reserve its measured
   ;; height plus a small inter-section gap, then distribute the rest to clips.
   def f64 stride=max(43.0*scale,min(112.0*scale,(gui.remaining_h()-header-mix_h-context_h-42.0*scale)/float(tl.PATTERNS)))
   def f64 launch_w=min(36.0*scale,col*0.28)
   def f64 grid_h=header+stride*float(tl.PATTERNS)+mix_h
   def f64 visible=gui.remaining_h()
   gui.spacer_px(grid_h)
   def box=gui.last_item_rect()
   def f64 x=float(box[0]),y=float(box[1]),mix_y=y+header+stride*float(tl.PATTERNS)
   if count<total {
      def f64 bw=max(1.0,(gutter-2.0*gap)*0.5)
      gui.begin_disabled(first==0)
      if gui.button_at("session_prev","‹",[x,y+22.0*scale,bw,21.0*scale],nil,false,false,false,"Previous tracks") { first=max(0,first-count) }
      _=gui.tooltip("Previous tracks")
      gui.end_disabled()
      gui.begin_disabled(first+count>=total)
      if gui.button_at("session_next","›",[x+bw+gap,y+22.0*scale,bw,21.0*scale],nil,false,false,false,"Next tracks") { first=min(total-count,first+count) }
      _=gui.tooltip("Next tracks")
      gui.end_disabled()
      _text_at(x+3.0*scale,y+4.0*scale,gutter-6.0*scale,16.0*scale,to_str(first+1)+"–"+to_str(first+count)+" / "+to_str(total),"text")
   } else {
      _text_at(x+4.0*scale,y+6.0*scale,gutter-8.0*scale,17.0*scale,"Scenes","text")
      _text_at(x+4.0*scale,y+23.0*scale,gutter-8.0*scale,16.0*scale,"Launch all","text_dim")
   }
   s["session_first_track"]=first s["session_visible_tracks"]=count
   def dict previews=_preview_cache(s)
   selection.marquee_frame(s)
   def list picked=selection.cells(s)
   mut list states=_session_states(s,total)
   for clip in range(tl.PATTERNS) {
      def int state_id=clip+1
      mut bool all_live=running,all_queued=!!e
      for lane in range(total) {
         if int(states[lane][0])!=clip { all_live=false }
         if int(states[lane][1])!=clip { all_queued=false }
      }
      def str role=all_queued ? "warn" : (all_live ? "ok" : "")
      def f64 top=y+header+float(clip)*stride
      def str name="Launch scene "+banks[clip]+(all_queued ? ", queued" : (all_live ? ", playing" : ""))
      if _session_action("scene"+to_str(state_id),name,(all_queued ? "… " : "▶ ")+banks[clip],[x,top,gutter-gap,stride-gap],0,role) {
         _=session.scene(s,clip)
         states=_session_states(s,total)
      }
   }
   mut list lanes=[]
   for index in range(count) {
      def int lane=first+index
      def t=tracks[lane]
      def str id="launch"+to_str(lane)
      def f64 left=x+gutter+float(index)*col
      def int sounding=int(states[lane][0])
      def int pending=int(states[lane][1])
      if _session_header(s,t,lane,[left,y,col-gap,22.0*scale],sounding,pending,running,scale) { _=session.select_track(s,lane) }
      def f64 button_w=col/3.0
      def f64 controls_y=y+24.0*scale
      def bool mute=t.get("mute",false),solo=t.get("solo",false),arm=int(s.get("arm",-1))==lane
      if _session_action("session_mute"+to_str(lane),"Mute "+t["name"],"M",[left,controls_y,button_w-gap,20.0*scale],lane,mute ? "warn" : "",mute,true) {
         session.update(s,t,"mute",!mute)
      }
      if _session_action("session_solo"+to_str(lane),"Solo "+t["name"],"S",[left+button_w,controls_y,button_w-gap,20.0*scale],lane,solo ? "ok" : "",solo,true) {
         session.update(s,t,"solo",!solo)
      }
      if _session_action("session_arm"+to_str(lane),"Arm "+t["name"]+" for note recording","R",[left+2.0*button_w,controls_y,button_w-gap,20.0*scale],lane,arm ? "danger" : "",arm,true) {
         session.release_keys(s)
         if !arm { _=session.select_track(s,lane) }
         s["arm"]=arm ? -1 : lane
      }
      lanes=lanes.append([left,y,left+col-gap,y+min(visible,grid_h+38.0*scale),lane])
      for clip in range(tl.PATTERNS) {
         def int state_id=clip+1
         def bool active=running && sounding==clip
         def bool queued=pending==clip
         def bool selected=selection.has(picked,[lane,clip])
         def str key=id+"."+to_str(state_id)
         def f64 top=y+header+float(clip)*stride
         def str role=queued ? "warn" : (active ? "ok" : "")
         def str name=t["name"]+" · Clip "+banks[clip]
         if _session_action("session_"+key,"Launch "+name+(queued ? ", queued" : (active ? ", playing" : "")),queued ? "…" : "▶",[left,top,launch_w-gap,stride-gap],lane,role) {
            _=session.launch(s,lane,clip)
            states=_session_states(s,total)
         }
         if _session_clip(s,previews,t,lane,clip,key,[left+launch_w,top,col-launch_w-gap,stride-gap],selected,active,queued,active ? play&31 : -1,scale,phase) {
            selection.click(s,lane,clip,gui.item_hovered() ? gui.input_mods() : 0)
         }
      }
      def f64 iy=mix_y
      def f64 stop_w=launch_w
      if _session_action("session_stop"+to_str(lane),"Stop "+t["name"]+" clip"+(pending==-1 ? ", queued" : ""),pending==-1 ? "…" : "■",[left,iy,stop_w-gap,26.0*scale],lane,pending==-1 ? "warn" : "") {
         _=session.launch(s,lane,-1)
         states=_session_states(s,total)
      }
      if _session_action("session_instrument"+to_str(lane),"Open "+t["name"]+" instrument","Sound",[left+stop_w,iy,col-stop_w-gap,26.0*scale],lane) {
         _=session.select_track(s,lane)
         s["tab"]=7 s["last_workspace"]=7
      }
   }
   mut bool stopping=!!e
   for lane in range(total) { if int(states[lane][1])!=-1 { stopping=false } }
   if _session_action("scene_stop","Stop all clips"+(stopping ? ", queued" : ""),stopping ? "… All" : "■ All",[x,mix_y,gutter-gap,26.0*scale],0,stopping ? "warn" : "") {
      _=session.scene(s,-1)
   }
   s["lanes"]=lanes
   mut list widths=[gutter-gap]
   for i in range(count) { widths=widths.append(0.0) }
   gui.layout_row(widths,gap)
   gui.text_cell("Level")
   for i in range(count) {
      def int lane=first+i
      def t=tracks[lane]
      def f64 gain=gui.drag_float("session_gain"+to_str(lane),"Gain",float(t["gain"]),0.01,0.0,1.0,2)
      _=gui.tooltip("Gain · "+t["name"])
      session.update(s,t,"gain",gain)
   }
   s["session_seen_track"]=int(s["track"])
   gui.spacer_px(4.0*scale)
   _session_context(s,previews,scale,context_h,wide_context,play,phase)
}
