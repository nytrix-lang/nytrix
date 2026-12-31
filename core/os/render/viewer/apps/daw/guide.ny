;; Studio's task finder and the live control index use the same search,
;; selection and keyboard handling. Build the index only when requested.
module core.os.render.viewer.apps.daw.guide(open,close,event,draw,active,restore,topics,find)
use core
use core.str as str
use core.math (max,min)
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.window.consts as key
use core.os.render.viewer.apps.daw.actions as actions
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.synth as synth
use core.os.render.viewer.apps.daw.piano as piano

;; Destination, group, title, shortcut, instructions and alternate terms.
;; Topics only navigate. Editing, saving and playback stay in their owners.
fn topics() list {
   [
      ["layout",1,"Focus mode and restore panels","Ctrl Shift I","Hide the browser, inspector and editor docks. Repeat to restore the previous layout.","maximize workspace layout hide show panels"],
      ["browser",1,"Browse instruments and chains","","On wide screens, open Browse in Arrangement. Drag a sound or effect to a track. A whole chain needs an empty strip. Click a result to use it on the selected track.","browser library drop search patches fx presets"],
      ["song",1,"Arrange a song","F1","Select a bar and a track with Ctrl + arrows. Click a clip to edit its notes. Switching from Session stops playback.","timeline arrangement space play pause stop start esc"],
      ["session",1,"Launch clips live","F2","Drag clips to move them. Hold Ctrl or Alt to copy. Drag from an empty cell to select a group. The triangle plays one clip. Switching clocks stops playback.","session loop patterns ctrl tab drag drop copy"],
      ["piano",1,"Draw and move notes","F3","In Notes choose Piano. Click an empty cell to add a note. Drag a note to move it. Right-click to remove it.","piano roll pitch chords duration delete"],
      ["steps",1,"Program a beat","","Pick a track and a bar. Click steps to toggle notes. Set velocity before adding hits. Click a pitch to open the note editor.","drum machine pads rhythm grid sequencer"],
      ["tracker",1,"Enter notes by row","F6","Use arrows to move, letter keys to enter notes and Delete to clear. Ctrl + D duplicates the selection. Use + or - to transpose.","tracker keyboard renoise copy paste"],
      ["generate",1,"Generate a pattern","Ctrl G","Choose a clip or scene and a seed. Check the preview and destination before applying. Ctrl + Z undoes the edit.","generator variation melody rhythm"],
      ["arp",1,"Arpeggiate chords","","Choose Chord changes or Pitch pool. Set order, rate and gate. Preview before replacing notes in the selected clip.","arp arpeggiator generate"],
      ["independent",1,"Make a bar independent","","In Arrangement select the bar, then Actions and Make independent bar. This copies its pattern before you edit. Switching clocks stops playback.","duplicate copy unlink variation shared bank ctrl d"],
      ["bar",1,"Set meter and markers","","Select a bar in Arrangement. Expand Properties to change the marker, beat count or pattern. Changing clocks stops playback.","time signature tempo beats bar length bpm"],
      ["timing",1,"Set tempo and swing","","Drag BPM or Swing in the transport. In a short dock, use the BPM menu. Session tempo leaves saved song bars unchanged.","speed shuffle groove rhythm"],
      ["automation",1,"Automate a plug-in","","Open bar properties, then Plug-in automation. Select a parameter and set its points. Changing clocks stops playback.","automation curve envelope insert time"],
      ["source",2,"Choose a sound","F4","Select the track and instrument source. Use the letter keys to audition it. Z and X change octave. A drum kit has three audition pads.","synth wave oscillator pitch unison detune sub kit"],
      ["preset",2,"Browse presets","Ctrl P","Select a track before loading a preset. SoundFont tracks also offer bank and program selection.","snapshot instrument patch library"],
      ["envelope",2,"Shape attack and release","","Drag the peak for attack. Move the plateau ends for decay, sustain and release. A shape button sets all four in one edit.","amp envelope adsr volume pluck pad swell"],
      ["filter",2,"Change the tone","","Choose a pitched sound. Lower cutoff to darken it. Resonance emphasizes the cutoff. Open filter resets the filter controls.","low pass brightness drive frequency synthesizer"],
      ["motion",2,"Add movement","","Choose a modulation source and target. Preview the curve, then connect it. Change depth to set the amount and direction.","lfo motion vibrato wobble macro automate"],
      ["signal",2,"Trace the signal path","","Follow the cables from Note input to Routing. Select a stage to edit its parameters. Flow returns to the diagram.","graph modular nodes connections chain"],
      ["grid",2,"Build a modular patch","","Add a module, then select its inputs. Each module can use earlier outputs. The last module feeds the voice.","grid fm fold blend ring oscillator patching"],
      ["mod",2,"Edit modulation routes","","Choose a source to see its connected targets. Select a target to change the signed depth or create a route.","mod matrix lfo cable macro mapping"],
      ["record",2,"Record an instrument","","Arm the selected track. Start playback, then play the letter keys, pads or MIDI input. Release stops held notes.","keyboard octave z x live input audition"],
      ["sample",2,"Trim or loop a sample","","Choose a sample instrument or import audio first. In Sound and automation, set the slice bounds. Use sample zones to map keys.","sampler wav root note one shot reverse pitch playback"],
      ["identity",2,"Rename a track","","Select the track. Edit Name under Track identity. The same name appears in the mixer and arrangement.","rename label channel"],
      ["devices",3,"Compose with effects","Ctrl J","Drag an effect onto a card to insert it. Drag cards to reorder. Ctrl+drag duplicates. Drop on Voice, Send or a track number to copy. Esc cancels a drag.","dock live fx devices drag drop reorder insert copy paste track voice send"],
      ["fx",3,"Add an effect","","Choose Track, Per voice or Delay send. Add a processor to that chain. Toggle Bypass to compare the sound.","insert library fx eq compressor reverb distortion"],
      ["mix",3,"Balance channels","F5","Choose a channel. Adjust its gain and pan. Solo isolates it. Check the master peak for clipping. Alt + 1 to 6 selects a track.","mixer volume level mute fader output"],
      ["analyze",3,"Check the master output","","Play the song and open Analysis below the faders. Lower levels if the master clips.","spectrogram spectrum fft analyzer monitor meters loudness"],
      ["routing",3,"Route audio and sends","","Choose the output destination. Raise a send to feed a return without changing the dry channel level.","bus aux fx delay reverb routing"],
      ["rack",3,"Chain effects","","Drag a processor onto another slot to move it. Drop on Output to put it last. Select a slot to edit it or use Earlier and Later.","rack fx compressor eq equalizer distortion bypass"],
      ["plugins",3,"Use a plug-in","","Open the Plug-ins panel to inspect native instruments and effects for this track.","plugin vst clap native host"],
      ["track",3,"Edit track settings","F7","Expand Track identity to rename or select a track. The inspector docks beside the workspace when space permits.","panel inspector ctrl i sample mapping"],
      ["import",4,"Open or import audio","Ctrl O","Choose a project, sample or SoundFont. You can also drop audio onto a track. Save your changes before replacing a project.","file browser library wav sf2 sf3 load"],
      ["save",4,"Save a project","Ctrl S","Enter a new .nydaw path and use Save as for a separate copy. Ctrl + S saves to the current file.","file name song backup"],
      ["export",4,"Export audio","Ctrl E","Check the output path and export options first. Ctrl + E renders the mix using current settings.","render bounce stems wav mixdown"],
      ["midi",4,"Connect MIDI","","Choose a device in Project, then MIDI. Arm the destination track to record incoming notes during playback.","controller mapping ports keyboard"],
      ["mpe",4,"Configure MPE","","Scan MIDI devices and choose an input. Select a lower or upper MPE zone. Match the member channels and bend range to the controller.","expressive pitch bend pressure midi"],
      ["shortcuts",4,"Keyboard shortcuts","","Open the shortcut reference. Ctrl + Z undoes an edit and Ctrl + Y redoes it. Press Ctrl + K to return to this guide.","keys help undo redo history shortcuts"]
   ]
}

fn _context(dict s) int {
   def tab=int(s["tab"])
   tab==7 ? 2 : (tab==5 ? 3 : (tab==6 || s.get("browse",false) ? 4 : 1))
}

fn _area(str id) str {
   if id=="window:browser" { return "Browser" }
   if id=="window:detail" { return "Editor" }
   if id=="window:deviceStrip" { return "Devices" }
   id=="window:instrument" ? "Inspector" : (id=="window:transport" ? "Transport" : "Workspace")
}

fn _controls(dict s) list {
   mut rows=[]
   for win in gui.accessibility_tree().get("children",[]) {
      def id=to_str(win.get("id",""))
      if id!="window:sequencer" && id!="window:instrument" && id!="window:transport" && id!="window:library" && id!="window:deviceStrip" && id!="window:detail" && id!="window:browser" { continue }
      for node in win.get("children",[]) {
         def label=to_str(node.get("name",""))
         if label=="" || node.get("disabled",false) || node.get("actions",[]).len==0 { continue }
         def role=to_str(node.get("role",""))
         def value=to_str(node.get("value",""))
         def area=_area(id)
         mut hint="Focus this control without activating it."
         if role=="slider" || role=="spinbutton" { hint="Drag to change the value." }
         elif role=="combobox" { hint="Open the list to choose a value." }
         elif role=="textbox" { hint="Focus the field to edit its text." }
         elif role=="switch" || role=="checkbox" { hint="Click to switch this setting on or off." }
         elif role=="tab" { hint="Select this tab to switch pages." }
         def help=actions.explain(label)
         if help!="" { hint=help }
         def widget=to_str(node["id"])
         mut name=label
         if str.startswith(widget,"sequencer::mix") {
            for i in range(s["doc"]["tracks"].len) {
               def prefix="sequencer::mix"+to_str(i)
               if str.startswith(widget,prefix) && widget!=prefix {
                  def title=label=="M" ? "Mute" : (label=="S" ? "Solo" : (label=="R" ? "Arm" : label))
                  name=to_str(s["doc"]["tracks"][i]["name"])+"  /  "+title
                  if actions.explain(title)!="" { hint=actions.explain(title) }
                  break
               }
            }
         }
         def current=value!="" && value!="nil" && value!=label ? "  ·  "+value : ""
         rows=rows.append(["focus",5,name,"",area+"  ·  "+role+current+". "+hint,area,widget,node.get("hovered",false)])
      }
   }
   rows
}

fn _terms(str query) list {
   mut clean=str.lower(str.strip(query))
   for mark in ["?","+",",","/"] { clean=str.str_replace(clean,mark," ") }
   if str.startswith(clean,"ctrl ") { return str.split_words(clean) }
   mut terms=[]
   for word in str.split_words(clean) {
      if ["how","do","i","can","where","is","the","a","to","my","please","what","does"].contains(word) { continue }
      terms=terms.append(word)
   }
   terms
}

fn find(list rows,str query,int group,int context) list {
   def terms=_terms(query)
   def shortcut=str.join_words(terms," ",0)
   mut here=[] mut best=[] mut matches=[]
   for row in rows {
      def g=int(row[1])
      if group!=0 && g!=group { continue }
      if terms.len==0 {
         if g==5 && row.get(7,false) { here=here.append(row) }
         elif g==context { best=best.append(row) }
         elif g!=5 || group==5 { matches=matches.append(row) }
         continue
      }
      def title=str.lower(to_str(row[2]))
      if shortcut==str.lower(to_str(row[3])) || shortcut==title {
         here=here.append(row)
         continue
      }
      def words=title+" "+str.lower(to_str(row[3])+" "+to_str(row[4])+" "+to_str(row[5]))
      mut ok=true mut named=true
      for term in terms {
         if !str.str_contains(words,term) { ok=false break }
         if !str.str_contains(title,term) { named=false }
      }
      if ok {
         if named { best=best.append(row) } else { matches=matches.append(row) }
      }
   }
   for item in best { here=here.append(item) }
   for item in matches { here=here.append(item) }
   here
}

fn active(dict s) bool { is_dict(s.get("guide")) }

fn open(dict s) {
   mut rows=topics()
   for item in _controls(s) { rows=rows.append(item) }
   piano.cancel(s)
   synth.release_workspace(s)
   session.release_keys(s)
   s["synth_pointer_capture"]=false
   gui.close_all_popups()
   gui.clear_focus()
   s["guide"]={"rows":rows,"query":"","context":_context(s),"group":0,"pick":0,"focus":true,"refresh":true}
}

fn close(dict s) {
   s["guide"]=nil
   gui.clear_focus()
   gui.show_window("studioFind",false)
}

fn event(dict s,int typ,any data) bool {
   if typ!=key.EVENT_KEY_PRESSED { return false }
   def k=int(data.get("key",0))
   def g=s["guide"]
   if k==key.KEY_ESCAPE { close(s) return true }
   if k==key.KEY_UP || k==key.KEY_DOWN {
      g["pick"]=int(g["pick"])+(k==key.KEY_DOWN ? 1 : -1)
      g["reveal"]=true
      return true
   }
   if k==key.KEY_PAGE_UP || k==key.KEY_PAGE_DOWN {
      def int page=int(g.get("page_rows",1))
      g["pick"]=int(g["pick"])+(k==key.KEY_PAGE_DOWN ? page : -page)
      g["reveal"]=true
      return true
   }
   if k==key.KEY_ENTER || k==key.KEY_KP_ENTER { g["enter"]=true return true }
   false
}

fn restore(dict s) {
   def id=to_str(s.get("guide_target",""))
   if id=="" { return }
   s["guide_target"]=""
   if !gui.accessibility_action(id,"focus") { gui.toast("Control is no longer visible",false) }
}

fn _wrap(str text,f64 width,f64 z) {
   mut line=""
   for word in str.split_words(text) {
      def next=line=="" ? to_str(word) : line+" "+to_str(word)
      if line!="" && float(gui.measure_flex_text(next,{})[0])>width-4.0*z {
         gui.text(line)
         line=to_str(word)
      } else { line=next }
   }
   if line!="" { gui.text(line) }
}

fn _related(dict s,list row,f64 z) {
   def group=int(row[1])
   def links=[[],["piano","steps","generate","song"],["source","envelope","filter","motion"],["mix","fx","routing","analyze"],["import","save","export","midi"],[]]
   if group<1 || group>4 { return }
   gui.spacing(3.0)
   gui.text_colored("Related tasks","text_dim")
   mut count=0
   for item in s["guide"]["rows"] {
      if item[0]==row[0] || !links[group].contains(item[0]) { continue }
      if gui.selectable("related"+to_str(count),item[2],false,0.0,26.0*z) {
         def g=s["guide"]
         g["query"]="" g["group"]=group g["focus"]=true g["refresh"]=true
         g["related"]=item[0]
      }
      count+=1
      if count>=3 { break }
   }
}

fn _detail(dict s,list row,f64 z,bool wide) bool {
   def label=row[0]=="focus" ? "Focus" : "Open"
   def shortcut=to_str(row[3])
   def roomy=wide && gui.remaining_h()>=270.0*z
   if roomy {
      def lane=int(s["track"])
      def group=["","Write","Sound","Mix","Project","On screen"][int(row[1])]
      gui.text_colored(group+"    /    "+to_str(s["doc"]["tracks"][lane]["name"]),design.track_color(lane))
      gui.spacing(1.0)
   }
   gui.layout_row([0.0,76.0*z],6.0*z)
   gui.text_cell(to_str(row[2])+(shortcut!="" ? "   "+shortcut : ""))
   def hit=gui.button("go",label,0.0,26.0*z)
   gui.finish_layout_row()
   if roomy {
      gui.separator()
      def steps=str.split(to_str(row[4]),". ")
      for i in range(steps.len) {
         gui.spacing(2.0)
         gui.begin_columns([0.07,0.93],4.0*z)
         gui.text_colored("0"+to_str(i+1),"accent")
         gui.next_column()
         _wrap(to_str(steps[i])+(i<steps.len-1 ? "." : ""),gui.remaining_w(),z)
         gui.end_columns()
      }
   } else { _wrap(to_str(row[4]),gui.remaining_w(),z) }
   if roomy && gui.remaining_h()>=142.0*z { _related(s,row,z) }
   hit
}

fn draw(dict s,f64 z) str {
   def g=s["guide"]
   def width=gui.remaining_w()
   def wide=width>=700.0*z
   def low=gui.remaining_h()<260.0*z
   gui.layout_row([0.0,68.0*z],6.0*z)
   if g.get("focus",false) { gui.request_focus("studioFind::search") g["focus"]=false }
   def query=gui.input_text("search","",g["query"],wide ? "Find a task or visible control    ·    Ctrl K" : "Find a task or control")
   if gui.button("back","Back") { return "back" }
   gui.finish_layout_row()
   def labels=width>=510.0*z ? ["All","Write","Sound","Mix","Project","On screen"] : ["All","Edit","Tone","Mix","File","Here"]
   def group=gui.tab_strip("section",labels,int(g["group"]),0.0,25.0*z)
   gui.tooltip("On screen lists the controls visible when you opened the guide")
   if g.get("refresh",false) || query!=g["query"] || group!=g["group"] {
      g["query"]=query g["group"]=group g["refresh"]=false
      g["matches"]=find(g["rows"],query,group,int(g["context"]))
      g["pick"]=0 g["reveal"]=true
      if g.get("related","")!="" {
         for i in range(g["matches"].len) {
            if g["matches"][i][0]==g["related"] { g["pick"]=i break }
         }
         g["related"]=""
      }
   }
   def rows=g["matches"]
   def enter=g.get("enter",false)
   g["enter"]=false
   if rows.len==0 {
      gui.text_colored("No matches. Try All or fewer words.","text_dim")
      if gui.button("clear","Clear search") { g["query"]="" g["group"]=0 g["focus"]=true g["refresh"]=true }
      return ""
   }
   mut int pick=max(0,min(rows.len-1,int(g["pick"])))
   if !low {
      gui.layout_row([96.0*z,0.0],5.0*z)
      gui.text_cell(to_str(pick+1)+" / "+to_str(rows.len))
      def action=rows[pick][0]=="focus" ? "Focus" : "Open"
      gui.text_cell((wide ? "↑ ↓  Select     PgUp PgDn  Page     Enter  " : "Enter  ")+action+"    Esc  Back")
      gui.finish_layout_row()
   }
   if wide { gui.begin_columns([1.0,1.08],18.0*z) }
   def row_h=max(gui._item_h(),(low ? 23.0 : 28.0)*z)
   def available=gui.remaining_h()
   def list_h=wide ? available : max(row_h,min(available*0.52,available-96.0*z))
   if g.get("reveal",false) {
      def y=float(pick)*(row_h+gui.layout_gap())
      gui.scroll_area_ensure_visible("results",y,y+row_h+6.0*z,list_h)
      g["reveal"]=false
   }
   gui.begin_scroll_area("results",0.0,list_h)
   def pitch=row_h+gui.layout_gap()
   g["page_rows"]=max(1,int(list_h/pitch)-1)
   def first=max(0,int(gui.scroll_area_scroll_y()/pitch)-1)
   def stop=min(rows.len,first+int(list_h/pitch)+4)
   if first>0 { gui.spacer_px(float(first)*pitch-gui.layout_gap()) }
   for i in range(first,stop) {
      def row=rows[i]
      def tag=row[1]==5 ? "Here" : to_str(row[3])
      def name=to_str(row[2])
      if gui.selectable("result"+to_str(i),name,i==pick,0.0,row_h,"",-1,false) {
         pick=i
         g["focus"]=true
      }
      def cell=gui.last_item_rect()
      if tag!="" && float(cell[2])>=330.0*z && name.len<30 {
         gui.paint_centered_text([float(cell[0])+float(cell[2])-70.0*z,float(cell[1]),68.0*z,row_h],tag,gui.theme_color(i==pick ? "accent" : "text_dim"),true)
      }
   }
   if stop<rows.len { gui.spacer_px(float(rows.len-stop)*pitch-gui.layout_gap()) }
   gui.end_scroll_area()
   if wide { gui.next_column() }
   g["pick"]=pick
   def row=rows[pick]
   def hit=_detail(s,row,z,wide)
   if wide { gui.end_columns() }
   if hit || enter {
      if row[0]=="focus" { s["guide_target"]=row[6] }
      return to_str(row[0])
   }
   ""
}
