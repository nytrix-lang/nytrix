;; Linux AOT worker regression checks. Pass the directory containing ny-perf.
;;
;;   ny etc/labs/tests/code/probes/tools/exec_parity.ny [BIN-DIR]
use core
use core.str as str
use core.os (getcwd,file_read,file_write,file_exists,list_dir,run_capture)
use core.os.args (positionals)
use core.os.path as ospath
use core.comp.tools.project.files as files

mut str BIN=""
mut str ROOT=""

fn _abs(str path) str {
   ospath.is_abs(path) ? ospath.normalize(path) : ospath.normalize(getcwd()+"/"+path)
}

fn _put(str path,str data) {
   match file_write(path,data) {
      ok(_) -> {}
      err(_) -> files.fail("cannot write "+path,2)
   }
}

fn _get(str path) str {
   match file_read(path) {
      ok(text) -> { text }
      err(_) -> { files.fail("cannot read "+path,2) "" }
   }
}

fn _envprefix(list vars,list argv) list {
   mut out=["/usr/bin/env"]
   for v in vars { out=out.append(to_str(v)) }
   for a in argv { out=out.append(to_str(a)) }
   out
}

fn _run(list argv,list envvars=[],int seconds=30) dict {
   files.run(_envprefix(envvars,argv),seconds)
}

fn _make_mock(str path) {
   def dict r=files.run([BIN+"/ny-full","-O2","-o",path,
         "etc/labs/tests/code/probes/tools/parity_child.ny"],60)
   if int(r.get("code",1))!=0 { files.fail("cannot compile mock perf: "+to_str(r.get("stdout","")),2) }
}

fn _normalize_trace(str path) str {
   mut list out=[]
   for line in str.split(_get(path),"\n") {
      def str row=to_str(line)
      if str.startswith(row,"<") && str.endswith(row,"/perf.data>") {
         out=out.append("<data>")
      } else {
         out=out.append(row)
      }
   }
   str.join(out,"\n")
}

fn _find_report(str base) str {
   for entry in list_dir(base) {
      def str name=to_str(entry)
      if str.startswith(name,"perf-") {
         def str report=base+"/"+name+"/report.txt"
         if file_exists(report) { return report }
      }
   }
   files.fail("missing perf report under "+base,2)
   ""
}

fn _profile_parity() {
   def str oldpath=to_str(core.os.env("PATH"))
   _make_mock(ROOT+"/perf")
   for engine in ["native","perf"] {
      for fail in ["0","42"] {
         def str base=ROOT+"/"+to_str(engine)+"-"+to_str(fail)
         def dict r=_run([BIN+"/ny-perf","profile","--exec","/bin/true",
               "--out",base,"--","a b","--help"],
            ["PATH="+ROOT+":"+oldpath,"NYTRIX_TOOL_ENGINE="+to_str(engine),
               "TRACE="+base+".trace","FAIL="+to_str(fail)],30)
         if to_str(r.get("code",""))!=to_str(fail) {
            files.fail("profile exit mismatch for "+to_str(engine)+" "+to_str(fail)+" got "+to_str(r.get("code","?"))+": "+to_str(r.get("stdout","")),2)
         }
         def str report=_find_report(base)
         if _get(report)!="stdout\nstderr\n" { files.fail("perf report mismatch",2) }
         def str normalized=_normalize_trace(base+".trace")
         _put(base+".args",normalized)
         mut bool found=false
         for line in str.split(normalized,"\n") {
            if to_str(line)=="<a b>" { found=true break }
         }
         if !found { files.fail("perf arguments lost spaced argument",2) }
      }
   }
   for fail in ["0","42"] {
      if _get(ROOT+"/native-"+to_str(fail)+".args")!=_get(ROOT+"/perf-"+to_str(fail)+".args") {
         files.fail("native and Ny perf traces differ",2)
      }
   }
}

fn _tool_exec() {
   def dict r=run_capture([BIN+"/ny-tool-exec","exact","/usr/bin/printf","printf",
         "<%s>","","a b","--help","x;y"],[],nil,false)
   if int(r.get("code",1))!=0 || to_str(r.get("stdout",""))!="<><a b><--help><x;y>" {
      files.fail("ny-tool-exec exact mismatch: "+to_str(r.get("stdout","")),2)
   }
   def dict missing=_run([BIN+"/ny-tool-exec","path","missing-ny-command","missing-ny-command"],
      ["PATH="],15)
   if int(missing.get("code",0))!=127 { files.fail("PATH-less tool exec did not return 127",2) }
   def dict term=run_capture([BIN+"/ny-tool-exec","exact",ROOT+"/perf","ny-signal"],[],nil,false)
   if int(term.get("code",0))!=143 { files.fail("tool exec signal exit mismatch",2) }
}

fn _fuzz_options() {
   if !file_exists(BIN+"/ny-fuzz") { return }
   for option in ["--file-mib 0","--file-mib 12x","--jobs 1junk",
      "--timeout 9999999999999999999999","--seed 12x","--seed -",
      "--seeds 0:1bad","--seeds -1:2","--profile wat"] {
      def str text=to_str(option)
      def int at=str.find(text," ")
      def str name=str._substr(text,0,at)
      def str value=str._substr(text,at+1,text.len)
      def dict r=run_capture(_envprefix(["NYTRIX_TOOL_ENGINE=fuzz"],
            [BIN+"/ny-fuzz","gen",name,value]),[],nil,false)
      if int(r.get("code",0))!=2 {
         files.fail("malformed fuzz option accepted: "+text,2)
      }
   }
}

#main {
   def list words=positionals()
   BIN=_abs(words.len>0 ? to_str(words[0]) : "build/release")
   ROOT=files.scratch("/tmp")
   _profile_parity()
   _tool_exec()
   _fuzz_options()
   files.tidy()
   print("Execution parity passed")
}
