;; A frozen list of file operations with one running worker and a conflict pause.
module core.os.render.viewer.apps.files.ops.transfers(incoming, batch, archive, can_replace, release_batch, advance, resolve_conflict, stop, shutdown, progress)
use core
use core.os.path as path
use core.os.fs as fs
use core.str as str
use core.dict (dict_clear)
use core.os.render.viewer.apps.files.ops as ops
use core.os.render.viewer.apps.files.ops.staging as stage
use core.os.render.viewer.apps.files.ops.changes as edits

fn incoming(any paths) list {
   "Validate the entire native selection before starting a transfer or preview."
   if !is_list(paths) { return [] }
   mut rows=[]
   mut seen=dict(16)
   for entry in paths {
      if !is_str(entry) || !path.is_abs(entry) || str.str_contains(entry,"://") { return [] }
      def p=path.normalize(entry)
      if path.dirname(p)==p { return [] }
      if seen.contains(p) { continue }
      def folder=fs.is_dir(p)
      if !folder && !fs.is_file(p) { return [] }
      seen[p]=true
      def name=path.basename(p)
      rows=rows.append([name,p,str.lower(name),folder])
   }
   rows
}

fn batch(list rows, str folder, bool move, any slot=nil, bool link=false, str action="") dict {
   if move && link { return {} }
   if rows.len == 0 || !ops.supported() || !path.is_abs(folder) { return {} }
   mut paths = []
   mut folders = []
   for row in rows {
      if !path.is_abs(row[1]) { return {} }
      def same=path.dirname(row[1])==folder
      if action!="" && !same { return {} }
      if action=="" && same && (move || link) { return {} }
      paths = paths.append(row[1])
      folders = folders.append(row[3])
   }
   def dict q = is_dict(slot) ? slot : dict(32)
   if q.len != 0 { return {} }
   q["paths"] = paths
   q["steps"] = []
   q["reversible"] = true
   q["folders"] = folders
   q["action"] = action
   q["count"] = action == "" ? paths.len : 1
   q["folder"] = folder
   q["move"] = move
   q["link"] = link
   q["index"] = 0
   q["completed"] = 0
   q["skipped"] = 0
   q["number"] = 0
   q["name"] = ""
   q["replace"] = false
   q["cancel"] = false
   q["policy"] = ""
   q["worker"] = {}
   q["state"] = "running"
   q["error"] = 0
   q
}

fn archive(list rows, bool unpack, any slot=nil) dict {
   if rows.len == 0 || !stage.archive_tool() { return {} }
   if unpack && (rows.len != 1 || rows[0][3]) { return {} }
   batch(rows, path.dirname(rows[0][1]), false, slot, false, unpack ? "extract" : "compress")
}

fn can_replace(dict q) bool {
   !q.get("link") && q.get("action") == "" && !q.get("folders")[int(q.get("index"))]
}

fn release_batch(dict q) {
   ;; The Manager owns one queue for its lifetime. Only recycle it after joining.
   if q.get("state") == "running" || q.get("state") == "conflict" { return }
   if q.get("worker", {}).len == 0 { _ = dict_clear(q) }
}

fn _next(dict q, bool skipped) {
   def field = skipped ? "skipped" : "completed"
   q[field] = int(q.get(field)) + 1
   q["index"] = int(q.get("index")) + 1
   q["number"] = 0
   q["replace"] = false
   q["state"] = q.get("index") >= q.get("count") ? "done" : "running"
}

fn resolve_conflict(dict q, str policy, bool remaining=false) {
   if q.get("state") != "conflict" { return }
   if policy != "keep" && policy != "skip" && policy != "replace" { return }
   if policy == "replace" && !can_replace(q) { return }
   if remaining { q["policy"] = policy }
   if policy == "skip" { _next(q, true) return }
   if policy == "keep" { q["number"] = int(q.get("number")) + 1 }
   q["replace"] = policy == "replace"
   q["state"] = "running"
}

fn stop(dict q) {
   if q.get("state") != "running" && q.get("state") != "conflict" { return }
   q["cancel"] = true
   if q.get("worker").len > 0 { ops.cancel(q.get("worker")) }
   else { q["state"] = "canceled" }
}

fn shutdown(dict q) {
   if q.len == 0 { return }
   stop(q)
   ops.close(q.get("worker"))
}

fn progress(dict q) f64 {
   def count = int(q.get("count", 0))
   if count <= 0 { return 0.0 }
   def worker = q.get("worker")
   def size = int(worker.get("total", 0))
   mut fraction = 0.0
   if size > 0 { fraction = float(worker.get("done", 0)) / float(size) }
   (float(q.get("index")) + fraction) / float(count)
}

fn advance(dict q) str {
   if q.get("state") != "running" { return q.get("state", "") }
   if q.get("worker").len == 0 {
      def src = q.get("paths")[int(q.get("index"))]
      def action = q.get("action")
      mut name = path.basename(src)
      if action != "" {
         def target = stage.archive_target(q.get("paths"), action == "extract")
         if target == "" { q["state"] = "failed" q["error"] = -22 return "failed" }
         name = path.basename(target)
      }
      if action=="" && !q.get("move") && !q.get("link") && path.dirname(src)==q.get("folder") && int(q.get("number",0))==0 { q["number"]=1 }
      if q.get("number") > 0 {
         def parts = q.get("folders")[int(q.get("index"))] && action == "" ? [name, ""] : path.splitext(name)
         name = parts[0] + " (" + to_str(q.get("number")) + ")" + parts[1]
      }
      def dest = path.join(q.get("folder"), name)
      q["name"] = name
      q["worker"] = ops.start(src, dest, q.get("move"), q.get("replace"), q.get("link"), action, q.get("paths"), edits.protect)
      if q.get("worker").len == 0 { q["state"] = "failed" q["error"] = -1 }
      return q.get("state")
   }
   def result = ops.poll(q.get("worker"))
   if result == 1 { return "running" }
   if result == 0 {
      def job = q.get("worker").get("job")
      def dest = job.get("dest")
      def id = edits.identity(dest)
      if job.contains("backup") {
         def old = job.get("backup").get("steps")[0]
         q["steps"] = q.get("steps").append([old[0], old[1], old[2], "trash"])
      }
      if id == "" { q["reversible"] = false }
      else { q["steps"] = q.get("steps").append([job.get("src"), dest, id]) }
      _next(q, false)
   }
   q["worker"] = {}
   if q.get("cancel", false) && q.get("state") != "done" { q["state"] = "canceled" }
   elif result == -17 {
      q["state"] = "conflict"
      if q.get("number") > 0 { resolve_conflict(q, "keep") }
      elif q.get("policy") != "" { resolve_conflict(q, q.get("policy")) }
   } elif result != 0 {
      q["state"] = "failed"
      q["error"] = result
   }
   q.get("state")
}
