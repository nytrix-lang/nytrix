;; Renderer-side identity only; no renderer dependencies or ownership.
;; A conventional tail ID remains the material's resource identity.
module core.os.render.viewer.graphics.texture.virtual.registry(register, unregister, table_for, word_matches)
use core

;; Zero is unregistered, descriptor+1 otherwise. Fixed storage avoids
;; dictionary deletion/tombstone semantics on recycled native texture IDs.
mut ptr _entries = 0

fn table_for(int tail) int {
   if tail <= 0 || tail >= 1024 || !_entries { return -1 }
   load32(_entries,tail*4)-1
}

fn register(int tail, int table) bool {
   if tail <= 0 || tail >= 1024 || table <= 0 || table >= 1024 { return false }
   if !_entries { _entries = zalloc(4096) }
   if !_entries { return false }
   store32(_entries,table+1,tail*4)
   true
}

fn unregister(int tail) {
   if _entries && tail > 0 && tail < 1024 { store32(_entries,0,tail*4) }
}

fn word_matches(int tail, int word) bool {
   def table = table_for(tail)
   if table < 0 { return (word & 0x00800000) == 0 }
   (word & 0x0080ffff) == (0x00800000 | table)
}
