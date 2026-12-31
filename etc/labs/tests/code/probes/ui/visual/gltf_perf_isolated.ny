;; Run each Khronos glTF testing model in a fresh surface-free Vulkan
;; process. Each scene gets the full editor/inspector panel and real PNG readback.
;; Avoids carrying GPU resources, shader state, or previous model allocations
;; into the next model's frame-time results.
;;
;; Usage:
;; ny etc/labs/tests/code/probes/ui/visual/gltf_perf_isolated.ny [manifest] [out-dir] [start] [end]
;; Index range is one-based, inclusive. Default: every model.
use core
use core.str as str
use core.os (file_read, file_write, file_append, file_remove)
use core.os.args (args)
use core.os.path as path
use core.os.fs as fs
use core.os.subprocess (run_capture)

fn runner_signature(str manifest, str ny_bin) str {
   def ny_dir = path.dirname(ny_bin)
   def rigid_gpu_anim = common.env_toggle("NY_GLTF_RIGID_GPU_ANIM", false)
   def static_pose_gpu = common.env_toggle("NY_GLTF_STATIC_POSE_GPU", false)
   def fit_dist_env = common.env_trim("NY_UI_BATCH_FIT_DIST_SCALE")
   def fit_dist_scale = fit_dist_env.len > 0 ? fit_dist_env : "1.0"
   def vertex_material_batch = common.env_toggle("NY_UI_VERTEX_MATERIAL_BATCH", false)
   def force_merge = common.env_toggle("NY_UI_FORCE_MERGE_BEFORE_PACKED_UPLOAD", false)
   def merge_bake_model = common.env_toggle("NY_UI_MERGE_BAKE_MODEL", false)
   def merge_sort = common.env_toggle("NY_UI_MERGE_SORT", true)
   def files = [
      ny_bin, path.join(ny_dir, "ny-full"), path.join(ny_dir, "nyc"),
      "etc/labs/editor.ny", "etc/labs/tests/code/probes/ui/visual/gltf_perf_isolated.ny",
      "core/os/render/viewer/interface/toolkit/gui.ny", "core/os/render/mod.ny",
      "core/os/render/viewer/base/diagnostics/dump.ny", "core/os/render/viewer/base/host/runtime.ny",
      "core/os/render/viewer/base/host/app.ny", "core/os/render/viewer/engine/cli.ny",
      "core/os/render/backend/vk/mod.ny", "core/os/render/backend/vk/draw.ny",
      "core/os/render/backend/vk/pipeline/mod.ny", "core/os/render/backend/vk/renderer.ny",
      "core/os/render/viewer/graphics/scene/mod.ny", "core/os/render/viewer/graphics/scene/camera.ny",
      "core/os/render/viewer/base/host/bootstrap.ny", "core/os/render/viewer/engine/shell.ny",
      "core/os/render/window/mod.ny", "core/os/render/window/platform/mod.ny",
      "core/math/parse/3d/gltf/shared.ny", "core/math/parse/3d/gltf/load.ny",
      "core/math/parse/3d/gltf/mesh.ny", "core/math/parse/3d/gltf/scene.ny",
      "core/math/parse/3d/gltf/animation.ny", "core/math/parse/3d/gltf/material.ny",
      "core/math/parse/img/webp.ny",
      "etc/assets/shaders/circle.frag.glsl", "etc/assets/shaders/line.frag.glsl",
      "etc/assets/shaders/display.glsl", "core/os/render/viewer/graphics/lighting/mod.ny",
      "core/os/render/viewer/graphics/effects/postfx.ny", "core/os/render/viewer/engine/shots.ny",
      "etc/assets/shaders/lit.frag.glsl", "etc/assets/shaders/lit.vert.glsl",
      "etc/assets/shaders/ring.frag.glsl",
      "etc/assets/shaders/rounded.glsl", "etc/assets/shaders/sdf.vert.glsl",
      "etc/assets/shaders/sky.frag.glsl", "etc/assets/shaders/sky.vert.glsl",
      manifest
   ]
   def hashed = run_capture(["sha256sum"] + files, [], nil, false)
   if !bool(hashed.get("ok", false)) { return "" }
   "offscreen-v5|ny=" + ny_bin + "|1600x900|full_editor|vulkan|frames=24|batch_animate=1|pose=0.5" +
   "|rigid_gpu_anim=" + (rigid_gpu_anim ? "1" : "0") +
   "|static_pose_gpu=" + (static_pose_gpu ? "1" : "0") +
   "|fit_dist_scale=" + fit_dist_scale +
   "|vertex_material_batch=" + (vertex_material_batch ? "1" : "0") +
   "|force_merge=" + (force_merge ? "1" : "0") +
   "|merge_bake_model=" + (merge_bake_model ? "1" : "0") +
   "|merge_sort=" + (merge_sort ? "1" : "0") +
   "\n" + str.strip(to_str(hashed.get("stdout", "")))
}

fn valid_png(str shot) bool {
   def raw = file_read(shot)
   if is_err(raw) { return false }
   def bytes = unwrap(raw)
   if bytes.len < 24 { return false }
   if load8(bytes, 0) != 137 || load8(bytes, 1) != 80 || load8(bytes, 2) != 78 ||
   load8(bytes, 3) != 71 || load8(bytes, 4) != 13 || load8(bytes, 5) != 10 ||
   load8(bytes, 6) != 26 || load8(bytes, 7) != 10 { return false }
   if load8(bytes, 12) != 73 || load8(bytes, 13) != 72 || load8(bytes, 14) != 68 || load8(bytes, 15) != 82 { return false }
   def int width = load8(bytes, 16) * 16777216 + load8(bytes, 17) * 65536 + load8(bytes, 18) * 256 + load8(bytes, 19)
   def int height = load8(bytes, 20) * 16777216 + load8(bytes, 21) * 65536 + load8(bytes, 22) * 256 + load8(bytes, 23)
   width == 1600 && height == 900
}

fn remove_stale(str file) bool {
   if !fs.is_file(file) { return true }
   is_ok(file_remove(file))
}

fn create_dir(str directory) bool {
   if fs.is_dir(directory) { return true }
   bool(run_capture(["mkdir", "-p", directory], [], nil, false).get("ok", false))
}

fn valid_row(Result<str, int> result, str stem, str shot, str log_path, str meta_path, str signature) str {
   if is_err(result) || !fs.is_file(shot) || !fs.is_file(log_path) || !fs.is_file(meta_path) || !valid_png(shot) { return "" }
   def log_result = file_read(log_path)
   def meta_result = file_read(meta_path)
   if is_err(log_result) || is_err(meta_result) { return "" }
   def log_text = to_str(unwrap(log_result))
   if str.find(log_text, "[ui:offscreen] backend=none renderer=vulkan surface=none fallback=disabled gpu=ready") < 0 ||
   str.find(log_text, "[ui:batch:dock-layout] shot=full_editor windows=") < 0 ||
   str.find(log_text, "animation=on pose_fraction=0.5") < 0 ||
   str.find(log_text, "editor_main") < 0 || str.find(log_text, "@viewport") < 0 ||
   str.find(log_text, "inspector") < 0 ||
   str.find(log_text, "[ui:batch:complete] count=1") < 0 ||
   str.strip(to_str(unwrap(meta_result))) != signature { return "" }
   def rows = str.split(unwrap(result), "\n")
   if rows.len < 2 { return "" }
   def row = str.strip(to_str(rows.get(1, "")))
   def cells = str.split(row, ",")
   if cells.len != 10 || to_str(cells.get(0, "")) != stem { return "" }
   if int(str.atof(to_str(cells.get(1, "0")))) != 24 || str.atof(to_str(cells.get(2, "0"))) <= 0.0 { return "" }
   row
}

fn run(str manifest, str output, int first, int last) int {
   def input = file_read(manifest)
   if is_err(input) { print("gltf_isolated: cannot read " + manifest) return 1 }
   def ny_bin_env = common.env_trim("NY_GLTF_NY_BIN")
   def ny_bin = ny_bin_env.len > 0 ? ny_bin_env : "build/release/ny"
   def signature = runner_signature(manifest, ny_bin)
   if signature.len == 0 { print("gltf_isolated: cannot fingerprint renderer/toolchain inputs") return 1 }
   if !create_dir(output) || !create_dir(path.join(output, "renders")) || !create_dir(path.join(output, "rows")) {
      print("gltf_isolated: cannot create output directories") return 1
   }
   def lines = str.split(unwrap(input), "\n")
   def csv = path.join(output, "perf.csv")
   def header = "model,frames,mean_frame_ms,min_frame_ms,max_frame_ms,estimated_fps,mean_draws,mean_vertices,mean_renderer_cpu_ms,load_ms\n"
   if is_err(file_write(csv, header)) { print("gltf_isolated: cannot create " + csv) return 1 }
   mut total, success, failed = 0, 0, 0
   mut index = 0
   for raw in lines {
      def model = str.strip(to_str(raw))
      if model.len <= 0 { continue }
      index += 1
      if index < first || (last > 0 && index > last) { continue }
      total += 1
      if runner_signature(manifest, ny_bin) != signature {
         print("[gltf:isolated:abort] source or toolchain changed during run")
         return 1
      }
      def basename = path.basename(model)
      def lower = str.lower(basename)
      def extlen = str.endswith(lower, ".gltf") ? 5 : (str.endswith(lower, ".glb") ? 4 : 0)
      def stem = extlen > 0 ? str.str_slice(basename, 0, basename.len - extlen) : basename
      def row_path = path.join(output, "rows/" + to_str(index) + ".csv")
      def shot = path.join(output, "renders/" + stem + ".png")
      def log_path = path.join(output, "rows/" + to_str(index) + ".log")
      def meta_path = path.join(output, "rows/" + to_str(index) + ".meta")
      ;; Reconstruct the summary from completed one-model results on restart.
      ;; A difficult asset or a killed GPU process must not discard earlier
      ;; successful measurements from the same corpus.
      def previous = valid_row(file_read(row_path), stem, shot, log_path, meta_path, signature)
      if previous.len > 0 && is_ok(file_append(csv, previous + "\n")) {
         success += 1
         print("[gltf:isolated:cached] " + to_str(index) + " " + stem)
         continue
      }
      if !remove_stale(row_path) || !remove_stale(shot) || !remove_stale(log_path) || !remove_stale(meta_path) {
         failed += 1
         print("[gltf:isolated:fail] " + to_str(index) + " " + stem + " cannot clear stale artifacts")
         continue
      }
      print("[gltf:isolated] " + to_str(index) + " " + stem)
      def child = run_capture([
            "env", "-u", "DISPLAY", "-u", "WAYLAND_DISPLAY", "-u", "WAYLAND_SOCKET",
            "NY_UI_BACKEND=none",
            "NY_UI_HEADLESS=1",
            "NY_UI_HEADLESS_GUI=1",
            "NY_UI_OFFSCREEN_CAPTURE=1",
            "NYTRIX_VK_ALLOW_HEADLESS=1",
            "NY_UI_RENDER_FALLBACK=0",
            "NY_UI_FULLSCREEN=0",
            "NY_GLTF_AUTOPLAY=1",
            "NY_GLTF_RIGID_GPU_ANIM=" + (common.env_toggle("NY_GLTF_RIGID_GPU_ANIM", false) ? "1" : "0"),
            "NY_GLTF_STATIC_POSE_GPU=" + (common.env_toggle("NY_GLTF_STATIC_POSE_GPU", false) ? "1" : "0"),
            "NY_UI_BATCH_FIT_DIST_SCALE=" + (common.env_trim("NY_UI_BATCH_FIT_DIST_SCALE").len > 0 ? common.env_trim("NY_UI_BATCH_FIT_DIST_SCALE") : "1.0"),
            "NY_UI_VERTEX_MATERIAL_BATCH=" + (common.env_toggle("NY_UI_VERTEX_MATERIAL_BATCH", false) ? "1" : "0"),
            "NY_UI_FORCE_MERGE_BEFORE_PACKED_UPLOAD=" + (common.env_toggle("NY_UI_FORCE_MERGE_BEFORE_PACKED_UPLOAD", false) ? "1" : "0"),
            "NY_UI_MERGE_BAKE_MODEL=" + (common.env_toggle("NY_UI_MERGE_BAKE_MODEL", false) ? "1" : "0"),
            "NY_UI_MERGE_SORT=" + (common.env_toggle("NY_UI_MERGE_SORT", true) ? "1" : "0"),
            "NY_UI_BATCH_ANIMATE=1",
            "NY_UI_DUMP_ANIM_POSE_FRACTION=0.5",
            "NY_UI_WIDTH=1600",
            "NY_UI_HEIGHT=900",
            "NY_UI_WINDOW_W=1600",
            "NY_UI_WINDOW_H=900",
            "NY_UI_BATCH_DUMP_LIST=" + model,
            "NY_UI_BATCH_DUMP_DIR=" + path.join(output, "renders"),
            "NY_UI_BATCH_DUMP_EXT=png",
            "NY_UI_BATCH_DUMP_SETTLE_FRAMES=2",
            "NY_UI_BATCH_MODEL_TIMEOUT_SEC=180",
            "NY_UI_BATCH_PERF_FRAMES=24",
            "NY_UI_BATCH_PERF_CSV=" + row_path,
            "NY_UI_GUI_SHOT=full_editor",
            "NY_UI_LAYOUT_FILE=" + path.join(output, "engine-layout.txt"),
            "NY_UI_FITCAM_TRACE=1",
            ny_bin, "etc/labs/editor.ny", "--engine", "-vk", "-v"
         ], [], nil, false)
      def child_text = to_str(child.get("stdout", "")) + "\n" + to_str(child.get("stderr", ""))
      def log_ok = is_ok(file_write(log_path, child_text))
      if str.find(child_text, "[parse] error:") >= 0 ||
      str.find(child_text, "[E1002] error:") >= 0 ||
      str.find(child_text, "[E2001] error:") >= 0 ||
      str.find(child_text, "Compilation failed") >= 0 ||
      str.find(child_text, "NYIR to LLVM emission failed") >= 0 {
         print("[gltf:isolated:abort] engine compilation failed at " + to_str(index) + " " + stem + "; see " + log_path)
         return 1
      }
      if bool(child.get("ok", false)) && log_ok {
         _ = file_write(meta_path, signature + "\n")
      }
      def result = valid_row(file_read(row_path), stem, shot, log_path, meta_path, signature)
      mut valid = false
      if bool(child.get("ok", false)) && result.len > 0 {
         valid = is_ok(file_append(csv, result + "\n"))
      }
      if valid {
         success += 1
         print("[gltf:isolated:ok] " + to_str(index) + " " + stem)
      } else {
         failed += 1
         print("[gltf:isolated:fail] " + to_str(index) + " " + stem + " exit=" + to_str(child.get("code", -1)))
         _ = file_remove(meta_path)
      }
   }
   if runner_signature(manifest, ny_bin) != signature {
      print("[gltf:isolated:abort] source or toolchain changed during run")
      return 1
   }
   print("gltf_isolated: " + to_str(success) + "/" + to_str(total) + " complete, failed=" + to_str(failed) + " csv=" + csv)
   failed == 0 && success == total && total > 0 ? 0 : 1
}

def cli = args()
exit(run(to_str(cli.get(1, "build/gltf-testing-manifest-native.txt")),
      to_str(cli.get(2, "build/gltf-testing-offscreen")),
      int(str.atof(to_str(cli.get(3, "1")))),
      int(str.atof(to_str(cli.get(4, "0"))))))
