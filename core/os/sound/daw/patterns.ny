;; Legacy step transforms operate on the bounded grid and commands together.
;; Complete clip variation also carries explicit polyphonic notes.
module core.os.sound.daw.patterns(transform,variation)
use core
use core.os.sound.daw.timeline as tl

fn transform(dict track,int clip,int first,int width,str op,int amount=0) bool {
   def source=tl.block(track,clip,first,width)
   if source.len!=2 { return false }
   mut notes=[]
   mut commands=[]
   for i in range(width) {
      mut int index=int(i)
      if op=="reverse" { index=width-1-i }
      elif op=="rotate" { index=(i+width-amount%width)%width }
      elif op!="clear" && op!="transpose" { return false }
      mut int note=int(source[0][index])
      if op=="transpose" && note!=0 {
         note+=amount
         if note<1 || note>127 { return false }
      }
      notes=notes.append(op=="clear" ? 0 : note)
      commands=commands.append(op=="clear" ? 0 : int(source[1][index]))
   }
   tl.paste(track,clip,first,[notes,commands])
}

fn variation(dict song,int bar) int {
   "Give one bar an independent copy. Protect unused banks containing live clips or commands."
   def bars=song["bars"]
   if bar<0 || bar>=bars.len { return -1 }
   def int source=int(bars[bar][0])
   for dest in range(tl.PATTERNS) {
      mut free_bank=true
      for b in bars { if b[0]==dest { free_bank=false break } }
      if !free_bank { continue }
      for t in song["tracks"] {
         if tl.note_events(t,dest).len>0 { free_bank=false break }
         for i in range(tl.STEPS) {
            if t["patterns"][dest][i]!=0 || t["commands"][dest*tl.STEPS+i]!=0 { free_bank=false break }
         }
         if !free_bank { break }
      }
      if !free_bank { continue }
      for t in song["tracks"] {
         if !tl.clip_paste(t,dest,tl.clip_block(t,source)) { return -1 }
      }
      bars[bar][0]=dest
      return dest
   }
   -1
}
