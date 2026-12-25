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

/* NT system include file */

#ifndef SCM_NT_H
#define SCM_NT_H

#include <windows.h>
#include <sys/types.h>

#include <io.h>
#include <conio.h>
#include <sys/stat.h>
#include <direct.h>
#include <signal.h>
#include <errno.h>

#include <fcntl.h>

#include "config.h"
#include "intext.h"
#include "dstack.h"
#include "osscheme.h"
#include "syscall.h"
#include "ntapi.h"
#include <time.h>

#ifndef S_IRUSR
#define S_IRUSR 0400
#define S_IWUSR 0200
#define S_IXUSR 0100
#define S_IRGRP 0040
#define S_IWGRP 0020
#define S_IXGRP 0010
#define S_IROTH 0004
#define S_IWOTH 0002
#define S_IXOTH 0001
#endif

#define MODE_REG (S_IRUSR | S_IWUSR | S_IRGRP | S_IWGRP | S_IROTH | S_IWOTH)

/* Messages that the timer and console threads post to Scheme's thread,
   to wake it when it waits (MsgWaitForMultipleObjects).  */
#define NT_POLL_PERIOD 50	/* msec: the polling interrupt's, ntsig.c */
extern volatile LONG NT_scheme_waiting;	/* in NT_wait_for_message */
#define WM_SCHEME_INTERRUPT (WM_USER + 1)
#define WM_SCHEME_INPUT (WM_USER + 2)

/* Set by OS_initialize (nttop.c).  */
extern DWORD NT_scheme_thread_id;
extern bool NT_trap_debug_p;	/* MITSCHEME_TRAP_DEBUG is set */

extern void NT_empty_message_queue (void);	/* ntsig.c */
extern bool NT_process_running_p (void);	/* ntproc.c */
extern void NT_set_timer_deadline (ULONGLONG);	/* ntsig.c */
extern ULONGLONG NT_real_time_usecs (void);	/* ntenv.c */
extern const char * NT_program_pathname (void);	/* nttop.c */
extern const char * NT_embedded_library (void);	/* ntembed.c */
extern const char * NT_missing_library_note (void);	/* ntembed.c */

#endif /* SCM_NT_H */
