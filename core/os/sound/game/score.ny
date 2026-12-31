;; A device-independent score conductor. Phase comes from the playback
;; cursor, so a dropped video frame cannot move the musical downbeat.
module core.os.sound.game.score(create,control,advance,scene,render,release,export_stems,preview,names)
use core
use core.os (file_exists,file_remove)
use core.os.sound.game.synth as synth
use core.os.sound.source as source
use core.os.sound.mixer (load16_s,clamp_s16)

def list names=["felt","pulse","drums","bells","deep"]

fn create() dict {
   {"state":"calm","beat":-1,"start":0,"from":[0.0,0.0,0.0,0.0,0.0],
      "weights":[0.0,0.0,0.0,0.0,0.0],"gain":[1.0,1.0,1.0,1.0,1.0],"mute":0,"solo":0}
}

fn control(dict s,int part,f64 gain,bool mute=false,bool solo=false) bool {
   if part<0 || part>=names.len || !(gain>=0.0 && gain<=2.0) { return false }
   s["gain"][part]=gain
   def int bit=1<<part
   s["mute"]=mute ? int(s["mute"])|bit : int(s["mute"])&(~bit)
   s["solo"]=solo ? int(s["solo"])|bit : int(s["solo"])&(~bit)
   true
}

fn scene(dict state,f64 depth,f64 energy) str {
   if depth>0.025 { return "underwater" }
   if state.get("victory",false) || state.get("won",false) { return "victory" }
   if energy>0.32 || state.get("conflict",false) { return "conflict" }
   if energy>0.03 || state.get("driving",false) || state.get("alert",false) { return "tension" }
   state.get("calm",false) ? "calm" : "explore"
}

fn _weights(str name) list {
   if name=="underwater" { return [0.19,0.10,0.0,0.08,0.86] }
   if name=="victory" { return [0.73,0.36,0.18,0.95,0.0] }
   if name=="conflict" { return [0.38,0.86,0.96,0.27,0.0] }
   if name=="tension" { return [0.50,0.70,0.21,0.09,0.0] }
   if name=="calm" { return [0.48,0.0,0.0,0.13,0.0] }
   [0.68,0.22,0.0,0.42,0.0]
}

fn advance(dict s,str requested,int frame) list {
   "Latch the highest energy event until the beat, then smoothstep for one beat."
   def int phase=(frame%480000)/30000
   def int prior=int(s["beat"])
   if requested!=s["state"] && (requested=="victory" || (requested=="conflict" && s.get("accent","")!="victory")) {
      s["accent"]=requested
   }
   if phase!=prior {
      def str next=requested=="underwater" ? requested : to_str(s.get("accent",requested))
      if s.contains("accent") { s.remove("accent") }
      if prior<0 || next!=s["state"] {
         ;; Finish the preceding fade even when a caller samples only beats.
         s["from"]=prior<0 ? s["weights"] : _weights(s["state"])
         s["state"]=next s["start"]=phase
      }
      else { s["start"]=-1 }
      s["beat"]=phase
   }
   def f64 t=phase==int(s["start"]) ? float(frame%30000)/30000.0 : 1.0
   def f64 k=t*t*(3.0-2.0*t)
   def list goal=_weights(s["state"])
   mut list weights=[],mix=[]
   for i in range(names.len) {
      def f64 a=float(s["from"][i]),v=a+(float(goal[i])-a)*k
      def int solo=int(s["solo"]),bit=1<<i
      def bool silent=(int(s["mute"])&bit)!=0 || (solo!=0 && (solo&bit)==0)
      weights=weights.append(v)
      mix=mix.append(silent ? 0.0 : v*float(s["gain"][i]))
   }
   s["weights"]=weights
   mix
}

fn render(int seed) list {
   mut list bank=[]
   for i in range(names.len) { bank=bank.append(synth.layer(i,seed)) }
   bank
}

fn release(list bank) { for clip in bank { synth.release(clip) } }

fn export_stems(list bank,str prefix) bool {
   if prefix=="" || bank.len!=names.len { return false }
   for name in names { if file_exists(prefix+"-"+name+".wav") { return false } }
   for i in range(names.len) {
      if !source.write_wav(bank[i],prefix+"-"+names[i]+".wav") {
         for j in range(i) { _=file_remove(prefix+"-"+names[j]+".wav") }
         return false
      }
   }
   true
}

fn preview(list bank,list sections) list {
   "Render one pass through a generated bank. One state per beat, using the live conductor."
   if sections.len!=16 || bank.len!=5 { return [] }
   for clip in bank {
      if source.length(clip)!=480000 || source.source_channels(clip)!=2 || source.source_bits(clip)!=16 || source.source_rate(clip)!=48000 { return [] }
   }
   def ptr out=zalloc(1920000)
   if !out { return [] }
   def s=create()
   mut list before=advance(s,sections[0],0)
   ;; Linear interpolation inside 5 ms blocks avoids control-rate edges.
   for chunk in range(2000) {
      def int first=chunk*240
      def list after=advance(s,sections[(first+240)/30000%16],first+240)
      for part in range(5) {
         def ptr src=bank[part][1]["ptr"]
         mut f64 gain=float(before[part])
         def f64 step=(float(after[part])-gain)/240.0
         mut int off=first*4
         while off<(first+240)*4 {
            store16(out,clamp_s16(load16_s(out,off)+int(gain*float(load16_s(src,off)))),off)
            store16(out,clamp_s16(load16_s(out,off+2)+int(gain*float(load16_s(src,off+2)))),off+2)
            gain+=step off+=4
         }
      }
      before=after
   }
   source.make_memory_source(out,1920000,2,48000,16)
}
