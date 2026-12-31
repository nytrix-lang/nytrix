;; Folder tabs and viewport geometry for the file browser.
module core.os.render.viewer.apps.files.browser.panes(create, current, open_tab, close_tab, close_others, reopen_tab, split_view, crumbs, visible_range, complete, finish_completion, refresh_folder, manager_layout)
use core
use core.math (min, max)
use core.os.path as path
use core.str as str
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.viewer.apps.files.browser.locations as loc

fn _pane(str dir, bool deferred) dict {
   {"tabs":[finder.create(dir, deferred)], "index":0}
}

fn create(str root, bool deferred=false) dict {
   {"panes":[_pane(root, deferred)], "deferred":deferred, "dual":false, "active":0, "pins":[]}
}

fn current(dict s, int side) dict {
   def p = s.get("panes")[side]
   p.get("tabs")[int(p.get("index"))]
}

fn open_tab(dict s, int side, str folder="") {
   def pane = s.get("panes")[side]
   def tabs = pane.get("tabs")
   def root = folder!="" ? folder : current(s, side).get("dir")
   def idx = tabs.len
   def tab = finder.create(root, s.get("deferred"))
   def previous=current(s,side)
   for field in ["view","hidden","descending","iconZoom","thumbnails"] { if previous.contains(field) { tab[field]=previous[field] } }
   tab["dirty"]=true
   s["serial"] = int(s.get("serial", 0)) + 1
   tab["serial"] = s.get("serial")
   pane["tabs"] = tabs.append(tab)
   pane["index"] = idx
}

fn refresh_folder(dict s, str here) {
   "Reflect a directory change in every other tab showing that directory."
   for pane in s.get("panes") {
      for tab in pane.get("tabs") {
         def req = tab.get("pending", {})
         if req.len > 0 {
            if req.get("folder") == here { req["running"] = false }
         } elif tab.get("dir") == here { _ = finder.refresh(tab) }
      }
   }
}

fn close_tab(dict s, int side) {
   def pane = s.get("panes")[side]
   def tabs = pane.get("tabs")
   if tabs.len < 2 { return }
   def idx = int(pane.get("index"))
   pane["closedTab"]=tabs[idx].get("dir")
   mut kept = []
   mut i = 0
   for tab in tabs {
      if i != idx { kept = kept.append(tab) }
      i += 1
   }
   pane["tabs"] = kept
   pane["index"] = min(idx, kept.len - 1)
}

fn close_others(dict s,int side) {
   def pane=s.get("panes")[side]
   def tab=current(s,side)
   pane["tabs"]=[tab]
   pane["index"]=0
}

fn reopen_tab(dict s,int side) {
   def pane=s.get("panes")[side]
   def folder=to_str(pane.get("closedTab",""))
   if folder=="" { return }
   pane["closedTab"]=""
   open_tab(s,side,folder)
}

fn split_view(dict s) {
   def panes = s.get("panes")
   if panes.len == 1 { s["panes"] = panes.append(_pane(current(s, 0).get("dir"), s.get("deferred"))) }
   s["dual"] = !s.get("dual")
   if !s.get("dual") { s["active"] = 0 }
}

fn manager_layout(f64 width,f64 scale,bool want_dual,bool want_preview,bool want_sidebar=true) dict {
   "Computes the actual displayed pane geometry without changing folder or tab state."
   def z=max(0.01,scale)
   def gap=3.0*z
   def dual=want_dual && width>=620.0*z
   ;; A narrow split keeps both folders alive but displays the active
   ;; pane. It never silently changes the user's split/preview preference.
   def peek=!want_dual && want_preview && width>=620.0*z
   ;; One shared lateral viewport. Even when the folder sections collapse,
   ;; keep the five workspace destinations reachable on a slim icon rail.
   def expanded=want_sidebar && width>=(dual || peek ? 920.0 : 600.0)*z
   def sidebar=min(max(0.0,width-1.0),(expanded ? 184.0 : 44.0)*z)
   def room=max(1.0,width-sidebar)
   def preview_w=peek ? min(420.0*z,max(246.0*z,float(int(room*0.32)))) : 0.0
   def pane_w=dual ? max(1.0,float(int((room-gap)*0.5))) :
   max(1.0,room-(peek ? preview_w+gap : 0.0))
   {"dual":dual,"peek":peek,"sidebar":sidebar,"expanded":expanded,"gap":gap,"pane_w":pane_w,
      "second_x":sidebar+pane_w+gap,"preview_w":preview_w}
}

fn crumbs(str dir) list {
   mut at = path.normalize(dir)
   mut parents = []
   while true {
      parents = parents.append([path.basename(at), at])
      def parent = path.dirname(at)
      if parent == at { break }
      at = parent
   }
   mut result = []
   mut i = parents.len
   while i > 0 { i -= 1 result = result.append(parents[i]) }
   result
}

fn complete(dict tab, str address) str {
   def parsed=loc.parse(address)
   if parsed.get("kind","")!="path" || str.startswith(address,"file:") { return address }
   def full = finder.resolve(tab, address)
   def base = str.endswith(address, path.sep()) ? full : path.dirname(full)
   def prefix = base == full ? "" : path.basename(full)
   if tab.get("deferred", false) {
      tab["completion"] = {"folder":base, "address":address, "prefix":prefix}
      return address
   }
   return finish_completion(address, base, prefix, finder.scan_folder(base))
}

fn finish_completion(str address, str base, str prefix, list groups) str {
   mut candidate = ""
   mut exact = false
   for row in groups.get(0, []) {
      def name = row[0]
      if !str.startswith(name, prefix) { continue }
      if candidate == "" { candidate = name exact = true }
      else {
         while candidate.len > prefix.len && !str.startswith(name, candidate) {
            exact = false
            candidate = str.utf8_slice(candidate, 0, -1)
         }
         if candidate == prefix { return address }
      }
   }
   if candidate == "" { return address }
   def dest = path.join(base, candidate)
   exact ? dest + path.sep() : dest
}

fn visible_range(int count, int columns, f64 step, f64 scroll, f64 height) list {
   "Half-open item interval, including partially visible first and last rows."
   if count <= 0 || step <= 0.0 || height <= 0.0 || columns <= 0 { return [0, 0] }
   def offset = max(0.0, scroll)
   def start = int(offset / step)
   def bottom = offset + height
   def end = int(bottom / step)
   def stop = float(end) * step < bottom ? end + 1 : end
   [min(count, start * columns), min(count, stop * columns)]
}
