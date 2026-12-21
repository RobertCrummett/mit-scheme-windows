/* -*-C-*-

Copyright (C) 1986, 1987, 1988, 1989, 1990, 1991, 1992, 1993, 1994,
    1995, 1996, 1997, 1998, 1999, 2000, 2001, 2002, 2003, 2004, 2005,
    2006, 2007, 2008, 2009, 2010, 2011, 2012, 2013, 2014, 2015, 2016,
    2017, 2018, 2019, 2020, 2021, 2022 Massachusetts Institute of
    Technology

This file is part of MIT/GNU Scheme.

MIT/GNU Scheme is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or (at
your option) any later version.

MIT/GNU Scheme is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
General Public License for more details.

You should have received a copy of the GNU General Public License
along with MIT/GNU Scheme; if not, write to the Free Software
Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301,
USA.

*/

/* Hardware traps on 64-bit Windows (x86-64).

   Compiled Scheme code runs with rsp in the Scheme stack, which is not
   the thread's stack, and the assembly interface has no unwind data.
   Windows' frame-based exception dispatch (SEH) can do nothing with a
   fault there: it walks the stack, finds it invalid, and ends the
   process.  So, as the Cygwin port does in uxtrap.c, a vectored
   exception handler, which Windows calls before any stack walk, takes
   the hardware faults that belong to Scheme and resumes the thread in
   a trampoline, as a Unix kernel delivers a signal.  The trampoline
   runs the same recovery as uxtrap.c: classify the faulting pc, guess
   which global state is still valid, push a hardware-trap frame and
   longjmp to the interpreter.  That longjmp must not unwind (see
   config.h).

   Faults are reported to the runtime under the Unix names (SIGSEGV,
   SIGFPE "integer divide by 0 trap", ...), which is what
   runtime/microcode-errors.scm turns into conditions.

   This replaces the 32-bit (i386) handler, which relied on segment
   registers, Watcom quirks and __try/__except.  */

#include "scheme.h"
#include "history.h"
#include "os.h"
#include "nt.h"
#include "nttrap.h"
#include "ostop.h"
#include "gccode.h"

/* Unix signal numbers, used only as names for the runtime.  */
#define TRAP_SIGILL 4
#define TRAP_SIGFPE 8
#define TRAP_SIGBUS 10
#define TRAP_SIGSEGV 11

/* x86-64 MXCSR exception flags (low six bits); the masks are the next
   six bits.  */
#define MXCSR_IE 0x01
#define MXCSR_DE 0x02
#define MXCSR_ZE 0x04
#define MXCSR_OE 0x08
#define MXCSR_UE 0x10
#define MXCSR_PE 0x20
#define MXCSR_FLAGS 0x3F

#ifndef STATUS_FLOAT_MULTIPLE_FAULTS
#  define STATUS_FLOAT_MULTIPLE_FAULTS ((DWORD) 0xC00002B4L)
#endif
#ifndef STATUS_FLOAT_MULTIPLE_TRAPS
#  define STATUS_FLOAT_MULTIPLE_TRAPS ((DWORD) 0xC00002B5L)
#endif

struct trap_description
{
  int signo;
  const char * signal_name;
  const char * message;
  unsigned int code;		/* the Unix si_code, for the record */
  const char * code_name;
};

#define STATE_UNKNOWN		(LONG_TO_UNSIGNED_FIXNUM (0))
#define STATE_PRIMITIVE		(LONG_TO_UNSIGNED_FIXNUM (1))
#define STATE_COMPILED_CODE	(LONG_TO_UNSIGNED_FIXNUM (2))
#define STATE_PROBABLY_COMPILED	(LONG_TO_UNSIGNED_FIXNUM (3))
#define STATE_BUILTIN		(LONG_TO_UNSIGNED_FIXNUM (4))
#define STATE_UTILITY		(LONG_TO_UNSIGNED_FIXNUM (5))

struct trap_recovery_info
{
  SCHEME_OBJECT state;
  SCHEME_OBJECT pc_info_1;
  SCHEME_OBJECT pc_info_2;
  SCHEME_OBJECT extra_trap_info;
};

enum pc_location
{
  pcl_heap,
  pcl_constant,
  pcl_builtin,
  pcl_utility,
  pcl_primitive,
  pcl_unknown
};

#ifdef TC_POSITIVE_FIXNUM
#  define FIXNUM_MARKER TC_POSITIVE_FIXNUM
#else
#  define FIXNUM_MARKER TC_FIXNUM
#endif

static enum trap_state trap_state;
static enum trap_state user_trap_state;
static enum trap_state saved_trap_state;
static struct trap_description saved_trap;
static CONTEXT * saved_context;

static bool trap_debug = false;
static PVOID veh_handle = 0;
static DWORD scheme_thread_id;
static uintptr_t image_start;
static uintptr_t image_end;

#define ADDRESS_UCODE_P(addr)						\
  ((((uintptr_t) (addr)) >= image_start)				\
   && (((uintptr_t) (addr)) < image_end))

static void trap_handler (struct trap_description *, CONTEXT *);
static void trap_normal_termination (void);
static void trap_immediate_termination (void);
static void trap_recover (void);
static void continue_from_trap (struct trap_description *, CONTEXT *);
static void setup_trap_frame
  (struct trap_description *, struct trap_recovery_info *, SCHEME_OBJECT *);
static enum pc_location classify_pc
  (uintptr_t, SCHEME_OBJECT **, unsigned int *);
static SCHEME_OBJECT * find_heap_address (uintptr_t);
static SCHEME_OBJECT * find_constant_address (uintptr_t);
static SCHEME_OBJECT * find_block_address (uintptr_t, SCHEME_OBJECT *);
static LONG CALLBACK scheme_trap_veh (EXCEPTION_POINTERS *);

/* Initialization */

static void
find_image_bounds (void)
{
  char * base = ((char *) (GetModuleHandleW (0)));
  IMAGE_DOS_HEADER * dos = ((IMAGE_DOS_HEADER *) base);
  IMAGE_NT_HEADERS * nt = ((IMAGE_NT_HEADERS *) (base + (dos -> e_lfanew)));
  image_start = ((uintptr_t) base);
  image_end = (image_start + ((nt -> OptionalHeader) . SizeOfImage));
}

void
NT_initialize_traps (void)
{
  trap_state = trap_state_recover;
  user_trap_state = trap_state_recover;
  find_image_bounds ();
  scheme_thread_id = (GetCurrentThreadId ());
  {
    const char * d = (getenv ("MITSCHEME_TRAP_DEBUG"));
    trap_debug = ((d != 0) && ((d [0]) != '\0'));
  }
  if (veh_handle == 0)
    {
      /* First in line: no other handler may see a fault on the Scheme
	 stack.  */
      veh_handle = (AddVectoredExceptionHandler (1, scheme_trap_veh));
      if (veh_handle == 0)
	outf_error ("\nUnable to install the trap handler.\n");
    }
}

void
NT_restore_traps (void)
{
  if (veh_handle != 0)
    {
      RemoveVectoredExceptionHandler (veh_handle);
      veh_handle = 0;
    }
}

enum trap_state
OS_set_trap_state (enum trap_state state)
{
  enum trap_state old_trap_state = user_trap_state;
  user_trap_state = state;
  trap_state = state;
  return (old_trap_state);
}

void
win32_enter_interpreter (void (*enter_interpreter) (void))
{
  (*enter_interpreter) ();
  outf_fatal ("Exception!\n");
  termination_trap ();
}

void
win32_stack_reset (void)
{
}

/* Recognizing a fault */

static bool
describe_exception (EXCEPTION_RECORD * er, CONTEXT * cx,
		    struct trap_description * t)
{
  (t -> code) = 0;
  switch (er -> ExceptionCode)
    {
    case EXCEPTION_ACCESS_VIOLATION:
      (t -> signo) = TRAP_SIGSEGV;
      if (((er -> NumberParameters) >= 2)
	  && ((er -> ExceptionInformation [1]) < 0x10000))
	{
	  (t -> code) = 1;	/* SEGV_MAPERR */
	  (t -> code_name) = "address not mapped to object";
	}
      else
	{
	  (t -> code) = 2;	/* SEGV_ACCERR */
	  (t -> code_name) = "invalid permissions for mapped object";
	}
      break;
    case EXCEPTION_IN_PAGE_ERROR:
      (t -> signo) = TRAP_SIGBUS;
      (t -> code_name) = "object-specific hardware error";
      break;
    case EXCEPTION_DATATYPE_MISALIGNMENT:
      (t -> signo) = TRAP_SIGBUS;
      (t -> code_name) = "invalid address alignment";
      break;
    case EXCEPTION_ILLEGAL_INSTRUCTION:
      (t -> signo) = TRAP_SIGILL;
      (t -> code_name) = "illegal opcode trap";
      break;
    case EXCEPTION_PRIV_INSTRUCTION:
      (t -> signo) = TRAP_SIGILL;
      (t -> code_name) = "privileged opcode trap";
      break;
    case EXCEPTION_INT_DIVIDE_BY_ZERO:
      (t -> signo) = TRAP_SIGFPE;
      (t -> code_name) = "integer divide by 0 trap";
      break;
    case EXCEPTION_INT_OVERFLOW:
      (t -> signo) = TRAP_SIGFPE;
      (t -> code_name) = "integer overflow trap";
      break;
    case EXCEPTION_FLT_DIVIDE_BY_ZERO:
      (t -> signo) = TRAP_SIGFPE;
      (t -> code_name) = "floating-point divide by 0 trap";
      break;
    case EXCEPTION_FLT_OVERFLOW:
      (t -> signo) = TRAP_SIGFPE;
      (t -> code_name) = "floating-point overflow trap";
      break;
    case EXCEPTION_FLT_UNDERFLOW:
      (t -> signo) = TRAP_SIGFPE;
      (t -> code_name) = "floating-point underflow trap";
      break;
    case EXCEPTION_FLT_INEXACT_RESULT:
      (t -> signo) = TRAP_SIGFPE;
      (t -> code_name) = "floating-point inexact result";
      break;
    case EXCEPTION_FLT_DENORMAL_OPERAND:
    case EXCEPTION_FLT_INVALID_OPERATION:
    case EXCEPTION_FLT_STACK_CHECK:
      (t -> signo) = TRAP_SIGFPE;
      (t -> code_name) = "invalid floating-point operation";
      break;
    case STATUS_FLOAT_MULTIPLE_FAULTS:
    case STATUS_FLOAT_MULTIPLE_TRAPS:
      /* SSE faults arrive as these; the cause is in MXCSR: a raised
	 flag whose exception is unmasked.  */
      {
	DWORD mx = (cx -> MxCsr);
	DWORD raised = (mx & (~ (mx >> 7)) & MXCSR_FLAGS);
	(t -> signo) = TRAP_SIGFPE;
	if (raised & MXCSR_ZE)
	  (t -> code_name) = "floating-point divide by 0 trap";
	else if (raised & MXCSR_OE)
	  (t -> code_name) = "floating-point overflow trap";
	else if (raised & MXCSR_UE)
	  (t -> code_name) = "floating-point underflow trap";
	else if (raised & MXCSR_PE)
	  (t -> code_name) = "floating-point inexact result";
	else
	  (t -> code_name) = "invalid floating-point operation";
      }
      break;
    default:
      /* Not ours: breakpoints, single steps, C++ exceptions, debugger
	 messages, ...  */
      return (false);
    }
  switch (t -> signo)
    {
    case TRAP_SIGSEGV:
      (t -> signal_name) = "SIGSEGV";
      (t -> message) = "segmentation violation";
      break;
    case TRAP_SIGBUS:
      (t -> signal_name) = "SIGBUS";
      (t -> message) = "bus error";
      break;
    case TRAP_SIGILL:
      (t -> signal_name) = "SIGILL";
      (t -> message) = "illegal instruction";
      break;
    default:
      (t -> signal_name) = "SIGFPE";
      (t -> message) = "floating-point exception";
      break;
    }
  return (true);
}

static bool
scheme_owns_fault_p (EXCEPTION_RECORD * er, CONTEXT * cx)
{
  ULONG_PTR low;
  ULONG_PTR high;
  uintptr_t pc = (cx -> Rip);
  uintptr_t sp = (cx -> Rsp);

  /* Only the thread that runs Scheme: the console, timer and other
     helper threads are left to Windows.  */
  if ((GetCurrentThreadId ()) != scheme_thread_id)
    return (false);
  /* A floating-point trap there happens only because Scheme enabled
     it, wherever the instruction is: also in the C library's math
     functions, which the microcode calls (as SIGFPE does on Unix).  */
  switch (er -> ExceptionCode)
    {
    case EXCEPTION_FLT_DENORMAL_OPERAND:
    case EXCEPTION_FLT_DIVIDE_BY_ZERO:
    case EXCEPTION_FLT_INEXACT_RESULT:
    case EXCEPTION_FLT_INVALID_OPERATION:
    case EXCEPTION_FLT_OVERFLOW:
    case EXCEPTION_FLT_STACK_CHECK:
    case EXCEPTION_FLT_UNDERFLOW:
    case STATUS_FLOAT_MULTIPLE_FAULTS:
    case STATUS_FLOAT_MULTIPLE_TRAPS:
      return (true);
    }
  /* In the microcode, or in compiled code.  */
  if ((ADDRESS_UCODE_P (pc))
      || (HEAP_ADDRESS_P ((SCHEME_OBJECT *) pc))
      || (ADDRESS_IN_CONSTANT_P ((SCHEME_OBJECT *) pc)))
    return (true);
  /* Anywhere with rsp off the thread's stack: on Scheme's stack.  */
  GetCurrentThreadStackLimits ((&low), (&high));
  if (! ((sp >= low) && (sp < high)))
    return (true);
  /* Otherwise a fault in some DLL, on the thread stack: leave it to
     that DLL's own handlers.  */
  return (false);
}

/* Delivery */

struct trap_frame
{
  CONTEXT context;		/* first, for its 16-byte alignment */
  struct trap_description trap;
};

/* Where scheme_trap_veh builds the frame, passed through a volatile
   variable so that the compiler cannot see it is derived from the
   address of one of the handler's own locals.  If it could, the stores
   into the frame would be dead to it once the handler returns (nothing
   it knows of reads them), and MSVC removes them.  */
static uintptr_t volatile trap_frame_base;

static void
scheme_trap_trampoline (struct trap_frame * frame)
{
  trap_handler ((& (frame -> trap)), (& (frame -> context)));
  /* trap_handler does not return.  */
  abort ();
}

static LONG CALLBACK
scheme_trap_veh (EXCEPTION_POINTERS * ep)
{
  EXCEPTION_RECORD * er = (ep -> ExceptionRecord);
  CONTEXT * cx = (ep -> ContextRecord);
  struct trap_description trap;

  if (((er -> ExceptionFlags) & EXCEPTION_NONCONTINUABLE) != 0)
    return (EXCEPTION_CONTINUE_SEARCH);
  if (!describe_exception (er, cx, (&trap)))
    return (EXCEPTION_CONTINUE_SEARCH);
  if (!scheme_owns_fault_p (er, cx))
    return (EXCEPTION_CONTINUE_SEARCH);
  if (trap_debug)
    {
      uintptr_t pc = (cx -> Rip);
      fprintf (stderr, "\n[trap %s (%s) pc=0x%" PRIxPTR, (trap . signal_name),
	       (trap . code_name), pc);
      if (ADDRESS_UCODE_P (pc))
	fprintf (stderr, " (image+0x%" PRIxPTR ")", (pc - image_start));
      if (((er -> ExceptionCode) == EXCEPTION_ACCESS_VIOLATION)
	  && ((er -> NumberParameters) >= 2))
	fprintf (stderr, " %s 0x%" PRIxPTR,
		 (((er -> ExceptionInformation [0]) == 8) ? "execute"
		  : ((er -> ExceptionInformation [0]) == 1) ? "write" : "read"),
		 ((uintptr_t) (er -> ExceptionInformation [1])));
      fprintf (stderr, "\n rsp=%016llx rbp=%016llx rax=%016llx rbx=%016llx"
	       "\n rcx=%016llx rdx=%016llx rsi=%016llx rdi=%016llx"
	       "\n r8 =%016llx r9 =%016llx r10=%016llx r11=%016llx"
	       "\n r12=%016llx r13=%016llx r14=%016llx r15=%016llx]\n",
	       (cx -> Rsp), (cx -> Rbp), (cx -> Rax), (cx -> Rbx),
	       (cx -> Rcx), (cx -> Rdx), (cx -> Rsi), (cx -> Rdi),
	       (cx -> R8), (cx -> R9), (cx -> R10), (cx -> R11),
	       (cx -> R12), (cx -> R13), (cx -> R14), (cx -> R15));
      fprintf (stderr, " heap=[%p,%p) constant=[%p,%p) stack=[%p,%p)\n",
	       ((void *) heap_start), ((void *) heap_end),
	       ((void *) constant_start), ((void *) constant_end),
	       ((void *) stack_start), ((void *) stack_end));
      fflush (stderr);
    }

  {
    /* Build the trampoline's frame below everything the exception
       dispatcher is using: we run below it, on the faulting stack,
       which may be Scheme's.  */
    char here;
    uintptr_t p;
    uintptr_t a;
    struct trap_frame * frame;

    trap_frame_base = ((uintptr_t) (&here));
    p = (trap_frame_base - 4096);

    p -= (sizeof (struct trap_frame));
    p &= (~ ((uintptr_t) 63));
    frame = ((struct trap_frame *) p);
    p -= 64;			/* callee's shadow space, and slack */
    p &= (~ ((uintptr_t) 15));
    p -= 8;			/* "return address": rsp = 8 mod 16 */

    /* Touch each page in order, so the thread stack's guard page grows
       it rather than being skipped.  */
    for (a = (((uintptr_t) (&here)) & (~ ((uintptr_t) 4095)));
	 (a > p);
	 (a -= 4096))
      (void) (* ((volatile char *) a));
    (void) (* ((volatile char *) p));

    memcpy ((& (frame -> context)), cx, (sizeof (CONTEXT)));
    (frame -> trap) = trap;
    (* ((uintptr_t *) p)) = (cx -> Rip);	/* for debuggers */

    (cx -> Rsp) = p;
    (cx -> Rip) = ((uintptr_t) scheme_trap_trampoline);
    (cx -> Rcx) = ((uintptr_t) frame);
    /* The ABI wants DF clear.  Clear the FP exception flags that
       caused an FP trap: an x87 exception stays pending in the status
       word, with its summary bit, and would trap again at the next x87
       instruction.  The context has MXCSR twice.  */
    (cx -> EFlags) &= (~ ((DWORD) 0x400));
    (cx -> MxCsr) &= (~ ((DWORD) MXCSR_FLAGS));
    (cx -> FltSave . MxCsr) &= (~ ((DWORD) MXCSR_FLAGS));
    (cx -> FltSave . StatusWord) &= (~ ((WORD) 0x80ff));
  }
  return (EXCEPTION_CONTINUE_EXECUTION);
}

/* What to do about a trap (as uxtrap.c) */

static void
trap_handler (struct trap_description * trap, CONTEXT * context)
{
  bool stack_overflowed_p = (STACK_OVERFLOWED_P ());
  enum trap_state old_trap_state = trap_state;

  if (old_trap_state == trap_state_exitting_hard)
    _exit (1);
  if (old_trap_state == trap_state_exitting_soft)
    trap_immediate_termination ();
  trap_state = trap_state_trapped;

  if (WITHIN_CRITICAL_SECTION_P ())
    {
      fprintf (stdout,
	       "\n>> A %s has occurred within critical section \"%s\".\n",
	       (trap -> message), (CRITICAL_SECTION_NAME ()));
      fprintf (stdout, ">> [%s, %s, at 0x%" PRIxPTR "]\n",
	       (trap -> signal_name), (trap -> code_name),
	       ((uintptr_t) (context -> Rip)));
    }
  else if (stack_overflowed_p || (old_trap_state != trap_state_recover))
    {
      fprintf (stdout, "\n>> A %s has occurred.\n", (trap -> message));
      fprintf (stdout, ">> [%s, %s, at 0x%" PRIxPTR "]\n",
	       (trap -> signal_name), (trap -> code_name),
	       ((uintptr_t) (context -> Rip)));
    }
  if (stack_overflowed_p)
    {
      fputs (">> The stack has overflowed overwriting adjacent memory.\n",
	     stdout);
      fputs (">> This was probably caused by a runaway recursion.\n", stdout);
    }
  fflush (stdout);

  switch (old_trap_state)
    {
    case trap_state_trapped:
      if ((saved_trap_state == trap_state_recover)
	  || (saved_trap_state == trap_state_query))
	{
	  fprintf (stdout,
		   ">> The trap occurred while processing an earlier trap.\n");
	  fprintf (stdout, ">> [The earlier trap was %s, %s.]\n",
		   (saved_trap . signal_name), (saved_trap . code_name));
	  fprintf (stdout, ">> Successful recovery is %sunlikely.\n",
		   ((WITHIN_CRITICAL_SECTION_P ()) ? "extremely " : ""));
	}
      else
	trap_immediate_termination ();
      break;

    case trap_state_recover:
      if ((WITHIN_CRITICAL_SECTION_P ()) || stack_overflowed_p)
	fprintf (stdout, ">> Successful recovery is unlikely.\n");
      else
	{
	  saved_trap_state = old_trap_state;
	  saved_trap = (*trap);
	  saved_context = context;
	  trap_recover ();
	}
      break;

    case trap_state_exit:
      termination_trap ();
      break;

    default:
      break;
    }

  fflush (stdout);
  saved_trap_state = old_trap_state;
  saved_trap = (*trap);
  saved_context = context;

  while (1)
    {
      char line [64];
      fputs ("Choose one of the following actions:\n"
	     "  I = terminate immediately\n"
	     "  N = terminate normally\n"
	     "  R = attempt recovery\n"
	     "Action -> ",
	     stdout);
      fflush (stdout);
      if ((fgets (line, (sizeof (line)), stdin)) == 0)
	trap_normal_termination ();
      switch (line [0])
	{
	case 'I': case 'i':
	  trap_immediate_termination ();
	  break;
	case 'N': case 'n': case 'Q': case 'q':
	  trap_normal_termination ();
	  break;
	case 'R': case 'r':
	  trap_recover ();
	  break;
	}
    }
}

static void
trap_normal_termination (void)
{
  trap_state = trap_state_exitting_soft;
  termination_trap ();
}

static void
trap_immediate_termination (void)
{
  trap_state = trap_state_exitting_hard;
  OS_restore_external_state ();
  exit (1);
}

static void
trap_recover (void)
{
  if (WITHIN_CRITICAL_SECTION_P ())
    {
      CLEAR_CRITICAL_SECTION_HOOK ();
      EXIT_CRITICAL_SECTION ({});
    }
  reset_interruptable_extent ();
  continue_from_trap ((&saved_trap), saved_context);
}

/* Heuristic recovery (as uxtrap.c)

   continue_from_trap attempts to:

   1) validate the trap information (pc and sp);
   2) determine whether compiled code was executing, a primitive was
      executing, or execution was in the interpreter;
   3) guess what C global state is still valid; and
   4) set up a recovery frame for the interpreter so that debuggers can
      display more information. */

#define SCHEME_ALIGNMENT_MASK ((sizeof (SCHEME_OBJECT)) - 1)

#define ALIGNED_P(addr)							\
  ((((uintptr_t) (addr)) & SCHEME_ALIGNMENT_MASK) == 0)

#define SET_RECOVERY_INFO(s, arg1, arg2) do				\
{									\
  (recovery_info . state) = s;						\
  (recovery_info . pc_info_1) = arg1;					\
  (recovery_info . pc_info_2) = arg2;					\
} while (0)

/* The sixteen general registers, rax ... r15, are consecutive in a
   CONTEXT.  In compiled code, rsp is Scheme's stack pointer and rdi is
   Free.  */
#define CONTEXT_NREGS 16

static void
continue_from_trap (struct trap_description * trap, CONTEXT * context)
{
  uintptr_t pc = (context -> Rip);
  SCHEME_OBJECT primitive = GET_PRIMITIVE;
  SCHEME_OBJECT * block_addr = 0;
  unsigned int index = 0;
  SCHEME_OBJECT * new_sp = 0;
  struct trap_recovery_info recovery_info;

  switch (classify_pc (pc, (&block_addr), (&index)))
    {
    case pcl_primitive:
      new_sp = stack_pointer;
      SET_RECOVERY_INFO
	(STATE_PRIMITIVE, primitive, (ULONG_TO_FIXNUM (GET_LEXPR_ACTUALS)));
      break;

    case pcl_heap:
    case pcl_constant:
      new_sp = ((SCHEME_OBJECT *) (context -> Rsp));
      Free = ((SCHEME_OBJECT *) (context -> Rdi));
      SET_RECOVERY_INFO
	(STATE_COMPILED_CODE,
	 (MAKE_CC_BLOCK (block_addr)),
	 (LONG_TO_UNSIGNED_FIXNUM (pc - ((uintptr_t) block_addr))));
      break;

    case pcl_utility:
      new_sp = stack_pointer;
      SET_RECOVERY_INFO
	(STATE_UTILITY, (ULONG_TO_FIXNUM (index)), UNSPECIFIC);
      break;

    case pcl_builtin:
      new_sp = ((SCHEME_OBJECT *) (context -> Rsp));
      Free = ((SCHEME_OBJECT *) (context -> Rdi));
      SET_RECOVERY_INFO
	(STATE_BUILTIN, (ULONG_TO_FIXNUM (index)), UNSPECIFIC);
      break;

    case pcl_unknown:
      if (((OBJECT_TYPE (primitive)) == TC_PRIMITIVE)
	  && (ADDRESS_IN_STACK_P (stack_pointer))
	  && (ALIGNED_P (stack_pointer))
	  && (ADDRESS_IN_HEAP_P (Free))
	  && (ALIGNED_P (Free)))
	{
	  new_sp = stack_pointer;
	  SET_RECOVERY_INFO
	    (STATE_PRIMITIVE, primitive, (ULONG_TO_FIXNUM (GET_LEXPR_ACTUALS)));
	  break;
	}
      new_sp = 0;
      SET_RECOVERY_INFO
	(STATE_UNKNOWN, (LONG_TO_UNSIGNED_FIXNUM (pc)), UNSPECIFIC);
      break;
    }

  /* Sanity-check the new SP.  */
  if (! ((ADDRESS_IN_STACK_P (new_sp)) && (ALIGNED_P (new_sp))))
    new_sp = 0;

  /* Sanity-check Free.  */
  if (! ((new_sp != 0)
	 && (ADDRESS_IN_HEAP_P (Free))
	 && (ALIGNED_P (Free))))
    Free = heap_alloc_limit;

  /* Encode the registers.  */
  (recovery_info . extra_trap_info) =
    (MAKE_POINTER_OBJECT (TC_NON_MARKED_VECTOR, Free));
  (*Free++) = (MAKE_OBJECT (TC_MANIFEST_NM_VECTOR, (2 + CONTEXT_NREGS)));
  (*Free++) = ((SCHEME_OBJECT) pc);
  (*Free++) = ((SCHEME_OBJECT) (context -> Rsp));
  {
    DWORD64 * scan = (& (context -> Rax));
    DWORD64 * end = (scan + CONTEXT_NREGS);
    while (scan < end)
      (*Free++) = ((SCHEME_OBJECT) (*scan++));
  }

  setup_trap_frame (trap, (&recovery_info), new_sp);
}

static void
setup_trap_frame (struct trap_description * trap,
		  struct trap_recovery_info * trinfo,
		  SCHEME_OBJECT * new_stack_pointer)
{
  uintptr_t saved_mask = GET_INT_MASK;
  SCHEME_OBJECT handler;
  SCHEME_OBJECT signal_name;

  SET_INTERRUPT_MASK (0);	/* To prevent GC for now. */

  handler
    = ((VECTOR_P (fixed_objects))
       ? (VECTOR_REF (fixed_objects, TRAP_HANDLER))
       : SHARP_F);
  if (!INTERPRETER_APPLICABLE_P (handler))
    {
      fprintf (stderr, "There is no trap handler for recovery!\n");
      fflush (stderr);
      termination_trap ();
    }

  signal_name = (char_pointer_to_string (trap -> signal_name));

  if (!FREE_OK_P (Free))
    REQUEST_GC (0);

  if (new_stack_pointer != 0)
    stack_pointer = new_stack_pointer;
  else
    {
      INITIALIZE_STACK ();
     Will_Push (CONTINUATION_SIZE);
      SET_RC (RC_END_OF_COMPUTATION);
      SET_EXP (SHARP_F);
      SAVE_CONT ();
     Pushed ();
    }

 Will_Push (7 + CONTINUATION_SIZE);
  STACK_PUSH (trinfo -> extra_trap_info);
  STACK_PUSH (trinfo -> pc_info_2);
  STACK_PUSH (trinfo -> pc_info_1);
  STACK_PUSH (trinfo -> state);
  STACK_PUSH (BOOLEAN_TO_OBJECT (new_stack_pointer != 0));
  STACK_PUSH (cons ((ulong_to_integer (trap -> code)),
		    (char_pointer_to_string (trap -> code_name))));
  STACK_PUSH (signal_name);
  SET_RC (RC_HARDWARE_TRAP);
  SET_EXP (long_to_integer (trap -> signo));
  SAVE_CONT ();
 Pushed ();

  if ((new_stack_pointer != 0)
      /* This may want to do it in other cases, but this may be enough. */
      && ((trinfo -> state) == STATE_COMPILED_CODE))
    stop_history ();
  history_register = (make_dummy_history ());

 Will_Push (STACK_ENV_EXTRA_SLOTS + 2);
  STACK_PUSH (signal_name);
  STACK_PUSH (handler);
  PUSH_APPLY_FRAME_HEADER (1);
 Pushed ();

  SET_INTERRUPT_MASK (saved_mask);
  abort_to_interpreter (PRIM_APPLY);
}

/* Where was the pc? */

static enum pc_location
classify_pc (uintptr_t pc,
	     SCHEME_OBJECT ** r_block_addr,
	     unsigned int * r_index)
{
  if (PC_ALIGNED_P (pc))
    {
      if (HEAP_ADDRESS_P ((SCHEME_OBJECT *) pc))
	{
	  SCHEME_OBJECT * block_addr = (find_heap_address (pc));
	  if (block_addr == 0)
	    return (pcl_unknown);
	  if (r_block_addr != 0)
	    (*r_block_addr) = block_addr;
	  return (pcl_heap);
	}
      if (ADDRESS_IN_CONSTANT_P ((SCHEME_OBJECT *) pc))
	{
	  SCHEME_OBJECT * block_addr = (find_constant_address (pc));
	  if (block_addr == 0)
	    return (pcl_unknown);
	  if (r_block_addr != 0)
	    (*r_block_addr) = block_addr;
	  return (pcl_constant);
	}
      if (ADDRESS_UCODE_P (pc))
	{
	  int index = (pc_to_builtin_index (pc));
	  if (index >= 0)
	    {
	      if (r_index != 0)
		(*r_index) = index;
	      return (pcl_builtin);
	    }
	  index = (pc_to_utility_index (pc));
	  if (index >= 0)
	    {
	      if (r_index != 0)
		(*r_index) = index;
	      return (pcl_utility);
	    }
	  if ((OBJECT_TYPE (GET_PRIMITIVE)) == TC_PRIMITIVE)
	    return (pcl_primitive);
	}
    }
  return (pcl_unknown);
}

SCHEME_OBJECT
find_ccblock (uintptr_t pc)
{
  SCHEME_OBJECT * block_addr;
  unsigned int index;

  block_addr = 0;
  classify_pc (pc, (&block_addr), (&index));
  return ((block_addr != 0) ? (MAKE_CC_BLOCK (block_addr)) : SHARP_F);
}

static SCHEME_OBJECT *
find_heap_address (uintptr_t pc)
{
  return (find_block_address (pc, heap_start));
}

static SCHEME_OBJECT *
find_constant_address (uintptr_t pc)
{
  return (find_block_address (pc, constant_start));
}

/* Find the compiled code block in area that contains `pc', by scanning
   sequentially the complete area.  For the time being, skip over
   manifest closures and linkage sections.  */

static SCHEME_OBJECT *
find_block_address (uintptr_t pc, SCHEME_OBJECT * area_start)
{
  SCHEME_OBJECT * pcp = ((SCHEME_OBJECT *) (pc &~ SCHEME_ALIGNMENT_MASK));
  SCHEME_OBJECT * first_valid = area_start;
  SCHEME_OBJECT * area = area_start;

  while (area < pcp)
    {
      SCHEME_OBJECT object = (*area);
      switch (OBJECT_TYPE (object))
	{
	case TC_LINKAGE_SECTION:
	  {
	    uintptr_t count = (linkage_section_count (object));
	    area += 1;
	    switch (linkage_section_type (object))
	      {
	      case LINKAGE_SECTION_TYPE_GLOBAL_OPERATOR:
	      case LINKAGE_SECTION_TYPE_OPERATOR:
		area += (count * UUO_LINK_SIZE);
		break;

	      default:
		area += count;
		break;
	      }
	  }
	  break;

	case TC_MANIFEST_CLOSURE:
	  area = (compiled_closure_objects (area + 1));
	  break;

	case TC_MANIFEST_NM_VECTOR:
	  {
	    uintptr_t count = (OBJECT_DATUM (object));
	    if ((area + (count + 1)) < pcp)
	      {
		area += (count + 1);
		first_valid = area;
	      }
	    else
	      {
		SCHEME_OBJECT * block = (area - 1);
		return
		  (((area != first_valid)
		    && (((OBJECT_TYPE (*block)) == TC_MANIFEST_VECTOR)
			|| ((OBJECT_TYPE (*block)) == FIXNUM_MARKER))
		    && ((OBJECT_DATUM (*block)) >= (count + 1))
		    && (plausible_cc_block_p (block)))
		   ? block
		   : 0);
	      }
	  }
	  break;

	default:
	  area += 1;
	  break;
	}
    }
  return (0);
}
