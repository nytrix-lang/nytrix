;; CPU-only shader validation and invariant oracles; never creates a GPU device.
;; 100% Nytrix port of shader_invariant_cpu.py.
;;
;; Run from the repository root. --baseline points to the pre-change GLSL files
;; when comparing an audit patch. The ordinary validation does not require them.
use core
use core.str as str
use core.os (file_read, file_write, getcwd)
use core.os.fs as fs
use core.os.path as path
use core.os.sys as sys
use core.os.args as cli
use core.os.subprocess (run_capture)

def MATERIAL_FLAGS = [
   "NY_VK_BRANCHLESS_OFF",
   "NY_VK_REVERSE_Z",
   "NY_VK_STIPPLE",
   "NY_VK_DEPTH_PEEL",
   "NY_VK_FOG_FAR"
]

def HIZ_FLAGS = ["NY_VK_REVERSE_Z", "HIZ_SAMPLE_FREE", "HIZ_STATS", "HIZ_CONE_BACKFACE"]
def FOG = "#define NY_VK_FOG_FAR float(100)\n#define NY_VK_FOG_NEAR_FRACTION (float(75)/100.0)\n#define NY_VK_FOG_COLOR vec3(float(100)/255.0,float(115)/255.0,float(135)/255.0)"
def FIELDS = [
   "name", "opt", "bytes", "instructions", "loads", "stores", "access_chains",
   "inverse", "determinant", "length", "transpose", "query_levels", "flags"
]

fn _root_dir() str {
   mut dir = getcwd()
   mut i = 0
   while i < 10 {
      if fs.is_dir(path.join(dir, "etc/assets/shaders")) { return dir }
      def parent = path.dirname(dir)
      if parent == dir { break }
      dir = parent
      i += 1
   }
   getcwd()
}

fn _abs_path(str value, str root) str {
   if value.len == 0 { return "" }
   if path.is_abs(value) { return path.normalize(value) }
   path.normalize(path.join(root, value))
}

fn _mkdir_p(str dir_path) {
   if dir_path.len == 0 { return }
   def norm = path.normalize(dir_path)
   if fs.is_dir(norm) { return }
   def parts = str.split(norm, "/")
   mut prefix = ""
   mut i = 0
   while i < parts.len {
      def part = to_str(parts.get(i, ""))
      if part.len > 0 && part != "." {
         if prefix.len == 0 {
            prefix = path.is_abs(norm) ? ("/" + part) : part
         } else {
            prefix = prefix + "/" + part
         }
         if !fs.is_dir(prefix) { _ = fs.make_dir(prefix) }
      }
      i += 1
   }
}

fn _read_text(str file) str {
   def loaded = file_read(file)
   if is_err(loaded) { panic("Cannot read " + file) }
   unwrap(loaded)
}

fn _write_text(str file, str text) {
   def written = file_write(file, text)
   if is_err(written) { panic("Cannot write " + file) }
}

fn _has(list items, str needle) bool {
   mut i = 0
   while i < items.len {
      if to_str(items.get(i, "")) == needle { return true }
      i += 1
   }
   false
}

fn _concat(list a, list b) list {
   mut out = []
   mut i = 0
   while i < a.len {
      out = out.append(a.get(i))
      i += 1
   }
   i = 0
   while i < b.len {
      out = out.append(b.get(i))
      i += 1
   }
   out
}

fn _two(int value) str {
   value < 10 ? ("0" + to_str(value)) : to_str(value)
}

fn _subsets(list flags) list {
   def int n = flags.len
   def int total = 1 << n
   mut out = []
   mut mask = 0
   while mask < total {
      mut selected = []
      mut j = 0
      while j < n {
         if ((mask >> (n - 1 - j)) & 1) != 0 {
            selected = selected.append(to_str(flags.get(j, "")))
         }
         j += 1
      }
      out = out.append(selected)
      mask += 1
   }
   out
}

fn _source(str root, str filename, list flags, str shaders_dir) str {
   mut file_path = path.join(root, filename)
   if !fs.is_file(file_path) { file_path = path.join(shaders_dir, filename) }
   mut text = _read_text(file_path)
   if filename == "lit.frag.glsl" {
      text = str.str_replace(text, "#include \"display.glsl\"", _read_text(path.join(shaders_dir, "display.glsl")))
      for name in ["sunfilter.glsl", "portal.glsl"] {
         text = str.str_replace(text, "#include \"" + name + "\"", _read_text(path.join(shaders_dir, name)))
      }
      if _has(flags, "NY_SMALL_RASTER_SHADE") {
         for name in ["rasterhead.glsl", "rastertail.glsl"] {
            text = str.str_replace(text, "#include \"" + name + "\"", _read_text(path.join(shaders_dir, name)))
         }
      }
   }
   if _has(flags, "HIZ_DAG_DEPTH") {
      ;; Match mesh_tasks._ensure_dag_hiz_pipeline: append only the shared
      ;; visibility function section, with the original descriptor bindings.
      mut hz = path.join(root, "meshlet.hiz.task.glsl")
      if !fs.is_file(hz) { hz = path.join(shaders_dir, "meshlet.hiz.task.glsl") }
      def hz_text = _read_text(hz)
      def begin_marker = "// HIZ_VISIBILITY_BEGIN"
      def end_marker = "// HIZ_VISIBILITY_END"
      def begin_at = str.find(hz_text, begin_marker)
      assert(begin_at >= 0, "HIZ_VISIBILITY_BEGIN marker")
      def tail = str._substr(hz_text, begin_at + begin_marker.len, hz_text.len)
      def end_at = str.find(tail, end_marker)
      assert(end_at >= 0, "HIZ_VISIBILITY_END marker")
      text = text + "\n" + str._substr(tail, 0, end_at)
   }
   mut defines = ""
   mut d = 0
   while d < flags.len {
      def f = to_str(flags.get(d, ""))
      if d > 0 { defines = defines + "\n" }
      if f == "NY_VK_FOG_FAR" { defines = defines + FOG }
      else { defines = defines + "#define " + f + " 1" }
      d += 1
   }
   if defines.len > 0 {
      def nl = str.find(text, "\n")
      assert(nl >= 0, "shader has version line")
      def version = str._substr(text, 0, nl)
      def rest = str._substr(text, nl + 1, text.len)
      text = version + "\n" + defines + "\n" + rest
   }
   text
}

fn _variants() list {
   mut items = []
   items = items.append(["lit-vert", "lit.vert.glsl", "vert", []])
   items = items.append(["lit-instance", "lit.vert.glsl", "vert", ["NY_INSTANCE"]])
   def modes = [
      ["full", [], "frag"],
      ["fast", ["NY_LIT_FAST"], "frag"],
      ["fast-env", ["NY_LIT_FAST", "NY_FAST_ENV_ONLY"], "frag"],
      ["small-raster", ["NY_SMALL_RASTER_SHADE"], "comp"]
   ]
   for mode in modes {
      def name = to_str(mode.get(0, ""))
      def mode_flags = mode.get(1, [])
      def stage = to_str(mode.get(2, ""))
      def subsets = _subsets(MATERIAL_FLAGS)
      mut i = 0
      while i < subsets.len {
         def flags = _concat(mode_flags, subsets.get(i, []))
         items = items.append(["lit-" + name + "-" + _two(i), "lit.frag.glsl", stage, flags])
         i += 1
      }
   }
   for flavor in ["", ".dag", ".skin"] {
      for stage in ["task", "mesh"] {
         def name = "meshlet" + flavor + "." + stage
         items = items.append([name, name + ".glsl", stage, []])
      }
   }
   def hiz_subsets = _subsets(HIZ_FLAGS)
   mut i = 0
   while i < hiz_subsets.len {
      def flags = hiz_subsets.get(i, [])
      items = items.append(["hiz-task-" + _two(i), "meshlet.hiz.task.glsl", "task", flags])
      items = items.append(["hiz-dag-" + _two(i), "meshlet.dag.task.glsl", "task", _concat(["HIZ_DAG_DEPTH"], flags)])
      i += 1
   }
   i = 0
   while i < 2 {
      def flags = i == 0 ? [] : ["NY_VK_REVERSE_Z"]
      items = items.append(["hiz-reduce-" + _two(i), "hiz.reduce.comp.glsl", "comp", flags])
      i += 1
   }
   items
}

fn _run_ok(list cmd) str {
   def res = run_capture(cmd, [], nil, false)
   def out = to_str(res.get("stdout", ""))
   if !bool(res.get("ok", false)) {
      panic(str.join(cmd, " ") + "\n" + out)
   }
   out
}

fn _file_size(str file_path) int {
   def int fd = __open_raw(file_path, 0, 0)
   if fd < 0 { return 0 }
   mut int sys_lseek = 8
   #aarch64 { sys_lseek = 62 } #elif arm { sys_lseek = 19 } #endif
   def int size = __syscall(sys_lseek, fd, 0, 2, 0, 0, 0)
   sys.sys_close_quiet(fd)
   size
}

fn _is_word_byte(int c) bool {
   (c >= 48 && c <= 57) || (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95
}

fn _token_eq(str text, int start, int end, str word) bool {
   if end - start != word.len { return false }
   mut k = 0
   while k < word.len {
      if load8(text, start + k) != load8(word, k) { return false }
      k += 1
   }
   true
}

fn _instruction_counts(str funcs) list {
   mut int instructions = 0
   mut int loads = 0
   mut int stores = 0
   mut int access_chains = 0
   mut int inverse = 0
   mut int determinant = 0
   mut int length = 0
   mut int transpose = 0
   mut int query_levels = 0
   mut int i = 0
   def int n = funcs.len
   while i < n {
      def int c = load8(funcs, i)
      if _is_word_byte(c) {
         mut int j = i + 1
         while j < n && _is_word_byte(load8(funcs, j)) { j += 1 }
         if j - i >= 3 && c == 79 && load8(funcs, i + 1) == 112 {
            def int c2 = load8(funcs, i + 2)
            if c2 >= 65 && c2 <= 90 { instructions += 1 }
         }
         if _token_eq(funcs, i, j, "OpLoad") { loads += 1 }
         if _token_eq(funcs, i, j, "OpStore") { stores += 1 }
         if _token_eq(funcs, i, j, "OpAccessChain") { access_chains += 1 }
         if _token_eq(funcs, i, j, "MatrixInverse") { inverse += 1 }
         if _token_eq(funcs, i, j, "Determinant") { determinant += 1 }
         if _token_eq(funcs, i, j, "Length") { length += 1 }
         if _token_eq(funcs, i, j, "OpTranspose") { transpose += 1 }
         if _token_eq(funcs, i, j, "OpImageQueryLevels") { query_levels += 1 }
         i = j
      } else {
         i += 1
      }
   }
   [instructions, loads, stores, access_chains, inverse, determinant, length, transpose, query_levels]
}

fn _abi_key(str member, str name, str member_index, str decoration, str rest) str {
   member + "\t" + name + "\t" + member_index + "\t" + decoration + "\t" + rest
}

fn _deco_allowed(str deco) bool {
   deco == "Offset" || deco == "ArrayStride" || deco == "MatrixStride" ||
   deco == "ColMajor" || deco == "RowMajor" || deco == "Location" ||
   deco == "Binding" || deco == "DescriptorSet" || deco == "Block" ||
   deco == "BufferBlock" || deco == "Flat"
}

fn _rest_join(list words, int start) str {
   mut out = ""
   mut i = start
   while i < words.len {
      if i > start { out = out + " " }
      out = out + to_str(words.get(i, ""))
      i += 1
   }
   out
}

fn _reflect(str assembly) list {
   mut names = dict(64)
   def lines = str.split(assembly, "\n")
   for line in lines {
      def words = str.split_words(line)
      if words.len >= 3 && to_str(words.get(0, "")) == "OpName" {
         def id = to_str(words.get(1, ""))
         def q1 = str.find(line, "\"")
         if q1 >= 0 {
            def q2 = str.find_from(line, "\"", q1 + 1)
            if q2 > q1 { names[id] = str._substr(line, q1 + 1, q2) }
         }
      }
   }
   mut result = []
   for line in lines {
      def words = str.split_words(line)
      if words.len < 3 { continue }
      def first = to_str(words.get(0, ""))
      if first == "OpDecorate" {
         def target = to_str(words.get(1, ""))
         def deco = to_str(words.get(2, ""))
         if _deco_allowed(deco) {
            def name = str.startswith(target, "%") && names.contains(target) ? to_str(names.get(target, target)) : target
            if deco == "ArrayStride" { name = "" }
            def rest = _rest_join(words, 3)
            result = result.append(_abi_key("", name, "", deco, rest))
         }
      } elif first == "OpMemberDecorate" && words.len >= 4 {
         def target = to_str(words.get(1, ""))
         def member_index = to_str(words.get(2, ""))
         def deco = to_str(words.get(3, ""))
         if _deco_allowed(deco) {
            def name = str.startswith(target, "%") && names.contains(target) ? to_str(names.get(target, target)) : target
            if deco == "ArrayStride" { name = "" }
            def rest = _rest_join(words, 4)
            result = result.append(_abi_key("Member", name, member_index, deco, rest))
         }
      }
   }
   result
}

fn _compile_one(str root, str out_dir, list item, str opt, str shaders_dir) list {
   def name = to_str(item.get(0, ""))
   def filename = to_str(item.get(1, ""))
   def stage = to_str(item.get(2, ""))
   def flags = item.get(3, [])
   def tag = name + "-" + str._substr(opt, 1, opt.len)
   def src = path.join(out_dir, tag + "." + stage)
   def spv = path.join(out_dir, tag + ".spv")
   _write_text(src, _source(root, filename, flags, shaders_dir))
   def target = stage == "mesh" || stage == "task" ? "vulkan1.2" : "vulkan1.0"
   _run_ok([
         "glslc", opt, "--target-env=" + target, "-fshader-stage=" + stage,
         "-I" + shaders_dir, src, "-o", spv
      ])
   _run_ok(["spirv-val", "--target-env", target, spv])
   def disasm = _run_ok(["spirv-dis", spv])
   _write_text(path.join(out_dir, tag + ".spvasm"), disasm)
   def func_at = str.find(disasm, "OpFunction ")
   assert(func_at >= 0, "SPIR-V has OpFunction")
   def funcs = str._substr(disasm, func_at, disasm.len)
   mut stats = dict(16)
   stats["name"] = name
   stats["opt"] = opt
   stats["bytes"] = _file_size(spv)
   def counts = _instruction_counts(funcs)
   stats["instructions"] = int(counts.get(0, 0))
   stats["loads"] = int(counts.get(1, 0))
   stats["stores"] = int(counts.get(2, 0))
   stats["access_chains"] = int(counts.get(3, 0))
   stats["inverse"] = int(counts.get(4, 0))
   stats["determinant"] = int(counts.get(5, 0))
   stats["length"] = int(counts.get(6, 0))
   stats["transpose"] = int(counts.get(7, 0))
   stats["query_levels"] = int(counts.get(8, 0))
   stats["flags"] = str.join(flags, " ")
   [stats, _reflect(disasm)]
}

fn _parse_interface(str assembly) dict {
   mut ops = dict(64)
   mut args_map = dict(64)
   mut order = []
   mut flat = dict(8)
   mut locs = []
   def lines = str.split(assembly, "\n")
   for line in lines {
      def eq = str.find(line, "=")
      if eq >= 0 {
         def left = str.strip(str._substr(line, 0, eq))
         if str.startswith(left, "%") {
            def right = str.strip(str._substr(line, eq + 1, line.len))
            if str.startswith(right, "Op") {
               def words = str.split_words(right)
               if words.len > 0 {
                  def full_op = to_str(words.get(0, ""))
                  def op = str._substr(full_op, 2, full_op.len)
                  mut argl = []
                  mut wi = 1
                  while wi < words.len {
                     argl = argl.append(to_str(words.get(wi, "")))
                     wi += 1
                  }
                  ops[left] = op
                  args_map[left] = argl
                  order = order.append(left)
               }
            }
         }
      }
      def words = str.split_words(line)
      if words.len >= 3 && to_str(words.get(0, "")) == "OpDecorate" {
         def target = to_str(words.get(1, ""))
         def deco = to_str(words.get(2, ""))
         if deco == "Flat" { flat[target] = true }
         if deco == "Location" && words.len >= 4 {
            locs = locs.append([target, str.atoi(to_str(words.get(3, "")))])
         }
      }
   }
   mut out = dict(8)
   out["ops"] = ops
   out["args"] = args_map
   out["order"] = order
   out["flat"] = flat
   out["locs"] = locs
   out
}

fn _type_of(dict parsed, str type_id) list {
   def ops = parsed.get("ops", dict(0))
   def args_map = parsed.get("args", dict(0))
   def op = to_str(ops.get(type_id, ""))
   def args = args_map.get(type_id, [])
   if op == "TypePointer" {
      return _type_of(parsed, to_str(args.get(1, "")))
   }
   if op == "TypeInt" || op == "TypeFloat" {
      mut out = [op]
      mut i = 0
      while i < args.len {
         out = out.append(to_str(args.get(i, "")))
         i += 1
      }
      return out
   }
   if op == "TypeVector" {
      return ["TypeVector", _type_of(parsed, to_str(args.get(0, ""))), str.atoi(to_str(args.get(1, "0")))]
   }
   if op == "TypeArray" {
      def elem = _type_of(parsed, to_str(args.get(0, "")))
      def len_id = to_str(args.get(1, ""))
      def const_args = args_map.get(len_id, [])
      def last = const_args.len > 0 ? to_str(const_args.get(const_args.len - 1, "0")) : "0"
      return ["TypeArray", elem, str.atoi(last)]
   }
   panic("Unknown interface type " + type_id + " " + op)
   []
}

fn _type_key(any typ) str {
   if is_str(typ) { return to_str(typ) }
   if is_int(typ) { return to_str(typ) }
   if is_list(typ) {
      mut out = "("
      mut i = 0
      while i < typ.len {
         if i > 0 { out = out + "," }
         out = out + _type_key(typ.get(i))
         i += 1
      }
      return out + ")"
   }
   to_str(typ)
}

fn _interface_types(dict parsed, str storage, bool mesh) any {
   def ops = parsed.get("ops", dict(0))
   def args_map = parsed.get("args", dict(0))
   def flat = parsed.get("flat", dict(0))
   def locs = parsed.get("locs", [])
   def order = parsed.get("order", [])
   mut result = dict(16)
   mut i = 0
   while i < locs.len {
      def pair = locs.get(i, [])
      def var_id = to_str(pair.get(0, ""))
      def loc = int(pair.get(1, 0))
      def op = to_str(ops.get(var_id, ""))
      def args = args_map.get(var_id, [])
      if op == "Variable" && args.len >= 2 && to_str(args.get(1, "")) == storage {
         mut typ = _type_of(parsed, to_str(args.get(0, "")))
         if mesh {
            assert(typ.len >= 3 && to_str(typ.get(0, "")) == "TypeArray" && int(typ.get(2, 0)) == 256, "mesh output array 256")
            typ = typ.get(1)
         }
         result[to_str(loc)] = _type_key(typ) + "|flat=" + (flat.contains(var_id) ? "1" : "0")
      }
      i += 1
   }
   if storage == "TaskPayloadWorkgroupEXT" {
      mut payload = []
      mut k = 0
      while k < order.len {
         def id = to_str(order.get(k, ""))
         def op = to_str(ops.get(id, ""))
         def args = args_map.get(id, [])
         if op == "Variable" && args.len >= 2 && to_str(args.get(1, "")) == storage {
            payload = payload.append(_type_key(_type_of(parsed, to_str(args.get(0, "")))))
         }
         k += 1
      }
      assert(payload.len == 1, "single TaskPayloadWorkgroupEXT variable")
      return to_str(payload.get(0, ""))
   }
   result
}

fn _dict_equal(any a, any b) bool {
   if !is_dict(a) || !is_dict(b) { return false }
   def ak = a.keys()
   def bk = b.keys()
   if ak.len != bk.len { return false }
   mut i = 0
   while i < ak.len {
      def key = ak.get(i)
      if !b.contains(key) { return false }
      if to_str(a.get(key, "")) != to_str(b.get(key, "")) { return false }
      i += 1
   }
   true
}

fn _access_chain_ids(str assembly) list {
   mut ids = []
   def lines = str.split(assembly, "\n")
   for line in lines {
      def words = str.split_words(line)
      if words.len >= 6 && str.startswith(to_str(words.get(0, "")), "%") &&
      to_str(words.get(1, "")) == "=" && to_str(words.get(2, "")) == "OpAccessChain" &&
      to_str(words.get(4, "")) == "%vPartIdx" {
         ids = ids.append(to_str(words.get(0, "")))
      }
   }
   ids
}

fn _has_op_store(str assembly, str result_id, str value_id) bool {
   def lines = str.split(assembly, "\n")
   for line in lines {
      def words = str.split_words(line)
      if words.len >= 3 && to_str(words.get(0, "")) == "OpStore" &&
      to_str(words.get(1, "")) == result_id {
         def target = to_str(words.get(2, ""))
         if target == value_id { return true }
         if str.startswith(target, value_id) && target.len > value_id.len {
            if !_is_word_byte(load8(target, value_id.len)) { return true }
         }
      }
   }
   false
}

fn _interface_checks(str out_dir, list items, str shaders_dir) {
   ;; Check actual compiled SPIR-V, including signed flat location 7.
   mut names = dict(64)
   mut meshes = []
   mut fragments = []
   mut tasks = []
   mut i = 0
   while i < items.len {
      def item = items.get(i, [])
      def name = to_str(item.get(0, ""))
      def stage = to_str(item.get(2, ""))
      names[name] = stage
      if stage == "mesh" { meshes = meshes.append(name) }
      if stage == "frag" { fragments = fragments.append(name) }
      if stage == "task" { tasks = tasks.append(name) }
      i += 1
   }
   def part_key = _type_key(["TypeInt", "32", "1"]) + "|flat=1"
   def payload_key = _type_key(["TypeArray", ["TypeInt", "32", "0"], 32])
   mut fragment_inputs = dict(16)
   for frag in fragments {
      def parsed = _parse_interface(_read_text(path.join(out_dir, to_str(frag) + "-O0.spvasm")))
      fragment_inputs[frag] = _interface_types(parsed, "Input", false)
   }
   for mesh_name in meshes {
      def assembly = _read_text(path.join(out_dir, to_str(mesh_name) + "-O0.spvasm"))
      def parsed = _parse_interface(assembly)
      def outputs = _interface_types(parsed, "Output", true)
      assert(is_dict(outputs) && to_str(outputs.get("7", "")) == part_key, "mesh output location 7")
      assert(to_str(_interface_types(parsed, "TaskPayloadWorkgroupEXT", false)) == payload_key, "mesh task payload")
      ;; Prove the compiled output assignment uses signed integer zero.
      def access = _access_chain_ids(assembly)
      assert(access.len == 1, "single vPartIdx access chain")
      assert(_has_op_store(assembly, to_str(access.get(0, "")), "%int_0"), "vPartIdx stores signed zero")
      for frag in fragments {
         def inputs = fragment_inputs.get(frag, dict(0))
         assert(to_str(inputs.get("7", "")) == part_key, "fragment input location 7")
         assert(_dict_equal(inputs, outputs), "fragment/mesh interface match")
      }
   }
   for task_name in tasks {
      def parsed = _parse_interface(_read_text(path.join(out_dir, to_str(task_name) + "-O0.spvasm")))
      assert(to_str(_interface_types(parsed, "TaskPayloadWorkgroupEXT", false)) == payload_key, "task payload interface")
   }
   print("MESH-INTERFACE-OK " + to_str(meshes.len) + " meshes x " + to_str(fragments.len) + " fragments; " + to_str(tasks.len) + " task payloads")
   for mesh_name in meshes {
      for mode in ["full", "fast", "fast-env"] {
         def frag = "lit-" + mode + "-00"
         if !_has(fragments, frag) { continue }
         def tag = to_str(mesh_name) + "-" + mode + ".link"
         def log = _run_ok([
               "glslangValidator", "--target-env", "vulkan1.2", "-l", "-I" + shaders_dir,
               path.join(out_dir, to_str(mesh_name) + "-O0.mesh"),
               path.join(out_dir, frag + "-O0.frag"),
               "-o", path.join(out_dir, tag + ".spv")
            ])
         _write_text(path.join(out_dir, tag + ".log"), log)
      }
   }
   print("MESH-FRAGMENT-SOURCE-LINK-OK")
}

fn _to_set(list keys) dict {
   mut out = dict(keys.len * 2 + 4)
   mut i = 0
   while i < keys.len {
      out[to_str(keys.get(i, ""))] = true
      i += 1
   }
   out
}

fn _without_keys(dict source, list drop_keys) dict {
   mut out = dict(source.keys().len * 2 + 4)
   for key in source.keys() {
      if !_has(drop_keys, to_str(key)) { out[key] = true }
   }
   out
}

fn _sets_equal(dict a, dict b) bool {
   if a.keys().len != b.keys().len { return false }
   for key in a.keys() {
      if !b.contains(key) { return false }
   }
   true
}

fn _csv_field(any value) str {
   def text = to_str(value)
   if str.str_contains(text, ",") || str.str_contains(text, "\"") || str.str_contains(text, "\n") {
      return "\"" + str.str_replace(text, "\"", "\"\"") + "\""
   }
   text
}

fn _csv_stats_row(dict stats, str prefix) str {
   mut out = prefix.len > 0 ? _csv_field(prefix) : ""
   mut i = 0
   while i < FIELDS.len {
      if out.len > 0 { out = out + "," }
      out = out + _csv_field(stats.get(to_str(FIELDS.get(i, "")), ""))
      i += 1
   }
   out + "\r\n"
}

mut ptr _f32_scratch = 0

fn _f32(f64 v) f64 {
   if !_f32_scratch { _f32_scratch = zalloc(4) }
   store32_f32(_f32_scratch, v, 0)
   load32_f32(_f32_scratch, 0)
}

fn _fabs64(f64 x) f64 {
   x < 0.0 ? -x : x
}

fn _corner_mask(list clip) int {
   def f64 x = float(clip.get(0, 0.0))
   def f64 y = float(clip.get(1, 0.0))
   def f64 z = float(clip.get(2, 0.0))
   def f64 w = float(clip.get(3, 0.0))
   def f64 total = _f32(_f32(_f32(_fabs64(x) + _fabs64(y)) + _fabs64(z)) + _fabs64(w))
   def f64 e = _f32(_f32(0.00001) * _f32(total + 1.0))
   def f64 lo = _f32(-w - e)
   def f64 hi = _f32(w + e)
   mut int mask = 0
   if x < lo { mask = mask | 1 }
   if x > hi { mask = mask | 2 }
   if y < lo { mask = mask | 4 }
   if y > hi { mask = mask | 8 }
   if z < -e { mask = mask | 16 }
   if z > _f32(w + e) { mask = mask | 32 }
   mask
}

fn _full_scan(list masks) list {
   mut int rejected = 63
   for m in masks { rejected = rejected & int(m) }
   [rejected == 0, masks.len]
}

fn _early_scan(list masks) list {
   mut int rejected = 63
   mut int n = 1
   while n <= masks.len {
      rejected = rejected & int(masks.get(n - 1, 0))
      if rejected == 0 { return [true, n] }
      n += 1
   }
   [rejected == 0, masks.len]
}

mut ptr _mt_buf = 0
mut int _mt_idx = 624

fn _mt_store(int index, int value) {
   store64(_mt_buf, value & 0xffffffff, index * 8)
}

fn _mt_load(int index) int {
   load64(_mt_buf, index * 8) & 0xffffffff
}

fn _mt_seed(int seed) {
   if !_mt_buf { _mt_buf = zalloc(624 * 8) }
   def int mask32 = 0xffffffff
   def int key = seed & mask32
   _mt_store(0, 19650218)
   mut int i = 1
   while i < 624 {
      def int prev = _mt_load(i - 1)
      def int x = prev ^ (prev >> 30)
      _mt_store(i, (1812433253 * x + i) & mask32)
      i += 1
   }
   i = 1
   mut int j = 0
   mut int k = 0
   while k < 624 {
      def int prev = _mt_load(i - 1)
      def int x = prev ^ (prev >> 30)
      def int mixed = _mt_load(i) ^ ((x * 1664525) & mask32)
      _mt_store(i, (mixed + key + j) & mask32)
      i += 1
      j += 1
      if i >= 624 {
         _mt_store(0, _mt_load(623))
         i = 1
      }
      if j >= 1 { j = 0 }
      k += 1
   }
   k = 0
   while k < 623 {
      def int prev = _mt_load(i - 1)
      def int x = prev ^ (prev >> 30)
      def int mixed = _mt_load(i) ^ ((x * 1566083941) & mask32)
      _mt_store(i, (mixed - i) & mask32)
      i += 1
      if i >= 624 {
         _mt_store(0, _mt_load(623))
         i = 1
      }
      k += 1
   }
   _mt_store(0, 0x80000000)
   _mt_idx = 624
}

fn _mt_gen() int {
   if _mt_idx >= 624 {
      def int mask32 = 0xffffffff
      mut kk = 0
      while kk < 624 {
         def int y = (_mt_load(kk) & 0x80000000) | (_mt_load((kk + 1) % 624) & 0x7fffffff)
         def int mag = (y & 1) != 0 ? 0x9908b0df : 0
         _mt_store(kk, (_mt_load((kk + 397) % 624) ^ (y >> 1) ^ mag) & mask32)
         kk += 1
      }
      _mt_idx = 0
   }
   mut int y = _mt_load(_mt_idx)
   _mt_idx += 1
   y = (y ^ (y >> 11)) & 0xffffffff
   y = (y ^ ((y << 7) & 0x9d2c5680)) & 0xffffffff
   y = (y ^ ((y << 15) & 0xefc60000)) & 0xffffffff
   y = (y ^ (y >> 18)) & 0xffffffff
   y
}

fn _random_unit() f64 {
   def int a = _mt_gen()
   def int b = _mt_gen()
   (float(a >> 5) * 67108864.0 + float(b >> 6)) * (1.0 / 9007199254740992.0)
}

fn _uniform(f64 lo, f64 hi) f64 {
   lo + (hi - lo) * _random_unit()
}

fn _visibility_oracle() {
   ;; Exhaustive 6-plane AND-state transition: no continuation can restore
   ;; a plane bit, including NaN comparisons which contribute zero bits.
   mut a = 0
   while a < 64 {
      mut b = 0
      while b < 64 {
         assert(((a & b) | a) == a, "frustum AND monotonicity")
         assert(bool(_full_scan([a, b]).get(0, false)) == bool(_early_scan([a, b]).get(0, false)), "frustum early/full agree")
         b += 1
      }
      a += 1
   }
   _mt_seed(415)
   mut int count = 0
   mut int old = 0
   mut int new = 0
   mut int iter = 0
   while iter < 100000 {
      def center = [_uniform(-1.5, 1.5), _uniform(-1.5, 1.5), _uniform(-0.25, 1.25)]
      def radius = [_uniform(0.001, 0.6), _uniform(0.001, 0.6), _uniform(0.001, 0.6)]
      ;; Float32 homogeneous AABB corners, including bounds spanning planes.
      mut clips = []
      mut corner = 0
      while corner < 8 {
         mut clip = []
         mut axis = 0
         while axis < 3 {
            def f64 c = float(center.get(axis, 0.0))
            def f64 r = float(radius.get(axis, 0.0))
            def f64 sign = (corner & (1 << axis)) != 0 ? 1.0 : -1.0
            clip = clip.append(_f32(c + r * sign))
            axis += 1
         }
         clips = clips.append(clip)
         corner += 1
      }
      mut masks = []
      for clip in clips {
         masks = masks.append(_corner_mask(_concat(clip, [1.0])))
      }
      def full = _full_scan(masks)
      def early = _early_scan(masks)
      assert(bool(full.get(0, false)) == bool(early.get(0, false)), "visibility oracle full/early")
      count += 1
      old += int(full.get(1, 0))
      new += int(early.get(1, 0))
      iter += 1
   }
   def nan_value = str.atof("nan")
   def inf_value = str.atof("inf")
   def special = [
      [nan_value, 0.0, 0.0, 1.0],
      [0.0, nan_value, 0.0, 1.0],
      [0.0, 0.0, inf_value, 1.0]
   ]
   for clip in special {
      def mask = _corner_mask(clip)
      def eight = [mask, mask, mask, mask, mask, mask, mask, mask]
      assert(bool(_full_scan(eight).get(0, false)) == bool(_early_scan(eight).get(0, false)), "NaN visibility agreement")
   }
   print("FRUSTUM-EXACT " + to_str(count) + " float32 AABBs; corners " + to_str(old) + " -> " + to_str(new))
   ;; Exhaust all acceptability/termination sequences through and beyond
   ;; the eight-parent cap, and check visibility side effects are identical.
   mut int cases = 0
   mut int old_calls = 0
   mut int new_calls = 0
   mut int n = 0
   while n <= 10 {
      def int total = 1 << n
      mut int mask = 0
      while mask < total {
         mut int gi = 0
         while gi < 2 {
            def bool group = gi == 1
            mut int vi = 0
            while vi < 2 {
               def bool visible = vi == 1
               mut bool selected = group
               def int lim = n < 8 ? n : 8
               mut int idx = 0
               while idx < lim {
                  def int bit = (mask >> (n - 1 - idx)) & 1
                  if bit != 0 { selected = false }
                  idx += 1
               }
               def bool old_visible = selected && n <= 8
               def bool old_result = old_visible && visible
               def bool any_parent = false
               idx = 0
               while idx < lim {
                  if ((mask >> (n - 1 - idx)) & 1) != 0 { any_parent = true }
                  idx += 1
               }
               def bool new_visible = group && !any_parent && n <= 8
               def bool new_result = new_visible && visible
               assert(old_result == new_result && old_visible == new_visible, "DAG visibility equivalence")
               cases += 1
               old_calls += 1 + lim
               new_calls += 1
               if group {
                  idx = 0
                  while idx < lim {
                     new_calls += 1
                     if ((mask >> (n - 1 - idx)) & 1) != 0 { break }
                     idx += 1
                  }
               }
               vi += 1
            }
            gi += 1
         }
         mask += 1
      }
      n += 1
   }
   print("DAG-EXACT " + to_str(cases) + " acceptability chains; tests " + to_str(old_calls) + " -> " + to_str(new_calls) + "; visibility calls identical")
}

fn _list_eq_str(list a, list b) bool {
   if a.len != b.len { return false }
   mut i = 0
   while i < a.len {
      if to_str(a.get(i, "")) != to_str(b.get(i, "")) { return false }
      i += 1
   }
   true
}

fn _match_suffix_lines(str text, str prefix) list {
   mut out = []
   def lines = str.split(text, "\n")
   for line in lines {
      def at = str.find(line, prefix)
      if at >= 0 { out = out.append(str._substr(line, at, line.len)) }
   }
   out
}

fn _pc_fields(str text, bool new_style) list {
   mut out = []
   mut pos = 0
   while true {
      def at = str.find_from(text, "pc.", pos)
      if at < 0 { break }
      mut int j = at + 3
      while j < text.len && _is_word_byte(load8(text, j)) { j += 1 }
      def field = str._substr(text, at + 3, j)
      if field.len == 0 {
         pos = at + 3
         continue
      }
      while j < text.len && (load8(text, j) == 32 || load8(text, j) == 9) { j += 1 }
      if j >= text.len || load8(text, j) != 61 {
         pos = at + 3
         continue
      }
      j += 1
      while j < text.len && (load8(text, j) == 32 || load8(text, j) == 9) { j += 1 }
      mut prefix = ""
      if j + 4 <= text.len && str._substr(text, j, j + 4) == "int(" {
         prefix = "int("
         j += 4
      }
      def marker = new_style ? "parts[vPartIdx].m[" : "pd.m["
      if j + marker.len <= text.len && str._substr(text, j, j + marker.len) == marker {
         j += marker.len
         def int digits_at = j
         while j < text.len && load8(text, j) >= 48 && load8(text, j) <= 57 { j += 1 }
         if j > digits_at && j < text.len && load8(text, j) == 93 {
            def index = str._substr(text, digits_at, j)
            out = out.append(field + "|" + prefix + "|" + index)
            pos = j + 1
            continue
         }
      }
      pos = at + 3
   }
   out
}

fn _source_contract(str baseline_dir, str shaders_dir) {
   ;; Verify unchanged arithmetic/ABI and exact input-word mapping.
   def old_v = _read_text(path.join(baseline_dir, "lit.vert.glsl"))
   def new_v = _read_text(path.join(shaders_dir, "lit.vert.glsl"))
   for pattern in ["struct PCD {", "struct PartData {", "layout("] {
      assert(_list_eq_str(_match_suffix_lines(old_v, pattern), _match_suffix_lines(new_v, pattern)), "vertex ABI declaration pattern")
   }
   def old_wp_at = str.find(old_v, "  vec4 wp = model")
   def new_wp_at = str.find(new_v, "  vec4 wp = model")
   assert(old_wp_at >= 0 && new_wp_at >= 0, "vertex wp anchor")
   mut old_tail = str._substr(old_v, old_wp_at, old_v.len)
   old_tail = str.str_replace(old_tail, "pc.vp", "pcg.vp")
   old_tail = str.str_replace(old_tail, "pc.baseTexIndex", "baseTexIndex")
   def new_tail = str._substr(new_v, new_wp_at, new_v.len)
   assert(new_tail == old_tail, "vertex arithmetic unchanged")
   assert(str.str_contains(new_v, "model = pcg.model * parts[vPartIdx].model"), "part model compose")
   assert(str.str_contains(new_v, "baseTexIndex = parts[vPartIdx].m[13]"), "part material word 13")
   assert(str.str_contains(new_v, "(pcg.isMask & 2) != 0"), "model identity hint")
   assert(str.str_contains(new_v, "vPartIdx = int(gl_InstanceIndex)"), "part index source")
   assert(str.str_contains(new_v, "mat4 model = mat4(instanceCol0, instanceCol1, instanceCol2, instanceCol3)"), "instance matrix compose")
   def old_f = _read_text(path.join(baseline_dir, "lit.frag.glsl"))
   def new_f = _read_text(path.join(shaders_dir, "lit.frag.glsl"))
   def old_fields = _pc_fields(old_f, false)
   def new_fields = _pc_fields(new_f, true)
   assert(_list_eq_str(old_fields, new_fields) && old_fields.len == 26, "fragment material words exact")
   for pattern in ["struct PCD {", "struct PartData {", "layout("] {
      assert(_list_eq_str(_match_suffix_lines(old_f, pattern), _match_suffix_lines(new_f, pattern)), "fragment ABI declaration pattern")
   }
   print("VERTEX-ARITHMETIC-UNCHANGED; FRAGMENT-MATERIAL-WORDS-EXACT (" + to_str(old_fields.len) + "); ABI declarations unchanged")
}

fn _write_variants_csv(str out_dir, list results) {
   mut text = str.join(FIELDS, ",") + "\r\n"
   for result in results {
      def stats = result.get(0, dict(0))
      text = text + _csv_stats_row(stats, "")
   }
   _write_text(path.join(out_dir, "variants.csv"), text)
}

fn main() int {
   def root = _root_dir()
   def shaders_dir = path.join(root, "etc/assets/shaders")
   def out_arg = cli.value("--out", "")
   if out_arg.len == 0 {
      print("shader_invariant_cpu: --out is required")
      return 2
   }
   def out_dir = _abs_path(out_arg, root)
   _mkdir_p(out_dir)
   def baseline_arg = cli.value("--baseline", "")
   def baseline_dir = baseline_arg.len == 0 ? "" : _abs_path(baseline_arg, root)
   def interfaces_only = cli.flag("--interfaces-only")
   def _jobs = cli.int_value("--jobs", 1)
   if !interfaces_only { _visibility_oracle() }
   if baseline_dir.len > 0 && !interfaces_only { _source_contract(baseline_dir, shaders_dir) }
   mut items = _variants()
   if interfaces_only {
      mut filtered = []
      for item in items {
         def stage = to_str(item.get(2, ""))
         def name = to_str(item.get(0, ""))
         if stage == "mesh" || stage == "task" || name == "lit-full-00" || name == "lit-fast-00" || name == "lit-fast-env-00" {
            filtered = filtered.append(item)
         }
      }
      items = filtered
   }
   print("Compiling " + to_str(items.len) + " production variants")
   mut results = []
   mut i = 0
   while i < items.len {
      results = results.append(_compile_one(shaders_dir, out_dir, items.get(i, []), "-O0", shaders_dir))
      i += 1
   }
   _write_variants_csv(out_dir, results)
   _interface_checks(out_dir, items, shaders_dir)
   if baseline_dir.len > 0 {
      def before = path.join(out_dir, "before")
      _mkdir_p(before)
      def selected = [
         "lit-vert", "lit-instance", "lit-full-00", "lit-fast-00",
         "lit-fast-env-00", "lit-small-raster-00", "lit-full-31",
         "meshlet.task", "meshlet.dag.task", "meshlet.skin.task",
         "meshlet.mesh", "meshlet.dag.mesh", "meshlet.skin.mesh",
         "hiz-dag-00", "hiz-dag-15"
      ]
      mut comparison_text = "version," + str.join(FIELDS, ",") + "\r\n"
      i = 0
      while i < items.len {
         def item = items.get(i, [])
         def name = to_str(item.get(0, ""))
         if _has(selected, name) {
            def old_result = _compile_one(baseline_dir, before, item, "-O0", shaders_dir)
            def old_stats = old_result.get(0, dict(0))
            def old_abi = old_result.get(1, [])
            def after_result = results.get(i, [])
            def after_stats = after_result.get(0, dict(0))
            def after_abi = after_result.get(1, [])
            def old_set = _to_set(old_abi)
            def after_set = _to_set(after_abi)
            mut allowed = []
            if to_str(item.get(2, "")) == "mesh" {
               allowed = [
                  _abi_key("", "vPartIdx", "", "Location", "7"),
                  _abi_key("", "vPartIdx", "", "Flat", "")
               ]
            }
            def after_without = _without_keys(after_set, allowed)
            assert(_sets_equal(old_set, after_without), "ABI set unchanged: " + name)
            mut before_row = dict(16)
            before_row["version"] = "before"
            for field in FIELDS { before_row[to_str(field)] = old_stats.get(to_str(field), "") }
            comparison_text = comparison_text + _csv_stats_row(before_row, "before")
            mut after_row = dict(16)
            after_row["version"] = "after"
            for field in FIELDS { after_row[to_str(field)] = after_stats.get(to_str(field), "") }
            comparison_text = comparison_text + _csv_stats_row(after_row, "after")
            for entry in [["before", baseline_dir, before], ["after", shaders_dir, out_dir]] {
               def label = to_str(entry.get(0, ""))
               def opt_root = to_str(entry.get(1, ""))
               def opt_dir = to_str(entry.get(2, ""))
               def opt_result = _compile_one(opt_root, opt_dir, item, "-O", shaders_dir)
               def opt_stats = opt_result.get(0, dict(0))
               mut row = dict(16)
               row["version"] = label
               for field in FIELDS { row[to_str(field)] = opt_stats.get(to_str(field), "") }
               comparison_text = comparison_text + _csv_stats_row(row, label)
            }
            print(name + " SPIR-V bytes " + to_str(old_stats.get("bytes", 0)) + " -> " + to_str(after_stats.get("bytes", 0)) + " instructions " + to_str(old_stats.get("instructions", 0)) + " -> " + to_str(after_stats.get("instructions", 0)))
         }
         i += 1
      }
      _write_text(path.join(out_dir, "comparison.csv"), comparison_text)
   }
   print("SHADER-INVARIANTS-CPU-OK variants=" + to_str(items.len))
   0
}

exit(main())
