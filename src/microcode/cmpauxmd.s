# From x86-64.m4 with SHA-256 c48b0c242191aaad58ec615015ddf050306be6878870eb5a64cee2caa7e6511e (tools/gen-cmpauxmd.sh): do not edit.



























	.file	"cmpaux-x86-64.s"















































































































	.data
	.align 2













	.globl C_Stack_Pointer
	.comm C_Stack_Pointer,8

	.globl C_Frame_Pointer
	.comm C_Frame_Pointer,8

	.align 8
flonum_zero:	.double 0.0
flonum_one:	.double 1.0

	.text
	.align 2



	.globl within_c_stack
within_c_stack:
	movq	C_Stack_Pointer(%rip),%rax
	# Are we currently in C, signalled by having no saved C stack pointer?
	cmpq	$0,%rax
	# Yes: just call the function without messing with rsp.
	je		within_c_stack_from_c
	# No: we have to switch rsp to point into the C stack.
	pushq	%rbp			# Save frame pointer
	movq	%rsp,%rbp
	movq	%rax,%rsp		# Switch to C stack
	movq	$0,C_Stack_Pointer(%rip)
	pushq	$0				# Align sp to 16 bytes
	pushq	%rbp			# Save stack pointer


	subq	$32,%rsp		# Shadow space
	movq	%rcx,%rax		# arg1 (fn) -> rax
	movq	%rdx,%rcx		# arg2 (arg) -> arg1
	call		*%rax			# call fn(arg)
	addq	$32,%rsp



	.globl within_c_stack_restore
within_c_stack_restore:
	movq	%rsp,%rax		# Restore C stack ptr
	addq	$16,%rax
	movq	%rax,C_Stack_Pointer(%rip)
	popq	%rsp			# Restore stack pointer
							#   and switch back to
							#   Scheme stack
	popq	%rbp			# Restore frame pointer
	ret


	.globl within_c_stack_from_c
within_c_stack_from_c:


	movq	%rcx,%rax		# arg1 (fn) -> rax
	movq	%rdx,%rcx		# arg2 (arg) -> arg1

	jmp		*%rax			# tail-call fn(arg)



	.globl C_to_interface
C_to_interface:
	# rdi = compiled entry address
	# rsi = compiled PC
	pushq	%rbp			# Link according
	movq	%rsp,%rbp		#  to C's conventions
	pushq	%rbx			# Save callee-saves
	pushq	%r12			#  registers
	pushq	%r13
	pushq	%r14
	pushq	%r15


	# Entry ptr and pc already arrive in rcx and rdx.  Also save the
	# registers that only the Microsoft convention makes callee-saves:
	# rsi, rdi and xmm6-xmm15.  168 = 10 * 16 + 8 keeps rsp aligned.
	pushq	%rsi
	pushq	%rdi
	subq	$168,%rsp
	movaps		%xmm6,0(%rsp)
	movaps		%xmm7,16(%rsp)
	movaps		%xmm8,32(%rsp)
	movaps		%xmm9,48(%rsp)
	movaps		%xmm10,64(%rsp)
	movaps		%xmm11,80(%rsp)
	movaps		%xmm12,96(%rsp)
	movaps		%xmm13,112(%rsp)
	movaps		%xmm14,128(%rsp)
	movaps		%xmm15,144(%rsp)

							# Preserve frame ptr
	movq	%rbp,C_Frame_Pointer(%rip)
							# Preserve stack ptr
	movq	%rsp,C_Stack_Pointer(%rip)
	jmp	interface_to_scheme


	.globl asm_trampoline_to_interface
asm_trampoline_to_interface:

	.globl trampoline_to_interface
trampoline_to_interface:
	addq	$16,%rcx		# trampoline storage
	movq	%rcx,%rbx		# argument in rbx
	jmp	scheme_to_interface


	.globl asm_scheme_to_interface_call
asm_scheme_to_interface_call:

	.globl scheme_to_interface_call
scheme_to_interface_call:
	popq	%rbx			# pop untagged ret addr

	.globl scheme_to_interface_reentry
scheme_to_interface_reentry:



	.globl asm_scheme_to_interface
asm_scheme_to_interface:

	.globl scheme_to_interface
scheme_to_interface:
	movq	%rax,16(%rsi) # Save value
	movq	%rsp,stack_pointer(%rip)
	movq	%rdi,Free(%rip)
	movq	C_Stack_Pointer(%rip),%rsp
	movq	C_Frame_Pointer(%rip),%rbp

	# Signal to within_c_stack that we are now in C land.
	movq	$0,C_Stack_Pointer(%rip)

	subq	$32,%rsp	# alloc struct return;
						# preserve 16-byte alignment

	# Microsoft x64 call: utility (struct=rcx, rbx->rdx, rdx->r8,
	# rcx->r9, r8->[rsp+32]), with 32 bytes of shadow space.  Load
	# the utility before r9 (the utility number) is overwritten.
	movq	%rsp,%r10		# struct address
	leaq	utility_table(%rip),%r11
	andq	$0xff,%r9
	movq	(%r11,%r9,8),%rax
	subq	$48,%rsp		# shadow + arg 5 + pad
	movq	%r8,32(%rsp)	# fourth arg -> arg 5
	movq	%rcx,%r9		# third arg -> arg 4
	movq	%rdx,%r8		# second arg -> arg 3
	movq	%rbx,%rdx		# first arg -> arg 2
	movq	%r10,%rcx		# struct -> arg 1
	call		*%rax
	addq	$48,%rsp




	.globl scheme_to_interface_return
scheme_to_interface_return:
	# pop utility_result_t contents
	popq	%rax		# interface_dispatch
	popq	%rcx		# interp code / compiled ptr
	popq	%rdx		# interp garbage / compiled pc
	addq	$8,%rsp	# pop alignment padding
	jmp		*%rax		# Invoke handler


	.globl interface_to_scheme
interface_to_scheme:
	# rax = interface_to_scheme [??? -- not referred to]
	# rcx = compiled entry/return address, needed by compiled code
	# rdx = compiled PC, or interface_to_scheme_return
	leaq	Registers(%rip),%rsi
	movq	Free(%rip),%rdi	# Free pointer = %rdi
	movq	16(%rsi),%rax # Value/dynamic link
	# Restore the C stack pointer, which we zeroed back in
	# scheme_to_interface, for within_c_stack.
	# Restore the C frame pointer too; the interface may have called
	# Re_Enter_Interpreter which probably clobbered both.
	movq	%rsp,C_Stack_Pointer(%rip)
	movq	stack_pointer(%rip),%rsp
	movq	%rbp,C_Frame_Pointer(%rip)
	movq	$0x3ffffffffffffff,%rbp	# = %rbp
	movq	%rax,%r8		# Preserve if used
	andq	%rbp,%r8		# Restore potential dynamic link
	movq	%r8,32(%rsi)
	jmp	*%rdx			# Invoke entry or handler


	.globl interface_to_scheme_return
interface_to_scheme_return:
	# rcx = compiled return address
	pushq	%rcx
	ret					# Invoke return




	.globl interface_to_C
interface_to_C:
	# rax = interface_to_scheme
	# rcx = interpreter code
	# rdx = garbage
	movq	%rcx,%rax		# Set up result

	movaps		0(%rsp),%xmm6
	movaps		16(%rsp),%xmm7
	movaps		32(%rsp),%xmm8
	movaps		48(%rsp),%xmm9
	movaps		64(%rsp),%xmm10
	movaps		80(%rsp),%xmm11
	movaps		96(%rsp),%xmm12
	movaps		112(%rsp),%xmm13
	movaps		128(%rsp),%xmm14
	movaps		144(%rsp),%xmm15
	addq	$168,%rsp
	popq	%rdi
	popq	%rsi

	# We need a dummy register for the POP (which is three bytes
	# shorter than ADD $8,RSP); since we are about to pop into r15
	# anyway, we may as well use that.

	popq	%r15			# Restore callee-saves
	popq	%r14			#  registers
	popq	%r13
	popq	%r12
	popq	%rbx
	leave
	ret









	.globl asm_interrupt_procedure
asm_interrupt_procedure:
	movb	$0x1a,%r9b
	jmp	scheme_to_interface

	.globl asm_interrupt_continuation
asm_interrupt_continuation:
	movb	$0x1b,%r9b
	jmp	scheme_to_interface

	.globl asm_interrupt_closure
asm_interrupt_closure:
	movb	$0x18,%r9b
	jmp	scheme_to_interface

	.globl asm_interrupt_continuation_2
asm_interrupt_continuation_2:
	movb	$0x3b,%r9b
	jmp	scheme_to_interface


	.globl asm_interrupt_dlink
asm_interrupt_dlink:
	movq	32(%rsi),%rdx
	movb	$0x19,%r9b
	jmp	scheme_to_interface_reentry

	.align 2

	.globl asm_primitive_apply
asm_primitive_apply:
	movb	$0x12,%r9b
	jmp	scheme_to_interface

	.globl asm_primitive_lexpr_apply
asm_primitive_lexpr_apply:
	movb	$0x13,%r9b
	jmp	scheme_to_interface

	.globl asm_error
asm_error:
	movb	$0x15,%r9b
	jmp	scheme_to_interface

	.globl asm_link
asm_link:
	movb	$0x17,%r9b
	jmp	scheme_to_interface_call

	.globl asm_assignment_trap
asm_assignment_trap:
	movb	$0x1d,%r9b
	jmp	scheme_to_interface_call

	.globl asm_reference_trap
asm_reference_trap:
	movb	$0x1f,%r9b
	jmp	scheme_to_interface_call

	.globl asm_safe_reference_trap
asm_safe_reference_trap:
	movb	$0x20,%r9b
	jmp	scheme_to_interface_call

	.globl asm_primitive_error
asm_primitive_error:
	movb	$0x36,%r9b
	jmp	scheme_to_interface_call



	.align 2

	.globl asm_apply_setup
asm_apply_setup:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_apply_setup_fail
	# We now have a compiled entry, so it is safe to compute the
	# PC.  Do that first, because it sets flags, which are used by
	# the caller.
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	# Now check the frame size.  The caller will test the flags
	# again for another conditional jump.
	movsbq	-12(%rcx),%r9	# Extract frame size
	cmpq	%r9,%rdx		# Compare to nargs+1
	jne	asm_apply_setup_fail
	ret

asm_apply_setup_fail:
	# Load the fallback address into rax, where compiled code will
	# jump.
	leaq	asm_sc_apply_generic(%rip),%rax
	ret



	.align 2

	.globl asm_apply_setup_size_1
asm_apply_setup_size_1:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_apply_setup_size_1_fail
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	cmpb	$1,-12(%rcx)	# Compare frame size
	jne	asm_apply_setup_size_1_fail		# to nargs+1
	ret

asm_apply_setup_size_1_fail:
	leaq	asm_sc_apply_generic(%rip),%rax
	movq	$0x1,%rdx
	ret
	.align 2

	.globl asm_apply_setup_size_2
asm_apply_setup_size_2:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_apply_setup_size_2_fail
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	cmpb	$2,-12(%rcx)	# Compare frame size
	jne	asm_apply_setup_size_2_fail		# to nargs+1
	ret

asm_apply_setup_size_2_fail:
	leaq	asm_sc_apply_generic(%rip),%rax
	movq	$0x2,%rdx
	ret
	.align 2

	.globl asm_apply_setup_size_3
asm_apply_setup_size_3:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_apply_setup_size_3_fail
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	cmpb	$3,-12(%rcx)	# Compare frame size
	jne	asm_apply_setup_size_3_fail		# to nargs+1
	ret

asm_apply_setup_size_3_fail:
	leaq	asm_sc_apply_generic(%rip),%rax
	movq	$0x3,%rdx
	ret
	.align 2

	.globl asm_apply_setup_size_4
asm_apply_setup_size_4:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_apply_setup_size_4_fail
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	cmpb	$4,-12(%rcx)	# Compare frame size
	jne	asm_apply_setup_size_4_fail		# to nargs+1
	ret

asm_apply_setup_size_4_fail:
	leaq	asm_sc_apply_generic(%rip),%rax
	movq	$0x4,%rdx
	ret
	.align 2

	.globl asm_apply_setup_size_5
asm_apply_setup_size_5:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_apply_setup_size_5_fail
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	cmpb	$5,-12(%rcx)	# Compare frame size
	jne	asm_apply_setup_size_5_fail		# to nargs+1
	ret

asm_apply_setup_size_5_fail:
	leaq	asm_sc_apply_generic(%rip),%rax
	movq	$0x5,%rdx
	ret
	.align 2

	.globl asm_apply_setup_size_6
asm_apply_setup_size_6:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_apply_setup_size_6_fail
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	cmpb	$6,-12(%rcx)	# Compare frame size
	jne	asm_apply_setup_size_6_fail		# to nargs+1
	ret

asm_apply_setup_size_6_fail:
	leaq	asm_sc_apply_generic(%rip),%rax
	movq	$0x6,%rdx
	ret
	.align 2

	.globl asm_apply_setup_size_7
asm_apply_setup_size_7:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_apply_setup_size_7_fail
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	cmpb	$7,-12(%rcx)	# Compare frame size
	jne	asm_apply_setup_size_7_fail		# to nargs+1
	ret

asm_apply_setup_size_7_fail:
	leaq	asm_sc_apply_generic(%rip),%rax
	movq	$0x7,%rdx
	ret
	.align 2

	.globl asm_apply_setup_size_8
asm_apply_setup_size_8:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_apply_setup_size_8_fail
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	cmpb	$8,-12(%rcx)	# Compare frame size
	jne	asm_apply_setup_size_8_fail		# to nargs+1
	ret

asm_apply_setup_size_8_fail:
	leaq	asm_sc_apply_generic(%rip),%rax
	movq	$0x8,%rdx
	ret

	.align 2

	.globl asm_sc_apply
asm_sc_apply:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_sc_apply_generic
	movsbq	-12(%rcx),%rax	# Extract frame size
	cmpq	%rax,%rdx		# Compare to nargs+1
	jne	asm_sc_apply_generic
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	jmp	*%rax			# Invoke entry


	.globl asm_sc_apply_generic
asm_sc_apply_generic:
	movb	$0x14,%r9b
	jmp	scheme_to_interface



	.align 2

	.globl asm_sc_apply_size_1
asm_sc_apply_size_1:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_sc_apply_generic_1
	cmpb	$1,-12(%rcx)	# Compare frame size
	jne	asm_sc_apply_generic_1			# to nargs+1
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	jmp	*%rax			# Invoke entry

asm_sc_apply_generic_1:
	movq	$1,%rdx
	movb	$0x14,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_sc_apply_size_2
asm_sc_apply_size_2:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_sc_apply_generic_2
	cmpb	$2,-12(%rcx)	# Compare frame size
	jne	asm_sc_apply_generic_2			# to nargs+1
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	jmp	*%rax			# Invoke entry

asm_sc_apply_generic_2:
	movq	$2,%rdx
	movb	$0x14,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_sc_apply_size_3
asm_sc_apply_size_3:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_sc_apply_generic_3
	cmpb	$3,-12(%rcx)	# Compare frame size
	jne	asm_sc_apply_generic_3			# to nargs+1
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	jmp	*%rax			# Invoke entry

asm_sc_apply_generic_3:
	movq	$3,%rdx
	movb	$0x14,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_sc_apply_size_4
asm_sc_apply_size_4:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_sc_apply_generic_4
	cmpb	$4,-12(%rcx)	# Compare frame size
	jne	asm_sc_apply_generic_4			# to nargs+1
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	jmp	*%rax			# Invoke entry

asm_sc_apply_generic_4:
	movq	$4,%rdx
	movb	$0x14,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_sc_apply_size_5
asm_sc_apply_size_5:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_sc_apply_generic_5
	cmpb	$5,-12(%rcx)	# Compare frame size
	jne	asm_sc_apply_generic_5			# to nargs+1
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	jmp	*%rax			# Invoke entry

asm_sc_apply_generic_5:
	movq	$5,%rdx
	movb	$0x14,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_sc_apply_size_6
asm_sc_apply_size_6:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_sc_apply_generic_6
	cmpb	$6,-12(%rcx)	# Compare frame size
	jne	asm_sc_apply_generic_6			# to nargs+1
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	jmp	*%rax			# Invoke entry

asm_sc_apply_generic_6:
	movq	$6,%rdx
	movb	$0x14,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_sc_apply_size_7
asm_sc_apply_size_7:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_sc_apply_generic_7
	cmpb	$7,-12(%rcx)	# Compare frame size
	jne	asm_sc_apply_generic_7			# to nargs+1
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	jmp	*%rax			# Invoke entry

asm_sc_apply_generic_7:
	movq	$7,%rdx
	movb	$0x14,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_sc_apply_size_8
asm_sc_apply_size_8:
	movq	%rbx,%rax		# Copy for type code
	movq	%rbx,%rcx		# Copy for address
	shrq	$58,%rax	# Select type code
	andq	%rbp,%rcx		# Select datum
	cmpb	$40,%al
	jne	asm_sc_apply_generic_8
	cmpb	$8,-12(%rcx)	# Compare frame size
	jne	asm_sc_apply_generic_8			# to nargs+1
	movq	-8(%rcx),%rax	# rax := PC offset
	addq	%rcx,%rax		# rax := PC
	jmp	*%rax			# Invoke entry

asm_sc_apply_generic_8:
	movq	$8,%rdx
	movb	$0x14,%r9b
	jmp	scheme_to_interface



	.globl asm_set_interrupt_enables
asm_set_interrupt_enables:
	# stack: untagged return address
	# rax = return value, must preserve
	# rdx = tagged interrupt mask on entry, garbage on exit
	# rcx = temp

	# Mask off tag and other crud and set the interpreter register.
	andq	$0xffff,%rdx
	movq	%rdx,8(%rsi)

	# This logic more or less follows COMPILER_SETUP_INTERRUPT.


	.globl set_interrupt_enables_determine_memtop
set_interrupt_enables_determine_memtop:
	# Set memtop:
	# (a) to 0 if there's an interrupt pending,
	# (b) to heap_end if GC is disabled, or
	# (c) to heap_alloc_limit if GC is enabled.
	# Forward branches for (a) or (b) so they are statically
	# predicted not-taken.
	testq	96(%rsi),%rdx
	jnz	set_interrupt_enables_pending_interrupt
	testq	$0x4,%rdx
	jz	set_interrupt_enables_no_gc
	movq	heap_alloc_limit(%rip),%rcx

	.globl set_interrupt_enables_memtop
set_interrupt_enables_memtop:
	movq	%rcx,0(%rsi)


	.globl set_interrupt_enables_determine_stack_guard
set_interrupt_enables_determine_stack_guard:
	# Set stack guard register:
	# (a) to stack_start, if stack overflow interrupt is blocked, or
	# (b) to stack_guard, if stack overflow interrupt is allowed.
	testq	$0x1,%rdx
	jz	set_interrupt_enables_no_stackoverflow
	movq	stack_guard(%rip),%rcx

	.globl set_interrupt_enables_stack_guard
set_interrupt_enables_stack_guard:
	movq	%rcx,88(%rsi)

	# All set!
	ret


	.globl set_interrupt_enables_pending_interrupt
set_interrupt_enables_pending_interrupt:
	movq	memory_block_start(%rip),%rcx
	jmp	set_interrupt_enables_memtop


	.globl set_interrupt_enables_no_gc
set_interrupt_enables_no_gc:
	movq	heap_end(%rip),%rcx
	jmp	set_interrupt_enables_memtop


	.globl set_interrupt_enables_no_stackoverflow
set_interrupt_enables_no_stackoverflow:
	movq	stack_start(%rip),%rcx
	jmp	set_interrupt_enables_stack_guard



	.align 2
asm_generic_return_rax:
	andq	%rbp,(%rsp)
	ret					# Invoke return

	.align 2
asm_generic_fixnum_result:
	orb	$26,%al
	rorq	$6,%rax
	jmp	asm_generic_return_rax

	.align 2
asm_generic_flonum_result:
	movq	$0x9c00000000000001,%rcx
	movq	%rcx,(%rdi)
	movsd		%xmm0,8(%rdi)
	movq	$0x1800000000000000,%rax
	orq	%rdi,%rax
	leaq	16(%rdi),%rdi
	jmp	asm_generic_return_rax

	.align 2
asm_generic_return_sharp_t:
	movq	$0x2000000000000000,%rax
	jmp	asm_generic_return_rax

	.align 2
asm_generic_return_sharp_f:
	movq	$0x0000000000000000,%rax
	jmp	asm_generic_return_rax













	.globl asm_generic_divide
asm_generic_divide:
	popq	%rdx
	popq	%rbx
	# We want to divide rdx by rbx.  First put the numerator's tag
	# in al and the denominator's tag in cl.
	movq	%rdx,%rax
	movq	%rbx,%rcx
	shrq	$58,%rax
	shrq	$58,%rcx
	cmpb	$26,%al
	je	asm_generic_divide_fix
	cmpb	$6,%al
	jne	asm_generic_divide_fail
	cmpb	$6,%cl
	je	asm_generic_divide_flo_by_flo
	cmpb	$26,%cl
	jne	asm_generic_divide_fail

asm_generic_divide_flo_by_fix:
	# Numerator (rdx) is a flonum, denominator (rbx) is a fixnum.
	movq	%rbx,%rcx
	shlq	$6,%rcx
	# Division by zero -- bail.
	jz	asm_generic_divide_fail
	andq	%rbp,%rdx
	sarq	$6,%rcx
	movsd		8(%rdx),%xmm0
	cvtsi2sdq	%rcx,%xmm1
	divsd		%xmm1,%xmm0
	jmp	asm_generic_flonum_result

asm_generic_divide_fix:
	cmpb	$6,%cl
	jne asm_generic_divide_fail

asm_generic_divide_fix_by_flo:
	# Numerator (rdx) is a fixnum, denominator (rbx) is a flonum.
	movq	%rbx,%rax
	andq	%rbp,%rax
	movq	%rdx,%rcx
	movsd		8(%rax),%xmm1
	shlq	$6,%rcx
	jz	asm_generic_divide_zero_by_flo
	sarq	$6,%rcx
	cvtsi2sdq	%rcx,%xmm0
	divsd		%xmm1,%xmm0
	jmp	asm_generic_flonum_result

asm_generic_divide_zero_by_flo:
	# rcx contains zero, representing a numerator exactly zero.
	# Defer division of 0 by 0.0 or NaN; otherwise, yield exactly
	# zero.
	cvtsi2sdq	%rcx,%xmm0
	ucomisd		%xmm1,%xmm0
	jp	asm_generic_divide_fail
	je	asm_generic_divide_fail
	movq	$0x6800000000000000,%rax
	jmp	asm_generic_return_rax

asm_generic_divide_flo_by_flo:
	# Numerator (rdx) and denominator (rbx) are both flonums.
	movq	%rdx,%rax
	movq	%rbx,%rcx
	andq	%rbp,%rax
	andq	%rbp,%rcx
	movsd		8(%rax),%xmm0
	movsd		8(%rcx),%xmm1
	ucomisd		flonum_zero(%rip),%xmm1
	jp	asm_generic_divide_fail
	je	asm_generic_divide_fail
	divsd		%xmm1,%xmm0
	jmp	asm_generic_flonum_result

asm_generic_divide_fail:
	pushq	%rbx
	pushq	%rdx
	movb	$0x23,%r9b
	jmp	scheme_to_interface

	.align 2

	.globl asm_generic_decrement
asm_generic_decrement:
	popq	%rdx
	movq	%rdx,%rax
	shrq	$58,%rax
	cmpb	$26,%al
	je	asm_generic_decrement_fix
	cmpb	$6,%al
	jne	asm_generic_decrement_fail

asm_generic_decrement_flo:
	andq	%rbp,%rdx
	movsd		8(%rdx),%xmm0
	subsd		flonum_one(%rip),%xmm0
	jmp	asm_generic_flonum_result

asm_generic_decrement_fix:
	movq	%rdx,%rax
	shlq	$6,%rax
	subq	$64,%rax
	jno	asm_generic_fixnum_result

asm_generic_decrement_fail:
	pushq	%rdx
	movb	$0x22,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_generic_increment
asm_generic_increment:
	popq	%rdx
	movq	%rdx,%rax
	shrq	$58,%rax
	cmpb	$26,%al
	je	asm_generic_increment_fix
	cmpb	$6,%al
	jne	asm_generic_increment_fail

asm_generic_increment_flo:
	andq	%rbp,%rdx
	movsd		8(%rdx),%xmm0
	addsd		flonum_one(%rip),%xmm0
	jmp	asm_generic_flonum_result

asm_generic_increment_fix:
	movq	%rdx,%rax
	shlq	$6,%rax
	addq	$64,%rax
	jno	asm_generic_fixnum_result

asm_generic_increment_fail:
	pushq	%rdx
	movb	$0x26,%r9b
	jmp	scheme_to_interface

	.align 2

	.globl asm_generic_negative
asm_generic_negative:
	popq	%rdx
	movq	%rdx,%rax
	shrq	$58,%rax
	cmpb	$26,%al
	je	asm_generic_negative_fix
	cmpb	$6,%al
	jne	asm_generic_negative_fail

asm_generic_negative_flo:
	andq	%rbp,%rdx
	movsd		8(%rdx),%xmm0
	ucomisd		flonum_zero(%rip),%xmm0
	jb	asm_generic_return_sharp_t
	jmp	asm_generic_return_sharp_f

asm_generic_negative_fix:
	movq	%rdx,%rax
	shlq	$6,%rax
	cmpq	$0,%rax
	jl	asm_generic_return_sharp_t
	jmp	asm_generic_return_sharp_f

asm_generic_negative_fail:
	pushq	%rdx
	movb	$0x2a,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_generic_positive
asm_generic_positive:
	popq	%rdx
	movq	%rdx,%rax
	shrq	$58,%rax
	cmpb	$26,%al
	je	asm_generic_positive_fix
	cmpb	$6,%al
	jne	asm_generic_positive_fail

asm_generic_positive_flo:
	andq	%rbp,%rdx
	movsd		8(%rdx),%xmm0
	ucomisd		flonum_zero(%rip),%xmm0
	ja	asm_generic_return_sharp_t
	jmp	asm_generic_return_sharp_f

asm_generic_positive_fix:
	movq	%rdx,%rax
	shlq	$6,%rax
	cmpq	$0,%rax
	jg	asm_generic_return_sharp_t
	jmp	asm_generic_return_sharp_f

asm_generic_positive_fail:
	pushq	%rdx
	movb	$0x2c,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_generic_zero
asm_generic_zero:
	popq	%rdx
	movq	%rdx,%rax
	shrq	$58,%rax
	cmpb	$26,%al
	je	asm_generic_zero_fix
	cmpb	$6,%al
	jne	asm_generic_zero_fail

asm_generic_zero_flo:
	andq	%rbp,%rdx
	movsd		8(%rdx),%xmm0
	ucomisd		flonum_zero(%rip),%xmm0
	je	asm_generic_return_sharp_t
	jmp	asm_generic_return_sharp_f

asm_generic_zero_fix:
	movq	%rdx,%rax
	shlq	$6,%rax
	cmpq	$0,%rax
	je	asm_generic_return_sharp_t
	jmp	asm_generic_return_sharp_f

asm_generic_zero_fail:
	pushq	%rdx
	movb	$0x2d,%r9b
	jmp	scheme_to_interface

	.align 2

	.globl asm_generic_add
asm_generic_add:
	popq	%rdx
	popq	%rbx
	movq	%rdx,%rax
	movq	%rbx,%rcx
	shrq	$58,%rax
	shrq	$58,%rcx
	cmpb	%al,%cl
	jne	asm_generic_add_fail
	cmpb	$26,%al
	je	asm_generic_add_fix
	cmpb	$6,%al
	jne	asm_generic_add_fail

asm_generic_add_flo:
	andq	%rbp,%rdx
	andq	%rbp,%rbx
	movsd		8(%rdx),%xmm0
	addsd		8(%rbx),%xmm0
	jmp	asm_generic_flonum_result

asm_generic_add_fix:
	movq	%rdx,%rax
	movq	%rbx,%rcx
	shlq	$6,%rax						# Set up rax.
	shlq	$6,%rcx
	addq	%rcx,%rax		# subq
	jno	asm_generic_fixnum_result

asm_generic_add_fail:
	pushq	%rbx
	pushq	%rdx
	movb	$0x2b,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_generic_subtract
asm_generic_subtract:
	popq	%rdx
	popq	%rbx
	movq	%rdx,%rax
	movq	%rbx,%rcx
	shrq	$58,%rax
	shrq	$58,%rcx
	cmpb	%al,%cl
	jne	asm_generic_subtract_fail
	cmpb	$26,%al
	je	asm_generic_subtract_fix
	cmpb	$6,%al
	jne	asm_generic_subtract_fail

asm_generic_subtract_flo:
	andq	%rbp,%rdx
	andq	%rbp,%rbx
	movsd		8(%rdx),%xmm0
	subsd		8(%rbx),%xmm0
	jmp	asm_generic_flonum_result

asm_generic_subtract_fix:
	movq	%rdx,%rax
	movq	%rbx,%rcx
	shlq	$6,%rax						# Set up rax.
	shlq	$6,%rcx
	subq	%rcx,%rax		# subq
	jno	asm_generic_fixnum_result

asm_generic_subtract_fail:
	pushq	%rbx
	pushq	%rdx
	movb	$0x28,%r9b
	jmp	scheme_to_interface

	.align 2

	.globl asm_generic_multiply
asm_generic_multiply:
	popq	%rdx
	popq	%rbx
	movq	%rdx,%rax
	movq	%rbx,%rcx
	shrq	$58,%rax
	shrq	$58,%rcx
	cmpb	%al,%cl
	jne	asm_generic_multiply_fail
	cmpb	$26,%al
	je	asm_generic_multiply_fix
	cmpb	$6,%al
	jne	asm_generic_multiply_fail

asm_generic_multiply_flo:
	andq	%rbp,%rdx
	andq	%rbp,%rbx
	movsd		8(%rdx),%xmm0
	mulsd		8(%rbx),%xmm0
	jmp	asm_generic_flonum_result

asm_generic_multiply_fix:
	movq	%rdx,%rax
	movq	%rbx,%rcx
	andq	%rbp,%rax						# Set up rax.
	shlq	$6,%rcx
	imulq	%rcx,%rax		# subq
	jno	asm_generic_fixnum_result

asm_generic_multiply_fail:
	pushq	%rbx
	pushq	%rdx
	movb	$0x29,%r9b
	jmp	scheme_to_interface

	.align 2

	.globl asm_generic_equal
asm_generic_equal:
	popq	%rdx
	popq	%rbx
	movq	%rdx,%rax
	movq	%rbx,%rcx
	shrq	$58,%rax
	shrq	$58,%rcx
	cmpb	%al,%cl
	jne	asm_generic_equal_fail
	cmpb	$26,%al
	je	asm_generic_equal_fix
	cmpb	$6,%al
	jne	asm_generic_equal_fail

asm_generic_equal_flo:
	andq	%rbp,%rdx
	andq	%rbp,%rbx
	movsd		8(%rdx),%xmm0
	ucomisd		8(%rbx),%xmm0
	# ucomisd sets the parity bit if the operands are incomparable,
	# i.e. either one is NaN; in that case, return #F.  Otherwise,
	# return #T if je is met, or #F otherwise.
	jp	asm_generic_return_sharp_f
	je	asm_generic_return_sharp_t
	jmp	asm_generic_return_sharp_f

asm_generic_equal_fix:
	shlq	$6,%rdx
	shlq	$6,%rbx
	cmpq	%rbx,%rdx
	je	asm_generic_return_sharp_t	
	jmp	asm_generic_return_sharp_f

asm_generic_equal_fail:
	pushq	%rbx
	pushq	%rdx
	movb	$0x24,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_generic_greater
asm_generic_greater:
	popq	%rdx
	popq	%rbx
	movq	%rdx,%rax
	movq	%rbx,%rcx
	shrq	$58,%rax
	shrq	$58,%rcx
	cmpb	%al,%cl
	jne	asm_generic_greater_fail
	cmpb	$26,%al
	je	asm_generic_greater_fix
	cmpb	$6,%al
	jne	asm_generic_greater_fail

asm_generic_greater_flo:
	andq	%rbp,%rdx
	andq	%rbp,%rbx
	movsd		8(%rdx),%xmm0
	ucomisd		8(%rbx),%xmm0
	# ucomisd sets the parity bit if the operands are incomparable,
	# i.e. either one is NaN; in that case, return #F.  Otherwise,
	# return #T if ja is met, or #F otherwise.
	jp	asm_generic_return_sharp_f
	ja	asm_generic_return_sharp_t
	jmp	asm_generic_return_sharp_f

asm_generic_greater_fix:
	shlq	$6,%rdx
	shlq	$6,%rbx
	cmpq	%rbx,%rdx
	jg	asm_generic_return_sharp_t	
	jmp	asm_generic_return_sharp_f

asm_generic_greater_fail:
	pushq	%rbx
	pushq	%rdx
	movb	$0x25,%r9b
	jmp	scheme_to_interface
	.align 2

	.globl asm_generic_less
asm_generic_less:
	popq	%rdx
	popq	%rbx
	movq	%rdx,%rax
	movq	%rbx,%rcx
	shrq	$58,%rax
	shrq	$58,%rcx
	cmpb	%al,%cl
	jne	asm_generic_less_fail
	cmpb	$26,%al
	je	asm_generic_less_fix
	cmpb	$6,%al
	jne	asm_generic_less_fail

asm_generic_less_flo:
	andq	%rbp,%rdx
	andq	%rbp,%rbx
	movsd		8(%rdx),%xmm0
	ucomisd		8(%rbx),%xmm0
	# ucomisd sets the parity bit if the operands are incomparable,
	# i.e. either one is NaN; in that case, return #F.  Otherwise,
	# return #T if jb is met, or #F otherwise.
	jp	asm_generic_return_sharp_f
	jb	asm_generic_return_sharp_t
	jmp	asm_generic_return_sharp_f

asm_generic_less_fix:
	shlq	$6,%rdx
	shlq	$6,%rbx
	cmpq	%rbx,%rdx
	jl	asm_generic_return_sharp_t	
	jmp	asm_generic_return_sharp_f

asm_generic_less_fail:
	pushq	%rbx
	pushq	%rdx
	movb	$0x27,%r9b
	jmp	scheme_to_interface


	.globl asm_generic_quotient
asm_generic_quotient:
	movb	$0x37,%r9b
	jmp	scheme_to_interface

	.globl asm_generic_remainder
asm_generic_remainder:
	movb	$0x38,%r9b
	jmp	scheme_to_interface

	.globl asm_generic_modulo
asm_generic_modulo:
	movb	$0x39,%r9b
	jmp	scheme_to_interface



	.globl asm_fixnum_shift
asm_fixnum_shift:
	sarq	$6,%rcx
	js	asm_fixnum_shift_negative

asm_fixnum_lsh:
	cmpq	$58,%rcx
	jge	asm_fixnum_lsh_overflow
	shlq	%cl,%rax
	ret

asm_fixnum_lsh_overflow:
	xorq	%rax,%rax
	ret

asm_fixnum_shift_negative:
	negq	%rcx

asm_fixnum_rsh:
	cmpq	$58,%rcx
	jge	asm_fixnum_rsh_overflow
	sarq	%cl,%rax

	# Turn rax back into a detagged fixnum by zeroing the low six
	# bits.  We shift right/left rather than ANDing with
	# IMM_DETAGGED_FIXNUM_MINUS_ONE because the latter is too large
	# for an immediate operand of AND and there are no scratch
	# registers available to us right now.
	sarq	$6,%rax
	salq	$6,%rax
	ret

asm_fixnum_rsh_overflow:
	cmpq	$0,%rax
	js	asm_fixnum_rsh_overflow_negative

asm_fixnum_rsh_overflow_nonnegative:
	xorq	%rax,%rax
	ret

asm_fixnum_rsh_overflow_negative:
	movq	$0xffffffffffffffc0,%rax
	ret


	.globl sse_read_mxcsr
sse_read_mxcsr:
	enter		$8,$0
	stmxcsr		(%rsp)
	movl	(%rsp),%eax
	leave
	ret


	.globl sse_write_mxcsr
sse_write_mxcsr:
	enter		$8,$0
	movl	%ecx,(%rsp)
	ldmxcsr		(%rsp)
	leave
	ret


	.globl x87_clear_exceptions
x87_clear_exceptions:
	fnclex
	ret


	.globl x87_trap_exceptions
x87_trap_exceptions:
	fwait
	ret


	.globl x87_read_control_word
x87_read_control_word:
	enter		$4,$0
	fnstcw		(%rsp)
	movw	(%rsp),%ax
	leave
	ret


	.globl x87_write_control_word
x87_write_control_word:
	enter		$4,$0
	movw	%cx,(%rsp)
	fldcw		(%rsp)
	leave
	ret


	.globl x87_read_status_word
x87_read_status_word:
	enter		$4,$0
	fnstsw		(%rsp)
	movw	(%rsp),%ax
	leave
	ret


	.globl x87_read_environment
x87_read_environment:
	fnstenv		(%rcx)
	# fnstenv masks all exceptions (go figure), so we must load
	# the control word back in order to undo that.
	fldcw		(%rcx)
	ret


	.globl x87_write_environment
x87_write_environment:
	fldenv		(%rcx)
	ret






