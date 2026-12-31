;; Scene invalidation is also usable by offline tools without importing the
;; renderer, scene author, procedural rigs or preview generators.
module core.os.render.viewer.play.museum.scene_key(key)
use core
use core.os (file_read)
use core.os.fs as fs
use core.os.path as path
use core.os.sys as sys
use core.math.hash as digest
use core.common as cmn
use core.str (str_slice,join,startswith)

;; Raise when the encoded layout changes without a source file changing.
def int CACHE_EDITION=2

fn _stamp(str file,ptr info) str {
   "Size and mtime of a file. The caller also reads the mtime from the stat buffer."
   mut number=332
   #aarch64 { number=291 } #endif
   if sys.syscall(number,-100,file,0,2047,info)!=0 { return "" }
   to_str(load64_i(info,40))+"."+to_str(load64_i(info,112))+"."+to_str(load32(info,120))
}

fn _mtime(ptr info) int { load64_i(info,112)*1000000000+load32(info,120) }

fn _stamp_dir(str dir,str ext,ptr info) str {
   mut str out=""
   if dir=="" || !fs.is_dir(dir) { return out }
   for name in fs.list_dir(dir) {
      def str n=to_str(name)
      if n.len<ext.len || str_slice(n,n.len-ext.len,n.len)!=ext { continue }
      out=out+n+"="+_stamp(path.join(dir,n),info)+";"
   }
   out
}

def list _walk_prefixes=["core.os.render.viewer.",
   "core.math.parse.3d.","core.math.physics."]
def int HEADER=4096

fn _uses(str file,ptr scratch,int size) list {
   ;; Most modules reach the first function within one page. Only fall
   ;; back to a whole file when the header itself extends past that page.
   mut int n=0
   match sys.sys_open(file,0,0) {
      ok(fd) -> {
         match sys.sys_read(fd,scratch,HEADER) { ok(count) -> { n=count } err(e) -> { _=e } }
         _=sys.sys_close_quiet(fd)
      }
      err(e) -> { _=e }
   }
   if n>0 {
      if n==size { return _imports(scratch,n) }
      mut int i=0
      while i+3<n {
         if load8(scratch,i)==10 && load8(scratch,i+1)==102 && load8(scratch,i+2)==110 && load8(scratch,i+3)==32 {
            return _imports(scratch,i)
         }
         i+=1
      }
   }
   match file_read(file) {
      ok(text) -> { return _imports(ptr_add(text,0),text.len) }
      err(e) -> { _=e }
   }
   []
}

fn _imports(ptr raw,int n) list {
   mut list out=[]
   mut int i=0
   while i+3<n {
      def int first=load8(raw,i)
      if first==102 && load8(raw,i+1)==110 && load8(raw,i+2)==32 { break }
      if first==117 && load8(raw,i+1)==115 && load8(raw,i+2)==101 && load8(raw,i+3)==32 {
         i+=4
         def int start=i
         while i<n {
            def int c=load8(raw,i)
            if c<=32 || c==40 { break }
            i+=1
         }
         def ptr buf=malloc(i-start+1)
         if !buf { return out }
         memcpy(buf,ptr_add(raw,start),i-start)
         store8(buf,0,i-start)
         def str name=init_str(buf,i-start)
         for prefix in _walk_prefixes {
            if startswith(name,prefix) { out=out.append(name) break }
         }
      }
      while i<n && load8(raw,i)!=10 { i+=1 }
      i+=1
   }
   out
}

fn _closure_stamps(str root,ptr info,ptr scratch) dict {
   "Stamp the session and every generator source it reaches."
   mut list queue=["core.os.render.viewer.play.museum.session"]
   mut dict seen={}
   mut list parts=[]
   mut int newest=0
   mut int i=0
   while i<queue.len {
      def str mod_name=to_str(queue[i])
      i+=1
      def str base=path.join(root,mod_name.replace(".","/"))
      mut str file=base+".ny"
      mut str stamp=_stamp(file,info)
      if stamp=="" {
         file=path.join(base,"mod.ny")
         stamp=_stamp(file,info)
         if stamp=="" { continue }
      }
      def int stamp_ns=_mtime(info)
      if stamp_ns>newest { newest=stamp_ns }
      parts=parts.append(mod_name+"="+stamp+";")
      for name in _uses(file,scratch,load64_i(info,40)) {
         if seen.contains(name) { continue }
         seen[name]=true
         queue=queue.append(name)
      }
   }
   {"text":join(parts,""),"newest":newest}
}

fn key(str models,str spec,bool live_ground,int edition,bool kelp) str {
   "Digest of every input of a generated scene; empty when it cannot be formed."
   if models=="" { return "" }
   def ptr info=malloc(256+HEADER)
   if !info { return "" }
   defer { free(info) }
   def str root=path.dirname(path.dirname(path.dirname(models)))
   mut str text="museum-glb-"+to_str(CACHE_EDITION)+"|"+spec+"|"+(live_ground ? "1" : "0")
   text=text+"|player:"+to_str(edition)+(kelp ? "-kelp1" : "")
   ;; The merge and the room partitions change the authored nodes too.
   text=text+"|merge:"+(cmn.env_falsey("NY_MUSEUM_MERGE") ? "0" : "1")+"|rooms:"+(cmn.env_falsey("NY_MUSEUM_ROOMS") ? "0" : "1")
   text=text+"|models:"+_stamp_dir(models,".glb",info)+_stamp_dir(path.join(models,"props"),".glb",info)+_stamp_dir(path.join(models,"humanoid"),".glb",info)+_stamp_dir(path.join(models,"weapons"),".glb",info)+_stamp_dir(path.join(path.join(models,"weapons"),"guns"),".glb",info)
   def dict walked=_closure_stamps(root,info,info+256)
   def str sources=to_str(walked.get("text",""))
   def int newest=int(walked.get("newest",0))
   def str exe=_stamp("/proc/self/exe",info)
   ;; Without the sources (an installed build), the executable is the code.
   ;; When a source file is newer than this executable, the running binary is
   ;; stale: include its own stamp so it cannot write a scene under the fresh
   ;; source key and poison the rebuilt binary's cache entry.
   mut str code="exe="+exe
   if sources.len>0 {
      code=sources
      if exe=="" || newest>_mtime(info) { code=sources+"|exe="+exe }
   }
   text=text+"|"+code
   digest.sha256_hex(text)
}
