;; Fixed arena. The first 64 bytes describe capacity, then fixed-size records
;; and 16-byte aligned payloads. A handle is a 1-based slot in this arena.
module core.os.render.viewer.base.shared.pool(create, release, reserve, write, touch, data, byte_size, version, dirty, uploaded, invalidate, invalidate_all, dirty_count, guid, slot_count, Mesh, Meshlet, Bvh, Voxel, Texture)
use core
use core.tbuf (i64buf_load, i64buf_store)

def int Mesh=1
def int Meshlet=2
def int Bvh=3
def int Voxel=4
def int Texture=5

fn create(int slots,int bytes) ptr {
   if slots<1 || slots>1048576 || bytes<1 || bytes>4294967296 { return 0 }
   def base=(slots+1)*64
   def p=malloc_raw(base+bytes)
   if !p { return 0 }
   memset(p,0,base)
   i64buf_store(p,0,slots)
   i64buf_store(p,1,base+bytes)
   i64buf_store(p,2,base)
   p
}

fn release(ptr p) { if p { free_raw(p) } }

fn slot_count(ptr p) int { p ? i64buf_load(p,3) : 0 }

fn _valid(ptr p,int k) bool { p && k>0 && k<=slot_count(p) }

fn guid(ptr p,int k) int { _valid(p,k) ? i64buf_load(p,k*8) : 0 }

fn byte_size(ptr p,int k) int { _valid(p,k) ? i64buf_load(p,k*8+2) : 0 }

fn version(ptr p,int k) int { _valid(p,k) ? i64buf_load(p,k*8+4) : 0 }

fn data(ptr p,int k) ptr {
   if !_valid(p,k) { return 0 }
   p+i64buf_load(p,k*8+1)
}

fn reserve(ptr p,int uid,int kind,int bytes) int {
   if !p || uid==0 || kind<Mesh || kind>Texture || bytes<=0 { return 0 }
   def k=slot_count(p)+1
   def start=i64buf_load(p,2)
   if k>i64buf_load(p,0) || bytes>i64buf_load(p,1)-start { return 0 }
   mut i=1
   while i<k { if guid(p,i)==uid { return 0 } i+=1 }
   i64buf_store(p,2,(start+bytes+15)& -16)
   i64buf_store(p,3,k)
   i64buf_store(p,8*k,uid)
   i64buf_store(p,8*k+1,start)
   i64buf_store(p,8*k+2,bytes)
   i64buf_store(p,8*k+3,kind)
   k
}

fn touch(ptr p,int k) int {
   "Publish an in-place write only after the complete buffer is initialized."
   if !_valid(p,k) { return 0 }
   def v=version(p,k)+1
   i64buf_store(p,8*k+4,v)
   v
}

fn write(ptr p,int k,ptr src,int bytes,int start=0) int {
   if !src || bytes<=0 || start<0 || start>byte_size(p,k)-bytes { return 0 }
   def v=version(p,k)+1
   memcpy(data(p,k)+start,src,bytes)
   i64buf_store(p,k*8+4,v)
   v
}

fn dirty(ptr p,int k) bool {
   _valid(p,k) && version(p,k)>i64buf_load(p,8*k+5)
}

fn uploaded(ptr p,int k,int stamp) bool {
   ;; Only acknowledge the submitted revision. A stale completion must never
   ;; make a later edit clean or roll the GPU version backwards.
   if stamp<=0 || stamp>version(p,k) || stamp<=i64buf_load(p,8*k+5) { return false }
   i64buf_store(p,8*k+5,stamp)
   true
}

fn invalidate(ptr p,int k) {
   if _valid(p,k) { i64buf_store(p,8*k+5,0) }
}

fn invalidate_all(ptr p) int {
   "Mark every slot as not uploaded, as after a lost device or a swapchain rebuild."
   mut n=0
   mut k=1
   while k<=slot_count(p) { i64buf_store(p,8*k+5,0) n+=1 k+=1 }
   n
}

fn dirty_count(ptr p) int {
   mut n=0
   mut k=1
   while k<=slot_count(p) { if dirty(p,k) { n+=1 } k+=1 }
   n
}
