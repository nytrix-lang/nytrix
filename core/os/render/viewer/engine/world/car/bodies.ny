;; Keywords: car body cache geometry disk
;; Built bodywork on disk, one file a shell. Welding a car takes a fifth of a
;; second; reading it back takes a few milliseconds, so a parked car can turn
;; into a real one the moment something hits it.
module core.os.render.viewer.engine.world.car.bodies(fetch,keep,pack,unpack)
use core
use core.common as cmn
use core.os.fs as fs
use core.os.path as path
use core.os.sys as sys
use core.str as cstr
use core.os (file_rename,file_remove,pid,ticks)
use core.checksum (crc32,crc32_raw)
use core.math.parse.data.json as json
use core.os.render.viewer.engine.world.car.parked as parked

def int MAGIC=0x31424f42
def int LIMIT=67108864

fn _file(int shell) list {
   def str stamp=parked.identity(shell)
   if stamp=="" || cmn.env_falsey("NY_GARAGE_CACHE") { return [] }
   def str dir=path.join(path.cache_dir(),"garage")
   if !fs.is_dir(dir) { _=fs.make_dir(dir) }
   [path.join(dir,"body-"+to_str(shell)+".bin"),crc32("body|"+stamp+"|"+to_str(shell))]
}

fn pack(list parts,list spots,bool model,int key) list {
   "One block for a whole body: [pointer, bytes]. The caller frees it."
   mut list rows=[]
   mut int body=0
   for p in parts {
      def int n=int(p["n"]),t=int(p["tris"])
      rows=rows.append([to_str(p["group"]),int(p["finish"]),n,t])
      body+=52*n+12*t
      if (n&1)==1 { body+=4 }
      if (t&1)==1 { body+=4 }
   }
   def str head=json.json_encode({"model":model,"spots":spots,"parts":rows})
   def int text=(head.len+7)&(-8),size=24+text+body
   def ptr out=malloc(size)
   if !out { return [] }
   memset(out,0,24+text)
   memcpy(out+24,head,head.len)
   mut int at=24+text
   for p in parts {
      def int n=int(p["n"]),t=int(p["tris"])
      def ptr pos=p["pos"],nor=p["nor"],col=p["col"],idx=p["idx"]
      memcpy(out+at,pos,24*n) at+=24*n
      memcpy(out+at,nor,24*n) at+=24*n
      memcpy(out+at,col,4*n) at+=4*n
      if (n&1)==1 { store32(out,0,at) at+=4 }
      memcpy(out+at,idx,12*t) at+=12*t
      if (t&1)==1 { store32(out,0,at) at+=4 }
   }
   store32(out,MAGIC,0) store32(out,key,4) store32(out,size,8) store32(out,head.len,12)
   store32(out,crc32_raw(0,int(out)+24,size-24),16)
   [out,size]
}

fn unpack(ptr p,int size,int key) dict {
   "The body in a block, in buffers of its own; empty when the block is not whole."
   if !p || size<32 || int(load32(p,0))!=MAGIC || (int(load32(p,4))&0xffffffff)!=(key&0xffffffff) || int(load32(p,8))!=size { return {} }
   if (int(load32(p,16))&0xffffffff)!=(crc32_raw(0,int(p)+24,size-24)&0xffffffff) { return {} }
   def int long=int(load32(p,12))
   if long<2 || long>size-24 { return {} }
   def ptr words=malloc(long+1)
   memcpy(words,p+24,long)
   store8(words,0,long)
   def any head=json.json_decode(cstr.cstr_to_str(words))
   free(words)
   if !is_dict(head) || !head.contains("parts") { return {} }
   mut int at=24+((long+7)&(-8))
   mut list parts=[]
   for row in head["parts"] {
      def int n=int(row[2]),t=int(row[3])
      def ptr pos=malloc(24*n),nor=malloc(24*n),col=malloc(4*n),idx=malloc(12*t)
      memcpy(pos,p+at,24*n) at+=24*n
      memcpy(nor,p+at,24*n) at+=24*n
      memcpy(col,p+at,4*n) at+=4*n
      if (n&1)==1 { at+=4 }
      memcpy(idx,p+at,12*t) at+=12*t
      if (t&1)==1 { at+=4 }
      parts=parts.append({"group":to_str(row[0]),"finish":int(row[1]),"n":n,"tris":t,"pos":pos,"nor":nor,"col":col,"idx":idx})
   }
   {"model":bool(head["model"]),"spots":head["spots"],"parts":parts}
}

fn fetch(int shell) dict {
   def at=_file(shell)
   if at.len!=2 { return {} }
   def int fd=__open_raw(at[0],0,0)
   if fd<0 { return {} }
   defer { _=sys.sys_close_quiet(fd) }
   def ptr head=malloc(16)
   if !head { return {} }
   defer { free(head) }
   if __read_fd_raw(fd,head,16)!=16 || int(load32(head,0))!=MAGIC { return {} }
   def int size=int(load32(head,8))
   if size<32 || size>LIMIT { return {} }
   def ptr p=malloc(size)
   if !p { return {} }
   defer { free(p) }
   memcpy(p,head,16)
   mut int done=16
   while done<size {
      def int n=__read_fd_raw(fd,p+done,size-done)
      if n<=0 { return {} }
      done+=n
   }
   unpack(p,size,int(at[1]))
}

fn keep(int shell,list parts,list spots,bool model) {
   def at=_file(shell)
   if at.len!=2 { return }
   def block=pack(parts,spots,model,int(at[1]))
   if block.len!=2 { return }
   def ptr p=block[0]
   def int size=int(block[1])
   def str file=at[0],temp=file+"."+to_str(pid())+"."+to_str(ticks())+".part"
   def int fd=size<=LIMIT ? __open_raw(temp,193,384) : -1
   mut int done=0
   if fd>=0 {
      while done<size {
         def int n=__write_fd_raw(fd,p+done,size-done)
         if n<=0 { break }
         done+=n
      }
      _=sys.sys_close_quiet(fd)
   }
   free(p)
   if fd<0 { return }
   if done==size { match file_rename(temp,file) { ok(z) -> { return } err(e) -> { _=e } } }
   _=file_remove(temp)
}
