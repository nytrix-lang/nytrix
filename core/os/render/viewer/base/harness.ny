;; Keywords: headless harness drive script capture frame stats pose dump tile automation test
;; Headless run harness for the engine and editor: start the app with its log
;; redirected, wait for a marker line, replay a drive script of synthetic input
;; and window shots over XTest, then read frame statistics back from the log.
;; Also cuts pose dumps by drive marks and tiles PNG shots into one sheet.
;; The command line front end is core.os.render.viewer.base.diagnostics.drive.
;;
;; Drive script tokens (whitespace separated, `#` starts a comment line):
;;   +:KEY  -:KEY  tap:KEY      press / release / tap an X keysym (w, space, Control_L, F5)
;;   wait:SECONDS             sleep
;;   shot:NAME                capture the window to DIR/TAG-NAME.png
;;   mark:NAME                append "MONOTONIC_MS NAME" to the marks file
;;   look:DX,DY[,STEPS]       relative mouse motion split into steps
;;   at:X,Y                   absolute pointer move, window coordinates
;;   down:B  up:B             mouse button press / release
;; References:
;; - core.os.render.window.platform.linux.x11.xtest
;; - core.math.parse.img.png
module core.os.render.viewer.base.harness(launch, alive, stop, rss_kb, read_drive, drive, run, frame_stats, frame_report, pace_report, cut_moves, draw_text, tile)
use core
use core.str as cstr
use core.os (env, file_read, file_write, file_append, file_exists)
use core.os.process (popen, waitpid)
use core.os.sys (sys_kill)
use core.os.time (msleep, ticks)
use core.math.parse.img.png as png
use core.os.render.window.platform.linux.x11.xtest as xt

fn _env(str key, str fallback) str {
   def v = env(key)
   if v == nil { return fallback }
   to_str(v)
}

fn _read(str path) str {
   match file_read(path) { ok(s) -> { return s } err(e) -> { _ = e return "" } }
}

fn launch(list cmd, str log, list env_pairs=[]) int {
   "Starts `cmd` in its own session with stdout and stderr sent to `log`; `env_pairs` holds extra \"KEY=VALUE\" entries. Returns the pid, or 0."
   mut list argv = ["/bin/sh", "-c", "log=$1; shift; exec setsid env \"$@\" >\"$log\" 2>&1", "sh", log]
   for e in env_pairs { argv = append(argv, e) }
   for c in cmd { argv = append(argv, c) }
   def res = popen("/bin/sh", argv)
   if is_int(res) { return 0 }
   def int pid = res.get(0)
   sys_close(res.get(1))
   sys_close(res.get(2))
   pid
}

fn alive(int pid) bool {
   "True while `pid` runs (not exited, not a zombie)."
   if pid <= 0 { return false }
   def str st = _read("/proc/" + to_str(pid) + "/stat")
   if st.len == 0 { return false }
   def int close = cstr.find_last(st, ")")
   if close < 0 || close + 2 >= st.len { return false }
   load8(st, close + 2) != 90
}

fn rss_kb(int pid) int {
   "Resident set size of `pid` in KiB, or -1."
   def str st = _read("/proc/" + to_str(pid) + "/status")
   def int at = cstr.find(st, "VmRSS:")
   if at < 0 { return -1 }
   def list w = cstr.split_words(cstr.str_slice(st, at + 6, min(st.len, at + 40)))
   if w.len == 0 { return -1 }
   cstr.atoi(to_str(w[0]))
}

fn stop(int pid) int {
   "Sends SIGTERM to the process group of `pid` (falling back to the pid) and reaps it. Returns its exit code."
   if pid <= 0 { return -1 }
   if alive(pid) {
      if sys_kill(0 - pid, 15) != 0 { sys_kill(pid, 15) }
      mut int n = 0
      while alive(pid) && n < 50 { msleep(100) n += 1 }
      if alive(pid) { sys_kill(0 - pid, 9) sys_kill(pid, 9) }
   }
   waitpid(pid, 0)
}

fn read_drive(str path) list {
   "Reads a drive script into a token list, skipping `#` comment lines."
   mut list out = []
   for line in cstr.split(_read(path), "\n") {
      def str l = cstr.strip(to_str(line))
      if l.len == 0 || cstr.startswith(l, "#") { continue }
      for t in cstr.split_words(l) { out = append(out, to_str(t)) }
   }
   out
}

fn _nums(str a) list {
   mut list out = []
   for p in cstr.split(a, ",") { out = append(out, cstr.atof(to_str(p))) }
   out
}

fn drive(ptr d, int win, int pid, list steps, str shot_prefix, str marks) str {
   "Replays drive tokens against window `win`. Shots go to SHOT_PREFIX-NAME.png. Returns \"\" when done or a note when the app exited first; `pid` <= 0 skips the liveness check."
   def list o = xt.origin(d, win)
   def int ox = o[0]
   def int oy = o[1]
   for step in steps {
      def str s = to_str(step)
      if pid > 0 && !alive(pid) { return "EXITED before " + s }
      if cstr.startswith(s, "+") || cstr.startswith(s, "-") {
         def int from = cstr.startswith(s, "+:") || cstr.startswith(s, "-:") ? 2 : 1
         if !xt.key(d, cstr.str_slice(s, from, s.len), cstr.startswith(s, "+")) { print("drive: unknown key", s) }
         continue
      }
      def int colon = cstr.find(s, ":")
      if colon < 0 { print("drive: unknown token", s) continue }
      def str op = cstr.str_slice(s, 0, colon)
      def str a = cstr.str_slice(s, colon + 1, s.len)
      if op == "tap" { xt.key_tap(d, a, 70) msleep(200) }
      elif op == "wait" { msleep(int(cstr.atof(a) * 1000.0)) }
      elif op == "shot" {
         def img = xt.capture(d, win)
         if !xt.save_png(img, shot_prefix + "-" + a + ".png") { print("drive: shot failed", a) }
      }
      elif op == "mark" { file_append(marks, to_str(ticks() / 1000000) + " " + a + "\n") }
      elif op == "look" {
         def list v = _nums(a)
         def int n = v.len > 2 ? int(v[2]) : 12
         def int dx = int(float(v[0]) / float(n))
         def int dy = int(float(v[1]) / float(n))
         for i in range(n) { xt.move_by(d, dx, dy) msleep(20) }
      }
      elif op == "at" {
         def list v = _nums(a)
         xt.move_to(d, int(v[0]) + ox, int(v[1]) + oy)
         msleep(50)
      }
      elif op == "down" { xt.button(d, cstr.atoi(a), true) }
      elif op == "up" { xt.button(d, cstr.atoi(a), false) }
      else { print("drive: unknown token", s) }
   }
   ""
}

fn run(str tag, str dir, list cmd, str drive_path, dict opts={}) int {
   "Launches `cmd` with its log at DIR/TAG.txt, waits for opts.waitfor (default \"] presented \", any scene shown), focuses the Nytrix window, replays the drive and stops the app. Returns 0 on success."
   def str log = dir + "/" + tag + ".txt"
   def str waitfor = opts.get("waitfor", "] presented ")
   def str title = opts.get("title", "Nytrix")
   def str marks = opts.get("marks", dir + "/marks.txt")
   def int settle = int(opts.get("settle_ms", 800))
   def list extra = opts.get("env", [])
   def int pid = launch(cmd, log, extra)
   if pid <= 0 { print("launch failed") return 1 }
   mut int i = 0
   while i < 900 {
      if !alive(pid) { break }
      if cstr.find(_read(log), waitfor) >= 0 { break }
      msleep(100)
      i += 1
   }
   if !alive(pid) { print("EXITED EARLY", stop(pid)) return 1 }
   def ptr d = xt.open()
   if !d { print("no X display") stop(pid) return 1 }
   mut int win = 0
   mut int tries = 0
   while win == 0 && tries < 200 { win = xt.find_window(d, title) if win == 0 { msleep(100) } tries += 1 }
   if win == 0 { print("no window titled", title) xt.close(d) stop(pid) return 1 }
   xt.focus(d, win)
   msleep(settle)
   def str note = drive(d, win, pid, read_drive(drive_path), dir + "/" + tag, marks)
   if note.len > 0 { print(note) }
   print("rss_kb", alive(pid) ? to_str(rss_kb(pid)) : "-")
   xt.close(d)
   stop(pid)
   0
}

;; ---- frame statistics -------------------------------------------------
def FRAME_NAMES = ["frame", "world", "ui", "draws", "tris", "cpu", "gpu", "update", "draw", "begin"]

fn frame_stats(str text, int skip=60) list {
   "Parses `[studio:frame] N v0 v1 ...` lines; drops the first `skip`. Returns [[index, [values]], ...]."
   mut list out = []
   for line in cstr.split(text, "\n") {
      def str l = to_str(line)
      if !cstr.startswith(l, "[studio:frame] ") { continue }
      def list w = cstr.split_words(cstr.str_slice(l, 15, l.len))
      if w.len < 2 { continue }
      mut list v = []
      mut bool good = true
      mut int k = 1
      while k < w.len && k <= 10 {
         def str t = to_str(w[k])
         def int c = load8(t, 0)
         if !((c >= 48 && c <= 57) || c == 45 || c == 46) { good = false break }
         v = append(v, cstr.atof(t))
         k += 1
      }
      if good { out = append(out, [cstr.atoi(to_str(w[0])), v]) }
   }
   if out.len <= skip { return [] }
   mut list kept = []
   for i in range(skip, out.len) { kept = append(kept, out[i]) }
   kept
}

fn _r2(f64 v) str { cstr.to_fixed(v >= 0.0 ? v + 0.005 : v - 0.005, 2) }

fn _fx(f64 v) str { cstr.pad_start(_r2(v), 9, " ") }

fn _pick(list s, f64 p) f64 {
   def int n = s.len
   mut int at = int(p * float(n))
   if at > n - 1 { at = n - 1 }
   float(s[at])
}

fn frame_report(str text) str {
   "Frame percentiles, slow-frame counts and the worst frames of a run log, as text."
   def list fr = frame_stats(text, 60)
   mut str out = to_str(fr.len) + " frames\n"
   if fr.len == 0 { return out }
   for i in range(FRAME_NAMES.len) {
      mut list col = []
      for f in fr { def list v = f[1] if v.len > i { col = append(col, float(v[i])) } }
      if col.len == 0 { continue }
      def list s = sorted(col)
      mut str nm = to_str(FRAME_NAMES[i])
      while nm.len < 6 { nm += " " }
      out += nm + " p50 " + _fx(_pick(s, 0.5)) + " p95 " + _fx(_pick(s, 0.95)) +
      " p99 " + _fx(_pick(s, 0.99)) + " p99.9 " + _fx(_pick(s, 0.999)) + " max " + _fx(float(s[s.len - 1])) + "\n"
   }
   mut int a = 0
   mut int b = 0
   mut int c = 0
   mut list keys = []
   for i in range(fr.len) {
      def f64 ms = float(fr[i][1][0])
      if ms > 8.33 { a += 1 }
      if ms > 16.7 { b += 1 }
      if ms > 33.0 { c += 1 }
      ;; Sort key: frame time in microseconds, then the row index.
      keys = append(keys, int(ms * 1000.0) * 1000000 + i)
   }
   out += "over 8.3ms " + to_str(a) + "  over 16.7ms " + to_str(b) + "  over 33ms " + to_str(c) + "\nworst:\n"
   def list ks = sorted(keys)
   mut int n = 0
   mut int j = ks.len - 1
   while j >= 0 && n < 10 {
      def list f = fr[int(ks[j]) % 1000000]
      mut str row = "  " + to_str(f[0])
      def list fv = f[1]
      for v in fv { row += " " + _r2(float(v)) }
      out += row + "\n"
      j -= 1
      n += 1
   }
   out
}

;; ---- presentation pacing ---------------------------------------------
fn _r1(f64 v) str { cstr.to_fixed(v + 0.05, 1) }

fn pace_report(str text, str label) str {
   "Present-interval pacing from `[pace] NS DT_SECONDS` lines after the scene is presented: interval percentiles, mean step-to-step change and long-interval counts, on one line."
   mut list ts = []
   mut list dts = []
   mut bool go = false
   for line in cstr.split(text, "\n") {
      def str l = to_str(line)
      if !go && cstr.find(l, "] presented ") >= 0 { go = true }
      if go && cstr.startswith(l, "[pace]") {
         def list f = cstr.split_words(l)
         if f.len >= 3 {
            def f64 ms = cstr.atof(to_str(f[1])) / 1000000.0
            def f64 dms = cstr.atof(to_str(f[2])) * 1000.0
            ts = append(ts, ms)
            dts = append(dts, dms)
         }
      }
   }
   if ts.len < 80 { return label + " too few [pace] lines (" + to_str(ts.len) + ")" }
   ;; Index the window directly: list.slice of these floats returned
   ;; mangled values (untyped-list float hazard).
   def int lo = 60
   def int hi = ts.len - 10
   mut list iv = []
   for i in range(lo + 1, hi) { iv = append(iv, float(ts[i]) - float(ts[i - 1])) }
   mut f64 ddsum = 0.0
   for i in range(lo + 2, hi) { ddsum += abs(float(dts[i]) - float(dts[i - 1])) }
   def int dn = hi - lo - 2
   def list s = sorted(iv)
   mut f64 dsum = 0.0
   for i in range(1, iv.len) { dsum += abs(float(iv[i]) - float(iv[i - 1])) }
   mut int a = 0
   mut int b = 0
   for v in iv { if float(v) > 20.0 { a += 1 } if float(v) > 34.0 { b += 1 } }
   mut str nm = label
   while nm.len < 14 { nm += " " }
   nm + " frames " + to_str(iv.len) + " interval p50 " + _r1(_pick(s, 0.5)) + " p95 " + _r1(_pick(s, 0.95)) + " p99 " + _r1(_pick(s, 0.99)) +
   " p99.9 " + _r1(_pick(s, 0.999)) + " max " + cstr.to_fixed(float(s[s.len - 1]) + 0.5, 0) + " ms | step-to-step change: interval " +
   _r2(dsum / float(max(1, iv.len - 1))) + " dt " + _r2(ddsum / float(max(1, dn))) + " ms | >20ms " + to_str(a) + " >34ms " + to_str(b)
}

;; ---- pose dump cutting ------------------------------------------------
fn _mark_int(str l) int {
   def int i = cstr.find(l, "\"m\":")
   if i < 0 { return -1 }
   mut int e = i + 4
   while e < l.len && load8(l, e) != 44 && load8(l, e) != 125 { e += 1 }
   cstr.atoi(cstr.strip(cstr.str_slice(l, i + 4, e)))
}

fn cut_moves(str suite, list wants, str out_jsonl, str out_marks) int {
   "Cuts GROUP/move spans out of SUITE/GROUP.jsonl using SUITE/GROUP.marks and writes one merged dump plus its marks. Returns the row count, or -1."
   mut str header = ""
   mut list rows = []
   mut list keys = []
   mut list mk_out = []
   for w in wants {
      def list gm = cstr.split(to_str(w), "/")
      if gm.len != 2 { print("bad move", w) return -1 }
      def str g = to_str(gm[0])
      def str mv = to_str(gm[1])
      mut list mk = []
      for l in cstr.split(_read(suite + "/" + g + ".marks"), "\n") {
         def list p = cstr.split_words(to_str(l))
         if p.len >= 2 { mk = append(mk, p) }
      }
      mut int idx = -1
      for k in range(mk.len) { if idx < 0 && to_str(mk[k][1]) == mv { idx = k } }
      if idx < 0 || idx + 1 >= mk.len { print("no mark", w) return -1 }
      def int t0 = cstr.atoi(to_str(mk[idx][0]))
      def int t1 = cstr.atoi(to_str(mk[idx + 1][0]))
      mk_out = append(mk_out, to_str(t0) + " " + cstr.str_slice(g, 0, g.len < 2 ? g.len : 2) + "/" + mv)
      mk_out = append(mk_out, to_str(t1) + " end")
      def list lines = cstr.split(_read(suite + "/" + g + ".jsonl"), "\n")
      if lines.len == 0 { continue }
      if header.len == 0 { header = to_str(lines[0]) }
      for k in range(1, lines.len) {
         def str l = to_str(lines[k])
         def int m = _mark_int(l)
         if m >= t0 && m < t1 {
            keys = append(keys, m * 1000000 + rows.len)
            rows = append(rows, l)
         }
      }
   }
   mut str body = header + "\n"
   def list sk = sorted(keys)
   for k in sk { body += to_str(rows[int(k) % 1000000]) + "\n" }
   file_write(out_jsonl, body)
   mut list mkeys = []
   for k in range(mk_out.len) { mkeys = append(mkeys, cstr.atoi(to_str(cstr.split_words(to_str(mk_out[k]))[0])) * 1000 + k) }
   mut str mtext = ""
   def list smk = sorted(mkeys)
   for k in smk { mtext += to_str(mk_out[int(k) % 1000]) + "\n" }
   file_write(out_marks, mtext)
   rows.len
}

;; ---- PNG tiling -------------------------------------------------------
;; 3x5 glyphs, 15 bits, top row first (same set as core.os.render.viewer.base.diagnostics.sheet).
def GLYPHS = {"0":31599,"1":11415,"2":29671,"3":29647,"4":23497,"5":31183,"6":31215,"7":29330,"8":31727,"9":31695,
   "a":11245,"b":27566,"c":14627,"d":27502,"e":31143,"f":31140,"g":14699,"h":23533,"i":29847,"j":4714,"k":23469,"l":18727,"m":24429,
   "n":27501,"o":11114,"p":27556,"q":11123,"r":27565,"s":14478,"t":29842,"u":23407,"v":23402,"w":23421,"x":23213,"y":23186,"z":29351,
   "-":448,".":2,":":1040,"_":7,"/":4772,"+":1488,"=":3640,"%":21157}

fn draw_text(any dst, int w, int h, int x, int y, str text, list rgb, int cell=2) {
   "Draws `text` in the 3x5 pixel font on an RGB buffer of w x h, with a dimmed backing box. `cell` is the pixel size of one font dot."
   def str low = cstr.lower(text)
   ;; Dark backing box so the label reads on any picture.
   def int bw = low.len * 4 * cell + cell
   def int bh = 7 * cell
   def int y0 = y - cell < 0 ? 0 : y - cell
   def int y1 = y + bh - cell > h ? h : y + bh - cell
   def int x0 = x - cell < 0 ? 0 : x - cell
   def int x1 = x + bw > w ? w : x + bw
   for yy in range(y0, y1) {
      for xx in range(x0, x1) {
         def int o = (yy * w + xx) * 3
         store8(dst, (load8(dst, o) * 85) >> 8, o) store8(dst, (load8(dst, o + 1) * 85) >> 8, o + 1) store8(dst, (load8(dst, o + 2) * 85) >> 8, o + 2)
      }
   }
   mut int px = x
   for i in range(low.len) {
      def int bits = int(GLYPHS.get(cstr.str_slice(low, i, i + 1), 0))
      for row in range(5) { for column in range(3) {
            if ((bits >> (14 - row * 3 - column)) & 1) == 1 {
               for oy in range(cell) { for ox in range(cell) {
                     def int ax = px + column * cell + ox
                     def int ay = y + row * cell + oy
                     if ax >= 0 && ay >= 0 && ax < w && ay < h {
                        def int o = (ay * w + ax) * 3
                        store8(dst, int(rgb[0]), o) store8(dst, int(rgb[1]), o + 1) store8(dst, int(rgb[2]), o + 2)
                     }
                  } }
            }
         } }
      px += 4 * cell
   }
}

fn tile(str out, list inputs, int cols=2, list crop=[], f64 scale=1.0, list labels=[], str header="", int tile_w=0) bool {
   "Tiles PNG files into one RGB sheet, row-major, `cols` per row. `crop` = [x, y, w, h] applies to each input before scaling; `tile_w` > 0 picks the scale that makes each tile that wide. `labels` names each tile, `header` titles the sheet. Missing or unreadable inputs leave a blank tile."
   mut list imgs = []
   mut int found = -1
   for p in inputs {
      mut any img = 0
      if file_exists(to_str(p)) {
         match file_read(to_str(p)) {
            ok(data) -> { img = png.decode(data) }
            err(e) -> { _ = e }
         }
      }
      if !is_dict(img) { print("tile: missing", p) img = 0 }
      elif found < 0 { found = imgs.len }
      imgs = append(imgs, img)
   }
   if found < 0 { return false }
   def dict first = imgs[found]
   def int cx = crop.len == 4 ? int(crop[0]) : 0
   def int cy = crop.len == 4 ? int(crop[1]) : 0
   def int cw = crop.len == 4 ? int(crop[2]) : int(first["width"])
   def int ch = crop.len == 4 ? int(crop[3]) : int(first["height"])
   mut f64 sc = scale
   if tile_w > 0 { sc = float(tile_w) / float(cw) }
   def int tw = max(1, int(float(cw) * sc))
   def int th = max(1, int(float(ch) * sc))
   def int c = max(1, min(cols, imgs.len))
   def int rws = (imgs.len + c - 1) / c
   def int top = header.len > 0 ? 24 : 0
   def int w = tw * c
   def int h = th * rws + top
   def bytes buf = bytes(w * h * 3)
   def ptr dst = buf
   for n in range(imgs.len) {
      def any im = imgs[n]
      def int bx = (n % c) * tw
      def int by = (n / c) * th + top
      if is_dict(im) {
         def dict img = im
         def int iw = int(img["width"])
         def int ih = int(img["height"])
         def int chn = int(img.get("channels", 4))
         def ptr src = img["data"]
         for y in range(th) {
            def int sy = cy + int(float(y) / sc)
            for x in range(tw) {
               def int sx = cx + int(float(x) / sc)
               def int o = ((by + y) * w + bx + x) * 3
               if sx < 0 || sy < 0 || sx >= iw || sy >= ih { continue }
               def int s = (sy * iw + sx) * chn
               store8(dst, load8(src, s), o)
               store8(dst, load8(src, s + (chn > 2 ? 1 : 0)), o + 1)
               store8(dst, load8(src, s + (chn > 2 ? 2 : 0)), o + 2)
            }
         }
      }
      if n < labels.len { draw_text(dst, w, h, bx + 6, by + 6, to_str(labels[n]), [200, 200, 215]) }
   }
   if top > 0 { draw_text(dst, w, h, 8, 6, header, [235, 235, 245], 3) }
   def data = png.encode({"width": w, "height": h, "channels": 3, "data": buf, "filter": 1})
   if !data { return false }
   match file_write(out, data) { ok(k) -> { _ = k return true } err(e) -> { _ = e return false } }
}
