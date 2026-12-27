;; Native Museum regression runner. Replaces the old museum.py and museum_suite.py.
;;
;;   ny etc/labs/tests/bench/graphics/museum.ny suite [--compiler P] [--output D] [--jobs N]
;;        [--levels 0 2] [--engine] [--throughput] [--only STEM...]
;;   ny etc/labs/tests/bench/graphics/museum.ny views BINARY OUTPUT --backend vk|gl
;;        [--cameras N...] [--extras] [--poses] [--diagnostics] [--compare DIR]
;;
;; suite  compiles and runs the embedded probes at each -O level inside throw-away
;;        profiles. Results land in OUTPUT/results.json, logs next to them.
;; views  captures live Engine bookmarks of a compiled etc/labs/editor.ny on a private
;;        display, checks every image and writes OUTPUT/contact.png.
;; Child processes are started through env(1) so each gets an isolated HOME.
use core
use core.str as str
use core.math (min, max)
use core.os (file_read, file_write, getcwd, env)
use core.os.args (args)
use core.os.path as path
use core.os.fs as fs
use core.os.thread (thread_spawn, thread_join)
use core.os.subprocess (run_capture)
use core.os.time (monotonic_ns)
use core.math.parse.img as img
use core.os.ui.font.truetype as ttf

def PROBE_DIR = "etc/labs/tests/code/probes"
def FOCUS = ["gltf-import-probes", "ui/museum-native", "ui/player-rig", "ui/gltf-stress",
   "ui/gltf-primitives", "ui/gltf-compose", "ui/gltf-cameras", "ui/gltf-cameras-prism",
   "ui/editor-scene-workspace", "ui/engine-startup-async", "ui/viewer-cli-invariants",
   "ui/engine-commands", "ui/engine-loading", "ui/engine-viewport-integration"]
def BAD_TRACE = ["Unknown physics command", "Invalid shading mode", "mesh.parse_failed", "VK_ERROR",
   "validation error", "Could not allocate", "Invalid collider", "Cannot compile the material inspection shader"]
def SHEET_BG = [16, 23, 25, 255]

;; ---------------------------------------------------------------- helpers
fn opt_list(list ag, str name) list {
   "Values after `name` up to the next `--option`."
   mut out = []
   mut i = 0
   while i < ag.len && to_str(ag.get(i)) != name { i += 1 }
   i += 1
   while i < ag.len && !str.startswith(to_str(ag.get(i)), "--") {
      out = out.append(to_str(ag.get(i)))
      i += 1
   }
   out
}

fn has(list ag, str name) bool { ag.contains(name) }

fn abs_path(str p) str { path.is_abs(p) ? p : path.join(getcwd(), p) }

fn root_dir() str {
   mut r = to_str(env("NYTRIX_ROOT"))
   if r.len == 0 || r == "0" { r = getcwd() }
   r
}

fn mkdirs(str p) bool { bool(run_capture(["mkdir", "-p", p], [], nil, false).get("ok", false)) }

fn rmtree(str p) bool { bool(run_capture(["rm", "-rf", p], [], nil, false).get("ok", false)) }

fn write_text(str p, str text) bool { is_ok(file_write(p, text)) }

fn read_text(str p) str {
   def r = file_read(p)
   is_err(r) ? "" : to_str(unwrap(r))
}

fn seconds_since(int t0) f64 { float((monotonic_ns() - t0) / 1000000) / 1000.0 }

fn fixed2(f64 v) str { str.to_fixed(v, 2) }

fn isolated_env(str home) list {
   ["HOME=" + home, "XDG_CONFIG_HOME=" + home, "XDG_DATA_HOME=" + home, "XDG_CACHE_HOME=" + home,
      "TMPDIR=" + home, "NYTRIX_ROOT=" + root_dir(), "NY_EDITOR_PROJECT_ROOT=" + home,
      "PULSE_SERVER=unix:" + home + "/disabled"]
}

fn child(str home, list envv, list argv, int limit_sec) dict {
   "Runs argv under timeout(1) in `home` with `envv` added, merged output captured."
   run_capture(["env", "-C", home] + envv + ["timeout", to_str(limit_sec)] + argv, [], nil, false)
}

;; ---------------------------------------------------------------- suite
fn shape_program(str text) list {
   "Returns [source, marker] for a compile_and_run shape, or [] when unsupported."
   def start_tag = "source ny <<'NY'\n"
   ;; Keep UTF-8 paths intact. Search offsets are bytes while slice uses
   ;; code points, so slicing by the position of NY can leak the terminator.
   def parts = str.split(text, start_tag)
   if parts.len != 2 || str.find(text, "expect compile_and_run") < 0 { return [] }
   def body = str.split(parts[1], "\nNY\n")
   if body.len < 2 { return [] }
   mut marker = ""
   for key in ["expect_message \"", "expect_stdout \""] {
      def fields = str.split(text, key)
      if fields.len > 1 {
         def value = str.split(fields[1], "\"")
         if value.len > 1 { marker = value[0] break }
      }
   }
   if marker.len == 0 { return [] }
   [body[0]+"\n", marker]
}

fn suite_case(any task) list {
   def src = to_str(task.get(0))
   def level = int(task.get(1))
   def out = to_str(task.get(2))
   def compiler = to_str(task.get(3))
   def stem = path.basename(src)
   def name = str.str_slice(stem, 0, stem.len - (str.endswith(stem, ".nshape") ? 7 : 3)) + "-O" + to_str(level)
   def t0 = monotonic_ns()
   def work = path.join(out, "work-" + name)
   mkdirs(work)
   def text = task.len>4 ? to_str(task[4]) : read_text(src)
   mut program = text
   mut marker = ""
   mut status = "pass"
   mut log = ""
   if str.endswith(src, ".nshape") {
      def shape = shape_program(text)
      if shape.len == 0 { status = "unsupported" } else { program = to_str(shape.get(0)) marker = to_str(shape.get(1)) }
   }
   if status == "pass" {
      def prog = path.join(work, "probe.ny")
      def exe = path.join(work, "probe")
      write_text(prog, program)
      def e = isolated_env(work)
      def built = child(work, e, [compiler, "-O" + to_str(level), "--native-only", "--run=none", "--no-progress",
            "--warn=none", "--output=" + exe, prog], 300)
      log = to_str(built.get("stdout", ""))
      if !bool(built.get("ok", false)) { status = "compile exit " + to_str(built.get("code", 1)) }
      else {
         ;; Import and composition probes resolve fixtures relative to the
         ;; repository. Keep the profile, editor project and scratch files isolated.
         def ran = child(root_dir(), e, [exe], 240)
         log = log + to_str(ran.get("stdout", ""))
         if !bool(ran.get("ok", false)) { status = "exit " + to_str(ran.get("code", 1)) }
         elif marker.len > 0 && str.find(log, marker) < 0 { status = "missing success marker" }
      }
   } else { log = "Unsupported shape. Run with the main shape runner.\n" }
   write_text(path.join(out, name + ".log"), log)
   rmtree(work)
   [name, status, seconds_since(t0)]
}

fn suite_worker(any tasks) list {
   mut out = []
   for t in tasks { out = out.append(suite_case(t)) }
   out
}

fn run_pool(list tasks, int jobs) list {
   "Runs suite cases on `jobs` threads (striped), returning results in task order."
   def n = max(1, min(jobs, tasks.len))
   mut stripes = []
   for w in 0..(n - 1) { stripes = stripes.append([]) }
   mut i = 0
   for t in tasks { stripes[i % n] = stripes[i % n].append(t) i += 1 }
   mut handles = []
   for s in stripes { handles = handles.append(thread_spawn(suite_worker, s)) }
   mut parts = []
   for h in handles { parts = parts.append(thread_join(h)) }
   mut out = []
   i = 0
   while i < tasks.len {
      out = out.append(parts[i % n][i / n])
      i += 1
   }
   out
}

fn gather(str base, str suffix) list {
   mut out = []
   for entry in fs.list_dir(base) {
      def n = to_str(entry)
      if str.endswith(n, suffix) { out = out.append(path.join(base, n)) }
   }
   out
}

fn bundled_shapes(str family, str folder="ui") dict {
   ;; Several UI probes now share one file. Keep their old command-line
   ;; stems and run each program independently with its own success marker.
   def text=read_text(path.join(PROBE_DIR, folder+"/"+family+".nshape"))
   def programs={}
   for block in str.split("\n"+text,"\nshape ") {
      def header=str.split(block," {")
      if header.len<2 { continue }
      def id=header[0]
      mut stem=id.replace("_","-")
      if id=="gltf_camera_bookmarks" { stem="gltf-cameras" }
      if id=="gltf_camera_bookmarks_prism" { stem="gltf-cameras-prism" }
      programs[path.join(PROBE_DIR,folder+"/"+stem+".nshape")]="shape "+block
   }
   programs
}

fn run_suite(list ag) int {
   def compiler = abs_path(str.strip(str_or(ag, "--compiler", "build/release/ny-full")))
   def out = abs_path(str_or(ag, "--output", "build/museum-tests"))
   def jobs = int(str.atoi(str_or(ag, "--jobs", "2")))
   def lv = opt_list(ag, "--levels")
   def levels = lv.len == 0 ? [0, 2] : lv.map(fn(x) { str.atoi(x) })
   def only = opt_list(ag, "--only")
   mkdirs(out)
   def bundled={}
   for family in ["engine","editor","gltf"] {
      def groups=bundled_shapes(family)
      for p in groups.keys() { bundled[p]=groups[p] }
   }
   mut sources = []
   for f in FOCUS { sources = sources.append(path.join(PROBE_DIR, f + ".nshape")) }
   for p in gather(path.join(PROBE_DIR, "physics"), ".nshape") {
      def base=path.basename(p)
      def shapes=bundled_shapes(str.str_slice(base,0,base.len-7),"physics")
      if shapes.len<=1 { sources=sources.append(p) }
      else {
         for id in shapes.keys() {
            bundled[id]=shapes[id]
            sources=sources.append(id)
         }
      }
   }
   if has(ag, "--throughput") { sources = sources + gather(path.join(PROBE_DIR, "physics"), "throughput.ny") }
   if has(ag, "--engine") {
      for p in bundled_shapes("engine").keys() {
         if !sources.contains(p) { sources=sources.append(p) }
      }
      for p in gather(path.join(PROBE_DIR, "ui"), ".nshape") {
         if str.startswith(path.basename(p), "engine-") && !sources.contains(p) { sources = sources.append(p) }
      }
   }
   if only.len > 0 {
      mut picked = []
      for p in sources {
         def b = path.basename(p)
         def stem = str.str_slice(b, 0, str.find(b, "."))
         if only.contains(stem) { picked = picked.append(p) }
      }
      for o in only {
         mut seen = false
         for p in picked { if str.startswith(path.basename(p), o + ".") { seen = true } }
         if !seen { print("museum: unknown probe " + o) return 2 }
      }
      sources = picked
   }
   mut tasks = []
   for p in sources.sort() {
      if !fs.is_file(p) && !bundled.contains(p) { print("museum: missing probe " + p) return 2 }
      for l in levels {
         def task=[p,l,out,compiler]
         tasks=tasks.append(bundled.contains(p) ? task.append(bundled[p]) : task)
      }
   }
   def t0 = monotonic_ns()
   def results = run_pool(tasks, jobs)
   mut json = "{\n"
   mut failed = []
   mut i = 0
   for r in results {
      def n = to_str(r.get(0))
      def st = to_str(r.get(1))
      print(n + " " + st + " " + fixed2(float(r.get(2))))
      json = json + "  \"" + n + "\": {\"status\": \"" + st + "\", \"seconds\": " + fixed2(float(r.get(2))) + "}" + (i + 1 < results.len ? ",\n" : "\n")
      if st != "pass" { failed = failed.append(n) }
      i += 1
   }
   write_text(path.join(out, "results.json"), json + "}\n")
   print("museum suite: " + to_str(results.len - failed.len) + "/" + to_str(results.len) + " passed in " + fixed2(seconds_since(t0)) + "s")
   if failed.len > 0 { print("Failed " + str.join(failed, ", ")) return 1 }
   0
}

fn str_or(list ag, str name, str fallback) str {
   mut i = 0
   while i < ag.len {
      if to_str(ag.get(i)) == name && i + 1 < ag.len { return to_str(ag.get(i + 1)) }
      i += 1
   }
   fallback
}

;; ---------------------------------------------------------------- views
fn luma(any image, int x, int y) int {
   def c = int(image.get("channels"))
   def d = image.get("data")
   def p = (y * int(image.get("width")) + x) * c
   c < 3 ? load8(d, p) : (load8(d, p) * 299 + load8(d, p + 1) * 587 + load8(d, p + 2) * 114) / 1000
}

fn luma_stats(any image, int x0, int y0, int x1, int y1) list {
   "Returns [mean, stddev] of the luma inside the rectangle (sampled on a 2px grid)."
   mut n = 0
   mut sum = 0
   mut sq = 0
   mut y = y0
   while y < y1 {
      mut x = x0
      while x < x1 {
         def v = luma(image, x, y)
         sum += v
         sq += v * v
         n += 1
         x += 2
      }
      y += 2
   }
   if n == 0 { return [0.0, 0.0] }
   def m = float(sum) / float(n)
   [m, float(max(0.0, float(sq) / float(n) - m * m)) ** 0.5]
}

fn rgb_at(any image, int x, int y) list {
   def c = int(image.get("channels"))
   def px = img.pixel(image, x, y)
   c >= 3 ? [px.get(0), px.get(1), px.get(2)] : [px.get(0), px.get(0), px.get(0)]
}

fn frame_hash(any image) int {
   def d = image.get("data")
   def n = int(image.get("width")) * int(image.get("height")) * int(image.get("channels"))
   mut a = 5381
   mut b = 7
   mut i = 0
   while i < n {
      def v = load8(d, i)
      a = (a * 33 + v) % 2147483629
      b = (b * 131 + v + 1) % 2147483587
      i += 1
   }
   a * 2147483587 + b
}

fn check_image(str name, str backend, str png, any image) str {
   "Returns an error message, or an empty string when the capture is plausible."
   def w = int(image.get("width"))
   def h = int(image.get("height"))
   if w < 640 || h < 360 || float(luma_stats(image, 0, 0, w, h).get(1)) < 5.0 { return "Empty or undersized image " + png }
   if name == "77" {
      ;; Pairs must agree even with the quantisation of block compression.
      def labels = ["sRGB midpoint", "NPOT", "vertex tint"]
      mut k = 0
      for fx in [0.28, 0.5, 0.72] {
         def a = rgb_at(image, int(fx * float(w) + 0.5), int(0.34 * float(h) + 0.5))
         def b = rgb_at(image, int(fx * float(w) + 0.5), int(0.54 * float(h) + 0.5))
         mut worst = 0
         for c in 0..2 { worst = max(worst, abs(int(a.get(c)) - int(b.get(c)))) }
         if worst > 6 { return to_str(labels.get(k)) + " mismatch " + to_str(a) + " " + to_str(b) + " in " + png }
         if k == 0 && abs(int(a.get(0)) - 188) > 6 { return "Incorrect transfer function " + to_str(a) + " in " + png }
         k += 1
      }
   }
   if ["78", "79", "80", "81"].contains(name) {
      ;; Empty cases still have a high-contrast frame and lettering.
      if float(luma_stats(image, w * 34 / 100, h * 34 / 100, w * 66 / 100, h * 66 / 100).get(1)) < 6.0 { return "Missing animated geometry in " + png }
   }
   if str.startswith(name,"tile-") {
      ;; Test the final draw, including the hybrid GPU partition. A valid
      ;; animation sample alone cannot prove that a stale draw was removed.
      def rgb=rgb_at(image,w/2,h/2)
      def int delta=int(rgb[0])-int(rgb[2])
      if name=="tile-red" && delta<24 { return "Missing warm tile in "+png }
      if name=="tile-blue" && delta> -24 { return "Missing cool tile in "+png }
      if name=="tile-hidden" {
         def backing=rgb_at(image,w*29/100,h/2)
         for c in 0..2 {
            if abs(int(rgb[c])-int(backing[c]))>16 { return "Hidden tile still drawn in "+png }
         }
      }
   }
   if backend == "vk" && name == "38" {
      ;; A bad view vector once left the brass vessel black behind a passing frame.
      if float(luma_stats(image, w * 2 / 5, h * 2 / 5, w * 3 / 5, h * 3 / 5).get(0)) < 15.0 { return "Lost brass reflections in " + png }
   }
   ""
}

fn capture(str binary, str out, str backend, list spec, list base_env, str home) str {
   "Runs one capture. Returns the png path, or throws via a leading '!' error string."
   def name = to_str(spec.get(0))
   def route = to_str(spec.get(1))
   def camera = int(spec.get(2))
   def opts = spec.get(3)
   def png = path.join(out, name + ".png")
   def log = path.join(out, name + ".log")
   run_capture(["rm", "-f", png], [], nil, false)
   mut e = base_env
   if spec.len>4 {
      e=e.append("NY_GLTF_AUTOPLAY=1").append("NY_UI_DUMP_POSE_TRACE=1")
      e=e.append("NY_UI_DUMP_ANIM_POSE_FRACTION="+to_str(spec[4]))
   }
   if name == "single" || name == "vsm" { e = e.append("NY_UI_SHADOW_MODE=" + name) }
   if name == "ssao" || name == "hbao" { e = e.append("NY_UI_AO_MODE=" + name) }
   def r = child(home, e, [binary, "--engine", "-" + backend, "--studio", route, "--camera", to_str(camera)]
      + opts + ["--dump", "--dump-path", png, "--dump-settle-frames", "5", "--timeout", "16"], 40)
   def trace = to_str(r.get("stdout", ""))
   write_text(log, trace)
   if !bool(r.get("ok", false)) || !fs.is_file(png) || str.find(trace, "[ui:dump]") < 0 {
      return "!" + log + " (exit " + to_str(r.get("code", 1)) + ")"
   }
   if str.find(trace, "[viewer] Camera " + to_str(camera) + " / ") < 0 { return "!Bad camera or rendering command in " + log }
   if (name=="follow" || name=="left") && str.find(trace,"Follow robot")<0 { return "!No live player rig in "+log }
   for bad in BAD_TRACE { if str.find(trace, bad) >= 0 { return "!Bad camera or rendering command in " + log } }
   if opts.contains("--physics") && str.find(trace, "[viewer] Physics") < 0 { return "!Physics command did not run in " + log }
   png
}

fn blit_tile(any sheet, any src, int left, int top, int width, int height) bool {
   def sw = int(src.get("width"))
   def sh = int(src.get("height"))
   def sc = int(src.get("channels"))
   def sd = src.get("data")
   def dd = sheet.get("data")
   def pitch = int(sheet.get("width"))
   def scale = min(float(width) / float(sw), float(height) / float(sh))
   def dw = max(1, int(float(sw) * scale))
   def dh = max(1, int(float(sh) * scale))
   mut y = 0
   while y < dh {
      def sy = y * sh / dh
      mut x = 0
      while x < dw {
         def sp = (sy * sw + x * sw / dw) * sc
         def dp = ((top + y) * pitch + left + x) * 4
         store8(dd, load8(sd, sp), dp)
         store8(dd, sc >= 3 ? load8(sd, sp + 1) : load8(sd, sp), dp + 1)
         store8(dd, sc >= 3 ? load8(sd, sp + 2) : load8(sd, sp), dp + 2)
         store8(dd, 255, dp + 3)
         x += 1
      }
      y += 1
   }
   true
}

fn contact_sheet(list pngs, str out) bool {
   def width = 400
   def height = 250
   def cols = 3
   def rows = (pngs.len + cols - 1) / cols
   def font = ttf.load_path(path.join(root_dir(), "etc/assets/fonts/jetbrains.ttf"))
   mut sheet = img.create(cols * width, rows * (height + 32), SHEET_BG)
   mut i = 0
   for p in pngs {
      def x = (i % cols) * width
      def y = (i / cols) * (height + 32)
      def im = img.load(p)
      if is_dict(im) { blit_tile(sheet, im, x, y, width - 4, height) }
      def stem = str.str_slice(path.basename(p), 0, path.basename(p).len - 4)
      mut label = stem
      for line in str.split(read_text(path.join(path.dirname(p), stem + ".log")), "\n") {
         def k = str.find(to_str(line), "[viewer] Camera ")
         if k >= 0 {
            def parts = str.split(to_str(line), "   ")
            label = stem + "   " + to_str(parts.get(parts.len - 1))
            break
         }
      }
      if font { sheet = img.draw_text(sheet, font, label, x + 10, y + height + 5, 15, [236, 241, 239, 255]) }
      i += 1
   }
   is_ok(img.save(sheet, out, "png"))
}

fn view_cases(list ag) list {
   mut cams = []
   def given = opt_list(ag, "--cameras")
   if given.len > 0 { for c in given { cams = cams.append(str.atoi(c)) } } else { for c in 1..85 { cams = cams.append(c) } }
   mut cases = []
   for c in cams { cases = cases.append([str.pad_start(to_str(c), 2, "0"), "--museum", c, []]) }
   if has(ag,"--poses") {
      ;; Merged duration is 12 seconds. Sample inside each STEP interval.
      for pose in [["red","0.0"],["blue","0.1"],["hidden","0.2"]] {
         cases=cases.append(["tile-"+pose[0],"--museum",81,[],pose[1]])
      }
   }
   if has(ag, "--extras") {
      cases = cases.append(["motion", "--museum-motion", 2, []])
      cases = cases.append(["servo", "--museum-servo", 1, []])
      ;; The lab's contact bay (camera 51, "Contacts") after 120 fixed steps.
      cases = cases.append(["bay", "--museum", 51, ["--physics", "step 120"]])
      cases = cases.append(["physics", "--museum", 54, ["--physics", "step 120"]])
      cases = cases.append(["follow", "--museum", 2, ["--physics", "follow"]])
      cases = cases.append(["left", "--museum", 2, ["--physics", "left"]])
      ;; Occlusion texture, two spotlights and normal-mapped tiles; fixed camera across modes.
      for mode in ["lit", "normals", "mr", "ao", "gi", "wireframe"] { cases = cases.append([mode, "--museum", 26, ["--shading", mode]]) }
   }
   if has(ag, "--diagnostics") {
      for mode in ["single", "vsm", "ssao", "hbao"] { cases = cases.append([mode, "--museum", 55, ["--sun-angle", "1.5"]]) }
      ;; Lab cameras: 51 "Contacts" (the contact bay), 38 "Motion Lab" (the
      ;; stage rig the ragdoll binds), 92 "Lab / Stair" (calibrated stair).
      for mode in ["bvh", "colliders", "ragdoll", "play"] {
         cases = cases.append([mode, "--museum", mode == "ragdoll" ? 38 : 51, ["--physics", mode]])
      }
      for v in [["motion", 5], ["servo", 7]] {
         for i in 1..int(v.get(1)) { cases = cases.append([to_str(v.get(0)) + "-" + to_str(i), "--museum-" + to_str(v.get(0)), i, []]) }
      }
      def list bay_cams = [51, 92, 38]
      for i in range(bay_cams.len) { cases = cases.append(["bay-" + to_str(i + 1), "--museum", int(bay_cams[i]), []]) }
   }
   cases
}

fn run_views(list ag) int {
   def pos = positionals_of(ag)
   if pos.len < 2 { print("usage: museum.ny views BINARY OUTPUT --backend vk|gl [--cameras N...] [--extras] [--poses] [--diagnostics] [--compare DIR]") return 2 }
   def binary = abs_path(to_str(pos.get(0)))
   def out = abs_path(to_str(pos.get(1)))
   def backend = str_or(ag, "--backend", "")
   if backend != "vk" && backend != "gl" { print("museum: --backend vk|gl is required") return 2 }
   def compare = str_or(ag, "--compare", "")
   mkdirs(out)
   def home = path.join(out, ".home")
   mkdirs(home)
   def e = isolated_env(home) + ["NY_UI_BACKEND=x11", "NY_EDITOR_LSP=0", "NY_EDITOR_BOOT=0", "NY_UI_RENDER_FALLBACK=0",
      "NY_SCENE_STAGE_TRACE=1", "NY_UI_STARTUP_TRACE=0", "NY_UI_TIMEOUT=25", "NY_UI_WINDOW_W=1280", "NY_UI_WINDOW_H=800"]
   mut passed = []
   mut failed = []
   mut hashes = dict(64)
   for spec in view_cases(ag) {
      def name = to_str(spec.get(0))
      def opts = spec.get(3)
      def res = capture(binary, out, backend, spec, e, home)
      mut err = str.startswith(res, "!") ? str.str_slice(res, 1, res.len) : ""
      if err.len == 0 {
         def image = img.load(res)
         if !is_dict(image) { err = "Unreadable image " + res }
         else {
            err = check_image(name, backend, res, image)
            if err.len == 0 && (str.find(name, "-") < 0 && (str.atoi(name) > 0 || name=="follow" || name=="left" || opts.contains("--shading"))) {
               def key = (opts.contains("--shading") ? "s" : "v") + to_str(frame_hash(image))
               if hashes.has(key) { err = "Duplicate frame " + name + " and " + to_str(hashes.get(key)) }
               else { hashes[key] = name }
            }
            if err.len == 0 && compare.len > 0 {
               def other = path.join(abs_path(compare), name + ".png")
               if fs.is_file(other) {
                  ;; Different BRDFs and shadows are expected. Check coarse composition.
                  def a = img.resize(img.convert_channels(image, 1), 64, 40)
                  def b = img.resize(img.convert_channels(img.load(other), 1), 64, 40)
                  mut diff = 0
                  for k in 0..2559 { diff += abs(load8(a.get("data"), k) - load8(b.get("data"), k)) }
                  def mae = float(diff) / 2560.0
                  print(name + " luma MAE " + fixed2(mae))
                  if mae > 100.0 { err = "Large renderer discrepancy " + name }
               }
            }
         }
      }
      if err.len == 0 { passed = passed.append(res) print(name + " OK") }
      else { failed = failed.append(name) print(name + " " + err) }
   }
   rmtree(home)
   if passed.len > 0 && !contact_sheet(passed, path.join(out, "contact.png")) { print("museum: contact sheet failed") }
   if failed.len > 0 { print("Failed views " + str.join(failed, ", ")) return 1 }
   0
}

fn positionals_of(list ag) list {
   "Arguments after the subcommand that are not options or option values."
   mut out = []
   mut i = 1
   while i < ag.len {
      def t = to_str(ag.get(i))
      if str.startswith(t, "--") {
         i += 1
         ;; options with values: skip every non-option token that follows
         while i < ag.len && !str.startswith(to_str(ag.get(i)), "--") { i += 1 }
      } else { out = out.append(t) i += 1 }
   }
   out
}

fn main() int {
   def ag = args()
   def cmd = ag.len > 1 ? to_str(ag.get(1)) : ""
   def rest = ag.slice(1, ag.len)
   if cmd == "suite" { return run_suite(rest) }
   if cmd == "views" {
      ;; Positionals may precede options, so hand the whole list over (index 0 = subcommand).
      return run_views(rest)
   }
   print("usage: museum.ny suite|views ... (see the header of this file)")
   ;; The test runner starts this file without arguments: that run only checks
   ;; that the runner compiles, so it is not an error. Unknown commands are.
   cmd == "" ? 0 : 2
}

exit(main())
