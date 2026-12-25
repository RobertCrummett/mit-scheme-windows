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

/* Anti-aliased drawing into a picture of 32-bit pixels, for graphics
   windows (ntgraph.c).

   Every shape is a polygon: a line is a rectangle along it, half its
   width longer at each end; each dash of a dashed line is a piece of
   that rectangle; a point is a square.  A polygon is clipped to the
   clip rectangle, then scan converted by accumulating coverage, the
   method of font-rs (Raph Levien), as in stb_truetype's newer
   rasterizer: each edge adds, to the cells of each row it crosses, the
   change in the area it encloses that it makes in each cell, so that a
   sum along the row gives each pixel's coverage, the fraction of it
   inside the polygon (by the nonzero rule).  The rows are converted a
   band at a time, in cells as wide as the picture, kept from one shape
   to the next.

   A pixel is then drawn on in proportion to its coverage: the colour
   the drawing mode makes from the foreground and the pixel (X11's 16
   bitwise operations, on each 8-bit channel) is mixed with the pixel,
   in sRGB values, as CoreGraphics and Cairo do.  Text is drawn the same
   way, from a mask of coverages.  */

#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include "ntraster.h"

/* Rows converted at a time.  */
#define BAND 32
/* Corners of a polygon that clipping has room for without more memory:
   enough for lines and points, quadrilaterals, whatever is cut off.  */
#define FEW_CORNERS 16

/* BUFFER, of *ROOM items of SIZE, with room for N, the new room zeroed;
   0 if there is no memory for it (BUFFER is as it was).  */
static void *
room_for (void * buffer, size_t * room, size_t n, size_t size)
{
  size_t new_room;
  char * grown;
  if (n <= (*room))
    return (buffer);
  new_room = ((n > (2 * (*room))) ? n : (2 * (*room)));
  grown = (realloc (buffer, (new_room * size)));
  if (grown == 0)
    return (0);
  memset ((grown + ((*room) * size)), 0, ((new_room - (*room)) * size));
  (*room) = new_room;
  return (grown);
}

/* The colour mode R's drawing mode makes on a pixel of colour D.  */
static unsigned int
combine (const struct raster * r, unsigned int d)
{
  unsigned int s = (r -> foreground);
  switch (r -> mode)
    {
    case 0: return (r -> background);
    case 1: return (s & d);
    case 2: return (s & ~d);
    case 4: return (~s & d);
    case 5: return (d);
    case 6: return (s ^ d);
    case 7: return (s | d);
    case 8: return (~ (s | d));
    case 9: return (~ (s ^ d));
    case 10: return (~d);
    case 11: return (s | ~d);
    case 12: return (~s);
    case 13: return (~s | d);
    case 14: return (~s | ~d);
    default: return (s);	/* 3 and 15 */
    }
}

/* Draw on the pixel at P with coverage A (1-255).  */
static void
put (const struct raster * r, unsigned int * p, int a)
{
  unsigned int d = ((*p) & 0xFFFFFF);
  unsigned int s = ((combine (r, d)) & 0xFFFFFF);
  if (a >= 255)
    (*p) = s;
  else
    {
      unsigned int mixed = 0;
      int shift;
      for (shift = 0; (shift < 24); shift += 8)
	{
	  int dc = ((d >> shift) & 0xFF);
	  int sc = ((s >> shift) & 0xFF);
	  mixed |= (((unsigned int) (((dc * 255) + ((sc - dc) * a) + 127) / 255))
		    << shift);
	}
      (*p) = mixed;
    }
}

/* Add the part of the edge from AX, AY to BX, BY within ROWS rows of
   cells, W to a row, to the cells and to the spans (each row's first and
   last cell changed).  The edge is within the cells' columns: 0 <= x <=
   W - 2.  */
static void
add_edge (float * cells, int w, int * spans, int rows,
	  double ax, double ay, double bx, double by)
{
  double direction = 1;
  double dxdy, dydx, x;
  int y, y_end;
  if (ay == by)
    return;
  if (ay > by)
    {
      double t;
      t = ax; ax = bx; bx = t;
      t = ay; ay = by; by = t;
      direction = -1;
    }
  if ((by <= 0) || (ay >= rows))
    return;
  dxdy = ((bx - ax) / (by - ay));
  dydx = ((dxdy == 0) ? 0 : (1 / ((dxdy < 0) ? (- dxdy) : dxdy)));
  if (ay < 0)
    {
      /* From where it enters the rows.  */
      ax -= (ay * dxdy);
      ay = 0;
    }
  x = ((ax < 0) ? 0 : (ax > (w - 2)) ? (w - 2) : ax);
  y_end = ((int) (ceil (by)));
  if (y_end > rows)
    y_end = rows;
  for (y = ((int) ay); (y < y_end); y += 1)
    {
      float * row = (cells + (((size_t) y) * w));
      double dy = (((y + 1 < by) ? (y + 1) : by) - ((y > ay) ? y : ay));
      double x_next = (x + (dxdy * dy));
      double d = (dy * direction);
      /* Within the cells, whatever rounding there was.  */
      if (x_next < 0)
	x_next = 0;
      else if (x_next > (w - 2))
	x_next = (w - 2);
      double left = ((x < x_next) ? x : x_next);
      double right = ((x < x_next) ? x_next : x);
      /* Both are at least 0, so a cast is the floor.  */
      int first = ((int) left);
      double left_floor = first;
      int last = (((int) right) + ((right > ((int) right)) ? 1 : 0));
      if (last <= (first + 1))
	{
	  /* Within one column: the area right of the edge's middle.  */
	  double middle = ((0.5 * (x + x_next)) - left_floor);
	  (row[first]) += ((float) (d - (d * middle)));
	  (row[first + 1]) += ((float) (d * middle));
	  last = (first + 1);
	}
      else
	{
	  /* 1 / (right - left), which is DY / |DXDY|  */
	  double s = (dydx / dy);
	  double left_fraction = (left - left_floor);
	  double a0 = (0.5 * s * (1 - left_fraction) * (1 - left_fraction));
	  double right_fraction = ((right - last) + 1);
	  double am = (0.5 * s * right_fraction * right_fraction);
	  (row[first]) += ((float) (d * a0));
	  if (last == (first + 2))
	    (row[first + 1]) += ((float) (d * ((1 - a0) - am)));
	  else
	    {
	      double a1 = (s * (1.5 - left_fraction));
	      int i;
	      (row[first + 1]) += ((float) (d * (a1 - a0)));
	      for (i = (first + 2); (i < (last - 1)); i += 1)
		(row[i]) += ((float) (d * s));
	      (row[last - 1])
		+= ((float) (d * ((1 - (a1 + ((last - first - 3) * s))) - am)));
	    }
	  (row[last]) += ((float) (d * am));
	}
      if (first < (spans[2 * y]))
	(spans[2 * y]) = first;
      if (last > (spans[(2 * y) + 1]))
	(spans[(2 * y) + 1]) = last;
      x = x_next;
    }
}

/* Fill the polygon of N corners XY, within the clip rectangle, and so
   within the picture, which R's cells are as wide as.  */
static int
fill (struct raster * r, const double * xy, int n)
{
  double min_x = (xy[0]);
  double max_x = (xy[0]);
  double min_y = (xy[1]);
  double max_y = (xy[1]);
  int opaque = (((r -> mode) == 3) || ((r -> mode) == 15));
  float * cells = (r -> cells);
  int * spans = (r -> spans);
  int x0, y0, w, h, i, y, band;
  for (i = 1; (i < n); i += 1)
    {
      double x = (xy[2 * i]);
      double yy = (xy[(2 * i) + 1]);
      if (x < min_x) min_x = x;
      if (x > max_x) max_x = x;
      if (yy < min_y) min_y = yy;
      if (yy > max_y) max_y = yy;
    }
  x0 = ((int) (floor (min_x)));
  y0 = ((int) (floor (min_y)));
  /* The pixels from x0 to x0 + w - 2, and cells for two more, which
     the right edges change.  */
  w = ((((int) (ceil (max_x))) - x0) + 2);
  h = (((int) (ceil (max_y))) - y0);
  if ((w <= 2) || (h <= 0))
    return (1);
  /* Never, unless raster_reserve was not called for this picture.  */
  if (((((size_t) w) * BAND) > (r -> n_cells))
      || ((r -> n_spans) < (2 * BAND)))
    return (0);
  for (band = 0; (band < h); band += BAND)
    {
      int rows = (((h - band) < BAND) ? (h - band) : BAND);
      int top = (y0 + band);
      for (y = 0; (y < rows); y += 1)
	{
	  (spans[2 * y]) = INT_MAX;
	  (spans[(2 * y) + 1]) = -1;
	}
      for (i = 0; (i < n); i += 1)
	{
	  int j = (((i + 1) < n) ? (i + 1) : 0);
	  add_edge (cells, w, spans, rows,
		    ((xy[2 * i]) - x0), ((xy[(2 * i) + 1]) - top),
		    ((xy[2 * j]) - x0), ((xy[(2 * j) + 1]) - top));
	}
      /* Each cell changed is read once, and left 0 for the next.  */
      for (y = 0; (y < rows); y += 1)
	{
	  float * row = (cells + (((size_t) y) * w));
	  unsigned int * pixel
	    = ((r -> pixels) + ((((size_t) (top + y)) * (r -> width)) + x0));
	  int last = (spans[(2 * y) + 1]);
	  float sum = 0;
	  int x;
	  for (x = (spans[2 * y]); (x <= last); x += 1)
	    {
	      sum += (row[x]);
	      (row[x]) = 0;
	      if (x < (w - 2))
		{
		  float coverage = ((sum < 0) ? (- sum) : sum);
		  if (coverage >= 1)
		    {
		      if (opaque)
			(pixel[x]) = (r -> foreground);
		      else
			put (r, (pixel + x), 255);
		    }
		  else
		    {
		      int a = ((int) ((coverage * 255) + 0.5f));
		      if (a > 0)
			put (r, (pixel + x), a);
		    }
		}
	    }
	}
    }
  return (1);
}

/* Clip the polygon of N corners IN to the side of the line where
   coordinate AXIS (0 x, 1 y) is at least LIMIT, if ABOVE, or at most,
   into OUT, which has room for 2N; return OUT's corners.  */
static int
clip_side (const double * in, int n, double * out, int axis, double limit,
	   int above)
{
  int m = 0;
  int i;
  for (i = 0; (i < n); i += 1)
    {
      const double * p = (in + (2 * i));
      const double * q = (in + (2 * (((i + 1) < n) ? (i + 1) : 0)));
      int p_in = (above ? ((p[axis]) >= limit) : ((p[axis]) <= limit));
      int q_in = (above ? ((q[axis]) >= limit) : ((q[axis]) <= limit));
      if (p_in)
	{
	  (out[2 * m]) = (p[0]);
	  (out[(2 * m) + 1]) = (p[1]);
	  m += 1;
	}
      if (p_in != q_in)
	{
	  double t = ((limit - (p[axis])) / ((q[axis]) - (p[axis])));
	  (out[(2 * m) + axis]) = limit;
	  (out[(2 * m) + (1 - axis)])
	    = ((p[1 - axis]) + (t * ((q[1 - axis]) - (p[1 - axis]))));
	  m += 1;
	}
    }
  return (m);
}

int
raster_polygon (struct raster * r, const double * xy, int n)
{
  double left = (r -> clip_left);
  double top = (r -> clip_top);
  double right = (r -> clip_right);
  double bottom = (r -> clip_bottom);
  double min_x = (xy[0]);
  double max_x = (xy[0]);
  double min_y = (xy[1]);
  double max_y = (xy[1]);
  int i;
  if ((n < 3) || (left >= right) || (top >= bottom))
    return (1);
  for (i = 1; (i < n); i += 1)
    {
      double x = (xy[2 * i]);
      double y = (xy[(2 * i) + 1]);
      if (x < min_x) min_x = x;
      if (x > max_x) max_x = x;
      if (y < min_y) min_y = y;
      if (y > max_y) max_y = y;
    }
  if ((max_x <= left) || (min_x >= right) || (max_y <= top)
      || (min_y >= bottom))
    return (1);
  if ((min_x >= left) && (max_x <= right) && (min_y >= top)
      && (max_y <= bottom))
    return (fill (r, xy, n));
  {
    /* Against each side in turn, from IN to the other buffer.  */
    static const int axes [4] = { 0, 0, 1, 1 };
    static const int above [4] = { 1, 0, 1, 0 };
    double limits [4];
    const double * in = xy;
    int k;
    (limits[0]) = left;
    (limits[1]) = right;
    (limits[2]) = top;
    (limits[3]) = bottom;
    for (k = 0; (k < 4); k += 1)
      {
	double * out
	  = (room_for (((r -> corners) [k & 1]), (& ((r -> n_corners) [k & 1])),
		       (4 * ((size_t) n)), (sizeof (double))));
	if (out == 0)
	  return (0);
	((r -> corners) [k & 1]) = out;
	n = (clip_side (in, n, out, (axes[k]), (limits[k]), (above[k])));
	if (n < 3)
	  return (1);
	in = out;
      }
    return (fill (r, in, n));
  }
}

int
raster_rectangle (struct raster * r, double left, double top, double right,
		  double bottom)
{
  double xy [8];
  (xy[0]) = left;
  (xy[1]) = top;
  (xy[2]) = right;
  (xy[3]) = top;
  (xy[4]) = right;
  (xy[5]) = bottom;
  (xy[6]) = left;
  (xy[7]) = bottom;
  return (raster_polygon (r, xy, 4));
}

/* The part from T0 to T1 along the line from SX, SY in the direction
   UX, UY (a unit vector), HALF a width to each side.  */
static int
piece (struct raster * r, double sx, double sy, double ux, double uy,
       double half, double t0, double t1)
{
  double nx = ((- uy) * half);
  double ny = (ux * half);
  double xy [8];
  (xy[0]) = ((sx + (ux * t0)) + nx);
  (xy[1]) = ((sy + (uy * t0)) + ny);
  (xy[2]) = ((sx + (ux * t1)) + nx);
  (xy[3]) = ((sy + (uy * t1)) + ny);
  (xy[4]) = ((sx + (ux * t1)) - nx);
  (xy[5]) = ((sy + (uy * t1)) - ny);
  (xy[6]) = ((sx + (ux * t0)) - nx);
  (xy[7]) = ((sy + (uy * t0)) - ny);
  return (raster_polygon (r, xy, 4));
}

/* Narrow *T0 to *T1, along the line from SX, SY in the direction UX,
   UY, to where it is within MARGIN of the clip rectangle; false if it
   never is.  */
static int
visible (const struct raster * r, double sx, double sy, double ux, double uy,
	 double margin, double * t0, double * t1)
{
  double p [4];
  double q [4];
  int k;
  (p[0]) = (- ux);
  (q[0]) = (sx - ((r -> clip_left) - margin));
  (p[1]) = ux;
  (q[1]) = (((r -> clip_right) + margin) - sx);
  (p[2]) = (- uy);
  (q[2]) = (sy - ((r -> clip_top) - margin));
  (p[3]) = uy;
  (q[3]) = (((r -> clip_bottom) + margin) - sy);
  for (k = 0; (k < 4); k += 1)
    if ((p[k]) == 0)
      {
	if ((q[k]) < 0)
	  return (0);
      }
    else
      {
	double t = ((q[k]) / (p[k]));
	if ((p[k]) < 0)
	  {
	    if (t > (*t0))
	      (*t0) = t;
	  }
	else if (t < (*t1))
	  (*t1) = t;
      }
  return ((*t0) <= (*t1));
}

int
raster_line (struct raster * r, double x0, double y0, double x1, double y1,
	     double width, int style)
{
  /* Dashes and gaps, in widths, as the macOS port has them.  */
  static const double dash [] = { 6, 3 };
  static const double dot [] = { 1, 2 };
  static const double dash_dot [] = { 6, 3, 1, 3 };
  static const double dash_dot_dot [] = { 6, 3, 1, 3, 1, 3 };
  static const double * const patterns [8]
    = { 0, dash, dot, dash_dot, dash_dot_dot, dash, dash_dot, dash_dot_dot };
  static const int lengths [8] = { 0, 2, 2, 4, 6, 2, 4, 6 };
  double half = (0.5 * width);
  double dx = (x1 - x0);
  double dy = (y1 - y0);
  double length = (sqrt ((dx * dx) + (dy * dy)));
  double ux, uy, sx, sy, total, period, t, t0, t1;
  const double * pattern;
  int n, i;
  if (length == 0)
    return (raster_rectangle (r, (x0 - half), (y0 - half), (x0 + half),
			      (y0 + half)));
  ux = (dx / length);
  uy = (dy / length);
  /* From half a width before the start to half a width after the end.  */
  sx = (x0 - (ux * half));
  sy = (y0 - (uy * half));
  total = (length + width);
  if ((style <= 0) || (style >= 8))
    return (piece (r, sx, sy, ux, uy, half, 0, total));
  pattern = (patterns[style]);
  n = (lengths[style]);
  period = 0;
  for (i = 0; (i < n); i += 1)
    period += ((pattern[i]) * width);
  /* Only the periods of the pattern that can be seen.  */
  t0 = 0;
  t1 = total;
  if (! (visible (r, sx, sy, ux, uy, width, (&t0), (&t1))))
    return (1);
  t = ((floor (t0 / period)) * period);
  for (i = 0; (t <= t1); i = (((i + 1) < n) ? (i + 1) : 0))
    {
      double next = (t + ((pattern[i]) * width));
      if (((i & 1) == 0)
	  && (! (piece (r, sx, sy, ux, uy, half, t,
			((next < total) ? next : total)))))
	return (0);
      t = next;
    }
  return (1);
}

void
raster_mask (struct raster * r, const unsigned char * coverage, int step,
	     int stride, int x, int y, int width, int height)
{
  int left = ((x > (r -> clip_left)) ? x : (r -> clip_left));
  int top = ((y > (r -> clip_top)) ? y : (r -> clip_top));
  int right = (((x + width) < (r -> clip_right)) ? (x + width)
	       : (r -> clip_right));
  int bottom = (((y + height) < (r -> clip_bottom)) ? (y + height)
		: (r -> clip_bottom));
  int row, column;
  for (row = top; (row < bottom); row += 1)
    {
      const unsigned char * a
	= (coverage + (((size_t) (row - y)) * stride) + ((left - x) * step));
      unsigned int * pixel
	= ((r -> pixels) + ((((size_t) row) * (r -> width)) + left));
      for (column = left; (column < right); column += 1)
	{
	  if ((*a) != 0)
	    put (r, pixel, (*a));
	  a += step;
	  pixel += 1;
	}
    }
}

int
raster_reserve (struct raster * r, int width)
{
  float * cells
    = (room_for ((r -> cells), (& (r -> n_cells)),
		 ((((size_t) width) + 2) * BAND), (sizeof (float))));
  int * spans;
  int k;
  if (cells == 0)
    return (0);
  (r -> cells) = cells;
  spans = (room_for ((r -> spans), (& (r -> n_spans)), (2 * BAND),
		     (sizeof (int))));
  if (spans == 0)
    return (0);
  (r -> spans) = spans;
  for (k = 0; (k < 2); k += 1)
    {
      double * corners
	= (room_for (((r -> corners) [k]), (& ((r -> n_corners) [k])),
		     (4 * FEW_CORNERS), (sizeof (double))));
      if (corners == 0)
	return (0);
      ((r -> corners) [k]) = corners;
    }
  return (1);
}

void
raster_release (struct raster * r)
{
  free (r -> cells);
  free (r -> spans);
  free ((r -> corners) [0]);
  free ((r -> corners) [1]);
  (r -> cells) = 0;
  (r -> n_cells) = 0;
  (r -> spans) = 0;
  (r -> n_spans) = 0;
  ((r -> corners) [0]) = 0;
  ((r -> corners) [1]) = 0;
  ((r -> n_corners) [0]) = 0;
  ((r -> n_corners) [1]) = 0;
}
