;; Keywords: decompiler callgraph graph edges scc
;; Pure call-graph edge traversal and strongly connected component helpers.
;; References:
;; - core.os.dis.decomp
module core.os.dis.decomp.graph *
use core
use core.os.dis.decomp.collections (_append_unique)

fn _cg_edge_key(dict e) str {
   e.get("from", "") + "->" + e.get("to", "") + "@" + to_str(e.get("site", 0))
}

fn _cg_add_edge(list edges, dict edge) list {
   def k = _cg_edge_key(edge)
   mut i = 0
   while i < edges.len {
      if _cg_edge_key(edges[i]) == k { return edges }
      i += 1
   }
   edges = edges.append(edge)
   edges
}

fn _cg_successors(list edges, str name, bool internal_only=true) list {
   mut out = []
   mut i = 0
   while i < edges.len {
      def e = edges[i]
      if e.get("from", "") == name && (!internal_only || e.get("internal", false)) {
         out = _append_unique(out, e.get("to", ""))
      }
      i += 1
   }
   out
}

fn _cg_predecessors(list edges, str name, bool internal_only=true) list {
   mut out = []
   mut i = 0
   while i < edges.len {
      def e = edges[i]
      if e.get("to", "") == name && (!internal_only || e.get("internal", false)) {
         out = _append_unique(out, e.get("from", ""))
      }
      i += 1
   }
   out
}

fn _cg_reaches(str start, str goal, list edges, int limit=0) bool {
   if start == goal { return true }
   mut seen = dict().set(start, true)
   mut queue = [start]
   mut qi = 0
   while qi < queue.len && (limit <= 0 || qi < limit) {
      def name = queue[qi]
      qi += 1
      def successors = _cg_successors(edges, name, true)
      mut i = 0
      while i < successors.len {
         def next = successors[i]
         if next == goal { return true }
         if !seen.get(next, false) {
            seen = seen.set(next, true)
            queue = queue.append(next)
         }
         i += 1
      }
   }
   false
}

fn _cg_has_self_edge(str name, list edges) bool {
   mut i = 0
   while i < edges.len {
      if edges[i].get("internal", false) && edges[i].get("from", "") == name && edges[i].get("to", "") == name { return true }
      i += 1
   }
   false
}

fn _cg_adjacency(list names, list edges, bool reverse=false) dict {
   ;; Only selected internal nodes can participate in a component. External
   ;; imports and unresolved indirect calls remain edges, never SCC members.
   mut members = dict()
   mut out = dict()
   mut i = 0
   while i < names.len {
      members = members.set(names[i], true)
      out = out.set(names[i], [])
      i += 1
   }
   i = 0
   while i < edges.len {
      def edge = edges[i]
      def from = edge.get("from", "")
      def to = edge.get("to", "")
      if edge.get("internal", false) && members.get(from, false) && members.get(to, false) {
         def source = reverse ? to : from
         def dest = reverse ? from : to
         out = out.set(source, _append_unique(out.get(source, []), dest))
      }
      i += 1
   }
   out
}

fn _cg_components(list names, list edges) list {
   ;; Iterative Kosaraju: bounded by the selected graph rather than a fixed
   ;; traversal depth. Preserve the caller's node order in the final groups.
   def forward = _cg_adjacency(names, edges)
   def backward = _cg_adjacency(names, edges, true)
   mut visited = dict()
   mut finished = []
   mut i = 0
   while i < names.len {
      def name = names[i]
      if !visited.get(name, false) {
         mut work = [{"name": name, "exit": false}]
         while work.len > 0 {
            def frame = work.pop()
            def node = frame.get("name", "")
            if frame.get("exit", false) {
               finished = finished.append(node)
               continue
            }
            if visited.get(node, false) { continue }
            visited = visited.set(node, true)
            work = work.append({"name": node, "exit": true})
            def nexts = forward.get(node, [])
            mut j = nexts.len
            while j > 0 {
               j -= 1
               if !visited.get(nexts[j], false) { work = work.append({"name": nexts[j], "exit": false}) }
            }
         }
      }
      i += 1
   }
   mut assigned = dict()
   mut component_for = dict()
   mut component_count = 0
   i = finished.len
   while i > 0 {
      i -= 1
      def root = finished[i]
      if assigned.get(root, false) { continue }
      mut work = [root]
      assigned = assigned.set(root, true)
      while work.len > 0 {
         def node = work.pop()
         component_for = component_for.set(node, component_count)
         def nexts = backward.get(node, [])
         mut j = 0
         while j < nexts.len {
            def next = nexts[j]
            if !assigned.get(next, false) {
               assigned = assigned.set(next, true)
               work = work.append(next)
            }
            j += 1
         }
      }
      component_count += 1
   }
   mut components = []
   mut emitted = dict()
   i = 0
   while i < names.len {
      def name = names[i]
      def id = int(component_for.get(name, -1))
      if id >= 0 && !emitted.get(to_str(id), false) {
         emitted = emitted.set(to_str(id), true)
         mut group = []
         mut j = 0
         while j < names.len {
            if int(component_for.get(names[j], -1)) == id { group = group.append(names[j]) }
            j += 1
         }
         components = components.append({"nodes": group, "recursive": group.len > 1 || _cg_has_self_edge(name, edges)})
      }
      i += 1
   }
   components
}

#main {
   def edges = [{"from": "a", "to": "b", "site": 1, "internal": true}, {"from": "b", "to": "a", "site": 2, "internal": true}]
   assert(_cg_components(["a", "b"], edges)[0].get("recursive", false), "recursive component")
   assert(_cg_successors(edges, "a").len == 1, "graph successor")
   def path_edges = [{"from": "a", "to": "b", "internal": true}, {"from": "b", "to": "c", "internal": true}]
   assert(_cg_components(["a", "b", "c"], path_edges).len == 3, "non-recursive components stay separate")
   mut long_names = []
   mut long_edges = []
   mut i = 0
   while i < 320 {
      def name = "n" + to_str(i)
      long_names = long_names.append(name)
      if i > 0 { long_edges = long_edges.append({"from": "n" + to_str(i - 1), "to": name, "internal": true}) }
      i += 1
   }
   long_edges = long_edges.append({"from": "n319", "to": "n0", "internal": true})
   assert(_cg_reaches("n0", "n319", long_edges), "long callgraph reachability")
   def long_components = _cg_components(long_names, long_edges)
   assert(long_components.len == 1 && long_components[0].get("nodes", []).len == 320 && long_components[0].get("recursive", false), "large recursive component")
   print("✓ core.os.dis.decomp.graph self-test passed")
}
