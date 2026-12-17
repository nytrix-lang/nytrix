;; Persistent song data stays separate from window state and driver handles.
module core.os.ui.render.viewer.daw.session(create,close,load,save,export_mix,drop,edit,history,playback,launch,scene,jump,perform,release_keys,panic_midi,capture,key_note,flush,update,select_bar,cell,changed)
use core
use core.str as str
use core.os (file_read,file_write,file_exists,file_remove,ticks)
use core.os.fs as fs
use core.os.path as path
use core.os.sound.res as res
use core.os.sound.midi as midi
use core.os.sound.daw.engine as engine
use core.os.sound.daw.device as device
use core.os.sound.daw.timeline as tl

fn create(str file="Untitled.nydaw") dict {
   def song=tl.project()
   def encoded=tl.encode(song)
   {"doc":song,"file":file,"last":encoded,"saved":encoded,"undo":[],"redo":[],"dirty":false,
      "sync":false,"playing":false,"driver":{},"bar":0,"page":0,"track":0,"octave":4,"note":60,
      "held":{},"arm":-1,"message":"Drop a sample onto a track or open a .nydaw project","bindings":{},"parameter":0,"learn":false,"clock":false,"clockBpm":0,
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

fn flush(dict s,bool dragging=false) {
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
   def d=device.open(_live_song(s))
   if !device.healthy(d) { s["message"]="Check the audio device and sample paths. WAV export works offline." return false }
   s["driver"]=d s["engine"]=d.get("engine") s["sync"]=true
   if is_dict(s.get("output")) { _=engine.midi_output(s["engine"],true) }
   s["message"]="Output   "+d.get("name")+"    48 kHz"
   true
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

fn perform(dict s,str key,int pitch,int velocity,bool send=true) bool {
   def held=s.get("held")
   def item=held.get(key,nil)
   if velocity==0 {
      if !is_list(item) || !engine.note(s.get("engine"),item[0],item[1],0) { return false }
      if item[2] && is_dict(s.get("output")) { _=midi.write_message(s["output"],midi.note_off(item[0],item[1])) }
      held[key]=nil
      return true
   }
   if is_list(item) { return true }
   if pitch<1 || pitch>127 || velocity<0 || velocity>127 || !_open(s) { return false }
   def arm=int(s.get("arm",-1))
   def lane=arm>=0 ? arm : int(s["track"])
   if !engine.note(s.get("engine"),lane,pitch,velocity) { return false }
   if arm>=0 && s["playing"] {
      def pos=engine.play_cell(s["engine"])
      def clip=engine.clip_state(s["engine"],lane)&255
      if pos>=0 { _=capture(s,clip>0 ? (clip-1)*tl.STEPS+(pos&31) : pos,pitch,velocity) }
   }
   if send && is_dict(s.get("output")) { _=midi.write_message(s["output"],midi.note_on(lane,pitch,velocity)) }
   held[key]=[lane,pitch,send] s["note"]=pitch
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
