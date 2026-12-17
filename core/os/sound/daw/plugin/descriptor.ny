;; Executed in the scanner subprocess. No shared libraries are loaded by
;; the catalog process. Offsets below describe the published 64-bit ABIs.
module core.os.sound.daw.plugin.descriptor(binary,describe,native_method)
use core
use core.os.fs as fs
use core.os.ffi as ffi
use core.os.path as path
use core.os.prim as os
use core.str as str

fn binary(str file) str {
   if str.endswith(file,".clap") && fs.is_file(file) { return file }
   if str.endswith(file,".vst3") && fs.is_dir(file) {
      def name=path.basename(file)
      def abi=os.IS_X86_64 ? "x86_64-linux" : "aarch64-linux"
      def binary_file=path.join(path.join(path.join(file,"Contents"),abi),slice(name,0,name.len-5)+".so")
      if fs.is_file(binary_file) { return binary_file }
   }
   ""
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
      def int b=load8(info,i)
      id+=slice(hex,b>>4,(b>>4)+1)+slice(hex,b&15,(b&15)+1)
   }
   id
}

fn _vst3(any lib) list {
   def any start=ffi.dlsym(lib,"ModuleEntry")
   def any stop=ffi.dlsym(lib,"ModuleExit")
   def any get_factory=ffi.dlsym(lib,"GetPluginFactory")
   if !start || !stop || !get_factory || (ffi.int64one(start,int(__ffi_untag_ptr(lib)))&255)==0 { return [] }
   defer { _=ffi.int32zero(stop) }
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
   if !os.IS_LINUX || !(os.IS_X86_64 || os.IS_AARCH64) { return [] }
   def bin=binary(file)
   if bin=="" { return [] }
   def any lib=ffi.dlopen(bin,ffi.RTLD_NOW())
   if !lib { return [] }
   defer { _=ffi.dlclose(lib) }
   if str.endswith(file,".clap") { return _clap(lib,file) }
   _vst3(lib)
}
