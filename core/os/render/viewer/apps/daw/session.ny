;; Persistent song data stays separate from window state and driver handles.
module core.os.render.viewer.apps.daw.session(create,close,begin_take,finish_take,load,save,save_as,export_mix,export_song,drop,edit,history,playback,launch,scene,jump,perform,release_keys,panic_midi,route_ump,reset_ump,capture,key_note,flush,startup_audio,set_insert_parameter,set_effect_track,save_insert,insert_slots,read_insert_parameters,open_insert_editor,edit_insert_automation,saved_slots,load_rack,enable_saved_insert,remember_insert,forget_insert,update,select_bar,select_track,select_clip,active_clip,step_count,set_step,clip_action,bar_action,duplicate_bars,timeline_view,timeline_zoom,timeline_scroll,cell,changed,enable_session,enable_arrangement,selected_clip,playing_clip,queued_clip,session_bpm,set_session_bpm,set_notes,edit_note,convert_legacy_note,delete_legacy_note,set_clip_block,import_soundfont,select_soundfont,soundfont_presets,soundfont_info,validate_soundfont,set_patch,soundfont_midi)
use core
use core.str as str
use core.math.parse.data.json (json_try_decode)
use core.os (file_read,file_write,file_exists,file_remove,ticks,getcwd)
use core.os.fs as fs
use core.os.path as path
use core.os.sound.res as res
use core.os.sound.daw.take as recorder
use core.os.sound.midi as midi
use core.os.sound.daw.engine as engine
use core.os.sound.daw.plugin.config as plugin_config
use core.os.sound.daw.device as device
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.patterns as patterns
use core.os.sound.daw.soundfont as sf
use core.os.render.viewer.apps.daw.plugin.editor as native
use core.os.render.viewer.apps.daw.waveforms as waveforms

fn create(str file="Untitled.nydaw",bool demo=false) dict {
   def song=tl.project(demo)
   def encoded=tl.encode(song)
   {"doc":song,"file":file,"last":encoded,"saved":encoded,"undo":[],"redo":[],"dirty":false,
      "sync":false,"playing":false,"driver":{},"bar":0,"page":0,"track":0,"octave":4,"note":60,
      "clip":-1,"clip_board":[],"cursor":1,"width":1,"timeline_first":0,"timeline_span":tl.BARS,
      "session_mode":false,"session_selected":[0,0,0,0,0,0],"session_clips":[-1,-1,-1,-1,-1,-1],
      "session_started":false,"session_paused":false,"session_engine":0,"session_plan":0,"session_tempo":0.0,
      "held":{},"arm":-1,"message":"Click a step or drop a sample","bindings":{},"parameter":0,"learn":false,"clock":false,"clockBpm":0,
      "format":0,"tail":1000,"normalize":false,"dither":false,"stems":false,"rate":1,
      "tab":0,"engine":0,"length":0,"loaded":false,"preview":false}
}

fn panic_midi(dict s) {
   release_keys(s)
   if is_dict(s.get("output")) {
      for lane in range(tl.TRACKS) { _=midi.write_message(s["output"],midi.control_change(lane,123,0)) }
   }
}

fn _close_session(dict s) {
   ;; Join the analysis worker before discarding this project's cached data.
   ;; Project replacement also goes through close().
   if s.contains("take") { recorder.release(s["take"]) s.remove("take") }
   waveforms.close(s)
   s["soundfont_cache"]={}
   panic_midi(s)
   s["arm"]= -1
   for port in ["input","output"] {
      if is_dict(s.get(port)) { _=midi.close_stream(s.get(port)) }
      s[port]=0 s[port+"Index"]=0
   }
   s["clockBpm"]=0 s["beatTime"]=0
   _close_audio(s)
}

fn close(dict s) { _close_session(s) }

fn _close_audio(dict s) {
   native.close(s.get("insert_editor",{}))
   s["insert_editor"]={} s["insert_parameters"]=[] s["insert_parameter_index"]=-1
   device.close(s.get("driver",{}))
   s["driver"]={} s["engine"]=0 s["playing"]=false s["held"]={}
   s["startup_audio_pending"]=false
   s["session_engine"]=0 s["session_plan"]=0 s["session_paused"]=false
   s["sf_midi_pending"]=[] s["sf_midi_lanes"]=0 s["sf_midi_reset"]=0
   s["sf_plan_engine"]=0 s["sf_plan_sources"]=[] s["mpePending"]={}
}

fn changed(dict s) bool { s.get("dirty",false) || s.get("last")!=s.get("saved") }

fn _clamp(int n,int lo,int hi) int { n<lo ? lo : (n>hi ? hi : n) }

fn _reset_session_clips(dict s) {
   s["session_visited"]=false
   s["arrangement_pending"]=false
   s["session_selected"]=[0,0,0,0,0,0]
   s["session_clips"]=[-1,-1,-1,-1,-1,-1]
   s["session_started"]=false s["session_paused"]=false
   s["session_engine"]=0 s["session_plan"]=0 s["session_tempo"]=0.0
}

fn _restore_session(dict s) {
   ;; Project validation has checked the optional saved workspace snapshot.
   ;; Loading remains stopped; the next Play uses the retained choices.
   def dict saved=s["doc"].get("session",{})
   if saved.len==0 { return }
   s["session_visited"]=true
   s["session_selected"]=slice(saved.get("selected",[]),0,tl.TRACKS)
   s["session_clips"]=slice(saved.get("clips",[]),0,tl.TRACKS)
   s["session_started"]=saved.get("started",false)
   s["session_tempo"]=float(saved.get("bpm",120.0))
}

fn _session_snapshot(dict s) dict {
   {"bpm":session_bpm(s),"selected":slice(s.get("session_selected",[0,0,0,0,0,0]),0,tl.TRACKS),
      "clips":slice(s.get("session_clips",[-1,-1,-1,-1,-1,-1]),0,tl.TRACKS),
      "started":s.get("session_started",false)}
}

fn enable_session(dict s) bool {
   "Enter live clips without changing the saved arrangement or losing previous clip choices."
   if s.get("session_mode",false) { return true }
   release_keys(s)
   def ptr e=s.get("engine",0)
   if e && !engine.session_transport(e,s.get("session_clips",[-1,-1,-1,-1,-1,-1]),engine.STOP) {
      s["message"]="Audio command queue is busy; try again"
      return false
   }
   s["session_visited"]=true
   s["session_mode"]=true s["playing"]=false s["sync"]=true
   s["session_engine"]=0 s["session_plan"]=0 s["session_paused"]=false
   s["arrangement_pending"]=false
   s["clip"]=selected_clip(s,int(s["track"])) s["page"]=0 s["cursor"]=1 s["width"]=1
   s["message"]="Session: select a clip or launch a scene"
   true
}

fn enable_arrangement(dict s) bool {
   "Return to song playback. Stop the live clock, retain its selections, and republish the arrangement."
   if !s.get("session_mode",false) { return true }
   release_keys(s)
   def ptr e=s.get("engine",0)
   if e && !engine.arrangement_transport(e,engine.STOP) {
      s["message"]="Audio command queue is busy; try again"
      return false
   }
   s["session_mode"]=false s["playing"]=false s["sync"]=true
   s["session_engine"]=0 s["session_plan"]=0 s["session_paused"]=false
   s["arrangement_pending"]=bool(e)
   s["clip"]=-1 s["page"]=0 s["cursor"]=1 s["width"]=1
   _clamp_steps(s)
   _reveal_bar(s)
   s["message"]="Arrangement: select a bar or clip to edit"
   true
}

fn selected_clip(dict s,int lane) int {
   if lane<0 || lane>=tl.TRACKS { return -1 }
   if s.get("session_mode",false) {
      def list selected=s.get("session_selected",[0,0,0,0,0,0])
      return _clamp(int(selected.get(lane,0)),0,tl.PATTERNS-1)
   }
   def int clip=int(s.get("clip",-1))
   if clip>=0 && clip<tl.PATTERNS { return clip }
   int(s["doc"]["bars"][int(s["bar"])][0])
}

fn playing_clip(dict s,int lane) int {
   "Current sounding bank, or retained transport choice when stopped."
   if lane<0 || lane>=tl.TRACKS { return -1 }
   def ptr e=s.get("engine",0)
   if s.get("session_mode",false) {
      if e && s.get("session_engine",0)==e && (s.get("playing",false) || s.get("session_paused",false)) {
         return (engine.clip_state(e,lane)&255)-1
      }
      def list clips=s.get("session_clips",[-1,-1,-1,-1,-1,-1])
      return int(clips.get(lane,-1))
   }
   def int bank=e ? (engine.clip_state(e,lane)&255)-1 : -1
   bank>=0 ? bank : int(s["doc"]["bars"][int(s["bar"])][0])
}

fn queued_clip(dict s,int lane) int {
   "Pending bank; -1 is a queued lane stop, -2 means no pending launch."
   def ptr e=s.get("engine",0)
   if !e || lane<0 || lane>=tl.TRACKS { return -2 }
   if s.get("session_mode",false) && (!s.get("playing",false) && !s.get("session_paused",false)) { return -2 }
   (engine.clip_state(e,lane)>>8)-2
}

fn session_bpm(dict s) f64 {
   def f64 tempo=float(s.get("session_tempo",0.0))
   tempo>=40.0 && tempo<=260.0 ? tempo : float(s["doc"]["bars"][0][1])
}

fn set_session_bpm(dict s,f64 bpm) bool {
   if !s.get("session_mode",false) || !(bpm>=40.0 && bpm<=260.0) { return false }
   if session_bpm(s)!=bpm { s["session_tempo"]=bpm s["sync"]=true }
   true
}

fn select_track(dict s,int lane) bool {
   if lane<0 || lane>=tl.TRACKS { return false }
   if (s.get("session_mode",false) || s.get("studio",false)) && lane!=int(s["track"]) {
      release_keys(s)
      if int(s.get("arm",-1))>=0 { s["arm"]=lane }
      s["page"]=0 s["cursor"]=1 s["width"]=1
   } elif lane!=int(s["track"]) && int(s.get("arm",-1))<0 &&
   int(s["doc"]["tracks"][int(s["track"])].get("patch",0))==13 {
      release_keys(s,int(s["track"]))
   }
   s["track"]=lane
   if s.get("session_mode",false) { s["clip"]=selected_clip(s,lane) }
   true
}

fn active_clip(dict s) int {
   selected_clip(s,int(s["track"]))
}

fn step_count(dict s) int {
   if s.get("session_mode",false) { return tl.STEPS }
   def int clip=int(s.get("clip",-1))
   if clip>=0 && clip<tl.PATTERNS { return tl.STEPS }
   def bar=s["doc"]["bars"][int(s["bar"])]
   int(bar[2])*16/int(bar[3])
}

fn _clamp_steps(dict s) {
   def int count=step_count(s)
   def int cursor=_clamp(int(s.get("cursor",1)),1,count)
   s["cursor"]=cursor s["width"]=_clamp(int(s.get("width",1)),1,count-cursor+1)
}

fn timeline_view(dict s) list {
   "Visible bar range as [first, count]. No project mutation."
   def int total=s["doc"]["bars"].len
   def int count=_clamp(int(s.get("timeline_span",tl.BARS)),1,total)
   [_clamp(int(s.get("timeline_first",0)),0,total-count),count]
}

fn timeline_zoom(dict s,int delta) bool {
   "One zoom step, centered on the selected bar when it is visible."
   if delta==0 { return false }
   def list view=timeline_view(s)
   def int first=int(view[0]),count=int(view[1])
   def int total=s["doc"]["bars"].len
   def int span=_clamp(delta>0 ? (count+1)/2 : count*2,1,total)
   if span==count { return false }
   def int bar=int(s["bar"])
   def int focus=bar>=first && bar<first+count ? bar : first+count/2
   s["timeline_first"]=_clamp(focus-span/2,0,total-span)
   s["timeline_span"]=span==total ? tl.BARS : span
   true
}

fn timeline_scroll(dict s,int delta) bool {
   def list view=timeline_view(s)
   def int first=int(view[0])
   def int limit=s["doc"]["bars"].len-int(view[1])
   def int next=_clamp(first+_clamp(delta,-tl.BARS,tl.BARS),0,limit)
   s["timeline_first"]=next
   next!=first
}

fn _reveal_bar(dict s) {
   def list view=timeline_view(s)
   def int first=int(view[0]),count=int(view[1]),bar=int(s["bar"])
   s["timeline_first"]=bar<first ? bar : (bar>=first+count ? bar-count+1 : first)
}

fn select_bar(dict s,int index) {
   def bars=s.get("doc").get("bars")
   s["bar"]=index>=0 && index<bars.len ? index : 0
   s["clip"]=s.get("session_mode",false) ? active_clip(s) : -1
   s["page"]=0
   _clamp_steps(s)
   _reveal_bar(s)
}

fn select_clip(dict s,int lane,int clip) bool {
   "An explicit bank can be edited without launching it or changing the arrangement."
   if clip< -1 || clip>=tl.PATTERNS || !select_track(s,lane) { return false }
   if s.get("session_mode",false) {
      if clip<0 { return true }
      def list selected=s.get("session_selected",[0,0,0,0,0,0])
      if int(selected[lane])!=clip { s["page"]=0 s["cursor"]=1 s["width"]=1 }
      selected[lane]=clip s["session_selected"]=selected s["clip"]=clip
      _clamp_steps(s)
      return true
   }
   if int(s.get("clip",-1))!=clip { s["page"]=0 s["cursor"]=1 s["width"]=1 }
   s["clip"]=clip
   _clamp_steps(s)
   true
}

fn _push(dict s,str field,str text) {
   mut a=s.get(field)
   if a.len>=64 { a=slice(a,1,a.len) }
   s[field]=a.append(text)
}

fn edit(dict s) { s["dirty"]=true s["sync"]=true }

fn update(dict s,dict target,str key,any value) {
   if target.get(key)==value { return }
   target[key]=value
   edit(s)
}

fn _sf_path(str filename) str {
   if filename=="" || filename.len>4096 { return "" }
   for i in range(filename.len) { if load8(filename,i)==0 { return "" } }
   return path.normalize(path.is_abs(filename) ? filename : path.join(getcwd(),filename))
}

fn _sf_error(str message) dict {
   {"ok":false,"message":message,"presets":[]}
}

fn _sf_inspect(dict s,str filename,bool refresh=false) dict {
   def str file=_sf_path(filename)
   if file=="" { return _sf_error("Choose a SoundFont (.sf2 or .sf3) file.") }
   def str ext=str.lower(path.extname(file))
   if ext!=".sf2" && ext!=".sf3" { return _sf_error("Choose a SoundFont (.sf2 or .sf3) file.") }
   if !fs.is_file(file) { return _sf_error("SoundFont file unavailable: "+path.basename(file)) }
   def dict cache=s.get("soundfont_cache",{})
   if !refresh && cache.contains(file) { return cache.get(file,{}) }
   mut dict info=_sf_error("FluidSynth library unavailable; install compatible libfluidsynth and libffi.")
   if sf.available() {
      def list native_rows=sf.presets(file)
      mut list items=[]
      for row in native_rows {
         if !is_list(row) || row.len!=3 { continue }
         def int bank=int(row.get(0,-1)),program=int(row.get(1,-1))
         if bank<0 || bank>16383 || program<0 || program>127 { continue }
         def str name=row.get(2,"")
         items=items.append({"bank":bank,"program":program,"name":name})
      }
      if items.len>0 { info={"ok":true,"message":"","presets":items} }
      else { info=_sf_error("SoundFont is unreadable or has no usable presets: "+path.basename(file)) }
   }
   if cache.len>=tl.TRACKS { s["soundfont_cache"]={} }
   elif !is_dict(s.get("soundfont_cache")) { s["soundfont_cache"]={} }
   def dict next=s["soundfont_cache"]
   next[file]=info
   return info
}

fn soundfont_info(dict s,int lane,bool refresh=false) dict {
   "Cached bank/program metadata; pass refresh=true after replacing a file."
   if lane<0 || lane>=tl.TRACKS { return _sf_error("Invalid track") }
   def dict t=s["doc"]["tracks"][lane]
   return _sf_inspect(s,t.get("soundfont",""),refresh)
}

fn soundfont_presets(dict s,int lane,bool refresh=false) list {
   def dict info=soundfont_info(s,lane,refresh)
   return info.get("presets",[])
}

fn _sf_find(list items,int bank,int program) any {
   if bank<0 || bank>16383 || program<0 || program>127 { return {} }
   for item in items {
      if is_dict(item) && int(item.get("bank",-1))==bank && int(item.get("program",-1))==program {
         return item
      }
   }
   return {}
}

fn _sf_probe(dict s,str file,int bank,int program) bool {
   def ptr handle=sf.open(file,48000,bank,program)
   if !handle {
      s["message"]="Could not open the selected SoundFont preset: "+path.basename(file)
      return false
   }
   sf.close(handle)
   true
}

fn _sf_problem(dict s,bool inspect=false) str {
   ;; Cheap checks for open/load; only examine a full bank after a failed
   ;; compilation/export, where the actual error is useful to the user.
   def list tracks=s["doc"]["tracks"]
   for t in tracks {
      if int(t.get("patch",0))!=13 { continue }
      def str file=t.get("soundfont","")
      if !fs.is_file(file) { return "SoundFont file unavailable: "+path.basename(file) }
      if !sf.available() { return "FluidSynth library unavailable; install compatible libfluidsynth and libffi." }
      if inspect {
         def dict info=_sf_inspect(s,file,true)
         if !info.get("ok",false) { return info.get("message","Cannot read SoundFont") }
         def dict chosen=_sf_find(info.get("presets",[]),int(t.get("sf_bank",0)),int(t.get("sf_program",0)))
         if chosen.len==0 { return "SoundFont preset unavailable: "+path.basename(file) }
      }
   }
   return ""
}

fn _audio_error(dict s,str fallback,bool inspect=false) str {
   def str error=_sf_problem(s,inspect)
   error=="" ? fallback : error
}

fn validate_soundfont(dict s,str file,int bank,int program) bool {
   "Validate the actual asset and preset before editing, never rely on a stale catalog."
   if bank<0 || bank>16383 || program<0 || program>127 {
      s["message"]="SoundFont bank or program out of range"
      return false
   }
   def dict info=_sf_inspect(s,file,true)
   if !info.get("ok",false) {
      s["message"]=info.get("message","Could not load SoundFont")
      return false
   }
   def list items=info.get("presets",[])
   def dict chosen=_sf_find(items,bank,program)
   if chosen.len==0 {
      s["message"]="SoundFont does not contain that bank and program"
      return false
   }
   return _sf_probe(s,_sf_path(file),bank,program)
}

fn _set_soundfont(dict s,int lane,str file,int bank,int program) bool {
   def dict t=s["doc"]["tracks"][lane]
   if int(t.get("patch",0))!=13 || t.get("soundfont","")!=file ||
   int(t.get("sf_bank",0))!=bank || int(t.get("sf_program",0))!=program {
      def dict probe=dict_clone(s["doc"])
      def list tracks=slice(probe["tracks"],0,tl.TRACKS)
      def dict proposed=dict_clone(t)
      proposed["soundfont"]=file proposed["sf_bank"]=bank proposed["sf_program"]=program proposed["patch"]=13
      tracks[lane]=proposed probe["tracks"]=tracks
      if !tl.valid(probe) {
         s["message"]="SoundFont conflicts with project settings"
         return false
      }
      ;; Only commit earlier edits after we know the complete proposed source
      ;; is valid. Keep track identity, notes, mixer, and FX intact.
      flush(s)
      release_keys(s,lane)
      t["soundfont"]=file t["sf_bank"]=bank t["sf_program"]=program t["patch"]=13
      edit(s)
   }
   true
}

fn import_soundfont(dict s,str filename,int lane,int bank=-1,int program=-1) bool {
   "Import a linked SoundFont, defaulting to its first real preset."
   if lane<0 || lane>=tl.TRACKS { return false }
   def str file=_sf_path(filename)
   def dict info=_sf_inspect(s,file,true)
   if !info.get("ok",false) {
      s["message"]=info.get("message","Could not load SoundFont")
      return false
   }
   def list items=info.get("presets",[])
   def dict chosen=bank==-1 && program==-1 ? items.get(0,{}) : _sf_find(items,bank,program)
   if chosen.len==0 {
      s["message"]="SoundFont does not contain that bank and program"
      return false
   }
   def int selected_bank=int(chosen.get("bank",-1)),selected_program=int(chosen.get("program",-1))
   if selected_bank<0 || selected_bank>16383 || selected_program<0 || selected_program>127 {
      s["message"]="Invalid SoundFont preset"
      return false
   }
   if !_sf_probe(s,file,selected_bank,selected_program) { return false }
   if !_set_soundfont(s,lane,file,selected_bank,selected_program) { return false }
   def str name=chosen.get("name","")
   s["message"]="Loaded "+path.basename(file)+(name=="" ? "" : " · "+name)
   true
}

fn select_soundfont(dict s,int lane,int bank,int program) bool {
   "Select a real preset from the linked bank without changing any clip data."
   if lane<0 || lane>=tl.TRACKS { return false }
   def dict t=s["doc"]["tracks"][lane]
   def str file=_sf_path(t.get("soundfont",""))
   if !validate_soundfont(s,file,bank,program) { return false }
   if !_set_soundfont(s,lane,file,bank,program) { return false }
   s["message"]="Selected SoundFont bank "+to_str(bank)+" · program "+to_str(program)
   true
}

fn set_patch(dict s,int lane,int patch) bool {
   if lane<0 || lane>=tl.TRACKS || patch<0 || patch>=tl.patches.len { return false }
   def dict t=s["doc"]["tracks"][lane]
   if int(t.get("patch",0))==patch { return true }
   if patch==13 {
      return select_soundfont(s,lane,int(t.get("sf_bank",0)),int(t.get("sf_program",0)))
   }
   flush(s)
   if int(t.get("patch",0))==13 { release_keys(s,lane) }
   t["patch"]=patch
   edit(s)
   true
}

fn _sf_source(dict t) list {
   if int(t.get("patch",0))!=13 { return [] }
   return [t.get("soundfont",""),int(t.get("sf_bank",0)),int(t.get("sf_program",0))]
}

fn _sf_lane_source(dict s,int lane) list { _sf_source(s["doc"]["tracks"][lane]) }

fn _sf_same_source(list a,list b) bool {
   if a.len!=b.len { return false }
   if a.len==0 { return true }
   def str file=a.get(0,"")
   def str other=b.get(0,"")
   file==other && int(a.get(1,-1))==int(b.get(1,-1)) &&
   int(a.get(2,-1))==int(b.get(2,-1))
}

fn _sf_mark_plan(dict s) {
   mut list sources=[]
   for lane in range(tl.TRACKS) { sources=sources.append(_sf_lane_source(s,lane)) }
   s["sf_plan_sources"]=sources s["sf_plan_engine"]=s.get("engine",0)
}

fn _sf_plan_matches(dict s,int lane) bool {
   if !s.get("engine",0) || s.get("sf_plan_engine",0)!=s["engine"] { return false }
   def list source=_sf_lane_source(s,lane)
   def list sources=s.get("sf_plan_sources",[])
   def list known=sources.get(lane,[])
   return source.len>0 && _sf_same_source(known,source)
}

fn _sf_flush_resets(dict s) int {
   mut int mask=int(s.get("sf_midi_reset",0))
   def ptr e=s.get("engine",0)
   if !e { s["sf_midi_reset"]=0 return 0 }
   for lane in range(tl.TRACKS) {
      def int bit=1<<lane
      if (mask&bit)!=0 && engine.soundfont_reset(e,lane,-2) { mask=mask&~bit }
   }
   s["sf_midi_reset"]=mask
   return mask
}

fn _sf_send(ptr e,list row) bool {
   def int lane=int(row[0]),member=int(row[1]),kind=int(row[2]),index=int(row[3]),value=int(row[4])
   if kind==0 { return engine.soundfont_cc(e,lane,index,value,member) }
   if kind==1 { return engine.soundfont_bend(e,lane,value,member) }
   if kind==2 { return engine.soundfont_pressure(e,lane,value,member) }
   return engine.soundfont_key_pressure(e,lane,index,value,member)
}

fn _sf_drain(dict s,int target=-1) bool {
   def int resets=_sf_flush_resets(s)
   def ptr e=s.get("engine",0)
   def list pending=s.get("sf_midi_pending",[])
   mut list keep=[]
   mut int blocked=resets
   mut int touched=int(s.get("sf_midi_lanes",0))
   for i in range(pending.len) {
      def list row=pending.get(i,[])
      def int lane=int(row[0]),bit=1<<lane
      ;; A controller received for an old bank/program is never sent to
      ;; a replacement bank, even when the source changes before startup.
      def list received=row.get(5,[])
      if !_sf_same_source(received,_sf_lane_source(s,lane)) { continue }
      if (target>=0 && target!=lane) || (blocked&bit)!=0 || !_sf_plan_matches(s,lane) || !_sf_send(e,row) {
         keep=keep.append(row)
         blocked=blocked|bit
      } else { touched=touched|bit }
   }
   s["sf_midi_pending"]=keep s["sf_midi_lanes"]=touched
   return target<0 ? blocked==0 : (blocked&(1<<target))==0
}

fn soundfont_midi(dict s,int lane,int member,str kind,int index,int value) bool {
   "Queue a live SoundFont control without opening an audio device. Bend is unsigned 14-bit."
   if lane<0 || lane>=tl.TRACKS || member< -1 || member>15 || value<0 { return false }
   def list source=_sf_lane_source(s,lane)
   if source.len==0 { return false }
   mut int code= -1
   if kind=="control_change" || kind=="cc" {
      if index<0 || index>127 || value>127 { return false }
      code=0
   } elif kind=="pitch_bend" || kind=="bend" {
      if value>16383 { return false }
      code=1 index=0
   } elif kind=="channel_pressure" || kind=="pressure" {
      if value>127 { return false }
      code=2 index=0
   } elif kind=="poly_pressure" || kind=="key_pressure" {
      if index<1 || index>127 || value>127 { return false }
      code=3
   }
   if code<0 { return false }
   mut list pending=s.get("sf_midi_pending",[])
   def list row=[lane,member,code,index,value,source]
   ;; Preserve ordered CC/RPN messages. Only adjacent continuous expression
   ;; on the very same address can be replaced by its latest value.
   if code>0 && pending.len>0 {
      def list prior=pending.get(pending.len-1,[])
      if int(prior[0])==lane && int(prior[1])==member && int(prior[2])==code &&
      int(prior[3])==index && _sf_same_source(prior.get(5,[]),source) {
         pending[pending.len-1]=row
         s["sf_midi_pending"]=pending
         _=_sf_drain(s,lane)
         return true
      }
   }
   if pending.len>=128 {
      ;; An overflowing FIFO may have lost a pedal-up. Reset live domains
      ;; and discard the incomplete sequence instead of retaining a stuck note.
      release_keys(s)
      s["message"]="SoundFont MIDI queue overrun"
      return false
   }
   s["sf_midi_pending"]=pending.append(row)
   _=_sf_drain(s,lane)
   true
}

fn _sf_ready_for_note(dict s,int lane) bool {
   if !_sf_plan_matches(s,lane) {
      def int n=_submit_live_song(s)
      if n<=0 {
         s["message"]=n==0 ? "Audio plan is busy; try again" : _audio_error(s,"Could not compile SoundFont",true)
         return false
      }
      s["sync"]=false s["compile_failed"]=false
   }
   return _sf_drain(s,lane)
}

fn _valid_clip(int lane,int clip) bool {
   lane>=0 && lane<tl.TRACKS && clip>=0 && clip<tl.PATTERNS
}

fn set_step(dict s,int lane,int clip,int step,int note) bool {
   "Set a note by absolute bank and step; zero clears it without changing its command."
   if !_valid_clip(lane,clip) || step<0 || step>=tl.STEPS || note<0 || note>127 { return false }
   def dict track=s["doc"]["tracks"][lane]
   def list cells=track["patterns"][clip]
   if cells[step]!=note {
      if note>0 && cells[step]==0 {
         mut int count=1
         def list rows=tl.note_events(track,clip)
         for row in rows {
            if int(row[0])==step { count+=1 }
         }
         if count>16 { s["message"]="This step already has 16 note onsets" return false }
      }
      cells[step]=note edit(s)
   }
   true
}

fn _same_notes(list a,list b) bool {
   if a.len!=b.len { return false }
   for i in range(a.len) {
      if !is_list(b[i]) || b[i].len!=4 { return false }
      for j in range(4) { if a[i][j]!=b[i][j] { return false } }
   }
   true
}

fn _invalidate_recordings(dict s,int lane,int clip) {
   ;; A user edit may reorder or remove recorded rows. Pending note-offs
   ;; must never modify an unrelated event that inherited the same index.
   def dict held=s.get("held",{})
   for key in dict_keys(held) {
      def item=held.get(key)
      if is_list(item) && item.len>4 && int(item[0])==lane && is_list(item[4]) && int(item[4].get(0,-1))==clip {
         item[4]=[]
      }
   }
}

fn set_notes(dict s,int lane,int clip,list events) bool {
   "Replace only the additive polyphonic note list. Legacy notes and commands stay intact."
   if !_valid_clip(lane,clip) { return false }
   def dict track=s["doc"]["tracks"][lane]
   if !tl.valid_notes(events,track["patterns"][clip]) { s["message"]="Invalid notes or more than 16 onsets at a step" return false }
   if _same_notes(tl.note_events(track,clip),events) { return true }
   if !tl.set_notes(track,clip,events) { return false }
   _invalidate_recordings(s,lane,clip)
   edit(s)
   true
}

fn edit_note(dict s,int lane,int clip,int index,list event) bool {
   "Append at index -1, replace an existing explicit note, or delete it with an empty event."
   if !_valid_clip(lane,clip) { return false }
   def list old=tl.note_events(s["doc"]["tracks"][lane],clip)
   if index< -1 || index>=old.len || (index<0 && event.len==0) { return false }
   mut list next=[]
   for i in range(old.len) {
      if i==index {
         if event.len>0 { next=next.append(event) }
      } else {
         def list row=old.get(i,[])
         next=next.append(row)
      }
   }
   if index<0 { next=next.append(event) }
   set_notes(s,lane,clip,next)
}

fn convert_legacy_note(dict s,int lane,int clip,int step,list event) bool {
   "Replace one legacy note with an explicit event, preserving its step command."
   if !_valid_clip(lane,clip) || step<0 || step>=tl.STEPS || event.len!=4 { return false }
   def dict track=s["doc"]["tracks"][lane]
   def list data=tl.clip_block(track,clip)
   if data.len!=3 || data[0][step]==0 { return false }
   data[0][step]=0
   def list rows=data[2]
   data[2]=rows.append(event)
   if !tl.clip_paste(track,clip,data) { s["message"]="Invalid note or full destination step" return false }
   _invalidate_recordings(s,lane,clip)
   edit(s)
   true
}

fn delete_legacy_note(dict s,int lane,int clip,int step) bool {
   set_step(s,lane,clip,step,0)
}

fn _same_block(list a,list b) bool {
   if a.len!=3 || b.len!=3 || !is_list(b[0]) || !is_list(b[1]) || !is_list(b[2]) ||
   a[0].len!=b[0].len || a[1].len!=b[1].len { return false }
   for i in range(a[0].len) { if a[0][i]!=b[0][i] || a[1][i]!=b[1][i] { return false } }
   _same_notes(a[2],b[2])
}

fn set_clip_block(dict s,int lane,int clip,list data) bool {
   "Transactional complete clip replacement without changing the selected editor bank."
   if !_valid_clip(lane,clip) { return false }
   def dict track=s["doc"]["tracks"][lane]
   def list before=tl.clip_block(track,clip)
   if before.len!=3 || !tl.clip_paste(track,clip,data) { return false }
   if !_same_block(before,data) {
      _invalidate_recordings(s,lane,clip)
      edit(s)
   }
   true
}

fn clip_action(dict s,int lane,int clip,str op,int source_lane=-1,int source_clip=-1) bool {
   "Copy or edit the whole bank, carrying notes and step commands together."
   if !_valid_clip(lane,clip) { return false }
   def tracks=s["doc"]["tracks"]
   def track=tracks[lane]
   def list before=tl.clip_block(track,clip)
   if before.len!=3 { return false }
   if op=="copy" {
      s["clip_board"]=before s["clip_boards"]=[]
      s["message"]="Copied clip"
      return true
   }
   mut list data=[]
   if op=="cut" || op=="clear" {
      mut list empty=[]
      for i in range(tl.STEPS) { empty=empty.append(0) }
      data=[empty,empty,[]]
   } elif op=="paste" {
      data=s.get("clip_board",[])
   } elif op=="duplicate" {
      if !_valid_clip(source_lane,source_clip) || (source_lane==lane && source_clip==clip) { return false }
      data=tl.clip_block(tracks[source_lane],source_clip)
   } else { return false }
   if !set_clip_block(s,lane,clip,data) {
      s["message"]="No complete clip to paste"
      return false
   }
   if op=="cut" { s["clip_board"]=before s["clip_boards"]=[] }
   _=select_clip(s,lane,clip)
   s["message"]=op=="cut" ? "Cut clip" : (op=="clear" ? "Cleared clip" : (op=="duplicate" ? "Duplicated clip" : "Pasted clip"))
   true
}

fn bar_action(dict s,int bar,str op) bool {
   "Edit arrangement slots, preserving each bar's meter, tempo and marker."
   if s.get("session_mode",false) { return false }
   def doc=s["doc"]
   def bars=doc["bars"]
   def markers=doc["markers"]
   if bar<0 || bar>=bars.len { return false }
   if op=="variation" {
      def int dest=patterns.variation(doc,bar)
      if dest<0 { s["message"]="No empty pattern bank available" return false }
      select_bar(s,bar)
      edit(s)
      s["message"]="Created independent pattern"
      return true
   }
   if op!="append" && op!="duplicate" && op!="delete" { return false }
   if op=="delete" && bars.len==1 { s["message"]="Keep at least one bar" return false }
   if op!="delete" && bars.len>=tl.BARS { s["message"]="Arrangement is full" return false }
   def b=bars[bar]
   mut list next=[]
   mut list labels=[]
   for i in range(bars.len) {
      if op=="delete" && i==bar { continue }
      next=next.append(bars[i])
      labels=labels.append(markers[i])
      if op=="duplicate" && i==bar {
         next=next.append([b[0],b[1],b[2],b[3]])
         labels=labels.append(markers[bar])
      }
   }
   if op=="append" {
      next=next.append([b[0],b[1],b[2],b[3]])
      labels=labels.append("")
   }
   doc["bars"]=next doc["markers"]=labels
   select_bar(s,op=="append" ? next.len-1 : (op=="duplicate" ? bar+1 : _clamp(bar,0,next.len-1)))
   edit(s)
   s["message"]=op=="delete" ? "Removed bar" : (op=="duplicate" ? "Duplicated bar (linked pattern)" : "Added bar")
   true
}

fn duplicate_bars(dict s,int first,int last) bool {
   "Insert linked copies of bars first..last right after last, keeping meter, tempo and markers."
   if s.get("session_mode",false) { return false }
   def doc=s["doc"]
   def bars=doc["bars"]
   def markers=doc["markers"]
   if first<0 || last<first || last>=bars.len { return false }
   if first==last { return bar_action(s,first,"duplicate") }
   def int n=last-first+1
   if bars.len+n>tl.BARS { s["message"]="Arrangement is full" return false }
   mut list next=[]
   mut list labels=[]
   for i in range(bars.len) {
      next=next.append(bars[i])
      labels=labels.append(markers[i])
      if i==last {
         for j in range(first,last+1) {
            def b=bars[j]
            next=next.append([b[0],b[1],b[2],b[3]])
            labels=labels.append(markers[j])
         }
      }
   }
   def int bar=int(s["bar"])
   doc["bars"]=next doc["markers"]=labels
   select_bar(s,bar>=first && bar<=last ? bar+n : last+1)
   edit(s)
   s["message"]="Duplicated "+to_str(n)+" bars (linked patterns)"
   true
}

fn _session_clock_tempo(dict s) f64 {
   def int bpm=int(s.get("clockBpm",0))
   s.get("clock",false) && bpm>=40 && bpm<=260 ? float(bpm) : session_bpm(s)
}

fn _session_opened(dict s) {
   _sf_mark_plan(s)
   if !s.get("session_mode",false) { s["arrangement_pending"]=false return }
   s["session_plan"]=s["engine"] s["sync"]=false
   ;; device.open has already submitted this exact projected plan.
   s["length"]=int(float(s["driver"].get("rate",48000))*480.0/_session_clock_tempo(s)+0.5)
}

fn _live_song(dict s) dict {
   def bpm=int(s.get("clockBpm",0))
   if s.get("session_mode",false) {
      ;; The engine reads the original banks, but gets a fixed 32-step
      ;; clock instead of the saved arrangement. No track data is copied.
      def song=dict_clone(s["doc"])
      song["bars"]=[[0,_session_clock_tempo(s),8,4]] song["markers"]=[""]
      return song
   }
   if !s.get("clock",false) || bpm==0 { return s.get("doc") }
   def song=tl.decode(tl.encode(s.get("doc")))
   if song.len>0 { for bar in song["bars"] { bar[1]=bpm } }
   song
}

fn export_song(dict s) dict {
   "Freeze the currently sounding session banks into a single 32-step bounce."
   if !s.get("session_mode",false) { return s["doc"] }
   def song=tl.decode(tl.encode(_live_song(s)))
   if song.len==0 { return {} }
   for lane in range(tl.TRACKS) {
      def track=song["tracks"][lane]
      def int clip=s.get("session_started",false) ? playing_clip(s,lane) : selected_clip(s,lane)
      if clip>=0 {
         if !tl.clip_paste(track,0,tl.clip_block(track,clip)) { return {} }
      } else {
         mut list empty=[]
         for i in range(tl.STEPS) { empty=empty.append(0) }
         if !tl.clip_paste(track,0,[empty,empty,[]]) { return {} }
      }
   }
   song
}

fn _submit_live_song(dict s) int {
   def ptr e=s.get("engine",0)
   def int length=engine.submit(e,_live_song(s))
   if length>0 {
      s["length"]=length
      _sf_mark_plan(s)
      if s.get("session_mode",false) { s["session_plan"]=e }
      else { s["arrangement_pending"]=false }
   }
   length
}

fn _session_ready(dict s) bool {
   def ptr e=s.get("engine",0)
   if !e { return false }
   if s.get("session_plan",0)==e && !s.get("sync",false) && !s.get("compile_failed",false) { return true }
   def int n=_submit_live_song(s)
   if n<=0 {
      s["message"]=n==0 ? "Audio plan is busy; try again" : _audio_error(s,"Could not compile session clips",true)
      return false
   }
   s["sync"]=false
   s["compile_failed"]=false
   true
}

fn _arrangement_ready(dict s) bool {
   ;; After switching out of Session, do not play the former 32-step plan
   ;; if the publisher is still waiting for an audio callback to retire it.
   if !s.get("arrangement_pending",false) { return true }
   def int n=_submit_live_song(s)
   if n<=0 {
      s["message"]=n==0 ? "Audio plan is busy; try again" : _audio_error(s,"Could not compile arrangement",true)
      return false
   }
   s["sync"]=false s["compile_failed"]=false
   true
}

fn insert_slots(dict s) list {
   def list chain=s.get("insert_rack",[])
   if chain.len>0 { return chain }
   def str file=s.get("insert_file","")
   if file=="" { return [] }
   [{"file":file,"id":s.get("insert_id",""),"state":s.get("insert_state",""),"track":int(s.get("insert_track",-1))}]
}

fn saved_slots(dict s) list {
   def doc=s["doc"]
   def list chain=doc.get("plugin_rack",[])
   if chain.len>0 { return chain }
   def dict effect=doc.get("master_insert",{})
   effect.len==0 ? [] : [effect]
}

fn _insert_events(dict s) {
   def driver=s["driver"]
   def output=s.get("output")
   for index in range(insert_slots(s).len) {
      for n in range(8) {
         def dict event=device.insert_event(driver,index)
         if event.len==0 { break }
         def str kind=event.get("type","")
         if index==int(s.get("insert_slot",0)) {
            if kind=="param" { s["insert_last_param"]=event }
            else { s["insert_last_event"]=event }
         }
         if kind!="param" && is_dict(output) { _outgoing_insert(output,event) }
      }
   }
}

fn _outgoing_insert(dict output,dict event) {
   def str kind=event.get("type","")
   if kind=="midi2" { _=midi.write_message(output,event) return }
   if kind=="sysex" { _=midi.write_message(output,midi.sysex(event["data"])) return }
   if kind=="note" {
      def int channel=int(event.get("channel",-1))
      def int key=int(event.get("key",-1))
      def f64 value=float(event.get("velocity",0))
      if channel>=0 && channel<16 && key>=0 && key<128 && value>=0.0 && value<=1.0 {
         def int velocity=int(127.0*value+0.5)
         if event.get("on",false) { _=midi.write_message(output,midi.note_on(channel,key,velocity)) }
         else { _=midi.write_message(output,midi.note_off(channel,key,velocity)) }
      }
      return
   }
   if kind!="midi" { return }
   def int status=int(event.get("status",0))
   def int a=int(event.get("a",0))
   def int b=int(event.get("b",0))
   if a>127 || b>127 { return }
   def int channel=status&15
   match status&240 {
      128 -> midi.write_message(output,midi.note_off(channel,a,b))
      144 -> midi.write_message(output,midi.note_on(channel,a,b))
      176 -> midi.write_message(output,midi.control_change(channel,a,b))
      192 -> midi.write_message(output,midi.program_change(channel,a))
      208 -> midi.write_message(output,midi.channel_pressure(channel,a))
      224 -> midi.write_message(output,midi.pitch_bend(channel,a+128*b-8192))
      _ -> nil
   }
}

fn flush(dict s,bool dragging=false) {
   def dict shell=s.get("insert_editor",{})
   if shell.len>0 && !native.poll(shell) { s["insert_editor"]={} }
   if s.get("dirty") && !dragging {
      def next=tl.encode(s.get("doc"))
      if next=="" { s["message"]="Invalid project settings" return }
      if next!=s.get("last") {
         _push(s,"undo",s.get("last"))
         s["last"]=next s["redo"]=[]
      }
      s["dirty"]=false
   }
   if s.get("engine") && s.get("startup_audio_pending",false) && !device.pending(s["driver"]) {
      s["startup_audio_pending"]=false
      if device.healthy(s["driver"]) {
         s["driver"]["name"]=device.output_name(s["driver"])
         if s.get("message")=="Opening audio output..." { s["message"]="Output   "+s["driver"]["name"]+"    48 kHz" }
      } else {
         _close_audio(s)
         s["message"]="Audio output unavailable. WAV export works offline."
      }
   }
   if s.get("engine") && s.get("driver",{}).len>0 && !device.pending(s["driver"]) && !device.healthy(s["driver"]) {
      _close_session(s)
      s["message"]="Audio device disconnected"
   }
   if s.get("engine") && (s.get("insert_file","")!="" || s.get("insert_rack",[]).len>0) {
      device.service(s["driver"])
      _insert_events(s)
      for index in range(insert_slots(s).len) {
         if device.insert_status(s["driver"],index)<0 && !s.get("insert_failed",false) {
            s["insert_failed"]=true
            s["message"]="Plug-in slot "+to_str(index+1)+" bypassed."
         }
      }
   }
   if s.get("engine") && !dragging && (s.get("sync") ||
      (s.get("session_mode",false) && s.get("session_plan",0)!=s.get("engine"))) {
      def n=_submit_live_song(s)
      if n==0 { _=_sf_drain(s) return }
      s["compile_failed"]=n<0
      if n>0 { s["length"]=n }
      else { s["message"]=_audio_error(s,"Could not compile this edit. Check the sample paths.",true) }
      s["sync"]=false
   }
   if s.get("sf_midi_pending",[]).len>0 || s.get("sf_midi_reset",0)!=0 { _=_sf_drain(s) }
}

fn history(dict s,bool redo) bool {
   flush(s)
   def from=redo ? "redo" : "undo"
   def items=s.get(from)
   if items.len==0 { return false }
   def text=items[items.len-1]
   def doc=tl.decode(text)
   if doc.len==0 { return false }
   for lane in range(tl.TRACKS) {
      if !_sf_same_source(_sf_lane_source(s,lane),_sf_source(doc["tracks"][lane])) { release_keys(s,lane) }
      for clip in range(tl.PATTERNS) { _invalidate_recordings(s,lane,clip) }
   }
   _push(s,redo ? "undo" : "redo",s.get("last"))
   s[from]=slice(items,0,items.len-1)
   s["doc"]=doc s["last"]=text s["sync"]=true
   s["bar"]=_clamp(int(s["bar"]),0,doc["bars"].len-1)
   s["page"]=0
   _clamp_steps(s)
   _reveal_bar(s)
   s["message"]=redo ? "Redone" : "Undone"
   true
}

fn load(dict s,str file) bool {
   if changed(s) { s["message"]="Save the current song before opening another." return false }
   def data=file_read(file)
   if is_err(data) { s["message"]="Could not open "+path.basename(file) return false }
   def doc=tl.decode(unwrap(data))
   if doc.len==0 { s["message"]="Invalid .nydaw project" return false }
   _close_session(s)
   for field in ["insert_file","insert_id","insert_state","insert_param_id","insert_param_value","insert_save_path"] {
      s[field]=""
   }
   s["insert_track"]= -1
   s["insert_rack"]=[] s["insert_slot"]=0
   s["doc"]=doc s["file"]=file s["loaded"]=true
   _reset_session_clips(s)
   _restore_session(s)
   s["undo"]=[] s["redo"]=[] s["last"]=tl.encode(doc) s["saved"]=s["last"]
   s["timeline_first"]=0 s["timeline_span"]=tl.BARS
   s["message"]="Opened "+path.basename(file)
   def str issue=_sf_problem(s,true)
   if issue!="" { s["message"]="Opened "+path.basename(file)+" · "+issue }
   select_bar(s,0)
   true
}

fn save_as(dict s,str file) bool {
   if file=="" || !str.endswith(file,".nydaw") { s["message"]="Enter a .nydaw project path" return false }
   if file==s.get("file") { return save(s) }
   if file_exists(file) { s["message"]="Choose a new project path" return false }
   def old=s.get("file"),loaded=s.get("loaded",false)
   s["file"]=file
   s["loaded"]=false
   if save(s) { return true }
   s["file"]=old
   s["loaded"]=loaded
   false
}

fn save(dict s) bool {
   flush(s)
   def file=s.get("file")
   if s.get("dirty") || (!s.get("loaded") && file_exists(file)) {
      s["message"]="Cannot save over an unopened project."
      return false
   }
   ;; Only explicit Save captures the transient tempo and desired launch
   ;; choices. Neither selection nor clip launch creates an undo entry or
   ;; modifies legacy arrangement bars.
   mut str encoded=s.get("last","")
   def dict snapshot=dict_clone(s["doc"])
   def bool save_session=s.get("session_mode",false) || s.get("session_visited",false)
   if save_session {
      snapshot["session"]=_session_snapshot(s)
      encoded=tl.encode(snapshot)
      if encoded=="" { s["message"]="Invalid session settings" return false }
   }
   def temp=file+"."+to_str(ticks())+".tmp"
   if is_err(file_write(temp,encoded)) || is_err(fs.rename(temp,file)) {
      _=file_remove(temp)
      s["message"]="Could not save "+file
      return false
   }
   if save_session { s["doc"]["session"]=snapshot.get("session",{}) }
   s["last"]=encoded s["saved"]=encoded s["loaded"]=true s["message"]="Saved "+file
   true
}

fn export_mix(dict s) bool {
   def stem=path.splitext(s.get("file"))[0]
   def suffix=[".wav",".flac",".ogg"][int(s["format"])]
   def rate=[44100,48000,96000][int(s["rate"])]
   mut file=stem+suffix
   def split=s["stems"]
   if file_exists(file) || (split && file_exists(stem+"-1"+suffix)) { file=stem+"-"+to_str(ticks())+suffix }
   def song=export_song(s)
   def ok=song.len>0 && (split ? device.write_stems(song,file,rate,s["tail"],s["normalize"],s["dither"]) :
      device.write_mix(song,file,rate,s["tail"],s["normalize"],s["dither"]))
   s["message"]=ok ? (split ? "Exported six stems for "+stem : "Exported "+file) : _audio_error(s,"Export failed. Check output files and codecs.",true)
   ok
}

fn drop(dict s,any data,int index,bool zone=false) bool {
   if !is_dict(data) || index<0 || index>=tl.TRACKS { return false }
   def paths=data.get("paths")
   if !is_list(paths) || paths.len!=1 || !is_str(paths[0]) { s["message"]="Drop one file at a time." return false }
   def file=paths[0]
   def ext=str.lower(path.extname(file))
   if !path.is_abs(file) || !fs.is_file(file) { s["message"]="Choose an existing local file." return false }
   if ext==".nydaw" && !zone { return load(s,file) }
   if ext==".sf2" || ext==".sf3" {
      if zone { s["message"]="SoundFonts are instruments, not sample zones." return false }
      if !import_soundfont(s,file,index) { return false }
      _=select_track(s,index)
      return true
   }
   if ext!=".wav" && ext!=".ogg" && ext!=".flac" && ext!=".mp3" && ext!=".aiff" && ext!=".opus" {
      s["message"]="Use a SoundFont (.sf2/.sf3) or WAV, FLAC, OGG, MP3, Opus or AIFF audio."
      return false
   }
   def clip=res.load(file)
   if !is_list(clip) || clip.get(0)!="SOUND_SOURCE" || clip[1].get("total_frames",0)<2 || clip[1].get("total_frames",0)>16000000 {
      s["message"]="Unreadable sample or more than 16 million frames."
      return false
   }
   def track=s.get("doc").get("tracks")[index]
   if zone {
      if track["sample"]=="" || track["zones"].len>=4 { s["message"]="Choose a base sample and up to four additional samples." return false }
      mut keys=[track["root"]]
      for item in track["zones"] { keys=keys.append(item["root"]) }
      mut root=60
      for candidate in [72,48,84,36,96] {
         if !keys.contains(candidate) { root=candidate break }
      }
      if int(track.get("patch",0))==13 { release_keys(s,index) }
      track["zones"]=track["zones"].append({"root":root,"sample":file})
      track["patch"]=11
      s["message"]="Zone added at MIDI "+to_str(root)
      edit(s)
      return true
   }
   if int(track.get("patch",0))==13 { release_keys(s,index) }
   track["sample"]=file track["patch"]=11 track["one_shot"]=true track["reverse"]=false
   track["start"]=0.0 track["end"]=1.0
   _=select_track(s,index)
   s["message"]="Loaded "+path.basename(file)
   edit(s)
   true
}

fn begin_take(dict s) bool {
   if s.contains("take") { return false }
   def take=recorder.open(int(s["track"]))
   if take.len==0 { s["message"]="Cannot open the default microphone at 48 kHz" return false }
   s["take"]=take
   true
}

fn finish_take(dict s,bool keep) bool {
   if !s.contains("take") { return false }
   def take=s["take"]
   recorder.stop(take)
   if keep {
      def str folder=path.dirname(s["file"])
      def str base=path.is_abs(folder) ? folder : path.join(getcwd(),folder)
      def str dest=path.join(base,"Take-"+to_str(ticks())+".wav")
      if !recorder.save(take,dest) {
         s["message"]="Could not save this take. Check the project folder and retry."
         return false
      }
      flush(s)
      def bool loaded=drop(s,{"paths":[dest]},int(take["lane"]))
      recorder.release(take) s.remove("take")
      if !loaded { s["message"]="Take saved to "+dest }
      return loaded
   }
   recorder.release(take) s.remove("take")
   true
}

fn startup_audio(dict s) bool {
   "Connect the session output once, without waiting for the audio server."
   if s.get("startup_audio_attempted",false) { return false }
   s["startup_audio_attempted"]=true
   ;; Never instantiate native plug-ins simply to play a diagnostic tone.
   if s.get("engine") || insert_slots(s).len>0 { return false }
   def str issue=_sf_problem(s)
   if issue!="" { s["message"]=issue return false }
   def d=device.open(_live_song(s),48000,wait_ready=false,startup_tone=true)
   if d.len==0 { return false }
   s["driver"]=d s["engine"]=d.get("engine") s["sync"]=true
   _session_opened(s)
   s["startup_audio_pending"]=true
   if is_dict(s.get("output")) { _=engine.midi_output(s["engine"],true) }
   s["message"]="Opening audio output..."
   true
}

fn _open(dict s) bool {
   if s.get("engine") {
      ;; An embedded or offline caller can supply its own engine, without
      ;; transferring ownership of an output device to this session.
      if s.get("driver",{}).len==0 { return true }
      if device.pending(s["driver"]) || device.healthy(s["driver"]) {
         ;; A real note or transport command takes priority over the test tone.
         device.cancel_startup_tone(s["driver"])
         return true
      }
      _close_audio(s)
   }
   def str issue=_sf_problem(s)
   if issue!="" { s["message"]=issue return false }
   def list slots=insert_slots(s)
   def d=device.open(_live_song(s),48000,plugins=slots)
   if !device.healthy(d) {
      s["message"]=_audio_error(s,slots.len==0 ? "Check the audio device and sample paths. WAV export works offline." : "Check the audio device and selected plug-in.",true)
      return false
   }
   s["insert_failed"]=false
   s["driver"]=d s["engine"]=d.get("engine") s["sync"]=true
   _session_opened(s)
   if is_dict(s.get("output")) { _=engine.midi_output(s["engine"],true) }
   s["message"]="Output   "+d.get("name")+"    48 kHz"
   if slots.len>0 {
      def int samples=device.insert_latency(d)
      s["message"]=to_str(slots.len)+" native plug-in"+(slots.len==1 ? "" : "s")+
      (samples>0 ? "   "+to_str(samples)+" samples" : "")
   }
   true
}

fn set_insert_parameter(dict s,str id,str value) bool {
   def id_data=json_try_decode(id)
   def value_data=json_try_decode(value)
   def any number=value_data.get("value")
   def any parameter=id_data.get("value")
   if !id_data.get("ok",false) || !value_data.get("ok",false) ||
   !is_int(parameter) || !(is_int(number) || is_float(number)) {
      s["message"]="Enter a numeric parameter ID and value."
      return false
   }
   if !_open(s) || !device.parameter(s.get("driver",{}),int(parameter),float(number),int(s.get("insert_slot",0))) {
      s["message"]="Could not queue the parameter. Check its ID and range."
      return false
   }
   s["message"]="Queued plug-in parameter "+id
   true
}

fn route_ump(dict s,list words) bool {
   if !_open(s) { return false }
   if device.send_ump(s["driver"],words) { return true }
   s["message"]="UMP needs a running CLAP instrument with a MIDI 2 input."
   false
}

fn reset_ump(dict s) {
   device.reset_ump(s.get("driver",{}))
}

fn read_insert_parameters(dict s) list {
   if !_open(s) { return [] }
   def list items=device.insert_parameters(s["driver"],int(s.get("insert_slot",0)))
   if items.len==0 { s["message"]="This plug-in exposes no editable parameters." }
   items
}

fn open_insert_editor(dict s) bool {
   if !_open(s) { return false }
   def int slot=int(s.get("insert_slot",0))
   def dict previous=s.get("insert_editor",{})
   if previous.len>0 && int(previous["slot"])==slot { return native.focus(previous) }
   native.close(previous)
   def str file=insert_slots(s)[slot]["file"]
   def ptr instance=device.insert_instance(s["driver"],slot)
   def dict shell=native.open(instance,path.basename(file))
   s["insert_editor"]=shell
   if shell.len==0 {
      s["message"]="This slot could not open a native X11 editor."
      return false
   }
   shell["slot"]=slot
   true
}

fn save_insert(dict s,str filename) bool {
   if !_open(s) { return false }
   def int index=int(s.get("insert_slot",0))
   def bool ok=device.save_insert(s.get("driver",{}),filename,index)
   if ok {
      def str saved=path.normalize(path.is_abs(filename) ? filename : path.join(getcwd(),filename))
      def list slots=s.get("insert_rack",[])
      if slots.len>0 { slots[index]["state"]=saved }
      else { s["insert_state"]=saved }
   }
   s["message"]=ok ? "Saved plug-in state" : "Choose a new file and a plug-in that supports state."
   ok
}

fn _absolute_rack(list entries,str folder) list {
   def str base=path.normalize(path.is_abs(folder) ? folder : path.join(getcwd(),folder))
   mut rack=[]
   for entry in entries {
      def copy=dict_clone(entry)
      def str file=copy["file"]
      def str state=copy.get("state","")
      copy["file"]=path.normalize(path.is_abs(file) ? file : path.join(base,file))
      copy["state"]=state=="" ? "" : path.normalize(path.is_abs(state) ? state : path.join(base,state))
      rack=rack.append(copy)
   }
   rack
}

fn _configure_rack(dict s,list entries,str folder) bool {
   if entries.len==0 || !plugin_config.valid(entries) { return false }
   def list rack=_absolute_rack(entries,folder)
   if s.get("engine",0) { _close_audio(s) }
   s["insert_rack"]=rack s["insert_slot"]=0 s["insert_last_param"]=nil s["insert_last_event"]=nil
   s["curve_slot"]=-1
   s["message"]=to_str(rack.len)+" native plug-in slots ready"
   true
}

fn load_rack(dict s,str filename) bool {
   def data=file_read(filename)
   if is_err(data) { s["message"]="Could not read the rack file." return false }
   def str content=unwrap(data)
   if content.len>1048576 { s["message"]="Rack file exceeds 1 MiB." return false }
   def decoded=json_try_decode(content)
   def entries=decoded.get("value")
   if !decoded.get("ok",false) || !is_list(entries) ||
   !_configure_rack(s,entries,path.dirname(filename)) {
      s["message"]="Invalid rack. Check plug-in paths, wet mixes and automation points."
      return false
   }
   true
}

fn _number(str text) any {
   def dict result=json_try_decode(text)
   def value=result.get("value")
   result.get("ok",false) && (is_int(value) || is_float(value)) ? value : nil
}

fn set_effect_track(dict s,int slot,int track) bool {
   "Move an effect, or its entire parallel group, to a source strip."
   def list slots=insert_slots(s)
   def dict selected=slots.get(slot,{})
   if selected.len==0 || track< -1 || track>=tl.TRACKS ||
   int(selected.get("track",-1))>=0 || !str.endswith(selected["file"],".clap") { return false }
   def int group=int(selected.get("parallel",0))
   mut list next=[]
   for i in range(slots.len) {
      def dict copy=dict_clone(slots[i])
      if i==slot || (group>0 && int(copy.get("parallel",0))==group) {
         if track>=0 { copy["effect_track"]=track }
         else { _=copy.delete("effect_track") }
      }
      next=next.append(copy)
   }
   if !plugin_config.valid(next) {
      s["message"]="This rack contains a plug-in that cannot move to the selected track."
      return false
   }
   if s.get("engine",0) { _close_audio(s) }
   s["insert_rack"]=next
   _=remember_insert(s)
   s["message"]="Routing saved. Play to apply the updated rack."
   true
}

fn edit_insert_automation(dict s,str parameter,str seconds,str value,int remove=0) bool {
   "Apply one edit to a stepped lane. Restart the rack at the next Play."
   def list slots=insert_slots(s)
   def int selected=int(s.get("insert_slot",0))
   def dict current=slots.get(selected,{})
   if current.len==0 || int(current.get("track",-1))>=0 { return false }
   def dict lane=current.get("automation",{})
   def list points=lane.get("points",[])
   def item=_number(parameter)
   def time=_number(seconds)
   def gain=_number(value)
   if remove==1 && !(is_int(time) || is_float(time)) { return false }
   if remove==0 && (!is_int(item) || !(is_int(time) || is_float(time)) || !(is_int(gain) || is_float(gain))) {
      s["message"]="Enter a parameter ID, time in seconds, and value."
      return false
   }
   mut list next=[]
   def f64 stamp=(is_int(time) || is_float(time)) ? float(time) : 0.0
   if remove!=2 {
      mut bool inserted=remove==1
      for i in range(points.len) {
         def list point=points[i]
         def f64 at=float(point[0])
         if !inserted && stamp<=at {
            next=next.append([stamp,gain])
            inserted=true
         }
         if at!=stamp { next=next.append(point) }
      }
      if !inserted { next=next.append([stamp,gain]) }
   }
   mut list proposed=[]
   for i in range(slots.len) {
      def dict copy=dict_clone(slots[i])
      if i==selected {
         if next.len==0 { _=copy.delete("automation") }
         else { copy["automation"]={"id":remove==0 ? item : lane["id"],"points":next} }
      }
      proposed=proposed.append(copy)
   }
   if !plugin_config.valid(proposed) {
      s["message"]="Start each lane at 0 seconds. Times must increase and stay within 600 seconds."
      return false
   }
   if s.get("engine",0) { _close_audio(s) }
   s["insert_rack"]=proposed
   _=remember_insert(s)
   s["message"]="Automation saved. Play to apply the updated rack."
   true
}

fn enable_saved_insert(dict s) bool {
   _configure_rack(s,saved_slots(s),path.dirname(s.get("file",""))) && _open(s)
}

fn remember_insert(dict s) bool {
   def list live=insert_slots(s)
   if live.len==0 || !plugin_config.valid(live) { return false }
   ;; Live paths are relative to the process, whereas stored project paths
   ;; are resolved relative to the project file. Store canonical absolute
   ;; paths to avoid resolving the same relative directory twice on recall.
   def list slots=_absolute_rack(live,getcwd())
   def doc=s["doc"]
   if s.get("insert_rack",[]).len>0 {
      _=doc.delete("master_insert")
      doc["plugin_rack"]=slots
   } else {
      _=doc.delete("plugin_rack")
      doc["master_insert"]=slots[0]
   }
   edit(s)
   s["message"]="Plug-in settings added to this project."
   true
}

fn forget_insert(dict s) {
   def doc=s["doc"]
   if doc.contains("master_insert") || doc.contains("plugin_rack") {
      _=doc.delete("master_insert")
      _=doc.delete("plugin_rack")
      edit(s)
   }
}

fn _session_transport(dict s,list clips,int action) bool {
   def ptr e=s.get("engine",0)
   if !engine.session_transport(e,clips,action) { return false }
   s["session_engine"]=e
   true
}

fn _session_playback(dict s,int action) bool {
   if action==engine.STOP {
      release_keys(s)
      if s.get("engine",0) && !_session_transport(s,s.get("session_clips",[-1,-1,-1,-1,-1,-1]),action) { return false }
      s["playing"]=false s["session_paused"]=false s["held"]={}
      return true
   }
   if action==engine.PAUSE {
      if !s.get("playing",false) { return true }
      if !engine.command(s.get("engine",0),action) { return false }
      s["playing"]=false s["session_paused"]=true
      return true
   }
   if action==engine.RESTART { release_keys(s) }
   if !_open(s) || !_session_ready(s) { return false }
   def ptr e=s["engine"]
   mut list clips=s.get("session_clips",[-1,-1,-1,-1,-1,-1])
   def bool resume=s.get("session_engine",0)==e && (s.get("playing",false) || s.get("session_paused",false))
   if action==engine.PLAY && resume {
      if !engine.command(e,action) { return false }
   } else {
      if (action==engine.PLAY || action==engine.RESTART) && !s.get("session_started",false) {
         clips=slice(s.get("session_selected",[0,0,0,0,0,0]),0,tl.TRACKS)
      }
      if !_session_transport(s,clips,action) { return false }
   }
   if action==engine.PLAY || action==engine.RESTART {
      s["session_clips"]=clips s["session_started"]=true
   }
   s["playing"]=action==engine.PLAY || action==engine.RESTART
   s["session_paused"]=action==engine.PAUSE
   true
}

fn _session_launch(dict s,int lane,int pattern) bool {
   def list clips=slice(s.get("session_clips",[-1,-1,-1,-1,-1,-1]),0,tl.TRACKS)
   if lane<0 {
      for i in range(tl.TRACKS) { clips[i]=pattern }
   } else { clips[lane]=pattern }
   def bool running=s.get("playing",false) || s.get("session_paused",false)
   if !running && pattern<0 {
      ;; Stopping an idle lane changes its retained choice without opening
      ;; audio or starting a transport.
      s["session_clips"]=clips s["session_started"]=true
      s["message"]=lane<0 ? "All clips stopped" : "Clip stopped"
      return true
   }
   if !_open(s) || !_session_ready(s) { return false }
   def ptr e=s["engine"]
   def bool queued=running && s.get("session_engine",0)==e
   if queued {
      if !(lane<0 ? engine.launch_scene(e,pattern) : engine.launch(e,lane,pattern)) { return false }
   } elif !_session_transport(s,clips,engine.RESTART) { return false }
   s["session_clips"]=clips s["session_started"]=true
   s["playing"]=true s["session_paused"]=false
   s["message"]=queued ? "Queued for the next 32-step loop" : (lane<0 ? "Scene launched" : "Clip launched")
   true
}

fn playback(dict s,int action) bool {
   if action<engine.PLAY || action>engine.RESTART { return false }
   if s.get("session_mode",false) { return _session_playback(s,action) }
   if action==engine.STOP && !s.get("engine") { release_keys(s) s["playing"]=false s["held"]={} return true }
   if action==engine.STOP || action==engine.RESTART { release_keys(s) }
   if !_open(s) { return false }
   if (action==engine.PLAY || action==engine.RESTART) && !_arrangement_ready(s) { return false }
   if !engine.command(s.get("engine"),action) { return false }
   s["playing"]=action==engine.PLAY || action==engine.RESTART
   if action==engine.STOP { s["held"]={} }
   true
}

fn launch(dict s,int track,int pattern) bool {
   if track<0 || track>=tl.TRACKS || pattern< -1 || pattern>=tl.PATTERNS { return false }
   if s.get("session_mode",false) { return _session_launch(s,track,pattern) }
   if !_open(s) || !_arrangement_ready(s) || !engine.launch(s["engine"],track,pattern) { return false }
   s["playing"]=true
   s["message"]="Queued for the next bar"
   true
}

fn scene(dict s,int pattern) bool {
   if pattern< -1 || pattern>=tl.PATTERNS { return false }
   if s.get("session_mode",false) { return _session_launch(s,-1,pattern) }
   if !_open(s) || !_arrangement_ready(s) || !engine.launch_scene(s["engine"],pattern) { return false }
   s["playing"]=true
   s["message"]=pattern<0 ? "Returning to the song at the next bar" : "Scene queued for the next bar"
   true
}

fn jump(dict s,int bar) bool {
   if s.get("session_mode",false) { return false }
   if bar<0 || bar>=s["doc"]["bars"].len || !_open(s) || !_arrangement_ready(s) || !engine.jump(s["engine"],bar) { return false }
   select_bar(s,bar)
   s["playing"]=true
   true
}

fn _capture_event(dict s,int lane,int clip,int step,int pitch,int velocity) int {
   def dict track=s["doc"]["tracks"][lane]
   def list rows=tl.note_events(track,clip)
   def int index=rows.len
   def list next=slice(rows,0,index)
   if !tl.set_notes(track,clip,next.append([step,pitch,1,velocity])) {
      s["message"]="Recording note rejected: clip onset limit"
      return -1
   }
   edit(s)
   index
}

fn capture(dict s,int position,int pitch,int velocity) bool {
   "Record note-on to the armed lane at the sounding pattern cell."
   def lane=int(s.get("arm",-1))
   if lane<0 || lane>=tl.TRACKS || position<0 || position>=tl.STEPS*tl.PATTERNS ||
   pitch<1 || pitch>127 || velocity<1 || velocity>127 { return false }
   def track=s["doc"]["tracks"][lane]
   def int clip=s.get("session_mode",false) ? playing_clip(s,lane) : position>>5
   if clip<0 || clip>=tl.PATTERNS { return false }
   if s.get("session_mode",false) || s.get("studio",false) {
      return _capture_event(s,lane,clip,position&31,pitch,velocity)>=0
   }
   def int at=clip*tl.STEPS+(position&31)
   if !set_step(s,lane,clip,position&31,pitch) { return false }
   def amount=int(float(velocity)*100.0/127.0+0.5)
   track["commands"][at]=tl.command(1,amount<1 ? 1 : amount)
   edit(s)
   true
}

fn _finish_recording(dict s,list item) {
   if item.len<5 || !is_list(item[4]) || item[4].len!=4 { return }
   def list record=item[4]
   def int lane=int(item[0]),clip=int(record[0]),index=int(record[1]),step=int(record[2])
   if !_valid_clip(lane,clip) || !s.get("engine",0) { return }
   def dict track=s["doc"]["tracks"][lane]
   def list rows=tl.note_events(track,clip)
   if index<0 || index>=rows.len { return }
   def list row=rows.get(index,[])
   if row.len!=4 || int(row[0])!=step || int(row[1])!=int(item[1]) || int(row[2])!=1 ||
   int(row[3])!=int(record[3]) { return }
   def int at=engine.play_cell(s["engine"])
   if at<0 { return }
   def int end=at&31
   ;; A held note crossing a clip boundary is capped at this clip's end.
   ;; Quantize a release within the same step to a one-step minimum.
   def int length=playing_clip(s,lane)!=clip || end<step ? tl.STEPS-step : max(1,end-step)
   if length<=1 { return }
   mut list next=[]
   for i in range(rows.len) {
      if i==index {
         next=next.append([step,int(row[1]),length,int(row[3])])
      } else {
         def list prior=rows.get(i,[])
         next=next.append(prior)
      }
   }
   if tl.set_notes(track,clip,next) { edit(s) }
}

fn perform(dict s,str key,int pitch,int velocity,bool send=true,int member=-1) bool {
   def held=s.get("held")
   def item=held.get(key,nil)
   if velocity==0 {
      if !is_list(item) { return false }
      def int channel=int(item.get(3,-1))
      def sent=channel>=0 ? engine.mpe_note(s.get("engine"),item[0],channel,item[1],0) : engine.note(s.get("engine"),item[0],item[1],0)
      if !sent { return false }
      _finish_recording(s,item)
      if item[2] && is_dict(s.get("output")) { _=midi.write_message(s["output"],midi.note_off(item[0],item[1])) }
      held[key]=nil
      return true
   }
   if is_list(item) { return true }
   if pitch<1 || pitch>127 || velocity<0 || velocity>127 || !_open(s) { return false }
   def arm=int(s.get("arm",-1))
   def lane=arm>=0 ? arm : int(s["track"])
   def bool soundfont=_sf_lane_source(s,lane).len>0
   if soundfont && !_sf_ready_for_note(s,lane) { return false }
   if member>=0 {
      def pending=s.get("mpePending",{})
      def queued=pending.get(member)
      if is_dict(queued) {
         for control in dict_keys(queued) {
            if !engine.mpe_expression(s["engine"],member,int(control),int(queued.get(control,0)),int(s["doc"]["midi"].get("mpe_range",48))) { return false }
         }
         pending[member]=nil
      }
   }
   def sent=member>=0 ? engine.mpe_note(s.get("engine"),lane,member,pitch,velocity) : engine.note(s.get("engine"),lane,pitch,velocity)
   if !sent { return false }
   if soundfont { s["sf_midi_lanes"]=int(s.get("sf_midi_lanes",0))|(1<<lane) }
   mut list recorded=[]
   if arm>=0 && s["playing"] {
      def pos=engine.play_cell(s["engine"])
      def clip=engine.clip_state(s["engine"],lane)&255
      if pos>=0 {
         ;; Arrangement Studio shares the poly piano. Recording into the
         ;; legacy step column used to overwrite every chord but its last key.
         if s.get("session_mode",false) || s.get("studio",false) {
            def int bank=playing_clip(s,lane)
            if bank>=0 {
               def int index=_capture_event(s,lane,bank,pos&31,pitch,velocity)
               if index>=0 { recorded=[bank,index,pos&31,velocity] }
            }
         } else { _=capture(s,clip>0 ? (clip-1)*tl.STEPS+(pos&31) : pos,pitch,velocity) }
      }
   }
   if send && is_dict(s.get("output")) { _=midi.write_message(s["output"],midi.note_on(lane,pitch,velocity)) }
   held[key]=[lane,pitch,send,member,recorded,soundfont] s["note"]=pitch
   true
}

fn release_keys(dict s,int lane=-1) {
   ;; Clear pre-note expression as well as physically held keys. Pedal-held
   ;; SoundFont voices may outlive their key entries in the held dictionary.
   def list pending=s.get("sf_midi_pending",[])
   mut list keep=[]
   for row in pending {
      if lane>=0 && int(row[0])!=lane { keep=keep.append(row) }
   }
   s["sf_midi_pending"]=keep s["mpePending"]={}
   def int selected=lane<0 ? (1<<tl.TRACKS)-1 : (1<<lane)
   def int touched=int(s.get("sf_midi_lanes",0))
   mut int resets=touched&selected
   def dict held=s.get("held",{})
   for key in dict_keys(held) {
      def item=held.get(key)
      if !is_list(item) || (lane>=0 && int(item[0])!=lane) { continue }
      def int note_lane=int(item[0])
      def bool soundfont=bool(item.get(5,false))
      if soundfont { resets=resets|(1<<note_lane) }
      if !perform(s,key,0,0) && soundfont {
         ;; A full engine queue can reject a key-up. The deferred live
         ;; reset below guarantees it is silenced before another audition.
         _finish_recording(s,item)
         if item[2] && is_dict(s.get("output")) { _=midi.write_message(s["output"],midi.note_off(note_lane,item[1])) }
         held[key]=nil
      }
   }
   s["sf_midi_lanes"]=touched&~selected
   s["sf_midi_reset"]=int(s.get("sf_midi_reset",0))|resets
   _=_sf_flush_resets(s)
}

fn key_note(dict s,int offset,bool down) bool {
   perform(s,to_str(offset),(int(s["octave"])+1)*12+offset,down ? 100 : 0)
}

fn cell(dict s,int lane,int step,int note) bool {
   if lane<0 || lane>=tl.TRACKS || step<0 || step>=tl.STEPS || note<1 || note>127 { return false }
   def int clip=selected_clip(s,lane)
   def cells=s["doc"]["tracks"][lane]["patterns"][clip]
   _=select_track(s,lane)
   set_step(s,lane,clip,step,cells[step]==note ? 0 : note)
}
