;; On-disk parking row, one replaceable file per bay. Only the indexed
;; static vertex streams are reusable. Device handles and live cars are not.
module core.os.render.viewer.engine.world.car.parked(identity,slot,load,save,valid,LIMIT)
use core
use core.common as cmn
use core.os (file_rename,file_remove,path_resolve_repo_asset,pid,ticks)
use core.os.sys as sys
use core.os.fs as fs
use core.os.path as path
use core.checksum (crc32,crc32_raw)
use core.math.physics.vehicle as car

def int MAGIC=0x31564e50
def int LIMIT=33554432

fn _stamp(str file,ptr info) str {
   mut int nr=332
   #aarch64 { nr=291 } #endif
   if sys.syscall(nr,-100,file,0,2047,info)!=0 { return "" }
   to_str(load64_i(info,32))+"."+to_str(load64_i(info,40))+"."+to_str(load64_i(info,112))+"."+to_str(load32(info,120))
}

fn identity(int shell) str {
   "Which program and which model file a body comes from; empty where there is no cache."
   if comptime { os()!="linux" } { return "" }
   if cmn.env_trim("NY_VEHICLE_GLB")!="" { return "" }
   def ptr info=malloc(256)
   if !info { return "" }
   defer { free(info) }
   def str exe=_stamp("/proc/self/exe",info)
   if exe=="" { return "" }
   def bool local=cmn.env_truthy("NY_VEHICLE_GENERATED")
   mut str model=""
   if !local && shell>=1 && shell<=3 {
      def str name=shell==1 ? "low_poly_stylized_audi_sport_quattro_s1_e2" : (shell==2 ? "mazda_rx7_stylised" : "low-poly_toyota_ae-86_trueno")
      def str glb=path_resolve_repo_asset("tmp/models/"+name+".glb")
      model=glb+"."+_stamp(glb,info)
   }
   exe+"|"+model+"|"+to_str(local)
}

fn slot(ptr v,int shell,int wheels,int bay,int stride) list {
   if bay<0 || bay>=9 || !v || cmn.env_falsey("NY_MUSEUM_CACHE") || cmn.env_falsey("NY_GARAGE_CACHE") { return [] }
   def str stamp=identity(shell)
   if stamp=="" { return [] }
   def int state=crc32_raw(0,int(v),car.SIZE*8)
   def int key=crc32(stamp+"|"+to_str(shell)+"|"+to_str(wheels)+"|"+to_str(stride)+"|"+to_str(state))
   def str dir=path.join(path.cache_dir(),"garage")
   if !fs.is_dir(dir) { _=fs.make_dir(dir) }
   [path.join(dir,"bay-"+to_str(bay)+".bin"),key]
}

;; Header and each batch descriptor are 16 bytes. Validate counts, payload
;; extents, checksum and every index before any upload, including on a hit.
fn valid(ptr p,int size,int key,int stride) bool {
   if !p || size<32 || size>LIMIT || stride<12 || stride>512 { return false }
   if load32(p,0)!=MAGIC || load32(p,4)!=key || load32(p,8)!=size { return false }
   if load32(p,12)!=crc32_raw(0,int(p)+16,size-16) { return false }
   mut int at=16,seen=0
   while at<size {
      if size-at<16 { return false }
      def int finish=load32(p,at),n=load32(p,at+4),count=load32(p,at+8)
      if finish<0 || finish>8 || (seen&(1<<finish))!=0 || n<3 || count<3 || count%3!=0 { return false }
      seen=seen|(1<<finish)
      at+=16+n*stride
      if at+count*4>size { return false }
      mut int i=0
      while i<count {
         def int k=load32(p,at+i*4)
         if k<0 || k>=n { return false }
         i+=1
      }
      at+=count*4
   }
   at==size && seen!=0
}

fn load(list entry,int stride) ptr {
   if entry.len!=2 { return 0 }
   def str file=entry[0]
   def int fd=__open_raw(file,0,0)
   if fd<0 { return 0 }
   defer { _=sys.sys_close_quiet(fd) }
   def ptr head=malloc(16)
   if !head { return 0 }
   defer { free(head) }
   if __read_fd_raw(fd,head,16)!=16 || load32(head,0)!=MAGIC || load32(head,4)!=int(entry[1]) { return 0 }
   def int size=load32(head,8)
   if size<32 || size>LIMIT { return 0 }
   def ptr p=malloc(size)
   if !p { return 0 }
   memcpy(p,head,16)
   mut int done=16
   while done<size {
      def int n=__read_fd_raw(fd,p+done,size-done)
      if n<=0 { free(p) return 0 }
      done+=n
   }
   if __read_fd_raw(fd,head,1)!=0 || !valid(p,size,int(entry[1]),stride) { free(p) return 0 }
   p
}

fn save(list entry,ptr p,int size) {
   if entry.len!=2 || !p || size<32 || size>LIMIT { return }
   store32(p,MAGIC,0) store32(p,int(entry[1]),4) store32(p,size,8)
   store32(p,crc32_raw(0,int(p)+16,size-16),12)
   def str file=entry[0],temp=file+"."+to_str(pid())+"."+to_str(ticks())+".part"
   def int fd=__open_raw(temp,193,384)
   if fd<0 { return }
   mut int done=0
   while done<size {
      def int n=__write_fd_raw(fd,p+done,size-done)
      if n<=0 { break }
      done+=n
   }
   _=sys.sys_close_quiet(fd)
   if done==size { match file_rename(temp,file) { ok(z) -> { return } err(e) -> { _=e } } }
   _=file_remove(temp)
}
