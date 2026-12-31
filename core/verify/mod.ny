;; Deterministic bounded verification. No global RNG, clock or filesystem.
module core.verify(
   tape, rewind_tape, pick, draw_int, draw_bool, draw_bytes, draw_list,
   draw_text, assume, show, encode_tape, decode_tape, verdict, require_proof,
   try_property, try_compare, try_replay, try_campaign, try_break, reach,
   mark, try_coverage
)

use core
use core.str (split)

;; State, consumed, capacity, replay, outcome, values, widths, note, origin.
;; Both buffers are sized up front. Rewinding never resizes them.
fn tape(int seed, int capacity=256) list {
   "Creates a reproducible tape of at most 4096 bounded choices."
   mut n = capacity
   if n < 0 || n > 4096 { n = 0 }
   mut values = list(n+1)
   mut widths = list(n+1)
   mut i = 0
   while i < n {
      values = append(values, 0)
      widths = append(widths, 0)
      i += 1
   }
   [1 + (seed & 0x3fffffff), 0, n, false, 0, values, widths, "", seed & 0x3fffffff]
}

fn rewind_tape(list t, int seed) int {
   "Resets caller-owned storage for another generation trial."
   t[0] = 1 + (seed & 0x3fffffff)
   t[1] = 0
   t[3] = false
   t[4] = 0
   t[7] = ""
   t[8] = seed & 0x3fffffff
   0
}

fn pick(list t, int width) int {
   "Draws in [0,width). Invalid widths, replay drift and exhaustion poison the trial."
   def int i = t[1]
   if int(t[4]) != 0 { return 0 }
   if width <= 0 || width > 2147483646 || i >= int(t[2]) {
      t[4] = 2
      return 0
   }
   t[1] = i+1
   if t[3] {
      if int(t[6][i]) != width { t[4] = 2 return 0 }
      return int(t[5][i])
   }
   ;; Park-Miller with a nonzero state and exact integer arithmetic.
   def int state = (int(t[0]) * 48271) % 2147483647
   t[0] = state
   def int value = (state-1) % width
   t[5][i] = value
   t[6][i] = width
   value
}

fn draw_int(list t, int low, int high) int {
   "Inclusive integer range. The lower bound is the shrink target."
   if low > high || low < -2147483647 || high > 2147483647 {
      t[4] = 2
      return 0
   }
   low + pick(t, high-low+1)
}

fn draw_bool(list t) bool { pick(t, 2) == 1 }

fn _length(list t, int limit) int {
   if limit < 0 || limit > 4095 { t[4] = 2 return 0 }
   pick(t, limit+1)
}

fn draw_bytes(list t, int limit) bytes {
   def n = _length(t, limit)
   def result = bytes(n)
   mut i = 0
   while i < n { _ = bytes_set(result, i, pick(t, 256)) i += 1 }
   result
}

fn draw_list(list t, int limit, int width) list {
   def n = _length(t, limit)
   mut result = list(n+1)
   mut i = 0
   while i < n { result = append(result, pick(t, width)) i += 1 }
   result
}

fn draw_text(list t, int limit) str {
   def n = _length(t, limit)
   mut result = ""
   mut i = 0
   while i < n { result = result + chr(32 + pick(t, 95)) i += 1 }
   result
}

fn assume(list t, bool condition) bool {
   if !condition && int(t[4]) == 0 { t[4] = 1 }
   condition
}

fn show(list t, str note) int { t[7] = note 0 }

fn encode_tape(list t) str {
   "Versioned seed and width/value pairs for strict replay."
   mut token = "nv1." + to_str(t[8])
   mut i = 0
   while i < int(t[1]) {
      token = token + "." + to_str(t[6][i]) + "." + to_str(t[5][i])
      i += 1
   }
   token
}

fn _decimal(str s) int {
   if s.len == 0 || s.len > 10 { return -1 }
   mut i = 0
   mut n = 0
   while i < s.len {
      def c = load8(s,i)
      if c < 48 || c > 57 { return -1 }
      n = n*10 + c-48
      i += 1
   }
   n
}

fn decode_tape(str token) list {
   "Returns an empty list for invalid tokens."
   if token.len > 90200 { return [] }
   def fields = split(token, ".")
   if fields.len < 2 || fields.len > 8194 || fields.len % 2 != 0 || fields[0] != "nv1" { return [] }
   def seed = _decimal(fields[1])
   if seed < 0 || seed > 0x3fffffff { return [] }
   def t = tape(seed, (fields.len-2) >> 1)
   t[3] = true
   mut i = 0
   while i < int(t[2]) {
      def w = _decimal(fields[2+i*2])
      def v = _decimal(fields[3+i*2])
      if w <= 0 || w > 2147483646 || v < 0 || v >= w { return [] }
      t[5][i] = v
      t[6][i] = w
      i += 1
   }
   t
}

fn verdict(str status, str reason, any witness=nil, int count=0) dict {
   "Common result. A bounded search never certifies a proof."
   {"status":status, "reason":reason, "witness":witness, "count":count}
}

fn require_proof(dict result) int {
   "Asserts a complete proof or a successful sample. Fails on unknown and bounded runs."
   if result["status"] != "Proved" && result["status"] != "Sampled" {
      panic("Verification failed " + to_str(result))
   }
   0
}

;; A judge returns true/false or the empty string/a stable law name. A
;; differential generator runs once. Each side must treat its input as immutable.
@effects(e)
fn _judge(list spec, list t) str {
   def fnptr generate = spec[0]
   def value = generate(t)
   if spec.len == 3 {
      def fnptr a = spec[1]
      def fnptr b = spec[2]
      if !eq(a(value), b(value)) { return "differential" }
      return ""
   }
   if is_str(value) { return value }
   if type(value) != "bool" { t[4] = 2 return "" }
   if value == false { return "property" }
   return ""
}

@effects(e)
fn _repeat(list spec, list t, str id, bool exact) bool {
   t[3] = true
   t[1] = 0
   t[4] = 0
   t[7] = ""
   def result = _judge(spec,t)
   int(t[4]) == 0 && result == id && (!exact || t[1] == t[2])
}

@effects(e)
fn _violation(list spec, list t, str id, int budget, int count) dict {
   t[2] = t[1]
   if !_repeat(spec,t,id,true) { return verdict("Unknown","UnstableFailure") }
   ;; ShortLex descent. Lowering a length can also discard a suffix. Probe
   ;; zero first, then bisect the boundary while keeping the same failure.
   mut i = 0
   mut attempts = 0
   while i < int(t[2]) && attempts < budget {
      mut lo = -1
      mut hi = int(t[5][i])
      mut probe = 0
      while hi-lo > 1 && attempts < budget {
         attempts += 1
         t[5][i] = probe
         if _repeat(spec,t,id,false) {
            hi = probe
            t[2] = t[1]
         } else { lo = probe }
         t[5][i] = hi
         probe = (hi+lo) >> 1
      }
      i += 1
   }
   if !_repeat(spec,t,id,true) { return verdict("Unknown","UnstableFailure") }
   verdict("Violated",id,{"id":id, "seed":t[8], "token":encode_tape(t),
         "show":t[7], "shrinks":attempts, "limited":i < int(t[2])},count)
}

@effects(e)
fn _campaign(list spec, int seed, int trials, int budget, str replay) dict {
   if replay != "" {
      def t = decode_tape(replay)
      if t.len == 0 { return verdict("Unknown","MalformedReplay") }
      def id = _judge(spec,t)
      if int(t[4]) != 0 || t[1] != t[2] || id == "" { return verdict("Unknown","DriftedReplay") }
      return _violation(spec,t,id,0,1)
   }
   if trials <= 0 || trials > 1000000 || budget < 0 || budget > 100000 { return verdict("Unknown","InvalidBudget") }
   def t = tape(seed)
   mut i = 0
   mut accepted = 0
   while i < trials {
      _ = rewind_tape(t,seed+i)
      def id = _judge(spec,t)
      i += 1
      if int(t[4]) == 2 { return verdict("Unknown","DrawLimit",nil,i) }
      if int(t[4]) == 0 {
         accepted += 1
         if id != "" { return _violation(spec,t,id,budget,i) }
      }
   }
   if accepted == 0 { return verdict("Unknown","AllRejected",nil,i) }
   verdict("Sampled","Trials",nil,accepted)
}

@effects(e)
fn try_property(fnptr law, int seed=1, int trials=100, int budget=256) dict {
   "Runs a deterministic law over tapes and shrinks the first violation."
   _campaign([law],seed,trials,budget,"")
}

@effects(e)
fn try_replay(fnptr law, str token) dict {
   if token == "" { return verdict("Unknown","MalformedReplay") }
   _campaign([law],0,1,0,token)
}

@effects(e)
fn try_compare(fnptr generate, fnptr left, fnptr right, int seed=1, int trials=100, str replay="") dict {
   _campaign([generate,left,right],seed,trials,256,replay)
}

@effects(e)
fn try_campaign(fnptr law, int seed, int seeds, int trials) dict {
   if seeds < 1 || seeds > 10000 || trials < 1 || trials > 1000000 / seeds { return verdict("Unknown","InvalidBudget") }
   _campaign([law],seed,seeds*trials,256,"")
}

@effects(e)
fn try_break(fnptr mutant, str expected, int seed=1, int trials=100) dict {
   def r = try_property(mutant,seed,trials)
   if r["status"] == "Violated" && r["reason"] == expected { return verdict("Sampled","Caught",r["witness"]) }
   verdict("Unknown","MutantSurvived",r)
}

fn reach(int sites) list {
   mut out = []
   if sites < 1 || sites > 4096 { return out }
   while out.len < sites { out = append(out,0) }
   out
}

fn mark(list sites, int index, bool visited) bool {
   if index < 0 || index >= sites.len { return false }
   if visited { sites[index] = 1 }
   visited
}

fn try_coverage(list sites) dict {
   if sites.len == 0 { return verdict("Unknown","EmptySites") }
   mut i = 0
   while i < sites.len {
      if sites[i] != 1 { return verdict("Unknown","Unreached",i) }
      i += 1
   }
   verdict("Sampled","Reached",nil,sites.len)
}
