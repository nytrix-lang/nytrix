;; Executed in the scanner subprocess. No shared libraries are loaded by
;; the catalog process. Offsets below describe the published 64-bit ABIs.
module core.os.sound.daw.plugin.descriptor(binary,describe,native_method,supported,load_library,vst_enter,vst_leave,vst_uid)
use core
use core.os.fs as fs
use core.os.ffi as ffi
use core.os.path as path
use core.os.prim as os
use core.os (getcwd)
use core.str as str

fn supported() bool {
   (os.IS_LINUX || os.IS_WINDOWS || os.IS_MACOS) && (os.IS_X86_64 || os.IS_AARCH64)
}

#windows {
   #link "kernel32"
   extern "" {
      fn MultiByteToWideChar(u32 codepage,u32 flags,ptr input,i32 size,ptr output,i32 count) i32
      fn LoadLibraryExW(ptr name,ptr file,u32 flags) ptr
   }
} #endif

#macos {
   #link "-framework CoreFoundation"
   extern "" {
      fn CFURLCreateFromFileSystemRepresentation(ptr allocator,ptr bytes,i64 length,u8 directory) ptr
      fn CFBundleCreate(ptr allocator,ptr url) ptr
      fn CFBundleCopyExecutableURL(ptr bundle) ptr
      fn CFURLGetFileSystemRepresentation(ptr url,u8 resolve,ptr buffer,i64 capacity) u8
      fn CFRelease(ptr object)
   }
} #endif

fn _bundle(str file) ptr {
   #macos {
      def ptr url=CFURLCreateFromFileSystemRepresentation(0,cstr(file),file.len,1)
      if !url { return 0 }
      def ptr bundle=CFBundleCreate(0,url)
      CFRelease(url)
      return bundle
   } #endif
   0
}

fn _release_bundle(ptr bundle) {
   #macos { if bundle { CFRelease(bundle) } } #endif
}

fn _bundle_executable(str file) str {
   #macos {
      def ptr bundle=_bundle(file)
      if !bundle { return "" }
      def ptr url=CFBundleCopyExecutableURL(bundle)
      _release_bundle(bundle)
      if !url { return "" }
      def ptr buf=zalloc(32768)
      if !buf { CFRelease(url) return "" }
      def bool ok=CFURLGetFileSystemRepresentation(url,1,buf,32768)!=0
      CFRelease(url)
      mut str executable=""
      if ok { executable=str.cstr_to_str(buf) }
      free(buf)
      return executable
   } #endif
   ""
}

fn binary(str file) str {
   if !supported() { return "" }
   def str lower=str.lower(file)
   def bool clap=str.endswith(lower,".clap")
   def bool vst=str.endswith(lower,".vst3")
   if !clap && !vst { return "" }
   if fs.is_file(file) && (clap || os.IS_WINDOWS) { return file }
   if fs.is_dir(file) && os.IS_MACOS { return _bundle_executable(file) }
   if vst && fs.is_dir(file) {
      def name=path.basename(file)
      def abi=os.IS_WINDOWS ? (os.IS_X86_64 ? "x86_64-win" : "arm64-win") : (os.IS_X86_64 ? "x86_64-linux" : "aarch64-linux")
      def filename=os.IS_WINDOWS ? name : slice(name,0,name.len-5)+".so"
      def binary_file=path.join(path.join(path.join(file,"Contents"),abi),filename)
      if fs.is_file(binary_file) { return binary_file }
   }
   ""
}

fn load_library(str file) any {
   if file=="" { return 0 }
   #windows {
      def str absolute=path.normalize(path.is_abs(file) ? file : path.join(getcwd(),file))
      def int n=MultiByteToWideChar(65001,8,cstr(absolute),-1,0,0)
      if n<=0 { return 0 }
      def ptr wide=zalloc(n*2)
      if !wide { return 0 }
      if MultiByteToWideChar(65001,8,cstr(absolute),-1,wide,n)!=n { free(wide) return 0 }
      ;; Search the selected plug-in's own directory and trusted default DLL
      ;; directories; do not inject the current working directory.
      def ptr lib=LoadLibraryExW(wide,0,0x1100)
      free(wide)
      return lib ? __tag_native(lib) : 0
   } #endif
   ffi.dlopen(file,ffi.RTLD_NOW())
}

;; VST3 module entry/exit differs on every desktop OS. Keep the CFBundle
;; alive until bundleExit; release only after all interfaces are released.
fn vst_enter(any lib,str file) dict {
   if !lib { return {} }
   #windows {
      def start=ffi.dlsym(lib,"InitDll")
      def stop=ffi.dlsym(lib,"ExitDll")
      if (!!start)!=(!!stop) { return {} }
      if start && (ffi.int32zero(start)&255)==0 { return {} }
      return {"ready":true,"exit":stop,"bundle":0}
   } #endif
   #macos {
      def start=ffi.dlsym(lib,"bundleEntry")
      def stop=ffi.dlsym(lib,"bundleExit")
      if !start || !stop { return {} }
      def ptr bundle=_bundle(file)
      if !bundle { return {} }
      if (ffi.int64one(start,int(bundle))&255)==0 { _release_bundle(bundle) return {} }
      return {"ready":true,"exit":stop,"bundle":bundle}
   } #endif
   def start=ffi.dlsym(lib,"ModuleEntry")
   def stop=ffi.dlsym(lib,"ModuleExit")
   if !start || !stop || (ffi.int64one(start,int(__ffi_untag_ptr(lib)))&255)==0 { return {} }
   {"ready":true,"exit":stop,"bundle":0}
}

fn vst_leave(dict module_state) {
   def stop=module_state.get("exit",0)
   if stop { _=ffi.int32zero(stop) }
   _release_bundle(module_state.get("bundle",0))
}

;; Steinberg's Windows COM-compatible FUID representation differs in the
;; first three GUID fields. Public IDs stay in canonical hexadecimal order.
fn _uid_index(int i) int {
   if os.IS_WINDOWS {
      if i<4 { return 3-i }
      if i<6 { return 9-i }
      if i<8 { return 13-i }
   }
   i
}

fn vst_uid(ptr dst,str id) bool {
   if !dst || id.len!=32 { return false }
   for i in range(16) {
      def int hi=str.hex_digit(load8(id,2*i))
      def int lo=str.hex_digit(load8(id,2*i+1))
      if hi<0 || lo<0 { return false }
      store8(dst,16*hi+lo,_uid_index(i))
   }
   true
}

fn _text(ptr p,int limit) str {
   if !p { return "" }
   mut int n=0
   while n<limit && load8(p,n)!=0 { n+=1 }
   if n==0 { return "" }
   def ptr out=malloc(n+1)
   if !out { return "" }
   memcpy(out,p,n)
   store8(out,0,n)
   __init_str_raw(out,n)
}

fn native_method(ptr object,int offset) any {
   "Reads an untagged C function address from a 64-bit plug-in ABI table."
   if !object { return 0 }
   def ptr address=load64(object,offset)
   if !address { return 0 }
   ;; Raw C functions need not be aligned. Encode an address that happens
   ;; to end with the native tag instead of letting the intrinsic reuse it.
   if (int(address)&7)==6 { return ptr_add(0,int(address)*8+6) }
   __tag_native(address)
}

fn _clap(any lib,str file) list {
   def ptr entry=__ffi_untag_ptr(ffi.dlsym(lib,"clap_entry"))
   if !entry || load32(entry,0)!=1 { return [] }
   def any start=native_method(entry,16)
   def any stop=native_method(entry,24)
   def any get_factory=native_method(entry,32)
   if !start || !stop || !get_factory { return [] }
   if (ffi.int64one(start,int(cstr(file)))&255)==0 { return [] }
   defer { ffi.void0(stop) }
   def ptr factory=__ffi_untag_ptr(ffi.pointer1(get_factory,cstr("clap.plugin-factory")))
   if !factory { return [] }
   def any count_classes=native_method(factory,0)
   def any get_descriptor=native_method(factory,8)
   if !count_classes || !get_descriptor { return [] }
   def int count=int(ffi.int64one(count_classes,int(factory)))
   if count<1 || count>128 { return [] }
   mut rows=[]
   for i in range(count) {
      def ptr d=__ffi_untag_ptr(ffi.pointer2uint32(get_descriptor,factory,i))
      if !d || load32(d,0)!=1 { continue }
      def id=_text(load64(d,16),512)
      def name=_text(load64(d,24),256)
      if id!="" && name!="" {
         rows=rows.append({"id":id,"name":name,"vendor":_text(load64(d,32),256),"version":_text(load64(d,64),64)})
      }
   }
   rows
}

fn _class_id(ptr info) str {
   def str hex="0123456789ABCDEF"
   mut str id=""
   for i in range(16) {
      def int b=load8(info,_uid_index(i))
      id+=slice(hex,b>>4,(b>>4)+1)+slice(hex,b&15,(b&15)+1)
   }
   id
}

fn _vst3(any lib,str file) list {
   def any get_factory=ffi.dlsym(lib,"GetPluginFactory")
   if !get_factory { return [] }
   def state=vst_enter(lib,file)
   if !state.get("ready",false) { return [] }
   defer { vst_leave(state) }
   def ptr factory=__ffi_untag_ptr(ffi.pointer0(get_factory))
   if !factory { return [] }
   def ptr vtable=load64(factory)
   if !vtable { return [] }
   def any release=native_method(vtable,16)
   def any count_classes=native_method(vtable,32)
   def any class_info=native_method(vtable,40)
   if !release || !count_classes || !class_info { return [] }
   defer { _=ffi.int64one(release,int(factory)) }
   def int count=ffi.int64one(count_classes,int(factory))
   if count<1 || count>128 { return [] }
   def ptr info=zalloc(116)
   if !info { return [] }
   defer { free(info) }
   mut rows=[]
   for i in range(count) {
      memset(info,0,116)
      if ffi.pointer3uint64pointerint32(class_info,factory,i,info)!=0 { continue }
      def category=_text(ptr_add(info,20),32)
      if category!="Audio Module Class" { continue }
      def name=_text(ptr_add(info,52),64)
      if name!="" { rows=rows.append({"id":_class_id(info),"name":name,"category":category}) }
   }
   rows
}

fn describe(str file) list {
   if !supported() { return [] }
   def bin=binary(file)
   if bin=="" { return [] }
   def any lib=load_library(bin)
   if !lib { return [] }
   defer { _=ffi.dlclose(lib) }
   if str.endswith(str.lower(file),".clap") { return _clap(lib,file) }
   _vst3(lib,file)
}
