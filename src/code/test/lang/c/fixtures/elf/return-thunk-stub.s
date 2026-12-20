	.text
	.globl __x86_return_thunk
	.type __x86_return_thunk,@function
__x86_return_thunk:
	addl $1, %eax
	ret
	.size __x86_return_thunk, .-__x86_return_thunk
