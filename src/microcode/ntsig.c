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


/* Keyboard interrupts and the polling timer.  */

#include "scheme.h"
#include "prims.h"
#include "ossig.h"
#include "osctty.h"
#include "ostty.h"
#include "nt.h"
#include "ntio.h"
#include "ntconsole.h"

/* Signal mask manipulation: Windows has no signals to block.  */

void
preserve_signal_mask (void)
{
}

void
block_signals (void)
{
}

void
unblock_signals (void)
{
}

/* Keyboard interrupts

   The console's reader thread (ntconsole.c) looks each control
   character up in keyboard_interrupt_table, as a Unix tty driver does
   with ISIG.  The table maps a character to the interrupt it requests,
   by the runtime's names for them (the characters below).  */

#define CONTROL_B_INTERRUPT_CHAR	'B'
#define CONTROL_G_INTERRUPT_CHAR	'G'
#define CONTROL_U_INTERRUPT_CHAR	'U'
#define CONTROL_X_INTERRUPT_CHAR	'X'
#define INTERACTIVE_INTERRUPT_CHAR	'!'
#define TERMINATE_INTERRUPT_CHAR	'@'
#define NO_INTERRUPT_CHAR		'0'

#define KB_INT_TABLE_SIZE		256

/* Ctrl-Break arrives through the console's control handler, not as a
   character; its channel below has this placeholder, which is never
   put in the table.  */
#define CONTROL_BREAK			'\0'
#define CONTROL_B			'\002'
#define CONTROL_C			'\003'
#define CONTROL_G			'\007'
#define CONTROL_U			'\025'
#define CONTROL_X			'\030'

#define CONTROL_B_ENABLE		(0x1)
#define CONTROL_G_ENABLE		(0x2)
#define CONTROL_U_ENABLE		(0x4)
#define CONTROL_X_ENABLE		(0x8)
#define INTERACTIVE_INTERRUPT_ENABLE	(0x10)
#define TERMINATE_INTERRUPT_ENABLE	(0x20)

static unsigned char keyboard_interrupt_table[KB_INT_TABLE_SIZE];
static unsigned char keyboard_interrupt_enables;

void
OS_ctty_get_interrupt_enables (Tinterrupt_enables * mask)
{
  *mask = ((Tinterrupt_enables) keyboard_interrupt_enables);
}

void
OS_ctty_set_interrupt_enables (Tinterrupt_enables * mask)
{
  /* Kludge: ctl-break always enabled. */
  keyboard_interrupt_enables = (((unsigned char) (* mask))
				| TERMINATE_INTERRUPT_ENABLE);
}

#define NUM_INT_CHANNELS 6

static cc_t int_chars[NUM_INT_CHANNELS];
static cc_t int_handlers[NUM_INT_CHANNELS];

static void
update_interrupt_characters (void)
{
  int i;

  for (i = 0; i < KB_INT_TABLE_SIZE; i++)
    keyboard_interrupt_table[i] = NO_INTERRUPT_CHAR;

  for (i = 0; i < NUM_INT_CHANNELS; i++)
  {
    unsigned char handler;

    switch (int_handlers[i])
    {
      case interrupt_handler_control_b:
        handler = CONTROL_B_INTERRUPT_CHAR;
	break;

      case interrupt_handler_control_g:
        handler = CONTROL_G_INTERRUPT_CHAR;
	break;

      case interrupt_handler_control_u:
        handler = CONTROL_U_INTERRUPT_CHAR;
	break;

      case interrupt_handler_control_x:
        handler = CONTROL_X_INTERRUPT_CHAR;
	break;

      case interrupt_handler_interactive:
        handler = INTERACTIVE_INTERRUPT_CHAR;
	break;

      case interrupt_handler_terminate:
	handler = TERMINATE_INTERRUPT_CHAR;
	break;

      default:
        handler = NO_INTERRUPT_CHAR;
	break;
    }
    /* NUL (C-@, C-SPC) stays an ordinary character.  */
    if (int_chars[i] != CONTROL_BREAK)
      keyboard_interrupt_table[(int) (int_chars[i])] = handler;
  }
}

unsigned int
OS_ctty_num_int_chars (void)
{
  return (NUM_INT_CHANNELS);
}

cc_t *
OS_ctty_get_int_chars (void)
{
  return (&int_chars[0]);
}

void
OS_ctty_set_int_chars (cc_t * new_int_chars)
{
  int i;

  for (i = 0; i < NUM_INT_CHANNELS; i++)
    int_chars[i] = new_int_chars[i];
  update_interrupt_characters ();
}

cc_t *
OS_ctty_get_int_char_handlers (void)
{
  return (&int_handlers[0]);
}

void
OS_ctty_set_int_char_handlers (cc_t * new_int_handlers)
{
  int i;

  for (i = 0; i < NUM_INT_CHANNELS; i++)
    int_handlers[i] = new_int_handlers[i];
  update_interrupt_characters ();
}

static void
initialize_keyboard_interrupt_table (void)
{
  /* The default interrupt characters.  C-c aborts to top level, as
     C-g does: what C-c is expected to do in a console.  (Unix's
     microcode asks what to do instead.)  */
  int_chars[0] = CONTROL_B;
  int_handlers[0] = ((unsigned char) interrupt_handler_control_b);
  int_chars[1] = CONTROL_G;
  int_handlers[1] = ((unsigned char) interrupt_handler_control_g);
  int_chars[2] = CONTROL_U;
  int_handlers[2] = ((unsigned char) interrupt_handler_control_u);
  int_chars[3] = CONTROL_X;
  int_handlers[3] = ((unsigned char) interrupt_handler_control_x);
  int_chars[4] = CONTROL_C;
  int_handlers[4] = ((unsigned char) interrupt_handler_control_g);
  int_chars[5] = CONTROL_BREAK;
  int_handlers[5] = ((unsigned char) interrupt_handler_terminate);
  keyboard_interrupt_enables =
    (CONTROL_B_ENABLE | CONTROL_G_ENABLE
     | CONTROL_U_ENABLE | CONTROL_X_ENABLE
     | INTERACTIVE_INTERRUPT_ENABLE
     | TERMINATE_INTERRUPT_ENABLE);
  update_interrupt_characters ();
}

static int hard_attn_limit = 2;
static int hard_attn_counter = 0;

cc_t
OS_tty_map_interrupt_char (cc_t int_char)
{
  /* Scheme got a keyboard interrupt, reset the hard attention counter. */
  hard_attn_counter = 0;
  return (int_char);
}

static void
write_stderr (const char * string)
{
  DWORD written;
  (void) WriteFile ((GetStdHandle (STD_ERROR_HANDLE)), string,
		    (strlen (string)), (&written), 0);
}

extern void tty_set_next_interrupt_char (cc_t);

#define REQUEST_INTERRUPT_IF_ENABLED(mask) do				\
{									\
  if (keyboard_interrupt_enables & (mask))				\
    tty_set_next_interrupt_char ((cc_t) interrupt_char);		\
} while (0)

/* Whether the console's reader takes C out of the input as an
   interrupt character.  */

bool
NT_interrupt_char_p (unsigned char c)
{
  return ((keyboard_interrupt_table[c]) != NO_INTERRUPT_CHAR);
}

/* Called by the console's threads: the reader with a character, the
   control handler with -2 for Ctrl-Break.  Then wakes Scheme's thread,
   which may be waiting for input.  */

void
signal_keyboard_character_interrupt (int c)
{
  if (c == -2)
  {
    /* Ctrl-Break: like C-g, but a second one before Scheme has taken
       the first ends Scheme.  This runs on the control handler's
       thread, so it must not run Scheme's termination, which belongs
       to Scheme's thread; it puts the console back and exits.  */
    if (keyboard_interrupt_enables & TERMINATE_INTERRUPT_ENABLE)
    {
      hard_attn_counter += 1;
      if (hard_attn_counter >= hard_attn_limit)
      {
	write_stderr ("\nTerminating Scheme!\n");
	NT_restore_console ();
	ExitProcess (1);
      }
      tty_set_next_interrupt_char (CONTROL_G_INTERRUPT_CHAR);
    }
  }

  else if ((c >= 0) && (c < KB_INT_TABLE_SIZE))
  {
    int interrupt_char;

    interrupt_char = keyboard_interrupt_table[c];

    switch (interrupt_char)
    {
      case CONTROL_B_INTERRUPT_CHAR:
	REQUEST_INTERRUPT_IF_ENABLED (CONTROL_B_ENABLE);
	break;

      case CONTROL_G_INTERRUPT_CHAR:
	REQUEST_INTERRUPT_IF_ENABLED (CONTROL_G_ENABLE);
	break;

      case CONTROL_U_INTERRUPT_CHAR:
	REQUEST_INTERRUPT_IF_ENABLED (CONTROL_U_ENABLE);
	break;

      case CONTROL_X_INTERRUPT_CHAR:
	REQUEST_INTERRUPT_IF_ENABLED (CONTROL_X_ENABLE);
	break;

      case INTERACTIVE_INTERRUPT_CHAR:
	/* Only if the runtime asks for it: print the choices.  */
	if (keyboard_interrupt_enables & INTERACTIVE_INTERRUPT_ENABLE)
	  write_stderr ("\nInterrupt choices are:\n"
			"C-G interrupt:   ^G (abort to top level)\n"
			"C-X interrupt:   ^X (abort)\n"
			"C-B interrupt:   ^B (break)\n"
			"C-U interrupt:   ^U (up)\n"
			"(exit) to exit Scheme\n");
	break;
    }
  }
  PostThreadMessage (NT_scheme_thread_id, WM_SCHEME_INPUT, 0, 0);
}

void
OS_restartable_exit (void)
{
}

/* The polling timer

   A thread requests the polling interrupt (INT_Global_1) when the
   nearest of Scheme's timers is due (ntenv.c), and every POLL_PERIOD
   milliseconds while Scheme runs (not while it waits for a message,
   ntio.c), and posts a message that wakes Scheme's thread if it is
   waiting.  The interrupt's handler, the primitive below, empties
   Scheme's message queue and runs Scheme's timers.  The thread waits on
   a high-resolution waitable timer, where Windows has one (since 10
   1803): an ordinary wait ends only on a tick of the system timer,
   every 15.6 ms.  */

#define POLL_PERIOD NT_POLL_PERIOD

#ifndef CREATE_WAITABLE_TIMER_HIGH_RESOLUTION
#  define CREATE_WAITABLE_TIMER_HIGH_RESOLUTION 0x00000002
#endif

static HANDLE timer_thread = 0;
static HANDLE timer_wakeup = 0;	/* set when the deadline changes */
static HANDLE timer_waitable = 0;
static volatile LONG timer_exit = 0;
static volatile LONGLONG timer_deadline = 0; /* usecs; 0: none */

/* The nearest deadline of Scheme's timers, from Scheme's thread.  */

void
NT_set_timer_deadline (ULONGLONG deadline)
{
  InterlockedExchange64 ((&timer_deadline), ((LONGLONG) deadline));
  if (timer_wakeup != 0)
    SetEvent (timer_wakeup);
}

static DWORD WINAPI
timer_thread_proc (LPVOID arg)
{
  ULONGLONG next_poll = ((NT_real_time_usecs ()) + (POLL_PERIOD * 1000));
  ULONGLONG polled = 0;		/* the deadline last polled for */
  (void) arg;
  while (!timer_exit)
    {
      ULONGLONG now = (NT_real_time_usecs ());
      ULONGLONG deadline = ((ULONGLONG) timer_deadline);
      ULONGLONG until = next_poll;
      if ((deadline != 0) && (deadline != polled) && (deadline < until))
	until = deadline;
      if (now >= until)
	{
	  /* The handler moves or clears the deadline; until then, only
	     the polls every POLL_PERIOD.  */
	  int due = (until == deadline);
	  if (due)
	    polled = deadline;
	  if (now >= next_poll)
	    next_poll = (now + (POLL_PERIOD * 1000));
	  if (due || (!NT_scheme_waiting))
	    {
	      REQUEST_INTERRUPT (INT_Global_1);
	      PostThreadMessage (NT_scheme_thread_id, WM_SCHEME_INTERRUPT,
				 0, 0);
	    }
	}
      else
	{
	  HANDLE handles [2];
	  LARGE_INTEGER due;
	  (due . QuadPart) = (- ((LONGLONG) ((until - now) * 10))); /* 100 ns */
	  SetWaitableTimer (timer_waitable, (&due), 0, 0, 0, FALSE);
	  (handles[0]) = timer_wakeup;
	  (handles[1]) = timer_waitable;
	  /* POLL_PERIOD at most, should the waitable timer fail.  */
	  (void) WaitForMultipleObjects (2, handles, FALSE, POLL_PERIOD);
	}
    }
  return (0);
}

static void
flush_timer (void)
{
  if (timer_thread != 0)
    {
      timer_exit = 1;
      SetEvent (timer_wakeup);
      (void) WaitForSingleObject (timer_thread, INFINITE);
      CloseHandle (timer_thread);
      timer_thread = 0;
    }
}

/* Scheme's thread receives only the messages above (it has no
   windows; graphics windows have a thread of their own), so emptying
   the queue keeps it from filling up.  */

void
NT_empty_message_queue (void)
{
  MSG m;
  while (PeekMessage ((&m), 0, 0, 0, PM_REMOVE))
    DispatchMessage (&m);
}

extern void low_level_timer_tick (void);

DEFINE_PRIMITIVE ("MICROCODE-POLL-INTERRUPT-HANDLER", Prim_microcode_poll_interrupt_handler, 2, 2,
  "The handler of the polling interrupt (INT_Global_1).")
{
  PRIMITIVE_HEADER (2);
  NT_empty_message_queue ();
  low_level_timer_tick ();
  CLEAR_INTERRUPT (INT_Global_1);
  PRIMITIVE_RETURN (UNSPECIFIC);
}

/* Install that handler, whichever runtime is running (hooks.c).  */

void
NT_initialize_fov (SCHEME_OBJECT fov)
{
  SCHEME_OBJECT iv = (VECTOR_REF (fov, SYSTEM_INTERRUPT_VECTOR));
  SCHEME_OBJECT imv = (VECTOR_REF (fov, FIXOBJ_INTERRUPT_MASK_VECTOR));
  if (! ((VECTOR_P (iv)) && (VECTOR_P (imv))
	 && ((VECTOR_LENGTH (iv)) > Global_1_Level)
	 && ((VECTOR_LENGTH (imv)) > Global_1_Level)))
    return;
  VECTOR_SET (iv, Global_1_Level,
	      (make_primitive ("MICROCODE-POLL-INTERRUPT-HANDLER", 2)));
  VECTOR_SET (imv, Global_1_Level,
	      (long_to_integer (INT_Stack_Overflow | INT_Global_GC | INT_GC)));
}

void
NT_initialize_signals (void)
{
  initialize_keyboard_interrupt_table ();
  timer_exit = 0;
  if (timer_wakeup == 0)
    timer_wakeup = (CreateEvent (0, FALSE, FALSE, 0));
  if (timer_waitable == 0)
    timer_waitable
      = (CreateWaitableTimerExW (0, 0, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION,
				 TIMER_ALL_ACCESS));
  if (timer_waitable == 0)
    timer_waitable = (CreateWaitableTimerW (0, FALSE, 0));
  (void) NT_real_time_usecs ();	/* its frequency read, before the thread */
  if ((timer_wakeup != 0) && (timer_waitable != 0))
    timer_thread = (CreateThread (0, 0, timer_thread_proc, 0, 0, 0));
  if (timer_thread == 0)
  {
    outf_fatal ("Unable to start the timer thread.\n");
    outf_flush_fatal ();
    abort ();
  }
}

extern void NT_restore_signals (void);

void
NT_restore_signals (void)
{
  flush_timer ();
}
