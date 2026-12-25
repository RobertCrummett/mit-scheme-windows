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

#include "scheme.h"
#include "nt.h"
#include "osenv.h"
#include <xmmintrin.h>

extern unsigned long file_time_to_unix_time (FILETIME *);

/* The C library's time zone, in seconds west of UTC, as Unix's
   `timezone' (localtime and mktime set it).  */
static long
c_timezone (void)
{
#if defined (_MSC_VER) || defined (_UCRT)
  long seconds;
  return ((_get_timezone (&seconds) == 0) ? seconds : 0);
#else
  /* msvcrt.dll, which some MinGW compilers use, has only the variable.  */
  return (_timezone);
#endif
}

static unsigned long
system_time_to_unix_time (SYSTEMTIME * st)
{
  FILETIME ft;
  (void) SystemTimeToFileTime (st, (&ft));
  return (file_time_to_unix_time (&ft));
}


void
OS_nanotime_since_utc_epoch (struct scheme_nanotime *t)
{
  /* I have no idea what the NT clock does about leap seconds.  If you
     know, please adjust this comment and/or code accordingly.  */
  /* 100-nanosecond intervals since 1601-01-01 UTC.  */
  FILETIME ft;
  ULARGE_INTEGER u;
  GetSystemTimePreciseAsFileTime (&ft);
  (u.LowPart) = (ft.dwLowDateTime);
  (u.HighPart) = (ft.dwHighDateTime);
  (u.QuadPart) -= UINT64_C (116444736000000000);
  (t->seconds) = ((intmax_t) ((u.QuadPart) / 10000000));
  (t->nanoseconds) = ((uint32_t) (((u.QuadPart) % 10000000) * 100));
}

void
OS_monotonic_nanotime (struct scheme_nanotime *t)
{
  static LARGE_INTEGER frequency;
  LARGE_INTEGER count;
  if ((frequency.QuadPart) == 0)
    QueryPerformanceFrequency (&frequency);
  QueryPerformanceCounter (&count);
  (t->seconds) = ((count.QuadPart) / (frequency.QuadPart));
  (t->nanoseconds)
    = ((uint32_t)
       ((((count.QuadPart) % (frequency.QuadPart)) * INT64_C (1000000000))
	/ (frequency.QuadPart)));
}

time_t
OS_encoded_time (void)
{
  SYSTEMTIME t;
  GetSystemTime (&t);
  return (system_time_to_unix_time (&t));
}

void
OS_decode_time (time_t t, struct time_structure * buffer)
{
  struct tm * ts;
  STD_PTR_UNIX_CALL (ts, localtime, (&t));
  (buffer -> year) = ((ts -> tm_year) + 1900);
  (buffer -> month) = ((ts -> tm_mon) + 1);
  (buffer -> day) = (ts -> tm_mday);
  (buffer -> hour) = (ts -> tm_hour);
  (buffer -> minute) = (ts -> tm_min);
  (buffer -> second) = (ts -> tm_sec);
  (buffer -> daylight_savings_time) = (ts -> tm_isdst);
  (buffer -> time_zone) = (c_timezone ());
  {
    /* In localtime() encoding, 0 is Sunday; in ours, it's Monday. */
    int wday = (ts -> tm_wday);
    (buffer -> day_of_week) = ((wday == 0) ? 6 : (wday - 1));
  }
}

void
OS_decode_utc (time_t t, struct time_structure * buffer)
{
  struct tm * ts;
  STD_PTR_UNIX_CALL (ts, gmtime, (&t));
  (buffer -> year) = ((ts -> tm_year) + 1900);
  (buffer -> month) = ((ts -> tm_mon) + 1);
  (buffer -> day) = (ts -> tm_mday);
  (buffer -> hour) = (ts -> tm_hour);
  (buffer -> minute) = (ts -> tm_min);
  (buffer -> second) = (ts -> tm_sec);
  (buffer -> daylight_savings_time) = (ts -> tm_isdst);
  (buffer -> time_zone) = 0;
  {
    /* In gmtime() encoding, 0 is Sunday; in ours, it's Monday. */
    int wday = (ts -> tm_wday);
    (buffer -> day_of_week) = ((wday == 0) ? 6 : (wday - 1));
  }
}


time_t
OS_encode_time (struct time_structure * buffer)
{
  time_t t;
  struct tm ts_s, * ts;
  ts = &ts_s;
  (ts -> tm_year) = ((buffer -> year) - 1900);
  (ts -> tm_mon) = ((buffer -> month) - 1);
  (ts -> tm_mday) = (buffer -> day);
  (ts -> tm_hour) = (buffer -> hour);
  (ts -> tm_min) = (buffer -> minute);
  (ts -> tm_sec) = (buffer -> second);
  (ts -> tm_isdst) = (buffer -> daylight_savings_time);
  STD_UINT_UNIX_CALL (t, mktime, (ts));
  /* mktime assumes its argument is local time, and converts it to
     UTC; if the specified time zone is different, adjust the result.  */
  if (((buffer -> time_zone) != INT_MAX)
      && ((buffer -> time_zone) != (c_timezone ())))
    t = ((t - (c_timezone ())) + (buffer -> time_zone));
  return (t);
}

#define FILETIME_TO_MSECS(ft) \
  (((4294967296.0 * (double)  ft.dwHighDateTime) + ft.dwLowDateTime)*100e-6)

/* The process's time in milliseconds.  Its arithmetic is inexact and
   sets the processor's inexact flag, which is put back as it was:
   Scheme's thread scheduler reads this clock on a timer interrupt
   after it has restored the running thread's floating-point flags
   (record-start-times! in runtime/thread.scm), so a stray flag would
   appear in whatever that thread was testing (flo:test-exceptions).  */

double
OS_process_clock (void)
{
  FILETIME creation_time, exit_time, kernel_time, user_time;
  unsigned int csr = (_mm_getcsr ());
  double msecs
    = ((GetProcessTimes ((GetCurrentProcess ()), (&creation_time),
			 (&exit_time), (&kernel_time), (&user_time)))
       ? ((FILETIME_TO_MSECS (user_time)) + (FILETIME_TO_MSECS (kernel_time)))
       : ((((double) (clock ())) * 1000.0) / ((double) CLOCKS_PER_SEC)));
  _mm_setcsr (csr);
  return (msecs);
}

/* Real time in microseconds, from the performance counter: clock () and
   GetTickCount64 () move in steps of the system timer, 15.6 ms.  */

ULONGLONG
NT_real_time_usecs (void)
{
  static LARGE_INTEGER frequency;
  LARGE_INTEGER count;
  ULONGLONG n;
  ULONGLONG f;
  if ((frequency . QuadPart) == 0)
    QueryPerformanceFrequency (&frequency);
  QueryPerformanceCounter (&count);
  n = (count . QuadPart);
  f = (frequency . QuadPart);
  return (((n / f) * 1000000) + (((n % f) * 1000000) / f));
}

/* In whole milliseconds, which a double holds exactly: no floating-point
   flag is set (see OS_process_clock).  */

double
OS_real_time_clock (void)
{
  return ((double) ((LONGLONG) ((NT_real_time_usecs ()) / 1000)));
}

clock_t
OS_current_jiffy (void)
{
  return (clock ());
}

clock_t
OS_jiffies_per_second (void)
{
  return (CLOCKS_PER_SEC);
}

/* Scheme's three timers (process, profile and real) all count real
   time.  Each has a deadline, in microseconds, and an interval in
   milliseconds for the next deadline after it, or 0 if it goes off once.
   The polling interrupt's handler checks them; the polling thread
   (ntsig.c) requests that interrupt when the nearest deadline comes, as
   well as every 50 ms.  */

#define TIMER_ID_PROCESS	0
#define TIMER_ID_PROFILE	1
#define TIMER_ID_REAL		2

struct timer_state_s
{
  ULONGLONG deadline;		/* 0: not set */
  clock_t interval;
};

static struct timer_state_s scheme_timers[3];

/* Tell the polling thread the nearest deadline.  */

static void
timers_changed (void)
{
  ULONGLONG next = 0;
  int i;
  for (i = 0; i < 3; i++)
    {
      ULONGLONG deadline = ((scheme_timers[i]) . deadline);
      if ((deadline != 0) && ((next == 0) || (deadline < next)))
	next = deadline;
    }
  NT_set_timer_deadline (next);
}

extern void low_level_timer_tick (void);

void
low_level_timer_tick (void)
{
  ULONGLONG now = (NT_real_time_usecs ());
  bool signalled = false;
  int i;

  for (i = 0; i < 3; i++)
    {
      struct timer_state_s * timer = (&scheme_timers[i]);
      if (((timer -> deadline) != 0) && (now >= (timer -> deadline)))
	{
	  signalled = true;
	  (timer -> deadline)
	    = (((timer -> interval) == 0)
	       ? 0
	       : (now + (((ULONGLONG) (timer -> interval)) * 1000)));
	}
    }
  if (signalled)
    {
      timers_changed ();
      REQUEST_INTERRUPT (INT_Timer);
    }
}

static void
set_timer (int timer_id, clock_t first, clock_t interval)
{
  struct timer_state_s * timer = (&scheme_timers[timer_id]);
  (timer -> interval) = interval;
  (timer -> deadline)
    = ((first == 0)
       ? 0
       : ((NT_real_time_usecs ()) + (((ULONGLONG) first) * 1000)));
  timers_changed ();
}

static void
clear_timer (int timer_id)
{
  struct timer_state_s * timer = (&scheme_timers[timer_id]);
  (timer -> deadline) = 0;
  (timer -> interval) = 0;
  timers_changed ();
}

void
OS_process_timer_set (clock_t first, clock_t interval)
{
  set_timer (TIMER_ID_PROCESS, first, interval);
  return;
}

void
OS_process_timer_clear (void)
{
  clear_timer (TIMER_ID_PROCESS);
  return;
}

void
OS_profile_timer_set (clock_t first, clock_t interval)
{
  set_timer (TIMER_ID_PROFILE, first, interval);
  return;
}

void
OS_profile_timer_clear (void)
{
  clear_timer (TIMER_ID_PROFILE);
  return;
}

void
OS_real_timer_set (clock_t first, clock_t interval)
{
  set_timer (TIMER_ID_REAL, first, interval);
  return;
}

void
OS_real_timer_clear (void)
{
  clear_timer (TIMER_ID_REAL);
  return;
}

/* The working directory, in UTF-8, as Windows shows it: each part in
   its own case, as its folder lists it, and the drive's letter in
   capitals.  GetLongPathName looks each part up (it follows no links,
   and makes 8.3 names long); if it cannot (a folder above that may not
   be listed, say), the name is as the process was given it.  It is read
   once; OS_set_working_dir_pathname keeps the name that it is given.  */

static char * current_dir_path = 0;

static WCHAR *
given_working_dir (void)
{
  while (1)
    {
      DWORD n = (GetCurrentDirectoryW (0, 0));
      WCHAR * path = ((n == 0) ? 0 : (malloc (n * (sizeof (WCHAR)))));
      DWORD m;
      if (path == 0)
	NT_error_api_call (((n == 0)
			    ? (GetLastError ())
			    : ERROR_NOT_ENOUGH_MEMORY),
			   syscall_getcwd);
      m = (GetCurrentDirectoryW (n, path));
      if ((m > 0) && (m < n))
	return (path);
      {
	DWORD code = (GetLastError ());
	free (path);
	if (m == 0)
	  NT_error_api_call (code, syscall_getcwd);
      }
      /* It changed meanwhile, to a longer name: again.  */
    }
}

static WCHAR *
long_name (const WCHAR * name)	/* or 0 */
{
  DWORD n = (GetLongPathNameW (name, 0, 0));
  WCHAR * result = ((n == 0) ? 0 : (malloc (n * (sizeof (WCHAR)))));
  if (result != 0)
    {
      DWORD m = (GetLongPathNameW (name, result, n));
      if ((m == 0) || (m >= n))
	{
	  free (result);
	  result = 0;
	}
    }
  return (result);
}

const char *
OS_working_dir_pathname (void)
{
  if (current_dir_path == 0)
    {
      WCHAR * given = (given_working_dir ());
      WCHAR * shown = (long_name (given));
      WCHAR * path = ((shown == 0) ? given : shown);
      int n;
      if (((path[0]) >= L'a') && ((path[0]) <= L'z') && ((path[1]) == L':'))
	(path[0]) -= (L'a' - L'A');
      n = (WideCharToMultiByte (CP_UTF8, 0, path, -1, 0, 0, 0, 0));
      current_dir_path = ((n > 0) ? (malloc (n)) : 0);
      if (current_dir_path != 0)
	(void) WideCharToMultiByte (CP_UTF8, 0, path, -1, current_dir_path, n,
				    0, 0);
      free (shown);
      free (given);
      if (current_dir_path == 0)
	NT_error_unix_call (ENOMEM, syscall_malloc);
    }
  return (current_dir_path);
}

void
OS_set_working_dir_pathname (const char * name)
{
  char * copy;
  STD_BOOL_API_CALL (SetCurrentDirectory, (name));
  copy = (OS_malloc ((strlen (name)) + 1));
  strcpy (copy, name);
  free (current_dir_path);
  current_dir_path = copy;
}
