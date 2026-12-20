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
- The old Windows port was **GUI-only** (Scheme ran in its own window,
  `ntscreen.c`).  A console channel (VT input/output, for WezTerm and
  Windows Terminal) is new work.
- `nttrap.c` is i386 (`Eip`, `Esp`, `__try`).  Plan: vectored exception
  handler, as in the Cygwin port's `uxtrap.c`, works with GCC and MSVC.
- `cmpauxmd/x86-64.m4` has an unfinished `WIN32` mode (Intel syntax for
  MASM, register block through `RegistersPtr`).  MinGW uses the GNU-syntax
  output with the static `Registers` array; MSVC will need MASM output
  (or clang's assembler): to do.
- File positions in `ntfile.c` are 32-bit (`SetFilePointer`): fix with
  `SetFilePointerEx`.
- Runtime: `runtime.pkg`'s nt branch lacks 12.1's SRFI 112 exports
  (`os-name`, `machine-name`, ...) that `unxprm.scm` gained.

## Building (current state)

    powershell -File windows\tools\build.ps1 [-Toolchain mingw|msvc] [-Clean]

MinGW-w64 GCC 13.2 (UCRT) from Strawberry Perl is on PATH on gauss; MSVC
14.52 with ml64 and CMake/Ninja come with Visual Studio 18.
