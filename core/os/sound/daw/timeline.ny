;; Compile arrangement bars into absolute sample positions. Rounding happens
;; once per boundary so odd sample rates never accumulate step-length drift.
module core.os.sound.daw.timeline(PPQ,STEPS,BARS,PATTERNS,TRACKS,patches,block,paste,command,order,project,valid,compile_map,decode,encode,step_tick,note_events,valid_notes,set_notes,clip_block,clip_paste)
use core
use core.os.sound.daw.grid as grid
use core.str as str
use core.os.sound.daw.plugin.config as plugins
use core.os.sound.daw.modulation as modulator
use core.os.sound.daw.curves as curves
use core.os.sound.daw.rack as rack
use core.math.parse.data.json (json_encode,json_try_decode)
use core.tbuf (i64buf_store)

def int PPQ=960
def int STEPS=32
def int BARS=8
def int PATTERNS=4
def int TRACKS=6
def list patches=["Kit","Sub","Reese","Supersaw","Acid","Pad","FM pluck","Bell","Granular","Noise","String","Sample","Wavetable","SoundFont"]

fn step_tick(int i,f64 swing) int {
   i*240+((i&1)==1 ? int(swing*240.0+0.5) : 0)
}

fn _commands() list {
   mut out=[]
   for i in range(PATTERNS*STEPS) { out=out.append(0) }
   out
}

;; One instruction per step. High byte is opcode, low byte is argument.
;; 1 = velocity %, 2 = gate % of swung step, 3 = transpose biased by 48.
fn command(int op,int value) int {
   if op==0 && value==0 { return 0 }
   if op==1 && value>=0 && value<=100 { return 256+value }
   if op==2 && value>=1 && value<=200 { return 512+value }
   if op==3 && value>=-48 && value<=48 { return 768+value+48 }
   -1
}

fn _valid_command(any x) bool {
   if !is_int(x) { return false }
   def int code=int(x)
   code==0 || (code>=256 && code<=356) || (code>=513 && code<=712) || (code>=768 && code<=864)
}

;; Optional four-bank note lists are additive to the legacy grid. Each row
;; is [start step, MIDI pitch, length in steps, MIDI velocity]. Commands still
;; act exclusively on the legacy grid. An onset budget includes its note.
fn note_events(dict track,int clip) list {
   if clip<0 || clip>=PATTERNS { return [] }
   def banks=track.get("notes",[])
   if !is_list(banks) || banks.len!=PATTERNS { return [] }
   def rows=banks.get(clip,[])
   if !is_list(rows) { return [] }
   return rows
}

fn valid_notes(any events,any legacy=[]) bool {
   if !is_list(events) || events.len>512 || !is_list(legacy) ||
   (legacy.len!=0 && legacy.len!=STEPS) { return false }
   mut list counts=[]
   for i in range(STEPS) {
      def note=legacy.get(i,0)
      if !is_int(note) || note<0 || note>127 { return false }
      counts=counts.append(note>0 ? 1 : 0)
   }
   for row in events {
      if !is_list(row) || row.len!=4 { return false }
      for value in row { if !is_int(value) { return false } }
      def int at=int(row.get(0,-1)),pitch=int(row.get(1,0)),length=int(row.get(2,0)),velocity=int(row.get(3,0))
      if at<0 || at>=STEPS || pitch<1 || pitch>127 || length<1 || length>STEPS-at ||
      velocity<1 || velocity>127 { return false }
      def int count=int(counts.get(at,0))+1
      if count>16 { return false }
      counts[at]=count
   }
   true
}

fn _copy_notes(list events) list {
   mut list copy=[]
   for row in events { copy=copy.append([int(row[0]),int(row[1]),int(row[2]),int(row[3])]) }
   copy
}

fn _assign_notes(dict track,int clip,list events) {
   if !track.contains("notes") && events.len==0 { return }
   mut list banks=[]
   for i in range(PATTERNS) { banks=banks.append(i==clip ? _copy_notes(events) : note_events(track,i)) }
   track["notes"]=banks
}

fn set_notes(dict track,int clip,list events) bool {
   if clip<0 || clip>=PATTERNS { return false }
   def banks=track.get("patterns",[])
   if !is_list(banks) || banks.len!=PATTERNS || !valid_notes(events,banks.get(clip,[])) { return false }
   _assign_notes(track,clip,events)
   true
}

fn block(dict track,int clip,int first,int count) list {
   if clip<0 || clip>=PATTERNS || first<0 || first>=STEPS || count<1 || count>STEPS-first { return [] }
   def notes=track["patterns"][clip]
   def base=clip*STEPS+first
   [slice(notes,first,first+count),slice(track["commands"],base,base+count)]
}

fn _valid_block(int clip,int first,list data) bool {
   if clip<0 || clip>=PATTERNS || first<0 || first>=STEPS || data.len!=2 || !is_list(data[0]) || !is_list(data[1]) { return false }
   def count=data[0].len
   if count==0 || count>STEPS-first || data[1].len!=count { return false }
   for n in data[0] { if !is_int(n) || n<0 || n>127 { return false } }
   for cmd in data[1] { if !_valid_command(cmd) { return false } }
   true
}

fn _write_block(dict track,int clip,int first,list data) {
   def int count=data[0].len
   def notes=track["patterns"][clip]
   def commands=track["commands"]
   for i in range(count) {
      notes[first+i]=data[0][i]
      commands[clip*STEPS+first+i]=data[1][i]
   }
}

fn paste(dict track,int clip,int first,list data) bool {
   "Legacy grid/command block only. Explicit notes remain at their original positions."
   if !_valid_block(clip,first,data) { return false }
   def list notes=slice(track["patterns"][clip],0,STEPS)
   for i in range(data[0].len) { notes[first+i]=data[0][i] }
   if !valid_notes(note_events(track,clip),notes) { return false }
   _write_block(track,clip,first,data)
   true
}

fn clip_block(dict track,int clip) list {
   "An independent complete clip, including explicit polyphonic notes."
   def list data=block(track,clip,0,STEPS)
   if data.len!=2 { return [] }
   [data[0],data[1],_copy_notes(note_events(track,clip))]
}

fn clip_paste(dict track,int clip,list data) bool {
   "Replace the complete clip after validating its combined onset budget."
   if data.len!=3 || !is_list(data[0]) || data[0].len!=STEPS || !is_list(data[2]) { return false }
   def list legacy=[data[0],data[1]]
   if !_valid_block(clip,0,legacy) || !valid_notes(data[2],data[0]) { return false }
   _write_block(track,clip,0,legacy)
   _assign_notes(track,clip,data[2])
   true
}

fn _track(str name,int patch,f64 gain,f64 pan,list notes) dict {
   mut patterns=[]
   for clip in range(PATTERNS) {
      mut cells=[]
      for i in range(STEPS) {
         mut note=int(notes.get(i,0))
         if clip==1 && note>0 && patch!=0 { note+=5 }
         if notes.len>0 && clip==1 && patch==0 && i==15 { note=38 }
         if clip>=2 { note=0 }
         cells=cells.append(note)
      }
      patterns=patterns.append(cells)
   }
   {"rack":[],"voice_rack":[],"send_rack":[],"group":0,"phase":false,"pre":false,"depth":0.0,"modulation":0,"ratio":2.0,"warp":0.0,
      "routes":[],"envelope":[],"mod_steps":modulator.default_steps(),"name":name,"patch":patch,"gain":gain,"pan":pan,"pan_depth":0.0,"pan_hz":0.35,"mute":false,"solo":false,
      "tone":0.65,"send":0.1,"drive":0.1,"width":0.65,"unison":patch==3 ? 5 : (patch==2 ? 2 : 1),
      "detune":0.012,"attack":patch==5 ? 0.1 : 0.002,"decay":0.11,"sustain":patch==5 ? 0.72 : 0.32,
      "release":0.12,"gain_curve":[],"warp_markers":[],"sample":"","zones":[],"root":60,"one_shot":false,"stretch":1.0,"choke":0,"sends":[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0],"reverse":false,"start":0.0,"end":1.0,"patterns":patterns,"commands":_commands(),"soundfont":"","sf_bank":0,"sf_program":0}
}

fn project(bool demo=false) dict {
   def tracks=[
      _track("Drums",0,0.68,0.0,demo ? [36,0,42,0,38,0,42,36,36,0,42,0,38,42,42,0] : []),
      _track("Bass",1,0.6,0.0,demo ? [33,0,0,33,0,40,0,0,36,0,0,33,0,0,40,0] : []),
      _track("Keys",6,0.37,-0.27,demo ? [69,0,76,0,0,72,0,0,67,0,0,64,0,72,0,0] : []),
      _track("Air",7,0.26,0.32,demo ? [0,0,0,0,0,0,0,81,0,0,0,0,0,0,76,0] : []),
      _track("Pad",5,0.26,0.04,demo ? [57,0,0,0,0,0,0,0,60] : []),
      _track("Texture",9,0.17,0.52,demo ? [0,0,0,0,0,0,42,0,0,0,0,0,0,0,42] : [])]
   {"format":"nydaw-1","macros":modulator.default_macros(),"midi":{"input":"","output":"","mpe_zone":0,"mpe_members":15,"mpe_range":48},"markers":demo ? ["",""] : [""],"buses":[[],[],[],[]],"delay_ms":314.0,"feedback":0.39,"master":0.82,"swing":demo ? 0.09 : 0.0,"tracks":tracks,"bars":demo ? [[0,116,4,4],[1,116,4,4]] : [[0,120,4,4]]}
}

fn _between(any x,f64 lo,f64 hi) bool {
   (is_float(x) || is_int(x)) && float(x)>=lo && float(x)<=hi
}

fn _optional_synth_range(dict t,str field,f64 lo,f64 hi) bool {
   if !t.contains(field) { return true }
   def value=t.get(field,nil)
   !is_nil(value) && !is_bool(value) && _between(value,lo,hi)
}

;; Sends 0..5 feed a track before its inserts, 6..7 feed group buses.
;; Stable Kahn ordering. Audio cycles are allowed only inside feedback FX.
fn order(list tracks) list {
   mut deps=[0,0,0,0,0,0]
   for i in range(TRACKS) {
      def levels=tracks[i].get("sends")
      if !is_list(levels) || levels.len!=8 { return [] }
      for j in range(8) {
         if !_between(levels[j],0.0,1.0) { return [] }
         if j<TRACKS && levels[j]>0.0 { deps[j]=int(deps[j]) | (1<<i) }
      }
   }
   mut result=[]
   mut mask=63
   while mask>0 {
      mut i=0
      while i<TRACKS && ((mask & (1<<i))==0 || (int(deps[i]) & mask)!=0) { i+=1 }
      if i>=TRACKS { return [] }
      result=result.append(i)
      mask=mask^(1<<i)
   }
   result
}

fn _valid_insert(any effect) bool {
   if !is_dict(effect) { return false }
   def file=effect.get("file")
   def id=effect.get("id")
   def state=effect.get("state","")
   def track=effect.get("track",-1)
   if !is_str(file) || !is_str(id) || !is_str(state) ||
   file.len==0 || file.len>4096 || id.len==0 || id.len>512 || state.len>4096 ||
   !is_int(track) || track< -1 || track>=TRACKS { return false }
   if endswith(file,".clap") { return true }
   endswith(file,".vst3") && id.len==32 && track== -1
}

fn _valid_session(any state) bool {
   if !is_dict(state) || !_between(state.get("bpm"),40.0,260.0) ||
   !is_bool(state.get("started")) { return false }
   def selected=state.get("selected")
   def clips=state.get("clips")
   if !is_list(selected) || selected.len!=TRACKS || !is_list(clips) || clips.len!=TRACKS { return false }
   for i in range(TRACKS) {
      def a=selected.get(i),b=clips.get(i)
      if !is_int(a) || a<0 || a>=PATTERNS || !is_int(b) || b< -1 || b>=PATTERNS { return false }
   }
   true
}

fn _valid_soundfont(dict t) bool {
   ;; Missing assets remain representable on disk so a song can be opened
   ;; and repaired on a host without the bank or optional native library.
   def file=t.get("soundfont","")
   def bank=t.get("sf_bank",0)
   def program=t.get("sf_program",0)
   if !is_str(file) || file.len>4096 || !is_int(bank) || bank<0 || bank>16383 ||
   !is_int(program) || program<0 || program>127 { return false }
   for i in range(file.len) { if load8(file,i)==0 { return false } }
   if file!="" {
      def str lower=str.lower(file)
      if !endswith(lower,".sf2") && !endswith(lower,".sf3") { return false }
   }
   if t.get("patch",0)==13 && file=="" { return false }
   true
}

fn valid(any doc) bool {
   if !is_dict(doc) || doc.get("format")!="nydaw-1" || !_between(doc.get("master"),0.0,1.0) ||
   !_between(doc.get("delay_ms"),1.0,1000.0) || !_between(doc.get("feedback"),0.0,0.96) ||
   !_between(doc.get("swing"),0.0,0.48) { return false }
   if doc.contains("master_insert") && !_valid_insert(doc.get("master_insert")) { return false }
   if doc.contains("plugin_rack") && !plugins.valid(doc.get("plugin_rack")) { return false }
   if doc.contains("session") && !_valid_session(doc.get("session")) { return false }
   def bars=doc.get("bars")
   def tracks=doc.get("tracks")
   if !is_list(bars) || bars.len<1 || bars.len>BARS || !is_list(tracks) || tracks.len!=TRACKS { return false }
   if !modulator.valid_macros(doc.get("macros",modulator.default_macros())) { return false }
   def devices=doc.get("midi")
   if !is_dict(devices) { return false }
   for key in ["input","output"] {
      def port=devices.get(key,nil)
      if !is_str(port) || port.len>512 { return false }
   }
   def zone=devices.get("mpe_zone",0)
   def members=devices.get("mpe_members",15)
   def range_semitones=devices.get("mpe_range",48)
   if !is_int(zone) || zone<0 || zone>2 || !is_int(members) || members<1 || members>15 ||
   !is_int(range_semitones) || range_semitones<1 || range_semitones>96 { return false }
   def markers=doc.get("markers")
   if is_list(markers) {
      if markers.len!=bars.len { return false }
      for label in markers { if !is_str(label) || label.len>80 { return false } }
   } elif doc.contains("markers") { return false }
   def buses=doc.get("buses")
   if !is_list(buses) || buses.len!=4 { return false }
   for bus in buses { if !rack.valid(bus) { return false } }
   for b in bars {
      if !is_list(b) || b.len!=4 || !is_int(b[0]) || b[0]<0 || b[0]>=PATTERNS ||
      !_between(b[1],40.0,260.0) || !is_int(b[2]) || b[2]<1 || b[2]>8 || !is_int(b[3]) || (b[3]!=4 && b[3]!=8) { return false }
   }
   for t in tracks {
      if !is_dict(t) || !is_str(t.get("name")) || !is_str(t.get("sample")) || !is_int(t.get("patch")) ||
      !is_bool(t.get("mute")) || !is_bool(t.get("solo")) || !is_bool(t.get("reverse")) ||
      t["patch"]<0 || t["patch"]>=patches.len || !is_int(t.get("unison")) || t["unison"]<1 || t["unison"]>8 ||
      !_between(t.get("pan"),-1.0,1.0) || !_between(t.get("detune"),0.0,0.05) { return false }
      ;; These optional controls are dormant on non-oscillator patches.
      ;; Absence is the legacy sound; explicit values must still validate
      ;; so changing a patch cannot activate malformed saved settings.
      if t.contains("grid") && !grid.valid(t["grid"]) { return false }
      for field in ["osc_wave","layer_wave","layer_mode","sample_loop"] {
         if !t.contains(field) { continue }
         def value=t.get(field,nil)
         def int limit=field=="osc_wave" || field=="layer_wave" ? 4 : 2
         if is_nil(value) || is_bool(value) || !is_int(value) || value<0 || value>limit { return false }
      }
      if !_optional_synth_range(t,"layer_tune",-36.0,36.0) ||
      !_optional_synth_range(t,"layer_mix",0.0,1.0) ||
      !_optional_synth_range(t,"grain_ms",8.0,240.0) ||
      !_optional_synth_range(t,"grain_scan",0.0,2.0) { return false }
      if !_optional_synth_range(t,"pulse_width",0.05,0.95) { return false }
      for field in ["sub","phase_spread","filter_resonance"] {
         if !_optional_synth_range(t,field,0.0,1.0) { return false }
      }
      if !_valid_soundfont(t) { return false }
      if !rack.valid(t.get("voice_rack"),true) || !rack.valid(t.get("send_rack")) || !rack.valid(t.get("rack")) || !is_bool(t.get("phase")) || !is_bool(t.get("pre")) ||
      !is_int(t.get("group")) || !_between(t["group"],0.0,2.0) ||
      !is_int(t.get("modulation")) || !_between(t["modulation"],0.0,4.0) || !_between(t.get("ratio"),0.25,8.0) { return false }
      for key in ["warp","depth","gain","drive","tone","width","send","attack","decay","sustain","release","start","end"] {
         if !_between(t.get(key),0.0,1.0) { return false }
      }
      if !_between(t.get("pan_depth"),0.0,1.0) || !_between(t.get("pan_hz"),0.05,16.0) { return false }
      if !is_bool(t.get("one_shot",false)) || !_between(t.get("stretch"),0.25,4.0) || !is_int(t.get("choke")) || !_between(t["choke"],0.0,8.0) ||
      !is_int(t.get("root")) || !_between(t["root"],1.0,127.0) { return false }
      if !curves.valid(t.get("gain_curve",[]),false) || !curves.valid(t.get("warp_markers",[]),true) { return false }
      if !modulator.valid(t) { return false }
      def zones=t.get("zones")
      if !is_list(zones) || zones.len>4 { return false }
      mut keys=[int(t["root"])]
      for z in zones {
         if !is_dict(z) || !is_str(z.get("sample")) || z["sample"]=="" || !is_int(z.get("root")) ||
         !_between(z["root"],1.0,127.0) || keys.contains(int(z["root"])) { return false }
         keys=keys.append(int(z["root"]))
      }
      if float(t["start"])>=float(t["end"]) || !is_list(t.get("patterns")) || t["patterns"].len!=PATTERNS { return false }
      if !is_list(t.get("commands")) || t["commands"].len!=PATTERNS*STEPS { return false }
      for cmd in t["commands"] { if !_valid_command(cmd) { return false } }
      for cells in t["patterns"] {
         if !is_list(cells) || cells.len!=STEPS { return false }
         for note in cells { if !is_int(note) || note<0 || note>127 { return false } }
      }
      if t.contains("notes") {
         def banks=t.get("notes")
         if !is_list(banks) || banks.len!=PATTERNS { return false }
         for clip in range(PATTERNS) {
            if !valid_notes(banks.get(clip),t["patterns"][clip]) { return false }
         }
      }
   }
   order(tracks).len==TRACKS
}

fn compile_map(ptr out,int rate,list bars,f64 swing) int {
   "Each triple holds absolute frame, pattern cell and PPQ tick. Last entry is a sentinel."
   if !out || rate<1 || bars.len<1 || bars.len>BARS { return 0 }
   mut frame=0.0
   mut tick,n=0,0
   for bar in bars {
      def count=int(bar[2])*16/int(bar[3])
      def frames=float(rate)*60.0/(float(bar[1])*960.0)
      mut i=0
      while i<count {
         def local=step_tick(i,swing)
         i64buf_store(out,n*3,int(frame+float(local)*frames+0.5))
         i64buf_store(out,n*3+1,int(bar[0])*STEPS+i)
         i64buf_store(out,n*3+2,tick+local)
         n+=1 i+=1
      }
      tick+=count*240
      frame+=float(count*240)*frames
   }
   i64buf_store(out,n*3,int(frame+0.5))
   i64buf_store(out,n*3+1,-1)
   i64buf_store(out,n*3+2,tick)
   n
}

fn _default_synth_field(dict t,str field,any value) bool {
   if field=="grid" { return t.contains(field) && t[field].len==0 }
   t.contains(field) && float(t.get(field))==float(value)
}

fn encode(dict doc) str {
   if !valid(doc) { return "" }
   ;; Keep the old nydaw-1 representation byte-compatible when all new
   ;; controls are at their defaults. Explicit non-default settings remain
   ;; optional track fields; decoding never inserts defaults into old songs.
   ;; Canonicalize a copy, never mutate the editing model while saving.
   def list fields=["osc_wave","pulse_width","sub","phase_spread","filter_resonance","layer_wave","layer_mix","layer_tune","layer_mode","grain_ms","grain_scan","sample_loop","grid"]
   def list defaults=[0,0.5,0.0,0.0,0.0,0,0.0,0.0,0,64.0,0.45,0,[]]
   mut bool sparse=false
   for t in doc["tracks"] {
      for i in range(fields.len) {
         if _default_synth_field(t,fields[i],defaults[i]) { sparse=true }
      }
   }
   if !sparse { return json_encode(doc) }
   mut list tracks=[]
   for t in doc["tracks"] {
      def copy=dict_clone(t)
      for i in range(fields.len) {
         if _default_synth_field(t,fields[i],defaults[i]) { _=copy.delete(fields[i]) }
      }
      tracks=tracks.append(copy)
   }
   def out=dict_clone(doc)
   out["tracks"]=tracks
   json_encode(out)
}

fn decode(str text) dict {
   if text.len>1048576 { return {} }
   def r=json_try_decode(text)
   def doc=r.get("value",nil)
   if !r.get("ok",false) || !is_dict(doc) { return {} }
   if !doc.contains("macros") { doc["macros"]=modulator.default_macros() }
   if !doc.contains("midi") { doc["midi"]={"input":"","output":"","mpe_zone":0,"mpe_members":15,"mpe_range":48} }
   elif is_dict(doc["midi"]) {
      def midi=doc["midi"]
      if !midi.contains("mpe_zone") { midi["mpe_zone"]=0 }
      if !midi.contains("mpe_members") { midi["mpe_members"]=15 }
      if !midi.contains("mpe_range") { midi["mpe_range"]=48 }
   }
   if !doc.contains("markers") && is_list(doc.get("bars")) {
      mut labels=[]
      for bar in doc["bars"] { labels=labels.append("") }
      doc["markers"]=labels
   }
   if !doc.contains("delay_ms") { doc["delay_ms"]=314.0 }
   if !doc.contains("feedback") { doc["feedback"]=0.39 }
   if !doc.contains("buses") && is_list(doc.get("tracks")) {
      doc["buses"]=[[],[],[],[]]
      for t in doc["tracks"] {
         if !is_dict(t) { return {} }
         t["rack"]=[] t["group"]=0 t["phase"]=false t["pre"]=false
         t["modulation"]=0 t["ratio"]=2.0 t["depth"]=0.0 t["warp"]=0.0
      }
   }
   if is_list(doc.get("tracks")) {
      for t in doc["tracks"] {
         if !is_dict(t) { return {} }
         if !t.contains("sends") { t["sends"]=[0.0,0.0,0.0,0.0,0.0,0.0,0.0,0.0] }
         if !t.contains("commands") { t["commands"]=_commands() }
         if !t.contains("pan_depth") { t["pan_depth"]=0.0 }
         if !t.contains("pan_hz") { t["pan_hz"]=0.35 }
         if !t.contains("zones") { t["zones"]=[] }
         if !t.contains("root") { t["root"]=60 }
         if !t.contains("choke") { t["choke"]=0 }
         if !t.contains("gain_curve") { t["gain_curve"]=[] }
         if !t.contains("warp_markers") { t["warp_markers"]=[] }
         if !t.contains("routes") { t["routes"]=[] }
         if !t.contains("mod_steps") { t["mod_steps"]=modulator.default_steps() }
         if !t.contains("envelope") { t["envelope"]=[] }
         if !t.contains("one_shot") { t["one_shot"]=false }
         if !t.contains("stretch") { t["stretch"]=1.0 }
         if !t.contains("voice_rack") { t["voice_rack"]=[] }
         if !t.contains("send_rack") { t["send_rack"]=[] }
         if !t.contains("soundfont") { t["soundfont"]="" }
         if !t.contains("sf_bank") { t["sf_bank"]=0 }
         if !t.contains("sf_program") { t["sf_program"]=0 }
      }
   }
   valid(doc) ? doc : {}
}
