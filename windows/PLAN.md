# Native Windows MIT Scheme + scmutils: plan (2026-12-20)

Goal (user, 2026-12-20): a version of MIT Scheme and the mechanics
(scmutils) system that runs natively on Windows: no Cygwin, no X11, easy
to set up, published on GitHub for other people reading SICM on Windows.

Target for readers: download one zip, unpack, run `mechanics.exe` in any
terminal (WezTerm, Windows Terminal, cmd).  You get the scmutils REPL with
our line editor and colours, and `frame` / `plot-point` / `plot-function`
open ordinary Windows windows.

## What we start from (checked 2026-12-20)

- **The hard part of a Windows port is already done**, in our Cygwin-native
  build (`.build/native/cygwin-native.patch`):
  - the x86-64 compiled-code interface speaks the Microsoft x64 calling
    convention (m4 switch `WIN64_ABI` in `cmpauxmd/x86-64.m4`);
  - hardware faults raised while compiled code runs on its own stack are
    caught by a vectored exception handler.

  MinGW-w64 GCC uses the same convention as Cygwin's, so both carry over.
- **Microcode**: MIT Scheme 12.1 still ships the old Win32 microcode
  (`microcode/nt*.c`, about 11,000 lines, including `ntgui.c`,
  `ntscreen.c` and `ntasutl.asm`).  Nothing builds it: `configure.ac` has no
  MinGW case.  It dates from the 32-bit 9.x port and needs updating for
  x86-64 and 12.1 interfaces.
- **Runtime**: only the Unix OS layer is left (`unxprm`, `unxdir`,
  `unix-pathname`).  `runtime.pkg` still has a few `((nt) ...)` branches
  (`ntdir`), but the files behind them are gone.  Restore `ntprm`, `ntdir`,
  DOS pathnames and the console port from MIT Scheme 9.2 (the last release
  with a Windows build), updated to 12.1.
- **scmutils** already supports MIT's old Win32 graphics device:
  `display/open.scm:139` calls `(make-graphics-device 'WIN32 width height
  'GRAYSCALE-128)`.  With a `win32` graphics type in the runtime, plotting
  should need little or no change.  `exdisplay.scm` (TeX rendering of
  expressions) shells out to TeX and a viewer; it is optional.
- **Toolchains on gauss**: MinGW-w64 gcc (from Strawberry Perl, on PATH),
  Visual Studio 18 Community with MSVC 14.44, scoop, gh.  The build needs an
  existing MIT Scheme as host to compile the runtime; our Cygwin-native one
  can serve (on the build machine only, never for readers).  Compiled code
  (`LIAR/x86-64`) calls the microcode only through the assembly interface,
  so code from that host should load under the new microcode.

## Approach (recommended)

Port MIT Scheme 12.1 x86-64 to MinGW-w64 (UCRT), statically linked, so the
result is plain Windows executables with no Cygwin DLL.  Use a project-local
toolchain (winlibs MinGW-w64 zip), changing nothing system-wide.

Alternatives considered:
- *Ship Cygwin's DLL privately and drop only X11.*  Easier, but still
  Cygwin underneath; not what was asked.
- *Port scmutils to Racket or Chez Scheme.*  Native already, but scmutils
  leans on MIT-specific features (apply hooks, entities, the generic
  arithmetic, curried `define` everywhere in the book).  Large, and the
  result would differ from the book's system.
- *Point readers at Emmy (Clojure, formerly SICMUtils).*  Runs anywhere
  today, but it is a different language from the one the book uses.

## Milestones

1. **Microcode builds** with MinGW-w64: a `mingw*` case in `configure.ac`
   (reusing `WIN64_ABI`); the `nt*.c` OS layer brought up to x86-64 and
   12.1; the fault handler moved onto Win32 directly.
2. **Runtime with an `nt` OS layer**: restore and update the Windows files
   from 9.2, build a band, and get a REPL in a Windows console.
3. **Console I/O for the line editor**: VT input and output mode
   (`ENABLE_VIRTUAL_TERMINAL_INPUT/PROCESSING`), so `.build/repl/line-edit.scm`
   works unchanged in WezTerm and Windows Terminal.
4. **scmutils band** (`mechanics`) built on it.  Pass the same SICM ch. 1
   checks as the current install (identical `find-path` results).
5. **Graphics**: a `win32` graphics device that draws into a retained
   off-screen bitmap, so windows redraw after a resize (the problem
   `retain.scm` patches over in X11).  Then scmutils `frame` and plotting.
6. **Packaging**: zip release (launchers, bands, licence texts, sources
   offer); a reader-facing README; CI on GitHub Actions (windows runner).
7. **Publish** on GitHub, only with the user's go-ahead.

Each milestone is tested at Idle priority, without touching the working
install in `C:\Users\rncru\sicm` (it stays as it is until the port
replaces it).

## Licensing and naming

MIT/GNU Scheme and scmutils are GPL: a public fork must carry the
licences, the sources of what it ships, and a list of changes.  Present it
as an unofficial community port, not as an MIT or GNU release.  Never ship
the book PDF or the book's text; link to the authors' HTML instead.

## Decisions (user, 2026-12-20)

- Approved; MinGW-w64 first, but the build must not depend on the compiler
  choice: MSVC must work too.
- Project in `C:\Users\rncru\mit-scheme-windows`, git kept local for now.
- Self-contained, minimal dependencies, very easy build and use: these
  matter most for a public release.  See NOTES.md, "Goals".
- Which GitHub account it will live under: later.
