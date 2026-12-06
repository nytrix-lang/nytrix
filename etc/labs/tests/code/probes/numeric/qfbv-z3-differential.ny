;; External Z3 timing oracle for native-smt-qfbv-benchmark.nshape.
;; Run: ./build/release/ny etc/labs/tests/code/probes/numeric/qfbv-z3-differential.ny
;; Requires libz3; never substitutes Nytrix's native solver for the oracle.
use core
use core.os (file_read, monotonic_ns)
use core.os.ffi as ffi
use core.str (cstr_to_str, split, strip, startswith)

fn rss_kib() int {
   def result=file_read("/proc/self/status")
   match result {
      ok(contents) -> {
         def lines=split(contents,"\n")
         mut i=0
         while i<lines.len {
            def line=to_str(lines[i])
            if startswith(line,"VmHWM:") {
               def parts=split(strip(slice(line,6,line.len,1))," ")
               return atoi(to_str(parts[0]))
            }
            i+=1
         }
      }
      err(_) -> {}
   }
   0
}

fn eval(any eval_fn, any ctx, str query) str {
   cstr_to_str(ffi.pointer2(eval_fn,ctx,ffi.cstr(query)))
}

fn run_case(any lib, str mode, int iteration) int {
   def start=monotonic_ns()
   def cfg=ffi.pointer0(ffi.dlsym(lib,"Z3_mk_config"))
   def ctx=ffi.pointer1(ffi.dlsym(lib,"Z3_mk_context"),cfg)
   ffi.void1(ffi.dlsym(lib,"Z3_del_config"),cfg)
   def evaluate=ffi.dlsym(lib,"Z3_eval_smtlib2_string")
   def declarations="(declare-const x (_ BitVec 12))(declare-const y (_ BitVec 12))"
   def sat_assertions=mode=="fixed" ? "(assert (= x (_ bv731 12)))(assert (= y (_ bv19 12)))(assert (= (bvmul x y) (_ bv1601 12)))" : "(assert (= (bvmul x y) (_ bv1601 12)))"
   assert(eval(evaluate,ctx,declarations+sat_assertions)=="","Z3 SAT setup")
   def sat_setup=monotonic_ns()
   assert(strip(eval(evaluate,ctx,"(check-sat)"))=="sat","Z3 SAT result")
   def values=eval(evaluate,ctx,"(get-value ((bvmul x y)))")
   assert(find(values,"#x641")>=0,"Z3 model product")
   if mode=="fixed" {
      def fixed=eval(evaluate,ctx,"(get-value (x y))")
      assert(find(fixed,"#x2db")>=0 && find(fixed,"#x013")>=0,"Z3 fixed model")
   }
   def sat_check=monotonic_ns()
   ffi.void1(ffi.dlsym(lib,"Z3_del_context"),ctx)
   def cfg2=ffi.pointer0(ffi.dlsym(lib,"Z3_mk_config"))
   def ctx2=ffi.pointer1(ffi.dlsym(lib,"Z3_mk_context"),cfg2)
   ffi.void1(ffi.dlsym(lib,"Z3_del_config"),cfg2)
   def unsat_assertions=mode=="fixed" ? "(assert (= x (_ bv731 12)))(assert (= y (_ bv19 12)))(assert (= (bvmul x y) (_ bv1602 12)))" : "(assert (= (bvmul x y) (_ bv1601 12)))(assert (= (bvand x (_ bv1 12)) (_ bv0 12)))"
   assert(eval(evaluate,ctx2,declarations+unsat_assertions)=="","Z3 UNSAT setup")
   def unsat_setup=monotonic_ns()
   assert(strip(eval(evaluate,ctx2,"(check-sat)"))=="unsat","Z3 UNSAT result")
   def unsat_check=monotonic_ns()
   ffi.void1(ffi.dlsym(lib,"Z3_del_context"),ctx2)
   print("QFBV_BENCH z3 mode=",mode," iter=",iteration,
      " sat_setup_ms=",float(sat_setup-start)/1000000.0,
      " sat_check_ms=",float(sat_check-sat_setup)/1000000.0,
      " unsat_setup_ms=",float(unsat_setup-sat_check)/1000000.0,
      " unsat_check_ms=",float(unsat_check-unsat_setup)/1000000.0,
      " rss_kib=",rss_kib())
   0
}

#main {
   def lib=ffi.dlopen("libz3.so",ffi.RTLD_NOW())
   assert(bool(lib),"external libz3 is required")
   def version=ffi.pointer0(ffi.dlsym(lib,"Z3_get_full_version"))
   print("[z3-version] ",cstr_to_str(version))
   mut iteration=0
   while iteration<5 {
      _=run_case(lib,"fixed",iteration)
      _=run_case(lib,"symbolic",iteration)
      iteration+=1
   }
   ffi.dlclose(lib)
}
