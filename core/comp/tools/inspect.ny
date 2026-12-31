;; Read-only analysis process. Guest instructions are never executed on the host.
module core.comp.tools.inspect(inspect)
use core
use core.os.args as args
use core.os (exit)
use core.os.dis.decomp as dc
use core.str as str
use core.os.dis.symbolic as sym

fn _line(any value) {
   def text=to_str(value)
   print(text.len<=240 ? text : text[0:240]+"…")
}

fn inspect(str file,str symbol,str page) int {
   def bin=dc.analyze(file)
   if !bin.get("ok",false) { print("Cannot load this binary") return 1 }
   mut any target=symbol
   if symbol=="" { target=dc.entry(bin) }
   def opts={"max_bytes":256,"row_limit":4,"allow_partial":true}
   print(to_str(dc.arch(bin))+"   /   "+to_str(target)+"   /   "+page)
   if page=="Strings" {
      for item in dc.strings(bin,5,96) { _line(to_str(item.get("offset",0))+"  "+to_str(item.get("value",""))) }
      return 0
   }
   if page=="Symbols" {
      def symbols=dc.functions(bin)
      for i in range(min(128,symbols.len)) { _line(symbols[i]) }
      return 0
   }
   def rows=dc.lift(bin,target,256)
   if rows.len==0 { print("No decoded instructions for this target") return 1 }
   if page=="Code" {
      def result=dc.decompile(bin,target,opts)
      if result.get("partial",false) { print("Partial decode") }
      if result.get("diagnostic","")!="" { _line(result["diagnostic"]) }
      for line in str.split(result.get("text",""),"\n") { _line(line) }
      return result.get("ok",false) ? 0 : 1
   }
   if page=="CFG" {
      def graph=dc.cfg(bin,target,256)
      print(to_str(graph.get("nodes",[]).len)+" basic block(s)")
      for node in graph.get("nodes",[]) { _line(node) }
      for edge in graph.get("edges",[]) {
         _line(to_str(edge.get("from",0))+" -> "+to_str(edge.get("to",0))+"   "+to_str(edge.get("kind","")))
      }
   } elif page=="Types" {
      def types=dc.type_recovery(bin,target,opts)
      for group in ["params","locals","calls","structs"] {
         def facts=types.get(group,[])
         if !is_list(facts) { continue }
         print(group+"  "+to_str(facts.len))
         for fact in facts { _line(fact) }
      }
   } elif page=="Xrefs" {
      mut list refs=dc.xrefs(bin,[target],256)
      for edge in dc.cfg(bin,target,256).get("edges",[]) {
         if edge.get("kind","")=="call" { refs=refs.append(edge) }
      }
      print(to_str(refs.len)+" references")
      for item in refs { _line(item) }
   } elif page=="Lift" {
      for r in rows { _line(to_str(r["addr"])+"  "+r["op"]+"  "+r["mnemonic"]+"  "+r["operands"]) }
   } elif page=="Emulate" {
      print("One instruction from zeroed inputs")
      def run=dc.emulate(bin,target,{},1,256)
      if !run.get("ok",false) { _line(run.get("reason","Unsupported instruction or emulation failure")) return 1 }
      def regs=run.get("regs",{})
      _line(regs)
   } elif page=="Branch" {
      if dc.arch(bin)!="x86_64" { print("Requires an x86-64 target") return 1 }
      for i in range(rows.len) {
         if rows[i].get("op","")!="branch" { continue }
         def initial=dc.symbolic_state(bin,target,256)
         if !initial.contains("project") { print("Cannot build a symbolic entry state") return 1 }
         def state=sym.state_symbolic_reg(initial,"rdi","input",64)
         print("Local branch with symbolic rdi. Earlier instructions are skipped.")
         _line(rows[i].get("addr",0))
         for fork in sym.state_lifted_successors(state,rows,i) {
            _line("to "+to_str(sym.state_addr(fork))+"  "+to_str(fork.get("step_reason","")))
            _line(fork.get("constraints",[]))
         }
         return 0
      }
      print("No branch in this function")
   } elif page=="SMT" {
      def checks=dc.smt_expression_proofs(bin,target,opts)
      print("Expression checks, including generic rules")
      for proof in checks.get("proofs",[]) {
         _line(to_str(proof.get("archetype","expression"))+(proof.get("proved",false) ? "   proved" : "   unknown"))
      }
   } else { return 2 }
   0
}

#main { exit(inspect(args.argv(1),args.argv(2),args.argv(3))) }
