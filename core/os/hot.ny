;; Keywords: hot reload swap live code edit
;; Live code reload for programs `ny` runs (`ny file.ny`, AOT or JIT).
;;
;; Save a source file and the running program picks the change up: the
;; compiler rebuilds it in a child process (the program keeps running) and
;; the next `step()` links the new native code into this process. An AOT
;; program links it against its own symbol table, so the code that runs is
;; the same optimised native code a full build makes. Module state is
;; shared with the new code: every module variable, list, dict and handle
;; keeps its live value, and every function jumps to its new version. Frames already running finish in the old code.
;;
;;   use core.os.hot as hot
;;   hot.on_reload(fn() { rebuild_scene() })
;;   loop { hot.step() ... }
;;
;; Data files reload the same way in any build, AOT included: `watch(path)`
;; returns an id, and `changed(id)` is true once after each save. The engine
;; uses that for shaders and assets.
;;
;; Limits: module initialisers do not rerun, so a module value (a `def`
;; table, a constant) keeps its live value until a hook rebuilds it; a new
;; module variable refuses the swap until a restart. A binary started
;; without `ny` (no compiler to rebuild it) reports "off". The function that
;; calls `step()` is the frame boundary: nothing is inlined into it, so an
;; edit reaches everything it runs from the next frame on.
;; NYTRIX_HOT_OFF=1 turns swaps off; NYTRIX_HOT_TRACE=1 prints each step.
;; Off by default: `--hot` or `-hot` (before the source file or among the
;; program's own arguments) or NY_HOT=1 turns code swaps and file watches
;; on. Off, the program never polls, so no rebuild child starts and nothing
;; is watched; `--no-hot` forces that.
;; References:
;; - core.os
module core.os.hot(step, poll, request, status, active, disabled, on_reload, reloads, watch, changed, watch_all, any_changed)
use core
use core.common as cmn
use core.os.args as osargs

mut list _hooks=[]
mut list _hook_names=[]
mut int _reloads=0
mut int _off=0 ;; 0 unset, 1 off, -1 on

fn disabled() bool {
   "True unless asked for (`--hot`, `-hot` or NY_HOT=1); `--no-hot` forces it off.
   Off: no code swaps, no file watches."
   if _off==0 {
      mut bool on=cmn.env_truthy("NY_HOT")
      for a in osargs.args() {
         def str s=str(a)
         if s=="--hot" || s=="-hot" { on=true }
      }
      for a in osargs.args() { if str(a)=="--no-hot" { on=false } }
      _off=on ? -1 : 1
   }
   _off>0
}

fn poll() int {
   "One step without hooks: 0 idle, 1 swapped, 2 building, -1 failed."
   if disabled() { return 0 }
   int(__hot_poll())
}

fn status() str {
   "What the last build or swap did, `watching N files`, or `off`."
   if disabled() { return "off" }
   str(__hot_status())
}

fn active() bool {
   "True when this program can swap in new code."
   status()!="off"
}

fn request() bool {
   "Rebuild and swap now, without waiting for a file to change."
   if disabled() { return false }
   int(__hot_request())!=0
}

fn on_reload(any hook, str name="") {
   "Run `hook()` after each swap (rebuild what module initialisers made). A named hook replaces the one registered under that name before."
   if name.len>0 {
      mut int i=0
      while i<_hook_names.len {
         if _hook_names[i]==name {
            _hooks[i]=hook
            return
         }
         i+=1
      }
   }
   _hooks=_hooks.append(hook)
   _hook_names=_hook_names.append(name)
}

fn watch(str path) int {
   "Watch a file; returns an id for `changed`, or -1 when the path is not a string (or hot reload is disabled)."
   if disabled() { return -1 }
   int(__hot_watch(path))
}

fn changed(int id) bool {
   "True once after the watched file is saved (size or mtime moved). Cheap enough to ask every frame."
   id>=0 && int(__hot_changed(id))!=0
}

fn watch_all(list paths) list {
   "Watch every path; returns their ids."
   mut list ids=[]
   for p in paths { ids=ids.append(watch(str(p))) }
   ids
}

fn any_changed(list ids) bool {
   "True when any of the watched files changed since the last ask; clears them all."
   mut bool hit=false
   for id in ids { if changed(int(id)) { hit=true } }
   hit
}

fn reloads() int {
   "How many swaps this program has taken."
   _reloads
}

fn step() int {
   "Call once a frame: drive the build and swap, then run the hooks."
   def int r=poll()
   if r==1 {
      _reloads+=1
      for h in _hooks { h() }
   }
   r
}
