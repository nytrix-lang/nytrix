;; Shared transform increments. Angles enter the UI as degrees and the
;; renderer as radians. Quantize only components the user actually edited.
module core.os.render.viewer.graphics.geometry.snapping(move_labels, angle_labels, scale_labels, increment, quantize, component)
use core
use core.math (floor, clamp)

def list move_labels = ["0.01", "0.05", "0.1", "0.25", "0.5", "1", "5"]
def list angle_labels = ["1°", "5°", "15°", "30°", "45°", "90°"]
def list scale_labels = ["1%", "5%", "10%", "25%", "50%", "100%"]
def list moves = [0.01, 0.05, 0.1, 0.25, 0.5, 1.0, 5.0]
def list angles = [1.0, 5.0, 15.0, 30.0, 45.0, 90.0]
def list scales = [0.01, 0.05, 0.1, 0.25, 0.5, 1.0]

fn increment(int mode, int preset) f64 {
   if mode == 1 { return float(angles.get(preset, 15.0)) * 0.017453292519943295 }
   if mode == 2 { return float(scales.get(preset, 0.1)) }
   float(moves.get(preset, 0.1))
}

fn quantize(f64 value, f64 step, bool scale=false) f64 {
   if step <= 0.000001 || is_nan(step) || is_inf(step) { return value }
   def v = floor(abs(value) / step + 0.500000000001) * step
   if scale { return clamp(v, 0.02, 50.0) }
   value < 0.0 ? -v : v
}

fn component(dict settings, int mode, f64 initial, f64 value, bool force=false) f64 {
   if !force && (!settings.get("gizmo_snap", false) || abs(value - initial) < 0.0000001) { return value }
   def key = mode == 1 ? "angle_grid" : (mode == 2 ? "scale_grid" : "move_grid")
   quantize(value, increment(mode, int(settings.get(key, 2))), mode == 2)
}
