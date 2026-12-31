;; A view of the selected track's linked SoundFont, never an independent
;; synthesizer or a second file picker. Import and program changes are intents
;; routed through the existing editor/session.
module core.os.render.viewer.apps.daw.soundfont(request_import,draw,describe,detail)
use core
use core.os.path as path
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.sound.daw.timeline as tl

fn request_import(dict s,int lane) bool {
   if lane<0 || lane>=tl.TRACKS { return false }
   session.release_keys(s)
   s["synth_mouse"]=-1 s["synth_pointer_capture"]=false
   _=session.select_track(s,lane)
   s["synth_browse_soundfont"]=true
   true
}

fn describe(dict s,int lane) dict {
   def t=s["doc"]["tracks"].get(lane,{})
   def file=t.get("soundfont","")
   if file=="" { return {"ready":false,"detail":"No bank linked"} }
   def info=session.soundfont_info(s,lane)
   if !info.get("ok",false) { return {"ready":false,"detail":"Bank unavailable"} }
   def int bank=int(t.get("sf_bank",0)),program=int(t.get("sf_program",0))
   for item in info.get("presets",[]) {
      if int(item["bank"])==bank && int(item["program"])==program {
         def str name=item.get("name","")
         def str key="B"+to_str(bank)+"/P"+to_str(program)
         return {"ready":true,"detail":name!="" ? key+" · "+name : key}
      }
   }
   {"ready":false,"detail":"Preset unavailable"}
}

fn detail(dict s,int lane) str { describe(s,lane)["detail"] }

fn _select(dict s,int lane,int bank,int program) bool {
   session.release_keys(s)
   s["synth_mouse"]=-1 s["synth_pointer_capture"]=false
   if session.select_soundfont(s,lane,bank,program) { return true }
   gui.toast(s.get("message","Cannot select SoundFont preset"),true)
   false
}

fn draw(dict s,int lane) {
   if lane<0 || lane>=tl.TRACKS { return }
   def t=s["doc"]["tracks"][lane]
   def file=t.get("soundfont","")
   gui.push_id("soundfont")
   defer { gui.pop_id() }
   gui.text_colored("SoundFont bank","text")
   if file!="" {
      gui.text(path.basename(file))
      gui.tooltip(file)
   }
   if file!="" && gui.remaining_w()>=320.0*gui.scale() { gui.layout_row([0.0,126.0*gui.scale()],6.0*gui.scale()) }
   if gui.button("import",file=="" ? "Import SoundFont (.sf2 / .sf3)" : "Replace SoundFont",gui.remaining_w()) {
      _=request_import(s,lane)
   }
   gui.tooltip("Choose a local SoundFont bank for this track")
   if file=="" {
      gui.text_colored("Choose a SoundFont bank to begin.","text_dim")
      return
   }
   if gui.button("refresh","Refresh bank",gui.remaining_w()) {
      _=session.soundfont_info(s,lane,true)
   }
   gui.finish_layout_row()
   def info=session.soundfont_info(s,lane)
   if !info.get("ok",false) {
      gui.text_colored("SoundFont unavailable","warn")
      gui.text_colored(info.get("message","Could not read SoundFont"),"text_dim")
      gui.tooltip(info.get("message","Could not read SoundFont"))
      return
   }
   def list items=info.get("presets",[])
   if items.len==0 {
      gui.text_colored("No playable presets found in this bank.","warn")
      return
   }
   def int bank=int(t.get("sf_bank",0)),program=int(t.get("sf_program",0))
   mut list banks=[]
   for item in items {
      def int value=int(item["bank"])
      if !banks.contains(value) { banks=banks.append(value) }
   }
   gui.text_colored(to_str(items.len)+" presets · "+to_str(banks.len)+" banks","text_dim")
   mut list bank_labels=[]
   mut int picked=-1
   for i in range(banks.len) {
      def int value=banks[i]
      bank_labels=bank_labels.append("Bank "+to_str(value))
      if value==bank { picked=i }
   }
   ;; A missing stored bank/program stays visible. Merely opening a project
   ;; or drawing a frame must never silently select an alternative preset.
   if picked<0 {
      picked=banks.len
      banks=banks.append(bank)
      bank_labels=bank_labels.append("Bank "+to_str(bank)+" (unavailable)")
   }
   def bool wide=gui.remaining_w()>=360.0*gui.scale()
   if wide { gui.layout_row([0.32,0.0],6.0*gui.scale()) }
   def int next=gui.combo_box("bank","Bank",bank_labels,picked)
   if next!=picked && next>=0 && next<banks.len {
      def int selected_bank=banks[next]
      mut int selected_program=-1
      for item in items {
         if int(item["bank"])!=selected_bank { continue }
         if selected_program<0 { selected_program=int(item["program"]) }
         if int(item["program"])==program { selected_program=program break }
      }
      if selected_program>=0 { _=_select(s,lane,selected_bank,selected_program) }
      gui.finish_layout_row()
      return
   }
   mut list programs=[]
   mut list names=[]
   mut int prior=-1
   for item in items {
      if int(item["bank"])!=bank { continue }
      def int number=int(item["program"])
      if number==program { prior=programs.len }
      programs=programs.append(number)
      def str name=item.get("name","")
      names=names.append(to_str(number)+(name!="" ? " · "+name : ""))
   }
   def bool unavailable=prior<0
   if unavailable {
      prior=programs.len
      programs=programs.append(program)
      names=names.append(to_str(program)+" · Unavailable")
   }
   def int selected=gui.combo_box("program","Program",names,prior)
   if selected!=prior && selected>=0 && selected<programs.len {
      _=_select(s,lane,bank,programs[selected])
   }
   gui.finish_layout_row()
   if unavailable {
      gui.text_colored("Stored preset is unavailable. Select a bank or program.","warn")
   }
}
