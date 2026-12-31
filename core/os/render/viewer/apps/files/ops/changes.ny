;; Reversible Manager edits. Record identities as well as paths, and never
;; overwrite an entry that appeared after the user reviewed a batch.
module core.os.render.viewer.apps.files.ops.changes(protect, interrupted, recover, identity, compact_name, pattern, names, trash_dir, ensure_trash, trash_folders, in_trash, plan, run_batch, inverse, launch, poll, close, remember, recall)
use core
use core.str as str
use core.math (min,max)
use core.encoding as encoding
use core.os (uid, env, file_remove, thread_spawn, thread_join)
use core.os.time (format_time)
use core.os.path as path
use core.os.fs as fs
use core.os.proc as proc
use core.os.sys as sys
use core.os.atomic as atom
use core.os.subprocess (run_capture)
use core.os.render.viewer.apps.files.ops as ops
use core.os.render.viewer.apps.files.ops.staging as stage

fn compact_name(str name, int columns) str {
   "Keep a distinguishing prefix, sequence number and extension in narrow reviews."
   if columns <= 0 { return "" }
   if name.len <= columns { return name }
   def n = str.utf8_len(name)
   if n <= columns { return name }
   if columns == 1 { return "…" }
   def suffix = int((columns - 1) / 2)
   str.utf8_slice(name, 0, columns - 1 - suffix) + "…" + str.utf8_slice(name, n - suffix, n)
}

fn pattern(str spec, str name, bool directory, int number,str modified="") str {
   def parts = directory ? [name, ""] : path.splitext(name)
   ;; Expand only tokens in the pattern. Braces in an actual filename are data.
   mut out = ""
   mut pos = 0
   mut start = 0
   while pos < spec.len {
      if load8(spec, pos) != 123 { pos += 1 continue }
      out += str._substr(spec, start, pos)
      start = pos + 1
      pos = start
      while pos < spec.len && load8(spec, pos) != 125 { pos += 1 }
      if pos == spec.len { return "" }
      def token = str._substr(spec, start, pos)
      if token == "name" { out += parts[0] }
      elif token == "ext" { out += parts[1] }
      elif token == "date" && modified!="" { out+=modified }
      elif token == "n" || token == "nn" || token == "nnn" || token == "nnnn" {
         out += str.pad_start(to_str(number), token.len, "0")
      } else { return "" }
      if out.len > 255 { return "" }
      pos += 1
      start = pos
   }
   out + str._substr(spec, start, spec.len)
}

fn _leaf(str name) bool {
   if name.len == 0 || name.len > 255 || name == "." || name == ".." || path.has_sep(name) { return false }
   for i in range(name.len) { if load8(name, i) == 0 { return false } }
   str.utf8_valid(name)
}

;; POSIX extended expressions return a status for incomplete input while the
;; user types. Use the Linux libc ABI (32-bit regoff_t), once per preview.
#linux {
   extern "" {
      fn _regcomp(ptr rx, ptr expression, i32 options) i32 as "regcomp"
      fn _regexec(ptr rx, ptr value, u64 n, ptr spans, i32 options) i32 as "regexec"
      fn _regfree(ptr rx) as "regfree"
   }
} #endif

fn _replace(ptr rx, ptr spans, str name, str replacement) str {
   #linux {
      if _regexec(rx, name, 10, spans, 0) != 0 { return name }
      mut out = str._substr(name, 0, load32(spans, 0))
      mut start = 0
      mut i = 0
      while i + 1 < replacement.len {
         def group = load8(replacement, i + 1) - 48
         if load8(replacement, i) == 92 && group >= 0 && group < 10 {
            out += str._substr(replacement, start, i)
            def a = load32(spans, group * 8)
            def b = load32(spans, group * 8 + 4)
            if a >= 0 && b > a && b <= name.len { out += str._substr(name, a, b) }
            i += 2
            start = i
         } else { i += 1 }
      }
      return out + str._substr(replacement, start, replacement.len) + str._substr(name, load32(spans, 4), name.len)
   } #endif
   name
}

fn _transform(list row, int number, str spec, dict opts, ptr rx, ptr spans) str {
   if spec.len > 255 { return "" }
   def mode = int(opts.get("mode", 0))
   if mode == 0 {
      mut date=""
      if str.str_contains(spec,"{date}") && ops.supported() {
         def ptr info=malloc(256)
         if info {
            if _stat(row[1],info)==0 { date=str.str_slice(format_time(load64_i(info,112)),0,10) }
            free(info)
         }
      }
      return pattern(spec,row[0],row[3],number,date)
   }
   def parts = row[3] ? [row[0], ""] : path.splitext(row[0])
   def str base = to_str(parts[0])
   def str ext = to_str(parts[1])
   if mode == 1 {
      def n = str.utf8_len(base)
      def offset = int(opts.get("offset", 0))
      if offset >= n { return base + spec + ext }
      return str.utf8_slice(base, 0, offset) + spec + str.utf8_slice(base, offset, n) + ext
   }
   if mode == 2 { return (opts.get("upper", false) ? str.upper(base) : str.lower(base)) + ext }
   if mode==3 { return _replace(rx, spans, base, opts.get("replacement", "")) + ext }
   if mode==4 {
      if spec=="" { return row[0] }
      return str.str_replace(base,spec,to_str(opts.get("replacement","")))+ext
   }
   if mode==5 {
      def n=str.utf8_len(base)
      def start=int(opts.get("offset",0))
      def count=int(opts.get("removeCount",1))
      if start<0 || count<0 || start>n { return row[0] }
      return str.utf8_slice(base,0,start)+str.utf8_slice(base,min(n,start+count),n)+ext
   }
   if mode==6 {
      if row[3] { return row[0] }
      return base+(spec=="" ? "" : (str.startswith(spec,".") ? spec : "."+spec))
   }
   row[0]
}

fn names(list rows, str spec, dict taken, dict opts={}) dict {
   mut ptr rx = 0
   mut ptr spans = 0
   if opts.get("mode", 0) == 3 {
      #linux {
         ;; Reserve space for the opaque POSIX regex_t and ten regmatch_t pairs.
         rx = malloc(512)
         spans = malloc(80)
         if !rx || !spans || spec.len == 0 || spec.len > 255 || _regcomp(rx, spec, 1) != 0 {
            if rx { free(rx) }
            if spans { free(spans) }
            return {"error":"Enter a valid extended regular expression.", "pairs":[], "count":0}
         }
      } #else { return {"error":"Regex unavailable.", "pairs":[], "count":0} } #endif
   }
   defer {
      #linux { if rx { _regfree(rx) free(rx) free(spans) } } #endif
   }
   mut pairs = []
   mut seen = {}
   mut issue = ""
   mut count = 0
   def first=max(0,min(999999,int(opts.get("start",1))))
   def step=max(1,min(1000,int(opts.get("step",1))))
   for row in rows {
      def name = _transform(row, first+pairs.len*step, spec, opts, rx, spans)
      mut why = ""
      if !_leaf(name) { why = "Invalid name or pattern" }
      elif seen.contains(name) {
         why = "Duplicate name"
         def previous = pairs[int(seen.get(name))]
         if previous[2] == "" && previous[0] != name { count -= 1 }
         previous[2] = why
      }
      elif row[0] != name && taken.contains(name) { why = "Already exists" }
      elif row[0] != name { count += 1 }
      if why != "" && issue == "" { issue = why + "   " + name }
      pairs = pairs.append([row[0], name, why])
      seen[name] = pairs.len - 1
   }
   if issue == "" && count == 0 { issue = "No names would change." }
   {"pairs":pairs, "error":issue, "count":count}
}

fn _stat(str file, ptr buf) int {
   mut number = 332
   #aarch64 { number = 291 } #endif
   sys.syscall(number, -100, file, 256, 2047, buf)
}

fn identity(str file) str {
   def ptr buf = malloc(256)
   if !buf { return "" }
   defer { free(buf) }
   if _stat(file, buf) != 0 { return "" }
   to_str(load64_i(buf, 136)) + "/" + to_str(load64_i(buf, 32)) + "/" + to_str(load64_i(buf, 80)) + "/" + to_str(load32(buf, 88))
}

fn _abandoned(str folder,str name) bool {
   if !ops.supported() || !path.is_abs(folder) || !str.startswith(name,".ny-stage-") || !_leaf(name) { return false }
   def parts=str.split(name,"-")
   if parts.len!=4 || parts[2].len==0 || parts[2].len>7 || parts[3].len==0 || parts[3].len>20 { return false }
   for part in [parts[2],parts[3]] {
      for i in range(part.len) {
         def c=load8(part,i)
         if c<48 || c>57 { return false }
      }
   }
   mut int owner=0
   for i in range(parts[2].len) { owner=owner*10+load8(parts[2],i)-48 }
   ;; Fail closed on permission errors and PID reuse. Never follow a link
   ;; with a plausible name, or touch a different user's scratch folder.
   if owner<1 || owner>4194304 || sys.sys_kill(owner,0)!= -3 { return false }
   def ptr buf=malloc(256)
   if !buf { return false }
   defer { free(buf) }
   if _stat(path.join(folder,name),buf)!=0 { return false }
   load32(buf,20)==uid() && (load16(buf,28)&61440)==16384 && (load16(buf,28)&63)==0
}

fn interrupted(str folder,list folders) list {
   for row in folders {
      def name=row[0]
      if _abandoned(folder,name) { return [name,identity(path.join(folder,name))] }
   }
   []
}

fn recover(str folder,list candidate) str {
   "Make the interrupted transfer visible for review without merging or deleting files."
   if candidate.len!=2 || candidate[1]=="" || !_abandoned(folder,candidate[0]) { return "" }
   def src=path.join(folder,candidate[0])
   if identity(src)!=candidate[1] { return "" }
   def name="Recovered transfer "+str.str_slice(candidate[0],10,candidate[0].len)
   if ops.rename_new(src,path.join(folder,name))!=0 { return "" }
   name
}

fn _data_path(str value) str {
   ;; The generic path helpers interpret backslashes as separators. Reject
   ;; unsupported components instead of silently targeting a different path.
   if str.str_contains(value, "\\") { return "" }
   for component in str.split(value, "/") { if component == ".." { return "" } }
   path.normalize(value)
}

fn _data_dir() str {
   ;; XDG base paths are absolute; a relative value is ignored, not resolved
   ;; against the Manager's working directory. Whitespace is part of a path.
   def xdg = env("XDG_DATA_HOME")
   if path.is_abs(xdg) { return _data_path(xdg) }
   def home = env("HOME")
   if !path.is_abs(home) { return "" }
   _data_path(path.join(home, ".local/share"))
}

fn _home_trash() str {
   def data = _data_dir()
   data == "" || data == "/" ? "" : path.join(data, "Trash")
}

fn trash_dir() str {
   def root = _home_trash()
   root == "" ? "" : path.join(root, "files")
}

fn _mkdir(str dir) int {
   mut mkdirat = 258
   #aarch64 { mkdirat = 34 } #endif
   sys.syscall(mkdirat, -100, dir, 448)
}

fn _data_parent(str dir, int depth=0) bool {
   if !path.is_abs(dir) || depth > 256 { return false }
   if fs.is_dir(dir) { return true }
   if !_data_parent(path.dirname(dir), depth + 1) { return false }
   _ = _mkdir(dir)
   fs.is_dir(dir)
}

fn _private(str dir, ptr buf, bool create, bool volume) bool {
   if create && _stat(dir, buf) == -2 { _ = _mkdir(dir) }
   if _stat(dir, buf) != 0 { return false }
   def mode = load16(buf, 28)
   (mode & 61440) == 16384 && load32(buf, 20) == uid() && (mode & (volume ? 63 : 18)) == 0
}

fn _mount(str file) int {
   ;; Device numbers alone cannot distinguish bind mounts. Request the
   ;; statx mount ID, and fail closed if the kernel did not provide it.
   def ptr buf = malloc(256)
   if !buf { return -1 }
   defer { free(buf) }
   mut number = 332
   #aarch64 { number = 291 } #endif
   if sys.syscall(number, -100, file, 256, 6143, buf) != 0 || (load32(buf, 0) & 4096) == 0 { return -1 }
   load64_i(buf, 144)
}

fn _physical(str dir) str {
   mut flags = 0x290000
   #aarch64 { flags = 0x284000 } #endif
   def int fd = __open_raw(dir, flags, 0)
   if fd < 0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   proc.readlink("/proc/self/fd/" + to_str(fd))
}

fn _absolute(str file) bool {
   if !path.is_abs(file) || path.normalize(file) != file { return false }
   for i in range(file.len) { if load8(file, i) == 0 { return false } }
   true
}

fn _physical_entry(str file) str {
   if !_absolute(file) || file == "/" { return "" }
   def parent = _physical(path.dirname(file))
   if !_absolute(parent) { return "" }
   path.join(parent, path.basename(file))
}

fn _mount_top(str dir, int mount) str {
   if mount < 0 || _mount(dir) != mount { return "" }
   mut current = dir
   for i in range(256) {
      def parent = path.dirname(current)
      if current == parent { return current }
      def other = _mount(parent)
      if other < 0 { return "" }
      if other != mount { return current }
      current = parent
   }
   ""
}

fn _trusted_top(str dir, ptr buf, bool shared) bool {
   if _stat(dir, buf) != 0 { return false }
   def mode = load16(buf, 28)
   def owner = load32(buf, 20)
   ;; A sticky directory prevents other writers from replacing the user's
   ;; Trash. Its owner must also be trusted to keep that directory in place.
   (mode & 61440) == 16384 && (owner == 0 || owner == uid()) &&
   ((mode & 512) != 0 || (!shared && (mode & 18) == 0))
}

fn _trash_root(str root, str top, bool create) bool {
   if root == "" { return false }
   def ptr buf = malloc(256)
   if !buf { return false }
   defer { free(buf) }
   def volume = top != ""
   if volume {
      if !_trusted_top(top, buf, false) { return false }
      if path.dirname(root) != top {
         if !_trusted_top(path.dirname(root), buf, true) || _mount(path.dirname(root)) != _mount(top) { return false }
      }
   } elif !_trusted_top(_physical(path.dirname(root)), buf, false) { return false }
   if !_private(root, buf, create, volume) { return false }
   def mount = _mount(root)
   if mount < 0 || (volume && mount != _mount(top)) { return false }
   for leaf in ["info", "files"] {
      def dir = path.join(root, leaf)
      if !_private(dir, buf, create, volume) || _mount(dir) != mount { return false }
   }
   true
}

fn ensure_trash() bool {
   if !ops.supported() { return false }
   def root = _home_trash()
   root != "" && _data_parent(path.dirname(root)) && _trash_root(root, "", true)
}

fn _within(str file, str root) bool {
   root != "" && (file == root || (root == "/" ? path.is_abs(file) : str.startswith(file, root + "/")))
}

fn _protected(str file, str top) bool {
   def home = _home_trash()
   if home != "" {
      if _within(file, home) || _within(home, file) { return true }
      def parent = _physical(path.dirname(home))
      if parent != "" {
         def real = path.join(parent, "Trash")
         if _within(file, real) || _within(real, file) { return true }
      }
   }
   if top == "" || !_within(file, top) { return false }
   if file == top { return true }
   def rel = str._substr(file, top == "/" ? 1 : top.len + 1, file.len)
   def first = str.split(rel, "/")[0]
   first == ".Trash" || str.startswith(first, ".Trash-")
}

fn _trash_target(int mount, str top) str {
   ;; Prefer the home Trash for its own mount, otherwise use one of the
   ;; two standard per-volume layouts. Never create the shared .Trash.
   def home = _home_trash()
   def home_ok = ensure_trash()
   if home_ok && _mount(home) == mount { return home }
   ;; An unsafe home Trash on this very mount must not be bypassed by
   ;; silently creating another Trash at the mount root.
   if !home_ok && home != "" && _mount(_physical(path.dirname(home))) == mount { return "" }
   if top != "" {
      def user = to_str(uid())
      def shared = path.join(top, ".Trash/" + user)
      if _trash_root(shared, top, true) { return shared }
      def own = path.join(top, ".Trash-" + user)
      if _trash_root(own, top, true) { return own }
   }
   ;; Cross-device copy to the home Trash is the existing safe fallback
   ;; when a volume has no usable local Trash.
   home_ok ? home : ""
}

fn _location(str file) list {
   ;; Identify only direct children of an actual, validated Trash/files
   ;; directory. A similarly named directory deeper in a mount is not Trash.
   if !_absolute(file) || path.basename(path.dirname(file)) != "files" { return [] }
   def root = path.dirname(path.dirname(file))
   def home = _home_trash()
   if home != "" && (root == home || root == _physical(home)) {
      if _trash_root(home, "", false) { return [home, ""] }
      return []
   }
   if _physical(root) != root { return [] }
   def user = to_str(uid())
   mut top = ""
   if path.basename(root) == ".Trash-" + user { top = path.dirname(root) }
   elif path.basename(root) == user && path.basename(path.dirname(root)) == ".Trash" { top = path.dirname(path.dirname(root)) }
   if top == "" || _mount_top(root, _mount(root)) != top || !_trash_root(root, top, false) { return [] }
   [root, top]
}

fn in_trash(str dir) bool {
   "True for an existing, validated Trash/files directory, without creating it."
   if !ops.supported() || !_absolute(dir) || path.basename(dir) != "files" { return false }
   _location(path.join(dir, ".ny-trash-probe")).len != 0
}

fn trash_folders() list {
   "List existing home and mounted volume Trash folders without creating them."
   if !ops.supported() { return [] }
   mut out = []
   mut seen = {}
   def home = trash_dir()
   if in_trash(home) {
      out = out.append(home)
      seen[_physical(home)] = true
   }
   def data = proc.read("/proc/self/mountinfo", 1048576)
   ;; Ignore an incomplete final record and cap work on very large mount tables.
   def lines = str.split(data, "\n")
   mut visited = {}
   mut int count = 0
   for line in lines {
      count += 1
      if count >= lines.len || count > 4096 { break }
      def parts = str.split_words(line)
      if parts.len < 6 { continue }
      def top = proc.mount_unescape(to_str(parts[4]))
      if !_absolute(top) || visited.contains(top) { continue }
      visited[top] = true
      def user = to_str(uid())
      for root in [path.join(top, ".Trash/" + user), path.join(top, ".Trash-" + user)] {
         def files = path.join(root, "files")
         if in_trash(files) {
            def real = _physical(files)
            if !seen.contains(real) {
               seen[real] = true
               out = out.append(files)
            }
         }
      }
   }
   out
}

fn _info(str file) str {
   path.join(path.dirname(path.dirname(file)), "info/" + path.basename(file) + ".trashinfo")
}

fn _original(str file, list location) str {
   def int fd = __open_raw(_info(file), stage.read_flags(), 0)
   if fd < 0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   def ptr info = malloc(256)
   if !info { return "" }
   defer { free(info) }
   mut statx = 332
   #aarch64 { statx = 291 } #endif
   if sys.syscall(statx, fd, "", 4096, 2047, info) != 0 ||
   (load16(info, 28) & 61440) != 32768 || load32(info, 20) != uid() ||
   (load16(info, 28) & 18) != 0 { return "" }
   def ptr buf = bytes_new_raw(16386)
   if !buf { return "" }
   mut int n = 0
   while n < 16385 {
      def got = __read_fd_raw(fd, ptr_add(buf, n), 16385 - n)
      if got < 0 { return "" }
      if got == 0 { break }
      n += got
   }
   if n <= 0 || n > 16384 { return "" }
   def data = init_str(buf, n)
   for i in range(n) { if load8(data, i) == 0 { return "" } }
   if !str.startswith(data, "[Trash Info]\n") { return "" }
   def top = to_str(location[1])
   for line in str.split(data, "\n") {
      if !str.startswith(line, "Path=") { continue }
      def value = str._substr(line, 5, line.len)
      if !encoding.percent_is_valid(value) || str.str_contains(value, "%00") { return "" }
      mut dest = encoding.percent_decode(value)
      if dest == "" || path.normalize(dest) != dest || dest == "." || dest == ".." || str.startswith(dest, "../") { return "" }
      if path.is_abs(dest) {
         if top != "" { return "" }
      } else {
         def base = top == "" ? _physical(path.dirname(location[0])) : top
         if base == "" { return "" }
         dest = path.join(base, dest)
      }
      if dest == "/" || _physical_entry(dest) != dest { return "" }
      def mount = _mount(path.dirname(dest))
      if mount < 0 || _protected(dest, _mount_top(path.dirname(dest), mount)) { return "" }
      if top != "" && (!_within(dest, top) || mount != _mount(top)) { return "" }
      return dest
   }
   return ""
}

fn _reserve(str src, str dest, str stamp, list location) bool {
   def file = _info(dest)
   def top = to_str(location[1])
   if top != "" && (!_within(src, top) || src == top || _mount(src) != _mount(top)) { return false }
   def original = top == "" ? src : str._substr(src, top == "/" ? 1 : top.len + 1, src.len)
   def encoded = str.str_replace(encoding.percent_encode(original), "%2F", "/")
   if encoded == "" || stamp.len != 19 { return false }
   def data = "[Trash Info]\nPath=" + encoded + "\nDeletionDate=" + stamp + "\n"
   ;; Create exclusively, and flush the recovery information before moving the payload.
   def int fd = __open_raw(file, 0x800C1, 384)
   if fd < 0 { return false }
   mut sync = 74
   #aarch64 { sync = 82 } #endif
   def ok = __write_off_raw(fd, data, data.len, 0) == data.len && sys.syscall(sync, fd) == 0
   sys.sys_close_quiet(fd)
   if !ok { _ = file_remove(file) }
   ok
}

fn plan(str action, list rows, list pairs=[]) dict {
   if !ops.supported() || rows.len == 0 { return {"error":"Select items first."} }
   if action != "rename" && action != "trash" && action != "restore" { return {"error":"Unknown action."} }
   if action == "rename" && rows.len != pairs.len { return {"error":"Review the selected names."} }
   mut steps = []
   mut used = {}
   mut i = 0
   for row in rows {
      mut str src = row[1]
      def real = _physical_entry(src)
      if real == "" { return {"error":"Invalid source path."} }
      def mount = _mount(real)
      def parent_mount = _mount(path.dirname(real))
      def top = _mount_top(path.dirname(real), parent_mount)
      mut dest = ""
      if action == "restore" {
         def location = _location(src)
         if location.len == 0 { return {"error":"Select an item in a safe Trash directory."} }
         if mount < 0 || mount != parent_mount { return {"error":"Cannot restore a mount point."} }
         dest = _original(src, location)
         if dest == "" { return {"error":"Missing or invalid restore location."} }
      } elif _protected(real, top) || _protected(src, top) {
         return {"error":"Cannot edit Trash or a parent folder here."}
      } elif action == "trash" {
         if mount < 0 || parent_mount != mount || top == "" { return {"error":"Cannot trash a mount point or identify its filesystem."} }
         ;; Record the real parent path, never a symlink alias that could be
         ;; redirected before restoring an item.
         src = real
         def root = _trash_target(mount, top)
         if root == "" { return {"error":"Cannot open a safe desktop Trash on this filesystem."} }
         def files = path.join(root, "files")
         mut leaf = path.basename(src)
         if leaf.len > 220 { leaf = "Item" }
         dest = path.join(files, leaf)
         mut suffix = 0
         while used.contains(dest) || identity(dest) != "" || identity(_info(dest)) != "" {
            suffix += 1
            if suffix > 10000 { return {"error":"Cannot reserve a name in Trash."} }
            dest = path.join(files, leaf + "." + to_str(suffix))
         }
      } else {
         def pair = pairs[i]
         if pair[0] != path.basename(src) || !_leaf(pair[1]) || pair[2] != "" { return {"error":"Check the new names."} }
         dest = path.join(path.dirname(src), pair[1])
      }
      i += 1
      if src == dest { continue }
      def id = identity(src)
      if id == "" { return {"error":"Missing item   " + path.basename(src)} }
      if used.contains(dest) || identity(dest) != "" { return {"error":"Already exists   " + path.basename(dest)} }
      used[dest] = true
      steps = steps.append([src, dest, id])
   }
   if steps.len == 0 { return {"error":"Nothing to change."} }
   {"action":action, "steps":steps}
}

fn protect(dict job, bool rollback) int {
   "Keep a replaced file recoverable in the desktop Trash even after Manager exits."
   if rollback {
      def back = inverse(job.get("backup"))
      return run_batch(back).contains("error") ? -116 : 0
   }
   def dest = job.get("dest")
   if identity(dest) == "" { return 0 }
   def batch = plan("trash", [[path.basename(dest), dest]])
   if batch.contains("error") { return -13 }
   def saved = run_batch(batch, job.get("stop"))
   if saved.contains("error") { return -116 }
   job["backup"] = saved
   0
}

fn _reverse(str action) str {
   if action == "trash" { return "restore" }
   if action == "restore" { return "trash" }
   if action == "create" { return "retire" }
   action
}

fn inverse(dict batch) dict {
   def action = batch.get("action")
   mut steps = []
   def source = batch.get("steps")
   mut i = source.len
   while i > 0 {
      i -= 1
      def row = source[i]
      if row.len > 3 { steps = steps.append([row[1], row[0], row[2], _reverse(row[3])]) }
      else { steps = steps.append([row[1], row[0], row[2]]) }
   }
   {"action":_reverse(action), "steps":steps}
}

fn _move(str action, list row, str stamp,ptr stop=0) int {
   def src = row[0]
   def dest = row[1]
   if row[2] == "" || identity(src) != row[2] { return -116 }
   mut local = false
   mut meta = ""
   mut meta_id = ""
   if action == "trash" || action == "restore" {
      def trashed = action == "trash" ? dest : src
      def original = action == "trash" ? src : dest
      def location = _location(trashed)
      if location.len == 0 || _physical_entry(original) != original { return -116 }
      def top = to_str(location[1])
      def mount = _mount(path.dirname(original))
      if mount < 0 || _protected(original, _mount_top(path.dirname(original), mount)) { return -116 }
      local = top != ""
      if local && (!_within(original, top) || mount != _mount(top)) { return -18 }
      meta = _info(trashed)
      if action == "trash" {
         if _mount(src) != mount { return -18 }
         if !_reserve(src, dest, stamp, location) { return -17 }
         meta_id = identity(meta)
         if meta_id == "" { return -116 }
         if identity(src) != row[2] {
            if identity(meta) == meta_id { _ = file_remove(meta) }
            return -116
         }
      } else {
         meta_id = identity(meta)
         if meta_id == "" || _mount(src) != _mount(path.dirname(src)) || _original(src, location) != dest ||
         identity(meta) != meta_id { return -116 }
      }
   }
   ;; Local Trash never falls back to copying across an unexpected mount.
   def code = local ? ops.rename_new(src, dest) : ops.relocate(src, dest, stop)
   ;; A cross-device retirement can fail after publication. Keep the
   ;; restore record for that copy even if the source also survives.
   if meta_id != "" && identity(meta) == meta_id {
      if action == "trash" && code != 0 && (code!= -116 || identity(dest)=="") { _ = file_remove(meta) }
      if action == "restore" && code == 0 { _ = file_remove(meta) }
   }
   code
}

fn run_batch(dict batch, ptr stop=0) dict {
   if batch.contains("error") { return batch }
   def action = batch.get("action")
   ;; An undo may first remove the new entry, then restore its predecessor
   ;; to that same path. Resolve all Trash names before moving anything.
   mut rows = []
   mut needs_trash = false
   for row in batch.get("steps") {
      def kind = row.get(3, action)
      if kind == "retire" { rows = rows.append([path.basename(row[0]), row[0]]) }
      if kind == "restore" || kind == "trash" || kind == "retire" { needs_trash = true }
   }
   if rows.len > 0 {
      def undo = plan("trash", rows)
      if undo.contains("error") { return undo }
      mut index = 0
      mut steps = []
      for row in batch.get("steps") {
         if row.get(3, action) == "retire" {
            def step = undo.get("steps")[index]
            if step[2] != row[2] { return {"error":"The destination has changed."} }
            steps = steps.append([step[0], step[1], step[2], "trash"])
            index += 1
         } else { steps = steps.append(row) }
      }
      return run_batch({"action":action == "retire" ? "trash" : action, "steps":steps}, stop)
   }
   mut stamp = ""
   if needs_trash {
      stamp = str.strip(run_capture("/usr/bin/date", ["+%Y-%m-%dT%H:%M:%S"], nil, false).get("stdout", ""))
      if stamp.len != 19 { return {"error":"Cannot determine local deletion time."} }
   }
   mut done = []
   for row in batch.get("steps") {
      def code = stop && atom.atomic_load(stop) != 0 ? -125 : _move(row.get(3, action), row, stamp, stop)
      if code != 0 {
         def back = inverse({"action":action, "steps":done})
         mut failed = 0
         for previous in back.get("steps") {
            if _move(previous.get(3, back.get("action")), previous, stamp) != 0 { failed += 1 }
            else {
               for original in done {
                  if original[0]==previous[1] { original[2]=identity(previous[1]) }
               }
            }
         }
         if failed > 0 { return {"error":"Partial change. Inspect both folders before retrying."} }
         mut reason = "Cannot move this item"
         if code == -17 { reason = "Already exists" }
         elif code == -18 { reason = "Different filesystem" }
         elif code == -116 { reason = "Item changed. Check both locations" }
         elif code == -125 { reason = "Canceled" }
         return {"error":reason + "   " + path.basename(row[1])}
      }
      ;; Moving across mounts creates a fresh inode. History must validate
      ;; the new identity on redo and after an interrupted batch rollback.
      row[2]=identity(row[1])
      done = done.append(row)
   }
   batch
}

fn _worker(dict job) {
   def batch = job.get("batch")
   def work = batch.len > 0 ? batch : plan(job.get("action"), job.get("rows"), job.get("pairs"))
   job["result"] = run_batch(work, job.get("stop"))
   atom.atomic_store(job.get("done"), 1)
}

fn launch(str action, list rows, list pairs=[], dict batch={}) dict {
   def job = {"action":action, "rows":rows, "pairs":pairs, "batch":batch, "stop":atom.atomic_i64(), "done":atom.atomic_i64(), "result":{}}
   if job.get("stop") && job.get("done") {
      def handle = thread_spawn(_worker, job)
      if int(handle) > 0 { return {"job":job, "handle":handle} }
   }
   atom.atomic_free(job.get("stop"))
   atom.atomic_free(job.get("done"))
   return {}
}

fn close(dict state) {
   if state.len == 0 { return }
   def job = state.get("job")
   atom.atomic_store(job.get("stop"), 1)
   _ = thread_join(state.get("handle"))
   atom.atomic_free(job.get("stop"))
   atom.atomic_free(job.get("done"))
}

fn poll(dict state) dict {
   def job = state.get("job")
   if atom.atomic_load(job.get("done")) == 0 { return {} }
   close(state)
   job.get("result")
}

fn remember(dict s, dict batch, str direction="") {
   if batch.contains("error") { return }
   def target = direction == "undo" ? "redo" : "undo"
   if direction == "" { s["redo"] = [] }
   else {
      def old = s.get(direction)
      s[direction] = slice(old, 0, old.len - 1)
   }
   mut history = s.get(target, [])
   if history.len >= 32 { history = slice(history, 1, history.len) }
   s[target] = history.append(inverse(batch))
}

fn recall(dict s, str direction) dict {
   def history = s.get(direction, [])
   if history.len == 0 { return {} }
   history[history.len - 1]
}
