/* ptytest: run a console program in a pseudoconsole (ConPTY, as
   Windows Terminal and WezTerm do), with no window, type into it from
   a script, and write everything it displays to standard output.

     ptytest [-c COLS] [-r ROWS] [-t SECONDS] [-d DESKTOP] SCRIPT COMMAND...

   -d runs the program on a desktop of that name (made if need be), not
   the user's, so that any window it opens stays out of sight.

   SCRIPT has one directive per line:
     send TEXT     type TEXT; escapes: \r \n \t \e \\ \xHH (a byte)
     wait TEXT     wait until the output, since the last wait, has TEXT
     sleep MS      pause
     resize C R    resize the pseudoconsole
     capture FILE  (with -d) save what the program's first graphics window
                   shows, as a BMP file
     click X Y B   (with -d) press and release mouse button B (0 left,
                   1 middle, 2 right) at X, Y in that window's picture
     # ...         comment
   The program runs at idle priority.  The exit code is the program's,
   or 124 if a wait or the whole run timed out (the program is then
   killed).

   Build: gcc -O2 -o ptytest.exe ptytest.c -lgdi32 -luser32
   (or: cl /O2 ptytest.c gdi32.lib user32.lib)  */

#define _WIN32_WINNT 0x0A00
#define NTDDI_VERSION 0x0A000006	/* Windows 10 1809: ConPTY */
#include <windows.h>
#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifndef PSEUDOCONSOLE_INHERIT_CURSOR
#  define PSEUDOCONSOLE_INHERIT_CURSOR 1
#endif

static HANDLE out_read;		/* what the program displays */
static HANDLE in_write;		/* what we type */
static CRITICAL_SECTION lock;
static char * output;
static size_t output_length;
static size_t output_size;
static size_t wait_from;	/* output already matched by a wait */

static DWORD WINAPI
reader (LPVOID arg)
{
  char buffer [4096];
  DWORD n;
  (void) arg;
  while (ReadFile (out_read, buffer, (sizeof buffer), (&n), 0) && (n > 0))
    {
      EnterCriticalSection (&lock);
      if ((output_length + n + 1) > output_size)
	{
	  output_size = ((output_length + n + 1) * 2);
	  output = (realloc (output, output_size));
	}
      memcpy ((output + output_length), buffer, n);
      output_length += n;
      (output [output_length]) = '\0';
      LeaveCriticalSection (&lock);
      fwrite (buffer, 1, n, stdout);
      fflush (stdout);
    }
  return (0);
}

/* capture: on a thread of our own moved to the program's desktop, find
   its graphics window and print it into a bitmap.  */

static HDESK the_desktop;
static const char * capture_file;
static int capture_ok;

static BOOL CALLBACK
find_graphics_window (HWND hwnd, LPARAM result)
{
  char name [64];
  if ((GetClassNameA (hwnd, name, (sizeof name)) > 0)
      && ((strcmp (name, "MITSchemeGraphics")) == 0)
      && (IsWindowVisible (hwnd)))
    {
      (* ((HWND *) result)) = hwnd;
      return (FALSE);
    }
  return (TRUE);
}

static int click_x, click_y, click_button, click_ok;

static DWORD WINAPI
click_thread (LPVOID arg)
{
  static const UINT down [] = { WM_LBUTTONDOWN, WM_MBUTTONDOWN, WM_RBUTTONDOWN };
  static const UINT up [] = { WM_LBUTTONUP, WM_MBUTTONUP, WM_RBUTTONUP };
  static const WPARAM keys [] = { MK_LBUTTON, MK_MBUTTON, MK_RBUTTON };
  HWND hwnd = 0;
  LPARAM at = (MAKELPARAM (click_x, click_y));
  (void) arg;
  click_ok = 0;
  if ((!SetThreadDesktop (the_desktop))
      || (click_button < 0) || (click_button > 2))
    return (1);
  EnumDesktopWindows (the_desktop, find_graphics_window, ((LPARAM) (&hwnd)));
  if (hwnd == 0)
    return (1);
  click_ok = ((PostMessageW (hwnd, (down [click_button]), (keys [click_button]), at))
	      && (PostMessageW (hwnd, (up [click_button]), 0, at)));
  return (0);
}

static DWORD WINAPI
capture_thread (LPVOID arg)
{
  HWND hwnd = 0;
  RECT r;
  (void) arg;
  capture_ok = 0;
  if (!SetThreadDesktop (the_desktop))
    return (1);
  EnumDesktopWindows (the_desktop, find_graphics_window, ((LPARAM) (&hwnd)));
  if ((hwnd == 0) || (!GetClientRect (hwnd, (&r))))
    return (1);
  {
    int w = (r . right);
    int h = (r . bottom);
    HDC screen = (GetDC (hwnd));
    HDC dc = (CreateCompatibleDC (screen));
    HBITMAP bitmap = (CreateCompatibleBitmap (screen, w, h));
    BITMAPINFOHEADER ih;
    BITMAPFILEHEADER fh;
    int stride = (((w * 3) + 3) & ~3);
    unsigned char * pixels = (malloc (stride * h));
    SelectObject (dc, bitmap);
    if (PrintWindow (hwnd, dc, PW_CLIENTONLY))
      {
	ZeroMemory ((&ih), (sizeof ih));
	(ih . biSize) = (sizeof ih);
	(ih . biWidth) = w;
	(ih . biHeight) = h;
	(ih . biPlanes) = 1;
	(ih . biBitCount) = 24;
	if (GetDIBits (dc, bitmap, 0, h, pixels, ((BITMAPINFO *) (&ih)),
		       DIB_RGB_COLORS) == h)
	  {
	    FILE * f = (fopen (capture_file, "wb"));
	    if (f != 0)
	      {
		ZeroMemory ((&fh), (sizeof fh));
		(fh . bfType) = 0x4D42;
		(fh . bfOffBits) = ((sizeof fh) + (sizeof ih));
		(fh . bfSize) = ((fh . bfOffBits) + (stride * h));
		fwrite ((&fh), (sizeof fh), 1, f);
		fwrite ((&ih), (sizeof ih), 1, f);
		fwrite (pixels, (stride * h), 1, f);
		capture_ok = ((fclose (f)) == 0);
	      }
	  }
      }
    free (pixels);
    DeleteDC (dc);
    DeleteObject (bitmap);
    ReleaseDC (hwnd, screen);
  }
  return (0);
}

static size_t
unescape (const char * s, char * out)
{
  size_t n = 0;
  while (*s != '\0')
    {
      if ((*s == '\\') && ((s [1]) != '\0'))
	{
	  s += 1;
	  switch (*s)
	    {
	    case 'r': (out [n++]) = '\r'; s += 1; break;
	    case 'n': (out [n++]) = '\n'; s += 1; break;
	    case 't': (out [n++]) = '\t'; s += 1; break;
	    case 'e': (out [n++]) = '\033'; s += 1; break;
	    case 'x':
	      if ((isxdigit ((unsigned char) (s [1])))
		  && (isxdigit ((unsigned char) (s [2]))))
		{
		  char hex [3] = { (s [1]), (s [2]), '\0' };
		  (out [n++]) = ((char) (strtol (hex, 0, 16)));
		  s += 3;
		}
	      else
		(out [n++]) = *s++;
	      break;
	    default: (out [n++]) = *s; s += 1; break;
	    }
	}
      else
	(out [n++]) = (*s++);
    }
  return (n);
}

static int
wait_for (const char * text, DWORD deadline, HANDLE process)
{
  while (1)
    {
      int found = 0;
      EnterCriticalSection (&lock);
      if (output != 0)
	{
	  char * p = (strstr ((output + wait_from), text));
	  if (p != 0)
	    {
	      wait_from = ((p - output) + (strlen (text)));
	      found = 1;
	    }
	}
      LeaveCriticalSection (&lock);
      if (found)
	return (1);
      if ((GetTickCount () > deadline)
	  || ((WaitForSingleObject (process, 0)) == WAIT_OBJECT_0))
	return (0);
      Sleep (20);
    }
}

int
main (int argc, char ** argv)
{
  short cols = 100;
  short rows = 30;
  int seconds = 60;
  const char * desktop_name = 0;
  char desktop_path [256];
  int i = 1;
  while ((i < argc) && ((argv [i] [0]) == '-') && ((i + 1) < argc))
    {
      if (strcmp ((argv [i]), "-c") == 0) cols = ((short) (atoi (argv [i + 1])));
      else if (strcmp ((argv [i]), "-r") == 0) rows = ((short) (atoi (argv [i + 1])));
      else if (strcmp ((argv [i]), "-t") == 0) seconds = (atoi (argv [i + 1]));
      else if (strcmp ((argv [i]), "-d") == 0) desktop_name = (argv [i + 1]);
      else break;
      i += 2;
    }
  if ((argc - i) < 2)
    {
      fprintf (stderr, "usage: ptytest [-c COLS] [-r ROWS] [-t SECONDS] [-d DESKTOP] SCRIPT COMMAND...\n");
      return (2);
    }
  const char * script_name = (argv [i++]);
  /* The command line: the rest of our own, as typed.  */
  char * command = (GetCommandLineA ());
  {
    /* Skip our own arguments up to the command.  */
    int skip = i;
    int quoted = 0;
    while ((*command != '\0') && (skip > 0))
      {
	while ((*command == ' ') || (*command == '\t')) command += 1;
	while ((*command != '\0')
	       && (quoted || ((*command != ' ') && (*command != '\t'))))
	  {
	    if (*command == '"') quoted = (!quoted);
	    command += 1;
	  }
	skip -= 1;
      }
    while ((*command == ' ') || (*command == '\t')) command += 1;
  }

  FILE * script = (fopen (script_name, "r"));
  if (script == 0)
    {
      perror (script_name);
      return (2);
    }
  InitializeCriticalSection (&lock);

  HANDLE in_read, out_write;
  if (!CreatePipe ((&in_read), (&in_write), 0, 0)
      || !CreatePipe ((&out_read), (&out_write), 0, 0))
    {
      fprintf (stderr, "ptytest: CreatePipe failed\n");
      return (2);
    }
  COORD size = { cols, rows };
  HPCON console;
  HRESULT hr = (CreatePseudoConsole (size, in_read, out_write, 0, (&console)));
  if (FAILED (hr))
    {
      fprintf (stderr, "ptytest: CreatePseudoConsole failed: 0x%08lx\n",
	       ((unsigned long) hr));
      return (2);
    }
  CloseHandle (in_read);
  CloseHandle (out_write);

  STARTUPINFOEXA si;
  ZeroMemory ((&si), (sizeof si));
  (si . StartupInfo . cb) = (sizeof si);
  /* Without this the child inherits our own standard handles when they
     are redirected (a pipe, a file) instead of the pseudoconsole's.  */
  (si . StartupInfo . dwFlags) = STARTF_USESTDHANDLES;
  if (desktop_name != 0)
    {
      /* Kept open until we exit, so that it outlives the program.  */
      HDESK desktop = (CreateDesktopA (desktop_name, 0, 0, 0, GENERIC_ALL, 0));
      the_desktop = desktop;
      if (desktop == 0)
	{
	  fprintf (stderr, "ptytest: cannot make desktop %s (error %lu)\n",
		   desktop_name, GetLastError ());
	  return (2);
	}
      snprintf (desktop_path, (sizeof desktop_path), "WinSta0\\%s", desktop_name);
      (si . StartupInfo . lpDesktop) = desktop_path;
    }
  SIZE_T attr_size = 0;
  InitializeProcThreadAttributeList (0, 1, 0, (&attr_size));
  (si . lpAttributeList) = (malloc (attr_size));
  InitializeProcThreadAttributeList ((si . lpAttributeList), 1, 0, (&attr_size));
  UpdateProcThreadAttribute ((si . lpAttributeList), 0,
			     PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE,
			     console, (sizeof console), 0, 0);
  PROCESS_INFORMATION pi;
  if (!CreateProcessA (0, command, 0, 0, FALSE,
		       EXTENDED_STARTUPINFO_PRESENT, 0, 0,
		       (&si . StartupInfo), (&pi)))
    {
      fprintf (stderr, "ptytest: cannot run: %s (error %lu)\n", command,
	       GetLastError ());
      return (2);
    }
  SetPriorityClass ((pi . hProcess), IDLE_PRIORITY_CLASS);
  HANDLE reader_thread = (CreateThread (0, 0, reader, 0, 0, 0));

  DWORD deadline = ((GetTickCount ()) + (seconds * 1000));
  int timed_out = 0;
  char line [8192];
  char text [8192];
  while ((!timed_out) && (fgets (line, (sizeof line), script) != 0))
    {
      size_t n = (strlen (line));
      while ((n > 0) && ((line [n - 1] == '\n') || (line [n - 1] == '\r')))
	(line [--n]) = '\0';
      if ((n == 0) || ((line [0]) == '#'))
	continue;
      if (strncmp (line, "send ", 5) == 0)
	{
	  size_t m = (unescape ((line + 5), text));
	  DWORD written;
	  WriteFile (in_write, text, ((DWORD) m), (&written), 0);
	}
      else if (strncmp (line, "wait ", 5) == 0)
	{
	  size_t m = (unescape ((line + 5), text));
	  (text [m]) = '\0';
	  if (!wait_for (text, deadline, (pi . hProcess)))
	    {
	      if ((WaitForSingleObject ((pi . hProcess), 0)) == WAIT_OBJECT_0)
		{
		  fprintf (stderr, "\nptytest: program exited while waiting for: %s\n",
			   (line + 5));
		  break;
		}
	      fprintf (stderr, "\nptytest: timed out waiting for: %s\n", (line + 5));
	      timed_out = 1;
	    }
	}
      else if (strncmp (line, "sleep ", 6) == 0)
	Sleep ((DWORD) (atoi (line + 6)));
      else if (strncmp (line, "resize ", 7) == 0)
	{
	  int c, r;
	  if ((sscanf ((line + 7), "%d %d", (&c), (&r))) == 2)
	    {
	      COORD s = { ((short) c), ((short) r) };
	      ResizePseudoConsole (console, s);
	    }
	}
      else if (strncmp (line, "capture ", 8) == 0)
	{
	  HANDLE t;
	  capture_file = (line + 8);
	  if (the_desktop == 0)
	    fprintf (stderr, "ptytest: capture needs -d\n");
	  else if ((t = (CreateThread (0, 0, capture_thread, 0, 0, 0))) != 0)
	    {
	      WaitForSingleObject (t, 10000);
	      CloseHandle (t);
	      fprintf (stderr, "\nptytest: capture %s: %s\n", capture_file,
		       (capture_ok ? "saved" : "FAILED"));
	    }
	}
      else if (strncmp (line, "click ", 6) == 0)
	{
	  HANDLE t;
	  if (the_desktop == 0)
	    fprintf (stderr, "ptytest: click needs -d\n");
	  else if (((sscanf ((line + 6), "%d %d %d", (&click_x), (&click_y),
			     (&click_button))) == 3)
		   && ((t = (CreateThread (0, 0, click_thread, 0, 0, 0))) != 0))
	    {
	      WaitForSingleObject (t, 10000);
	      CloseHandle (t);
	      fprintf (stderr, "\nptytest: click %d %d %d: %s\n", click_x, click_y,
		       click_button, (click_ok ? "sent" : "FAILED"));
	    }
	}
      else
	fprintf (stderr, "ptytest: unknown directive: %s\n", line);
    }
  fclose (script);

  DWORD exit_code = 124;
  if (!timed_out)
    {
      DWORD now = (GetTickCount ());
      DWORD left = ((now < deadline) ? (deadline - now) : 0);
      if ((WaitForSingleObject ((pi . hProcess), left)) == WAIT_OBJECT_0)
	GetExitCodeProcess ((pi . hProcess), (&exit_code));
      else
	{
	  fprintf (stderr, "\nptytest: timed out waiting for exit\n");
	  timed_out = 1;
	}
    }
  if (timed_out)
    TerminateProcess ((pi . hProcess), 124);
  /* Closing the pseudoconsole ends the output pipe.  */
  ClosePseudoConsole (console);
  WaitForSingleObject (reader_thread, 5000);
  fprintf (stderr, "\nptytest: exit code %lu\n", exit_code);
  return ((int) exit_code);
}
