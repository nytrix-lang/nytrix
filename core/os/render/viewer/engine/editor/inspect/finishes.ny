;; Surface studies override just the three PBR factors. Keep alpha, textures,
;; emission and optical extensions so comparisons share the same inputs.
module core.os.render.viewer.engine.editor.inspect.finishes(names, factors, patch)
use core

def list names = ["Apply finish…", "Matte clay", "Porcelain", "Satin steel", "Chrome", "Copper", "Rubber", "Restore finish"]
def list factors = [
   [0.59, 0.32, 0.20, 0.0, 0.86],
   [0.86, 0.84, 0.78, 0.0, 0.18],
   [0.56, 0.57, 0.58, 1.0, 0.37],
   [0.55, 0.56, 0.55, 1.0, 0.045],
   [0.95, 0.64, 0.54, 1.0, 0.24],
   [0.025, 0.026, 0.03, 0.0, 0.72]
]

fn patch(dict scene, int index, int choice, list rgba, f64 metal, f64 rough) dict {
   if index < 0 || choice < 1 || choice >= names.len { return {} }
   def key = to_str(index)
   mut saved = scene.get("finish_originals", {})
   if choice == names.len - 1 {
      if !saved.contains(key) { return {} }
      def initial = saved.get(key)
      saved.remove(key)
      return initial
   }
   if !saved.contains(key) {
      saved[key] = {"mat_idx": index, "base_color": [rgba[0], rgba[1], rgba[2], rgba.get(3, 1.0)],
         "metallic": metal, "roughness": rough}
      scene["finish_originals"] = saved
   }
   def row = factors.get(choice - 1)
   {"mat_idx": index, "base_color": [row[0], row[1], row[2], rgba.get(3, 1.0)],
      "metallic": row[3], "roughness": row[4]}
}
