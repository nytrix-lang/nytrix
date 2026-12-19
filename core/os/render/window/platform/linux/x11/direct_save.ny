;; XDS writes into a private sibling, then the receiver atomically publishes
;; a regular file. Never hand a drag source an existing destination pathname.
module core.os.render.window.platform.linux.x11.direct_save(valid_name, targets, folder_at, prepare, publish, discard)
use core
use core.os (ticks, pid)
use core.os.fs as fs
use core.os.path as path
use core.os.proc as proc
use core.os.sys as sys
use core.str as str

fn valid_name(str name) bool {
   if name.len==0 || name.len>255 || name=="." || name==".." || path.has_sep(name) || !str.utf8_valid(name) { return false }
   for i in range(name.len) {
      def c=load8(name,i)
      if c<32 || c==127 { return false }
   }
   true
}

fn targets(list input) list {
   mut result=[]
   for entry in input {
      if !is_dict(entry) { continue }
      def bounds=entry.get("bounds",[])
      def folder=entry.get("folder","")
      if !is_list(bounds) || bounds.len!=4 || !is_str(folder) || !path.is_abs(folder) || path.normalize(folder)!=folder { continue }
      if bounds[2]<=0 || bounds[3]<=0 { continue }
      result=result.append({"bounds": [bounds[0],bounds[1],bounds[2],bounds[3]], "folder":folder})
   }
   result
}

fn folder_at(list regions,int x,int y) str {
   for entry in regions {
      def b=entry["bounds"]
      if x>=b[0] && y>=b[1] && x-b[0]<b[2] && y-b[1]<b[3] {
         def folder=entry["folder"]
         if fs.is_dir(folder) && __access(folder,__tag(3))==0 { return folder }
         return ""
      }
   }
   ""
}

fn _fd_path(int fd) str { proc.readlink("/proc/self/fd/"+to_str(fd)) }

fn _stat(int fd,str name,ptr buffer) int {
   mut nr=332
   #aarch64 { nr=291 } #endif
   sys.syscall(nr,fd,name,256,257,buffer)
}

fn _unlink(int fd,str name,int flags=0) int {
   mut nr=263
   #aarch64 { nr=35 } #endif
   sys.syscall(nr,fd,name,flags)
}

fn prepare(str folder,str name) dict {
   #linux {
      #arm { return dict(0) } #endif
      if !valid_name(name) || !path.is_abs(folder) || path.normalize(folder)!=folder { return dict(0) }
      mut flags=0x290000
      #aarch64 { flags=0x284000 } #endif
      def int parent=__open_raw(folder,flags,0)
      if parent<0 { return dict(0) }
      def physical=_fd_path(parent)
      def buf=zalloc(256)
      if !buf { sys.sys_close_quiet(parent) return dict(0) }
      defer { free(buf) }
      if !path.is_abs(physical) || _stat(parent,name,buf)!= -2 {
         sys.sys_close_quiet(parent)
         return dict(0)
      }
      def stage=".ny-xds-"+to_str(pid())+"-"+to_str(ticks())
      mut mkdirat=258, openat=257
      #aarch64 { mkdirat=34 openat=56 } #endif
      if sys.syscall(mkdirat,parent,stage,448)!=0 {
         sys.sys_close_quiet(parent)
         return dict(0)
      }
      mut nofollow=0x20000
      #aarch64 { nofollow=0x8000 } #endif
      def int dir=sys.syscall(openat,parent,stage,bor(flags,nofollow),0)
      if dir<0 {
         _=_unlink(parent,stage,512)
         sys.sys_close_quiet(parent)
         return dict(0)
      }
      def stage_path=path.join(physical,stage)
      if _fd_path(dir)!=stage_path {
         sys.sys_close_quiet(dir)
         sys.sys_close_quiet(parent)
         return dict(0)
      }
      return {"folder":folder,"physical":physical,"parent_fd":parent,"stage_fd":dir,"stage":stage,
              "stage_path":stage_path,"name":name,"temp":path.join(stage_path,name),"final":path.join(folder,name)}
   } #endif
   dict(0)
}

fn publish(dict job) bool {
   if job.len==0 { return false }
   def int parent=job.get("parent_fd",-1), dir=job.get("stage_fd",-1)
   if parent<0 || dir<0 { return false }
   if _fd_path(parent)!=job["physical"] || _fd_path(dir)!=job["stage_path"] { return false }
   ;; Reopen the selected folder to ensure a renamed or retargeted path
   ;; cannot publish into a different location than the user selected.
   mut flags=0x290000
   #aarch64 { flags=0x284000 } #endif
   def int current=__open_raw(job["folder"],flags,0)
   if current<0 { return false }
   def physical=_fd_path(current)
   sys.sys_close_quiet(current)
   if physical!=job["physical"] { return false }
   def buf=zalloc(256)
   if !buf { return false }
   defer { free(buf) }
   def name=job["name"]
   if _stat(dir,name,buf)!=0 || band(load16(buf,28),61440)!=32768 { return false }
   mut nr=316
   #aarch64 { nr=276 } #endif
   sys.syscall(nr,dir,name,parent,name,1)==0
}

fn discard(dict job) {
   if job.len==0 { return }
   def int parent=job.get("parent_fd",-1), dir=job.get("stage_fd",-1)
   if parent<0 || dir<0 { return }
   ;; Only the requested file is ours to remove. A misbehaving source's
   ;; unexpected directories are left quarantined, never recursively erased.
   _=_unlink(dir,job["name"])
   if _fd_path(parent)==job["physical"] && _fd_path(dir)==job["stage_path"] {
      _=_unlink(parent,job["stage"],512)
   }
   sys.sys_close_quiet(dir)
   sys.sys_close_quiet(parent)
   job["parent_fd"]=-1
   job["stage_fd"]=-1
}
