;; Normalized clipboard for the editable PBR properties of a material.
;; The inspector collects the current source values; applying a paste goes
;; through the normal material_tweak path so the scene updates every part
;; sharing the target material.
module core.os.render.viewer.engine.editor.inspect.material_clipboard(capture, paste, ready)
use core

def list _ALPHA_MODES = ["OPAQUE", "MASK", "BLEND"]

fn _pick(any values, str key, any fallback) any {
   if !is_dict(values) { return fallback }
   def any value = values.get(key, nil)
   is_nil(value) ? fallback : value
}

fn _f64(any value, f64 fallback, f64 lo, f64 hi) f64 {
   if !is_int(value) && !is_float(value) { return fallback }
   def x = float(value)
   if x != x { return fallback }
   if x < lo { return lo }
   if x > hi { return hi }
   x
}

fn _list4(any value, list fallback) list {
   if !is_list(value) || value.len < 4 { return clone(fallback) }
   mut out = []
   for i in range(4) {
      out = out.append(_f64(value.get(i), float(fallback.get(i, 0.0)), 0.0, 1.0))
   }
   out
}

fn _list3(any value, list fallback) list {
   if !is_list(value) || value.len < 3 { return clone(fallback) }
   mut out = []
   for i in range(3) {
      out = out.append(_f64(value.get(i), float(fallback.get(i, 0.0)), 0.0, 1.0))
   }
   out
}

fn _mode(any value) str {
   if !is_str(value) { return "OPAQUE" }
   def text = to_str(value)
   for mode in _ALPHA_MODES {
      if text == mode { return mode }
   }
   "OPAQUE"
}

fn ready(any clip) bool {
   "True when `clip` contains a captured material that `paste` can apply."
   if !is_dict(clip) || clip.len == 0 { return false }
   def base = _pick(clip, "base_color", nil)
   def emissive = _pick(clip, "emissive_factor", nil)
   is_list(base) && base.len == 4 && is_list(emissive) && emissive.len == 3 &&
   is_str(_pick(clip, "alpha_mode", nil))
}

fn capture(any values) dict {
   "Return an immutable snapshot of normalized material properties from inspector values."
   def list base = _list4(_pick(values, "base_color", []), [1.0, 1.0, 1.0, 1.0])
   def list emissive = _list3(_pick(values, "emissive_factor", []), [0.0, 0.0, 0.0])
   mut out = {
      "base_color": base,
      "emissive_factor": emissive,
      "emissive_strength": _f64(_pick(values, "emissive_strength", 1.0), 1.0, 0.0, 64.0),
      "metallic": _f64(_pick(values, "metallic", 1.0), 1.0, 0.0, 1.0),
      "roughness": _f64(_pick(values, "roughness", 1.0), 1.0, 0.0, 1.0),
      "alpha_mode": _mode(_pick(values, "alpha_mode", "OPAQUE")),
      "alpha_cutoff": _f64(_pick(values, "alpha_cutoff", 0.5), 0.5, 0.0, 1.0),
      "occlusion_strength": _f64(_pick(values, "occlusion_strength", 1.0), 1.0, 0.0, 1.0),
      "normal_scale": _f64(_pick(values, "normal_scale", 1.0), 1.0, 0.0, 2.0),
      "double_sided": is_bool(_pick(values, "double_sided", false)) ? bool(_pick(values, "double_sided", false)) : false
   }
   if bool(_pick(values, "has_transmission", false)) {
      out["transmission_factor"] = _f64(_pick(values, "transmission", 0.0), 0.0, 0.0, 1.0)
   }
   if bool(_pick(values, "has_ior", false)) || bool(_pick(values, "has_transmission", false)) {
      out["ior"] = _f64(_pick(values, "ior", 1.5), 1.5, 1.0, 2.5)
   }
   out
}

fn paste(any clip, int mat_idx) dict {
   "Return a fresh material tweak patch for `mat_idx`, or an empty dict if invalid."
   if mat_idx < 0 || !ready(clip) { return {} }
   def base = _pick(clip, "base_color", [])
   def emissive = _pick(clip, "emissive_factor", [])
   mut out = {
      "mat_idx": mat_idx,
      "base_color": [float(base[0]), float(base[1]), float(base[2]), float(base[3])],
      "emissive_factor": [float(emissive[0]), float(emissive[1]), float(emissive[2])],
      "emissive_strength": _f64(_pick(clip, "emissive_strength", 1.0), 1.0, 0.0, 64.0),
      "metallic": _f64(_pick(clip, "metallic", 1.0), 1.0, 0.0, 1.0),
      "roughness": _f64(_pick(clip, "roughness", 1.0), 1.0, 0.0, 1.0),
      "alpha_mode": _mode(_pick(clip, "alpha_mode", "OPAQUE")),
      "alpha_cutoff": _f64(_pick(clip, "alpha_cutoff", 0.5), 0.5, 0.0, 1.0),
      "occlusion_strength": _f64(_pick(clip, "occlusion_strength", 1.0), 1.0, 0.0, 1.0),
      "normal_scale": _f64(_pick(clip, "normal_scale", 1.0), 1.0, 0.0, 2.0),
      "double_sided": is_bool(_pick(clip, "double_sided", false)) ? bool(_pick(clip, "double_sided", false)) : false
   }
   if clip.contains("transmission_factor") {
      out["transmission_factor"] = _f64(_pick(clip, "transmission_factor", 0.0), 0.0, 0.0, 1.0)
   }
   if clip.contains("ior") {
      out["ior"] = _f64(_pick(clip, "ior", 1.5), 1.5, 1.0, 2.5)
   }
   out
}
