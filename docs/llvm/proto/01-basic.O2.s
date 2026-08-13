	.file	"01-basic.ll"
	.text
	.globl	counter.ramp                    # -- Begin function counter.ramp
	.p2align	4
	.type	counter.ramp,@function
counter.ramp:                           # @counter.ramp
# %bb.0:                                # %AfterCoroEnd
	pushq	%rbx
	movq	%rdi, %rbx
	movq	$counter.ramp.resume, (%rdi)
	movq	$counter.ramp.destroy, 8(%rdi)
	movl	%edx, 16(%rdi)
	movl	%esi, 20(%rdi)
	movl	$.L.fmt.suspend, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movb	$0, 24(%rbx)
	movq	%rbx, %rax
	popq	%rbx
	retq
.Lfunc_end0:
	.size	counter.ramp, .Lfunc_end0-counter.ramp
                                        # -- End function
	.globl	main                            # -- Begin function main
	.p2align	4
	.type	main,@function
main:                                   # @main
# %bb.0:                                # %entry
	pushq	%rbp
	movq	%rsp, %rbp
	andq	$-32, %rsp
	subq	$288, %rsp                      # imm = 0x120
	movq	$counter.ramp.resume, (%rsp)
	movq	$counter.ramp.destroy, 8(%rsp)
	movabsq	$42949672973, %rax              # imm = 0xA0000000D
	movq	%rax, 16(%rsp)
	movl	$.L.fmt.suspend, %edi
	movl	$10, %esi
	xorl	%eax, %eax
	callq	printf@PLT
	movb	$0, 24(%rsp)
	movq	%rsp, %rdx
	movl	$.L.fmt.hdl, %edi
	movq	%rdx, %rsi
	xorl	%eax, %eax
	callq	printf@PLT
	movl	20(%rsp), %esi
	incl	%esi
	cmpl	16(%rsp), %esi
	jge	.LBB1_2
# %bb.1:                                # %CoroSuspend.i
	movl	%esi, 20(%rsp)
	movl	$.L.fmt.suspend, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movb	$0, 24(%rsp)
	jmp	.LBB1_3
.LBB1_2:                                # %cleanup.i
	movq	%rsp, %rsi
	movl	$.L.fmt.free, %edi
	xorl	%eax, %eax
	callq	printf@PLT
.LBB1_3:                                # %counter.ramp.resume.exit
	movl	20(%rsp), %esi
	incl	%esi
	cmpl	16(%rsp), %esi
	jge	.LBB1_5
# %bb.4:                                # %CoroSuspend.i11
	movl	%esi, 20(%rsp)
	movl	$.L.fmt.suspend, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movb	$0, 24(%rsp)
	jmp	.LBB1_6
.LBB1_5:                                # %cleanup.i9
	movq	%rsp, %rsi
	movl	$.L.fmt.free, %edi
	xorl	%eax, %eax
	callq	printf@PLT
.LBB1_6:                                # %counter.ramp.resume.exit14
	movl	20(%rsp), %esi
	incl	%esi
	cmpl	16(%rsp), %esi
	jge	.LBB1_8
# %bb.7:                                # %CoroSuspend.i23
	movl	%esi, 20(%rsp)
	movl	$.L.fmt.suspend, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movb	$0, 24(%rsp)
	jmp	.LBB1_9
.LBB1_8:                                # %cleanup.i21
	movq	%rsp, %rsi
	movl	$.L.fmt.free, %edi
	xorl	%eax, %eax
	callq	printf@PLT
.LBB1_9:                                # %counter.ramp.resume.exit26
	movl	20(%rsp), %esi
	movl	$.L.fmt.destroy, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movq	%rsp, %rsi
	movl	$.L.fmt.free, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	xorl	%eax, %eax
	movq	%rbp, %rsp
	popq	%rbp
	retq
.Lfunc_end1:
	.size	main, .Lfunc_end1-main
                                        # -- End function
	.p2align	4                               # -- Begin function counter.ramp.resume
	.type	counter.ramp.resume,@function
counter.ramp.resume:                    # @counter.ramp.resume
# %bb.0:                                # %resume.0
	pushq	%rbx
	movq	%rdi, %rbx
	movl	20(%rdi), %esi
	incl	%esi
	cmpl	16(%rdi), %esi
	jge	.LBB2_2
# %bb.1:                                # %CoroSuspend
	movl	%esi, 20(%rbx)
	movl	$.L.fmt.suspend, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movb	$0, 24(%rbx)
	popq	%rbx
	retq
.LBB2_2:                                # %cleanup
	movl	$.L.fmt.free, %edi
	movq	%rbx, %rsi
	xorl	%eax, %eax
	popq	%rbx
	jmp	printf@PLT                      # TAILCALL
.Lfunc_end2:
	.size	counter.ramp.resume, .Lfunc_end2-counter.ramp.resume
                                        # -- End function
	.p2align	4                               # -- Begin function counter.ramp.destroy
	.type	counter.ramp.destroy,@function
counter.ramp.destroy:                   # @counter.ramp.destroy
# %bb.0:                                # %resume.0
	pushq	%rbx
	movq	%rdi, %rbx
	movl	20(%rdi), %esi
	movl	$.L.fmt.destroy, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movl	$.L.fmt.free, %edi
	movq	%rbx, %rsi
	xorl	%eax, %eax
	popq	%rbx
	jmp	printf@PLT                      # TAILCALL
.Lfunc_end3:
	.size	counter.ramp.destroy, .Lfunc_end3-counter.ramp.destroy
                                        # -- End function
	.type	.L.fmt.suspend,@object          # @.fmt.suspend
	.section	.rodata.str1.16,"aMS",@progbits,1
	.p2align	4, 0x0
.L.fmt.suspend:
	.asciz	"[coro] suspend i=%d\n"
	.size	.L.fmt.suspend, 21

	.type	.L.fmt.destroy,@object          # @.fmt.destroy
	.p2align	4, 0x0
.L.fmt.destroy:
	.asciz	"[coro] destroy i=%d\n"
	.size	.L.fmt.destroy, 21

	.type	.L.fmt.free,@object             # @.fmt.free
	.p2align	4, 0x0
.L.fmt.free:
	.asciz	"[coro] coro.free -> %p\n"
	.size	.L.fmt.free, 24

	.type	.L.fmt.hdl,@object              # @.fmt.hdl
	.p2align	4, 0x0
.L.fmt.hdl:
	.asciz	"[main] storage=%p handle=%p\n"
	.size	.L.fmt.hdl, 29

	.section	".note.GNU-stack","",@progbits
