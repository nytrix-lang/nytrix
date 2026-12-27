;; Owned local-space f32 signed-distance grids. Cache lifetime belongs to
;; the world. The triangle tree may be disposed after baking.
;;
;; Baked grids are also kept on disk (cache_dir()/sdf/<version>/), named by
;; the same key as the in-memory cache (resolution and a hash of the
;; triangles). The version digests this file and narrowphase.ny (size and
;; mtime; the executable when no sources are on disk) with CACHE_EDITION,
;; so changing the bake regenerates and older versions are removed. At most
;; DISK_LIMIT grids are stored. NYTRIX_SDF_CACHE=0 turns it off.
module core.math.physics.sdf(cache, release, bake, sample, gradient, spacing, surface_count, surface_offset, surface)
use core
use core.os (file_write,file_rename,file_remove)
use core.os.path as path
use core.os.fs as fs
use core.os.sys as sys
use core.math.hash as digest
use core.common as common
use core.tbuf (f32buf_load)
use core.math (sqrt)
use core.math.physics.bvh (read_f,write_f,BVH_ROOT,stride,face,triangle,face_count,low,high)
use core.math.physics.narrowphase (closest)

fn cache() dict { dict(16) }

;; Raise when grids change without either source file changing.
def int CACHE_EDITION=1
def int DISK_LIMIT=2000
mut str _disk_dir=""
mut int _disk_room=0

fn _stamp(str file) str {
   #linux {
      def ptr info=malloc(256)
      if !info { return "" }
      defer { free(info) }
      mut number=332
      #aarch64 { number=291 } #endif
      if sys.syscall(number,-100,file,0,2047,info)!=0 { return "" }
      return to_str(load64_i(info,40))+"."+to_str(load64_i(info,112))+"."+to_str(load32(info,120))
   }
   #endif
   ""
}

fn _disk() str {
   "This version's grid folder, made on first use; empty when off."
   if _disk_dir!="" { return _disk_dir=="-" ? "" : _disk_dir }
   _disk_dir="-"
   if common.env_falsey("NYTRIX_SDF_CACHE") { return "" }
   def str a=path.resolve_repo_asset("core/math/physics/sdf.ny")
   def str b=path.resolve_repo_asset("core/math/physics/narrowphase.ny")
   def str stamp=a.len>0 && b.len>0 ? _stamp(a)+"|"+_stamp(b) : "exe="+_stamp("/proc/self/exe")
   if stamp=="|" || stamp=="exe=" { return "" }
   def str key=digest.sha256_hex("sdf-"+to_str(CACHE_EDITION)+"|"+stamp)[0:16]
   def str top=path.join(path.cache_dir(),"sdf")
   if !fs.is_dir(top) { _=fs.make_dir(top) }
   def str dir=path.join(top,key)
   if !fs.is_dir(dir) {
      ;; A new version: drop the grids of older ones.
      for name in fs.list_dir(top) {
         def str old=path.join(top,to_str(name))
         if !fs.is_dir(old) { continue }
         for f in fs.list_dir(old) { _=file_remove(path.join(old,to_str(f))) }
         _=fs.remove_dir(old)
      }
      _=fs.make_dir(dir)
   }
   if !fs.is_dir(dir) { return "" }
   _disk_room=DISK_LIMIT-fs.list_dir(dir).len
   _disk_dir=dir
   dir
}

fn _load(str key,int total) ptr {
   def str dir=_disk()
   if dir=="" { return 0 }
   ;; Straight into the grid: a file string per field and world build would
   ;; stay behind when the program runs without collection.
   mut int fd= -1
   match sys.sys_open(path.join(dir,key+".grid"),0,0) { ok(h) -> { fd=int(h) } err(e) -> { _=e } }
   if fd<0 { return 0 }
   def ptr g=malloc(total+1)
   mut int got=0
   while g && got<=total {
      mut int n=0
      match sys.sys_read(fd,g+got,total+1-got) { ok(k) -> { n=int(k) } err(e) -> { _=e } }
      if n<=0 { break }
      got+=n
   }
   _=sys.sys_close_quiet(fd)
   ;; One byte more than expected means another layout.
   if g && got!=total { free(g) return 0 }
   g
}

fn _save(str key,ptr g,int total) {
   def str dir=_disk()
   if dir=="" || _disk_room<=0 { return }
   _disk_room-=1
   def str file=path.join(dir,key+".grid"),part=file+".part"
   mut b=bytes(total)
   memcpy(b,g,total)
   match file_write(part,b) {
      ok(k) -> { if int(k)!=total { _=file_remove(part) return } }
      err(e) -> { _=e return }
   }
   match file_rename(part,file) { ok(z) -> { _=z } err(e) -> { _=e _=file_remove(part) } }
}

fn release(dict fields) {
   "Release every field once. Reuse an empty cache in the next world."
   for key in fields.keys() {
      def ptr grid=fields.get(key)
      if grid { free(grid) fields[key]=0 }
   }
}

fn _key(ptr p,int n) str {
   ;; Both hashes cover the canonical vertex bytes, excluding node ids.
   mut a,b=2166136261,5381
   mut i=face(p,0)
   def stop=face(p,face_count(p))
   while i<stop {
      mut j=0
      while j<72 {
         def v=load32(p,i*8+j)
         a=((a ^ v)*16777619) & 0xFFFFFFFF
         b=(b*33+v) & 0xFFFFFFFF
         j+=4
      }
      i+=triangle
   }
   to_str(n)+"-"+to_str(face_count(p))+"-"+to_str(a)+"-"+to_str(b)
}

fn _distance(ptr p,ptr q,f64 x,f64 y,f64 z) f64 {
   ;; Accumulate parity along +X while pruning by both distance and ray.
   mut f64 best=1e30
   mut bool inside=false
   mut int node=BVH_ROOT
   def end=int(read_f(p,BVH_ROOT+8))
   while node<end {
      def dx=high(0.0,high(read_f(p,node)-x,x-read_f(p,node+3)))
      def dy=high(0.0,high(read_f(p,node+1)-y,y-read_f(p,node+4)))
      def dz=high(0.0,high(read_f(p,node+2)-z,z-read_f(p,node+5)))
      def crossable=dy==0.0 && dz==0.0 && read_f(p,node+3)>x
      if !crossable && dx*dx+dy*dy+dz*dz>=best {
         node=int(read_f(p,node+8))
      } else {
         mut int k=face(p,int(read_f(p,node+6)))
         def stop=k+int(read_f(p,node+7))*triangle
         while k<stop {
            def ax,ay,az=read_f(p,k),read_f(p,k+1),read_f(p,k+2)
            def bx,by,bz=read_f(p,k+3),read_f(p,k+4),read_f(p,k+5)
            def cx,cy,cz=read_f(p,k+6),read_f(p,k+7),read_f(p,k+8)
            best=low(best,closest(q,x,y,z,ax,ay,az,bx,by,bz,cx,cy,cz))
            if crossable {
               def det=(by-ay)*(cz-az)-(cy-ay)*(bz-az)
               if det!=0.0 {
                  def u=((y-ay)*(cz-az)-(z-az)*(cy-ay))/det
                  def v=((by-ay)*(z-az)-(bz-az)*(y-ay))/det
                  if u>=0.0 && v>=0.0 && u+v<=1.0 && ax+u*(bx-ax)+v*(cx-ax)>x {
                     inside= !inside
                  }
               }
            }
            k+=triangle
         }
         node+=stride
      }
   }
   inside ? -sqrt(best) : sqrt(best)
}

fn spacing(ptr g,int axis) f64 { read_f(g,4+axis) }

fn surface_count(ptr g) int { int(read_f(g,7)) }

fn surface_offset(ptr g) int {
   "Index of the first packed xyz sample in the grid's f32 storage."
   16+int(read_f(g,8))
}

fn surface(ptr g,int i,int axis) f64 {
   float(f32buf_load(g,surface_offset(g)+i*3+axis))
}

fn bake(dict fields,ptr p,int resolution=36) ptr {
   "Bake a closed local mesh, with a two-voxel apron and one contact sample per triangle."
   if !p || resolution<8 || resolution>96 || face_count(p)==0 { return 0 }
   def n=resolution
   def key=_key(p,n)
   def found=fields.get(key,0)
   if found { return found }
   def size=n*n*n
   def int total=64+4*(2+size+3*face_count(p))
   def ptr kept=_load(key,total)
   if kept { fields[key]=kept return kept }
   def g=malloc(total)
   if !g { return 0 }
   def q=malloc(256)
   if !q { free(g) return 0 }
   write_f(g,0,float(n))
   mut a=0
   while a<3 {
      def d=high(1e-8,(read_f(p,BVH_ROOT+3+a)-read_f(p,BVH_ROOT+a))/float(n-5))
      ;; Avoid rays through shared vertices on an axis-aligned grid.
      write_f(g,1+a,read_f(p,BVH_ROOT+a)-(2.0+float(a)*0.000001)*d)
      write_f(g,4+a,d)
      a+=1
   }
   write_f(g,7,float(face_count(p)))
   write_f(g,8,float(size+2))
   mut i=0
   while i<face_count(p) {
      def k=face(p,i)
      a=0
      while a<3 {
         def center=(read_f(p,k+a)+read_f(p,k+a+3)+read_f(p,k+a+6))/3.0
         store32_f32(g,center,72+4*(size+i*3+a))
         a+=1
      }
      i+=1
   }
   mut z=0
   while z<n {
      mut y=0
      while y<n {
         mut x=0
         while x<n {
            def dist=_distance(p,q,read_f(g,1)+float(x)*spacing(g,0),
               read_f(g,2)+float(y)*spacing(g,1),read_f(g,3)+float(z)*spacing(g,2))
            store32_f32(g,dist,72+4*(x+n*(y+n*z)))
            x+=1
         }
         y+=1
      }
      z+=1
   }
   free(q)
   fields[key]=g
   _save(key,g,total)
   g
}

@inline
fn _row(ptr g,int k,f64 t) f64 {
   float(f32buf_load(g,18+k))*(1.0-t)+float(f32buf_load(g,19+k))*t
}

fn sample(ptr g,f64 x,f64 y,f64 z) f64 {
   "Trilinear field value, extended conservatively beyond the apron."
   def n=int(read_f(g,0))
   def max_i=read_f(g,0)-1.0
   def a=(x-read_f(g,1))/spacing(g,0)
   def b=(y-read_f(g,2))/spacing(g,1)
   def c=(z-read_f(g,3))/spacing(g,2)
   def u,v,w=low(max_i,high(0.0,a)),low(max_i,high(0.0,b)),low(max_i,high(0.0,c))
   def i,j,k=int(low(u,max_i-1.0)),int(low(v,max_i-1.0)),int(low(w,max_i-1.0))
   def tx,ty,tz=u-float(i),v-float(j),w-float(k)
   def base=i+n*(j+n*k)
   def first=_row(g,base,tx)*(1.0-ty)+_row(g,base+n,tx)*ty
   def last=_row(g,base+n*n,tx)*(1.0-ty)+_row(g,base+n*n+n,tx)*ty
   def dx,dy,dz=(a-u)*spacing(g,0),(b-v)*spacing(g,1),(c-w)*spacing(g,2)
   first*(1.0-tz)+last*tz+sqrt(dx*dx+dy*dy+dz*dz)
}

fn gradient(ptr g,ptr out,f64 x,f64 y,f64 z) bool {
   "Return a normalized outward gradient in three caller-owned f64 slots."
   def a,b,c=spacing(g,0)*0.5,spacing(g,1)*0.5,spacing(g,2)*0.5
   def dx=(sample(g,x+a,y,z)-sample(g,x-a,y,z))/a
   def dy=(sample(g,x,y+b,z)-sample(g,x,y-b,z))/b
   def dz=(sample(g,x,y,z+c)-sample(g,x,y,z-c))/c
   def d=sqrt(dx*dx+dy*dy+dz*dz)
   if d<1e-8 { return false }
   write_f(out,0,dx/d) write_f(out,1,dy/d) write_f(out,2,dz/d)
   true
}
