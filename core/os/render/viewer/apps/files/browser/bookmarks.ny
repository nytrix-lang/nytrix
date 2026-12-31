;; Manager-owned bookmarks, stored as file URIs in XDG config. GTK bookmarks
;; are imported explicitly, never edited or silently rewritten.
module core.os.render.viewer.apps.files.browser.bookmarks(load, save, imported)
use core
use core.str as str
use core.os (file_read,file_write,file_rename,file_remove,ticks)
use core.os.path as path
use core.os.fs as fs
use core.os.render.viewer.apps.files.browser.locations as loc

fn _read(str file) list {
   mut result=[]
   if !fs.is_file(file) { return result }
   def data=file_read(file)
   if !is_ok(data) { return result }
   for raw in str.split(to_str(unwrap(data)),"\n") {
      def line=str.strip(raw)
      if line=="" || str.startswith(line,"#") { continue }
      def first=str.split(line," ")[0]
      def parsed=loc.parse(first)
      def value=to_str(parsed.get("value",""))
      ;; Only store local paths in this sidebar for now. Network bookmarks
      ;; can point at mounted paths; importing does not contact a server.
      if parsed.get("kind","")=="path" && path.is_abs(value) {
         def full=path.normalize(value)
         if !result.contains(full) { result=result.append(full) }
      }
   }
   result
}

fn load() list { _read(path.join(path.config_dir(),"nytrix/manager-bookmarks")) }

fn imported() list {
   def modern=path.join(path.config_dir(),"gtk-3.0/bookmarks")
   fs.is_file(modern) ? _read(modern) : _read(path.join(path.home_dir(),".gtk-bookmarks"))
}

fn _ensure(str folder) bool {
   if fs.is_dir(folder) { return true }
   def parent=path.dirname(folder)
   if parent==folder || !_ensure(parent) { return false }
   _=fs.make_dir(folder)
   fs.is_dir(folder)
}

fn save(list pins) bool {
   def dir=path.join(path.config_dir(),"nytrix")
   if !_ensure(dir) { return false }
   mut text=""
   for pin in pins {
      def uri=loc.file_uri(to_str(pin))
      if uri!="" { text+=uri+"\n" }
   }
   def file=path.join(dir,"manager-bookmarks")
   def temp=file+"."+to_str(ticks())+".tmp"
   if !is_ok(file_write(temp,text)) { return false }
   if !is_ok(file_rename(temp,file)) { _=file_remove(temp) return false }
   true
}
