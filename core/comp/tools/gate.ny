;; Compares native runtime and compile time of two saved ny-test reports.
;;
;;   ny core/comp/tools/gate.ny OLD.json NEW.json [--tolerance PERCENT]
;;
;; A case fails when either time grows by more than the tolerance without the
;; other shrinking by as much. Exit 0 when all pass, 1 otherwise, 2 for misuse.
module core.comp.tools.gate(compare)
use core
use core.str as str
use core.os (exit)
use core.math.parse.data.json (json_try_decode)
use core.comp.tools.project.files as files

fn _refuse(str why) { print("bench gate: "+why) exit(1) }

fn _word(dict row,str key) str {
   def v=row.get(key,nil)
   is_str(v) ? to_str(v) : ""
}

fn _same(any v) str { is_nil(v) ? "missing" : type(v)+" "+to_str(v) }

fn _positive(dict row,str key,str where) f64 {
   def v=row.get(key,nil)
   if !is_nil(v) && (type(v)=="int" || type(v)=="float") {
      def f64 n=float(v)
      if n>0.0 && n<1.0e300 { return n }
   }
   _refuse(where+": invalid "+key)
   0.0
}

fn _short(str path) str {
   ;; Suites reuse names, and a checkout may live elsewhere on another host.
   def str p=str.str_replace(path,chr(92),"/")
   def list cut=str.split(p,"/etc/labs/tests/")
   to_str(cut[cut.len-1])
}

fn _load(str path) dict {
   def dict r=json_try_decode(files.text(path))
   if !bool(r["ok"]) { _refuse(path+": "+to_str(r["error"])) }
   def doc=r["value"]
   if !is_dict(doc) || !is_dict(doc.get("environment",nil)) { _refuse(path+": expected a benchmark report") }
   mut str machine=""
   for k in ["os","arch","cpu_model","target"] {
      def str v=_word(doc["environment"],k)
      if v=="" { _refuse(path+": incomplete environment") }
      machine=machine+k+"="+v+" "
   }
   def rows=doc.get("benchmarks",nil)
   if !is_list(rows) || rows.len==0 { _refuse(path+": no benchmarks") }
   def dict cases={}
   for row in rows {
      if !is_dict(row) { _refuse(path+": invalid benchmark") }
      if _word(row,"path")=="" || _word(row,"name")=="" { _refuse(path+": missing fixture path or name") }
      def str name=_short(_word(row,"path"))+"#"+_word(row,"name")
      if cases.contains(name) { _refuse(path+": duplicate name "+name) }
      def sum=row.get("checksum",nil),passed=row.get("checksum_ok",nil)
      def bool good=type(passed)=="bool" && passed && !is_nil(sum) && _same(sum)!="str "
      if _word(row,"status")!="ok" || !good || _same(row.get("ny_checksum",nil))!=_same(sum) {
         _refuse(path+": result or checksum failed for "+name)
      }
      cases[name]={"run":_positive(row,"ny_native_ms",path+" "+name),"compile":_positive(row,"ny_compile_ms",path+" "+name),
         "setup":_same(row.get("backend",nil))+"|"+_same(row.get("engine",nil))+"|"+_same(row.get("cache",nil))+"|"+_same(sum)}
   }
   {"machine":machine,"cases":cases}
}

fn _percent(f64 v) str {
   def f64 a=v<0.0 ? 0.0-v : v
   def int n=int(a*100.0+0.5)
   (v<0.0 ? "-" : "+")+to_str(n/100)+"."+to_str(n%100/10)+to_str(n%10)+"%"
}

fn compare(str before,str after,f64 slack) int {
   def dict old=_load(before),new=_load(after)
   if to_str(old["machine"])!=to_str(new["machine"]) { _refuse("machine mismatch\n  "+to_str(old["machine"])+"\n  "+to_str(new["machine"])) }
   def dict was=old["cases"],now=new["cases"]
   mut int bad=0
   for name in sorted(was.keys()) {
      if !now.contains(name) { print(to_str(name)+" missing") bad+=1 continue }
      def dict a=was.get(name,{}),b=now.get(name,{})
      if to_str(a["setup"])!=to_str(b["setup"]) { print(to_str(name)+" checksum or configuration changed") bad+=1 continue }
      def f64 run=100.0*(float(b["run"])-float(a["run"]))/float(a["run"])
      def f64 build=100.0*(float(b["compile"])-float(a["compile"]))/float(a["compile"])
      def f64 worst=run>build ? run : build,best=run>build ? build : run
      if worst>slack && best>=0.0-slack { print(to_str(name)+" runtime "+_percent(run)+" compile "+_percent(build)) bad+=1 }
   }
   if bad>0 { _refuse(to_str(bad)+" of "+to_str(was.len)+" cases failed") }
   was.len
}

fn _main() {
   def list words=files.arguments()
   mut list paths=[]
   mut int i=0
   while i<words.len {
      if to_str(words[i])=="--tolerance" { i+=2 continue }
      if !str.startswith(to_str(words[i]),"--tolerance=") { paths=paths.append(words[i]) }
      i+=1
   }
   if paths.len!=2 { files.fail("usage: gate.ny OLD.json NEW.json [--tolerance PERCENT]") }
   def list given=files.option(words,"--tolerance")
   def f64 slack=given.len>0 ? str.atof(to_str(given[given.len-1])) : 5.0
   if slack<0.0 || slack>=100.0 { files.fail("expected a tolerance from 0 to less than 100") }
   print(to_str(compare(to_str(paths[0]),to_str(paths[1]),slack))+" benchmarks passed")
}

#main { _main() }
