;; Cross-platform bundle discovery with supervised Linux factory probing.
module core.os.sound.daw.plugin.catalog(scan,candidates,default_roots)
use core
use core.common as common
use core.os (file_read,file_write,file_remove,getcwd)
use core.os.fs as fs
use core.os.io as io
use core.os.path as path
use core.os.prim as os
use core.os.subprocess (run_capture)
use core.os.sound.daw.plugin.descriptor as descriptor
use core.os.sound.daw.plugin.manifest as manifest
use core.math.parse.data.json (json_encode,json_try_decode)
use core.str as str

def str reply_prefix="NYTRIX_PLUGIN_V1 "
def int max_reply=786432

fn _result(str status,str message,list rows=[]) dict {
   {"status":status,"message":message,"plugins":rows}
}

fn _parse(str text) any {
   def r=json_try_decode(text)
   r.get("ok",false) ? r.get("value") : nil
}

fn _absolute(str file) str {
   path.normalize(path.is_abs(file) ? file : path.join(getcwd(),file))
}

fn _fingerprint(str bin) str {
   def r=run_capture("stat",["-Lc","%d:%i:%s:%y:%z","--",bin],nil,false)
   r.get("ok",false) ? str.strip(r.get("stdout","")) : ""
}

fn _valid(any rows) bool {
   if !is_list(rows) || rows.len<1 || rows.len>128 { return false }
   for row in rows {
      if !is_dict(row) || !is_str(row.get("id")) || !is_str(row.get("name")) ||
      row["id"].len<1 || row["id"].len>512 || row["name"].len<1 || row["name"].len>256 { return false }
   }
   true
}

fn _probe(list runner,str file,int seconds) dict {
   ;; 'timeout' gets only argv. The plug-in path is never used as shell code.
   def argv=["timeout","--kill-after=1s",to_str(seconds)+"s"]+runner+["--describe-plugin",file]
   def p=io.spawn("timeout",argv)
   if !is_dict(p) { return _result("unavailable","Could not start the plug-in scanner") }
   _=io.shutdown_send(p)
   mut str output=""
   while output.len<=max_reply {
      def part=io.recv(p,8192)
      if !is_str(part) || part.len==0 { break }
      output+=part
   }
   def result=io.close(p)
   def int code=is_ok(result) ? int(unwrap(result)) : 1
   if code==127 || code==126 { return _result("unavailable","Scanner executable or timeout unavailable") }
   if code==124 || code==137 { return _result("quarantined","Plug-in scan timed out") }
   if code!=0 || output.len>max_reply { return _result("quarantined","Plug-in scanner exited with status "+to_str(code)) }
   mut reply=nil
   for line in str.split(output,"\n") {
      if str.startswith(line,reply_prefix) { reply=_parse(slice(line,reply_prefix.len,line.len)) }
   }
   if !is_list(reply) { return _result("quarantined","No valid scanner response") }
   if reply.len==0 { return _result("invalid","No usable plug-in descriptors") }
   if !_valid(reply) { return _result("quarantined","Invalid plug-in descriptors") }
   _result("ready","",reply)
}

fn _cache(str filename) dict {
   if filename=="" { return {} }
   def loaded=file_read(filename)
   if !is_ok(loaded) { return {} }
   def text=to_str(unwrap(loaded))
   if text.len>2097152 { return {} }
   def value=_parse(text)
   is_dict(value) ? value : {}
}

fn _save(str filename,dict cache) {
   if filename=="" { return }
   def str text=json_encode(cache)
   if text.len>2097152 { return }
   def tmp=run_capture("mktemp",[filename+".XXXXXX"],nil,false)
   if !tmp.get("ok",false) { return }
   def private=str.strip(tmp.get("stdout",""))
   if private=="" { return }
   defer { _=file_remove(private) }
   if is_ok(file_write(private,text)) { _=fs.rename(private,filename) }
}

fn scan(list runner,str requested,str cache_file,bool retry=false,int seconds=15,bool metadata_only=false) dict {
   if metadata_only || os.IS_WINDOWS || os.IS_MACOS {
      def str file = _absolute(requested)
      def bool vst = str.endswith(str.lower(file), ".vst3")
      def rows = vst && fs.is_dir(file) ? manifest.read(file) : []
      def result = _result(rows.len > 0 ? "metadata" : "file",
         rows.len > 0 ? "" : "Factory descriptors require a native scan", rows)
      result["file"] = file
      result["cached"] = false
      return result
   }
   if !os.IS_LINUX || !(os.IS_X86_64 || os.IS_AARCH64) || runner.len==0 || seconds<1 || seconds>120 {
      return _result("unavailable","No scanner available for this platform or configuration")
   }
   def file=_absolute(requested)
   def bin=descriptor.binary(file)
   if bin=="" { return _result("invalid","Select a CLAP file or a VST3 bundle for this architecture") }
   def fingerprint=_fingerprint(bin)
   if fingerprint=="" { return _result("unavailable","Could not identify plug-in on disk") }
   def entries=_cache(cache_file)
   def old=entries.get(file)
   if !retry && is_dict(old) && old.get("fingerprint")==fingerprint {
      if old.get("status")=="quarantined" || (old.get("status")=="ready" && _valid(old.get("plugins"))) {
         old["cached"]=true
         return old
      }
   }
   def result=_probe(runner,file,seconds)
   result["file"]=file
   result["cached"]=false
   if result.get("status")=="ready" || result.get("status")=="quarantined" {
      if _fingerprint(bin)!=fingerprint { return _result("invalid","Plug-in changed while it was being scanned") }
      result["fingerprint"]=fingerprint
      entries[file]=result
      _save(cache_file,entries)
   }
   result
}

fn default_roots(str platform=os.OS, str home=path.home_dir(), str shared_apps=common.env_trim("CommonProgramFiles"),
   str local=common.env_trim("LOCALAPPDATA"), str clap_path=common.env_trim("CLAP_PATH"), str vst_path=common.env_trim("VST3_PATH")) list {
   mut roots = []
   if platform == "windows" {
      if shared_apps != "" { roots = roots.append(path.join(shared_apps, "CLAP")).append(path.join(shared_apps, "VST3")) }
      if local != "" {
         def user = path.join(path.join(local, "Programs"), "Common")
         roots = roots.append(path.join(user, "CLAP")).append(path.join(user, "VST3"))
      }
   } elif platform == "macos" {
      def system = "/Library/Audio/Plug-Ins"
      roots = [path.join(system, "CLAP"), path.join(system, "VST3")]
      if home != "" {
         def user = path.join(home, "Library/Audio/Plug-Ins")
         roots = roots.append(path.join(user, "CLAP")).append(path.join(user, "VST3"))
      }
   } elif platform == "linux" {
      roots = ["/usr/lib/clap", "/usr/local/lib/clap", "/usr/lib/vst3", "/usr/local/lib/vst3",
         "/usr/lib64/vst3", "/usr/local/lib64/vst3"]
      if home != "" { roots = [path.join(home, ".clap"), path.join(home, ".vst3")] + roots }
   }
   def separator = platform == "windows" ? ";" : ":"
   for value in [clap_path, vst_path] {
      for folder in str.split(value, separator) {
         if folder != "" { roots = roots.append(folder) }
      }
   }
   roots
}

fn candidates(list folders,bool metadata_only=false) list {
   mut todo=[]
   for folder in folders {
      if is_str(folder) && folder!="" { todo=todo.append([_absolute(folder),0]) }
   }
   mut out=[]
   mut seen={}
   mut int at=0
   while at<todo.len && at<512 && out.len<256 {
      def item=todo[at]
      at+=1
      def str file=to_str(item[0])
      def int depth=int(item[1])
      def key = os.IS_WINDOWS ? str.lower(file) : file
      if seen.contains(key) { continue }
      seen[key]=true
      def suffix = str.lower(path.extname(file))
      if suffix == ".clap" || suffix == ".vst3" {
         def exists = metadata_only || os.IS_WINDOWS || os.IS_MACOS ?
         (fs.is_file(file) || fs.is_dir(file)) : descriptor.binary(file) != ""
         if exists { out=out.append(file) }
      } elif depth<5 && fs.is_dir(file) {
         for name in fs.list_dir(file) {
            if todo.len>=512 { break }
            todo=todo.append([path.join(file,name),depth+1])
         }
      }
   }
   out
}
