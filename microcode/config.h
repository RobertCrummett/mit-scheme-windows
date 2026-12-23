/* -*-C-*-

Configuration of the MIT/GNU Scheme microcode for 64-bit Windows
(x86-64), for MinGW-w64 GCC and for Microsoft Visual C.  It takes the
place of the config.h that configure generates on Unix.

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

#ifndef SCM_CONFIG_H
#define SCM_CONFIG_H

#if !(defined(_WIN64) && (defined(__x86_64__) || defined(_M_X64)))
#  include "error: this config.h is for 64-bit Windows on x86-64"
#endif

#ifndef __WIN32__
#  define __WIN32__ 1
#endif

/* Windows 10 or later.  */
#ifndef _WIN32_WINNT
#  define _WIN32_WINNT 0x0A00
#endif

#define PACKAGE_BUGREPORT "bug-mit-scheme@gnu.org"
#define PACKAGE_NAME "MIT/GNU Scheme"
#define PACKAGE_STRING "MIT/GNU Scheme 12.1"
#define PACKAGE_TARNAME "mit-scheme"
#define PACKAGE_URL ""
#define PACKAGE_VERSION "12.1"

#define STDC_HEADERS 1
#define PROTOTYPES 1
#define HAVE_STDINT_H 1
#define HAVE_STDBOOL_H 1
#define HAVE__BOOL 1
#define HAVE_INTTYPES_H 1

/* No C99 floating-point environment from the C library (no HAVE_FENV_H):
   the microcode's own, in cmpintmd/x86-fenv.c, works the x87 and SSE
   control registers itself.  The libraries' cannot be trusted with
   them: MinGW-w64's fesetenv ignores the SSE register, so restoring a
   saved environment (or FE_DFL_ENV) leaves its trap masks and rounding
   as they were; the Microsoft library's fenv_t is a format of its own;
   and neither has feenableexcept and the like.  */

#define HAVE_EXPM1 1
#define HAVE_FLOOR 1
/* The Microsoft library's fma is correctly rounded; MinGW-w64's is not,
   so that build uses the microcode's own (fma.c).  */
#ifdef _MSC_VER
#  define HAVE_FMA 1
#endif
#define HAVE_FMOD 1
#define HAVE_FREXP 1
#define HAVE_LOG1P 1
#define HAVE_MODF 1

#ifdef __GNUC__
#  define HAVE_FALLTHROUGH_ATTRIBUTE 1
#endif

/* LLP64: long is 32 bits, pointers and Scheme objects are 64.  */
#define SIZEOF_CHAR 1
#define SIZEOF_UNSIGNED_CHAR 1
#define SIZEOF_SHORT 2
#define SIZEOF_UNSIGNED_SHORT 2
#define SIZEOF_INT 4
#define SIZEOF_UNSIGNED_INT 4
#define SIZEOF_LONG 4
#define SIZEOF_UNSIGNED_LONG 4
#define SIZEOF_VOID_P 8
#define SIZEOF_INTPTR_T 8
#define SIZEOF_UINTPTR_T 8
#define SIZEOF_INTMAX_T 8
#define SIZEOF_UINTMAX_T 8
#define SIZEOF_TIME_T 8
#define SIZEOF_OFF_T 8

#ifdef _MSC_VER
#  include <BaseTsd.h>
   typedef SSIZE_T ssize_t;
   typedef int pid_t;
   typedef unsigned short mode_t;
   typedef short uid_t;
   typedef short gid_t;
#endif

/* Every error the microcode signals, and every hardware trap, ends in
   a longjmp to the interpreter, often from a frame whose stack pointer
   is in Scheme's stack (see nttrap.c).  Win64's longjmp normally
   unwinds the stack through SEH, which cannot walk such frames, so ask
   for the plain register-restoring setjmp/longjmp.  */
#ifdef __MINGW32__
#  define __USE_MINGW_SETJMP_NON_SEH 1
#endif

/* The Microsoft library: M_PI and the like, and the POSIX names that it
   hides under /std:c11; no warnings that urge its own _s functions.  */
#ifdef _MSC_VER
#  define _USE_MATH_DEFINES 1
#  define _CRT_DECLARE_NONSTDC_NAMES 1
#  define _CRT_SECURE_NO_WARNINGS 1
#  define _CRT_NONSTDC_NO_WARNINGS 1
#endif

#include <sys/types.h>
#include <time.h>

/* The same for MSVC, whose compiler gives setjmp the frame to unwind to
   itself: the library's longjmp unwinds only when the buffer names a
   frame, so forget it as soon as setjmp has saved it.  */
#ifdef _MSC_VER
#  include <setjmp.h>
#  undef setjmp
static __inline int
msvc_setjmp_without_unwinding (int value, jmp_buf env)
{
  (((_JUMP_BUFFER *) env) -> Frame) = 0;
  return (value);
}
#  define setjmp(env) (msvc_setjmp_without_unwinding ((_setjmp (env)), (env)))
#endif

/* File positions and lengths are 64 bits (SIZEOF_OFF_T): MinGW's off_t
   is, given _FILE_OFFSET_BITS=64 (CMakeLists.txt defines it for every
   file); the Microsoft library's is always 32 bits, so replace it.  */
#ifdef _MSC_VER
#  define off_t long long
#endif

/* No termios on Windows; the terminal code still uses its types.  */
typedef unsigned char cc_t;

/* Option defaults (option.c), computed at startup by nttop.c: the
   library is next to the program, and a program named mechanics.exe
   runs the scmutils band with a bigger heap.  */
extern const char * NT_default_library_path (void);
extern const char * NT_default_band (void);
extern uintptr_t NT_default_heap_size (void);
#define DEFAULT_LIBRARY_PATH (NT_default_library_path ())
#define DEFAULT_STD_BAND (NT_default_band ())
#define DEFAULT_HEAP_SIZE (NT_default_heap_size ())

#include "confshared.h"

#endif /* SCM_CONFIG_H */
