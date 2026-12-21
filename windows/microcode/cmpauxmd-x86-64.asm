; The x86-64 assembly interface for MASM (ml64), translated
; from cmpauxmd-x86-64.s by windows/tools/gas-to-masm.py:
; do not edit.  See src/microcode/cmpauxmd/x86-64.m4.

option casemap:none

extrn Free:qword
extrn Registers:qword
extrn heap_alloc_limit:qword
extrn heap_end:qword
extrn memory_block_start:qword
extrn stack_guard:qword
extrn stack_pointer:qword
extrn stack_start:qword
extrn utility_table:qword

public C_Stack_Pointer
public C_Frame_Pointer
public within_c_stack
public within_c_stack_restore
public within_c_stack_from_c
public C_to_interface
public asm_trampoline_to_interface
public trampoline_to_interface
public asm_scheme_to_interface_call
public scheme_to_interface_call
public scheme_to_interface_reentry
public asm_scheme_to_interface
public scheme_to_interface
public scheme_to_interface_return
public interface_to_scheme
public interface_to_scheme_return
public interface_to_C
public asm_interrupt_procedure
public asm_interrupt_continuation
public asm_interrupt_closure
public asm_interrupt_continuation_2
public asm_interrupt_dlink
public asm_primitive_apply
public asm_primitive_lexpr_apply
public asm_error
public asm_link
public asm_assignment_trap
public asm_reference_trap
public asm_safe_reference_trap
public asm_primitive_error
public asm_apply_setup
public asm_apply_setup_size_1
public asm_apply_setup_size_2
public asm_apply_setup_size_3
public asm_apply_setup_size_4
public asm_apply_setup_size_5
public asm_apply_setup_size_6
public asm_apply_setup_size_7
public asm_apply_setup_size_8
public asm_sc_apply
public asm_sc_apply_generic
public asm_sc_apply_size_1
public asm_sc_apply_size_2
public asm_sc_apply_size_3
public asm_sc_apply_size_4
public asm_sc_apply_size_5
public asm_sc_apply_size_6
public asm_sc_apply_size_7
public asm_sc_apply_size_8
public asm_set_interrupt_enables
public set_interrupt_enables_determine_memtop
public set_interrupt_enables_memtop
public set_interrupt_enables_determine_stack_guard
public set_interrupt_enables_stack_guard
public set_interrupt_enables_pending_interrupt
public set_interrupt_enables_no_gc
public set_interrupt_enables_no_stackoverflow
public asm_generic_divide
public asm_generic_decrement
public asm_generic_increment
public asm_generic_negative
public asm_generic_positive
public asm_generic_zero
public asm_generic_add
public asm_generic_subtract
public asm_generic_multiply
public asm_generic_equal
public asm_generic_greater
public asm_generic_less
public asm_generic_quotient
public asm_generic_remainder
public asm_generic_modulo
public asm_fixnum_shift
public sse_read_mxcsr
public sse_write_mxcsr
public x87_clear_exceptions
public x87_trap_exceptions
public x87_read_control_word
public x87_write_control_word
public x87_read_status_word
public x87_read_environment
public x87_write_environment











































































































































.data
align 2













C_Stack_Pointer dq 0

C_Frame_Pointer dq 0

align 8
flonum_zero real8 0.0
flonum_one real8 1.0

.code
align 2



within_c_stack:
	mov rax, qword ptr C_Stack_Pointer
; Are we currently in C, signalled by having no saved C stack pointer?
	cmp rax, 0
; Yes: just call the function without messing with rsp.
	je within_c_stack_from_c
; No: we have to switch rsp to point into the C stack.
	push rbp	; Save frame pointer
	mov rbp, rsp
	mov rsp, rax	; Switch to C stack
	mov qword ptr C_Stack_Pointer, 0
	push 0	; Align sp to 16 bytes
	push rbp	; Save stack pointer


	sub rsp, 32	; Shadow space
	mov rax, rcx	; arg1 (fn) -> rax
	mov rcx, rdx	; arg2 (arg) -> arg1
	call rax	; call fn(arg)
	add rsp, 32



within_c_stack_restore:
	mov rax, rsp	; Restore C stack ptr
	add rax, 16
	mov qword ptr C_Stack_Pointer, rax
	pop rsp	; Restore stack pointer
; and switch back to
; Scheme stack
	pop rbp	; Restore frame pointer
	ret


within_c_stack_from_c:


	mov rax, rcx	; arg1 (fn) -> rax
	mov rcx, rdx	; arg2 (arg) -> arg1

	jmp rax	; tail-call fn(arg)



C_to_interface:
; rdi = compiled entry address
; rsi = compiled PC
	push rbp	; Link according
	mov rbp, rsp	; to C's conventions
	push rbx	; Save callee-saves
	push r12	; registers
	push r13
	push r14
	push r15


; Entry ptr and pc already arrive in rcx and rdx.  Also save the
; registers that only the Microsoft convention makes callee-saves:
; rsi, rdi and xmm6-xmm15.  168 = 10 * 16 + 8 keeps rsp aligned.
	push rsi
	push rdi
	sub rsp, 168
	movaps xmmword ptr [rsp], xmm6
	movaps xmmword ptr [rsp+16], xmm7
	movaps xmmword ptr [rsp+32], xmm8
	movaps xmmword ptr [rsp+48], xmm9
	movaps xmmword ptr [rsp+64], xmm10
	movaps xmmword ptr [rsp+80], xmm11
	movaps xmmword ptr [rsp+96], xmm12
	movaps xmmword ptr [rsp+112], xmm13
	movaps xmmword ptr [rsp+128], xmm14
	movaps xmmword ptr [rsp+144], xmm15

; Preserve frame ptr
	mov qword ptr C_Frame_Pointer, rbp
; Preserve stack ptr
	mov qword ptr C_Stack_Pointer, rsp
	jmp interface_to_scheme


asm_trampoline_to_interface:

trampoline_to_interface:
	add rcx, 16	; trampoline storage
	mov rbx, rcx	; argument in rbx
	jmp scheme_to_interface


asm_scheme_to_interface_call:

scheme_to_interface_call:
	pop rbx	; pop untagged ret addr

scheme_to_interface_reentry:



asm_scheme_to_interface:

scheme_to_interface:
	mov qword ptr [rsi+16], rax	; Save value
	mov qword ptr stack_pointer, rsp
	mov qword ptr Free, rdi
	mov rsp, qword ptr C_Stack_Pointer
	mov rbp, qword ptr C_Frame_Pointer

; Signal to within_c_stack that we are now in C land.
	mov qword ptr C_Stack_Pointer, 0

	sub rsp, 32	; alloc struct return;
; preserve 16-byte alignment

; Microsoft x64 call: utility (struct=rcx, rbx->rdx, rdx->r8,
; rcx->r9, r8->[rsp+32]), with 32 bytes of shadow space.  Load
; the utility before r9 (the utility number) is overwritten.
	mov r10, rsp	; struct address
	lea r11, utility_table
	and r9, 255
	mov rax, qword ptr [r11+r9*8]
	sub rsp, 48	; shadow + arg 5 + pad
	mov qword ptr [rsp+32], r8	; fourth arg -> arg 5
	mov r9, rcx	; third arg -> arg 4
	mov r8, rdx	; second arg -> arg 3
	mov rdx, rbx	; first arg -> arg 2
	mov rcx, r10	; struct -> arg 1
	call rax
	add rsp, 48




scheme_to_interface_return:
; pop utility_result_t contents
	pop rax	; interface_dispatch
	pop rcx	; interp code / compiled ptr
	pop rdx	; interp garbage / compiled pc
	add rsp, 8	; pop alignment padding
	jmp rax	; Invoke handler


interface_to_scheme:
; rax = interface_to_scheme [??? -- not referred to]
; rcx = compiled entry/return address, needed by compiled code
; rdx = compiled PC, or interface_to_scheme_return
	lea rsi, Registers
	mov rdi, qword ptr Free	; Free pointer = %rdi
	mov rax, qword ptr [rsi+16]	; Value/dynamic link
; Restore the C stack pointer, which we zeroed back in
; scheme_to_interface, for within_c_stack.
; Restore the C frame pointer too; the interface may have called
; Re_Enter_Interpreter which probably clobbered both.
	mov qword ptr C_Stack_Pointer, rsp
	mov rsp, qword ptr stack_pointer
	mov qword ptr C_Frame_Pointer, rbp
	mov rbp, 03ffffffffffffffh	; = %rbp
	mov r8, rax	; Preserve if used
	and r8, rbp	; Restore potential dynamic link
	mov qword ptr [rsi+32], r8
	jmp rdx	; Invoke entry or handler


interface_to_scheme_return:
; rcx = compiled return address
	push rcx
	ret	; Invoke return




interface_to_C:
; rax = interface_to_scheme
; rcx = interpreter code
; rdx = garbage
	mov rax, rcx	; Set up result

	movaps xmm6, xmmword ptr [rsp]
	movaps xmm7, xmmword ptr [rsp+16]
	movaps xmm8, xmmword ptr [rsp+32]
	movaps xmm9, xmmword ptr [rsp+48]
	movaps xmm10, xmmword ptr [rsp+64]
	movaps xmm11, xmmword ptr [rsp+80]
	movaps xmm12, xmmword ptr [rsp+96]
	movaps xmm13, xmmword ptr [rsp+112]
	movaps xmm14, xmmword ptr [rsp+128]
	movaps xmm15, xmmword ptr [rsp+144]
	add rsp, 168
	pop rdi
	pop rsi

; We need a dummy register for the POP (which is three bytes
; shorter than ADD $8,RSP); since we are about to pop into r15
; anyway, we may as well use that.

	pop r15	; Restore callee-saves
	pop r14	; registers
	pop r13
	pop r12
	pop rbx
	leave
	ret









asm_interrupt_procedure:
	mov r9b, 26
	jmp scheme_to_interface

asm_interrupt_continuation:
	mov r9b, 27
	jmp scheme_to_interface

asm_interrupt_closure:
	mov r9b, 24
	jmp scheme_to_interface

asm_interrupt_continuation_2:
	mov r9b, 59
	jmp scheme_to_interface


asm_interrupt_dlink:
	mov rdx, qword ptr [rsi+32]
	mov r9b, 25
	jmp scheme_to_interface_reentry

align 2

asm_primitive_apply:
	mov r9b, 18
	jmp scheme_to_interface

asm_primitive_lexpr_apply:
	mov r9b, 19
	jmp scheme_to_interface

asm_error:
	mov r9b, 21
	jmp scheme_to_interface

asm_link:
	mov r9b, 23
	jmp scheme_to_interface_call

asm_assignment_trap:
	mov r9b, 29
	jmp scheme_to_interface_call

asm_reference_trap:
	mov r9b, 31
	jmp scheme_to_interface_call

asm_safe_reference_trap:
	mov r9b, 32
	jmp scheme_to_interface_call

asm_primitive_error:
	mov r9b, 54
	jmp scheme_to_interface_call



align 2

asm_apply_setup:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_apply_setup_fail
; We now have a compiled entry, so it is safe to compute the
; PC.  Do that first, because it sets flags, which are used by
; the caller.
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
; Now check the frame size.  The caller will test the flags
; again for another conditional jump.
	movsx r9, byte ptr [rcx-12]	; Extract frame size
	cmp rdx, r9	; Compare to nargs+1
	jne asm_apply_setup_fail
	ret

asm_apply_setup_fail:
; Load the fallback address into rax, where compiled code will
; jump.
	lea rax, asm_sc_apply_generic
	ret



align 2

asm_apply_setup_size_1:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_apply_setup_size_1_fail
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	cmp byte ptr [rcx-12], 1	; Compare frame size
	jne asm_apply_setup_size_1_fail	; to nargs+1
	ret

asm_apply_setup_size_1_fail:
	lea rax, asm_sc_apply_generic
	mov rdx, 1
	ret
align 2

asm_apply_setup_size_2:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_apply_setup_size_2_fail
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	cmp byte ptr [rcx-12], 2	; Compare frame size
	jne asm_apply_setup_size_2_fail	; to nargs+1
	ret

asm_apply_setup_size_2_fail:
	lea rax, asm_sc_apply_generic
	mov rdx, 2
	ret
align 2

asm_apply_setup_size_3:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_apply_setup_size_3_fail
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	cmp byte ptr [rcx-12], 3	; Compare frame size
	jne asm_apply_setup_size_3_fail	; to nargs+1
	ret

asm_apply_setup_size_3_fail:
	lea rax, asm_sc_apply_generic
	mov rdx, 3
	ret
align 2

asm_apply_setup_size_4:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_apply_setup_size_4_fail
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	cmp byte ptr [rcx-12], 4	; Compare frame size
	jne asm_apply_setup_size_4_fail	; to nargs+1
	ret

asm_apply_setup_size_4_fail:
	lea rax, asm_sc_apply_generic
	mov rdx, 4
	ret
align 2

asm_apply_setup_size_5:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_apply_setup_size_5_fail
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	cmp byte ptr [rcx-12], 5	; Compare frame size
	jne asm_apply_setup_size_5_fail	; to nargs+1
	ret

asm_apply_setup_size_5_fail:
	lea rax, asm_sc_apply_generic
	mov rdx, 5
	ret
align 2

asm_apply_setup_size_6:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_apply_setup_size_6_fail
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	cmp byte ptr [rcx-12], 6	; Compare frame size
	jne asm_apply_setup_size_6_fail	; to nargs+1
	ret

asm_apply_setup_size_6_fail:
	lea rax, asm_sc_apply_generic
	mov rdx, 6
	ret
align 2

asm_apply_setup_size_7:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_apply_setup_size_7_fail
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	cmp byte ptr [rcx-12], 7	; Compare frame size
	jne asm_apply_setup_size_7_fail	; to nargs+1
	ret

asm_apply_setup_size_7_fail:
	lea rax, asm_sc_apply_generic
	mov rdx, 7
	ret
align 2

asm_apply_setup_size_8:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_apply_setup_size_8_fail
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	cmp byte ptr [rcx-12], 8	; Compare frame size
	jne asm_apply_setup_size_8_fail	; to nargs+1
	ret

asm_apply_setup_size_8_fail:
	lea rax, asm_sc_apply_generic
	mov rdx, 8
	ret

align 2

asm_sc_apply:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_sc_apply_generic
	movsx rax, byte ptr [rcx-12]	; Extract frame size
	cmp rdx, rax	; Compare to nargs+1
	jne asm_sc_apply_generic
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	jmp rax	; Invoke entry


asm_sc_apply_generic:
	mov r9b, 20
	jmp scheme_to_interface



align 2

asm_sc_apply_size_1:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_sc_apply_generic_1
	cmp byte ptr [rcx-12], 1	; Compare frame size
	jne asm_sc_apply_generic_1	; to nargs+1
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	jmp rax	; Invoke entry

asm_sc_apply_generic_1:
	mov rdx, 1
	mov r9b, 20
	jmp scheme_to_interface
align 2

asm_sc_apply_size_2:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_sc_apply_generic_2
	cmp byte ptr [rcx-12], 2	; Compare frame size
	jne asm_sc_apply_generic_2	; to nargs+1
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	jmp rax	; Invoke entry

asm_sc_apply_generic_2:
	mov rdx, 2
	mov r9b, 20
	jmp scheme_to_interface
align 2

asm_sc_apply_size_3:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_sc_apply_generic_3
	cmp byte ptr [rcx-12], 3	; Compare frame size
	jne asm_sc_apply_generic_3	; to nargs+1
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	jmp rax	; Invoke entry

asm_sc_apply_generic_3:
	mov rdx, 3
	mov r9b, 20
	jmp scheme_to_interface
align 2

asm_sc_apply_size_4:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_sc_apply_generic_4
	cmp byte ptr [rcx-12], 4	; Compare frame size
	jne asm_sc_apply_generic_4	; to nargs+1
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	jmp rax	; Invoke entry

asm_sc_apply_generic_4:
	mov rdx, 4
	mov r9b, 20
	jmp scheme_to_interface
align 2

asm_sc_apply_size_5:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_sc_apply_generic_5
	cmp byte ptr [rcx-12], 5	; Compare frame size
	jne asm_sc_apply_generic_5	; to nargs+1
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	jmp rax	; Invoke entry

asm_sc_apply_generic_5:
	mov rdx, 5
	mov r9b, 20
	jmp scheme_to_interface
align 2

asm_sc_apply_size_6:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_sc_apply_generic_6
	cmp byte ptr [rcx-12], 6	; Compare frame size
	jne asm_sc_apply_generic_6	; to nargs+1
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	jmp rax	; Invoke entry

asm_sc_apply_generic_6:
	mov rdx, 6
	mov r9b, 20
	jmp scheme_to_interface
align 2

asm_sc_apply_size_7:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_sc_apply_generic_7
	cmp byte ptr [rcx-12], 7	; Compare frame size
	jne asm_sc_apply_generic_7	; to nargs+1
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	jmp rax	; Invoke entry

asm_sc_apply_generic_7:
	mov rdx, 7
	mov r9b, 20
	jmp scheme_to_interface
align 2

asm_sc_apply_size_8:
	mov rax, rbx	; Copy for type code
	mov rcx, rbx	; Copy for address
	shr rax, 58	; Select type code
	and rcx, rbp	; Select datum
	cmp al, 40
	jne asm_sc_apply_generic_8
	cmp byte ptr [rcx-12], 8	; Compare frame size
	jne asm_sc_apply_generic_8	; to nargs+1
	mov rax, qword ptr [rcx-8]	; rax := PC offset
	add rax, rcx	; rax := PC
	jmp rax	; Invoke entry

asm_sc_apply_generic_8:
	mov rdx, 8
	mov r9b, 20
	jmp scheme_to_interface



asm_set_interrupt_enables:
; stack: untagged return address
; rax = return value, must preserve
; rdx = tagged interrupt mask on entry, garbage on exit
; rcx = temp

; Mask off tag and other crud and set the interpreter register.
	and rdx, 65535
	mov qword ptr [rsi+8], rdx

; This logic more or less follows COMPILER_SETUP_INTERRUPT.


set_interrupt_enables_determine_memtop:
; Set memtop:
; (a) to 0 if there's an interrupt pending,
; (b) to heap_end if GC is disabled, or
; (c) to heap_alloc_limit if GC is enabled.
; Forward branches for (a) or (b) so they are statically
; predicted not-taken.
	test rdx, qword ptr [rsi+96]
	jnz set_interrupt_enables_pending_interrupt
	test rdx, 4
	jz set_interrupt_enables_no_gc
	mov rcx, qword ptr heap_alloc_limit

set_interrupt_enables_memtop:
	mov qword ptr [rsi], rcx


set_interrupt_enables_determine_stack_guard:
; Set stack guard register:
; (a) to stack_start, if stack overflow interrupt is blocked, or
; (b) to stack_guard, if stack overflow interrupt is allowed.
	test rdx, 1
	jz set_interrupt_enables_no_stackoverflow
	mov rcx, qword ptr stack_guard

set_interrupt_enables_stack_guard:
	mov qword ptr [rsi+88], rcx

; All set!
	ret


set_interrupt_enables_pending_interrupt:
	mov rcx, qword ptr memory_block_start
	jmp set_interrupt_enables_memtop


set_interrupt_enables_no_gc:
	mov rcx, qword ptr heap_end
	jmp set_interrupt_enables_memtop


set_interrupt_enables_no_stackoverflow:
	mov rcx, qword ptr stack_start
	jmp set_interrupt_enables_stack_guard



align 2
asm_generic_return_rax:
	and qword ptr [rsp], rbp
	ret	; Invoke return

align 2
asm_generic_fixnum_result:
	or al, 26
	ror rax, 6
	jmp asm_generic_return_rax

align 2
asm_generic_flonum_result:
	mov rcx, -7205759403792793599
	mov qword ptr [rdi], rcx
	movsd qword ptr [rdi+8], xmm0
	mov rax, 01800000000000000h
	or rax, rdi
	lea rdi, [rdi+16]
	jmp asm_generic_return_rax

align 2
asm_generic_return_sharp_t:
	mov rax, 02000000000000000h
	jmp asm_generic_return_rax

align 2
asm_generic_return_sharp_f:
	mov rax, 0
	jmp asm_generic_return_rax













asm_generic_divide:
	pop rdx
	pop rbx
; We want to divide rdx by rbx.  First put the numerator's tag
; in al and the denominator's tag in cl.
	mov rax, rdx
	mov rcx, rbx
	shr rax, 58
	shr rcx, 58
	cmp al, 26
	je asm_generic_divide_fix
	cmp al, 6
	jne asm_generic_divide_fail
	cmp cl, 6
	je asm_generic_divide_flo_by_flo
	cmp cl, 26
	jne asm_generic_divide_fail

asm_generic_divide_flo_by_fix:
; Numerator (rdx) is a flonum, denominator (rbx) is a fixnum.
	mov rcx, rbx
	shl rcx, 6
; Division by zero -- bail.
	jz asm_generic_divide_fail
	and rdx, rbp
	sar rcx, 6
	movsd xmm0, qword ptr [rdx+8]
	cvtsi2sd xmm1, rcx
	divsd xmm0, xmm1
	jmp asm_generic_flonum_result

asm_generic_divide_fix:
	cmp cl, 6
	jne asm_generic_divide_fail

asm_generic_divide_fix_by_flo:
; Numerator (rdx) is a fixnum, denominator (rbx) is a flonum.
	mov rax, rbx
	and rax, rbp
	mov rcx, rdx
	movsd xmm1, qword ptr [rax+8]
	shl rcx, 6
	jz asm_generic_divide_zero_by_flo
	sar rcx, 6
	cvtsi2sd xmm0, rcx
	divsd xmm0, xmm1
	jmp asm_generic_flonum_result

asm_generic_divide_zero_by_flo:
; rcx contains zero, representing a numerator exactly zero.
; Defer division of 0 by 0.0 or NaN; otherwise, yield exactly
; zero.
	cvtsi2sd xmm0, rcx
	ucomisd xmm0, xmm1
	jp asm_generic_divide_fail
	je asm_generic_divide_fail
	mov rax, 06800000000000000h
	jmp asm_generic_return_rax

asm_generic_divide_flo_by_flo:
; Numerator (rdx) and denominator (rbx) are both flonums.
	mov rax, rdx
	mov rcx, rbx
	and rax, rbp
	and rcx, rbp
	movsd xmm0, qword ptr [rax+8]
	movsd xmm1, qword ptr [rcx+8]
	ucomisd xmm1, qword ptr flonum_zero
	jp asm_generic_divide_fail
	je asm_generic_divide_fail
	divsd xmm0, xmm1
	jmp asm_generic_flonum_result

asm_generic_divide_fail:
	push rbx
	push rdx
	mov r9b, 35
	jmp scheme_to_interface

align 2

asm_generic_decrement:
	pop rdx
	mov rax, rdx
	shr rax, 58
	cmp al, 26
	je asm_generic_decrement_fix
	cmp al, 6
	jne asm_generic_decrement_fail

asm_generic_decrement_flo:
	and rdx, rbp
	movsd xmm0, qword ptr [rdx+8]
	subsd xmm0, qword ptr flonum_one
	jmp asm_generic_flonum_result

asm_generic_decrement_fix:
	mov rax, rdx
	shl rax, 6
	sub rax, 64
	jno asm_generic_fixnum_result

asm_generic_decrement_fail:
	push rdx
	mov r9b, 34
	jmp scheme_to_interface
align 2

asm_generic_increment:
	pop rdx
	mov rax, rdx
	shr rax, 58
	cmp al, 26
	je asm_generic_increment_fix
	cmp al, 6
	jne asm_generic_increment_fail

asm_generic_increment_flo:
	and rdx, rbp
	movsd xmm0, qword ptr [rdx+8]
	addsd xmm0, qword ptr flonum_one
	jmp asm_generic_flonum_result

asm_generic_increment_fix:
	mov rax, rdx
	shl rax, 6
	add rax, 64
	jno asm_generic_fixnum_result

asm_generic_increment_fail:
	push rdx
	mov r9b, 38
	jmp scheme_to_interface

align 2

asm_generic_negative:
	pop rdx
	mov rax, rdx
	shr rax, 58
	cmp al, 26
	je asm_generic_negative_fix
	cmp al, 6
	jne asm_generic_negative_fail

asm_generic_negative_flo:
	and rdx, rbp
	movsd xmm0, qword ptr [rdx+8]
	ucomisd xmm0, qword ptr flonum_zero
	jb asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_negative_fix:
	mov rax, rdx
	shl rax, 6
	cmp rax, 0
	jl asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_negative_fail:
	push rdx
	mov r9b, 42
	jmp scheme_to_interface
align 2

asm_generic_positive:
	pop rdx
	mov rax, rdx
	shr rax, 58
	cmp al, 26
	je asm_generic_positive_fix
	cmp al, 6
	jne asm_generic_positive_fail

asm_generic_positive_flo:
	and rdx, rbp
	movsd xmm0, qword ptr [rdx+8]
	ucomisd xmm0, qword ptr flonum_zero
	ja asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_positive_fix:
	mov rax, rdx
	shl rax, 6
	cmp rax, 0
	jg asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_positive_fail:
	push rdx
	mov r9b, 44
	jmp scheme_to_interface
align 2

asm_generic_zero:
	pop rdx
	mov rax, rdx
	shr rax, 58
	cmp al, 26
	je asm_generic_zero_fix
	cmp al, 6
	jne asm_generic_zero_fail

asm_generic_zero_flo:
	and rdx, rbp
	movsd xmm0, qword ptr [rdx+8]
	ucomisd xmm0, qword ptr flonum_zero
	je asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_zero_fix:
	mov rax, rdx
	shl rax, 6
	cmp rax, 0
	je asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_zero_fail:
	push rdx
	mov r9b, 45
	jmp scheme_to_interface

align 2

asm_generic_add:
	pop rdx
	pop rbx
	mov rax, rdx
	mov rcx, rbx
	shr rax, 58
	shr rcx, 58
	cmp cl, al
	jne asm_generic_add_fail
	cmp al, 26
	je asm_generic_add_fix
	cmp al, 6
	jne asm_generic_add_fail

asm_generic_add_flo:
	and rdx, rbp
	and rbx, rbp
	movsd xmm0, qword ptr [rdx+8]
	addsd xmm0, qword ptr [rbx+8]
	jmp asm_generic_flonum_result

asm_generic_add_fix:
	mov rax, rdx
	mov rcx, rbx
	shl rax, 6	; Set up rax.
	shl rcx, 6
	add rax, rcx	; subq
	jno asm_generic_fixnum_result

asm_generic_add_fail:
	push rbx
	push rdx
	mov r9b, 43
	jmp scheme_to_interface
align 2

asm_generic_subtract:
	pop rdx
	pop rbx
	mov rax, rdx
	mov rcx, rbx
	shr rax, 58
	shr rcx, 58
	cmp cl, al
	jne asm_generic_subtract_fail
	cmp al, 26
	je asm_generic_subtract_fix
	cmp al, 6
	jne asm_generic_subtract_fail

asm_generic_subtract_flo:
	and rdx, rbp
	and rbx, rbp
	movsd xmm0, qword ptr [rdx+8]
	subsd xmm0, qword ptr [rbx+8]
	jmp asm_generic_flonum_result

asm_generic_subtract_fix:
	mov rax, rdx
	mov rcx, rbx
	shl rax, 6	; Set up rax.
	shl rcx, 6
	sub rax, rcx	; subq
	jno asm_generic_fixnum_result

asm_generic_subtract_fail:
	push rbx
	push rdx
	mov r9b, 40
	jmp scheme_to_interface

align 2

asm_generic_multiply:
	pop rdx
	pop rbx
	mov rax, rdx
	mov rcx, rbx
	shr rax, 58
	shr rcx, 58
	cmp cl, al
	jne asm_generic_multiply_fail
	cmp al, 26
	je asm_generic_multiply_fix
	cmp al, 6
	jne asm_generic_multiply_fail

asm_generic_multiply_flo:
	and rdx, rbp
	and rbx, rbp
	movsd xmm0, qword ptr [rdx+8]
	mulsd xmm0, qword ptr [rbx+8]
	jmp asm_generic_flonum_result

asm_generic_multiply_fix:
	mov rax, rdx
	mov rcx, rbx
	and rax, rbp	; Set up rax.
	shl rcx, 6
	imul rax, rcx	; subq
	jno asm_generic_fixnum_result

asm_generic_multiply_fail:
	push rbx
	push rdx
	mov r9b, 41
	jmp scheme_to_interface

align 2

asm_generic_equal:
	pop rdx
	pop rbx
	mov rax, rdx
	mov rcx, rbx
	shr rax, 58
	shr rcx, 58
	cmp cl, al
	jne asm_generic_equal_fail
	cmp al, 26
	je asm_generic_equal_fix
	cmp al, 6
	jne asm_generic_equal_fail

asm_generic_equal_flo:
	and rdx, rbp
	and rbx, rbp
	movsd xmm0, qword ptr [rdx+8]
	ucomisd xmm0, qword ptr [rbx+8]
; ucomisd sets the parity bit if the operands are incomparable,
; i.e. either one is NaN; in that case, return #F.  Otherwise,
; return #T if je is met, or #F otherwise.
	jp asm_generic_return_sharp_f
	je asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_equal_fix:
	shl rdx, 6
	shl rbx, 6
	cmp rdx, rbx
	je asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_equal_fail:
	push rbx
	push rdx
	mov r9b, 36
	jmp scheme_to_interface
align 2

asm_generic_greater:
	pop rdx
	pop rbx
	mov rax, rdx
	mov rcx, rbx
	shr rax, 58
	shr rcx, 58
	cmp cl, al
	jne asm_generic_greater_fail
	cmp al, 26
	je asm_generic_greater_fix
	cmp al, 6
	jne asm_generic_greater_fail

asm_generic_greater_flo:
	and rdx, rbp
	and rbx, rbp
	movsd xmm0, qword ptr [rdx+8]
	ucomisd xmm0, qword ptr [rbx+8]
; ucomisd sets the parity bit if the operands are incomparable,
; i.e. either one is NaN; in that case, return #F.  Otherwise,
; return #T if ja is met, or #F otherwise.
	jp asm_generic_return_sharp_f
	ja asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_greater_fix:
	shl rdx, 6
	shl rbx, 6
	cmp rdx, rbx
	jg asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_greater_fail:
	push rbx
	push rdx
	mov r9b, 37
	jmp scheme_to_interface
align 2

asm_generic_less:
	pop rdx
	pop rbx
	mov rax, rdx
	mov rcx, rbx
	shr rax, 58
	shr rcx, 58
	cmp cl, al
	jne asm_generic_less_fail
	cmp al, 26
	je asm_generic_less_fix
	cmp al, 6
	jne asm_generic_less_fail

asm_generic_less_flo:
	and rdx, rbp
	and rbx, rbp
	movsd xmm0, qword ptr [rdx+8]
	ucomisd xmm0, qword ptr [rbx+8]
; ucomisd sets the parity bit if the operands are incomparable,
; i.e. either one is NaN; in that case, return #F.  Otherwise,
; return #T if jb is met, or #F otherwise.
	jp asm_generic_return_sharp_f
	jb asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_less_fix:
	shl rdx, 6
	shl rbx, 6
	cmp rdx, rbx
	jl asm_generic_return_sharp_t
	jmp asm_generic_return_sharp_f

asm_generic_less_fail:
	push rbx
	push rdx
	mov r9b, 39
	jmp scheme_to_interface


asm_generic_quotient:
	mov r9b, 55
	jmp scheme_to_interface

asm_generic_remainder:
	mov r9b, 56
	jmp scheme_to_interface

asm_generic_modulo:
	mov r9b, 57
	jmp scheme_to_interface



asm_fixnum_shift:
	sar rcx, 6
	js asm_fixnum_shift_negative

asm_fixnum_lsh:
	cmp rcx, 58
	jge asm_fixnum_lsh_overflow
	shl rax, cl
	ret

asm_fixnum_lsh_overflow:
	xor rax, rax
	ret

asm_fixnum_shift_negative:
	neg rcx

asm_fixnum_rsh:
	cmp rcx, 58
	jge asm_fixnum_rsh_overflow
	sar rax, cl

; Turn rax back into a detagged fixnum by zeroing the low six
; bits.  We shift right/left rather than ANDing with
; IMM_DETAGGED_FIXNUM_MINUS_ONE because the latter is too large
; for an immediate operand of AND and there are no scratch
; registers available to us right now.
	sar rax, 6
	sal rax, 6
	ret

asm_fixnum_rsh_overflow:
	cmp rax, 0
	js asm_fixnum_rsh_overflow_negative

asm_fixnum_rsh_overflow_nonnegative:
	xor rax, rax
	ret

asm_fixnum_rsh_overflow_negative:
	mov rax, -64
	ret


sse_read_mxcsr:
	enter 8, 0
	stmxcsr dword ptr [rsp]
	mov eax, dword ptr [rsp]
	leave
	ret


sse_write_mxcsr:
	enter 8, 0
	mov dword ptr [rsp], ecx
	ldmxcsr dword ptr [rsp]
	leave
	ret


x87_clear_exceptions:
	fnclex
	ret


x87_trap_exceptions:
	fwait
	ret


x87_read_control_word:
	enter 4, 0
	fnstcw word ptr [rsp]
	mov ax, word ptr [rsp]
	leave
	ret


x87_write_control_word:
	enter 4, 0
	mov word ptr [rsp], cx
	fldcw word ptr [rsp]
	leave
	ret


x87_read_status_word:
	enter 4, 0
	fnstsw word ptr [rsp]
	mov ax, word ptr [rsp]
	leave
	ret


x87_read_environment:
	fnstenv [rcx]
; fnstenv masks all exceptions (go figure), so we must load
; the control word back in order to undo that.
	fldcw word ptr [rcx]
	ret


x87_write_environment:
	fldenv [rcx]
	ret







end
