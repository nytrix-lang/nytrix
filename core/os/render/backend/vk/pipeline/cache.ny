;; Source shader compilation. The cache is optional: misses, collisions,
;; unsupported hosts, and failed publication always take the normal glslc path.
module core.os.render.backend.vk.pipeline.cache(compile_source)
use core
use core.mem (memcpy, memcmp)
use core.common as common
use core.os (uid, file_read, file_write, file_remove, file_rename)
use core.os.fs as fs
use core.os.path as path
use core.os.process as proc
use core.os.subprocess (run_capture)
use core.os.sys as sys
use core.math.hash as digest
use core.str as str

;; 256 direct-mapped slots, each with at most 1 MiB of SPIR-V so large
;; PBR/meadow fragment shaders (260-350 KiB) stay cached on disk.
;; Fixed scratch and lock names keep even interrupted publications bounded.
def _max_binary = 1048576
def _max_source = 1048576
def _header = 128
def _nofollow = 0xA0800 ;; O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK

fn _valid_stage(str stage) bool {
   stage=="vert" || stage=="frag" || stage=="comp" || stage=="geom" ||
   stage=="tesc" || stage=="tese" || stage=="rgen" || stage=="rchit" ||
   stage=="rahit" || stage=="rmiss" || stage=="rint" || stage=="rcall" ||
   stage=="task" || stage=="mesh"
}

fn _target(str stage) str {
   (stage=="task" || stage=="mesh") ? "--target-env=vulkan1.2" : ""
}

fn _valid_binary(str binary) bool {
   binary.len>=20 && binary.len%4==0 && load32(binary,0)==0x07230203 &&
   load32(binary,12)>0 && load32(binary,16)==0
}

fn _fresh(str source, str stage, str target) any {
   def temp=run_capture("mktemp",["-d",path.join(path.temp_dir(),".ny-shader-XXXXXX")],nil,false)
   if !temp.get("ok",false) { return 0 }
   def dir=str.strip(to_str(temp.get("stdout","")))
   if dir.len==0 { return 0 }
   def src=path.join(dir,"shader."+stage)
   def spv=path.join(dir,"shader.spv")
   defer { _=file_remove(src) _=file_remove(spv) _=fs.remove_dir(dir) }
   if !is_ok(file_write(src,source)) { return 0 }
   def flag="-fshader-stage="+stage
   def rc=target.len>0
   ? proc.run("glslc",["glslc",target,flag,src,"-o",spv])
   : proc.run("glslc",["glslc",flag,src,"-o",spv])
   if rc!=0 {
      ;; Keep the failing source: the temp dir is removed, and glslc's line
      ;; numbers refer to generated text no file on disk holds.
      def keep=path.join(path.temp_dir(),"ny-shader-failed."+stage)
      _=file_write(keep,source)
      print("[vk:shader] glslc failed rc="+to_str(rc)+" stage="+stage+"; source kept at "+keep)
      return 0
   }
   match file_read(spv) {
      ok(binary) -> {
         if !_valid_binary(binary) { return 0 }
         return binary
      }
      err(_) -> { return 0 }
   }
}

fn _supported() bool {
   #linux {
      #if x86_64 || aarch64 { return true } #endif
   } #endif
   false
}

fn _private_stat(int fd, ptr info, int kind) bool {
   mut number=332
   #aarch64 { number=291 } #endif
   if sys.syscall(number,fd,"",4096,2047,info)!=0 ||
   (load32(info,0)&2047)!=2047 { return false }
   def mode=load16(info,28)
   (mode&61440)==kind && (mode&63)==0 && load32(info,20)==uid() &&
   (kind!=32768 || load32(info,16)==1)
}

fn _private(int fd, int kind) bool {
   def ptr info=malloc(256)
   if !info { return false }
   defer { free(info) }
   _private_stat(fd,info,kind)
}

fn _directory() int {
   if !_supported() { return -1 }
   def dir=path.join(path.cache_dir(),"ny-spirv-v1-"+to_str(uid()))
   mut mkdirat=258
   #aarch64 { mkdirat=34 } #endif
   _=sys.syscall(mkdirat,-100,dir,448)
   def int fd=__open_raw(dir,_nofollow|65536,0)
   if fd<0 { return -1 }
   if !_private(fd,16384) { sys.sys_close_quiet(fd) return -1 }
   fd
}

mut str _glslc_version_cache = ""

fn _glslc_version() str {
   if _glslc_version_cache.len==0 {
      def version=run_capture("glslc",["--version"],nil,false)
      if !version.get("ok",false) { return "" }
      _glslc_version_cache=to_str(version.get("stdout",""))
   }
   _glslc_version_cache
}

fn _key(str source, str stage, str target) str {
   ;; Cache only self-contained sources. Check real #include directives
   ;; line-by-line rather than rejecting any comment/identifier containing
   ;; "include" (the extension directive alone disabled the cache).
   if source.len>_max_source || str.str_contains(source,"\\") ||
   str.str_contains(source,"__FILE__") || str.str_contains(source,"__DATE__") ||
   str.str_contains(source,"__TIME__") || str.str_contains(source,"__TIMESTAMP__") { return "" }
   for line in str.split(source,"\n") {
      def trimmed=str.strip(to_str(line))
      if trimmed.len>0 && str.str_contains(trimmed,"#") {
         def hash_pos=str.find(trimmed,"#")
         if hash_pos>=0 {
            def directive=str.strip(str.str_slice(trimmed,int(hash_pos)+1,trimmed.len))
            if str.startswith(directive,"include") { return "" }
         }
      }
   }
   def compiler=_glslc_version()
   if compiler.len==0 { return "" }
   def source_hash=digest.sha256_hex(source)
   if source_hash.len!=64 { return "" }
   digest.sha256_hex("ny-spirv-v1|glslc|"+target+"|-fshader-stage="+stage+"|"+compiler+"|"+source_hash)
}

fn _slot(int fd, str key) str {
   "/proc/self/fd/"+to_str(fd)+"/slot-"+str._substr(key,0,2)
}

fn _read_exact(int fd, ptr dest, int size) bool {
   mut int n=0
   while n<size {
      def count=__read_fd_raw(fd,ptr_add(dest,n),size-n)
      if count<=0 { return false }
      n+=count
   }
   true
}

fn _lookup(str slot, str key) any {
   def int fd=__open_raw(slot,_nofollow,0)
   if fd<0 { return 0 }
   defer { sys.sys_close_quiet(fd) }
   def ptr info=malloc(256)
   if !info { return 0 }
   defer { free(info) }
   if !_private_stat(fd,info,32768) { return 0 }
   def int size=load64_i(info,40)
   if size<_header+20 || size>_header+_max_binary { return 0 }
   def ptr head=malloc(_header)
   if !head { return 0 }
   defer { free(head) }
   if !_read_exact(fd,head,_header) || memcmp(head,key,64)!=0 { return 0 }
   def int n=size-_header
   def ptr data=bytes_new_raw(n+1)
   if !data || !_read_exact(fd,data,n) { return 0 }
   ;; Reject a record that grew while being read. Our publishers only rename.
   if __read_fd_raw(fd,info,1)!=0 { return 0 }
   store8(data,0,n)
   def binary=init_str(data,n)
   if !_valid_binary(binary) { return 0 }
   def hash=digest.sha256_hex(binary)
   if hash.len!=64 || memcmp(ptr_add(head,64),hash,64)!=0 { return 0 }
   binary
}

fn _write_all(int fd, str data) bool {
   mut int n=0
   while n<data.len {
      def count=__write_fd_raw(fd,ptr_add(data,n),data.len-n)
      if count<=0 { return false }
      n+=count
   }
   true
}

fn _publish(str slot, str key, str binary) {
   if binary.len>_max_binary { return }
   def hash=digest.sha256_hex(binary)
   if hash.len!=64 { return }
   ;; Only publication is locked; compilers and readers never wait for it.
   def lock=__open_raw(slot+".lock",_nofollow|66,384)
   if lock<0 { return }
   defer { sys.sys_close_quiet(lock) }
   if !_private(lock,32768) { return }
   mut flock=73
   #aarch64 { flock=32 } #endif
   if sys.syscall(flock,lock,6)!=0 { return }
   def tmp=slot+".tmp"
   _=file_remove(tmp)
   def fd=__open_raw(tmp,_nofollow|193,384)
   if fd<0 { return }
   def written=_write_all(fd,key) && _write_all(fd,hash) && _write_all(fd,binary)
   sys.sys_close_quiet(fd)
   if written { _=file_rename(tmp,slot) }
   _=file_remove(tmp)
}

fn compile_source(str source, str stage) any {
   "Compile GLSL to exact SPIR-V bytes; cache independent source strings."
   if !_valid_stage(stage) { return 0 }
   def target=_target(stage)
   def dir=_directory()
   if dir<0 { return _fresh(source,stage,target) }
   defer { sys.sys_close_quiet(dir) }
   def key=_key(source,stage,target)
   if key.len!=64 { return _fresh(source,stage,target) }
   def slot=_slot(dir,key)
   if !common.env_truthy("NY_UI_SHADER_RECOMPILE") {
      def hit=_lookup(slot,key)
      if hit { return hit }
   }
   def binary=_fresh(source,stage,target)
   if binary { _publish(slot,key,binary) }
   binary
}
