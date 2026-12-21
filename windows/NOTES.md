# MIT/GNU Scheme on native Windows: working notes

Unofficial port of MIT/GNU Scheme 12.1 (x86-64 native code) and scmutils
to 64-bit Windows, without Cygwin, MSYS or X11.  Started 2026-12-20 for
the SICM reader in `C:\Users\rncru\sicm`; meant for public release later.

## Goals (from the user)

- **Using it**: unzip and run `mechanics.exe` (scmutils) or
  `mit-scheme.exe` in any terminal.  No installer, no DLLs, no Cygwin, no
  X server.  Plotting opens ordinary Windows windows.
- **Building it**: as few dependencies as possible.  A C compiler only:
  MinGW-w64 GCC or MSVC, both must work.  As with upstream's x86-64
  distribution, the source release ships compiled Scheme files, so a
  build needs no m4, Python or pre-installed MIT Scheme.  Aim for a plain
  `build.cmd` next to CMake.
- Developers who change Scheme code need a working MIT Scheme to
  recompile it: the Windows build itself, once it exists.

## Repository layout

This is a clone of upstream (remote `upstream` = savannah, fetch only),
branch `windows` from tag `release-12.1`.  No remote of our own yet (user:
keep it local for now).  `.git/info/exclude` ignores `/build/` and `/ref/`.

- `windows/build.cmd` : builds and packages everything (`tools/build-all.ps1`).
- `windows/microcode/` : CMake build, Windows `config.h`, generated
  assembly (`gen-cmpauxmd.sh` regenerates it with any m4), the
  application manifest and version resource.
- `windows/tools/` : `build.ps1` (Idle-priority microcode build + error
  summary), `make-lib.ps1`, `make-bands.ps1`, `make-mechanics.ps1` (the
  Scheme side, below), `run.ps1` (run the exe for a test), `ptytest.c`
  (drive it in a pseudoconsole, optionally on a private desktop, and
  capture graphics windows), `llp64.py` (the one-off long -> intptr_t
  rewriter; kept for review and for porting later upstream releases).
- `windows/repl/` : the REPL line editor built into the bands.
- `windows/scmutils/` : scmutils files changed for Windows, and
  `windows.scm` (settings loaded into the scmutils band).
- `windows/dist/` : the package's README.
- `build/` (ignored) : build trees.  `build/cygwin-lp64/` is the LP64
  regression check (see below).
- `ref/` (ignored) : reference material.

## History of the branch

1. Revert of upstream 3cd11ff49 (2022-09-10, "Eliminate win32 support
   from runtime and a few other places"): restores runtime `ntprm.scm`,
   `ntdir.scm`, `dos-pathname.scm`, `win32-registry.scm`, the `src/win32`
   package (FFI + `graphics.scm`, the `'win32` graphics device scmutils
   uses) and `etc/windows` build scripts.  The microcode `nt*.c` files were
   never removed (last maintained around 2018).
2. The Cygwin-native patch from the sicm project: `WIN64_ABI` in
   `cmpauxmd/x86-64.m4`, Cygwin trap delivery, fasdump fix.
3. CMake build skeleton.
4. LLP64 cleanup: `long` -> `intptr_t` in the shared microcode.
5. Win32 fixes, ongoing.

## Key findings

- **LLP64** was the main blocker: `typedef unsigned long SCHEME_OBJECT`.
  Done by `llp64.py` (see that commit message).  Verified neutral on LP64:
  Cygwin rebuild gives byte-identical objects except the two intended.
  Re-run that check after touching shared files:
  `build/cygwin-lp64/microcode` is a copy of the sicm Cygwin build tree;
  copy the sources in, `make scheme` under `.cygwin\bin\bash.exe` (PATH
  /usr/bin, nice 19), compare `*.o` with `../microcode-old`.
- **Cross-file type mismatches** are real bugs on LLP64 (a `long *` in one
  file, `uintptr_t *` in another).  `build.ps1 -Check` builds with LTO and
  `-Werror=lto-type-mismatch`; run it after changing declarations.  It
  found the bug that corrupted `Free` on the first cold load
  (`OS_syscall_names`).
- **Traps**: a vectored exception handler (`nttrap.c`) moves a fault on
  Scheme's thread to a trampoline that runs uxtrap.c's recovery.  MinGW
  needs `__USE_MINGW_SETJMP_NON_SEH` (config.h) so longjmp does not unwind
  through SEH.  `MITSCHEME_TRAP_DEBUG=1` reports traps and Win32 errors.
- **Console** (`ntconsole.c`): a console program with `main`.  A thread
  reads standard input into a queue; a console is in raw VT mode with a
  small line discipline for cooked mode; pipes pass through.  The old
  GUI terminal window (`ntscreen.c`) is not used.
- **Interrupts from other threads** (timer, console reader, Ctrl-C) must
  suspend Scheme's thread while they change the interrupt registers
  (`OS_grab_interrupt_registers`, nttop.c): compiled code changes the
  interrupt mask and MemTop without the lock, as on Unix where requests
  come from signal handlers on the same thread.  Without this, a stale
  MemTop sends compiled code into the interrupt path with no interrupt
  pending: "Illegal interrupt: 65536".
- **Compiled code is OS-independent**: the x86-64 dist's `.com` files load
  unchanged under the native microcode.  Only the Windows runtime files
  and the `nt` package sets (`*-w32.pkd`) have to be made.
- **Runtime files restored from 9.2** missed 12.1 changes made only to
  their unix siblings: boot initialization (`add-boot-init!`,
  `define-deferred`), the removal of `string-for-primitive`, SRFI 112.
- **Symbolic links** in MIT's tarball (`compiler/machine`, `lib/*`, ...)
  cannot be made by Windows' tar without privileges; make-lib.ps1 copies
  their targets.  Cygwin's symlinks are reparse points Windows cannot open
  (`ERROR_CANT_ACCESS_FILE`), now read from their directory entry.
- **MIT's Unix band runs on the Windows microcode** well enough to be the
  build's host: see below.  What it needed: `MITSCHEME_UNIX_BAND=1` (the
  microcode says "unix"); paths as `/Users/...` (drive-relative for
  Windows, absolute for the Unix runtime; `HOME` and `TMPDIR` too); the
  Unix primitives Windows can provide (prntenv.c, prntfs.c); the polling
  interrupt handler installed in every fixed-objects vector (hooks.c).
- **Graphics** (`ntgraph.c`, `runtime/ntgraph.scm`): device type `win32`.
  Scheme draws into an off-screen bitmap per window; a microcode thread
  owns the windows and repaints them from it, so pictures survive covering
  and resizing while Scheme computes.  Windows never take the focus.
- **Floating point**: the microcode's own C99 environment
  (`cmpintmd/x86-fenv.c`, x87 and SSE through cmpauxmd), not the C
  library's: config.h claims no `fenv.h`.  MinGW-w64's `fesetenv` ignores
  MXCSR (saved environments and `FE_DFL_ENV` did not restore trap masks);
  the Microsoft library's `fenv_t` is its own format.  A trap on the
  Scheme thread is Scheme's even inside a DLL (msvcrt's math); the handler
  clears the flags in both copies of MXCSR and a pending x87 exception.
  MinGW's libm raises no flags for its special cases (`log 0`, `exp`
  overflow, `sin` of infinity): 24 upstream tests fail with MinGW, none
  with MSVC.  MinGW's `fma` is inexact, so that build uses `fma.c`.
- **MSVC**: `cmpauxmd-x86-64.asm` is translated from the `.s` file by
  `tools/gas-to-masm.py`; `tools/check-masm.ps1` proves them the same
  code (both linked by GNU ld, disassembly compared).  setjmp: the
  library's longjmp unwinds (SEH) when the buffer names a frame, so
  config.h zeroes `Frame` after setjmp.  MSVC deletes stores through a
  pointer it can trace to a dying local: nttrap.c passes the trampoline
  frame's address through a volatile.  `src/microcode/ntutl` must not be
  on the include path (1990s `float.h`/`limits.h`).  The C runtime is
  linked in (/MT).
- **Timers**: `ntscreen.h` chose WM_TIMER timers, run by the old GUI
  terminal's window; with no such window none fired (sleeps never
  returned, threads were never preempted).  Now the timer thread's 50 ms
  polling interrupt ticks them (`low_level_timer_tick`).
- **scmutils**: MIT's tarballs (binary and `scmutils-src-*`, all releases)
  lack `kernel/ghelper.scm` and `solve/solve.scm`, symbolic links in MIT's
  tree.  MIT's own band shows they are `ghelper-pro.scm` and
  `nnsolve.scm`.  The binary tarball has no `.com` files (only the Unix
  band), so scmutils is compiled from source.  `kernel/custom-repl.scm`
  needs Edwin at load time; `windows/scmutils/` has the changed copy.
- `cmpauxmd/x86-64.m4` has an unfinished `WIN32` mode (Intel syntax for
  MASM).  MinGW uses the GNU-syntax output; MSVC will need MASM output (or
  clang's assembler): to do.
- File positions in `ntfile.c` are 32-bit (`SetFilePointer`): fix with
  `SetFilePointerEx`.

## Bootstrapping the Scheme side

`windows\build.cmd` does all of this; by hand:

1. `make-lib.ps1 -Tarball mit-scheme-12.1-x86-64.tar.gz`: unpacks MIT's
   release, copies its compiled files and this branch's new or changed
   runtime files (those that differ from the release's and are named in
   runtime.pkg), and runs the release's Unix band on the Windows
   microcode to compile them and write the `*-w32.pkd` package sets.  No
   Scheme but the one being built, no Cygwin.
2. `make-bands.ps1`: the native microcode cold-loads the runtime
   (`runtime.com`), then loads compiler, sf and the line editor
   (`all.com`).
3. `make-mechanics.ps1 -Scmutils <scmutils-src>`: compiles scmutils and
   saves `mechanics.com`.
4. `build-all.ps1` packages `build\dist\mit-scheme-12.1-windows-x86-64`
   and its zip.

## Building (current state)

    windows\build.cmd [-Toolchain auto|msvc|mingw] [-NoMechanics] [-NoZip]
    powershell -File windows\tools\build.ps1 [-Toolchain auto|msvc|mingw] [-Clean] [-Check]

`auto` takes Visual Studio's compiler when it is installed (found with
vswhere; no developer prompt needed), else MinGW-w64 GCC on PATH.

The upstream tests, after a build: `windows\tools\run-tests.ps1
[-Toolchain ...] [-Test runtime/test-string]` (about 75 s; the log is
`build\tests-<toolchain>.log`).  `tests\check.scm` leaves out
`ffi/test-ffi` on Windows, which has no FFI.

MinGW-w64 GCC 13.2 (UCRT) from Strawberry Perl is on PATH on gauss; MSVC
14.51 with ml64 and CMake/Ninja come with Visual Studio 18 (2026).

Results (2026-12-20): with MSVC, 94 of 96 test files
pass; the 9 failing tests in `test-process` and `test-syncproc` run
`/bin/sh` or `cat`, or wait for Unix signals.  With MinGW, also
`test-flonum-except` and `test-floenv` (its libm, above).

A clone made with Git's default `core.autocrlf=true` builds:
`.gitattributes` checks text out with LF, and make-lib.ps1 ignores line
endings anyway.  Tested from a fresh clone in a long path: 79 s.

On x86-64 Linux (LP64), `tools/check-lp64.sh` builds the release's
microcode and this branch's side by side and runs the tests with each:
the same 14 compiler warnings, and 96 of 96 test files pass with both
(2026-12-20, in WSL Ubuntu 24.04, GCC 13).

## Known gaps

- `ntgui.c` still has the old GUI's foreign-function primitives
  (`CALL-FF`, `GET-HANDLE`, `REGISTER-CLASS`, ...), written for 32-bit
  stdcall and `long` handles.  Only `src/win32` (not built) used them;
  they are wrong on x86-64 and should not be called.
- MSVC warns about 350 things, nearly all upstream conversions
  (`C4244`, `C4267`, `C4018`) and deprecations; the pointer truncations
  left are in `obstack_free`'s non-GCC macro (a discarded value) and the
  ntgui.c primitives above.
- No mouse input in graphics windows yet.
