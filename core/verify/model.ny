;; Finite labelled systems. State zero is initial, edges are [action, target].
module core.verify.model(try_explore, try_liveness, try_conform,
   try_linear, replay_order, statechart, mermaid)
use core
use core.verify (verdict)

fn _valid(list graph) bool {
   if graph.len < 1 || graph.len > 4096 { return false }
   mut count = 0
   for edges in graph {
      if !is_list(edges) { return false }
      count += edges.len
      if count > 65536 { return false }
      for edge in edges {
         if !is_list(edge) || edge.len != 2 || !is_int(edge[1]) { return false }
         if int(edge[1]) < 0 || int(edge[1]) >= graph.len { return false }
      }
   }
   true
}

fn _path(list parents, int node) list {
   mut backwards = []
   mut at = node
   while at >= 0 {
      backwards = append(backwards,at)
      at = int(parents[at])
   }
   mut path = []
   mut i = backwards.len
   while i > 0 { i -= 1 path = append(path,backwards[i]) }
   path
}

fn _fill(int count, int value) list {
   mut result = list(count+1)
   while result.len < count { result = append(result,value) }
   result
}

fn try_explore(list graph, list safe, int limit=4096, bool deadlock=true) dict {
   "Breadth-first safety and deadlock search with a shortest state trace."
   if !_valid(graph) || safe.len != graph.len { return verdict("Unknown","InvalidModel") }
   def parents = _fill(graph.len,-2)
   parents[0] = -1
   mut queue = [0]
   mut i = 0
   while i < queue.len {
      if i >= limit { return verdict("Bounded","States",nil,i) }
      def int u = queue[i]
      i += 1
      if type(safe[u]) != "bool" { return verdict("Unknown","MissingInvariant") }
      if safe[u] == false { return verdict("Violated","Safety",_path(parents,u),i) }
      if deadlock && graph[u].len == 0 { return verdict("Violated","Deadlock",_path(parents,u),i) }
      for edge in graph[u] {
         def int v = edge[1]
         if parents[v] == -2 {
            parents[v] = u
            queue = append(queue,v)
         }
      }
   }
   verdict("Proved","Reachable",nil,i)
}

fn try_liveness(list graph, list good, list fair, int limit=50000) dict {
   "Checks infinitely often good on infinite paths taking every fair label infinitely often."
   if !_valid(graph) || good.len != graph.len || fair.len > 8 || graph.len > 256 {
      return verdict("Unknown","InvalidModel")
   }
   for flag in good { if type(flag) != "bool" { return verdict("Unknown","MissingPredicate") } }
   if limit <= 0 || limit > 1000000 { return verdict("Unknown","InvalidBudget") }
   def parents = _fill(graph.len,-2)
   parents[0] = -1
   mut queue = [0]
   mut i = 0
   mut work = 0
   ;; Every violating run eventually stays within the bad subgraph. Search
   ;; for a nonempty return path in its product with the fairness mask.
   def masks = 1 << fair.len
   while i < queue.len {
      def int root = queue[i]
      i += 1
      for edge in graph[root] {
         def int v = edge[1]
         if parents[v] == -2 {
            parents[v] = root
            queue = append(queue,v)
         }
      }
      if good[root] == false {
         def seen = _fill(graph.len*masks,-2)
         seen[root] = -1
         mut pending = [root]
         mut j = 0
         while j < pending.len {
            def int pair = pending[j]
            j += 1
            def int u = pair % graph.len
            for edge in graph[u] {
               work += 1
               if work > limit { return verdict("Bounded","Edges",nil,work-1) }
               def int v = edge[1]
               if good[v] == false {
                  mut int mask = pair / graph.len
                  mut k = 0
                  while k < fair.len {
                     if eq(fair[k],edge[0]) { mask = mask | (1 << k) }
                     k += 1
                  }
                  def int next_pair = v + mask*graph.len
                  if v == root && mask == masks-1 {
                     mut cycle = []
                     for step in _path(seen,pair) { cycle = append(cycle,int(step) % graph.len) }
                     cycle = append(cycle,root)
                     return verdict("Violated","Liveness",{"stem":_path(parents,root),"cycle":cycle},work)
                  }
                  if seen[next_pair] == -2 {
                     seen[next_pair] = pair
                     pending = append(pending,next_pair)
                  }
               }
            }
         }
      }
   }
   verdict("Proved","NoFairBadCycle",nil,work)
}

fn try_conform(list graph, list actions, list snapshots) dict {
   "Checks a recorded SUT trace after projection to model state IDs."
   if !_valid(graph) || actions.len > 65536 || snapshots.len != actions.len+1 {
      return verdict("Unknown","InvalidTrace")
   }
   if snapshots[0] != 0 { return verdict("Violated","Initial",snapshots[0]) }
   mut i = 0
   while i < actions.len {
      mut found = false
      for edge in graph[int(snapshots[i])] {
         if eq(edge[0],actions[i]) && edge[1] == snapshots[i+1] { found = true break }
      }
      if !found { return verdict("Violated","Transition",i,i+1) }
      i += 1
   }
   verdict("Sampled","Conforms",nil,i)
}

;; Calls are [start, finish, input, observed]. The specification returns
;; [next immutable state, expected output]. Touching endpoints may overlap.
fn _history(list calls) bool {
   if calls.len > 32 { return false }
   for c in calls {
      if !is_list(c) || c.len != 4 || !is_int(c[0]) || !is_int(c[1]) || c[1] < c[0] { return false }
   }
   true
}

fn _eligible(list calls, int done, int i) bool {
   if i < 0 || i >= calls.len || (done & (1 << i)) != 0 { return false }
   mut j = 0
   while j < calls.len {
      if (done & (1 << j)) == 0 && calls[j][1] < calls[i][0] { return false }
      j += 1
   }
   true
}

@effects(e)
fn replay_order(list calls, any initial, fnptr step, list order) bool {
   if !_history(calls) || order.len != calls.len { return false }
   mut state = initial
   mut done = 0
   for i in order {
      if !is_int(i) || !_eligible(calls,done,int(i)) { return false }
      def r = step(state,calls[i][2])
      if !is_list(r) || r.len != 2 || !eq(r[1],calls[i][3]) { return false }
      state = r[0]
      done = done | (1 << int(i))
   }
   true
}

@effects(e)
fn try_linear(list calls, any initial, fnptr step, int limit=10000) dict {
   "Searches real-time-compatible serializations. Returns a replayable order on success."
   if !_history(calls) || limit < 1 || limit > 1000000 { return verdict("Unknown","InvalidHistory") }
   mut stack = [[initial,0,[]]]
   mut explored = 0
   while stack.len > 0 {
      if explored >= limit { return verdict("Bounded","Configurations",nil,explored) }
      def frame = pop(stack)
      explored += 1
      def int done = frame[1]
      def order = frame[2]
      if order.len == calls.len { return verdict("Proved","Linear",order,explored) }
      mut i = 0
      while i < calls.len {
         if _eligible(calls,done,i) {
            def r = step(frame[0],calls[i][2])
            if !is_list(r) || r.len != 2 { return verdict("Unknown","InvalidStep") }
            if eq(r[1],calls[i][3]) {
               mut path = []
               for item in order { path = append(path,item) }
               path = append(path,i)
               stack = append(stack,[r[0],done | (1 << i),path])
            }
         }
         i += 1
      }
   }
   verdict("Violated","Nonlinearizable",calls,explored)
}

fn statechart(list graph) str {
   "Render a finite transition table."
   if !_valid(graph) { return "" }
   mut result = ""
   mut i = 0
   for edges in graph {
      for e in edges {
         result = result + to_str(i) + " --" + to_str(e[0]) + "--> " + to_str(e[1]) + "\n"
      }
      i += 1
   }
   result
}

fn mermaid(list trace) str {
   "Render a counterexample path using integer node names only."
   mut result = "stateDiagram-v2\n"
   mut prev = "[*]"
   for node in trace {
      if !is_int(node) || node < 0 { return "" }
      def current = "S" + to_str(node)
      result = result + prev + " --> " + current + "\n"
      prev = current
   }
   result
}
