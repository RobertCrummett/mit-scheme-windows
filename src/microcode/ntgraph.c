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

/* Graphics windows for the 'win32 graphics device (runtime/ntgraph.scm).

   Scheme draws into an off-screen bitmap per window, in device
   coordinates (pixels, y down), anti-aliased (ntraster.c).  As in the
   macOS port, a point is the pen's square, its top left at the point,
   and a line goes from the middle of one end point's square to the
   other's and half a width beyond, so that it covers both.  Device
   coordinates need not be integers: a bitmap with more pixels (on a
   monitor past 100%) draws lines, polygons and so curves where they
   are.  Points, and lines along an axis, as axes and grids are, go on
   whole pixels of the bitmap, so that they are sharp.  The
   windows belong to a thread of their own, which copies the bitmaps to
   the screen, scaled to the window's size, so a window shows its
   picture when uncovered or resized even while Scheme is busy.
   Windows open without taking the keyboard focus from the console, and
   closing one only hides it (the next clear shows it again).

   Device coordinates are pixels at 96 per inch, whatever the screen:
   a 400 x 400 picture is 400 x 400 to Scheme.  Its bitmap has the
   resolution (dpi) of the sharpest monitor when the window opens, so
   on a display scaled to 150% it is 600 x 600, and the window thread
   is per-monitor DPI aware, so Windows does not stretch it.  A window
   moved to a sharper monitor has its picture made again at that
   resolution, each old pixel a block of new ones; on a less sharp
   monitor, the window shows the picture averaged down.

   With MITSCHEME_GRAPHICS_HIDDEN set, windows are never made: only
   their pictures, which can be drawn in, saved and pressed on, for
   tests.

   Locking: the bitmaps and the window table are under graphics_lock.
   The window thread takes it to paint; Scheme's thread takes it to
   draw and never calls a window function (which would wait for the
   window thread) while holding it.  */

/* C macros for COM's methods (IStream_Release and so on), before
   windows.h declares the interfaces.  */
#define COBJMACROS
#include "scheme.h"
#include "prims.h"
#include "nt.h"
#include "ntraster.h"
#include <commdlg.h>
/* Pictures are saved by the Windows Imaging Component.  Its GUIDs are
   defined here (selectany: any other definition is the same).  */
#include <initguid.h>
#include <wincodec.h>

#define MAX_WINDOWS 64
/* Every tick of the system's clock (15.6 ms): 64 times a second.  At
   16, a timer waits two ticks.  */
#define REFRESH_MSEC 15
/* A window position of DEFAULT_POSITION lets the system choose.  */
#define DEFAULT_POSITION (-1000000)
/* Coordinates are clamped to this: in a bitmap's pixels, at any
   resolution, they are within an int.  */
#define MAX_COORDINATE 1000000
#define TITLE_SIZE 256		/* characters, with the null */
#define MAX_PRESSES 16		/* mouse button presses kept for Scheme */
/* Graphics windows do not take the focus when they open, but are
   listed in the taskbar (which WS_EX_NOACTIVATE alone prevents).  */
#define WINDOW_EX_STYLE (WS_EX_NOACTIVATE | WS_EX_APPWINDOW)

#define WM_GRAPHICS_OPEN (WM_APP + 1)
#define WM_GRAPHICS_CLOSE (WM_APP + 2)
#define WM_GRAPHICS_SHOW (WM_APP + 3)
#define WM_GRAPHICS_FRAME (WM_APP + 4)
#define WM_GRAPHICS_TITLE (WM_APP + 5)
#define WM_GRAPHICS_SAVE (WM_APP + 6)
#define WM_GRAPHICS_COPY (WM_APP + 7)
#define WM_GRAPHICS_DIRTY (WM_APP + 8)

/* The window menu's own items (multiples of 16, below 0xF000).  */
#define IDM_COPY 0x10
#define IDM_SAVE 0x20

struct graphics_window
{
  int in_use;
  HWND hwnd;
  HDC dc;			/* memory DC with the bitmap selected */
  HBITMAP bitmap;		/* a DIB section: raster's pixels */
  HBITMAP initial_bitmap;
  int width;			/* the picture, in device coordinates */
  int height;
  int dpi;			/* the bitmap's resolution: 96 is 100% */
  int bitmap_width;		/* the bitmap, in its pixels */
  int bitmap_height;
  /* The clip rectangle, in device coordinates, if clipped.  */
  int clipped;
  RECT clip;
  /* The bitmap's pixels, its colours, and the drawing mode.  */
  struct raster raster;
  int line_style;
  int line_width;		/* in device coordinates */
  HFONT font;			/* at the bitmap's resolution */
  volatile LONG dirty;
  int hidden;			/* closed by the user */
  /* Mouse button presses on the picture, oldest first, waiting for
     Scheme to read them: x and y in pixels of the picture, button.  */
  int n_presses;
  int presses [MAX_PRESSES] [3];
  /* Requests to the window thread.  */
  int frame_x;
  int frame_y;
  WCHAR title [TITLE_SIZE];
};

static struct graphics_window windows [MAX_WINDOWS];
static CRITICAL_SECTION graphics_lock;
static int graphics_initialized = 0;
static int hidden_mode = 0;	/* MITSCHEME_GRAPHICS_HIDDEN */
static HANDLE window_thread = 0;
static HWND control_window = 0;	/* the window thread's own, invisible */
static int refreshing = 0;	/* its timer is on (the window thread's) */

/* Windows 10's functions for resolutions (1607; per-monitor awareness
   version 2, 1703), looked up when graphics starts.  Without them,
   windows are DPI-unaware: Windows stretches them on a scaled display,
   and their pictures are at 96 dpi.  */
typedef DPI_AWARENESS_CONTEXT (WINAPI * set_dpi_context_t)
     (DPI_AWARENESS_CONTEXT);
typedef UINT (WINAPI * get_dpi_for_window_t) (HWND);
typedef UINT (WINAPI * get_dpi_for_system_t) (void);
typedef BOOL (WINAPI * adjust_rect_for_dpi_t)
     (LPRECT, DWORD, BOOL, DWORD, UINT);
typedef HRESULT (WINAPI * get_dpi_for_monitor_t)
     (HMONITOR, int, UINT *, UINT *);
typedef BOOL (WINAPI * system_parameters_for_dpi_t)
     (UINT, UINT, PVOID, UINT, UINT);
typedef HRESULT (WINAPI * set_window_attribute_t)
     (HWND, DWORD, LPCVOID, DWORD);
static set_dpi_context_t set_thread_dpi_awareness_context;
static get_dpi_for_window_t get_dpi_for_window;
static get_dpi_for_system_t get_dpi_for_system;
static adjust_rect_for_dpi_t adjust_window_rect_for_dpi;
static get_dpi_for_monitor_t get_dpi_for_monitor; /* shcore's */
static system_parameters_for_dpi_t system_parameters_for_dpi;
static set_window_attribute_t dwm_set_window_attribute; /* dwmapi's */
static HANDLE window_thread_ready = 0;
static const WCHAR window_class [] = L"MITSchemeGraphics";
static const WCHAR control_class [] = L"MITSchemeGraphicsControl";

/* The window thread */

static struct graphics_window *
window_of (HWND hwnd)
{
  return ((struct graphics_window *) (GetWindowLongPtrW (hwnd, GWLP_USERDATA)));
}

/* A press of BUTTON at X, Y in W's picture, for Scheme to read; under
   graphics_lock.  Presses beyond MAX_PRESSES unread are dropped.  */
static void
queue_press (struct graphics_window * w, int x, int y, int button)
{
  if ((w -> n_presses) < MAX_PRESSES)
    {
      int * press = ((w -> presses) [w -> n_presses]);
      (press[0]) = x;
      (press[1]) = y;
      (press[2]) = button;
      (w -> n_presses) += 1;
    }
}

static int make_bitmap (struct graphics_window *, int, int, int);

/* V, in device coordinates, in pixels of a bitmap at DPI.  */
static int
at_dpi (int v, int dpi)
{
  return (MulDiv (v, dpi, 96));
}

/* The resolution of HWND's monitor; 96 if Windows has no per-monitor
   resolutions or the window is unaware of them.  */
static int
window_dpi (HWND hwnd)
{
  return ((get_dpi_for_window == 0) ? 96 : ((int) (get_dpi_for_window (hwnd))));
}

static BOOL CALLBACK
note_monitor_dpi (HMONITOR monitor, HDC dc, LPRECT r, LPARAM sharpest)
{
  UINT x, y;
  (void) dc;
  (void) r;
  if ((SUCCEEDED (get_dpi_for_monitor (monitor, 0 /* MDT_EFFECTIVE_DPI */,
				       (&x), (&y))))
      && (((int) x) > (* ((int *) sharpest))))
    (* ((int *) sharpest)) = ((int) x);
  return (TRUE);
}

/* The resolution of the sharpest monitor, and at least of HWND's.  */
static int
sharpest_dpi (HWND hwnd)
{
  int dpi = (window_dpi (hwnd));
  if (get_dpi_for_monitor != 0)
    EnumDisplayMonitors (0, 0, note_monitor_dpi, ((LPARAM) (&dpi)));
  return (dpi);
}

/* As W's window reaches a monitor of DPI: its picture is made again at
   DPI if that is sharper, and never made less sharp, so that what is
   drawn stays as sharp as it was; under graphics_lock.  False if there
   is no memory for it (the picture is as it was).  */
static int
raise_dpi (struct graphics_window * w, int dpi)
{
  return ((dpi <= (w -> dpi))
	  || (make_bitmap (w, (w -> width), (w -> height), dpi)));
}

/* Copying and saving pictures, on the window thread */

/* W's picture as a 24-bit DIB in one block, at its bitmap's resolution:
   the header, then the rows, the top row first (as WIC takes them).
   Free it with free.  */
static BITMAPINFOHEADER *
picture_dib (struct graphics_window * w, DWORD * size_r)
{
  BITMAPINFOHEADER * ih = 0;
  EnterCriticalSection (&graphics_lock);
  if ((w -> in_use) && ((w -> dc) != 0))
    {
      int width = (w -> bitmap_width);
      int height = (w -> bitmap_height);
      int stride = (((width * 3) + 3) & ~3);
      DWORD size = ((sizeof (*ih)) + (stride * height));
      ih = (malloc (size));
      if (ih != 0)
	{
	  ZeroMemory (ih, (sizeof (*ih)));
	  (ih -> biSize) = (sizeof (*ih));
	  (ih -> biWidth) = width;
	  (ih -> biHeight) = (- height);
	  (ih -> biPlanes) = 1;
	  (ih -> biBitCount) = 24;
	  (ih -> biCompression) = BI_RGB;
	  /* GetDIBits wants the bitmap out of any DC while it reads it.  */
	  SelectObject ((w -> dc), (w -> initial_bitmap));
	  int rows = (GetDIBits ((w -> dc), (w -> bitmap), 0, height,
				 (ih + 1), ((BITMAPINFO *) ih), DIB_RGB_COLORS));
	  SelectObject ((w -> dc), (w -> bitmap));
	  /* Pixels a metre, so that the picture shows as large as the
	     window does (an inch is 2.54 cm).  */
	  (ih -> biXPelsPerMeter) = (MulDiv ((w -> dpi), 10000, 254));
	  (ih -> biYPelsPerMeter) = (ih -> biXPelsPerMeter);
	  if (rows == height)
	    (*size_r) = size;
	  else
	    {
	      free (ih);
	      ih = 0;
	    }
	}
    }
  LeaveCriticalSection (&graphics_lock);
  return (ih);
}

/* The image format a file name's extension asks for, or 0.  */
static const GUID *
image_format (const WCHAR * name)
{
  static const struct { const WCHAR * extension; const GUID * format; } formats [] =
    { { L".png", (&GUID_ContainerFormatPng) },
      { L".bmp", (&GUID_ContainerFormatBmp) },
      { L".jpg", (&GUID_ContainerFormatJpeg) },
      { L".jpeg", (&GUID_ContainerFormatJpeg) },
      { L".gif", (&GUID_ContainerFormatGif) },
      { L".tif", (&GUID_ContainerFormatTiff) },
      { L".tiff", (&GUID_ContainerFormatTiff) } };
  const WCHAR * dot = (wcsrchr (name, L'.'));
  size_t i;
  if ((dot == 0) || ((wcspbrk (dot, L"\\/")) != 0))
    return (0);
  for (i = 0; (i < ((sizeof (formats)) / (sizeof (formats[0])))); i += 1)
    if ((_wcsicmp (dot, ((formats[i]) . extension))) == 0)
      return ((formats[i]) . format);
  return (0);
}

/* Write DIB, a picture of SIZE bytes from picture_dib, top row first,
   to STREAM in FORMAT, with FACTORY's encoder.  */
static HRESULT
encode_picture (IWICImagingFactory * factory, BITMAPINFOHEADER * dib,
		DWORD size, const GUID * format, IStream * stream)
{
  IWICBitmap * bitmap = 0;
  IWICBitmapEncoder * encoder = 0;
  IWICBitmapFrameEncode * frame = 0;
  HRESULT hr
    = (IWICImagingFactory_CreateBitmapFromMemory
       (factory, (dib -> biWidth), (- (dib -> biHeight)),
	(&GUID_WICPixelFormat24bppBGR), ((((dib -> biWidth) * 3) + 3) & ~3),
	(size - (sizeof (*dib))), ((BYTE *) (dib + 1)), (&bitmap)));
  if (SUCCEEDED (hr))
    hr = (IWICImagingFactory_CreateEncoder (factory, format, 0, (&encoder)));
  if (SUCCEEDED (hr))
    hr = (IWICBitmapEncoder_Initialize (encoder, stream,
					WICBitmapEncoderNoCache));
  if (SUCCEEDED (hr))
    hr = (IWICBitmapEncoder_CreateNewFrame (encoder, (&frame), 0));
  if (SUCCEEDED (hr))
    hr = (IWICBitmapFrameEncode_Initialize (frame, 0));
  if (SUCCEEDED (hr))
    {
      double dpi = ((dib -> biXPelsPerMeter) * 0.0254);
      hr = (IWICBitmapFrameEncode_SetResolution (frame, dpi, dpi));
    }
  /* WriteSource converts the pixels to a format the encoder takes.  */
  if (SUCCEEDED (hr))
    hr = (IWICBitmapFrameEncode_WriteSource
	  (frame, ((IWICBitmapSource *) bitmap), 0));
  if (SUCCEEDED (hr))
    hr = (IWICBitmapFrameEncode_Commit (frame));
  if (SUCCEEDED (hr))
    hr = (IWICBitmapEncoder_Commit (encoder));
  if (frame != 0) IWICBitmapFrameEncode_Release (frame);
  if (encoder != 0) IWICBitmapEncoder_Release (encoder);
  if (bitmap != 0) IWICBitmap_Release (bitmap);
  return (hr);
}

static HRESULT
make_factory (IWICImagingFactory ** factory)
{
  return (CoCreateInstance ((&CLSID_WICImagingFactory), 0,
			    CLSCTX_INPROC_SERVER, (&IID_IWICImagingFactory),
			    ((void **) factory)));
}

static HRESULT
save_picture (struct graphics_window * w, const WCHAR * name)
{
  const GUID * format = (image_format (name));
  DWORD size;
  BITMAPINFOHEADER * dib;
  IWICImagingFactory * factory = 0;
  IWICStream * stream = 0;
  HRESULT hr;
  if (format == 0)
    return (E_INVALIDARG);
  dib = (picture_dib (w, (&size)));
  if (dib == 0)
    return (E_FAIL);
  hr = (make_factory (&factory));
  if (SUCCEEDED (hr))
    hr = (IWICImagingFactory_CreateStream (factory, (&stream)));
  if (SUCCEEDED (hr))
    hr = (IWICStream_InitializeFromFilename (stream, name, GENERIC_WRITE));
  if (SUCCEEDED (hr))
    hr = (encode_picture (factory, dib, size, format, ((IStream *) stream)));
  if (stream != 0) IWICStream_Release (stream);
  if (factory != 0) IWICImagingFactory_Release (factory);
  free (dib);
  if (FAILED (hr) && (stream != 0))
    DeleteFileW (name);
  return (hr);
}

/* DIB, a picture of SIZE bytes from picture_dib, top row first, as a
   PNG file in memory for the clipboard; 0 if it can't be made.  */
static HGLOBAL
picture_png (BITMAPINFOHEADER * dib, DWORD size)
{
  IWICImagingFactory * factory = 0;
  IStream * stream = 0;
  HGLOBAL png = 0;
  STATSTG stat;
  HGLOBAL memory;
  HRESULT hr = (make_factory (&factory));
  if (SUCCEEDED (hr))
    hr = (CreateStreamOnHGlobal (0, TRUE, (&stream)));
  if (SUCCEEDED (hr))
    hr = (encode_picture (factory, dib, size, (&GUID_ContainerFormatPng),
			  stream));
  /* The stream's memory can be larger than the file in it.  */
  if (SUCCEEDED (hr))
    hr = (IStream_Stat (stream, (&stat), STATFLAG_NONAME));
  if (SUCCEEDED (hr))
    hr = (GetHGlobalFromStream (stream, (&memory)));
  if (SUCCEEDED (hr)
      && ((png = (GlobalAlloc (GMEM_MOVEABLE,
			       ((SIZE_T) (stat . cbSize . QuadPart)))))
	  != 0))
    {
      memcpy ((GlobalLock (png)), (GlobalLock (memory)),
	      ((size_t) (stat . cbSize . QuadPart)));
      GlobalUnlock (memory);
      GlobalUnlock (png);
    }
  if (stream != 0) IStream_Release (stream);
  if (factory != 0) IWICImagingFactory_Release (factory);
  return (png);
}

/* Put W's picture on the clipboard as a PNG, which keeps its
   resolution, and as a DIB, for programs that take no PNG.  */
static int
copy_picture (struct graphics_window * w, HWND hwnd)
{
  DWORD size;
  BITMAPINFOHEADER * dib = (picture_dib (w, (&size)));
  HGLOBAL h = ((dib == 0) ? 0 : (GlobalAlloc (GMEM_MOVEABLE, size)));
  HGLOBAL png = ((h == 0) ? 0 : (picture_png (dib, size)));
  int ok = 0;
  if (h != 0)
    {
      /* The DIB bottom-up, as programs expect it.  */
      BITMAPINFOHEADER * to = (GlobalLock (h));
      int height = (- (dib -> biHeight));
      size_t stride = (((((size_t) (dib -> biWidth)) * 3) + 3) & ~3);
      int y;
      (*to) = (*dib);
      (to -> biHeight) = height;
      for (y = 0; (y < height); y += 1)
	memcpy ((((BYTE *) (to + 1)) + ((height - 1 - y) * stride)),
		(((BYTE *) (dib + 1)) + (y * stride)), stride);
      GlobalUnlock (h);
      if (OpenClipboard (hwnd))
	{
	  EmptyClipboard ();
	  /* The clipboard owns what it takes.  */
	  if ((png != 0)
	      && ((SetClipboardData ((RegisterClipboardFormatW (L"PNG")), png))
		  != 0))
	    png = 0;
	  ok = ((SetClipboardData (CF_DIB, h)) != 0);
	  CloseClipboard ();
	}
      if (!ok)
	GlobalFree (h);
    }
  if (png != 0)
    GlobalFree (png);
  free (dib);
  return (ok);
}

/* The window menu's "Save picture as...".  */
static void
save_picture_as (struct graphics_window * w, HWND hwnd)
{
  WCHAR name [MAX_PATH] = L"plot.png";
  OPENFILENAMEW ofn;
  ZeroMemory ((&ofn), (sizeof (ofn)));
  (ofn . lStructSize) = (sizeof (ofn));
  (ofn . hwndOwner) = hwnd;
  (ofn . lpstrFilter)
    = (L"PNG image (*.png)\0*.png\0BMP image (*.bmp)\0*.bmp\0"
       L"JPEG image (*.jpg)\0*.jpg;*.jpeg\0");
  (ofn . lpstrFile) = name;
  (ofn . nMaxFile) = MAX_PATH;
  (ofn . lpstrDefExt) = L"png";
  (ofn . Flags) = (OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR);
  /* Any complaint goes to the console: Scheme shows no message boxes.  */
  if ((GetSaveFileNameW (&ofn))
      && (FAILED (save_picture (w, name))))
    {
      fputs ("\n;The picture was not saved: use a name ending in .png, .bmp or .jpg.\n",
	     stderr);
      fflush (stderr);
    }
}

/* Give HWND's title bar the colours of the apps' theme: dark if they
   are dark.  (Windows 10 2004 and later; before, nothing changes.)  */
static void
set_title_bar_theme (HWND hwnd)
{
  DWORD light = 1;
  DWORD size = (sizeof (light));
  BOOL dark;
  if (dwm_set_window_attribute == 0)
    return;
  dark
    = (((RegGetValueW
	 (HKEY_CURRENT_USER,
	  (L"Software\\Microsoft\\Windows\\CurrentVersion"
	   L"\\Themes\\Personalize"),
	  L"AppsUseLightTheme", RRF_RT_REG_DWORD, 0, (&light), (&size)))
	== ERROR_SUCCESS)
       && (light == 0));
  /* DWMWA_USE_IMMERSIVE_DARK_MODE, which older SDKs lack.  */
  dwm_set_window_attribute (hwnd, 20, (&dark), (sizeof (dark)));
}

static LRESULT CALLBACK
graphics_window_procedure (HWND hwnd, UINT message, WPARAM wparam,
			   LPARAM lparam)
{
  struct graphics_window * w = (window_of (hwnd));
  switch (message)
    {
    case WM_ERASEBKGND:
      return (1);

    case WM_PAINT:
      {
	PAINTSTRUCT ps;
	HDC dc = (BeginPaint (hwnd, (&ps)));
	RECT client;
	GetClientRect (hwnd, (&client));
	EnterCriticalSection (&graphics_lock);
	if ((w != 0) && (w -> in_use) && ((w -> dc) != 0))
	  {
	    int cw = (client . right);
	    int ch = (client . bottom);
	    if ((cw == (w -> bitmap_width)) && (ch == (w -> bitmap_height)))
	      BitBlt (dc, 0, 0, cw, ch, (w -> dc), 0, 0, SRCCOPY);
	    else
	      {
		SetStretchBltMode (dc, HALFTONE);
		SetBrushOrgEx (dc, 0, 0, 0);
		StretchBlt (dc, 0, 0, cw, ch, (w -> dc), 0, 0,
			    (w -> bitmap_width), (w -> bitmap_height), SRCCOPY);
	      }
	    /* Done with the pixels before Scheme can change them.  */
	    GdiFlush ();
	  }
	else
	  FillRect (dc, (&client), ((HBRUSH) (GetStockObject (WHITE_BRUSH))));
	LeaveCriticalSection (&graphics_lock);
	EndPaint (hwnd, (&ps));
	return (0);
      }

    case WM_SIZE:
      InvalidateRect (hwnd, 0, FALSE);
      return (0);

    case WM_DPICHANGED:
      {
	/* Moved to a monitor of another resolution: the window takes
	   the size Windows suggests, which keeps its size in device
	   coordinates, and the picture is made sharper if the monitor
	   is.  */
	const RECT * r = ((const RECT *) lparam);
	if (w != 0)
	  {
	    EnterCriticalSection (&graphics_lock);
	    if (w -> in_use)
	      raise_dpi (w, (HIWORD (wparam)));
	    LeaveCriticalSection (&graphics_lock);
	  }
	SetWindowPos (hwnd, 0, (r -> left), (r -> top),
		      ((r -> right) - (r -> left)), ((r -> bottom) - (r -> top)),
		      (SWP_NOZORDER | SWP_NOACTIVATE));
	InvalidateRect (hwnd, 0, FALSE);
	return (0);
      }

    case WM_SETTINGCHANGE:
      /* The theme changed, perhaps from light to dark.  */
      if ((lparam != 0)
	  && ((wcscmp (((const WCHAR *) lparam), L"ImmersiveColorSet")) == 0))
	set_title_bar_theme (hwnd);
      return (DefWindowProcW (hwnd, message, wparam, lparam));

    case WM_CLOSE:
      if (w != 0)
	(w -> hidden) = 1;
      ShowWindow (hwnd, SW_HIDE);
      return (0);

    case WM_LBUTTONDOWN:
    case WM_MBUTTONDOWN:
    case WM_RBUTTONDOWN:
      {
	/* Buttons are numbered as X numbers them, from 0: left, middle,
	   right.  Ctrl with the left button is the middle one, for mice
	   and touchpads without it.  */
	int button = ((message == WM_RBUTTONDOWN) ? 2
		      : ((message == WM_MBUTTONDOWN)
			 || ((wparam & MK_CONTROL) != 0)) ? 1
		      : 0);
	RECT client;
	GetClientRect (hwnd, (&client));
	EnterCriticalSection (&graphics_lock);
	if ((w != 0) && (w -> in_use)
	    && ((client . right) > 0) && ((client . bottom) > 0))
	  /* The picture is stretched to the window's size.  */
	  queue_press (w,
		       (MulDiv (((short) (LOWORD (lparam))), (w -> width),
				(client . right))),
		       (MulDiv (((short) (HIWORD (lparam))), (w -> height),
				(client . bottom))),
		       button);
	LeaveCriticalSection (&graphics_lock);
	return (0);
      }

    case WM_SYSCOMMAND:
      if ((w != 0) && ((wparam & 0xFFF0) == IDM_COPY))
	{
	  copy_picture (w, hwnd);
	  return (0);
	}
      if ((w != 0) && ((wparam & 0xFFF0) == IDM_SAVE))
	{
	  save_picture_as (w, hwnd);
	  return (0);
	}
      return (DefWindowProcW (hwnd, message, wparam, lparam));

    case WM_MOUSEACTIVATE:
      /* A click on the picture need not take the focus; one on the
	 frame (to move or resize the window) activates it.  */
      if ((LOWORD (lparam)) == HTCLIENT)
	return (MA_NOACTIVATE);
      return (DefWindowProcW (hwnd, message, wparam, lparam));

    default:
      return (DefWindowProcW (hwnd, message, wparam, lparam));
    }
}

/* The size of the frame of W's window on a monitor of DPI.  */
static void
frame_size (struct graphics_window * w, int dpi,
	    int * frame_width, int * frame_height)
{
  RECT r = { 0, 0, (at_dpi ((w -> width), dpi)), (at_dpi ((w -> height), dpi)) };
  if (adjust_window_rect_for_dpi != 0)
    adjust_window_rect_for_dpi ((&r), WS_OVERLAPPEDWINDOW, FALSE,
				WINDOW_EX_STYLE, dpi);
  else
    AdjustWindowRectEx ((&r), WS_OVERLAPPEDWINDOW, FALSE, WINDOW_EX_STYLE);
  (*frame_width) = ((r . right) - (r . left));
  (*frame_height) = ((r . bottom) - (r . top));
}

/* Where the frame goes: as with X geometry, a negative coordinate
   counts from the right or bottom edge of the screen's work area.  The
   distances are in device coordinates, as the picture is.  */
static void
frame_position (struct graphics_window * w, int fw, int fh, int dpi,
		int * x, int * y)
{
  RECT work;
  if (!SystemParametersInfoW (SPI_GETWORKAREA, 0, (&work), 0))
    {
      (work . left) = 0;
      (work . top) = 0;
      (work . right) = (GetSystemMetrics (SM_CXSCREEN));
      (work . bottom) = (GetSystemMetrics (SM_CYSCREEN));
    }
  (*x) = (((w -> frame_x) >= 0)
	  ? ((work . left) + (at_dpi ((w -> frame_x), dpi)))
	  : ((work . right) - fw + (at_dpi ((w -> frame_x), dpi))));
  (*y) = (((w -> frame_y) >= 0)
	  ? ((work . top) + (at_dpi ((w -> frame_y), dpi)))
	  : ((work . bottom) - fh + (at_dpi ((w -> frame_y), dpi))));
}

static LRESULT CALLBACK
control_window_procedure (HWND hwnd, UINT message, WPARAM wparam,
			  LPARAM lparam)
{
  switch (message)
    {
    case WM_GRAPHICS_DIRTY:
      /* A window drawn in: shown now, and then every REFRESH_MSEC
	 while Scheme draws.  */
      if (refreshing)
	return (0);
      refreshing = 1;
      SetTimer (control_window, 1, REFRESH_MSEC, 0);
      /* Fall through.  */
    case WM_TIMER:
      {
	int i;
	int any = 0;
	/* The table changes on Scheme's thread.  InvalidateRect only
	   posts a message to this thread, so it may hold the lock.  */
	EnterCriticalSection (&graphics_lock);
	for (i = 0; (i < MAX_WINDOWS); i += 1)
	  {
	    struct graphics_window * w = (&windows[i]);
	    if ((w -> in_use) && ((w -> hwnd) != 0)
		&& (InterlockedExchange ((&w -> dirty), 0)))
	      {
		InvalidateRect ((w -> hwnd), 0, FALSE);
		any = 1;
	      }
	  }
	LeaveCriticalSection (&graphics_lock);
	/* No timer while nothing is drawn: an idle window costs nothing.  */
	if ((!any) && (message == WM_TIMER))
	  {
	    KillTimer (control_window, 1);
	    refreshing = 0;
	  }
	return (0);
      }

    case WM_GRAPHICS_OPEN:
      {
	struct graphics_window * w = (&windows[wparam]);
	int system_choice = (((w -> frame_x) == DEFAULT_POSITION)
			     || ((w -> frame_y) == DEFAULT_POSITION));
	int dpi = ((get_dpi_for_system == 0) ? 96 : (get_dpi_for_system ()));
	int fw, fh, x, y;
	HWND window;
	HMENU menu;
	if (hidden_mode)
	  return (1);
	/* Made at the size for the system's resolution, and made again
	   at the size for its monitor's, if that differs, before it is
	   shown.  */
	frame_size (w, dpi, (&fw), (&fh));
	if (system_choice)
	  {
	    x = CW_USEDEFAULT;
	    y = CW_USEDEFAULT;
	  }
	else
	  frame_position (w, fw, fh, dpi, (&x), (&y));
	window
	  = (CreateWindowExW (WINDOW_EX_STYLE, window_class, (w -> title),
			      WS_OVERLAPPEDWINDOW, x, y, fw, fh, 0, 0,
			      (GetModuleHandleW (0)), 0));
	if (window == 0)
	  return (0);
	if ((window_dpi (window)) != dpi)
	  {
	    dpi = (window_dpi (window));
	    frame_size (w, dpi, (&fw), (&fh));
	    if (system_choice)
	      SetWindowPos (window, 0, 0, 0, fw, fh,
			    (SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE));
	    else
	      {
		frame_position (w, fw, fh, dpi, (&x), (&y));
		SetWindowPos (window, 0, x, y, fw, fh,
			      (SWP_NOZORDER | SWP_NOACTIVATE));
	      }
	  }
	/* The picture, empty so far, at the sharpest monitor's
	   resolution; if there is no memory for that, as it is.  */
	EnterCriticalSection (&graphics_lock);
	raise_dpi (w, (sharpest_dpi (window)));
	LeaveCriticalSection (&graphics_lock);
	SetWindowLongPtrW (window, GWLP_USERDATA, ((LONG_PTR) w));
	set_title_bar_theme (window);
	menu = (GetSystemMenu (window, FALSE));
	if (menu != 0)
	  {
	    AppendMenuW (menu, MF_SEPARATOR, 0, 0);
	    AppendMenuW (menu, MF_STRING, IDM_COPY, L"&Copy picture");
	    AppendMenuW (menu, MF_STRING, IDM_SAVE, L"&Save picture as...");
	  }
	ShowWindow (window, SW_SHOWNOACTIVATE);
	(w -> hwnd) = window;
	return (1);
      }

    case WM_GRAPHICS_CLOSE:
      DestroyWindow ((HWND) lparam);
      return (0);

    case WM_GRAPHICS_SHOW:
      ShowWindow ((HWND) lparam, SW_SHOWNOACTIVATE);
      return (0);

    case WM_GRAPHICS_FRAME:
      {
	/* Move (wparam 0) or resize (wparam 1) the window's frame.  */
	struct graphics_window * w = (window_of ((HWND) lparam));
	int dpi = (window_dpi ((HWND) lparam));
	if (w == 0)
	  return (0);
	if (wparam == 0)
	  {
	    RECT r;
	    int x, y;
	    GetWindowRect ((HWND) lparam, (&r));
	    frame_position (w, ((r . right) - (r . left)),
			    ((r . bottom) - (r . top)), dpi, (&x), (&y));
	    SetWindowPos ((HWND) lparam, 0, x, y, 0, 0,
			  (SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE));
	  }
	else
	  {
	    int fw, fh;
	    frame_size (w, dpi, (&fw), (&fh));
	    SetWindowPos ((HWND) lparam, 0, 0, 0, fw, fh,
			  (SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE));
	  }
	return (0);
      }

    case WM_GRAPHICS_SAVE:
      return ((LRESULT) (save_picture (((struct graphics_window *) wparam),
				       ((const WCHAR *) lparam))));

    case WM_GRAPHICS_COPY:
      {
	struct graphics_window * w = ((struct graphics_window *) wparam);
	return (copy_picture (w, (w -> hwnd)));
      }

    case WM_GRAPHICS_TITLE:
      {
	struct graphics_window * w = (window_of ((HWND) lparam));
	if (w != 0)
	  SetWindowTextW ((HWND) lparam, (w -> title));
	return (0);
      }

    default:
      return (DefWindowProcW (hwnd, message, wparam, lparam));
    }
}

static DWORD WINAPI
window_thread_procedure (LPVOID arg)
{
  MSG msg;
  WNDCLASSEXW wc;
  (void) arg;
  /* For the image encoder and the file dialog.  */
  CoInitializeEx (0, (COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE));
  /* The windows this thread makes are drawn at their monitors'
     resolutions, and told when that changes.  If this fails (Windows
     10 before 1703), they are DPI-unaware, as the rest of the process
     is, and the functions above give 96.  */
  if (set_thread_dpi_awareness_context != 0)
    set_thread_dpi_awareness_context
      (DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

  ZeroMemory ((&wc), (sizeof (wc)));
  (wc . cbSize) = (sizeof (wc));
  (wc . style) = (CS_HREDRAW | CS_VREDRAW);
  (wc . lpfnWndProc) = graphics_window_procedure;
  (wc . hInstance) = (GetModuleHandleW (0));
  (wc . hCursor) = (LoadCursor (0, IDC_CROSS));
  (wc . hIcon) = (LoadIcon (0, IDI_APPLICATION));
  (wc . lpszClassName) = window_class;
  RegisterClassExW (&wc);

  ZeroMemory ((&wc), (sizeof (wc)));
  (wc . cbSize) = (sizeof (wc));
  (wc . lpfnWndProc) = control_window_procedure;
  (wc . hInstance) = (GetModuleHandleW (0));
  (wc . lpszClassName) = control_class;
  RegisterClassExW (&wc);

  control_window
    = (CreateWindowExW (0, control_class, L"", 0, 0, 0, 0, 0, HWND_MESSAGE,
			0, (GetModuleHandleW (0)), 0));
  SetEvent (window_thread_ready);
  if (control_window == 0)
    return (1);
  while ((GetMessageW ((&msg), 0, 0, 0)) > 0)
    {
      TranslateMessage (&msg);
      DispatchMessageW (&msg);
    }
  return (0);
}

static void
initialize_graphics (void)
{
  if (graphics_initialized)
    return;
  hidden_mode
    = ((GetEnvironmentVariableW (L"MITSCHEME_GRAPHICS_HIDDEN", 0, 0)) != 0);
  {
    HMODULE user32 = (GetModuleHandleW (L"user32.dll"));
#define LOOK_UP(type, name)						\
    ((type) ((void (*) (void)) (GetProcAddress (user32, name))))
    set_thread_dpi_awareness_context
      = (LOOK_UP (set_dpi_context_t, "SetThreadDpiAwarenessContext"));
    get_dpi_for_window = (LOOK_UP (get_dpi_for_window_t, "GetDpiForWindow"));
    get_dpi_for_system = (LOOK_UP (get_dpi_for_system_t, "GetDpiForSystem"));
    adjust_window_rect_for_dpi
      = (LOOK_UP (adjust_rect_for_dpi_t, "AdjustWindowRectExForDpi"));
    system_parameters_for_dpi
      = (LOOK_UP (system_parameters_for_dpi_t, "SystemParametersInfoForDpi"));
#undef LOOK_UP
  }
  {
    /* Windows 8.1's and Vista's, in libraries of their own, never
       unloaded.  */
    HMODULE shcore
      = (LoadLibraryExW (L"shcore.dll", 0, LOAD_LIBRARY_SEARCH_SYSTEM32));
    HMODULE dwmapi
      = (LoadLibraryExW (L"dwmapi.dll", 0, LOAD_LIBRARY_SEARCH_SYSTEM32));
    if (shcore != 0)
      get_dpi_for_monitor
	= ((get_dpi_for_monitor_t)
	   ((void (*) (void)) (GetProcAddress (shcore, "GetDpiForMonitor"))));
    if (dwmapi != 0)
      dwm_set_window_attribute
	= ((set_window_attribute_t)
	   ((void (*) (void)) (GetProcAddress (dwmapi,
					       "DwmSetWindowAttribute"))));
  }
  InitializeCriticalSection (&graphics_lock);
  window_thread_ready = (CreateEvent (0, TRUE, FALSE, 0));
  window_thread
    = (CreateThread (0, 0, window_thread_procedure, 0, 0, 0));
  if (window_thread != 0)
    WaitForSingleObject (window_thread_ready, INFINITE);
  graphics_initialized = 1;
}

/* Drawing, on Scheme's thread */

static struct graphics_window *
arg_window (int n)
{
  uintptr_t i = (arg_ulong_index_integer (n, MAX_WINDOWS));
  if (!graphics_initialized || !((windows[i]) . in_use))
    error_bad_range_arg (n);
  return (&windows[i]);
}

static int
clamp_coordinate (intptr_t v)
{
  if (v < (-MAX_COORDINATE)) return (-MAX_COORDINATE);
  if (v > MAX_COORDINATE) return (MAX_COORDINATE);
  return ((int) v);
}

static int
arg_coordinate (int n)
{
  return (clamp_coordinate (arg_integer (n)));
}

/* A device coordinate, which may be fractional, within MAX_COORDINATE
   either way; 0 if it is not a number.  */
static double
clamp_place (double v)
{
  if (v != v)			/* NaN */
    return (0);
  if (v < (-MAX_COORDINATE)) return (-MAX_COORDINATE);
  if (v > MAX_COORDINATE) return (MAX_COORDINATE);
  return (v);
}

/* Argument N, a device coordinate: an integer or a flonum.  */
static double
arg_place (int n)
{
  return (clamp_place (arg_real_number (n)));
}

/* Device coordinate V in W's bitmap's pixels.  */
static double
in_bitmap (struct graphics_window * w, double v)
{
  return ((v * (w -> dpi)) / 96);
}

/* The same, on the nearest boundary between pixels: where a point's
   square starts, so that it is sharp.  */
static double
on_pixel (struct graphics_window * w, double v)
{
  return (floor ((in_bitmap (w, v)) + 0.5));
}

/* A colour, #xRRGGBB.  */
static unsigned int
arg_color (int n)
{
  return ((unsigned int) ((arg_ulong_integer (n)) & 0xFFFFFF));
}

/* The pen's width in the bitmap's pixels: a point is a square that
   wide, and a line is that wide.  */
static int
pen_width (struct graphics_window * w)
{
  int width = (at_dpi ((w -> line_width), (w -> dpi)));
  return ((width < 1) ? 1 : width);
}

/* The rasterizer's clip rectangle, in the bitmap's pixels: the clip
   rectangle's pixels, or the whole picture.  */
static void
set_clip (struct graphics_window * w)
{
  struct raster * r = (&w -> raster);
  (r -> clip_left) = 0;
  (r -> clip_top) = 0;
  (r -> clip_right) = (w -> bitmap_width);
  (r -> clip_bottom) = (w -> bitmap_height);
  if (w -> clipped)
    {
      int left = (at_dpi ((w -> clip . left), (w -> dpi)));
      int top = (at_dpi ((w -> clip . top), (w -> dpi)));
      int right = (at_dpi (((w -> clip . right) + 1), (w -> dpi)));
      int bottom = (at_dpi (((w -> clip . bottom) + 1), (w -> dpi)));
      if (left > (r -> clip_left)) (r -> clip_left) = left;
      if (top > (r -> clip_top)) (r -> clip_top) = top;
      if (right < (r -> clip_right)) (r -> clip_right) = right;
      if (bottom < (r -> clip_bottom)) (r -> clip_bottom) = bottom;
    }
}

/* Fill W's whole picture with its background colour.  */
static void
fill_background (struct graphics_window * w)
{
  unsigned int * p = (w -> raster . pixels);
  unsigned int * end
    = (p + (((size_t) (w -> bitmap_width)) * (w -> bitmap_height)));
  unsigned int colour = (w -> raster . background);
  while (p < end)
    (*p++) = colour;
}

/* The font of text at DPI: the system's for messages (Segoe UI, 9
   points), smoothed in grays.  ClearType's coloured edges would go into
   saved and copied pictures, and would show when the picture is
   stretched.  */
static HFONT
make_font (int dpi)
{
  NONCLIENTMETRICSW metrics;
  ZeroMemory ((&metrics), (sizeof (metrics)));
  (metrics . cbSize) = (sizeof (metrics));
  /* Its size at 96 dpi: SystemParametersInfo gives it at the calling
     thread's resolution, which the window thread's is not.  (Without
     the ForDpi version, every thread is DPI-unaware.)  */
  if (! ((system_parameters_for_dpi != 0)
	 ? (system_parameters_for_dpi (SPI_GETNONCLIENTMETRICS,
				       (sizeof (metrics)), (&metrics), 0, 96))
	 : (SystemParametersInfoW (SPI_GETNONCLIENTMETRICS, (sizeof (metrics)),
				   (&metrics), 0))))
    return (0);
  (metrics . lfMessageFont . lfHeight)
    = (MulDiv ((metrics . lfMessageFont . lfHeight), dpi, 96));
  (metrics . lfMessageFont . lfQuality) = ANTIALIASED_QUALITY;
  return (CreateFontIndirectW (& (metrics . lfMessageFont)));
}

/* A DIB section of WIDTH x HEIGHT 32-bit pixels, the top row first,
   and in *PIXELS its pixels; 0 if there is no memory for it.  */
static HBITMAP
make_dib (int width, int height, unsigned int ** pixels)
{
  BITMAPINFO info;
  void * bits = 0;
  HBITMAP bitmap;
  ZeroMemory ((&info), (sizeof (info)));
  (info . bmiHeader . biSize) = (sizeof (BITMAPINFOHEADER));
  (info . bmiHeader . biWidth) = width;
  (info . bmiHeader . biHeight) = (- height);
  (info . bmiHeader . biPlanes) = 1;
  (info . bmiHeader . biBitCount) = 32;
  (info . bmiHeader . biCompression) = BI_RGB;
  bitmap = (CreateDIBSection (0, (&info), DIB_RGB_COLORS, (&bits), 0, 0));
  (*pixels) = bits;
  return (bitmap);
}

/* Copy into W's picture what fits of the old one, OLD_WIDTH x
   OLD_HEIGHT pixels at OLD_DPI, which is at most W's: each old pixel
   becomes a block of new ones, not a blur.  */
static void
carry_over (struct graphics_window * w, const unsigned int * old,
	    int old_width, int old_height, int old_dpi)
{
  int dpi = (w -> dpi);
  int width = (MulDiv (old_width, dpi, old_dpi));
  int height = (MulDiv (old_height, dpi, old_dpi));
  int x, y;
  if (width > (w -> bitmap_width))
    width = (w -> bitmap_width);
  if (height > (w -> bitmap_height))
    height = (w -> bitmap_height);
  for (y = 0; (y < height); y += 1)
    {
      /* The old pixel under the new one's middle.  */
      int old_y = ((((2 * y) + 1) * old_dpi) / (2 * dpi));
      const unsigned int * from
	= (old + (((size_t) ((old_y < old_height) ? old_y : (old_height - 1)))
		  * old_width));
      unsigned int * to
	= ((w -> raster . pixels) + (((size_t) y) * (w -> bitmap_width)));
      if (dpi == old_dpi)
	memcpy (to, from, (width * (sizeof (*to))));
      else
	{
	  /* As for OLD_Y, OLD_X is (2X + 1) OLD_DPI / 2 DPI, which goes
	     up by at most 1 for each X; REMAINDER is what the division
	     leaves.  */
	  int old_x = 0;
	  int remainder = old_dpi;
	  for (x = 0; (x < width); x += 1)
	    {
	      (to[x]) = (from[(old_x < old_width) ? old_x : (old_width - 1)]);
	      remainder += (2 * old_dpi);
	      if (remainder >= (2 * dpi))
		{
		  remainder -= (2 * dpi);
		  old_x += 1;
		}
	    }
	}
    }
}

/* Make W's bitmap, for a picture of WIDTH x HEIGHT at DPI, keeping
   what fits of the old picture, enlarged if its resolution was less;
   under graphics_lock.  False, with W as it was, if there is
   no memory for it.  */
static int
make_bitmap (struct graphics_window * w, int width, int height, int dpi)
{
  int bitmap_width = (at_dpi (width, dpi));
  int bitmap_height = (at_dpi (height, dpi));
  unsigned int * pixels;
  HBITMAP bitmap = (make_dib (bitmap_width, bitmap_height, (&pixels)));
  int old_dpi = (w -> dpi);
  if (bitmap == 0)
    return (0);
  /* Room to draw in it, so that drawing needs no more memory.  */
  if (! (raster_reserve ((&w -> raster), bitmap_width)))
    {
      DeleteObject (bitmap);
      return (0);
    }
  if ((w -> dc) == 0)
    {
      HDC dc = (CreateCompatibleDC (0));
      if (dc == 0)
	{
	  DeleteObject (bitmap);
	  return (0);
	}
      (w -> dc) = dc;
      (w -> initial_bitmap) = (SelectObject (dc, bitmap));
      (w -> bitmap) = bitmap;
      (w -> width) = width;
      (w -> height) = height;
      (w -> dpi) = dpi;
      (w -> bitmap_width) = bitmap_width;
      (w -> bitmap_height) = bitmap_height;
      (w -> raster . pixels) = pixels;
      (w -> raster . width) = bitmap_width;
      (w -> raster . height) = bitmap_height;
      fill_background (w);
    }
  else
    {
      HBITMAP old = (w -> bitmap);
      const unsigned int * old_pixels = (w -> raster . pixels);
      int old_bitmap_width = (w -> bitmap_width);
      int old_bitmap_height = (w -> bitmap_height);
      SelectObject ((w -> dc), bitmap);
      (w -> bitmap) = bitmap;
      (w -> width) = width;
      (w -> height) = height;
      (w -> dpi) = dpi;
      (w -> bitmap_width) = bitmap_width;
      (w -> bitmap_height) = bitmap_height;
      (w -> raster . pixels) = pixels;
      (w -> raster . width) = bitmap_width;
      (w -> raster . height) = bitmap_height;
      fill_background (w);
      carry_over (w, old_pixels, old_bitmap_width, old_bitmap_height, old_dpi);
      DeleteObject (old);
    }
  if (((w -> font) == 0) || (dpi != old_dpi))
    {
      if ((w -> font) != 0)
	DeleteObject (w -> font);
      (w -> font) = (make_font (dpi));
    }
  set_clip (w);
  return (1);
}

/* Text arguments are UTF-8 bytevectors (string->utf8).  */

static WCHAR *
arg_utf8_text (int n, int * length_r)
{
  uintptr_t length;
  const char * utf8 = ((const char *) (arg_bytevector (n, (&length))));
  int wide_length
    = ((length == 0)
       ? 0
       : (MultiByteToWideChar (CP_UTF8, 0, utf8, ((int) length), 0, 0)));
  WCHAR * wide = (OS_malloc ((wide_length + 1) * (sizeof (WCHAR))));
  if (wide_length > 0)
    MultiByteToWideChar (CP_UTF8, 0, utf8, ((int) length), wide, wide_length);
  (wide [wide_length]) = 0;
  (*length_r) = wide_length;
  return (wide);
}

/* Copy argument N, a title, into TITLE (TITLE_SIZE characters).  */
static void
arg_title (int n, WCHAR * title)
{
  int length;
  WCHAR * wide = (arg_utf8_text (n, (&length)));
  if (length > (TITLE_SIZE - 1))
    length = (TITLE_SIZE - 1);
  memcpy (title, wide, (length * (sizeof (WCHAR))));
  (title [length]) = 0;
  OS_free (wide);
}

/* Free a window's drawing objects and its slot; under graphics_lock.  */
static void
release_window (struct graphics_window * w)
{
  if ((w -> dc) != 0)
    {
      SelectObject ((w -> dc), (w -> initial_bitmap));
      DeleteDC (w -> dc);
    }
  if ((w -> bitmap) != 0) DeleteObject (w -> bitmap);
  if ((w -> font) != 0) DeleteObject (w -> font);
  raster_release (&w -> raster);
  ZeroMemory (w, (sizeof (*w)));
}

/* W's bitmap changed: the window thread is told when one first does.  */
static void
mark_dirty (struct graphics_window * w)
{
  if ((InterlockedExchange ((&w -> dirty), 1)) == 0)
    PostMessageW (control_window, WM_GRAPHICS_DIRTY, 0, 0);
}

/* Have the window thread do MESSAGE (with WPARAM) to W's window, if it
   has one: it has none in hidden mode.  */
static void
window_request (struct graphics_window * w, UINT message, WPARAM wparam)
{
  if ((w -> hwnd) != 0)
    SendMessageW (control_window, message, wparam, ((LPARAM) (w -> hwnd)));
}

/* Draw TEXT, LENGTH characters, with its baseline starting at X, Y in
   W's bitmap.  GDI draws it white on black into a mask of its own,
   whose grays (its anti-aliasing) are the coverages it is drawn with,
   as everything is, in the drawing mode and within the clip.  False if
   there was no memory for the mask.  */
static int
draw_text (struct graphics_window * w, int x, int y, const WCHAR * text,
	   int length)
{
  HDC dc = (CreateCompatibleDC (w -> dc));
  HGDIOBJ font;
  TEXTMETRICW metrics;
  SIZE size;
  int ok = 1;
  if (dc == 0)
    return (0);
  font = (SelectObject (dc, (((w -> font) != 0)
			     ? ((HGDIOBJ) (w -> font))
			     : (GetStockObject (DEFAULT_GUI_FONT)))));
  if ((GetTextMetricsW (dc, (&metrics)))
      && (GetTextExtentPoint32W (dc, text, length, (&size))))
    {
      /* Room for parts of letters beyond their advances.  */
      int margin = (metrics . tmAveCharWidth);
      int width = ((size . cx) + (2 * margin));
      int height = (metrics . tmHeight);
      unsigned int * mask;
      HBITMAP bitmap = (make_dib (width, height, (&mask)));
      if (bitmap != 0)
	{
	  HGDIOBJ initial = (SelectObject (dc, bitmap));
	  memset (mask, 0, (((size_t) width) * height * (sizeof (*mask))));
	  SetTextColor (dc, (RGB (255, 255, 255)));
	  SetBkMode (dc, TRANSPARENT);
	  SetTextAlign (dc, (TA_BASELINE | TA_LEFT | TA_NOUPDATECP));
	  TextOutW (dc, margin, (metrics . tmAscent), text, length);
	  GdiFlush ();
	  /* A pixel's green byte is its coverage.  */
	  raster_mask ((&w -> raster), (((unsigned char *) mask) + 1), 4,
		       (4 * width), (x - margin), (y - (metrics . tmAscent)),
		       width, height);
	  SelectObject (dc, initial);
	  DeleteObject (bitmap);
	}
      else
	ok = 0;
    }
  SelectObject (dc, font);
  DeleteDC (dc);
  return (ok);
}

#define DRAW(w, body) do						\
{									\
  EnterCriticalSection (&graphics_lock);				\
  body;									\
  mark_dirty (w);							\
  LeaveCriticalSection (&graphics_lock);				\
} while (0)

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-AVAILABLE?", Prim_win32_graphics_available_p, 0, 0,
  "True if graphics windows can be opened.")
{
  PRIMITIVE_HEADER (0);
  PRIMITIVE_RETURN (BOOLEAN_TO_OBJECT ((GetSystemMetrics (SM_CXSCREEN)) > 0));
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-OPEN", Prim_win32_graphics_open, 5, 5,
  "(WIDTH HEIGHT TITLE X Y)\n\
Open a graphics window with a WIDTH by HEIGHT picture, at screen\n\
position X, Y (as with X geometry, negative counts from the right or\n\
bottom; -1000000 lets the system choose), titled TITLE (a UTF-8\n\
bytevector).  Return its index, or #F if as many are open as can be.")
{
  PRIMITIVE_HEADER (5);
  {
    int width = ((int) (arg_index_integer (1, 16385)));
    int height = ((int) (arg_index_integer (2, 16385)));
    int x = (arg_coordinate (4));
    int y = (arg_coordinate (5));
    WCHAR title [TITLE_SIZE];
    int i;
    int ok = 0;
    struct graphics_window * w = 0;
    if ((width == 0) || (height == 0))
      error_bad_range_arg ((width == 0) ? 1 : 2);
    /* Every argument before taking a slot, which an error would leak.  */
    arg_title (3, title);
    initialize_graphics ();
    if (control_window == 0)
      error_external_return ();
    EnterCriticalSection (&graphics_lock);
    for (i = 0; (i < MAX_WINDOWS); i += 1)
      if (! ((windows[i]) . in_use))
	{
	  w = (&windows[i]);
	  ZeroMemory (w, (sizeof (*w)));
	  (w -> in_use) = 1;
	  break;
	}
    if (w != 0)
      {
	(w -> raster . foreground) = 0x000000;
	(w -> raster . background) = 0xFFFFFF;
	(w -> raster . mode) = 3;
	(w -> line_width) = 1;
	(w -> frame_x) = x;
	(w -> frame_y) = y;
	memcpy ((w -> title), title, (sizeof (title)));
	/* At 96 dpi until its window opens, when it takes the sharpest
	   monitor's resolution.  */
	ok = (make_bitmap (w, width, height, 96));
	if (!ok)
	  release_window (w);
      }
    LeaveCriticalSection (&graphics_lock);
    if (w == 0)
      PRIMITIVE_RETURN (SHARP_F);
    if (!ok)
      error_external_return ();
    if (! (SendMessageW (control_window, WM_GRAPHICS_OPEN, i, 0)))
      {
	EnterCriticalSection (&graphics_lock);
	release_window (w);
	LeaveCriticalSection (&graphics_lock);
	error_external_return ();
      }
    PRIMITIVE_RETURN (ULONG_TO_FIXNUM (i));
  }
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-CLOSE", Prim_win32_graphics_close, 1, 1,
  "(WINDOW)\nClose WINDOW.")
{
  PRIMITIVE_HEADER (1);
  {
    struct graphics_window * w = (arg_window (1));
    window_request (w, WM_GRAPHICS_CLOSE, 0);
    EnterCriticalSection (&graphics_lock);
    release_window (w);
    LeaveCriticalSection (&graphics_lock);
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-CLEAR", Prim_win32_graphics_clear, 1, 1,
  "(WINDOW)\nFill WINDOW with its background colour, and show it.")
{
  PRIMITIVE_HEADER (1);
  {
    struct graphics_window * w = (arg_window (1));
    int show = (w -> hidden);
    DRAW (w, fill_background (w));
    if (show)
      {
	(w -> hidden) = 0;
	window_request (w, WM_GRAPHICS_SHOW, 0);
      }
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-DRAW-LINE", Prim_win32_graphics_draw_line, 5, 5,
  "(WINDOW X0 Y0 X1 Y1)\nDraw a line, in pixels (integers or flonums).\n\
False if there was no memory to draw it.")
{
  PRIMITIVE_HEADER (5);
  {
    struct graphics_window * w = (arg_window (1));
    double x0 = (arg_place (2));
    double y0 = (arg_place (3));
    double x1 = (arg_place (4));
    double y1 = (arg_place (5));
    /* Along an axis, on whole pixels, as its end points are; otherwise
       where it is.  */
    double (* place) (struct graphics_window *, double)
      = (((x0 == x1) || (y0 == y1)) ? on_pixel : in_bitmap);
    int ok;
    DRAW (w, {
	int pen = (pen_width (w));
	double half = (0.5 * pen);
	ok = (raster_line ((&w -> raster), ((place (w, x0)) + half),
			   ((place (w, y0)) + half), ((place (w, x1)) + half),
			   ((place (w, y1)) + half), pen, (w -> line_style)));
      });
    PRIMITIVE_RETURN (BOOLEAN_TO_OBJECT (ok));
  }
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-DRAW-POINT", Prim_win32_graphics_draw_point, 3, 3,
  "(WINDOW X Y)\nDraw a point, in pixels (integers or flonums), on the\n\
nearest whole pixels of the picture.  False if there was no memory to\n\
draw it.")
{
  PRIMITIVE_HEADER (3);
  {
    struct graphics_window * w = (arg_window (1));
    double x = (arg_place (2));
    double y = (arg_place (3));
    int ok;
    DRAW (w, {
	double left = (on_pixel (w, x));
	double top = (on_pixel (w, y));
	int pen = (pen_width (w));
	ok = (raster_rectangle ((&w -> raster), left, top, (left + pen),
				(top + pen)));
      });
    PRIMITIVE_RETURN (BOOLEAN_TO_OBJECT (ok));
  }
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-DRAW-TEXT", Prim_win32_graphics_draw_text, 4, 4,
  "(WINDOW X Y TEXT)\nDraw TEXT (a UTF-8 bytevector) with its baseline\n\
starting at X, Y (integers or flonums), on the nearest pixel of the\n\
picture.  False if there was no memory to draw it.")
{
  PRIMITIVE_HEADER (4);
  {
    struct graphics_window * w = (arg_window (1));
    double x = (arg_place (2));
    double y = (arg_place (3));
    int length;
    WCHAR * wide = (arg_utf8_text (4, (&length)));
    int ok = 1;
    if (length > 0)
      DRAW (w, ok = (draw_text (w, ((int) (on_pixel (w, x))),
				((int) (on_pixel (w, y))), wide, length)));
    OS_free (wide);
    PRIMITIVE_RETURN (BOOLEAN_TO_OBJECT (ok));
  }
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-FILL-POLYGON", Prim_win32_graphics_fill_polygon, 2, 2,
  "(WINDOW POINTS)\nFill the polygon whose corners are the vector\n\
POINTS: X0 Y0 X1 Y1 ..., in pixels (integers or flonums).  False if\n\
there was no memory to fill it.")
{
  PRIMITIVE_HEADER (2);
  {
    struct graphics_window * w = (arg_window (1));
    SCHEME_OBJECT v = (VECTOR_ARG (2));
    uintptr_t n = ((VECTOR_LENGTH (v)) / 2);
    uintptr_t i;
    double * corners;
    int ok;
    if ((n < 3) || (n > INT_MAX))
      error_bad_range_arg (2);
    for (i = 0; (i < (2 * n)); i += 1)
      if (! ((FIXNUM_P (VECTOR_REF (v, i))) || (FLONUM_P (VECTOR_REF (v, i)))))
	error_wrong_type_arg (2);
    corners = (OS_malloc (2 * n * (sizeof (double))));
    DRAW (w, {
	/* Corners are at the top left of their pixels.  */
	for (i = 0; (i < (2 * n)); i += 1)
	  {
	    SCHEME_OBJECT c = (VECTOR_REF (v, i));
	    (corners[i])
	      = (in_bitmap (w, (clamp_place ((FIXNUM_P (c))
					     ? (FIXNUM_TO_DOUBLE (c))
					     : (FLONUM_TO_DOUBLE (c))))));
	  }
	ok = (raster_polygon ((&w -> raster), corners, ((int) n)));
      });
    OS_free (corners);
    PRIMITIVE_RETURN (BOOLEAN_TO_OBJECT (ok));
  }
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-SET-COLORS", Prim_win32_graphics_set_colors, 3, 3,
  "(WINDOW FOREGROUND BACKGROUND)\nSet the colours, as #xRRGGBB.")
{
  PRIMITIVE_HEADER (3);
  {
    struct graphics_window * w = (arg_window (1));
    unsigned int fg = (arg_color (2));
    unsigned int bg = (arg_color (3));
    EnterCriticalSection (&graphics_lock);
    (w -> raster . foreground) = fg;
    (w -> raster . background) = bg;
    LeaveCriticalSection (&graphics_lock);
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-SET-LINE", Prim_win32_graphics_set_line, 4, 4,
  "(WINDOW STYLE WIDTH MODE)\nSet the line style (0-7), the line width\n\
in pixels, and the drawing mode (0-15, as X11's).")
{
  PRIMITIVE_HEADER (4);
  {
    struct graphics_window * w = (arg_window (1));
    int style = ((int) (arg_index_integer (2, 8)));
    int width = ((int) (arg_index_integer (3, 100)));
    int mode = ((int) (arg_index_integer (4, 16)));
    EnterCriticalSection (&graphics_lock);
    (w -> line_style) = style;
    (w -> line_width) = width;
    (w -> raster . mode) = mode;
    LeaveCriticalSection (&graphics_lock);
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-SET-CLIP", Prim_win32_graphics_set_clip, 5, 5,
  "(WINDOW LEFT TOP RIGHT BOTTOM)\nClip drawing to a rectangle of pixels;\n\
#F for LEFT clips to the whole picture.")
{
  PRIMITIVE_HEADER (5);
  {
    struct graphics_window * w = (arg_window (1));
    int clipped = ((ARG_REF (2)) != SHARP_F);
    RECT clip = { 0, 0, 0, 0 };
    if (clipped)
      {
	(clip . left) = (arg_coordinate (2));
	(clip . top) = (arg_coordinate (3));
	(clip . right) = (arg_coordinate (4));
	(clip . bottom) = (arg_coordinate (5));
      }
    EnterCriticalSection (&graphics_lock);
    (w -> clipped) = clipped;
    (w -> clip) = clip;
    set_clip (w);
    LeaveCriticalSection (&graphics_lock);
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-RESIZE", Prim_win32_graphics_resize, 3, 3,
  "(WINDOW WIDTH HEIGHT)\nChange the size of WINDOW's picture (keeping\n\
what fits) and of the window.  False, with both as they were, if there\n\
is no memory for the picture.")
{
  PRIMITIVE_HEADER (3);
  {
    struct graphics_window * w = (arg_window (1));
    int width = ((int) (arg_index_integer (2, 16385)));
    int height = ((int) (arg_index_integer (3, 16385)));
    int ok;
    if ((width == 0) || (height == 0))
      error_bad_range_arg ((width == 0) ? 2 : 3);
    EnterCriticalSection (&graphics_lock);
    ok = (make_bitmap (w, width, height, (w -> dpi)));
    mark_dirty (w);
    LeaveCriticalSection (&graphics_lock);
    if (ok)
      window_request (w, WM_GRAPHICS_FRAME, 1);
    PRIMITIVE_RETURN (BOOLEAN_TO_OBJECT (ok));
  }
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-MOVE", Prim_win32_graphics_move, 3, 3,
  "(WINDOW X Y)\nMove WINDOW to X, Y on the screen (negative: from the\n\
right or bottom, as with X geometry).")
{
  PRIMITIVE_HEADER (3);
  {
    struct graphics_window * w = (arg_window (1));
    (w -> frame_x) = (arg_coordinate (2));
    (w -> frame_y) = (arg_coordinate (3));
    window_request (w, WM_GRAPHICS_FRAME, 0);
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-SET-TITLE", Prim_win32_graphics_set_title, 2, 2,
  "(WINDOW TEXT)\nSet WINDOW's title to TEXT (a UTF-8 bytevector).")
{
  PRIMITIVE_HEADER (2);
  {
    struct graphics_window * w = (arg_window (1));
    arg_title (2, (w -> title));
    window_request (w, WM_GRAPHICS_TITLE, 0);
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-READ-BUTTON", Prim_win32_graphics_read_button, 1, 1,
  "(WINDOW)\nTake the oldest mouse button press on WINDOW's picture, as\n\
#(X Y BUTTON): pixels, and 0 (left), 1 (middle, or Ctrl and left) or\n\
2 (right).  #F if there is none; #T if there is none and the user has\n\
closed the window.")
{
  PRIMITIVE_HEADER (1);
  {
    struct graphics_window * w = (arg_window (1));
    int press [3];
    int n;
    EnterCriticalSection (&graphics_lock);
    n = (w -> n_presses);
    if (n > 0)
      {
	memcpy (press, ((w -> presses) [0]), (sizeof (press)));
	memmove (((w -> presses) [0]), ((w -> presses) [1]),
		 ((n - 1) * (sizeof (press))));
	(w -> n_presses) = (n - 1);
      }
    LeaveCriticalSection (&graphics_lock);
    if (n == 0)
      PRIMITIVE_RETURN (BOOLEAN_TO_OBJECT (w -> hidden));
    {
      SCHEME_OBJECT v = (make_vector (3, SHARP_F, true));
      VECTOR_SET (v, 0, (LONG_TO_FIXNUM (press[0])));
      VECTOR_SET (v, 1, (LONG_TO_FIXNUM (press[1])));
      VECTOR_SET (v, 2, (LONG_TO_FIXNUM (press[2])));
      PRIMITIVE_RETURN (v);
    }
  }
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-DISCARD-BUTTONS", Prim_win32_graphics_discard_buttons, 1, 1,
  "(WINDOW)\nForget the mouse button presses on WINDOW not yet read.")
{
  PRIMITIVE_HEADER (1);
  {
    struct graphics_window * w = (arg_window (1));
    EnterCriticalSection (&graphics_lock);
    (w -> n_presses) = 0;
    LeaveCriticalSection (&graphics_lock);
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-PRESS", Prim_win32_graphics_press, 4, 4,
  "(WINDOW X Y BUTTON)\nAs if mouse button BUTTON (0-2) were pressed at X, Y in WINDOW's\n\
picture (pixels): for tests.")
{
  PRIMITIVE_HEADER (4);
  {
    struct graphics_window * w = (arg_window (1));
    int x = (arg_coordinate (2));
    int y = (arg_coordinate (3));
    int button = ((int) (arg_index_integer (4, 3)));
    EnterCriticalSection (&graphics_lock);
    queue_press (w, x, y, button);
    LeaveCriticalSection (&graphics_lock);
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-SET-DPI", Prim_win32_graphics_set_dpi, 2, 2,
  "(WINDOW DPI)\nAs when WINDOW's window reaches a monitor of DPI dots per inch\n\
(96 is 100%): its picture is made again at DPI if that is sharper.\n\
For tests.")
{
  PRIMITIVE_HEADER (2);
  {
    struct graphics_window * w = (arg_window (1));
    int dpi = ((int) (arg_index_integer (2, 961)));
    int ok;
    if (dpi < 48)
      error_bad_range_arg (2);
    EnterCriticalSection (&graphics_lock);
    ok = (raise_dpi (w, dpi));
    mark_dirty (w);
    LeaveCriticalSection (&graphics_lock);
    if (!ok)
      error_external_return ();
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-SAVE-IMAGE", Prim_win32_graphics_save_image, 2, 2,
  "(WINDOW FILENAME)\nWrite WINDOW's picture to FILENAME (a UTF-8\n\
bytevector) in the format its extension names: .png, .bmp, .jpg,\n\
.jpeg, .gif, .tif or .tiff.")
{
  PRIMITIVE_HEADER (2);
  {
    struct graphics_window * w = (arg_window (1));
    int length;
    WCHAR * name = (arg_utf8_text (2, (&length)));
    HRESULT hr;
    if ((image_format (name)) == 0)
      {
	OS_free (name);
	error_bad_range_arg (2);
      }
    hr = ((HRESULT) (SendMessageW (control_window, WM_GRAPHICS_SAVE,
				   ((WPARAM) w), ((LPARAM) name))));
    OS_free (name);
    if (FAILED (hr))
      error_external_return ();
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}

DEFINE_PRIMITIVE ("WIN32-GRAPHICS-COPY-IMAGE", Prim_win32_graphics_copy_image, 1, 1,
  "(WINDOW)\nPut WINDOW's picture on the clipboard.")
{
  PRIMITIVE_HEADER (1);
  {
    struct graphics_window * w = (arg_window (1));
    if (! (SendMessageW (control_window, WM_GRAPHICS_COPY, ((WPARAM) w), 0)))
      error_external_return ();
  }
  PRIMITIVE_RETURN (UNSPECIFIC);
}
