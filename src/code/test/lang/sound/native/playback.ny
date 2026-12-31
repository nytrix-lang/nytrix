;; Native DAW and NySynth acceptance against a real output server.
;; Run in a disposable directory with the independent gain.clap fixture.
use core
use core.os (msleep,ticks,file_exists,file_write,file_read,file_remove)
use core.os.args as args
use core.os.sound as snd
use core.os.sound.daw.keyboard as synth
use core.os.sound.daw.engine as engine
use core.os.sound.daw.device as device
use core.os.sound.daw.monitor as monitor
use core.os.render.viewer.apps.daw.session as session

def dir=args.value("--dir","build/worker5")
def backend=args.value("--backend","pulse")
def mode=args.value("--mode","daw")

fn peak(dict view,ptr meter,int ms) f64 {
   mut f64 max_peak=0.0
   def deadline=ticks()+ms*1000000
   while ticks()<deadline {
      if monitor.read(view,meter) {
         for x in view["scope"] { max_peak=max(max_peak,abs(float(x))) }
      }
      msleep(8)
   }
   max_peak
}

if mode=="synth" {
   assert(snd.init(true) && snd.get_backend_name()==backend,"native mixer backend")
   def list sounds=own(synth.sources())
   assert(sounds.len==2 && sounds[0] && sounds[1],"native NySynth layered sources")
   def patch=synth.patch("space",2,0.12,true)
   patch["effects"]["delay"]=0.17
   patch["effects"]["lpf"]=8700.0
   def file=dir+"/instrument.nysynth"
   assert(synth.save_patch(file,patch),"write actual preset")
   def restored=synth.load_patch(file)
   assert(synth.encode_patch(restored)==synth.encode_patch(patch),"complete preset roundtrip")
   print("SYNTH preset roundtrip")
   synth.configure(restored["master"],restored["enabled"],restored["effects"])
   print("SYNTH configured")
   assert(snd.fx_enabled() && abs(float(snd.get_master_volume())-0.12)<0.00001,"recall master and FX")
   def dict effects=restored["effects"]
   for k in ["drive","comp","hpf","lpf","delay","delay_time","feedback","reverb","chorus","flanger","crush","trem","autopan"] {
      assert(abs(snd.get_fx_param(k)-float(effects.get(k)))<0.00001,"recall "+k)
   }
   print("SYNTH all parameters recalled")
   msleep(300)
   def voice=synth.play(sounds[0],sounds[1],69,0.5)
   assert(voice && snd.is_playing(voice),"native held voice")
   print("SYNTH NOTE ON backend",snd.get_backend_name())
   msleep(1400)
   assert(snd.is_playing(voice),"looping voice persists")
   snd.stop(voice)
   assert(!snd.is_playing(voice),"note release")
   snd.stop_all()
   print("SYNTH NOTE OFF")
   msleep(500)
   snd.shutdown()
   print("SYNTH-LIVE-OK")
   exit(0)
}

def project=dir+"/live.nydaw"
def preset=dir+"/gain.clapstate"
def plugin=dir+"/gain.clap"
assert(!file_exists(project) && !file_exists(preset),"fresh output paths")
def s=session.create(project,true)
s["doc"]["master"]=0.12
session.edit(s)
s["insert_file"]=plugin
s["insert_id"]="org.nytrix.gain"
assert(session.playback(s,engine.PLAY),"real native DAW audio worker")
assert(s["driver"]["name"]==backend && device.healthy(s["driver"]),"expected backend")
assert(device.insert_status(s["driver"],0)==1,"native dynamic plug-in running")
def list params=session.read_insert_parameters(s)
assert(params.len==1 && params[0]["id"]==91 && params[0]["value"]==1.0,"native parameter read")
assert(!session.set_insert_parameter(s,"999","0.1") && !session.set_insert_parameter(s,"91","1.2"),"invalid controls rejected")
def view=monitor.analyzer()
def ptr meter=s["driver"]["meter"]
def ptr e=s["engine"]
def f64 audible=peak(view,meter,850)
assert(engine.position(e)>0 && audible>0.001,"actual post-plugin playback")
print("DAW initial backend",backend,"position",engine.position(e),"peak",audible)
assert(session.set_insert_parameter(s,"91","0"),"native mute control")
assert(session.save_insert(s,preset),"save state after queued parameter without sleeping")
def list after=session.read_insert_parameters(s)
assert(after[0]["value"]==0.0,"current value read")
def f64 muted=peak(view,meter,500)
def f64 quiet=peak(view,meter,500)
assert(quiet<0.00001,"gain zero produces silence")
print("DAW mute post-plugin peak",quiet,"transition",muted)
assert(session.remember_insert(s) && session.save(s),"save project referencing binary plugin state")
assert(session.load(s,project),"reopen real project")
assert(session.saved_slots(s).len==1,"restore rack selection")
assert(session.enable_saved_insert(s),"explicitly trust and activate saved native insert")
assert(session.read_insert_parameters(s)[0]["value"]==0.0,"binary state recalled in new native instance")
assert(session.playback(s,engine.PLAY),"reopened project playback")
def ptr meter2=s["driver"]["meter"]
def view2=monitor.analyzer()
assert(peak(view2,meter2,500)<0.00001,"reopened gain preset is silent")
assert(session.set_insert_parameter(s,"91","0.5"),"native gain control after reopening")
def f64 restored=peak(view2,meter2,850)
assert(restored>0.001,"reopened native plugin generates sound")
print("DAW reopened peak",restored,"position",engine.position(s["engine"]))
assert(session.playback(s,engine.STOP),"transport stop")
msleep(150)
assert(engine.position(s["engine"])==0,"transport reset")
session.close(s)
print("DAW-NATIVE-LIVE-OK")
