/* ptytest: run a console program in a pseudoconsole (ConPTY, as
   Windows Terminal and WezTerm do), with no window, type into it from
   a script, and write everything it displays to standard output.

     ptytest [-c COLS] [-r ROWS] [-t SECONDS] [-d DESKTOP] [-a ADDRESS]
             [-p DLL] [-l LOG] [-s] SCRIPT COMMAND...

   -d runs the program on a desktop of that name (made if need be), not
   the user's, so that any window it opens stays out of sight.

   -a takes the megabyte at ADDRESS (hexadecimal) in the program's
   process before the program starts, so that it cannot have it.

   -p takes the pseudoconsole from DLL, the conpty.dll of an OpenConsole
   (WezTerm has one beside its OpenConsole.exe), not from Windows.

   -l writes to LOG a line for each send and for each piece of output
   that comes: "send T TEXT" (TEXT as the script has it) or "out T
   BYTES", T in microseconds since the start.

   -s writes, instead, the text the program left on the screen at the
   end, as a terminal would show it: the lines scrolled off the top,
   then the screen, with no trailing spaces or blank lines (the
   alternate screen, while it is shown, keeps no scrollback).  A change
   of colour or emphasis within a line shows as {SGR parameters}, and
   back to plain as {}: "{90};Value:{} 3"; a space between two
   characters in the same colours is in those colours, since it looks
   the same in any foreground colour.

   SCRIPT has one directive per line:
     send TEXT     type TEXT; escapes: \r \n \t \e \\ \xHH (a byte)
     wait TEXT     wait until the screen, or what scrolled off it, shows
                   TEXT (as -s would write it, without colours), written
                   since what the last wait found
     line TEXT     wait until the line the cursor is on, as -s would write
                   it (with a newline at its start and its end), has TEXT:
                   "line \n\n" waits for the cursor on an empty line
     sleep MS      pause
     resize C R    resize the pseudoconsole (-s then shows the screen as a
                   terminal that keeps the cursor on it: rows that go off
                   the top go into the scrollback)
     capture FILE  (with -d) save what the program's first graphics window
                   shows, as a BMP file, in the screen's pixels
     click X Y B   (with -d) press and release mouse button B (0 left,
                   1 middle, 2 right) at X, Y in that window's picture
                   (pixels at 96 dpi, as Scheme's device coordinates)
     dpi N         (with -d) tell that window it has moved to a monitor
                   of N dots per inch (96 is 100%), as Windows would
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
#include <fcntl.h>
#include <io.h>

#ifndef PSEUDOCONSOLE_INHERIT_CURSOR
#  define PSEUDOCONSOLE_INHERIT_CURSOR 1
#endif

static HANDLE out_read;		/* what the program displays */
static HANDLE in_write;		/* what we type */
static CRITICAL_SECTION lock;
static char * output;
static size_t output_length;
static size_t output_size;
static size_t wait_from;	/* see screen_find */
static int screen_only;		/* -s */
static FILE * log_file;		/* -l */
static LARGE_INTEGER log_start, log_frequency;

/* A line of the log: WHAT, the microseconds since the start, TEXT.  */
static void
log_event (const char * what, const char * text)
{
  LARGE_INTEGER now;
  if (log_file == 0)
    return;
  QueryPerformanceCounter (&now);
  fprintf (log_file, "%s %lld %s\n", what,
	   (((now . QuadPart) - (log_start . QuadPart)) * 1000000
	    / (log_frequency . QuadPart)),
	   text);
}

static DWORD WINAPI
reader (LPVOID arg)
{
  char buffer [4096];
  char count [16];
  DWORD n;
  (void) arg;
  while (ReadFile (out_read, buffer, (sizeof buffer), (&n), 0) && (n > 0))
    {
      EnterCriticalSection (&lock);
      snprintf (count, (sizeof count), "%lu", ((unsigned long) n));
      log_event ("out", count);
      if ((output_length + n + 1) > output_size)
	{
	  output_size = ((output_length + n + 1) * 2);
	  output = (realloc (output, output_size));
	}
      memcpy ((output + output_length), buffer, n);
      output_length += n;
      (output [output_length]) = '\0';
      LeaveCriticalSection (&lock);
      if (!screen_only)
	{
	  fwrite (buffer, 1, n, stdout);
	  fflush (stdout);
	}
    }
  return (0);
}

/* capture, click and dpi: on a thread of our own moved to the
   program's desktop, find its graphics window, and act on it.  */

static HDESK the_desktop;
static const char * capture_file;
static int capture_ok;
static HWND dpi_window;		/* the window a dpi directive told, */
static UINT dpi_told;		/* and what */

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

/* The program's first graphics window, found from a thread moved to
   the program's desktop; 0 if there is none.  */
static HWND
graphics_window (void)
{
  HWND hwnd = 0;
  if (!SetThreadDesktop (the_desktop))
    return (0);
  EnumDesktopWindows (the_desktop, find_graphics_window, ((LPARAM) (&hwnd)));
  return (hwnd);
}

/* HWND's resolution, as it was last told.  */
static UINT
window_dpi (HWND hwnd)
{
  return ((hwnd == dpi_window) ? dpi_told : (GetDpiForWindow (hwnd)));
}

static int click_x, click_y, click_button, click_ok;

static DWORD WINAPI
click_thread (LPVOID arg)
{
  static const UINT down [] = { WM_LBUTTONDOWN, WM_MBUTTONDOWN, WM_RBUTTONDOWN };
  static const UINT up [] = { WM_LBUTTONUP, WM_MBUTTONUP, WM_RBUTTONUP };
  static const WPARAM keys [] = { MK_LBUTTON, MK_MBUTTON, MK_RBUTTON };
  HWND hwnd;
  LPARAM at;
  (void) arg;
  click_ok = 0;
  if ((click_button < 0) || (click_button > 2))
    return (1);
  hwnd = (graphics_window ());
  if (hwnd == 0)
    return (1);
  at = (MAKELPARAM ((MulDiv (click_x, (window_dpi (hwnd)), 96)),
		    (MulDiv (click_y, (window_dpi (hwnd)), 96))));
  click_ok = ((PostMessageW (hwnd, (down [click_button]), (keys [click_button]), at))
	      && (PostMessageW (hwnd, (up [click_button]), 0, at)));
  return (0);
}

static DWORD WINAPI
capture_thread (LPVOID arg)
{
  HWND hwnd;
  RECT r;
  (void) arg;
  capture_ok = 0;
  hwnd = (graphics_window ());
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

static UINT dpi_wanted;
static int dpi_ok;

/* As Windows tells a window moved to a monitor of another resolution,
   with the rectangle it suggests: the same top left, and the client
   area's size kept in pixels at 96 dpi.  The window is still on its
   monitor, whose resolution its frame keeps.  */
static DWORD WINAPI
dpi_thread (LPVOID arg)
{
  HWND hwnd;
  RECT client, frame, r;
  UINT old;
  (void) arg;
  dpi_ok = 0;
  hwnd = (graphics_window ());
  if ((hwnd == 0) || (!GetClientRect (hwnd, (&client)))
      || (!GetWindowRect (hwnd, (&frame))))
    return (1);
  old = (window_dpi (hwnd));
  SetRect ((&r), 0, 0, (MulDiv ((client . right), dpi_wanted, old)),
	   (MulDiv ((client . bottom), dpi_wanted, old)));
  /* The frame stays at the monitor's resolution.  */
  AdjustWindowRectExForDpi ((&r), (GetWindowLongW (hwnd, GWL_STYLE)), FALSE,
			    (GetWindowLongW (hwnd, GWL_EXSTYLE)),
			    (GetDpiForWindow (hwnd)));
  OffsetRect ((&r), ((frame . left) - (r . left)), ((frame . top) - (r . top)));
  /* Windows copies the rectangle into the window's process.  */
  SendMessageW (hwnd, WM_DPICHANGED, (MAKEWPARAM (dpi_wanted, dpi_wanted)),
		((LPARAM) (&r)));
  dpi_window = hwnd;
  dpi_told = dpi_wanted;
  dpi_ok = 1;
  return (0);
}

/* -s: the screen, from what ConPTY sent.  A cell's attributes are its
   emphasis bits, then its foreground and background colours (0-255, 256
   for the default, or a 24-bit colour and A_RGB).  */

#define A_BOLD 1
#define A_DIM 2
#define A_ITALIC 4
#define A_UNDERLINE 8
#define A_REVERSE 16
typedef unsigned long long attributes;
#define A_RGB 0x1000000u
#define A_COLOUR 0x1FFFFFFull
#define A_PLAIN ((256ull << 8) | (256ull << 33))
#define A_FG(a) ((unsigned) (((a) >> 8) & A_COLOUR))
#define A_BG(a) ((unsigned) (((a) >> 33) & A_COLOUR))
#define A_SET_FG(a, c) (((a) & ~(A_COLOUR << 8)) | (((attributes) (c)) << 8))
#define A_SET_BG(a, c) (((a) & ~(A_COLOUR << 33)) | (((attributes) (c)) << 33))

/* AT: where in the output the cell's character was written, plus 1, or
   0; WRAPPED, in a row's last cell: the line went on in the next row.  */
struct cell { char text [5]; attributes attr; size_t at; char wrapped; };

static int s_rows, s_cols;
static struct cell * s_cells;
static char * s_back;		/* lines scrolled off the top, rendered */
static size_t s_back_length, s_back_size;
/* Those lines as plain text, for wait, a line that wrapped joined to
   the next; and for each byte, its cell's AT.  */
static char * t_text;
static size_t * t_at;
static size_t t_length, t_size;
static int t_wrapped;		/* the last line went on */
static int s_cursor_row;
static struct cell * s_main;	/* the screen, while the alternate one is shown */
static int s_start_rows, s_start_cols;

/* Where in the output the pseudoconsole was resized, and to what.  */
#define MAX_RESIZES 256
static struct { size_t at; int cols; int rows; } s_resizes [MAX_RESIZES];
static int n_resizes;

static void
append (char ** buffer, size_t * length, size_t * size, const char * text,
	size_t n)
{
  if (((*length) + n + 1) > (*size))
    {
      (*size) = (((*length) + n + 1) * 2);
      (*buffer) = (realloc ((*buffer), (*size)));
    }
  memcpy (((*buffer) + (*length)), text, n);
  (*length) += n;
  ((*buffer) [*length]) = '\0';
}

static void
blank (struct cell * c, int n)
{
  while ((n--) > 0)
    {
      strcpy ((c -> text), " ");
      (c -> attr) = A_PLAIN;
      (c -> at) = 0;
      (c -> wrapped) = 0;
      c += 1;
    }
}

static int
sgr_text (attributes attr, char * out)
{
  static const int bits [] = { A_BOLD, A_DIM, A_ITALIC, A_UNDERLINE, A_REVERSE };
  static const int codes [] = { 1, 2, 3, 4, 7 };
  int n = 0;
  int i;
  unsigned fg = (A_FG (attr));
  unsigned bg = (A_BG (attr));
  (out [n++]) = '{';
  for (i = 0; (i < 5); i += 1)
    if (attr & (bits [i]))
      n += (sprintf ((out + n), "%s%d", ((n > 1) ? ";" : ""), (codes [i])));
  if (fg < 256)
    n += ((fg < 8) ? (sprintf ((out + n), "%s%u", ((n > 1) ? ";" : ""), (30 + fg)))
	  : (fg < 16) ? (sprintf ((out + n), "%s%u", ((n > 1) ? ";" : ""), (82 + fg)))
	  : (sprintf ((out + n), "%s38;5;%u", ((n > 1) ? ";" : ""), fg)));
  if (bg < 256)
    n += ((bg < 8) ? (sprintf ((out + n), "%s%u", ((n > 1) ? ";" : ""), (40 + bg)))
	  : (bg < 16) ? (sprintf ((out + n), "%s%u", ((n > 1) ? ";" : ""), (92 + bg)))
	  : (sprintf ((out + n), "%s48;5;%u", ((n > 1) ? ";" : ""), bg)));
  if (fg & A_RGB)
    n += (sprintf ((out + n), "%s38;2;%u;%u;%u", ((n > 1) ? ";" : ""),
		   ((fg >> 16) & 255), ((fg >> 8) & 255), (fg & 255)));
  if (bg & A_RGB)
    n += (sprintf ((out + n), "%s48;2;%u;%u;%u", ((n > 1) ? ";" : ""),
		   ((bg >> 16) & 255), ((bg >> 8) & 255), (bg & 255)));
  (out [n++]) = '}';
  return (n);
}

/* A space looks the same in colours that differ only in the foreground
   or in bold, dim or italic, and ConPTY sends such a space in either,
   or skips it, as it likes; so spaces between two characters in the same
   colours are written in those colours.  */
static int
look_same_as_space (attributes a, attributes b)
{
  attributes shown = (A_UNDERLINE | A_REVERSE | (A_COLOUR << 33));
  if ((a | b) & A_REVERSE)
    return (a == b);
  return ((a & shown) == (b & shown));
}

static int
is_space (struct cell * c)
{
  return ((strcmp ((c -> text), " ")) == 0);
}

static void
render_line (struct cell * line, char ** buffer, size_t * length,
	     size_t * size)
{
  int end = s_cols;
  int i;
  attributes attr = A_PLAIN;
  char code [96];
  attributes * shown = (malloc (s_cols * (sizeof (attributes))));
  while ((end > 0) && (is_space (line + (end - 1))))
    end -= 1;
  for (i = 0; (i < end); i += 1)
    (shown [i]) = ((line [i]) . attr);
  for (i = 1; (i < end); i += 1)
    if (is_space (line + i))
      {
	attributes before = (shown [i - 1]);
	int j = i;
	while ((j < end) && (is_space (line + j))
	       && (look_same_as_space (((line [j]) . attr), before)))
	  j += 1;
	if ((j > i) && (j < end) && (((line [j]) . attr) == before))
	  while (i < j)
	    (shown [i++]) = before;
	else if (j > i)
	  i = (j - 1);
      }
  for (i = 0; (i < end); i += 1)
    {
      if ((shown [i]) != attr)
	{
	  attr = (shown [i]);
	  append (buffer, length, size, code, (sgr_text (attr, code)));
	}
      append (buffer, length, size, ((line [i]) . text),
	      (strlen ((line [i]) . text)));
    }
  free (shown);
  append (buffer, length, size, "\n", 1);
}

/* LINE, COLS cells, added to t_text and t_at.  */
static void
transcribe (struct cell * line, int cols)
{
  int wrapped = ((line [cols - 1]) . wrapped);
  int end = cols;
  int i;
  while ((!wrapped) && (end > 0)
	 && ((strcmp (((line [end - 1]) . text), " ")) == 0))
    end -= 1;
  if (((t_length + 1 + (cols * 4) + 1)) > t_size)
    {
      t_size = ((t_length + 1 + (cols * 4) + 1) * 2);
      t_text = (realloc (t_text, t_size));
      t_at = (realloc (t_at, (t_size * (sizeof (size_t)))));
    }
  if ((t_length > 0) && (!t_wrapped))
    {
      (t_text [t_length]) = '\n';
      (t_at [t_length]) = 0;
      t_length += 1;
    }
  for (i = 0; (i < end); i += 1)
    {
      const char * c = ((line [i]) . text);
      while (*c != '\0')
	{
	  (t_text [t_length]) = (*c++);
	  (t_at [t_length]) = ((line [i]) . at);
	  t_length += 1;
	}
    }
  (t_text [t_length]) = '\0';
  t_wrapped = wrapped;
}

static void
scroll_up (void)
{
  if (s_main == 0)		/* the alternate screen keeps nothing */
    {
      render_line (s_cells, (&s_back), (&s_back_length), (&s_back_size));
      transcribe (s_cells, s_cols);
    }
  memmove (s_cells, (s_cells + s_cols),
	   ((s_rows - 1) * s_cols * (sizeof (struct cell))));
  blank ((s_cells + ((s_rows - 1) * s_cols)), s_cols);
}

static void
sgr (attributes * attr, int * p, int np)
{
  int i;
  if (np == 0)
    {
      (*attr) = A_PLAIN;
      return;
    }
  for (i = 0; (i < np); i += 1)
    {
      int c = (p [i]);
      if (c == 0) (*attr) = A_PLAIN;
      else if (c == 1) (*attr) |= A_BOLD;
      else if (c == 2) (*attr) |= A_DIM;
      else if (c == 3) (*attr) |= A_ITALIC;
      else if (c == 4) (*attr) |= A_UNDERLINE;
      else if (c == 7) (*attr) |= A_REVERSE;
      else if (c == 22) (*attr) &= ~((attributes) (A_BOLD | A_DIM));
      else if (c == 23) (*attr) &= ~((attributes) A_ITALIC);
      else if (c == 24) (*attr) &= ~((attributes) A_UNDERLINE);
      else if (c == 27) (*attr) &= ~((attributes) A_REVERSE);
      else if ((c >= 30) && (c <= 37)) (*attr) = (A_SET_FG ((*attr), (c - 30)));
      else if (c == 39) (*attr) = (A_SET_FG ((*attr), 256));
      else if ((c >= 40) && (c <= 47)) (*attr) = (A_SET_BG ((*attr), (c - 40)));
      else if (c == 49) (*attr) = (A_SET_BG ((*attr), 256));
      else if ((c >= 90) && (c <= 97)) (*attr) = (A_SET_FG ((*attr), (c - 82)));
      else if ((c >= 100) && (c <= 107)) (*attr) = (A_SET_BG ((*attr), (c - 92)));
      else if (((c == 38) || (c == 48)) && ((i + 1) < np))
	{
	  int colour = 256;
	  if (((p [i + 1]) == 5) && ((i + 2) < np))
	    {
	      colour = ((p [i + 2]) & 255);
	      i += 2;
	    }
	  else if (((p [i + 1]) == 2) && ((i + 4) < np))
	    {
	      colour = (A_RGB | (((p [i + 2]) & 255) << 16)
			| (((p [i + 3]) & 255) << 8) | ((p [i + 4]) & 255));
	      i += 4;
	    }
	  (*attr) = ((c == 38) ? (A_SET_FG ((*attr), colour))
		     : (A_SET_BG ((*attr), colour)));
	}
    }
}

/* CELLS, ROWS by COLS, made S_ROWS by S_COLS, as a terminal does that
   keeps the cursor (at *ROW) on the screen and does not wrap lines
   again: rows that go off the top go into the scrollback if TO_BACK,
   and a taller screen has blank rows at the bottom.  */
static struct cell *
resized (struct cell * cells, int rows, int cols, int * row, int to_back)
{
  struct cell * cells2 = (malloc (s_rows * s_cols * (sizeof (struct cell))));
  int off = (((*row) >= s_rows) ? ((*row) - s_rows + 1) : 0);
  int new_cols = s_cols;
  int r;
  blank (cells2, (s_rows * s_cols));
  s_cols = cols;		/* for render_line */
  for (r = 0; (r < off); r += 1)
    if (to_back)
      {
	render_line ((cells + (r * cols)), (&s_back), (&s_back_length),
		     (&s_back_size));
	transcribe ((cells + (r * cols)), cols);
      }
  s_cols = new_cols;
  for (r = off; ((r < rows) && ((r - off) < s_rows)); r += 1)
    memcpy ((cells2 + ((r - off) * s_cols)), (cells + (r * cols)),
	    (((cols < s_cols) ? cols : s_cols) * (sizeof (struct cell))));
  free (cells);
  (*row) -= off;
  return (cells2);
}

/* The screen, from all the output so far, in s_cells and s_back: made
   again only when there is more.  */
static void
parse_screen (void)
{
  static size_t parsed_length;
  static int parsed_resizes;
  int row = 0;
  int col = 0;
  int wrap = 0;			/* at the last column, a character pending */
  int saved_row = 0;
  int saved_col = 0;
  int main_row = 0;		/* the cursor on the screen, while the */
  int main_col = 0;		/* alternate one is shown */
  int next_resize = 0;
  attributes attr = A_PLAIN;
  size_t i = 0;

  if ((s_cells != 0) && (output_length == parsed_length)
      && (n_resizes == parsed_resizes))
    return;
  parsed_length = output_length;
  parsed_resizes = n_resizes;
  s_rows = s_start_rows;
  s_cols = s_start_cols;
  free (s_cells);
  free (s_main);
  s_main = 0;
  s_cells = (malloc (s_rows * s_cols * (sizeof (struct cell))));
  blank (s_cells, (s_rows * s_cols));
  s_back_length = 0;
  t_length = 0;
  t_wrapped = 0;
  while (1)
    {
      unsigned char ch;
      while ((next_resize < n_resizes) && ((s_resizes [next_resize] . at) <= i))
	{
	  int rows = s_rows;
	  int cols = s_cols;
	  s_rows = (s_resizes [next_resize] . rows);
	  s_cols = (s_resizes [next_resize] . cols);
	  next_resize += 1;
	  if (s_main != 0)
	    s_main = (resized (s_main, rows, cols, (&main_row), 1));
	  s_cells = (resized (s_cells, rows, cols, (&row), (s_main == 0)));
	  if (col >= s_cols) col = (s_cols - 1);
	  wrap = 0;
	}
      if (i >= output_length)
	break;
      ch = (output [i]);
      if (ch == 033)
	{
	  if (((i + 1) < output_length) && ((output [i + 1]) == '['))
	    {
	      int p [16];
	      int np = 0;
	      int private_p = 0;
	      int value = -1;
	      i += 2;
	      while ((i < output_length)
		     && ((((output [i]) >= '0') && ((output [i]) <= '9'))
			 || ((output [i]) == ';') || ((output [i]) == '?')
			 || ((output [i]) == '>') || ((output [i]) == '=')))
		{
		  char c = (output [i++]);
		  if ((c >= '0') && (c <= '9'))
		    value = (((value < 0) ? 0 : (value * 10)) + (c - '0'));
		  else if (c == ';')
		    {
		      if (np < 16) (p [np++]) = ((value < 0) ? 0 : value);
		      value = -1;
		    }
		  else
		    private_p = 1;
		}
	      if ((value >= 0) && (np < 16))
		(p [np++]) = value;
	      while ((i < output_length)
		     && ((output [i]) >= ' ') && ((output [i]) <= '/'))
		i += 1;		/* intermediate bytes */
	      if (i >= output_length)
		break;
	      {
		char f = (output [i++]);
		int n1 = (((np > 0) && ((p [0]) > 0)) ? (p [0]) : 1);
		if (private_p)
		  {
		    /* The alternate screen, and the cursor saved, as xterm's
		       1049.  */
		    int k;
		    for (k = 0; (k < np); k += 1)
		      if ((p [k]) == 1049)
			{
			  if ((f == 'h') && (s_main == 0))
			    {
			      s_main = s_cells;
			      main_row = row;
			      main_col = col;
			      s_cells = (malloc (s_rows * s_cols * (sizeof (struct cell))));
			      blank (s_cells, (s_rows * s_cols));
			    }
			  else if ((f == 'l') && (s_main != 0))
			    {
			      free (s_cells);
			      s_cells = s_main;
			      s_main = 0;
			      row = main_row;
			      col = main_col;
			      wrap = 0;
			    }
			}
		    continue;
		  }
		if (f != 'm')
		  wrap = 0;
		switch (f)
		  {
		  case 'm': sgr ((&attr), p, np); break;
		  case 'H': case 'f':
		    row = (n1 - 1);
		    col = ((((np > 1) && ((p [1]) > 0)) ? (p [1]) : 1) - 1);
		    break;
		  case 'A': row -= n1; break;
		  case 'B': row += n1; break;
		  case 'C': col += n1; break;
		  case 'D': col -= n1; break;
		  case 'E': row += n1; col = 0; break;
		  case 'F': row -= n1; col = 0; break;
		  case 'G': col = (n1 - 1); break;
		  case 'd': row = (n1 - 1); break;
		  case 's': saved_row = row; saved_col = col; break;
		  case 'u': row = saved_row; col = saved_col; break;
		  case 'K':
		    {
		      int how = ((np > 0) ? (p [0]) : 0);
		      struct cell * line = (s_cells + (row * s_cols));
		      if (how == 0) blank ((line + col), (s_cols - col));
		      else if (how == 1) blank (line, (col + 1));
		      else blank (line, s_cols);
		    }
		    break;
		  case 'J':
		    {
		      int how = ((np > 0) ? (p [0]) : 0);
		      int at = ((row * s_cols) + col);
		      if (how == 0) blank ((s_cells + at), ((s_rows * s_cols) - at));
		      else if (how == 1) blank (s_cells, (at + 1));
		      else if (how == 3) s_back_length = 0;	/* the scrollback */
		      else blank (s_cells, (s_rows * s_cols));
		    }
		    break;
		  case 'X':
		    blank ((s_cells + (row * s_cols) + col),
			   ((n1 < (s_cols - col)) ? n1 : (s_cols - col)));
		    break;
		  case '@': case 'P':
		    {
		      struct cell * line = (s_cells + (row * s_cols));
		      int n = ((n1 < (s_cols - col)) ? n1 : (s_cols - col));
		      int rest = (s_cols - col - n);
		      if (f == '@')
			{
			  memmove ((line + col + n), (line + col),
				   (rest * (sizeof (struct cell))));
			  blank ((line + col), n);
			}
		      else
			{
			  memmove ((line + col), (line + col + n),
				   (rest * (sizeof (struct cell))));
			  blank ((line + s_cols - n), n);
			}
		    }
		    break;
		  case 'L': case 'M':
		    {
		      int n = ((n1 < (s_rows - row)) ? n1 : (s_rows - row));
		      int rest = (s_rows - row - n);
		      struct cell * at = (s_cells + (row * s_cols));
		      if (f == 'L')
			{
			  memmove ((at + (n * s_cols)), at,
				   (rest * s_cols * (sizeof (struct cell))));
			  blank (at, (n * s_cols));
			}
		      else
			{
			  memmove (at, (at + (n * s_cols)),
				   (rest * s_cols * (sizeof (struct cell))));
			  blank ((at + (rest * s_cols)), (n * s_cols));
			}
		    }
		    break;
		  case 'S':
		    while ((n1--) > 0) scroll_up ();
		    break;
		  default: break;
		  }
	      }
	    }
	  else if (((i + 1) < output_length) && ((output [i + 1]) == ']'))
	    {
	      /* A title, to BEL or ST.  */
	      i += 2;
	      while ((i < output_length) && ((output [i]) != 007)
		     && (!(((output [i]) == 033) && ((i + 1) < output_length)
			   && ((output [i + 1]) == '\\'))))
		i += 1;
	      i += (((i < output_length) && ((output [i]) == 033)) ? 2 : 1);
	    }
	  else
	    {
	      if (((i + 1) < output_length) && ((output [i + 1]) == '7'))
		{ saved_row = row; saved_col = col; }
	      else if (((i + 1) < output_length) && ((output [i + 1]) == '8'))
		{ row = saved_row; col = saved_col; }
	      i += 2;
	    }
	}
      else if (ch == '\r') { col = 0; wrap = 0; i += 1; }
      else if (ch == '\n')
	{
	  wrap = 0;
	  if (row == (s_rows - 1)) scroll_up (); else row += 1;
	  i += 1;
	}
      else if (ch == '\b') { if (col > 0) col -= 1; wrap = 0; i += 1; }
      else if (ch == '\t') { col = (((col / 8) + 1) * 8); i += 1; }
      else if (ch < ' ') i += 1;
      else
	{
	  /* One character, of as many bytes as UTF-8 says.  */
	  int n = ((ch < 0x80) ? 1 : (ch < 0xE0) ? 2 : (ch < 0xF0) ? 3 : 4);
	  struct cell * c;
	  if (wrap)
	    {
	      ((s_cells [(row * s_cols) + col]) . wrapped) = 1;
	      col = 0;
	      wrap = 0;
	      if (row == (s_rows - 1)) scroll_up (); else row += 1;
	    }
	  c = (s_cells + (row * s_cols) + col);
	  if ((i + n) > output_length) n = (output_length - i);
	  memcpy ((c -> text), (output + i), n);
	  ((c -> text) [n]) = '\0';
	  (c -> attr) = attr;
	  (c -> at) = (i + 1);
	  (c -> wrapped) = 0;
	  i += n;
	  if (col == (s_cols - 1)) wrap = 1; else col += 1;
	}
      if (row < 0) row = 0;
      if (row >= s_rows) row = (s_rows - 1);
      if (col < 0) col = 0;
      if (col >= s_cols) col = (s_cols - 1);
    }
  s_cursor_row = row;
}

static void
write_screen (void)
{
  char * out = 0;
  size_t out_length = 0;
  size_t out_size = 0;
  int r;
  int last;

  parse_screen ();
  if (s_back != 0)
    append ((&out), (&out_length), (&out_size), s_back, s_back_length);
  last = 0;
  for (r = 0; (r < s_rows); r += 1)
    {
      size_t before = out_length;
      render_line ((s_cells + (r * s_cols)), (&out), (&out_length), (&out_size));
      if ((out_length - before) > 1)
	last = (int) out_length;
    }
  /* No blank lines at the end, nor at the start (before the program
     wrote anything).  */
  if (out != 0)
    {
      size_t start = 0;
      out_length = ((last > 0) ? ((size_t) last) : (s_back_length));
      while ((start < out_length) && ((out [start]) == '\n'))
	start += 1;
      _setmode ((_fileno (stdout)), _O_BINARY);
      fwrite ((out + start), 1, (out_length - start), stdout);
      fflush (stdout);
    }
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

/* wait: TEXT where the screen, or what scrolled off it, shows it, its
   characters written since what the last wait found (WAIT_FROM).  Not
   its spaces: ConPTY may move the cursor over a blank rather than write
   a space there.  Of such places, the one written first; WAIT_FROM is
   then where its last character was written.  */
static int
screen_find (const char * text)
{
  size_t length = t_length;
  int wrapped = t_wrapped;
  size_t n = (strlen (text));
  size_t best = 0;
  const char * p;
  int r;
  for (r = 0; (r < s_rows); r += 1)
    transcribe ((s_cells + (r * s_cols)), s_cols);
  for (p = (strstr (t_text, text)); (p != 0); p = (strstr ((p + 1), text)))
    {
      const size_t * at = (t_at + (p - t_text));
      size_t newest = 0;
      size_t k;
      for (k = 0; (k < n); k += 1)
	if ((text [k]) != ' ')
	  {
	    if ((at [k]) <= wait_from)
	      break;
	    if ((at [k]) > newest)
	      newest = (at [k]);
	  }
      if ((k == n) && (newest > 0) && ((best == 0) || (newest < best)))
	best = newest;
    }
  t_length = length;		/* the screen's lines off again */
  t_wrapped = wrapped;
  if (best == 0)
    return (0);
  wait_from = best;
  return (1);
}

static int
wait_for (const char * text, DWORD deadline, HANDLE process)
{
  while (1)
    {
      int found;
      EnterCriticalSection (&lock);
      parse_screen ();
      found = (screen_find (text));
      LeaveCriticalSection (&lock);
      if (found)
	return (1);
      if ((GetTickCount () > deadline)
	  || ((WaitForSingleObject (process, 0)) == WAIT_OBJECT_0))
	return (0);
      Sleep (20);
    }
}

/* line: the screen is made again from all the output each time, since
   ConPTY sends only what changed.  */
static int
wait_line (const char * text, DWORD deadline, HANDLE process)
{
  char * out = 0;
  size_t out_length = 0;
  size_t out_size = 0;
  while (1)
    {
      int found;
      EnterCriticalSection (&lock);
      parse_screen ();
      out_length = 0;
      append ((&out), (&out_length), (&out_size), "\n", 1);
      render_line ((s_cells + (s_cursor_row * s_cols)), (&out), (&out_length),
		   (&out_size));
      LeaveCriticalSection (&lock);
      found = ((strstr (out, text)) != 0);
      if (found
	  || (GetTickCount () > deadline)
	  || ((WaitForSingleObject (process, 0)) == WAIT_OBJECT_0))
	{
	  free (out);
	  return (found);
	}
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
  void * taken = 0;
  const char * conpty_name = 0;
  const char * log_name = 0;
  int i = 1;
  while ((i < argc) && ((argv [i] [0]) == '-') && ((i + 1) < argc))
    {
      if (strcmp ((argv [i]), "-s") == 0)
	{
	  screen_only = 1;
	  i += 1;
	  continue;
	}
      if (strcmp ((argv [i]), "-c") == 0) cols = ((short) (atoi (argv [i + 1])));
      else if (strcmp ((argv [i]), "-r") == 0) rows = ((short) (atoi (argv [i + 1])));
      else if (strcmp ((argv [i]), "-t") == 0) seconds = (atoi (argv [i + 1]));
      else if (strcmp ((argv [i]), "-d") == 0) desktop_name = (argv [i + 1]);
      else if (strcmp ((argv [i]), "-a") == 0)
	taken = ((void *) ((ULONG_PTR) (strtoull ((argv [i + 1]), 0, 16))));
      else if (strcmp ((argv [i]), "-p") == 0) conpty_name = (argv [i + 1]);
      else if (strcmp ((argv [i]), "-l") == 0) log_name = (argv [i + 1]);
      else break;
      i += 2;
    }
  if ((argc - i) < 2)
    {
      fprintf (stderr, "usage: ptytest [-c COLS] [-r ROWS] [-t SECONDS] [-d DESKTOP] [-a ADDRESS] [-p DLL] [-l LOG] [-s] SCRIPT COMMAND...\n");
      return (2);
    }
  /* The pseudoconsole's procedures: Windows' own, or those of -p.  */
  HRESULT (WINAPI * create_console) (COORD, HANDLE, HANDLE, DWORD, HPCON *)
    = CreatePseudoConsole;
  HRESULT (WINAPI * resize_console) (HPCON, COORD) = ResizePseudoConsole;
  void (WINAPI * close_console) (HPCON) = ClosePseudoConsole;
  if (conpty_name != 0)
    {
      HMODULE conpty = (LoadLibraryA (conpty_name));
      if (conpty == 0)
	{
	  fprintf (stderr, "ptytest: cannot load %s (error %lu)\n", conpty_name,
		   GetLastError ());
	  return (2);
	}
      /* Through void (*) (void), which any function type may be cast to.  */
      create_console
	= ((HRESULT (WINAPI *) (COORD, HANDLE, HANDLE, DWORD, HPCON *))
	   ((void (*) (void)) (GetProcAddress (conpty, "CreatePseudoConsole"))));
      resize_console
	= ((HRESULT (WINAPI *) (HPCON, COORD))
	   ((void (*) (void)) (GetProcAddress (conpty, "ResizePseudoConsole"))));
      close_console
	= ((void (WINAPI *) (HPCON))
	   ((void (*) (void)) (GetProcAddress (conpty, "ClosePseudoConsole"))));
      if ((create_console == 0) || (resize_console == 0) || (close_console == 0))
	{
	  fprintf (stderr, "ptytest: %s has no pseudoconsole\n", conpty_name);
	  return (2);
	}
    }
  if (log_name != 0)
    {
      log_file = (fopen (log_name, "w"));
      if (log_file == 0)
	{
	  perror (log_name);
	  return (2);
	}
      QueryPerformanceFrequency (&log_frequency);
      QueryPerformanceCounter (&log_start);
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
  /* Aware of monitors' resolutions, as the graphics windows are: sizes
     are in the screen's pixels, and capture prints a window at its
     size on the screen, not as a DPI-unaware program would see it.  */
  SetProcessDpiAwarenessContext (DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

  HANDLE in_read, out_write;
  if (!CreatePipe ((&in_read), (&in_write), 0, 0)
      || !CreatePipe ((&out_read), (&out_write), 0, 0))
    {
      fprintf (stderr, "ptytest: CreatePipe failed\n");
      return (2);
    }
  COORD size = { cols, rows };
  HPCON console;
  HRESULT hr = (create_console (size, in_read, out_write, 0, (&console)));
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
		       (EXTENDED_STARTUPINFO_PRESENT
			| ((taken == 0) ? 0 : CREATE_SUSPENDED)),
		       0, 0, (&si . StartupInfo), (&pi)))
    {
      fprintf (stderr, "ptytest: cannot run: %s (error %lu)\n", command,
	       GetLastError ());
      return (2);
    }
  if (taken != 0)
    {
      if ((VirtualAllocEx ((pi . hProcess), taken, 0x100000, MEM_RESERVE,
			   PAGE_NOACCESS))
	  != taken)
	{
	  fprintf (stderr, "ptytest: cannot take %p (error %lu)\n", taken,
		   GetLastError ());
	  TerminateProcess ((pi . hProcess), 2);
	  return (2);
	}
      ResumeThread (pi . hThread);
    }
  SetPriorityClass ((pi . hProcess), IDLE_PRIORITY_CLASS);
  HANDLE reader_thread = (CreateThread (0, 0, reader, 0, 0, 0));

  DWORD deadline = ((GetTickCount ()) + (seconds * 1000));
  int timed_out = 0;
  s_start_rows = rows;		/* for line, as for -s */
  s_start_cols = cols;
  s_rows = rows;
  s_cols = cols;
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
	  EnterCriticalSection (&lock);
	  log_event ("send", (line + 5));
	  LeaveCriticalSection (&lock);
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
      else if (strncmp (line, "line ", 5) == 0)
	{
	  size_t m = (unescape ((line + 5), text));
	  (text [m]) = '\0';
	  if (!wait_line (text, deadline, (pi . hProcess)))
	    {
	      if ((WaitForSingleObject ((pi . hProcess), 0)) == WAIT_OBJECT_0)
		{
		  fprintf (stderr, "\nptytest: program exited while waiting for the line: %s\n",
			   (line + 5));
		  break;
		}
	      fprintf (stderr, "\nptytest: timed out waiting for the line: %s\n",
		       (line + 5));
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
	      EnterCriticalSection (&lock);
	      if (n_resizes < MAX_RESIZES)
		{
		  (s_resizes [n_resizes] . at) = output_length;
		  (s_resizes [n_resizes] . cols) = c;
		  (s_resizes [n_resizes] . rows) = r;
		  n_resizes += 1;
		}
	      LeaveCriticalSection (&lock);
	      resize_console (console, s);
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
      else if (strncmp (line, "dpi ", 4) == 0)
	{
	  HANDLE t;
	  dpi_wanted = ((UINT) (atoi (line + 4)));
	  if (the_desktop == 0)
	    fprintf (stderr, "ptytest: dpi needs -d\n");
	  else if ((dpi_wanted >= 48)
		   && ((t = (CreateThread (0, 0, dpi_thread, 0, 0, 0))) != 0))
	    {
	      WaitForSingleObject (t, 10000);
	      CloseHandle (t);
	      fprintf (stderr, "\nptytest: dpi %u: %s\n", dpi_wanted,
		       (dpi_ok ? "sent" : "FAILED"));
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
  close_console (console);
  WaitForSingleObject (reader_thread, 5000);
  if (screen_only)
    write_screen ();
  fprintf (stderr, "\nptytest: exit code %lu\n", exit_code);
  return ((int) exit_code);
}
