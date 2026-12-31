;; One project model for the insert graph, instrument cards and Devices.
;; Build copies and reordered lists off to the side. Only set_chain commits.
module core.os.render.viewer.apps.daw.chains(scope_strip,chain,set_chain,snapshot,place)
use core
use core.os.sound.daw.timeline as tl
use core.os.sound.daw.rack as rack
use core.os.render.viewer.apps.daw.session as session

fn scope_strip(int scope) int { scope==1 ? 5 : (scope==2 ? 6 : 0) }

fn _field(int strip) str { strip==5 ? "voice_rack" : (strip==6 ? "send_rack" : "rack") }

fn chain(dict s,int lane,int strip) list {
   if lane<0 || lane>=tl.TRACKS || strip<0 || strip>=rack.labels.len { return [] }
   strip==0 || strip>=5 ? s["doc"]["tracks"][lane][_field(strip)] : s["doc"]["buses"][strip-1]
}

fn set_chain(dict s,int lane,int strip,list slots) bool {
   if lane<0 || lane>=tl.TRACKS || strip<0 || strip>=rack.labels.len || !rack.valid(slots,strip==5) { return false }
   if chain(s,lane,strip)==slots { return true }
   if strip==0 || strip>=5 {
      def track=s["doc"]["tracks"][lane]
      track[_field(strip)]=slots
   }
   else { s["doc"]["buses"][strip-1]=slots }
   session.edit(s)
   true
}

fn _copy(dict fx) dict {
   def item=clone(fx)
   if fx.contains("bands") { item["bands"]=clone(fx["bands"]) }
   if fx.contains("steps") { item["steps"]=clone(fx["steps"]) }
   item
}

fn snapshot(list chain) list {
   mut out=[]
   for fx in chain { out=out.append(_copy(fx)) }
   out
}

fn place(list slots,dict item,int from,int dest) list {
   if from< -1 || from>=slots.len || dest<0 || dest>=slots.len+(from<0 ? 1 : 0) { return [] }
   mut list next=clone(slots)
   mut int pos=from
   if from<0 {
      pos=slots.len
      next=next.append(_copy(item))
   }
   def moving=next[pos]
   while pos!=dest {
      def int neighbor=pos+(pos<dest ? 1 : -1)
      next[pos]=next[neighbor]
      pos=neighbor
   }
   next[dest]=moving
   next
}
