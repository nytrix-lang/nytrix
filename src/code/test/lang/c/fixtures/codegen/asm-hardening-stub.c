/*
 * File purpose: Regression fixture for asm hardening stub in the codegen test group.
 */
__asm__(".globl __x86_indirect_thunk_rax\n"
        "__x86_indirect_thunk_rax:\n"
        "jmp *%rax\n"
        ".globl __x86_indirect_thunk_r11\n"
        "__x86_indirect_thunk_r11:\n"
        "jmp *%r11\n");
