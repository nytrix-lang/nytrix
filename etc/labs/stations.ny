;; Lab stations from the command line (core/math/physics/stations.ny).
;;
;;   ny etc/labs/stations.ny list
;;   ny etc/labs/stations.ny take [name ...] [--record]
;;   ny etc/labs/stations.ny bench [name ...]
;;
;; take: records each station as a tape, judges its physical measure,
;; replays the tape tick for tick, then compares the final state's
;; fingerprint with etc/assets/dict/takes/<name>.take (--record writes it). A take
;; passes when the measure holds, the replay matches and the fingerprint
;; is unchanged. bench: solver ms per step and contacts per station.
use core
use core.os (file_read,file_write,file_exists,args)
use core.math.physics.stations as stn

def str DIR="etc/assets/dict/takes/"

fn _args() list {
   mut list out=[]
   def list a=args()
   mut bool seen=false
   ;; Everything after this script's own path.
   for x in a {
      def str v=to_str(x)
      if seen { out=out.append(v) }
      elif v.endswith("stations.ny") { seen=true }
   }
   out
}

fn _pick(list rest) list {
   mut list names=[]
   for r in rest {
      def str name=to_str(r)
      if name.len>0 && !name.startswith("-") { names=names.append(name) }
   }
   names.len>0 ? names : stn.names()
}

fn _pad(str s,int n) str {
   mut str out=s
   while out.len<n { out=out+" " }
   out
}

def list args=_args()
def str cmd=args.len>0 ? to_str(args[0]) : "take"
mut list rest=[]
for i in range(args.len) { if i>0 { rest=rest.append(args[i]) } }
def bool record=rest.contains("--record")
mut int failed=0

if cmd=="list" {
   for n in stn.names() { print(n) }
} elif cmd=="bench" {
   print(_pad("station",10),_pad("bodies",7),_pad("ms/step",9),_pad("worst ms",9),_pad("contacts",9),"peak")
   for n in _pick(rest) {
      def r=stn.bench(n)
      if r.len==0 { print(n,"unknown") failed+=1 continue }
      print(_pad(n,10),_pad(to_str(r["bodies"]),7),_pad(to_str(float(int(float(r["ms"])*1000.0))/1000.0),9),
         _pad(to_str(float(int(float(r["worst"])*1000.0))/1000.0),9),_pad(to_str(float(int(float(r["contacts"])*10.0))/10.0),9),r["peak"])
   }
} elif cmd=="take" {
   for n in _pick(rest) {
      def r=stn.take(n)
      def str file=DIR+to_str(n)+".take"
      def int code=int(r.get("hash",0))
      def str hash=to_str(code)
      mut str mark="missing "+file
      def bool passed=bool(r.get("pass",false))
      if record {
         mark="skipped"
         if passed {
            mark=is_ok(file_write(file,hash+"\n")) ? "recorded" : "cannot write "+file
         }
      } elif file_exists(file) {
         mut str want=""
         match file_read(file) { ok(text) -> { want=to_str(text).strip() } err(e) -> { _=e } }
         mark=want==hash ? "match" : "CHANGED "+want+" -> "+hash
      }
      def bool ok=passed && (mark=="recorded" || mark=="match")
      if !ok { failed+=1 }
      print("[take]",_pad(n,9),ok ? "PASS" : "FAIL",_pad(to_str(r.get("value",0.0)),12),"replay",r.get("replay",-9),mark,"·",r.get("note",""))
   }
} else {
   print("usage: ny etc/labs/stations.ny list | take [name ...] [--record] | bench [name ...]")
   failed=1
}
if failed>0 { exit(1) }
