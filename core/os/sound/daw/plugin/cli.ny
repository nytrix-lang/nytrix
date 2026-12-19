;; DAW command-line plug-in scanning and supervised offline rendering.
module core.os.sound.daw.plugin.cli(run,render_mix,render_child)
use core
use core.os (pid,getcwd,file_exists,file_remove,file_read)
use core.os.fs as fs
use core.os.io as io
use core.os.subprocess (run_capture)
use core.os.path as path
use core.os.prim as os
use core.os.sound.daw.plugin.catalog as catalog
use core.os.sound.daw.plugin.descriptor as descriptor
use core.math.parse.data.json (json_encode,json_try_decode)
use core.math.float (is_float,is_inf,is_nan)
use core.os.sound.daw.plugin.clap as clap
use core.os.sound.daw.timeline as tl
use core.str as str

fn run(list argv,int base) int {
   def str first=to_str(argv.get(base,""))
   if first=="--describe-plugin" {
      print("NYTRIX_PLUGIN_V1 "+json_encode(descriptor.describe(to_str(argv.get(base+1,"")))))
      return 0
   }
   if first=="--help" || first=="-h" {
      print("daw --scan-plugins [--retry] [--metadata] [CLAP file, VST3 bundle or directory ...]")
      return 0
   }
   mut bool retry=false, metadata=!os.IS_LINUX
   mut int start=base
   while start<argv.len {
      def flag=to_str(argv.get(start,""))
      if flag=="--retry" { retry=true }
      elif flag=="--metadata" { metadata=true }
      else { break }
      start+=1
   }
   def list runner=metadata ? [] : _runner(argv)
   mut roots=slice(argv,start,argv.len)
   if roots.len==0 {
      roots=catalog.default_roots()
   }
   def str cache=path.join(path.cache_dir(),"daw-plugin-catalog-v1.json")
   def list files=catalog.candidates(roots,metadata)
   mut reports=[]
   mut failures=0
   for file in files {
      def result=catalog.scan(runner,file,cache,retry,15,metadata)
      reports=reports.append(result)
      def status=to_str(result.get("status"))
      if status!="ready" && status!="metadata" && status!="file" { failures+=1 }
   }
   print(json_encode(reports))
   if failures>0 { return 1 }
   0
}

fn _runner(list argv) list {
   def str script=to_str(argv.get(0,""))
   def str exe="/proc/"+to_str(pid())+"/exe"
   str.endswith(script,".ny") ? [exe,"--run=jit","--no-progress",script,"--"] : [exe]
}

fn render_mix(list argv,int base) int {
   if !os.IS_LINUX || !(os.IS_X86_64 || os.IS_AARCH64) {
      eprint("Offline CLAP rendering is available on Linux x86-64 and AArch64.")
      return 2
   }
   def str out=to_str(argv.get(base,""))
   def str requested=to_str(argv.get(base+1,""))
   def str id=to_str(argv.get(base+2,""))
   if path.extname(out)!=".wav" || file_exists(out) || id=="" || !str.endswith(requested,".clap") ||
   descriptor.binary(requested)=="" {
      eprint("Use a new WAV path, a CLAP file and an exact plug-in ID from --scan-plugins.")
      return 2
   }
   def str file=path.normalize(path.is_abs(requested) ? requested : path.join(getcwd(),requested))
   def created=run_capture("mktemp",["-d","--",path.join(path.dirname(out),".nydaw-render.XXXXXX")],nil,false)
   if !created.get("ok",false) { eprint("Could not create an output staging directory.") return 1 }
   def str dir=str.strip(created.get("stdout",""))
   def str mix=path.join(dir,"mix.wav")
   defer { _=file_remove(mix) _=fs.remove_dir(dir) }
   def command=["timeout","--kill-after=2s","600s"]+_runner(argv)+
   ["--render-clap-child",mix,file,id]+slice(argv,base+3,argv.len)
   def proc=io.spawn("timeout",command)
   if !is_dict(proc) { eprint("Could not launch the offline plug-in host.") return 1 }
   _=io.shutdown_send(proc)
   mut str output=""
   while output.len<=65536 {
      def part=io.recv(proc,4096)
      if !is_str(part) || part.len==0 { break }
      output+=part
   }
   def result=io.close(proc)
   def int code=is_ok(result) ? int(unwrap(result)) : 1
   if code!=0 || output.len>65536 || !fs.is_file(mix) {
      if output!="" && output.len<=65536 { eprint(str.strip(output)) }
      eprint("CLAP rendering failed (host status "+to_str(code)+").")
      return 1
   }
   ;; Publish a complete file in one operation without replacing a path
   ;; created while the plug-in was running.
   if !run_capture("ln",["-T","--",mix,out],nil,false).get("ok",false) {
      eprint("Could not publish the WAV. Check that the output path is still available.")
      return 1
   }
   print("Rendered "+out)
   0
}

fn render_child(list options,int first) int {
   def str target=to_str(options.get(first+1,""))
   def str plugin=to_str(options.get(first+2,""))
   def str id=to_str(options.get(first+3,""))
   def str project=to_str(options.get(first+4,""))
   mut dict song=tl.project(false)
   if project!="" {
      def loaded=file_read(project)
      if is_err(loaded) { eprint("Cannot open project "+project) return 2 }
      song=tl.decode(unwrap(loaded))
      if song.len==0 { eprint("Invalid project "+project) return 2 }
   }
   mut str snapshot=""
   mut int param=-1
   mut f64 value=0.0
   mut int i=first+5
   while i<options.len {
      def str flag=to_str(options.get(i,""))
      if flag=="--state" && i+1<options.len && snapshot=="" {
         snapshot=to_str(options.get(i+1,""))
         i+=2
      } elif flag=="--param" && i+2<options.len && param<0 {
         def key=json_try_decode(to_str(options.get(i+1,"")))
         def amount=json_try_decode(to_str(options.get(i+2,"")))
         def v=amount.get("value")
         if !key.get("ok",false) || !is_int(key.get("value")) || int(key.get("value"))<0 ||
         !amount.get("ok",false) || !(is_int(v) || is_float(v)) {
            eprint("Provide a numeric CLAP parameter ID and value.")
            return 2
         }
         param=int(key.get("value"))
         value=float(v)
         if is_inf(value) || is_nan(value) { eprint("CLAP parameter value must be finite.") return 2 }
         i+=3
      } else {
         eprint("Unknown or incomplete CLAP option "+flag)
         return 2
      }
   }
   clap.render(plugin,id,song,target,snapshot,param,value) ? 0 : 1
}
