;; MIDI port discovery is explicit. Device access and controller mapping stay
;; on the UI thread, never in the realtime block renderer.
module core.os.render.viewer.apps.daw.performance(scan,match_port,connect,receive,poll,mappings)
use core
use core.os (ticks)
use core.os.sound.midi as midi
use core.os.sound.ump as ump
use core.os.sound.daw.engine as engine
use core.os.render.viewer.apps.daw.session as session

def list mappings=["gain","pan","tone","drive","send","width","attack","release"]

fn _identity(dict dev) str { dev.get("backend","")+"/"+dev.get("name","") }

fn match_port(list choices,str saved) int {
   ;; Device numbers may change. Do not select ambiguous duplicate names.
   if saved=="" { return 0 }
   mut found=0
   for i in range(choices.len) {
      if _identity(choices[i])==saved {
         if found>0 { return 0 }
         found=i+1
      }
   }
   found
}

fn scan(dict s) {
   mut inputs,outputs=[],[]
   mut sources,targets=["Off"],["Off"]
   for d in midi.list_devices() {
      if d.get("input",false) { inputs=inputs.append(d) sources=sources.append(d.get("name")) }
      if d.get("output",false) { outputs=outputs.append(d) targets=targets.append(d.get("name")) }
   }
   def saved=s["doc"]["midi"]
   s["inputs"]=inputs s["outputs"]=outputs
   s["sources"]=sources s["targets"]=targets
   _=connect(s,true,match_port(inputs,saved["input"]),false)
   _=connect(s,false,match_port(outputs,saved["output"]),false)
   s["message"]="MIDI    "+midi.backend_name()+"    "+to_str(inputs.len)+" inputs    "+to_str(outputs.len)+" outputs"
}

fn connect(dict s,bool input,int index,bool remember=true) bool {
   def name=input ? "input" : "output"
   def choices=s.get(input ? "inputs" : "outputs",[])
   if index<0 || index>choices.len { return false }
   if is_dict(s.get(name)) {
      session.release_keys(s)
      if input {
         _=engine.mpe_reset(s.get("engine",0))
         session.reset_ump(s)
         s["mpePending"]={}
      }
      if !input {
         session.panic_midi(s)
         _=engine.midi_output(s.get("engine"),false)
      }
      _=midi.close_stream(s.get(name))
   }
   s[name]=0 s[name+"Index"]=0
   if index==0 {
      if remember { session.update(s,s["doc"]["midi"],name,"") }
      return true
   }
   def dev=choices[index-1]
   def port=input ? midi.open_input(dev) : midi.open_output(dev)
   if !is_dict(port) { s["message"]="Could not open "+dev.get("name") return false }
   s[name]=port s[name+"Index"]=index
   if remember { session.update(s,s["doc"]["midi"],name,_identity(dev)) }
   if !input && s.get("engine") { _=engine.midi_output(s["engine"],true) }
   s["message"]="MIDI "+name+"    "+dev.get("name")
   true
}

fn _clock(dict s,int now) {
   ;; Estimate tempo over a beat (24 pulses). Do not change the stored map.
   def start=int(s.get("beatTime",0))
   def pulses=int(s.get("pulses",0))+1
   if start<=0 || now-start>2000000000 {
      s["beatTime"]=now s["pulses"]=0
   } elif pulses>=24 && now>start {
      def bpm=int(60000000000.0/float(now-start)+0.5)
      if bpm>=40 && bpm<=260 && bpm!=s.get("clockBpm",0) {
         s["clockBpm"]=bpm s["sync"]=true
      }
      s["beatTime"]=now s["pulses"]=0
   } else { s["pulses"]=pulses }
}

fn _expression(dict s,int member,int control,int value) bool {
   def ptr e=s.get("engine",0)
   if e { return engine.mpe_expression(e,member,control,value,int(s["doc"]["midi"].get("mpe_range",48))) }
   def pending=s.get("mpePending",{})
   def queued=pending.get(member,{})
   queued[control]=value
   pending[member]=queued
   s["mpePending"]=pending
   true
}

fn _msg_time(dict ev) int {
   def t=int(ev.get("time_ns",0))
   t>0 ? t : ticks()
}

fn receive(dict s,dict ev,int now) bool {
   def kind=ev.get("type","")
   if kind=="midi2" {
      def words=ev.get("words",[])
      if !is_list(words) || words.len==0 { return false }
      mut routed=false
      def driver=s.get("driver",{})
      if is_dict(driver) && driver.get("instrument",0) {
         def prev=to_str(s.get("message",""))
         routed=session.route_ump(s,words)
         if !routed { s["message"]=prev }
      }
      mut handled=routed
      for item in ump.decode(words) {
         if is_dict(item) && receive(s,item,now) { handled=true }
      }
      return handled
   }
   def channel=int(ev.get("channel",0))
   if s.get("clock",false) {
      if kind=="clock" { _clock(s,now) return true }
      if kind=="start" { s["beatTime"]=0 return session.playback(s,engine.RESTART) }
      if kind=="continue" { return session.playback(s,engine.PLAY) }
      if kind=="stop" { return session.playback(s,engine.STOP) }
   }
   def config=s["doc"]["midi"]
   def int zone=int(config.get("mpe_zone",0))
   def int members=int(config.get("mpe_members",15))
   def bool in_zone=(zone==1 && channel>=1 && channel<=members) ||
   (zone==2 && channel>=15-members && channel<15)
   def int member=in_zone ? channel : -1
   if in_zone {
      if kind=="pitch_bend" { return _expression(s,member,0,int(ev.get("value",0))+8192) }
      if kind=="channel_pressure" { return _expression(s,member,1,int(ev.get("pressure",0))) }
      if kind=="control_change" && ev.get("controller",-1)==74 {
         return _expression(s,member,2,int(ev.get("value",0)))
      }
   }
   if kind=="note_on" || kind=="note_off" {
      def pitch=int(ev.get("note",0))
      def vel=kind=="note_on" ? int(ev.get("velocity",0)) : 0
      return session.perform(s,"m"+to_str(channel)+"/"+to_str(pitch),pitch,vel,false,member)
   }
   def int armed=int(s.get("arm",-1))
   def int lane=armed>=0 ? armed : int(s["track"])
   ;; SoundFont generators receive native MIDI expression. Other sources
   ;; keep the existing MPE and learned-control behavior. Controller input
   ;; before the first note is queued by the session, not an audio open.
   if kind=="pitch_bend" {
      return session.soundfont_midi(s,lane,member,kind,0,int(ev.get("value",0))+8192)
   }
   if kind=="channel_pressure" || kind=="poly_pressure" {
      return session.soundfont_midi(s,lane,member,kind,int(ev.get("note",0)),int(ev.get("pressure",0)))
   }
   if kind!="control_change" { return false }
   def cc=int(ev.get("controller",-1))
   def value=int(ev.get("value",-1))
   if cc<0 || cc>127 || value<0 || value>127 { return false }
   if cc==120 || cc==123 { session.release_keys(s) return true }
   def id=to_str(channel)+"/"+to_str(cc)
   if s.get("learn",false) {
      def field=mappings[int(s["parameter"])]
      s["bindings"][id]=[s["track"],field]
      s["learn"]=false
      s["message"]="CC "+to_str(cc)+"    "+field
   }
   def assignment=s["bindings"].get(id)
   if !is_list(assignment) { return session.soundfont_midi(s,lane,member,kind,cc,value) }
   def target=s["doc"]["tracks"][int(assignment[0])]
   def v=float(value)/127.0
   session.update(s,target,assignment[1],assignment[1]=="pan" ? v*2.0-1.0 : v)
   true
}

fn poll(dict s) {
   def ptr e=s.get("engine",0)
   if e {
      mut n=0
      while n<255 {
         def code=engine.midi_event(e)
         if code== -1 { break }
         if code== -2 { session.panic_midi(s) s["message"]="MIDI queue overrun" break }
         if is_dict(s.get("output")) {
            def channel=code>>14
            def pitch=(code>>7)&127
            def velocity=code&127
            def msg=velocity>0 ? midi.note_on(channel,pitch,velocity) : midi.note_off(channel,pitch)
            if !midi.write_message(s["output"],msg) { s["message"]="MIDI output failed" }
         }
         n+=1
      }
   }
   if !is_dict(s.get("input")) { return }
   for msg in midi.read_messages(s.get("input"),0,["active_sensing"]) {
      _=receive(s,msg,_msg_time(msg))
   }
}
