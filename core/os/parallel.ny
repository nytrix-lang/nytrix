;; Keywords: parallel threads scheduler work-stealing os
;; Parallel CPU threading policy.
;; References:
;; - core.os
module core.os.parallel(parallel_mode, parallel_threads, parallel_min_work, parallel_should_threads, parallel_status, hardware_threads, thread_budget, future, async, detach, future_wait, parallel_map, parallel_map_indexed, parallel_each, chunk_ranges, scheduler_policy, scheduler_status, work_stealing_enabled, work_stealing_plan, work_queue, work_queue_push, work_queue_pop, work_queue_steal, PARALLEL_MODE, PARALLEL_THREADS, PARALLEL_MIN_WORK, SCHEDULER_POLICY, HARDWARE_THREADS)

;; Work queues use the runtime queue abstraction and thread-budget policy.
;; Queue ownership is explicit in each operation; callers can select direct or
;; work-stealing scheduling through SCHEDULER_POLICY.
use core
use core.str
use core.os.prim
use core.os.info as osinfo
use core.common as common
use core.os.thread

fn _normalize_parallel_mode(any v) str {
   if !is_str(v) { return "auto" }
   ;; Environment values are compiler/runtime configuration tokens, not user
   ;; prose. Compare the documented spellings directly: calling the general
   ;; string trim/lower helpers during module initialization recursively
   ;; re-entered the JIT's str.strip bridge before execution could start.
   match v {
      "off", "auto", "threads" -> v
      _ -> "auto"
   }
}

fn _normalize_scheduler_policy(any v) str {
   if !is_str(v) { return "auto" }
   match v {
      "off", "direct", "auto", "work-stealing" -> v
      "work_stealing" -> "work-stealing"
      _ -> "auto"
   }
}

fn _logical_cpu_guess() int {
   def n1 = common.parse_nonneg_int(env("NYTRIX_LOGICAL_CPUS"))
   if n1 > 0 { return n1 }
   def n2 = common.parse_nonneg_int(env("NUMBER_OF_PROCESSORS"))
   if n2 > 0 { return n2 }
   def n3 = common.parse_nonneg_int(env("NPROC"))
   if n3 > 0 { return n3 }
   def n4 = osinfo.cpu_logical_count()
   if n4 > 0 { return n4 }
   2
}

mut _parallel_threads_eff_loaded = false
mut _parallel_threads_eff_cache = 0
mut _parallel_min_work_eff_loaded = false
mut _parallel_min_work_eff_cache = 0

fn _effective_parallel_threads() int {
   if _parallel_threads_eff_loaded { return _parallel_threads_eff_cache }
   mut out = 2
   if PARALLEL_THREADS > 0 { out = PARALLEL_THREADS }
   else {
      def n = _logical_cpu_guess()
      if n > 1 { out = n }
   }
   _parallel_threads_eff_cache = out
   _parallel_threads_eff_loaded = true
   out
}

fn _effective_parallel_min_work() int {
   if _parallel_min_work_eff_loaded { return _parallel_min_work_eff_cache }
   mut out = 65536
   if PARALLEL_MIN_WORK > 0 { out = PARALLEL_MIN_WORK }
   else {
      def t = _effective_parallel_threads()
      if t >= 8 { out = 262144 }
      elif t >= 4 { out = 131072 }
   }
   _parallel_min_work_eff_cache = out
   _parallel_min_work_eff_loaded = true
   out
}

def PARALLEL_MODE = _normalize_parallel_mode(to_str(env("NYTRIX_PARALLEL_MODE")))
def PARALLEL_THREADS = common.parse_nonneg_int(env("NYTRIX_PARALLEL_THREADS"))
def PARALLEL_MIN_WORK = common.parse_nonneg_int(env("NYTRIX_PARALLEL_MIN_WORK"))
def SCHEDULER_POLICY = _normalize_scheduler_policy(to_str(env("NYTRIX_THREAD_SCHEDULER")))

fn parallel_mode() str {
   "Returns the configured parallel mode: `off`, `auto`, or `threads`.
   Configure via compiler CLI flag `--parallel`."
   _normalize_parallel_mode(PARALLEL_MODE)
}

fn parallel_threads() int {
   "Returns configured thread budget; `0` means runtime/default auto sizing.
   Configure via compiler CLI flag `--threads`."
   PARALLEL_THREADS
}

fn parallel_min_work() int {
   "Returns minimum work threshold before selecting threaded parallel execution.
   Configure via compiler CLI flag `--parallel-min-work`."
   PARALLEL_MIN_WORK
}

fn _parallel_status_reason(str mode, int threads_eff, int work_items, int min_work_eff) str {
   match mode {
      "off" -> "parallel_mode_off"
      _ -> (threads_eff <= 1 ? "single_thread_budget" :
         ((work_items > 0 && work_items < min_work_eff) ? "below_min_work" : "eligible"))
   }
}

fn parallel_status(int work_items=0) dict {
   "Returns a threading decision map for `work_items`."
   def threads_eff = _effective_parallel_threads()
   def min_work_eff = _effective_parallel_min_work()
   def reason = _parallel_status_reason(PARALLEL_MODE, threads_eff, work_items, min_work_eff)
   {"mode": PARALLEL_MODE, "threads": PARALLEL_THREADS, "effective_threads": threads_eff,
      "min_work": PARALLEL_MIN_WORK, "effective_min_work": min_work_eff, "work_items": work_items,
      "selected": reason == "eligible", "reason": reason}
}

fn parallel_should_threads(int work_items=0) bool {
   "Returns true when thread-parallel policy selects threaded execution."
   parallel_status(work_items).get("selected", false)
}

fn scheduler_policy() str {
   "Returns the configured @thread scheduler policy: `auto`, `direct`, or `work-stealing`."
   SCHEDULER_POLICY
}

fn work_stealing_enabled(int work_items=0) bool {
   "Returns true when the thread runner should use work-stealing queues for this workload."
   match scheduler_policy() {
      "off", "direct" -> false
      "work-stealing" -> true
      _ -> parallel_should_threads(work_items) && thread_budget(work_items) > 1
   }
}

fn _active_scheduler_policy(str configured, bool stealing) str {
   match configured {
      "auto" -> stealing ? "work-stealing" : "direct"
      _ -> configured
   }
}

fn scheduler_status(int work_items=0) dict {
   "Returns scheduler metadata used by high-level @thread and parallel helpers."
   def pst = parallel_status(work_items)
   def stealing = work_stealing_enabled(work_items)
   def active_policy = _active_scheduler_policy(scheduler_policy(), stealing)
   pst.merge({"scheduler": active_policy, "configured_scheduler": SCHEDULER_POLICY,
         "work_stealing": stealing, "runner": "@thread"})
}

fn hardware_threads() int {
   "Returns the effective logical CPU thread budget selected by core.os.parallel."
   def n = parallel_status(0).get("effective_threads", 1)
   if n > 0 { return n }
   1
}

fn thread_budget(int work_items=0, int max_threads=0) int {
   "Returns a bounded worker count for `work_items` and optional `max_threads`."
   def base = parallel_status(work_items).get("effective_threads", 1)
   def limited = (max_threads > 0 && max_threads < base) ? max_threads : base
   def capped = (work_items > 0 && work_items < limited) ? work_items : limited
   capped < 1 ? 1 : capped
}

fn future(fnptr work, any arg=0) any {
   "Starts `work(arg)` on a joinable worker thread."
   thread_spawn(work, arg)
}

fn async(fnptr work, any arg=0) any {
   "Alias for future(work, arg)."
   future(work, arg)
}

fn detach(fnptr work, any arg=0) any {
   "Starts `work(arg)` on a detached worker thread."
   thread_launch(work, arg)
}

fn future_wait(any thread_handle) any {
   "Waits for a future returned by `future` or `async`."
   thread_join(thread_handle)
}

fn chunk_ranges(int count, int workers) list {
   "Returns `[start, stop]` ranges splitting `count` items over `workers` chunks."
   mut out = list()
   if count <= 0 { return out }
   if workers < 1 { workers = 1 }
   if workers > count { workers = count }
   def chunk = (count + workers - 1) / workers
   mut start = 0
   while start < count {
      mut stop = start + chunk
      if stop > count { stop = count }
      out = out.append([start, stop])
      start = stop
   }
   out
}

fn work_queue(int id=0) dict {
   "Creates a scheduler work queue."
   Queue().merge({"kind": "work-queue", "id": id})
}

fn work_queue_push(dict q, any task) dict {
   "Pushes a task onto a scheduler work queue."
   queue_push(q, task)
}

fn work_queue_pop(dict q) dict {
   "Pops a task from the owner queue."
   mut r = queue_try_pop(q)
   r = r.set("from", q.get("id", 0))
   r
}

fn work_queue_steal(list queues, int victim=0) dict {
   "Attempts to steal a task from another queue and returns `{ok, value, from}`."
   if queues.len == 0 { return {"ok": false, "value": 0, "from": -1} }
   mut i = 0
   while i < queues.len {
      def idx = (victim + i) % queues.len
      def q = queues.get(idx)
      if queue_len(q) > 0 {
         def r = queue_try_pop(q)
         return {"ok": r.get("ok", false), "value": r.get("value", 0), "from": q.get("id", idx)}
      }
      i += 1
   }
   {"ok": false, "value": 0, "from": -1}
}

fn work_stealing_plan(int work_items=0, int max_threads=0) dict {
   "Returns queue and chunk metadata for work-stealing thread execution."
   def workers = thread_budget(work_items, max_threads)
   def ranges = chunk_ranges(work_items, workers)
   mut queues = list(workers)
   mut i = 0
   while i < workers {
      queues = queues.append(work_queue(i))
      i += 1
   }
   {"scheduler": work_stealing_enabled(work_items) ? "work-stealing" : "direct",
      "workers": workers, "ranges": ranges, "queues": queues,
      "status": scheduler_status(work_items)}
}

fn _serial_map(list xs, fnptr f) list {
   mut out = list(xs.len)
   mut i = 0
   while i < xs.len {
      out = out.append(f(xs.get(i, 0)))
      i += 1
   }
   out
}

fn _serial_map_indexed(list xs, fnptr f) list {
   mut out = list(xs.len)
   mut i = 0
   while i < xs.len {
      out = out.append(f(xs.get(i, 0), i))
      i += 1
   }
   out
}

fn _map_chunk(list args) list {
   def f = args.get(0)
   def xs = args.get(1)
   def start = args.get(2)
   def stop = args.get(3)
   mut out = list(stop - start)
   mut i = start
   while i < stop {
      out = out.append(f(xs.get(i, 0)))
      i += 1
   }
   out
}

fn _map_indexed_chunk(list args) list {
   def f = args.get(0)
   def xs = args.get(1)
   def start = args.get(2)
   def stop = args.get(3)
   mut out = list(stop - start)
   mut i = start
   while i < stop {
      out = out.append(f(xs.get(i, 0), i))
      i += 1
   }
   out
}

fn _each_chunk(list args) int {
   def f = args.get(0)
   def xs = args.get(1)
   def start = args.get(2)
   def stop = args.get(3)
   mut i = start
   while i < stop {
      f(xs.get(i, 0))
      i += 1
   }
   stop - start
}

fn _join_chunks(list handles) list {
   mut out = list()
   mut i = 0
   while i < handles.len {
      def part = thread_join(handles.get(i))
      mut j = 0
      while j < part.len {
         out = out.append(part.get(j, 0))
         j += 1
      }
      i += 1
   }
   out
}

fn _spawn_chunks(list xs, fnptr f, list ranges, fnptr worker) list {
   mut handles = list(ranges.len)
   mut i = 0
   while i < ranges.len {
      def r = ranges.get(i)
      handles = handles.append(thread_spawn(worker, [f, xs, r.get(0), r.get(1)]))
      i += 1
   }
   handles
}

fn parallel_map(list xs, fnptr f, int max_threads=0) list {
   "Maps `f(item)` over `xs`, using worker threads when core.os.parallel policy selects them."
   def n = xs.len
   if n == 0 { return list() }
   def workers = thread_budget(n, max_threads)
   if workers <= 1 || !parallel_should_threads(n) { return _serial_map(xs, f) }
   def ranges = chunk_ranges(n, workers)
   _join_chunks(_spawn_chunks(xs, f, ranges, _map_chunk))
}

fn parallel_map_indexed(list xs, fnptr f, int max_threads=0) list {
   "Maps `f(item, index)` over `xs`, preserving input order."
   def n = xs.len
   if n == 0 { return list() }
   def workers = thread_budget(n, max_threads)
   if workers <= 1 || !parallel_should_threads(n) { return _serial_map_indexed(xs, f) }
   def ranges = chunk_ranges(n, workers)
   _join_chunks(_spawn_chunks(xs, f, ranges, _map_indexed_chunk))
}

fn parallel_each(list xs, fnptr f, int max_threads=0) int {
   "Runs `f(item)` for each item and returns the number of processed items."
   def n = xs.len
   if n == 0 { return 0 }
   def workers = thread_budget(n, max_threads)
   if workers <= 1 || !parallel_should_threads(n) {
      mut i = 0
      while i < n {
         f(xs.get(i, 0))
         i += 1
      }
      return n
   }
   def ranges = chunk_ranges(n, workers)
   def handles = _spawn_chunks(xs, f, ranges, _each_chunk)
   mut done = 0
   mut i = 0
   while i < handles.len {
      done += thread_join(handles.get(i))
      i += 1
   }
   done
}

;; Keep module initialization side-effect free.  The old initializer queried
;; `nproc` through core.os.info while the REPL was still wiring its JIT module;
;; that crossed the process/string ABI before the module was usable.  Callers
;; that need the detected value should use hardware_threads().
def HARDWARE_THREADS = PARALLEL_THREADS > 0 ? PARALLEL_THREADS : 1

#main {
   fn _parallel_self_inc(int x) int { x + 1 }
   fn _parallel_self_add_index(int x, int i) int { x + i }
   def mode = parallel_mode()
   assert((mode == "off" || mode == "auto" || mode == "threads") && parallel_threads() >= 0 && parallel_min_work() >= 0 && hardware_threads() >= 1, "parallel config")
   def st = parallel_status(4)
   assert(is_dict(st) && st.get("work_items") == 4 && is_bool(st.get("selected")) && is_str(st.get("reason")), "parallel status")
   def sched = scheduler_status(4)
   assert(sched.get("runner") == "@thread" && is_bool(sched.get("work_stealing")) && chunk_ranges(10, 3) == [[0, 4], [4, 8], [8, 10]], "parallel scheduler")
   assert(thread_budget(2, 8) == 2 && thread_budget(0, 0) >= 1, "parallel thread budget")
   def q = work_queue(7)
   assert(q.get("kind") == "work-queue" && q.get("id") == 7, "parallel work queue")
   work_queue_push(q, "task")
   def popped = work_queue_pop(q)
   assert(popped.get("ok") && popped.get("value") == "task", "parallel work queue pop")
   def plan = work_stealing_plan(8, 2)
   assert(plan.get("workers") == 2 && plan.get("ranges") == [[0, 4], [4, 8]], "parallel work stealing plan")
   def qs = plan.get("queues")
   work_queue_push(qs.get(1), "stolen")
   def stolen = work_queue_steal(qs, 0)
   assert(stolen.get("ok") && stolen.get("value") == "stolen" && stolen.get("from") == 1, "parallel work steal")
   def h = future(_parallel_self_inc, 41)
   assert(future_wait(h) == 42, "parallel future")
   def xs = [1, 2, 3, 4]
   assert(parallel_map(xs, _parallel_self_inc, 2) == [2, 3, 4, 5] && parallel_map_indexed(xs, _parallel_self_add_index, 2) == [1, 3, 5, 7] && parallel_each(xs, _parallel_self_inc, 2) == 4, "parallel collection helpers")
   print("✓ core.os.parallel self-test passed")
}
