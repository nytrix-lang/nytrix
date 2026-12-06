;; Enumerate every entry in Khronos Models-testing.md using native Ny.
;; ny etc/labs/tests/code/probes/ui/visual/gltf_manifest.ny [Models-testing.md] [asset-root] [output]
use core
use core.str as str
use core.os (file_read, file_write, getcwd)
use core.os.fs as fs
use core.os.path as path
use core.os.args (args)

fn manifest(str catalog, str root, str output) int {
   def content = file_read(catalog)
   if is_err(content) { print("gltf_manifest: cannot read " + catalog) return 1 }
   def rows = str.split(unwrap(content), "\n")
   mut paths = ""
   mut total, count = 0, 0
   for row in rows {
      if !str.startswith(row, "| [") { continue }
      def parts = str.split(row, "](")
      if parts.len < 2 { continue }
      def tail = to_str(parts.get(1, ""))
      def suffixes = str.split(tail, "/README.md)")
      if suffixes.len < 2 { continue }
      total += 1
      def encoded = to_str(suffixes.get(0, ""))
      def name = str.str_replace(str.str_replace(str.str_replace(encoded,
               "%20", " "), "%E2%9D%A4", "❤"), "%E2%99%BB", "♻")
      def dir = path.join(root, name)
      mut model = ""
      def binary_dir = path.join(dir, "glTF-Binary")
      if fs.is_dir(binary_dir) {
         for file in fs.list_dir(binary_dir) {
            if str.endswith(str.lower(file), ".glb") { model = path.join(binary_dir, file) break }
         }
      }
      if model.len == 0 {
         def plain_dir = path.join(dir, "glTF")
         if fs.is_dir(plain_dir) {
            for file in fs.list_dir(plain_dir) {
               if str.endswith(str.lower(file), ".gltf") { model = path.join(plain_dir, file) break }
            }
         }
      }
      if model.len > 0 {
         paths += (path.is_abs(model) ? model : path.join(getcwd(), model)) + "\n"
         count += 1
      } else {
         print("gltf_manifest: missing " + name)
      }
   }
   if is_err(file_write(output, paths)) { print("gltf_manifest: could not write " + output) return 1 }
   print("gltf_manifest: " + to_str(count) + "/" + to_str(total) + " models -> " + output)
   total > 0 && count == total ? 0 : 1
}

def cli = args()
def catalog = to_str(cli.get(1, "tmp/reference/assets/models/gltf/tests/Models-testing.md"))
def root = to_str(cli.get(2, "tmp/reference/assets/models/gltf/tests"))
def output = to_str(cli.get(3, "build/gltf-testing-manifest.txt"))
exit(manifest(catalog, root, output))
