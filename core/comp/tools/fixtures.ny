;; Pure fixture routing and cache-key logic. Source and dependency I/O stay native.
module core.comp.tools.fixtures(domain, route, signature, resources, archive_offsets, cache_row, host_services, debugger, elf_sections)
use core
use core.str as str
use core.str (atoi, startswith, str_contains, hex_val, str_replace, find, _substr)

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

fn resources(str path) int {
   "Return the heavy slot count plus bit 2 for exclusive host access."
   mut weight = 0
   for marker in ["/ui/","/ui-","render-","window-","gltf","fonts","vterm","sound-"] {
      if str_contains(path,marker) {
         weight = str_contains(path,"ui-smoke") ? 2 : 1
         break
      }
   }
   if str_contains(path,"core/os/render/") || str_contains(path,"core/os/sound/") ||
   str_contains(path,"probes/ui/wayland-") { weight += 4 }
   weight
}

fn _be32(ptr bytes,int at) int {
   (load8(bytes,at)<<24) | (load8(bytes,at+1)<<16) |
   (load8(bytes,at+2)<<8) | load8(bytes,at+3)
}

fn archive_offsets(ptr bytes,int size) list {
   "Read a GNU ar symbol table and require one terminated name per offset."
   if size < 4 { return [] }
   def count = _be32(bytes,0)
   if count < 1 || count > 100000 || 4+5*count > size { return [] }
   mut at = 4+4*count
   mut offsets = []
   for i in range(count) {
      def start = at
      while at < size && load8(bytes,at) != 0 { at += 1 }
      if at == size || start == at { return [] }
      at += 1
      offsets = offsets.append(_be32(bytes,4+i*4))
   }
   offsets
}

fn cache_row(list fields) str {
   "Encode one checksummed test-cache row. Inputs may contain additional tabs."
   if fields.len!=6 { return "" }
   for col in fields {
      if str_contains(col,"\n") || str_contains(col,"\r") { return "" }
   }
   for idx in [0,1] {
      def str key=fields[idx]
      if key.len!=16 { return "" }
      for i in range(16) {
         def n=hex_val(load8(key,i))
         if n<0 || n>15 { return "" }
      }
   }
   if fields[2]!="0" && fields[2]!="1" { return "" }
   def str duration=fields[3]
   if duration.len==0 || duration.len>9 { return "" }
   for i in range(duration.len) {
      def c=load8(duration,i)
      if c<48 || c>57 { return "" }
   }
   if fields[4]=="" || str_contains(fields[4],"\t") { return "" }
   def row=str.join(fields,"\t")
   row.len<32765 ? row : ""
}

#linux {
   extern "" {
      fn socket(i32 family,i32 kind,i32 protocol) i32
      fn bind(i32 fd,ptr address,i32 size) i32
      fn connect(i32 fd,ptr address,i32 size) i32
      fn close(i32 fd) i32
      fn access(ptr path,i32 mode) i32
   }
   fn _audio_socket(str path) bool {
      if path.len>=108 { return false }
      ;; Linux sockaddr_un. A full listen queue must never stall discovery.
      def fd=socket(1,2049,0)
      if fd<0 { return false }
      def addr=zalloc(110)
      if !addr { _=close(fd) return false }
      store16(addr,1,0)
      memcpy(ptr_add(addr,2),path,path.len)
      def ok=connect(fd,addr,110)==0
      _=close(fd)
      free(addr)
      ok
   }
} #endif

fn host_services(str runtime,bool pulse) int {
   "Linux host capability bits for loopback fixtures and audio fixtures."
   #linux {
      mut int mask=0
      def fd=socket(2,1,0)
      if fd>=0 {
         def addr=zalloc(16)
         if addr {
            store16(addr,2,0)
            store8(addr,127,4)
            store8(addr,1,7)
            if bind(fd,addr,16)==0 { mask=1 }
            free(addr)
         }
         _=close(fd)
      }
      if pulse || access(cstr("/dev/snd"),6)==0 ||
      (runtime!="" && (_audio_socket(runtime+"/pulse/native") || _audio_socket(runtime+"/pipewire-0"))) {
         mask+=2
      }
      return mask
   } #endif
   -1
}

fn debugger(str kind,str detail,str seconds) list {
   "Return the replay timeout followed by fixed arguments. Target arguments stay opaque."
   if (kind!="lldb" && kind!="gdb") || (detail!="0" && detail!="1") { return [] }
   def verbose=detail=="1"
   mut timeout=atoi(seconds)
   if verbose { timeout=timeout<10 ? 30 : timeout>40 ? 120 : timeout*3 }
   else { timeout=timeout<8 ? 8 : timeout>15 ? 15 : timeout }
   mut args=[to_str(timeout)]
   if kind=="lldb" {
      for arg in ["--batch","-o","run","-k",verbose ? "thread list" : "thread backtrace all -c 12"] {
         args=args.append(arg)
      }
      if verbose {
         for cmd in ["register read","frame info","frame variable -T -L","disassemble --frame","image list","memory region $pc"] {
            args=args.append("-k").append(cmd)
         }
      }
      return args.append("--")
   }
   for arg in ["-q","--batch","-ex","run","-ex",verbose ? "thread apply all bt full" : "thread apply all bt 12",
      "-ex","info registers","-ex","x/i $pc"] { args=args.append(arg) }
   if verbose {
      for cmd in ["x/32i $pc-32","disassemble /r $pc-64,$pc+128","info files","info sharedlibrary","info proc mappings"] {
         args=args.append("-ex").append(cmd)
      }
   }
   args.append("--args")
}

fn _le16(ptr buf,int off) int { load8(buf,off)+256*load8(buf,off+1) }

fn _le32(ptr buf,int off) int { _le16(buf,off)+65536*_le16(buf,off+2) }

fn _section_name(ptr buf,int off,int end,str name) bool {
   if off+name.len>=end || load8(buf,off+name.len)!=0 { return false }
   mut i=0
   while i<name.len {
      if load8(buf,off+i)!=load8(name,i) { return false }
      i+=1
   }
   true
}

fn elf_sections(ptr buf,int size) list {
   "Index little-endian relocatable objects. Return one-based indices, zero for absent sections."
   if size<52 || _le32(buf,0)!=0x464c457f || load8(buf,5)!=1 || _le16(buf,16)!=1 { return [] }
   def machine=_le16(buf,18)
   def wide=load8(buf,4)==2
   if wide {
      if size<64 || (machine!=62 && machine!=183) || _le32(buf,44)!=0 { return [] }
   } elif load8(buf,4)!=1 || machine!=3 { return [] }
   def stride=wide ? 64 : 40
   def tab=_le32(buf,wide ? 40 : 32)
   def count=_le16(buf,wide ? 60 : 48)
   def strings=_le16(buf,wide ? 62 : 50)
   if strings>=count || _le16(buf,wide ? 58 : 46)!=stride || tab+count*stride>size { return [] }
   def header=tab+stride*strings
   if wide && (_le32(buf,header+28)!=0 || _le32(buf,header+36)!=0) { return [] }
   def start=_le32(buf,header+(wide ? 24 : 16))
   def end=start+_le32(buf,header+(wide ? 32 : 20))
   if end>size || end<=start || load8(buf,end-1)!=0 { return [] }
   def names=[".text",".symtab",".strtab",wide ? ".rela.text" : ".rel.text",".data"]
   mut found=[0,0,0,0,0]
   mut i=0
   while i<count {
      def pos=start+_le32(buf,tab+stride*i)
      if pos>=end { return [] }
      mut k=0
      while k<5 {
         if _section_name(buf,pos,end,names[k]) { found[k]=i+1 break }
         k+=1
      }
      i+=1
   }
   found
}
