MIT/GNU Scheme 12.1 and scmutils for Windows
============================================

This is MIT/GNU Scheme, with scmutils, the Scheme mathematics library
that "Structure and Interpretation of Classical Mechanics" (Sussman and
Wisdom) uses, built for 64-bit Windows 10 and 11.  It needs nothing
else: no Cygwin, no X server, no installation.  Unpack it anywhere and
run one of the two programs:

  mechanics.exe    Scheme with scmutils loaded: the system of the book.
  mit-scheme.exe   plain MIT/GNU Scheme.

Both run in a console window (double-click them, or start them from
Windows Terminal, cmd or PowerShell).  Leave with (exit).


Trying it out
-------------

In mechanics.exe:

  (define ((L-harmonic m k) local)
    (let ((q (coordinate local))
          (v (velocity local)))
      (- (* 1/2 m (square v)) (* 1/2 k (square q)))))

  (show-expression
   (((Lagrange-equations (L-harmonic 'm 'k)) (literal-function 'x)) 't))

  (define win (frame 0 10 -1.5 1.5))
  (plot-function win (lambda (t) (cos t)) 0 10 .01)

Graphics windows keep their pictures when covered or resized, and do
not take the keyboard from the console.  Closing one hides it; the next
(graphics-clear win) shows it again.


Your own files
--------------

  (pwd)                       where Scheme looks for files
  (cd "C:/Users/me/sicm")     change it ("\\" works too, doubled)
  (load "chapter1.scm")       load a file
  (cf "chapter1")             compile it to native code (chapter1.com)

Files may be saved as UTF-8, with or without a byte-order mark.

A file named scheme.ini in your home folder (C:\Users\<you>) is loaded
when Scheme starts.


Command line
------------

  mit-scheme.exe --help       the options
  mechanics.exe --load file.scm
  mit-scheme.exe --band mechanics.com   the same as mechanics.exe

The library (the lib folder) is found next to the program.  Another
place can be given with --library or the MITSCHEME_LIBRARY_PATH
environment variable.


Licence and sources
-------------------

MIT/GNU Scheme is Copyright (C) Massachusetts Institute of Technology,
and scmutils Copyright (C) MIT; both are free software under the GNU
General Public License, version 2 or later: see COPYING.txt and
COPYING-scmutils.txt.  This build is made from these sources:

  MIT/GNU Scheme 12.1, with the changes for Windows:
      https://www.gnu.org/software/mit-scheme/
  scmutils (20230902):
      https://groups.csail.mit.edu/mac/users/gjs/6946/mechanics-system-installation/native-code/

The book itself is published by The MIT Press.
