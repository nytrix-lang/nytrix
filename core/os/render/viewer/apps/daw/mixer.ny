;; Mixer strips, output routing, channel detail and on-demand master analysis.
module core.os.render.viewer.apps.daw.mixer(draw,routing,slider)
use core
use core.os.render.viewer.apps.daw.drops as drops
use core.math (max,min)
use core.str as str
use core.os.sound.daw.monitor as monitor
use core.os.sound.daw.engine as engine
use core.os.sound.daw.timeline as tl
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.tracker as tracker
use core.os.render.viewer.apps.daw.waveforms as waveforms
use core.os.render.viewer.apps.daw.spectrogram as history
use core.os.render.viewer.apps.daw.workspace as workspace

fn slider(dict s,dict target,str id,str name,str field,f64 lo=0.0,f64 hi=1.0) {
   def v=gui.slider_float(id+field,name,float(target.get(field)),lo,hi)
   actions.hint(name)
   session.update(s,target,field,v)
}

fn _mix_switches(dict s,dict t,str id,int lane,f64 scale) {
   gui.layout_row([0.0,0.0,0.0],2.0*scale)
   if actions.icon(id+"mute","mute","M","Mute "+t["name"],0.0,23.0*scale,t["mute"]) { session.update(s,t,"mute",!t["mute"]) }
   if actions.icon(id+"solo","solo","S","Solo "+t["name"],0.0,23.0*scale,t["solo"]) { session.update(s,t,"solo",!t["solo"]) }
   def armed=s.get("arm",-1)==lane
   if actions.icon(id+"arm","record","R","Arm "+t["name"]+" for note recording",0.0,23.0*scale,armed) {
      session.release_keys(s)
      if (s.get("studio",false) || s.get("session_mode",false)) && !armed { _=session.select_track(s,lane) }
      s["arm"]=armed ? -1 : lane
   }
}

fn _mix_fader(str id,f64 gain,int peak,f64 height,f64 scale) f64 {
   ;; A real peak meter sits next to the gain control instead of being
   ;; mistaken for a second gain readout. Both extend with the workspace.
   gui.begin_columns([2.35,1.0],4.0*scale)
   def f64 next=gui.fader(id,"Gain",gain,0.0,1.0,height)
   actions.hint("Gain")
   gui.next_column()
   def f64 head=gui.text_line_height()
   gui.spacer_px(height*scale+head)
   def rect=gui.last_item_rect()
   def f64 x=float(rect[0]),y=float(rect[1])+head+7.0*scale
   def f64 w=float(rect[2]),h=max(1.0,(height-34.0)*scale)
   if w>=46.0*scale { waveforms.meter_scale([x,y,w,h],peak,true) }
   else {
      def f64 mw=min(w,16.0*scale)
      waveforms.meter([x+(w-mw)*0.5,y,mw,h],peak,true)
   }
   gui.end_columns()
   next
}

fn _analysis(dict s,f64 scale) {
   def ptr meter=s["driver"].get("meter",0)
   mut list samples=[],bins=[]
   mut str loudness="No audio stream"
   if s.get("analysis_meter",0)!=meter {
      history.reset(s)
      s["analysis_meter"]=meter s["analysis_ready"]=false
   }
   if meter {
      if !s.contains("analyzer") { s["analyzer"]=monitor.analyzer() }
      def dict analyzer=s["analyzer"]
      if monitor.read(analyzer,meter) {
         s["analysis_ready"]=true
         history.push(s,analyzer["bins"],int(analyzer["block"]))
      }
      if s.get("analysis_ready",false) {
         samples=analyzer["scope"] bins=analyzer["bins"]
         def f64 level=float(analyzer["lufs"])
         loudness=(level< -99.0 ? "-inf" : str.to_fixed(level,1))+" LUFS M · 400 ms"
      } else { loudness="Waiting for audio" }
   } else { s["analysis_ready"]=false }
   def f64 width=gui.remaining_w()
   def bool wide=width>=560.0*scale
   def f64 size=25.0*scale
   mut int mode=int(s.get("analysis_view",2))
   if width>=390.0*scale { gui.layout_row([size,size,size,0.0,size,size],3.0*scale) }
   else { gui.text_colored(loudness,"text_dim") gui.layout_row([0.0,0.0,0.0,0.0,0.0],3.0*scale) }
   for i in range(3) {
      def name=["Waveform","Spectrum","Spectrogram"][i]
      if actions.icon("analysisView"+to_str(i),["waveform","meter","spectrogram"][i],name,name,size,size,mode==i) { mode=i }
   }
   s["analysis_view"]=mode
   if width>=390.0*scale { gui.text_cell(loudness) }
   def bool held=s.get("spectrum_hold",false)
   gui.begin_disabled(mode!=2)
   if actions.icon("historyHold",held ? "play" : "pause",held ? "Resume" : "Hold","Freeze or resume spectrogram history",size,size,held) { s["spectrum_hold"]=!held }
   if actions.icon("historyClear","sim_reset","Clear","Clear spectrogram history",size,size) { history.reset(s) }
   gui.end_disabled()
   def f64 height=min(196.0,max(80.0,gui.remaining_h()/scale-26.0))*scale
   if wide && mode!=0 { gui.begin_columns([1.0,1.65],8.0*scale) }
   if wide || mode==0 {
      gui.text_colored("Waveform · mono","text_dim")
      gui.spacer_px(height)
      waveforms.scope(gui.last_item_rect(),samples,gui.theme_color("accent"))
      if wide && mode!=0 { gui.next_column() }
   }
   if mode==2 {
      gui.text_colored(held ? "Spectrogram · held" : "Spectrogram · 94 Hz – 24 kHz","text_dim")
      history.draw(s,height)
   } elif mode==1 {
      gui.text_colored("Spectrum · dBFS","text_dim")
      gui.spacer_px(height)
      waveforms.spectrum(gui.last_item_rect(),bins,gui.theme_color("accent"))
   }
   if wide && mode!=0 { gui.end_columns() }
}

fn _channel_actions(dict s,dict t,f64 scale) {
   def list tracks=s["doc"]["tracks"]
   mut bool muted=false,solo=false
   for track in tracks {
      muted=muted || track["mute"]
      solo=solo || track["solo"]
   }
   def bool wide=gui.remaining_w()>=520.0*scale
   if wide { gui.layout_row([0.0,0.0,0.0,0.0],5.0*scale) }
   else { gui.layout_row([0.0,0.0],5.0*scale) }
   gui.begin_disabled(float(t["pan"])==0.0)
   if actions.button("mixCenter","pan_center","Center","Center the stereo pan") { session.update(s,t,"pan",0.0) }
   gui.end_disabled()
   gui.begin_disabled(float(t["gain"])==1.0)
   if actions.button("mixUnity","volume","0 dB","Set unity gain") { session.update(s,t,"gain",1.0) }
   gui.tooltip("Set "+t["name"]+" to 0 dB")
   gui.end_disabled()
   if !wide { gui.layout_row([0.0,0.0],5.0*scale) }
   gui.begin_disabled(!solo)
   if actions.button("mixClearSolo","solo","Clear solos","Clear all solos") {
      for track in tracks { session.update(s,track,"solo",false) }
   }
   gui.end_disabled()
   gui.begin_disabled(!muted)
   if actions.button("mixUnmute","sound","Unmute","Unmute all tracks") {
      for track in tracks { session.update(s,track,"mute",false) }
   }
   gui.end_disabled()
}

fn _mix_channel(dict s,f64 scale) {
   def int lane=int(s["track"])
   def dict t=s["doc"]["tracks"][lane]
   def bool wide=gui.remaining_w()>=480.0*scale
   if s.get("studio",false) {
      gui.layout_row([0.0,118.0*scale],4.0*scale)
      gui.text_cell(t["name"]+" · Channel")
      mut str op=""
      if actions.menu("mixActions","Actions","mixCommands",gui.remaining_w(),gui._item_h(),272.0*scale) {
         if gui.menu_item("mixInstrument","Open instrument") { op="instrument" }
         if gui.menu_item("mixNotes","Edit notes") { op="notes" }
         if gui.menu_item("mixRack","Effects rack") { op="rack" }
         if gui.menu_item("mixRouting","Routing and sends","",s.get("mix_routing_open",false)) { op="routing" }
         gui.end_popup()
      }
      if op=="instrument" { workspace.select_view(s,7) }
      elif op=="notes" { workspace.select_view(s,1) }
      elif op=="rack" {
         s["strip"]=0
         workspace.inspect(s,1)
      } elif op=="routing" { s["mix_routing_open"]=!s.get("mix_routing_open",false) }
   } else {
      gui.text_colored(t["name"]+" · Channel",design.track_color(lane))
      if wide { gui.layout_row([0.0,0.0,0.0,0.0],4.0*scale) }
      else { gui.layout_row([0.0,0.0],4.0*scale) }
      if actions.button("mixInstrument","oscillator","Instrument","Open this channel's instrument",0.0,26.0*scale) { workspace.select_view(s,7) }
      if actions.button("mixNotes","piano_roll","Edit notes","Edit this channel's selected clip",0.0,26.0*scale) { workspace.select_view(s,1) }
      if !wide { gui.layout_row([0.0,0.0],4.0*scale) }
      if actions.button("mixRack","rack","Rack","Edit inserts on this channel",0.0,26.0*scale) {
         s["strip"]=0
         workspace.inspect(s,1)
      }
      if actions.button("mixRouting","routing","Routing","Show this channel's modulation and sends",0.0,26.0*scale,s.get("mix_routing_open",false)) { s["mix_routing_open"]=!s.get("mix_routing_open",false) }
   }
   if wide { gui.layout_row([0.0,0.0],5.0*scale) }
   session.update(s,t,"group",gui.combo_box("mixroute","Output",["Master","Group A","Group B"],int(t["group"])))
   slider(s,t,"mixdetail","Delay send","send")
   _channel_actions(s,t,scale)
   if s.get("mix_routing_open",false) {
      slider(s,t,"mixdetail","Pan LFO","pan_depth")
      if float(t["pan_depth"])>0.0 { slider(s,t,"mixdetail","Rate · Hz","pan_hz",0.05,16.0) }
      routing(s,t,false)
   }
}

fn draw(dict s,f64 scale) {
   def dict song=s["doc"]
   def list tracks=song["tracks"]
   def ptr e=s.get("engine",0)
   def int master_peak=e ? engine.peak(e) : 0
   def f64 width=gui.remaining_w()
   ;; Keep a master strip visible while paging actual tracks. Never compress
   ;; seven strips into a phone-width row or silently change track selection.
   def f64 strip=width>=640.0*scale ? 118.0 : 104.0
   def int fit=int(width/(strip*scale))-1
   def int visible=fit<1 ? 1 : (fit>tl.TRACKS ? tl.TRACKS : fit)
   def int last=tl.TRACKS-visible
   def int selected=int(s["track"])
   mut int first=int(s.get("mix_first",0))
   if int(s.get("mix_last_track",-1))!=selected || int(s.get("mix_visible",0))!=visible {
      if selected<first || selected>=first+visible { first=(selected/visible)*visible }
   }
   first=first<0 ? 0 : (first>last ? last : first)
   if visible<tl.TRACKS {
      gui.layout_row([0.0,48.0*scale,48.0*scale],4.0*scale)
      gui.text_cell("Tracks "+to_str(first+1)+"–"+to_str(first+visible)+" / "+to_str(tl.TRACKS))
      gui.begin_disabled(first==0)
      if actions.icon("mixPrev","shot_prev","Prev","Previous channels",0.0,26.0*scale) { first=first<visible ? 0 : first-visible }
      gui.end_disabled()
      gui.begin_disabled(first>=last)
      if actions.icon("mixNext","shot_next","Next","Next channels",0.0,26.0*scale) { first=first+visible>last ? last : first+visible }
      gui.end_disabled()
   }
   s["mix_first"]=first s["mix_visible"]=visible s["mix_last_track"]=selected
   def f64 height=min(440.0,max(100.0,(gui.remaining_h()/scale-330.0)*0.92))
   def f64 title_h=max(gui._item_h(),25.0*scale)
   gui.begin_columns(visible+1,6.0*scale)
   for col in range(visible) {
      if col>0 { gui.next_column() }
      def int i=first+col
      def dict t=tracks[i]
      def str id="mix"+to_str(i)
      if gui.button(id,to_str(i+1)+" "+t["name"],gui.remaining_w(),title_h,design.track_style(i,int(s["track"])==i)) { _=session.select_track(s,i) }
      drops.track_target(s,i)
      def list head=gui.last_item_rect()
      gui.paint_rect(float(head[0])+2.0*scale,float(head[1])+4.0*scale,3.0*scale,float(head[3])-8.0*scale,design.track_color(i))
      _=gui.tooltip(t["name"]+" · "+tl.patches.get(int(t["patch"]),"Instrument"))
      gui.text_colored(tl.patches.get(int(t["patch"]),"Instrument"),"text_dim")
      session.update(s,t,"pan",gui.drag_float(id+"pan","Pan",float(t["pan"]),0.01,-1.0,1.0,2,0.0,{"axis":!s.get("studio",false)}))
      actions.hint("Pan")
      def list pan=gui.last_item_rect()
      def f64 middle=float(pan[0])+0.5*float(pan[2]),base=float(pan[1])+float(pan[3])-2.0*scale
      def f64 offset=float(t["pan"])*(float(pan[2])*0.5-2.0*scale)
      gui.paint_rect(middle-0.5,base-4.0*scale,1.0,6.0*scale,gui.theme_color("text_dim"))
      gui.paint_rect(middle+min(0.0,offset),base,max(2.0*scale,abs(offset)),2.0*scale,design.track_color(i))
      def int level=e ? engine.track_peak(e,i) : 0
      session.update(s,t,"gain",_mix_fader(id+"volume",float(t["gain"]),level,height,scale))
      gui.text_colored(design.level_text(level),level>32767 ? "danger" : "text_dim")
      _mix_switches(s,t,id,i,scale)
      gui.text_colored("→ "+["Master","Group A","Group B"][int(t["group"])],"text_dim")
   }
   gui.next_column()
   if gui.button("mixMaster","Master",gui.remaining_w(),title_h,tracker.style("surface_active","accent")) { s["mix_panel"]=1 }
   gui.text_colored("Output bus","text_dim")
   ;; Match the pan field above every channel so all faders start together.
   def list meter_label=gui._layout_rect(gui.remaining_w(),gui._labelled_h("Pan"))
   gui.paint_centered_text(meter_label,"Peak meter",gui.theme_color("text_dim"),true)
   session.update(s,song,"master",_mix_fader("master_gain",float(song["master"]),master_peak,height,scale))
   gui.text_colored(design.level_text(master_peak),master_peak>32767 ? "danger" : "text_dim")
   if actions.button("mixAnalysis","meter","Analyze","Open master analysis",gui.remaining_w(),23.0*scale) { s["mix_panel"]=1 }
   gui.text_colored(e ? "Audio engine" : "Offline","text_dim")
   gui.end_columns()
   gui.separator()
   ;; Analysis is an explicit view. Do not allocate an FFT analyzer or
   ;; transform a fresh audio snapshot on every mixer frame by default.
   def int panel=gui.tab_strip("mixPanel",["Channel","Analysis"],int(s.get("mix_panel",0)),0.0,26.0*scale)
   if panel>=0 && panel<=1 { s["mix_panel"]=panel }
   if int(s.get("mix_panel",0))==0 { _mix_channel(s,scale) }
   else { _analysis(s,scale) }
}

fn routing(dict s,dict t,bool basic=true) {
   def song=s["doc"]
   if basic { slider(s,t,"","Delay send","send") }
   if gui.collapsing_header("delay","Delay return",false) {
      slider(s,song,"","Time (ms)","delay_ms",1.0,1000.0)
      slider(s,song,"","Feedback","feedback",0.0,0.96)
   }
   if gui.collapsing_header("routing","Routing",false) {
      if basic { session.update(s,t,"group",gui.combo_box("group","Route",["Master","Group A","Group B"],t["group"])) }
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
}
