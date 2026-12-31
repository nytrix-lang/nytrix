;; Reusable MIDI1 monitor/controller view. Inspiration: shric/midi's
;; keyboard and monitor; mmalex/midi2osc's MIDI-to-OSC preview.
;; The host owns any MIDI stream and supplies events via ingest(). This
;; module never enumerates, opens, reads or writes MIDI/network devices.
module core.os.render.viewer.interface.toolkit.midi(create,ingest,clear,rows,note_velocity,controller,bend,preview,draw,draw_demo)
use core
use core.os.sound.midi as midi
use core.os.render.viewer.interface.toolkit.gui as gui

def int max_events=512
def list _kinds=["","note_on","note_off","control_change","pitch_bend","poly_pressure","channel_pressure",
   "program_change","clock","start","continue","stop","song_position","song_select","mtc_quarter",
   "active_sensing","tune_request","reset"]
def list _labels=["All events","Note on","Note off","Control change","Pitch bend","Key pressure","Channel pressure",
   "Program change","Clock","Start","Continue","Stop","Song position","Song select","MTC quarter","Active sensing","Tune request","Reset"]

fn _fill(int count,int value) list {
   mut list out=[]
   for i in range(count) { out=out.append(value) }
   return out
}

fn create(int capacity=128) dict {
   def int n=max(1,min(max_events,capacity))
   mut list ring=[]
   for i in range(n) { ring=ring.append({}) }
   return {"capacity":n,"ring":ring,"head":0,"count":0,"received":0,"overwritten":0,"rejected":0,
      "notes":_fill(16*128,0),"controllers":_fill(16*128,-1),"bends":_fill(16,-8193),
      "filter_channel":-1,"filter_kind":"","view_channel":0,"view_cc":1,"output_channel":-1,
      "osc_address":"/notes","osc_format":0,"last":{}}
}

fn _reset_channel(dict state,int ch,bool notes,bool controls) {
   def int base=ch*128
   if notes {
      def list active=state["notes"]
      for i in range(128) { active[base+i]=0 }
   }
   if controls {
      def list values=state["controllers"]
      for i in range(128) { values[base+i]=-1 }
      def list bends=state["bends"]
      bends[ch]=-8193
   }
}

fn clear(dict state) {
   "Clear local monitor history and observed state. No external panic/reset."
   def list ring=state["ring"]
   for i in range(ring.len) { ring[i]={} }
   state["head"]=0 state["count"]=0 state["received"]=0
   state["overwritten"]=0 state["rejected"]=0 state["last"]={}
   for ch in range(16) { _reset_channel(state,ch,true,true) }
}

fn _short_text(any value,int cap) str {
   if !is_str(value) || value.len>cap { return "" }
   for i in range(value.len) {
      def int c=load8(value,i)
      if c<32 || c==127 { return "" }
   }
   return value
}

fn ingest(dict state,any event,bool simulated=false) bool {
   "Consume a native short MIDI1 message on the UI/control thread.
   The event is copied and normalized ; timestamps are retained only when
   supplied by a real input. Unsupported SysEx/UMP are counted, not retained."
   def dict item=midi.osc_normalize(event)
   if item.len==0 {
      state["rejected"]=int(state.get("rejected",0))+1
      return false
   }
   item["simulated"]=simulated
   if !simulated {
      def stamp=event.get("time_ns")
      if is_int(stamp) && int(stamp)>0 { item["time_ns"]=int(stamp) }
      def str source=_short_text(event.get("time_source",""),64)
      def str device=_short_text(event.get("device",""),128)
      if source!="" { item["time_source"]=source }
      if device!="" { item["device"]=device }
   }
   def int sequence=int(state["received"])+1
   item["sequence"]=sequence
   state["received"]=sequence
   def str kind=item["type"]
   def int ch=int(item.get("channel",-1))
   if kind=="reset" {
      for channel in range(16) { _reset_channel(state,channel,true,true) }
   } elif ch>=0 {
      if kind=="note_on" || kind=="note_off" {
         def list active=state["notes"]
         def int key=128*ch+int(item["note"])
         active[key]=kind=="note_on" ? int(item["velocity"]) : 0
      } elif kind=="control_change" {
         def int cc=int(item["controller"])
         if cc==120 || cc==123 { _reset_channel(state,ch,true,false) }
         elif cc==121 { _reset_channel(state,ch,false,true) }
         def list values=state["controllers"]
         values[128*ch+cc]=int(item["value"])
      } elif kind=="pitch_bend" {
         def list bends=state["bends"]
         bends[ch]=int(item["value"])
      }
   }
   def list ring=state["ring"]
   def int head=int(state["head"]),capacity=int(state["capacity"]),count=int(state["count"])
   ring[head]=item
   state["head"]=(head+1)%capacity
   if count<capacity { state["count"]=count+1 }
   else { state["overwritten"]=int(state["overwritten"])+1 }
   state["last"]=item
   return true
}

fn note_velocity(dict state,int channel,int note) int {
   if channel<0 || channel>15 || note<0 || note>127 { return 0 }
   def list values=state["notes"]
   return int(values.get(channel*128+note,0))
}

fn controller(dict state,int channel,int cc) int {
   "Latest observed CC value; -1 is unknown, not a received zero."
   if channel<0 || channel>15 || cc<0 || cc>127 { return -1 }
   def list values=state["controllers"]
   return int(values.get(channel*128+cc,-1))
}

fn bend(dict state,int channel) int {
   "Latest signed pitch bend; -8193 means no observation."
   if channel<0 || channel>15 { return -8193 }
   def list values=state["bends"]
   return int(values.get(channel,-8193))
}

fn rows(dict state,int channel=-1,str kind="",int limit=128) list {
   "Newest first. Display filters do not change observed notes or controllers."
   mut list out=[]
   if channel< -1 || channel>15 || limit<=0 { return out }
   def list ring=state["ring"]
   def int capacity=int(state["capacity"]),head=int(state["head"]),count=int(state["count"])
   for i in range(count) {
      if out.len>=limit { break }
      def dict item=ring.get((head+capacity-1-i)%capacity,{})
      if channel>=0 && int(item.get("channel",-1))!=channel { continue }
      if kind!="" && item.get("type")!=kind { continue }
      ;; Independent row so consumer edits cannot mutate ring contents.
      out=out.append(dict_clone(item))
   }
   return out
}

fn preview(dict state,any event) str {
   "Pure byte preview. No output side effects."
   def dict mapped=midi.osc_map_event(event,{"channel":int(state.get("filter_channel",-1)),
         "output_channel":int(state.get("output_channel",-1)),"kind":state.get("filter_kind","")})
   if mapped.len==0 { return "" }
   def str path=state.get("osc_address","/notes")
   if int(state.get("osc_format",0))==1 { return midi.osc_encode_event(mapped,path) }
   return midi.osc_encode_midi(mapped,path,0)
}

fn _name(int note) str {
   def list names=["C","C#","D","D#","E","F","F#","G","G#","A","A#","B"]
   return names.get(note%12,"?")+to_str(note/12-1)
}

fn _hex(str data) str {
   def str digits="0123456789ABCDEF"
   mut str result=""
   for i in range(min(data.len,48)) {
      def int b=load8(data,i)&255
      if i>0 { result+=" " }
      result+=slice(digits,b>>4,(b>>4)+1)+slice(digits,b&15,(b&15)+1)
   }
   if data.len>48 { result+=" ..." }
   return result
}

fn _description(dict item) str {
   def str kind=item["type"]
   if kind=="note_on" || kind=="note_off" {
      return _name(int(item["note"]))+" / "+to_str(item["note"])+"  vel "+to_str(item["velocity"])
   }
   if kind=="control_change" { return "CC "+to_str(item["controller"])+" = "+to_str(item["value"]) }
   if kind=="poly_pressure" { return _name(int(item["note"]))+"  pressure "+to_str(item["pressure"]) }
   if kind=="channel_pressure" { return "Pressure "+to_str(item["pressure"]) }
   if kind=="program_change" { return "Program "+to_str(item["program"]) }
   if item.contains("value") { return to_str(item["value"]) }
   return ""
}

fn _channel_labels(bool all=false) list {
   mut list labels=[]
   if all { labels=labels.append("All channels") }
   for i in range(16) { labels=labels.append("Ch "+to_str(i+1)) }
   return labels
}

fn _kind_index(str kind) int {
   for i in range(_kinds.len) {
      if _kinds.get(i,"")==kind { return i }
   }
   return 0
}

fn _draw_monitor(dict state) {
   def int current=int(state.get("view_channel",0))
   def int ch=gui.combo_box("viewChannel","Observed channel",_channel_labels(),current)
   state["view_channel"]=ch
   mut str held=""
   mut int active=0
   for pitch in range(128) {
      if note_velocity(state,ch,pitch)>0 {
         if active<12 { held+=(active==0 ? "" : "  ")+_name(pitch) }
         active+=1
      }
   }
   if active>12 { held+="  +"+to_str(active-12) }
   gui.text("Keys down: "+(active==0 ? "None" : held))
   gui.text_colored("Observed note activity, not sustained audio voices.","text_dim")
   def int cc=gui.slider_int("viewCC","Inspect controller",int(state.get("view_cc",1)),0,127)
   state["view_cc"]=cc
   def int value=controller(state,ch,cc)
   if value>=0 { gui.progress_bar("ccValue",float(value)/127.0,"CC "+to_str(cc)+" = "+to_str(value)) }
   else { gui.text_colored("CC "+to_str(cc)+" · No event yet","text_dim") }
   def int pedal=controller(state,ch,64)
   def int wheel=bend(state,ch)
   gui.text("Sustain: "+(pedal<0 ? "Unknown" : (pedal>=64 ? "Down" : "Up"))+
      "   Bend: "+(wheel== -8193 ? "Unknown" : to_str(wheel)))
}

fn _draw_history(dict state) {
   gui.separator()
   gui.text("Event monitor")
   state["filter_channel"]=gui.combo_box("filterChannel","Channel filter",_channel_labels(true),int(state.get("filter_channel",-1))+1)-1
   def int k=gui.combo_box("filterKind","Message filter",_labels,_kind_index(state.get("filter_kind","")))
   state["filter_kind"]=_kinds.get(k,"")
   gui.text_colored(to_str(state["count"])+" retained / "+to_str(state["capacity"])+
      " · "+to_str(state["overwritten"])+" overwritten · "+to_str(state["rejected"])+" rejected","text_dim")
   if gui.button("clear","Clear local monitor") { clear(state) }
   def list visible=rows(state,int(state["filter_channel"]),state["filter_kind"],12)
   if visible.len==0 { gui.text_colored("No matching events","text_dim") }
   for item in visible {
      def str origin=item.get("simulated",false) ? "SIM" : "IN"
      def str channel=item.contains("channel") ? "Ch "+to_str(int(item["channel"])+1) : "System"
      gui.text("#"+to_str(item["sequence"])+"  "+origin+"  "+channel+"  "+item["type"]+"  "+_description(item))
      if item.contains("time_ns") {
         gui.text_colored(to_str(item["time_ns"])+" ns"+(item.get("time_source","")=="" ? "" : " · "+item["time_source"]),"text_dim")
      }
   }
}

fn _draw_osc(dict state) {
   gui.separator()
   gui.text("OSC mapping · Preview only")
   state["osc_format"]=gui.combo_box("oscFormat","Format",["MIDI ,m","Integer arguments"],int(state.get("osc_format",0)))
   state["osc_address"]=gui.input_text("oscAddress","Address / prefix",state.get("osc_address","/notes"),"/notes")
   mut list choices=["Preserve channel"]
   for i in range(16) { choices=choices.append("Ch "+to_str(i+1)) }
   state["output_channel"]=gui.combo_box("outputChannel","Map output channel",choices,int(state.get("output_channel",-1))+1)-1
   def list latest=rows(state,int(state["filter_channel"]),state["filter_kind"],1)
   def str packet=latest.len>0 ? preview(state,latest.get(0,{})) : ""
   if !midi.osc_valid_address(state["osc_address"]) { gui.text_colored("Invalid OSC address","text_dim") }
   elif packet=="" { gui.text_colored("No matching MIDI event to encode","text_dim") }
   else {
      def dict decoded=midi.osc_decode(packet)
      gui.text(decoded.get("address","")+"  "+decoded.get("tags","")+"  ·  "+to_str(packet.len)+" bytes")
      ;; Wrap byte display in short rows, including on narrow panels.
      for i in range(0,min(packet.len,48),12) { gui.text_colored(_hex(slice(packet,i,min(packet.len,i+12))),"text_dim") }
      if packet.len>48 { gui.text_colored("…","text_dim") }
   }
   gui.text_colored("No OSC datagrams sent. Host output is explicit.","text_dim")
}

fn draw(dict state) {
   "Passive reusable panel. The caller supplies incoming events and owns I/O."
   gui.push_id("midiMonitor")
   gui.text("MIDI monitor")
   _draw_monitor(state)
   _draw_history(state)
   _draw_osc(state)
   gui.pop_id()
}

fn _demo_input(dict state) {
   def int ch=gui.combo_box("demoChannel","Simulated channel",_channel_labels(),int(state.get("demo_channel",0)))
   state["demo_channel"]=ch
   def int vel=gui.slider_int("velocity","Velocity",int(state.get("demo_velocity",100)),1,127)
   state["demo_velocity"]=vel
   def int pitch=gui.slider_int("pitch","Note",int(state.get("demo_pitch",60)),0,127)
   state["demo_pitch"]=pitch
   if gui.button("noteOn","Note on · "+_name(pitch)) { _=ingest(state,midi.note_on(ch,pitch,vel),true) }
   gui.same_line()
   if gui.button("noteOff","Note off") { _=ingest(state,midi.note_off(ch,pitch),true) }
   def int cc=gui.slider_int("demoCC","CC number",int(state.get("demo_cc",1)),0,127)
   state["demo_cc"]=cc
   def int value=gui.slider_int("demoValue","CC value",int(state.get("demo_value",64)),0,127)
   state["demo_value"]=value
   if gui.button("sendCC","Simulate CC") { _=ingest(state,midi.control_change(ch,cc,value),true) }
   def int wheel=gui.slider_int("demoBend","Pitch bend",int(state.get("demo_bend",0)),-8192,8191)
   state["demo_bend"]=wheel
   if gui.button("sendBend","Simulate bend") { _=ingest(state,midi.pitch_bend(ch,wheel),true) }
   gui.same_line()
   if gui.button("notesOff","All notes off") { _=ingest(state,midi.control_change(ch,123,0),true) }
}

fn draw_demo(dict state) {
   "Standalone simulated input + real monitor and OSC byte preview.
   Uses a private nested state ; no port discovery, audio or network activity."
   if !is_dict(state.get("midi_tools")) { state["midi_tools"]=create() }
   def dict monitor=state["midi_tools"]
   gui.push_id("midiTools")
   gui.text("MIDI tools")
   gui.text_colored("SIMULATED INPUT · No device or network access","text_dim")
   _demo_input(monitor)
   gui.separator()
   draw(monitor)
   gui.pop_id()
}
