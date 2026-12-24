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

#include "nt.h"
#include "ostty.h"
#include "osenv.h"
#include "ntio.h"
#include "ntconsole.h"

/* The terminal is the console, on the standard handles (ntconsole.c).  */

static Tchannel tty_input_channel;
static Tchannel tty_output_channel;
static Tchannel tty_error_channel;

Tchannel
OS_tty_input_channel (void)
{
  return (tty_input_channel);
}

Tchannel
OS_tty_output_channel (void)
{
  return (tty_output_channel);
}

Tchannel
OS_tty_error_channel (void)
{
  return (tty_error_channel);
}

unsigned int
OS_tty_x_size (void)
{
  unsigned int columns;
  unsigned int rows;
  NT_console_size ((&columns), (&rows));
  return (columns);
}

unsigned int
OS_tty_y_size (void)
{
  unsigned int columns;
  unsigned int rows;
  NT_console_size ((&columns), (&rows));
  return (rows);
}

const char *
OS_tty_command_beep (void)
{
  return ("\a");
}

/* Clearing the screen first scrolls the lines in use up off it, as
   newlines printed at its bottom would, so that the terminal keeps them
   in its scrollback: ESC [ 2 J would erase them.  */
const char *
OS_tty_command_clear (void)
{
  static char command [32 + 1000];
  char * p = command;
  unsigned int columns, rows, column, row, lines;
  NT_console_size ((&columns), (&rows));
  NT_console_cursor ((&column), (&row));
  lines = (row + ((column > 0) ? 1 : 0));
  if (lines > 1000)
    lines = 1000;
  if (lines > 0)
    {
      p += (sprintf (p, "\033[%u;1H", rows));
      memset (p, '\n', lines);
      p += lines;
    }
  strcpy (p, "\033[H\033[J");
  return (command);
}

char *
OS_tty_read_screen (unsigned int * column)
{
  return (NT_console_read_screen (column));
}

void
NT_initialize_tty (void)
{
  NT_initialize_console ((&tty_input_channel), (&tty_output_channel),
			 (&tty_error_channel));
}
