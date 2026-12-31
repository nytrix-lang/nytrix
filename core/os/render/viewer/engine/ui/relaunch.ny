;; Keywords: renderer switch backend restart relaunch exec vulkan opengl
;; Switches the renderer from the Options page: the process re-executes
;; itself (same binary, same arguments) with the other backend flag, so
;; every GPU resource is rebuilt by the backend that owns it. Options are
;; saved by the caller first, so the new process starts with them.
module core.os.render.viewer.engine.ui.relaunch(with_backend, command_line, rewrite)
use core
use core.mem
use core.str as str

#linux {
   extern "" {
      fn open(ptr path,i32 flags) i32
      fn read(i32 fd,ptr buf,i64 size) i64
      fn close(i32 fd) i32
      fn execv(ptr path,ptr argv) i32
   }
}

def list _FLAGS=["-vk","--vk","-vulkan","--vulkan","-gl","--gl","-opengl","--opengl","-webgl","--webgl","-auto","--auto"]

fn _is_flag(str a) bool {
   def str l=str.lower(a)
   for f in _FLAGS { if to_str(f)==l { return true } }
   false
}

fn command_line() list {
   "This process's argv from /proc/self/cmdline (argv[0] included), or [] when unreadable."
   mut list out=[]
   #linux {
      def int cap=1<<16
      def ptr buf=zalloc(cap+1)
      if !buf { return out }
      defer { free(buf) }
      def int fd=open(cstr("/proc/self/cmdline"),0)
      if fd<0 { return out }
      mut int used=0
      while used<cap {
         def int n=int(read(fd,buf+used,cap-used))
         if n<0 { close(fd) return [] }
         if n==0 { break }
         used+=n
      }
      close(fd)
      if used==cap || (used>0 && load8(buf,used-1)!=0) { return [] }
      mut int start=0
      for i in range(used) {
         if load8(buf,i)==0 {
            out=out.append(str.cstr_to_str(buf+start))
            start=i+1
         }
      }
   }
   out
}

fn rewrite(list argv,str name) list {
   "argv with every backend flag replaced by -gl or -vk (right after --engine when present, else last)."
   def str flag=name=="gl" ? "-gl" : "-vk"
   mut list next=[]
   mut bool placed=false
   for i in range(argv.len) {
      def str a=to_str(argv[i])
      if i>0 && _is_flag(a) { continue }
      next=next.append(a)
      if i>0 && !placed && a=="--engine" { next=next.append(flag) placed=true }
   }
   if !placed { next=next.append(flag) }
   next
}

fn with_backend(str name) bool {
   "Re-executes this process with `-gl` or `-vk` in place of any backend flag. Returns false when exec is unavailable or fails (the caller keeps running)."
   ;; The same image and argv (run as a script, argv[0] is the script and
   ;; /proc/self/exe the compiled program, which expects exactly that).
   def list argv=command_line()
   if argv.len==0 { return false }
   def list next=rewrite(argv,name)
   print("[renderer] relaunch",next)
   #linux {
      def ptr table=zalloc((next.len+1)*8)
      if !table { return false }
      mut list keep=[]
      for i in range(next.len) {
         def str a=to_str(next[i])
         def ptr p=zalloc(a.len+1)
         if !p { for prev in keep { free(prev) } free(table) return false }
         memcpy(p,a,a.len)
         keep=keep.append(p)
         store64_h(table,p,i*8)
      }
      execv(cstr("/proc/self/exe"),table)
      ;; Only reached when exec failed.
      for p in keep { free(p) }
      free(table)
   }
   false
}
