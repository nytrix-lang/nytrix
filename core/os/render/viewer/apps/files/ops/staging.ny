;; Prepare an entire tree or archive in a private sibling. The Manager publishes
;; the result with a single no-replace rename after the helper has finished.
module core.os.render.viewer.apps.files.ops.staging(read_flags, temp_flags, move_tree, publish, rename_new, archive_target, archive_tool, write_new)
use core
use core.str as str
use core.os (ticks, pid, msleep, file_write, file_remove)
use core.os.sys as sys
use core.os.path as path
use core.os.fs as fs
use core.os.proc as proc
use core.os.process as process
use core.os.atomic as atom

fn read_flags() int {
   ;; O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW.
   #aarch64 { return 0x88800 } #endif
   0xA0800
}

fn temp_flags() int {
   ;; __O_TMPFILE includes O_DIRECTORY, whose value varies by Linux ABI.
   #aarch64 { return 0x484001 } #endif
   0x490001
}

fn rename_new(str src, str dest) int {
   ;; renameat2(AT_FDCWD, ..., RENAME_NOREPLACE) also guards dangling links.
   mut number = 316
   #aarch64 { number = 276 } #endif
   sys.syscall(number, -100, src, -100, dest, 1)
}

fn archive_tool() bool { fs.is_file("/usr/bin/bsdtar") }

fn _physical(str dir) str {
   ;; O_PATH | O_DIRECTORY | O_CLOEXEC. Compare resolved ancestors, so a
   ;; symlinked destination cannot put a staging folder inside its source.
   mut flags = 0x290000
   #aarch64 { flags = 0x284000 } #endif
   def int fd = __open_raw(dir, flags, 0)
   if fd < 0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   proc.readlink("/proc/self/fd/" + to_str(fd))
}

fn _private(str dir) str {
   mut mkdirat = 258
   #aarch64 { mkdirat = 34 } #endif
   def folder = path.join(dir, ".ny-stage-" + to_str(pid()) + "-" + to_str(ticks()))
   if sys.syscall(mkdirat, -100, folder, 448) != 0 { return "" }
   ;; A parent's default ACL must not flow through this temporary directory
   ;; to cp or archive output. Explicit source ACLs are installed by cp -a.
   mut remove_attr=197
   #aarch64 { remove_attr=14 } #endif
   def status=sys.syscall(remove_attr,folder,"system.posix_acl_default")
   if status!=0 && status!= -61 && status!= -95 {
      _=fs.remove_dir(folder)
      return ""
   }
   folder
}

fn _discard(str stage) {
   ;; Only clean the scratch directory allocated by _private. Never traverse
   ;; a user-supplied path, even if a copied tree contains symbolic links.
   if stage == "" || !str.startswith(path.basename(stage), ".ny-stage-" + to_str(pid()) + "-") { return }
   if is_ok(fs.remove_dir(stage)) { return }
   _ = process.run("/usr/bin/rm", ["-rf", "--one-file-system", "--", stage])
}

fn write_new(str file,any content) str {
   "Publish a completed asset next to its source, adding a suffix on name collisions."
   #linux {
      #if x86_64 || aarch64 {
         def dir=path.dirname(file)
         def folder=_private(dir)
         if folder=="" { return "" }
         def temp=path.join(folder,"asset")
         defer { _=file_remove(temp) _=fs.remove_dir(folder) }
         if !is_ok(file_write(temp,content)) { return "" }
         def parts=path.splitext(file)
         for i in range(32) {
            def name=i==0 ? file : to_str(parts[0])+" "+to_str(i+1)+to_str(parts[1])
            def rc=rename_new(temp,name)
            if rc==0 { return name }
            if rc!=-17 { return "" }
         }
      } #endif
   } #endif
   ""
}

fn archive_target(list paths, bool unpack) str {
   if paths.len == 0 { return "" }
   def dir = path.dirname(paths[0])
   mut name = "Archive.zip"
   if unpack {
      if paths.len != 1 { return "" }
      def parts = path.splitext(path.basename(paths[0]))
      if parts[0] == "" || parts[0] == "." || parts[0] == ".." { return "" }
      name = parts[0] + " (extracted)"
   } elif paths.len == 1 { name = path.basename(paths[0]) + ".zip" }
   path.join(dir, name)
}

fn _helper(str tool, list args, ptr stop, ptr written) int {
   ;; Only signal our own unreaped child. Drain its diagnostic pipe without
   ;; blocking so a noisy helper cannot stall the worker or hide cancellation.
   if atom.atomic_load(stop) != 0 { return -125 }
   def ptr scratch = malloc(8192)
   if !scratch { return -12 }
   defer { free(scratch) }
   def child = process.popen(tool, [tool].extend(args))
   if !is_list(child) { return -5 }
   def int id = child[0]
   def int fd = child[2]
   sys.sys_close_quiet(child[1])
   defer { sys.sys_close_quiet(fd) }
   mut fcntl, wait4 = 72, 61
   #aarch64 { fcntl = 25 wait4 = 260 } #endif
   def nonblocking = sys.syscall(fcntl, fd, 4, 2048) == 0
   def io = "/proc/" + to_str(id) + "/io"
   mut int sampled = 0
   mut int sent = 0
   while true {
      def int exited = sys.syscall(wait4, id, scratch, 1, 0)
      if exited == id {
         if sent != 0 || atom.atomic_load(stop) != 0 { return -125 }
         return load32(scratch, 0) == 0 ? 0 : -5
      }
      if exited == -4 { continue }
      if exited < 0 { return -5 }
      def now = ticks()
      if !nonblocking || atom.atomic_load(stop) != 0 {
         if sent == 0 { _ = sys.sys_kill(id, 15) sent = now }
         elif sent > 0 && now - sent >= 500000000 { _ = sys.sys_kill(id, 9) sent = -1 }
      }
      if nonblocking { _ = __read_fd_raw(fd, scratch, 8192) }
      if written && now - sampled > 50000000 {
         def n = proc.kv_int(proc.read(io, 512), "wchar", -1)
         if n > 0 { atom.atomic_store(written, n) }
         sampled = now
      }
      msleep(8)
   }
   -5
}

fn publish(str action, list paths, str dest, ptr stop, bool replace=false, ptr written=0) int {
   if replace && action != "copy" { return -22 }
   if paths.len == 0 || !path.is_abs(dest) { return -22 }
   def src = paths[0]
   def parent = path.dirname(dest)
   if action == "copy" && fs.is_dir(src) {
      def origin = _physical(src)
      def target = _physical(parent)
      if origin == "" || origin == "/" || target == "" || target == origin || str.startswith(target, origin + "/") {
         return -22
      }
   }
   if action != "copy" && !archive_tool() { return -38 }
   if atom.atomic_load(stop) != 0 { return -125 }
   def stage = _private(parent)
   if stage == "" { return -13 }
   defer { _discard(stage) }
   ;; Preserve the intended name for a restart. Neither a partial copy
   ;; nor a retired original is ever published by the recovery action.
   def name = path.basename(dest)
   if name == "" || name == "." || name == ".." || path.has_sep(name) { return -22 }
   def temp = path.join(stage, name)
   mut result = -1
   if action == "copy" {
      ;; Copy links as links and keep timestamps, mode, ACLs and hard links.
      result = _helper("/usr/bin/cp", ["-a", "--preserve=xattr", "--", src, temp], stop, written)
   } elif action == "extract" {
      if is_ok(fs.make_dir(temp)) {
         result = _helper("/usr/bin/bsdtar", ["-xf", src, "-C", temp, "--no-same-owner", "--no-same-permissions"], stop, written)
      }
   } elif action == "compress" {
      mut args = ["--format", "zip", "-cf", temp, "-C", parent, "--"]
      for file in paths {
         if path.dirname(file) != parent { return -22 }
         args = args.append("./" + path.basename(file))
      }
      result = _helper("/usr/bin/bsdtar", args, stop, written)
   }
   if atom.atomic_load(stop) != 0 { return -125 }
   if result != 0 { return -5 }
   if replace { return __rename_raw(temp, dest) }
   rename_new(temp, dest)
}

;; Cross-volume moves compare the whole source before retiring it. Refuse
;; special files, nested mounts and unreadable directories. Never follow links.
fn _scan(str dir, str rel, ptr buf, dict snapshot, bool check, ptr stop, int mount, int depth) int {
   if depth>256 || atom.atomic_load(stop)!=0 { return -125 }
   mut statx=332
   #aarch64 { statx=291 } #endif
   def file=dir+rel
   if sys.syscall(statx,-100,file,256,6143,buf)!=0 { return -116 }
   def mode=load16(buf,28) & 61440
   def volume=load64_i(buf,144)
   if (depth>0 && volume!=mount) || (mode!=16384 && mode!=32768 && mode!=40960) { return -18 }
   if depth==0 && mode!=16384 { return -116 }
   def entry=depth==0 ? "." : rel
   def stamp=to_str(load64_i(buf,136))+"/"+to_str(load64_i(buf,32))+"/"+to_str(load64_i(buf,40))+
   "/"+to_str(load64_i(buf,112))+"/"+to_str(load32(buf,120))+(depth==0 ? "" : "/"+to_str(load64_i(buf,96))+"/"+to_str(load32(buf,104)))
   if check {
      if snapshot.get(entry,"")!=stamp { return -116 }
   } else { snapshot[entry]=stamp }
   if mode!=16384 { return 1 }
   def children=fs.list_dir_checked(file)
   if !is_list(children) { return -13 }
   mut count=1
   for name in children {
      def n=_scan(dir,rel+"/"+name,buf,snapshot,check,stop,volume,depth+1)
      if n<0 { return n }
      count+=n
   }
   count
}

fn move_tree(str src,str dest,ptr stop,ptr written) int {
   if !stop || !path.is_abs(src) || path.normalize(src)!=src || src=="/" { return -22 }
   def origin=_physical(src)
   def target=_physical(path.dirname(dest))
   if origin=="" || origin=="/" || target=="" || target==origin || str.startswith(target,origin+"/") { return -22 }
   def ptr buf=malloc(256)
   if !buf { return -12 }
   defer { free(buf) }
   def snapshot=dict(64)
   def n=_scan(src,"",buf,snapshot,false,stop,0,0)
   if n<0 { return n }
   def result=publish("copy",[src],dest,stop,false,written)
   if result!=0 { return result }
   ;; The destination is now visible. A late cancellation or mutation leaves
   ;; both versions in place, never a partial destination or a lost source.
   if _scan(src,"",buf,snapshot,true,stop,0,0)!=n || atom.atomic_load(stop)!=0 { return -116 }
   def container=_private(path.dirname(src))
   if container=="" { return -116 }
   def retired=path.join(container,path.basename(src))
   if rename_new(src,retired)!=0 { _discard(container) return -116 }
   ;; A competing rename between the last check and retirement must never
   ;; make cleanup remove an unrelated tree. Compare relative entries again.
   if _scan(retired,"",buf,snapshot,true,stop,0,0)!=n {
      if rename_new(retired,src)==0 { _discard(container) }
      return -116
   }
   _discard(container)
   if fs.is_dir(container) { return -116 }
   0
}
