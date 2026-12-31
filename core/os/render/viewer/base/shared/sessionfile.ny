;; Small local files for the practice session. Keep the previous version
;; readable until all bytes of its replacement have been written.
module core.os.render.viewer.base.shared.sessionfile(write_text)
use core
use core.os (file_write,file_remove,file_rename)
use core.os.fs as fs
use core.os.path as path

fn _ensure_dir(str dir) bool {
   if fs.is_dir(dir) { return true }
   def parent=path.dirname(dir)
   if parent==dir || !_ensure_dir(parent) { return false }
   _=fs.make_dir(dir)
   fs.is_dir(dir)
}

fn write_text(str at,str text) bool {
   if at=="" || !_ensure_dir(path.dirname(at)) { return false }
   def str tmp=at+".tmp-"+to_str(ticks())
   match file_write(tmp,text) {
      ok(n) -> {
         if n==text.len && is_ok(file_rename(tmp,at)) { return true }
      }
      err(_) -> {}
   }
   _=file_remove(tmp)
   false
}
