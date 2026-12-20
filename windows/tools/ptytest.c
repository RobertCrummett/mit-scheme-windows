/* ptytest: run a console program in a pseudoconsole (ConPTY, as
   Windows Terminal and WezTerm do), with no window, type into it from
   a script, and write everything it displays to standard output.

     ptytest [-c COLS] [-r ROWS] [-t SECONDS] SCRIPT COMMAND-LINE...

   SCRIPT has one directive per line:
     send TEXT     type TEXT; escapes: \r \n \t \e \\ \xHH (a byte)
     wait TEXT     wait until the output, since the last wait, has TEXT
     sleep MS      pause
     resize C R    resize the pseudoconsole
     # ...         comment
   The exit code is the program's, or 124 if a wait or the whole run
   timed out (the program is then killed).

   Build: gcc -O2 -o ptytest.exe ptytest.c   (or: cl /O2 ptytest.c)  */

#define _WIN32_WINNT 0x0A00
#define NTDDI_VERSION 0x0A000006	/* Windows 10 1809: ConPTY */
#include <windows.h>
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
	      {
		char hex [3] = { (s [1]), (s [2]), '\0' };
		(out [n++]) = ((char) (strtol (hex, 0, 16)));
		s += 3;
		break;
	      }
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
  int i = 1;
  while ((i < argc) && ((argv [i] [0]) == '-') && ((i + 1) < argc))
    {
      if (strcmp ((argv [i]), "-c") == 0) cols = ((short) (atoi (argv [i + 1])));
      else if (strcmp ((argv [i]), "-r") == 0) rows = ((short) (atoi (argv [i + 1])));
      else if (strcmp ((argv [i]), "-t") == 0) seconds = (atoi (argv [i + 1]));
      else break;
      i += 2;
    }
  if ((argc - i) < 2)
    {
      fprintf (stderr, "usage: ptytest [-c COLS] [-r ROWS] [-t SECONDS] SCRIPT COMMAND...\n");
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
