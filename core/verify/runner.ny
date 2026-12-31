;; Host adapter for ny test. The verification algorithms have no environment dependency.
module core.verify.runner(check_property, check_compare)
use core
use core.verify as verify

fn _setting(str key, int fallback) int {
   def value = __env_get(key)
   if !value { return fallback }
   atoi(value)
}

fn _finish(dict result) int {
   if result["status"] == "Violated" {
      def w = result["witness"]
      print("Failure ", w["id"], " seed ", w["seed"], " ", w["show"])
      print("Replay with --replay ", w["token"])
   }
   verify.require_proof(result)
}

@effects(io, alloc, e)
fn check_property(fnptr law) int {
   "Runs a named test's law using ny-test's seed sweep or exact replay."
   def token = __env_get("NY_VERIFY_REPLAY")
   if token { return _finish(verify.try_replay(law,token)) }
   _finish(verify.try_campaign(law,_setting("NY_VERIFY_SEED",1),
         _setting("NY_VERIFY_SEEDS",1),_setting("NY_VERIFY_TRIALS",100)))
}

@effects(io, alloc, e)
fn check_compare(fnptr generate, fnptr left, fnptr right) int {
   def token = __env_get("NY_VERIFY_REPLAY")
   if token { return _finish(verify.try_compare(generate,left,right,0,1,token)) }
   _finish(verify.try_compare(generate,left,right,_setting("NY_VERIFY_SEED",1),
         _setting("NY_VERIFY_SEEDS",1)*_setting("NY_VERIFY_TRIALS",100)))
}
