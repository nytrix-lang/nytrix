#!/usr/bin/env ny

;; Keywords: headless drive harness capture frame stats pose tile automation cli
;; drive - headless run harness for the engine (Ny replacement for the old
;; Python agent tools). Runs inside an X11/Xwayland session.
;;
;;   drive run TAG DIR DRIVE_FILE APP [ARGS...]
;;        start APP with its log at DIR/TAG.txt, wait for $WAITFOR (default
;;        "] presented ", any scene), replay DRIVE_FILE, shots at DIR/TAG-NAME.png,
;;        marks to $POSE_MARKS (default DIR/marks.txt), settle $SETTLE seconds
;;   drive stat LOG                         frame percentiles of a run log
;;   drive cut SUITE OUT.jsonl OUT.marks GROUP/move...   merge pose spans
;;   drive tile OUT.png [--cols N] [--crop X,Y,W,H] [--scale S] IN.png...
;;   drive tile ... [--labels a,b,..] [--header TEXT] [--width PX]
;;   drive shot OUT.png [TITLE]             capture one window (default Nytrix)
;;   drive pace LOG LABEL                   present pacing from [pace] lines
;;   drive anim list | drive MOVE [SLOW] | sheet MOVE SHOT_PREFIX OUT.png [PANIC]
;;        Museum animation dump: print a move's drive (line 1) and env
;;        (line 2), or tile its shots into one labelled sheet
;; Drive tokens are documented in core.os.render.viewer.base.harness.
module core.os.render.viewer.base.diagnostics.drive(main)
use core
use core.str as cstr
use core.os (env, file_read, exit)
use core.os.args as args
use core.os.render.viewer.base.harness as hx
use core.os.render.window.platform.linux.x11.xtest as xt
use core.os.render.viewer.play.player.diagnostics.animdump as anim

fn _env(str key, str fallback) str {
   def v = env(key)
   if v == nil { return fallback }
   to_str(v)
}

fn _usage() int {
   print("usage: drive run TAG DIR DRIVE APP [ARGS...] | stat LOG | cut SUITE OUT.jsonl OUT.marks G/move... | tile OUT.png [--cols N] [--crop X,Y,W,H] [--scale S] IN... | shot OUT.png [TITLE] | pace LOG LABEL | anim list|drive MOVE [SLOW]|sheet MOVE PREFIX OUT [PANIC]")
   2
}

fn main() int {
   def list a = args.args()
   if a.len < 2 { return _usage() }
   def str cmd = to_str(a[1])
   if cmd == "stat" && a.len >= 3 {
      match file_read(to_str(a[2])) {
         ok(t) -> { print(hx.frame_report(t)) return 0 }
         err(e) -> { _ = e print("cannot read", a[2]) return 1 }
      }
   }
   if cmd == "run" && a.len >= 6 {
      def str tag = to_str(a[2])
      def str dir = to_str(a[3])
      mut list app = []
      for i in range(5, a.len) { app = append(app, to_str(a[i])) }
      def dict opts = {
         "waitfor": _env("WAITFOR", "] presented "),
         "marks": _env("POSE_MARKS", dir + "/marks.txt"),
         "settle_ms": int(cstr.atof(_env("SETTLE", "0.8")) * 1000.0),
         "env": ["NY_UI_TIMEOUT=" + _env("NY_UI_TIMEOUT", "150"), "NY_UI_STUDIO_TRACE=0", "NY_UI_STUDIO_BENCH=" + _env("SB", "1")]
      }
      return hx.run(tag, dir, app, to_str(a[4]), opts)
   }
   if cmd == "cut" && a.len >= 6 {
      mut list want = []
      for i in range(5, a.len) { want = append(want, to_str(a[i])) }
      def int n = hx.cut_moves(to_str(a[2]), want, to_str(a[3]), to_str(a[4]))
      if n < 0 { return 1 }
      print("rows", n)
      return 0
   }
   if cmd == "tile" && a.len >= 4 {
      def str out = to_str(a[2])
      mut int cols = 2
      mut list crop = []
      mut f64 scale = 1.0
      mut list ins = []
      mut list labels = []
      mut str header = ""
      mut int width = 0
      mut int i = 3
      while i < a.len {
         def str s = to_str(a[i])
         if s == "--cols" && i + 1 < a.len { cols = cstr.atoi(to_str(a[i + 1])) i += 2 continue }
         if s == "--scale" && i + 1 < a.len { scale = cstr.atof(to_str(a[i + 1])) i += 2 continue }
         if s == "--labels" && i + 1 < a.len { labels = cstr.split(to_str(a[i + 1]), ",") i += 2 continue }
         if s == "--header" && i + 1 < a.len { header = to_str(a[i + 1]) i += 2 continue }
         if s == "--width" && i + 1 < a.len { width = cstr.atoi(to_str(a[i + 1])) i += 2 continue }
         if s == "--crop" && i + 1 < a.len {
            for p in cstr.split(to_str(a[i + 1]), ",") { crop = append(crop, cstr.atoi(to_str(p))) }
            i += 2
            continue
         }
         ins = append(ins, s)
         i += 1
      }
      if !hx.tile(out, ins, cols, crop, scale, labels, header, width) { print("tile failed") return 1 }
      print("tile", out)
      return 0
   }
   if cmd == "pace" && a.len >= 4 {
      match file_read(to_str(a[2])) {
         ok(t) -> { print(hx.pace_report(t, to_str(a[3]))) return 0 }
         err(e) -> { _ = e print("cannot read", a[2]) return 1 }
      }
   }
   if cmd == "anim" && a.len >= 3 {
      def str sub = to_str(a[2])
      if sub == "list" { print(cstr.join(anim.names(), " ")) return 0 }
      if sub == "drive" && a.len >= 4 {
         def str mv = to_str(a[3])
         def str d = anim.drive_text(mv)
         if d.len == 0 { print("unknown move", mv) return 1 }
         print(d)
         print(cstr.join(anim.env_pairs(mv, a.len >= 5 ? cstr.atoi(to_str(a[4])) : 25), " "))
         return 0
      }
      if sub == "sheet" && a.len >= 6 {
         def str mv = to_str(a[3])
         def int n = anim.frames(mv)
         if n == 0 { print("unknown move", mv) return 1 }
         def str head = a.len >= 7 && to_str(a[6]) == "1" ? mv + "  panic" : mv
         if !hx.tile(to_str(a[5]), anim.shot_paths(mv, to_str(a[4])), n, [], 1.0, anim.shot_labels(mv), head, 480) { print("sheet failed") return 1 }
         print(mv + ": " + to_str(a[5]))
         return 0
      }
   }
   if cmd == "shot" && a.len >= 3 {
      def ptr d = xt.open()
      if !d { print("no X display") return 1 }
      def int w = xt.find_window(d, a.len >= 4 ? to_str(a[3]) : "Nytrix")
      if w == 0 { print("no window") xt.close(d) return 1 }
      def bool ok = xt.save_png(xt.capture(d, w), to_str(a[2]))
      xt.close(d)
      if !ok { print("capture failed") return 1 }
      print("shot", a[2])
      return 0
   }
   _usage()
}

#main { exit(main()) }
