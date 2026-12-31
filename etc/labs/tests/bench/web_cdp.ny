;; Pure Nytrix headless Chromium CDP + static HTTP helper.
;; Shared by play.ny, perf_webgl.ny, and studio_tour.ny.
module web_cdp(
   http_start, http_stop,
   cdp_launch, cdp_close, cdp_call, cdp_eval, cdp_eval_json,
   cdp_wait_for, cdp_screenshot, cdp_key_down, cdp_key_up, cdp_key_press,
   cdp_mouse_move, cdp_touch_tap, cdp_set_viewport, cdp_errors,
   cdp_get_webgl_renderer, cdp_sleep_ms, url_encode_env
)

use core
use core.str (_substr, find, split, lower, strip, replace)
use core.dict as _d
use core.os
use core.os.fs
use core.os.fs (file_write)
use core.os.path as ospath
use core.os.time as time
use core.os.subprocess as sub
use core.os.net.socket as sock
use core.os.net.server as srv
use core.os.net.ws as ws
use core.math.parse.data.json as jsonlib
use core.encoding as codec

extern "" {
   fn fork() i32 as "fork"
   fn kill(i32 pid, i32 sig) i32 as "kill"
   fn waitpid(i32 pid, ptr status, i32 opts) i32 as "waitpid"
   fn _exit(i32 code) as "_exit"
}

fn cdp_sleep_ms(int ms) int {
   if ms > 0 { _ = time.msleep(ms) }
   0
}

fn url_encode_env(str s) str {
   def hex = "0123456789ABCDEF"
   mut out = ""
   mut i = 0
   while i < s.len {
      def c = load8(s, i) & 255
      def ok = (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) ||
      c == 61 || c == 59 || c == 45 || c == 95 || c == 46 || c == 126
      if ok {
         out = out + _substr(s, i, i + 1)
      } else {
         def hi = (c >> 4) & 15
         def lo = c & 15
         out = out + "%" + _substr(hex, hi, hi + 1) + _substr(hex, lo, lo + 1)
      }
      i += 1
   }
   out
}

fn _serve_file_response(int fd, str root_dir, str req_target) int {
   mut path = req_target
   def q = find(path, "?")
   if q >= 0 { path = _substr(path, 0, q) }
   def h = find(path, "#")
   if h >= 0 { path = _substr(path, 0, h) }
   if path == "" || path == "/" { path = "/index.html" }
   if find(path, "..") >= 0 {
      _ = sock.write_socket_all(fd, "HTTP/1.1 403 Forbidden\r\nContent-Length: 9\r\nConnection: close\r\n\r\nForbidden")
      return 0
   }
   while path.len > 0 && load8(path, 0) == 47 { path = _substr(path, 1, path.len) }
   def full = ospath.join(root_dir, path)
   if !is_file(full) {
      _ = sock.write_socket_all(fd, "HTTP/1.1 404 Not Found\r\nContent-Length: 9\r\nConnection: close\r\n\r\nNot Found")
      return 0
   }
   mut body = ""
   match file_read(full) {
      ok(s) -> { body = s }
      err(e) -> {
         _ = e
         _ = sock.write_socket_all(fd, "HTTP/1.1 500 Internal Server Error\r\nContent-Length: 5\r\nConnection: close\r\n\r\nError")
         return 0
      }
   }
   mut mime = srv.mime_type(full)
   if endswith(lower(full), ".data") { mime = "application/octet-stream" }
   def hdr = "HTTP/1.1 200 OK\r\nContent-Type: " + mime +
   "\r\nContent-Length: " + to_str(body.len) +
   "\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
   _ = sock.write_socket_all(fd, hdr)
   if body.len > 0 { _ = sock.write_socket_all(fd, body) }
   0
}

fn _http_serve_loop(int lfd, str root_dir) int {
   while true {
      def cfd = sock.socket_accept(lfd)
      if cfd < 0 { continue }
      _ = sock.socket_set_timeout_ms(cfd, 5000)
      def req = sock.read_socket(cfd, 4096)
      if req.len > 0 {
         def sp1 = find(req, " ")
         if sp1 > 0 {
            def rest = _substr(req, sp1 + 1, req.len)
            def sp2 = find(rest, " ")
            def target = (sp2 > 0) ? _substr(rest, 0, sp2) : rest
            _ = _serve_file_response(cfd, root_dir, target)
         }
      }
      _ = sock.close_socket(cfd)
   }
   0
}

fn http_start(str root_dir) dict {
   def lfd = sock.socket_bind("127.0.0.1", 0)
   if lfd < 0 { return {"ok": false, "pid": -1, "port": 0, "fd": -1} }
   def port = sock.socket_bound_port(lfd)
   def pid = fork()
   if pid == 0 {
      _ = _http_serve_loop(lfd, root_dir)
      _exit(0)
   }
   _ = sock.close_socket(lfd)
   if pid < 0 { return {"ok": false, "pid": -1, "port": 0, "fd": -1} }
   {"ok": true, "pid": pid, "port": port, "url": "http://127.0.0.1:" + to_str(port)}
}

fn http_stop(dict server) int {
   def pid = int(server.get("pid", -1))
   if pid > 0 {
      _ = kill(pid, 15)
      def st = malloc(8)
      if st {
         _ = waitpid(pid, int(st), 0)
         free(st)
      }
   }
   0
}

fn _http_get_local(int port, str path) str {
   def fd = sock.socket_connect("127.0.0.1", port)
   if fd < 0 { return "" }
   _ = sock.socket_set_timeout_ms(fd, 5000)
   def req = "GET " + path + " HTTP/1.1\r\nHost: 127.0.0.1:" + to_str(port) + "\r\nConnection: close\r\n\r\n"
   if sock.write_socket_all(fd, req) != req.len {
      _ = sock.close_socket(fd)
      return ""
   }
   mut out = ""
   while true {
      def chunk = sock.read_socket(fd, 8192)
      if chunk.len == 0 { break }
      out = out + chunk
   }
   _ = sock.close_socket(fd)
   def hdr_end = find(out, "\r\n\r\n")
   if hdr_end < 0 { return "" }
   _substr(out, hdr_end + 4, out.len)
}

fn _find_debug_port(str profile_dir) int {
   def pfile = ospath.join(profile_dir, "DevToolsActivePort")
   mut i = 0
   while i < 150 {
      if is_file(pfile) {
         match file_read(pfile) {
            ok(txt) -> {
               def nl = find(txt, "\n")
               def first = (nl >= 0) ? _substr(txt, 0, nl) : txt
               def p = atoi(strip(first))
               if p > 0 { return p }
            }
            err(e) -> { _ = e }
         }
      }
      _ = cdp_sleep_ms(100)
      i += 1
   }
   -1
}

fn _ws_path_from_url(str ws_url) str {
   def idx = find(ws_url, "://")
   mut rest = (idx >= 0) ? _substr(ws_url, idx + 3, ws_url.len) : ws_url
   def slash = find(rest, "/")
   (slash >= 0) ? _substr(rest, slash, rest.len) : "/"
}

fn _shell_join(list args) str {
   mut out = ""
   mut i = 0
   while i < args.len {
      if i > 0 { out = out + " " }
      def a = to_str(args[i])
      def q = replace(a, "'", "'\\''")
      out = out + "'" + q + "'"
      i += 1
   }
   out
}

fn _record_event(dict cdp, dict msg) dict {
   def method = to_str(msg.get("method", ""))
   mut errs = cdp.get("errors", [])
   if method == "Runtime.exceptionThrown" {
      def params = msg.get("params", {})
      def det = is_dict(params) ? params.get("exceptionDetails", {}) : {}
      def exc = is_dict(det) ? det.get("exception", {}) : {}
      mut txt = is_dict(det) ? to_str(det.get("text", "exception")) : "exception"
      if is_dict(exc) {
         def d = to_str(exc.get("description", ""))
         if d.len > 0 { txt = d }
      }
      if errs.len < 32 { errs = errs.append("pageerror: " + txt) }
      return cdp.set("errors", errs)
   }
   if method == "Runtime.consoleAPICalled" {
      def params = msg.get("params", {})
      if is_dict(params) && to_str(params.get("type", "")) == "error" {
         def args = params.get("args", [])
         mut txt = "console.error: "
         if is_list(args) {
            mut i = 0
            while i < args.len {
               if i > 0 { txt = txt + " " }
               def a = args[i]
               if is_dict(a) {
                  def v = a.get("value", nil)
                  if v != nil { txt = txt + to_str(v) }
                  else { txt = txt + to_str(a.get("description", "")) }
               }
               i += 1
            }
         }
         if errs.len < 32 { errs = errs.append(txt) }
         return cdp.set("errors", errs)
      }
   }
   cdp
}

fn cdp_call(dict cdp, str method, dict params) dict {
   mut cur = cdp
   def id = int(cur.get("next_id", 1))
   cur = cur.set("next_id", id + 1)
   def payload = jsonlib.json_encode({"id": id, "method": method, "params": params})
   def wr = ws.ws_write_message(cur.get("ws", {}), payload, 1)
   if !wr.get("ok", false) {
      return {"ok": false, "error": "ws write failed", "cdp": cur, "result": {}}
   }
   cur = cur.set("ws", wr.get("session", {}))
   mut dec = ws.ws_new_decoder()
   while true {
      def rf = ws.ws_read_frame(cur.get("ws", {}))
      if !rf.get("ok", false) {
         return {"ok": false, "error": "ws read failed", "cdp": cur, "result": {}}
      }
      cur = cur.set("ws", rf.get("session", {}))
      def frame = rf.get("frame", {})
      def acc = ws.ws_accept_frame(dec, frame)
      if !acc.get("ok", false) {
         return {"ok": false, "error": "ws frame error", "cdp": cur, "result": {}}
      }
      dec = acc.get("state", dec)
      if acc.get("control", false) {
         def op = int(acc.get("opcode", 0))
         if op == 9 {
            def p = ws.ws_pong(cur.get("ws", {}), to_str(acc.get("payload", "")))
            cur = cur.set("ws", p.get("session", cur.get("ws", {})))
         }
         if op == 8 {
            return {"ok": false, "error": "ws closed", "cdp": cur, "result": {}}
         }
         continue
      }
      def text = to_str(acc.get("message", ""))
      if text.len == 0 { continue }
      def msg = jsonlib.json_decode(text)
      if !is_dict(msg) { continue }
      if msg.get("id", nil) != nil && int(msg.get("id", -1)) == id {
         if msg.get("error", nil) != nil {
            return {"ok": false, "error": jsonlib.json_encode(msg.get("error", {})), "cdp": cur, "result": {}}
         }
         return {"ok": true, "cdp": cur, "result": msg.get("result", {})}
      }
      cur = _record_event(cur, msg)
   }
   {"ok": false, "cdp": cur, "result": {}}
}

fn cdp_launch(str browser_path, list extra_args, int width=1280, int height=720) dict {
   def tmp_base = env("TMPDIR")
   def root = (is_str(tmp_base) && tmp_base.len > 0) ? tmp_base : "/tmp"
   def pdir = ospath.join(root, "ny-cdp-" + to_str(int(time.monotonic_ns())))
   _ = fs.make_dir(pdir)
   def cfile = ospath.join(pdir, "DevToolsActivePort")
   if is_file(cfile) { _ = os.file_remove(cfile) }
   mut args = [
      browser_path,
      "--headless=new",
      "--remote-debugging-port=0",
      "--user-data-dir=" + pdir,
      "--no-first-run",
      "--no-default-browser-check",
      "--disable-extensions",
      "--window-size=" + to_str(width) + "," + to_str(height)
   ]
   mut i = 0
   while i < extra_args.len {
      args = args.append(to_str(extra_args[i]))
      i += 1
   }
   args = args.append("about:blank")
   ;; Spawn Chromium detached so stdout/stderr never block pipe buffers.
   def cmd_str = _shell_join(args) + " >/dev/null 2>&1 & echo $!"
   def cap = sub.run_capture(["sh", "-c", cmd_str])
   def out = is_dict(cap) ? to_str(cap.get("stdout", "")) : to_str(cap)
   def pid = atoi(strip(out))
   if pid <= 0 { return {"ok": false, "error": "failed to spawn chromium"} }
   def dport = _find_debug_port(pdir)
   if dport <= 0 {
      _ = kill(pid, 9)
      return {"ok": false, "error": "DevToolsActivePort timeout", "pid": pid, "profile": pdir}
   }
   ;; Wait for a page target
   mut ws_url = ""
   mut tries = 0
   while tries < 80 && ws_url.len == 0 {
      def raw = _http_get_local(dport, "/json/list")
      if raw.len > 2 {
         def parsed = jsonlib.json_decode(raw)
         if is_list(parsed) {
            mut j = 0
            while j < parsed.len {
               def t = parsed[j]
               if is_dict(t) && to_str(t.get("type", "")) == "page" {
                  def u = to_str(t.get("webSocketDebuggerUrl", ""))
                  if u.len > 0 { ws_url = u break }
               }
               j += 1
            }
         }
      }
      if ws_url.len == 0 { _ = cdp_sleep_ms(100) }
      tries += 1
   }
   if ws_url.len == 0 {
      _ = kill(pid, 9)
      return {"ok": false, "error": "no CDP page target", "pid": pid, "profile": pdir}
   }
   def ws_path = _ws_path_from_url(ws_url)
   def wses = ws.ws_client_connect("127.0.0.1", ws_path, dport, 30000, false)
   if !wses.get("ok", false) {
      _ = kill(pid, 9)
      return {"ok": false, "error": "ws connect failed", "pid": pid, "profile": pdir}
   }
   mut cdp = {
      "ok": true,
      "pid": pid,
      "port": dport,
      "profile": pdir,
      "ws": wses,
      "next_id": 1,
      "errors": []
   }
   cdp = cdp_call(cdp, "Page.enable", {})["cdp"]
   cdp = cdp_call(cdp, "Runtime.enable", {})["cdp"]
   cdp = cdp_call(cdp, "Emulation.setDeviceMetricsOverride", {
         "width": width, "height": height, "deviceScaleFactor": 1, "mobile": false
      })["cdp"]
   cdp
}

fn cdp_eval(dict cdp, str expr, bool await_promise=true) dict {
   def r = cdp_call(cdp, "Runtime.evaluate", {
         "expression": expr,
         "returnByValue": true,
         "awaitPromise": await_promise
      })
   def nc = r.get("cdp", cdp)
   if !r.get("ok", false) { return {"ok": false, "value": nil, "cdp": nc} }
   def res = r.get("result", {})
   if is_dict(res) {
      def val = res.get("result", {})
      if is_dict(val) {
         return {"ok": true, "value": val.get("value", nil), "cdp": nc}
      }
   }
   {"ok": true, "value": nil, "cdp": nc}
}

fn cdp_eval_json(dict cdp, str expr, bool await_promise=true) dict {
   def r = cdp_eval(cdp, "JSON.stringify(" + expr + ")", await_promise)
   def nc = r.get("cdp", cdp)
   if !r.get("ok", false) || !is_str(r.get("value", nil)) {
      return {"ok": false, "value": nil, "cdp": nc}
   }
   {"ok": true, "value": jsonlib.json_decode(to_str(r.get("value", ""))), "cdp": nc}
}

fn cdp_wait_for(dict cdp, str expr, int timeout_ms=45000, int poll_ms=100) dict {
   mut cur = cdp
   def deadline = int(time.monotonic_ns()) + timeout_ms * 1000000
   while int(time.monotonic_ns()) < deadline {
      def r = cdp_eval(cur, expr, false)
      cur = r.get("cdp", cur)
      if r.get("ok", false) && r.get("value", false) == true {
         return {"ok": true, "cdp": cur}
      }
      _ = cdp_sleep_ms(poll_ms)
   }
   {"ok": false, "cdp": cur}
}

fn cdp_screenshot(dict cdp, str out_path) dict {
   def r = cdp_call(cdp, "Page.captureScreenshot", {"format": "png"})
   def nc = r.get("cdp", cdp)
   if !r.get("ok", false) { return {"ok": false, "cdp": nc} }
   def res = r.get("result", {})
   def b64 = is_dict(res) ? to_str(res.get("data", "")) : ""
   if b64.len == 0 { return {"ok": false, "cdp": nc} }
   def n = codec.base64_decoded_len(b64)
   def buf = codec.base64_decode(b64)
   if !buf || n <= 0 { return {"ok": false, "cdp": nc} }
   def str data = init_str(ptr_add(buf, 0), n)
   _ = file_write(out_path, data)
   free(buf)
   {"ok": true, "cdp": nc}
}

fn cdp_key_down(dict cdp, str code) dict {
   cdp_call(cdp, "Input.dispatchKeyEvent", {"type": "keyDown", "code": code, "key": code}).get("cdp", cdp)
}

fn cdp_key_up(dict cdp, str code) dict {
   cdp_call(cdp, "Input.dispatchKeyEvent", {"type": "keyUp", "code": code, "key": code}).get("cdp", cdp)
}

fn cdp_key_press(dict cdp, str code) dict {
   mut cur = cdp_key_down(cdp, code)
   _ = cdp_sleep_ms(20)
   cdp_key_up(cur, code)
}

fn cdp_mouse_move(dict cdp, int x, int y) dict {
   cdp_call(cdp, "Input.dispatchMouseEvent", {"type": "mouseMoved", "x": x, "y": y}).get("cdp", cdp)
}

fn cdp_touch_tap(dict cdp, int x, int y) dict {
   mut cur = cdp_call(cdp, "Input.dispatchTouchEvent", {
         "type": "touchStart",
         "touchPoints": [{"x": x, "y": y}]
      }).get("cdp", cdp)
   _ = cdp_sleep_ms(30)
   cdp_call(cur, "Input.dispatchTouchEvent", {"type": "touchEnd", "touchPoints": []}).get("cdp", cur)
}

fn cdp_set_viewport(dict cdp, int width, int height, int dpr=1, bool mobile=false) dict {
   cdp_call(cdp, "Emulation.setDeviceMetricsOverride", {
         "width": width, "height": height, "deviceScaleFactor": dpr, "mobile": mobile
      }).get("cdp", cdp)
}

fn cdp_errors(dict cdp) list { cdp.get("errors", []) }

fn cdp_get_webgl_renderer(dict cdp) dict {
   def expr = "(() => { const c = document.getElementById('glCanvas') || document.createElement('canvas'); const gl = c.getContext('webgl2'); if (!gl) return 'no-webgl2'; const e = gl.getExtension('WEBGL_debug_renderer_info'); return e ? gl.getParameter(e.UNMASKED_RENDERER_WEBGL) : gl.getParameter(gl.RENDERER); })()"
   def r = cdp_eval(cdp, expr, false)
   {"renderer": to_str(r.get("value", "unknown")), "cdp": r.get("cdp", cdp)}
}

fn cdp_close(dict cdp) int {
   def w = cdp.get("ws", {})
   if is_dict(w) && int(w.get("fd", -1)) >= 0 { _ = ws.ws_close(w) }
   def pid = int(cdp.get("pid", -1))
   if pid > 0 {
      _ = kill(pid, 15)
      _ = cdp_sleep_ms(100)
      _ = kill(pid, 9)
      def st = malloc(8)
      if st {
         _ = waitpid(pid, int(st), 0)
         free(st)
      }
   }
   def pdir = to_str(cdp.get("profile", ""))
   if pdir.len > 0 && find(pdir, "ny-cdp-") >= 0 {
      _ = sub.run_capture(["rm", "-rf", pdir])
   }
   0
}
