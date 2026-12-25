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

/* The console: Scheme's terminal on the standard handles.

   Standard input is read by a thread, into a queue, so that Scheme can
   ask whether input is ready (select) and wait for it while still
   taking interrupts.  When standard input is a console, the console
   is kept in raw mode with virtual-terminal input: every key arrives
   at once, cursor and function keys as VT escape sequences, and
   output may use VT sequences.  A small line discipline, applied as
   Scheme reads, gives the "buffered" (cooked) mode that a Unix tty
   driver gives: echo, erase, kill-line, erase-word, and end of file;
   "nonbuffered" mode hands over each character as it is typed, which
   is what a line editor written in Scheme wants.  Interrupt
   characters (C-c, C-g, ...) are recognized as they arrive, in both
   modes, as ISIG does on Unix.

   When standard input is a pipe or a file, its bytes are passed on
   untouched, and its channel says so (the runtime echoes input from a
   file, and the line editor works only on a terminal); but an
   interrupt character on a line of its own from a pipe is taken out as
   from a console.  Text is UTF-8 throughout.  */

#include "scheme.h"
#include "prims.h"
#include "nt.h"
#include "ntio.h"
#include "ostty.h"
#include "ntconsole.h"

static HANDLE in_handle = INVALID_HANDLE_VALUE;
static HANDLE out_handle = INVALID_HANDLE_VALUE;
static bool in_console_p = false;
static bool out_console_p = false;
static bool in_pipe_p = false;
static bool pipe_line_start = true;	/* the next byte from the pipe
					   starts a line */

static bool modes_saved = false;
static DWORD saved_in_mode;
static DWORD saved_out_mode;
static UINT saved_out_cp;

/* The queue of bytes read by the reader thread.  */
static CRITICAL_SECTION queue_lock;
static unsigned char * queue;
static size_t queue_start;
static size_t queue_end;
static size_t queue_size;
static bool queue_eof = false;
#define QUEUE_LIMIT (1024 * 1024)
static HANDLE queue_space;	/* set when the queue has room */

/* The line being edited, and the completed line being handed over.  */
#define LINE_SIZE 4096
static unsigned char line [LINE_SIZE];
static size_t line_length = 0;
static size_t line_delivered = 0;
static bool line_complete = false;
static unsigned int escape_state = 0;

/* A program may be started without a standard handle: GetStdHandle
   then gives 0 or INVALID_HANDLE_VALUE.  */

static bool
valid_handle_p (HANDLE h)
{
  return ((h != 0) && (h != INVALID_HANDLE_VALUE));
}

/* Queue */

static void
queue_append (const unsigned char * bytes, size_t n)
{
  while (1)
    {
      EnterCriticalSection (&queue_lock);
      if ((queue_end - queue_start) < QUEUE_LIMIT)
	break;
      ResetEvent (queue_space);
      LeaveCriticalSection (&queue_lock);
      WaitForSingleObject (queue_space, INFINITE);
    }
  if ((queue_size - queue_end) < n)
    {
      size_t used = (queue_end - queue_start);
      if (queue_start > 0)
	{
	  memmove (queue, (queue + queue_start), used);
	  queue_start = 0;
	  queue_end = used;
	}
      if ((queue_size - queue_end) < n)
	{
	  size_t new_size = (queue_size * 2);
	  unsigned char * grown;
	  while ((new_size - queue_end) < n)
	    new_size *= 2;
	  grown = (realloc (queue, new_size));
	  /* This thread cannot signal a Scheme error, and dropping the
	     input would garble what Scheme reads.  */
	  if (grown == 0)
	    {
	      outf_fatal ("\nOut of memory for console input.\n");
	      outf_flush_fatal ();
	      abort ();
	    }
	  queue = grown;
	  queue_size = new_size;
	}
    }
  memcpy ((queue + queue_end), bytes, n);
  queue_end += n;
  LeaveCriticalSection (&queue_lock);
  PostThreadMessage (NT_scheme_thread_id, WM_SCHEME_INPUT, 0, 0);
}

static void
queue_mark_eof (void)
{
  EnterCriticalSection (&queue_lock);
  queue_eof = true;
  LeaveCriticalSection (&queue_lock);
  PostThreadMessage (NT_scheme_thread_id, WM_SCHEME_INPUT, 0, 0);
}

/* Take up to N bytes from the queue.  Returns the number taken, 0 at
   end of file, or -1 if the queue is empty.  */

static intptr_t
queue_take (unsigned char * buffer, size_t n)
{
  intptr_t result;
  EnterCriticalSection (&queue_lock);
  {
    size_t used = (queue_end - queue_start);
    if (used > 0)
      {
	if (n > used)
	  n = used;
	memcpy (buffer, (queue + queue_start), n);
	queue_start += n;
	if (queue_start == queue_end)
	  queue_start = (queue_end = 0);
	SetEvent (queue_space);
	result = n;
      }
    else
      result = (queue_eof ? 0 : -1);
  }
  LeaveCriticalSection (&queue_lock);
  return (result);
}

/* Reader thread */

/* The length of the line end at SCAN, before END, or 0.  */
static size_t
line_end_length (const unsigned char * scan, const unsigned char * end)
{
  if ((scan < end) && ((*scan) == '\n'))
    return (1);
  if (((scan + 1) < end) && ((*scan) == '\r') && ((scan[1]) == '\n'))
    return (2);
  return (0);
}

static void
deliver_input (const unsigned char * bytes, size_t n)
{
  /* Interrupt characters are taken out of console input as they
     arrive; from a pipe, only one on a line of its own, read at once
     with its line end, which goes too ("\003\n").  That is how an
     editor that cannot send a signal interrupts: Neovim's Conjure,
     whose SIGINT ends a process on Windows.  */
  if (in_console_p || in_pipe_p)
    {
      const unsigned char * start = bytes;
      const unsigned char * scan = bytes;
      const unsigned char * end = (bytes + n);
      while (scan < end)
	{
	  unsigned char c = (*scan);
	  size_t line_end = 0;
	  if ((c < 0x20)
	      && (NT_interrupt_char_p (c))
	      && (in_console_p
		  || (pipe_line_start
		      && ((line_end = (line_end_length ((scan + 1), end)))
			  > 0))))
	    {
	      if (scan > start)
		queue_append (start, (scan - start));
	      signal_keyboard_character_interrupt (c);
	      scan += line_end;
	      start = (scan + 1);
	    }
	  else
	    pipe_line_start = (c == '\n');
	  scan += 1;
	}
      if (scan > start)
	queue_append (start, (scan - start));
    }
  else
    queue_append (bytes, n);
}

static DWORD WINAPI
console_reader (LPVOID arg)
{
  WCHAR wbuffer [1024];
  char buffer [(sizeof (wbuffer)) * 2];
  WCHAR pending_high = 0;
  (void) arg;
  while (1)
    {
      DWORD n_read;
      WCHAR * wstart = wbuffer;
      int n_bytes;
      if (pending_high != 0)
	{
	  (*wstart++) = pending_high;
	  pending_high = 0;
	}
      if (!ReadConsoleW (in_handle, wstart,
			 ((sizeof (wbuffer)) / (sizeof (WCHAR))
			  - (wstart - wbuffer)),
			 (&n_read), 0))
	break;
      n_read += (wstart - wbuffer);
      if (n_read == 0)
	continue;
      /* Keep a trailing high surrogate for the next round.  */
      if (((wbuffer [n_read - 1]) >= 0xD800)
	  && ((wbuffer [n_read - 1]) < 0xDC00))
	pending_high = (wbuffer [--n_read]);
      if (n_read == 0)
	continue;
      n_bytes = (WideCharToMultiByte (CP_UTF8, 0, wbuffer, n_read,
				      buffer, (sizeof (buffer)), 0, 0));
      if (n_bytes > 0)
	deliver_input (((unsigned char *) buffer), n_bytes);
    }
  queue_mark_eof ();
  return (0);
}

static DWORD WINAPI
stream_reader (LPVOID arg)
{
  unsigned char buffer [4096];
  (void) arg;
  while (1)
    {
      DWORD n_read;
      if (!ReadFile (in_handle, buffer, (sizeof (buffer)), (&n_read), 0))
	break;
      if (n_read == 0)
	break;
      deliver_input (buffer, n_read);
    }
  queue_mark_eof ();
  return (0);
}

/* Line discipline */

static void
echo (const char * s, size_t n)
{
  DWORD written;
  if (out_console_p)
    (void) WriteFile (out_handle, s, n, (&written), 0);
}

/* Echo the last character of the line once all of its bytes are in.  */

static void
echo_last_char (void)
{
  size_t start = (line_length - 1);
  unsigned char lead;
  size_t length;
  while ((start > 0) && (((line [start]) & 0xC0) == 0x80)
	 && ((line_length - start) < 4))
    start -= 1;
  lead = (line [start]);
  length = (((lead & 0xE0) == 0xC0) ? 2
	    : ((lead & 0xF0) == 0xE0) ? 3
	    : ((lead & 0xF8) == 0xF0) ? 4
	    : 1);
  if ((line_length - start) >= length)
    echo (((const char *) (line + start)), (line_length - start));
}

static void
echo_erase (size_t n_chars)
{
  while (n_chars-- > 0)
    echo ("\b \b", 3);
}

/* The length in bytes of the last character of the line.  */

static size_t
last_char_length (void)
{
  size_t i = line_length;
  if (i == 0)
    return (0);
  i -= 1;
  while ((i > 0) && (((line [i]) & 0xC0) == 0x80))
    i -= 1;
  return (line_length - i);
}

static void
erase_char (void)
{
  size_t n = (last_char_length ());
  if (n > 0)
    {
      line_length -= n;
      echo_erase (1);
    }
}

static bool
word_char_p (unsigned char c)
{
  return ((c != ' ') && (c != '\t'));
}

/* Feed one byte to the line discipline.  */

static void
discipline (unsigned char c)
{
  /* Swallow escape sequences (cursor and function keys).  */
  if (escape_state == 1)
    {
      escape_state = (((c == '[') || (c == 'O')) ? 2 : 0);
      return;
    }
  if (escape_state == 2)
    {
      if ((c >= 0x40) && (c <= 0x7E))
	escape_state = 0;
      return;
    }
  switch (c)
    {
    case '\033':
      escape_state = 1;
      return;
    case '\r':
    case '\n':
      if (line_length < LINE_SIZE)
	(line [line_length++]) = '\n';
      echo ("\r\n", 2);
      line_complete = true;
      return;
    case '\b':
    case 0x7F:
      erase_char ();
      return;
    case 0x15:			/* C-u: kill line */
      while (line_length > 0)
	erase_char ();
      return;
    case 0x17:			/* C-w: erase word */
      while ((line_length > 0) && (!word_char_p (line [line_length - 1])))
	erase_char ();
      while ((line_length > 0) && (word_char_p (line [line_length - 1])))
	erase_char ();
      return;
    case 0x04:			/* C-d */
    case 0x1A:			/* C-z */
      /* End of file: hand over what there is, perhaps nothing.  */
      line_complete = true;
      return;
    default:
      if ((c < 0x20) && (c != '\t'))
	return;
      if (line_length < (LINE_SIZE - 1))
	{
	  (line [line_length++]) = c;
	  echo_last_char ();
	}
      return;
    }
}

/* Run the line discipline over queued input until a line is
   complete.  Returns true if a line (perhaps empty, meaning end of
   file) is ready to hand over.  */

static bool
fill_line (void)
{
  while (!line_complete)
    {
      unsigned char c;
      intptr_t n = (queue_take ((&c), 1));
      if (n < 0)
	return (false);
      if (n == 0)
	{
	  line_complete = true;
	  break;
	}
      discipline (c);
    }
  return (true);
}

static bool
cooked_p (Tchannel channel)
{
  return (in_console_p && (CHANNEL_BUFFERED (channel)));
}

/* Channel operations */

/* Hand over up to N bytes of the line in hand.  */

static size_t
hand_over_line (unsigned char * buffer, size_t n)
{
  size_t available = (line_length - line_delivered);
  if (n > available)
    n = available;
  memcpy (buffer, (line + line_delivered), n);
  line_delivered += n;
  if (line_delivered == line_length)
    {
      line_length = 0;
      line_delivered = 0;
      line_complete = false;
    }
  return (n);
}

static intptr_t
console_take (Tchannel channel, unsigned char * buffer, size_t n)
{
  if (cooked_p (channel))
    return ((fill_line ()) ? ((intptr_t) (hand_over_line (buffer, n))) : -1);
  if (line_complete || (line_length > 0))
    {
      /* Switched to raw mode with a line in hand: hand it over.  */
      size_t taken = (hand_over_line (buffer, n));
      if (taken > 0)
	return (taken);
    }
  return (queue_take (buffer, n));
}

static void
wait_for_input (void)
{
  NT_wait_for_message (false);
}

static long
console_channel_read (Tchannel channel, void * buffer, unsigned long n)
{
  while (1)
    {
      intptr_t result = (console_take (channel, buffer, n));
      if (result >= 0)
	return (result);
      if (CHANNEL_NONBLOCKING (channel))
	return (CHANNEL_N_READ_WOULD_BLOCK);
      if (pending_interrupts_p ())
	deliver_pending_interrupts ();
      wait_for_input ();
    }
}

static long
console_channel_n_read (Tchannel channel)
{
  if (cooked_p (channel))
    {
      if (!fill_line ())
	return (CHANNEL_N_READ_WOULD_BLOCK);
      return (line_length - line_delivered);
    }
  if (line_length > line_delivered)
    return (line_length - line_delivered);
  {
    long n;
    EnterCriticalSection (&queue_lock);
    n = (queue_end - queue_start);
    if ((n == 0) && (!queue_eof))
      n = CHANNEL_N_READ_WOULD_BLOCK;
    LeaveCriticalSection (&queue_lock);
    return (n);
  }
}

static long
console_channel_write (Tchannel channel, const void * buffer,
		       unsigned long n_bytes)
{
  HANDLE handle = (CHANNEL_HANDLE (channel));
  DWORD n_written;
  /* No standard handle (a program started without one): discard.  */
  if (!valid_handle_p (handle))
    return (n_bytes);
  if (!WriteFile (handle, buffer, n_bytes, (&n_written), 0))
    {
      DWORD code = (GetLastError ());
      /* The reader of a pipe has gone.  Standard output's, as in
	 "mit-scheme script.scm | head -1" or an editor that has
	 closed its end: Scheme ends at once and quietly, with the
	 status a shell gives a program that SIGPIPE ends (128 + 13),
	 as on Unix.  Its input may never end.  Standard error's: the
	 output is discarded, so that an error's report to it does
	 not loop.  */
      if ((code == ERROR_BROKEN_PIPE) || (code == ERROR_NO_DATA))
	{
	  if (handle == out_handle)
	    {
	      NT_restore_console ();
	      ExitProcess (128 + 13);
	    }
	  return (n_bytes);
	}
      NT_error_api_call (code, apicall_WriteFile);
    }
  return (n_written);
}

static void
console_channel_close (Tchannel channel, int errorp)
{
  /* The standard handles stay open.  */
  (void) channel;
  (void) errorp;
}

void
NT_console_flush_input (void)
{
  unsigned char buffer [256];
  /* Only typeahead at a console is discarded; as on Unix, flushing a
     pipe or a file does nothing.  */
  if (!in_console_p)
    return;
  while ((queue_take (buffer, (sizeof (buffer)))) > 0)
    ;
  line_length = 0;
  line_delivered = 0;
  line_complete = false;
  escape_state = 0;
}

void
NT_console_size (unsigned int * columns, unsigned int * rows)
{
  CONSOLE_SCREEN_BUFFER_INFO info;
  if (out_console_p && (GetConsoleScreenBufferInfo (out_handle, (&info))))
    {
      (*columns) = (((info . srWindow) . Right) - ((info . srWindow) . Left) + 1);
      (*rows) = (((info . srWindow) . Bottom) - ((info . srWindow) . Top) + 1);
    }
  else
    {
      (*columns) = 80;
      (*rows) = 24;
    }
}

/* The cursor's place in the console window, from its top left (0, 0).  */
void
NT_console_cursor (unsigned int * column, unsigned int * row)
{
  CONSOLE_SCREEN_BUFFER_INFO info;
  if (out_console_p && (GetConsoleScreenBufferInfo (out_handle, (&info))))
    {
      (*column) = (((info . dwCursorPosition) . X) - ((info . srWindow) . Left));
      (*row) = (((info . dwCursorPosition) . Y) - ((info . srWindow) . Top));
    }
  else
    {
      (*column) = 0;
      (*row) = 0;
    }
}

/* The text of the console window's rows as far as the cursor's, as
   UTF-8, with a newline between two, and the cursor's column.  The
   caller frees it.  0 if it cannot be read, or if the window has been
   scrolled away from the cursor.  In a pseudoconsole (Windows Terminal,
   WezTerm) this is the console host's own copy of the screen.  */
char *
NT_console_read_screen (unsigned int * column)
{
  CONSOLE_SCREEN_BUFFER_INFO info;
  if (! (out_console_p && (GetConsoleScreenBufferInfo (out_handle, (&info)))))
    return (0);
  {
    COORD cursor = (info . dwCursorPosition);
    SMALL_RECT window = (info . srWindow);
    int columns = ((window . Right) - (window . Left) + 1);
    int rows = ((cursor . Y) - (window . Top) + 1);
    WCHAR * row;
    char * text;
    char * p;
    int y;
    if ((columns <= 0) || (rows <= 0) || ((cursor . Y) > (window . Bottom))
	|| ((window . Left) != 0))
      return (0);
    row = (malloc (columns * (sizeof (WCHAR))));
    /* A UTF-16 unit is at most three bytes of UTF-8.  */
    text = (malloc ((((size_t) rows) * ((columns * 3) + 1)) + 1));
    if ((row == 0) || (text == 0))
      goto fail;
    p = text;
    for (y = 0; (y < rows); y += 1)
      {
	COORD start;
	DWORD n;
	(start . X) = 0;
	(start . Y) = ((SHORT) ((window . Top) + y));
	if (!ReadConsoleOutputCharacterW (out_handle, row, columns, start, (&n)))
	  goto fail;
	if (y > 0)
	  (*p++) = '\n';
	if (n > 0)
	  p += (WideCharToMultiByte (CP_UTF8, 0, row, n, p, (columns * 3), 0, 0));
      }
    (*p) = '\0';
    free (row);
    (*column) = (cursor . X);
    return (text);
  fail:
    free (row);
    free (text);
    return (0);
  }
}

/* Initialization */

static BOOL WINAPI
console_control_handler (DWORD type)
{
  switch (type)
    {
    case CTRL_C_EVENT:
      signal_keyboard_character_interrupt ('\003');
      return (TRUE);
    case CTRL_BREAK_EVENT:
      signal_keyboard_character_interrupt (-2);
      return (TRUE);
    default:
      return (FALSE);
    }
}

/* The channel type of a standard handle: a terminal only if it is a
   console.  */

static enum channel_type
std_handle_type (HANDLE handle)
{
  DWORD mode;
  if (!valid_handle_p (handle))
    return (channel_type_unknown);
  if (GetConsoleMode (handle, (&mode)))
    return (channel_type_terminal);
  switch (GetFileType (handle))
    {
    case FILE_TYPE_DISK: return (channel_type_file);
    case FILE_TYPE_PIPE: return (channel_type_win32_anonymous_pipe);
    default: return (channel_type_unknown);
    }
}

/* Whether CHANNEL is the console's, whose reader posts a message to
   Scheme's thread for each input (queue_add).  */

bool
NT_console_channel_p (Tchannel channel)
{
  return ((CHANNEL_CLASS_OP_READ (CHANNEL_CLASS (channel)))
	  == console_channel_read);
}

static channel_class_t *
make_console_class (HANDLE handle)
{
  channel_class_t * class = (OS_malloc (sizeof (channel_class_t)));
  (CHANNEL_CLASS_TYPE (class)) = (std_handle_type (handle));
  (CHANNEL_CLASS_OP_READ (class)) = console_channel_read;
  (CHANNEL_CLASS_OP_WRITE (class)) = console_channel_write;
  (CHANNEL_CLASS_OP_CLOSE (class)) = console_channel_close;
  (CHANNEL_CLASS_OP_N_READ (class)) = console_channel_n_read;
  return (class);
}

static Tchannel
make_std_channel (HANDLE handle)
{
  Tchannel channel = (NT_make_channel (handle, (make_console_class (handle))));
  (CHANNEL_INTERNAL (channel)) = 1;
  (CHANNEL_COOKED (channel)) = 0;	/* no CR/LF mapping */
  return (channel);
}

void
NT_initialize_console (Tchannel * in_r, Tchannel * out_r, Tchannel * err_r)
{
  HANDLE err_handle = (GetStdHandle (STD_ERROR_HANDLE));
  DWORD mode;

  InitializeCriticalSection (&queue_lock);
  queue_size = 4096;
  queue = (malloc (queue_size));
  queue_start = (queue_end = 0);
  queue_space = (CreateEvent (0, TRUE, TRUE, 0));

  in_handle = (GetStdHandle (STD_INPUT_HANDLE));
  out_handle = (GetStdHandle (STD_OUTPUT_HANDLE));
  in_console_p = ((valid_handle_p (in_handle))
		  && (GetConsoleMode (in_handle, (&mode))));
  out_console_p = ((valid_handle_p (out_handle))
		   && (GetConsoleMode (out_handle, (&mode))));
  in_pipe_p = ((std_handle_type (in_handle))
	       == channel_type_win32_anonymous_pipe);

  /* Console input is read as UTF-16 (ReadConsoleW); output is written
     as UTF-8.  */
  if (out_console_p)
    {
      saved_out_cp = (GetConsoleOutputCP ());
      SetConsoleOutputCP (CP_UTF8);
      GetConsoleMode (out_handle, (&saved_out_mode));
      SetConsoleMode (out_handle,
		      (saved_out_mode
		       | ENABLE_PROCESSED_OUTPUT
		       | ENABLE_WRAP_AT_EOL_OUTPUT
		       | ENABLE_VIRTUAL_TERMINAL_PROCESSING));
    }
  if (in_console_p)
    {
      GetConsoleMode (in_handle, (&saved_in_mode));
      SetConsoleMode (in_handle,
		      ((saved_in_mode & (ENABLE_QUICK_EDIT_MODE
					 | ENABLE_INSERT_MODE))
		       | ENABLE_EXTENDED_FLAGS
		       | ENABLE_VIRTUAL_TERMINAL_INPUT));
    }
  modes_saved = true;
  SetConsoleCtrlHandler (console_control_handler, TRUE);

  if (!valid_handle_p (in_handle))
    queue_eof = true;
  else
    {
      HANDLE reader
	= (CreateThread (0, 0, (in_console_p ? console_reader : stream_reader),
			 0, 0, 0));
      if (reader != 0)
	CloseHandle (reader);
    }

  (*in_r) = (make_std_channel (in_handle));
  (*out_r) = (make_std_channel (out_handle));
  (*err_r)
    = ((valid_handle_p (err_handle))
       ? (make_std_channel (err_handle))
       : (*out_r));
}

void
NT_restore_console (void)
{
  if (modes_saved)
    {
      if (in_console_p)
	SetConsoleMode (in_handle, saved_in_mode);
      if (out_console_p)
	{
	  SetConsoleMode (out_handle, saved_out_mode);
	  SetConsoleOutputCP (saved_out_cp);
	}
      modes_saved = false;
    }
}
