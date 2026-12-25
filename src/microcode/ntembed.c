/* -*-C-*-

This file is part of MIT/GNU Scheme, as built for Windows.

MIT/GNU Scheme is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or (at
your option) any later version.

*/

/* The library built into mit-scheme.exe.

   The build puts the bands and other files of the Scheme library into
   mit-scheme.exe as RCDATA resources: resource LIBRARY lists their paths
   in the library (all.com, runtime/list.bci), one to a line, and
   resource k is the k-th of them.  A path through the program, such as
   C:\bin\mit-scheme.exe\runtime\list.bci, names one of them, and
   C:\bin\mit-scheme.exe\ is a read-only directory that holds them.  To
   the microcode's file tests (NT_get_file_info), to fasload and to
   OS_open_input_file they are files, and the program is the first
   directory of the default library path.  mechanics.exe has no files of its own and uses those of
   mit-scheme.exe beside it.  */

#include "nt.h"
#include "ntfs.h"
#include "fasl.h"
#include <ctype.h>
#include <string.h>

#define RCDATA (MAKEINTRESOURCEW (10))

static bool initialized = false;
static HMODULE library_module = 0;
static char * library_name = 0;	/* the program that holds the library */
static FILETIME library_time;
static char ** names = 0;	/* of the files, in the order of their ids */
static size_t n_names = 0;

static const char *
resource_data (HMODULE module, LPCWSTR name, size_t * size)
{
  HRSRC resource = (FindResourceW (module, name, RCDATA));
  HGLOBAL loaded = ((resource == 0) ? 0 : (LoadResource (module, resource)));
  if (loaded == 0)
    return (0);
  (*size) = (SizeofResource (module, resource));
  return (LockResource (loaded));
}

static WCHAR *
utf8_to_wide (const char * s)
{
  int n = (MultiByteToWideChar (CP_UTF8, 0, s, -1, 0, 0));
  WCHAR * w = ((n > 0) ? (malloc (n * (sizeof (WCHAR)))) : 0);
  if (w != 0)
    MultiByteToWideChar (CP_UTF8, 0, s, -1, w, n);
  return (w);
}

/* Use the library in MODULE, the program NAME, if it has one.  */

static bool
use_library (HMODULE module, char * name)
{
  size_t size;
  const char * list = (resource_data (module, L"LIBRARY", (&size)));
  const char * end = (list + size);
  WIN32_FILE_ATTRIBUTE_DATA attributes;
  WCHAR * wide;
  if (list == 0)
    return (false);
  while (list < end)
    {
      const char * newline = (memchr (list, '\n', (end - list)));
      const char * next = ((newline == 0) ? end : (newline + 1));
      size_t length = (((newline == 0) ? end : newline) - list);
      char ** grown;
      char * entry;
      if ((length > 0) && ((list[length - 1]) == '\r'))
	length -= 1;
      grown = (realloc (names, ((n_names + 1) * (sizeof (char *)))));
      entry = (malloc (length + 1));
      if ((grown == 0) || (entry == 0))
	return (false);
      memcpy (entry, list, length);
      (entry[length]) = '\0';
      names = grown;
      (names[n_names++]) = entry;
      list = next;
    }
  library_module = module;
  library_name = name;
  wide = (utf8_to_wide (name));
  if ((wide != 0)
      && (GetFileAttributesExW (wide, GetFileExInfoStandard, (&attributes))))
    library_time = (attributes.ftLastWriteTime);
  free (wide);
  return (true);
}

static void
find_library (void)
{
  const char * program;
  const char * slash;
  char * name;
  WCHAR * wide;
  HMODULE module;
  if (initialized)
    return;
  initialized = true;
  program = (NT_program_pathname ());
  if (program == 0)
    return;
  name = (_strdup (program));
  if ((name != 0) && (use_library ((GetModuleHandleW (0)), name)))
    return;
  free (name);
  slash = (strrchr (program, '\\'));
  if (slash == 0)
    return;
  name = (malloc ((slash + 1 - program) + (sizeof ("mit-scheme.exe"))));
  if (name == 0)
    return;
  memcpy (name, program, (slash + 1 - program));
  strcpy ((name + (slash + 1 - program)), "mit-scheme.exe");
  wide = (utf8_to_wide (name));
  module
    = ((wide == 0)
       ? 0
       : (LoadLibraryExW (wide, 0,
			  (LOAD_LIBRARY_AS_DATAFILE
			   | LOAD_LIBRARY_AS_IMAGE_RESOURCE))));
  free (wide);
  if ((module != 0) && (use_library (module, name)))
    return;
  if (module != 0)
    FreeLibrary (module);
  free (name);
}

/* The path of the program that holds the library, or 0.  */

const char *
NT_embedded_library (void)
{
  find_library ();
  return (library_name);
}

/* Why a default band is missing, if it is that the program has no
   library and no mit-scheme.exe beside it (mechanics.exe copied
   alone), or 0.  */

const char *
NT_missing_library_note (void)
{
  const char * program = (NT_program_pathname ());
  const char * slash = ((program == 0) ? 0 : (strrchr (program, '\\')));
  char * note;
  if (((NT_embedded_library ()) != 0)
      || (slash == 0)
      || ((_stricmp ((slash + 1), "mit-scheme.exe")) == 0))
    return (0);
  note = (malloc ((strlen (program)) + 40));
  if (note != 0)
    sprintf (note, "%s needs mit-scheme.exe beside it, in %.*s",
	     (slash + 1), ((int) (slash - program)), program);
  return (note);
}

static bool
same_char_p (unsigned char a, unsigned char b)
{
  if (a == '\\')
    a = '/';
  if (b == '\\')
    b = '/';
  return ((a == b) || ((a < 0x80) && (b < 0x80) && ((tolower (a)) == (tolower (b)))));
}

/* If PATH runs through the program that holds the library, the rest of
   it, without the separators at its ends, in (*length); else 0.  */

static const char *
library_part (const char * path, size_t * length)
{
  size_t n;
  size_t i;
  find_library ();
  if (library_name == 0)
    return (0);
  n = (strlen (library_name));
  for (i = 0; (i < n); i += 1)
    if (((path[i]) == '\0') || (! (same_char_p ((path[i]), (library_name[i])))))
      return (0);
  if (! (((path[n]) == '\\') || ((path[n]) == '/')))
    return (0);
  path += (n + 1);
  (*length) = (strlen (path));
  while (((*length) > 0)
	 && (((path[(*length) - 1]) == '\\') || ((path[(*length) - 1]) == '/')))
    (*length) -= 1;
  return (path);
}

/* The id of the file of the library named PART (of LENGTH), or 0 if it
   is a folder of the library, or -1 if neither.  */

static int
library_file_id (const char * part, size_t length)
{
  size_t i;
  bool folder = (length == 0);
  for (i = 0; (i < n_names); i += 1)
    {
      const char * name = (names[i]);
      size_t j = 0;
      while ((j < length) && ((name[j]) != '\0') && (same_char_p ((name[j]), (part[j]))))
	j += 1;
      if (j == length)
	{
	  if ((name[j]) == '\0')
	    return ((int) (i + 1));
	  if ((name[j]) == '/')
	    folder = true;
	}
    }
  return (folder ? 0 : -1);
}

/* The contents of the file of the library that PATH names.  */

bool
NT_embedded_file (const char * path, const void ** data, size_t * size)
{
  size_t length;
  const char * part = (library_part (path, (&length)));
  int id = ((part == 0) ? -1 : (library_file_id (part, length)));
  if (id <= 0)
    return (false);
  (*data) = (resource_data (library_module, (MAKEINTRESOURCEW (id)), size));
  return ((*data) != 0);
}

/* Where DATA, in the image of the library's module, is in the program's
   file, as the image's section headers say.  The module of another
   program is an image resource, with 2 in its low bits.  */

static bool
file_offset (const void * data, long * offset)
{
  const char * base
    = ((const char *) (((ULONG_PTR) library_module) & (~ ((ULONG_PTR) 3))));
  const IMAGE_NT_HEADERS * headers
    = ((const IMAGE_NT_HEADERS *)
       (base + (((const IMAGE_DOS_HEADER *) base) -> e_lfanew)));
  const IMAGE_SECTION_HEADER * section = (IMAGE_FIRST_SECTION (headers));
  DWORD rva = ((DWORD) (((const char *) data) - base));
  WORD i;
  for (i = 0; (i < (headers->FileHeader.NumberOfSections)); i += 1)
    {
      DWORD start = (section[i].VirtualAddress);
      if ((rva >= start) && ((rva - start) < (section[i].SizeOfRawData)))
	{
	  (*offset) = ((long) ((rva - start) + (section[i].PointerToRawData)));
	  return (true);
	}
    }
  return (false);
}

/* A stream that reads DATA, a file of the library, from the program's
   file, at the file's first byte.  Or 0, as when the program may run
   but not read its file.  Reading the program is quicker than copying
   DATA from the image, whose pages are mapped in one by one as the copy
   reads them.  */

FILE *
NT_embedded_file_stream (const void * data)
{
  long offset;
  WCHAR * name;
  FILE * stream;
  if (! (file_offset (data, (&offset))))
    return (0);
  name = (utf8_to_wide (library_name));
  stream = ((name == 0) ? 0 : (_wfopen (name, L"rb")));
  free (name);
  if ((stream != 0) && ((fseek (stream, offset, SEEK_SET)) != 0))
    {
      fclose (stream);
      return (0);
    }
  return (stream);
}

/* A handle for reading the file of the library that PATH names: a
   copy in a temporary file, deleted when the handle is closed.  Or
   INVALID_HANDLE_VALUE.  Only fasload reads such files in place.  */

HANDLE
NT_embedded_file_handle (const char * path)
{
  const void * data;
  size_t size;
  WCHAR folder [MAX_PATH + 1];
  WCHAR name [MAX_PATH + 1];
  HANDLE handle;
  DWORD written;
  if (! ((NT_embedded_file (path, (&data), (&size)))
	 && ((GetTempPathW ((MAX_PATH + 1), folder)) != 0)
	 && ((GetTempFileNameW (folder, L"mit", 0, name)) != 0)))
    return (INVALID_HANDLE_VALUE);
  handle
    = (CreateFileW (name, (GENERIC_READ | GENERIC_WRITE), 0, 0, CREATE_ALWAYS,
		    (FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE), 0));
  if (handle == INVALID_HANDLE_VALUE)
    {
      DeleteFileW (name);
      return (INVALID_HANDLE_VALUE);
    }
  if (! ((WriteFile (handle, data, ((DWORD) size), (&written), 0))
	 && (written == size)
	 && ((SetFilePointer (handle, 0, 0, FILE_BEGIN))
	     != INVALID_SET_FILE_POINTER)))
    {
      CloseHandle (handle);
      return (INVALID_HANDLE_VALUE);
    }
  return (handle);
}

/* Whether PATH runs through the program that holds the library.  If
   so, (*result) is NT_get_file_info's answer for it: a read-only file
   or folder, as old as the program, or none.  */

bool
NT_embedded_file_info (const char * path, BY_HANDLE_FILE_INFORMATION * info,
		       enum get_file_info_result * result)
{
  size_t length;
  const char * part = (library_part (path, (&length)));
  int id;
  size_t size;
  if (part == 0)
    return (false);
  id = (library_file_id (part, length));
  memset (info, 0, (sizeof (*info)));
  (info->ftCreationTime) = library_time;
  (info->ftLastAccessTime) = library_time;
  (info->ftLastWriteTime) = library_time;
  (info->nNumberOfLinks) = 1;
  (*result) = gfi_ok;
  if (id > 0)
    {
      (info->dwFileAttributes) = FILE_ATTRIBUTE_READONLY;
      if ((resource_data (library_module, (MAKEINTRESOURCEW (id)), (&size))) != 0)
	(info->nFileSizeLow) = ((DWORD) size);
    }
  else if (id == 0)
    (info->dwFileAttributes)
      = (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_READONLY);
  else
    (*result) = gfi_not_found;
  return (true);
}
