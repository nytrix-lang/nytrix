;; Integration checks with a real ny-full, Node and the optional read worker.
;;
;;   ny etc/labs/tests/code/probes/tools/studio_platform.ny BIN-DIR [platforms|pgo|blockers]...
use core
use core.str as str
use core.os (getcwd,file_write,file_read,file_exists,ticks)
use core.os.path as ospath
use core.math.parse.data.json (json_try_decode)
use core.comp.tools.project.files as files

def list words=files.arguments()

if words.len<1 { files.fail("usage: studio_platform.ny BIN-DIR [platforms|pgo|blockers]...") }
def str bin=ospath.is_abs(to_str(words[0])) ? to_str(words[0]) : getcwd()+"/"+to_str(words[0])
def str ny=bin+"/ny-full"
mut str work=files.scratch(getcwd()+"/build")
def str NUL=chr(0)

fn _put(str name,str text) str {
   if !is_ok(file_write(work+"/"+name,text)) { files.fail("cannot write "+name,1) }
   work+"/"+name
}

fn _ensure(bool good,str what) { if !good { files.fail(what,1) } }

fn _run(list command,bool good=true) str {
   ;; A refusal is an exit code from 1 to 125. 124 is a time out here, and
   ;; what lies above means it could not start or a signal ended it.
   def dict r=files.run(command,60)
   def int code=int(r["code"])
   if good ? code!=0 : (code<1 || code>123) { files.fail(to_str(command)+" exit "+to_str(code)+"\n"+to_str(r["stdout"]),1) }
   to_str(r["stdout"])
}

fn _worker(str data,bool good) str {
   ;; Fed from a file: the fields end in zero bytes, which a pipe helper that
   ;; works on text would cut off.
   def str input=_put("fields",data)
   _run(["/bin/sh","-c","exec \"$1\" fuzz-ir-blockers \"$2\" < \"$3\"","sh",bin+"/ny-tool-read",to_str(data.len),input],good)
}

fn _platforms() {
   def str kernel=_put("test kernel.ny","fn scale(i32 x) i32 { return x * 3 }\n"),wasm=work+"/kernel.wasm"
   def str load="const bin=new WebAssembly.Module(require('fs').readFileSync(process.argv[1]));const ex=new WebAssembly.Instance(bin).exports;if(ex.scale(5)!==15||ex.memory.buffer.constructor.name!==process.argv[2]||WebAssembly.Module.imports(bin).length)process.exit(1);"
   for row in [[[],"ArrayBuffer"],[["--wasm-threads"],"SharedArrayBuffer"],[["--wasm-threads","--no-wasm-threads","--no-wasm-simd"],"ArrayBuffer"]] {
      def list flags=row[0],first=[ny,"--wasm","--wasm-freestanding","-no-std","-Oz"],last=["--wasm-export=scale","--emit-wasm="+wasm,kernel]
      _=_run(first+flags+last)
      _=_run(["node","-e",load,wasm,to_str(row[1])])
      print("ok  "+to_str(row[1])+" "+to_str(files.size(wasm))+" bytes")
   }
   _=_run([ny,"--wasm","--wasm-stack-size=18446744073709551615",kernel],false)
   for size in ["65535","8388609","4295032832"] { _=_run([ny,"--wasm","--wasm-max-memory="+to_str(size),kernel],false) }
   print("ok  impossible memory sizes are refused")
   def str receiver=_put("receiver.ny","use core\nuse core.str as str\nuse core.os.sound.daw.curves as curves\nfn packet() dict { {\"data\":\"alpha beta\"} }\ndef rec=packet()\nassert(rec[\"data\"].split(\" \")==[\"alpha\",\"beta\"],\"indexed receiver\")\nassert(packet()[\"data\"].split(\" \")==str.split(\"alpha beta\",\" \"),\"call and index\")\nprint(\"UFCS-OK\")\n")
   _ensure(str.str_contains(_run([ny,"--warn=none","--native-only","-O2",receiver]),"UFCS-OK"),"receivers")
   print("ok  indexed and call receivers")
   _=_run([ny,"--incremental-selftest"])
   print("ok  incremental self test")
}

fn _pgo() {
   def str source=_put("profile.ny","mut x = 0\nmut y = 0\nwhile x < 1000 {\n   if x < 950 { y += x } else { y += 100 }\n   x += 1\n}\nif y == 455775 { 0 } else { 1 }\n")
   def str profile=work+"/heat.nyp2"
   _=_run([ny,"--nyr-run-profile="+profile,source])
   def str data=files.text(profile)
   for n in ["NYP2 function=rt_main","edge ","count=1000"] { _ensure(str.str_contains(data,to_str(n)),"the profile lacks "+to_str(n)) }
   def list native=[ny,"-O3","--native-backend=x86_64","--native-result-oracle=0"]
   for row in [[],["--native-profile-use="+profile]] {
      def list flags=row,last=[source]
      _ensure(str.str_contains(_run(native+flags+last),"vm=0 native=0 ok=yes"),"machine code agrees with the interpreter")
   }
   print("ok  a recorded profile feeds the native build")
   for bad in ["pc 18446744073709551615 count=1","edge 1 4294967296 count=1","NYP2 function=other steps=5","pc invalid","edge 0 1 count=18446744073709551615"] {
      _=_put("heat.nyp2",data+to_str(bad)+"\n")
      _ensure(str.str_contains(_run(native+["--native-profile-use="+profile,source],false),"NyP2"),"no reason given for: "+to_str(bad))
   }
   if file_exists("/dev/full") { _=_run([ny,"--nyr-run-profile=/dev/full",source],false) }
   print("ok  broken profiles and a full disk are refused")
}

fn _packed(list fields) str {
   mut str out=""
   for f in fields { out=out+to_str(f)+NUL }
   out
}

fn _blockers() {
   _ensure(_worker(_packed([0,0,0,0,0,0,0,0,0,0,0,0]),true)=="\"no-vector-markers\"\n","no markers")
   _ensure(_worker(_packed([0,0,0,0,0,0,1,0,0,0,4,64]),true)=="\"tagged-int-arithmetic:4\",\"top-entry-string-init:64\"\n","tagged arithmetic")
   _ensure(_worker(_packed([1,1,1,1,1,1,1,1,1,1,1,1]),true)=="\"hot-runtime-calls:1\",\"reflective-calls:1\",\"rt-mod:1\",\"std-core-mod:1\",\"float-int-guards:1\",\"reflect-arith:1\",\"list-construction\",\"list-store-helper\",\"list-mutation\"\n","every blocker")
   def str zeros=_packed([0,0,0,0,0,0,0,0,0,0,0])
   for data in [_packed([1,1,1,1,1,1,1,1,1,1,1]),_packed([1,1,1,1,1,1,1,1,1,1,1,1,1]),zeros+"4294967295"+NUL,zeros+"\xff"+NUL] { _=_worker(to_str(data),false) }
   print("ok  the worker names blockers and refuses broken input")
   def str alone=work+"/ny-test"
   _=_run(["cp",bin+"/ny-test",alone])
   for data in ["","call @rt_mod()\ncall @rt_store_item()\n","vector.body\r\n\xff"+NUL] {
      def str fixture=_put("IR with spaces.ll",to_str(data))
      mut str expected=""
      for row in [[bin+"/ny-test",""],[bin+"/ny-test","test"],[alone,"test"]] {
         mut list times=[]
         for i in range(7) {
            def int began=ticks()
            def str said=_run(["/usr/bin/env","PATH=","NYTRIX_TOOL_ENGINE="+to_str(row[1]),to_str(row[0]),"fuzz","analyze-ir",fixture])
            times=times.append(float(ticks()-began)/1000000.0)
            def dict r=json_try_decode(said)
            _ensure(bool(r["ok"]) && is_dict(r["value"]) && r["value"].contains("blockers"),"a JSON report:\n"+said)
            if expected=="" { expected=said }
            _ensure(said==expected,"the engines differ:\n"+expected+"\n"+said)
         }
         _ensure(files.text(fixture)==to_str(data),"the input file was changed")
         times=sorted(times)
         print("ok  analyze-ir "+to_str(to_str(data).len)+" bytes, "+(to_str(row[1])=="" ? "C" : (to_str(row[0])==alone ? "fallback" : "worker"))+", median "+str.to_fixed(float(times[3]),2)+" ms, slowest "+str.to_fixed(float(times[6]),2)+" ms")
      }
   }
   print("ok  worker is "+to_str(files.size(bin+"/ny-tool-read"))+" bytes")
}

#main {
   mut list parts=[]
   for i in range(1,words.len) { parts=parts.append(to_str(words[i])) }
   if parts.len==0 { parts=["platforms","pgo","blockers"] }
   for p in parts {
      def str part=to_str(p)
      if part=="platforms" { _platforms() }
      elif part=="pgo" { _pgo() }
      elif part=="blockers" { _blockers() }
      else { files.fail("no such part: "+part) }
   }
   files.tidy()
}
