;; Pure fixture routing and cache-key logic. Source and dependency I/O stay native.
module core.comp.tools.fixtures(domain, route, signature)
use core
use core.str (startswith, str_contains, hex_val, str_replace, find, _substr)

fn domain(str value) int {
   "Classify the explicit suite, or the family when no suite was given."
   if value == "benchmark" || startswith(value,"benchmark/") { return 1 }
   if value == "runtime" || startswith(value,"runtime/") { return 2 }
   if value == "interop" || startswith(value,"interop/") || startswith(value,"compiler/interop/") { return 4 }
   if value == "error" || startswith(value,"compiler-errors/") || startswith(value,"verification/errors/") { return 5 }
   if value == "probe" || startswith(value,"probe/") || startswith(value,"probe-") ||
      startswith(value,"verification/probes/") { return 6 }
   if value == "repl" || startswith(value,"repl/") || str_contains(value,"/repl") { return 7 }
   if value == "stdlib" { return 8 }
   if value == "native" || startswith(value,"native-") || value == "runtime-native" ||
      value == "runtime-sanitize" || startswith(value,"compiler/") ||
      startswith(value,"verification/oracle/") { return 3 }
   0
}

fn route(list fixture) int {
   "Resolve suite priority for named shapes, materialized paths and legacy files."
   def path = fixture[0]
   def shape = fixture[1] == "1"
   def family = fixture[3]
   def kind = domain(fixture[2])
   def auto_route = kind == 0
   def normalized = str_replace(path,"\\","/")
   def marker = "etc/labs/tests/"
   def pos = find(normalized,marker)
   def local = pos < 0 ? "" : _substr(normalized,pos+marker.len,normalized.len)
   def language = startswith(local,"lang/")
   def interop = startswith(local,"lang/interop/")
   if kind == 7 || (auto_route && shape && domain(family) == 7) { return 7 }
   if kind == 1 || startswith(local,"bench/") { return 1 }
   if kind == 5 || startswith(local,"lang/errors/") { return 5 }
   if kind == 2 || str_contains(path,".test.ny:") || (language && !interop) { return 2 }
   if kind == 4 || interop { return 4 }
   def probe = kind == 6 || (auto_route && (
      (shape && (startswith(family,"probe-") || startswith(family,"probe/"))) ||
      startswith(path,"probe/") || startswith(path,"probes/") || startswith(local,"code/probes/") ||
      str_contains(path,"/probe/") || str_contains(path,"/probes/")))
   if probe { return 6 }
   if kind == 3 { return 3 }
   if startswith(local,"code/") || language {
      if auto_route && (!shape || fixture[4] == "native" || fixture[5] == "native" ||
         fixture[5] == "aot" || startswith(family,"native") ||
         startswith(family,"runtime-native") || family == "runtime-sanitize") { return 3 }
      return 2
   }
   8
}

fn signature(str bytes) list {
   "Fold host-order path, toolchain and library fingerprints plus execution mode."
   ;; Split FNV-1a into two unsigned halves so no signed shift or overflow
   ;; depends on the worker backend. The runner uses a historical offset.
   if bytes.len != 78 && bytes.len != 90 { return [] }
   mut int lo = 0x739d0383
   mut int hi = 0x14650fb0
   mut i = 0
   while i < bytes.len {
      def a = hex_val(load8(bytes,i))
      def b = hex_val(load8(bytes,i+1))
      if a < 0 || a > 15 || b < 0 || b > 15 { return [] }
      def int x = lo ^ (16*a+b)
      def int product = x*435
      hi = (hi*435 + (x << 8) + (product >> 32)) & 0xffffffff
      lo = product & 0xffffffff
      i += 2
   }
   [hi >> 16,hi & 65535,lo >> 16,lo & 65535]
}
