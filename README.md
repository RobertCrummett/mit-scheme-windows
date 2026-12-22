# MIT/GNU Scheme and scmutils for Windows

An unofficial native port of [MIT/GNU Scheme](https://www.gnu.org/software/mit-scheme/)
12.1 to 64-bit Windows 11 (or 10, from version 1903), with **scmutils**, the mathematics library
used by *Structure and Interpretation of Classical Mechanics* (Sussman and
Wisdom). It needs no Cygwin, no X server and no installation: unpack it and
run `mechanics.exe`.

- Native x86-64 compiled code, as on Linux: the native-code compiler
  (`cf`) works too.
- `frame`, `plot-function` and the rest of scmutils' graphics open
  ordinary Windows windows, which keep their pictures when covered.
- `show-expression` prints the book's two-dimensional notation.
- A line editor for the REPL: multi-line input, history, name completion
  and colours.
- Built with Visual C++, it passes MIT Scheme's own test suite, apart from
  nine subprocess tests that run Unix commands (`/bin/sh`, `cat`).

## Using it

Download the zip, unpack it anywhere, and run `mechanics.exe` (Scheme with
scmutils) or `mit-scheme.exe` (plain Scheme) in a console. Its
[README](windows/dist/README.txt) has examples and details.

## Building it

You need a C compiler. Either:

- **Visual Studio**, the free Community edition or the smaller *Build
  Tools for Visual Studio*, with the workload *Desktop development with
  C++*, which includes CMake and Ninja (tested with Visual Studio 2026);
  or
- **MinGW-w64 GCC**, with CMake and Ninja on `PATH`: for instance
  [Strawberry Perl](https://strawberryperl.com/), which has all three
  (tested), or MSYS2's UCRT64 environment (packages
  `mingw-w64-ucrt-x86_64-gcc`, `-cmake` and `-ninja`).

Then, from this folder:

    windows\build.cmd

It downloads MIT/GNU Scheme 12.1's x86-64 release and scmutils once (into
`build\downloads`, checked against their SHA-256), builds the C part,
compiles what Windows needs with Scheme itself, and makes
`build\dist\mit-scheme-12.1-windows-x86-64.zip`. It takes a minute or
two; the logs are in `build\logs`. Then

    powershell -ExecutionPolicy Bypass -File windows\tools\run-tests.ps1

runs MIT Scheme's own tests.

To build with no internet connection, put those two files in
`build\downloads` first (their URLs are in `windows\tools\common.ps1`;
a failed download prints the one it needs); the build then downloads
nothing.

Visual Studio is used when it is installed. It is the better choice:
MinGW's math library does not raise IEEE floating-point exceptions in some
special cases (`log 0`, overflow in `exp`, ...).
`windows\build.cmd -Toolchain mingw` asks for MinGW.

## What is in this repository

This is MIT/GNU Scheme's source, from the `release-12.1` tag, with:

- the Windows microcode (`src/microcode/nt*.c`), brought up to date for
  64-bit Windows and Scheme 12.1, with a CMake build in
  `windows/microcode` for GCC and Visual C++;
- the Windows runtime files that 12.1 had removed (`src/runtime/nt*.scm`,
  `dos-pathname.scm`, ...), restored and updated;
- `windows/`: the build scripts, the REPL line editor, scmutils settings
  for Windows, and the maintainer's notes ([NOTES.md](windows/NOTES.md)).

For Macs with Apple silicon, see [mit-scheme-macos](https://github.com/RobertCrummett/mit-scheme-macos).

## Licence

MIT/GNU Scheme is free software under the GNU General Public License,
version 2 or later ([COPYING](src/COPYING)), as is scmutils. This port is
not affiliated with MIT or the GNU Project.
