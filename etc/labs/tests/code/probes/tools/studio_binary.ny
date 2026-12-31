;; Opens a small program built for this test in the binary inspector.
;; Needs x86-64 Linux and GCC.
;;
;;   ny etc/labs/tests/code/probes/tools/studio_binary.ny NY
use core
use core.str as str
use core.os (getcwd,file_write)
use core.os.path as ospath
use core.comp.tools.project.files as files

def list words=files.arguments()

if words.len!=1 { files.fail("usage: studio_binary.ny NY") }
def str ny=ospath.is_abs(to_str(words[0])) ? to_str(words[0]) : getcwd()+"/"+to_str(words[0])
mut str work=files.scratch(getcwd()+"/build")

;; The space is deliberate.
mut str source=work+"/fixture.c",program=work+"/sample binary"

fn _must(list command,int seconds) str {
   def dict r=files.run(command,seconds)
   if !bool(r["ok"]) { files.fail(to_str(command)+"\n"+to_str(r["stdout"]),1) }
   to_str(r["stdout"])
}

fn _page(str symbol,str page,list needles) {
   def str said=_must([ny,"--run=jit","--warn=none","-O1","etc/labs/tools/inspect.ny","--",program,symbol,page],90)
   for n in needles {
      if !str.str_contains(said,to_str(n)) { files.fail(symbol+" "+page+" lacks \""+to_str(n)+"\":\n"+said,1) }
   }
   print("ok  "+page+" "+symbol)
}

#main {
   def str code="#include <stdio.h>\n__attribute__((noinline)) int demo(int x){return x*5+13;}\n__attribute__((noinline)) int choose(int x){return x==7?demo(x):3;}\nint main(void){puts(\"nytrix-probe\");return demo(1)!=18;}\n"
   if !is_ok(file_write(source,code)) { files.fail("cannot write "+source,1) }
   _=_must(["gcc","-O1","-no-pie",source,"-o",program],60)
   _=_must([program],10)
   _page("demo","Code",["fn demo(","arg0 * 4","0xd"])
   _page("demo","Symbols",["name: demo"])
   _page("demo","Strings",["nytrix-probe"])
   _page("demo","Types",["params  1","rdi"])
   _page("demo","Lift",["lea","ret"])
   _page("demo","Emulate",["rax: 13"])
   _page("choose","CFG",["branch","fallthrough","call"])
   _page("choose","Xrefs",["kind: call"])
   _page("choose","Branch",["name: input","value: 7","bool_not"])
   _page("demo","SMT",["unsigned_div_power2"])
   _page("","Strings",["nytrix-probe"])
   files.tidy()
}
