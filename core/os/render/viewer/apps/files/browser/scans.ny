;; One worker per browser, with pending reads owned by tabs and expanded branches.
;; Replacing a request discards its ticket. Workers never touch live UI objects.
module core.os.render.viewer.apps.files.browser.scans(poll, close)
use core
use core.os (thread_spawn, thread_join)
use core.os.atomic as atom
use core.os.render.viewer.apps.files.browser.finder as finder
use core.os.render.viewer.apps.files.browser.panes as panes
use core.os.render.viewer.apps.files.browser.locations as loc

fn _worker(dict job) {
   def requested=to_str(job.get("folder"))
   def remote=loc.parse(requested).get("kind","")=="remote"
   def folder=remote ? loc.remote_folder(requested) : requested
   job["resolved"]=folder
   def groups = folder!="" ? finder.scan_folder(folder) : []
   mut children = []
   for row in groups.get(0, []) { children = children.append(row[1]) }
   job["groups"] = groups
   job["defaultRows"] = finder.visible({"groups":groups}, "", false, false, false)
   job["children"] = children
   atom.atomic_store(job.get("done"), 1)
}

fn _next(dict s) str {
   for pane in s.get("panes") {
      for tab in pane.get("tabs") {
         def req = tab.get("pending", {})
         if req.len > 0 { return req.get("folder") }
         def edit = tab.get("completion", {})
         if edit.len > 0 { return edit.get("folder") }
      }
   }
   for branch in dict_values(s.get("tree").get("waiting")) { return branch.get("folder") }
   ""
}

fn _dispatch(dict s, dict job, bool ready) {
   ;; Only requests enrolled before launch can consume this snapshot.
   def dir = job.get("folder")
   for pane in s.get("panes") {
      for tab in pane.get("tabs") {
         def req = tab.get("pending", {})
         if req.get("folder", "") == dir {
            if !ready { req["running"] = true }
            elif req.get("running", false) {
               def resolved=to_str(job.get("resolved",dir))
               if resolved=="" {
                  tab["pending"]={}
                  tab["message"]="Cannot access network folder. Check the URI, GVfs mount and desktop authentication."
               } elif finder.accept_folder(tab, resolved, job.get("groups"), req.get("position")) {
                  tab["defaultRows"] = job.get("defaultRows")
               }
            }
         }
         def edit = tab.get("completion", {})
         if edit.get("folder", "") == dir {
            if !ready { edit["running"] = true }
            elif edit.get("running", false) {
               if tab.get("editing", "") == "location" && tab.get("draft") == edit.get("address") {
                  tab["draft"] = panes.finish_completion(edit.get("address"), dir, edit.get("prefix"), job.get("groups"))
                  tab["focus"] = "draft"
               }
               tab["completion"] = {}
            }
         }
      }
   }
   def tree = s.get("tree")
   def waiting = tree.get("waiting")
   if waiting.contains(dir) {
      def branch = waiting.get(dir)
      if !ready { branch["running"] = true }
      elif branch.get("running", false) {
         tree.get("children")[dir] = job.get("children")
         tree["waiting"] = waiting.delete(dir)
         tree["dirty"] = true
      }
   }
}

fn close(dict s) {
   if s.get("scanThread", 0) {
      _ = thread_join(s.get("scanThread"))
      atom.atomic_free(s.get("scanJob").get("done"))
      s["scanThread"] = 0
      s["scanJob"] = {}
   }
}

fn poll(dict s) {
   if s.get("scanThread", 0) {
      def active = s.get("scanJob")
      if atom.atomic_load(active.get("done")) == 0 { return }
      close(s)
      _dispatch(s, active, true)
   }
   def folder = _next(s)
   if folder == "" { return }
   def job = {"folder":folder, "done":atom.atomic_i64(), "groups":[], "children":[]}
   _dispatch(s, job, false)
   if job.get("done") {
      def handle = thread_spawn(_worker, job)
      if int(handle) > 0 {
         s["scanJob"] = job
         s["scanThread"] = handle
         return
      }
      atom.atomic_free(job.get("done"))
   }
   _dispatch(s, job, true)
}
