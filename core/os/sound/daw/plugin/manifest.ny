;; Data-only VST3 catalog. Bundles can provide moduleinfo.json without a factory load.
module core.os.sound.daw.plugin.manifest(read,classes)
use core
use core.os.path as path
use core.str as str
use core.math.parse.data.json (json_try_decode_bounded)

def int limit = 1048576

fn _read(str file) str {
   def fd = __open_raw(file, 0, 0)
   if fd < 0 { return "" }
   defer { _ = __close(fd) }
   def ptr bytes = bytes_new_raw(limit + 2)
   if !bytes { return "" }
   mut int n = 0
   while n <= limit {
      def got = __read_off_raw(fd, bytes, limit + 1 - n, n)
      if got < 0 { return "" }
      if got == 0 { break }
      n += got
   }
   if n > limit { return "" }
   store8(bytes, 0, n)
   __init_str_raw(bytes, n)
}

fn _sdk_json(str source) str {
   ;; SDK-generated manifests use double-quoted JSON with optional comments
   ;; and trailing commas. Keep each quoted field byte-for-byte.
   def ptr out = bytes_new_raw((source.len + 2) & -2)
   if !out { return "" }
   mut int i = 0, n = 0, comma = -1
   mut bool string = false, escaped = false
   if source.len >= 3 && load8(source, 0) == 239 && load8(source, 1) == 187 && load8(source, 2) == 191 { i = 3 }
   while i < source.len {
      def ch = load8(source, i)
      i += 1
      if string {
         store8(out, ch, n)
         n += 1
         if escaped { escaped = false }
         elif ch == 92 { escaped = true }
         elif ch == 34 { string = false }
         continue
      }
      if ch == 47 && i < source.len {
         def mark = load8(source, i)
         if mark == 47 {
            while i < source.len && load8(source, i) != 10 { i += 1 }
            continue
         }
         if mark == 42 {
            i += 1
            while i + 1 < source.len && !(load8(source, i) == 42 && load8(source, i + 1) == 47) { i += 1 }
            if i + 1 >= source.len { return "" }
            i += 2
            store8(out, 32, n)
            n += 1
            continue
         }
      }
      if ch == 34 { string = true }
      if ch == 125 || ch == 93 {
         if comma >= 0 { store8(out, 32, comma) }
      }
      if ch == 44 { comma = n }
      elif ch != 32 && ch != 9 && ch != 10 && ch != 13 { comma = -1 }
      store8(out, ch, n)
      n += 1
   }
   store8(out, 0, n)
   __init_str_raw(out, n)
}

fn _class_id(str id) bool {
   if id.len != 32 { return false }
   for i in range(32) {
      def c = load8(id, i)
      if !((c >= 48 && c <= 57) || (c >= 65 && c <= 70)) { return false }
   }
   true
}

fn classes(str text) list {
   "Reads audio classes from SDK-generated VST3 JSON. Controller and compatibility entries are omitted."
   if text == "" || text.len > limit { return [] }
   def parsed = json_try_decode_bounded(_sdk_json(text), 24)
   def doc = parsed.get("value", nil)
   if !parsed.get("ok", false) || !is_dict(doc) { return [] }
   def entries = doc.get("Classes", [])
   if !is_list(entries) || entries.len > 512 { return [] }
   def default_vendor = to_str(doc.get("Factory Info", {}).get("Vendor", ""))
   mut classes = []
   mut seen = dict(16)
   for entry in entries {
      if !is_dict(entry) || entry.get("Category") != "Audio Module Class" { continue }
      def id = str.upper(to_str(entry.get("CID", "")))
      def name = to_str(entry.get("Name", ""))
      if !_class_id(id) || name.len == 0 || name.len > 256 || seen.contains(id) { continue }
      seen[id] = true
      classes = classes.append({"id": id, "name": name, "category": "Audio Module Class",
            "vendor": to_str(entry.get("Vendor", default_vendor)), "version": to_str(entry.get("Version", ""))})
      if classes.len == 128 { break }
   }
   classes
}

fn read(str bundle) list {
   def contents = path.join(bundle, "Contents")
   def standard = _read(path.join(path.join(contents, "Resources"), "moduleinfo.json"))
   classes(standard == "" ? _read(path.join(contents, "moduleinfo.json")) : standard)
}
