;; Instrument snapshots are independent of a song. Only the sound-producing
;; settings travel: arrangement, channel mixer and external plug-in state
;; stay in the destination project. User revisions are immutable files.
module core.os.render.viewer.apps.daw.presets(library,refresh,factory,capture,valid,save,revisions,load,apply,compare,draw,retention)
use core
use core.str as str
use core.tbuf (i64buf_load)
use core.os (getcwd,pid,uid,ticks,file_remove)
use core.os.path as path
use core.os.fs as fs
use core.os.sys as sys
use core.math.hash as digest
use core.math.parse.data.json (json_encode,json_try_decode_bounded)
use core.os.sound.daw.timeline as tl
use core.os.sound.res as res
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.interface.toolkit.gui as gui

def int retention=16
def int _max_names=128
def int _max_payload=65536
def int _max_record=140000
def int _max_revision=999999999
def list _fields=["patch","tone","drive","width","unison","detune","attack","decay","sustain","release",
   "modulation","ratio","depth","warp","routes","mod_steps","envelope","pan_depth","pan_hz",
   "rack","voice_rack","send_rack","sample","zones","root","one_shot","stretch","reverse","start","end","warp_markers",
   "soundfont","sf_bank","sf_program","osc_wave","pulse_width","sub","phase_spread","filter_resonance","layer_wave","layer_mix","layer_tune","layer_mode","grain_ms","grain_scan","sample_loop","grid"]
def list _optional_fields=["soundfont","sf_bank","sf_program","osc_wave","pulse_width","sub","phase_spread","filter_resonance","layer_wave","layer_mix","layer_tune","layer_mode","grain_ms","grain_scan","sample_loop","grid"]
def dict _defaults={"soundfont":"","sf_bank":0,"sf_program":0,"osc_wave":0,"pulse_width":0.5,
   "sub":0.0,"phase_spread":0.0,"filter_resonance":0.0,"layer_wave":0,"layer_mix":0.0,
   "layer_tune":0.0,"layer_mode":0,"sample_loop":0,"grain_ms":64.0,"grain_scan":0.45,"grid":[]}

fn _field(dict settings,str key) any {
   if _optional_fields.contains(key) { return settings.get(key,_defaults[key]) }
   return settings.get(key)
}

fn _upgrade(dict p) any {
   ;; Old revision payloads are immutable and their checksums cover their
   ;; original bytes. Supply only the new defaults in the decoded copy.
   if !is_dict(p.get("settings")) { return p }
   def dict settings=p["settings"]
   for key in _optional_fields { if !settings.contains(key) { settings[key]=_defaults[key] } }
   return p
}

fn _decode(str data,int limit=_max_payload) dict {
   if data.len==0 || data.len>limit { return {} }
   def parsed=json_try_decode_bounded(data,16)
   def value=parsed.get("value")
   if !parsed.get("ok",false) || !is_dict(value) { return {} }
   value
}

fn _lane(int lane) bool { lane>=0 && lane<tl.TRACKS }

fn _path_ok(any file) bool {
   if !is_str(file) || file.len>4096 { return false }
   for i in range(file.len) { if load8(file,i)==0 { return false } }
   file=="" || path.is_abs(file)
}

fn _absolute(str file) str {
   if file=="" { return "" }
   ;; res.load resolves relative paths against the process cwd, not the
   ;; project directory. Keep that meaning even after saving a different song.
   path.normalize(path.is_abs(file) ? file : path.join(getcwd(),file))
}

fn _between(any x,f64 lo,f64 hi) bool {
   (is_float(x) || is_int(x)) && float(x)>=lo && float(x)<=hi
}

fn valid(any p) bool {
   if !is_dict(p) || p.len!=3 || p.get("format")!="nyinstrument-1" ||
   !is_int(p.get("origin")) || !_lane(p["origin"]) || !is_dict(p.get("settings")) { return false }
   def dict fields=p.get("settings",{})
   for key in keys(fields) { if !_fields.contains(key) { return false } }
   def doc=tl.project()
   def dict t=doc["tracks"].get(int(p["origin"]),{})
   for key in _fields {
      if !fields.contains(key) && !_optional_fields.contains(key) { return false }
      t[key]=_field(fields,key)
   }
   if !tl.valid(doc) || !_path_ok(fields["sample"]) || !_path_ok(_field(fields,"soundfont")) { return false }
   if fields["sample"]=="" && (fields["patch"]==11 || fields["zones"].len>0) { return false }
   for zone in fields["zones"] {
      if !_path_ok(zone["sample"]) || !_between(zone.get("start",0.0),0.0,1.0) ||
      !_between(zone.get("end",1.0),0.0,1.0) || zone.get("start",0.0)>=zone.get("end",1.0) ||
      !is_bool(zone.get("reverse",false)) { return false }
   }
   true
}

fn _capture_track(dict t,int lane) dict {
   def dict defaults=tl.project()["tracks"].get(lane,{})
   def dict fields={}
   for key in _fields {
      if t.contains(key) { fields[key]=t[key] }
      elif _optional_fields.contains(key) { fields[key]=_defaults[key] }
      else { fields[key]=defaults.get(key) }
   }
   ;; A deep copy prevents later rack/route/zone edits from mutating a saved
   ;; snapshot, even before it is serialized to disk.
   def p=_decode(json_encode({"format":"nyinstrument-1","origin":lane,"settings":fields}))
   if p.len==0 { return {} }
   def dict settings=p["settings"]
   settings["sample"]=_absolute(settings["sample"])
   settings["soundfont"]=_absolute(settings.get("soundfont",""))
   for zone in settings["zones"] { zone["sample"]=_absolute(zone["sample"]) }
   valid(p) ? p : {}
}

fn capture(dict s,int lane) dict {
   if !_lane(lane) || !tl.valid(s.get("doc")) { return {} }
   _capture_track(s["doc"]["tracks"][lane],lane)
}

fn _slot(int kind,f64 amount,f64 rate,f64 mix) dict {
   {"kind":kind,"bypass":false,"amount":amount,"rate":rate,"mix":mix,"route":0,"key":0}
}

fn factory() list {
   ;; Each entry is built from the timeline's real track schema. Sampler
   ;; and SoundFont have no bundled source; the self-contained voices need
   ;; no linked assets. Keep the original twelve factory snapshots intact.
   def names=["Studio kit","Deep sine","Wide reese","Stacked saw","Acid bite","Slow glass pad",
      "FM keys","Soft bell","Grain cloud","Dust noise","Plucked string","Harmonic table"]
   mut entries=[]
   for i in range(names.len) {
      def dict t=tl.project()["tracks"].get(1,{})
      def patch=i==11 ? 12 : i
      t["patch"]=patch
      t["unison"]=patch==3 ? 5 : (patch==2 ? 2 : 1)
      if patch==0 { t["decay"]=0.18 t["sustain"]=0.0 t["release"]=0.07 }
      elif patch==1 { t["tone"]=0.36 t["drive"]=0.04 t["sustain"]=0.8 }
      elif patch==2 { t["detune"]=0.028 t["tone"]=0.42 t["drive"]=0.24 t["width"]=0.86 }
      elif patch==3 { t["detune"]=0.019 t["width"]=0.95 t["release"]=0.23 }
      elif patch==4 { t["tone"]=0.32 t["decay"]=0.065 t["drive"]=0.35 t["voice_rack"]=[_slot(8,0.44,0.63,0.9)] }
      elif patch==5 {
         t["attack"]=0.19 t["decay"]=0.27 t["sustain"]=0.78 t["release"]=0.54
         t["width"]=0.92 t["rack"]=[_slot(10,0.25,0.2,0.36),_slot(17,0.42,0.3,0.22)]
      } elif patch==6 { t["attack"]=0.003 t["decay"]=0.18 t["sustain"]=0.15 t["release"]=0.17 }
      elif patch==7 { t["tone"]=0.84 t["decay"]=0.36 t["release"]=0.48 t["sustain"]=0.06 }
      elif patch==8 { t["attack"]=0.11 t["release"]=0.31 t["tone"]=0.52 t["pan_depth"]=0.38 t["pan_hz"]=0.6 }
      elif patch==9 { t["tone"]=0.28 t["decay"]=0.24 t["sustain"]=0.08 t["rack"]=[_slot(7,0.45,0.24,0.7)] }
      elif patch==10 { t["decay"]=0.29 t["release"]=0.32 t["sustain"]=0.24 }
      elif patch==12 {
         t["tone"]=0.78 t["width"]=0.8
         t["routes"]=[{"source":0,"target":0,"math":0,"lane":1,"rate":0.4,"depth":0.16}]
      }
      entries=entries.append({"name":names[i],"preset":_capture_track(t,1)})
   }
   def list extra=[
      ["Hollow pulse bass",{"patch":1,"osc_wave":4,"pulse_width":0.28,"sub":0.45,"tone":0.45,
            "filter_resonance":0.22,"drive":0.18,"attack":0.008,"decay":0.18,"sustain":0.72,"release":0.12}],
      ["Wide analog lead",{"patch":3,"osc_wave":3,"unison":5,"detune":0.017,"phase_spread":0.65,"width":0.85,
            "tone":0.65,"filter_resonance":0.28,"attack":0.012,"decay":0.20,"sustain":0.78,"release":0.24}],
      ["Triangle keys",{"patch":1,"osc_wave":2,"sub":0.18,"tone":0.82,"drive":0.04,
            "attack":0.006,"decay":0.25,"sustain":0.24,"release":0.29}],
      ["Resonant acid pulse",{"patch":4,"osc_wave":4,"pulse_width":0.38,"tone":0.48,"filter_resonance":0.68,
            "drive":0.24,"attack":0.003,"decay":0.09,"sustain":0.18,"release":0.09}],
      ["Fifth horizon",{"patch":5,"osc_wave":2,"layer_wave":3,"layer_mix":0.29,"layer_tune":7.02,
            "attack":0.22,"release":0.74,"width":0.95,"unison":4,"detune":0.008,
            "routes":[{"source":0,"target":8,"math":0,"lane":1,"rate":0.17,"depth":0.19}],
            "rack":[_slot(38,0.39,0.3,1.0),_slot(28,0.71,0.46,0.38)]}],
      ["Glass mallet",{"patch":1,"layer_wave":1,"layer_mix":0.65,"layer_mode":1,"layer_tune":18.8,
            "attack":0.002,"decay":0.39,"sustain":0.04,"release":0.28,"tone":0.85,
            "rack":[_slot(36,0.32,0.24,0.52),_slot(17,0.44,0.45,0.24)]}],
      ["Folded reed",{"patch":3,"osc_wave":4,"layer_wave":2,"layer_mix":0.46,"layer_tune":-12.0,"layer_mode":2,
            "pulse_width":0.47,"tone":0.61,"unison":2,"detune":0.002,
            "routes":[{"source":1,"target":9,"math":0,"lane":1,"rate":0.59,"depth":0.32}],
            "rack":[_slot(34,0.21,0.58,0.27),_slot(35,0.48,0.52,0.32)]}],
      ["Slow orbit",{"patch":8,"grain_ms":145.0,"attack":0.18,"release":0.8,"unison":3,"width":0.8,
            "rack":[_slot(33,0.43,0.5,0.81),_slot(36,0.7,0.06,0.7),_slot(28,0.62,0.44,0.3)]}]
   ]
   for item in extra {
      def dict t=tl.project()["tracks"].get(1,{})
      def dict settings=item[1]
      for key in keys(settings) { t[key]=settings[key] }
      entries=entries.append({"name":item[0],"preset":_capture_track(t,1)})
   }
   entries
}

fn _mapped(dict p,int lane) dict {
   def dict copy=_upgrade(_decode(json_encode(p)))
   if copy.len==0 { return {} }
   def dict settings=copy["settings"]
   def origin=copy["origin"]
   ;; Self references follow the instrument. References to *other* lanes
   ;; remain explicit numbered lanes in the destination project.
   for route in settings["routes"] {
      if route["lane"]==origin { route["lane"]=lane }
   }
   for strip in ["rack","voice_rack","send_rack"] {
      for fx in settings[strip] {
         if fx.get("key",0)==origin+1 { fx["key"]=lane+1 }
      }
   }
   settings
}

fn _same(any a,any b) bool {
   if is_list(a) {
      if !is_list(b) || a.len!=b.len { return false }
      for i in range(a.len) { if !_same(a[i],b[i]) { return false } }
      return true
   }
   if is_dict(a) {
      if !is_dict(b) || a.len!=b.len { return false }
      for key in keys(a) {
         if !b.contains(key) || !_same(a.get(key),b.get(key)) { return false }
      }
      return true
   }
   a==b
}

fn compare(dict a,dict b) list {
   "List the changed sound fields, comparing self references on the same lane."
   if !valid(a) || !valid(b) { return [] }
   def right=_mapped(b,a["origin"])
   mut differences=[]
   for key in _fields {
      if !_same(_field(a["settings"],key),right.get(key)) { differences=differences.append(key) }
   }
   differences
}

fn _sample_ready(dict t) bool {
   def file=t["sample"]
   if file=="" { return true }
   if !fs.is_file(file) { return false }
   ;; The same sound cache and frame constraints used by the compiled plan.
   def source=res.load(file)
   if !is_list(source) || source.get(0)!="SOUND_SOURCE" { return false }
   def m=source[1]
   def n=int(m.get("total_frames",0))
   def channels=int(m.get("channels",0))
   def rate=int(m.get("rate",0))
   def format=int(m.get("sample_fmt",0))
   n>=2 && n<=16000000 && channels>=1 && channels<=32 && rate>0 &&
   format>=1 && format<=5 && m.get("ptr",0)!=0 &&
   int(float(t.get("end",1.0))*float(n))-int(float(t.get("start",0.0))*float(n))>=2
}

fn apply(dict s,int lane,dict p) bool {
   "Recall the instrument as one undoable edit; failed recall leaves the song intact."
   if !_lane(lane) || !valid(p) || !tl.valid(s.get("doc")) {
      s["message"]="Invalid instrument preset" return false
   }
   def settings=_mapped(p,lane)
   if settings.len==0 {
      s["message"]="Invalid instrument preset" return false
   }
   if int(settings.get("patch",0))==13 {
      if !session.validate_soundfont(s,settings.get("soundfont",""),int(settings.get("sf_bank",0)),int(settings.get("sf_program",0))) { return false }
   } elif !_sample_ready(settings) {
      s["message"]="Preset sample unavailable or unreadable" return false
   }
   if int(settings.get("patch",0))!=13 {
      for zone in settings["zones"] {
         if !_sample_ready(zone) { s["message"]="Preset zone sample unavailable or unreadable" return false }
      }
   }
   def probe=tl.decode(tl.encode(s["doc"]))
   if probe.len==0 { return false }
   def dict target=probe["tracks"].get(lane,{})
   for field in _fields { target[field]=settings.get(field) }
   if !tl.valid(probe) { s["message"]="Preset conflicts with project settings" return false }
   def dict t=s["doc"]["tracks"].get(lane,{})
   mut changed=false
   for field in _fields { if !_same(_field(t,field),settings.get(field)) { changed=true } }
   if changed {
      ;; Commit earlier edits separately and retain the actual track object.
      session.flush(s)
      if int(t.get("patch",0))==13 || int(settings.get("patch",0))==13 {
         if t.get("patch")!=settings.get("patch") || t.get("soundfont","")!=settings.get("soundfont","") ||
         int(t.get("sf_bank",0))!=int(settings.get("sf_bank",0)) ||
         int(t.get("sf_program",0))!=int(settings.get("sf_program",0)) { session.release_keys(s,lane) }
      }
      for field in _fields { t[field]=settings.get(field) }
      session.edit(s)
   }
   s["message"]="Instrument recalled"
   true
}

fn _name_ok(str name) bool {
   ;; A single literal component: no traversal, dots, separators, controls
   ;; or Windows device syntax. Spaces inside a name are allowed.
   if name.len<1 || name.len>48 || str.strip(name)!=name { return false }
   for i in range(name.len) {
      def c=load8(name,i)
      if !((c>=48 && c<=57) || (c>=65 && c<=90) || (c>=97 && c<=122) || c==32 || c==45 || c==95) { return false }
   }
   true
}

fn _filename(str name,int revision) str { name+"."+to_str(revision)+".nypreset" }

fn _entry(str leaf) list {
   def parts=str.split(leaf,".")
   if parts.len!=3 || parts[2]!="nypreset" || !_name_ok(parts[0]) ||
   parts[1].len==0 || parts[1].len>9 { return [] }
   mut int n=0
   for i in range(parts[1].len) {
      def c=load8(parts[1],i)
      if c<48 || c>57 { return [] }
      n=n*10+c-48
   }
   if n<1 || n>_max_revision || leaf!=_filename(parts[0],n) { return [] }
   ;; Store the parsed revision explicitly as text across this heterogeneous
   ;; entry boundary; convert to a typed integer in the index.
   [parts[0],to_str(n)]
}

fn _supported() bool {
   #linux {
      #if x86_64 || aarch64 { return true } #endif
   } #endif
   false
}

fn _flags() int {
   ;; O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC.
   #aarch64 { return 0x88800 } #endif
   0xA0800
}

fn _stat(int fd,int kind,ptr info) bool {
   mut number=332
   #aarch64 { number=291 } #endif
   if sys.syscall(number,fd,"",4096,2047,info)!=0 || (load32(info,0)&2047)!=2047 { return false }
   def mode=load16(info,28)
   (mode&61440)==kind && (mode&18)==0 && load32(info,20)==uid() &&
   (kind!=32768 || load32(info,16)==1)
}

fn _mkdirs(str dir,int depth=0) bool {
   if depth>32 || dir=="" || !path.is_abs(dir) { return false }
   if fs.is_dir(dir) { return true }
   def parent=path.dirname(dir)
   if parent==dir || !_mkdirs(parent,depth+1) { return false }
   mut number=258
   #aarch64 { number=34 } #endif
   _=sys.syscall(number,-100,dir,448)
   fs.is_dir(dir)
}

fn _directory(dict lib,bool create=false) int {
   if !_supported() { return -1 }
   def dir=lib.get("root","")
   if dir=="" || !path.is_abs(dir) || dir==path.sep() { return -1 }
   if create && !_mkdirs(dir) { return -1 }
   mut directory=65536
   #aarch64 { directory=16384 } #endif
   def fd=__open_raw(dir,_flags()|directory,0)
   if fd<0 { return -1 }
   def ptr info=malloc(256)
   if !info { sys.sys_close_quiet(fd) return -1 }
   def ok=_stat(fd,16384,info)
   free(info)
   if !ok { sys.sys_close_quiet(fd) return -1 }
   fd
}

fn _fd_path(int fd) str { "/proc/self/fd/"+to_str(fd) }

fn _index(dict lib,int fd) {
   def dict index={}
   for leaf in fs.list_dir(_fd_path(fd)) {
      def e=_entry(leaf)
      if e.len!=2 { continue }
      def str name=e.get(0,"")
      def int revision=str.parse_int(e.get(1,""))
      ;; Never interpret a filename as a path or write to an indexed file.
      if !index.contains(name) && index.len>=_max_names { continue }
      def list ids=index.get(name,[])
      index[name]=ids.append(revision)
   }
   for name in keys(index) { index[name]=sorted(index.get(name,[])) }
   lib["index"]=index
   lib["names"]=sorted(keys(index))
   lib["cache"]={}
}

fn refresh(dict lib) bool {
   "Rebuild the filename index and invalidate cached revision payloads."
   lib["index"]={} lib["names"]=[] lib["cache"]={}
   def fd=_directory(lib)
   if fd<0 {
      lib["message"]=_supported() ? "No readable preset library yet" : "User preset storage is unavailable on this host"
      return false
   }
   defer { sys.sys_close_quiet(fd) }
   _index(lib,fd)
   lib["message"]=""
   true
}

fn library(str root="") dict {
   "A session-scoped cache; reads use immutable revisions until explicit refresh."
   def dir=root=="" ? path.join(path.data_dir(),"nytrix/daw-presets") : root
   def lib={"root":_absolute(dir),"names":[],"index":{},"cache":{},"message":""}
   _=refresh(lib)
   lib
}

fn revisions(dict lib,str name) list {
   if !_name_ok(name) { return [] }
   def list ordered=lib.get("index",{}).get(name,[])
   mut result=[]
   for i in range(ordered.len) {
      def int revision=int(ordered.get(ordered.len-i-1,0))
      result=result.append(revision)
   }
   result
}

fn _read(str file) str {
   def fd=__open_raw(file,_flags(),0)
   if fd<0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   def ptr info=malloc(256)
   if !info { return "" }
   defer { free(info) }
   if !_stat(fd,32768,info) { return "" }
   def int n=i64buf_load(info,5)
   if n<1 || n>_max_record { return "" }
   ;; Reserve the terminator and round up to an even raw capacity.
   def ptr data=bytes_new_raw((n+2)& -2)
   if !data { return "" }
   mut at=0
   while at<n {
      def got=__read_off_raw(fd,data,n-at,at)
      if got<=0 { return "" }
      at+=got
   }
   if __read_off_raw(fd,data,1,n)!=0 { return "" }
   store8(data,0,n)
   init_str(data,n)
}

fn _revision_payload(str file,str name,int revision) str {
   def str data=_read(file)
   def r=_decode(data,_max_record)
   if r.len!=5 || r.get("format")!="nyinstrument-revision-1" ||
   r.get("name")!=name || r.get("revision")!=revision { return "" }
   def payload=r.get("payload")
   if !is_str(payload) || payload.len>_max_payload || r.get("sha256")!=digest.sha256_hex(payload) { return "" }
   if !valid(_decode(payload)) { return "" }
   payload
}

fn _cached(dict lib,str name,int revision) str {
   def key=_filename(name,revision)
   def cache=lib["cache"]
   if cache.contains(key) { return cache.get(key) }
   def fd=_directory(lib)
   if fd<0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   def payload=_revision_payload(path.join(_fd_path(fd),key),name,revision)
   ;; Bound cached strings separately from the index. Invalid files are also
   ;; cached so repeated comparison never repeatedly parses corrupt content.
   if cache.len>=64 { lib["cache"]={} }
   lib["cache"][key]=payload
   payload
}

fn load(dict lib,str name,int revision=0) any {
   "Revision zero selects the newest valid revision, falling back after corruption."
   lib["message"]=""
   def list ids=revisions(lib,name)
   if revision>0 {
      if ids.contains(revision) {
         def str payload=_cached(lib,name,revision)
         if payload!="" { return _upgrade(_decode(payload)) }
      }
      lib["message"]="Revision unavailable or damaged"
      return {}
   }
   for i in range(ids.len) {
      def int n=int(ids.get(i,0))
      def str payload=_cached(lib,name,n)
      if payload!="" {
         if i!=0 { lib["message"]="Newest revision damaged; recovered r"+to_str(n) }
         return _upgrade(_decode(payload))
      }
   }
   lib["message"]="No valid revisions"
   return {}
}

fn _sync(int fd) bool {
   mut number=74
   #aarch64 { number=82 } #endif
   sys.syscall(number,fd)==0
}

fn _publish(int directory,str leaf,str content) bool {
   def root=_fd_path(directory)
   def tmp=path.join(root,".revision-"+to_str(pid())+"-"+to_str(ticks()))
   def fd=__open_raw(tmp,_flags()|193,384)
   if fd<0 { return false }
   defer { _=file_remove(tmp) }
   mut at=0
   while at<content.len {
      def n=__write_fd_raw(fd,ptr_add(content,at),content.len-at)
      if n<=0 { break }
      at+=n
   }
   def written=at==content.len && _sync(fd)
   sys.sys_close_quiet(fd)
   if !written { return false }
   ;; Linux RENAME_NOREPLACE is atomic even when another process writes
   ;; the same revision or a dangling symlink already occupies the name.
   mut rename=316
   #aarch64 { rename=276 } #endif
   if sys.syscall(rename,-100,tmp,-100,path.join(root,leaf),1)!=0 { return false }
   _sync(directory)
}

fn save(dict lib,str name,dict p) int {
   "Append a new immutable revision. Return its number, or zero on failure."
   if !_name_ok(name) || !valid(p) {
      lib["message"]="Use a valid preset and a name of 1–48 letters, digits, spaces, - or _"
      return 0
   }
   def payload=json_encode(p)
   if payload.len>_max_payload { lib["message"]="Preset too large" return 0 }
   def fd=_directory(lib,true)
   if fd<0 {
      lib["message"]=_supported() ? "Cannot open a private user preset directory" : "User preset storage is unavailable on this host"
      return 0
   }
   defer { sys.sys_close_quiet(fd) }
   _index(lib,fd)
   def ids=revisions(lib,name)
   if ids.len==0 && lib["names"].len>=_max_names { lib["message"]="User preset library is full" return 0 }
   def int revision=int(ids.get(0,0))+1
   if revision>_max_revision { lib["message"]="Revision limit reached" return 0 }
   def data=json_encode({"format":"nyinstrument-revision-1","name":name,"revision":revision,
         "payload":payload,"sha256":digest.sha256_hex(payload)})
   if data.len>_max_record || !_publish(fd,_filename(name,revision),data) {
      _index(lib,fd)
      lib["message"]="Could not publish revision; refresh and try again"
      return 0
   }
   ;; Retain the newest sixteen *valid* snapshots. Unknown or damaged
   ;; files are never deleted; one damaged newest file cannot erase recovery.
   mut kept=1
   for n in ids {
      def file=path.join(_fd_path(fd),_filename(name,n))
      def str saved=_revision_payload(file,name,n)
      if saved.len>0 {
         if kept>=retention { _=file_remove(file) }
         else { kept+=1 }
      }
   }
   _=_sync(fd)
   _index(lib,fd)
   lib["message"]="Saved "+name+" · r"+to_str(revision)
   revision
}

fn draw(dict s,int lane,f64 scale) {
   if !_lane(lane) { return }
   def nested=gui.scroll_area_visible_h()>0.0
   if !nested { gui.begin_scroll_area("presetsBody",0.0,max(1.0,gui.remaining_h())) }
   gui.push_id("presetLibrary")
   if !is_dict(s.get("preset_library")) { s["preset_library"]=library() }
   if !is_list(s.get("preset_factory")) { s["preset_factory"]=factory() }
   def lib=s["preset_library"]
   def entries=s["preset_factory"]
   def int mode=gui.tab_strip("source",["Factory","User"],int(s.get("preset_source",0)))
   s["preset_source"]=mode
   mut dict selected={}
   mut str name=""
   mut int revision=0
   if mode==0 {
      mut names=[]
      for entry in entries { names=names.append(entry["name"]) }
      def i=gui.combo_box("factory","Preset",names,int(s.get("preset_factory_index",0)))
      s["preset_factory_index"]=i
      selected=entries.get(i,{}).get("preset",{})
      name=names.get(i,"")
   } else {
      def names=lib["names"]
      if names.len>0 {
         mut i=0
         for j in range(names.len) { if names[j]==s.get("preset_user_name","") { i=j } }
         if gui.remaining_w()>=420.0*scale { gui.layout_row([0.0,0.40],6.0*scale) }
         i=gui.combo_box("user","Preset",names,i)
         name=names.get(i,"")
         if name!=s.get("preset_user_name","") { s["preset_revision"]=0 }
         s["preset_user_name"]=name
         def ids=revisions(lib,name)
         mut labels=["Latest valid"]
         mut pick=0
         for j in range(ids.len) {
            def int n=int(ids.get(j,0))
            labels=labels.append("Revision "+to_str(n))
            if n==s.get("preset_revision",0) { pick=j+1 }
         }
         pick=gui.combo_box("revision","Revision",labels,pick)
         gui.finish_layout_row()
         revision=pick==0 ? 0 : int(ids.get(pick-1,0))
         s["preset_revision"]=revision
         gui.text_colored(to_str(ids.len)+" stored revisions","text_dim")
      } else { gui.text_colored("No user presets saved yet","text_dim") }
      if gui.button("refresh","Refresh library") {
         _=refresh(lib) s["preset_selection"]="" s["preset_detail"]="" s["message"]=lib["message"]
      }
   }
   def selection=to_str(lane)+"/"+to_str(mode)+"/"+name+"/"+to_str(revision)
   if s.get("preset_selection","")!=selection {
      s["preset_selection"]=selection s["preset_detail"]=""
      if mode==1 && name!="" {
         s["preset_preview"]=load(lib,name,revision)
         s["preset_preview_note"]=lib.get("message","")
      } else {
         s["preset_preview"]=selected s["preset_preview_note"]=""
      }
   }
   def dict preview=s.get("preset_preview",{})
   if preview.len>0 {
      def dict settings=preview.get("settings",{})
      def str source=tl.patches.get(int(settings.get("patch",0)),"Instrument")
      def str unison=to_str(int(settings.get("unison",1)))
      def str tone=to_str(int(float(settings.get("tone",0.0))*100.0+0.5))
      def int wave=int(settings.get("osc_wave",0))
      def str shape=["","Sine","Triangle","Saw","Pulse"].get(wave,"")
      gui.text_colored(source+(shape!="" ? " · "+shape : "")+" · Unison "+unison+" · Tone "+tone+"%","text_dim")
   }
   if s.get("preset_preview_note","")!="" { gui.text_colored(s["preset_preview_note"],"text_dim") }
   if name!="" {
      def label=mode==1 && revision>0 ? "Restore revision" : "Recall preset"
      def bool wide=gui.remaining_w()>=260.0*scale
      if wide { gui.layout_row([0.0,100.0*scale],6.0*scale) }
      def w=gui.remaining_w()
      if gui.button("recall",label,w) {
         if mode==1 { selected=load(lib,name,revision) }
         if selected.len>0 {
            if apply(s,lane,selected) {
               mut str status="Recalled "+name
               if revision>0 { status=status+" · r"+to_str(revision) }
               def str recovered=lib.get("message","")
               if mode==1 && recovered!="" { status=status+" · "+recovered }
               s["message"]=status
               s["synth_node"]="" s["synth_scroll_reset"]=true
            }
         } else { s["message"]=lib["message"] }
         s["preset_detail"]=""
      }
      if gui.button("compare","Compare",gui.remaining_w()) {
         if mode==1 { selected=load(lib,name,revision) }
         def current=capture(s,lane)
         if selected.len>0 && current.len>0 {
            def differences=compare(current,selected)
            s["preset_detail"]=differences.len==0 ? "Matches the current instrument" : "Changed: "+str.join(differences,", ")
         } else { s["preset_detail"]="Cannot compare this preset" }
      }
      gui.finish_layout_row()
   }
   if s.get("preset_detail","")!="" { gui.text_colored(s["preset_detail"],"text_dim") }
   gui.separator()
   if _supported() {
      gui.text_colored("Save instrument snapshot","text")
      if gui.remaining_w()>=420.0*scale { gui.layout_row([0.0,156.0*scale],6.0*scale) }
      def input=gui.input_text("name","Save as",s.get("preset_name",""),"Preset name")
      s["preset_name"]=input
      if gui.button("save","Save new revision",gui.remaining_w(),gui._labelled_h("Save as")) {
         def n=save(lib,input,capture(s,lane))
         s["message"]=lib["message"]
         if n>0 {
            s["preset_source"]=1 s["preset_user_name"]=input s["preset_revision"]=n
         }
      }
      gui.finish_layout_row()
      gui.text_colored("Keeps 16 valid revisions per name","text_dim")
   } else { gui.text_colored("User storage unavailable on this host","text_dim") }
   gui.text_colored("Samples are linked; track mix and plug-ins stay in the song.","text_dim")
   gui.pop_id()
   if !nested { gui.end_scroll_area() }
}
