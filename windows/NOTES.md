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

- `windows/microcode/` : CMake build, Windows `config.h`, generated
  assembly (`gen-cmpauxmd.sh` regenerates it with any m4).
- `windows/tools/` : `build.ps1` (Idle-priority build + error summary),
  `llp64.py` (the one-off long -> intptr_t rewriter; kept for review and
  for porting later upstream releases).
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
- **Cygwin symlinks** are reparse points Windows cannot open
  (`ERROR_CANT_ACCESS_FILE`); the library must be copied with `cp -L`.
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

1. `windows/tools/host-w32-lib.sh DIST_SRC OUT_LIB`, from Cygwin bash (any
   12.1 x86-64 build will do as host): copies the dist's compiled files,
   compiles the changed Windows runtime files, writes `*-w32.pkd`.
2. `windows/tools/make-bands.ps1`: the native microcode cold-loads the
   runtime (`runtime.com`), then loads compiler and sf (`all.com`).
3. `windows/tools/make-mechanics.ps1 -Scmutils <scmutils-src>`: compiles
   scmutils and saves `mechanics.com`.
4. `windows/tools/run.ps1` runs the exe for tests (Idle priority, input
   file, timeout).

## Building (current state)

    powershell -File windows\tools\build.ps1 [-Toolchain mingw|msvc] [-Clean]

MinGW-w64 GCC 13.2 (UCRT) from Strawberry Perl is on PATH on gauss; MSVC
14.52 with ml64 and CMake/Ninja come with Visual Studio 18.
