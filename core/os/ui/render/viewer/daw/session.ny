;; Persistent song data stays separate from window state and driver handles.
module core.os.ui.render.viewer.daw.session(create,close,load,save,export_mix,drop,edit,history,playback,launch,scene,jump,perform,release_keys,panic_midi,route_ump,reset_ump,capture,key_note,flush,set_insert_parameter,set_effect_track,save_insert,insert_slots,read_insert_parameters,open_insert_editor,edit_insert_automation,saved_slots,load_rack,enable_saved_insert,remember_insert,forget_insert,update,select_bar,cell,changed)
use core
use core.str as str
use core.math.parse.data.json (json_try_decode)
use core.os (file_read,file_write,file_exists,file_remove,ticks,getcwd)
use core.os.fs as fs
use core.os.path as path
use core.os.sound.res as res
use core.os.sound.midi as midi
use core.os.sound.daw.engine as engine
use core.os.sound.daw.plugin.config as plugin_config
use core.os.sound.daw.device as device
use core.os.sound.daw.timeline as tl
use core.os.ui.render.viewer.daw.native_editor as native

fn create(str file="Untitled.nydaw",bool demo=false) dict {
   def song=tl.project(demo)
   def encoded=tl.encode(song)
   {"doc":song,"file":file,"last":encoded,"saved":encoded,"undo":[],"redo":[],"dirty":false,
      "sync":false,"playing":false,"driver":{},"bar":0,"page":0,"track":0,"octave":4,"note":60,
      "held":{},"arm":-1,"message":"Click a step or drop a sample","bindings":{},"parameter":0,"learn":false,"clock":false,"clockBpm":0,
      "format":0,"tail":1000,"normalize":false,"dither":false,"stems":false,"rate":1,
      "tab":0,"engine":0,"length":0,"loaded":false,"preview":false}
}

fn panic_midi(dict s) {
   if is_dict(s.get("output")) {
      for lane in range(tl.TRACKS) { _=midi.write_message(s["output"],midi.control_change(lane,123,0)) }
   }
}

fn close(dict s) {
   panic_midi(s)
   s["arm"]= -1
   release_keys(s)
   for port in ["input","output"] {
      if is_dict(s.get(port)) { _=midi.close_stream(s.get(port)) }
      s[port]=0 s[port+"Index"]=0
   }
   s["clockBpm"]=0 s["beatTime"]=0
   _close_audio(s)
}

fn _close_audio(dict s) {
   native.close(s.get("insert_editor",{}))
   s["insert_editor"]={} s["insert_parameters"]=[] s["insert_parameter_index"]=-1
   device.close(s.get("driver",{}))
   s["driver"]={} s["engine"]=0 s["playing"]=false s["held"]={}
}

fn changed(dict s) bool { s.get("dirty",false) || s.get("last")!=s.get("saved") }

fn select_bar(dict s,int index) {
   def bars=s.get("doc").get("bars")
   s["bar"]=index>=0 && index<bars.len ? index : 0
   s["page"]=0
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

fn _live_song(dict s) dict {
   def bpm=int(s.get("clockBpm",0))
   if !s.get("clock",false) || bpm==0 { return s.get("doc") }
   def song=tl.decode(tl.encode(s.get("doc")))
   if song.len>0 { for bar in song["bars"] { bar[1]=bpm } }
   song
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
   if s.get("engine") && !device.healthy(s["driver"]) {
      close(s)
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
   if s.get("sync") && s.get("engine") && !dragging {
      def n=engine.submit(s.get("engine"),_live_song(s))
      if n==0 { return }
      if n>0 { s["length"]=n }
      else { s["message"]="Could not compile this edit. Check the sample paths." }
      s["sync"]=false
   }
}

fn history(dict s,bool redo) bool {
   flush(s)
   def from=redo ? "redo" : "undo"
   def items=s.get(from)
   if items.len==0 { return false }
   def text=items[items.len-1]
   def doc=tl.decode(text)
   if doc.len==0 { return false }
   _push(s,redo ? "undo" : "redo",s.get("last"))
   s[from]=slice(items,0,items.len-1)
   s["doc"]=doc s["last"]=text s["sync"]=true
   select_bar(s,s["bar"])
   s["message"]=redo ? "Redone" : "Undone"
   true
}

fn load(dict s,str file) bool {
   if changed(s) { s["message"]="Save the current song before opening another." return false }
   def data=file_read(file)
   if is_err(data) { s["message"]="Could not open "+path.basename(file) return false }
   def doc=tl.decode(unwrap(data))
   if doc.len==0 { s["message"]="Invalid .nydaw project" return false }
   close(s)
   for field in ["insert_file","insert_id","insert_state","insert_param_id","insert_param_value","insert_save_path"] {
      s[field]=""
   }
   s["insert_track"]= -1
   s["insert_rack"]=[] s["insert_slot"]=0
   s["doc"]=doc s["file"]=file s["loaded"]=true
   s["undo"]=[] s["redo"]=[] s["last"]=tl.encode(doc) s["saved"]=s["last"]
   s["message"]="Opened "+path.basename(file)
   select_bar(s,0)
   true
}

fn save(dict s) bool {
   flush(s)
   def file=s.get("file")
   if s.get("dirty") || (!s.get("loaded") && file_exists(file)) {
      s["message"]="Cannot save over an unopened project."
      return false
   }
   def temp=file+"."+to_str(ticks())+".tmp"
   if is_err(file_write(temp,s.get("last"))) || is_err(fs.rename(temp,file)) {
      _=file_remove(temp)
      s["message"]="Could not save "+file
      return false
   }
   s["saved"]=s["last"] s["loaded"]=true s["message"]="Saved "+file
   true
}

fn export_mix(dict s) bool {
   def stem=path.splitext(s.get("file"))[0]
   def suffix=[".wav",".flac",".ogg"][int(s["format"])]
   def rate=[44100,48000,96000][int(s["rate"])]
   mut file=stem+suffix
   def split=s["stems"]
   if file_exists(file) || (split && file_exists(stem+"-1"+suffix)) { file=stem+"-"+to_str(ticks())+suffix }
   def ok=split ? device.write_stems(s["doc"],file,rate,s["tail"],s["normalize"],s["dither"]) :
   device.write_mix(s["doc"],file,rate,s["tail"],s["normalize"],s["dither"])
   s["message"]=ok ? (split ? "Exported six stems for "+stem : "Exported "+file) : "Export failed. Check output files and codecs."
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
   if ext!=".wav" && ext!=".ogg" && ext!=".flac" && ext!=".mp3" && ext!=".aiff" && ext!=".opus" {
      s["message"]="Use WAV, FLAC, OGG, MP3, Opus or AIFF audio."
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
      track["zones"]=track["zones"].append({"root":root,"sample":file})
      track["patch"]=11
      s["message"]="Zone added at MIDI "+to_str(root)
      edit(s)
      return true
   }
   track["sample"]=file track["patch"]=11 track["one_shot"]=true track["reverse"]=false
   track["start"]=0.0 track["end"]=1.0
   s["track"]=index
   s["message"]="Loaded "+path.basename(file)
   edit(s)
   true
}

fn _open(dict s) bool {
   if s.get("engine") { return true }
   def list slots=insert_slots(s)
   def d=device.open(_live_song(s),48000,plugins=slots)
   if !device.healthy(d) {
      s["message"]=slots.len==0 ? "Check the audio device and sample paths. WAV export works offline." : "Check the audio device and selected plug-in."
      return false
   }
   s["insert_failed"]=false
   s["driver"]=d s["engine"]=d.get("engine") s["sync"]=true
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
   s["message"]=ok ? "Saved plug-in state" : "Choose a new file and a CLAP effect that supports state."
   ok
}

fn _configure_rack(dict s,list entries,str folder) bool {
   if entries.len==0 || !plugin_config.valid(entries) { return false }
   mut rack=[]
   for entry in entries {
      def copy=dict_clone(entry)
      def str file=copy["file"]
      def str state=copy.get("state","")
      copy["file"]=path.normalize(path.is_abs(file) ? file : path.join(folder,file))
      copy["state"]=state=="" || path.is_abs(state) ? state : path.normalize(path.join(folder,state))
      rack=rack.append(copy)
   }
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
   def list slots=insert_slots(s)
   if slots.len==0 { return false }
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

fn playback(dict s,int action) bool {
   if action==engine.STOP && !s.get("engine") { return true }
   if action==engine.STOP || action==engine.RESTART { release_keys(s) }
   if !_open(s) || !engine.command(s.get("engine"),action) { return false }
   s["playing"]=action==engine.PLAY || action==engine.RESTART
   if action==engine.STOP { s["held"]={} }
   true
}

fn launch(dict s,int track,int pattern) bool {
   if !_open(s) || !engine.launch(s["engine"],track,pattern) { return false }
   s["playing"]=true
   s["message"]="Queued for the next bar"
   true
}

fn scene(dict s,int pattern) bool {
   if !_open(s) || !engine.launch_scene(s["engine"],pattern) { return false }
   s["playing"]=true
   s["message"]=pattern<0 ? "Returning to the song at the next bar" : "Scene queued for the next bar"
   true
}

fn jump(dict s,int bar) bool {
   if bar<0 || bar>=s["doc"]["bars"].len || !_open(s) || !engine.jump(s["engine"],bar) { return false }
   select_bar(s,bar)
   s["playing"]=true
   true
}

fn capture(dict s,int position,int pitch,int velocity) bool {
   "Record note-on to the armed lane at the sounding pattern cell."
   def lane=int(s.get("arm",-1))
   if lane<0 || lane>=tl.TRACKS || position<0 || position>=tl.STEPS*tl.PATTERNS ||
   pitch<1 || pitch>127 || velocity<1 || velocity>127 { return false }
   def track=s["doc"]["tracks"][lane]
   def clip=position>>5
   track["patterns"][clip][position&31]=pitch
   def amount=int(float(velocity)*100.0/127.0+0.5)
   track["commands"][position]=tl.command(1,amount<1 ? 1 : amount)
   edit(s)
   true
}

fn perform(dict s,str key,int pitch,int velocity,bool send=true,int member=-1) bool {
   def held=s.get("held")
   def item=held.get(key,nil)
   if velocity==0 {
      if !is_list(item) { return false }
      def int channel=int(item.get(3,-1))
      def sent=channel>=0 ? engine.mpe_note(s.get("engine"),item[0],channel,item[1],0) : engine.note(s.get("engine"),item[0],item[1],0)
      if !sent { return false }
      if item[2] && is_dict(s.get("output")) { _=midi.write_message(s["output"],midi.note_off(item[0],item[1])) }
      held[key]=nil
      return true
   }
   if is_list(item) { return true }
   if pitch<1 || pitch>127 || velocity<0 || velocity>127 || !_open(s) { return false }
   def arm=int(s.get("arm",-1))
   def lane=arm>=0 ? arm : int(s["track"])
   if member>=0 {
      def pending=s.get("mpePending",{})
      def queued=pending.get(member)
      if is_dict(queued) {
         for control in dict_keys(queued) {
            if !engine.mpe_expression(s["engine"],member,int(control),int(queued[control]),int(s["doc"]["midi"].get("mpe_range",48))) { return false }
         }
         pending[member]=nil
      }
   }
   def sent=member>=0 ? engine.mpe_note(s.get("engine"),lane,member,pitch,velocity) : engine.note(s.get("engine"),lane,pitch,velocity)
   if !sent { return false }
   if arm>=0 && s["playing"] {
      def pos=engine.play_cell(s["engine"])
      def clip=engine.clip_state(s["engine"],lane)&255
      if pos>=0 { _=capture(s,clip>0 ? (clip-1)*tl.STEPS+(pos&31) : pos,pitch,velocity) }
   }
   if send && is_dict(s.get("output")) { _=midi.write_message(s["output"],midi.note_on(lane,pitch,velocity)) }
   held[key]=[lane,pitch,send,member] s["note"]=pitch
   true
}

fn release_keys(dict s) {
   for key in dict_keys(s["held"]) {
      if is_list(s["held"].get(key)) { _=perform(s,key,0,0) }
   }
}

fn key_note(dict s,int offset,bool down) bool {
   perform(s,to_str(offset),(int(s["octave"])+1)*12+offset,down ? 100 : 0)
}

fn cell(dict s,int lane,int step,int note) bool {
   if lane<0 || lane>=tl.TRACKS || step<0 || step>=tl.STEPS || note<1 || note>127 { return false }
   def song=s.get("doc")
   def pattern=int(song.get("bars")[int(s["bar"])][0])
   def cells=song.get("tracks")[lane].get("patterns")[pattern]
   cells[step]=cells[step]==note ? 0 : note
   s["track"]=lane
   edit(s)
   true
}
