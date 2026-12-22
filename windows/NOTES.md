# Maintaining the Windows port

MIT/GNU Scheme 12.1 (native x86-64 code) and scmutils, built for 64-bit
Windows with no Cygwin, MSYS or X11.  The package is a folder to unzip:
`mit-scheme.exe` and `mechanics.exe` run in any terminal, and plots open
ordinary windows.  Building needs a C compiler (MSVC or MinGW-w64 GCC),
CMake and Ninja; everything else is downloaded from MIT by the build
(or put in `build\downloads` beforehand, to build offline).

This is an unofficial community port, not a release of MIT or of the GNU
Project.  MIT/GNU Scheme and scmutils are GPL: a public copy must carry
the licences, the sources of what it ships, and a list of changes (this
branch's history against `release-12.1`).  Never ship the book (*SICM*)
or its text; link to the authors' HTML edition instead.

## Layout

The branch `windows` starts at upstream's tag `release-12.1`.

- `src/microcode/` : upstream's microcode, made LLP64-clean, with the
  Win32 layer (`nt*.c`, `prnt*.c`) brought to x86-64.
- `src/runtime/` : the Win32 runtime files upstream removed in 2022
  (`ntprm.scm`, `dos-pathname.scm`, `ntgraph.scm`), brought up to 12.1,
  and their entries in `runtime.pkg` and `pathname.scm`.  Directory
  listing is Unix's `unxdir.scm`.  Shared files changed:
  - UTF-8 file names, command lines and environment variables (File
    names, below): `string.scm` and the callers of those primitives
    (`command-line`, `global`, `load`, `os-primitives`, `primitive-io`,
    `rep`, `savres`, `sfile`, `socket`, `wrkdir`);
  - `reader.scm` reads a byte-order mark as whitespace;
  - `usrint.scm` tells messages which characters the console can show,
    so a name in one is not escaped;
  - one upstream bug fixed in `string.scm`: `string-search-forward`
    (and `-backward`, `-all`) checked the start index against the
    caller's optional end, so a start other than 0 failed without an
    end.
- `tests/check.scm` : leaves out `ffi/test-ffi` on Windows (no FFI).
- `windows/build.cmd` : the one command a user runs.
- `windows/microcode/` : the CMake build, Windows `config.h`, the
  assembly interface (generated, committed), manifest, version resource.
- `windows/repl/` : the REPL line editor (`line-edit.scm`), built into
  every band by `install.scm`.
- `windows/scmutils/` : scmutils files changed for Windows, and
  `windows.scm`, loaded into the scmutils band (frame sizes, the mouse,
  and `(source 'name)`, which searches scmutils' sources: the package
  has them in `lib\scmutils`).
- `windows/dist/README.txt` : the package's README (CRLF).
- `windows/tools/` : the build and test scripts, below.
- `build/` (ignored) : everything the build makes.

## How the build works

`windows\build.cmd [-Toolchain auto|msvc|mingw]` runs
`tools/build-all.ps1`, which runs the step scripts below in turn, in one
PowerShell process.  Each program they start (CMake, Scheme) goes
through `Invoke-Program`, which writes its output to
`build\logs\<name>.log` (`msvc-build` or `mingw-build`, `make-lib`,
`runtime-band`, `all-band`, `scmutils-compile`, `mechanics-band`) and
shows the log's end if it fails.  `common.ps1` holds what the steps share
(versions, download hashes, toolchain detection, `Invoke-Program`).

1. **microcode** (`build-microcode.ps1`): CMake and Ninja in `build\<toolchain>`.
   `auto` takes Visual Studio's compiler if vswhere finds one (no
   developer prompt needed), else GCC on PATH.  `findprim` makes the
   primitive table from a list file (a command line with every source
   path passes cmd's 8191-character limit).
2. **sources**: MIT's x86-64 binary release and the scmutils source,
   downloaded to `build\downloads` (a failed download says what to put
   there), checked against SHA-256, unpacked into `build\sources`.
   Windows' tar cannot make the tarball's symbolic links without
   privileges; the build skips them and copies the six under
   `src/compiler` it needs.
3. **library** (`make-lib.ps1`): `build\lib` gets the release's compiled
   files, and the runtime files this branch adds or changes are compiled
   there, with the `*-w32.pkd` package sets.  The compiler is MIT's own
   Unix band (`lib/all.com` from the release), run on the new Windows
   microcode with `MITSCHEME_UNIX_BAND=1`, which makes the microcode say
   "unix".  That band needs paths in the form `/Users/...`:
   drive-relative to Windows, absolute to the Unix runtime.
4. **bands** (`make-bands.ps1`): the native microcode cold-loads the
   runtime (`runtime.com`), then adds the compiler, sf and the line
   editor (`all.com`), which it first compiles in `build\repl`.
5. **scmutils** (`make-mechanics.ps1`): compiles scmutils from source
   (MIT's binary tarball has only a Unix band) and saves
   `mechanics.com`.  MIT's tarballs lack `kernel/ghelper.scm` and
   `solve/solve.scm` (links in MIT's tree); MIT's band shows they are
   `ghelper-pro.scm` and `nnsolve.scm`.  `kernel/custom-repl.scm` needs
   Edwin when it loads, and has no way to show values as 2-D math;
   `windows/scmutils/` has a changed copy, and the build stops if the
   original's hash has changed (merge, then update `$originals`).
6. **package**: `build\dist\mit-scheme-12.1-windows-x86-64` and its zip.

Compiled Scheme is OS-independent: the release's `.com` files load
unchanged under the Windows microcode, so only the files above are
compiled.  Each Scheme run gets its commands on standard input; at the
end of input Scheme exits with code 14 if it is in an error REPL, else 0,
which is how a failure is seen.

PowerShell 5.1 (the one in Windows) is the target for the scripts.  Its
traps: `$input` is an automatic variable; native stderr under
`ErrorActionPreference=Stop` throws; `Start-Process -ArgumentList` does
not quote; .NET adds a byte-order mark to a child's input when the
console code page is 65001.  `Invoke-Program` deals with the last three.

## Design notes

**LLP64.**  Upstream assumes `long` holds a pointer (`typedef unsigned
long SCHEME_OBJECT`).  The shared microcode now uses `intptr_t` and
`uintptr_t`; the commit "microcode: keep Scheme objects in
intptr_t/uintptr_t, not long" says how it was done.  A `long *` in one
file against a `uintptr_t *` in another is a real bug on Windows that
the compiler cannot see: `build-microcode.ps1 -Toolchain mingw -Check`
builds with LTO and `-Werror=lto-type-mismatch`; run it after changing
declarations.

**Traps** (`nttrap.c`): a vectored exception handler moves a fault on
Scheme's thread to a trampoline that runs the recovery `uxtrap.c` has on
Unix (nttrap.c has its own copy).  MinGW
needs `__USE_MINGW_SETJMP_NON_SEH` (config.h) so `longjmp` does not
unwind through SEH.  MSVC's `longjmp` unwinds when the buffer names a
frame, so config.h zeroes `Frame` after `setjmp`; and nttrap.c passes the
trampoline frame's address through a volatile, or MSVC deletes the
stores.  A trap Scheme cannot recover from ends the process normally
(console input belongs to the reader thread, so there is no question on
standard input).  `MITSCHEME_TRAP_DEBUG=1` reports traps and Win32
errors.  The C stack is Windows' default 1 MB (Linux gives 8 MB), so C
must not recurse down a list: `hash_object` (utils.c), behind `equal-hash`
and scmutils' printing of every result, now loops along the cdrs, with
the same values; a list of 50000 elements used to end the process.

**Console** (`ntconsole.c`): a console program with `main`.  A thread
reads standard input into a queue.  A console is put in VT mode with a
small line discipline for cooked mode; pipes and files pass through.
Each standard channel is typed by its handle (`GetFileType`): terminal
only for a real console, so the REPL can tell a pipe or a file.

**Interrupts from other threads** (timer, console reader, Ctrl-C) suspend
Scheme's thread while they change the interrupt registers
(`OS_grab_interrupt_registers`, nttop.c).  Compiled code changes the
interrupt mask and MemTop without a lock, which is safe on Unix because
signal handlers run on the same thread.  Without the suspension a stale
MemTop sends compiled code into the interrupt path with nothing pending
("Illegal interrupt").  Scheme's timers are deadlines on `GetTickCount64`,
checked by the 50 ms polling interrupt (ntsig.c).  Scheme's thread makes
its message queue (`PeekMessage`) at startup.  Ctrl-C and Ctrl-Break
abort to the top level, as ^G does; a second Ctrl-Break before Scheme
answers the first restores the console and ends the process.

**Graphics** (`ntgraph.c`, `runtime/ntgraph.scm`, device type `win32`):
Scheme draws into an off-screen bitmap per window; a microcode thread
owns the windows and repaints them from the bitmap, so pictures survive
covering and resizing while Scheme computes.  The windows have taskbar
buttons; a click on the frame activates one, a click on the picture
leaves the focus in the console.  Button presses on the picture are
queued per window (in picture pixels, X's numbering: 0 left, 1 middle or
Ctrl+left, 2 right) for the `read-button` operation, which scmutils
reaches as `x-graphics/read-button` (defined in
`windows/scmutils/windows.scm`).  Pictures are saved by WIC
(`save-image`, the format from the extension) and copied to the
clipboard as a DIB (`copy-image`); the window menu has both, run on the
window thread (which initializes COM for them).

**(clear)** scrolls the lines in use into the terminal's
scrollback before clearing (`OS_tty_command_clear`), and the line editor
prints nothing for it and puts the next prompt on the top line.

**Floating point**: the microcode's own C99 environment
(`cmpintmd/x86-fenv.c`), not the C library's (config.h claims no
`fenv.h`): MinGW-w64's `fesetenv` ignores MXCSR, and Microsoft's `fenv_t`
has its own format.  A trap on Scheme's thread is Scheme's even inside a
DLL; the handler clears the flags in both copies of MXCSR and any pending
x87 exception.  MinGW's libm raises no flags for its special cases
(`log 0`, `exp` overflow, `sin` of infinity), and its `fma` is inexact
(that build uses `fma.c`).  So MSVC is the better toolchain.

**MSVC**: `cmpauxmd-x86-64.asm` is translated from the GNU `.s` file by
`tools/gas-to-masm.py`.  The C runtime is linked statically (/MT), so
the package needs no DLLs.  `/CETCOMPAT:NO`: compiled Scheme code returns
to addresses it pushed itself, which a CET shadow stack would stop.

**File names**: the manifest sets the process code page to UTF-8, so the
microcode reads and writes file names as UTF-8 (Windows 10 1903 or
later).  Upstream 12.1 hands file names, command lines and environment
variables to the microcode as byte strings (commit 3d2691bf6, for Unix,
where names need not be UTF-8).  This branch reverts that commit: on
Windows, where names are UTF-16 underneath, `string-for-primitive` codes
them as UTF-8 and `string-from-primitive` decodes them (`string.scm`);
on other systems both are the identity, as upstream.  So typed names
like `"José"` work.  Pathname case folding stays ASCII-only: Windows
compares names by its own table, which Unicode case mapping does not
follow.  The build scripts write paths for the Unix band as UTF-8 byte
escapes and for this build's bands as code points
(`ConvertTo-SchemeString`).

**Subprocesses** (`ntprm.scm`, `ntproc.c`): they start with
`CREATE_NO_WINDOW`, and a channel of type "none" gives the child no
handle.  `process-interrupt` is unimplemented (a console control event
reaches only processes on Scheme's own console).  A command line is quoted by the rules of
`CommandLineToArgvW`, which C programs use to split it again.  Shell
commands go to `%COMSPEC%` (cmd.exe; not `SHELL`, which Git Bash sets)
as `cmd /d /s /c` followed by the command as written: with `/s`, cmd
drops only the outer quotes.  Program types come from `PATHEXT`.

**Line editor** (`windows/repl/line-edit.scm`): it takes over the console
port when input and output are both terminals, `TERM` is not `dumb`, and
neither `--emacs`, `--batch-mode` nor `MITSCHEME_PLAIN_REPL` says
otherwise; it decides again each time a band starts, since bands are
saved with it on.  `MITSCHEME_REPL_TRACE=file` logs its prompts and
keys.  It is compiled (`usual-integrations`), since its search for the
names near an unbound one runs over the whole band (9,000 names in
mechanics): about 60 ms compiled, seconds interpreted; `install.scm`
loads the source if there is no compiled file.  `(math-display #t)` sets
`scmutils/math-display?` in scmutils' REPL printer (our copy of
`kernel/custom-repl.scm`), which then shows simplified values by
show-expression's 2-D printer when they fit the terminal.

## Testing

The tools are PowerShell scripts; from cmd, or where the execution policy
refuses scripts, run them as `powershell -ExecutionPolicy Bypass -File
windows\tools\<script>.ps1 ...`, as `build.cmd` does.

- `tools\run-tests.ps1 [-Toolchain msvc|mingw] [-Test runtime/test-string]`
  runs upstream's tests with a built microcode and `build\lib` (about a
  minute; log in `build\logs`).  Expected (MSVC): 94 of 96 test files
  pass; `test-process` and `test-syncproc` run `/bin/sh` or `cat`, or
  wait for Unix signals.  MinGW also fails `test-flonum-except` and
  `test-floenv` (its libm, above).
- `tools\build-microcode.ps1 -Toolchain mingw -Check`: the LTO type check above.
- `tools\check-masm.ps1`: shows that the `.asm` and `.s` files are the same
  code (both assembled and linked by GNU ld, disassembly compared).  Run it
  after regenerating them.
- `tools/check-lp64.sh`, on x86-64 Linux or WSL: builds the release's
  microcode and this branch's side by side and runs the tests with both,
  to show the shared changes are neutral on LP64.  Expected: the same
  compiler warnings, and all 96 test files pass with both.
- `tools/ptytest.c` drives `mit-scheme.exe` in a pseudoconsole, as a
  terminal would, optionally on a private desktop (`-d name`) so that no
  window appears on yours, captures graphics windows to BMP files, and
  clicks in them (`click X Y BUTTON`).  How to build and use it is in
  its first comment.

The REPL keeps its history and settings in `%APPDATA%\MIT-Scheme`; tests
should set `MITSCHEME_REPL_HISTORY` and `MITSCHEME_REPL_SETTINGS` to
scratch files.  `MITSCHEME_PLAIN_REPL=1` turns the line editor off.

## Updating and releasing

- **New upstream release**: rebase `windows` onto the new tag (most
  conflicts will be the LLP64 changes in the shared microcode).  Update
  `$MitVersion` and the two downloads (URL and SHA-256) in `common.ps1`,
  and `$originals` in `make-mechanics.ps1` if scmutils changed.  The
  version is also written in `windows/microcode/config.h`,
  `mit-scheme.rc` and `mit-scheme.manifest`, `windows/dist/README.txt`
  (with scmutils' date), `rel=` in `check-lp64.sh`, and `README.md`.
  Then build with both toolchains, run the tests, `-Check`, and
  `check-lp64.sh`.
- **Changed `cmpauxmd/x86-64.m4`**: run `windows/microcode/gen-cmpauxmd.sh`
  (any m4), then `tools/gas-to-masm.py` for the `.asm`, then
  `check-masm.ps1`.
- **Before publishing**: set `$SourceUrl` in `common.ps1` (the package's
  README names it as the source; the build warns while it is empty),
  link the releases page from `README.md` ("Download the zip"), and
  build from a clean checkout so the README's commit is not `-dirty`.

## Known gaps

- No FFI (`ffi/test-ffi` is skipped).
- The microcode uses the A (code page) Win32 functions, so a file name
  over 260 bytes of UTF-8 needs Windows' LongPathsEnabled setting.
- Subprocesses run through `cmd.exe`; Unix commands are not there.
- MSVC gives about 200 warnings, nearly all upstream's integer
  conversions (C4244, C4267, C4018) and deprecations.
