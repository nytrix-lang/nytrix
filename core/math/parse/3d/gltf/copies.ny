;; Fresh glTF JSON for copy-on-write edits. Preserve the complete GLB chunk tail.
module core.math.parse.3d.gltf.copies(read_source, write_copy)
use core
use core.math.bin (u32le, p32le)
use core.math.parse.data.json (json_decode, json_encode)
use core.math.parse.3d.gltf.shared as shared
use core.os (file_read, file_write, file_exists, file_remove)
use core.os.path as path
use core.str as str
use core.math.parse.3d.gltf.source as model_source
use core.math.parse.3d.gltf.source_paths as source_paths

fn read_source(str source, str dest) dict {
   if source.len == 0 || file_exists(dest) { return {} }
   source=source_paths.logical_path(source)
   def input = model_source.read(source)
   if is_err(input) { return {} }
   def str raw = unwrap(input)
   def binary = raw.len >= 20 && u32le(raw,0) == 0x46546C67
   def ext = binary ? ".glb" : ".gltf"
   if !str.endswith(str.lower(dest), ext) { return {} }
   def size = binary ? u32le(raw,12) : raw.len
   if binary && (size+20 > raw.len || u32le(raw,16) != 0x4E4F534A) { return {} }
   def payload = binary ? shared._gltf_copy_bytes(raw,20,size) : raw
   mut doc = json_decode(payload)
   if !is_dict(doc) { return {} }
   if path.dirname(source) != path.dirname(dest) {
      for field in ["buffers", "images"] {
         for item in doc.get(field, []) {
            def uri = to_str(item.get("uri", ""))
            if uri.len > 0 && !str.startswith(uri, "data:") { return {} }
         }
      }
   }
   {"doc":doc, "raw":raw, "binary":binary, "size":size, "dest":dest}
}

fn write_copy(dict file) bool {
   def dest = to_str(file.get("dest",""))
   if dest.len == 0 || file_exists(dest) { return false }
   def raw = file.get("raw")
   def size = int(file.get("size"))
   def binary = bool(file.get("binary"))
   def doc = file.get("doc")
   mut out = json_encode(doc)
   if binary {
      while out.len % 4 != 0 { out += " " }
      def tail = shared._gltf_copy_bytes(raw,size+20,raw.len-size-20)
      def total = 20 + out.len + tail.len
      if total > 4294967295 { return false }
      out = str.join(["glTF",p32le(2),p32le(total),p32le(out.len),"JSON",out,tail], "")
      if out.len != total { return false }
   }
   def result = file_write(dest,out)
   if is_err(result) { return false }
   if int(unwrap(result)) != out.len {
      def discarded = file_remove(dest)
      return false
   }
   true
}
