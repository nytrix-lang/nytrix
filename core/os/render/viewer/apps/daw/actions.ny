;; Keywords: DAW action toolbar icon accessible
;; Shared labeled and compact SVG controls for the music workspaces.
module core.os.render.viewer.apps.daw.actions(explain,hint,button,icon,at,popup_at,menu_at,menu)
use core
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons

fn explain(str label) str {
   "Keep parameter help consistent in the panel, mixer and live control index."
   match label {
      "Attack (s)" -> "Time from pressing a key to peak level. Short attacks give a sharper start."
      "Decay (s)" -> "Time to fall from the peak to the sustain level."
      "Sustain" -> "Set the level held until you release the key."
      "Release (s)" -> "How long the sound takes to fade after you lift a key."
      "Unison" -> "Layer voices on the same note. More voices use more CPU."
      "Detune" -> "Spread unison pitches apart. Set Unison above one to hear the spread."
      "Cutoff" -> "Lower the cutoff to remove high frequencies and soften the sound."
      "Drive" -> "Increase saturation for a rougher tone. Check the master peak as you turn it up."
      "Resonance" -> "Emphasize frequencies around the filter cutoff."
      "Rate (Hz)" -> "Modulation cycles per second. Higher values move faster."
      "Depth" -> "Set how far the destination moves. Negative values reverse the direction."
      "Oscillator A" -> "Select a waveform or return to the original instrument sound."
      "Pan" -> "Position the channel from left to right. Zero is center."
      "Gain" -> "Set the output level. Watch the meter to avoid clipping."
      "Delay send" -> "Feed part of this channel into the shared delay."
      "Mute" -> "Silence this track while keeping its level."
      "Solo" -> "Listen to the selected tracks in isolation."
      "Octave" -> "Shift the live keyboard by an octave with Z and X."
      "Arm" -> "Record played notes into this track during playback."
      _ -> ""
   }
}

fn hint(str label) {
   def tip=explain(label)
   if tip!="" { gui.tooltip(tip) }
}

fn _draw(any id,str name,str label,str tip,f64 w,f64 h,bool selected,bool compact) bool {
   def z=gui.scale()
   def sprite=icons.icon_sprite(name,icons.sprite_pixels(18.0,z))
   def ready=is_dict(sprite) && int(sprite.get("tex",-1))>=0
   ;; Keep the caller's widget identity, caption and selected state when
   ;; decoding or uploading the artwork is unavailable.
   def caption=label!="" ? label : (tip!="" ? tip : name)
   def width=w>0.0 ? w : (compact && ready ? 30.0*z : 0.0)
   def height=h>0.0 ? h : 27.0*z
   def hit=gui.icon_button(id,ready ? sprite : -1,compact && ready ? "" : caption,width,height,selected,nil,caption)
   _=gui.tooltip(tip!="" ? tip : caption)
   hit
}

fn button(any id,str name,str label,str tip="",f64 w=0.0,f64 h=0.0,bool selected=false) bool {
   "SVG action with a visible caption, keyboard focus and a descriptive tooltip."
   _draw(id,name,label,tip,w,h,selected,false)
}

fn icon(any id,str name,str label,str tip="",f64 w=0.0,f64 h=0.0,bool selected=false) bool {
   "Compact SVG action with an accessible label and text fallback."
   _draw(id,name,label,tip,w,h,selected,true)
}

fn at(any id,str name,str label,str tip,list rect,any style=nil,bool selected=false,bool toggle=false,bool compact=false) bool {
   "SVG action at an explicit rectangle, preserving focus, tooltip and accessible role."
   def sprite=icons.icon_sprite(name,icons.sprite_pixels(18.0,gui.scale()))
   def ready=is_dict(sprite) && int(sprite.get("tex",-1))>=0
   def caption=label!="" ? label : (tip!="" ? tip : name)
   def hit=gui.icon_button_at(id,ready ? sprite : -1,compact && ready ? "" : caption,rect,selected,style,caption,toggle)
   _=gui.tooltip(tip!="" ? tip : caption)
   hit
}

;; One anchored menu idiom for the shell, clip context and mixer. Recompute
;; the anchor every frame so resizing never leaves a detached popup.
fn popup_at(str popup,list rect,bool hit,f64 width,bool menu=true) bool {
   if hit {
      if gui.popup_open(popup) { gui.close_popup() }
      else { _=gui.open_popup(popup,float(rect[0]),float(rect[1])+float(rect[3]),menu) }
   }
   _=gui._popup_anchor(gui._popup_key(popup),rect)
   gui.begin_popup(popup,width)
}

fn menu_at(str id,str label,str popup,list rect,f64 width) bool {
   def bool hit=gui.button_at(id,label+" ▾",rect,nil,false,gui.popup_open(popup),false,label+" menu")
   popup_at(popup,rect,hit,width)
}

fn menu(str id,str label,str popup,f64 width,f64 height,f64 popup_width) bool {
   menu_at(id,label,popup,gui._layout_rect(width,height),popup_width)
}
