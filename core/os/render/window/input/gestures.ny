;; Keywords: ui input touch gesture tap pan pinch rotate
;; Stateful touch gesture recognition over normalized contact events.
;; References:
;; - core.os.render.window.input
module core.os.render.window.input.gestures(new_tracker, feed, active_count, reset)
use core
use core.math
use core.str as str

fn new_tracker(f64 slop=8.0) dict {
   {"contacts": [], "mode": "idle", "slop": max(1.0, float(slop)),
      "center_x": 0.0, "center_y": 0.0, "distance": 1.0, "angle": 0.0}
}

fn _find(list contacts, any id) int {
   mut i = 0
   while i < contacts.len {
      if contacts.get(i, dict(0)).get("id", nil) == id { return i }
      i += 1
   }
   -1
}

fn _point(any contact) list { [float(contact.get("x", 0.0)), float(contact.get("y", 0.0))] }

fn _pair(list contacts) list {
   if contacts.len < 2 { return [0.0, 0.0, 1.0, 0.0] }
   def a = contacts.get(0, dict(0))
   def b = contacts.get(1, dict(0))
   def ax, ay = float(a.get("x", 0.0)), float(a.get("y", 0.0))
   def bx, by = float(b.get("x", 0.0)), float(b.get("y", 0.0))
   def dx, dy = bx - ax, by - ay
   [(ax + bx) * 0.5, (ay + by) * 0.5, max(0.001, sqrt(dx * dx + dy * dy)), atan2(dy, dx)]
}

fn _angle_delta(f64 next, f64 prev) f64 {
   mut d = float(next) - float(prev)
   while d > 3.141592653589793 { d -= 6.283185307179586 }
   while d < -3.141592653589793 { d += 6.283185307179586 }
   d
}

fn active_count(any tracker) int {
   is_dict(tracker) && is_list(tracker.get("contacts", 0)) ? tracker.get("contacts", []).len : 0
}

fn reset(any tracker, f64 slop=8.0) dict {
   new_tracker(slop)
}

fn feed(any tracker, any id, str phase, f64 x, f64 y) list {
   "Returns [updated tracker, emitted gesture records] for one contact event."
   if !is_dict(tracker) || is_nil(id) { return [tracker, []] }
   def p = str.lower(str.strip(phase))
   mut contacts = tracker.get("contacts", [])
   if !is_list(contacts) { contacts = [] }
   mut events = []
   mut mode = to_str(tracker.get("mode", "idle"))
   def idx = _find(contacts, id)
   if p == "down" || p == "start" || p == "began" {
      if idx >= 0 { return [tracker, []] }
      def contact = {"id": id, "x": x, "y": y, "start_x": x, "start_y": y, "last_x": x, "last_y": y}
      contacts = contacts.append(contact)
      if contacts.len == 1 {
         mode = "tap"
      } elif contacts.len == 2 {
         if mode == "pan" {
            def prev = contacts.get(0, dict(0))
            events = events.append({"type": "pan", "phase": "cancel", "id": prev.get("id", nil),
                  "x": prev.get("start_x", 0.0), "y": prev.get("start_y", 0.0), "dx": 0.0, "dy": 0.0})
         }
         mode = "pinch"
         def pair = _pair(contacts)
         tracker["center_x"] = pair.get(0, 0.0)
         tracker["center_y"] = pair.get(1, 0.0)
         tracker["distance"] = pair.get(2, 1.0)
         tracker["angle"] = pair.get(3, 0.0)
         events = events.append({"type": "pinch", "phase": "begin", "x": pair.get(0, 0.0),
               "y": pair.get(1, 0.0), "dx": 0.0, "dy": 0.0, "scale": 1.0, "rotation": 0.0})
      } else {
         mode = "blocked"
      }
   } elif p == "move" || p == "motion" {
      if idx < 0 { return [tracker, []] }
      mut contact = contacts.get(idx, dict(0))
      def last_x, last_y = float(contact.get("x", x)), float(contact.get("y", y))
      contact["last_x"] = last_x
      contact["last_y"] = last_y
      contact["x"] = x
      contact["y"] = y
      contacts[idx] = contact
      if mode == "pinch" && contacts.len >= 2 {
         def pair = _pair(contacts)
         def scale = float(pair.get(2, 1.0)) / max(0.001, float(tracker.get("distance", 1.0)))
         def rotation = _angle_delta(float(pair.get(3, 0.0)), float(tracker.get("angle", 0.0)))
         def dx = float(pair.get(0, 0.0)) - float(tracker.get("center_x", 0.0))
         def dy = float(pair.get(1, 0.0)) - float(tracker.get("center_y", 0.0))
         events = events.append({"type": "pinch", "phase": "update", "x": pair.get(0, 0.0),
               "y": pair.get(1, 0.0), "dx": dx, "dy": dy, "scale": scale, "rotation": rotation})
         tracker["center_x"] = pair.get(0, 0.0)
         tracker["center_y"] = pair.get(1, 0.0)
         tracker["distance"] = pair.get(2, 1.0)
         tracker["angle"] = pair.get(3, 0.0)
      } elif mode == "tap" && contacts.len == 1 {
         def sx, sy = float(contact.get("start_x", x)), float(contact.get("start_y", y))
         def dx, dy = x - sx, y - sy
         if sqrt(dx * dx + dy * dy) >= float(tracker.get("slop", 8.0)) {
            mode = "pan"
            events = events.append({"type": "pan", "phase": "begin", "id": id,
                  "x": sx, "y": sy, "dx": dx, "dy": dy})
         }
      } elif mode == "pan" && contacts.len == 1 {
         events = events.append({"type": "pan", "phase": "update", "id": id,
               "x": contact.get("start_x", x), "y": contact.get("start_y", y),
               "dx": x - last_x, "dy": y - last_y})
      }
   } elif p == "up" || p == "end" || p == "ended" || p == "cancel" || p == "cancelled" {
      if idx < 0 { return [tracker, []] }
      def contact = contacts.get(idx, dict(0))
      def cancelled = p == "cancel" || p == "cancelled"
      if mode == "pinch" {
         def pair = _pair(contacts)
         events = events.append({"type": "pinch", "phase": cancelled ? "cancel" : "end",
               "x": pair.get(0, 0.0), "y": pair.get(1, 0.0), "dx": 0.0, "dy": 0.0,
               "scale": 1.0, "rotation": 0.0})
      } elif mode == "pan" {
         events = events.append({"type": "pan", "phase": cancelled ? "cancel" : "end",
               "id": id, "x": x, "y": y, "dx": 0.0, "dy": 0.0})
      } elif mode == "tap" && !cancelled && contacts.len == 1 {
         def dx, dy = x - float(contact.get("start_x", x)), y - float(contact.get("start_y", y))
         if sqrt(dx * dx + dy * dy) < float(tracker.get("slop", 8.0)) {
            events = events.append({"type": "tap", "id": id, "x": x, "y": y})
         }
      }
      mut rest = []
      mut i = 0
      while i < contacts.len { if i != idx { rest = rest.append(contacts.get(i)) } i += 1 }
      contacts = rest
      mode = contacts.len == 0 ? "idle" : "blocked"
   } else {
      return [tracker, []]
   }
   tracker["contacts"] = contacts
   tracker["mode"] = mode
   [tracker, events]
}
