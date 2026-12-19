;; Bounded binary state I/O. Publish a new file without overwriting an
;; existing destination, including when another process creates it mid-save.
module core.os.sound.daw.plugin.stateio(read,save)
use core
use core.os (file_remove)
use core.os.sys (sys_close_quiet)
use core.os.prim as os
use core.os.time (ticks)

#windows {
   #link "kernel32"
   extern "" {
      fn MultiByteToWideChar(u32 codepage,u32 flags,ptr input,i32 size,ptr output,i32 count) i32
      fn CreateFileW(ptr name,u32 access,u32 share,ptr security,u32 disposition,u32 flags,ptr template_file) ptr
      fn ReadFile(ptr handle,ptr data,u32 bytes,ptr done,ptr overlapped) i32
      fn WriteFile(ptr handle,ptr data,u32 bytes,ptr done,ptr overlapped) i32
      fn CloseHandle(ptr handle) i32
      fn CreateHardLinkW(ptr new_name,ptr existing_name,ptr reserved) i32
      fn DeleteFileW(ptr name) i32
   }
} #else {
   extern "" {
      fn mkstemp(ptr name) i32
      fn link(ptr existing_name,ptr new_name) i32
   }
} #endif

fn _wide(str file) ptr {
   #windows {
      def int n=MultiByteToWideChar(65001,8,cstr(file),-1,0,0)
      if n<=0 { return 0 }
      def ptr wide=zalloc(n*2)
      if !wide { return 0 }
      if MultiByteToWideChar(65001,8,cstr(file),-1,wide,n)!=n { free(wide) return 0 }
      return wide
   } #endif
   0
}

fn read(str file,ptr dest,int capacity) int {
   if file=="" || !dest || capacity<=0 { return -1 }
   #windows {
      def ptr name=_wide(file)
      if !name { return -1 }
      def ptr handle=CreateFileW(name,0x80000000,1,0,3,128,0)
      free(name)
      if !handle || int(handle)==-1 { return -1 }
      def ptr done=zalloc(4)
      if !done { _=CloseHandle(handle) return -1 }
      mut int n=0
      while n<capacity {
         if ReadFile(handle,ptr_add(dest,n),capacity-n,done,0)==0 { n=-1 break }
         def int got=load32(done)
         if got==0 { break }
         n+=got
      }
      free(done)
      _=CloseHandle(handle)
      return n
   } #else {
      def int fd=__open_raw(file,0,0)
      if fd<0 { return -1 }
      mut int n=0
      while n<capacity {
         def int got=__read_fd_raw(fd,ptr_add(dest,n),capacity-n)
         if got<0 { n=-1 break }
         if got==0 { break }
         n+=got
      }
      sys_close_quiet(fd)
      return n
   } #endif
}

fn save(str file,ptr data,int count) bool {
   if file=="" || !data || count<0 { return false }
   #windows {
      def ptr name=_wide(file)
      def ptr temp=_wide(file+".ny-state-"+to_str(os.pid())+"-"+to_str(ticks()))
      if !name || !temp {
         if name { free(name) }
         if temp { free(temp) }
         return false
      }
      def ptr handle=CreateFileW(temp,0x40000000,0,0,1,128,0)
      if !handle || int(handle)==-1 { free(temp) free(name) return false }
      def ptr done=zalloc(4)
      mut int n=0
      if !done { n=-1 }
      while n>=0 && n<count {
         if WriteFile(handle,ptr_add(data,n),count-n,done,0)==0 { n=-1 break }
         def int wrote=load32(done)
         if wrote==0 { n=-1 break }
         n+=wrote
      }
      if done { free(done) }
      def bool closed=CloseHandle(handle)!=0
      def bool ok=closed && n==count && CreateHardLinkW(name,temp,0)!=0
      _=DeleteFileW(temp)
      free(temp) free(name)
      return ok
   } #else {
      def str pattern=file+".XXXXXX"
      def ptr temp=zalloc(pattern.len+1)
      if !temp { return false }
      memcpy(temp,cstr(pattern),pattern.len)
      def int fd=mkstemp(temp)
      if fd<0 { free(temp) return false }
      mut int n=0
      while n<count {
         def int wrote=__write_fd_raw(fd,ptr_add(data,n),count-n)
         if wrote<=0 { n=-1 break }
         n+=wrote
      }
      def bool closed=__close(fd)>=0
      def bool ok=closed && n==count && link(temp,cstr(file))==0
      _=file_remove(__cstr_to_str(temp))
      free(temp)
      return ok
   } #endif
}
