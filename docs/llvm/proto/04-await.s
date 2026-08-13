	.file	"04-await.ll"
	.text
	.globl	child.ramp                      # -- Begin function child.ramp
	.p2align	4
	.type	child.ramp,@function
child.ramp:                             # @child.ramp
# %bb.0:                                # %body
	pushq	%rbp
	pushq	%rbx
	pushq	%rax
	movl	%edx, %ebp
	movq	%rdi, %rbx
	movq	$child.ramp.resume, (%rdi)
	movq	$child.ramp.destroy, 8(%rdi)
	movl	%edx, 24(%rdi)
	movq	%rsi, 16(%rdi)
	movl	$0, 28(%rdi)
	movl	$0, (%rsi)
	movl	$.L.fmt.child, %edi
	xorl	%esi, %esi
	xorl	%eax, %eax
	callq	printf@PLT
	cmpl	$2, %ebp
	jl	.LBB0_2
# %bb.1:                                # %AfterCoroSuspend
	movb	$0, 32(%rbx)
	jmp	.LBB0_3
.LBB0_2:                                # %AfterCoroSuspend5
	movq	$0, (%rbx)
.LBB0_3:                                # %AfterCoroEnd
	movq	%rbx, %rax
	addq	$8, %rsp
	popq	%rbx
	popq	%rbp
	retq
.Lfunc_end0:
	.size	child.ramp, .Lfunc_end0-child.ramp
                                        # -- End function
	.globl	parent.ramp                     # -- Begin function parent.ramp
	.p2align	4
	.type	parent.ramp,@function
parent.ramp:                            # @parent.ramp
# %bb.0:                                # %PostSpill
	pushq	%rbp
	pushq	%r15
	pushq	%r14
	pushq	%rbx
	pushq	%rax
	movl	%ecx, %ebp
	movq	%rsi, %r14
	movq	%rdi, %rbx
	movq	$parent.ramp.resume, (%rdi)
	movq	$parent.ramp.destroy, 8(%rdi)
	movq	%rsi, 16(%rdi)
	movq	$child.ramp.resume, (%rsi)
	movq	$child.ramp.destroy, 8(%rsi)
	movl	%ecx, 24(%rsi)
	movq	%rdx, 16(%rsi)
	movl	$0, 28(%rsi)
	movl	$0, (%rdx)
	movl	$.L.fmt.child, %edi
	xorl	%esi, %esi
	xorl	%eax, %eax
	callq	printf@PLT
	cmpl	$2, %ebp
	jl	.LBB1_2
# %bb.1:                                # %AfterCoroSuspend.i
	movb	$0, 32(%r14)
	jmp	.LBB1_3
.LBB1_2:                                # %AfterCoroSuspend5.i
	movq	$0, (%r14)
.LBB1_3:                                # %await.loop
	movl	28(%r14), %r15d
	leal	1(%r15), %esi
	movl	%esi, 28(%r14)
	movq	16(%r14), %rax
	movl	24(%r14), %ebp
	movl	%esi, (%rax)
	movl	$.L.fmt.child, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	addl	$2, %r15d
	cmpl	%ebp, %r15d
	jge	.LBB1_4
# %bb.6:                                # %child.ramp.resume.exit
	movb	$0, 32(%r14)
	cmpq	$0, (%r14)
	je	.LBB1_5
# %bb.7:                                # %AfterCoroSuspend
	movb	$0, 24(%rbx)
	jmp	.LBB1_8
.LBB1_4:                                # %child.ramp.resume.exit.thread
	movq	$0, (%r14)
.LBB1_5:                                # %AfterCoroSuspend4
	movl	$.Lstr, %edi
	callq	puts@PLT
	movq	$0, (%rbx)
.LBB1_8:                                # %AfterCoroEnd
	movq	%rbx, %rax
	addq	$8, %rsp
	popq	%rbx
	popq	%r14
	popq	%r15
	popq	%rbp
	retq
.Lfunc_end1:
	.size	parent.ramp, .Lfunc_end1-parent.ramp
                                        # -- End function
	.globl	main                            # -- Begin function main
	.p2align	4
	.type	main,@function
main:                                   # @main
# %bb.0:                                # %entry
	pushq	%rbx
	movl	$.L.fmt.child, %edi
	xorl	%esi, %esi
	xorl	%eax, %eax
	callq	printf@PLT
	movl	$.L.fmt.child, %edi
	movl	$1, %esi
	xorl	%eax, %eax
	callq	printf@PLT
	xorl	%ebx, %ebx
	.p2align	4
.LBB2_1:                                # %drive
                                        # =>This Inner Loop Header: Depth=1
	leal	2(%rbx), %esi
	movl	$.L.fmt.child, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	incl	%ebx
	cmpl	$2, %ebx
	jb	.LBB2_1
# %bb.2:                                # %parent.ramp.resume.exit.thread
	movl	$.Lstr, %edi
	callq	puts@PLT
	movl	$.Lstr.1, %edi
	callq	puts@PLT
	xorl	%eax, %eax
	popq	%rbx
	retq
.Lfunc_end2:
	.size	main, .Lfunc_end2-main
                                        # -- End function
	.p2align	4                               # -- Begin function child.ramp.resume
	.type	child.ramp.resume,@function
child.ramp.resume:                      # @child.ramp.resume
# %bb.0:                                # %resume.0
	pushq	%rbp
	pushq	%r14
	pushq	%rbx
	movq	%rdi, %rbx
	movl	28(%rdi), %r14d
	leal	1(%r14), %esi
	movl	%esi, 28(%rdi)
	movq	16(%rdi), %rax
	movl	24(%rdi), %ebp
	movl	%esi, (%rax)
	movl	$.L.fmt.child, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	addl	$2, %r14d
	cmpl	%ebp, %r14d
	jge	.LBB3_2
# %bb.1:                                # %CoroSuspend
	movb	$0, 32(%rbx)
	jmp	.LBB3_3
.LBB3_2:                                # %AfterCoroSuspend5
	movq	$0, (%rbx)
.LBB3_3:                                # %CoroEnd
	popq	%rbx
	popq	%r14
	popq	%rbp
	retq
.Lfunc_end3:
	.size	child.ramp.resume, .Lfunc_end3-child.ramp.resume
                                        # -- End function
	.p2align	4                               # -- Begin function child.ramp.destroy
	.type	child.ramp.destroy,@function
child.ramp.destroy:                     # @child.ramp.destroy
# %bb.0:                                # %resume.entry
	retq
.Lfunc_end4:
	.size	child.ramp.destroy, .Lfunc_end4-child.ramp.destroy
                                        # -- End function
	.p2align	4                               # -- Begin function parent.ramp.resume
	.type	parent.ramp.resume,@function
parent.ramp.resume:                     # @parent.ramp.resume
# %bb.0:                                # %resume.0
	pushq	%rbp
	pushq	%r15
	pushq	%r14
	pushq	%rbx
	pushq	%rax
	movq	%rdi, %rbx
	movq	16(%rdi), %r14
	movl	28(%r14), %r15d
	leal	1(%r15), %esi
	movl	%esi, 28(%r14)
	movq	16(%r14), %rax
	movl	24(%r14), %ebp
	movl	%esi, (%rax)
	movl	$.L.fmt.child, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	addl	$2, %r15d
	cmpl	%ebp, %r15d
	jge	.LBB5_1
# %bb.3:                                # %child.ramp.resume.exit
	movb	$0, 32(%r14)
	cmpq	$0, (%r14)
	je	.LBB5_2
# %bb.4:                                # %CoroSuspend
	movb	$0, 24(%rbx)
	jmp	.LBB5_5
.LBB5_1:                                # %child.ramp.resume.exit.thread
	movq	$0, (%r14)
.LBB5_2:                                # %AfterCoroSuspend4
	movl	$.Lstr, %edi
	callq	puts@PLT
	movq	$0, (%rbx)
.LBB5_5:                                # %CoroEnd
	addq	$8, %rsp
	popq	%rbx
	popq	%r14
	popq	%r15
	popq	%rbp
	retq
.Lfunc_end5:
	.size	parent.ramp.resume, .Lfunc_end5-parent.ramp.resume
                                        # -- End function
	.p2align	4                               # -- Begin function parent.ramp.destroy
	.type	parent.ramp.destroy,@function
parent.ramp.destroy:                    # @parent.ramp.destroy
# %bb.0:                                # %resume.entry
	movl	$.Lstr.1, %edi
	jmp	puts@PLT                        # TAILCALL
.Lfunc_end6:
	.size	parent.ramp.destroy, .Lfunc_end6-parent.ramp.destroy
                                        # -- End function
	.type	.L.fmt.child,@object            # @.fmt.child
	.section	.rodata.str1.16,"aMS",@progbits,1
	.p2align	4, 0x0
.L.fmt.child:
	.asciz	"[child] produce i=%d\n"
	.size	.L.fmt.child, 22

	.type	.Lstr,@object                   # @str
	.section	.rodata.str1.1,"aMS",@progbits,1
.Lstr:
	.asciz	"[parent] child done"
	.size	.Lstr, 20

	.type	.Lstr.1,@object                 # @str.1
.Lstr.1:
	.asciz	"[parent] destroy (child too)"
	.size	.Lstr.1, 29

	.section	".note.GNU-stack","",@progbits
