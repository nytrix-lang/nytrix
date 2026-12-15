;; Lazy folder branches. Expanding one directory never changes the active tab.
module core.os.ui.render.viewer.files.tree(create, reset, toggle, invalidate, rows)
use core
use core.os.path as path
use core.os.fs as fs
use core.str as str

fn create(str root, bool deferred=false) dict {
   def s = {"root":root, "deferred":deferred, "waiting":{}, "open":{}, "children":{}, "dirty":true}
   s.get("open")[root] = true
   s
}

fn reset(dict s, str root) {
   s["root"] = root
   s["children"] = {}
   s["waiting"] = {}
   s["open"] = {}
   s.get("open")[root] = true
   s["dirty"] = true
}

fn toggle(dict s, str dir) {
   def expanded = s.get("open")
   expanded[dir] = !expanded.get(dir, false)
   if !expanded.get(dir) { s["waiting"] = s.get("waiting").delete(dir) }
   s["dirty"] = true
}

fn invalidate(dict s, str dir) {
   s["children"] = s.get("children").delete(dir)
   s["waiting"] = s.get("waiting").delete(dir)
   s["dirty"] = true
}

fn _branch(dict s, str dir, int depth, bool hidden, list result) list {
   def expanded = s.get("open").get(dir, false)
   mut out = result.append([dir, path.basename(dir), depth, expanded])
   if !expanded { return out }
   def cache = s.get("children")
   if !cache.contains(dir) {
      if s.get("deferred") {
         def pending = s.get("waiting")
         if !pending.contains(dir) { pending[dir] = {"folder":dir} }
         return out
      }
      mut folders = []
      for name in sort(fs.list_dir(dir)) {
         def full = path.join(dir, name)
         if fs.is_dir(full) { folders = folders.append(full) }
      }
      cache[dir] = folders
   }
   for child in cache.get(dir, []) {
      if !hidden && str.startswith(path.basename(child), ".") { continue }
      out = _branch(s, child, depth + 1, hidden, out)
   }
   out
}

fn rows(dict s, bool hidden) list {
   if s.get("dirty") || hidden != s.get("hidden", false) {
      s["rows"] = _branch(s, s.get("root"), 0, hidden, [])
      s["dirty"] = false
      s["hidden"] = hidden
   }
   s.get("rows")
}
