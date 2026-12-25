MIT/GNU Scheme 12.1 and scmutils for Windows
============================================

This is MIT/GNU Scheme, with scmutils, the Scheme mathematics library
that "Structure and Interpretation of Classical Mechanics" (Sussman and
Wisdom) uses, built for 64-bit Windows 11, or 10 from version 1903.  It
needs nothing else: no Cygwin, no X server, no installation.  Unpack it
anywhere and run one of the two programs:

  mechanics.exe    Scheme with scmutils loaded: the system of the book.
  mit-scheme.exe   plain MIT/GNU Scheme.

Both run in a console window (double-click them, or start them from
Windows Terminal, cmd or PowerShell).  Leave with (exit).  (help) lists
ways to look around: (pp x), (pa f), (apropos "name") and, in
mechanics.exe, (source 'name).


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

  (source 'Lagrange-equations)    ; how scmutils defines it

show-expression draws with Greek letters, raised and lowered digits and
letters, dots over letters and drawn fraction bars (1/2 is one character
where nothing beside it is tall): name things 'phi, 'Omega, 'x_1,
'xdot_r, 'thetadot, 'thetadotdot, 'xprime.  A subscript with no lowered
letters (as y) goes a line below, with the exponent in its column.  An
up is in round brackets and a down in square ones.  Written to a file or
a pipe it is plain ASCII, unless (set! scmutils/unicode-display? #t).

(source 'name) shows how a name is defined, as written, with the file
and line: in scmutils, in Scheme's runtime, or in a file you loaded.

Graphics windows draw smoothly (anti-aliased), at the resolution of the
sharpest monitor, so pictures are sharp at any display scale and are
saved at it.  They keep their pictures when covered or resized, and do
not take the keyboard from the console.  Closing one hides it; the next
(graphics-clear win) shows it again.

The mouse works as with X: in (explore-map win map) of chapter 3, the
left button starts a trajectory, the middle one (or Ctrl and the left)
continues it, and the right one shows the coordinates.  A window's menu
(right-click its title bar) has "Copy picture" and "Save picture as";
from Scheme:

  (graphics-operation win 'save-image "orbit.png")  ; or .jpg .bmp .gif .tif
  (graphics-operation win 'copy-image)              ; to the clipboard (PNG)


Typing at the REPL
------------------

In a console, the REPL has a line editor:

  Enter            runs the input when it is a complete expression;
                   otherwise starts a new, indented line
  Ctrl-Enter       always a new line (also Alt-Enter)
  Up, Down         move between lines, and through earlier inputs
  Tab              completes a name, or a file name inside a string;
                   Shift-Tab shows the parameters of the call it is in,
                   a procedure's or a special form's
  Ctrl-R           searches earlier inputs
  Ctrl-C, Ctrl-G   stop what is running, back to the top level
                   (Ctrl-U: up one level)
  Ctrl-D           on an empty line, exits

With the cursor on a parenthesis, it and its match are shown in reverse
video; just after a closing one, its opening one.

Several expressions entered at once run in turn and print only the
last one's value, as in a body; an error stops the rest.
Input, values and errors are coloured.  In the input a name shows what it
is, where it is defined and where it is used: special forms and macros are
blue, procedures bold, quoted names cyan, variables and names that are not
defined plain (so a procedure that stays plain is missing or misspelt).
This follows your definitions, lets and macros as you type: in
(define (twice f) (f (f 1))) f is bold, since it is called.
Scheme's own words (the banner, ";Value:", ";No return value.",
";Loading ... done", the goodbye) are grey (NO_COLOR=1 turns colours off).
After an error the same prompt comes back, as in Python; for MIT
Scheme's own "2 error>" levels, with its debugger, put (error-levels #t)
in the settings file below.  A misspelt name gets a suggestion
(";Did you mean square?"), and an error in code loaded from a file the
line it happened at (";at lag.scm:3").

With error levels on, (debug) after an error starts the debugger at the
"3 debug>" prompt (grey: each key is a command).  u and d go up and down
the stack, l shows the expression, c the bindings, h a summary of the
stack, e opens a REPL in the frame's environment (Ctrl-U comes back), ?
lists the rest and q quits.  Its expressions are coloured as input is, and
the <!> that marks the part being evaluated is in the debug-mark style.
For code loaded from a file it shows the file and line ("at lag.scm:6"),
and (source-location procedure) gives (file line column), from 0.
In mechanics it shows ups, downs, literal numbers and functions as the
REPL writes them, (up t (up r phi) ...), but not simplified.

Earlier inputs are kept in %APPDATA%\MIT-Scheme\repl-history.  Colours
and the like can be set in %APPDATA%\MIT-Scheme\repl-settings.scm,
which is read again whenever it changes; for example:

  (colors #f)
  (error-levels #t)
  (float-digits 6)     ; values like 3.14159 instead of 3.141592653589793
  (math-display #t)    ; in mechanics, values laid out as mathematics
  (unicode-math #f)    ; mathematics in ASCII: phi, not the Greek letter
  (style 'procedure '(bright-cyan)) ; procedures' names, instead of bold
  (style 'string '("#ff8800")) ; any colour, in hexadecimal
  (style 'note '(cyan)) ; Scheme's own words in cyan ('() for plain)
  (scrollback #f)      ; new styles leave the lines above the screen alone

The same can be tried at the prompt, for the session, with line-editor
and the setting's name; (line-editor 'styles) shows every style in its
colours:

  (line-editor 'style 'procedure '(bright-cyan))
  (line-editor 'unicode-math #f)

The whole session is shown again in the new styles, so a file of such
lines is a colour scheme, for (load "my-colours.scm") at any time.  Once
some of the session has scrolled off the top, or the window has been
resized, that means erasing what the terminal has and writing it again: of
what was there before Scheme started, only the last screenful is kept.  (scrollback #f) never erases:
only what is still on the screen changes.

A style's words are colours and bold, dim, italic, underline and reverse.
A colour is one of the terminal's own (black red green yellow blue magenta
cyan white, also as bright-red, on-red, on-bright-red) or any at all, as
"#ff8800" or "#f80", or "on-#ff8800" behind the text.  A terminal with
fewer colours gets the nearest it has; if Scheme misjudges the terminal,
(color-depth 24), 8 (256 colours) or 4 (sixteen) says what it takes.

(line-editor #f) turns the editor off for the session, and setting the
environment variable MITSCHEME_PLAIN_REPL=1 leaves it off altogether.
Nothing is edited when input or output is not a console (a pipe, a
file, or Emacs).


Editors
-------

Emacs with SLIME: (start-swank) at the REPL listens on port 4005 of this
computer only (127.0.0.1), for M-x slime-connect.  Swank reports the
version of the SLIME it finds in Emacs's packages (.emacs.d\elpa), so
SLIME does not ask whether to go on; if it does, answer y, or set
slime-protocol-version to 'ignore.  These work, with scmutils in
mechanics: the REPL, and (read-line) in it; C-x C-e, C-c C-c and C-c C-k
in a buffer; completion and parameter hints; C-c C-c at the REPL, to
interrupt; M-., to your files and to the sources of Scheme and scmutils
(read-only copies under %LOCALAPPDATA%\MIT-Scheme\sources); C-c C-w c
and C-c C-w r, who calls and who refers to a name; the debugger
(backtrace, a frame's variables and source, evaluation in a frame, r and
R to restart a frame or return from it, and restarts, with use-value
asking for its value); and the inspector.

M-x run-scheme with xscheme.el (which starts mit-scheme -emacs), Geiser
(geiser-mit), cmuscheme, and Neovim's Conjure (its Scheme client) work
too, and vim-slime sends to Scheme in a terminal pane.  Where Scheme's
output is not a console (a pipe, as for Conjure, Geiser and cmuscheme),
mechanics writes a value as mit-scheme does, ";Value: (* 2 x)",
simplified; where its input is a pipe, C-c on a line of its own
interrupts either program, as C-c does in a console.

For Geiser, set geiser-mit-binary to "mechanics"; completion, parameter
hints and values then know scmutils' names and yours, and show values
as the REPL does.

For Conjure, with the folder of mechanics.exe in PATH, init.lua has

  vim.g["conjure#client#scheme#stdio#command"] = "mechanics"

and, until Conjure does these itself, the lines below.  The first
evaluation then waits for Scheme to start; a prompt ends a reply
however the output is split as it is read, which on a busy computer can
be anywhere; what comes between evaluations is shown a line as soon as
it cannot be the value, and not in pieces; each of several forms gets
its value; a file loads, backslashes and all (<localleader>ef);
and <localleader>ei interrupts Scheme (back to the top level, ";Quit!")
with C-c on a line, as Conjure's SIGINT would end Scheme on Windows.

  package.preload["conjure.remote.stdio"] = function(name)
    package.preload[name], package.loaded[name] = nil, nil
    local stdio = require(name)
    local start = stdio.start
    local prompt = "\n%d+ [%]e][=r]r?o?r?> "
    -- The replies in TEXT, each ended by a prompt, and what follows the last.
    local function replies(text)
      local found, from = {}, 2
      text = "\n" .. text
      while true do
        local a, b = text:find(prompt, from - 1)
        if not a then return found, text:sub(from) end
        table.insert(found, text:sub(from, a - 1))
        from = b + 1
      end
    end
    -- How Conjure shows a reply: its last line can be the value.
    local function lines_of(text, fresh)
      if fresh then text = text:gsub("^%s+", "") end
      text = text:gsub("%s+$", "")
      if text == "" then return {} end
      local lines = vim.split(text, "\n", {plain = true})
      for i, line in ipairs(lines) do
        lines[i] = i == #lines and line:match("^;Value: (.*)")
                   or "; (out) " .. line
      end
      return lines
    end
    stdio.start = function(opts)
      local cmd = type(opts.cmd) == "table" and opts.cmd[1] or opts.cmd or ""
      if not (cmd:find("mit%-scheme") or cmd:find("mechanics")) then
        return start(opts)
      end
      local repl, held, fresh, log = nil, "", true, require("conjure.log")
      local function next_eval()     -- as the transport does at a prompt it saw
        repl.current = table.remove(repl.queue, 1)
        if repl.current then repl["immediate-send"](repl.current.code) end
      end
      opts["await-initial-prompt?"] = true
      -- Between evaluations, a line goes out as soon as it cannot be the
      -- value or a prompt; the rest when the prompt has come.
      opts["on-stray-output"] = function(msg)
        local found
        found, held = replies(held .. (msg.out or msg.err or ""))
        for _, reply in ipairs(found) do
          log.append(lines_of(reply, fresh))
          fresh = true
        end
        if #found > 0 and held == "" and not msg["done?"] and repl.current
           and not repl.current.cb then
          next_eval()
        end
        local partial = held:match("[^\n]*$")
        local complete = held:sub(1, #held - #partial)
        local cut = #complete
        if not partial:find("%S")
           or partial:find("^%d+ ?[%]e]?[=r]?r?o?r?>?$") then
          local last = complete:match("()[^\n]*%S[^\n]*\n%s*$")
          cut = not last and 0
                or complete:find("^;Value: ", last) and last - 1
                or complete:find("\n", last)
        end
        local out = held:sub(1, cut)
        if fresh then out = out:gsub("^%s+", "") end
        if out ~= "" then
          local lines = vim.split(out:sub(1, -2), "\n", {plain = true})
          log.append(vim.tbl_map(function(l) return "; (out) " .. l end, lines))
          fresh = false
        end
        held = held:sub(cut + 1)
      end
      repl = start(opts)
      if not repl then return repl end
      -- An evaluation's reply ends at a prompt, wherever the reads split it.
      local send = repl.send
      repl.send = function(code, cb, o)
        if not (o and o["batch?"]) then return send(code, cb, o) end
        local msgs, text = {}, ""
        return send(code, function(msg)
          table.insert(msgs, msg)
          text = text .. (msg.out or msg.err or "")
          if msg["done?"] or text:find("[%]e][=r]r?o?r?> $") then
            cb(msgs)
            if not msg["done?"] then next_eval() end
          end
        end, {})
      end
      local client = package.loaded["conjure.client.scheme.stdio"]
      if client and not client.mit then
        client.mit = true
        client["format-msg"] = function(msg)
          local found, rest = replies(msg.out or "")
          table.insert(found, rest)
          local lines = {}
          for _, reply in ipairs(found) do
            vim.list_extend(lines, lines_of(reply, true))
          end
          return lines
        end
        client["eval-file"] = function(o)
          local path = o["file-path"]:gsub('[\\"]', "\\%0")
          local code = '(load "' .. path .. '")'
          client["eval-str"](vim.tbl_extend("force", o, {code = code}))
        end
      end
      if vim.fn.has("win32") == 1 then
        repl["send-signal"] = function() repl["immediate-send"]("\3\n") end
      end
      return repl
    end
    return stdio
  end

Emacs with SLY: with this in your init file (the paths are where you
unpacked the zip), M-x sly starts mechanics, and C-u M-x sly asks which
of the two.

  (defun sly-mit-scheme-init (port-file _coding-system)
    (format "(start-slynk %S)\n" port-file))
  (setq sly-lisp-implementations
        '((mechanics ("C:/sicm/mechanics.exe") :init sly-mit-scheme-init)
          (mit-scheme ("C:/sicm/mit-scheme.exe") :init sly-mit-scheme-init)))
  (add-hook 'scheme-mode-hook 'sly-editing-mode)

Or (start-slynk) at the REPL, then M-x sly-connect, to 127.0.0.1 and
the port it names (4005, or the next free one).  SLY's REPL (with
scmutils' simplified values in mechanics), C-x C-e, C-c C-c on a
definition, C-c C-l and C-c C-k, completion, the arglist as you type,
M-. (into the runtime's and scmutils' sources too), describe, apropos,
the debugger, the inspector, and C-c C-c in the REPL (C-c C-b in a
file) to interrupt work.  Stickers, the trace dialog, stepping and
who-calls are not supported, and SLY says so.

mechanics --lsp (or mit-scheme --lsp) is a language server, for Neovim
and other editors that speak LSP.  It reads the files and never runs
them; it shows reader errors, names that are not defined and calls with
the wrong number of arguments, and offers completion, hover, signature
help, go to definition (into scmutils' and the runtime's sources too),
symbols, references, rename and indentation.  What the other .scm files
of the project (or of the file's folder) define counts as defined, as
when chapter1.scm is loaded at the REPL before chapter2.scm.  In Neovim
0.11 or later, in init.lua (%LOCALAPPDATA%\nvim\init.lua):

  vim.lsp.config('mechanics', {
    cmd = { 'mechanics', '--lsp' },
    filetypes = { 'scheme' },
    root_markers = { '.git' },
  })
  vim.lsp.enable('mechanics')

The copies of scmutils' and the runtime's sources that go to definition
opens are read-only, in %LOCALAPPDATA%\MIT-Scheme\sources.


Your own files
--------------

  (pwd)                       where Scheme looks for files
  (cd "C:/Users/me/sicm")     change it ("\\" works too, doubled)
  (load "chapter1.scm")       load a file
  (cf "chapter1")             compile it to native code (chapter1.com)

Files may be saved as UTF-8, with or without a byte-order mark.

A file named scheme.ini in your home folder (C:\Users\<you>, or %HOME%
if that is set) is loaded when the REPL starts.


Scripts and the command line
----------------------------

  mit-scheme.exe file.scm a b    runs file.scm and exits; in the file,
                                 (command-line-arguments) is ("a" "b")
  mechanics.exe file.scm         the same, with scmutils

A script prints only what it writes, and exits with the code it gives
to (exit n), 0 at its end, or 14 after an error, an abort or running out
of memory, which it reports on the error output as one line,
"file.scm:12: message", with the line where it happened, inside a
procedure if a file defined it.  (To look into the error,
mechanics.exe --debug file.scm enters the REPL there instead.)  A first
line like "#!/usr/bin/env mit-scheme" is ignored.
The options for memory and the library come before the file:

  mechanics.exe --heap 200000 file.scm    more memory, in blocks of
                                          1024 words

The other options are for the REPL, without a file.  An option Scheme
does not know is an error (exit code 1), which names the nearest one, as
is a file to run that is not there.

  mit-scheme.exe --help          the options
  mit-scheme.exe --version       the version
  mechanics.exe --load file.scm  load a file, then the REPL
  mit-scheme.exe --eval "(display 42)"
  mit-scheme.exe --quiet < in    no banner, prompts or values: for input
                                 from a pipe or a file; an error, an abort
                                 or running out of memory ends it, with
                                 one line (exit code 14)

Scheme's library (its bands, debugging information, and scmutils'
sources) is built into mit-scheme.exe; mechanics.exe uses the one in
mit-scheme.exe beside it, so keep the two together; a symbolic link
to either, in any folder, runs it.  A library in a folder can be given
with --library.


Licence and sources
-------------------

MIT/GNU Scheme is Copyright (C) Massachusetts Institute of Technology,
and scmutils Copyright (C) MIT; both are free software under the GNU
General Public License, version 2 or later: see COPYING.txt and
COPYING-scmutils.txt.  This is an unofficial port, not a release of
MIT or of the GNU Project.  Its source, which is MIT/GNU Scheme 12.1 with
the changes for Windows, scmutils, and the build:

  @SOURCE@

It also uses MIT's release, downloaded by the build:

  MIT/GNU Scheme 12.1 for x86-64:
      https://www.gnu.org/software/mit-scheme/

and scmutils 20230902, as MIT released it:
      https://groups.csail.mit.edu/mac/users/gjs/6946/mechanics-system-installation/native-code/

The book itself is published by The MIT Press.
