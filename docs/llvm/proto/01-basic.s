	.file	"01-basic.ll"
	.text
	.globl	counter.ramp                    # -- Begin function counter.ramp
	.p2align	4
	.type	counter.ramp,@function
counter.ramp:                           # @counter.ramp
	.cfi_startproc
# %bb.0:                                # %entry
	pushq	%rbx
	.cfi_def_cfa_offset 16
	.cfi_offset %rbx, -16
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
	.cfi_def_cfa_offset 8
	retq
.Lfunc_end0:
	.size	counter.ramp, .Lfunc_end0-counter.ramp
	.cfi_endproc
                                        # -- End function
	.globl	main                            # -- Begin function main
	.p2align	4
	.type	main,@function
main:                                   # @main
	.cfi_startproc
# %bb.0:                                # %entry
	pushq	%rbp
	.cfi_def_cfa_offset 16
	.cfi_offset %rbp, -16
	movq	%rsp, %rbp
	.cfi_def_cfa_register %rbp
	pushq	%r14
	pushq	%rbx
	andq	$-32, %rsp
	subq	$256, %rsp                      # imm = 0x100
	.cfi_offset %rbx, -32
	.cfi_offset %r14, -24
	movq	%rsp, %rbx
	movq	%rbx, %rdi
	movl	$10, %esi
	movl	$13, %edx
	callq	counter.ramp@PLT
	movq	%rax, %r14
	movl	$.L.fmt.hdl, %edi
	movq	%rbx, %rsi
	movq	%rax, %rdx
	xorl	%eax, %eax
	callq	printf@PLT
	movq	%r14, %rdi
	callq	*(%r14)
	movq	%r14, %rdi
	callq	*(%r14)
	movq	%r14, %rdi
	callq	*(%r14)
	movq	%r14, %rdi
	callq	*8(%r14)
	xorl	%eax, %eax
	leaq	-16(%rbp), %rsp
	popq	%rbx
	popq	%r14
	popq	%rbp
	.cfi_def_cfa %rsp, 8
	retq
.Lfunc_end1:
	.size	main, .Lfunc_end1-main
	.cfi_endproc
                                        # -- End function
	.p2align	4                               # -- Begin function counter.ramp.resume
	.type	counter.ramp.resume,@function
counter.ramp.resume:                    # @counter.ramp.resume
	.cfi_startproc
# %bb.0:                                # %entry.resume
	pushq	%rbx
	.cfi_def_cfa_offset 16
	.cfi_offset %rbx, -16
	movq	%rdi, %rbx
	xorl	%eax, %eax
	testb	%al, %al
	jne	.LBB2_2
	.p2align	4
.LBB2_6:                                # %resume.part
                                        # =>This Inner Loop Header: Depth=1
	movl	20(%rbx), %eax
	incl	%eax
	cmpl	16(%rbx), %eax
	jge	.LBB2_4
# %bb.7:                                # %loop.from.resume.part
                                        #   in Loop: Header=BB2_6 Depth=1
	movl	20(%rbx), %esi
	incl	%esi
	movl	%esi, 20(%rbx)
	movl	$.L.fmt.suspend, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movb	$0, 24(%rbx)
	movb	$-1, %al
	testb	%al, %al
	je	.LBB2_6
.LBB2_2:                                # %resume.0.landing
	movzbl	%al, %eax
	cmpl	$1, %eax
	jne	.LBB2_5
# %bb.3:                                # %destroy.part
	movl	20(%rbx), %esi
	movl	$.L.fmt.destroy, %edi
	xorl	%eax, %eax
	callq	printf@PLT
.LBB2_4:                                # %cleanup
	movl	$.L.fmt.free, %edi
	movq	%rbx, %rsi
	xorl	%eax, %eax
	callq	printf@PLT
.LBB2_5:                                # %suspend.block
	popq	%rbx
	.cfi_def_cfa_offset 8
	retq
.Lfunc_end2:
	.size	counter.ramp.resume, .Lfunc_end2-counter.ramp.resume
	.cfi_endproc
                                        # -- End function
	.p2align	4                               # -- Begin function counter.ramp.destroy
	.type	counter.ramp.destroy,@function
counter.ramp.destroy:                   # @counter.ramp.destroy
	.cfi_startproc
# %bb.0:                                # %entry.destroy
	pushq	%rbx
	.cfi_def_cfa_offset 16
	.cfi_offset %rbx, -16
	movq	%rdi, %rbx
	movb	$1, %al
	testb	%al, %al
	jne	.LBB3_2
	.p2align	4
.LBB3_6:                                # %resume.part
                                        # =>This Inner Loop Header: Depth=1
	movl	20(%rbx), %eax
	incl	%eax
	cmpl	16(%rbx), %eax
	jge	.LBB3_4
# %bb.7:                                # %loop.from.resume.part
                                        #   in Loop: Header=BB3_6 Depth=1
	movl	20(%rbx), %esi
	incl	%esi
	movl	%esi, 20(%rbx)
	movl	$.L.fmt.suspend, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movb	$0, 24(%rbx)
	movb	$-1, %al
	testb	%al, %al
	je	.LBB3_6
.LBB3_2:                                # %resume.0.landing
	movzbl	%al, %eax
	cmpl	$1, %eax
	jne	.LBB3_5
# %bb.3:                                # %destroy.part
	movl	20(%rbx), %esi
	movl	$.L.fmt.destroy, %edi
	xorl	%eax, %eax
	callq	printf@PLT
.LBB3_4:                                # %cleanup
	movl	$.L.fmt.free, %edi
	movq	%rbx, %rsi
	xorl	%eax, %eax
	callq	printf@PLT
.LBB3_5:                                # %suspend.block
	popq	%rbx
	.cfi_def_cfa_offset 8
	retq
.Lfunc_end3:
	.size	counter.ramp.destroy, .Lfunc_end3-counter.ramp.destroy
	.cfi_endproc
                                        # -- End function
	.p2align	4                               # -- Begin function counter.ramp.cleanup
	.type	counter.ramp.cleanup,@function
counter.ramp.cleanup:                   # @counter.ramp.cleanup
	.cfi_startproc
# %bb.0:                                # %entry.cleanup
	pushq	%rbx
	.cfi_def_cfa_offset 16
	.cfi_offset %rbx, -16
	movq	%rdi, %rbx
	movb	$1, %al
	testb	%al, %al
	jne	.LBB4_2
	.p2align	4
.LBB4_6:                                # %resume.part
                                        # =>This Inner Loop Header: Depth=1
	movl	20(%rbx), %eax
	incl	%eax
	cmpl	16(%rbx), %eax
	jge	.LBB4_4
# %bb.7:                                # %loop.from.resume.part
                                        #   in Loop: Header=BB4_6 Depth=1
	movl	20(%rbx), %esi
	incl	%esi
	movl	%esi, 20(%rbx)
	movl	$.L.fmt.suspend, %edi
	xorl	%eax, %eax
	callq	printf@PLT
	movb	$0, 24(%rbx)
	movb	$-1, %al
	testb	%al, %al
	je	.LBB4_6
.LBB4_2:                                # %resume.0.landing
	movzbl	%al, %eax
	cmpl	$1, %eax
	jne	.LBB4_5
# %bb.3:                                # %destroy.part
	movl	20(%rbx), %esi
	movl	$.L.fmt.destroy, %edi
	xorl	%eax, %eax
	callq	printf@PLT
.LBB4_4:                                # %cleanup
	movl	$.L.fmt.free, %edi
	xorl	%esi, %esi
	xorl	%eax, %eax
	callq	printf@PLT
.LBB4_5:                                # %suspend.block
	popq	%rbx
	.cfi_def_cfa_offset 8
	retq
.Lfunc_end4:
	.size	counter.ramp.cleanup, .Lfunc_end4-counter.ramp.cleanup
	.cfi_endproc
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

	.type	.Lcounter.ramp.resumers,@object # @counter.ramp.resumers
	.section	.rodata,"a",@progbits
	.p2align	4, 0x0
.Lcounter.ramp.resumers:
	.quad	counter.ramp.resume
	.quad	counter.ramp.destroy
	.quad	counter.ramp.cleanup
	.size	.Lcounter.ramp.resumers, 24

	.section	".note.GNU-stack","",@progbits
