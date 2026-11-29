#!/usr/bin/env python3
"""Exercise the authoritative native decoder against encoding-derived expectations."""
import ctypes
import pathlib
import subprocess
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parents[4]

def main():
    with tempfile.TemporaryDirectory(prefix='ny-decoder-') as tmp:
        lib = pathlib.Path(tmp) / 'decoder.so'
        subprocess.run(['clang', '-shared', '-fPIC', '-O2', '-I'+str(ROOT/'src'), '-I'+str(ROOT/'src/include'), str(ROOT/'src/code/backend/runtime/disasm.c'), '-o', str(lib)], check=True)
        decode = ctypes.CDLL(str(lib)).nyr_internal_x64_disasm
        decode.argtypes = [ctypes.c_char_p, ctypes.c_int64, ctypes.c_int64]
        decode.restype = ctypes.c_char_p
        count = 0
        start = time.perf_counter()
        def check(code, mnemonic, operands):
            nonlocal count
            rows = decode(code + b'\xc3', len(code)+1, 4096).decode().strip().splitlines()
            row = rows[0].split('\t')
            assert row[:4] == ['4096', mnemonic, operands, str(len(code))], (code.hex(), rows)
            assert rows[1].split('\t')[:4] == [str(4096+len(code)), 'ret', '', '1'], rows
            count += 1
        for group, mnemonic in enumerate(('add','or','adc','sbb','and','sub','xor','cmp')):
            for prefix, regs in ((b'', ('cl','al')), (b'\x40', ('cl','al')), (b'\x66', ('cl','al'))):
                check(prefix+bytes([group*8, 0xc1]), mnemonic, ', '.join(regs))
                check(prefix+bytes([group*8+2, 0xc8]), mnemonic, ', '.join(regs))
            for prefix, regs in ((b'', ('ecx','eax')), (b'\x66', ('cx','ax')), (b'\x48', ('rcx','rax'))):
                check(prefix+bytes([group*8+1, 0xc1]), mnemonic, ', '.join(regs))
                check(prefix+bytes([group*8+3, 0xc8]), mnemonic, ', '.join(regs))
        for prefix, suffix in ((b'', 'ps'), (b'\x66', 'pd')):
            for opcode, mnemonic in enumerate(('and','andn','or','xor'), 0x54):
                check(prefix+bytes([0x0f, opcode, 0xc1]), mnemonic+suffix, 'xmm0, xmm1')
                check(prefix+bytes([0x0f, opcode, 0xc0]), mnemonic+suffix, 'xmm0, xmm0')
                check(prefix+bytes([0x44, 0x0f, opcode, 0xc1]), mnemonic+suffix, 'xmm8, xmm1')
                check(prefix+bytes([0x0f, opcode, 0x01]), mnemonic+suffix, 'xmm0, xmmword ptr [rcx]')
        print(f'{count} decoder and boundary assertions passed in {(time.perf_counter()-start)*1000:.2f} ms (excluding compilation)')

if __name__ == '__main__':
    main()
