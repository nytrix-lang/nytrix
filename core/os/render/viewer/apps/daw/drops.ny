;; Drag payloads carry stable project coordinates. Only a valid release edits
;; the project, through the same chain and clip operations as keyboard edits.
module core.os.render.viewer.apps.daw.drops(active,begin_frame,scopes,slot,device_target,track_target,clip)
use core
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.apps.daw.chains as chains
use core.os.render.viewer.apps.daw.effects as effects
use core.os.render.viewer.apps.daw.session as session
use core.os.render.viewer.apps.daw.selection as selection
use core.os.render.viewer.apps.daw.generate as generate
use core.os.render.window.consts as key
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.rack as rack

fn active() bool { gui.drag_active("daw_device") || gui.drag_active("daw_clip") || gui.drag_active("daw_patch") || gui.drag_active("daw_gen") }

fn begin_frame() {
   if gui.drag_active("daw_device") { gui.drag_feedback("Drop on a slot, strip or track") }
   if gui.drag_active("daw_clip") { gui.drag_feedback("Drag to an empty slot · Ctrl copies") }
   if gui.drag_active("daw_patch") { gui.drag_feedback("Drop on a track") }
   if gui.drag_active("daw_gen") { gui.drag_feedback("Drop on a clip slot") }
}

fn _device(dict s,dict p,int lane,int strip,int at) bool {
   def slots=chains.chain(s,lane,strip)
   def from=int(p.get("slot",-1))
   def bool copy=(gui.input_mods()&(key.MOD_CONTROL|key.MOD_ALT))!=0
   def local=from>=0 && lane==p["lane"] && strip==p["strip"] && !copy
   def dest=at<0 ? slots.len-(local ? 1 : 0) : at
   if local && from==dest { gui.drag_feedback("Already here") return false }
   if !local && slots.len>=rack.slots { gui.drag_feedback("Chain full") return false }
   def name=strip>=1 && strip<=4 ? rack.labels[strip] : s["doc"]["tracks"][lane]["name"]+" · "+rack.labels[strip]
   mut list candidate=[]
   if p.contains("recipe") {
      if slots.len>0 { gui.drag_feedback("Needs an empty chain") return false }
      candidate=effects.recipe(int(p["recipe"]),strip==5)
      if candidate.len==0 { gui.drag_feedback("Unavailable per voice") return false }
      gui.drag_feedback("Load chain · "+name)
   } else {
      mut item={}
      if from>=0 {
         def source=chains.chain(s,int(p["lane"]),int(p["strip"]))
         if from>=source.len { return false }
         item=source[from]
      } else { item=effects.create(int(p["kind"])) }
      if !effects.allowed(int(item["kind"]),strip==5) { gui.drag_feedback("Unavailable per voice") return false }
      gui.drag_feedback((local ? "Move" : (from>=0 ? "Copy" : "Insert"))+" · "+name+" · "+to_str(dest+1))
      if at>=0 {
         def r=gui.last_item_rect()
         def x=float(r[0])+(local && from<dest ? float(r[2])-4.0 : 1.0)
         gui.paint_rect(x,float(r[1])+2.0,3.0,float(r[3])-4.0,gui.theme_color("accent"))
      }
      if gui.mouse_down() { return false }
      candidate=chains.place(slots,item,local ? from : -1,dest)
   }
   if gui.mouse_down() || candidate.len==0 || !chains.set_chain(s,lane,strip,candidate) { return false }
   if lane==int(s["track"]) && strip==chains.scope_strip(int(s.get("front_scope",0))) {
      s["device_slot"]=dest
      s["device_add"]=false
   }
   if strip>=1 && strip<=4 { s["synth_node"]="slot"+to_str(dest) }
   s["message"]="Updated "+name
   true
}

fn device_target(dict s,int lane,int strip,int at=-1) bool {
   def payload=gui.drop_target("daw_device",nil,true)
   is_dict(payload) && _device(s,payload,lane,strip,at)
}

fn track_target(dict s,int lane) {
   if gui.drag_active("daw_patch") {
      def patch=gui.drop_target("daw_patch",nil,true)
      if !is_dict(patch) { return }
      def int sound=int(patch.get("patch",-1))
      if sound<0 || sound>=tl.patches.len { return }
      def str name=to_str(s["doc"]["tracks"][lane]["name"])
      gui.drag_feedback("Use "+to_str(tl.patches[sound])+" on "+name)
      if !gui.mouse_down() && session.set_patch(s,lane,sound) { s["message"]=name+" now plays "+to_str(tl.patches[sound]) }
      return
   }
   if !gui.drag_active("daw_device") { return }
   def payload=gui.drop_target("daw_device",nil,true)
   if is_dict(payload) {
      def strip=int(payload.get("strip",0))
      ;; Group and master buses are shared. Their track targets create
      ;; independent copies on the chosen track.
      _=_device(s,payload,lane,strip>=1 && strip<=4 ? 0 : strip,-1)
   }
}

fn scopes(dict s,int lane) {
   if !gui.drag_active("daw_device") { return }
   def rect=gui.last_item_rect()
   def width=float(rect[2])/3.0
   for i in range(3) {
      def p=gui.drop_target("daw_device",[float(rect[0])+i*width,rect[1],width,rect[3]],true)
      if is_dict(p) { _=_device(s,p,lane,[0,5,6][i],-1) return }
   }
}

fn slot(dict s,int lane,int strip,int i,str name) bool {
   _=gui.drag_source("daw_device",{"lane":lane,"strip":strip,"slot":i},name)
   device_target(s,lane,strip,i)
}

fn _occupied(dict t,int bank) bool { selection.occupied(t,bank) }

;; Session and Arrangement pass their slot (bank or bar): a drag moves the
;; clip, or the whole selection when it is part of it; Ctrl or Alt copies.
;; The legacy bank grid passes no slot and copies into empty banks.
fn clip(dict s,int lane,int bank,str label,int slot=-1) {
   def tracks=s["doc"]["tracks"]
   def t=tracks[lane]
   ;; A generated pattern (Generate panel) lands in any clip slot as one edit.
   def made=gui.drop_target("daw_gen",nil,true)
   if is_dict(made) {
      gui.drag_feedback((_occupied(t,bank) ? "Replace notes · " : "Place · ")+t["name"]+" · "+label)
      if !gui.mouse_down() && generate.apply(s,lane,bank,made.get("rows",[]),int(made.get("steps",tl.STEPS))) {
         s["message"]="Generated pattern placed in "+t["name"]+" · "+label
      }
   }
   def int at=slot<0 ? bank : slot
   if gui.active_id()==gui.last_item_id() && _occupied(t,bank) {
      def int n=slot>=0 && selection.holds(s,lane,at) ? selection.total(s) : 1
      _=gui.drag_source("daw_clip",[lane,bank,at,slot>=0],n>1 ? to_str(n)+" clips" : label)
   }
   def p=gui.drop_target("daw_clip",nil,true)
   if !is_list(p) { return }
   if slot<0 || p.len<4 || !p[3] {
      if lane==p[0] && bank==p[1] { gui.drag_feedback("Same pattern") return }
      if _occupied(t,bank) { gui.drag_feedback("Pattern occupied") return }
      mut int links=0
      for bar in s["doc"]["bars"] { if bar[0]==bank { links+=1 } }
      gui.drag_feedback("Copy · "+t["name"]+" · "+label+(links>1 ? " · "+to_str(links)+" linked bars" : ""))
      if gui.mouse_down() { return }
      if session.set_clip_block(s,lane,bank,tl.clip_block(tracks[p[0]],int(p[1]))) {
         s["message"]="Copied to "+t["name"]+" · "+label
      }
      return
   }
   def int from_lane=int(p[0]),from_slot=int(p[2])
   def bool copy=(gui.input_mods()&(key.MOD_CONTROL|key.MOD_ALT))!=0
   def bool group=selection.holds(s,from_lane,from_slot) && selection.total(s)>1
   def list moving=group ? selection.cells(s) : [[from_lane,from_slot]]
   def int dl=lane-from_lane,ds=at-from_slot
   if dl==0 && ds==0 { gui.drag_feedback(copy ? "Copy · choose another slot" : "Same place") return }
   def dict plan=selection.move_plan(s,moving,dl,ds,copy)
   if !plan["ok"] { gui.drag_feedback(plan["why"]) return }
   def int linked=int(plan["linked"])
   def str what=group ? to_str(moving.len)+" clips → "+t["name"] : t["name"]+" · "+label
   gui.drag_feedback((copy ? "Copy · " : "Move · ")+what+(linked>0 ? " · empties "+to_str(linked)+" linked bar"+(linked==1 ? "" : "s") : "")+(copy ? "" : " · Ctrl copies"))
   if gui.mouse_down() { return }
   _=selection.move_cells(s,moving,dl,ds,copy,group)
}
