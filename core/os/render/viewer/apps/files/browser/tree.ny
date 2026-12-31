;; Lazy folder branches. Expanding one directory never changes the active tab.
module core.os.render.viewer.apps.files.browser.tree(create, reset, follow, toggle, invalidate, rows)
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
   s["current"] = ""
   s["reveal"] = ""
   s["children"] = {}
   s["waiting"] = {}
   s["open"] = {}
   s.get("open")[root] = true
   s["dirty"] = true
}

fn follow(dict s, str folder) {
   "Reveal the active folder on navigation. Keep manual expansions and collapses until the location changes."
   if folder=="" || !path.is_abs(folder) || folder==to_str(s.get("current","")) { return }
   def root=to_str(s.get("root",""))
   mut at=folder
   mut ancestors=[]
   while at!=root {
      def parent=path.dirname(at)
      if parent==at { break }
      ancestors=ancestors.append(parent)
      at=parent
   }
   if at!=root {
      ;; Rebase only when leaving the current tree. Going to a parent
      ;; uses the breadcrumb's existing navigation, not a second toolbar.
      reset(s,folder)
   } else {
      def expanded=s.get("open")
      for parent in ancestors { expanded[parent]=true }
   }
   s["current"]=folder
   s["reveal"]=folder
   s["dirty"]=true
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
   def name=path.basename(dir)
   mut out = result.append([dir, name=="" ? dir : name, depth, expanded])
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
      if !hidden && str.startswith(path.basename(child), ".") {
         def current=to_str(s.get("current",""))
         if current!=child && !str.startswith(current,child+path.sep()) { continue }
      }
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
