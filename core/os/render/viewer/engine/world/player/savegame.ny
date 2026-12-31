;; Save game for the practice grounds: credits, XP, the vault key, the keypad
;; door's code, the
;; current checkpoint and every fitted attachment, as key=value lines in
;; <config>/nytrix/museum-save.txt. Loaded once when play starts (play
;; still begins at the entrance hatch; the checkpoint serves the pause
;; menu's Return to checkpoint and respawns), written
;; a second after anything in it changes. NY_SAVE=0 turns it off;
;; NY_SAVE_FILE=<path> uses another file (headless tests use a scratch one).
module core.os.render.viewer.engine.world.player.savegame(file,load,tick,flush)
use core
use core.common as cmn
use core.os (file_read)
use core.os.render.viewer.base.shared.sessionfile as sessionfile
use core.os.path as path
use core.str as str
use core.os.render.viewer.engine.world.weapons.attachments as attach

fn file() str {
   "Where the save lives, or empty when saving is off."
   if cmn.env_trim("NY_SAVE")=="0" { return "" }
   def str forced=cmn.env_trim("NY_SAVE_FILE")
   if forced!="" { return forced }
   path.config_dir()+"/nytrix/museum-save.txt"
}

fn _text(dict d) str {
   mut str out="credits="+to_str(int(d.get("credits",0)))+"\n"
   out=out+"xp="+to_str(int(d.get("xp",0)))+"\n"
   out=out+"key="+(d.get("vault_key",false) ? "1" : "0")+"\n"
   out=out+"code="+(d.get("door_code",false) ? "1" : "0")+"\n"
   out=out+"checkpoint="+to_str(int(d.get("checkpoint",-1)))+"\n"
   out=out+"downs="+to_str(int(d.get("downs",0)))+"\n"
   ;; Read through dict .get: indexing these with [] read them as lists.
   def dict fits=d.get("fit",{})
   for name in d.get("owned_parts",{}).keys() { out=out+"own="+to_str(name)+"\n" }
   for slot in ["0","1","2","3",to_str(attach.SMG)] {
      def dict mounts=fits.get(to_str(slot),{})
      for mount in attach.MOUNTS() {
         def str name=to_str(mounts.get(to_str(mount),""))
         if name!="" { out=out+"fit="+to_str(slot)+"|"+to_str(mount)+"|"+name+"\n" }
      }
   }
   out
}

fn load(dict d) bool {
   "Apply the save to a fresh drill. True when one was read."
   def str at=file()
   if at=="" { return false }
   mut str text=""
   match file_read(at) {
      ok(data) -> { text=to_str(data) }
      err(_) -> { return false }
   }
   for line in str.split(text,"\n") {
      def str l=str.strip(to_str(line))
      def int eq=str.find(l,"=")
      if eq<=0 { continue }
      def str k=l[0:eq],v=l[eq+1:l.len]
      if k=="credits" { d["credits"]=int(str.atoi(v)) }
      elif k=="xp" { d["xp"]=int(str.atoi(v)) }
      elif k=="key" { d["vault_key"]=v=="1" }
      elif k=="code" { d["door_code"]=v=="1" }
      elif k=="checkpoint" { d["checkpoint"]=int(str.atoi(v)) }
      elif k=="downs" { d["downs"]=int(str.atoi(v)) }
      elif k=="fit" {
         def parts=str.split(v,"|")
         ;; A part fitted in a save from before prices stays unlocked.
         if parts.len==3 && attach.fit(d,int(str.atoi(to_str(parts[0]))),to_str(parts[1]),to_str(parts[2])) {
            if !d.contains("owned_parts") { d["owned_parts"]={} }
            d["owned_parts"][to_str(parts[2])]=1
         }
      }
      elif k=="own" {
         if !d.contains("owned_parts") { d["owned_parts"]={} }
         d["owned_parts"][v]=1
      }
   }
   d["save_text"]=_text(d)
   if cmn.env_truthy("NY_TARGET_TRACE") { print("[save] loaded",at,"credits",d.get("credits",0),"checkpoint",d.get("checkpoint",-1)) }
   true
}

fn tick(dict d,f64 dt) {
   "Write the save a second after it changes."
   def str at=file()
   if at=="" { return }
   def str now=_text(d)
   if now==to_str(d.get("save_text","")) { d["save_wait"]=0.0 return }
   def f64 wait=float(d.get("save_wait",0.0))+dt
   d["save_wait"]=wait
   if wait<1.0 { return }
   d["save_wait"]=0.0
   if sessionfile.write_text(at,now) {
      d["save_text"]=now
      if cmn.env_truthy("NY_TARGET_TRACE") { print("[save] wrote",at) }
   }
}

fn flush(dict d) {
   "Write a pending change now (before the play state is replaced, e.g. a world gate)."
   def str at=file()
   if at=="" { return }
   def str now=_text(d)
   if now==to_str(d.get("save_text","")) { return }
   if sessionfile.write_text(at,now) { d["save_text"]=now d["save_wait"]=0.0 }
}
