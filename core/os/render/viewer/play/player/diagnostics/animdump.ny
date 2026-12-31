;; Keywords: player animation dump sheet drive moves review headless
;; Player animation review: one setup and one filmed segment
;; per move, replayed from the first-person, behind and front cameras in slow
;; motion. `drive anim drive MOVE` prints the drive script and its env;
;; `drive anim sheet` tiles the shots into one labelled sheet per move.
;; The default move table uses the Museum test scene spawn points.
;; Keys are X keysyms; mouse 1 fires, 3 aims; F5 cycles first, behind, front.
;; In a segment `{s}` marks a shot.
;; References:
;; - core.os.render.viewer.base.harness
;; - core.os.render.viewer.base.diagnostics.drive
module core.os.render.viewer.play.player.diagnostics.animdump(moves, names, cams, drive_text, frames, env_pairs, shot_paths, shot_labels)
use core
use core.str as cstr

fn moves() dict {
   "Move table: name -> [setup, segment, spawn]."
   def str plaza = "0,0.3,32"
   def str wall = "0,0.3,1"
   def str sea = "1.5,0.4,88"
   def str spring = "6.0,0.6,58.6"
   def str high = "0,12,32"
   ;; Wheel: hold Tab, point up-left at the Elytra, release.
   def str wings = "+:Tab wait:.4 look:-40,-55 wait:.3 -:Tab wait:.4"
   mut dict m = dict(32)
   m["stand"] = ["tap:1 wait:1.0", "wait:.3 {s} down:3 wait:.5 {s} up:3 wait:.4", plaza]
   m["walk_run"] = ["tap:1 wait:1.0", "+:w wait:.6 {s} +:Shift_L wait:.8 {s} -:Shift_L -:w +:s wait:.6 {s} -:s +:a wait:.5 {s} -:a wait:.6", plaza]
   m["crouch"] = ["tap:1 wait:1.0", "+:Control_L wait:.6 {s} +:w wait:.5 {s} wait:.4 {s} -:w -:Control_L wait:.6", plaza]
   m["prone"] = ["tap:1 wait:1.0", "tap:c wait:1.2 {s} +:w wait:.7 {s} wait:.6 {s} -:w tap:space wait:1.2 {s}", plaza]
   m["prone_rifle"] = ["tap:2 wait:1.2", "tap:c wait:1.2 {s} down:3 wait:.5 {s} +:a wait:.5 {s} -:a up:3 tap:space wait:1.2", plaza]
   m["lean"] = ["tap:1 wait:1.0", "+:q wait:.5 {s} -:q +:e wait:.5 {s} -:e down:3 +:q wait:.5 {s} -:q up:3 wait:.4", plaza]
   m["slide"] = ["tap:1 wait:1.0", "+:Shift_L +:w wait:1.2 +:Control_L wait:.2 {s} wait:.3 {s} wait:.3 {s} -:Control_L -:w -:Shift_L wait:.8", plaza]
   m["jump"] = ["tap:1 wait:1.0", "+:w wait:.5 tap:space wait:.2 {s} wait:.3 {s} wait:.4 {s} -:w wait:.6", plaza]
   m["bhop"] = ["tap:0 wait:1.0", "+:Shift_L +:w wait:2.0 +:space wait:1.4 {s} wait:.3 {s} wait:.3 {s} wait:.3 {s} -:space -:w -:Shift_L wait:.8", "0,0.3,36,180"]
   m["roll"] = ["tap:0 wait:1.0", "+:w wait:.4 tap:z wait:.15 {s} wait:.2 {s} wait:.3 {s} -:w wait:.6", plaza]
   m["vault"] = ["tap:0 wait:1.0", "+:Shift_L +:w wait:1.4 tap:space wait:.2 {s} wait:.25 {s} wait:.3 {s} -:w -:Shift_L wait:.8", plaza]
   m["vault_rifle"] = ["tap:2 wait:1.2", "+:Shift_L +:w wait:1.4 tap:space wait:.2 {s} wait:.25 {s} wait:.3 {s} -:w -:Shift_L wait:.8", plaza]
   m["wallrun"] = ["tap:0 wait:1.0", "+:Shift_L +:w +:d wait:.7 tap:space wait:.25 {s} wait:.3 {s} wait:.3 {s} -:d -:w -:Shift_L wait:.8", wall]
   m["wallrun_gun"] = ["tap:1 wait:1.0", "+:Shift_L +:w +:d wait:.7 tap:space wait:.25 {s} wait:.3 {s} wait:.3 {s} -:d -:w -:Shift_L wait:.8", wall]
   m["flight"] = ["tap:0 wait:.8 " + wings, "wait:.6 tap:space wait:.4 {s} wait:.5 {s} tap:z wait:.3 {s} +:Control_L wait:.6 -:Control_L wait:1.5", spring]
   m["flight_gun"] = ["tap:1 wait:.8 " + wings, "wait:.6 tap:space wait:.4 {s} down:1 wait:.1 {s} up:1 wait:.4 {s} +:Control_L wait:.6 -:Control_L wait:1.5", spring]
   m["swim"] = ["wait:1.5", "+:w wait:.6 {s} +:space wait:.5 {s} -:space +:Control_L wait:.5 {s} -:Control_L -:w wait:.4", sea]
   m["fall_getup"] = ["wait:.1", "wait:1.0 {s} wait:.8 {s} wait:1.0 {s} tap:space wait:1.4 {s}", high]
   m["grapple"] = ["at:400,256 wait:1.0", "down:1 wait:1.6 {s} up:1 down:3 wait:2.0 {s} +:w wait:2.0 {s} -:w up:3 wait:.6 {s} wait:1.0", "-14,0.3,-27,0,10"]
   m["pickup"] = ["tap:1 wait:1.0", "tap:g wait:.4 {s} wait:.8 {s} tap:f wait:.5 {s} wait:.8", plaza]
   m["gravity"] = ["tap:1 wait:1.0", "wait:.2 {s} down:3 wait:.5 {s} up:3 wait:.4", plaza]
   m["katana"] = ["at:400,256 wait:1.0", "+:w down:1 wait:.6 {s} wait:.6 {s} up:1 wait:.8 down:1 wait:.6 {s} up:1 -:w wait:1.0", "-12,0.3,-2,135,-5"]
   m["punch"] = ["tap:0 wait:1.0", "down:1 wait:.1 {s} up:1 wait:.12 {s} down:3 wait:.1 {s} up:3 wait:.6", plaza]
   m["pistol"] = ["tap:1 wait:1.0", "down:3 wait:.5 {s} down:1 wait:.05 {s} up:1 up:3 tap:r wait:.6 {s} wait:.8", plaza]
   m["relay"] = ["tap:2 wait:1.2", "down:3 wait:.5 {s} down:1 wait:.1 {s} up:1 up:3 tap:r wait:.8 {s} wait:1.2", plaza]
   m["fan"] = ["tap:3 wait:1.2", "down:3 wait:.5 {s} down:1 wait:.05 {s} up:1 up:3 tap:r wait:.8 {s} wait:1.4", plaza]
   m["ridge"] = ["tap:4 wait:1.2", "wait:.2 {s} down:3 wait:.1 {s} wait:.6 {s} up:3 wait:.6", plaza]
   m
}

fn names() list {
   "Move names in table order."
   ["stand", "walk_run", "crouch", "prone", "prone_rifle", "lean", "slide", "jump", "bhop", "roll", "vault", "vault_rifle",
      "wallrun", "wallrun_gun", "flight", "flight_gun", "swim", "fall_getup", "grapple", "pickup", "gravity", "katana",
      "punch", "pistol", "relay", "fan", "ridge"]
}

fn cams() list { ["first", "behind", "front"] }

fn frames(str name) int {
   "Shots per camera for `name`, or 0 when unknown."
   def any mv = moves().get(name, 0)
   if !is_list(mv) { return 0 }
   cstr.split(to_str(mv[1]), "{s}").len - 1
}

fn drive_text(str name) str {
   "Drive script that films `name` from every camera, or an empty string."
   def any mv = moves().get(name, 0)
   if !is_list(mv) { return "" }
   mut str out = "wait:2.5 " + to_str(mv[0])
   def list parts = cstr.split(to_str(mv[1]), "{s}")
   def list cs = cams()
   for ci in range(cs.len) {
      if ci > 0 { out += " tap:F5 wait:.6" }
      out += " " + to_str(parts[0])
      for k in range(1, parts.len) { out += "shot:" + name + "-" + to_str(cs[ci]) + to_str(k) + to_str(parts[k]) }
   }
   out
}

fn env_pairs(str name, int slow=25) list {
   "Environment entries for filming `name` at `slow` percent time scale."
   def any mv = moves().get(name, 0)
   mut list out = ["NY_TIME_SCALE_PCT=" + to_str(slow)]
   if is_list(mv) { out = append(out, "NY_SPAWN=" + to_str(mv[2])) }
   if name=="katana" { out=append(out,"NY_HELD=4") }
   if name=="grapple" {
      out=append(out,"NY_HELD=1")
      out=append(out,"NY_FIT=1:Muzzle:Grapple")
      out=append(out,"NY_HOOK=-14,10.8,-36")
   }
   if name=="gravity" { out=append(out,"NY_FIT=0:Muzzle:Gravity") }
   out
}

fn shot_paths(str name, str prefix) list {
   "Shot files in sheet order (camera rows, frame columns) for shots written as PREFIX-NAME-CAMk.png."
   mut list out = []
   for c in cams() { for k in range(1, frames(name) + 1) { out = append(out, prefix + "-" + name + "-" + to_str(c) + to_str(k) + ".png") } }
   out
}

fn shot_labels(str name) list {
   "Tile labels matching shot_paths()."
   mut list out = []
   for c in cams() { for k in range(1, frames(name) + 1) { out = append(out, to_str(c) + " " + to_str(k)) } }
   out
}
