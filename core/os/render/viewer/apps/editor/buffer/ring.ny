;; Session-local Emacs-style kill ring. Keep bounded plain-text entries;
;; callers own editing transactions and never expose the ring on disk.
module core.os.render.viewer.apps.editor.buffer.ring(remember, rows, entry)
use core
use core.str as str
use core.math (min,max)

def MAX_ENTRIES=40
def MAX_TOTAL=4*1024*1024
def MAX_ENTRY=1024*1024

fn remember(any previous,str text) list {
   if text=="" || text.len>MAX_ENTRY { return previous }
   mut out=[text]
   mut total=text.len
   for old in previous {
      def value=to_str(old)
      if value==text || value=="" { continue }
      if out.len>=MAX_ENTRIES || total+value.len>MAX_TOTAL { break }
      out=out.append(value)
      total+=value.len
   }
   out
}

fn entry(any ring,int idx) str {
   if idx<0 || idx>=ring.len { return "" }
   to_str(ring.get(idx,""))
}

fn rows(any ring) list {
   mut out=[]
   for i in range(ring.len) {
      def text=entry(ring,i)
      def count=str.utf8_len(text)
      def stop=int(min(160,count))
      def excerpt=str.str_replace(str.str_replace(str.utf8_slice(text,0,stop),"\n"," ↵ "),"\t"," ")
      out=out.append([excerpt+(stop<count ? "…" : ""),"kill:"+to_str(i),to_str(text.len)+" bytes",excerpt,"edit"])
   }
   out
}
