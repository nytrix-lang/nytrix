;; Local file URIs and GIO/GVfs-backed network folders. Never treat a URI
;; as a relative filesystem path or pass it through a command shell.
module core.os.render.viewer.apps.files.browser.locations(parse, file_uri, mounted_root, remote_folder, supported)
use core
use core.str as str
use core.encoding as encoding
use core.os.render.window.fileuri as uri
use core.os.path as path
use core.os.fs as fs
use core.os (env,uid)
use core.os.subprocess (run_capture)

fn _clean(str text) bool {
   if text.len==0 || text.len>8192 { return false }
   for i in range(text.len) {
      def c=load8(text,i)
      if c<32 || c==127 { return false }
   }
   true
}

fn parse(str input) dict {
   if input.len==0 { return {} }
   ;; Bare paths can contain literal percent signs and newlines.
   if !str.str_contains(input,"://") && !str.startswith(str.lower(input),"file:") && input!="network:" {
      for i in range(input.len) { if load8(input,i)==0 { return {} } }
      return {"kind":"path","value":input}
   }
   if input=="network:" || input=="network:///" { return {"kind":"network","value":""} }
   if !_clean(input) || !encoding.percent_is_valid(input) { return {} }
   if str.startswith(str.lower(input),"file:") {
      def decoded=uri.decode(input)
      if decoded=="" { return dict(0) }
      return {"kind":"path","value":decoded}
   }
   for scheme in ["smb","sftp","ftp","ftps","dav","davs"] {
      def prefix=scheme+"://"
      if !str.startswith(input,prefix) { continue }
      def tail=str.str_slice(input,prefix.len,input.len)
      def authority=str.split(tail,"/")[0]
      if authority=="" || str.str_contains(tail,"?") || str.str_contains(tail,"#") || !_clean(encoding.percent_decode(tail)) { return {} }
      ;; Do not accept credentials embedded in addresses. Authentication is
      ;; delegated to the desktop session, not recorded in Manager history.
      if str.str_contains(authority,"@") || str.str_contains(encoding.percent_decode(authority),"@") { return {} }
      return {"kind":"remote","value":input}
   }
   return dict(0)
}

fn file_uri(str file) str { uri.encode(file) }

fn supported() bool {
   #linux { return fs.is_file("/usr/bin/gio") && fs.is_file("/usr/bin/timeout") && fs.is_file("/usr/bin/env") } #endif
   false
}

fn mounted_root() str {
   #linux {
      def runtime=env("XDG_RUNTIME_DIR")
      def root=path.is_abs(to_str(runtime)) ? path.join(to_str(runtime),"gvfs") : "/run/user/"+to_str(uid())+"/gvfs"
      if fs.is_dir(root) { return root }
   } #endif
   ""
}

fn _gio(list args) dict {
   run_capture(["/usr/bin/env","LC_ALL=C","/usr/bin/timeout","--kill-after=2s","12s","/usr/bin/gio"].extend(args),[],nil,false)
}

fn _info(str uri) str {
   def result=_gio(["info","-a","standard::type","--",uri])
   if !result.get("ok",false) { return "" }
   def root=mounted_root()
   if root=="" { return "" }
   for line in str.split(to_str(result.get("stdout","")),"\n") {
      if !str.startswith(line,"local path: ") { continue }
      def local=path.normalize(str.str_slice(line,12,line.len))
      if str.startswith(local,root+path.sep()) && fs.is_dir(local) { return local }
   }
   ""
}

fn remote_folder(str uri) str {
   ;; Only call from the browser scan worker. GIO can use an existing mount
   ;; or the session's stored credentials; interactive password entry is not
   ;; implemented. No shell, sudo, credential arguments or private cache.
   def parsed=parse(uri)
   if parsed.get("kind","")!="remote" || !supported() { return "" }
   def current=_info(uri)
   if current!="" { return current }
   _=_gio(["mount","--",uri])
   _info(uri)
}
