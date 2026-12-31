;; Native file clipboard + drag integration in a fresh private Sway seat.
;;
;;   build/release/ny-full --run=jit --no-progress \
;;      etc/labs/tests/code/probes/ui/wayland-file-clipboard.ny -- [--ny PATH] [--output DIR] [--opt -O0|-O2]
;;
;; Run from the repository root. The test never connects to the inherited display or
;; clipboard: it starts a headless sway, two clipboard clients and a virtual seat
;; driver (etc/labs/ytool.ny), then checks clipboard and drag-and-drop behaviour
;; through wl-paste/wl-copy and the client reply files. Prints WAYLAND-FILE-CLIPBOARD-OK.
use core
use core.str as str
use core.os (file_read, file_write, file_remove, file_rename, file_exists, getcwd, env)
use core.os.args (args, value)
use core.os.path as path
use core.os.fs as fs
use core.os.process (waitpid, popen)
use core.os.subprocess (run_capture)
use core.os.time (msleep, monotonic_ns)

def TEXT_MIME = "text/plain;charset=utf-8"
def URI_MIME = "text/uri-list"
def GNOME_MIME = "x-special/gnome-copied-files"
def UNSET = ["DISPLAY", "WAYLAND_DISPLAY", "WAYLAND_SOCKET", "SWAYSOCK", "I3SOCK", "DBUS_SESSION_BUS_ADDRESS"]
mut ENVV = [] ;; KEY=VALUE assignments applied to every child
mut PROCS = [] ;; [name, pid]
mut WORK = ""
mut NY = ""
mut OPT = "-O0"

;; ---------------------------------------------------------------- plumbing
fn cleanup() int {
   mut i = PROCS.len - 1
   while i >= 0 {
      def name = to_str(PROCS[i].get(0))
      def pid = int(PROCS[i].get(1))
      if alive(pid) {
         run_capture(["kill", "-TERM", to_str(pid)], [], nil, false)
         mut t = 0
         while alive(pid) && t < 120 { msleep(25) t += 1 }
         if alive(pid) { run_capture(["kill", "-KILL", to_str(pid)], [], nil, false) msleep(50) }
      }
      print(name + ": exit " + to_str(waitpid(pid, 0)))
      i -= 1
   }
   PROCS = []
   0
}

fn die(str msg) int {
   print("FAIL: " + msg)
   cleanup()
   exit(1)
}

fn check(bool cond, str msg) int {
   if !cond { die(msg) }
   0
}

fn alive(int pid) bool {
   def st = file_read("/proc/" + to_str(pid) + "/stat")
   if is_err(st) { return false }
   def text = to_str(unwrap(st))
   def k = str.find(text, ") ")
   k >= 0 && str.str_slice(text, k + 2, k + 3) != "Z"
}

fn envargv() list {
   mut v = ["env"]
   for k in UNSET { v = v + ["-u", k] }
   v + ENVV
}

fn set_env(str key, str val) int {
   mut out = []
   for e in ENVV { if !str.startswith(to_str(e), key + "=") { out = out.append(e) } }
   ENVV = out.append(key + "=" + val)
   0
}

fn spawn_bg(str name, list argv, list extra, str stdin_file) int {
   "Starts a background child with output in WORK/name.log. Returns its pid."
   def log = path.join(WORK, name + ".log")
   def pre = envargv() + extra
   def p = popen("sh", ["sh", "-c", "exec \"$@\" " + (stdin_file.len > 0 ? "< \"" + stdin_file + "\" " : "") + "> \"" + log + "\" 2>&1", "sh"] + pre + argv)
   if is_int(p) { die("spawn " + name) }
   def pid = int(p.get(0))
   PROCS = PROCS.append([name, pid])
   pid
}

fn run_fg(list argv, int limit) dict {
   run_capture(envargv() + ["timeout", to_str(limit)] + argv, [], nil, false)
}

fn reap(int pid, int limit_sec) int {
   mut t = 0
   while alive(pid) && t < limit_sec * 40 { msleep(25) t += 1 }
   if alive(pid) { return 999 }
   waitpid(pid, 0)
}

fn read_bytes(str p) str {
   def r = file_read(p)
   is_err(r) ? "" : to_str(unwrap(r))
}

fn write_bytes(str p, str data) bool { is_ok(file_write(p, data)) }

fn await_file(str p, int limit) int {
   def t0 = monotonic_ns()
   while !file_exists(p) {
      if (monotonic_ns() - t0) / 1000000000 > limit { die("timeout: " + p) }
      msleep(25)
   }
   0
}

fn pct(str s) str {
   "Percent-encodes bytes like Python's quote(safe='/')."
   mut out = ""
   mut i = 0
   while i < s.len {
      def c = load8(s, i)
      if (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 45 || c == 46 || c == 95 || c == 126 || c == 47 {
         out = out + str._substr(s, i, i + 1)
      } else {
         out = out + "%" + str.upper(str.pad_start(str.to_hex(c), 2, "0"))
      }
      i += 1
   }
   out
}

fn as_uri(str p) str { "file://" + pct(p) }

;; ---------------------------------------------------------------- protocol helpers
fn command(str client, str text) str {
   file_remove(path.join(client, "reply"))
   def tmp = path.join(client, "command.tmp")
   write_bytes(tmp, text)
   file_rename(tmp, path.join(client, "cmd"))
   await_file(path.join(client, "reply"), 30)
   ;; The client publishes the reply by atomic rename.
   read_bytes(path.join(client, "reply"))
}

fn expect(str client, str text, str expected) int {
   def actual = command(client, text)
   check(actual == expected, path.basename(client) + " " + text + ": expected " + repr(expected) + " got " + repr(actual))
}

fn expect_offer(str client, str text, str expected) int {
   ;; A selection replacement is delivered asynchronously to the focused wl_data_device.
   ;; Data-control may see it before the app does.
   def t0 = monotonic_ns()
   mut actual = ""
   while (monotonic_ns() - t0) / 1000000000 < 10 {
      actual = command(client, text)
      if actual == expected { return 0 }
      msleep(25)
   }
   die(path.basename(client) + " " + text + ": expected " + repr(expected) + " got " + repr(actual))
}

fn sway(str cmd) int {
   def r = run_fg(["swaymsg", "-r", cmd], 10)
   check(bool(r.get("ok", false)) && str.find(to_str(r.get("stdout", "")), "\"success\": false") < 0, "swaymsg " + cmd + ": " + to_str(r.get("stdout", "")))
}

fn paste(str mime, str expected) int {
   ;; Wait for the compositor to process an asynchronous set_selection.
   def t0 = monotonic_ns()
   while (monotonic_ns() - t0) / 1000000000 < 30 {
      def r = run_fg(["wl-paste", "-n", "-t", mime], 2)
      if bool(r.get("ok", false)) && to_str(r.get("stdout", "")) == expected { return 0 }
      msleep(25)
   }
   die("timeout: paste " + mime)
}

fn external(str mime, str payload, str name) int {
   def data = path.join(WORK, name + ".data")
   write_bytes(data, payload)
   spawn_bg(name, ["wl-copy", "-f", "-t", mime], [], data)
   paste(mime, payload)
}

fn focus(str client) int {
   def title = "Ny clipboard " + str.upper(path.basename(client))
   sway("[title=\"" + title + "\"] focus")
   def t0 = monotonic_ns()
   while read_bytes(path.join(client, "focus")) != "in" {
      if (monotonic_ns() - t0) / 1000000000 > 30 { die("timeout: focus " + path.basename(client)) }
      msleep(25)
   }
   0
}

fn trigger(str name, str client="", str ack="") int {
   mut old = ""
   def acked = client.len > 0 && ack.len > 0
   if acked { old = read_bytes(path.join(client, ack)) }
   write_bytes(path.join(WORK, name), "")
   if acked {
      def t0 = monotonic_ns()
      while true {
         def now = read_bytes(path.join(client, ack))
         if now != old && now.len > 0 { break }
         if (monotonic_ns() - t0) / 1000000000 > 30 { die("timeout: " + name + " input received") }
         msleep(25)
      }
   }
   0
}

fn drag_script(str from_dir, int x0, int x1, str tail) str {
   "move X 200, press, wait for the source to start the drag, move to X1, release."
   "move " + to_str(x0) + " 200\nsleep 0.3\ndown\nwait_file " + path.join(from_dir, "started") + "\nsleep 0.5\nmove " + to_str(x1) + " 200\nsleep 1\nup" + tail
}

;; ---------------------------------------------------------------- the test
fn run_test() int {
   def a = path.join(WORK, "a")
   def b = path.join(WORK, "b")
   def runtime = path.join(WORK, "runtime")
   run_capture(["mkdir", "-p", a, b, runtime, path.join(WORK, "tmp"), path.join(WORK, "bulk")], [], nil, false)
   run_capture(["chmod", "700", runtime], [], nil, false)
   set_env("XDG_RUNTIME_DIR", runtime)
   set_env("TMPDIR", path.join(WORK, "tmp"))
   set_env("NYTRIX_CACHE_DIR", path.join(path.dirname(WORK), "cache"))
   for kv in ["WLR_BACKENDS=headless", "WLR_HEADLESS_OUTPUTS=1", "WLR_RENDERER=pixman", "WLR_LIBINPUT_NO_DEVICES=1",
      "NY_DRIVER_OUTPUT_W=1280", "NY_DRIVER_OUTPUT_H=720"] {
      def eq = str.find(kv, "=")
      set_env(str.str_slice(kv, 0, eq), str.str_slice(kv, eq + 1, kv.len))
   }
   def cfg = path.join(WORK, "sway.conf")
   write_bytes(cfg, "output * mode 1280x720 scale 1\nxwayland disable\nfocus_follows_mouse no\nseat seat0 fallback true\n")
   print("Private Wayland fixture: " + WORK)
   def compositor = spawn_bg("sway", ["sway", "--config", cfg], [], "")
   mut sock = ""
   mut ipc = ""
   def t0 = monotonic_ns()
   while sock.len == 0 || ipc.len == 0 {
      for n in fs.list_dir(runtime) {
         def name = to_str(n)
         def full = path.join(runtime, name)
         if str.startswith(name, "wayland-") && !str.endswith(name, ".lock") && bool(run_capture(["test", "-S", full], [], nil, false).get("ok", false)) { sock = name }
         if str.startswith(name, "sway-ipc.") && str.endswith(name, ".sock") { ipc = full }
      }
      if (monotonic_ns() - t0) / 1000000000 > 30 { die("timeout: Wayland/Sway IPC socket") }
      msleep(25)
   }
   set_env("WAYLAND_DISPLAY", sock)
   set_env("SWAYSOCK", ipc)
   def driver = [NY, "--native-only", OPT, "--no-progress", "etc/labs/ytool.ny", "--", "wayland"]
   def probe = run_fg(driver + ["probe"], 45)
   check(bool(probe.get("ok", false)), "driver probe: " + to_str(probe.get("stdout", "")))
   print(str.strip(to_str(probe.get("stdout", ""))))
   def file = path.join(WORK, "real file # ü.txt")
   write_bytes(file, "fixture bytes")
   ;; Cross the old fixed 64 KiB receive boundary with a real multi-file offer.
   ;; Every advertised URI names an existing local file.
   mut large = ""
   mut count = 0
   while large.len <= 65535 {
      def p = path.join(WORK, "bulk/" + str.pad_start(to_str(count), 4, "0") + "-" + str.repeat("long-name-", 12) + ".txt")
      write_bytes(p, "fixture bytes")
      large = large + as_uri(p) + "\r\n"
      count += 1
   }
   def manifest = path.join(WORK, "bulk.uri")
   write_bytes(manifest, large)
   def url = as_uri(file)
   def uri_payload = url + "\r\n"
   def gnome_cut = "cut\n" + url
   def gnome_copy = "copy\n" + url
   def steps = [
      ["key-a", "key 30"],
      ["hover-a", "move 240 200"],
      ["click-a", "click 240 200"],
      ["key-b", "key 30"],
      ["key-a-again", "key 30"],
      ["drag-a", drag_script(a, 240, 840, "")],
      ["key-b-again", "key 30"],
      ["drag-b", drag_script(b, 840, 240, "")],
      ["drag-large", drag_script(a, 240, 840, "")],
      ["drag-invalid", drag_script(a, 240, 840, "\nsleep 0.5\nlog invalid-drop-complete")],
      ["drag-recovery", drag_script(a, 240, 840, "")],
      ["driver-done", "sleep 0.2"]]
   mut script = ""
   for s in steps { script = script + "wait_file " + path.join(WORK, to_str(s.get(0))) + "\n" + to_str(s.get(1)) + "\n" }
   def script_path = path.join(WORK, "seat.script")
   write_bytes(script_path, script)
   def seat = spawn_bg("seat", driver + ["run", script_path], [], "")
   mut apps = []
   for client in [a, b] {
      def title = "Ny clipboard " + str.upper(path.basename(client))
      apps = apps.append(spawn_bg(path.basename(client), [NY, "--native-only", OPT, "--warn=none",
               "etc/labs/tests/code/probes/ui/wayland-file-clipboard-client.ny"],
            ["NY_WL_TEST_CLIENT=" + client, "NY_WL_TEST_FILE=" + file, "NY_WL_TEST_LIST=" + manifest, "NY_WL_TEST_TITLE=" + title], ""))
      await_file(path.join(client, "ready"), 90)
   }
   sway("[title=\"Ny clipboard A\"] floating enable, resize set width 480 height 300, move position 40 80")
   sway("[title=\"Ny clipboard B\"] floating enable, resize set width 480 height 300, move position 640 80")
   ;; A focus enter alone must not invent a serial or claim ownership.
   focus(a)
   expect(a, "set-text", "false")
   trigger("key-a", a, "key")
   expect(a, "set-text", "true")
   paste(TEXT_MIME, "Nytrix text ü")
   trigger("hover-a")
   ;; Sway applies a new layout only once the clients repaint, or after 200 ms.
   ;; A press before that hit the desktop, so wait until the pointer is where
   ;; it belongs in A: under the title bar of a window at 40, 80.
   def hover = monotonic_ns()
   while true {
      def at = str.split(read_bytes(path.join(a, "pointer")), " ")
      if at.len == 2 {
         def int x = str.atoi(to_str(at[0])), y = str.atoi(to_str(at[1]))
         if x >= 195 && x <= 200 && y >= 85 && y <= 100 { break }
      }
      if (monotonic_ns() - hover) / 1000000000 > 30 { die("timeout: pointer over a, at " + repr(at)) }
      msleep(25)
   }
   trigger("click-a", a, "release")
   expect(a, "set-cut", "true")
   paste(TEXT_MIME, "Nytrix file text")
   paste(URI_MIME, uri_payload)
   paste(GNOME_MIME, gnome_cut)
   expect(a, "try-drag", "false")
   expect(b, "set-text", "false")
   paste(GNOME_MIME, gnome_cut)
   focus(b)
   expect(a, "set-text", "false")
   expect(b, "set-text", "false")
   expect_offer(b, "get-text", "Nytrix file text")
   expect_offer(b, "get-files", GNOME_MIME + "\n" + gnome_cut)
   print("PASS outgoing text, URI, GNOME cut and focus serials")
   external(TEXT_MIME, "External text ß", "external-text")
   expect_offer(b, "get-text", "External text ß")
   external(URI_MIME, uri_payload, "external-uri")
   expect_offer(b, "get-files", URI_MIME + "\n" + uri_payload)
   external(GNOME_MIME, gnome_cut, "external-cut")
   expect_offer(b, "get-files", GNOME_MIME + "\n" + gnome_cut)
   trigger("key-b", b, "key")
   expect(b, "set-copy", "true")
   paste(GNOME_MIME, gnome_copy)
   paste(URI_MIME, uri_payload)
   print("PASS incoming text, URI, GNOME cut and replacement")
   focus(a)
   trigger("key-a-again", a, "key")
   expect(a, "set-cut", "true")
   paste(GNOME_MIME, gnome_cut)
   expect(a, "arm", "armed")
   trigger("drag-a")
   await_file(path.join(a, "started"), 30)
   check(read_bytes(path.join(a, "started")) == "true", "drag a started")
   await_file(path.join(b, "drop"), 30)
   check(read_bytes(path.join(b, "drop")) == uri_payload, "drop on b")
   paste(GNOME_MIME, gnome_cut)
   paste(TEXT_MIME, "Nytrix file text")
   paste(URI_MIME, uri_payload)
   focus(b)
   expect_offer(b, "get-files", GNOME_MIME + "\n" + gnome_cut)
   trigger("key-b-again", b, "key")
   expect(b, "set-copy", "true")
   expect(b, "arm", "armed")
   trigger("drag-b")
   await_file(path.join(b, "started"), 30)
   check(read_bytes(path.join(b, "started")) == "true", "drag b started")
   await_file(path.join(a, "drop"), 30)
   check(read_bytes(path.join(a, "drop")) == uri_payload, "drop on a")
   paste(GNOME_MIME, gnome_copy)
   paste(TEXT_MIME, "Nytrix copy text")
   paste(URI_MIME, uri_payload)
   print("PASS native URI drags in both directions preserve clipboard")
   focus(a)
   file_remove(path.join(a, "started"))
   file_remove(path.join(b, "drop"))
   expect(b, "expect-large", "ready")
   expect(a, "arm-large", "armed")
   trigger("drag-large")
   await_file(path.join(a, "started"), 30)
   check(read_bytes(path.join(a, "started")) == "true", "large drag started")
   await_file(path.join(b, "drop"), 30)
   check(read_bytes(path.join(b, "drop")) == large, "large drop payload")
   paste(GNOME_MIME, gnome_copy)
   print("PASS native multi-file drag (" + to_str(count) + " paths, " + to_str(large.len) + " bytes)")
   focus(a)
   file_remove(path.join(a, "started"))
   file_remove(path.join(b, "drop"))
   expect(a, "arm-invalid", "armed")
   trigger("drag-invalid")
   await_file(path.join(a, "started"), 30)
   check(read_bytes(path.join(a, "started")) == "true", "invalid drag started")
   def t1 = monotonic_ns()
   while str.find(read_bytes(path.join(WORK, "seat.log")), "invalid-drop-complete") < 0 {
      if (monotonic_ns() - t1) / 1000000000 > 30 { die("timeout: malformed drag completed") }
      msleep(25)
   }
   check(!file_exists(path.join(b, "drop")), "remote URI must not emit a file drop")
   expect(b, "get-text", "Nytrix copy text")
   focus(a)
   file_remove(path.join(a, "started"))
   expect(a, "arm", "armed")
   trigger("drag-recovery")
   await_file(path.join(a, "started"), 30)
   check(read_bytes(path.join(a, "started")) == "true", "recovery drag started")
   await_file(path.join(b, "drop"), 30)
   check(read_bytes(path.join(b, "drop")) == uri_payload, "recovery drop")
   paste(GNOME_MIME, gnome_copy)
   print("PASS malformed URI rejection and next drag recovery")
   trigger("driver-done")
   check(reap(seat, 10) == 0, "virtual seat driver exit")
   ;; Destroying the virtual devices removes seat capabilities. Reattach a new
   ;; driver while both application connections stay open.
   expect_offer(a, "seat", "--")
   expect_offer(b, "seat", "--")
   def second = path.join(WORK, "seat-reconnect.script")
   write_bytes(second, "wait_file " + path.join(WORK, "reconnect-key") + "\nkey 30\nwait_file " + path.join(WORK, "reconnect-done") + "\n")
   def seat2 = spawn_bg("seat-reconnect", driver + ["run", second], [], "")
   expect_offer(a, "seat", "kp")
   expect_offer(b, "seat", "kp")
   focus(a)
   expect(a, "seat", "kp")
   trigger("reconnect-key", a, "key")
   expect(a, "set-text", "true")
   paste(TEXT_MIME, "Nytrix text ü")
   trigger("reconnect-done")
   check(reap(seat2, 10) == 0, "reconnected virtual seat driver exit")
   print("PASS virtual seat removal and reacquisition")
   mut i = 0
   for client in [a, b] {
      expect(client, "quit", "quit")
      check(reap(int(apps.get(i)), 15) == 0, path.basename(client) + " client exit")
      i += 1
   }
   check(alive(compositor), "private compositor survived")
   print("WAYLAND-FILE-CLIPBOARD-OK")
   0
}

fn main() int {
   NY = path.is_abs(value("--ny", "build/release/ny-full")) ? value("--ny", "build/release/ny-full") : path.join(getcwd(), value("--ny", "build/release/ny-full"))
   OPT = value("--opt", "-O0")
   def out0 = value("--output", "build/manager-power/finish-wayland")
   def out = path.is_abs(out0) ? out0 : path.join(getcwd(), out0)
   WORK = path.join(out, "run-" + to_str(monotonic_ns() / 1000000))
   run_capture(["mkdir", "-p", WORK, path.join(out, "cache")], [], nil, false)
   def rc = run_test()
   cleanup()
   rc
}

exit(main())
