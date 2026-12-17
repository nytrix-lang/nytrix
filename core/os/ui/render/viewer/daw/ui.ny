;; Studio-style transport, pattern grid, arrangement and instrument inspector.
module core.os.ui.render.viewer.daw.ui(draw,event)
use core
use core.os.ui.render.viewer.daw.modulation as mod_ui
use core.os.sound.daw.patterns as patterns
use core.os.ui.render.viewer.daw.tracker as tracker
use core.os.ui.render.viewer.daw.clips as clips
use core.os.sound.daw.curves as curves
use core.os.sound.daw.equalizer as eq
use core.str as str
use core.os.sound.daw.monitor as monitor
use core.math (max,min)
use core.os.path as path
use core.os.ui.render.viewer.files.picker as picker
use core.os.sound.daw.engine as engine
use core.os.sound.daw.rack as rack
use core.os.sound.daw.timeline as tl
use core.os.ui.render.viewer.daw.session as session
use core.os.ui.render.viewer.daw.performance as performance
use core.os.ui.render.viewer.gui as gui
use core.os.ui.render.viewer.icons as icons
use core.os.ui.window.consts as key
use core.os.ui.window.platform.api (ACTION_REPEAT)

def fixed={"pinned":true,"titlebar":false,"movable":false,"resizable":false,"closable":false,"collapsible":false}
def list piano_keys=[key.KEY_A,key.KEY_W,key.KEY_S,key.KEY_E,key.KEY_D,key.KEY_F,key.KEY_T,key.KEY_G,key.KEY_Y,key.KEY_H,key.KEY_U,key.KEY_J,key.KEY_K,key.KEY_O,key.KEY_L,key.KEY_P,key.KEY_SEMICOLON]

fn _window(str id,f64 x,f64 y,f64 w,f64 h) bool {
   gui.apply_window_rect(id,[x,y,w,h])
   gui.begin_window(id,"",x,y,w,h,fixed)
}

fn _transport(dict s) {
   _=session.playback(s,s["playing"] ? engine.PAUSE : engine.PLAY)
}

fn _browse(dict s) {
   def open=!s.get("browse",false)
   s["browse"]=open
   s["add_zone"]=false
   gui.clear_focus()
   if !open { return }
   session.release_keys(s)
   if !is_dict(s.get("browser")) { s["browser"]=picker.create(path.dirname(s["file"]),"library",true) }
   s["browser"]["focus"]=true
}

fn event(dict s,int typ,any data) bool {
   if typ==key.EVENT_FOCUS_OUT { session.release_keys(s) return false }
   if !is_dict(data) { return false }
   if typ==key.EVENT_DATA_DROP {
      mut track=int(s["track"])
      def y=float(data.get("y",-1))
      def x=float(data.get("x",-1))
      for row in s.get("lanes",[]) {
         if x>=row[0] && x<row[2] && y>=row[1] && y<row[3] { track=int(row[4]) }
      }
      _=session.drop(s,data,track)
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
   if down && (gui.any_popup_open() || gui.editing_text()) { return false }
   if down && k>=key.KEY_F1 && k<=key.KEY_F6 { s["tab"]=k-key.KEY_F1 return true }
   if down && k==key.KEY_F7 {
      if s.get("narrow",false) { s["tab"]=6 }
      else { _=gui.focus_window("instrument") }
      return true
   }
   def focused=gui.focused_id()
   def tab_focused=str.startswith(focused,"sequencer::view") || str.startswith(focused,"sequencer::bars#tab")
   if down && tab_focused && (k==key.KEY_LEFT || k==key.KEY_RIGHT || k==key.KEY_HOME || k==key.KEY_END || k==key.KEY_SPACE) { return false }
   if down && s["tab"]==2 && tracker.shortcut(s,k,ctrl,(mods&key.MOD_SHIFT)!=0) { return true }
   if down && ctrl {
      if k==key.KEY_S { _save(s) return true }
      if k==key.KEY_Z || k==key.KEY_Y { _=session.history(s,k==key.KEY_Y || (mods&key.MOD_SHIFT)!=0) return true }
      if k==key.KEY_E { _=session.export_mix(s) return true }
      return false
   }
   if down && k==key.KEY_SPACE { _transport(s) return true }
   if down && k==key.KEY_ESCAPE { _=session.playback(s,engine.STOP) return true }
   if down && k==key.KEY_Z { s["octave"]=max(0,int(s["octave"])-1) return true }
   if down && k==key.KEY_X { s["octave"]=min(8,int(s["octave"])+1) return true }
   for i in range(piano_keys.len) {
      if piano_keys[i]!=k { continue }
      if down && s["tab"]==2 && !is_list(s["held"].get(to_str(i))) && int(data.get("action",0))!=ACTION_REPEAT {
         _=tracker.enter(s,(int(s["octave"])+1)*12+i)
      }
      return session.key_note(s,i,down)
   }
   false
}

fn _save(dict s) {
   def ok=session.save(s)
   gui.toast(ok ? "Saved "+path.basename(s["file"]) : s["message"],!ok)
}

fn _icon(str id,str name,str tip,f64 scale,bool on=false) bool {
   def hit=gui.icon_button(id,icons.icon_sprite(name),"",34.0*scale,32.0*scale,on,nil,tip)
   _=gui.tooltip(tip)
   hit
}

fn _bar(dict s,f64 width,f64 scale) {
   def song=s["doc"]
   def bars=song["bars"]
   def b=bars[int(s["bar"])]
   if width>=600.0*scale {
      if _icon("restart","rewind","Play from the start",scale) { _=session.playback(s,engine.RESTART) }
      gui.same_line()
   }
   if _icon("play",s["playing"] ? "pause" : "play","Play or pause   Space",scale,s["playing"]) { _transport(s) }
   gui.same_line()
   if _icon("stop","stop","Stop and rewind   Esc",scale) { _=session.playback(s,engine.STOP) }
   gui.same_line()
   def tempo=gui.drag_int("tempo","BPM",int(b[1]),0.5,40,260,116.0*scale)
   if tempo!=b[1] { b[1]=tempo session.edit(s) }
   if width>=480.0*scale {
      gui.same_line()
      def swing=gui.drag_int("swing","Swing %",int(float(song["swing"])*100.0+0.5),0.25,0,48,128.0*scale)
      session.update(s,song,"swing",float(swing)*0.01)
   }
   if width>=432.0*scale { gui.same_line() }
   if _icon("undo","undo","Undo   Ctrl Z",scale) { _=session.history(s,false) }
   gui.same_line()
   if _icon("redo","redo","Redo   Ctrl Y",scale) { _=session.history(s,true) }
   gui.same_line()
   if _icon("library","folder","Open a project or sample   Ctrl O",scale,s.get("browse",false)) { _browse(s) }
   gui.same_line()
   if _icon("save","save","Save project   Ctrl S",scale) { _save(s) }
   gui.same_line()
   if _icon("export","export_wav","Export audio   Ctrl E",scale) { _=session.export_mix(s) }
   if width>=780.0*scale {
      gui.same_line(20.0*scale)
      gui.text_colored(path.basename(s["file"])+(session.changed(s) ? " *" : ""),"text_dim")
   }
}

fn _grid(dict s,f64 scale,bool piano) {
   def song=s["doc"]
   def bar=song["bars"][int(s["bar"])]
   def int count=int(bar[2])*16/int(bar[3])
   def list tracks=song["tracks"]
   def int selected=int(s["track"])
   def int clip=int(bar[0])
   def int rows=piano ? 12 : tl.TRACKS
   def available=gui.remaining_w()
   def int span=available<680.0*scale ? 8 : 16
   def pages=int((count+span-1)/span)
   if int(s["page"])>=pages { s["page"]=0 }
   def first=int(s["page"])*span
   def number=int(min(span,count-first))
   def row_h=(piano ? 30.0 : 47.0)*scale
   def gutter=(piano ? 62.0 : 101.0)*scale
   def gap=max(1.0,3.0*scale)
   def unit=(available-gutter)/float(number)
   def pitch=gui.drag_int("pitch","Note",s["note"],0.5,1,127,116.0*scale)
   s["note"]=pitch
   gui.same_line()
   gui.text_colored(tracker.pitch_name(pitch),"accent")
   if pages>1 {
      gui.same_line()
      if _icon("previous","shot_prev","Previous steps",scale) { s["page"]=(int(s["page"])+pages-1)%pages }
      gui.same_line()
      if _icon("next","shot_next","Next steps",scale) { s["page"]=(int(s["page"])+1)%pages }
   }
   gui.spacer_px(row_h*float(rows)+32.0*scale)
   def box=gui.last_item_rect()
   def x,y=float(box[0]),float(box[1])
   def on=tracker.style("accent","window")
   def off=tracker.style("surface_hover","text_dim")
   def beat=tracker.style("surface_active","text")
   def live=tracker.style("ok","window")
   def ptr audio=s.get("engine",0)
   def int play=audio ? engine.play_cell(audio) : -1
   gui.paint_text(x+5.0*scale,y+6.0*scale,piano ? "Pitch" : "Track",gui.theme_color("text_dim"),true)
   for step in range(number) {
      def left=x+gutter+unit*float(step)
      gui.paint_text(left+4.0*scale,y+6.0*scale,to_str(first+step+1),gui.theme_color(step%4==0 ? "text" : "text_dim"),true)
      if play==clip*32+first+step { gui.paint_rect(left,y+24.0*scale,unit-gap,2.0*scale,gui.theme_color("ok")) }
   }
   mut lanes=[]
   for row in range(rows) {
      def int lane=piano ? selected : int(row)
      def dict track=tracks.get(lane)
      def cells=track.get("patterns").get(clip)
      def top=y+28.0*scale+row_h*float(row)
      def note=12*(int(s["octave"])+1)+11-row
      if !piano { lanes=lanes.append([x,top,x+available,top+row_h,lane]) }
      def label=piano ? tracker.pitch_name(note) : track["name"]
      def active=piano ? note==pitch : lane==selected
      if gui.button_at("lane"+to_str(row),label,[x,top,gutter-2.0*gap,row_h-gap],active ? on : off) {
         if piano { s["note"]=note }
         else { s["track"]=lane }
      }
      for col in range(number) {
         def i=first+int(col)
         def n=int(cells.get(i,0))
         def enabled=piano ? n==note : n>0
         def bg=enabled ? (play==clip*32+i ? live : on) : ((i/4)%2==0 ? beat : off)
         def rect=[x+gutter+float(col)*unit,top,unit-gap,row_h-gap]
         def label_note=enabled && !piano && unit>32.0*scale ? tracker.pitch_name(n) : ""
         if gui.button_at("step"+to_str(row*32+i),label_note,rect,bg) {
            s["cursor"]=i+1
            _=session.cell(s,lane,i,piano ? note : (n>0 ? n : (track["patch"]==0 ? 36 : pitch)))
         }
         if enabled && track["commands"][clip*tl.STEPS+i]!=0 {
            gui.paint_rect(float(rect[0])+4.0*scale,top+3.0*scale,unit-gap-8.0*scale,2.0*scale,gui.theme_color("window"))
         }
         if gui.item_hovered() { _=gui.tooltip(track["name"]+"   Step "+to_str(i+1)+"   "+(n==0 ? "Rest" : tracker.pitch_name(n))) }
      }
   }
   s["lanes"]=lanes
   def dict selected_track=tracks.get(int(s["track"]))
   if !piano { tracker.velocity(s,selected_track,clip,first,number,gutter,unit,scale) }
   tracker.tools(s,selected_track,clip,count,scale)
}

fn _slider(dict s,dict target,str id,str name,str field,f64 lo=0.0,f64 hi=1.0) {
   def v=gui.slider_float(id+field,name,float(target.get(field)),lo,hi)
   session.update(s,target,field,v)
}

fn _mixer(dict s,f64 scale) {
   def song=s["doc"]
   def tracks=song["tracks"]
   def int columns=gui.remaining_w()>=660.0*scale ? 6 : (gui.remaining_w()>=330.0*scale ? 3 : 2)
   def ptr e=s.get("engine",0)
   def cell=(gui.remaining_w()-float(columns-1)*10.0*scale)/float(columns)
   gui.begin_columns(columns,10.0*scale)
   for i in range(tl.TRACKS) {
      if i>0 { gui.next_column() }
      def t=tracks[i]
      def id="mix"+to_str(i)
      if gui.selectable(id,t["name"],s["track"]==i) { s["track"]=i }
      session.update(s,t,"pan",gui.knob(id+"pan","Pan",t["pan"],-1.0,1.0,t["pan_depth"]))
      session.update(s,t,"gain",gui.fader(id+"volume","Volume",t["gain"]))
      def level=e ? engine.track_peak(e,i) : 0
      gui.progress_bar(id+"meter",min(1.0,float(level)/32767.0),level>32767 ? "CLIP" : "Peak")
      def full=cell>=140.0*scale
      def button=(cell-4.0*scale)/3.0
      if gui.segment(id+"mute",full ? "Mute" : "M",t["mute"],button,26.0*scale,true) { session.update(s,t,"mute",!t["mute"]) }
      _=gui.tooltip("Mute this track")
      gui.same_line(2.0)
      if gui.segment(id+"solo",full ? "Solo" : "S",t["solo"],button,26.0*scale,true) { session.update(s,t,"solo",!t["solo"]) }
      _=gui.tooltip("Solo this track")
      gui.same_line(2.0)
      def armed=s.get("arm",-1)==i
      if gui.segment(id+"arm",full ? "Arm" : "R",armed,button,26.0*scale,true) { s["arm"]=armed ? -1 : i }
      _=gui.tooltip("Capture keyboard or MIDI notes on this track during playback")
      _slider(s,t,id,"Pan LFO","pan_depth")
      if t["pan_depth"]>0.0 { _slider(s,t,id,"Rate · Hz","pan_hz",0.05,16.0) }
      gui.spacing(2.0)
   }
   gui.end_columns()
   def ptr meter=s["driver"].get("meter",0)
   if meter {
      if !s.contains("analyzer") { s["analyzer"]=monitor.analyzer() }
      def analyzer=s["analyzer"]
      _=monitor.read(analyzer,meter)
      def level=float(analyzer["lufs"])
      gui.text_colored("Master    "+(level< -99.0 ? "—" : str.to_fixed(level,1))+" LUFS M   ·   400 ms","accent")
      def wide=gui.remaining_w()>580.0*scale
      if wide { gui.begin_columns(2,8.0*scale) }
      _=gui.plot_lines("scope",analyzer["scope"],"Waveform",0.0,116.0*scale)
      if wide { gui.next_column() }
      _=gui.plot_lines("spectrum",analyzer["bins"],"Spectrum    0 – 24 kHz",0.0,116.0*scale,0,true)
      if wide { gui.end_columns() }
   }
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
   clips.arrangement(s,scale)
   _plugin_automation(s)
   if gui.button("variation","Make independent",176.0*scale) {
      def int dest=patterns.variation(s["doc"],int(s["bar"]))
      if dest<0 { gui.toast("No empty pattern bank available",true) }
      else { session.edit(s) }
   }
   _=gui.tooltip("Copy this bar to an unused, empty pattern for independent editing")
   def bars=s["doc"]["bars"]
   def markers=s["doc"]["markers"]
   def current=int(s["bar"])
   def marker=gui.input_text("marker_name","Marker · bar "+to_str(current+1),markers[current],"Section name")
   if marker!=markers[current] && marker.len<=80 { markers[current]=marker session.edit(s) }
   def wide=gui.remaining_w()>=590.0*scale
   for i in range(bars.len) {
      def id="bar"+to_str(i)
      def b=bars[i]
      if _icon(id+"jump","play","Play from bar "+to_str(i+1),scale) { _=session.jump(s,i) }
      gui.same_line()
      def name=markers[i]=="" ? "Bar "+to_str(i+1) : markers[i]
      if gui.button(id,name,108.0*scale) { session.select_bar(s,i) }
      gui.tooltip(name)
      gui.same_line()
      def clip=gui.combo_box(id+"clip","",["Pattern A","Pattern B","Pattern C","Pattern D"],b[0],136.0*scale)
      if wide { gui.same_line() }
      def tempo=gui.drag_int(id+"tempo","BPM",int(b[1]),0.5,40,260,116.0*scale)
      gui.same_line()
      def beats=gui.drag_int(id+"meter","Beats",int(b[2]),0.1,1,8,105.0*scale)
      gui.same_line()
      def unit=gui.button(id+"unit","/ "+to_str(b[3]),52.0*scale) ? (b[3]==4 ? 8 : 4) : b[3]
      if clip!=b[0] || tempo!=b[1] || beats!=b[2] || unit!=b[3] {
         bars[i]=[clip,tempo,beats,unit] session.edit(s)
      }
   }
   if bars.len<tl.BARS && gui.button("add","Add bar",110.0*scale) {
      def b=bars[int(s["bar"])]
      s["doc"]["markers"]=markers.append("")
      s["doc"]["bars"]=bars.append([b[0],b[1],b[2],b[3]])
      session.edit(s)
   }
   if bars.len>1 && _icon("remove","remove","Remove the last bar",scale) {
      s["doc"]["markers"]=slice(markers,0,markers.len-1)
      s["doc"]["bars"]=slice(bars,0,bars.len-1)
      session.select_bar(s,s["bar"])
      session.edit(s)
   }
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
   if gui.button("bounce","Export audio") { _=session.export_mix(s) }
}

fn _rack(dict s,dict t) {
   def strip=gui.combo_box("strip","Insert on",rack.labels,s.get("strip",0))
   s["strip"]=strip
   def buses=s["doc"]["buses"]
   def field=strip==5 ? "voice_rack" : (strip==6 ? "send_rack" : "rack")
   def track_fx=strip==0 || strip>=5
   def chain=track_fx ? t[field] : buses[strip-1]
   mut remove=-1
   mut move=-1
   for i in range(chain.len) {
      def fx=chain[i]
      def id="strip"+to_str(strip)+"slot"+to_str(i)
      gui.separator()
      session.update(s,fx,"kind",gui.combo_box(id+"kind","",rack.kinds,fx["kind"]))
      session.update(s,fx,"bypass",gui.checkbox(id+"off","Bypass",fx["bypass"]))
      gui.same_line()
      if _icon(id+"remove","remove","Remove insert",gui.scale()) { remove=i }
      if i>0 {
         gui.same_line()
         if gui.button(id+"earlier","Earlier",80.0*gui.scale()) { move=i }
      }
      if !fx["bypass"] {
         def k=fx["kind"]
         if k==20 { session.update(s,fx,"route",0) }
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
         if k==22 || k==23 {
            def bands=fx.get("bands",[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0])
            gui.begin_columns(2,8.0*gui.scale())
            for band in range(8) {
               if band>0 { gui.next_column() }
               def current=float(bands[band])
               def next=gui.drag_float(id+"band"+to_str(band),eq.labels[band],current,0.1,-12.0,12.0,1)
               if next!=current {
                  bands[band]=next
                  fx["bands"]=bands
                  session.edit(s)
               }
            }
            gui.end_columns()
            if k==23 {
               _slider(s,fx,id,"Threshold","amount")
               _slider(s,fx,id,"Recovery speed","rate")
            }
         } elif k==21 {
            def shift=int((float(fx["amount"])-0.5)*2000.0)
            def hz=gui.drag_int(id+"shift","Shift · Hz",shift,1.0,-1000,1000)
            if shift!=hz { session.update(s,fx,"amount",0.5+float(hz)/2000.0) }
         } elif k!=2 { _slider(s,fx,id,k==19 ? "Threshold" : (k==20 ? "Ceiling" : (k==17 ? "Decay" : (k==18 ? "Attack" : "Amount"))),"amount") }
         if k>=5 && k!=15 && k<21 { _slider(s,fx,id,k>=19 ? "Recovery speed" : (k==17 ? "Damping" : (k==18 ? "Response" : "Rate / shape")),"rate") }
         _slider(s,fx,id,"Mix","mix")
      }
   }
   if move>0 {
      def temp=chain[move]
      chain[move]=chain[move-1] chain[move-1]=temp
      session.edit(s)
   }
   def add=chain.len<rack.slots && gui.button("insert","Add insert")
   if remove>=0 || add {
      mut next=[]
      for i in range(chain.len) { if i!=remove { next=next.append(chain[i]) } }
      if add { next=next.append({"kind":0,"bypass":false,"amount":0.5,"rate":0.45,"mix":1.0}) }
      if track_fx { t[field]=next } else { buses[strip-1]=next }
      session.edit(s)
   }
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
   _=gui.plot_lines(id+"_plot",s[cache],envelope ? "Envelope" : (warp ? "Source position" : "Song gain"),0.0,104.0*scale)
   mut names=[]
   for i in range(points.len) {
      names=names.append("Point "+to_str(i+1)+"   ·   "+str.to_fixed(float(points[i][0])*100.0,1)+"%")
   }
   def selected=int(min(last,int(s.get(selection,0))))
   def index=gui.combo_box(id+"_select","",names,selected)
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
   _slider(s,t,"","Stretch","stretch",0.25,4.0)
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

fn _inspector(dict s) {
   def song=s["doc"]
   def t=song["tracks"][int(s["track"])]
   gui.text_colored("INSTRUMENT    /    "+t["name"],"accent")
   def patch=gui.combo_box("patch","",tl.patches,t["patch"])
   if patch==11 && t["sample"]=="" { s["message"]="Drop an audio file to use the sampler." }
   elif patch!=t["patch"] {
      session.update(s,t,"patch",patch)
      session.update(s,t,"unison",patch==3 ? 5 : (patch==2 ? 2 : 1))
   }
   if t["sample"]!="" && (patch==11 || patch==8 || patch==12) {
      gui.text_colored(path.basename(t["sample"]),"text_dim")
      session.update(s,t,"reverse",gui.toggle("reverse","Reverse",t["reverse"]))
      _slider(s,t,"","Start","start",0.0,float(t["end"])-0.001)
      _slider(s,t,"","End","end",float(t["start"])+0.001,1.0)
      if patch==11 {
         session.update(s,t,"one_shot",gui.toggle("shot","One shot",t.get("one_shot",false)))
         _=gui.tooltip("Play the slice through on key release. Choke groups still cut it short.")
         _zones(s,t)
      }
   }
   _slider(s,t,"","Volume","gain")
   _curve(s,t,false)
   _slider(s,t,"","Pan","pan",-1.0,1.0)
   _slider(s,t,"","Cutoff","tone")
   mod_ui.assign(s,t,0)
   if gui.collapsing_header("amplitude","Amplitude",true) {
      _slider(s,t,"","Attack","attack")
      _slider(s,t,"","Decay","decay")
      _slider(s,t,"","Sustain","sustain")
      _slider(s,t,"","Release","release")
   }
   if patch!=0 && patch!=9 && patch!=10 && patch!=11 && gui.collapsing_header("voices","Unison",false) {
      session.update(s,t,"unison",gui.slider_int("count","Voices",t["unison"],1,8))
      _slider(s,t,"","Detune","detune",0.0,0.05)
      _slider(s,t,"","Stereo width","width")
      mod_ui.assign(s,t,3)
   }
   if patch!=0 && patch!=9 && patch!=10 && patch!=11 && gui.collapsing_header("modulation","Oscillator",false) {
      session.update(s,t,"modulation",gui.combo_box("modType","Mode",["Off","FM","PM","Ring","AM"],t["modulation"]))
      if t["modulation"]>0 {
         _slider(s,t,"","Depth","depth")
         _slider(s,t,"","Ratio","ratio",0.25,8.0)
      }
      _slider(s,t,"","Phase warp","warp")
   }
   _curve(s,t,false,true)
   mod_ui.matrix(s,t)
   if gui.collapsing_header("fx","Effects",true) {
      _slider(s,t,"","Drive","drive")
      mod_ui.assign(s,t,1)
      _slider(s,t,"","Delay send","send")
   }
   if gui.collapsing_header("delay","Delay return",false) {
      _slider(s,song,"","Time (ms)","delay_ms",1.0,1000.0)
      _slider(s,song,"","Feedback","feedback",0.0,0.96)
   }
   if gui.collapsing_header("routing","Routing",false) {
      session.update(s,t,"group",gui.combo_box("group","Route",["Master","Group A","Group B"],t["group"]))
      session.update(s,t,"choke",gui.combo_box("choke","Choke group",["Off","1","2","3","4","5","6","7","8"],t["choke"]))
      session.update(s,t,"phase",gui.checkbox("phase","Invert phase",t["phase"]))
      session.update(s,t,"pre",gui.checkbox("pre","Pre-fader sends",t["pre"]))
      if gui.collapsing_header("auxiliary","Additional sends",false) {
         def sends=t["sends"]
         for i in range(8) {
            if i==s["track"] { continue }
            def target=i<6 ? song["tracks"][i]["name"] : (i==6 ? "Group A" : "Group B")
            def old=float(sends[i])
            def next=gui.slider_float("aux"+to_str(i),target,old,0.0,1.0)
            if next!=old {
               sends[i]=next
               if tl.order(song["tracks"]).len!=tl.TRACKS { sends[i]=old gui.toast("This send would create a feedback loop",true) }
               else { session.edit(s) }
            }
         }
      }
   }
   if gui.collapsing_header("rack","Insert rack",false) { _rack(s,t) }
   gui.separator()
   _slider(s,song,"","Master","master")
   _native_insert(s)
   if gui.collapsing_header("midi","MIDI",false) { _ports(s) }
   if gui.collapsing_header("bounceOptions","Export",false) { _export(s) }
}

fn _native_insert(dict s) {
   def list slots=session.insert_slots(s)
   def list saved=session.saved_slots(s)
   if !gui.collapsing_header("native_insert","Native plug-ins",false) { return }
   s["rack_path"]=gui.input_text("rack_path","Rack file",s.get("rack_path",""),"Path to a rack JSON file")
   if gui.button("rack_load","Load rack") && session.load_rack(s,s["rack_path"]) { return }
   if slots.len==0 {
      if saved.len==0 { return }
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
         s["insert_param_id"]=to_str(item["id"]) s["insert_param_value"]=to_str(item["default"])
      }
   }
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
   if str.endswith(file,".clap") {
      s["insert_save_path"]=gui.input_text("insert_save_path","State file",s.get("insert_save_path",""),"New file path")
      if gui.button("insert_save","Save state") { _=session.save_insert(s,s["insert_save_path"]) }
   }
   if gui.button("insert_remember","Save settings to project") { _=session.remember_insert(s) }
   if saved.len>0 && gui.button("insert_forget","Remove from project") { session.forget_insert(s) }
}

fn draw(dict s,f64 w,f64 h) {
   def scale=gui.scale()
   performance.poll(s)
   def f64 bar=(w<432.0*scale ? 94.0 : 56.0)*scale
   def gap=4.0*scale
   def side=w>=910.0*scale ? min(348.0*scale,w*0.28) : 0.0
   def main=w-side-(side>0.0 ? gap : 0.0)
   s["narrow"]=side<=0.0
   s["lanes"]=[]
   if _window("transport",0.0,0.0,w,bar) {
      _bar(s,w,scale)
      gui.end_window()
   }
   if s.get("browse",false) {
      if _window("library",0.0,bar+gap,main,h-bar-gap) {
         if gui.button("back","Back",80.0*scale) { _browse(s) }
         gui.same_line()
         gui.text_colored((s.get("add_zone",false) ? "Add zone   " : "Load into   ")+s["doc"]["tracks"][int(s["track"])]["name"],"accent")
         def browser=s["browser"]
         def file=picker.draw(browser,0)
         if file!="" {
            if session.drop(s,{"paths":[file]},s["track"],s.get("add_zone",false)) { _browse(s) }
            else { browser["message"]=s["message"] }
         }
         gui.end_window()
      }
   } elif _window("sequencer",0.0,bar+gap,main,h-bar-gap) {
      def song=s["doc"]
      def bars=song["bars"]
      mut labels=[]
      for i in range(bars.len) {
         def b=bars[i]
         def bank=["A","B","C","D"][int(b[0])]
         labels=labels.append(to_str(i+1)+(main<480.0*scale ? bank : "   "+bank))
      }
      def bar_index=gui.tab_strip("bars",labels,s["bar"])
      if bar_index!=s["bar"] { session.select_bar(s,bar_index) }
      def pages=side>0.0 ? ["Steps","Piano roll","Tracker","Session","Arrange","Mixer"] : ["Steps","Piano","Tracker","Session","Arrange","Mixer","Sound"]
      def int selected=min(pages.len-1,int(s["tab"]))
      if main<432.0*scale {
         def int upper=gui.tab_strip("viewTop",slice(pages,0,4),selected<4 ? selected : -1)
         def int lower=gui.tab_strip("viewBottom",slice(pages,4,pages.len),selected>=4 && upper<0 ? selected-4 : -1)
         s["tab"]=lower>=0 ? lower+4 : (upper>=0 ? upper : selected)
      } else {
         s["tab"]=gui.tab_strip("view",pages,selected)
      }
      gui.spacing(1.0)
      if s["tab"]==2 { tracker.draw(s,scale) }
      elif s["tab"]==3 { clips.matrix(s,scale) }
      elif s["tab"]==4 { _arrange(s,scale) }
      elif s["tab"]==5 { _mixer(s,scale) }
      elif s["tab"]==6 { _inspector(s) }
      else { _grid(s,scale,s["tab"]==1) }
      gui.spacing()
      gui.separator()
      def ptr e=s.get("engine",0)
      def level=e ? engine.peak(e) : 0
      gui.progress_bar("level",min(1.0,float(level)/32767.0),level>32767 ? "CLIP" : "Master")
      gui.text_colored(s["message"],"text_dim")
      if main<432.0*scale { gui.text_colored("F1–F7  Views    Space  Play","text_dim") }
      else { gui.text_colored("F1–F7   Views     Space   Play     A–K   Notes     Z/X   Octave "+to_str(s["octave"]),"text_dim") }
      if s["tab"]==0 && main>=550.0*scale {
         gui.spacing(1.5)
         def lanes=song["tracks"]
         def laneWidth=(gui.remaining_w()-25.0*scale)/6.0
         def selected=tracker.style("surface_active","accent")
         def normal=tracker.style("surface_hover","text")
         gui.spacer_px(75.0*scale)
         def box=gui.last_item_rect()
         for j in range(tl.TRACKS) {
            def left=float(box[0])+float(j)*(laneWidth+5.0*scale)
            mut top=float(box[1])
            def t=lanes[j]
            def id="quick"+to_str(j)
            if gui.button_at(id,t["name"],[left,top,laneWidth,29.0*scale],s["track"]==j ? selected : normal) { s["track"]=j }
            def half=(laneWidth-2.0*scale)*0.5
            top+=32.0*scale
            if gui.button_at(id+"mute","Mute",[left,top,half,26.0*scale],t["mute"] ? tracker.style("accent","window") : normal) { session.update(s,t,"mute",!t["mute"]) }
            if gui.button_at(id+"solo","Solo",[left+half+2.0*scale,top,half,26.0*scale],t["solo"] ? tracker.style("ok","window") : normal) { session.update(s,t,"solo",!t["solo"]) }
            def peak=e ? engine.track_peak(e,j) : 0
            gui.paint_rect(left,top+31.0*scale,laneWidth,3.0*scale,gui.theme_color("surface_active"))
            if peak>0 { gui.paint_rect(left,top+31.0*scale,laneWidth*min(1.0,float(peak)/32767.0),3.0*scale,gui.theme_color(peak>32767 ? "accent" : "ok")) }
         }
      }
      gui.end_window()
   }
   if side>0.0 && _window("instrument",w-side,bar+gap,side,h-bar-gap) {
      _inspector(s)
      gui.end_window()
   }
   session.flush(s,gui.mouse_down())
}
