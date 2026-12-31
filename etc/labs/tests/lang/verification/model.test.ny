use core
use core.test
use core.verify.model as m

fn increment(int state,int delta) list { [state+delta,state] }
test "safety and refinement" tag "verify" {
   def g = [[["up",1]],[["down",0]]]
   assert_eq(m.try_explore(g,[true,true])["status"],"Proved")
   assert_eq(m.try_explore(g,[true,false])["witness"],[0,1])
   assert_eq(m.try_explore(g,[true,true],1)["status"],"Bounded")
   assert_eq(m.try_explore([[]],[true])["reason"],"Deadlock")
   assert_eq(m.try_explore([[["bad",1]]],[true])["status"],"Unknown")
   assert_eq(m.try_conform(g,["up","down"],[0,1,0])["status"],"Sampled")
   assert_eq(m.try_conform(g,["up"],[0,0])["reason"],"Transition")
   assert(m.mermaid([0,1]).contains("S0 --> S1"))
   assert(m.statechart(g).contains("up"))
}

test "fair lasso" tag "verify" {
   def g = [[["idle",0],["send",1]],[["ack",0]]]
   assert_eq(m.try_liveness(g,[false,true],[])["status"],"Violated")
   assert_eq(m.try_liveness(g,[false,true],["send"])["status"],"Proved")
   def r = m.try_liveness(g,[false,false],["send","ack"])
   assert_eq(r["witness"]["cycle"],[0,1,0])
   assert_eq(m.try_liveness(g,[false,false],["send","ack"],1)["status"],"Bounded")
}

test "history replay" tag "verify" {
   def calls = [[0,4,1,1],[1,2,1,0]]
   def r = m.try_linear(calls,0,increment)
   assert_eq(r["status"],"Proved")
   assert(m.replay_order(calls,0,increment,r["witness"]))
   assert(!m.replay_order(calls,0,increment,[0,1]))
   assert_eq(m.try_linear(calls,0,increment,1)["status"],"Bounded")
   assert_eq(m.try_linear([[1,0,1,0]],0,increment)["status"],"Unknown")
   assert_eq(m.try_linear([[0,1,1,1],[2,3,1,0]],0,increment)["status"],"Violated")
}
