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

/* NT-specific file-system primitives. */

#include "scheme.h"
#include "prims.h"
#include "nt.h"
#include "ntfs.h"

extern void OS_file_copy (const char *, const char *);

/* A file time counts 100 ns units from 1601; Unix time, seconds from
   1970.  */

#define FILE_TIME_UNIX_EPOCH 116444736000000000ULL
#define FILE_TIME_UNITS_PER_SECOND 10000000ULL

unsigned long
file_time_to_unix_time (FILETIME * ft)
{
  ULONGLONG t
    = ((((ULONGLONG) (ft -> dwHighDateTime)) << 32) | (ft -> dwLowDateTime));
  if (t <= FILE_TIME_UNIX_EPOCH)
    return (0);
  return
    ((unsigned long)
     (((t - FILE_TIME_UNIX_EPOCH) + (FILE_TIME_UNITS_PER_SECOND / 2))
      / FILE_TIME_UNITS_PER_SECOND));
}

void
unix_time_to_file_time (unsigned long ut, FILETIME * ft)
{
  ULONGLONG t
    = ((((ULONGLONG) ut) * FILE_TIME_UNITS_PER_SECOND) + FILE_TIME_UNIX_EPOCH);
  (ft -> dwHighDateTime) = ((DWORD) (t >> 32));
  (ft -> dwLowDateTime) = ((DWORD) t);
}

DEFINE_PRIMITIVE ("FILE-MODES", Prim_file_modes, 1, 1,
  "Return mode bits of FILE, as an integer.")
{
  BY_HANDLE_FILE_INFORMATION info;
  PRIMITIVE_HEADER (1);
  switch (NT_get_file_info ((STRING_ARG (1)), (&info), 0))
    {
    case gfi_ok:
      PRIMITIVE_RETURN
	(ulong_to_integer
	 (((info . dwFileAttributes) == 0xFFFFFFFF)
	  ? 0
	  : (info . dwFileAttributes)));
    case gfi_not_found:
      PRIMITIVE_RETURN (SHARP_F);
    default:
      PRIMITIVE_RETURN (ulong_to_integer (0));
    }
}

DEFINE_PRIMITIVE ("SET-FILE-MODES!", Prim_set_file_modes, 2, 2,
  "Set the mode bits of FILE to MODE.")
{
  PRIMITIVE_HEADER (2);
  STD_BOOL_API_CALL
    (SetFileAttributes, ((STRING_ARG (1)), (arg_ulong_integer (2))));
  PRIMITIVE_RETURN (UNSPECIFIC);
}

/* The modification (WHICH = 0) or access time of a file, for the
   four primitives below, all used by ntprm.scm.  The -INDIRECT ones
   (for the file a link points to) are the same as the others, since
   opening a file follows links.  */

static SCHEME_OBJECT
file_time (const char * name, int which)
{
  BY_HANDLE_FILE_INFORMATION info;
  switch (NT_get_file_info (name, (&info), 0))
    {
    case gfi_ok:
      return
	(ulong_to_integer
	 (file_time_to_unix_time ((which == 0)
				  ? (& (info . ftLastWriteTime))
				  : (& (info . ftLastAccessTime)))));
    case gfi_not_found:
      return (SHARP_F);
    default:
      return (ulong_to_integer (0));
    }
}

DEFINE_PRIMITIVE ("FILE-MOD-TIME", Prim_file_mod_time, 1, 1, 0)
{
  PRIMITIVE_HEADER (1);
  PRIMITIVE_RETURN (file_time ((STRING_ARG (1)), 0));
}

DEFINE_PRIMITIVE ("FILE-MOD-TIME-INDIRECT", Prim_file_mod_time_indirect,
		  1, 1, 0)
{
  PRIMITIVE_HEADER (1);
  PRIMITIVE_RETURN (file_time ((STRING_ARG (1)), 0));
}

DEFINE_PRIMITIVE ("FILE-ACCESS-TIME", Prim_file_access_time, 1, 1, 0)
{
  PRIMITIVE_HEADER (1);
  PRIMITIVE_RETURN (file_time ((STRING_ARG (1)), 1));
}

DEFINE_PRIMITIVE ("FILE-ACCESS-TIME-INDIRECT", Prim_file_access_time_indirect,
		  1, 1, 0)
{
  PRIMITIVE_HEADER (1);
  PRIMITIVE_RETURN (file_time ((STRING_ARG (1)), 1));
}

DEFINE_PRIMITIVE ("FILE-SYSTEM-TYPE", Prim_file_system_type, 1, 1,
  "The type of the file system FILE is on, such as \"NTFS\".")
{
  char root [MAX_PATH + 1];
  char type [MAX_PATH + 1];
  PRIMITIVE_HEADER (1);
  if ((GetVolumePathName ((STRING_ARG (1)), root, (sizeof (root))))
      && (GetVolumeInformation (root, 0, 0, 0, 0, 0, type, (sizeof (type)))))
    PRIMITIVE_RETURN (char_pointer_to_string (type));
  PRIMITIVE_RETURN (char_pointer_to_string ("unknown"));
}

DEFINE_PRIMITIVE ("SET-FILE-TIMES!", Prim_set_file_times, 3, 3,
  "Change the access and modification times of FILE.\n\
The second and third arguments are the respective times.\n\
The file must exist and you must be the owner.")
{
  HANDLE hfile;
  FILETIME atime;
  FILETIME mtime;
  PRIMITIVE_HEADER (3);

  /* The times are converted first, so that a bad argument does not
     leave the file open.  SetFileTime needs only
     FILE_WRITE_ATTRIBUTES, which a read-only file allows.  */
  unix_time_to_file_time ((arg_ulong_integer (2)), (&atime));
  unix_time_to_file_time ((arg_ulong_integer (3)), (&mtime));
  STD_HANDLE_API_CALL
    (hfile,
     CreateFile, ((STRING_ARG (1)),
		  FILE_WRITE_ATTRIBUTES,
		  (FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
		  0,
		  OPEN_EXISTING,
		  FILE_ATTRIBUTE_NORMAL,
		  0));
  if (!SetFileTime (hfile, 0, (&atime), (&mtime)))
    {
      DWORD code = (GetLastError ());
      (void) CloseHandle (hfile);
      NT_error_api_call (code, apicall_SetFileTime);
    }
  STD_BOOL_API_CALL (CloseHandle, (hfile));
  PRIMITIVE_RETURN (UNSPECIFIC);
}

/* Returns a vector of 11 items:
   0 = #T iff the file is a directory, else #F
   1 = number of links to the file
   2 = user id, as an unsigned integer
   3 = group id, as an unsigned integer
   4 = last access time of the file
   5 = last modification time of the file
   6 = last change time of the file
   7 = size of the file in bytes
   8 = mode string for the file
   9 = inode number of the file
   10 = attribute bits of the file (file-attributes/modes in ntprm.scm)
   */

static SCHEME_OBJECT
dword_pair_to_integer (DWORD low, DWORD high)
{
  return (uintmax_to_integer ((((uintmax_t) high) << 32) | low));
}

#define STORE_FILE_TIME(index, name)					\
  VECTOR_SET (result, (index),						\
	      (ulong_to_integer						\
	       (((name) == 0) ? 0 : (file_time_to_unix_time (name)))))

#define ATTRIBUTE_LETTER(index, mask, letter)				\
  STRING_SET (modes, (index), ((attributes & (mask)) ? (letter) : '-'))

/* Maximum number of words needed for an attributes vector.
   This is intentionally higher than strictly necessary.  */
#define MAX_ATTRIBUTES_ALLOCATION 256

static SCHEME_OBJECT
create_attributes_vector (DWORD attributes, DWORD nlinks,
			  DWORD uid, DWORD gid,
			  FILETIME * atime, FILETIME * mtime, FILETIME * ctime,
			  DWORD size_low, DWORD size_high,
			  DWORD inode_low, DWORD inode_high)
{
  SCHEME_OBJECT result = (allocate_marked_vector (TC_VECTOR, 11, 0));
  SCHEME_OBJECT modes = (allocate_string (6));
  VECTOR_SET (result, 0,
	      (BOOLEAN_TO_OBJECT (attributes & FILE_ATTRIBUTE_DIRECTORY)));
  VECTOR_SET (result, 1, (ulong_to_integer (nlinks)));
  VECTOR_SET (result, 2, (ulong_to_integer (uid)));
  VECTOR_SET (result, 3, (ulong_to_integer (gid)));
  STORE_FILE_TIME(4, atime);
  STORE_FILE_TIME(5, mtime);
  STORE_FILE_TIME(6, ctime);
  VECTOR_SET (result, 7, (dword_pair_to_integer (size_low, size_high)));
  ATTRIBUTE_LETTER (0, FILE_ATTRIBUTE_DIRECTORY, 'd');
  ATTRIBUTE_LETTER (1, FILE_ATTRIBUTE_READONLY, 'r');
  ATTRIBUTE_LETTER (2, FILE_ATTRIBUTE_HIDDEN, 'h');
  ATTRIBUTE_LETTER (3, FILE_ATTRIBUTE_SYSTEM, 's');
  ATTRIBUTE_LETTER (4, FILE_ATTRIBUTE_ARCHIVE, 'a');
  ATTRIBUTE_LETTER (5, FILE_ATTRIBUTE_COMPRESSED, 'c');
  VECTOR_SET (result, 8, modes);
  VECTOR_SET (result, 9, (dword_pair_to_integer (inode_low, inode_high)));
  VECTOR_SET (result, 10, (ulong_to_integer (attributes)));
  return (result);
}

#undef STORE_FILE_TIME
#undef ATTRIBUTE_LETTER

static SCHEME_OBJECT file_attributes (const char *);

DEFINE_PRIMITIVE ("FILE-ATTRIBUTES", Prim_file_attributes, 1, 1,
  "Given a file name, return attribute information about the file.\n\
If the file exists and its status information is accessible, the result\n\
is a vector of 11 items: the 10 of the reference manual, then the\n\
file's attribute bits.  Otherwise the result is #F.")
{
  PRIMITIVE_HEADER (1);
  PRIMITIVE_RETURN (file_attributes (STRING_ARG (1)));
}

/* The attributes of the file a link points to, for ntprm.scm's
   file-attributes-indirect: what FILE-ATTRIBUTES gives here.  */
DEFINE_PRIMITIVE ("FILE-ATTRIBUTES-INDIRECT", Prim_file_attributes_indirect,
		  1, 1, 0)
{
  PRIMITIVE_HEADER (1);
  PRIMITIVE_RETURN (file_attributes (STRING_ARG (1)));
}

static SCHEME_OBJECT
file_attributes (const char * name)
{
  BY_HANDLE_FILE_INFORMATION info;
  Primitive_GC_If_Needed (MAX_ATTRIBUTES_ALLOCATION);
  switch (NT_get_file_info (name, (&info), 1))
    {
    case gfi_not_found:
      return (SHARP_F);
    case gfi_ok:
      return
	(create_attributes_vector
	 ((info . dwFileAttributes), (info . nNumberOfLinks), 0, 0,
	  (& (info . ftLastAccessTime)),
	  (& (info . ftLastWriteTime)),
	  (& (info . ftCreationTime)),
	  (info . nFileSizeLow), (info . nFileSizeHigh),
	  (info . nFileIndexLow), (info . nFileIndexHigh)));
    default:
      return
	(create_attributes_vector (0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0));
    }
}

/* The identity of an existing file: its volume and index.  */
static bool
file_identity (const char * name, BY_HANDLE_FILE_INFORMATION * info)
{
  HANDLE handle
    = (CreateFile (name, 0, (FILE_SHARE_READ | FILE_SHARE_WRITE
			     | FILE_SHARE_DELETE),
		   0, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, 0));
  bool ok;
  if (handle == INVALID_HANDLE_VALUE)
    return (false);
  ok = (GetFileInformationByHandle (handle, info));
  CloseHandle (handle);
  return (ok);
}

static char *
full_path_name (const char * name)
{
  DWORD n = (GetFullPathName (name, 0, 0, 0));
  char * path = ((n == 0) ? 0 : (malloc (n)));
  if ((path != 0) && ((GetFullPathName (name, n, path, 0)) >= n))
    {
      free (path);
      path = 0;
    }
  return (path);
}

DEFINE_PRIMITIVE ("FILE-EQ?", Prim_file_eq_p, 2, 2,
  "True iff the two file arguments are the same file.")
{
  BY_HANDLE_FILE_INFORMATION info1;
  BY_HANDLE_FILE_INFORMATION info2;
  PRIMITIVE_HEADER (2);
  /* Files that exist are the same if they have the same identity
     (whatever names, links or case reach them); otherwise compare
     the full names, as Windows does, without case.  */
  if ((file_identity ((STRING_ARG (1)), (&info1)))
      && (file_identity ((STRING_ARG (2)), (&info2))))
    PRIMITIVE_RETURN
      (BOOLEAN_TO_OBJECT
       (((info1 . dwVolumeSerialNumber) == (info2 . dwVolumeSerialNumber))
	&& ((info1 . nFileIndexHigh) == (info2 . nFileIndexHigh))
	&& ((info1 . nFileIndexLow) == (info2 . nFileIndexLow))));
  {
    char * path1 = (full_path_name (STRING_ARG (1)));
    char * path2 = (full_path_name (STRING_ARG (2)));
    bool same
      = ((path1 != 0) && (path2 != 0) && ((_stricmp (path1, path2)) == 0));
    bool failed = ((path1 == 0) || (path2 == 0));
    free (path1);
    free (path2);
    if (failed)
      error_external_return ();
    PRIMITIVE_RETURN (BOOLEAN_TO_OBJECT (same));
  }
}

/* Windows matches file names without regard to case: two names are the
   same if they are when each UTF-16 unit is upper-cased by the file
   system's table, which NTFS keeps on each volume ($UpCase), made from
   the system's when the volume was formatted.  LCMapStringEx gives the
   system's upper case (LCMAP_UPPERCASE without LCMAP_LINGUISTIC_CASING),
   and agreed with NTFS on every name tried.  Unicode's upper case, as
   char-upcase has it, does not: it takes the dotless i (U+0131) to I,
   the long s (U+017F) to S, the final sigma (U+03C2) to capital sigma
   and Dz (U+01C5) to DZ, which Windows takes as other names, and it
   has letters newer than the table.  The runtime folds ASCII itself,
   and asks this only for names with other characters
   (dos-pathname.scm).  */

/* Static, so that an error leaves nothing to free; sizes in bytes.  */
static WCHAR * upcase_buffer = 0;
static size_t upcase_size = 0;
static char * upcase_result = 0;
static size_t upcase_result_size = 0;

static void *
grown_buffer (void * buffer, size_t * size, size_t needed)
{
  if (needed > (*size))
    {
      void * grown = (realloc (buffer, needed));
      if (grown == 0)
	NT_error_unix_call (ENOMEM, syscall_malloc);
      (*size) = needed;
      return (grown);
    }
  return (buffer);
}

DEFINE_PRIMITIVE ("NT-FILE-NAME-UPCASE", Prim_nt_file_name_upcase, 1, 1,
  "Return the file name STRING (UTF-8), upper-cased as Windows compares\n\
file names.")
{
  PRIMITIVE_HEADER (1);
  {
    const char * name = (STRING_ARG (1));
    int n = (MultiByteToWideChar (CP_UTF8, MB_ERR_INVALID_CHARS, name, -1,
				  0, 0));
    size_t bytes;
    WCHAR * upper;
    int m;
    if (n == 0)
      error_bad_range_arg (1);
    bytes = (2 * ((size_t) n) * (sizeof (WCHAR)));
    upcase_buffer
      = (grown_buffer (upcase_buffer, (&upcase_size), bytes));
    upper = (upcase_buffer + n);
    (void) MultiByteToWideChar (CP_UTF8, 0, name, -1, upcase_buffer, n);
    if ((LCMapStringEx (LOCALE_NAME_INVARIANT, LCMAP_UPPERCASE, upcase_buffer,
			n, upper, n, 0, 0, 0))
	!= n)
      error_external_return ();
    m = (WideCharToMultiByte (CP_UTF8, 0, upper, n, 0, 0, 0, 0));
    if (m == 0)
      error_external_return ();
    upcase_result
      = (grown_buffer (upcase_result, (&upcase_result_size), m));
    (void) WideCharToMultiByte (CP_UTF8, 0, upper, n, upcase_result, m, 0, 0);
    PRIMITIVE_RETURN (char_pointer_to_string (upcase_result));
  }
}

DEFINE_PRIMITIVE ("NT-COPY-FILE", Prim_NT_copy_file, 2, 2, 0)
{
  PRIMITIVE_HEADER (2);
  OS_file_copy ((STRING_ARG (1)), (STRING_ARG (2)));
  PRIMITIVE_RETURN (UNSPECIFIC);
}
