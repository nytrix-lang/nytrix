;; A view of the actual DAW processing plan. Nodes are projections of the
;; project, not a second DSP graph. All changes go through the session.
module core.os.render.viewer.daw.modular(layer_controls,playback_controls,mode_switch,graph,draw,draw_source,soundfont_active,chain,set_chain,add_slot,move_slot,remove_slot,set_route,connect_route,remove_route,set_send,select_patch)
use core
use core.os.sound.daw.grid as grid
use core.math (min,max)
use core.str as str
use core.os.path as path
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.rack as rack
use core.os.sound.daw.modulation as mod
use core.os.render.viewer.daw.session as session
use core.os.render.viewer.daw.soundfont as sfui
use core.os.render.viewer.daw.graph as paint
use core.os.render.viewer.daw.effects as effects
use core.os.render.viewer.daw.waveforms as waveforms
use core.os.render.viewer.daw.design as design
use core.os.render.viewer.daw.modulation as preview
use core.os.render.viewer.toolkit.gui as gui

fn _track(dict s,int lane) dict { s["doc"]["tracks"].get(lane,{}) }

fn _valid_lane(int lane) bool { lane>=0 && lane<tl.TRACKS }

fn _field(int strip) str { strip==5 ? "voice_rack" : (strip==6 ? "send_rack" : "rack") }

fn chain(dict s,int lane,int strip) list {
   if !_valid_lane(lane) || strip<0 || strip>=rack.labels.len { return [] }
   strip==0 || strip>=5 ? _track(s,lane)[_field(strip)] : s["doc"]["buses"][strip-1]
}

fn set_chain(dict s,int lane,int strip,list slots) bool {
   if !_valid_lane(lane) || strip<0 || strip>=rack.labels.len || !rack.valid(slots,strip==5) { return false }
   if chain(s,lane,strip)==slots { return true }
   if strip==0 || strip>=5 {
      def track=_track(s,lane)
      track[_field(strip)]=slots
   }
   else { s["doc"]["buses"][strip-1]=slots }
   session.edit(s)
   true
}

fn add_slot(dict s,int lane,int strip,int kind=0) bool {
   if !_valid_lane(lane) || strip<0 || strip>=rack.labels.len || !effects.allowed(kind,strip==5) { return false }
   def slots=chain(s,lane,strip)
   if slots.len>=rack.slots { return false }
   ;; append may mutate its input. Validate the candidate before replacing
   ;; the live strip and before marking the project for publication.
   def list candidate=clone(slots)
   set_chain(s,lane,strip,candidate.append(effects.create(kind)))
}

fn move_slot(dict s,int lane,int strip,int index,int delta) bool {
   def slots=chain(s,lane,strip)
   def next=index+delta
   if index<0 || index>=slots.len || next<0 || next>=slots.len { return false }
   if next==index { return true }
   ;; Same in-place swap used by the Sound inspector. Reordering valid
   ;; processors cannot invalidate the per-slot schema.
   def item=slots[index]
   slots[index]=slots[next] slots[next]=item
   session.edit(s)
   true
}

fn remove_slot(dict s,int lane,int strip,int index) bool {
   def slots=chain(s,lane,strip)
   if index<0 || index>=slots.len { return false }
   set_chain(s,lane,strip,slice(slots,0,index)+slice(slots,index+1,slots.len))
}

fn set_route(dict s,int lane,int index,dict route) bool {
   if !_valid_lane(lane) { return false }
   def t=_track(s,lane)
   def old=t["routes"]
   if index<0 || index>old.len || index>=mod.limit { return false }
   if index<old.len {
      mut bool same=true
      for field in ["source","target","math","lane","rate","depth"] {
         if old[index].get(field)!=route.get(field) { same=false }
      }
      if same && int(old[index].get("polarity",0))==int(route.get("polarity",0)) { return true }
   }
   mut list next=[]
   for i in range(old.len) { next=next.append(i==index ? route : old[i]) }
   if index==old.len { next=next.append(route) }
   def probe={"routes":next,"mod_steps":t["mod_steps"],"envelope":t["envelope"]}
   if route.get("source")==4 && probe["envelope"].len==0 {
      probe["envelope"]=[[0.0,0.0,0.0,0.0],[0.2,1.0,1.0,1.0],[1.0,0.0,0.0,0.0]]
   }
   if !mod.valid(probe) { return false }
   t["routes"]=next t["envelope"]=probe["envelope"]
   session.edit(s)
   true
}

fn remove_route(dict s,int lane,int index) bool {
   if !_valid_lane(lane) { return false }
   def t=_track(s,lane)
   def routes=t["routes"]
   if index<0 || index>=routes.len { return false }
   t["routes"]=slice(routes,0,index)+slice(routes,index+1,routes.len)
   session.edit(s)
   true
}

;; Patch-bay connections select an existing pair rather than spending another
;; route slot. A new cable has a modest, explicit depth and is undoable.
fn connect_route(dict s,int lane,int source,int target,f64 depth=0.25) int {
   if !_valid_lane(lane) || source<0 || source>=mod.sources.len || target<0 || target>=mod.targets.len { return -1 }
   if soundfont_active(s,lane) || _native(s,lane)["instrument"].len>0 { return -1 }
   def list routes=_track(s,lane)["routes"]
   for i in range(routes.len) {
      if int(routes[i]["source"])==source && int(routes[i]["target"])==target { return i }
   }
   def int index=routes.len
   if set_route(s,lane,index,{"source":source,"target":target,"math":0,"lane":0,"rate":2.0,"depth":depth}) { return index }
   -1
}

fn set_send(dict s,int lane,int destination,f64 level) bool {
   if !_valid_lane(lane) || destination<0 || destination>=8 || destination==lane ||
   !(level>=0.0 && level<=1.0) { return false }
   def tracks=s["doc"]["tracks"]
   def sends=tracks[lane]["sends"]
   def old=sends[destination]
   if old==level { return true }
   sends[destination]=level
   if tl.order(tracks).len!=tl.TRACKS { sends[destination]=old return false }
   session.edit(s)
   true
}

fn select_patch(dict s,int lane,int patch) bool {
   if !_valid_lane(lane) || patch<0 || patch>=tl.patches.len { return false }
   def t=_track(s,lane)
   if patch==11 && t["sample"]=="" { return false }
   if patch==t["patch"] { return true }
   if patch==13 { return session.set_patch(s,lane,patch) }
   if t["patch"]==13 && !session.set_patch(s,lane,patch) { return false }
   t["patch"]=patch t["unison"]=patch==3 ? 5 : (patch==2 ? 2 : 1)
   session.edit(s)
   true
}

fn _node(str id,str label,str detail,str select="",str role="audio",f64 metric=-1.0) dict {
   {"id":id,"label":label,"detail":detail,"select":select=="" ? id : select,"role":role,"metric":metric}
}

fn _link(dict g,str source,str target,str kind="audio",str detail="") {
   g["edges"]=g["edges"].append({"from":source,"to":target,"kind":kind,"detail":detail})
}

;; Each chain occupies one or more rows, alternating direction at each
;; wrap. Connections always join adjacent real stages, even on a narrow panel.
fn _chain(dict g,list entries,int columns,list kinds=[],str section="") {
   if entries.len==0 { return }
   def int base=g.get("rows",0)
   if section!="" { g["sections"][to_str(base)]=section }
   for i in range(entries.len) {
      def node=entries[i]
      def int row=i/columns
      def int slot=i%columns
      node["row"]=base+row
      node["col"]=(row&1)==0 ? slot : columns-1-slot
      g["nodes"]=g["nodes"].append(node)
      if i>0 {
         _link(g,entries[i-1]["id"],node["id"],kinds.get(i-1,"audio"))
      }
   }
   g["rows"]=base+(entries.len+columns-1)/columns
}

fn _pct(any v) str { to_str(int(float(v)*100.0+0.5))+"%" }

fn _signed_pct(any v) str { to_str(int(float(v)*100.0))+"%" }

fn _rack_count(list slots) str { to_str(slots.len)+" / "+to_str(rack.slots)+" inserts" }

;; These overrides are published only by the pitched native oscillator
;; patches. Other sources retain their original algorithms.
def list _wave_names=["Original","Sine","Triangle","Saw","Pulse"]

fn _pitched(int patch) bool { patch>=1 && patch<=7 }

fn _native(dict s,int lane) dict {
   def list slots=session.insert_slots(s)
   mut dict instrument={}
   mut int track_count=0
   mut int master_count=0
   mut bool staged=false
   for entry in slots {
      def int voice=int(entry.get("track",-1))
      def int destination=int(entry.get("effect_track",-1))
      if voice==lane { instrument=entry }
      if destination>=0 { staged=true }
      if voice<0 && destination==lane { track_count+=1 }
      elif voice<0 && destination<0 { master_count+=1 }
   }
   {"instrument":instrument,"track_count":track_count,"master_count":master_count,"staged":staged,"configured":slots.len>0}
}

fn soundfont_active(dict s,int lane) bool {
   if !_valid_lane(lane) { return false }
   int(_track(s,lane)["patch"])==13 && _native(s,lane)["instrument"].len==0
}

fn _signal(dict s,int lane,dict g,int columns) {
   def t=_track(s,lane)
   def native=_native(s,lane)
   def int patch=t["patch"]
   mut list kinds=["control"]
   mut bool font=false
   mut list entries=[_node("notes","Note input","Keys · MIDI · clips","notes","control")]
   if native["instrument"].len>0 {
      def item=native["instrument"]
      entries=entries.append(_node("nativeVoice","Native instrument",path.basename(item["file"]),"native","plugin"))
      if !native["staged"] {
         ;; With no native track-effect buses, the instrument is mixed at
         ;; the device's master plug-in chain, outside the DAW voice rack.
         entries=entries.append(_node("nativeGain","Instrument gain","Track fader, pan and master gain","fader"))
         entries=entries.append(_node("nativeMaster","Native master","Device plug-in chain","native","plugin"))
         entries=entries.append(_node("device","Output","Audio device","output"))
         _chain(g,entries,columns,["control"],"Instrument to output")
         g["note"]="Configured native instrument enters the device master chain; the built-in voice stages are bypassed."
         return
      }
   } elif patch==13 {
      font=true
      def info=sfui.describe(s,lane)
      entries=entries.append(_node("soundfont","SoundFont",info["detail"],"soundfont",info["ready"] ? "audio" : "inactive"))
      kinds=kinds.append(info["ready"] ? "audio" : "inactive")
   } else {
      def int unison=patch==0 || patch==9 || patch==10 ? 1 : int(t["unison"])
      def str source=patch==0 ? "Kit" : (patch==11 ? "Sampler" : (patch==8 ? "Granular" : (patch==12 ? "Wavetable" : "Oscillator")))
      mut str description=tl.patches[patch]
      def int wave=int(t.get("osc_wave",0))
      if _pitched(patch) && wave>0 && wave<_wave_names.len { description+=" · "+_wave_names[wave] }
      if _pitched(patch) && int(t.get("layer_wave",0))>0 { description+=" + "+_wave_names[int(t["layer_wave"])] }
      if patch==11 && !t.get("one_shot",false) { description+=[""," · Loop"," · Ping pong"][int(t.get("sample_loop",0))] }
      entries=entries.append(_node("osc",source,description+" · "+to_str(unison)+" unison","osc","audio",float(unison)/8.0))
      entries=entries.append(_node("env","Amplitude","A "+to_str(int(float(t["attack"])*1000.0))+" ms · S "+_pct(t["sustain"]),"env","audio",float(t["sustain"])))
      mut str filter_detail=_pct(t["tone"])+" cutoff"
      if _pitched(patch) && float(t.get("filter_resonance",0.0))>0.0 { filter_detail+=" · "+_pct(t["filter_resonance"])+" res" }
      entries=entries.append(_node("cutoff","Low pass",filter_detail,"cutoff","audio",float(t["tone"])))
      entries=entries.append(_node("drive","Drive",_pct(t["drive"]),"drive","audio",float(t["drive"])))
      entries=entries.append(_node("voiceRack","Voice FX",_rack_count(t["voice_rack"]),"rack5","audio",float(t["voice_rack"].len)/float(rack.slots)))
      entries=entries.append(_node("sum","Voice sum",to_str(rack.poly_voices+rack.legacy_voices)+" voice slots","sum"))
   }
   if native["staged"] {
      entries=entries.append(_node("nativeTrack","Native track",to_str(native["track_count"])+" inserts · staged audio","native","plugin"))
   }
   entries=entries.append(_node("trackRack","Track FX",_rack_count(t["rack"]),"rack0","audio",float(t["rack"].len)/float(rack.slots)))
   entries=entries.append(_node("fader","Fader / pan",_pct(t["gain"])+" level","fader","audio",float(t["gain"])))
   entries=entries.append(_node("routing","Routing",["Master","Group A","Group B"][int(t["group"])],"routing"))
   _chain(g,entries,columns,kinds,font ? "SoundFont to track" : "Voice to track · actual processing order")
   if native["instrument"].len>0 { g["note"]="Native instrument uses the staged track path; built-in oscillator, envelope and voice FX are bypassed." }
   elif font { g["note"]="SoundFont uses its own envelopes, filters and generators. Track FX and sends remain active." }
}

fn _modulation(dict s,int lane,dict g) {
   def t=_track(s,lane)
   def routes=t["routes"]
   def bool font=soundfont_active(s,lane)
   def bool external=font || _native(s,lane)["instrument"].len>0
   for i in range(routes.len) {
      def r=routes[i]
      def id="mod"+to_str(i)
      def int source=int(r["source"])
      mut str detail=mod.operations[r["math"]]+" · "+_signed_pct(r["depth"])
      if source==5 { detail+=" · "+_track(s,int(r["lane"]))["name"] }
      def dict src=_node(id+"src",mod.sources[source],detail,id,external ? "inactive" : "modulation",abs(float(r["depth"])))
      src["source"]=source
      def dict dst=_node(id+"dst",mod.targets[r["target"]],external ? "Stored · inactive" : "Voice parameter",id,external ? "inactive" : "modulation")
      dst["target"]=int(r["target"])
      _chain(g,[src,dst],2,[external || float(r["depth"])==0.0 ? "inactive" : "modulation"],"Route "+to_str(i+1))
   }
   if font { g["note"]="Built-in voice modulation is inactive for SoundFont presets." }
   elif external { g["note"]="Stored voice modulation is inactive while the configured native instrument handles the notes." }
   elif routes.len==0 { g["note"]="No modulation routes. Add a source and target below." }
}

fn _routing(dict s,int lane,dict g,int columns) {
   def t=_track(s,lane)
   def native=_native(s,lane)
   if native["instrument"].len>0 && !native["staged"] {
      _chain(g,[_node("direct","Native instrument","Master plug-in path","native","plugin"),
            _node("master","Master chain","Configured native master FX","native","plugin"),
            _node("device","Output","Audio device","output")],columns,[],"Direct output")
      g["note"]="This native instrument is mixed outside the internal track sends and group buses."
      return
   }
   def int bus=t["group"]
   mut list direct=[_node("direct","Direct output",["Master","Group A","Group B"][bus],"routing")]
   if bus>0 {
      direct=direct.append(_node("group",rack.labels[bus],_rack_count(chain(s,lane,bus)),"rack"+to_str(bus)))
   }
   direct=direct.append(_node("masterRack","Master FX",_rack_count(chain(s,lane,4)),"rack4"))
   direct=direct.append(_node("master","Master gain",_pct(s["doc"]["master"]),"master","audio",float(s["doc"]["master"])))
   if native["master_count"]>0 { direct=direct.append(_node("nativeMaster","Native master",to_str(native["master_count"])+" configured inserts","native","plugin")) }
   direct=direct.append(_node("device","Output","Audio device","output"))
   _chain(g,direct,columns,[],"Direct output")
   def tap=t["pre"] ? "Pre fader" : "Post fader"
   ;; The delay-send rack sees the send level, followed by the shared delay
   ;; and delay-return strip. A zero send is editable, but has no active edge.
   def send_kind=float(t["send"])>0.0 ? "audio" : "inactive"
   _chain(g,[_node("delayTap",tap,"Delay send "+_pct(t["send"]),"delayLevel"),
         _node("delaySendFX","Send FX",_rack_count(t["send_rack"]),"rack6"),
         _node("delay","Delay",to_str(int(s["doc"]["delay_ms"]))+" ms","delay"),
         _node("delayReturn","Delay return",_rack_count(chain(s,lane,3)),"rack3"),
         _node("delayMix","Master sum","Mixes into master before its FX","rack4")],columns,[send_kind,send_kind,send_kind,send_kind],"Delay send")
   def list sends=t["sends"]
   for i in range(8) {
      if i==lane || float(sends[i])<=0.0 { continue }
      def id="aux"+to_str(i)
      def label=i<tl.TRACKS ? _track(s,i)["name"] : rack.labels[i-5]
      _chain(g,[_node(id+"src",tap,_pct(sends[i])+" auxiliary send",id,"audio",float(sends[i])),
            _node(id+"dst",label,i<tl.TRACKS ? "Before destination track FX" : "Group bus",id)],columns,[],"Auxiliary "+to_str(i+1))
   }
}

fn _rack(dict s,int lane,dict g,int strip,int columns) {
   def list slots=chain(s,lane,strip)
   def bool inactive=strip==5 && soundfont_active(s,lane)
   mut list entries=[_node("rackIn","Input",rack.labels[strip],"rackInput",inactive ? "inactive" : "audio")]
   mut list kinds=[]
   for i in range(slots.len) {
      def slot=slots[i]
      def id="slot"+to_str(i)
      def bypass=slot["bypass"] || float(slot["mix"])==0.0
      def detail=inactive ? "Inactive for SoundFont" : (bypass ? "Bypassed · dry signal" : rack.routes[int(slot.get("route",0))]+" · "+_pct(slot["mix"])+" mix")
      def dict node=_node(id,rack.kinds[slot["kind"]],detail,id,inactive || bypass ? "inactive" : "audio",inactive ? -1.0 : (bypass ? 0.0 : float(slot["mix"])))
      node["processor"]=int(slot["kind"])
      node["order"]=i+1
      entries=entries.append(node)
      kinds=kinds.append(inactive ? "inactive" : "audio")
   }
   entries=entries.append(_node("rackOut","Output","Next stage in "+rack.labels[strip],"rackOutput",inactive ? "inactive" : "audio"))
   kinds=kinds.append(inactive ? "inactive" : "audio")
   _chain(g,entries,columns,kinds,inactive ? "Stored voice inserts · inactive" : "Insert order")
   if inactive { g["note"]="SoundFont presets bypass the per-voice rack. Use Track FX for this instrument." }
}

;; Grid uses the serialized port IDs directly, including in drag payloads.
fn _grid_append(dict g,dict n,int port) {
   def int i=g["nodes"].len
   n["row"]=i/g["columns"]
   n["col"]=i%g["columns"]
   if port>=0 { n["port"]=port }
   g["nodes"]=g["nodes"].append(n)
   g["rows"]=n["row"]+1
}

fn _grid_port(int port) str { "wire"+to_str(port) }

fn _grid_nodes(dict s,int lane,dict g) {
   g["patch"]=true
   if soundfont_active(s,lane) || _native(s,lane)["instrument"].len>0 {
      g["note"]="Select a built-in voice or sampler to patch its audio."
      return
   }
   def list rows=_track(s,lane).get("grid",[])
   def list details=["Full mix","Raw source",int(_track(s,lane).get("layer_wave",0))>0 ? "Oscillator" : "Off","Envelope","Note on","Key pitch"]
   for i in range(6) {
      _grid_append(g,_node(_grid_port(i),grid.inputs[i],details[i],"",i==3 || i==4 ? "control" : "audio"),i)
   }
   for i in range(rows.len) {
      def row=rows[i]
      def int op=int(row[0])
      def str id=_grid_port(6+i)
      def str a=row[1]<6 ? grid.inputs[row[1]] : "#"+to_str(row[1]-5)
      def str b=row[2]<6 ? grid.inputs[row[2]] : "#"+to_str(row[2]-5)
      def str detail=grid.dual(op) ? a+" + "+b : a+" · "+_pct(row[3])
      _grid_append(g,_node(id,to_str(i+1)+" · "+grid.operators[op],detail,"","modulation",float(row[3])),6+i)
      _link(g,_grid_port(row[1]),id)
      if grid.dual(op) { _link(g,_grid_port(row[2]),id,"modulation") }
   }
   _grid_append(g,_node("patchOut","Voice out",rows.len==0 ? "Direct" : "From "+to_str(rows.len)),-1)
   _link(g,_grid_port(rows.len==0 ? 0 : 5+rows.len),"patchOut")
}

fn _grid_controls(dict s,int lane,str picked) {
   def t=_track(s,lane)
   def list rows=t.get("grid",[])
   def int index=str.startswith(picked,"wire") ? str.atoi(str._substr(picked,4,picked.len))-6 : -7
   if index>=0 && index<rows.len {
      def row=rows[index]
      def int op=gui.combo_box("operator","Module",grid.operators,int(row[0]))
      mut list options=slice(grid.inputs,0,6)
      for j in range(index) { options=options.append(to_str(j+1)+" · "+grid.operators[rows[j][0]]) }
      mut list next=slice(row,0,4)
      next[0]=op
      for j in [1,2] {
         if j==2 && !grid.dual(op) { break }
         next[j]=gui.combo_box("in"+to_str(j),j==1 ? "Input A" : "Input B",options,int(row[j]))
         def drop=gui.drop_target("gridAudio")
         if is_dict(drop) {
            if drop.get("lane")==lane && drop.get("port",-1)>=0 && drop["port"]<options.len { next[j]=drop["port"] }
            else { gui.toast("Choose a source or an earlier module.",true) }
            gui.cancel_drag()
         }
      }
      def f64 k=float(row[3])
      def str label=op==8 ? "Harmonic "+to_str(1+int(k*15.0+0.5)) : (op==9 ? str.to_fixed(0.05+19.95*k*k,2)+" Hz" : "Amount")
      next[3]=gui.slider_float("gridAmount",label,k,0.0,1.0)
      if gui.button("gridRemove","Remove module",gui.remaining_w()) {
         session.update(s,t,"grid",grid.disconnect(rows,index))
         s["synth_node"]="patchOut"
         return
      }
      if next[0]!=row[0] || next[1]!=row[1] || next[2]!=row[2] || next[3]!=k {
         rows[index]=next
         session.edit(s)
      }
   } else {
      gui.text_colored("Last module feeds the voice output.","text_dim")
      if index== -4 && !_pitched(t["patch"]) { gui.text_colored("Layer B needs a pitched source.","text_dim") }
      elif index== -4 { layer_controls(s,t) }
   }
   if rows.len<grid.limit {
      def int choice=gui.combo_box("gridType","New module",grid.operators,int(s.get("grid_type",0)))
      s["grid_type"]=choice
      if gui.button("gridAdd","+ Add "+grid.operators[choice],gui.remaining_w()) {
         def int src=index>= -6 && index<rows.len ? index+6 : (rows.len==0 ? 0 : 5+rows.len)
         def list copy=slice(rows,0,rows.len)
         t["grid"]=copy.append([choice,src,5,0.5])
         session.edit(s)
         s["synth_node"]=_grid_port(rows.len+6)
         return
      }
   }
   if rows.len==0 {
      gui.layout_row([0.0,0.0],4.0*gui.scale())
      def bool shimmer=gui.button("shimmer","Shimmer",0.0)
      def bool bell=gui.button("bell","FM bell",0.0)
      if shimmer || bell {
         t["grid"]=shimmer ? [[5,0,0,0.28],[9,6,0,0.43],[0,0,7,0.32]] : [[7,3,5,0.62],[6,6,0,0.18],[0,0,7,0.74]]
         s["synth_node"]="wire6"
         session.edit(s)
      }
   }
}

fn graph(dict s,int lane,int view=0,int strip=0,int columns=3) dict {
   def int cols=view==1 ? 2 : min(4,max(2,columns))
   def g={"nodes":[],"edges":[],"rows":0,"columns":cols,"sections":{},"note":""}
   if !_valid_lane(lane) || view<0 || view>4 || strip<0 || strip>=rack.labels.len { return g }
   if view==0 { _signal(s,lane,g,cols) }
   elif view==1 { _modulation(s,lane,g) }
   elif view==2 { _routing(s,lane,g,cols) }
   elif view==4 { _grid_nodes(s,lane,g) }
   else { _rack(s,lane,g,strip,cols) }
   g
}

fn _wire_role(str role) str {
   role=="control" ? "info" : (role=="modulation" ? "accent" : (role=="plugin" ? "warn" : (role=="inactive" ? "text_faint" : "ok")))
}

fn _rect(dict n,f64 x,f64 y,f64 width,f64 height,f64 gap,list tops) list {
   [x+float(n["col"])*(width+gap),y+float(tops[n["row"]]),width,height]
}

;; Wires join the actual entry/exit edge of each card. Control and inactive
;; links are also dashed so the graph does not depend on color alone.
fn _segment(f64 x,f64 y,f64 length,bool horizontal,str kind,f64 z) {
   if length<=0.0 { return }
   def c=gui.theme_color(_wire_role(kind))
   def f64 t=max(1.0,1.8*z)
   if kind=="control" || kind=="inactive" {
      mut f64 at=0.0
      mut list dashes=[]
      while at<length {
         def f64 dash=min(3.5*z,length-at)
         if horizontal { dashes=dashes.append([x+at,y,x+at+dash,y]) }
         else { dashes=dashes.append([x,y+at,x,y+at+dash]) }
         at+=7.0*z
      }
      _=paint.segments(dashes,c,t)
   } elif horizontal { _=paint.line(x,y,x+length,y,c,t) }
   else { _=paint.line(x,y,x,y+length,c,t) }
}

fn _terminal(f64 x,f64 y,str kind,f64 z) {
   ;; A colored ring surrounds a recessed socket. The inner core is the
   ;; actual cable color, distinct from the card and the focus outline.
   def list ink=gui.theme_color(_wire_role(kind))
   _=paint.handle(x,y,5.0*z,gui.theme_color("window"),ink)
   _=paint.rounded([x-1.6*z,y-1.6*z,3.2*z,3.2*z],1.6*z,ink)
}

fn _arrow(f64 x,f64 y,int dx,int dy,str kind,f64 z) {
   def c=gui.theme_color(_wire_role(kind))
   def f64 back=4.5*z
   def f64 side=3.0*z
   if dx!=0 { _=paint.stroke([[x-float(dx)*back,y-side],[x,y],[x-float(dx)*back,y+side]],c,1.7*z) }
   else { _=paint.stroke([[x-side,y-float(dy)*back],[x,y],[x+side,y-float(dy)*back]],c,1.7*z) }
}

;; Route long patch cords through the gutters so intermediate modules
;; never cover the middle of a connection. The two inputs have separate jacks.
fn _patch_wire(list a,list b,str kind,f64 z,f64 gap,bool pins) {
   def bool second=kind=="modulation"
   def f64 x=float(a[0])+float(a[2])*0.5
   def f64 y=float(a[1])+float(a[3])
   def f64 u=float(b[0])+float(b[2])*(second ? 0.65 : 0.35)
   def f64 v=float(b[1])
   def f64 lane=second ? 14.0*z : 7.0*z
   def f64 gutter=float(a[0])+float(a[2])+gap*(second ? 0.72 : 0.30)
   if pins {
      _terminal(x,y,kind,z)
      _terminal(u,v,kind,z)
      return
   }
   def list ink=gui.theme_color(_wire_role(kind))
   if v>y && v-y<25.0*z {
      _=paint.curve(x,y,x,y+lane,u,v-lane,u,v,ink,1.9*z)
   } else {
      def f64 start=y+lane,finish=v-lane
      _=paint.stroke([[x,y],[x,start],[gutter,start],[gutter,finish],[u,finish],[u,v]],ink,1.8*z)
   }
}

fn _wire(list a,list b,str kind,f64 z) {
   def f64 ax=float(a[0])+float(a[2])*0.5
   def f64 ay=float(a[1])+float(a[3])*0.5
   def f64 bx=float(b[0])+float(b[2])*0.5
   def f64 by=float(b[1])+float(b[3])*0.5
   if ay==by {
      def f64 from=ax<bx ? float(a[0])+float(a[2]) : float(a[0])
      def f64 to=ax<bx ? float(b[0]) : float(b[0])+float(b[2])
      def int dx=ax<bx ? 1 : -1
      if kind=="control" || kind=="inactive" {
         _segment(min(from,to),ay,abs(to-from),true,kind,z)
      } else {
         def f64 d=abs(to-from)*0.42
         def f64 bend=4.0*z
         _=paint.curve(from,ay,from+float(dx)*d,ay+bend,to-float(dx)*d,ay+bend,to,ay,gui.theme_color("window"),4.5*z)
         _=paint.curve(from,ay,from+float(dx)*d,ay+bend,to-float(dx)*d,ay+bend,to,ay,gui.theme_color(_wire_role(kind)),2.3*z)
      }
      _arrow((from+to)*0.5+float(dx)*2.0*z,ay+(kind=="control" || kind=="inactive" ? 0.0 : 3.0*z),dx,0,kind,z)
   } else {
      def f64 from=float(a[1])+float(a[3])
      def f64 to=float(b[1])
      def f64 mid=(from+to)*0.5
      _segment(ax,from,mid-from,false,kind,z)
      if ax!=bx { _segment(min(ax,bx),mid,abs(bx-ax),true,kind,z) }
      _segment(bx,mid,to-mid,false,kind,z)
      _arrow(bx,(mid+to)*0.5+2.0*z,0,1,kind,z)
   }
}

fn _ports(list a,list b,str kind,f64 z) {
   def f64 ax=float(a[0])+float(a[2])*0.5,ay=float(a[1])+float(a[3])*0.5
   def f64 bx=float(b[0])+float(b[2])*0.5,by=float(b[1])+float(b[3])*0.5
   if ay==by {
      _terminal(ax<bx ? float(a[0])+float(a[2]) : float(a[0]),ay,kind,z)
      _terminal(ax<bx ? float(b[0]) : float(b[0])+float(b[2]),by,kind,z)
   } else {
      _terminal(ax,float(a[1])+float(a[3]),kind,z)
      _terminal(bx,float(b[1]),kind,z)
   }
}

fn _selected(dict s,dict g) int {
   def list nodes=g["nodes"]
   if nodes.len==0 { return -1 }
   def str previous=to_str(s.get("synth_node",""))
   def str prior=previous=="" ? (int(s.get("synth_graph",0))==0 ? "osc" : (int(s.get("synth_graph",0))==3 ? "slot0" : "")) : previous
   for i in range(nodes.len) { if nodes[i]["select"]==prior || nodes[i]["id"]==prior { return i } }
   if g.get("patch",false) { return nodes.len-1 }
   if int(s.get("synth_graph",0))==0 {
      for i in range(nodes.len) { if nodes[i]["select"]=="native" || nodes[i]["select"]=="soundfont" { return i } }
   }
   0
}

fn _node_style() dict {
   def hidden=[0.0,0.0,0.0,0.0]
   def transparent={"background":hidden,"border":hidden,"text":hidden}
   {"active":transparent,"hovered":transparent,"pressed":transparent}
}

fn _paint_card(list rect,bool active,bool hover,bool focus,str role,f64 z) {
   def surface=gui.theme_color("surface")
   def accent=gui.theme_color("accent")
   def ink=gui.theme_color(role)
   def border=focus ? gui.theme_color("text") : (active ? accent : (hover ? ink : gui.theme_color("border")))
   def fill=design.blend(surface,active ? accent : ink,active ? (hover ? 0.23 : 0.15) : (hover ? 0.10 : 0.04))
   def f64 inset=focus ? 2.0*z : max(1.0,z)
   _=paint.panel(rect,border,6.0*z)
   _=paint.panel([float(rect[0])+inset,float(rect[1])+inset,max(1.0,float(rect[2])-2.0*inset),max(1.0,float(rect[3])-2.0*inset)],fill,5.0*z)
}

;; Original small line glyphs identify stage types without requiring an
;; asset lookup or a font with particular symbol coverage.
fn _stage_icon(dict n,f64 x,f64 y,f64 z,list ink) {
   def str id=n["id"]
   def str role=n["role"]
   if n.contains("processor") {
      _=paint.stroke([[x,y+3.0*z],[x+10.0*z,y+3.0*z]],ink,z)
      _=paint.stroke([[x,y+8.0*z],[x+10.0*z,y+8.0*z]],ink,z)
      _=paint.handle(x+3.0*z,y+3.0*z,1.8*z,ink,ink)
      _=paint.handle(x+7.0*z,y+8.0*z,1.8*z,ink,ink)
   } elif id=="notes" {
      _=paint.stroke([[x,y+10.0*z],[x,y+1.0*z],[x+10.0*z,y+1.0*z],[x+10.0*z,y+10.0*z],[x,y+10.0*z]],ink,z)
      _=paint.line(x+3.0*z,y+1.0*z,x+3.0*z,y+6.0*z,ink,z)
      _=paint.line(x+7.0*z,y+1.0*z,x+7.0*z,y+6.0*z,ink,z)
   } elif id=="env" || n.contains("source") {
      _=paint.stroke([[x,y+9.0*z],[x+3.0*z,y+1.0*z],[x+7.0*z,y+6.0*z],[x+10.0*z,y+6.0*z]],ink,1.4*z)
   } elif id=="cutoff" {
      _=paint.stroke([[x,y+2.0*z],[x+4.0*z,y+2.0*z],[x+7.0*z,y+5.0*z],[x+10.0*z,y+10.0*z]],ink,1.4*z)
   } elif id=="osc" || id=="soundfont" {
      _=paint.stroke([[x,y+5.0*z],[x+2.0*z,y+1.0*z],[x+5.0*z,y+9.0*z],[x+8.0*z,y+1.0*z],[x+10.0*z,y+5.0*z]],ink,1.4*z)
   } elif n.contains("target") || role=="plugin" {
      _=paint.handle(x+5.0*z,y+5.0*z,4.0*z,gui.theme_color("surface"),ink)
      _=paint.handle(x+5.0*z,y+5.0*z,1.2*z,ink,ink)
   } else {
      _=paint.stroke([[x,y+5.0*z],[x+10.0*z,y+5.0*z]],ink,1.4*z)
      _=paint.stroke([[x+6.0*z,y+1.0*z],[x+10.0*z,y+5.0*z],[x+6.0*z,y+9.0*z]],ink,1.4*z)
   }
}

fn _canvas(dict s,dict g,f64 scale,bool compact=false) str {
   def list nodes=g["nodes"]
   if nodes.len==0 { s["synth_node"]="" return "" }
   ;; Keep the same graph topology and hit targets, but spend less width on
   ;; gutters when a dock leaves the flow pane particularly narrow.
   def bool narrow=gui.remaining_w()<440.0*scale
   def f64 gap=(narrow ? 16.0 : 24.0)*scale
   def bool patch=g.get("patch",false)
   def f64 margin=(patch ? 20.0 : (narrow ? 6.0 : 10.0))*scale
   def f64 vertical=20.0*scale
   def int cols=g["columns"]
   def int rows=int(g["rows"])
   def sections=g["sections"]
   def f64 heading=24.0*scale
   def f64 available=max(1.0,gui.remaining_h()-margin*2.0-heading*float(sections.len)-vertical*float(max(0,rows-1))-34.0*scale)
   def f64 h=min(80.0*scale,max(58.0*scale,available/float(max(1,rows))))
   def f64 w=max(1.0,(gui.remaining_w()-float(cols-1)*gap-2.0*margin)/float(cols))
   def f64 row_h=h+vertical
   mut list tops=[]
   mut f64 total=margin
   for row in range(rows) {
      if sections.contains(to_str(row)) { total+=heading }
      tops=tops.append(total)
      total+=row_h
   }
   total+=margin-vertical
   gui.spacer_px(total)
   def bounds=gui.last_item_rect()
   def f64 x=float(bounds[0])+margin
   def f64 y=float(bounds[1])
   def bg=design.blend(gui.theme_color("window"),gui.theme_color("surface"),0.34)
   _=paint.panel(bounds,gui.theme_color("border"),8.0*scale)
   _=paint.panel([float(bounds[0])+scale,y+scale,max(1.0,float(bounds[2])-2.0*scale),max(1.0,total-2.0*scale)],bg,7.0*scale)
   def grid_rect=[x,y+margin,max(1.0,float(bounds[2])-2.0*margin),max(1.0,total-2.0*margin)]
   _=paint.grid(grid_rect,max(1,int(float(grid_rect[2])/(32.0*scale))),max(1,int(float(grid_rect[3])/(32.0*scale))),gui.theme_color_u32("text_dim",0.035),4,gui.theme_color_u32("text_dim",0.06))
   def rects={}
   for row in range(tops.len) {
      if sections.contains(to_str(row)) {
         gui.paint_text(x,y+float(tops[row])-22.0*scale,sections[to_str(row)],gui.theme_color("text_dim"),true)
      }
   }
   for n in nodes { rects[n["id"]]=_rect(n,x,y,w,h,gap,tops) }
   for edge in g["edges"] {
      if patch { _patch_wire(rects[edge["from"]],rects[edge["to"]],edge["kind"],scale,gap,false) }
      else { _wire(rects[edge["from"]],rects[edge["to"]],edge["kind"],scale) }
   }
   mut int selected=_selected(s,g)
   def hit_style=_node_style()
   for i in range(nodes.len) {
      def dict n=nodes[i]
      def rect=rects[n["id"]]
      def role=_wire_role(n["role"])
      def bool active=n["select"]==nodes[selected]["select"]
      if gui.button_at("node_"+n["id"],"",rect,hit_style,false,active,false,n["label"]+" · "+n["detail"]) {
         selected=i
         if compact { s["synth_edit"]=true s["synth_scroll_reset"]=true }
      }
      if n.contains("port") { _=gui.drag_source("gridAudio",{"port":n["port"],"lane":int(s.get("synth_lane",0))},n["label"]) }
      if n.contains("source") && n["role"]!="inactive" {
         def int source=int(n["source"])
         if gui.drag_source("daw_mod_source",{"source":source},"Patch "+mod.sources[source]) { s["synth_patch_source"]=source }
      }
      _paint_card(rect,n["select"]==nodes[selected]["select"],gui.item_hovered(),gui.focused_id()==gui.last_item_id(),role,scale)
      _=gui.tooltip(n["detail"])
      def f64 tx=float(rect[0])+12.0*scale,ty=float(rect[1])+8.0*scale
      def list ink=gui.theme_color(role)
      _stage_icon(n,tx,ty+3.0*scale,scale,ink)
      gui.push_clip_rect([tx,ty,max(1.0,w-22.0*scale),h-12.0*scale])
      gui.paint_text(tx+16.0*scale,ty,n["label"],gui.theme_color(n["role"]=="inactive" ? "text_dim" : "text"))
      gui.paint_text(tx,ty+20.0*scale,n["detail"],gui.theme_color("text_dim"),true)
      def f64 metric=float(n.get("metric",-1.0))
      if metric>=0.0 {
         def f64 track_w=max(1.0,w-28.0*scale)
         def f64 meter_y=float(rect[1])+h-11.0*scale
         _=paint.rounded([tx,meter_y,track_w,3.0*scale],1.5*scale,gui.theme_color("border"))
         if metric>0.0 { _=paint.rounded([tx,meter_y,track_w*min(1.0,metric),3.0*scale],1.5*scale,gui.theme_color(role)) }
      }
      gui.pop_clip_rect()
   }
   for edge in g["edges"] {
      if patch { _patch_wire(rects[edge["from"]],rects[edge["to"]],edge["kind"],scale,gap,true) }
      else { _ports(rects[edge["from"]],rects[edge["to"]],edge["kind"],scale) }
   }
   def dict picked_node=nodes[selected]
   def str picked=to_str(picked_node["select"])
   s["synth_node"]=picked
   picked
}

fn _slider(dict s,dict t,str field,str label,f64 lo=0.0,f64 hi=1.0) {
   session.update(s,t,field,gui.slider_float(field,label,float(t.get(field,0.0)),lo,hi))
}

fn _optional_slider(dict s,dict t,str field,str label,f64 fallback=0.0,f64 lo=0.0,f64 hi=1.0) {
   ;; Old projects need not materialize optional oscillator fields just by
   ;; opening an inspector. Write through session history only on an edit.
   def f64 value=float(t.get(field,fallback))
   def f64 next=gui.slider_float(field,label,value,lo,hi)
   if next!=value { session.update(s,t,field,next) }
}

;; Both the compact panel and the graph edit the same optional parameters.
fn _motion_link(dict s,int target,str label,f64 depth) {
   def int lane=int(s["track"])
   def list routes=_track(s,lane)["routes"]
   def int existing=_pair_index(routes,0,target)
   gui.begin_disabled(existing<0 && routes.len>=mod.limit)
   if gui.button("layer_lfo"+to_str(target),(existing<0 ? "+ " : "")+label,0.0) {
      def int index=connect_route(s,lane,0,target,depth)
      if index>=0 {
         s["synth_front"]=false
         _show_view(s,1,0,"mod"+to_str(index))
      }
   }
   gui.tooltip((existing<0 ? "Connect a sine LFO to " : "Edit the sine LFO on ")+mod.targets[target])
   gui.end_disabled()
}

fn layer_controls(dict s,dict t) {
   def int old=int(t.get("layer_wave",0))
   def int wave=gui.combo_box("layer_wave","Oscillator B",["Off","Sine","Triangle","Saw","Pulse"],old)
   if wave!=old {
      if old==0 && float(t.get("layer_mix",0.0))==0.0 { t["layer_mix"]=0.35 }
      session.update(s,t,"layer_wave",wave)
   }
   if wave==0 {
      if int(t.get("osc_wave",0))==4 { _motion_link(s,9,"Pulse motion",0.20) }
      return
   }
   def int mode=int(t.get("layer_mode",0))
   def int next=gui.combo_box("layer_mode","Combine",["Crossfade","Ring multiply","Clipped sum"],mode)
   if next!=mode { session.update(s,t,"layer_mode",next) }
   _optional_slider(s,t,"layer_mix","Osc B mix")
   def f64 tune=float(t.get("layer_tune",0.0))
   def f64 pitch=gui.drag_float("layer_tune","B · semitones",tune,0.01,-36.0,36.0,2)
   if pitch!=tune { session.update(s,t,"layer_tune",pitch) }
   gui.layout_row([0.0,0.0,0.0,0.0],3.0*gui.scale())
   for interval in [-12,0,7,12] {
      if gui.button("tune"+to_str(interval),to_str(interval),0.0) { session.update(s,t,"layer_tune",float(interval)) }
      gui.tooltip("Tune oscillator B to "+to_str(interval)+" semitones")
   }
   if wave==4 && int(t.get("osc_wave",0))!=4 { _optional_slider(s,t,"pulse_width","Pulse width",0.5,0.05,0.95) }
   if gui.remaining_w()>=245.0*gui.scale() { gui.layout_row([0.0,0.0],4.0*gui.scale()) }
   _motion_link(s,8,"Mix LFO",0.23)
   _motion_link(s,10,"Vibrato",0.012)
   if wave==4 || int(t.get("osc_wave",0))==4 { _motion_link(s,9,"Pulse motion",0.20) }
}

fn playback_controls(dict s,dict t) {
   def int patch=int(t["patch"])
   if patch==11 {
      session.update(s,t,"one_shot",gui.checkbox("oneShot","One shot",t["one_shot"]))
      if !t["one_shot"] {
         def int old=int(t.get("sample_loop",0))
         def int mode=gui.combo_box("sample_loop","While held",["Play once","Loop selection","Ping pong"],old)
         if mode!=old { session.update(s,t,"sample_loop",mode) }
      }
      _slider(s,t,"stretch","Stretch",0.25,4.0)
   }
   if patch==8 || (patch==11 && (float(t["stretch"])!=1.0 || t["warp_markers"].len>0)) {
      _optional_slider(s,t,"grain_ms","Grain length · ms",64.0,8.0,240.0)
   }
   if patch==8 && t["sample"]!="" { _optional_slider(s,t,"grain_scan","Scan speed",0.45,0.0,2.0) }
}

fn _pairs(dict s,dict t,list specs) {
   def wide=gui.remaining_w()>=300.0*gui.scale()
   if wide { gui.begin_columns(2,10.0*gui.scale()) }
   for i in range(specs.len) {
      if wide && i>0 { gui.next_column() }
      def spec=specs[i]
      _slider(s,t,spec[0],spec[1],float(spec.get(2,0.0)),float(spec.get(3,1.0)))
   }
   if wide { gui.end_columns() }
}

fn _show_view(dict s,int view,int strip=0,str node="") {
   s["synth_graph"]=view s["synth_strip"]=strip s["synth_node"]=node
   s["synth_edit"]=node!="" s["synth_scroll_reset"]=true
}

fn _sound_inspector(dict s,int lane,int panel=0) {
   ;; A closed desktop dock also sets narrow, so its current visibility is
   ;; not a reliable indication of whether the inspector fits beside us.
   _=session.select_track(s,lane)
   s["inspector_page"]=panel
   s["last_workspace"]=7
   s["inspector_open"]=true
   if s.get("can_dock",false) {
      s["tab"]=7
      _=gui.focus_window("instrument")
   } else { s["tab"]=6 }
}

fn draw_source(dict s,int lane,str label="Instrument source") {
   if !_valid_lane(lane) { return }
   def t=_track(s,lane)
   def native=_native(s,lane)
   if native["instrument"].len>0 {
      if gui.button("sourceNative","Native · "+path.basename(native["instrument"]["file"]),gui.remaining_w(),gui._labelled_h(label)) { _sound_inspector(s,lane,2) }
      gui.tooltip("Open the configured native instrument")
      return
   }
   def int prior=t["patch"]
   def int patch=gui.combo_box("sourceType",label,tl.patches,prior)
   gui.tooltip("Choose the sound source on this track")
   if patch!=prior {
      if select_patch(s,lane,patch) {
         session.release_keys(s)
         s["synth_pointer_capture"]=false s["synth_mouse"]=-1
         _show_view(s,0,0,patch==13 ? "soundfont" : "osc")
         s["synth_presets"]=false
      } elif patch==13 {
         _=sfui.request_import(s,lane)
      } else {
         gui.toast("Choose an audio file to use the sampler",true)
         _sound_inspector(s,lane)
      }
   }
}

fn _target_modulation(dict s,int lane,int target) {
   def list routes=_track(s,lane)["routes"]
   mut int index=-1
   for i in range(routes.len) {
      if routes[i]["target"]==target { index=i break }
   }
   if index>=0 {
      if gui.button("routes","Edit "+mod.targets[target]+" modulation") { _show_view(s,1,0,"mod"+to_str(index)) }
   } elif routes.len<mod.limit {
      if gui.button("routes","Add "+mod.targets[target]+" modulation") {
         if set_route(s,lane,routes.len,{"source":0,"target":target,"math":0,"lane":0,"rate":2.0,"depth":0.0}) {
            _show_view(s,1,0,"mod"+to_str(routes.len))
         }
      }
   } elif gui.button("routes","Edit modulation routes") { _show_view(s,1) }
}

fn _parameter_section(str label) {
   gui.spacing(1.0)
   gui.text_colored(label,"text")
}

fn _envelope_preview(dict t,int lane) {
   def z=gui.scale()
   ;; A parameter-space drawing of the ADSR curve with a fixed illustrative
   ;; hold; it deliberately does not pretend to be a captured waveform.
   def r=gui.grid_canvas("envShape","ADSR · short hold preview",0.0,94.0*z,24.0*z,4)
   def f64 attack=max(0.001,float(t["attack"]))
   def f64 decay=max(0.001,float(t["decay"]))
   def f64 sustain=float(t["sustain"])
   def f64 release=max(0.001,float(t["release"]))
   def f64 hold=0.16
   def f64 total=attack+decay+hold+release
   def f64 x=float(r[0])+8.0*z,y=float(r[1])+23.0*z
   def f64 w=max(1.0,float(r[2])-16.0*z),h=max(1.0,float(r[3])-31.0*z)
   mut list points=[]
   for value in [[0.0,0.0],[attack,1.0],[attack+decay,sustain],[attack+decay+hold,sustain],[total,0.0]] {
      points=points.append([x+w*float(value[0])/total,y+h*(1.0-float(value[1]))])
   }
   paint.begin_clip(r)
   _=paint.stroke(points,design.track_color(lane),2.0*z)
   paint.end_clip()
}

fn _rack_summary(dict s,int lane,int strip) {
   def slots=chain(s,lane,strip)
   gui.text_colored(_rack_count(slots),"text_dim")
   for i in range(slots.len) {
      def fx=slots[i]
      def label=to_str(i+1)+". "+rack.kinds[fx["kind"]]+(fx["bypass"] ? " · Bypassed" : " · "+_pct(fx["mix"]))
      if gui.button("rackJump"+to_str(i),label,gui.remaining_w()) { _show_view(s,3,strip,"slot"+to_str(i)) }
   }
   if gui.button("openRack",slots.len==0 ? "Add processor" : "Open "+rack.labels[strip]+" rack",gui.remaining_w()) {
      _show_view(s,3,strip,slots.len==0 ? "rackInput" : "slot0")
   }
}

fn _signal_controls(dict s,int lane,str node) {
   def t=_track(s,lane)
   def song=s["doc"]
   if node=="notes" {
      gui.property_row("noteTrack","Audition track",t["name"])
      gui.property_row("noteInput","Input","Keys / MIDI / clips")
      gui.property_row("noteArm","Recording",s.get("arm",-1)==lane ? "Armed" : "Not armed")
      if gui.button("osc_edit","Edit sound source",gui.remaining_w()) {
         s["synth_node"]=_native(s,lane)["instrument"].len>0 ? "native" : (int(t["patch"])==13 ? "soundfont" : "osc")
      }
   } elif node=="soundfont" {
      sfui.draw(s,lane)
      _parameter_section("Track processing")
      if gui.remaining_w()>=260.0*gui.scale() { gui.layout_row([0.0,0.0],5.0*gui.scale()) }
      if gui.button("sfTrackRack","Track FX",0.0) { _show_view(s,3,0,"slot0") }
      if gui.button("sfRouting","Routing",0.0) { _show_view(s,2,0,"routing") }
      gui.finish_layout_row()
      if gui.button("sourcePresets","Instrument snapshots",gui.remaining_w()) {
         s["synth_presets"]=true s["synth_sf_library"]=1
      }
   } elif node=="osc" {
      def int patch=t["patch"]
      if t["sample"]!="" && (patch==8 || patch==11 || patch==12) {
         _parameter_section("Sample")
         gui.text_colored(path.basename(t["sample"]),"text_dim")
         gui.spacer_px(82.0*gui.scale())
         _=waveforms.inspector(s,t,gui.last_item_rect(),design.track_color(lane))
         session.update(s,t,"reverse",gui.checkbox("reverse","Reverse",t["reverse"]))
         _slider(s,t,"start","Start",0.0,float(t["end"])-0.001)
         _slider(s,t,"end","End",float(t["start"])+0.001,1.0)
         if patch==11 {
            session.update(s,t,"choke",gui.combo_box("choke","Choke group",["Off","1","2","3","4","5","6","7","8"],t["choke"]))
         }
      }
      playback_controls(s,t)
      if patch==8 || patch==11 || patch==12 {
         if gui.button("sampleEdit",t["sample"]=="" ? "Import sample" : "Sample / key zones") { _sound_inspector(s,lane) }
         if t["sample"]=="" { gui.text_colored("Add a sample for this source.","text_dim") }
      }
      if _pitched(patch) {
         _parameter_section("Oscillator")
         def int wave=int(t.get("osc_wave",0))
         def int picked=gui.combo_box("osc_wave","Waveform",_wave_names,wave)
         if picked!=wave { session.update(s,t,"osc_wave",picked) }
         if picked==4 { _optional_slider(s,t,"pulse_width","Pulse width",0.5,0.05,0.95) }
         _optional_slider(s,t,"sub","Sub oscillator")
         layer_controls(s,t)
      }
      if patch!=0 && patch!=9 && patch!=10 && patch!=11 {
         _parameter_section("Voicing")
         session.update(s,t,"unison",gui.slider_int("unison","Unison voices",t["unison"],1,8))
         _pairs(s,t,[["detune","Detune",0.0,0.05],["width","Stereo width"]])
         if _pitched(patch) { _optional_slider(s,t,"phase_spread","Phase spread") }
         _target_modulation(s,lane,3)
         _parameter_section("Oscillator modulation")
         session.update(s,t,"modulation",gui.combo_box("oscMod","Oscillator modulation",["Off","FM","PM","Ring","AM"],t["modulation"]))
         if int(t["modulation"])>0 { _pairs(s,t,[["depth","Depth"],["ratio","Ratio",0.25,8.0]]) }
         _slider(s,t,"warp","Phase warp")
      } elif patch==0 || patch==9 || patch==10 {
         gui.text_colored("This source uses a single oscillator voice.","text_dim")
      }
      _parameter_section("Next stages")
      if gui.remaining_w()>=260.0*gui.scale() { gui.layout_row([0.0,0.0],5.0*gui.scale()) }
      if gui.button("sourceEnvelope","Amplitude",0.0) { s["synth_node"]="env" }
      if gui.button("sourceFilter","Low pass",0.0) { s["synth_node"]="cutoff" }
      gui.finish_layout_row()
      if gui.button("sourcePresets","Browse presets",gui.remaining_w()) { s["synth_presets"]=true }
   } elif node=="env" {
      _envelope_preview(t,lane)
      _pairs(s,t,[["attack","Attack (s)"],["decay","Decay (s)"],["sustain","Sustain"],["release","Release (s)"]])
      _target_modulation(s,lane,2)
   } elif node=="cutoff" {
      if !_pitched(int(t["patch"])) { gui.text_colored("Voice low-pass coefficient","text_dim") }
      _slider(s,t,"tone","Cutoff")
      if _pitched(int(t["patch"])) { _optional_slider(s,t,"filter_resonance","Resonance") }
      _target_modulation(s,lane,0)
   } elif node=="drive" {
      gui.text_colored("Soft saturation after the voice filter","text_dim")
      _slider(s,t,"drive","Drive")
      _target_modulation(s,lane,1)
   } elif node=="fader" {
      _parameter_section("Track mix")
      gui.layout_row([0.0,0.0],5.0*gui.scale())
      session.update(s,t,"mute",gui.checkbox("mute","Mute",t["mute"]))
      session.update(s,t,"solo",gui.checkbox("solo","Solo",t["solo"]))
      _pairs(s,t,[["gain","Level"],["pan","Pan",-1.0,1.0],["pan_depth","Auto-pan depth"],["pan_hz","Auto-pan rate",0.05,16.0]])
      session.update(s,t,"phase",gui.checkbox("phase","Invert phase",t["phase"]))
   } elif node=="routing" {
      session.update(s,t,"group",gui.combo_box("group","Direct output",["Master","Group A","Group B"],t["group"]))
      _slider(s,t,"send","Delay send")
      if gui.button("routes","Open full routing map",gui.remaining_w()) { _show_view(s,2) }
   } elif str.startswith(node,"rack") {
      def strip=str.atoi(str._substr(node,4,node.len))
      _rack_summary(s,lane,strip)
   } elif node=="master" || node=="output" {
      _slider(s,song,"master","Project master")
   } elif node=="native" {
      gui.text_colored("Native plug-in parameters and state","text_dim")
      if gui.button("nativeInspector","Open plug-ins") { _sound_inspector(s,lane,2) }
   } elif node=="sum" {
      gui.property_row("voiceSlots","Voice capacity",to_str(rack.poly_voices+rack.legacy_voices))
      gui.text_colored("Voice slots are summed before the track inserts.","text_dim")
      if gui.button("sumRack","Open track FX",gui.remaining_w()) { _show_view(s,3,0,"slot0") }
   }
}

fn _mod_controls(dict s,int lane,str node) {
   def t=_track(s,lane)
   def list routes=t["routes"]
   if soundfont_active(s,lane) {
      gui.text_colored("SoundFont has its own preset modulation.","text_dim")
      gui.text_colored(to_str(routes.len)+" stored built-in routes · inactive","text_dim")
      if gui.button("sfPrograms","Bank / program",gui.remaining_w()) { _show_view(s,0,0,"soundfont") }
      return
   }
   if _native(s,lane)["instrument"].len>0 {
      gui.text_colored(to_str(routes.len)+" stored voice routes · inactive for native instrument","text_dim")
      if gui.button("nativeMod","Open native instrument",gui.remaining_w()) { _sound_inspector(s,lane,2) }
      return
   }
   gui.text_colored(to_str(routes.len)+" / "+to_str(mod.limit)+" modulation routes","text_dim")
   if routes.len<mod.limit && gui.button("addRoute","+ Add route") {
      if set_route(s,lane,routes.len,{"source":0,"target":0,"math":0,"lane":0,"rate":2.0,"depth":0.0}) {
         s["synth_node"]="mod"+to_str(routes.len)
      }
      return
   }
   if routes.len==0 {
      gui.text_colored("Patch a source to a voice parameter in Flow, or add a route here.","text_dim")
      return
   }
   def int i=str.startswith(node,"mod") ? min(routes.len-1,max(0,str.atoi(str._substr(node,3,node.len)))) : 0
   def r=clone(routes[i])
   gui.push_id("route"+to_str(i))
   defer { gui.pop_id() }
   r["source"]=gui.combo_box("source","Source",mod.sources,r["source"])
   r["target"]=gui.combo_box("target","Target",mod.targets,r["target"])
   def int target=int(r["target"])
   def int patch=int(t["patch"])
   if target==5 {
      gui.text_colored((patch>=1 && patch<=7) || patch==12 ? "Full depth: up to an octave of oscillator pitch" : "Oscillator pitch is inactive for this source", "text_dim")
   } elif target==7 && int(t["unison"])<=1 { gui.text_colored("Detune requires multiple unison voices", "text_dim") }
   if (target==8 || target==10) && (!_pitched(patch) || int(t.get("layer_wave",0))==0) {
      gui.text_colored("Enable oscillator B in Source to hear this route.","text_dim")
   }
   if target==9 && (!_pitched(patch) || (int(t.get("osc_wave",0))!=4 && int(t.get("layer_wave",0))!=4)) {
      gui.text_colored("Select Pulse on oscillator A or B.","text_dim")
   }
   r["math"]=gui.combo_box("shape","Shape",mod.operations,r["math"])
   r["polarity"]=gui.combo_box("polarity","Polarity",mod.polarities,int(r.get("polarity",0)))
   r["depth"]=gui.slider_float("depth","Depth",float(r["depth"]),-1.0,1.0)
   def int source=int(r["source"])
   if source<=5 || (source>=15 && source<=18) {
      r["rate"]=gui.slider_float("rate",source==4 ? "Envelope speed" : (source==5 ? "Response" : "Rate (Hz)"),float(r["rate"]),0.05,32.0)
   }
   if source==5 {
      mut lanes=[]
      for track in s["doc"]["tracks"] { lanes=lanes.append(track["name"]) }
      r["lane"]=gui.combo_box("lane","Follow",lanes,r["lane"])
   } elif source>=7 && source<15 {
      def macros=s["doc"]["macros"]
      def index=source-7
      def f64 old=float(macros[index])
      def f64 next=gui.slider_float("macro","Macro value",old,0.0,1.0)
      if next!=old { macros[index]=next session.edit(s) }
   } elif source==3 {
      def steps=t["mod_steps"]
      if gui.collapsing_header("steps","Step values",false) {
         for step in range(8) {
            def f64 old=float(steps[step])
            def f64 next=gui.slider_float("step"+to_str(step),"Step "+to_str(step+1),old,-1.0,1.0)
            if next!=old { steps[step]=next session.edit(s) }
         }
      }
   }
   _=set_route(s,lane,i,r)
   preview.draw_preview(s,t,r,i)
   if source==4 && gui.button("envelope","Edit envelope") { _sound_inspector(s,lane) }
   if gui.button("removeRoute","Remove route") { _=remove_route(s,lane,i) s["synth_node"]="" }
}

fn _pair_index(list routes,int source,int target) int {
   for i in range(routes.len) {
      if int(routes[i]["source"])==source && int(routes[i]["target"])==target { return i }
   }
   -1
}

;; The matrix displays one source across all actual voice targets, including
;; empty pairs. The target is a real action: select an existing cable, or
;; create a new route. Dragging a source card or the source jack uses the same
;; operation and the same project route limit as keyboard activation.
fn _patch_bay(dict s,int lane,bool compact,str picked) str {
   if soundfont_active(s,lane) || _native(s,lane)["instrument"].len>0 { return picked }
   def list routes=_track(s,lane)["routes"]
   gui.spacing(1.0)
   gui.text_colored("Patch bay · "+to_str(routes.len)+" / "+to_str(mod.limit)+" cables","text")
   if gui.remaining_w()>=340.0*gui.scale() { gui.layout_row([0.0,108.0*gui.scale()],6.0*gui.scale()) }
   def int old=int(s.get("synth_patch_source",0))
   def int source=gui.combo_box("patchSource","Source",mod.sources,old>=0 && old<mod.sources.len ? old : 0)
   s["synth_patch_source"]=source
   _=gui.button("patchJack","Drag to link",0.0,gui._labelled_h("Source"),design.track_style(lane,true))
   _=gui.drag_source("daw_mod_source",{"source":source},"Patch "+mod.sources[source])
   _=gui.tooltip("Drag this source to a target, or click a target directly.")
   gui.finish_layout_row()
   def int columns=gui.remaining_w()>=390.0*gui.scale() ? 3 : 2
   mut str result=picked
   for target in range(mod.targets.len) {
      if target%columns==0 {
         def int cells=min(columns,mod.targets.len-target)
         gui.layout_row(cells==3 ? [0.0,0.0,0.0] : (cells==2 ? [0.0,0.0] : [0.0]),4.0*gui.scale())
      }
      def int connected=_pair_index(routes,source,target)
      def str label=mod.targets[target]+(connected>=0 ? " · "+_signed_pct(routes[connected]["depth"]) : "")
      def bool clicked=gui.button("patchTarget"+to_str(target),label,0.0,0.0,connected>=0 ? design.track_style(lane,true) : nil)
      def any dropped=gui.drop_target("daw_mod_source")
      def bool received=!is_nil(dropped) && is_dict(dropped) && dropped.contains("source")
      if clicked || received {
         def int actual_source=received ? int(dropped["source"]) : source
         if received { gui.cancel_drag() }
         def int index=connect_route(s,lane,actual_source,target)
         if index>=0 {
            result="mod"+to_str(index)
            s["synth_node"]=result
            s["synth_patch_source"]=actual_source
            if compact { s["synth_edit"]=true s["synth_scroll_reset"]=true }
         } else { gui.toast("Remove a modulation route before connecting another.",true) }
      }
   }
   result
}

fn _send_level(dict s,int lane,int destination) {
   def t=_track(s,lane)
   def f64 prior=float(t["sends"][destination])
   def f64 next=gui.slider_float("send"+to_str(destination),"Send level",prior,0.0,1.0)
   if next!=prior && !set_send(s,lane,destination,next) { gui.toast("This send would create a feedback loop",true) }
}

fn _routing_controls(dict s,int lane,str node) {
   def t=_track(s,lane)
   def song=s["doc"]
   if node=="delay" {
      _pairs(s,song,[["delay_ms","Delay (ms)",1.0,1000.0],["feedback","Feedback",0.0,0.96]])
      return
   }
   if node=="delayLevel" {
      session.update(s,t,"pre",gui.checkbox("pre","Pre-fader sends",t["pre"]))
      _slider(s,t,"send","Delay send")
      if gui.button("delayEdit","Edit delay time / feedback") { s["synth_node"]="delay" }
      return
   }
   if str.startswith(node,"aux") {
      def int destination=str.atoi(str._substr(node,3,node.len))
      if destination>=0 && destination<8 && destination!=lane {
         gui.text_colored(destination<tl.TRACKS ? "Feeds destination before its inserts" : "Feeds shared group bus","text_dim")
         session.update(s,t,"pre",gui.checkbox("pre","Pre-fader sends",t["pre"]))
         _send_level(s,lane,destination)
         if gui.button("removeSend","Remove send") {
            _=set_send(s,lane,destination,0.0)
            s["synth_node"]="routing"
         }
         return
      }
   }
   if node=="fader" || node=="master" || node=="output" || node=="native" || str.startswith(node,"rack") {
      _signal_controls(s,lane,node)
      return
   }
   session.update(s,t,"group",gui.combo_box("group","Direct output",["Master","Group A","Group B"],t["group"]))
   session.update(s,t,"pre",gui.checkbox("pre","Pre-fader sends",t["pre"]))
   _slider(s,t,"send","Delay send")
   if gui.button("faderEdit","Edit fader / pan") { _show_view(s,0,0,"fader") }
   gui.separator()
   gui.text_colored("Auxiliary sends","accent")
   mut list destinations=[]
   mut list labels=[]
   mut int selected=0
   mut int active=0
   for i in range(8) {
      if i==lane { continue }
      if i==int(s.get("synth_aux",-1)) { selected=destinations.len }
      destinations=destinations.append(i)
      def f64 level=float(t["sends"][i])
      if level>0.0 { active+=1 }
      def label=i<tl.TRACKS ? _track(s,i)["name"] : rack.labels[i-5]
      labels=labels.append(label+"  ·  "+_pct(level))
   }
   gui.text_colored(to_str(active)+" active · choose a destination to set level","text_dim")
   selected=gui.combo_box("auxTarget","Destination",labels,selected)
   def int destination=destinations[selected]
   s["synth_aux"]=destination
   _send_level(s,lane,destination)
   if float(t["sends"][destination])>0.0 && gui.button("openSend","Edit send") { s["synth_node"]="aux"+to_str(destination) }
}

fn _rack_add_controls(dict s,int lane,int strip) {
   def slots=chain(s,lane,strip)
   _parameter_section("Add processor · "+_rack_count(slots))
   if slots.len<rack.slots {
      def int kind=effects.choose(s,"addKind",int(s.get("synth_add_kind",0)),strip==5)
      s["synth_add_kind"]=kind
      if gui.button("addSlot","+ Add insert",gui.remaining_w()) {
         if add_slot(s,lane,strip,kind) { s["synth_node"]="slot"+to_str(slots.len) }
      }
   } else { gui.text_colored("Rack is full. Remove an insert to add another.","text_dim") }
}

fn _rack_controls(dict s,int lane,int strip,str node) {
   def slots=chain(s,lane,strip)
   if strip==5 && soundfont_active(s,lane) {
      gui.text_colored("Stored per-voice FX are inactive for SoundFont.","text_dim")
      if gui.button("sfTrackRack","Open Track FX",gui.remaining_w()) { _show_view(s,3,0,"slot0") }
      return
   }
   if slots.len==0 { gui.text_colored("No inserts. Audio passes through unchanged.","text_dim") }
   if !str.startswith(node,"slot") { _rack_add_controls(s,lane,strip) return }
   def int i=str.atoi(str._substr(node,4,node.len))
   if i<0 || i>=slots.len { _rack_add_controls(s,lane,strip) return }
   def fx=slots[i]
   gui.push_id("slot"+to_str(i))
   def int kind=effects.choose(s,"kind",int(fx["kind"]),strip==5)
   _=effects.change_kind(s,fx,kind,strip==5)
   session.update(s,fx,"bypass",gui.checkbox("bypass","Bypass",fx["bypass"]))
   if !fx["bypass"] {
      def int k=fx["kind"]
      if k!=20 && !rack.time_kind(k) { session.update(s,fx,"route",gui.combo_box("route","Processing",rack.routes,fx.get("route",0))) }
      if k==13 || k==14 {
         mut keys=["Self"]
         for track in s["doc"]["tracks"] { keys=keys.append(track["name"]) }
         session.update(s,fx,"key",gui.combo_box("sidechain","Sidechain",keys,fx.get("key",0)))
      }
      gui.tooltip(effects.description(k))
      if k==22 || k==23 {
         if gui.button("eq","Edit EQ bands in rack") {
            s["strip"]=strip
            s["rack_slot"]=i
            _sound_inspector(s,lane,1)
         }
      }
      effects.edit_parameters(s,"",fx)
   }
   _parameter_section("Insert order")
   gui.layout_row(slots.len<rack.slots ? [0.0,0.0,0.0] : [0.0,0.0],4.0*gui.scale())
   gui.begin_disabled(i==0)
   if gui.button("earlier","Earlier",0.0) { _=move_slot(s,lane,strip,i,-1) s["synth_node"]="slot"+to_str(i-1) }
   gui.end_disabled()
   gui.begin_disabled(i==slots.len-1)
   if gui.button("later","Later",0.0) { _=move_slot(s,lane,strip,i,1) s["synth_node"]="slot"+to_str(i+1) }
   gui.end_disabled()
   if slots.len<rack.slots {
      if gui.button("duplicate","Duplicate",0.0) {
         def next=slice(slots,0,i+1)+[clone(fx)]+slice(slots,i+1,slots.len)
         if set_chain(s,lane,strip,next) { s["synth_node"]="slot"+to_str(i+1) }
      }
   }
   if gui.button("remove","Remove insert",gui.remaining_w()) { _=remove_slot(s,lane,strip,i) s["synth_node"]="" }
   gui.pop_id()
   _rack_add_controls(s,lane,strip)
}

fn _inspector(dict s,int lane,int view,int strip,str picked,dict g) {
   def int index=_selected(s,g)
   mut str title=view==1 ? "Modulation" : (view==3 ? rack.labels[strip]+" inserts" : "Parameters")
   mut str detail=_track(s,lane)["name"]+" · Selected node"
   if index>=0 {
      def dict n=g["nodes"][index]
      title=n["label"]
      detail=n["detail"]
      if view==1 && str.startswith(picked,"mod") {
         def list routes=_track(s,lane)["routes"]
         def int i=str.atoi(str._substr(picked,3,picked.len))
         if i>=0 && i<routes.len {
            def r=routes[i]
            title=mod.sources[r["source"]]+" → "+mod.targets[r["target"]]
            detail=mod.operations[r["math"]]+" · "+_signed_pct(r["depth"])
         }
      }
   }
   def z=gui.scale()
   gui.spacer_px(44.0*z)
   def r=gui.last_item_rect()
   def f64 x=float(r[0]),y=float(r[1]),w=float(r[2]),h=float(r[3])
   gui.paint_rect(x,y,w,h,design.tint(lane,0.12))
   gui.paint_rect(x,y,3.0*z,h,design.track_color(lane))
   gui.push_clip_rect([x+12.0*z,y,max(1.0,w-20.0*z),h])
   gui.paint_text(x+12.0*z,y+5.0*z,title,gui.theme_color("text"))
   gui.paint_text(x+12.0*z,y+24.0*z,detail,gui.theme_color("text_dim"),true)
   gui.pop_clip_rect()
   gui.spacing(0.5)
   if view==0 { _signal_controls(s,lane,picked) }
   elif view==1 { _mod_controls(s,lane,picked) }
   elif view==2 { _routing_controls(s,lane,picked) }
   elif view==4 { if g["nodes"].len>0 { _grid_controls(s,lane,picked) } }
   else { _rack_controls(s,lane,strip,picked) }
}

fn _legend(int view) {
   ;; Text rows consume the entire toolkit width. Paint one compact strip
   ;; instead, using the exact same wire samples as the actual graph.
   def f64 z=gui.scale()
   def list labels=view==1 ? ["Modulation","Off"] : (view==0 ? ["Audio","Notes","Off"] : ["Audio",view==3 ? "Bypass" : "Off"])
   def list kinds=view==1 ? ["modulation","inactive"] : (view==0 ? ["audio","control","inactive"] : ["audio","inactive"])
   def f64 step=(view==1 ? 104.0 : 78.0)*z
   def f64 title_w=(view==1 ? 124.0 : 100.0)*z
   gui.spacer_px(23.0*z)
   def rect=gui.last_item_rect()
   def f64 left=float(rect[0])+3.0*z
   def f64 y=float(rect[1])+3.0*z
   def f64 available=max(1.0,float(rect[2])-6.0*z)
   mut f64 x=left
   if available>=title_w+step*float(labels.len) {
      gui.paint_text(x,y,view==1 ? "Source → target" : "Signal flow",gui.theme_color("text_dim"),true)
      x+=title_w
   }
   def f64 cell=min(step,max(1.0,(left+available-x)/float(labels.len)))
   for i in range(labels.len) {
      def f64 at=x+float(i)*cell
      _segment(at,y+7.0*z,14.0*z,true,kinds[i],z)
      gui.push_clip_rect([at+19.0*z,y,max(1.0,cell-22.0*z),17.0*z])
      gui.paint_text(at+19.0*z,y,labels[i],gui.theme_color("text_dim"),true)
      gui.pop_clip_rect()
   }
}

fn mode_switch(dict s,f64 width=0.0) int {
   def int prior=int(s.get("synth_graph",0))
   def int view=gui.tab_strip("graphMode",["Signal","Mod","Sends","Rack","Grid"],min(4,max(0,prior)),width)
   if view!=prior {
      s["synth_node"]="" s["synth_edit"]=false s["synth_scroll_reset"]=true
   }
   s["synth_graph"]=view
   view
}

fn draw(dict s,int lane,f64 footer=0.0,bool source=true,bool inline_mode=false) {
   def scale=gui.scale()
   if !_valid_lane(lane) { return }
   if s.contains("synth_lane") && s["synth_lane"]!=lane {
      s["synth_node"]="" s["synth_edit"]=false s["synth_scroll_reset"]=true
   }
   s["synth_lane"]=lane
   if source { draw_source(s,lane) }
   ;; Keep the contextual flow/parameter switch visible on compact layouts,
   ;; but share its row with the mode tabs when there is enough width.
   def bool split=gui.remaining_w()>=880.0*scale
   def bool compact=!split
   def bool inline_pane=compact && gui.remaining_w()>=620.0*scale
   if inline_pane { gui.layout_row([0.0,202.0*scale],8.0*scale) }
   def int view=inline_mode ? int(s.get("synth_graph",0)) : mode_switch(s,split ? min(gui.remaining_w(),520.0*scale) : 0.0)
   mut int strip=min(rack.labels.len-1,max(0,int(s.get("synth_strip",0))))
   if compact && (inline_pane || s.get("synth_edit",false)) {
      def int mode=s.get("synth_edit",false) ? 1 : 0
      def int next=gui.tab_strip("graphPane",["Flow","Parameters"],mode)
      if next!=mode {
         s["synth_edit"]=next==1 s["synth_scroll_reset"]=true
      }
   }
   gui.finish_layout_row()
   if view==3 {
      def int next=gui.combo_box("strip","Insert strip",rack.labels,strip)
      if next!=strip {
         strip=next s["synth_node"]="" s["synth_edit"]=false s["synth_scroll_reset"]=true
      }
   }
   s["synth_strip"]=strip
   def bool edit=compact && s.get("synth_edit",false)
   def f64 height=max(1.0,gui.remaining_h(footer))
   if s.get("synth_scroll_reset",false) {
      gui.scroll_area_ensure_visible("graphBody",0.0,1.0,height)
      s["synth_scroll_reset"]=false
   }
   gui.begin_scroll_area("graphBody",0.0,height)
   ;; A scroll child restores the window's layout and its root ID prefix.
   ;; Re-enter the Synth namespace so node and inspector IDs stay scoped.
   gui.push_id("synth")
   if split { gui.begin_columns([1.65,1.0],20.0*scale) }
   def int cols=view==1 ? 2 : (gui.remaining_w()>=510.0*scale ? 3 : 2)
   def g=graph(s,lane,view,strip,cols)
   mut str picked=""
   if edit {
      def int selected=_selected(s,g)
      if selected>=0 {
         picked=g["nodes"][selected]["select"]
      }
      s["synth_node"]=picked
   } else {
      if view==4 { gui.text_colored("Select a module to connect its inputs.","text_dim") }
      elif !compact || inline_pane { _legend(view) }
      picked=_canvas(s,g,scale,compact)
      if g["note"]!="" { gui.text_colored(g["note"],"text_dim") }
      if view==1 { picked=_patch_bay(s,lane,compact,picked) }
   }
   if split {
      gui.next_column()
      ;; The selected node header already identifies the parameter pane.
   }
   if !compact || edit || g["nodes"].len==0 {
      if !split { gui.separator() }
      _inspector(s,lane,view,strip,picked,g)
   } else {
      def int selected=_selected(s,g)
      def str selected_label=selected>=0 ? g["nodes"][selected]["label"] : "Parameters"
      if gui.button("editSelection",view==3 && chain(s,lane,strip).len==0 ? "Add processor" : "Edit "+selected_label,gui.remaining_w()) {
         s["synth_edit"]=true s["synth_scroll_reset"]=true
      }
   }
   if split { gui.end_columns() }
   gui.pop_id()
   gui.end_scroll_area()
}
