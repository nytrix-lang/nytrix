;; Produce a Nytrix-vs-Khronos reference gallery using the native Ny runtime.
;; Usage: ny etc/labs/tests/code/probes/ui/visual/gltf_compare.ny [manifest] [captures] [report.html]
;; Inputs are newline-separated absolute model paths from Models-testing.md.
use core
use core.str as str
use core.os (file_read, file_write, getcwd)
use core.os.fs as fs
use core.os.path as path
use core.os.args (args)
use core.os.render.viewer.base.diagnostics.dump as dump
use core.os.subprocess (run_capture)

fn image_reference(str dir) str {
   for name in ["screenshot-skin-rigging", "screenshot", "screenshot_animated"] {
      for ext in ["png", "jpg", "jpeg", "webp", "gif"] {
         def img = path.join(dir, "screenshot/" + name + "." + ext)
         if fs.is_file(img) { return img }
      }
   }
   ""
}

fn escape_html(str value) str {
   str.str_replace(str.str_replace(str.str_replace(str.str_replace(value,
               "&", "&amp;"), "<", "&lt;"), ">", "&gt;"), "\"", "&quot;")
}

fn run(str manifest, str captures, str output) int {
   def loaded = file_read(manifest)
   if is_err(loaded) { print("gltf_compare: cannot read manifest: " + manifest) return 1 }
   def entries = str.split(unwrap(loaded), "\n")
   mut count, captured, referenced = 0, 0, 0
   mut html = "<!doctype html><html lang='en'><meta charset='utf-8'>" +
   "<title>Nytrix / Khronos glTF comparisons</title>" +
   "<style>body{background:#161820;color:#eee;font:16px system-ui;margin:20px auto;max-width:1200px}" +
   "article{border-top:1px solid #555;padding:12px}section{display:grid;grid-template-columns:1fr 1fr;gap:14px}" +
   "img{width:100%;max-height:380px;object-fit:contain;background:#292c34}p{color:#bbb}</style>" +
   "<h1>Nytrix vs Khronos glTF testing</h1>" +
   "<p>Reference screenshots may differ in camera, lighting, animation time, and tone mapping.</p>"
   for model in entries {
      def source = str.strip(to_str(model))
      if source.len == 0 { continue }
      count += 1
      def name = path.basename(source)
      def parent = path.dirname(path.dirname(source))
      def model_dir = path.basename(parent)
      def display = str.str_slice(name, 0, name.len - (str.endswith(str.lower(name), ".glb") ? 4 : 5))
      def shot = path.join(captures, dump.safe_name(display) + ".png")
      def reference_source = image_reference(parent)
      def reference_lower = str.lower(reference_source)
      def reference_frame0 = str.endswith(reference_lower, ".gif") || str.endswith(reference_lower, ".webp")
      mut reference = reference_source
      if reference_frame0 {
         ;; HTML <img> elements animate GIF/WebP. Extract frame zero to a
         ;; report-local PNG for deterministic, browser-independent comparisons.
         def frame = path.join(path.dirname(output), "gltf-reference-frame0-" + dump.safe_name(display) + ".png")
         def decoded = run_capture(["ffmpeg", "-nostdin", "-v", "error", "-i", reference_source, "-frames:v", "1", "-pix_fmt", "rgba", "-y", frame], [], nil, false)
         if bool(decoded.get("ok", false)) && fs.is_file(frame) {
            reference = frame
         } else {
            reference = ""
         }
      }
      if reference.len > 0 { referenced += 1 }
      def ok = fs.is_file(shot)
      if ok { captured += 1 }
      def anchor = str.str_replace(dump.safe_name(display), " ", "_")
      html += "<article id='" + escape_html(anchor) + "'><h2>" + to_str(count) + ". " + escape_html(model_dir) + " — " + (ok ? "captured" : "missing") + "</h2><section>"
      html += "<div><h3>" + (reference_frame0 ? "Khronos reference(frame 0)" : "Khronos reference") + "</h3>"
      if reference.len > 0 {
         def reference_abs = path.is_abs(reference) ? reference : path.join(getcwd(), reference)
         html += "<img loading='lazy' src='file://" + escape_html(reference_abs) + "'>"
      } else { html += "<p>Missing upstream reference or frame-zero decode failed</p>" }
      html += "</div><div><h3>Nytrix capture</h3>"
      if ok {
         def shot_abs = path.is_abs(shot) ? shot : path.join(getcwd(), shot)
         html += "<img loading='lazy' src='file://" + escape_html(shot_abs) + "'>"
      }
      html += "</div></section></article>"
   }
   html += "</html>"
   if is_err(file_write(output, html)) { print("gltf_compare: failed to write: " + output) return 1 }
   print("gltf_compare: " + to_str(captured) + "/" + to_str(count) + " captured; " + to_str(referenced) + "/" + to_str(count) + " references; " + output)
   captured == count && referenced == count && count > 0 ? 0 : 1
}

def cli = args()
def manifest = to_str(cli.get(1, "build/gltf-testing-manifest.txt"))
def captures = to_str(cli.get(2, "build/gltf-testing-renders"))
def output = to_str(cli.get(3, "build/gltf-testing-report.html"))
exit(run(manifest, captures, output))
