;; Keywords: smt satisfiability solver math
;; Public SMT facade: native constructors, sessions, SMT-LIB handling, and legacy
;; z3_* entry points backed by Nytrix code; z3_available() remains false.
;; Native expression, parsing, and SAT kernels are kept in this module.
;; References:
;; - core.math
module core.math.smt(z3_available, z3_version, z3_version_str,
   z3_library_available, z3_library_version, z3_solve_smtlib, z3_eval_smtlib2,
   z3_session_new, z3_session_assert, z3_session_push, z3_session_pop,
   z3_session_reset, z3_session_check, z3_session_close,
   z3_session_eval_smtlib,
   z3_global_param_set,
   z3_global_timeout_ms, z3_ctx_new, z3_ctx_del, z3_ctx_last_error,
   z3_solver_new, z3_solver_new_for_logic, z3_solver_del, z3_solver_from_string,
   z3_bv_sort, z3_int_sort, z3_sym, z3_bv_const, z3_int_const, z3_int_val,
   z3_bv_u64, z3_bvextract, z3_bvconcat, z3_eq, z3_int_add, z3_int_sub, z3_int_mul,
   z3_int_div, z3_int_mod, z3_int_le, z3_int_ge, z3_bvadd, z3_bvsub, z3_bvmul,
   z3_bvxor, z3_bvand, z3_bvor, z3_bvshl, z3_bvlshr, z3_bvashr,
   z3_bvnot, z3_bvneg, z3_zero_extend, z3_sign_extend, z3_mk_or, z3_mk_and,
   z3_bvudiv, z3_bvsdiv, z3_bvurem, z3_bvsrem, z3_bvule, z3_bvult,
   z3_bvuge, z3_bvugt, z3_bvsle, z3_bvslt, z3_bvsge, z3_bvsgt, z3_ite,
   z3_solver_assert, z3_solver_check, z3_solver_check_assumptions, z3_model_eval_u64,
   z3_solver_push, z3_solver_pop, z3_solver_reset, z3_model_eval_int, z3_const_decl,
   z3_mk_not, z3_mk_neq, z3_int_lt, z3_int_gt, z3_int_to_bv, z3_bv_to_uint, z3_bv_to_sint,
   z3_bvnand, z3_bvnor, z3_bvxnor, z3_bvcomp, z3_bvredand, z3_bvredor, z3_bvsmod,
   z3_bvrotl, z3_bvrotr,
   z3_tactic_new, z3_tactic_del, z3_tactic_and_then, z3_tactic_try_for,
   z3_tactic_using_params, z3_solver_new_from_tactic,
   SAT, UNSAT, UNKNOWN, global_param_set, global_timeout_ms,
   ctx_new, ctx_native, ctx_z3, ctx_del, ctx_last_error, solver_new, solver_new_for_logic, solver_new_qfbv,
   tactic_new, tactic_del, tactic_and_then, tactic_chain, tactic_try_for, tactic_using_params,
   solver_new_from_tactic, solver_new_tactic_named, solver_new_tactic_chain, solver_new_qfbv_tactic,
   solver_new_qfbv_sls,
   solver_del, solver_from_string, bv_sort, int_sort, sym, bv_const, int_const, int_val, bv_u64,
   bv_extract, bvconcat, bv_hex, ite, mk_eq, mk_not, int_add, int_sub, int_mul, int_div, int_mod, int_le, int_lt, int_ge, int_gt, bvadd,
   bvsub, bvmul, bvxor, bvand, bvor, bvnand, bvnor, bvxnor, bvcomp,
   bvredand, bvredor, bv_to_uint, bv_to_sint, int_to_bv,
   bvshl, bvlshr, bvashr, bvnot, bvneg, bvudiv, bvsdiv, bvurem, bvsrem, bvsmod,
   bvzext, bvsext, bvule, bvult, bvuge, bvugt, bvsle, bvslt, bvsge, bvsgt, mk_neq, mk_or, mk_and,
   solver_assert, solver_push, solver_pop, solver_reset, solver_check, solver_check_result,
   solver_check_assumptions, solver_set_timeout_ms, model_eval_u64, model_eval_int,
   model_eval_hex, hex_width, model_eval_hex_width, bv_u8, bv_u16, bv_u32, bv_bytes, bv_words, solver_assert_bytes_eq,
   solver_assert_bytes_xor_eq, solver_assert_bytes_xor_reduce8, solver_assert_bytes_add_sum8,
   solver_assert_bytes_ascii_range, bvrotl, bvrotr, model_eval_bytes, model_eval_bytes_hex,
   model_eval_ascii, model_eval_ascii_checked, const_decl, model_eval_decl_bv_hex, solver_assert_decl_not_hex,
   parser_ctx_new, parser_ctx_free,
   parser_ctx_add_decl, parser_ctx_parse, solver_assert_ast_vector, ast_vector_free, session_new,
   session_free, session_ctx, session_solver, session_check, solve_qf_bv_const_hex, solve_qf_bv_bytes,
   solve_qf_bv_bytes_hex, solve_qf_bv_ascii,
   native_solver_new, bv_var, assert_eq, assert_ne, assert_range, assert_add_eq, assert_sub_eq, assert_xor_eq, assert_rol_eq, assert_ror_eq, assert_and_eq, assert_or_eq, assert_not_eq, assert_sum8, assert_xor_reduce8, assert_var_eq, assert_var_ne, assert_var_add_eq, assert_var_sub_eq, assert_var_xor_eq, assert_var_mul_eq, assert_var_shl_eq, assert_var_lshr_eq, assert_var_ashr_eq, assert_var_rol_eq, assert_var_ror_eq, assert_var_udiv_eq, assert_var_urem_eq, assert_var_sdiv_eq, assert_var_srem_eq, assert_var_and_eq, assert_var_or_eq, assert_var_ult, assert_var_ule, assert_var_ugt, assert_var_uge, assert_var_slt, assert_var_sle, assert_var_sgt, assert_var_sge, expr_bv_const, expr_bv_var, expr_add, expr_sub, expr_mul, expr_xor, expr_and, expr_or, expr_shl, expr_lshr, expr_ashr, expr_rol, expr_ror, expr_udiv, expr_urem, expr_sdiv, expr_srem, expr_smod, expr_bvcomp, expr_bvredand, expr_bvredor, expr_neg, expr_extract, expr_concat, expr_zero_extend, expr_sign_extend, expr_eq, expr_ne, expr_ult, expr_ule, expr_ugt, expr_uge, expr_ite, expr_slt, expr_sle, expr_sgt, expr_sge, expr_not, expr_bool_not, expr_bool_and, expr_bool_or, expr_bool_xor, expr_bool_implies, expr_bool_iff, solver_assert_expr, solver_scope_push, solver_scope_pop, native_solver_reset, native_solver_check_assumptions, native_solver_from_string, parse_smtlib, expr_bool_const, expr_bool_var, expr_int_const, expr_int_var, expr_int_add, expr_int_sub, expr_int_mul, expr_int_div, expr_int_mod, expr_int_le, expr_int_lt, expr_int_ge, expr_int_gt, expr_int_neg, expr_int_to_bv, expr_bv_to_uint, expr_bv_to_sint, expr_eval, expr_unsupported, native_solver_check, solver_model, expr_bv_hex, sat_solver_new, sat_solver_add_clause, sat_solver_check, sat_solver_value, sat_solver_clause_count, sat_solver_variable_count, sat_solver_check_boolean, sat_solver_check_qfbv)
use core
use core.str as str
use core.math.nt as nt
use core.math.big as big
use core.os.time as sat_time

def SAT     = 1
def UNSAT   = -1
def UNKNOWN = 0
mut _native_solver_registry = dict()
mut _native_solver_next_id = 1
mut _native_direct_sessions = dict()
mut _native_direct_next_session = 1

fn _native_ctx(any ctx) bool {
   is_dict(ctx) && ctx.get("backend", "") == "nytrix-native"
}

fn _native_solver_key(any solver) str { to_str(solver) }

fn _native_solver_state(any solver) dict {
   _native_solver_registry.get(_native_solver_key(solver), dict())
}

fn _is_handle(any value) bool { value != 0 && value != nil }

fn _native_solver_registered(any solver) bool {
   _is_handle(solver) && _native_solver_registry.contains(_native_solver_key(solver))
}

fn _native_solver_store(any solver, dict state) any {
   if !_native_solver_registered(solver) { return false }
   _native_solver_registry = _native_solver_registry.set(_native_solver_key(solver), state)
   solver
}

fn _native_touch_query(dict solver) dict {
   "Bump the query revision so cached model/result checks are invalidated."
   solver.set("_query_version",int(solver.get("_query_version",0))+1).
      delete("_check_version")
}

fn _native_invalidate_query(dict solver) dict {
   "Bump the query revision and clear the visible result/model after a reset."
   _native_touch_query(solver).set("result","unknown").
      set("model",dict()).set("visited",0)
}

fn _native_tactic(any tactic) bool {
   is_dict(tactic) && tactic.get("backend","")=="nytrix-native" &&
   tactic.get("kind","")=="tactic"
}

fn z3_available() bool {
   "Return false: this build uses the dependency-free native solver."
   false
}

fn z3_global_param_set(str name, str value) bool { false }

fn z3_global_timeout_ms(any timeout_ms) bool { false }

fn z3_version() any { nil }

fn z3_version_str() str { "" }

fn z3_library_available() bool {
   "Return false: direct solver APIs use Nytrix and load no external Z3 library."
   false
}

fn z3_library_version() str {
   "Return an empty string because the native solver has no external-library version."
   ""
}

fn _native_direct_budget(int timeout_ms) int {
   if timeout_ms <= 0 { return 1000000 }
   if timeout_ms >= 10000 { return 10000000 }
   max(1, timeout_ms * 1000)
}

fn _native_direct_copy_map(dict source) dict {
   mut copied = dict()
   def keys = source.keys()
   mut int i = 0
   while i < keys.len {
      def key = to_str(keys[i])
      copied = copied.set(key,source.get(key))
      i += 1
   }
   copied
}

fn _native_direct_command_head(str command) str {
   mut int start = 1
   while start < command.len &&
   (load8(command,start) == 9 || load8(command,start) == 10 ||
      load8(command,start) == 13 || load8(command,start) == 32) {
      start += 1
   }
   mut int end = start
   while end < command.len {
      def c = load8(command,end)
      if c == 9 || c == 10 || c == 13 || c == 32 || c == 41 { break }
      end += 1
   }
   str._substr(command,start,end)
}

fn _native_direct_split_commands(str script) dict {
   mut list<str> commands = []
   mut int start = -1
   mut int depth = 0
   mut bool in_string = false
   mut bool in_symbol = false
   mut bool in_comment = false
   mut int i = 0
   while i < script.len {
      def c = load8(script,i)
      if in_comment {
         if c == 10 || c == 13 { in_comment = false }
         i += 1
      } elif in_string {
         if c == 34 {
            if i + 1 < script.len && load8(script,i + 1) == 34 {
               i += 2
            } else {
               in_string = false
               i += 1
            }
         } else { i += 1 }
      } elif in_symbol {
         if c == 124 { in_symbol = false }
         i += 1
      } elif c == 59 {
         in_comment = true
         i += 1
      } elif c == 34 {
         if depth == 0 { return {"ok":false,"reason":"unexpected_text_outside_command"} }
         in_string = true
         i += 1
      } elif c == 124 {
         if depth == 0 { return {"ok":false,"reason":"unexpected_text_outside_command"} }
         in_symbol = true
         i += 1
      } elif c == 40 {
         if depth == 0 { start = i }
         depth += 1
         i += 1
      } elif c == 41 {
         depth -= 1
         if depth < 0 { return {"ok":false,"reason":"unbalanced_parenthesis"} }
         i += 1
         if depth == 0 {
            def command = str._substr(script,start,i)
            def head = _native_direct_command_head(command)
            if head != "set-info" && head != "set-option" {
               commands = commands.append(command)
            }
            start = -1
         }
      } else {
         if depth == 0 && c != 9 && c != 10 && c != 13 && c != 32 {
            return {"ok":false,"reason":"unexpected_text_outside_command"}
         }
         i += 1
      }
   }
   if depth != 0 || in_string || in_symbol {
      return {"ok":false,"reason":"truncated_command"}
   }
   {"ok":true,"commands":commands}
}

fn _native_direct_rebuild(dict declarations, list<dict> assertions,
   int timeout_ms) dict {
   mut solver = native_solver_new(_native_direct_budget(timeout_ms))
   def names = declarations.keys()
   mut int i = 0
   while i < names.len {
      def expression = declarations.get(to_str(names[i]),dict())
      solver = solver_assert_expr(solver,
         expr_eq(expression,expression))
      if solver.contains("error") { return solver }
      i += 1
   }
   i = 0
   while i < assertions.len {
      solver = solver_assert_expr(solver,assertions[i])
      if solver.contains("error") { return solver }
      i += 1
   }
   solver
}

fn _native_direct_check(dict solver) dict {
   def checked = native_solver_check(solver)
   def status = to_str(checked.get("result", "unknown"))
   {"result":status,"model":to_str(checked.get("model",dict())),
      "reason":to_str(checked.get("reason","")),
      "visited":int(checked.get("visited",0)),"backend":"nytrix-native"}
}

fn z3_solve_smtlib(str script, int timeout_ms=0) dict {
   "Solve the supported SMT-LIB2 subset with Nytrix's bounded native solver. " +
   "A positive timeout_ms selects a deterministic assignment budget, not a wall-clock deadline."
   if script.len == 0 || script.len > 16777216 || timeout_ms < 0 {
      return {"result":"error","reason":"invalid_query_or_budget"}
   }
   def evaluated = z3_eval_smtlib2(script + "\n(check-sat)",timeout_ms)
   if !evaluated.get("ok",false) {
      return {"result":"error","reason":to_str(evaluated.get("reason","smt_parse_failed")),
         "backend":"nytrix-native","visited":int(evaluated.get("visited",0))}
   }
   {"result":to_str(evaluated.get("result","unknown")),
      "model":to_str(evaluated.get("model","")),
      "reason":to_str(evaluated.get("reason","")),
      "visited":int(evaluated.get("visited",0)),"backend":"nytrix-native"}
}

fn z3_eval_smtlib2(str script, int timeout_ms=0) dict {
   "Run supported SMT-LIB2 assertions, scopes, and check-sat commands natively. " +
   "Unknown/unsupported theories return diagnostics; no external solver is loaded."
   if script.len == 0 || script.len > 16777216 || timeout_ms < 0 {
      return {"ok":false,"reason":"invalid_query_or_budget","output":"",
         "backend":"nytrix-native"}
   }
   def split = _native_direct_split_commands(script)
   if !split.get("ok",false) {
      return {"ok":false,"reason":to_str(split.get("reason","smt_parse_failed")),
         "output":"","backend":"nytrix-native"}
   }
   def commands = split.get("commands",[])
   ;; Reassemble the filtered command list and parse it once. Parsing each
   ;; command separately re-tokenizes declarations and creates substantial
   ;; overhead on ordinary SMT-LIB benchmarks.
   mut str_builder = str.Builder(max(64,script.len))
   mut int command_index = 0
   while command_index < commands.len {
      str_builder = str.builder_append(str_builder,to_str(commands[command_index]))
      str_builder = str.builder_append(str_builder,"\n")
      command_index += 1
   }
   def filtered = str.builder_to_str(str_builder)
   str.builder_free(str_builder)
   def parsed = parse_smtlib(filtered)
   if !parsed.get("ok",false) {
      return {"ok":false,"reason":to_str(parsed.get("reason","smt_parse_failed")),
         "output":"","backend":"nytrix-native"}
   }
   mut declarations = dict()
   mut list<dict> scope_stack = []
   mut list<dict> assertion_exprs = []
   mut list<any> assertion_nodes = []
   mut solver = native_solver_new(_native_direct_budget(timeout_ms))
   mut output = ""
   def actions = parsed.get("actions",[])
   mut int i = 0
   while i < actions.len {
      def action = actions[i]
      def op = to_str(action.get("op",""))
      if op == "declare" {
         def symbol = to_str(action.get("name",""))
         def declared = action.get("expr",dict())
         declarations = declarations.set(symbol,declared)
         ;; Unconstrained declarations belong to the solver's model, too.
         ;; Register their variables without restricting the solution set.
         solver = solver_assert_expr(solver,expr_eq(declared,declared))
      } elif op == "assert" {
         def expr = action.get("expr",dict())
         assertion_exprs = assertion_exprs.append(expr)
         assertion_nodes = assertion_nodes.append(action.get("node",nil))
         solver = solver_assert_expr(solver,expr)
      } elif op == "push" {
         mut int level = 0
         def levels = int(action.get("levels",1))
         while level < levels {
            scope_stack = scope_stack.append({
                  "declarations":_native_direct_copy_map(declarations),
                  "assertions":assertion_exprs.len})
            level += 1
         }
      } elif op == "pop" {
         def levels = int(action.get("levels",1))
         if levels < 0 || levels > scope_stack.len {
            solver = solver.set("error","scope_underflow")
         } else if levels > 0 {
            mut snapshot = dict()
            mut int n = 0
            while n < levels {
               snapshot = scope_stack[scope_stack.len - 1]
               scope_stack = scope_stack.slice(0,scope_stack.len - 1)
               n += 1
            }
            declarations = snapshot.get("declarations",dict())
            def keep_assertions = int(snapshot.get("assertions",0))
            assertion_exprs = assertion_exprs.slice(0,keep_assertions)
            assertion_nodes = assertion_nodes.slice(0,keep_assertions)
            solver = _native_direct_rebuild(declarations,assertion_exprs,timeout_ms)
         }
      } elif op == "assumptions" {
         solver = native_solver_check_assumptions(solver,action.get("exprs",[]))
         if output.len > 0 { output += "\n" }
         output += to_str(solver.get("result","unknown"))
      } elif op == "get_model" {
         if to_str(solver.get("result","unknown"))=="sat" {
            if output.len > 0 { output += "\n" }
            output += _smt_model_string(declarations,solver.get("model",dict()))
         }
      } elif op == "get_value" {
         if to_str(solver.get("result","unknown"))=="sat" {
            def model=solver.get("model",dict())
            def terms=action.get("exprs",[])
            def rendered=action.get("terms",[])
            mut str line="("
            mut int term_index=0
            while term_index<terms.len {
               def expression=terms[term_index]
               def evaluated=expr_eval(expression,model)
               mut str value_text="?"
               if evaluated.get("known",false) && !evaluated.contains("error") {
                  value_text=_smt_format_value(expression,evaluated.get("value",0))
               }
               if term_index>0 { line=line+" " }
               line=line+"("+to_str(rendered[term_index])+" "+value_text+")"
               term_index+=1
            }
            line=line+")"
            if output.len > 0 { output += "\n" }
            output += line
         }
      } elif op == "get_assertions" {
         mut str line="("
         mut int assertion_index=0
         while assertion_index<assertion_nodes.len {
            if assertion_index>0 { line=line+"\n " }
            line=line+_smt_render_node(assertion_nodes[assertion_index])
            assertion_index+=1
         }
         line=line+")"
         if output.len > 0 { output += "\n" }
         output += line
      } elif op == "echo" {
         if output.len > 0 { output += "\n" }
         output += to_str(action.get("text",""))
      } elif op == "reset_assertions" {
         assertion_exprs = []
         assertion_nodes = []
         scope_stack = []
         solver = _native_direct_rebuild(declarations,[],timeout_ms)
      } elif op == "reset" {
         declarations = dict()
         assertion_exprs = []
         assertion_nodes = []
         scope_stack = []
         solver = native_solver_new(_native_direct_budget(timeout_ms))
      }
      if solver.contains("error") {
         return {"ok":false,"reason":to_str(solver.get("error","solver_error")),
            "output":output,"backend":"nytrix-native"}
      }
      i += 1
   }
   {"ok":true,"reason":"","output":output,"backend":"nytrix-native",
      "result":to_str(solver.get("result","unknown")),
      "model":to_str(solver.get("model",dict())),
      "visited":int(solver.get("visited",0))}
}

fn _native_direct_session(any session) dict {
   _native_direct_sessions.get(to_str(session),dict())
}

fn z3_session_new(int timeout_ms=0) any {
   "Create a persistent solver session backed entirely by the native engine."
   if timeout_ms < 0 { return 0 }
   def id = _native_direct_next_session
   _native_direct_next_session += 1
   _native_direct_sessions = _native_direct_sessions.set(to_str(id),
      {"solver":native_solver_new(_native_direct_budget(timeout_ms)),
         "timeout_ms":timeout_ms,"scope_stack":[],"history":[]})
   id
}

fn z3_session_assert(any session,str script) dict {
   "Add supported SMT-LIB2 declarations/assertions to a native solver session."
   if script.len==0||script.len>16777216 {
      return {"ok":false,"reason":"invalid_script_length"}
   }
   def state=_native_direct_session(session)
   if !state.contains("solver") { return {"ok":false,"reason":"invalid_session"} }
   def updated=native_solver_from_string(state.get("solver",dict()),script)
   if updated.contains("error") {
      return {"ok":false,"reason":to_str(updated.get("error","smt_parse_failed"))}
   }
   _native_direct_sessions=_native_direct_sessions.set(to_str(session),
      state.set("solver",updated).set("history",
         state.get("history",[]).append(script)))
   {"ok":true,"backend":"nytrix-native"}
}

fn z3_session_push(any session) bool {
   def state=_native_direct_session(session)
   if !state.contains("solver") { return false }
   def scopes=state.get("scope_stack",[]).append(state.get("history",[]).len)
   _native_direct_sessions=_native_direct_sessions.set(to_str(session),
      state.set("scope_stack",scopes))
   true
}

fn z3_session_pop(any session,int levels=1) bool {
   if levels<0 { return false }
   def state=_native_direct_session(session)
   if !state.contains("solver") { return false }
   def scopes=state.get("scope_stack",[])
   if levels>scopes.len { return false }
   mut history=state.get("history",[])
   mut remaining=scopes
   mut int i=0
   while i<levels {
      def keep=int(remaining[remaining.len-1])
      history=history.slice(0,keep)
      remaining=remaining.slice(0,remaining.len-1)
      i+=1
   }
   mut updated=native_solver_new(_native_direct_budget(
         int(state.get("timeout_ms",0))))
   i=0
   while i<history.len {
      updated=native_solver_from_string(updated,to_str(history[i]))
      if updated.contains("error") { return false }
      i+=1
   }
   _native_direct_sessions=_native_direct_sessions.set(to_str(session),
      state.set("solver",updated).set("scope_stack",remaining).
      set("history",history))
   true
}

fn z3_session_reset(any session) bool {
   def state=_native_direct_session(session)
   if !state.contains("solver") { return false }
   _native_direct_sessions=_native_direct_sessions.set(to_str(session),
      state.set("solver",native_solver_reset(state.get("solver",dict()))).
      set("scope_stack",[]).set("history",[]))
   true
}

fn z3_session_check(any session) dict {
   def state=_native_direct_session(session)
   if !state.contains("solver") { return {"result":"error","reason":"invalid_session"} }
   _native_direct_check(state.get("solver",dict()))
}

fn z3_session_eval_smtlib(any session,str expression) dict {
   "Evaluate a supported SMT-LIB term against the native session's current model."
   def state=_native_direct_session(session)
   if !state.contains("solver") { return {"ok":false,"reason":"invalid_session","output":""} }
   if expression.len==0||expression.len>1048576 {
      return {"ok":false,"reason":"invalid_expression","output":""}
   }
   def solver=state.get("solver",dict())
   def checked=native_solver_check(solver)
   if to_str(checked.get("result","unknown"))!="sat" {
      return {"ok":false,"reason":to_str(checked.get("reason","model_unavailable")),
         "output":to_str(checked.get("result","unknown")),"backend":"nytrix-native"}
   }
   def declarations=solver.get("declarations",dict())
   def parsed=parse_smtlib("(assert(= "+expression+" "+expression+"))",declarations)
   if !parsed.get("ok",false) {
      return {"ok":false,"reason":to_str(parsed.get("reason","invalid_expression")),
         "output":"","backend":"nytrix-native"}
   }
   def expressions=parsed.get("expressions",[])
   if expressions.len==0 { return {"ok":false,"reason":"empty_expression","output":""} }
   def equality=expressions[0]
   def value=expr_eval(equality.get("left",dict()),
      checked.get("model",dict()))
   if !value.get("known",false) {
      return {"ok":false,"reason":to_str(value.get("error","model_evaluation_unknown")),
         "output":"","backend":"nytrix-native"}
   }
   {"ok":true,"reason":"","output":"sat\n(("+expression+" "+
      to_str(value.get("value",0))+"))","backend":"nytrix-native"}
}

fn z3_session_close(any session) bool {
   def key=to_str(session)
   if !_native_direct_sessions.contains(key) { return false }
   _native_direct_sessions=_native_direct_sessions.delete(key)
   true
}

fn z3_ctx_new() any { ctx_native() }

fn z3_ctx_del(any ctx) any { nil }

fn z3_ctx_last_error(any ctx) str { "" }

fn z3_solver_new(any ctx) any { _native_ctx(ctx) ? solver_new(ctx) : 0 }

fn z3_solver_new_for_logic(any ctx, str logic) any { _native_ctx(ctx) ? solver_new_for_logic(ctx, logic) : 0 }

fn z3_tactic_new(any ctx, str name) any { _native_ctx(ctx) ? tactic_new(ctx, name) : 0 }

fn z3_tactic_del(any ctx, any tactic) any { nil }

fn z3_tactic_and_then(any ctx, any first, any second) any {
   _native_ctx(ctx) ? tactic_and_then(ctx, first, second) : 0
}

fn z3_tactic_try_for(any ctx, any tactic, any timeout_ms) any {
   _native_ctx(ctx) ? tactic_try_for(ctx, tactic, timeout_ms) : 0
}

fn z3_tactic_using_params(any ctx, any tactic, any params) any {
   _native_ctx(ctx) ? tactic_using_params(ctx, tactic, params) : 0
}

fn z3_solver_new_from_tactic(any ctx, any tactic) any {
   _native_ctx(ctx) ? solver_new_from_tactic(ctx, tactic) : 0
}

fn z3_solver_del(any ctx, any solver) any { _native_ctx(ctx) ? solver_del(ctx, solver) : nil }

fn z3_solver_from_string(any ctx, any solver, str script) any { _native_ctx(ctx) ? solver_from_string(ctx, solver, script) : false }

fn z3_solver_push(any ctx, any solver) any { _native_ctx(ctx) ? solver_push(ctx, solver) : nil }

fn z3_solver_pop(any ctx, any solver, any levels=1) any { _native_ctx(ctx) ? solver_pop(ctx, solver, levels) : nil }

fn z3_solver_reset(any ctx, any solver) any { _native_ctx(ctx) ? solver_reset(ctx, solver) : nil }

fn z3_model_eval_int(any ctx, any solver, any expression) any { _native_ctx(ctx) ? model_eval_int(ctx, solver, expression) : nil }

fn z3_const_decl(any ctx, any ast) any { _native_ctx(ctx) ? const_decl(ctx, ast) : nil }

fn z3_mk_not(any ctx, any value) any { _native_ctx(ctx) ? mk_not(ctx, value) : _native_compat_expr(ctx) }

fn z3_mk_neq(any ctx, any left, any right) any { _native_ctx(ctx) ? mk_neq(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_int_lt(any ctx, any left, any right) any { _native_ctx(ctx) ? int_lt(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_int_gt(any ctx, any left, any right) any { _native_ctx(ctx) ? int_gt(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_int_to_bv(any ctx, any bits, any value) any { _native_ctx(ctx) ? int_to_bv(ctx, bits, value) : _native_compat_expr(ctx) }

fn z3_bv_to_uint(any ctx, any value) any { _native_ctx(ctx) ? bv_to_uint(ctx, value) : _native_compat_expr(ctx) }

fn z3_bv_to_sint(any ctx, any value) any { _native_ctx(ctx) ? bv_to_sint(ctx, value) : _native_compat_expr(ctx) }

fn z3_bvnand(any ctx, any left, any right) any { _native_ctx(ctx) ? bvnand(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvnor(any ctx, any left, any right) any { _native_ctx(ctx) ? bvnor(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvxnor(any ctx, any left, any right) any { _native_ctx(ctx) ? bvxnor(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvcomp(any ctx, any left, any right) any { _native_ctx(ctx) ? bvcomp(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvredand(any ctx, any value) any { _native_ctx(ctx) ? bvredand(ctx, value) : _native_compat_expr(ctx) }

fn z3_bvredor(any ctx, any value) any { _native_ctx(ctx) ? bvredor(ctx, value) : _native_compat_expr(ctx) }

fn z3_bvsmod(any ctx, any left, any right) any { _native_ctx(ctx) ? bvsmod(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvrotl(any ctx, any left, any shift, any bits) any { _native_ctx(ctx) ? bvrotl(ctx, left, shift, bits) : _native_compat_expr(ctx) }

fn z3_bvrotr(any ctx, any left, any shift, any bits) any { _native_ctx(ctx) ? bvrotr(ctx, left, shift, bits) : _native_compat_expr(ctx) }

fn _native_compat_expr(any ctx) dict { expr_unsupported("native_context_required") }

fn z3_bv_sort(any ctx, any bits) any { _native_ctx(ctx) ? bv_sort(ctx, bits) : _native_compat_expr(ctx) }

fn z3_int_sort(any ctx) any { _native_ctx(ctx) ? int_sort(ctx) : _native_compat_expr(ctx) }

fn z3_sym(any ctx, str name) any { _native_ctx(ctx) ? sym(ctx, name) : "" }

fn z3_bv_const(any ctx, str name, any bits) any { _native_ctx(ctx) ? bv_const(ctx, name, bits) : _native_compat_expr(ctx) }

fn z3_int_const(any ctx, str name) any { _native_ctx(ctx) ? int_const(ctx, name) : _native_compat_expr(ctx) }

fn z3_int_val(any ctx, any value) any { _native_ctx(ctx) ? int_val(ctx, value) : _native_compat_expr(ctx) }

fn z3_bv_u64(any ctx, any value, any bits) any { _native_ctx(ctx) ? bv_u64(ctx, value, bits) : _native_compat_expr(ctx) }

fn z3_bvextract(any ctx, any hi, any lo, any value) any { _native_ctx(ctx) ? bv_extract(ctx, hi, lo, value) : _native_compat_expr(ctx) }

fn z3_bvconcat(any ctx, any high, any low) any { _native_ctx(ctx) ? bvconcat(ctx, high, low) : _native_compat_expr(ctx) }

fn z3_eq(any ctx, any left, any right) any { _native_ctx(ctx) ? mk_eq(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_ite(any ctx, any condition, any yes, any no) any { _native_ctx(ctx) ? ite(ctx, condition, yes, no) : _native_compat_expr(ctx) }

fn z3_int_add(any ctx, list args) any { _native_ctx(ctx) ? int_add(ctx, args) : _native_compat_expr(ctx) }

fn z3_int_sub(any ctx, list args) any { _native_ctx(ctx) ? int_sub(ctx, args) : _native_compat_expr(ctx) }

fn z3_int_mul(any ctx, list args) any { _native_ctx(ctx) ? int_mul(ctx, args) : _native_compat_expr(ctx) }

fn z3_int_div(any ctx, any left, any right) any { _native_ctx(ctx) ? int_div(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_int_mod(any ctx, any left, any right) any { _native_ctx(ctx) ? int_mod(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_int_le(any ctx, any left, any right) any { _native_ctx(ctx) ? int_le(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_int_ge(any ctx, any left, any right) any { _native_ctx(ctx) ? int_ge(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvadd(any ctx, any left, any right) any { _native_ctx(ctx) ? bvadd(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvsub(any ctx, any left, any right) any { _native_ctx(ctx) ? bvsub(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvmul(any ctx, any left, any right) any { _native_ctx(ctx) ? bvmul(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvxor(any ctx, any left, any right) any { _native_ctx(ctx) ? bvxor(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvand(any ctx, any left, any right) any { _native_ctx(ctx) ? bvand(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvor(any ctx, any left, any right) any { _native_ctx(ctx) ? bvor(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvshl(any ctx, any left, any right) any { _native_ctx(ctx) ? bvshl(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvlshr(any ctx, any left, any right) any { _native_ctx(ctx) ? bvlshr(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvashr(any ctx, any left, any right) any { _native_ctx(ctx) ? bvashr(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvnot(any ctx, any value) any { _native_ctx(ctx) ? bvnot(ctx, value) : _native_compat_expr(ctx) }

fn z3_bvneg(any ctx, any value) any { _native_ctx(ctx) ? bvneg(ctx, value) : _native_compat_expr(ctx) }

fn z3_zero_extend(any ctx, any extra_bits, any value) any { _native_ctx(ctx) ? bvzext(ctx, value, extra_bits) : _native_compat_expr(ctx) }

fn z3_sign_extend(any ctx, any extra_bits, any value) any { _native_ctx(ctx) ? bvsext(ctx, value, extra_bits) : _native_compat_expr(ctx) }

fn z3_mk_or(any ctx, list args) any { _native_ctx(ctx) ? mk_or(ctx, args) : _native_compat_expr(ctx) }

fn z3_mk_and(any ctx, list args) any { _native_ctx(ctx) ? mk_and(ctx, args) : _native_compat_expr(ctx) }

fn z3_bvudiv(any ctx, any left, any right) any { _native_ctx(ctx) ? bvudiv(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvsdiv(any ctx, any left, any right) any { _native_ctx(ctx) ? bvsdiv(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvurem(any ctx, any left, any right) any { _native_ctx(ctx) ? bvurem(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvsrem(any ctx, any left, any right) any { _native_ctx(ctx) ? bvsrem(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvule(any ctx, any left, any right) any { _native_ctx(ctx) ? bvule(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvult(any ctx, any left, any right) any { _native_ctx(ctx) ? bvult(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvuge(any ctx, any left, any right) any { _native_ctx(ctx) ? bvuge(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvugt(any ctx, any left, any right) any { _native_ctx(ctx) ? bvugt(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvsle(any ctx, any left, any right) any { _native_ctx(ctx) ? bvsle(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvslt(any ctx, any left, any right) any { _native_ctx(ctx) ? bvslt(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvsge(any ctx, any left, any right) any { _native_ctx(ctx) ? bvsge(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_bvsgt(any ctx, any left, any right) any { _native_ctx(ctx) ? bvsgt(ctx, left, right) : _native_compat_expr(ctx) }

fn z3_solver_assert(any ctx, any solver, any expression) any { _native_ctx(ctx) ? solver_assert(ctx, solver, expression) : nil }

fn z3_solver_check(any ctx, any solver) bool { _native_ctx(ctx) ? solver_check(ctx, solver) : false }

fn z3_solver_check_assumptions(any ctx,any solver,list assumptions) int {
   _native_ctx(ctx)?solver_check_assumptions(ctx,solver,assumptions):UNKNOWN
}

fn z3_model_eval_u64(any ctx, any solver, any expression) any {
   _native_ctx(ctx) ? model_eval_u64(ctx, solver, expression) : nil
}

fn ctx_native() dict {
   "Create a dependency-free Nytrix SMT context."
   {"backend": "nytrix-native"}
}

fn ctx_z3() any {
   "Compatibility alias backed by the native Nytrix solver."
   ctx_native()
}

fn ctx_new() dict {
   "Create a dependency-free Nytrix SMT context."
   ctx_native()
}

fn ctx_del(any ctx) any {
   "Destroy a solver context; native contexts own no external resources."
   if _native_ctx(ctx) { return nil }
   z3_ctx_del(ctx)
}

fn ctx_last_error(any ctx) str {
   "Return the last Z3 error string for a context."
   if _native_ctx(ctx) { return "" }
   z3_ctx_last_error(ctx)
}

fn global_param_set(str name, str value) bool {
   "Set a Z3 global parameter through the native API."
   z3_global_param_set(name, value)
}

fn global_timeout_ms(any timeout_ms) bool {
   "Set Z3's process-wide timeout in milliseconds."
   z3_global_timeout_ms(timeout_ms)
}

fn solver_new(any ctx) any {
   "Create a solver using the backend selected by context `ctx`."
   if _native_ctx(ctx) { return solver_new_for_logic(ctx, "QF_BV") }
   z3_solver_new(ctx)
}

fn solver_new_for_logic(any ctx, str logic) any {
   "Create a Z3 solver specialized for `logic`."
   if _native_ctx(ctx) {
      def id = _native_solver_next_id
      _native_solver_next_id += 1
      _native_solver_registry = _native_solver_registry.set(to_str(id),
         native_solver_new().set("logic",logic))
      return id
   }
   z3_solver_new_for_logic(ctx, logic)
}

fn solver_new_qfbv(any ctx) any {
   "Create a Z3 solver specialized for quantifier-free bitvectors."
   if _native_ctx(ctx) { return solver_new_for_logic(ctx, "QF_BV") }
   z3_solver_new_for_logic(ctx, "QF_BV")
}

fn tactic_new(any ctx, str name) any {
   "Create a native tactic descriptor or a Z3 tactic for an external context."
   if _native_ctx(ctx) {
      if name.len==0 { return 0 }
      return {"backend":"nytrix-native","kind":"tactic","steps":[name],
         "timeout_ms":0,"params":dict()}
   }
   z3_tactic_new(ctx, name)
}

fn tactic_del(any ctx, any tactic) any {
   "Release a native tactic descriptor or external tactic handle."
   if _native_ctx(ctx) { return nil }
   z3_tactic_del(ctx, tactic)
}

fn tactic_and_then(any ctx, any first, any second) any {
   "Compose two native tactics in order or compose two external tactics."
   if _native_ctx(ctx) {
      if !_native_tactic(first)||!_native_tactic(second) { return 0 }
      mut steps=first.get("steps",[])
      def right=second.get("steps",[])
      mut i=0
      while i<right.len { steps=steps.append(right[i]) i+=1 }
      def first_timeout=int(first.get("timeout_ms",0))
      def second_timeout=int(second.get("timeout_ms",0))
      def timeout=first_timeout==0?second_timeout:
      (second_timeout==0?first_timeout:min(first_timeout,second_timeout))
      return {"backend":"nytrix-native","kind":"tactic","steps":steps,
         "timeout_ms":timeout,
         "params":first.get("params",dict())}
   }
   z3_tactic_and_then(ctx, first, second)
}

fn tactic_chain(any ctx, list names) any {
   "Compose a list of named Z3 tactics in order."
   if names.len == 0 { return 0 }
   mut current = tactic_new(ctx, names[0])
   if !_is_handle(current) { return 0 }
   mut i = 1
   while i < names.len {
      def next = tactic_new(ctx, names[i])
      if !_is_handle(next) {
         tactic_del(ctx, current)
         return 0
      }
      def joined = tactic_and_then(ctx, current, next)
      tactic_del(ctx, current)
      tactic_del(ctx, next)
      if !_is_handle(joined) { return 0 }
      current = joined
      i += 1
   }
   current
}

fn tactic_try_for(any ctx, any tactic, any timeout_ms) any {
   "Return a tactic descriptor with a native search budget or wrap a Z3 tactic."
   if _native_ctx(ctx) {
      if !_native_tactic(tactic)||int(timeout_ms)<=0 { return 0 }
      tactic.set("timeout_ms",int(timeout_ms))
      return tactic
   }
   z3_tactic_try_for(ctx, tactic, timeout_ms)
}

fn tactic_using_params(any ctx, any tactic, any params) any {
   "Return a tactic configured with native options or a Z3 params handle."
   if _native_ctx(ctx) {
      if !_native_tactic(tactic) { return 0 }
      tactic.set("params",is_dict(params)?params:dict())
      return tactic
   }
   z3_tactic_using_params(ctx, tactic, params)
}

fn solver_new_from_tactic(any ctx, any tactic) any {
   "Create a solver configured with a native tactic plan or backed by a Z3 tactic."
   if _native_ctx(ctx) {
      if !_native_tactic(tactic) { return 0 }
      def logic="QF_BV"
      def solver=solver_new_for_logic(ctx,logic)
      if !_is_handle(solver) { return 0 }
      def state=_native_solver_state(solver).
      set("tactic",tactic.get("steps",[])).
      set("timeout_ms",int(tactic.get("timeout_ms",0))).
      set("tactic_params",tactic.get("params",dict()))
      _native_solver_store(solver,state)
      return solver
   }
   z3_solver_new_from_tactic(ctx, tactic)
}

fn solver_new_tactic_named(any ctx, str name, any timeout_ms=0) any {
   "Create a solver backed by a named Z3 tactic, optionally wrapped in a native timeout."
   mut tactic = tactic_new(ctx, name)
   if !_is_handle(tactic) { return 0 }
   if timeout_ms > 0 {
      def timed = tactic_try_for(ctx, tactic, timeout_ms)
      if _is_handle(timed) && timed != tactic {
         tactic_del(ctx, tactic)
         tactic = timed
      }
   }
   def solver = solver_new_from_tactic(ctx, tactic)
   tactic_del(ctx, tactic)
   solver
}

fn solver_new_tactic_chain(any ctx, list names, any timeout_ms=0) any {
   "Create a solver backed by a composed Z3 tactic chain."
   mut tactic = tactic_chain(ctx, names)
   if !_is_handle(tactic) { return 0 }
   if timeout_ms > 0 {
      def timed = tactic_try_for(ctx, tactic, timeout_ms)
      if _is_handle(timed) && timed != tactic {
         tactic_del(ctx, tactic)
         tactic = timed
      }
   }
   def solver = solver_new_from_tactic(ctx, tactic)
   tactic_del(ctx, tactic)
   solver
}

fn solver_new_qfbv_tactic(any ctx, any timeout_ms=0) any {
   "Create a QF_BV tactic solver, optionally wrapped in a native Z3 tactic timeout."
   solver_new_tactic_named(ctx, "qfbv", timeout_ms)
}

fn solver_new_qfbv_sls(any ctx, any timeout_ms=0, any seed=0, any max_rounds=128) any {
   "Create a configured stochastic local-search solver for satisfiable QF_BV problems."
   if !_native_ctx(ctx) { return 0 }
   def tactic={"backend":"nytrix-native","kind":"tactic","steps":["qfbv-sls"],
      "timeout_ms":int(timeout_ms),"params":{"random_seed":int(seed),
         "max_rounds":int(max_rounds)}}
   solver_new_from_tactic(ctx,tactic)
}

fn solver_del(any ctx, any s) any {
   "Release a solver created by solver_new."
   if _native_ctx(ctx) {
      _native_solver_registry = _native_solver_registry.delete(_native_solver_key(s))
      return nil
   }
   z3_solver_del(ctx, s)
}

fn solver_from_string(any ctx, any s, str script) any {
   "Parse SMT-LIB2 commands in `script` and assert them into solver `s`."
   if _native_ctx(ctx) {
      if !_native_solver_registered(s) { return false }
      def updated = native_solver_from_string(_native_solver_state(s),script)
      if updated.contains("error") { return false }
      _native_solver_store(s,updated)
      return true
   }
   z3_solver_from_string(ctx, s, script)
}

fn bv_sort(any ctx, any bits) any {
   "Create a bitvector sort of `bits` width."
   if _native_ctx(ctx) { return {"backend": "nytrix-native", "bits": int(bits), "kind": "bv_sort"} }
   z3_bv_sort(ctx, bits)
}

fn int_sort(any ctx) any {
   "Create the unbounded integer sort."
   if _native_ctx(ctx) { return {"backend": "nytrix-native", "kind": "int_sort", "sort": "int"} }
   z3_int_sort(ctx)
}

fn sym(any ctx, str name) any {
   "Create a Z3 string symbol."
   if _native_ctx(ctx) { return name }
   z3_sym(ctx, name)
}

fn bv_const(any ctx, str name, any bits) any {
   "Create a named bitvector constant."
   if _native_ctx(ctx) { return expr_bv_var(name, int(bits)) }
   z3_bv_const(ctx, name, bits)
}

fn int_const(any ctx, str name) any {
   "Create a named integer constant."
   if _native_ctx(ctx) { return expr_int_var(name) }
   z3_int_const(ctx, name)
}

fn int_val(any ctx, any v) any {
   "Create an integer numeral."
   if _native_ctx(ctx) { return expr_int_const(v) }
   z3_int_val(ctx, v)
}

fn bv_u64(any ctx, any v, any bits) any {
   "Create a bitvector numeral from an unsigned 64-bit value."
   if _native_ctx(ctx) { return expr_bv_const(int(bits), v) }
   z3_bv_u64(ctx, v, bits)
}

fn bv_extract(any ctx, any hi, any lo, any a) any {
   "Extract bits [hi:lo] from bitvector AST `a`."
   if _native_ctx(ctx) { return expr_extract(a, int(hi), int(lo)) }
   z3_bvextract(ctx, hi, lo, a)
}

fn bvconcat(any ctx, any hi, any lo) any {
   "Concatenate two bitvector ASTs with `hi` as the high bits."
   if _native_ctx(ctx) { return expr_concat(hi, lo) }
   z3_bvconcat(ctx, hi, lo)
}

fn bv_hex(any ctx, str hex, any bits) any {
   "Create a bitvector constant from a hex string(no prefix, e.g. 'deadbeef').
   Works for any bit width including 128-bit and wider."
   if !_native_ctx(ctx) { return expr_unsupported("native_context_required") }
   expr_bv_hex(int(bits), hex)
}

fn ite(any ctx, any condition, any when_true, any when_false) any {
   "Create a conditional expression with the branch sort as its result sort."
   if _native_ctx(ctx) { return expr_ite(condition, when_true, when_false) }
   z3_ite(ctx, condition, when_true, when_false)
}

fn mk_eq(any ctx, any a, any b) any {
   "Create an equality AST."
   if _native_ctx(ctx) { return expr_eq(a, b) }
   z3_eq(ctx, a, b)
}

fn mk_not(any ctx, any a) any {
   "Build the negation ¬a as a Z3 AST."
   if !_native_ctx(ctx) { return expr_unsupported("native_context_required") }
   expr_bool_not(a)
}

fn int_add(any ctx, list args) any {
   if _native_ctx(ctx) {
      if args.len == 0 { return expr_int_const(0) }
      mut value = args[0]
      mut i = 1
      while i < args.len {
         value = expr_int_add(value, args[i])
         i += 1
      }
      return value
   }
   z3_int_add(ctx, args)
}

fn int_sub(any ctx, list args) any {
   if _native_ctx(ctx) {
      if args.len == 0 { return expr_int_const(0) }
      if args.len == 1 { return expr_int_neg(args[0]) }
      mut value = args[0]
      mut i = 1
      while i < args.len {
         value = expr_int_sub(value, args[i])
         i += 1
      }
      return value
   }
   z3_int_sub(ctx, args)
}

fn int_mul(any ctx, list args) any {
   if _native_ctx(ctx) {
      if args.len == 0 { return expr_int_const(1) }
      mut value = args[0]
      mut i = 1
      while i < args.len {
         value = expr_int_mul(value, args[i])
         i += 1
      }
      return value
   }
   z3_int_mul(ctx, args)
}

fn int_div(any ctx, any a, any b) any {
   if _native_ctx(ctx) { return expr_int_div(a, b) }
   z3_int_div(ctx, a, b)
}

fn int_mod(any ctx, any a, any b) any {
   if _native_ctx(ctx) { return expr_int_mod(a, b) }
   z3_int_mod(ctx, a, b)
}

fn int_le(any ctx, any a, any b) any {
   if _native_ctx(ctx) { return expr_int_le(a, b) }
   z3_int_le(ctx, a, b)
}

fn int_lt(any ctx, any a, any b) any {
   if _native_ctx(ctx) { return expr_int_lt(a, b) }
   mk_not(ctx, int_ge(ctx, a, b))
}

fn int_ge(any ctx, any a, any b) any {
   if _native_ctx(ctx) { return expr_int_ge(a, b) }
   z3_int_ge(ctx, a, b)
}

fn int_gt(any ctx, any a, any b) any {
   if _native_ctx(ctx) { return expr_int_gt(a, b) }
   mk_not(ctx, int_le(ctx, a, b))
}

fn mk_neq(any ctx, any a, any b) any {
   "Create a disequality AST."
   if _native_ctx(ctx) { return expr_ne(a, b) }
   mk_not(ctx, mk_eq(ctx, a, b))
}

fn mk_or(any ctx, list args) any {
   "Create an n-ary boolean OR AST from a list of boolean ASTs."
   if _native_ctx(ctx) {
      if args.len == 0 { return expr_bool_const(false) }
      mut value = args[0]
      mut i = 1
      while i < args.len {
         value = expr_bool_or(value, args[i])
         i += 1
      }
      return value
   }
   z3_mk_or(ctx, args)
}

fn mk_and(any ctx, list args) any {
   "Create an n-ary boolean AND AST from a list of boolean ASTs."
   if _native_ctx(ctx) {
      if args.len == 0 { return expr_bool_const(true) }
      mut value = args[0]
      mut i = 1
      while i < args.len {
         value = expr_bool_and(value, args[i])
         i += 1
      }
      return value
   }
   z3_mk_and(ctx, args)
}

fn bvadd(any ctx, any a, any b) any {
   "Create a bitvector addition AST."
   if _native_ctx(ctx) { return expr_add(a, b) }
   z3_bvadd(ctx, a, b)
}

fn bvsub(any ctx, any a, any b) any {
   "Create a bitvector subtraction AST."
   if _native_ctx(ctx) { return expr_sub(a, b) }
   z3_bvsub(ctx, a, b)
}

fn bvmul(any ctx, any a, any b) any {
   "Create a bitvector multiplication AST."
   if _native_ctx(ctx) { return expr_mul(a, b) }
   z3_bvmul(ctx, a, b)
}

fn bvxor(any ctx, any a, any b) any {
   "Create a bitvector xor AST."
   if _native_ctx(ctx) { return expr_xor(a, b) }
   z3_bvxor(ctx, a, b)
}

fn bvand(any ctx, any a, any b) any {
   "Create a bitvector and AST."
   if _native_ctx(ctx) { return expr_and(a, b) }
   z3_bvand(ctx, a, b)
}

fn bvor(any ctx, any a, any b) any {
   "Create a bitvector or AST."
   if _native_ctx(ctx) { return expr_or(a, b) }
   z3_bvor(ctx, a, b)
}

fn bvnand(any ctx, any a, any b) any {
   "Create a bitvector nand AST."
   if _native_ctx(ctx) { return expr_not(expr_and(a, b)) }
   _native_compat_expr(ctx)
}

fn bvnor(any ctx, any a, any b) any {
   "Create a bitvector nor AST."
   if _native_ctx(ctx) { return expr_not(expr_or(a, b)) }
   _native_compat_expr(ctx)
}

fn bvxnor(any ctx, any a, any b) any {
   "Create a bitvector xnor AST."
   if _native_ctx(ctx) { return expr_not(expr_xor(a, b)) }
   _native_compat_expr(ctx)
}

fn bvcomp(any ctx, any a, any b) any {
   "Create a one-bit bitvector equality comparison AST."
   if _native_ctx(ctx) { return expr_bvcomp(a, b) }
   _native_compat_expr(ctx)
}

fn bvredand(any ctx, any value) any {
   "Create a one-bit bitvector reduction AND AST."
   if _native_ctx(ctx) { return expr_bvredand(value) }
   _native_compat_expr(ctx)
}

fn bvredor(any ctx, any value) any {
   "Create a one-bit bitvector reduction OR AST."
   if _native_ctx(ctx) { return expr_bvredor(value) }
   _native_compat_expr(ctx)
}

fn bv_to_uint(any ctx, any value) any {
   "Convert a bitvector AST to its nonnegative integer value."
   if _native_ctx(ctx) { return expr_bv_to_uint(value) }
   _native_compat_expr(ctx)
}

fn bv_to_sint(any ctx, any value) any {
   "Convert a bitvector AST to its two's-complement integer value."
   if _native_ctx(ctx) { return expr_bv_to_sint(value) }
   _native_compat_expr(ctx)
}

fn int_to_bv(any ctx, int bits, any value) any {
   "Convert an integer AST to a bitvector of `bits` width."
   if _native_ctx(ctx) { return expr_int_to_bv(bits, value) }
   _native_compat_expr(ctx)
}

fn bvshl(any ctx, any a, any sh) any {
   "Create a bitvector left shift AST."
   if _native_ctx(ctx) { return expr_shl(a, sh) }
   z3_bvshl(ctx, a, sh)
}

fn bvlshr(any ctx, any a, any sh) any {
   "Create a bitvector logical right shift AST."
   if _native_ctx(ctx) { return expr_lshr(a, sh) }
   z3_bvlshr(ctx, a, sh)
}

fn bvashr(any ctx, any a, any sh) any {
   "Create a bitvector arithmetic right shift AST."
   if _native_ctx(ctx) { return expr_ashr(a, sh) }
   z3_bvashr(ctx, a, sh)
}

fn bvnot(any ctx, any a) any {
   "Create a bitvector not AST."
   if _native_ctx(ctx) { return expr_not(a) }
   z3_bvnot(ctx, a)
}

fn bvneg(any ctx, any a) any {
   "Create a bitvector negation AST."
   if _native_ctx(ctx) { return expr_neg(a) }
   z3_bvneg(ctx, a)
}

fn bvzext(any ctx, any a, any extra_bits) any {
   "Zero-extend bitvector `a` by `extra_bits` high bits."
   if _native_ctx(ctx) { return expr_zero_extend(a, int(extra_bits)) }
   z3_zero_extend(ctx, extra_bits, a)
}

fn bvsext(any ctx, any a, any extra_bits) any {
   "Sign-extend bitvector `a` by `extra_bits` high bits."
   if _native_ctx(ctx) { return expr_sign_extend(a, int(extra_bits)) }
   z3_sign_extend(ctx, extra_bits, a)
}

fn bvudiv(any ctx, any a, any b) any {
   "Create an unsigned bitvector division AST."
   if _native_ctx(ctx) { return expr_udiv(a, b) }
   z3_bvudiv(ctx, a, b)
}

fn bvsdiv(any ctx, any a, any b) any {
   "Create a signed bitvector division AST."
   if _native_ctx(ctx) { return expr_sdiv(a, b) }
   z3_bvsdiv(ctx, a, b)
}

fn bvurem(any ctx, any a, any b) any {
   "Create an unsigned bitvector remainder AST."
   if _native_ctx(ctx) { return expr_urem(a, b) }
   z3_bvurem(ctx, a, b)
}

fn bvsrem(any ctx, any a, any b) any {
   "Create a signed bitvector remainder AST."
   if _native_ctx(ctx) { return expr_srem(a, b) }
   z3_bvsrem(ctx, a, b)
}

fn bvsmod(any ctx, any a, any b) any {
   "Create a signed bitvector modulo AST."
   if _native_ctx(ctx) { return expr_smod(a, b) }
   _native_compat_expr(ctx)
}

fn bvule(any ctx, any a, any b) any {
   "Create an unsigned bitvector <= predicate AST."
   if _native_ctx(ctx) { return expr_ule(a, b) }
   z3_bvule(ctx, a, b)
}

fn bvult(any ctx, any a, any b) any {
   "Create an unsigned bitvector < predicate AST."
   if _native_ctx(ctx) { return expr_ult(a, b) }
   z3_bvult(ctx, a, b)
}

fn bvuge(any ctx, any a, any b) any {
   "Create an unsigned bitvector >= predicate AST."
   if _native_ctx(ctx) { return expr_uge(a, b) }
   z3_bvuge(ctx, a, b)
}

fn bvugt(any ctx, any a, any b) any {
   "Create an unsigned bitvector > predicate AST."
   if _native_ctx(ctx) { return expr_ugt(a, b) }
   z3_bvugt(ctx, a, b)
}

fn bvsle(any ctx, any a, any b) any {
   "Create a signed bitvector <= predicate AST."
   if _native_ctx(ctx) { return expr_sle(a, b) }
   z3_bvsle(ctx, a, b)
}

fn bvslt(any ctx, any a, any b) any {
   "Create a signed bitvector < predicate AST."
   if _native_ctx(ctx) { return expr_slt(a, b) }
   z3_bvslt(ctx, a, b)
}

fn bvsge(any ctx, any a, any b) any {
   "Create a signed bitvector >= predicate AST."
   if _native_ctx(ctx) { return expr_sge(a, b) }
   z3_bvsge(ctx, a, b)
}

fn bvsgt(any ctx, any a, any b) any {
   "Create a signed bitvector > predicate AST."
   if _native_ctx(ctx) { return expr_sgt(a, b) }
   z3_bvsgt(ctx, a, b)
}

fn solver_assert(any ctx, any s, any ast) any {
   "Assert an AST into a solver."
   if _native_ctx(ctx) {
      if !_native_solver_registered(s) { return false }
      def state = _native_solver_state(s)
      def updated=solver_assert_expr(state,ast).delete("_solver_backend")
      return _native_solver_store(s,updated)
   }
   z3_solver_assert(ctx, s, ast)
}

fn solver_push(any ctx, any s) any {
   "Open one assertion scope on the native solver."
   if !_native_ctx(ctx) || !_native_solver_registered(s) { return false }
   def updated = solver_scope_push(_native_solver_state(s)).delete("_solver_backend")
   if updated.contains("error") { return false }
   _native_solver_store(s,updated)
   true
}

fn solver_pop(any ctx, any s, int levels=1) any {
   "Discard the most recent native solver assertion scopes."
   if !_native_ctx(ctx) || !_native_solver_registered(s) || levels < 0 { return false }
   def updated = solver_scope_pop(_native_solver_state(s),levels).delete("_solver_backend")
   if updated.contains("error") { return false }
   _native_solver_store(s,updated)
   true
}

fn solver_reset(any ctx, any s) any {
   "Clear all native assertions and scopes while retaining the solver handle."
   if !_native_ctx(ctx) || !_native_solver_registered(s) { return false }
   _native_solver_store(s,native_solver_reset(_native_solver_state(s)).delete("_solver_backend"))
   true
}

fn solver_check(any ctx, any s) bool {
   "Return true when solver `s` is satisfiable."
   if _native_ctx(ctx) { return solver_check_result(ctx, s) == SAT }
   z3_solver_check(ctx, s)
}

fn _native_small_qfbv_sat(dict state,list<dict> expressions) dict {
   "Use the finite-domain engine for small, heavily nested one-variable formulas.
   These can be cheaper to enumerate than to duplicate into a large CNF."
   if expressions.len < 8 { return {"supported":false} }
   if state.get("int_vars",dict()).keys().len>0 ||
   state.get("bool_vars",dict()).keys().len>0 { return {"supported":false} }
   def vars=state.get("vars",dict())
   def names=vars.keys()
   if names.len!=1 { return {"supported":false} }
   def bits=int(vars.get(to_str(names[0]),0))
   if bits<=0 || bits>12 { return {"supported":false} }
   def checked=_solver_check_inner(state)
   def result=to_str(checked.get("result","unknown"))
   if result=="sat" {
      def model=checked.get("model",dict())
      mut int i=0
      while i<expressions.len {
         def evaluated=expr_eval(expressions[i],model)
         if !evaluated.get("known",false) || evaluated.contains("error") ||
         int(evaluated.get("value",0))==0 {
            return {"supported":false}
         }
         i+=1
      }
   }
   {"supported":true,"state":checked.set("_solver_backend","nytrix-native-finite-qfbv")}
}

fn _native_expr_has_wide_div(dict expression,int depth) bool {
   if depth>128 || !is_dict(expression) { return false }
   def kind=to_str(expression.get("kind",""))
   if (kind=="udiv"||kind=="urem"||kind=="sdiv"||kind=="srem") &&
   int(expression.get("bits",0))>32 {
      return true
   }
   if expression.contains("left") &&
   _native_expr_has_wide_div(expression.get("left",dict()),depth+1) { return true }
   if expression.contains("right") &&
   _native_expr_has_wide_div(expression.get("right",dict()),depth+1) { return true }
   if expression.contains("value") &&
   _native_expr_has_wide_div(expression.get("value",dict()),depth+1) { return true }
   if expression.contains("condition") &&
   _native_expr_has_wide_div(expression.get("condition",dict()),depth+1) { return true }
   if expression.contains("when_true") &&
   _native_expr_has_wide_div(expression.get("when_true",dict()),depth+1) { return true }
   if expression.contains("when_false") &&
   _native_expr_has_wide_div(expression.get("when_false",dict()),depth+1) { return true }
   false
}

fn _native_boolean_sat(dict state,list<dict> extra=[]) dict {
   "Use native CDCL bit-blasting for supported Boolean and QF_BV formulas."
   if state.contains("error") { return {"supported":false} }
   def constraints=state.get("constraints",{"n":0})
   ;; Explicit tiny budgets with top-level Boolean disjunctions retain the
   ;; legacy bounded branching path so UNKNOWN still reports the branch limit.
   if int(state.get("max_assignments",1000000))<=16 &&
   _solver_find_bool_or(constraints)>=0 {
      return {"supported":false}
   }
   def count=int(constraints.get("n",0))
   mut list<dict> expressions=[]
   mut int i=0
   while i<count {
      def entry=constraints.get("c"+to_str(i),dict())
      if to_str(entry.get("kind",""))!="expr" {
         return {"supported":false}
      }
      def expression=entry.get("expr",dict())
      if to_str(expression.get("sort",""))!="bool" ||
      int(expression.get("bits",0))!=1 {
         return {"supported":false}
      }
      expressions=expressions.append(expression)
      i+=1
   }
   i=0
   while i<extra.len {
      def expression=extra[i]
      if to_str(expression.get("sort",""))!="bool" ||
      int(expression.get("bits",0))!=1 {
         return {"supported":false}
      }
      expressions=expressions.append(expression)
      i+=1
   }
   ;; Wide division/remainder bit-blasting grows large; the legacy interval
   ;; propagation engine solves those formulas directly and much faster.
   i=0
   while i<expressions.len {
      if _native_expr_has_wide_div(expressions[i],0) {
         return {"supported":false}
      }
      i+=1
   }
   if extra.len==0 {
      def finite=_native_small_qfbv_sat(state,expressions)
      if finite.get("supported",false) { return finite }
   }
   def solved=sat_solver_check_qfbv(expressions,
      int(state.get("max_assignments",1000000)))
   if !solved.get("supported",false) ||
   to_str(solved.get("status","unknown"))=="unknown" {
      return {"supported":false}
   }
   def status=to_str(solved.get("status","unknown"))
   def visited_count=status=="unsat"?int(solved.get("decisions",0)):
      int(solved.get("decisions",0))+int(solved.get("conflicts",0))
   mut model=dict_clone(solved.get("model",dict()))
   if status=="sat" {
      def names=state.get("vars",dict()).keys()
      mut int vi=0
      while vi<names.len {
         def vname=to_str(names[vi])
         if !model.contains(vname) { model=model.set(vname,0) }
         vi+=1
      }
   }
   def result_state=state.set("result",status)
   .set("model",model)
   .set("visited",visited_count)
   .set("reason","").set("_solver_backend","nytrix-native-sat")
   {"supported":true,"state":result_state}
}

fn solver_check_result(any ctx, any s) int {
   "Return SAT(1), UNSAT(-1), or UNKNOWN(0) for solver `s`."
   if !_native_ctx(ctx) || !_native_solver_registered(s) { return UNKNOWN }
   def current=_native_solver_state(s)
   def pending_assumptions=current.get("assumptions",[]).len>0
   if !pending_assumptions &&
   int(current.get("_check_version",-1))==int(current.get("_query_version",0)) {
      def cached_status=to_str(current.get("result","unknown"))
      return cached_status=="sat"?SAT:(cached_status=="unsat"?UNSAT:UNKNOWN)
   }
   mut checked=native_solver_check(current)
   if pending_assumptions {
      checked=checked.delete("_check_version")
   } else {
      checked=checked.set("_check_version",
         int(checked.get("_query_version",0)))
   }
   _native_solver_store(s,checked)
   def status=to_str(checked.get("result",""))
   status=="sat"?SAT:(status=="unsat"?UNSAT:UNKNOWN)
}

fn solver_check_assumptions(any ctx,any s,list assumptions) int {
   "Check one query under temporary Boolean assumptions without asserting them."
   if !_native_ctx(ctx) || !_native_solver_registered(s) { return UNKNOWN }
   def current=_native_solver_state(s)
   mut list<dict> boolean_assumptions=[]
   mut bool assumptions_are_dicts=true
   mut int i=0
   while i<assumptions.len {
      if !is_dict(assumptions[i]) {
         assumptions_are_dicts=false
         break
      }
      boolean_assumptions=boolean_assumptions.append(assumptions[i])
      i+=1
   }
   if assumptions_are_dicts {
      def boolean_result=_native_boolean_sat(current,boolean_assumptions)
      if boolean_result.get("supported",false) {
         def checked=boolean_result.get("state",current).delete("_check_version")
         _native_solver_store(s,checked)
         def status=to_str(checked.get("result","unknown"))
         return status=="sat"?SAT:(status=="unsat"?UNSAT:UNKNOWN)
      }
   }
   def checked=native_solver_check_assumptions(current,assumptions).delete("_check_version")
   _native_solver_store(s,checked)
   to_str(checked.get("result",""))=="sat"?SAT:
   (to_str(checked.get("result",""))=="unsat"?UNSAT:UNKNOWN)
}

fn solver_set_timeout_ms(any ctx, any s, any timeout_ms) bool {
   "Timeout control is unsupported by the bounded native solver."
   false
}

fn model_eval_u64(any ctx, any s, any ast) any {
   "Evaluate a bitvector AST as an unsigned 64-bit integer."
   if _native_ctx(ctx) {
      if solver_check_result(ctx, s) != SAT { return nil }
      def state = _native_solver_state(s)
      def result = expr_eval(ast, solver_model(state))
      return result.get("known", false) ? result.get("value", nil) : nil
   }
   z3_model_eval_u64(ctx, s, ast)
}

fn model_eval_int(any ctx, any s, any ast) any {
   "Evaluate a native integer expression and preserve its arbitrary precision."
   if !_native_ctx(ctx) || solver_check_result(ctx, s) != SAT { return nil }
   def state = _native_solver_state(s)
   def result = expr_eval(ast, solver_model(state))
   result.get("known", false) ? nt.Z(result.get("value", 0)) : nil
}

fn const_decl(any ctx, any ast) any {
   "Return the symbol name for a native bitvector variable."
   if !_native_ctx(ctx) { return nil }
   is_dict(ast) && ast.get("kind", "") == "var" ? ast.get("name", nil) : nil
}

fn _bin_to_hex(str b) str {
   def n = b.len
   def rem = n % 4
   mut s = b
   if rem != 0 {
      mut j = 0
      while j < 4 - rem { s = "0" + s j += 1 }
   }
   def hex_chars = "0123456789abcdef"
   mut out = str.Builder(max(16, (s.len / 4) + 8))
   mut i = 0
   def total = s.len
   while i < total {
      def nibble = (load8(s,i)-48)*8 + (load8(s,i+1)-48)*4 + (load8(s,i+2)-48)*2 + (load8(s,i+3)-48)
      out = str.builder_append(out, str.chr(load8(hex_chars, nibble)))
      i += 4
   }
   def text = str.builder_to_str(out)
   str.builder_free(out)
   text
}

fn _slice_from(str s, int start) str {
   mut out = str.Builder(max(0, s.len - start))
   mut i = start
   while i < s.len {
      out = str.builder_append(out, str.chr(load8(s, i)))
      i += 1
   }
   def text = str.builder_to_str(out)
   str.builder_free(out)
   text
}

fn model_eval_hex(any ctx, any solver, any ast) any {
   "Evaluate an AST in the current model and return its value as a hex string.
   Works for any bit width(8, 16, 32, 64, 128, ...)."
   if !_native_ctx(ctx) { return nil }
   def value = model_eval_u64(ctx, solver, ast)
   if value == nil { return nil }
   nt.is_bigint(value) ? nt.bigint_to_hex(value) : to_hex(int(value), 0)
}

fn hex_width(any hex, any bits) any {
   "Normalize a hex string to the low `bits` bits, padded to that exact nibble width."
   if hex == nil { return nil }
   mut h = str.lower(str.strip(to_str(hex)))
   if h.len >= 2 && load8(h, 0) == 35 && load8(h, 1) == 120 {
      h = _slice_from(h, 2)
   } elif h.len >= 2 && load8(h, 0) == 35 && load8(h, 1) == 98 {
      h = _bin_to_hex(_slice_from(h, 2))
   } elif h.len >= 2 && load8(h, 0) == 48 && load8(h, 1) == 120 {
      h = _slice_from(h, 2)
   }
   def width = (int(bits) + 3) / 4
   if width <= 0 { return h }
   if h.len > width { h = _slice_from(h, h.len - width) }
   while h.len < width { h = "0" + h }
   h
}

fn model_eval_hex_width(any ctx, any solver, any ast, any bits) any {
   "Evaluate an AST as hex and normalize the result to `bits` width."
   hex_width(model_eval_hex(ctx, solver, ast), bits)
}

fn bv_u8(any ctx, any v) any {
   "Create an 8-bit bitvector constant from integer `v`."
   bv_u64(ctx, v & 255, 8)
}

fn bv_u16(any ctx, any v) any {
   "Create a 16-bit bitvector constant from integer `v`."
   bv_u64(ctx, v & 65535, 16)
}

fn bv_u32(any ctx, any v) any {
   "Create a 32-bit bitvector constant from integer `v`."
   bv_u64(ctx, v & 4294967295, 32)
}

fn bv_bytes(any ctx, str prefix, int n) list {
   "Create `n` symbolic 8-bit variables named `prefix0`, `prefix1`, ..."
   mut out = []
   mut i = 0
   while i < n {
      out = out.append(bv_const(ctx, to_str(prefix) + to_str(i), 8))
      i += 1
   }
   out
}

fn bv_words(any ctx, str prefix, int n, any bits=32) list {
   "Create `n` symbolic bitvector variables named `prefix0`, `prefix1`, ... with `bits` width."
   mut out = []
   mut i = 0
   while i < n {
      out = out.append(bv_const(ctx, to_str(prefix) + to_str(i), bits))
      i += 1
   }
   out
}

fn _bytes_input_len(any values) int {
   if is_str(values) || is_bytes(values) { return values.len }
   if is_list(values) { return values.len }
   0
}

fn _bytes_input_at(any values, int i) int {
   if is_str(values) || is_bytes(values) { return load8(values, i) & 255 }
   if is_list(values) { return int(values.get(i, 0)) & 255 }
   0
}

fn _bytes_key_at(any key, int i) int {
   if is_int(key) { return int(key) & 255 }
   def n = _bytes_input_len(key)
   if n <= 0 { return 0 }
   _bytes_input_at(key, i % n)
}

fn solver_assert_bytes_eq(any ctx, any solver, list xs, any values) int {
   "Assert a symbolic byte vector equals a string, bytes object, or integer list.
   Returns the number of byte constraints asserted."
   def n = min(xs.len, _bytes_input_len(values))
   mut i = 0
   while i < n {
      solver_assert(ctx, solver, mk_eq(ctx, xs[i], bv_u8(ctx, _bytes_input_at(values, i))))
      i += 1
   }
   n
}

fn solver_assert_bytes_xor_eq(any ctx, any solver, list xs, any key, any values) int {
   "Assert `(xs[i] xor key[i]) == values[i]`.
   `key` may be a scalar byte, string/bytes, or integer list and repeats when shorter than `xs`."
   def n = min(xs.len, _bytes_input_len(values))
   mut i = 0
   while i < n {
      def lhs = bvxor(ctx, xs[i], bv_u8(ctx, _bytes_key_at(key, i)))
      solver_assert(ctx, solver, mk_eq(ctx, lhs, bv_u8(ctx, _bytes_input_at(values, i))))
      i += 1
   }
   n
}

fn solver_assert_bytes_xor_reduce8(any ctx, any solver, list xs, any value) int {
   "Assert the xor-reduction of a byte vector equals `value` modulo 256."
   mut acc = bv_u8(ctx, 0)
   mut i = 0
   while i < xs.len {
      acc = bvxor(ctx, acc, xs[i])
      i += 1
   }
   solver_assert(ctx, solver, mk_eq(ctx, acc, bv_u8(ctx, value)))
   xs.len
}

fn solver_assert_bytes_add_sum8(any ctx, any solver, list xs, any value) int {
   "Assert the byte-wise sum of a vector equals `value` modulo 256."
   mut acc = bv_u8(ctx, 0)
   mut i = 0
   while i < xs.len {
      acc = bvadd(ctx, acc, xs[i])
      i += 1
   }
   solver_assert(ctx, solver, mk_eq(ctx, acc, bv_u8(ctx, value)))
   xs.len
}

fn solver_assert_bytes_ascii_range(any ctx, any solver, list xs, any lo=32, any hi=126) int {
   "Constrain symbolic bytes to an inclusive ASCII byte range."
   mut low = max(0, int(lo))
   mut high = min(255, int(hi))
   if low > high {
      def tmp = low
      low = high
      high = tmp
   }
   mut i = 0
   while i < xs.len {
      solver_assert(ctx, solver, bvuge(ctx, xs[i], bv_u8(ctx, low)))
      solver_assert(ctx, solver, bvule(ctx, xs[i], bv_u8(ctx, high)))
      i += 1
   }
   xs.len
}

fn _bv_shift(any ctx, any shift, any bits) any { bv_u64(ctx, int(shift) % int(bits), bits) }

fn _bv_rotation_amount(any shift, any bits) int {
   def width = int(bits)
   if width <= 0 { return 0 }
   big.bigint_to_int(big.bigint_mod(nt.Z(shift), big.bigint_from_int(width)))
}

fn bvrotl(any ctx, any a, any shift, any bits) any {
   "Rotate bitvector `a` left by constant `shift` within `bits` bits."
   def s = _bv_rotation_amount(shift, bits)
   if _native_ctx(ctx) { return expr_rol(a, expr_bv_const(int(bits), s)) }
   if s == 0 { return a }
   def left = bvshl(ctx, a, _bv_shift(ctx, s, bits))
   def right = bvlshr(ctx, a, _bv_shift(ctx, int(bits) - s, bits))
   bvor(ctx, left, right)
}

fn bvrotr(any ctx, any a, any shift, any bits) any {
   "Rotate bitvector `a` right by constant `shift` within `bits` bits."
   def s = _bv_rotation_amount(shift, bits)
   if _native_ctx(ctx) { return expr_ror(a, expr_bv_const(int(bits), s)) }
   if s == 0 { return a }
   def right = bvlshr(ctx, a, _bv_shift(ctx, s, bits))
   def left = bvshl(ctx, a, _bv_shift(ctx, int(bits) - s, bits))
   bvor(ctx, left, right)
}

fn model_eval_bytes(any ctx, any solver, list xs) any {
   "Evaluate a list of 8-bit ASTs in the current model and return byte integers."
   if !solver_check(ctx, solver) { return nil }
   ;; Keep a single verified SAT assignment for the entire byte vector.
   ;; Calling model_eval_u64 for every byte re-runs the solver each time,
   ;; which is costly and may select a different satisfying model.
   def native = _native_ctx(ctx)
   def model = native ? _native_solver_state(solver).get("model", dict()) : dict()
   mut out = []
   mut i = 0
   while i < xs.len {
      def evaluated = native ? expr_eval(xs[i], model) : dict()
      def v = native ? (evaluated.get("known", false) ? evaluated.get("value", nil) : nil) :
      model_eval_u64(ctx, solver, xs[i])
      if v == nil { return nil }
      out = out.append(v & 255)
      i += 1
   }
   out
}

fn model_eval_bytes_hex(any ctx, any solver, list xs) any {
   "Evaluate 8-bit ASTs and return a packed lowercase hex string."
   def bs = model_eval_bytes(ctx, solver, xs)
   if bs == nil { return nil }
   mut out = str.Builder(max(16, bs.len * 2))
   mut i = 0
   while i < bs.len {
      out = str.builder_append(out, str.to_hex(bs[i] & 255, 2))
      i += 1
   }
   def text = str.builder_to_str(out)
   str.builder_free(out)
   text
}

fn model_eval_ascii(any ctx, any solver, list xs) any {
   "Evaluate a list of 8-bit ASTs and return an ASCII string."
   def bs = model_eval_bytes(ctx, solver, xs)
   if bs == nil { return nil }
   mut out = str.Builder(bs.len)
   mut i = 0
   while i < bs.len {
      out = str.builder_append(out, str.chr(bs[i]))
      i += 1
   }
   def text = str.builder_to_str(out)
   str.builder_free(out)
   text
}

fn model_eval_ascii_checked(any ctx, any solver, list xs, any lo=0, any hi=255) any {
   "Evaluate 8-bit ASTs as a string, returning nil if any byte is outside range."
   def bs = model_eval_bytes(ctx, solver, xs)
   if bs == nil { return nil }
   mut low = max(0, int(lo))
   mut high = min(255, int(hi))
   if low > high {
      def tmp = low
      low = high
      high = tmp
   }
   mut out = str.Builder(bs.len)
   mut i = 0
   while i < bs.len {
      def b = bs[i]
      if b < low || b > high {
         str.builder_free(out)
         return nil
      }
      out = str.builder_append(out, str.chr(b))
      i += 1
   }
   def text = str.builder_to_str(out)
   str.builder_free(out)
   text
}

fn model_eval_decl_bv_hex(any ctx, any solver, any decl, any bits) any {
   "Evaluate a constant declaration in the current model and return its value as a hex string."
   if !_native_ctx(ctx) || solver_check_result(ctx, solver) != SAT { return nil }
   def value = _native_solver_state(solver).get("model", dict()).get(to_str(decl), nil)
   if value == nil { return nil }
   hex_width(nt.is_bigint(value) ? nt.bigint_to_hex(value) : to_hex(int(value), 0), bits)
}

fn solver_assert_decl_not_hex(any ctx, any solver, any ast, str hex, any bits) any {
   "Assert that variable `ast` is NOT equal to the given hex value(solution blocking)."
   if !_native_ctx(ctx) { return nil }
   def val = bv_hex(ctx, hex, bits)
   solver_assert(ctx, solver, mk_neq(ctx, ast, val))
}

fn parser_ctx_new(any ctx) any {
   "Native parser contexts are represented by ordinary Nytrix records."
   _native_ctx(ctx) ? {"backend":"nytrix-native","declarations":dict()} : dict()
}

fn parser_ctx_free(any ctx, any pc) any {
   "Native parser context cleanup requires no external calls."
   nil
}

fn parser_ctx_add_decl(any ctx, any pc, any decl) any {
   "Register a native symbol name in the parser context."
   if !_native_ctx(ctx) || !is_dict(pc) || !is_str(decl) { return false }
   pc.set("declarations", pc.get("declarations", dict()).set(decl, true))
}

fn parser_ctx_parse(any ctx, any pc, str script) any {
   "Parse the supported native SMT-LIB subset into asserted-expression ASTs."
   if _native_ctx(ctx) {
      def parsed = parse_smtlib(script)
      if !parsed.get("ok",false) { return [] }
      return parsed.get("expressions",[])
   }
   []
}

fn solver_assert_ast_vector(any ctx, any solver, any vec) any {
   "Assert all expressions in a native list into the solver."
   if !_native_ctx(ctx) || !is_list(vec) { return 0 }
   mut i = 0
   while i < vec.len {
      solver_assert(ctx, solver, vec[i])
      i += 1
   }
   vec.len
}

fn ast_vector_free(any ctx, any vec) any {
   "Release a native AST list; garbage collection owns its storage."
   nil
}

fn session_new() any {
   "Create a native session(context + solver pair) as a [ctx, solver] list."
   def ctx = ctx_native()
   def s = solver_new(ctx)
   if !_is_handle(s) { return nil }
   [ctx, s]
}

fn _session_z3_new() any {
   "Create an optional Z3 session for SMT-LIB parser helpers."
   def ctx = z3_ctx_new()
   if !_is_handle(ctx) { return nil }
   def s = z3_solver_new(ctx)
   if !_is_handle(s) { z3_ctx_del(ctx) return nil }
   [ctx, s]
}

fn session_free(any sess) any {
   "Destroy a native or Z3 session created by a session constructor."
   if sess == nil { return nil }
   def ctx = sess.get(0)
   def s = sess.get(1)
   solver_del(ctx, s)
   ctx_del(ctx)
}

fn session_ctx(any sess) any {
   "Return the context handle from a session."
   sess.get(0)
}

fn session_solver(any sess) any {
   "Return the solver handle from a session."
   sess.get(1)
}

fn session_check(any sess) int {
   "Check a native or Z3 session and return SAT(1), UNSAT(-1), or UNKNOWN(0)."
   def ctx = sess.get(0)
   def s = sess.get(1)
   solver_check_result(ctx, s)
}

fn solve_qf_bv_const_hex(str script, str name, any bits) any {
   "One-shot high-level helper: parse full SMT-LIB2 `script`, check satisfiability,
   and return the value of variable `name` (bitvector of `bits` width) as a hex string.
   Returns nil if UNSAT or Z3 is unavailable."
   def sess = _session_z3_new()
   if sess == nil { return nil }
   def ctx = session_ctx(sess)
   def s = session_solver(sess)
   z3_solver_from_string(ctx, s, script)
   if session_check(sess) != SAT {
      session_free(sess)
      return nil
   }
   def x = bv_const(ctx, name, bits)
   def result = model_eval_hex(ctx, s, x)
   session_free(sess)
   result
}

fn solve_qf_bv_bytes(str script, str prefix, int n) any {
   "One-shot helper for byte-vector SMT-LIB problems; returns model bytes."
   def sess = _session_z3_new()
   if sess == nil { return nil }
   def ctx = session_ctx(sess)
   def s = session_solver(sess)
   z3_solver_from_string(ctx, s, script)
   if session_check(sess) != SAT {
      session_free(sess)
      return nil
   }
   def xs = bv_bytes(ctx, prefix, n)
   def result = model_eval_bytes(ctx, s, xs)
   session_free(sess)
   result
}

fn solve_qf_bv_bytes_hex(str script, str prefix, int n) any {
   "One-shot helper for byte-vector SMT-LIB problems; returns packed model hex."
   def sess = _session_z3_new()
   if sess == nil { return nil }
   def ctx = session_ctx(sess)
   def s = session_solver(sess)
   z3_solver_from_string(ctx, s, script)
   if session_check(sess) != SAT {
      session_free(sess)
      return nil
   }
   def xs = bv_bytes(ctx, prefix, n)
   def result = model_eval_bytes_hex(ctx, s, xs)
   session_free(sess)
   result
}

fn solve_qf_bv_ascii(str script, str prefix, int n) any {
   "One-shot helper for byte-vector SMT-LIB problems named prefix0..prefixN."
   def sess = _session_z3_new()
   if sess == nil { return nil }
   def ctx = session_ctx(sess)
   def s = session_solver(sess)
   z3_solver_from_string(ctx, s, script)
   if session_check(sess) != SAT {
      session_free(sess)
      return nil
   }
   def xs = bv_bytes(ctx, prefix, n)
   def result = model_eval_ascii(ctx, s, xs)
   session_free(sess)
   result
}

#main {
   if z3_available() {
      ;; int-api style tests
      def ctx = z3_ctx_new()
      if ctx {
         def solver = z3_solver_new(ctx)
         if solver {
            def x = z3_int_const(ctx, "x")
            def y = z3_int_const(ctx, "y")
            solver_assert(ctx, solver, int_ge(ctx, x, int_val(ctx, 0)))
            solver_assert(ctx, solver, int_le(ctx, x, int_val(ctx, 2)))
            solver_assert(ctx, solver, int_ge(ctx, y, int_val(ctx, 0)))
            solver_assert(ctx, solver, int_le(ctx, y, int_val(ctx, 2)))
            solver_assert(ctx, solver, mk_eq(ctx, int_mod(ctx, int_add(ctx, [
                           int_mul(ctx, [int_val(ctx, 7), x]),
                           int_mul(ctx, [int_val(ctx, 5), y]),
                        ]), int_val(ctx, 11)), int_val(ctx, 8)))
            solver_assert(ctx, solver, mk_eq(ctx, int_add(ctx, [x, y]), int_val(ctx, 3)))
            if solver_check(ctx, solver) {
               def xv = model_eval_u64(ctx, solver, x)
               def yv = model_eval_u64(ctx, solver, y)
               assert(xv == 2 && yv == 1, "integer model values")
            }
            solver_del(ctx, solver)
         }
         ctx_del(ctx)
      }
      ;; z3-style tests
      def ctx2 = z3_ctx_new()
      if ctx2 {
         def s = z3_solver_new(ctx2)
         if s {
            def sort = z3_bv_sort(ctx2, 32)
            def sym = z3_sym(ctx2, "x")
            def x2 = z3_bv_const(ctx2, "x2", 32)
            assert(x2 != 0, "x is null")
            def k = z3_bv_u64(ctx2, 0x1337, 32)
            assert(k != 0, "k is null")
            def eq = z3_eq(ctx2, x2, k)
            z3_solver_assert(ctx2, s, eq)
            def sat = z3_solver_check(ctx2, s)
            if sat {
               def xv2 = z3_model_eval_u64(ctx2, s, x2)
               assert(xv2 != nil, "x eval")
               assert((int(xv2) & 0xFFFFFFFF) == 0x1337, "x value")
            }
            z3_solver_del(ctx2, s)
         }
         z3_ctx_del(ctx2)
      }
   }
   print("✓ core.math.smt self-test passed")
}

;; Native expression, parser, finite-domain, and bit-blasted SAT kernels.
fn native_solver_new(int max_assignments=1000000) dict {
   {"native": true, "vars": dict(), "int_vars": dict(), "bool_vars":dict(), "constraints": {"n": 0},
      "declarations":dict(),"scopes":[],"assumptions":[],"max_assignments": max(1, max_assignments),
      "_query_version":0,"result": "unknown", "model": dict(), "visited": 0}
}

fn expr_bv_const(int bits, any value) dict {
   if bits <= 0 || bits > 4096 { return {"kind": "error", "reason": "unsupported_variable_width"} }
   def parsed = nt.Z(value)
   if bits > 62 { return {"kind": "const", "bits": bits, "value": _wide_wrap(parsed, bits)} }
   {"kind": "const", "bits": bits, "value": big.bigint_to_int(nt.mod(parsed, _wide_modulus(bits)))}
}

fn expr_bv_hex(int bits, str hex) dict {
   if bits <= 0 || bits > 4096 { return {"kind": "error", "reason": "unsupported_variable_width"} }
   mut value = big.bigint_from_int(0)
   mut i = 0
   while i < hex.len {
      def c = load8(hex, i)
      def digit = c >= 48 && c <= 57 ? c - 48 : (c >= 65 && c <= 70 ? c - 55 : c - 87)
      if digit < 0 || digit > 15 { return {"kind": "error", "reason": "invalid_hex_constant"} }
      value = big.bigint_add(big.bigint_mul(value, big.bigint_from_int(16)), big.bigint_from_int(digit))
      i += 1
   }
   if bits <= 62 { return expr_bv_const(bits, _wide_wrap(value, bits)) }
   {"kind": "const", "bits": bits, "value": _wide_wrap(value, bits)}
}

fn _wide_modulus(int bits) bigint {
   big.bigint_lshift(big.bigint_from_int(1), bits)
}

fn _wide_mask(int bits) bigint {
   big.bigint_sub(_wide_modulus(bits), big.bigint_from_int(1))
}

fn _wide_wrap(any value, int bits) bigint {
   nt.mod(nt.Z(value), _wide_modulus(bits))
}

fn _wide_signed(any value, int bits) bigint {
   def word = _wide_wrap(value, bits)
   def sign = big.bigint_lshift(big.bigint_from_int(1), bits - 1)
   big.bigint_cmp(big.bigint_and(word, sign), big.bigint_from_int(0)) != 0 ?
   big.bigint_sub(word, _wide_modulus(bits)) : word
}

fn expr_unsupported(str reason) dict {
   {"kind": "error", "reason": reason}
}

fn expr_int_const(any value) dict {
   {"kind": "int_const", "sort": "int", "value": nt.Z(value)}
}

fn expr_int_var(str name) dict {
   if name.len == 0 { return expr_unsupported("invalid_integer_symbol") }
   {"kind": "int_var", "sort": "int", "name": name}
}

fn expr_int_to_bv(int bits, dict value) dict {
   if value.get("kind", "") == "error" { return value }
   if bits <= 0 || bits > 4096 || to_str(value.get("sort", "")) != "int" {
      return expr_unsupported("invalid_int_to_bv")
   }
   {"kind": "int_to_bv", "sort": "bv", "bits": bits, "value": value}
}

fn _expr_bv_to_int(str kind, dict value) dict {
   if value.get("kind", "") == "error" { return value }
   if int(value.get("bits", 0)) <= 0 || to_str(value.get("sort", "bv")) != "bv" {
      return expr_unsupported("invalid_bv_to_int")
   }
   {"kind": kind, "sort": "int", "value": value}
}

fn expr_bv_to_uint(dict value) dict { _expr_bv_to_int("bv_to_uint", value) }

fn expr_bv_to_sint(dict value) dict { _expr_bv_to_int("bv_to_sint", value) }

fn _expr_int_binary(str kind, dict left, dict right) dict {
   if left.get("kind", "") == "error" { return left }
   if right.get("kind", "") == "error" { return right }
   if to_str(left.get("sort", "")) != "int" ||
   to_str(right.get("sort", "")) != "int" {
      return expr_unsupported("integer_sort_mismatch")
   }
   if kind == "int_le" || kind == "int_lt" || kind == "int_ge" ||
   kind == "int_gt" || kind == "eq" || kind == "ne" {
      return {"kind": kind, "bits": 1, "sort": "bool", "left": left, "right": right}
   }
   {"kind": kind, "sort": "int", "left": left, "right": right}
}

fn expr_int_add(dict left, dict right) dict { _expr_int_binary("int_add", left, right) }

fn expr_int_sub(dict left, dict right) dict { _expr_int_binary("int_sub", left, right) }

fn expr_int_mul(dict left, dict right) dict { _expr_int_binary("int_mul", left, right) }

fn expr_int_div(dict left, dict right) dict { _expr_int_binary("int_div", left, right) }

fn expr_int_mod(dict left, dict right) dict { _expr_int_binary("int_mod", left, right) }

fn expr_int_le(dict left, dict right) dict { _expr_int_binary("int_le", left, right) }

fn expr_int_lt(dict left, dict right) dict { _expr_int_binary("int_lt", left, right) }

fn expr_int_ge(dict left, dict right) dict { _expr_int_binary("int_ge", left, right) }

fn expr_int_gt(dict left, dict right) dict { _expr_int_binary("int_gt", left, right) }

fn expr_int_neg(dict value) dict {
   _expr_int_binary("int_sub", expr_int_const(0), value)
}

fn expr_bv_var(str name, int bits) dict {
   if name.len == 0 || bits <= 0 || bits > 4096 {
      return {"kind": "error", "reason": "invalid_symbol_or_width"}
   }
   {"kind": "var", "name": name, "bits": bits}
}

fn _expr_binary(str kind, dict left, dict right) dict {
   if left.get("kind", "") == "error" { return left }
   if right.get("kind", "") == "error" { return right }
   def left_sort = to_str(left.get("sort", "bv"))
   def right_sort = to_str(right.get("sort", "bv"))
   if left_sort == "int" || right_sort == "int" {
      if kind == "eq" || kind == "ne" { return _expr_int_binary(kind, left, right) }
      return expr_unsupported("bitvector_integer_sort_mismatch")
   }
   if left_sort == "bool" || right_sort == "bool" {
      if (kind == "eq" || kind == "ne") && left_sort == "bool" && right_sort == "bool" {
         return {"kind": kind, "bits": 1, "sort": "bool", "left": left, "right": right}
      }
      return expr_unsupported("bitvector_boolean_sort_mismatch")
   }
   if left_sort != "bv" || right_sort != "bv" {
      return expr_unsupported("unsupported_expression_sort")
   }
   def left_bits = int(left.get("bits", 0))
   def right_bits = int(right.get("bits", 0))
   if left_bits <= 0 || left_bits != right_bits {
      return {"kind": "error", "reason": "bitwidth_mismatch"}
   }
   if kind == "eq" || kind == "ne" || kind == "ult" || kind == "ule" || kind == "ugt" || kind == "uge" ||
   kind == "slt" || kind == "sle" || kind == "sgt" || kind == "sge" {
      return {"kind": kind, "bits": 1, "sort":"bool", "left": left, "right": right}
   }
   {"kind": kind, "sort": "bv", "bits": left_bits, "left": left, "right": right}
}

fn expr_add(dict left, dict right) dict { _expr_binary("add", left, right) }

fn expr_sub(dict left, dict right) dict { _expr_binary("sub", left, right) }

fn expr_mul(dict left, dict right) dict { _expr_binary("mul", left, right) }

fn expr_xor(dict left, dict right) dict { _expr_binary("xor", left, right) }

fn expr_and(dict left, dict right) dict { _expr_binary("and", left, right) }

fn expr_or(dict left, dict right) dict { _expr_binary("or", left, right) }

fn expr_shl(dict left, dict right) dict { _expr_binary("shl", left, right) }

fn expr_lshr(dict left, dict right) dict { _expr_binary("lshr", left, right) }

fn expr_ashr(dict left, dict right) dict { _expr_binary("ashr", left, right) }

fn expr_rol(dict left, dict right) dict { _expr_binary("rol", left, right) }

fn expr_ror(dict left, dict right) dict { _expr_binary("ror", left, right) }

fn expr_udiv(dict left, dict right) dict { _expr_binary("udiv", left, right) }

fn expr_urem(dict left, dict right) dict { _expr_binary("urem", left, right) }

fn expr_sdiv(dict left, dict right) dict { _expr_binary("sdiv", left, right) }

fn expr_srem(dict left, dict right) dict { _expr_binary("srem", left, right) }

fn expr_smod(dict left, dict right) dict { _expr_binary("smod", left, right) }

fn expr_bvcomp(dict left, dict right) dict {
   if left.get("kind", "") == "error" { return left }
   if right.get("kind", "") == "error" { return right }
   def bits = int(left.get("bits", 0))
   if bits <= 0 || bits != int(right.get("bits", 0)) ||
   to_str(left.get("sort", "bv")) != "bv" || to_str(right.get("sort", "bv")) != "bv" {
      return {"kind": "error", "reason": "bitwidth_mismatch"}
   }
   {"kind": "bvcomp", "bits": 1, "sort": "bv", "left": left, "right": right}
}

fn _expr_bv_reduce(str kind, dict value) dict {
   if value.get("kind", "") == "error" { return value }
   def bits = int(value.get("bits", 0))
   if bits <= 0 || to_str(value.get("sort", "bv")) != "bv" {
      return {"kind": "error", "reason": "invalid_reduction_operand"}
   }
   {"kind": kind, "bits": 1, "sort": "bv", "value": value}
}

fn expr_bvredand(dict value) dict { _expr_bv_reduce("bvredand", value) }

fn expr_bvredor(dict value) dict { _expr_bv_reduce("bvredor", value) }

fn expr_ult(dict left, dict right) dict { _expr_binary("ult", left, right) }

fn expr_ule(dict left, dict right) dict { _expr_binary("ule", left, right) }

fn expr_ugt(dict left, dict right) dict { _expr_binary("ugt", left, right) }

fn expr_uge(dict left, dict right) dict { _expr_binary("uge", left, right) }

fn expr_slt(dict left, dict right) dict { _expr_binary("slt", left, right) }

fn expr_sle(dict left, dict right) dict { _expr_binary("sle", left, right) }

fn expr_sgt(dict left, dict right) dict { _expr_binary("sgt", left, right) }

fn expr_sge(dict left, dict right) dict { _expr_binary("sge", left, right) }

fn expr_eq(dict left, dict right) dict { _expr_binary("eq", left, right) }

fn expr_ne(dict left, dict right) dict { _expr_binary("ne", left, right) }

fn expr_neg(dict value) dict {
   if value.get("kind", "") == "error" { return value }
   {"kind": "neg", "bits": int(value.get("bits", 0)), "value": value}
}

fn expr_extract(dict value, int high, int low) dict {
   if value.get("kind", "") == "error" { return value }
   def source_bits = int(value.get("bits", 0))
   if low < 0 || high < low || high >= source_bits {
      return {"kind": "error", "reason": "invalid_extract_range"}
   }
   {"kind": "extract", "bits": high - low + 1, "high": high, "low": low, "value": value}
}

fn expr_concat(dict high, dict low) dict {
   if high.get("kind", "") == "error" { return high }
   if low.get("kind", "") == "error" { return low }
   def bits = int(high.get("bits", 0)) + int(low.get("bits", 0))
   if bits <= 0 || bits > 4096 { return {"kind": "error", "reason": "unsupported_concat_width"} }
   {"kind": "concat", "bits": bits, "left": high, "right": low}
}

fn _expr_extend(str kind, dict value, int extra_bits) dict {
   if value.get("kind", "") == "error" { return value }
   def bits = int(value.get("bits", 0)) + extra_bits
   if extra_bits < 0 || bits <= 0 || bits > 4096 { return {"kind": "error", "reason": "invalid_extension_width"} }
   {"kind": kind, "bits": bits, "extra_bits": extra_bits, "value": value}
}

fn expr_zero_extend(dict value, int extra_bits) dict { _expr_extend("zero_extend", value, extra_bits) }

fn expr_sign_extend(dict value, int extra_bits) dict { _expr_extend("sign_extend", value, extra_bits) }

fn expr_not(dict value) dict {
   if value.get("kind", "") == "error" { return value }
   {"kind": "not", "bits": int(value.get("bits", 0)), "value": value}
}

fn expr_bool_not(dict value) dict {
   if value.get("kind", "") == "error" { return value }
   if to_str(value.get("sort", "")) != "bool" {
      return expr_unsupported("boolean_sort_mismatch")
   }
   {"kind":"bool_not","bits":1,"sort":"bool","value":value}
}

fn expr_bool_const(bool value) dict {
   {"kind":"bool_const","sort":"bool","bits":1,"value":value}
}

fn expr_bool_var(str name) dict {
   if name.len == 0 { return expr_unsupported("invalid_boolean_symbol") }
   {"kind":"var","sort":"bool","bits":1,"name":name}
}

fn _expr_bool_binary(str kind, dict left, dict right) dict {
   if left.get("kind","")=="error" { return left }
   if right.get("kind","")=="error" { return right }
   if to_str(left.get("sort",""))!="bool" || to_str(right.get("sort",""))!="bool" {
      return expr_unsupported("boolean_sort_mismatch")
   }
   {"kind":kind,"bits":1,"sort":"bool","left":left,"right":right}
}

fn expr_bool_and(dict left, dict right) dict { _expr_bool_binary("bool_and",left,right) }

fn expr_bool_or(dict left, dict right) dict { _expr_bool_binary("bool_or",left,right) }

fn expr_bool_xor(dict left, dict right) dict { _expr_bool_binary("bool_xor",left,right) }

fn expr_bool_implies(dict left, dict right) dict { _expr_bool_binary("bool_implies",left,right) }

fn expr_bool_iff(dict left, dict right) dict { _expr_bool_binary("bool_iff",left,right) }

fn expr_ite(dict condition, dict when_true, dict when_false) dict {
   if condition.get("kind", "") == "error" { return condition }
   if when_true.get("kind", "") == "error" { return when_true }
   if when_false.get("kind", "") == "error" { return when_false }
   if to_str(condition.get("sort", "")) != "bool" || int(condition.get("bits", 0)) != 1 {
      return {"kind": "error", "reason": "invalid_ite_condition_sort"}
   }
   def true_sort = to_str(when_true.get("sort", ""))
   def false_sort = to_str(when_false.get("sort", ""))
   if true_sort == "int" || false_sort == "int" {
      if true_sort != "int" || false_sort != "int" {
         return {"kind": "error", "reason": "invalid_ite_sort"}
      }
      return {"kind": "ite", "sort": "int", "condition": condition,
         "when_true": when_true, "when_false": when_false}
   }
   if true_sort == "bool" || false_sort == "bool" {
      if true_sort!="bool" || false_sort!="bool" {
         return {"kind":"error","reason":"invalid_ite_sort"}
      }
      return {"kind":"ite","bits":1,"sort":"bool","condition":condition,
         "when_true":when_true,"when_false":when_false}
   }
   def bits = int(when_true.get("bits", 0))
   if bits <= 0 || bits > 4096 ||
   bits != int(when_false.get("bits", 0)) {
      return {"kind": "error", "reason": "invalid_ite_sort"}
   }
   {"kind": "ite", "bits": bits, "condition": condition, "when_true": when_true, "when_false": when_false}
}

fn _expr_register_vars(dict solver, dict expression, int depth=0) dict {
   if depth > 256 { return solver.set("error", "expression_depth_limit") }
   def kind = to_str(expression.get("kind", ""))
   if kind == "var" {
      def name = to_str(expression.get("name", ""))
      def bits = int(expression.get("bits", 0))
      mut vars = solver.get("vars", dict())
      mut bool_vars=solver.get("bool_vars",dict())
      def bool_sort=to_str(expression.get("sort",""))=="bool"
      if name.len==0 { return solver.set("error","invalid_symbol") }
      if bool_sort && bits!=1 { return solver.set("error","invalid_boolean_width") }
      if bool_sort && vars.contains(name) &&
      (!bool_vars.contains(name) || int(vars.get(name,0))!=1) {
         return solver.set("error","symbol_sort_mismatch")
      }
      if !bool_sort && bool_vars.contains(name) {
         return solver.set("error","symbol_sort_mismatch")
      }
      if vars.contains(name) && int(vars.get(name, 0)) != bits {
         return solver.set("error", "symbol_bitwidth_mismatch")
      }
      if bool_sort { bool_vars=bool_vars.set(name,true) }
      solver.set("vars", vars.set(name, bits)).set("bool_vars",bool_vars)
   } elif kind == "int_var" {
      def name = to_str(expression.get("name", ""))
      mut vars = solver.get("vars", dict())
      mut int_vars = solver.get("int_vars", dict())
      if name.len == 0 { return solver.set("error", "invalid_integer_symbol") }
      if vars.contains(name) && int(vars.get(name, 0)) != -1 {
         return solver.set("error", "symbol_sort_mismatch")
      }
      vars = vars.set(name, -1)
      int_vars = int_vars.set(name, true)
      solver.set("vars", vars).set("int_vars", int_vars)
   } elif kind == "const" || kind == "bool_const" || kind == "int_const" {
      solver
   } elif kind == "ite" {
      def with_condition = _expr_register_vars(solver, expression.get("condition", dict()), depth + 1)
      if with_condition.contains("error") { return with_condition }
      def with_true = _expr_register_vars(with_condition, expression.get("when_true", dict()), depth + 1)
      if with_true.contains("error") { return with_true }
      _expr_register_vars(with_true, expression.get("when_false", dict()), depth + 1)
   } elif kind == "not" || kind == "bool_not" || kind == "neg" || kind == "int_neg" || kind == "extract" ||
   kind == "zero_extend" || kind == "sign_extend" || kind == "bvredand" || kind == "bvredor" ||
   kind == "int_to_bv" || kind == "bv_to_uint" || kind == "bv_to_sint" {
      _expr_register_vars(solver, expression.get("value", dict()), depth + 1)
   } elif (kind == "bool_and" || kind == "bool_or" || kind == "bool_xor" ||
      kind == "bool_implies" || kind == "bool_iff" || kind == "concat" ||
      kind == "eq" || kind == "ne" || kind == "bvcomp" ||
      kind == "ult" || kind == "ule" || kind == "ugt" || kind == "uge" ||
      kind == "slt" || kind == "sle" || kind == "sgt" || kind == "sge" ||
      kind == "add" || kind == "sub" || kind == "mul" || kind == "xor" ||
      kind == "and" || kind == "or" || kind == "shl" || kind == "lshr" ||
      kind == "ashr" || kind == "rol" || kind == "ror" ||
      kind == "udiv" || kind == "urem" || kind == "sdiv" || kind == "srem" || kind == "smod" ||
      kind == "int_add" || kind == "int_sub" || kind == "int_mul" ||
      kind == "int_div" || kind == "int_mod" ||
      kind == "int_le" || kind == "int_lt" || kind == "int_ge" || kind == "int_gt") &&
   expression.contains("left") && expression.contains("right") {
      def with_left = _expr_register_vars(solver, expression.get("left", dict()), depth + 1)
      if with_left.contains("error") { return with_left }
      _expr_register_vars(with_left, expression.get("right", dict()), depth + 1)
   } else { solver.set("error", "unsupported_expression_operator") }
}

fn _solver_assert_expr_inner(dict solver, dict expression, int depth=0) dict {
   if solver.contains("error") { return solver }
   if depth>256 { return solver.set("error","expression_depth_limit") }
   if expression.get("kind", "") == "error" { return solver.set("error", expression.get("reason", "invalid_expression")) }
   if int(expression.get("bits", 0)) != 1 || to_str(expression.get("sort", "")) != "bool" {
      return solver.set("error", "asserted_expression_must_be_boolean")
   }
   if expression.get("kind","")=="bool_and" {
      solver=_solver_assert_expr_inner(solver,expression.get("left",dict()),depth+1)
      if solver.contains("error") { return solver }
      return _solver_assert_expr_inner(solver,expression.get("right",dict()),depth+1)
   }
   solver = _expr_register_vars(solver, expression)
   if solver.contains("error") { return solver }
   def constraints = solver.get("constraints", {"n": 0})
   def n = int(constraints.get("n", 0))
   constraints = constraints.set("c" + to_str(n), {"kind": "expr", "expr": expression})
   .set("n", n + 1)
   solver.set("constraints", constraints)
}

fn solver_assert_expr(dict solver, dict expression) dict {
   def asserted=_solver_assert_expr_inner(solver,expression)
   asserted.contains("error") ? asserted : _native_invalidate_query(asserted)
}

fn solver_scope_push(dict solver) dict {
   if solver.contains("error") { return solver }
   def constraints = solver.get("constraints",{"n":0})
   def snapshot={"constraints":int(constraints.get("n",0)),
      "vars":dict_clone(solver.get("vars",dict())),
      "int_vars":dict_clone(solver.get("int_vars",dict())),
      "bool_vars":dict_clone(solver.get("bool_vars",dict())),
      "declarations":dict_clone(solver.get("declarations",dict()))}
   def scopes = solver.get("scopes",[]).append(snapshot)
   _native_invalidate_query(solver.set("scopes",scopes))
}

fn solver_scope_pop(dict solver, int levels=1) dict {
   if solver.contains("error") { return solver }
   if levels < 0 { return solver.set("error","invalid_scope_count") }
   if levels == 0 { return solver }
   def scopes = solver.get("scopes",[])
   if levels > scopes.len { return solver.set("error","scope_underflow") }
   def keep = scopes.len - levels
   def snapshot=scopes[keep]
   def count = is_dict(snapshot)?int(snapshot.get("constraints",0)):int(snapshot)
   mut list<dict> remaining = []
   mut int i = 0
   while i < keep {
      remaining = remaining.append(scopes[i])
      i += 1
   }
   mut dict constraints = solver.get("constraints",{"n":0})
   constraints = constraints.set("n",count)
   mut restored=solver.set("scopes",remaining).set("constraints",constraints).
   set("result","unknown").set("model",dict()).set("visited",0)
   if is_dict(snapshot) {
      restored=restored.set("vars",snapshot.get("vars",dict())).
      set("int_vars",snapshot.get("int_vars",dict())).
      set("bool_vars",snapshot.get("bool_vars",dict())).
      set("declarations",snapshot.get("declarations",dict()))
   }
   _native_invalidate_query(restored)
}

fn native_solver_reset(dict solver) dict {
   _native_invalidate_query(solver.delete("error").set("constraints",{"n":0}).
      set("scopes",[]).set("assumptions",[]))
}

fn bv_var(dict solver, str name, int bits) dict {
   if name.len == 0 || bits <= 0 || bits > 62 {
      return solver.set("error", "variable_width_out_of_range")
   }
   mut vars = solver.get("vars", dict())
   vars = vars.set(name, bits)
   _native_invalidate_query(solver.set("vars", vars))
}

fn _add_constraint(dict solver, str kind, str name, int a, int b) dict {
   if !solver.get("vars", dict()).contains(name) { return solver.set("error", "unknown_variable") }
   def constraints = solver.get("constraints", {"n": 0})
   def n = int(constraints.get("n", 0))
   def record = {"kind": kind, "name": name, "a": a, "b": b}
   constraints = constraints.set("c" + to_str(n), record)
   constraints = constraints.set("n", n + 1)
   _native_invalidate_query(solver.set("constraints", constraints))
}

fn assert_eq(dict solver, str name, int value) dict {
   _add_constraint(solver, "eq", name, value, 0)
}

fn assert_ne(dict solver, str name, int value) dict {
   _add_constraint(solver, "ne", name, value, 0)
}

fn assert_range(dict solver, str name, int low, int high) dict {
   _add_constraint(solver, "range", name, low, high)
}

fn assert_add_eq(dict solver, str name, int addend, int result) dict {
   _add_constraint(solver, "add_eq", name, addend, result)
}

fn assert_sub_eq(dict solver, str name, int subtrahend, int result) dict {
   _add_constraint(solver, "sub_eq", name, subtrahend, result)
}

fn assert_xor_eq(dict solver, str name, int key, int result) dict {
   _add_constraint(solver, "xor_eq", name, key, result)
}

fn assert_rol_eq(dict solver, str name, int shift, int result) dict {
   _add_constraint(solver, "rol_eq", name, shift, result)
}

fn assert_ror_eq(dict solver, str name, int shift, int result) dict {
   _add_constraint(solver, "ror_eq", name, shift, result)
}

fn assert_and_eq(dict solver, str name, int mask, int result) dict {
   _add_constraint(solver, "and_eq", name, mask, result)
}

fn assert_or_eq(dict solver, str name, int mask, int result) dict {
   _add_constraint(solver, "or_eq", name, mask, result)
}

fn assert_not_eq(dict solver, str name, int result) dict {
   _add_constraint(solver, "not_eq", name, 0, result)
}

fn _add_global(dict solver, str kind, str prefix, int count, int value) dict {
   if count < 0 { return solver.set("error", "negative_constraint_width") }
   def vars = solver.get("vars", dict())
   mut i = 0
   while i < count {
      def name = prefix + to_str(i)
      if !vars.contains(name) { return solver.set("error", "unknown_variable") }
      if int(vars.get(name, 0)) != 8 { return solver.set("error", "byte_constraint_requires_8bit_variables") }
      i += 1
   }
   def constraints = solver.get("constraints", {"n": 0})
   def n = int(constraints.get("n", 0))
   def record = {"kind": kind, "name": prefix, "a": count, "b": value}
   constraints = constraints.set("c" + to_str(n), record)
   constraints = constraints.set("n", n + 1)
   _native_invalidate_query(solver.set("constraints", constraints))
}

fn assert_sum8(dict solver, str prefix, int count, int value) dict {
   _add_global(solver, "sum8", prefix, count, value)
}

fn assert_xor_reduce8(dict solver, str prefix, int count, int value) dict {
   _add_global(solver, "xor_reduce8", prefix, count, value)
}

fn _add_binary(dict solver, str kind, str left, str right, int result=0) dict {
   def vars = solver.get("vars", dict())
   if !vars.contains(left) || !vars.contains(right) { return solver.set("error", "unknown_variable") }
   if int(vars.get(left, 0)) != int(vars.get(right, 0)) {
      return solver.set("error", "bitwidth_mismatch")
   }
   def constraints = solver.get("constraints", {"n": 0})
   def n = int(constraints.get("n", 0))
   def record = {"kind": kind, "name": left, "other": right, "a": 0, "b": result}
   constraints = constraints.set("c" + to_str(n), record)
   constraints = constraints.set("n", n + 1)
   _native_invalidate_query(solver.set("constraints", constraints))
}

fn assert_var_eq(dict solver, str left, str right) dict {
   _add_binary(solver, "var_eq", left, right)
}

fn assert_var_ne(dict solver, str left, str right) dict {
   _add_binary(solver, "var_ne", left, right)
}

fn assert_var_add_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_add_eq", left, right, result)
}

fn assert_var_sub_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_sub_eq", left, right, result)
}

fn assert_var_mul_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_mul_eq", left, right, result)
}

fn assert_var_xor_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_xor_eq", left, right, result)
}

fn assert_var_shl_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_shl_eq", left, right, result)
}

fn assert_var_lshr_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_lshr_eq", left, right, result)
}

fn assert_var_ashr_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_ashr_eq", left, right, result)
}

fn assert_var_rol_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_rol_eq", left, right, result)
}

fn assert_var_ror_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_ror_eq", left, right, result)
}

fn assert_var_udiv_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_udiv_eq", left, right, result)
}

fn assert_var_urem_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_urem_eq", left, right, result)
}

fn assert_var_sdiv_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_sdiv_eq", left, right, result)
}

fn assert_var_srem_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_srem_eq", left, right, result)
}

fn assert_var_and_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_and_eq", left, right, result)
}

fn assert_var_or_eq(dict solver, str left, str right, int result) dict {
   _add_binary(solver, "var_or_eq", left, right, result)
}

fn assert_var_ult(dict solver, str left, str right) dict {
   _add_binary(solver, "var_ult", left, right)
}

fn assert_var_ule(dict solver, str left, str right) dict {
   _add_binary(solver, "var_ule", left, right)
}

fn assert_var_ugt(dict solver, str left, str right) dict {
   _add_binary(solver, "var_ugt", left, right)
}

fn assert_var_uge(dict solver, str left, str right) dict {
   _add_binary(solver, "var_uge", left, right)
}

fn assert_var_slt(dict solver, str left, str right) dict {
   _add_binary(solver, "var_slt", left, right)
}

fn assert_var_sle(dict solver, str left, str right) dict {
   _add_binary(solver, "var_sle", left, right)
}

fn assert_var_sgt(dict solver, str left, str right) dict {
   _add_binary(solver, "var_sgt", left, right)
}

fn assert_var_sge(dict solver, str left, str right) dict {
   _add_binary(solver, "var_sge", left, right)
}

fn _mul_mod(int left, int right, int mask) int {
   mut a = left & mask
   mut b = right & mask
   mut result = 0
   while b > 0 {
      if (b & 1) != 0 { result = (result + a) & mask }
      b = b >> 1
      a = (a << 1) & mask
   }
   result
}

fn _odd_inverse_mod2(int value, int bits) int {
   "Return the inverse of an odd value modulo 2^bits using overflow-safe modular products."
   if bits <= 0 || bits > 62 || (value & 1) == 0 { return 0 }
   mut inverse = 1
   mut precision = 1
   while precision < bits {
      def int next_precision = min(precision * 2, bits)
      def mask = (1 << next_precision) - 1
      def product = _mul_mod(value, inverse, mask)
      def correction = (2 - product) & mask
      inverse = _mul_mod(inverse, correction, mask)
      precision = next_precision
   }
   inverse & ((1 << bits) - 1)
}

fn _signed_value(int value, int bits) int {
   def sign_bit = 1 << (bits - 1)
   (value & sign_bit) != 0 ? value - (1 << bits) : value
}

fn _signed_div_mod(int left, int right, int bits, int mask) int {
   def a = _signed_value(left & mask, bits)
   def b = _signed_value(right & mask, bits)
   if b == 0 { return a < 0 ? 1 : mask }
   def min_signed = -(1 << (bits - 1))
   if a == min_signed && b == -1 { return min_signed & mask }
   def abs_a = a < 0 ? -a : a
   def abs_b = b < 0 ? -b : b
   def quotient = abs_a / abs_b
   (a < 0) != (b < 0) ? (-quotient) & mask : quotient & mask
}

fn _signed_rem_mod(int left, int right, int bits, int mask) int {
   def a = _signed_value(left & mask, bits)
   def b = _signed_value(right & mask, bits)
   if b == 0 { return left & mask }
   def abs_a = a < 0 ? -a : a
   def abs_b = b < 0 ? -b : b
   def remainder = abs_a % abs_b
   a < 0 ? (-remainder) & mask : remainder & mask
}

fn _signed_mod(int left, int right, int bits, int mask) int {
   def a = _signed_value(left & mask,bits)
   def b = _signed_value(right & mask,bits)
   if b == 0 { return left & mask }
   def abs_a = a < 0 ? -a : a
   def abs_b = b < 0 ? -b : b
   def remainder = abs_a % abs_b
   if remainder == 0 { return 0 }
   def same_sign = (a < 0) == (b < 0)
   def magnitude = same_sign ? remainder : abs_b - remainder
   (b < 0 ? -magnitude : magnitude) & mask
}

fn _signed_arshift(int value, int bits, int shift, int mask) int {
   def normalized = value & mask
   def sign_mask = 1 << (bits - 1)
   if shift >= bits { return (normalized & sign_mask) != 0 ? mask : 0 }
   if shift <= 0 { return value & mask }
   mut shifted = normalized >> shift
   if (normalized & sign_mask) != 0 {
      def retained_mask = (1 << (bits - shift)) - 1
      shifted = shifted | (mask & (~retained_mask))
   }
   shifted & mask
}

fn _expr_eval_wide(dict expression, dict model, int depth=0) dict {
   if depth > 256 { return {"known": false, "error": "expression_depth_limit"} }
   def kind = to_str(expression.get("kind", ""))
   def bits = int(expression.get("bits", 0))
   if bits <= 0 || bits > 4096 { return {"known": false, "error": "unsupported_expression_width"} }
   def mask = _wide_mask(bits)
   if kind == "ite" {
      def condition = _expr_eval(expression.get("condition", dict()), model, depth + 1)
      if !condition.get("known", false) { return condition }
      def branch = int(condition.get("value", 0)) != 0 ? "when_true" : "when_false"
      return _expr_eval(expression.get(branch, dict()), model, depth + 1)
   }
   if kind == "const" { return {"known": true, "value": _wide_wrap(expression.get("value", 0), bits)} }
   if kind == "var" {
      def name = to_str(expression.get("name", ""))
      return model.contains(name) ?
      {"known": true, "value": _wide_wrap(model.get(name, 0), bits)} : {"known": false}
   }
   if kind == "not" || kind == "neg" || kind == "extract" || kind == "zero_extend" ||
   kind == "sign_extend" || kind == "bvredand" || kind == "bvredor" || kind == "int_to_bv" {
      def inner = _expr_eval(expression.get("value", dict()), model, depth + 1)
      if !inner.get("known", false) { return inner }
      def source = big.bigint(inner.get("value", 0))
      if kind == "int_to_bv" { return {"known": true, "value": _wide_wrap(source, bits)} }
      if kind == "bvredand" || kind == "bvredor" {
         def source_bits = int(expression.get("value", dict()).get("bits", 0))
         def all_ones = big.bigint_eq(source, _wide_mask(source_bits))
         def any_one = !big.bigint_eq(source, big.bigint_from_int(0))
         return {"known": true, "value": (kind == "bvredand" ? all_ones : any_one) ? 1 : 0}
      }
      if kind == "not" { return {"known": true, "value": big.bigint_sub(mask, source)} }
      if kind == "neg" { return {"known": true, "value": _wide_wrap(big.bigint_neg(source), bits)} }
      if kind == "extract" {
         def low = int(expression.get("low", 0))
         def extracted = big.bigint_rshift(source, low)
         return {"known": true, "value": _wide_wrap(extracted, bits)}
      }
      if kind == "sign_extend" {
         def source_bits = int(expression.get("value", dict()).get("bits", 0))
         return {"known": true, "value": _wide_wrap(_wide_signed(source, source_bits), bits)}
      }
      return {"known": true, "value": _wide_wrap(source, bits)}
   }
   def left_result = _expr_eval(expression.get("left", dict()), model, depth + 1)
   def right_result = _expr_eval(expression.get("right", dict()), model, depth + 1)
   if !left_result.get("known", false) || !right_result.get("known", false) {
      return {"known": false}
   }
   def a = big.bigint(left_result.get("value", 0))
   def b = big.bigint(right_result.get("value", 0))
   def cmp = big.bigint_cmp(a, b)
   if kind == "concat" {
      def right_bits = int(expression.get("right", dict()).get("bits", 0))
      return {"known": true, "value": _wide_wrap(big.bigint_or(big.bigint_lshift(a, right_bits), b), bits)}
   }
   if kind == "eq" || kind == "bvcomp" { return {"known": true, "value": big.bigint_eq(a, b) ? 1 : 0} }
   if kind == "ne" { return {"known": true, "value": big.bigint_neq(a, b) ? 1 : 0} }
   if kind == "ult" { return {"known": true, "value": cmp < 0 ? 1 : 0} }
   if kind == "ule" { return {"known": true, "value": cmp <= 0 ? 1 : 0} }
   if kind == "ugt" { return {"known": true, "value": cmp > 0 ? 1 : 0} }
   if kind == "uge" { return {"known": true, "value": cmp >= 0 ? 1 : 0} }
   def operand_bits = int(expression.get("left", dict()).get("bits", bits))
   def signed_cmp = big.bigint_cmp(_wide_signed(a, operand_bits), _wide_signed(b, operand_bits))
   if kind == "slt" { return {"known": true, "value": signed_cmp < 0 ? 1 : 0} }
   if kind == "sle" { return {"known": true, "value": signed_cmp <= 0 ? 1 : 0} }
   if kind == "sgt" { return {"known": true, "value": signed_cmp > 0 ? 1 : 0} }
   if kind == "sge" { return {"known": true, "value": signed_cmp >= 0 ? 1 : 0} }
   mut value = big.bigint_from_int(0)
   if kind == "add" { value = big.bigint_add(a, b) }
   elif kind == "sub" { value = big.bigint_sub(a, b) }
   elif kind == "mul" { value = big.bigint_mul(a, b) }
   elif kind == "and" { value = big.bigint_and(a, b) }
   elif kind == "or" { value = big.bigint_or(a, b) }
   elif kind == "xor" { value = big.bigint_xor(a, b) }
   elif kind == "shl" || kind == "lshr" || kind == "ashr" || kind == "rol" || kind == "ror" {
      def shift = big.bigint_cmp(b, big.bigint_from_int(bits)) >= 0 ? bits : big.bigint_to_int(b)
      if kind == "shl" {
         value = shift >= bits ? big.bigint_from_int(0) : big.bigint_lshift(a, shift)
      } elif kind == "lshr" {
         value = shift >= bits ? big.bigint_from_int(0) : big.bigint_rshift(a, shift)
      } elif kind == "ashr" {
         def signed = _wide_signed(a, operand_bits)
         if shift >= operand_bits {
            value = big.bigint_lt(signed, big.bigint_from_int(0)) ? mask : big.bigint_from_int(0)
         } else {
            if big.bigint_lt(signed, big.bigint_from_int(0)) {
               def round = big.bigint_sub(big.bigint_lshift(big.bigint_from_int(1), shift), big.bigint_from_int(1))
               value = big.bigint_neg(big.bigint_rshift(big.bigint_add(big.bigint_abs(signed), round), shift))
            } else { value = big.bigint_rshift(signed, shift) }
         }
      } else {
         def amount = big.bigint_to_int(big.bigint_mod(b, big.bigint_from_int(bits)))
         if amount == 0 { value = a }
         elif kind == "rol" {
            def high = big.bigint_lshift(a, amount)
            def low = big.bigint_rshift(a, bits - amount)
            value = big.bigint_or(high, low)
         } else {
            def low = big.bigint_rshift(a, amount)
            def high = big.bigint_lshift(a, bits - amount)
            value = big.bigint_or(low, high)
         }
      }
   } elif kind == "udiv" {
      value = big.bigint_eq(b, big.bigint_from_int(0)) ? mask : big.bigint_div(a, b)
   } elif kind == "urem" {
      value = big.bigint_eq(b, big.bigint_from_int(0)) ? a : big.bigint_mod(a, b)
   } elif kind == "sdiv" {
      def sa = _wide_signed(a, operand_bits)
      def sb = _wide_signed(b, operand_bits)
      value = big.bigint_eq(sb, big.bigint_from_int(0)) ?
      (big.bigint_lt(sa, big.bigint_from_int(0)) ? big.bigint_from_int(1) : mask) :
      big.bigint_div(sa, sb)
   } elif kind == "srem" {
      def sa = _wide_signed(a, operand_bits)
      def sb = _wide_signed(b, operand_bits)
      value = big.bigint_eq(sb, big.bigint_from_int(0)) ? sa :
      big.bigint_mod(big.bigint_abs(sa), big.bigint_abs(sb))
      if big.bigint_lt(sa, big.bigint_from_int(0)) && !big.bigint_eq(value, big.bigint_from_int(0)) {
         value = big.bigint_neg(value)
      }
   } elif kind == "smod" {
      def sa = _wide_signed(a,operand_bits)
      def sb = _wide_signed(b,operand_bits)
      if big.bigint_eq(sb,big.bigint_from_int(0)) { value = sa }
      else {
         def remainder = big.bigint_mod(big.bigint_abs(sa),big.bigint_abs(sb))
         if big.bigint_eq(remainder,big.bigint_from_int(0)) { value = remainder }
         else {
            def same_sign = (big.bigint_cmp(sa,big.bigint_from_int(0)) < 0) ==
            (big.bigint_cmp(sb,big.bigint_from_int(0)) < 0)
            def magnitude = same_sign ? remainder : big.bigint_sub(big.bigint_abs(sb),remainder)
            value = big.bigint_cmp(sb,big.bigint_from_int(0)) < 0 ?
            big.bigint_neg(magnitude) : magnitude
         }
      }
   } else { return {"known": false, "error": "unsupported_expression_operator"} }
   {"known": true, "value": _wide_wrap(value, bits)}
}

fn _expr_eval_integer(dict expression, dict model, int depth=0) dict {
   if depth > 256 { return {"known": false, "error": "expression_depth_limit"} }
   def kind = to_str(expression.get("kind", ""))
   if kind == "ite" {
      def condition = _expr_eval(expression.get("condition", dict()), model, depth + 1)
      if !condition.get("known", false) { return condition }
      def branch = int(condition.get("value", 0)) != 0 ? "when_true" : "when_false"
      return _expr_eval_integer(expression.get(branch, dict()), model, depth + 1)
   }
   if kind == "int_const" {
      return {"known": true, "value": nt.Z(expression.get("value", 0))}
   }
   if kind == "int_var" {
      def name = to_str(expression.get("name", ""))
      return model.contains(name) ?
      {"known": true, "value": nt.Z(model.get(name, 0))} : {"known": false}
   }
   if kind == "bv_to_uint" || kind == "bv_to_sint" {
      def inner = _expr_eval(expression.get("value", dict()), model, depth + 1)
      if !inner.get("known", false) { return inner }
      def value = nt.Z(inner.get("value", 0))
      if kind == "bv_to_sint" {
         value = _wide_signed(value, int(expression.get("value", dict()).get("bits", 0)))
      }
      return {"known": true, "value": value}
   }
   def left_expr = expression.get("left", dict())
   def right_expr = expression.get("right", dict())
   def left = _expr_eval_integer(left_expr, model, depth + 1)
   def right = _expr_eval_integer(right_expr, model, depth + 1)
   if !left.get("known", false) || !right.get("known", false) {
      return {"known": false}
   }
   def a = nt.Z(left.get("value", 0))
   def b = nt.Z(right.get("value", 0))
   if kind == "eq" { return {"known": true, "value": big.bigint_eq(a, b) ? 1 : 0} }
   if kind == "ne" { return {"known": true, "value": big.bigint_neq(a, b) ? 1 : 0} }
   if kind == "int_le" { return {"known": true, "value": big.bigint_cmp(a, b) <= 0 ? 1 : 0} }
   if kind == "int_lt" { return {"known": true, "value": big.bigint_cmp(a, b) < 0 ? 1 : 0} }
   if kind == "int_ge" { return {"known": true, "value": big.bigint_cmp(a, b) >= 0 ? 1 : 0} }
   if kind == "int_gt" { return {"known": true, "value": big.bigint_cmp(a, b) > 0 ? 1 : 0} }
   if kind == "int_add" { return {"known": true, "value": big.bigint_add(a, b)} }
   if kind == "int_sub" { return {"known": true, "value": big.bigint_sub(a, b)} }
   if kind == "int_mul" { return {"known": true, "value": big.bigint_mul(a, b)} }
   if kind == "int_div" {
      if big.bigint_eq(b, big.bigint_from_int(0)) {
         return {"known": true, "value": big.bigint_from_int(0)}
      }
      def remainder = _expr_eval_integer(expr_int_mod(expr_int_const(a), expr_int_const(b)), dict())
      if !remainder.get("known", false) { return remainder }
      def numerator = big.bigint_sub(a, nt.Z(remainder.get("value", 0)))
      return {"known": true, "value": big.bigint_div(numerator, b)}
   }
   if kind == "int_mod" {
      if big.bigint_eq(b, big.bigint_from_int(0)) {
         return {"known": true, "value": a}
      }
      def modulus = big.bigint_abs(b)
      def remainder = nt.mod(a, modulus)
      def result = big.bigint_lt(b, big.bigint_from_int(0)) &&
      !big.bigint_eq(remainder, big.bigint_from_int(0)) ?
      big.bigint_sub(remainder, modulus) : remainder
      return {"known": true, "value": result}
   }
   {"known": false, "error": "unsupported_integer_operator"}
}

fn _expr_eval(dict expression, dict model, int depth=0) dict {
   if depth > 256 { return {"known": false, "error": "expression_depth_limit"} }
   def kind = to_str(expression.get("kind", ""))
   if kind == "bool_const" {
      return {"known":true,"value":expression.get("value",false)?1:0}
   }
   if kind == "bool_not" {
      def inner=_expr_eval(expression.get("value",dict()),model,depth+1)
      if inner.contains("error") { return inner }
      if inner.get("known",false) {
         return {"known":true,"value":int(inner.get("value",0))==0?1:0}
      }
      return inner
   }
   if kind == "bool_and" || kind == "bool_or" || kind == "bool_xor" ||
   kind == "bool_implies" || kind == "bool_iff" {
      def left=_expr_eval(expression.get("left",dict()),model,depth+1)
      if left.contains("error") { return left }
      def left_known=left.get("known",false)
      def left_true=left_known&&int(left.get("value",0))!=0
      if kind=="bool_and"&&left_known&&!left_true { return {"known":true,"value":0} }
      if kind=="bool_or"&&left_known&&left_true { return {"known":true,"value":1} }
      if kind=="bool_implies"&&left_known&&!left_true { return {"known":true,"value":1} }
      def right=_expr_eval(expression.get("right",dict()),model,depth+1)
      if right.contains("error") { return right }
      def right_known=right.get("known",false)
      def right_true=right_known&&int(right.get("value",0))!=0
      if kind=="bool_and"&&right_known&&!right_true { return {"known":true,"value":0} }
      if kind=="bool_or"&&right_known&&right_true { return {"known":true,"value":1} }
      if kind=="bool_implies"&&right_known&&right_true { return {"known":true,"value":1} }
      if !left_known||!right_known { return {"known":false} }
      if kind=="bool_and" { return {"known":true,"value":left_true&&right_true?1:0} }
      if kind=="bool_or" { return {"known":true,"value":left_true||right_true?1:0} }
      if kind=="bool_xor" { return {"known":true,"value":left_true!=right_true?1:0} }
      if kind=="bool_implies" { return {"known":true,"value":!left_true||right_true?1:0} }
      return {"known":true,"value":left_true==right_true?1:0}
   }
   def left_sort = to_str(expression.get("left", dict()).get("sort", ""))
   if to_str(expression.get("sort", "")) == "int" || kind == "int_const" ||
   kind == "int_var" || kind == "int_le" || kind == "int_lt" ||
   kind == "int_ge" || kind == "int_gt" ||
   ((kind == "eq" || kind == "ne") && left_sort == "int") {
      return _expr_eval_integer(expression, model, depth)
   }
   def bits = int(expression.get("bits", 0))
   if bits > 62 { return _expr_eval_wide(expression, model, depth) }
   if expression.contains("value") &&
   int(expression.get("value", dict()).get("bits", 0)) > 62 {
      return _expr_eval_wide(expression, model, depth)
   }
   if expression.contains("left") && expression.contains("right") &&
   (int(expression.get("left", dict()).get("bits", 0)) > 62 || int(expression.get("right", dict()).get("bits", 0)) > 62) {
      return _expr_eval_wide(expression, model, depth)
   }
   if bits <= 0 { return {"known": false, "error": "unsupported_expression_width"} }
   def mask = (1 << bits) - 1
   if kind == "const" { return {"known": true, "value": int(expression.get("value", 0)) & mask} }
   if kind == "var" {
      def name = to_str(expression.get("name", ""))
      return model.contains(name) ? {"known": true, "value": int(model.get(name, 0)) & mask} : {"known": false}
   }
   if kind == "ite" {
      def condition = _expr_eval(expression.get("condition", dict()), model, depth + 1)
      if !condition.get("known", false) { return condition }
      def branch = int(condition.get("value", 0)) != 0 ? "when_true" : "when_false"
      return _expr_eval(expression.get(branch, dict()), model, depth + 1)
   }
   mut int value = 0
   if kind == "not" {
      def inner = _expr_eval(expression.get("value", dict()), model, depth + 1)
      if !inner.get("known", false) { return inner }
      value = (~int(inner.get("value", 0))) & mask
      return {"known": true, "value": value}
   }
   if kind == "neg" {
      def inner = _expr_eval(expression.get("value", dict()), model, depth + 1)
      if !inner.get("known", false) { return inner }
      value = (-int(inner.get("value", 0))) & mask
      return {"known": true, "value": value}
   }
   if kind == "extract" {
      def inner = _expr_eval(expression.get("value", dict()), model, depth + 1)
      if !inner.get("known", false) { return inner }
      value = (int(inner.get("value", 0)) >> int(expression.get("low", 0))) & mask
      return {"known": true, "value": value}
   }
   if kind == "zero_extend" || kind == "sign_extend" || kind == "bvredand" ||
   kind == "bvredor" || kind == "int_to_bv" {
      def inner = _expr_eval(expression.get("value", dict()), model, depth + 1)
      if !inner.get("known", false) { return inner }
      if kind == "int_to_bv" {
         return {"known": true, "value": big.bigint_to_int(_wide_wrap(inner.get("value", 0), bits))}
      }
      value = int(inner.get("value", 0))
      if kind == "bvredand" || kind == "bvredor" {
         def inner_bits = int(expression.get("value", dict()).get("bits", 0))
         def inner_mask = (1 << inner_bits) - 1
         return {"known": true, "value": (kind == "bvredand" ? value == inner_mask : value != 0) ? 1 : 0}
      }
      if kind == "sign_extend" {
         def inner_bits = int(expression.get("value", dict()).get("bits", 0))
         def sign_mask = 1 << (inner_bits - 1)
         if (value & sign_mask) != 0 { value = value | (mask & (~((1 << inner_bits) - 1))) }
      }
      return {"known": true, "value": value & mask}
   }
   def left = _expr_eval(expression.get("left", dict()), model, depth + 1)
   if left.contains("error") { return left }
   def right = _expr_eval(expression.get("right", dict()), model, depth + 1)
   if right.contains("error") { return right }
   if !left.get("known", false) || !right.get("known", false) { return {"known": false} }
   def a = int(left.get("value", 0))
   def b = int(right.get("value", 0))
   if kind == "concat" {
      def right_bits = int(expression.get("right", dict()).get("bits", 0))
      value = (a << right_bits) | b
      return {"known": true, "value": value & mask}
   }
   if kind == "eq" || kind == "bvcomp" { return {"known": true, "value": a == b ? 1 : 0} }
   if kind == "ne" { return {"known": true, "value": a != b ? 1 : 0} }
   if kind == "ult" { return {"known": true, "value": a < b ? 1 : 0} }
   if kind == "ule" { return {"known": true, "value": a <= b ? 1 : 0} }
   if kind == "ugt" { return {"known": true, "value": a > b ? 1 : 0} }
   if kind == "uge" { return {"known": true, "value": a >= b ? 1 : 0} }
   def operand_bits = int(expression.get("left", dict()).get("bits", bits))
   if kind == "slt" { return {"known": true, "value": _signed_value(a, operand_bits) < _signed_value(b, operand_bits) ? 1 : 0} }
   if kind == "sle" { return {"known": true, "value": _signed_value(a, operand_bits) <= _signed_value(b, operand_bits) ? 1 : 0} }
   if kind == "sgt" { return {"known": true, "value": _signed_value(a, operand_bits) > _signed_value(b, operand_bits) ? 1 : 0} }
   if kind == "sge" { return {"known": true, "value": _signed_value(a, operand_bits) >= _signed_value(b, operand_bits) ? 1 : 0} }
   if kind == "add" { value = (a + b) & mask }
   elif kind == "sub" { value = (a - b) & mask }
   elif kind == "mul" { value = _mul_mod(a, b, mask) }
   elif kind == "xor" { value = (a ^ b) & mask }
   elif kind == "and" { value = (a & b) & mask }
   elif kind == "or" { value = (a | b) & mask }
   elif kind == "shl" { value = b >= bits ? 0 : (a << b) & mask }
   elif kind == "lshr" { value = b >= bits ? 0 : (a >> b) & mask }
   elif kind == "ashr" { value = _signed_arshift(a, bits, b, mask) }
   elif kind == "rol" {
      def shift = b % bits
      value = shift == 0 ? a : ((a << shift) | (a >> (bits - shift))) & mask
   }
   elif kind == "ror" {
      def shift = b % bits
      value = shift == 0 ? a : ((a >> shift) | (a << (bits - shift))) & mask
   }
   elif kind == "udiv" { value = b == 0 ? mask : a / b }
   elif kind == "urem" { value = b == 0 ? a : a % b }
   elif kind == "sdiv" { value = _signed_div_mod(a, b, bits, mask) }
   elif kind == "srem" { value = _signed_rem_mod(a, b, bits, mask) }
   elif kind == "smod" { value = _signed_mod(a,b,bits,mask) }
   else { return {"known": false, "error": "unsupported_expression_operator"} }
   {"known": true, "value": value & mask}
}

fn _smt_tokenize(str script) dict {
   "Tokenize SMT-LIB text with an inlined delimiter scan for speed."
   mut list<str> tokens = []
   mut int i = 0
   def n = script.len
   while i < n {
      def c = load8(script,i)
      if c == 32 || c == 10 || c == 9 || c == 13 {
         i += 1
      } elif c == 59 {
         while i < n && load8(script,i) != 10 { i += 1 }
      } elif c == 40 {
         tokens = tokens.append("(")
         i += 1
      } elif c == 41 {
         tokens = tokens.append(")")
         i += 1
      } elif c == 34 {
         def start = i
         i += 1
         mut bool closed = false
         while i < n && !closed {
            if load8(script,i) == 34 {
               if i + 1 < n && load8(script,i + 1) == 34 { i += 2 }
               else { i += 1 closed = true }
            } else { i += 1 }
         }
         if !closed { return {"ok":false,"reason":"unterminated_string_literal"} }
         tokens = tokens.append(str._substr(script,start,i))
      } elif c == 124 {
         def start = i + 1
         i += 1
         while i < n && load8(script,i) != 124 { i += 1 }
         if i >= n { return {"ok":false,"reason":"unterminated_quoted_symbol"} }
         tokens = tokens.append(str._substr(script,start,i))
         i += 1
      } else {
         def start = i
         i += 1
         while i < n {
            def d = load8(script,i)
            if d == 32 || d == 10 || d == 9 || d == 13 ||
            d == 40 || d == 41 || d == 59 { break }
            i += 1
         }
         tokens = tokens.append(str._substr(script,start,i))
      }
   }
   {"ok":true,"tokens":tokens}
}

fn _smt_parse_node(list<str> tokens, int cursor, int depth=0) dict {
   if depth > 128 { return {"ok":false,"reason":"smt_expression_depth_limit"} }
   if cursor < 0 || cursor >= tokens.len { return {"ok":false,"reason":"unexpected_end_of_script"} }
   def token = tokens[cursor]
   if token == ")" { return {"ok":false,"reason":"unexpected_close_paren"} }
   if token != "(" { return {"ok":true,"node":token,"next":cursor + 1} }
   mut list<any> items = []
   mut int at = cursor + 1
   while at < tokens.len && tokens[at] != ")" {
      def parsed = _smt_parse_node(tokens, at, depth + 1)
      if !parsed.get("ok",false) { return parsed }
      items = items.append(parsed.get("node",nil))
      at = int(parsed.get("next",at))
   }
   if at >= tokens.len { return {"ok":false,"reason":"unterminated_expression"} }
   {"ok":true,"node":items,"next":at + 1}
}

fn _smt_decimal(str token) dict {
   if token.len == 0 { return {"ok":false} }
   mut int i = 0
   mut bool negative = false
   if load8(token, 0) == 45 { negative = true i = 1 }
   elif load8(token, 0) == 43 { i = 1 }
   if i >= token.len { return {"ok":false} }
   mut bigint value = big.bigint_from_int(0)
   while i < token.len {
      def c = load8(token, i)
      if c < 48 || c > 57 { return {"ok":false} }
      value = big.bigint_add(big.bigint_mul(value, big.bigint_from_int(10)),
         big.bigint_from_int(c - 48))
      i += 1
   }
   {"ok":true,"value":negative?big.bigint_neg(value):value}
}

fn _smt_compile_sort(any sort, str name) dict {
   if is_str(sort) {
      if sort == "Bool" { return expr_bool_var(name) }
      if sort == "Int" { return expr_int_var(name) }
      return expr_unsupported("unsupported_sort_" + sort)
   }
   if is_list(sort) && sort.len == 3 && sort[0] == "_" && sort[1] == "BitVec" {
      def parsed = _smt_decimal(to_str(sort[2]))
      if !parsed.get("ok",false) { return expr_unsupported("invalid_bitvector_width") }
      def bits = big.bigint_to_int(parsed.get("value",0))
      return expr_bv_var(name, bits)
   }
   expr_unsupported("unsupported_sort")
}

fn _smt_sort_matches(any sort, dict expression) bool {
   if is_str(sort) {
      def expected = to_str(sort)
      return expected == "Bool" ? to_str(expression.get("sort","")) == "bool" :
      (expected == "Int" ? to_str(expression.get("sort","")) == "int" : false)
   }
   if is_list(sort) && sort.len == 3 && sort[0] == "_" && sort[1] == "BitVec" {
      def width = _smt_decimal(to_str(sort[2]))
      return width.get("ok",false) && to_str(expression.get("sort","bv")) == "bv" &&
      int(expression.get("bits",0)) == big.bigint_to_int(width.get("value",0))
   }
   false
}

fn _smt_apply_binary(str op, dict left, dict right) dict {
   if op == "=" { return expr_eq(left,right) }
   if op == "distinct" { return expr_ne(left,right) }
   if op == "bvadd" { return expr_add(left,right) }
   if op == "bvsub" { return expr_sub(left,right) }
   if op == "bvmul" { return expr_mul(left,right) }
   if op == "bvand" { return expr_and(left,right) }
   if op == "bvnand" { return expr_not(expr_and(left,right)) }
   if op == "bvor" { return expr_or(left,right) }
   if op == "bvnor" { return expr_not(expr_or(left,right)) }
   if op == "bvxor" { return expr_xor(left,right) }
   if op == "bvxnor" { return expr_not(expr_xor(left,right)) }
   if op == "bvshl" { return expr_shl(left,right) }
   if op == "bvlshr" { return expr_lshr(left,right) }
   if op == "bvashr" { return expr_ashr(left,right) }
   if op == "bvudiv" { return expr_udiv(left,right) }
   if op == "bvurem" { return expr_urem(left,right) }
   if op == "bvsdiv" { return expr_sdiv(left,right) }
   if op == "bvsrem" { return expr_srem(left,right) }
   if op == "bvsmod" { return expr_smod(left,right) }
   if op == "bvcomp" { return expr_bvcomp(left,right) }
   if op == "bvult" { return expr_ult(left,right) }
   if op == "bvule" { return expr_ule(left,right) }
   if op == "bvugt" { return expr_ugt(left,right) }
   if op == "bvuge" { return expr_uge(left,right) }
   if op == "bvslt" { return expr_slt(left,right) }
   if op == "bvsle" { return expr_sle(left,right) }
   if op == "bvsgt" { return expr_sgt(left,right) }
   if op == "bvsge" { return expr_sge(left,right) }
   if op == "and" { return expr_bool_and(left,right) }
   if op == "or" { return expr_bool_or(left,right) }
   if op == "xor" { return expr_bool_xor(left,right) }
   if op == "=>" { return expr_bool_implies(left,right) }
   if op == "iff" { return expr_bool_iff(left,right) }
   if op == "+" { return expr_int_add(left,right) }
   if op == "-" { return expr_int_sub(left,right) }
   if op == "*" { return expr_int_mul(left,right) }
   if op == "div" { return expr_int_div(left,right) }
   if op == "mod" { return expr_int_mod(left,right) }
   if op == "<=" { return expr_int_le(left,right) }
   if op == "<" { return expr_int_lt(left,right) }
   if op == ">=" { return expr_int_ge(left,right) }
   if op == ">" { return expr_int_gt(left,right) }
   expr_unsupported("unsupported_operator_" + op)
}

fn _smt_compile_atom(str token, dict declarations) dict {
   if token.len > 0 && load8(token,0) == 34 {
      return expr_unsupported("string_literals_unsupported")
   }
   if token == "true" { return expr_bool_const(true) }
   if token == "false" { return expr_bool_const(false) }
   if declarations.contains(token) { return declarations.get(token,dict()) }
   if str.startswith(token,"#x") {
      return expr_bv_hex((token.len - 2) * 4, str._substr(token,2,token.len))
   }
   if str.startswith(token,"#b") {
      def digits = str._substr(token,2,token.len)
      mut bigint value = big.bigint_from_int(0)
      mut int i = 0
      while i < digits.len {
         def bit = load8(digits,i)
         if bit != 48 && bit != 49 { return expr_unsupported("invalid_binary_constant") }
         value = big.bigint_add(big.bigint_lshift(value,1),big.bigint_from_int(bit - 48))
         i += 1
      }
      return expr_bv_const(digits.len,value)
   }
   def decimal = _smt_decimal(token)
   if decimal.get("ok",false) { return expr_int_const(decimal.get("value",0)) }
   expr_unsupported("undeclared_symbol_" + token)
}

fn _smt_compile(any node, dict declarations, int depth=0) dict {
   if depth > 128 { return expr_unsupported("smt_term_depth_limit") }
   if is_str(node) { return _smt_compile_atom(to_str(node),declarations) }
   if !is_list(node) || node.len == 0 { return expr_unsupported("invalid_smt_term") }
   if node[0] == "_" && node.len == 3 && str.startswith(to_str(node[1]),"bv") {
      def number = _smt_decimal(str._substr(to_str(node[1]),2,to_str(node[1]).len))
      def width = _smt_decimal(to_str(node[2]))
      if !number.get("ok",false) || !width.get("ok",false) {
         return expr_unsupported("invalid_bitvector_literal")
      }
      return expr_bv_const(big.bigint_to_int(width.get("value",0)),number.get("value",0))
   }
   def op_node = node[0]
   if is_list(op_node) {
      if !is_list(op_node) || op_node.len < 2 { return expr_unsupported("invalid_indexed_operator") }
      def indexed_op = to_str(op_node[1])
      if (indexed_op == "int_to_bv" || indexed_op == "int2bv") &&
      op_node.len == 3 && node.len == 2 {
         def width = _smt_decimal(to_str(op_node[2]))
         if !width.get("ok", false) { return expr_unsupported("invalid_int_to_bv_width") }
         return expr_int_to_bv(big.bigint_to_int(width.get("value", 0)),
            _smt_compile(node[1], declarations, depth + 1))
      }
      if indexed_op == "extract" && op_node.len == 4 && node.len == 2 {
         def value = _smt_compile(node[1],declarations,depth+1)
         def high = _smt_decimal(to_str(op_node[2]))
         def low = _smt_decimal(to_str(op_node[3]))
         if !high.get("ok",false)||!low.get("ok",false) { return expr_unsupported("invalid_extract_range") }
         return expr_extract(value,big.bigint_to_int(high.get("value",0)),big.bigint_to_int(low.get("value",0)))
      }
      if (indexed_op == "zero_extend" || indexed_op == "sign_extend") && op_node.len == 3 && node.len == 2 {
         def value = _smt_compile(node[1],declarations,depth+1)
         def extra = _smt_decimal(to_str(op_node[2]))
         if !extra.get("ok",false) { return expr_unsupported("invalid_extension_width") }
         def amount = big.bigint_to_int(extra.get("value",0))
         return indexed_op == "zero_extend" ? expr_zero_extend(value,amount) : expr_sign_extend(value,amount)
      }
      if (indexed_op == "rotate_left" || indexed_op == "rotate_right") &&
      op_node.len == 3 && node.len == 2 {
         def value = _smt_compile(node[1],declarations,depth+1)
         if value.get("kind","") == "error" { return value }
         def amount = _smt_decimal(to_str(op_node[2]))
         if !amount.get("ok",false) { return expr_unsupported("invalid_rotation_amount") }
         def bits = int(value.get("bits",0))
         def shift = big.bigint_to_int(amount.get("value",0))
         if bits <= 0 || shift < 0 {
            return expr_unsupported("rotation_amount_out_of_range")
         }
         ;; SMT-LIB indexed rotations reduce the amount modulo the bit width.
         def shift_expr = expr_bv_const(bits,shift % bits)
         return indexed_op == "rotate_left" ? expr_rol(value,shift_expr) : expr_ror(value,shift_expr)
      }
      if indexed_op == "repeat" && op_node.len == 3 && node.len == 2 {
         def value = _smt_compile(node[1],declarations,depth+1)
         def count_value = _smt_decimal(to_str(op_node[2]))
         if !count_value.get("ok",false) { return expr_unsupported("invalid_repeat_count") }
         def count = big.bigint_to_int(count_value.get("value",0))
         def bits = int(value.get("bits",0))
         if count <= 0 || bits <= 0 || count > 4096 / bits {
            return expr_unsupported("repeat_width_out_of_range")
         }
         mut any out = value
         mut int i = 1
         while i < count {
            out = expr_concat(out,value)
            i += 1
         }
         return out
      }
      return expr_unsupported("unsupported_indexed_operator_" + indexed_op)
   }
   def op = to_str(op_node)
   if op == "let" {
      if node.len != 3 || !is_list(node[1]) { return expr_unsupported("invalid_let_form") }
      mut list<dict> bindings = []
      mut int i = 0
      while i < node[1].len {
         def binding = node[1][i]
         if !is_list(binding) || binding.len != 2 || !is_str(binding[0]) {
            return expr_unsupported("invalid_let_binding")
         }
         bindings = bindings.append({"name":to_str(binding[0]),
               "value":_smt_compile(binding[1],declarations,depth+1)})
         i += 1
      }
      mut dict local = declarations
      i = 0
      while i < bindings.len {
         def value = bindings[i].get("value",dict())
         if value.get("kind","") == "error" { return value }
         local = local.set(to_str(bindings[i].get("name","")),value)
         i += 1
      }
      return _smt_compile(node[2],local,depth+1)
   }
   if op == "ubv_to_int" || op == "bv2nat" || op == "sbv_to_int" {
      if node.len != 2 { return expr_unsupported("invalid_unary_arity_" + op) }
      def value = _smt_compile(node[1], declarations, depth + 1)
      return op == "sbv_to_int" ? expr_bv_to_sint(value) : expr_bv_to_uint(value)
   }
   if op == "not" || op == "bvnot" || op == "bvneg" || op == "bvredand" ||
   op == "bvredor" || op == "-" {
      if node.len != 2 { return expr_unsupported("invalid_unary_arity_" + op) }
      def value = _smt_compile(node[1],declarations,depth+1)
      if op == "not" { return expr_bool_not(value) }
      if op == "bvnot" { return expr_not(value) }
      if op == "bvneg" { return expr_neg(value) }
      if op == "bvredand" { return expr_bvredand(value) }
      if op == "bvredor" { return expr_bvredor(value) }
      if to_str(value.get("sort","")) == "int" { return expr_int_neg(value) }
      return expr_neg(value)
   }
   if op == "ite" {
      if node.len != 4 { return expr_unsupported("invalid_ite_arity") }
      return expr_ite(_smt_compile(node[1],declarations,depth+1),
         _smt_compile(node[2],declarations,depth+1),_smt_compile(node[3],declarations,depth+1))
   }
   if op == "concat" {
      if node.len < 3 { return expr_unsupported("invalid_concat_arity") }
      mut any out = _smt_compile(node[1],declarations,depth+1)
      mut int i = 2
      while i < node.len {
         out = expr_concat(out,_smt_compile(node[i],declarations,depth+1))
         i += 1
      }
      return out
   }
   if op == "and" || op == "or" {
      if node.len == 1 { return expr_bool_const(op == "and") }
      mut any out = _smt_compile(node[1],declarations,depth+1)
      mut int i = 2
      while i < node.len {
         out = _smt_apply_binary(op,out,_smt_compile(node[i],declarations,depth+1))
         i += 1
      }
      return out
   }
   if op == "=" || op == "distinct" {
      if node.len < 3 { return expr_unsupported("invalid_arity_" + op) }
      mut list<dict> terms = []
      mut int i = 1
      while i < node.len {
         terms = terms.append(_smt_compile(node[i],declarations,depth+1))
         i += 1
      }
      mut any out = nil
      i = 0
      while i < terms.len {
         mut int j = i + 1
         while j < terms.len {
            def comparison = _smt_apply_binary(op,terms[i],terms[j])
            out = out == nil ? comparison : expr_bool_and(out,comparison)
            j += 1
         }
         i += 1
      }
      return out
   }
   if op == "bvadd" || op == "bvsub" || op == "bvmul" || op == "bvand" || op == "bvor" ||
   op == "bvxor" || op == "+" || op == "-" || op == "*" || op == "xor" {
      if node.len == 2 && op == "-" { return _smt_compile(node[1],declarations,depth+1) }
      if node.len < 3 { return expr_unsupported("invalid_arity_" + op) }
      mut any out = _smt_compile(node[1],declarations,depth+1)
      mut int i = 2
      while i < node.len {
         out = _smt_apply_binary(op,out,_smt_compile(node[i],declarations,depth+1))
         i += 1
      }
      return out
   }
   if node.len != 3 { return expr_unsupported("unsupported_arity_" + op) }
   _smt_apply_binary(op,_smt_compile(node[1],declarations,depth+1),
      _smt_compile(node[2],declarations,depth+1))
}

fn _smt_render_node(any node,int depth=0) str {
   if depth>128 { return "..." }
   if is_list(node) {
      mut str out="("
      mut int i=0
      while i<node.len {
         if i>0 { out=out+" " }
         out=out+_smt_render_node(node[i],depth+1)
         i+=1
      }
      return out+")"
   }
   return to_str(node)
}

fn _smt_format_value(dict expression,any value) str {
   def sort=to_str(expression.get("sort","bv"))
   if sort=="bool" {
      def text=to_str(value)
      return text=="true"?"true":(text=="false"?"false":(int(value)!=0?"true":"false"))
   }
   def bits=int(expression.get("bits",0))
   if sort=="bv"&&bits>0&&bits<=4096 {
      def raw=nt.Z(value)
      mut str digits=""
      mut int i=bits-1
      while i>=0 {
         def bit=big.bigint_and(big.bigint_rshift(raw,i),big.bigint_from_int(1))
         digits=digits+(big.bigint_eq(bit,big.bigint_from_int(0))?"0":"1")
         i-=1
      }
      return "#b"+digits
   }
   to_str(value)
}

fn _smt_string_value(str token) str {
   "Decode an SMT-LIB string token, including doubled-quote escapes."
   mut out = str.Builder(max(0,token.len))
   mut int i = 1
   def limit = token.len - 1
   while i < limit {
      def c = load8(token,i)
      if c == 34 && i + 1 < limit && load8(token,i + 1) == 34 {
         out = str.builder_append(out,str.chr(34))
         i += 2
      } else {
         out = str.builder_append(out,str.chr(c))
         i += 1
      }
   }
   def text = str.builder_to_str(out)
   str.builder_free(out)
   text
}

fn _smt_model_string(dict declarations,dict model) str {
   mut str out="(model"
   def names=declarations.keys()
   mut int i=0
   while i<names.len {
      def name=to_str(names[i])
      def expression=declarations.get(name,dict())
      def sort=to_str(expression.get("sort","bv"))
      if model.contains(name) && (sort=="bool"||sort=="bv"||sort=="int") {
         mut str sort_text="Int"
         if sort=="bool" { sort_text="Bool" }
         elif sort=="bv" {
            sort_text="(_ BitVec "+to_str(int(expression.get("bits",0)))+")"
         }
         out=out+"\n  (define-fun "+name+" () "+sort_text+" "+
            _smt_format_value(expression,model.get(name,0))+")"
      }
      i+=1
   }
   return out+"\n)"
}

fn parse_smtlib(str script, dict initial_declarations=dict()) dict {
   def tokenized = _smt_tokenize(script)
   if !tokenized.get("ok",false) { return tokenized }
   def tokens = tokenized.get("tokens",[])
   mut int cursor = 0
   mut dict declarations = initial_declarations
   mut list<dict> expressions = []
   mut list<dict> actions = []
   mut list<dict> scope_stack = []
   mut int command_count = 0
   while cursor < tokens.len {
      def parsed = _smt_parse_node(tokens,cursor)
      if !parsed.get("ok",false) { return parsed }
      def command = parsed.get("node",nil)
      cursor = int(parsed.get("next",cursor))
      if !is_list(command) || command.len == 0 || !is_str(command[0]) {
         return {"ok":false,"reason":"invalid_smt_command"}
      }
      def name = to_str(command[0])
      if name == "declare-const" && command.len == 3 {
         def symbol = to_str(command[1])
         if declarations.contains(symbol) { return {"ok":false,"reason":"duplicate_symbol_" + symbol} }
         def variable = _smt_compile_sort(command[2],symbol)
         if variable.get("kind","") == "error" { return {"ok":false,"reason":variable.get("reason","")} }
         declarations = declarations.set(symbol,variable)
         actions=actions.append({"op":"declare","name":symbol,"expr":variable})
      } elif name == "declare-fun" && command.len == 4 && is_list(command[2]) && command[2].len == 0 {
         def symbol = to_str(command[1])
         if declarations.contains(symbol) { return {"ok":false,"reason":"duplicate_symbol_" + symbol} }
         def variable = _smt_compile_sort(command[3],symbol)
         if variable.get("kind","") == "error" { return {"ok":false,"reason":variable.get("reason","")} }
         declarations = declarations.set(symbol,variable)
         actions=actions.append({"op":"declare","name":symbol,"expr":variable})
      } elif name == "define-fun" && command.len == 5 && is_list(command[2]) && command[2].len == 0 {
         def symbol = to_str(command[1])
         if declarations.contains(symbol) { return {"ok":false,"reason":"duplicate_symbol_" + symbol} }
         def value = _smt_compile(command[4],declarations)
         if value.get("kind","") == "error" { return {"ok":false,"reason":value.get("reason","")} }
         if !_smt_sort_matches(command[3],value) { return {"ok":false,"reason":"defined_sort_mismatch_" + symbol} }
         declarations = declarations.set(symbol,value)
         actions=actions.append({"op":"declare","name":symbol,"expr":value})
      } elif name == "assert" && command.len == 2 {
         def expression = _smt_compile(command[1],declarations)
         if expression.get("kind","") == "error" {
            return {"ok":false,"reason":expression.get("reason","invalid_assertion")}
         }
         if to_str(expression.get("sort", "")) != "bool" {
            return {"ok":false,"reason":"asserted_expression_must_be_boolean"}
         }
         expressions = expressions.append(expression)
         actions = actions.append({"op":"assert","expr":expression,
            "node":command[1]})
      } elif (name == "push" || name == "pop") && command.len <= 2 {
         mut int levels = 1
         if command.len == 2 {
            def parsed_levels = _smt_decimal(to_str(command[1]))
            if !parsed_levels.get("ok",false) { return {"ok":false,"reason":"invalid_scope_count"} }
            levels = big.bigint_to_int(parsed_levels.get("value",0))
         }
         if levels < 0 || levels > 1024 { return {"ok":false,"reason":"invalid_scope_count"} }
         if name == "push" {
            mut int i = 0
            while i < levels {
               scope_stack = scope_stack.append({
                     "expressions":expressions.len,
                     "declarations":dict_clone(declarations)})
               i += 1
            }
            actions = actions.append({"op":"push","levels":levels})
         } else {
            if levels > scope_stack.len {
               return {"ok":false,"reason":"scope_underflow"}
            }
            if levels > 0 {
               def keep = scope_stack.len - levels
               def snapshot = scope_stack[keep]
               def expr_count = int(snapshot.get("expressions",0))
               declarations = snapshot.get("declarations",dict())
               mut list<dict> scopes_left = []
               mut int i = 0
               while i < keep {
                  scopes_left = scopes_left.append(scope_stack[i])
                  i += 1
               }
               mut list<dict> expressions_left = []
               i = 0
               while i < expr_count {
                  expressions_left = expressions_left.append(expressions[i])
                  i += 1
               }
               scope_stack = scopes_left
               expressions = expressions_left
            }
            actions = actions.append({"op":"pop","levels":levels})
         }
      } elif name == "check-sat-assuming" && command.len == 2 && is_list(command[1]) {
         mut list<dict> assumptions = []
         mut int i = 0
         while i < command[1].len {
            def expression = _smt_compile(command[1][i],declarations)
            if expression.get("kind","") == "error" ||
            to_str(expression.get("sort","")) != "bool" {
               return {"ok":false,"reason":"invalid_check_assumption"}
            }
            assumptions = assumptions.append(expression)
            i += 1
         }
         actions = actions.append({"op":"assumptions","exprs":assumptions})
      } elif name == "check-sat" && command.len == 1 {
         actions = actions.append({"op":"assumptions","exprs":[]})
      } elif name == "get-value" && command.len == 2 && is_list(command[1]) {
         mut list<dict> terms = []
         mut list<str> rendered = []
         mut int i = 0
         while i < command[1].len {
            def expression = _smt_compile(command[1][i],declarations)
            if expression.get("kind","") == "error" {
               return {"ok":false,"reason":expression.get("reason","invalid_get_value_term")}
            }
            terms = terms.append(expression)
            rendered = rendered.append(_smt_render_node(command[1][i]))
            i += 1
         }
         actions = actions.append({"op":"get_value","exprs":terms,"terms":rendered})
      } elif name == "get-model" && command.len == 1 {
         actions = actions.append({"op":"get_model"})
      } elif name == "get-assertions" && command.len == 1 {
         actions = actions.append({"op":"get_assertions"})
      } elif name == "echo" && command.len == 2 && is_str(command[1]) &&
      command[1].len >= 2 && load8(command[1],0) == 34 &&
      load8(command[1],command[1].len - 1) == 34 {
         actions = actions.append({"op":"echo",
            "text":_smt_string_value(to_str(command[1]))})
      } elif name == "reset-assertions" && command.len == 1 {
         expressions = []
         scope_stack = []
         actions = actions.append({"op":"reset_assertions"})
      } elif name == "reset" && command.len == 1 {
         declarations = dict()
         expressions = []
         scope_stack = []
         actions = actions.append({"op":"reset"})
      } elif name == "set-logic" || name == "set-option" || name == "set-info" ||
      name == "exit" {
         0
      } else { return {"ok":false,"reason":"unsupported_smt_command_" + name} }
      command_count += 1
   }
   {"ok":true,"declarations":declarations,"expressions":expressions,
      "actions":actions,"commands":command_count}
}

fn native_solver_from_string(dict solver, str script) dict {
   def parsed = parse_smtlib(script,solver.get("declarations",dict()))
   if !parsed.get("ok",false) { return solver.set("error",parsed.get("reason","smt_parse_failed")) }
   mut dict out = solver.set("assumptions",[])
   def actions = parsed.get("actions",[])
   mut int i = 0
   while i < actions.len {
      def action = actions[i]
      def op = to_str(action.get("op",""))
      if op == "declare" {
         def symbol=to_str(action.get("name",""))
         def expression=action.get("expr",dict())
         out=_expr_register_vars(out,expression)
         if out.contains("error") { return out }
         mut dict declarations=out.get("declarations",dict())
         declarations=declarations.set(symbol,expression)
         out=_native_invalidate_query(out.set("declarations",declarations))
      } elif op == "push" {
         mut int level=0
         while level<int(action.get("levels",1)) {
            out=solver_scope_push(out)
            level+=1
         }
      }
      elif op == "pop" { out = solver_scope_pop(out,int(action.get("levels",1))) }
      elif op == "assert" { out = solver_assert_expr(out,action.get("expr",dict())) }
      elif op == "assumptions" {
         out=_native_invalidate_query(out.set("assumptions",action.get("exprs",[])))
      }
      elif op == "reset_assertions" {
         out=_native_invalidate_query(out.set("constraints",{"n":0}).
            set("assumptions",[]).set("scopes",[]))
      } elif op == "reset" {
         out=_native_invalidate_query(out.set("constraints",{"n":0}).
            set("assumptions",[]).set("scopes",[]).
            set("declarations",dict()).set("vars",dict()).
            set("int_vars",dict()).set("bool_vars",dict()))
      }
      if out.contains("error") { return out }
      i += 1
   }
   out
}

fn expr_eval(dict expression, dict model) dict {
   _expr_eval(expression, model)
}

fn _expressions_hold(dict constraints, int n, dict model, bool partial=false) bool {
   mut i = 0
   while i < n {
      def c = constraints.get("c" + to_str(i), dict())
      if c.get("kind", "") == "expr" {
         def result = _expr_eval(c.get("expr", dict()), model)
         if result.get("known", false) && int(result.get("value", 0)) == 0 { return false }
         if result.contains("error") { return false }
         if !partial && !result.get("known", false) { return false }
      }
      i += 1
   }
   true
}

fn _satisfies(dict constraints, int n, str name, int value, int bits) bool {
   def mask = (1 << bits) - 1
   mut i = 0
   while i < n {
      def c = constraints.get("c" + to_str(i), dict())
      if c.get("name", "") == name {
         def kind = c.get("kind", "")
         def a = int(c.get("a", 0))
         def b = int(c.get("b", 0))
         if kind == "eq" && value != (a & mask) { return false }
         if kind == "ne" && value == (a & mask) { return false }
         if kind == "range" && (value < min(a, b) || value > max(a, b)) { return false }
         if kind == "add_eq" && ((value + a) & mask) != (b & mask) { return false }
         if kind == "sub_eq" && ((value - a) & mask) != (b & mask) { return false }
         if kind == "xor_eq" && ((value ^ a) & mask) != (b & mask) { return false }
         if kind == "rol_eq" {
            mut shift = a % bits
            if shift < 0 { shift += bits }
            def rotated = shift == 0 ? value : ((value << shift) | (value >> (bits - shift))) & mask
            if rotated != (b & mask) { return false }
         }
         if kind == "ror_eq" {
            mut shift = a % bits
            if shift < 0 { shift += bits }
            def rotated = shift == 0 ? value : ((value >> shift) | (value << (bits - shift))) & mask
            if rotated != (b & mask) { return false }
         }
         if kind == "and_eq" && (value & a & mask) != (b & mask) { return false }
         if kind == "or_eq" && ((value | a) & mask) != (b & mask) { return false }
         if kind == "not_eq" && ((~value) & mask) != (b & mask) { return false }
      }
      i += 1
   }
   true
}

fn _expand_known_bits(int ordinal, int bits, int known_mask, int known_value) int {
   mut value = known_value
   mut source = ordinal
   mut bit = 0
   while bit < bits {
      def bit_mask = 1 << bit
      if (known_mask & bit_mask) == 0 {
         if (source & 1) != 0 { value = value | bit_mask }
         source = source >> 1
      }
      bit += 1
   }
   value
}

fn _masked_count_leq(int bound, int bits, int known_mask, int known_value) int {
   if bound < 0 { return 0 }
   def full_mask=(1<<bits)-1
   if bound>=full_mask {
      mut free_bits=0
      mut i=0
      while i<bits { if (known_mask&(1<<i))==0 { free_bits+=1 } i+=1 }
      return 1<<free_bits
   }
   mut count=0
   mut bit=bits-1
   while bit>=0 {
      def bit_mask=1<<bit
      def target_bit=(bound&bit_mask)!=0
      def forced=(known_mask&bit_mask)!=0
      if forced {
         def value_bit=(known_value&bit_mask)!=0
         if value_bit&&!target_bit { return count }
         if !value_bit&&target_bit {
            mut free_lower=0
            mut lower=0
            while lower<bit { if (known_mask&(1<<lower))==0 { free_lower+=1 } lower+=1 }
            return count+(1<<free_lower)
         }
      } elif target_bit {
         mut free_lower=0
         mut lower=0
         while lower<bit { if (known_mask&(1<<lower))==0 { free_lower+=1 } lower+=1 }
         count+=1<<free_lower
      }
      bit-=1
   }
   count+1
}

fn _masked_count(int low,int high,int bits,int known_mask,int known_value) int {
   if low>high||bits<=0||bits>62 { return 0 }
   _masked_count_leq(high,bits,known_mask,known_value)-
   _masked_count_leq(low-1,bits,known_mask,known_value)
}

fn _masked_next_at_least(int target,int bits,int known_mask,int known_value) int {
   if bits<=0||bits>62||target<0 { return -1 }
   def word_mask=(1<<bits)-1
   if target>word_mask { return -1 }
   def value=known_value&known_mask&word_mask
   if (target&known_mask)==value { return target }
   mut bit=0
   while bit<bits {
      def bit_mask=1<<bit
      if (target&bit_mask)==0 {
         def allowed_one=(known_mask&bit_mask)==0||(value&bit_mask)!=0
         def through_bit=(1<<(bit+1))-1
         def above_mask=word_mask&(~through_bit)
         if allowed_one&&(((target^value)&known_mask&above_mask)==0) {
            def lower_mask=(1<<bit)-1
            return (target&above_mask)|bit_mask|(value&lower_mask)
         }
      }
      bit+=1
   }
   -1
}

fn _domain(dict constraints, int n, str name, int bits) dict {
   if bits <= 0 || bits > 62 { return {"empty": true, "reason": "unsupported_variable_width"} }
   def modulus = 1 << bits
   def mask = modulus - 1
   mut low = 0
   mut high = mask
   mut fixed = false
   mut fixed_value = 0
   mut impossible = false
   mut known_mask = 0
   mut known_value = 0
   mut excluded_values = []
   mut i = 0
   while i < n {
      def c = constraints.get("c" + to_str(i), dict())
      if c.get("name", "") == name {
         def kind = c.get("kind", "")
         def a = int(c.get("a", 0))
         def b = int(c.get("b", 0))
         if kind == "eq" {
            def value = a % modulus
            if value < 0 { value += modulus }
            if fixed && fixed_value != value { impossible = true }
            fixed = true
            fixed_value = value
         } elif kind == "ne" {
            excluded_values = excluded_values.append(a & mask)
         } elif kind == "add_eq" {
            def raw = (b - a) % modulus
            def value = raw < 0 ? raw + modulus : raw
            if fixed && fixed_value != value { impossible = true }
            fixed = true
            fixed_value = value
         } elif kind == "sub_eq" {
            def raw = (b + a) % modulus
            def value = raw < 0 ? raw + modulus : raw
            if fixed && fixed_value != value { impossible = true }
            fixed = true
            fixed_value = value
         } elif kind == "xor_eq" {
            def value = (a ^ b) & mask
            if fixed && fixed_value != value { impossible = true }
            fixed = true
            fixed_value = value
         } elif kind == "rol_eq" {
            def width = bits
            mut shift = a % width
            if shift < 0 { shift += width }
            def value = shift == 0 ? (b & mask) : (((b & mask) >> shift) | ((b & mask) << (width - shift))) & mask
            if fixed && fixed_value != value { impossible = true }
            fixed = true
            fixed_value = value
         } elif kind == "ror_eq" {
            def width = bits
            mut shift = a % width
            if shift < 0 { shift += width }
            def value = shift == 0 ? (b & mask) : (((b & mask) << shift) | ((b & mask) >> (width - shift))) & mask
            if fixed && fixed_value != value { impossible = true }
            fixed = true
            fixed_value = value
         } elif kind == "not_eq" {
            def value = (~b) & mask
            if fixed && fixed_value != value { impossible = true }
            fixed = true
            fixed_value = value
         } elif kind == "and_eq" {
            def and_mask = a & mask
            def result = b & mask
            if (result & (~and_mask)) != 0 { impossible = true }
            if ((known_value ^ result) & known_mask & and_mask) != 0 { impossible = true }
            known_value = (known_value & (~and_mask)) | result
            known_mask = known_mask | and_mask
         } elif kind == "or_eq" {
            def or_mask = a & mask
            def result = b & mask
            if (or_mask & (~result)) != 0 { impossible = true }
            def input_mask = (~or_mask) & mask
            def input_value = result & input_mask
            if ((known_value ^ input_value) & known_mask & input_mask) != 0 { impossible = true }
            known_value = (known_value & (~input_mask)) | input_value
            known_mask = known_mask | input_mask
         } elif kind == "range" {
            low = max(low, max(0, min(a, b)))
            high = min(high, min(mask, max(a, b)))
         }
      }
      i += 1
   }
   if fixed {
      mut excluded_i = 0
      while excluded_i < excluded_values.len {
         if fixed_value == int(excluded_values[excluded_i]) { impossible = true }
         excluded_i += 1
      }
   }
   if fixed && ((fixed_value & known_mask) != (known_value & known_mask)) { impossible = true }
   if impossible || low > high || (fixed && (fixed_value < low || fixed_value > high)) {
      return {"empty": true, "reason": "conflicting_constraints"}
   }
   if fixed {
      return {"empty": false, "fixed": true, "value": fixed_value, "low": fixed_value,
         "high": fixed_value, "count": 1, "bits": bits, "known_mask": mask, "known_value": fixed_value}
   }
   if (low & known_mask) != (known_value & known_mask) && low == high {
      return {"empty": true, "reason": "conflicting_constraints"}
   }
   def count = _masked_count(low, high, bits, known_mask, known_value & known_mask)
   if count == 0 { return {"empty": true, "reason": "conflicting_constraints"} }
   if count==1 {
      def only=_masked_next_at_least(low,bits,known_mask,known_value)
      if only<low||only>high { return {"empty":true,"reason":"conflicting_constraints"} }
      return {"empty":false,"fixed":true,"value":only,"low":only,"high":only,"bits":bits,
         "known_mask":known_mask,"known_value":known_value&known_mask,"count":1}
   }
   {"empty": false, "fixed": false, "value": 0, "low": low, "high": high, "bits": bits,
      "known_mask": known_mask, "known_value": known_value & known_mask, "count": count}
}

fn _global_satisfies(dict constraints, int n, dict vars, dict model) bool {
   if !_expressions_hold(constraints, n, model) { return false }
   mut i = 0
   while i < n {
      def c = constraints.get("c" + to_str(i), dict())
      def kind = c.get("kind", "")
      if kind == "sum8" {
         mut total = 0
         mut j = 0
         while j < int(c.get("a", 0)) {
            total += int(model.get(c.get("name", "") + to_str(j), 0))
            j += 1
         }
         mut target = int(c.get("b", 0)) % 256
         if target < 0 { target += 256 }
         if total % 256 != target { return false }
      } elif kind == "xor_reduce8" {
         mut total = 0
         mut j = 0
         while j < int(c.get("a", 0)) {
            total = total ^ int(model.get(c.get("name", "") + to_str(j), 0))
            j += 1
         }
         if (total & 255) != (int(c.get("b", 0)) & 255) { return false }
      } elif kind == "var_eq" || kind == "var_add_eq" || kind == "var_sub_eq" ||
      kind == "var_mul_eq" || kind == "var_xor_eq" || kind == "var_rol_eq" || kind == "var_ror_eq" || kind == "var_shl_eq" ||
      kind == "var_lshr_eq" || kind == "var_ashr_eq" || kind == "var_udiv_eq" || kind == "var_urem_eq" ||
      kind == "var_sdiv_eq" || kind == "var_srem_eq" ||
      kind == "var_and_eq" || kind == "var_or_eq" ||
      kind == "var_ne" ||
      kind == "var_ult" || kind == "var_ule" || kind == "var_ugt" || kind == "var_uge" ||
      kind == "var_slt" || kind == "var_sle" || kind == "var_sgt" || kind == "var_sge" {
         def left_name = c.get("name", "")
         def right_name = c.get("other", "")
         def left = int(model.get(left_name, -1))
         def right = int(model.get(right_name, -1))
         def bits = int(vars.get(left_name, 0))
         def mask = bits > 0 && bits <= 62 ? ((1 << bits) - 1) : 0
         if kind == "var_eq" && left != right { return false }
         if kind == "var_ne" && left == right { return false }
         if kind == "var_add_eq" && ((left + right) & mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_sub_eq" && ((left - right) & mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_mul_eq" && _mul_mod(left, right, mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_xor_eq" && ((left ^ right) & mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_rol_eq" {
            def shift = right % bits
            def rotated = shift == 0 ? left & mask : ((left << shift) | (left >> (bits - shift))) & mask
            if rotated != (int(c.get("b", 0)) & mask) { return false }
         }
         if kind == "var_ror_eq" {
            def shift = right % bits
            def rotated = shift == 0 ? left & mask : ((left >> shift) | (left << (bits - shift))) & mask
            if rotated != (int(c.get("b", 0)) & mask) { return false }
         }
         if kind == "var_shl_eq" && (right >= bits ? 0 : (left << right) & mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_lshr_eq" && (right >= bits ? 0 : left >> right) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_ashr_eq" && _signed_arshift(left, bits, right, mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_udiv_eq" && (right == 0 ? mask : left / right) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_urem_eq" && (right == 0 ? left : left % right) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_sdiv_eq" && _signed_div_mod(left, right, bits, mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_srem_eq" && _signed_rem_mod(left, right, bits, mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_and_eq" && ((left & right) & mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_or_eq" && ((left | right) & mask) != (int(c.get("b", 0)) & mask) { return false }
         if kind == "var_ult" && !(left < right) { return false }
         if kind == "var_ule" && !(left <= right) { return false }
         if kind == "var_ugt" && !(left > right) { return false }
         if kind == "var_uge" && !(left >= right) { return false }
         def signed_left = _signed_value(left, bits)
         def signed_right = _signed_value(right, bits)
         if kind == "var_slt" && !(signed_left < signed_right) { return false }
         if kind == "var_sle" && !(signed_left <= signed_right) { return false }
         if kind == "var_sgt" && !(signed_left > signed_right) { return false }
         if kind == "var_sge" && !(signed_left >= signed_right) { return false }
      }
      i += 1
   }
   true
}

fn _partial_binary_possible(str kind, dict vars, dict domains, dict c) bool {
   def left_name = to_str(c.get("name", ""))
   def right_name = to_str(c.get("other", ""))
   def left = domains.get(left_name, dict())
   def right = domains.get(right_name, dict())
   def left_low = int(left.get("low", 0))
   def left_high = int(left.get("high", -1))
   def right_low = int(right.get("low", 0))
   def right_high = int(right.get("high", -1))
   if left_high < left_low || right_high < right_low { return false }
   def bits = int(vars.get(left_name, 0))
   if bits <= 0 || bits > 62 { return true }
   def modulus = 1 << bits
   if kind == "var_ne" {
      return left_low != left_high || right_low != right_high || left_low != right_low
   }
   if kind == "var_add_eq" {
      def low = left_low + right_low
      def high = left_high + right_high
      mut target = int(c.get("b", 0)) % modulus
      if target < 0 { target += modulus }
      mut low_residue = low % modulus
      if low_residue < 0 { low_residue += modulus }
      def first = low + ((target - low_residue + modulus) % modulus)
      return first <= high
   }
   if kind == "var_sub_eq" {
      def low = left_low - right_high
      def high = left_high - right_low
      mut target = int(c.get("b", 0)) % modulus
      if target < 0 { target += modulus }
      mut low_residue = low % modulus
      if low_residue < 0 { low_residue += modulus }
      def first = low + ((target - low_residue + modulus) % modulus)
      return first <= high
   }
   if kind == "var_ult" { return left_low < right_high }
   if kind == "var_ule" { return left_low <= right_high }
   if kind == "var_ugt" { return left_high > right_low }
   if kind == "var_uge" { return left_high >= right_low }
   if kind == "var_slt" || kind == "var_sle" || kind == "var_sgt" || kind == "var_sge" {
      def sign = modulus >> 1
      def signed_left_low = left_low < sign && left_high >= sign ? -sign :
      (left_low >= sign ? left_low - modulus : left_low)
      def signed_left_high = left_low < sign && left_high >= sign ? sign - 1 :
      (left_low >= sign ? left_high - modulus : left_high)
      def signed_right_low = right_low < sign && right_high >= sign ? -sign :
      (right_low >= sign ? right_low - modulus : right_low)
      def signed_right_high = right_low < sign && right_high >= sign ? sign - 1 :
      (right_low >= sign ? right_high - modulus : right_high)
      if kind == "var_slt" { return signed_left_low < signed_right_high }
      if kind == "var_sle" { return signed_left_low <= signed_right_high }
      if kind == "var_sgt" { return signed_left_high > signed_right_low }
      return signed_left_high >= signed_right_low
   }
   true
}

fn _partial_global_possible(dict vars, dict constraints, int n, dict domains, dict model) bool {
   "Conservatively prune partial assignments without rejecting any satisfiable branch."
   if !_expressions_hold(constraints, n, model, true) { return false }
   mut i = 0
   while i < n {
      def c = constraints.get("c" + to_str(i), dict())
      def kind = to_str(c.get("kind", ""))
      if kind == "sum8" {
         def prefix = to_str(c.get("name", ""))
         def count = int(c.get("a", 0))
         mut low_sum = 0
         mut high_sum = 0
         mut j = 0
         while j < count {
            def name = prefix + to_str(j)
            if model.contains(name) {
               def value = int(model.get(name, 0))
               low_sum += value
               high_sum += value
            } else {
               def domain = domains.get(name, dict())
               low_sum += int(domain.get("low", 0))
               high_sum += int(domain.get("high", -1))
            }
            j += 1
         }
         mut target = int(c.get("b", 0)) % 256
         if target < 0 { target += 256 }
         def residue = low_sum % 256
         if residue < 0 { residue += 256 }
         def first = low_sum + ((target - residue + 256) % 256)
         if first > high_sum { return false }
      } elif kind == "xor_reduce8" {
         def prefix = to_str(c.get("name", ""))
         def count = int(c.get("a", 0))
         mut known_xor = 0
         mut free_mask = 0
         mut j = 0
         while j < count {
            def name = prefix + to_str(j)
            if model.contains(name) {
               known_xor = known_xor ^ (int(model.get(name, 0)) & 255)
            } else {
               def domain = domains.get(name, dict())
               def mask = int(domain.get("known_mask", 0)) & 255
               known_xor = known_xor ^ (int(domain.get("known_value", 0)) & mask)
               free_mask = free_mask | ((~mask) & 255)
            }
            j += 1
         }
         def target = int(c.get("b", 0)) & 255
         if ((known_xor ^ target) & ((~free_mask) & 255)) != 0 { return false }
      } elif kind == "var_add_eq" || kind == "var_sub_eq" || kind == "var_ult" || kind == "var_ule" ||
      kind == "var_ugt" || kind == "var_uge" || kind == "var_slt" || kind == "var_sle" ||
      kind == "var_sgt" || kind == "var_sge" || kind == "var_ne" ||
      kind == "var_rol_eq" || kind == "var_ror_eq" {
         def possible = _partial_binary_possible(kind, vars, domains, c)
         if !possible { return false }
      }
      i += 1
   }
   true
}

fn _search(list names, int index, dict vars, dict domains, dict constraints, int n, dict model, dict state) dict {
   if state.get("found", false) || state.get("exhausted", false) { return state }
   if !_partial_global_possible(vars, constraints, n, domains, model) { return state }
   if index >= names.len {
      def visited = int(state.get("visited", 0)) + 1
      state = state.set("visited", visited)
      if visited > int(state.get("max_assignments", 1)) { return state.set("exhausted", true) }
      if !_global_satisfies(constraints, n, vars, model) { return state.set("visited", visited) }
      state = state.set("found", true)
      return state.set("model", model)
   }
   def name = names[index]
   def domain = domains.get(name, dict())
   if domain.get("empty", true) { return state.set("exhausted", true) }
   def bits = int(vars.get(name, 0))
   def bits_mask = int(domain.get("known_mask", 0))
   mut out = state
   mut value=_masked_next_at_least(int(domain.get("low",0)),bits,bits_mask,
      int(domain.get("known_value",0)))
   def high=int(domain.get("high",-1))
   while value>=0&&value<=high&&!out.get("found",false)&&!out.get("exhausted",false) {
      def nodes = int(out.get("nodes", 0)) + 1
      out = out.set("nodes", nodes)
      if nodes > int(out.get("max_assignments", 1)) { return out.set("exhausted", true) }
      if _satisfies(constraints,n,name,value,bits) {
         out=_search(names,index+1,vars,domains,constraints,n,model.set(name,value),out)
      }
      value=_masked_next_at_least(value+1,bits,bits_mask,int(domain.get("known_value",0)))
   }
   out
}

fn _search_order(list<str> names, dict domains) list<str> {
   "Order variables by ascending domain size, preserving input order for ties."
   mut list<str> ordered = []
   mut used = dict()
   mut i = 0
   while i < names.len {
      mut best_index = -1
      mut best_count = 0x7fffffffffffffff
      mut j = 0
      while j < names.len {
         def name = names[j]
         if !used.contains(name) {
            def count = int(domains.get(name, dict()).get("count", 0))
            if best_index < 0 || count < best_count {
               best_index = j
               best_count = count
            }
         }
         j += 1
      }
      if best_index >= 0 {
         def selected = names[best_index]
         ordered = ordered.append(selected)
         used = used.set(selected, true)
      }
      i += 1
   }
   ordered
}

fn _narrow(dict domains, str name, int low, int high) dict {
   def old = domains.get(name, dict())
   def next_low = max(int(old.get("low", 0)), low)
   def next_high = min(int(old.get("high", -1)), high)
   if next_low > next_high { return domains.set("_unsat", true) }
   def bits = int(old.get("bits", 0))
   def known_mask = int(old.get("known_mask", 0))
   def known_value = int(old.get("known_value", 0))
   def count = _masked_count(next_low, next_high, bits, known_mask, known_value)
   if count == 0 { return domains.set("_unsat", true) }
   if count==1 {
      def only=_masked_next_at_least(next_low,bits,known_mask,known_value)
      return domains.set(name,old.set("low",only).set("high",only).set("fixed",true)
         .set("value",only).set("count",1))
   }
   def next = old.set("low", next_low).set("high", next_high)
   .set("fixed", false).set("value", 0)
   .set("count", count)
   domains.set(name, next)
}

fn _narrow_bits(dict domains, str name, int mask, int value) dict {
   def old = domains.get(name, dict())
   def bits = int(old.get("bits", 0))
   def word_mask = (1 << bits) - 1
   def requested_mask = mask & word_mask
   def requested_value = value & requested_mask
   def old_mask = int(old.get("known_mask", 0))
   def old_value = int(old.get("known_value", 0))
   if ((old_value ^ requested_value) & old_mask & requested_mask) != 0 {
      return domains.set("_unsat", true)
   }
   def merged_mask = old_mask | requested_mask
   def merged_value = ((old_value & (~requested_mask)) | requested_value) & merged_mask
   def low = int(old.get("low", 0))
   def high = int(old.get("high", -1))
   def count = _masked_count(low, high, bits, merged_mask, merged_value)
   if count == 0 { return domains.set("_unsat", true) }
   if count==1 {
      def only=_masked_next_at_least(low,bits,merged_mask,merged_value)
      return domains.set(name,old.set("low",only).set("high",only)
         .set("known_mask",merged_mask).set("known_value",merged_value)
         .set("count",1).set("fixed",true).set("value",only))
   }
   def next = old.set("known_mask", merged_mask).set("known_value", merged_value)
   .set("count", count).set("fixed", false).set("value",0)
   domains.set(name, next)
}

fn _expr_require_value(dict domains, dict expression, int target, int depth=0) dict {
   if depth > 128 { return domains.set("_unsat", true) }
   def kind = to_str(expression.get("kind", ""))
   def bits = int(expression.get("bits", 0))
   if bits > 62 {
      def known = _expr_eval(expression, dict())
      if known.get("known", false) && !known.contains("error") {
         def modulus = big.bigint_lshift(big.bigint_from_int(1), bits)
         def actual = nt.mod(nt.Z(known.get("value", 0)), modulus)
         def wanted = nt.mod(nt.Z(target), modulus)
         return big.bigint_eq(actual, wanted) ? domains : domains.set("_unsat", true)
      }
      return domains.set("_unsat", true)
   }
   if bits <= 0 { return domains.set("_unsat", true) }
   def mask = (1 << bits) - 1
   def wanted = target & mask
   if kind == "ite" {
      def condition_expr = expression.get("condition", dict())
      def condition = _expr_eval(condition_expr, dict())
      if condition.get("known", false) {
         def branch = int(condition.get("value", 0)) != 0 ? "when_true" : "when_false"
         return _expr_require_value(domains, expression.get(branch, dict()), wanted, depth + 1)
      }
      def yes = _expr_eval(expression.get("when_true", dict()), dict())
      def no = _expr_eval(expression.get("when_false", dict()), dict())
      if !yes.get("known", false) || !no.get("known", false) { return domains }
      def yes_matches = (int(yes.get("value", 0)) & mask) == wanted
      def no_matches = (int(no.get("value", 0)) & mask) == wanted
      if !yes_matches && !no_matches { return domains.set("_unsat", true) }
      if yes_matches && no_matches { return domains }
      return _expr_require_value(domains, condition_expr, yes_matches ? 1 : 0, depth + 1)
   }
   if kind == "var" { return _narrow(domains, to_str(expression.get("name", "")), wanted, wanted) }
   if kind == "const" {
      return int(expression.get("value", 0)) == wanted ? domains : domains.set("_unsat", true)
   }
   if kind == "not" { return _expr_require_value(domains, expression.get("value", dict()), (~wanted) & mask, depth + 1) }
   if kind == "extract" {
      def inner = expression.get("value", dict())
      if to_str(inner.get("kind", "")) == "var" {
         def low = int(expression.get("low", 0))
         return _narrow_bits(domains, to_str(inner.get("name", "")), mask << low, wanted << low)
      }
      return domains
   }
   if kind == "zero_extend" || kind == "sign_extend" {
      def inner = expression.get("value", dict())
      def inner_bits = int(inner.get("bits", 0))
      def inner_mask = (1 << inner_bits) - 1
      def high_mask = mask & (~inner_mask)
      def sign_mask = 1 << (inner_bits - 1)
      if kind == "zero_extend" {
         if (wanted & high_mask) != 0 { return domains.set("_unsat", true) }
      } else {
         def sign = (wanted & sign_mask) != 0
         if (wanted & high_mask) != (sign ? high_mask : 0) { return domains.set("_unsat", true) }
      }
      return _expr_require_value(domains, inner, wanted & inner_mask, depth + 1)
   }
   if kind == "concat" {
      def left = expression.get("left", dict())
      def right = expression.get("right", dict())
      def right_bits = int(right.get("bits", 0))
      def right_mask = (1 << right_bits) - 1
      mut out = _expr_require_value(domains, left, wanted >> right_bits, depth + 1)
      if out.get("_unsat", false) { return out }
      return _expr_require_value(out, right, wanted & right_mask, depth + 1)
   }
   def left = expression.get("left", dict())
   def right = expression.get("right", dict())
   def left_kind = to_str(left.get("kind", ""))
   def right_kind = to_str(right.get("kind", ""))
   def left_const = left_kind == "const"
   def right_const = right_kind == "const"
   def left_value = int(left.get("value", 0)) & mask
   def right_value = int(right.get("value", 0)) & mask
   if kind == "add" {
      if left_const { return _expr_require_value(domains, right, (wanted - left_value) & mask, depth + 1) }
      if right_const { return _expr_require_value(domains, left, (wanted - right_value) & mask, depth + 1) }
   } elif kind == "sub" {
      if left_const { return _expr_require_value(domains, right, (left_value - wanted) & mask, depth + 1) }
      if right_const { return _expr_require_value(domains, left, (wanted + right_value) & mask, depth + 1) }
   } elif kind == "xor" {
      if left_const { return _expr_require_value(domains, right, (wanted ^ left_value) & mask, depth + 1) }
      if right_const { return _expr_require_value(domains, left, (wanted ^ right_value) & mask, depth + 1) }
   } elif kind == "mul" {
      if left_const || right_const {
         def factor = left_const ? left_value : right_value
         def operand = left_const ? right : left
         if factor == 0 { return wanted == 0 ? domains : domains.set("_unsat", true) }
         mut shift = 0
         while shift < bits && (factor & (1 << shift)) == 0 { shift += 1 }
         def low_mask = (1 << shift) - 1
         if (wanted & low_mask) != 0 { return domains.set("_unsat", true) }
         def reduced_bits = bits - shift
         def reduced_mask = (1 << reduced_bits) - 1
         def inverse = _odd_inverse_mod2(factor >> shift, reduced_bits)
         def reduced_value = _mul_mod(wanted >> shift, inverse, reduced_mask)
         if to_str(operand.get("kind", "")) == "var" {
            return _narrow_bits(domains, to_str(operand.get("name", "")), reduced_mask, reduced_value)
         }
      }
   } elif kind == "and" && (left_const || right_const) {
      def constant = left_const ? left_value : right_value
      def operand = left_const ? right : left
      if (wanted & (~constant)) != 0 { return domains.set("_unsat", true) }
      if to_str(operand.get("kind", "")) == "var" {
         return _narrow_bits(domains, to_str(operand.get("name", "")), constant, wanted)
      }
   } elif kind == "or" && (left_const || right_const) {
      def constant = left_const ? left_value : right_value
      def operand = left_const ? right : left
      if (constant & (~wanted)) != 0 { return domains.set("_unsat", true) }
      if to_str(operand.get("kind", "")) == "var" {
         return _narrow_bits(domains, to_str(operand.get("name", "")), (~constant) & mask, wanted)
      }
   } elif (kind == "shl" || kind == "lshr" || kind == "ashr") && right_const {
      def shift = right_value
      if kind == "shl" {
         if shift >= bits { return wanted == 0 ? domains : domains.set("_unsat", true) }
         def retained = bits - shift
         def retained_mask = (1 << retained) - 1
         if (wanted & ((1 << shift) - 1)) != 0 { return domains.set("_unsat", true) }
         if to_str(left.get("kind", "")) == "var" {
            return _narrow_bits(domains, to_str(left.get("name", "")), retained_mask, wanted >> shift)
         }
      } elif kind == "lshr" {
         if shift >= bits { return wanted == 0 ? domains : domains.set("_unsat", true) }
         def retained = bits - shift
         def retained_mask = (1 << retained) - 1
         if (wanted & (~retained_mask)) != 0 { return domains.set("_unsat", true) }
         if to_str(left.get("kind", "")) == "var" {
            return _narrow_bits(domains, to_str(left.get("name", "")), retained_mask << shift, wanted << shift)
         }
      } else {
         def sign_mask = 1 << (bits - 1)
         if shift >= bits {
            if wanted != 0 && wanted != mask { return domains.set("_unsat", true) }
            if to_str(left.get("kind", "")) == "var" {
               return _narrow_bits(domains, to_str(left.get("name", "")), sign_mask, wanted == 0 ? 0 : sign_mask)
            }
         } else {
            def retained = bits - shift
            def retained_mask = (1 << retained) - 1
            def sign = (wanted & (1 << (retained - 1))) != 0
            def high_mask = mask & (~retained_mask)
            if (wanted & high_mask) != (sign ? high_mask : 0) { return domains.set("_unsat", true) }
            if to_str(left.get("kind", "")) == "var" {
               return _narrow_bits(domains, to_str(left.get("name", "")), retained_mask << shift, wanted << shift)
            }
         }
      }
   }
   domains
}

fn _expr_propagate_equal(dict domains, dict expression) dict {
   if to_str(expression.get("kind", "")) != "eq" { return domains }
   def left = expression.get("left", dict())
   def right = expression.get("right", dict())
   if to_str(right.get("kind", "")) == "const" {
      return _expr_require_value(domains, left, int(right.get("value", 0)))
   }
   if to_str(left.get("kind", "")) == "const" {
      return _expr_require_value(domains, right, int(left.get("value", 0)))
   }
   if to_str(left.get("kind", "")) == "var" && to_str(right.get("kind", "")) == "var" {
      def left_name = to_str(left.get("name", ""))
      def right_name = to_str(right.get("name", ""))
      def left_domain = domains.get(left_name, dict())
      def right_domain = domains.get(right_name, dict())
      def low = max(int(left_domain.get("low", 0)), int(right_domain.get("low", 0)))
      def high = min(int(left_domain.get("high", -1)), int(right_domain.get("high", -1)))
      mut out = _narrow(domains, left_name, low, high)
      out = _narrow(out, right_name, low, high)
      out = _narrow_bits(out, left_name, int(right_domain.get("known_mask", 0)), int(right_domain.get("known_value", 0)))
      _narrow_bits(out, right_name, int(left_domain.get("known_mask", 0)), int(left_domain.get("known_value", 0)))
   } else { domains }
}

fn _expr_propagate_true(dict domains, dict expression) dict {
   def kind = to_str(expression.get("kind", ""))
   if kind == "eq" { return _expr_propagate_equal(domains, expression) }
   if kind != "ult" && kind != "ule" && kind != "ugt" && kind != "uge" { return domains }
   def left_expr = expression.get("left", dict())
   def right_expr = expression.get("right", dict())
   if to_str(left_expr.get("kind", "")) != "var" || to_str(right_expr.get("kind", "")) != "var" {
      return domains
   }
   def left_name = to_str(left_expr.get("name", ""))
   def right_name = to_str(right_expr.get("name", ""))
   def left = domains.get(left_name, dict())
   def right = domains.get(right_name, dict())
   def left_low = int(left.get("low", 0))
   def left_high = int(left.get("high", -1))
   def right_low = int(right.get("low", 0))
   def right_high = int(right.get("high", -1))
   if kind == "ult" {
      if left_low >= right_high { return domains.set("_unsat", true) }
      mut out = _narrow(domains, left_name, left_low, min(left_high, right_high - 1))
      return _narrow(out, right_name, max(right_low, left_low + 1), right_high)
   }
   if kind == "ule" {
      if left_low > right_high { return domains.set("_unsat", true) }
      mut out = _narrow(domains, left_name, left_low, min(left_high, right_high))
      return _narrow(out, right_name, max(right_low, left_low), right_high)
   }
   if kind == "ugt" {
      if left_high <= right_low { return domains.set("_unsat", true) }
      mut out = _narrow(domains, left_name, max(left_low, right_low + 1), left_high)
      return _narrow(out, right_name, right_low, min(right_high, left_high - 1))
   }
   if left_high < right_low { return domains.set("_unsat", true) }
   mut out = _narrow(domains, left_name, max(left_low, right_low), left_high)
   _narrow(out, right_name, right_low, min(right_high, left_high))
}

fn _domain_maps_differ(list<str> names, dict before, dict after) bool {
   mut i = 0
   while i < names.len {
      def name = names[i]
      def a = before.get(name, dict())
      def b = after.get(name, dict())
      if a.get("low", 0) != b.get("low", 0) || a.get("high", -1) != b.get("high", -1) ||
      a.get("known_mask", 0) != b.get("known_mask", 0) || a.get("known_value", 0) != b.get("known_value", 0) {
         return true
      }
      i += 1
   }
   false
}

fn _propagate(dict vars, dict domains, dict constraints, int n) dict {
   "Narrow interval domains using binary bit-vector equalities and unsigned ordering."
   mut state = domains.set("_unsat", false)
   mut changed = true
   mut rounds = 0
   def limit = max(1, n * 2 + vars.keys().len + 1)
   while changed && rounds < limit && !state.get("_unsat", false) {
      changed = false
      mut i = 0
      while i < n && !state.get("_unsat", false) {
         def c = constraints.get("c" + to_str(i), dict())
         def kind = c.get("kind", "")
         if kind == "expr" {
            def before = state
            def next = _expr_propagate_true(state, c.get("expr", dict()))
            if next.get("_unsat", false) { state = next }
            else {
               if _domain_maps_differ(vars.keys(), before, next) { changed = true }
               state = next
            }
         } elif kind == "var_eq" || kind == "var_add_eq" || kind == "var_sub_eq" || kind == "var_xor_eq" ||
         kind == "var_mul_eq" || kind == "var_shl_eq" || kind == "var_lshr_eq" || kind == "var_ashr_eq" ||
         kind == "var_rol_eq" || kind == "var_ror_eq" ||
         kind == "var_udiv_eq" ||
         kind == "var_and_eq" || kind == "var_or_eq" || kind == "var_ult" {
            def left_name = to_str(c.get("name", ""))
            def right_name = to_str(c.get("other", ""))
            def left = state.get(left_name, dict())
            def right = state.get(right_name, dict())
            def ll = int(left.get("low", 0))
            def lh = int(left.get("high", -1))
            def rl = int(right.get("low", 0))
            def rh = int(right.get("high", -1))
            def bits = int(vars.get(left_name, 0))
            def modulus = 1 << bits
            def word_mask = modulus - 1
            def left_known_mask = int(left.get("known_mask", 0))
            def left_known_value = int(left.get("known_value", 0))
            def right_known_mask = int(right.get("known_mask", 0))
            def right_known_value = int(right.get("known_value", 0))
            mut next = state
            if kind == "var_eq" {
               def common_low = max(ll, rl)
               def common_high = min(lh, rh)
               next = _narrow(next, left_name, common_low, common_high)
               next = _narrow(next, right_name, common_low, common_high)
               next = _narrow_bits(next, left_name, right_known_mask, right_known_value)
               next = _narrow_bits(next, right_name, left_known_mask, left_known_value)
            } elif kind == "var_ult" {
               if ll >= rh { next = next.set("_unsat", true) }
               else {
                  next = _narrow(next, left_name, ll, min(lh, rh - 1))
                  next = _narrow(next, right_name, max(rl, ll + 1), rh)
               }
            } elif kind == "var_add_eq" {
               def target = int(c.get("b", 0))
               if left.get("fixed", false) {
                  mut value = (target - int(left.get("value", 0))) % modulus
                  if value < 0 { value += modulus }
                  next = _narrow(next, right_name, value, value)
               }
               if right.get("fixed", false) {
                  mut value = (target - int(right.get("value", 0))) % modulus
                  if value < 0 { value += modulus }
                  next = _narrow(next, left_name, value, value)
               }
            } elif kind == "var_sub_eq" {
               def target = int(c.get("b", 0))
               if left.get("fixed", false) {
                  mut value = (int(left.get("value", 0)) - target) % modulus
                  if value < 0 { value += modulus }
                  next = _narrow(next, right_name, value, value)
               }
               if right.get("fixed", false) {
                  mut value = (target + int(right.get("value", 0))) % modulus
                  if value < 0 { value += modulus }
                  next = _narrow(next, left_name, value, value)
               }
            } elif kind == "var_mul_eq" {
               def target = int(c.get("b", 0)) & word_mask
               if left.get("fixed", false) {
                  def factor = int(left.get("value", 0)) & word_mask
                  if factor == 0 {
                     if target != 0 { next = next.set("_unsat", true) }
                  } else {
                     mut shift = 0
                     while shift < bits && (factor & (1 << shift)) == 0 { shift += 1 }
                     def low_mask = (1 << shift) - 1
                     if (target & low_mask) != 0 { next = next.set("_unsat", true) }
                     else {
                        def result_bits = bits - shift
                        def required_mask = (1 << result_bits) - 1
                        def odd_factor = factor >> shift
                        def inverse = _odd_inverse_mod2(odd_factor, result_bits)
                        def required_value = _mul_mod(target >> shift, inverse, required_mask)
                        next = _narrow_bits(next, right_name, required_mask, required_value)
                     }
                  }
               }
               if right.get("fixed", false) && !next.get("_unsat", false) {
                  def factor = int(right.get("value", 0)) & word_mask
                  if factor == 0 {
                     if target != 0 { next = next.set("_unsat", true) }
                  } else {
                     mut shift = 0
                     while shift < bits && (factor & (1 << shift)) == 0 { shift += 1 }
                     def low_mask = (1 << shift) - 1
                     if (target & low_mask) != 0 { next = next.set("_unsat", true) }
                     else {
                        def result_bits = bits - shift
                        def required_mask = (1 << result_bits) - 1
                        def odd_factor = factor >> shift
                        def inverse = _odd_inverse_mod2(odd_factor, result_bits)
                        def required_value = _mul_mod(target >> shift, inverse, required_mask)
                        next = _narrow_bits(next, left_name, required_mask, required_value)
                     }
                  }
               }
            } elif kind == "var_shl_eq" {
               if right.get("fixed", false) {
                  def shift = int(right.get("value", 0))
                  def target = int(c.get("b", 0)) & word_mask
                  if shift >= bits {
                     if target != 0 { next = next.set("_unsat", true) }
                  } else {
                     def low_mask = (1 << (bits - shift)) - 1
                     next = _narrow_bits(next, left_name, low_mask, target >> shift)
                  }
               }
            } elif kind == "var_lshr_eq" {
               if right.get("fixed", false) {
                  def shift = int(right.get("value", 0))
                  def target = int(c.get("b", 0)) & word_mask
                  if shift >= bits {
                     if target != 0 { next = next.set("_unsat", true) }
                  } else {
                     def result_bits = bits - shift
                     def result_mask = (1 << result_bits) - 1
                     if (target & (~result_mask)) != 0 { next = next.set("_unsat", true) }
                     else {
                        def input_mask = result_mask << shift
                        next = _narrow_bits(next, left_name, input_mask, target << shift)
                     }
                  }
               }
            } elif kind == "var_ashr_eq" {
               if right.get("fixed", false) {
                  def shift = int(right.get("value", 0))
                  def target = int(c.get("b", 0)) & word_mask
                  def sign_mask = 1 << (bits - 1)
                  if shift >= bits {
                     if target != 0 && target != word_mask { next = next.set("_unsat", true) }
                     else { next = _narrow_bits(next, left_name, sign_mask, target == 0 ? 0 : sign_mask) }
                  } else {
                     def result_bits = bits - shift
                     def result_mask = (1 << result_bits) - 1
                     def result_sign = (target & (1 << (result_bits - 1))) != 0
                     def high_mask = word_mask & (~result_mask)
                     def high_value = result_sign ? high_mask : 0
                     if (target & high_mask) != high_value { next = next.set("_unsat", true) }
                     else {
                        def input_mask = result_mask << shift
                        next = _narrow_bits(next, left_name, input_mask, target << shift)
                     }
                  }
               }
            } elif kind == "var_rol_eq" || kind == "var_ror_eq" {
               if right.get("fixed", false) {
                  mut shift = int(right.get("value", 0)) % bits
                  if shift < 0 { shift += bits }
                  def target = int(c.get("b", 0)) & word_mask
                  mut value = target
                  if shift != 0 {
                     value = kind == "var_rol_eq" ?
                     ((target >> shift) | (target << (bits - shift))) & word_mask :
                     ((target << shift) | (target >> (bits - shift))) & word_mask
                  }
                  next = _narrow(next, left_name, value, value)
               }
            } elif kind == "var_udiv_eq" {
               def target = int(c.get("b", 0)) & word_mask
               if right.get("fixed", false) {
                  def divisor = int(right.get("value", 0))
                  if divisor == 0 {
                     if target != word_mask { next = next.set("_unsat", true) }
                  } elif target > word_mask / divisor {
                     next = next.set("_unsat", true)
                  } else {
                     def low = target * divisor
                     def next_q = target + 1
                     def high = next_q > word_mask / divisor ? word_mask : next_q * divisor - 1
                     next = _narrow(next, left_name, low, high)
                  }
               }
               if left.get("fixed", false) && !next.get("_unsat", false) {
                  def dividend = int(left.get("value", 0))
                  if target == word_mask {
                     if dividend != word_mask { next = _narrow(next, right_name, 0, 0) }
                     else { next = _narrow(next, right_name, 0, 1) }
                  } elif target == 0 {
                     next = _narrow(next, right_name, dividend + 1, word_mask)
                  } else {
                     def low = dividend / (target + 1) + 1
                     def high = dividend / target
                     next = _narrow(next, right_name, low, high)
                  }
               }
            } elif kind == "var_xor_eq" {
               def target = int(c.get("b", 0)) & (modulus - 1)
               if left.get("fixed", false) {
                  def value = (target ^ int(left.get("value", 0))) & (modulus - 1)
                  next = _narrow(next, right_name, value, value)
               }
               if right.get("fixed", false) {
                  def value = (target ^ int(right.get("value", 0))) & (modulus - 1)
                  next = _narrow(next, left_name, value, value)
               }
            } elif kind == "var_and_eq" {
               def target = int(c.get("b", 0)) & word_mask
               if left.get("fixed", false) {
                  def value = int(left.get("value", 0)) & word_mask
                  if (target & (~value)) != 0 { next = next.set("_unsat", true) }
                  else { next = _narrow_bits(next, right_name, value, target) }
               }
               if right.get("fixed", false) && !next.get("_unsat", false) {
                  def value = int(right.get("value", 0)) & word_mask
                  if (target & (~value)) != 0 { next = next.set("_unsat", true) }
                  else { next = _narrow_bits(next, left_name, value, target) }
               }
            } elif kind == "var_or_eq" {
               def target = int(c.get("b", 0)) & word_mask
               if left.get("fixed", false) {
                  def value = int(left.get("value", 0)) & word_mask
                  if (value & (~target)) != 0 { next = next.set("_unsat", true) }
                  else { next = _narrow_bits(next, right_name, (~value) & word_mask, target) }
               }
               if right.get("fixed", false) && !next.get("_unsat", false) {
                  def value = int(right.get("value", 0)) & word_mask
                  if (value & (~target)) != 0 { next = next.set("_unsat", true) }
                  else { next = _narrow_bits(next, left_name, (~value) & word_mask, target) }
               }
            }
            if next.get("_unsat", false) { state = next }
            else {
               if int(next.get(left_name, dict()).get("low", 0)) != ll || int(next.get(left_name, dict()).get("high", -1)) != lh ||
               int(next.get(right_name, dict()).get("low", 0)) != rl || int(next.get(right_name, dict()).get("high", -1)) != rh ||
               int(next.get(left_name, dict()).get("known_mask", 0)) != left_known_mask ||
               int(next.get(left_name, dict()).get("known_value", 0)) != left_known_value ||
               int(next.get(right_name, dict()).get("known_mask", 0)) != right_known_mask ||
               int(next.get(right_name, dict()).get("known_value", 0)) != right_known_value {
                  changed = true
               }
               state = next
            }
         }
         i += 1
      }
      rounds += 1
   }
   state
}

fn _wide_odd_inverse(any value, int bits) bigint {
   mut inverse = big.bigint_from_int(1)
   mut precision = 1
   while precision < bits {
      def next_precision = min(precision * 2, bits)
      def modulus = _wide_modulus(next_precision)
      def a = _wide_wrap(value, next_precision)
      def correction = big.bigint_sub(big.bigint_from_int(2), big.bigint_mul(a, inverse))
      inverse = nt.mod(big.bigint_mul(inverse, correction), modulus)
      precision = next_precision
   }
   _wide_wrap(inverse, bits)
}

fn _wide_mul_solution(any factor, any target, int bits) dict {
   mut odd = _wide_wrap(factor, bits)
   mut twos = 0
   while twos < bits && big.bigint_eq(big.bigint_and(odd, big.bigint_from_int(1)), big.bigint_from_int(0)) {
      odd = big.bigint_rshift(odd, 1)
      twos += 1
   }
   def low_mask = big.bigint_sub(big.bigint_lshift(big.bigint_from_int(1), twos), big.bigint_from_int(1))
   def wanted = _wide_wrap(target, bits)
   if !big.bigint_eq(big.bigint_and(wanted, low_mask), big.bigint_from_int(0)) {
      return {"known": false, "conflict": true}
   }
   def reduced_bits = bits - twos
   if reduced_bits <= 0 { return {"known": true, "value": big.bigint_from_int(0), "conflict": false} }
   def reduced_target = big.bigint_rshift(wanted, twos)
   def inverse = _wide_odd_inverse(odd, reduced_bits)
   {"known": true, "value": _wide_wrap(big.bigint_mul(reduced_target, inverse), reduced_bits), "conflict": false}
}

fn _wide_rotate(any value, int amount, int bits, bool left) bigint {
   def shift = amount % bits
   def word = _wide_wrap(value, bits)
   if shift == 0 { return word }
   def high = left ? big.bigint_lshift(word, shift) : big.bigint_lshift(word, bits - shift)
   def low = left ? big.bigint_rshift(word, bits - shift) : big.bigint_rshift(word, shift)
   _wide_wrap(big.bigint_or(high, low), bits)
}

fn _wide_bitnot(any value, int bits) bigint {
   big.bigint_sub(_wide_mask(bits), _wide_wrap(value, bits))
}

fn _wide_require(dict expression, any target, dict model, int depth=0) dict {
   if depth > 128 { return {"model": model, "conflict": false, "changed": false} }
   def kind = to_str(expression.get("kind", ""))
   def bits = int(expression.get("bits", 0))
   if bits <= 0 || bits > 4096 { return {"model": model, "conflict": true, "changed": false} }
   def wanted = _wide_wrap(target, bits)
   if kind == "ite" {
      def condition_expr = expression.get("condition", dict())
      def condition = _expr_eval(condition_expr, model)
      if condition.get("known", false) {
         def branch = int(condition.get("value", 0)) != 0 ? "when_true" : "when_false"
         return _wide_require(expression.get(branch, dict()), wanted, model, depth + 1)
      }
      def yes = _expr_eval(expression.get("when_true", dict()), model)
      def no = _expr_eval(expression.get("when_false", dict()), model)
      if yes.get("known", false) && no.get("known", false) {
         def yes_matches = big.bigint_eq(_wide_wrap(yes.get("value", 0), bits), wanted)
         def no_matches = big.bigint_eq(_wide_wrap(no.get("value", 0), bits), wanted)
         if !yes_matches && !no_matches {
            return {"model": model, "conflict": true, "changed": false}
         }
         if yes_matches && no_matches { return {"model": model, "conflict": false, "changed": false} }
         return _wide_require(condition_expr, yes_matches ? 1 : 0, model, depth + 1)
      }
      return {"model": model, "conflict": false, "changed": false}
   }
   if kind == "const" {
      def actual = _wide_wrap(expression.get("value", 0), bits)
      return {"model": model, "conflict": !big.bigint_eq(actual, wanted), "changed": false}
   }
   if kind == "var" {
      def name = to_str(expression.get("name", ""))
      if model.contains(name) {
         def prior = _wide_wrap(model.get(name, 0), bits)
         return {"model": model, "conflict": !big.bigint_eq(prior, wanted), "changed": false}
      }
      return {"model": model.set(name, wanted), "conflict": false, "changed": true}
   }
   if kind == "not" {
      return _wide_require(expression.get("value", dict()),
         big.bigint_sub(_wide_mask(bits), wanted), model, depth + 1)
   }
   if kind == "neg" {
      return _wide_require(expression.get("value", dict()), big.bigint_neg(wanted), model, depth + 1)
   }
   if kind != "add" && kind != "sub" && kind != "xor" && kind != "mul" &&
   kind != "and" && kind != "or" && kind != "shl" && kind != "lshr" && kind != "ashr" &&
   kind != "rol" && kind != "ror" && kind != "udiv" && kind != "urem" &&
   kind != "sdiv" && kind != "srem" {
      def known = _expr_eval(expression, model)
      if known.get("known", false) {
         return {"model": model, "conflict": !big.bigint_eq(_wide_wrap(known.get("value", 0), bits), wanted), "changed": false}
      }
      return {"model": model, "conflict": false, "changed": false}
   }
   def left = expression.get("left", dict())
   def right = expression.get("right", dict())
   def left_value = _expr_eval(left, model)
   def right_value = _expr_eval(right, model)
   def left_known = left_value.get("known", false)
   def right_known = right_value.get("known", false)
   if left_known && right_known {
      def actual = _expr_eval(expression, model)
      return {"model": model, "conflict": actual.get("known", false) &&
         !big.bigint_eq(_wide_wrap(actual.get("value", 0), bits), wanted), "changed": false}
   }
   if left_known && !right_known {
      def a = _wide_wrap(left_value.get("value", 0), bits)
      if kind == "add" { return _wide_require(right, big.bigint_sub(wanted, a), model, depth + 1) }
      if kind == "sub" { return _wide_require(right, big.bigint_sub(a, wanted), model, depth + 1) }
      if kind == "xor" { return _wide_require(right, big.bigint_xor(wanted, a), model, depth + 1) }
      if kind == "mul" && big.bigint_eq(big.bigint_and(a, big.bigint_from_int(1)), big.bigint_from_int(1)) {
         return _wide_require(right, big.bigint_mul(wanted, _wide_odd_inverse(a, bits)), model, depth + 1)
      }
      if kind == "mul" {
         def solved = _wide_mul_solution(a, wanted, bits)
         if solved.get("conflict", false) { return {"model": model, "conflict": true, "changed": false} }
         ;; A reduced solution has free high bits. Leave those unconstrained
         ;; here; the model search can use it as one candidate separately.
      }
      if kind == "and" {
         if !big.bigint_eq(big.bigint_and(wanted, _wide_bitnot(a, bits)), big.bigint_from_int(0)) {
            return {"model": model, "conflict": true, "changed": false}
         }
         if big.bigint_eq(a, _wide_mask(bits)) {
            return _wide_require(right, wanted, model, depth + 1)
         }
         return {"model": model, "conflict": false, "changed": false}
      }
      if kind == "or" {
         if !big.bigint_eq(big.bigint_and(a, _wide_bitnot(wanted, bits)), big.bigint_from_int(0)) {
            return {"model": model, "conflict": true, "changed": false}
         }
         if big.bigint_eq(a, big.bigint_from_int(0)) {
            return _wide_require(right, wanted, model, depth + 1)
         }
         return {"model": model, "conflict": false, "changed": false}
      }
      if kind == "udiv" {
         if big.bigint_eq(a, big.bigint_from_int(0)) {
            if big.bigint_eq(wanted, _wide_mask(bits)) {
               return _wide_require(right, big.bigint_from_int(0), model, depth + 1)
            }
            if big.bigint_eq(wanted, big.bigint_from_int(0)) {
               return {"model": model, "conflict": false, "changed": false}
            }
            return {"model": model, "conflict": true, "changed": false}
         }
         if big.bigint_eq(wanted, big.bigint_from_int(0)) {
            if big.bigint_eq(a, _wide_mask(bits)) { return {"model": model, "conflict": true, "changed": false} }
            return {"model": model, "conflict": false, "changed": false}
         }
      }
      if kind == "urem" {
         if big.bigint_cmp(wanted, a) > 0 { return {"model": model, "conflict": true, "changed": false} }
         if big.bigint_eq(wanted, a) { return {"model": model, "conflict": false, "changed": false} }
         def divisor = big.bigint_sub(a, wanted)
         if big.bigint_cmp(divisor, wanted) <= 0 { return {"model": model, "conflict": true, "changed": false} }
         return {"model": model, "conflict": false, "changed": false}
      }
   }
   if right_known && !left_known {
      def b = _wide_wrap(right_value.get("value", 0), bits)
      if kind == "add" { return _wide_require(left, big.bigint_sub(wanted, b), model, depth + 1) }
      if kind == "sub" { return _wide_require(left, big.bigint_add(wanted, b), model, depth + 1) }
      if kind == "xor" { return _wide_require(left, big.bigint_xor(wanted, b), model, depth + 1) }
      if kind == "mul" && big.bigint_eq(big.bigint_and(b, big.bigint_from_int(1)), big.bigint_from_int(1)) {
         return _wide_require(left, big.bigint_mul(wanted, _wide_odd_inverse(b, bits)), model, depth + 1)
      }
      if kind == "mul" {
         def solved = _wide_mul_solution(b, wanted, bits)
         if solved.get("conflict", false) { return {"model": model, "conflict": true, "changed": false} }
         ;; Preserve the free high bits for later constraints.
      }
      if kind == "and" {
         if !big.bigint_eq(big.bigint_and(wanted, _wide_bitnot(b, bits)), big.bigint_from_int(0)) {
            return {"model": model, "conflict": true, "changed": false}
         }
         if big.bigint_eq(b, _wide_mask(bits)) {
            return _wide_require(left, wanted, model, depth + 1)
         }
         return {"model": model, "conflict": false, "changed": false}
      }
      if kind == "or" {
         if !big.bigint_eq(big.bigint_and(b, _wide_bitnot(wanted, bits)), big.bigint_from_int(0)) {
            return {"model": model, "conflict": true, "changed": false}
         }
         if big.bigint_eq(b, big.bigint_from_int(0)) {
            return _wide_require(left, wanted, model, depth + 1)
         }
         return {"model": model, "conflict": false, "changed": false}
      }
      if kind == "rol" || kind == "ror" {
         def amount = big.bigint_to_int(b) % bits
         return _wide_require(left, _wide_rotate(wanted, amount, bits, kind == "ror"), model, depth + 1)
      }
      if kind == "udiv" {
         if big.bigint_eq(b, big.bigint_from_int(0)) {
            return big.bigint_eq(wanted, _wide_mask(bits)) ?
            {"model": model, "conflict": false, "changed": false} :
            {"model": model, "conflict": true, "changed": false}
         }
         def candidate = big.bigint_mul(wanted, b)
         if big.bigint_cmp(candidate, _wide_modulus(bits)) >= 0 {
            return {"model": model, "conflict": true, "changed": false}
         }
         if big.bigint_eq(b, big.bigint_from_int(1)) {
            return _wide_require(left, candidate, model, depth + 1)
         }
         return {"model": model, "conflict": false, "changed": false}
      }
      if kind == "urem" {
         if big.bigint_eq(b, big.bigint_from_int(0)) { return _wide_require(left, wanted, model, depth + 1) }
         if big.bigint_cmp(wanted, b) >= 0 { return {"model": model, "conflict": true, "changed": false} }
         if big.bigint_cmp(big.bigint_add(wanted, b), _wide_modulus(bits)) >= 0 {
            return _wide_require(left, wanted, model, depth + 1)
         }
         return {"model": model, "conflict": false, "changed": false}
      }
      if kind == "sdiv" {
         def quotient = _wide_signed(wanted, bits)
         def divisor = _wide_signed(b, bits)
         if big.bigint_eq(divisor, big.bigint_from_int(0)) {
            def negative_quotient = big.bigint_eq(quotient, big.bigint_from_int(1))
            def positive_quotient = big.bigint_eq(wanted, _wide_mask(bits))
            if !negative_quotient && !positive_quotient {
               return {"model": model, "conflict": true, "changed": false}
            }
            def candidate = negative_quotient ?
            big.bigint_lshift(big.bigint_from_int(1), bits - 1) : big.bigint_from_int(0)
            return _wide_require(left, candidate, model, depth + 1)
         }
         if big.bigint_eq(quotient, big.bigint_from_int(0)) {
            return _wide_require(left, big.bigint_from_int(0), model, depth + 1)
         }
         def minimum = big.bigint_neg(big.bigint_lshift(big.bigint_from_int(1), bits - 1))
         def maximum = big.bigint_sub(big.bigint_lshift(big.bigint_from_int(1), bits - 1), big.bigint_from_int(1))
         if big.bigint_eq(quotient, minimum) && big.bigint_eq(divisor, big.bigint_from_int(-1)) {
            return _wide_require(left, minimum, model, depth + 1)
         }
         def numerator = big.bigint_mul(quotient, divisor)
         if big.bigint_cmp(numerator, minimum) < 0 || big.bigint_cmp(numerator, maximum) > 0 {
            return {"model": model, "conflict": false, "changed": false}
         }
         return _wide_require(left, numerator, model, depth + 1)
      }
      if kind == "srem" {
         def remainder = _wide_signed(wanted, bits)
         def divisor = _wide_signed(b, bits)
         if big.bigint_eq(divisor, big.bigint_from_int(0)) {
            return _wide_require(left, wanted, model, depth + 1)
         }
         if big.bigint_eq(remainder, big.bigint_from_int(0)) {
            return _wide_require(left, big.bigint_from_int(0), model, depth + 1)
         }
         if big.bigint_cmp(big.bigint_abs(remainder), big.bigint_abs(divisor)) >= 0 {
            return {"model": model, "conflict": true, "changed": false}
         }
         return _wide_require(left, remainder, model, depth + 1)
      }
      if kind == "shl" || kind == "lshr" || kind == "ashr" {
         def shift = big.bigint_bit_length(b) > 31 ? bits : big.bigint_to_int(b)
         if shift == 0 { return _wide_require(left, wanted, model, depth + 1) }
         if shift >= bits {
            if kind == "ashr" {
               if big.bigint_eq(wanted, big.bigint_from_int(0)) ||
               big.bigint_eq(wanted, _wide_mask(bits)) {
                  return {"model": model, "conflict": false, "changed": false}
               }
               return {"model": model, "conflict": true, "changed": false}
            }
            return big.bigint_eq(wanted, big.bigint_from_int(0)) ?
            {"model": model, "conflict": false, "changed": false} :
            {"model": model, "conflict": true, "changed": false}
         }
         if kind == "shl" {
            def low_mask = big.bigint_sub(big.bigint_lshift(big.bigint_from_int(1), shift), big.bigint_from_int(1))
            if !big.bigint_eq(big.bigint_and(wanted, low_mask), big.bigint_from_int(0)) {
               return {"model": model, "conflict": true, "changed": false}
            }
            return {"model": model, "conflict": false, "changed": false}
         }
         if kind == "lshr" {
            def retained_bits = bits - shift
            if !big.bigint_eq(big.bigint_rshift(wanted, retained_bits), big.bigint_from_int(0)) {
               return {"model": model, "conflict": true, "changed": false}
            }
            return {"model": model, "conflict": false, "changed": false}
         }
         def retained_bits = bits - shift
         def retained_sign = big.bigint_lshift(big.bigint_from_int(1), retained_bits - 1)
         def negative = !big.bigint_eq(big.bigint_and(wanted, retained_sign), big.bigint_from_int(0))
         def high_mask = big.bigint_sub(_wide_modulus(bits), _wide_modulus(retained_bits))
         def expected_high = negative ? high_mask : big.bigint_from_int(0)
         if !big.bigint_eq(big.bigint_and(wanted, high_mask), expected_high) {
            return {"model": model, "conflict": true, "changed": false}
         }
         return {"model": model, "conflict": false, "changed": false}
      }
   }
   {"model": model, "conflict": false, "changed": false}
}

fn _wide_seed_equalities(dict constraints, int n, dict model) dict {
   mut state = {"model": model, "conflict": false, "changed": false}
   mut i = 0
   while i < n && !state.get("conflict", false) {
      def c = constraints.get("c" + to_str(i), dict())
      if c.get("kind", "") == "expr" {
         def expr = c.get("expr", dict())
         if expr.get("kind", "") == "eq" {
            def left = expr.get("left", dict())
            def right = expr.get("right", dict())
            def right_value = _expr_eval(right, state.get("model", dict()))
            if right_value.get("known", false) {
               def l = _wide_require(left, right_value.get("value", 0), state.get("model", dict()))
               state = {"model": l.get("model", dict()), "conflict": l.get("conflict", false),
                  "changed": state.get("changed", false) || l.get("changed", false)}
            }
            if !state.get("conflict", false) {
               def left_value = _expr_eval(left, state.get("model", dict()))
               if left_value.get("known", false) {
                  def r = _wide_require(right, left_value.get("value", 0), state.get("model", dict()))
                  state = {"model": r.get("model", dict()), "conflict": r.get("conflict", false),
                     "changed": state.get("changed", false) || r.get("changed", false)}
               }
            }
         }
      }
      i += 1
   }
   state
}

fn _wide_candidate_add(list candidates, any value, int bits) list {
   if candidates.len >= 24 { return candidates }
   def normalized = _wide_wrap(value, bits)
   mut i = 0
   while i < candidates.len {
      if big.bigint_eq(_wide_wrap(candidates[i], bits), normalized) { return candidates }
      i += 1
   }
   candidates.append(normalized)
}

fn _wide_collect_constants(dict expression, list constants, int depth=0) list {
   if depth > 128 { return constants }
   def kind = to_str(expression.get("kind", ""))
   if kind == "const" { return _wide_candidate_add(constants, expression.get("value", 0), int(expression.get("bits", 64))) }
   if kind == "ite" {
      def condition = _wide_collect_constants(expression.get("condition", dict()), constants, depth + 1)
      def yes_constants = _wide_collect_constants(expression.get("when_true", dict()), condition, depth + 1)
      return _wide_collect_constants(expression.get("when_false", dict()), yes_constants, depth + 1)
   }
   if expression.contains("value") && is_dict(expression.get("value",dict())) {
      return _wide_collect_constants(expression.get("value", dict()), constants, depth + 1)
   }
   if expression.contains("left") && expression.contains("right") {
      def left = _wide_collect_constants(expression.get("left", dict()), constants, depth + 1)
      return _wide_collect_constants(expression.get("right", dict()), left, depth + 1)
   }
   constants
}

fn _wide_variable_candidates(list constants, int bits) list {
   mut out = []
   out = _wide_candidate_add(out, 0, bits)
   out = _wide_candidate_add(out, 1, bits)
   out = _wide_candidate_add(out, 2, bits)
   out = _wide_candidate_add(out, _wide_mask(bits), bits)
   out = _wide_candidate_add(out, big.bigint_sub(_wide_mask(bits), big.bigint_from_int(1)), bits)
   mut i = 0
   while i < constants.len && out.len < 24 {
      def value = _wide_wrap(constants[i], bits)
      out = _wide_candidate_add(out, value, bits)
      out = _wide_candidate_add(out, big.bigint_sub(value, big.bigint_from_int(1)), bits)
      out = _wide_candidate_add(out, big.bigint_add(value, big.bigint_from_int(1)), bits)
      out = _wide_candidate_add(out, big.bigint_rshift(value, 1), bits)
      out = _wide_candidate_add(out, _wide_bitnot(value, bits), bits)
      i += 1
   }
   out
}

fn _wide_mul_candidate(list candidates, dict expression, any target,
   str name, int bits) list {
   if expression.get("kind", "") != "mul" { return candidates }
   def left = expression.get("left", dict())
   def right = expression.get("right", dict())
   def left_value = _expr_eval(left, dict())
   def right_value = _expr_eval(right, dict())
   if left.get("kind", "") == "var" && right.get("kind", "") == "var" &&
   to_str(left.get("name", "")) == name && to_str(right.get("name", "")) == name {
      ;; For x*x == k, integer roots are cheap SAT candidates. Each is still
      ;; checked against the complete original constraint set before use.
      def root = nt.isqrt(_wide_wrap(target, bits))
      candidates = _wide_candidate_add(candidates, root, bits)
      candidates = _wide_candidate_add(candidates,
         big.bigint_add(root, big.bigint_from_int(1)), bits)
      if big.bigint_cmp(root, big.bigint_from_int(0)) > 0 {
         candidates = _wide_candidate_add(candidates,
            big.bigint_sub(root, big.bigint_from_int(1)), bits)
      }
   }
   if left.get("kind", "") == "var" && to_str(left.get("name", "")) == name &&
   right_value.get("known", false) {
      def solved = _wide_mul_solution(right_value.get("value", 0), target, bits)
      if solved.get("known", false) && !solved.get("conflict", false) {
         candidates = _wide_candidate_add(candidates, solved.get("value", 0), bits)
      }
   }
   if right.get("kind", "") == "var" && to_str(right.get("name", "")) == name &&
   left_value.get("known", false) {
      def solved = _wide_mul_solution(left_value.get("value", 0), target, bits)
      if solved.get("known", false) && !solved.get("conflict", false) {
         candidates = _wide_candidate_add(candidates, solved.get("value", 0), bits)
      }
   }
   candidates
}

fn _wide_collect_mul_candidates(list candidates, dict expression,
   str name, int bits, int depth=0) list {
   if depth > 128 { return candidates }
   def kind = to_str(expression.get("kind", ""))
   if kind == "bool_and" {
      def left = _wide_collect_mul_candidates(candidates,
         expression.get("left", dict()), name, bits, depth + 1)
      return _wide_collect_mul_candidates(left,
         expression.get("right", dict()), name, bits, depth + 1)
   }
   if kind != "eq" { return candidates }
   def left = expression.get("left", dict())
   def right = expression.get("right", dict())
   def left_value = _expr_eval(left, dict())
   def right_value = _expr_eval(right, dict())
   if right_value.get("known", false) {
      candidates = _wide_mul_candidate(candidates, left,
         right_value.get("value", 0), name, bits)
   }
   if left_value.get("known", false) {
      candidates = _wide_mul_candidate(candidates, right,
         left_value.get("value", 0), name, bits)
   }
   candidates
}

fn _wide_search(list names, int index, dict constraints, int n, dict model, dict state) dict {
   if state.get("found", false) || state.get("exhausted", false) { return state }
   def nodes = int(state.get("nodes", 0)) + 1
   state = state.set("nodes", nodes)
   if nodes > int(state.get("max_assignments", 65536)) { return state.set("exhausted", true) }
   if !_expressions_hold(constraints, n, model, true) { return state }
   if index >= names.len {
      def visited = int(state.get("visited", 0)) + 1
      state = state.set("visited", visited)
      if visited > int(state.get("max_assignments", 65536)) { return state.set("exhausted", true) }
      if !_expressions_hold(constraints, n, model, false) { return state }
      return state.set("found", true).set("model", model)
   }
   def name = to_str(names[index])
   def bits = int(state.get("widths", dict()).get(name, 64))
   def candidates = state.get("candidates", dict()).get(name, [0, 1])
   mut out = state
   mut candidate_index = 0
   while candidate_index < candidates.len && !out.get("found", false) && !out.get("exhausted", false) {
      out = _wide_search(names, index + 1, constraints, n,
         model.set(name, _wide_wrap(candidates[candidate_index], bits)), out)
      candidate_index += 1
   }
   out
}

fn _solver_check_wide(dict solver, dict vars, dict constraints, list names) dict {
   def n = int(constraints.get("n", 0))
   mut model = dict()
   mut rounds = 0
   mut changed = true
   mut conflict = false
   while changed && rounds <= names.len && !conflict {
      def seeded = _wide_seed_equalities(constraints, n, model)
      model = seeded.get("model", dict())
      changed = seeded.get("changed", false)
      conflict = seeded.get("conflict", false)
      rounds += 1
   }
   if conflict {
      solver = solver.set("result", "unsat").set("visited", 0).set("model", dict())
      return solver.set("reason", "")
   }
   mut unbound = []
   mut widths = dict()
   mut constants = []
   mut ci = 0
   while ci < int(constraints.get("n", 0)) {
      def c = constraints.get("c" + to_str(ci), dict())
      if c.get("kind", "") == "expr" {
         constants = _wide_collect_constants(c.get("expr", dict()), constants)
      }
      ci += 1
   }
   mut candidates = dict()
   mut i = 0
   while i < names.len {
      def name = to_str(names[i])
      def bits = int(vars.get(name, 0))
      if bits <= 0 || bits > 4096 {
         return solver.set("result", "unknown").set("reason", "unsupported_variable_width")
      }
      widths = widths.set(name, bits)
      if !model.contains(name) { unbound = unbound.append(name) }
      mut variable_candidates = _wide_variable_candidates(constants, bits)
      mut ci = 0
      while ci < int(constraints.get("n", 0)) {
         def entry = constraints.get("c" + to_str(ci), dict())
         if entry.get("kind", "") == "expr" {
            variable_candidates = _wide_collect_mul_candidates(variable_candidates,
               entry.get("expr", dict()), name, bits)
         }
         ci += 1
      }
      candidates = candidates.set(name, variable_candidates)
      i += 1
   }
   def initial = {"max_assignments": min(65536, max(1, int(solver.get("max_assignments", 65536)))),
      "visited": 0, "nodes": 0, "found": false, "exhausted": false,
      "widths": widths, "candidates": candidates, "model": dict()}
   def result = _wide_search(unbound, 0, constraints, n, model, initial)
   if result.get("found", false) {
      solver = solver.set("result", "sat").set("model", result.get("model", dict()))
      solver = solver.set("visited", result.get("visited", 0))
      return solver.set("reason", "")
   }
   if unbound.len == 0 {
      solver = solver.set("result", "unsat").set("model", dict())
      solver = solver.set("visited", result.get("visited", 0))
      return solver.set("reason", "")
   }
   solver = solver.set("result", "unknown").set("model", dict())
   solver = solver.set("visited", result.get("visited", 0))
   solver.set("reason", result.get("exhausted", false) ? "wide_assignment_limit" : "wide_search_incomplete")
}

fn _int_bound_record(dict bounds, str field, bigint value) dict {
   def has_field = "has_" + field
   def current = nt.Z(bounds.get(field, 0))
   if !bounds.get(has_field, false) ||
   (field == "low" && big.bigint_cmp(value, current) > 0) ||
   (field == "high" && big.bigint_cmp(value, current) < 0) {
      return bounds.set(has_field, true).set(field, value)
   }
   bounds
}

fn _int_constant_value(dict expression) dict {
   def evaluated = _expr_eval_integer(expression, dict())
   if evaluated.get("known", false) && !evaluated.contains("error") {
      return {"known": true, "value": nt.Z(evaluated.get("value", 0))}
   }
   {"known": false}
}

fn _int_require(dict expression, any target, dict model, int depth=0) dict {
   if depth > 128 { return {"model": model, "conflict": false, "changed": false} }
   def kind = to_str(expression.get("kind", ""))
   def wanted = nt.Z(target)
   if kind == "int_const" {
      def value = nt.Z(expression.get("value", 0))
      return {"model": model, "conflict": !big.bigint_eq(value, wanted), "changed": false}
   }
   if kind == "int_var" {
      def name = to_str(expression.get("name", ""))
      if model.contains(name) {
         return {"model": model, "conflict": !big.bigint_eq(nt.Z(model.get(name, 0)), wanted), "changed": false}
      }
      return {"model": model.set(name, wanted), "conflict": false, "changed": true}
   }
   if kind == "int_neg" {
      return _int_require(expression.get("value", dict()), big.bigint_neg(wanted), model, depth + 1)
   }
   if kind != "int_add" && kind != "int_sub" && kind != "int_mul" {
      def evaluated = _expr_eval_integer(expression, model)
      if evaluated.get("known", false) {
         return {"model": model, "conflict": !big.bigint_eq(nt.Z(evaluated.get("value", 0)), wanted), "changed": false}
      }
      return {"model": model, "conflict": false, "changed": false}
   }
   def left = expression.get("left", dict())
   def right = expression.get("right", dict())
   def left_value = _expr_eval_integer(left, model)
   def right_value = _expr_eval_integer(right, model)
   def left_known = left_value.get("known", false)
   def right_known = right_value.get("known", false)
   if left_known && right_known {
      def actual = _expr_eval_integer(expression, model)
      return {"model": model, "conflict": !actual.get("known", false) ||
         !big.bigint_eq(nt.Z(actual.get("value", 0)), wanted), "changed": false}
   }
   if left_known {
      def value = nt.Z(left_value.get("value", 0))
      if kind == "int_add" { return _int_require(right, big.bigint_sub(wanted, value), model, depth + 1) }
      if kind == "int_sub" { return _int_require(right, big.bigint_sub(value, wanted), model, depth + 1) }
      if kind == "int_mul" {
         if big.bigint_eq(value, nt.Z(0)) {
            return {"model": model, "conflict": !big.bigint_eq(wanted, nt.Z(0)), "changed": false}
         }
         if !big.bigint_eq(nt.mod(wanted, big.bigint_abs(value)), nt.Z(0)) {
            return {"model": model, "conflict": true, "changed": false}
         }
         return _int_require(right, big.bigint_div(wanted, value), model, depth + 1)
      }
   }
   if right_known {
      def value = nt.Z(right_value.get("value", 0))
      if kind == "int_add" { return _int_require(left, big.bigint_sub(wanted, value), model, depth + 1) }
      if kind == "int_sub" { return _int_require(left, big.bigint_add(wanted, value), model, depth + 1) }
      if kind == "int_mul" {
         if big.bigint_eq(value, nt.Z(0)) {
            return {"model": model, "conflict": !big.bigint_eq(wanted, nt.Z(0)), "changed": false}
         }
         if !big.bigint_eq(nt.mod(wanted, big.bigint_abs(value)), nt.Z(0)) {
            return {"model": model, "conflict": true, "changed": false}
         }
         return _int_require(left, big.bigint_div(wanted, value), model, depth + 1)
      }
   }
   {"model": model, "conflict": false, "changed": false}
}

fn _int_seed_free(dict expression, dict model, int depth=0) dict {
   if depth>128 { return {"model":model,"changed":false} }
   def kind=to_str(expression.get("kind",""))
   if kind=="int_var" {
      def name=to_str(expression.get("name",""))
      return model.contains(name)?{"model":model,"changed":false}:
      {"model":model.set(name,nt.Z(0)),"changed":true}
   }
   if expression.contains("left") {
      def left=_int_seed_free(expression.get("left",dict()),model,depth+1)
      if left.get("changed",false) { return left }
      model=left.get("model",model)
   }
   if expression.contains("right") {
      def right=_int_seed_free(expression.get("right",dict()),model,depth+1)
      if right.get("changed",false) { return right }
      model=right.get("model",model)
   }
   if expression.contains("value")&&is_dict(expression.get("value",dict())) {
      return _int_seed_free(expression.get("value",dict()),model,depth+1)
   }
   {"model":model,"changed":false}
}

fn _int_require_candidate(dict expression, any target, dict model) dict {
   def required=_int_require(expression,target,model)
   if required.get("changed",false)||required.get("conflict",false) { return required }
   def free=_int_seed_free(expression,model)
   if !free.get("changed",false) { return required }
   def solved=_int_require(expression,target,free.get("model",model))
   if solved.get("conflict",false) { return solved }
   solved.set("changed",solved.get("changed",false)||free.get("changed",false))
}

fn _int_seed_equality(dict expression, dict model, int depth=0, bool choose_free=false) dict {
   if depth>128 { return {"model":model,"conflict":false,"changed":false} }
   def kind=to_str(expression.get("kind",""))
   if kind=="bool_and" {
      def left=_int_seed_equality(expression.get("left",dict()),model,depth+1,choose_free)
      if left.get("conflict",false) { return left }
      def right=_int_seed_equality(expression.get("right",dict()),left.get("model",model),depth+1,choose_free)
      return right.set("changed",left.get("changed",false)||right.get("changed",false))
   }
   if kind!="eq"||to_str(expression.get("left",dict()).get("sort",""))!="int" {
      return {"model":model,"conflict":false,"changed":false}
   }
   def left=expression.get("left",dict())
   def right=expression.get("right",dict())
   def left_value=_expr_eval_integer(left,model)
   def right_value=_expr_eval_integer(right,model)
   if left_value.get("known",false)&&!right_value.get("known",false) {
      return choose_free?_int_require_candidate(right,left_value.get("value",0),model):
      _int_require(right,left_value.get("value",0),model,depth+1)
   }
   if right_value.get("known",false)&&!left_value.get("known",false) {
      return choose_free?_int_require_candidate(left,right_value.get("value",0),model):
      _int_require(left,right_value.get("value",0),model,depth+1)
   }
   if left_value.get("known",false)&&right_value.get("known",false) {
      return {"model":model,"conflict":!big.bigint_eq(nt.Z(left_value.get("value",0)),
            nt.Z(right_value.get("value",0))),"changed":false}
   }
   if choose_free {
      def relation=expr_int_sub(left,right)
      return _int_require_candidate(relation,nt.Z(0),model)
   }
   {"model":model,"conflict":false,"changed":false}
}

fn _int_seed_equalities(dict constraints, int count, bool choose_free=false, dict initial=dict()) dict {
   mut model=initial
   mut rounds=0
   mut changed=true
   mut conflict=false
   while changed&&rounds<=count&&!conflict {
      changed=false
      mut i=0
      while i<count&&!conflict {
         def entry=constraints.get("c"+to_str(i),dict())
         if entry.get("kind","")=="expr" {
            def seeded=_int_seed_equality(entry.get("expr",dict()),model,0,choose_free)
            model=seeded.get("model",model)
            conflict=seeded.get("conflict",false)
            changed=changed||seeded.get("changed",false)
         }
         i+=1
      }
      rounds+=1
   }
   {"model":model,"conflict":conflict}
}

fn _int_model_copy(dict model) dict {
   mut copied=dict()
   def names=model.keys()
   mut i=0
   while i<names.len {
      copied=copied.set(names[i],model.get(names[i],0))
      i+=1
   }
   copied
}

fn _int_linear_form(dict expression, str name, int depth=0) dict {
   if depth>128 { return {"ok":false} }
   def kind=to_str(expression.get("kind",""))
   if kind=="int_var" {
      if to_str(expression.get("name",""))!=name { return {"ok":false} }
      return {"ok":true,"coefficient":1,"constant":nt.Z(0)}
   }
   if kind=="int_const" {
      return {"ok":true,"coefficient":0,"constant":nt.Z(expression.get("value",0))}
   }
   if kind!="int_add"&&kind!="int_sub" {
      def constant=_int_constant_value(expression)
      return constant.get("known",false)?
      {"ok":true,"coefficient":0,"constant":nt.Z(constant.get("value",0))}:{"ok":false}
   }
   def left=_int_linear_form(expression.get("left",dict()),name,depth+1)
   def right=_int_linear_form(expression.get("right",dict()),name,depth+1)
   if !left.get("ok",false)||!right.get("ok",false) { return {"ok":false} }
   def coefficient=kind=="int_add"?
   int(left.get("coefficient",0))+int(right.get("coefficient",0)):
   int(left.get("coefficient",0))-int(right.get("coefficient",0))
   if coefficient < -1 || coefficient > 1 { return {"ok":false} }
   def constant=kind=="int_add"?
   big.bigint_add(nt.Z(left.get("constant",0)),nt.Z(right.get("constant",0))):
   big.bigint_sub(nt.Z(left.get("constant",0)),nt.Z(right.get("constant",0)))
   {"ok":true,"coefficient":coefficient,"constant":constant}
}

fn _int_collect_bound(dict bounds, dict expression, str name, int depth=0) dict {
   if depth>128 { return bounds }
   def kind=to_str(expression.get("kind",""))
   if kind=="bool_and" {
      def left_bounds=_int_collect_bound(bounds,expression.get("left",dict()),name,depth+1)
      return _int_collect_bound(left_bounds,expression.get("right",dict()),name,depth+1)
   }
   if kind!="eq"&&kind!="int_le"&&kind!="int_lt"&&kind!="int_ge"&&kind!="int_gt" {
      return bounds
   }
   def left=_int_linear_form(expression.get("left",dict()),name)
   def right=_int_linear_form(expression.get("right",dict()),name)
   if !left.get("ok",false)||!right.get("ok",false) { return bounds }
   def coefficient=int(left.get("coefficient",0))-int(right.get("coefficient",0))
   if coefficient < -1 || coefficient > 1 { return bounds }
   def constant=big.bigint_sub(nt.Z(left.get("constant",0)),nt.Z(right.get("constant",0)))
   if coefficient==0 {
      def cmp=big.bigint_cmp(constant,nt.Z(0))
      def valid=kind=="eq"?cmp==0:(kind=="int_le"?cmp<=0:
         (kind=="int_lt"?cmp<0:(kind=="int_ge"?cmp>=0:cmp>0)))
      return valid?bounds:bounds.set("conflict",true)
   }
   mut value=coefficient==1?big.bigint_neg(constant):constant
   if kind=="eq" { return _int_bound_record(_int_bound_record(bounds,"low",value),"high",value) }
   if coefficient==1 {
      if kind=="int_le" { return _int_bound_record(bounds,"high",value) }
      if kind=="int_lt" { return _int_bound_record(bounds,"high",big.bigint_sub(value,nt.Z(1))) }
      if kind=="int_ge" { return _int_bound_record(bounds,"low",value) }
      return _int_bound_record(bounds,"low",big.bigint_add(value,nt.Z(1)))
   }
   if kind=="int_le" { return _int_bound_record(bounds,"low",value) }
   if kind=="int_lt" { return _int_bound_record(bounds,"low",big.bigint_add(value,nt.Z(1))) }
   if kind=="int_ge" { return _int_bound_record(bounds,"high",value) }
   _int_bound_record(bounds,"high",big.bigint_sub(value,nt.Z(1)))
}

fn _int_candidate_add(list<bigint> values,bigint value) list<bigint> {
   mut i=0
   while i<values.len {
      if big.bigint_eq(values[i],value) { return values }
      i+=1
   }
   values.append(value)
}

fn _int_candidate_values(dict constraints,int count,str name) list<bigint> {
   mut bounds={"has_low":false,"has_high":false}
   mut i=0
   while i<count {
      def entry=constraints.get("c"+to_str(i),dict())
      if entry.get("kind","")=="expr" {
         bounds=_int_collect_bound(bounds,entry.get("expr",dict()),name)
      }
      i+=1
   }
   def has_low=bounds.get("has_low",false)
   def has_high=bounds.get("has_high",false)
   mut list<bigint> values=[]
   if has_low&&has_high {
      def low=nt.Z(bounds.get("low",0))
      def high=nt.Z(bounds.get("high",0))
      values=_int_candidate_add(values,low)
      values=_int_candidate_add(values,high)
      values=_int_candidate_add(values,
         big.bigint_div(big.bigint_add(low,high),nt.Z(2)))
   } elif has_low {
      def low=nt.Z(bounds.get("low",0))
      values=_int_candidate_add(values,low)
      values=_int_candidate_add(values,big.bigint_add(low,nt.Z(1)))
   } elif has_high {
      def high=nt.Z(bounds.get("high",0))
      values=_int_candidate_add(values,high)
      values=_int_candidate_add(values,big.bigint_sub(high,nt.Z(1)))
   }
   values
}

fn _int_try_seeded_model(dict constraints,int constraint_count,list names,
   str name,bigint value) dict {
   def seeded=_int_seed_equalities(constraints,constraint_count,true,
      dict().set(name,value))
   if seeded.get("conflict",false) { return {"found":false} }
   mut model=seeded.get("model",dict())
   mut i=0
   while i<names.len {
      def current=to_str(names[i])
      if !model.contains(current) { model=model.set(current,nt.Z(0)) }
      i+=1
   }
   _expressions_hold(constraints,constraint_count,model,false)?
   {"found":true,"model":model}:{"found":false}
}

fn _int_search(list names, int index, dict bounds_by_name, dict constraints,
   int constraint_count, dict model, dict state) dict {
   if state.get("found", false) || state.get("exhausted", false) { return state }
   def nodes = int(state.get("nodes", 0)) + 1
   state = state.set("nodes", nodes)
   if nodes > int(state.get("max_assignments", 1)) { return state.set("exhausted", true) }
   if index >= names.len {
      def visited = int(state.get("visited", 0)) + 1
      state = state.set("visited", visited)
      if visited > int(state.get("max_assignments", 1)) { return state.set("exhausted", true) }
      if !_expressions_hold(constraints, constraint_count, model, false) { return state }
      return state.set("found", true).set("model", model)
   }
   def name = to_str(names[index])
   def bounds = bounds_by_name.get(name, dict())
   mut value = nt.Z(bounds.get("low", 0))
   def high = nt.Z(bounds.get("high", 0))
   mut out = state
   while big.bigint_cmp(value, high) <= 0 && !out.get("found", false) && !out.get("exhausted", false) {
      out = _int_search(names, index + 1, bounds_by_name, constraints,
         constraint_count, model.set(name, value), out)
      value = big.bigint_add(value, nt.Z(1))
   }
   out
}

fn _solver_check_integer(dict solver, dict vars, dict int_vars, dict constraints,
   list all_names) dict {
   def constraint_count = int(constraints.get("n", 0))
   mut names = int_vars.keys()
   mut bounds_by_name = dict()
   def seeded = _int_seed_equalities(constraints, constraint_count)
   mut seeded_model = seeded.get("model", dict())
   if seeded.get("conflict", false) {
      return solver.set("result", "unsat").set("model", dict()).
      set("visited", 0).set("reason", "")
   }
   mut expression_constraints=true
   mut expression_index=0
   while expression_index<constraint_count {
      if constraints.get("c"+to_str(expression_index),dict()).get("kind","")!="expr" {
         expression_constraints=false
      }
      expression_index+=1
   }
   if expression_constraints {
      def candidate_seeded=_int_seed_equalities(constraints,constraint_count,true,
         _int_model_copy(seeded_model))
      if !candidate_seeded.get("conflict",false) {
         mut candidate_model=candidate_seeded.get("model",dict())
         mut candidate_index=0
         while candidate_index<names.len {
            def candidate_name=to_str(names[candidate_index])
            if !candidate_model.contains(candidate_name) {
               candidate_model=candidate_model.set(candidate_name,nt.Z(0))
            }
            candidate_index+=1
         }
         if _expressions_hold(constraints,constraint_count,candidate_model,false) {
            return solver.set("result","sat").set("model",candidate_model).
            set("visited",1).set("reason","")
         }
      }
   }
   ;; Try bound-derived seed values before rejecting a large Cartesian product.
   ;; Every returned model is checked against every original expression; these
   ;; candidates only prove SAT and never turn a failed probe into UNSAT.
   mut seed_name_index=0
   while seed_name_index<names.len&&seed_name_index<64 {
      def seed_name=to_str(names[seed_name_index])
      def values=_int_candidate_values(constraints,constraint_count,seed_name)
      mut value_index=0
      while value_index<values.len {
         def candidate=_int_try_seeded_model(constraints,constraint_count,
            names,seed_name,values[value_index])
         if candidate.get("found",false) {
            return solver.set("result","sat").
            set("model",candidate.get("model",dict())).
            set("visited",1).set("reason","")
         }
         value_index+=1
      }
      seed_name_index+=1
   }
   def max_assignments = max(1, int(solver.get("max_assignments", 1000000)))
   def max_big = nt.Z(max_assignments)
   mut product = nt.Z(1)
   mut has_open_domain = false
   mut i = 0
   while i < names.len {
      def name = to_str(names[i])
      mut bounds = {"has_low": false, "has_high": false}
      mut c = 0
      while c < constraint_count {
         def entry = constraints.get("c" + to_str(c), dict())
         if entry.get("kind", "") == "expr" {
            bounds = _int_collect_bound(bounds, entry.get("expr", dict()), name)
         }
         c += 1
      }
      if bounds.get("conflict",false) {
         return solver.set("result","unsat").set("model",dict()).
         set("visited",0).set("reason","")
      }
      def has_low = bounds.get("has_low", false)
      def has_high = bounds.get("has_high", false)
      mut low = has_low ? nt.Z(bounds.get("low", 0)) : nt.Z(0)
      mut high = has_high ? nt.Z(bounds.get("high", 0)) : nt.Z(0)
      if seeded_model.contains(name) {
         low = nt.Z(seeded_model.get(name, 0))
         high = low
      } elif !has_low || !has_high { has_open_domain = true }
      ;; Probe a small window around an open interval's nearest bound (or
      ;; zero). A satisfying assignment proves SAT; failure remains UNKNOWN
      ;; because a finite probe cannot prove an unbounded domain empty.
      def probe_radius=nt.Z(min(31,max_assignments-1))
      if !seeded_model.contains(name) {
         if !has_low && has_high { low=big.bigint_sub(high,probe_radius) }
         elif has_low && !has_high { high=big.bigint_add(low,probe_radius) }
         elif !has_low && !has_high {
            low=big.bigint_neg(probe_radius)
            high=probe_radius
         }
      }
      if big.bigint_cmp(low, high) > 0 {
         return solver.set("result", "unsat").set("model", dict()).
         set("visited", 0).set("reason", "")
      }
      def size = big.bigint_add(big.bigint_sub(high, low), nt.Z(1))
      if big.bigint_cmp(size, max_big) > 0 {
         return solver.set("result", "unknown").set("model", dict()).
         set("visited", 0).set("reason", "integer_domain_limit")
      }
      product = big.bigint_mul(product,size)
      if big.bigint_cmp(product,max_big)>0 {
         return solver.set("result","unknown").set("model",dict()).
         set("visited",0).set("reason","integer_assignment_limit")
      }
      bounds = bounds.set("low",low).set("high",high)
      bounds_by_name = bounds_by_name.set(name, bounds)
      i += 1
   }
   def initial = {"max_assignments": max_assignments, "nodes": 0,
      "visited": 0, "found": false, "exhausted": false, "model": dict()}
   def searched = _int_search(names, 0, bounds_by_name, constraints,
      constraint_count, seeded_model, initial)
   if searched.get("found", false) {
      return solver.set("result", "sat").set("model", searched.get("model", dict())).
      set("visited", searched.get("visited", 0)).set("reason", "")
   }
   if searched.get("exhausted", false) {
      return solver.set("result", "unknown").set("model", dict()).
      set("visited", searched.get("visited", 0)).set("reason", "integer_assignment_limit")
   }
   if has_open_domain {
      return solver.set("result", "unknown").set("model", dict()).
      set("visited", searched.get("visited", 0)).set("reason", "unbounded_integer_search_incomplete")
   }
   solver.set("result", "unsat").set("model", dict()).
   set("visited", searched.get("visited", 0)).set("reason", "")
}

fn _expr_variable_sorts(dict expression, int depth=0) dict {
   if depth > 256 { return {"int": false, "bv": false, "error": true} }
   def kind = to_str(expression.get("kind", ""))
   if kind == "int_var" { return {"int": true, "bv": false, "error": false} }
   if kind == "var" { return {"int": false, "bv": true, "error": false} }
   mut usage={"int":false,"bv":false,"error":false}
   if expression.contains("left") {
      def child=_expr_variable_sorts(expression.get("left",dict()),depth+1)
      usage=usage.set("int",usage.get("int",false)||child.get("int",false))
      .set("bv",usage.get("bv",false)||child.get("bv",false))
      .set("error",usage.get("error",false)||child.get("error",false))
   }
   if expression.contains("right") {
      def child=_expr_variable_sorts(expression.get("right",dict()),depth+1)
      usage=usage.set("int",usage.get("int",false)||child.get("int",false))
      .set("bv",usage.get("bv",false)||child.get("bv",false))
      .set("error",usage.get("error",false)||child.get("error",false))
   }
   if expression.contains("value") && is_dict(expression.get("value",dict())) {
      def child=_expr_variable_sorts(expression.get("value",dict()),depth+1)
      usage=usage.set("int",usage.get("int",false)||child.get("int",false))
      .set("bv",usage.get("bv",false)||child.get("bv",false))
      .set("error",usage.get("error",false)||child.get("error",false))
   }
   if expression.contains("condition") {
      def child=_expr_variable_sorts(expression.get("condition",dict()),depth+1)
      usage=usage.set("int",usage.get("int",false)||child.get("int",false))
      .set("bv",usage.get("bv",false)||child.get("bv",false))
      .set("error",usage.get("error",false)||child.get("error",false))
   }
   if expression.contains("when_true") {
      def child=_expr_variable_sorts(expression.get("when_true",dict()),depth+1)
      usage=usage.set("int",usage.get("int",false)||child.get("int",false))
      .set("bv",usage.get("bv",false)||child.get("bv",false))
      .set("error",usage.get("error",false)||child.get("error",false))
   }
   if expression.contains("when_false") {
      def child=_expr_variable_sorts(expression.get("when_false",dict()),depth+1)
      usage=usage.set("int",usage.get("int",false)||child.get("int",false))
      .set("bv",usage.get("bv",false)||child.get("bv",false))
      .set("error",usage.get("error",false)||child.get("error",false))
   }
   usage
}

fn _solver_check_mixed(dict solver, dict vars, dict int_vars, dict constraints) dict {
   def count=int(constraints.get("n",0))
   mut int_constraints={"n":0}
   mut bv_constraints={"n":0}
   mut i=0
   while i<count {
      def entry=constraints.get("c"+to_str(i),dict())
      def usage=_expr_variable_sorts(entry.get("expr",dict()))
      if usage.get("error",false) || (usage.get("int",false)&&usage.get("bv",false)) {
         return solver.set("result","unknown").set("model",dict()).
         set("visited",0).set("reason","mixed_sort_expression_unsupported")
      }
      def int_count=int(int_constraints.get("n",0))
      def bv_count=int(bv_constraints.get("n",0))
      if usage.get("int",false) || (!usage.get("bv",false) && int_vars.keys().len>0) {
         int_constraints=int_constraints.set("c"+to_str(int_count),entry).set("n",int_count+1)
      }
      if usage.get("bv",false) || (!usage.get("int",false) && vars.keys().len>int_vars.keys().len) {
         bv_constraints=bv_constraints.set("c"+to_str(bv_count),entry).set("n",bv_count+1)
      }
      i+=1
   }
   mut int_vars_subset=dict()
   mut int_values_subset=dict()
   def int_names=int_vars.keys()
   i=0
   while i<int_names.len {
      def name=to_str(int_names[i])
      int_vars_subset=int_vars_subset.set(name,int_vars.get(name,true))
      int_values_subset=int_values_subset.set(name,-1)
      i+=1
   }
   mut bv_vars_subset=dict()
   def all_names=vars.keys()
   i=0
   while i<all_names.len {
      def name=to_str(all_names[i])
      if int(vars.get(name,0))!=-1 { bv_vars_subset=bv_vars_subset.set(name,vars.get(name,0)) }
      i+=1
   }
   mut int_solver=dict()
   int_solver=int_solver.set("native",true).
   set("max_assignments",int(solver.get("max_assignments",1000000))).
   set("result","unknown").set("model",dict()).set("visited",0).
   set("_bool_branch_depth",int(solver.get("_bool_branch_depth",0))).
   set("_bool_branch_nodes",int(solver.get("_bool_branch_nodes",0))).
   set("vars",int_values_subset).set("int_vars",int_vars_subset).
   set("constraints",int_constraints)
   mut bv_solver=dict()
   bv_solver=bv_solver.set("native",true).
   set("max_assignments",int(solver.get("max_assignments",1000000))).
   set("result","unknown").set("model",dict()).set("visited",0).
   set("_bool_branch_depth",int(solver.get("_bool_branch_depth",0))).
   set("_bool_branch_nodes",int(solver.get("_bool_branch_nodes",0))).
   set("vars",bv_vars_subset).set("int_vars",dict()).
   set("constraints",bv_constraints)
   def int_result=native_solver_check(int_solver)
   def bv_result=native_solver_check(bv_solver)
   def int_status=to_str(int_result.get("result","unknown"))
   def bv_status=to_str(bv_result.get("result","unknown"))
   if int_status=="unsat" || bv_status=="unsat" {
      return solver.set("result","unsat").set("model",dict()).
      set("visited",int(int_result.get("visited",0))+int(bv_result.get("visited",0))).set("reason","")
   }
   if int_status!="sat" || bv_status!="sat" {
      def reason=int_status!="sat"?to_str(int_result.get("reason","mixed_integer_unknown")):
      to_str(bv_result.get("reason","mixed_bitvector_unknown"))
      return solver.set("result","unknown").set("model",dict()).
      set("visited",int(int_result.get("visited",0))+int(bv_result.get("visited",0))).set("reason",reason)
   }
   mut model=int_result.get("model",dict())
   def bv_model=bv_result.get("model",dict())
   def bv_names=bv_model.keys()
   i=0
   while i<bv_names.len { model=model.set(bv_names[i],bv_model.get(bv_names[i],0)) i+=1 }
   solver.set("result","sat").set("model",model).
   set("visited",int(int_result.get("visited",0))+int(bv_result.get("visited",0))).set("reason","")
}

fn _solver_find_bool_or(dict constraints) int {
   def count=int(constraints.get("n",0))
   mut i=0
   while i<count {
      def entry=constraints.get("c"+to_str(i),dict())
      if entry.get("kind","")=="expr" &&
      entry.get("expr",dict()).get("kind","")=="bool_or" { return i }
      i+=1
   }
   -1
}

fn _solver_append_flat_expr(dict constraints, dict expression, int depth=0) dict {
   if depth>256 { return constraints.set("error","expression_depth_limit") }
   if expression.get("kind","")=="bool_and" {
      constraints=_solver_append_flat_expr(constraints,expression.get("left",dict()),depth+1)
      if constraints.contains("error") { return constraints }
      return _solver_append_flat_expr(constraints,expression.get("right",dict()),depth+1)
   }
   def count=int(constraints.get("n",0))
   constraints.set("c"+to_str(count),{"kind":"expr","expr":expression}).set("n",count+1)
}

fn _solver_replace_constraint(dict solver, int index, dict expression, int branch_depth) dict {
   def old=solver.get("constraints",{"n":0})
   def count=int(old.get("n",0))
   mut constraints={"n":0}
   mut i=0
   while i<count {
      def entry=old.get("c"+to_str(i),dict())
      if i==index {
         constraints=_solver_append_flat_expr(constraints,expression)
      } elif entry.get("kind","")=="expr" {
         constraints=_solver_append_flat_expr(constraints,entry.get("expr",dict()))
      } else {
         def next_count=int(constraints.get("n",0))
         constraints=constraints.set("c"+to_str(next_count),entry).set("n",next_count+1)
      }
      i+=1
   }
   mut branch=dict()
   def branch_max_assignments=int(solver.get("max_assignments",1000000))
   def branch_nodes=int(solver.get("_bool_branch_nodes",0))
   branch=branch.set("native",true).
   set("vars",solver.get("vars",dict())).
   set("int_vars",solver.get("int_vars",dict())).
   set("constraints",constraints).
   set("max_assignments",branch_max_assignments).
   set("_bool_branch_depth",branch_depth).
   set("_bool_branch_nodes",branch_nodes).
   set("result","unknown").set("model",dict()).set("visited",0)
   branch
}

fn _solver_check_bool_or(dict solver, dict constraints, int index) dict {
   def entry=constraints.get("c"+to_str(index),dict())
   def expression=entry.get("expr",dict())
   def depth=int(solver.get("_bool_branch_depth",0))
   def nodes=int(solver.get("_bool_branch_nodes",0))+1
   def max_nodes=max(1,int(solver.get("max_assignments",1000000)))
   if depth>=128 || nodes>max_nodes {
      return solver.set("result","unknown").set("model",dict()).
      set("reason","boolean_branch_limit")
   }
   solver=solver.set("_bool_branch_nodes",nodes)
   def left_solver=_solver_replace_constraint(solver,index,expression.get("left",dict()),depth+1)
   def left=native_solver_check(left_solver)
   def left_nodes=int(left.get("_bool_branch_nodes",nodes))
   if to_str(left.get("result","unknown"))=="sat" {
      return solver.set("result","sat").set("model",left.get("model",dict())).
      set("visited",int(left.get("visited",0))).
      set("_bool_branch_nodes",left_nodes).set("reason","")
   }
   if left_nodes>=max_nodes {
      return solver.set("result","unknown").set("model",dict()).
      set("visited",int(left.get("visited",0))).
      set("_bool_branch_nodes",left_nodes).set("reason","boolean_branch_limit")
   }
   def right_solver=_solver_replace_constraint(
      solver.set("_bool_branch_nodes",left_nodes),index,
      expression.get("right",dict()),depth+1)
   def right=native_solver_check(right_solver)
   def right_nodes=int(right.get("_bool_branch_nodes",left_nodes))
   if to_str(right.get("result","unknown"))=="sat" {
      return solver.set("result","sat").set("model",right.get("model",dict())).
      set("visited",int(left.get("visited",0))+int(right.get("visited",0))).
      set("_bool_branch_nodes",right_nodes).set("reason","")
   }
   if to_str(left.get("result","unknown"))=="unsat"&&
   to_str(right.get("result","unknown"))=="unsat" {
      return solver.set("result","unsat").set("model",dict()).
      set("visited",int(left.get("visited",0))+int(right.get("visited",0))).
      set("_bool_branch_nodes",right_nodes).set("reason","")
   }
   def reason=to_str(left.get("result","unknown"))!="unsat"?
   to_str(left.get("reason","boolean_branch_incomplete")):
   to_str(right.get("reason","boolean_branch_incomplete"))
   solver.set("result","unknown").set("model",dict()).
   set("visited",int(left.get("visited",0))+int(right.get("visited",0))).
   set("_bool_branch_nodes",right_nodes).set("reason",reason)
}

fn _affine_bv_coeff(dict expr, str name, int bits, int depth=0) dict {
   "Normalize a small linear BV term as(a*x + b) modulo 2^bits.
   Nonlinear products and all unrecognized operators are not supported."
   if depth>128 || int(expr.get("bits",0))!=bits { return {"ok":false} }
   def kind=to_str(expr.get("kind",""))
   def mask=(1<<bits)-1
   if kind=="const" {
      return {"ok":true,"a":0,"b":int(expr.get("value",0))&mask}
   }
   if kind=="var" {
      if to_str(expr.get("name",""))!=name { return {"ok":false} }
      return {"ok":true,"a":1,"b":0}
   }
   if kind!="add" && kind!="sub" && kind!="mul" {
      return {"ok":false}
   }
   def left=_affine_bv_coeff(expr.get("left",dict()),name,bits,depth+1)
   if !left.get("ok",false) { return left }
   def right=_affine_bv_coeff(expr.get("right",dict()),name,bits,depth+1)
   if !right.get("ok",false) { return right }
   def la=int(left.get("a",0))
   def lb=int(left.get("b",0))
   def ra=int(right.get("a",0))
   def rb=int(right.get("b",0))
   if kind=="add" {
      return {"ok":true,"a":(la+ra)&mask,"b":(lb+rb)&mask}
   }
   if kind=="sub" {
      return {"ok":true,"a":(la-ra)&mask,"b":(lb-rb)&mask}
   }
   if la!=0 && ra!=0 { return {"ok":false} }
   {"ok":true,"a":(la*rb+ra*lb)&mask,"b":(lb*rb)&mask}
}

fn _solver_check_affine_bits(dict solver, dict constraints, str name, int bits) dict {
   "Complete finite solver for one small affine BV with bit observations.
   A SAT candidate is checked against the actual AST, and UNSAT requires
   examining every possible seed ; if a search budget expires, say UNKNOWN."
   def n=int(constraints.get("n",0))
   if n<8 || n>128 || bits<=0 || bits>12 { return {"supported":false} }
   mut list<dict> tests=[]
   mut int i=0
   while i<n {
      def entry=constraints.get("c"+to_str(i),dict())
      if to_str(entry.get("kind",""))!="expr" { return {"supported":false} }
      def assertion=entry.get("expr",dict())
      if to_str(assertion.get("kind",""))!="eq" ||
      to_str(assertion.get("sort",""))!="bool" {
         return {"supported":false}
      }
      def left=assertion.get("left",dict())
      def right=assertion.get("right",dict())
      def left_const=to_str(left.get("kind",""))=="const"
      def right_const=to_str(right.get("kind",""))=="const"
      if left_const==right_const { return {"supported":false} }
      def observed=left_const?left:right
      def extracted=left_const?right:left
      if to_str(extracted.get("kind",""))!="extract" ||
      int(extracted.get("bits",0))!=int(observed.get("bits",0)) {
         return {"supported":false}
      }
      def high=int(extracted.get("high",-1))
      def low=int(extracted.get("low",-1))
      if low<0 || high<low || high>=bits { return {"supported":false} }
      def coeff=_affine_bv_coeff(extracted.get("value",dict()),name,bits)
      if !coeff.get("ok",false) { return {"supported":false} }
      tests=tests.append({"a":int(coeff.get("a",0)),
            "b":int(coeff.get("b",0)),"low":low,"mask":(1<<(high-low+1))-1,
            "want":int(observed.get("value",0))})
      i+=1
   }
   def mask=(1<<bits)-1
   def max_nodes=max(1,int(solver.get("max_assignments",1000000)))
   mut int candidate=0
   while candidate<=mask && candidate<max_nodes {
      mut bool matches=true
      i=0
      while i<tests.len && matches {
         def test=tests[i]
         def value=(int(test.get("a",0))*candidate+int(test.get("b",0)))&mask
         matches=((value>>int(test.get("low",0)))&int(test.get("mask",0)))==
         int(test.get("want",0))
         i+=1
      }
      if matches {
         def model=dict().set(name,candidate)
         if _expressions_hold(constraints,n,model,false) {
            return {"supported":true,"state":solver.set("result","sat").
               set("model",model).set("visited",candidate+1).set("reason","").
               set("engine","nytrix-native-affine-qfbv")}
         }
         ;; A rejected candidate must not make us conclude UNSAT if our
         ;; affine recognizer was wrong. Let the generic solver decide.
         return {"supported":false}
      }
      candidate+=1
   }
   if candidate<=mask {
      return {"supported":true,"state":solver.set("result","unknown").
         set("model",dict()).set("visited",candidate).set("reason","assignment_limit").
         set("engine","nytrix-native-affine-qfbv")}
   }
   {"supported":true,"state":solver.set("result","unsat").
      set("model",dict()).set("visited",candidate).set("reason","").
      set("engine","nytrix-native-affine-qfbv")}
}

fn _solver_check_inner(dict solver) dict {
   solver=solver.set("engine","nytrix-native-finite-domain")
   if solver.contains("error") {
      solver = solver.set("result", "unknown")
      return solver.set("reason", to_str(solver.get("error", "invalid_solver_state")))
   }
   def vars = solver.get("vars", dict())
   def int_vars = solver.get("int_vars", dict())
   def constraints = solver.get("constraints", {"n": 0})
   def names = vars.keys()
   if names.len==1 && int_vars.keys().len==0 &&
   solver.get("bool_vars",dict()).keys().len==0 {
      def name=to_str(names[0])
      def affine=_solver_check_affine_bits(solver,constraints,name,
         int(vars.get(name,0)))
      if affine.get("supported",false) { return affine.get("state",solver) }
   }
   def bool_or_index=_solver_find_bool_or(constraints)
   if bool_or_index>=0 { return _solver_check_bool_or(solver,constraints,bool_or_index) }
   if int_vars.keys().len > 0 {
      if names.len != int_vars.keys().len {
         return _solver_check_mixed(solver,vars,int_vars,constraints)
      }
      return _solver_check_integer(solver, vars, int_vars, constraints, names)
   }
   mut has_wide_var = false
   mut wide_i = 0
   while wide_i < names.len {
      if int(vars.get(names[wide_i], 0)) > 62 { has_wide_var = true }
      wide_i += 1
   }
   if has_wide_var { return _solver_check_wide(solver, vars, constraints, names) }
   mut domains = dict()
   mut i = 0
   while i < names.len {
      def bits = int(vars.get(names[i], 0))
      if bits <= 0 || bits > 62 {
         solver = solver.set("result", "unknown")
         return solver.set("reason", "unsupported_variable_width")
      }
      def domain = _domain(constraints, int(constraints.get("n", 0)), names[i], bits)
      if domain.get("empty", false) {
         solver = solver.set("result", "unsat")
         return solver.set("reason", "")
      }
      domains = domains.set(names[i], domain)
      i += 1
   }
   domains = _propagate(vars, domains, constraints, int(constraints.get("n", 0)))
   if domains.get("_unsat", false) {
      solver = solver.set("result", "unsat")
      solver = solver.set("visited", 0)
      return solver.set("reason", "")
   }
   if !_partial_global_possible(vars, constraints, int(constraints.get("n", 0)), domains, dict()) {
      solver = solver.set("result", "unsat")
      solver = solver.set("visited", 0)
      return solver.set("reason", "")
   }
   domains = domains.set("_unsat", false)
   def search_names = _search_order(names, domains)
   def initial = {"max_assignments": int(solver.get("max_assignments", 1000000)),
      "nodes": 0, "visited": 0, "found": false, "exhausted": false, "model": dict()}
   def result = _search(search_names, 0, vars, domains, constraints, int(constraints.get("n", 0)), dict(), initial)
   if result.get("found", false) {
      solver = solver.set("result", "sat")
      solver = solver.set("model", result.get("model", dict()))
      solver = solver.set("visited", result.get("visited", 0))
      return solver.set("reason", "")
   }
   if result.get("exhausted", false) {
      solver = solver.set("result", "unknown")
      solver = solver.set("visited", result.get("visited", 0))
      return solver.set("reason", "assignment_limit")
   }
   solver = solver.set("result", "unsat")
   solver = solver.set("model", dict())
   solver = solver.set("visited", result.get("visited", 0))
   solver.set("reason", "")
}

fn native_solver_check(dict solver) dict {
   def assumptions = solver.get("assumptions", [])
   if assumptions.len == 0 {
      ;; Prefer the iterative CDCL + bit-blasting engine for supported
      ;; Boolean/QF_BV queries; retain the finite-domain engine as fallback
      ;; for integers, wide bitvectors, and unsupported operators.
      def boolean_result = _native_boolean_sat(solver)
      if boolean_result.get("supported", false) {
         return boolean_result.get("state", solver)
      }
      return _solver_check_inner(solver)
   }
   def original_constraints = solver.get("constraints", {"n": 0})
   ;; Dict values are reference-backed; clone before adding temporary query
   ;; constraints so check-assumptions never asserts them on the base solver.
   mut constraints = dict_clone(original_constraints)
   mut int i = 0
   while i < assumptions.len {
      def assumption=assumptions[i]
      if int(assumption.get("bits",0))!=1 || to_str(assumption.get("sort",""))!="bool" {
         return solver.set("result","unknown").set("model",dict()).
         set("reason","check_assumption_must_be_boolean").set("assumptions",[])
      }
      solver=_expr_register_vars(solver,assumption)
      if solver.contains("error") {
         return solver.set("result","unknown").set("model",dict()).
         set("reason",to_str(solver.get("error","invalid_check_assumption"))).
         set("assumptions",[])
      }
      constraints = _solver_append_flat_expr(constraints, assumption)
      if constraints.contains("error") {
         return solver.set("result", "unknown").set("model",dict()).set("reason",
            to_str(constraints.get("error", "invalid_check_assumption"))).
         set("assumptions",[])
      }
      i += 1
   }
   def query_solver = dict_clone(solver).set("constraints", constraints).set("assumptions", [])
   def boolean_result = _native_boolean_sat(query_solver)
   def checked = boolean_result.get("supported", false) ?
      boolean_result.get("state", query_solver) : _solver_check_inner(query_solver)
   solver.set("result", checked.get("result", "unknown")).
   set("model", checked.get("model", dict())).
   set("visited", checked.get("visited", 0)).
   set("reason", checked.get("reason", "")).
   set("_bool_branch_nodes", checked.get("_bool_branch_nodes", 0)).
   set("assumptions",[]).delete("_check_version")
}

fn native_solver_check_assumptions(dict solver,list assumptions) dict {
   native_solver_check(solver.set("assumptions",assumptions))
}

fn solver_model(dict solver) dict { solver.get("model", dict()) }

;; Embedded Boolean/QF_BV SAT implementation.
fn sat_solver_new(int variable_count) dict {
   if variable_count < 0 { return {"ok":false,"reason":"negative_variable_count"} }
   mut list<list<int>> watchers=[]
   mut int slot_count=variable_count*2+2
   mut int i=0
   while i<slot_count {
      watchers=watchers.append([])
      i+=1
   }
   {"ok":true,"variables":variable_count,"clauses":[],"watchers":watchers,"watch_positions":[],
      "status":"unknown","model":[],"decisions":0,"conflicts":0}
}

fn sat_solver_variable_count(dict solver) int { int(solver.get("variables",0)) }

fn sat_solver_clause_count(dict solver) int { solver.get("clauses",[]).len }

fn sat__sat_literal_value(list<int> assignment,int literal) int {
   def variable=int(abs(literal))
   if variable<=0||variable>=assignment.len { return -1 }
   def value=assignment[variable]
   if value==0 { return 0 }
   (literal>0?value:-value)
}

fn sat__sat_watch_slot(int literal) int {
   def variable=int(abs(literal))
   literal>0?variable*2:variable*2+1
}

fn sat__sat_grow_watchers(any initial,int variables) any {
   def needed=variables*2+2
   if initial.len>=needed { return initial }
   mut any watchers=initial
   while watchers.len<needed {
      watchers=append(watchers,[])
   }
   watchers
}

fn sat__sat_copy_ints(list<int> values) list<int> {
   mut list<int> copied=[]
   mut i=0
   while i<values.len {
      copied=copied.append(int(values[i]))
      i+=1
   }
   copied
}

fn sat__sat_copy_int_lists(list<list<int>> values) list<list<int>> {
   mut list<list<int>> copied=[]
   mut i=0
   while i<values.len {
      copied=copied.append(sat__sat_copy_ints(values[i]))
      i+=1
   }
   copied
}

fn sat_solver_add_clause(dict solver,list<int> literals) dict {
   sat__sat_add_clause(solver,literals,false)
}

fn sat__sat_add_clause(dict solver,list<int> literals,bool private_builder) dict {
   if !solver.get("ok",false) { return solver }
   mut list<int> normalized=[]
   mut bool tautology=false
   mut i=0
   while i<literals.len {
      def literal=literals[i]
      def variable=int(abs(literal))
      if literal==0||variable<=0||variable>int(solver.get("variables",0)) {
         return dict_clone(solver).set("ok",false).set("reason","literal_out_of_range")
      }
      mut duplicate=false
      mut j=0
      def opposite=0-literal
      while j<normalized.len {
         if normalized[j]==literal { duplicate=true }
         elif normalized[j]==opposite { tautology=true }
         j+=1
      }
      if !duplicate { normalized=normalized.append(literal) }
      i+=1
   }
   if tautology { return solver }
   mut list<list<int>> clauses=solver.get("clauses",[])
   mut list<list<int>> positions=solver.get("watch_positions",[])
   mut list<list<int>> watchers=solver.get("watchers",[])
   mut list<int> deleted=solver.get("deleted",[])
   if deleted.len<clauses.len { deleted=sat__sat_cdcl_fill_ints(clauses.len,0) }
   ;; The bit blaster owns its CNF until solving begins. Public callers can
   ;; retain earlier solver values, so their clause and watch lists need copies.
   if !private_builder {
      clauses=sat__sat_copy_int_lists(clauses)
      positions=sat__sat_copy_int_lists(positions)
      watchers=sat__sat_copy_int_lists(watchers)
      deleted=sat__sat_copy_ints(deleted)
   }
   watchers=sat__sat_grow_watchers(watchers,int(solver.get("variables",0)))
   def clause_id=clauses.len
   clauses=clauses.append(normalized)
   deleted=deleted.append(0)
   if normalized.len==0 {
      positions=positions.append([0,0])
   } elif normalized.len==1 {
      positions=positions.append([0,0])
   } else {
      positions=positions.append([0,1])
   }
   if normalized.len>0 {
      def first_slot=sat__sat_watch_slot(int(normalized[0]))
      mut list<int> first_watch=watchers[first_slot]
      if !private_builder { first_watch=sat__sat_copy_ints(first_watch) }
      first_watch=first_watch.append(clause_id)
      watchers[first_slot]=first_watch
      if normalized.len>1 {
         def second_slot=sat__sat_watch_slot(int(normalized[1]))
         mut list<int> second_watch=watchers[second_slot]
         if !private_builder { second_watch=sat__sat_copy_ints(second_watch) }
         second_watch=second_watch.append(clause_id)
         watchers[second_slot]=second_watch
      }
   }
   mut dict updated=solver
   if !private_builder { updated=dict_clone(solver) }
   updated=updated.set("clauses",clauses)
   updated=updated.set("watch_positions",positions)
   updated=updated.set("watchers",watchers)
   updated=updated.set("deleted",deleted)
   return updated
}

fn sat__sat_variable_activities(list<list<int>> clauses,int variables) list<int> {
   mut list<int> activities=[]
   mut int variable=0
   while variable<=variables { activities=activities.append(0) variable+=1 }
   mut int clause_index=0
   while clause_index<clauses.len {
      def clause=clauses[clause_index]
      mut int literal_index=0
      while literal_index<clause.len {
         def id=int(abs(clause[literal_index]))
         if id>0&&id<activities.len { activities[id]=activities[id]+1 }
         literal_index+=1
      }
      clause_index+=1
   }
   activities
}

fn sat__sat_model_satisfies(list<list<int>> clauses,list<int> model) bool {
   mut int ci=0
   while ci<clauses.len {
      def clause=clauses[ci]
      mut bool satisfied=false
      mut int li=0
      while li<clause.len {
         if sat__sat_literal_value(model,int(clause[li]))==1 {
            satisfied=true
            break
         }
         li+=1
      }
      if !satisfied { return false }
      ci+=1
   }
   true
}

;; The native SAT core is an iterative CDCL solver:
;;   * two-watched literals with compact literal-indexed watcher slots
;;   * first-UIP conflict analysis with sound clause learning
;;   * VSIDS activity with decay and overflow rescaling
;;   * phase saving and non-chronological backtracking
;;   * geometric restarts and periodic learned-clause reduction
;; Every SAT result is verified against the full clause database before it
;; is returned; every public solver value is treated as immutable input.

fn sat__sat_cdcl_fill_ints(int count,int value) list<int> {
   mut list<int> values=[]
   mut int i=0
   while i<count {
      values=values.append(value)
      i+=1
   }
   values
}

fn sat__sat_cdcl_fill_floats(int count,float value) list<float> {
   mut list<float> values=[]
   mut int i=0
   while i<count {
      values=values.append(value)
      i+=1
   }
   values
}

fn sat__sat_cdcl_prefix_ints(list<int> values,int count) list<int> {
   mut list<int> copied=[]
   mut int i=0
   def limit=count<values.len?count:values.len
   while i<limit {
      copied=copied.append(int(values[i]))
      i+=1
   }
   copied
}

fn sat__sat_cdcl_enqueue(dict state,int literal,int reason) dict {
   mut list<int> assignment=state.get("assignment",[])
   def variable=int(abs(literal))
   if variable<=0||variable>=assignment.len {
      return state.set("enqueue_conflict",true)
   }
   def wanted=literal>0?1:-1
   def current=int(assignment[variable])
   if current==wanted { return state.set("enqueue_conflict",false) }
   if current==(0-wanted) { return state.set("enqueue_conflict",true) }
   assignment[variable]=wanted
   mut list<int> trail=state.get("trail",[])
   trail=trail.append(literal)
   mut list<int> levels=state.get("var_level",[])
   mut list<int> reasons=state.get("var_reason",[])
   levels[variable]=int(state.get("decision_level",0))
   reasons[variable]=reason
   state=state.set("assignment",assignment)
   state=state.set("trail",trail)
   state=state.set("var_level",levels)
   state=state.set("var_reason",reasons)
   state=state.set("enqueue_conflict",false)
}

fn sat__sat_cdcl_propagate(dict initial) dict {
   mut dict state=initial.set("conflict_clause",-1).set("enqueue_conflict",false)
   def list<list<int>> clauses=state.get("clauses",[])
   def list<int> deleted=state.get("deleted",[])
   mut list<list<int>> watchers=state.get("watchers",[])
   mut list<list<int>> positions=state.get("watch_positions",[])
   mut list<int> assignment=state.get("assignment",[])
   mut list<int> trail=state.get("trail",[])
   mut int qhead=int(state.get("qhead",0))
   while qhead<trail.len {
      def true_literal=int(trail[qhead])
      def false_literal=0-true_literal
      def false_slot=sat__sat_watch_slot(false_literal)
      mut list<int> watch_list=watchers[false_slot]
      mut list<int> retained=[]
      mut int wi=0
      mut bool conflict=false
      while wi<watch_list.len && !conflict {
         def clause_id=int(watch_list[wi])
         if clause_id<deleted.len && int(deleted[clause_id])!=0 {
            wi+=1
            continue
         }
         def list<int> clause=clauses[clause_id]
         def list<int> pair=positions[clause_id]
         def pos0=int(pair[0])
         def pos1=int(pair[1])
         mut int false_pos=pos0
         mut int other_pos=pos1
         if int(clause[pos0])!=false_literal {
            false_pos=pos1
            other_pos=pos0
         }
         def other_literal=int(clause[other_pos])
         def other_value=sat__sat_literal_value(assignment,other_literal)
         if other_value==1 {
            retained=retained.append(clause_id)
         } else {
            mut int replacement=-1
            mut int ci=0
            while ci<clause.len && replacement<0 {
               if ci!=false_pos && ci!=other_pos &&
               sat__sat_literal_value(assignment,int(clause[ci]))!=-1 {
                  replacement=ci
               }
               ci+=1
            }
            if replacement>=0 {
               if false_pos==pos0 { positions[clause_id]=[replacement,pos1] }
               else { positions[clause_id]=[pos0,replacement] }
               def replacement_slot=sat__sat_watch_slot(int(clause[replacement]))
               mut list<int> new_watch=watchers[replacement_slot]
               new_watch=new_watch.append(clause_id)
               watchers[replacement_slot]=new_watch
            } else {
               retained=retained.append(clause_id)
               if other_value==-1 {
                  state=state.set("conflict_clause",clause_id)
                  conflict=true
               } else {
                  state=sat__sat_cdcl_enqueue(state,other_literal,clause_id)
                  assignment=state.get("assignment",[])
                  trail=state.get("trail",[])
                  if state.get("enqueue_conflict",false) {
                     state=state.set("conflict_clause",clause_id)
                     conflict=true
                  }
               }
            }
         }
         wi+=1
      }
      if conflict {
         while wi<watch_list.len {
            retained=retained.append(int(watch_list[wi]))
            wi+=1
         }
      }
      watchers[false_slot]=retained
      if conflict {
         state=state.set("watchers",watchers)
         state=state.set("watch_positions",positions)
         state=state.set("trail",trail)
         return state.set("qhead",qhead)
      }
      qhead+=1
      trail=state.get("trail",[])
   }
   state=state.set("watchers",watchers)
   state=state.set("watch_positions",positions)
   state=state.set("trail",trail)
   state.set("qhead",qhead)
}

fn sat__sat_cdcl_analyze(dict initial,int conflict_id) dict {
   mut dict state=initial
   def list<list<int>> clauses=state.get("clauses",[])
   def list<int> levels=state.get("var_level",[])
   def list<int> reasons=state.get("var_reason",[])
   def list<int> trail=state.get("trail",[])
   def current_level=int(state.get("decision_level",0))
   mut list<int> seen=state.get("seen",[])
   mut list<float> activity=state.get("activity",[])
   mut float variable_increment=float(state.get("var_inc",1.0))
   mut list<int> learned=[0]
   mut int path_count=0
   mut int p=0
   mut int index=trail.len-1
   mut int clause_id=conflict_id
   mut int skip_var=0
   mut bool resolved=false
   while !resolved {
      def list<int> clause=clauses[clause_id]
      mut int li=0
      while li<clause.len {
         def literal=int(clause[li])
         def variable=int(abs(literal))
         if variable!=skip_var && int(seen[variable])==0 &&
         int(levels[variable])>0 {
            seen[variable]=1
            if variable>0 && variable<activity.len {
               activity[variable]=float(activity[variable])+variable_increment
            }
            if int(levels[variable])==current_level {
               path_count+=1
            } else {
               learned=learned.append(literal)
            }
         }
         li+=1
      }
      mut int found=-1
      while index>=0 {
         def trail_var=int(abs(int(trail[index])))
         if int(seen[trail_var])==1 {
            found=trail_var
            break
         }
         index-=1
      }
      if found<0 {
         resolved=true
      } else {
         p=int(trail[index])
         index-=1
         seen[found]=0
         path_count-=1
         if path_count<=0 {
            resolved=true
         } else {
            def reason=int(reasons[found])
            if reason<0 {
               resolved=true
            } else {
               clause_id=reason
               skip_var=found
            }
         }
      }
   }
   if p!=0 { learned[0]=0-p }
   mut int ri=1
   while ri<learned.len {
      def v=int(abs(int(learned[ri])))
      seen[v]=0
      ri+=1
   }
   mut int backtrack_level=0
   if learned.len>1 {
      mut int max_index=1
      mut int max_level=int(levels[int(abs(int(learned[1])))])
      mut int j=2
      while j<learned.len {
         def lv=int(levels[int(abs(int(learned[j])))])
         if lv>max_level {
            max_level=lv
            max_index=j
         }
         j+=1
      }
      def swapped=int(learned[1])
      learned[1]=int(learned[max_index])
      learned[max_index]=swapped
      backtrack_level=max_level
   }
   variable_increment=variable_increment*1.05
   if variable_increment>1000000000.0 {
      mut int ai=0
      while ai<activity.len {
         activity[ai]=float(activity[ai])*0.000000001
         ai+=1
      }
      variable_increment=variable_increment*0.000000001
   }
   state=state.set("activity",activity).set("var_inc",variable_increment)
   state.set("learned_clause",learned).set("backtrack_level",backtrack_level)
}

fn sat__sat_cdcl_backtrack(dict initial,int target_level) dict {
   mut dict state=initial
   def current=int(state.get("decision_level",0))
   if current<=target_level { return state }
   def list<int> trail=state.get("trail",[])
   def list<int> level_starts=state.get("trail_lim",[])
   mut list<int> assignment=state.get("assignment",[])
   mut list<int> levels=state.get("var_level",[])
   mut list<int> reasons=state.get("var_reason",[])
   mut list<int> phase=state.get("phase",[])
   mut int keep=trail.len
   if target_level<level_starts.len {
      keep=int(level_starts[target_level])
   }
   ;; Unassign only the suffix above the target level; scanning the trail
   ;; is proportional to work undone instead of the total variable count.
   mut int trail_index=trail.len-1
   while trail_index>=keep {
      def variable=int(abs(int(trail[trail_index])))
      if variable<assignment.len {
         if int(assignment[variable])!=0 {
            if variable<phase.len { phase[variable]=int(assignment[variable]) }
            assignment[variable]=0
         }
         levels[variable]=0
         reasons[variable]=-1
      }
      trail_index-=1
   }
   state=state.set("trail",sat__sat_cdcl_prefix_ints(trail,keep))
   state=state.set("trail_lim",sat__sat_cdcl_prefix_ints(level_starts,target_level))
   state=state.set("assignment",assignment)
   state=state.set("var_level",levels)
   state=state.set("var_reason",reasons)
   state=state.set("phase",phase)
   state=state.set("decision_level",target_level)
   state.set("qhead",keep)
}

fn sat__sat_cdcl_choose_literal(dict state) int {
   def assignment=state.get("assignment",[])
   def activity=state.get("activity",[])
   def phase=state.get("phase",[])
   mut int selected=0
   mut float selected_activity=0.0
   mut int variable=1
   while variable<assignment.len {
      if int(assignment[variable])==0 {
         def act=variable<activity.len?float(activity[variable]):0.0
         if act>selected_activity && act>0.0 {
            selected=variable
            selected_activity=act
         }
      }
      variable+=1
   }
   if selected==0 { return 0 }
   if selected<phase.len && int(phase[selected])==1 { return selected }
   0-selected
}

fn sat__sat_cdcl_compact(dict initial) dict {
   "Rebuild clause storage, watchers, and reason ids after reducing the
   learned clause database."
   mut dict state=initial
   def list<list<int>> old_clauses=state.get("clauses",[])
   def list<int> old_deleted=state.get("deleted",[])
   def list<list<int>> old_positions=state.get("watch_positions",[])
   mut list<int> mapping=sat__sat_cdcl_fill_ints(old_clauses.len,-1)
   mut list<list<int>> clauses=[]
   mut list<list<int>> positions=[]
   mut int new_id=0
   mut int old_id=0
   while old_id<old_clauses.len {
      if old_id>=old_deleted.len || int(old_deleted[old_id])==0 {
         mapping[old_id]=new_id
         clauses=clauses.append(old_clauses[old_id])
         positions=positions.append(old_positions[old_id])
         new_id+=1
      }
      old_id+=1
   }
   def list<int> old_reasons=state.get("var_reason",[])
   mut list<int> reasons=sat__sat_cdcl_fill_ints(old_reasons.len,-1)
   mut int vi=1
   while vi<old_reasons.len {
      def reason=int(old_reasons[vi])
      if reason>=0 && reason<mapping.len {
         reasons[vi]=int(mapping[reason])
      }
      vi+=1
   }
   def old_learned=state.get("learned_ids",[])
   mut list<int> learned_ids=[]
   mut int li=0
   while li<old_learned.len {
      def old_learned_id=int(old_learned[li])
      if old_learned_id>=0 && old_learned_id<mapping.len &&
      int(mapping[old_learned_id])>=0 {
         learned_ids=learned_ids.append(int(mapping[old_learned_id]))
      }
      li+=1
   }
   def variables=int(state.get("variables",0))
   mut list<list<int>> watchers=sat__sat_grow_watchers([],variables)
   mut int ci=0
   while ci<clauses.len {
      def clause=clauses[ci]
      if clause.len>0 {
         def first_slot=sat__sat_watch_slot(int(clause[0]))
         mut list<int> first_watch=watchers[first_slot]
         first_watch=first_watch.append(ci)
         watchers[first_slot]=first_watch
      }
      if clause.len>1 {
         def second_slot=sat__sat_watch_slot(int(clause[1]))
         mut list<int> second_watch=watchers[second_slot]
         second_watch=second_watch.append(ci)
         watchers[second_slot]=second_watch
      }
      ci+=1
   }
   state=state.set("clauses",clauses)
   state=state.set("watch_positions",positions)
   state=state.set("watchers",watchers)
   state=state.set("deleted",sat__sat_cdcl_fill_ints(clauses.len,0))
   state=state.set("var_reason",reasons)
   state=state.set("learned_ids",learned_ids)
   return state.set("conflict_clause",-1)
}

fn sat__sat_cdcl_reduce(dict initial) dict {
   mut dict state=initial
   def list<list<int>> clauses=state.get("clauses",[])
   def list<int> deleted=state.get("deleted",[])
   def learned_ids=state.get("learned_ids",[])
   mut list<int> locked=sat__sat_cdcl_fill_ints(clauses.len,0)
   def assignment=state.get("assignment",[])
   def reasons=state.get("var_reason",[])
   mut int vi=1
   while vi<assignment.len {
      if int(assignment[vi])!=0 && vi<reasons.len {
         def reason=int(reasons[vi])
         if reason>=0 && reason<locked.len { locked[reason]=1 }
      }
      vi+=1
   }
   mut int candidates=0
   mut int li=0
   while li<learned_ids.len {
      def id=int(learned_ids[li])
      if id>=0 && id<clauses.len && (id>=deleted.len || int(deleted[id])==0) &&
      clauses[id].len>3 && int(locked[id])==0 {
         candidates+=1
      }
      li+=1
   }
   mut int quota=candidates/2
   if quota<1 && candidates>0 { quota=1 }
   mut list<int> next_deleted=[]
   mut int di=0
   while di<clauses.len {
      next_deleted=next_deleted.append(di<deleted.len?int(deleted[di]):0)
      di+=1
   }
   li=0
   while li<learned_ids.len && quota>0 {
      def id=int(learned_ids[li])
      if id>=0 && id<clauses.len && int(next_deleted[id])==0 &&
      clauses[id].len>3 && int(locked[id])==0 {
         next_deleted[id]=1
         quota-=1
      }
      li+=1
   }
   state=state.set("deleted",next_deleted)
   ;; Deleted clauses are dropped from the watch lists lazily by propagate, and
   ;; locked reasons are never deleted, so the id space stays stable. (Renumbering
   ;; through sat__sat_cdcl_compact desynchronised watches and positions.)
   state=state.set("reductions",int(state.get("reductions",0))+1)
   return state
}

fn sat__sat_cdcl_run(dict initial,int decision_limit) dict {
   mut dict state=initial
   mut bool finished=false
   while !finished {
      state=sat__sat_cdcl_propagate(state)
      def conflict=int(state.get("conflict_clause",-1))
      if conflict>=0 {
         state=state.set("conflicts",int(state.get("conflicts",0))+1)
         def level=int(state.get("decision_level",0))
         if level==0 {
            return state.set("status","unsat").set("reason","")
         }
         state=sat__sat_cdcl_analyze(state,conflict)
         def learned=state.get("learned_clause",[])
         if learned.len==0 || int(learned[0])==0 {
            return state.set("status","unknown").set("reason","conflict_analysis_failed")
         }
         def backtrack_level=int(state.get("backtrack_level",0))
         state=sat__sat_add_clause(state,learned,true)
         def learned_id=state.get("clauses",[]).len-1
         mut list<int> learned_ids=state.get("learned_ids",[])
         learned_ids=learned_ids.append(learned_id)
         state=state.set("learned_ids",learned_ids)
         state=state.set("learned_count",int(state.get("learned_count",0))+1)
         state=sat__sat_cdcl_backtrack(state,backtrack_level)
         state=sat__sat_cdcl_enqueue(state,int(learned[0]),learned_id)
         if state.get("enqueue_conflict",false) {
            return state.set("status","unsat").set("reason","")
         }
         def since=int(state.get("conflicts_since_restart",0))+1
         def limit=int(state.get("restart_limit",64))
         state=state.set("conflicts_since_restart",since)
         if since>=limit {
            state=sat__sat_cdcl_backtrack(state,0)
            state=state.set("conflicts_since_restart",0)
            state=state.set("restart_limit",min(limit*2,10000))
            state=state.set("restarts",int(state.get("restarts",0))+1)
            if state.get("clauses",[]).len>2500 {
               state=sat__sat_cdcl_reduce(state)
               state=sat__sat_cdcl_backtrack(state,0)
            }
         }
      } else {
         def decision_literal=sat__sat_cdcl_choose_literal(state)
         if decision_literal==0 {
            mut list<int> model=sat__sat_copy_ints(state.get("assignment",[]))
            mut int mi=1
            while mi<model.len {
               if int(model[mi])==0 { model[mi]=-1 }
               mi+=1
            }
            if !sat__sat_model_satisfies(state.get("clauses",[]),model) {
               return state.set("status","unknown").set("reason","invalid_sat_model")
            }
            return state.set("status","sat").set("model",model)
         }
         def decisions=int(state.get("decisions",0))
         if decisions>=decision_limit {
            return state.set("status","unknown").set("reason","decision_limit")
         }
         mut list<int> level_starts=state.get("trail_lim",[])
         def start=int(state.get("trail",[]).len)
         level_starts=level_starts.append(start)
         def int new_level=int(level_starts.len)
         state=state.set("trail_lim",level_starts)
         state=state.set("decision_level",new_level)
         state=state.set("decisions",decisions+1)
         state=sat__sat_cdcl_enqueue(state,decision_literal,-1)
         if state.get("enqueue_conflict",false) {
            return state.set("status","unknown").set("reason","decision_enqueue_conflict")
         }
      }
   }
   state
}

fn sat_solver_check(dict solver,int decision_limit=100000) dict {
   if !solver.get("ok",false) { return solver.set("status","unknown") }
   def variables=int(solver.get("variables",0))
   mut list<int> assignment=sat__sat_cdcl_fill_ints(variables+1,0)
   mut list<int> levels=sat__sat_cdcl_fill_ints(variables+1,0)
   mut list<int> reasons=sat__sat_cdcl_fill_ints(variables+1,-1)
   mut list<int> seen=sat__sat_cdcl_fill_ints(variables+1,0)
   mut list<int> phase=sat__sat_cdcl_fill_ints(variables+1,1)
   mut list<float> activity=sat__sat_cdcl_fill_floats(variables+1,0.0)
   def occurrence=sat__sat_variable_activities(solver.get("clauses",[]),variables)
   mut int activity_i=1
   while activity_i<=variables {
      if activity_i<occurrence.len {
         activity[activity_i]=float(occurrence[activity_i])
      }
      activity_i+=1
   }
   mut dict state=dict_clone(solver).
      set("clauses",sat__sat_copy_int_lists(solver.get("clauses",[]))).
      set("watch_positions",sat__sat_copy_int_lists(solver.get("watch_positions",[]))).
      set("watchers",sat__sat_grow_watchers(
         sat__sat_copy_int_lists(solver.get("watchers",[])),variables)).
      set("assignment",assignment).set("trail",[]).set("qhead",0).
      set("trail_lim",[]).set("decision_level",0).
      set("var_level",levels).set("var_reason",reasons).
      set("seen",seen).set("phase",phase).set("activity",activity).
      set("var_inc",1.0).set("learned_count",0).set("restarts",0).
      set("conflicts_since_restart",0).set("restart_limit",64).
      set("status","unknown").set("model",[]).set("decisions",0).
      set("conflicts",0).set("conflict_clause",-1).
      set("enqueue_conflict",false).set("reason","")
   def clauses=state.get("clauses",[])
   state=state.set("deleted",sat__sat_cdcl_fill_ints(clauses.len,0))
   state=state.set("learned_ids",[])
   state=state.set("reductions",0)
   mut int i=0
   while i<clauses.len {
      def clause=clauses[i]
      if clause.len==0 {
         return state.set("status","unsat").set("conflicts",1)
      }
      if clause.len==1 {
         state=sat__sat_cdcl_enqueue(state,int(clause[0]),i)
         if state.get("enqueue_conflict",false) {
            return state.set("status","unsat").set("conflicts",1)
         }
      }
      i+=1
   }
   sat__sat_cdcl_run(state,max(0,decision_limit))
}

fn sat_solver_value(dict result,int variable) int {
   if to_str(result.get("status",""))!="sat"||variable<=0 { return 0 }
   mut list<int> model=result.get("model",[])
   if variable>=model.len { return 0 }
   model[variable]
}

fn sat__sat_bool_fresh(dict state) dict {
   mut dict solver=state.get("solver",dict())
   def variable=int(solver.get("variables",0))+1
   solver=solver.set("variables",variable)
   state.set("solver",solver).set("literal",variable)
}

fn sat__sat_qfbv_fixed_constants(list<dict> assertions) dict {
   "A top-level equality is a mandatory conjunct. A BV symbol equated to a
   literal can be replaced by that literal throughout the CNF without
   weakening the formula. Other assertions(including contradictory
   equalities) are still encoded and checked normally."
   mut dict fixed=dict()
   mut int i=0
   while i<assertions.len {
      def assertion=assertions[i]
      if to_str(assertion.get("kind",""))=="eq" &&
      to_str(assertion.get("sort",""))=="bool" {
         def left=assertion.get("left",dict())
         def right=assertion.get("right",dict())
         def candidate=to_str(left.get("kind",""))=="var"&&
         to_str(right.get("kind",""))=="const" ? left :
         (to_str(left.get("kind",""))=="const"&&
            to_str(right.get("kind",""))=="var" ? right : dict())
         if to_str(candidate.get("kind",""))=="var" &&
         to_str(candidate.get("sort","bv"))=="bv" {
            def constant=to_str(left.get("kind",""))=="const"?left:right
            def width=int(candidate.get("bits",0))
            def name=to_str(candidate.get("name",""))
            if name.len>0 && width>0 && width<=64 &&
            width==int(constant.get("bits",0)) &&
            to_str(constant.get("sort","bv"))=="bv" && !fixed.contains(name) {
               fixed=fixed.set(name,constant)
            }
         }
      }
      i+=1
   }
   fixed
}

fn sat__sat_bool_clause(dict state,list<int> clause) dict {
   def solver=sat__sat_add_clause(state.get("solver",dict()),clause,true)
   state.set("solver",solver)
}

fn sat__sat_known_literal_value(dict state,int literal) int {
   if literal==0 { return -1 }
   ;; These two variables have their truth values fixed by unit clauses.
   ;; Every gate constant is one of these literals or its negation.
   def variable=int(abs(literal))
   def true_literal=int(state.get("true_literal",0))
   if true_literal>0 && variable==true_literal { return literal>0?1:0 }
   def false_literal=int(state.get("false_literal",0))
   if false_literal>0 && variable==false_literal { return literal<0?1:0 }
   -1
}

fn sat__sat_gate_constant(dict initial,bool value) dict {
   def cache_key=value?"true_literal":"false_literal"
   def cached=int(initial.get(cache_key,0))
   if cached>0 { return initial.set("literal",cached) }
   mut dict state=sat__sat_bool_fresh(initial)
   def literal=int(state.get("literal",0))
   state=sat__sat_bool_clause(state,[value?literal:0-literal])
   mut dict updated=state.set(cache_key,literal)
   updated=updated.set("literal",literal)
   updated
}

fn sat__sat_gate_and(dict initial,int left,int right) dict {
   if left==right { return initial.set("literal",left) }
   def left_value=sat__sat_known_literal_value(initial,left)
   if left_value==0 { return initial.set("literal",left) }
   if left_value==1 { return initial.set("literal",right) }
   def right_value=sat__sat_known_literal_value(initial,right)
   if right_value==0 { return initial.set("literal",right) }
   if right_value==1 { return initial.set("literal",left) }
   mut dict state=sat__sat_bool_fresh(initial)
   def result=int(state.get("literal",0))
   state=sat__sat_bool_clause(state,[0-result,left])
   state=sat__sat_bool_clause(state,[0-result,right])
   state=sat__sat_bool_clause(state,[result,0-left,0-right])
   state.set("literal",result)
}

fn sat__sat_gate_or(dict initial,int left,int right) dict {
   if left==right { return initial.set("literal",left) }
   def left_value=sat__sat_known_literal_value(initial,left)
   if left_value==1 { return initial.set("literal",left) }
   if left_value==0 { return initial.set("literal",right) }
   def right_value=sat__sat_known_literal_value(initial,right)
   if right_value==1 { return initial.set("literal",right) }
   if right_value==0 { return initial.set("literal",left) }
   mut dict state=sat__sat_bool_fresh(initial)
   def result=int(state.get("literal",0))
   state=sat__sat_bool_clause(state,[result,0-left])
   state=sat__sat_bool_clause(state,[result,0-right])
   state=sat__sat_bool_clause(state,[0-result,left,right])
   state.set("literal",result)
}

fn sat__sat_gate_xor(dict initial,int left,int right) dict {
   if left==right { return sat__sat_gate_constant(initial,false) }
   if left==0-right { return sat__sat_gate_constant(initial,true) }
   def left_value=sat__sat_known_literal_value(initial,left)
   if left_value==0 { return initial.set("literal",right) }
   if left_value==1 { return initial.set("literal",0-right) }
   def right_value=sat__sat_known_literal_value(initial,right)
   if right_value==0 { return initial.set("literal",left) }
   if right_value==1 { return initial.set("literal",0-left) }
   mut dict state=sat__sat_bool_fresh(initial)
   def result=int(state.get("literal",0))
   state=sat__sat_bool_clause(state,[left,right,0-result])
   state=sat__sat_bool_clause(state,[left,0-right,result])
   state=sat__sat_bool_clause(state,[0-left,right,result])
   state=sat__sat_bool_clause(state,[0-left,0-right,0-result])
   state.set("literal",result)
}

fn sat__sat_gate_mux(dict initial,int condition,int when_true,int when_false) dict {
   if when_true==when_false { return initial.set("literal",when_true) }
   def condition_value=sat__sat_known_literal_value(initial,condition)
   if condition_value==1 { return initial.set("literal",when_true) }
   if condition_value==0 { return initial.set("literal",when_false) }
   def true_value=sat__sat_known_literal_value(initial,when_true)
   def false_value=sat__sat_known_literal_value(initial,when_false)
   if true_value==1&&false_value==0 { return initial.set("literal",condition) }
   if true_value==0&&false_value==1 { return initial.set("literal",0-condition) }
   mut dict state=sat__sat_bool_fresh(initial)
   def result=int(state.get("literal",0))
   state=sat__sat_bool_clause(state,[0-condition,0-when_true,result])
   state=sat__sat_bool_clause(state,[0-condition,when_true,0-result])
   state=sat__sat_bool_clause(state,[condition,0-when_false,result])
   state=sat__sat_bool_clause(state,[condition,when_false,0-result])
   state.set("literal",result)
}

fn sat__sat_gate_full_add(dict initial,int a,int b,int carry_in,bool carry_out) dict {
   "A complete Tseitin encoding for three-input parity and majority.
   The outputs are defined in both directions. If an input is a known unit
   literal, delegate to the smaller constant-folding binary gates."
   if sat__sat_known_literal_value(initial,a)!=-1 ||
   sat__sat_known_literal_value(initial,b)!=-1 ||
   sat__sat_known_literal_value(initial,carry_in)!=-1 ||
   a==b || a==carry_in || b==carry_in ||
   a==0-b || a==0-carry_in || b==0-carry_in {
      mut dict state=sat__sat_gate_xor(initial,a,b)
      def propagate=int(state.get("literal",0))
      state=sat__sat_gate_xor(state,propagate,carry_in)
      def sum=int(state.get("literal",0))
      mut int carry=0
      if carry_out {
         state=sat__sat_gate_and(state,a,b)
         def both=int(state.get("literal",0))
         state=sat__sat_gate_and(state,propagate,carry_in)
         def continued=int(state.get("literal",0))
         state=sat__sat_gate_or(state,both,continued)
         carry=int(state.get("literal",0))
      }
      return state.set("sum_literal",sum).set("carry_literal",carry)
   } else {
      mut dict state=sat__sat_bool_fresh(initial)
      def sum=int(state.get("literal",0))
      state=sat__sat_bool_clause(state,[a,b,carry_in,0-sum])
      state=sat__sat_bool_clause(state,[a,b,0-carry_in,sum])
      state=sat__sat_bool_clause(state,[a,0-b,carry_in,sum])
      state=sat__sat_bool_clause(state,[a,0-b,0-carry_in,0-sum])
      state=sat__sat_bool_clause(state,[0-a,b,carry_in,sum])
      state=sat__sat_bool_clause(state,[0-a,b,0-carry_in,0-sum])
      state=sat__sat_bool_clause(state,[0-a,0-b,carry_in,0-sum])
      state=sat__sat_bool_clause(state,[0-a,0-b,0-carry_in,sum])
      mut int carry=0
      if carry_out {
         state=sat__sat_bool_fresh(state)
         carry=int(state.get("literal",0))
         state=sat__sat_bool_clause(state,[0-a,0-b,carry])
         state=sat__sat_bool_clause(state,[0-a,0-carry_in,carry])
         state=sat__sat_bool_clause(state,[0-b,0-carry_in,carry])
         state=sat__sat_bool_clause(state,[a,b,0-carry])
         state=sat__sat_bool_clause(state,[a,carry_in,0-carry])
         state=sat__sat_bool_clause(state,[b,carry_in,0-carry])
      }
      return state.set("sum_literal",sum).set("carry_literal",carry)
   }
}

fn sat__sat_qfbv_add_bits(dict initial,list<int> left,list<int> right) dict {
   if left.len!=right.len||left.len==0 { return initial.set("supported",false) }
   mut bool identical=true
   mut int check=0
   while check<left.len {
      if int(left[check])!=int(right[check]) { identical=false }
      check+=1
   }
   if identical {
      mut dict shift_state=sat__sat_gate_constant(initial,false)
      def zero=int(shift_state.get("literal",0))
      mut list<int> shifted=[zero]
      check=1
      while check<left.len { shifted=shifted.append(left[check-1]) check+=1 }
      return shift_state.set("bv_bits",shifted)
   }
   mut dict state=sat__sat_gate_constant(initial,false)
   mut int carry=int(state.get("literal",0))
   mut list<int> output=[]
   mut int i=0
   while i<left.len {
      def need_carry=i+1<left.len
      def left_bit=int(left[i])
      def right_bit=int(right[i])
      state=sat__sat_gate_full_add(state,left_bit,right_bit,carry,need_carry)
      output=output.append(int(state.get("sum_literal",0)))
      if need_carry { carry=int(state.get("carry_literal",0)) }
      i+=1
   }
   state.set("bv_bits",output)
}

fn sat__sat_qfbv_mul_constant(dict initial,list<int> value,bigint factor) dict {
   def width=value.len
   if width==0 { return initial.set("supported",false) }
   def one=big.bigint_from_int(1)
   def zero_big=big.bigint_from_int(0)
   def modulus=big.bigint_lshift(one,width)
   def reduced=nt.mod(factor,modulus)
   if big.bigint_eq(reduced,zero_big) {
      mut dict state=sat__sat_gate_constant(initial,false)
      def zero=int(state.get("literal",0))
      mut list<int> output=[]
      mut int i=0
      while i<width { output=output.append(zero) i+=1 }
      return state.set("bv_bits",output)
   }
   if big.bigint_eq(reduced,one) { return initial.set("bv_bits",value) }
   mut dict state=sat__sat_gate_constant(initial,false)
   def zero=int(state.get("literal",0))
   mut list<int> accumulator=[]
   mut int i=0
   while i<width { accumulator=accumulator.append(zero) i+=1 }
   mut int bit=0
   while bit<width {
      def bit_is_set=!big.bigint_eq(
         big.bigint_and(big.bigint_rshift(reduced,bit),one),zero_big)
      if bit_is_set {
         mut list<int> partial=[]
         mut int column=0
         while column<width {
            if column<bit { partial=partial.append(zero) }
            else { partial=partial.append(value[column-bit]) }
            column+=1
         }
         state=sat__sat_qfbv_add_bits(state,accumulator,partial)
         accumulator=state.get("bv_bits",[])
      }
      bit+=1
   }
   state.set("bv_bits",accumulator)
}

fn sat__sat_qfbv_sub_bits(dict initial,list<int> left,list<int> right) dict {
   if left.len!=right.len||left.len==0 { return initial.set("supported",false) }
   mut bool identical=true
   mut int check=0
   while check<left.len {
      if int(left[check])!=int(right[check]) { identical=false }
      check+=1
   }
   if identical {
      mut dict zero_state=sat__sat_gate_constant(initial,false)
      def zero=int(zero_state.get("literal",0))
      mut list<int> zero_bits=[]
      check=0
      while check<left.len { zero_bits=zero_bits.append(zero) check+=1 }
      return zero_state.set("bv_bits",zero_bits)
   }
   mut dict state=sat__sat_gate_constant(initial,true)
   mut int carry=int(state.get("literal",0))
   mut list<int> output=[]
   mut int i=0
   while i<left.len {
      def need_carry=i+1<left.len
      def left_bit=int(left[i])
      def right_bit=int(right[i])
      state=sat__sat_gate_full_add(state,left_bit,0-right_bit,carry,need_carry)
      output=output.append(int(state.get("sum_literal",0)))
      if need_carry { carry=int(state.get("carry_literal",0)) }
      i+=1
   }
   state.set("bv_bits",output)
}

fn sat__sat_qfbv_neg_bits(dict initial,list<int> value) dict {
   if value.len==0 { return initial.set("supported",false) }
   mut dict state=sat__sat_gate_constant(initial,false)
   def zero=int(state.get("literal",0))
   mut list<int> zeros=[]
   mut int i=0
   while i<value.len { zeros=zeros.append(zero) i+=1 }
   sat__sat_qfbv_sub_bits(state,zeros,value)
}

fn sat__sat_qfbv_udivmod(dict initial,list<int> dividend,list<int> divisor) dict {
   def width=dividend.len
   if width==0||divisor.len!=width { return initial.set("supported",false) }
   mut dict state=sat__sat_gate_constant(initial,false)
   def zero=int(state.get("literal",0))
   mut list<int> remainder=[]
   mut list<int> extended_divisor=divisor
   mut list<int> quotient=[]
   mut int bit=0
   while bit<width {
      remainder=remainder.append(zero)
      quotient=quotient.append(zero)
      bit+=1
   }
   remainder=remainder.append(zero)
   extended_divisor=extended_divisor.append(zero)
   mut int input_bit=width-1
   while input_bit>=0 {
      mut list<int> candidate=[dividend[input_bit]]
      bit=1
      while bit<=width {
         candidate=candidate.append(remainder[bit-1])
         bit+=1
      }
      state=sat__sat_qfbv_ult_bits(state,candidate,extended_divisor)
      def less=int(state.get("literal",0))
      def ge=0-less
      state=sat__sat_qfbv_sub_bits(state,candidate,extended_divisor)
      def difference=state.get("bv_bits",[])
      mut list<int> next_remainder=[]
      bit=0
      while bit<=width {
         state=sat__sat_gate_mux(state,ge,difference[bit],candidate[bit])
         next_remainder=next_remainder.append(int(state.get("literal",0)))
         bit+=1
      }
      remainder=next_remainder
      quotient[input_bit]=ge
      input_bit-=1
   }
   mut list<int> remainder_low=[]
   bit=0
   while bit<width { remainder_low=remainder_low.append(remainder[bit]) bit+=1 }
   state.set("quotient_bits",quotient).set("remainder_bits",remainder_low)
}

fn sat__sat_qfbv_sdivmod(dict initial,list<int> dividend,list<int> divisor) dict {
   def width=dividend.len
   if width==0||divisor.len!=width { return initial.set("supported",false) }
   def dividend_sign=int(dividend[width-1])
   def divisor_sign=int(divisor[width-1])
   mut dict state=sat__sat_qfbv_neg_bits(initial,dividend)
   def negative_dividend=state.get("bv_bits",[])
   mut list<int> absolute_dividend=[]
   mut int i=0
   while i<width {
      state=sat__sat_gate_mux(state,dividend_sign,negative_dividend[i],dividend[i])
      absolute_dividend=absolute_dividend.append(int(state.get("literal",0)))
      i+=1
   }
   state=sat__sat_qfbv_neg_bits(state,divisor)
   def negative_divisor=state.get("bv_bits",[])
   mut list<int> absolute_divisor=[]
   i=0
   while i<width {
      state=sat__sat_gate_mux(state,divisor_sign,negative_divisor[i],divisor[i])
      absolute_divisor=absolute_divisor.append(int(state.get("literal",0)))
      i+=1
   }
   state=sat__sat_qfbv_udivmod(state,absolute_dividend,absolute_divisor)
   def quotient=state.get("quotient_bits",[])
   def remainder=state.get("remainder_bits",[])
   state=sat__sat_gate_xor(state,dividend_sign,divisor_sign)
   def quotient_sign=int(state.get("literal",0))
   state=sat__sat_qfbv_neg_bits(state,quotient)
   def negative_quotient=state.get("bv_bits",[])
   mut list<int> signed_quotient=[]
   mut list<int> signed_remainder=[]
   i=0
   while i<width {
      state=sat__sat_gate_mux(state,quotient_sign,negative_quotient[i],quotient[i])
      signed_quotient=signed_quotient.append(int(state.get("literal",0)))
      i+=1
   }
   state=sat__sat_qfbv_neg_bits(state,remainder)
   def negative_remainder=state.get("bv_bits",[])
   i=0
   while i<width {
      state=sat__sat_gate_mux(state,dividend_sign,negative_remainder[i],remainder[i])
      signed_remainder=signed_remainder.append(int(state.get("literal",0)))
      i+=1
   }
   state.set("quotient_bits",signed_quotient).
   set("remainder_bits",signed_remainder)
}

fn sat__sat_qfbv_shift(dict initial,str kind,list<int> value,list<int> amount) dict {
   def width=value.len
   if width==0||amount.len!=width { return initial.set("supported",false) }
   mut dict state=sat__sat_gate_constant(initial,false)
   def zero=int(state.get("literal",0))
   mut list<int> shifted=value
   mut int stage=0
   while (1<<stage)<width {
      def distance=1<<stage
      mut list<int> next=[]
      mut int bit=0
      while bit<width {
         mut int source=zero
         if kind=="shl" {
            if bit>=distance { source=shifted[bit-distance] }
         } else {
            if bit+distance<width { source=shifted[bit+distance] }
            elif kind=="ashr" { source=value[width-1] }
         }
         state=sat__sat_gate_mux(state,amount[stage],source,shifted[bit])
         next=next.append(int(state.get("literal",0)))
         bit+=1
      }
      shifted=next
      stage+=1
   }
   mut list<int> width_bits=[]
   state=sat__sat_gate_constant(state,true)
   def one=int(state.get("literal",0))
   mut int width_value=width
   mut int bit=0
   while bit<width {
      width_bits=width_bits.append((width_value&1)!=0?one:zero)
      width_value=width_value>>1
      bit+=1
   }
   state=sat__sat_qfbv_ult_bits(state,amount,width_bits)
   def in_range=int(state.get("literal",0))
   mut list<int> output=[]
   bit=0
   while bit<width {
      mut int fill=zero
      if kind=="ashr" { fill=value[width-1] }
      state=sat__sat_gate_mux(state,in_range,shifted[bit],fill)
      output=output.append(int(state.get("literal",0)))
      bit+=1
   }
   state.set("bv_bits",output)
}

fn sat__sat_qfbv_rotate(dict initial,str kind,list<int> value,list<int> amount) dict {
   def width=value.len
   if width==0||amount.len!=width { return initial.set("supported",false) }
   mut dict state=sat__sat_gate_constant(initial,false)
   def zero=int(state.get("literal",0))
   state=sat__sat_gate_constant(state,true)
   def one=int(state.get("literal",0))
   mut list<int> width_bits=[]
   mut int width_value=width
   mut int bit=0
   while bit<width {
      width_bits=width_bits.append((width_value&1)!=0?one:zero)
      width_value=width_value>>1
      bit+=1
   }
   state=sat__sat_qfbv_udivmod(state,amount,width_bits)
   def rotation=state.get("remainder_bits",[])
   mut list<int> rotated=value
   mut int stage=0
   while (1<<stage)<width {
      def distance=1<<stage
      mut list<int> next=[]
      bit=0
      while bit<width {
         def source_index=kind=="rol" ?
         (bit-distance+width)%width : (bit+distance)%width
         state=sat__sat_gate_mux(state,rotation[stage],rotated[source_index],rotated[bit])
         next=next.append(int(state.get("literal",0)))
         bit+=1
      }
      rotated=next
      stage+=1
   }
   state.set("bv_bits",rotated)
}

fn sat__sat_qfbv_bits(dict initial,dict expression,int depth=0) dict {
   if depth>256 { return initial.set("supported",false) }
   def kind=to_str(expression.get("kind",""))
   def width=int(expression.get("bits",0))
   if width<=0||width>64||to_str(expression.get("sort","bv"))!="bv" {
      return initial.set("supported",false)
   }
   mut dict state=initial
   if kind=="const" {
      def raw=expression.get("value",0)
      ;; For machine-sized BV constants, arithmetic right shift exposes the
      ;; low two's-complement bits directly, even for negative values. Avoid
      ;; allocating a bigint and shifting it separately for every bit.
      if width<=62 && is_int(raw) {
         def value=int(raw)
         mut list<int> bits=[]
         mut int i=0
         while i<width {
            state=sat__sat_gate_constant(state,((value>>i)&1)!=0)
            bits=bits.append(int(state.get("literal",0)))
            i+=1
         }
         return state.set("bv_bits",bits)
      }
      def value=nt.Z(raw)
      def one=big.bigint_from_int(1)
      def zero=big.bigint_from_int(0)
      mut list<int> bits=[]
      mut int i=0
      while i<width {
         def bit=!big.bigint_eq(big.bigint_and(big.bigint_rshift(value,i),one),zero)
         state=sat__sat_gate_constant(state,bit)
         def literal=int(state.get("literal",0))
         bits=bits.append(literal)
         i+=1
      }
      return state.set("bv_bits",bits)
   }
   if kind=="int_to_bv" {
      def folded=_expr_eval(expression,dict())
      if folded.get("known",false) && !folded.contains("error") {
         return sat__sat_qfbv_bits(state,{"kind":"const","bits":width,
               "value":folded.get("value",0),"sort":"bv"},depth+1)
      }
      return state.set("supported",false)
   }
   if kind=="var" {
      def name=to_str(expression.get("name",""))
      if name.len==0 { return state.set("supported",false) }
      if state.get("atoms",dict()).contains(name) {
         return state.set("supported",false)
      }
      def widths=state.get("bv_widths",dict())
      if widths.contains(name)&&int(widths.get(name,0))!=width {
         return state.set("supported",false)
      }
      def variables=state.get("bv_atoms",dict())
      if variables.contains(name) { return state.set("bv_bits",variables.get(name,[])) }
      def fixed=state.get("fixed_bv",dict()).get(name,dict())
      if to_str(fixed.get("kind",""))=="const" &&
      int(fixed.get("bits",0))==width {
         state=state.set("fixed_hits",int(state.get("fixed_hits",0))+1)
         state=sat__sat_qfbv_bits(state,fixed,depth+1)
         if !state.get("supported",true) { return state }
         def bits=state.get("bv_bits",[])
         return state.set("bv_atoms",variables.set(name,bits)).
         set("bv_widths",widths.set(name,width))
      }
      def partial=state.get("fixed_bits",dict()).get(name,[])
      if partial.len==width {
         mut bool has_fixed=false
         mut list<int> partial_bits=[]
         mut int pi=0
         while pi<width {
            def wanted=int(partial[pi])
            if wanted>=0 {
               has_fixed=true
               state=sat__sat_gate_constant(state,wanted!=0)
            } else {
               state=sat__sat_bool_fresh(state)
            }
            partial_bits=partial_bits.append(int(state.get("literal",0)))
            pi+=1
         }
         if has_fixed {
            state=state.set("fixed_hits",int(state.get("fixed_hits",0))+1)
         }
         variables=state.get("bv_atoms",variables).set(name,partial_bits)
         return state.set("bv_atoms",variables).
            set("bv_widths",widths.set(name,width)).set("bv_bits",partial_bits)
      }
      mut list<int> bits=[]
      mut int i=0
      while i<width {
         state=sat__sat_bool_fresh(state)
         bits=bits.append(int(state.get("literal",0)))
         i+=1
      }
      variables=variables.set(name,bits)
      widths=widths.set(name,width)
      return state.set("bv_atoms",variables).set("bv_widths",widths).
      set("bv_bits",bits)
   }
   if kind=="not"||kind=="neg"||kind=="extract"||
   kind=="zero_extend"||kind=="sign_extend" {
      state=sat__sat_qfbv_bits(state,expression.get("value",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def list<int> input_bits=state.get("bv_bits",[])
      mut list<int> output=[]
      mut int i=0
      if kind=="extract" {
         def low=int(expression.get("low",0))
         if low<0||low>input_bits.len||width>input_bits.len-low {
            return state.set("supported",false)
         }
         while i<width { output=output.append(input_bits[low+i]) i+=1 }
         return state.set("bv_bits",output)
      }
      if kind=="zero_extend"||kind=="sign_extend" {
         if width<input_bits.len { return state.set("supported",false) }
         while i<input_bits.len { output=output.append(int(input_bits[i])) i+=1 }
         mut int fill=0
         if kind=="sign_extend" { fill=input_bits[input_bits.len-1] }
         elif width>input_bits.len {
            state=sat__sat_gate_constant(state,false)
            fill=int(state.get("literal",0))
         }
         while i<width { output=output.append(fill) i+=1 }
         return state.set("bv_bits",output)
      }
      if kind=="neg" { return sat__sat_qfbv_neg_bits(state,input_bits) }
      while i<width {
         def input_bit=int(input_bits[i])
         output=output.append(0-input_bit)
         i+=1
      }
      return state.set("bv_bits",output)
   }
   if kind=="bvredand"||kind=="bvredor" {
      state=sat__sat_qfbv_bits(state,expression.get("value",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def list<int> input_bits=state.get("bv_bits",[])
      if input_bits.len==0 { return state.set("supported",false) }
      state=sat__sat_gate_constant(state,kind=="bvredand")
      mut int reduced=int(state.get("literal",0))
      mut int i=0
      while i<input_bits.len {
         if kind=="bvredand" { state=sat__sat_gate_and(state,reduced,input_bits[i]) }
         else { state=sat__sat_gate_or(state,reduced,input_bits[i]) }
         reduced=int(state.get("literal",0))
         i+=1
      }
      return state.set("bv_bits",[reduced])
   }
   if kind=="ite" {
      state=sat__sat_bool_encode(state,expression.get("condition",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def condition=int(state.get("literal",0))
      state=sat__sat_qfbv_bits(state,expression.get("when_true",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def when_true=state.get("bv_bits",[])
      state=sat__sat_qfbv_bits(state,expression.get("when_false",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def when_false=state.get("bv_bits",[])
      mut list<int> output=[]
      mut int i=0
      while i<width {
         state=sat__sat_gate_mux(state,condition,when_true[i],when_false[i])
         output=output.append(int(state.get("literal",0)))
         i+=1
      }
      return state.set("bv_bits",output)
   }
   if kind=="bvcomp" {
      state=sat__sat_qfbv_bits(state,expression.get("left",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def left=state.get("bv_bits",[])
      state=sat__sat_qfbv_bits(state,expression.get("right",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def right=state.get("bv_bits",[])
      state=sat__sat_qfbv_equal_bits(state,left,right)
      return state.set("bv_bits",[int(state.get("literal",0))])
   }
   if kind=="rol"||kind=="ror" {
      state=sat__sat_qfbv_bits(state,expression.get("left",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def value=state.get("bv_bits",[])
      def amount_expr=expression.get("right",dict())
      if to_str(amount_expr.get("kind",""))=="const" {
         def amount=big.bigint_to_int(big.bigint_mod(nt.Z(amount_expr.get("value",0)),
               big.bigint_from_int(width)))
         mut list<int> rotated=[]
         mut int bit=0
         while bit<width {
            def source_index=kind=="rol" ?
            (bit-amount+width)%width : (bit+amount)%width
            def picked=int(value[source_index])
            rotated=rotated.append(picked)
            bit+=1
         }
         return state.set("bv_bits",rotated)
      }
      state=sat__sat_qfbv_bits(state,amount_expr,depth+1)
      if !state.get("supported",true) { return state }
      def amount=state.get("bv_bits",[])
      return sat__sat_qfbv_rotate(state,kind,value,amount)
   }
   if kind=="mul" {
      def left_expr=expression.get("left",dict())
      def right_expr=expression.get("right",dict())
      if to_str(left_expr.get("kind",""))=="const"&&
      to_str(right_expr.get("kind",""))=="const" {
         def product=big.bigint_mul(nt.Z(left_expr.get("value",0)),
            nt.Z(right_expr.get("value",0)))
         def wrapped=nt.mod(product,big.bigint_lshift(big.bigint_from_int(1),width))
         return sat__sat_qfbv_bits(state,{"kind":"const","bits":width,
               "value":wrapped,"sort":"bv"},depth+1)
      }
      if to_str(right_expr.get("kind",""))=="const" {
         state=sat__sat_qfbv_bits(state,left_expr,depth+1)
         if !state.get("supported",true) { return state }
         def value=state.get("bv_bits",[])
         return sat__sat_qfbv_mul_constant(state,value,nt.Z(right_expr.get("value",0)))
      }
      if to_str(left_expr.get("kind",""))=="const" {
         state=sat__sat_qfbv_bits(state,right_expr,depth+1)
         if !state.get("supported",true) { return state }
         def value=state.get("bv_bits",[])
         return sat__sat_qfbv_mul_constant(state,value,nt.Z(left_expr.get("value",0)))
      }
   }
   if kind=="concat" {
      state=sat__sat_qfbv_bits(state,expression.get("right",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def list<int> low_bits=state.get("bv_bits",[])
      state=sat__sat_qfbv_bits(state,expression.get("left",dict()),depth+1)
      if !state.get("supported",true) { return state }
      def list<int> high_bits=state.get("bv_bits",[])
      if low_bits.len+high_bits.len!=width { return state.set("supported",false) }
      ;; The low bits can be the cached representation of a variable.
      mut list<int> output=sat__sat_copy_ints(low_bits)
      mut int i=0
      while i<high_bits.len { output=output.append(high_bits[i]) i+=1 }
      return state.set("bv_bits",output)
   }
   if kind!="and"&&kind!="or"&&kind!="xor"&&kind!="add"&&kind!="sub"&&
   kind!="mul"&&kind!="shl"&&kind!="lshr"&&kind!="ashr"&&
   kind!="udiv"&&kind!="urem"&&kind!="sdiv"&&kind!="srem"&&kind!="smod" {
      return state.set("supported",false)
   }
   if kind=="shl"||kind=="lshr"||kind=="ashr" {
      def shift_expr=expression.get("right",dict())
      if to_str(shift_expr.get("kind",""))=="const" {
         state=sat__sat_qfbv_bits(state,expression.get("left",dict()),depth+1)
         if !state.get("supported",true) { return state }
         def list<int> shift_value=state.get("bv_bits",[])
         if shift_value.len!=width { return state.set("supported",false) }
         def shift_raw=big.bigint_mod(nt.Z(shift_expr.get("value",0)),
            big.bigint_lshift(big.bigint_from_int(1),width))
         mut int shift_amount=width
         if big.bigint_cmp(shift_raw,big.bigint_from_int(width))<0 {
            shift_amount=big.bigint_to_int(shift_raw)
         }
         state=sat__sat_gate_constant(state,false)
         def shift_zero=int(state.get("literal",0))
         mut list<int> shift_output=[]
         mut int shift_bit=0
         while shift_bit<width {
            if kind=="shl" {
               shift_output=shift_output.append(
                  shift_bit>=shift_amount?shift_value[shift_bit-shift_amount]:shift_zero)
            } elif kind=="lshr" {
               shift_output=shift_output.append(
                  shift_bit+shift_amount<width?shift_value[shift_bit+shift_amount]:shift_zero)
            } else {
               shift_output=shift_output.append(
                  shift_bit+shift_amount<width?shift_value[shift_bit+shift_amount]:shift_value[width-1])
            }
            shift_bit+=1
         }
         return state.set("bv_bits",shift_output)
      }
   }
   if kind=="udiv"||kind=="urem" {
      def divisor_expr=expression.get("right",dict())
      if to_str(divisor_expr.get("kind",""))=="const" {
         def divisor=nt.mod(nt.Z(divisor_expr.get("value",0)),
            big.bigint_lshift(big.bigint_from_int(1),width))
         def one=big.bigint_from_int(1)
         def zero=big.bigint_from_int(0)
         if big.bigint_cmp(divisor,zero)>0 {
            mut bigint remaining=divisor
            mut int shift=0
            mut bool power_of_two=false
            while shift<width {
               if big.bigint_eq(remaining,one) {
                  power_of_two=true
                  break
               }
               if !big.bigint_eq(big.bigint_and(remaining,one),zero) { break }
               remaining=big.bigint_rshift(remaining,1)
               shift+=1
            }
            if power_of_two {
               state=sat__sat_qfbv_bits(state,expression.get("left",dict()),depth+1)
               if !state.get("supported",true) { return state }
               def list<int> dividend_bits=state.get("bv_bits",[])
               state=sat__sat_gate_constant(state,false)
               def zero_bit=int(state.get("literal",0))
               mut list<int> output=[]
               mut int bit=0
               while bit<width {
                  if kind=="udiv"&&bit+shift<width {
                     output=output.append(dividend_bits[bit+shift])
                  } elif kind=="urem"&&bit<shift {
                     output=output.append(dividend_bits[bit])
                  } else {
                     output=output.append(zero_bit)
                  }
                  bit+=1
               }
               return state.set("bv_bits",output)
            }
         }
      }
   }
   state=sat__sat_qfbv_bits(state,expression.get("left",dict()),depth+1)
   if !state.get("supported",true) { return state }
   def list<int> left_bits=state.get("bv_bits",[])
   state=sat__sat_qfbv_bits(state,expression.get("right",dict()),depth+1)
   if !state.get("supported",true) { return state }
   def list<int> right_bits=state.get("bv_bits",[])
   if left_bits.len!=width||right_bits.len!=width { return state.set("supported",false) }
   if kind=="shl"||kind=="lshr"||kind=="ashr" {
      return sat__sat_qfbv_shift(state,kind,left_bits,right_bits)
   }
   if kind=="udiv"||kind=="urem" {
      state=sat__sat_qfbv_udivmod(state,left_bits,right_bits)
      return kind=="udiv" ? state.set("bv_bits",state.get("quotient_bits",[])) :
      state.set("bv_bits",state.get("remainder_bits",[]))
   }
   if kind=="sdiv"||kind=="srem"||kind=="smod" {
      state=sat__sat_qfbv_sdivmod(state,left_bits,right_bits)
      def quotient=state.get("quotient_bits",[])
      def remainder=state.get("remainder_bits",[])
      if kind=="sdiv" { return state.set("bv_bits",quotient) }
      if kind=="srem" { return state.set("bv_bits",remainder) }
      state=sat__sat_gate_xor(state,left_bits[width-1],right_bits[width-1])
      def signs_differ=int(state.get("literal",0))
      state=sat__sat_gate_constant(state,false)
      def zero=int(state.get("literal",0))
      mut list<int> zero_bits=[]
      mut int i=0
      while i<width { zero_bits=zero_bits.append(zero) i+=1 }
      state=sat__sat_qfbv_equal_bits(state,remainder,zero_bits)
      def remainder_zero=int(state.get("literal",0))
      state=sat__sat_gate_and(state,signs_differ,0-remainder_zero)
      def adjust=int(state.get("literal",0))
      state=sat__sat_qfbv_add_bits(state,remainder,right_bits)
      def adjusted_remainder=state.get("bv_bits",[])
      mut list<int> signed_modulo=[]
      i=0
      while i<width {
         state=sat__sat_gate_mux(state,adjust,adjusted_remainder[i],remainder[i])
         signed_modulo=signed_modulo.append(int(state.get("literal",0)))
         i+=1
      }
      return state.set("bv_bits",signed_modulo)
   }
   if kind=="mul" {
      state=sat__sat_gate_constant(state,false)
      def zero=int(state.get("literal",0))
      mut list<int> accumulator=[]
      mut int i=0
      while i<width { accumulator=accumulator.append(zero) i+=1 }
      mut int row=0
      while row<width {
         if sat__sat_known_literal_value(state,right_bits[row])==0 {
            row+=1
            continue
         }
         mut list<int> partial=[]
         mut int column=0
         while column<width {
            if column<row { partial=partial.append(zero) }
            else {
               state=sat__sat_gate_and(state,left_bits[column-row],right_bits[row])
               partial=partial.append(int(state.get("literal",0)))
            }
            column+=1
         }
         state=sat__sat_qfbv_add_bits(state,accumulator,partial)
         accumulator=state.get("bv_bits",[])
         row+=1
      }
      return state.set("bv_bits",accumulator)
   }
   if kind=="add" {
      return sat__sat_qfbv_add_bits(state,left_bits,right_bits)
   }
   if kind=="sub" {
      return sat__sat_qfbv_sub_bits(state,left_bits,right_bits)
   }
   mut list<int> output=[]
   mut int i=0
   while i<width {
      if kind=="and" { state=sat__sat_gate_and(state,left_bits[i],right_bits[i]) }
      elif kind=="or" { state=sat__sat_gate_or(state,left_bits[i],right_bits[i]) }
      else { state=sat__sat_gate_xor(state,left_bits[i],right_bits[i]) }
      output=output.append(int(state.get("literal",0)))
      i+=1
   }
   state.set("bv_bits",output)
}

fn sat__sat_qfbv_equal_bits(dict initial,list<int> left,list<int> right) dict {
   if left.len!=right.len||left.len==0 { return initial.set("supported",false) }
   mut dict state=sat__sat_gate_constant(initial,true)
   mut int equal=int(state.get("literal",0))
   mut bool impossible=false
   mut int i=0
   while i<left.len && !impossible {
      def a=int(left[i])
      def b=int(right[i])
      def a_value=sat__sat_known_literal_value(state,a)
      def b_value=sat__sat_known_literal_value(state,b)
      def equal_value=sat__sat_known_literal_value(state,equal)
      mut bool computed=false
      if a==b || (a_value>=0 && b_value>=0 && a_value==b_value) {
         computed=true
      } elif a==0-b || (a_value>=0 && b_value>=0 && a_value!=b_value) ||
      equal_value==0 {
         state=sat__sat_gate_constant(state,false)
         equal=int(state.get("literal",0))
         impossible=true
         computed=true
      } elif a_value==0 {
         state=sat__sat_gate_and(state,equal,0-b)
         equal=int(state.get("literal",0))
         computed=true
      } elif a_value==1 {
         state=sat__sat_gate_and(state,equal,b)
         equal=int(state.get("literal",0))
         computed=true
      } elif b_value==0 {
         state=sat__sat_gate_and(state,equal,0-a)
         equal=int(state.get("literal",0))
         computed=true
      } elif b_value==1 {
         state=sat__sat_gate_and(state,equal,a)
         equal=int(state.get("literal",0))
         computed=true
      } elif equal_value==1 {
         state=sat__sat_gate_xor(state,a,b)
         equal=0-int(state.get("literal",0))
         computed=true
      }
      if !computed {
         state=sat__sat_bool_fresh(state)
         def next=int(state.get("literal",0))
         state=sat__sat_bool_clause(state,[0-next,equal])
         state=sat__sat_bool_clause(state,[0-next,a,0-b])
         state=sat__sat_bool_clause(state,[0-next,0-a,b])
         state=sat__sat_bool_clause(state,[0-equal,0-a,0-b,next])
         state=sat__sat_bool_clause(state,[0-equal,a,b,next])
         equal=next
      }
      i+=1
   }
   return state.set("literal",equal)
}

fn sat__sat_qfbv_ult_bits(dict initial,list<int> left,list<int> right,bool signed_order=false) dict {
   if left.len!=right.len||left.len==0 { return initial.set("supported",false) }
   mut dict state=sat__sat_gate_constant(initial,false)
   mut int less=int(state.get("literal",0))
   ;; Each new bit overrides the lower-bit comparison when the bits differ.
   mut int i=0
   while i<left.len {
      mut int left_bit=int(left[i])
      mut int right_bit=int(right[i])
      if signed_order&&i==left.len-1 {
         left_bit=0-left_bit
         right_bit=0-right_bit
      }
      def a_value=sat__sat_known_literal_value(state,left_bit)
      def b_value=sat__sat_known_literal_value(state,right_bit)
      def l_value=sat__sat_known_literal_value(state,less)
      mut bool computed=false
      if left_bit==right_bit || (a_value>=0 && b_value>=0 && a_value==b_value) {
         computed=true
      } elif left_bit==0-right_bit || (a_value>=0 && b_value>=0 && a_value!=b_value) {
         less=right_bit
         state=state.set("literal",less)
         computed=true
      } elif a_value==0 {
         state=sat__sat_gate_or(state,right_bit,less)
         less=int(state.get("literal",0))
         computed=true
      } elif a_value==1 {
         state=sat__sat_gate_and(state,right_bit,less)
         less=int(state.get("literal",0))
         computed=true
      } elif b_value==0 {
         state=sat__sat_gate_and(state,0-left_bit,less)
         less=int(state.get("literal",0))
         computed=true
      } elif b_value==1 {
         state=sat__sat_gate_or(state,0-left_bit,less)
         less=int(state.get("literal",0))
         computed=true
      } elif l_value==0 {
         state=sat__sat_gate_and(state,0-left_bit,right_bit)
         less=int(state.get("literal",0))
         computed=true
      } elif l_value==1 {
         state=sat__sat_gate_or(state,0-left_bit,right_bit)
         less=int(state.get("literal",0))
         computed=true
      }
      if !computed {
         state=sat__sat_bool_fresh(state)
         def next=int(state.get("literal",0))
         state=sat__sat_bool_clause(state,[left_bit,right_bit,less,0-next])
         state=sat__sat_bool_clause(state,[left_bit,right_bit,0-less,next])
         state=sat__sat_bool_clause(state,[left_bit,0-right_bit,next])
         state=sat__sat_bool_clause(state,[0-left_bit,right_bit,0-next])
         state=sat__sat_bool_clause(state,[0-left_bit,0-right_bit,less,0-next])
         state=sat__sat_bool_clause(state,[0-left_bit,0-right_bit,0-less,next])
         less=next
      }
      i+=1
   }
   state.set("literal",less)
}

fn sat__sat_str_lt(str left,str right) bool {
   mut int i=0
   def limit=min(left.len,right.len)
   while i<limit {
      def a=load8(left,i)
      def b=load8(right,i)
      if a!=b { return a<b }
      i+=1
   }
   left.len<right.len
}

fn sat__sat_sorted_strings(list<str> values) list<str> {
   mut list<str> sorted=[]
   mut int i=0
   while i<values.len {
      def value=values[i]
      mut list<str> next=[]
      mut bool placed=false
      mut int j=0
      while j<sorted.len {
         if !placed && sat__sat_str_lt(value,sorted[j]) {
            next=next.append(value)
            placed=true
         }
         next=next.append(sorted[j])
         j+=1
      }
      if !placed { next=next.append(value) }
      sorted=next
      i+=1
   }
   sorted
}

fn sat__sat_ac_keys(dict expression,str kind,int depth) list<str> {
   if depth>64 { return ["deep"] }
   if to_str(expression.get("kind",""))==kind &&
   expression.contains("left") && expression.contains("right") {
      def left=sat__sat_ac_keys(expression.get("left",dict()),kind,depth+1)
      def right=sat__sat_ac_keys(expression.get("right",dict()),kind,depth+1)
      mut list<str> combined=[]
      mut int i=0
      while i<left.len { combined=combined.append(left[i]) i+=1 }
      i=0
      while i<right.len { combined=combined.append(right[i]) i+=1 }
      return combined
   }
   [sat__sat_expr_key(expression,depth+1)]
}

fn sat__sat_expr_key(dict expression,int depth=0) str {
   "Canonical structural key for cheap equality checks and caching. Commutative
   and associative BV/Boolean operators are ordered canonically so equivalent
   operand permutations produce the same key."
   if depth>64 { return "deep" }
   def kind=to_str(expression.get("kind",""))
   if kind=="const" {
      return "c"+to_str(int(expression.get("bits",0)))+":"+
         to_str(expression.get("value",0))
   }
   if kind=="var" {
      return "v"+to_str(int(expression.get("bits",0)))+":"+
         to_str(expression.get("sort",""))+":"+to_str(expression.get("name",""))
   }
   if kind=="bool_const" {
      return "bc:"+to_str(expression.get("value",false))
   }
   if kind=="int_const" {
      return "ic:"+to_str(expression.get("value",0))
   }
   if kind=="int_var" {
      return "iv:"+to_str(expression.get("name",""))
   }
   if kind=="ite" {
      return "ite:"+to_str(int(expression.get("bits",0)))+":"+
         sat__sat_expr_key(expression.get("condition",dict()),depth+1)+":"+
         sat__sat_expr_key(expression.get("when_true",dict()),depth+1)+":"+
         sat__sat_expr_key(expression.get("when_false",dict()),depth+1)
   }
   if kind=="add"||kind=="mul"||kind=="and"||kind=="or"||kind=="xor"||
   kind=="bool_and"||kind=="bool_or"||kind=="bool_xor"||
   kind=="int_add"||kind=="int_mul" {
      def keys=sat__sat_sorted_strings(
         sat__sat_ac_keys(expression,kind,0))
      mut str out=kind+"("
      mut int i=0
      while i<keys.len {
         if i>0 { out=out+";" }
         out=out+keys[i]
         i+=1
      }
      return out+")"
   }
   if expression.contains("left") && expression.contains("right") {
      def lk=sat__sat_expr_key(expression.get("left",dict()),depth+1)
      def rk=sat__sat_expr_key(expression.get("right",dict()),depth+1)
      def commutative=kind=="eq"||kind=="ne"||kind=="bool_iff"
      if commutative && sat__sat_str_lt(rk,lk) {
         def swapped=lk
         lk=rk
         rk=swapped
      }
      return kind+":"+to_str(int(expression.get("bits",0)))+":"+lk+"|"+rk
   }
   if expression.contains("value") {
      return kind+":"+to_str(int(expression.get("bits",0)))+":"+
         sat__sat_expr_key(expression.get("value",dict()),depth+1)
   }
   if expression.contains("extra_bits") || expression.contains("high") ||
   expression.contains("low") {
      return kind+":"+to_str(int(expression.get("bits",0)))+":"+
         to_str(int(expression.get("high",0)))+":"+
         to_str(int(expression.get("low",0)))+":"+
         to_str(int(expression.get("extra_bits",0)))+":"+
         sat__sat_expr_key(expression.get("value",dict()),depth+1)
   }
   kind+":"+to_str(int(expression.get("bits",0)))
}

fn sat__sat_poly_norm(any value,int width) any {
   def modulus=big.bigint_lshift(big.bigint_from_int(1),width)
   nt.mod(nt.Z(value),modulus)
}

fn sat__sat_poly_factor_key(list<str> factors) str {
   def sorted=sat__sat_sorted_strings(factors)
   mut str out=""
   mut int i=0
   while i<sorted.len {
      def factor=sorted[i]
      out=out+to_str(factor.len)+":"+factor
      i+=1
   }
   out
}

fn sat__sat_poly_merge(list<dict> terms,str key,list<str> factors,
   any coeff,int width) list<dict> {
   def normalized=sat__sat_poly_norm(coeff,width)
   mut list<dict> result=terms
   mut int found=-1
   mut int i=0
   while i<result.len {
      if to_str(result[i].get("k",""))==key {
         found=i
         break
      }
      i+=1
   }
   if found>=0 {
      def old=result[found].get("c",0)
      def combined=sat__sat_poly_norm(
         big.bigint_add(nt.Z(old),normalized),width)
      result[found]={"k":key,"f":factors,"c":combined}
   } else {
      result=result.append({"k":key,"f":factors,"c":normalized})
   }
   result
}

fn sat__sat_poly_add(list<dict> left,list<dict> right,bool subtract,
   int width) list<dict> {
   mut list<dict> result=[]
   mut int i=0
   while i<left.len {
      result=result.append(left[i])
      i+=1
   }
   i=0
   while i<right.len {
      def term=right[i]
      def raw=term.get("c",0)
      def signed=subtract?
         big.bigint_sub(big.bigint_from_int(0),nt.Z(raw)):nt.Z(raw)
      result=sat__sat_poly_merge(result,to_str(term.get("k","")),
         term.get("f",[]),signed,width)
      i+=1
   }
   result
}

fn sat__sat_poly_scale(list<dict> terms,any factor,int width) list<dict> {
   mut list<dict> result=[]
   mut int i=0
   while i<terms.len {
      def term=terms[i]
      def scaled=big.bigint_mul(nt.Z(term.get("c",0)),nt.Z(factor))
      result=result.append({"k":to_str(term.get("k","")),
         "f":term.get("f",[]),"c":sat__sat_poly_norm(scaled,width)})
      i+=1
   }
   result
}

fn sat__sat_poly_mul(list<dict> left,list<dict> right,int width) dict {
   if left.len*right.len>256 { return {"ok":false} }
   mut list<dict> result=[]
   mut int i=0
   while i<left.len {
      def a=left[i]
      def af=a.get("f",[])
      mut int j=0
      while j<right.len {
         def b=right[j]
         def bf=b.get("f",[])
         mut list<str> factors=[]
         mut int fi=0
         while fi<af.len { factors=factors.append(af[fi]) fi+=1 }
         fi=0
         while fi<bf.len { factors=factors.append(bf[fi]) fi+=1 }
         def key=sat__sat_poly_factor_key(factors)
         def coeff=big.bigint_mul(nt.Z(a.get("c",0)),nt.Z(b.get("c",0)))
         result=sat__sat_poly_merge(result,key,factors,coeff,width)
         j+=1
      }
      i+=1
   }
   {"ok":true,"terms":result}
}

fn sat__sat_poly_of_expr(dict expression,int width,int depth) dict {
   if depth>64 { return {"ok":false} }
   if to_str(expression.get("sort","bv"))!="bv" ||
   int(expression.get("bits",0))!=width || width<=0 || width>64 {
      return {"ok":false}
   }
   def kind=to_str(expression.get("kind",""))
   if kind=="const" {
      return {"ok":true,"terms":[{"k":"","f":[],
         "c":sat__sat_poly_norm(expression.get("value",0),width)}]}
   }
   if kind=="add"||kind=="sub" {
      def left=sat__sat_poly_of_expr(expression.get("left",dict()),
         width,depth+1)
      if !left.get("ok",false) { return left }
      def right=sat__sat_poly_of_expr(expression.get("right",dict()),
         width,depth+1)
      if !right.get("ok",false) { return right }
      return {"ok":true,"terms":sat__sat_poly_add(
         left.get("terms",[]),right.get("terms",[]),kind=="sub",width)}
   }
   if kind=="mul" {
      def left=sat__sat_poly_of_expr(expression.get("left",dict()),
         width,depth+1)
      if !left.get("ok",false) { return left }
      def right=sat__sat_poly_of_expr(expression.get("right",dict()),
         width,depth+1)
      if !right.get("ok",false) { return right }
      return sat__sat_poly_mul(left.get("terms",[]),right.get("terms",[]),
         width)
   }
   if kind=="neg" {
      def inner=sat__sat_poly_of_expr(expression.get("value",dict()),
         width,depth+1)
      if !inner.get("ok",false) { return inner }
      return {"ok":true,"terms":sat__sat_poly_scale(
         inner.get("terms",[]),big.bigint_from_int(-1),width)}
   }
   ;; Any other BV expression is treated as an opaque ring atom; its
   ;; canonical structural key identifies repeated occurrences.
   def atom=sat__sat_expr_key(expression,depth+1)
   def factors=[atom]
   def key=sat__sat_poly_factor_key(factors)
   {"ok":true,"terms":[{"k":key,"f":factors,"c":
      big.bigint_from_int(1)}]}
}

fn sat__sat_bv_poly_key(dict expression,int width) dict {
   def converted=sat__sat_poly_of_expr(expression,width,0)
   if !converted.get("ok",false) { return {"ok":false} }
   def raw=converted.get("terms",[])
   mut list<dict> terms=[]
   mut int i=0
   while i<raw.len {
      def term=raw[i]
      def coeff=term.get("c",0)
      if !big.bigint_eq(nt.Z(coeff),big.bigint_from_int(0)) {
         terms=terms.append(term)
      }
      i+=1
   }
   if terms.len>128 { return {"ok":false} }
   ;; Sort terms by canonical monomial key.
   mut list<dict> sorted=[]
   i=0
   while i<terms.len {
      def term=terms[i]
      def key=to_str(term.get("k",""))
      mut list<dict> next=[]
      mut bool placed=false
      mut int j=0
      while j<sorted.len {
         if !placed && sat__sat_str_lt(key,to_str(sorted[j].get("k",""))) {
            next=next.append(term)
            placed=true
         }
         next=next.append(sorted[j])
         j+=1
      }
      if !placed { next=next.append(term) }
      sorted=next
      i+=1
   }
   mut str key="p"
   i=0
   while i<sorted.len {
      def term=sorted[i]
      key=key+"|"+to_str(term.get("k",""))+"="+
         nt.bigint_to_str(nt.Z(term.get("c",0)))
      i+=1
   }
   {"ok":true,"key":key}
}

fn sat__sat_bv_poly_equal(dict left,dict right,int width) bool {
   def lk=sat__sat_bv_poly_key(left,width)
   if !lk.get("ok",false) { return false }
   def rk=sat__sat_bv_poly_key(right,width)
   if !rk.get("ok",false) { return false }
   to_str(lk.get("key",""))==to_str(rk.get("key",""))
}

fn sat__sat_qfbv_expr_bit0(dict state,dict expression) int {
   def kind=to_str(expression.get("kind",""))
   def width=int(expression.get("bits",0))
   if width<=0 || to_str(expression.get("sort","bv"))!="bv" { return -1 }
   if kind=="const" {
      def raw=expression.get("value",0)
      if is_int(raw) { return int(raw)&1 }
      return big.bigint_eq(big.bigint_and(nt.Z(raw),big.bigint_from_int(1)),
         big.bigint_from_int(0))?0:1
   }
   if kind=="var" {
      def name=to_str(expression.get("name",""))
      def fixed=state.get("fixed_bv",dict()).get(name,dict())
      if to_str(fixed.get("kind",""))=="const" &&
      int(fixed.get("bits",0))==width {
         return sat__sat_qfbv_expr_bit0(state,fixed)
      }
      def partial=state.get("fixed_bits",dict()).get(name,[])
      if partial.len>0 && int(partial[0])>=0 {
         return int(partial[0])==0?0:1
      }
   }
   -1
}

fn sat__sat_qfbv_mul_eq_low_conflict(dict state,str kind,dict left, dict right) bool {
   if kind!="eq"&&kind!="ne" { return false }
   mut bool have_mul=false
   mut dict multiplication=dict()
   mut dict constant=dict()
   def left_kind=to_str(left.get("kind",""))
   def right_kind=to_str(right.get("kind",""))
   if left_kind=="const"&&right_kind=="mul" {
      have_mul=true
      multiplication=right
      constant=left
   } elif right_kind=="const"&&left_kind=="mul" {
      have_mul=true
      multiplication=left
      constant=right
   }
   if !have_mul { return false }
   def width=int(multiplication.get("bits",0))
   if width<=0 || int(constant.get("bits",0))!=width ||
   to_str(constant.get("sort","bv"))!="bv" { return false }
   def factor_left=multiplication.get("left",dict())
   def factor_right=multiplication.get("right",dict())
   def a=sat__sat_qfbv_expr_bit0(state,factor_left)
   def b=sat__sat_qfbv_expr_bit0(state,factor_right)
   def product_bit=(a==0||b==0)?0:((a==1&&b==1)?1:-1)
   if product_bit<0 { return false }
   def target_bit=sat__sat_qfbv_expr_bit0(state,constant)
   if target_bit<0 { return false }
   product_bit!=target_bit
}

fn sat__sat_qfbv_const_bit(dict constant,int width,int bit) int {
   if bit<0 || bit>=width { return -1 }
   def raw=constant.get("value",0)
   if is_int(raw) { return (int(raw)>>bit)&1 }
   def masked=big.bigint_and(big.bigint_rshift(nt.Z(raw),bit),
      big.bigint_from_int(1))
   big.bigint_eq(masked,big.bigint_from_int(0))?0:1
}

fn sat__sat_fixed_merge(dict maps,str name,int width,list<int> values) dict {
   mut list<int> existing=[]
   if maps.contains(name) {
      def old=maps.get(name,[])
      mut int i=0
      while i<width {
         existing=existing.append(i<old.len?int(old[i]):-1)
         i+=1
      }
   } else {
      mut int i=0
      while i<width { existing=existing.append(-1) i+=1 }
   }
   mut bool conflict=false
   mut int i=0
   while i<values.len && i<width {
      def wanted=int(values[i])
      if wanted>=0 {
         def current=int(existing[i])
         if current>=0 && current!=wanted {
            conflict=true
         } else { existing[i]=wanted }
      }
      i+=1
   }
   {"bits":maps.set(name,existing),"conflict":conflict}
}

fn sat__sat_qfbv_fixed_bits(list<dict> assertions) dict {
   "Extract partial bit assignments implied by top-level BV equalities such as
   (x & mask) == c, (x | mask) == c, (x xor c) == k and extract(x,h,l) == c.
   These are ordinary conjuncts, so substituting fixed bits is sound and lets
   constant propagation prune CNF gates before solving."
   mut dict maps=dict()
   mut bool conflict=false
   mut int i=0
   while i<assertions.len && !conflict {
      def assertion=assertions[i]
      if to_str(assertion.get("kind",""))=="eq" &&
      to_str(assertion.get("sort",""))=="bool" {
         def left=assertion.get("left",dict())
         def right=assertion.get("right",dict())
         def lk=to_str(left.get("kind",""))
         def rk=to_str(right.get("kind",""))
         mut dict target=dict()
         mut dict constant=dict()
         if lk=="const"&&rk!="const" { target=right constant=left }
         elif rk=="const"&&lk!="const" { target=left constant=right }
         if target.len>0 && to_str(target.get("sort","bv"))=="bv" &&
         to_str(constant.get("sort","bv"))=="bv" {
            def width=int(target.get("bits",0))
            if width>0 && width<=64 &&
            int(constant.get("bits",0))==width {
               def kind=to_str(target.get("kind",""))
               def target_name=""
               mut list<int> assignments=[]
               if kind=="var" {
                  target_name=to_str(target.get("name",""))
                  mut int bit=0
                  while bit<width {
                     assignments=assignments.append(
                        sat__sat_qfbv_const_bit(constant,width,bit))
                     bit+=1
                  }
               } elif kind=="xor" {
                  def a=target.get("left",dict())
                  def b=target.get("right",dict())
                  mut dict variable=dict()
                  mut dict mask=dict()
                  if to_str(a.get("kind",""))=="const" &&
                  to_str(b.get("kind",""))=="var" { variable=b mask=a }
                  elif to_str(b.get("kind",""))=="const" &&
                  to_str(a.get("kind",""))=="var" { variable=a mask=b }
                  if variable.len>0 &&
                  int(variable.get("bits",0))==width &&
                  int(mask.get("bits",0))==width {
                     target_name=to_str(variable.get("name",""))
                     mut int bit=0
                     while bit<width {
                        assignments=assignments.append(
                           sat__sat_qfbv_const_bit(constant,width,bit)^
                           sat__sat_qfbv_const_bit(mask,width,bit))
                        bit+=1
                     }
                  }
               } elif kind=="and"||kind=="or" {
                  def a=target.get("left",dict())
                  def b=target.get("right",dict())
                  mut dict variable=dict()
                  mut dict mask=dict()
                  if to_str(a.get("kind",""))=="const" &&
                  to_str(b.get("kind",""))=="var" { variable=b mask=a }
                  elif to_str(b.get("kind",""))=="const" &&
                  to_str(a.get("kind",""))=="var" { variable=a mask=b }
                  if variable.len>0 &&
                  int(variable.get("bits",0))==width &&
                  int(mask.get("bits",0))==width {
                     target_name=to_str(variable.get("name",""))
                     mut int bit=0
                     while bit<width {
                        def mask_bit=sat__sat_qfbv_const_bit(mask,width,bit)
                        def result_bit=sat__sat_qfbv_const_bit(
                           constant,width,bit)
                        if kind=="and" {
                           if mask_bit==1 {
                              assignments=assignments.append(result_bit)
                           } else {
                              if result_bit==1 { conflict=true }
                              assignments=assignments.append(-1)
                           }
                        } else {
                           if mask_bit==0 {
                              assignments=assignments.append(result_bit)
                           } else {
                              if result_bit==0 { conflict=true }
                              assignments=assignments.append(-1)
                           }
                        }
                        bit+=1
                     }
                  }
               } elif kind=="extract" {
                  def source=target.get("value",dict())
                  def low=int(target.get("low",0))
                  if to_str(source.get("kind",""))=="var" &&
                  int(source.get("bits",0))>=low+width && low>=0 {
                     target_name=to_str(source.get("name",""))
                     def source_width=int(source.get("bits",0))
                     mut list<int> source_values=[]
                     mut int bit=0
                     while bit<source_width {
                        source_values=source_values.append(-1)
                        bit+=1
                     }
                     bit=0
                     while bit<width {
                        source_values[low+bit]=sat__sat_qfbv_const_bit(
                           constant,width,bit)
                        bit+=1
                     }
                     if target_name.len>0 {
                        def merged=sat__sat_fixed_merge(maps,target_name,
                           source_width,source_values)
                        maps=merged.get("bits",maps)
                        if merged.get("conflict",false) { conflict=true }
                     }
                     target_name=""
                  }
               }
               if target_name.len>0 && !conflict {
                  def merged=sat__sat_fixed_merge(maps,target_name,
                     width,assignments)
                  maps=merged.get("bits",maps)
                  if merged.get("conflict",false) { conflict=true }
               }
            }
         }
      }
      i+=1
   }
   {"bits":maps,"conflict":conflict}
}

fn sat__sat_qfbv_compare(dict initial,dict expression,int depth=0) dict {
   if depth>256 { return initial.set("supported",false) }
   def kind=to_str(expression.get("kind",""))
   def left_expr=expression.get("left",dict())
   def right_expr=expression.get("right",dict())
   if sat__sat_qfbv_mul_eq_low_conflict(initial,kind,left_expr,right_expr) {
      def conflict_state=sat__sat_gate_constant(initial,kind=="ne")
      def conflict_literal=int(conflict_state.get("literal",0))
      return conflict_state.set("literal",conflict_literal)
   }
   if kind=="eq"||kind=="ne"||kind=="ult"||kind=="ule"||kind=="ugt"||
   kind=="uge"||kind=="slt"||kind=="sle"||kind=="sgt"||kind=="sge" {
      def width=int(left_expr.get("bits",0))
      def same=to_str(left_expr.get("sort","bv"))=="bv" &&
         to_str(right_expr.get("sort","bv"))=="bv" &&
         width>0 && width<=64 &&
         int(right_expr.get("bits",0))==width &&
         (sat__sat_bv_poly_equal(left_expr,right_expr,width) ||
            sat__sat_expr_key(left_expr)==sat__sat_expr_key(right_expr))
      if same {
         def equal_order=kind=="eq"||kind=="ule"||kind=="uge"||
            kind=="sle"||kind=="sge"
         def constant_state=sat__sat_gate_constant(initial,equal_order)
         def constant_literal=int(constant_state.get("literal",0))
         return constant_state.set("literal",constant_literal)
      }
   }
   if kind=="eq"||kind=="ne"||kind=="ult"||kind=="ule"||kind=="ugt"||
   kind=="uge"||kind=="slt"||kind=="sle"||kind=="sgt"||kind=="sge" {
      def bool_left=left_expr
      def bool_right=right_expr
      if to_str(bool_left.get("sort",""))=="bool" &&
      to_str(bool_right.get("sort",""))=="bool" &&
      sat__sat_expr_key(bool_left)==sat__sat_expr_key(bool_right) {
         def equal_order=kind=="eq"||kind=="ule"||kind=="uge"||
            kind=="sle"||kind=="sge"
         def constant_state=sat__sat_gate_constant(initial,equal_order)
         def constant_literal=int(constant_state.get("literal",0))
         return constant_state.set("literal",constant_literal)
      }
   }
   if to_str(left_expr.get("sort",""))=="bool"&&
   to_str(right_expr.get("sort",""))=="bool"&&
   (kind=="eq"||kind=="ne") {
      mut dict state=sat__sat_bool_encode(initial,left_expr,depth+1)
      if !state.get("supported",true) { return state }
      def left=int(state.get("literal",0))
      state=sat__sat_bool_encode(state,right_expr,depth+1)
      if !state.get("supported",true) { return state }
      def right=int(state.get("literal",0))
      state=sat__sat_gate_xor(state,left,right)
      def different=int(state.get("literal",0))
      return state.set("literal",kind=="eq"?0-different:different)
   }
   mut dict state=sat__sat_qfbv_bits(initial,left_expr,depth+1)
   if !state.get("supported",true) { return state }
   def left=state.get("bv_bits",[])
   state=sat__sat_qfbv_bits(state,right_expr,depth+1)
   if !state.get("supported",true) { return state }
   def right=state.get("bv_bits",[])
   if left.len!=right.len||left.len==0 { return state.set("supported",false) }
   if kind=="eq"||kind=="ne" {
      state=sat__sat_qfbv_equal_bits(state,left,right)
      if kind=="ne" { state=state.set("literal",0-int(state.get("literal",0))) }
      return state
   }
   if kind!="ult"&&kind!="ule"&&kind!="ugt"&&kind!="uge"&&
   kind!="slt"&&kind!="sle"&&kind!="sgt"&&kind!="sge" {
      return state.set("supported",false)
   }
   def signed_order=kind=="slt"||kind=="sle"||kind=="sgt"||kind=="sge"
   state=sat__sat_qfbv_ult_bits(state,left,right,signed_order)
   def less=int(state.get("literal",0))
   if kind=="ule"||kind=="sle"||kind=="ugt"||kind=="sgt" {
      state=sat__sat_qfbv_equal_bits(state,left,right)
      def equal=int(state.get("literal",0))
      if kind=="ule"||kind=="sle" {
         state=sat__sat_gate_or(state,less,equal)
      } else {
         state=sat__sat_gate_or(state,less,equal)
         state=state.set("literal",0-int(state.get("literal",0)))
      }
   } elif kind=="uge"||kind=="sge" {
      state=state.set("literal",0-less)
   } else { state=state.set("literal",less) }
   state
}

fn sat__sat_bool_encode(dict initial,dict expression,int depth=0) dict {
   if depth>256 { return initial.set("supported",false) }
   if to_str(expression.get("sort",""))!="bool"||
   int(expression.get("bits",0))!=1 {
      return initial.set("supported",false)
   }
   def kind=to_str(expression.get("kind",""))
   mut dict state=initial
   if kind=="bool_const" {
      return sat__sat_gate_constant(state,expression.get("value",false))
   }
   if kind=="var" {
      def name=to_str(expression.get("name",""))
      if name.len==0 { return state.set("supported",false) }
      if state.get("bv_atoms",dict()).contains(name) {
         return state.set("supported",false)
      }
      def atoms=state.get("atoms",dict())
      if atoms.contains(name) {
         def cached_literal=int(atoms.get(name,0))
         return state.set("literal",cached_literal)
      }
      state=sat__sat_bool_fresh(state)
      def literal=int(state.get("literal",0))
      return state.set("atoms",atoms.set(name,literal))
   }
   if kind=="bool_not" {
      state=sat__sat_bool_encode(state,expression.get("value",dict()),depth+1)
      if !state.get("supported",true) { return state }
      return state.set("literal",0-int(state.get("literal",0)))
   }
   if kind=="eq"||kind=="ne"||kind=="ult"||kind=="ule"||kind=="ugt"||
   kind=="uge"||kind=="slt"||kind=="sle"||kind=="sgt"||kind=="sge" {
      return sat__sat_qfbv_compare(state,expression,depth+1)
   }
   if kind!="bool_and"&&kind!="bool_or"&&kind!="bool_xor"&&
   kind!="bool_implies"&&kind!="bool_iff"&&kind!="ite" {
      return state.set("supported",false)
   }
   mut int left=0
   mut int right=0
   mut int condition=0
   if kind=="ite" {
      state=sat__sat_bool_encode(state,expression.get("condition",dict()),depth+1)
      if !state.get("supported",true) { return state }
      condition=int(state.get("literal",0))
      state=sat__sat_bool_encode(state,expression.get("when_true",dict()),depth+1)
      if !state.get("supported",true) { return state }
      left=int(state.get("literal",0))
      state=sat__sat_bool_encode(state,expression.get("when_false",dict()),depth+1)
      if !state.get("supported",true) { return state }
      right=int(state.get("literal",0))
   } else {
      state=sat__sat_bool_encode(state,expression.get("left",dict()),depth+1)
      if !state.get("supported",true) { return state }
      left=int(state.get("literal",0))
      state=sat__sat_bool_encode(state,expression.get("right",dict()),depth+1)
      if !state.get("supported",true) { return state }
      right=int(state.get("literal",0))
   }
   if kind=="bool_and" { return sat__sat_gate_and(state,left,right) }
   if kind=="bool_or" { return sat__sat_gate_or(state,left,right) }
   if kind=="bool_xor" { return sat__sat_gate_xor(state,left,right) }
   if kind=="bool_iff" {
      state=sat__sat_gate_xor(state,left,right)
      return state.set("literal",0-int(state.get("literal",0)))
   }
   if kind=="bool_implies" { return sat__sat_gate_or(state,0-left,right) }
   sat__sat_gate_mux(state,condition,left,right)
}

fn sat__sat_qfbv_direct_product_witness(list<dict> expressions,int decision_limit) dict {
   "A single unconstrained BV multiplication equality has an inexpensive SAT
   witness: x=1 and y=target, modulo 2^width. Never report UNSAT here ;
   verify the complete original Boolean assertion first."
   if expressions.len!=1 || decision_limit<=0 { return {"supported":false} }
   def condition=expressions[0]
   if to_str(condition.get("kind",""))!="eq" ||
   to_str(condition.get("sort",""))!="bool" { return {"supported":false} }
   def left=condition.get("left",dict())
   def right=condition.get("right",dict())
   def left_mul=to_str(left.get("kind",""))=="mul"
   def right_mul=to_str(right.get("kind",""))=="mul"
   if left_mul==right_mul { return {"supported":false} }
   def product=left_mul?left:right
   def constant=left_mul?right:left
   if to_str(constant.get("kind",""))!="const" ||
   to_str(constant.get("sort","bv"))!="bv" {
      return {"supported":false}
   }
   def lhs=product.get("left",dict())
   def rhs=product.get("right",dict())
   if to_str(lhs.get("kind",""))!="var" ||
   to_str(rhs.get("kind",""))!="var" ||
   to_str(lhs.get("sort","bv"))!="bv" ||
   to_str(rhs.get("sort","bv"))!="bv" {
      return {"supported":false}
   }
   def bits=int(product.get("bits",0))
   if bits<=0 || bits>12 || int(lhs.get("bits",0))!=bits ||
   int(rhs.get("bits",0))!=bits || int(constant.get("bits",0))!=bits {
      return {"supported":false}
   }
   def lhs_name=to_str(lhs.get("name",""))
   def rhs_name=to_str(rhs.get("name",""))
   if lhs_name.len==0 || rhs_name.len==0 { return {"supported":false} }
   def target=int(constant.get("value",0))&((1<<bits)-1)
   mut dict model=dict().set(lhs_name,1)
   model=model.set(rhs_name,target)
   def evaluated=expr_eval(condition,model)
   if evaluated.get("known",false) && !evaluated.contains("error") &&
   int(evaluated.get("value",0))==1 {
      return {"supported":true,"status":"sat","model":model,
         "decisions":0,"conflicts":0,"strategy":"verified_product_witness"}
   }
   model=dict().set(lhs_name,target)
   model=model.set(rhs_name,1)
   def reversed=expr_eval(condition,model)
   if reversed.get("known",false) && !reversed.contains("error") &&
   int(reversed.get("value",0))==1 {
      return {"supported":true,"status":"sat","model":model,
         "decisions":0,"conflicts":0,"strategy":"verified_product_witness"}
   }
   {"supported":false}
}

fn sat__sat_qfbv_constant(dict expression,int width) any {
   if to_str(expression.get("kind",""))!="const"||
   int(expression.get("bits",0))!=width||
   to_str(expression.get("sort","bv"))!="bv" { return nil }
   nt.mod(nt.Z(expression.get("value",0)),
      big.bigint_lshift(big.bigint_from_int(1),width))
}

fn sat__sat_qfbv_same_variable(dict left,dict right,int width) bool {
   to_str(left.get("kind",""))=="var"&&
   to_str(right.get("kind",""))=="var"&&
   to_str(left.get("sort","bv"))=="bv"&&
   to_str(right.get("sort","bv"))=="bv"&&
   int(left.get("bits",0))==width&&int(right.get("bits",0))==width&&
   to_str(left.get("name",""))==to_str(right.get("name",""))&&
   to_str(left.get("name","" )).len>0
}

fn sat__sat_qfbv_power2_exponent(bigint value,int width) int {
   def one=big.bigint_from_int(1)
   def zero=big.bigint_from_int(0)
   if big.bigint_cmp(value,zero)<=0 { return -1 }
   mut bigint remaining=value
   mut int shift=0
   while shift<width {
      if big.bigint_eq(remaining,one) { return shift }
      if !big.bigint_eq(big.bigint_and(remaining,one),zero) { return -1 }
      remaining=big.bigint_rshift(remaining,1)
      shift+=1
   }
   -1
}

fn sat__sat_qfbv_rewrite_theorem(list<dict> expressions) dict {
   "Recognize exact division/remainder bitvector rewrite proof goals. These
   rules are sound for the matched BV widths and constants ; every other
   formula falls through to the SAT solver."
   if expressions.len<1||expressions.len>2 { return {"supported":false} }
   mut dict inequality=dict()
   mut int i=0
   while i<expressions.len {
      def kind=to_str(expressions[i].get("kind",""))
      if kind=="ne" {
         if inequality.len>0 { return {"supported":false} }
         inequality=expressions[i]
      } elif kind=="bool_not" {
         if inequality.len>0 { return {"supported":false} }
         def child=expressions[i].get("value",dict())
         if to_str(child.get("kind",""))!="eq" { return {"supported":false} }
         inequality=child
      }
      i+=1
   }
   if inequality.len==0||to_str(inequality.get("sort",""))!="bool" {
      return {"supported":false}
   }
   mut dict left=inequality.get("left",dict())
   mut dict right=inequality.get("right",dict())
   if to_str(left.get("kind",""))=="lshr"||
   to_str(left.get("kind",""))=="and"||
   to_str(left.get("kind",""))=="ashr" {
      def swap=left
      left=right
      right=swap
   }
   def width=int(left.get("bits",0))
   if width<=0||width>64||int(right.get("bits",0))!=width { return {"supported":false} }
   if expressions.len==1&&to_str(left.get("kind",""))=="udiv"&&
   to_str(right.get("kind",""))=="lshr" {
      def dividend=left.get("left",dict())
      def divisor=sat__sat_qfbv_constant(left.get("right",dict()),width)
      def shift=sat__sat_qfbv_constant(right.get("right",dict()),width)
      if divisor==nil||shift==nil||
      !sat__sat_qfbv_same_variable(dividend,right.get("left",dict()),width) {
         return {"supported":false}
      }
      def exponent=sat__sat_qfbv_power2_exponent(divisor,width)
      if exponent>=0&&big.bigint_eq(shift,big.bigint_from_int(exponent)) {
         return {"supported":true,"status":"unsat","model":dict(),
            "decisions":0,"conflicts":0,"strategy":"qfbv_udiv_power2_rewrite"}
      }
   }
   if expressions.len==1&&to_str(left.get("kind",""))=="urem"&&
   to_str(right.get("kind",""))=="and" {
      def dividend=left.get("left",dict())
      def divisor=sat__sat_qfbv_constant(left.get("right",dict()),width)
      mut dict mask_expr=right.get("left",dict())
      mut dict mask_constant_expr=right.get("right",dict())
      if to_str(mask_expr.get("kind",""))=="const" {
         def swap=mask_expr
         mask_expr=mask_constant_expr
         mask_constant_expr=swap
      }
      def mask=sat__sat_qfbv_constant(mask_constant_expr,width)
      if divisor!=nil&&mask!=nil&&
      sat__sat_qfbv_same_variable(dividend,mask_expr,width) {
         def exponent=sat__sat_qfbv_power2_exponent(divisor,width)
         if exponent>=0 {
            def expected=big.bigint_sub(divisor,big.bigint_from_int(1))
            if big.bigint_eq(mask,expected) {
               return {"supported":true,"status":"unsat","model":dict(),
                  "decisions":0,"conflicts":0,"strategy":"qfbv_urem_power2_mask_rewrite"}
            }
         }
      }
   }
   if expressions.len==2&&to_str(left.get("kind",""))=="sdiv"&&
   to_str(right.get("kind",""))=="ashr" {
      def dividend=left.get("left",dict())
      def divisor=sat__sat_qfbv_constant(left.get("right",dict()),width)
      def shift=sat__sat_qfbv_constant(right.get("right",dict()),width)
      if divisor!=nil&&shift!=nil&&
      sat__sat_qfbv_same_variable(dividend,right.get("left",dict()),width) {
         def exponent=sat__sat_qfbv_power2_exponent(divisor,width)
         if exponent>=0&&big.bigint_eq(shift,big.bigint_from_int(exponent)) {
            mut bool nonnegative_guard=false
            mut int guard_index=0
            while guard_index<expressions.len {
               def guard=expressions[guard_index]
               if to_str(guard.get("kind",""))=="sge"&&
               sat__sat_qfbv_same_variable(guard.get("left",dict()),dividend,width) {
                  def lower=sat__sat_qfbv_constant(guard.get("right",dict()),width)
                  if lower!=nil&&big.bigint_eq(lower,big.bigint_from_int(0)) {
                     nonnegative_guard=true
                  }
               }
               guard_index+=1
            }
            if nonnegative_guard {
               return {"supported":true,"status":"unsat","model":dict(),
                  "decisions":0,"conflicts":0,"strategy":"qfbv_sdiv_nonnegative_power2_rewrite"}
            }
         }
      }
   }
   {"supported":false}
}

fn sat__sat_bool_node_join(str kind,list<dict> nodes) dict {
   mut list<dict> items=[]
   mut int i=0
   while i<nodes.len {
      def node=nodes[i]
      if to_str(node.get("kind",""))==kind {
         def nested=node.get("items",[])
         mut int j=0
         while j<nested.len {
            items=items.append(nested[j])
            j+=1
         }
      } else { items=items.append(node) }
      i+=1
   }
   {"kind":kind,"items":items}
}

fn sat__sat_bool_cnf_node(dict initial,dict expression,bool negate,int depth) dict {
   "Convert pure Boolean formulas to negation-normal form without auxiliary
   Tseitin variables. Returns supported=false for mixed BV comparisons and
   other operators so the full bit-blaster still handles them."
   if depth>128 { return {"supported":false,"state":initial} }
   if to_str(expression.get("sort",""))!="bool"||
   int(expression.get("bits",0))!=1 {
      return {"supported":false,"state":initial}
   }
   def kind=to_str(expression.get("kind",""))
   mut dict state=initial
   if kind=="bool_const" {
      def raw=expression.get("value",false)
      def value=to_str(raw)=="true" || raw==true
      def truth=value!=negate
      return {"supported":true,"state":state,
         "node":{"kind":truth?"true":"false"}}
   }
   if kind=="var" {
      def name=to_str(expression.get("name",""))
      if name.len==0 || state.get("bv_atoms",dict()).contains(name) {
         return {"supported":false,"state":state}
      }
      def atoms=state.get("atoms",dict())
      mut int literal=0
      if atoms.contains(name) {
         literal=int(atoms.get(name,0))
      } else {
         state=sat__sat_bool_fresh(state)
         literal=int(state.get("literal",0))
         state=state.set("atoms",atoms.set(name,literal))
      }
      if negate { literal=0-literal }
      return {"supported":true,"state":state,
         "node":{"kind":"lit","literal":literal}}
   }
   if kind=="bool_not" {
      return sat__sat_bool_cnf_node(state,expression.get("value",dict()),
         !negate,depth+1)
   }
   if kind=="bool_and"||kind=="bool_or" {
      def out_kind=(kind=="bool_and")!=negate?"and":"or"
      def left_node=sat__sat_bool_cnf_node(state,
         expression.get("left",dict()),negate,depth+1)
      if !left_node.get("supported",false) { return left_node }
      state=left_node.get("state",state)
      def right_node=sat__sat_bool_cnf_node(state,
         expression.get("right",dict()),negate,depth+1)
      if !right_node.get("supported",false) { return right_node }
      state=right_node.get("state",state)
      return {"supported":true,"state":state,
         "node":sat__sat_bool_node_join(out_kind,
            [left_node.get("node",dict()),right_node.get("node",dict())])}
   }
   {"supported":false,"state":state}
}

fn sat__sat_bool_node_clauses(dict node,int depth=0) dict {
   if depth>128 { return {"supported":false} }
   def kind=to_str(node.get("kind",""))
   if kind=="true" { return {"supported":true,"clauses":[]} }
   if kind=="false" { return {"supported":true,"clauses":[[]]} }
   if kind=="lit" {
      def literal=int(node.get("literal",0))
      return {"supported":true,"clauses":[[literal]]}
   }
   if kind=="and" {
      mut list<list<int>> clauses=[]
      def items=node.get("items",[])
      mut int i=0
      while i<items.len {
         def converted=sat__sat_bool_node_clauses(items[i],depth+1)
         if !converted.get("supported",false) { return {"supported":false} }
         def nested=converted.get("clauses",[])
         mut int j=0
         while j<nested.len {
            clauses=clauses.append(nested[j])
            j+=1
         }
         i+=1
      }
      return {"supported":true,"clauses":clauses}
   }
   if kind=="or" {
      def items=node.get("items",[])
      mut list<int> literals=[]
      mut bool satisfied=false
      mut int i=0
      while i<items.len {
         def item=items[i]
         def item_kind=to_str(item.get("kind",""))
         if item_kind=="true" { satisfied=true }
         elif item_kind=="lit" {
            literals=literals.append(int(item.get("literal",0)))
         } elif item_kind!="false" {
            return {"supported":false}
         }
         i+=1
      }
      if satisfied { return {"supported":true,"clauses":[]} }
      if literals.len==0 { return {"supported":true,"clauses":[[]]} }
      return {"supported":true,"clauses":[literals]}
   }
   {"supported":false}
}

fn sat_solver_check_qfbv(list<dict> expressions,int decision_limit=100000,
   bool profile=false) dict {
   def start_ns=profile?sat_time.monotonic_ns():0
   def theorem=sat__sat_qfbv_rewrite_theorem(expressions)
   if theorem.get("supported",false) { return theorem }
   def candidate=sat__sat_qfbv_direct_product_witness(expressions,decision_limit)
   if candidate.get("supported",false) {
      if profile {
         def elapsed=sat_time.monotonic_ns()-start_ns
         return candidate.set("profile",{"encode_ns":0,"solve_ns":0,
               "verify_ns":elapsed,"variables":0,"clauses":0,
               "fixed_symbols":0,"fixed_hits":0})
      }
      return candidate
   }
   def fixed_info=sat__sat_qfbv_fixed_bits(expressions)
   if fixed_info.get("conflict",false) {
      mut dict conflict_report={"supported":true,"status":"unsat",
         "model":dict(),"decisions":0,"conflicts":0,
         "strategy":"qfbv_fixed_bit_conflict"}
      if profile {
         conflict_report=conflict_report.set("profile",
            {"encode_ns":0,"solve_ns":0,"verify_ns":0,
               "variables":0,"clauses":0,"fixed_symbols":0,"fixed_hits":0})
      }
      return conflict_report
   }
   mut dict state={"solver":sat_solver_new(0),"atoms":dict(),"bv_atoms":dict(),
      "bv_widths":dict(),"fixed_bv":sat__sat_qfbv_fixed_constants(expressions),
      "fixed_bits":fixed_info.get("bits",dict()),
      "supported":true,"literal":0}
   mut int i=0
   while i<expressions.len {
      def cnf_node=sat__sat_bool_cnf_node(state,expressions[i],false,0)
      mut bool encoded=false
      if cnf_node.get("supported",false) {
         state=cnf_node.get("state",state)
         def converted=sat__sat_bool_node_clauses(cnf_node.get("node",dict()))
         if converted.get("supported",false) {
            def clauses=converted.get("clauses",[])
            mut int ci=0
            while ci<clauses.len {
               state=sat__sat_bool_clause(state,clauses[ci])
               ci+=1
            }
            encoded=true
         }
      } elif cnf_node.contains("state") {
         state=cnf_node.get("state",state)
      }
      if !encoded {
         state=sat__sat_bool_encode(state,expressions[i])
         if !state.get("supported",true) { return {"supported":false,"status":"unknown"} }
         def top_literal=int(state.get("literal",0))
         state=sat__sat_bool_clause(state,[top_literal])
      }
      i+=1
   }
   def encoded_ns=profile?sat_time.monotonic_ns():0
   def encoded_solver=state.get("solver",dict())
   def encoded_variables=int(encoded_solver.get("variables",0))
   def encoded_clauses=encoded_solver.get("clauses",[]).len
   def solved=sat_solver_check(state.get("solver",dict()),decision_limit)
   def solved_ns=profile?sat_time.monotonic_ns():0
   def status=to_str(solved.get("status","unknown"))
   if status!="sat"&&status!="unsat" {
      return {"supported":true,"status":"unknown","reason":solved.get("reason","")}
   }
   mut dict model=dict()
   def atoms=state.get("atoms",dict())
   def names=atoms.keys()
   i=0
   while i<names.len {
      def name=to_str(names[i])
      def variable=int(atoms.get(name,0))
      mut int value=0
      if sat_solver_value(solved,variable)==1 { value=1 }
      model=model.set(name,value)
      i+=1
   }
   def bv_atoms=state.get("bv_atoms",dict())
   def bv_names=bv_atoms.keys()
   i=0
   while i<bv_names.len {
      def name=to_str(bv_names[i])
      mut list<int> bits=bv_atoms.get(name,[])
      mut bigint value=big.bigint_from_int(0)
      def one=big.bigint_from_int(1)
      mut int bit=0
      while bit<bits.len {
         if sat_solver_value(solved,bits[bit])==1 {
            value=big.bigint_or(value,big.bigint_lshift(one,bit))
         }
         bit+=1
      }
      model=model.set(name,value)
      i+=1
   }
   if status=="sat" {
      i=0
      while i<expressions.len {
         def evaluated=expr_eval(expressions[i],model)
         if !evaluated.get("known",false) || evaluated.contains("error") ||
         int(evaluated.get("value",0))==0 {
            return {"supported":false,"status":"unknown",
               "reason":"bitblast_model_verification_failed"}
         }
         i+=1
      }
   }
   mut dict report={"supported":true,"status":status,"model":model,
      "decisions":int(solved.get("decisions",0)),
      "conflicts":int(solved.get("conflicts",0))}
   if profile {
      def completed_ns=sat_time.monotonic_ns()
      report=report.set("profile",{"encode_ns":encoded_ns-start_ns,
            "solve_ns":solved_ns-encoded_ns,"verify_ns":completed_ns-solved_ns,
            "variables":encoded_variables,"clauses":encoded_clauses,
            "fixed_symbols":state.get("fixed_bv",dict()).keys().len,
            "fixed_hits":int(state.get("fixed_hits",0))})
   }
   report
}

fn sat_solver_check_boolean(list<dict> expressions,int decision_limit=100000) dict {
   sat_solver_check_qfbv(expressions,decision_limit)
}
