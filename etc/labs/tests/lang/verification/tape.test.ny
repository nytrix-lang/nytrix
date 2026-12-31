use core
use core.test
use core.verify as v
use core.verify.runner as runner

fn boundary(list t) bool { v.pick(t,100) < 13 }

fn identity_law(list t) str {
   def n = v.pick(t,100)
   if n < 13 { return "other" }
   _ = v.show(t,to_str(n))
   "large"
}

fn vacuous(list t) bool { v.assume(t,false) }

fn impossible(list t) bool { v.pick(t,0) == 0 }

fn valid(list t) bool { v.pick(t,7) < 7 }

fn input(list t) int { v.pick(t,100) }

fn reference(int n) int { n }

fn mutant(int n) int { if n >= 13 { return n+1 } n }
test "strict replay" tag "verify" {
   def r = v.try_property(boundary,3,100)
   assert_eq(r["status"],"Violated")
   def token = r["witness"]["token"]
   assert_eq(token,"nv1.3.100.13")
   assert_eq(v.try_replay(boundary,token)["reason"],"property")
   assert_eq(v.try_replay(valid,token)["reason"],"DriftedReplay")
   assert_eq(v.try_replay(boundary,"nv1.3.4.4")["reason"],"MalformedReplay")
   assert_eq(v.try_replay(boundary,"nv1.3.100.13.2.0")["status"],"Unknown")
   def other = v.try_property(identity_law,3,100)
   assert_eq(other["reason"],"large")
   assert_eq(other["witness"]["show"],"13")
}

test "differential and mutation" tag "verify" {
   def r = v.try_compare(input,reference,mutant,3)
   assert_eq(r["witness"]["token"],"nv1.3.100.13")
   assert_eq(v.try_compare(input,reference,reference)["status"],"Sampled")
   assert_eq(v.try_break(boundary,"property",3)["reason"],"Caught")
   assert_eq(v.try_break(valid,"property")["status"],"Unknown")
   assert_eq(v.try_property(vacuous)["reason"],"AllRejected")
   assert_eq(v.try_property(impossible)["status"],"Unknown")
   assert_eq(v.try_property(valid,1,0)["status"],"Unknown")
   _ = runner.check_property(valid)
}

test "repeatable bounded draws" tag "verify" {
   def a = v.tape(5)
   def b = v.tape(5)
   assert_eq(v.draw_bool(a),v.draw_bool(b))
   assert_eq(v.draw_int(a,-5,9),v.draw_int(b,-5,9))
   assert_eq(v.draw_text(a,16),v.draw_text(b,16))
   assert_eq(v.draw_list(a,8,7),v.draw_list(b,8,7))
   def ba = v.draw_bytes(a,12)
   def bb = v.draw_bytes(b,12)
   assert_eq(ba.len,bb.len)
   assert_eq(v.encode_tape(a),v.encode_tape(b))
   def sites = v.reach(1)
   assert_eq(v.try_coverage(sites)["status"],"Unknown")
   _ = v.mark(sites,0,true)
   assert_eq(v.try_coverage(sites)["status"],"Sampled")
   def int before = __runtime_alloc_count()
   _ = v.rewind_tape(a,3)
   _ = v.mark(sites,0,true)
   def n = v.pick(a,100)
   def int used = __runtime_alloc_count() - before
   assert_eq(n,83)
   assert_eq(used,0)
}

test "scalar allocation limit" tag "verify" budget 0 { assert_eq(42,6*7) }
