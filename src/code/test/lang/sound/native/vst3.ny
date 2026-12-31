;; Native VST3 audio effect, real IPlugView/X11 child and XTest click.
use core
use core.os (ticks,msleep,file_read,file_write)
use core.os.args as args
use core.os.subprocess (run_capture)
use core.os.sound.daw.engine as engine
use core.os.sound.daw.device as device
use core.os.sound.daw.monitor as monitor
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.plugin.editor as native
use core.os.sound.daw.plugin.vst3 as vst
use core.os.sound.daw.plugin.stateio as state_io

def dir=args.value("--dir","build/worker5/vst3")

fn peak(dict view,ptr meter,int ms) f64 {
   mut f64 max_peak=0.0
   def deadline=ticks()+ms*1000000
   while ticks()<deadline {
      if monitor.read(view,meter) { for x in view["scope"] { max_peak=max(max_peak,abs(float(x))) } }
      msleep(8)
   }
   max_peak
}

def s=session.create(dir+"/vst-song.nydaw",true)
s["doc"]["master"]=0.12
session.edit(s)
s["insert_file"]=dir+"/Native.vst3"
s["insert_id"]="2A112233445566778899AABBCCDDEEFF"
assert(session.playback(s,engine.PLAY),"real native VST3 playback")
assert(device.insert_status(s["driver"],0)==1,"native VST3 instance")
def list p=session.read_insert_parameters(s)
assert(p.len==1 && p[0]["id"]==91 && p[0]["name"]=="Gain" && float(p[0]["value"])==1.0,"controller metadata")
assert(!session.set_insert_parameter(s,"999","0.5"),"unknown controller parameter rejected")
assert(!session.set_insert_parameter(s,"91","1.5"),"normalized range enforced")
def view=monitor.analyzer()
def ptr meter=s["driver"]["meter"]
def f64 before=peak(view,meter,850)
assert(before>0.001,"real VST3 processing")
assert(session.set_insert_parameter(s,"91","0"),"host parameter queue")
_=peak(view,meter,400)
assert(peak(view,meter,400)<0.00001,"native VST3 mute")
assert(session.set_insert_parameter(s,"91","0.5"),"host parameter recovery")
assert(float(session.read_insert_parameters(s)[0]["value"])==0.5,"host edit reflected by controller getter")
def f64 restored=peak(view,meter,850)
assert(restored>0.001,"native VST3 unmute")
assert(session.open_insert_editor(s),"real X11 editor window")
def click=run_capture(dir+"/click",[],nil,false)
assert(click.get("ok",false),"XTest native child click")
print(click.get("stdout",""))
def shell=s["insert_editor"]
for i in range(80) { assert(native.poll(shell),"native editor runloop") msleep(10) }
_=peak(view,meter,400) ;; discard snapshot pending before the editor callback
def f64 clicked_peak=peak(view,meter,400)
print("VST3 clicked peak",clicked_peak)
assert(clicked_peak<0.00001,"native editor callback muted processor")
assert(float(session.read_insert_parameters(s)[0]["value"])==0.0,"native editor live value")

;; Save immediately after a manual edit: wait for the real processor ack.
def preset=dir+"/gain.nyvst3state"
assert(session.set_insert_parameter(s,"91","0.25"),"queue gain before save")
assert(session.save_insert(s,preset),"save component and editor state")
assert(session.set_insert_parameter(s,"91","0"),"change live state after save")
_=peak(view,meter,400)
assert(peak(view,meter,400)<0.00001,"unsaved gain muted")
assert(!session.save_insert(s,preset),"refuse overwrite with changed state")
assert(session.remember_insert(s) && session.save(s),"VST3 project and state reference")
assert(session.load(s,dir+"/vst-song.nydaw") && session.enable_saved_insert(s),"reopen VST3 project")
assert(session.playback(s,engine.PLAY),"reopened VST3 playback")
def f64 reopened=peak(monitor.analyzer(),s["driver"]["meter"],650)
assert(reopened>0.001 && reopened<restored*0.75,"reopened native plugin restored quarter gain")
assert(float(session.read_insert_parameters(s)[0]["value"])==0.25,"controller synchronized to restored component")
assert(session.set_insert_parameter(s,"91","0"),"restored plugin remains controllable")
_=peak(monitor.analyzer(),s["driver"]["meter"],400)
assert(peak(monitor.analyzer(),s["driver"]["meter"],400)<0.00001,"restored native VST3 mute")
session.close(s)

;; Reject malformed/truncated and foreign-class snapshots without exposing a
;; half-initialized live instance. Test the actual restore path.
def ptr data=zalloc(256)
assert(data,"state validation buffer")
def int n=state_io.read(preset,data,256)
assert(n==72,"fixture component and controller binary payload")
assert(state_io.save(dir+"/truncated.nyvst3state",data,n-1),"truncated fixture")
store8(data,0x33,8)
assert(state_io.save(dir+"/foreign.nyvst3state",data,n),"foreign class fixture")
store8(data,0x32,8)
store8(data,0,48)
assert(state_io.save(dir+"/malformed.nyvst3state",data,n),"opaque payload rejection fixture")
free(data)
for name in ["truncated","foreign","malformed"] {
   def h=vst.open(dir+"/Native.vst3","2A112233445566778899AABBCCDDEEFF",48000,dir+"/"+name+".nyvst3state")
   assert(h.len==0,"reject "+name+" snapshot")
   vst.close(h)
}

print("VST3-STATE-REJECTION-OK")
print("VST3-NATIVE-OK",before,restored,reopened)
