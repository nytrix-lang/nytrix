;; A bounded resident set of destructible solid voxel chunks. Cold chunks
;; retain their fragment topology and motion in an owned raw backing store.
;; The renderer builds exposed faces from current physics cell transforms.
module core.os.render.viewer.graphics.voxel.scene(create,release,register,set_cell_color,stream,resident,resident_count,stream_revision,root,cut,cut_component,prepare,vertices,face_count,floor_bounce,draw,receiver_atlas,receiver_sample,ray_grid,checkpoint,restore,MAX_CHUNKS,MAX_LIVE,MAX_BACKING,MAX_CELLS)
use core
use core.math (sqrt)
use core.math.physics.storage as st
use core.math.physics.voxel as vox
use core.math.physics.contacts as contacts
use core.math.physics.convex as convex
use core.math.physics.bvh (read_f,write_f,low,high)
use core.math.physics.bvh as tri
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.backend.gl as gl
use core.os.render.viewer.base.shared (store_vertex64_typed)
use core.os.render.viewer.graphics.voxel.rays as ray
use core.os.render.backend.vk.compute.voxels as raster
use core.os (file_write,file_rename,file_remove,file_exists,pid)
use core.os.sys as sys
use core.checksum as checksum

def int HEAD=17
def int SRC_BIAS=8-HEAD
def int META=16
def int SAVED=49
def int FACE=16
def int FLOOR=256
def int RAYS=8
def int MAX_CHUNKS=512
def int MAX_LIVE=512
def int MAX_BACKING=32768
def int MAX_CELLS=512

fn _n(ptr p,int k) int { int(read_f(p,k)) }

fn _world(ptr p) ptr { load64(p,64) }

fn _scratch(ptr p) ptr { load64(p,72) }

fn ray_grid(ptr p) ptr { p ? load64(p,120) : 0 }

fn _chunk(ptr p,int id) int { HEAD+id*(META+5*_n(p,3)+2*_n(p,2)*SAVED) }

fn _colors(ptr p,int c) ptr { p+8*(c+META+_n(p,3)) }

fn _records(ptr p,int c) ptr { p+8*(c+META+5*_n(p,3)) }

fn _cells(ptr p) ptr { p+8*_chunk(p,_n(p,0)) }

fn _neighbors(ptr p) ptr { _cells(p)+8*_n(p,1)*_n(p,2) }

fn _faces(ptr p) ptr { _neighbors(p)+8*_n(p,12) }

fn vertices(ptr p) ptr { _faces(p)+8*FACE*(6*_n(p,1)*_n(p,2)+FLOOR) }

fn face_count(ptr p) int { _n(p,6) }

fn floor_bounce(ptr p) f64 { read_f(p,7) }

fn resident_count(ptr p) int { _n(p,5) }

fn stream_revision(ptr p) int { _n(p,11) }

fn create(ptr w,int chunks,int limit,int cells,int volume=256) ptr {
   "Reserve backing and a dynamic vertex slab. One scene per borrowed world; its compound tags are reserved."
   if !w || chunks<1 || chunks>MAX_CHUNKS || limit<1 || limit>chunks || cells<1 || cells>MAX_CELLS ||
   chunks*cells>MAX_BACKING || limit*cells>MAX_LIVE || volume<1 || volume>4096 || 2*limit*cells>st.capacity(w) { return 0 }
   def words=int((volume+7)/8)
   def samples=6*limit*cells+FLOOR
   mut slots=2
   while slots<2*limit*cells { slots*=2 }
   def size=8*(HEAD+chunks*(META+5*words+2*cells*SAVED)+limit*cells+slots+FACE*samples)+384*samples
   def p=malloc(size)
   if !p { return 0 }
   def q=vox.create(cells)
   if !q { free(p) return 0 }
   ;; A static authored mesh and all resident dynamic cells share one grid.
   ;; Keep finer static surface coverage when a receiver mesh is present.
   def grid=ray.create(st.geometry(w) ? 64 : 32,limit*cells)
   if !grid { vox.release(q) free(p) return 0 }
   memset(p,0,size)
   write_f(p,0,float(chunks)) write_f(p,1,float(limit))
   write_f(p,2,float(cells)) write_f(p,3,float(words))
   store64(p,w,64) store64(p,q,72)
   store64(p,grid,120)
   write_f(p,10,float(volume))
   write_f(p,12,float(slots))
   p
}

fn register(ptr p,ptr data,int bytes,int nx,int ny,int nz,f64 x,f64 y,f64 z,f64 h,int color,f64 mass=1.0) int {
   "Register immutable initial solid occupancy. Returns a stable chunk id or -1."
   if !p || !data || nx<1 || nx>1022 || ny<1 || ny>1022 || nz<1 || nz>1022 ||
   nx*ny*nz>bytes || nx*ny*nz>_n(p,10) || _n(p,4)>=_n(p,0) ||
   !(h>=0.00001 && h<=1000000.0) || !(mass>1e-12 && mass<=1e12) { return -1 }
   def size=nx*ny*nz
   mut n,i=0,0
   while i<size { if load8(data,i)!=0 { n+=1 } i+=1 }
   if n>_n(p,2) { return -1 }
   def id=_n(p,4)
   def c=_chunk(p,id)
   write_f(p,c,1.0)
   write_f(p,c+2,x) write_f(p,c+3,y) write_f(p,c+4,z)
   write_f(p,c+5,h) write_f(p,c+6,mass) write_f(p,c+7,float(color))
   write_f(p,c+8,float(nx)) write_f(p,c+9,float(ny)) write_f(p,c+10,float(nz))
   memcpy(p+8*(c+META),data,size)
   i=0
   while i<size { store32(_colors(p,c),color,i*4) i+=1 }
   write_f(p,4,float(id+1))
   id
}

fn set_cell_color(ptr p,int id,int x,int y,int z,int color) bool {
   "Assign source-cell albedo; its stable grid coordinate survives fracture and eviction."
   if !p || id<0 || id>=_n(p,4) { return false }
   def c=_chunk(p,id)
   def nx,ny,nz=_n(p,c+8),_n(p,c+9),_n(p,c+10)
   if x<0 || y<0 || z<0 || x>=nx || y>=ny || z>=nz { return false }
   def index=x+nx*(y+ny*z)
   if load8(p+8*(c+META),index)==0 { return false }
   store32(_colors(p,c),color,index*4)
   true
}

fn resident(ptr p,int id) bool { p && id>=0 && id<_n(p,4) && _n(p,_chunk(p,id))==2 }

fn _owns(ptr w,int a,int id) bool { _n(w,a+10)==st.COMPOUND && _n(w,a+41)==-2-id }

fn root(ptr p,int id,int index=0) int {
   "Find a resident fragment by index. Handles change when a cold chunk is restored."
   if !resident(p,id) || index<0 { return 0 }
   def w=_world(p)
   mut a=st.body(1)
   mut n=0
   while a<=st.body(st.body_count(w)) {
      if _owns(w,a,id) {
         if n==index { return st.handle_for(w,a) }
         n+=1
      }
      a+=st.BODY
   }
   0
}

fn _tag(ptr p,int id,int count) {
   def w=_world(p)
   def q=_scratch(p)
   mut i=0
   while i<count {
      def a=st.resolve(w,vox.component_handle(q,i))
      write_f(w,a+41,float(-2-id))
      i+=1
   }
}

fn cut(ptr p,int id,int x,int y,int z) int {
   "Remove one live cell, preserving its chunk identity across fragment splitting."
   if !resident(p,id) { return -1 }
   def w=_world(p)
   mut i=0
   while true {
      def r=root(p,id,i)
      if !r { return -1 }
      def h=vox.cell_handle(w,r,x,y,z)
      if h {
         def n=vox.cut(w,_scratch(p),r,h)
         if n>=0 { _tag(p,id,n) }
         return n
      }
      i+=1
   }
   -1
}

fn cut_component(ptr p,int index) int {
   "Result handle from the latest successful cut; consumed before another topology operation."
   p ? vox.component_handle(_scratch(p),index) : 0
}

fn _erase(ptr p,int id) {
   def w=_world(p)
   mut r=root(p,id)
   while r { _=st.erase_body(w,r) r=root(p,id) }
}

fn _evictable(ptr p,int id) bool {
   def w=_world(p)
   mut i=0
   while i<st.joint_count(w) {
      def j=st.joint(w,i)
      def u,v=st.resolve(w,_n(w,j)),st.resolve(w,_n(w,j+1))
      if (u && _owns(w,st.owner_row(w,u),id)) || (v && _owns(w,st.owner_row(w,v),id)) { return false }
      i+=1
   }
   true
}

fn _serialize(ptr p,int id,ptr data) int {
   def w=_world(p)
   def limit=2*_n(p,2)
   mut n=0
   memset(data,0,8*limit*SAVED)
   mut a=st.body(1)
   while a<=st.body(st.body_count(w)) {
      if _owns(w,a,id) {
         def r=st.handle_for(w,a)
         if n>=limit { return -1 }
         def row=n*SAVED
         ;; Only durable numerical fields. Never persist pointers, dense
         ;; offsets, generation handles, sleep caches or contact links.
         memcpy(data+8*row,w+8*a,14*8)
         memcpy(data+8*(row+20),w+8*(a+20),10*8)
         memcpy(data+8*(row+34),w+8*(a+34),2*8)
         n+=1
         mut b=st.body(1)
         while b<=st.body(st.body_count(w)) {
            if _n(w,b+36)==r {
               if n>=limit { return -1 }
               def j=n*SAVED
               memcpy(data+8*(j+7),w+8*(b+7),4*8)
               memcpy(data+8*(j+34),w+8*(b+34),2*8)
               memcpy(data+8*(j+41),w+8*(b+41),4*8)
               n+=1
            }
            b+=st.BODY
         }
         write_f(data,row+48,float(n-1-int(row/SAVED)))
      }
      a+=st.BODY
   }
   n
}

fn _save(ptr p,int id) bool {
   def c=_chunk(p,id)
   if !_evictable(p,id) { return false }
   def n=_serialize(p,id,_records(p,c))
   if n<0 { return false }
   _erase(p,id)
   write_f(p,c+11,float(n))
   write_f(p,c,3.0)
   write_f(p,5,float(resident_count(p)-1))
   write_f(p,11,float(stream_revision(p)+1))
   true
}

fn _checkpoint_bytes(ptr p) int { 8*(_chunk(p,_n(p,4))+SRC_BIAS) }

fn checkpoint(ptr p,str path) bool {
   "Save the current registered asset, including all resident and cold fragment states, without evicting live physics."
   if !p || path.len==0 { return false }
   def size=_checkpoint_bytes(p)
   def bytes blob=bytes(size)
   if !blob { return false }
   def ptr out=blob
   memset(out,0,64)
   write_f(out,0,1314289713.0) ;; NVX1 format marker
   write_f(out,1,1.0)
   write_f(out,2,read_f(p,4)) write_f(out,3,read_f(p,2))
   write_f(out,4,read_f(p,3)) write_f(out,5,read_f(p,1))
   write_f(out,6,read_f(_world(p),8))
   memcpy(out+64,p+8*HEAD,size-64)
   mut i=0
   while i<_n(p,4) {
      if resident(p,i) {
         if !_evictable(p,i) { return false }
         def c=_chunk(p,i)
         def dst=out+8*(c+SRC_BIAS)
         def n=_serialize(p,i,dst+8*(META+5*_n(p,3)))
         if n<0 { return false }
         write_f(dst,11,float(n))
      }
      i+=1
   }
   write_f(out,7,float(checksum.crc32_raw(0,out,size)))
   def tmp=path+".tmp-"+to_str(pid())
   if file_exists(tmp) { return false }
   if !is_ok(file_write(tmp,blob)) { _=file_remove(tmp) return false }
   if !is_ok(file_rename(tmp,path)) { _=file_remove(tmp) return false }
   true
}

fn _read_checkpoint(str path,ptr out,int size) bool {
   def opened=sys.sys_open(path,0,0)
   if is_err(opened) { return false }
   def int fd=unwrap(opened)
   defer { sys.sys_close_quiet(fd) }
   mut n=0
   while n<size {
      def got=__read_fd_raw(fd,out+n,size-n)
      if got== -4 { continue }
      if got<=0 { return false }
      n+=got
   }
   ;; Caller reserved one extra byte. Refuse even a valid prefix of a
   ;; longer file, and never allocate based on untrusted file dimensions.
   __read_fd_raw(fd,out+size,1)==0
}

fn _finite(f64 x) bool { x>= -1e24 && x<=1e24 }

fn _valid_records(ptr p,ptr chunk,ptr seen) bool {
   def n=read_f(chunk,11)
   if !(n>=0.0 && n<=2.0*read_f(p,2)) || float(int(n))!=n { return false }
   def nx,ny,nz=_n(chunk,8),_n(chunk,9),_n(chunk,10)
   def h=read_f(chunk,5)*0.5
   def data=chunk+8*(META+5*_n(p,3))
   memset(seen,0,nx*ny*nz)
   mut i=0
   while i<int(n) {
      def j=i*SAVED
      def count=read_f(data,j+48)
      if !(count>=1.0 && count<=float(int(n)-i-1)) || float(int(count))!=count ||
      read_f(data,j+10)!=float(st.COMPOUND) || read_f(data,j+11)!=float(st.DYNAMIC) ||
      !(read_f(data,j+6)>0.0 && read_f(data,j+6)<=1e12) { return false }
      mut k=0
      while k<14 {
         if !_finite(read_f(data,j+k)) { return false }
         k+=1
      }
      k=7
      while k<10 {
         if !(read_f(data,j+k)>0.0) { return false }
         k+=1
      }
      k=20
      while k<30 {
         if !_finite(read_f(data,j+k)) { return false }
         k+=1
      }
      def a,b,c,d=read_f(data,j+23),read_f(data,j+24),read_f(data,j+25),read_f(data,j+26)
      def norm=a*a+b*b+c*c+d*d
      if !(norm>=0.99 && norm<=1.01) { return false }
      k=27
      while k<30 {
         if !(read_f(data,j+k)>0.0) { return false }
         k+=1
      }
      def stop=i+1+int(count)
      i+=1
      while i<stop {
         def row=i*SAVED
         def tag=read_f(data,row+41)
         if !(tag<= -2.0 && tag>= -1073741826.0) || float(int(tag))!=tag ||
         read_f(data,row+10)!=float(st.BOX) ||
         read_f(data,row+7)!=h || read_f(data,row+8)!=h || read_f(data,row+9)!=h { return false }
         def key=-2-int(tag)
         def x=(key&1023)-1
         def y=((key>>10)&1023)-1
         def z=(key>>20)-1
         if x<0 || y<0 || z<0 || x>=nx || y>=ny || z>=nz { return false }
         def at=x+nx*(y+ny*z)
         if load8(seen,at)!=0 || load8(chunk+8*META,at)==0 { return false }
         store8(seen,1,at)
         k=42
         while k<45 {
            if !_finite(read_f(data,row+k)) { return false }
            k+=1
         }
         i+=1
      }
   }
   true
}

fn restore(ptr p,str path) bool {
   "Restore a checkpoint only onto the exact same registered geometry and capacity. Validate every record before changing live state."
   if !p || path.len==0 { return false }
   def size=_checkpoint_bytes(p)
   def ptr blob=malloc(size+1)
   if !blob { return false }
   defer { free(blob) }
   if !_read_checkpoint(path,blob,size) { return false }
   if read_f(blob,0)!=1314289713.0 || read_f(blob,1)!=1.0 ||
   read_f(blob,2)!=read_f(p,4) || read_f(blob,3)!=read_f(p,2) ||
   read_f(blob,4)!=read_f(p,3) || read_f(blob,5)!=read_f(p,1) || !_finite(read_f(blob,6)) { return false }
   def crc=read_f(blob,7)
   write_f(blob,7,0.0)
   if crc!=float(checksum.crc32_raw(0,blob,size)) { return false }
   def ptr seen=malloc(_n(p,10))
   if !seen { return false }
   defer { free(seen) }
   mut count,rows=0,0
   mut i=0
   while i<_n(p,4) {
      def int ci=_chunk(p,i)
      def src=blob+8*(ci+SRC_BIAS)
      ;; Initial layout, occupancy and colors identify the exact asset.
      if memcmp(src+16,p+8*(ci+2),9*8)!=0 ||
      memcmp(src+8*META,p+8*(ci+META),40*_n(p,3))!=0 { return false }
      def state=read_f(src,0)
      if state!=1.0 && state!=2.0 && state!=3.0 { return false }
      if state!=1.0 && !_valid_records(p,src,seen) { return false }
      if state==2.0 { count+=1 rows+=_n(src,11) }
      if resident(p,i) && !_evictable(p,i) { return false }
      i+=1
   }
   def w=_world(p)
   mut other=0
   mut a=st.body(1)
   while a<=st.body(st.body_count(w)) {
      def r=st.owner_row(w,a)
      if !r || !resident(p,-2-_n(w,r+41)) || _n(w,r+10)!=st.COMPOUND { other+=1 }
      a+=st.BODY
   }
   if count>_n(p,1) || rows+other>st.capacity(w) { return false }
   i=0
   while i<_n(p,4) {
      if resident(p,i) { _erase(p,i) }
      i+=1
   }
   write_f(p,5,0.0)
   write_f(w,8,read_f(blob,6))
   i=0
   while i<_n(p,4) {
      def int ck=_chunk(p,i)
      def int ck_words=META+5*_n(p,3)+2*_n(p,2)*SAVED
      def src=blob+8*(ck+SRC_BIAS)
      memcpy(p+8*ck,src,8*ck_words)
      if _n(p,ck)==2 {
         write_f(p,ck,3.0)
         if !_load(p,i) { return false }
      }
      i+=1
   }
   write_f(p,11,float(stream_revision(p)+1))
   true
}

fn _load(ptr p,int id) bool {
   def w=_world(p)
   def c=_chunk(p,id)
   if _n(p,c)==1 {
      def nx,ny,nz=_n(p,c+8),_n(p,c+9),_n(p,c+10)
      def n=vox.spawn(w,_scratch(p),p+8*(c+META),nx*ny*nz,nx,ny,nz,
         read_f(p,c+2),read_f(p,c+3),read_f(p,c+4),read_f(p,c+5),read_f(p,c+6))
      if n<0 { return false }
      _tag(p,id,n)
   } else {
      def data=_records(p,c)
      def end=_n(p,c+11)
      if st.body_count(w)+end>st.capacity(w) { return false }
      mut i=0
      while i<end {
         def j=i*SAVED
         def r=st.add_body(w,st.DYNAMIC,st.COMPOUND,read_f(data,j),read_f(data,j+1),read_f(data,j+2),
            read_f(data,j+7),read_f(data,j+8),read_f(data,j+9),1.0/read_f(data,j+6),read_f(data,j+12),read_f(data,j+13))
         def a=st.resolve(w,r)
         memcpy(w+8*(a+3),data+8*(j+3),24)
         memcpy(w+8*(a+20),data+8*(j+20),80)
         memcpy(w+8*(a+34),data+8*(j+34),16)
         write_f(w,a+41,float(-2-id))
         def stop=i+1+_n(data,j+48)
         i+=1
         while i<stop {
            def k=i*SAVED
            def h=st.add_shape(w,r,st.BOX,read_f(data,k+42),read_f(data,k+43),read_f(data,k+44),
               read_f(data,k+7),read_f(data,k+8),read_f(data,k+9))
            def b=st.resolve(w,h)
            write_f(w,b+41,read_f(data,k+41))
            memcpy(w+8*(b+34),data+8*(k+34),16)
            contacts.sync_compound(w,b,a,st.scratch(w))
            i+=1
         }
      }
   }
   write_f(p,c,2.0)
   write_f(p,5,float(resident_count(p)+1))
   write_f(p,11,float(stream_revision(p)+1))
   true
}

fn stream(ptr p,f64 x,f64 y,f64 z,f64 radius) int {
   "Activate the nearest authored chunk anchors within radius, up to the resident limit. Cold motion is paused."
   if !p || !(radius>=0.0) { return -1 }
   def count=_n(p,4)
   mut i=0
   while i<count { write_f(p,_chunk(p,i)+1,0.0) i+=1 }
   mut n=0
   while n<_n(p,1) {
      mut best=radius*radius
      mut chosen=-1
      i=0
      while i<count {
         def c=_chunk(p,i)
         if read_f(p,c+1)==0.0 {
            def h=read_f(p,c+5)*0.5
            def u,v,t=read_f(p,c+2)+h*read_f(p,c+8)-x,read_f(p,c+3)+h*read_f(p,c+9)-y,read_f(p,c+4)+h*read_f(p,c+10)-z
            def d=u*u+v*v+t*t
            if d<=best && (chosen<0 || d<best) { best=d chosen=i }
         }
         i+=1
      }
      if chosen<0 { break }
      write_f(p,_chunk(p,chosen)+1,1.0)
      n+=1
   }
   ;; Preflight the complete residency change. For pristine chunks, two
   ;; rows per occupied cell is a conservative component+cell bound.
   def w=_world(p)
   mut rows=st.body_count(w)
   mut a=st.body(1)
   while a<=st.body(st.body_count(w)) {
      def owner=st.owner_row(w,a)
      if owner && _n(w,owner+10)==st.COMPOUND {
         def id=-2-_n(w,owner+41)
         if resident(p,id) && read_f(p,_chunk(p,id)+1)==0.0 { rows-=1 }
      }
      a+=st.BODY
   }
   i=0
   while i<count {
      def c=_chunk(p,i)
      if !resident(p,i) && read_f(p,c+1)>0.0 {
         if _n(p,c)==3 { rows+=_n(p,c+11) }
         else {
            def size=_n(p,c+8)*_n(p,c+9)*_n(p,c+10)
            mut k=0
            while k<size {
               if load8(p+8*(c+META),k)!=0 { rows+=2 }
               k+=1
            }
         }
      }
      i+=1
   }
   if rows>st.capacity(w) { return -1 }
   i=0
   ;; Reject any jointed eviction before touching a single live chunk.
   while i<count {
      if resident(p,i) && read_f(p,_chunk(p,i)+1)==0.0 && !_evictable(p,i) { return -1 }
      i+=1
   }
   i=0
   while i<count {
      if resident(p,i) && read_f(p,_chunk(p,i)+1)==0.0 && !_save(p,i) { return -1 }
      i+=1
   }
   i=0
   while i<count {
      if !resident(p,i) && read_f(p,_chunk(p,i)+1)>0.0 && !_load(p,i) { return -1 }
      i+=1
   }
   resident_count(p)
}

fn release(ptr p) {
   if !p { return }
   mut i=0
   while i<_n(p,4) {
      if resident(p,i) { _erase(p,i) }
      i+=1
   }
   vox.release(_scratch(p))
   def rctx=load64(p,128)
   if rctx > 0 { raster.release(rctx) }
   ray.release(ray_grid(p))
   free(p)
}

fn _face(ptr f,int i,f64 x,f64 y,f64 z,f64 nx,f64 ny,f64 nz,
   f64 ux,f64 uy,f64 uz,f64 vx,f64 vy,f64 vz,f64 h,int color,int body) {
   def k=i*FACE
   write_f(f,k,x) write_f(f,k+1,y) write_f(f,k+2,z)
   write_f(f,k+3,nx) write_f(f,k+4,ny) write_f(f,k+5,nz)
   write_f(f,k+6,ux) write_f(f,k+7,uy) write_f(f,k+8,uz)
   write_f(f,k+9,vx) write_f(f,k+10,vy) write_f(f,k+11,vz)
   write_f(f,k+12,h) write_f(f,k+13,float(color)) write_f(f,k+14,float(body))
}

fn _neighbor_slot(ptr p,int owner,int tag) int {
   def w=_world(p)
   def table=_neighbors(p)
   def mask=_n(p,12)-1
   mut i=((owner*1315423911)^(tag*2654435761))&mask
   while true {
      def b=_n(table,i)
      if !b || (_n(w,b+36)==owner && _n(w,b+41)==tag) { return i }
      i=(i+1)&mask
   }
   0
}

fn _neighbor(ptr p,int a,int axis,int sign) bool {
   def w=_world(p)
   def tag=_n(w,a+41)-sign*(1<<(10*axis))
   _n(_neighbors(p),_neighbor_slot(p,_n(w,a+36),tag))!=0
}

fn _axis(ptr w,int a,ptr q,int at,int axis,f64 s) {
   convex.rotate(w,a,q,at,axis==0 ? s : 0.0,axis==1 ? s : 0.0,axis==2 ? s : 0.0)
}

fn _cell_color(ptr p,int a) int {
   def w=_world(p)
   def r=st.owner_row(w,a)
   def c=_chunk(p,-2-_n(w,r+41))
   def key=-2-_n(w,a+41)
   def x=(key&1023)-1
   def y=((key>>10)&1023)-1
   def z=((key>>20)&1023)-1
   int(load32(_colors(p,c),4*(x+_n(p,c+8)*(y+_n(p,c+9)*z))))
}

fn _build_ray_grid(ptr p,ptr cells,int n,bool gpu_raster) bool {
   def grid=ray_grid(p)
   def w=_world(p)
   def tree=st.geometry(w)
   if n==0 && !tree { return ray.reset(grid,0.0,0.0,0.0,1.0) }
   mut lx,ly,lz=1e24,1e24,1e24
   mut hx,hy,hz= -1e24,-1e24,-1e24
   if tree {
      def root=tri.BVH_ROOT
      lx=read_f(tree,root) ly=read_f(tree,root+1) lz=read_f(tree,root+2)
      hx=read_f(tree,root+3) hy=read_f(tree,root+4) hz=read_f(tree,root+5)
      ;; Include cold authored chunk locations as well. A residency change
      ;; inside the authored region does not shift the static lattice.
      mut j=0
      while j<_n(p,4) {
         def c=_chunk(p,j)
         def x,y,z=read_f(p,c+2),read_f(p,c+3),read_f(p,c+4)
         def h=read_f(p,c+5)
         lx=low(lx,x-h) ly=low(ly,y-h) lz=low(lz,z-h)
         hx=high(hx,x+h*(read_f(p,c+8)+1.0))
         hy=high(hy,y+h*(read_f(p,c+9)+1.0))
         hz=high(hz,z+h*(read_f(p,c+10)+1.0))
         j+=1
      }
   }
   mut i=0
   while i<n {
      def a=_n(cells,i)
      def ex,ey,ez=read_f(w,a+7),read_f(w,a+8),read_f(w,a+9)
      def r=sqrt(ex*ex+ey*ey+ez*ez)
      def x,y,z=read_f(w,a),read_f(w,a+1),read_f(w,a+2)
      lx=low(lx,x-r) ly=low(ly,y-r) lz=low(lz,z-r)
      hx=high(hx,x+r) hy=high(hy,y+r) hz=high(hz,z+r)
      i+=1
   }
   def span=high(hx-lx,high(hy-ly,hz-lz))
   def pad=span*1e-6
   def step=(span+2.0*pad)/float(ray.resolution(grid))
   ;; Reuse only an identical lattice. If a fragment travels outside the
   ;; authored bounds and returns, restore the original fine resolution
   ;; rather than retaining a previously enlarged grid indefinitely.
   if tree && ray.static_count(grid)>0 && ray.same_lattice(grid,lx-pad,ly-pad,lz-pad,step) {
      if !ray.reset_dynamic(grid) { return false }
   } else {
      if !ray.reset(grid,lx-pad,ly-pad,lz-pad,step) { return false }
      if tree && !ray.put_triangles(grid,tree) { return false }
      ray.seal_static(grid)
   }
   i=0
   while i<n {
      def a=_n(cells,i)
      if !ray.put_dynamic(grid,w,a,_cell_color(p,a),false) { return false }
      i+=1
   }
   if n>0 {
      if gpu_raster && raster.available() {
         mut ctx=load64(p,128)
         if !ctx {
            ctx=raster.create(grid)
            store64(p,ctx ? ctx : -1,128)
         }
         if ctx > 0 && raster.run(ctx,grid) { return true }
      }
      ray.raster_cpu(grid)
   }
   true
}

fn _surface(ptr p,ptr cells,int n) int {
   def w=_world(p)
   def f=_faces(p)
   def q=st.scratch(w)
   mut i,count=0,0
   while i<n {
      def a=_n(cells,i)
      def color=ray.body_color(ray_grid(p),i)
      def h=read_f(w,a+7)
      mut side=0
      while side<6 {
         def axis=side>>1
         def sign=(side&1)==0 ? -1 : 1
         if !_neighbor(p,a,axis,sign) {
            _axis(w,a,q,0,axis,float(sign))
            _axis(w,a,q,3,(axis+1)%3,1.0)
            _axis(w,a,q,6,(axis+2)%3,float(sign))
            def x,y,z=read_f(q,0),read_f(q,1),read_f(q,2)
            _face(f,count,read_f(w,a)+h*x,read_f(w,a+1)+h*y,read_f(w,a+2)+h*z,
               x,y,z,read_f(q,3),read_f(q,4),read_f(q,5),read_f(q,6),read_f(q,7),read_f(q,8),h,color,a)
            count+=1
         }
         side+=1
      }
      i+=1
   }
   count
}

fn _blocked(ptr p,int from,int dest,f64 x,f64 y,f64 z,f64 dx,f64 dy,f64 dz) bool {
   ray.trace(ray_grid(p),x,y,z,dx,dy,dz,from,dest,0.00001,0.99999)>0
}

fn _direct(ptr p,ptr cells,int n,ptr f,int k) f64 {
   def x,y,z=read_f(f,k),read_f(f,k+1),read_f(f,k+2)
   def u,v,t=read_f(f,k+3),read_f(f,k+4),read_f(f,k+5)
   def dx,dy,dz=-0.6,0.75,0.278388218
   def cosine=u*dx+v*dy+t*dz
   if cosine<=0.0 { return 0.0 }
   ;; Four stratified samples on each voxel face average the binary shadow
   ;; result before this face contributes to indirect receiver rays.
   def h=read_f(f,k+12)*0.45
   mut lit=0
   mut i=0
   while i<4 {
      def a=(i&1)==0 ? -h : h
      def b=(i&2)==0 ? -h : h
      def px=x+u*0.0001+a*read_f(f,k+6)+b*read_f(f,k+9)
      def py=y+v*0.0001+a*read_f(f,k+7)+b*read_f(f,k+10)
      def pz=z+t*0.0001+a*read_f(f,k+8)+b*read_f(f,k+11)
      if !_blocked(p,_n(f,k+14),0,px,py,pz,dx*100.0,dy*100.0,dz*100.0) { lit+=1 }
      i+=1
   }
   0.85*cosine*float(lit)*0.25
}

fn _albedo(int color,int channel) f64 {
   def s=float((color>>(8*channel))&255)/255.0
   s*s
}

fn _gain(ptr f,int a,int b) f64 {
   def x,y,z=read_f(f,b)-read_f(f,a),read_f(f,b+1)-read_f(f,a+1),read_f(f,b+2)-read_f(f,a+2)
   def d=x*x+y*y+z*z
   def h=read_f(f,b+12)
   if d<1e-8 || d>64.0*h*h { return 0.0 }
   def ca=x*read_f(f,a+3)+y*read_f(f,a+4)+z*read_f(f,a+5)
   def cb=-x*read_f(f,b+3)-y*read_f(f,b+4)-z*read_f(f,b+5)
   if ca<=0.0 || cb<=0.0 { return 0.0 }
   low(0.35,4.0*h*h*ca*cb/(3.141592653589793*d*d))*read_f(f,b+15)
}

fn _shade(ptr p,ptr cells,int n,ptr f,int count,int k,bool indirect) int {
   ;; Select the eight strongest directly lit source faces, then test
   ;; visibility. This bounds bounce rays independently of scene density.
   def q=st.scratch(_world(p))
   mut r,g,b=0.0,0.0,0.0
   if indirect {
      mut i=0
      while i<RAYS { write_f(q,32+2*i,0.0) i+=1 }
      mut j=0
      while j<count*FACE {
         if j!=k && !(_n(f,k+14)!=0 && _n(f,k+14)==_n(f,j+14)) {
            def gain=_gain(f,k,j)
            if gain>0.0 {
               mut slot=0
               i=1
               while i<RAYS {
                  if read_f(q,32+2*i)<read_f(q,32+2*slot) { slot=i }
                  i+=1
               }
               if gain>read_f(q,32+2*slot) {
                  write_f(q,32+2*slot,gain) write_f(q,33+2*slot,float(j))
               }
            }
         }
         j+=FACE
      }
      i=0
      while i<RAYS {
         def gain=read_f(q,32+2*i)
         if gain>0.0 {
            j=_n(q,33+2*i)
            def x,y,z=read_f(f,k),read_f(f,k+1),read_f(f,k+2)
            def u,v,t=read_f(f,k+3),read_f(f,k+4),read_f(f,k+5)
            def a0,a1,a2=x+u*0.0001,y+v*0.0001,z+t*0.0001
            if !_blocked(p,_n(f,k+14),_n(f,j+14),a0,a1,a2,
               read_f(f,j)-a0,read_f(f,j+1)-a1,read_f(f,j+2)-a2) {
               def color=_n(f,j+13)
               r+=gain*_albedo(color,0) g+=gain*_albedo(color,1) b+=gain*_albedo(color,2)
            }
         }
         i+=1
      }
      if _n(f,k+14)==0 { write_f(p,7,read_f(p,7)+r+g+b) }
   }
   def color=_n(f,k+13)
   def direct=0.10+read_f(f,k+15)
   def rr=int(255.0*sqrt(low(1.0,_albedo(color,0)*(direct+r))))
   def gg=int(255.0*sqrt(low(1.0,_albedo(color,1)*(direct+g))))
   def bb=int(255.0*sqrt(low(1.0,_albedo(color,2)*(direct+b))))
   rr|(gg<<8)|(bb<<16)|0xff000000
}

fn _quad(ptr out,ptr f,int i,int color) {
   def k=i*FACE
   mut v=0
   while v<6 {
      def corner=v==0 || v==3 ? 0 : v==1 ? 1 : v==5 ? 3 : 2
      def h=read_f(f,k+12)
      def u=corner==0 || corner==3 ? -h : h
      def t=corner<2 ? -h : h
      _=store_vertex64_typed(out,6*i+v,
         read_f(f,k)+u*read_f(f,k+6)+t*read_f(f,k+9),
         read_f(f,k+1)+u*read_f(f,k+7)+t*read_f(f,k+10),
         read_f(f,k+2)+u*read_f(f,k+8)+t*read_f(f,k+11),0.0,0.0,color,0,
         read_f(f,k+3),read_f(f,k+4),read_f(f,k+5))
      v+=1
   }
}

fn prepare(ptr p,f64 fx,f64 fy,f64 fz,int nx,int nz,f64 step,int color,bool indirect=true,bool gpu_raster=true) int {
   "Rebuild exposed faces from the live solver, including a tiled static diffuse receiver. Returns vertex count."
   if !p { return -1 }
   write_f(p,6,0.0) write_f(p,7,0.0)
   write_f(p,13,0.0) write_f(p,14,0.0)
   if nx<0 || nz<0 || nx>FLOOR || nz>FLOOR || nx*nz>FLOOR || !(step>0.0) { return -1 }
   def w=_world(p)
   def cells=_cells(p)
   def f=_faces(p)
   mut a=st.body(1)
   mut n=0
   memset(_neighbors(p),0,8*_n(p,12))
   while a<=st.body(st.body_count(w)) {
      if _n(w,a+36)>0 && read_f(w,a+41)< -1.0 {
         def r=st.owner_row(w,a)
         def id=-2-_n(w,r+41)
         if _n(w,r+10)==st.COMPOUND && resident(p,id) {
            if n>=_n(p,1)*_n(p,2) { return -1 }
            write_f(cells,n,float(a)) n+=1
            write_f(_neighbors(p),_neighbor_slot(p,_n(w,a+36),_n(w,a+41)),float(a))
         }
      }
      a+=st.BODY
   }
   if !_build_ray_grid(p,cells,n,gpu_raster) { return -1 }
   mut count=_surface(p,cells,n)
   write_f(p,13,float(n)) write_f(p,14,float(count))
   mut z=0
   while z<nz {
      mut x=0
      while x<nx {
         _face(f,count,fx+(float(x)+0.5)*step,fy,fz+(float(z)+0.5)*step,0.0,1.0,0.0,
            0.0,0.0,1.0,1.0,0.0,0.0,step*0.5,color,0)
         count+=1 x+=1
      }
      z+=1
   }
   mut i=0
   while i<count {
      def k=i*FACE
      write_f(f,k+15,_direct(p,cells,n,f,k))
      i+=1
   }
   write_f(p,7,0.0)
   i=0
   while i<count {
      _quad(vertices(p),f,i,_shade(p,cells,n,f,count,i*FACE,indirect))
      i+=1
   }
   write_f(p,6,float(count))
   count*6
}

fn receiver_sample(ptr p,f64 x,f64 y,f64 z,ptr output,int at=0) {
   "One authored-space diffuse receiver sample. Select the strongest illuminated faces and trace their visibility through the live palette hierarchy."
   def f=_faces(p)
   def count=_n(p,14)*FACE
   def q=st.scratch(_world(p))
   mut i=0
   while i<RAYS { write_f(q,32+2*i,0.0) i+=1 }
   mut j=0
   while j<count {
      def dx=x-read_f(f,j)
      def dy=y-read_f(f,j+1)
      def dz=z-read_f(f,j+2)
      def d=dx*dx+dy*dy+dz*dz
      def h=read_f(f,j+12)
      def cosine=dx*read_f(f,j+3)+dy*read_f(f,j+4)+dz*read_f(f,j+5)
      if d>1e-10 && d<=256.0*h*h && cosine>0.0 {
         def gain=low(0.35,4.0*h*h*cosine/(3.141592653589793*d*sqrt(d)))*read_f(f,j+15)
         mut slot=0
         i=1
         while i<RAYS {
            if read_f(q,32+2*i)<read_f(q,32+2*slot) { slot=i }
            i+=1
         }
         if gain>read_f(q,32+2*slot) {
            write_f(q,32+2*slot,gain) write_f(q,33+2*slot,float(j))
         }
      }
      j+=FACE
   }
   mut r,g,b=0.0,0.0,0.0
   i=0
   while i<RAYS {
      def gain=read_f(q,32+2*i)
      if gain>0.0 {
         j=_n(q,33+2*i)
         if !_blocked(p,0,_n(f,j+14),x,y,z,read_f(f,j)-x,read_f(f,j+1)-y,read_f(f,j+2)-z) {
            def color=_n(f,j+13)
            r+=gain*_albedo(color,0) g+=gain*_albedo(color,1) b+=gain*_albedo(color,2)
         }
      }
      i+=1
   }
   write_f(output,at,r) write_f(output,at+1,g) write_f(output,at+2,b)
}

fn receiver_atlas(ptr p,ptr pixels,int res,int tiles,f64 ox,f64 oy,f64 oz,f64 step) bool {
   "Bake a full-resolution reference diffuse volume. RGB is square-root encoded; the ordinary material shader applies receiver albedo."
   if !p || !pixels || res<2 || res>16 || tiles<1 || tiles*tiles<res || tiles>16 || !(step>0.0) { return false }
   def q=st.scratch(_world(p))
   def width=tiles*res
   def height=int((res+tiles-1)/tiles)*res
   memset(pixels,0,width*height*4)
   mut iz=0
   while iz<res {
      mut iy=0
      while iy<res {
         mut ix=0
         while ix<res {
            def x=ox+(float(ix)+0.5)*step
            def y=oy+(float(iy)+0.5)*step
            def z=oz+(float(iz)+0.5)*step
            receiver_sample(p,x,y,z,q,80)
            def r,g,b=read_f(q,80),read_f(q,81),read_f(q,82)
            def color=int(255.0*sqrt(low(1.0,r)))|(int(255.0*sqrt(low(1.0,g)))<<8)|
            (int(255.0*sqrt(low(1.0,b)))<<16)|0xff000000
            def px=ix+(iz%tiles)*res
            def py=iy+int(iz/tiles)*res
            store32(pixels,color,4*(px+py*width))
            ix+=1
         }
         iy+=1
      }
      iz+=1
   }
   true
}

fn draw(ptr p) bool {
   "Submit the prepared world-space face mesh through the active renderer."
   if !p || face_count(p)==0 { return false }
   gfx.set_unlit(true)
   if gfx.get_active_backend()==int(gfx.BACKEND_VK) {
      vk.bind_default_texture()
      vk.set_vertex_color_mode(1)
      return vk.draw_vertices_raw(vertices(p),face_count(p)*6,-1,vk._get_mesh_opaque_unlit_nocull_pipeline())
   }
   if gfx.get_active_backend()==int(gfx.BACKEND_GL) {
      gl.set_material(0xffffffff,0.0,1.0)
      gl.set_vertex_color_mode(1)
      gl.set_mesh_raster_state(true)
      return gl.draw_vertices(vertices(p),face_count(p)*6,-1,true)
   }
   false
}
