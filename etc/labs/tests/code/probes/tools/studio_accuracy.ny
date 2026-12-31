;; Linux with GCC, Clang, LLD, llvm-readelf and llvm-objdump.
;; ninja -C build/release ny-c-lexer-test ny-subst-allocation-test
;; build/release/ny --run=jit -O1 etc/labs/tests/code/probes/tools/studio_accuracy.ny
;; Compare named, sized functions with an independent ELF reader. Do not
;; count inferred labels, imports or zero-sized linker symbols as functions.
use core
use core.str as str
use core.os (getcwd,file_write)
use core.comp.tools.project.files as files
use core.os.dis.decomp as dc

fn command(list argv) str {
   def result=files.run(argv,60)
   if !result["ok"] { files.fail(to_str(argv)+" "+to_str(result["stdout"]),1) }
   to_str(result["stdout"])
}

fn measure(str path,str label,bool fixture) {
   def reference=command(["llvm-readelf","-Ws",path])
   def bin=dc.load(path,{"recover_functions":false})
   if !bin.get("ok",false) { files.fail("cannot load "+path,1) }
   def found={}
   for f in dc.functions(bin) {
      def key=to_str(f["name"])+"@"+to_str(f["value"])
      found[key]=int(f.get("size",0))
   }
   mut int total=0,starts=0,sizes=0
   for line in str.split(reference,"\n") {
      if !str.str_contains(line," FUNC ") { continue }
      mut list cols=[]
      for col in str.split(line," ") { if col!="" { cols=cols.append(col) } }
      if cols.len<8 || cols[6]=="UND" || str.parse_int(cols[2],10)<=0 { continue }
      def key=to_str(cols[7])+"@"+to_str(str.parse_int(cols[1],16))
      total+=1
      if found.contains(key) {
         starts+=1
         if found[key]==str.parse_int(cols[2],10) { sizes+=1 }
      }
   }
   print(label,dc.arch(bin),"named starts",starts,"exact sizes",sizes,"of",total)
   if total<2 || sizes!=total { files.fail("function extent mismatch for "+label,1) }
   def lines=command(["llvm-objdump","-d","-j",".text","--no-show-raw-insn","--disassemble-zeroes",path])
   mut list expected=[]
   for line in str.split(lines,"\n") {
      def trimmed=str.strip(line)
      def colon=str.find(trimmed,":")
      if colon<=0 || colon>16 { continue }
      def hex=trimmed[0:colon]
      if str.find(hex," ")>=0 { continue }
      expected=expected.append(str.parse_int(hex,16))
   }
   def decoded=dc.disassemble(bin,".text",65536)
   mut int correct=0,cursor=0
   for row in decoded {
      def address=int(row[0])
      while cursor<expected.len && int(expected[cursor])<address { cursor+=1 }
      if cursor<expected.len && int(expected[cursor])==address { correct+=1 cursor+=1 }
   }
   print(label,"instruction starts",correct,"decoded",decoded.len,"reference",expected.len)
   if expected.len==0 || correct!=expected.len || correct!=decoded.len { files.fail("instruction boundary mismatch for "+label,1) }
   if fixture {
      def result=dc.decompile(bin,"answer",{"engine":"ir"})
      print(label,"constant return",result.get("text",""))
      if !result.get("ok",false) || !str.str_contains(result.get("text",""),"return 0x2a") {
         files.fail("constant return mismatch for "+label,1)
      }
   }
}

#main {
   def work=files.scratch(getcwd()+"/build")
   def source=work+"/fixture.c"
   if !is_ok(file_write(source,"int answer(void){return 42;}\nint twice(int x){return x*2;}\nint choose(int x){return x>3?x:3;}\n")) { files.fail("write fixture") }
   for target in ["gcc","x86_64","aarch64","armv7","riscv64"] {
      def compiler=target=="gcc" ? ["gcc"] : ["clang","--target="+target+"-linux-gnu","-fuse-ld=lld"]
      for opt in ["-O1","-O2"] {
         def path=work+"/"+target+opt
         _=command(compiler+[opt,"-nostdlib","-static","-Wl,-e,answer",source,"-o",path])
         measure(path,target+opt,true)
      }
   }
   for name in ["ny-c-lexer-test","ny-subst-allocation-test"] {
      measure(getcwd()+"/build/release/"+name,name,false)
   }
   files.tidy()
}
