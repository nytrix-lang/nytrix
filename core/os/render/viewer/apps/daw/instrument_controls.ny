;; Shared front-panel actions. Voice parameters stay in the project and
;; auditions use the session note queue, including MIDI and recording.
module core.os.render.viewer.apps.daw.instrument_controls(shape,shapes,adjust,envelope_handles,hit,release_hit,kit,output)
use core
use core.os.render.viewer.apps.daw.actions as action
use core.os (ticks)
use core.math (min,max)
use core.str as str
use core.os.render.viewer.apps.daw.design as design
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.interface.toolkit.gui as gui

def fields=["attack","decay","sustain","release"]
def names=["Pluck","Keys","Pad","Swell"]
def curves=[[0.002,0.17,0.04,0.08],[0.008,0.28,0.52,0.24],[0.24,0.42,0.81,0.64],[0.72,0.18,0.92,0.96]]

fn shape(dict s,dict track,int index) bool {
   "Apply one envelope as a single project edit, leaving other modules intact."
   if index<0 || index>=curves.len { return false }
   def curve=curves[index]
   for i in range(fields.len) { session.update(s,track,fields[i],curve[i]) }
   true
}

fn shapes(dict s,dict track,int lane) {
   def z=gui.scale()
   def wide=gui.remaining_w()>=290.0*z
   gui.layout_row(wide ? [0.0,0.0,0.0,0.0] : [0.0,0.0],4.0*z)
   for i in range(names.len) {
      if i==2 && !wide { gui.layout_row([0.0,0.0],4.0*z) }
      def curve=curves[i]
      mut matched=true
      for j in range(fields.len) {
         if abs(float(track[fields[j]])-float(curve[j]))>0.00001 { matched=false break }
      }
      if gui.button("curve"+to_str(i),names[i],gui.remaining_w(),30.0*z,design.track_style(lane,matched)) {
         _=shape(s,track,i)
      }
      gui.tooltip("Set ADSR · "+to_str(int(1000.0*float(curve[0])))+" ms attack · "+to_str(int(1000.0*float(curve[3])))+" ms release")
   }
   gui.finish_layout_row()
}

fn _unit(f64 v) f64 { min(1.0,max(0.0,v)) }

fn adjust(dict s,dict t,int stage,f64 x,f64 level,f64 hold) {
   "Invert the normalized graph so the grabbed handle stays under the pointer."
   def u=min(0.99999,max(0.00001,x))
   def a=float(t["attack"]),d=float(t["decay"]),r=float(t["release"])
   if stage==1 { session.update(s,t,"attack",_unit(u*(d+hold+r)/(1.0-u))) }
   elif stage==2 {
      session.update(s,t,"decay",_unit(u*(hold+r)/(1.0-u)-a))
      session.update(s,t,"sustain",_unit(level))
   } elif stage==3 {
      session.update(s,t,"release",_unit((1.0-u)*(a+d+hold)/u))
      session.update(s,t,"sustain",_unit(level))
   }
}

fn envelope_handles(dict s,dict t,int lane,list r,list points,f64 hold) int {
   def down=gui.mouse_down() && !gui.any_popup_open()
   def press=gui.mouse_press_seq()
   def first=down && press!=int(s.get("env_press",-1))
   def at=first ? gui.mouse_press_xy() : gui.mouse_xy()
   def mx=float(at[0]),my=float(at[1])
   if first || !down || int(s.get("env_lane",-1))!=lane { s["env_handle"]=0 }
   mut active=int(s.get("env_handle",0))
   mut hot=0
   if gui.item_hovered() && !gui.any_popup_open() {
      mut distance=144.0*gui.scale()*gui.scale()
      for i in range(1,4) {
         def dx=mx-float(points[i][0]),dy=my-float(points[i][1])
         if dx*dx+dy*dy<distance { hot=i distance=dx*dx+dy*dy }
      }
   }
   if first {
      s["env_press"]=press
      if hot>0 {
         s["env_handle"]=hot
         s["env_lane"]=lane
         s["env_dx"]=mx-float(points[hot][0])
         s["env_dy"]=my-float(points[hot][1])
         active=hot
      }
   } elif active>0 && down {
      def x=(mx-float(s["env_dx"])-float(r[0]))/float(r[2])
      def level=1.0-(my-float(s["env_dy"])-float(r[1]))/float(r[3])
      adjust(s,t,active,x,level,hold)
   }
   def target=active>0 ? active : hot
   gui.tooltip(target==1 ? "Drag horizontally to set attack" : (target==2 ? "Drag to set decay and sustain" : (target==3 ? "Drag to set release and sustain" : "Drag the envelope handles or use the controls below")))
   target
}

def kit_notes=[36,38,42]
def kit_names=["Kick","Snare","Hi-hat"]

fn release_hit(dict s,bool force=false) {
   if !s.contains("kit_until") || int(s["kit_until"])==0 { return }
   if !force && ticks()<int(s["kit_until"]) { return }
   if !is_list(s["held"].get("synth:kit")) || session.perform(s,"synth:kit",0,0) { s["kit_until"]=0 }
}

fn hit(dict s,int index) bool {
   if index<0 || index>=kit_notes.len { return false }
   release_hit(s,true)
   if int(s.get("kit_until",0))!=0 { return false }
   if !session.perform(s,"synth:kit",int(kit_notes[index]),int(s.get("kit_velocity",100))) { return false }
   s["kit_until"]=ticks()+180000000
   true
}

fn kit(dict s,int lane) {
   def z=gui.scale()
   gui.layout_row([0.0,0.0,0.0],5.0*z)
   def active=s["held"].get("synth:kit")
   def wide=gui.remaining_w()>=105.0*z
   for i in range(3) {
      def on=is_list(active) && active[0]==lane && active[1]==kit_notes[i]
      def label=kit_names[i]+(wide ? "  "+to_str(kit_notes[i]) : "")
      if gui.button("pad"+to_str(i),label,gui.remaining_w(),50.0*z,design.track_style(lane,on)) { _=hit(s,i) }
      gui.tooltip("Play "+kit_names[i]+" · MIDI "+to_str(kit_notes[i]))
   }
   gui.finish_layout_row()
   s["kit_velocity"]=gui.slider_int("kitVelocity","Hit velocity",int(s.get("kit_velocity",100)),1,127)
   gui.tooltip("Audition strength for all three pads")
}

fn output(dict s,dict t,int lane) {
   def z=gui.scale()
   def wide=gui.remaining_w()>=660.0*z
   gui.push_id("trackOutput")
   if wide { gui.begin_columns([1.0,1.0,1.0],14.0*z) }
   gui.layout_row([0.0,76.0*z,76.0*z],5.0*z)
   gui.text_cell(to_str(t["name"]))
   if gui.segment("mute","Mute",bool(t["mute"]),0.0,28.0*z,true) { session.update(s,t,"mute",!t["mute"]) }
   action.hint("Mute")
   if gui.segment("solo","Solo",bool(t["solo"]),0.0,28.0*z,true) { session.update(s,t,"solo",!t["solo"]) }
   action.hint("Solo")
   gui.finish_layout_row()
   session.update(s,t,"gain",gui.slider_float("gain","Gain",float(t["gain"]),0.0,1.0))
   action.hint("Gain")
   if wide { gui.next_column() }
   session.update(s,t,"pan",gui.slider_float("pan","Pan",float(t["pan"]),-1.0,1.0))
   action.hint("Pan")
   session.update(s,t,"send",gui.slider_float("send","Delay send",float(t["send"]),0.0,1.0))
   action.hint("Delay send")
   if wide { gui.next_column() }
   session.update(s,t,"group",gui.combo_box("group","Destination",["Master","Group A","Group B"],int(t["group"])))
   if wide { gui.end_columns() }
   gui.pop_id()
}
