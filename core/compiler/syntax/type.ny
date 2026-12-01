;; Keywords: syntax type core
;; Runtime type utilities for Nytrix.
;;
;; The compiler still needs a small amount of primitive type knowledge for code
;; generation, but public runtime grouping is intentionally data-driven here:
;; aliases such as `num -> number` and groups such as `number = [int, float,
;; bigint]` are normal Ny values and can be extended by user code.
;; References:
;; - core.compiler.syntax
;; - core
module core.compiler.syntax.type(
   is_int, is_float, is_number, is_bool, is_nil,
   is_list, is_dict, is_str, is_tuple, is_set,
   is_bigint, is_poly, is_matrix,
   type_tag, type_name, normalize_type_name, define_type_alias, type_alias,
   define_type_group, extend_type_group, type_group, type_group_members,
   type_group_names, type_groups, is_type_group, is_type, is_one_of,
   require_type, assert_type, require_one_of, assert_one_of,
   register_type, is_registered_type
)

use core
use core.error
use core.primitives as core_prim
use core.str (join)

def TAG_NIL     = 0
def TAG_INT     = 1
def TAG_FFI_PTR = core_prim.runtime_tag_raw("ffi_ptr")
def TAG_LIST    = core_prim.runtime_tag_raw("list")
def TAG_DICT    = core_prim.runtime_tag_raw("dict")
def TAG_SET     = core_prim.runtime_tag_raw("set")
def TAG_TUPLE   = core_prim.runtime_tag_raw("tuple")
def TAG_RANGE   = core_prim.runtime_tag_raw("range")
def TAG_CLOSURE = core_prim.runtime_tag_raw("ptr")
def TAG_FLOAT   = core_prim.runtime_tag_raw("float")
def TAG_COMPLEX = core_prim.runtime_tag_raw("complex")
def TAG_STR1    = core_prim.runtime_tag_raw("str")
def TAG_STR2    = core_prim.runtime_tag_raw("str_const")
def TAG_BYTES   = core_prim.runtime_tag_raw("bytes")
def TAG_BIGINT  = core_prim.runtime_tag_raw("bigint")
def TAG_BIGFLOAT = core_prim.runtime_tag_raw("bigfloat")
def TAG_POLY    = 302
def TAG_MATRIX  = 303
mut TYPE_NAMES = nil
mut TYPE_ALIASES = nil
mut TYPE_GROUPS = nil
mut TYPE_GROUP_ORDER = nil

;; Native mutable bool globals currently read back as false across calls. Use
;; an integer sentinel so ordinary type queries do not rebuild and erase the
;; alias/group tables on every call.
mut int TYPE_REGISTRY_READY = 0

fn _name_in_list(any xs, str name) bool {
   if !(is_list(xs) || is_tuple(xs)) { return false }
   mut i = 0
   while i < xs.len {
      if xs[i] == name { return true }
      i += 1
   }
   false
}

fn _clone_spec_list(any members) list {
   mut out = list(0)
   if type_tag(members) == TAG_NIL { return out }
   if is_list(members) || is_tuple(members) {
      mut i = 0
      while i < members.len {
         out = out.append(members[i])
         i += 1
      }
      return out
   }
   return out.append(members)
}

fn _type_name_set(int tag, str name) str {
   TYPE_NAMES = dict_set(TYPE_NAMES, tag, name)
   name
}

fn _registry_get(any registry, str name) any {
   dict_get(registry, __cstr_to_str(name), nil)
}

fn _registry_set(any registry, str name, any value) dict {
   dict_set(registry, __cstr_to_str(name), value)
}

fn _type_alias_set(str name, str target) str {
   def str canonical_target = __cstr_to_str(target)
   TYPE_ALIASES = _registry_set(TYPE_ALIASES, name, canonical_target)
   canonical_target
}

fn _type_group_set(str name, any members) list {
   def str canonical_name = __cstr_to_str(name)
   def xs = _clone_spec_list(members)
   TYPE_GROUPS = _registry_set(TYPE_GROUPS, canonical_name, xs)
   if !_name_in_list(TYPE_GROUP_ORDER, canonical_name) {
      TYPE_GROUP_ORDER = TYPE_GROUP_ORDER.append(canonical_name)
   }
   xs
}

fn _types_init() int {
   ;; Do not query a string key here: literal C-string and managed-string keys
   ;; can take different hash paths at the imported module boundary. The int
   ;; flag plus an actual dictionary is sufficient to detect the seeded state.
   if TYPE_REGISTRY_READY == 1 { return 0 }
   TYPE_NAMES = dict(32)
   TYPE_ALIASES = dict(64)
   TYPE_GROUPS = dict(32)
   TYPE_GROUP_ORDER = list(64)
   _type_name_set(TAG_NIL, "nil")
   _type_name_set(TAG_INT, "int")
   _type_name_set(TAG_FFI_PTR, "ffi_ptr")
   _type_name_set(TAG_LIST, "list")
   _type_name_set(TAG_DICT, "dict")
   _type_name_set(TAG_SET, "set")
   _type_name_set(TAG_TUPLE, "tuple")
   _type_name_set(TAG_RANGE, "range")
   _type_name_set(TAG_CLOSURE, "ptr")
   _type_name_set(TAG_FLOAT, "float")
   _type_name_set(TAG_COMPLEX, "complex")
   _type_name_set(TAG_STR1, "str")
   _type_name_set(TAG_STR2, "str")
   _type_name_set(TAG_BYTES, "bytes")
   _type_name_set(TAG_BIGINT, "bigint")
   _type_name_set(TAG_BIGFLOAT, "bigfloat")
   _type_name_set(TAG_POLY, "poly")
   _type_name_set(TAG_MATRIX, "matrix")
   _type_alias_set("none", "nil")
   _type_alias_set("string", "str")
   _type_alias_set("byte_string", "bytes")
   _type_alias_set("BigInt", "bigint")
   _type_alias_set("BigFloat", "bigfloat")
   _type_alias_set("Poly", "poly")
   _type_alias_set("Matrix", "matrix")
   _type_alias_set("num", "number")
   _type_alias_set("numeric", "number")
   _type_alias_set("sequence", "seq")
   _type_alias_set("function", "fnptr")
   _type_alias_set("i8", "int")
   _type_alias_set("i16", "int")
   _type_alias_set("i32", "int")
   _type_alias_set("i64", "int")
   _type_alias_set("i128", "int")
   _type_alias_set("u8", "int")
   _type_alias_set("u16", "int")
   _type_alias_set("u32", "int")
   _type_alias_set("u64", "int")
   _type_alias_set("u128", "int")
   _type_alias_set("char", "int")
   _type_alias_set("handle", "int")
   _type_alias_set("f32", "float")
   _type_alias_set("f64", "float")
   _type_alias_set("f128", "float")
   _type_group_set("number", ["int", "float", "bigint", "bigfloat"])
   _type_group_set("scalar", ["number", "bool", "str"])
   _type_group_set("seq", ["list", "tuple", "str", "range"])
   _type_group_set("collection", ["list", "dict", "set", "tuple"])
   _type_group_set("container", ["collection", "bytes", "range"])
   _type_group_set("iterable", ["seq", "set", "dict", "bytes"])
   _type_group_set("indexable", ["seq", "dict", "bytes"])
   TYPE_REGISTRY_READY = 1
   0
}

fn normalize_type_name(str name) str {
   "Returns the canonical runtime type/group name after resolving aliases."
   _types_init()
   mut cur = name
   mut i = 0
   while i < 16 {
      ;; Normalize the string representation before hashing: statically known
      ;; string arguments may cross module calls as raw C-string pointers.
      def next = _registry_get(TYPE_ALIASES, cur)
      if type_tag(next) == TAG_NIL || next == cur { return cur }
      cur = next
      i += 1
   }
   cur
}

fn define_type_alias(str name, str target) str {
   "Defines `name` as an alias for `target` and returns the canonical target."
   _types_init()
   def canonical = normalize_type_name(target)
   _type_alias_set(name, canonical)
}

fn type_alias(str name, str target) str {
   "Alias for define_type_alias."
   define_type_alias(name, target)
}

fn _canonical_spec_list(any members) list {
   def xs = _clone_spec_list(members)
   mut out = list(xs.len)
   mut i = 0
   while i < xs.len {
      def item = xs[i]
      if is_str(item) {
         out = out.append(normalize_type_name(to_str(item)))
      } else {
         out = out.append(item)
      }
      i += 1
   }
   out
}

fn define_type_group(str name, any members) list {
   "Defines a runtime type group. Members can be type names, tags, aliases, or other groups."
   _types_init()
   _type_group_set(normalize_type_name(name), _canonical_spec_list(members))
}

fn extend_type_group(str name, any members) list {
   "Adds members to a runtime type group without duplicating existing entries."
   _types_init()
   def key = normalize_type_name(name)
   mut out = _registry_get(TYPE_GROUPS, key)
   if !is_list(out) { out = list(0) }
   def add = _canonical_spec_list(members)
   mut i = 0
   while i < add.len {
      def item = add[i]
      mut exists = false
      mut j = 0
      while j < out.len {
         if out[j] == item { exists = true }
         j += 1
      }
      if !exists { out = out.append(item) }
      i += 1
   }
   _type_group_set(key, out)
}

fn type_group_members(str name) list {
   "Returns a copy of the members for type group `name`, or an empty list."
   _types_init()
   def members = _registry_get(TYPE_GROUPS, normalize_type_name(name))
   _clone_spec_list(members)
}

fn type_group(str name) list {
   "Alias for type_group_members."
   type_group_members(name)
}

fn type_group_names() list {
   "Returns known type group names in registration order."
   _types_init()
   _clone_spec_list(TYPE_GROUP_ORDER)
}

fn type_groups() dict {
   "Returns a shallow copy of the type-group registry."
   _types_init()
   mut out = dict(32)
   mut i = 0
   while i < TYPE_GROUP_ORDER.len {
      def name = TYPE_GROUP_ORDER.get(i, "")
      out = dict_set(out, name, _registry_get(TYPE_GROUPS, name))
      i += 1
   }
   out
}

fn is_type_group(str name) bool {
   "Returns true when `name` resolves to a registered type group."
   _types_init()
   type_tag(_registry_get(TYPE_GROUPS, normalize_type_name(name))) != TAG_NIL
}

fn is_int(any x) bool {
   "Check if x is an integer(tagged pointer with LSB=1)."
   __is_int(x)
}

fn is_float(any x) bool {
   "Check if x is a boxed f64 float."
   __is_float_obj(x)
}

fn is_bool(any x) bool {
   "Check if x is a boolean."
   x == true || x == false
}

fn is_nil(any x) bool {
   "Check if x is nil. Integer 0 is NOT nil."
   if __is_int(x) { return false }
   type_tag(x) == TAG_NIL
}

fn is_list(any x) bool {
   "Check if x is a list."
   ;; REPL/lazy modules do not guarantee module-level TAG_* initializers have
   ;; run before this predicate is first called.  Resolve the builtin tag at
   ;; the use site so native tbuf lists and AOT values share one contract.
   __has_tag(x, core_prim.runtime_tag_raw("list"))
}

fn is_dict(any x) bool {
   "Check if x is a dict."
   __has_tag(x, core_prim.runtime_tag_raw("dict"))
}

fn is_str(any x) bool {
   "Check if x is a string."
   def int tag = type_tag(x)
   tag == core_prim.runtime_tag_raw("str") ||
   tag == core_prim.runtime_tag_raw("str_const")
}

fn is_tuple(any x) bool {
   "Check if x is a tuple."
   __has_tag(x, core_prim.runtime_tag_raw("tuple"))
}

fn is_set(any x) bool {
   "Check if x is a set."
   __has_tag(x, core_prim.runtime_tag_raw("set"))
}

fn is_bigint(any x) bool {
   "Check if x is a BigInt."
   def f = dict_get(globals(), "core.math.nt.is_bigint", nil)
   ;; The shared global registry can contain truthy scalar markers as well as
   ;; callable values. Only invoke the optional probe when its runtime tag is
   ;; the function-pointer tag; otherwise use this module's local tag check.
   if type_tag(f) == TAG_CLOSURE { return f(x) == true }
   type_tag(x) == TAG_BIGINT
}

fn is_bigfloat(any x) bool {
   "Check if x is a native BigFloat."
   type_tag(x) == TAG_BIGFLOAT
}

fn is_poly(any x) bool {
   "Check if x is a Polynomial(tag 302)."
   def f = dict_get(globals(), "core.math.algebra.poly.is_poly", nil)
   if f { return f(x) == true }
   type_tag(x) == TAG_POLY
}

fn is_matrix(any x) bool {
   "Check if x is a Matrix(tag 303)."
   def f = dict_get(globals(), "core.math.matrix.is_matrix", nil)
   if f { return f(x) == true }
   type_tag(x) == TAG_MATRIX
}

fn is_number(any x) bool {
   "Check if x is a member of the language-defined `number` group."
   is_type(x, "number")
}

fn type_tag(any x) int {
   "Get the runtime tag of x."
   __tagof(x)
}

fn type_name(any x) str {
   "Get the canonical runtime type name for x."
   _types_init()
   if is_nil(x) { return "nil" }
   if is_int(x) { return "int" }
   if is_bool(x) { return "bool" }
   if is_float(x) { return "float" }
   def int tag = type_tag(x)
   def name = dict_get(TYPE_NAMES, tag, nil)
   if type_tag(name) != TAG_NIL { return name }
   if !x { return "nil" }
   f"unknown({tag})"
}

fn _is_leaf_type(any x, str name) bool {
   match name {
      "any" -> true
      "int" -> is_int(x)
      "float" -> is_float(x)
      "complex" -> type_tag(x) == TAG_COMPLEX
      "bool" -> is_bool(x)
      "nil" -> is_nil(x)
      "list" -> is_list(x)
      "dict" -> is_dict(x)
      "set" -> is_set(x)
      "tuple" -> is_tuple(x)
      "range" -> type_tag(x) == TAG_RANGE
      "bytes" -> type_tag(x) == TAG_BYTES
      "str" -> is_str(x)
      "ptr" -> is_ptr(x)
      "ffi_ptr" -> type_tag(x) == TAG_FFI_PTR
      "bigint" -> is_bigint(x)
      "bigfloat" -> is_bigfloat(x)
      "poly" -> is_poly(x)
      "matrix" -> is_matrix(x)
      _ -> is_registered_type(x, name)
   }
}

fn _is_type_spec_at(any x, any spec, int depth) bool {
   if depth <= 0 { return false }
   if is_str(spec) { return _type_name_accepts_at(x, to_str(spec), depth) }
   if is_int(spec) { return type_tag(x) == spec }
   if is_list(spec) || is_tuple(spec) { return _any_type_spec_at(x, spec, depth - 1) }
   false
}

fn _any_type_spec_at(any x, any specs, int depth) bool {
   mut i = 0
   while i < specs.len {
      if _is_type_spec_at(x, specs[i], depth) { return true }
      i += 1
   }
   false
}

fn _type_name_accepts_at(any x, str name, int depth) bool {
   if depth <= 0 { return false }
   _types_init()
   def n = normalize_type_name(name)
   def group = _registry_get(TYPE_GROUPS, n)
   if type_tag(group) != TAG_NIL {
      return _any_type_spec_at(x, group, depth - 1)
   }
   _is_leaf_type(x, n)
}

fn is_type(any x, any spec) bool {
   "Returns true when x matches a type spec.
   Specs can be canonical type names, aliases, group names, numeric tags, or
   lists/tuples of any of those. Built-in groups such as `number` and `seq`
   are ordinary language-level groups and can be extended or replaced."
   _is_type_spec_at(x, spec, 16)
}

fn is_one_of(any x, any spec) bool {
   "Alias for is_type with list/tuple union specs."
   is_type(x, spec)
}

fn _type_spec_to_str(any spec) str {
   if is_list(spec) || is_tuple(spec) {
      mut parts = list(0)
      mut i = 0
      while i < spec.len {
         parts = parts.append(_type_spec_to_str(spec[i]))
         i += 1
      }
      return "[" + join(parts, ", ") + "]"
   }
   to_str(spec)
}

fn require_type(any x, any spec, str msg="type check failed") any {
   "Return x if it matches spec, otherwise panic with msg."
   if !is_type(x, spec) { panic(msg) }
   x
}

fn assert_type(any x, any spec, str msg="type check failed") any {
   "Assert that x matches a type spec, panic with expected and actual type names."
   if !is_type(x, spec) { panic(f"{msg}: expected {_type_spec_to_str(spec)}, got {type_name(x)}") }
   x
}

fn require_one_of(any x, any spec, str msg="type check failed") any {
   "Return x if it matches spec, otherwise panic with msg."
   require_type(x, spec, msg)
}

fn assert_one_of(any x, any spec, str msg="type check failed") any {
   "Assert that x matches a type spec, panic with expected and actual type names."
   assert_type(x, spec, msg)
}

mut CUSTOM_TYPES = dict(0)
mut NEXT_CUSTOM_TAG = 200

fn register_type(str name) int {
   "Register a new custom type name, returns assigned tag."
   def existing = dict_get(CUSTOM_TYPES, name, nil)
   if type_tag(existing) != TAG_NIL { return existing }
   def tag = NEXT_CUSTOM_TAG
   CUSTOM_TYPES = CUSTOM_TYPES.set(name, tag)
   NEXT_CUSTOM_TAG += 1
   if NEXT_CUSTOM_TAG > 299 { panic("Too many custom types(max 100)") }
   tag
}

fn is_registered_type(any x, str name) bool {
   "Check if x is of registered custom type name."
   def tag = dict_get(CUSTOM_TYPES, name, nil)
   if tag == nil { return false }
   __tagof(x) == tag
}

#main {
   assert(is_int(42), "syntax type is_int")
   assert(is_float(3.14), "syntax type is_float")
   assert(is_bool(true), "syntax type is_bool")
   assert(is_list([1, 2, 3]), "syntax type is_list")
   assert(is_dict({"a": 1}), "syntax type is_dict")
   assert(is_str("hello"), "syntax type is_str")
   assert(type_name(42) == "int", "syntax type_name int")
   assert(normalize_type_name("num") == "number", "syntax type alias")
   assert(is_type(42, "number"), "syntax number accepts int")
   assert(is_type(3.14, "number"), "syntax number accepts float")
   assert(!is_type("42", "number"), "syntax number rejects str")
   assert(is_type("abc", "seq"), "syntax seq accepts str")
   assert(type_group_members("number").len >= 3, "syntax group members")
   define_type_alias("text", "str")
   define_type_group("textish", ["text"])
   assert(is_type("abc", "textish"), "syntax custom group alias")
   extend_type_group("textish", ["list"])
   assert(is_type(["a"], "textish"), "syntax custom group extension")
   assert(require_type(42, "number", "must be number") == 42, "syntax require_type")
   assert(assert_type([1, 2, 3], "seq", "must be seq").len == 3, "syntax assert_type")
   def tag = register_type("SelfTestType")
   assert(tag >= 200, "syntax custom type tag")
   assert(register_type("SelfTestType") == tag, "syntax custom type stable")
   print("✓ core.compiler.syntax.type self-test passed")
}
