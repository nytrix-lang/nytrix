;; A long session must never take the machine down with it. The editor reads
;; its own resident size twice a second and leaves with a message at the
;; limit; the kernel refuses data mappings a little above that, for a runaway
;; inside one frame.
module core.os.render.viewer.base.diagnostics.memguard(arm,check,limit_mb)
use core
use core.str as str
use core.os (ticks,env)
use core.os.sys as sys

mut int _cap_mb= -1
mut int _cap_next=0

fn _installed_mb() int {
   ;; sysinfo: total memory in units, then the unit size.
   mut int mb=0
   #linux {
      def ptr p=malloc(128)
      memset(p,0,128)
      #x86_64 { sys.syscall(99,p) } #endif
      #aarch64 { sys.syscall(179,p) } #endif
      mb=load64_h(p,32)/1048576*int(load32(p,104))
      free(p)
   }
   mb
}

fn limit_mb() int { _cap_mb }

fn arm() {
   "Set the limit: NY_MEMORY_LIMIT_MB, or a third of the installed memory from 3 to 12 GB. 0 turns it off."
   _cap_mb=0
   if os()!="linux" { return }
   def text=env("NY_MEMORY_LIMIT_MB")
   if is_str(text) && text.len>0 { _cap_mb=str.atoi(text) }
   else {
      def int third=_installed_mb()/3
      _cap_mb=third<3072 ? 3072 : (third>12288 ? 12288 : third)
   }
   if _cap_mb<=0 { _cap_mb=0 return }
   #linux {
      ;; RLIMIT_DATA counts private writable mappings, the driver's included.
      def ptr r=malloc(16)
      def int bytes=(_cap_mb+2048)*1048576
      store64(r,bytes,0) store64(r,bytes,8)
      #x86_64 { sys.syscall(302,0,2,r,0) } #endif
      #aarch64 { sys.syscall(261,0,2,r,0) } #endif
      free(r)
   }
}

fn check(int now) {
   if _cap_mb<0 { arm() }
   if _cap_mb==0 || now<_cap_next { return }
   _cap_next=now+500000000
   def int used=int(__heap_collect(20))/1024
   if used<_cap_mb { return }
   eprint("[editor] stopped at "+to_str(used)+" MB of memory (limit "+to_str(_cap_mb)+" MB, NY_MEMORY_LIMIT_MB). This is a leak: please report it.")
   exit(86)
}
