;; Built triangle trees on disk. A large static level takes seconds to split
;; and the same level comes back every start, so its tree is stored under a
;; CRC of its input triangles. A changed level misses and is built again.
;; Only the KEEP newest trees stay on disk (a level edit writes a new one of
;; tens of megabytes). NYTRIX_TREE_CACHE=0 turns it off.
module core.math.physics.treecache(key, restore, store)
use core
use core.os.sys as sys
use core.os.path as path
use core.os.fs as fs
use core.checksum (crc32_raw)
use core.common as common
use core.math.physics.bvh as tri
use core.math.physics.bvh (read_f)

;; Raise when the build or the layout changes.
def int EDITION=1

;; Smaller trees build faster than the file is read.
def int SMALLEST=20000

;; Trees kept on disk: a few scenes and their recent edits.
def int KEEP=6

fn _file(int k) str {
   def str dir=path.join(path.cache_dir(),"trees")
   if !fs.is_dir(dir) { _=fs.make_dir(dir) }
   path.join(dir,"tree-"+to_str(EDITION)+"-"+to_str(k)+".bin")
}

fn key(ptr p,bool edges) int {
   "Zero when the tree is too small to cache or caching is off; else a key for its unbuilt faces."
   def int n=tri.face_count(p)
   if n<SMALLEST || common.env_falsey("NYTRIX_TREE_CACHE") { return 0 }
   def int crc=crc32_raw(0,int(p)+8*tri.face(p,0),n*tri.triangle*8)
   (crc*65536+n%65536)*2+(edges ? 1 : 0)
}

fn _move(int fd,ptr at,int bytes,bool out) bool {
   mut int done=0
   while done<bytes {
      def int step=bytes-done>16777216 ? 16777216 : bytes-done
      def int got=out ? __write_fd_raw(fd,ptr_add(at,done),step) : __read_fd_raw(fd,ptr_add(at,done),step)
      if got<=0 { return false }
      done+=got
   }
   true
}

;; Layout: the four header words, the nodes, then the reordered faces.
fn restore(ptr p,int k) bool {
   "Fill a tree whose faces were added but not built. False on a miss."
   if k==0 { return false }
   def str file=_file(k)
   if !fs.is_file(file) { return false }
   def int fd=__open_raw(file,0,0)
   if fd<0 { return false }
   def ptr head=malloc(32)
   mut bool ok=_move(fd,head,32,false)
   def int n=int(read_f(head,0)),count=int(read_f(head,2))
   ok=ok && n==tri.face_count(p) && count>0 && tri.BVH_ROOT+count*tri.stride<=tri.face(p,0)
   free(head)
   if ok {
      ok=_move(fd,ptr_add(p,8*tri.BVH_ROOT),8*count*tri.stride,false) && _move(fd,ptr_add(p,8*tri.face(p,0)),8*n*tri.triangle,false)
      if ok { tri.write_f(p,2,float(count)) }
   }
   sys.sys_close_quiet(fd)
   ok
}

fn store(ptr p,int k) {
   "Save a built tree. A failed write leaves no file behind."
   if k==0 { return }
   def str file=_file(k),part=file+".part"
   def int fd=__open_raw(part,577,420)
   if fd<0 { return }
   mut bool ok=_move(fd,p,32,true) && _move(fd,ptr_add(p,8*tri.BVH_ROOT),8*tri.nodes(p)*tri.stride,true) &&
   _move(fd,ptr_add(p,8*tri.face(p,0)),8*tri.face_count(p)*tri.triangle,true)
   sys.sys_close_quiet(fd)
   if ok { _=fs.rename(part,file) _prune(file) } else { _=__unlink(part) }
}

fn _mtime(str file) int {
   "Modification time in nanoseconds; 0 when unknown."
   #linux {
      def ptr info=malloc(256)
      if !info { return 0 }
      defer { free(info) }
      mut number=332
      #aarch64 { number=291 } #endif
      if sys.syscall(number,-100,file,0,2047,info)!=0 { return 0 }
      return load64_i(info,112)*1000000000+load32(info,120)
   }
   #endif
   0
}

fn _prune(str keep) {
   "Remove the oldest stored trees past KEEP, never the one just written."
   def str dir=path.dirname(keep)
   mut list names=[]
   mut list times=[]
   for name in fs.list_dir(dir) {
      def str n=to_str(name)
      if n.len<9 || n[0:5]!="tree-" || n[n.len-4:n.len]!=".bin" { continue }
      def str file=path.join(dir,n)
      def int t=_mtime(file)
      if t==0 { return }
      names=names.append(file) times=times.append(t)
   }
   mut int left=names.len
   while left>KEEP {
      mut int oldest= -1
      for i in range(names.len) {
         if to_str(names[i])=="" || to_str(names[i])==keep { continue }
         if oldest<0 || int(times[i])<int(times[oldest]) { oldest=i }
      }
      if oldest<0 { return }
      _=__unlink(to_str(names[oldest]))
      names[oldest]=""
      left-=1
   }
}
