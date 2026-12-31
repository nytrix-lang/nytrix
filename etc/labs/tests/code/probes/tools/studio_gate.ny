;; Checks the benchmark gate against a saved report and controlled changes.
;;
;;   ny etc/labs/tests/code/probes/tools/studio_gate.ny NY REPORT.json
use core
use core.str as str
use core.os (getcwd,file_write,run_capture)
use core.math.parse.data.json (json_decode,json_encode)
use core.comp.tools.project.files as files

def list words=files.arguments()

if words.len!=2 { files.fail("usage: studio_gate.ny NY REPORT.json") }
def str source=to_str(words[1])
mut str work=files.scratch(getcwd()+"/build")

fn _check(str what,bool allowed,str change,str swap="") {
   def dict doc=json_decode(files.text(source))
   doc["benchmarks"]=_apply(change,doc["benchmarks"])
   mut str text=json_encode(doc)
   if swap!="" { text=str.str_replace(text,"\"@@\"",swap) }
   _=file_write(work+"/candidate.json",text)
   def dict r=run_capture(to_str(words[0]),["--warn=none","core/comp/tools/gate.ny",source,work+"/candidate.json"],nil,false)
   def str said=str.strip(to_str(r["stdout"]))
   if int(r["code"])!=(allowed ? 0 : 1) { files.fail(what+" was "+(allowed ? "rejected" : "accepted")+": "+said,1) }
   print((allowed ? "accepted  " : "rejected  ")+what+"   "+to_str(str.split(said,"\n")[0]))
}

fn _scale(list rows,str key,f64 by) list { def dict r=rows[0] r[key]=float(r[key])*by rows }

fn _reverse(list rows) list { mut list out=[] for i in range(rows.len) { out=out.append(rows[rows.len-1-i]) } out }

fn _drop(list rows) list { mut list out=[] for i in range(rows.len-1) { out=out.append(rows[i]) } out }

fn _twice(list rows) list { rows.append(rows[0]) }

fn _failed(list rows) list { def dict r=rows[0] r["checksum_ok"]=false rows }

fn _other_sum(list rows) list { def dict r=rows[0] r["checksum"]="bad" r["ny_checksum"]="bad" rows }

fn _not_a_number(list rows) list { def dict r=rows[0] r["ny_compile_ms"]="@@" rows }

fn _slower(list rows) list { _scale(rows,"ny_native_ms",1.1) }

fn _traded(list rows) list { _scale(_scale(rows,"ny_native_ms",1.1),"ny_compile_ms",0.8) }

fn _apply(str change,list rows) list {
   match change {
      "reverse" -> { return _reverse(rows) }
      "drop" -> { return _drop(rows) }
      "twice" -> { return _twice(rows) }
      "failed" -> { return _failed(rows) }
      "other_sum" -> { return _other_sum(rows) }
      "not_a_number" -> { return _not_a_number(rows) }
      "slower" -> { return _slower(rows) }
      "traded" -> { return _traded(rows) }
      _ -> { return rows }
   }
   rows
}

_check("the same report",true,"same_order")
_check("cases in another order",true,"reverse")
_check("a missing case",false,"drop")
_check("a repeated case",false,"twice")
_check("a failed checksum",false,"failed")
_check("a different checksum",false,"other_sum")
_check("a time that is not a number",false,"not_a_number","NaN")
_check("an infinite time",false,"not_a_number","1e999")
_check("10% slower",false,"slower")
_check("10% slower with 20% faster compile",true,"traded")
files.tidy()
print("GATE-OK")
