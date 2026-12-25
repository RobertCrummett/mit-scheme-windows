# MIT/GNU Scheme for Windows

Build and test (Visual Studio: `build.cmd` finds it; or a developer prompt):

    .\build.cmd [msvc|mingw]          everything, into build\<toolchain>
    .\build.cmd msvc smoke            both programs on tests\smoke, every error message, then repl (30 s)
    .\build.cmd msvc repl             the line editor, typed at in a pseudoconsole (tests\repl, 20 s)
    .\build.cmd msvc editors          what SLIME (SWANK), SLY (slynk), xscheme.el, Conjure, Geiser and LSP clients get (tests\editors, Python 3, 1 min)
    .\build.cmd msvc check            MIT's tests (1 min), then repl and editors; TEST=runtime/test-string for one
    .\build.cmd msvc bench            timings (seconds; its plot on a private desktop)
    .\build.cmd msvc package          the zip

Expected `check`: MSVC 94 of 96 files, MinGW 92 (see EXPECTED_FAILURES in
CMakeLists.txt). Logs of every Scheme step: build\<toolchain>\logs.

Layout: `src/microcode/` (C), `src/runtime/` (Scheme runtime),
`src/repl/` (line editor: `line-edit.scm`; `names.scm` finds what each
name is, `styles.scm` how a style looks, `screen.scm` records the session
and repaints it; the editors' servers, below), `src/scmutils/`
(vendored; ours are `windows.scm` and the changes to
`kernel/custom-repl.scm` and `display/exdisplay.scm`; `kernel/ghelper.scm`
and `solve/solve.scm` are copies of `ghelper-pro.scm` and `nnsolve.scm`,
links in MIT's tree that its tarballs lack),
`src/bands/` (the Scheme steps that make the bands), `cmake/` (the
build's CMake scripts), `tests/`, `tools/`. Output:
`build\<tc>\bin\mit-scheme.exe` and `mechanics.exe`; `build\<tc>\lib`
is the library that is built into the exe.

Things that are not obvious:

- **Editors.** src/repl/ide.scm is what the editors' servers and the
  REPL share: definitions (M-., go to definition, `(source 'name)`),
  arglists (Shift-Tab, SLIME's and SLY's hints, signature help),
  documentation and completions (Tab); ide-system.scm is this system's
  part (the cache of the library's sources, file names in their own
  case). src/runtime/swank.scm is MIT's SWANK server for SLIME,
  made to answer what SLIME 2.32 sends (lengths in UTF-8 bytes, replies
  Emacs can read, a :return for every request); tests/editors/editors.py
  is a SLIME stand-in. swank reports the
  :sigio style, so that SLIME interrupts with a message, which swank
  looks for every 0.2 s while Scheme computes (not SIGINT, which Emacs
  on Windows delivers by typing Ctrl-C into Scheme's console window). The line editor stays off on pipes, with --emacs,
  TERM=dumb or emacs, and INSIDE_EMACS=...,comint (src/repl/line-edit.scm).
  --lsp is the language server, src/repl/lsp.scm (JSON-RPC, documents,
  requests) with src/repl/ide-check.scm (its own reader and a static
  check: no code of the file runs); tests/editors/lsp.py is an LSP client.
  Where the console's output is not a terminal, mechanics writes values
  as MIT does (";Value: x", simplified), which Conjure and xscheme.el
  look for, and gives Geiser's Scheme side its eval, (user) and arglists
  once it is loaded (scmutils/kernel/custom-repl.scm). C-c on a line of
  its own from a pipe is an interrupt, as at the console (ntconsole.c):
  Conjure's SIGINT would end the process. conjure.py and geiser.py talk
  as Conjure and geiser-mit do.
  src/repl/slynk.scm is SLY's server, loaded by install.scm into an
  environment extending swank.scm's package (it uses its packets,
  debugger state and inspector), with its own loop: one thread, and a
  200 ms timer while code runs, for output and C-c C-c;
  tests/editors/sly.py is a SLY stand-in.
  tests/editors/common.py is what the editors' tests share: the checks'
  count, Scheme's environment (its folders in the test's own), a Scheme
  serving on a port it writes in a file, Emacs's reader and its SWANK
  and slynk connections, and the processes a test starts, which end
  with it.
- **Shared with the macOS port**, byte for byte: src/repl/ide.scm,
  ide-check.scm, slynk.scm and names.scm, and tests/editors/common.py,
  editors.py, lsp.py, conjure.py, geiser.py and geiser-mit; and, but for
  their last sections, src/repl/lsp.scm (paths), src/runtime/swank.scm
  (Emacs's home) and tests/editors/sly.py (Ctrl-C). What differs
  between the systems is in those sections and ide-system.scm. Keep
  them so: a change to one goes into both ports.

- **Bootstrap.** MIT's x86-64 release (stage 0, downloaded and
  hash-checked) supplies the compiled compiler, sf, cref, etc. Its Unix
  band, run by this microcode with MITSCHEME_UNIX_BAND=1, compiles our
  changed runtime files and the `*-w32.pkd` package descriptions
  (cmake/make-library.cmake, src/bands/make-library.scm). That band takes Unix paths (drive dropped) and
  treats strings as bytes, so non-ASCII must reach it as UTF-8 bytes.
- **Strings at primitives.** On Windows the runtime passes file names,
  command lines and environment strings to the microcode as UTF-8
  (`string-for-primitive`/`string-from-primitive` in string.scm); the
  manifest sets the process code page to UTF-8 so the A functions take
  them. Upstream 12.1 passes raw bytes (Latin-1 code points) instead.
- **Scheme steps** are .scm files typed into a REPL on stdin
  (cmake/run-scheme.cmake). `disk-save` must run at top level, not inside
  `load`, or the saved band resumes inside the load.
- **A rebuild makes what a clean build makes.** MIT's sf and cf compare
  only a file's own dates, so each Scheme step deletes its outputs
  first (lib, lib\scmutils, repl), and the library depends on the
  microcode program. A change to the microcode therefore remakes the
  bands (about 50 s). Keep it so.
- **Names from the microcode** are UTF-8 bytes: decode them with
  `string-from-primitive` (the library path once was not, and nothing
  worked from a folder named `é`). Test in such a folder.
- **File names keep their case**: a pathname has the case it was typed
  in, the working folder the case Windows lists it in (ntenv.c), and a
  drive is a capital. Names compare as Windows compares them, without
  regard to case by its own table, as `pathname=?` (and so `equal?` on
  pathnames) does. Compare name strings with `file-name=?` and fold
  them with `file-name-key` (pathname.scm; dos-pathname.scm, and
  NT-FILE-NAME-UPCASE in prntfs.c for non-ASCII), not with `string=?`
  or `string-ci=?`. Messages write a name with `write-file-name`, in
  quotes with single backslashes.
- **Built-in library** (src/microcode/ntembed.c): resource LIBRARY lists the
  files, resource k is the k-th; a path through the exe
  (`...\mit-scheme.exe\runtime\list.bci`) names one. NT_get_file_info,
  fasload and OS_open_input_file understand such paths. fasload reads a
  band from the program's file, at the place its section headers give
  (from memory if the program cannot read its own file), never past the
  band's end (open_fasl_input_file in fasl.c).
- **cmpauxmd** (C <-> compiled code): src/microcode/cmpauxmd/x86-64.m4 with
  WIN64_ABI (rcx, rdx, r8, r9; 32-byte shadow space; rsi, rdi and
  xmm6-15 callee-saved). The committed src/microcode/cmpauxmd.s is
  generated by tools/gen-cmpauxmd.sh, cmpauxmd.asm for MSVC by
  tools/gas-to-masm.py;
  tools/check-masm.ps1 proves them the same code. Never edit them by hand.
  Each names the .m4 by its SHA-256, and the build stops if the .m4
  differs.
- **Build mistakes** (the wrong prompt, generator, compiler or folder)
  stop the build at once with one line saying what to do: build.cmd
  checks its tools, cmake/preflight.cmake checks before project(), and
  CMakeLists.txt checks the compiler after it. Keep new ones so.
- **Traps** go through a vectored exception handler (nttrap.c) that
  moves a fault on Scheme's thread to a trampoline running the recovery
  uxtrap.c has on Unix. MSVC links /CETCOMPAT:NO: compiled code returns
  to addresses it pushes itself.
- **Other threads** (timer, console reader, Ctrl-C) suspend Scheme's
  thread while they change its interrupt registers
  (OS_grab_interrupt_registers in nttop.c).
- **Timers and idle** (ntsig.c, ntio.c): the polling thread interrupts
  Scheme every 50 ms only while it runs, and wakes at the nearest
  timer's deadline (a high-resolution waitable timer), so a sleep lasts
  as long as asked (smoke checks 10 ms), and an idle Scheme, at a
  prompt or in a sleep, takes almost no processor time. Add no
  periodic wakeups.
- **The heap's address**: NT_allocate_heap (nttop.c) asks for
  0x400000000000, where the build saves the bands, so they load without
  relocation; if that is taken it takes any address and the band is
  relocated (tests\repl\heap-elsewhere.txt takes it first).
- **LLP64**: `long` is 32 bits. Objects are `intptr_t`/`uintptr_t`; a
  `long *` against a `uintptr_t *` across files is a real bug the
  compiler cannot see; a MinGW build with `-flto -Werror=lto-type-mismatch`
  finds them.
- **The C stack is 1 MB**: C must not recurse down a list.
- **Colours of names** (src/repl/names.scm) come from an analysis of the
  text at every key: it must never fail, take long, or run the user's code
  (only syntax-rules macros and the system's are expanded). It reaches into
  the syntaxer's packages. mechanics-band.scm has it learn from scmutils'
  sources which procedures return procedures (a few seconds of the build).
  tests\smoke\names.scm holds the cases, marked `{p:car}`.
- **Drawing the input** (`render!` in line-edit.scm): a key is drawn at
  once in the styles of the text last analysed, moved over the edit; the
  text is analysed after, unless another key has come, and drawn again
  if that changed its styles. Only rows that changed are written: ConPTY
  shows a write of more than 4 kB in two frames 16 ms apart, and a
  122-line input took 31 ms a key. An input taller than the window is
  shown as a full-screen editor shows a file, on the alternate screen:
  the rows shown follow the cursor, moved by line feeds at the window's
  bottom or by lines inserted at its top, and none goes into the
  scrollback until the input is left, when all of it is written once on
  the main screen (tests\repl\tall.txt). Windows' ConPTY, and the one
  WezTerm ships, send a line feed at the bottom on as one, but any other
  scroll (lines inserted or deleted, a reverse index, scroll margins) as
  every row of the window; Windows Terminal's (1.25) sends on what the
  program wrote (tall-bottom.txt). A terminal made smaller puts the main
  screen's rows above the cursor in its scrollback, but the alternate
  screen has none (resize.txt). Show the cursor before `ESC[?1049h`:
  OpenConsole (WezTerm's, Windows Terminal's) sends a hidden cursor's
  position late, and the terminal would save the wrong one.
- **Repainting** (src/repl/screen.scm): console output is recorded with the
  names of its styles, never their escape sequences, so write in a style
  with `with-style`, and what is not text (cursor moves) with
  `write-unrecorded`. When styles change and all of the session is on the
  screen, that is read back (`tty-read-screen`) and only rows that show a
  recorded row's exact text are written again; else the terminal's screen
  and scrollback are erased and the record replayed. Neither may lose or
  change a character, so everything that reaches the console must be
  recorded.
- **Source positions** (syntax.scm, "Source positions"): load reads each
  form with read-with-positions (reader.scm: where each list starts) and
  syntaxes it inside with-source-positions. Each piece of scode gets the
  position of the list it came from (a list a macro or classifier makes,
  its origin's), carried through the renaming pass, which makes all the
  scode again; they are kept in weak lists per file, since a table keyed
  by address is hashed again after every GC. source-location (dbgutl.scm)
  looks them up for procedures, scode and frames, and the debugger shows
  ` at file.scm:12`. After an error's report, rep.scm's make-repl-message
  writes `;at file.scm:3`: condition-source-line, the innermost of the
  first 100 interpreted subproblems with a location (its reductions too,
  so an error in a primitive names the line that called it). Code typed
  at the REPL has none, nor .bin and .com files (sf and the compiler are
  MIT's, compiled).
- **Styles from the runtime**: the runtime's own words go through
  `with-note-style`, and the debugger's text through `write-styled` and
  `call-with-styled-output` (usrint.scm), which a port without the
  editor's operations turns into plain writes, so the output is then
  exactly upstream's.
- **Unicode mathematics** (display/exdisplay.scm) is drawn on a console;
  files and pipes get upstream's ASCII. That file is compiled with the
  reader folding case, so names with capitals are written as strings.
  It uses only characters the fonts have, but lowers h k l m n p s t
  where WT_SESSION, WEZTERM_PANE or TERM_PROGRAM says the terminal falls
  back to other fonts (conhost does not): the tests clear them.
- **Messages.** A mistake on the command line or at startup is one line
  on stderr, `mit-scheme: what is wrong`, with a non-zero exit and no
  banner or goodbye: the microcode's are in option.c, the runtime's in
  command-line.scm, which checks the options before the banner (printed
  by identify-world in savres.scm; the C code prints none). A script's
  error is `file:line: message`, and so is an error with --quiet and
  piped input: the line of the innermost code with a source position
  (condition-source-position, in any file loaded), else of the form being
  loaded (load.scm notes each form's line). Scheme shows no message
  boxes. `smoke` checks each message: change the two together.

Running things without disturbing the machine's user:

- Low priority: `start /b /low /wait cmd /c .\build.cmd ...` from cmd (`/b`:
  no new console window); in PowerShell
  `(Get-Process -Id $PID).PriorityClass = 'Idle'` before the build (child
  processes inherit it); in a POSIX shell `nice`.
- No windows: plots open real windows. Run anything that draws on a
  desktop of its own: `build\<tc>\ptytest.exe -d NAME SCRIPT PROGRAM ARGS`
  (target `ptytest`; its first comment explains SCRIPT: `capture` saves
  a window's picture, and `dpi N` tells the window it is on a monitor
  of N dpi). `smoke` and `check` open no windows on the desktop: with
  MITSCHEME_GRAPHICS_HIDDEN set, graphics keeps the pictures but makes
  no windows, and tests\smoke\graphics.scm checks their pixels; the
  REPL tests that need a window, as tests\repl\dpi.txt, make it on
  ptytest's desktop.
- REPL tests: each tests\repl\*.txt is a ptytest script whose comments
  say what the screen must show (cmake/repl.cmake explains them; `-s`
  makes ptytest write the screen, colours as `{90}`; `#trace=` checks
  the editor's trace instead, `#pty=` what ConPTY sent back, which
  `ptytest -l` logs; `-p` runs another ConPTY, such as WezTerm's
  conpty.dll beside its OpenConsole.exe or a copy of Windows Terminal's).
  Before each key, wait for what the one before shows (`wait TEXT`, or
  `line TEXT` for the cursor's line, `line \n\n` for an empty one; both
  read the screen, not ConPTY's output, which may skip a space), never
  a fixed time: Ctrl-J typed alone is a new line, in a burst it is
  Enter, and ^G and ^U are taken at once. ConPTY may send a space in any
  colour, so allow `({} | )` where colours meet. Claude Code's shells set
  NO_COLOR=1: repl.cmake clears it.
- Scratch state: the REPL keeps history and settings in
  `%APPDATA%\MIT-Scheme`; point MITSCHEME_REPL_HISTORY,
  MITSCHEME_REPL_SETTINGS and APPDATA at scratch files in tests.
  MITSCHEME_PLAIN_REPL=1 turns the line editor off.
