;; One entry point for deterministic fuzz selftests and network protocol fuzzing.
module core.compiler.fuzz.evidence(evidence_run_all)
use core
use core.os (env)
use core.compiler.fuzz.kernel (fuzz_kernel_selftest, emit_evidence)
use core.compiler.fuzz.grammar (fuzz_grammar_selftest)
use core.os.net.fuzz.harness (net_fuzz_run_suite)

fn evidence_run_all() dict {
   "Runs the fuzz kernel, grammar, and network suites and writes combined evidence."
   def mode = to_str(env("NYTRIX_EVIDENCE_MODE"))
   def iters = mode == "fast" ? 8 : 64
   def kernel_ok = fuzz_kernel_selftest()
   def grammar_ok = fuzz_grammar_selftest()
   def network = net_fuzz_run_suite(iters)
   def ok = kernel_ok && grammar_ok && network.get("ok", false)
   def stats = {
      "ok": ok,
      "mode": mode.len > 0 ? mode : "all",
      "kernel": kernel_ok,
      "grammar": grammar_ok,
      "network": network
   }
   def evidence = emit_evidence("all", stats, "build/fuzz/evidence/all.json")
   {
      "ok": ok && evidence.get("ok", false),
      "stats": stats,
      "evidence": evidence
   }
}
