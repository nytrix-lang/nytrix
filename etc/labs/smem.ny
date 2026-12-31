#!/usr/bin/env ny
;; Keywords: ui memory scanner process proc hex viewer tool
;; smem: process memory scanner and visualizer for Linux /proc
;; The scanner is core.os.memscan; this file is the UI.
;;
;;   ny etc/labs/smem.ny [pid]
;;   ny etc/labs/smem.ny -- --pick   (open the authorized process picker)
;;   ny etc/labs/smem.ny -- --launch /absolute/path/to/program [args...]
;;   ny etc/labs/smem.ny <command> ...   (headless, no window)
;;
;; Commands (candidate files hold one "0xADDR TYPE VALUE" line per result):
;;   regions <pid> [--writable] [--shared]      list the scannable mappings
;;   scan <pid> <value> [--type T] [--region NAME] [--writable] [--shared] [--out FILE]
;;   next <pid> <value|changed|unchanged|increased|decreased> --in FILE [--out FILE]
;;   list FILE                                   print a candidate file
;;   read <pid> <addr> [--type T]                print one value
;;   write <pid> <addr> <value> [--type T]       write one value
;;   freeze <pid> <addr> <value> [--type T] [--every MS] [--for MS]
;;   shell [pid]   (or -i) interactive scanmem-style prompt; `help` lists its commands
;; T is a type name (Int32 by default for read/write/freeze, Auto for scan).
;;
;; Attachments use existing OS debugging permissions. Read-only attachments
;; permit inspection but not edits or locks.
;; The graphical app asks once before opening a local debugging session.
;; With no target, it opens its own bounded scratch workspace immediately.
;; It never requests elevated privileges; choose a target that permits debugging.
;; --launch owns one noninteractive child for the lifetime of the debug session.
;; It uses normal user permissions, not elevation. Detaching stops that child.
;;
;; Keys (letters only while no text field has focus):
;;   S toggle the scan bar          R toggle the region panel
;;   F1 attach / detach             F2 scan (first or next)
;;   F3 previous scan               F4 reset the scan
;;   F5 focus the address typed in the value field
;;   F7 lock / unlock the results at the value
;;   F8 / F9 / F10 scan Changed / Increased / Decreased
;;   F11 / F12 zoom out / in
;;   W writable mappings only       H shared mappings only (memfd, shm)
;;   Ctrl+S save the results to $XDG_CACHE_HOME/smem/<pid>.txt
;;   Ctrl+= / Ctrl+- / Ctrl+0 make the whole UI larger / smaller / default
;; The UI follows the window's content scale (HiDPI); NY_UI_SCALE sets an
;; extra factor at start.
;; Right-click an address row or a byte to copy its address; hover for the
;; decoded value.

use core
use core.common as common
use core.str as str
use core.math (max, min, clamp, floor, ceil)
use core.os (file_read, file_write, ticks, msleep, cache_dir, path_join, is_dir, run_capture, pid)
use core.os.args as args
use core.os.memscan as ms
use core.os.memscanfork as session
use core.os.proc as proc
use core.os.fs as fs
use core.os.sys as sys
use core.os.render.window as window
use core.os.render.window.consts as keyc
use core.os.render as gfx
use core.os.render.backend.vk as vk
use core.os.render.viewer.interface.toolkit.gui as gui
use core.os.render.viewer.interface.toolkit.icons as icons
use core.os.render.viewer.graphics.assets.viewer as assets
use core.os.render.viewer.base.host.runtime as runtime
use core.os.render.viewer.base.diagnostics.dump (auto_dump_delay_frames, auto_dump_pre_frame, auto_dump_post_frame)

def TYPES = ["Auto", "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32", "UInt64",
   "Float32", "Float64", "Pointer", "Size", "Bool"]

;; ---- state ------------------------------------------------------------------
;; Scalars live in typed globals; lists and dicts only hold strings and lists.

mut any _win = 0
mut any _groups = []
mut str _status = ""
mut str _error = ""
mut f64 _zoom = 1.0
mut str _scan_value = "0"
mut int _mode_idx = 0
mut int _type_idx = 0
mut str _selected_region = ""
mut str _pid_query = ""
mut any _pid_items = []
mut int _pid_selected = 0
mut str _proc_name = ""
mut bool _managed = false
mut bool _session_ready = false
mut bool _session_cancelled = false
mut bool _allow_edits = false
;; A dedicated, fixed-size allocation, never the application's entire heap.
def int SCRATCH_BYTES = 256
def int SCRATCH_TEXT_A = 64
def int SCRATCH_TEXT_B = 112
def int SCRATCH_TEXT_CAP = 32
;; Section metadata describes the actual owned allocation. The unlabelled gaps
;; are still visible in the whole-block hex view, not separate allocations.
def list SCRATCH_NAMES = ["All bytes","Counter A","Counter B","Float32","Boolean","Text A","Text B","Spare bytes"]
def list SCRATCH_STARTS = [0,0,16,32,48,SCRATCH_TEXT_A,SCRATCH_TEXT_B,144]
def list SCRATCH_SIZES = [SCRATCH_BYTES,4,4,4,1,SCRATCH_TEXT_CAP,SCRATCH_TEXT_CAP,112]
;; Decoder indices: 0 = bytes/text, otherwise the scanner's type index + 1.
def list SCRATCH_DECODERS = ["Bytes / text","Int8","Int16","Int32","Int64","UInt8","UInt16","UInt32","UInt64","Float32","Float64","Pointer","Size","Bool"]
def list SCRATCH_DEFAULTS = [5,3,3,9,13,0,0,5]
def list SCRATCH_ICONS = ["mem","counter","counter","waveform","check","str","str","box"]
mut ptr _scratch_mem = 0
mut bool _scratch_active = false
mut str _scratch_query = "hello"
mut str _scratch_searched = ""
mut list _scratch_matches = []
mut bool _scratch_text_scanned = false
mut int _scratch_view = 0
mut int _scratch_return_workspace = 0
mut int _scratch_memory_mode = 0
mut int _scratch_section = 0
mut int _scratch_offset = 0
mut int _scratch_decoder = 5
mut int _scratch_scope = 0
mut int _scratch_text_scope = 0
mut int _scratch_result_page = 0
mut int _scratch_edit_offset = -1
mut int _scratch_edit_before = -1
mut str _scratch_edit_text = ""
mut bool _scratch_edits_enabled = true
;; Watch only named sample fields. Keep baseline bytes in a separate owned
;; buffer, independent of temporary formatting strings and scan history.
mut ptr _scratch_baseline = 0
mut int _scratch_watch_mask = 0
mut bool _scratch_watch_view = false
mut bool _scratch_watch_changed_only = false
mut list _scratch_scan_steps = []
mut str _scratch_scroll_context = ""
mut bool _show_scan = true
mut bool _show_regions = true
mut bool _only_writable = false
mut bool _only_shared = false
mut int _focus_addr = -1
mut int _focus_pending = 0
mut any _expanded = nil
;; UI scale: the window's content scale times the user's factor. Every
;; size below goes through px(), and the fonts are reloaded at the scaled
;; size when it changes.
mut f64 _ui = 1.0
mut f64 _ui_user = 1.0
mut f64 _font_scale = 0.0
mut int _font = 0
mut int _font_small = 0

fn px(f64 v) f64 { float(floor(v * _ui + 0.5)) }

fn update_scale() any {
   def list cs = window.get_window_content_scale(_win)
   def f64 content = max(1.0, float(cs.get(0, 1.0)))
   def f64 target = float(clamp(content * _ui_user, 0.75, 3.0))
   if target != _font_scale {
      def list pair = runtime.studio_fonts(assets.UI_FONT_CANDIDATES, target)
      if pair.len == 2 {
         def list old = [_font, _font_small]
         _font = int(pair[0])
         _font_small = int(pair[1])
         _ui = target
         _font_scale = target
         gui.set_scale(_ui)
         gui.set_fonts(_font, _font, _font_small)
         _=runtime.retire_fonts(old, pair)
      }
   }
   0
}

;; Clicks of this frame, from the window event queue.
mut bool _lclick = false
mut bool _rclick = false

fn _set_error(str e) any {
   _error = e
   0
}

fn _comm(int p) str {
   ;; procfs metadata often reports a file size of zero. Use the shared
   ;; bounded proc reader instead of the regular filesystem reader.
   str.strip(proc.read("/proc/" + to_str(p) + "/comm", 4096))
}

fn refresh_pids() any {
   if !_session_ready { return 0 }
   mut items = []
   def entries = fs.list_dir_checked("/proc")
   if !is_list(entries) {
      _pid_items = [] _pid_selected = 0
      _set_error("Cannot open /proc. Process listing is unavailable.")
      return 0
   }
   mut int i = 0
   while i < entries.len {
      def str name = to_str(entries.get(i, ""))
      i += 1
      if name.len == 0 || name.len > 10 { continue }
      mut bool digits = true
      mut int j = 0
      while j < name.len {
         def int c = load8(name, j)
         if c < 48 || c > 57 { digits = false }
         j += 1
      }
      if !digits { continue }
      def str comm = _comm(_parse_pid(name))
      if comm.len > 0 { items = items.append(name + "  " + comm) }
   }
   _pid_items = sorted(items)
   _pid_selected = 0
   _set_error("")
   _status = to_str(_pid_items.len) + " visible processes · choose an authorized target"
   if _pid_items.len == 0 { _set_error("No readable process names in /proc.") }
   0
}

fn _parse_pid(str s) int {
   def str t = str.strip(s)
   if t.len == 0 || t.len > 10 { return 0 }
   mut int v = 0
   mut int i = 0
   while i < t.len {
      def int c = load8(t, i)
      if c < 48 || c > 57 { return 0 }
      v = v * 10 + (c - 48)
      if v > 2147483647 { return 0 }
      i += 1
   }
   v
}

fn _scratch_put_text(int off,str value) bool {
   if !_scratch_mem || (off!=SCRATCH_TEXT_A && off!=SCRATCH_TEXT_B) || value.len>=SCRATCH_TEXT_CAP { return false }
   for i in range(value.len) { if load8(value,i)==0 { return false } }
   for i in range(SCRATCH_TEXT_CAP) { store8(_scratch_mem,i<value.len ? load8(value,i) : 0,off+i) }
   true
}

fn _scratch_text(int off,ptr data=0) str {
   if !data { data=_scratch_mem }
   if !data || (off!=SCRATCH_TEXT_A && off!=SCRATCH_TEXT_B) { return "" }
   mut int n=0
   while n<SCRATCH_TEXT_CAP && load8(data,off+n)!=0 { n+=1 }
   if n==0 { return "" }
   def ptr out=bytes_new_raw(n+1)
   if !out { return "" }
   for i in range(n) { store8(out,load8(data,off+i),i) }
   store8(out,0,n)
   init_str(out,n)
}

fn _scratch_reset_values() {
   if !_scratch_mem { return }
   _=memset(_scratch_mem,0,SCRATCH_BYTES)
   store32(_scratch_mem,100,0)
   store32(_scratch_mem,100,16)
   store32_f32(_scratch_mem,3.5,32)
   store8(_scratch_mem,1,48)
   _=_scratch_put_text(SCRATCH_TEXT_A,"hello")
   _=_scratch_put_text(SCRATCH_TEXT_B,"hello")
}

fn _scratch_groups() list {
   def int base=int(_scratch_mem)
   def dict group={}
   group["name"]="[Scratch]"
   group["enabled"]=true
   group["regions"]=[[base,base+SCRATCH_BYTES,"rw-p"]]
   [group]
}

fn _scratch_start(int section) int { int(SCRATCH_STARTS.get(section,0)) }
fn _scratch_size(int section) int { int(SCRATCH_SIZES.get(section,SCRATCH_BYTES)) }
fn _scratch_name(int section) str { to_str(SCRATCH_NAMES.get(section,"All bytes")) }
fn _scratch_end(int section) int { _scratch_start(section)+_scratch_size(section) }

;; This is a local workspace preference, not an OS permission request.
fn _scratch_editable() bool {
   _scratch_edits_enabled && _scratch_active && _scratch_mem!=0 && ms.attached() && ms.pid()==pid()
}

fn _scratch_cancel_draft() {
   _scratch_edit_offset=-1
   _scratch_edit_before=-1
   _scratch_edit_text=""
}

fn _scratch_pending() bool {
   _scratch_edit_offset>=0 && _scratch_parse_hex_byte(_scratch_edit_text)!=_scratch_edit_before
}

fn _scratch_toggle_edits() {
   if !_scratch_active { return }
   def bool pending=_scratch_pending()
   _scratch_edits_enabled=!_scratch_edits_enabled
   _scratch_cancel_draft()
   gui.clear_focus()
   _set_error("")
   _status=_scratch_edits_enabled ? "Scratch edits enabled" : (pending ? "Read-only scratch; draft discarded" : "Scratch is read-only")
}

fn _scratch_restore_samples() {
   if !_scratch_editable() { return }
   _scratch_reset_values()
   _scratch_cancel_draft()
   gui.clear_focus()
   _set_error("")
   _status="Sample values restored; scan history retained"
}

fn _scratch_watch_valid(int section) bool {
   _scratch_active && _scratch_mem!=0 && _scratch_baseline!=0 && ms.attached() && ms.pid()==pid() && section>=1 && section<=6
}

fn _scratch_watch_has(int section) bool {
   _scratch_watch_valid(section) && (_scratch_watch_mask & (1<<section))!=0
}

fn _scratch_watch_count() int {
   mut int count=0
   for section in range(1,7) { if _scratch_watch_has(section) { count+=1 } }
   count
}

fn _scratch_watch_snapshot(int section) {
   if !_scratch_watch_valid(section) { return }
   for i in range(_scratch_start(section),_scratch_end(section)) {
      store8(_scratch_baseline,load8(_scratch_mem,i,SCRATCH_BYTES),i)
   }
}

fn _scratch_watch_add(int section) {
   if !_scratch_watch_valid(section) || _scratch_watch_has(section) { return }
   _scratch_watch_snapshot(section)
   _scratch_watch_mask=_scratch_watch_mask | (1<<section)
}

fn _scratch_watch_remove(int section) {
   if _scratch_watch_has(section) { _scratch_watch_mask=_scratch_watch_mask & ~(1<<section) }
}

fn _scratch_watch_capture() {
   for section in range(1,7) { if _scratch_watch_has(section) { _scratch_watch_snapshot(section) } }
}

fn _scratch_watch_changed(int section) bool {
   if !_scratch_watch_has(section) { return false }
   for i in range(_scratch_start(section),_scratch_end(section)) {
      if load8(_scratch_mem,i,SCRATCH_BYTES)!=load8(_scratch_baseline,i,SCRATCH_BYTES) { return true }
   }
   false
}

fn _scratch_watch_changes() int {
   mut int count=0
   for section in range(1,7) { if _scratch_watch_changed(section) { count+=1 } }
   count
}

fn _scratch_scan_trim(int depth) {
   mut list next=[]
   def int count=int(min(depth,_scratch_scan_steps.len))
   for i in range(count) { next=next.append(_scratch_scan_steps[i]) }
   _scratch_scan_steps=next
}

fn _scratch_select_section(int section) {
   _scratch_section=int(max(0,min(SCRATCH_NAMES.len-1,section)))
   _scratch_offset=_scratch_start(_scratch_section)
   _scratch_decoder=int(SCRATCH_DEFAULTS.get(_scratch_section,5))
   _focus_addr=int(_scratch_mem)+_scratch_offset
}

fn _scratch_select_offset(int off,int decoder=5,int length=1) {
   if off<0 || off>=SCRATCH_BYTES || length<1 || length>SCRATCH_BYTES-off { return }
   _scratch_section=0
   for i in range(1,SCRATCH_NAMES.len) {
      if off>=_scratch_start(i) && off+length<=_scratch_end(i) { _scratch_section=i break }
   }
   _scratch_offset=off
   _scratch_decoder=int(max(0,min(SCRATCH_DECODERS.len-1,decoder)))
   _focus_addr=int(_scratch_mem)+off
}

fn _scratch_inspect(int off,int decoder=5,int length=1) {
   if off<0 || off>=SCRATCH_BYTES || length<1 || length>SCRATCH_BYTES-off { return }
   _scratch_select_offset(off,decoder,length)
   _scratch_view=0 _scratch_memory_mode=2
   _scratch_scroll_context=""
}

fn _scratch_begin() bool {
   if _managed { return false }
   if !_scratch_mem {
      _scratch_mem=zalloc(SCRATCH_BYTES)
      if !_scratch_mem { _set_error("Could not allocate scratch memory") return false }
      _scratch_reset_values()
   }
   if !_scratch_baseline {
      _scratch_baseline=zalloc(SCRATCH_BYTES)
      if !_scratch_baseline { _set_error("Could not allocate watch baseline") return false }
   }
   if !ms.attach(pid(),false) { _set_error(ms.last_error()) return false }
   _scratch_active=true
   _scratch_text_scanned=false
   _scratch_view=0
   _scratch_return_workspace=0
   _scratch_memory_mode=0 _scratch_scope=0 _scratch_text_scope=0
   _scratch_result_page=0
   _scratch_cancel_draft()
   _scratch_edits_enabled=true
   _scratch_watch_mask=0 _scratch_watch_view=false _scratch_watch_changed_only=false _scratch_scan_steps=[]
   _scratch_scroll_context=""
   _scratch_watch_add(1) _scratch_watch_add(2)
   _scratch_select_section(0)
   _scratch_matches=[]
   _groups=_scratch_groups()
   _expanded={"[Scratch]":"1"}
   _proc_name="Scratch"
   _selected_region="" _only_writable=false _only_shared=false
   _focus_addr=-1 _focus_pending=0
   _show_scan=true _mode_idx=0 _type_idx=3 _scan_value="100"
   _set_error("")
   _status="Scratch ready | Int32 100 | Scan, change A, then rescan"
   true
}

fn _scratch_find_text(str query) bool {
   if !_scratch_active || !ms.attached() || ms.pid()!=pid() { return false }
   if query.len<=0 || query.len>=SCRATCH_TEXT_CAP { _set_error("Text search needs 1-31 bytes") return false }
   def int start=_scratch_start(_scratch_scope),size=_scratch_size(_scratch_scope)
   def ptr data=ms.read_bytes(int(_scratch_mem)+start,size)
   if !data { _set_error("Could not read scratch bytes") return false }
   mut list hits=[]
   for off in range(max(0,size-query.len+1)) {
      mut int i=0
      while i<query.len && load8(data,off+i)==load8(query,i) { i+=1 }
      if i==query.len { hits=hits.append(start+off) }
   }
   free(data)
   _scratch_matches=hits _scratch_searched=query _scratch_text_scanned=true
   _scratch_text_scope=_scratch_scope
   _scratch_open_workspace(4)
   _set_error("")
   _status=to_str(hits.len)+" text matches | "+_scratch_name(_scratch_scope)
   true
}

fn do_attach(int p) bool {
   if !_session_ready { return false }
   if _managed {
      _set_error("Managed session is bound to its launched target")
      return false
   }
   if p==pid() { return _scratch_begin() }
   _scratch_active=false
   _scratch_cancel_draft()
   _set_error("")
   _groups = []
   _expanded = dict(64)
   _selected_region = ""
   _proc_name = ""
   _focus_addr = -1
   _focus_pending = 0
   _status = "detached"
   if !ms.attach(p, _allow_edits) {
      _set_error(ms.last_error())
      _status = "Choose an authorized target or use --launch for your own program."
      return false
   }
   _groups = ms.load_maps(p)
   _proc_name = _comm(p)
   _status = (ms.can_write() ? "read/write: " : "read-only: ") + to_str(p) + " " + _proc_name + ", " + to_str(_groups.len) + " mapping groups"
   true
}

fn do_detach() any {
   ms.detach_process()
   if _scratch_active { _pid_query="" _pid_selected=0 }
   _scratch_active=false
   _scratch_text_scanned=false _scratch_matches=[]
   _scratch_watch_mask=0 _scratch_watch_view=false _scratch_scan_steps=[]
   _scratch_view=0
   def bool stopped = !_managed || session.stop()
   _groups = []
   _expanded = dict(64)
   _selected_region = ""
   _proc_name = ""
   _focus_addr = -1
   _focus_pending = 0
   _set_error("")
   _status = "detached"
   if !stopped { _set_error(session.last_error()) }
   elif _managed { _status = "Managed session ended; relaunch to select another target" }
   0
}

fn do_attach_query() any {
   def int typed = _parse_pid(_pid_query)
   def int p = typed > 0 ? typed : _pid_selected
   if p > 0 { do_attach(p) }
   else { _set_error("Enter an exact PID or choose a process from the list.") }
   0
}

fn _regions() list {
   if _scratch_active { return [[int(_scratch_mem)+_scratch_start(_scratch_scope),int(_scratch_mem)+_scratch_end(_scratch_scope),"rw-p"]] }
   mut out = []
   mut int gi = 0
   while gi < _groups.len {
      def any g = _groups.get(gi, 0)
      gi += 1
      if !bool(g.get("enabled", true)) { continue }
      def str name = to_str(g.get("name", ""))
      if _selected_region.len > 0 && name != _selected_region { continue }
      def any regs = g.get("regions", [])
      mut int ri = 0
      while ri < regs.len {
         def any r = regs.get(ri, 0)
         ri += 1
         if _only_writable && !ms.region_writable(r) { continue }
         if _only_shared && !ms.region_shared(r) { continue }
         out = out.append(r)
      }
   }
   out
}

fn do_scan(str mode) any {
   if !ms.attached() { _set_error("attach to a process first (F1)") return 0 }
   def str tname = to_str(TYPES.get(_type_idx, "Auto"))
   def list regs = _regions()
   if ms.depth() == 0 && regs.len == 0 { _set_error("no mapping passes the region filters (W/H, selected group)") return 0 }
   def int t0 = ticks_ms()
   def int prior_depth=ms.depth()
   if !ms.scan(regs, _scan_value, mode, tname) {
      _set_error(ms.last_error())
      return 0
   }
   def bool discarded=_scratch_active && _scratch_pending()
   if _scratch_active {
      _scratch_open_workspace(3)
      _scratch_result_page=0
      ;; The engine preserves the first scan when its history fills and
      ;; evicts the second-oldest level. Keep the labels in the same order.
      if prior_depth>1 && ms.depth()==prior_depth && _scratch_scan_steps.len==prior_depth {
         mut list kept=[_scratch_scan_steps[0]]
         for i in range(2,prior_depth) { kept=kept.append(_scratch_scan_steps[i]) }
         _scratch_scan_steps=kept
      }
      _scratch_scan_trim(ms.depth()-1)
      def list first_step=_scratch_scan_steps.get(0,[])
      def str scan_type=to_str(first_step.get(1,tname))
      _scratch_scan_steps=_scratch_scan_steps.append([mode,scan_type,_scan_value,ms.count(),ms.is_snapshot()])
      def list modes=ms.MODES
      for i in range(modes.len) { if to_str(modes.get(i,""))==mode { _mode_idx=i break } }
   }
   _set_error("")
   def int ms_taken = ticks_ms() - t0
   if ms.is_snapshot() {
      _status = "baseline: " + to_str(ms.snapshot_bytes() / 1024) + " KiB snapshot (" + to_str(ms_taken) + " ms); scan again with a comparison"
   } else {
      _status = to_str(ms.count()) + " results" + (ms.truncated() ? " (stopped at the limit)" : "") + ", level " + to_str(ms.depth()) + " (" + to_str(ms_taken) + " ms)"
   }
   if discarded { _status+=" | Draft discarded" }
   0
}

fn ticks_ms() int { ticks() / 1000000 }

fn do_previous() any {
   if _scratch_active && _scratch_view==2 { _scratch_view=1 _set_error("") _status="Numeric scan restored" return 0 }
   if ms.previous() {
      _scratch_result_page=0
      if _scratch_active { _scratch_scan_trim(ms.depth()) }
      _set_error("") _status = to_str(ms.count()) + " results, level " + to_str(ms.depth())
   }
   0
}

fn do_reset() any {
   ms.lock_stop()
   ms.reset()
   _scratch_text_scanned=false _scratch_matches=[]
   _scratch_scan_steps=[]
   _scratch_view=0
   _scratch_result_page=0
   _set_error("")
   _status = "scan reset"
   0
}

fn do_lock_toggle() any {
   if ms.lock_active() {
      ms.lock_stop()
      _status = "lock off"
      return 0
   }
   if ms.lock_start(_scan_value) { _status = "locked " + to_str(ms.count()) + " results at " + _scan_value } else { _set_error(ms.last_error()) }
   0
}

fn do_set() any {
   if ms.set_all(_scan_value) { _status = "wrote " + _scan_value + " to " + to_str(ms.count()) + " results" } else { _set_error(ms.last_error()) }
   0
}

fn do_focus() any {
   ;; F5: the value field holds an address (hex with or without 0x, or decimal).
   mut str t = str.strip(_scan_value)
   if str.startswith(t, "0x") || str.startswith(t, "0X") || str.find(t, ":") < 0 {
      if !ms.parse_value("hex:" + (str.startswith(t, "0x") || str.startswith(t, "0X") ? str.str_slice(t, 2, t.len) : t)) {
         _set_error("F5 needs an address in the value field")
         return 0
      }
      _focus_addr = ms.parsed_int()
      if _scratch_active && (_focus_addr<int(_scratch_mem) || _focus_addr>=int(_scratch_mem)+SCRATCH_BYTES) {
         _focus_addr=-1 _set_error("Address is outside the scratch block") return 0
      }
      if _scratch_active { _scratch_inspect(_focus_addr-int(_scratch_mem)) }
      _focus_pending = 1
      _status = "focus 0x" + str.to_hex(_focus_addr, 0)
   }
   0
}

fn _filter_note() str {
   mut str f = ""
   if _only_writable { f = f + " writable" }
   if _only_shared { f = f + " shared" }
   f.len > 0 ? "region filter:" + f : "region filter off"
}

fn do_save() any {
   if !ms.attached() || ms.count() == 0 { _set_error("no results to save") return 0 }
   def str dir = path_join(cache_dir(), "smem")
   if !is_dir(dir) { run_capture(["mkdir", "-p", dir], [], nil, false) }
   def str file = path_join(dir, to_str(ms.pid()) + ".txt")
   def str text = _cli_results_text()
   def res = file_write(file, text)
   if is_err(res) { _set_error("cannot write " + file) return 0 }
   _set_error("")
   _status = "saved " + to_str(ms.count()) + " results to " + file
   0
}

fn copy_addr(int a) any {
   window.set_clipboard(_win, "0x" + str.to_hex(a, 0))
   _status = "copied 0x" + str.to_hex(a, 0)
   0
}

;; Byte classes, each its own hue so a block reads at a glance:
;; 00 near black, 01-1F control (teal), 20-7E printable text (blue),
;; 7F-FE high bytes (amber), FF (red). Brightness grows with the value.
fn _mix(f64 a, f64 b, f64 t) f64 { a + (b - a) * t }

fn _byte_color(int b) list {
   if b == 0 { return [0.075, 0.075, 0.09, 1.0] }
   if b == 255 { return [0.90, 0.30, 0.32, 1.0] }
   if b < 32 {
      def f64 t = float(b) / 31.0
      return [_mix(0.08, 0.16, t), _mix(0.28, 0.58, t), _mix(0.30, 0.56, t), 1.0]
   }
   if b < 127 {
      def f64 t = float(b - 32) / 94.0
      return [_mix(0.18, 0.46, t), _mix(0.30, 0.64, t), _mix(0.60, 0.98, t), 1.0]
   }
   def f64 t = float(b - 127) / 127.0
   [_mix(0.42, 0.98, t), _mix(0.26, 0.66, t), _mix(0.08, 0.22, t), 1.0]
}

fn _ink_for(int b) list {
   ;; Dark text on the bright cells, light text on the dark ones.
   if b == 0 { return [0.42, 0.42, 0.48, 1.0] }
   if b >= 200 || (b >= 90 && b < 127) { return [0.04, 0.04, 0.06, 1.0] }
   [0.93, 0.94, 0.97, 1.0]
}

fn _char_text(int b) str {
   if b >= 32 && b < 127 { return "'" + chr(b) + "'" }
   "."
}


;; ---- top bar -------------------------------------------------------------------

fn _fixed_window(str id,f64 x,f64 y,f64 w,f64 h,bool scroll=false) bool {
   if !gui.window_visible(id) { gui.show_window(id,true) }
   gui.begin_window(id,"",x,y,max(1.0,w),max(1.0,h),
      {"titlebar":false,"pinned":true,"resizable":false,"movable":false,"collapsible":false,"closable":false,"scrollable":scroll})
}

fn _hide(str id) {
   if gui.window_visible(id) { gui.show_window(id,false) }
}

;; Shared, theme-aware SVG sprites. Only controls use icons; memory cells
;; retain their actual hexadecimal characters. Keep text fallbacks and names.
fn _svg(str name) any {
   if gfx.get_active_backend_name()=="mock" { return -1 }
   def sprite=icons.icon_sprite(name,icons.sprite_pixels(18.0,gui.scale()))
   is_dict(sprite) && int(sprite.get("tex",-1))>=0 ? sprite : -1
}

fn _compact_caption(str name,str label) str {
   match name {
      "more" -> "M"
      "cpu" -> "T"
      "refresh","restart" -> "R"
      "copy" -> "C"
      "filter" -> "F"
      "pin" -> "P"
      "layout_grid" -> "Grid"
      "eye" -> "Watch"
      "inspector" -> "i"
      "hash" -> "Num"
      "sliders" -> "Edit"
      "close" -> "X"
      _ -> label
   }
}

fn _action(str id,str name,str label,str tip="",f64 w=0.0,f64 h=0.0,bool compact=false,bool selected=false) bool {
   def sprite=_svg(name)
   def bool ready=is_dict(sprite) && int(sprite.get("tex",-1))>=0
   def str title=tip!="" ? tip : label
   def f64 height=h>0.0 ? h : gui._item_h()
   def str caption=compact ? (ready ? "" : _compact_caption(name,label)) : label
   def bool hit=gui.icon_button(id,ready ? sprite : -1,caption,w,height,selected,{"active":{"text":gui.theme_color("text")}},title)
   _=gui.tooltip(title)
   hit
}

fn _menu_action(str id,str name,str label,str shortcut="",bool checked=false,bool enabled=true) bool {
   gui.menu_item(id,label,shortcut,checked,enabled,nil,_svg(name))
}

fn _menu(str id,str name,str label,str popup,f64 width,bool compact=false) bool {
   def bool hit=_action(id,name,label,label+" menu",0.0,gui._item_h(),compact,gui.popup_open(popup))
   def list r=gui.last_item_rect()
   if hit {
      if gui.popup_open(popup) { gui.close_popup() }
      else { _=gui.open_popup(popup,float(r[0]),float(r[1])+float(r[3]),true) }
   }
   _=gui._popup_anchor(gui._popup_key(popup),r)
   gui.begin_popup(popup,width)
}

fn _status_line() {
   def str msg = _error.len > 0 ? _error : (_status.len > 0 ? _status : "Ready")
   gui.text_colored(msg,_error.len > 0 ? "danger" : "text")
   _=gui.tooltip(msg)
}

fn draw_welcome(f64 w,f64 h,bool launch_mode,str target) bool {
   def f64 cw=max(1.0,min(w-px(24.0),px(600.0)))
   def f64 ch=max(1.0,min(h-px(24.0),px(300.0)+(launch_mode ? px(62.0) : 0.0)))
   if !_fixed_window("smem_welcome",(w-cw)*0.5,(h-ch)*0.5,cw,ch,true) { return false }
   gui.text_colored("SMem  /  Local debugging","accent")
   gui.separator()
   gui.text("Start a debugging session")
   gui.text("Inspect only authorized programs.")
   gui.text("Your normal OS permissions apply.")
   gui.text_colored("Protected processes remain inaccessible.","text_dim")
   if launch_mode {
      gui.spacing(4.0)
      gui.text("Managed target")
      gui.text_colored(target,"text_dim")
      _=gui.tooltip(target)
   }
   gui.spacing(8.0)
   _allow_edits = gui.checkbox("allow_edits","Allow memory edits",_allow_edits)
   gui.text_colored(_allow_edits ? "Read/write requested, subject to OS checks." : "Read-only inspection (recommended).","text_dim")
   gui.spacing(8.0)
   gui.layout_row([0.0,0.0],px(5.0))
   def bool approved = _action("continue","check","Continue","Continue with normal OS permissions",0.0,px(32.0))
   if _action("cancel","close","Cancel","Close SMem",0.0,px(32.0)) { _session_cancelled=true }
   if !launch_mode && _action("scratch","mem","Back to scratch","Return to the local sample allocation",0.0,px(30.0)) { _=_scratch_begin() }
   gui.end_window()
   approved
}

fn _process_picker(f64 w,f64 h) {
   if !_fixed_window("smem_processes",0.0,0.0,w,h,true) { return }
   gui.text_colored("SMem  /  Select a process","accent")
   gui.text_colored(_allow_edits ? "Local session · read/write requested" : "Local session · read-only","text_dim")
   if _action("scratch","mem","Open scratch workspace") { _=_scratch_begin() gui.end_window() return }
   gui.separator()
   gui.layout_row([0.0,min(px(100.0),w*0.28)],px(4.0))
   def str before=_pid_query
   _pid_query=gui.input_text("pid_query","",_pid_query,"Filter by name or enter PID")
   if _pid_query!=before { _pid_selected=0 }
   if _action("refresh","refresh","Refresh") { refresh_pids() }
   def str q=str.lower(str.strip(_pid_query))
   def int typed=_parse_pid(q)
   def int selected=typed>0 ? typed : _pid_selected
   mut list visible=[]
   mut int current=-1
   for item in _pid_items {
      def str label=to_str(item)
      def int space=str.find(label," ")
      if space<=0 { continue }
      def str number=str.str_slice(label,0,space)
      def int id=_parse_pid(number)
      if q=="" || (typed>0 ? id==typed : str.find(str.lower(label),q)>=0) {
         if id==selected { current=visible.len }
         visible=visible.append(label)
      }
   }
   gui.text_colored(to_str(visible.len)+" of "+to_str(_pid_items.len)+" visible processes","text_dim")
   gui.layout_row([0.0,min(px(100.0),w*0.30)],px(4.0))
   gui.text_cell(selected>0 ? "Selected PID: "+to_str(selected) : "Select a process below")
   gui.begin_disabled(selected<=0)
   if _action("attach","link","Attach","Attach to the explicitly selected target") { do_attach_query() }
   gui.end_disabled()
   _status_line()
   if _error.len>0 { gui.text_colored("Check target permissions or launch your own debug target.","text_dim") }
   if visible.len==0 {
      gui.panel_state("empty","No matching processes","Refresh or enter an exact PID. Visibility does not imply debugging access.",px(88.0))
   } else {
      def int pick=gui.list_view("pid_list",visible,gui.remaining_w(),max(px(64.0),gui.remaining_h()-px(8.0)),current)
      if pick>=0 && pick<visible.len && pick!=current {
         def str label=to_str(visible[pick])
         _pid_selected=_parse_pid(str.str_slice(label,0,str.find(label," ")))
         _set_error("")
      }
   }
   gui.end_window()
}

fn _tools_menu(f64 width,bool compact) {
   if !_menu("toolsMenu","more","Tools","toolsCommands",min(px(280.0),width),compact) { return }
   if _menu_action("prev","undo","Previous scan","F3",false,ms.depth()>1 || (_scratch_active && _scratch_view==2)) { do_previous() }
   if _menu_action("reset","restart","Reset scan","F4",false,ms.depth()>0 || _scratch_text_scanned) { do_reset() }
   if _menu_action("save","save","Save numeric results","Ctrl S",false,ms.count()>0) { do_save() }
   if _menu_action("focus","frame_selection","Go to address","F5") { do_focus() }
   gui.menu_separator()
   if _scratch_active {
      if _menu_action("resetValues","refresh","Restore sample values","",false,_scratch_editable()) { _scratch_restore_samples() }
   } else {
      if _menu_action("set","code_edit","Write result value","",false,ms.can_write() && ms.count()>0) { do_set() }
      if _menu_action("lock","lock",ms.lock_active() ? "Stop lock" : "Lock result value","F7",ms.lock_active(),ms.can_write() && ms.count()>0) { do_lock_toggle() }
      if _menu_action("reload","refresh","Refresh mappings") { _groups=ms.load_maps(ms.pid()) _status=to_str(_groups.len)+" mapping groups" }
      if _menu_action("regions","layout_columns","Regions panel","R",_show_regions) { _show_regions=!_show_regions }
      if _menu_action("writable","filter","Writable only","W",_only_writable) { _only_writable=!_only_writable _status=_filter_note() }
      if _menu_action("shared","filter","Shared only","H",_only_shared) { _only_shared=!_only_shared _status=_filter_note() }
      gui.menu_separator()
      if _menu_action("zoomout","zoom_out","Smaller cells","F11") { _zoom=float(clamp(_zoom/1.25,0.5,16.0)) }
      if _menu_action("zoomin","zoom_in","Larger cells","F12") { _zoom=float(clamp(_zoom*1.25,0.5,16.0)) }
      if _menu_action("zoomreset","frame_selection","Reset cell zoom") { _zoom=1.0 }
   }
   if _menu_action("scanbar","search","Scan controls","S",_show_scan) { _show_scan=!_show_scan }
   gui.menu_separator()
   if _menu_action("ui_smaller","zoom_out","Smaller interface","Ctrl -") { _ui_user=float(clamp(_ui_user/1.15,0.75,3.0)) }
   if _menu_action("ui_larger","zoom_in","Larger interface","Ctrl +") { _ui_user=float(clamp(_ui_user*1.15,0.75,3.0)) }
   if _menu_action("ui_default","frame_selection","Default interface size","Ctrl 0") { _ui_user=1.0 }
   gui.end_popup()
}

fn _scope_field() {
   gui.begin_disabled(ms.depth()>0)
   def int scope=gui.combo_box("scanScope","",SCRATCH_NAMES,_scratch_scope,0.0,8)
   gui.end_disabled()
   _=gui.tooltip(ms.depth()>0 ? "Scan scope is locked until Reset scan (F4)" : "Scan scope: "+_scratch_name(_scratch_scope))
   if ms.depth()==0 && scope!=_scratch_scope {
      _scratch_scope=scope
      _set_error("") _status="Scan scope: "+_scratch_name(scope)
   }
}

fn _search_current() {
   if _scratch_active && _scratch_view==2 { _=_scratch_find_text(_scratch_query) }
   else { do_scan(to_str(ms.MODES.get(_mode_idx,"Exact"))) }
}

fn _scratch_workspace() int {
   if _scratch_view==3 { return 6 }
   if _scratch_view>0 { return _scratch_view+2 }
   if _scratch_memory_mode==0 && _scratch_watch_view { return 5 }
   _scratch_memory_mode
}

fn _scratch_open_workspace(int view) {
   if view<0 || view>6 || view==_scratch_workspace() { return }
   if view==6 { _scratch_return_workspace=_scratch_workspace() }
   ;; Hex and Inspect share a draft for the selected byte. Other views do not.
   if view!=1 && view!=2 && _scratch_pending() {
      _scratch_cancel_draft()
      gui.clear_focus()
      _status="Byte draft discarded on leaving editor"
   }
   if view<3 {
      _scratch_view=0 _scratch_memory_mode=view
      if view==0 { _scratch_watch_view=false }
   } elif view<5 { _scratch_view=view-2 }
   elif view==5 { _scratch_view=0 _scratch_memory_mode=0 _scratch_watch_view=true }
   else { _scratch_view=3 }
}

fn draw_topbar(f64 ww) f64 {
   def f64 gap=gui._gap(),pad=gui._pad()
   def f64 row=max(gui._item_h(),gui._labelled_h(""))
   def bool narrow=ww<px(690.0)
   def bool compact=ww<px(780.0)
   def f64 h=2.0*pad+row+gap+(_show_scan ? (narrow ? 2.0 : 1.0)*(row+gap) : 0.0)+gui.text_line_height()+2.0*gap+(_scratch_active ? 2.0*pad+row+gap : 0.0)
   if !_fixed_window("smem_top",0.0,0.0,ww,h) { return h }
   if _scratch_active { gui.layout_row([0.0,px(104.0),narrow ? px(36.0) : px(78.0),narrow ? px(36.0) : px(100.0)],gap) }
   else { gui.layout_row([0.0,narrow ? px(36.0) : px(78.0),narrow ? px(36.0) : px(100.0)],gap) }
   gui.text_cell(_scratch_active ? (narrow ? "Scratch" : "SMem / Scratch | 256 B") : "PID "+to_str(ms.pid())+" | "+_proc_name+" | "+(ms.can_write() ? "Read/write" : "Read-only"))
   _=gui.tooltip(_scratch_active ? "SMem local sample workspace. Editing changes only the owned allocation." : _proc_name+" | PID "+to_str(ms.pid())+" | "+(ms.can_write() ? "Read/write" : "Read-only"))
   if _scratch_active && _action("sampleEdits",_scratch_editable() ? "code_edit" : "lock",_scratch_editable() ? "Editable" : "Read-only","Toggle editing for the local samples (Ctrl E)",0.0,row,false,_scratch_editable()) { _scratch_toggle_edits() }
   _tools_menu(ww,narrow)
   if _action("detach",_scratch_active ? "cpu" : "close",_scratch_active ? "Targets" : (_managed ? "Stop" : "Detach"),"Choose target / detach (F1)",0.0,row,narrow) { do_detach() gui.end_window() return h }
   if _show_scan {
      def bool text_mode=_scratch_active && _scratch_view==2
      if narrow {
         if text_mode { gui.layout_row([0.0,0.0],gap) }
         elif _scratch_active { gui.layout_row([0.0,0.0,0.0],gap) }
         else { gui.layout_row([0.0,0.0],gap) }
      } elif text_mode { gui.layout_row([px(152.0),px(138.0),0.0,px(90.0),px(36.0)],gap) }
      elif _scratch_active { gui.layout_row([px(142.0),px(112.0),px(142.0),0.0,px(90.0),px(36.0)],gap) }
      else { gui.layout_row([min(px(112.0),ww*0.15),min(px(148.0),ww*0.20),0.0,px(90.0),px(36.0)],gap) }
      if _scratch_active { _scope_field() }
      if text_mode { gui.text_cell("Exact text / UTF-8") }
      else {
         _type_idx=gui.combo_box("type","",TYPES,_type_idx,0.0,14)
         _=gui.tooltip("Value type")
         _mode_idx=gui.combo_box("mode","",ms.MODES,_mode_idx,0.0,9)
         _=gui.tooltip("Scan comparison")
      }
      if narrow { gui.layout_row([0.0,min(px(88.0),ww*0.28),px(36.0)],gap) }
      if text_mode { _scratch_query=gui.input_text("textQuery","",_scratch_query,"Find text in scratch RAM") }
      else { _scan_value=gui.input_text("value","",_scan_value,"Scan value or address") }
      if _action("scan","search",text_mode ? "Find" : (ms.depth()==0 ? "Scan" : "Next"),text_mode ? "Find exact text (F2)" : "First / next scan (F2)",0.0,row) { _search_current() }
      gui.begin_disabled(ms.depth()==0 && !_scratch_text_scanned)
      if _action("resetScan","restart","Reset","Reset scan (F4)",0.0,row,true) { do_reset() }
      gui.end_disabled()
   }
   _status_line()
   if _scratch_active {
      gui.separator()
      gui.spacing(pad/float(max(1.0,gap)))
      draw_scratch_tabs(ww,compact)
   }
   gui.end_window()
   h
}

;; Scratch controls mutate only their named slots. Scanning is independent of
;; these controls and reads the actual allocation through the self attachment.
fn _scratch_counter(str id,str title,int off) {
   def int value=load32(_scratch_mem,off)
   gui.layout_row([0.0,px(34.0),px(34.0)],px(4.0))
   if gui.selectable(id+"Inspect",title+"   "+to_str(value),_scratch_view==0 && _scratch_memory_mode==2 && _scratch_offset==off,0.0,gui._item_h(),"",_svg("counter")) { _scratch_inspect(off,3,4) }
   _=gui.tooltip("Inspect "+title)
   def bool editable=_scratch_editable()
   gui.begin_disabled(!editable)
   if _action(id+"Minus","remove","-","Decrease "+title,0.0,gui._item_h(),true) && editable { store32(_scratch_mem,max(-1000000,value-1),off) }
   if _action(id+"Plus","add","+","Increase "+title,0.0,gui._item_h(),true) && editable { store32(_scratch_mem,min(1000000,load32(_scratch_mem,off)+1),off) }
   gui.end_disabled()
}

fn _scratch_text_field(str id,str title,int off) {
   gui.layout_row([min(px(88.0),gui.remaining_w()*0.33),0.0],px(4.0))
   if _action(id+"Inspect","str",title,"Inspect "+title,0.0,gui._item_h(),false,_scratch_view==0 && _scratch_memory_mode==2 && _scratch_offset==off) { _scratch_inspect(off,0,SCRATCH_TEXT_CAP) }
   def str before=_scratch_text(off)
   def bool editable=_scratch_editable()
   if !editable { gui.text_cell(before) return }
   def str next=gui.input_text(id,"",before,"Enter text")
   if next!=before {
      if !_scratch_put_text(off,next) { _set_error("Scratch strings hold at most 31 bytes") }
      else { _set_error("") }
   }
}

fn draw_scratch(f64 x,f64 y,f64 w,f64 h) {
   if !_fixed_window("smem_scratch",x,y,w,h,true) { return }
   gui.layout_row([0.0,px(34.0)],px(4.0))
   def bool editable=_scratch_editable()
   gui.text_cell("Sample values")
   gui.begin_disabled(!editable)
   if _action("resetValues","refresh","Reset","Restore sample values; keep scan history",0.0,gui._item_h(),true) { _scratch_restore_samples() }
   gui.end_disabled()
   _scratch_counter("counterA","Int32 A",0)
   _scratch_counter("counterB","Int32 B",16)
   def f64 value=float(load32_f32(_scratch_mem,32))
   gui.layout_row([0.0,px(34.0),px(34.0)],px(4.0))
   if gui.selectable("floatInspect","Float32   "+str.to_fixed(value,2),_scratch_view==0 && _scratch_memory_mode==2 && _scratch_offset==32,0.0,gui._item_h(),"",_svg("waveform")) { _scratch_inspect(32,9,4) }
   _=gui.tooltip("Inspect Float32")
   gui.begin_disabled(!editable)
   if _action("floatMinus","remove","-","Decrease float by 0.5",0.0,gui._item_h(),true) && editable { store32_f32(_scratch_mem,max(-1000.0,value-0.5),32) }
   if _action("floatPlus","add","+","Increase float by 0.5",0.0,gui._item_h(),true) && editable { store32_f32(_scratch_mem,min(1000.0,float(load32_f32(_scratch_mem,32))+0.5),32) }
   gui.end_disabled()
   def bool enabled=load8(_scratch_mem,48)!=0
   gui.layout_row([0.0,px(34.0)],px(4.0))
   gui.begin_disabled(!editable)
   def bool next=gui.checkbox("flag","Boolean flag",enabled)
   gui.end_disabled()
   if editable && next!=enabled { store8(_scratch_mem,next ? 1 : 0,48) }
   if _action("flagInspect","inspector","Inspect","Inspect boolean",0.0,gui._item_h(),true) { _scratch_inspect(48,13,1) }
   gui.separator()
   _scratch_text_field("textA","Text A",SCRATCH_TEXT_A)
   _scratch_text_field("textB","Text B",SCRATCH_TEXT_B)
   gui.text_colored("UTF-8 / 31 bytes per field","text_dim")
   gui.spacing(2.0)
   gui.text_colored(editable ? "Scan 100, change A, press F9." : "Enable edits above (Ctrl E).","text_dim")
   gui.end_window()
}

fn draw_scratch_text_results(f64 x,f64 y,f64 w,f64 h) {
   if !_fixed_window("smem_text_results",x,y,w,h,true) { return }
   if !_scratch_text_scanned {
      gui.panel_state("empty","Find text","Enter a string in the search bar and press Find.",px(88.0))
      gui.end_window()
      return
   }
   gui.text_colored("Text matches: "+to_str(_scratch_matches.len),"accent")
   gui.text("Search: "+_scratch_searched)
   gui.text_colored("Scope: "+_scratch_name(_scratch_text_scope)+" | Last search","text_dim")
   gui.separator()
   if _scratch_matches.len==0 {
      gui.panel_state("empty","No matching bytes","Change a sample string or search for different text.",px(88.0))
   } else {
      for offset in _scratch_matches {
         def int off=int(offset)
         def int a=int(_scratch_mem)+off
         if gui.selectable("match"+to_str(off),"+0x"+str.to_hex(off,4)+"  |  "+_scratch_searched,false,0.0,px(46.0),"0x"+str.to_hex(a,12),_svg("str")) {
            _scratch_inspect(off,0,_scratch_searched.len)
         }
      }
   }
   gui.end_window()
}

fn _scratch_history_controls() {
   if _scratch_scan_steps.len==0 { return }
   gui.separator()
   if !gui.collapsing_header("scanHistory","Scan history ("+to_str(_scratch_scan_steps.len)+")",false) { return }
   gui.begin_disabled(ms.depth()<=1)
   if _action("historyPrevious","undo","Previous scan","Restore previous search result set (F3)") { do_previous() }
   gui.end_disabled()
   mut int level=_scratch_scan_steps.len-1
   while level>=0 {
      def list step=_scratch_scan_steps[level]
      def str title=to_str(level+1)+". "+to_str(step[0])+" / "+to_str(step[1])
      def str result=bool(step[4]) ? "Baseline" : to_str(step[3])+" matches"
      gui.text_colored(title+" | "+result,level==_scratch_scan_steps.len-1 ? "accent" : "text_dim")
      if to_str(step[0])=="Exact" { gui.text("Value: "+to_str(step[2])) }
      level-=1
   }
}

fn draw_scratch_numeric_results(f64 x,f64 y,f64 w,f64 h) {
   if !_fixed_window("smem_results",x,y,w,h,true) { return }
   def int count=ms.count()
   gui.text_colored("Numeric results: "+to_str(count),"accent")
   def list last_step=_scratch_scan_steps.get(_scratch_scan_steps.len-1,[])
   def str comparison=last_step.len>0 ? " | "+to_str(last_step.get(0,"")) : ""
   gui.text_colored("Scope: "+_scratch_name(_scratch_scope)+" | Step "+to_str(ms.depth())+comparison,"text_dim")
   gui.separator()
   if count==0 {
      if ms.depth()==0 { gui.panel_state("empty","Ready to scan","Choose a value type, comparison and scan scope.") }
      elif ms.is_snapshot() { gui.panel_state("empty","Baseline captured","Change a sample value, then run Changed or Increased.") }
      else { gui.panel_state("empty","No matching values","Use Previous or Reset scan to try again.") }
      _scratch_history_controls()
      gui.end_window()
      return
   }
   ;; A bounded scratch result list, with native selectable rows and paging.
   ;; The large external-process result viewer remains unchanged.
   def int page_size=24,pages=(count+page_size-1)/page_size
   _scratch_result_page=int(max(0,min(pages-1,_scratch_result_page)))
   gui.layout_row([0.0,px(48.0),px(48.0)],px(4.0))
   gui.text_cell("Page "+to_str(_scratch_result_page+1)+" / "+to_str(pages))
   gui.begin_disabled(_scratch_result_page==0)
   if _action("prevPage","back","<","Previous page",0.0,gui._item_h(),true) { _scratch_result_page-=1 }
   gui.end_disabled()
   gui.begin_disabled(_scratch_result_page>=pages-1)
   if _action("nextPage","forward",">","Next page",0.0,gui._item_h(),true) { _scratch_result_page+=1 }
   gui.end_disabled()
   def int first=_scratch_result_page*page_size
   def int last=min(count,first+page_size)
   for i in range(first,last) {
      def int a=ms.addr_at(i),off=a-int(_scratch_mem),t=ms.type_at(i),n=ms.type_size(t)
      if off<0 || n<1 || off+n>SCRATCH_BYTES { continue }
      def str label="+0x"+str.to_hex(off,4)+"  |  "+ms.type_name(t)+"  "+ms.read_value_text(a,t)
      if gui.selectable("result"+to_str(i),label,false,0.0,px(46.0),"0x"+str.to_hex(a,12)+"  |  "+to_str(n)+" bytes",_svg("hash")) { _scratch_inspect(off,t+1,n) }
   }
   _scratch_history_controls()
   gui.end_window()
}

fn draw_scratch_tabs(f64 w,bool compact=false) {
   def f64 row=max(gui._item_h(),gui._labelled_h(""))
   if !compact && _scratch_view==3 { _scratch_open_workspace(_scratch_return_workspace) }
   def str numeric="Numeric"+(ms.depth()>0 ? " ("+to_str(ms.count())+")" : "")
   def str texts="Text"+(_scratch_text_scanned ? " ("+to_str(_scratch_matches.len)+")" : "")
   def list labels=["Blocks","Hex","Inspect",numeric,texts,"Watch","Samples"]
   def int selected=_scratch_workspace()
   if compact {
      gui.layout_row([0.0,min(px(116.0),w*0.32)],px(4.0))
      def int next=gui.combo_box("workspace","",labels,selected,0.0,7)
      _=gui.tooltip("Switch scratch workspace (Ctrl 1–6)")
      if next!=selected { _scratch_open_workspace(next) }
      if _action("compactSamples",selected==6 ? "back" : "sliders",selected==6 ? "Back" : "Samples","Open sample controls or return to the previous view",0.0,row,false,selected==6) { _scratch_open_workspace(selected==6 ? _scratch_return_workspace : 6) }
   } else {
      def list art=["layout_grid","file_binary","inspector","hash","str","eye"]
      gui.layout_row([0.0,0.0,0.0,0.0,0.0,0.0],px(3.0))
      for raw in [0,1,2,5,3,4] {
         def int i=int(raw)
         def str label=to_str(labels[i])
         if _action("view"+to_str(i),to_str(art[i]),label,label+" (Ctrl "+to_str(i+1)+")",0.0,row,false,selected==i) { _scratch_open_workspace(i) }
      }
   }
}

fn _scratch_block_value(ptr data,int section) str {
   def int start=_scratch_start(section)
   if section==5 || section==6 { return "\""+_scratch_text(start,data)+"\"" }
   if section==7 {
      mut int occupied=0
      for i in range(start,_scratch_end(section)) { if load8(data,i)!=0 { occupied+=1 } }
      return to_str(occupied)+" nonzero bytes"
   }
   def int decoder=int(SCRATCH_DEFAULTS.get(section,5))
   def int bits=section==4 ? load8(data,start)&255 : load32(data,start)&0xffffffff
   ms.decode_text(bits,decoder-1)
}

fn _scratch_watch_rows(ptr data) {
   def f64 width=gui.remaining_w()
   def bool tight=width<px(430.0)
   gui.layout_row([0.0,tight ? px(36.0) : px(126.0),px(36.0)],px(4.0))
   mut list available=["Add sample field"],sections=[0]
   for section in range(1,7) {
      if !_scratch_watch_has(section) {
         available=available.append(_scratch_name(section))
         sections=sections.append(section)
      }
   }
   if available.len==1 { available=["All sample fields watched"] }
   gui.begin_disabled(sections.len<=1)
   def int add=gui.combo_box("watchAdd","",available,0,0.0,7)
   gui.end_disabled()
   if add>0 && add<sections.len {
      def int section=int(sections[add])
      _scratch_watch_add(section)
      _status="Watching "+_scratch_name(section)
   }
   gui.begin_disabled(_scratch_watch_count()==0)
   if _action("watchCapture","refresh","Baseline","Capture current sample bytes as the comparison baseline",0.0,gui._item_h(),tight) { _scratch_watch_capture() _status="Watch baseline captured; scan history retained" }
   gui.end_disabled()
   if _action("watchChanged","filter","Changed","Show only changed sample fields",0.0,gui._item_h(),true,_scratch_watch_changed_only) { _scratch_watch_changed_only=!_scratch_watch_changed_only }
   def int changed_count=_scratch_watch_changes()
   gui.text_colored(to_str(changed_count)+" of "+to_str(_scratch_watch_count())+" changed"+(_scratch_watch_changed_only ? " | Changed only" : ""),changed_count>0 ? "warn" : "text_dim")
   gui.separator()
   mut int remove=0,shown=0
   for section in range(1,7) {
      if !_scratch_watch_has(section) { continue }
      def bool changed=_scratch_watch_changed(section)
      if _scratch_watch_changed_only && !changed { continue }
      shown+=1
      def str name=_scratch_name(section),value=_scratch_block_value(data,section)
      def str detail="Baseline: "+_scratch_block_value(_scratch_baseline,section)+(changed ? " | Changed" : " | Unchanged")
      def dict style={"active":{"background":gui.theme_color("surface"),"border":gui.theme_color("border"),"text":gui.theme_color(changed ? "warn" : "text")}}
      gui.layout_row([0.0,px(34.0)],px(4.0))
      if gui.selectable("watchField"+to_str(section),name+" | "+value,false,0.0,px(46.0),detail,_svg(to_str(SCRATCH_ICONS[section])),true,style) { _scratch_select_section(section) _scratch_memory_mode=2 }
      if _action("watchRemove"+to_str(section),"close","Remove","Remove "+name+" from watch list",0.0,px(46.0),true) { remove=section }
   }
   if remove>0 { _scratch_watch_remove(remove) _status="Removed "+_scratch_name(remove)+" from Watch" }
   if shown==0 { gui.panel_state("empty",_scratch_watch_count()==0 ? "No watched values" : "No changed values",_scratch_watch_count()==0 ? "Choose a named sample field above." : "Change a sample value or disable the changed filter.",px(78.0)) }
}

fn _scratch_blocks(ptr data) {
   gui.text_cell(_scratch_watch_view ? "Watched samples" : "Memory blocks")
   if _scratch_watch_view { _scratch_watch_rows(data) return }
   gui.text_colored("Select a block to inspect its address, bytes and type.","text_dim")
   def bool wide=gui.remaining_w()>=px(440.0)
   def dict style={"active":{"background":gui.theme_color("surface"),"border":gui.theme_color("border"),"text":gui.theme_color("text")}}
   for i in range(1,SCRATCH_NAMES.len) {
      if wide && i%2==1 { gui.layout_row([0.0,0.0],px(6.0)) }
      def str value=_scratch_block_value(data,i)
      def int decoder=int(SCRATCH_DEFAULTS.get(i,5))
      def str kind=i==7 ? "Raw" : (decoder==0 ? "UTF-8" : to_str(SCRATCH_DECODERS.get(decoder,"Bytes")))
      def str detail=kind+"  |  +0x"+str.to_hex(_scratch_start(i),4)+"  |  "+to_str(_scratch_size(i))+" B"
      if gui.selectable("block"+to_str(i),_scratch_name(i)+"  |  "+value,_scratch_section==i,0.0,px(58.0),detail,_svg(to_str(SCRATCH_ICONS[i])),true,style) {
         _scratch_select_section(i) _scratch_memory_mode=2
      }
      _=gui.tooltip(_scratch_name(i)+"  "+value+"\n"+detail)
   }
   if wide {
      if gui.selectable("wholeAllocation","Full allocation  |  256 B",false,0.0,px(58.0),"Hex view  |  all offsets",_svg("mem"),true,style) {
         _scratch_select_section(0) _scratch_memory_mode=1
      }
   }
   gui.finish_layout_row()
   gui.separator()
   gui.text_colored("Memory layout","accent")
   gui.text_colored("Each tile is 16 bytes. Select one to inspect the raw layout.","text_dim")
   ;; A compact map of the entire allocation. Each tile represents 16 bytes.
   def int cols=gui.remaining_w()>=px(520.0) ? 16 : 8
   for row in range(16/cols) {
      def list r=gui._layout_rect(gui.remaining_w(),px(32.0))
      def f64 gap=px(2.0),cw=(float(r[2])-gap*float(cols-1))/float(cols)
      for col in range(cols) {
         def int off=(row*cols+col)*16
         mut int filled=0,sample=0
         for j in range(16) {
            def int b=load8(data,off+j)&255
            if b!=0 { if filled==0 { sample=b } filled+=1 }
         }
         def f64 bx=float(r[0])+float(col)*(cw+gap),by=float(r[1])
         def list rect=[bx,by,cw,float(r[3])]
         def list bg=filled>0 ? _byte_color(sample) : gui.theme_color("surface")
         def dict cell_style={"active":{"background":bg,"border":gui.theme_color(_scratch_offset>=off && _scratch_offset<off+16 ? "accent" : "border"),"text":gui.theme_color("text")}}
         if gui.button_at("chunk"+to_str(off),str.to_hex(off,2),rect,cell_style,false,false,false,"Memory chunk +0x"+str.to_hex(off,4)) {
            _scratch_select_section(0) _scratch_offset=off _focus_addr=int(_scratch_mem)+off _scratch_memory_mode=1
         }
         _=gui.tooltip("+0x"+str.to_hex(off,4)+" | "+to_str(filled)+" of 16 bytes nonzero")
      }
   }
}

fn _scratch_hex_grid(ptr data,int start,int end) {
   if start<0 || end>SCRATCH_BYTES || start>=end { return }
   def f64 width=gui.remaining_w()
   def int cols=width>=px(670.0) ? 16 : (width>=px(330.0) ? 8 : (width>=px(174.0) ? 4 : 2))
   def bool show_ascii=width>=px(690.0)
   def f64 offset_w=min(px(60.0),width*0.25)
   def f64 ascii_w=show_ascii ? min(px(150.0),width*0.22) : 0.0
   def f64 gap=px(2.0)
   def f64 cell_w=max(1.0,min(px(42.0),(width-offset_w-ascii_w-gap*float(cols+1))/float(cols)))
   mut int off=start
   while off<end {
      def list r=gui._layout_rect(width,max(px(27.0),gui._item_h()))
      def f64 x=float(r[0]),y=float(r[1]),h=float(r[3])
      gui.paint_text(x,y+px(6.0),"+"+str.to_hex(off,4),gui.theme_color("text_dim"),true)
      mut str ascii=""
      def int row_count=end-off<cols ? end-off : cols
      mut int i=0
      while i<row_count {
         def int at=off+i,b=load8(data,at,SCRATCH_BYTES)&255
         def f64 bx=x+offset_w+float(i)*(cell_w+gap)
         def list rect=[bx,y,cell_w,h]
         def dict cell_style={"active":{"background":_byte_color(b),"border":gui.theme_color(at==_scratch_offset ? "accent" : "border"),"text":_ink_for(b)}}
         if gui.button_at("byte"+to_str(at),str.to_hex(b,2),rect,cell_style,false,false,false,"Byte +0x"+str.to_hex(at,4)+" = "+to_str(b)) {
            _scratch_offset=at _focus_addr=int(_scratch_mem)+at
         }
         if at==_scratch_offset { gui.paint_rect(bx,y+h-px(3.0),cell_w,px(3.0),gui.theme_color("accent")) }
         _=gui.tooltip("+0x"+str.to_hex(at,4)+" | "+to_str(b)+" | "+_char_text(b))
         ascii+=b>=32 && b<127 ? chr(b) : "."
         i+=1
      }
      if show_ascii { gui.paint_text(x+offset_w+float(cols)*(cell_w+gap)+px(4.0),y+px(6.0),ascii,gui.theme_color("text"),true) }
      off+=cols
   }
}

fn _scratch_binary(int b) str {
   mut str bits=""
   for i in range(8) { bits+=((b>>(7-i))&1)==1 ? "1" : "0" }
   str.str_slice(bits,0,4)+" "+str.str_slice(bits,4,8)
}

;; A byte edit is a transaction on the owned scratch buffer only. A draft
;; belongs to its selected offset, never an address entered by the user.
fn _scratch_parse_hex_byte(str value) int {
   def str t=str.lower(str.strip(value))
   if t.len!=2 { return -1 }
   mut int n=0
   for i in range(2) {
      def int c=load8(t,i)
      if c>=48 && c<=57 { n=n*16+c-48 }
      elif c>=97 && c<=102 { n=n*16+c-87 }
      else { return -1 }
   }
   n
}

fn _scratch_byte_editor(ptr data,int off) {
   if !_scratch_active || !_scratch_mem || !ms.attached() || ms.pid()!=pid() { return }
   if off<0 || off>=SCRATCH_BYTES || off<_scratch_start(_scratch_section) || off>=_scratch_end(_scratch_section) { return }
   mut int current=load8(data,off,SCRATCH_BYTES)&255
   def bool editable=_scratch_editable()
   if !editable { _scratch_cancel_draft() }
   elif _scratch_edit_offset!=off || !_scratch_pending() {
      if _scratch_edit_offset!=off && _scratch_pending() { _status="Byte draft discarded on changing selection" gui.clear_focus() }
      _scratch_edit_offset=off
      _scratch_edit_before=current
      _scratch_edit_text=str.to_hex(current,2)
   }
   def f64 width=gui.remaining_w()
   def bool narrow=width<px(310.0)
   if narrow { gui.layout_row([0.0,px(70.0),px(32.0)],px(4.0)) }
   else {
      gui.layout_row([min(px(105.0),width*0.28),px(60.0),px(80.0),px(32.0),0.0],px(4.0))
      gui.text_cell(editable ? "Edit hex byte" : "Hex byte")
   }
   if editable {
      _scratch_edit_text=gui.input_text("hexEdit","",_scratch_edit_text,"00-FF")
      _=gui.tooltip("Two hexadecimal digits; changes only this scratch byte")
   } else { gui.text_cell((narrow ? "Byte: " : "")+str.to_hex(current,2)) }
   def int proposed=editable ? _scratch_parse_hex_byte(_scratch_edit_text) : current
   def bool stale=editable && current!=_scratch_edit_before
   def bool can_apply=editable && !stale && proposed>=0 && proposed<=255 && proposed!=current
   gui.begin_disabled(!can_apply)
   if _action("applyByte","check","Apply","Apply scratch byte edit") && can_apply && _scratch_editable() {
      if load8(_scratch_mem,off,SCRATCH_BYTES)!=_scratch_edit_before {
         _set_error("Byte changed since editing; reload the draft first")
      } else {
         store8(_scratch_mem,proposed,off)
         store8(data,proposed,off)
         current=proposed
         _scratch_edit_before=proposed
         _scratch_edit_text=str.to_hex(proposed,2)
         _set_error("")
         _status="Edited scratch +0x"+str.to_hex(off,4)+" to "+_scratch_edit_text+"; scan history retained"
      }
   }
   gui.end_disabled()
   def bool pending=editable && (stale || proposed!=_scratch_edit_before)
   gui.begin_disabled(!pending)
   if _action("reloadByte","close","Cancel","Discard draft and reload current scratch byte",0.0,gui._item_h(),true) && pending {
      _scratch_edit_before=load8(_scratch_mem,off,SCRATCH_BYTES)&255
      _scratch_edit_text=str.to_hex(_scratch_edit_before,2)
      _set_error("")
      _status="Byte draft discarded"
   }
   gui.end_disabled()
   def int draft=_scratch_parse_hex_byte(_scratch_edit_text)
   def bool conflict=editable && current!=_scratch_edit_before
   def bool dirty=editable && draft!=_scratch_edit_before
   def str note=!editable ? "Read-only" : (conflict ? "Reload required" : (dirty ? "Pending: "+str.to_hex(current,2)+" → "+str.to_hex(draft,2) : "Live byte"))
   if !narrow { gui.text_cell(width>=px(450.0) ? note : "") }
   if conflict { gui.text_colored("The byte changed. Cancel the draft to reload it.","warn") }
   elif editable && draft<0 { gui.text_colored("Enter two hex digits (00-FF).","warn") }
   elif dirty && width<px(450.0) { gui.text_colored("Pending: "+str.to_hex(current,2)+" → "+str.to_hex(draft,2)+" | Apply or Cancel.","accent") }
}

fn _scratch_inspector(ptr data) {
   def int start=_scratch_start(_scratch_section),end=_scratch_end(_scratch_section)
   _scratch_offset=int(max(start,min(end-1,_scratch_offset)))
   gui.layout_row([0.0,px(48.0),px(48.0)],px(4.0))
   gui.text_cell(_scratch_name(_scratch_section)+" | +0x"+str.to_hex(_scratch_offset,4))
   gui.begin_disabled(_scratch_offset<=start)
   if _action("prevByte","back","<","Previous byte",0.0,gui._item_h(),true) { _scratch_offset-=1 }
   gui.end_disabled()
   gui.begin_disabled(_scratch_offset>=end-1)
   if _action("nextByte","forward",">","Next byte",0.0,gui._item_h(),true) { _scratch_offset+=1 }
   gui.end_disabled()
   def int off=_scratch_offset,a=int(_scratch_mem)+off,remain=end-off
   _focus_addr=a
   def bool watchable=_scratch_watch_valid(_scratch_section)
   gui.layout_row(watchable ? [0.0,px(36.0),px(36.0)] : [0.0,px(36.0)],px(4.0))
   gui.text_cell("0x"+str.to_hex(a,12))
   if _action("copyAddress","copy","Copy","Copy selected address",0.0,gui._item_h(),true) { copy_addr(a) }
   if watchable {
      def bool pinned=_scratch_watch_has(_scratch_section)
      if _action("watchField","pin","Watch",(pinned ? "Remove " : "Watch ")+_scratch_name(_scratch_section),0.0,gui._item_h(),true,pinned) {
         if pinned { _scratch_watch_remove(_scratch_section) }
         else { _scratch_watch_add(_scratch_section) }
      }
   }
   gui.text_colored(to_str(remain)+" bytes available in this section","text_dim")
   _scratch_byte_editor(data,off)
   gui.separator()
   gui.layout_row([min(px(110.0),gui.remaining_w()*0.37),0.0],px(4.0))
   gui.text_cell("Decode")
   _scratch_decoder=gui.combo_box("decoder","",SCRATCH_DECODERS,_scratch_decoder,0.0,8)
   if _scratch_decoder==0 {
      mut str ascii=""
      def int preview=remain<32 ? remain : 32
      for i in range(preview) {
         def int b=load8(data,off+i,SCRATCH_BYTES)&255
         if b==0 { break }
         ascii+=b>=32 && b<127 ? chr(b) : "."
      }
      gui.text_colored(ascii.len>0 ? "\""+ascii+"\"" : "(empty / zero byte)","accent")
      gui.text_colored("Printable ASCII preview; raw bytes below.","text_dim")
   } else {
      def int t=_scratch_decoder-1,n=ms.type_size(t)
      if n<=remain && n>0 {
         gui.text_colored(ms.read_value_text(a,t),"accent")
         gui.text_colored(to_str(SCRATCH_DECODERS.get(_scratch_decoder,"Value"))+" | "+to_str(n)+" bytes | native byte order","text_dim")
      } else { gui.text_colored("Not enough bytes for this type","warn") }
   }
   def int b=load8(data,off)&255
   gui.separator()
   gui.text_colored("Selected byte","accent")
   gui.text("Hex 0x"+str.to_hex(b,2)+"   Decimal "+to_str(b)+"   ASCII "+_char_text(b))
   gui.text("Binary  "+_scratch_binary(b))
   gui.separator()
   gui.text_colored("Bytes at this address","accent")
   def int preview_end=end<off+16 ? end : off+16
   _scratch_hex_grid(data,off,preview_end)
   gui.separator()
   if !gui.collapsing_header("otherTypes","Other interpretations",false) { return }
   def list types=[0,4,1,5,2,6,8,3,9,12]
   def bool wide=gui.remaining_w()>=px(410.0)
   mut int col=0
   for item in types {
      def int t=int(item),n=ms.type_size(t)
      if n>remain { continue }
      if wide && col%2==0 { gui.layout_row([0.0,0.0],px(6.0)) }
      if gui.selectable("interpret"+to_str(t),ms.type_name(t)+"  "+ms.read_value_text(a,t),_scratch_decoder==t+1,0.0,px(30.0)) { _scratch_decoder=t+1 }
      col+=1
   }
   gui.finish_layout_row()
}

fn draw_scratch_memory(f64 x,f64 y,f64 w,f64 h) {
   ;; Blocks, Watch, Hex and Inspect share a window but not a content origin.
   ;; Reset once on context changes, not while reading or editing a value.
   def str context=to_str(_scratch_memory_mode)+":"+(_scratch_memory_mode==0 ? to_str(_scratch_watch_view) : to_str(_scratch_section))
   if context!=_scratch_scroll_context {
      _=gui.reset_window_scroll("smem_scratch_memory")
      _scratch_scroll_context=context
   }
   if !_fixed_window("smem_scratch_memory",x,y,w,h,true) { return }
   if _scratch_memory_mode!=0 {
      gui.layout_row([min(px(76.0),w*0.24),0.0],px(4.0))
      gui.text_cell("Section")
      def int section=gui.combo_box("section","",SCRATCH_NAMES,_scratch_section,0.0,8)
      if section!=_scratch_section { _scratch_select_section(section) }
   }
   def ptr data=ms.read_bytes(int(_scratch_mem),SCRATCH_BYTES)
   if !data { gui.text_colored("Scratch read failed","danger") gui.end_window() return }
   if _scratch_memory_mode==0 { _scratch_blocks(data) }
   elif _scratch_memory_mode==1 {
      gui.layout_row([0.0,min(px(112.0),w*0.33)],px(4.0))
      gui.text_cell("Selected +0x"+str.to_hex(_scratch_offset,4)+" | "+str.to_hex(load8(data,_scratch_offset)&255,2))
      if _action("inspectSelected","inspector","Inspect","Inspect selected byte") { _scratch_memory_mode=2 }
      _scratch_byte_editor(data,_scratch_offset)
      _scratch_hex_grid(data,_scratch_start(_scratch_section),_scratch_end(_scratch_section))
   } else { _scratch_inspector(data) }
   free(data)
   _focus_pending=0
   gui.end_window()
}

;; ---- region panel ----------------------------------------------------------------

fn draw_regions(f64 x, f64 y, f64 w, f64 h) any {
   if !_fixed_window("smem_regions",x,y,w,h) { return 0 }
   gui.text_colored("Regions", "text_dim")
   if gui.selectable("all", "All enabled", _selected_region.len == 0, 0.0, 0.0) { _selected_region = "" }
   gui.begin_scroll_area("regions_scroll",gui.remaining_w(),max(1.0,gui.remaining_h()))
   mut int gi = 0
   while gi < _groups.len {
      mut any g = _groups.get(gi, 0)
      def str name = to_str(g.get("name", ""))
      gui.push_id("g" + to_str(gi))
      ;; Keep the tail of long paths, as much as the panel width holds.
      def int fit = max(8, int((w - px(90.0)) / (8.6 * _ui)))
      mut str short = name
      if name.len > fit { short = "..." + str.str_slice(name, name.len - fit + 3, name.len) }
      gui.layout_row([px(28.0), 0.0], px(2.0))
      def bool en = gui.checkbox("en", "", bool(g.get("enabled", true)))
      g["enabled"] = en
      ;; Clicking a name scans only that group (smem's selected region).
      if gui.selectable("pick", short + "  (" + to_str(g.get("regions", []).len) + ")", _selected_region == name, 0.0, 0.0) {
         if _selected_region == name { _selected_region = "" } else { _selected_region = name }
      }
      gui.tooltip(name)
      gui.pop_id()
      gi += 1
   }
   gui.end_scroll_area()
   gui.end_window()
   0
}

;; ---- results view -------------------------------------------------------------

fn _type_ink(int t) list {
   ;; Integers green, unsigned teal, floats violet, pointers/sizes amber.
   def str n = ms.type_name(t)
   if str.startswith(n, "Float") { return [0.74, 0.60, 1.0, 1.0] }
   if str.startswith(n, "UInt") { return [0.45, 0.85, 0.85, 1.0] }
   if n == "Pointer" || n == "Size" { return [0.98, 0.72, 0.35, 1.0] }
   if n == "Bool" { return [0.95, 0.55, 0.65, 1.0] }
   [0.55, 0.88, 0.55, 1.0]
}

fn draw_results(f64 x, f64 y, f64 w, f64 h) any {
   ;; A table: address | size | type | value | first bytes, one aligned column
   ;; each, with a fixed header and zebra rows.
   if !_fixed_window("smem_results",x,y,w,h) { return 0 }
   def int n = ms.count()
   def f64 row_h = max(px(20.0), min(px(32.0), floor((4.0 * _zoom + 16.0) * _ui)))
   def f64 available=max(1.0,gui.remaining_w()-px(18.0))
   def bool wide=available>=px(740.0)
   def bool sized=available>=px(440.0)
   def f64 c_addr=px(5.0)
   def f64 c_size=available*0.29
   def f64 c_type=available*(sized ? 0.39 : 0.43)
   def f64 c_val=available*(wide ? 0.52 : 0.72)
   def f64 c_bytes=available*0.75
   gui.spacer_px(px(24.0))
   def list hr = gui.last_item_rect()
   def f64 hx = float(hr.get(0, 0.0))
   def f64 hy = float(hr.get(1, 0.0))
   def list head_ink = gui.theme_color("text_dim")
   gui.paint_rect(hx, hy, available, px(22.0), gui.theme_color("header"))
   gui.paint_text(hx + c_addr, hy + px(4.0), "Address", head_ink, true)
   if sized { gui.paint_text(hx + c_size, hy + px(4.0), "Size", head_ink, true) }
   gui.paint_text(hx + c_type, hy + px(4.0), "Type", head_ink, true)
   gui.paint_text(hx + c_val, hy + px(4.0), "Value", head_ink, true)
   if wide { gui.paint_text(hx + c_bytes, hy + px(4.0), "Bytes", head_ink, true) }
   gui.set_scroll_area_content_hint("res_scroll", float(n) * row_h)
   gui.begin_scroll_area("res_scroll",gui.remaining_w(),max(1.0,gui.remaining_h()))
   def list origin = gui.last_item_rect()
   def f64 ox = float(origin.get(0, 0.0))
   def f64 oy = float(origin.get(1, 0.0))
   def f64 sy = gui.scroll_area_scroll_y()
   def f64 vh = gui.scroll_area_visible_h()
   def f64 bw = available
   def list mp = gui.mouse_xy()
   def f64 mx = float(mp.get(0, -1.0))
   def f64 my = float(mp.get(1, -1.0))
   def bool rclick = _rclick
   mut int first = int(floor(sy / row_h))
   if first < 0 { first = 0 }
   def int last = min(n, first + int(vh / row_h) + 2)
   def f64 text_dy = (row_h - px(15.0)) * 0.5
   def f64 sw = px(10.0)
   mut int hover = -1
   mut int i = first
   while i < last {
      def f64 ry = oy + float(i) * row_h
      def int a = ms.addr_at(i)
      def int t = ms.type_at(i)
      def int sz = ms.type_size(t)
      def ptr b = ms.read_bytes(a, sz)
      def bool hot = mx >= ox && mx < ox + bw && my >= ry && my < ry + row_h
      if hot { hover = i }
      mut list bg = gui.theme_color(i%2==0 ? "window" : "surface")
      if hot { bg = gui.theme_color("surface_hover") }
      gui.paint_rect(ox, ry, bw, row_h - 1.0, bg)
      if a == _focus_addr { gui.paint_rect(ox, ry, px(3.0), row_h - 1.0, [1.0, 0.75, 0.2, 1.0]) }
      gui.paint_text(ox + c_addr, ry + text_dy, "0x" + str.to_hex(a, 12), gui.theme_color("text_dim"), true)
      if sized { gui.paint_text(ox + c_size, ry + text_dy, to_str(sz) + " B", gui.theme_color("text_dim"), true) }
      gui.paint_text(ox + c_type, ry + text_dy, ms.type_name(t), _type_ink(t), true)
      if b {
         gui.paint_text(ox + c_val, ry + text_dy - px(1.0), ms.read_value_text(a, t), gui.theme_color("text"))
         ;; The value's bytes as small colored cells, low address first.
         mut int k = 0
         while wide && k < sz && k < 8 && c_bytes+float(k+1)*sw*2.4<=available {
            def int bv = load8(b, k) & 255
            def f64 cx = ox + c_bytes + float(k) * (sw * 2.4)
            gui.paint_rect(cx, ry + (row_h - sw * 1.6) * 0.5, sw * 2.2, sw * 1.6, _byte_color(bv))
            gui.paint_text(cx + px(2.0), ry + (row_h - sw * 1.6) * 0.5 + px(1.0), str.to_hex(bv, 2), _ink_for(bv), true)
            k += 1
         }
         free(b)
      } else {
         gui.paint_text(ox + c_val, ry + text_dy, "unreadable", [0.9, 0.4, 0.4, 1.0], true)
      }
      i += 1
   }
   gui.spacer_px(float(n) * row_h)
   if hover >= 0 {
      def int a = ms.addr_at(hover)
      if rclick { copy_addr(a) }
      _tooltip(mx, my, _value_lines(a, ms.type_name(ms.type_at(hover)) + " " + ms.value_text(hover)))
   }
   gui.end_scroll_area()
   gui.end_window()
   0
}

fn _value_lines(int a, str head) list {
   ;; The same bytes read as every type, for the hover card.
   mut list lines = ["0x" + str.to_hex(a, 16), head]
   if _scratch_active {
      def int remain=int(_scratch_mem)+SCRATCH_BYTES-a
      if a<int(_scratch_mem) || remain<=0 { return lines }
      if remain<8 {
         lines=lines.append("Scratch offset +0x"+str.to_hex(a-int(_scratch_mem),2))
         lines=lines.append("Right-click copies the address")
         return lines
      }
   }
   def ptr b = ms.read_bytes(a, 1)
   if b {
      def int bv = load8(b, 0) & 255
      free(b)
      lines = lines.append("byte 0x" + str.to_hex(bv, 2) + "  " + to_str(bv) + "  " + _char_text(bv))
   }
   lines = lines.append("i16 " + ms.read_value_text(a, 1) + "   i32 " + ms.read_value_text(a, 2))
   lines = lines.append("i64 " + ms.read_value_text(a, 3))
   lines = lines.append("f32 " + ms.read_value_text(a, 8) + "   f64 " + ms.read_value_text(a, 9))
   lines = lines.append("right-click copies the address")
   lines
}

mut any _tip_lines = []
mut f64 _tip_x = 0.0
mut f64 _tip_y = 0.0

fn _tooltip(f64 mx, f64 my, list lines) any {
   ;; Recorded here, drawn by draw_tooltip as the frame's last window, so no
   ;; view's text shows through it.
   _tip_lines = lines
   _tip_x = mx
   _tip_y = my
   0
}

fn draw_tooltip(f64 ww, f64 wh) any {
   if !is_list(_tip_lines) || _tip_lines.len == 0 { _hide("smem_tip") return 0 }
   def f64 tw = min(ww,px(430.0))
   def f64 th = min(wh,max(px(84.0), px(16.0) + px(20.0) * float(_tip_lines.len)))
   mut f64 x = _tip_x + px(18.0)
   mut f64 y = _tip_y + px(18.0)
   if x + tw > ww - px(4.0) { x = _tip_x - tw - px(12.0) }
   if y + th > wh - px(4.0) { y = wh - th - px(4.0) }
   if !_fixed_window("smem_tip",max(0.0,x),max(0.0,y),tw,th) { return 0 }
   mut int i = 0
   while i < _tip_lines.len {
      mut str role = "text"
      if i == 0 { role = "accent" }
      if i == _tip_lines.len - 1 { role = "text_dim" }
      gui.text_colored(to_str(_tip_lines.get(i, "")), role)
      i += 1
   }
   gui.end_window()
   _tip_lines = []
   0
}

;; ---- maps view -----------------------------------------------------------------
;; Per enabled group: a header row; when expanded, per region a label row, an
;; offset ruler and ceil(size / bytes_per_row) rows of bsz-pixel cells. Each
;; row starts with its address in a gutter; rows hold a multiple of 8 bytes
;; so columns line up. Only rows inside the visible band are read.

fn _is_expanded(str name) bool { is_dict(_expanded) && to_str(_expanded.get(name, "")) == "1" }

fn GROUP_H() f64 { px(26.0) }
fn REGION_H() f64 { px(36.0) }

fn _cell_size() f64 { max(3.0, min(px(34.0), floor(6.0 * _zoom * _ui))) }

fn _gutter(f64 bsz) f64 {
   if bsz >= px(10.0) { return px(132.0) }
   px(8.0)
}

fn _bytes_per_row(f64 aw, f64 bsz) int {
   def int fit = int(floor((aw - _gutter(bsz)) / bsz))
   max(8, (fit / 8) * 8)
}

fn _legend(f64 x, f64 y) any {
   def list items = [[0, "00"], [10, "01-1F ctrl"], [80, "20-7E text"], [200, "7F-FE high"], [255, "FF"]]
   mut f64 cx = x
   mut int i = 0
   while i < items.len {
      def list it = items.get(i, [0, ""])
      gui.paint_rect(cx, y + px(3.0), px(14.0), px(14.0), _byte_color(int(it.get(0, 0))))
      gui.paint_text(cx + px(19.0), y + px(3.0), to_str(it.get(1, "")), [0.66, 0.66, 0.72, 1.0], true)
      cx = cx + px(30.0) + px(8.2) * float(to_str(it.get(1, "")).len)
      i += 1
   }
   gui.paint_text(cx + px(10.0), y + px(3.0), "F11/F12 cell size   click a header to open it", [0.45, 0.45, 0.52, 1.0], true)
   0
}

fn draw_maps(f64 x, f64 y, f64 w, f64 h) any {
   if !_fixed_window("smem_maps",x,y,w,h) { return 0 }
   if !ms.attached() {
      gui.panel_state("empty", "Not attached", "Select a process above or enter a name or PID and press F1.")
      gui.end_window()
      return 0
   }
   def f64 bsz = _cell_size()
   def f64 aw = w - px(40.0)
   def f64 gut = _gutter(bsz)
   def int bpr = _bytes_per_row(aw, bsz)
   def bool show_hex = bsz >= px(20.0)
   gui.spacer_px(px(22.0))
   def list lr = gui.last_item_rect()
   _legend(float(lr.get(0, 0.0)), float(lr.get(1, 0.0)))
   ;; Content height.
   mut f64 total = 0.0
   mut int gi = 0
   while gi < _groups.len {
      def any g = _groups.get(gi, 0)
      gi += 1
      if !bool(g.get("enabled", true)) { continue }
      total = total + GROUP_H()
      if _is_expanded(to_str(g.get("name", ""))) {
         def any regs = g.get("regions", [])
         mut int ri = 0
         while ri < regs.len {
            def any r = regs.get(ri, 0)
            def int size = int(r.get(1, 0)) - int(r.get(0, 0))
            total = total + REGION_H() + float((size + bpr - 1) / bpr) * bsz
            ri += 1
         }
      }
   }
   gui.set_scroll_area_content_hint("maps_scroll", total)
   ;; F5: open the group holding the focus address and scroll to it.
   if _focus_pending == 1 { _focus_scroll(bpr, bsz, h - px(46.0)) }
   gui.begin_scroll_area("maps_scroll", w - px(16.0), h - px(46.0))
   def list origin = gui.last_item_rect()
   def f64 ox = float(origin.get(0, 0.0))
   def f64 oy = float(origin.get(1, 0.0))
   def f64 gx = ox + gut
   def f64 sy = gui.scroll_area_scroll_y()
   def f64 vh = gui.scroll_area_visible_h()
   def f64 top = oy + sy
   def f64 bottom = top + vh
   def list mp = gui.mouse_xy()
   def f64 mx = float(mp.get(0, -1.0))
   def f64 my = float(mp.get(1, -1.0))
   def bool lclick = _lclick
   def bool rclick = _rclick
   mut int hover_addr = -1
   mut f64 hover_x = 0.0
   mut f64 hover_y = 0.0
   mut f64 cy = oy
   gi = 0
   while gi < _groups.len {
      def any g = _groups.get(gi, 0)
      gi += 1
      if !bool(g.get("enabled", true)) { continue }
      def str name = to_str(g.get("name", ""))
      def bool open = _is_expanded(name)
      if cy + GROUP_H() >= top && cy <= bottom {
         def bool hot = mx >= ox && mx < ox + aw && my >= cy && my < cy + GROUP_H()
         mut list head_col = [0.12, 0.12, 0.15, 1.0]
         if hot { head_col = [0.20, 0.17, 0.29, 1.0] }
         gui.paint_rect(ox, cy + px(1.0), aw, GROUP_H() - px(3.0), head_col)
         mut str arrow = ">"
         if open { arrow = "v" }
         gui.paint_text(ox + px(10.0), cy + px(5.0), arrow + "  " + name, [0.90, 0.90, 0.95, 1.0])
         gui.paint_text(ox + aw - px(110.0), cy + px(6.0), to_str(g.get("regions", []).len) + " regions", [0.55, 0.55, 0.62, 1.0], true)
         if hot && lclick {
            mut str nv = "1"
            if open { nv = "" }
            _expanded[name] = nv
         }
      }
      cy = cy + GROUP_H()
      if !open { continue }
      def any regs = g.get("regions", [])
      mut int ri = 0
      while ri < regs.len {
         def any r = regs.get(ri, 0)
         ri += 1
         def int start = int(r.get(0, 0))
         def int size = int(r.get(1, 0)) - start
         def int rows = (size + bpr - 1) / bpr
         if cy + REGION_H() >= top && cy <= bottom {
            gui.paint_text(ox + px(6.0), cy + px(3.0), "0x" + str.to_hex(start, 0) + " - 0x" + str.to_hex(start + size, 0) + "    " + to_str(size / 1024) + " KiB", [0.62, 0.62, 0.70, 1.0], true)
            ;; Offset ruler: every column when the cells hold text, else every 8.
            mut int c = 0
            while c < bpr {
               if show_hex || c % 8 == 0 {
                  gui.paint_text(gx + float(c) * bsz + px(2.0), cy + px(20.0), "+" + str.to_hex(c, 0), [0.42, 0.42, 0.50, 1.0], true)
               }
               c += 1
            }
         }
         cy = cy + REGION_H()
         def f64 block_h = float(rows) * bsz
         if cy + block_h >= top && cy <= bottom {
            mut int r0 = int(floor((top - cy) / bsz))
            if r0 < 0 { r0 = 0 }
            mut int r1 = int(floor((bottom - cy) / bsz)) + 1
            if r1 > rows { r1 = rows }
            def int a0 = start + r0 * bpr
            def int len = min(size - r0 * bpr, (r1 - r0) * bpr)
            mut ptr b = 0
            if len > 0 { b = ms.read_bytes(a0, len) }
            ;; Row addresses: every row when they fit, otherwise every few rows.
            def int label_every = max(1, int(ceil(px(15.0) / bsz)))
            mut int row = r0
            while row < r1 {
               def f64 ry = cy + float(row) * bsz
               def int rstart = row * bpr
               def int rlen = int(min(bpr, size - rstart))
               if gut > px(20.0) && row % label_every == 0 {
                  def f64 label_dy = float(max(0.0, (bsz - px(15.0)) * 0.5))
                  gui.paint_text(ox + px(6.0), ry + label_dy, str.to_hex(start + rstart, 12), [0.50, 0.52, 0.60, 1.0], true)
               }
               mut int k = 0
               while k < rlen {
                  def f64 cx = gx + float(k) * bsz
                  if b {
                     def int bv = load8(b, (row - r0) * bpr + k) & 255
                     gui.paint_rect(cx, ry, bsz - 1.0, bsz - 1.0, _byte_color(bv))
                     if show_hex { gui.paint_text(cx + (bsz - px(16.0)) * 0.5, ry + (bsz - px(15.0)) * 0.5, str.to_hex(bv, 2), _ink_for(bv), true) }
                  } else {
                     gui.paint_rect(cx, ry, bsz - 1.0, bsz - 1.0, [0.22, 0.06, 0.06, 1.0])
                  }
                  k += 1
               }
               if my >= ry && my < ry + bsz && mx >= gx && mx < gx + float(rlen) * bsz {
                  def int col = int(floor((mx - gx) / bsz))
                  hover_addr = start + rstart + col
                  hover_x = gx + float(col) * bsz
                  hover_y = ry
               }
               if _focus_addr >= start + rstart && _focus_addr < start + rstart + rlen {
                  def f64 fx = gx + float(_focus_addr - start - rstart) * bsz
                  _outline(fx, ry, bsz - 1.0, [1.0, 0.75, 0.2, 1.0])
               }
               row += 1
            }
            if b { free(b) }
         }
         cy = cy + block_h
      }
   }
   gui.spacer_px(total)
   if hover_addr >= 0 {
      _outline(hover_x, hover_y, bsz - 1.0, [1.0, 1.0, 1.0, 1.0])
      if rclick { copy_addr(hover_addr) }
      _tooltip(mx, my, _value_lines(hover_addr, "region bytes"))
   }
   gui.end_scroll_area()
   gui.end_window()
   0
}

fn _outline(f64 x, f64 y, f64 s, list col) any {
   def f64 t = max(1.0, px(1.5))
   gui.paint_rect(x - t, y - t, s + t * 2.0, t, col)
   gui.paint_rect(x - t, y + s, s + t * 2.0, t, col)
   gui.paint_rect(x - t, y, t, s, col)
   gui.paint_rect(x + s, y, t, s, col)
   0
}

fn _focus_scroll(int bpr, f64 bsz, f64 vh) any {
   _focus_pending = 0
   mut f64 cy = 0.0
   mut int gi = 0
   while gi < _groups.len {
      def any g = _groups.get(gi, 0)
      gi += 1
      if !bool(g.get("enabled", true)) { continue }
      def str name = to_str(g.get("name", ""))
      def any regs = g.get("regions", [])
      mut int hit = -1
      mut int ri = 0
      while ri < regs.len {
         def any r = regs.get(ri, 0)
         if _focus_addr >= int(r.get(0, 0)) && _focus_addr < int(r.get(1, 0)) { hit = ri }
         ri += 1
      }
      cy = cy + GROUP_H()
      if hit >= 0 {
         _expanded[name] = "1"
         ri = 0
         while ri < hit {
            def any r = regs.get(ri, 0)
            cy = cy + REGION_H() + float((int(r.get(1, 0)) - int(r.get(0, 0)) + bpr - 1) / bpr) * bsz
            ri += 1
         }
         def any r = regs.get(hit, 0)
         def int row = (_focus_addr - int(r.get(0, 0))) / bpr
         def f64 at = cy + REGION_H() + float(row) * bsz
         gui.scroll_area_ensure_visible("maps_scroll", at - vh * 0.4, at + bsz, vh)
         return 0
      }
      if _is_expanded(name) {
         ri = 0
         while ri < regs.len {
            def any r = regs.get(ri, 0)
            cy = cy + REGION_H() + float((int(r.get(1, 0)) - int(r.get(0, 0)) + bpr - 1) / bpr) * bsz
            ri += 1
         }
      }
   }
   _set_error("0x" + str.to_hex(_focus_addr, 0) + " is not in an enabled mapping")
   0
}

;; ---- keys ----------------------------------------------------------------------

fn on_key(int k, int mods=0) any {
   def bool typing = gui.wants_keyboard()
   if (mods & keyc.MOD_CONTROL) != 0 {
      if k == keyc.KEY_EQUAL || k == keyc.KEY_KP_ADD { _ui_user = float(clamp(_ui_user * 1.15, 0.75, 3.0)) return 0 }
      if k == keyc.KEY_MINUS || k == keyc.KEY_KP_SUBTRACT { _ui_user = float(clamp(_ui_user / 1.15, 0.75, 3.0)) return 0 }
      if k == keyc.KEY_0 { _ui_user = 1.0 return 0 }
   }
   if !_session_ready && !_scratch_active { return 0 }
   if gui.any_popup_open() { return 0 }
   if !ms.attached() {
      if k==keyc.KEY_F1 && !_managed { do_attach_query() }
      return 0
   }
   if (mods & keyc.MOD_CONTROL) != 0 {
      if k == keyc.KEY_S { do_save() return 0 }
      if _scratch_active && !gui.editing_text() && k==keyc.KEY_E { _scratch_toggle_edits() return 0 }
      if _scratch_active && !gui.editing_text() && k>=keyc.KEY_1 && k<=keyc.KEY_6 {
         _scratch_open_workspace(k-keyc.KEY_1)
         return 0
      }
      return 0
   }
   if !typing && k == keyc.KEY_S { _show_scan = !_show_scan }
   if !_scratch_active {
      if !typing && k == keyc.KEY_R { _show_regions = !_show_regions }
      if !typing && k == keyc.KEY_W { _only_writable = !_only_writable _status = _filter_note() }
      if !typing && k == keyc.KEY_H { _only_shared = !_only_shared _status = _filter_note() }
   }
   if k == keyc.KEY_F1 {
      if ms.attached() { do_detach() } else { do_attach_query() }
   }
   if k == keyc.KEY_F2 { _search_current() }
   if k == keyc.KEY_F3 { do_previous() }
   if k == keyc.KEY_F4 { do_reset() }
   if k == keyc.KEY_F5 { do_focus() }
   if k == keyc.KEY_F7 { do_lock_toggle() }
   if k == keyc.KEY_F8 { do_scan("Changed") }
   if k == keyc.KEY_F9 { do_scan("Increased") }
   if k == keyc.KEY_F10 { do_scan("Decreased") }
   if k == keyc.KEY_F11 { _zoom = float(clamp(_zoom / 1.25, 0.5, 16.0)) }
   if k == keyc.KEY_F12 { _zoom = float(clamp(_zoom * 1.25, 0.5, 16.0)) }
   0
}

fn pump_events() any {
   ;; Keys and clicks drive smem; every event also goes to the toolkit.
   _lclick = false
   _rclick = false
   mut any e = window.check_event(_win)
   while !is_nil(e) && !(is_int(e) && int(e) == 0) {
      def int typ = window.event_type(e)
      def any data = window.event_data(e)
      if typ == keyc.EVENT_KEY_PRESSED { on_key(int(data.get("key", 0)), int(data.get("mod", data.get("mods", 0)))) }
      if typ == keyc.EVENT_MOUSE_BUTTON_PRESSED {
         def int b = int(data.get("button", 0))
         if b == 0 { _lclick = true }
         if b == 1 { _rclick = true }
      }
      gui.feed_event(typ, data)
      e = window.check_event(_win)
   }
   0
}

;; ---- headless commands (EdenScan-style) --------------------------------------

def CLI_COMMANDS = ["regions", "scan", "next", "list", "read", "write", "freeze", "shell", "-i"]

fn _cli_results_text() str {
   ;; One "0xADDR TYPE VALUE" line per current result.
   def int n = ms.count()
   mut out = str.Builder(max(64, n * 24))
   mut int i = 0
   while i < n {
      out = str.builder_append(out, "0x" + str.to_hex(ms.addr_at(i), 0) + " " + ms.type_name(ms.type_at(i)) + " " + ms.value_text(i) + "\n")
      i += 1
   }
   def str text = str.builder_to_str(out)
   str.builder_free(out)
   text
}

fn _cli_opt(list av, int from, str name, str dflt) str {
   ;; Value after --name, or dflt.
   mut int i = from
   while i + 1 < av.len {
      if to_str(av.get(i, "")) == name { return to_str(av.get(i + 1, dflt)) }
      i += 1
   }
   dflt
}

fn _cli_flag(list av, int from, str name) bool {
   mut int i = from
   while i < av.len {
      if to_str(av.get(i, "")) == name { return true }
      i += 1
   }
   false
}

fn _cli_pos(list av, int from, int k) str {
   ;; k-th positional argument after `from`, skipping --options and their values.
   mut int i = from
   mut int seen = 0
   while i < av.len {
      def str a = to_str(av.get(i, ""))
      if str.startswith(a, "--") {
         i += (a == "--writable" || a == "--shared") ? 1 : 2
         continue
      }
      if seen == k { return a }
      seen += 1
      i += 1
   }
   ""
}

fn _cli_addr(str t) int {
   ;; Hex with or without 0x.
   def str h = (str.startswith(t, "0x") || str.startswith(t, "0X")) ? str.str_slice(t, 2, t.len) : t
   if h.len == 0 || !ms.parse_value("hex:" + h) { return -1 }
   ms.parsed_int()
}

fn _cli_type(list av, int from, str dflt) int {
   def str tn = _cli_opt(av, from, "--type", dflt)
   def int t = ms.type_index(tn)
   if t < 0 { print("smem: unknown type " + tn + " (one of " + str.join(ms.TYPE_NAMES, ", ") + ")") }
   t
}

fn _cli_attach(str ps) bool {
   def int p = _parse_pid(ps)
   if p <= 0 { print("smem: bad pid '" + ps + "'") return false }
   if !ms.attach(p) { print("smem: " + ms.last_error()) return false }
   true
}

fn _cli_regions(int p, bool writable, bool shared, str only) list {
   mut out = []
   def any groups = ms.load_maps(p)
   mut int gi = 0
   while gi < groups.len {
      def any g = groups.get(gi, 0)
      gi += 1
      if only.len > 0 && str.find(to_str(g.get("name", "")), only) < 0 { continue }
      def any regs = g.get("regions", [])
      mut int ri = 0
      while ri < regs.len {
         def any r = regs.get(ri, 0)
         ri += 1
         if writable && !ms.region_writable(r) { continue }
         if shared && !ms.region_shared(r) { continue }
         out = out.append(r)
      }
   }
   out
}

fn _cli_num(str text, bool fl) f64 {
   ;; Numeric value of a formatted value (int or float); NaN-free: 0 when unparsable.
   if !ms.parse_value(text) { return 0.0 }
   def bool pf = str.startswith(ms.type_name(ms.parsed_type()), "Float")
   pf ? float(ms.parsed_float()) : float(ms.parsed_int())
}

fn _cli_same(f64 a, f64 b, bool fl) bool {
   if !fl { return a == b }
   def f64 d = a - b
   def f64 m = max(1.0, max(a < 0.0 ? -a : a, b < 0.0 ? -b : b))
   (d < 0.0 ? -d : d) <= 1.0e-6 * m
}

fn _cli_print_some(str text, int n) any {
   ;; Print the lines when there are few, as EdenScan does.
   if n > 0 && n <= 20 { print(str.strip(text)) }
   0
}

fn _cli_save(str file, str text) bool {
   if file.len == 0 { return true }
   if is_err(file_write(file, text)) { print("smem: cannot write " + file) return false }
   true
}

;; ---- interactive shell (scanmem-style) ----------------------------------------

def SHELL_HELP = "  pid N              attach to process N
  lregions           list scannable regions with ids
  dregion [!]ID,...  disable regions (! re-enables); dregion all / !all
  option type T      value type for scans: Auto Int8..UInt64 Float32 Float64 ...
  option filter F    regions: all | writable | shared
  N                  exact scan for N (first scan or narrow the results)
  = [N]  != [N]      unchanged / changed since the last scan (= N is exact)
  > [N]  < [N]       increased / decreased (with N: greater / less or equal steps)
  + N    - N         increased by N / decreased by N
  snapshot           record every byte, then narrow with = != > <
  undo  reset        go back one scan level / drop all levels
  list [N]           show the first N results (default 20)
  count              number of results
  set [ID] V         write V to every result, or to result ID
  read ADDR [T]      read one value (default Int32)
  write ADDR V [T]   write one value
  dump ADDR LEN      hex dump
  freeze ADDR V [MS] [T]  rewrite V every MS ms until 100 writes or Ctrl+C
  save FILE          write the results as 0xADDR TYPE VALUE lines
  help  exit"

mut str _sh_type = "Auto"
mut str _sh_filter = "all"
mut any _sh_off = nil

fn _cli_readline() str {
   ;; One line from stdin without the newline; "\x04" at end of input.
   def ptr b = malloc(1)
   mut out = str.Builder(64)
   mut bool got = false
   while true {
      def res = sys.sys_read(0, b, 1)
      if is_err(res) || unwrap(res) <= 0 { break }
      got = true
      def int c = load8(b, 0) & 255
      if c == 10 { break }
      if c != 13 { out = str.builder_append(out, chr(c)) }
   }
   free(b)
   def str line = str.builder_to_str(out)
   str.builder_free(out)
   (!got && line.len == 0) ? "\x04" : line
}

fn _sh_regions() list {
   def list all = _cli_regions(ms.pid(), _sh_filter == "writable", _sh_filter == "shared", "")
   mut out = []
   mut int i = 0
   while i < all.len {
      if !(is_dict(_sh_off) && int(_sh_off.get(to_str(i), 0)) == 1) { out = out.append(all.get(i, 0)) }
      i += 1
   }
   out
}

fn _sh_scan(str mode, str value) any {
   if !ms.attached() { print("attach first: pid N") return 0 }
   def list regs = ms.depth() == 0 ? _sh_regions() : []
   if ms.depth() == 0 && regs.len == 0 { print("no enabled region") return 0 }
   def int t0 = ticks_ms()
   if !ms.scan(regs, value, mode, _sh_type) { print("error: " + ms.last_error()) return 0 }
   if ms.is_snapshot() { print("snapshot: " + to_str(ms.snapshot_bytes() / 1024) + " KiB (" + to_str(ticks_ms() - t0) + " ms)") }
   else { print("info: " + to_str(ms.count()) + " matches" + (ms.truncated() ? " (limit reached)" : "") + " (" + to_str(ticks_ms() - t0) + " ms)") }
   0
}

fn _sh_list(int n) any {
   def int c = ms.count()
   mut int i = 0
   while i < c && i < n {
      print("[" + to_str(i) + "] 0x" + str.to_hex(ms.addr_at(i), 0) + " " + ms.type_name(ms.type_at(i)) + " " + ms.value_text(i))
      i += 1
   }
   if c > n { print("... " + to_str(c - n) + " more") }
   0
}

fn _sh_dump(int addr, int len) any {
   mut int n = len
   if n < 1 { n = 1 }
   if n > 65536 { n = 65536 }
   def ptr b = ms.read_bytes(addr, n)
   if !b { print("error: cannot read 0x" + str.to_hex(addr, 0)) return 0 }
   mut int o = 0
   while o < n {
      mut str hex = ""
      mut str asc = ""
      mut int k = 0
      while k < 16 && o + k < n {
         def int v = load8(b, o + k) & 255
         hex = hex + (v < 16 ? "0" : "") + str.to_hex(v, 0) + " "
         asc = asc + ((v >= 32 && v < 127) ? chr(v) : ".")
         k += 1
      }
      while k < 16 { hex = hex + "   " k += 1 }
      print("0x" + str.to_hex(addr + o, 0) + "  " + hex + " " + asc)
      o += 16
   }
   free(b)
   0
}

fn _sh_type_of(str tn, str dflt) int {
   def int t = ms.type_index(tn.len > 0 ? tn : dflt)
   if t < 0 { print("unknown type " + tn) }
   t
}

fn cli_shell(int start_pid) int {
   _sh_off = dict(16)
   if start_pid > 0 && !ms.attach(start_pid) { print("error: " + ms.last_error()) }
   print("smem shell: `help` lists commands")
   while true {
      def str prompt = to_str(ms.attached() ? ms.count() : 0) + "> "
      sys.sys_write(1, cptr(prompt), prompt.len)
      def str line = str.strip(_cli_readline())
      if line == "\x04" { print("") break }
      if line.len == 0 { continue }
      def list w = line.split(" ")
      def str c = to_str(w.get(0, ""))
      def str a1 = to_str(w.get(1, ""))
      def str a2 = to_str(w.get(2, ""))
      def str a3 = to_str(w.get(3, ""))
      if c == "exit" || c == "quit" || c == "q" { break }
      elif c == "help" || c == "?" { print(SHELL_HELP) }
      elif c == "pid" {
         def int p = _parse_pid(a1)
         ms.lock_stop() ms.reset() _sh_off = dict(16)
         if p > 0 && ms.attach(p) { print("attached to " + to_str(p) + " " + _comm(p)) } else { print("error: " + ms.last_error()) }
      }
      elif !ms.attached() { print("attach first: pid N") }
      elif c == "lregions" {
         def list all = _cli_regions(ms.pid(), _sh_filter == "writable", _sh_filter == "shared", "")
         mut int i = 0
         while i < all.len {
            def any r = all.get(i, 0)
            def int lo, hi = int(r.get(0, 0)), int(r.get(1, 0))
            def str off = int(_sh_off.get(to_str(i), 0)) == 1 ? " (disabled)" : ""
            print("[" + to_str(i) + "] 0x" + str.to_hex(lo, 0) + " " + to_str((hi - lo) / 1024) + " KiB " + to_str(r.get(2, "")) + off)
            i += 1
         }
      }
      elif c == "dregion" {
         mut str spec = a1
         def bool on = str.startswith(spec, "!")
         if on { spec = str.str_slice(spec, 1, spec.len) }
         if spec == "all" {
            def int n = _cli_regions(ms.pid(), _sh_filter == "writable", _sh_filter == "shared", "").len
            mut int i = 0
            while i < n { _sh_off[to_str(i)] = on ? 0 : 1 i += 1 }
         } else {
            def list ids = spec.split(",")
            mut int i = 0
            while i < ids.len { _sh_off[to_str(_parse_pid(to_str(ids.get(i, ""))))] = on ? 0 : 1 i += 1 }
         }
         print(on ? "enabled" : "disabled")
      }
      elif c == "option" {
         if a1 == "type" && ms.type_index(a2) >= 0 || a1 == "type" && a2 == "Auto" { _sh_type = a2 print("type " + a2) }
         elif a1 == "filter" && (a2 == "all" || a2 == "writable" || a2 == "shared") { _sh_filter = a2 print("filter " + a2 + " (applies to the next first scan)") }
         else { print("option type <" + str.join(ms.TYPE_NAMES, "|") + "|Auto> | option filter <all|writable|shared>") }
      }
      elif c == "snapshot" { if ms.depth() > 0 { print("reset first") } else { _sh_scan("Changed", "") } }
      elif c == "=" { _sh_scan(a1.len > 0 ? "Exact" : "Unchanged", a1) }
      elif c == "!=" { _sh_scan("Changed", a1) }
      elif c == ">" { _sh_scan(a1.len > 0 ? "Increased or Greater" : "Increased", a1) }
      elif c == "<" { _sh_scan(a1.len > 0 ? "Decreased or Less" : "Decreased", a1) }
      elif c == "+" { _sh_scan("Increased by", a1) }
      elif c == "-" { _sh_scan("Decreased by", a1) }
      elif c == "undo" { if ms.previous() { print(to_str(ms.count()) + " results") } else { print("nothing to undo") } }
      elif c == "reset" { ms.lock_stop() ms.reset() print("reset") }
      elif c == "count" { print(to_str(ms.count())) }
      elif c == "list" { _sh_list(a1.len > 0 ? _parse_pid(a1) : 20) }
      elif c == "set" {
         def bool one = a2.len > 0
         def bool ok = one ? ms.set_one(_parse_pid(a1), a2) : ms.set_all(a1)
         print(ok ? "ok" : "error: " + ms.last_error())
      }
      elif c == "read" {
         def int t = _sh_type_of(a2, "Int32")
         def int ad = _cli_addr(a1)
         if t >= 0 && ad >= 0 { print("0x" + str.to_hex(ad, 0) + " " + ms.type_name(t) + " " + ms.read_value(ad, t)) }
      }
      elif c == "write" {
         def int t = _sh_type_of(a3, "Int32")
         def int ad = _cli_addr(a1)
         if t >= 0 && ad >= 0 { print(ms.write_value(ad, a2, t) ? "ok" : "error: " + ms.last_error()) }
      }
      elif c == "dump" { _sh_dump(_cli_addr(a1), a2.len > 0 ? _parse_pid(a2) : 64) }
      elif c == "freeze" {
         def int t = _sh_type_of(to_str(w.get(4, "")), "Int32")
         def int ad = _cli_addr(a1)
         def int every = a3.len > 0 ? max(1, _parse_pid(a3)) : 100
         mut int k = 0
         ;; ny-fmt: accept NYAUD1107 reason t is an immutable type id; k bounds and counts the writes.
         while t >= 0 && ad >= 0 && k < 100 {
            if !ms.write_value(ad, a2, t) { print("error: " + ms.last_error()) break }
            msleep(every)
            k += 1
         }
         print("freeze done (" + to_str(k) + " writes)")
      }
      elif c == "save" { print(_cli_save(a1, _cli_results_text()) ? "saved " + to_str(ms.count()) + " results" : "save failed") }
      elif _cli_addr(c) >= 0 && ms.parse_value(c) { _sh_scan("Exact", c) }
      else { print("unknown command '" + c + "' (help)") }
   }
   ms.detach_process()
   0
}

fn cli_main(list av) int {
   ;; Returns -1 when av holds no command (the window runs instead).
   mut int ci = -1
   mut int i = 1
   while i < av.len {
      def str w0 = to_str(av.get(i, ""))
      mut int c = 0
      while c < CLI_COMMANDS.len {
         if to_str(CLI_COMMANDS.get(c, "")) == w0 { ci = i }
         c += 1
      }
      if ci >= 0 { break }
      i += 1
   }
   if ci < 0 { return -1 }
   def str cmd = to_str(av.get(ci, ""))
   def int a = ci + 1
   if cmd == "shell" || cmd == "-i" { return cli_shell(_parse_pid(_cli_pos(av, a, 0))) }
   if cmd == "list" {
      def res = file_read(_cli_pos(av, a, 0))
      if is_err(res) { print("smem: cannot read " + _cli_pos(av, a, 0)) return 1 }
      print(str.strip(to_str(unwrap(res))))
      return 0
   }
   if !_cli_attach(_cli_pos(av, a, 0)) { return 1 }
   def int p = ms.pid()
   def bool w = _cli_flag(av, a, "--writable")
   def bool sh = _cli_flag(av, a, "--shared")
   if cmd == "regions" {
      def list regs = _cli_regions(p, w, sh, _cli_opt(av, a, "--region", ""))
      mut int total = 0
      mut int k = 0
      while k < regs.len {
         def any r = regs.get(k, 0)
         def int lo, hi = int(r.get(0, 0)), int(r.get(1, 0))
         total += hi - lo
         print("0x" + str.to_hex(lo, 0) + "-0x" + str.to_hex(hi, 0) + " " + to_str(r.get(2, "")) + " " + to_str((hi - lo) / 1024) + " KiB")
         k += 1
      }
      print(to_str(regs.len) + " regions, " + to_str(total / 1024) + " KiB")
      return 0
   }
   if cmd == "scan" {
      def int t = _cli_type(av, a, "Auto")
      if t < 0 && _cli_opt(av, a, "--type", "Auto") != "Auto" { return 2 }
      def list regs = _cli_regions(p, w, sh, _cli_opt(av, a, "--region", ""))
      if regs.len == 0 { print("smem: no region matches the filters") return 1 }
      if !ms.scan(regs, _cli_pos(av, a, 1), "Exact", _cli_opt(av, a, "--type", "Auto")) { print("smem: " + ms.last_error()) return 1 }
      def str text = _cli_results_text()
      print(to_str(ms.count()) + " candidates" + (ms.truncated() ? " (stopped at the limit)" : ""))
      _cli_print_some(text, ms.count())
      return _cli_save(_cli_opt(av, a, "--out", ""), text) ? 0 : 1
   }
   if cmd == "next" {
      def str inf = _cli_opt(av, a, "--in", "")
      def res = file_read(inf)
      if is_err(res) { print("smem: next needs --in FILE from scan") return 1 }
      def str how = str.lower(_cli_pos(av, a, 1))
      def bool rel = how == "changed" || how == "unchanged" || how == "increased" || how == "decreased"
      mut out = str.Builder(4096)
      mut int kept = 0
      def lines = to_str(unwrap(res)).split("\n")
      mut int li = 0
      while li < lines.len {
         def parts = str.strip(to_str(lines.get(li, ""))).split(" ")
         li += 1
         if parts.len < 2 { continue }
         def int addr = _cli_addr(to_str(parts.get(0, "")))
         def int t = ms.type_index(to_str(parts.get(1, "")))
         if addr < 0 || t < 0 { continue }
         def str cur = ms.read_value(addr, t)
         if cur == "??" { continue }
         def bool fl = str.startswith(ms.type_name(t), "Float")
         def f64 now = _cli_num(cur, fl)
         mut bool keep = false
         if rel {
            def f64 was = _cli_num(to_str(parts.get(2, "")), fl)
            if how == "changed" { keep = !_cli_same(now, was, fl) }
            elif how == "unchanged" { keep = _cli_same(now, was, fl) }
            elif how == "increased" { keep = now > was && !_cli_same(now, was, fl) }
            else { keep = now < was && !_cli_same(now, was, fl) }
         } else {
            keep = _cli_same(now, _cli_num(how, fl), fl)
         }
         if keep {
            out = str.builder_append(out, to_str(parts.get(0, "")) + " " + to_str(parts.get(1, "")) + " " + cur + "\n")
            kept += 1
         }
      }
      def str text = str.builder_to_str(out)
      str.builder_free(out)
      print(to_str(kept) + " candidates")
      _cli_print_some(text, kept)
      return _cli_save(_cli_opt(av, a, "--out", inf), text) ? 0 : 1
   }
   def int addr = _cli_addr(_cli_pos(av, a, 1))
   if addr < 0 { print("smem: bad address '" + _cli_pos(av, a, 1) + "'") return 2 }
   def int t = _cli_type(av, a, "Int32")
   if t < 0 { return 2 }
   if cmd == "read" {
      def str v = ms.read_value(addr, t)
      print("0x" + str.to_hex(addr, 0) + " " + ms.type_name(t) + " " + v)
      return v == "??" ? 1 : 0
   }
   def str value = _cli_pos(av, a, 2)
   if !ms.write_value(addr, value, t) { print("smem: " + ms.last_error()) return 1 }
   if cmd == "write" { print("wrote " + value + " at 0x" + str.to_hex(addr, 0)) return 0 }
   ;; freeze: rewrite every --every ms; --for MS stops (otherwise until killed).
   def int every = max(1, _parse_pid(_cli_opt(av, a, "--every", "100")))
   def int dur = _parse_pid(_cli_opt(av, a, "--for", "0"))
   print("freezing 0x" + str.to_hex(addr, 0) + " at " + value + " every " + to_str(every) + " ms" + (dur > 0 ? " for " + to_str(dur) + " ms" : " (Ctrl+C stops)"))
   def int t0 = ticks_ms()
   ;; ny-fmt: accept NYAUD1107 reason elapsed monotonic time bounds positive durations; nonpositive duration intentionally runs until interruption.
   while dur <= 0 || ticks_ms() - t0 < dur {
      if !ms.write_value(addr, value, t) { print("smem: " + ms.last_error()) return 1 }
      msleep(every)
   }
   0
}

;; ---- main ----------------------------------------------------------------------

fn main() int {
   mut int start_pid = 0
   mut int rc = 0
   def av = args.args()
   def bool launch_mode = to_str(av.get(1, "")) == "--launch"
   def bool pick_mode = to_str(av.get(1, "")) == "--pick"
   mut list launch_argv = []
   if launch_mode {
      mut int j = 2
      while j < av.len {
         launch_argv = launch_argv.append(to_str(av.get(j, "")))
         j += 1
      }
      if launch_argv.len == 0 { print("Usage: smem --launch /absolute/path/to/program [args...]") return 2 }
   }
   mut int i = av.len - 1
   while i >= 1 {
      def int p = _parse_pid(to_str(av.get(i, "")))
      if p > 0 {
         start_pid = p
         break
      }
      i -= 1
   }
   def int cli_rc = launch_mode ? -1 : cli_main(av)
   if cli_rc >= 0 { return cli_rc }
   if common.env_truthy("NY_UI_HEADLESS") { gfx.set_backend_type(gfx.BACKEND_MOCK) }
   else {
      gfx.apply_backend_env()
      if !launch_mode { gfx.apply_backend_argv() }
   }
   _win = gfx.init_window(1180, 760, "smem", keyc.WINDOW_CENTER | keyc.WINDOW_FOCUS_ON_SHOW, false, true, 1)
   if !_win {
      print("smem: no window: " + gfx.window_error())
      return 1
   }
   window.set_exit_key(_win, keyc.KEY_NULL)
   gui.set_enabled(true)
   def str scale_env = common.env_trim("NY_UI_SCALE")
   if scale_env.len > 0 { _ui_user = float(clamp(float(str.atof(scale_env)), 0.75, 3.0)) }
   update_scale()
   _expanded = dict(64)
   _managed=launch_mode
   if !launch_mode && !pick_mode && start_pid<=0 { _=_scratch_begin() }
   ;; Headless runs (CI) draw a couple of frames unless a replay drives them.
   def int backend = gfx.get_backend_type()
   def int mock = gfx.BACKEND_MOCK
   def bool headless = backend == mock && !common.env_truthy("NYTRIX_UI_REPLAY")
   gui.set_headless_input(backend==mock)
   def int delay=auto_dump_delay_frames(3)
   mut bool dumped=false
   mut int failures=0
   mut int frames = 0
   while !gfx.window_should_close(_win) {
      if headless && frames >= 2 { break }
      pump_events()
      update_scale()
      if _managed && session.active() && !session.poll() {
         _groups = []
         _expanded = dict(64)
         _focus_pending = 0
         _set_error(session.last_error())
      }
      def bool was_locked = ms.lock_active()
      ms.lock_tick()
      if was_locked && !ms.lock_active() { _set_error(ms.last_error()) _status = "lock stopped" }
      if !gfx.begin_frame_clear(gui.theme_color("window")) {
         failures+=1
         if failures>=180 { rc=1 break }
         msleep(16)
         continue
      }
      failures=0
      def fb = gfx.framebuffer_size_f64(1180, 760)
      mut f64 ww = max(1.0, float(fb.get(0, 1180)))
      mut f64 wh = max(1.0, float(fb.get(1, 760)))
      if backend==int(gfx.BACKEND_VK) {
         def int actual_w=vk.get_swapchain_width(),actual_h=vk.get_swapchain_height()
         if actual_w>0 && actual_h>0 { ww=float(actual_w) wh=float(actual_h) }
      }
      gui.prepare_input(_win, ww, wh)
      gfx.set_ortho_2d(0.0, ww, 0.0, wh)
      gui.begin_frame(0, _font, ww, wh,gfx.get_delta_time())
      if !_session_ready && !_scratch_active {
         _hide("smem_top") _hide("smem_scratch") _hide("smem_scratch_memory") _hide("smem_results") _hide("smem_text_results") _hide("smem_maps") _hide("smem_tip")
         if draw_welcome(ww,wh,launch_mode,to_str(launch_argv.get(0,""))) {
            _session_ready=true
            if launch_mode {
               if !session.start(launch_argv,_allow_edits) {
                  _set_error(session.last_error())
                  rc=1
               } else {
                  _groups=ms.load_maps(ms.pid())
                  _proc_name=_comm(ms.pid())
                  _status="Managed debug target · PID "+to_str(ms.pid())
               }
            } else {
               refresh_pids()
               if start_pid>0 { _pid_query=to_str(start_pid) do_attach(start_pid) }
            }
         }
      } else {
         _hide("smem_welcome")
         if !ms.attached() {
            _hide("smem_top") _hide("smem_regions") _hide("smem_results") _hide("smem_maps") _hide("smem_tip") _hide("smem_scratch") _hide("smem_text_results") _hide("smem_scratch_memory")
            if _managed {
               if _fixed_window("smem_managed",0.0,0.0,ww,wh,true) {
                  gui.text_colored("Managed debugging session","accent")
                  _status_line()
                  gui.panel_state(_error.len>0 ? "error" : "empty","No active managed target","Close this window and launch your program again.",px(100.0))
                  gui.end_window()
               }
            } else { _process_picker(ww,wh) }
         } else {
            _hide("smem_processes")
            def f64 top=draw_topbar(ww)
            if ms.attached() {
               def f64 body_h=max(1.0,wh-top)
               mut f64 left=0.0,body_y=top,view_h=body_h
               def bool compact=ww<px(780.0)
               if _scratch_active {
                  _hide("smem_regions")
                  _hide("smem_maps")
                  if !compact { left=float(min(px(310.0),ww*0.36)) draw_scratch(0.0,body_y,left,view_h) }
               } else {
                  _hide("smem_scratch")
                  _hide("smem_scratch_memory")
                  left=float(_show_regions && ww>=px(620.0) ? min(px(260.0),ww*0.30) : 0.0)
                  if left>0.0 { draw_regions(0.0,top,left,body_h) }
                  else { _hide("smem_regions") }
               }
               if _scratch_active {
                  if compact && _scratch_view!=3 { _hide("smem_scratch") }
                  if _scratch_view==3 {
                     _hide("smem_results") _hide("smem_text_results") _hide("smem_scratch_memory")
                     draw_scratch(0.0,body_y,ww,view_h)
                  } elif _scratch_view==0 {
                     _hide("smem_results") _hide("smem_text_results")
                     draw_scratch_memory(left,body_y,ww-left,view_h)
                  } elif _scratch_view==2 {
                     _hide("smem_results") _hide("smem_scratch_memory")
                     draw_scratch_text_results(left,body_y,ww-left,view_h)
                  } else {
                     _hide("smem_text_results") _hide("smem_scratch_memory")
                     draw_scratch_numeric_results(left,body_y,ww-left,view_h)
                  }
               } else {
                  _hide("smem_text_results")
                  if ms.count()>0 { _hide("smem_maps") draw_results(left,body_y,ww-left,view_h) }
                  else { _hide("smem_results") draw_maps(left,body_y,ww-left,view_h) }
               }
               draw_tooltip(ww,wh)
            }
         }
      }
      gui.end_frame()
      _=auto_dump_pre_frame(dumped,frames,delay)
      gfx.end_frame()
      frames += 1
      dumped=auto_dump_post_frame(_win,dumped,frames,delay,"build/cache/fb/ui/smem.png")
      if common.env_truthy("NYTRIX_UI_REPLAY") {
         print("NYTRIX_UI_STATE frame="+to_str(frames)+" consent="+to_str(_session_ready)+" pids="+to_str(_pid_items.len)+" attached="+to_str(ms.attached())+" writable="+to_str(ms.can_write())+" results="+to_str(ms.count())+" focus="+gui.focused_id())
         if _scratch_active { print("SMEM_SCRATCH frame="+to_str(frames)+" a="+to_str(load32(_scratch_mem,0))+" b="+to_str(load32(_scratch_mem,16))+" float="+str.to_fixed(float(load32_f32(_scratch_mem,32)),2)+" flag="+to_str(load8(_scratch_mem,48))+" text_matches="+to_str(_scratch_matches.len)+" level="+to_str(ms.depth())+" matches="+to_str(ms.count())+" self="+to_str(ms.pid()==pid())) }
         if _scratch_active { print("SMEM_INSPECT frame="+to_str(frames)+" page="+to_str(_scratch_view)+" mode="+to_str(_scratch_memory_mode)+" section="+to_str(_scratch_section)+" offset="+to_str(_scratch_offset)+" decoder="+to_str(_scratch_decoder)+" scope="+to_str(_scratch_scope)) }
         if _scratch_active { print("SMEM_WATCH frame="+to_str(frames)+" open="+to_str(_scratch_watch_view)+" fields="+to_str(_scratch_watch_count())+" changed="+to_str(_scratch_watch_changes())+" filter="+to_str(_scratch_watch_changed_only)+" steps="+to_str(_scratch_scan_steps.len)) }
         if _scratch_active { print("SMEM_EDIT frame="+to_str(frames)+" allowed="+to_str(_scratch_editable())+" pending="+to_str(_scratch_pending())) }
      }
      if _session_cancelled { break }
   }
   ms.detach_process()
   if _scratch_mem { free(_scratch_mem) _scratch_mem=0 }
   if _scratch_baseline { free(_scratch_baseline) _scratch_baseline=0 }
   if _managed && !session.stop() { eprint("smem: " + session.last_error()) rc = 1 }
   gfx.close_window()
   rc
}

;; The runtime calls main(); calling it here as well runs the app twice.
