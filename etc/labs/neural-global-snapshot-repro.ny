;; Standalone reproducer for a discrepancy between top-level and function
;; reads of a prepared nested dictionary. Run with native -O0/-O2 and JIT.
;; Outside tests/: the test runner auto-discovers .ny files and this intentionally
;; fails until the compiler's cross-function global lookup is corrected.
use core
use core.os.render.viewer.toolkit.neural as neural

fn tensor(str id,list shape,list values) dict {
   {"id":id,"dtype":"float32","shape":shape,"values":values}
}
fn node(str id,list ins,list outs) dict {
   {"id":id,"op":"Test","inputs":ins,"outputs":outs}
}

def graph={"name":"Test","nodes":[node("tail",["a"],["b"]),node("head",[],["a"])],
   "tensors":[tensor("a",[2,2,2],[0.0,1.0,2.0,3.0,4.0,5.0,6.0,7.0]),
      {"id":"b","dtype":"float64","shape":[2]}]}
def prepared=neural.prepare(graph)
assert(prepared["ok"] && prepared["loaded"]==1,"prepared graph")
graph["tensors"][0]["values"][6]=99
assert(int(prepared["tensors"][0]["values"][6])==6,"snapshot at top level")

fn frame() {
   def int seen=int(prepared["tensors"][0]["values"][6])
   print("function sees",seen,"top-level source has",graph["tensors"][0]["values"][6])
   assert(seen==6,"function must receive prepared snapshot, not mutable source")
}

frame()
print("NEURAL-GLOBAL-SNAPSHOT-OK")
