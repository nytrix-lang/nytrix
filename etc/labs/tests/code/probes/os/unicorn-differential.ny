;; Compare the Nytrix emulator with the independent Unicorn C API.
;; Run: build/release/ny etc/labs/tests/code/probes/os/unicorn-differential.ny
;; Requires a system libunicorn development package.
use core
use core.os.dis.symbolic as sym

#link "unicorn"
extern "" {
   fn uc_open(i32 arch, i32 mode, ptr engine_out) i32 as "uc_open"
   fn uc_close(ptr engine) i32 as "uc_close"
   fn uc_mem_map(ptr engine, u64 address, u64 size, u32 permissions) i32 as "uc_mem_map"
   fn uc_mem_write(ptr engine, u64 address, ptr data, u64 size) i32 as "uc_mem_write"
   fn uc_mem_read(ptr engine, u64 address, ptr data, u64 size) i32 as "uc_mem_read"
   fn uc_mem_unmap(ptr engine, u64 address, u64 size) i32 as "uc_mem_unmap"
   fn uc_reg_read(ptr engine, i32 register, ptr value) i32 as "uc_reg_read"
   fn uc_reg_write(ptr engine, i32 register, ptr value) i32 as "uc_reg_write"
   fn uc_emu_start(ptr engine, u64 begin, u64 until, u64 timeout, u64 count) i32 as "uc_emu_start"
}

def BASE=0x1000
def ARCH_X86=4
def ARCH_ARM64=2
def ARCH_RISCV=8
def MODE_16=2
def MODE_32=4
def MODE_64=8
def MODE_ARM=0
def MODE_RISCV32=4
def PROT_ALL=7
def X86_AX=3
def X86_EAX=19
def X86_EFLAGS=25
def X86_RAX=35
def X86_RBX=37
def ARM64_W0=168
def ARM64_X0=199
def RISCV_A0=11

fn make_bytes(list values) ptr {
   def p=malloc(values.len)
   assert(bool(p),"Unicorn code allocation")
   mut i=0
   while i<values.len { store8(p,int(values[i]),i) i+=1 }
   p
}

fn reference_run(int arch, int mode, int register, int width, list code, bool flags) dict {
   def output=malloc(8)
   assert(bool(output),"Unicorn engine result allocation")
   store64_h(output,0,0)
   assert(uc_open(arch,mode,output)==0,"Unicorn uc_open")
   def engine=load64_h(output,0)
   assert(bool(engine),"Unicorn returned null engine")
   assert(uc_mem_map(engine,BASE,0x1000,PROT_ALL)==0,"Unicorn memory map")
   def bytes=make_bytes(code)
   assert(uc_mem_write(engine,BASE,bytes,code.len)==0,"Unicorn code write")
   assert(uc_emu_start(engine,BASE,BASE+code.len,1000000,16)==0,"Unicorn emulation")
   def value=malloc(8)
   assert(bool(value),"Unicorn register buffer allocation")
   memset(value,0,8)
   assert(uc_reg_read(engine,register,value)==0,"Unicorn register read")
   mut result=dict(4)
   if width==16 { result["value"]=load16(value,0) }
   elif width==32 { result["value"]=load32(value,0) }
   else { result["value"]=load64_h(value,0) }
   if flags {
      memset(value,0,8)
      assert(uc_reg_read(engine,X86_EFLAGS,value)==0,"Unicorn flags read")
      def raw=load32(value,0)
      result["cf"]=raw&1
      result["zf"]=(raw>>6)&1
   }
   free(value) free(bytes)
   assert(uc_close(engine)==0,"Unicorn close")
   free(output)
   result
}

fn compare_case(str name, int arch, int mode, str ny_arch, str ny_mode, str register_name, int register_id, int width, list code, bool flags=false) {
   def reference=reference_run(arch,mode,register_id,width,code,flags)
   mut options=dict(4)
   options["arch"]=ny_arch
   options["mode"]=ny_mode
   options["base"]=BASE
   def native=sym.unicorn_run(code,dict(),options)
   assert(native.get("ok",false),"Nytrix "+name+" instruction stream")
   def actual=native.get("regs",dict())
   def actual_value=int(actual.get(register_name,-1))
   assert(actual_value==int(reference.get("value",-2)),"Nytrix/Unicorn register mismatch: "+name)
   if flags {
      def actual_flags=native.get("state",dict()).get("flags",dict())
      assert(bool(actual_flags.get("cf",false))==(int(reference.get("cf",-2))!=0),"carry flag mismatch: "+name)
      assert(bool(actual_flags.get("zf",false))==(int(reference.get("zf",-2))!=0),"zero flag mismatch: "+name)
   }
   print("PASS ",name," register=",actual_value)
}

fn read_u64(any engine, int register) int {
   def value=malloc(8)
   assert(bool(value),"register allocation")
   memset(value,0,8)
   assert(uc_reg_read(engine,register,value)==0,"register read")
   def result=load64_h(value,0)
   free(value)
   result
}

fn write_u64(any engine, int register, int value) {
   def buffer=malloc(8)
   assert(bool(buffer),"register write allocation")
   store64_h(buffer,value,0)
   assert(uc_reg_write(engine,register,buffer)==0,"register write")
   free(buffer)
}

fn open_x64() {
   def output=malloc(8)
   assert(bool(output),"engine result allocation")
   store64_h(output,0,0)
   assert(uc_open(ARCH_X86,MODE_64,output)==0,"open x86-64")
   def engine=load64_h(output,0)
   free(output)
   engine
}

#main {
   compare_case("x86_16",ARCH_X86,MODE_16,"x86","16","ax",X86_AX,16,[0xb8,0x34,0x12,0x40],true)
   compare_case("x86_32",ARCH_X86,MODE_32,"x86","32","eax",X86_EAX,32,[0xb8,42,0,0,0,0x83,0xc0,1],true)
   compare_case("x86_32_legacy",ARCH_X86,MODE_32,"x86","32","eax",X86_EAX,32,[0xb8,255,255,255,255,0x40,0x48],true)
   compare_case("x86_64",ARCH_X86,MODE_64,"x86_64","64","rax",X86_RAX,64,[0xb8,42,0,0,0,0x48,0x83,0xc0,1],true)
   compare_case("aarch64",ARCH_ARM64,MODE_ARM,"aarch64","arm","x0",ARM64_X0,64,[0x40,0x05,0x80,0xd2,0x00,0x04,0x00,0x91])
   compare_case("rv32i",ARCH_RISCV,MODE_RISCV32,"riscv32","riscv32","a0",RISCV_A0,32,[0x13,0x05,0xa0,0x02,0x13,0x05,0x15,0x00])
   compare_case("rv32c",ARCH_RISCV,MODE_RISCV32,"riscv32","riscv32","a0",RISCV_A0,32,[0x15,0x45,0x05,0x05])
   ;; Unicorn's register write API preserves alias upper bits on both targets.
   def alias_x=open_x64()
   write_u64(alias_x,X86_RAX,0x1122334455667788)
   write_u64(alias_x,X86_EAX,0xdeadbeef)
   def alias_x_value=read_u64(alias_x,X86_RAX)
   assert(alias_x_value==0x11223344deadbeef,"x86 EAX API alias behavior")
   assert(uc_close(alias_x)==0,"close x86 alias engine")
   def alias_arm_out=malloc(8)
   assert(bool(alias_arm_out),"AArch64 engine result allocation")
   store64_h(alias_arm_out,0,0)
   assert(uc_open(ARCH_ARM64,MODE_ARM,alias_arm_out)==0,"open AArch64 alias engine")
   def alias_arm=load64_h(alias_arm_out,0)
   free(alias_arm_out)
   write_u64(alias_arm,ARM64_X0,0x1122334455667788)
   write_u64(alias_arm,ARM64_W0,0xdeadbeef)
   assert(read_u64(alias_arm,ARM64_X0)==0x11223344deadbeef,"AArch64 W0 API alias behavior")
   assert(uc_close(alias_arm)==0,"close AArch64 alias engine")
   ;; Decoded 32-bit instructions clear high halves even though API writes do not.
   def zero_x=open_x64()
   assert(uc_mem_map(zero_x,BASE,0x1000,PROT_ALL)==0,"x86 zero-extension map")
   def mov_eax=make_bytes([0xb8,42,0,0,0])
   assert(uc_mem_write(zero_x,BASE,mov_eax,5)==0,"x86 zero-extension code")
   write_u64(zero_x,X86_RAX,0x1122334455667788)
   assert(uc_emu_start(zero_x,BASE,BASE+5,0,0)==0,"x86 zero-extension execution")
   assert(read_u64(zero_x,X86_RAX)==42,"x86 instruction zero-extends EAX")
   free(mov_eax)
   assert(uc_close(zero_x)==0,"close x86 zero-extension engine")
   def zero_arm_out=malloc(8)
   assert(bool(zero_arm_out),"AArch64 zero-extension allocation")
   store64_h(zero_arm_out,0,0)
   assert(uc_open(ARCH_ARM64,MODE_ARM,zero_arm_out)==0,"open AArch64 zero-extension engine")
   def zero_arm=load64_h(zero_arm_out,0)
   free(zero_arm_out)
   assert(uc_mem_map(zero_arm,BASE,0x1000,PROT_ALL)==0,"AArch64 zero-extension map")
   def mov_w0=make_bytes([0x40,0x05,0x80,0x52])
   assert(uc_mem_write(zero_arm,BASE,mov_w0,4)==0,"AArch64 zero-extension code")
   write_u64(zero_arm,ARM64_X0,0x1122334455667788)
   assert(uc_emu_start(zero_arm,BASE,BASE+4,0,0)==0,"AArch64 zero-extension execution")
   assert(read_u64(zero_arm,ARM64_X0)==42,"AArch64 instruction zero-extends W0")
   free(mov_w0)
   assert(uc_close(zero_arm)==0,"close AArch64 zero-extension engine")
   ;; Memory store, one-instruction limit, and use-after-unmap rejection.
   def memory=open_x64()
   assert(uc_mem_map(memory,BASE,0x1000,PROT_ALL)==0,"memory API map")
   def store_code=make_bytes([0x88,0x03])
   assert(uc_mem_write(memory,BASE,store_code,2)==0,"memory API code")
   write_u64(memory,X86_RAX,90)
   write_u64(memory,X86_RBX,BASE+0x100)
   assert(uc_emu_start(memory,BASE,BASE+2,0,1)==0,"single-step memory store")
   def memory_byte=malloc(1)
   assert(bool(memory_byte),"memory read allocation")
   assert(uc_mem_read(memory,BASE+0x100,memory_byte,1)==0 && load8(memory_byte,0)==90,"memory store result")
   assert(uc_mem_unmap(memory,BASE,0x1000)==0,"memory API unmap")
   assert(uc_mem_read(memory,BASE+0x100,memory_byte,1)!=0,"unmapped access must fail")
   free(memory_byte) free(store_code)
   assert(uc_close(memory)==0,"close memory engine")
   ;; The Nytrix symbolic API separately checks code hook ordering/count.
   def hook=sym.unicorn_open("x86_64","64")
   def mapped=sym.unicorn_mem_map(hook.get("engine",dict()),BASE,4096)
   def written=sym.unicorn_mem_write(mapped.get("engine",dict()),BASE,[0xb8,42,0,0,0,0x48,0x83,0xc0,1])
   def registered=sym.unicorn_hook_add(written.get("engine",dict()),"code",BASE,BASE+8)
   def hooked=sym.unicorn_emu_start(registered.get("engine",dict()),BASE,BASE+9)
   assert(hooked.get("ok",false) && hooked.get("events",[]).len==2,"Nytrix two-instruction code hook sequence")
   print("Unicorn differential: 7 instruction streams, register aliases, zero extension, memory and Nytrix hook checks passed")
}
