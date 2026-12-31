;; Optional ordered callbacks shared by standalone games and editor play.
module core.os.render.viewer.engine.pipeline(attach,detach,clear,active,dispatch,project,revision,inspect,enable)
use core
use core.os.time (ticks)
use core.math.float (is_nan,is_inf)

mut dict stages={}
mut bool drawing=false
mut int generation=0

fn revision() int { generation }

fn attach(str stage,str name,fnptr callback) bool {
   "Attach one named function in registration order. Remove it before unloading its resources."
   if drawing || name=="" || !callback || !(stage=="projection" || stage=="opaque" ||
      stage=="portal" || stage=="before_post" || stage=="after_post") { return false }
   mut entries=stages.get(stage,[])
   if entries.len>=32 { return false }
   for entry in entries { if entry[0]==name { return false } }
   stages[stage]=entries.append([name,callback,true,0])
   generation+=1
   true
}

fn detach(str stage,str name) bool {
   if drawing || !stages.contains(stage) { return false }
   mut kept=[]
   for entry in stages[stage] { if entry[0]!=name { kept=kept.append(entry) } }
   if kept.len==stages[stage].len { return false }
   stages[stage]=kept
   generation+=1
   true
}

fn clear() { if !drawing && stages.len>0 { stages={} generation+=1 } }

fn active(str stage) bool {
   if drawing || !stages.contains(stage) { return false }
   for entry in stages[stage] { if entry[2] { return true } }
   false
}

fn inspect() list {
   "A snapshot of [stage, name, enabled, last CPU nanoseconds]. No callback references escape."
   mut rows=[]
   if stages.len==0 { return rows }
   for stage in ["projection","portal","opaque","before_post","after_post"] {
      if stages.contains(stage) {
         for e in stages[stage] { rows=rows.append([stage,e[0],e[2],e[3]]) }
      }
   }
   rows
}

fn enable(str stage,str name,bool value) bool {
   "Toggle a registered callback without changing its order."
   if drawing || !stages.contains(stage) { return false }
   for e in stages[stage] {
      if e[0]==name {
         if e[2]!=value { e[2]=value generation+=1 }
         return true
      }
   }
   false
}

@effects(all)
fn dispatch(str stage,dict frame) {
   if !active(stage) { return }
   drawing=true
   for entry in stages[stage] {
      if !entry[2] { continue }
      def fnptr f=entry[1]
      def int started=ticks()
      _=f(frame)
      entry[3]=ticks()-started
   }
   drawing=false
}

@effects(all)
fn project(list original) list {
   if !active("projection") { return original }
   def frame={"projection":original.clone()}
   dispatch("projection",frame)
   def p=frame.get("projection",0)
   if !is_list(p) || p.len!=18 || p[0]!=4 || p[1]!=4 { return original }
   for i in range(2,18) {
      if (!is_float(p[i]) && !is_int(p[i])) || is_nan(float(p[i])) || is_inf(float(p[i])) { return original }
   }
   p
}
