;; Presets and layered playback for the standalone keyboard instrument.
;; Its effects run in the shared sound mixer.
module core.os.sound.daw.keyboard(presets,settings,sources,play,configure,patch,valid_patch,encode_patch,decode_patch,save_patch,load_patch)
use core
use core.math (min,max,clamp01,pow)
use core.math.parse.data.json (json_encode,json_try_decode)
use core.os (file_read,file_write,file_remove,file_exists,ticks)
use core.os.fs as fs
use core.os.sound as snd
use core.os.sound.source.synth as wave

def list<str> presets=own(["clean", "wide", "echo", "space", "lofi", "crush", "flange"])

fn settings(str name) dict {
   if name=="clean" { return {"drive":0.025, "comp":0.18, "hpf":30.0, "lpf":17000.0, "delay":0.0,
         "delay_time":0.16, "feedback":0.06, "reverb":0.0, "chorus":0.03,
         "flanger":0.0, "crush":0.0, "trem":0.0, "autopan":0.0} }
   if name=="wide" { return {"drive":0.045, "comp":0.24, "hpf":42.0, "lpf":13500.0, "delay":0.025,
         "delay_time":0.16, "feedback":0.10, "reverb":0.035, "chorus":0.18,
         "flanger":0.0, "crush":0.0, "trem":0.0, "autopan":0.12} }
   if name=="echo" { return {"drive":0.040, "comp":0.24, "hpf":55.0, "lpf":11500.0, "delay":0.22,
         "delay_time":0.22, "feedback":0.24, "reverb":0.025, "chorus":0.08,
         "flanger":0.0, "crush":0.0, "trem":0.0, "autopan":0.06} }
   if name=="space" { return {"drive":0.030, "comp":0.22, "hpf":65.0, "lpf":9800.0, "delay":0.11,
         "delay_time":0.30, "feedback":0.20, "reverb":0.22, "chorus":0.14,
         "flanger":0.0, "crush":0.0, "trem":0.0, "autopan":0.12} }
   if name=="lofi" { return {"drive":0.14, "comp":0.34, "hpf":95.0, "lpf":6200.0, "delay":0.035,
         "delay_time":0.14, "feedback":0.12, "reverb":0.035, "chorus":0.06,
         "flanger":0.0, "crush":0.36, "trem":0.08, "autopan":0.0} }
   if name=="crush" { return {"drive":0.20, "comp":0.40, "hpf":120.0, "lpf":5200.0, "delay":0.0,
         "delay_time":0.12, "feedback":0.0, "reverb":0.0, "chorus":0.01,
         "flanger":0.0, "crush":0.48, "trem":0.0, "autopan":0.0} }
   if name=="flange" { return {"drive":0.055, "comp":0.26, "hpf":48.0, "lpf":11500.0, "delay":0.035,
         "delay_time":0.11, "feedback":0.10, "reverb":0.02, "chorus":0.04,
         "flanger":0.32, "crush":0.0, "trem":0.0, "autopan":0.10} }
   {}
}

fn sources(int rate=48000) list {
   [wave.make_supersaw_source(440.0,0.64,rate,0.44,7,0.0025,0.56,true),
      wave.make_soft_pluck_source(440.0,0.040,rate,0.20,0.12)]
}

fn patch(str name="wide",int octave=1,f64 master=0.74,bool enabled=true) dict {
   def effects=settings(name)
   if effects.len==0 { return {} }
   {"version":1,"preset":name,"octave":octave,"master":master,"enabled":enabled,"effects":effects}
}

fn _bounded(any value,f64 lo,f64 hi) bool {
   (is_int(value) || is_float(value)) && float(value)>=lo && float(value)<=hi
}

fn valid_patch(any doc) bool {
   if !is_dict(doc) || doc.get("version",0)!=1 || !is_str(doc.get("preset")) ||
      settings(doc["preset"]).len==0 || !is_int(doc.get("octave")) ||
      int(doc["octave"])< -1 || int(doc["octave"])>4 ||
      !is_bool(doc.get("enabled")) || !_bounded(doc.get("master"),0.0,1.0) { return false }
   def effects=doc.get("effects")
   if !is_dict(effects) || effects.len!=13 { return false }
   for key in ["drive","comp","delay","reverb","chorus","flanger","crush","trem","autopan"] {
      if !_bounded(effects.get(key),0.0,1.0) { return false }
   }
   _bounded(effects.get("hpf"),10.0,600.0) && _bounded(effects.get("lpf"),1000.0,22000.0) &&
      _bounded(effects.get("delay_time"),0.025,1.0) && _bounded(effects.get("feedback"),0.0,0.9)
}

fn encode_patch(dict doc) str { valid_patch(doc) ? json_encode(doc) : "" }

fn decode_patch(str data) dict {
   if data.len==0 || data.len>65536 { return {} }
   def decoded=json_try_decode(data)
   def doc=decoded.get("value")
   decoded.get("ok",false) && valid_patch(doc) ? doc : {}
}

fn load_patch(str path) dict {
   def data=file_read(path)
   is_ok(data) ? decode_patch(unwrap(data)) : {}
}

fn save_patch(str path,dict doc) bool {
   def str data=encode_patch(doc)
   if path=="" || data=="" { return false }
   ;; Never overwrite an unrelated file; an existing valid patch can be updated.
   if file_exists(path) && load_patch(path).len==0 { return false }
   def str temp=path+"."+to_str(ticks())+".tmp"
   defer { _=file_remove(temp) }
   is_ok(file_write(temp,data)) && is_ok(fs.rename(temp,path))
}

fn play(any pad,any attack,int note,f64 velocity=1.0) any {
   if !pad { return 0 }
   def f64 ratio=float(pow(2.0,float(note-69)/12.0))
   def f64 v=max(0.05,min(1.0,velocity))
   def handle=snd.play(pad,ratio,0.68*v,true,0.0)
   if attack { _=snd.play(attack,ratio,0.10*v,false,0.0) }
   handle
}

fn configure(f64 master,bool enabled,dict effects) {
   snd.set_master_volume(master)
   snd.set_fx_enabled(enabled)
   for effect in ["drive","comp","hpf","lpf","delay","delay_time","feedback","reverb","chorus","flanger","crush","trem","autopan"] {
      if effects.contains(effect) { snd.set_fx_param(effect,effects.get(effect)) }
   }
   if effects.contains("lpf") { snd.set_fx_param("tone",clamp01((float(effects.get("lpf"))-1000.0)/21000.0)) }
}
