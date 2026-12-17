;; Reversible Manager edits. Record identities as well as paths, and never
;; overwrite an entry that appeared after the user reviewed a batch.
module core.os.ui.render.viewer.files.changes(protect, interrupted, recover, identity, compact_name, pattern, names, trash_dir, ensure_trash, plan, run_batch, inverse, launch, poll, close, remember, recall)
use core
use core.str as str
use core.encoding as encoding
use core.os (uid, file_remove, thread_spawn, thread_join)
use core.os.path as path
use core.os.fs as fs
use core.os.sys as sys
use core.os.atomic as atom
use core.os.subprocess (run_capture)
use core.os.ui.render.viewer.files.ops as ops
use core.os.ui.render.viewer.files.staging as stage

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

fn pattern(str spec, str name, bool directory, int number) str {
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
   if mode == 0 { return pattern(spec, row[0], row[3], number) }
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
   _replace(rx, spans, base, opts.get("replacement", "")) + ext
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
   for row in rows {
      def name = _transform(row, pairs.len + 1, spec, opts, rx, spans)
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

fn trash_dir() str { path.join(path.data_dir(), "Trash/files") }

fn _private(str dir, ptr buf) bool {
   mut mkdirat = 258
   #aarch64 { mkdirat = 34 } #endif
   if _stat(dir, buf) == -2 { _ = sys.syscall(mkdirat, -100, dir, 448) }
   if _stat(dir, buf) != 0 { return false }
   (load16(buf, 28) & 61440) == 16384 && load32(buf, 20) == uid() && (load16(buf, 28) & 18) == 0
}

fn ensure_trash() bool {
   if !ops.supported() { return false }
   def data = path.data_dir()
   if !path.is_abs(data) || data == "/" { return false }
   if !fs.is_dir(data) {
      if !fs.is_dir(path.dirname(data)) { _ = fs.make_dir(path.dirname(data)) }
      if !fs.is_dir(data) { _ = fs.make_dir(data) }
   }
   def root = path.dirname(trash_dir())
   def ptr buf = malloc(256)
   if !buf { return false }
   defer { free(buf) }
   _private(root, buf) && _private(path.join(root, "info"), buf) && _private(trash_dir(), buf)
}

fn _info(str file) str {
   path.join(path.dirname(trash_dir()), "info/" + path.basename(file) + ".trashinfo")
}

fn _original(str file) str {
   def int fd = __open_raw(_info(file), stage.read_flags(), 0)
   if fd < 0 { return "" }
   defer { sys.sys_close_quiet(fd) }
   def ptr buf = bytes_new_raw(16386)
   if !buf { return "" }
   def int n = __read_fd_raw(fd, buf, 16385)
   if n <= 0 || n > 16384 { return "" }
   def data = init_str(buf, n)
   if !str.startswith(data, "[Trash Info]\n") { return "" }
   for line in str.split(data, "\n") {
      if !str.startswith(line, "Path=") { continue }
      def value = str._substr(line, 5, line.len)
      if !encoding.percent_is_valid(value) || str.str_contains(value, "%00") { return "" }
      def dest = encoding.percent_decode(value)
      if !path.is_abs(dest) || path.normalize(dest) != dest || dest == "/" || !str.utf8_valid(dest) { return "" }
      return dest
   }
   return ""
}

fn _reserve(str src, str dest, str stamp) bool {
   def file = _info(dest)
   def encoded = str.str_replace(encoding.percent_encode(src), "%2F", "/")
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
   if action != "rename" && !ensure_trash() { return {"error":"Cannot open the desktop Trash."} }
   def root = path.dirname(trash_dir())
   mut steps = []
   mut used = {}
   mut i = 0
   for row in rows {
      def src = row[1]
      if !path.is_abs(src) || src == "/" || path.normalize(src) != src { return {"error":"Invalid source path."} }
      def inside = src == root || str.startswith(src, root + "/")
      mut dest = ""
      if action == "restore" {
         if path.dirname(src) != trash_dir() { return {"error":"Select an item in Trash."} }
         dest = _original(src)
         if dest == "" || str.startswith(dest, root + "/") { return {"error":"Missing or invalid restore location."} }
      } elif inside || str.startswith(root, src + "/") {
         return {"error":"Cannot edit Trash or a parent folder here."}
      } elif action == "trash" {
         mut leaf = path.basename(src)
         if leaf.len > 220 { leaf = "Item" }
         dest = path.join(trash_dir(), leaf)
         mut suffix = 0
         while used.contains(dest) || identity(dest) != "" || identity(_info(dest)) != "" {
            suffix += 1
            if suffix > 10000 { return {"error":"Cannot reserve a name in Trash."} }
            dest = path.join(trash_dir(), leaf + "." + to_str(suffix))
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
   if identity(src) != row[2] { return -116 }
   if action == "trash" && !_reserve(src, dest, stamp) { return -17 }
   if action == "restore" && _original(src) != dest { return -116 }
   def code = ops.relocate(src, dest, stop)
   ;; A cross-device retirement can fail after publication. Keep the
   ;; restore record for that copy even if the source also survives.
   if action == "trash" && code != 0 && (code!= -116 || identity(dest)=="") { _ = file_remove(_info(dest)) }
   if action == "restore" && code == 0 { _ = file_remove(_info(src)) }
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
      if !ensure_trash() { return {"error":"Trash unavailable."} }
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
