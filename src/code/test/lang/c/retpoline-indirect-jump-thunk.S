/* Host-side external jump thunk used to execute computed-goto regressions.
 * The target arrives in RAX, matching x86 kernel thunk-extern codegen. */
	.text
	.globl __x86_indirect_thunk_rax
	.type __x86_indirect_thunk_rax,@function
__x86_indirect_thunk_rax:
	call .Lnyc_jump_capture
.Lnyc_jump_speculation:
	pause
	lfence
	jmp .Lnyc_jump_speculation
.Lnyc_jump_capture:
	movq %rax,(%rsp)
	ret
	.size __x86_indirect_thunk_rax,.-__x86_indirect_thunk_rax
	.section .note.GNU-stack,"",@progbits
