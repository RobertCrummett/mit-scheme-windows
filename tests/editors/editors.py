#!/usr/bin/env python3
"""What editors and their Lisp modes get from MIT Scheme, checked
without the editors:

- SWANK, for SLIME (M-x slime-connect, after (start-swank)): a client
  that sends what SLIME 2.32 sends and reads the replies as Emacs does
  (6 hex digits of UTF-8 byte length, then an s-expression of conses,
  symbols, numbers and strings only);
- --emacs, for xscheme.el (M-x run-scheme): its escape sequences;
- pipes, as cmuscheme, Geiser and Conjure use them: plain prompts and
  values, no escape sequences;
- on Unix, a pty as Emacs's comint makes one (no echo, TERM=dumb or
  emacs, INSIDE_EMACS=...,comint): no escape sequences.

   python3 editors.py WORK PROGRAM... [--ptytest PTYTEST]

Each PROGRAM is mit-scheme or mechanics (by its name).  On Windows,
--ptytest also types Ctrl-C into a pseudoconsole while a SLIME request
runs, as Emacs interrupts there.  Exit status 1 if a check fails.
"""

import os, re, signal, socket, subprocess, sys, threading, time

sys.stdout.reconfigure(errors='backslashreplace')
TIMEOUT = 20
failures = []
passed = 0

def check(name, ok, detail=''):
    global passed
    if ok:
        passed += 1
    else:
        failures.append(name)
        print('FAIL  %s: %s' % (name, ascii(detail)[:400]))
        sys.stdout.flush()

# ---- Emacs's reader, as slime-net-read and slime-net-check-object ----

class Sym(str):
    pass

class ReadError(Exception):
    pass

def parse(text):
    pos, n = 0, len(text)
    def skip():
        nonlocal pos
        while pos < n and text[pos] in ' \t\r\n\f':
            pos += 1
    def item():
        nonlocal pos
        skip()
        if pos >= n:
            raise ReadError('end of input')
        c = text[pos]
        if c == '(':
            pos += 1
            out = []
            while True:
                skip()
                if pos >= n:
                    raise ReadError('unterminated list')
                if text[pos] == ')':
                    pos += 1
                    return out
                if text[pos] == '.' and pos + 1 < n and text[pos + 1] in ' \t\r\n()':
                    pos += 1
                    out += [Sym('.'), item()]
                    skip()
                    if pos >= n or text[pos] != ')':
                        raise ReadError('bad dotted list')
                    pos += 1
                    return out
                out.append(item())
        if c == ')':
            raise ReadError('unexpected )')
        if c == '"':
            pos += 1
            s = []
            while True:
                if pos >= n:
                    raise ReadError('unterminated string')
                c = text[pos]
                pos += 1
                if c == '"':
                    return ''.join(s)
                if c == '\\':
                    c = text[pos]
                    pos += 1
                    s.append({'n': '\n', 't': '\t', '\n': ''}.get(c, c))
                else:
                    s.append(c)
        if c == "'":
            pos += 1
            return [Sym('quote'), item()]
        if c in '#[':
            raise ReadError('%r, which Emacs does not take, at %r' % (c, text[pos:pos + 30]))
        start = pos
        while pos < n and text[pos] not in ' \t\r\n()";':
            pos += 2 if text[pos] == '\\' else 1
        token = text[start:pos]
        if re.fullmatch(r'[-+]?\d+', token):
            return int(token)
        if re.fullmatch(r'[-+]?(\d+\.\d*|\.\d+|\d+)(e[-+]?\d+)?', token):
            return float(token)
        return [] if token == 'nil' else Sym(token)
    v = item()
    skip()
    if pos != n:
        raise ReadError('text after the message: %r' % text[pos:pos + 40])
    return v

def elisp(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'

def plist(lst):
    return dict(zip(lst[::2], lst[1::2])) if isinstance(lst, list) else {}

def head(msg):
    return msg[0] if isinstance(msg, list) and msg else None

# ---- A SLIME connection ----

class Swank:
    def __init__(self, port):
        self.sock = socket.create_connection(('127.0.0.1', port), timeout=TIMEOUT)
        self.buf = b''
        self.id = 0

    def send(self, text):
        data = (text + '\n').encode('utf-8')
        self.sock.sendall(b'%06x' % len(data) + data)

    def read(self, timeout=TIMEOUT):
        self.sock.settimeout(timeout)
        while len(self.buf) < 6 or len(self.buf) < 6 + int(self.buf[:6], 16):
            data = self.sock.recv(65536)
            if not data:
                raise EOFError('the connection closed')
            self.buf += data
        n = int(self.buf[:6], 16)
        text = self.buf[6:6 + n].decode('utf-8')
        self.buf = self.buf[6 + n:]
        return parse(text)

    def start(self, form, thread='t'):
        self.id += 1
        self.send('(:emacs-rex %s nil %s %d)' % (form, thread, self.id))
        return self.id

    def until(self, done, timeout=TIMEOUT):
        """Messages up to the first for which DONE is true."""
        events = []
        end = time.time() + timeout
        while True:
            msg = self.read(max(0.1, end - time.time()))
            events.append(msg)
            if done(msg):
                return events

    def rex(self, form, thread='t'):
        """(:emacs-rex ...): its reply, and the messages before it; or, if
        the request entered the debugger, None and the messages up to
        the :debug-activate."""
        rid = self.start(form, thread)
        seen = []
        def done(m):
            seen.append(m)
            return ((head(m) == ':return' and m[-1] == rid)
                    or (head(m) == ':debug-activate' and any(head(e) == ':debug' for e in seen)))
        events = self.until(done)
        last = events[-1]
        return (last[1] if head(last) == ':return' else None), events[:-1]

def ok_value(ret):
    return ret[1] if head(ret) == ':ok' else None

def output(events):
    return ''.join(m[1] for m in events if head(m) == ':write-string')

def debug_of(events):
    return next((m for m in events if head(m) == ':debug'), None)

def environment(work):
    env = {k: v for k, v in os.environ.items()
           if k not in ('NO_COLOR', 'TERM', 'INSIDE_EMACS', 'MITSCHEME_PLAIN_REPL')}
    env['MITSCHEME_REPL_HISTORY'] = os.path.join(work, 'history')
    env['MITSCHEME_REPL_SETTINGS'] = os.path.join(work, 'settings.scm')
    env['SICM_NO_X'] = '1'
    env['APPDATA' if os.name == 'nt' else 'HOME'] = work
    if os.name == 'nt':
        env['LOCALAPPDATA'] = work      # ide.scm's copies of the library's sources
    return env

def wait_for_file(path, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        if os.path.exists(path) and open(path).read().strip():
            return int(open(path).read())
        time.sleep(0.05)
    return None

def swank(program, work, mech):
    name = os.path.basename(program).split('.')[0]
    def value(text):
        return ('#| %s |#' if mech else ';Value: %s') % text
    portfile = os.path.join(work, 'swank-port')
    if os.path.exists(portfile):
        os.remove(portfile)             # from an earlier run
    proc = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, cwd=work, env=environment(work))
    console = []
    threading.Thread(target=lambda: console.extend(iter(lambda: proc.stdout.read(1), b'')),
                     daemon=True).start()
    # A SLIME installed where Emacs keeps its packages, whose version
    # swank reports when it is not told one.
    elpa = os.path.join(work, '.emacs.d', 'elpa', 'slime-20250101.1200')
    os.makedirs(elpa, exist_ok=True)
    with open(os.path.join(elpa, 'slime.el'), 'w') as f:
        f.write(';;; slime.el --- Superior Lisp Interaction Mode for Emacs\n'
                ';; Package-Requires: ((emacs "24.3"))\n;; Version: 2.31\n')
    # As mit-scheme-start-swank, swank.scm's suggestion for SLIME's :init.
    proc.stdin.write(('(start-swank %s "2.32.git")\n'
                      % elisp(portfile.replace(os.sep, '/'))).encode())
    proc.stdin.flush()
    port = wait_for_file(portfile)
    check(name + ' swank: start-swank writes its port', port, b''.join(console)[-300:])
    if not port:
        proc.kill()
        return
    s = Swank(port)
    def listener(code):
        return s.rex('(swank-repl:listener-eval %s)' % elisp(code), ':repl-thread')

    # Connecting, as slime-connect with slime-fancy.
    ret, ev = s.rex('(swank:connection-info)')
    info = plist(ok_value(ret))
    check(name + ' swank: connection-info',
          isinstance(info.get(Sym(':pid')), int) and plist(info.get(Sym(':package'))).get(Sym(':name')),
          ret)
    # SLIME asks whether to go on unless :version is its own version.
    check(name + " swank: SLIME's version, as start-swank was told it",
          info.get(Sym(':version')) == '2.32.git', info.get(Sym(':version')))
    package = plist(info.get(Sym(':package')))
    names = (('user-generic-environment', 'user-generic') if mech else ('(user)', '(user)'))
    check(name + ' swank: the package and prompt are named',
          (package.get(Sym(':name')), package.get(Sym(':prompt'))) == names, package)
    ret, ev = s.rex("(swank:swank-require '(swank-repl swank-arglists swank-fuzzy))")
    check(name + ' swank: swank-require', head(ret) == ':ok', ret)
    ret, ev = s.rex('(swank-repl:create-repl nil :coding-system "utf-8-unix")')
    check(name + ' swank: create-repl', ok_value(ret) == list(names), ret)
    ret, ev = s.rex('(swank:set-package %s)' % elisp(names[0]))
    check(name + ' swank: set-package by that name', ok_value(ret) == list(names), ret)
    ret, ev = s.rex('(swank:init-presentations)')
    check(name + ' swank: init-presentations', head(ret) == ':ok', ret)
    s.send('(:emacs-pong 0 0)')     # a message MIT does not know: ignored

    # The REPL, and code from a buffer.
    ret, ev = listener('(begin (display "hello") (+ 1 2))')
    check(name + ' swank: REPL value and output',
          head(ret) == ':ok' and 'hello' in output(ev) and value(3) in output(ev), (ret, ev))
    ret, ev = s.rex('(swank:interactive-eval "(define (sq x) (* x x))")')
    check(name + ' swank: interactive-eval', 'sq' in str(ok_value(ret)), ret)
    ret, ev = s.rex('(swank:interactive-eval-region "(define a 20) (+ a 1)")')
    check(name + ' swank: interactive-eval-region', '21' in str(ok_value(ret)), ret)
    ret, ev = listener('(sq a)')
    check(name + ' swank: the REPL sees buffer definitions', value(400) in output(ev), (ret, ev))
    ret, ev = s.rex('(swank:compile-string-for-emacs "(define (cube x) (* x x x))" "t.scm" '
                    "'((:position 1) (:line 1 1)) nil nil)")
    result = ok_value(ret)
    check(name + ' swank: compile-string-for-emacs',
          head(result) == ':compilation-result' and result[2] == Sym('t'), ret)
    ret, ev = s.rex('(swank:interactive-eval "(cube 3)")')
    check(name + ' swank: compiled definition', '27' in str(ok_value(ret)), ret)
    source = os.path.join(work, 'twice.scm')
    with open(source, 'w') as f:
        f.write('(define (twice x) (* 2 x))\n')
    ret, ev = s.rex('(swank:compile-file-for-emacs %s t)' % elisp(source.replace(os.sep, '/')))
    result = ok_value(ret)
    fasl = result[5] if head(result) == ':compilation-result' and len(result) == 6 else None
    check(name + ' swank: compile-file-for-emacs', isinstance(fasl, str) and result[2] == Sym('t'), ret)
    if fasl:
        ret, ev = s.rex('(swank:load-file %s)' % elisp(fasl))
        check(name + ' swank: load-file', head(ret) == ':ok', ret)
        ret, ev = s.rex('(swank:interactive-eval "(twice 21)")')
        check(name + ' swank: loaded definition', '42' in str(ok_value(ret)), ret)

    # M-., and who calls.
    def definition(symbol):
        ret, ev = s.rex('(swank:find-definitions-for-emacs %s)' % elisp(symbol))
        found = ok_value(ret)
        if not (isinstance(found, list) and found and head(found[0][1]) == ':location'):
            return None, None, ret
        location = found[0][1]          # (:location (:file F) (:line L C) nil)
        file, line = location[1][1], location[2][1]
        try:
            text = open(file, encoding='utf-8').read().split('\n')[line - 1]
        except (OSError, IndexError, TypeError):
            text = None
        return file, text, ret
    file, text, ret = definition('twice')
    check(name + ' swank: M-. to a loaded file',
          file and os.path.samefile(file, source) and text.startswith('(define (twice'), ret)
    check(name + ' swank: M-. gives the file name in its own case',
          file and os.path.basename(file) == 'twice.scm'
          and (os.name != 'nt' or file[1:3] == ':\\'), file)
    defs = os.path.join(work, 'Defs.scm')
    with open(defs, 'w') as f:
        f.write(';; Buffer\n\n(define (tri x) (* 3 x))\n(define (quad x) (twice (twice x)))\n')
    ret, ev = s.rex('(swank:compile-string-for-emacs "(define (tri x) (* 3 x))" "Defs.scm" '
                    "'((:position 12) (:line 3 1)) %s nil)" % elisp(defs.replace(os.sep, '/')))
    file, text, ret = definition('tri')
    check(name + " swank: M-. to a definition from a buffer's C-c C-c",
          file and os.path.basename(file) == 'Defs.scm' and text.startswith('(define (tri'), ret)
    file, text, ret = definition('string-pad-left')
    check(name + " swank: M-. into the runtime's sources",
          file and text and text.startswith('(define string-pad-left')
          and not os.access(file, os.W_OK), (ret, text))
    if mech:
        file, text, ret = definition('Lagrange-equations')
        check(name + " swank: M-. into scmutils' sources",
              file and text and 'Lagrange-equations' in text
              and os.path.basename(file) == 'lagrangian.scm', (ret, text))
    ret, ev = s.rex('(swank:find-definitions-for-emacs "no-such-name-anywhere")')
    check(name + ' swank: M-. of an unknown name', ret == [Sym(':ok'), []], ret)
    ret, ev = s.rex('(swank:xref (quote :calls) "twice")')
    xrefs = ok_value(ret)
    check(name + ' swank: who calls (xref :calls)',
          isinstance(xrefs, list) and any(x[0] == '(define quad)' for x in xrefs), ret)

    # A read at the REPL asks Emacs for a line.
    rid = s.start('(swank-repl:listener-eval "(string-append (read-line) \\"!\\")")', ':repl-thread')
    ev = s.until(lambda m: head(m) in (':read-string', ':return'))
    check(name + ' swank: read-line sends :read-string', head(ev[-1]) == ':read-string', ev)
    if head(ev[-1]) == ':read-string':
        s.send('(:emacs-return-string %s %s "hello\n")' % (ev[-1][1], ev[-1][2]))
        ev = s.until(lambda m: head(m) == ':return' and m[-1] == rid)
        check(name + ' swank: read-line reads the line', '"hello!"' in output(ev), ev)
    rid = s.start('(swank-repl:listener-eval "(read-line)")', ':repl-thread')
    ev = s.until(lambda m: head(m) in (':read-string', ':return'))
    if head(ev[-1]) == ':read-string':
        tag = ev[-1][2]
        s.send('(:emacs-interrupt %s)' % ev[-1][1])     # C-c C-c in the REPL's read
        ev = s.until(lambda m: head(m) == ':debug-activate')
        d = debug_of(ev)
        if d:
            s.start('(swank:throw-to-toplevel)', d[1])
        ev = s.until(lambda m: head(m) == ':return' and m[-1] == rid)
        check(name + ' swank: an aborted read sends :read-aborted',
              d and any(head(m) == ':read-aborted' and m[2] == tag for m in ev), ev)

    # What SLIME shows about names.
    ret, ev = s.rex('(swank:simple-completions "string-pad" (quote nil))')
    check(name + ' swank: completions', 'string-pad-left' in str(ok_value(ret)), ret)
    ret, ev = s.rex("(swank:autodoc '(\"string-pad-left\" \"\" swank::%cursor-marker%) "
                    ":print-right-margin 80)")
    check(name + ' swank: autodoc',
          '(string-pad-left string n' in str(ok_value(ret)), ret)
    ret, ev = s.rex('(swank:operator-arglist "sq" nil)')
    check(name + ' swank: operator-arglist', ok_value(ret) == '(sq x)', ret)
    ret, ev = s.rex('(swank:describe-symbol "string-pad-left")')
    check(name + ' swank: describe-symbol, with where it is defined',
          'defined in' in str(ok_value(ret)) and 'string.scm' in str(ok_value(ret)), ret)
    ret, ev = s.rex('(swank:apropos-list-for-emacs "string-pad" nil nil nil)')
    items = ok_value(ret)
    check(name + ' swank: apropos',
          isinstance(items, list) and items and plist(items[0]).get(Sym(':designator')), ret)
    ret, ev = s.rex('(swank:apropos-list-for-emacs "string-pad" nil nil nil)')
    items = [plist(i) for i in ok_value(ret) or []]
    check(name + ' swank: apropos gives arglists',
          any(i.get(Sym(':designator')) == 'string-pad-left'
              and str(i.get(Sym(':function'))).startswith('(string-pad-left string n')
              for i in items), ret)
    if not mech:
        # The reader folds case in mit-scheme, and so do completions.
        ret, ev = s.rex('(swank:simple-completions "STRING-PAD" (quote nil))')
        check(name + ' swank: completions of a prefix in capitals',
              'string-pad-left' in str(ok_value(ret)), ret)
    # ide.scm's parts, as editors' servers use them.
    ret, ev = listener("(ide-arity-text '(2 . 3))")
    check(name + ' swank: ide-arity-text', '"2 or 3 arguments"' in output(ev), (ret, ev))
    ret, ev = listener("(let ((p (ide-documentation-parts 'string-pad-left)))"
                       " (list (car p) (length p) (string? (car (caddr p)))))")
    check(name + ' swank: ide-documentation-parts',
          '"(string-pad-left string n #!optional char)" 5 #t' in output(ev), (ret, ev))
    ret, ev = s.rex('(swank:swank-expand-1 "(let* ((a 1) (b a)) b)")')
    check(name + ' swank: macroexpand', 'let' in str(ok_value(ret)), ret)

    # The debugger (sldb).
    listener('(define (f x) (+ 1 (car x)))')
    rid = s.start('(swank-repl:listener-eval "(f 1)")', ':repl-thread')
    ev = s.until(lambda m: head(m) == ':debug-activate')
    d = debug_of(ev)
    check(name + ' swank: an error enters sldb (:debug)', d and 'car' in d[3][0], ev)
    if d:
        thread, level, restarts, frames = d[1], d[2], d[4], d[5]
        names = [r[0] for r in restarts]
        check(name + ' swank: restarts', 'abort' in names, restarts)
        ret, ev = s.rex('(swank:backtrace 0 20)', thread)
        check(name + ' swank: backtrace', isinstance(ok_value(ret), list) and ok_value(ret), ret)
        frame = None
        for f in ok_value(ret) or frames:
            ret, ev = s.rex('(swank:frame-locals-and-catch-tags %d)' % f[0], thread)
            local = ok_value(ret)
            if local and any(plist(v).get(Sym(':name')) == 'x' for v in local[0]):
                frame = f[0]
                break
        check(name + " swank: frame locals (f's x)", frame is not None, ret)
        if frame is not None:
            ret, ev = s.rex('(swank:eval-string-in-frame "(list x 10)" %d nil)' % frame, thread)
            check(name + ' swank: eval in frame', '(1 10)' in str(ok_value(ret)), ret)
            ret, ev = s.rex('(swank:frame-source-location %d)' % frame, thread)
            check(name + ' swank: frame-source-location',
                  head(ok_value(ret)) in (':location', ':error'), ret)
        ret, ev = s.rex('(swank:inspect-current-condition)', thread)
        check(name + ' swank: inspect condition', Sym(':title') in (ok_value(ret) or []), ret)
        s.start('(swank:invoke-nth-restart-for-emacs %d %d)' % (level, names.index('abort')), thread)
        ev = s.until(lambda m: head(m) == ':return' and m[-1] == rid)
        check(name + ' swank: abort restart',
              any(head(m) == ':debug-return' for m in ev) and ev[-1][1][0] == Sym(':abort'), ev)
    rid = s.start('(swank-repl:listener-eval "(vector-ref (vector) 1)")', ':repl-thread')
    ev = s.until(lambda m: head(m) == ':debug-activate')
    d = debug_of(ev)
    if d:
        s.start('(swank:throw-to-toplevel)', d[1])
        ev = s.until(lambda m: head(m) == ':return' and m[-1] == rid)
    check(name + ' swank: throw-to-toplevel', d and ev[-1][1][0] == Sym(':abort'), ev)
    ret, ev = listener('(+ 1 1)')
    check(name + ' swank: the REPL after sldb', value(2) in output(ev), (ret, ev))

    # A restart that needs a value asks for it in the minibuffer.
    rid = s.start('(swank-repl:listener-eval "(+ 1 (vector-ref (vector 10 20) 5))")', ':repl-thread')
    ev = s.until(lambda m: head(m) == ':debug-activate')
    d = debug_of(ev)
    names = [r[0] for r in d[4]] if d else []
    check(name + ' swank: use-value is offered', 'use-value' in names, names)
    if 'use-value' in names:
        s.start('(swank:invoke-nth-restart-for-emacs %d %d)' % (d[2], names.index('use-value')), d[1])
        ev = s.until(lambda m: head(m) in (':read-from-minibuffer', ':return'))
        check(name + ' swank: use-value prompts in the minibuffer',
              head(ev[-1]) == ':read-from-minibuffer', ev)
        if head(ev[-1]) == ':read-from-minibuffer':
            s.send('(:emacs-return %s %s "1")' % (ev[-1][1], ev[-1][2]))
            ev = s.until(lambda m: head(m) == ':return' and m[-1] == rid)
            check(name + ' swank: use-value goes on with the value', value(21) in output(ev), ev)

    # Frames of code from a file: where they are; restarting one.
    errors = os.path.join(work, 'errors.scm')
    with open(errors, 'w') as f:
        f.write('(define flag #f)\n\n(define (outer)\n  (+ 1 (inner)))\n\n'
                '(define (inner)\n  (if flag 10 (car flag)))\n')
    listener('(load %s)' % elisp(errors.replace(os.sep, '/')))
    def error_frame():
        rid = s.start('(swank-repl:listener-eval "(outer)")', ':repl-thread')
        ev = s.until(lambda m: head(m) == ':debug-activate')
        d = debug_of(ev)
        if not d:
            return rid, None, None
        ret, _ = s.rex('(swank:backtrace 0 30)', d[1])
        # outer's (+ 1 (inner)), waiting for (inner): sldb shows the subproblem.
        frame = next((f[0] for f in ok_value(ret) or [] if f[1] == '(inner)'), None)
        if frame is None:
            s.start('(swank:throw-to-toplevel)', d[1])
            s.until(lambda m: head(m) == ':return' and m[-1] == rid)
            return rid, ret, None
        return rid, d, frame
    rid, d, frame = error_frame()
    check(name + " swank: the frame of outer's (+ 1 (inner))", frame is not None, d)
    if frame is not None:
        ret, ev = s.rex('(swank:frame-source-location %d)' % frame, d[1])
        location = ok_value(ret)
        check(name + ' swank: frame-source-location in a file',
              head(location) == ':location' and location[1][1].endswith('errors.scm')
              and location[2][1] in (3, 4), ret)
        s.rex('(swank:eval-string-in-frame "(set! flag #t)" %d nil)' % frame, d[1])
        s.start('(swank:restart-frame %d)' % frame, d[1])
        ev = s.until(lambda m: head(m) == ':return' and m[-1] == rid)
        check(name + ' swank: restart-frame evaluates the frame again', value(11) in output(ev), ev)
    listener('(set! flag #f)')
    rid, d, frame = error_frame()
    if frame is not None:
        s.start('(swank:sldb-return-from-frame %d "5")' % frame, d[1])
        ev = s.until(lambda m: head(m) == ':return' and m[-1] == rid)
        # (inner) gives 5, so (outer) 6.
        check(name + ' swank: return-from-frame goes on with a value', value(6) in output(ev), ev)
    ret, ev = listener("((access installed-slime-version (->environment '(runtime swank))))")
    check(name + " swank: the version of an installed SLIME", '"2.31"' in output(ev), (ret, ev))

    # The inspector.
    ret, ev = s.rex('(swank:init-inspector "(list 1 \\"two\\")")')
    check(name + ' swank: init-inspector', Sym(':title') in (ok_value(ret) or []), ret)
    # SLIME inspects a part by the number its (:value TEXT N) gives.
    content = plist(ok_value(ret)).get(Sym(':content'), [[]])[0]
    part = next((v[2] for v in content if head(v) == ':value' and v[1] == '"two"'), 0)
    ret, ev = s.rex('(swank:inspect-nth-part %d)' % part)
    check(name + ' swank: inspect-nth-part', '"two"' in str(ok_value(ret)), ret)
    ret, ev = s.rex('(swank:quit-inspector)')
    check(name + ' swank: quit-inspector', head(ret) == ':ok', ret)

    # Text that is not ASCII, both ways; the stream stays in step.
    ret, ev = listener('(begin (display "\u03b8") (string-length "\u03bb\u03bc"))')
    check(name + ' swank: non-ASCII', '\u03b8' in output(ev) and value(2) in output(ev), (ret, ev))
    ret, ev = s.rex('(swank:connection-info)')
    check(name + ' swank: in step after non-ASCII', head(ret) == ':ok', ret)

    if mech:
        ret, ev = listener("((D square) 'x)")
        check(name + ' swank: scmutils in the REPL', '(* 2 x)' in output(ev), (ret, ev))
        ret, ev = s.rex('(swank:interactive-eval "(+ (quote a) 1)")')
        check(name + ' swank: generic arithmetic', '(+ 1 a)' in str(ok_value(ret)), ret)
        ret, ev = s.rex('(swank:simple-completions "Lagrange-eq" (quote nil))')
        check(name + ' swank: scmutils completions', 'Lagrange-equations' in str(ok_value(ret)), ret)
        ret, ev = s.rex("(swank:autodoc '(\"Lagrange-equations\" \"\" swank::%cursor-marker%) "
                        ":print-right-margin 80)")
        check(name + ' swank: scmutils autodoc, from its sources',
              'Lagrange-equations Lagrangian' in str(ok_value(ret)), ret)

    # C-c C-c: with the :sigio style, SLIME sends (:emacs-interrupt THREAD).
    check(name + ' swank: the :sigio style', info.get(Sym(':style')) == Sym(':sigio'), info)
    # Not in a tail position, so that the loop has a frame below the interrupt.
    rid = s.start('(swank-repl:listener-eval "(+ 1 (let loop () (loop)))")', ':repl-thread')
    time.sleep(0.5)
    s.send('(:emacs-interrupt :repl-thread)')
    ev = s.until(lambda m: head(m) == ':debug-activate')
    d = debug_of(ev)
    check(name + ' swank: :emacs-interrupt interrupts', d and 'nterrupt' in d[3][0], ev)
    if d:
        # The backtrace starts in the loop, not in swank's timer.
        check(name + " swank: an interrupt's backtrace starts where it came in",
              d[5] and 'loop' in d[5][0][1], d[5] if d else d)
        names = [r[0] for r in d[4]]
        s.start('(swank:invoke-nth-restart-for-emacs %d %d)' % (d[2], names.index('continue')), d[1])
        time.sleep(0.5)
        s.send('(:emacs-interrupt :repl-thread)')   # and continuing goes on computing
        ev = s.until(lambda m: head(m) == ':debug-activate')
        d = debug_of(ev)
        check(name + ' swank: continue goes on, and can be interrupted again', d, ev)
        if d:
            s.start('(swank:throw-to-toplevel)', d[1])
        s.until(lambda m: head(m) == ':return' and m[-1] == rid)
    s.send('(:emacs-interrupt :repl-thread)')       # at the top level: nothing
    ret, ev = listener('(+ 3 3)')
    check(name + ' swank: the REPL after an interrupt', value(6) in output(ev)
          and not debug_of(ev), (ret, ev))

    if os.name != 'nt':
        # C-c C-c in *inferior-lisp*: SIGINT.
        rid = s.start('(swank-repl:listener-eval "(let loop () (loop))")', ':repl-thread')
        time.sleep(0.5)
        os.kill(proc.pid, signal.SIGINT)
        ev = s.until(lambda m: head(m) == ':debug-activate')
        d = debug_of(ev)
        check(name + ' swank: interrupt', d and 'nterrupt' in d[3][0], ev)
        if d:
            s.start('(swank:throw-to-toplevel)', d[1])
            s.until(lambda m: head(m) == ':return' and m[-1] == rid)
        ret, ev = listener('(+ 2 2)')
        check(name + ' swank: the REPL after an interrupt', value(4) in output(ev), (ret, ev))

    # Only this machine can connect.
    address = None
    try:
        u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        u.connect(('192.0.2.1', 9))     # no packet is sent
        address = u.getsockname()[0]
        u.close()
    except OSError:
        pass
    if address and not address.startswith('127.'):
        try:
            socket.create_connection((address, port), timeout=3).close()
            reachable = True
        except OSError:
            reachable = False
        check(name + ' swank: listens on 127.0.0.1 only', not reachable, address)

    s.start('(swank:quit-lisp)')
    try:
        proc.wait(15)
    except subprocess.TimeoutExpired:
        proc.kill()
    check(name + ' swank: quit-lisp', proc.returncode is not None, proc.returncode)

def scheme(program, work, line):
    """PROGRAM on pipes, given LINE: the process, and a list that its
    output is added to, a byte at a time."""
    proc = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, cwd=work, env=environment(work))
    console = []
    threading.Thread(target=lambda: console.extend(iter(lambda: proc.stdout.read(1), b'')),
                     daemon=True).start()
    proc.stdin.write((line + '\n').encode())
    proc.stdin.flush()
    return proc, console

def wait_for_output(console, text, seconds=30):
    end = time.time() + seconds
    while time.time() < end:
        if text in b''.join(console):
            return True
        time.sleep(0.05)
    return False

def stop(proc):
    try:
        proc.stdin.write(b'(exit)\n')
        proc.stdin.flush()
        proc.wait(15)
    except (OSError, subprocess.TimeoutExpired):
        proc.kill()

def tcp_states(port):
    """The states of the TCP connections on PORT, as netstat lists them."""
    try:
        out = subprocess.run(['netstat', '-an', '-p', 'TCP'], capture_output=True,
                             text=True, timeout=30).stdout
    except (OSError, subprocess.TimeoutExpired):
        return set()
    return {l.split()[-1] for l in out.splitlines() if ':%d ' % port in l and l.split()}

def ports(program, work):
    """swank's port is its own: another Scheme cannot listen on it too
    (Windows lets a socket with SO_REUSEADDR do that), and a Scheme
    started again at once can."""
    name = os.path.basename(program).split('.')[0]
    files = [os.path.join(work, 'port-%d' % i) for i in (1, 2)]
    for f in files:
        if os.path.exists(f):
            os.remove(f)
    first, _ = scheme(program, work, '(start-swank %s)' % elisp(files[0].replace(os.sep, '/')))
    port = wait_for_file(files[0])
    check(name + ' ports: start-swank', port)
    if not port:
        first.kill()
        return
    second, console = scheme(program, work, '(start-swank %d)' % port)
    wait_for_output(console, b'error>')
    check(name + ' ports: no second listener on the port',
          b'Swank on' not in b''.join(console), b''.join(console)[-300:])
    stop(second)
    third, _ = scheme(program, work, '(start-swank %s)' % elisp(files[1].replace(os.sep, '/')))
    other = wait_for_file(files[1])
    check(name + ' ports: the next Scheme takes the next port', other and other != port, other)
    stop(third)
    # Quit after a connection, and listen on the same port at once.
    s = Swank(port)
    s.rex('(swank:connection-info)')
    s.start('(swank:quit-lisp)')
    try:
        first.wait(15)
    except subprocess.TimeoutExpired:
        first.kill()
    s.sock.close()
    again, console = scheme(program, work, '(start-swank %d)' % port)
    listening = wait_for_output(console, b'Swank on 127.0.0.1 port %d' % port)
    pid = None
    if listening:
        s = Swank(port)
        ret, ev = s.rex('(swank:connection-info)')
        pid = plist(ok_value(ret) or []).get(Sym(':pid'))
        s.start('(swank:quit-lisp)')
    check(name + ' ports: listening again at once on the same port',
          listening and pid == again.pid, (pid, again.pid, b''.join(console)[-300:]))
    try:
        again.wait(15)
    except subprocess.TimeoutExpired:
        again.kill()
    # Scheme closes a connection first, so that its end waits in TIME_WAIT
    # (exit, above, resets its connections instead), and listens again at
    # once on the same port.
    proc, console = scheme(program, work,
                           '(define server (open-tcp-server-socket %d (host-address-loopback)))'
                           ' (display "listening") (newline)'
                           ' (define c (tcp-server-binary-connection-accept server #t #f))'
                           ' (write-u8 65 c) (flush-output c) (close-port c)'
                           ' (close-tcp-server-socket server)' % port)
    states = set()
    if wait_for_output(console, b'listening'):
        c = socket.create_connection(('127.0.0.1', port), timeout=TIMEOUT)
        while c.recv(100):
            pass
        c.close()
        time.sleep(0.2)
        states = tcp_states(port) if os.name == 'nt' else {'TIME_WAIT'}
    proc.stdin.write(b'(display (call-with-current-continuation (lambda (k)'
                     b' (with-exception-handler (lambda (e) (k (condition/report-string e)))'
                     b' (lambda () (open-tcp-server-socket %d (host-address-loopback))'
                     b' "listening again")))))\n' % port)
    proc.stdin.flush()
    listening = wait_for_output(console, b'listening again')
    check(name + ' ports: listening again while the old connection is in TIME_WAIT',
          'TIME_WAIT' in states and listening, (states, b''.join(console)[-300:]))
    stop(proc)

def windows_interrupt(program, work, ptytest):
    """Emacs on Windows interrupts by typing Ctrl-C into the console of
    the Scheme it started; here, a pseudoconsole on a desktop of its own."""
    name = os.path.basename(program).split('.')[0]
    portfile = os.path.join(work, 'swank-port-pty')
    if os.path.exists(portfile):
        os.remove(portfile)
    script = os.path.join(work, 'interrupt.txt')
    with open(script, 'w') as f:
        f.write('wait ]=>\nsend (start-swank %s)\\r\nwait spinning\nsleep 300\nsend \\x03\n'
                % elisp(portfile.replace(os.sep, '/')))
    pty = subprocess.Popen([ptytest, '-t', '60', '-d', 'mitscheme-editors-test', script, program],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=work,
                           env=environment(work))
    threading.Thread(target=pty.communicate, daemon=True).start()
    port = wait_for_file(portfile)
    check(name + ' swank: start-swank in a console', port)
    if not port:
        pty.kill()
        return
    s = Swank(port)
    s.rex('(swank:connection-info)')
    rid = s.start('(swank-repl:listener-eval "(begin (write-string \\"spinning\\" (console-i/o-port))'
                  ' (flush-output (console-i/o-port)) (let loop () (loop)))")', ':repl-thread')
    ev = s.until(lambda m: head(m) == ':debug-activate', 40)
    d = debug_of(ev)
    check(name + ' swank: Ctrl-C interrupts', d and 'nterrupt' in d[3][0], ev)
    if d:
        s.start('(swank:throw-to-toplevel)', d[1])
        s.until(lambda m: head(m) == ':return' and m[-1] == rid)
    ret, ev = s.rex('(swank-repl:listener-eval "(+ 2 2)")', ':repl-thread')
    check(name + ' swank: the REPL after Ctrl-C', '4' in output(ev), (ret, ev))
    s.start('(swank:quit-lisp)')
    try:
        pty.wait(15)
    except subprocess.TimeoutExpired:
        pty.kill()

def run(args, work, text, env=None, timeout=60):
    p = subprocess.run(args, input=text.encode(), stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, cwd=work, env=env or environment(work),
                       timeout=timeout)
    return p.returncode, p.stdout.decode('utf-8', 'replace')

def emacs(program, work, mech):
    """xscheme.el starts `PROGRAM -emacs' on pipes and reads ESC CHAR
    ... sequences: p a prompt, v a value, z the debugger, and so on."""
    name = os.path.basename(program).split('.')[0]
    for option in ('-emacs', '--emacs'):
        status, out = run([program, option], work, '(+ 1 2)\n(car 1)\n(restart 1)\n(exit)\n')
        check('%s %s: starts' % (name, option), status == 0 and 'unknown option' not in out,
              (status, out[-300:]))
    check(name + ' --emacs: prompt', '\x1bp1 [Evaluator]\x1b' in out, out[-400:])
    check(name + ' --emacs: value', '\x1bv3\x1b' in out, out[-400:])
    check(name + ' --emacs: error level', '\x1bz' in out and '\x1bp2 [Evaluator]\x1b' in out, out[-400:])
    check(name + ' --emacs: no terminal escapes', '\x1b[' not in out, out[-400:])

def pipes(program, work, mech):
    """cmuscheme, Geiser and Conjure (on Windows, Emacs has only pipes)."""
    name = os.path.basename(program).split('.')[0]
    for term in (None, 'dumb'):
        env = environment(work)
        if term:
            env['TERM'] = term
        status, out = run([program], work, '(+ 1 2)\n(car 1)\n(restart 1)\n(exit)\n', env)
        what = '%s pipes (TERM=%s)' % (name, term or '')
        check(what + ': prompts', '\n1 ]=> ' in out and '\n2 error> ' in out, out[-300:])
        check(what + ': value', ';Value: 3' in out, out[-300:])
        check(what + ': no escapes', '\x1b' not in out, out[-300:])
    # Geiser's version query.
    status, out = run([program, '--quiet', '--no-init-file', '--eval',
                       '(begin (display (get-subsystem-version-string "Release")) (%exit 0))'],
                      work, '')
    check(name + ' Geiser version query', status == 0 and out.strip() == '12.1', out)

def comint(program, work):
    """Emacs's comint on Unix: a pty without echo, TERM=dumb (or emacs,
    with termcap), INSIDE_EMACS=VERSION,comint.  The line editor is off."""
    import pty, termios, select
    name = os.path.basename(program)
    for term, inside in (('dumb', '31.1,comint'), ('emacs', '31.1,comint'),
                         ('dumb-emacs-ansi', '31.1,comint'), ('xterm-256color', None)):
        env = environment(work)
        env['TERM'] = term
        if inside:
            env['INSIDE_EMACS'] = inside
        pid, fd = pty.fork()
        if pid == 0:
            attributes = termios.tcgetattr(0)
            attributes[3] &= ~termios.ECHO
            termios.tcsetattr(0, termios.TCSANOW, attributes)
            os.chdir(work)
            os.execve(program, [program], env)
        out = b''
        sent = False
        end = time.time() + 30
        while time.time() < end:
            if not sent and b']=> ' in out:
                os.write(fd, b'(+ 1 2)\n(exit)\n')
                sent = True
            r, _, _ = select.select([fd], [], [], 0.1)
            if r:
                try:
                    data = os.read(fd, 65536)
                except OSError:
                    break
                if not data:
                    break
                out += data
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        os.waitpid(pid, 0)
        os.close(fd)
        if inside:
            check('%s comint (TERM=%s): no escapes' % (name, term),
                  b'3' in out and b'\x1b' not in out, out[-300:])
        else:
            check('%s terminal (TERM=%s): the line editor is on' % (name, term),
                  b'\x1b[' in out, out[-300:])

def main():
    args = sys.argv[1:]
    ptytest = None
    if '--ptytest' in args:
        i = args.index('--ptytest')
        ptytest = args[i + 1]
        del args[i:i + 2]
    work, programs = os.path.abspath(args[0]), [os.path.abspath(p) for p in args[1:]]
    started = time.time()
    for program in programs:
        mech = os.path.basename(program).startswith('mechanics')
        here = os.path.join(work, os.path.basename(program).split('.')[0])
        os.makedirs(here, exist_ok=True)
        for test in (lambda: swank(program, here, mech),
                     lambda: emacs(program, here, mech),
                     lambda: pipes(program, here, mech),
                     lambda: None if mech else ports(program, here)):
            try:
                test()
            except Exception as e:
                check(os.path.basename(program) + ' (a check stopped)', False,
                      '%s: %s' % (type(e).__name__, e))
        try:
            if ptytest:
                windows_interrupt(program, here, ptytest)
            if os.name != 'nt':
                comint(program, here)
        except Exception as e:
            check(os.path.basename(program) + ' (a check stopped)', False,
                  '%s: %s' % (type(e).__name__, e))
    seconds = time.time() - started
    if failures:
        print('editors: %d checks passed, %d failed (%.0f s)' % (passed, len(failures), seconds))
        sys.exit(1)
    print('editors: %d checks passed (%.0f s)' % (passed, seconds))

if __name__ == '__main__':
    main()
