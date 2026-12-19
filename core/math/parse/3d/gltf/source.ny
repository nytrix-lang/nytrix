;; Files and transient, explicitly registered generated GLBs share the loader.
;; Memory sources are scene-owned, never discovered as on-disk assets.
module core.math.parse.3d.gltf.source(read,register_memory,forget_memory,is_memory)
use core
use core.os (file_read,ticks)
use core.str as str

mut str _key_a=""
mut str _raw_a=""
mut str _key_b=""
mut str _raw_b=""

fn is_memory(str file) bool { str.startswith(file,"ny-memory://") }

fn _binary_string(any blob) str {
   def p=malloc(blob.len+1)
   if !p { return "" }
   init_str(p,blob.len)
   def ptr src=blob
   memcpy(p,src,blob.len)
   store8(p,0,blob.len)
   p
}

fn register_memory(str name,any blob) str {
   "Register one pending generated GLB; the caller owns its scene lifetime."
   if (!is_bytes(blob) && !is_str(blob)) || blob.len<20 || (_key_a!="" && _key_b!="") { return "" }
   def str key="ny-memory://"+name+"-"+to_str(ticks())+".glb"
   if key==_key_a || key==_key_b { return "" }
   def str raw=_binary_string(blob)
   if raw.len!=blob.len { return "" }
   ;; Keep the original binary string alive for reload and copy-on-write export.
   if _key_a=="" {
      _raw_a=own(raw)
      _key_a=own(key)
   } else {
      _raw_b=own(raw)
      _key_b=own(key)
   }
   key
}

fn forget_memory(str file) bool {
   if file=="" { return false }
   if file==_key_a { _raw_a="" _key_a="" return true }
   if file==_key_b { _raw_b="" _key_b="" return true }
   false
}

fn read(str file) Result<str,int> {
   if is_memory(file) {
      if file==_key_a && _raw_a.len>0 { return ok(_raw_a) }
      if file==_key_b && _raw_b.len>0 { return ok(_raw_b) }
      return err(-2)
   }
   file_read(file)
}
