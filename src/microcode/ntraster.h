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

/* Anti-aliased drawing into a picture of 32-bit pixels (ntraster.c).  */

#ifndef SCM_NTRASTER_H
#define SCM_NTRASTER_H

#include <stddef.h>

/* A picture, and how to draw in it.  Coordinates are in its pixels,
   with 0, 0 the top left corner of the top left pixel.  */
struct raster
{
  unsigned int * pixels;	/* 0xRRGGBB each, the top row first */
  int width;			/* a row's pixels */
  int height;
  /* Only pixels with clip_left <= x < clip_right and clip_top <= y <
     clip_bottom are drawn on; within the picture.  */
  int clip_left;
  int clip_top;
  int clip_right;
  int clip_bottom;
  unsigned int foreground;	/* 0xRRGGBB */
  unsigned int background;
  int mode;			/* how it is drawn on a pixel: 0-15 */
  /* Scratch space, kept from one shape to the next (raster_reserve).  */
  float * cells;
  size_t n_cells;
  int * spans;
  size_t n_spans;
  double * corners [2];
  size_t n_corners [2];
};

/* Make room to draw in a picture WIDTH pixels wide: false if there is
   no memory for it, with R as it was.  Lines, points and polygons of a
   few corners then need no more memory.  */
extern int raster_reserve (struct raster *, int);

/* Each of these three is false if there was no memory to draw it.  */

/* The polygon of N corners X0 Y0 X1 Y1 ...  */
extern int raster_polygon (struct raster *, const double *, int);

/* The rectangle from LEFT, TOP to RIGHT, BOTTOM.  */
extern int raster_rectangle (struct raster *, double, double, double,
			     double);

/* A line WIDTH wide from X0, Y0 to X1, Y1, and half WIDTH beyond each,
   in line style STYLE (0 solid, 1-7 dashed): so drawn between the
   middles of two squares WIDTH wide, it covers both.  */
extern int raster_line (struct raster *, double, double, double, double,
			double, int);

/* Draw with the coverages (0-255) of a mask WIDTH x HEIGHT whose top
   left is at X, Y: a pixel's is STEP bytes after the one to its left,
   and STRIDE after the one above.  */
extern void raster_mask (struct raster *, const unsigned char *, int, int,
			 int, int, int, int);

/* Free the scratch space.  */
extern void raster_release (struct raster *);

#endif /* SCM_NTRASTER_H */
