# MIT/GNU Scheme and scmutils for Windows

An unofficial native port of [MIT/GNU Scheme](https://www.gnu.org/software/mit-scheme/)
12.1 to 64-bit Windows 11 (or 10, from version 1903), with **scmutils**, the
mathematics library used by *Structure and Interpretation of Classical
Mechanics* (Sussman and Wisdom). No Cygwin, no X server, no installation:
`mit-scheme.exe` carries everything it needs.

- `mechanics.exe` starts Scheme with scmutils, `mit-scheme.exe` plain Scheme;
  both have a REPL with a line editor (multi-line input, history, completion,
  colours).
- `mit-scheme file.scm arg ...` runs a script and exits with its status
  (`mechanics file.scm` with scmutils); `(command-line-arguments)` gives the
  arguments, and a `#!` first line is ignored.  An error, an abort or running
  out of memory exits 14, with one line, `file.scm:12: message`; a mistake in
  the command line exits 1; `--debug` before the file goes to the REPL.
- Native x86-64 compiled code, as on Linux; `cf` compiles your files.
- scmutils' graphics open ordinary windows, anti-aliased and sharp at any
  display scale, with the mouse, and `show-expression` prints the book's
  notation.
- Editors: SLIME (`(start-swank)`, then `M-x slime-connect`; `M-.` finds
  definitions in your files and in Scheme's and scmutils' sources),
  xscheme.el (`--emacs`), Geiser, cmuscheme and Neovim's Conjure;
  `mechanics --lsp` is a language server, for Neovim and other LSP editors
  (below).
- SLY: `M-x sly` starts either program, set up as in the zip's README; or
  `(start-slynk)` at the REPL, then `M-x sly-connect`.

SLIME does not ask whether to go on with a swank of another version when
it starts Scheme with the `:init` that `src/runtime/swank.scm` suggests, or
when one SLIME is installed in Emacs's packages (`.emacs.d\elpa`); a wrong
guess only brings the question back, and `(setq slime-protocol-version
'ignore)` in `.emacs` is the sure way.

The zip's [README](src/package-README.txt) has examples and details.

## Neovim (and other LSP editors)

`mechanics --lsp` (or `mit-scheme --lsp`, without scmutils) serves LSP on
stdin and stdout. It reads your files and never runs them: it reports
reader errors, names that are not defined, and calls with the wrong number
of arguments (`velocities takes 1 argument; 2 given`), and offers
completion, hover, signature help, go to definition (into scmutils' and
the runtime's sources too), symbols, references, rename and indentation.
What the other `.scm` files of the project define counts as defined, as
when chapter1.scm is loaded at the REPL before chapter2.scm. For Neovim 0.11
or later, in `init.lua`:

```lua
vim.lsp.config('mechanics', {
  cmd = { 'mechanics', '--lsp' },
  filetypes = { 'scheme' },
  root_markers = { '.git' },
})
vim.lsp.enable('mechanics')
```

Then `K` shows what a name is, `Ctrl-]` goes to its definition, `grr` lists
its references, `grn` renames it, `gq` indents, and `Ctrl-X Ctrl-O`
completes.

## Building

Visual Studio (Community or Build Tools, with *Desktop development with
C++*), or MinGW-w64 GCC with CMake and Ninja on `PATH` (Strawberry Perl has
all three). Then:

    .\build.cmd              (Visual Studio)
    .\build.cmd mingw        (MinGW-w64 GCC)

or, from a Visual Studio developer prompt, `cmake --preset msvc` and
`cmake --build --preset msvc`. The programs are in `build\msvc\bin`
(`build\mingw\bin`). The first build downloads MIT's x86-64 release of
Scheme 12.1 into `build\downloads` (its SHA-256 is checked; put the file
there to build offline) and takes a few minutes. Plain CMake works too,
with any generator and configuration: `cmake -B build` and
`cmake --build build` put the programs in `build\bin`.
To run them from another folder, put theirs in `PATH`, or make a
symbolic link to either (`New-Item -ItemType SymbolicLink`); a copy of
`mechanics.exe` needs `mit-scheme.exe` beside it.

    .\build.cmd msvc smoke      a quick test of both programs, their messages and the REPL
    .\build.cmd msvc editors    what SLIME, SLY, xscheme.el, the editors that use pipes and LSP clients get
    .\build.cmd msvc check      MIT Scheme's own tests (about a minute), then repl and editors
    .\build.cmd msvc bench      timings, in build\msvc\bench\bench.txt
    .\build.cmd msvc package    build\msvc\mit-scheme-12.1-windows-x86-64.zip

Both builds link statically: the programs need only Windows' own DLLs.
Visual C++ is the better compiler here: MinGW's math library does not
raise IEEE floating-point exceptions in some special cases (`log 0`,
overflow in `exp`), and two tests fail for that reason. MinGW's GCC also
cannot open files in a folder whose name has letters outside the ANSI
code page (θ or 中, say; é is fine): the build stops and says so. Nor
can Windows' tools build in a folder whose path is longer than 150
characters.

## What is where

    build.cmd        the build, for cmd or PowerShell
    CMakeLists.txt   the same with CMake: microcode, library, bands, programs
    cmake/           the build's steps, as CMake scripts
    src/microcode/   the C program (MIT's, with the Windows layer nt*.c)
    src/runtime/     MIT's runtime, with the Windows files restored
    src/repl/        the REPL's line editor and the editors' servers
    src/scmutils/    scmutils 20230902, with windows.scm and this port's
                     kernel/custom-repl.scm and display/exdisplay.scm
    src/bands/       the Scheme that makes the bands
    tests/           MIT's tests, smoke/, repl/, editors/ and bench/
    tools/           the assembler translation and a console test driver
    build\msvc\bin   the programs (build\mingw\bin with MinGW)

The compiler, sf and the other subsystems are taken compiled from MIT's
release, whose band also compiles this repository's runtime for Windows.

For Macs with Apple silicon, see [mit-scheme-macos](https://github.com/RobertCrummett/mit-scheme-macos).

## Licence

MIT/GNU Scheme is free software under the GNU General Public License,
version 2 or later ([COPYING](COPYING)), as is scmutils
([src/scmutils/COPYING](src/scmutils/COPYING)). This port is not affiliated with
MIT or the GNU Project.
