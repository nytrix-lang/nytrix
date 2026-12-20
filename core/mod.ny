;; Keywords: core runtime primitives containers list dict set tuple range string bytes result assert reflection queue channel memory
;; Foundational values, collections, text, iteration, explicit results, and memory primitives.
;; References:
;; - core
;; Documentation:
;; ## Scope
;; `core` contains the process-independent part of the standard library:
;; values, text, collections, iteration, errors, terminal output, and checks.
;;
;; ## Namespaces
;; - **Text and conversion:** `core.str`
;; - **Lists, dictionaries, sets, and tuples:** `core.collections`,
;;   `core.dict`, `core.set`, and `core.tuple`
;; - **Iteration and predicates:** `core.iter`
;; - **Recoverable errors:** `core.error`
;; - **Assertions and fixtures:** `core.test`
;; - **Terminal output and formatting:** `core.term`
;; - **Reflection and inspection:** `core.reflect` and `core.inspect`
;;
;; ## Notes
;; Use aliases when a flat export surface would hide its owner, for example
;; `use core.str as str`. Recoverable failures are explicit values;
;; compiler diagnostics handle invalid Nytrix programs.
module core(bool, init_str, load8, load16, load32, load64, load32_h, load64_h, load64_i, load32_f32, load64_f64, store8, store16, store32, store64, store32_h, store64_h, store64_i, store32_f32, store64_f64, memcpy, copy_strided32, copy_uint_strided, fill_strided32, normalize_strided3_f32, axpy_strided3_f32, bounds_strided3_f32, memset, memcmp, memchr, ptr_add, ptr_sub, addr_of, malloc, free, malloc_raw, calloc_raw, free_raw, realloc, zalloc, malloc_or_panic, zalloc_or_panic, realloc_or_panic, borrow, borrow_mut, own, release, forget, list, vec2, vec3, vec4, bytes, bytes_get, bytes_set, Vector2, Vector3, Vector4, is_ptr, is_nil, is_none, is_int, is_nytrix_obj, is_list, is_dict, is_set, is_tuple, is_range, is_str, is_bytes, is_float, to_int, from_int, is_kwargs, __kwarg, kwarg, get_kwarg_key, get_kwarg_val, len, clone, load_item, store_item, swap, swapped, get, set_idx, index_read, slice, put, delete, clear, append, pop, extend, sort, sorted, replace, join, to_str, format_spec, str, dict, dict_has, dict_del, dict_get, dict_set, dict_pop, dict_popitem, dict_setdefault, dict_clone, dict_merge, dict_items, dict_keys, dict_values, dict_clear, items, keys, values, set, contains, startswith, endswith, type, type_shape, is_shape, require_shape, assert_shape, hash, repr, debug_print_val, debug_print, breakpoint, print_history_drain, print_history_clear, print_to_stdout, add, sub, mul, div, mod, pow, band, bor, bxor, bshl, bshr, bnot, eq, ne, lt, le, gt, ge, argc, argv, __argv, envc, envp, errno, atoi, globals, set_globals, OS, ARCH, IS_LINUX, IS_MACOS, IS_WINDOWS, IS_X86_64, IS_AARCH64, IS_ARM, is_truthy, is_falsy, not_none, min, max, sqrt, abs, round, divmod, ok, err, is_ok, is_err, unwrap, unwrap_or, panic, panic_if, assert, assert_eq, checked_fin, print, eprint, _eprint_raw, chr, retain, rc_count, _pow2, _core_bigint_to_bytes, _clone_list, mapcat, flatten, map, filter, take, drop, reverse, range, range2, reduce, sum, each, count, count_if, first, last, compact, chunk, windowed, Counter, counter, counter_add, counter_inc, counter_update, count_by, most_common, group_by, default_get, Queue, queue, queue_push, queue_pop, queue_try_pop, queue_peek, queue_len, queue_empty, queue_clear, Channel, channel, chan, chan_send, chan_try_send, chan_recv, chan_try_recv, chan_close, chan_closed, chan_len)
use core.primitives
use core.reflect as core_ref
use core.dict
use core.set as core_set
use core.mem as core_mem
use core.error as error
use core.iter
use core.iter as core_iter
use core.debug
use core.collections as collections
use core.str as core_str

mut _print_history = nil
mut _print_history_start = 0
mut print_to_stdout = true

fn _ensure_print_history() list {
   if !_print_history { _print_history = borrow([]) }
   _print_history
}

fn _print_ring_put(list ring, int at, any line) list {
   ring[at] = line
   ring
}

fn _append_print_history(any line) int {
   ;; Keep the last 512 lines in a fixed ring. Re-slicing the list after
   ;; every print allocated a fresh 512-entry list per line in long runs.
   if !is_str(line) { line = to_str(line) }
   _ensure_print_history()
   if _print_history.len < 512 {
      _print_history = borrow(_print_history.append(line))
      return 0
   }
   _print_ring_put(_print_history, _print_history_start, line)
   _print_history_start = (_print_history_start + 1) % 512
   0
}

fn print_history_drain() list {
   "Returns the accumulated print history and clears the internal buffer."
   _ensure_print_history()
   mut out = _print_history
   def start = _print_history_start
   if start > 0 && start < out.len {
      out = slice(out, start, out.len, 1) + slice(out, 0, start, 1)
   }
   _print_history = borrow([])
   _print_history_start = 0
   out
}

fn print_history_clear() int {
   "Clears the accumulated print history buffer."
   _print_history = borrow([])
   _print_history_start = 0
   0
}

fn assert(any cond, str msg="assert failed") any {
   "Panics with `msg` if `cond` is false. Useful for core invariants and unit tests."
   if !cond { panic(msg) }
}

fn _assert_render(any x) str {
   to_str(x) + " (" + type(x) + ")"
}

fn assert_eq(any a, any b, str msg="assert eq failed") any {
   "Panics with `msg` if `a` and `b` are not structurally equal. Uses the built-in `eq` operator."
   if !eq(a, b) { panic(msg + ": expected " + _assert_render(b) + ", got " + _assert_render(a)) }
}

fn checked_fin(int value, int bound) int {
   "Returns `value` after checking `0 <= value < bound`. This is the runtime constructor for `Fin<bound>`; the compiler records the bound in the result type and this check supplies the evidence when the bound is only known at run time."
   if bound <= 0 { panic("checked_fin requires a positive bound") }
   if value < 0 || value >= bound { panic("checked_fin value out of range") }
   value
}

fn _core_pow_float_arg(any x) any {
   if __is_bigint(x) { return from_int(__bigint_to_int(x)) }
   x
}

fn pow(any a, any b) any {
   "Raises `a` to exponent `b`. Integer powers are exact; float operands and negative exponents use floating-point power."
   mut int a_num = 0
   mut int b_num = 0
   if __is_int(a) || __is_float_obj(a) || __is_bigint(a) { a_num = 1 }
   if __is_int(b) || __is_float_obj(b) || __is_bigint(b) { b_num = 1 }
   if a_num == 0 || b_num == 0 { panic("pow expects numeric operands") }
   if __is_float_obj(a) || __is_float_obj(b) || b < 0 {
      return __flt_pow(_core_pow_float_arg(a), _core_pow_float_arg(b))
   }
   __bigint_pow(a, b)
}

@jit
fn eq(any a, any b) bool {
   "Checks structural equality between any two values."
   core_ref.eq(a, b)
}

@jit
fn ne(any a, any b) bool {
   "Checks structural inequality."
   !core_ref.eq(a, b)
}

fn contains(any container, any item) bool {
   "Checks if a collection(list, dict, set, string) contains an item."
   core_ref.contains(container, item)
}

fn startswith(any s, any prefix) bool {
   "Checks whether string `s` starts with string `prefix`."
   core_str.startswith(s, prefix)
}

fn endswith(any s, any suffix) bool {
   "Checks whether string `s` ends with string `suffix`."
   core_str.endswith(s, suffix)
}

fn type(any x) str {
   "Returns a string describing the runtime value type."
   if __is_nil(x) { return "nil" }
   ;; BigInt handles may be odd words too; inspect their heap tag before the
   ;; low-bit small-integer predicate so pointer parity cannot misclassify them.
   if _core_has_tag(x, runtime_tag_raw("bigint")) { return "bigint" }
   if __is_int(x) { return "int" }
   if x == true || x == false { return "bool" }
   if is_float(x) { return "float" }
   if is_str(x) { return "str" }
   if is_list(x) { return "list" }
   if is_dict(x) { return "dict" }
   if is_set(x) { return "set" }
   if is_tuple(x) { return "tuple" }
   if is_range(x) { return "range" }
   if is_bytes(x) { return "bytes" }
   if _core_has_tag(x, runtime_tag_raw("bigfloat")) { return "bigfloat" }
   if _core_has_tag(x, runtime_tag_raw("complex")) { return "complex" }
   if __tagof(x) == runtime_tag_raw("ffi_ptr") { return "ffi_ptr" }
   if is_ptr(x) { return "ptr" }
   "unknown"
}

fn type_shape(any x, int max_depth=6) str {
   "Returns a recursive runtime shape for containers, such as list<list<int>>."
   core_ref.type_shape(x, max_depth)
}

fn is_shape(any x, any spec, int max_depth=6) bool {
   "Returns true when `x` has the recursive runtime shape `spec`."
   core_ref.is_shape(x, spec, max_depth)
}

fn require_shape(any x, any spec, str msg="shape check failed", int max_depth=6) any {
   "Returns `x` when it has shape `spec`; otherwise panics with expected and actual shapes."
   core_ref.require_shape(x, spec, msg, max_depth)
}

fn assert_shape(any x, any spec, str msg="shape check failed", int max_depth=6) any {
   "Alias for require_shape, useful for tests and boundary checks."
   core_ref.assert_shape(x, spec, msg, max_depth)
}

fn items(any x) list {
   "Returns key-value pairs for dicts, [index, value] pairs for sequences."
   core_ref.items(x)
}

fn keys(any x) list {
   "Returns keys for dicts and index lists for sequences."
   core_ref.keys(x)
}

fn values(any x) list {
   "Returns values for dicts and elements for sequences."
   core_ref.values(x)
}

fn set(any obj=8, any key=nil, any val=nil) any {
   "Creates an empty/capacity set with set()/set(cap), a set from a list with
   set(list), or stores val with obj.set(key, val)."
   if key == nil && val == nil {
      if is_int(obj) { return core_set.new_set(obj) }
      if is_list(obj) || is_tuple(obj) { return core_set._set_from_sequence(obj) }
      if is_set(obj) { return obj }
   }
   core_ref.set(obj, key, val)
}

fn put(any obj, any key, any val) any {
   "Stores `val` at `key` in a dict or sequence-like container."
   core_ref.set(obj, key, val)
}

fn set_idx(any obj, any key, any val) any {
   "Stores `val` at `key` in a dict or sequence-like container."
   core_ref.set_idx(obj, key, val)
}

fn delete(any obj, any key) any {
   "Removes `key` from a dict or set."
   if is_dict(obj) { return dict_remove(obj, key) }
   if is_set(obj) { return core_set.sub(obj, key) }
   obj
}

fn replace(any x, any old, any new) any {
   "Returns a copy of `x` with matching items replaced."
   if is_str(x) {
      return core_str.str_replace(x, old, new)
   }
   if is_list(x) || is_tuple(x) {
      mut out = clone(x)
      mut i = 0
      def n = out.len
      while i < n {
         if eq(out[i], old) { out[i] = new }
         i += 1
      }
      return out
   }
   x
}

fn join(any items, any sep="") str {
   "Joins a list of values using separator `sep`."
   core_str.join(items, sep)
}

@returns_owned
fn Counter(any xs=[]) dict {
   "Builds a frequency counter dictionary from `xs`."
   collections.Counter(xs)
}

@returns_owned
fn counter(any xs=[]) dict {
   "Builds a frequency counter dictionary from `xs`."
   collections.counter(xs)
}

@returns_owned
@consumes(d)
fn counter_add(dict d, any key, int n=1) dict {
   "Adds `n` to `d[key]` and returns `d`."
   collections.counter_add(d, key, n)
}

@returns_owned
@consumes(d)
fn counter_inc(dict d, any key) dict {
   "Increments `d[key]` and returns `d`."
   collections.counter_inc(d, key)
}

@returns_owned
@consumes(d)
fn counter_update(dict d, any xs) dict {
   "Adds all values from `xs` into counter `d`."
   collections.counter_update(d, xs)
}

@returns_owned
fn count_by(any xs, fnptr key_fn) dict {
   "Counts values from `xs` by `key_fn(value)`."
   collections.count_by(xs, key_fn)
}

@returns_owned
fn most_common(dict d, int n=0) list {
   "Returns the most common counter entries."
   collections.most_common(d, n)
}

@returns_owned
fn group_by(any xs, fnptr key_fn) dict {
   "Groups values from `xs` by `key_fn(value)`."
   collections.group_by(xs, key_fn)
}

fn default_get(dict d, any key, any default) any {
   "Returns `d[key]`, inserting `default` into `d` when absent."
   collections.default_get(d, key, default)
}

@returns_owned
fn Queue(any xs=[]) dict {
   "Creates a FIFO queue."
   collections.Queue(xs)
}

@returns_owned
fn queue(any xs=[]) dict {
   "Creates a FIFO queue."
   collections.queue(xs)
}

@returns_owned
@consumes(q)
fn queue_push(dict q, any value) dict {
   "Pushes a value onto a queue."
   collections.queue_push(q, value)
}

fn queue_pop(dict q, any default=0) any {
   "Pops the next queue value."
   collections.queue_pop(q, default)
}

@returns_owned
fn queue_try_pop(dict q) dict {
   "Nonblocking queue pop returning `{ok, value, queue}`."
   collections.queue_try_pop(q)
}

fn queue_peek(dict q, any default=0) any {
   "Peeks at the next queue value."
   collections.queue_peek(q, default)
}

fn queue_len(dict q) int {
   "Returns queue length."
   collections.queue_len(q)
}

fn queue_empty(dict q) bool {
   "Returns true when a queue is empty."
   collections.queue_empty(q)
}

@returns_owned
@consumes(q)
fn queue_clear(dict q) dict {
   "Clears a queue."
   collections.queue_clear(q)
}

@returns_owned
fn Channel(int capacity=0) dict {
   "Creates a cooperative channel."
   collections.Channel(capacity)
}

@returns_owned
fn channel(int capacity=0) dict {
   "Creates a cooperative channel."
   collections.channel(capacity)
}

@returns_owned
fn chan(int capacity=0) dict {
   "Creates a cooperative channel."
   collections.chan(capacity)
}

fn chan_send(dict ch, any value) bool {
   "Sends a value to a cooperative channel."
   collections.chan_send(ch, value)
}

fn chan_try_send(dict ch, any value) bool {
   "Nonblocking channel send returning false when closed or full."
   collections.chan_try_send(ch, value)
}

fn chan_recv(dict ch, any default=0) any {
   "Receives a value from a cooperative channel."
   collections.chan_recv(ch, default)
}

@returns_owned
fn chan_try_recv(dict ch) dict {
   "Nonblocking channel receive returning `{ok, value, closed}`."
   collections.chan_try_recv(ch)
}

@returns_owned
@consumes(ch)
fn chan_close(dict ch) dict {
   "Closes a cooperative channel."
   collections.chan_close(ch)
}

fn chan_closed(dict ch) bool {
   "Returns true when a channel is closed."
   collections.chan_closed(ch)
}

fn chan_len(dict ch) int {
   "Returns queued channel messages."
   collections.chan_len(ch)
}

@jit
fn hash(any x) int {
   "Computes structural hash of a value."
   core_ref.hash(x)
}

@inline
fn repr(any x) str {
   "Returns the structural string representation of a value(quotes for strings, etc)."
   core_ref.repr(x)
}

fn is_truthy(any x) bool {
   "Returns **true** if value `x` is considered 'truthy'.
   - `nil`: false
   - `int`: true if not 0
   - `str/list/dict/set/tuple`: true if length > 0
   - `other`: true"
   if !x { return false }
   if __is_int(x) { return x != 0 }
   if is_str(x) || is_list(x) || is_dict(x) || is_set(x) || is_tuple(x) { return core_ref.len(x) > 0 }
   true
}

@inline
fn is_falsy(any x) bool {
   "Returns **true** if value `x` is 'falsy' (not truthy)."
   !is_truthy(x)
}

@inline
fn not_none(any x, any fallback) any {
   "Returns `x` if it is not **nil**; otherwise returns `fallback`."
   if x != 0 || __is_int(x) { return x }
   fallback
}

@inline
fn min(any a, any b) any {
   "Returns the smaller of `a` and `b`."
   a < b ? a : b
}

@inline
fn max(any a, any b) any {
   "Returns the larger of `a` and `b`."
   a > b ? a : b
}

@inline
fn sqrt(any x) f64 {
   "Returns the square root of `x`."
   __flt_sqrt(float(x))
}

@inline
fn abs(any x) any {
   "Returns the absolute value of `x`."
   if __is_int(x) { return x < 0 ? -x : x }
   if is_float(x) {
      def f = float(x)
      return f < 0.0 ? -f : f
   }
   x < 0 ? -x : x
}

@inline
fn round(any x, int n=0) any {
   "Rounds a number `x` to `n` decimal places."
   if __is_int(x) { return x }
   def f = float(x)
   if n == 0 { return __flt_round(f) }
   def factor = __flt_pow(10.0, float(n))
   __flt_round(f * factor) / factor
}

@inline
fn divmod(any a, any b) list {
   "Returns the tuple [a // b, a % b] (quotient and remainder)."
   [a / b, a % b]
}

@inline
fn panic(any msg) any {
   "Raises a panic with `msg`."
   __panic(msg)
}

@inline
fn ok(any v) any {
   "Creates an Ok result."
   __result_ok(v)
}

@inline
fn err(any e) any {
   "Creates an Err result."
   __result_err(e)
}

@inline
fn is_ok(any v) bool {
   "Returns true when v is an Ok result."
   __is_ok(v)
}

@inline
fn is_err(any v) bool {
   "Returns true when v is an Err result."
   __is_err(v)
}

@inline
fn unwrap(any v) any {
   "Returns the Ok payload, or panics on Err."
   if __is_err(v) { panic("unwrapped an Err: " + __to_str(__unwrap(v))) }
   __unwrap(v)
}

@inline
fn unwrap_or(any v, any default) any {
   "Returns the Ok payload, or default for Err/non-Ok."
   __is_ok(v) ? __unwrap(v) : default
}

@inline
fn panic_if(any cond, str msg) any {
   "Panics with `msg` if `cond` is truthy."
   if is_truthy(cond) { panic(msg) }
}

fn print(...args) int {
   "Prints one or more values to stdout, separated by spaces and ending with a newline(buffered)."
   mut int i = 0
   def int n = args.len
   mut str line = ""
   mut wrote = false
   while i < n {
      def v = args[i]
      if !is_none(v) {
         def str s = to_str(v)
         if print_to_stdout {
            if wrote { __print_str_raw(" ") }
            ;; Always print the formatted form: raw words that pass
            ;; __is_int (tuples, handles) would otherwise print as pointer
            ;; integers, and to_str already ran so nothing is saved by the
            ;; integer fast path.
            __print_str_raw(s)
         }
         line = wrote ? (line + " " + s) : s
         wrote = true
      }
      i += 1
   }
   if print_to_stdout { __print_newline() }
   _append_print_history(line)
   0
}

fn _eprint_raw(any s) int {
   if !is_str(s) { return 0 }
   def int n = load64(s, -16) >> 1
   if n > 0 { __write_off(2, s, n, 0) }
   0
}

fn eprint(...args) int {
   "Prints one or more values to stderr, separated by spaces and ending with a newline."
   mut int i = 0
   def int n = args.len
   mut str line = ""
   while i < n {
      def str s = to_str(args.get(i))
      _eprint_raw(s)
      if i > 0 { line = line + " " + s } else { line = s }
      if i < n - 1 { _eprint_raw(" ") }
      i += 1
   }
   _eprint_raw("\n")
   _append_print_history(line)
   0
}

@jit
@inline
fn bool(any x) bool {
   "Converts `x` to a primitive boolean value."
   !!x
}

@inline
fn init_str(ptr p, int n) str {
   "Initializes a raw memory block `p` of size `n` as a Nytrix string object."
   init_str_raw(p, n)
}

@jit
fn load8(any p, int i=0, int size=-1) int {
   "Loads a byte at `p + i`. A nonnegative `size` checks the byte offset; -1 retains unchecked raw access."
   if size != -1 {
      assert(size >= 0 && i >= 0 && i < size, "byte access out of range")
   }
   __load8_idx(p, i)
}

@jit
fn load64(any p, int i=0) any {
   "Loads a 64-bit integer from address `p + i`."
   __load64_idx(p, i)
}

@jit
fn load32_h(any p, int i=0) int {
   "Loads a 32-bit handle/scalar from address `p + i` and tags it as a Nytrix integer."
   def any addr = p
   __load32_h(addr, i)
}

@jit
fn load64_h(any p, int i=0) int {
   "Loads a 64-bit handle and tags it as a Nytrix integer."
   def any addr = p
   __load64_h(addr, i)
}

@jit
fn load64_i(any p, int i=0) int {
   "Loads a raw signed 64-bit scalar and returns it as an ordinary integer."
   def any addr = p
   __load64_h(addr, i)
}

@jit
fn store8(any p, int v, int i=0, int size=-1) any {
   "Stores byte `v` at `p + i`. A nonnegative `size` checks the byte offset; -1 retains unchecked raw access."
   if size != -1 {
      assert(size >= 0 && i >= 0 && i < size, "byte access out of range")
   }
   __store8_idx(p, i, v)
}

@jit
fn store64(any p, any v, int i=0) any {
   "Stores 64-bit integer `v` at address `p + i`."
   __store64_idx(p, i, v)
}

@jit
fn store32_h(any p, any v, int i=0) any {
   "Stores a 32-bit handle/scalar `v` at address `p + i`, untagging integers."
   def any addr = p
   __store32_idx(addr, i, v)
}

@jit
fn store64_h(any p, any v, int i=0) any {
   "Stores a 64-bit handle or value `v` at address `p + i`, untagging integers."
   def any addr = p
   __store64_h(addr, i, v)
}

@jit
fn store64_i(any p, any v, int i=0) any {
   "Stores an ordinary integer as a raw signed 64-bit scalar."
   def any addr = p
   __store64_h(addr, i, v)
}

@jit
fn addr_of(any x) ptr {
   "Returns the native address of a stack local in native NYIR backends."
   panic("addr_of is only available in native NYIR lowering")
   0
}

@jit
fn load16(any p, int i=0) int {
   "Loads a 16-bit integer from address `p + i`."
   __load16_idx(p, i)
}

@jit
fn load32(any p, int i=0) int {
   "Loads a 32-bit integer from address `p + i`."
   __load32_idx(p, i)
}

@jit
fn store16(any p, int v, int i=0) any {
   "Stores a 16-bit integer `v` at address `p + i`."
   __store16_idx(p, i, v)
}

@jit
fn store32(any p, int v, int i=0) any {
   "Stores a 32-bit integer `v` at address `p + i`."
   __store32_idx(p, i, v)
}

@jit
fn load32_f32(any p, int i=0) any {
   "Loads a 32-bit float from address `p + i` and boxes it."
   __flt_box_val32(__load32_idx(p, i))
}

@jit
fn store32_f32(any p, any v, int i=0) any {
   "Unboxes float `v` and stores it as a 32-bit float at address `p + i`."
   if !p { return 0 }
   if __is_int(v) {
      __store32_idx(p, i, __flt_unbox_val32(__flt_box_val(__flt_from_int(v))))
      return 0
   }
   if __is_float_obj(v) {
      __store32_idx(p, i, __flt_unbox_val32(v))
      return 0
   }
   __store32_idx(p, i, 0)
}

@inline
fn load64_f64(any p, int i=0) any {
   "Loads a 64-bit float(double) from address `p + i` and boxes it."
   __flt_box_val(__load64_idx(p, i))
}

@inline
fn store64_f64(any p, any v, int i=0) any {
   "Unboxes float `v` and stores it as a 64-bit float(double) at address `p + i`."
   __store64_idx(p, i, __flt_unbox_val(v))
}

@jit
fn memcpy(any dst, any src, int n) any {
   "Copies `n` bytes from `src` to `dst`."
   __memcpy(dst, src, n)
}

fn copy_strided32(any dst, int dst_stride, any src, int src_stride, int count, int words) bool {
   "Copies `words` 32-bit lanes from each of `count` records `src_stride` bytes apart into records `dst_stride` bytes apart. Both spans are validated once; returns false (copying nothing) when either is out of bounds."
   __copy_strided32(dst, dst_stride, src, src_stride, count, words) == 1
}

fn copy_uint_strided(any dst, int dst_width, any src, int src_stride, int src_width, int count) bool {
   "Converts `count` little-endian unsigned integers of `src_width` bytes (1, 2 or 4), read `src_stride` bytes apart, into a contiguous array of `dst_width`-byte integers. Narrowing keeps the low bits. Returns false (copying nothing) when a span is out of bounds or a width is unsupported."
   __copy_uint_strided(dst, dst_width, src, src_stride, src_width, count) == 1
}

fn fill_strided32(any dst, int dst_stride, int count, int bits) bool {
   "Writes the 32-bit value `bits` into each of `count` records `dst_stride` bytes apart; returns false when the span is out of bounds."
   __fill_strided32(dst, dst_stride, count, bits) == 1
}

mut ptr _axpy_weight_scratch = 0

fn axpy_strided3_f32(any dst, int dst_stride, any src, int src_stride, int count, f64 w) bool {
   "Adds `w` times the x, y, z f32 triple of each of `count` records of `src` (`src_stride` bytes apart) to the matching triple of `dst` (`dst_stride` bytes apart), rounding to f32 once per sum. Returns false (writing nothing) when a span is out of bounds."
   if !_axpy_weight_scratch { _axpy_weight_scratch = malloc(8) }
   if !_axpy_weight_scratch { return false }
   store32_f32(_axpy_weight_scratch, w, 0)
   __axpy_strided3_f32(dst, dst_stride, src, src_stride, count, load32(_axpy_weight_scratch, 0)) == 1
}

fn normalize_strided3_f32(any dst, int dst_stride, int count) bool {
   "Normalizes the x, y, z f32 triple at the start of each of `count` records `dst_stride` bytes apart; near-zero vectors are left unchanged."
   __normalize_strided3_f32(dst, dst_stride, count) == 1
}

fn bounds_strided3_f32(any src, int src_stride, int count, any out_ptr) bool {
   "Computes min/max bounds of `count` xyz f32 triples spaced `src_stride` bytes apart, storing six f64s (min_x..max_z) at `out_ptr`."
   __bounds_strided3_f32(src, src_stride, count, out_ptr) == 1
}

@jit
fn memset(any dst, int v, int n) any {
   "Sets `n` bytes at `dst` to value `v`."
   __memset(dst, v, n)
}

@jit
fn memcmp(any a, any b, int n) int {
   "Compares `n` bytes of memory blocks `a` and `b`."
   __memcmp(a, b, n)
}

fn memchr(any p, int c, int n) any {
   "Searches for byte `c` in the first `n` bytes of `p`."
   core_mem.memchr(p, c, n)
}

@jit
fn ptr_add(any p, int n) any {
   "Returns address `p + n`."
   __ptr_add(p, n)
}

@jit
fn ptr_sub(any p, int n) any {
   "Returns address `p - n`."
   __ptr_sub(p, n)
}

@returns_owned
fn malloc(int n) ptr {
   "Allocates `n` bytes of heap memory. Returns 0 on failure; the caller checks it."
   __malloc(n)
}

fn free(...ptrs) any {
   "Frees one or more heap memory blocks. Nil/zero pointers are ignored."
   ;; `ptrs` is always the variadic argument list. An `is_ptr(ptrs)` shortcut
   ;; here was true for that list handle itself, so `free(p)` released the
   ;; argument list and never `p` (visible under --heap=safe as a leak).
   mut i = 0
   while i < ptrs.len {
      def p = ptrs[i]
      if p { __free(p) }
      i += 1
   }
   nil
}

@returns_owned
fn malloc_raw(int n) ptr {
   "Allocates unmanaged raw bytes for performance/FFI buffers. Returns 0 on failure; free with free_raw."
   __malloc_raw(n)
}

@returns_owned
fn calloc_raw(int n) ptr {
   "Allocates unmanaged zero-initialized raw bytes. Returns 0 on failure; free with free_raw."
   __calloc_raw(n)
}

fn free_raw(ptr p) any {
   "Frees memory allocated by malloc_raw."
   __free_raw(p)
}

fn retain(any x) any {
   "RC heap helper: retain `x` when running with --heap=rc."
   __retain_owned(x)
}

fn rc_count(any x) int {
   "RC heap debug helper: returns the current retain count for `x` under --heap=rc."
   __rc_count(x)
}

@borrows(x)
@returns_borrow(x)
fn borrow(any x) any {
   "Ownership mode helper: pass `x` without moving ownership."
   x
}

@returns_owned
@consumes(x)
fn own(any x) any {
   "Ownership mode helper: adopt/assert ownership of `x`."
   x
}

@borrows(x)
@returns_borrow(x)
@noinline
fn borrow_mut(any x) any {
   "Ownership helper: exclusive borrow of `x`; the runtime representation
   matches `borrow`."
   x
}

@consumes(x)
@releases(x)
fn release(any x) int {
   "Ownership mode helper: drop `x` now and disable later automatic cleanup."
   __drop_owned(x)
   return 0
}

@consumes(x)
@forgets(x)
fn forget(any x) int {
   "Ownership mode helper: intentionally leak or externally transfer `x`."
   0
}

fn realloc(any p, int n) ptr {
   "Resizes heap block `p` to `n` bytes. Returns 0 on failure and leaves `p` valid."
   __realloc(p, n)
}

@returns_owned
fn zalloc(int n) ptr {
   "Allocates and zeroes `n` bytes. Returns 0 on failure; the caller checks it."
   def p = malloc(n)
   if !p { return 0 }
   __memset(p, 0, n)
   p
}

;; Fixed-size internal scratch buffers have no failure return path: callers
;; write through them immediately (kernel structs, padding blocks, argv slots).
;; The checked helpers state that panic contract once instead of every call
;; site repeating a null test. Public APIs that can report failure keep using
;; `malloc`/`zalloc` and their null-return contract.
@returns_owned
fn malloc_or_panic(int n, str what="buffer") ptr {
   "Allocates `n` bytes for an internal buffer with no failure path; panics with `what` on allocation failure."
   def p = malloc(n)
   if !p && n > 0 { panic("out of memory: " + what) }
   p
}

@returns_owned
fn zalloc_or_panic(int n, str what="buffer") ptr {
   "Zero-allocates `n` bytes for an internal buffer with no failure path; panics with `what` on allocation failure."
   def p = zalloc(n)
   if !p && n > 0 { panic("out of memory: " + what) }
   p
}

fn realloc_or_panic(any p, int n, str what="buffer") ptr {
   "Resizes an internal buffer that has no failure path; panics with `what` on allocation failure and leaves `p` valid."
   def grown = realloc(p, n)
   if !grown && n > 0 { panic("out of memory: " + what) }
   grown
}

@returns_owned
fn bytes(int n) bytes {
   "Allocates a native bytes buffer of length `n`."
   if n < 0 { n = 0 }
   def p = bytes_new_raw(n)
   if !p { panic("bytes allocation failed") }
   return p
}

fn bytes_get(bytes b, int i, int fallback=0) int {
   "Returns byte at index `i`, or fallback for invalid access."
   if !is_bytes(b) { return fallback }
   if i < 0 || i >= b.len { return fallback }
   return load8(b, i)
}

@borrows(b)
@returns_borrow(b)
fn bytes_set(bytes b, int i, int v) bytes {
   "Stores byte `v` at index `i` and returns the same buffer."
   if !is_bytes(b) { return b }
   if i < 0 || i >= b.len { return b }
   store8(b, v, i)
   return b
}

@jit
@returns_owned
fn list(int cap=8) list {
   "Creates a new empty list with initial capacity `cap`."
   def p = __list_new(cap)
   if !p { panic("list allocation failed") }
   p
}

comptime template _core_ref_ctor2(name){ fn ${name}(x=0, y=nil) any { core_ref.${name}(x, y) } }

comptime template _core_ref_ctor3(name){ fn ${name}(x=0, y=nil, z=nil) any { core_ref.${name}(x, y, z) } }

comptime template _core_ref_ctor4(name){ fn ${name}(x=0, y=nil, z=nil, w=nil) any { core_ref.${name}(x, y, z, w) } }

;; Keep these forwarding declarations explicit so module ownership survives
;; stdlib collection. Comptime-generated same-name declarations can be
;; coalesced with another imported vector provider, losing the dynamic return
;; ABI for zero-valued constructors.
fn _core_vector(int n, any x, any y=0, any z=0, any w=0) any {
   mut out = dict(8)
   out = dict_set(out, "__type", match n { 2 -> "vec2" 4 -> "vec4" _ -> "vec3" })
   out = dict_set(out, "x", x)
   out = dict_set(out, "y", y)
   if n >= 3 { out = dict_set(out, "z", z) }
   if n >= 4 { out = dict_set(out, "w", w) }
   out
}

fn _core_vector_component(any value) any {
   if value == nil { return 0 }
   value
}

fn Vector2(any x=0, any y=nil) any {
   "Builds a two-component vector."
   _core_vector(2, x, _core_vector_component(y))
}

fn Vector3(any x=0, any y=nil, any z=nil) any {
   "Builds a three-component vector."
   _core_vector(3, x, _core_vector_component(y), _core_vector_component(z))
}

fn Vector4(any x=0, any y=nil, any z=nil, any w=nil) any {
   "Builds a four-component vector."
   _core_vector(4, x, _core_vector_component(y), _core_vector_component(z),
      _core_vector_component(w))
}

fn vec2(any x=0, any y=nil) any { Vector2(x, y) }

fn vec3(any x=0, any y=nil, any z=nil) any { Vector3(x, y, z) }

fn vec4(any x=0, any y=nil, any z=nil, any w=nil) any { Vector4(x, y, z, w) }

fn is_nytrix_obj(any x) bool {
   "Returns **true** if `x` is a Nytrix-managed heap object."
   return __is_ny_obj(x)
}

@inline
fn _core_has_tag(any x, any tag) bool {
   return __has_tag(x, tag)
}

@jit
@inline

;; Returns whether `x` is a list.
fn is_list(any x) bool {
   return _core_has_tag(x, runtime_tag_raw("list"))
}

@jit
@inline

;; Returns whether `x` is a dictionary.
fn is_dict(any x) bool {
   return _core_has_tag(x, runtime_tag_raw("dict"))
}

@jit
@inline

;; Returns whether `x` is a set.
fn is_set(any x) bool {
   return _core_has_tag(x, runtime_tag_raw("set"))
}

@jit
@inline

;; Returns whether `x` is a tuple.
fn is_tuple(any x) bool {
   return _core_has_tag(x, runtime_tag_raw("tuple"))
}

@jit
@inline

;; Returns whether `x` is a range.
fn is_range(any x) bool {
   return _core_has_tag(x, runtime_tag_raw("range"))
}

@jit
@inline

;; Returns whether `x` is a byte string.
fn is_bytes(any x) bool {
   return _core_has_tag(x, runtime_tag_raw("bytes"))
}

@jit
@inline
fn is_str(any x) bool {
   "Returns **true** if `x` is a string."
   ;; A language string may use the ordinary heap tag or the adjacent
   ;; constant-string tag. Preserve both runtime tags across the generic `any`
   ;; call boundary before consulting the compatibility predicate.
   def int tag = int(__tagof(x))
   def int str_tag = runtime_tag_raw("str")
   if tag == str_tag || tag == str_tag + 1 { return true }
   return __is_str_obj(x)
}

@jit
@inline
fn is_float(any x) bool {
   "Returns **true** if `x` is a float object."
   return __is_float_obj(x)
}

@inline
fn to_int(any v) any {
   "Untags a Nytrix value into a raw integer."
   if __is_int(v) { return __untag(v) }
   v
}

@inline
fn from_int(int v) int {
   "Tags a raw integer `v` into a Nytrix value."
   __tag(v)
}

@inline
fn to_str(any v) str {
   "Converts `v` to a string."
   core_ref.to_str(v)
}

fn _fmt_spec_digits(int q, int width) str {
   ;; Decimal digits of q >= 0, left-padded with zeros to `width`.
   mut out = to_str(q)
   while out.len < width { out = "0" + out }
   out
}

fn _fmt_spec_group(str digits, str sep) str {
   if sep.len == 0 || digits.len <= 3 { return digits }
   mut out = ""
   mut i = 0
   def n = digits.len
   while i < n {
      if i > 0 && (n - i) % 3 == 0 { out = out + sep }
      out = out + core_str.str_slice(digits, i, i + 1)
      i += 1
   }
   out
}

fn _fmt_spec_radix(int v, int base, bool upper) str {
   if v == 0 { return "0" }
   def chars = upper ? "0123456789ABCDEF" : "0123456789abcdef"
   mut out = ""
   mut x = v
   while x > 0 {
      out = core_str.str_slice(chars, x % base, x % base + 1) + out
      x = x / base
   }
   out
}

;; Fixed-point digits of |v| rounded half-up to `prec` places.
fn _fmt_spec_fixed(f64 a, int prec, str group) str {
   mut scale = 1.0
   mut k = 0
   while k < prec { scale = scale * 10.0  k += 1 }
   def scaled = a * scale + 0.5
   if scaled >= 4.0e18 { return core_str.to_fixed(a, prec) }
   def q = int(scaled)
   def ip = int(float(q) / scale)
   mut out = _fmt_spec_group(to_str(ip), group)
   if prec > 0 { out = out + "." + _fmt_spec_digits(q - int(float(ip) * scale + 0.5), prec) }
   out
}

fn format_spec(any v, str spec) str {
   "Formats `v` with a Python-style format spec(`[[fill]align][sign][0][width][,|_][.prec][type]`, types d f F % e x X o b s). F-strings lower `{x:spec}` to this."
   def n = spec.len
   ;; Common fixed-point specs (".3f", ".1f", ...) skip parsing and padding.
   if n >= 3 && n <= 8 && load8(spec, 0) == 46 && load8(spec, n - 1) == 102 &&
   (is_float(v) || is_int(v)) {
      mut prec = 0
      mut ok = true
      mut pi = 1
      while pi < n - 1 {
         def c = load8(spec, pi)
         if c < 48 || c > 57 { ok = false break }
         prec = prec * 10 + (c - 48)
         pi += 1
      }
      if ok {
         def fv = float(v)
         if !__flt_is_nan(fv) && !__flt_is_inf(fv) {
            def neg = fv < 0.0
            def body = _fmt_spec_fixed(neg ? 0.0 - fv : fv, prec, "")
            return neg ? "-" + body : body
         }
      }
   }
   mut i = 0
   mut fill = " "
   mut align = ""
   if n >= 2 && core_str.find("<>^=", core_str.str_slice(spec, 1, 2)) >= 0 {
      fill = core_str.str_slice(spec, 0, 1)
      align = core_str.str_slice(spec, 1, 2)
      i = 2
   } elif n >= 1 && core_str.find("<>^=", core_str.str_slice(spec, 0, 1)) >= 0 {
      align = core_str.str_slice(spec, 0, 1)
      i = 1
   }
   mut sign = "-"
   if i < n && core_str.find("+- ", core_str.str_slice(spec, i, i + 1)) >= 0 {
      sign = core_str.str_slice(spec, i, i + 1)
      i += 1
   }
   mut alt = false
   if i < n && core_str.str_slice(spec, i, i + 1) == "#" { alt = true  i += 1 }
   if i < n && core_str.str_slice(spec, i, i + 1) == "0" && align.len == 0 {
      fill = "0"
      align = "="
      i += 1
   }
   mut width = 0
   while i < n && core_str.ascii_is_digit(load8(spec, i)) { width = width * 10 + (load8(spec, i) - 48)  i += 1 }
   mut group = ""
   if i < n && (core_str.str_slice(spec, i, i + 1) == "," || core_str.str_slice(spec, i, i + 1) == "_") {
      group = core_str.str_slice(spec, i, i + 1)
      i += 1
   }
   mut prec = -1
   if i < n && core_str.str_slice(spec, i, i + 1) == "." {
      i += 1
      prec = 0
      while i < n && core_str.ascii_is_digit(load8(spec, i)) { prec = prec * 10 + (load8(spec, i) - 48)  i += 1 }
   }
   mut ty = i < n ? core_str.str_slice(spec, i, i + 1) : ""
   mut body = ""
   mut neg = false
   mut numeric = true
   if ty == "s" || (ty.len == 0 && !is_int(v) && !is_float(v)) {
      numeric = false
      body = is_str(v) ? v : to_str(v)
      if prec >= 0 && body.len > prec { body = core_str.str_slice(body, 0, prec) }
   } else {
      if ty.len == 0 { ty = is_float(v) ? (prec >= 0 ? "f" : "") : "d" }
      if ty == "" {
         body = to_str(v)
         neg = core_str.startswith(body, "-")
         if neg { body = core_str.str_slice(body, 1, body.len) }
      } elif ty == "d" || ty == "n" {
         def iv = int(v)
         neg = iv < 0
         body = _fmt_spec_group(to_str(neg ? 0 - iv : iv), group)
      } elif ty == "x" || ty == "X" || ty == "o" || ty == "b" {
         def iv = int(v)
         neg = iv < 0
         def base = (ty == "o") ? 8 : ((ty == "b") ? 2 : 16)
         body = _fmt_spec_radix(neg ? 0 - iv : iv, base, ty == "X")
         if alt { body = "0" + ((ty == "X") ? "X" : ty) + body }
      } elif ty == "f" || ty == "F" || ty == "%" {
         mut fv = float(v)
         if ty == "%" { fv = fv * 100.0 }
         neg = fv < 0.0
         body = _fmt_spec_fixed(neg ? 0.0 - fv : fv, prec < 0 ? 6 : prec, group)
         if ty == "%" { body = body + "%" }
      } elif ty == "e" || ty == "E" {
         mut fv = float(v)
         neg = fv < 0.0
         mut a = neg ? 0.0 - fv : fv
         mut e = 0
         if a > 0.0 {
            while a >= 10.0 { a = a / 10.0  e += 1 }
            while a < 1.0 { a = a * 10.0  e -= 1 }
         }
         mut m = _fmt_spec_fixed(a, prec < 0 ? 6 : prec, "")
         if core_str.startswith(m, "10") {
            e += 1
            m = _fmt_spec_fixed(a / 10.0, prec < 0 ? 6 : prec, "")
         }
         body = m + ty + (e < 0 ? "-" : "+") + _fmt_spec_digits(e < 0 ? 0 - e : e, 2)
      } else {
         body = to_str(v)
      }
   }
   def sign_str = numeric ? (neg ? "-" : ((sign == "+") ? "+" : ((sign == " ") ? " " : ""))) : ""
   def total = sign_str.len + body.len
   if width <= total { return sign_str + body }
   mut pad = ""
   mut k = total
   while k < width { pad = pad + fill  k += 1 }
   if align.len == 0 { align = numeric ? ">" : "<" }
   if align == "<" { return sign_str + body + pad }
   if align == "=" { return sign_str + pad + body }
   if align == "^" {
      def left = core_str.str_slice(pad, 0, pad.len / 2)
      return left + sign_str + body + core_str.str_slice(pad, pad.len / 2, pad.len)
   }
   pad + sign_str + body
}

@inline
fn _core_bytes_like_len(any x) int {
   if is_str(x) { return __str_len(x) }
   if is_bytes(x) { return __load64_idx(x, -16) >> 1 }
   if is_list(x) { return __list_len(x) }
   0
}

@returns_owned
fn _core_bytes_like_to_list_len(any x, int n) list<int> {
   ;; The result length is known exactly. Fill a typed list in place instead
   ;; of crossing the generic `append(any, any)` boundary for each byte.
   if n <= 0 { return [] }
   mut list<int> out = list(n)
   mut i = 0
   while i < n {
      out[i] = load8(x, i) & 255
      i += 1
   }
   out
}

@returns_owned
fn _core_bytes_like_to_list(any x) list<int> {
   return _core_bytes_like_to_list_len(x, _core_bytes_like_len(x))
}

@returns_owned
fn _core_str_to_list(str x) list<int> {
   return _core_bytes_like_to_list(x)
}

fn _core_hex_nibble(int c) int {
   return match c {
      48..57 -> c - 48
      65..70 -> c - 55
      97..102 -> c - 87
      _ -> 0
   }
}

@returns_owned
fn _core_unhex(str hex) list<int> {
   def n = _core_bytes_like_len(hex)
   if n <= 0 { return [] }
   ;; Hex decoding also has a fixed result size; indexed writes keep the
   ;; byte accumulator's list element type explicit in instrumented builds.
   def count = (n + 1) / 2
   mut list<int> out = list(count)
   mut i = 0
   mut j = 0
   if (n % 2) == 1 {
      out[j] = _core_hex_nibble(load8(hex, 0))
      i = 1
      j += 1
   }
   while i < n {
      def hi, lo = _core_hex_nibble(load8(hex, i)), _core_hex_nibble(load8(hex, i + 1))
      out[j] = (hi << 4) | lo
      i += 2
      j += 1
   }
   out
}

@returns_owned
fn _core_bigint_to_bytes(bigint x) list<int> {
   __bigint_to_bytes(x)
}

fn atoi(any s) int {
   "Parses a base-10 integer from string `s`."
   if !is_str(s) { return 0 }
   def n = _core_bytes_like_len(s)
   if n == 0 { return 0 }
   mut sign = 1
   mut i = 0
   if load8(s, 0) == 45 {
      sign = -1
      i = 1
   }
   mut out = 0
   while i < n {
      def c = load8(s, i)
      if c < 48 || c > 57 { break }
      out = out * 10 + (c - 48)
      i += 1
   }
   out * sign
}

@inline
fn str(any v) str {
   "Converts `v` to a string. Canonical cast spelling for string values."
   to_str(v)
}

@returns_owned
fn chr(int code) str {
   "Returns a single-character string from a Unicode code point."
   use core.str
   if code < 0 || code > 1114111 { return "" }
   ;; Build bytes through the runtime string builder.  Besides avoiding a
   ;; temporary raw allocation, this keeps the byte writes within the string
   ;; runtime's checked allocation path.
   mut ptr out = core_str.Builder(5)
   if code <= 127 {
      out = core_str.builder_append_byte(out, code)
   } elif code <= 2047 {
      out = core_str.builder_append_byte(out, 192 | (code >> 6))
      out = core_str.builder_append_byte(out, 128 | (code & 63))
   } elif code <= 65535 {
      out = core_str.builder_append_byte(out, 224 | (code >> 12))
      out = core_str.builder_append_byte(out, 128 | ((code >> 6) & 63))
      out = core_str.builder_append_byte(out, 128 | (code & 63))
   } else {
      out = core_str.builder_append_byte(out, 240 | (code >> 18))
      out = core_str.builder_append_byte(out, 128 | ((code >> 12) & 63))
      out = core_str.builder_append_byte(out, 128 | ((code >> 6) & 63))
      out = core_str.builder_append_byte(out, 128 | (code & 63))
   }
   def str result = core_str.builder_to_str(out)
   core_str.builder_free(out)
   result
}

@returns_owned
fn __kwarg(any k, any v) any {
   def p = kwarg_new_raw(k, v)
   if !p { panic("kwarg allocation failed") }
   p
}

fn is_kwargs(any x) bool {
   "Returns **true** if `x` is a keyword argument wrap object."
   if !x || __is_int(x) { return false }
   _core_has_tag(x, runtime_tag_raw("kwarg"))
}

@returns_owned
fn kwarg(any k, any v) any {
   "Creates a keyword-argument pair."
   __kwarg(k, v)
}

fn get_kwarg_key(any x) any {
   "Returns keyword-argument key."
   load64(x, 0)
}

fn get_kwarg_val(any x) any {
   "Returns keyword-argument value."
   load64(x, 8)
}

fn get(any obj, any key, any default=0) any {
   "Gets item/key with fallback."
   if is_dict(obj) { return dict_get(obj, key, default) }
   core_ref.get(obj, key, default)
}

fn index_read(any obj, any key) any {
   "Strict index read for `obj[key]`."
   core_ref.index_read(obj, key)
}

fn slice(any obj, int start, any stop, int step=1) any {
   "Returns a sliced copy."
   core_ref.slice(obj, start, stop, step)
}

fn append(any lst, any v) any {
   "Appends value to list-like container."
   return core_ref.append(lst, v)
}

fn pop(any lst) any {
   "Pops last value from list-like container."
   core_ref.pop(lst)
}

fn extend(any lst, any other) any {
   "Extends list-like container."
   return core_ref.extend(lst, other)
}

@jit
fn len(any x) int {
   "Returns the number of elements in a collection or the length of a string."
   if __is_nil(x) { return 0 }
   ;; Lists/tuples can be legacy managed objects or native tbufs.  Read the
   ;; count through the representation-aware helper instead of treating byte
   ;; offset zero as the length (which is the first native-tbuf element).
   if is_list(x) || is_set(x) || is_tuple(x) {
      if is_list(x) || is_tuple(x) { return __list_len(x) }
      return core_set.len(x)
   }
   if is_dict(x) { return core_ref.len(x) }
   ; Length metadata is tagged in managed objects. Reading it as raw scalar
   ; leaks the encoding for statically typed str/bytes receivers.
   if is_str(x) || is_bytes(x) { return core_ref.len(x) }
   core_ref.len(x)
}

fn _core_any_to_bytes(any value) list {
   if is_list(value) { return value }
   if is_bytes(value) || is_str(value) { return _core_bytes_like_to_list(value) }
   []
}

impl any {
   @inline
   fn long(any self) bigint { __long(self) }
   @inline
   fn to_bytes(any self) list {
      _core_any_to_bytes(self)
   }
   @inline
   fn as_bytes(any self) list {
      if is_int(self) { return _core_bigint_to_bytes(__bigint_from_int(self)) }
      _core_any_to_bytes(self)
   }
   @inline
   fn unhex(any self) list<int> {
      if is_str(self) { return _core_unhex(self) }
      []
   }
   @inline
   fn type_shape(any self, int max_depth=6) str { core_ref.type_shape(self, max_depth) }
   @inline
   fn is_shape(any self, any spec, int max_depth=6) bool { core_ref.is_shape(self, spec, max_depth) }
   @inline
   fn require_shape(any self, any spec, str msg="shape check failed", int max_depth=6) any { core_ref.require_shape(self, spec, msg, max_depth) }
   @inline
   fn len(any self) int {
      if is_list(self) || is_set(self) || is_tuple(self) {
         if is_list(self) || is_tuple(self) { return __list_len(self) }
         return core_set.len(self)
      }
      if is_dict(self) { return core_ref.len(self) }
      if is_str(self) || is_bytes(self) { return __load64_idx(self, -16) }
      core_ref.len(self)
   }
   @inline
   fn get(any self, any key, any default=0) any {
      if is_dict(self) { return dict_get(self, key, default) }
      return core_ref.get(self, key, default)
   }
   @inline
   fn set(any self, any key, any val) any { return core_ref.set(self, key, val) }
   @inline
   fn put(any self, any key, any val) any { return core_ref.set(self, key, val) }
   @inline
   fn add(any self, any val) any {
      if is_set(self) { return core_set._set_add(self, val) }
      if is_list(self) { return core_ref.append(self, val) }
      return core_ref.add(self, val)
   }
   @inline
   fn append(any self, any val) any { return core_ref.append(self, val) }
   @inline
   fn pop(any self) any { return core_ref.pop(self) }
   @inline
   fn extend(any self, any other) any { return core_ref.extend(self, other) }
   @inline
   fn contains(any self, any item) bool { return core_ref.contains(self, item) }
   @inline
   fn slice(any self, int start, any stop, int step=1) any { return core_ref.slice(self, start, stop, step) }
   @inline
   fn keys(any self) list { return core_ref.keys(self) }
   @inline
   fn values(any self) list { return core_ref.values(self) }
   @inline
   fn items(any self) list { return core_ref.items(self) }
   @inline
   fn merge(any self, any other) any { return dict_merge(self, other) }
   @inline
   fn map(any self, fnptr f) any { return core_iter.map(self, f) }
   @inline
   fn filter(any self, fnptr pred) any { return core_iter.filter(self, pred) }
   @inline
   fn reduce(any self, any init, fnptr f) any { return core_iter.reduce(self, init, f) }
   @inline
   fn each(any self, fnptr f) any { return core_iter.each(self, f) }
   @inline
   fn count(any self) int { return core_iter.count(self) }
   @inline
   fn count_if(any self, fnptr pred) int { return core_iter.count_if(self, pred) }
   @inline
   fn first(any self, any default=0) any { return core_iter.first(self, default) }
   @inline
   fn last(any self, any default=0) any { return core_iter.last(self, default) }
   @inline
   fn take(any self, int n) any { return core_iter.take(self, n) }
   @inline
   fn drop(any self, int n) any { return core_iter.drop(self, n) }
   @inline
   fn reverse(any self) any { core_iter.reverse(self) }
   @inline
   fn compact(any self) list { core_iter.compact(self) }
   @inline
   fn chunk(any self, int size) list { core_iter.chunk(self, size) }
   @inline
   fn windowed(any self, int size, int step=1) list { core_iter.windowed(self, size, step) }
   @inline
   fn delete(any self, any key) any {
      if is_dict(self) { return dict_remove(self, key) }
      if is_set(self) { return core_set.sub(self, key) }
      self
   }
   @inline
   fn remove(any self, any key) any { self.delete(key) }
   @inline
   fn clear(any self) any {
      if is_dict(self) { return dict_clear(self) }
      if is_set(self) { return core_set._set_clear(self) }
      if is_list(self) {
         __list_set_len_raw(self, 0)
         return self
      }
      if is_str(self) { return "" }
      self
   }
}

impl bigint {
   @inline
   fn bytes(bigint self) list<int> { _core_bigint_to_bytes(self) }
   @inline
   fn as_bytes(bigint self) list<int> { _core_bigint_to_bytes(self) }
}

impl str {
   @inline
   fn long(str self) bigint { return __long(self) }
   @inline
   fn to_bytes(str self) list<int> { return _core_str_to_list(self) }
   @inline
   fn as_bytes(str self) list<int> { return _core_bytes_like_to_list(self) }
   @inline
   fn unhex(str self) list<int> { return _core_unhex(self) }
   @inline
   fn len(str self) int { return __str_len(self) }
   @inline
   fn get(str self, any key, any default=0) any { return core_ref.get(self, key, default) }
   @inline
   fn slice(str self, int start, any stop, int step=1) any { return core_ref.slice(self, start, stop, step) }
   @inline
   fn map(str self, fnptr f) any { return core_iter.map(self, f) }
   @inline
   fn filter(str self, fnptr pred) any { return core_iter.filter(self, pred) }
   @inline
   fn reduce(str self, any init, fnptr f) any { return core_iter.reduce(self, init, f) }
   @inline
   fn each(str self, fnptr f) any { return core_iter.each(self, f) }
   @inline
   fn count(str self) int { return core_iter.count(self) }
   @inline
   fn count_if(str self, fnptr pred) int { return core_iter.count_if(self, pred) }
   @inline
   fn first(str self, any default=0) any { return core_iter.first(self, default) }
   @inline
   fn last(str self, any default=0) any { return core_iter.last(self, default) }
   @inline
   fn take(str self, int n) str { return core_iter.take(self, n) }
   @inline
   fn drop(str self, int n) str { return core_iter.drop(self, n) }
   @inline
   fn reverse(str self) any { return core_iter.reverse(self) }
   @inline
   fn chunk(str self, int size) list { return core_iter.chunk(self, size) }
   @inline
   fn windowed(str self, int size, int step=1) list { return core_iter.windowed(self, size, step) }
}

impl dict {
   @inline
   fn len(dict self) int { return core_ref.len(self) }
   @inline
   fn clone(dict self) dict { return dict_clone(self) }
   @inline
   fn get(dict self, any key, any default=0) any {
      ;; Runtime lookup handles both managed and native dictionary layouts.
      ;; Avoid rechecking the layout and falling through a second helper for
      ;; managed dictionaries on every method call.
      if is_str(key) { return __dict_get_str_raw(self, key, default) }
      return __dict_get_raw(self, key, default)
   }
   @inline
   fn set(dict self, any key, any val) dict { return core_ref.set(self, key, val) }
   @inline
   fn put(dict self, any key, any val) dict { return core_ref.set(self, key, val) }
   @inline
   fn contains(dict self, any key) bool { return dict_exists(self, key) }
   @inline
   fn delete(dict self, any key) dict { return dict_remove(self, key) }
   @inline
   fn clear(dict self) dict { return dict_clear(self) }
   @inline
   fn keys(dict self) list { return dict_keys(self) }
   @inline
   fn values(dict self) list { return dict_values(self) }
   @inline
   fn items(dict self) list { return dict_items(self) }
   @inline
   fn merge(dict self, dict other) dict { return dict_merge(self, other) }
}

impl list {
   @inline
   fn long(list self) bigint { return __long(self) }
   @inline
   fn to_bytes(list self) list { return self }
   @inline
   fn as_bytes(list self) list { return self }
   @inline
   fn bytes(list self) list { return self }
   @inline
   fn len(list self) int { return __list_len(self) }
   @inline
   fn get(list self, any key, any default=0) any { return core_ref.get(self, key, default) }
   @inline
   fn set(list self, any key, any val) list { return core_ref.set(self, key, val) }
   @inline
   fn put(list self, any key, any val) list { return core_ref.set(self, key, val) }
   @inline
   fn add(list self, any val) list { return core_ref.append(self, val) }
   @inline
   fn append(list self, any val) list { return core_ref.append(self, val) }
   @inline
   fn pop(list self) any { return core_ref.pop(self) }
   @inline
   fn extend(list self, any other) list { return core_ref.extend(self, other) }
   @inline
   fn clear(list self) list {
      __list_set_len_raw(self, 0)
      return self
   }
   @inline
   fn contains(list self, any item) bool { return core_ref.contains(self, item) }
   @inline
   fn join(list self, str sep="") str { return core_str.join(self, sep) }
   @inline
   fn slice(list self, int start, any stop, int step=1) any { return core_ref.slice(self, start, stop, step) }
   @inline
   fn map(list self, fnptr f) any { return core_iter.map(self, f) }
   @inline
   fn filter(list self, fnptr pred) any { return core_iter.filter(self, pred) }
   @inline
   fn reduce(list self, any init, fnptr f) any { return core_iter.reduce(self, init, f) }
   @inline
   fn each(list self, fnptr f) any { return core_iter.each(self, f) }
   @inline
   fn count(list self) int { return core_iter.count(self) }
   @inline
   fn count_if(list self, fnptr pred) int { return core_iter.count_if(self, pred) }
   @inline
   fn first(list self, any default=0) any { return core_iter.first(self, default) }
   @inline
   fn last(list self, any default=0) any { return core_iter.last(self, default) }
   @inline
   fn take(list self, int n) any { return core_iter.take(self, n) }
   @inline
   fn drop(list self, int n) any { return core_iter.drop(self, n) }
   @inline
   fn reverse(list self) any { return core_iter.reverse(self) }
   @inline
   fn compact(list self) list { return core_iter.compact(self) }
   @inline
   fn chunk(list self, int size) list { return core_iter.chunk(self, size) }
   @inline
   fn windowed(list self, int size, int step=1) list { return core_iter.windowed(self, size, step) }
}

impl tuple {
   @inline
   fn len(tuple self) int { return core_ref.len(self) }
   @inline
   fn get(tuple self, any key, any default=0) any { return core_ref.get(self, key, default) }
   @inline
   fn contains(tuple self, any item) bool { return core_ref.contains(self, item) }
   @inline
   fn map(tuple self, fnptr f) any { return core_iter.map(self, f) }
   @inline
   fn filter(tuple self, fnptr pred) any { return core_iter.filter(self, pred) }
   @inline
   fn reduce(tuple self, any init, fnptr f) any { return core_iter.reduce(self, init, f) }
   @inline
   fn count(tuple self) int { return core_iter.count(self) }
   @inline
   fn count_if(tuple self, fnptr pred) int { return core_iter.count_if(self, pred) }
   @inline
   fn first(tuple self, any default=0) any { return core_iter.first(self, default) }
   @inline
   fn last(tuple self, any default=0) any { return core_iter.last(self, default) }
   @inline
   fn take(tuple self, int n) any { return core_iter.take(self, n) }
   @inline
   fn drop(tuple self, int n) any { return core_iter.drop(self, n) }
   @inline
   fn reverse(tuple self) any { return core_iter.reverse(self) }
   @inline
   fn compact(tuple self) list { return core_iter.compact(self) }
   @inline
   fn chunk(tuple self, int size) list { return core_iter.chunk(self, size) }
   @inline
   fn windowed(tuple self, int size, int step=1) list { return core_iter.windowed(self, size, step) }
}

impl set {
   @inline
   fn len(set self) int { return core_ref.len(self) }
   @inline
   @returns_owned
   @consumes(self)
   fn add(set self, any key) set { return core_set._set_add(self, key) }
   @inline
   fn sub(set self, any key) set { return core_set._set_remove(self, key) }
   @inline
   fn remove(set self, any key) set { return core_set.sub(self, key) }
   @inline
   fn delete(set self, any key) set { return core_set.sub(self, key) }
   @inline
   fn contains(set self, any key) bool { return core_set._set_contains(self, key) }
   @inline
   fn clear(set self) set { return core_set._set_clear(self) }
   @inline
   fn values(set self) list { return core_set._set_values(self) }
}

impl bytes {
   @inline
   fn long(bytes self) bigint { return __long(self) }
   @inline
   fn to_list(bytes self) list<int> { return _core_bytes_like_to_list(self) }
   @inline
   fn to_bytes(bytes self) list<int> { return _core_bytes_like_to_list(self) }
   @inline
   fn as_bytes(bytes self) list<int> { return _core_bytes_like_to_list(self) }
   @inline
   fn bytes(bytes self) list<int> { return _core_bytes_like_to_list(self) }
   @inline
   fn len(bytes self) int { return __load64_idx(self, -16) >> 1 }
   @inline
   fn get(bytes self, int key, any default=0) int { return bytes_get(self, key, default) }
   @inline
   @borrows(self)
   @returns_borrow(self)
   fn set(bytes self, int key, int val) bytes { return bytes_set(self, key, val) }
   @inline
   @borrows(self)
   @returns_borrow(self)
   fn put(bytes self, int key, int val) bytes { return bytes_set(self, key, val) }
}

impl range {
   @inline
   fn len(range self) int { return core_ref.len(self) }
   @inline
   fn get(range self, any key, any default=0) any { return core_ref.get(self, key, default) }
   @inline
   fn keys(range self) list { return core_ref.keys(self) }
   @inline
   fn values(range self) list { return core_ref.values(self) }
   @inline
   fn items(range self) list { return core_ref.items(self) }
   @inline
   fn map(range self, fnptr f) any { return core_iter.map(self, f) }
   @inline
   fn filter(range self, fnptr pred) any { return core_iter.filter(self, pred) }
   @inline
   fn reduce(range self, any init, fnptr f) any { return core_iter.reduce(self, init, f) }
   @inline
   fn count(range self) int { core_iter.count(self) }
   @inline
   fn count_if(range self, fnptr pred) int { core_iter.count_if(self, pred) }
   @inline
   fn first(range self, any default=0) any { core_iter.first(self, default) }
   @inline
   fn last(range self, any default=0) any { core_iter.last(self, default) }
   @inline
   fn take(range self, int n) any { core_iter.take(self, n) }
   @inline
   fn drop(range self, int n) any { core_iter.drop(self, n) }
   @inline
   fn reverse(range self) any { core_iter.reverse(self) }
   @inline
   fn chunk(range self, int size) list { core_iter.chunk(self, size) }
   @inline
   fn windowed(range self, int size, int step=1) list { core_iter.windowed(self, size, step) }
   @inline
   fn contains(range self, any item) bool {
      core_ref.contains(self, item)
   }
}

@returns_owned
fn std_core_clone_list_impl(any lst) any {
   "Returns a copy of a list, or 0 when `lst` is not a list."
   if !is_list(lst) { return 0 }
   def n = lst.len
   mut list out = __list_new(0)
   mut i = 0
   while i < n {
      out = append(out, __load_item(lst, i))
      i += 1
   }
   out
}

fn _clone_list(any lst) any { std_core_clone_list_impl(lst) }

@inline
fn clone(any x) any {
   "Returns a shallow copy of lists, tuples, and dicts.
   Strings are returned unchanged."
   if is_list(x) { return std_core_clone_list_impl(x) }
   if is_tuple(x) { return _sorted_list_copy(x) }
   if is_str(x) { return x }
   if is_dict(x) { return dict_clone(x) }
   x
}

@jit
fn load_item(any lst, int i) any {
   "Loads the item at index `i` from list `lst`."
   __load_item(lst, i)
}

@jit
fn store_item(any lst, int i, any v) any {
   "Stores value `v` at index `i` in list `lst`."
   __store_item(lst, i, v) v
}

fn swap_items(any lst, int i, int j) any {
   "Swaps elements at indices `i` and `j` in list `lst`.
   Supports negative indices and returns the list."
   if !is_list(lst) { return lst }
   def n = lst.len
   if i < 0 { i += n }
   if j < 0 { j += n }
   if i < 0 || i >= n || j < 0 || j >= n { panic("swap index out of range") }
   if i == j { return lst }
   def tmp = __load_item(lst, i)
   lst[i] = __load_item(lst, j)
   lst[j] = tmp
   lst
}

@inline
fn swap(list lst, int i, int j) list {
   "Compatibility wrapper for list index swap."
   if !is_list(lst) { return lst }
   def n = __load64_idx(lst, 0)
   if i < 0 { i += n }
   if j < 0 { j += n }
   if i < 0 || i >= n || j < 0 || j >= n { panic("swap index out of range") }
   if i == j { return lst }
   def tmp = __load_item(lst, i)
   lst[i] = __load_item(lst, j)
   lst[j] = tmp
   lst
}

@returns_owned
fn swapped(any xs, int i, int j) any {
   "Returns a copy of `xs` with indices `i` and `j` exchanged.
   Lists return a new list ; tuples and strings preserve their type."
   if is_list(xs) {
      if xs.len <= 1 { return std_core_clone_list_impl(xs) }
      def out = std_core_clone_list_impl(xs)
      return swap_items(out, i, j)
   }
   if is_tuple(xs) {
      if xs.len <= 1 { return clone(xs) }
      def out = _sorted_list_copy(xs)
      swap_items(out, i, j)
      list_as_tuple_raw(out)
      return out
   }
   if is_str(xs) {
      def n = xs.len
      if i < 0 { i += n }
      if j < 0 { j += n }
      if i < 0 || i >= n || j < 0 || j >= n {
         panic("swap index out of range")
      }
      if i == j { return xs }
      def left = core_str.str_slice(xs, i, i + 1)
      def right = core_str.str_slice(xs, j, j + 1)
      if i < j {
         return core_str.str_slice(xs, 0, i) + right +
         core_str.str_slice(xs, i + 1, j) + left +
         core_str.str_slice(xs, j + 1, n)
      }
      core_str.str_slice(xs, 0, j) + left +
      core_str.str_slice(xs, j + 1, i) + right +
      core_str.str_slice(xs, i + 1, n)
   }
   xs
}

@returns_owned
fn _sorted_list_copy(any xs) list {
   def n = xs.len
   mut out = __list_new(n)
   mut i = 0
   while i < n {
      out = append(out, xs[i])
      i += 1
   }
   out
}

@returns_owned
fn _char_list_to_str(list chars) str {
   use core.str
   def n = chars.len
   mut out = ""
   mut i = 0
   while i < n {
      ; Chars stored by append may live in descriptor slots; read them back
      ; through the canonical decoder and concatenate.  The builder path
      ; measures `s.len` from a zero-seeded length slot for these values.
      out = out + __tbuf_index_any_raw(chars, i)
      i += 1
   }
   out
}

@returns_owned
fn _empty_tuple() tuple {
   mut out = __list_new(0)
   list_as_tuple_raw(out)
}

fn sort(any xs) any {
   "Sorts sequences.
   - lists: sorts in place and returns the same list
   - strings: returns a sorted string copy
   - tuples: returns a sorted tuple copy
   - ranges: returns a sorted list copy"
   __sort_any(xs)
}

fn sorted(any xs) any {
   "Returns a sorted copy of `xs`.
   Lists and tuples are copied to lists before sorting ; strings return a sorted string copy."
   __sorted_any(xs)
}

fn clear(any x) any {
   "Clears a container.
   Lists, dicts, and sets are cleared in place.
   Strings and tuples return an empty value of the same outer shape."
   if is_list(x) {
      __list_set_len_raw(x, 0)
      return x
   }
   if is_dict(x) { return dict_clear(x) }
   if is_set(x) { return core_set._set_clear(x) }
   if is_str(x) { return "" }
   if is_tuple(x) { return _empty_tuple() }
   x
}

fn add(any a, any b) any {
   "Generic addition for primitives and objects.
   Also appends to lists and inserts into sets."
   if is_set(a) { return core_set._set_add(a, b) }
   if is_list(a) && !(is_list(b) || is_tuple(b)) { return a.append(b) }
   if __is_int(a) && __is_int(b) { return __add(a, b) }
   core_ref.add(a, b)
}

fn sub(any a, any b) any {
   "Generic subtraction for primitives and objects.
   Also removes `b` from sets."
   if is_set(a) { return core_set._set_remove(a, b) }
   if __is_int(a) && __is_int(b) { return __sub(a, b) }
   core_ref.sub(a, b)
}

fn mul(any a, any b) any {
   "Generic multiplication for primitives and objects(handles bigint)."
   if __is_int(a) && __is_int(b) { return __mul(a, b) }
   core_ref.mul(a, b)
}

fn div(any a, any b) any {
   "Generic division for primitives and objects(handles bigint)."
   if __is_int(a) && __is_int(b) {
      if b == 0 { panic("division by zero") }
      return __div(a, b)
   }
   core_ref.div(a, b)
}

fn mod(any a, any b) any {
   "Generic modulus for primitives and objects(handles bigint)."
   __mod(a, b)
}

@jit
fn lt(any a, any b) bool {
   "Generic less-than for primitives and objects(handles bigint)."
   __lt(a, b)
}

@jit
fn le(any a, any b) bool {
   "Generic less-than-or-equal for primitives and objects(handles bigint)."
   __le(a, b)
}

@jit
fn gt(any a, any b) bool {
   "Generic greater-than for primitives and objects(handles bigint)."
   __gt(a, b)
}

@jit
fn ge(any a, any b) bool {
   "Generic greater-than-or-equal for primitives and objects(handles bigint)."
   __ge(a, b)
}

def str OS = __os_name()
def str ARCH = __arch_name()
def IS_LINUX   = linux
def IS_MACOS   = macos
def IS_WINDOWS = windows
def IS_X86_64  = x86_64
def IS_AARCH64 = aarch64
def IS_ARM     = arm

fn _pow2_step(int n, int value) int {
   if value >= n { return value }
   _pow2_step(n, value << 1)
}

fn _pow2(int n) int {
   if n <= 1 { return 1 }
   if n > 134217728 {
      panic("container capacity overflow")
      return 0
   }
   _pow2_step(n, 2)
}

#main {
   def xs = [1, 2, 3]
   def cloned = clone(xs)
   cloned[0] = 9
   assert(xs[0] == 1 && cloned[0] == 9, "core clone detaches list")
   swap(xs, 0, 2)
   assert(xs[0] == 3 && xs[2] == 1, "core swap indexed assignment")
   def ys = swapped([4, 5, 6], 0, 2)
   assert(ys[0] == 6 && ys[2] == 4, "core swapped copy")
   def d = dict().set("a", 1).set("b", 2)
   assert(d.keys.len == 2 && d.values.len == 2 && d.items.len == 2, "core dict item builders")
   assert(repr([1, "x"]) == "[1, \"x\"]", "core repr raw store")
   assert(to_str({"a": 1}).contains("a: 1"), "core dict to_str")
   assert(is_str(OS) && OS.len > 0 && is_str(ARCH) && ARCH.len > 0, "core platform globals")
   def unary_a = 10
   assert(-unary_a == -10 && ~unary_a == -11 && ~0 == -1 && ~(-1) == 0, "core unary operators")
   mut unary_count = 5
   ++unary_count
   --unary_count
   assert(unary_count == 5, "core increment and decrement")
   mut unary_sum = 0
   mut unary_i = 0
   while unary_i < 10 {
      unary_sum = unary_sum + unary_i
      ++unary_i
   }
   assert(unary_sum == 45, "core loop update")
   mut compound = 10
   compound += 5
   compound -= 3
   compound *= 2
   compound /= 4
   compound %= 4
   assert(compound == 2, "core compound assignment")
   #x86 {
      assert(asm("mov $1, $0", "=r,r", 42) == 42, "core x86 inline asm")
   } #elif arm || aarch64 {
      def asm_value = asm("mov $0, $1", "=r,r", 42)
      assert((arm && !aarch64) ? (asm_value & 4294967295) == 42 : asm_value == 42, "core arm inline asm")
   } #endif
   @jit
   fn selftest_fast_add(any a, any b) any { a + b }
   @pure
   fn selftest_pure_inc(any value) any { value + 1 }
   fn selftest_ctpop(any value) any { intrinsic("ctpop.i64", value) }
   assert(selftest_fast_add(10, 20) == 30 && selftest_pure_inc(9) == 10 && selftest_ctpop(0xf0f0) == 8, "core attributes and intrinsics")
   struct SelftestVec2 { i32 x, i32 y }
   @packed
   struct SelftestPackedPair { i32 left, i64 right }
   assert(__layout_size("SelftestVec2") == 8 && __layout_offset("SelftestVec2", "y") == 4 && __layout_size("SelftestPackedPair") == 12, "core layouts")
   print("✓ core self-test passed")
}
