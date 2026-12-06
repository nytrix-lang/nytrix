#!/usr/bin/env python3
"""Compare supported Nytrix instruction streams with an installed Unicorn.

Run with: python3 etc/labs/tests/code/probes/os/unicorn-differential.py build/release/ny
This is an external, independent oracle for the advertised native ISA subset.
It does not imply full Unicorn opcode or API parity.
"""

import re
import subprocess
import sys
from pathlib import Path

from unicorn import (  # type: ignore
    UC_ARCH_ARM64, UC_ARCH_RISCV, UC_ARCH_X86, UC_HOOK_CODE,
    UC_MODE_16, UC_MODE_32, UC_MODE_64, UC_MODE_ARM, UC_MODE_RISCV32,
    UC_PROT_ALL, Uc, UcError,
)
from unicorn.arm64_const import UC_ARM64_REG_W0, UC_ARM64_REG_X0  # type: ignore
from unicorn.riscv_const import UC_RISCV_REG_A0  # type: ignore
from unicorn.x86_const import (  # type: ignore
    UC_X86_REG_AX, UC_X86_REG_EAX, UC_X86_REG_EFLAGS, UC_X86_REG_RAX,
    UC_X86_REG_RBX,
)

BASE = 0x1000
CASES = (
    ("x86_16", "x86", "16", UC_ARCH_X86, UC_MODE_16, "ax", UC_X86_REG_AX,
     [0xB8, 0x34, 0x12, 0x40]),
    ("x86_32", "x86", "32", UC_ARCH_X86, UC_MODE_32, "eax", UC_X86_REG_EAX,
     [0xB8, 42, 0, 0, 0, 0x83, 0xC0, 1]),
    ("x86_32_legacy", "x86", "32", UC_ARCH_X86, UC_MODE_32, "eax", UC_X86_REG_EAX,
     [0xB8, 255, 255, 255, 255, 0x40, 0x48]),
    ("x86_64", "x86_64", "64", UC_ARCH_X86, UC_MODE_64, "rax", UC_X86_REG_RAX,
     [0xB8, 42, 0, 0, 0, 0x48, 0x83, 0xC0, 1]),
    ("aarch64", "aarch64", "arm", UC_ARCH_ARM64, UC_MODE_ARM, "x0", UC_ARM64_REG_X0,
     [0x40, 0x05, 0x80, 0xD2, 0x00, 0x04, 0x00, 0x91]),
    ("rv32i", "riscv32", "riscv32", UC_ARCH_RISCV, UC_MODE_RISCV32, "a0", UC_RISCV_REG_A0,
     [0x13, 0x05, 0xA0, 0x02, 0x13, 0x05, 0x15, 0x00]),
    ("rv32c", "riscv32", "riscv32", UC_ARCH_RISCV, UC_MODE_RISCV32, "a0", UC_RISCV_REG_A0,
     [0x15, 0x45, 0x05, 0x05]),
)


def reference(case):
    name, _, _, arch, mode, _, reg, data = case
    uc = Uc(arch, mode)
    uc.mem_map(BASE, 0x1000, UC_PROT_ALL)
    uc.mem_write(BASE, bytes(data))
    events = []
    uc.hook_add(UC_HOOK_CODE, lambda _uc, address, size, _ctx: events.append(address))
    uc.emu_start(BASE, BASE + len(data), timeout=1_000_000, count=16)
    cf = zf = 0
    if arch == UC_ARCH_X86:
        flags = uc.reg_read(UC_X86_REG_EFLAGS)
        cf = flags & 1
        zf = (flags >> 6) & 1
    return name, int(uc.reg_read(reg)), len(events), cf, zf


def reference_api():
    x64 = Uc(UC_ARCH_X86, UC_MODE_64)
    x64.reg_write(UC_X86_REG_RAX, 0x1122334455667788)
    x64.reg_write(UC_X86_REG_EAX, 0xDEADBEEF)
    alias_x86 = int(x64.reg_read(UC_X86_REG_RAX))
    arm = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
    arm.reg_write(UC_ARM64_REG_X0, 0x1122334455667788)
    arm.reg_write(UC_ARM64_REG_W0, 0xDEADBEEF)
    alias_arm = int(arm.reg_read(UC_ARM64_REG_X0))

    # The register-write API preserves upper alias bits, but decoded CPU
    # instructions targeting 32-bit registers clear their upper halves.
    x64_ins = Uc(UC_ARCH_X86, UC_MODE_64)
    x64_ins.mem_map(BASE, 0x1000, UC_PROT_ALL)
    x64_ins.mem_write(BASE, bytes([0xB8, 42, 0, 0, 0]))
    x64_ins.reg_write(UC_X86_REG_RAX, 0x1122334455667788)
    x64_ins.emu_start(BASE, BASE + 5)
    zero_x86 = int(x64_ins.reg_read(UC_X86_REG_RAX))
    arm_ins = Uc(UC_ARCH_ARM64, UC_MODE_ARM)
    arm_ins.mem_map(BASE, 0x1000, UC_PROT_ALL)
    arm_ins.mem_write(BASE, bytes([0x40, 0x05, 0x80, 0x52]))  # movz w0,#42
    arm_ins.reg_write(UC_ARM64_REG_X0, 0x1122334455667788)
    arm_ins.emu_start(BASE, BASE + 4)
    zero_arm = int(arm_ins.reg_read(UC_ARM64_REG_X0))

    x64.mem_map(BASE, 0x1000, UC_PROT_ALL)
    x64.mem_write(BASE, bytes([0x88, 0x03]))  # mov [rbx], al
    x64.reg_write(UC_X86_REG_RAX, 0x5A)
    x64.reg_write(UC_X86_REG_RBX, BASE + 0x100)
    x64.emu_start(BASE, BASE + 2, count=1)
    memory_byte = int(x64.mem_read(BASE + 0x100, 1)[0])
    x64.mem_unmap(BASE, 0x1000)
    try:
        x64.mem_read(BASE + 0x100, 1)
        unmap_fault = 0
    except UcError:
        unmap_fault = 1
    return {"alias_x86": alias_x86, "alias_arm": alias_arm,
            "instruction_zero_x86": zero_x86, "instruction_zero_arm": zero_arm,
            "memory": memory_byte, "unmap_fault": unmap_fault}


def ny_source(cases):
    lines = ["use core.os.dis.symbolic as sym"]
    for i, case in enumerate(cases):
        name, arch, mode, _, _, reg, _, data = case
        opts = '{"arch":"' + arch + '","mode":"' + mode + '","base":' + str(BASE) + '}'
        lines += [
            f"def r{i}=sym.unicorn_run({data},dict(),{opts})",
            f"assert(r{i}.get(\"ok\",false),\"native {name} instruction stream\")",
            f"def regs{i}=r{i}.get(\"regs\",dict())",
            f"def flags{i}=r{i}.get(\"state\",dict()).get(\"flags\",dict())",
            f"print(\"DIFF {name}\",int(regs{i}.get(\"{reg}\",-1)),"
            f" (flags{i}.get(\"cf\",false) ? 1 : 0),(flags{i}.get(\"zf\",false) ? 1 : 0))",
        ]
    # One stateful x86-64 code hook verifies the order/count of PC events.
    lines += [
        'def o=sym.unicorn_open("x86_64","64")',
        'def m=sym.unicorn_mem_map(o.get("engine",dict()),4096,4096)',
        'def w=sym.unicorn_mem_write(m.get("engine",dict()),4096,[0xb8,42,0,0,0,0x48,0x83,0xc0,1])',
        'def h=sym.unicorn_hook_add(w.get("engine",dict()),"code",4096,4104)',
        'def run=sym.unicorn_emu_start(h.get("engine",dict()),4096,4105)',
        'assert(run.get("ok",false),"native stateful code hook")',
        'print("DIFF hook",run.get("events",[]).len)',
        'def aliasx=sym.unicorn_open("x86_64","64")',
        'def aliasx1=sym.unicorn_reg_write_u64(aliasx.get("engine",dict()),"rax",0x1122334455667788)',
        'def aliasx2=sym.unicorn_reg_write_u64(aliasx1.get("engine",dict()),"eax",0xdeadbeef)',
        'print("DIFF alias_x86",sym.unicorn_reg_read_u64(aliasx2.get("engine",dict()),"rax").get("value",-1))',
        'def aliasa=sym.unicorn_open("aarch64","arm")',
        'def aliasa1=sym.unicorn_reg_write_u64(aliasa.get("engine",dict()),"x0",0x1122334455667788)',
        'def aliasa2=sym.unicorn_reg_write_u64(aliasa1.get("engine",dict()),"w0",0xdeadbeef)',
        'print("DIFF alias_arm",sym.unicorn_reg_read_u64(aliasa2.get("engine",dict()),"x0").get("value",-1))',
        'def zx=sym.unicorn_run([0xb8,42,0,0,0],{"rax":0x1122334455667788},'
        '{"arch":"x86_64","mode":"64","base":4096})',
        'assert(zx.get("ok",false),"native x86 instruction-level EAX zero extension")',
        'print("DIFF instruction_zero_x86",int(zx.get("regs",dict()).get("rax",-1)))',
        'def za=sym.unicorn_run([0x40,0x05,0x80,0x52],{"x0":0x1122334455667788},'
        '{"arch":"aarch64","mode":"arm","base":4096})',
        'assert(za.get("ok",false),"native AArch64 instruction-level W0 zero extension")',
        'print("DIFF instruction_zero_arm",int(za.get("regs",dict()).get("x0",-1)))',
        'def mw=sym.unicorn_open("x86_64","64")',
        'def mm=sym.unicorn_mem_map(mw.get("engine",dict()),4096,4096)',
        'def mc=sym.unicorn_mem_write(mm.get("engine",dict()),4096,[0x88,0x03])',
        'def mx=sym.unicorn_reg_write_u64(mc.get("engine",dict()),"rax",90)',
        'def mb=sym.unicorn_reg_write_u64(mx.get("engine",dict()),"rbx",4352)',
        'def mr=sym.unicorn_emu_start(mb.get("engine",dict()),4096,4098,0,1)',
        'assert(mr.get("ok",false) && mr.get("count",0)==1,"native memory-store step")',
        'print("DIFF memory",int(sym.unicorn_mem_read(mr.get("engine",dict()),4352,1).get("data",[0]).get(0)))',
        'def mu=sym.unicorn_mem_unmap(mr.get("engine",dict()),4096,4096)',
        'print("DIFF unmap_fault",sym.unicorn_mem_read(mu.get("engine",dict()),4352,1).get("ok",true) ? 0 : 1)',
    ]
    return "\n".join(lines) + "\n"


def main(argv):
    if len(argv) != 2:
        raise SystemExit("usage: unicorn-differential.py /path/to/ny")
    compiler = str(Path(argv[1]).resolve())
    known = []
    for case in CASES:
        try:
            known.append(reference(case))
        except UcError as error:
            print(f"FAIL external Unicorn oracle for {case[0]}: {error}")
            return 1
    try:
        expected_api = reference_api()
    except UcError as error:
        print(f"FAIL external Unicorn API oracle: {error}")
        return 1
    result = subprocess.run([compiler, "-c", ny_source(CASES)], text=True,
                            capture_output=True, timeout=150)
    if result.returncode:
        print("FAIL native compiler/execution:", result.stderr[-4000:], result.stdout[-3000:])
        return 1
    rows = {}
    for line in result.stdout.splitlines():
        match = re.fullmatch(r"DIFF ([\w]+) (\d+)(?: (\d+) (\d+))?", line.strip())
        if match:
            rows[match.group(1)] = tuple(int(value) for value in match.groups()[1:] if value is not None)
    for name, value, hook_count, cf, zf in known:
        if name not in rows:
            print(f"FAIL {name}: native result missing, output={result.stdout[-3000:]}")
            return 1
        native_value, native_cf, native_zf = rows[name]
        if native_value != value:
            print(f"FAIL {name}: register native={native_value} Unicorn={value}")
            return 1
        if name.startswith("x86") and (native_cf != cf or native_zf != zf):
            print(f"FAIL {name}: flags native={native_cf,native_zf} Unicorn={cf,zf}")
            return 1
        print(f"PASS {name}: register={value} CF/ZF={native_cf,native_zf}")
    # x64 test has exactly two instructions, hence two Unicorn code callbacks.
    if rows.get("hook") != (2,):
        print(f"FAIL code hook parity: native={rows.get('hook')} expected=(2,)")
        return 1
    for label, value in expected_api.items():
        if rows.get(label) != (value,):
            print(f"FAIL {label}: native={rows.get(label)} Unicorn={value}")
            return 1
        print(f"PASS {label}: native={value} Unicorn={value}")
    print(f"Unicorn differential: {len(known)} instruction streams, 1 hook sequence, "
          f"{len(expected_api)} alias/memory/API checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
